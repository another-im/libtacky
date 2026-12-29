#!/usr/bin/env bash
# with_mongooseim.sh — spin up a MongooseIM XMPP server for integration testing.
# Usage: tests/servers/with_mongooseim.sh <command> [args...]
#   e.g. XMPP_PORT=17222 XMPP_HTTP_PORT=17280 XMPP_COMPONENT_PORT=17347 \
#        tests/servers/with_mongooseim.sh tests/servers/omemo-bot/with_bot.sh \
#        tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration
# Run from the libtacky root. Needs podman or docker; nothing needs root
# (see _lib.sh). Ported from upstream tacky's tests/servers/with_mongoose.sh
# (b5ab811) on 2026-10-21: the same shape (MongooseIM beside a PostgreSQL
# for what it keeps only in a database), on this tree's _lib.sh, with what
# our suites need besides.
#
# Three containers in one network namespace: PostgreSQL (MAM, the CETS
# discovery table), RustFS (the S3 store behind XEP-0363) and
# MongooseIM, which reach each other on the namespace's loopback. The first
# holds the namespace and publishes the rig's ports on the host's loopback,
# so the rig never binds anything on the host's network itself: MongooseIM's
# epmd (4369) and PostgreSQL's 5432 stay inside, and a MongooseIM rig beside
# the Prosody and ejabberd ones (or another MongooseIM rig on other ports)
# shares nothing with them.
#
# The image is MongooseIM 6.13.0 built from its source tag
# (tests/servers/mongooseim/Dockerfile: the releases after 6.6.0 are only on
# Erlang Solutions' login-gated registry), tagged by what goes into it as the
# OMEMO bot's image is, built on first use and cached.
#
# What the server has, and what it has not (the suites' `notMongoose`):
#   - classic XEP-0045 MUC (mod_muc, conference.<domain>) with MAM on its
#     rooms; no XEP-0421 occupant ids, no MUC/Sub, no room vCard;
#   - PEP and a pubsub.<domain> service from mod_pubsub_old (the new
#     mod_pubsub serves PEP alone with the open and presence access models,
#     no whitelist, no service domain);
#   - XEP-0363 through mod_http_upload's one backend, S3: RustFS, its slots
#     https on the loopback (XMPP_UPLOAD_PORT) with the rig's certificate,
#     the bucket `upload` readable by anyone as the GET URLs need;
#   - SASL2, Bind 2 and FAST without its proof (see below), SM,
#     CSI, carbons, blocking, vCard, roster versioning,
#     XEP-0357 push (mod_event_pusher), XEP-0114 components;
#   - none of XEP-0065 (no proxy65), XEP-0158 on registration, OAuth
#     sign-in (OAUTHBEARER or ejabberd's X-OAUTH2) or XEP-0494; nor
#     XEP-0401 invitations (test_register_invite.tcl), XEP-0317 hats
#     (test_muc_hats.tcl), XEP-0452 mention notifications
#     (test_muc_mention.tcl), XEP-0425 moderation in rooms
#     (test_catchup_rooms.tcl) or subscription pre-approval (test_roster.tcl).
#
# MongooseIM's own faults the suites ran into (2026-10-21, 6.10.0), each
# where it bites (each still so at 6.13.0, 2026-12-25): FAST without a
# responder proof, and a password refused unasked on the stream that refused
# a token (test_fast.tcl; the client signs in again); a MAM
# full-text field advertised by one name and read by another (below, off);
# urn:xmpp:push:0 on the domain, not the account (test_push.tcl; the client
# asks both since 1.5-rc3);
# mod_pubsub_old refusing publish-options on every existing node (libtacky
# publishes bare after configuring the node itself, pubsub.tcl) and
# pushing every PEP item to all presence subscribers with +notify whatever
# the access model, a whitelist node's too (test_mood_geoloc.tcl); a node
# default max_payload_size above the 60000 its configure form takes; a
# resumed stream's room presence lost (test_groupcall.tcl); and a
# function_clause in mod_privacy on an iq before authentication. And
# (2026-11-07, at 1.2.0): mod_pubsub_old's node disco#info carries no
# pubsub#meta-data form and its items no publisher, whatever
# pubsub#itemreply says (test_spaces.tcl, test_microblog.tcl);
# publish-options refused even on a node configured to exactly those
# options (test_mds.tcl's foreign client); no occupant id in a room, so a
# message of ours under another nick or from the room's archive is not
# known as ours (test_muc_own_nick.tcl, test_album.tcl); Bind 2 giving
# every sign-in a fresh resource rather than one from the SASL2
# user-agent id, so a device addressed by its full JID is gone after a
# reconnect (test_mtproto_direct.tcl, parked to 2.0); a member's invite refused by
# forbidden with no text (taken, test_muc_invite.tcl); a message to an
# offline account bounced though archived, and a join past ten rooms
# refused (both set right below). And, among the suites of 2026-11-07:
# no occupant id, so a room's archived correction is tied to no author
# (test_corrections; live ones go by the present occupant's nick); no
# status 104 to the occupants for a changed configuration
# (test_muc_config); no XEP-0425 (test_retraction). And (2026-11-30,
# rc11): every room archived (no room form field turns it off, so no
# room goes without stanza-ids: test_muc_readers); private messages are
# the form's own boolean allow_private_messages, not
# muc#roomconfig_allowpm (test_muc_rejoin sets either); the room presence
# lost on a resume, above, is the room's unavailable presence (status
# 110, "Shutdown by reason: resumed") right behind <resumed/>, so a
# private message written as the resume is answered is refused
# not-acceptable while the client rejoins (test_muc_rejoin); a bookmarked
# room is joined again, and its catch-up goes on (test_catchup_gaps,
# test_catchup_e2e). And (2026-12-14): the S3 slot of a file name its url
# must escape (a space, letters outside ASCII) signed with the name escaped
# twice, so the store refuses the PUT with 403 (test_file; the client asks
# for one under a plain name); no subscription
# pre-approval (test_subscription_one_action expects none); a roster
# name's newline turned into a space, as Prosody does (test_special_jids);
# kickUserSession ending no session already held for resumption, so a
# kicked account's next stream may resume and meet the rooms' unavailable
# presence above (test_catchup_rooms' drop-while-walking). And (2026-12-25):
# what a session dropped without a close held unacknowledged goes to the
# account's other sessions once its resume_timeout is up, as new stanzas
# ("SM Storage"), PEP events of long ago among them.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/_lib.sh"

