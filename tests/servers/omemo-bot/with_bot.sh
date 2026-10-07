#!/usr/bin/env bash
# with_bot.sh — start an OMEMO echo-bot sidecar alongside a running test
# server (prosody from tests/servers/with_prosody.sh, or ejabberd from
# with_ejabberd.sh) and run <command> with the bot present. Trap-driven
# teardown.
#
# Usage:
#   tests/servers/with_prosody.sh  tests/servers/omemo-bot/with_bot.sh <command> [args...]
#   tests/servers/with_ejabberd.sh tests/servers/omemo-bot/with_bot.sh <command> [args...]
#
# Inside <command> the following are exported:
#   OMEMO_BOT_JID         bot@example.local
#   OMEMO_BOT_PASSWORD    botpass
#   OMEMO_BOT_CONTAINER   container name (e.g. for `"$CTR" exec`)
# Plus everything the server launcher exports: SPOOF_SSL_CERT, XMPP_SERVER.
#
# The container runtime is whichever of podman and docker is installed
# (CONTAINER_ENGINE overrides); the detection is _lib.sh's, which sets CTR.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../_lib.sh"

IMAGE="tacky-omemo-bot:test"
BOT_READY_TIMEOUT="${BOT_READY_TIMEOUT:-60}"

DOMAIN="example.local"
BOT_USER="bot"
BOT_PASSWORD="botpass"
XMPP_PORT="${XMPP_PORT:-${PORT_HOST:-5222}}"

export OMEMO_BOT_JID="${BOT_USER}@${DOMAIN}"
export OMEMO_BOT_PASSWORD="$BOT_PASSWORD"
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
# The launcher that started us says which server (XMPP_SERVER); without
# it, whichever is running. Both may run at once, each on its own ports.
SERVER_CONTAINER=""
if [ "${XMPP_SERVER-}" != "ejabberd" ]; then
  SERVER_CONTAINER="$("$CTR" ps --filter 'name=prosody-test-' --format '{{.Names}}' | head -n1)"
  REGISTER=(prosodyctl register)
fi
if [ -z "$SERVER_CONTAINER" ] && [ "${XMPP_SERVER-}" != "prosody" ]; then
  SERVER_CONTAINER="$("$CTR" ps --filter 'name=ejabberd-test-' --format '{{.Names}}' | head -n1)"
  REGISTER=(ejabberdctl register)
fi
if [ -z "$SERVER_CONTAINER" ]; then
  echo "ERROR: no prosody-test-* or ejabberd-test-* container running" >&2
  exit 2
fi
echo "    found: $SERVER_CONTAINER"

echo ">>> Building $IMAGE (cached layers reused on re-run)"
build_start=$SECONDS
"$CTR" build --network host -t "$IMAGE" "$SCRIPT_DIR"
echo "    built in $((SECONDS - build_start))s"

echo ">>> Registering ${OMEMO_BOT_JID}"
"$CTR" exec "$SERVER_CONTAINER" \
  "${REGISTER[@]}" "$BOT_USER" "$DOMAIN" "$BOT_PASSWORD" >/dev/null 2>&1 || true

echo ">>> Starting bot sidecar ($OMEMO_BOT_CONTAINER)"
# The bot dials the domain by name; the host has no /etc/hosts entry for it
# (see _lib.sh), so the container gets its own.
"$CTR" run -d --name "$OMEMO_BOT_CONTAINER" \
  --network host \
  --add-host "${DOMAIN}:127.0.0.1" \
  -e BOT_JID="$OMEMO_BOT_JID" \
  -e BOT_PASSWORD="$BOT_PASSWORD" \
  -e XMPP_HOST="$DOMAIN" \
  -e XMPP_PORT="$XMPP_PORT" \
  -e CA_PATH=/opt/ca.crt \
  -v "${SPOOF_SSL_CERT}:/opt/ca.crt:ro" \
  "$IMAGE" >/dev/null

echo ">>> Waiting for 'OMEMO bot online' (max ${BOT_READY_TIMEOUT}s)"
wait_start=$SECONDS
until "$CTR" exec "$OMEMO_BOT_CONTAINER" grep -q 'OMEMO bot online' "$BOT_LOG" 2>/dev/null; do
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
echo "    bot online after $((SECONDS - wait_start))s"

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
