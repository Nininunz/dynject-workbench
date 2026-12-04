import AppKit
import DynjectCore

/// The Install Tweak sheet: a chosen folder or manifest, the apps to enable it for, and the plan (or why not).
struct TweakInstallReview: Identifiable {
    let id = UUID()
    var path: String
    var source: TweakSource?
    var bundleIDs: [String] = []
    /// Install an older version over a newer one (an explicit checkbox in the sheet).
    var allowDowngrade = false
    /// Install below the minimum macOS or with unmet depends (an explicit checkbox in the sheet).
    var force = false
    /// A .dwtweak, unpacked into its staging folder (docs/packages.md); removed when the sheet closes.
    var package: OpenedTweakPackage?
    var catalogSourceURL: URL?
    var catalogWarnings: [String] = []
    /// A package's applyCommand, and a signer other than the installed build's (explicit checkboxes).
    var allowApplyCommand = false
    var allowSignerChange = false
    var plan: TweakInstallPlan?
    var error: String?
}

/// Update All…: every available update, downloaded and checked, planned as one batch (TweakBatchInstaller).
struct TweakBatchReview: Identifiable {
    let id = UUID()
    var packages: [OpenedTweakPackage] = []
    var members: [TweakBatchMember] = []
    /// What each tweak is being updated from, by identifier.
    var installedVersions: [String: SemanticVersion] = [:]
    /// Tweaks left out, each with its reason.
    var skipped: [String] = []
    /// What was left out for a tweak that is in the batch (a blocked or prerelease alternative).
    var notes: [String] = []
    var plan: TweakBatchPlan?
    var error: String?
}

/// The Uninstall sheet for one tweak.
struct TweakUninstallReview: Identifiable {
    let id = UUID()
    var manifest: TweakManifest
    var keepFile = false
    /// Uninstall even though other installed tweaks depend on it.
    var force = false
    var plan: TweakUninstallPlan?
    var error: String?
}

/// Approve All… on the Tweaks page: `dw tweak approve --all`.
struct TweakApprovalReview: Identifiable {
    let id = UUID()
    var plan: TweakApprovalPlan?
    var error: String?
}

/// A tweak's dylib against its dylib-sha256 line (docs/install-approval.md).
enum TweakApprovalState: Equatable {
    case approved, notApproved, changed, unreadable
}

/// Install Tweak… and Uninstall… on the Tweaks page: the same DynjectCore TweakInstaller as `dw tweak`.
extension WorkbenchModel {
    var canInstallTweaks: Bool { tweakInstallLocations != nil }

    /// Why installing is unavailable right now, or nil.
    var installBlocker: String? {
        if tweakInstallLocations == nil {
            return "Installing tweaks is off while previewing other manifests, reports or dylibs against the live config."
        }
        if hasUnsavedConfig { return "Save or discard your config edits first: installing edits the config on disk." }
        return nil
    }

    var injectionTargets: [InjectionTarget] { apps.map { InjectionTarget(app: $0, service: service(for: $0).value) } }

    /// Which agents are installed, as the Bridge and Safe Mode pages see them (isolated like them); unknown until
    /// their status has been read.
    var componentStatus: [BuiltInComponent: Bool] {
        var out: [BuiltInComponent: Bool] = [:]
        if let s = bridge.agentStatus { out[.bridge] = s.plistInstalled }
        if let s = safeMode.agentStatus { out[.safemode] = s.plistInstalled }
        return out
    }

    /// `depends` of the loaded tweaks against each other and the agents.
    var dependencyChecker: DependencyChecker { DependencyChecker(installed: tweaks, components: componentStatus) }

    /// The dylib file a manifest names (in fixture mode it lives under the isolation root).
    func tweakFilePath(_ dylib: String) -> String { tweakInstallLocations?.filePath(forDylib: dylib) ?? dylib }

