#!/usr/bin/env bash
# sharded.sh -- the integration suites over several rigs at once: for each
# server named, SHARDS rigs of it (the server, the OMEMO echo bot and the
# suites' image, each rig on its own ports and with its own containers), the
# suites split between them by their earlier times, the results merged.
#
#   tests/servers/sharded.sh [-n SHARDS] [-base PORT_BASE] [-step PORTS] [server...|all] [-- pattern...]
#
#   server     any launcher tests/servers/with_<server>.sh has (prosody,
#              ejabberd, mongooseim, ...); `all`, or none named, runs every
#              one present, in that order
#   -n         rigs per server (default $SHARDS, else 3)
#   -base      the first port block (default $PORT_BASE, else 20000): rig i
#              of the run (counted over all servers) takes the thousand
#              ports from PORT_BASE + 1000*i, its client port at +222, HTTP
#              at +280 and the component listener at +347 (and so, by the
#              launchers' own offsets, ejabberd's Erlang distribution port at
#              +210, its uploads at +443, its XEP-0065 proxy at +777, its
#              STUN/TURN listener at +478, its TURN relays at +190..+199 and
#              its s2s listener at +269)
#   -step      the ports between two rigs' blocks (default $PORT_STEP, else
#              1000): 200 fits six rigs in two thousand ports, since no two
#              of the offsets above differ by a multiple of 200
#   pattern    the suites, as tests/run.tcl takes them (default: all)
#
# Why it is the same check as one rig: the suites run one at a time on each
# rig (run.tcl -integration), because they share the server's accounts and
# PEP nodes; a rig is its own server, so N rigs share nothing and every suite
# still runs alone on a server of its own, exactly once. tests/run.tcl -plan
# splits them (longest first, each to the least loaded rig) by the times
# _build/suite-times.tsv holds from earlier runs, one set per server.
#
# The logs: _build/shards/<server>-<i>.log, the whole of each rig's output
# (SHARD_OUT names another directory), with the commit they ran at in
# COMMIT; every rig's run.tcl is given -skips, so a log names each skipped
# case and the constraint that skipped it (tools/rig-matrix.py reads them:
# `make stats RIG_LOGS=_build/shards`). The exit status is 0 only when every
# rig's was. The report ends with one line of sums per server, as
# docker/gate.sh's lane_report prints a lane's, which is the README's rig
# table row. RUN_TCL_ARGS adds options to every rig's run.tcl (-slowest 20,
# say). Prosody's community modules are cached in PROSODY_MODULES_CACHE,
# by default _build/prosody-cache (the launcher's /tmp default may belong to
# another user); each rig unpacks them into a directory of its own.
# EJABBERD_MOD_SCHEDULE, as with_ejabberd.sh takes it, turns mod_schedule on
# in every ejabberd rig (test_schedule.tcl's cases then run on whichever rig
# the plan gives it; without it they skip, as on one rig).
#
# The MUX suites (integration/test_mux_*.tcl) need the MUX component, and
# test_mux_voice.tcl its LiveKit, beside the server: on ejabberd and Prosody
# they leave the plan and run on one more rig of that server whose chain
# has tests/servers/with_mux.sh (its log <server>-mux.log, counted with the
# server's; the component's <server>-mux.component), the image MUX_IMAGE as
# with_mux.sh takes it, its block a thousand ports above all the others. SHARD_MUX=0 leaves
# them in the plan, where they skip as on any rig without the component;
# on the other servers they always do.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# EJABBERD_MOD_SCHEDULE (with_ejabberd.sh: the mod_schedule beams for
# test_schedule.tcl, a directory, a list or one beam) reaches every ejabberd
# rig through the environment; each word made absolute here, since the rigs
# start from the checkout root, and checked once rather than by each rig.
# Every rig mounts the same files read-only.
if [ -n "${EJABBERD_MOD_SCHEDULE-}" ]; then
  abs=""
  for b in $EJABBERD_MOD_SCHEDULE; do
    [ -e "$b" ] || { echo "sharded.sh: EJABBERD_MOD_SCHEDULE: no file or directory $b" >&2; exit 1; }
    abs="$abs${abs:+ }$(cd "$(dirname "$b")" && pwd)/$(basename "$b")"
  done
  export EJABBERD_MOD_SCHEDULE=$abs
fi
cd "$root"

# Every launcher present, the three first rigs in their old order, any newer
# one after them by name.
launchers() {
  local s known="prosody ejabberd mongooseim" out=""
  for s in $known; do [ -f "tests/servers/with_$s.sh" ] && out="$out $s"; done
  for f in tests/servers/with_*.sh; do
    s=${f#tests/servers/with_}; s=${s%.sh}
    # with_mux.sh is a component on a server's rig, not a server.
    [ "$s" = mux ] && continue
    case " $known " in *" $s "*) ;; *) out="$out $s" ;; esac
  done
  echo $out
}

