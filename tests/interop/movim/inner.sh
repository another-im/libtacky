#!/usr/bin/env bash
# inner.sh -- run.sh's part inside the ejabberd rig.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$root"
run=$MOVIM_RUN
srv=muji-movim-$$
web=muji-movim-web-$$
ctl() { podman exec "$EJABBERD_CONTAINER" ejabberdctl "$@"; }
for a in romeo juliet test; do
  for b in romeo juliet test; do
    [ $a = $b ] || ctl add_rosteritem $a example.local $b example.local $b "" both >/dev/null
  done
done
certs=$(dirname "$SPOOF_SSL_CERT")
podman run -d --name "$srv" --network host --userns=keep-id:uid=0,gid=0 -v "$run:$run" -v "$certs:$certs:ro" \
  -e OUT="$run/movim/server" -e RIG_CA="$SPOOF_SSL_CERT" -e XMPP_DOMAIN=example.local "$MOVIM_IMAGE" >/dev/null
stop() {
  touch "$run/movim-stop"
  sleep 1
  podman logs "$web" > "$run/movim/browser.log" 2>&1 || true
  podman rm -f "$web" "$srv" >/dev/null 2>&1 || true
}
trap stop EXIT
for i in $(seq 120); do
  curl -s -o /dev/null -w '%{http_code}' http://localhost:${MOVIM_HTTP:-18088}/ 2>/dev/null | grep -q '200\|302' && break
  sleep 1
done
here=$root/tests/interop/movim
podman run -d --name "$web" --network host --userns=keep-id:uid=0,gid=0 -v "$run:$run" -v "$here:/act:ro" \
  -e RUN="$run" -e MOVIM_JID=test@example.local -e MOVIM_PASS=testpass -e NODE_PATH=/opt/pw/node_modules \
  -e PLAYWRIGHT_BROWSERS_PATH=/ms-playwright -w /opt/pw --entrypoint sh "$BROWSER_IMAGE" \
  -c 'exec node /act/movim-act.mjs >"$RUN/movim/node.log" 2>&1' >/dev/null
for i in $(seq 180); do
  [ -e "$run/movim-ready" ] && break
  podman ps --format '{{.Names}}' | grep -qx "$web" || break
  sleep 1
done
[ -e "$run/movim-ready" ] || { echo "Movim never signed in" >&2; exit 1; }
rel=${run#$root/}
# MOVIM_HOLD=SECONDS: no suite, the rig and Movim kept up for working by
# hand (write req-N files into the run directory).
if [ -n "${MOVIM_HOLD-}" ]; then echo "holding $run"; sleep "$MOVIM_HOLD"; exit 0; fi
set +e
LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }-e MOVIM_INTEROP=1 -e MOVIM_RUN=/src/$rel" \
  tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration "$@" integration/test_interop_movim.tcl \
  2>&1 | tee "$run/suite.log"
rc=${PIPESTATUS[0]}
set -e
exit $rc
