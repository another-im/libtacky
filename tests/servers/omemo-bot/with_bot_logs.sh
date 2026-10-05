#!/usr/bin/env bash
# Variant of with_bot.sh that also dumps the bot's log to stderr after the
# command finishes, so we can see what the bot thought of our messages. The
# dump is with_bot.sh's own (DUMP_BOT_LOGS, in its teardown): the container's
# name is with_bot.sh's, and this script cannot read it back afterwards.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DUMP_BOT_LOGS=1 exec "$SCRIPT_DIR/with_bot.sh" "$@"
