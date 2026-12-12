#!/usr/bin/env bash
# with_ejabberd.sh — spin up an ejabberd XMPP server for integration testing.
# Usage: tests/servers/with_ejabberd.sh <command> [args...]
#   e.g. tests/servers/with_ejabberd.sh tclsh9.0 tests/run.tcl -integration
# Run from the libtacky root. Needs podman or docker; nothing needs
# root (see _lib.sh). mod_mam runs on SQLite inside the container, as
# anotherim-server deploys it (mnesia for the rest, SQLite for the archive);
# no database server beside it (MySQL until 2026-10-08, which also made two
# ejabberd rigs share one database through host port 3306).
#
# Sign-in (2026-10-05). SASL2 (XEP-0388) and Bind 2 (XEP-0386) are built
# into ejabberd's c2s and need no module; mod_auth_fast adds XEP-0484 FAST
# (HT-SHA-256-NONE/-UNIQ/-ENDP/-EXPR inside the SASL2 offer). OAuth is
# ejabberd's own: ejabberd_oauth serves /oauth/ on 5280 and the tokens it
# issues sign in by the X-OAUTH2 SASL mechanism. ejabberd implements
# neither OAUTHBEARER (RFC 7628, XEP-0493) nor RFC 8414 metadata, RFC 7591
# registration nor XEP-0494 Client Access Management: the suites for those
# are Prosody's (`notEjabberd`). Here an OAuth test signs in with a token
# minted at start-up (XMPP_OAUTH_TOKEN, below), and another drives
# ejabberd's own page (/oauth/authorization_token, the implicit grant) as
# a browser would.
#
# Registration (test_register.tcl): mod_register behind both XEP-0158
# challenges, as anotherim-server runs it: captcha_pow (one hex digit) and
# captcha_cmd. The image has no ImageMagick, so captcha_cmd is a script of
# ours that writes the key it is given into XMPP_CAPTCHA_DIR (mounted into
# the server and, by in_image.sh, into the suites' image) and prints a
# fixed PNG: the suite reads the key back to answer the CAPTCHA right.
# XMPP_NO_CAPTCHA_CMD=1 leaves captcha_cmd out (captcha_pow alone, as
# anotherim-server's prod runs it).
#
# XMPP_IMAGE runs another image in place of the pinned one (a local
# build, localhost/..., is not pulled): anotherim-server's, whose patched
# ejabberd puts captcha_pow's SHA-256 field into a captcha-protected room's
# join challenge too (integration/test_muc_captcha.tcl).
#
# What stays skipped here, and why (2026-11-07, 15 cases with
# anotherim-server's image on the machine, 24 without it):
#   - true lacks of 26.09: OAUTHBEARER, RFC 8414/7591 (test_oauth.tcl,
#     seven cases); XEP-0452 MUC mention notifications (test_muc_mention.tcl).
#   - another server's answer, ejabberd's own case running beside it:
#     an archive without fulltext search (message-int-search-remote-reports-
#     unsupported; ejabberd's SQL archive searches), create-account kept to
#     Prosody's admins (register-invite-int-create-account-is-the-admins-on-
#     prosody), a nick another session holds (groupcall-int-shared-nick:
#     ejabberd's multi-session occupants share it), a server without CSI
#     (csi-resume-002), a separate resource binding step (auth-int-interrupt-
#     004: ejabberd binds inside SASL2, XEP-0386).
#   - opt-in: the slow, strict server of sm-window-shaped-server
#     (XMPP_C2S_RATE and the rest, above: every suite would run at its
#     4000 B/s) and the patched room CAPTCHA of muc-captcha-int-ejabberd-
#     room-proof-of-work-is-solved (XMPP_IMAGE, above).
#   - without anotherim-server's image (EJABBERD_SERVER_IMAGE, below):
#     test_schedule.tcl's five and test_clients.tcl's four.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/_lib.sh"

# ─── Server config ───────────────────────────────────────────────────────────

DISPLAY_NAME="ejabberd"
# Pinned to the release the rig is meant to test (26.09: the :latest this
# machine pulled on 2026-09-29, image 48aa9d77d535, labelled 26.09, which
# the component probe of 2026-10-07 ran against), so a new image cannot
# change the ejabberd_service option syntax or a refusal under the suites
# unnoticed. Move it on purpose.
IMAGE="${XMPP_IMAGE:-ghcr.io/processone/ejabberd:26.09}"
# The image's ebin, where the beams below are mounted: the release's
# directory names its version (ProcessOne's 26.09 image
# /opt/ejabberd-26.09/lib/ejabberd-26.9.0/ebin, anotherim-server's on
# ejabberd master /opt/ejabberd-26.09.179/lib/ejabberd-26.09.179/ebin).
image_ebin() {
  "$CTR" run --rm --entrypoint sh "$1" -c \
    'ls -d /opt/ejabberd-[0-9]*/lib/ejabberd-[0-9]*/ebin | head -n 1' 2>/dev/null
}
MAX_WAIT=90
INTERVAL=2
# The container is named after the rig's client port as well as this
# shell's pid, so the stale sweep of lib_ensure_port_free reaches only
# leftovers of a rig on the same ports, never a rig another checkout runs
# beside this one on its own ports (the old "<server>-test-<pid>" sweep
# removed every running server of that kind).
CONTAINER_NAME="ejabberd-rig-${PORT_HOST}-$$"
TEST_DIR="/tmp/ejabberd-test-$$"

