#!/usr/bin/env bash
# with_openfire.sh — spin up an Openfire XMPP server for integration testing.
# Usage: tests/servers/with_openfire.sh <command> [args...]
#   e.g. XMPP_PORT=25222 XMPP_HTTP_PORT=25280 XMPP_COMPONENT_PORT=25347 \
#        tests/servers/with_openfire.sh tests/servers/omemo-bot/with_bot.sh \
#        tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration
# Run from the libtacky root. Needs podman or docker; nothing needs root
# (see _lib.sh).
#
# One container, in a network namespace of its own: Openfire keeps
# everything in its embedded HSQLDB, so nothing runs beside it. Its ports
# are published on the host's loopback only (the client port, BOSH on
# XMPP_HTTP_PORT, its https twin on XMPP_UPLOAD_PORT where the upload slots
# point, the component listener, the XEP-0065 proxy on XMPP_PROXY65_PORT);
# the admin console (9090, where the REST
# API plugin answers) and the connection-manager
# ports stay inside, so an Openfire rig beside the Prosody, ejabberd and
# MongooseIM ones, or another Openfire rig on other ports, shares nothing
# with them.
#
# The image is Openfire 5.1.2 from its release tarball
# (tests/servers/openfire/Dockerfile: Ignite Realtime publish no server
# image), set up once at build time by Openfire's own autosetup, tagged by
# what goes into it as the OMEMO bot's image is, built on first use and
# cached. A rig's ports and secrets go into the database before the server
# starts (openfire/OfProps.java: many of Openfire's keys are read from the
# database alone), its certificate into the keystore, and its accounts in
# through the REST API plugin (openfire/of-register) once it is up.
#
# OPENFIRE_IMAGE names an anotherim-server Openfire image (localhost/...:tag,
# already here) to run in place of the plain 5.1.2: openfire/ours.sh. The
# suites are told so (XMPP_OPENFIRE_OURS=1): their `notPlainOpenfire` cases
# run on it, their `notOpenfire` ones on neither.
#
# What plain 5.1.2 has, and what it has not:
#   - classic XEP-0045 MUC at conference.<domain> with XEP-0421 occupant
#     ids, a XEP-0359 stanza-id on room messages and MAM on rooms (the
#     monitoring plugin); no MUC/Sub, no XEP-0317 hats, no XEP-0425
#     moderation, no XEP-0452 mention notifications;
#   - PEP and a pubsub.<domain> service, XEP-0398 avatar conversion;
#   - XEP-0363 from the httpfileupload plugin on BOSH's https listener,
#     XEP-0357 push (pushnotification), XEP-0114 components (the rig's is
#     gateway.<domain>: component.<domain> is Openfire's own);
#   - SASL1 with SCRAM-SHA-1(-PLUS), resource binding, SM with resumption,
#     CSI, carbons, blocking, vCard, roster versioning, XEP-0077;
#   - none of SASL2, Bind 2 or FAST, OAuth sign-in, XEP-0494, XEP-0158 on
#     registration, XEP-0401 invitations, XEP-0215 external services,
#     subscription pre-approval or XEP-0313 preferences.
#
# Openfire's own faults the suites ran into (2026-11-07, 5.1.2), each where
# it bites:
#   - pubsub#max_items "max" never answered (fixed upstream, OF-3416, in
#     the image: openfire/patches/), and still failed as a publish-options
#     precondition against a node's number (test_mds);
#   - one-to-one messages get no XEP-0359 stanza-id though the account
#     advertises urn:xmpp:mam:2, and a forged one goes through
#     (test_message, test_mds); the account archive orders by sentDate
#     while paging by messageID, which under concurrent senders can skip a
#     message at a page's edge; the room archive answers the log's numeric
#     id as <result id> for messages whose stanza-id and RSM first/last
#     are UUIDs, and orders a page by the millisecond (test_catchup_rooms,
#     test_tier_keep, test_album);
#   - XEP-0334 hints ignored: OTR and <no-store/> messages archived, the
#     bodiless <store/> one not (test_otr; test_flaky_send turns off the
#     XEP-0466 timer test_ephemeral's archive leaves behind);
#   - a XEP-0191 block listed but not applied to the blocked JID's
#     messages (test_blocking);
#   - a pubsub member affiliation stored as outcast (test_mood_geoloc),
#     PEP notifications filtered by caps even for explicit subscribers
#     (test_microblog), the vCard converter ignoring an empty <metadata/>
#     (test_avatar), a node's own configuration form refused back
#     (libtacky retries with its fields alone, pubsub.tcl);
#   - a component's second stream on a taken domain closed with no stream
#     error (test_component); two sessions under one room nick renamed
#     together (test_muc_own_nick);
#   - an offline store flushed at presence with no stanza-id and in no
#     order within a millisecond, its copies archived twice: off here
#     (xmpp.offline.type=drop), as the other rigs have none.
# And (2026-11-07, at 1.2.0): a pubsub member still refused a whitelist
#   node's items after a result for its affiliation (test_pep_access); a
#   visitor's voice request refused with bad-request (test_muc_config); a
#   <private/> message carbon-copied all the same (XEP-0280 §6,
#   test_two_devices); a one-to-one message with no id of its own and no
#   live stanza-id, which nothing names in the archive, so a row deleted
#   here comes back with it (each copy answered twice besides,
#   test_message_delete); no XEP-0425 moderation (test_retraction).
# And (2026-12-09, test_catchup_e2e.tcl, from the source of 5.1.2 and its
#   monitoring 2.8.0 and pushnotification 1.1.1 plugins): the archive keeps
#   only messages with a <body/> (ArchiveInterceptor), whatever their hints;
#   PEP notifications go out untyped; the offline store (store_and_bounce,
#   100 KB a user by default) bounces what is over its quota though the
#   archive kept it; a session it could not resume has its unacknowledged
#   messages routed on (StreamManager onClose) with a <delay/> of its own,
#   to the offline store or a new session; and the push plugin pushes for
#   every message with a body delivered to a session, online or not.
#   XMPP_OFFLINE and XMPP_S2S_PEERS (above) put the store and federation in.
# And (2026-11-30, rc11): a room keeps stamping stanza-ids with
#   muc#roomconfig_enablelogging 0, and its form has no other archive
#   field, so no room here goes without them (test_muc_readers).
# And (2026-12-14): the archive's body-only rule above, with the offline
#   store off, keeps every bodiless message from a session that was away:
#   XEP-0353 call messages (test_calls_elsewhere), XEP-0450 trust
#   messages (test_omemo_atm), Megolm to-device keys (test_megolm_keys,
#   test_megolm_todevice) and pin markers (test_shared_pins); the missing
#   one-to-one stanza-id leaves XEP-0490 nothing to name (test_wake_unread);
#   an instant room shows real JIDs to anyone (test_muc_edit makes its
#   room semi-anonymous); a roster name's newline turned into a space
#   (test_special_jids).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Openfire's internal component manager answers as component.<domain>
# itself (InternalComponentManager's serviceAddress, fixed in its code), and
# refuses an external component for that domain as already taken, so the
# rig's component is gateway.<domain> (_lib.sh, helpers.tcl).
export XMPP_COMPONENT_DOMAIN="${XMPP_COMPONENT_DOMAIN:-gateway.example.local}"
source "${SCRIPT_DIR}/_lib.sh"