    /// A package opened in Finder or dropped on the Tweaks page, or a dropped tweak folder or manifest: the Tweaks page
    /// and its install review, unless something is in the way.
    func openTweakFile(_ path: String) {
        section = .tweaks
        if let blocker = installBlocker {
            banner = Banner(kind: .warning, title: "Can't install \((path as NSString).lastPathComponent) now", detail: blocker)
            return
        }
        if installReview != nil || uninstallReview != nil || approvalReview != nil || batchReview != nil || isInstallingTweak {
            banner = Banner(kind: .warning, title: "Finish the open review first",
                            detail: "Then open \((path as NSString).lastPathComponent) again.")
            return
        }
        NSApp.activate()
        beginInstall(path: path)
    }

    func beginInstall(path: String) {
        var review = TweakInstallReview(path: path)
        do {
            if TweakPackage.isPackage(path) { review.package = try TweakPackage.open(path) }
            review.source = try TweakSource.locate(review.package?.folder ?? path)
        } catch {
            review.error = error.localizedDescription
        }
        installReview = review
        replanInstall()
    }

    /// The updates the saved repository indexes list for installed tweaks. Reads the snapshots; fetches nothing.
    var tweakUpdates: [TweakRepositorySubscriptions.Update] {
        guard let locations = tweakInstallLocations else { return [] }
        return repositories.updates(installed: TweakRepositorySubscriptions.installedVersions(manifests: tweaks, locations: locations))
    }

    /// The same indexes as `tweakUpdates`, with the tweaks that can't be updated now and why.
    var tweakUpdateStatuses: [TweakRepositorySubscriptions.UpdateStatus] {
        guard let locations = tweakInstallLocations else { return [] }
        return repositories.updateStatuses(installed: TweakRepositorySubscriptions.installedVersions(manifests: tweaks, locations: locations))
    }

    /// Update All…: downloads and checks every available update, then opens one review. A failed download or check
    /// opens nothing. A tweak several repositories list is left out and named: that choice is made on its own.
    func beginUpdateAll() async {
        section = .tweaks
        if let blocker = installBlocker {
            banner = Banner(kind: .warning, title: "Can't update now", detail: blocker)
            return
        }
        guard installReview == nil, uninstallReview == nil, approvalReview == nil, batchReview == nil,
              !isInstallingTweak, !isDownloadingRepositoryPackage, let locations = tweakInstallLocations else {
            banner = Banner(kind: .warning, title: "Finish the open review first", detail: nil)
            return
        }
        let statuses = tweakUpdateStatuses
        let chosen = statuses.filter { $0.kind == .available }.compactMap(\.update)
        guard !chosen.isEmpty else { return }
        var review = TweakBatchReview()
        for status in statuses {
            let title = tweaks.first { $0.id == status.identifier }?.name ?? status.identifier
            switch status.kind {
            case .available: review.notes += status.notes.map { "\(title): \($0)" }
            case .needsSourceChoice:
                review.skipped.append("\(title): listed by \((status.update?.otherSources.count ?? 0) + 1) repositories. Use its own Update… button to choose one.")
            case .blocked: review.skipped.append("\(title): " + status.notes.joined(separator: "; "))
            }
        }
        review.installedVersions = Dictionary(chosen.map { ($0.entry.identifier, $0.installedVersion) }, uniquingKeysWith: { a, _ in a })
        isDownloadingRepositoryPackage = true
        defer { isDownloadingRepositoryPackage = false }
        let opener = repositoryPackageOpener
        let task = Task.detached(priority: .userInitiated) { () -> Result<[TweakRepositoryPackage.Reviewed], Error> in
            var opened: [TweakRepositoryPackage.Reviewed] = []
            do {
                for update in chosen { opened.append(try opener(update.entry, update.repositoryURL)) }
                return .success(opened)
            } catch {
                opened.forEach { $0.package.remove() }
                return .failure(error)
            }
        }
        switch await task.value {
        case let .failure(error):
            banner = Banner(kind: .error, title: "Couldn't prepare the updates", detail: error.localizedDescription + "\nNothing was installed.")
        case let .success(opened):
            guard installReview == nil, uninstallReview == nil, approvalReview == nil else {
                opened.forEach { $0.package.remove() }
                return
            }
            review.packages = opened.map(\.package)
            review.members = zip(opened, chosen).map { reviewed, update in
                TweakBatchMember(source: reviewed.source,
                                 options: TweakInstallOptions(components: componentStatus, package: reviewed.package.info),
                                 origin: update.repositoryURL.absoluteString, warnings: reviewed.warnings)
            }
            do { review.plan = try TweakBatchInstaller.plan(review.members, targets: injectionTargets, locations: locations) }
            catch { review.error = error.localizedDescription }
            batchReview = review
        }
    }

