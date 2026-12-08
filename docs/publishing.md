# publishing a tweak

from nothing to a tweak that someone else can add and install. you need a
mac with dynject and Workbench set up (README.md), apple's command line
tools (`xcode-select --install`), and somewhere to serve static files over
https; the examples use github pages. you know objective-c.

nothing here asks for an account with this project, a review, or a fee. your
repository is yours. users add its address and your key themselves.

read [what a tweak may and may not do](tweak-limits.md) before you plan
one: some things are out of reach and it is cheaper to know first.

the commands below use `dw`. it is inside the app; put it on your path once:

    ln -s ~/Applications/Dynject\ Workbench.app/Contents/MacOS/dw /usr/local/bin/dw

(built from source instead: `swift build -c release --product dw` in a
checkout, and the binary is in `.build/release/`.)

## 1. write it

    dw new WindowTitles --id com.you.windowtitles --app com.apple.TextEdit
    cd WindowTitles
    ./build.sh            # build/libWindowTitles.dylib, three architectures, ad-hoc signed
    ./build.sh test       # runs it in the folder's own test app; nothing is installed

`--id` is yours for good: reverse-dns of a name you own. it names the
settings, the log and the package, and updates are matched on it. the
`local.` default is for things you never share.

the folder builds on its own; `sdk/` is a copy, not a link. what the files
are, the hooking macros, settings, menus and the conventions that keep
tweaks out of each other's way are in [TWEAKS.md](../TWEAKS.md).

## 2. try it on your own mac

    dw tweak install . --for com.apple.TextEdit --dry-run     # the plan, nothing changed
    dw tweak install . --for com.apple.TextEdit               # asks for your password once
    dw respring
    dw log com.you.windowtitles 10

or `dw dev --for com.apple.TextEdit`, which does build, test, install,
relaunch and log on every save. a tweak only loads at launch, so the app
has to be restarted to see a change.

## 3. get it ready for others

`dw new` wrote `WindowTitles.workbench.plist` with a `version` of 0.1.0 and
a placeholder `summary`. check those two and add the rest by hand; they are
not there yet:

    <key>summary</key><string>what it does, in one line</string>
    <key>author</key><string>you</string>
    <key>minimumSystemVersion</key><string>27.0</string>
    <key>testedSystemVersions</key><string>27.0 - 27.2</string>
    <key>requires</key>
    <array>
      <dict>
        <key>class</key><string>NSWindow</string>
        <key>image</key><string>AppKit</string>
        <key>methods</key><array><string>-setTitle:</string></array>
      </dict>
    </array>

- `version`: `MAJOR.MINOR.PATCH`. every package you publish has a higher one
  than the last. a published version is never changed afterwards.
- `summary` and `author`: shown in the catalog and the install review. both
  are your claim, and shown as one.
- `minimumSystemVersion`: installs refuse below it. `testedSystemVersions`:
  one release or a range you tried it on; installs warn outside it.
- `requires`: the classes and methods it leans on, the private ones above
  all, so `dw doctor --apis` can tell your users when a macos update removed
  one. the full form is under "manifest essentials" in TWEAKS.md.

`dw tweak install . --dry-run` reads the manifest and reports anything it
does not accept.

`dw new` also wrote a README.md that describes the files. replace it with
one for users: what the tweak does, which apps to enable it for, what it
needs. it travels in the package and the review shows it.

signing. `build.sh` signs ad-hoc, which is fine: most tweaks are. if you
have a developer id, `SIGN_IDENTITY="Developer ID Application: …" ./build.sh`
and the review shows your team id. whichever you choose, keep to it: an
update signed differently from the installed one is refused unless the user
passes `--allow-signer-change`.

then pack it:

    ./build.sh && ./build.sh test
    dw tweak pack .           # Packed …/WindowTitles/com.you.windowtitles-0.1.0.dwtweak, and its sha256

the package is written into the tweak folder. if that folder is a git
repository of your source, add `*.dwtweak` to its `.gitignore`. the build's
"replacing existing signature" line is the ad-hoc signing and is expected.

a `.dwtweak` is a zip of the manifest, the dylib, the readme and licence.
you can hand that file to someone as it is; they open it in Workbench. a
repository adds a list people can check for updates.

## 4. make a repository

a repository is a folder of static files: the packages, `index.json` listing
them with their hashes, and `index.json.sig`, your signature over the index.
the contract is in [tweak-repositories.md](tweak-repositories.md).

