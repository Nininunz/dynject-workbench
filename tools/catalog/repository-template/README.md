# @NAME@

a tweak repository for [dynject workbench](https://github.com/Nininunz/dynject-workbench).

for users. in Workbench, Repositories, add this address and this key; or:

    dw repo add @URL@index.json --key <the public key, see below>
    dw repo check

the key: `PUT YOUR PUBLIC KEY HERE` (also say it somewhere that is not this
repository, since a key read from the place it checks proves little).

adding a repository installs nothing. each package still goes through
Workbench's install review, and a tweak runs inside the apps you enable it
for, with everything those apps can reach. only add repositories from people
you trust.

## for the maintainer

what is here:

    packages/            one file per version: <id>-<version>.dwtweak. never replaced
    index.json           built from packages/ by publish.sh
    index.json.sig       the signature Workbench checks; keep the last published one
    publish.sh           adds packages, rebuilds the index, signs it. uploads nothing
    repository.conf      the address this folder is served at, and the catalog's name
    tools/               the index builder and the signing tool (python 3 and swift,
                         both from apple's command line tools)

once, make a key outside this folder and keep a copy of it somewhere else:

    swift tools/sign-index.swift --generate-key ~/my-repo.key

it prints the public key. put it in this file where it says so.

every release:

    dw tweak pack path/to/YourTweak            # after ./build.sh; prints the .dwtweak it wrote
    ./publish.sh --key ~/my-repo.key path/to/YourTweak/<id>-<version>.dwtweak
    git add -A && git commit -m "YourTweak <version>" && git push

serve the folder as static files over https at @URL@.
on GitHub: Settings, Pages, deploy from a branch, the branch you push, folder `/ (root)`.

the signature is good for 180 days. run `./publish.sh --key ~/my-repo.key`
with no package before then, and push, or the repository stops offering
packages. a new version of a tweak is a new file with a higher `version` in
its manifest; a published file is never changed.
