#!/usr/bin/env python3
"""Union line coverage from several full `llvm-cov export` JSON files.

    python3 tools/cov-union.py OUT_SUMMARY_JSON OUT_MISSED_TXT EXPORT_JSON...

coverage.mk's coverage-all counts the Rust twice over: once from the crates' own
`cargo test` binaries, once from the instrumented FFI library the Tcl suites
drive. The two builds are not the same code -- a test binary is compiled
with cfg(test) and the storage crate's fast-kdf, the library in the
extensions' profile -- and one profile over both loses lines either side
covered: llvm-cov matches each binary's functions against the merged
records, and where the two builds disagree about a function one of them
reads it as never run. Exported apart, each is exact for its own binaries.

Each source line counts once: a line is a line when any export maps it and
covered when any export ran it, by llvm-cov's own per-line rule rebuilt from
each export's segments (LineCoverageStats and LineCoverageIterator in llvm's
lib/ProfileData/Coverage/CoverageMapping.cpp; the lcov export prints the
same lines). This is not quite the figure `llvm-cov export -summary-only`
prints for one export: its file summary is the sum of its functions'
summaries, which counts a line inside a nested function (a closure, an
inner fn) once for each, about one line in twenty over these crates. On the same profile the
summary said 87.8 % where this says 88.7 % (2026-09-29); the two cannot be
mixed, and a union can only be taken line by line.

Writes OUT_SUMMARY_JSON in the shape tools/stats.py coverage reads
(data[0].files[].filename and .summary.lines.{count,covered}) and
OUT_MISSED_TXT, every file's lines no export ran, as `file: 12 14-20 31`:
the list the next test is written from.

    python3 tools/cov-union.py --check EXPORT_JSON

prints, per file, the rebuilt count beside the export's own summary: equal
where no closure nests, higher in the summary where one does.
"""
import json
import sys


def line_stats(segments):
    """{line: count or None}: None for a line llvm does not map, else its
    execution count. Segments are [line, col, count, has_count,
    is_region_entry, is_gap_region], sorted, as llvm-cov exports them."""
    out = {}
    if not segments:
        return out
    i = 0
    line = segments[0][0]
    wrapped = None
    current = []
    while i < len(segments) or current:
        if current:
            wrapped = current[-1]
        current = []
        if i >= len(segments):
            break
        while i < len(segments) and segments[i][0] == line:
            current.append(segments[i])
            i += 1

        def starts(s):
            return (not s[5]) and s[3] and s[4]

        min_regions = 0
        for s in current:
            if min_regions >= 2:
                break
            if starts(s):
                min_regions += 1
        skipped = bool(current) and (not current[0][3]) and current[0][4]
        mapped = (not skipped) and ((wrapped is not None and wrapped[3]) or min_regions > 0)
        mapped = mapped or any(s[4] and s[3] for s in current)
        if mapped:
            count = wrapped[2] if wrapped is not None else 0
            if min_regions:
                for s in current:
                    if starts(s):
                        count = max(count, s[2])
            out[line] = count
        line += 1
    return out


def files_of(path):
    data = json.load(open(path))
    for export in data.get('data', []):
        for f in export.get('files', []):
            yield f


def ranges(nums):
    out = []
    for n in sorted(nums):
        if out and n == out[-1][1] + 1:
            out[-1][1] = n
        else:
            out.append([n, n])
    return ' '.join(str(a) if a == b else '%d-%d' % (a, b) for a, b in out)


def check(path):
    bad = 0
    for f in files_of(path):
        stats = line_stats(f['segments'])
        mine = (len(stats), sum(1 for c in stats.values() if c))
        theirs = (f['summary']['lines']['count'], f['summary']['lines']['covered'])
        flag = '' if mine == theirs else '   <-- differs'
        bad += bool(flag)
        print('%s rebuilt %d/%d export %d/%d%s' % (f['filename'], mine[0], mine[1], theirs[0], theirs[1], flag))
    sys.exit(0)


def main():
    if len(sys.argv) == 3 and sys.argv[1] == '--check':
        check(sys.argv[2])
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    summary_out, missed_out, inputs = sys.argv[1], sys.argv[2], sys.argv[3:]
    lines = {}  # file -> {line: covered?}
    for path in inputs:
        for f in files_of(path):
            per = lines.setdefault(f['filename'], {})
            for n, c in line_stats(f['segments']).items():
                per[n] = per.get(n, False) or bool(c)
    files = []
    with open(missed_out, 'w') as missed:
        for name in sorted(lines):
            per = lines[name]
            covered = sum(1 for c in per.values() if c)
            files.append({'filename': name,
                          'summary': {'lines': {'count': len(per), 'covered': covered}}})
            gaps = [n for n, c in per.items() if not c]
            if gaps:
                missed.write('%s: %s\n' % (name, ranges(gaps)))
    json.dump({'data': [{'files': files}], 'type': 'union of llvm-cov exports'},
              open(summary_out, 'w'))


if __name__ == '__main__':
    main()
