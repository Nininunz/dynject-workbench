// `dw tweak install|uninstall|approve|list` and `dw new`: one-step install of a built tweak folder, and a starter template.
// The planning and writing is DynjectCore's TweakInstaller, which Workbench's Tweaks page uses too.
import DynjectCore
import Foundation

let tweakUsage = """
usage:
  dw tweak install <folder|manifest.workbench.plist|package.dwtweak>... [--for <bundleID>]... [--dylib <built.dylib>]
                   [--also <bundleID>]... [--allow-downgrade] [--force] [--allow-apply-command]
                   [--allow-signer-change] [--respring] [--dry-run]
  dw tweak pack <folder> [--out <dir>]
  dw tweak uninstall <tweakID|manifest.workbench.plist> [--keep-file] [--keep-rules] [--force] [--dry-run]
  dw tweak approve <tweakID|manifest|dylib path>... | --all [--dry-run]
  dw tweak update [<tweakID>... | --all] [--from <https-index-url>] [install options]
  dw tweak list
  dw new <Name> [--id <reverse.dns.id>] [--app <bundleID>] [--dir <path>] [--sdk <dir>]

  install    copies the built dylib (build/<name> or next to the manifest) to the manifest's install path in
             /opt/dynject/lib/tweaks, declares it in dynjectd.conf (deny by default), enables it for each --for app
             (repeatable, or comma-separated), restarts dynjectd: one administrator prompt. Then copies the manifest
             to ~/Library/Application Support/Dynject Workbench/Tweaks/. Running it again after a rebuild replaces
             the dylib (backed up first). Refuses an older version than the installed one (--allow-downgrade),
             a macOS below the manifest's minimumSystemVersion or unmet depends (--force); warns outside
             testedSystemVersions. Refuses a config edit that would also reach apps it doesn't name (rules match
             service names by substring); --also <bundleID> accepts one such app.
  uninstall  removes the tweak's dylib:, dylib-override: and dylib-sha256: lines, deletes the dylib (not with --keep-file),
             restarts dynjectd (one prompt), then deletes its manifest and Safe Mode entries. Its settings stay.
             An allow:<executable> rule that only let this tweak's apps through goes too (--keep-rules keeps it);
             one other tweaks still reach an app through stays, and the plan says which.
             Refuses while other installed tweaks depend on it (--force).
  approve    records the installed dylibs' SHA-256 in dynjectd.conf (dylib-sha256 lines) and restarts dynjectd:
             one prompt. --all: every dylib the config declares. install already does this for what it installs;
             approve is for dylibs installed before, or changed since. A stock dynjectd ignores the lines; an
             approval-aware one logs (audit) or skips (enforce) a dylib without a matching one
             (docs/install-approval.md).
  update     alone: lists installed tweaks a saved repository index has a newer version of, and the ones whose
             newer version can't be taken now, with the reason. it reads the saved indexes and contacts nothing;
             dw repo check asks the repositories again. with one tweak id: downloads its highest listed version,
             checks it against its index entry, then reviews and installs it like a .dwtweak file. with several
             ids or --all: one batch. every package is downloaded and checked and all are planned together
             before anything is written, then written in one administrator prompt; if that step stops partway
             nothing is rolled back and each package's state is reported. when several repositories list a
             version, --from names one; --all leaves such a tweak out and says so.
  pack       a .dwtweak package from a built tweak folder (docs/packages.md): the manifest, build/<dylib>, the
             extensionsApp and README/LICENSE files, as <id>-<version>.dwtweak in --out (default: the current
             folder). Needs a version and a signed dylib with an arm64e slice. Prints its SHA-256.
             install takes the file: it checks the zip before unpacking it, and its review adds the package's
             source, its unverified claims and what else it can do. A package's applyCommand
             (--allow-apply-command) and a signer different from the installed build's (--allow-signer-change)
             are refused.
  list       installed manifests: version, dylib, whether the file exists, config policy, Safe Mode support,
             SDK build, macOS range, depends.
  new        a ready-to-build tweak folder (default ./<Name>) with the SDK vendored in.

  --dry-run   print the plan; change nothing
  --respring  (install) afterwards, relaunch the running apps the tweak is enabled for, like
              `dw respring --only <those apps>`; without it, they keep the old build until they next launch
  --root DIR  (testing) use DIR/etc/dynjectd.conf, DIR/lib/tweaks, DIR/Tweaks, a Safe Mode file in DIR and the
              agents' plists in DIR/LaunchAgents (depends); restarts are simulated and no administrator prompt
              can appear
"""