# The Erlang distribution port (see ERL_DIST_PORT below), derived from the
# client port so two ejabberd rigs side by side do not share it.
ERL_DIST_PORT=$((PORT_HOST - 12))
# The XEP-0363 upload listener (https, loopback): XMPP_UPLOAD_PORT, else
# the HTTP port plus 163 (5443 beside 5280, ejabberd's usual pair), so rigs
# side by side with their own XMPP_HTTP_PORT do not share it either.
UPLOAD_PORT_HOST="${XMPP_UPLOAD_PORT:-$((HTTP_PORT_HOST + 163))}"
export XMPP_UPLOAD_PORT="$UPLOAD_PORT_HOST"
# The host the upload slots name (XMPP_UPLOAD_HOST): 127.0.0.1 by default;
# the domain itself for a client that must see the files on the account's
# own server, as a real deployment's are (an automatic download beyond it
# is public-only, and the loopback is no public address). The certificate
# names both; the client then resolves the domain to the loopback itself
# (a container's --add-host).
UPLOAD_HOST="${XMPP_UPLOAD_HOST:-127.0.0.1}"
# The port the slots name (XMPP_UPLOAD_URL_PORT): the listener's by default;
# another for a relay in front of it (a link of a given speed and delay).
UPLOAD_URL_PORT="${XMPP_UPLOAD_URL_PORT:-$UPLOAD_PORT_HOST}"

# A slow, strict server for test_sm_window.tcl (2026-10-30): the c2s
# shaper's rate and burst in bytes (XMPP_C2S_RATE, XMPP_C2S_BURST; 16384
# and 65536 by default, the "normal" shaper) and mod_stream_mgmt's
# max_ack_queue (XMPP_SM_MAX_ACK_QUEUE; ejabberd's 5000 by default). The
# suite runs its shaped case only when they are set, so they go on to it.
C2S_RATE="${XMPP_C2S_RATE:-16384}"
C2S_BURST="${XMPP_C2S_BURST:-65536}"
SM_MAX_ACK_QUEUE="${XMPP_SM_MAX_ACK_QUEUE:-5000}"
export XMPP_C2S_RATE XMPP_C2S_BURST XMPP_SM_MAX_ACK_QUEUE
# The XEP-0065 streamhost of mod_proxy65 (proxy.${DOMAIN}, loopback):
# XMPP_PROXY65_PORT, else the client port plus 555 (5777 beside 5222,
# ejabberd's 7777 moved off the other rigs' ports), or, when that passes
# 65535 (a client port above 64980), the client port less 100 (65122 for
# 65222: a slot no other derived port of a sharded.sh block takes, at its
# steps of 1000 or 200).
PROXY65_PORT_HOST="${XMPP_PROXY65_PORT:-$((PORT_HOST + 555 > 65535 ? PORT_HOST - 100 : PORT_HOST + 555))}"
export XMPP_PROXY65_PORT="$PROXY65_PORT_HOST"

# STUN/TURN (since 1.2.13, ice_relay_only's rig cases): ejabberd_stun on
# the loopback with use_turn, UDP, advertised by mod_stun_disco (XEP-0215)
# with credentials made from its secret: XMPP_TURN_PORT, else the client
# port plus 256 (5478 beside 5222), and the relays it hands out on the ten
# ports from the client port less 32 (5190-5199), which no other offset of
# a rig block shares at sharded.sh's steps of 1000 or 200. TURN relays to
# the loopback only because turn_blacklist is emptied: both peers of a rig
# case are on this host.
TURN_PORT_HOST="${XMPP_TURN_PORT:-$((PORT_HOST + 256))}"
TURN_MIN_PORT=$((PORT_HOST - 32))
TURN_MAX_PORT=$((PORT_HOST - 23))
export XMPP_TURN_PORT="$TURN_PORT_HOST"

# Federation (2026-11-22, MUX's s2s suite): an s2s listener on the
# loopback, XMPP_S2S_PORT, else the client port plus 47 (5269 beside 5222),
# and the way to a peer rig on this host: XMPP_S2S_PEERS names the peer's
# domains ("example.local mux.example.local", space separated), each put
# in the container's /etc/hosts as 127.0.0.1, and XMPP_S2S_PEER_PORT its
# s2s port, which this server dials for every outgoing s2s (ejabberd's one
# outgoing_s2s_port; the peer's domain has no SRV record, and the lookup
# of one fails at once on a host with a resolver). Two rigs name each other, on domains of their own (XMPP_DOMAIN),
# and a stanza from a user of one to a user, room or component of the other
# goes over s2s as between two servers: without TLS (each rig's CA is its
# own, and ejabberd refuses an s2s peer whose certificate it cannot verify,
# "Peer certificate rejected", rather than fall back), authenticated by
# dialback (XEP-0220), on the loopback only.
S2S_PORT_HOST="${XMPP_S2S_PORT:-$((PORT_HOST + 47))}"
export XMPP_S2S_PORT="$S2S_PORT_HOST"
lib_check_ports XMPP_PORT="$PORT_HOST" XMPP_HTTP_PORT="$HTTP_PORT_HOST" \
  XMPP_COMPONENT_PORT="$COMPONENT_PORT_HOST" "Erlang distribution (XMPP_PORT - 12)=$ERL_DIST_PORT" \
  XMPP_UPLOAD_PORT="$UPLOAD_PORT_HOST" XMPP_PROXY65_PORT="$PROXY65_PORT_HOST" \
  XMPP_TURN_PORT="$TURN_PORT_HOST" "TURN relays (XMPP_PORT - 32)=$TURN_MIN_PORT" \
  "TURN relays (XMPP_PORT - 23)=$TURN_MAX_PORT" XMPP_S2S_PORT="$S2S_PORT_HOST"
