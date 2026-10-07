#!/usr/bin/env python3
"""Line coverage of a C source compiled into more than one object, once.

    python3 tools/gcov-union.py GCOV_TXT GCOV_DIR

The Makefile's coverage-report runs `gcov -p` over every object of a tree in
one call. Where one source is built into two objects -- rtc-ma's sources go
into the shipped rtcma (MA_NO_NULL) and the test-only rtcma_testnull,
rtcma_tcl.c into rtcma.so and rtcma_testnull.so -- gcov writes one .gcov file
for the source: each line first with its count merged over the objects, then
again under every function once per object ("instances", between
`------------------` rules). Its printed summary ("Lines executed:P% of N")
counts all three listings, so a source in two objects reads as 3 x its lines
and a line one object never ran stays a miss twice over.

This rebuilds the summary from the merged listing alone: a line counts once,
executable when gcov gives it a count, covered when any object ran it (the
first listing of each line number is the merged one). For a source in one
object it is gcov's own figure; the script rewrites GCOV_TXT's summary line
with it, and writes GCOV_TXT's missed lines beside it as
GCOV_TXT with .missed instead of .gcov.txt, `file: 12 14-20 31`, every
source's lines no object ran.
"""
import os
import re
import sys


def merged_lines(path):
    """{line: covered?} from the merged (first) listing of each line."""
    out = {}
    with open(path, errors='replace') as f:
        for raw in f:
            m = re.match(r'\s*([^:]+):\s*(\d+):', raw)
            if not m:
                continue
            count, n = m.group(1).strip(), int(m.group(2))
            if n == 0 or n in out or count == '-':
                continue
            out[n] = not count.startswith(('#####', '====='))
    return out


def ranges(nums):
    out = []
    for n in sorted(nums):
        if out and n == out[-1][1] + 1:
            out[-1][1] = n
        else:
            out.append([n, n])
    return ' '.join(str(a) if a == b else '%d-%d' % (a, b) for a, b in out)


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    txt, gdir = sys.argv[1], sys.argv[2]
    text = open(txt).read()
    missed = []

    def fix(m):
        src = m.group(1)
        path = os.path.join(gdir, src.replace('/', '#') + '.gcov')
        if not os.path.exists(path):
            return m.group(0)
        per = merged_lines(path)
        if not per:   # gcov could not read the source: no listing to count
            return m.group(0)
        gaps = [n for n, c in per.items() if not c]
        if gaps and src.endswith('.c'):
            missed.append('%s: %s' % (src, ranges(gaps)))
        n = len(per)
        pct = 100.0 * (n - len(gaps)) / n if n else 0.0
        return "File '%s'\nLines executed:%.2f%% of %d" % (src, pct, n)

    text = re.sub(r"File '([^']+)'\nLines executed:[0-9.]+% of \d+", fix, text)
    open(txt, 'w').write(text)
    base = txt[:-len('.gcov.txt')] if txt.endswith('.gcov.txt') else txt
    with open(base + '.missed', 'w') as f:
        f.write(''.join(line + '\n' for line in sorted(missed)))


if __name__ == '__main__':
    main()
