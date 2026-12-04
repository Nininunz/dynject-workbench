import AppKit
import DynjectCore
import SwiftUI

struct PlistView: View {
    @Bindable var model: WorkbenchModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button("Open Plist…") { choose() }
                    .accessibilityIdentifier("open-plist")
                if !model.associations.isEmpty {
                    Menu("Associated") {
                        ForEach(model.associations) { a in
                            Button("\(a.plistPath.lastPathComponent)  (\(a.dylibPath.lastPathComponent))") { model.openPlist(a.plistPath) }
                        }
                    }
                    .fixedSize()
                }
                if let doc = model.plistDoc {
                    Text(doc.path).font(.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Chip(text: doc.format.rawValue, color: doc.format == .binary ? .purple : .blue)
                        .accessibilityIdentifier("plist-format")
                    if !model.workingConfig.dylibPaths.isEmpty {
                        Menu("Associate with Dylib") {
                            ForEach(model.workingConfig.dylibPaths, id: \.self) { d in
                                Button(d.lastPathComponent) { model.associate(plist: doc.path, dylib: d) }
                            }
                        }
                        .fixedSize()
                    }
                }
                Spacer()
                if model.plistDoc != nil {
                    Button("Revert") { model.revertPlist() }.disabled(!model.plistIsDirty)
                    Button("Save") { model.savePlist() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.plistIsDirty || model.plistError != nil || !(model.plistDoc?.canSave ?? false))
                        .accessibilityIdentifier("save-plist")
                }
            }
            .padding(10)

            if let err = model.plistLoadError {
                Label(err, systemImage: "xmark.octagon.fill").foregroundStyle(.red).padding(10)
            }

            if let doc = model.plistDoc {
                CodeTextView(text: $model.plistText, identifier: "plist-editor", isEditable: doc.canSave)
                status(doc)
            } else if model.plistLoadError == nil {
                ContentUnavailableView {
                    Label("No plist open", systemImage: "list.bullet.indent")
                } description: {
                    Text("Open any property list. It is shown as XML. Saving validates the XML, backs up the original, and writes it back in its original format (binary stays binary). Associate files with a dylib from here or from the Dylibs page.")
                } actions: {
                    Button("Open Plist…") { choose() }
                }
            }
        }
        .axContainer("screen-plists")
    }

    func status(_ doc: PlistDocument) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let e = model.plistError {
                Label("Invalid: \(e)", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                    .accessibilityIdentifier("plist-validation")
            } else {
                Label(model.plistIsDirty ? "Valid XML property list, with unsaved changes." : "Valid. No changes.",
                      systemImage: "checkmark.seal").foregroundStyle(.green)
                    .accessibilityIdentifier("plist-validation")
            }
            if !doc.canSave {
                Label("OpenStep-format plist: shown read-only because Foundation can't write that format back.", systemImage: "lock")
            } else if doc.format == .binary {
                Text("Stored as binary. Saving converts your XML back to binary, and values you didn't touch keep their exact original form (for example sub-second dates).")
            } else {
                Text("Stored as XML. Saving writes your validated text exactly as shown.")
            }
            if !AtomicFile.canWriteDirectly(doc.path) {
                Label("This file is protected. Saving asks for administrator authorization and keeps the file's owner and mode.", systemImage: "lock.shield")
            }
            if let owner = model.runningOwner(ofPlist: doc.path) {
                Label("\(owner.localizedName ?? "Its app") is running and may overwrite this file or ignore your edit. Quit it before saving.",
                      systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            if model.isPreferencesFile(doc.path) {
                Text("macOS caches preferences in cfprefsd. An app may not see a direct file edit until it relaunches, and cfprefsd can overwrite the file from its cache. Quitting the app before saving is the reliable path. A tweak dylib inside the app reads the new value on the app's next launch.")
            }
            if let b = model.lastPlistBackup { Text("Last backup: \(b.path)").textSelection(.enabled) }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(10)
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.propertyList, .data]
        panel.allowsOtherFileTypes = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Preferences")
        panel.showsHiddenFiles = false
        if panel.runModal() == .OK, let url = panel.url {
            model.openPlist(url.path)
        }
    }
}

