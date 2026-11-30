import DynjectCore
import Foundation

/// Read-only engine release commands. There is no privileged installation path here.
func engineCommand(_ args: [String]) {
    guard let command = args.first else { engineUsage() }
    switch command {
    case "status":
        guard args.count == 1 else { engineUsage() }
        guard let key = EngineRelease.pinnedPublicKey else { fail("engine release public key is not pinned yet; installed state cannot be verified") }
        let state = EngineRelease.inspectInstallation(publicKey: key)
        print("engine: \(state.state.rawValue) — \(state.detail)")
        if let version = state.version { print("version: \(version)") }
        for name in state.hashes.keys.sorted() { print("\(name): \(state.hashes[name]!)") }
        print("config SHA-256: \(state.configSHA256 ?? "absent or unreadable")")
    case "plan":
        guard args.count == 2 else { engineUsage() }
        guard let key = EngineRelease.pinnedPublicKey else { fail("engine release public key is not pinned yet; no package can be trusted") }
        do {
            let package = try EngineRelease.verifyLocalPackage(at: args[1], publicKey: key)
            let installed = EngineRelease.inspectInstallation(publicKey: key)
            let build = try EngineRelease.currentBuild()
            guard let version = SemanticVersion(WorkbenchInfo.version) else { fail("invalid Workbench version") }
            print(try EngineRelease.plan(package, installation: installed, currentBuild: build, workbenchVersion: version))
            for name in installed.hashes.keys.sorted() { print("current \(name) SHA-256: \(installed.hashes[name]!)") }
        } catch { fail(error.localizedDescription) }
    case "check":
        guard args.count == 1 || (args.count == 2 && args[1] == "--prerelease") else { engineUsage() }
        guard let key = EngineRelease.pinnedPublicKey else { fail("engine release public key is not pinned yet; release discovery is disabled") }
        do {
            let result = try EngineReleaseDiscovery.check(publicKey: key, includePrerelease: args.count == 2)
            if let found = result.candidate {
                print("found engine \(found.version) for macOS \(found.macOSBuild); checked \(result.checkedAt)")
                print("archive: \(found.archiveName) SHA-256 \(found.archiveSHA256)")
            } else {
                print("no compatible signed engine release found; checked \(result.checkedAt) (GitHub discovery does not prove freshness)")
            }
            if result.rejectedReleases > 0 { print("warning: \(result.rejectedReleases) release(s) had missing or invalid signed assets") }
        } catch { fail(error.localizedDescription) }
    default: engineUsage()
    }
}

private func engineUsage() -> Never {
    print("usage: dw engine status | check [--prerelease] | plan <local-assets-directory>")
    exit(2)
}
