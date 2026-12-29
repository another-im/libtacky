#!/usr/bin/env bash
# with_prosody.sh — spin up a Prosody XMPP server for integration testing.
# Usage: tests/servers/with_prosody.sh [--no-sm] [--no-sasl2] <command> [args...]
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
#   --no-sasl2  Start without XEP-0388 SASL2 (no mod_sasl2, Bind 2, FAST or
#            SM inline, nor XEP-0494's mod_client_management, which
#            loads FAST): RFC 6120 SASL alone, as a server before them
#            offers. XMPP_NO_SASL2=1 tells the suites (test_sasl2_switch.tcl);
#            an account added without `sasl2` signs in over RFC 6120 SASL
#            there since 1.3.8 (its pin's trust on first use).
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
#
# Beside sign-in (2026-11-07): XEP-0363 on upload.example.local (Prosody's
# mod_http_file_share) and RFC 7395 (mod_websocket) on an https listener,
# XMPP_UPLOAD_PORT, with the paths ejabberd's rig serves (/upload, /ws);
# XEP-0065 on proxy.example.local (mod_proxy65, XMPP_PROXY65_PORT); room
# archives (mod_muc_mam, every room, Prosody's 50 a page kept) with
# XEP-0425 moderation (community mod_muc_moderation); rooms unlocked at
# their creation; and ejabberd's kick_session, the one mod_http_api
# command the suites call, served by the rig's own module
# (tests/servers/prosody/mod_rig_api.lua).
#
# What the suites skip here (notProsody, or a constraint the rig leaves
# unset), and why:
#   - MUC/Sub (test_mucsub.tcl): ejabberd's own protocol; Prosody has none,
#     anotherim-server's Prosody does (XMPP_APUSH=1, push-wakes-room-followed-out).
#   - XEP-0317 hat commands (test_muc_hats.tcl): Prosody 13 shows hats in
#     presence but has no XEP-0317 commands; the community
#     mod_muc_hats_adhoc offers admin-only commands of its own node.
#   - XEP-0158 CAPTCHA and the proof of work (test_register.tcl's three
#     captcha cases, test_muc_captcha.tcl): ejabberd's captcha_cmd and
#     captcha_pow; Prosody has neither on registration or rooms.
#   - ejabberd's OAuth (test_oauth.tcl's oauth-int-ejabberd-*): its own
#     token commands and page; Prosody's mod_http_oauth2 has cases of its
#     own in the suite, which run.
#   - An account set aside by any user (test_register_invite.tcl): Prosody
#     keeps XEP-0401 create-account to its admins (a case asserts that).
#   - An invite the room refuses (test_muc_invite.tcl): Prosody lets any
#     occupant invite into an open room, and a members-only room answers
#     forbidden rather than ejabberd's not-allowed message.
#   - 250-message archive pages (test_catchup.tcl's big-pages case): the
#     rig keeps Prosody's default of 50 a page, so the walk's small pages
#     are what this rig checks.
#   - A walk after an id the room's archive dropped
#     (test_catchup_rooms.tcl's moderated case): mod_muc_moderation keeps
#     a tombstone under the id, so no walk is asked.
#   - A space's list after its deletion (test_spaces.tcl's first case):
#     Prosody's util/pubsub service:delete leaves the node in its
#     subscriptions index, and the next <subscriptions/> raises in
#     flatten_subscriptions and is never answered (13.0 and trunk,
#     2026-11-07).
#   - A file through the proxy (test_jinglefile_s5b.tcl's
#     through-mod-proxy65 case): mod_proxy65's relay (server.link, a
#     4096-byte buffer) holds the file's last partial block until the
#     sender closes, so the receiver ends 30 s late and the sender, given
#     no word, fails `unconfirmed`, in most runs (13.0, 2026-11-07).
#   - The shaped server (test_sm_window.tcl): ejabberd's c2s shaper and
#     max_ack_queue knobs, opt-in there too.
#   - CSI on the stream (test_connection_interrupts.tcl's serverCsi case)
#     and a bind apart from SASL (separateBind): the rig's SASL2 and Bind 2
#     bind inline and offer no CSI module, so the noServerCsi case runs
#     instead.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/_lib.sh"

