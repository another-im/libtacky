#!/usr/bin/env bash
# with_mux.sh -- run inside tests/servers/with_<server>.sh (env from the launcher):
# starts the released mux image as the rig's component, then runs one suite
# in libtacky's build image. Usage from the libtacky root:
#   XMPP_PORT=51222 XMPP_HTTP_PORT=51280 XMPP_COMPONENT_PORT=51347 XMPP_COMPONENT_DOMAIN=mux.example.local \
#   tests/servers/with_ejabberd.sh tests/servers/omemo-bot/with_bot.sh \
#     tests/servers/with_mux.sh integration/test_mux_create.tcl
set -euo pipefail
name="mw-mux-$$"
img="${MUX_IMAGE:-dev.another.im/another-im/mux:0.1.2}"
data=$(mktemp -d /tmp/mw-mux.XXXXXX); chmod 777 "$data"
podman run -d --rm --name "$name" --network host -e COMPONENT_SECRET="$XMPP_COMPONENT_SECRET" \
  -v "$data:/var/lib/mux:Z" "$img" -data /var/lib/mux -domain "$XMPP_COMPONENT_DOMAIN" \
  -host "${XMPP_CONNECT_HOST:-127.0.0.1}" -port "$XMPP_COMPONENT_PORT" -server "${XMPP_DOMAIN:-example.local}" \
  -log info -policy-create local >/dev/null
trap 'podman logs "$name" > "${MUX_LOG:-/dev/null}" 2>&1 || true; podman stop -t 5 "$name" >/dev/null 2>&1 || true' EXIT
up() { local l; l=$(podman logs "$name" 2>&1 || true); [[ "$l" == *"connected as"* ]]; }
for i in $(seq 1 60); do up && break; sleep 1; done
up || { echo "mux never connected"; podman logs "$name"; exit 1; }
echo ">>> mux connected as $XMPP_COMPONENT_DOMAIN"
export MUX_E2E=1
LIBTACKY_RUN_ARGS="-e MUX_E2E=1" tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration "$@"
