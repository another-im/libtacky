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

cleanup() {
  if [ -n "${DUMP_BOT_LOGS:-}" ]; then
    echo "===== BOT LOGS =====" >&2
    "$CTR" logs "$OMEMO_BOT_CONTAINER" >&2 2>&1 || true
    echo "===== /BOT LOGS =====" >&2
  fi
  "$CTR" rm -f "$OMEMO_BOT_CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM HUP

# Whichever launcher is running: its container name says which, and each
# server registers an account with its own ctl tool (same argument order).
echo ">>> Locating server container"
SERVER_CONTAINER="$("$CTR" ps --filter 'name=prosody-test-' --format '{{.Names}}' | head -n1)"
REGISTER=(prosodyctl register)
if [ -z "$SERVER_CONTAINER" ]; then
  SERVER_CONTAINER="$("$CTR" ps --filter 'name=ejabberd-test-' --format '{{.Names}}' | head -n1)"
  REGISTER=(ejabberdctl register)
fi
if [ -z "$SERVER_CONTAINER" ]; then
  echo "ERROR: no prosody-test-* or ejabberd-test-* container running" >&2
  exit 2
fi
echo "    found: $SERVER_CONTAINER"

echo ">>> Building $IMAGE (cached layers reused on re-run)"
"$CTR" build --network host -t "$IMAGE" "$SCRIPT_DIR"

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
elapsed=0
until "$CTR" logs "$OMEMO_BOT_CONTAINER" 2>&1 | grep -q 'OMEMO bot online'; do
  sleep 1
  elapsed=$((elapsed + 1))
  if [ "$elapsed" -ge "$BOT_READY_TIMEOUT" ]; then
    echo "ERROR: bot did not come online within ${BOT_READY_TIMEOUT}s" >&2
    echo "--- bot logs ---" >&2
    "$CTR" logs "$OMEMO_BOT_CONTAINER" >&2 || true
    exit 1
  fi
done
echo "    bot online"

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
  "$CTR" logs "$OMEMO_BOT_CONTAINER" >&2 || true
fi

exit $rc
