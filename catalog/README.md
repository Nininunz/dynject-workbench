# dynject workbench example catalog

this is an optional, user-added tweak repository. it contains packages built
from this project's example source. Workbench does not add it automatically;
its index and package metadata are unverified claims, and every install still
uses the ordinary package review.

index URL after publication:

    https://raw.githubusercontent.com/Nininunz/dynject-workbench/main/catalog/index.json

to add a new version, update the tweak's manifest version, build and test its
source, then run `./tools/catalog/add-package.sh Examples/TitleBadge` from the
repository root. the script builds the tweak, packs it, checks the normal
fixture install plan, refuses to replace an existing versioned package, and
regenerates the index from all packages. inspect the new archive and index,
then run `./tools/vm/repository/test.sh --catalog` for the first package's
network-to-install guest trial. publish the index and packages in one commit.
never replace the bytes of an existing versioned package; bump its version
instead.

the source repository serves these files directly over HTTPS. no GitHub Pages
setting or separate package server is needed. the packages are built locally
and ad-hoc signed, so their signatures do not establish a publisher identity.
