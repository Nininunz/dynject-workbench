import CryptoKit
import CoreFoundation
import Darwin
import Foundation

/// Read-only verification of the first-party engine release format. The installer must repeat these checks.
public enum EngineRelease {
    public enum Failure: Error, LocalizedError {
        case refused(String)
        public var errorDescription: String? { if case let .refused(message) = self { return message }; return nil }
    }

    public static let fileNames = ["dynjectd", "dynject_loader", "amfid_state",
                                   "com.dynject.dynjectd.plist", "dynjectd.conf.example", "LICENSE"]
    public static let maxManifest = 64 * 1024
    public static let maxArchive = 64 * 1024 * 1024
    public static let maxUnpacked: UInt64 = 128 * 1024 * 1024

    /// First-party release key; SHA-256 of these raw bytes is
    /// 1bfdef7ac53f10fbba710dc4e41d2177fd60814c53918ed88caf8ddf405e5dba.
    /// No CLI flag, downloaded field, or environment variable may replace this key.
    public static let pinnedPublicKey: Data? = Data(base64Encoded: "DO8rcTf/0LTTh6IyIv75LfTRA6EQ3zge1vILhY603kk=")

    public struct Manifest: Equatable, Sendable {
        public var version: SemanticVersion
        public var minimumWorkbenchVersion: SemanticVersion
        public var sourceCommit: String
        public var macOSBuild: String
        public var archiveName: String
        public var archiveSize: Int
        public var archiveSHA256: String
        public var files: [String: String]
    }