# ─── Server config ───────────────────────────────────────────────────────────

DISPLAY_NAME="MongooseIM"
# Tagged by what goes into it (see the header), so rigs of different
# checkouts side by side never retag each other's image mid-run.
IMAGE="tacky-mongooseim:$(cat "$SCRIPT_DIR"/mongooseim/Dockerfile "$SCRIPT_DIR"/mongooseim/mim-register | sha256sum | cut -c1-12)"
# PostgreSQL 17 and RustFS 1.0.0 (the S3 store MongooseIM's own CI tests
# mod_http_upload against since 6.10.0), pinned by digest.
PG_IMAGE="docker.io/library/postgres:17-alpine@sha256:aa90e97ee862e558111d34cfb8b2c4bec768c2b039fb791341686928560263b3"
S3_IMAGE="docker.io/rustfs/rustfs:1.0.0@sha256:ba0a1b53e36f321c0d46f3867104abef169f7bc59c467c664ddac87e7ddc9a8b"
MAX_WAIT=120
INTERVAL=2
# Named after the rig's client port and this shell's pid, as the other
# launchers name theirs; the database and the store carry the same prefix,
# so lib_ensure_port_free's sweep of a rig on these ports takes them too.
CONTAINER_NAME="mongooseim-rig-${PORT_HOST}-$$"
PG_CONTAINER="mongooseim-rig-${PORT_HOST}-pg-$$"
S3_CONTAINER="mongooseim-rig-${PORT_HOST}-s3-$$"
TEST_DIR="/tmp/mongooseim-test-$$"

PG_DB="mongooseim"
PG_USER="mongooseim"
PG_PASS="mongooseim"
S3_ACCESS_KEY="tackyrigaccess"
S3_SECRET_KEY="tackyrigsecret"
S3_BUCKET="upload"
# Inside the namespace only.
S3_INNER_PORT=9000

