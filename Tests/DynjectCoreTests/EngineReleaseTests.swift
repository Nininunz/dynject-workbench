@testable import DynjectCore
import CryptoKit
import Foundation
import XCTest

final class EngineReleaseTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()

    func testPinnedProductionKeyFingerprint() throws {
        let pinned = try XCTUnwrap(EngineRelease.pinnedPublicKey)
        XCTAssertEqual(pinned.count, 32)
        XCTAssertEqual(sha256Hex(pinned), "1bfdef7ac53f10fbba710dc4e41d2177fd60814c53918ed88caf8ddf405e5dba")
    }

    func testHelperRecordAndState() throws {
        typealias Auth = EngineInstallAuthorization
        XCTAssertEqual(Auth.installerVersion(inRecord: "installer=2\nsha256=abc\n"), 2)
        XCTAssertNil(Auth.installerVersion(inRecord: "sha256=abc\n"))
        XCTAssertNil(Auth.installerVersion(inRecord: "installer=2\ninstaller=9\n"))
        XCTAssertNil(Auth.installerVersion(inRecord: "installer=-1\n"))
        XCTAssertNil(Auth.installerVersion(inRecord: "installer=2x\n"))
        XCTAssertNil(Auth.installerVersion(inRecord: "installer=\n"))
        // What the bootstrap reads from the staged helper.
        XCTAssertEqual(EngineInstallRunner.versionLine, "dynject-engine-install \(EngineInstallRunner.installerVersion)")
        XCTAssertNotNil(EngineInstallRunner.versionLine.range(of: #"^dynject-engine-install [0-9]{1,6}$"#, options: .regularExpression))
        // A helper or record that root does not own is never believed.
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let helper = folder.appendingPathComponent("helper").path, record = helper + ".info"
        XCTAssertEqual(Auth.helperState(helper: helper, record: record), .missing)
        try Data("x".utf8).write(to: URL(fileURLWithPath: helper))
        try Data("installer=99\n".utf8).write(to: URL(fileURLWithPath: record))
        if getuid() != 0 { XCTAssertEqual(Auth.helperState(helper: helper, record: record), .missing) }
        // A root-owned file stands in for the helper; the user's record beside it is ignored.
        XCTAssertEqual(Auth.helperState(helper: "/bin/ls", record: record), getuid() == 0 ? .current(99) : .outdated(installed: nil))
        XCTAssertEqual(Auth.helperState(helper: "/bin/ls", record: "/nonexistent"), .outdated(installed: nil))
        XCTAssertNil(Auth.HelperState.current(2).problem)
        XCTAssertTrue(Auth.HelperState.outdated(installed: nil).problem!.contains("predates"))
        XCTAssertTrue(Auth.HelperState.outdated(installed: 1).problem!.contains("version 1"))
        XCTAssertTrue(Auth.HelperState.missing.problem!.contains("not installed"))
    }

    func testOneShotInstallCommandBindsManifestAndQuotesPath() throws {
        let digest = String(repeating: "a", count: 64)
        let command = try EngineInstallAuthorization.command(assets: "/tmp/it's here", manifestSHA256: digest,
                                                              currentFingerprint: digest, migrate: true)
        XCTAssertEqual(command, "'/Library/PrivilegedHelperTools/com.dynject.engine-install' '/tmp/it'\\''s here' '--expect-manifest' '\(digest)' '--expect-current' '\(digest)' '--migrate'")
        XCTAssertThrowsError(try EngineInstallAuthorization.command(assets: "relative", manifestSHA256: digest, currentFingerprint: digest, migrate: false))
        XCTAssertThrowsError(try EngineInstallAuthorization.command(assets: "/tmp/new\nline", manifestSHA256: digest, currentFingerprint: digest, migrate: false))
        XCTAssertThrowsError(try EngineInstallAuthorization.command(assets: "/tmp/ok", manifestSHA256: "short", currentFingerprint: digest, migrate: false))
    }

    private func fixture(version: String = "0.1.0-alpha.1") throws -> (Data, Data, Data) {
        var zip = ZipBuilder()
        var hashes: [String: String] = [:]
        for name in EngineRelease.fileNames {
            let revision = version == "0.1.0-alpha.1" ? "" : " \(version)"
            let data = Data("release fixture\(revision): \(name)".utf8)
            hashes[name] = sha256Hex(data)
            zip.entries.append(.init(name: "dynject-engine/" + name, data: data))
        }
        let archive = zip.build()
        let object: [String: Any] = [
            "formatVersion": 1, "product": "dynject-engine", "version": version,
            "sourceCommit": String(repeating: "a", count: 40), "minimumWorkbenchVersion": "0.1.17",
            "platform": ["macOSBuild": "26B131", "architecture": "arm64e"],
            "archive": ["name": "dynject-engine-\(version)-26B131-arm64e.zip", "size": archive.count,
                        "sha256": sha256Hex(archive)],
            "files": hashes,
        ]
        let manifest = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return (manifest, try key.signature(for: manifest), archive)
    }

    func testSignedManifestAndArchive() throws {
        let (data, signature, archive) = try fixture()
        let manifest = try EngineRelease.verifyManifest(data, signature: signature, publicKey: key.publicKey.rawRepresentation)
        XCTAssertEqual(manifest.version.description, "0.1.0-alpha.1")
        XCTAssertNoThrow(try EngineRelease.verifyArchive(archive, for: manifest))
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try data.write(to: root.appendingPathComponent("dynject-engine.json"))
        try signature.write(to: root.appendingPathComponent("dynject-engine.json.sig"))
        try archive.write(to: root.appendingPathComponent(manifest.archiveName))
        let package = try EngineRelease.verifyLocalPackage(at: root.path, publicKey: key.publicKey.rawRepresentation)
        XCTAssertEqual(package.manifestSHA256, sha256Hex(data))
        XCTAssertEqual(package.archiveSHA256, sha256Hex(archive))
    }

    func testTamperingAndDuplicateKeysFail() throws {
        let (data, signature, archive) = try fixture()
        var changed = data
        changed.append(32)
        XCTAssertThrowsError(try EngineRelease.verifyManifest(changed, signature: signature, publicKey: key.publicKey.rawRepresentation))
        let duplicate = Data("{\"product\":\"dynject-engine\",\"product\":\"other\"}".utf8)
        let signedDuplicate = try key.signature(for: duplicate)
        XCTAssertThrowsError(try EngineRelease.verifyManifest(duplicate, signature: signedDuplicate, publicKey: key.publicKey.rawRepresentation))
        var changedArchive = archive
        changedArchive[10] ^= 1
        let manifest = try EngineRelease.verifyManifest(data, signature: signature, publicKey: key.publicKey.rawRepresentation)
        XCTAssertThrowsError(try EngineRelease.verifyArchive(changedArchive, for: manifest))
    }

    func testZipLocalHeaderMismatchAndExtraEntryFail() throws {
        let (data, signature, _) = try fixture()
        var manifest = try EngineRelease.verifyManifest(data, signature: signature, publicKey: key.publicKey.rawRepresentation)
        var zip = ZipBuilder()
        for name in EngineRelease.fileNames {
            zip.entries.append(.init(name: "dynject-engine/" + name, data: Data("x".utf8),
                                     localName: name == "dynjectd" ? "dynject-engine/evil____" : nil))
        }
        var bad = zip.build()
        manifest.archiveSize = bad.count
        manifest.archiveSHA256 = sha256Hex(bad)
        XCTAssertThrowsError(try EngineRelease.verifyArchive(bad, for: manifest))
        zip.entries[0].localName = nil
        zip.entries.append(.init(name: "dynject-engine/extra", data: Data("x".utf8)))
        bad = zip.build()
        manifest.archiveSize = bad.count
        manifest.archiveSHA256 = sha256Hex(bad)
        XCTAssertThrowsError(try EngineRelease.verifyArchive(bad, for: manifest))
    }

    func testInstalledStateAndPlanAreReadOnly() throws {
        let (data, signature, archive) = try fixture()
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let receipt = root.appendingPathComponent("receipt")
        let config = root.appendingPathComponent("config")
        let paths = Dictionary(uniqueKeysWithValues: EngineRelease.installedPaths.keys.map {
            ($0, root.appendingPathComponent($0).path)
        })
        let publicKey = key.publicKey.rawRepresentation
        func state() -> EngineRelease.Installation {
            EngineRelease.inspectInstallation(publicKey: publicKey, paths: paths,
                                              receiptDirectory: receipt.path, configPath: config.path)
        }
        XCTAssertEqual(state().state, .missing)
        try Data("config stays".utf8).write(to: config)
        for name in paths.keys {
            try Data("release fixture: \(name)".utf8).write(to: URL(fileURLWithPath: paths[name]!))
        }
        XCTAssertEqual(state().state, .unmanaged)
        try FileManager.default.createDirectory(at: receipt, withIntermediateDirectories: false)
        try data.write(to: receipt.appendingPathComponent("dynject-engine.json"))
        try signature.write(to: receipt.appendingPathComponent("dynject-engine.json.sig"))
        XCTAssertEqual(state().state, .managed)
        let manifest = try EngineRelease.verifyManifest(data, signature: signature, publicKey: publicKey)
        let package = EngineRelease.Package(manifest: manifest, manifestSHA256: sha256Hex(data),
                                            archiveSHA256: sha256Hex(archive), directory: root.path)
        XCTAssertThrowsError(try EngineRelease.plan(package, installation: state(), currentBuild: "26B131",
                                                   workbenchVersion: SemanticVersion("0.1.17")!))
        try Data("modified".utf8).write(to: URL(fileURLWithPath: paths["dynjectd"]!))
        XCTAssertEqual(state().state, .modified)
        let review = try EngineRelease.plan(package, installation: state(), currentBuild: "26B131",
                                            workbenchVersion: SemanticVersion("0.1.17")!)
        XCTAssertTrue(review.contains("migration review required"))
        XCTAssertEqual(try String(contentsOf: config), "config stays")
    }

    func testDiscoverySelectsOnlySignedCompatibleRelease() throws {
        let (manifest, signature, archive) = try fixture()
        let names = ["dynject-engine.json", "dynject-engine.json.sig", "dynject-engine-0.1.0-alpha.1-26B131-arm64e.zip"]
        func release(tag: String) -> [String: Any] {
            ["draft": false, "prerelease": true, "tag_name": tag,
             "assets": names.map { name in
                ["name": name, "browser_download_url": "https://github.com/Nininunz/dynject/releases/download/\(tag)/\(name)"]
             }]
        }
        let listing = try JSONSerialization.data(withJSONObject: [release(tag: "v0.1.0-alpha.1"),
                                                                    release(tag: "v0.1.0-alpha.2")])
        let transport: (URL, Int) throws -> Data = { url, _ in
            if url.host == "api.github.com" { return listing }
            if url.lastPathComponent == "dynject-engine.json" { return manifest }
            if url.lastPathComponent == "dynject-engine.json.sig" { return signature }
            throw EngineRelease.Failure.refused("unexpected test URL")
        }
        let stableOnly = try EngineReleaseDiscovery.check(publicKey: key.publicKey.rawRepresentation,
                                                           includePrerelease: false, macOSBuild: "26B131",
                                                           workbenchVersion: SemanticVersion("0.1.17"), fetcher: transport)
        XCTAssertNil(stableOnly.candidate)
        let found = try EngineReleaseDiscovery.check(publicKey: key.publicKey.rawRepresentation,
                                                     includePrerelease: true, macOSBuild: "26B131",
                                                     workbenchVersion: SemanticVersion("0.1.17"), fetcher: transport)
        XCTAssertEqual(found.candidate?.version.description, "0.1.0-alpha.1")
        XCTAssertEqual(found.rejectedReleases, 1)

        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let downloaded = try EngineReleaseDiscovery.download(found, publicKey: key.publicKey.rawRepresentation,
            to: parent, fetcher: { url, limit in
                XCTAssertEqual(url.lastPathComponent, names[2])
                XCTAssertEqual(limit, EngineRelease.maxArchive)
                return archive
            })
        XCTAssertEqual(downloaded.manifest.version.description, "0.1.0-alpha.1")
        XCTAssertEqual(downloaded.archiveSHA256, sha256Hex(archive))
        let mode = try FileManager.default.attributesOfItem(atPath: downloaded.directory)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o700)

        XCTAssertThrowsError(try EngineReleaseDiscovery.download(found, publicKey: key.publicKey.rawRepresentation,
            to: parent, fetcher: { _, _ in Data("changed archive".utf8) }))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.path).count, 1)
    }

    /// Optional cross-repo test with assets from dynject-fork/tools/release/build.sh.
    func testProducerAssetsWhenProvided() throws {
        let env = ProcessInfo.processInfo.environment
        guard let directory = env["DY_ENGINE_TEST_ASSETS"],
              let keyPath = env["DY_ENGINE_TEST_PUBLIC_KEY"] else {
            throw XCTSkip("set DY_ENGINE_TEST_ASSETS and DY_ENGINE_TEST_PUBLIC_KEY for the producer integration test")
        }
        let key = try Data(contentsOf: URL(fileURLWithPath: keyPath))
        let package = try EngineRelease.verifyLocalPackage(at: directory, publicKey: key)
        if let expected = env["DY_ENGINE_TEST_SOURCE_COMMIT"] {
            XCTAssertEqual(package.manifest.sourceCommit, expected)
        }
        let installed = EngineRelease.Installation(state: .missing, version: nil, hashes: [:],
                                                   configSHA256: nil, detail: "test fixture")
        XCTAssertTrue(try EngineRelease.plan(package, installation: installed, currentBuild: "26B131",
                                              workbenchVersion: SemanticVersion(WorkbenchInfo.version)!).contains("fresh install"))
        // A Workbench older than the package asks for is refused.
        XCTAssertThrowsError(try EngineRelease.plan(package, installation: installed, currentBuild: "26B131",
                                                    workbenchVersion: SemanticVersion("0.1.0")!))
        // The root installer does not answer for a Workbench release number.
        XCTAssertTrue(try EngineRelease.plan(package, installation: installed, currentBuild: "26B131",
                                              workbenchVersion: nil).contains("fresh install"))
    }

    func testInstallTransactionAndRollbackInSandbox() throws {
        let temporary = try temporaryDirectory()
        guard let resolved = realpath(temporary.path, nil) else { throw EngineRelease.Failure.refused("cannot resolve test folder") }
        defer { free(resolved) }
        let root = URL(fileURLWithPath: String(cString: resolved))
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = EngineInstallTransaction.Paths(prefix: root.path)
        func package(_ version: String) throws -> String {
            let (manifest, signature, archive) = try fixture(version: version)
            let folder = root.appendingPathComponent("package-\(version)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try manifest.write(to: folder.appendingPathComponent("dynject-engine.json"))
            try signature.write(to: folder.appendingPathComponent("dynject-engine.json.sig"))
            try archive.write(to: folder.appendingPathComponent("dynject-engine-\(version)-26B131-arm64e.zip"))
            return folder.path
        }
        let first = try package("0.1.0-alpha.1")
        let second = try package("0.1.0-alpha.2")
        XCTAssertThrowsError(try EngineInstallTransaction.apply(packageDirectory: first, paths: paths,
            publicKey: key.publicKey.rawRepresentation, allowMigration: false,
            workbenchVersion: SemanticVersion("0.1.17")!, expectedManifestSHA256: String(repeating: "0", count: 64),
            preflight: { _ in }, restartAndCheck: { _, _, _ in XCTFail("no restart after manifest mismatch") },
            currentBuild: "26B131"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.files["dynjectd"]!))
        let firstManifest = try Data(contentsOf: URL(fileURLWithPath: first + "/dynject-engine.json"))
        XCTAssertThrowsError(try EngineInstallTransaction.apply(packageDirectory: first, paths: paths,
            publicKey: key.publicKey.rawRepresentation, allowMigration: false,
            workbenchVersion: SemanticVersion("0.1.17")!, expectedManifestSHA256: sha256Hex(firstManifest),
            expectedInstallationFingerprint: String(repeating: "0", count: 64),
            preflight: { _ in }, restartAndCheck: { _, _, _ in XCTFail("no restart after current-state mismatch") },
            currentBuild: "26B131"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.files["dynjectd"]!))
        let fresh = try EngineInstallTransaction.apply(packageDirectory: first, paths: paths,
                                                       publicKey: key.publicKey.rawRepresentation,
                                                       allowMigration: false, workbenchVersion: SemanticVersion("0.1.17")!,
                                                       preflight: { folder in
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder + "/dynjectd"))
        }, restartAndCheck: { _, _, _ in }, currentBuild: "26B131")
        XCTAssertEqual(fresh.before, .missing)
        XCTAssertEqual(EngineRelease.inspectInstallation(publicKey: key.publicKey.rawRepresentation,
                                                         paths: paths.files, receiptDirectory: paths.receiptDirectory,
                                                         configPath: paths.config).state, .managed)
        let originalReceipt = try Data(contentsOf: URL(fileURLWithPath: paths.receiptDirectory + "/dynject-engine.json"))
        let originalConfig = try Data(contentsOf: URL(fileURLWithPath: paths.config))
        let originalDaemon = try Data(contentsOf: URL(fileURLWithPath: paths.files["dynjectd"]!))
        var restarts = 0
        XCTAssertThrowsError(try EngineInstallTransaction.apply(packageDirectory: second, paths: paths,
                                                                  publicKey: key.publicKey.rawRepresentation,
                                                                  allowMigration: false,
                                                                  workbenchVersion: SemanticVersion("0.1.17")!,
                                                                  preflight: { _ in }, restartAndCheck: { _, _, _ in
            restarts += 1
            if restarts == 1 { throw EngineRelease.Failure.refused("injected health failure") }
        }, currentBuild: "26B131"))
        XCTAssertEqual(restarts, 2)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: paths.receiptDirectory + "/dynject-engine.json")), originalReceipt)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: paths.config)), originalConfig)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: paths.files["dynjectd"]!)), originalDaemon)
        XCTAssertEqual(EngineRelease.inspectInstallation(publicKey: key.publicKey.rawRepresentation,
                                                         paths: paths.files, receiptDirectory: paths.receiptDirectory,
                                                         configPath: paths.config).state, .managed)

        XCTAssertThrowsError(try EngineInstallTransaction.apply(packageDirectory: second, paths: paths,
                                                                  publicKey: key.publicKey.rawRepresentation,
                                                                  allowMigration: false,
                                                                  workbenchVersion: SemanticVersion("0.1.17")!,
                                                                  preflight: { _ in }, restartAndCheck: { _, _, _ in },
                                                                  interruptAfterWrite: { number in
            if number == 2 { throw EngineInstallTransaction.SimulatedInterruption() }
        }, currentBuild: "26B131"))
        XCTAssertNotEqual(try Data(contentsOf: URL(fileURLWithPath: paths.files["dynjectd"]!)), originalDaemon)
        var recoveryChecks = 0
        let recovered = try EngineInstallTransaction.recoverPending(paths: paths, publicKey: key.publicKey.rawRepresentation) {
            _, config, missing in
            XCTAssertEqual(config, sha256Hex(originalConfig))
            XCTAssertTrue(missing == false)
            recoveryChecks += 1
        }
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recoveryChecks, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: paths.files["dynjectd"]!)), originalDaemon)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: paths.config)), originalConfig)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: paths.receiptDirectory + "/dynject-engine.json")), originalReceipt)
        XCTAssertTrue(try EngineInstallTransaction.recoverPending(paths: paths, publicKey: key.publicKey.rawRepresentation) {
            _, _, _ in XCTFail("completed recovery must not run again")
        }.isEmpty)
    }
}
