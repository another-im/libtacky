#!/usr/bin/env bash
# multi.sh -- two installations of one account (juliet) upgrade one after the
# other on a shared server, each having verified the other under the old
# version; then each starts once more, in the same order.
#
#   tests/upgrade/multi.sh OLD_TREE WORKDIR SCENARIO
#
#   a     A open, B private, A first: both chosen, the more private wins
#   b-ab  A open, B never chose, A first: B takes A's values, puts nothing
#   b-ba  the same, B first: B keeps the defaults until A has put its
#         values, then takes them, and puts nothing
#   c     neither chose: no privacy entry in the store, defaults everywhere
#
# Each device's expected effective values before and after its sync read
# (UPG_EXPECT_JUL_BEFORE / UPG_EXPECT_JUL: 0, 1 or default) and what it may
# put (UPG_EXPECT_PUT) are given to check.tcl per start.
set -euo pipefail
new=$(cd "$(dirname "$0")/../.." && pwd)
old=$(cd "${1:?OLD_TREE}" && pwd)
w=${2:?WORKDIR}
sc=${3:?SCENARIO}
case $sc in
  a)    ma=open;    mb=private; order="A B A B"
        exp="A1=1/1/- B1=0/0/- A2=1/0/- B2=0/0/-" ;;
  b-ab) ma=open;    mb=default; order="A B A B"
        exp="A1=1/1/- B1=default/1/0 A2=1/1/- B2=1/1/0" ;;
  b-ba) ma=open;    mb=default; order="B A B A"
        exp="B1=default/default/0 A1=1/1/- B2=default/1/0 A2=1/1/-" ;;
  c)    ma=default; mb=default; order="A B A B"
        exp="A1=default/default/0 B1=default/default/0 A2=default/default/0 B2=default/default/0" ;;
  # A chose messages 0 and calls 1, B messages 1 with calls unset (it
  # follows B's 1): messages end 0, and calls stays 1 on both, never an
  # unset nobody chose that would follow the 0 (sync-0.md 7.6).
  d-ab|d-ba)
        ma="custom:messages_from_strangers=0,calls_from_strangers=1"
        mb="custom:messages_from_strangers=1"
        ea="messages_from_strangers=0,calls_from_strangers=1"
        eb="messages_from_strangers=1"
        if [ "$sc" = d-ab ]; then order="A B A B"; else order="B A B A"; fi
        exp="A1=$ea/$ea/- B1=$eb/$ea/- A2=$ea/$ea/- B2=$ea/$ea/-"
        [ "$sc" = d-ba ] && exp="B1=$eb/$eb/- A1=$ea/$ea/- B2=$eb/$ea/- A2=$ea/$ea/-" ;;
  *) echo "unknown scenario $sc" >&2; exit 2 ;;
esac
rm -rf "$w"; mkdir -p "$w/A" "$w/B"; w=$(cd "$w" && pwd)
up=$new/tests/upgrade
runold() { ( cd "$old" && LIBTACKY_RUN_ARGS="-v $up:/upgrade:ro $1" docker/run.sh "${@:2}" ); }
runnew() { ( cd "$new" && LIBTACKY_RUN_ARGS="-v $up:/upgrade:ro $1" docker/run.sh "${@:2}" ); }
envof() { [ "$1" = B ] && echo "-e UPG_ACCS=juliet@capulet.lit -e UPG_RES=garden" || true; }
modeof() { [ "$1" = B ] && echo "$mb" || echo "$ma"; }
echo "== fill A ($ma)"
runold "-v $w/A:/store" tclsh9.0 /upgrade/fill.tcl /store "$ma"
echo "== fill B ($mb), beside A"
runold "-v $w/B:/store -v $w/A:/from:ro $(envof B)" tclsh9.0 /upgrade/fill.tcl /store "$mb" /from
cp "$w/B/server-pep.tcl" "$w/A/server-pep.tcl"
echo "== A verifies B"
runold "-v $w/A:/store" tclsh9.0 /upgrade/trust.tcl /store
cp "$w/A/server-pep.tcl" "$w/B/server-pep.tcl"
cp -a "$w/A" "$w/A.work"; cp -a "$w/B" "$w/B.work"
latest="$w/A/server-pep.tcl"
declare -A n=([A]=0 [B]=0)
for d in $order; do
    n[$d]=$(( ${n[$d]} + 1 ))
    i=${n[$d]}
    phase=$([ "$i" = 1 ] && echo first || echo second)
    src=$([ "$i" = 1 ] && echo server-pep.tcl || echo server-pep-first.tcl)
    cp "$latest" "$w/$d.work/$src"
    e=$(echo "$exp" | tr ' ' '\n' | grep "^$d$i=" | cut -d= -f2-)
    before=${e%%/*}; rest=${e#*/}; after=${rest%%/*}; put=${rest#*/}; [ "$put" = - ] && put=""
    extra=""; [ "$sc" = c ] && extra="-e UPG_EXPECT_NO_ENTRIES=1"
    echo "== $d start $i ($phase): before=$before after=$after put=${put:-any}"
    runnew "-v $w/$d.work:/store $(envof $d) -e UPG_EXPECT_JUL_BEFORE=$before -e UPG_EXPECT_JUL=$after -e UPG_EXPECT_PUT=$put $extra" \
        tclsh9.0 /upgrade/check.tcl /store "$(modeof $d)" "$phase" || true
    cp "$w/$d.work/check-$phase.txt" "$w/check-$d$i.txt"
    latest="$w/$d.work/server-pep-$phase.tcl"
done
grep -H "^FAIL" "$w"/check-[AB]*.txt || echo "no FAIL"
