# host engine helper, manual trust bootstrap

status, 2026-11-30: the reviewed helper and the first managed engine update
were installed on the host after separate owner authorizations. the live engine
is managed at `0.1.0-alpha.1`.

`DynjectEngineInstall` is a separate fixed-path root executable at
`/Library/PrivilegedHelperTools/com.dynject.engine-install`. it shares the
signed-package checks, fixed destination allowlist, durable journal, recovery,
rollback and post-restart health checks with the VM executable. the host entry
point has no crash or health-failure test switches. it requires `--migrate`
when the current engine is modified or unmanaged. it cannot run from the
checkout or a user-writable app bundle. a managed update requires a newer
signed version for the current macOS build.

`tools/engine-installer/prepare.sh` builds the release helper from a clean
committed checkout, verifies its Mach-O signature, and prints its exact SHA-256
and path under ignored `build/engine-installer/<commit>/`. it writes nothing to
protected paths. for the first bootstrap, the owner reviews that commit and
hash before a separate administrator action runs
`tools/engine-installer/bootstrap-host.sh --install-it <absolute-helper> <hash>`.
the root script checks the source and staged file hashes, verifies the code
signature, and atomically installs mode 0700, root:wheel. changing the helper
later uses the same explicit review and bootstrap. engine releases do not need
a new helper unless the signed format or checks change.

the helper has its own installer version, a small number in
`EngineInstallRunner.installerVersion`. it moves only when the install steps or
the package checks change, never for a Workbench release. the helper prints it
for `--version` and does nothing else then. the bootstrap asks the staged,
hash-checked copy for it and writes `installer=N` and the reviewed hash to
`/Library/PrivilegedHelperTools/com.dynject.engine-install.info`, root:wheel,
mode 0644, because the helper itself cannot be read without root. Workbench and
`dw` read that record only to say early, before any administrator prompt, that
the helper is missing or older than they need; the helper trusts nothing in it.
`dw engine status` prints what it found. a helper with no record is treated as
older.

a package's `minimumWorkbenchVersion` is checked by Workbench and `dw`, the
parts that are updated. the helper does not check it: it answers for the signed
format (`formatVersion`) and for every other package check. installer version 1
did compare that field with the Workbench version it was built from (0.1.17 on
the host), so it refused `0.1.0-alpha.2`, which asks for 0.1.18, while a
current Workbench had accepted the same package. version 2 is the fix.

this is local manual trust in an exact binary. the current Workbench build and
helper are ad hoc signed; the code signature detects damage to those bytes but
does not identify a publisher. the reviewed hash and administrator action are
the initial trust step. after bootstrap, unprivileged Workbench can only ask
macOS for a one-shot administrator action to run the fixed root-owned helper;
the helper independently verifies every engine package with the pinned release
public key. `dw engine install <assets>` verifies and prints the plan without
writing anything. after reviewing it, `--yes` requests one administrator
action through macOS; a modified or unmanaged engine additionally requires
`--migrate`. the request carries the reviewed manifest SHA-256 and a fingerprint
of the current engine files, config, state and version. the root helper rejects
either side changing before it touches engine files; the signed manifest fixes
the archive SHA-256. `dw` checks the managed receipt and installed hashes again
after the helper returns. this uses a separate authorization path
from the five-minute tweak session. automatic helper replacement from a
download remains disabled.

the host helper and bootstrap script were exercised in the disposable `Dynject
Test` VM before host use. each live update needs separate review of the current
host state, a signed candidate, rollback material, and explicit install
authorization. the host bootstrap installs only the helper; it does not install
an engine package.

the `dw` updater is installed locally with Workbench 0.1.18. its source tag
is public; no app binary has been distributed. the VM runs verify the dry-run
review, the root helper's manifest and current-state mismatch refusals, and
the final one-shot macOS administrator authorization through `dw`.

