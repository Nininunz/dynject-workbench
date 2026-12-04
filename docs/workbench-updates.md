# workbench app updates

workbench uses sparkle 2 for its own app updates. this is separate from the
signed engine updater and tweak repositories. an app update does not install
or update the engine.

## current state

the app bundles sparkle 2.10.1. the build script accepts
`WORKBENCH_UPDATE_FEED_URL` and `WORKBENCH_UPDATE_PUBLIC_KEY` together. when
both are present in 0.1.23 and later, the app menu offers "check for workbench
updates…". checks
and installs are manual: scheduled checks and automatic installs are disabled.
without those build values, the updater is inactive and the menu item is
hidden. the 0.1.21 build has no app update feed or key, so moving from 0.1.21
to 0.1.22 requires a manual app install. the released 0.1.22 app embeds the
production feed and key, but its update command is hidden by a menu-group
replacement mistake. moving from 0.1.22 to 0.1.23 also requires a manual app
install. 0.1.23 restores the command for later updates.

the normal feed must use https. localhost http is reserved for disposable vm
trials and additionally requires `WORKBENCH_UPDATE_ALLOW_LOCALHOST=1` at
build time. do not set it for a release.

the separate workbench ed25519 key is in this mac's login Keychain under
sparkle account `dynject-workbench`. its public half is
`tools/workbench-updates/public.key` (sha-256 of the decoded key:
`74b96c8ed9f1f3f828b17cda57bd9307d96a9b3e1cd6138ba6b9d65350a6d77c`).
the private half stays outside the repos. the build embeds a requirement for
signed feeds and signature verification before archive extraction.

the production feed URL is
`https://raw.githubusercontent.com/Nininunz/dynject-workbench/main/updates/appcast.xml`.
the tracked feed is signed and advertises only verified public release
archives. github release assets hold the zip archives at the urls made by the
staging script. the first 0.1.22 feed entry was activated after its public
archive matched the signed local archive byte for byte.

## release staging and activation

the stage script checks that the checkout is clean, the version is untagged,
and the keychain public key matches the pinned public key. bump the version in
`Resources/Info.plist` and `Sources/DynjectCore/WorkbenchInfo.swift`, update
the changelog, commit, and then run:

```sh
./tools/workbench-updates/stage.sh
```

it first runs `scripts/ui-smoke-test.sh` and stops if a step fails: that test is
the only one that drives the built app, ci does not run it, and 0.1.30 shipped
with a broken sidebar because nothing did. it needs a logged-in desktop session
and takes about two minutes. `WORKBENCH_SKIP_SMOKE=1` skips it with a warning,
for a machine that cannot show a window; say so in the release notes then.

it then builds the app with the production feed and key, preserves framework
symlinks in a zip, makes a signed appcast, and verifies both signatures. for a
public binary release, set `SIGN_IDENTITY` to a Developer ID Application
identity and `WORKBENCH_NOTARY_PROFILE` to a configured notarytool keychain
profile. the script submits the signed zip, staples the app, re-archives it,
and then signs the final archive and feed. the output is under
`build/workbench-update-stage/v<version>/`; it is ignored by git. the script
does not tag, push, or publish anything. a local 0.1.21
staging exercise passed before the existing-tag refusal was added; that
artifact is only a test and must not be published as v0.1.21.

once the exact zip is a public asset of the matching github release, run
`./tools/workbench-updates/activate-feed.sh <version>`. it downloads the
public archive, compares every byte to the signed local archive, verifies the
signed feed and archive again, requires a Developer ID signature and stapled
notarization ticket, then copies the new feed into `updates/`. review, commit,
and push that feed change separately. this ordering avoids advertising an
unavailable download.

the default app build is signed ad hoc. that is enough for local vm trials but
not a general public mac app release. this mac has a Developer ID Application
identity; a signed build passed deep verification and all sparkle components
had the same team identifier as the app. the final stapled archive passed a
disposable vm update trial. the engine release key is never used for this app
updater.

