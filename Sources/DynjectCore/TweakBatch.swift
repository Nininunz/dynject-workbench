import Foundation

// Update All (docs/tweak-repositories.md, "updating several at once"): several packages planned against one
// config, written in one privileged step, and reported per package and per phase.

extension TweakRepositorySubscriptions {
    /// Where one installed tweak stands against the saved indexes.
    public struct UpdateStatus {
        public enum Kind: Equatable, Sendable {
            /// One repository lists the highest usable version.
            case available
            /// Several repositories list it: still an offer, but the source is the user's to choose.
            case needsSourceChoice
            /// Something newer is listed, but nothing that can be taken now. `notes` say why.
            case blocked
        }
        public let identifier: String
        public let installedVersion: SemanticVersion
        public let kind: Kind
        /// The offer, for `available` and `needsSourceChoice`.
        public let update: Update?
        /// What was left out and why: a blocked index, a prerelease that isn't enabled.
        public let notes: [String]
    }

    /// One status per installed tweak that any saved index lists a newer version of, by identifier. A usable
    /// offer wins: a tweak with an update it can take stays available when another repository lists something
    /// higher that is blocked or a prerelease that isn't enabled, and the notes name what was left out.
    /// Nothing is fetched.
    public func updateStatuses(installed: [String: SemanticVersion], now: Date = Date()) -> [UpdateStatus] {
        let offers = Dictionary(updates(installed: installed, now: now).map { ($0.entry.identifier, $0) },
                                uniquingKeysWith: { first, _ in first })
        var notes: [String: [String]] = [:]
        for subscription in subscriptions {
            guard let index = subscription.index else { continue }
            let blocked = subscription.trust(now: now).blocksInstall
            for (identifier, entries) in Dictionary(grouping: index.packages, by: \.identifier) {
                guard let current = installed[identifier] else { continue }
                let floor = offers[identifier]?.entry.version ?? current
                let newer = entries.filter { $0.version > floor }
                guard let top = newer.map(\.version).max() else { continue }
                if let blocked {
                    notes[identifier, default: []].append("\(subscription.url.absoluteString) lists \(top), but \(blocked)")
                } else if !subscription.includePrereleases,
                          let pre = newer.filter({ $0.version.isPrerelease }).map(\.version).max() {
                    notes[identifier, default: []].append("\(subscription.url.absoluteString) lists the prerelease \(pre); prereleases are off for that repository")
                }
            }
        }
        return Set(offers.keys).union(notes.keys).sorted().compactMap { identifier in
            guard let current = installed[identifier] else { return nil }
            let offer = offers[identifier]
            let kind: UpdateStatus.Kind = offer.map { $0.otherSources.isEmpty ? .available : .needsSourceChoice } ?? .blocked
            return UpdateStatus(identifier: identifier, installedVersion: current, kind: kind, update: offer,
                                notes: (notes[identifier] ?? []).sorted())
        }
    }
}

/// One package in a batch: what `TweakInstaller.plan` takes for it.
public struct TweakBatchMember: Sendable {
    public var source: TweakSource
    public var options: TweakInstallOptions
    /// Where it comes from, for the review (a repository URL).
    public var origin: String?
    /// Warnings from the download check, shown with the plan's own.
    public var warnings: [String]

    public init(source: TweakSource, options: TweakInstallOptions = .init(), origin: String? = nil, warnings: [String] = []) {
        self.source = source
        self.options = options
        self.origin = origin
        self.warnings = warnings
    }
}

public struct TweakBatchPlan: Sendable {
    public struct Item: Sendable {
        public var plan: TweakInstallPlan
        public var origin: String?
        public var warnings: [String]
    }
    public var locations: TweakLocations
    /// In install order: a tweak other members depend on comes first.
    public var items: [Item]
    /// The config on disk when the batch was planned, and the one text every member's edit adds up to.
    public var configOriginal: Data
    public var configNew: String?

    public var isRefused: Bool { items.contains { $0.plan.isRefused } }
    public var changesNothing: Bool { items.allSatisfy { $0.plan.changesNothing } }
    public var restartsDaemon: Bool { configNew != nil }
    public var needsPrivilegedStep: Bool { configNew != nil || items.contains { $0.plan.dylibAction != .unchanged } }
}