the first disposable run reached `DONE` on 2026-11-30; logs are under
`dynject-fork/tools/vm/.local/results/20261130-002314/`. the production
bootstrap rejected an incorrect digest and installed the exact reviewed host
helper into the guest. that helper rejected an unreviewed migration and VM
fault flags, then installed the signed candidate after the guest's explicit
`--migrate` invocation. the test restored old bytes after a simulated crash,
preserved config and tweaks, and ended with one daemon and `amfid ORIGINAL`.
host daemon, loader, plist and config hashes were unchanged.

the release-mode host helper was then used for a second full disposable run,
which reached `DONE` on 2026-11-30. logs are under
`dynject-fork/tools/vm/.local/results/20261130-002625/`. its deployed SHA-256
was `ce9bec77ae055c4dcfd58d474c1fbce7bf6fd85bcc386a4fc1b97f608a86ded7`,
the same as the locally prepared release artifact. the wrong hash failed,
recovery returned to the exact old engine hashes, and the final signed receipt
was managed. host engine hashes remained unchanged. this verifies the helper
itself in the guest; it does not authorize installing the helper on the Mac.

the reviewed `dw` flow and both sides of the approval binding passed the
disposable run on 2026-11-30 under
`dynject-fork/tools/vm/.local/results/20261130-003839/`. `dw engine install`
without `--yes` printed the exact manifest and current-state fingerprints and
changed no files. the root helper refused a wrong manifest hash, a wrong
current-state fingerprint, and migration without `--migrate`. the final signed
install reached `managed`; crash recovery again restored the original engine
hashes. the host helper remains absent and the host engine hashes are unchanged.

the unattended regression passed again under
`dynject-fork/tools/vm/.local/results/20261130-005232/`. the optional
`tools/vm/engine-installer/test.sh --interactive-auth` run passed under
`dynject-fork/tools/vm/.local/results/20261130-005402/`. the guest displayed
macOS's administrator prompt for a script started by `dw`; after guest approval,
`dw` reported `verified: managed engine 0.1.0-alpha.1 matches the reviewed
release`. the signed receipt matched the installed files. the same run checked
the wrong manifest and current-state refusals, rollback, crash recovery, config
and tweak preservation, one daemon, and `amfid ORIGINAL`. the VM was stopped
and discarded. host engine hashes were unchanged and the host helper remains
absent at the time. this validates the interactive guest path; the first host
bootstrap and live engine update each require separate review and authorization.

after separate host authorization, the owner ran the exact-hash bootstrap. it
reported success for SHA-256
`65993a457720319ad55186a73c6f43aaffacbb6d70c9ee24210e6570a528cc9c`.
the installed helper is root:wheel, mode 0700. the host daemon, loader, plist,
and config hashes remained unchanged. the helper's bytes were checked by the
root bootstrap script; its 0700 mode prevents unprivileged re-reading.

a Keychain-signed `0.1.0-alpha.1` candidate and host plan are under
`notes/engine-release-review-2026-11-30-alpha1/`. the manifest and archive
hashes match the VM-tested candidate. the pre-install host plan reported
`modified` because the engine had no signed receipt or `amfid_state`; the owner
separately authorized the live `--migrate` install. the candidate's daemon,
loader, and plist hashes matched the pre-install bytes.

the one-shot installer reported `OK` and saved its rollback backup under
`/opt/dynject/share/release/backups/4821DA3D-F496-490B-8EFB-E41EEF9BDE66`.
`dw engine status` then reported a managed signed receipt for `0.1.0-alpha.1`,
and installed daemon, loader, plist, and `amfid_state` hashes matched it. the
daemon, loader, plist, and config hashes were unchanged from before migration;
the config remains at SHA-256
`4ba4eea63aee9e727a8646ac50e46e8671f5c5080396936639150d2715aa4d4c`.
there was one running daemon. its start log reported all six dylibs approved
under enforce mode and the amfid hook removed. `dw doctor` reported the engine,
config, and tweak approvals healthy. Workbench 0.1.18 and its `dw` updater are
installed locally. the signed engine `0.1.0-alpha.1` prerelease is public.