# ─── Server config ───────────────────────────────────────────────────────────

DISPLAY_NAME="Openfire"
# Tagged by what goes into it (see the header), so rigs of different
# checkouts side by side never retag each other's image mid-run.
IMAGE="tacky-openfire:$(cat "$SCRIPT_DIR"/openfire/Dockerfile "$SCRIPT_DIR"/openfire/OfProps.java \
  "$SCRIPT_DIR"/openfire/of-entrypoint "$SCRIPT_DIR"/openfire/of-register \
  "$SCRIPT_DIR"/openfire/patches/*.patch | sha256sum | cut -c1-12)"
# XMPP_OPENFIRE_STOCK=1: 5.1.2 without the patches, as people run it. The
# OMEMO bot does not get its bundle out there; our own clients must.
OF_PATCHED=1
if [ "${XMPP_OPENFIRE_STOCK-}" = 1 ]; then IMAGE="${IMAGE}-stock"; OF_PATCHED=0; fi
MAX_WAIT=120
INTERVAL=2
CONTAINER_NAME="openfire-rig-${PORT_HOST}-$$"
TEST_DIR="/tmp/openfire-test-$$"
# The REST API plugin's shared secret (the admin console's loopback only).
RESTAPI_SECRET="tacky-rig-restapi-secret"

