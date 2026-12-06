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

/// `dw tweak update`: with nothing named, lists what the saved indexes offer above the installed versions. One
/// named tweak goes through the same download, check and review as `dw repo install`. Several, or --all, are one
/// batch: every package is downloaded and checked, then planned together, before anything is written, and the
/// writes are one privileged step (TweakBatchInstaller). It reads the saved indexes and never asks a repository
/// for a new one: that is `dw repo check`.
func tweakUpdate(_ identifiers: [String], _ a: TweakArguments) {
    guard a.value("--dylib") == nil, a.value("--version") == nil else {
        fail("update takes the highest listed version; for another one use dw repo install <id> --version <x.y.z>", 2)
    }
    let all = a.flags.contains("--all")
    guard !all || identifiers.isEmpty else { fail("name tweaks or pass --all, not both", 2) }
    do {
        let store = try TweakRepositorySubscriptions()
        let locations = a.root.map { TweakLocations.sandbox(root: $0) } ?? TweakLocations.live()
        let loaded = TweakManifestLoader.load(directories: locations.manifestSearchDirectories)
        let installed = TweakRepositorySubscriptions.installedVersions(manifests: loaded.manifests, locations: locations)
        var updates = store.updates(installed: installed)
        let statuses = store.updateStatuses(installed: installed)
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
            for status in statuses {
                if status.kind == .blocked {
                    print("  \(status.identifier) \(status.installedVersion): nothing that can be installed now")
                }
                for note in status.notes { print("    note: \(note)") }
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
        // Decide every source before the first download. A named tweak that can't be decided stops the run; with
        // --all it is left out and named, never picked for the user.
        var chosen: [(update: TweakRepositorySubscriptions.Update, source: URL)] = []
        var skipped: [String] = []
        for update in updates {
            let sources = [update.repositoryURL] + update.otherSources
            let title = "\(update.entry.identifier) \(update.entry.version)"
            if let from {
                if let source = sources.first(where: { $0.absoluteString == from }) {
                    chosen.append((update, source))
                } else if all {
                    skipped.append("\(title): not listed by \(from)")
                } else {
                    fail("\(title) is not listed by \(from); it is listed by \(sources.map(\.absoluteString).joined(separator: ", "))")
                }
            } else if sources.count == 1 {
                chosen.append((update, sources[0]))
            } else if all {
                skipped.append("\(title): listed by \(sources.count) repositories; update it by name with --from <one of: \(sources.map(\.absoluteString).joined(separator: ", "))>")
            } else {
                fail("\(title) is listed by \(sources.count) repositories; name one with --from:\n"
                     + sources.map { "  \($0.absoluteString)" }.joined(separator: "\n"))
            }
        }
        if all {
            for status in statuses where status.kind == .blocked {
                skipped.append("\(status.identifier) \(status.installedVersion): " + status.notes.joined(separator: "; "))
            }
        }
        if !skipped.isEmpty {
            print("skipped:")
            printLines(skipped)
        }
        for status in statuses where chosen.contains(where: { $0.update.entry.identifier == status.identifier }) {
            printLines(status.notes, prefix: "note: \(status.identifier): ")
        }
        guard !chosen.isEmpty else { print("nothing to update (\(age); dw repo check asks the repositories again)"); return }
        if chosen.count == 1 {
            let item = chosen[0]
            let choice = try store.select(identifier: item.update.entry.identifier, version: item.update.entry.version,
                                          from: item.source.absoluteString)
            print("updating \(item.update.entry.name) from \(item.update.installedVersion)")
            installSelection(choice, store: store, a)
            return
        }
        guard a.values["--for"] == nil, !a.flags.contains("--respring") else {
            fail("--for and --respring apply to one tweak; a batch keeps each tweak's apps as they are", 2)
        }
        updateBatch(chosen, store: store, a)
    } catch { fail(error.localizedDescription) }
}

/// Several updates as one batch: download and check all, plan all against one config, then one privileged step.
private func updateBatch(_ chosen: [(update: TweakRepositorySubscriptions.Update, source: URL)],
                         store: TweakRepositorySubscriptions, _ a: TweakArguments) {
    var opened: [TweakRepositoryPackage.Reviewed] = []
    // fail() exits: remove the unpacked packages first.
    func stop(_ message: String) -> Never {
        opened.forEach { $0.package.remove() }
        fail(message + "\nNothing was installed.")
    }
    do {   // a scope for the packages' lifetime
        for item in chosen {
            let entry = item.update.entry
            print("\(entry.identifier) \(item.update.installedVersion) -> \(entry.version) from \(item.source.absoluteString)")
            do {
                let choice = try store.select(identifier: entry.identifier, version: entry.version, from: item.source.absoluteString)
                print("  downloading \(choice.entry.url.absoluteString) (\(choice.entry.size) bytes)…")
                opened.append(try TweakRepositoryPackage.open(choice.entry, from: choice.repositoryURL))
                print("  download matches the catalog entry: sha256 \(choice.entry.sha256)")
            } catch { stop("\(entry.identifier): \(error.localizedDescription)") }
        }
        let ctx = TweakContext(a, what: "update \(chosen.count) tweaks")
        let components = BuiltInComponent.installedStatus(launchAgentsDirectory: ctx.launchAgentsDirectory)
        let members = zip(opened, chosen).map { reviewed, item in
            TweakBatchMember(source: reviewed.source,
                             options: TweakInstallOptions(allowDowngrade: false, force: a.flags.contains("--force"),
                                                          components: components, package: reviewed.package.info,
                                                          allowApplyCommand: a.flags.contains("--allow-apply-command"),
                                                          allowSignerChange: a.flags.contains("--allow-signer-change")),
                             origin: item.source.absoluteString, warnings: reviewed.warnings)
        }
        let plan: TweakBatchPlan
        do { plan = try TweakBatchInstaller.plan(members, targets: [], locations: ctx.locations) }
        catch { stop(error.localizedDescription) }
        print("")
        for item in plan.items {
            let m = item.plan.manifest
            print("\(m.name) (\(m.id)\(m.version.map { " v\($0)" } ?? ""))\(item.origin.map { " from \($0)" } ?? "")")
            printLines(item.plan.summary)
            printLines(item.plan.reach.lines, prefix: "  what it can reach: ")
            printLines(item.plan.warnings + item.warnings, prefix: "  warning: ")
            printLines(item.plan.notes, prefix: "  note: ")
            for r in item.plan.compatibility.refusals {
                print("  refused: \(r.message)")
                if let fix = r.fix { print("    fix: \(fix)") }
            }
        }
        if plan.isRefused {
            let overrides = Set(plan.items.flatMap { $0.plan.compatibility.refusals.map(\.override) }).sorted().joined(separator: " ")
            stop("The batch is refused as a whole. Update the others by name, or add \(overrides).")
        }
        if plan.changesNothing { print("Nothing to do: they are already installed like this."); opened.forEach { $0.package.remove() }; return }
        if a.dryRun { print("Dry run: nothing was changed."); opened.forEach { $0.package.remove() }; return }
        if plan.needsPrivilegedStep && !ctx.simulated, let notice = PromptedExecutor.notice() { print(notice) }

        let result: TweakBatchResult
        do { result = try TweakBatchInstaller.execute(plan, writer: ctx.writer, restarter: ctx.restarter) }
        catch { stop(error.localizedDescription) }
        opened.forEach { $0.package.remove() }
        print("")
        if let o = result.outcome {
            for (path, url) in o.backups.sorted(by: { $0.key < $1.key }) { print("backed up \(path) to \(url.path)") }
        }
        printLines(result.lines, prefix: "")
        if ctx.locations.isLive { republishAppleMenu(ctx.locations) }
        if result.failure != nil {
            fail("the update stopped partway: \(result.installed.count) of \(result.items.count) installed. Nothing was rolled back; the lines above say what is in place.")
        }
        print("NOT ACTIVE YET: apps load tweaks only at launch. dw respring relaunches the apps that use them (or Workbench → Respring…).")
    }
}

/// Downloads the chosen entry, checks it against the entry, and hands it to the usual review and install.
private func installSelection(_ choice: TweakRepositorySubscriptions.Selection, store: TweakRepositorySubscriptions,
                              _ a: TweakArguments) {
    do {
        let source = store.subscriptions.first {
            if case .signed = $0.trust(), $0.url == choice.repositoryURL { return true } else { return false }
        }
        let standing = source == nil ? "an unverified catalog claim"
            : source?.key == .builtIn ? "listed in an index its publisher signed" : "listed in an index signed by the key you added"
        print("\(choice.entry.identifier) \(choice.entry.version) from \(choice.repositoryURL.absoluteString) (\(standing))")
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
          "       dw repo add <https-index-url> [--prerelease] [--key <base64 | key-file>]\n" +
          "         --key pins the repository author's public key: its index is then refused unless that key\n" +
          "         signed it. the key says who holds it, not who they are; get it from the author directly.\n" +
          "       dw repo key <https-index-url> [--set <base64 | key-file> | --remove] [--yes]\n" +
          "         shows the key, or changes or removes it. a change needs --yes, and drops what was checked\n" +
          "         under the old key. removing it makes the repository an unverified one again.\n" +
          "       dw repo remove <https-index-url>\n" +
          "       dw repo prerelease <https-index-url> on|off\n" +
          "       dw repo list | check  (check fetches indexes; neither downloads packages)")
    exit(2)
}

/// `--key` takes the base64 text or a file holding the key (raw 32 bytes, or the base64 text).
private func repoKeyArgument(_ value: String) throws -> Data {
    let path = (value as NSString).expandingTildeInPath
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue {
        let size = (try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        guard size <= 128 else { fail("that file is too large to be a repository key") }
        return try TweakRepositorySubscriptions.Key.parse(file: Data(contentsOf: URL(fileURLWithPath: path)))
    }
    return try TweakRepositorySubscriptions.Key.parse(value)
}

private func repoKeyLine(_ key: TweakRepositorySubscriptions.KeySource) -> String {
    switch key {
    case .none: return "no key: an unverified repository"
    case .builtIn: return "key built into Workbench (first-party)"
    case let .added(fingerprint): return "key you added: sha256 \(fingerprint)"
    }
}

private func repoSubscriptionsCommand(_ args: [String]) {
    guard let verb = args.first else { repoUsage() }
    do {
        var store = try TweakRepositorySubscriptions()
        switch verb {
        case "add":
            var rest = Array(args.dropFirst(2)), key: Data?
            if let at = rest.firstIndex(of: "--key") {
                guard at + 1 < rest.count else { repoUsage() }
                key = try repoKeyArgument(rest[at + 1])
                rest.removeSubrange(at...(at + 1))
            }
            guard args.count >= 2, rest.isEmpty || rest == ["--prerelease"] else { repoUsage() }
            try store.add(args[1], includePrereleases: !rest.isEmpty, key: key)
            print("added \(args[1]); run dw repo check to fetch its index")
            if let key {
                print("  its index must be signed by the key you added (sha256 \(TweakRepositorySubscriptions.Key.fingerprint(key)))")
            }
        case "key":
            guard args.count >= 2 else { repoUsage() }
            let url = try TweakRepository.checkedURL(args[1]).absoluteString
            guard let subscription = store.subscriptions.first(where: { $0.url.absoluteString == url }) else {
                fail("repository not found")
            }
            var rest = Array(args.dropFirst(2))
            let confirmed = rest.contains("--yes")
            rest.removeAll { $0 == "--yes" }
            if rest.isEmpty {
                guard !confirmed else { repoUsage() }
                print("\(url)\n  \(repoKeyLine(subscription.key))")
                return
            }
            let new: Data?
            if rest == ["--remove"] { new = nil }
            else if rest.count == 2, rest[0] == "--set" { new = try repoKeyArgument(rest[1]) }
            else { repoUsage() }
            if subscription.key == .builtIn { fail("this repository's key is built into Workbench and cannot be changed") }
            let newLine = new.map { "the key with sha256 \(TweakRepositorySubscriptions.Key.fingerprint($0))" } ?? "no key (an unverified repository)"
            if let new, subscription.key == .added(fingerprint: TweakRepositorySubscriptions.Key.fingerprint(new)) {
                print("that is already this repository's key; nothing changed")
                return
            }
            guard confirmed else {
                print("\(url)\n  now: \(repoKeyLine(subscription.key))\n  would become: \(newLine)")
                print(new == nil
                      ? "  without a key its index is a set of unverified claims, from whoever answers at that address."
                      : "  the saved index would need checking again, against the new key.")
                print("nothing changed. add --yes to do it.")
                exit(2)
            }
            try store.setKey(new, for: url)
            print("\(url)\n  now: \(newLine)")
            if new != nil { print("  run dw repo check to check its index against this key") }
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
                if case .added = subscription.key { print("  \(repoKeyLine(subscription.key))") }
                switch subscription.trust() {
                case .unverified: break
                case let .signed(sequence, expires):
                    let signer = subscription.key == .builtIn ? "its publisher (key built into Workbench)" : "the key you added"
                    print("  index signed by \(signer): sequence \(sequence), good until \(ISO8601DateFormatter().string(from: expires))")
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
