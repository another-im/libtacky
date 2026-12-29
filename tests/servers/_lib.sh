#!/usr/bin/env bash
# _lib.sh — shared library for XMPP server bootstrap scripts.
# Source this file; do not execute it directly.
#
# Backported from legacy-tacky/tests/servers (2026-09-18). Two things changed:
# the container runtime is whichever of podman and docker is installed
# (CONTAINER_ENGINE overrides), and the command these scripts run is
# tests/run.tcl -integration rather than test_all.tcl. Nothing here needs
# root: the legacy scripts wrote the test domain into /etc/hosts so that it
# would resolve, while these export XMPP_CONNECT_HOST=127.0.0.1 and the test
# helper passes it as backend's -connect-host, which dials that address for the
# account's domain (the domain, and the certificate, stay example.local).
#
# These suites are opt-in. Nothing in `make test` starts a container; the
# in-process peers remain the method (ROBOTS.md 8), and these are the check
# against a real server's idiosyncrasies that no fixture can stand in for.

# ─── Container runtime ───────────────────────────────────────────────────────

# CONTAINER_ENGINE, as docker/run.sh reads it (CONTAINER_RUNTIME, this
# file's older name, too), else podman, else docker: one choice for every
# script, so the server and the build image share one engine.
CTR="${CONTAINER_ENGINE:-${CONTAINER_RUNTIME:-}}"
if [ -z "$CTR" ]; then
  if command -v podman >/dev/null 2>&1; then
    CTR=podman
  elif command -v docker >/dev/null 2>&1; then
    CTR=docker
  else
    echo "ERROR: neither podman nor docker is installed (set CONTAINER_ENGINE)." >&2
    exit 1
  fi
fi
# The servers' output into a file of the container's (`logs` reads it): in the
# user's journal, podman's default, a server at debug wrote so much that lines
# of others were dropped.
CTR_LOG=()
case "${CTR##*/}" in podman*) CTR_LOG=(--log-driver k8s-file) ;; esac

# ─── Constants ───────────────────────────────────────────────────────────────

# The test domain: XMPP_DOMAIN, else example.local (the suites' own, the
# one their accounts and the bot are on). A second rig beside the first on
# another domain (a peer over s2s, with_ejabberd.sh's XMPP_S2S_PEERS)
# names its own; exported, so the command the rig runs knows it.
DOMAIN="${XMPP_DOMAIN:-example.local}"
export XMPP_DOMAIN="$DOMAIN"
# The client port the server listens on, on the host's network: XMPP_PORT,
# else 5222; exported, so the suites dial it (helpers.tcl: server_args) and
# the bot connects to it.
PORT_HOST="${XMPP_PORT:-5222}"
export XMPP_PORT="$PORT_HOST"
# The server's HTTP port (Prosody's OAuth endpoints, ejabberd's API):
# XMPP_HTTP_PORT, else 5280; exported for the OAuth suite. Two rigs run side
# by side on the host's network with their own XMPP_PORT and XMPP_HTTP_PORT
# (5222/5280 and 6222/6280, say).
HTTP_PORT_HOST="${XMPP_HTTP_PORT:-5280}"
export XMPP_HTTP_PORT="$HTTP_PORT_HOST"
# The address the suites dial for DOMAIN (helpers.tcl: server_args).
export XMPP_CONNECT_HOST=127.0.0.1
# The XEP-0114 external component listener (tacky/xmpp/services/component's integration
# suite; helpers.tcl: server_component): XMPP_COMPONENT_PORT, else 5347,
# on the loopback only, accepting COMPONENT_DOMAIN with
# XMPP_COMPONENT_SECRET. Rigs side by side take their own port (5347 and
# 6347, say). The secret is a fixed test string with no shell or Lua/YAML
# metacharacters, since it is written into both servers' configurations.
COMPONENT_PORT_HOST="${XMPP_COMPONENT_PORT:-5347}"
export XMPP_COMPONENT_PORT="$COMPONENT_PORT_HOST"
export XMPP_COMPONENT_SECRET="tacky-component-secret"
# The component's domain: XMPP_COMPONENT_DOMAIN, else component.<domain>
# (Openfire keeps that one for itself; with_openfire.sh names another).
# XMPP_APUSH=1 (with_ejabberd.sh, with_prosody.sh): anotherim-server's image with
# its mod_apush on, and the component as the App Server that module takes for
# the server's own (integration/test_push_ours.tcl).
if [ "${XMPP_APUSH-}" = 1 ]; then XMPP_COMPONENT_DOMAIN="${XMPP_COMPONENT_DOMAIN:-push.${DOMAIN}}"; export XMPP_APUSH; fi
COMPONENT_DOMAIN="${XMPP_COMPONENT_DOMAIN:-component.${DOMAIN}}"
export XMPP_COMPONENT_DOMAIN="$COMPONENT_DOMAIN"