S2S_PEER_MOUNT=()
OUTGOING_S2S_LINE="# no peer rig (XMPP_S2S_PEERS, XMPP_S2S_PEER_PORT)"
S2S_STARTTLS=optional
if [ -n "${XMPP_S2S_PEERS-}" ]; then
  [ -n "${XMPP_S2S_PEER_PORT-}" ] || { echo "with_ejabberd.sh: XMPP_S2S_PEERS needs XMPP_S2S_PEER_PORT" >&2; exit 1; }
  for h in $XMPP_S2S_PEERS; do S2S_PEER_MOUNT+=(--add-host "$h:127.0.0.1"); done
  OUTGOING_S2S_LINE="outgoing_s2s_port: ${XMPP_S2S_PEER_PORT}"
  S2S_STARTTLS=false
fi
# After a failed outgoing s2s connection ejabberd bounces every stanza to
# that domain (remote-server-timeout) for a random part of
# s2s_max_retry_delay seconds (300 by default, production's): a suite that
# takes the peer down and wants it back within its own time names a
# shorter one, XMPP_S2S_MAX_RETRY_DELAY (MUX's s2s suites).
S2S_RETRY_LINE="# s2s_max_retry_delay: ejabberd's default (XMPP_S2S_MAX_RETRY_DELAY)"
if [ -n "${XMPP_S2S_MAX_RETRY_DELAY-}" ]; then
  S2S_RETRY_LINE="s2s_max_retry_delay: ${XMPP_S2S_MAX_RETRY_DELAY}"
fi

export XMPP_SERVER="ejabberd"
export XMPP_SERVER_CONTAINER="$CONTAINER_NAME"

# Anonymous sign-in (SASL ANONYMOUS, RFC 4505; libtacky's anonymous
# accounts since 1.3.0-rc1, integration/test_anonymous.tcl): on the rig's
# own domain beside the users' method, as the guests design runs it
# (auth_method [mnesia, anonymous], anonymous_protocol sasl_anon; ejabberd
# purges an anonymous user's data when its session ends). Prosody cannot
# mix methods on one host and is not given a guest host: anonymous sign-in
# there is unsupported, and its rig exports no XMPP_ANON_DOMAIN.
export XMPP_ANON_DOMAIN="$DOMAIN"

# ─── Callbacks ───────────────────────────────────────────────────────────────

# "is running in that node", not "started": ejabberd 26.09 answers "The node
# ejabberd@localhost is starting with status: started / ejabberd is not
# running in that node" while its applications are still coming up, and the
# old grep took that for ready (users were then registered against a node
# that dropped them, now and then). The status is read whole before it is
# matched: under pipefail, grep -q leaving at the first line makes the second
# one's write a SIGPIPE (podman exec answers 141), and the check never passed.
_check_ready() {
  local status
  status=$(timeout 20 "$CTR" exec "${CONTAINER_NAME}" ejabberdctl status 2>/dev/null) || return 1
  [[ $status == *"is running in that node"* ]] \
    && lib_port_open "${PORT_HOST}" \
    && lib_port_open "${COMPONENT_PORT_HOST}" \
    && lib_port_open "${UPLOAD_PORT_HOST}" \
    && lib_port_open "${PROXY65_PORT_HOST}" \
    && lib_port_open "${S2S_PORT_HOST}"
}

_register_user() {
  local container="$1" user="$2" domain="$3" pass="$4"
  "$CTR" exec "$container" \
    ejabberdctl register "$user" "$domain" "$pass" >/dev/null 2>/dev/null
}

# ─── Setup ───────────────────────────────────────────────────────────────────

lib_cleanup_stale "$TEST_DIR" "$CONTAINER_NAME"
trap 'lib_cleanup "$CONTAINER_NAME" "$TEST_DIR" "$DISPLAY_NAME"' EXIT INT TERM HUP

if lib_port_open "${UPLOAD_PORT_HOST}"; then
  echo "ERROR: 127.0.0.1:${UPLOAD_PORT_HOST} is already taken (another rig?); set XMPP_UPLOAD_PORT to a free port." >&2
  exit 1
fi
if lib_port_open "${PROXY65_PORT_HOST}"; then
  echo "ERROR: 127.0.0.1:${PROXY65_PORT_HOST} is already taken (another rig?); set XMPP_PROXY65_PORT to a free port." >&2
  exit 1
fi

lib_generate_certs "$TEST_DIR"

# The CAPTCHA stand-in (see the header): the key into the shared dir, a
# fixed 8x8 PNG out.
CAPTCHA_DIR="${TEST_DIR}/captcha"
mkdir -p "$CAPTCHA_DIR"
chmod 777 "$CAPTCHA_DIR"
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR42mM4ISf3Hx9mGBkKAFNGgMEu7XQKAAAAAElFTkSuQmCC' \
  | base64 -d > "${CAPTCHA_DIR}/captcha.png"
cat > "${CAPTCHA_DIR}/captcha.sh" <<'SH'
#!/bin/sh
printf '%s' "$1" > /opt/ejabberd/captcha/key
cat /opt/ejabberd/captcha/captcha.png
SH
chmod 755 "${CAPTCHA_DIR}/captcha.sh"
chmod 644 "${CAPTCHA_DIR}/captcha.png"
export XMPP_CAPTCHA_DIR="$CAPTCHA_DIR"