# ─── Server config ───────────────────────────────────────────────────────────

DISPLAY_NAME="Prosody"
IMAGE="${PROSODY_IMAGE:-docker.io/prosodyim/prosody:13.0}"
# XMPP_APUSH=1 (_lib.sh): anotherim-server's own Prosody, started with the
# rig's configuration in place of its own, and its mod_apush.
START=()
APUSH_MODULE=""
APUSH_ROOMS=""
APUSH_CONFIG=""
APUSH_PATH=""
if [ "${XMPP_APUSH-}" = 1 ]; then
  IMAGE="${PROSODY_IMAGE:-dev.another.im/another-im/anotherim-server-prosody:202612.1}"
  START=(--entrypoint /usr/bin/prosody)
  APUSH_MODULE='"apush";'
  APUSH_ROOMS='"muc_sub";'
  APUSH_PATH='"/usr/local/lib/prosody/modules"; '
  APUSH_CONFIG='push_max_hibernation_timeout = 86400'
fi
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
ENABLE_SASL2=true
MODULES_CACHE="${PROSODY_MODULES_CACHE:-/tmp/prosody-modules-cache}"
MODULES_URL="https://hg.prosody.im/prosody-modules/archive/tip.tar.gz"

# The XEP-0363 upload service's https listener (mod_http_file_share on
# upload.${DOMAIN}, loopback): XMPP_UPLOAD_PORT, else the HTTP port plus 163,
# as the ejabberd rig takes it; RFC 7395 (mod_websocket, wss://.../ws) is
# served on it too. The suites that upload (test_album.tcl, test_stickers.tcl)
# run when it is set.
UPLOAD_PORT_HOST="${XMPP_UPLOAD_PORT:-$((HTTP_PORT_HOST + 163))}"
export XMPP_UPLOAD_PORT="$UPLOAD_PORT_HOST"
# The host the upload slots name (XMPP_UPLOAD_HOST), as on the ejabberd
# rig: 127.0.0.1 by default, the domain itself for a client that must see
# the files on the account's own server (the certificate names both).
UPLOAD_HOST="${XMPP_UPLOAD_HOST:-127.0.0.1}"
# The XEP-0065 streamhost of mod_proxy65 (proxy.${DOMAIN}, loopback):
# XMPP_PROXY65_PORT, else the client port plus 555, or the client port
# less 100 when that passes 65535, as on ejabberd's rig
# (test_jinglefile_s5b.tcl runs when it is set).
PROXY65_PORT_HOST="${XMPP_PROXY65_PORT:-$((PORT_HOST + 555 > 65535 ? PORT_HOST - 100 : PORT_HOST + 555))}"
export XMPP_PROXY65_PORT="$PROXY65_PORT_HOST"

# Federation with a peer rig on this host (the MUX service's e2e s2s suite,
# the peer an ejabberd rig as with_ejabberd.sh's XMPP_S2S_PEERS has it):
# XMPP_S2S_PEERS names the peer's domains, XMPP_S2S_PEER_PORT its s2s port,
# which this server dials for each of them (the community
# mod_s2sout_override: no SRV lookup), and its own s2s listener is
# XMPP_S2S_PORT, else the client port plus 47, on the loopback. Without TLS
# (each rig's CA is its own) and authenticated by dialback, as ejabberd's
# rig does it. Without XMPP_S2S_PEERS: no s2s at all.
S2S_PORT_HOST="${XMPP_S2S_PORT:-$((PORT_HOST + 47))}"
lib_check_ports XMPP_PORT="$PORT_HOST" XMPP_HTTP_PORT="$HTTP_PORT_HOST" \
  XMPP_COMPONENT_PORT="$COMPONENT_PORT_HOST" XMPP_UPLOAD_PORT="$UPLOAD_PORT_HOST" \
  XMPP_PROXY65_PORT="$PROXY65_PORT_HOST" XMPP_S2S_PORT="$S2S_PORT_HOST"
