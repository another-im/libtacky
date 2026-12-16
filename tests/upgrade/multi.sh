#!/usr/bin/env bash
# multi.sh -- two installations of one account (juliet) upgrade one after the
# other on a shared server: A with the privacy keys open, B private, each
# having verified the other under the old version. A upgrades first, then B,
# then A starts again: the account must end on the more private values on
# both, with every trust decision as it was.
#
#   tests/upgrade/multi.sh OLD_TREE WORKDIR
set -euo pipefail
new=$(cd "$(dirname "$0")/../.." && pwd)
old=$(cd "${1:?OLD_TREE}" && pwd)
w=${2:?WORKDIR}
mkdir -p "$w/A" "$w/B"; w=$(cd "$w" && pwd)
up=$new/tests/upgrade
runold() { ( cd "$old" && LIBTACKY_RUN_ARGS="-v $up:/upgrade:ro $1" docker/run.sh "${@:2}" ); }
runnew() { ( cd "$new" && LIBTACKY_RUN_ARGS="-v $up:/upgrade:ro $1" docker/run.sh "${@:2}" ); }
B_ENV="-e UPG_ACCS=juliet@capulet.lit -e UPG_RES=garden"
echo "== fill A (open)"
runold "-v $w/A:/store" tclsh9.0 /upgrade/fill.tcl /store open
echo "== fill B (private), beside A"
runold "-v $w/B:/store -v $w/A:/from:ro $B_ENV" tclsh9.0 /upgrade/fill.tcl /store private /from
cp "$w/B/server-pep.tcl" "$w/A/server-pep.tcl"
echo "== A verifies B"
runold "-v $w/A:/store" tclsh9.0 /upgrade/trust.tcl /store
cp "$w/A/server-pep.tcl" "$w/B/server-pep.tcl"
rm -rf "$w/A.work" "$w/B.work"; cp -a "$w/A" "$w/A.work"; cp -a "$w/B" "$w/B.work"
echo "== A upgrades"
runnew "-v $w/A.work:/store -e UPG_EXPECT_JUL=1" tclsh9.0 /upgrade/check.tcl /store open first || true
cp "$w/A.work/server-pep-first.tcl" "$w/B.work/server-pep.tcl"
echo "== B upgrades"
runnew "-v $w/B.work:/store $B_ENV -e UPG_EXPECT_JUL=0" tclsh9.0 /upgrade/check.tcl /store private first || true
cp "$w/B.work/server-pep-first.tcl" "$w/A.work/server-pep-first.tcl"
echo "== A starts again"
runnew "-v $w/A.work:/store -e UPG_EXPECT_JUL=0 -e UPG_EXPECT_JUL_BEFORE=1" tclsh9.0 /upgrade/check.tcl /store open second || true
grep -h "^FAIL" "$w"/*.work/check-*.txt | sort | uniq -c || true
