import XCTest
@testable import DynjectCore

final class DaemonAbsenceTests: XCTestCase {
    // The shape of a real report from the test VM, cut down. The body is cut short on purpose.
    private let missedDeadline = """
    {"app_name":"dynjectd","timestamp":"2026-12-04 03:06:29.00 +0000","app_version":"","bug_type":"309","os_version":"macOS 27.2.1 (26B131)","name":"dynjectd"}
    {
      "uptime" : 190,
      "procName" : "dynjectd",
      "parentProc" : "launchd",
      "exception" : {"codes":"0x0000000000000000, 0x0000000000000000","rawCodes":[0,0],"type":"EXC_CRASH","signal":"SIGKILL"},
      "termination" : {"flags":2,"code":2,"namespace":"ENDPOINTSECURITY","indicator":"EndpointSecurity client terminated because it failed to respond to a message before its deadline"},
      "threads" : [{"id":1,"frames":[
    """
    private let trap = """
    {"app_name":"dynjectd","timestamp":"2026-12-04 03:09:49.00 +0000","bug_type":"309"}
    {
      "procName" : "dynjectd",
      "termination" : {"flags":0,"code":11,"namespace":"SIGNAL","indicator":"Segmentation fault: 11"}
    }
    """
    private let running = """
    [dynject_loader 03:05:09] dynject_loader: dynject_loader
    [dynjectd 03:05:09] dynjectd: starting
    [dynjectd 03:05:09] dynjectd: approval: enforce; 1 of 1 dylib(s) have a dylib-sha256 line
    [dynject_loader 03:05:09] dynject_loader: done dynjectd running (pid=774); amfid hook removed (one signature approved)
    [dynjectd 03:05:14] dynjectd: application.com.apple.TextEdit.1.2(TextEdit) MATCH (1 dylib(s) injected)
    """

    private func reason(dylibs: Int = 1, log: String, logModified: Date? = nil, errors: String = "",
                        report: DaemonCrashReport? = nil) -> DaemonAbsenceReason {
        DaemonAbsence.reason(configuredDylibs: dylibs, logTail: log, logModified: logModified,
                             errorLogTail: errors, newestReport: report)
    }

    func testReportsAreReadEvenWhenCutShort() throws {
        let report = try XCTUnwrap(DaemonAbsence.parseReport(missedDeadline, modified: nil))
        XCTAssertEqual(report.namespace, "ENDPOINTSECURITY")
        XCTAssertTrue(report.indicator.contains("before its deadline"))
        XCTAssertEqual(report.when, ISO8601DateFormatter().date(from: "2026-12-04T03:06:29Z"))

        let other = try XCTUnwrap(DaemonAbsence.parseReport(trap, modified: nil))
        XCTAssertEqual(other.namespace, "SIGNAL")
        XCTAssertEqual(other.indicator, "Segmentation fault: 11")

        XCTAssertNil(DaemonAbsence.parseReport(missedDeadline.replacingOccurrences(of: "dynjectd", with: "xpcproxy"), modified: nil))
        XCTAssertNil(DaemonAbsence.parseReport("not a report", modified: nil))
    }

    func testAnEmptyConfigIsNotAFailure() {
        let found = reason(dylibs: 0, log: running, errors: "error: no dylibs configured\n")
        XCTAssertEqual(found, .nothingToInject)
        XCTAssertFalse(found.isFailure)
    }

    func testAStopLineMeansItWasAsked() {
        let log = running + "\n[dynjectd 03:06:12] dynjectd: stopping on signal 15 (0 launch(es) still in flight)\n"
        XCTAssertEqual(reason(log: log), .stoppedOnRequest(signal: 15))
        // even with an older crash report lying around
        let old = DaemonCrashReport(when: Date(timeIntervalSince1970: 1_000), namespace: "SIGNAL", indicator: "x")
        XCTAssertEqual(reason(log: log, logModified: Date(timeIntervalSince1970: 9_000), report: old), .stoppedOnRequest(signal: 15))
    }

    func testAStopLineFromAnEarlierRunDoesNotCount() {
        let log = "[dynjectd 03:01:00] dynjectd: stopping on signal 15 (0 launch(es) still in flight)\n" + running
        XCTAssertEqual(reason(log: log), .unknown)
    }

    func testAReportDecidesBetweenTheSystemAndACrash() {
        let logTime = Date(timeIntervalSince1970: 5_000)
        let killed = DaemonCrashReport(when: logTime.addingTimeInterval(4), namespace: "ENDPOINTSECURITY", indicator: "deadline")
        XCTAssertEqual(reason(log: running, logModified: logTime, report: killed), .stoppedBySystem(when: killed.when))
        let crash = DaemonCrashReport(when: logTime.addingTimeInterval(4), namespace: "SIGNAL", indicator: "Segmentation fault: 11")
        let found = reason(log: running, logModified: logTime, report: crash)
        XCTAssertEqual(found, .crashed(when: crash.when, what: "Segmentation fault: 11"))
        XCTAssertTrue(found.isFailure)
        XCTAssertTrue(found.detail.contains("Segmentation fault"))
    }

