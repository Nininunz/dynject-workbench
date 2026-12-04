import Foundation

/// A selected repository claim becomes a normal package review only after its bytes and identity match.
public enum TweakRepositoryPackage {
    public struct Reviewed {
        public let package: OpenedTweakPackage
        public let source: TweakSource
        /// Catalog display text is unverified and may differ from the package's manifest.
        public let warnings: [String]
    }

    private static func refuse(_ message: String) -> TweakRepository.Failure {
        .refused("Tweak repository package: \(message)")
    }

    /// The caller owns `package.remove()` when the review closes or the install finishes.
    public static func open(_ entry: TweakRepository.Entry, from repositoryURL: URL,
                            stagingRoot: String = TweakPackage.defaultStagingRoot) throws -> Reviewed {
        try open(entry, from: repositoryURL, stagingRoot: stagingRoot, downloader: download)
    }

    /// Injectable transport exercises the identical verification and review path in tests and in the UI smoke
    /// test, which hands over a package it built locally instead of asking the network.
    public static func open(_ entry: TweakRepository.Entry, from repositoryURL: URL, stagingRoot: String,
                     downloader: (URL, Int, URL) throws -> Void) throws -> Reviewed {
        let packageURL = try TweakRepository.checkedURL(entry.url.absoluteString, package: true)
        let catalogURL = try TweakRepository.checkedURL(repositoryURL.absoluteString)
        guard entry.size > 0, entry.size <= TweakRepository.maxPackageBytes else { throw refuse("invalid claimed size") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("dynject-repo-package-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("package.dwtweak")
        try downloader(packageURL, entry.size, file)
        var st = stat()
        guard lstat(file.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size == Int64(entry.size) else { throw refuse("download size differs from catalog") }
        let data = try Data(contentsOf: file)
        guard data.count == entry.size, DylibDigest.sha256Hex(data) == entry.sha256 else {
            throw refuse("download SHA-256 differs from catalog")
        }
        var opened = try TweakPackage.open(file.path, stagingRoot: stagingRoot)
        do {
            let source = try TweakSource.locate(opened.folder)
            guard source.manifest.id == entry.identifier,
                  source.manifest.version == entry.version.description else {
                throw refuse("package identifier or version differs from catalog")
            }
            opened.info.fileName = "\(entry.identifier)-\(entry.version).dwtweak"
            opened.info.path = packageURL.absoluteString
            opened.info.whereFrom = [packageURL.absoluteString, catalogURL.absoluteString]
            opened.info.downloadedBy = "Dynject Workbench"
            var warnings: [String] = []
            if source.manifest.name != entry.name { warnings.append("catalog name differs from package manifest") }
            if (source.manifest.summary ?? "") != entry.summary { warnings.append("catalog summary differs from package manifest") }
            return Reviewed(package: opened, source: source, warnings: warnings)
        } catch {
            opened.remove()
            throw error
        }
    }

    private static func download(_ url: URL, limit: Int, to file: URL) throws {
        let result = try ProcessRunner.run("/usr/bin/curl", [
            "--fail", "--silent", "--show-error", "--proto", "=https",
            "--max-redirs", "0", "--connect-timeout", "15", "--max-time", "25",
            "--max-filesize", String(limit), "--user-agent", "dynject-workbench/\(WorkbenchInfo.version)",
            "--header", "Accept: application/octet-stream", "--write-out", "%{http_code}", "--output", file.path,
            url.absoluteString,
        ])
        guard result.status == 0, result.stdout == "200" else { throw refuse("HTTPS download failed, redirected, or exceeded claimed size") }
    }
}