    func confirmUpdateAll() {
        guard let plan = batchReview?.plan, !plan.isRefused, !plan.changesNothing, !isInstallingTweak else { return }
        if let blocker = installBlocker { batchReview?.error = blocker; return }
        isInstallingTweak = true
        let writer = tweakInstallWriter, restarter = self.restarter
        Task.detached(priority: .userInitiated) {
            let result = Result { try TweakBatchInstaller.execute(plan, writer: writer, restarter: restarter) }
            await MainActor.run {
                self.isInstallingTweak = false
                switch result {
                case let .success(r):
                    self.batchReview = nil
                    self.afterTweakChange(select: self.selectedTweakID)
                    var lines = r.lines
                    if r.failure != nil {
                        lines.append("Nothing was rolled back.")
                        self.banner = Banner(kind: .error, title: "The update stopped partway: \(r.installed.count) of \(r.items.count) installed",
                                             detail: lines.joined(separator: "\n"))
                    } else {
                        lines.append("Not active yet: apps load tweaks only at launch. Relaunch the apps that use them (Respring…).")
                        self.banner = Banner(kind: r.succeeded ? .success : .warning, title: "Updated \(r.installed.count) tweaks",
                                             detail: lines.joined(separator: "\n"))
                    }
                case let .failure(error):
                    self.batchReview?.error = error as? WriteError == .cancelled ? "Cancelled. Nothing was changed."
                        : error.localizedDescription + "\nNothing was installed."
                }
            }
        }
    }

    /// Downloads the update and opens the usual install review. When more than one repository lists that version,
    /// the source is the user's choice: show them the repositories instead.
    func beginUpdate(_ update: TweakRepositorySubscriptions.Update) {
        guard update.otherSources.isEmpty else {
            section = .repositories
            banner = Banner(kind: .info, title: "\(update.entry.name) \(update.entry.version) is listed by \(update.otherSources.count + 1) repositories",
                            detail: "Choose the one to update from.")
            return
        }
        Task { await beginRepositoryInstall(repositoryURL: update.repositoryURL, identifier: update.entry.identifier,
                                            version: update.entry.version) }
    }

    /// An explicit catalog selection enters the same package sheet and plan as a local .dwtweak.
    func beginRepositoryInstall(repositoryURL: URL, identifier: String, version: SemanticVersion) async {
        section = .tweaks
        if let blocker = installBlocker {
            banner = Banner(kind: .warning, title: "Can't review repository package now", detail: blocker)
            return
        }
        guard installReview == nil, uninstallReview == nil, approvalReview == nil, batchReview == nil,
              !isInstallingTweak, !isDownloadingRepositoryPackage else {
            banner = Banner(kind: .warning, title: "Finish the open review first", detail: nil)
            return
        }
        do {
            let store = try TweakRepositorySubscriptions(file: env.repositoryStoreFile)
            guard let subscription = store.subscriptions.first(where: { $0.url == repositoryURL }),
                  let entry = subscription.index?.packages.first(where: {
                      $0.identifier == identifier && $0.version == version
                  }), subscription.includePrereleases || !entry.version.isPrerelease else {
                banner = Banner(kind: .warning, title: "Package isn't in a saved repository snapshot", detail: nil)
                return
            }
            if let why = subscription.trust().blocksInstall {
                banner = Banner(kind: .warning, title: "Check this repository again first",
                                detail: why.prefix(1).uppercased() + why.dropFirst() + ".")
                return
            }
            isDownloadingRepositoryPackage = true
            defer { isDownloadingRepositoryPackage = false }
            let opener = repositoryPackageOpener
            let task = Task.detached(priority: .userInitiated) { try opener(entry, repositoryURL) }
            let opened = try await task.value
            guard !Task.isCancelled, installReview == nil, uninstallReview == nil, approvalReview == nil else {
                opened.package.remove()
                return
            }
            var review = TweakInstallReview(path: entry.url.absoluteString)
            review.package = opened.package
            review.source = opened.source
            review.catalogSourceURL = repositoryURL
            review.catalogWarnings = opened.warnings
            installReview = review
            replanInstall()
        } catch {
            banner = Banner(kind: .error, title: "Couldn't review repository package", detail: error.localizedDescription)
        }
    }

