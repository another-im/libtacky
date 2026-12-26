#!/usr/bin/env bash
# world.sh -- one installation made by an old library, then opened by one
# tree after another, each in its own container:
#
#   world.sh STORE_DIR plain|split FILL_TREE VISIT_TREE ...
#
# What each visit found is STORE_DIR/{log,snap,facts}-N*.tcl; compare.tcl
# sets them side by side (README.md).
set -euo pipefail
new=$(cd "$(dirname "$0")/../../.." && pwd)
store=$1; tier=$2; fill=$3; shift 3
mkdir -p "$store"; store=$(cd "$store" && pwd)
at() { local tree=$1; shift
    ( cd "$tree" && LIBTACKY_RUN_ARGS="-v $new/tests/upgrade:/upgrade:ro -v $store:/store" docker/run.sh tclsh9.0 "$@" ); }
if [ "$fill" != - ]; then
    at "$fill" /upgrade/world/fill.tcl /store "$tier"
    if [ "$tier" = split ]; then at "$fill" /upgrade/world/shut.tcl /store; fi
fi
n=0
for tree in "$@"; do
    n=$((n+1))
    at "$tree" /upgrade/world/visit.tcl /store "$tier" $n
done
