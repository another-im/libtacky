#!/usr/bin/env bash
# with_ejabberd.sh — spin up an ejabberd XMPP server for integration testing.
# Usage: tests/servers/with_ejabberd.sh <command> [args...]
#   e.g. tests/servers/with_ejabberd.sh tclsh9.0 tests/run.tcl -integration
# Run from the libtacky root. Needs podman or docker; nothing needs
# root (see _lib.sh). Starts MySQL beside ejabberd, as the legacy
# script did, so mod_mam runs on the SQL backend it is deployed with.
#
# Sign-in (2026-10-05). SASL2 (XEP-0388) and Bind 2 (XEP-0386) are built
# into ejabberd's c2s and need no module; mod_auth_fast adds XEP-0484 FAST
# (HT-SHA-256-NONE/-UNIQ/-ENDP/-EXPR inside the SASL2 offer). OAuth is
# ejabberd's own: ejabberd_oauth serves /oauth/ on 5280 and the tokens it
# issues sign in by the X-OAUTH2 SASL mechanism. ejabberd implements
# neither OAUTHBEARER (RFC 7628, XEP-0493) nor RFC 8414 metadata, RFC 7591
# registration nor XEP-0494 Client Access Management: the suites for those
# are Prosody's (`notEjabberd`), and the one OAuth test here signs in with
# a token minted at start-up (XMPP_OAUTH_TOKEN, below).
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
IMAGE="ghcr.io/processone/ejabberd:26.09"
MYSQL_IMAGE="docker.io/library/mysql:8.0"
MAX_WAIT=90
INTERVAL=2
CONTAINER_NAME="ejabberd-test-$$"
MYSQL_CONTAINER_NAME="ejabberd-mysql-$$"
TEST_DIR="/tmp/ejabberd-test-$$"

MYSQL_DB="ejabberd"
MYSQL_USER="ejabberd"
MYSQL_PASS="ejabberd"
MYSQL_ROOT_PASS="root"
MYSQL_PORT=3306

export XMPP_SERVER="ejabberd"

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
    && lib_port_open "${COMPONENT_PORT_HOST}"
}

_register_user() {
  local container="$1" user="$2" domain="$3" pass="$4"
  "$CTR" exec "$container" \
    ejabberdctl register "$user" "$domain" "$pass" >/dev/null 2>/dev/null
}

# ─── Setup ───────────────────────────────────────────────────────────────────

lib_cleanup_stale "$TEST_DIR" "$CONTAINER_NAME"
"$CTR" rm -f "$MYSQL_CONTAINER_NAME" >/dev/null 2>&1 || true
trap 'lib_cleanup "$CONTAINER_NAME" "$TEST_DIR" "$DISPLAY_NAME"; "$CTR" rm -f "$MYSQL_CONTAINER_NAME" >/dev/null 2>&1 || true' EXIT INT TERM HUP

lib_generate_certs "$TEST_DIR"

# ejabberd expects a single PEM file with cert + key combined
cat "${TEST_DIR}/certs/${DOMAIN}.crt" "${TEST_DIR}/certs/${DOMAIN}.key" \
  > "${TEST_DIR}/certs/${DOMAIN}.pem"
chmod 644 "${TEST_DIR}/certs/${DOMAIN}.pem"

# ─── ejabberd config ─────────────────────────────────────────────────────────

cat > "${TEST_DIR}/conf/ejabberd.yml" <<EOF
loglevel: warning

hosts:
  - "${DOMAIN}"

certfiles:
  - /opt/ejabberd/certs/${DOMAIN}.pem

sql_type: mysql
sql_server: "127.0.0.1"
sql_port: ${MYSQL_PORT}
sql_database: "${MYSQL_DB}"
sql_username: "${MYSQL_USER}"
sql_password: "${MYSQL_PASS}"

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

s2s_use_starttls: optional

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

access_rules:
  local:
    allow: local
  c2s:
    deny: blocked
    allow: all
  register:
    allow: all