# ejabberd expects a single PEM file with cert + key combined
cat "${TEST_DIR}/certs/${DOMAIN}.crt" "${TEST_DIR}/certs/${DOMAIN}.key" \
  > "${TEST_DIR}/certs/${DOMAIN}.pem"
chmod 644 "${TEST_DIR}/certs/${DOMAIN}.pem"

# ─── ejabberd config ─────────────────────────────────────────────────────────

# XEP-0356 for the component (XMPP_COMPONENT_PRIVILEGE=1): the roster,
# outgoing messages, the roster's presence and pubsub iqs on a user's
# behalf (a gateway's bookmarks and read points in the user's PEP), what a
# gateway's deployment grants it (anotherim-server's ejabberd.yml). Off by
# default: with it on
# the server sends the component a <message> with its grants on every
# connect, which the component suite does not expect.
PRIVILEGE_YAML=""
if [ "${XMPP_COMPONENT_PRIVILEGE:-0}" = "1" ]; then
  PRIVILEGE_YAML="  mod_privilege:
    iq:
      http://jabber.org/protocol/pubsub:
        both: component_privilege
    roster:
      both: component_privilege
    message:
      outgoing: component_privilege
    presence:
      roster: component_privilege"
fi

# anotherim-server's own modules (2026-11-07): its image (EJABBERD_SERVER_IMAGE,
# dev.another.im/another-im/anotherim-server:latest by default) carries the
# beams of the modules it adds to the release, built against this same
# 26.09. When that image is on this machine (it is never pulled here) and
# EJABBERD_MOD_SCHEDULE / EJABBERD_MOD_CLIENT_ACCESS do not name beams
# already, the rig copies them out of it into its own directory and turns
# them on, so a whole run tests what production runs: mod_schedule with its
# stores (test_schedule.tcl, below) and mod_client_access, XEP-0494 on
# urn:xmpp:cam:0 (test_clients.tcl). EJABBERD_SERVER_IMAGE= (empty) runs
# the release's modules alone, as before. They are mounted at RIG_EBIN, the
# ebin of the image the rig runs. With XMPP_IMAGE given and no
# EJABBERD_SERVER_IMAGE, the modules are XMPP_IMAGE's own (an
# anotherim-server image carries them, built against its own ejabberd;
# another image's are skipped when it has none): beams built against one
# release never go over another's.
SERVER_IMAGE="${EJABBERD_SERVER_IMAGE-${XMPP_IMAGE:-dev.another.im/another-im/anotherim-server:latest}}"
RIG_EBIN=$(image_ebin "$IMAGE")
[ -n "$RIG_EBIN" ] || { echo "with_ejabberd.sh: no /opt/ejabberd-*/lib/ejabberd-*/ebin in $IMAGE" >&2; exit 1; }
if [ -n "$SERVER_IMAGE" ] && { [ -z "${EJABBERD_MOD_SCHEDULE-}" ] || [ -z "${EJABBERD_MOD_CLIENT_ACCESS-}" ]; } \
    && "$CTR" image inspect "$SERVER_IMAGE" >/dev/null 2>&1; then
  beam_dir="${TEST_DIR}/server-beams"
  mkdir -p "$beam_dir"
  if "$CTR" run --rm --user 0:0 --entrypoint sh -v "$beam_dir":/out "$SERVER_IMAGE" -c \
      "ebin=\$(ls -d /opt/ejabberd-[0-9]*/lib/ejabberd-[0-9]*/ebin | head -n 1) \
       && cp \$ebin/mod_schedule*.beam \$ebin/mod_client_access.beam /out/ \
       && { cp \$ebin/mod_guests.beam \$ebin/ejabberd_auth_anonymous.beam /out/ 2>/dev/null || true; } \
       && { cp \$ebin/mod_megolm.beam /out/ 2>/dev/null || true; } \
       && chmod 644 /out/*.beam" >/dev/null 2>&1; then
    [ -n "${EJABBERD_MOD_SCHEDULE-}" ] || [ ! -f "$beam_dir/mod_schedule.beam" ] \
      || EJABBERD_MOD_SCHEDULE="$beam_dir"
    [ -n "${EJABBERD_MOD_CLIENT_ACCESS-}" ] || [ ! -f "$beam_dir/mod_client_access.beam" ] \
      || EJABBERD_MOD_CLIENT_ACCESS="$beam_dir/mod_client_access.beam"
    [ -n "${EJABBERD_MOD_MEGOLM-}" ] || [ ! -f "$beam_dir/mod_megolm.beam" ] \
      || EJABBERD_MOD_MEGOLM="$beam_dir/mod_megolm.beam"
    echo ">>> anotherim-server's modules from ${SERVER_IMAGE}"
  else
    echo "WARNING: could not copy the modules out of ${SERVER_IMAGE}; the release's modules alone" >&2
  fi
fi

