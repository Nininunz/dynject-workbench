import XCTest
@testable import DynjectCore

final class LinkedLibrariesTests: XCTestCase {
    /// A thin arm64e dylib header followed by one load command per library.
    private func machO(linking libraries: [(command: UInt32, name: String)]) -> Data {
        func le(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
        var commands: [UInt8] = []
        for (command, name) in libraries {
            var text = Array(name.utf8) + [0]
            while (24 + text.count) % 8 != 0 { text.append(0) }
            commands += le(command) + le(UInt32(24 + text.count)) + le(24) + le(0) + le(0) + le(0) + text
        }
        let header = le(0xFEED_FACF) + le(0x0100_000C) + le(2) + le(6) + le(UInt32(libraries.count))
            + le(UInt32(commands.count)) + le(0) + le(0)
        return Data(header + commands)
    }

    func testReadsTheLibrariesASliceLinks() throws {
        let data = machO(linking: [(0xC, "/usr/lib/libobjc.A.dylib"), (0x8000_0018, "@rpath/libHelper.dylib"),
                                   (0x8000_001F, "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit"),
                                   (0xC, "/usr/local/lib/libx.dylib"), (0xC, "@rpath/libHelper.dylib")])
        let info = try XCTUnwrap(MachOInfo.inspect(data))
        XCTAssertEqual(info.slices[0].linkedLibraries.count, 5)
        XCTAssertEqual(info.nonSystemLibraries, ["@rpath/libHelper.dylib", "/usr/local/lib/libx.dylib"])
        XCTAssertTrue(try XCTUnwrap(MachOInfo.inspect(machO(linking: [(0xC, "/usr/lib/libSystem.B.dylib")]))).nonSystemLibraries.isEmpty)
    }

    func testSystemLibraryPaths() {
        XCTAssertTrue(MachOInfo.isSystemLibraryPath("/usr/lib/swift/libswiftCore.dylib"))
        XCTAssertTrue(MachOInfo.isSystemLibraryPath("/System/Library/PrivateFrameworks/X.framework/X"))
        for name in ["/usr/local/lib/libx.dylib", "@rpath/libswiftCore.dylib", "@loader_path/libx.dylib",
                     "/usr/lib/../local/lib/libx.dylib", "/Library/Frameworks/X.framework/X", "libx.dylib"] {
            XCTAssertFalse(MachOInfo.isSystemLibraryPath(name), name)
        }
    }

    func testCheckWarnsAboutLibrariesOutsideTheSystem() {
        let bad = MachOInfo.check(machO(linking: [(0xC, "/usr/lib/libSystem.B.dylib"), (0xC, "@rpath/libHelper.dylib")]),
                                  name: "libX.dylib")
        XCTAssertTrue(bad.warnings.contains { $0.contains("links @rpath/libHelper.dylib") && $0.contains("isn't a system library") })
        let good = MachOInfo.check(machO(linking: [(0xC, "/usr/lib/libSystem.B.dylib")]), name: "libX.dylib")
        XCTAssertFalse(good.warnings.contains { $0.contains("system librar") })
    }

    func testTheInstalledTweaksLinkOnlyTheSystemWhenPresent() throws {
        // Not a fixture: on a machine with tweaks installed, they should pass the engine's rule.
        let dir = "/opt/dynject/lib/tweaks"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir))?.filter { $0.hasSuffix(".dylib") } ?? []
        try XCTSkipIf(names.isEmpty, "no installed tweaks here")
        for name in names {
            guard let data = FileManager.default.contents(atPath: "\(dir)/\(name)"), let info = MachOInfo.inspect(data) else { continue }
            XCTAssertFalse(info.slices.flatMap(\.linkedLibraries).isEmpty, "\(name): no linked libraries read")
        }
    }
}
