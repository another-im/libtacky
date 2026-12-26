#!/usr/bin/env bash
# with_bot.sh — start an OMEMO echo-bot sidecar alongside a running test
# server (prosody from tests/servers/with_prosody.sh, ejabberd from
# with_ejabberd.sh, MongooseIM from with_mongooseim.sh or Openfire from
# with_openfire.sh) and run <command> with the bot present. Trap-driven
# teardown.
#
# Usage:
#   tests/servers/with_prosody.sh  tests/servers/omemo-bot/with_bot.sh <command> [args...]
#   tests/servers/with_ejabberd.sh tests/servers/omemo-bot/with_bot.sh <command> [args...]
#   tests/servers/with_mongooseim.sh tests/servers/omemo-bot/with_bot.sh <command> [args...]
#   tests/servers/with_openfire.sh tests/servers/omemo-bot/with_bot.sh <command> [args...]
#
# One container runs every bot OMEMO_BOTS names ("user:password:mode ...",
# mode legacy, v2 or dual: see bot.py), by default three:
#   bot@example.local       legacy  OMEMO 0.3 only (Gajim-like)
#   bot-v2@example.local    v2      OMEMO 2 only (Kaidan-like)
#   bot-dual@example.local  dual    both (Conversations with OMEMO 2)
# OMEMO_BOTS="bot:botpass:legacy" runs the legacy bot alone, as before.
#
# Inside <command> the following are exported:
#   OMEMO_BOT_JID         the legacy bot, bot@example.local (the first bot
#                         when none is legacy)
#   OMEMO_BOT_PASSWORD    its password, botpass
#   OMEMO_BOT_LEGACY_JID, OMEMO_BOT_V2_JID, OMEMO_BOT_DUAL_JID
#                         the bot of each mode, each only when one runs
#   OMEMO_BOTS            the bots, as above
#   OMEMO_BOT_CONTAINER   container name (e.g. for `"$CTR" exec`)
#   OMEMO_SERVER_CONTAINER, OMEMO_SERVER_REGISTER
#                         the server's container and its register command
#                         ("/usr/bin/prosodyctl register" / "ejabberdctl register" /
#                         "mim-register" / "of-register", then user domain
#                         password), for
#                         more accounts
# Plus everything the server launcher exports: SPOOF_SSL_CERT, XMPP_SERVER.
#
# The container runtime is whichever of podman and docker is installed
# (CONTAINER_ENGINE overrides); the detection is _lib.sh's, which sets CTR.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../_lib.sh"

# Tagged by what goes into it, so rigs of different checkouts side by side
# (worktrees, another branch's bot) never retag each other's image mid-run.
IMAGE="tacky-omemo-bot:$(cat "$SCRIPT_DIR"/Dockerfile "$SCRIPT_DIR"/requirements.txt "$SCRIPT_DIR"/*.py | sha256sum | cut -c1-12)"
BOT_READY_TIMEOUT="${BOT_READY_TIMEOUT:-60}"

DOMAIN="example.local"
XMPP_PORT="${XMPP_PORT:-${PORT_HOST:-5222}}"

export OMEMO_BOTS="${OMEMO_BOTS:-bot:botpass:legacy bot-v2:botpass:v2 bot-dual:botpass:dual}"
read -r -a BOTS <<<"$OMEMO_BOTS"
unset OMEMO_BOT_LEGACY_JID OMEMO_BOT_V2_JID OMEMO_BOT_DUAL_JID
main_user="" main_pass=""
for entry in "${BOTS[@]}"; do
  IFS=: read -r user pass mode <<<"$entry"
  case "$mode" in
    legacy) export OMEMO_BOT_LEGACY_JID="${OMEMO_BOT_LEGACY_JID:-${user}@${DOMAIN}}" ;;
    v2)     export OMEMO_BOT_V2_JID="${OMEMO_BOT_V2_JID:-${user}@${DOMAIN}}" ;;
    dual)   export OMEMO_BOT_DUAL_JID="${OMEMO_BOT_DUAL_JID:-${user}@${DOMAIN}}" ;;
    *) echo "ERROR: OMEMO_BOTS entry ${entry}: mode must be legacy, v2 or dual" >&2; exit 2 ;;
  esac
  # The bot the suites call "the bot": the first legacy one, else the first.
  if [ -z "$main_user" ] || { [ "$mode" = legacy ] && [ "${main_mode-}" != legacy ]; }; then
    main_user=$user main_pass=$pass main_mode=$mode
  fi
