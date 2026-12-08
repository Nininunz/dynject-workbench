import DynjectCore
import Foundation
import Observation

/// The Workbench UI's single owner for user-added repository subscriptions.
@MainActor @Observable
final class TweakRepositoriesModel {
    let file: URL
    private(set) var subscriptions: [TweakRepositorySubscriptions.Subscription] = []
    private(set) var isChecking = false
    private(set) var isStopping = false
    private(set) var checkedCount = 0
    private(set) var totalCount = 0
    var error: String?
    /// The key being typed for the selected repository; nil while the page's key editor is closed.
    var keyDraft: String?
    @ObservationIgnored private var store: TweakRepositorySubscriptions?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var checkGeneration: UUID?

    init(file: URL) {
        self.file = file
        reload()
    }

    func reload() {
        do {
            let loaded = try TweakRepositorySubscriptions(file: file)
            store = loaded
            subscriptions = loaded.subscriptions
            error = nil
        } catch {
            store = nil
            subscriptions = []
            self.error = error.localizedDescription
        }
    }

    private func edit(_ change: (inout TweakRepositorySubscriptions) throws -> Void) {
        guard !isChecking else { error = "Wait for the repository check to finish."; return }
        do {
            var current = try TweakRepositorySubscriptions(file: file)
            try change(&current)
            reload()
        } catch { self.error = error.localizedDescription }
    }

    /// `key` is the publisher's public key in base64, or empty for a repository without one.
    func add(_ url: String, includePrereleases: Bool, key: String = "") {
        edit {
            let text = key.trimmingCharacters(in: .whitespacesAndNewlines)
            try $0.add(url.trimmingCharacters(in: .whitespacesAndNewlines), includePrereleases: includePrereleases,
                       key: text.isEmpty ? nil : TweakRepositorySubscriptions.Key.parse(text))
        }
    }

    /// Sets, replaces (base64 text) or removes (nil) the key the user added. The view asks first.
    func setKey(_ key: String?, for url: URL) {
        edit { try $0.setKey(try key.map { try TweakRepositorySubscriptions.Key.parse($0) }, for: url.absoluteString) }
    }

    func remove(_ url: URL) { edit { try $0.remove(url.absoluteString) } }

    func setPrereleases(_ enabled: Bool, for url: URL) {
        edit { try $0.setPrereleases(enabled, for: url.absoluteString) }
    }

    func candidates(installed: [String: SemanticVersion]) -> [TweakRepositorySubscriptions.Candidate] {
        store?.updateCandidates(installed: installed) ?? []
    }

    func updates(installed: [String: SemanticVersion]) -> [TweakRepositorySubscriptions.Update] {
        store?.updates(installed: installed) ?? []
    }

    func updateStatuses(installed: [String: SemanticVersion]) -> [TweakRepositorySubscriptions.UpdateStatus] {
        store?.updateStatuses(installed: installed) ?? []
    }

    /// The last time any repository's index was fetched, for "checked …" beside a Check button.
    var lastChecked: Date? { subscriptions.compactMap(\.lastSuccess).max() }

    /// Only an explicit button press fetches indexes. Package bytes are never fetched here.
    func check() { check(fetcher: { url, limit in try TweakRepository.fetchIndexData(url, limit: limit) }) }

    /// Injectable fetcher keeps the UI's progress path testable without a network request.
    func check(fetcher: @escaping @Sendable (URL, Int) throws -> Data) {
        guard !isChecking, !subscriptions.isEmpty else { return }
        isChecking = true
        isStopping = false
        checkedCount = 0
        totalCount = subscriptions.count
        error = nil
        let file = self.file
        let generation = UUID()
        checkGeneration = generation
        checkTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result {
                var current = try TweakRepositorySubscriptions(file: file)
                var completed = 0
                try current.refresh(fetcher: fetcher, shouldContinue: { !Task.isCancelled }) { done, total in
                    completed = done
                    Task { @MainActor [weak self] in
                        guard let self, self.checkGeneration == generation else { return }
                        self.checkedCount = max(self.checkedCount, done)
                        self.totalCount = total
                    }
                }
                return completed
            }
            guard let self else { return }
            await MainActor.run {
                guard self.checkGeneration == generation else { return }
                self.reload()
                switch result {
                case let .success(completed): self.checkedCount = max(self.checkedCount, completed)
                case let .failure(failure): self.error = failure.localizedDescription
                }
                self.isChecking = false
                self.isStopping = false
                self.checkTask = nil
                self.checkGeneration = nil
            }
        }
    }

    func stopCheck() {
        guard isChecking else { return }
        isStopping = true
        checkTask?.cancel()
    }
}
