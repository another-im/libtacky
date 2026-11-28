#!/usr/bin/env bash
# crossversion.sh -- calls between this checkout and another libtacky
# release on one rig: the other release's checkout runs the peer
# (tests/servers/crossversion/peer.tcl, mounted into its image as one of its
# integration suites) signed in as juliet, and this checkout runs
# integration/test_calls_crossversion.tcl as romeo against it. Run inside a
# server launcher and the OMEMO bot, as every rig suite is:
#
#   tests/servers/with_ejabberd.sh tests/servers/omemo-bot/with_bot.sh \
#       tests/servers/crossversion.sh /path/to/libtacky-v1.2.25
#
# The other checkout must be built (docker/run.sh docker/in-image.sh
# another-tacky there, and its dist/libtackymedia_webrtc.so for real media).
# Each side's output: this one's on stdout, the peer's in $CX_PEER_LOG
# (default _build/crossversion-peer-<server>.log). Lane CX, 2026-11-21:
# "calls from 0.9-beta (libtacky 1.3) to stable (1.2.25) do not work".
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
old=${1:?usage: crossversion.sh /path/to/other/libtacky/checkout}
old=$(cd "$old" && pwd)
server=${XMPP_SERVER:-server}
log=${CX_PEER_LOG:-$here/_build/crossversion-peer-$server.log}
mkdir -p "$(dirname "$log")"

# The peer: the other checkout's own run.tcl, its helpers and its library,
# with this checkout's peer suite as one of its integration suites (the
# engine leaves an empty file where it mounted it, taken away at the end).
mounted=$old/tests/integration/test_zz_crossversion_peer.tcl
[ -e "$mounted" ] && { echo "crossversion.sh: $mounted is in the way" >&2; exit 2; }
( cd "$old" && LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }-v $here/tests/servers/crossversion/peer.tcl:/src/tests/integration/test_zz_crossversion_peer.tcl:ro" \
    tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration integration/test_zz_crossversion_peer.tcl ) >"$log" 2>&1 &
peer=$!

# This side waits for the peer's presence in its setup (60 s at most).
cd "$here"
tests/servers/in_image.sh env CX_PEER="$old" tclsh9.0 tests/run.tcl -v -integration integration/test_calls_crossversion.tcl
rc=$?
wait "$peer" || true
[ -s "$mounted" ] || rm -f "$mounted"
exit $rc
