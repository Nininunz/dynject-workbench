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

audit: the separate root executable and fixed-path transaction are the right
direction. the current implementation is **not ready for host use**. a kill or
power loss between file renames could leave a partial installation; the backup
folder has numbered files but no durable recovery index or automatic resume.
the executable itself currently runs from the VM user's package directory and
has only a VM guard, not a host authorization flow. the guest baseline's daemon
and loader bytes matched the candidate, so the live run proved receipt and
helper installation plus rollback mechanics; a sandbox test used different
daemon bytes and proved rollback of those bytes. before host use, add a
recoverable journal, root-owned helper deployment and one-shot administrator
authorization, then repeat the VM test with a genuinely changed engine binary.
