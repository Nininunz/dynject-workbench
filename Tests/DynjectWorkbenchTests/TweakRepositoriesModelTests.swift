@testable import DynjectWorkbench
import DynjectCore
import XCTest

@MainActor
final class TweakRepositoriesModelTests: XCTestCase {
    func testAddPreferenceReloadAndRemoveUseIsolatedStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("repo-ui-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Repositories/subscriptions.json")
        let model = TweakRepositoriesModel(file: file)
        model.add("http://example.org/index.json", includePrereleases: false)
        XCTAssertNotNil(model.error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        let url = URL(string: "https://example.org/index.json")!
        model.add("  \(url.absoluteString)  ", includePrereleases: false)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.subscriptions.map(\.url), [url])
        model.setPrereleases(true, for: url)
        XCTAssertTrue(try TweakRepositorySubscriptions(file: file).subscriptions[0].includePrereleases)
        model.reload()
        XCTAssertTrue(model.subscriptions[0].includePrereleases)
        model.remove(url)
        XCTAssertTrue(model.subscriptions.isEmpty)
        XCTAssertTrue(try TweakRepositorySubscriptions(file: file).subscriptions.isEmpty)
    }

    func testExplicitCheckShowsProgressAndSavesIndexWithoutNetwork() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("repo-ui-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Repositories/subscriptions.json")
        let model = TweakRepositoriesModel(file: file)
        model.add("https://example.org/index.json", includePrereleases: false)
        let bytes = try JSONSerialization.data(withJSONObject: ["formatVersion": 1, "name": "fixture", "packages": []])
        model.check(fetcher: { _, _ in bytes })
        for _ in 0..<100 where model.isChecking {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(model.isChecking)
        XCTAssertEqual(model.checkedCount, 1)
        XCTAssertEqual(model.totalCount, 1)
        XCTAssertEqual(model.subscriptions.first?.index?.name, "fixture")
    }
}