# The S3 store's https port on the host's loopback, where the upload slots
# point: XMPP_UPLOAD_PORT, else the HTTP port plus 163 (as the ejabberd rig
# derives its own), so rigs side by side do not share it.
UPLOAD_PORT_HOST="${XMPP_UPLOAD_PORT:-$((HTTP_PORT_HOST + 163))}"
export XMPP_UPLOAD_PORT="$UPLOAD_PORT_HOST"
# RFC 7395 over the rig's own TLS, where the other rigs serve it on their
# upload port (/ws): the upload port is the S3 store's here, so MongooseIM's
# WebSocket gets an https listener of its own, XMPP_WS_PORT, else the HTTP
# port plus 263; the suites find it in XMPP_WS_URL (test_sasl2_switch.tcl).
WS_PORT_HOST="${XMPP_WS_PORT:-$((HTTP_PORT_HOST + 263))}"
export XMPP_WS_URL="wss://127.0.0.1:${WS_PORT_HOST}/ws"
lib_check_ports XMPP_PORT="$PORT_HOST" XMPP_HTTP_PORT="$HTTP_PORT_HOST" \
  XMPP_COMPONENT_PORT="$COMPONENT_PORT_HOST" XMPP_UPLOAD_PORT="$UPLOAD_PORT_HOST" \
  XMPP_WS_PORT="$WS_PORT_HOST"

export XMPP_SERVER="mongoose"

# XMPP_PUSH_RULES=1: push by rules (MongooseIM 6.9 and later) in place of the
# default plugin. Theirs are the manual's for a message, and one more for a
# call (XEP-0353's <propose/>), which wakes nobody without it. unack_msg is a
# message to a session that lost its link and is held for a resume.
PUSH_RULES=""
if [ "${XMPP_PUSH_RULES:-0}" = 1 ]; then
  PUSH_RULES='
  [[modules.mod_event_pusher.push.rules]]
    conditions = [{ hint = "no_store" }]
    action = "skip"
  [[modules.mod_event_pusher.push.rules]]
    conditions = [
      { event = "msg", body = "non_empty", user_status = "offline" },
      { event = "msg", body = "non_empty", user_status = "online", client_state = "inactive" },
      { event = "unack_msg", body = "non_empty" }
    ]
    action = "push"
    content = "message"
  [[modules.mod_event_pusher.push.rules]]
    conditions = [
      { event = "msg", jingle = true, user_status = "offline" },
      { event = "msg", jingle = true, user_status = "online", client_state = "inactive" },
      { event = "unack_msg", jingle = true }
    ]
    action = "push"
    content = "jingle"
'
fi
export XMPP_SERVER_CONTAINER="$CONTAINER_NAME"

# ─── Callbacks ───────────────────────────────────────────────────────────────

# The node says "started" once its applications are up; the ports are then
# checked from the host's side, through the publishing.
_check_ready() {
  local status
  status=$(timeout 20 "$CTR" exec "${CONTAINER_NAME}" mongooseimctl status 2>/dev/null) || return 1
  [[ $status == *"started"* ]] \
    && lib_port_open "${PORT_HOST}" \
    && lib_port_open "${COMPONENT_PORT_HOST}"
}

_pg_ready() {
  "$CTR" exec "${PG_CONTAINER}" \
    psql -U "${PG_USER}" -d "${PG_DB}" -c "SELECT 1" >/dev/null 2>&1
}

# Up once it answers below 500: RustFS listens before its store is ready
# and answers 503 meanwhile, and a bucket made then fails the rig (seen
# 2026-11-07 with three rigs starting at once).
_s3_ready() {
  local code
  code=$(curl -s -o /dev/null -w '%{http_code}' --cacert "$SPOOF_SSL_CERT" \
    "https://127.0.0.1:${UPLOAD_PORT_HOST}/" 2>/dev/null) || true
  [[ $code =~ ^[1-4][0-9][0-9]$ ]]
}

# with_bot.sh's register command for the bots is the image's mim-register
# (user domain password); the rig's own accounts go in at once, below.
_register_user() {
  local container="$1" user="$2" domain="$3" pass="$4"
  "$CTR" exec "$container" mim-register "$user" "$domain" "$pass" >/dev/null 2>&1
}

