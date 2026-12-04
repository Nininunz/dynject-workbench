import Darwin
import DynjectCore
import Foundation

/// Engine release review and a separate, one-shot administrator install request.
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
        print("installation SHA-256: \(EngineRelease.installationFingerprint(state))")
        switch EngineInstallAuthorization.helperState() {
        case let .current(version): print("installer helper: version \(version)")
        case let other: print("installer helper: \(other.problem ?? "unknown")")
        }
    case "plan":
        guard args.count == 2 else { engineUsage() }
        guard let key = EngineRelease.pinnedPublicKey else { fail("engine release public key is not pinned yet; no package can be trusted") }
        do {
            let package = try EngineRelease.verifyLocalPackage(at: args[1], publicKey: key)
            let installed = EngineRelease.inspectInstallation(publicKey: key)
            let build = try EngineRelease.currentBuild()
            guard let version = SemanticVersion(WorkbenchInfo.version) else { fail("invalid Workbench version") }
            print(try EngineRelease.plan(package, installation: installed, currentBuild: build, workbenchVersion: version))
            print("manifest SHA-256: \(package.manifestSHA256)")
            print("current installation SHA-256: \(EngineRelease.installationFingerprint(installed))")
            for name in installed.hashes.keys.sorted() { print("current \(name) SHA-256: \(installed.hashes[name]!)") }
        } catch { fail(error.localizedDescription) }
    case "install":
        guard (2...4).contains(args.count),
              Set(args.dropFirst(2)).count == args.count - 2,
              args.dropFirst(2).allSatisfy({ ["--yes", "--migrate"].contains($0) }) else { engineUsage() }
        guard let key = EngineRelease.pinnedPublicKey,
              let version = SemanticVersion(WorkbenchInfo.version) else { fail("release key or Workbench version is unavailable") }
        guard let resolved = realpath(args[1], nil) else { fail("cannot resolve the assets directory") }
        let assets = String(cString: resolved)
        free(resolved)
        do {
            let package = try EngineRelease.verifyLocalPackage(at: assets, publicKey: key)
            let installed = EngineRelease.inspectInstallation(publicKey: key)
            let plan = try EngineRelease.plan(package, installation: installed,
                                              currentBuild: EngineRelease.currentBuild(), workbenchVersion: version)
            print(plan)
            print("manifest SHA-256: \(package.manifestSHA256)")
            print("current installation SHA-256: \(EngineRelease.installationFingerprint(installed))")
            for name in installed.hashes.keys.sorted() { print("current \(name) SHA-256: \(installed.hashes[name]!)") }
            let helperProblem = EngineInstallAuthorization.helperState().problem
            if let helperProblem { print("installer helper: \(helperProblem)") }
            guard args.contains("--yes") else { print("dry run; add --yes after reviewing this plan"); return }
            if helperProblem != nil { fail("the installer helper has to be replaced first; nothing was asked for or changed") }
            let migrate = args.contains("--migrate")
            if [.modified, .unmanaged].contains(installed.state) && !migrate {
                fail("this engine needs a separate migration review; add --migrate only after reviewing its current hashes")
            }
            print("asking for one administrator authorization for this exact signed manifest…")
            let output = try EngineInstallAuthorization.request(assets: assets,
                manifestSHA256: package.manifestSHA256,
                currentFingerprint: EngineRelease.installationFingerprint(installed),
                migrate: migrate, version: package.manifest.version)
            print(output)
            let after = EngineRelease.inspectInstallation(publicKey: key)
            guard after.state == .managed, after.version == package.manifest.version,
                  EngineRelease.installedPaths.keys.allSatisfy({ after.hashes[$0] == package.manifest.files[$0] }) else {
                fail("helper returned, but the installed engine does not match the reviewed release")
            }
            print("verified: managed engine \(package.manifest.version) matches the reviewed release")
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
    print("usage: dw engine status | check [--prerelease] | plan <assets> | install <assets> [--yes] [--migrate]")
    exit(2)
}
