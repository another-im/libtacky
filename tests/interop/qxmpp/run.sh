#!/usr/bin/env bash
# run.sh -- Automatic Trust Management (XEP-0434, XEP-0450) and the Trust
# Message URI between libtacky and QXmpp, whose OMEMO 2 and ATM Kaidan runs
# on, both headless on this machine: the ejabberd rig (or, with
# QXMPP_SERVER=prosody, Prosody's), QXmpp in a container of its own
# (Containerfile, qx-atm.cpp), libtacky's side the rig suite
# tests/integration/test_interop_qxmpp.tcl.
#
#   tests/interop/qxmpp/run.sh [suite args, e.g. -match qxmpp-*]
#
# XMPP_PORT, XMPP_HTTP_PORT and XMPP_COMPONENT_PORT as any rig's. Everything
# lands in _build/interop-qxmpp/<time>/: qx/ (what each QXmpp device wrote
# and read), the suite's log.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$root"
IMAGE=${QXMPP_IMAGE:-localhost/interop-qxmpp:1}
if ! podman image exists "$IMAGE"; then
  podman build -t "$IMAGE" tests/interop/qxmpp
fi
export QXMPP_IMAGE=$IMAGE
export QXMPP_RUN=$root/_build/interop-qxmpp/$(date +%Y%m%d-%H%M%S)
mkdir -p "$QXMPP_RUN/qx"
git -C "$root" describe --always --dirty > "$QXMPP_RUN/COMMIT" 2>/dev/null || true
exec "tests/servers/with_${QXMPP_SERVER:-ejabberd}.sh" tests/interop/qxmpp/inner.sh "$@"
