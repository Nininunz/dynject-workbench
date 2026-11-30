import Darwin
import Foundation

/// Fixed-path, one-shot engine transaction. Only the VM executable currently calls this on a live root.
public enum EngineInstallTransaction {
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
            }
        }
    }

    /// `preflight` checks the extracted Mach-O signatures, entitlements, and plist.
    /// `restartAndCheck` receives the verified root-owned extracted folder, restarts the daemon,
    /// and proves health; it runs again after rollback (which may remove a newly added helper).
    public static func apply(packageDirectory: String, paths: Paths, publicKey: Data,
                             allowMigration: Bool, workbenchVersion: SemanticVersion,
                             preflight: (String) throws -> Void,
                             restartAndCheck: (String) throws -> Void) throws -> Result {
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
        let signature = try regular(copied + "/dynject-engine.json.sig", limit: 64)
        let manifest = try EngineRelease.verifyManifest(manifestData, signature: signature, publicKey: publicKey)
        let archiveData = try regular((packageDirectory as NSString).appendingPathComponent(manifest.archiveName), limit: EngineRelease.maxArchive)
        try writeAtomic(archiveData, to: copied + "/" + manifest.archiveName, mode: 0o600, uid: owner, gid: group)
        let package = try EngineRelease.verifyLocalPackage(at: copied, publicKey: publicKey)
        let installed = EngineRelease.inspectInstallation(publicKey: publicKey, paths: paths.files,
                                                           receiptDirectory: paths.receiptDirectory, configPath: paths.config)
        _ = try EngineRelease.plan(package, installation: installed,
                                   currentBuild: EngineRelease.currentBuild(), workbenchVersion: workbenchVersion)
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

        do {
            for (path, bytes, mode) in incoming { try writeAtomic(bytes, to: path, mode: mode, uid: owner, gid: group) }
            guard (try snapshot(paths.config)).data.map(sha256Hex) == (configBefore ?? manifest.files["dynjectd.conf.example"]) else {
                throw fail("live config hash changed unexpectedly")
            }
            try restartAndCheck(folder)
            return Result(version: manifest.version, before: installed.state, backupDirectory: backup,
                          configSHA256: configBefore ?? manifest.files["dynjectd.conf.example"]!)
        } catch {
            let original = error
            do {
                try restore(saved)
                try restartAndCheck(folder)
            } catch {
                throw fail("install failed (\(original.localizedDescription)); rollback also failed (\(error.localizedDescription)); backup: \(backup)")
            }
            throw fail("install failed and verified rollback completed: \(original.localizedDescription); backup: \(backup)")
        }
    }
}
