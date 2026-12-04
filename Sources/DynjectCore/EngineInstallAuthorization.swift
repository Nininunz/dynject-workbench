import Darwin
import Foundation

/// One administrator action for an already reviewed engine package.
/// Engine installs never use the five-minute tweak authorization session.
public enum EngineInstallAuthorization {
    public static let helperPath = "/Library/PrivilegedHelperTools/com.dynject.engine-install"
    /// Written by the bootstrap beside the helper, which itself is unreadable without root. It only lets
    /// Workbench say early that the helper is old; the helper trusts nothing in it.
    public static let recordPath = helperPath + ".info"

    public enum HelperState: Equatable, Sendable {
        case missing
        /// nil: a helper from before the record existed.
        case outdated(installed: Int?)
        case current(Int)

        /// nil when an install can be asked for.
        public var problem: String? {
            let fix = "Replace it with the reviewed bootstrap (docs/engine-installer-host.md); no engine file changes until then."
            switch self {
            case .missing: return "The root engine installer helper is not installed on this Mac. Install it with the reviewed bootstrap (docs/engine-installer-host.md)."
            case .outdated(nil):
                return "The root engine installer helper on this Mac predates this Workbench (it has no version record; version \(EngineInstallRunner.installerVersion) is needed). " + fix
            case let .outdated(installed?):
                return "The root engine installer helper on this Mac is version \(installed); this Workbench needs version \(EngineInstallRunner.installerVersion). " + fix
            case .current: return nil
            }
        }
    }

    /// The record's installer number: exactly one `installer=N` line.
    public static func installerVersion(inRecord text: String) -> Int? {
        let lines = text.split(separator: "\n").filter { $0.hasPrefix("installer=") }
        guard lines.count == 1 else { return nil }
        let digits = lines[0].dropFirst("installer=".count)
        guard (1...6).contains(digits.count), digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(digits)
    }

    private static func protected(_ path: String, kind: mode_t) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == kind && info.st_uid == 0 && (info.st_mode & 0o022) == 0
    }

    public static func helperState(helper: String = helperPath, record: String = recordPath,
                                   needed: Int = EngineInstallRunner.installerVersion) -> HelperState {
        guard protected(helper, kind: S_IFREG) else { return .missing }
        guard protected(record, kind: S_IFREG), let data = FileManager.default.contents(atPath: record),
              data.count <= 512, let installed = installerVersion(inRecord: String(decoding: data, as: UTF8.self)) else {
            return .outdated(installed: nil)
        }
        return installed >= needed ? .current(installed) : .outdated(installed: installed)
    }

    public static func command(assets: String, manifestSHA256: String,
                               currentFingerprint: String, migrate: Bool) throws -> String {
        guard assets.hasPrefix("/"), assets.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }),
              manifestSHA256.count == 64,
              manifestSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              currentFingerprint.count == 64,
              currentFingerprint.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw EngineRelease.Failure.refused("invalid engine install request")
        }
        var parts = [helperPath, assets, "--expect-manifest", manifestSHA256,
                     "--expect-current", currentFingerprint]
        if migrate { parts.append("--migrate") }
        return parts.map(shellQuote).joined(separator: " ")
    }

    public static func request(assets: String, manifestSHA256: String,
                               currentFingerprint: String, migrate: Bool,
                               version: SemanticVersion) throws -> String {
        for path in ["/Library", "/Library/PrivilegedHelperTools", helperPath] {
            var info = stat()
            guard lstat(path, &info) == 0,
                  (info.st_mode & S_IFMT) == (path == helperPath ? S_IFREG : S_IFDIR),
                  info.st_uid == 0, (info.st_mode & 0o022) == 0 else {
                throw EngineRelease.Failure.refused("the reviewed root engine helper is not installed")
            }
        }
        if let problem = helperState().problem { throw EngineRelease.Failure.refused(problem) }
        let reviewedCommand = try command(assets: assets, manifestSHA256: manifestSHA256,
                                           currentFingerprint: currentFingerprint, migrate: migrate)
        let prompt = "Install reviewed Dynject engine \(version)? This one administrator action replaces engine files, restarts the daemon, and keeps a rollback backup."
        let out = try ProcessRunner.run("/usr/bin/osascript", [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges without altering line endings",
            "-e", "end run",
            reviewedCommand, prompt,
        ])
        if out.status == 0 { return out.stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
        if out.stderr.contains("(-128)") { throw WriteError.cancelled }
        throw WriteError.helperFailed(HelperOutput.errorMessage(out.stderr))
    }
}
