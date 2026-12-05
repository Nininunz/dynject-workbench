import XCTest
@testable import DynjectCore

/// Workbench predicts what dynjectd decides with its own Swift copy of the rules (PolicyEvaluator, EffectiveConfig).
/// The engine's `dynject-policy explain` answers the same question from the daemon's own code. This runs a table
/// of configs and launches through both and fails on any difference.
///
/// It needs the tool: DY_POLICY_TOOL, or build/dynject-policy in a dynject-fork checkout beside this one
/// (`make build/dynject-policy` there). Without it the test is skipped.
final class PolicyToolComparisonTests: XCTestCase {
    struct Launch {
        var label: String
        var path: String
        /// nil: not in an app bundle. "": in a bundle, identifier unreadable.
        var identifier: String?
        var name: String { (path as NSString).lastPathComponent }
    }

    static let a = "/opt/dynject/lib/tweaks/libA.dylib", b = "/opt/dynject/lib/tweaks/libB.dylib"
    static let c = "/opt/dynject/lib/tweaks/libC.dylib"

    static let configs: [(name: String, text: String)] = [
        ("defaults only", "dylib:\(a)\n"),
        ("deny by default with allow overrides", """
        ui_apps:yes
        skip_helpers:yes
        dylib:\(a):deny
        dylib-override:\(a):allow:com.apple.TextEdit
        dylib:\(b)
        dylib-override:\(b):deny:com.apple.Safari
        dylib:\(c):allow
        dylib-override:\(c):deny:application.
        """),
        ("rules on the label and the program", """
        dylib:\(a)
        deny:Calculator
        allow:mytool
        allow:com.example.daemon
        deny:TextEdit.app
        """),
        ("ui apps off, helpers kept", """
        ui_apps:no
        skip_helpers:no
        dylib:\(a)
        allow:TextEdit
        allow:Helper
        """),
        ("override written before its dylib, later override shadowed, mixed case", """
        dylib-override:\(a):deny:com.apple.textedit
        dylib-override:\(a):allow:TextEdit
        dylib:\(a):deny
        dylib-override:\(a):allow:Safari
        dylib-override:\(a):deny:com.apple.Safari
        """),
        ("odd lines", """
        # comment
          dylib:\(a):allow
        dylib:\(b):nonsense
        dylib-override:\(b):allowed:TextEdit
        dylib-override:\(c):allow:TextEdit
        allow:
        deny:
        ui_apps:maybe
        skip_helpers: no
        allow: Finder
        dylib: \(c)
        no colon here
        unknown:setting
        dylib-override:\(a):deny:
        """),
        ("the same dylib twice, an override for each", """
        dylib:\(a):deny
        dylib:\(a):allow
        dylib-override:\(a):allow:TextEdit
        """),
        ("windows line ends and trailing spaces", "dylib:\(a):deny \r\ndylib-override:\(a):allow:TextEdit\r\nallow:mytool  \r\n"),
    ]

    static let launches: [Launch] = [
        Launch(label: "application.com.apple.TextEdit.1152921500311909930.1152921500311909935",
               path: "/System/Applications/TextEdit.app/Contents/MacOS/TextEdit", identifier: "com.apple.TextEdit"),
        // A label that claims TextEdit for another app, and for Safari.
        Launch(label: "application.com.apple.TextEdit.1.2", path: "/Applications/Other.app/Contents/MacOS/Other",
               identifier: "com.example.other"),
        Launch(label: "application.com.apple.TextEdit.1.2", path: "/Applications/Safari.app/Contents/MacOS/Safari",
               identifier: "com.apple.Safari"),
        Launch(label: "application.com.apple.Safari.1.2",
               path: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari",
               identifier: "com.apple.Safari"),
        Launch(label: "application.com.apple.safari.1.2", path: "/Applications/Safari.app/Contents/MacOS/Safari",
               identifier: "COM.APPLE.SAFARI"),
        Launch(label: "application.com.apple.TextEdit.1.2",
               path: "/System/Applications/TextEdit.app/Contents/MacOS/TextEdit", identifier: ""),
        Launch(label: "application.com.apple.calculator.1.2",
               path: "/System/Applications/Calculator.app/Contents/MacOS/Calculator", identifier: "com.apple.calculator"),
        Launch(label: "application.com.example.app.1.2",
               path: "/Applications/App.app/Contents/Frameworks/App Helper.app/Contents/MacOS/App Helper",
               identifier: "com.example.app.helper"),
        Launch(label: "com.apple.Finder", path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
               identifier: "com.apple.finder"),
        Launch(label: "com.apple.mdworker.shared.01000000-0400-0000-0000-000000000000",
               path: "/System/Library/Frameworks/CoreServices.framework/Frameworks/Metadata.framework/Versions/A/Support/mdworker_shared",
               identifier: nil),
        // "bird" as a whole word is a system daemon; inside Thunderbird it is not.
        Launch(label: "com.apple.bird", path: "/System/Library/PrivateFrameworks/CloudDocsDaemon.framework/Versions/A/Support/bird",
               identifier: nil),
        Launch(label: "application.org.mozilla.thunderbird.1.2", path: "/Applications/Thunderbird.app/Contents/MacOS/thunderbird",
               identifier: "org.mozilla.thunderbird"),
        Launch(label: "com.apple.logd_helper", path: "/usr/libexec/logd_helper", identifier: nil),
        Launch(label: "com.example.daemon", path: "/usr/local/bin/thing", identifier: nil),
        Launch(label: "com.example.mytool", path: "/usr/local/bin/mytool", identifier: nil),
        Launch(label: "homebrew.mxcl.thing", path: "/opt/homebrew/bin/thing", identifier: nil),
        Launch(label: "application.com.example.user.1.2", path: "/Users/someone/Applications/User.app/Contents/MacOS/User",
               identifier: "com.example.user"),
        Launch(label: "application.com.example.nested.1.2",
               path: "/Applications/Outer.app/Contents/Resources/Inner.app/Contents/MacOS/Inner", identifier: "com.example.inner"),
    ]