# The accounts registered at start-up: XMPP_USERS ("user:pass user:pass",
# a peer rig's few), else the suites' whole list below.
USERS=(
  "test:testpass"
  "romeo:romeopass"
  "juliet:julietpass"
  "omemoa:omemoapass"
  "omemob:omemobpass"
  "search1a:search1apass"
  "search1b:search1bpass"
  "search2a:search2apass"
  "search2b:search2bpass"
  "search3a:search3apass"
  "search3b:search3bpass"
  "search4a:search4apass"
  "search4b:search4bpass"
  "search5a:search5apass"
  "search5b:search5bpass"
  "search6a:search6apass"
  "search6b:search6bpass"
  # test_catchup_history.tcl and test_catchup_rooms.tcl: the recipients
  # (catchupa, catchupb) and their senders, no other suite's, so each
  # archive holds only what those suites send.
  "catchupa:catchupapass"
  "catchupb:catchupbpass"
  "catchup0:catchup0pass"
  "catchup1:catchup1pass"
  "catchup2:catchup2pass"
  "catchup3:catchup3pass"
  "catchup4:catchup4pass"
  "catchup5:catchup5pass"
  "catchup6:catchup6pass"
  "catchup7:catchup7pass"
  "catchup8:catchup8pass"
  "catchup9:catchup9pass"
  # test_message.tcl's mam-complete-removes-hole: a pair no other suite
  # writes to, so their archive holds only what that case sends.
  "mamholea:mamholeapass"
  "mamholeb:mamholebpass"
  # test_sm_window.tcl: a pair that floods each other, kept off everyone
  # else's rosters and archives.
  "smwina:smwinapass"
  "smwinb:smwinbpass"
  # test_stream_caps.tcl: the victim an over-cap stanza is aimed at, and the
  # attacker that raw-sends it; on no other suite's roster or archive.
  "xmlcapa:xmlcapapass"
  "xmlcapb:xmlcapbpass"
  # test_tier_keep.tcl: an account locked and unlocked on a split store,
  # and the peer that watches its presence.
  "tierkeepa:tierkeepapass"
  "tierkeepb:tierkeepbpass"
  # test_strangers.tcl: a pair that are no contacts of each other, on no
  # other suite's roster or archive.
  "strangera:strangerapass"
  "strangerb:strangerbpass"
  # test_strangers.tcl's strangers-allowed case: a second such pair, whose
  # archives never hold a message of the first pair's cases.
  "strangerc:strangercpass"
  "strangerd:strangerdpass"
  # Its cases of a stranger's chat opened, and of a yes after more words.
  "strangere:strangerepass"
  "strangerf:strangerfpass"
  "strangerg:strangergpass"
  "strangerh:strangerhpass"
  # test_omemo_flood.tcl: the account a contact floods with OMEMO key
  # exchanges, and that contact; on no other suite's roster or archive.
  "kexfloodv:kexfloodvpass"
  "kexflooda:kexfloodapass"
  # test_omemo_trust_start.tcl: an account with two devices of its own and
  # the contact whose device one of them verifies.
  "trustpa:trustpapass"
  "trustpb:trustpbpass"
  # test_omemo_trust_start.tcl's take-back case: an account with two
  # devices of its own and the contact whose device it verifies, then
  # trusts blind, then verifies again.
  "trustda:trustdapass"
  "trustdb:trustdbpass"
  # test_omemo_trust_start.tcl's blind case: an account with two devices of
  # its own and the contact whose device one of them trusts blind.
  "trustba:trustbapass"
  "trustbb:trustbbpass"
  # test_omemo_trust_start.tcl's verified-tier cases: a decision through
  # the store, an own device nobody decided about, the move of an old list.
  "trustva:trustvapass"
  "trustvb:trustvbpass"
  "trustua:trustuapass"
  "trustub:trustubpass"
  "trustma:trustmapass"
  "trustmb:trustmbpass"
  # test_roster.tcl: an account whose roster versions only that suite moves.
  "rosterver:rosterverpass"
  # test_special_jids.tcl: an account whose roster holds the unusual
  # contacts only that suite adds.
  "specialjid:specialjidpass"
  # test_webxdc.tcl: a pair whose apps' updates go clear and under OMEMO 2,
  # on no other suite's roster or archive.
  "wxa:wxapass"
  "wxb:wxbpass"
  # test_subscription_one_action.tcl: two fresh accounts that become
  # contacts with one action each, on no other suite's roster.
  "subonea:suboneapass"
  "suboneb:subonebpass"
  # OMEMO 2 interop: our account in test_omemo2_interop.tcl, and the
  # omemo-bot smoke test's three clients (one per OMEMO mode).
  "omemo2:omemo2pass"
  "smoke-legacy:smokepass"
  "smoke-v2:smokepass"
  "smoke-dual:smokepass"
  # COV-SUITES-B's suites, each on accounts of its own so no other suite's
  # rosters, rooms, bookmarks or passwords meet them:
  # test_muc_moderation.tcl, test_muc_config.tcl (owner, occupant, outsider)
  "modera:moderapass"
  "moderb:moderbpass"
  "moderc:modercpass"
  "cfga:cfgapass"
  "cfgb:cfgbpass"
  "cfgc:cfgcpass"
  # test_room_first_line.tcl: the rooms' owner and the one who writes early.
  "firsta:firstapass"
  "firstb:firstbpass"
  # test_bookmarks_autojoin.tcl: the bookmarker and the rooms' owner.
  "bmauto:bmautopass"
  "bmowner:bmownerpass"
  # test_muc_rejoin.tcl: the account whose link fails, and the rooms' owner.
  "mucjoina:mucjoinapass"
  "mucjoinb:mucjoinbpass"
  # test_room_resume.tcl: the account whose link is cut, and the rooms' owner.
  "roomresa:roomresapass"
  "roomresb:roomresbpass"
  # test_account_password.tcl: an account whose password that suite
  # changes (and changes back).
  "pwchange:pwchangepass"
  # test_entity_answers.tcl: the one asked, its contact, a stranger.
  "answera:answerapass"
  "answerb:answerbpass"
  "answerc:answercpass"
  # test_megolm_*.tcl (megolm/0): three room members and a newcomer, each
  # suite clearing their megolm/0 nodes first.
  "mga:mgapass"
  "mgb:mgbpass"
  "mgc:mgcpass"
  "mgd:mgdpass"
  # test_two_devices.tcl: the two-device account and its contact.
  "twodev:twodevpass"
  "twopeer:twopeerpass"
  # test_history_transfer.tcl (until 1.3.0): an account whose two devices hand its
  # history from one to the other.
  "htdev:htdevpass"
  # test_sync_store.tcl: an account pinning messages on two devices, its contact.
  "pinsync:pinsyncpass"
  "pinpeer:pinpeerpass"
  # test_mute_sync.tcl: an account whose chat levels follow it to its second
  # device, its contact.
  "mutesync:mutesyncpass"
  "mutepeer:mutepeerpass"
  # test_tags.tcl (until 1.3.0): an account per case, its workspaces on two devices.
  "tagsdev1:tagsdev1pass"
  "tagsdev2:tagsdev2pass"
  "tagsdev3:tagsdev3pass"
  # test_pep_access.tcl: a PEP node's owner, its contact, a stranger.
  "pepa:pepapass"
  "pepb:pepbpass"
  "pepc:pepcpass"
  # The messaging suites of 2026-11-07 (test_receipts, test_corrections,
  # test_reactions, test_retraction, test_replies, test_chatstates,
  # test_carbons, test_delay): a set each, on no other suite's roster or
  # archive. rcptc and the state pair statea/stateb stay strangers to
  # their peers; statec/stated are made contacts; statee follows statef.
  "rcpta:rcptapass"
  "rcptb:rcptbpass"
  "rcptc:rcptcpass"
  "corra:corrapass"
  "corrb:corrbpass"
  "reacta:reactapass"
  "reactb:reactbpass"
  "retra:retrapass"
  "retrb:retrbpass"
  "replya:replyapass"
  "replyb:replybpass"
  "statea:stateapass"
  "stateb:statebpass"
  "statec:statecpass"
  "stated:statedpass"
  "statee:stateepass"
  "statef:statefpass"
  "carba:carbapass"
  "carbb:carbbpass"
  "ticka:tickapass"
  "tickb:tickbpass"
  # test_selfchat.tcl (issue #71): an account that writes notes to itself
  # and chats with the second, on no other suite's roster or archive.
  "selfa:selfapass"
  "selfb:selfbpass"
  # test_own_notify.tcl: two devices of owna, owna writing to ownb.
  "owna:ownapass"
  "ownb:ownbpass"
  "delaya:delayapass"
  "delayb:delaybpass"
  # test_clock_skew.tcl: the device two minutes fast, on no other
  # suite's roster or archive.
  "skewa:skewapass"
  "skewb:skewbpass"
  # Suites that met an earlier suite's romeo or juliet on a rig running
  # the whole tree (a dropped link's session kept for resumption, an OMEMO
  # device left in a list), each on a pair of its own (2026-11-07):
  # test_caps2.tcl, test_jinglefile_{s5b,p2p,jet2}.tcl and
  # test_mtproto_direct.tcl (await_sole_device: one live session each;
  # parked to 2.0 with the direct mode, its pair kept).
  "capsa:capsapass"
  "capsb:capsbpass"
  "sfivea:sfiveapass"
  "sfiveb:sfivebpass"
  "ftpa:ftpapass"
  "ftpb:ftpbpass"
  "jeta:jetapass"
  "jetb:jetbpass"
  "mtpa:mtpapass"
  "mtpb:mtpbpass"
  # test_chat_unread.tcl: an account with two devices of its own that
  # mark a chat unread, and the contact the chat is with.
  "unreada:unreadapass"
  "unreadb:unreadbpass"
  # test_chatlist_sync.tcl: an account whose two devices share pins and
  # unread marks through the sync store.
  "clsync:clsyncpass"
  # test_chatstyle.tcl (until 1.3.0): an account with two devices of its own that share
  # their chat styles.
  "stylea:styleapass"
  # test_account_appearance.tcl (until 1.3.0): an account with two devices of its own
  # (its accent, background, publish switch and per-chat looks) and the
  # contact who sees, or does not see, its published appearance.
  "appa:appapass"
  "appb:appbpass"
  # test_mucsub.tcl: the rooms' owner and the subscriber.
  "mucsa:mucsapass"
  "mucsb:mucsbpass"
  # test_muc_ghost.tcl: the account with two devices (a PC and a phone) out
  # of a room they follow, and the room's member who talks in it.
  "ghosta:ghostapass"
  "ghostb:ghostbpass"
  # test_stickers.tcl (stka publishes the rig's catalogue) and
  # test_message.tcl's mixed-case case.
  "stka:stkapass"
  "stkb:stkbpass"
  "casea:caseapass"
  "caseb:casebpass"
  # test_bookmarks.tcl: an account whose bookmarks only that suite writes
  # (romeo's carry test_flaky_send's and test_muc_own_nick's rooms).
  "bmplain:bmplainpass"
  # test_ephemeral.tcl: the account with two devices and its peer.
  "epha:ephapass"
  "ephb:ephbpass"
  # test_shared_pins.tcl: two mutual contacts and a stranger to the first,
  # all three in a room the first owns.
  "spina:spinapass"
  "spinb:spinbpass"
  "spinc:spincpass"
  # test_identify.tcl: the account that asks, and the person it asks about,
  # who owns the suite's room.
  "identa:identapass"
  "identb:identbpass"
  # test_mux_voice.tcl: three members of one MUX room's voice channels.
  "vox1:vox1pass"
  "vox2:vox2pass"
  "vox3:vox3pass"
  # test_megolm_voice.tcl: a MUX room's Megolm voice channel (megolm-0 §9):
  # three in the call, a blocked device and an unpublished one.
  "mgv1:mgv1pass"
  "mgv2:mgv2pass"
  "mgv3:mgv3pass"
  "mgv4:mgv4pass"
  "mgv5:mgv5pass"
  # test_catchup_e2e.tcl: the account that goes away (two devices of its
  # own), its contact who writes, and the rooms' owner; on no other suite's
  # roster, archive or room.
  "e2ea:e2eapass"
  "e2eb:e2ebpass"
  "e2ec:e2ecpass"
  # test_catchup_walk.tcl: the account that goes away and its two contacts,
  # the archive read whole after each run.
  "walka:walkapass"
  "walkb:walkbpass"
  "walkc:walkcpass"
  # test_verify.tcl: an account whose two devices verify each other
  # (verify/0), on no other suite's device list.
  "vfdev:vfdevpass"
  # test_history_late_device.tcl: a fresh device whose unreadable rows the
  # account's older device fills once it comes online and is verified.
  "hldev:hldevpass"
  # test_omemo_atm.tcl: alice (her devices verify each other, verify/0) and
  # bob, one pair per case, on no other suite's device lists.
  "atmalice1:atmalice1pass"
  "atmbob1:atmbob1pass"
  "atmalice2:atmalice2pass"
  "atmbob2:atmbob2pass"
  "atmalice3:atmalice3pass"
  "atmbob3:atmbob3pass"
  "atmalice4:atmalice4pass"
  "atmbob4:atmbob4pass"
  "atmalice5:atmalice5pass"
  "atmbob5:atmbob5pass"
  # test_push_wakes.tcl: the phone and who writes to it, no registration of
  # another suite's on them.
  "pushromeo:pushromeopass"
  "pushjuliet:pushjulietpass"
)
if [ -n "${XMPP_USERS-}" ]; then
  read -ra USERS <<<"$XMPP_USERS"
