import DynjectCore
import Foundation

func repoCommand(_ args: [String]) {
    if args.first == "install" { repoInstall(Array(args.dropFirst())); return }
    if args.first != "inspect" { repoSubscriptionsCommand(args); return }
    guard args.count == 2 else { repoUsage() }
    let source = args[1]
    do {
        let index: TweakRepository.Index
        if source.hasPrefix("https://") {
            guard let url = URL(string: source) else { fail("invalid repository URL", 2) }
            index = try TweakRepository.inspect(url)
        } else {
            guard !source.contains("://"),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: source),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber,
                  size.intValue <= TweakRepository.maxIndexBytes else {
                fail("expected a regular local JSON file of at most 1 MiB", 2)
            }
            index = try TweakRepository.parse(Data(contentsOf: URL(fileURLWithPath: source)))
        }
        print("repository (unverified): \(index.name)")
        print("source: \(source)")
        print("packages: \(index.packages.count)")
        for entry in index.packages.sorted(by: {
            $0.identifier == $1.identifier ? $0.version > $1.version : $0.identifier < $1.identifier
        }) {
            print("\(entry.identifier) \(entry.version): \(entry.name) — \(entry.summary)")
            print("  \(entry.size) bytes; sha256 \(entry.sha256)")
            print("  \(entry.url.absoluteString)")
        }
        print("read-only preview; catalog claims are unverified and no package was downloaded")
    } catch {
        fail(error.localizedDescription)
    }
}

/// `dw repo install`: picks one entry from the saved indexes, downloads it, checks its size, SHA-256, identifier and
/// version against the entry, then hands it to the same review and install as `dw tweak install <file>.dwtweak`.
private func repoInstall(_ args: [String]) {
    let a = TweakArguments(args)
    guard a.positional.count == 1, a.value("--dylib") == nil else { repoUsage() }
    let identifier = a.positional[0]
    var version: SemanticVersion?
    if let text = a.value("--version") {
        guard let parsed = SemanticVersion(text) else { fail("--version needs a version like 1.2.0", 2) }
        version = parsed
    }
    do {
        let store = try TweakRepositorySubscriptions()
        installSelection(try store.select(identifier: identifier, version: version, from: a.value("--from")), store: store, a)
    } catch { fail(error.localizedDescription) }
}

/// `dw tweak update`: with nothing named, lists what the saved indexes offer above the installed versions. With
/// identifiers or --all, each goes through the same download, check and review as `dw repo install`. It reads the
/// saved indexes and never asks a repository for a new one: that is `dw repo check`.
func tweakUpdate(_ identifiers: [String], _ a: TweakArguments) {
    guard a.value("--dylib") == nil, a.value("--version") == nil else {
        fail("update takes the highest listed version; for another one use dw repo install <id> --version <x.y.z>", 2)
    }
    let all = a.flags.contains("--all")
    guard !all || identifiers.isEmpty else { fail("name tweaks or pass --all, not both", 2) }
    do {
        let store = try TweakRepositorySubscriptions()
        let locations = TweakLocations.live()
        let loaded = TweakManifestLoader.load(directories: locations.manifestSearchDirectories)
        let installed = TweakRepositorySubscriptions.installedVersions(manifests: loaded.manifests, locations: locations)
        var updates = store.updates(installed: installed)
        let from = a.value("--from")
        if let from {
            guard store.subscriptions.contains(where: { $0.url.absoluteString == from }) else {
                fail("\(from) is not a saved repository (dw repo list)", 2)
            }
        }
        let checked = store.subscriptions.compactMap(\.lastSuccess).max()
        let age = checked.map { "indexes last fetched \(ISO8601DateFormatter().string(from: $0))" } ?? "no index has been fetched yet"

        if identifiers.isEmpty && !all {
            print(updates.isEmpty ? "no updates in the saved indexes (\(age); dw repo check asks the repositories again)"
                                  : "\(updates.count) update\(updates.count == 1 ? "" : "s") in the saved indexes (\(age)):")
            for update in updates {
                let sources = [update.repositoryURL] + update.otherSources
                print("  \(update.entry.identifier) \(update.installedVersion) -> \(update.entry.version)  \(update.entry.name)")
                print("    from \(sources.map(\.absoluteString).joined(separator: ", "))")
            }
            if !updates.isEmpty { print("dw tweak update <id>... or --all reviews and installs them; nothing was downloaded") }
            return
        }

        if !all {
            for identifier in identifiers where !updates.contains(where: { $0.entry.identifier == identifier }) {
                guard let version = installed[identifier] else { fail("\(identifier) is not an installed tweak (dw tweak list)") }
                fail("\(identifier) \(version): the saved indexes list nothing newer (\(age); dw repo check asks again)")
            }
            updates = identifiers.reduce(into: []) { list, identifier in
                if !list.contains(where: { $0.entry.identifier == identifier }),
                   let update = updates.first(where: { $0.entry.identifier == identifier }) { list.append(update) }
            }
        }
        guard !updates.isEmpty else { print("nothing to update (\(age); dw repo check asks the repositories again)"); return }
        // Decide every source before the first download, so a tie stops the run before anything is installed.
        let chosen: [(update: TweakRepositorySubscriptions.Update, source: URL)] = updates.map { update in
            let sources = [update.repositoryURL] + update.otherSources
            if let from {
                guard let source = sources.first(where: { $0.absoluteString == from }) else {
                    fail("\(update.entry.identifier) \(update.entry.version) is not listed by \(from); it is listed by \(sources.map(\.absoluteString).joined(separator: ", "))")
                }
                return (update, source)
            }
            guard sources.count == 1 else {
                fail("\(update.entry.identifier) \(update.entry.version) is listed by \(sources.count) repositories; name one with --from:\n"
                     + sources.map { "  \($0.absoluteString)" }.joined(separator: "\n"))
            }
            return (update, sources[0])
        }
        for (i, item) in chosen.enumerated() {
            if i > 0 { print("") }
            let choice = try store.select(identifier: item.update.entry.identifier, version: item.update.entry.version,
                                          from: item.source.absoluteString)
            print("updating \(item.update.entry.name) from \(item.update.installedVersion)")
            installSelection(choice, store: store, a)
        }
    } catch { fail(error.localizedDescription) }
}