_cleanup() {
  "$CTR" rm -f "$CONTAINER_NAME" "$S3_CONTAINER" >/dev/null 2>&1 || true
  lib_cleanup "$PG_CONTAINER" "$TEST_DIR" "$DISPLAY_NAME"
}

# ─── Setup ───────────────────────────────────────────────────────────────────

lib_cleanup_stale "$TEST_DIR" "$CONTAINER_NAME"
trap _cleanup EXIT INT TERM HUP

if lib_port_open "${UPLOAD_PORT_HOST}"; then
  echo "ERROR: 127.0.0.1:${UPLOAD_PORT_HOST} is already taken (another rig?); set XMPP_UPLOAD_PORT to a free port." >&2
  exit 1
fi

lib_generate_certs "$TEST_DIR"
# RustFS reads its certificate and key by these names from RUSTFS_TLS_PATH.
mkdir -p "${TEST_DIR}/s3tls" "${TEST_DIR}/s3data"
cp "${TEST_DIR}/certs/${DOMAIN}.crt" "${TEST_DIR}/s3tls/rustfs_cert.pem"
cp "${TEST_DIR}/certs/${DOMAIN}.key" "${TEST_DIR}/s3tls/rustfs_key.pem"
chmod 755 "${TEST_DIR}/s3tls" "${TEST_DIR}/s3data"
chmod 644 "${TEST_DIR}/s3tls/"*

# The rig's accounts (_lib.sh USERS), imported in one call (mongooseimctl
# account importUsers: user,domain,password per line) rather than one
# mongooseimctl -- an Erlang node of its own, a second or so -- per account.
for entry in "${USERS[@]}"; do
  printf '%s,%s,%s\n' "${entry%%:*}" "$DOMAIN" "${entry##*:}"
done > "${TEST_DIR}/conf/users.csv"
chmod 644 "${TEST_DIR}/conf/users.csv"

# ─── MongooseIM config ───────────────────────────────────────────────────────

cat > "${TEST_DIR}/conf/mongooseim.toml" <<EOF
[general]
  loglevel = "warning"
  hosts = ["${DOMAIN}"]
  default_server_domain = "${DOMAIN}"
  registration_timeout = "infinity"
  language = "en"

[[listen.c2s]]
  port = ${PORT_HOST}
  access = "c2s"
  # No shaper (MongooseIM's sample has "normal", 16 KB/s with no burst;
  # the ejabberd rig's allows 64 KB): the suites walk archives of hundreds
  # of messages.
  #
  # As the ejabberd rig's: XEP-0478's fallback, 256 KiB.
  max_stanza_size = 262144
  tls.mode = "starttls"
  tls.verify_mode = "none"
  tls.certfile = "/certs/${DOMAIN}.crt"
  tls.keyfile = "/certs/${DOMAIN}.key"

[[listen.http]]
  port = ${HTTP_PORT_HOST}
  transport.num_acceptors = 10
  transport.max_connections = 1024

  [[listen.http.handlers.mongoose_bosh_handler]]
    host = "_"
    path = "/http-bind"

  [[listen.http.handlers.mongoose_websocket_handler]]
    host = "_"
    path = "/ws-xmpp"

  # The GraphQL admin API, as ejabberd's rig opens its /api: unprotected
  # (no username and password), on the loopback alone, for the suites that
  # end a session from the server's side (kickUserSession, where ejabberd
  # has kick_session: test_catchup_rooms.tcl, test_catchup_history.tcl).
  [[listen.http.handlers.mongoose_graphql_handler]]
    host = "_"
    path = "/api/graphql"
    schema_endpoint = "admin"

[[listen.http]]
  port = ${WS_PORT_HOST}
  transport.num_acceptors = 10
  transport.max_connections = 1024
  tls.certfile = "/certs/${DOMAIN}.crt"
  tls.keyfile = "/certs/${DOMAIN}.key"
  tls.verify_mode = "none"

  [[listen.http.handlers.mongoose_websocket_handler]]
    host = "_"
    path = "/ws"

# XEP-0114 (tacky/xmpp/services/component's suite): the one
# component the rig accepts, with the secret _lib.sh exports. MongooseIM
# routes a component's domain once it has connected; it is listed in the
# server's disco#items unless hidden_components says otherwise.
[[listen.component]]
  port = ${COMPONENT_PORT_HOST}
  access = "all"
  shaper = "fast"
  password = "${XMPP_COMPONENT_SECRET}"

