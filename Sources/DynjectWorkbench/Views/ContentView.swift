import DynjectCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: WorkbenchModel

    var body: some View {
        NavigationSplitView {
            List(SidebarSection.allCases, selection: Binding(get: { model.section }, set: { if let s = $0 { model.section = s } })) { s in
                // the badge goes inside the tag: outside it, the row loses its selection highlight
                Label(s.title, systemImage: s.icon)
                    .badge(s == .tweaks ? model.tweakUpdates.count : 0)   // 0 shows no badge
                    .tag(s)
                    .accessibilityIdentifier("sidebar-\(s.rawValue)")
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            .safeAreaInset(edge: .bottom) { sidebarFooter }
        } detail: {
            VStack(spacing: 0) {
                if model.env.fixtureMode { fixtureStrip }
                if let b = model.banner {
                    BannerView(banner: b) { model.banner = nil }
                }
                Group {
                    switch model.section {
                    case .injection: InjectionView(model: model)
                    case .tweaks: TweaksView(model: model)
                    case .repositories: TweakRepositoriesView(model: model)
                    case .safemode: SafeModeView(model: model)
                    case .bridge: BridgeView(model: model)
                    case .dylibs: DylibsView(model: model)
                    case .config: ConfigView(model: model)
                    case .plists: PlistView(model: model)
                    case .daemon: DaemonView(model: model)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.hasUnsavedConfig { PendingBar(model: model) }
            }
            .sheet(isPresented: Binding(get: { model.respring.showSheet }, set: { if !$0 { model.respring.close() } })) {
                RespringSheet(model: model)
            }
        }
        .onOpenURL { model.handle(url: $0) }
        .sheet(isPresented: $model.showApplySheet) { ApplySheet(model: model) }
        .toolbar {
            ToolbarItem {
                Button { model.openRespring() } label: {
                    Label("Respring…", systemImage: "arrow.clockwise.circle")
                }
                .help("Relaunch running apps whose tweaks don't match the config")
                .accessibilityIdentifier("toolbar-respring")
            }
            ToolbarItem {
                Button { model.reloadConfig(); model.scanApps(); model.refreshRuntime() } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Re-read the config, rescan apps, and recheck loaded dylibs and dynjectd")
                .disabled(model.hasUnsavedConfig)
            }
        }
    }

    var fixtureStrip: some View {
        HStack {
            Image(systemName: "testtube.2")
            Text("Fixture mode: \(model.env.configPath). Restarts are simulated and no administrator prompt is ever shown.")
            Spacer()
        }
        .font(.caption)
        .padding(6)
        .background(.purple.opacity(0.12))
        .accessibilityIdentifier("fixture-strip")
    }

    var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let d = model.daemon {
                if d.processes.isEmpty {
                    let why = model.daemonAbsence
                    Label(why == nil || why == .unknown ? "dynjectd not running" : "dynjectd: \(why!.summary.lowercased())",
                          systemImage: "circle.fill")
                        .foregroundStyle(why?.isFailure == false ? Color.secondary : Color.red)
                        .help(why?.detail ?? "No dynjectd process is running.")
                        .accessibilityIdentifier("sidebar-daemon-absent")
                } else if d.isDuplicated {
                    Label("\(d.processes.count) dynjectd running", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else if d.needsRestart {
                    Label("Restart needed", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
                } else {
                    Label("dynjectd running", systemImage: "circle.fill").foregroundStyle(.green)
                }
            }
            if model.hasUnsavedConfig {
                Label("Unsaved config", systemImage: "pencil.circle.fill").foregroundStyle(.blue)
            }
            if model.safeMode.snapshot.panic {
                Label("Safe Mode panic on", systemImage: "exclamationmark.octagon.fill").foregroundStyle(.red)
            } else if model.safeMode.disabledCount > 0 {
                let n = model.safeMode.disabledCount
                Label("Safe Mode: \(n) disabled", systemImage: "cross.case.fill").foregroundStyle(.orange)
            }
            RespringFooterButton(model: model)
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
    }
}

struct PendingBar: View {
    @Bindable var model: WorkbenchModel

    var body: some View {
        let added = LineDiff.diff(model.diskText, model.workingText).filter { if case .same = $0 { return false } else { return true } }.count
        HStack {
            Image(systemName: "pencil.circle.fill").foregroundStyle(.blue)
            Text("Unsaved config changes (\(added) line\(added == 1 ? "" : "s")). dynjectd sees them only after you save and restart it.")
                .font(.callout)
            Spacer()
            Button("Discard") { model.discardConfigChanges() }
                .accessibilityIdentifier("discard-config")
            Button("Review & Save…") { model.showApplySheet = true }
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("review-save")
        }
        .padding(10)
        .background(.bar)
        .overlay(Divider(), alignment: .top)
        .axContainer("pending-bar")
    }
}