S2S_CONFIG='-- No server-to-server: the rig is one domain, and the ejabberd rig may run
-- beside this one on the same host network (both would take 5269).
s2s_ports = { }'
if [ -n "${XMPP_S2S_PEERS-}" ]; then
  [ -n "${XMPP_S2S_PEER_PORT-}" ] || { echo "with_prosody.sh: XMPP_S2S_PEERS needs XMPP_S2S_PEER_PORT" >&2; exit 1; }
  export XMPP_S2S_PORT="$S2S_PORT_HOST"
  overrides=""
  for h in $XMPP_S2S_PEERS; do overrides="$overrides  [\"$h\"] = \"tcp://127.0.0.1:${XMPP_S2S_PEER_PORT}\";
"; done
  S2S_CONFIG="-- The peer rig (XMPP_S2S_PEERS): s2s on the loopback, in the clear, dialback.
s2s_ports = { ${S2S_PORT_HOST} }
s2s_interfaces = { \"127.0.0.1\" }
s2s_require_encryption = false
s2s_secure_auth = false
s2sout_override = {
${overrides}}"
fi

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
    --no-sasl2)
      ENABLE_SASL2=false
      export XMPP_NO_SASL2=1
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
    && lib_port_open "${COMPONENT_PORT_HOST}" \
    && lib_port_open "${UPLOAD_PORT_HOST}" \
    && lib_port_open "${PROXY65_PORT_HOST}"
}

_register_user() {
  local container="$1" user="$2" domain="$3" pass="$4"
  # Prosody's own: anotherim-server's has one before it since 2026.12-1 that
  # asks the running server over its admin shell, which the rig has not.
  "$CTR" exec "$container" /usr/bin/prosodyctl register "$user" "$domain" "$pass" >/dev/null 2>&1
}

# ─── Setup ───────────────────────────────────────────────────────────────────

lib_cleanup_stale "$TEST_DIR" "$CONTAINER_NAME"
trap 'lib_cleanup "$CONTAINER_NAME" "$TEST_DIR" "$DISPLAY_NAME"' EXIT INT TERM HUP

for entry in "XMPP_UPLOAD_PORT:${UPLOAD_PORT_HOST}" "XMPP_PROXY65_PORT:${PROXY65_PORT_HOST}"; do
  if lib_port_open "${entry##*:}"; then
    echo "ERROR: 127.0.0.1:${entry##*:} is already taken (another rig?); set ${entry%%:*} to a free port." >&2
    exit 1
  fi
done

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

S2S_MODULE=""
S2S_COMPONENT_LINE=""
if [ -n "${XMPP_S2S_PEERS-}" ]; then
  S2S_MODULE='"s2sout_override";'
  # A component takes no global module: its own s2s out (a dialback
  # verify, its answers to the peer's users) is overridden only with the
  # module on its host too.
  S2S_COMPONENT_LINE='modules_enabled = { "s2sout_override" }'
fi
SM_MODULE=""
if [ "$ENABLE_SM" = true ]; then
  # sasl2_sm: SM enable/resume inline in SASL2 and Bind 2; it needs smacks.
  SM_MODULE='"smacks"; "sasl2_sm";'
  [ "$ENABLE_SASL2" = true ] || SM_MODULE='"smacks";'
