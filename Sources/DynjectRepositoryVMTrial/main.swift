import DynjectCore
import Foundation

struct RefusePrivileges: PrivilegedExecutor {
    func run(_ arguments: [String], prompt: String) throws -> String {
        throw WriteError.helperFailed("repository VM fixture unexpectedly requested administrator privileges")
    }
}

func run() throws {
    guard CommandLine.arguments.count == 5,
          let indexURL = URL(string: CommandLine.arguments[1]),
          let expectedVersion = SemanticVersion(CommandLine.arguments[3]) else {
        throw TweakRepository.Failure.refused("usage: DynjectRepositoryVMTrial <index-url> <id> <version> <fixture-root>")
    }
    let identifier = CommandLine.arguments[2]
    let root = URL(fileURLWithPath: CommandLine.arguments[4], isDirectory: true)
    let index = try TweakRepository.inspect(indexURL)
    guard let entry = index.packages.first(where: { $0.identifier == identifier && $0.version == expectedVersion }) else {
        throw TweakRepository.Failure.refused("requested package missing from index")
    }
    let reviewed = try TweakRepositoryPackage.open(entry, from: indexURL)
    defer { reviewed.package.remove() }
    let locations = TweakLocations.sandbox(root: root)
    let plan = try TweakInstaller.plan(source: reviewed.source, enableFor: [], targets: [], locations: locations,
                                       options: TweakInstallOptions(package: reviewed.package.info))
    guard !plan.isRefused, !plan.changesNothing else {
        throw TweakRepository.Failure.refused("fixture package was refused or had no changes")
    }
    let writer = ProtectedFileWriter(backups: BackupStore(root: root.appendingPathComponent("Backups")),
                                     executor: RefusePrivileges(), removableDirectory: locations.dylibFileDirectory)
    let result = try TweakInstaller.execute(plan, writer: writer, restarter: SimulatedRestarter())
    guard result.problems.isEmpty, result.manifestWritten,
          FileManager.default.fileExists(atPath: plan.dylibFilePath),
          let origin = TweakOrigin.load(TweakOrigin.path(for: identifier, in: locations.manifestsDirectory)),
          origin.packageSHA256 == entry.sha256,
          origin.whereFrom == [entry.url.absoluteString, indexURL.absoluteString] else {
        throw TweakRepository.Failure.refused("fixture install or recorded origin did not verify")
    }
    print("DONE repository HTTPS fetch, package digest and identity, normal fixture install, and origin verified")
}

do { try run() }
catch {
    fputs("FAIL \(error.localizedDescription)\n", stderr)
    exit(1)
}
