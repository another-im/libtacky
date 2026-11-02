#!/usr/bin/env bash
# with_prosody.sh — spin up a Prosody XMPP server for integration testing.
# Usage: tests/servers/with_prosody.sh [--no-sm] <command> [args...]
#   e.g. tests/servers/with_prosody.sh tclsh9.0 tests/run.tcl -integration
# Run from the libtacky root. Needs podman or docker; nothing needs
# root (see _lib.sh).
#
# Flags:
#   --no-sm  Start without XEP-0198 Stream Management. The smacks module is
#            loaded by default (2026-09-18): every server the client meets
#            offers SM, ejabberd's rig has it on, and authorized-int-003
#            asserts the session enabled it. The legacy rig had it opt-in
#            (--sm), and its test accepted a passthrough session.
#
# Sign-in (2026-10-05). Prosody 13.0 has OAUTHBEARER (util.sasl.oauthbearer,
# through mod_tokenauth) in core, but not SASL2 and its friends: XEP-0388
# SASL2 (mod_sasl2), XEP-0386 Bind 2 (mod_sasl2_bind2), XEP-0484 FAST
# (mod_sasl2_fast), SM inline (mod_sasl2_sm), the OAuth 2 authorization
# server (mod_http_oauth2: RFC 8414 metadata, RFC 7591 registration, PKCE)
# and XEP-0494 Client Access Management (mod_client_management, which
# still speaks xmpp:prosody.im/protocol/manage-clients) all come from the
# community repository. Its archive is fetched once into
# PROSODY_MODULES_CACHE (default /tmp/prosody-modules-cache; delete
# tip.tar.gz there, or set PROSODY_MODULES_REFRESH=1, to take a newer tip),
# unpacked and mounted at /opt/prosody-modules, which plugin_paths names.
#
# HTTP is plain, on XMPP_HTTP_PORT (5280), with http_external_url http://127.0.0.1:5280/:
# the client takes plain http only from a loopback host, and the build image
# the suites run in shares the host's network. So the OAuth endpoints are
#   http://127.0.0.1:5280/.well-known/oauth-authorization-server  (RFC 8414)
#   http://127.0.0.1:5280/oauth2/{register,authorize,token,revoke,...}
# The authorization page is a form driven without a browser by
# test_oauth.tcl: a POST of username and password to the same /authorize
# URL answers the consent form, a POST of its user_token with
# consent=granted and scope=xmpp answers, for the redirect_uri
# urn:ietf:wg:oauth:2.0:oob, a page whose <input name="authorization_code">
# carries the code in its value.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/_lib.sh"

# ─── Server config ───────────────────────────────────────────────────────────

DISPLAY_NAME="Prosody"
IMAGE="docker.io/prosodyim/prosody:13.0"
MAX_WAIT=20
INTERVAL=1
# The container is named after the rig's client port as well as this
# shell's pid, so the stale sweep of lib_ensure_port_free reaches only
# leftovers of a rig on the same ports, never a rig another checkout runs
# beside this one on its own ports (the old "<server>-test-<pid>" sweep
# removed every running server of that kind).
CONTAINER_NAME="prosody-rig-${PORT_HOST}-$$"
TEST_DIR="/tmp/prosody-test-$$"
ENABLE_SM=true
MODULES_CACHE="${PROSODY_MODULES_CACHE:-/tmp/prosody-modules-cache}"
MODULES_URL="https://hg.prosody.im/prosody-modules/archive/tip.tar.gz"

export XMPP_SERVER="prosody"
export XMPP_SERVER_CONTAINER="$CONTAINER_NAME"

# ─── Parse arguments ─────────────────────────────────────────────────────────

args=()
for arg in "$@"; do
  case "$arg" in
    --sm)
      ENABLE_SM=true
      ;;
    --no-sm)
      ENABLE_SM=false
      ;;
    *)
      args+=("$arg")
      ;;
  esac
