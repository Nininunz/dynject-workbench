import Foundation

/// User-selected catalogs. Stored snapshots remain unverified claims, even after a successful fetch.
public struct TweakRepositorySubscriptions {
    public static let maxSubscriptions = 32
    public static var defaultFile: URL {
        TweakLocations.defaultSupportDirectory.appendingPathComponent("Repositories/subscriptions.json")
    }

    public struct Subscription {
        public let url: URL
        public let includePrereleases: Bool
        public let lastSuccess: Date?
        public let lastError: String?
        public let index: TweakRepository.Index?
    }

    public struct Candidate {
        public let repositoryURL: URL
        public let entry: TweakRepository.Entry
        public let installedVersion: SemanticVersion
        public let fetchedAt: Date
    }

    private struct Record: Codable {
        var url: String
        var includePrereleases: Bool
        var lastSuccess: Date?
        var lastError: String?
        var snapshot: Data?
    }
    private struct File: Codable { var formatVersion: Int; var repositories: [Record] }

    public let file: URL
    private var records: [Record]

    public init(file: URL = Self.defaultFile) throws {
        self.file = file
        guard FileManager.default.fileExists(atPath: file.path) else { records = []; return }
        let bytes = try Data(contentsOf: file)
        guard bytes.count <= (Self.maxSubscriptions * (TweakRepository.maxIndexBytes * 2 + 4096)),
              let stored = try? JSONDecoder().decode(File.self, from: bytes), stored.formatVersion == 1,
              stored.repositories.count <= Self.maxSubscriptions else { throw Self.failure("invalid subscription store") }
        var seen = Set<String>()
        for record in stored.repositories {
            _ = try TweakRepository.checkedURL(record.url)
            guard seen.insert(record.url).inserted,
                  record.lastError.map({ $0.utf8.count <= 500 }) ?? true,
                  record.snapshot.map({ $0.count <= TweakRepository.maxIndexBytes }) ?? true,
                  (record.snapshot == nil) == (record.lastSuccess == nil) else {
                throw Self.failure("invalid subscription record")
            }
            if let snapshot = record.snapshot { _ = try TweakRepository.parse(snapshot) }
        }
        records = stored.repositories
    }

    private static func failure(_ message: String) -> TweakRepository.Failure { .refused("Tweak repository: \(message)") }
    private func failure(_ message: String) -> TweakRepository.Failure { Self.failure(message) }

    private func save(_ updated: [Record]) throws {
        let parent = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(File(formatVersion: 1, repositories: updated))
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    public var subscriptions: [Subscription] {
        records.map { record in
            Subscription(url: URL(string: record.url)!, includePrereleases: record.includePrereleases,
                         lastSuccess: record.lastSuccess, lastError: record.lastError,
                         index: record.snapshot.flatMap { try? TweakRepository.parse($0) })
        }
    }

    public mutating func add(_ rawURL: String, includePrereleases: Bool = false) throws {
        let url = try TweakRepository.checkedURL(rawURL)
        guard records.count < Self.maxSubscriptions else { throw failure("at most 32 subscriptions") }
        guard !records.contains(where: { $0.url == url.absoluteString }) else { throw failure("repository already added") }
        let updated = records + [Record(url: url.absoluteString, includePrereleases: includePrereleases,
                                        lastSuccess: nil, lastError: nil, snapshot: nil)]
        try save(updated)
        records = updated
    }

    public mutating func remove(_ rawURL: String) throws {
        let url = try TweakRepository.checkedURL(rawURL)
        let updated = records.filter { $0.url != url.absoluteString }
        guard updated.count != records.count else { throw failure("repository not found") }
        try save(updated)
        records = updated
    }

    public mutating func setPrereleases(_ enabled: Bool, for rawURL: String) throws {
        let url = try TweakRepository.checkedURL(rawURL)
        guard let offset = records.firstIndex(where: { $0.url == url.absoluteString }) else { throw failure("repository not found") }
        var updated = records
        updated[offset].includePrereleases = enabled
        try save(updated)
        records = updated
    }

    /// A failed fetch records its error while preserving the last valid index and fetch time.
    public mutating func refresh(fetcher: (URL, Int) throws -> Data, now: Date = Date(),
                                 shouldContinue: () -> Bool = { true },
                                 progress: (Int, Int) -> Void = { _, _ in }) throws {
        var updated = records
        for offset in updated.indices {
            guard shouldContinue() else { break }
            let url = URL(string: updated[offset].url)!
            do {
                let bytes = try fetcher(url, TweakRepository.maxIndexBytes)
                _ = try TweakRepository.parse(bytes)
                updated[offset].snapshot = bytes
                updated[offset].lastSuccess = now
                updated[offset].lastError = nil
            } catch {
                let printable = error.localizedDescription.unicodeScalars.map {
                    CharacterSet.controlCharacters.contains($0) ? " " : String($0)
                }.joined()
                updated[offset].lastError = String(printable.prefix(500))
            }
            try save(updated)
            records = updated
            progress(offset + 1, updated.count)
        }
    }

    public mutating func refresh(now: Date = Date(), shouldContinue: () -> Bool = { true },
                                 progress: (Int, Int) -> Void = { _, _ in }) throws {
        try refresh(fetcher: TweakRepository.fetchIndexData, now: now,
                    shouldContinue: shouldContinue, progress: progress)
    }

    /// Versions are candidates only. Package identity and bytes are checked later by the install review.
    public func updateCandidates(installed: [String: SemanticVersion]) -> [Candidate] {
        subscriptions.flatMap { subscription -> [Candidate] in
            guard let index = subscription.index, let fetchedAt = subscription.lastSuccess else { return [] }
            let grouped = Dictionary(grouping: index.packages.filter { entry in
                guard let current = installed[entry.identifier], entry.version > current else { return false }
                return subscription.includePrereleases || !entry.version.isPrerelease
            }, by: \.identifier)
            return grouped.values.compactMap { entries in
                guard let entry = entries.max(by: { $0.version < $1.version }),
                      let current = installed[entry.identifier] else { return nil }
                return Candidate(repositoryURL: subscription.url, entry: entry,
                                 installedVersion: current, fetchedAt: fetchedAt)
            }
        }.sorted { a, b in
            a.entry.identifier == b.entry.identifier
                ? a.repositoryURL.absoluteString < b.repositoryURL.absoluteString
                : a.entry.identifier < b.entry.identifier
        }
    }

    /// A manifest alone does not establish that the tweak is currently installed.
    public static func installedVersions(manifests: [TweakManifest], locations: TweakLocations) -> [String: SemanticVersion] {
        Dictionary(manifests.compactMap { manifest -> (String, SemanticVersion)? in
            guard FileManager.default.fileExists(atPath: locations.filePath(forDylib: manifest.dylib)),
                  let text = manifest.version, let version = SemanticVersion(text) else { return nil }
            return (manifest.id, version)
        }, uniquingKeysWith: { first, _ in first })
    }
}