fi
SASL2_MODULES='"sasl2"; "sasl2_bind2"; "sasl2_fast";'
# mod_client_management depends on mod_sasl2_fast, which would load SASL2.
CLIENT_MANAGEMENT='"client_management";'
if [ "$ENABLE_SASL2" != true ]; then SASL2_MODULES=""; CLIENT_MANAGEMENT=""; fi
# XMPP_CSI=1: XEP-0352 with Prosody's own mod_csi_simple (a client's
# <inactive/> holds back what is not urgent, pubsub events among it, until
# something urgent or <active/> flushes it), as a deployment has it; the
# late-joiner cases of the voice suites (mux-voice-inactive*) run with it:
# tests/servers/sharded.sh sets it for its MUX rigs, and without it the
# cases that assert the CSI word skip (test_mux_voice.tcl's serverCsi).
# Off by default: test_connection_interrupts.tcl's noServerCsi case wants
# the rig without it.
CSI_MODULE=""
if [ "${XMPP_CSI:-}" = 1 ]; then CSI_MODULE='"csi_simple";'; fi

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
  "cloud_notify"; "vcard_legacy"; ${APUSH_MODULE}
  ${SM_MODULE}
  ${CSI_MODULE}
  -- Sign-in (see the header): SASL2, Bind 2, FAST, SM inline, tokens,
  -- the OAuth 2 server and XEP-0494.
  ${SASL2_MODULES} "tokenauth";
  "http"; "http_oauth2"; ${CLIENT_MANAGEMENT}
  -- XEP-0401 (integration/test_register_invite.tcl): Prosody's own
  -- invitation commands, any user inviting a contact.
  "invites"; "invites_adhoc";
  -- RFC 7395 on the https listener (wss://127.0.0.1:XMPP_UPLOAD_PORT/ws,
  -- the path ejabberd's rig serves it at; integration/test_register.tcl).
  "websocket";
  -- The rig's own (tests/servers/prosody/): ejabberd's kick_session,
  -- POST /api/kick_session from the loopback (mod_rig_api.lua).
  "rig_api";
  ${S2S_MODULE}
}
allow_user_invites = true
allow_contact_invites = true
${APUSH_CONFIG}
plugin_paths = { ${APUSH_PATH}"/opt/rig-modules"; "/opt/prosody-modules" }
c2s_ports = { ${PORT_HOST} }
${S2S_CONFIG}

