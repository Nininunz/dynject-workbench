#!/bin/bash
# Make a folder that is a tweak repository of your own: packages, an index, a signature, ready to be served as
# static files (GitHub Pages or any https host). docs/publishing.md walks through it.
#
#   new-repository.sh <new-folder> --url <https address the folder will be served at> [--name <catalog name>]
#
# the folder gets copies of the index builder and the signing tool, so it works without this checkout afterwards.
# nothing is fetched, pushed or signed here, and no key is made.
set -euo pipefail

usage() { echo 'usage: new-repository.sh <new-folder> --url https://you.github.io/your-repo/ [--name "your tweaks"]' >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
target= url= name=
while [ $# -gt 0 ]; do
    case "$1" in
        --url) [ $# -ge 2 ] || usage; url=$2; shift 2 ;;
        --name) [ $# -ge 2 ] || usage; name=$2; shift 2 ;;
        -*) usage ;;
        *) [ -z "$target" ] || usage; target=$1; shift ;;
    esac
done
[ -n "$target" ] && [ -n "$url" ] || usage
case "$url" in
    https://*\?*|https://*\#*|https://*@*|https://*\ *|https://*\'*|https://*\"*) echo 'the address is plain https, with no query, fragment, user or quotes' >&2; exit 2 ;;
    https://?*) ;;
    *) echo 'the address must start with https://' >&2; exit 2 ;;
esac
url=${url%/}/
name=${name:-$(basename "$target") tweaks}
case "$name" in *\'*|*\"*|*\\*|*\$*|*\`*) echo 'keep quotes, backslashes, $ and ` out of the name' >&2; exit 2 ;; esac
[ ! -e "$target" ] || { echo "$target is already there; name a folder that does not exist yet" >&2; exit 1; }

mkdir -p "$target/packages" "$target/tools"
cp "$here/build-index.py" "$here/sign-index.swift" "$target/tools/"
cp "$here/repository-template/publish.sh" "$target/publish.sh"
chmod +x "$target/publish.sh"
sed -e "s|@URL@|$url|g" -e "s|@NAME@|$name|g" "$here/repository-template/README.md" > "$target/README.md"
printf "# read by publish.sh\nurl='%s'\nname='%s'\n" "$url" "$name" > "$target/repository.conf"
# GitHub Pages serves the files as they are; nothing here is a Jekyll site.
: > "$target/.nojekyll"
printf '# a private key never belongs in the repository\n*.key\n.DS_Store\nindex.json.tmp\n' > "$target/.gitignore"

echo "made $target"
echo "  it will be served at:  $url"
echo "  the address users add: ${url}index.json"
echo "next: make a key outside the folder, then ./publish.sh a package. $target/README.md has the steps."
