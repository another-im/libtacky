#!/usr/bin/env python3
"""another-rtc's numbers: lines of code per component, the tests the tree
defines, and the coverage of a finished `make coverage` run, as the tables
README.md carries. Standard library only.

    python3 tools/stats.py loc [ROOT]
        the component table (code, tests, coverage), Markdown, on stdout;
        with --cov COV_DIR the coverage column comes from that run
    python3 tools/stats.py tests [ROOT]
        the tests defined, per suite family, Markdown, on stdout
    python3 tools/stats.py --readme [--cov COV_DIR] [--check] [ROOT]
        rewrite README.md's generated sections, each between its markers:
          <!-- stats:architecture --> ... <!-- /stats:architecture -->
          <!-- stats:tests -->        ... <!-- /stats:tests -->
          <!-- stats:summary -->      ... <!-- /stats:summary -->
        Without --cov the coverage cells, the run's date and commit are read
        back from the README's own architecture table: they are the record
        of the last full run, which `make docs` does not repeat. --check
        writes nothing and fails when the file would change.

ROOT is the another-rtc checkout (default: this file's parent directory).

What is counted: the files git tracks, so a count is the same on every clone
of one commit. Skipped: third_party/ (the libdatachannel submodule), the
vendored sources (rtc-ma's speexdsp/ and miniaudio.h), and prose and data
(Markdown, licences, patches, .gitignore). A line is blank, comment or code.
A file under a tests/ directory is test code. ext/rtc/tcl/rtc_generated.{c,h},
which ext/rtc/tools/gen.tcl writes, are counted apart as generated and not as
code. The counting is this file's own, not cloc's: the build images carry no
cloc, and a count must not depend on which machine made it.

Coverage: C lines, from COV_DIR/c/<tree>.gcov.txt (gcov's per-file
summaries, rewritten by tools/gcov-union.py so a source built into two
objects counts once), aggregated per component over its own sources, as
tools/coverage-report.py lists them. The Tcl in this repository is tests
and a generator, so there is no Tcl coverage.
"""
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))

# ---------------------------------------------------------------------------
# What is a file

VENDORED = ('third_party/', 'rtc-ma/src/speexdsp/', 'rtc-ma/src/miniaudio.h')
GENERATED = ('ext/rtc/tcl/rtc_generated.c', 'ext/rtc/tcl/rtc_generated.h')
SKIP_EXT = ('.md', '.patch', '.gitignore', '.gitmodules', '.lock')
SKIP_NAME = ('LICENSE', 'COPYING')


def syntax(path):
    """The comment syntax of a file by its name: 'c', 'tcl', 'hash' or None."""
    base = os.path.basename(path)
    if base in SKIP_NAME or path.endswith(SKIP_EXT):
        return None
    if base == 'CMakeLists.txt' or path.endswith(('.cmake', '.cmake.in')):
        return 'hash'
    ext = os.path.splitext(path)[1]
    if path.endswith('.tcl.in'):
        return 'tcl'
    if path.endswith('.pc.in'):
        return 'hash'
    return {'.c': 'c', '.h': 'c', '.cc': 'c', '.cpp': 'c', '.hpp': 'c',
            '.tcl': 'tcl', '.py': 'hash', '.sh': 'hash', '.mk': 'hash',
            '.Dockerfile': 'hash', '': 'hash' if base in ('Makefile',) else None}.get(ext)


def language(path):
    s = syntax(path)
    base = os.path.basename(path)
    if s == 'c':
        return 'C'
    if s == 'tcl':
        return 'Tcl'
    if path.endswith('.py'):
        return 'Python'
    if base == 'CMakeLists.txt' or '.cmake' in path:
        return 'CMake'
    if path.endswith('.Dockerfile'):
        return 'Docker'
    if path.endswith('.sh'):
        return 'sh'
    if s == 'hash':
        return 'make'
    return None


def classify(lines, kind):
    """(blank, comment, code) over the lines of one file."""
    blank = comment = code = 0
    in_block = False
    for raw in lines:
        line = raw.strip()
        if not line:
            blank += 1
            continue
        if kind == 'c':
            if in_block:
                comment += 1
                if '*/' in line:
                    in_block = False
                continue
            if line.startswith('//'):
                comment += 1
                continue
            if line.startswith('/*'):
                comment += 1
                if '*/' not in line[2:]:
                    in_block = True
                continue
            code += 1
        else:  # tcl, hash: a line is a comment when it starts with #
            if line.startswith('#'):
                comment += 1
            else:
                code += 1
    return blank, comment, code


