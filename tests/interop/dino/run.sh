#!/usr/bin/env bash
# run.sh -- live Muji (XEP-0272 + XEP-0482) calls between libtacky and Dino,
# both headless on this machine: the ejabberd rig, Dino 0.5 in a container of
# its own (Containerfile: Xvfb, PipeWire with a 660 Hz microphone and a
# recorded speaker, dunst), libtacky's side the rig suite
# tests/integration/test_interop_dino.tcl on the webrtc backend with a 440 Hz
# tone for a microphone. Each side's sound is checked at the other: Dino's
# tone in libtacky's audio levels, libtacky's 440 Hz in what Dino played.
#
#   tests/interop/dino/run.sh [suite args, e.g. -match dino-*]
#
# Port 5222: Dino has no port setting, it dials example.local:5222, which its
# container's /etc/hosts puts at 127.0.0.1 (host network). Run it when no
# other rig holds 5222/5280/5347. Everything lands in
# _build/interop-dino/<time>/: dino/ (dino.log = Dino's --print-xmpp,
# notify.log, screenshots, speaker.raw), the suite's log, result.txt.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$root"
IMAGE=${DINO_IMAGE:-localhost/muji-interop-dino:1}
if ! podman image exists "$IMAGE"; then
  podman build -t "$IMAGE" tests/interop/dino
fi
export DINO_IMAGE=$IMAGE
export XMPP_PORT=5222 XMPP_HTTP_PORT=${XMPP_HTTP_PORT:-5280} XMPP_COMPONENT_PORT=${XMPP_COMPONENT_PORT:-5347}
export DINO_RUN=$root/_build/interop-dino/$(date +%Y%m%d-%H%M%S)
mkdir -p "$DINO_RUN/dino"
git -C "$root" describe --always --dirty > "$DINO_RUN/COMMIT" 2>/dev/null || true
exec tests/servers/with_ejabberd.sh tests/interop/dino/inner.sh "$@"
