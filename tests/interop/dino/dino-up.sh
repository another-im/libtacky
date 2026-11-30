#!/usr/bin/env bash
# dino-up.sh -- inside the Dino container (tests/interop/dino/Containerfile):
# sign Dino in as $DINO_JID on the rig and keep it running until killed.
#   DINO_JID, DINO_PASS   the account (a rig account, e.g. test@example.local)
#   XMPP_PORT             must be 5222: Dino has no port setting and finds
#                         example.local at 127.0.0.1 through /etc/hosts
#   RIG_CA                the rig's CA certificate, trusted system-wide
#   OUT                   a directory for dino.log (--print-xmpp), the
#                         recorded speaker (speaker.raw), screenshots
#   TONE_HZ               the synthetic microphone's tone (default 660)
set -euo pipefail
: "${DINO_JID:?}" "${DINO_PASS:?}" "${OUT:?}"
export HOME=/tmp/dino-home XDG_RUNTIME_DIR=/tmp/dino-run DISPLAY=:${DISPLAY_NUM:-77}
mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$OUT"
exec 2>>"$OUT/up.log"
set -x
chmod 700 "$XDG_RUNTIME_DIR"
domain=${DINO_JID#*@}
grep -q " $domain" /etc/hosts || echo "127.0.0.1 $domain conference.$domain upload.$domain proxy.$domain" >> /etc/hosts
if [ -n "${RIG_CA-}" ]; then
  cp "$RIG_CA" /etc/ca-certificates/trust-source/anchors/rig.crt
  update-ca-trust
fi
Xvfb "$DISPLAY" -screen 0 1280x800x24 -nolisten tcp >"$OUT/xvfb.log" 2>&1 &
sleep 1
eval "$(dbus-launch --sh-syntax)"
export DBUS_SESSION_BUS_ADDRESS
# For dino-act.py, which podman exec starts without this environment.
printf 'DISPLAY=%s\nDBUS_SESSION_BUS_ADDRESS=%s\nXDG_RUNTIME_DIR=%s\nHOME=%s\n' \
  "$DISPLAY" "$DBUS_SESSION_BUS_ADDRESS" "$XDG_RUNTIME_DIR" "$HOME" > /tmp/dino-env
pipewire >"$OUT/pipewire.log" 2>&1 &
sleep 0.5
wireplumber >"$OUT/wireplumber.log" 2>&1 &
pipewire-pulse >"$OUT/pipewire-pulse.log" 2>&1 &
for i in $(seq 50); do pactl info >/dev/null 2>&1 && break; sleep 0.2; done
# PipeWire takes a moment to show a module's node: each step until it holds.
retry() { local i; for i in $(seq 50); do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; done; "$@"; }
# The speaker: a null sink, its monitor recorded as s16le 48 kHz mono.
pactl load-module module-null-sink sink_name=speaker >/dev/null
retry pactl set-default-sink speaker
# The microphone: a sine played into a second null sink, its monitor
# remapped into a source of its own (Dino lists no monitors).
pactl load-module module-null-sink sink_name=micsink >/dev/null
pactl load-module module-remap-source master=micsink.monitor source_name=mic channels=1 >/dev/null
retry pactl set-default-source mic
gst-launch-1.0 -q audiotestsrc freq="${TONE_HZ:-660}" volume=0.5 is-live=true ! audioconvert ! \
  audioresample ! pulsesink device=micsink >"$OUT/mic.log" 2>&1 &
parec -d speaker.monitor --format=s16le --rate=48000 --channels=1 --raw --latency-msec=100 >"$OUT/speaker.raw" &
dunst >"$OUT/dunst.log" 2>&1 &
dbus-monitor "interface='org.freedesktop.Notifications'" >"$OUT/notify.log" 2>&1 &

# The account, straight into Dino's database: a first start makes the schema.
db=$HOME/.local/share/dino/dino.db
if [ ! -f "$db" ]; then
  dino >/dev/null 2>&1 &
  first=$!
  for i in $(seq 120); do
    [ -f "$db" ] && sqlite3 "$db" 'select 1 from account limit 1' >/dev/null 2>&1 && break
    sleep 0.5
  done
  sleep 1
  kill "$first" 2>/dev/null || true
  wait "$first" 2>/dev/null || true
fi
python - "$db" "$DINO_JID" "$DINO_PASS" <<'PY'
import sqlite3, sys
db, jid, pw = sys.argv[1:]
c = sqlite3.connect(db)
c.execute("delete from account where bare_jid=?", (jid,))
c.execute("insert into account (bare_jid, resourcepart, password, alias, enabled) values (?,?,?,?,1)",
          (jid, "dino", pw, jid.split("@")[0]))
c.commit()
PY
exec dino --print-xmpp=all >"$OUT/dino.log" 2>&1