def tracked_files(root):
    out = subprocess.run(['git', '-C', root, 'ls-files', '-z'], check=True,
                         capture_output=True).stdout.decode('utf-8', 'replace')
    return [f for f in out.split('\0') if f]


def is_test(path):
    return '/tests/' in path or path.startswith('tests/')


def file_counts(root):
    """[(path, kind, language, test?, generated?, code lines)] for every counted file."""
    rows = []
    for path in tracked_files(root):
        if path.startswith(VENDORED):
            continue
        kind = syntax(path)
        if kind is None:
            continue
        try:
            with open(os.path.join(root, path), encoding='utf-8', errors='replace') as f:
                lines = f.read().split('\n')
        except OSError:
            continue
        _, _, code = classify(lines, kind)
        rows.append((path, kind, language(path), is_test(path), path in GENERATED, code))
    return rows


# ---------------------------------------------------------------------------
# The components

# (name, what it is, source prefixes, test rule): a file's component is the
# first whose prefixes match its path; a test file's is the first whose test
# rule (a regex) matches, else the component its prefixes say.
COMPONENTS = [
    ('`include/`, `src/`', 'libanother_rtc: the C API over libdatachannel, rtc-ma and rtc-mv',
     ('include/', 'src/'), r'^tests/'),
    ('`rtc-ma/`', 'the audio engine: miniaudio devices, Opus, the jitter buffer, RTP',
     ('rtc-ma/',), r'^rtc-ma/tests/'),
    ('`rtc-mv/`', 'the video engine: V4L2 and test cameras, VP8 over libvpx, RTP, frame streams',
     ('rtc-mv/',), r'^rtc-mv/tests/'),
    ('`ext/rtc/`', 'the Tcl 9 binding of libdatachannel, `another_rtc::rtc`, and its generator',
     ('ext/rtc/',), r'^ext/rtc/tests/'),
    ('`ext/rtcma/`', "rtc-ma's Tcl 9 binding, `another_rtc::audio`",
     ('ext/rtcma/',), r'^ext/rtcma/tests/'),
    ('`ext/rtcmv/`', "rtc-mv's Tcl 9 binding, `another_rtc::video`, and the Tk viewer `another_rtc::view`",
     ('ext/rtcmv/',), r'^ext/rtcmv/tests/'),
]
OTHER = ('everything else', 'the Makefile, the CMake projects, docker/, tools/')

OURS = re.compile(r'^(src|rtc-m[av]/src|ext/(rtc/tcl|rtcma|rtcmv))/[^/]+\.c$')
BLOCK = re.compile(r"File '([^']+)'\nLines executed:([0-9.]+)% of (\d+)")


def component_of(path, test):
    if test:
        for name, _, _, rule in COMPONENTS:
            if re.search(rule, path):
                return name
    for name, _, prefixes, _ in COMPONENTS:
        if path.startswith(prefixes):
            return name
    return OTHER[0]


def count_components(root):
    """{component: {'code', 'tests', 'generated', 'langs'}}."""
    out = {}
    for path, kind, lang, test, generated, code in file_counts(root):
        c = out.setdefault(component_of(path, test),
                           {'code': 0, 'tests': 0, 'generated': 0, 'langs': {}})
        if generated:
            c['generated'] += code
        elif test:
            c['tests'] += code
        else:
            c['code'] += code
            if lang:
                c['langs'][lang] = c['langs'].get(lang, 0) + code
    for c in out.values():
        c['lang_lines'] = dict(c['langs'])
        c['langs'] = [l for l, _ in sorted(c['langs'].items(), key=lambda kv: -kv[1])]
    return out


# ---------------------------------------------------------------------------
# Coverage

