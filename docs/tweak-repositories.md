# tweak repositories (v1 contract)

status: the contract, parser, subscriptions, checked package download, and
Workbench repository UI are built. an optional example catalog is published at
`https://nininunz.github.io/dynject/index.json` from the source in `catalog/`.
this is separate from the
first-party signed engine release feed in [engine-updates.md](engine-updates.md).

## purpose and trust

a repository is an HTTPS URL for a small JSON index of `.dwtweak` files. the
Workbench example catalog is included as a removable default; other URLs are
user-added. repositories help people find candidate packages and compare
versions. Workbench does not fetch an index until the user checks it, install
from an index without a review, or grant an index authority over engine updates.

the index is an untrusted claim by whoever controls its URL. its SHA-256 binds a
download to those claimed bytes, but it does not prove who wrote the tweak or
that the code is safe. the package's own manifest, dylib, architecture,
signature, dependencies, install actions, and update signer are checked by the
existing [package installer](packages.md). the user chooses the target apps
and approves the normal install plan. an index cannot relax any package or
engine rule.

## index file

the user supplies the full index URL, such as
`https://example.org/dynject/index.json`. v1 has one exact UTF-8 JSON object:

```json
{
  "formatVersion": 1,
  "name": "example tweaks",
  "packages": [
    {
      "identifier": "org.example.clock",
      "name": "clock",
      "summary": "a small clock tweak",
      "version": "1.2.0",
      "url": "https://example.org/dynject/org.example.clock-1.2.0.dwtweak",
      "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
      "size": 12345
    }
  ]
}
```

all shown fields are required; unknown fields and duplicate JSON keys fail.
repository and package `name` and `summary` are unverified display text, not
publisher identity. `identifier` follows the existing tweak manifest's
letters, digits, dots and hyphens rule, starts with
a letter or digit, and is at most 255 bytes. `version` uses Workbench's exact
`MAJOR.MINOR.PATCH[-PRERELEASE]` parser and is at most 120 UTF-8 bytes. each
`(identifier, version)` pair is
unique within the index. the index is at most 1 MiB, contains at most 2,000
package entries, and has no strings with control characters. names are at most
120 UTF-8 bytes, summaries at most 500 bytes, and URLs at most 2,048 bytes.

the index URL and each package `url` are absolute HTTPS URLs with no user
information, query, or fragment. each package URL's path ends in `.dwtweak`.
it may use a different host from the index, but the
review shows both hosts. `sha256` is exactly 64 lowercase hex digits. `size`
is the compressed byte count from 1 through 200 MiB. these fields limit the
download and let Workbench reject a changed file before opening it. the index
cannot specify a command, local path, target app, approval mode, signing key,
or install option.

## read and install flow

1. fetch only a saved index URL over HTTPS after an explicit check, without following redirects.
   bound time and bytes, and refuse a failed or over-limit response. a failed
   refresh leaves the last good snapshot visible with its fetch time and error.
2. parse the complete index before showing any entry. show the repository URL
   and display name as unverified claims; do not treat a catalog entry as an
   installed tweak or as proof of an available update.
3. for a chosen entry, download into a private temporary folder with the same
   HTTPS, redirect, time and byte limits. verify exact size and SHA-256 before
   calling `TweakPackage.open`. keep the original URL as origin information.
4. require the package's parsed `identifier` and `version` to match the index
   entry. warn if the package's name or summary differs from the catalog.
   then show the existing package install review. preserve its signer
   change and `applyCommand` refusals; the repository cannot set bypass flags.
5. remove temporary files on cancel, failed verification, or completed install.
   background refresh may report available versions but never downloads or
   installs a tweak by itself.

v1 has no index signing or automatic installation. HTTPS protects transport;
the index URL and every package claim can still change under the repository
operator. the package review is the trust decision. if unattended updates are
ever considered, they need a separate authenticated publisher and freshness
design, not a quiet extension of this format.

## milestones

1. done: this contract and a review against the existing package and install
   rules.
2. done: bounded read-only index parser and HTTPS fetcher, with tests for bad
   fields, duplicate keys, version ties, and size limits. `dw repo inspect`
   previews a local JSON file or HTTPS index; it saves no subscription and
   downloads no package.
3. done: user-managed subscriptions and read-only update listing, including
   last successful fetch time, errors, and prerelease choice.
4. done: package download into the existing review, with exact size and hash
   checks, identity matching, origin recording, and cancel cleanup.