done
set -- "${args[@]+"${args[@]}"}"

# ─── Callbacks ───────────────────────────────────────────────────────────────

_check_ready() {
  "$CTR" exec "${CONTAINER_NAME}" prosodyctl about >/dev/null 2>&1 \
    && lib_port_open "${PORT_HOST}" \
    && lib_port_open "${COMPONENT_PORT_HOST}"
}

_register_user() {
  local container="$1" user="$2" domain="$3" pass="$4"
  "$CTR" exec "$container" prosodyctl register "$user" "$domain" "$pass" >/dev/null 2>&1
}

# ─── Setup ───────────────────────────────────────────────────────────────────

lib_cleanup_stale "$TEST_DIR" "$CONTAINER_NAME"
trap 'lib_cleanup "$CONTAINER_NAME" "$TEST_DIR" "$DISPLAY_NAME"' EXIT INT TERM HUP

lib_generate_certs "$TEST_DIR"

# ─── Community modules ───────────────────────────────────────────────────────

# Fetched once and kept (see the header); unpacked afresh each run into this
# rig's own TEST_DIR (the directory mounted), so a new archive replaces it
# whole and rigs side by side on one cache (tests/servers/sharded.sh) never
# unpack over each other's mounted tree: until 2026-10-26 every run emptied
# and refilled the cache's one modules/ under any other rig still reading it.
# The download goes to a part file of this shell's own for the same reason.
mkdir -p "$MODULES_CACHE"
if [ "${PROSODY_MODULES_REFRESH:-0}" = 1 ] || [ ! -s "$MODULES_CACHE/tip.tar.gz" ]; then
  echo ">>> Fetching prosody-modules: ${MODULES_URL}"
  curl -fsSL -m 300 -o "$MODULES_CACHE/tip.tar.gz.part.$$" "$MODULES_URL"
  mv "$MODULES_CACHE/tip.tar.gz.part.$$" "$MODULES_CACHE/tip.tar.gz"
fi
MODULES_DIR="${TEST_DIR}/prosody-modules"
mkdir -p "$MODULES_DIR"
tar xzf "$MODULES_CACHE/tip.tar.gz" -C "$MODULES_DIR" --strip-components=1
chmod -R a+rX "$MODULES_DIR"
OAUTH2_REGISTRATION_KEY=$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')

# ─── Prosody config ──────────────────────────────────────────────────────────

SM_MODULE=""
if [ "$ENABLE_SM" = true ]; then
  # sasl2_sm: SM enable/resume inline in SASL2 and Bind 2; it needs smacks.
  SM_MODULE='"smacks"; "sasl2_sm";'
fi

cat > "${TEST_DIR}/conf/prosody.cfg.lua" <<EOF
admins = { }
modules_enabled = {
  "roster"; "saslauth"; "tls"; "dialback"; "disco"; "private";
  "vcard"; "version"; "uptime"; "time"; "ping"; "posix"; "pep";
  "register"; "mam"; "blocklist";
  -- XEP-0280: what one device sends and receives reaches the account's
  -- others (ejabberd's rig has mod_carbons on; test_omemo2_interop.tcl's
  -- second device reads its carbons, 2026-10-10).
  "carbons";
  "cloud_notify"; "vcard_legacy";
  ${SM_MODULE}
  -- Sign-in (see the header): SASL2, Bind 2, FAST, SM inline, tokens,
  -- the OAuth 2 server and XEP-0494.
  "sasl2"; "sasl2_bind2"; "sasl2_fast"; "tokenauth";
  "http"; "http_oauth2"; "client_management";
  -- XEP-0401 (integration/test_register_invite.tcl): Prosody's own
  -- invitation commands, any user inviting a contact.
  "invites"; "invites_adhoc";
}
allow_user_invites = true
allow_contact_invites = true
plugin_paths = { "/opt/prosody-modules" }
c2s_ports = { ${PORT_HOST} }
-- No server-to-server: the rig is one domain, and the ejabberd rig may run
-- beside this one on the same host network (both would take 5269).
s2s_ports = { }

