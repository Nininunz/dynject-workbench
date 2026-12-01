# workbench app updates

workbench uses sparkle 2 for its own app updates. this is separate from the
signed engine updater and tweak repositories. an app update does not install
or update the engine.

## current state

the app bundles sparkle 2.10.1. the build script accepts
`WORKBENCH_UPDATE_FEED_URL` and `WORKBENCH_UPDATE_PUBLIC_KEY` together. when
both are present, the app menu offers "check for workbench updates…". checks
and installs are manual: scheduled checks and automatic installs are disabled.
without those build values, the updater is inactive and the menu item is
hidden. the published 0.1.21 build has no app update feed or key.

the normal feed must use https. localhost http is reserved for disposable vm
trials and additionally requires `WORKBENCH_UPDATE_ALLOW_LOCALHOST=1` at
build time. do not set it for a release.

sparkle's ed25519 signing key for workbench releases must be distinct from the
engine release key. its public half belongs in the built app; the private
half stays outside the repos. a release archive, appcast, and hosting process
are still needed before this updater can ship enabled.

## milestone 1 vm trial and audit

on 2026-11-30, a disposable `Dynject Test` guest ran a locally served appcast.
sparkle showed a signed 0.1.22 update to a 0.1.21 app, installed it in place,
and relaunched it. the installed app reported bundle version 23, `dw --version`
reported 0.1.22, and `codesign --verify --deep --strict` passed. sparkle's
`sign_update` verified the archive; changing an archive byte made that check
fail. the negative archive was checked with sparkle's signing tool, not through
the app's user interface.

the audit kept sparkle rather than building a second app installer. sparkle
already handles the appcast, signature check, replacement, and relaunch. the
remaining release work is a durable workbench key, production feed, archive
publishing, and a release trial using the production signing path. none of the
disposable test key, appcast, or archives are release material.
