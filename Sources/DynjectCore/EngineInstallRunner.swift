import Darwin
import Foundation

/// Shared fixed-path engine installer. The VM entry point alone enables test faults.
public enum EngineInstallRunner {
    public enum Mode { case vm, host }

    /// The installer's own version. It moves only when the install steps or the package checks change, and the
    /// installed helper must then be replaced by the reviewed bootstrap. Workbench releases do not move it.
    /// 1: the first helper, which also compared the package's minimum Workbench version with its own build.
    /// 2: answers `--version`; the minimum Workbench version is checked by Workbench and `dw`.
    public static let installerVersion = 2
    public static var versionLine: String { "dynject-engine-install \(installerVersion)" }

    private static func helperPath(_ mode: Mode) -> String {
        mode == .vm ? "/Library/PrivilegedHelperTools/com.dynject.engine-install-vm"
                    : "/Library/PrivilegedHelperTools/com.dynject.engine-install"
    }

private static func refuse(_ message: String) -> Never {
    FileHandle.standardError.write(Data("engine installer: \(message)\n".utf8))
    exit(1)
}

private static func checkProtectedExecutable(_ helperPath: String) {
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0,
          String(cString: buffer) == helperPath else { refuse("must run from the installed root-owned helper path") }
    for path in ["/Library", "/Library/PrivilegedHelperTools", helperPath] {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == 0, (info.st_mode & 0o022) == 0,
              (info.st_mode & S_IFMT) == (path == helperPath ? S_IFREG : S_IFDIR) else {
            refuse("helper path is not root-owned and protected: \(path)")
        }
    }
}

private static func command(_ executable: String, _ arguments: [String]) throws -> String {
    let result = try ProcessRunner.run(executable, arguments)
    guard result.status == 0 else {
        throw EngineRelease.Failure.refused("\(executable) failed: \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}

private static func count(_ process: String) -> Int {
    let result = try? ProcessRunner.run("/usr/bin/pgrep", ["-x", process])
    return result?.status == 0 ? result!.stdout.split(separator: "\n").count : 0
}

private static func waitFor(_ predicate: () -> Bool, seconds: Int) -> Bool {
    for _ in 0..<(seconds * 10) {
        if predicate() { return true }
        Thread.sleep(forTimeInterval: 0.1)
    }
    return predicate()
}

private static func preflight(_ folder: String) throws {
    for name in ["dynjectd", "dynject_loader", "amfid_state"] {
        let path = folder + "/" + name
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let info = MachOInfo.inspect(data), info.archs == ["arm64e"], info.slices.allSatisfy(\.isSigned) else {
            throw EngineRelease.Failure.refused("\(name) is not exactly arm64e")
        }
        if let problem = CodeSignatureCheck.problem(path: path) {
            throw EngineRelease.Failure.refused("\(name) code signature failed: \(problem)")
        }
    }
    let entitlements = try command("/usr/bin/codesign", ["-d", "--entitlements", ":-", folder + "/dynjectd"])
    let actual = try PropertyListSerialization.propertyList(from: Data(entitlements.utf8), format: nil) as? [String: Bool]
    let expected = ["com.apple.developer.endpoint-security.client": true,
                    "com.apple.system-task-ports": true,
                    "task_for_pid-allow": true,
                    "com.apple.private.thread-set-state": true]
    guard actual == expected else { throw EngineRelease.Failure.refused("daemon entitlements differ from fixed allowlist") }
    let plistData = try Data(contentsOf: URL(fileURLWithPath: folder + "/com.dynject.dynjectd.plist"))
    guard let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
          Set(plist.keys) == Set(["Label", "ProgramArguments", "RunAtLoad", "UserName", "StandardOutPath", "StandardErrorPath"]),
          plist["Label"] as? String == "com.dynject.dynjectd",
          plist["ProgramArguments"] as? [String] == ["/opt/dynject/bin/dynject_loader", "-d", "/opt/dynject/bin/dynjectd",
                                                        "-c", "/opt/dynject/etc/dynjectd.conf", "-l", "/opt/dynject/log/dynjectd.log"],
          plist["RunAtLoad"] as? Bool == true,
          plist["UserName"] as? String == "root",
          plist["StandardOutPath"] as? String == "/opt/dynject/log/dynjectd.log",
          plist["StandardErrorPath"] as? String == "/opt/dynject/log/dynjectd.error.log" else {
        throw EngineRelease.Failure.refused("launch daemon plist differs from fixed allowlist")
    }
}

private static func restartAndCheck(configBefore: String?, wasMissing: Bool, verifiedHelper: String) throws {
    let plist = "/Library/LaunchDaemons/com.dynject.dynjectd.plist"
    let label = "system/com.dynject.dynjectd"
    let exists = FileManager.default.fileExists(atPath: plist)
    if !exists && wasMissing {
        guard count("dynjectd") == 0 else { throw EngineRelease.Failure.refused("rollback left a daemon running") }
        return
    }
    guard exists else { throw EngineRelease.Failure.refused("launch daemon plist is missing") }
    let logPath = "/opt/dynject/log/dynjectd.log"
    let priorLogSize = (try? FileManager.default.attributesOfItem(atPath: logPath)[.size] as? NSNumber)?.uint64Value ?? 0
    guard waitFor({ count("dynject_loader") == 0 }, seconds: 10) else { throw EngineRelease.Failure.refused("old loader did not exit") }
    if count("amfid") == 0 {
        _ = try command("/bin/launchctl", ["kickstart", "system/com.apple.MobileFileIntegrity"])
        guard waitFor({ count("amfid") > 0 }, seconds: 5) else { throw EngineRelease.Failure.refused("amfid did not start") }
    }
    let pids = try? command("/usr/bin/pgrep", ["-x", "dynjectd"])
    for pid in (pids ?? "").split(separator: "\n") {
        if let id = Int32(pid) { _ = kill(id, SIGTERM) }
    }
    guard waitFor({ count("dynjectd") == 0 }, seconds: 5) else { throw EngineRelease.Failure.refused("old daemon did not stop") }
    if (try? ProcessRunner.run("/bin/launchctl", ["print", label]))?.status == 0 {
        _ = try command("/bin/launchctl", ["bootout", label])
    }
    _ = try command("/bin/launchctl", ["bootstrap", "system", plist])
    guard waitFor({ count("dynjectd") == 1 && count("dynject_loader") == 0 }, seconds: 15) else {
        throw EngineRelease.Failure.refused("expected exactly one daemon and no loader after restart")
    }
    let helper = FileManager.default.fileExists(atPath: "/opt/dynject/bin/amfid_state")
        ? "/opt/dynject/bin/amfid_state" : verifiedHelper
    guard try command(helper, []) == "ORIGINAL" else {
        throw EngineRelease.Failure.refused("amfid validator entry is not original")
    }
    if let configBefore {
        guard let config = FileManager.default.contents(atPath: "/opt/dynject/etc/dynjectd.conf"),
              sha256Hex(config) == configBefore else { throw EngineRelease.Failure.refused("live config changed") }
    }
    let log = try FileHandle(forReadingFrom: URL(fileURLWithPath: logPath))
    defer { try? log.close() }
    let end = try log.seekToEnd()
    try log.seek(toOffset: end < priorLogSize ? 0 : priorLogSize)
    let appended = try log.read(upToCount: 1024 * 1024) ?? Data()
    guard String(decoding: appended, as: UTF8.self).contains("approval: enforce;") else {
        throw EngineRelease.Failure.refused("new approval startup line is missing")
    }
}

    public static func run(mode: Mode, args: [String]) {
        // Read by the bootstrap for the helper record; it changes nothing and needs no privilege.
        if args == ["--version"] { print(versionLine); return }
        let recoveryOnly = args == ["--recover"]
        let vmFault = mode == .vm && args.count == 3 &&
            ["--fail-after-restart", "--crash-after-write"].contains(args[2])
        let hostInstall = mode == .host && (args.count == 5 || args.count == 6) &&
            args[1] == "--expect-manifest" && args[2].count == 64 &&
            args[2].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) &&
            args[3] == "--expect-current" && args[4].count == 64 &&
            args[4].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) &&
            (args.count == 5 || args[5] == "--migrate")
        let install = !args.isEmpty && args[0].hasPrefix("/") &&
            (hostInstall ||
             (mode == .vm && (args.count == 2 || vmFault) && args[1] == "--migrate"))
        guard recoveryOnly || install else { refuse("invalid installer arguments") }
        guard getuid() == 0, geteuid() == 0 else { refuse("root is required") }
        checkProtectedExecutable(helperPath(mode))
        if mode == .vm {
            guard (try? command("/bin/hostname", [])) == "Dynject-Test.local",
                  (try? EngineRelease.currentBuild()) == "26B131" else {
                refuse("this executable runs only in Dynject Test on build 26B131")
            }
        }
        let lock = open("/private/var/run/dynject-engine-install.lock", O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { refuse("another engine installation is running") }
        defer { flock(lock, LOCK_UN); close(lock) }
        guard let key = EngineRelease.pinnedPublicKey else { refuse("release key is unavailable") }
        var healthRuns = 0
        do {
            let recovered = try EngineInstallTransaction.recoverPending(paths: .init(), publicKey: key) { helper, config, missing in
                try restartAndCheck(configBefore: config, wasMissing: missing, verifiedHelper: helper)
            }
            for backup in recovered { print("RECOVERED: \(backup)") }
            if recoveryOnly { print("OK: recovery scan complete"); return }
            let result = try EngineInstallTransaction.apply(packageDirectory: args[0], paths: .init(), publicKey: key,
                allowMigration: args.contains("--migrate"), workbenchVersion: nil,
                expectedManifestSHA256: hostInstall ? args[2] : nil,
                expectedInstallationFingerprint: hostInstall ? args[4] : nil,
                preflight: preflight,
                restartAndCheck: { helper, config, missing in
                    try restartAndCheck(configBefore: config, wasMissing: missing, verifiedHelper: helper)
                    healthRuns += 1
                    if vmFault && healthRuns == 1 && args[2] == "--fail-after-restart" {
                        throw EngineRelease.Failure.refused("VM-injected post-restart failure")
                    }
                }, interruptAfterWrite: { number in
                    if vmFault && args[2] == "--crash-after-write" && number == 2 { _exit(73) }
                })
            print("OK: engine \(result.version), previous state \(result.before.rawValue), config SHA-256 \(result.configSHA256), backup \(result.backupDirectory)")
        } catch { refuse(error.localizedDescription) }
    }
}
