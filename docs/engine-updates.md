# engine updates

status: the v1 contract and local release producer are built. Workbench source now has
read-only signature, manifest, ZIP, and installed-receipt verification, plus
`dw engine status`, `check`, and `plan`. the first-party release public key is
pinned, with SHA-256 fingerprint
`1bfdef7ac53f10fbba710dc4e41d2177fd60814c53918ed88caf8ddf405e5dba`.
its private half is in the owner's encrypted login Keychain, outside the repos.
Workbench 0.1.18 is installed locally with this updater. its source tag is
public; no app binary has been distributed. the producer format is in
`Nininunz/dynject/docs/engine-release-v1.md`.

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
and actual file hashes, not the log. before the first managed migration, the
host lacked a receipt and `amfid_state`, so its plan reported `modified` under
v1's missing-component rule and showed the current binary and config hashes.

the read-only commands for milestone 3 are `dw engine check` (fetch and
verify release metadata), `dw engine status` (verify the installed receipt),
and `dw engine plan <local-assets-directory>` (verify a local package and
compare with the installed state). they run without administrator rights or
changes to `/opt/dynject`. the app uses the same core operations. the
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

## after a macos update: the build gate

an engine release is built for one macos build, and its loader starts nothing
on another (the engine's docs/architecture.md, section 9). workbench reads the
loader's `PAUSED` line from the engine log and shows "paused: macOS changed"
with both build names in the sidebar, on the daemon page and in `dw doctor`.
it is not shown as a failure. the route out is an engine release for the new
build, through the engine updates box as usual.

the daemon page also offers "run on build … anyway…". after a warning that
names what is untested, workbench writes the running build's name to
`/opt/dynject/etc/allow-build` through the same privileged step as a config
save (one administrator prompt, root-owned, mode 0644) and restarts dynject.
the loader accepts the file only for the exact build it names, so the next
macos update pauses the engine again. workbench never writes the file on its
own, and has no control to remove it: delete it by hand to undo. `dw` has no
command for it.

## milestone 3 audit

the verifier checks duplicate JSON keys, the exact schema, Ed25519 signature,
platform and Workbench compatibility, archive hash and strict ZIP records, and
every extracted file hash. installed identity comes from a signed receipt and
four installed file hashes. tests use a throwaway key and temporary paths;
they cover tampering, duplicate keys, bad ZIP headers, extra entries, release
selection, and all installed-state transitions. the first-party public key is
now pinned. the first signed engine prerelease is public, and read-only live
GitHub discovery found it on the tested host.
one Keychain-signed local archive from the producer passed Workbench's full
read-only package verification and `dw engine plan`; altering its manifest
failed signature verification. the host migrated through the reviewed installer
to managed engine `0.1.0-alpha.1`; `dw engine status` now confirms the signed
receipt and installed file hashes match. the repeatable staged review passed
from clean engine and Workbench commits. a
password-protected backup of the Keychain release key was created in Documents
and checked for its v1 format and 0600 permissions. the backup tool decrypts
the file immediately after writing to verify it matches the pinned public key.
there is no Time Machine destination or external volume configured, so an
off-Mac copy is still needed before publishing a release.

the VM installer, journal and rollback tests are described in
[engine-installer-vm.md](engine-installer-vm.md). a separate host helper and
one-shot `dw engine install` request are described in
[engine-installer-host.md](engine-installer-host.md). the reviewed host helper
is installed on the Mac. the signed `0.1.0-alpha.1` candidate and pre-install
host plan are under `notes/engine-release-review-2026-11-30-alpha1/`. after
separate live authorization, the first managed engine migration succeeded.
`dw engine status`
reports the installed signed receipt and file hashes match. the daemon, loader,
plist, and live config hashes remained the same. the new `dw` command is
installed with Workbench 0.1.18; its source tag is public, but no app binary
has been distributed.

## app integration audit

the daemon page in development source now shows the installed receipt state and
accepts a local folder of three signed engine assets. it verifies the complete
package before showing its plan, manifest hash, current installation fingerprint,
and current file hashes. a modified or unmanaged installation requires an
explicit migration toggle. immediately before one-shot administrator
authorization, the app verifies the package and current fingerprint again; the
root helper makes the same checks independently. a successful install is shown
only after the signed receipt and installed file hashes match. fixture and
preview launches cannot request a live engine install.

this first app step uses the existing core verifier and helper, so the local
package path is reviewable without a repository or download path. it is not
installed in the released Workbench app yet.

the development app built, and its fixture UI smoke test passed 109 of 109
checks. that test now creates its own Brutalium fixture dylib instead of
depending on a live tweak path; the previous run failed when that live path was
absent. the smoke test confirmed the engine update panel was disabled and that
the live config, daemon pid, running apps, and Safe Mode state did not change.

## release download audit

Workbench 0.1.18 can now check `Nininunz/dynject` GitHub releases, with an
opt-in prerelease toggle. it selects only a compatible, signed manifest from
the fixed first-party repository. after checking whether that version is newer
than the installed managed engine, it downloads the archive into a private
temporary folder. curl limits transfer size, time, redirects, and protocols to
https. the complete local package then passes the same signature, archive,
layout, and file-hash verification as a manually selected folder. it opens the
same install review; downloading alone never requests administrator rights.
the temporary folder is removed when the review closes or the app exits.
Workbench refuses to quit while an engine installation is in progress, so its
reviewed assets stay available until the helper returns.

the fake GitHub transport test covered release selection, a complete signed
download, and a changed archive refusal with cleanup. after the public
`0.1.0-alpha.1` prerelease, installed `dw engine check --prerelease` found its
signed manifest and archive hash. the host already runs that version, so a
download through Workbench was not exercised. the three GitHub assets were
downloaded separately and matched the reviewed package byte for byte.
discovery cannot prove release freshness. the app's source tag is public;
no app binary has been distributed.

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
- the current custom engine is `modified` by this definition because the new
  `amfid_state` component and receipt are absent. its first managed update is
  a migration, with the same backup and rollback gate as an ordinary upgrade.

alternatives considered for this first-party, user-approved updater:

- GitHub HTTPS and a checksum file alone are simpler, but a compromised release
  account could change both the archive and its checksum. the separate Keychain
  signing key makes that change fail verification unless the signing Mac is also compromised.
- a complete TUF repository protects against freeze attacks and supports key
  rotation, but also needs maintained root, timestamp, snapshot and targets
  metadata. that is useful for unattended updates or many publishers; it would
  add a second release system before the first engine installer works. v1's
  discovery limit is explicit and the user must approve every install.
- bundling the engine in Workbench would tie engine releases to app releases.
  an independent signed engine package keeps them separate.
- a separate installed-version file would duplicate the signed manifest. the
  receipt stores the signed bytes and checks the actual installed files.