[auth]
  [auth.internal]

[internal_databases.mnesia]
# mod_caps and the session tables use CETS, whose node discovery is the
# rdbms pool below.
[internal_databases.cets]

[outgoing_pools.rdbms.default]
  scope = "global"
  workers = 5

  [outgoing_pools.rdbms.default.connection]
    driver = "pgsql"
    host = "127.0.0.1"
    port = 5432
    database = "${PG_DB}"
    username = "${PG_USER}"
    password = "${PG_PASS}"

[modules.mod_adhoc]
[modules.mod_disco]
  users_can_see_hidden_services = false
# XEP-0388 SASL2, XEP-0386 Bind 2 and XEP-0484 FAST. mod_fast_auth_token
# takes a token and answers with no responder proof (the HT mechanism's
# server message, draft-schmaus-kitten-sasl-ht §3.2;
# mod_fast_auth_token_generic_mech's mech_step returns no server data), which
# the client does not take for a sign-in: it signs in by the password at
# once and asks this account's server for no token again (since 1.5-rc3;
# before, the account was out). So a token alone signs nobody in here
# (test_fast.tcl), and every other suite runs over that way in.
[modules.mod_sasl2]
[modules.mod_bind2]
[modules.mod_fast_auth_token]
[modules.mod_stream_management]
  # As ejabberd's max_ack_queue (5000): with MongooseIM's 100, a session the
  # server writes more than 100 stanzas into without an ack (deadlink-002's
  # 400 messages to a frozen link) is ended and its buffer re-routed to the
  # account's next resource, which it floods past the limit in turn ("too
  # many unacked stanzas": test_connection.tcl's stream-error case after
  # test_connection_interrupts.tcl on the same rig).
  buffer_max = 5000
  # A session dropped without a close waits this long to be resumed (600 s
  # by default). Bind 2 gives each sign-in a fresh resource here, so no new
  # session takes an old one's place as on the other rigs, and dropped ones
  # stayed online to their contacts for the next suites (test_mtproto_direct's
  # "stale sessions").
  resume_timeout = 60
[modules.mod_csi]
[modules.mod_register]
  ip_access = [
    {address = "0.0.0.0/0", policy = "allow"}
  ]
  access = "register"
[modules.mod_caps]
[modules.mod_presence]
[modules.mod_vcard]
  host = "vjud.@HOST@"
[modules.mod_carboncopy]
# XEP-0191; it starts mod_privacy under it.
[modules.mod_blocking]
# No mod_offline, as on the ejabberd rig: MAM is the store a client catches
# up from. With it, a backlog comes twice -- flushed live at sign-in and
# again by the archive walk, which then stores nothing new -- and
# test_catchup.tcl's count of what the walk brought is 0. mod_offline_stub
# in its place: without either, MongooseIM archives a message to an
# account that is offline and bounces it all the same with
# service-unavailable (what its own mod_offline_stub.erl calls against RFC
# 6121 8.5.2.2.1), so the sender's row fails (test_catchup_history.tcl's
# fills, 2026-11-07).
[modules.mod_offline_stub]
[modules.mod_roster]
  versioning = true
  store_current_id = true
[modules.mod_private]
[modules.mod_ping]
[modules.mod_last]
[modules.mod_time]
[modules.mod_version]
# PEP and pubsub.<domain> (see the header).
[modules.mod_pubsub_old]
  host = "pubsub.@HOST@"
  # Not "push": a <subscriptions/> asks every plugin and node_push has no
  # retrieve-subscriptions, so every such ask was answered
  # feature-not-implemented (test_pubsub_generic.tcl). It is for an app
  # server hosted here; the suites bring their own, a component.
  plugins = ["flat", "pep"]
  max_items_node = 1000
  last_item_cache = "mnesia"
# XEP-0357 (test_push*.tcl). The feature is in the server's disco#info, not
# the account's. Whom it wakes for is the default plugin's choice, or the
# rules' (XMPP_PUSH_RULES, above).
[modules.mod_event_pusher.push]
  backend = "mnesia"
