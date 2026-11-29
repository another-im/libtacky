#!/usr/bin/env bash
# with_mux.sh -- run inside tests/servers/with_<server>.sh (env from the launcher):
# starts the released mux image as the rig's component, then runs one suite
# in libtacky's build image. Usage from the libtacky root:
#   XMPP_PORT=51222 XMPP_HTTP_PORT=51280 XMPP_COMPONENT_PORT=51347 XMPP_COMPONENT_DOMAIN=mux.example.local \
#   tests/servers/with_ejabberd.sh tests/servers/omemo-bot/with_bot.sh \
#     tests/servers/with_mux.sh integration/test_mux_create.tcl
#
# MUX_SRC=<a mux checkout> runs that tree's component from source instead
# (component/main.tcl under this libtacky's build image, on this tree's
# libtacky: -libtacky /src), as the mux repository's tests/e2e/inside.sh
# does: a branch of the service before it has an image (the OM round's
# tests/integration/test_mux_omemo.tcl).
set -euo pipefail
name="mw-mux-$$"
img="${MUX_IMAGE:-dev.another.im/another-im/mux:0.1.2}"
data=$(mktemp -d /tmp/mw-mux.XXXXXX); chmod 777 "$data"
margs=(-domain "$XMPP_COMPONENT_DOMAIN" -host "${XMPP_CONNECT_HOST:-127.0.0.1}" -port "$XMPP_COMPONENT_PORT"
       -server "${XMPP_DOMAIN:-example.local}" -log info -policy-create local)
if [ -n "${MUX_SRC:-}" ]; then
  src=$(cd "$MUX_SRC" && pwd)
  root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
  log="${MUX_LOG:-$data/mux.log}"
  LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }--network host --name $name -v $src:$src:ro -v $data:$data -e COMPONENT_SECRET=$XMPP_COMPONENT_SECRET" \
    "$root/docker/run.sh" tclsh9.0 "$src/component/main.tcl" -data "$data" "${margs[@]}" -voice off -turn off \
    -libtacky /src >"$log" 2>&1 &
  trap 'podman stop -t 5 "$name" >/dev/null 2>&1 || true' EXIT
  up() { grep -q "connected as" "$log" 2>/dev/null; }
  for i in $(seq 1 90); do up && break; sleep 1; done
  up || { echo "mux (source) never connected"; cat "$log"; exit 1; }
  echo ">>> mux (source, $src) connected as $XMPP_COMPONENT_DOMAIN; log $log"
  export MUX_E2E=1
  LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }-e MUX_E2E=1" tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration "$@"
  exit $?
fi
podman run -d --rm --name "$name" --network host -e COMPONENT_SECRET="$XMPP_COMPONENT_SECRET" \
  -v "$data:/var/lib/mux:Z" "$img" -data /var/lib/mux "${margs[@]}" >/dev/null
trap 'podman logs "$name" > "${MUX_LOG:-/dev/null}" 2>&1 || true; podman stop -t 5 "$name" >/dev/null 2>&1 || true' EXIT
up() { local l; l=$(podman logs "$name" 2>&1 || true); [[ "$l" == *"connected as"* ]]; }
for i in $(seq 1 60); do up && break; sleep 1; done
up || { echo "mux never connected"; podman logs "$name"; exit 1; }
echo ">>> mux connected as $XMPP_COMPONENT_DOMAIN"
export MUX_E2E=1
LIBTACKY_RUN_ARGS="-e MUX_E2E=1" tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration "$@"