fi

# ─── Functions ───────────────────────────────────────────────────────────────

# Remove stale containers from earlier runs of this launcher, then refuse to
# start while anything still listens on one of this rig's ports. Every
# launcher names its container <server>-rig-<XMPP_PORT>-$$, so anything still
# carrying that prefix is a leftover of a rig on these ports, and a rig on
# other ports is left alone; with --network host nothing is "published", which is
# also why the legacy publish= filter never found anything (and podman
# rejects it). A port still taken after that is another rig's or another
# program's: under --network host the server would fail to bind it, keep
# running, and the readiness checks (lib_port_open) would be answered by
# the other listener, so the suites would pass against the wrong server --
# the component port above all, which both servers accept with the same
# domain and secret. Rigs side by side each set their own XMPP_PORT,
# XMPP_HTTP_PORT and XMPP_COMPONENT_PORT.
# Every port a launcher uses, given and derived, is a TCP/UDP port: each
# NAME=VALUE must be an integer in 1..65535, else the launcher stops before
# it starts anything, naming the port and the variable that sets it (a
# client port near the top of the range pushes the ports derived above it
# past 65535).
lib_check_ports() {
  local pair name value bad=0
  for pair in "$@"; do
    name="${pair%%=*}"
    value="${pair#*=}"
    if ! [[ "$value" =~ ^[0-9]+$ ]] || [ "$value" -lt 1 ] || [ "$value" -gt 65535 ]; then
      echo "$(basename "$0"): $name is $value, not a port in 1..65535 (from XMPP_PORT=$PORT_HOST, XMPP_HTTP_PORT=$HTTP_PORT_HOST; set it, or move the rig lower)" >&2
      bad=1
    fi
  done
  [ "$bad" -eq 0 ] || exit 1
}

