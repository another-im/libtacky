#!/usr/bin/env python3
"""The per-file line coverage table of another-rtc's own C, from gcov's output.

    python3 tools/coverage-report.py [--root DIR] [--all] GCOV_TXT...

Each GCOV_TXT is what `make coverage-report` writes, COV_DIR/c/media-<tree>
.gcov.txt (gcov -p over one tree's objects, its summaries rewritten by
tools/gcov-union.py so a source built into two objects counts once). gcov
prints, for every source it read, a block

    File '/path/to/source.c'
    Lines executed:93.51% of 1191

and this prints one row per library source of ours -- src/*.c (libanother_rtc),
rtc-ma/src/*.c, rtc-mv/src/*.c and the Tcl bindings' ext/rtcma/*.c,
ext/rtcmv/*.c and ext/rtc/tcl/*.c,
under the repository root (--root, default the directory above this script) -- with
its lines, the lines run and the percentage, a total per tree and one over
all of them. Third-party sources (the libdatachannel submodule, the
unpacked Opus and libvpx, rtc-ma's vendored speexdsp, system headers) and
the test programs are left out; --all lists every file of the four trees
gcov read, those and headers included. A source listed twice (gcov run
more than once over a tree) keeps its best-covered listing. Exits 1 when
no source of ours is found, so an empty or broken gcov run is not a
report of 0 files.
"""
import argparse
import os
import re
import sys

TREES = ('src', 'rtc-ma', 'rtc-mv', 'ext')
OURS = re.compile(r'^(src|rtc-m[av]/src|ext/(rtc/tcl|rtcma|rtcmv))/[^/]+\.c$')
BLOCK = re.compile(r"File '([^']+)'\nLines executed:([0-9.]+)% of (\d+)")


def read(path, root, want_all):
    """{relative source path: (lines, covered)} for one gcov output."""
    out = {}
    with open(path, errors='replace') as f:
        text = f.read()
    for m in BLOCK.finditer(text):
        src, pct, n = m.group(1), float(m.group(2)), int(m.group(3))
        full = os.path.normpath(src if os.path.isabs(src) else os.path.join(root, src))
        rel = os.path.relpath(full, root)
        if rel.startswith('..') or rel.split(os.sep)[0] not in TREES:
            continue
        if not (want_all or OURS.match(rel.replace(os.sep, '/'))):
            continue
        covered = int(round(n * pct / 100.0))
        if rel not in out or covered > out[rel][1]:
            out[rel] = (n, covered)
    return out


def pct(covered, lines):
    return 100.0 * covered / lines if lines else 0.0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--root', default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    ap.add_argument('--all', action='store_true', help='tests, vendored sources and headers too')
    ap.add_argument('gcov_txt', nargs='+')
    args = ap.parse_args()
    root = os.path.abspath(args.root)

    rows = {}
    for path in args.gcov_txt:
        if not os.path.exists(path):
            print('coverage-report: %s: no such file' % path, file=sys.stderr)
            return 1
        for rel, (n, c) in read(path, root, args.all).items():
            if rel not in rows or c > rows[rel][1]:
                rows[rel] = (n, c)
    if not rows:
        print('coverage-report: no source under %s in %s'
              % ('/'.join(TREES), ' '.join(args.gcov_txt)), file=sys.stderr)
        return 1

    width = max(len(r) for r in rows) + 2
    line = '%-*s %7s %7s %8s'
    print(line % (width, 'file', 'lines', 'run', 'cover'))
    print('-' * (width + 25))
    all_n = all_c = 0
    for tree in TREES:
        files = sorted(r for r in rows if r.split(os.sep)[0] == tree)
        if not files:
            continue
        tn = tc = 0
        for rel in files:
            n, c = rows[rel]
            tn += n
            tc += c
            print(line % (width, rel, n, c, '%.1f %%' % pct(c, n)))
        print(line % (width, '  %s total' % tree, tn, tc, '%.1f %%' % pct(tc, tn)))
        print()
        all_n += tn
        all_c += tc
    print(line % (width, 'total', all_n, all_c, '%.1f %%' % pct(all_c, all_n)))
    return 0


if __name__ == '__main__':
    sys.exit(main())
