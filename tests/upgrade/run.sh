#!/usr/bin/env bash
# run.sh -- one upgrade: fill an installation with an OLD tree's library,
# then open it with the NEW tree's (this checkout), twice, and check it.
#
#   tests/upgrade/run.sh OLD_TREE STORE_DIR MODE [fill|check|both]
#
# OLD_TREE  a built libtacky checkout of the old version (1.3.0 or later)
# STORE_DIR where the old version's installation is made (wiped by fill);
#           check works on a copy, STORE_DIR.work, so it can run again
# MODE      open | private | default: the five privacy keys of the
#           installation all 1, all 0, or untouched
# Each side runs in its own tree's container through that tree's
# docker/run.sh; nothing is written to the old tree.
set -euo pipefail
new=$(cd "$(dirname "$0")/../.." && pwd)
old=$(cd "${1:?OLD_TREE}" && pwd)
store=${2:?STORE_DIR}
mode=${3:?MODE}
what=${4:-both}
mkdir -p "$store"
store=$(cd "$store" && pwd)
if [ "$what" = fill ] || [ "$what" = both ]; then
    ( cd "$old" && LIBTACKY_RUN_ARGS="-v $new/tests/upgrade:/upgrade:ro -v $store:/store" \
        docker/run.sh tclsh9.0 /upgrade/fill.tcl /store "$mode" )
fi
if [ "$what" = check ] || [ "$what" = both ]; then
    rm -rf "$store.work"
    cp -a "$store" "$store.work"
    rc=0
    for phase in first second; do
        ( cd "$new" && LIBTACKY_RUN_ARGS="-v $new/tests/upgrade:/upgrade:ro -v $store.work:/store" \
            docker/run.sh tclsh9.0 /upgrade/check.tcl /store "$mode" "$phase" ) || rc=$?
    done
    grep -h "^FAIL" "$store.work"/check-*.txt | sed "s|^|$(basename "$store"): |" || true
    exit $rc
fi