5. done: Workbench UI for adding repositories, browsing candidates, and
   reviewing updates. audit each boundary before enabling the next one.

## contract audit

the existing `.dwtweak` installer already enforces archive layout, package
metadata, dylib inspection, approval hashes, and signer-change review. v1
should use that installer after a byte-for-byte download check instead of
creating a second install path. the engine updater has a pinned first-party
key and a fixed source; those rules do not transfer to third-party tweak
repositories. keeping the index read-only and untrusted lets the package
review remain the one install gate.

a static JSON index is enough for browsing and can be hosted without a service
or GitHub account. its repeated identifier, version, name and summary are needed
to browse without first downloading every package; the install path must check
those claims against the actual package. an index signature would require a
key-enrollment and rotation policy before it could help users decide whom to
trust. v1 avoids implying that a signed catalog makes tweak code safe. the
tradeoff is that repository owners can change their listings; each install
still requires a fresh byte check and human review. this contract should be
revisited before background downloads or unattended installs are considered.

## signed indexes

a repository whose key Workbench pins must publish a signature for its index.
the default catalog's key is built in: it is the first-party release key (the
one engine releases are signed with). for any other repository you can add
its author's key yourself; see "a repository with your own key" below. a
repository with no key stays unverified.

the signature file lives at the index URL plus `.sig`, at most 4096 bytes, one
JSON object with exactly these fields:

    {"formatVersion": 1, "sequence": 7, "expires": "2027-06-01T00:00:00Z",
     "sha256": "<64 lowercase hex: the index bytes>", "signature": "<base64, 64 bytes>"}

the signature is raw Ed25519 over the UTF-8 text
`dynject repository index v1\n<sha256>\n<sequence>\n<expires>\n`. the index
format itself is unchanged, so older Workbench builds read the same catalog
and ignore the extra file.

on every check of a pinned repository Workbench fetches both files and keeps
the new index only if all of this holds; otherwise it records the reason and
keeps the index it had:

1. the signature verifies against a pinned key for that repository's URL.
2. `sha256` is the SHA-256 of the index bytes just fetched.
3. `expires` is in the future.
4. `sequence` is higher than the saved one, or equal with the same index
   bytes. a lower sequence is an old index served again.

a saved index whose `expires` has passed, or one saved by a build from before
signatures, offers no packages until the repository is checked again
(`dw repo check`, or Check in Workbench). `dw repo list` and the repository
page say which state a repository is in.

what this proves: the index was published by the holder of the key and is not
an older one. each package is covered through its hash in the index. it does
not prove that a tweak is safe; the install review and the engine's approval
of each dylib still decide that. removing the signature file doesn't downgrade
a pinned repository to unverified: its checks fail until the file is back.

the publisher has to sign again before `expires` (180 days by default) even
if nothing changed, or the catalog stops offering packages to signed clients.
rotating the built-in key takes a Workbench release that pins the new one.

## a repository with your own key

anyone can host a signed repository. the index and the signature file are the
ones described above; only the key differs. [publishing.md](publishing.md)
is the walkthrough, and `tools/catalog/new-repository.sh` makes the folder
with a `publish.sh` that runs the commands below for you.

for the author. `tools/catalog/sign-index.swift` is one file and needs only
the swift that comes with the command line tools:

    swift sign-index.swift --generate-key ~/my-repo.key
    swift sign-index.swift --index index.json --key ~/my-repo.key
    swift sign-index.swift --index index.json --verify --public-key <base64>

the first line writes a new private key (raw 32 bytes, mode 0600, never over
an existing file) and prints the public key, 44 characters of base64.
`--public --key FILE` prints it again. the second writes `index.json.sig`
beside the index, with the sequence one higher than the file that was there
and good for 180 days (`--days N`, up to 730). publish both files at the same
address. sign again after every change to the index, and before the old
signature runs out even if nothing changed. keep the `.sig` you last
published: the sequence is read from it, and a lower one is refused by every
client that saw the higher one.

the private key file is not encrypted. keep it off the web server and keep a
copy somewhere else: without it you cannot publish, and your users would each
have to replace the key by hand. give your users the public key some other
way than the repository itself (your own site, a message), since a key
fetched from the place it is meant to check proves nothing.

for the user:

    dw repo add https://example.org/index.json --key <base64 | key-file>
    dw repo key https://example.org/index.json
    dw repo key https://example.org/index.json --set <base64 | key-file> --yes
    dw repo key https://example.org/index.json --remove --yes

