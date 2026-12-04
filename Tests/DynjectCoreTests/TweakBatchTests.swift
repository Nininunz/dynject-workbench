@testable import DynjectCore
import XCTest

/// Runs the helper script for the first `allowed` operations of a batch, then fails: a commit that stops partway.
final class PartialHelperExecutor: PrivilegedExecutor, @unchecked Sendable {
    let tweaksDirectory: String
    let allowed: Int
    var calls = 0
    init(tweaksDirectory: String, allowed: Int) {
        self.tweaksDirectory = tweaksDirectory
        self.allowed = allowed
    }

    func run(_ arguments: [String], prompt: String) throws -> String {
        calls += 1
        var args = arguments
        if args.last == "restart" { args.removeLast() }
        // Each write is "install <path> <staged> <sha> <expected>".
        let some = Array(args.prefix(allowed * 5))
        if !some.isEmpty { _ = try LocalShellExecutor(environment: ["DW_TEST_TWEAKS_DIR": tweaksDirectory]).run(some, prompt: prompt) }
        throw WriteError.helperFailed("the disk went away")
    }
}

final class TweakBatchTests: XCTestCase {
    var root: URL!
    var loc: TweakLocations!
    let fm = FileManager.default

    override func setUpWithError() throws {
        let tmp = try temporaryDirectory()
        root = URL(fileURLWithPath: String(cString: realpath(tmp.path, nil)!))
        loc = .sandbox(root: root.appendingPathComponent("engine"))
        for d in [loc.dylibFileDirectory, (loc.configPath as NSString).deletingLastPathComponent] {
            try fm.createDirectory(atPath: d, withIntermediateDirectories: true)
        }
        try Fixtures.text("live.conf").write(toFile: loc.configPath, atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: loc.configPath)
        try? fm.removeItem(at: root)
    }

    var config: String { (try? String(contentsOfFile: loc.configPath, encoding: .utf8)) ?? "" }
    var backups: BackupStore { BackupStore(root: root.appendingPathComponent("Backups")) }
    func writer(_ exec: PrivilegedExecutor = RecordingExecutor()) -> ProtectedFileWriter { ProtectedFileWriter(backups: backups, executor: exec) }
    func dylib(_ name: String) -> String { loc.dylibFileDirectory + "/lib\(name).dylib" }
    func build(_ name: String, _ version: String) -> Data { FakeMachO.make([FakeMachO.x86_64, FakeMachO.arm64, FakeMachO.arm64e], tag: "\(name)-\(version)") }

    /// A built tweak folder: its manifest at `version`, optionally with `depends`, and a dylib unique to that version.
    func source(_ name: String, _ version: String, depends: [String] = []) throws -> TweakSource {
        let template = try TweakTemplate(name: name, identifier: "local.\(name.lowercased())")
        let folder = root.appendingPathComponent("src-\(name)-\(version)")
        try fm.createDirectory(at: folder.appendingPathComponent("build"), withIntermediateDirectories: true)
        var manifest = template.manifest.replacingOccurrences(of: "<string>0.1.0</string>", with: "<string>\(version)</string>")
        if !depends.isEmpty {
            let list = depends.map { "<string>\($0)</string>" }.joined()
            manifest = manifest.replacingOccurrences(of: "\t<key>takesEffect</key>", with: "\t<key>depends</key><array>\(list)</array>\n\t<key>takesEffect</key>")
        }
        try manifest.write(to: folder.appendingPathComponent("\(name).workbench.plist"), atomically: true, encoding: .utf8)
        try build(name, version).write(to: folder.appendingPathComponent("build/lib\(name).dylib"))
        return try TweakSource.locate(folder.path)
    }

    func install(_ name: String, _ version: String) throws {
        let plan = try TweakInstaller.plan(source: try source(name, version), enableFor: [], targets: Apps.targets(), locations: loc)
        _ = try TweakInstaller.execute(plan, writer: writer(), restarter: SimulatedRestarter())
    }

    func batch(_ sources: [TweakSource]) throws -> TweakBatchPlan {
        try TweakBatchInstaller.plan(sources.map { TweakBatchMember(source: $0) }, targets: Apps.targets(), locations: loc)
    }

    func installedVersion(_ name: String) -> String? {
        TweakManifestLoader.load(directories: [loc.manifestsDirectory]).manifests.first { $0.name == name }?.version
    }

