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

    private func fixture(version: String = "0.1.0-alpha.1") throws -> (Data, Data, Data) {
        var zip = ZipBuilder()
        var hashes: [String: String] = [:]
        for name in EngineRelease.fileNames {
            let data = Data("release fixture: \(name)".utf8)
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
        let package = EngineRelease.Package(manifest: manifest, archiveSHA256: sha256Hex(archive), directory: root.path)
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
        let (manifest, signature, _) = try fixture()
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
                                              workbenchVersion: SemanticVersion("0.1.17")!).contains("fresh install"))
    }
}