## key backup

the keychain item is encrypted by macos but needs a separate backup before a
public release. in a local Terminal, run
`./tools/workbench-updates/backup-key.sh`; it asks twice for a passphrase of at
least 16 characters and writes a new, owner-only encrypted file at
`~/Documents/dynject-workbench-update-key-v1.dwkey`. it checks that the saved
key derives the pinned public key. verify it later with
`./tools/workbench-updates/verify-key-backup.sh`. keep the passphrase separate
and copy the encrypted file off this mac. the backup uses a random salt,
pbkdf2-hmac-sha256 with 600,000 iterations, and aes-256-gcm; the tool has a
round-trip and tamper selftest. `swift tools/workbench-updates/key-backup.swift
restore <backup> tools/workbench-updates/public.key` restores into a missing
keychain account and refuses to replace an existing key.

the owner created the encrypted backup on 2026-11-30. the tool decrypted the
new file and matched its public-key fingerprint to the pinned key; the file
was also checked to be owner-only (`0600`). its sha-256 is
`efe4ba35d5448e388c256be6be07825384331e7110fe42d15e7ddd4a2fbe8076`.
the owner approved a copy to `iCloud Drive/Dynject Release Key Backup/` on
2026-11-30. the copied 0600 file has the same byte count and sha-256 as the
Documents backup. completion of iCloud's remote synchronization was not
independently confirmed.

## 0.1.22 signed-feed vm trial

the 0.1.22 source uses build number 23. an initial
Developer ID signed archive and signed appcast were staged for the vm. that
archive's sha-256 is
`d6a2431f70948be46fdba514dfb6dd2375006a0aabe83cbbeaf850d647b93417`.
it was not notarized or published and was moved to
`build/workbench-update-stage/v0.1.22-vm-trial/` before the final build. apple
accepted notarization submission `3e3d6998-9ae3-4922-b46f-ff4fa9f017a9`.
stapling and validation passed. the final archive at
`build/workbench-update-stage/v0.1.22/Dynject-Workbench-0.1.22.zip` has sha-256
`e432d1d477dd1f7eacfd77aa7e423c71d70de7e046b2c3d91a7756ecce539e88`.
the verified archive was reserved for the v0.1.22 release.