lib_ensure_port_free() {
  local container_name="$1"
  local prefix="${container_name%-*}-"
  local cid
  for cid in $("$CTR" ps -a --filter "name=${prefix}" --format '{{.ID}}' 2>/dev/null || true); do
    "$CTR" rm -f -v "$cid" >/dev/null 2>&1 || true
  done
  "$CTR" rm -f -v "$container_name" >/dev/null 2>&1 || true
  local entry port var
  for entry in "XMPP_PORT:${PORT_HOST}" "XMPP_HTTP_PORT:${HTTP_PORT_HOST}" \
               "XMPP_COMPONENT_PORT:${COMPONENT_PORT_HOST}"; do
    var="${entry%%:*}"
    port="${entry##*:}"
    if lib_port_open "$port"; then
      echo "ERROR: 127.0.0.1:${port} is already taken (another rig?); set ${var} to a free port." >&2
      exit 1
    fi
  done
}

# Pre-start cleanup: stale containers, temp dir.
lib_cleanup_stale() {
  local test_dir="$1"
  local container_name="$2"
  lib_ensure_port_free "$container_name"
  rm -rf "$test_dir" >/dev/null 2>&1 || true
}

# Teardown: stop container, remove temp dir.
lib_cleanup() {
  local container_name="$1"
  local test_dir="$2"
  local display_name="$3"
  "$CTR" rm -f -v "$container_name" >/dev/null 2>&1 || true
  rm -rf "$test_dir"
}