struct TweakArguments {
    var positional: [String] = []
    var values: [String: [String]] = [:]
    var flags: Set<String> = []

    static let valued: Set<String> = ["--for", "--dylib", "--root", "--id", "--app", "--dir", "--sdk", "--also", "--out",
                                      "--version", "--from"]
    static let boolean: Set<String> = ["--dry-run", "--keep-file", "--keep-rules", "--allow-downgrade", "--force", "--all",
                                       "--allow-apply-command", "--allow-signer-change", "--respring"]

    init(_ args: [String]) {
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--help" || a == "-h" {
                print(tweakUsage)
                exit(0)
            } else if Self.valued.contains(a) {
                guard i + 1 < args.count else { fail("\(a) needs a value\n\n\(tweakUsage)", 2) }
                values[a, default: []].append(args[i + 1])
                i += 2
            } else if Self.boolean.contains(a) {
                flags.insert(a)
                i += 1
            } else if a.hasPrefix("--") {
                fail("unknown option \(a)\n\n\(tweakUsage)", 2)
            } else {
                positional.append(a)
                i += 1
            }
        }
    }

    func value(_ key: String) -> String? { values[key]?.last }
    var dryRun: Bool { flags.contains("--dry-run") }

    var root: URL? {
        value("--root").map { p in
            let e = (p as NSString).expandingTildeInPath
            let abs = e.hasPrefix("/") ? e : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(e)
            return URL(fileURLWithPath: (abs as NSString).standardizingPath, isDirectory: true)
        }
    }
}

/// Live paths, or everything under --root with simulated restarts and no privileges.
struct TweakContext {
    var locations: TweakLocations
    var writer: ProtectedFileWriter
    var restarter: DaemonRestarter
    var safeMode: SafeMode
    var logPath: String
    var simulated: Bool
    /// Where the bridge and Safe Mode agents' plists are, for `depends`.
    var launchAgentsDirectory: URL

    init(_ a: TweakArguments, what: String) {
        if let root = a.root {
            locations = .sandbox(root: root)
            writer = ProtectedFileWriter(backups: BackupStore(root: root.appendingPathComponent("Backups")),
                                         executor: NoPrivilegesExecutor(), removableDirectory: locations.dylibFileDirectory)
            restarter = SimulatedRestarter()
            safeMode = SafeMode(keys: SafeModeKeyStore(store: FileTweakBackend(path: root.appendingPathComponent("safemode-prefs.plist").path),
                                                       names: .forDomain(SafeModeNames.testDomain)),
                                stateStore: SafeModeStateStore(directory: root.appendingPathComponent("SafeMode")))
            let rootLog = root.appendingPathComponent("log/dynjectd.log").path
            logPath = FileManager.default.fileExists(atPath: rootLog) ? rootLog : "/opt/dynject/log/dynjectd.log"
            simulated = true
            launchAgentsDirectory = root.appendingPathComponent("LaunchAgents", isDirectory: true)
        } else {
            locations = .live()
            let exec = PromptedExecutor(what: what)
            writer = ProtectedFileWriter(backups: BackupStore(root: BackupStore.defaultRoot), executor: exec)
            restarter = PrivilegedRestarter(executor: exec)
            safeMode = .live()
            logPath = "/opt/dynject/log/dynjectd.log"
            simulated = false
            launchAgentsDirectory = UserLaunchAgent.defaultLaunchAgentsDirectory
        }
    }
}

/// --root: files under the root are writable, so nothing should need privileges; refuse if something does.
struct NoPrivilegesExecutor: PrivilegedExecutor {
    func run(_ arguments: [String], prompt: String) throws -> String {
        throw WriteError.helperFailed("--root never asks for administrator rights, but a file under the root isn't writable.")
    }
}

