#!/usr/bin/env bash
# both.sh -- the upgrade and the way back, judged:
#
#   both.sh OLD_TREE WORKDIR [plain|split]
#
# One store made by OLD_TREE, opened by this checkout, by OLD_TREE and by
# this checkout again; a copy of it opened three times by OLD_TREE alone.
# PASS or FAIL a line on what the first is held to by the second.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
new=$(cd "$here/../../.." && pwd)
old=$(cd "$1" && pwd); tier=${3:-plain}
mkdir -p "$2"; work=$(cd "$2" && pwd)
for d in new old; do
    if [ -e "$work/$d-$tier" ]; then echo "$work/$d-$tier is there already" >&2; exit 2; fi
done
"$here/world.sh" "$work/new-$tier" "$tier" "$old"
cp -a "$work/new-$tier" "$work/old-$tier"
# Side by side, so that each opening finds both stores at the same age: a walk
# reads the archive again from some minutes before the last start, and what it
# meets there (lines read twice, a session mended again) goes by the hour.
"$here/world.sh" "$work/new-$tier" "$tier" - "$new" "$old" "$new" & one=$!
"$here/world.sh" "$work/old-$tier" "$tier" - "$old" "$old" "$old" & two=$!
wait $one; wait $two
rc=0
for n in 1 2 3; do
    ( cd "$new" && LIBTACKY_RUN_ARGS="-v $new/tests/upgrade:/upgrade:ro -v $work:/work:ro" docker/run.sh \
        tclsh9.0 /upgrade/world/compare.tcl judge "/work/old-$tier" "/work/new-$tier" $n ) || rc=1
done
exit $rc
