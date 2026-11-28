#!/usr/bin/env bash
# mux_s2s.sh -- a MUX rig with a federated peer (the OM round's
# integration/test_mux_omemo.tcl, case mux-omemo-7), as the mux repository's
# tests/e2e/run.sh E2E_S2S=1 runs it: a second ejabberd rig on remote.local
# (two accounts, remy and rosa) peered with the first over s2s on the
# loopback (with_ejabberd.sh XMPP_S2S_PEERS), then the first rig with the
# OMEMO bots and the MUX component (with_mux.sh; MUX_SRC as there) and the
# suites. The peer's address reaches the suites as E2E_REMOTE_DOMAIN,
# E2E_REMOTE_PORT and E2E_REMOTE_CA.
#
#   PORT_BASE=51000 MUX_SRC=../wt-mux-om tests/servers/mux_s2s.sh integration/test_mux_omemo.tcl
#
# Ports: base+222 client, +280 HTTP, +347 component, +269 s2s; the peer's
# the same plus 1000. Pick a random base (other lanes run rigs too).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [ "${1-}" = --bridge ]; then
  # Run by the peer rig: hand its address to the suites, then the first
  # rig's chain with the peer's exports taken back out (each rig derives
  # its own ports from its own client port).
  shift
  cadir=$(dirname "$SPOOF_SSL_CERT")
  export LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }-v $cadir:$cadir:ro -e E2E_REMOTE_DOMAIN=$XMPP_DOMAIN -e E2E_REMOTE_PORT=$XMPP_PORT -e E2E_REMOTE_CA=$SPOOF_SSL_CERT"
  echo ">>> peer rig $XMPP_DOMAIN at 127.0.0.1:$XMPP_PORT (s2s $XMPP_S2S_PORT)"
  unset=()
  for v in XMPP_DOMAIN XMPP_PORT XMPP_HTTP_PORT XMPP_COMPONENT_PORT XMPP_COMPONENT_DOMAIN XMPP_UPLOAD_PORT \
           XMPP_PROXY65_PORT XMPP_TURN_PORT XMPP_S2S_PORT XMPP_S2S_PEERS XMPP_S2S_PEER_PORT XMPP_USERS \
           XMPP_SERVER XMPP_SERVER_CONTAINER EJABBERD_CONTAINER XMPP_OAUTH_TOKEN XMPP_CAPTCHA_DIR SPOOF_SSL_CERT \
           XMPP_C2S_RATE XMPP_C2S_BURST XMPP_SM_MAX_ACK_QUEUE XMPP_CLIENT_ACCESS XMPP_SCHEDULE \
           XMPP_ANON_DOMAIN EJABBERD_SERVER_IMAGE; do
    unset+=(-u "$v")
  done
  # shellcheck disable=SC2086
  exec env "${unset[@]}" ${MUX_S2S_RIG_ENV:?} "$@"
fi
base=${PORT_BASE:?PORT_BASE names the first rig port base}
pb=$((base + 1000))
dom=${XMPP_COMPONENT_DOMAIN:-mux.example.local}
export MUX_S2S_RIG_ENV="XMPP_DOMAIN=example.local XMPP_PORT=$((base + 222)) XMPP_HTTP_PORT=$((base + 280)) XMPP_COMPONENT_PORT=$((base + 347)) XMPP_S2S_PORT=$((base + 269)) XMPP_COMPONENT_DOMAIN=$dom XMPP_S2S_PEERS=remote.local XMPP_S2S_PEER_PORT=$((pb + 269)) XMPP_S2S_MAX_RETRY_DELAY=15"
cd "$here/../.."
exec env XMPP_DOMAIN=remote.local XMPP_PORT=$((pb + 222)) XMPP_HTTP_PORT=$((pb + 280)) XMPP_COMPONENT_PORT=$((pb + 347)) \
  XMPP_S2S_PORT=$((pb + 269)) XMPP_COMPONENT_DOMAIN=component.remote.local "XMPP_USERS=remy:remypass rosa:rosapass" \
  "XMPP_S2S_PEERS=example.local $dom" XMPP_S2S_PEER_PORT=$((base + 269)) EJABBERD_SERVER_IMAGE= \
  tests/servers/with_ejabberd.sh "$here/mux_s2s.sh" --bridge \
  tests/servers/with_ejabberd.sh tests/servers/omemo-bot/with_bot.sh tests/servers/with_mux.sh "$@"