    static func tool() -> String? {
        if let given = ProcessInfo.processInfo.environment["DY_POLICY_TOOL"], !given.isEmpty { return given }
        let beside = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("dynject-fork/build/dynject-policy").path
        return FileManager.default.isExecutableFile(atPath: beside) ? beside : nil
    }

    func testTheSwiftMirrorAndTheEngineAgree() throws {
        guard let tool = Self.tool() else { throw XCTSkip("dynject-policy is not built; see the comment above") }
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var compared = 0
        var differences: [String] = []
        for (number, config) in Self.configs.enumerated() {
            let file = folder.appendingPathComponent("config-\(number).conf")
            try Data(config.text.utf8).write(to: file)
            let effective = EffectiveConfig(document: ConfigDocument(text: config.text), rules: .revised)
            for launch in Self.launches {
                var arguments = ["explain", "--config", file.path, "--label", launch.label, "--path", launch.path]
                switch launch.identifier {
                case nil: arguments.append("--no-bundle")
                case ""?: arguments.append("--identifier-unreadable")
                case let id?: arguments += ["--identifier", id]
                }
                let run = try ProcessRunner.run(tool, arguments)
                XCTAssertEqual(run.status, 0, run.stderr)
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(run.stdout.utf8)) as? [String: Any])
                let engineLabel = (json["labelGate"] as? [String: Any])?["pass"] as? Bool
                let engineProcess = (json["processGate"] as? [String: Any])?["pass"] as? Bool
                let engineDylibs = (json["dylibs"] as? [[String: Any]] ?? []).map {
                    "\($0["path"] as? String ?? "?")=\(($0["policy"] as? Bool) == true ? "yes" : "no")"
                }
                let engineWanted = json["wanted"] as? [String] ?? []

                let label = PolicyEvaluator.serviceGate(launch.label, config: effective, rules: .revised).passed
                let process = PolicyEvaluator.processGate(name: launch.name, path: launch.path, config: effective,
                                                          rules: .revised).passed
                let decisions = PolicyEvaluator.decisions(service: launch.label, bundleID: launch.identifier,
                                                          config: effective, rules: .revised) { _ in true }
                let dylibs = decisions.map { "\($0.dylibPath)=\($0.allowed ? "yes" : "no")" }
                let wanted = label && process ? decisions.filter(\.allowed).map(\.dylibPath) : []

                compared += 1
                let here = "[\(config.name)] \(launch.label) \(launch.name) id=\(launch.identifier ?? "none")"
                if engineLabel != label { differences.append("\(here): label gate engine=\(String(describing: engineLabel)) workbench=\(label)") }
                if engineProcess != process { differences.append("\(here): process gate engine=\(String(describing: engineProcess)) workbench=\(process)") }
                if engineDylibs != dylibs { differences.append("\(here): dylib policy engine=\(engineDylibs) workbench=\(dylibs)") }
                if engineWanted != wanted { differences.append("\(here): wanted engine=\(engineWanted) workbench=\(wanted)") }
            }
        }
        XCTAssertEqual(compared, Self.configs.count * Self.launches.count)
        XCTAssertTrue(differences.isEmpty, "\(differences.count) difference(s):\n" + differences.joined(separator: "\n"))
    }
}