or the key field under the address on the Repositories page, and Add Key…,
Change Key… and Remove Key… on a saved repository. from then on that
repository gets the default catalog's treatment: both files are fetched, the
four checks above apply, and nothing is offered from an index that fails them.

what Workbench says about it is different on purpose. the default catalog is
"signed by its publisher"; yours is "signed by the key you added", with the
key's SHA-256. the key proves that whoever holds it published the index. it
says nothing about who that is, and nothing about the tweaks.

rules for the key:

- a repository that has a key never becomes an unverified one by itself. a
  missing or bad signature fails the check and the saved index stays.
- changing or removing the key is a separate, confirmed act (`--yes`, or a
  second press in Workbench). `dw repo key` without `--yes` only prints what
  would change.
- a new key starts from nothing: the saved sequence and expiry are dropped,
  and the saved index offers no packages until a check finds it signed by the
  new key. adding a key to a repository that had none does the same.
- a check that was running while the key changed is thrown away.
- the built-in key of the default catalog cannot be replaced or removed.

the store. keys live in `Repositories/subscriptions.json`, as `"key"` on the
repository. the file's `formatVersion` is 2 while any repository has an added
key and 1 otherwise. Workbench 0.1.34 and earlier accept version 1 only, so
they refuse the whole store instead of loading a keyed repository as an
unverified one and saving it back without its key. going back to an older
Workbench therefore means removing the added keys first (the store is then
version 1 again), or the older build reports the store as unreadable and
changes nothing. a version 1 file with a key in it is refused as well.

## parser audit

the parser checks duplicate keys before Foundation's JSON decoder, rejects
unknown fields and fractional size fields, and limits the complete index to
1 MiB. the HTTPS path uses curl with a 25 s total limit, no redirects, and a
post-download byte check. `dw repo inspect` did not touch
installed tweaks or config in its local fixture smoke. its live HTTPS smoke
fetched the public Workbench README and refused it as non-index data.

the duplicate-key scanner currently duplicates the engine release parser's
small scanner. sharing it would touch the already released engine verifier;
the isolated copy keeps this repository milestone reviewable. a later
refactor should preserve both sets of malformed-JSON tests. the index remains
untrusted even when it parses successfully.

## subscriptions and update checks

`dw repo add <https-index-url> [--prerelease]` saves a URL without fetching it.
`dw repo list` displays each saved URL, prerelease preference, last successful
fetch time, and last error. `dw repo check` explicitly fetches every saved
index and compares its highest listed version with installed manifests.
`dw repo prerelease <url> on|off` changes the saved preference;
`dw repo remove <url>` removes its snapshot too. the store is in
`~/Library/Application Support/Dynject Workbench/Repositories/subscriptions.json`.
it accepts at most 32 URLs. a failed refresh preserves the last valid index
and timestamp while showing the error. candidate updates remain unverified
catalog claims; this command never downloads a package or changes the engine.
an installed manifest without a valid semantic version is excluded from the
comparison. no background refresh runs in this milestone.

## updating installed tweaks

an update is the highest version a saved index lists above the installed one, with the same prerelease
rule as above. it is read from the saved snapshots: nothing here contacts a repository, and there is no
background check. the list is as old as the last Check for Updates, Check Indexes or `dw repo check`,
and both the app and dw say when that was. a signed index past its expiry date offers nothing until it
is checked again.

in Workbench the Tweaks page shows the updates above the tweak list with an Update… button each and the
Check for Updates button; the tweak's own page has "Update to vX…", and the sidebar's Tweaks item shows
the count. `dw tweak update` prints the same list; `dw tweak update <id>` applies one and takes the
`dw tweak install` options (`--dry-run` prints the plan only).

one update is the `dw repo install` path: download one package, check its size, sha-256, identifier and
version against the entry, then the ordinary install review. when more than one repository lists the
same newest version the source is not chosen for the user: Workbench opens the Repositories page, and dw
stops before downloading anything and asks for `--from <index-url>`.

## updating several at once

Update All… on the Tweaks page (shown when two or more updates are ready) and `dw tweak update --all`,
or several ids, treat the updates as one batch.

each installed tweak that an index lists a newer version of is in one of three states:

- available: one repository lists the highest version that can be taken.
- needs a source: several repositories list it. it is still an offer, but it is left out of a batch and
  named, never picked for you. update it on its own (`--from` in dw, its Update… button in Workbench).
- blocked: something newer is listed but cannot be taken now, with the reason: the index's signature
  has expired or was never checked, or the only newer version is a prerelease and prereleases are off
  for that repository.