the public [v0.1.22 release](https://github.com/Nininunz/dynject-workbench/releases/tag/v0.1.22)
holds that exact archive. github reports the same sha-256 and size (5,596,012
bytes). `activate-feed.sh 0.1.22` downloaded and compared the asset byte for
byte, rechecked the signed feed and archive, verified the Developer ID
signature and stapled ticket, then copied the feed to `updates/appcast.xml`.

a fresh disposable `Dynject Test` guest updated from a temporary 0.1.21 app
using a localhost signed appcast that referenced the exact final archive.
sparkle downloaded and installed 0.1.22, then relaunched workbench. the
installed app reported version 0.1.22/build 23, and bundled `dw --version`
reported 0.1.22. deep strict codesign verification passed in the guest;
gatekeeper accepted the installed app as `Notarized Developer ID`. the final
archive was also extracted on the host, where deep strict codesign and stapled
ticket validation passed.

the earlier vm trial started with a temporary 0.1.21 app signed
by the same Developer ID. that starter embedded the production public key and
required a signed feed, but pointed at a guest-only localhost server. the
server's appcast and 0.1.22 archive were signed with the production workbench
key. sparkle offered 0.1.22, downloaded it, installed it, and relaunched the
app. the installed bundle reported version 0.1.22/build 23, its bundled `dw`
reported 0.1.22, both signed-feed switches remained on, and deep strict
codesign verification passed. the temporary update trigger in the starter was
removed from source before staging 0.1.22. both vm trials ended in disposable
mode, and the guest was stopped after each trial.

separate local checks changed a byte in each of the signed appcast and archive;
sparkle's verifier rejected both. these two negative checks did not run
through the app's user interface.

## milestone 1 vm trial and audit

on 2026-11-30, a disposable `Dynject Test` guest ran a locally served appcast.
sparkle showed a signed 0.1.22 update to a 0.1.21 app, installed it in place,
and relaunched it. the installed app reported bundle version 23, `dw --version`
reported 0.1.22, and `codesign --verify --deep --strict` passed. sparkle's
`sign_update` verified the archive; changing an archive byte made that check
fail. the negative archive was checked with sparkle's signing tool, not through
the app's user interface.

the audit kept sparkle rather than building a second app installer. sparkle
already handles the appcast, signature check, replacement, and relaunch. none
of the disposable test key, appcast, or archives are release material.

## 0.1.23 updater menu correction

after the 0.1.22 host install, the app menu showed About but not "Check for
Workbench Updates…" despite the installed app's feed, public key, and signed
feed switches being present. the source had added the update command after
the app-info group and then replaced that group. the 0.1.23 candidate puts
both commands inside the replacement group. a disposable `Dynject Test` guest
showed the update command and its shortcut in the app menu. clicking it opened
sparkle, which reported that the public 0.1.22 release was the newest
available while the candidate was running as 0.1.23. the candidate was built
ad hoc for that guest test; it is not a public release.

the same source was then staged as a Developer ID signed 0.1.23 archive with
build number 24. apple accepted notarization submission
`e5a183ff-1ad4-41d8-8293-2f9e44c768a2`; stapling, signed feed and archive
verification passed. the final zip at
`build/workbench-update-stage/v0.1.23/Dynject-Workbench-0.1.23.zip` has sha-256
`04d90fc9e6f019651c8aa4defd7927f01683deff684044454a430290480bf621`.
an extracted copy passed deep strict codesign, stapled ticket validation, and
gatekeeper assessment as `Notarized Developer ID`. the exact final zip was then
copied into the disposable `Dynject Test` guest. its sha-256 matched, and the
guest verified the app's deep strict signature and gatekeeper acceptance. the
installed app reported version 0.1.23, build 24. its app menu showed "Check for
Workbench Updates…" and the shortcut; selecting it opened sparkle, which
reported public 0.1.22 as the newest available release while 0.1.23 was
running. the guest test passed. the public 0.1.23 release asset matched the
signed local zip byte for byte, and the signed production feed now advertises
that asset.

on 2026-12-01, the exact 0.1.23 archive was installed on the host over 0.1.22.
the previous bundle remains at `~/Applications/Dynject Workbench.app.pre-0.1.23`.
the installed app reports build 24 and passed deep strict codesign, stapler,
and gatekeeper checks. its app menu showed "Check for Workbench Updates…";
sparkle reported 0.1.23 as the newest available release. the safe mode and
bridge agents remained running and were not replaced for this menu-only update.

## installed agent copies (unreleased)

safe mode and bridge each run a copy of the app's bundled `dw`. the unreleased
source now checks those copies when the normal app starts from `/Applications`
or `~/Applications`. if an agent is already running with workbench's standard
launch plist and its binary differs, workbench replaces that copy and restarts
only that agent. an absent, stopped, or customized agent stays untouched; the
app shows a warning if it skipped a stale installed agent or the restart failed.
development builds, fixture launches, and smoke tests cannot refresh the live
agents. this does not install an agent the user has not already installed or
change the dynject engine or its config.

Disposable Dynject Test VM check on 2026-12-01: installed the published 0.1.23
app and both agents, then replaced the app with the local refresh candidate.
Both copied binaries changed from SHA-256 `c0727475…a650` to the candidate's
`c3f70796…9b80`, and both agents restarted (Safe Mode PID 1240 → 1320; Bridge
PID 1249 → 1323). Workbench showed “Updated Safe Mode and Bridge agents.” The
VM was stopped in disposable mode after the check. A subsequent local change
extends rollback to binary write and permission errors; `swift test` passed.