# XMPP_ANON_POW=N: the proof of work an anonymous login solves first
# (mux docs/guests.md G2a; the challenge in the stream features'
# <pow xmlns='https://ns.another.im/pow/0' prefix='PREFIX'>SUFFIX</pow>,
# answered pow:PREFIX:SUFFIX:COUNTER). It is anotherim-server's mod_guests'
# option (anonymous_pow, captcha_pow's unit), so it needs that module and the
# patched ejabberd_auth_anonymous it keys guests on, copied out of
# EJABBERD_SERVER_IMAGE above when the image carries them; the module goes
# on with `anonymous_pow: N` and the rig's rooms and component as its
# services (a guest writes nowhere else). Without them the variable is
# dropped with a warning and test_anonymous.tcl's proof-of-work case skips
# (`anonymousPowRig`); unset, mod_guests is not loaded at all.
GUESTS_YAML=""
GUESTS_MOUNT=()
if [ -n "${XMPP_ANON_POW-}" ]; then
  if [ -n "${beam_dir-}" ] && [ -f "$beam_dir/mod_guests.beam" ] && [ -f "$beam_dir/ejabberd_auth_anonymous.beam" ]; then
    ebin=$RIG_EBIN
    GUESTS_MOUNT=(-v "$beam_dir/mod_guests.beam:$ebin/mod_guests.beam:ro"
                  -v "$beam_dir/ejabberd_auth_anonymous.beam:$ebin/ejabberd_auth_anonymous.beam:ro")
    GUESTS_YAML="  mod_guests:
    anonymous_pow: ${XMPP_ANON_POW}
    services:
      - \"conference.${DOMAIN}\"
      - \"${COMPONENT_DOMAIN}\""
    export XMPP_ANON_POW
    echo ">>> mod_guests with anonymous_pow ${XMPP_ANON_POW}"
  else
    echo "WARNING: XMPP_ANON_POW needs mod_guests from anotherim-server's image (EJABBERD_SERVER_IMAGE); the proof-of-work case skips" >&2
    unset XMPP_ANON_POW
  fi
fi

# XEP-0494 Client Access Management (tests/integration/test_clients.tcl):
# EJABBERD_MOD_CLIENT_ACCESS names anotherim-server's mod_client_access.beam
# (ejabberd/modules/mod_client_access), mounted into the image's ebin and
# turned on with its defaults, as production runs it; XMPP_CLIENT_ACCESS=1
# then tells the suites (through LIBTACKY_RUN_ARGS, as in_image.sh's list
# names it not). The release has no such module.
CLIENT_ACCESS_YAML=""
CLIENT_ACCESS_MOUNT=()
if [ -n "${EJABBERD_MOD_CLIENT_ACCESS-}" ]; then
  [ -f "$EJABBERD_MOD_CLIENT_ACCESS" ] || {
    echo "with_ejabberd.sh: EJABBERD_MOD_CLIENT_ACCESS: no file $EJABBERD_MOD_CLIENT_ACCESS" >&2; exit 1; }
  CLIENT_ACCESS_MOUNT=(-v "$(cd "$(dirname "$EJABBERD_MOD_CLIENT_ACCESS")" && pwd)/$(basename "$EJABBERD_MOD_CLIENT_ACCESS")":$RIG_EBIN/mod_client_access.beam:ro)
  CLIENT_ACCESS_YAML="  mod_client_access: {}"
  export XMPP_CLIENT_ACCESS=1
  export LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }-e XMPP_CLIENT_ACCESS=1"
fi

# megolm/0's claim service (libtacky docs/protocol/megolm-0.md §4.1):
# EJABBERD_MOD_MEGOLM names anotherim-server's mod_megolm.beam (taken out of
# EJABBERD_SERVER_IMAGE above when that image has it), mounted into the
# image's ebin and turned on with its defaults; MEGOLM_CLAIM=1 then tells
# the suites (test_megolm_keys.tcl's claimRig: the pool and the server's
# claim; noClaimRig cases skip).
MEGOLM_YAML=""
MEGOLM_MOUNT=()
if [ -n "${EJABBERD_MOD_MEGOLM-}" ]; then
  [ -f "$EJABBERD_MOD_MEGOLM" ] || {
    echo "with_ejabberd.sh: EJABBERD_MOD_MEGOLM: no file $EJABBERD_MOD_MEGOLM" >&2; exit 1; }
  MEGOLM_MOUNT=(-v "$(cd "$(dirname "$EJABBERD_MOD_MEGOLM")" && pwd)/$(basename "$EJABBERD_MOD_MEGOLM")":$RIG_EBIN/mod_megolm.beam:ro)
  MEGOLM_YAML="  mod_megolm: {}"
  export MEGOLM_CLAIM=1
  echo ">>> mod_megolm (megolm/0 claim service)"
fi

# XEP-0421 in the rooms: XMPP_MUC_OCCUPANT_ID=1 turns on ejabberd's
# mod_muc_occupantid (off by default), so a room stamps an occupant-id on what
# it relays and archives and lists the feature, and tells the suites
# (test_catchup_e2e.tcl's mucOccupantId cases, libtacky issue #78).
OCCUPANT_ID_YAML=""
if [ "${XMPP_MUC_OCCUPANT_ID-}" = 1 ]; then
  OCCUPANT_ID_YAML="  mod_muc_occupantid: {}"
  export XMPP_MUC_OCCUPANT_ID=1
  echo ">>> mod_muc_occupantid (XEP-0421 in the rooms)"
fi

