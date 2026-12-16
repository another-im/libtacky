#!/usr/bin/env bash
# live.sh -- the upgrade on one real rig. Run inside a server launcher and
# the OMEMO bot, as every rig suite is:
#
#   XMPP_PORT=52222 XMPP_HTTP_PORT=52280 XMPP_COMPONENT_PORT=52347 \
#   tests/servers/with_ejabberd.sh tests/servers/omemo-bot/with_bot.sh \
#       tests/upgrade/live.sh OLD_TREE STORE_DIR
#
# old (OLD_TREE) -> away (romeo writes, this checkout) -> new (this
# checkout, same store) -> fresh (a second device, this checkout) -> second
# (the upgraded one starts again). Results: STORE_DIR/live-*.txt.
set -uo pipefail
new=$(cd "$(dirname "$0")/../.." && pwd)
old=$(cd "${1:?OLD_TREE}" && pwd)
store=${2:?STORE_DIR}
rm -rf "$store"; mkdir -p "$store"; store=$(cd "$store" && pwd)
args="-v $new/tests/upgrade:/upgrade:ro -v $store:/store"
run() { local tree=$1; shift; ( cd "$tree" && LIBTACKY_RUN_ARGS="$args" tests/servers/in_image.sh tclsh9.0 /upgrade/live.tcl "$@" /store ); }
run "$old" old
run "$new" away
run "$new" new
run "$new" fresh
run "$new" second
grep -h "^FAIL" "$store"/live-*.txt || true