func tweakCommand(_ args: [String]) {
    let a = TweakArguments(args)
    let p = a.positional
    switch (p.first, p.count) {
    case ("install", 2): tweakInstall(p[1], a)
    case ("install", let n) where n > 2:
        // Several tweaks: one after another; the approval window makes it one password for all of them.
        if a.value("--dylib") != nil { fail("--dylib names one build; install one tweak at a time with it") }
        for (i, path) in p.dropFirst().enumerated() {
            if i > 0 { print("") }
            tweakInstall(path, a)
        }
    case ("pack", 2): tweakPack(p[1], a)
    case ("uninstall", 2): tweakUninstall(p[1], a)
    case ("approve", _): tweakApprove(Array(p.dropFirst()), a)
    case ("list", 1): tweakList(a)
    case ("update", _): tweakUpdate(Array(p.dropFirst()), a)
    default:
        print(tweakUsage)
        exit(p.isEmpty ? 0 : 2)
    }
}

func printLines(_ lines: [String], prefix: String = "  ") {
    for l in lines { print(prefix + l) }
}

/// `repository`: a package `dw repo install` already downloaded and checked against its catalog entry; `path` is
/// then only its display name.
func tweakInstall(_ path: String, _ a: TweakArguments, repository: TweakRepositoryPackage.Reviewed? = nil) {
    let bundleIDs = (a.values["--for"] ?? []).flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        .filter { !$0.isEmpty }
    var package: OpenedTweakPackage? = repository?.package
    defer { package?.remove() }
    // fail() exits, which skips the defer: remove the unpacked package first.
    func fail(_ message: String) -> Never {
        package?.remove()
        dw.fail(message)
    }
    do {
        if repository == nil, TweakPackage.isPackage(path) {
            if a.value("--dylib") != nil { fail("--dylib doesn't apply to a package: it carries its own build") }
            package = try TweakPackage.open(path)
        }
        let source = try repository?.source ?? TweakSource.locate(package?.folder ?? path, dylib: a.value("--dylib"))
        let ctx = TweakContext(a, what: "install \(source.manifest.name)")
        var targets: [InjectionTarget] = []
        if !bundleIDs.isEmpty {
            let log = DynjectLogParser.parse(DynjectLogParser.readTail(path: ctx.logPath) ?? "")
            targets = AppDiscovery.scan(roots: AppDiscovery.defaultRoots).map {
                InjectionTarget(app: $0, service: ServiceNameResolver.resolve($0, log: log).value)
            }
        }
        let also = Set((a.values["--also"] ?? []).flatMap { $0.split(separator: ",").map(String.init) })
        let options = TweakInstallOptions(allowDowngrade: a.flags.contains("--allow-downgrade"), force: a.flags.contains("--force"),
                                          components: BuiltInComponent.installedStatus(launchAgentsDirectory: ctx.launchAgentsDirectory),
                                          alsoAffecting: also, package: package?.info,
                                          allowApplyCommand: a.flags.contains("--allow-apply-command"),
                                          allowSignerChange: a.flags.contains("--allow-signer-change"))
        let plan = try TweakInstaller.plan(source: source, enableFor: bundleIDs, targets: targets, locations: ctx.locations,
                                           options: options)
        print("\(plan.manifest.name) (\(plan.manifest.id)\(plan.manifest.version.map { " v\($0)" } ?? "")) from \(package?.info.path ?? source.manifestPath)")
        printLines(plan.summary)
        printLines(plan.reach.lines, prefix: "  what it can reach: ")
        printLines(plan.warnings, prefix: "  warning: ")
        printLines(repository?.warnings ?? [], prefix: "  warning: ")
        printLines(plan.notes, prefix: "  note: ")
        if plan.isRefused {
            for r in plan.compatibility.refusals {
                print("  refused: \(r.message)")
                if let fix = r.fix { print("    fix: \(fix)") }
            }
            let overrides = Set(plan.compatibility.refusals.map(\.override)).sorted().joined(separator: " ")
            fail("not installed. To install anyway, add \(overrides).")
        }
        if plan.changesNothing { print("Nothing to do: it is already installed like this."); return }
        if a.dryRun { print("Dry run: nothing was changed."); return }
        if plan.needsPrivilegedStep && !ctx.simulated, let notice = PromptedExecutor.notice() { print(notice) }

        let result = try TweakInstaller.execute(plan, writer: ctx.writer, restarter: ctx.restarter)
        if let o = result.outcome {
            for (path, url) in o.backups.sorted(by: { $0.key < $1.key }) { print("backed up \(path) to \(url.path)") }
            if let r = o.restart {
                print(r.simulated ? "dynjectd restart simulated (--root)" : "dynjectd restarted: now \(r.after.map(String.init).joined(separator: " "))")
            }
        }
        if result.manifestWritten { print("manifest installed: \(plan.manifestDestination)") }
        let dylibName = (plan.source.dylibPath as NSString).lastPathComponent
        switch result.symbols {
        case .kept: print("debug symbols kept: Safe Mode and dw doctor name the source line a crash in it happens at")
        case .noDSYM: print("note: no \(dylibName).dSYM next to the build, so crashes in it get function names but no lines (build with -g)")
        case .mismatch: print("note: the \(dylibName).dSYM next to the build is from another build; not kept")
        case .failed: break   // in problems
        }
        let simulated = ctx.locations.isLive ? "" : " (simulated, --root: not registered with pluginkit)"
        for appex in result.extensionsRegistered { print("extension registered: \(appex)\(simulated)") }
        printLines(result.problems, prefix: "warning: ")
        if ctx.locations.isLive { republishAppleMenu(ctx.locations) }
        let apps = plan.enabledFor + plan.alreadyEnabledFor
        let ids = apps.map(\.bundleID).joined(separator: ",")
        print("Installed \(plan.manifest.name).")
        if plan.dylibAction == .unchanged && plan.enabledFor.isEmpty && !apps.isEmpty {
            // Only the manifest changed: the running apps already have this build.
        } else if apps.isEmpty {
            print("NOT ACTIVE YET: apps load tweaks only at launch; relaunch the apps you enable it for.")
        } else if a.flags.contains("--respring") && ctx.locations.isLive {
            print("Relaunching \(apps.map(\.displayName).joined(separator: ", ")) so it takes effect…")
            respringCommand(["--only", ids])
        } else {
            print("""
            NOT ACTIVE YET: apps load tweaks only at launch, so \(apps.map(\.displayName).joined(separator: ", ")) \
            still \(apps.count == 1 ? "runs" : "run") without this build.
              relaunch now:  dw respring --only \(ids)   (or Workbench → Respring…)
              next time:     add --respring to dw tweak install
            """)
        }
        if apps.isEmpty && plan.declares {
            print("It is declared but enabled nowhere yet: add --for <bundleID>, or use Workbench → Apps & Injection.")
        }
    } catch {
        fail(error.localizedDescription)
    }
}

