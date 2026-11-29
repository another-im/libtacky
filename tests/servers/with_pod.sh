#!/usr/bin/env bash
# with_pod.sh -- run a rig in a pod of its own: the server, the OMEMO bot,
# the suite and any peer process join one network namespace (the pod's,
# pasta's copy of the host's addresses) instead of the host's, so a suite
# may cut the calls' UDP there with tc (in_image.sh gives it NET_ADMIN)
# without touching the host or another rig. Outermost in the chain:
#
#   tests/servers/with_pod.sh tests/servers/with_ejabberd.sh \
#       tests/servers/omemo-bot/with_bot.sh tests/servers/crossversion.sh .
#
# Exports RIG_POD (the pod) and RIG_PROBE (a container in it the launchers'
# readiness checks dial from); the pod goes at the end.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_lib.sh"
DOMAIN_NAME=${XMPP_DOMAIN:-example.local}
RIG_POD=${RIG_POD:-libtacky-rig-$$}
RIG_PROBE=$RIG_POD-probe
"$CTR" pod create --name "$RIG_POD" --add-host "$DOMAIN_NAME:127.0.0.1" >/dev/null
trap '"$CTR" pod rm -f "$RIG_POD" >/dev/null 2>&1 || true' EXIT
"$CTR" run -d --name "$RIG_PROBE" --pod "$RIG_POD" libtacky-build:linux sleep infinity >/dev/null
export RIG_POD RIG_PROBE
"$@"
