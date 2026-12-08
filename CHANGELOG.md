changelog
=========

newest first. for testers; the commit log has the details.


unreleased
----------

- for tweak authors: docs/publishing.md goes from `dw new` to a signed repository of your own that others
  can add, and docs/tweak-limits.md says what a tweak can and cannot do and where it can load.
  `tools/catalog/new-repository.sh` makes the repository folder (packages, index, signature, a
  `publish.sh`), ready for github pages or any https host.

- a repository can have its author's key. `dw repo add <url> --key <base64 | file>`, or the key field on
  the Repositories page, pins it; from then on that repository's index is refused unless the key signed
  it, as with the default catalog. Workbench calls it "signed by the key you added", never first-party.
  `dw repo key <url>` shows, changes or removes the key; a change needs `--yes` (a second press in
  Workbench) and drops what was checked under the old key. `tools/catalog/sign-index.swift` can now make
  a key and sign any index (docs/tweak-repositories.md, "a repository with your own key").
  note: while any repository has an added key, Workbench 0.1.34 and earlier refuse the repository store
  rather than load that repository as an unverified one. remove the key before going back.


0.1.34 (2026-12-04)
-------------------

- an engine with the build gate starts nothing on a macOS build it was not tested on. Workbench now
  says so ("paused: macOS changed", with both build names) in the sidebar, on the Daemon page and in
  `dw doctor`, instead of "did not start". the Daemon page has "Run on Build … Anyway…": after a
  warning it writes the engine's allow file for that one build, with one administrator prompt, and
  restarts. the next macOS update pauses the engine again. engines up to 0.1.0-alpha.2 have no gate.

- the install review and `dw tweak install` now say what a tweak inherits: it runs inside the apps it is
  enabled for and can do whatever they can. they name the apps Workbench knows will load it, including
  ones an earlier install or a config rule already enabled, and add a line for a browser, mail app,
  messaging app, password manager or terminal. Workbench does not check any app's permissions, and
  the text does not say it did.


0.1.33 (2026-12-04)
-------------------