# Scheduled messages (https://ns.another.im/schedule/0, tests/integration/
# test_schedule.tcl): EJABBERD_MOD_SCHEDULE names the mod_schedule beams
# built by anotherim-server (ejabberd/modules/mod_schedule: mod_schedule,
# and since feat/schedule a41fe22 its stores mod_schedule_mnesia, the
# default, and mod_schedule_sql), each mounted into the pinned image's ebin
# and the module turned on with its defaults (Mnesia: no SQL to configure);
# XMPP_SCHEDULE=1 then tells the suites. The release image has no such
# module: without anotherim-server's image here (above) it is off. The variable is a directory (every mod_schedule*.beam
# in it), a list of beams, or one mod_schedule.beam (the mod_schedule_*.beam
# beside it come along).
SCHEDULE_YAML=""
SCHEDULE_MOUNT=()
if [ -n "${EJABBERD_MOD_SCHEDULE-}" ]; then
  beams=()
  for b in $EJABBERD_MOD_SCHEDULE; do
    if [ -d "$b" ]; then
      for f in "$b"/mod_schedule*.beam; do [ -f "$f" ] && beams+=("$f"); done
    elif [ -f "$b" ]; then
      beams+=("$b")
      if [ "$(basename "$b")" = mod_schedule.beam ]; then
        for f in "$(dirname "$b")"/mod_schedule_*.beam; do [ -f "$f" ] && beams+=("$f"); done
      fi
    else
      echo "with_ejabberd.sh: EJABBERD_MOD_SCHEDULE: no file or directory $b" >&2; exit 1
    fi
  done
  have=" "
  for f in ${beams[@]+"${beams[@]}"}; do
    name=$(basename "$f")
    case $have in *" $name "*) continue ;; esac
    have="$have$name "
    SCHEDULE_MOUNT+=(-v "$(cd "$(dirname "$f")" && pwd)/$name":$RIG_EBIN/"$name":ro)
  done
  case $have in *" mod_schedule.beam "*) ;; *)
    echo "with_ejabberd.sh: EJABBERD_MOD_SCHEDULE ($EJABBERD_MOD_SCHEDULE) holds no mod_schedule.beam" >&2; exit 1 ;;
  esac
  SCHEDULE_YAML="  mod_schedule: {}"
  export XMPP_SCHEDULE=1
fi

if [ -n "${XMPP_NO_CAPTCHA_CMD-}" ]; then
  CAPTCHA_CMD_LINE="# no captcha_cmd (XMPP_NO_CAPTCHA_CMD)"
else
  CAPTCHA_CMD_LINE="captcha_cmd: /opt/ejabberd/captcha/captcha.sh"
fi
# XMPP_CAPTCHA_LIMIT=N: ejabberd's captcha_limit, at most N CAPTCHA images
# a minute per account (ejabberd_captcha's Limiter, {user, server}: every
# device and every subscribe of the account counts), refused past it with
# resource-constraint "Too many CAPTCHA requests". Only an image is limited,
# so it acts with captcha_cmd alone (integration/test_muc_ghost.tcl).
# Unset: ejabberd's default, infinity.
CAPTCHA_LIMIT_LINE="# no captcha_limit (XMPP_CAPTCHA_LIMIT)"
if [ -n "${XMPP_CAPTCHA_LIMIT-}" ]; then
  CAPTCHA_LIMIT_LINE="captcha_limit: ${XMPP_CAPTCHA_LIMIT}"
fi

cat > "${TEST_DIR}/conf/ejabberd.yml" <<EOF
loglevel: warning

hosts:
  - "${DOMAIN}"

certfiles:
  - /opt/ejabberd/certs/${DOMAIN}.pem

# The users' accounts in mnesia, and SASL ANONYMOUS beside them on the same
# host (XMPP_ANON_DOMAIN above).
auth_method: [mnesia, anonymous]
anonymous_protocol: sasl_anon

sql_type: sqlite
sql_database: /opt/ejabberd/database/ejabberd.sqlite
sql_schema_multihost: true

listen:
  -
    port: ${PORT_HOST}
    ip: "::"
    module: ejabberd_c2s
    max_stanza_size: 262144
    shaper: c2s_shaper
    access: c2s
    starttls: true
    starttls_required: false
  -
    port: ${HTTP_PORT_HOST}
    ip: "::"
    module: ejabberd_http
    request_handlers:
      /admin: ejabberd_web_admin
      /api: mod_http_api
      /bosh: mod_bosh
      /oauth: ejabberd_oauth
      /captcha: ejabberd_captcha
  -
    # XEP-0363's slots (mod_http_upload below), https on the loopback:
    # a client takes no plain http slot. The certificate names 127.0.0.1.
    # /ws is RFC 7395 over the same TLS (wss://127.0.0.1:port/ws), as
    # anotherim-server serves it: SASL there is offered no -PLUS.
    port: ${UPLOAD_PORT_HOST}
    ip: "127.0.0.1"
    module: ejabberd_http
    tls: true
    request_handlers:
      /upload: mod_http_upload
      /ws: ejabberd_http_ws
  -
    # XEP-0114 external components (tacky/xmpp/component's integration suite),
    # on the loopback only: the one component the rig accepts, with the
    # secret _lib.sh exports.
    port: ${COMPONENT_PORT_HOST}
    ip: "127.0.0.1"
    module: ejabberd_service
    access: all
    hosts:
      "${COMPONENT_DOMAIN}":
        password: "${XMPP_COMPONENT_SECRET}"

  -
    # STUN and TURN (see TURN_PORT_HOST above).
    port: ${TURN_PORT_HOST}
    ip: "127.0.0.1"
    transport: udp
    module: ejabberd_stun
    use_turn: true
    turn_ipv4_address: "127.0.0.1"
    turn_min_port: ${TURN_MIN_PORT}
    turn_max_port: ${TURN_MAX_PORT}
    turn_blacklist: []
    auth_type: user
    auth_realm: "${DOMAIN}"

  -
    # Server to server (see S2S_PORT_HOST above), on the loopback: a peer
    # rig on this host.
    port: ${S2S_PORT_HOST}
    ip: "127.0.0.1"
    module: ejabberd_s2s_in

