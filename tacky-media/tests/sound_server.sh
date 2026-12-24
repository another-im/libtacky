#!/usr/bin/env bash
# sound_server.sh -- calls over a real sound server that restarts under them
# (test_sound_server.c), in the test's own container and nowhere else:
#
#   docker/run.sh make test-media-webrtc       builds the test
#   docker/run.sh sound make test-sound-server
#   docker/run.sh sound tacky-media/tests/sound_server.sh run <program> [case ...]
#
# The server is the test's own: its runtime directory, socket and home are
# made here, its devices are null sinks, and whatever sound server the
# environment names is forgotten first. Two pairs of devices: the speakers
# are null sinks (spk, the default, and spk2), the microphones sources over
# the monitors of two more (mic, the default, and mic2), which a recording
# of made-up speech is played into for as long as the server lives. What is
# written goes with the container.
#
#   run PROGRAM [CASE ...]   on each of SERVERS (default: pulseaudio
#                            pipewire); WRAP goes before the program
#
# and, for the program, over $SOUND_DIR:
#   start [one | swapped | bare]   the server, up and with its devices; one:
#                  not the second pair; swapped: that one first in every
#                  list; bare: none
#   stop           killed, as a crash does
#   freeze         stopped (SIGSTOP): there, and answering nothing
#   where          the speaker and the microphone the call uses
#   mic-level      the microphone's level, in per cent
set -euo pipefail

start() {
    mkdir -p "$XDG_RUNTIME_DIR"
    chmod 700 "$XDG_RUNTIME_DIR"
    if [ "$SOUND_SERVER" = pulseaudio ]; then
        printf '%s\n' 'load-module module-native-protocol-unix' > "$SOUND_DIR/server.pa"
        pulseaudio -n -F "$SOUND_DIR/server.pa" --daemonize=no --exit-idle-time=-1 --use-pid-file=no \
            --disallow-exit=yes --realtime=no --high-priority=no >> "$SOUND_DIR/server.log" 2>&1 &
        echo $! > "$SOUND_DIR/pids"
    else
        : > "$SOUND_DIR/pids"
        local p
        for p in pipewire wireplumber pipewire-pulse; do
            $p >> "$SOUND_DIR/server.log" 2>&1 &
            echo $! >> "$SOUND_DIR/pids"
            # The other two end at once without the first.
            for _ in $(seq 200); do
                timeout 5 pw-cli info 0 >/dev/null 2>&1 && break
                sleep 0.05
            done
        done
    fi
    local n order=("" 2) up=
    case ${1-} in one) order=("") ;; swapped) order=(2 "") ;; esac
    for _ in $(seq 200); do
        if timeout 5 pactl info >/dev/null 2>&1; then up=1; break; fi
        sleep 0.05
    done
    [ -n "$up" ] || { echo "sound_server.sh: the server did not start:" >&2; tail "$SOUND_DIR/server.log" >&2; exit 1; }
    [ "${1-}" != bare ] || return 0
    for n in "${order[@]}"; do
        ask load-module module-null-sink "sink_name=spk$n" rate=48000 "sink_properties=device.description=Speaker$n"
        ask load-module module-null-sink "sink_name=mouth$n" rate=48000 "sink_properties=device.description=Mouth$n"
        ask load-module module-remap-source "source_name=mic$n" "master=mouth$n.monitor" \
            "source_properties=device.description=Microphone$n"
        (while cat "$SOUND_DIR/voice.raw"; do :; done 2>/dev/null |
            pacat --playback --device="mouth$n" --raw --format=s16le --rate=48000 --channels=1) >/dev/null 2>&1 &
    done
    ask set-default-sink spk
    ask set-default-source mic
}

# PipeWire's stand-in answers before WirePlumber has everything ready.
ask() {
    local i
    for i in $(seq 150); do
        pactl "$@" >/dev/null 2>&1 && return
        sleep 0.1
    done
    pactl "$@"
}

# The server's own processes, and none but those.
stop() { while read -r pid; do kill "${1:--9}" "$pid" 2>/dev/null || true; done < "$SOUND_DIR/pids"; }

name_of() { pactl list short "$1" | awk -v i="$2" '$1 == i { print $2 }'; }

where() {
    local n sink=- source=-
    while read -r n; do
        n=$(name_of sinks "$n")
        case $n in spk*) sink=$n ;; esac
    done < <(pactl list short sink-inputs | awk '{ print $2 }')
    while read -r n; do
        n=$(name_of sources "$n")
        case $n in mic*) source=$n ;; esac
    done < <(pactl list short source-outputs | awk '{ print $2 }')
    echo "$sink $source"
}

run() {
    local program=$1 server rc=0
    shift
    [ -e /run/.containerenv ] || [ -e /.dockerenv ] || {
        echo "sound_server.sh: in the test's container only (docker/run.sh sound ...)" >&2; exit 2; }
    unset PULSE_SERVER PULSE_RUNTIME_PATH PULSE_COOKIE PIPEWIRE_REMOTE DBUS_SESSION_BUS_ADDRESS DISPLAY
    for server in ${SERVERS:-pulseaudio pipewire}; do
        SOUND_DIR=$(mktemp -d)
        export SOUND_DIR SOUND_SERVER=$server HOME=$SOUND_DIR/home XDG_RUNTIME_DIR=$SOUND_DIR/run
        export XDG_CONFIG_HOME=$HOME/config XDG_STATE_HOME=$HOME/state SOUND_CTL="$0"
        mkdir -p "$HOME"
        echo "== $server"
        ${WRAP-} "$program" "$@" || rc=1
        [ ! -e "$SOUND_DIR/pids" ] || stop
    done
    return $rc
}

case ${1-} in
    run)    shift; run "$@" ;;
    start)  shift; start "$@" ;;
    stop)   stop ;;
    freeze) stop -STOP ;;
    where)  where ;;
    mic-level) pactl get-source-volume mic | sed -n 's/^Volume:[^%]* \([0-9]*\)%.*/\1/p' ;;
    *) echo "usage: sound_server.sh run <program> [case ...]" >&2; exit 2 ;;
esac