shards=${SHARDS:-3}
base=${PORT_BASE:-20000}
step=${PORT_STEP:-1000}
out=${SHARD_OUT:-$root/_build/shards}
servers=()
patterns=()
while [ "$#" -gt 0 ]; do
  case $1 in
    -n)    shards=$2; shift 2 ;;
    -base) base=$2; shift 2 ;;
    -step) step=$2; shift 2 ;;
    --)    shift; patterns=("$@"); break ;;
    all)   servers+=($(launchers)); shift ;;
    -*)    echo "usage: tests/servers/sharded.sh [-n N] [-base PORT] [-step PORTS] [server...|all] [-- pattern...]" >&2; exit 2 ;;
    mux)   echo "sharded.sh: mux is no server: its suites run on the ejabberd and Prosody rigs (SHARD_MUX)" >&2; exit 2 ;;
    *)
      [ -f "tests/servers/with_$1.sh" ] || { echo "sharded.sh: no launcher tests/servers/with_$1.sh (servers: $(launchers))" >&2; exit 2; }
      servers+=("$1"); shift ;;
  esac
done
[ "${#servers[@]}" -gt 0 ] || servers=($(launchers))
case $shards in ''|*[!0-9]*|0) echo "sharded.sh: -n wants a positive count" >&2; exit 2 ;; esac
case $step in ''|*[!0-9]*) echo "sharded.sh: -step wants a port count" >&2; exit 2 ;; esac
[ "$step" -ge 778 ] || [ $((step % 200)) = 0 ] && [ "$step" -ge 200 ] \
  || { echo "sharded.sh: -step $step lets two rigs' ports meet (778 or more, or a multiple of 200)" >&2; exit 2; }
export PROSODY_MODULES_CACHE="${PROSODY_MODULES_CACHE:-$root/_build/prosody-cache}"
read -r -a run_args <<< "${RUN_TCL_ARGS-}"

