import Darwin
import Foundation

/// Saved catalogs, including the removable first-party default. Snapshots remain unverified claims, except that
/// a repository with a pinned key must publish a valid signature for its index (TweakRepositorySignature).
public struct TweakRepositorySubscriptions {
    public static let maxSubscriptions = 32
    public static let defaultCatalogURL = URL(string: "https://nininunz.github.io/dynject/index.json")!
    /// The keys a repository's index must be signed with, by index URL. The default catalog is signed with the
    /// first-party release key Workbench already pins for engine releases; other repositories have none.
    public static var pinnedKeys: [String: [Data]] {
        EngineRelease.pinnedPublicKey.map { [defaultCatalogURL.absoluteString: [$0]] } ?? [:]
    }
    public static var defaultFile: URL {
        TweakLocations.defaultSupportDirectory.appendingPathComponent("Repositories/subscriptions.json")
    }

    public struct Subscription {
        public let url: URL
        public let includePrereleases: Bool
        public let lastSuccess: Date?
        public let lastError: String?
        public let index: TweakRepository.Index?
        /// The publisher's statement the saved index was checked against, when this repository has a pinned key.
        public let signature: SignedState?
        public let requiresSignature: Bool
        /// Whose key the index has to be signed with, if any.
        public let key: KeySource

        public func trust(now: Date = Date()) -> Trust {
            guard requiresSignature else { return .unverified }
            guard let signature else { return .unsigned }
            return signature.expires > now ? .signed(sequence: signature.sequence, expires: signature.expires)
                                           : .expired(signature.expires)
        }
    }

    /// Where a repository's key comes from. The two are told apart everywhere: a key you added says only that
    /// the index comes from whoever holds that key, and nothing about who that is.
    public enum KeySource: Equatable, Sendable {
        case none
        /// Built into Workbench (the default catalog, signed with the first-party release key).
        case builtIn
        /// Added by the user for this repository. `fingerprint` is the SHA-256 of the key, in hex.
        case added(fingerprint: String)
    }

    /// A key a user adds for a repository: raw 32-byte Ed25519, written as base64 (what
    /// `tools/catalog/sign-index.swift` prints).
    public enum Key {
        /// Parses base64 text (surrounding white space allowed) into the raw key.
        public static func parse(_ text: String) throws -> Data {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.utf8.count <= 64, let raw = Data(base64Encoded: trimmed), raw.count == 32 else {
                throw TweakRepositorySubscriptions.failure("a repository key is 32 bytes in base64 (44 characters)")
            }
            return raw
        }

        /// A file holding the key: the 32 raw bytes, or its base64 text.
        public static func parse(file: Data) throws -> Data {
            if file.count == 32 { return file }
            guard file.count <= 128 else { throw TweakRepositorySubscriptions.failure("that file is too large to be a repository key") }
            return try parse(String(decoding: file, as: UTF8.self))
        }

        public static func fingerprint(_ raw: Data) -> String { TweakRepositorySignature.sha256(raw) }
    }

    public struct SignedState: Equatable, Sendable {
        public let sequence: Int
        public let expires: Date
    }

    public enum Trust: Equatable, Sendable {
        /// No key is pinned for this repository: its index is a set of unverified claims.
        case unverified
        /// The saved index carries the publisher's signature and the statement is still good.
        case signed(sequence: Int, expires: Date)
        /// It was signed, but the statement has run out: check the repository again.
        case expired(Date)
        /// A key is pinned but the saved index was never checked against a signature (saved by an older build).
        case unsigned

        /// Why a package can't be taken from this snapshot, if it can't.
        public var blocksInstall: String? {
            switch self {
            case .unverified, .signed: return nil
            case .expired: return "the saved index's signature has expired; check the repository again"
            case .unsigned: return "the saved index was never checked against the repository's signature; check the repository again"
            }
        }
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
        // Older Workbench builds ignore these two and drop them when they save.
        var sequence: Int?
        var expires: Date?
        /// A key the user added, base64. Only in a version 2 store, which builds that would drop this field
        /// refuse to load: a repository that has a key must never be read back as one without.
        var key: String?

