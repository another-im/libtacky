#!/usr/bin/env bash
# with_mux.sh -- run inside tests/servers/with_<server>.sh (env from the launcher):
# starts the released mux image as the rig's component, then runs the suites
# in libtacky's build image. Usage from the libtacky root:
#   XMPP_PORT=51222 XMPP_HTTP_PORT=51280 XMPP_COMPONENT_PORT=51347 XMPP_COMPONENT_DOMAIN=mux.example.local \
#   tests/servers/with_ejabberd.sh tests/servers/omemo-bot/with_bot.sh \
#     tests/servers/with_mux.sh integration/test_mux_create.tcl
# Leading run.tcl options (-v, -skips, -slowest N, -j N, -match P) are passed
# on before -integration; the rest are suite patterns.
#
#   MUX_IMAGE  the image (default dev.another.im/another-im/mux:0.4-rc4; the
#              suites follow the released service, so an older image fails
#              cases on what it lacks, e.g. 0.2.0-rc2 admits an anonymous
#              login to an OMEMO channel, test_mux_omemo's mux-omemo-6b)
#   MUX_SRC    a mux checkout: that tree's component/main.tcl runs from
#              source under this libtacky's build image (-libtacky /src),
#              as the mux repository's tests/e2e/inside.sh does: a branch of
#              the service before it has an image
#   MUX_VOICE  builtin (default): the component runs the image's
#              livekit-server itself (MUX in a box), and the suites get its
#              address and key pair (MUX_LIVEKIT_URL, _API, _KEY, _SECRET) and
#              the webrtc backend's test tone as every microphone
#              (TACKY_MEDIA_WEBRTC_TONE_AUDIO=440), so the voice suites check
#              sound; off: no voice. The SFU takes the rig's block (client
#              port - 222): +570 signalling and API (every address), +571 RTC
#              over TCP, UDP +572..+590, its TURN on UDP +591; it announces
#              the host's own address (libwebrtc sends no media to the
#              loopback)
#              With tests/servers/with_pod.sh outermost the service joins that
#              pod, where test_mux_voice_blocked.tcl cuts the media
#   MUX_LOG    where the component's log is copied at the end
set -euo pipefail
name="mw-mux-$$"
img="${MUX_IMAGE:-dev.another.im/another-im/mux:0.4-rc4}"
voice="${MUX_VOICE:-builtin}"
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
engine=$(command -v podman >/dev/null 2>&1 && echo podman || echo docker)
# In a rig's own pod (with_pod.sh, outermost) the service and its SFU join it,
# and what is asked of the SFU here is asked from inside.
net=(--network host); in_net=()
if [ -n "${RIG_POD-}" ]; then net=(--pod "$RIG_POD"); in_net=("$engine" exec "$RIG_PROBE"); fi
data=$(mktemp -d /tmp/mw-mux.XXXXXX); chmod 777 "$data"
opts=()
while [ "$#" -gt 0 ]; do
  case $1 in
    -skips|-v) opts+=("$1"); shift ;;
    -slowest|-j|-match) opts+=("$1" "$2"); shift 2 ;;
    *) break ;;
  esac
done
margs=(-domain "$XMPP_COMPONENT_DOMAIN" -host "${XMPP_CONNECT_HOST:-127.0.0.1}" -port "$XMPP_COMPONENT_PORT"
       -server "${XMPP_DOMAIN:-example.local}" -log info -policy-create local -turn off)
b=$((XMPP_PORT - 222))
addr=127.0.0.1
case $voice in
  builtin)
    addr=$(ip -4 route get 192.0.2.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')
    addr="${addr:-127.0.0.1}"
    margs+=(-voice builtin -livekit-url "ws://127.0.0.1:$((b + 570))" -livekit-api "http://127.0.0.1:$((b + 570))"
            -voice-bind "0.0.0.0:$((b + 570))" -voice-tcp $((b + 571)) -voice-udp $((b + 572))-$((b + 590))
            -voice-turn-udp $((b + 591)) -public-ip "$addr") ;;
  off) margs+=(-voice off) ;;
  *) echo "with_mux.sh: MUX_VOICE is builtin or off" >&2; exit 2 ;;
esac

# Its default lets an account make ten rooms in 30 days, destroyed ones
# included; the suites of one rig share an account and a service.
margs+=(-policy-max-rooms 500)