def read_gcov(cov, root):
    """{source path relative to root: (lines, covered)} over COV_DIR/c/*.gcov.txt."""
    rows = {}
    cdir = os.path.join(cov, 'c')
    if not os.path.isdir(cdir):
        return rows
    for name in sorted(os.listdir(cdir)):
        if not name.endswith('.gcov.txt'):
            continue
        with open(os.path.join(cdir, name), errors='replace') as f:
            text = f.read()
        for m in BLOCK.finditer(text):
            src, pct, n = m.group(1), float(m.group(2)), int(m.group(3))
            full = os.path.normpath(src if os.path.isabs(src) else os.path.join(root, src))
            rel = os.path.relpath(full, root).replace(os.sep, '/')
            # The container builds at /src: a path under it is ours too.
            if rel.startswith('..') and src.startswith('/src/'):
                rel = src[len('/src/'):]
            if not OURS.match(rel):
                continue
            covered = int(round(n * pct / 100.0))
            if rel not in rows or covered > rows[rel][1]:
                rows[rel] = (n, covered)
    return rows


def coverage_cells(cov, root):
    """{component: 'C 93.2 % lines'} and the total cell, from the run's gcov output."""
    per = {}
    total = [0, 0]
    for rel, (n, c) in read_gcov(cov, root).items():
        name = component_of(rel, False)
        t = per.setdefault(name, [0, 0])
        t[0] += n
        t[1] += c
        total[0] += n
        total[1] += c
    cells = {k: 'C %.1f %% lines' % pct(v[1], v[0]) for k, v in per.items() if v[0]}
    return cells, ('C %.1f %% lines' % pct(total[1], total[0]) if total[0] else '--')


def pct(covered, total):
    return 100.0 * covered / total if total else 0.0


def run_stamp(cov, root):
    """'on <date> at commit <sha>' for the coverage run: the gcov files' date, the tree's commit."""
    cdir = os.path.join(cov, 'c')
    when = max((os.path.getmtime(os.path.join(cdir, f)) for f in os.listdir(cdir)
                if f.endswith('.gcov.txt')), default=time.time())
    sha = subprocess.run(['git', '-C', root, 'rev-parse', '--short', 'HEAD'],
                         capture_output=True).stdout.decode().strip() or 'unknown'
    return 'on %s at commit `%s`' % (time.strftime('%Y-%m-%d', time.localtime(when)), sha)


# ---------------------------------------------------------------------------
# The tables

def architecture(root, cells, total_cell, run):
    counts = count_components(root)
    lines = ['| component | language | what it is | code | tests | coverage |',
             '|---|---|---|---:|---:|---|']
    code = tests = 0
    by_lang = {}
    for name, what, _, _ in COMPONENTS + [(OTHER[0], OTHER[1], (), '')]:
        c = counts.get(name)
        if not c:
            continue
        if name != OTHER[0]:
            # The total is the components': the build files and tools of the
            # last row are not counted in it.
            code += c['code']
            tests += c['tests']
            for lang, n in c['lang_lines'].items():
                by_lang[lang] = by_lang.get(lang, 0) + n
        gen = ' (+ %s generated)' % fmt(c['generated']) if c['generated'] else ''
        lines.append('| %s | %s | %s | %s%s | %s | %s |' % (
            name, ', '.join(c['langs']), what, fmt(c['code']), gen, fmt(c['tests']),
            cells.get(name, '--')))
    split = ' \u00b7 '.join('%s %s' % (l, fmt(by_lang[l])) for l in ('C', 'Tcl') if by_lang.get(l))
    lines.append('| **total** (without *everything else*) | %s | | **%s** | **%s** | %s |'
                 % (split, fmt(code), fmt(tests), total_cell))
    lines.append('')
    lines.append('*code*: lines of code, without blank lines, comments, the vendored sources '
                 '(libdatachannel, speexdsp, miniaudio) and the generated binding; the total '
                 'counts the components alone, by language in its second column, and leaves '
                 'the *everything else* row out. *tests*: the lines of test code that exercise '
                 "the component. *coverage*: the lines of the component's C that `make coverage` "
                 'ran, %s.' % run)
    return '\n'.join(lines), code, tests


def fmt(n):
    return '{:,}'.format(n)


TCLTEST = re.compile(r'^\s*test\s+\S+', re.M)


def count_tests(root):
    """[(family, files, cases)]: C test programs (one case each, a ctest entry), tcltest cases."""
    fams = [('C: libanother_rtc (tests/, ctest programs)', r'^tests/.*\.c$', 'c'),
            ('C: rtc-ma (ctest programs)', r'^rtc-ma/tests/.*\.c$', 'c'),
            ('C: rtc-mv (ctest programs)', r'^rtc-mv/tests/.*\.c$', 'c'),
            ('Tcl: the bindings (ext/*/tests, tcltest and scripts)', r'^ext/[^/]+/tests/.*\.tcl$', 'tcl')]
    rows = []
    for fam, rule, kind in fams:
        files = cases = 0
        for path in tracked_files(root):
            if not re.search(rule, path):
                continue
            files += 1
            if kind == 'c':
                cases += 1
            else:
                with open(os.path.join(root, path), encoding='utf-8', errors='replace') as f:
                    n = len(TCLTEST.findall(f.read()))
                cases += n if n else 1
        rows.append((fam, files, cases))
    return rows


