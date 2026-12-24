#!/usr/bin/env bash
# gate.sh -- the release gate from the host, its independent parts at once:
# three lanes side by side (both MEDIA_BACKENDs, and the default protocols), each in a container and a build
# tree of its own, then the integration suites on Prosody, ejabberd and
# Openfire, several rigs of each (tests/servers/sharded.sh). Openfire gates
# as the other two since 2026-12-14; MongooseIM, ejabberd's relative, is
# run apart (`tests/servers/sharded.sh mongooseim`) and does not gate.
#
#   docker/gate.sh                     the audit, the lanes, then the rigs
#   GATE_RIGS=0 docker/gate.sh         the audit and the lanes only
#   GATE_LANES=0 docker/gate.sh        the audit and the rigs only (on the tree as built)
#   GATE_AUDIT=0 docker/gate.sh        without the audit
#
# The audit (2026-10-27): `make audit`, every Cargo.lock against the RustSec
# advisory database, fetched at run time (tools/cargo-audit.sh); a
# vulnerability advisory, or a database that cannot be fetched, fails the
# gate. Its log is _build/gate/audit.log.
#
# The lanes (until 2026-10-26 one after the other in one tree, each
# switching the media backend's binding, the archive and dist/ back and
# forth):
#   webrtc       docker/in-image.sh all test wasm REQUIRE=1, in _build/ and
#                dist/ as every other build here
#   datachannel  docker/in-image.sh all test REQUIRE=1 MEDIA_BACKEND=datachannel,
#                in _build-dc/ and _build-dc-dist/, mounted over /src/_build
#                and /src/dist in its container, so every path the build
#                names (EXT_DIR, dist/, the cargo tree) is the same inside and
#                nothing of the other lane's is in reach; seeded from _build/
#                on first use (the toolchains and crates are the same), and
#                incremental after that
#   default      docker/in-image.sh all test REQUIRE=1 with protocols.mk's own
#                defaults (since 1.5.0 not every protocol), in _build-def/ and
#                _build-def-dist/, likewise
# The first two build every protocol (ALL below), so none goes untested for
# being off by default, and the rigs run on the first one's tree.
# Each lane is the same goals with the same variables as when run alone;
# only the trees differ. GATE_VARS adds variables to all three (JOBS=10, say).
#
# The rigs: SHARDS rigs per server (default 3) on ports from PORT_BASE
# (default 20000), with omemo-bot/with_bot.sh in every one; see sharded.sh.
#
# The logs are in _build/gate/ (webrtc.log, datachannel.log) and
# _build/shards/; the exit status is 0 only when every part passed.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
cd "$root"
logs=$root/_build/gate
ALL=(WITH_OMEMO=1 WITH_OLM=1 WITH_OTR=1 WITH_MTPROTO=1 WITH_LIVEKIT=1 WITH_OPENPGP=1)
# dist/ too: a lane that mounts its own over a missing one leaves it made by
# the container, and the webrtc lane cannot write there.
mkdir -p "$logs" dist
read -r -a vars <<< "${GATE_VARS-}"
status=0

lane_report() {
  local name=$1 log=$2 rc=$3
  echo ""
  echo "=== lane $name: exit $rc ($log)"
  # Each run.tcl's sums on one line (the suites', then the integration
  # suites' load-only check) and every cargo test binary's result line.
  awk '/^suites +[0-9]+ found/ { line = $0; n = 4; next }
       n && /^(total|passed|failed|skipped) / { line = line ", " $1 " " $2; if (!--n) print "tcl     " line }' "$log"
  grep -E '^test result: ' "$log" | awk '{p += $4; f += $6} END {printf "rust    %d passed, %d failed\n", p, f}'
  grep -E '^(FAIL|make(\[[0-9]+\])?: \*\*\*)' "$log" | head -n 20
}

if [ "${GATE_AUDIT:-1}" != 0 ]; then
  echo ">>> audit: every Cargo.lock against RustSec -> $logs/audit.log"
  docker/run.sh docker/in-image.sh audit ${vars[@]+"${vars[@]}"} > "$logs/audit.log" 2>&1 < /dev/null
  audit_rc=$?
  echo "=== audit: exit $audit_rc"
  # One line per finding (crate version id, "warning" for the kinds that
  # only warn), each once, then the script's verdict.
  awk '/^Crate:/ { c = $2; w = "" } /^Version:/ { v = $2 } /^Warning:/ { w = " (" $2 ", warns)" }
       /^ID:/ { print "  " c " " v " " $2 w }' "$logs/audit.log" | sort -u
  grep -E '^audit:' "$logs/audit.log"
  [ $audit_rc = 0 ] || status=1
fi

if [ "${GATE_LANES:-1}" != 0 ]; then
  for t in _build-dc _build-def; do
    if [ ! -d $t ]; then
      echo ">>> seeding $t from _build (once)"
      mkdir -p $t $t-dist
      rsync -a --exclude=/cov --exclude=/shards --exclude=/gate --exclude=/prosody-cache \
        _build/ $t/
      [ -d dist ] && rsync -a dist/ $t-dist/
    fi
    mkdir -p $t-dist
  done
  start=$(date +%s)
  echo ">>> lanes: webrtc -> $logs/webrtc.log, datachannel -> $logs/datachannel.log, default -> $logs/default.log"
  docker/run.sh docker/in-image.sh all test wasm REQUIRE=1 "${ALL[@]}" ${vars[@]+"${vars[@]}"} \
    > "$logs/webrtc.log" 2>&1 < /dev/null &
  web=$!
  LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }-v $root/_build-dc:/src/_build -v $root/_build-dc-dist:/src/dist" \
    docker/run.sh docker/in-image.sh all test REQUIRE=1 MEDIA_BACKEND=datachannel "${ALL[@]}" ${vars[@]+"${vars[@]}"} \
    > "$logs/datachannel.log" 2>&1 < /dev/null &
  dc=$!
  LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }-v $root/_build-def:/src/_build -v $root/_build-def-dist:/src/dist" \
    docker/run.sh docker/in-image.sh all test REQUIRE=1 ${vars[@]+"${vars[@]}"} \
    > "$logs/default.log" 2>&1 < /dev/null &
  def=$!
  wait $web; web_rc=$?
  wait $dc; dc_rc=$?
  wait $def; def_rc=$?
  lane_report webrtc "$logs/webrtc.log" $web_rc
  lane_report datachannel "$logs/datachannel.log" $dc_rc
  lane_report default "$logs/default.log" $def_rc
  echo "lanes took $(( $(date +%s) - start )) s"
  [ $web_rc = 0 ] && [ $dc_rc = 0 ] && [ $def_rc = 0 ] || status=1
fi

if [ "${GATE_RIGS:-1}" != 0 ]; then
  start=$(date +%s)
  echo ""
  echo ">>> rigs: tests/servers/sharded.sh prosody ejabberd openfire"
  # The suites' tree is the webrtc lane's (_build/ext), as for one rig.
  tests/servers/sharded.sh prosody ejabberd openfire || status=1
  echo "rigs took $(( $(date +%s) - start )) s"
fi
exit $status