# Generate a private CA and a server certificate it signs, for DOMAIN.
# Sets SPOOF_SSL_CERT to the CA certificate: that is what the suites hand to
# `backend -tls-ca`, a trust anchor. The legacy rig used one self-signed
# certificate for both roles; rustls refuses that shape (an end entity with
# CA:TRUE, "CaUsedAsEndEntity"), and a real CA is what -tls-ca is for.
lib_generate_certs() {
  local test_dir="$1"
  local certs="${test_dir}/certs"
  mkdir -p "$certs" "${test_dir}/conf"

  openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
    -subj "/CN=another-tacky test CA" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -keyout "${certs}/ca.key" -out "${certs}/ca.crt" >/dev/null 2>&1

  openssl req -nodes -newkey rsa:2048 \
    -subj "/CN=${DOMAIN}" \
    -addext "subjectAltName=DNS:${DOMAIN},IP:127.0.0.1" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature,keyEncipherment" \
    -addext "extendedKeyUsage=serverAuth" \
    -keyout "${certs}/${DOMAIN}.key" -out "${certs}/${DOMAIN}.csr" >/dev/null 2>&1

  openssl x509 -req -days 365 -copy_extensions copy \
    -in "${certs}/${DOMAIN}.csr" -CA "${certs}/ca.crt" -CAkey "${certs}/ca.key" \
    -CAcreateserial -out "${certs}/${DOMAIN}.crt" >/dev/null 2>&1

  rm -f "${certs}/${DOMAIN}.csr" "${certs}/ca.srl"
  # The server reads its key as an unprivileged user inside the container.
  chmod 644 "${certs}/${DOMAIN}.key" "${certs}/${DOMAIN}.crt" "${certs}/ca.crt"
  export SPOOF_SSL_CERT="${certs}/ca.crt"
}