${PUSH_RULES}
[modules.mod_mam]
  backend = "rdbms"
  # Archive each message as it is routed: the default writer batches them
  # into the database every few seconds, and a test querying the archive
  # just after a send would find it empty (upstream's rig, the same).
  async_writer.enabled = false
  # A page as large as ejabberd's (test_catchup.tcl); 50 by default.
  max_result_limit = 250
  # Off: MongooseIM advertises XEP-0431's {urn:xmpp:fulltext:0}fulltext
  # field but reads the term only from a field named "fulltext"
  # (mod_mam_utils:form_to_text), so a search by the field it advertises is
  # ignored and answers the whole archive. Without the field the client
  # says the archive cannot search (test_message.tcl), as on Prosody.
  full_text_search = false
  # Where XEP-0313 preferences are kept: without a store a set of them is
  # answered feature-not-implemented, though a get works (test_ephemeral's
  # mamprefs case).
  user_prefs_store = "rdbms"
  [modules.mod_mam.pm]
  [modules.mod_mam.muc]
    host = "conference.@HOST@"
# Classic XEP-0045 rooms at conference.<domain>, as on the other rigs.
[modules.mod_muc]
  host = "conference.@HOST@"
  ${XMPP_MUC_RATE:-# XMPP_MUC_RATE: an option of mod_muc that limits what an occupant sends}
  access = "muc"
  access_create = "muc_create"
  access_persistent = "muc_create"
  default_room.public = true
  default_room.persistent = false
  # Two sessions of one account may share a nick, as on ejabberd
  # (test_groupcall.tcl's shared-nick cases); off by default.
  default_room.allow_multiple_sessions = true
  # As many rooms an account may be in as on ejabberd (MongooseIM's
  # default is 10): test_catchup_rooms.tcl's account joins five a test, and
  # rejoins, and past ten is refused with service-unavailable.
  max_user_conferences = 100
# XEP-0363 on upload.<domain> (see the header).
[modules.mod_http_upload]
  host = "upload.@HOST@"
  backend = "s3"
  max_file_size = 10485760
  s3.bucket_url = "https://127.0.0.1:${UPLOAD_PORT_HOST}/${S3_BUCKET}"
  s3.region = "us-east-1"
  s3.access_key_id = "${S3_ACCESS_KEY}"
  s3.secret_access_key = "${S3_SECRET_KEY}"

[shaper.normal]
  max_rate = 16_384
[shaper.fast]
  max_rate = 50_000

[acl]
  local = [{}]

[access]
  max_user_sessions = [{acl = "all", value = 10}]
  local = [{acl = "local", value = "allow"}]
  c2s = [{acl = "blocked", value = "deny"}, {acl = "all", value = "allow"}]
  register = [{acl = "all", value = "allow"}]
  muc = [{acl = "all", value = "allow"}]
  muc_create = [{acl = "local", value = "allow"}]

# Outgoing s2s allowed, as a deployment has it: an address at a domain no
# DNS knows is then refused with remote-server-not-found (test_identify.tcl);
# under "deny" MongooseIM refuses it with a condition of its own. No s2s
# listener: nothing dials in.
[s2s]
  default_policy = "allow"

# No usage report to Erlang Solutions from a test rig (and no warning in the
# log that one is off).
[services.service_mongoose_system_metrics]
  report = false
EOF

# ─── Build the image ─────────────────────────────────────────────────────────

if ! "$CTR" image exists "$IMAGE" 2>/dev/null && ! "$CTR" image inspect "$IMAGE" >/dev/null 2>&1; then
  echo ">>> Building ${IMAGE} (MongooseIM from source; a few minutes, once)"
  "$CTR" build --network host -t "$IMAGE" "${SCRIPT_DIR}/mongooseim"
fi

# ─── Start PostgreSQL (the namespace) ────────────────────────────────────────

lib_pull_image "$PG_IMAGE"

# Nothing of it outlives the rig: no waiting for the disk, which on a
# loaded machine made an iq's answer take seconds.

"$CTR" run -d ${CTR_LOG[@]+"${CTR_LOG[@]}"} \
  --name "${PG_CONTAINER}" \
  -p "127.0.0.1:${PORT_HOST}:${PORT_HOST}" \
  -p "127.0.0.1:${HTTP_PORT_HOST}:${HTTP_PORT_HOST}" \
  -p "127.0.0.1:${COMPONENT_PORT_HOST}:${COMPONENT_PORT_HOST}" \
  -p "127.0.0.1:${UPLOAD_PORT_HOST}:${S3_INNER_PORT}" \
  -p "127.0.0.1:${WS_PORT_HOST}:${WS_PORT_HOST}" \
  -e POSTGRES_DB="${PG_DB}" \
  -e POSTGRES_USER="${PG_USER}" \
  -e POSTGRES_PASSWORD="${PG_PASS}" \
  "${PG_IMAGE}" -c fsync=off -c synchronous_commit=off -c full_page_writes=off >/dev/null

lib_wait_for_ready PostgreSQL 60 1 _pg_ready "$PG_CONTAINER"

# MongooseIM's schema, from the image it was built with.
"$CTR" run --rm --entrypoint cat "${IMAGE}" /usr/lib/mongooseim/pg.sql \
  | "$CTR" exec -i "${PG_CONTAINER}" psql -U "${PG_USER}" -d "${PG_DB}" -q -v ON_ERROR_STOP=1 >/dev/null

# ─── Start RustFS ────────────────────────────────────────────────────────────

lib_pull_image "$S3_IMAGE"

"$CTR" run -d ${CTR_LOG[@]+"${CTR_LOG[@]}"} \
  --name "${S3_CONTAINER}" \
  --network "container:${PG_CONTAINER}" \
  --user 0:0 \
  -e RUSTFS_ACCESS_KEY="${S3_ACCESS_KEY}" \
  -e RUSTFS_SECRET_KEY="${S3_SECRET_KEY}" \
  -e RUSTFS_ADDRESS=":${S3_INNER_PORT}" \
  -e RUSTFS_TLS_PATH=/tls \
  -v "${TEST_DIR}/s3tls":/tls:ro \
  -v "${TEST_DIR}/s3data":/data \
  "${S3_IMAGE}" >/dev/null

lib_wait_for_ready RustFS 60 1 _s3_ready "$S3_CONTAINER"

# The bucket, and a policy letting anyone GET its objects: a slot's GET URL
# is unsigned (MongooseIM's own test setup, tools/prepare-rustfs-bucket.sh).
_s3() {
  curl --fail-with-body -sS --cacert "$SPOOF_SSL_CERT" \
    --aws-sigv4 "aws:amz:us-east-1:s3" --user "${S3_ACCESS_KEY}:${S3_SECRET_KEY}" "$@"
}
_s3 -X PUT "https://127.0.0.1:${UPLOAD_PORT_HOST}/${S3_BUCKET}" >/dev/null
_s3 -X PUT "https://127.0.0.1:${UPLOAD_PORT_HOST}/${S3_BUCKET}?policy" \
  -H "Content-Type: application/json" --data-binary @- >/dev/null <<EOF
{"Version": "2012-10-17",
 "Statement": [{"Effect": "Allow",
                "Principal": {"AWS": ["*"]},
                "Action": ["s3:GetObject"],
                "Resource": ["arn:aws:s3:::${S3_BUCKET}/*"]}]}
EOF

# ─── Start MongooseIM ────────────────────────────────────────────────────────

"$CTR" run -d ${CTR_LOG[@]+"${CTR_LOG[@]}"} \
  --name "${CONTAINER_NAME}" \
  --network "container:${PG_CONTAINER}" \
  -v "${TEST_DIR}/conf/mongooseim.toml":/usr/lib/mongooseim/etc/mongooseim.toml:ro \
  -v "${TEST_DIR}/conf/users.csv":/users.csv:ro \
  -v "${TEST_DIR}/certs":/certs:ro \
  "${IMAGE}" >/dev/null

lib_wait_for_ready "$DISPLAY_NAME" "$MAX_WAIT" "$INTERVAL" _check_ready "$CONTAINER_NAME"

if ! "$CTR" exec "$CONTAINER_NAME" mongooseimctl account importUsers --filename /users.csv >/dev/null 2>&1; then
  echo "WARNING: importUsers failed; registering the accounts one by one" >&2
  lib_create_users "$CONTAINER_NAME" _register_user
fi

lib_banner "$DISPLAY_NAME"
lib_run_command "$@"
