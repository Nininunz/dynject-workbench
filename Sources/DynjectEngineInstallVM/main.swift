import Darwin
import DynjectCore
import Foundation

// Deliberately VM-only. A separate audit is required before any host-facing installer exists.
let installedHelper = "/Library/PrivilegedHelperTools/com.dynject.engine-install-vm"
func refuse(_ message: String) -> Never {
    FileHandle.standardError.write(Data("engine VM installer: \(message)\n".utf8))
    exit(1)
}

func checkProtectedExecutable() {
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0,
          String(cString: buffer) == installedHelper else { refuse("must run from the installed root-owned helper path") }
    for path in ["/Library", "/Library/PrivilegedHelperTools", installedHelper] {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == 0, (info.st_mode & 0o022) == 0,
              (info.st_mode & S_IFMT) == (path == installedHelper ? S_IFREG : S_IFDIR) else {
            refuse("helper path is not root-owned and protected: \(path)")
        }
    }
}

func command(_ executable: String, _ arguments: [String]) throws -> String {
    let result = try ProcessRunner.run(executable, arguments)
    guard result.status == 0 else {
        throw EngineRelease.Failure.refused("\(executable) failed: \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}

func count(_ process: String) -> Int {
    let result = try? ProcessRunner.run("/usr/bin/pgrep", ["-x", process])
    return result?.status == 0 ? result!.stdout.split(separator: "\n").count : 0
}

func waitFor(_ predicate: () -> Bool, seconds: Int) -> Bool {
    for _ in 0..<(seconds * 10) {
        if predicate() { return true }
        Thread.sleep(forTimeInterval: 0.1)
    }
    return predicate()
}

func preflight(_ folder: String) throws {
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

func restartAndCheck(configBefore: String?, wasMissing: Bool, verifiedHelper: String) throws {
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

let args = Array(CommandLine.arguments.dropFirst())
let recoveryOnly = args == ["--recover"]
guard recoveryOnly || ((args.count == 2 || args.count == 3) && args[1] == "--migrate" &&
                       (args.count == 2 || ["--fail-after-restart", "--crash-after-write"].contains(args[2]))) else {
    refuse("usage: DynjectEngineInstallVM /absolute/assets-directory --migrate [--fail-after-restart|--crash-after-write] | --recover")
}
guard getuid() == 0, recoveryOnly || args[0].hasPrefix("/") else { refuse("absolute assets directory and root are required") }
checkProtectedExecutable()
guard (try? command("/bin/hostname", [])) == "Dynject-Test.local",
      (try? EngineRelease.currentBuild()) == "26B131" else { refuse("this executable runs only in Dynject Test on build 26B131") }
let lock = open("/private/var/run/dynject-engine-install.lock", O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { refuse("another engine installation is running") }
guard let key = EngineRelease.pinnedPublicKey,
      let version = SemanticVersion(WorkbenchInfo.version) else { refuse("release key or Workbench version is unavailable") }
var healthRuns = 0
do {
    let recovered = try EngineInstallTransaction.recoverPending(paths: .init(), publicKey: key) { helper, config, missing in
        try restartAndCheck(configBefore: config, wasMissing: missing, verifiedHelper: helper)
    }
    for backup in recovered { print("RECOVERED: \(backup)") }
    if recoveryOnly { print("OK: recovery scan complete"); exit(0) }
    let result = try EngineInstallTransaction.apply(packageDirectory: args[0], paths: .init(), publicKey: key,
                                                     allowMigration: true, workbenchVersion: version,
                                                     preflight: preflight,
                                                     restartAndCheck: { helper, config, missing in
        try restartAndCheck(configBefore: config, wasMissing: missing, verifiedHelper: helper)
        healthRuns += 1
        if args.count == 3 && healthRuns == 1 {
            if args[2] == "--fail-after-restart" { throw EngineRelease.Failure.refused("VM-injected post-restart failure") }
        }
    }, interruptAfterWrite: { number in
        if args.count == 3 && args[2] == "--crash-after-write" && number == 2 { _exit(73) }
    })
    print("OK: VM engine \(result.version), previous state \(result.before.rawValue), config SHA-256 \(result.configSHA256), backup \(result.backupDirectory)")
} catch { refuse(error.localizedDescription) }