func tweakUninstall(_ tweak: String, _ a: TweakArguments) {
    let ctx = TweakContext(a, what: "uninstall \(tweak)")
    do {
        let log = DynjectLogParser.parse(DynjectLogParser.readTail(path: ctx.logPath) ?? "")
        let targets = AppDiscovery.scan(roots: AppDiscovery.defaultRoots).map {
            InjectionTarget(app: $0, service: ServiceNameResolver.resolve($0, log: log).value)
        }
        let plan = try TweakInstaller.planUninstall(tweak, keepFile: a.flags.contains("--keep-file"), locations: ctx.locations,
                                                    safeMode: ctx.safeMode, force: a.flags.contains("--force"),
                                                    targets: targets, keepRules: a.flags.contains("--keep-rules"))
        print("\(plan.name) (\(plan.tweakID)), dylib \(plan.dylibInstallPath)")
        printLines(plan.summary)
        if a.dryRun { print("Dry run: nothing was changed."); return }
        if plan.needsPrivilegedStep && !ctx.simulated, let notice = PromptedExecutor.notice() { print(notice) }
        let result = try TweakInstaller.executeUninstall(plan, writer: ctx.writer, restarter: ctx.restarter, safeMode: ctx.safeMode)
        if let o = result.outcome {
            for (path, url) in o.backups.sorted(by: { $0.key < $1.key }) { print("backed up \(path) to \(url.path)") }
            if let r = o.restart {
                print(r.simulated ? "dynjectd restart simulated (--root)" : "dynjectd restarted: now \(r.after.map(String.init).joined(separator: " "))")
            }
        }
        for appex in result.extensionsUnregistered { print("extension unregistered: \(appex)") }
        printLines(result.problems, prefix: "warning: ")
        if ctx.locations.isLive { republishAppleMenu(ctx.locations) }
        print("Uninstalled \(plan.name). Apps that loaded it keep it until they quit: `dw respring` relaunches them. Its settings (dynject.tweak.\(plan.tweakID)) are kept.")
    } catch {
        fail(error.localizedDescription)
    }
}

