#!/usr/bin/env bash
# in_image.sh — run <command> inside libtacky's build image (docker/run.sh)
# on the host's network, with what the server launchers export passed in.
#
# Usage, from the libtacky root:
#   tests/servers/with_prosody.sh tests/servers/omemo-bot/with_bot.sh \
#       tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration
#
# The launchers run on the host (they start containers), and the image is
# the one place with the Tcl 9 extensions the suites load. The server and
# the bot listen on the host's loopback (--network host), so the image joins
# that network; the CA the launcher generated lives outside the checkout, so
# its directory is mounted at the same path, and SPOOF_SSL_CERT means the
# same file inside.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

# In a rig's own pod (with_pod.sh) the suite joins it instead, allowed to
# shape the pod's traffic (NET_ADMIN, for tc), and is told so.
if [ -n "${RIG_POD-}" ]; then
  run_args=(--pod "$RIG_POD" --cap-add NET_ADMIN -e RIG_POD="$RIG_POD")
else
  run_args=(--network host)
fi
for v in XMPP_SERVER SPOOF_SSL_CERT XMPP_CONNECT_HOST XMPP_PORT XMPP_HTTP_PORT \
         XMPP_COMPONENT_PORT XMPP_COMPONENT_SECRET XMPP_COMPONENT_DOMAIN XMPP_UPLOAD_PORT XMPP_ADMIN_PORT XMPP_ADMIN_SECRET XMPP_WS_URL XMPP_UPLOAD_HOST XMPP_PROXY65_PORT XMPP_S2S_PORT XMPP_DOMAIN \
         OMEMO_BOT_JID OMEMO_BOT_PASSWORD OMEMO_BOT_CONTAINER \
         OMEMO_BOT_LEGACY_JID OMEMO_BOT_V2_JID OMEMO_BOT_DUAL_JID \
         XMPP_OAUTH_TOKEN XMPP_CAPTCHA_DIR XMPP_CAPTCHA_LIMIT SUITE_TIMES \
         XMPP_C2S_RATE XMPP_C2S_BURST XMPP_SM_MAX_ACK_QUEUE XMPP_TURN_PORT XMPP_ANON_DOMAIN XMPP_ANON_POW XMPP_ANON_SASL2 XMPP_NO_SASL2 XMPP_OPENFIRE_OURS XMPP_OFFLINE \
         XMPP_APUSH XMPP_PUSH_RULES RIG_RESTARTS PUSH_AWAY_S MEGOLM_CLAIM MEGOLM_FORCE MEGOLM_DEBUG MUX_MEGOLM XMPP_MUC_OCCUPANT_ID XMPP_MUC_RATE_SET; do
  if [ -n "${!v-}" ]; then run_args+=(-e "$v=${!v}"); fi
done
# Upload slots that name a host (XMPP_UPLOAD_HOST, the domain as a real
# deployment's) rather than the loopback: that name is the loopback here.
if [ -n "${XMPP_UPLOAD_HOST-}" ] && ! [[ $XMPP_UPLOAD_HOST =~ ^[0-9.]+$ ]]; then
  run_args+=(--add-host "$XMPP_UPLOAD_HOST:127.0.0.1")
fi
if [ -n "${SPOOF_SSL_CERT-}" ]; then
  certs=$(dirname "$SPOOF_SSL_CERT")
  run_args+=(-v "$certs:$certs:ro")
fi

# The ejabberd rig's CAPTCHA stand-in writes its key there (with_ejabberd.sh).
if [ -n "${XMPP_CAPTCHA_DIR-}" ]; then
  run_args+=(-v "$XMPP_CAPTCHA_DIR:$XMPP_CAPTCHA_DIR:ro")
fi

# docker/run.sh splits LIBTACKY_RUN_ARGS on spaces; none of these has one.
LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }${run_args[*]}" \
  exec "$root/docker/run.sh" "$@"