-- XEP-0114 external components (tacky/xmpp/services/component's integration suite), on the
-- loopback only, like HTTP below; the one component is declared at the end.
component_ports = { ${COMPONENT_PORT_HOST} }
component_interfaces = { "127.0.0.1" }

-- HTTP for the OAuth endpoints (see the header): plain, on the host's
-- loopback. Every host's routes answer under the one HTTP host 127.0.0.1,
-- the name the URLs carry, and every Host header is served as that one:
-- the upload component's slots and the domain's endpoints on one name.
http_ports = { ${HTTP_PORT_HOST} }
http_interfaces = { "127.0.0.1" }
http_external_url = "http://127.0.0.1:${HTTP_PORT_HOST}/"
http_host = "127.0.0.1"
http_default_host = "127.0.0.1"
-- The https listener: XEP-0363's slots (upload.${DOMAIN} below) and RFC
-- 7395, on the loopback with the rig's certificate, which names 127.0.0.1;
-- a client takes no plain http slot.
https_ports = { ${UPLOAD_PORT_HOST} }
https_interfaces = { "127.0.0.1" }
https_ssl = {
  key = "/etc/prosody/certs/${DOMAIN}.key";
  certificate = "/etc/prosody/certs/${DOMAIN}.crt";
}
-- The paths are the ejabberd rig's: /upload for the slots, /ws for RFC 7395.
http_paths = { file_share = "/upload"; websocket = "/ws" }
-- XEP-0065 (proxy.${DOMAIN} below): its streamhost on the loopback.
proxy65_ports = { ${PROXY65_PORT_HOST} }
proxy65_interfaces = { "127.0.0.1" }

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
-- In memory, as ejabberd's database (with_ejabberd.sh): in a long run on a
-- disk that others write to, the clients' first look at the archive did not
-- finish in time. A path of its own: the image's entrypoint takes the owner
-- of /var/lib/prosody for its user, which a tmpfs there would make root.
data_path = "/rig-data"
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
    -- XEP-0313 in rooms (Prosody 13's own mod_muc_mam): every room keeps
    -- an archive and stamps stanza-ids, as on ejabberd's rig, for the
    -- rooms' catch-up (test_catchup_rooms.tcl), a room's read point
    -- (test_mds.tcl, test_tier_keep.tcl); XEP-0425 moderation on top of it
    -- (the community mod_muc_moderation). The archive answers 50 a page
    -- (max_archive_query_results, Prosody's default, kept: ejabberd's
    -- rig walks pages of 250, this one the small ones).
    modules_enabled = { "muc_mention_notifications"; "muc_mam"; "muc_moderation"; ${APUSH_ROOMS} ${XMPP_MUC_RATE:+\"muc_limits\";} }
    ${XMPP_MUC_RATE:-}
    muc_mmn_notify_unaffiliated_users = true
    muc_log_by_default = true
    -- A room made by a join takes others at once, as on ejabberd's rig:
    -- Prosody locks it until its owner configures it (XEP-0045 10.1.1)
    -- and answers anyone else's join item-not-found meanwhile, and a
    -- bookmark's autojoin makes the room before the suite's owner does
    -- (test_tier_keep.tcl's tierkeepmds@, joined again in every case).
    muc_room_locking = false

-- A second MUC service with Prosody's defaults for locking (on, 5
-- minutes): a room a join makes refuses everyone else, the owner's other
-- devices too, until its owner configures it
-- (integration/test_muc_server_joins.tcl's locked-room case).
Component "lockedconf.${DOMAIN}" "muc"
    restrict_room_creation = false

-- XEP-0060 on pubsub.${DOMAIN} (test_pubsub_generic.tcl, test_microblog.tcl:
-- a community's feed and the microblog comments nodes), where every user of
-- the rig may make nodes, as on ejabberd's mod_pubsub (access_createnode:
-- all); Prosody leaves node creation to its admins by default.
Component "pubsub.${DOMAIN}" "pubsub"
    add_permissions = {
      ["prosody:registered"] = { "pubsub:create-node" };
    }

-- XEP-0363 on upload.${DOMAIN} (Prosody 13's mod_http_file_share), its
-- slots on the https listener above.
Component "upload.${DOMAIN}" "http_file_share"
    http_external_url = "https://${UPLOAD_HOST}:${UPLOAD_PORT_HOST}/"
    http_host = "${UPLOAD_HOST}"
    http_file_share_size_limit = 10485760

-- XEP-0065 on proxy.${DOMAIN} (test_jinglefile_s5b.tcl), naming its
-- loopback streamhost in its answer.
Component "proxy.${DOMAIN}" "proxy65"
    proxy65_address = "127.0.0.1"

-- An external component (no module name: mod_component), for
-- tacky/xmpp/services/component's integration suite (_lib.sh: XMPP_COMPONENT_SECRET).
Component "${COMPONENT_DOMAIN}"
    component_secret = "${XMPP_COMPONENT_SECRET}"
    ${S2S_COMPONENT_LINE}
EOF

# ─── Start & wait ────────────────────────────────────────────────────────────

lib_ensure_port_free "$CONTAINER_NAME"
# A pull refused (Docker Hub's unauthenticated rate limit, rigs side by
# side each pulling) runs the image this host has already.
if ! lib_pull_image "$IMAGE"; then
  "$CTR" image exists "$IMAGE" || exit 1
  echo ">>> The pull failed; running the local ${IMAGE}"
fi

DATA_MOUNT=(--tmpfs /rig-data:rw,mode=1777)
if [ -n "${RIG_RESTARTS-}" ]; then
  DATA_MOUNT=(--mount type=volume,dst=/rig-data)
fi
# The host's network, or inside tests/servers/with_pod.sh the rig's pod,
# where a suite may cut the calls' UDP (lib_net_args), as ejabberd's.
"$CTR" run -d ${CTR_LOG[@]+"${CTR_LOG[@]}"} \
  --name "${CONTAINER_NAME}" \
  $(lib_net_args) \
  -v "${TEST_DIR}/conf/prosody.cfg.lua":/etc/prosody/prosody.cfg.lua:ro \
  -v "${TEST_DIR}/certs":/etc/prosody/certs:ro \
  -v "${MODULES_DIR}":/opt/prosody-modules:ro \
  -v "${SCRIPT_DIR}/prosody":/opt/rig-modules:ro \
  "${DATA_MOUNT[@]}" \
  ${START[@]+"${START[@]}"} \
  "${IMAGE}" ${START[@]+-F} >/dev/null
if [ -n "${RIG_RESTARTS-}" ]; then "$CTR" exec --user 0 "${CONTAINER_NAME}" chmod 1777 /rig-data; fi

lib_wait_for_ready "$DISPLAY_NAME" "$MAX_WAIT" "$INTERVAL" _check_ready "$CONTAINER_NAME"
lib_create_users "$CONTAINER_NAME" _register_user
if [ -n "${RIG_RESTARTS-}" ]; then lib_restarts "$CONTAINER_NAME" _check_ready; fi
lib_banner "$DISPLAY_NAME"
lib_run_command "$@"