struct DaemonView: View {
    @Bindable var model: WorkbenchModel
    @State private var includePrereleases = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("dynjectd").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Refresh") { model.refreshRuntime() }
                    Button(model.restarter.isLive ? "Restart Dynject…" : "Restart (simulated)") { confirmRestart() }
                        .disabled(model.isWriting || model.hasUnsavedConfig)
                        .help(model.hasUnsavedConfig ? "Save or discard config edits first" : "Stop every dynjectd and start exactly one")
                        .accessibilityIdentifier("restart-daemon")
                }
                if let d = model.daemon { statusBox(d) } else { ProgressView() }
                engineUpdateBox
                startsBox
                eventsBox
                if !model.errorLogTail.isEmpty {
                    GroupBox("dynjectd.error.log") {
                        Text(model.errorLogTail).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(16)
        }
        .sheet(item: Binding(get: { model.engineUpdates.review }, set: { model.engineUpdates.review = $0 })) { review in
            EngineUpdateSheet(model: model, review: review)
        }
        .axContainer("screen-daemon")
    }

    var engineUpdateBox: some View {
        GroupBox("Engine Updates") {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.engineUpdates.status)
                    .accessibilityIdentifier("engine-update-status")
                Text("Check first-party releases or choose a local folder with the signed manifest, signature, and archive. Workbench verifies every file before showing an install plan.")
                    .font(.caption).foregroundStyle(.secondary)
                if let message = model.engineUpdates.message {
                    Text(message).font(.callout).textSelection(.enabled)
                }
                HStack {
                    Button("Check for Releases…") {
                        model.engineUpdates.downloadLatest(includePrerelease: includePrereleases)
                    }
                    .disabled(!model.engineUpdates.enabled || model.engineUpdates.isBusy ||
                              model.hasUnsavedConfig || model.isWriting || model.isInstallingTweak)
                    .accessibilityIdentifier("check-engine-releases")
                    Button("Review Signed Package…") { chooseEnginePackage() }
                        .disabled(!model.engineUpdates.enabled || model.engineUpdates.isBusy ||
                                  model.hasUnsavedConfig || model.isWriting || model.isInstallingTweak)
                        .accessibilityIdentifier("review-engine-package")
                    Button("Refresh Status") { model.engineUpdates.refresh() }
                        .disabled(!model.engineUpdates.enabled || model.engineUpdates.isBusy)
                    if model.engineUpdates.isBusy { ProgressView().controlSize(.small) }
                    Spacer()
                }
                Toggle("Include prereleases", isOn: $includePrereleases)
                    .disabled(!model.engineUpdates.enabled || model.engineUpdates.isBusy)
                    .font(.caption)
                if !model.engineUpdates.enabled {
                    Text("Engine installation is unavailable in a fixture or preview launch.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if model.hasUnsavedConfig {
                    Text("Save or discard config edits before reviewing an engine update.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("engine-update-box")
    }

    func chooseEnginePackage() {
        let panel = NSOpenPanel()
        panel.message = "Choose the folder containing the three Dynject engine release assets."
        panel.prompt = "Review"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            model.engineUpdates.prepare(directory: url.path)
        }
    }

    func confirmAllowBuild(running: String, tested: String) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Run the engine on macOS build \(running)?"
        alert.informativeText = """
        This engine was tested on build \(tested). At each start it patches the macOS code-signing daemon for a \
        moment, and nobody has checked that this still works as intended on build \(running). If it does not, the \
        engine may fail to start, or apps may misbehave until it is stopped.

        Workbench will write "\(running)" to \(BuildAllowance.path(configPath: model.env.configPath)) with one \
        administrator prompt and restart Dynject. This covers build \(running) only: after the next macOS update \
        the engine pauses again. To undo it, delete that file.
        """
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Run Anyway")
        if alert.runModal() == .alertSecondButtonReturn { model.allowBuild(running) }
    }

    func statusBox(_ d: DaemonStatus) -> some View {
        GroupBox("Status") {
            VStack(alignment: .leading, spacing: 8) {
                if d.processes.isEmpty {
                    let why = model.daemonAbsence ?? .unknown
                    Label(why == .unknown ? "No dynjectd process is running. Nothing is being injected."
                                          : "\(why.summary). \(why.detail)",
                          systemImage: why.isFailure ? "xmark.octagon.fill" : "pause.circle.fill")
                        .foregroundStyle(why.isFailure ? Color.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("daemon-absence")
                    if case let .pausedForBuild(running, tested, _) = why {
                        Button("Run on Build \(running) Anyway…") { confirmAllowBuild(running: running, tested: tested) }
                            .disabled(model.isWriting)
                            .accessibilityIdentifier("allow-build")
                    }
                }
                if d.isDuplicated {
                    Label("\(d.processes.count) dynjectd processes are running. Each one intercepts launches independently with the config it started with, so an older one can keep injecting into apps you removed. Restart Dynject to stop all of them and start one.",
                          systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .accessibilityIdentifier("duplicate-warning")
                }
                if !d.staleProcesses.isEmpty {
                    Label("PID \(d.staleProcesses.map { String($0.pid) }.joined(separator: ", ")) started before the config was last saved, so it is running an older config.",
                          systemImage: "clock.badge.exclamationmark").foregroundStyle(.orange)
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                    GridRow { Text("PID").bold(); Text("Parent").bold(); Text("Started").bold(); Text("Command").bold() }
                    ForEach(d.processes) { p in
                        GridRow {
                            Text(String(p.pid)).monospacedDigit()
                            Text(String(p.parentPID)).monospacedDigit()
                            Text(p.startedText)
                            Text(p.command).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        }
                    }
                }
                .font(.callout)
                Divider()
                if let job = d.job {
                    Text("launchd job \(job.label): \(job.loaded ? (job.state ?? "?") : "not loaded")" + (job.runs.map { ", runs \($0)" } ?? "") + (job.lastExitCode.map { ", last exit \($0)" } ?? ""))
                        .font(.callout)
                    Text("The job runs dynject_loader, which starts a detached dynjectd and exits. That's why launchd reports \"not running\" while dynjectd is up, and why `launchctl kickstart -k` can't stop the old daemon and leaves a duplicate.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let m = d.configModified {
                    Text("Config last written: \(m.formatted(date: .abbreviated, time: .standard))").font(.callout)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
        .axContainer("daemon-status")
    }

    var startsBox: some View {
        GroupBox("Daemon starts in the log (newest last)") {
            VStack(alignment: .leading, spacing: 4) {
                let starts = model.log?.starts.suffix(6) ?? []
                if starts.isEmpty { Text("None found.").foregroundStyle(.secondary) }
                ForEach(Array(starts.enumerated()), id: \.offset) { _, s in
                    let alive = s.pid.map { pid in model.daemon?.processes.contains { $0.pid == pid } ?? false } ?? false
                    HStack(alignment: .firstTextBaseline) {
                        Text(s.time).monospacedDigit()
                        Text(s.pid.map { "pid \($0)" } ?? "pid ?")
                        if alive { Chip(text: "running", color: .green) }
                        Text(s.dylibSummaries.map(\.lastPathComponent).joined(separator: "; ")).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
                Text("The log records times only (no dates). The override counts show which config each daemon loaded.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    var eventsBox: some View {
        GroupBox("Recent injection decisions (system daemons hidden)") {
            VStack(alignment: .leading, spacing: 2) {
                let events = (model.log?.events ?? []).filter { !$0.outcome.contains("system_daemon") }.suffix(25)
                if events.isEmpty { Text("None.").foregroundStyle(.secondary) }
                ForEach(Array(events.enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .firstTextBaseline) {
                        Text(e.time).monospacedDigit().foregroundStyle(.secondary)
                        Text(e.service + (e.executable.map { "(\($0))" } ?? "")).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(e.outcome).foregroundStyle(e.isMatch ? .green : .secondary)
                    }
                    .font(.system(.caption, design: .monospaced))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    func confirmRestart() {
        let alert = NSAlert()
        let n = model.daemon?.processes.count ?? 0
        alert.messageText = model.restarter.isLive ? "Restart Dynject?" : "Simulate a restart?"
        alert.informativeText = """
        With administrator rights this will:
        1. Wait for any running dynject_loader to finish.
        2. Send SIGTERM to every dynjectd (\(n) running now), escalate to SIGKILL after 5 s, and abort if any survive.
        3. Start the launchd job once (kickstart without -k, or bootstrap if it isn't loaded).
        4. Confirm that exactly one dynjectd is running.

        Don't launch apps during the few seconds this takes. Apps already running keep their current dylibs until relaunched.
        """
        alert.addButton(withTitle: "Restart")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { model.restartDaemon() }
    }
}

struct EngineUpdateSheet: View {
    var model: WorkbenchModel
    let review: EngineUpdateReview
    @State private var migrationApproved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Install Dynject Engine " + review.version.description).font(.title2.weight(.semibold))
            Text(review.directory).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            Text(review.plan).font(.callout).textSelection(.enabled)
            GroupBox("Review fingerprints") {
                VStack(alignment: .leading, spacing: 5) {
                    fingerprint("Signed manifest", review.manifestSHA256)
                    fingerprint("Current installation", review.currentFingerprint)
                    ForEach(review.currentHashes.keys.sorted(), id: \.self) { name in
                        fingerprint(name, review.currentHashes[name]!)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let problem = review.helperProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                    .accessibilityIdentifier("engine-helper-problem")
            }
            if review.needsMigration {
                Toggle("I reviewed the current engine hashes and approve this migration", isOn: $migrationApproved)
                    .accessibilityIdentifier("approve-engine-migration")
            }
            Text("Installation asks for one separate administrator authorization, restarts dynjectd, and keeps a rollback backup. Your live config and tweaks are preserved.")
                .font(.callout).foregroundStyle(.secondary)
            if let message = model.engineUpdates.message {
                Text(message).foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.engineUpdates.review = nil }
                    .disabled(model.engineUpdates.isBusy)
                Button("Install Engine…") {
                    model.engineUpdates.installReviewed(review) { model.refreshRuntime() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.engineUpdates.isBusy || model.hasUnsavedConfig || model.isWriting ||
                          model.isInstallingTweak || review.helperProblem != nil ||
                          (review.needsMigration && !migrationApproved))
                .accessibilityIdentifier("install-engine")
            }
        }
        .padding(20)
        .frame(width: 680)
        .interactiveDismissDisabled(model.engineUpdates.isBusy)
        .accessibilityIdentifier("engine-update-review")
    }

    func fingerprint(_ label: String, _ hash: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).frame(width: 135, alignment: .leading)
            Text(hash).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        }
    }
}