done
export OMEMO_BOT_JID="${main_user}@${DOMAIN}"
export OMEMO_BOT_PASSWORD="$main_pass"
export OMEMO_BOT_CONTAINER="omemo-bot-test-$$"

if [ -z "${SPOOF_SSL_CERT:-}" ]; then
  echo "ERROR: SPOOF_SSL_CERT not set — run this via tests/servers/with_prosody.sh or with_ejabberd.sh" >&2
  exit 2
fi

# The bot's log is read from the file bot.py writes inside the container, not
# from "$CTR" logs: podman's log driver is journald, which drops a user's
# lines past 10000 in 30 s, and right after a whole-suite run (its Prosody
# logs at debug) the bot's "OMEMO bot online" was dropped. So the bot came
# online and this script waited 60 s for a line it would never see (two
# whole-suite runs of six on 2026-10-05; the server's own log, in the same
# journal, showed the bot bound and present the whole time). The engine's log
# is the fallback when the container is gone (its Python died before logging).
BOT_LOG=/tmp/omemo-bot.log
bot_log() {
  "$CTR" exec "$OMEMO_BOT_CONTAINER" cat "$BOT_LOG" 2>/dev/null \
    || "$CTR" logs "$OMEMO_BOT_CONTAINER" 2>&1 || true
}

# The last step bot.py logged on its way online, for the error message.
bot_stage() {
  local log
  log=$(bot_log)
  case "$log" in
    *"JID set to"*)               echo "it bound a resource, but its OMEMO session manager (device list and bundle publish to PEP) did not finish" ;;
    *"authenticated, binding"*)   echo "it authenticated, but resource binding did not finish" ;;
    *"authentication failed"*)    echo "the server refused every SASL mechanism it tried (was ${OMEMO_BOT_JID} registered?)" ;;
    *"TLS up, authenticating"*)   echo "TLS came up, but SASL authentication did not finish" ;;
    *"connected, negotiating"*)   echo "the TCP connection opened, but the stream or STARTTLS negotiation did not finish" ;;
    *"connection failed"*)        echo "its dial to ${DOMAIN}:${XMPP_PORT} kept failing" ;;
    *"connecting"*)               echo "its dial to ${DOMAIN}:${XMPP_PORT} never completed (name lookup or TCP connect hung)" ;;
    *"starting"*)                 echo "it set up but never started dialing" ;;
    *)                            echo "its Python never got as far as logging (imports or start-up hung or died)" ;;
  esac
}

cleanup() {
  if [ -n "${DUMP_BOT_LOGS:-}" ]; then
    echo "===== BOT LOGS =====" >&2
    bot_log >&2
    echo "===== /BOT LOGS =====" >&2
  fi
  "$CTR" rm -f "$OMEMO_BOT_CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM HUP

# Whichever launcher is running: its container name says which, and each
# server registers an account with its own ctl tool (same argument order).
echo ">>> Locating server container"
# The launcher that started us names its server (XMPP_SERVER) and its
# container (XMPP_SERVER_CONTAINER); without them, the rig of either kind
# running on this XMPP_PORT. Several rigs may run at once, each on its own
# ports, so the first server container found may be another one's.
SERVER_CONTAINER="${XMPP_SERVER_CONTAINER-}"
case "${XMPP_SERVER-}" in
  ejabberd) REGISTER=(ejabberdctl register) ;;
  prosody)  REGISTER=(/usr/bin/prosodyctl register) ;;
  # The image's wrapper over mongooseimctl, same argument order
  # (tests/servers/mongooseim/mim-register).
  mongoose) REGISTER=(mim-register) ;;
  # The image's account script over the REST API plugin, same argument
  # order (tests/servers/openfire/of-register).
  openfire) REGISTER=(of-register) ;;
esac
if [ -z "$SERVER_CONTAINER" ] && [ -z "${XMPP_SERVER-}" -o "${XMPP_SERVER-}" = "prosody" ]; then
  SERVER_CONTAINER="$("$CTR" ps --filter "name=prosody-rig-${XMPP_PORT:-5222}-" --format '{{.Names}}' | head -n1)"
  REGISTER=(/usr/bin/prosodyctl register)