        var addedKey: Data? { key.flatMap { Data(base64Encoded: $0) } }
    }
    private struct File: Codable {
        /// 1, or 2 as soon as any repository has an added key (`storeVersion`).
        var formatVersion: Int
        var repositories: [Record]
        // Older Workbench builds ignore this field and can still read the store.
        var defaultCatalogSeeded: Bool?
    }

    public let file: URL
    private let seedDefaultCatalog: Bool
    private let keys: [String: [Data]]
    private var records: [Record]

    public init(file: URL = Self.defaultFile) throws {
        try self.init(file: file, seedDefaultCatalog: file.standardizedFileURL == Self.defaultFile.standardizedFileURL)
    }

    init(file: URL, seedDefaultCatalog: Bool, keys: [String: [Data]] = Self.pinnedKeys) throws {
        self.file = file
        self.keys = keys
        // Fixture stores start empty; the live store gets the default without a network request.
        self.seedDefaultCatalog = seedDefaultCatalog
        let defaultRecord = Record(url: Self.defaultCatalogURL.absoluteString, includePrereleases: false,
                                   lastSuccess: nil, lastError: nil, snapshot: nil)
        guard FileManager.default.fileExists(atPath: file.path) else {
            records = self.seedDefaultCatalog ? [defaultRecord] : []
            return
        }
        let bytes = try Data(contentsOf: file)
        guard bytes.count <= (Self.maxSubscriptions * (TweakRepository.maxIndexBytes * 2 + 4096)),
              let stored = try? JSONDecoder().decode(File.self, from: bytes),
              stored.formatVersion == 1 || stored.formatVersion == Self.keyedStoreVersion,
              stored.repositories.count <= Self.maxSubscriptions else { throw Self.failure("invalid subscription store") }
        var seen = Set<String>()
        for record in stored.repositories {
            _ = try TweakRepository.checkedURL(record.url)
            guard seen.insert(record.url).inserted,
                  record.lastError.map({ $0.utf8.count <= 500 }) ?? true,
                  record.snapshot.map({ $0.count <= TweakRepository.maxIndexBytes }) ?? true,
                  (record.snapshot == nil) == (record.lastSuccess == nil),
                  (record.sequence == nil) == (record.expires == nil),
                  record.sequence == nil || record.snapshot != nil,
                  record.sequence.map({ $0 >= 1 && $0 <= TweakRepositorySignature.maxSequence }) ?? true,
                  // A key in a version 1 store was put there by hand, or the file was edited down: either way the
                  // version no longer protects it.
                  record.key == nil || (stored.formatVersion == Self.keyedStoreVersion && record.addedKey?.count == 32
                                        && keys[record.url] == nil) else {
                throw Self.failure("invalid subscription record")
            }
            if let snapshot = record.snapshot { _ = try TweakRepository.parse(snapshot) }
        }
        // Files without the marker predate the built-in catalog. Saving records its removal too.
        if stored.defaultCatalogSeeded != true, self.seedDefaultCatalog,
           !seen.contains(Self.defaultCatalogURL.absoluteString), stored.repositories.count < Self.maxSubscriptions {
            records = [defaultRecord] + stored.repositories
        } else {
            records = stored.repositories
        }
    }

    static func failure(_ message: String) -> TweakRepository.Failure { .refused("Tweak repository: \(message)") }

    /// The store version written when any repository has an added key. Builds from before added keys accept
    /// only version 1 and refuse this store whole ("invalid subscription store"), so they can neither use a
    /// keyed repository as an unverified one nor save the store without its keys.
    static let keyedStoreVersion = 2

    static func storeVersion(for records: [(key: String?, url: String)]) -> Int {
        records.contains { $0.key != nil } ? keyedStoreVersion : 1
    }

    /// The keys this repository's index must be signed with: the built-in ones, else the one the user added.
    private func trustedKeys(for record: Record) -> [Data]? {
        keys[record.url] ?? record.addedKey.map { [$0] }
    }