s2s_use_starttls: ${S2S_STARTTLS}
${OUTGOING_S2S_LINE}
${S2S_RETRY_LINE}

# XEP-0158 on registration (see the header): the proof of work, one hex
# digit, and the CAPTCHA stand-in; both in every form.
captcha_pow: 1
${CAPTCHA_CMD_LINE}
${CAPTCHA_LIMIT_LINE}
registration_timeout: infinity

# ejabberd_oauth (see the header): anyone may be issued a token, and a
# client id is not checked against a registered client.
oauth_access: all
oauth_client_id_check: allow

acl:
  local:
    user_regexp: ""
  loopback:
    ip:
      - 127.0.0.0/8
      - ::1/128
  admin:
    user:
      - admin@${DOMAIN}
  # The rig's one component (ejabberd_service above), for mod_privilege.
  component_acl:
    server: "${COMPONENT_DOMAIN}"

access_rules:
  local:
    allow: local
  # mod_privilege names an access rule, not an ACL: with the ACL's name
  # there ejabberd grants nothing ("Granting no permissions"), silently.
  component_privilege:
    allow: component_acl
  c2s:
    deny: blocked
    allow: all
  register:
    allow: all

shaper:
  normal:
    rate: ${C2S_RATE}
    burst_size: ${C2S_BURST}
  fast:
    rate: 50000
    burst_size: 200000

shaper_rules:
  max_user_sessions: 10
  c2s_shaper:
    none: admin
    normal: all
  s2s_shaper: fast

modules:
${PRIVILEGE_YAML}
${SCHEDULE_YAML}
${CLIENT_ACCESS_YAML}
${MEGOLM_YAML}
${GUESTS_YAML}
${OCCUPANT_ID_YAML}
  mod_adhoc: {}
  mod_admin_extra: {}
  # XEP-0484 FAST, offered inside SASL2 (see the header).
  mod_auth_fast: {}
  # XEP-0398 as anotherim-server runs it: mod_avatar converts between the
  # XEP-0084 PEP avatar and the vcard-temp PHOTO both ways (a vcard-temp
  # written without a PHOTO empties the XEP-0084 metadata), advertises
  # urn:xmpp:pep-vcard-conversion:0, and mod_vcard_xupdate stamps the
  # XEP-0153 hash of the stored PHOTO into every presence
  # (integration/test_avatar.tcl's avatar-int-kept-after-*). libtacky's own
  # vcard-temp mirror of a PEP avatar runs on Prosody's rig.
  mod_avatar: {}
  # mod_blocking stores its list as a privacy list; ejabberd refuses to
  # start with the one and not the other.
  mod_blocking: {}
  mod_privacy: {}
  mod_bosh: {}
  mod_caps: {}
  mod_carboncopy: {}
  mod_client_state: {}
  # XEP-0157: romeo and stka (test_stickers.tcl's own account) are the
  # admins a client trusts with the sticker catalogue node they make
  # (stickers.tcl, the audit of 2026-10-26 #17).
  mod_disco:
    server_info:
      -
        modules: all
        name: admin-addresses
        urls:
          - "xmpp:romeo@${DOMAIN}"
          - "xmpp:stka@${DOMAIN}"
  mod_http_api: {}
  # The rooms' admin API commands (get_room_occupants, subscribe_room and
  # the rest, POST /api/...): integration/test_muc_ghost.tcl reads who the
  # room has and makes a subscription as one let through before 1.2.15.
  mod_muc_admin: {}
  # MUC/Sub (urn:xmpp:mucsub:0, test_mucsub.tcl) puts a subscribed room's
  # messages in the subscriber's own archive. default: always archives
  # every message a user receives, the mucsub-wrapped room message among
  # them, so a subscriber that was offline reads what it missed from its
  # own archive. user_mucsub_from_muc_archive: false (ejabberd's default,
  # named so the choice is visible) stores a copy per subscriber at the
  # time the room sends it, rather than synthesising the subscriber's
  # mucsub results from the room archive at query time.
  # archive_muc_as_mucsub: false (the default, 25.10+) keeps a joined
  # subscriber's live groupchat out of its own archive: while joined the
  # room's archive is the record, and the user archive holds only what
  # came as mucsub events.
  mod_mam:
    db_type: sql
    default: always
    user_mucsub_from_muc_archive: false
    archive_muc_as_mucsub: false
  mod_muc:
    host: "conference.@HOST@"
    access:
      - allow
    access_create: local
    access_persistent: local
    access_admin: admin
    access_mam:
      - allow
    # allow_subscription turns MUC/Sub on in every room created with the
    # default options: the room lists urn:xmpp:mucsub:0 in its disco#info
    # and accepts <subscribe/>. It is a room option, not a mod_muc one
    # (26.09's mod_muc refuses an unknown top-level key), so it lives here;
    # the service itself always advertises the feature.
    default_room_options:
      mam: true
      public: true
      persistent: false
      allow_subscription: true
  # XEP-0363 on upload.${DOMAIN} (test_stickers.tcl: a pack's images are
  # uploaded through it), on its https listener above.
  mod_http_upload:
    put_url: "https://${UPLOAD_HOST}:${UPLOAD_URL_PORT}/upload"
    get_url: "https://${UPLOAD_HOST}:${UPLOAD_URL_PORT}/upload"
    docroot: "@HOME@/upload"
    max_size: 10485760
  mod_ping: {}
  mod_time: {}
  # XEP-0215: the STUN/TURN listener above, its TURN credentials made from
  # the secret for each asker (restricted services, short-lived).
  mod_stun_disco:
    offer_local_services: true
    secret: "rig-turn-secret"
    credentials_lifetime: 12h
  mod_private: {}
  # XEP-0065 on proxy.${DOMAIN} (test_jinglefile_s5b.tcl: the proxy
  # candidates of the Jingle SOCKS5 transport, XEP-0260), its streamhost
  # on the loopback, which it also names in its answer.
  mod_proxy65:
    ip: "127.0.0.1"
    hostname: "127.0.0.1"
    port: ${PROXY65_PORT_HOST}
  # XEP-0357: a real server to confirm
  # tacky_push's disco#info + enable/disable against, not just fakepeer.
  mod_push: {}
  mod_pubsub:
    plugins:
      - flat
      - pep
    force_node_config:
      "urn:xmpp:avatar:data":
        persist_items: true
        max_items: 1
        access_model: open
      "urn:xmpp:avatar:metadata":
        persist_items: true
        max_items: 1
        access_model: open
  # XEP-0401 (integration/test_register_invite.tcl): any local user runs
  # urn:xmpp:invite#invite and #create-account.
  mod_invites:
    access_create_account: all
  mod_register:
    ip_access: all
    captcha_protected: true
  mod_roster:
    versioning: true
    store_current_id: true
  # XEP-0220 (see S2S_PORT_HOST above): without the module an s2s stream
  # has no way to authenticate at all between two rigs.
  mod_s2s_dialback: {}
  mod_stream_mgmt:
    max_ack_queue: ${SM_MAX_ACK_QUEUE}
  mod_vcard: {}
  mod_vcard_xupdate: {}

