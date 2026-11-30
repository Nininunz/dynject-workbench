import Foundation

/// GitHub only supplies candidate bytes. The pinned-key signature supplies release authority.
public enum EngineReleaseDiscovery {
    public struct Result: Sendable {
        public var candidate: EngineRelease.Manifest?
        public var checkedAt: Date
        public var rejectedReleases: Int
        var assets: SignedAssets?
    }

    struct SignedAssets: Sendable {
        var manifest: Data
        var signature: Data
        var archiveURL: URL
    }

    private static let releasesURL = URL(string: "https://api.github.com/repos/Nininunz/dynject/releases?per_page=30")!

    private static func fetch(_ url: URL, limit: Int) throws -> Data {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("dynject-fetch-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let output = folder.appendingPathComponent("response")
        let result = try ProcessRunner.run("/usr/bin/curl", [
            "--fail", "--silent", "--show-error", "--location", "--proto", "=https",
            "--proto-redir", "=https", "--max-redirs", "5", "--connect-timeout", "15",
            "--max-time", limit > 2 * 1024 * 1024 ? "120" : "25",
            "--max-filesize", String(limit), "--user-agent", "dynject-workbench/\(WorkbenchInfo.version)",
            "--header", "Accept: application/vnd.github+json", "--output", output.path,
            url.absoluteString,
        ])
        guard result.status == 0,
              let size = (try? fm.attributesOfItem(atPath: output.path)[.size]) as? NSNumber,
              size.intValue <= limit else {
            throw EngineRelease.Failure.refused("GitHub download failed or exceeded its size limit")
        }
        return try Data(contentsOf: output)
    }

    private static func assetURL(_ raw: Any?) -> URL? {
        guard let text = raw as? String, let url = URL(string: text),
              url.scheme == "https", url.host == "github.com",
              url.path.hasPrefix("/Nininunz/dynject/releases/download/") else { return nil }
        return url
    }

    public static func check(publicKey: Data, includePrerelease: Bool = false,
                             macOSBuild: String? = nil, workbenchVersion: SemanticVersion? = nil) throws -> Result {
        try check(publicKey: publicKey, includePrerelease: includePrerelease,
                  macOSBuild: macOSBuild, workbenchVersion: workbenchVersion, fetcher: fetch)
    }

    /// Injectable transport keeps release selection testable without publishing a test release.
    static func check(publicKey: Data, includePrerelease: Bool, macOSBuild: String?,
                      workbenchVersion: SemanticVersion?, fetcher: (URL, Int) throws -> Data) throws -> Result {
        guard publicKey.count == 32 else { throw EngineRelease.Failure.refused("no valid pinned engine release key") }
        let build = try macOSBuild ?? EngineRelease.currentBuild()
        guard let workbench = workbenchVersion ?? SemanticVersion(WorkbenchInfo.version) else {
            throw EngineRelease.Failure.refused("invalid Workbench version")
        }
        let data = try fetcher(releasesURL, 2 * 1024 * 1024)
        guard let releases = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw EngineRelease.Failure.refused("invalid GitHub releases response")
        }
        var newest: EngineRelease.Manifest?
        var selected: SignedAssets?
        var rejected = 0
        for release in releases {
            guard release["draft"] as? Bool == false,
                  let prerelease = release["prerelease"] as? Bool,
                  includePrerelease || !prerelease,
                  let tag = release["tag_name"] as? String, tag.hasPrefix("v"),
                  let listedVersion = SemanticVersion(String(tag.dropFirst())),
                  let assets = release["assets"] as? [[String: Any]] else { continue }
            var urls: [String: URL] = [:]
            var duplicate = false
            for asset in assets {
                guard let name = asset["name"] as? String, let url = assetURL(asset["browser_download_url"]) else { duplicate = true; break }
                if urls.updateValue(url, forKey: name) != nil { duplicate = true }
            }
            guard !duplicate, let manifestURL = urls["dynject-engine.json"],
                  let signatureURL = urls["dynject-engine.json.sig"] else {
                rejected += 1
                continue
            }
            // An invalid release is skipped, not treated as an update. A valid signed manifest must match its tag.
            guard let manifestData = try? fetcher(manifestURL, EngineRelease.maxManifest),
                  let signature = try? fetcher(signatureURL, 64),
                  let manifest = try? EngineRelease.verifyManifest(manifestData, signature: signature, publicKey: publicKey),
                  manifest.version == listedVersion, urls.count == 3,
                  let archiveURL = urls[manifest.archiveName] else {
                rejected += 1
                continue
            }
            guard manifest.macOSBuild == build, manifest.minimumWorkbenchVersion <= workbench else { continue }
            if newest == nil || manifest.version > newest!.version {
                newest = manifest
                selected = SignedAssets(manifest: manifestData, signature: signature,
                                        archiveURL: archiveURL)
            }
        }
        return Result(candidate: newest, checkedAt: Date(), rejectedReleases: rejected, assets: selected)
    }

    /// Saves only the signed three-asset package in a private folder. Nothing is installed.
    public static func download(_ result: Result, publicKey: Data, to parent: URL) throws -> EngineRelease.Package {
        try download(result, publicKey: publicKey, to: parent, fetcher: fetch)
    }

    static func download(_ result: Result, publicKey: Data, to parent: URL,
                         fetcher: (URL, Int) throws -> Data) throws -> EngineRelease.Package {
        guard let candidate = result.candidate, let assets = result.assets else {
            throw EngineRelease.Failure.refused("no signed release candidate to download")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: parent, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let folder = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        do {
            let archive = try fetcher(assets.archiveURL, EngineRelease.maxArchive)
            let files = ["dynject-engine.json": assets.manifest,
                         "dynject-engine.json.sig": assets.signature,
                         candidate.archiveName: archive]
            for (name, bytes) in files {
                let path = folder.appendingPathComponent(name)
                try bytes.write(to: path, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
            }
            let package = try EngineRelease.verifyLocalPackage(at: folder.path, publicKey: publicKey)
            guard package.manifest == candidate else {
                throw EngineRelease.Failure.refused("signed release changed after discovery")
            }
            return package
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }
}
