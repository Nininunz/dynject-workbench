# dynject workbench example catalog

this is the removable first-party default repository. it contains packages
built from this project's example source (TitleBadge) and from the tweaks in
https://github.com/Nininunz/dynject-tweaks: pass a folder of that checkout to
`add-package.sh` the same way. Workbench does not fetch it until
the user checks indexes; its index and package metadata are unverified claims,
and every install still uses the ordinary package review.

index URL:

    https://nininunz.github.io/dynject/index.json

to add a new version, update the tweak's manifest version, build and test its
source, then run `./tools/catalog/add-package.sh Examples/TitleBadge` from the
repository root. the script builds the tweak, packs it, checks the normal
fixture install plan, refuses to replace an existing versioned package, and
regenerates the index from all packages. inspect the new archive and index,
then run `./tools/vm/repository/test.sh --catalog` for the first package's
network-to-install guest trial. then sign the index:
`swift tools/catalog/sign-index.swift` writes `index.json.sig` with the next
sequence number and an expiry 180 days out (the Keychain may ask before the
release key is read). Workbench refuses the default catalog without a good
signature, so sign after every change to the index, and again before the
expiry even when nothing changed. `stage-pages.sh` refuses an index whose
signature doesn't check out. publish the index, its signature and the packages
in one commit.
never replace the bytes of an existing versioned package; bump its version
instead.

the Workbench repository keeps the source and package generator. stage the
catalog into a checkout of `Nininunz/nininunz.github.io` with
`./tools/catalog/stage-pages.sh <pages-checkout>`, then publish that checkout.
the packages are built locally and ad-hoc signed, so their signatures do not
establish a publisher identity.

after publishing, check that the index and each package return direct HTTPS
200 responses, then compare their served bytes against the local index's
size and SHA-256. `dw repo inspect` can read the live index without saving it.
