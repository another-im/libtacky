#!/usr/bin/env bash
# rig-megolm.sh -- run the megolm/0 rig suites (and the suites the retiring
# matrix-e2e/0 and the MUX channels have) against one server, one server
# start for the lot, each suite in its own run.tcl (run.tcl -integration
# takes one suite), the chain the gate uses: with_<server>.sh, the OMEMO
# bot (with_bot.sh), and for a test_mux_*/test_megolm_mux suite a MUX
# component (with_mux.sh, MUX_SRC naming a mux checkout, default
# ../wt-mux-mg0-rig).
#
#   tools/rig-megolm.sh ejabberd|prosody [integration/test_x.tcl ...]
#
# Without suites: every integration/test_megolm_*.tcl, then
# integration/test_matrix_gateway.tcl and integration/test_mux_*.tcl.
# Ports (RIG_BASE, default 57222 for ejabberd and 60222 for Prosody, outside
# the continuous gate's 42000-44999): XMPP_PORT = base, HTTP base+58,
# component base+125, the component domain mux.example.local. One log per suite in _build/l4logs/<server>-<suite>.log
# (RIG_LOGS=DIR elsewhere: two worktrees on one _build) and a summary line
# per suite on stdout. RIG_MATCH=GLOB runs only the
# matching cases (run.tcl -match) of the suites that need no MUX.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
server=${1:?usage: tools/rig-megolm.sh ejabberd|prosody [suite...]}
shift
case $server in
  ejabberd) base=${RIG_BASE:-57222} ;;
  prosody)  base=${RIG_BASE:-60222}; export PROSODY_MODULES_CACHE=${PROSODY_MODULES_CACHE:-$root/_build/prosody-cache} ;;
  *) echo "rig-megolm.sh: ejabberd or prosody, not $server" >&2; exit 2 ;;
esac
if [ "$#" -eq 0 ]; then
  set -- $(cd tests && ls integration/test_megolm_*.tcl) integration/test_matrix_gateway.tcl \
         $(cd tests && ls integration/test_mux_*.tcl)
fi
export XMPP_PORT=$base XMPP_HTTP_PORT=$((base + 58)) XMPP_COMPONENT_PORT=$((base + 125))
# One component domain for the whole run: the server accepts the component
# it names, MUX for the mux suites, the test's own gateway for the others.
export XMPP_COMPONENT_DOMAIN=${XMPP_COMPONENT_DOMAIN:-mux.example.local}
# Upload slots on the domain's own name (resolved to the loopback in the
# client's container, in_image.sh), as a real deployment's: an automatic
# download (a received picture's thumbnail) goes only to the account's own
# server, and the loopback is none.
export XMPP_UPLOAD_HOST=${XMPP_UPLOAD_HOST:-${XMPP_DOMAIN:-example.local}}
export MUX_SRC=${MUX_SRC:-$(cd "$root/.." && pwd)/wt-mux-mg0-rig}
# A _build kept elsewhere behind a symlink (heavy trees off /data) is
# mounted where the image looks for it.
if [ -L "$root/_build" ]; then
  export LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }-v $(readlink -f "$root/_build"):/src/_build"
fi
logs=${RIG_LOGS:-$root/_build/l4logs}
mkdir -p "$logs"
inner=$(mktemp /tmp/rig-megolm.XXXXXX.sh)
trap 'rm -f "$inner"' EXIT
cat >"$inner" <<'EOF'
#!/usr/bin/env bash
# Inside the server's (and the bot's) launcher: each suite in turn.
set -u
for s in "$@"; do
  name=$(basename "$s" .tcl)
  log="$RIG_LOGS/$RIG_SERVER-$name.log"
  case $name in
    test_mux_*|test_megolm_mux)
      MUX_MEGOLM=1 MUX_LOG="$RIG_LOGS/$RIG_SERVER-$name.mux.log" \
        tests/servers/with_mux.sh "$s" >"$log" 2>&1 ;;
    *)
      tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -skips ${RIG_MATCH:+-match "$RIG_MATCH"} -integration "$s" >"$log" 2>&1 ;;
  esac
  echo "$RIG_SERVER $name exit=$? $(grep -E '^(total|passed|failed|skipped) ' "$log" | tr -s ' ' | tr '\n' ' ')"
done
EOF
chmod +x "$inner"
RIG_LOGS=$logs RIG_SERVER=$server "tests/servers/with_$server.sh" tests/servers/omemo-bot/with_bot.sh \
  env RIG_LOGS="$logs" RIG_SERVER="$server" "$inner" "$@"
