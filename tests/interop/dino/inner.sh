#!/usr/bin/env bash
# inner.sh -- run.sh's part inside the ejabberd rig (with_ejabberd.sh's
# environment: EJABBERD_CONTAINER, SPOOF_SSL_CERT, XMPP_*).
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$root"
run=$DINO_RUN
name=muji-dino-$$
ctl() { podman exec "$EJABBERD_CONTAINER" ejabberdctl "$@"; }
# Everyone in everyone's roster, subscribed both ways: Dino rings for, and
# lets into its calls, contacts only.
for a in romeo juliet test; do
  for b in romeo juliet test; do
    [ $a = $b ] || ctl add_rosteritem $a example.local $b example.local $b "" both >/dev/null
  done
done
certs=$(dirname "$SPOOF_SSL_CERT")
# The image's copies of dino-up.sh and dino-act.py are overlaid with this
# checkout's, so a change to them needs no image rebuild.
here=$root/tests/interop/dino
podman run -d --name "$name" --network host --userns=keep-id:uid=0,gid=0 \
  -v "$run:$run" -v "$certs:$certs:ro" \
  -v "$here/dino-up.sh:/usr/local/bin/dino-up.sh:ro" -v "$here/dino-act.py:/usr/local/bin/dino-act.py:ro" \
  -e DINO_JID=test@example.local -e DINO_PASS=testpass -e OUT="$run/dino" \
  -e RIG_CA="$SPOOF_SSL_CERT" -e DISPLAY_NUM="${DINO_DISPLAY:-77}" "$DINO_IMAGE" >/dev/null
stop() {
  podman exec "$name" sh -c 'pkill parec; sleep 0.5' 2>/dev/null || true
  podman logs "$name" > "$run/dino/container.log" 2>&1 || true
  podman rm -f "$name" >/dev/null 2>&1 || true
  kill "${watch-}" 2>/dev/null || true
}
trap stop EXIT
act() { podman exec -e OUT="$run/dino" "$name" python3 /usr/local/bin/dino-act.py "$@"; }
# Dino online: its session in ejabberd's list.
for i in $(seq 90); do
  ctl connected_users 2>/dev/null | grep -q '^test@example.local/' && break
  sleep 1
done
ctl connected_users | grep '^test@' || { echo "Dino never signed in" >&2; act shot no-signin || true; exit 1; }
act shot signed-in >/dev/null || true
# The suite asks for Dino's hands through files: req-<n> holds a dino-act.py
# command line, ack-<n> its exit status and output.
(
  while :; do
    for r in "$run"/req-*; do
      [ -e "$r" ] || continue
      n=${r##*/req-}
      [ -e "$run/ack-$n" ] && continue
      set +e
      out=$(act $(cat "$r") 2>&1); rc=$?
      set -e
      printf '%s\n%s\n' "$rc" "$out" > "$run/ack-$n.tmp" && mv "$run/ack-$n.tmp" "$run/ack-$n"
    done
    sleep 0.5
  done
) &
watch=$!
rel=${run#$root/}
set +e
LIBTACKY_RUN_ARGS="${LIBTACKY_RUN_ARGS:+$LIBTACKY_RUN_ARGS }-e DINO_INTEROP=1 -e DINO_RUN=/src/$rel" \
  tests/servers/in_image.sh tclsh9.0 tests/run.tcl -v -integration "$@" integration/test_interop_dino.tcl \
  2>&1 | tee "$run/suite.log"
rc=${PIPESTATUS[0]}
set -e
act shot end >/dev/null 2>&1 || true
exit $rc