fi
if [ -z "$SERVER_CONTAINER" ] && [ -z "${XMPP_SERVER-}" -o "${XMPP_SERVER-}" = "ejabberd" ]; then
  SERVER_CONTAINER="$("$CTR" ps --filter "name=ejabberd-rig-${XMPP_PORT:-5222}-" --format '{{.Names}}' | head -n1)"
  REGISTER=(ejabberdctl register)
fi
if [ -z "$SERVER_CONTAINER" ] && [ -z "${XMPP_SERVER-}" -o "${XMPP_SERVER-}" = "mongoose" ]; then
  SERVER_CONTAINER="$("$CTR" ps --filter "name=mongooseim-rig-${XMPP_PORT:-5222}-[0-9]" --format '{{.Names}}' | head -n1)"
  REGISTER=(mim-register)
fi
if [ -z "$SERVER_CONTAINER" ]; then
  echo "ERROR: no prosody-rig-*, ejabberd-rig-* or mongooseim-rig-* container running on port ${XMPP_PORT:-5222}" >&2
  exit 2
fi
echo "    found: $SERVER_CONTAINER"
export OMEMO_SERVER_CONTAINER="$SERVER_CONTAINER"
export OMEMO_SERVER_REGISTER="${REGISTER[*]}"

echo ">>> Building $IMAGE (cached layers reused on re-run)"
build_start=$SECONDS
"$CTR" build --network host -t "$IMAGE" "$SCRIPT_DIR"
echo "    built in $((SECONDS - build_start))s"

for entry in "${BOTS[@]}"; do
  IFS=: read -r user pass mode <<<"$entry"
  echo ">>> Registering ${user}@${DOMAIN} (${mode})"
  "$CTR" exec "$SERVER_CONTAINER" \
    "${REGISTER[@]}" "$user" "$DOMAIN" "$pass" >/dev/null 2>&1 || true
done

echo ">>> Starting bot sidecar ($OMEMO_BOT_CONTAINER)"
# The bot dials the domain by name; the host has no /etc/hosts entry for it
# (see _lib.sh), so the container gets its own.
"$CTR" run -d --name "$OMEMO_BOT_CONTAINER" \
  $(if [ -n "${RIG_POD-}" ]; then echo --pod "$RIG_POD"; else echo --network host --add-host "${DOMAIN}:127.0.0.1"; fi) \
  -e OMEMO_BOTS="$OMEMO_BOTS" \
  -e BOT_DOMAIN="$DOMAIN" \
  -e XMPP_HOST="$DOMAIN" \
  -e XMPP_PORT="$XMPP_PORT" \
  -e CA_PATH=/opt/ca.crt \
  -v "${SPOOF_SSL_CERT}:/opt/ca.crt:ro" \
  "$IMAGE" >/dev/null

echo ">>> Waiting for 'OMEMO bot online' from ${#BOTS[@]} bot(s) (max ${BOT_READY_TIMEOUT}s)"
wait_start=$SECONDS
bots_online() {
  local n
  n=$("$CTR" exec "$OMEMO_BOT_CONTAINER" grep -c 'OMEMO bot online' "$BOT_LOG" 2>/dev/null) || true
  echo "${n:-0}"
}
until [ "$(bots_online)" -ge "${#BOTS[@]}" ]; do
  if [ "$("$CTR" inspect -f '{{.State.Running}}' "$OMEMO_BOT_CONTAINER" 2>/dev/null)" != true ]; then
    echo "ERROR: the bot exited after $((SECONDS - wait_start))s before coming online; $(bot_stage)" >&2
    echo "--- bot logs ---" >&2
    "$CTR" logs "$OMEMO_BOT_CONTAINER" >&2 2>&1 || true
    exit 1
  fi
  if [ $((SECONDS - wait_start)) -ge "$BOT_READY_TIMEOUT" ]; then
    echo "ERROR: bot did not come online within ${BOT_READY_TIMEOUT}s: $(bot_stage)" >&2
    echo "--- bot logs ---" >&2
    bot_log >&2
    exit 1
  fi
  sleep 1
done
echo "    ${#BOTS[@]} bot(s) online after $((SECONDS - wait_start))s"

if [ "$#" -eq 0 ]; then
  echo ">>> No command provided. Bot container will be torn down now."
  exit 0
fi

set +e
"$@"
rc=$?
set -e

if [ $rc -ne 0 ]; then
  echo "--- bot logs (on failure) ---" >&2
  bot_log >&2
fi

exit $rc
