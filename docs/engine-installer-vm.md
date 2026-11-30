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