mkdir -p "$out"
rm -f "$out"/*.log "$out"/*.log.start-* "$out"/*.plan "$out"/*.component "$out"/COMMIT
git rev-parse --short=8 HEAD > "$out/COMMIT" 2>/dev/null || rm -f "$out/COMMIT"

# run.tcl's name for a server (its per-server constraints and times).
server_name() { case $1 in mongooseim) echo mongoose ;; *) echo "$1" ;; esac; }

# The plan: one line of suites per rig, in the image (run.tcl needs only tclsh).
for s in "${servers[@]}"; do
  LIBTACKY_RUN_ARGS="-e XMPP_SERVER=$(server_name "$s")${SUITE_TIMES:+ -e SUITE_TIMES=$SUITE_TIMES}" \
    docker/run.sh tclsh9.0 tests/run.tcl -integration -plan "$shards" \
      ${patterns[@]+"${patterns[@]}"} > "$out/$s.plan"
done

# The MUX suites of the plans, on ejabberd and Prosody, taken out for a rig
# of their own (the header's SHARD_MUX).
declare -A mux_suites=()
if [ "${SHARD_MUX:-1}" != 0 ]; then
  for s in "${servers[@]}"; do
    case $s in ejabberd|prosody) ;; *) continue ;; esac
    m=$(tr ' ' '\n' < "$out/$s.plan" | grep -E '^integration/test_mux_[^/]*\.tcl$' | paste -sd' ' || true)
    [ -n "$m" ] || continue
    mux_suites[$s]=$m
    sed -i -E 's#(^| )integration/test_mux_[^ ]*\.tcl##g; s#^ +##' "$out/$s.plan"
  done
fi

# One rig: the server, the bot and the suites, its whole output in $log. A
# rig whose server never came up (its launcher's start timed out on a
# loaded machine: no run.tcl summary in the log) is started once more, the
# first attempt's log kept beside it as $log.start-1; a rig that ran its
# suites is never run again, whatever they gave.
rig() {
  local s=$1 block=$2 log=$3 rc attempt
  shift 3
  local chain=(tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -skips ${run_args[@]+"${run_args[@]}"} -integration)
  local env=()
  if [ "${1-}" = -mux ]; then
    # with_mux.sh passes the leading run.tcl options on.
    shift
    chain=(tests/servers/with_mux.sh -skips ${run_args[@]+"${run_args[@]}"})
    # XMPP_CSI=1: Prosody's mod_csi_simple (with_prosody.sh), as a
    # deployment has XEP-0352; the voice suites' late-joiner cases
    # (mux-voice-inactive-*) need a server that offers it. ejabberd's rig
    # has mod_client_state anyway.
    env=(XMPP_COMPONENT_DOMAIN=mux.example.local "MUX_LOG=${log%.log}.component" XMPP_CSI=1)
  fi
  for attempt in 1 2; do
    env XMPP_PORT=$((block + 222)) XMPP_HTTP_PORT=$((block + 280)) \
    XMPP_COMPONENT_PORT=$((block + 347)) ${env[@]+"${env[@]}"} \
      "tests/servers/with_$s.sh" tests/servers/omemo-bot/with_bot.sh \
      "${chain[@]}" "$@" \
      > "$log" 2>&1 < /dev/null && rc=0 || rc=$?
    if [ $rc = 0 ] || grep -qE '^suites +[0-9]+ found' "$log" || [ $attempt = 2 ]; then
      return $rc
    fi
    mv "$log" "$log.start-$attempt"
    echo ">>> $s rig on $((block + 222)) did not start (exit $rc, $log.start-$attempt); once more"
  done
}

pids=() logs=()
i=0
for s in "${servers[@]}"; do
  k=0
  while IFS= read -r suites || [ -n "$suites" ]; do
    k=$((k + 1))
    block=$((base + step * i))
    i=$((i + 1))
    [ -n "$suites" ] || continue
    log="$out/$s-$k.log"
    logs+=("$log")
    read -r -a list <<< "$suites"
    echo ">>> $s rig $k of $shards on $((block + 222)): ${#list[@]} suites -> $log"
    rig "$s" "$block" "$log" "${list[@]}" &
    pids+=($!)
  done < "$out/$s.plan"
done
# The MUX rigs' blocks a thousand ports each above every other rig's (their
# SFU takes +570..+591, which a -step of 200 would give a neighbour).
mblock=$(( (base + step * i + 1999) / 1000 * 1000 ))
for s in "${servers[@]}"; do
  [ -n "${mux_suites[$s]-}" ] || continue
  log="$out/$s-mux.log"
  logs+=("$log")
  read -r -a list <<< "${mux_suites[$s]}"
  echo ">>> $s MUX rig on $((mblock + 222)): ${#list[@]} suites -> $log"
  rig "$s" "$mblock" "$log" -mux "${list[@]}" &
  pids+=($!)
  mblock=$((mblock + 1000))
done

status=0
declare -A failed_rig=()
for n in "${!pids[@]}"; do
  if ! wait "${pids[$n]}"; then
    status=1
    echo ">>> FAILED: ${logs[$n]} (exit status nonzero)"
    s=$(basename "${logs[$n]}"); failed_rig[${s%-*}]=1
  fi
done

# The merged report: each rig's per-suite lines, then the sums.
for s in "${servers[@]}"; do
  echo ""
  echo "=== $s: ${shards} rigs"
  set -- "$out/$s"-*.log
  [ -e "$1" ] || { echo "  no rig ran"; continue; }
  grep -hE '^test_[^ ]+\.tcl +[0-9]+ tests' "$@" | sort || true
  awk '
    /^suites +[0-9]+ found/ { found += $2; broken += $4 }
    /^total +[0-9]+$/   { total += $2 }
    /^passed +[0-9]+$/  { passed += $2 }
    /^failed +[0-9]+$/  { failed += $2 }
    /^skipped +[0-9]+$/ { skipped += $2 }
    END {
      printf "\nsuites  %d found, %d would not load\ntotal   %d\npassed  %d\nfailed  %d\nskipped %d\n",
             found, broken, total, passed, failed, skipped
    }' "$@"
  # With RUN_TCL_ARGS=-slowest N: the slowest tests over every rig.
  if grep -qh '^slowest tests:' "$@"; then
    echo ""
    echo "slowest tests:"
    grep -hE '^ +[0-9]+\.[0-9] s  test_' "$@" | sort -rn | head -n 20
  fi
  for f in "$@"; do
    if grep -qE '^suites (with failures|that would not load):' "$f"; then
      echo ""
      echo "--- $(basename "$f"):"
      # run.tcl's two lists: the header and its indented lines only (the
      # bot's log follows a failing run).
      awk '/^suites (with failures|that would not load):$/ { on = 1; print; next }
           on && /^  / { print; next }
           { on = 0 }' "$f"
    fi
  done
done

# One line of sums per server, as gate.sh's lane_report prints a lane's.
for s in "${servers[@]}"; do
  set -- "$out/$s"-*.log
  echo ""
  echo "=== rig $s: exit ${failed_rig[$s]:-0} ($shards rigs, $out/$s-*.log)"
  [ -e "$1" ] || continue
  awk '
    /^suites +[0-9]+ found/ { found += $2; broken += $4 }
    /^total +[0-9]+$/   { total += $2 }
    /^passed +[0-9]+$/  { passed += $2 }
    /^failed +[0-9]+$/  { failed += $2 }
    /^skipped +[0-9]+$/ { skipped += $2 }
    END {
      printf "tcl     suites  %d found, %d would not load, total %d, passed %d, failed %d, skipped %d\n",
             found, broken, total, passed, failed, skipped
    }' "$@"
done
exit $status
