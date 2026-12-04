import DynjectCore
import Foundation
import Observation

struct EngineUpdateReview: Identifiable, Sendable {
    let id = UUID()
    let directory: String
    let plan: String
    let version: SemanticVersion
    let manifestSHA256: String
    let currentFingerprint: String
    let currentHashes: [String: String]
    let needsMigration: Bool
    let downloaded: Bool
    /// Why the root helper cannot run this install, known before the administrator prompt.
    let helperProblem: String?
}

/// The app uses the same package verifier and one-shot root helper as `dw`.
@MainActor @Observable
final class EngineUpdateModel {
    let enabled: Bool
    private(set) var status = "Checking engine…"
    private(set) var isBusy = false
    private(set) var isInstalling = false
    var review: EngineUpdateReview? {
        didSet {
            if let old = oldValue, old.downloaded, old.directory != review?.directory {
                let parent = Self.downloadRoot.path + "/"
                if old.directory.hasPrefix(parent) { try? FileManager.default.removeItem(atPath: old.directory) }
            }
        }
    }
    var message: String?

    nonisolated private static var downloadRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("dynject-engine-downloads", isDirectory: true)
    }

    init(enabled: Bool) { self.enabled = enabled }

    func refresh() {
        guard enabled, let key = EngineRelease.pinnedPublicKey else {
            status = "Engine updates are unavailable in this preview."
            return
        }
        guard !isBusy else { return }
        Task.detached { [weak self] in
            let installation = EngineRelease.inspectInstallation(publicKey: key)
            await self?.setStatus(installation)
        }
    }

    func prepare(directory: String) {
        guard enabled, !isBusy, let key = EngineRelease.pinnedPublicKey else { return }
        isBusy = true
        message = nil
        review = nil
        Task.detached { [weak self] in
            do {
                let package = try EngineRelease.verifyLocalPackage(at: directory, publicKey: key)
                await self?.finishReview(try Self.makeReview(package, key: key, downloaded: false))
            } catch {
                await self?.fail(error.localizedDescription)
            }
        }
    }

    func downloadLatest(includePrerelease: Bool) {
        guard enabled, !isBusy, let key = EngineRelease.pinnedPublicKey else { return }
        isBusy = true
        message = nil
        review = nil
        Task.detached { [weak self] in
            var downloaded: String?
            do {
                let found = try EngineReleaseDiscovery.check(publicKey: key, includePrerelease: includePrerelease)
                guard let candidate = found.candidate else {
                    await self?.fail("No compatible signed engine release was found. GitHub discovery does not prove freshness.")
                    return
                }
                let current = EngineRelease.inspectInstallation(publicKey: key)
                if current.state == .managed, let installed = current.version, candidate.version <= installed {
                    await self?.fail("No newer signed engine release was found. GitHub discovery does not prove freshness.")
                    return
                }
                let package = try EngineReleaseDiscovery.download(found, publicKey: key, to: Self.downloadRoot)
                downloaded = package.directory
                let review = try Self.makeReview(package, key: key, downloaded: true)
                await self?.finishReview(review)
            } catch {
                if let downloaded { try? FileManager.default.removeItem(atPath: downloaded) }
                await self?.fail(error.localizedDescription)
            }
        }
    }

    nonisolated private static func makeReview(_ package: EngineRelease.Package, key: Data,
                                                downloaded: Bool) throws -> EngineUpdateReview {
        let current = EngineRelease.inspectInstallation(publicKey: key)
        guard let version = SemanticVersion(WorkbenchInfo.version) else {
            throw EngineRelease.Failure.refused("invalid Workbench version")
        }
        let plan = try EngineRelease.plan(package, installation: current,
                                          currentBuild: EngineRelease.currentBuild(), workbenchVersion: version)
        return EngineUpdateReview(directory: package.directory, plan: plan,
            version: package.manifest.version, manifestSHA256: package.manifestSHA256,
            currentFingerprint: EngineRelease.installationFingerprint(current),
            currentHashes: current.hashes,
            needsMigration: [.modified, .unmanaged].contains(current.state), downloaded: downloaded,
            helperProblem: EngineInstallAuthorization.helperState().problem)
    }

    func installReviewed(_ approved: EngineUpdateReview, onSuccess: @escaping @MainActor () -> Void) {
        guard enabled, !isBusy, review?.id == approved.id,
              let key = EngineRelease.pinnedPublicKey else { return }
        isBusy = true
        isInstalling = true
        message = nil
        Task.detached { [weak self] in
            do {
                // A review is valid for exactly these package and installed-state bytes.
                let package = try EngineRelease.verifyLocalPackage(at: approved.directory, publicKey: key)
                let current = EngineRelease.inspectInstallation(publicKey: key)
                guard package.manifestSHA256 == approved.manifestSHA256,
                      EngineRelease.installationFingerprint(current) == approved.currentFingerprint,
                      let workbench = SemanticVersion(WorkbenchInfo.version) else {
                    throw EngineRelease.Failure.refused("package or installed engine changed after review; review again")
                }
                _ = try EngineRelease.plan(package, installation: current,
                                           currentBuild: EngineRelease.currentBuild(),
                                           workbenchVersion: workbench)
                _ = try EngineInstallAuthorization.request(assets: approved.directory,
                    manifestSHA256: approved.manifestSHA256,
                    currentFingerprint: approved.currentFingerprint,
                    migrate: approved.needsMigration, version: approved.version)
                let after = EngineRelease.inspectInstallation(publicKey: key)
                guard after.state == .managed, after.version == approved.version,
                      EngineRelease.installedPaths.keys.allSatisfy({
                          after.hashes[$0] == package.manifest.files[$0]
                      }) else {
                    throw EngineRelease.Failure.refused("helper returned, but installed files do not match the reviewed release")
                }
                await self?.finishInstall(approved.version, onSuccess: onSuccess)
            } catch {
                await self?.fail(error.localizedDescription)
                await self?.refresh()
            }
        }
    }

    private func setStatus(_ installation: EngineRelease.Installation) {
        let detail = installation.version.map { String(describing: $0) } ?? installation.detail
        status = "\(installation.state.rawValue.capitalized): \(detail)"
    }

    private func finishReview(_ prepared: EngineUpdateReview) {
        review = prepared
        isBusy = false
    }

    private func finishInstall(_ version: SemanticVersion, onSuccess: @MainActor () -> Void) {
        status = "Managed: \(version)"
        message = "Engine \(version) installed and verified."
        review = nil
        isBusy = false
        isInstalling = false
        onSuccess()
    }

    private func fail(_ detail: String) {
        message = detail
        isBusy = false
        isInstalling = false
    }
}