from a checkout of dynject-workbench:

    git clone https://github.com/Nininunz/dynject-workbench
    dynject-workbench/tools/catalog/new-repository.sh my-tweaks \
        --url https://you.github.io/my-tweaks/ --name "tweaks by you"

`--url` is where the folder will be served. for github pages on a
repository named `my-tweaks` under the account `you`, it is the address
above. `--name` is what users see as the catalog's name; keep quotes,
backslashes, `$` and backticks out of it. the new folder holds its own copies of the two tools it needs
(python 3 and swift, both part of the command line tools), so the checkout
can go afterwards.

make your key, once, outside that folder:

    cd my-tweaks
    swift tools/sign-index.swift --generate-key ~/my-tweaks.key

it prints the public key, 44 characters. put it in the folder's README.md
in place of `PUT YOUR PUBLIC KEY HERE`. the private key file is not
encrypted and is the only copy. keep a second copy somewhere safe and never
commit it; `publish.sh` refuses a key that lies inside the folder. if you
lose it you cannot publish, and each of your users has to replace the key by
hand.

## 5. publish

    ./publish.sh --key ~/my-tweaks.key ../WindowTitles/com.you.windowtitles-0.1.0.dwtweak

that copies the package into `packages/`, rebuilds `index.json`, signs it,
checks the signature, and prints the signature's sequence number and expiry
and the address and key your users need. it uploads nothing. every run signs
again with the next sequence number, also a run that changed nothing, so
commit `index.json.sig` each time. then put the folder online:

    git init -b main && git add -A && git commit -m "WindowTitles 0.1.0"
    git remote add origin https://github.com/you/my-tweaks.git
    git push -u origin main

on github: Settings, Pages, deploy from a branch, `main`, folder `/ (root)`.
after a minute `https://you.github.io/my-tweaks/index.json` answers. check
it from outside:

    dw repo inspect https://you.github.io/my-tweaks/index.json

the public key is in the repository's README.md since step 4. say it also
somewhere that is not the repository: your own site, your
profile, a message. a key that is read from the place it is meant to check
proves little.

## 6. what your users do

    dw repo add https://you.github.io/my-tweaks/index.json --key <your public key>
    dw repo check
    dw repo install com.you.windowtitles --for com.apple.TextEdit

or in Workbench: Repositories, the address and the key, Add, Check Indexes,
then the package's button. Workbench says the catalog is "signed by the key
you added". that tells them the index came from whoever holds your key and
is not an old copy. it does not tell them who you are or that the tweak is
safe, and the review says so. they still read the install review and approve
the tweak like any other.

## 7. updates

raise `version` in the manifest, build, test, pack, and

    ./publish.sh --key ~/my-tweaks.key ../WindowTitles/com.you.windowtitles-0.2.0.dwtweak
    git add -A && git commit -m "WindowTitles 0.2.0" && git push

old versions stay in `packages/`; users can still ask for one by number.
their Workbench offers the new one after their next check.

the signature runs out after 180 days. before then, even if nothing changed:

    ./publish.sh --key ~/my-tweaks.key && git add -A && git commit -m "sign again" && git push

otherwise the repository stops offering packages until you do. keep the
`index.json.sig` you last published in the folder: the sequence number is
read from it, and clients refuse one lower than they have seen.

## when something is refused

- `dw tweak pack`: no arm64e slice, an unsigned dylib, or no `version`. use
  the generated `build.sh`.
- the install review names a library that isn't a system one: a tweak links
  only system libraries. compile shared code in (see tweak-limits.md).
- `publish.sh` refuses to replace a published package: the file has the
  name of one already in `packages/` and different bytes. raise the version.
  (the same bytes again are accepted and change nothing but the signature.)
- a user's check says "not signed by this repository's key": they have a
  different key from the one you signed with, or the `.sig` on the server is
  not the one that belongs to the `index.json` there. push both together.
- "older than the one already saved": the `.sig` was rebuilt from scratch
  and its sequence started over. sign again until it passes the last
  published number, or restore the old `.sig` and sign once.
- pages serves an old file for a few minutes after a push. wait and check
  again before changing anything.

## a worked example

[dynject-tweaks](https://github.com/Nininunz/dynject-tweaks) is four tweaks
in one source repository, each a folder made the way step 1 makes one, with
its own `build.sh`, test host and readme. their packages are published in
the default catalog (`catalog/` in dynject-workbench), which is the same
three kinds of file as your repository; only its key is built into
Workbench.