# BOSH's https twin, where the upload slots point (the httpfileupload
# plugin serves them on Openfire's HTTP-bind listeners): XMPP_UPLOAD_PORT,
# else the HTTP port plus 163, as the ejabberd rig derives its own.
UPLOAD_PORT_HOST="${XMPP_UPLOAD_PORT:-$((HTTP_PORT_HOST + 163))}"
export XMPP_UPLOAD_PORT="$UPLOAD_PORT_HOST"

# Federation with a peer rig on this host (tests/servers/s2s_pair.sh, as
# with_ejabberd.sh's and with_prosody.sh's XMPP_S2S_PEERS have it): an s2s
# listener XMPP_S2S_PORT, else the client port plus 47, published on the
# loopback; XMPP_S2S_PEERS names the peer's domains and XMPP_S2S_PEER_PORT
# its s2s port, which Openfire dials for each of them (dnsutil.dnsOverride:
# no SRV lookup) at 127.0.0.1 inside its own namespace, forwarded to the
# host's loopback by pasta (-T). In the clear (each rig's CA is its own)
# and authenticated by dialback, as the other rigs do it. Without
# XMPP_S2S_PEERS: no s2s at all.
S2S_PORT_HOST="${XMPP_S2S_PORT:-$((PORT_HOST + 47))}"
# The admin port with the REST API, published on the loopback for the cases
# that end a session from the server's side (helpers.tcl end_session):
# XMPP_ADMIN_PORT, else the HTTP port plus 110.
ADMIN_PORT_HOST="${XMPP_ADMIN_PORT:-$((HTTP_PORT_HOST + 110))}"
export XMPP_ADMIN_PORT="$ADMIN_PORT_HOST" XMPP_ADMIN_SECRET="$RESTAPI_SECRET"
# The XEP-0065 streamhost of Openfire's file-transfer proxy (proxy.<domain>,
# loopback): XMPP_PROXY65_PORT, else the client port plus 555 (or less
# 100 past 65535), as with_ejabberd.sh derives its own.
PROXY65_PORT_HOST="${XMPP_PROXY65_PORT:-$((PORT_HOST + 555 > 65535 ? PORT_HOST - 100 : PORT_HOST + 555))}"
export XMPP_PROXY65_PORT="$PROXY65_PORT_HOST"
lib_check_ports XMPP_PORT="$PORT_HOST" XMPP_HTTP_PORT="$HTTP_PORT_HOST" \
  XMPP_COMPONENT_PORT="$COMPONENT_PORT_HOST" XMPP_UPLOAD_PORT="$UPLOAD_PORT_HOST" \
  XMPP_S2S_PORT="$S2S_PORT_HOST" XMPP_PROXY65_PORT="$PROXY65_PORT_HOST" \
  XMPP_ADMIN_PORT="$ADMIN_PORT_HOST"
S2S_PROPS="xmpp.server.socket.active=false"
S2S_NET=()
S2S_PUBLISH=()
if [ -n "${XMPP_S2S_PEERS-}" ]; then
  [ -n "${XMPP_S2S_PEER_PORT-}" ] || { echo "with_openfire.sh: XMPP_S2S_PEERS needs XMPP_S2S_PEER_PORT" >&2; exit 1; }
  export XMPP_S2S_PORT="$S2S_PORT_HOST"
  override=""
  for h in $XMPP_S2S_PEERS; do override="${override}{${h},127.0.0.1:${XMPP_S2S_PEER_PORT}}"; done
  S2S_PROPS="xmpp.server.socket.active=true
xmpp.server.socket.port=${S2S_PORT_HOST}
xmpp.server.tls.policy=disabled
xmpp.server.dialback.enabled=true
xmpp.server.certificate.verify=false
xmpp.server.certificate.accept-selfsigned=true
dnsutil.dnsOverride=${override}"
  S2S_NET=(--network "pasta:-T,${XMPP_S2S_PEER_PORT}")
  S2S_PUBLISH=(-p "127.0.0.1:${S2S_PORT_HOST}:${S2S_PORT_HOST}")
fi

# The offline store (XMPP_OFFLINE, Openfire's xmpp.offline.type): drop by
# default, as the other rigs keep none (see the header's last fault);
# store_and_bounce is a production Openfire's default, with its 100 KB a user
# (xmpp.offline.quota, XMPP_OFFLINE_QUOTA), which test_catchup_e2e.tcl's
# cases run against (tests/servers/s2s_pair.sh sets it).
# Our image keeps its own (store_and_drop, 1 MiB) unless XMPP_OFFLINE says
# otherwise (openfire/ours.sh).
OFFLINE_TYPE="${XMPP_OFFLINE:-drop}"
OFFLINE_QUOTA="${XMPP_OFFLINE_QUOTA:-102400}"
[ -n "${OPENFIRE_IMAGE-}" ] || export XMPP_OFFLINE="$OFFLINE_TYPE"

