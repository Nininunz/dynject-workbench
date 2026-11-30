import CoreFoundation
import Foundation

/// Read-only v1 repository index. Its claims do not authorize a tweak install.
public enum TweakRepository {
    public enum Failure: Error, LocalizedError {
        case refused(String)
        public var errorDescription: String? { if case let .refused(message) = self { return message }; return nil }
    }

    public static let maxIndexBytes = 1 << 20
    public static let maxEntries = 2_000
    public static let maxPackageBytes = 200 << 20

    public struct Entry: Equatable, Sendable {
        public let identifier: String
        public let name: String
        public let summary: String
        public let version: SemanticVersion
        public let url: URL
        public let sha256: String
        public let size: Int
    }

    public struct Index: Equatable, Sendable {
        public let name: String
        public let packages: [Entry]
    }

    private static func refuse(_ reason: String) -> Failure { .refused("Tweak repository: \(reason)") }
    private static func keys(_ object: [String: Any], _ expected: Set<String>) throws {
        guard Set(object.keys) == expected else { throw refuse("unexpected or missing fields") }
    }

    private static func display(_ value: Any?, maxBytes: Int, allowEmpty: Bool = false) -> String? {
        guard let text = value as? String, (allowEmpty || !text.isEmpty),
              text.utf8.count <= maxBytes,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return text
    }

    /// The URL is a user choice or an untrusted index claim, never a local path or an authorization token.
    public static func checkedURL(_ raw: String, package: Bool = false) throws -> URL {
        guard raw.utf8.count <= 2_048, raw.utf8.allSatisfy({ $0 > 32 && $0 != 127 }),
              let parts = URLComponents(string: raw),
              parts.scheme == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let url = parts.url, url.absoluteString.utf8.count <= 2_048,
              (!package || url.path.hasSuffix(".dwtweak")) else {
            throw refuse("expected an HTTPS \(package ? "package" : "index") URL without credentials, query or fragment")
        }
        return url
    }

