import DynjectCore
import SwiftUI

struct TweakRepositoriesView: View {
    var model: WorkbenchModel
    @State private var selectedURL: URL?
    @State private var newURL = ""
    @State private var newPrereleases = false
    @State private var search = ""
    @State private var newKey = ""
    @State private var confirmingKeyRemoval = false

    private var repositories: TweakRepositoriesModel { model.repositories }
    private var selected: TweakRepositorySubscriptions.Subscription? {
        repositories.subscriptions.first { $0.url == selectedURL }
    }
    private var installed: [String: SemanticVersion] {
        guard let locations = model.tweakInstallLocations else { return [:] }
        return TweakRepositorySubscriptions.installedVersions(manifests: model.tweaks, locations: locations)
    }
    private var shownPackages: [TweakRepository.Entry] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return (selected?.index?.packages ?? []).filter { entry in
            text.isEmpty || entry.name.localizedCaseInsensitiveContains(text)
                || entry.identifier.localizedCaseInsensitiveContains(text)
        }.sorted {
            $0.identifier == $1.identifier ? $0.version > $1.version : $0.identifier < $1.identifier
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Repositories").font(.title2.weight(.semibold))
                Spacer()
                if repositories.isChecking {
                    ProgressView().controlSize(.small)
                    Text(repositories.isStopping ? "Stopping after current index…" :
                         "Checking \(repositories.checkedCount)/\(repositories.totalCount)")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Stop") { repositories.stopCheck() }
                        .disabled(repositories.isStopping)
                        .accessibilityIdentifier("repo-stop-check")
                }
                Button("Check Indexes") { repositories.check() }
                    .disabled(repositories.isChecking || repositories.subscriptions.isEmpty)
                    .accessibilityIdentifier("repo-check")
            }
            Text("Repositories are catalogs of claims. Checking downloads indexes only; choosing a package opens the normal install review. A signed catalog proves which key published its index, not that a tweak is safe; a key you added proves only that its holder did.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("https://example.org/index.json", text: $newURL)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("repo-url")
                Toggle("Prereleases", isOn: $newPrereleases).fixedSize()
                Button("Add") { add() }
                    .disabled(newURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || repositories.isChecking)
                    .accessibilityIdentifier("repo-add")
            }
            HStack {
                TextField("Publisher's key, base64 (optional)", text: $newKey)
                    .textFieldStyle(.roundedBorder).font(.caption.monospaced())
                    .accessibilityIdentifier("repo-key")
                Text("With a key, the index is refused unless that key signed it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            if let error = repositories.error {
                Label(error, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red).font(.callout).textSelection(.enabled)
            }
            HStack(alignment: .top, spacing: 12) {
                repositoryList
                    .frame(width: 245)
                    .frame(maxHeight: .infinity)
                Divider()
                repositoryDetail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
            Text("Catalog names, versions, summaries and hashes are claims. A selected download must match its claimed bytes and manifest before review.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .axContainer("screen-repositories")
        .onAppear { repositories.reload(); selectAvailable() }
        .onChange(of: repositories.subscriptions.map(\.url)) { _, _ in selectAvailable() }
        .onChange(of: selectedURL) { _, _ in repositories.keyDraft = nil; confirmingKeyRemoval = false }
    }

    private var repositoryList: some View {
        GroupBox("Saved indexes") {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if repositories.subscriptions.isEmpty {
                        Text("Add an HTTPS index URL to browse packages.")
                            .font(.callout).foregroundStyle(.secondary).padding(8)
                    }
                    ForEach(repositories.subscriptions, id: \.url) { subscription in
                        Button { selectedURL = subscription.url } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(subscription.url == TweakRepositorySubscriptions.defaultCatalogURL
                                     ? "Dynject Workbench examples"
                                     : subscription.index?.name ?? subscription.url.host ?? subscription.url.absoluteString)
                                    .fontWeight(selectedURL == subscription.url ? .semibold : .regular)
                                    .lineLimit(2)
                                Text(subscription.url.absoluteString).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(2)
                                if subscription.lastError != nil {
                                    Label("Check failed; cached index kept", systemImage: "exclamationmark.triangle.fill")
                                        .font(.caption).foregroundStyle(.orange)
                                } else if subscription.lastSuccess == nil {
                                    Text("Not checked yet").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(selectedURL == subscription.url ? Color.accentColor.opacity(0.15) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("repo-select-\(subscription.url.host ?? "unknown")")
                    }
                }
            }
        }
    }

    @ViewBuilder private var repositoryDetail: some View {
        if let subscription = selected {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(subscription.index?.name ?? "Repository not checked")
                            .font(.headline)
                        Text("\(Self.trustTitle(subscription.trust(), key: subscription.key)): \(subscription.url.absoluteString)")
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            .accessibilityIdentifier("repo-trust")
                        if subscription.url == TweakRepositorySubscriptions.defaultCatalogURL {
                            Text("Included by default; you can remove it.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Remove") { repositories.remove(subscription.url) }
                        .disabled(repositories.isChecking)
                        .accessibilityIdentifier("repo-remove")
                }
                if let date = subscription.lastSuccess {
                    Text("Last successful fetch: \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("No saved index yet. Check indexes to fetch it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let error = subscription.lastError {
                    Label("Latest check failed: \(error)", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                }
                keySection(subscription)
                Toggle("Include prereleases in update checks", isOn: Binding(
                    get: { selected?.includePrereleases ?? false },
                    set: { repositories.setPrereleases($0, for: subscription.url) }
                ))
                .disabled(repositories.isChecking)
                .accessibilityIdentifier("repo-prereleases")
                if let index = subscription.index {
                    let installedVersions = installed
                    HStack {
                        let count = repositories.candidates(installed: installedVersions).filter { $0.repositoryURL == subscription.url }.count
                        Text("\(index.packages.count) packages · \(count) update\(count == 1 ? "" : "s") for installed tweaks")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        TextField("Filter packages", text: $search)
                            .textFieldStyle(.roundedBorder).frame(width: 190)
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if shownPackages.isEmpty {
                                Text("No packages match.").foregroundStyle(.secondary).padding(8)
                            }
                            ForEach(Array(shownPackages.enumerated()), id: \.offset) { _, entry in
                                packageRow(entry, subscription: subscription, installed: installedVersions)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        } else {
            ContentUnavailableView("No repository selected", systemImage: "shippingbox", description: Text("Add or select an index to browse its packages."))
        }
    }

    private func packageRow(_ entry: TweakRepository.Entry,
                            subscription: TweakRepositorySubscriptions.Subscription,
                            installed: [String: SemanticVersion]) -> some View {
        let current = installed[entry.identifier]
        let update = current.map { entry.version > $0 && (subscription.includePrereleases || !entry.version.isPrerelease) } ?? false
        let signed: Bool = { if case .signed = subscription.trust() { return true } else { return false } }()
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(entry.name).fontWeight(.medium)
                    Text("v\(entry.version.description)").font(.caption).foregroundStyle(.secondary)
                    if update {
                        Text(!signed ? "Unverified update candidate"
                             : subscription.key == .builtIn ? "Update in a signed catalog" : "Update in a catalog signed by the key you added")
                            .font(.caption).foregroundStyle(signed ? Color.secondary : Color.orange)
                    }
                }
                Text(entry.identifier).font(.caption).foregroundStyle(.secondary)
                if !entry.summary.isEmpty { Text(entry.summary).font(.callout) }
                Text("\(entry.url.host ?? "unknown host") · \(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))" +
                     (current.map { " · installed v\($0)" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(update ? "Update…" : current == nil ? "Install…" : "Review…") {
                Task { await model.beginRepositoryInstall(repositoryURL: subscription.url,
                                                          identifier: entry.identifier, version: entry.version) }
            }
            .disabled(model.installBlocker != nil || model.isDownloadingRepositoryPackage || repositories.isChecking)
            .help(model.installBlocker ?? "Download, verify, and open the standard package install review")
            .accessibilityIdentifier("repo-review-\(entry.identifier)")
        }
        .padding(8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
    }

    /// The key a repository's index is checked against, and the explicit ways to change it. A key built into
    /// Workbench has no controls; a key the user added is changed or removed only after a second press.
    @ViewBuilder private func keySection(_ subscription: TweakRepositorySubscriptions.Subscription) -> some View {
        if subscription.key != .builtIn {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Group {
                        if case let .added(fingerprint) = subscription.key {
                            Text("Key you added: sha256 \(fingerprint)")
                        } else {
                            Text("No key: anyone who answers at this address can change this catalog.")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("repo-key-line")
                    Spacer()
                    Button(subscription.key == .none ? "Add Key…" : "Change Key…") { repositories.keyDraft = ""; confirmingKeyRemoval = false }
                        .accessibilityIdentifier("repo-key-edit")
                    if subscription.key != .none {
                        Button("Remove Key…") { confirmingKeyRemoval = true; repositories.keyDraft = nil }
                            .accessibilityIdentifier("repo-key-remove")
                    }
                }
                .disabled(repositories.isChecking)
                if let draft = repositories.keyDraft {
                    HStack {
                        TextField("Publisher's key, base64", text: Binding(get: { draft }, set: { repositories.keyDraft = $0 }))
                            .textFieldStyle(.roundedBorder).font(.caption.monospaced())
                            .accessibilityIdentifier("repo-key-draft")
                        Button(subscription.key == .none ? "Pin This Key" : "Replace Key") {
                            repositories.setKey(draft, for: subscription.url)
                            if repositories.error == nil { repositories.keyDraft = nil }
                        }
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || repositories.isChecking)
                        .accessibilityIdentifier("repo-key-save")
                        Button("Cancel") { repositories.keyDraft = nil }
                    }
                    Text(subscription.key == .none
                         ? "Get the key from the repository's author, not from the repository. The saved index stays unusable until a check finds it signed by this key."
                         : "Replacing the key drops what was checked under the old one. Only do this if the author told you the key changed.")
                        .font(.caption).foregroundStyle(.orange)
                }
                if confirmingKeyRemoval {
                    HStack {
                        Text("Without its key this becomes an unverified catalog: its index is taken from whoever answers at the address.")
                            .font(.caption).foregroundStyle(.orange)
                        Spacer()
                        Button("Remove Key", role: .destructive) {
                            repositories.setKey(nil, for: subscription.url)
                            confirmingKeyRemoval = false
                        }
                        .disabled(repositories.isChecking)
                        .accessibilityIdentifier("repo-key-remove-confirm")
                        Button("Cancel") { confirmingKeyRemoval = false }
                    }
                }
            }
        }
    }

    /// What the saved index's standing is, for the line above the package list. A key the user added is never
    /// described the way the built-in one is: it says who holds a key, not who they are.
    static func trustTitle(_ trust: TweakRepositorySubscriptions.Trust,
                           key: TweakRepositorySubscriptions.KeySource = .builtIn) -> String {
        switch trust {
        case .unverified: return "Unverified catalog"
        case let .signed(_, expires):
            let until = expires.formatted(date: .abbreviated, time: .omitted)
            if case .added = key { return "Signed by the key you added (not a first-party catalog; good until \(until))" }
            return "Signed catalog (index signed by its publisher, good until \(until))"
        case .expired: return "Signature expired, check again"
        case .unsigned: return "Not checked against its signature yet, check again"
        }
    }

    private func add() {
        repositories.add(newURL, includePrereleases: newPrereleases, key: newKey)
        if repositories.error == nil {
            selectedURL = repositories.subscriptions.last?.url
            newURL = ""
            newKey = ""
        }
    }

    private func selectAvailable() {
        if !repositories.subscriptions.contains(where: { $0.url == selectedURL }) {
            selectedURL = repositories.subscriptions.first?.url
        }
    }
}
