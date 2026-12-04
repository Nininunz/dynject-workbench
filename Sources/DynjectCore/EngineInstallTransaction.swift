import Darwin
import Foundation

/// Fixed-path, one-shot engine transaction. Only the VM executable currently calls this on a live root.
public enum EngineInstallTransaction {
    /// Test hook: leaves the durable journal pending, as an abrupt process exit would.
    public struct SimulatedInterruption: Error {}
    public struct Paths: Sendable {
        public let prefix: String
        public init(prefix: String = "") { self.prefix = prefix }
        public func path(_ absolute: String) -> String { prefix + absolute }
        public var receiptDirectory: String { path("/opt/dynject/share/release") }
        public var backupDirectory: String { path("/opt/dynject/share/release/backups") }
        public var stagingDirectory: String { path("/private/var/tmp") }
        public var config: String { path("/opt/dynject/etc/dynjectd.conf") }
        public var license: String { path("/opt/dynject/share/LICENSE") }
        public var files: [String: String] {
            ["dynjectd": path("/opt/dynject/bin/dynjectd"),
             "dynject_loader": path("/opt/dynject/bin/dynject_loader"),
             "amfid_state": path("/opt/dynject/bin/amfid_state"),
             "com.dynject.dynjectd.plist": path("/Library/LaunchDaemons/com.dynject.dynjectd.plist")]
        }
    }

    public struct Result: Sendable {
        public var version: SemanticVersion
        public var before: EngineRelease.InstallationState
        public var backupDirectory: String
        public var configSHA256: String
    }

    private struct Saved {
        let path: String
        let data: Data?
        let mode: mode_t
        let uid: uid_t
        let gid: gid_t
    }

    private struct Journal: Codable {
        struct Entry: Codable {
            var path: String
            var existed: Bool
            var sha256: String?
            var mode: UInt16
            var uid: UInt32
            var gid: UInt32
        }
        var formatVersion = 1
        var phase: String
        var entries: [Entry]
        var configSHA256: String?
        var wasMissing: Bool
    }

    private static func fail(_ why: String) -> EngineRelease.Failure { .refused("Engine install: \(why)") }
    private static func regular(_ path: String, limit: Int = 128 * 1024 * 1024) throws -> Data {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw fail("cannot open regular file: \(path)") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0, st.st_size <= limit else { throw fail("unsafe or oversized file: \(path)") }
        let data = try handle.readToEnd() ?? Data()
        guard data.count <= limit else { throw fail("file grew beyond limit: \(path)") }
        return data
    }

    private static func safeDirectory(_ path: String, owner: uid_t) throws {
        var current = ""
        for component in path.split(separator: "/") {
            current += "/" + component
            var st = stat()
            if lstat(current, &st) != 0 {
                guard mkdir(current, 0o755) == 0 else { throw fail("cannot create directory: \(current)") }
                guard lstat(current, &st) == 0 else { throw fail("cannot inspect directory: \(current)") }
            }
            let mode = st.st_mode
            let stickyRoot = st.st_uid == 0 && (mode & S_ISVTX) != 0
            guard (mode & S_IFMT) == S_IFDIR,
                  st.st_uid == owner || st.st_uid == 0,
                  (mode & 0o022) == 0 || stickyRoot else { throw fail("unsafe directory owner, mode, or link: \(current)") }
        }
    }