    func testTwoUpdatesGoInWithOneHelperCallAndOneConfigWrite() throws {
        try install("Alpha", "1.0.0")
        try install("Beta", "1.0.0")
        let plan = try batch([try source("Alpha", "1.1.0"), try source("Beta", "1.1.0")])
        XCTAssertFalse(plan.isRefused)
        // One text carries both approvals; each member's own edit is only its part of it.
        let text = try XCTUnwrap(plan.configNew)
        for name in ["Alpha", "Beta"] { XCTAssertTrue(text.contains(DylibDigest.sha256Hex(build(name, "1.1.0"))), name) }

        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: loc.configPath)
        let exec = FileOnlyHelperExecutor(tweaksDirectory: loc.dylibFileDirectory)
        let result = try TweakBatchInstaller.execute(plan, writer: writer(exec), restarter: PrivilegedRestarter(executor: exec))
        XCTAssertEqual(exec.calls.count, 1, "one administrator prompt for the whole batch")
        XCTAssertEqual(exec.calls[0].filter { $0 == "install" }.count, 3)
        XCTAssertEqual(exec.calls[0].last, "restart")
        XCTAssertTrue(result.succeeded, result.lines.joined(separator: "\n"))
        XCTAssertEqual(result.items.map(\.dylib), [.written, .written])
        XCTAssertEqual(result.config, .written)
        XCTAssertEqual(result.outcome?.restart?.after, [4242])
        for name in ["Alpha", "Beta"] {
            XCTAssertEqual(fm.contents(atPath: dylib(name)), build(name, "1.1.0"))
            XCTAssertEqual(installedVersion(name), "1.1.0")
        }
        XCTAssertEqual(config, text)
    }

    func testADependencyMetOnlyByAnotherMemberIsAcceptedAndAnUpgradeStaysAnUpgrade() throws {
        try install("Alpha", "1.0.0")
        try install("Beta", "1.0.0")
        let beta = try source("Beta", "2.0.0", depends: ["local.alpha >= 2.0.0"])
        // Alone, Beta 2 needs an Alpha that isn't installed yet.
        XCTAssertTrue(try batch([beta]).isRefused)
        let plan = try batch([beta, try source("Alpha", "2.0.0")])
        XCTAssertFalse(plan.isRefused, plan.items.map(\.plan.compatibility.refusalText).joined())
        XCTAssertEqual(plan.items.map(\.plan.manifest.name), ["Alpha", "Beta"], "what others depend on goes first")
        for item in plan.items {
            guard case .upgrade = item.plan.compatibility.change else { return XCTFail("\(item.plan.compatibility.change)") }
        }
        XCTAssertThrowsError(try batch([beta, beta]))
    }

    func testAFileChangedAfterPlanningRejectsTheWholeBatch() throws {
        try install("Alpha", "1.0.0")
        try install("Beta", "1.0.0")
        let plan = try batch([try source("Alpha", "1.1.0"), try source("Beta", "1.1.0")])
        let before = config
        try Data("someone else".utf8).write(to: URL(fileURLWithPath: dylib("Beta")))
        XCTAssertThrowsError(try TweakBatchInstaller.execute(plan, writer: writer(), restarter: SimulatedRestarter())) {
            XCTAssertEqual($0 as? WriteError, .changedOnDisk(dylib("Beta")))
        }
        XCTAssertEqual(fm.contents(atPath: dylib("Alpha")), build("Alpha", "1.0.0"), "the first member was not written either")
        XCTAssertEqual(config, before)
        XCTAssertEqual(installedVersion("Alpha"), "1.0.0")
    }

    func testAHelperFailureAfterTheFirstWriteIsReadBackFromDiskPerPackage() throws {
        try install("Alpha", "1.0.0")
        try install("Beta", "1.0.0")
        let plan = try batch([try source("Alpha", "1.1.0"), try source("Beta", "1.1.0")])
        let before = config
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: loc.configPath)
        let exec = PartialHelperExecutor(tweaksDirectory: loc.dylibFileDirectory, allowed: 1)
        let result = try TweakBatchInstaller.execute(plan, writer: writer(exec), restarter: PrivilegedRestarter(executor: exec))
        XCTAssertEqual(exec.calls, 1)
        XCTAssertEqual(result.items.map(\.dylib), [.written, .unchanged])
        XCTAssertEqual(result.config, .unchanged)
        XCTAssertEqual(config, before)
        // Nothing is finished for a package whose config line did not go in: its manifest still says 1.0.0.
        XCTAssertTrue(result.installed.isEmpty)
        XCTAssertEqual(installedVersion("Alpha"), "1.0.0")
        XCTAssertFalse(result.succeeded)
        let report = result.lines.joined(separator: "\n")
        XCTAssertTrue(report.contains("Alpha 1.1.0: NOT finished"), report)
        XCTAssertTrue(report.contains("Beta 1.1.0: not installed"), report)
        XCTAssertTrue(report.contains("dynjectd was NOT restarted"), report)
        XCTAssertTrue(report.contains("the disk went away"), report)

        // Nothing written at all: the error is thrown, as for one install.
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: loc.configPath)
        try build("Alpha", "1.0.0").write(to: URL(fileURLWithPath: dylib("Alpha")))
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: loc.configPath)
        let none = PartialHelperExecutor(tweaksDirectory: loc.dylibFileDirectory, allowed: 0)
        XCTAssertThrowsError(try TweakBatchInstaller.execute(try batch([try source("Alpha", "1.1.0"), try source("Beta", "1.1.0")]),
                                                             writer: writer(none), restarter: PrivilegedRestarter(executor: none)))
    }

    func testAFailedRestartAfterEveryWriteFinishesThePackagesAndSaysSo() throws {
        struct FailingRestarter: DaemonRestarter {
            var isLive: Bool { false }
            func restart() throws -> RestartReport { throw WriteError.helperFailed("dynjectd did not start") }
        }
        try install("Alpha", "1.0.0")
        try install("Beta", "1.0.0")
        let plan = try batch([try source("Alpha", "1.1.0"), try source("Beta", "1.1.0")])
        let result = try TweakBatchInstaller.execute(plan, writer: writer(), restarter: FailingRestarter())
        XCTAssertEqual(result.items.map(\.dylib), [.written, .written])
        XCTAssertEqual(result.config, .written)
        XCTAssertEqual(result.installed.count, 2)
        XCTAssertEqual(installedVersion("Beta"), "1.1.0")
        XCTAssertFalse(result.succeeded)
        let report = result.lines.joined(separator: "\n")
        XCTAssertTrue(report.contains("dynjectd was NOT restarted: restart it"), report)
    }
}