    private static func refuse(_ message: String) -> Failure { .refused("Engine release: \(message)") }
    private static func keys(_ object: [String: Any], _ expected: Set<String>) throws {
        guard Set(object.keys) == expected else { throw refuse("unexpected or missing manifest fields") }
    }
    private static func hex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    /// Checks duplicate keys before Foundation's JSON parser can silently keep one value.
    private struct DuplicateKeyScanner {
        let bytes: [UInt8]
        var offset = 0
        init(_ data: Data) { bytes = Array(data) }
        mutating func white() { while offset < bytes.count && [9, 10, 13, 32].contains(bytes[offset]) { offset += 1 } }
        mutating func take(_ byte: UInt8) throws {
            white()
            guard offset < bytes.count, bytes[offset] == byte else { throw EngineRelease.refuse("malformed JSON") }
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
                          let text = list.first else { throw EngineRelease.refuse("malformed JSON string") }
                    return text
                }
                if b < 32 { throw EngineRelease.refuse("control character in JSON string") }
            }
            throw EngineRelease.refuse("unterminated JSON string")
        }
        mutating func value(depth: Int = 0) throws {
            guard depth <= 12 else { throw EngineRelease.refuse("JSON nesting too deep") }
            white()
            guard offset < bytes.count else { throw EngineRelease.refuse("truncated JSON") }
            switch bytes[offset] {
            case 123:
                offset += 1
                var seen = Set<String>()
                white()
                if offset < bytes.count, bytes[offset] == 125 { offset += 1; return }
                while true {
                    let key = try string()
                    guard seen.insert(key).inserted else { throw EngineRelease.refuse("duplicate JSON key: \(key)") }
                    try take(58)
                    try value(depth: depth + 1)
                    white()
                    guard offset < bytes.count else { throw EngineRelease.refuse("truncated JSON") }
                    let separator = bytes[offset]
                    offset += 1
                    if separator == 125 { return }
                    guard separator == 44 else { throw EngineRelease.refuse("malformed JSON object") }
                }
            case 91:
                offset += 1
                white()
                if offset < bytes.count, bytes[offset] == 93 { offset += 1; return }
                while true {
                    try value(depth: depth + 1)
                    white()
                    guard offset < bytes.count else { throw EngineRelease.refuse("truncated JSON") }
                    let separator = bytes[offset]
                    offset += 1
                    if separator == 93 { return }
                    guard separator == 44 else { throw EngineRelease.refuse("malformed JSON array") }
                }
            case 34: _ = try string()
            default:
                let start = offset
                while offset < bytes.count && ![9, 10, 13, 32, 44, 93, 125].contains(bytes[offset]) { offset += 1 }
                guard offset > start else { throw EngineRelease.refuse("malformed JSON value") }
            }
        }
        mutating func scan() throws {
            try value()
            white()
            guard offset == bytes.count else { throw EngineRelease.refuse("trailing JSON data") }
        }
    }

    public static func verifyManifest(_ data: Data, signature: Data, publicKey: Data) throws -> Manifest {
        guard data.count <= maxManifest, signature.count == 64, publicKey.count == 32 else {
            throw refuse("manifest, signature, or key exceeds its size limit")
        }
        var scanner = DuplicateKeyScanner(data)
        try scanner.scan()
        let key: Curve25519.Signing.PublicKey
        do { key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey) }
        catch { throw refuse("invalid pinned public key") }
        guard key.isValidSignature(signature, for: data) else { throw refuse("signature verification failed") }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw refuse("invalid manifest JSON") }
        try keys(object, ["formatVersion", "product", "version", "sourceCommit", "minimumWorkbenchVersion", "platform", "archive", "files"])
        guard let formatNumber = object["formatVersion"] as? NSNumber,
              CFGetTypeID(formatNumber) != CFBooleanGetTypeID(), formatNumber.intValue == 1,
              object["product"] as? String == "dynject-engine",
              let versionText = object["version"] as? String, let version = SemanticVersion(versionText),
              let minimumText = object["minimumWorkbenchVersion"] as? String,
              let minimum = SemanticVersion(minimumText),
              let commit = object["sourceCommit"] as? String, hex(commit, count: 40),
              let platform = object["platform"] as? [String: Any],
              let archive = object["archive"] as? [String: Any],
              let files = object["files"] as? [String: String] else { throw refuse("invalid manifest field") }
        try keys(platform, ["macOSBuild", "architecture"])
        try keys(archive, ["name", "size", "sha256"])
        guard let build = platform["macOSBuild"] as? String, build == "26B131",
              platform["architecture"] as? String == "arm64e",
              let name = archive["name"] as? String,
              name == "dynject-engine-\(versionText)-\(build)-arm64e.zip",
              let sizeNumber = archive["size"] as? NSNumber,
              CFGetTypeID(sizeNumber) != CFBooleanGetTypeID(),
              let size = archive["size"] as? Int, size > 0, size <= maxArchive,
              let hash = archive["sha256"] as? String, hex(hash, count: 64),
              Set(files.keys) == Set(fileNames), files.values.allSatisfy({ hex($0, count: 64) }) else {
            throw refuse("invalid platform, archive, or file hashes")
        }
        return Manifest(version: version, minimumWorkbenchVersion: minimum, sourceCommit: commit,
                        macOSBuild: build, archiveName: name, archiveSize: size, archiveSHA256: hash, files: files)
    }

    public static func verifyArchive(_ data: Data, for manifest: Manifest) throws {
        guard data.count == manifest.archiveSize, data.count <= maxArchive,
              sha256Hex(data) == manifest.archiveSHA256 else { throw refuse("archive size or SHA-256 mismatch") }
        try checkExactZip(data)
    }

    /// The release producer writes six plain files with no ZIP extras, comments, prefix, or data descriptors.
    /// Check central and local records against each other before ditto sees any archive bytes.
    private static func checkExactZip(_ data: Data) throws {
        let bytes = [UInt8](data)
        func u16(_ at: Int) throws -> Int {
            guard at >= 0, at + 2 <= bytes.count else { throw refuse("truncated ZIP header") }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8
        }
        func u32(_ at: Int) throws -> Int {
            guard at >= 0, at + 4 <= bytes.count else { throw refuse("truncated ZIP header") }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
        }
        guard bytes.count >= 22 else { throw refuse("truncated ZIP") }
        let end = bytes.count - 22
        guard try u32(end) == 0x0605_4B50,
              try u16(end + 4) == 0, try u16(end + 6) == 0,
              try u16(end + 8) == fileNames.count, try u16(end + 10) == fileNames.count,
              try u16(end + 20) == 0 else { throw refuse("ZIP end record is not the fixed v1 layout") }
        let directorySize = try u32(end + 12), directory = try u32(end + 16)
        guard directory != 0xFFFF_FFFF, directory + directorySize == end else { throw refuse("ZIP central directory is invalid") }
        var cursor = directory, payloadEnd = 0, total = 0
        var names = Set<String>()
        for _ in fileNames {
            guard try u32(cursor) == 0x0201_4B50 else { throw refuse("ZIP central entry is invalid") }
            let madeBy = try u16(cursor + 4), needed = try u16(cursor + 6), flags = try u16(cursor + 8)
            let method = try u16(cursor + 10), crc = try u32(cursor + 16)
            let compressed = try u32(cursor + 20), unpacked = try u32(cursor + 24)
            let nameLength = try u16(cursor + 28), extra = try u16(cursor + 30), comment = try u16(cursor + 32)
            let disk = try u16(cursor + 34), mode = try u32(cursor + 38) >> 16, local = try u32(cursor + 42)
            guard madeBy >> 8 == 3, needed <= 20, flags & ~0x800 == 0,
                  method == 0 || method == 8, compressed != 0xFFFF_FFFF, unpacked != 0xFFFF_FFFF,
                  extra == 0, comment == 0, disk == 0, mode & 0o170000 == 0o100000,
                  nameLength > 0, cursor + 46 + nameLength <= end else {
                throw refuse("ZIP entry uses unsupported metadata or size")
            }
            let rawName = Array(bytes[(cursor + 46)..<(cursor + 46 + nameLength)])
            guard let name = String(bytes: rawName, encoding: .utf8),
                  Set(fileNames.map { "dynject-engine/" + $0 }).contains(name),
                  names.insert(name).inserted else { throw refuse("ZIP has an unexpected or duplicate file") }
            try TweakPackage.checkName(name)
            guard local == payloadEnd,
                  try u32(local) == 0x0403_4B50,
                  try u16(local + 6) == flags, try u16(local + 8) == method,
                  try u32(local + 14) == crc, try u32(local + 18) == compressed, try u32(local + 22) == unpacked,
                  try u16(local + 26) == nameLength, try u16(local + 28) == 0,
                  local + 30 + nameLength + compressed <= directory,
                  Array(bytes[(local + 30)..<(local + 30 + nameLength)]) == rawName else {
                throw refuse("ZIP local header differs from its central entry")
            }
            total += unpacked
            guard total <= Int(maxUnpacked) else { throw refuse("ZIP exceeds unpacked size limit") }
            payloadEnd = local + 30 + nameLength + compressed
            cursor += 46 + nameLength
        }
        guard cursor == end, payloadEnd == directory else { throw refuse("ZIP has extra or overlapping data") }
    }

    /// Reads an existing regular file without following a link. The limits are checked before and after reading.
    private static func read(_ path: String, limit: Int) throws -> Data {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw refuse("cannot open regular file: \(path)") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0, info.st_size <= limit else { throw refuse("invalid or oversized file: \(path)") }
        let data = try handle.readToEnd() ?? Data()
        guard data.count <= limit else { throw refuse("file grew beyond limit: \(path)") }
        return data
    }

    public struct Package: Sendable {
        public var manifest: Manifest
        public var manifestSHA256: String
        public var archiveSHA256: String
        public var directory: String
    }

    /// Verifies all three local assets and every extracted file. Staging is private and removed before return.
    public static func verifyLocalPackage(at directory: String, publicKey: Data) throws -> Package {
        let base = URL(fileURLWithPath: directory, isDirectory: true)
        let manifestData = try read(base.appendingPathComponent("dynject-engine.json").path, limit: maxManifest)
        let signature = try read(base.appendingPathComponent("dynject-engine.json.sig").path, limit: 64)
        let manifest = try verifyManifest(manifestData, signature: signature, publicKey: publicKey)
        let archive = try read(base.appendingPathComponent(manifest.archiveName).path, limit: maxArchive)
        try verifyArchive(archive, for: manifest)

        let fm = FileManager.default
        let staging = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("dynject-engine-verify-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let copy = staging.appendingPathComponent("package.zip")
        try archive.write(to: copy, options: .atomic)
        let extracted = staging.appendingPathComponent("contents", isDirectory: true)
        let result = try ProcessRunner.run("/usr/bin/ditto", ["-x", "-k", "--norsrc", "--noextattr", "--noqtn", "--noacl", copy.path, extracted.path])
        guard result.status == 0 else { throw refuse("could not extract archive") }
        let top = extracted.appendingPathComponent("dynject-engine", isDirectory: true)
        guard try fm.contentsOfDirectory(atPath: extracted.path) == ["dynject-engine"],
              Set(try fm.contentsOfDirectory(atPath: top.path)) == Set(fileNames) else {
            throw refuse("extracted package layout differs from manifest")
        }
        for name in fileNames {
            let path = top.appendingPathComponent(name).path
            let bytes = try read(path, limit: Int(maxUnpacked))
            guard sha256Hex(bytes) == manifest.files[name] else { throw refuse("extracted file hash mismatch: \(name)") }
        }
        return Package(manifest: manifest, manifestSHA256: sha256Hex(manifestData),
                       archiveSHA256: manifest.archiveSHA256, directory: directory)
    }

    public enum InstallationState: String, Sendable { case missing, managed, modified, unmanaged }
    public struct Installation: Sendable {
        public var state: InstallationState
        public var version: SemanticVersion?
        public var hashes: [String: String]
        public var configSHA256: String?
        public var detail: String
    }

    /// Stable digest of the installed state shown during review, including missing files.
    public static func installationFingerprint(_ installation: Installation) -> String {
        let components = [installation.state.rawValue, installation.version?.description ?? "absent",
                          installation.configSHA256 ?? "absent"] +
            installedPaths.keys.sorted().map { "\($0):\(installation.hashes[$0] ?? "absent")" }
        return sha256Hex(Data(components.joined(separator: "\n").utf8))
    }

    /// The four files determining engine identity. The example and license do not determine managed state.
    public static let installedPaths: [String: String] = [
        "dynjectd": "/opt/dynject/bin/dynjectd",
        "dynject_loader": "/opt/dynject/bin/dynject_loader",
        "amfid_state": "/opt/dynject/bin/amfid_state",
        "com.dynject.dynjectd.plist": "/Library/LaunchDaemons/com.dynject.dynjectd.plist",
    ]

    public static func inspectInstallation(publicKey: Data, paths: [String: String] = installedPaths,
                                           receiptDirectory: String = "/opt/dynject/share/release",
                                           configPath: String = "/opt/dynject/etc/dynjectd.conf") -> Installation {
        var hashes: [String: String] = [:]
        var present = 0
        for (name, path) in paths {
            var info = stat()
            if lstat(path, &info) == 0 {
                present += 1
                if let data = try? read(path, limit: 32 * 1024 * 1024) { hashes[name] = sha256Hex(data) }
            }
        }
        let configHash = (try? read(configPath, limit: 32 * 1024 * 1024)).map(sha256Hex)
        let receipt = URL(fileURLWithPath: receiptDirectory, isDirectory: true)
        let receiptPath = receipt.appendingPathComponent("dynject-engine.json").path
        let signaturePath = receipt.appendingPathComponent("dynject-engine.json.sig").path
        let hasReceipt = FileManager.default.fileExists(atPath: receiptPath) || FileManager.default.fileExists(atPath: signaturePath)
        if !hasReceipt {
            if present == 0 { return Installation(state: .missing, version: nil, hashes: hashes, configSHA256: configHash, detail: "no engine files or receipt") }
            let state: InstallationState = present == paths.count && hashes.count == paths.count ? .unmanaged : .modified
            return Installation(state: state, version: nil, hashes: hashes, configSHA256: configHash,
                                detail: state == .unmanaged ? "engine files have no signed receipt" : "engine files are missing or unreadable")
        }
        guard let data = try? read(receiptPath, limit: maxManifest),
              let signature = try? read(signaturePath, limit: 64),
              let manifest = try? verifyManifest(data, signature: signature, publicKey: publicKey),
              hashes.count == paths.count,
              paths.keys.allSatisfy({ hashes[$0] == manifest.files[$0] }) else {
            return Installation(state: .modified, version: nil, hashes: hashes, configSHA256: configHash,
                                detail: "signed receipt or installed engine files do not match")
        }
        return Installation(state: .managed, version: manifest.version, hashes: hashes,
                            configSHA256: configHash, detail: "signed receipt and installed files match")
    }

    /// `workbenchVersion` is the app or `dw` doing the review. The root installer passes nil: it is replaced by
    /// hand and rarely, so it answers for the signed format (`formatVersion`), not for a Workbench release number.
    public static func plan(_ package: Package, installation: Installation, currentBuild: String,
                            workbenchVersion: SemanticVersion?) throws -> String {
        let manifest = package.manifest
        guard manifest.macOSBuild == currentBuild else { throw refuse("package targets macOS build \(manifest.macOSBuild), current build is \(currentBuild)") }
        if let workbenchVersion, workbenchVersion < manifest.minimumWorkbenchVersion {
            throw refuse("package requires Workbench \(manifest.minimumWorkbenchVersion); this is \(workbenchVersion)")
        }
        if installation.state == .managed, let installed = installation.version, manifest.version <= installed {
            throw refuse("package version \(manifest.version) is not newer than installed \(installed)")
        }
        let transition = installation.state == .missing ? "fresh install" : installation.state == .managed ? "update" : "migration review required"
        return "engine \(manifest.version) (\(transition)); current: \(installation.state.rawValue); archive SHA-256: \(package.archiveSHA256); config SHA-256: \(installation.configSHA256 ?? "absent"); no files changed"
    }

    public static func currentBuild() throws -> String {
        let result = try ProcessRunner.run("/usr/bin/sw_vers", ["-buildVersion"])
        guard result.status == 0 else { throw refuse("could not read macOS build") }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
