#!/usr/bin/env bash
# chain.sh -- 1.3.x -> 1.4.0-rc -> this checkout: fill with OLD_TREE, start
# once with MID_TREE (check.tcl's first phase there), then with this
# checkout (its second phase compares against what MID left).
#   tests/upgrade/chain.sh OLD_TREE MID_TREE STORE_DIR MODE
set -euo pipefail
new=$(cd "$(dirname "$0")/../.." && pwd)
old=$(cd "${1:?OLD_TREE}" && pwd)
mid=$(cd "${2:?MID_TREE}" && pwd)
store=${3:?STORE_DIR}; mode=${4:?MODE}
mkdir -p "$store"; store=$(cd "$store" && pwd)
up=$new/tests/upgrade
( cd "$old" && LIBTACKY_RUN_ARGS="-v $up:/upgrade:ro -v $store:/store" docker/run.sh tclsh9.0 /upgrade/fill.tcl /store "$mode" )
rm -rf "$store.work"; cp -a "$store" "$store.work"
( cd "$mid" && LIBTACKY_RUN_ARGS="-v $up:/upgrade:ro -v $store.work:/store" docker/run.sh tclsh9.0 /upgrade/check.tcl /store "$mode" first ) || true
( cd "$new" && LIBTACKY_RUN_ARGS="-v $up:/upgrade:ro -v $store.work:/store" docker/run.sh tclsh9.0 /upgrade/check.tcl /store "$mode" second ) || true
grep -h "^FAIL" "$store.work"/check-*.txt | sed "s|^|$(basename "$store"): |" || true
