import Foundation

/// Why no dynjectd is running, worked out from what the engine and macOS already write down:
/// the config, the daemon's log, its error log, and crash reports. Nothing here starts or changes
/// anything. It can be wrong: the log has no dates, so a report is matched to the log by file times.
public enum DaemonAbsenceReason: Equatable, Sendable {
    /// The config names no dylib. dynjectd exits at start in that case, by design.
    case nothingToInject
    /// The last thing the daemon logged was that it is stopping on a signal (a restart or an unload).
    case stoppedOnRequest(signal: Int)
    /// macOS killed it for not answering a launch in time.
    case stoppedBySystem(when: Date?)
    /// A crash report exists that is not the case above.
    case crashed(when: Date?, what: String)
    /// The loader refused to start on a macOS build it was not tested on (the engine's build gate).
    /// `why` is the loader's own words about the allow file ("no allow file", or what is wrong with it).
    case pausedForBuild(running: String, tested: String, why: String)
    /// The loader or the daemon said why it did not start.
    case failedToStart(message: String)
    case unknown

    /// One short line for the sidebar and status chips.
    public var summary: String {
        switch self {
        case .nothingToInject: return "Nothing to inject"
        case .stoppedOnRequest: return "Stopped on request"
        case .stoppedBySystem: return "Stopped by macOS"
        case .crashed: return "Crashed"
        case .pausedForBuild: return "Paused: macOS changed"
        case .failedToStart: return "Did not start"
        case .unknown: return "Not running"
        }
    }

    /// A sentence or two for the daemon page.
    public var detail: String {
        switch self {
        case .nothingToInject:
            return "The config lists no dylib, and dynjectd exits at start when there is nothing to inject. "
                + "It starts again when a tweak is installed."
        case .stoppedOnRequest(let signal):
            return "dynjectd stopped when it was asked to (signal \(signal)) and was not started again. "
                + "Restart Dynject to inject again."
        case .stoppedBySystem(let when):
            return "macOS ended dynjectd\(Self.at(when)) because it did not answer a launch in time. "
                + "Apps launch normally without tweaks until Dynject is restarted."
        case .crashed(let when, let what):
            return "dynjectd crashed\(Self.at(when))\(what.isEmpty ? "" : " (\(what))"). "
                + "Apps launch normally without tweaks until Dynject is restarted."
        case .pausedForBuild(let running, let tested, let why):
            let file = why == "no allow file" ? "" : " An allow file exists but was not accepted: \(why)."
            return "macOS is now build \(running), and this engine was tested on \(tested), so it started nothing: "
                + "the code-signing daemon is not patched and apps launch normally without tweaks.\(file) "
                + "Install an engine release for this build when there is one. Running this engine here anyway is "
                + "possible, at your own risk, for this build only."
        case .failedToStart(let message):
            return "The last start failed: \(message)"
        case .unknown:
            return "No dynjectd process is running, and neither its log nor a crash report says why. "
                + "Nothing is being injected."
        }
    }

    /// Whether this is a state the user chose or caused by an empty config, not a failure.
    public var isFailure: Bool {
        switch self {
        case .nothingToInject, .stoppedOnRequest, .pausedForBuild: return false
        default: return true
        }
    }

    private static func at(_ date: Date?) -> String {
        guard let date else { return "" }
        return " at " + date.formatted(date: .abbreviated, time: .shortened)
    }
}

/// What one crash report says about how dynjectd ended.
public struct DaemonCrashReport: Equatable, Sendable {
    public var when: Date?
    /// The termination namespace, such as ENDPOINTSECURITY or SIGNAL.
    public var namespace: String
    /// The termination's own description.
    public var indicator: String

    public init(when: Date?, namespace: String, indicator: String) {
        self.when = when
        self.namespace = namespace
        self.indicator = indicator
    }
}

public enum DaemonAbsence {
    public static let liveReportsDirectory = "/Library/Logs/DiagnosticReports"