export XMPP_SERVER="openfire"
if [ -n "${OPENFIRE_IMAGE-}" ]; then
  export XMPP_OPENFIRE_OURS=1
  # The image has no XEP-0065 proxy, on purpose.
  unset XMPP_PROXY65_PORT
  # Guests (SASL ANONYMOUS on the domain itself), behind a proof of work.
  export XMPP_ANON_DOMAIN="$DOMAIN" XMPP_ANON_POW="${XMPP_ANON_POW:-1}"
else
  # No SASL2 in Openfire (5.1.2): the accounts sign in with sasl2 0
  # (helpers.tcl server_tacky).
  export XMPP_NO_SASL2=1
fi
export XMPP_SERVER_CONTAINER="$CONTAINER_NAME"

# ─── Callbacks ───────────────────────────────────────────────────────────────

# The REST API answering means the plugins are loaded (it is the last
# thing the accounts need); the ports are checked from the host's side,
# through the publishing.
_check_ready() {
  [ "$(timeout 10 "$CTR" exec "${CONTAINER_NAME}" curl -s -o /dev/null -w '%{http_code}' \
      -H "Authorization: ${RESTAPI_SECRET}" \
      http://127.0.0.1:9090/plugins/restapi/v1/users/admin 2>/dev/null)" = 200 ] \
    && lib_port_open "${PORT_HOST}" \
    && lib_port_open "${COMPONENT_PORT_HOST}" \
    && lib_port_open "${HTTP_PORT_HOST}" \
    && lib_port_open "${UPLOAD_PORT_HOST}" \
    && { [ -z "${XMPP_S2S_PEERS-}" ] || lib_port_open "${S2S_PORT_HOST}"; }
}

_register_user() {
  local container="$1" user="$2" domain="$3" pass="$4"
  "$CTR" exec "$container" of-register "$user" "$domain" "$pass" >/dev/null 2>&1
}

# ─── Setup ───────────────────────────────────────────────────────────────────

lib_cleanup_stale "$TEST_DIR" "$CONTAINER_NAME"
if [ -n "${OPENFIRE_IMAGE-}" ]; then
  source "${SCRIPT_DIR}/openfire/ours.sh"
  trap ours_cleanup EXIT INT TERM HUP
else
  trap 'lib_cleanup "$CONTAINER_NAME" "$TEST_DIR" "$DISPLAY_NAME"' EXIT INT TERM HUP
fi

if lib_port_open "${UPLOAD_PORT_HOST}"; then
  echo "ERROR: 127.0.0.1:${UPLOAD_PORT_HOST} is already taken (another rig?); set XMPP_UPLOAD_PORT to a free port." >&2
  exit 1
fi

lib_generate_certs "$TEST_DIR"

if [ -n "${OPENFIRE_IMAGE-}" ]; then
  ours_start
else
# The keystore's import (of-entrypoint), Openfire's default password.
openssl pkcs12 -export -passout pass:changeit -name "${DOMAIN}" \
  -inkey "${TEST_DIR}/certs/${DOMAIN}.key" -in "${TEST_DIR}/certs/${DOMAIN}.crt" \
  -certfile "${TEST_DIR}/certs/ca.crt" -out "${TEST_DIR}/conf/server.p12"
chmod 644 "${TEST_DIR}/conf/server.p12"

# ─── Openfire properties ─────────────────────────────────────────────────────