# Pull the Docker image, with three ways of not depending on the registry
# (Docker Hub's anonymous pull limit, met by several lanes' rigs at once on
# 2026-11-07, fails every rig at its pull otherwise):
#   - XMPP_PULL=0 takes an image already here as it is, tag or digest;
#   - an image pinned by digest cannot change, so a local copy of it is it
#     and is never pulled again;
#   - a tag whose pull fails (a rate limit, no network) runs on the local
#     copy, said so, when there is one.
lib_image_here() {
  "$CTR" image exists "$1" 2>/dev/null || "$CTR" image inspect "$1" >/dev/null 2>&1
}
lib_pull_image() {
  local image="$1"
  # A local build has nowhere to be pulled from.
  case $image in localhost/*) return 0 ;; esac
  if [ "${XMPP_PULL:-1}" = 0 ] && lib_image_here "$image"; then
    return 0
  fi
  case $image in
    *@sha256:*) lib_image_here "$image" && return 0 ;;
  esac
  echo ">>> Pulling image: ${image}"
  if ! "$CTR" pull --quiet "$image"; then
    lib_image_here "$image" || return 1
    echo ">>> WARNING: could not pull ${image}; running the local copy" >&2
  fi
}

# Wait for the server to become ready.
# $1 = display name, $2 = max wait seconds, $3 = interval seconds,
# $4 = check function name (called with no args, must return 0 when ready).
# $5, optional: the container whose log tail to print when the wait fails,
# so a server that refuses its configuration says why before the rig tears
# it down.
lib_wait_for_ready() {
  local display_name="$1"
  local max_wait="$2"
  local interval="$3"
  local check_fn="$4"
  local container_name="${5:-}"
  local elapsed=0

  until "$check_fn"; do
    sleep "$interval"
    elapsed=$((elapsed + interval))
    if [ "$elapsed" -ge "$max_wait" ]; then
      echo "ERROR: ${display_name} did not start within ${max_wait}s."
      if [ -n "$container_name" ]; then
        echo "--- last lines of the ${display_name} container log:"
        "$CTR" logs --tail 40 "$container_name" 2>&1 | sed 's/^/    /'
      fi
      exit 1
    fi
  done
}

# 0 when something accepts a TCP connection on 127.0.0.1:$1 (the readiness
# checks: the client port, and the component port beside it).
lib_port_open() {
  if [ -n "${RIG_PROBE-}" ]; then
    "$CTR" exec "$RIG_PROBE" bash -c "(exec 3<>/dev/tcp/127.0.0.1/$1)" 2>/dev/null
    return
  fi
  (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null
}

# The network a rig's container joins: the host's, or with RIG_POD
# (tests/servers/with_pod.sh) that pod's, a network namespace of the rig's
# own where a suite may cut the calls' UDP.
lib_net_args() {
  if [ -n "${RIG_POD-}" ]; then
    printf '%s\n' --pod "$RIG_POD"
  else
    printf '%s\n' --network host
  fi
}

# Create test user accounts.
# $1 = container name, $2 = register function name.
# The register function is called as: $register_fn $username $domain $password
lib_create_users() {
  local container_name="$1"
  local register_fn="$2"
  local missing=""

  for entry in "${USERS[@]}"; do
    local username="${entry%%:*}"
    local password="${entry##*:}"

    # A crowded machine fails one now and then, and a suite then waits for a
    # sign-in that cannot come: tried again, and said when it did not help.
    "$register_fn" "$container_name" "$username" "$DOMAIN" "$password" \
      || { sleep 1; "$register_fn" "$container_name" "$username" "$DOMAIN" "$password"; } \
      || missing="${missing:+$missing }$username"
  done
  if [ -n "$missing" ]; then echo "WARNING: not registered: $missing" >&2; fi
}

# Print a single-line ready banner.
lib_banner() {
  local display_name="$1"
  echo ""
  echo ">>> ${display_name} ready (${DOMAIN} at ${XMPP_CONNECT_HOST}:${PORT_HOST}, component ${COMPONENT_DOMAIN} at ${XMPP_CONNECT_HOST}:${COMPONENT_PORT_HOST}, SPOOF_SSL_CERT=${SPOOF_SSL_CERT})"
  echo ""
}

# Run the user's command with proper exit-code handling.
# RIG_RESTARTS=DIR, a folder under the checkout's _build that the suites see:
# a file DIR/req has the server's container started again, in order, its data
# kept (on disk then, not in memory), and DIR/ack says when it answers.
lib_restarts() {
  local container="$1" ready="$2" dir="$root_dir/$RIG_RESTARTS"
  mkdir -p "$dir"; rm -f "$dir/req" "$dir/ack"
  (
    while "$CTR" container inspect "$container" >/dev/null 2>&1; do
      if [ -e "$dir/req" ]; then
        rm -f "$dir/req"
        "$CTR" restart -t 20 "$container" >/dev/null 2>&1
        for _ in $(seq 60); do "$ready" && break; sleep 0.5; done
        touch "$dir/ack"
      fi
      sleep 0.3
    done
  ) &
}
root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

lib_run_command() {
  if [ "$#" -eq 0 ]; then
    echo ">>> No command provided. Container will be torn down now."
    return 0
  fi

  set +e
  "$@"
  local exit_code=$?
  set -e
  exit ${exit_code}
}
