# engine installer VM prototype

status, 2026-11-29: **VM only**. `DynjectEngineInstallVM` refuses to run unless it
is root on `Dynject-Test.local`, macOS build `26B131`, with an absolute local
asset directory and `--migrate`. There is no host install command or GUI button.

the transaction copies the three release assets into a private root-owned
staging directory and verifies the pinned-key signature, fixed ZIP layout and
extracted file hashes there. the VM executable also checks the three Mach-O
signatures and arm64e slices, the daemon's four fixed entitlements, and the
launch daemon plist's fixed arguments and paths. it reads and backs up the
existing engine files and receipt before atomic replacements. it leaves the
live config and tweaks in place, hashes the config before and after, restarts
the daemon, checks a new approval startup line, one daemon, no loader, and
`amfid_state` reporting `ORIGINAL`. a failure after replacement restores the
previous file bytes and modes and restarts the old engine.

`tools/vm/engine-installer/test.sh` builds and signs a local candidate, builds
the installer and `dw`, restores the `Dynject Test` clean snapshot, and runs
two installations in a disposable guest. the first injects a health failure
after restart; the test confirms the old engine file hashes, config hash and
tweak hashes were restored. the second installs successfully and `dw engine
status` reports `managed`. the test also checks one daemon and `amfid ORIGINAL`.
the committed harness was rerun on 2026-11-29 and ended `DONE`; its local
results are under `dynject-fork/tools/vm/.local/results/20261129-234039/`.
the disposable VM was stopped afterward. read-only hashes confirmed the host
daemon, loader, launch daemon plist and config were unchanged.

the next revision adds a root-owned, synced `index.json` transaction journal.
it records the original file hashes, ownership and modes, plus signed candidate
metadata and a verified `amfid_state` helper. startup scans pending journals
under the install lock and restores every saved file before accepting another
install. `--recover` runs that scan alone. the VM harness also calls
`--crash-after-write`, which exits after the second installed file write, then
checks that `--recover` restores the old hashes and daemon health. it changes
the disposable baseline daemon's ad hoc signing identifier so the candidate
really replaces different daemon bytes.

the disposable run on 2026-11-29 reached `DONE`; detailed logs are under
`dynject-fork/tools/vm/.local/results/20261129-235404/`. the before and
after-recovery engine hash lists match exactly. `recovery.log` reports one
recovered pending transaction, and the final `dw engine status` reports a
managed engine. host daemon, loader, plist and config hashes remained unchanged.

audit: the journal closes the process-kill gap exercised by the sandbox and VM
tests. this remains **VM only**. a physical power-loss test has not been run;
root-owned helper deployment and one-shot administrator authorization are still
required before a host-facing installer is enabled. the VM's changed daemon is
the same code with a different signature identifier, so this does not prove
behavioral compatibility with an older engine release.

the next VM harness revision places the installer at the fixed path
`/Library/PrivilegedHelperTools/com.dynject.engine-install-vm`, owned by
root:wheel with mode 0700. the binary refuses to run from the user-writable
test bundle and checks the owner, mode and type of every protected path
component. the guest's `test` account runs a read-only plan first, then each
install or recovery is a separate `sudo -n` invocation after `sudo -k`.
this guest has passwordless sudo for repeatable tests; the harness checks the
unprotected and unprivileged invocations fail. the root installer still copies
and verifies the package independently.

audit boundary: deployment in this harness starts in a root-run VM test script
and uses its local checksum list. a host deployment must authenticate the
Workbench build and install the helper through a reviewed administrator action.
the VM's passwordless sudo proves per-command invocation and no persistent
privileged service, but it does not prove a macOS password prompt or a host
authorization flow. no host-facing command is enabled by this change.

the disposable run on 2026-11-29 reached `DONE`; logs are under
`dynject-fork/tools/vm/.local/results/20261129-235734/`. the unprotected
copy refused its path, the test user could not execute the 0700 helper directly,
and a read-only plan reported that migration review is required. a fresh
guest sudo call completed each root transaction. the interrupted install was
recovered to byte-identical engine hashes, and the final receipt was managed.
host daemon, loader, plist and config hashes remained unchanged.

the bootstrap rehearsal uses `deploy.sh` from the disposable test bundle. its
root process checks an exact SHA-256 digest, verifies the Mach-O signature,
copies to a root-owned 0700 staging path, checks those bytes again, then moves
the helper into place. the VM test rejects a wrong digest before deployment and
has the `test` account request deployment with a fresh sudo call. this checks
that the selected local binary is exactly the binary installed, including
after privilege elevation. the digest file and test script are both in the
user-writable bundle, and the build is signed ad hoc. they do not authenticate
the publisher. the current Workbench app is also signed ad hoc and this Mac
has no valid code-signing identity, so trusted automatic host deployment is
not enabled.

the disposable run on 2026-11-30 reached `DONE`; logs are under
`dynject-fork/tools/vm/.local/results/20261130-000202/`. the wrong digest was
rejected before deployment, the protected copy matched the reviewed digest,
crash recovery restored identical engine hashes, and the final receipt was
managed. the host engine hashes stayed unchanged. a read-only macOS
`osascript ... with administrator privileges` check returned effective uid 0;
the result does not establish whether a fresh password dialog appeared, since
macOS may have reused an authorization. no host helper or engine was installed.
