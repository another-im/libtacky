#!/usr/bin/env bash
# run-smoke.sh — invoke smoke.py inside the bot container's venv: every bot
# mode against a client of each mode (legacy, v2, dual), then a room with
# the legacy and the v2 bot (see smoke.py). Designed to be the <command>
# passed to with_prosody.sh (or with_ejabberd.sh) + with_bot.sh:
#
#   tests/servers/with_prosody.sh \
#     tests/servers/omemo-bot/with_bot.sh \
#       tests/servers/omemo-bot/run-smoke.sh
#
# The clients' accounts (smoke-legacy, smoke-v2, smoke-dual) are in
# _lib.sh's USERS, created when the server starts. SMOKE_ROOM=0 skips the
# room case.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../_lib.sh"

if [ -z "${OMEMO_BOT_CONTAINER:-}" ] || [ -z "${OMEMO_BOTS:-}" ]; then
  echo "ERROR: OMEMO_BOT_* env not set — run via with_bot.sh" >&2
  exit 2
fi

DOMAIN="example.local"
XMPP_PORT="${XMPP_PORT:-${PORT_HOST:-5222}}"

exec "$CTR" exec \
  -e OMEMO_BOTS="$OMEMO_BOTS" \
  -e BOT_DOMAIN="$DOMAIN" \
  -e XMPP_HOST="$DOMAIN" \
  -e XMPP_PORT="$XMPP_PORT" \
  -e CA_PATH=/opt/ca.crt \
  -e SMOKE_ROOM="${SMOKE_ROOM:-1}" \
  ${SMOKE_CLIENTS:+-e SMOKE_CLIENTS="$SMOKE_CLIENTS"} \
  "$OMEMO_BOT_CONTAINER" /opt/bot-venv/bin/python /opt/smoke.py