    func testAReportFromBeforeTheLogWasLastWrittenIsIgnored() {
        let logTime = Date(timeIntervalSince1970: 50_000)
        let stale = DaemonCrashReport(when: logTime.addingTimeInterval(-3_600), namespace: "ENDPOINTSECURITY", indicator: "deadline")
        XCTAssertEqual(reason(log: running, logModified: logTime, report: stale), .unknown)
    }

    func testTheLoaderOrTheDaemonSaysWhyItDidNotStart() {
        let log = """
        [dynject_loader 03:05:09] dynject_loader: dynject_loader
        [dynject_loader 03:05:09] dynject_loader: ERROR amfid not found
        """
        XCTAssertEqual(reason(log: log), .failedToStart(message: "amfid not found"))
        let onlyLoader = "[dynject_loader 03:05:09] dynject_loader: dynject_loader\n"
        XCTAssertEqual(reason(log: onlyLoader, errors: "ES not permitted\nerror: must run as root\n"),
                       .failedToStart(message: "must run as root"))
        XCTAssertEqual(reason(log: "", errors: ""), .unknown)
    }

    /// Lines from the test VM (engine results 20261204-172006).
    func testTheBuildGatePause() {
        let paused = "[dynject_loader 15:21:26] dynject_loader: PAUSED macOS build 26B131 is not the build this engine was tested on (26A000); no allow file. nothing was patched and nothing is injected. to run on this build anyway, put its name alone in /opt/dynject/etc/allow-build (root-owned)"
        let log = running + "\n[dynjectd 03:06:00] dynjectd: stopping on signal 15\n[dynject_loader 15:21:26] dynject_loader: dynject_loader\n" + paused
        // An old crash report does not outrank the loader's own word in the last run.
        let stale = DaemonCrashReport(when: Date(), namespace: "SIGNAL", indicator: "Segmentation fault: 11")
        let why = DaemonAbsence.reason(configuredDylibs: 1, logTail: log, logModified: Date(), errorLogTail: "", newestReport: stale)
        XCTAssertEqual(why, .pausedForBuild(running: "26B131", tested: "26A000", why: "no allow file"))
        XCTAssertFalse(why.isFailure)
        XCTAssertEqual(why.summary, "Paused: macOS changed")
        XCTAssertTrue(why.detail.contains("26B131") && why.detail.contains("26A000"))
        XCTAssertFalse(why.detail.contains("allow file exists"))

        let refused = paused.replacingOccurrences(of: "; no allow file.", with: "; file or directory is not owner-controlled.")
        let second = DaemonAbsence.reason(configuredDylibs: 1, logTail: "[dynject_loader 15:22:06] dynject_loader: dynject_loader\n" + refused,
                                          logModified: nil, errorLogTail: "", newestReport: nil)
        XCTAssertEqual(second, .pausedForBuild(running: "26B131", tested: "26A000", why: "file or directory is not owner-controlled"))
        XCTAssertTrue(second.detail.contains("An allow file exists but was not accepted: file or directory is not owner-controlled."))

        // A pause in an earlier run does not describe a later run that started.
        let later = paused + "\n" + running + "\n[dynjectd 03:06:00] dynjectd: stopping on signal 15"
        XCTAssertEqual(DaemonAbsence.reason(configuredDylibs: 1, logTail: later, logModified: nil, errorLogTail: "", newestReport: nil),
                       .stoppedOnRequest(signal: 15))
        // A line that is not the loader's shape is not believed.
        XCTAssertNil(DaemonAbsence.parsePaused("dynject_loader: PAUSED macOS build ../x is not the build this engine was tested on (26A000); x. nothing was patched"))
        XCTAssertNil(DaemonAbsence.parsePaused("dynject_loader: PAUSED macOS build 26B131 for some other reason"))
    }

    func testTheAllowFileIsOneBuildNameBesideTheConfig() {
        XCTAssertEqual(BuildAllowance.path(configPath: "/opt/dynject/etc/dynjectd.conf"), "/opt/dynject/etc/allow-build")
        XCTAssertEqual(BuildAllowance.content(build: "26C5027f"), Data("26C5027f\n".utf8))
        for bad in ["", "26C5 ", "26C5\n26D1", "*", "../x", String(repeating: "1", count: 32)] {
            XCTAssertNil(BuildAllowance.content(build: bad), bad)
        }
    }

    func testTheNewestReportInADirectoryIsUsed() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-absence-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appendingPathComponent("dynjectd-2026-12-04-030629.ips")
        let new = dir.appendingPathComponent("dynjectd-2026-12-04-030949.ips")
        try missedDeadline.write(to: old, atomically: true, encoding: .utf8)
        try trap.write(to: new, atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("xpcproxy-2026-12-04-031000.ips"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: old.path)
        XCTAssertEqual(DaemonAbsence.newestReport(in: dir.path)?.namespace, "SIGNAL")
        XCTAssertNil(DaemonAbsence.newestReport(in: dir.path + "/missing"))
    }
}