public struct TweakBatchResult: Sendable {
    /// What is on disk for one file after the privileged step, found by reading it again.
    public enum FileState: String, Sendable {
        /// It holds the new bytes.
        case written
        /// It still holds what was there when the batch was planned.
        case unchanged
        /// It holds neither: something else changed it, or a write stopped partway.
        case uncertain
        /// The batch had nothing to write here.
        case notNeeded
    }
    public struct Item: Sendable {
        public var plan: TweakInstallPlan
        public var dylib: FileState
        /// The user-level work (manifest, origin, symbols, extensions), or nil when it was not attempted because
        /// the privileged step did not leave this package fully in place.
        public var finished: TweakInstallResult?
    }
    public var items: [Item]
    public var config: FileState
    public var outcome: BatchOutcome?
    /// Why the privileged step failed, if it did.
    public var failure: String?

    public var installed: [Item] { items.filter { $0.finished != nil } }
    public var succeeded: Bool { failure == nil && items.allSatisfy { $0.finished?.problems.isEmpty == true } }

    /// The report: one block per package, phase by phase, then the config and the daemon.
    public var lines: [String] {
        var out: [String] = []
        for item in items {
            let m = item.plan.manifest
            let title = "\(m.name)\(m.version.map { " \($0)" } ?? "")"
            if let done = item.finished {
                out.append("\(title): \(failure == nil ? "installed" : "installed, but the step did not finish")")
                if item.dylib == .written { out.append("  file written: \(item.plan.dylibFilePath)") }
                if done.manifestWritten { out.append("  manifest written") }
                out += done.extensionsRegistered.map { "  extension registered: \($0)" }
                out += done.problems.map { "  problem: \($0)" }
            } else {
                switch item.dylib {
                case .written:
                    out.append("\(title): NOT finished. Its file was replaced, but the config was not, so dynjectd will not load it until the update is run again.")
                case .unchanged, .notNeeded:
                    out.append("\(title): not installed. Nothing of it was changed.")
                case .uncertain:
                    out.append("\(title): UNCERTAIN. \(item.plan.dylibFilePath) holds neither the old nor the new build; run the update again or reinstall it.")
                }
            }
        }
        switch config {
        case .written: out.append("config written: \(items.first?.plan.locations.configPath ?? "")")
        case .unchanged: if failure != nil { out.append("config not changed") }
        case .uncertain: out.append("config UNCERTAIN: it holds neither the old nor the new text; check it before anything else (Workbench → Config)")
        case .notNeeded: break
        }
        if let restart = outcome?.restart {
            out.append(restart.simulated ? "dynjectd restart simulated" : "dynjectd restarted: now \(restart.after.map(String.init).joined(separator: " "))")
        } else if failure != nil, config != .notNeeded {
            out.append("dynjectd was NOT restarted" + (config == .written ? ": restart it (Workbench → Dynject) so the new config takes effect" : ""))
        }
        if let failure { out.append("stopped: \(failure)") }
        return out
    }
}

public enum TweakBatchInstaller {
    /// Members sorted so that a tweak others in the batch depend on comes first. A cycle keeps the given order.
    static func ordered(_ members: [TweakBatchMember]) -> [TweakBatchMember] {
        var remaining = members, out: [TweakBatchMember] = []
        while !remaining.isEmpty {
            let pending = Set(remaining.map(\.source.manifest.id))
            let next = remaining.firstIndex { member in
                !member.source.manifest.depends.contains { dep in
                    if case let .tweak(id, _) = dep.target { return id != member.source.manifest.id && pending.contains(id) }
                    return false
                }
            } ?? 0
            out.append(remaining.remove(at: next))
        }
        return out
    }

    /// Plans every member against one cumulative config. Nothing is written. Each member's `depends` are checked
    /// against the versions the batch leaves installed.
    public static func plan(_ members: [TweakBatchMember], targets: [InjectionTarget], locations: TweakLocations,
                            signer: (String) -> CodeSigner = CodeSigner.of(fileAt:)) throws -> TweakBatchPlan {
        guard !members.isEmpty else { throw TweakInstallError.refused("Nothing to install.") }
        let ids = members.map(\.source.manifest.id), paths = members.map(\.source.manifest.dylib)
        if let twice = ids.first(where: { id in ids.filter { $0 == id }.count > 1 }) {
            throw TweakInstallError.refused("\(twice) is in this batch twice.")
        }
        if let twice = paths.first(where: { p in paths.filter { $0 == p }.count > 1 }) {
            throw TweakInstallError.refused("Two tweaks in this batch install the same dylib (\(twice)).")
        }
        guard let configData = FileManager.default.contents(atPath: locations.configPath) else {
            throw TweakInstallError.refused("Can't read \(locations.configPath).")
        }
        let originalText = String(decoding: configData, as: UTF8.self)
        var text = originalText
        let planned = members.map(\.source.manifest)
        var items: [TweakBatchPlan.Item] = []
        for member in ordered(members) {
            let plan = try TweakInstaller.plan(source: member.source, enableFor: [], targets: targets, locations: locations,
                                               options: member.options, configBase: text, plannedManifests: planned,
                                               signer: signer)
            // Every member must have read the same config; a change between two of them voids the batch.
            guard plan.configOriginal == configData else { throw WriteError.changedOnDisk(locations.configPath) }
            if let new = plan.configNew { text = new }
            items.append(.init(plan: plan, origin: member.origin, warnings: member.warnings))
        }
        return TweakBatchPlan(locations: locations, items: items, configOriginal: configData,
                              configNew: text == originalText ? nil : text)
    }