/// Downloads the chosen entry, checks it against the entry, and hands it to the usual review and install.
private func installSelection(_ choice: TweakRepositorySubscriptions.Selection, store: TweakRepositorySubscriptions,
                              _ a: TweakArguments) {
    do {
        let signed = store.subscriptions.contains {
            if case .signed = $0.trust(), $0.url == choice.repositoryURL { return true } else { return false }
        }
        print("\(choice.entry.identifier) \(choice.entry.version) from \(choice.repositoryURL.absoluteString) (\(signed ? "listed in an index its publisher signed" : "an unverified catalog claim"))")
        print("downloading \(choice.entry.url.absoluteString) (\(choice.entry.size) bytes)…")
        let reviewed = try TweakRepositoryPackage.open(choice.entry, from: choice.repositoryURL)
        print("download matches the catalog entry: sha256 \(choice.entry.sha256)")
        tweakInstall(choice.entry.url.absoluteString, a, repository: reviewed)
    } catch { fail(error.localizedDescription) }
}

private func repoUsage() -> Never {
    print("usage: dw repo inspect <https-index-url | local-json-file>\n" +
          "       dw repo install <identifier> [--version <x.y.z>] [--from <https-index-url>] [dw tweak install options]\n" +
          "         downloads one package from a saved index (the highest listed version, or the one named),\n" +
          "         checks it against its entry, then reviews and installs it like a .dwtweak file. an older\n" +
          "         version than the installed one also needs --allow-downgrade. run dw repo check first.\n" +
          "       dw repo add <https-index-url> [--prerelease]\n" +
          "       dw repo remove <https-index-url>\n" +
          "       dw repo prerelease <https-index-url> on|off\n" +
          "       dw repo list | check  (check fetches indexes; neither downloads packages)")
    exit(2)
}

private func repoSubscriptionsCommand(_ args: [String]) {
    guard let verb = args.first else { repoUsage() }
    do {
        var store = try TweakRepositorySubscriptions()
        switch verb {
        case "add":
            guard args.count == 2 || (args.count == 3 && args[2] == "--prerelease") else { repoUsage() }
            try store.add(args[1], includePrereleases: args.count == 3)
            print("added \(args[1]); run dw repo check to fetch its index")
        case "remove":
            guard args.count == 2 else { repoUsage() }
            try store.remove(args[1])
            print("removed \(args[1])")
        case "prerelease":
            guard args.count == 3, args[2] == "on" || args[2] == "off" else { repoUsage() }
            try store.setPrereleases(args[2] == "on", for: args[1])
            print("prereleases \(args[2]) for \(args[1])")
        case "list", "check":
            guard args.count == 1 else { repoUsage() }
            if verb == "check" { try store.refresh() }
            for subscription in store.subscriptions {
                print("\(subscription.url.absoluteString) [prereleases \(subscription.includePrereleases ? "on" : "off")]")
                if let date = subscription.lastSuccess {
                    print("  last successful fetch: \(ISO8601DateFormatter().string(from: date)); \(subscription.index?.packages.count ?? 0) \(subscription.requiresSignature ? "package claims" : "unverified package claims")")
                } else { print("  never fetched") }
                switch subscription.trust() {
                case .unverified: break
                case let .signed(sequence, expires):
                    print("  index signed by its publisher: sequence \(sequence), good until \(ISO8601DateFormatter().string(from: expires))")
                case let .expired(date):
                    print("  index signature expired \(ISO8601DateFormatter().string(from: date)); run dw repo check")
                case .unsigned:
                    print("  saved index was never checked against the repository's signature; run dw repo check")
                }
                if let error = subscription.lastError { print("  last error: \(error)") }
            }
            if verb == "check" {
                let locations = TweakLocations.live()
                let loaded = TweakManifestLoader.load(directories: locations.manifestSearchDirectories)
                let installed = TweakRepositorySubscriptions.installedVersions(manifests: loaded.manifests, locations: locations)
                let candidates = store.updateCandidates(installed: installed)
                print("candidate updates (packages not downloaded; dw tweak update reviews and installs them): \(candidates.count)")
                for candidate in candidates {
                    print("  \(candidate.entry.identifier) \(candidate.installedVersion) -> \(candidate.entry.version) from \(candidate.repositoryURL.absoluteString)")
                }
            }
        default: repoUsage()
        }
    } catch { fail(error.localizedDescription) }
}
