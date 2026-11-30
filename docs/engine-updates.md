# engine updates (milestone 1 contract)

status: design only. workbench 0.1.17 detects an installed engine but does not
download, install or update one. the producer's proposed v1 format is in
`Nininunz/dynject/docs/engine-release-v1.md`. implement and test both sides of
that contract before adding an Install or Update button.

## what workbench will do

`Nininunz/dynject` GitHub releases are the sole built-in engine source. the
user may also select the same three release files locally. engine updates do
not depend on a tweak repository or on the Workbench release cycle. the app
pins one first-party Ed25519 public key, uses GitHub only to discover release
candidates, and verifies the signed manifest and archive before offering an
install plan. a signing-key change needs a Workbench release until a reviewed
rotation protocol exists.

the app uses its existing `SemanticVersion` parser for engine and minimum
Workbench versions. candidate compatibility checks the exact macOS build and
arm64e binary architecture. `dw doctor` can keep its current stock/revised
engine behavior check; release identity comes from the signed installed receipt
and actual file hashes, not the log. the current installation has no receipt,
so the first plan must call it `unmanaged` and show the current binary and
config hashes before asking to replace anything.

the read-only commands planned for milestone 3 are `dw engine check` (fetch and
verify release metadata) and `dw engine plan <version-or-local-package>`
(compare with the installed state). both run without administrator rights or
changes to `/opt/dynject`. the GUI uses the same core operations. only a later
one-shot privileged installer can write only the allowlisted engine files,
license, example config for a fresh install, and signed receipt. it has a fixed path
allowlist and independently verifies the signature against its pinned key; it
does not reuse the five-minute tweak
installation session. no installer may change SIP or library validation.

the installer must stage root-owned copies, back up existing engine files and
receipt, and preserve the live config and tweaks. after restart it verifies one
daemon, the expected startup lines, the preserved config hash on upgrade (or
the new config's hash on first install), and amfid's original
entry. any failure restores the old files and receipt, restarts the old engine,
and reports whether rollback itself passed.

automatic checks may notify about a compatible version. installation always
requires an explicit review and administrator authorization. `modified` and
`unmanaged` states need a separate migration/repair review. the updater never
quietly changes the engine when Workbench itself is updated.
the result of `dw engine check` is the newest compatible signed release it
found, with its check time; it is not proof that no newer release exists.

## audit of the contract before implementation

- the signed manifest is also the receipt. this removes a second version file
  that could disagree with the binaries.
- only fixed paths and file names are permitted. a signed package cannot choose
  arbitrary root destinations or run scripts.
- Workbench can verify a package without root, but the root installer must
  recheck it after copying bytes into root-owned staging. the existing tweak
  helper is deliberately too narrow for engine replacement.
- GitHub release discovery does not give freshness. v1 makes no freshness
  claim and will not perform unattended updates. a future general repo format
  needs a separate freshness and key-rotation review.
- `sourceCommit` is signed publisher metadata, not independent proof of how the
  binaries were built. reproducible builds or provenance attestations are a
  separate release-workflow decision.
- a pinned engine key protects the update package from a compromised download
  location, not from a compromised Workbench build. distributing an authenticated
  Workbench build is a separate release requirement.
- the current custom engine is `unmanaged` by this definition. its first
  managed update is a migration, with the same backup and rollback gate as an
  ordinary upgrade.

alternatives considered for this first-party, user-approved updater:

- GitHub HTTPS and a checksum file alone are simpler, but a compromised release
  account could change both the archive and its checksum. the offline release
  key makes that change fail verification.
- a complete TUF repository protects against freeze attacks and supports key
  rotation, but also needs maintained root, timestamp, snapshot and targets
  metadata. that is useful for unattended updates or many publishers; it would
  add a second release system before the first engine installer works. v1's
  discovery limit is explicit and the user must approve every install.
- bundling the engine in Workbench would tie engine releases to app releases.
  an independent signed engine package keeps them separate.
- a separate installed-version file would duplicate the signed manifest. the
  receipt stores the signed bytes and checks the actual installed files.