    func replanInstall() {
        guard var review = installReview, let source = review.source, let loc = tweakInstallLocations else { return }
        do {
            let options = TweakInstallOptions(allowDowngrade: review.allowDowngrade, force: review.force, components: componentStatus,
                                              package: review.package?.info, allowApplyCommand: review.allowApplyCommand,
                                              allowSignerChange: review.allowSignerChange)
            review.plan = try TweakInstaller.plan(source: source, enableFor: review.bundleIDs, targets: injectionTargets, locations: loc,
                                                  options: options)
            review.error = nil
        } catch {
            review.plan = nil
            review.error = error.localizedDescription
        }
        installReview = review
    }

    func setInstallApps(_ ids: [String]) {
        installReview?.bundleIDs = ids
        replanInstall()
    }

    /// The banner's button after an install: relaunches just the apps the tweak is enabled for (macOS's own agents
    /// such as Siri AI included, which the Respring sheet doesn't list), so the new build takes effect.
    func relaunchAfterInstall(bundleIDs: [String], names: String, tweak: String) {
        if env.isolatesRespring {
            banner = Banner(kind: .info, title: "Relaunch simulated", detail: "Fixture mode: \(names) would be relaunched.")
            return
        }
        banner = Banner(kind: .info, title: "Relaunching \(names)…", detail: "Each app is quit, started again and checked for \(tweak).")
        let inputs = respringInputs()
        Task.detached(priority: .userInitiated) {
            let options = RespringOptions(only: Set(bundleIDs))
            let planner = RespringPlanner.live(
                configText: inputs.configText, configPath: inputs.configPath,
                logText: DynjectLogParser.readTail(path: inputs.logPath), manifests: inputs.manifests,
                dylibDirectory: inputs.dylibDirectory,
                safeModeState: SafeModeStateStore(directory: inputs.safeModeStateDirectory).load(), daemon: inputs.daemon,
                runningApps: WorkspaceRunningApps(includeSystemAgents: options.listsSystemAgents))
            let selection = planner.plan().selection(options)
            let engine = Respringer(controller: WorkspaceAppController(), settings: .init(tweakDylibs: planner.tweakDylibs))
            let results = engine.run(selection.apps)
            var lines = results.map { "\($0.candidate.app.name): \($0.summary(labels: planner.tweakLabels))" }
            lines += selection.skipped.map { "\($0.candidate.app.name): not relaunched (\($0.why))" }
            if !selection.notRunning.isEmpty {
                lines.append("Not running, so nothing to relaunch (it loads at the next launch): \(selection.notRunning.joined(separator: ", "))")
            }
            let failed = results.contains { !$0.succeeded } || !selection.skipped.isEmpty
            let text = lines.joined(separator: "\n")
            await MainActor.run {
                self.banner = Banner(kind: failed ? .warning : .success,
                                     title: failed ? "Some apps weren't relaunched" : "\(tweak) is active",
                                     detail: text)
                self.refreshRuntime()
                self.respring.scheduleRefresh()
            }
        }
    }