-- XEP-0114 external components (tacky/xmpp/component's integration suite), on the
-- loopback only, like HTTP below; the one component is declared at the end.
component_ports = { ${COMPONENT_PORT_HOST} }
component_interfaces = { "127.0.0.1" }

-- HTTP for the OAuth endpoints (see the header): plain, on the host's
-- loopback, and every Host header served as the test domain.
http_ports = { ${HTTP_PORT_HOST} }
http_interfaces = { "127.0.0.1" }
https_ports = { }
http_external_url = "http://127.0.0.1:${HTTP_PORT_HOST}/"
http_default_host = "${DOMAIN}"

-- mod_http_oauth2. PKCE (S256) is required by default
-- (oauth2_require_code_challenge); the grant types are the defaults spelled
-- out, the device flow left off.
oauth2_registration_key = "${OAUTH2_REGISTRATION_KEY}"
allowed_oauth2_grant_types = { "authorization_code"; "refresh_token" }
oauth2_access_token_ttl = 3600
oauth2_refresh_token_ttl = 604800
allow_registration = true
daemonize = false
pidfile = "/var/run/prosody/prosody.pid"
storage = "internal"
tls = {
  key = "/etc/prosody/certs/${DOMAIN}.key";
  certificate = "/etc/prosody/certs/${DOMAIN}.crt";
}
pep_assume_unfiltered = true

log = {
  { levels = { min = "debug" }, to = "console" };
}

VirtualHost "${DOMAIN}"
    authentication = "internal_hashed"
    ssl = {
      key = "/etc/prosody/certs/${DOMAIN}.key";
      certificate = "/etc/prosody/certs/${DOMAIN}.crt";
    }

Component "conference.${DOMAIN}" "muc"
    restrict_room_creation = false
    muc_room_default_public = true
    -- XEP-0452 (integration/test_muc_mention.tcl): a room forwards a
    -- mention to someone who is not in it. The module's own membership
    -- check reads a store Prosody 13's MUC no longer keeps, so the rig
    -- notifies the unaffiliated too.
    modules_enabled = { "muc_mention_notifications" }
    muc_mmn_notify_unaffiliated_users = true

-- XEP-0060 on pubsub.${DOMAIN} (test_pubsub_generic.tcl, test_microblog.tcl:
-- a community's feed and the microblog comments nodes), where every user of
-- the rig may make nodes, as on ejabberd's mod_pubsub (access_createnode:
-- all); Prosody leaves node creation to its admins by default.
Component "pubsub.${DOMAIN}" "pubsub"
    add_permissions = {
      ["prosody:registered"] = { "pubsub:create-node" };
    }

-- An external component (no module name: mod_component), for
-- tacky/xmpp/component's integration suite (_lib.sh: XMPP_COMPONENT_SECRET).
Component "${COMPONENT_DOMAIN}"
    component_secret = "${XMPP_COMPONENT_SECRET}"
EOF

# ─── Start & wait ────────────────────────────────────────────────────────────

lib_ensure_port_free "$CONTAINER_NAME"
lib_pull_image "$IMAGE"

"$CTR" run -d \
  --name "${CONTAINER_NAME}" \
  --network host \
  -v "${TEST_DIR}/conf/prosody.cfg.lua":/etc/prosody/prosody.cfg.lua:ro \
  -v "${TEST_DIR}/certs":/etc/prosody/certs:ro \
  -v "${MODULES_DIR}":/opt/prosody-modules:ro \
  "${IMAGE}" >/dev/null

lib_wait_for_ready "$DISPLAY_NAME" "$MAX_WAIT" "$INTERVAL" _check_ready "$CONTAINER_NAME"
lib_create_users "$CONTAINER_NAME" _register_user
lib_banner "$DISPLAY_NAME"
lib_run_command "$@"