    /// - Parameters:
    ///   - configuredDylibs: how many dylib lines the config on disk has.
    ///   - logTail: the end of dynjectd.log, which the loader and the daemon share.
    ///   - logModified: when that file was last written. A report older than this, less a minute,
    ///     belongs to an earlier daemon and is ignored.
    ///   - errorLogTail: the end of dynjectd.error.log.
    ///   - newestReport: the most recent dynjectd crash report, if one can be read.
    public static func reason(configuredDylibs: Int, logTail: String, logModified: Date?,
                              errorLogTail: String, newestReport: DaemonCrashReport?) -> DaemonAbsenceReason {
        if configuredDylibs == 0 { return .nothingToInject }

        let lines = logTail.split(whereSeparator: \.isNewline).map(String.init)
        // The loader writes a line with only its name at each run; what follows is that run.
        let lastRun = lines.lastIndex { $0.hasSuffix("dynject_loader: dynject_loader") }
        let run = lastRun.map { Array(lines[$0...]) } ?? lines
        let daemonStarted = run.contains { $0.hasSuffix("dynjectd: starting") }

        // The build gate: the loader's last word in this run, before it looked at anything else.
        if !daemonStarted, let line = run.last(where: { $0.contains("dynject_loader: PAUSED macOS build ") }),
           let paused = parsePaused(line) {
            return paused
        }
        if daemonStarted, let stop = run.last(where: { $0.contains("dynjectd: stopping on signal ") }),
           let signal = stop.components(separatedBy: "stopping on signal ").last?
            .prefix(while: \.isNumber), let number = Int(signal) {
            return .stoppedOnRequest(signal: number)
        }
        if let report = newestReport, reportBelongs(report, toLogWritten: logModified) {
            if report.namespace == "ENDPOINTSECURITY" { return .stoppedBySystem(when: report.when) }
            return .crashed(when: report.when, what: report.indicator)
        }
        if !daemonStarted {
            if let error = run.last(where: { $0.contains("dynject_loader: ERROR ") }),
               let message = error.components(separatedBy: "dynject_loader: ERROR ").last {
                return .failedToStart(message: message)
            }
            if let error = errorLogTail.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("error: ") }) {
                return .failedToStart(message: String(error.dropFirst("error: ".count)))
            }
        }
        return .unknown
    }

    /// "… PAUSED macOS build X is not the build this engine was tested on (Y); <why>. nothing was patched …"
    static func parsePaused(_ line: String) -> DaemonAbsenceReason? {
        guard let start = line.range(of: "PAUSED macOS build ") else { return nil }
        let rest = line[start.upperBound...]
        let running = String(rest.prefix { $0.isLetter || $0.isNumber })
        guard let open = rest.range(of: "tested on ("), let close = rest[open.upperBound...].firstIndex(of: ")") else { return nil }
        let tested = String(rest[open.upperBound..<close])
        var why = ""
        if let semi = rest[close...].range(of: "; "), let end = rest[semi.upperBound...].range(of: ". nothing was patched") {
            why = String(rest[semi.upperBound..<end.lowerBound])
        }
        guard BuildAllowance.nameOK(running), BuildAllowance.nameOK(tested) else { return nil }
        return .pausedForBuild(running: running, tested: tested, why: why)
    }

    static func reportBelongs(_ report: DaemonCrashReport, toLogWritten logModified: Date?) -> Bool {
        guard let when = report.when, let logModified else { return true }
        return when >= logModified.addingTimeInterval(-60)
    }

    /// Reads a crash report (.ips): a one-line JSON header, then a JSON body. Only three values are
    /// taken, by searching the text, so a report that is cut short or has a field this doesn't know
    /// still reads. Returns nil when the text isn't a report about dynjectd.
    public static func parseReport(_ text: String, modified: Date?) -> DaemonCrashReport? {
        guard let headerEnd = text.firstIndex(where: \.isNewline) else { return nil }
        let header = String(text[..<headerEnd])
        guard value(of: "app_name", in: header) == "dynjectd" || value(of: "procName", in: text) == "dynjectd" else {
            return nil
        }
        var when = modified
        if let stamp = value(of: "timestamp", in: header) {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy-MM-dd HH:mm:ss.SS Z"
            when = format.date(from: stamp) ?? modified
        }
        var namespace = "", indicator = ""
        if let termination = text.range(of: "\"termination\"") {
            let rest = String(text[termination.upperBound...].prefix(600))
            namespace = value(of: "namespace", in: rest) ?? ""
            indicator = value(of: "indicator", in: rest) ?? ""
        }
        return DaemonCrashReport(when: when, namespace: namespace, indicator: indicator)
    }

    /// The string value of `"key" : "value"` at its first occurrence. Enough for the flat values
    /// read here; it does not understand nesting.
    static func value(of key: String, in text: String) -> String? {
        guard let keyRange = text.range(of: "\"\(key)\"") else { return nil }
        var rest = text[keyRange.upperBound...].drop { $0 == " " || $0 == ":" }
        guard rest.first == "\"" else { return nil }
        rest = rest.dropFirst()
        var out = ""
        var escaped = false
        for ch in rest {
            if escaped { out.append(ch); escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "\"" { return out }
            out.append(ch)
        }
        return nil
    }

    /// The newest dynjectd crash report in a directory, or nil when there is none or the directory
    /// can't be read (it is readable by administrators only).
    public static func newestReport(in directory: String = liveReportsDirectory) -> DaemonCrashReport? {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory) else { return nil }
        var newest: (path: String, modified: Date)?
        for name in names where name.hasPrefix("dynjectd") && name.hasSuffix(".ips") {
            let path = directory + "/" + name
            guard let modified = (try? manager.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { continue }
            if newest == nil || modified > newest!.modified { newest = (path, modified) }
        }
        guard let newest, let handle = FileHandle(forReadingAtPath: newest.path) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 64 * 1024)) ?? Data()
        return parseReport(String(decoding: data, as: UTF8.self), modified: newest.modified)
    }
}

/// The owner's word that the engine may run on one macOS build it was not tested on: a root-owned file holding
/// that build's name (the engine's docs/architecture.md, section 9). Workbench writes it only when asked, through
/// the same privileged step as a config save.
public enum BuildAllowance {
    public static let fileName = "allow-build"

    /// Beside the config, which is /opt/dynject/etc on a real install.
    public static func path(configPath: String) -> String {
        ((configPath as NSString).deletingLastPathComponent as NSString).appendingPathComponent(fileName)
    }

    /// A build name as macOS reports it: 1 to 31 ASCII letters and digits (the loader's own rule).
    public static func nameOK(_ name: String) -> Bool {
        (1...31).contains(name.utf8.count) && name.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
    }

    public static func content(build: String) -> Data? {
        nameOK(build) ? Data((build + "\n").utf8) : nil
    }
}
