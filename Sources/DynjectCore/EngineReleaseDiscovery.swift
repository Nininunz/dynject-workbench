import Foundation

/// GitHub only supplies candidate bytes. The pinned-key signature supplies release authority.
public enum EngineReleaseDiscovery {
    public struct Result: Sendable {
        public var candidate: EngineRelease.Manifest?
        public var checkedAt: Date
        public var rejectedReleases: Int
    }

    private static let releasesURL = URL(string: "https://api.github.com/repos/Nininunz/dynject/releases?per_page=30")!

    private static func fetch(_ url: URL, limit: Int) throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("dynject-workbench/\(WorkbenchInfo.version)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral)
        let semaphore = DispatchSemaphore(value: 0)
        var responseData: Data?
        var response: URLResponse?
        var failure: Error?
        session.dataTask(with: request) { data, result, error in
            responseData = data
            response = result
            failure = error
            semaphore.signal()
        }.resume()
        guard semaphore.wait(timeout: .now() + 25) == .success else {
            session.invalidateAndCancel()
            throw EngineRelease.Failure.refused("GitHub request timed out")
        }
        session.finishTasksAndInvalidate()
        if let failure { throw failure }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let data = responseData, data.count <= limit else {
            throw EngineRelease.Failure.refused("GitHub returned an error or oversized response")
        }
        return data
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
                  urls[manifest.archiveName] != nil else {
                rejected += 1
                continue
            }
            guard manifest.macOSBuild == build, manifest.minimumWorkbenchVersion <= workbench else { continue }
            if newest == nil || manifest.version > newest!.version { newest = manifest }
        }
        return Result(candidate: newest, checkedAt: Date(), rejectedReleases: rejected)
    }
}
