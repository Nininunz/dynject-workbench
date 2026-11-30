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
}

/// The app uses the same package verifier and one-shot root helper as `dw`.
@MainActor @Observable
final class EngineUpdateModel {
    let enabled: Bool
    private(set) var status = "Checking engine…"
    private(set) var isBusy = false
    var review: EngineUpdateReview?
    var message: String?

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
                let current = EngineRelease.inspectInstallation(publicKey: key)
                guard let version = SemanticVersion(WorkbenchInfo.version) else {
                    throw EngineRelease.Failure.refused("invalid Workbench version")
                }
                let plan = try EngineRelease.plan(package, installation: current,
                                                  currentBuild: EngineRelease.currentBuild(),
                                                  workbenchVersion: version)
                let review = EngineUpdateReview(directory: directory, plan: plan,
                    version: package.manifest.version, manifestSHA256: package.manifestSHA256,
                    currentFingerprint: EngineRelease.installationFingerprint(current),
                    currentHashes: current.hashes,
                    needsMigration: [.modified, .unmanaged].contains(current.state))
                await self?.finishReview(review)
            } catch {
                await self?.fail(error.localizedDescription)
            }
        }
    }

    func installReviewed(_ approved: EngineUpdateReview, onSuccess: @escaping @MainActor () -> Void) {
        guard enabled, !isBusy, review?.id == approved.id,
              let key = EngineRelease.pinnedPublicKey else { return }
        isBusy = true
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
        onSuccess()
    }

    private func fail(_ detail: String) {
        message = detail
        isBusy = false
    }
}