- the root engine installer helper now has its own installer version and no longer compares an
  engine package's minimum Workbench version with the Workbench it was built from. a helper
  installed once and left alone had been refusing newer engines ("package requires Workbench
  0.1.18") that the app itself accepted. Workbench and `dw` still check that minimum. the helper
  on a Mac has to be replaced once with the reviewed bootstrap to get this; until then the
  install sheet and `dw engine status` say the helper is older than needed, before any
  administrator prompt.

- when dynjectd isn't running, Workbench says why where it can: stopped on request, stopped by
  macOS for not answering a launch in time, crashed, did not start, or nothing to inject (the
  config lists no dylib). it reads this from the engine's log and from crash reports macOS
  already wrote; nothing new runs. the sidebar, the Daemon page and `dw doctor` show it. an
  empty config is no longer shown in red.
- the daemon's state is rechecked when Workbench comes to the front and once a minute while it
  is in front. it is not watched in the background.


0.1.32 (2026-12-04)
-------------------

- update all. the Tweaks page has Update All… when two or more updates are ready, and
  `dw tweak update --all` (or several ids) uses the same path: every package is downloaded and checked,
  all of them are planned against one config, and they are written in one privileged step with one
  administrator prompt and one restart. `depends` are checked against the versions the batch leaves
  installed. a failure before writing installs nothing; after that nothing is rolled back and the report
  says, per package, what is in place. a tweak several repositories list is left out and named, and a
  tweak whose only newer version is in an expired index or is a prerelease that is off is listed with
  that reason instead of silently missing (docs/tweak-repositories.md, "updating several at once").
  `dw tweak update` with nothing named now prints those reasons too.
- fixed: fixture mode's stand-in for launchctl was used from two threads without a lock, which could
  crash the app's own tests (seen once, 2026-12-04). it has no part in a live install.
- release staging now runs the ui smoke test first and stops if a step fails. the smoke test gained
  steps for the tweak update path: the updates list on the Tweaks page, "Update to vX…" on a tweak's
  page, Update… on a repository row, and that a version two repositories list is left to the user.


0.1.31 (2026-12-04)
-------------------

- fixed: in 0.1.30 the sidebar no longer highlighted the selected page. the new update count on the
  Tweaks item was attached outside the row's selection tag.


0.1.30 (2026-12-03)
-------------------

- updating an installed tweak is now a visible step. the Tweaks page lists the installed tweaks a saved
  repository index has a newer version of, with an Update… button each; the tweak's own page has
  "Update to vX…" beside Uninstall, its row says "update available", and the sidebar's Tweaks item
  carries the count. every one of them opens the same download, check and install review as before.
- Check for Updates on the Tweaks page asks the saved repositories for their indexes, like Check Indexes
  on the Repositories page. nothing is checked in the background: workbench still contacts a repository
  only when you press one of those buttons.
- the Repositories page says Update… for an installed tweak with a newer version, Install… for one that
  is not installed and Review… otherwise.
- `dw tweak update` lists those updates from the saved indexes without contacting anything;
  `dw tweak update <id>...` or `--all` downloads, reviews and installs them like `dw repo install`.
  when several repositories list the same newest version nothing is picked for you: the app sends you to
  the Repositories page, and dw asks for `--from`.
- a signed index that has expired no longer offers updates until it is checked again.


0.1.29 (2026-12-03)
-------------------

- the default catalog's index is signed. Workbench and `dw repo check` fetch `index.json.sig` beside it and
  keep the index only if the first-party release key signed those bytes, the statement hasn't expired, and
  it isn't older than the one already saved (a sequence number that only goes up). a signed catalog reads
  "signed catalog" instead of "unverified"; other repositories are unchanged. this says who published the
  index, not that a tweak is safe. docs/tweak-repositories.md, "signed indexes".
- the example tweaks Spotlight Drawer, ClassicBattery, NotchPadding and OLEDFinder moved to a repository
  of their own, with their history: https://github.com/Nininunz/dynject-tweaks. TitleBadge stays as the
  sdk's example. installed copies are untouched.
- uninstalling a tweak, or turning it off for an app, also takes back the `allow:<label>` rule and the
  `dylib-override:…:deny:<label>` lines its install added for an app launchd starts under a label of its own
  (siri ai as com.apple.campo), when no other app's injection depends on them. `--keep-rules` keeps them.
- the ui smoke test rebuilds an app that is older than its sources instead of testing the old one.
- bundled SettingsLoader is 0.1.5: its build script changed, the tweak didn't.
- `dw repo install <identifier> [--version X] [--from <index-url>]` installs a
  package from a saved repository index through the normal review: the highest
  listed version, or the one named. an older version than the installed one
  also needs `--allow-downgrade`.


0.1.28 (2026-12-03)
-------------------

- `dw tweak install --respring` relaunches the running apps the tweak is
  enabled for once it is installed. without it, the install now says plainly
  that the tweak is not active yet and prints the exact `dw respring` command.
- Workbench's banner after an install says the tweak is not active yet and has
  a Relaunch Now button for the apps it is enabled for.
- `dw respring` and `dw why` know Siri AI (`com.apple.campo`): launchd runs it
  under its own label, and respring restarts it like the other system agents
  (`--system`, or name it with `--only`).
- enabling a tweak for an app launchd runs under its own label (Siri AI) adds
  `allow:<label>` itself, and keeps tweaks that are on by default out of it.
- tweak settings can have a `button` item: a press stores the time under its
  key, and the tweak acts on a value newer than the last one it handled.
  SettingsLoader 0.1.4 draws it in System Settings.
- Spotlight Drawer 0.1.17 keeps the 5–16 column setting and fits the grid to
  the active display; the recommended row asks for one app per column and
  macOS controls the height. it also loads in Siri AI, which hosts the Apps
  drawer when Siri AI is on. a "Lock window position" setting (on by default)
  stops the window being dragged, and a Reset Window Position button puts it
  back where macOS opens it. its settings apply the next time the drawer opens.


0.1.27 (2026-12-02)
-------------------

- allow Apple-menu `url:` actions only for http, https, mailto and Workbench
  links. MenuLoader 1.1.1 also rejects unsafe links in hand-edited published lists.
- correct bundled tweak versions for changes already made: Inspector 0.2.0,
  ClassicBattery 0.2.0 and SettingsLoader 0.1.1.
- check bundled tweak version bumps against the last release tag in CI.


0.1.26 (2026-12-01)
-------------------

- recheck a skipped agent refresh before warning: another Workbench launch may
  have finished updating and restarting that agent in the meantime.


0.1.25 (2026-12-01)
-------------------

- keep long tweak choices inside their settings card by using a menu, and make
  the Tweaks header and action bar fit narrower windows. remove the detached
  saved-value dot from setting rows.


0.1.24 (2026-12-01)
-------------------

- when the installed app starts after an update, it refreshes the separate `dw`
  copies used by running Safe Mode and Bridge agents and restarts those agents.
  Absent, stopped, or customized agents stay untouched. A disposable VM
  confirmed both binaries changed and both agents restarted.


0.1.23 (2026-12-01)
-------------------

- put the workbench update command in the app-info menu group with About. in
  0.1.22, replacing that group hid the command and its shortcut. a disposable
  vm showed the fixed menu and sparkle completed a check against the public
  signed feed using the final notarized 0.1.23 archive.


0.1.22 (2026-11-30)
-------------------

- workbench now includes a manual sparkle update path when a release feed and
  public key are supplied at build time. a disposable vm completed a signed
  0.1.21 to 0.1.22 app update.
- a separate workbench signing key is stored in the login Keychain. the release
  workflow stages a signed archive and appcast, with an empty signed feed until
  a public release asset has been verified. a production-key signed update
  completed in the disposable vm. the final Developer ID signed, notarized,
  stapled archive also updated and relaunched in a fresh disposable vm;
  gatekeeper accepted the installed app.
- known issue: the manual update command is missing from the released app menu.
  moving from 0.1.22 to 0.1.23 requires a manual app install.


0.1.21 (2026-11-30)
-------------------

- repositories has its own sidebar page for saved sources, index checks,
  packages and update candidates. review opens the existing tweak install flow.


0.1.20 (2026-11-30)
-------------------

- repository subscriptions now preserve edits made by another Workbench or
  `dw` process. a completed check does not restore a repository removed while
  its index was downloading.
- the Title Badge example catalog at `nininunz.github.io/dynject/` is a
  removable default source. Workbench fetches it only when asked to check
  indexes, and every package still needs install review.


0.1.19 (2026-11-30)
-------------------

- the Tweaks page now has a Repositories browser for adding HTTPS catalogs,
  checking indexes, seeing update candidates, and opening a selected package
  in the normal install review. catalogs never install anything automatically.
- a selected repository package can be downloaded into the normal tweak
  install review after exact size, SHA-256, identifier, and version checks.
  the review shows catalog differences and records the two source URLs.
- `dw repo add`, `list`, `check`, `prerelease`, and `remove` manage saved HTTPS
  catalog URLs. explicit checks show unverified update candidates; failed
  fetches retain the last good snapshot. no package download or install occurs.
- `dw repo inspect <https-index-url | local-json-file>` gives a read-only
  preview of a bounded, untrusted tweak catalog. it saves no repository and
  downloads or installs no tweak. the v1 format is in
  `docs/tweak-repositories.md`.


0.1.18 (2026-11-30, source tag public; installed locally)
-------------------------------------

- workbench's daemon page now shows whether the engine has a signed, matching
  release receipt. it can review a local signed engine package or check the
  first-party GitHub releases and download a compatible one for review.
- an engine install needs a separate administrator action. workbench checks the
  signed package and current engine again immediately before asking, and the
  fixed root helper repeats those checks, keeps a rollback backup, and verifies
  the restarted daemon. modified or unmanaged engines need explicit migration
  approval. an app update never installs an engine by itself.
- `dw engine status`, `check`, `plan`, and `install` offer the same signed-release
  workflow in the terminal. the release key is pinned in workbench; engine
  packages are separate from workbench releases and from tweak repositories.


0.1.17 (2026-11-29)
-------------------

- an approval covers a tweak's own file, not other libraries it links. the engine now refuses an
  approved tweak that links anything outside the system (`@rpath/…`, `/usr/local/…`), and
  workbench says so first: the install review and `dw doctor` warn about such a dylib, and
  `dw why` names the library. tweaks built with the sdk link only system libraries.


0.1.16 (2026-11-26)
-------------------

- safari: with the revised engine, workbench expects tweaks in apps that run from a cryptex
  (safari's real location) the way that engine injects them. before, `dw respring` and doctor
  called the tweaks it loads there "unwanted". safari only takes a tweak where macos library
  validation is switched off; elsewhere it drops the dylib without a word.


0.1.15 (2026-11-25)
-------------------

- the revised engine's rules gained four more cases, matching the current engine build: a deny rule wins
  over an allow rule on the service name too, an empty rule or pattern and an over-long line are
  ignored, and an unknown `dylib-approval` value enforces.


0.1.14 (2026-11-25)
-------------------

- workbench now models two engines and picks the one that is installed. it tells them apart by the
  loader's last start line in dynjectd.log (the revised loader says "amfid hook removed").
  `dw doctor` says so when it is the revised one. with the stock engine nothing changes.
- for the revised engine (the hardening and launch/config pull requests against dynject):
  - `dw why`, the apps list and the install plan know that a dylib needs the service name and the
    app's own bundle identifier to allow it, and say which of the two refused.
  - a system-daemon name counts only as a whole word of the service name, so an app such as
    thunderbird is no longer shown as skipped for containing "bird".
  - `ui_apps` and `skip_helpers` take yes/no/true/false/on/off/1/0; the validator warns about any
    other value instead of calling it "enabled".
  - an override above its `dylib:` line is no longer flagged: that engine reads it.
  - `dw doctor` shows the config problems dynjectd itself reported when it last started.
- the daemon's approval mode is read only from lines dynjectd wrote about itself. a launchd label
  that contained "dynjectd: approval: enforce" could make workbench show enforce.

0.1.13 (2026-11-25)
-------------------

- double-clicking a `.dwtweak` in finder opens workbench's install review for it: workbench is
  the package type's owner. the type isn't marked as a zip, so safari doesn't unzip a downloaded
  one on its own.
- dropping a `.dwtweak`, a built tweak folder or a manifest on the tweaks page opens its review.
- leftover unpacked packages (after a crash or force quit) are cleared at launch.


0.1.12 (2026-11-25)
-------------------

- respring tries a failed reopen once more after 1.5 s. notes once refused to reopen ("a
  miscellaneous error occurred") right after quitting, and opened fine a moment later. the
  result says when the second try was the one that worked.
- the tweak sdk keeps its own version: it moves only when the sdk changes. it stays 0.1.11 here,
  so tweaks built with 0.1.11 aren't told to rebuild.


0.1.11 (2026-11-25)
-------------------

- tweak packages (docs/packages.md): `dw tweak pack <folder>` makes a `.dwtweak`, and
  `dw tweak install <file>.dwtweak` installs one. the zip is checked before anything is
  unpacked; the review shows the package's sha256, where it was downloaded from, what the
  manifest claims and what else the tweak can do. a package's `applyCommand` and a signer
  change are refused unless allowed. `dw tweak list` says which package a tweak came from.
- tweaks page: **install tweak…** takes a `.dwtweak` too, with a checkbox for each refusal it
  can override, and a "from a package" badge in the tweak's header.
- the install review names the package for its dylib instead of the folder it was unpacked into.
- the tweak sdk is 0.1.11 only to match; it hasn't changed since 0.1.9.


0.1.10 (2026-11-25)
-------------------

- install approval, workbench side (docs/install-approval.md): `dw tweak install` and the tweaks
  page write a `dylib-sha256` line approving the exact build they install, in the same
  privileged step; uninstall removes it. `dw tweak approve <tweak>... | --all` approves dylibs
  installed before. the stock dynjectd ignores these lines; an approval-aware one (fork branch
  approval-audit) logs or skips a dylib without a matching one.
- a rebuilt tweak's reinstall now restarts dynjectd (its approval line changes).
- `dw doctor` checks each dylib against its approval, as a warning or a problem depending on
  what the running dynjectd does with approvals. the config validator knows the new keys.
- `dw why` has an approval step: approved, no approval, or the file isn't the approved build, and
  whether the running dynjectd skips it (enforce), only logs it (audit) or doesn't check.
- doctor and `dw why` find dynjectd's approval mode however far back in its log the daemon started
  (they read only the last 200 KB before, which a day of launches pushes past).
- doctor's crash lines say when no tweak code was on the crashing thread, or which tweak is further
  down it, and show a frame in a stripped image as an offset instead of a far-off symbol.
- the install review (`dw tweak install` and the sheet) says who signed the build: a team id,
  ad-hoc or unsigned, and warns when the signer differs from the installed build's.
- tweaks page: **approve all…** (the same as `dw tweak approve --all`, reviewed first) and an
  approval badge in each tweak's header.
- the tweak sdk is 0.1.10 only to match; it hasn't changed since 0.1.9.


0.1.9 (2026-11-24)
------------------

- `dw respring` and the Respring sheet leave out an app another running app started (ChatGPT
  Computer Use, which ChatGPT starts): it inherits that app's tweaks, so it showed as pending
  with tweaks a relaunch of its own can't remove, and quitting ChatGPT took it down mid-run.
  they say which app started it.
- respring checks every app it reopened once more at the end: one that quit again right after
  its reopen (ChatGPT did) is opened again, and reported if it quits again too.
- `dw respring --force`: an app still running after the timeout (Ollama ignores a polite quit)
  is force quit and relaunched instead of skipped. its unsaved changes are lost. in the
  Respring sheet: **Then force quit**, next to the quit timeout.
- scripts/respring-e2e.sh builds again (its driver missed a progress case).


0.1.8 (2026-11-24)
------------------

- `dw hooks` lists function hooks (`DHHookFunction`): address, symbol, active, whether it went on
  top of another, group; and warns when two tweaks hook the same function. needs tweaks built
  with this sdk. checked end to end in Tests/HooksHost (two tweaks on one function) and
  Tests/InlineHost.
- `dw doctor` has an inline hooks section: from the installed tweaks' log lines of the last 24
  hours, a process that couldn't run code it changed (a problem: this mac can't do inline
  hooks there), functions that couldn't be hooked (warnings), and how many hooks went in.
- `dw why` says loginwindow can't be reached (dynjectd never sees it start) instead of "it should
  load at the next launch".


0.1.7 (2026-11-24)
------------------

- fewer password prompts. the first privileged step opens an approval window: a small root
  server, started by that one prompt, does the steps installing tweaks needs (write
  dynjectd.conf, install or remove a dylib in /opt/dynject/lib/tweaks, restart dynjectd) for
  dw and workbench without asking again until it's idle for 5 minutes (at most an hour).
  anything else still asks. `dw auth status`, `dw auth end`; `DW_NO_AUTH_WINDOW=1` turns it
  off. while it's open, programs running as you can ask it for those steps too.
- `dw tweak install` takes several folders: one password for all of them.
- Examples/ClassicBattery: the code for the lock screen. loginwindow draws it with BatteryUIKit,
  which still has the older battery (outline, fill inside); in loginwindow the tweak turns its
  "Modern Style" parameter off. checked in the test host through LoginUIKit (31 checks). it doesn't
  show yet: dynject never injects loginwindow (KNOWN-ISSUES.md).


0.1.6 (2026-11-24)
------------------

- SettingsLoader (Tweaks/SettingsLoader): preferenceloader for system settings. every installed
  tweak with settings gets a native page under tweaks, at the bottom of the sidebar, drawn from
  its manifest with workbench's controls and saved the way workbench saves. system settings' own
  header works on them: the title, and back and forward through its history, the same as on
  apple's panes. it runs inside system settings: a stub settings extension (registered by `dw tweak
  install`, below) gives the sidebar entry, and the page is shown in place of that extension, which
  never starts.
- manifest key `extensionsApp`: an app in the tweak's folder whose app extensions it needs. `dw tweak
  install` copies it into workbench's Extensions folder and registers them with pluginkit; uninstall
  unregisters them and deletes it. SettingsLoader names its stub app, so installing it is one command.
- Workbench's settings controls moved to a `DynjectSettingsUI` target, shared with SettingsLoader.
- new example: Examples/ClassicBattery, the menu bar battery as in older macOS (the percentage
  beside a thin-outline battery whose fill shows the level; bolt, plug, red, yellow). it runs in
  ControlCenter and replaces the battery scene's view, so MenuBarAgent lays it out like any item
  and its width follows the number; clicks and the menu stay macOS's own. `./build.sh test` draws
  every state in dark and light and checks the pixels (26 checks, in `scripts/test-all.sh`). settings,
  live: enabled, classic or apple's battery (macOS's, with the number before it), show percentage,
  text size (12 points by default).
- `DHHookFunction`: inline function hooks in the tweak sdk, like `MSHookFunction`. the function's
  first 16 bytes jump away, so every call is caught, inside one image, between system libraries,
  and in apple's own apps (calculator); c, c++ and swift functions by address.
  arm64 and arm64e; groups switch it off without patching again; hooks chain. it needs a process
  that may run code it changed, which a mac set up for dynject is (tested on macos 27.2);
  elsewhere it returns NULL and changes nothing. checked by `Tests/InlineHost/run.sh` (also in
  `scripts/test-all.sh`).
- `dw tweak install --also <bundleID>`: accepts a config edit that also reaches another app.
  dynjectd matches service names by substring, so enabling a tweak for `com.apple.controlcenter`
  also reaches `com.apple.controlcenter.PreloginSystemBannerRenderer`; install refused that before,
  with no way around it but Workbench. the refusal now names each app with its bundle ID and the
  `--also` options that accept it, and the plan notes every app accepted. a tweak whose `DH_CTOR`
  lists only the apps you named stays out of the others anyway.
- `dw respring --system`: also restarts macOS's UI agents tweaks go into (the Dock, Control Center,
  MenuBarAgent, SystemUIServer, Notification Center), or name one with `--only`. they're sent
  SIGTERM and launchd starts them again; respring never opens them (that would make a second copy)
  and checks the new process's tweaks like any app's. bundle IDs after `--only`/`--include` match
  in any case.


0.1.5 (2026-11-23)
------------------

- crashes in tweaks name the source line and the hook: Safe Mode, `dw doctor` and Workbench show
  `libX.dylib: CHExplode (ch.m:11), under its hook of -[CHTarget value]`. builds use `-g`
  (every bundled build.sh and `dw new`'s template), `dw tweak install` keeps each build's dSYM
  (`~/Library/Application Support/Dynject Workbench/Symbols`, the newest 10 per dylib), and Safe
  Mode looks the line up with `atos` when the report lacks it. DynjectHook logs which method each
  hook replacement stands for (`dynject.hooks:map`), so tweaks need a rebuild for the hook part.
- `dw safemode explain <report.ips>`: what Safe Mode makes of one crash report.
- `dw eval <app> <path>`: reads a value in a running app through Inspector, background apps too
  (`dw eval MenuBarAgent NSScreen.mainScreen.frame`). reads only: each step is a declared property,
  an index, a dictionary key or @count/@keys/@class, never another method. the answer is logged at
  debug level, so app data stays out of the log store. reinstall Inspector to use it.
- `dw respring` and Workbench's Respring also relaunch menu bar apps (TokenTracker, Alfred…), which
  it didn't see before; macOS's own (ControlCenter, MenuBarAgent) and helper apps inside other apps
  are still left alone.


0.1.4 (2026-11-23)
------------------

- examples/NotchPadding: keeps the menu bar's contents a set distance from the notch (40 points
  each side by default, live setting). it loads into MenuBarAgent, which lays out the whole menu
  bar around `-[NSScreen _notchFrame]`, and widens that notch: app menus that don't fit move past
  it, status icons that don't fit go into the «. `./build.sh demo` crowds the menu bar to show it;
  `./build.sh sweep` steps that demo through icon and menu counts at several paddings and checks
  MenuBarAgent's own frames (`dw inspect --tree`) never enter the padded notch.
- `dw tweak install --for` / `dw enable` for an app launchd starts under its own label (MenuBarAgent:
  `com.apple.MenuBarAgent`) add `allow:<executable>` so dynjectd's xpc filter lets it through, and
  `dw why` knows the labels of MenuBarAgent and ControlCenter.
- `dw why` finds background apps (ControlCenter, menu bar apps) among the running ones.
- `dw inspect <app>`: drives Inspector in a running app from the terminal, including background
  apps (ControlCenter, the Dock) the hotkey can't reach: open the panel on the app (its windows,
  menu bar), `--pick`, `--stop`, and `--tree` to print its windows and views without ui: status
  items by autosave name and the window each shows, FrontBoard scenes and their settings (where
  ControlCenter draws its menu bar items), accessibility identifiers and labels. `--props` adds
  every property the windows' own classes declare. KVO's hidden subclasses, Swift classes'
  included, show as the class they observe. reinstall Inspector to use it.
- inspector: menus. inspect the menu bar and walk its items and submenus, or pick any menu item
  (menu bar, context menu, or its shortcut) and it opens instead of running. for an item: its
  shortcut, action, target, where the action goes now (`sent to`: its target, or what the
  responder chain resolves), and the method that `runs`, which opens that class's methods or
  traces it. picking hooks `sendAction:to:from:` only while picking.


0.1.3 (2026-11-21)
------------------

- `dw hooks <app>`: what the tweaks in a running app have hooked, per tweak: each method hook's
  state (installed, buried beneath another, restored by a group, pending), whether it's on top,
  its group, and import hooks with their call sites. warns when two tweaks hook one method; lists
  loaded tweak dylibs that didn't answer and why. `--scan` adds methods of other images' classes
  implemented in tweak dylibs (hooks made without DynjectHook). DynjectHook answers a darwin
  notification for its pid by logging the list (`dynject.hooks`), so tweaks need a rebuild.
- `dw dev [folder] [--for <bundleID>]`: the tweak loop. builds, runs the test host, installs
  (skipped when the dylib didn't change), relaunches the apps its `DH_CTOR` lists (or `--for`),
  and shows its log; then watches the folder and does it again on every save. a failed build or
  test installs nothing and shows the errors or the failed checks. `--once` for one round.
- inspector: method tracer. select a method, press trace: every call is logged with receiver,
  arguments, return value, duration and thread (`dw log local.dynject.inspector`), nested
  calls indented, exceptions logged and passed on, 40 lines per method per second. trace all
  methods of a class, stop all, optional backtraces. built on message forwarding and
  DynjectHook groups, so stopping restores the method.


0.1.2 (2026-11-21)
------------------

- `dw why <tweak> <app>`: why a tweak does or doesn't load into an app. every check in the order
  it happens (dynjectd, the config's service and process gates and dylib rule, dyld's
  architecture and signature, the tweak's target apps, safe mode, its macos minimum), then the
  running app and the tweak's last log line about it. names the first check that stops it and
  the command that fixes it; read-only. `--json`, `--no-log`, `--minutes N`.
- `dw new` makes a test host too: `./build.sh test` builds a test copy of the tweak (its own
  tweak id, so the test never touches your settings) and `testhost/`, a small accessory app that
  checks what the tweak does with it injected, natively and under rosetta. `scripts/test-all.sh`
  runs a generated one (`template-host`).
- DynjectHook: `DHHookImport` hooks c and swift functions by rewriting the import pointers of the
  app's executable, its frameworks and later-loaded images (signed `__auth_got` entries on arm64e).
  groups, chaining with other tweaks, `DH_CALL_IMPORT_ORIG`. calls inside the shared cache and
  inside one image aren't reached. `Tests/ImportHost` runs it in arm64e, arm64 and x86_64 processes.
  third-party apps only: a live check in calculator showed macos keeps the imports of its own apps
  read-only after launch (`KERN_PROTECTION_FAILURE`); that's logged, nothing is patched there.
- `DH_CTOR` compiles in its tweak id and target apps (`dynject.ctor:` marker) so `dw why` can
  read them. rebuild tweaks to get it; older builds show the targets as unknown.


0.1.1 (2026-11-20)
------------------

- `scripts/test-all.sh`: every test that leaves the live system alone, one summary. unit
  tests, the app, each bundled tweak's build and test host, and a fresh `dw new` tweak taken
  through build, install, list and uninstall in a fake root. `--quick`, `--all` (adds the e2e
  scripts and the ui smoke test), `--stop`.
- `dw tweak uninstall` (and workbench's uninstall): an `allow:<executable>` rule that only let the
  tweak's apps through goes with it, so install then uninstall leaves the config as it was.
  `--keep-rules` keeps it; a rule other tweaks still reach an app through stays, and the plan names
  them; rules that change nothing are left alone.
- `tools/bench/launch`: times an app's launch with no tweaks, each installed tweak alone and all of them,
  without touching the config. result: no measurable cost to the first window; the ~23 ms they add
  before main() is the shift-key check opening the window server connection appkit opens anyway.
- `dw doctor`: one line per crash, naming the tweak it happened in apart from the ones that were only
  loaded; a deleted report isn't offered as the fix.
- safe mode passed a live crash test (docs/safe-mode.md#live-test): crash in a tweak, disabled at
  once in that app only, skipped on relaunch, re-enable, panic switch.
- ci: github actions runs `scripts/test-all.sh` on every push to main and every pull
  request (macos 27, xcode 27). the `--all` extras stay local.
- `dw doctor`: a read-only health check. engine binaries and launchdaemon, one dynjectd
  running, recent log errors, sip, config diagnostics, every dylib (arm64e, signature),
  manifests, safe mode support, each tweak's macos range, depends, version format and the
  dynjecthook it was built with, the watcher and bridge agents (running, stale dw copy,
  token), the apple-menu list, apps out of date, safe mode entries and crashes, the
  workbench version. `✓ ! ✗`, a fix under each problem, `--json`, `--quiet`, exit 1 on ✗.
- `dw doctor --apis`: after a macos update, checks the private classes, methods, functions
  and strings each installed tweak declares in its manifest's new `requires` key, plus the
  bridge's spi. MenuLoader and OLEDFinder declare theirs. docs/tweak-format.md#requirements.
- bridge: tweaks in sandboxed apps can ask a background agent (`dw bridge serve`,
  workbench -> bridge) to set their own settings, post their own notifications, open
  declared kinds of links or write the clipboard. declared per tweak in the manifest
  (`bridge`), allowed only inside apps the config injects the tweak into, rate-limited
  and logged. sdk: `DynjectBridge.h`. docs/bridge.md.
- Inspector: a flex-style in-app inspector tweak. hold ⌃⌥⌘ in an app it's enabled for,
  point at a view (L: a layer, swiftui and liquid glass layers included), click: class,
  image, superclass chain, hierarchy, safe properties (others on click), methods with
  readable signatures, ivars, a runtime class search. copy hook writes a DynjectHook
  skeleton with exact types. read-only. Tweaks/Inspector.
- tweak versions: manifests' `version` is semver now (others get a warning). install
  says "installed X → new Y", lets upgrades and rebuilds through and refuses a
  downgrade unless you ask (`--allow-downgrade`, a checkbox in workbench).
- macos limits: `minimumSystemVersion` (install refuses below it, `--force`),
  `testedSystemVersions` (warns outside it). `DH_REQUIRE_SYSTEM("27.0")` checks the
  same at load time. MenuLoader, Inspector and OLEDFinder need 27.0, tested on 27.2.
- `depends`: other tweaks (with a minimum version), the bridge or the safe mode
  watcher. install refuses while one is missing and says what to run; uninstall
  refuses to pull one out from under another tweak (`--force`).
- the sdk stamps its version into every dylib (`DH_SDK_VERSION`, "dynject.sdk:0.1.0").
  the tweak page and `dw tweak list` show it with the version, macos range and
  dependencies (✓/✗).


0.1.0 (2026-11-19)
------------------

first alpha. build from source with `./scripts/bootstrap.sh`.

- workbench: which apps each dylib applies to and why, per-app switches with minimal
  config edits, raw config editor with diagnostics, plist editor, safe single-daemon
  restart. every protected write is backed up and needs one password.
- tweak settings: manifests (`*.workbench.plist`) give a tweak a native settings page;
  changes apply live, per-app overrides, settings readable from sandboxed apps.
- DynjectHook: objective-c hooking library compiled into tweaks. hook classes with
  `DH_ORIG`, groups that switch hooks off at runtime, `DH_CTOR` with a bundle filter.
- MenuLoader: tweaks declare apple-menu items in their manifest; each chooses its own
  submenu or the shared "tweaks" entry. workbench adds a "dynject" group (respring,
  safe mode, open workbench).
- safe mode: a crash watcher switches a tweak off for the app it crashes, no password.
  panic switch, re-enable, shift-at-launch bypass.
- respring: relaunch running apps whose tweaks are out of date, gracefully, skipping
  anything that won't quit.
- dw: `tweak install/uninstall/list`, `new`, `enable/disable`, `respring`, `safemode`,
  `config apply`, `log`.
- examples: TitleBadge (every kind of setting) and OLEDFinder (pure black finder
  browser windows with the stock glass titlebar, no settings, offline screenshot test:
  `Examples/OLEDFinder/build.sh test`).

see KNOWN-ISSUES.md before you install anything.