a usable offer wins. a tweak with a stable update stays available when another repository lists a
higher prerelease that is off, or a higher version in a blocked index, and the review says what was
left out.

what a batch does, in order:

1. every package is downloaded and checked against its entry. one failure stops here: nothing is
   installed.
2. all of them are planned together against one config. the config edits add up to a single new text.
   `depends` are checked against the versions the batch will leave installed, so two tweaks that need
   each other's new version can be updated together. a tweak others in the batch depend on goes first.
3. one review lists every package with its source, its changes and its warnings. if one is refused,
   the batch is refused: update the others one at a time.
4. every dylib and the config are written in one privileged step with one restart, so there is one
   administrator prompt. if any file read in step 2 has changed since, nothing is written.
5. each package's manifest, origin record, symbols and extensions are finished.

what it guarantees: a failure before writing starts installs nothing. once writing has started nothing
is rolled back. if the privileged step stops partway, every destination is read again and the report
says, per package, whether its file was written, left alone, or holds neither build, and whether the
config was written and dynjectd restarted. a package is finished (step 5) only when both its file and
the config are confirmed in place. a file that was replaced while the config was not is named: dynjectd
will not load it until the update is run again, which completes it.

`--for` and `--respring` belong to a single install and are refused for a batch; a batch leaves each
tweak's apps as they are. nothing is fetched beyond the packages themselves, and dependencies are not
resolved or downloaded: an update whose `depends` are unmet by what is installed and what is in the
batch is refused.

## subscription audit

the store reloads and validates every cached index before displaying it. tests
cover duplicate subscriptions, a failed refresh retaining the prior snapshot,
prerelease selection, and version comparison. `dw repo check` compares only
manifests with a valid semantic version and an existing installed dylib. the
full Swift suite passed (401 tests, 1 skipped). updates from two repositories
remain separate claims, so `dw repo check` prints each source URL and never
selects a package for installation.

## dw repo install

`dw repo install <identifier> [--version <x.y.z>] [--from <https-index-url>]`
installs one package from the saved snapshots; it fetches no index, so run
`dw repo check` first. without `--version` it takes the highest version a
repository lists, and a prerelease (named or not) needs that repository's
prerelease setting. if more than one repository lists the package it refuses
and prints them: `--from` has to name one, so a tie between sources is still
never broken for the user. the download goes through
`TweakRepositoryPackage.open`, the same size, SHA-256, identifier and version
check the Workbench page uses, and the result enters the ordinary
`dw tweak install` review with the same options (`--for`, `--dry-run`,
`--respring`, …). an older version than the installed one is a downgrade and
still needs `--allow-downgrade`; naming the version does not imply it. an
index can only offer the versions it still lists.

## package download audit

`TweakRepositoryPackage.open` takes a selected index entry, downloads only its
HTTPS package URL into a private temporary folder, requires an HTTP 200
response with no redirect, and checks exact compressed size and SHA-256 before
opening it as a `.dwtweak`. the temporary download is removed as soon as the
checked package has been extracted to the normal review staging folder. the
package manifest must repeat the listed identifier and version. differences
in catalog name or summary appear in the install sheet as warnings; the sheet
shows both the package URL and catalog URL. the package's origin records both
URLs. closing the sheet or finishing the install removes the extracted staging
folder. `beginRepositoryInstall` resolves a selected entry from a saved index
and enters the normal plan, including its apply-command and signer-change
refusals. the repository cannot set either override. no repository browser or
background package download runs yet. the model allows only one download at a
time, and a completed download is discarded if another review opened while it
was in flight. the package tests cover accepted bytes, wrong size or hash,
identifier or version mismatch, origin recording in a fixture install, and
temporary-folder cleanup.
the full Swift suite passed (402 tests, 1 skipped), and the release app bundle
built with its ad-hoc signature verified. this milestone did not install that
bundle or download a live third-party package.

post-commit review removed index redirects. static indexes can be served from
their direct URL, and a redirect from an added repository could otherwise send
future automatic refreshes to an unrelated HTTPS host. package assets also
refuse redirects; both fetches require an HTTP 200 response.

at milestone 2, the four targeted repository tests and the full Swift suite passed (399 tests,
one skipped) with normal macOS access. the first full run under restricted
filesystem access failed in unrelated preferences, signing, and temporary-file
tests; the same suite passed when those macOS facilities were available.

## Workbench repository UI

