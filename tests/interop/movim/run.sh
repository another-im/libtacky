#!/usr/bin/env bash
# run.sh -- live Muji calls between libtacky and Movim (its release, PHP
# daemon and pages in a container, Containerfile), on the ejabberd rig:
# Movim's user is test@example.local in Chromium (Playwright, fake camera and
# microphone, movim-act.mjs, in the image BROWSER_IMAGE: Node with
# Playwright at /opt/pw and its browsers), libtacky's side the rig suite
# tests/integration/test_interop_movim.tcl.
#
#   tests/interop/movim/run.sh [run.tcl options, e.g. -match movim-*]
#
# Port 5222 as tests/interop/dino/run.sh (Movim finds example.local:5222 at
# 127.0.0.1); Movim's pages on 18088, its daemon on 18080. Output in
# _build/interop-movim/<time>/.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$root"
IMAGE=${MOVIM_IMAGE:-localhost/muji-interop-movim:1}
if ! podman image exists "$IMAGE"; then
  podman build -t "$IMAGE" tests/interop/movim
fi
export MOVIM_IMAGE=$IMAGE BROWSER_IMAGE=${BROWSER_IMAGE:-localhost/anotherim-captcha-browser:1}
export XMPP_PORT=5222 XMPP_HTTP_PORT=${XMPP_HTTP_PORT:-5280} XMPP_COMPONENT_PORT=${XMPP_COMPONENT_PORT:-5347}
export MOVIM_RUN=$root/_build/interop-movim/$(date +%Y%m%d-%H%M%S)
mkdir -p "$MOVIM_RUN/movim"
git -C "$root" describe --always --dirty > "$MOVIM_RUN/COMMIT" 2>/dev/null || true
exec tests/servers/with_ejabberd.sh tests/interop/movim/inner.sh "$@"
