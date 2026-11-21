#!/bin/sh
# Attach the release packages (`make release`, release.mk; and
# release-android / release-windows when they ran) to the forge's release
# page of a tag, from the host, after the page exists. An asset of the same
# name is replaced; with --prune, assets of another libtacky version are
# deleted first (one page carries one minor line, and a patch's packages
# take the place of the last one's; assets someone else put there, which do
# not look like libtacky-<version>-*, tackyd-json-<version>-* or SHA256SUMS,
# are kept).
#
#   tools/release/upload.sh [--prune] TAG [DIR]     (DIR: dist/release)
#
# The token: $FORGE_TOKEN, else the file $FORGE_TOKEN_FILE (/tmp/token.txt).
# FORGE_API names the repository's API (the forge's libtacky by default).
set -eu
prune=0
[ "${1-}" = --prune ] && { prune=1; shift; }
tag=${1:?usage: tools/release/upload.sh [--prune] TAG [DIR]}
dir=${2:-dist/release}
api=${FORGE_API:-https://dev.another.im/api/v1/repos/another-im/libtacky}
token=${FORGE_TOKEN:-$(cat "${FORGE_TOKEN_FILE:-/tmp/token.txt}")}
auth="Authorization: token $token"
version=$(cat "$dir"/libtacky-*-linux-*/share/libtacky/VERSION 2>/dev/null | head -n 1)
[ -n "$version" ] || { echo "upload.sh: no package in $dir (make release)" >&2; exit 1; }

release=$(curl -sf -H "$auth" "$api/releases/tags/$tag") || { echo "upload.sh: no release page for $tag" >&2; exit 1; }
id=$(printf '%s' "$release" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
assets=$(printf '%s' "$release" | python3 -c 'import json,sys
for a in json.load(sys.stdin)["assets"]: print(a["id"], a["name"])')

files=$(cd "$dir" && ls libtacky-*.tar.zst tackyd-json-* SHA256SUMS 2>/dev/null | grep -v '\.debug$')
printf '%s\n' "$assets" | while read -r aid name; do
    [ -n "$aid" ] || continue
    ours=0
    case $name in libtacky-*|tackyd-json-*|SHA256SUMS) ours=1 ;; esac
    same=0
    for f in $files; do [ "$f" = "$name" ] && same=1; done
    if [ "$same" = 1 ] || { [ "$prune" = 1 ] && [ "$ours" = 1 ]; }; then
        echo "delete $name"
        curl -sf -X DELETE -H "$auth" "$api/releases/$id/assets/$aid"
    fi
done
for f in $files; do
    echo "upload $f"
    curl -sf -X POST -H "$auth" -F "attachment=@$dir/$f" "$api/releases/$id/assets?name=$f" >/dev/null
done
echo "upload.sh: libtacky $version on $tag (release $id):"
curl -sf -H "$auth" "$api/releases/$id" | python3 -c 'import json,sys
for a in json.load(sys.stdin)["assets"]: print("   ", a["size"], a["name"])'