func tweakApprove(_ names: [String], _ a: TweakArguments) {
    let all = a.flags.contains("--all")
    if all == !names.isEmpty { fail("name the tweaks to approve, or --all\n\n\(tweakUsage)", 2) }
    let ctx = TweakContext(a, what: "approve tweak builds")
    do {
        var dylibs: [String]?
        if !all {
            let (list, _, _) = TweakInstaller.list(locations: ctx.locations)
            dylibs = try names.map { n in
                if n.hasPrefix("/") { return n }
                if let t = list.first(where: { $0.manifest.id == n || $0.manifest.sourcePath == n
                                               || ($0.manifest.sourcePath as NSString).lastPathComponent == n }) {
                    return t.manifest.dylib
                }
                throw TweakInstallError.refused("No installed tweak \(n) (see dw tweak list), and it isn't a dylib path.")
            }
        }
        let plan = try TweakApprovalPlan.plan(dylibs: dylibs, locations: ctx.locations)
        printLines(plan.summaryLines)
        guard !plan.changesNothing else { print("Nothing to change."); return }
        print("Edit \(ctx.locations.configPath):")
        for op in plan.configLines {
            if case let .added(l) = op { print("  + \(l)") }
            if case let .removed(l) = op { print("  - \(l)") }
        }
        print("Restart dynjectd")
        if a.dryRun { print("Dry run: nothing was changed."); return }
        if !ctx.simulated, let notice = PromptedExecutor.notice() { print(notice) }
        if let o = try plan.execute(writer: ctx.writer, restarter: ctx.restarter) {
            for (path, url) in o.backups.sorted(by: { $0.key < $1.key }) { print("backed up \(path) to \(url.path)") }
            if let r = o.restart {
                print(r.simulated ? "dynjectd restart simulated (--root)" : "dynjectd restarted: now \(r.after.map(String.init).joined(separator: " "))")
            }
        }
        let n = plan.entries.filter(\.changes).count
        let mode = DaemonApprovalMode.latest(inLogAt: ctx.logPath)
        print("Approved \(n) dylib(s). " + (mode.map { "dynjectd checks approvals (\($0.rawValue))." }
            ?? "The running dynjectd doesn't check approvals; an approval-aware one will."))
    } catch {
        fail(error.localizedDescription)
    }
}

func tweakList(_ a: TweakArguments) {
    let ctx = TweakContext(a, what: "list")
    let (tweaks, issues, unmanifested) = TweakInstaller.list(locations: ctx.locations)
    let deps = DependencyChecker(installed: tweaks.map(\.manifest),
                                 components: BuiltInComponent.installedStatus(launchAgentsDirectory: ctx.launchAgentsDirectory))
    if tweaks.isEmpty { print("No tweak manifests in \(ctx.locations.manifestSearchDirectories.joined(separator: " or ")).") }
    for t in tweaks {
        let support: String
        switch t.safeMode {
        case nil: support = "unknown (dylib unreadable)"
        case .unsupported?: support = "no (not built on DynjectHook)"
        case .perTweak?: support = "per tweak only (older DynjectHook; ignores the panic switch)"
        case .perTweakAndPanic?: support = "yes"
        }
        print("\(t.manifest.name)  \(t.manifest.id)\(t.manifest.version.map { "  v\($0)" } ?? "")")
        print("  dylib      \(t.manifest.dylib)\(t.fileExists ? "" : "  (MISSING)")")
        print("  config     \(t.policy)")
        print("  Safe Mode  \(support)")
        if t.fileExists {
            let sdk = SDKVersionChecker.shared.version(dylibAt: t.dylibFilePath).map { "DynjectHook \($0)" }
            print("  SDK        \(sdk ?? (t.safeMode?.honoursKey == true ? "DynjectHook older than \(WorkbenchInfo.sdkVersion) (rebuild)" : "none"))")
        }
        if let os = systemRangeText(t.manifest) { print("  macOS      \(os)") }
        let all = t.manifest.allDependencies
        if !all.isEmpty {
            print("  depends    " + all.map { d in "\(deps.problem(d) == nil ? "✓" : "✗") \(d)\(d.implicit ? " (bridge capabilities)" : "")" }.joined(separator: ", "))
        }
        print("  manifest   \(t.manifest.sourcePath)")
        if let o = TweakOrigin.load(TweakOrigin.path(for: t.manifest.id, in: ctx.locations.manifestsDirectory)) {
            print("  origin     \(o.summary)")
        }
    }
    if !unmanifested.isEmpty {
        print("In the config without a manifest:")
        printLines(unmanifested)
    }
    for i in issues { print("\(i.severity == .error ? "error" : "warning"): \(i.file): \(i.message)") }
}

