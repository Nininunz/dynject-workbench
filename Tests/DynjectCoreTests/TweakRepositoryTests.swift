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
}
