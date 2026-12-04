import Foundation
import XCTest
@testable import DynjectCore

final class TweakRepositoryTests: XCTestCase {
    private func entry() -> [String: Any] {
        ["identifier": "org.example.clock", "name": "clock", "summary": "a small clock tweak",
         "version": "1.2.0", "url": "https://example.org/tweaks/clock-1.2.0.dwtweak",
         "sha256": String(repeating: "a", count: 64), "size": 12_345]
    }

    private func index(_ packages: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["formatVersion": 1, "name": "example tweaks", "packages": packages])
    }

    func testDefaultCatalogAppearsWithoutFetchingAndCanBeRemoved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-default-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("subscriptions.json")
        var store = try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: true)
        XCTAssertEqual(store.subscriptions.map(\.url), [TweakRepositorySubscriptions.defaultCatalogURL])
        XCTAssertNil(store.subscriptions[0].lastSuccess)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try store.remove(TweakRepositorySubscriptions.defaultCatalogURL.absoluteString)
        XCTAssertTrue(store.subscriptions.isEmpty)
        XCTAssertTrue(try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: true).subscriptions.isEmpty)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        XCTAssertEqual(saved?["formatVersion"] as? Int, 1)
        XCTAssertEqual(saved?["defaultCatalogSeeded"] as? Bool, true)
    }

    func testVersionOneStoreAddsDefaultOnlyOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-default-migration-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("subscriptions.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let custom = "https://example.org/index.json"
        let old: [String: Any] = ["formatVersion": 1, "repositories": [["url": custom, "includePrereleases": false]]]
        try JSONSerialization.data(withJSONObject: old).write(to: file)
        var store = try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: true)
        XCTAssertEqual(store.subscriptions.map(\.url.absoluteString),
                       [TweakRepositorySubscriptions.defaultCatalogURL.absoluteString, custom])
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["formatVersion"] as? Int, 1)
        try store.remove(TweakRepositorySubscriptions.defaultCatalogURL.absoluteString)
        XCTAssertEqual(try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: true).subscriptions.map(\.url.absoluteString), [custom])
        let updated = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        XCTAssertEqual(updated?["formatVersion"] as? Int, 1)
        XCTAssertEqual(updated?["defaultCatalogSeeded"] as? Bool, true)
    }

    func testValidIndexAndReadOnlyFetcher() throws {
        let data = try index([entry()])
        let source = URL(string: "https://example.org/dynject/index.json")!
        let parsed = try TweakRepository.inspect(source) { url, limit in
            XCTAssertEqual(url, source)
            XCTAssertEqual(limit, 1 << 20)
            return data
        }
        XCTAssertEqual(parsed.name, "example tweaks")
        XCTAssertEqual(parsed.packages.map(\.identifier), ["org.example.clock"])
        XCTAssertEqual(parsed.packages[0].version.description, "1.2.0")
        XCTAssertEqual(parsed.packages[0].size, 12_345)
    }

    func testDuplicateKeysAndVersionsFail() throws {
        let duplicateKey = Data(#"{"formatVersion":1,"name":"x","name":"y","packages":[]}"#.utf8)
        XCTAssertThrowsError(try TweakRepository.parse(duplicateKey))
        let nestedDuplicate = Data(#"{"formatVersion":1,"name":"x","packages":[{"identifier":"a","identifier":"b"}]}"#.utf8)
        XCTAssertThrowsError(try TweakRepository.parse(nestedDuplicate))
        XCTAssertThrowsError(try TweakRepository.parse(index([entry(), entry()])))
    }

    func testUntrustedFieldsAndUrlsFail() throws {
        var changed = entry()
        changed["url"] = "http://example.org/tweaks/clock.dwtweak"
        XCTAssertThrowsError(try TweakRepository.parse(index([changed])))
        changed = entry()
        changed["url"] = "https://user:password@example.org/tweaks/clock.dwtweak"
        XCTAssertThrowsError(try TweakRepository.parse(index([changed])))
        changed = entry()
        changed["url"] = "https://example.org/tweaks/clock.dwtweak?token=secret"
        XCTAssertThrowsError(try TweakRepository.parse(index([changed])))
        changed = entry()
        changed["url"] = "https://example.org/tweaks/clock .dwtweak"
        XCTAssertThrowsError(try TweakRepository.parse(index([changed])))
        changed = entry()
        changed["sha256"] = String(repeating: "A", count: 64)
        XCTAssertThrowsError(try TweakRepository.parse(index([changed])))
        changed = entry()
        changed["summary"] = "hello\nworld"
        XCTAssertThrowsError(try TweakRepository.parse(index([changed])))
        changed = entry()
        changed["size"] = 0
        XCTAssertThrowsError(try TweakRepository.parse(index([changed])))
        changed = entry()
        changed["size"] = 1.5
        XCTAssertThrowsError(try TweakRepository.parse(index([changed])))
        changed = entry()
        changed["unexpected"] = "value"
        XCTAssertThrowsError(try TweakRepository.parse(index([changed])))
    }

    func testIndexAndVersionLimitsFail() throws {
        XCTAssertThrowsError(try TweakRepository.parse(Data(repeating: 32, count: TweakRepository.maxIndexBytes + 1)))
        let fractionalFormat = Data(#"{"formatVersion":1.5,"name":"x","packages":[]}"#.utf8)
        XCTAssertThrowsError(try TweakRepository.parse(fractionalFormat))
        XCTAssertThrowsError(try TweakRepository.parse(index(Array(repeating: [:], count: TweakRepository.maxEntries + 1))))
        var changed = entry()
        changed["version"] = "1.02.0"
        XCTAssertThrowsError(try TweakRepository.parse(index([changed])))
        changed = entry()
        changed["size"] = TweakRepository.maxPackageBytes + 1
        XCTAssertThrowsError(try TweakRepository.parse(index([changed])))
        XCTAssertThrowsError(try TweakRepository.inspect(URL(string: "https://example.org/index.json#fragment")!) { _, _ in
            XCTFail("invalid URL reached fetcher")
            return Data()
        })
    }

    func testSelectPicksANamedOrHighestVersionAndNeverBreaksATie() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-select-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = "https://example.org/index.json", two = "https://example.net/index.json"
        func versioned(_ version: String, id: String = "org.example.clock") -> [String: Any] {
            var e = entry()
            e["identifier"] = id
            e["version"] = version
            e["url"] = "https://example.org/tweaks/\(id)-\(version).dwtweak"
            return e
        }
        var store = try TweakRepositorySubscriptions(file: folder.appendingPathComponent("subscriptions.json"))
        try store.add(one)
        XCTAssertThrowsError(try store.select(identifier: "org.example.clock")) {
            XCTAssertTrue($0.localizedDescription.contains("dw repo check"), $0.localizedDescription)
        }
        let first = try index([versioned("1.0.0"), versioned("1.2.0"), versioned("2.0.0-beta.1"), versioned("0.9.0", id: "org.example.other")])
        try store.refresh(fetcher: { _, _ in first })

        XCTAssertEqual(try store.select(identifier: "org.example.clock").entry.version, SemanticVersion("1.2.0"))
        let older = try store.select(identifier: "org.example.clock", version: SemanticVersion("1.0.0"))
        XCTAssertEqual(older.entry.version, SemanticVersion("1.0.0"))
        XCTAssertEqual(older.repositoryURL.absoluteString, one)
        XCTAssertThrowsError(try store.select(identifier: "org.example.clock", version: SemanticVersion("2.0.0-beta.1"))) {
            XCTAssertTrue($0.localizedDescription.contains("dw repo prerelease \(one) on"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try store.select(identifier: "org.example.clock", version: SemanticVersion("3.0.0"))) {
            XCTAssertTrue($0.localizedDescription.contains("listed versions: 2.0.0-beta.1, 1.2.0, 1.0.0"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try store.select(identifier: "org.example.missing"))
        XCTAssertThrowsError(try store.select(identifier: "org.example.clock", from: two))

        try store.setPrereleases(true, for: one)
        XCTAssertEqual(try store.select(identifier: "org.example.clock").entry.version, SemanticVersion("2.0.0-beta.1"))

        try store.add(two)
        let second = try index([versioned("1.1.0")])
        try store.refresh(fetcher: { url, _ in url.absoluteString == one ? first : second })
        XCTAssertThrowsError(try store.select(identifier: "org.example.clock")) {
            XCTAssertTrue($0.localizedDescription.contains("--from"), $0.localizedDescription)
        }
        XCTAssertEqual(try store.select(identifier: "org.example.clock", from: two).entry.version, SemanticVersion("1.1.0"))
        // Only one repository lists that version, so naming it is enough.
        XCTAssertEqual(try store.select(identifier: "org.example.clock", version: SemanticVersion("1.0.0")).repositoryURL.absoluteString, one)
    }

    func testSubscriptionsKeepLastGoodSnapshotAndError() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-store-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("subscriptions.json")
        let source = "https://example.org/index.json"
        var store = try TweakRepositorySubscriptions(file: file)
        try store.add(source)
        XCTAssertThrowsError(try store.add(source))
        let fetchedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let bytes = try index([entry()])
        try store.refresh(fetcher: { _, _ in bytes }, now: fetchedAt)
        XCTAssertEqual(store.subscriptions[0].index?.packages.count, 1)
        try store.refresh(fetcher: { _, _ in throw TweakRepository.Failure.refused("offline") },
                          now: fetchedAt.addingTimeInterval(60))
        let reopened = try TweakRepositorySubscriptions(file: file)
        XCTAssertEqual(reopened.subscriptions[0].lastSuccess, fetchedAt)
        XCTAssertEqual(reopened.subscriptions[0].index?.packages.count, 1)
        XCTAssertTrue(reopened.subscriptions[0].lastError?.contains("offline") == true)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testStaleEditorsPreserveEachOthersChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-edit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("subscriptions.json")
        let first = "https://example.org/first.json"
        let second = "https://example.org/second.json"
        var workbench = try TweakRepositorySubscriptions(file: file)
        var cli = try TweakRepositorySubscriptions(file: file)
        try workbench.add(first)
        try cli.add(second)
        XCTAssertEqual(try TweakRepositorySubscriptions(file: file).subscriptions.map(\.url.absoluteString), [first, second])
        try workbench.setPrereleases(true, for: second)
        try cli.remove(first)
        let saved = try TweakRepositorySubscriptions(file: file).subscriptions
        XCTAssertEqual(saved.map(\.url.absoluteString), [second])
        XCTAssertTrue(saved[0].includePrereleases)
    }

    func testRefreshPreservesConcurrentEditAndDoesNotResurrectRemoval() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-refresh-edit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("subscriptions.json")
        let first = "https://example.org/first.json"
        let second = "https://example.org/second.json"
        var check = try TweakRepositorySubscriptions(file: file)
        try check.add(first)
        let bytes = try index([])
        try check.refresh(fetcher: { _, _ in
            var cli = try TweakRepositorySubscriptions(file: file)
            try cli.add(second, includePrereleases: true)
            return bytes
        })
        var saved = try TweakRepositorySubscriptions(file: file).subscriptions
        XCTAssertEqual(saved.map(\.url.absoluteString), [first, second])
        XCTAssertEqual(saved[0].index?.name, "example tweaks")
        XCTAssertTrue(saved[1].includePrereleases)

        try check.refresh(fetcher: { url, _ in
            if url.absoluteString == first {
                var cli = try TweakRepositorySubscriptions(file: file)
                try cli.remove(first)
            }
            return bytes
        })
        saved = try TweakRepositorySubscriptions(file: file).subscriptions
        XCTAssertEqual(saved.map(\.url.absoluteString), [second])
        XCTAssertTrue(saved[0].includePrereleases)
    }

    func testUpdateCandidatesRespectInstalledVersionAndPrereleaseChoice() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-store-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        var store = try TweakRepositorySubscriptions(file: folder.appendingPathComponent("subscriptions.json"))
        let source = "https://example.org/index.json"
        try store.add(source)
        var stable = entry()
        stable["version"] = "1.3.0"
        var preview = entry()
        preview["version"] = "1.4.0-beta.1"
        let bytes = try index([stable, preview])
        try store.refresh(fetcher: { _, _ in bytes })
        let installed = ["org.example.clock": SemanticVersion("1.2.0")!]
        XCTAssertEqual(store.updateCandidates(installed: installed).map { $0.entry.version.description }, ["1.3.0"])
        try store.setPrereleases(true, for: source)
        XCTAssertEqual(store.updateCandidates(installed: installed).map { $0.entry.version.description }, ["1.4.0-beta.1"])
        XCTAssertTrue(store.updateCandidates(installed: ["org.example.clock": SemanticVersion("2.0.0")!]).isEmpty)
        try store.remove(source)
        XCTAssertTrue(store.subscriptions.isEmpty)
    }

    func testInstalledVersionRequiresDylibAtActiveLocation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("repo-installed-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let locations = TweakLocations.sandbox(root: root)
        let dylib = "/opt/dynject/lib/tweaks/libClock.dylib"
        let plist: [String: Any] = ["formatVersion": 1, "identifier": "org.example.clock",
                                    "name": "clock", "version": "1.2.0", "dylib": dylib]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let manifest = try XCTUnwrap(TweakManifestParser.parse(data: data, path: "clock.workbench.plist",
                                                             fileExists: { _ in true }).0)
        XCTAssertTrue(TweakRepositorySubscriptions.installedVersions(manifests: [manifest], locations: locations).isEmpty)
        let file = URL(fileURLWithPath: locations.filePath(forDylib: dylib))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture dylib".utf8).write(to: file)
        XCTAssertEqual(TweakRepositorySubscriptions.installedVersions(manifests: [manifest], locations: locations)[manifest.id]?.description,
                       "1.2.0")
    }

    func testStoppedCheckKeepsCompletedIndexes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-stop-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        var store = try TweakRepositorySubscriptions(file: folder.appendingPathComponent("subscriptions.json"))
        try store.add("https://example.org/one.json")
        try store.add("https://example.org/two.json")
        let bytes = try index([])
        var calls = 0
        var progress: [Int] = []
        try store.refresh(fetcher: { _, _ in calls += 1; return bytes },
                          shouldContinue: { calls == 0 }, progress: { done, total in
            XCTAssertEqual(total, 2)
            progress.append(done)
        })
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(progress, [1])
        let reopened = try TweakRepositorySubscriptions(file: store.file)
        XCTAssertNotNil(reopened.subscriptions[0].lastSuccess)
        XCTAssertNil(reopened.subscriptions[1].lastSuccess)
    }
}