    private static func syncDirectory(_ path: String) throws {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw fail("cannot open directory for sync: \(path)") }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw fail("cannot sync directory: \(path)") }
    }

    private static func writeAtomic(_ data: Data, to path: String, mode: mode_t,
                                    uid: uid_t, gid: gid_t) throws {
        let parent = (path as NSString).deletingLastPathComponent
        try safeDirectory(parent, owner: uid)
        let temp = parent + "/.dynject-engine-" + UUID().uuidString
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw fail("cannot stage file beside \(path)") }
        var renamed = false
        defer { close(fd); if !renamed { unlink(temp) } }
        try data.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, start.advanced(by: offset), buffer.count - offset)
                guard written > 0 else { throw fail("could not write staged file") }
                offset += written
            }
        }
        guard fchown(fd, uid, gid) == 0, fchmod(fd, mode) == 0, fsync(fd) == 0 else {
            throw fail("could not set staged file ownership or mode")
        }
        guard sha256Hex(try regular(temp)) == sha256Hex(data) else { throw fail("staged file hash mismatch") }
        var existing = stat()
        if lstat(path, &existing) == 0, (existing.st_mode & S_IFMT) != S_IFREG {
            throw fail("refusing to replace a link or special file: \(path)")
        }
        guard rename(temp, path) == 0 else { throw fail("atomic replacement failed: \(path)") }
        renamed = true
        try syncDirectory(parent)
        guard sha256Hex(try regular(path)) == sha256Hex(data) else { throw fail("installed file hash mismatch: \(path)") }
    }

    private static func snapshot(_ path: String) throws -> Saved {
        var st = stat()
        guard lstat(path, &st) == 0 else {
            if errno == ENOENT { return Saved(path: path, data: nil, mode: 0o644, uid: getuid(), gid: getgid()) }
            throw fail("cannot inspect existing file: \(path)")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw fail("existing file is a link or special file: \(path)") }
        return Saved(path: path, data: try regular(path), mode: st.st_mode & 0o777, uid: st.st_uid, gid: st.st_gid)
    }

    private static func restore(_ saved: [Saved]) throws {
        for file in saved.reversed() {
            if let bytes = file.data {
                try writeAtomic(bytes, to: file.path, mode: file.mode, uid: file.uid, gid: file.gid)
            } else if unlink(file.path) != 0 && errno != ENOENT {
                throw fail("could not remove newly installed file during rollback: \(file.path)")
            } else {
                try syncDirectory((file.path as NSString).deletingLastPathComponent)
            }
        }
    }

    private static func allowedPaths(_ paths: Paths) -> Set<String> {
        Set(paths.files.values).union([paths.license, paths.config,
                                       paths.receiptDirectory + "/dynject-engine.json",
                                       paths.receiptDirectory + "/dynject-engine.json.sig"])
    }

    private static func journal(_ saved: [Saved], configSHA256: String?, wasMissing: Bool, phase: String) -> Journal {
        Journal(phase: phase, entries: saved.map {
            Journal.Entry(path: $0.path, existed: $0.data != nil, sha256: $0.data.map(sha256Hex),
                          mode: UInt16($0.mode), uid: $0.uid, gid: $0.gid)
        }, configSHA256: configSHA256, wasMissing: wasMissing)
    }

    private static func writeJournal(_ journal: Journal, backup: String, owner: uid_t, group: gid_t) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try writeAtomic(encoder.encode(journal), to: backup + "/index.json", mode: 0o600, uid: owner, gid: group)
        try syncDirectory(backup)
    }

    /// Restores any transaction left pending by a killed process or power loss. The caller holds the install lock.
    /// Backup paths are checked against the internal destination allowlist before a file is touched.
    public static func recoverPending(paths: Paths, publicKey: Data,
                                      restartAndCheck: (String, String?, Bool) throws -> Void) throws -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.backupDirectory) else { return [] }
        try safeDirectory(paths.backupDirectory, owner: getuid())
        var recovered: [String] = []
        for name in try fm.contentsOfDirectory(atPath: paths.backupDirectory).sorted() {
            guard UUID(uuidString: name) != nil else { throw fail("unexpected backup directory entry: \(name)") }
            let backup = paths.backupDirectory + "/" + name
            try safeDirectory(backup, owner: getuid())
            let indexPath = backup + "/index.json"
            guard fm.fileExists(atPath: indexPath) else { continue } // backup was incomplete before any installed write
            let index = try JSONDecoder().decode(Journal.self, from: regular(indexPath, limit: 64 * 1024))
            guard index.formatVersion == 1, ["pending", "committed", "rolledBack"].contains(index.phase),
                  (7...8).contains(index.entries.count),
                  Set(index.entries.map(\.path)).count == index.entries.count,
                  Set(index.entries.map(\.path)).isSubset(of: allowedPaths(paths)),
                  Set(index.entries.map(\.path)).isSuperset(of: Set(paths.files.values)) else {
                throw fail("invalid recovery journal: \(backup)")
            }
            guard index.phase == "pending" else { continue }
            let manifestData = try regular(backup + "/candidate-manifest.json", limit: EngineRelease.maxManifest)
            let signature = try regular(backup + "/candidate-manifest.sig", limit: 64)
            let manifest = try EngineRelease.verifyManifest(manifestData, signature: signature, publicKey: publicKey)
            let helper = backup + "/candidate-amfid_state"
            guard sha256Hex(try regular(helper)) == manifest.files["amfid_state"] else { throw fail("recovery helper hash mismatch") }
            var saved: [Saved] = []
            for (number, entry) in index.entries.enumerated() {
                let bytes: Data?
                if entry.existed {
                    let copy = try regular(backup + "/\(number)")
                    guard sha256Hex(copy) == entry.sha256 else { throw fail("backup copy hash mismatch") }
                    bytes = copy
                } else {
                    guard entry.sha256 == nil else { throw fail("invalid absent-file journal entry") }
                    bytes = nil
                }
                saved.append(Saved(path: entry.path, data: bytes, mode: mode_t(entry.mode), uid: entry.uid, gid: entry.gid))
            }
            try restore(saved)
            try restartAndCheck(helper, index.configSHA256, index.wasMissing)
            var finished = index
            finished.phase = "rolledBack"
            try writeJournal(finished, backup: backup, owner: getuid(), group: getgid())
            recovered.append(backup)
        }
        return recovered
    }

    /// `preflight` checks the extracted Mach-O signatures, entitlements, and plist.
    /// `restartAndCheck` receives a verified helper path, the old config hash, and whether the
    /// previous installation was missing. It runs after commit and rollback.
    public static func apply(packageDirectory: String, paths: Paths, publicKey: Data,
                             allowMigration: Bool, workbenchVersion: SemanticVersion?,
                             expectedManifestSHA256: String? = nil,
                             expectedInstallationFingerprint: String? = nil,
                             preflight: (String) throws -> Void,
                             restartAndCheck: (String, String?, Bool) throws -> Void,
                             interruptAfterWrite: ((Int) throws -> Void)? = nil) throws -> Result {
        try apply(packageDirectory: packageDirectory, paths: paths, publicKey: publicKey,
                  allowMigration: allowMigration, workbenchVersion: workbenchVersion,
                  expectedManifestSHA256: expectedManifestSHA256,
                  expectedInstallationFingerprint: expectedInstallationFingerprint,
                  preflight: preflight, restartAndCheck: restartAndCheck,
                  interruptAfterWrite: interruptAfterWrite, currentBuild: EngineRelease.currentBuild())
    }

    /// The transaction fixture is pinned to one signed build; CI may run on another build.
    /// The public entry point always supplies the machine's actual build.
    static func apply(packageDirectory: String, paths: Paths, publicKey: Data,
                      allowMigration: Bool, workbenchVersion: SemanticVersion?,
                      expectedManifestSHA256: String? = nil,
                      expectedInstallationFingerprint: String? = nil,
                      preflight: (String) throws -> Void,
                      restartAndCheck: (String, String?, Bool) throws -> Void,
                      interruptAfterWrite: ((Int) throws -> Void)? = nil,
                      currentBuild: String) throws -> Result {
        let fm = FileManager.default
        let owner = getuid(), group = getgid()
        try safeDirectory(paths.stagingDirectory, owner: owner)
        let staging = paths.stagingDirectory + "/dynject-engine-install-" + UUID().uuidString
        guard mkdir(staging, 0o700) == 0 else { throw fail("cannot create private staging directory") }
        defer { try? fm.removeItem(atPath: staging) }
        let copied = staging + "/assets"
        guard mkdir(copied, 0o700) == 0 else { throw fail("cannot create asset staging directory") }
        // Copy untrusted input once, then verify only the root-owned copy.
        for name in ["dynject-engine.json", "dynject-engine.json.sig"] {
            let source = (packageDirectory as NSString).appendingPathComponent(name)
            try writeAtomic(regular(source, limit: name.hasSuffix(".sig") ? 64 : 64 * 1024),
                            to: copied + "/" + name, mode: 0o600, uid: owner, gid: group)
        }
        let manifestData = try regular(copied + "/dynject-engine.json", limit: EngineRelease.maxManifest)
        if let expectedManifestSHA256, sha256Hex(manifestData) != expectedManifestSHA256 {
            throw fail("package manifest changed after review")
        }
        let signature = try regular(copied + "/dynject-engine.json.sig", limit: 64)
        let manifest = try EngineRelease.verifyManifest(manifestData, signature: signature, publicKey: publicKey)
        let archiveData = try regular((packageDirectory as NSString).appendingPathComponent(manifest.archiveName), limit: EngineRelease.maxArchive)
        try writeAtomic(archiveData, to: copied + "/" + manifest.archiveName, mode: 0o600, uid: owner, gid: group)
        let package = try EngineRelease.verifyLocalPackage(at: copied, publicKey: publicKey)
        let installed = EngineRelease.inspectInstallation(publicKey: publicKey, paths: paths.files,
                                                           receiptDirectory: paths.receiptDirectory, configPath: paths.config)
        if let expectedInstallationFingerprint,
           EngineRelease.installationFingerprint(installed) != expectedInstallationFingerprint {
            throw fail("installed engine changed after review")
        }
        _ = try EngineRelease.plan(package, installation: installed,
                                   currentBuild: currentBuild, workbenchVersion: workbenchVersion)
        if installed.state == .modified || installed.state == .unmanaged {
            guard allowMigration else { throw fail("migration review is required for \(installed.state.rawValue) engine") }
        }

        let extracted = staging + "/contents"
        let unzip = try ProcessRunner.run("/usr/bin/ditto", ["-x", "-k", "--norsrc", "--noextattr", "--noqtn", "--noacl",
                                                       copied + "/" + manifest.archiveName, extracted])
        guard unzip.status == 0 else { throw fail("could not extract verified archive") }
        let folder = extracted + "/dynject-engine"
        guard Set(try fm.contentsOfDirectory(atPath: folder)) == Set(EngineRelease.fileNames) else { throw fail("extracted layout changed") }
        for name in EngineRelease.fileNames {
            guard sha256Hex(try regular(folder + "/" + name)) == manifest.files[name] else { throw fail("extracted file changed: \(name)") }
        }
        try preflight(folder)

        let stillInstalled = EngineRelease.inspectInstallation(publicKey: publicKey, paths: paths.files,
                                                                receiptDirectory: paths.receiptDirectory, configPath: paths.config)
        guard EngineRelease.installationFingerprint(stillInstalled) == EngineRelease.installationFingerprint(installed) else {
            throw fail("installed engine changed during install preparation")
        }

        let existingConfig = try snapshot(paths.config)
        let configBefore = existingConfig.data.map(sha256Hex)
        var incoming: [(String, Data, mode_t)] = []
        for name in EngineRelease.fileNames {
            if name == "dynjectd.conf.example" { continue }
            let destination = name == "LICENSE" ? paths.license : paths.files[name]!
            let mode: mode_t = ["dynjectd", "dynject_loader", "amfid_state"].contains(name) ? 0o755 : 0o644
            incoming.append((destination, try regular(folder + "/" + name), mode))
        }
        if existingConfig.data == nil {
            incoming.append((paths.config, try regular(folder + "/dynjectd.conf.example"), 0o644))
        }
        incoming.append((paths.receiptDirectory + "/dynject-engine.json", manifestData, 0o644))
        incoming.append((paths.receiptDirectory + "/dynject-engine.json.sig", signature, 0o644))

        // A durable backup is made and checked before any installed file changes.
        try safeDirectory(paths.backupDirectory, owner: owner)
        let backup = paths.backupDirectory + "/" + UUID().uuidString
        guard mkdir(backup, 0o700) == 0 else { throw fail("cannot create backup directory") }
        try syncDirectory(paths.backupDirectory)
        var saved: [Saved] = []
        for (index, entry) in incoming.enumerated() {
            let original = try snapshot(entry.0)
            saved.append(original)
            if let bytes = original.data {
                let name = backup + "/\(index)"
                try writeAtomic(bytes, to: name, mode: 0o600, uid: owner, gid: group)
                guard sha256Hex(try regular(name)) == sha256Hex(bytes) else { throw fail("backup verification failed") }
            }
        }

        let helper = backup + "/candidate-amfid_state"
        let helperData = try regular(folder + "/amfid_state")
        guard sha256Hex(helperData) == manifest.files["amfid_state"] else { throw fail("recovery helper changed") }
        try writeAtomic(helperData, to: helper, mode: 0o700, uid: owner, gid: group)
        try writeAtomic(manifestData, to: backup + "/candidate-manifest.json", mode: 0o600, uid: owner, gid: group)
        try writeAtomic(signature, to: backup + "/candidate-manifest.sig", mode: 0o600, uid: owner, gid: group)
        var index = journal(saved, configSHA256: configBefore, wasMissing: installed.state == .missing, phase: "pending")
        try writeJournal(index, backup: backup, owner: owner, group: group)

        do {
            for (number, entry) in incoming.enumerated() {
                try writeAtomic(entry.1, to: entry.0, mode: entry.2, uid: owner, gid: group)
                try interruptAfterWrite?(number + 1)
            }
            guard (try snapshot(paths.config)).data.map(sha256Hex) == (configBefore ?? manifest.files["dynjectd.conf.example"]) else {
                throw fail("live config hash changed unexpectedly")
            }
            try restartAndCheck(helper, configBefore, installed.state == .missing)
            index.phase = "committed"
            try writeJournal(index, backup: backup, owner: owner, group: group)
            return Result(version: manifest.version, before: installed.state, backupDirectory: backup,
                          configSHA256: configBefore ?? manifest.files["dynjectd.conf.example"]!)
        } catch is SimulatedInterruption {
            throw SimulatedInterruption()
        } catch {
            let original = error
            do {
                try restore(saved)
                try restartAndCheck(helper, configBefore, installed.state == .missing)
                index.phase = "rolledBack"
                try writeJournal(index, backup: backup, owner: owner, group: group)
            } catch {
                throw fail("install failed (\(original.localizedDescription)); rollback also failed (\(error.localizedDescription)); backup: \(backup)")
            }
            throw fail("install failed and verified rollback completed: \(original.localizedDescription); backup: \(backup)")
        }
    }
}
