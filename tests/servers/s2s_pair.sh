#!/usr/bin/env bash
# s2s_pair.sh -- two rigs federated over s2s on the loopback, the suites run
# against the first with the second's address in hand: a peer rig on
# remote.local (PEER: ejabberd, the default, or prosody; a few accounts of
# its own, XMPP_USERS) dialled by the first rig (MAIN: openfire, the
# default, ejabberd or prosody, on example.local with the OMEMO bots), each
# naming the other in XMPP_S2S_PEERS. The peer's address reaches the suites
# as E2E_REMOTE_DOMAIN, E2E_REMOTE_PORT, E2E_REMOTE_CA and
# E2E_REMOTE_SERVER, as tests/servers/mux_s2s.sh hands them over.
#
#   PORT_BASE=52000 PEER=prosody MAIN=openfire tests/servers/s2s_pair.sh \
#       tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration integration/test_catchup_e2e.tcl
#
# Ports: base+222 client, +280 HTTP, +347 component, +269 s2s for the first
# rig; the peer's the same plus 1000. A main Openfire runs with a
# production server's offline store (XMPP_OFFLINE=store_and_bounce) unless
# XMPP_OFFLINE says otherwise. Pick a base no other lane uses (the
# continuous gate owns 42000-44999).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [ "${1-}" = --bridge ]; then
  # Run by the peer rig: hand its address to the suites, then the first
  # rig's chain with the peer's exports taken back out (each rig derives
  # its own ports from its own client port).
  shift
  cadir=$(dirname "$SPOOF_SSL_CERT")
  export LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }-v $cadir:$cadir:ro -e E2E_REMOTE_DOMAIN=$XMPP_DOMAIN -e E2E_REMOTE_PORT=$XMPP_PORT -e E2E_REMOTE_CA=$SPOOF_SSL_CERT -e E2E_REMOTE_SERVER=$XMPP_SERVER -e E2E_REMOTE_HTTP_PORT=$XMPP_HTTP_PORT"
  echo ">>> peer rig $XMPP_SERVER $XMPP_DOMAIN at 127.0.0.1:$XMPP_PORT (s2s $XMPP_S2S_PORT)"
  unset=()
  for v in XMPP_DOMAIN XMPP_PORT XMPP_HTTP_PORT XMPP_COMPONENT_PORT XMPP_COMPONENT_DOMAIN XMPP_UPLOAD_PORT \
           XMPP_PROXY65_PORT XMPP_TURN_PORT XMPP_S2S_PORT XMPP_S2S_PEERS XMPP_S2S_PEER_PORT XMPP_USERS \
           XMPP_SERVER XMPP_SERVER_CONTAINER EJABBERD_CONTAINER XMPP_OAUTH_TOKEN XMPP_CAPTCHA_DIR SPOOF_SSL_CERT \
           XMPP_C2S_RATE XMPP_C2S_BURST XMPP_SM_MAX_ACK_QUEUE XMPP_CLIENT_ACCESS XMPP_SCHEDULE \
           XMPP_ANON_DOMAIN EJABBERD_SERVER_IMAGE XMPP_NO_SASL2 XMPP_UPLOAD_HOST; do
    unset+=(-u "$v")
  done
  # shellcheck disable=SC2086
  exec env "${unset[@]}" ${S2S_PAIR_RIG_ENV:?} "$@"
fi
base=${PORT_BASE:?PORT_BASE names the first rig port base}
pb=$((base + 1000))
main=${MAIN:-openfire}
peer=${PEER:-ejabberd}
case $main in openfire|ejabberd|prosody) ;; *) echo "s2s_pair.sh: MAIN is openfire, ejabberd or prosody" >&2; exit 2 ;; esac
case $peer in ejabberd|prosody|openfire) ;; *) echo "s2s_pair.sh: PEER is ejabberd, prosody or openfire" >&2; exit 2 ;; esac
if [ "$peer" = openfire ]; then
  # Openfire's domain is its image's (example.local, set up at build time):
  # it can only be the first rig.
  echo "s2s_pair.sh: Openfire is the first rig (MAIN), on example.local; PEER is ejabberd or prosody" >&2
  exit 2
fi
# The first rig's own domains the peer dials: the accounts and the rooms.
main_domains="example.local conference.example.local"
offline=""
[ "$main" = openfire ] && offline="XMPP_OFFLINE=${XMPP_OFFLINE:-store_and_bounce}"
export S2S_PAIR_RIG_ENV="XMPP_DOMAIN=example.local XMPP_PORT=$((base + 222)) XMPP_HTTP_PORT=$((base + 280)) XMPP_COMPONENT_PORT=$((base + 347)) XMPP_S2S_PORT=$((base + 269)) XMPP_S2S_PEERS=remote.local XMPP_S2S_PEER_PORT=$((pb + 269)) XMPP_S2S_MAX_RETRY_DELAY=15 $offline"
cd "$here/../.."
exec env XMPP_DOMAIN=remote.local XMPP_PORT=$((pb + 222)) XMPP_HTTP_PORT=$((pb + 280)) XMPP_COMPONENT_PORT=$((pb + 347)) \
  XMPP_S2S_PORT=$((pb + 269)) XMPP_COMPONENT_DOMAIN=component.remote.local \
  "XMPP_USERS=${PEER_USERS:-remy:remypass rosa:rosapass e2er:e2erpass e2es:e2espass}" \
  "XMPP_S2S_PEERS=$main_domains" XMPP_S2S_PEER_PORT=$((base + 269)) XMPP_S2S_MAX_RETRY_DELAY=15 \
  EJABBERD_SERVER_IMAGE= PROSODY_MODULES_CACHE="${PROSODY_MODULES_CACHE:-}" \
  "tests/servers/with_${peer}.sh" "$here/s2s_pair.sh" --bridge \
  "tests/servers/with_${main}.sh" tests/servers/omemo-bot/with_bot.sh "$@"
