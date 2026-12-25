#!/usr/bin/env bash
# inner.sh -- run.sh's part inside the server's rig (its launcher's
# environment: XMPP_PORT and the rest).
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$root"
run=$QXMPP_RUN
name=interop-qxmpp-$$
podman run -d --name "$name" --network host --userns=keep-id --add-host example.local:127.0.0.1 \
  -v "$run/qx:$run/qx" "$QXMPP_IMAGE" "$run/qx" 127.0.0.1 "$XMPP_PORT" >/dev/null
stop() {
  podman logs "$name" > "$run/container.log" 2>&1 || true
  podman rm -f "$name" >/dev/null 2>&1 || true
}
trap stop EXIT
rel=${run#$root/}
set +e
LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }-e QXMPP_INTEROP=/src/$rel/qx" \
  tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration "$@" integration/test_interop_qxmpp.tcl \
  2>&1 | tee "$run/suite.log"
exit "${PIPESTATUS[0]}"