cat > "${TEST_DIR}/conf/props" <<PROPS
# c2s with STARTTLS on the rig's port; no direct TLS; s2s only with a peer
# rig (XMPP_S2S_PEERS above).
xmpp.socket.plain.port=${PORT_HOST}
xmpp.socket.ssl.active=false
${S2S_PROPS}
xmpp.multiplex.socket.active=false
xmpp.proxy.enabled=true
xmpp.proxy.port=${PROXY65_PORT_HOST}
xmpp.proxy.externalip=127.0.0.1
# XEP-0114: any component domain, with _lib.sh's secret.
xmpp.component.socket.active=true
xmpp.component.socket.port=${COMPONENT_PORT_HOST}
xmpp.component.defaultSecret=${XMPP_COMPONENT_SECRET}
xmpp.component.permission=blacklist
# BOSH and its https twin (the upload slots).
httpbind.enabled=true
httpbind.port.plain=${HTTP_PORT_HOST}
httpbind.port.secure=${UPLOAD_PORT_HOST}
# XEP-0363's slots on the loopback, with the rig's certificate.
plugin.httpfileupload.announcedWebProtocol=https
plugin.httpfileupload.announcedWebHost=127.0.0.1
plugin.httpfileupload.announcedWebPort=${UPLOAD_PORT_HOST}
plugin.httpfileupload.maxFileSize=10485760
# The accounts (of-register). The plugin exempts its path from the admin
# console's login by a wildcard, which Openfire honours only when told to.
adminConsole.access.allow-wildcards-in-excludes=true
plugin.restapi.enabled=true
plugin.restapi.httpAuth=secret
plugin.restapi.secret=${RESTAPI_SECRET}
register.inband=true
# No offline store by default, as on the other rigs (no mod_offline): MAM is
# what a client catches up from. Openfire's flood of stored messages at the
# first presence carries no stanza-id and comes in no fixed order within one
# millisecond (ofOffline ORDER BY creationDate), beside the archive walk.
# XMPP_OFFLINE (above) puts a production server's store back.
xmpp.offline.type=${OFFLINE_TYPE}
xmpp.offline.quota=${OFFLINE_QUOTA}
# Romeo among the server's admins, as the ejabberd rig names him in its
# XEP-0157 admin-addresses: Openfire lists its admins there and nothing
# else, and test_stickers' catalogue is owned by one of them; stka, its
# own account since the rig isolation, is one too (as on the ejabberd rig).
admin.authorizedJIDs=admin@${DOMAIN},romeo@${DOMAIN},stka@${DOMAIN}
# OPENFIRE_DEBUG=true: the server's debug log (logs/openfire.log in the container).
log.debug.enabled=${OPENFIRE_DEBUG:-false}
PROPS
chmod 644 "${TEST_DIR}/conf/props"

# ─── Build the image ─────────────────────────────────────────────────────────

if ! "$CTR" image exists "$IMAGE" 2>/dev/null && ! "$CTR" image inspect "$IMAGE" >/dev/null 2>&1; then
  echo ">>> Building ${IMAGE} (Openfire from its release tarball; a minute, once)"
  "$CTR" build --network host --build-arg OF_PATCHED="$OF_PATCHED" -t "$IMAGE" "${SCRIPT_DIR}/openfire"
fi

# ─── Start Openfire ──────────────────────────────────────────────────────────

"$CTR" run -d ${CTR_LOG[@]+"${CTR_LOG[@]}"} \
  --name "${CONTAINER_NAME}" \
  ${S2S_NET[@]+"${S2S_NET[@]}"} \
  ${S2S_PUBLISH[@]+"${S2S_PUBLISH[@]}"} \
  -p "127.0.0.1:${PORT_HOST}:${PORT_HOST}" \
  -p "127.0.0.1:${HTTP_PORT_HOST}:${HTTP_PORT_HOST}" \
  -p "127.0.0.1:${UPLOAD_PORT_HOST}:${UPLOAD_PORT_HOST}" \
  -p "127.0.0.1:${COMPONENT_PORT_HOST}:${COMPONENT_PORT_HOST}" \
  -p "127.0.0.1:${PROXY65_PORT_HOST}:${PROXY65_PORT_HOST}" \
  -p "127.0.0.1:${ADMIN_PORT_HOST}:9090" \
  -v "${TEST_DIR}/conf":/rig:ro \
  "${IMAGE}" >/dev/null
fi

lib_wait_for_ready "$DISPLAY_NAME" "$MAX_WAIT" "$INTERVAL" _check_ready "$CONTAINER_NAME"

# The rig's accounts (_lib.sh USERS), in one exec rather than one per account.
for entry in "${USERS[@]}"; do
  printf '%s %s\n' "${entry%%:*}" "${entry##*:}"
done | "$CTR" exec -i "$CONTAINER_NAME" sh -c \
  'rc=0; while read -r u p; do of-register "$u" '"${DOMAIN}"' "$p" || rc=1; done; exit $rc' \
  || { echo "ERROR: the rig's accounts did not all register" >&2; exit 1; }

lib_banner "$DISPLAY_NAME"
lib_run_command "$@"