    func confirmInstall() {
        guard let plan = installReview?.plan, !plan.isRefused, !isInstallingTweak else { return }
        if let blocker = installBlocker { installReview?.error = blocker; return }
        isInstallingTweak = true
        let writer = tweakInstallWriter, restarter = self.restarter
        Task.detached(priority: .userInitiated) {
            let result = Result { try TweakInstaller.execute(plan, writer: writer, restarter: restarter) }
            await MainActor.run {
                self.isInstallingTweak = false
                switch result {
                case let .success(r):
                    self.installReview = nil
                    self.afterTweakChange(select: plan.manifest.id)
                    let apps = (plan.enabledFor + plan.alreadyEnabledFor).map(\.displayName)
                    var detail = plan.summary.joined(separator: "\n")
                    if let restart = r.outcome?.restart {
                        detail += restart.simulated ? "\nRestart simulated (fixture mode)." : "\ndynjectd now: \(restart.after.map(String.init).joined(separator: " "))"
                    }
                    let ids = (plan.enabledFor + plan.alreadyEnabledFor).map(\.bundleID)
                    let changed = plan.dylibAction != .unchanged || !plan.enabledFor.isEmpty
                    if !r.problems.isEmpty { detail += "\n" + r.problems.joined(separator: "\n") }
                    if apps.isEmpty {
                        detail += "\nNot active yet: apps load tweaks only at launch. Enable it for an app, then relaunch that app."
                        self.banner = Banner(kind: .warning, title: "Installed \(plan.manifest.name)", detail: detail)
                    } else if changed {
                        let names = apps.joined(separator: ", ")
                        detail += "\nNot active yet: apps load tweaks only at launch, so \(names) still \(apps.count == 1 ? "runs" : "run") without this build."
                        var banner = Banner(kind: .warning, title: "Installed \(plan.manifest.name): relaunch \(names) to use it", detail: detail)
                        banner.actionTitle = "Relaunch \(names) Now"
                        banner.action = { self.relaunchAfterInstall(bundleIDs: ids, names: names, tweak: plan.manifest.name) }
                        self.banner = banner
                    } else {
                        self.banner = Banner(kind: r.problems.isEmpty ? .success : .warning, title: "Installed \(plan.manifest.name)", detail: detail)
                    }
                case let .failure(error):
                    if error as? WriteError == .cancelled {
                        self.installReview?.error = "Cancelled. Nothing was changed."
                    } else {
                        self.installReview?.error = error.localizedDescription
                    }
                }
            }
        }
    }

    func beginUninstall(_ manifest: TweakManifest) {
        uninstallReview = TweakUninstallReview(manifest: manifest)
        replanUninstall()
    }

    func replanUninstall() {
        guard var review = uninstallReview, let loc = tweakInstallLocations else { return }
        do {
            review.plan = try TweakInstaller.planUninstall(review.manifest.id, keepFile: review.keepFile, locations: loc,
                                                           safeMode: safeMode.safeMode, force: review.force,
                                                           targets: injectionTargets)
            review.error = nil
        } catch {
            review.plan = nil
            review.error = error.localizedDescription
        }
        uninstallReview = review
    }