/// "27.0 or later, tested 27.2", or nil when the manifest says nothing.
func systemRangeText(_ m: TweakManifest) -> String? {
    let parts = [m.minimumSystemVersion.map { "\($0) or later" }, m.testedSystemVersions.map { "tested \($0)" }].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
}

func newTweak(_ args: [String]) {
    let a = TweakArguments(args)
    guard a.positional.count == 1 else { print(tweakUsage); exit(a.positional.isEmpty ? 0 : 2) }
    do {
        let template = try TweakTemplate(name: a.positional[0], identifier: a.value("--id"), bundleID: a.value("--app"))
        let sdk: TweakSDKFiles?
        if let dir = a.value("--sdk") {
            sdk = TweakSDKFiles.at(URL(fileURLWithPath: (dir as NSString).expandingTildeInPath))
            if sdk == nil { fail("\(dir) doesn't hold DynjectHook.h, DynjectHook.m and DynjectTweak.h") }
        } else {
            sdk = TweakSDKFiles.locate(executable: URL(fileURLWithPath: CommandLine.arguments[0]))
            if sdk == nil {
                fail("can't find the tweak SDK next to this dw (Dynject Workbench.app/Contents/Resources/TweakSDK or the repository's TweakSDK/); pass --sdk <dir>")
            }
        }
        let dirPath = ((a.value("--dir") ?? template.name) as NSString).expandingTildeInPath
        let dir = URL(fileURLWithPath: dirPath, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true))
            .standardizedFileURL
        let files = try template.write(to: dir, sdk: sdk!)
        print("Created \(dir.path):")
        printLines(files)
        let rel = a.value("--dir") ?? template.name
        print("""

        Next:
          cd \(shellQuote(rel)) && ./build.sh
          ./build.sh test                  # checks it in a local test app, nothing installed
          dw dev --for \(template.bundleID ?? "<bundleID>")    # or the whole loop: build, test, install, relaunch, log, on every save
          dw tweak install . --for \(template.bundleID ?? "<bundleID>")
          dw respring
        """)
    } catch {
        fail(error.localizedDescription)
    }
}


/// Republishes MenuLoader's list after an install or uninstall, as Workbench would on Reload: the same manifests,
/// the same publisher, and Workbench's saved Apple-menu preferences (per-tweak "Show in Apple menu", placement).
/// Without this a tweak installed from the terminal gets no Apple-menu items until Workbench next reloads.
func republishAppleMenu(_ locations: TweakLocations) {
    let settings = MenuLoaderSettings.savedByWorkbench()
    let (manifests, _) = TweakManifestLoader.load(directories: locations.manifestSearchDirectories)
    do {
        if try MenuLoaderPublisher(store: CFPreferencesTweakBackend(), names: .production).publish(manifests, settings: settings) {
            print("apple menu: published the updated list (apps with MenuLoader update live)")
        }
    } catch {
        print("warning: apple menu not republished: \(error.localizedDescription); press Reload in Workbench")
    }
}

func tweakPack(_ folder: String, _ a: TweakArguments) {
    do {
        let out = a.value("--out") ?? FileManager.default.currentDirectoryPath
        let (path, sha) = try TweakPackage.pack(folder: folder, outputDirectory: out)
        print("Packed \(path)\n  sha256 \(sha)")
    } catch {
        fail(error.localizedDescription)
    }
}
