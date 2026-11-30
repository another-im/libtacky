#!/usr/bin/env python3
"""dino-act.py -- act on Dino's window inside its container (run.sh runs it
with podman exec). Words are found by OCR (tesseract) on a screenshot of the
whole screen, clicks go through xdotool.

  dino-act.py shot NAME              screenshot to $OUT/NAME.png
  dino-act.py click REGEX [TIMEOUT [DX DY]]
                                     click the last word matching REGEX
                                     (DX DY from its centre)
  dino-act.py accept-call [TIMEOUT]  answer Dino's incoming-call widget
  dino-act.py notify REGEX [TIMEOUT] pick the action matching REGEX of the
                                     newest notification (dunst's menu)
  dino-act.py words                  print what OCR reads
  dino-act.py click-at X Y           click there (Dino's window raised)
  dino-act.py tone HZ SECONDS        what Dino played in the last SECONDS:
                                     "tone R RMS" when HZ carries most of
                                     the sound (R its share), else
                                     "silence"/"other R RMS"
"""
import os, re, subprocess, sys, time

OUT = os.environ.get("OUT", "/tmp")
# dino-up.sh's display, session bus and runtime dir.
if os.path.exists("/tmp/dino-env"):
    for line in open("/tmp/dino-env"):
        k, _, v = line.rstrip("\n").partition("=")
        if k:
            os.environ[k] = v


def sh(cmd, check=True):
    return subprocess.run(cmd, shell=True, check=check, capture_output=True, text=True).stdout


def shot(name):
    path = os.path.join(OUT, name + ".png")
    sh(f"import -window root {path}")
    return path


def words():
    path = shot("ocr")
    sh(f"convert {path} -resize 200% {OUT}/ocr2.png")
    tsv = sh(f"tesseract {OUT}/ocr2.png - --psm 11 tsv 2>/dev/null")
    out = []
    for line in tsv.splitlines()[1:]:
        f = line.split("\t")
        if len(f) < 12 or not f[11].strip():
            continue
        x, y, w, h = (int(v) // 2 for v in f[6:10])
        out.append((f[11].strip(), x + w // 2, y + h // 2))
    return out


def find(rx, timeout):
    deadline = time.monotonic() + timeout
    while True:
        hit = [w for w in words() if re.search(rx, w[0])]
        if hit:
            return hit[-1]
        if time.monotonic() > deadline:
            return None
        time.sleep(1)


def click_at(x, y):
    sh(f"xdotool mousemove {x} {y} click 1")


def raise_dino():
    """Dino's main window at 1280x800 in the corner (the click positions
    assume it); its dialogs and popovers are left as they are."""
    ids = sh("xdotool search --onlyvisible --class dino", check=False).split()
    for wid in ids:
        geo = sh(f"xdotool getwindowgeometry --shell {wid}", check=False)
        w = int(re.search(r"WIDTH=(\d+)", geo).group(1)) if "WIDTH=" in geo else 0
        if w >= 900:
            sh(f"xdotool windowsize {wid} 1280 800 windowmove {wid} 0 0", check=False)


def main():
    cmd = sys.argv[1]
    if cmd == "shot":
        print(shot(sys.argv[2]))
    elif cmd == "click-at":
        raise_dino()
        click_at(int(sys.argv[2]), int(sys.argv[3]))
        print("clicked", sys.argv[2], sys.argv[3])
    elif cmd == "words":
        raise_dino()
        for w in words():
            print(*w)
    elif cmd == "click":
        raise_dino()
        hit = find(sys.argv[2], float(sys.argv[3]) if len(sys.argv) > 3 else 30)
        if not hit:
            shot("no-" + re.sub(r"\W", "", sys.argv[2]))
            sys.exit(f"no {sys.argv[2]} on screen")
        dx, dy = (int(sys.argv[4]), int(sys.argv[5])) if len(sys.argv) > 5 else (0, 0)
        click_at(hit[1] + dx, hit[2] + dy)
        print("clicked", *hit)
    elif cmd == "accept-call":
        timeout = float(sys.argv[2]) if len(sys.argv) > 2 else 60
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            raise_dino()
            ws = words()
            hit = [w for w in ws if re.search(r"^(Accept|Answer|Join)$", w[0])]
            # OCR misses white on blue now and then: Accept is 88 px right of Reject.
            rej = [w for w in ws if re.search(r"^Reject$", w[0])]
            if not hit and rej:
                hit = [(rej[-1][0] + "+88", rej[-1][1] + 88, rej[-1][2])]
            # Nor does it read either button on the widget's light-blue band
            # of an incoming group call ("Ring ring...!" above them): Accept
            # is 192 px right of and 52 px under its "Ring".
            ring = [w for w in ws if w[0] == "Ring" and w[1] > 305]
            if not hit and ring:
                # Taken once the ring line is gone; else the next guess.
                for dy in (52, 44, 60, 36, 68):
                    click_at(ring[-1][1] + 192, ring[-1][2] + dy)
                    time.sleep(3)
                    if not [w for w in words() if w[0] == "Ring" and w[1] > 305]:
                        print("clicked Ring+192+%d" % dy, ring[-1][1] + 192, ring[-1][2] + dy)
                        shot("accepted")
                        return
                continue
            # The widget stands in the caller's conversation alone: another
            # one open (a room of an earlier case), its row in the list
            # says "Incoming call" and is opened first.
            if not hit:
                row = [w for w in ws if w[0] == "Incoming" and w[1] < 305]
                if row:
                    click_at(row[-1][1], row[-1][2])
                    time.sleep(1)
                    continue
            if hit:
                click_at(hit[-1][1], hit[-1][2])
                print("clicked", *hit[-1])
                shot("accepted")
                return
            time.sleep(2)
        shot("no-accept")
        sys.exit("no incoming-call widget")
    elif cmd == "notify":
        rx = sys.argv[2]
        with open("/tmp/dino-pick", "w") as f:
            f.write(rx)
        timeout = float(sys.argv[3]) if len(sys.argv) > 3 else 30
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if sh("dunstctl count displayed", check=False).strip() not in ("", "0"):
                sh("dunstctl context", check=False)
                print("picked", rx)
                return
            sh("dunstctl history-pop", check=False)
            time.sleep(1)
        sys.exit("no notification")
    elif cmd == "tone":
        hz, secs = float(sys.argv[2]), float(sys.argv[3])
        import array, math
        path = os.path.join(OUT, "speaker.raw")
        n = int(secs * 48000)
        with open(path, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - 2 * n) & ~1)
            a = array.array("h", f.read())
        if not a:
            print("silence 0 0")
            return
        rms = math.sqrt(sum(x * x for x in a) / len(a)) / 32768
        # Goertzel at hz over 100 ms blocks: the tone's power against all.
        block, tot, hit = 4800, 0.0, 0.0
        k = 2 * math.cos(2 * math.pi * hz / 48000)
        for i in range(0, len(a) - block, block):
            s1 = s2 = 0.0
            e = 0.0
            for x in a[i:i + block]:
                s0 = x + k * s1 - s2
                s2, s1 = s1, s0
                e += x * x
            p = s1 * s1 + s2 * s2 - k * s1 * s2
            hit += 2 * p / block
            tot += e
        r = hit / tot if tot else 0
        word = "silence" if rms < 0.001 else ("tone" if r > 0.5 else "other")
        print(word, round(r, 2), round(rms, 4))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