    /// Runs a batch: every dylib and the one config write in a single `apply` (one administrator prompt at most,
    /// one restart), then each package's user-level work. If any file the plan read has changed, nothing is
    /// written. If the privileged step fails partway, nothing is rolled back: every destination is read again and
    /// the result says, per package, what is in place.
    public static func execute(_ batch: TweakBatchPlan, writer: ProtectedFileWriter, restarter: DaemonRestarter,
                               registrar: ExtensionRegistrar? = nil) throws -> TweakBatchResult {
        if let refused = batch.items.first(where: { $0.plan.isRefused }) {
            throw TweakInstallError.refused("\(refused.plan.manifest.name): \(refused.plan.compatibility.refusalText)")
        }
        let fm = FileManager.default
        for item in batch.items where item.plan.manifestAction != .unchanged {
            if fm.contents(atPath: item.plan.manifestDestination) != item.plan.manifestCurrent {
                throw WriteError.changedOnDisk(item.plan.manifestDestination)
            }
        }
        var changes: [ProtectedChange] = batch.items.compactMap { item in
            item.plan.dylibAction == .unchanged ? nil
                : .write(item.plan.dylibData, to: item.plan.dylibFilePath, expectedCurrent: item.plan.dylibCurrent, category: "dylibs")
        }
        if let text = batch.configNew {
            changes.append(.write(Data(text.utf8), to: batch.locations.configPath, expectedCurrent: batch.configOriginal, category: "config"))
        }
        var w = writer
        w.removableDirectory = batch.locations.dylibFileDirectory
        if !batch.locations.isLive {
            try? fm.createDirectory(atPath: batch.locations.dylibFileDirectory, withIntermediateDirectories: true)
        }

        // Checked here as well as in apply, so that after a failure anything that differs was changed by the step
        // itself and not by someone else beforehand.
        for change in changes {
            if case let .write(_, path, expected, _) = change, fm.contents(atPath: path) != expected {
                throw WriteError.changedOnDisk(path)
            }
        }
        var outcome: BatchOutcome?
        var failure: String?
        if !changes.isEmpty {
            do {
                outcome = try w.apply(changes, restartWith: batch.restartsDaemon ? restarter : nil)
            } catch {
                let untouched = changes.allSatisfy { change in
                    if case let .write(_, path, expected, _) = change { return fm.contents(atPath: path) == expected }
                    return true
                }
                if untouched { throw error }
                failure = error.localizedDescription
            }
        }

        // Reconcile from disk, not from the helper: on a failure it reports only its error.
        let config: TweakBatchResult.FileState
        if let text = batch.configNew {
            let now = fm.contents(atPath: batch.locations.configPath)
            config = now == Data(text.utf8) ? .written : now == batch.configOriginal ? .unchanged : .uncertain
        } else {
            config = .notNeeded
        }
        let configIn = config == .written || config == .notNeeded
        let items = batch.items.map { item -> TweakBatchResult.Item in
            let dylib = state(of: item.plan, fm)
            let inPlace = configIn && (dylib == .written || dylib == .notNeeded)
            return .init(plan: item.plan, dylib: dylib,
                         finished: inPlace ? TweakInstaller.finish(item.plan, outcome: outcome, backups: writer.backups, registrar: registrar) : nil)
        }
        return TweakBatchResult(items: items, config: config, outcome: outcome, failure: failure)
    }

    private static func state(of plan: TweakInstallPlan, _ fm: FileManager) -> TweakBatchResult.FileState {
        guard plan.dylibAction != .unchanged else { return .notNeeded }
        let now = fm.contents(atPath: plan.dylibFilePath)
        return now == plan.dylibData ? .written : now == plan.dylibCurrent ? .unchanged : .uncertain
    }
}
