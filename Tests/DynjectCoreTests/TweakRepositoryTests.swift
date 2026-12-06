import CryptoKit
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

    /// A repository with a pinned key: its index counts only with the publisher's signature over those bytes, not
    /// expired, and never older than the one already saved. A refused fetch keeps the saved index.
    func testPinnedRepositoryNeedsAValidFreshSignatureAndNeverGoesBack() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-signed-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("subscriptions.json")
        let key = Curve25519.Signing.PrivateKey(), stranger = Curve25519.Signing.PrivateKey()
        let url = "https://example.org/signed/index.json", plain = "https://example.org/plain/index.json"
        let keys = [url: [key.publicKey.rawRepresentation]]
        let now = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15
        let good = "2027-06-01T00:00:00Z"
        func statement(_ index: Data, _ sequence: Int, expires: String = good,
                       by signer: Curve25519.Signing.PrivateKey? = nil) throws -> Data {
            let digest = TweakRepositorySignature.sha256(index)
            let signature = try (signer ?? key).signature(for: TweakRepositorySignature.message(sha256: digest, sequence: sequence, expires: expires))
            return try JSONSerialization.data(withJSONObject: ["formatVersion": 1, "sequence": sequence, "expires": expires,
                                                               "sha256": digest, "signature": signature.base64EncodedString()])
        }
        func versioned(_ version: String) -> [String: Any] {
            var e = entry()
            e["version"] = version
            e["url"] = "https://example.org/tweaks/clock-\(version).dwtweak"
            return e
        }
        var store = try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: false, keys: keys)
        try store.add(url)
        try store.add(plain)
        func check(_ index: Data, _ signature: Data?) throws {
            try store.refresh(fetcher: { asked, _ in
                guard asked.absoluteString.hasSuffix(".sig") else { return index }
                guard asked.absoluteString == url + ".sig", let signature else { throw TweakRepository.Failure.refused("no such file") }
                return signature
            }, now: now)
        }
        func signed() -> TweakRepositorySubscriptions.Subscription { store.subscriptions[0] }
        let one = try index([versioned("1.0.0")]), two = try index([versioned("1.0.0"), versioned("1.1.0")])

        // No signature file: nothing is saved for the pinned repository; the other one needs none.
        try check(one, nil)
        XCTAssertNil(signed().index)
        XCTAssertEqual(signed().lastError, "no such file")
        XCTAssertEqual(store.subscriptions[1].index?.packages.count, 1)
        XCTAssertEqual(store.subscriptions[1].trust(now: now), .unverified)

        try check(one, try statement(one, 3))
        XCTAssertNil(signed().lastError)
        XCTAssertEqual(signed().trust(now: now), .signed(sequence: 3, expires: try XCTUnwrap(TweakRepositorySignature.timestamp(good))))

        // Each of these is refused and leaves sequence 3 and its index in place.
        let refused: [(Data, Data, String)] = [
            (two, try statement(two, 4, by: stranger), "not signed by this repository's key"),
            (two, try statement(one, 4), "different index"),
            (two, try statement(two, 4, expires: "2027-01-01T00:00:00Z"), "expired"),
            (two, try statement(two, 2), "older than the one already saved"),
            (two, try statement(two, 3), "older than the one already saved"),
            (two, Data("{}".utf8), "not valid"),
        ]
        for (index, signature, why) in refused {
            try check(index, signature)
            XCTAssertTrue(signed().lastError?.contains(why) == true, "\(why): \(signed().lastError ?? "nil")")
            XCTAssertEqual(signed().index?.packages.count, 1, why)
            XCTAssertEqual(signed().signature?.sequence, 3, why)
        }

        // The same statement again is fine, and a higher sequence moves on.
        try check(one, try statement(one, 3))
        XCTAssertNil(signed().lastError)
        try check(two, try statement(two, 4))
        XCTAssertNil(signed().lastError)
        XCTAssertEqual(signed().index?.packages.count, 2)
        let reopened = try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: false, keys: keys)
        XCTAssertEqual(reopened.subscriptions[0].signature?.sequence, 4)

        // Past its date the saved index stops offering packages until it is checked again.
        let later = Date(timeIntervalSince1970: 1_900_000_000)
        XCTAssertEqual(signed().trust(now: later), .expired(try XCTUnwrap(TweakRepositorySignature.timestamp(good))))
        XCTAssertEqual(try store.select(identifier: "org.example.clock", from: url, now: now).entry.version, SemanticVersion("1.1.0"))
        XCTAssertThrowsError(try store.select(identifier: "org.example.clock", from: url, now: later)) {
            XCTAssertTrue($0.localizedDescription.contains("expired"), $0.localizedDescription)
        }
        // An update is only offered from an index that could be installed from.
        let behind = ["org.example.clock": SemanticVersion("1.0.0")!]
        // Update All names a tweak whose only newer version is in an expired index as blocked, with the reason.
        var alone = try TweakRepositorySubscriptions(file: folder.appendingPathComponent("alone.json"), seedDefaultCatalog: false, keys: keys)
        try alone.add(url)
        let aloneSignature = try statement(two, 4)
        try alone.refresh(fetcher: { asked, _ in asked.absoluteString.hasSuffix(".sig") ? aloneSignature : two }, now: now)
        let stale = alone.updateStatuses(installed: behind, now: later)
        XCTAssertEqual(stale.map(\.kind), [.blocked])
        XCTAssertTrue(stale.first?.notes.first.map { $0.contains("1.1.0") && $0.contains("expired") } ?? false, "\(stale)")
        XCTAssertEqual(alone.updateStatuses(installed: behind, now: now).map(\.kind), [.available])
        // With the unpinned repository listing the same version, that offer is usable and wins.
        XCTAssertEqual(store.updateStatuses(installed: behind, now: later).map(\.kind), [.available])
        func offered(_ date: Date) -> [String] {
            store.updates(installed: behind, now: date).flatMap { [$0.repositoryURL] + $0.otherSources }.map(\.absoluteString)
        }
        XCTAssertTrue(offered(now).contains(url))
        XCTAssertFalse(offered(later).contains(url))
        // A store saved before signatures: the pinned repository's index is there but was never checked.
        let old = try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: false, keys: [plain: [key.publicKey.rawRepresentation]])
        XCTAssertEqual(old.subscriptions[1].trust(now: now), .unsigned)
        XCTAssertThrowsError(try old.select(identifier: "org.example.clock", from: plain, now: now))
    }

    /// The catalog source in this repository is what gets published: its index has to carry the pinned key's
    /// signature (tools/catalog/sign-index.swift). Its date isn't judged here; staging checks that.
    // MARK: Keys the user adds (c2)

    private func statement(_ index: Data, _ sequence: Int, by key: Curve25519.Signing.PrivateKey,
                           expires: String = "2027-06-01T00:00:00Z") throws -> Data {
        let digest = TweakRepositorySignature.sha256(index)
        let signature = try key.signature(for: TweakRepositorySignature.message(sha256: digest, sequence: sequence, expires: expires))
        return try JSONSerialization.data(withJSONObject: ["formatVersion": 1, "sequence": sequence, "expires": expires,
                                                           "sha256": digest, "signature": signature.base64EncodedString()])
    }

    /// What Workbench 0.1.34 and earlier do with a store file: they accept version 1 only, and know no key field.
    private func olderBuildLoads(_ file: URL) throws -> Bool {
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return root["formatVersion"] as? Int == 1
    }

    /// A repository with a key the user added gets the default catalog's treatment, and says whose key it is.
    func testAddedKeyGetsThePinnedTreatment() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-added-key-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("subscriptions.json")
        let key = Curve25519.Signing.PrivateKey(), stranger = Curve25519.Signing.PrivateKey()
        let url = "https://example.org/theirs/index.json"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var store = try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: false, keys: [:])
        try store.add(url, key: key.publicKey.rawRepresentation)
        let fingerprint = TweakRepositorySubscriptions.Key.fingerprint(key.publicKey.rawRepresentation)
        XCTAssertEqual(store.subscriptions[0].key, .added(fingerprint: fingerprint))
        XCTAssertTrue(store.subscriptions[0].requiresSignature)

        var e = entry()
        let one = try index([e])
        e["version"] = "1.3.0"; e["url"] = "https://example.org/tweaks/clock-1.3.0.dwtweak"
        let two = try index([entry(), e])
        func check(_ index: Data, _ signature: Data?) throws {
            try store.refresh(fetcher: { asked, _ in
                guard asked.absoluteString.hasSuffix(".sig") else { return index }
                guard let signature else { throw TweakRepository.Failure.refused("no such file") }
                return signature
            }, now: now)
        }
        try check(one, nil)
        XCTAssertNil(store.subscriptions[0].index, "no signature, nothing saved")
        try check(one, try statement(one, 5, by: stranger))
        XCTAssertNil(store.subscriptions[0].index)
        XCTAssertEqual(store.subscriptions[0].lastError, "Tweak repository signature: not signed by this repository's key")
        try check(two, try statement(two, 5, by: key))
        XCTAssertEqual(store.subscriptions[0].index?.packages.count, 2)
        guard case .signed(sequence: 5, _) = store.subscriptions[0].trust(now: now) else { return XCTFail("\(store.subscriptions[0].trust(now: now))") }
        try check(one, try statement(one, 4, by: key))
        XCTAssertEqual(store.subscriptions[0].index?.packages.count, 2, "an older index is refused, the saved one stays")
        XCTAssertTrue(store.subscriptions[0].lastError?.contains("older than the one already saved") == true)

        // It survives a reload, in a store older builds refuse whole.
        let reloaded = try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: false, keys: [:])
        XCTAssertEqual(reloaded.subscriptions[0].key, .added(fingerprint: fingerprint))
        XCTAssertFalse(try olderBuildLoads(file))
    }

    /// The downgrade case from the plan: a repository that has a key is never served as an unverified one. An older
    /// build cannot load the store, so it can neither use the repository unverified nor save the store without the
    /// key; and a store edited down to version 1 with the key still in it is refused here too.
    func testAKeyedRepositoryNeverBecomesUnverifiedByItself() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-downgrade-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("subscriptions.json")
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let url = "https://example.org/theirs/index.json", plain = "https://example.org/plain/index.json"
        var store = try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: false, keys: [:])
        try store.add(plain)
        XCTAssertTrue(try olderBuildLoads(file), "without added keys the store stays version 1")
        try store.add(url, key: key)
        XCTAssertFalse(try olderBuildLoads(file))

        // Edited down by hand, key left in: version 1 no longer protects it.
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        root["formatVersion"] = 1
        let edited = folder.appendingPathComponent("edited.json")
        try JSONSerialization.data(withJSONObject: root).write(to: edited)
        XCTAssertThrowsError(try TweakRepositorySubscriptions(file: edited, seedDefaultCatalog: false, keys: [:]))
        // A key that is not a key.
        var bad = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var records = try XCTUnwrap(bad["repositories"] as? [[String: Any]])
        records[1]["key"] = "c2hvcnQ="
        bad["repositories"] = records
        try JSONSerialization.data(withJSONObject: bad).write(to: edited)
        XCTAssertThrowsError(try TweakRepositorySubscriptions(file: edited, seedDefaultCatalog: false, keys: [:]))
        // A version this build does not know.
        root["formatVersion"] = 3
        try JSONSerialization.data(withJSONObject: root).write(to: edited)
        XCTAssertThrowsError(try TweakRepositorySubscriptions(file: edited, seedDefaultCatalog: false, keys: [:]))

        // Other edits keep the key and the version.
        try store.setPrereleases(true, for: url)
        try store.remove(plain)
        XCTAssertFalse(try olderBuildLoads(file))
        XCTAssertTrue(store.subscriptions[0].requiresSignature)

        // Only the explicit act removes it; then, and only then, the store is version 1 again.
        try store.setKey(nil, for: url)
        XCTAssertEqual(store.subscriptions[0].key, .none)
        XCTAssertEqual(store.subscriptions[0].trust(), .unverified)
        XCTAssertTrue(try olderBuildLoads(file))
    }

    func testChangingOrRemovingAKeyDropsTheSavedStatement() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-key-change-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("subscriptions.json")
        let first = Curve25519.Signing.PrivateKey(), second = Curve25519.Signing.PrivateKey()
        let url = "https://example.org/theirs/index.json"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let one = try index([entry()])
        var store = try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: false, keys: [:])
        try store.add(url)
        XCTAssertEqual(store.subscriptions[0].trust(now: now), .unverified)
        func check(_ signature: Data?) throws {
            try store.refresh(fetcher: { asked, _ in
                guard asked.absoluteString.hasSuffix(".sig") else { return one }
                guard let signature else { throw TweakRepository.Failure.refused("no such file") }
                return signature
            }, now: now)
        }
        try check(nil)
        XCTAssertNotNil(store.subscriptions[0].index, "no key yet: the index is saved as unverified claims")

        // A key is added to a repository that had none: what is saved was never checked.
        try store.setKey(first.publicKey.rawRepresentation, for: url)
        XCTAssertEqual(store.subscriptions[0].trust(now: now), .unsigned)
        XCTAssertNotNil(store.subscriptions[0].trust(now: now).blocksInstall)
        XCTAssertTrue(store.updateCandidates(installed: ["org.example.clock": SemanticVersion("1.0.0")!], now: now).isEmpty)
        try check(try statement(one, 9, by: first))
        guard case .signed(sequence: 9, _) = store.subscriptions[0].trust(now: now) else { return XCTFail() }
        XCTAssertEqual(store.updateCandidates(installed: ["org.example.clock": SemanticVersion("1.0.0")!], now: now).count, 1)

        // Setting the same key again changes nothing.
        try store.setKey(first.publicKey.rawRepresentation, for: url)
        guard case .signed(sequence: 9, _) = store.subscriptions[0].trust(now: now) else { return XCTFail() }

        // Replaced: the old statement goes, the old key's signature no longer counts, the new key starts its own count.
        try store.setKey(second.publicKey.rawRepresentation, for: url)
        XCTAssertEqual(store.subscriptions[0].trust(now: now), .unsigned)
        try check(try statement(one, 10, by: first))
        XCTAssertEqual(store.subscriptions[0].trust(now: now), .unsigned)
        XCTAssertEqual(store.subscriptions[0].lastError, "Tweak repository signature: not signed by this repository's key")
        try check(try statement(one, 2, by: second))
        guard case .signed(sequence: 2, _) = store.subscriptions[0].trust(now: now) else { return XCTFail() }

        // Removed, explicitly: an unverified repository from here on.
        try store.setKey(nil, for: url)
        XCTAssertEqual(store.subscriptions[0].trust(now: now), .unverified)
        XCTAssertThrowsError(try store.setKey(nil, for: "https://example.org/unknown/index.json"))
    }

    func testAKeyChangedDuringACheckDiscardsWhatWasFetched() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-key-race-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("subscriptions.json")
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let url = "https://example.org/theirs/index.json"
        let one = try index([entry()])
        var store = try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: false, keys: [:])
        try store.add(url)
        // The index is fetched as an unverified one while another process adds a key.
        try store.refresh(fetcher: { _, _ in
            var other = try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: false, keys: [:])
            try other.setKey(key, for: url)
            return one
        })
        XCTAssertNil(store.subscriptions[0].index, "fetched without a signature check, so not saved under a key")
        XCTAssertTrue(store.subscriptions[0].requiresSignature)
    }

    func testBuiltInKeysCannotBeReplacedAndKeysAreParsedStrictly() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-key-builtin-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("subscriptions.json")
        let builtIn = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let mine = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let url = "https://example.org/first-party/index.json"
        var store = try TweakRepositorySubscriptions(file: file, seedDefaultCatalog: false, keys: [url: [builtIn]])
        XCTAssertThrowsError(try store.add(url, key: mine))
        try store.add(url)
        XCTAssertEqual(store.subscriptions[0].key, .builtIn)
        XCTAssertThrowsError(try store.setKey(mine, for: url))
        XCTAssertThrowsError(try store.setKey(nil, for: url))
        XCTAssertEqual(store.subscriptions[0].key, .builtIn)
        XCTAssertThrowsError(try store.add("https://example.org/x/index.json", key: Data(count: 31)))

        typealias Key = TweakRepositorySubscriptions.Key
        XCTAssertEqual(try Key.parse("  \(mine.base64EncodedString())\n"), mine)
        XCTAssertEqual(try Key.parse(file: mine), mine)
        XCTAssertEqual(try Key.parse(file: Data((mine.base64EncodedString() + "\n").utf8)), mine)
        for bad in ["", "not base64!", Data(count: 31).base64EncodedString(), Data(count: 33).base64EncodedString(),
                    mine.base64EncodedString() + mine.base64EncodedString()] {
            XCTAssertThrowsError(try Key.parse(bad), bad)
        }
        XCTAssertThrowsError(try Key.parse(file: Data(count: 4096)))
        XCTAssertEqual(Key.fingerprint(mine).count, 64)
    }

    /// The author's side of docs/publishing.md, end to end: the repository folder `new-repository.sh` makes, a key from
    /// the signing tool, one `publish.sh`, and then a store with that key added accepts what was published.
    func testARepositoryMadeWithTheTemplateIsAcceptedUnderItsKey() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let tools = root.appendingPathComponent("tools/catalog")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-template-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = folder.appendingPathComponent("my-tweaks"), key = folder.appendingPathComponent("my.key")
        @discardableResult func run(_ arguments: [String], in directory: URL, expect status: Int32 = 0) throws -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = arguments
            process.currentDirectoryURL = directory
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, status, "\(arguments): \(output)")
            return output
        }
        let base = "https://example.github.io/my-tweaks/"
        try run([tools.appendingPathComponent("new-repository.sh").path, repository.path, "--url", base, "--name", "example tweaks"], in: folder)
        try run([tools.appendingPathComponent("new-repository.sh").path, repository.path, "--url", base], in: folder, expect: 1)
        try run(["swift", "tools/sign-index.swift", "--generate-key", key.path], in: repository)
        let publicKey = try run(["swift", "tools/sign-index.swift", "--public", "--key", key.path], in: repository)
        let package = try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("catalog/packages"),
                                                                                includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "dwtweak" }.sorted { $0.path < $1.path }.first)
        // A key inside the folder would be published with it.
        try FileManager.default.copyItem(at: key, to: repository.appendingPathComponent("inside.key"))
        try run(["./publish.sh", "--key", "inside.key", package.path], in: repository, expect: 1)
        try FileManager.default.removeItem(at: repository.appendingPathComponent("inside.key"))
        try run(["./publish.sh", "--key", key.path, package.path], in: repository)

        let url = base + "index.json"
        var store = try TweakRepositorySubscriptions(file: folder.appendingPathComponent("subscriptions.json"), seedDefaultCatalog: false, keys: [:])
        try store.add(url, key: try TweakRepositorySubscriptions.Key.parse(publicKey))
        try store.refresh(fetcher: { asked, _ in
            XCTAssertTrue(asked.absoluteString.hasPrefix(base))
            return try Data(contentsOf: repository.appendingPathComponent(asked.lastPathComponent))
        })
        XCTAssertNil(store.subscriptions[0].lastError)
        XCTAssertEqual(store.subscriptions[0].index?.name, "example tweaks")
        let entry = try XCTUnwrap(store.subscriptions[0].index?.packages.first)
        XCTAssertEqual(entry.url.absoluteString, base + "packages/" + package.lastPathComponent)
        guard case .signed(sequence: 1, _) = store.subscriptions[0].trust() else { return XCTFail("\(store.subscriptions[0].trust())") }

        // A published version is never replaced by other bytes.
        let changed = folder.appendingPathComponent(package.lastPathComponent)
        try Data("other".utf8).write(to: changed)
        try run(["./publish.sh", "--key", key.path, changed.path], in: repository, expect: 1)
    }

    func testCatalogSourceIsSignedWithThePinnedKey() throws {
        let catalog = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("catalog")
        let statement = try TweakRepositorySignature.verify(
            index: try Data(contentsOf: catalog.appendingPathComponent("index.json")),
            signatureFile: try Data(contentsOf: catalog.appendingPathComponent("index.json.sig")),
            publicKeys: try XCTUnwrap(TweakRepositorySubscriptions.pinnedKeys[TweakRepositorySubscriptions.defaultCatalogURL.absoluteString]),
            now: Date(timeIntervalSince1970: 0))
        XCTAssertGreaterThanOrEqual(statement.sequence, 1)
    }

    /// The default catalog is the one repository with a pinned key, and it is the first-party release key.
    func testDefaultCatalogHasAPinnedKey() throws {
        XCTAssertEqual(TweakRepositorySubscriptions.pinnedKeys.keys.sorted(), [TweakRepositorySubscriptions.defaultCatalogURL.absoluteString])
        XCTAssertEqual(TweakRepositorySubscriptions.pinnedKeys.values.first, [try XCTUnwrap(EngineRelease.pinnedPublicKey)])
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

    func testUpdatesGiveOnePerTweakAndLeaveATieToTheUser() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-updates-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = "https://example.net/index.json", two = "https://example.org/index.json"
        func versioned(_ version: String, id: String = "org.example.clock") -> [String: Any] {
            var e = entry()
            e["identifier"] = id
            e["version"] = version
            e["url"] = "https://example.org/tweaks/\(id)-\(version).dwtweak"
            return e
        }
        var store = try TweakRepositorySubscriptions(file: folder.appendingPathComponent("subscriptions.json"))
        try store.add(one)
        try store.add(two)
        let first = try index([versioned("1.1.0"), versioned("1.3.0"), versioned("2.0.0", id: "org.example.other")])
        let second = try index([versioned("1.2.0"), versioned("0.5.0", id: "org.example.absent")])
        try store.refresh(fetcher: { url, _ in url.absoluteString == one ? first : second })
        let installed = ["org.example.clock": SemanticVersion("1.0.0")!, "org.example.other": SemanticVersion("2.0.0")!]

        // One update per tweak: the highest version, from the only repository that lists it. Nothing for a tweak
        // that is current, or for one that is not installed.
        var updates = store.updates(installed: installed)
        XCTAssertEqual(updates.map(\.entry.identifier), ["org.example.clock"])
        XCTAssertEqual(updates[0].entry.version, SemanticVersion("1.3.0"))
        XCTAssertEqual(updates[0].installedVersion, SemanticVersion("1.0.0"))
        XCTAssertEqual(updates[0].repositoryURL.absoluteString, one)
        XCTAssertTrue(updates[0].otherSources.isEmpty)

        // Both list the top version: the other source is reported, not chosen between.
        let tied = try index([versioned("1.3.0")])
        try store.refresh(fetcher: { url, _ in url.absoluteString == one ? first : tied })
        updates = store.updates(installed: installed)
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(([updates[0].repositoryURL] + updates[0].otherSources).map(\.absoluteString), [one, two])
        XCTAssertTrue(store.updates(installed: [:]).isEmpty)
    }

    /// Update All's view of the same indexes: an offer, an offer that needs a source, or the reason there is none.
    func testUpdateStatusesKeepAUsableOfferAndSayWhatWasLeftOut() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-status-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = "https://example.net/index.json", two = "https://example.org/index.json"
        func versioned(_ version: String, id: String) -> [String: Any] {
            var e = entry()
            e["identifier"] = id
            e["version"] = version
            e["url"] = "https://example.org/tweaks/\(id)-\(version).dwtweak"
            return e
        }
        var store = try TweakRepositorySubscriptions(file: folder.appendingPathComponent("subscriptions.json"))
        try store.add(one)
        try store.add(two)
        let first = try index([versioned("1.1.0", id: "a"), versioned("1.1.0", id: "tie"), versioned("3.0.0", id: "current")])
        let second = try index([versioned("2.0.0-beta.1", id: "a"), versioned("1.1.0", id: "tie"),
                                versioned("2.0.0-rc.1", id: "pre"), versioned("9.0.0", id: "absent")])
        try store.refresh(fetcher: { url, _ in url.absoluteString == one ? first : second })
        let v1 = SemanticVersion("1.0.0")!
        let statuses = store.updateStatuses(installed: ["a": v1, "tie": v1, "pre": v1, "current": SemanticVersion("3.0.0")!])
        XCTAssertEqual(statuses.map(\.identifier), ["a", "pre", "tie"])

        // A stable update stays available under a prerelease that isn't enabled, and the note says so.
        XCTAssertEqual(statuses[0].kind, .available)
        XCTAssertEqual(statuses[0].update?.entry.version, SemanticVersion("1.1.0"))
        XCTAssertEqual(statuses[0].notes.count, 1)
        XCTAssertTrue(statuses[0].notes[0].contains("2.0.0-beta.1") && statuses[0].notes[0].contains(two), statuses[0].notes[0])
        // Only a prerelease: nothing to offer, with the reason.
        XCTAssertEqual(statuses[1].kind, .blocked)
        XCTAssertNil(statuses[1].update)
        XCTAssertTrue(statuses[1].notes[0].contains("prereleases are off"), statuses[1].notes[0])
        // Two repositories list the same top version: an offer, with the choice left open.
        XCTAssertEqual(statuses[2].kind, .needsSourceChoice)
        XCTAssertEqual(statuses[2].update?.otherSources.count, 1)
        XCTAssertTrue(statuses[2].notes.isEmpty)

        try store.setPrereleases(true, for: two)
        XCTAssertEqual(store.updateStatuses(installed: ["a": v1])[0].update?.entry.version, SemanticVersion("2.0.0-beta.1"))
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