the Repositories sidebar page holds the saved-index browser. users can
add an HTTPS index URL, choose whether its prereleases count as update
candidates, explicitly check saved indexes, select an index, filter its cached
package entries, remove the index, and choose a package for the ordinary
install review. the view shows each source URL, last successful fetch time,
latest error, and catalog name as unverified. a failed check keeps the last
snapshot visible with its error. browsing never downloads a package; Review
downloads only the selected entry. check requests run off the UI thread, show
per-index progress, and can be stopped after the current fetch (bounded to 25
seconds). completed indexes stay saved when a check stops.

fixture and preview launches keep their subscriptions under the isolated
support folder; they never read or write the live list. the app resolves a
selected package from that same saved snapshot before downloading. version
badges use the shared installed-version check, which requires a present dylib.
the fixture UI smoke uses an injected cached index and makes no network
request. at this UI milestone, no repository was bundled or added automatically.
the full Swift suite passed (404 core tests, 1 skipped, plus the Workbench and
hook suites), the release app bundle built and verified, and the fixture UI
smoke passed all 117 steps. its checks found no change to the live config,
dynjectd pid, running app processes, or real Safe Mode state. the smoke test
did not fetch or install a third-party package; that path remains covered by
the package fixture tests.

## disposable VM repository trial

run `./tools/vm/repository/test.sh` from the Workbench checkout. it builds the
guest trial and `dw` from source, packs the Title Badge example, generates a
temporary local HTTPS certificate and repository index, then uses the shared
VM runner to restore the `clean-dynject-test` snapshot and start `Dynject Test`
disposably. the guest checks the package hashes, fetches the index and package
over HTTPS, verifies the listed digest and package identity, runs the normal
installer against a fixture root, and checks the installed dylib, manifest,
and recorded repository origin. it refuses administrator privileges during
the fixture install. the HTTPS certificate is trusted only by that guest
process through `CURL_CA_BUNDLE`; system trust is unchanged.

the trial passed on 2026-11-30. its summary reported a successful HTTPS fetch,
package digest and identity check, normal fixture install, and origin check;
`trial.err` was empty. the VM runner collected the result and
discarded guest changes. this exercises the network-to-install path in the
guest; the Workbench browser itself was exercised by the host fixture UI
smoke, which uses a cached index and makes no network request.
`./tools/vm/repository/test.sh --catalog` repeats the same guest path using
the versioned package bytes in `catalog/packages/`. that trial also passed on
2026-11-30.

## shared-store write audit

Workbench and `dw` can edit the same subscription file. edits and completed
index fetches now take a lock on a separate file, reload the latest store,
and save only the intended change. a fetch runs outside that lock; if another
process removes its repository while it runs, the result does not restore it.
other added repositories and prerelease choices survive the fetch. the data
file remains atomically replaced, so readers see a complete snapshot.

## example catalog publication

the Workbench source repository holds the package, index generator, and a
staging script. the site repository serves a copy from `/dynject/` on its
`main` branch. Title Badge 0.1.0 is the first entry; a new package version
gets a new filename rather than replacing existing bytes. the published
index, package, and human page returned HTTPS 200 without redirects. the
served index and package matched the source byte for byte, including the
package's indexed size and SHA-256. the installed Workbench 0.1.19 `dw repo
inspect` read the live index successfully. no live repository subscription or
tweak install was made during publication.

## first-party default

the live subscription store includes the Workbench example catalog by default.
loading it makes no network request or disk write. an explicit check fetches
its index, and every package still enters the ordinary install review. users
can remove the default; an optional flag in the version 1 store remembers that
choice while older Workbench builds can still read the file. stores from older
Workbench builds gain the default once, without changing
their saved subscriptions. fixture and preview stores start empty, so their
tests and screenshots never use the live list or fetch the Pages catalog.
the full Swift suite passed (408 core tests, 1 skipped, plus Workbench and hook
tests), the app bundle built, and the fixture UI smoke passed 117/117 steps
with the live config, daemon pid, app processes, and real Safe Mode unchanged.
the full release script passed 22/22 steps before versioning. one earlier run
failed Inspector's simulated click; its focused rerun and the complete second
release run passed.

## sidebar navigation

repositories now has its own sidebar page. selecting Review on a listed
package enters the existing Tweaks install sheet, with the same download,
identity checks, and install plan. the Tweaks page keeps installed tweak
settings and local installs. the fixture UI smoke covers navigation, source
editing, cached package browsing, and returning to Tweaks without a network
request or live configuration change.