shaper:
  normal:
    rate: 16384
    burst_size: 65536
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
  mod_adhoc: {}
  mod_admin_extra: {}
  # XEP-0484 FAST, offered inside SASL2 (see the header).
  mod_auth_fast: {}
  # mod_blocking stores its list as a privacy list; ejabberd refuses to
  # start with the one and not the other.
  mod_blocking: {}
  mod_privacy: {}
  mod_bosh: {}
  mod_caps: {}
  mod_carboncopy: {}
  mod_disco: {}
  mod_http_api: {}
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
  mod_ping: {}
  mod_private: {}
  # XEP-0357 (ROADMAP-another-tacky.md #13): a real server to confirm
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
  mod_register:
    ip_access: all
  mod_roster:
    versioning: true
    store_current_id: true
  mod_stream_mgmt: {}
  mod_vcard: {}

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

# ─── Start MySQL ─────────────────────────────────────────────────────────────

lib_pull_image "$MYSQL_IMAGE"

"$CTR" run -d \
  --name "${MYSQL_CONTAINER_NAME}" \
  --network host \
  -e MYSQL_ROOT_PASSWORD="${MYSQL_ROOT_PASS}" \
  -e MYSQL_DATABASE="${MYSQL_DB}" \
  -e MYSQL_USER="${MYSQL_USER}" \
  -e MYSQL_PASSWORD="${MYSQL_PASS}" \
  "${MYSQL_IMAGE}" \
  --character-set-server=utf8mb4 \
  --collation-server=utf8mb4_unicode_ci >/dev/null

# Wait for MySQL to accept connections with the application user
_mysql_elapsed=0
until "$CTR" exec "${MYSQL_CONTAINER_NAME}" \
  mysql -u "${MYSQL_USER}" -p"${MYSQL_PASS}" "${MYSQL_DB}" -e "SELECT 1" >/dev/null 2>&1; do
  sleep 2
  _mysql_elapsed=$((_mysql_elapsed + 2))
  if [ "$_mysql_elapsed" -ge 180 ]; then
    echo "ERROR: MySQL did not start within 180s."
    exit 1
  fi
done

# Load ejabberd SQL schema
"$CTR" run --rm --network none --entrypoint cat \
  "${IMAGE}" /opt/ejabberd/sql/mysql.sql \
  | "$CTR" exec -i "${MYSQL_CONTAINER_NAME}" \
    mysql -u "${MYSQL_USER}" -p"${MYSQL_PASS}" "${MYSQL_DB}"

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
  --network host \
  -e ERL_DIST_PORT=5210 \
  -v "${TEST_DIR}/conf/ejabberd.yml":/opt/ejabberd/conf/ejabberd.yml:ro \
  -v "${TEST_DIR}/certs":/opt/ejabberd/certs:ro \
  "${IMAGE}" >/dev/null

lib_wait_for_ready "$DISPLAY_NAME" "$MAX_WAIT" "$INTERVAL" _check_ready "$CONTAINER_NAME"
lib_create_users "$CONTAINER_NAME" _register_user

# An OAuth token for test@, minted here because the suites cannot: they run
# inside the build image (in_image.sh), which has no podman and so no
# ejabberdctl, and ejabberd has no RFC 7591 registration or authorization
# page a test could drive instead. sasl_auth is the scope X-OAUTH2 sign-in
# needs. in_image.sh passes XMPP_OAUTH_TOKEN through; EJABBERD_CONTAINER is
# for a command run on the host.
export EJABBERD_CONTAINER="$CONTAINER_NAME"
XMPP_OAUTH_TOKEN=$("$CTR" exec "$CONTAINER_NAME" \
  ejabberdctl oauth_issue_token "test@${DOMAIN}" 3600 sasl_auth 2>/dev/null \
  | awk '{print $1; exit}')
export XMPP_OAUTH_TOKEN
if [ -z "$XMPP_OAUTH_TOKEN" ]; then
  echo "WARNING: ejabberdctl oauth_issue_token gave no token; the X-OAUTH2 test will fail" >&2
fi

lib_banner "$DISPLAY_NAME"
lib_run_command "$@"