if [ -n "${MUX_SRC:-}" ]; then
  src=$(cd "$MUX_SRC" && pwd)
  log="$data/mux.log"
  box=""
  if [ "$voice" = builtin ]; then
    # The image's livekit-server, copied out once.
    box="$root/_build/mux-box"
    mkdir -p "$box"
    if [ ! -x "$box/livekit-server" ]; then
      cid=$("$engine" create "$img")
      "$engine" cp "$cid:/usr/local/bin/livekit-server" "$box/livekit-server"
      "$engine" rm "$cid" >/dev/null
    fi
  fi
  LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }${net[*]} --name $name -v $src:$src:ro -v $data:$data -e COMPONENT_SECRET=$XMPP_COMPONENT_SECRET${box:+ -v $box:$box:ro -e MUX_LIVEKIT_BIN=$box/livekit-server}" \
    "$root/docker/run.sh" tclsh9.0 "$src/component/main.tcl" -data "$data" "${margs[@]}" \
    -libtacky /src >"$log" 2>&1 &
  trap 'cp "$log" "${MUX_LOG:-/dev/null}" 2>/dev/null || true; "$engine" stop -t 5 "$name" >/dev/null 2>&1 || true' EXIT
  logs() { cat "$log" 2>/dev/null || true; }
  secrets() {
    LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }${net[*]} -v $src:$src:ro -v $data:$data" \
      "$root/docker/run.sh" tclsh9.0 "$src/component/main.tcl" export-secrets -data "$data" -out - -libtacky /src 2>/dev/null
  }
  what="source, $src"
else
  logdriver=(); [ "$engine" = podman ] && logdriver=(--log-driver k8s-file)
  "$engine" run -d --rm ${logdriver[@]+"${logdriver[@]}"} --name "$name" "${net[@]}" -e COMPONENT_SECRET="$XMPP_COMPONENT_SECRET" \
    -v "$data:/var/lib/mux:Z" "$img" -data /var/lib/mux "${margs[@]}" >/dev/null
  trap '"$engine" logs "$name" > "${MUX_LOG:-/dev/null}" 2>&1 || true; "$engine" stop -t 5 "$name" >/dev/null 2>&1 || true' EXIT
  logs() { "$engine" logs "$name" 2>&1 || true; }
  secrets() { "$engine" exec "$name" mux export-secrets -data /var/lib/mux -out - 2>/dev/null; }
  what="$img"
fi
up() { [[ "$(logs)" == *"connected as"* ]]; }
for _ in $(seq 1 90); do up && break; sleep 1; done
up || { echo "mux never connected"; logs; exit 1; }
echo ">>> mux ($what) connected as $XMPP_COMPONENT_DOMAIN"

suite_env="-e MUX_E2E=1"
# What an older image lacks is switched off by hand, VAR=0: a member's
# <permissions/> in its own presence (MUX_SELF_PERMS, test_mux_perms.tcl), a
# voice channel's chat (MUX_VOICE_CHAT, mux-voice-0 §12; images since
# 0.2.0-rc3), the headline of an ended membership (MUX_TELLS_END, 0.4.0-beta1,
# mux-0 §5.1) and <permissions affiliation='outcast'/> (MUX_SAYS_BANNED,
# 0.4.0-beta3), test_mux_leave.tcl's last cases.
for v in MUX_SELF_PERMS MUX_VOICE_CHAT MUX_TELLS_END MUX_SAYS_BANNED; do
  if [ "${!v:-1}" = 1 ]; then suite_env="$suite_env -e $v=1"; fi
done
# An image with unencrypted channels on (test_mux_mention.tcl): MUX_CLEAR=1.
if [ -n "${MUX_SRC:-}" ] || [ "${MUX_CLEAR:-}" = 1 ]; then suite_env="$suite_env -e MUX_CLEAR=1"; fi
if [ "$voice" = builtin ]; then
  lines=$(secrets || true)
  secret() { printf '%s\n' "$lines" | sed -n "s/.*\"name\":\"$1\",\"value\":\"\([^\"]*\)\".*/\1/p"; }
  key=$(secret livekit-key) sec=$(secret livekit-secret)
  [ -n "$key" ] && [ -n "$sec" ] || { echo "with_mux.sh: no LiveKit key pair from export-secrets"; logs | tail -40; exit 1; }
  api="http://127.0.0.1:$((b + 570))"
  # A port of an earlier run not yet released: the component tries again every 60 s.
  for _ in $(seq 1 450); do ${in_net[@]+"${in_net[@]}"} curl -fs "$api/" >/dev/null 2>&1 && break; sleep 0.2; done
  ${in_net[@]+"${in_net[@]}"} curl -fs "$api/" >/dev/null 2>&1 || { echo "with_mux.sh: the builtin livekit-server does not answer on $api"; logs | tail -40; exit 1; }
  echo ">>> the builtin livekit-server answers on $api (key $key, media on $addr)"
  suite_env="$suite_env -e MUX_LIVEKIT_URL=ws://127.0.0.1:$((b + 570)) -e MUX_LIVEKIT_API=$api -e MUX_LIVEKIT_KEY=$key -e MUX_LIVEKIT_SECRET=$sec -e TACKY_MEDIA_WEBRTC_TONE_AUDIO=440"
fi
export MUX_E2E=1
LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }$suite_env" \
  tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v ${opts[@]+"${opts[@]}"} -integration "$@"