    private func save(_ updated: [Record]) throws {
        let parent = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let version = Self.storeVersion(for: updated.map { ($0.key, $0.url) })
        let data = try encoder.encode(File(formatVersion: version, repositories: updated, defaultCatalogSeeded: true))
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Use a separate, stable inode: atomic replacement changes the data file's inode.
    private static func withWriteLock<T>(for file: URL, _ body: () throws -> T) throws -> T {
        let parent = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let descriptor = open(file.path + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw failure("cannot open subscription lock") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw failure("cannot lock subscriptions") }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    /// Reload under the lock so two Workbench or dw processes cannot save stale copies.
    private mutating func change(_ edit: (inout [Record]) throws -> Bool) throws {
        let file = self.file
        let seedDefaultCatalog = self.seedDefaultCatalog
        let keys = self.keys
        let latest = try Self.withWriteLock(for: file) {
            var current = try Self(file: file, seedDefaultCatalog: seedDefaultCatalog, keys: keys)
            if try edit(&current.records) { try current.save(current.records) }
            return current.records
        }
        records = latest
    }

    public var subscriptions: [Subscription] {
        records.map { record in
            Subscription(url: URL(string: record.url)!, includePrereleases: record.includePrereleases,
                         lastSuccess: record.lastSuccess, lastError: record.lastError,
                         index: record.snapshot.flatMap { try? TweakRepository.parse($0) },
                         signature: record.sequence.flatMap { sequence in
                             record.expires.map { SignedState(sequence: sequence, expires: $0) }
                         },
                         requiresSignature: trustedKeys(for: record) != nil,
                         key: keys[record.url] != nil ? .builtIn
                             : record.addedKey.map { .added(fingerprint: Key.fingerprint($0)) } ?? .none)
        }
    }

    /// `key`: the publisher's key (raw 32 bytes). With one, the repository gets the default catalog's treatment:
    /// its index is used only with a valid, unexpired signature that is not older than the one saved.
    public mutating func add(_ rawURL: String, includePrereleases: Bool = false, key: Data? = nil) throws {
        let url = try TweakRepository.checkedURL(rawURL)
        try Self.checkAddedKey(key, for: url.absoluteString, builtIn: keys)
        try change { records in
            guard records.count < Self.maxSubscriptions else { throw Self.failure("at most 32 subscriptions") }
            guard !records.contains(where: { $0.url == url.absoluteString }) else { throw Self.failure("repository already added") }
            records.append(Record(url: url.absoluteString, includePrereleases: includePrereleases,
                                  lastSuccess: nil, lastError: nil, snapshot: nil, key: key?.base64EncodedString()))
            return true
        }
    }

    private static func checkAddedKey(_ key: Data?, for url: String, builtIn: [String: [Data]]) throws {
        guard let key else { return }
        guard key.count == 32 else { throw failure("a repository key is 32 bytes") }
        guard builtIn[url] == nil else { throw failure("this repository's key is built into Workbench and cannot be replaced") }
    }

    /// Sets, replaces or (with nil) removes the key the user added for a saved repository. Always the user's
    /// explicit act: nothing else changes a key. The saved statement was made under the old key, so it is
    /// dropped. With a new key the saved index then counts as never checked and nothing installs from it until
    /// the repository is checked again; the new key's sequence starts from whatever it signs first. With no key
    /// the repository is an unverified one from here on.
    public mutating func setKey(_ key: Data?, for rawURL: String) throws {
        let url = try TweakRepository.checkedURL(rawURL)
        try Self.checkAddedKey(key, for: url.absoluteString, builtIn: keys)
        guard keys[url.absoluteString] == nil else {
            throw Self.failure("this repository's key is built into Workbench and cannot be removed")
        }
        try change { records in
            guard let offset = records.firstIndex(where: { $0.url == url.absoluteString }) else {
                throw Self.failure("repository not found")
            }
            let encoded = key?.base64EncodedString()
            guard records[offset].key != encoded else { return false }
            records[offset].key = encoded
            records[offset].sequence = nil
            records[offset].expires = nil
            return true
        }
    }

    public mutating func remove(_ rawURL: String) throws {
        let url = try TweakRepository.checkedURL(rawURL)
        try change { records in
            let count = records.count
            records.removeAll { $0.url == url.absoluteString }
            guard records.count != count else { throw Self.failure("repository not found") }
            return true
        }
    }

    public mutating func setPrereleases(_ enabled: Bool, for rawURL: String) throws {
        let url = try TweakRepository.checkedURL(rawURL)
        try change { records in
            guard let offset = records.firstIndex(where: { $0.url == url.absoluteString }) else {
                throw Self.failure("repository not found")
            }
            records[offset].includePrereleases = enabled
            return true
        }
    }

    /// A failed fetch records its error while preserving the last valid index and fetch time. A repository with a
    /// pinned key also has to serve a signature for the index it sent: valid, not expired, and not older than the
    /// one already saved (a lower sequence, or the same sequence over different bytes, is an old or forged index).
    public mutating func refresh(fetcher: (URL, Int) throws -> Data, now: Date = Date(),
                                 shouldContinue: () -> Bool = { true },
                                 progress: (Int, Int) -> Void = { _, _ in }) throws {
        let targets = records.map { ($0.url, trustedKeys(for: $0)) }
        let builtIn = keys
        for (offset, (rawURL, trusted)) in targets.enumerated() {
            guard shouldContinue() else { break }
            let url = URL(string: rawURL)!
            var outcome: Result<(Data, TweakRepositorySignature.Statement?), Error>
            do {
                let bytes = try fetcher(url, TweakRepository.maxIndexBytes)
                _ = try TweakRepository.parse(bytes)
                var statement: TweakRepositorySignature.Statement?
                if let trusted {
                    let file = try fetcher(TweakRepositorySignature.url(for: url), TweakRepositorySignature.maxBytes)
                    statement = try TweakRepositorySignature.verify(index: bytes, signatureFile: file,
                                                                    publicKeys: trusted, now: now)
                }
                outcome = .success((bytes, statement))
            } catch {
                outcome = .failure(error)
            }
            try change { records in
                // Another process may have removed this source while its fetch was in flight.
                guard let current = records.firstIndex(where: { $0.url == rawURL }) else { return false }
                // Or changed its key: what was fetched was checked against the old one, or against none.
                guard (builtIn[rawURL] ?? records[current].addedKey.map { [$0] }) == trusted else { return false }
                // Judged under the lock, against what is saved now.
                if case let .success((bytes, statement?)) = outcome, let seen = records[current].sequence,
                   statement.sequence < seen || (statement.sequence == seen && records[current].snapshot != bytes) {
                    outcome = .failure(Self.failure("the index served is older than the one already saved (sequence \(statement.sequence), saved \(seen)); keeping the saved one"))
                }
                switch outcome {
                case let .success((bytes, statement)):
                    records[current].snapshot = bytes
                    records[current].lastSuccess = now
                    records[current].lastError = nil
                    records[current].sequence = statement?.sequence
                    records[current].expires = statement?.expires
                case let .failure(error):
                    let printable = error.localizedDescription.unicodeScalars.map {
                        CharacterSet.controlCharacters.contains($0) ? " " : String($0)
                    }.joined()
                    records[current].lastError = String(printable.prefix(500))
                }
                return true
            }
            progress(offset + 1, targets.count)
        }
    }

    public mutating func refresh(now: Date = Date(), shouldContinue: () -> Bool = { true },
                                 progress: (Int, Int) -> Void = { _, _ in }) throws {
        try refresh(fetcher: TweakRepository.fetchIndexData, now: now,
                    shouldContinue: shouldContinue, progress: progress)
    }

    /// Versions are candidates only. Package identity and bytes are checked later by the install review.
    /// A repository whose saved index can't be used (signature expired or never checked) offers none.
    public func updateCandidates(installed: [String: SemanticVersion], now: Date = Date()) -> [Candidate] {
        subscriptions.flatMap { subscription -> [Candidate] in
            guard let index = subscription.index, let fetchedAt = subscription.lastSuccess,
                  subscription.trust(now: now).blocksInstall == nil else { return [] }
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

    /// The update for one installed tweak: the highest version any saved repository lists above the installed one.
    public struct Update {
        public let installedVersion: SemanticVersion
        public let entry: TweakRepository.Entry
        public let repositoryURL: URL
        /// Other repositories listing that same version. With any, the choice of source is the user's to make.
        public let otherSources: [URL]
    }

    /// One `Update` per installed tweak that has one, by identifier. Nothing is fetched.
    public func updates(installed: [String: SemanticVersion], now: Date = Date()) -> [Update] {
        Dictionary(grouping: updateCandidates(installed: installed, now: now), by: \.entry.identifier)
            .values.compactMap { candidates -> Update? in
                guard let top = candidates.map(\.entry.version).max() else { return nil }
                let sources = candidates.filter { $0.entry.version == top }
                    .sorted { $0.repositoryURL.absoluteString < $1.repositoryURL.absoluteString }
                return Update(installedVersion: sources[0].installedVersion, entry: sources[0].entry,
                              repositoryURL: sources[0].repositoryURL,
                              otherSources: sources.dropFirst().map(\.repositoryURL))
            }
            .sorted { $0.entry.identifier < $1.entry.identifier }
    }

    /// One package chosen from the saved snapshots (`dw repo install`): the named version, or the highest one a
    /// repository lists. A prerelease needs that repository's prerelease setting, named or not. Nothing is
    /// fetched, and a tie between repositories is never broken here: the caller has to name one.
    public struct Selection {
        public let repositoryURL: URL
        public let entry: TweakRepository.Entry
    }

    public func select(identifier: String, version: SemanticVersion? = nil, from repository: String? = nil,
                       now: Date = Date()) throws -> Selection {
        func refuse(_ message: String) -> TweakRepository.Failure { .refused(message) }
        var pool = subscriptions
        if let repository {
            pool = pool.filter { $0.url.absoluteString == repository }
            guard !pool.isEmpty else { throw refuse("\(repository) is not a saved repository (dw repo list)") }
        }
        guard pool.contains(where: { $0.index != nil }) else {
            throw refuse("no repository index has been fetched yet; run dw repo check first")
        }
        let usable = pool.filter { $0.trust(now: now).blocksInstall == nil }
        if usable.isEmpty, let blocked = pool.first(where: { $0.index != nil }), let why = blocked.trust(now: now).blocksInstall {
            throw refuse("\(blocked.url.absoluteString): \(why) (dw repo check)")
        }
        pool = usable
        var found: [Selection] = [], listed: [(url: URL, version: SemanticVersion)] = [], needsPrerelease: [URL] = []
        for subscription in pool {
            let entries = (subscription.index?.packages ?? []).filter { $0.identifier == identifier }
            listed += entries.map { (subscription.url, $0.version) }
            let wanted = entries.filter { version == nil || $0.version == version }
            let allowed = wanted.filter { subscription.includePrereleases || !$0.version.isPrerelease }
            if let best = allowed.max(by: { $0.version < $1.version }) {
                found.append(Selection(repositoryURL: subscription.url, entry: best))
            } else if !wanted.isEmpty {
                needsPrerelease.append(subscription.url)
            }
        }
        if found.count == 1 { return found[0] }
        if found.count > 1 {
            throw refuse("\(identifier) is listed by \(found.count) repositories; name one with --from:\n"
                + found.map { "  \($0.repositoryURL.absoluteString) (\($0.entry.version))" }.joined(separator: "\n"))
        }
        if let url = needsPrerelease.first {
            throw refuse("\(identifier)\(version.map { " \($0)" } ?? "") is a prerelease; allow it with: dw repo prerelease \(url.absoluteString) on")
        }
        guard !listed.isEmpty else { throw refuse("no saved repository lists \(identifier) (dw repo check refreshes the indexes)") }
        let versions = listed.sorted { $0.version > $1.version }.map { "\($0.version)" }
        throw refuse("\(identifier) \(version.map { "\($0)" } ?? "") is not listed; listed versions: \(versions.joined(separator: ", "))")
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