    func confirmUninstall() {
        guard let plan = uninstallReview?.plan, !isInstallingTweak else { return }
        if let blocker = installBlocker { uninstallReview?.error = blocker; return }
        isInstallingTweak = true
        let writer = tweakInstallWriter, restarter = self.restarter, sm = safeMode.safeMode
        Task.detached(priority: .userInitiated) {
            let result = Result { try TweakInstaller.executeUninstall(plan, writer: writer, restarter: restarter, safeMode: sm) }
            await MainActor.run {
                self.isInstallingTweak = false
                switch result {
                case let .success(r):
                    self.uninstallReview = nil
                    self.afterTweakChange(select: nil)
                    var detail = plan.summary.joined(separator: "\n")
                    if let restart = r.outcome?.restart {
                        detail += restart.simulated ? "\nRestart simulated (fixture mode)." : "\ndynjectd now: \(restart.after.map(String.init).joined(separator: " "))"
                    }
                    detail += "\nApps that loaded it keep it until they quit (Respring…). Its settings are kept."
                    if !r.problems.isEmpty { detail += "\n" + r.problems.joined(separator: "\n") }
                    self.banner = Banner(kind: r.problems.isEmpty ? .success : .warning, title: "Uninstalled \(plan.name)", detail: detail)
                case let .failure(error):
                    self.uninstallReview?.error = error as? WriteError == .cancelled ? "Cancelled. Nothing was changed." : error.localizedDescription
                }
            }
        }
    }

    /// The package a tweak came from (its origin file), or nil for a local build.
    func tweakOrigin(_ m: TweakManifest) -> TweakOrigin? {
        guard let dir = tweakInstallLocations?.manifestsDirectory else { return nil }
        return TweakOrigin.load(TweakOrigin.path(for: m.id, in: dir))
    }

    /// nil when the config doesn't declare the tweak's dylib.
    func approvalState(_ m: TweakManifest) -> TweakApprovalState? {
        guard workingConfig.dylibPaths.contains(m.dylib) else { return nil }
        let file = tweakFilePath(m.dylib)
        var st = stat()
        guard stat(file, &st) == 0 else { return .unreadable }
        let key = "\(st.st_size)-\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)-\(st.st_ino)"
        let hex: String?
        if let cached = approvalDigests[file], cached.key == key { hex = cached.hex } else {
            hex = DylibDigest.sha256Hex(ofFileAt: file)
            approvalDigests[file] = (key, hex)
        }
        guard let hex else { return .unreadable }
        switch diskConfig.approvals[m.dylib] {
        case nil: return .notApproved
        case hex?: return .approved
        default: return .changed
        }
    }

    func beginApproveAll() {
        var review = TweakApprovalReview()
        if let loc = tweakInstallLocations {
            do { review.plan = try TweakApprovalPlan.plan(dylibs: nil, locations: loc) } catch { review.error = error.localizedDescription }
        } else {
            review.error = installBlocker
        }
        approvalReview = review
    }

    func confirmApproveAll() {
        guard let plan = approvalReview?.plan, !plan.changesNothing, !isInstallingTweak else { return }
        if let blocker = installBlocker { approvalReview?.error = blocker; return }
        isInstallingTweak = true
        let writer = tweakInstallWriter, restarter = self.restarter
        Task.detached(priority: .userInitiated) {
            let result = Result { try plan.execute(writer: writer, restarter: restarter) }
            await MainActor.run {
                self.isInstallingTweak = false
                switch result {
                case let .success(outcome):
                    self.approvalReview = nil
                    self.afterTweakChange(select: self.selectedTweakID)
                    var detail = plan.summaryLines.joined(separator: "\n")
                    if let restart = outcome?.restart {
                        detail += restart.simulated ? "\nRestart simulated (fixture mode)." : "\ndynjectd now: \(restart.after.map(String.init).joined(separator: " "))"
                    }
                    detail += self.daemonApprovalMode.map { "\ndynjectd checks approvals (\($0.rawValue))." }
                        ?? "\nThe running dynjectd doesn't check approvals; an approval-aware one will."
                    self.banner = Banner(kind: .success, title: "Approved \(plan.entries.filter(\.changes).count) tweak build(s)", detail: detail)
                case let .failure(error):
                    self.approvalReview?.error = error as? WriteError == .cancelled ? "Cancelled. Nothing was changed." : error.localizedDescription
                }
            }
        }
    }

    private func afterTweakChange(select id: String?) {
        reloadConfig()
        loadTweaks()
        if let id, tweaks.contains(where: { $0.id == id }) { selectedTweakID = id }
        safeMode.refresh()
        refreshRuntime()
    }
}