def tests_markdown(root):
    rows = count_tests(root)
    lines = ['| suite family | files | cases |', '|---|---:|---:|']
    for fam, files, cases in rows:
        lines.append('| %s | %d | %d |' % (fam, files, cases))
    lines.append('| **total** | **%d** | **%d** |' % (sum(r[1] for r in rows), sum(r[2] for r in rows)))
    return '\n'.join(lines), sum(r[2] for r in rows)


def summary(code, tests, cases, total_cell, run):
    return ('%s lines of code and %s lines of tests (the table under Architecture); '
            '%d test cases defined (below). Coverage: %s (the `make coverage` run %s).'
            % (fmt(code), fmt(tests), cases, total_cell, run))


# ---------------------------------------------------------------------------
# README

def section(text, name):
    """The body between a section's markers (empty when nothing is there yet), or None."""
    m = re.search(r'<!-- stats:%s -->\n(.*?)<!-- /stats:%s -->' % (name, name), text, re.S)
    return m.group(1).rstrip('\n') if m else None


def splice(text, name, body):
    pat = re.compile(r'(<!-- stats:%s -->\n).*?(<!-- /stats:%s -->)' % (name, name), re.S)
    if not pat.search(text):
        raise SystemExit('stats: README.md has no <!-- stats:%s --> section' % name)
    return pat.sub(lambda m: m.group(1) + body + '\n' + m.group(2), text, count=1)


def old_coverage(arch):
    """The coverage cells, the total cell and the run stamp of the README's current table."""
    cells = {}
    total = '--'
    run = 'never'
    if not arch:
        return cells, total, run
    for line in arch.splitlines():
        if line.startswith('| ') and '|' in line[2:]:
            parts = [p.strip() for p in line.strip('|').split('|')]
            if len(parts) == 6 and parts[0] not in ('component',) and not parts[0].startswith('-'):
                cells[parts[0]] = parts[5]
        if line.startswith('| **total**'):
            total = line.split('|')[-2].strip()
    m = re.search(r'ran, (on .*?`[0-9a-f]+`)\.', arch)
    if m:
        run = m.group(1)
    return cells, total, run


def readme(root, cov, check):
    path = os.path.join(root, 'README.md')
    with open(path, encoding='utf-8') as f:
        text = f.read()
    if cov:
        cells, total_cell = coverage_cells(cov, root)
        run = run_stamp(cov, root)
    else:
        cells, total_cell, run = old_coverage(section(text, 'architecture'))
    arch, code, tests = architecture(root, cells, total_cell, run)
    tests_md, cases = tests_markdown(root)
    new = splice(text, 'architecture', arch)
    new = splice(new, 'tests', tests_md)
    new = splice(new, 'summary', summary(code, tests, cases, total_cell, run))
    if new == text:
        print('stats: README.md is current')
        return 0
    if check:
        print('stats: README.md would change (run make docs)', file=sys.stderr)
        return 1
    with open(path, 'w', encoding='utf-8') as f:
        f.write(new)
    print('stats: README.md updated')
    return 0


def main(argv):
    args = list(argv[1:])
    cov = None
    check = False
    mode = None
    root = None
    while args:
        a = args.pop(0)
        if a == '--cov':
            cov = os.path.abspath(args.pop(0))
        elif a == '--check':
            check = True
        elif a == '--readme':
            mode = 'readme'
        elif a in ('loc', 'tests'):
            mode = a
        else:
            root = os.path.abspath(a)
    root = root or os.path.dirname(HERE)
    if mode == 'readme':
        return readme(root, cov, check)
    if mode == 'tests':
        print(tests_markdown(root)[0])
        return 0
    if mode == 'loc':
        if cov:
            cells, total = coverage_cells(cov, root)
            run = run_stamp(cov, root)
        else:
            cells, total, run = {}, '--', 'never'
        print(architecture(root, cells, total, run)[0])
        return 0
    print(__doc__)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