api_permissions:
  "console commands":
    from:
      - ejabberd_ctl
    who: all
    what: "*"
  "admin access":
    who:
      access:
        allow:
          - loopback
    what:
      - "*"
      - "!stop"
      - "!start"
EOF

# ─── Start ejabberd ──────────────────────────────────────────────────────────

lib_pull_image "$IMAGE"

# ERL_DIST_PORT pins the Erlang distribution port so ejabberdctl never spawns
# or asks epmd. The epmd client tries ::1 before 127.0.0.1, and on a host
# with IPv6 disabled by sysctl (no ::1 on lo, an IPv6 default route still
# present) that connect is dropped rather than refused: every epmd call --
# check_start, each status poll, each register -- waited out the full SYN
# retry budget, over two minutes, and the 50s readiness budget could never
# be met. With the port fixed, ejabberd is up in about a second.
"$CTR" run -d \
  --name "${CONTAINER_NAME}" \
  $(lib_net_args) \
  -e ERL_DIST_PORT="${ERL_DIST_PORT}" \
  -v "${TEST_DIR}/conf/ejabberd.yml":/opt/ejabberd/conf/ejabberd.yml:ro \
  -v "${TEST_DIR}/certs":/opt/ejabberd/certs:ro \
  -v "${CAPTCHA_DIR}":/opt/ejabberd/captcha \
  ${SCHEDULE_MOUNT[@]+"${SCHEDULE_MOUNT[@]}"} \
  ${CLIENT_ACCESS_MOUNT[@]+"${CLIENT_ACCESS_MOUNT[@]}"} \
  ${MEGOLM_MOUNT[@]+"${MEGOLM_MOUNT[@]}"} \
  ${GUESTS_MOUNT[@]+"${GUESTS_MOUNT[@]}"} \
  ${S2S_PEER_MOUNT[@]+"${S2S_PEER_MOUNT[@]}"} \
  "${IMAGE}" >/dev/null

lib_wait_for_ready "$DISPLAY_NAME" "$MAX_WAIT" "$INTERVAL" _check_ready "$CONTAINER_NAME"
lib_create_users "$CONTAINER_NAME" _register_user

# An OAuth token for test@, minted here because the suites cannot: they run
# inside the build image (in_image.sh), which has no podman and so no
# ejabberdctl (the page flow is test_oauth.tcl's other ejabberd test).
# sasl_auth is the scope X-OAUTH2 sign-in needs. in_image.sh passes XMPP_OAUTH_TOKEN through; EJABBERD_CONTAINER is
# for a command run on the host.
export EJABBERD_CONTAINER="$CONTAINER_NAME"
# ejabberd master's command (API v4) takes the user and the host apart,
# 26.09's the JID: the first form that succeeds (a refusal is printed on
# stdout too, so only a success's output is read).
oauth_token() {
  local out
  for who in "test ${DOMAIN}" "test@${DOMAIN}"; do
    # shellcheck disable=SC2086
    out=$("$CTR" exec "$CONTAINER_NAME" ejabberdctl oauth_issue_token $who 3600 sasl_auth 2>/dev/null) || continue
    printf '%s\n' "$out" | awk '{print $1; exit}'
    return 0
  done
}
XMPP_OAUTH_TOKEN=$(oauth_token || true)
export XMPP_OAUTH_TOKEN
if [ -z "$XMPP_OAUTH_TOKEN" ]; then
  echo "WARNING: ejabberdctl oauth_issue_token gave no token; the X-OAUTH2 test will fail" >&2
fi

lib_banner "$DISPLAY_NAME"
lib_run_command "$@"