    private static func hex(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    /// Detect duplicate keys before Foundation's JSON parser can silently keep one of them.
    private struct DuplicateKeyScanner {
        let bytes: [UInt8]
        var offset = 0
        init(_ data: Data) { bytes = Array(data) }
        mutating func white() { while offset < bytes.count && [9, 10, 13, 32].contains(bytes[offset]) { offset += 1 } }
        mutating func take(_ byte: UInt8) throws {
            white()
            guard offset < bytes.count, bytes[offset] == byte else { throw TweakRepository.refuse("malformed JSON") }
            offset += 1
        }
        mutating func string() throws -> String {
            white()
            let start = offset
            try take(34)
            var escaped = false
            while offset < bytes.count {
                let b = bytes[offset]
                offset += 1
                if escaped { escaped = false; continue }
                if b == 92 { escaped = true; continue }
                if b == 34 {
                    let wrapped = Data([91] + bytes[start..<offset] + [93])
                    guard let list = try? JSONSerialization.jsonObject(with: wrapped) as? [String],
                          let text = list.first else { throw TweakRepository.refuse("malformed JSON string") }
                    return text
                }
                if b < 32 { throw TweakRepository.refuse("control character in JSON string") }
            }
            throw TweakRepository.refuse("unterminated JSON string")
        }
        mutating func value(depth: Int = 0) throws {
            guard depth <= 12 else { throw TweakRepository.refuse("JSON nesting too deep") }
            white()
            guard offset < bytes.count else { throw TweakRepository.refuse("truncated JSON") }
            switch bytes[offset] {
            case 123:
                offset += 1
                var seen = Set<String>()
                white()
                if offset < bytes.count, bytes[offset] == 125 { offset += 1; return }
                while true {
                    let key = try string()
                    guard seen.insert(key).inserted else { throw TweakRepository.refuse("duplicate JSON key: \(key)") }
                    try take(58)
                    try value(depth: depth + 1)
                    white()
                    guard offset < bytes.count else { throw TweakRepository.refuse("truncated JSON") }
                    let separator = bytes[offset]
                    offset += 1
                    if separator == 125 { return }
                    guard separator == 44 else { throw TweakRepository.refuse("malformed JSON object") }
                }
            case 91:
                offset += 1
                white()
                if offset < bytes.count, bytes[offset] == 93 { offset += 1; return }
                while true {
                    try value(depth: depth + 1)
                    white()
                    guard offset < bytes.count else { throw TweakRepository.refuse("truncated JSON") }
                    let separator = bytes[offset]
                    offset += 1
                    if separator == 93 { return }
                    guard separator == 44 else { throw TweakRepository.refuse("malformed JSON array") }
                }
            case 34: _ = try string()
            default:
                let start = offset
                while offset < bytes.count && ![9, 10, 13, 32, 44, 93, 125].contains(bytes[offset]) { offset += 1 }
                guard offset > start else { throw TweakRepository.refuse("malformed JSON value") }
            }
        }
        mutating func scan() throws {
            try value()
            white()
            guard offset == bytes.count else { throw TweakRepository.refuse("trailing JSON data") }
        }
    }

    public static func parse(_ data: Data) throws -> Index {
        guard data.count <= maxIndexBytes, String(data: data, encoding: .utf8) != nil else {
            throw refuse("index exceeds 1 MiB or is not UTF-8")
        }
        var scanner = DuplicateKeyScanner(data)
        try scanner.scan()
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw refuse("invalid index JSON")
        }
        try keys(root, ["formatVersion", "name", "packages"])
        guard let format = root["formatVersion"] as? NSNumber,
              CFGetTypeID(format) != CFBooleanGetTypeID(), format.stringValue == "1",
              let name = display(root["name"], maxBytes: 120),
              let rawPackages = root["packages"] as? [[String: Any]],
              rawPackages.count <= maxEntries else { throw refuse("invalid index fields or package count") }
        var packages: [Entry] = []
        var seen = Set<String>()
        for raw in rawPackages {
            try keys(raw, ["identifier", "name", "summary", "version", "url", "sha256", "size"])
            guard let identifier = raw["identifier"] as? String, identifier.utf8.count <= 255,
                  identifier.range(of: "^[A-Za-z0-9][A-Za-z0-9.-]*$", options: .regularExpression) != nil,
                  let packageName = display(raw["name"], maxBytes: 120),
                  let summary = display(raw["summary"], maxBytes: 500, allowEmpty: true),
                  let versionText = raw["version"] as? String, versionText.utf8.count <= 120,
                  let version = SemanticVersion(versionText),
                  let urlText = raw["url"] as? String,
                  let digest = raw["sha256"] as? String, hex(digest),
                  let sizeNumber = raw["size"] as? NSNumber,
                  CFGetTypeID(sizeNumber) != CFBooleanGetTypeID(),
                  let size = raw["size"] as? Int, sizeNumber.stringValue == String(size),
                  size > 0, size <= maxPackageBytes else {
                throw refuse("invalid package fields")
            }
            let url = try checkedURL(urlText, package: true)
            guard seen.insert("\(identifier)\u{0}\(version)").inserted else {
                throw refuse("duplicate package version: \(identifier) \(version)")
            }
            packages.append(Entry(identifier: identifier, name: packageName, summary: summary,
                                  version: version, url: url, sha256: digest, size: size))
        }
        return Index(name: name, packages: packages)
    }

    public static func inspect(_ url: URL) throws -> Index {
        try inspect(url, fetcher: fetch)
    }

    /// Injectable transport lets tests exercise the same read-only path without network access.
    static func inspect(_ url: URL, fetcher: (URL, Int) throws -> Data) throws -> Index {
        let checked = try checkedURL(url.absoluteString)
        return try parse(fetcher(checked, maxIndexBytes))
    }

    public static func fetchIndexData(_ url: URL, limit: Int) throws -> Data {
        let checked = try checkedURL(url.absoluteString)
        return try fetch(checked, limit: limit)
    }

    private static func fetch(_ url: URL, limit: Int) throws -> Data {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("dynject-repo-fetch-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let output = folder.appendingPathComponent("index.json")
        let result = try ProcessRunner.run("/usr/bin/curl", [
            "--fail", "--silent", "--show-error", "--proto", "=https",
            "--max-redirs", "0", "--connect-timeout", "15",
            "--max-time", "25", "--max-filesize", String(limit),
            "--user-agent", "dynject-workbench/\(WorkbenchInfo.version)",
            "--header", "Accept: application/json", "--write-out", "%{http_code}", "--output", output.path,
            url.absoluteString,
        ])
        guard result.status == 0, result.stdout == "200",
              let size = (try? fm.attributesOfItem(atPath: output.path)[.size]) as? NSNumber,
              size.intValue <= limit else { throw refuse("HTTPS index fetch failed or exceeded 1 MiB") }
        return try Data(contentsOf: output)
    }
}
