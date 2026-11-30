import Darwin
import Foundation

/// One administrator action for an already reviewed engine package.
/// Engine installs never use the five-minute tweak authorization session.
public enum EngineInstallAuthorization {
    public static let helperPath = "/Library/PrivilegedHelperTools/com.dynject.engine-install"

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
