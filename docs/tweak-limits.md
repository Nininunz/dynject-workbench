# what a tweak may and may not do

for someone deciding whether an idea can be a tweak, and for someone
deciding whether to install one. short on purpose; the references say more.

## what a tweak is

one dylib and a manifest. the engine loads the dylib into an app when the
app starts, if the user enabled it for that app and approved that exact
file. from then on it is code inside that app: it can hook the app's
objective-c methods and c functions, draw, read what the app reads, and do
what the app is allowed to do.

that last part is the whole security story and nothing softens it. a tweak
in a browser can read every page and password field. a tweak in an app with
camera, microphone or full disk access has those. the install review, the
approval and a signed repository make sure the user gets the build they
looked at, from the key they chose. none of them makes a tweak safe.

## a tweak is self-contained

- it links system libraries and frameworks only. the engine refuses a dylib
  that links anything else, so there is no helper framework to ship beside
  it and no library shared between tweaks.
- shared code comes from the sdk (`DynjectHook`, `DynjectTweak`,
  `DynjectBridge`), which is compiled into each tweak. `dw new` copies it
  into the folder. two tweaks with the same sdk code do not collide.
- `depends` in the manifest can name Workbench's own components (`bridge`,
  `safemode`) and other tweaks by id. it orders and checks installs. it does
  not let one tweak call into another.
- one dylib per tweak. the package carries the manifest, the dylib, an
  optional extensions app, a readme and a licence. there is no supported way
  yet to ship images, sounds, fonts or strings as files: compile them in or
  draw in code.
- nothing is exported. `build.sh` fails if the dylib exports a symbol.

## where a tweak can load

| target | reached |
|---|---|
| an app or agent started through launchd, whose label passes the filter or an allow rule | yes, if the user's rules and approval pass and dyld accepts the dylib |
| a process not started through launchd: terminal tools, children an app spawns itself | no |
| a system daemon the built-in exclusion matches | no; an allow rule cannot override it |
| an app that enforces library validation | only on a mac where the machine-wide setting is off |
| a launch the engine could not handle in time | no; that launch runs without tweaks |
| anything started before the daemon was ready | no, until it is restarted |
| `loginwindow`, system extensions and drivers | unknown; never observed |
| the kernel | no |
| files on the system volume | no. it is sealed and read-only; a tweak changes behaviour in memory |

a tweak takes effect only at launch. nothing changes in a running app until
it is restarted (`dw respring`).

## what hooks can and cannot catch

- objective-c methods: yes, including private classes, as long as they
  exist. they change between macos releases; declare them in `requires` and
  fail quietly when one is missing.
- swift: only methods reached through `objc_msgSend` (`@objc`, called
  dynamically). a swift function can be hooked inline once its address is
  known, and there is no helper that finds one.
- c functions: import hooks catch calls that go through an import pointer;
  they fail in apple's own apps. inline hooks are apple silicon only.
- a hook cannot be removed, only switched off through its group. bind the
  group to an `enabled` setting so off means off.

details and the reasons are in [hooking.md](hooking.md).

## what the manifest can ask of Workbench

- settings: `switch`, `slider`, `number`, `color`, `choice`, `text`,
  `appList` and `button`. no custom settings interface, no lists of
  structured rows.
- apple menu items through MenuLoader, with actions that open a link, run a
  shortcut or post a notification.
- the bridge, for apps whose sandbox stops the tweak doing something
  itself. four actions, each only if the manifest declares it and the user
  set the tweak up for that app: `settings.set` (its own settings),
  `notify`, `open:<scheme>` and `pasteboard.write`. no file reads and no
  call from one tweak to another. see [bridge.md](bridge.md).

a sandboxed app can read a tweak's settings and cannot write them; use the
bridge or post a notification.

## what a repository index can say

a name, a summary, a version, an address, a hash and a size for each
package. it cannot name a command, a local path, a target app, an approval
mode, a key or an install option. everything that decides what gets
installed comes from the package's manifest and the user's choices in the
review.

## manners

several tweaks end up in one app, written by people who never talked to each
other. prefix every class and category method, give the constructor a bundle
filter, do nothing slow at load, log quietly under your own id. the list is
under "conventions" in [TWEAKS.md](../TWEAKS.md).

## not planned

the project's own tools will not weaken macos security settings to reach
more processes, and a tweak should not ask its users to.
