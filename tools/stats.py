#!/usr/bin/env python3
"""libtacky's numbers: lines of code by part, the test cases the tree
defines, and the coverage table of a finished coverage run. Standard
library only, like tools/api.

    python3 tools/stats.py coverage COV_DIR [ROOT]
        COV_DIR/REPORT.md from what the coverage targets leave there (and
        print it): coverage.mk's coverage-all-report and deps.mk's coverage run
        this.
    python3 tools/stats.py loc [ROOT]
        the lines-of-code table, Markdown, on stdout
    python3 tools/stats.py tests [ROOT]
        the test cases defined, per suite family, Markdown, on stdout
    python3 tools/stats.py --readme [--cov COV_DIR] [--check] [ROOT]
        rewrite README.md's generated sections, each between its markers:
          <!-- stats:loc -->       ... <!-- /stats:loc -->        always
          <!-- stats:tests -->     ... <!-- /stats:tests -->      always
          <!-- stats:architecture --> ... <!-- /stats:architecture -->  always
          <!-- stats:summary -->   ... <!-- /stats:summary -->    always
          <!-- stats:coverage -->  ... <!-- /stats:coverage -->   with --cov
        architecture is the component table (COMPONENTS): each one's code
        and test lines, and its coverage; summary one line of the totals.
        Without --cov the coverage section is left as it is, and the
        coverage column, its run and the summary's coverage are read back
        from the README's architecture table and written again: they are
        the record of the last full run, which `make docs` does not repeat.
        --check writes nothing and fails when the file would change.

ROOT is the libtacky checkout (default: this file's parent directory).

What is counted (`loc`): the files git tracks, so a count is the same on
every clone of one commit. Skipped: third_party/ and the other vendored
sources, lockfiles, and prose and data
(Markdown, text, JSON, YAML, images). A line is blank, comment or code;
a file under a tests/ directory is test code, and so is a Rust
`#[cfg(test)]` module inside a source file. Generated files (the C ABI
header cbindgen writes, the recorded host surfaces, tackywire's method table) are counted apart and
not as code. The counting is this file's own, not cloc's: the build
images carry no cloc, and a count must not depend on which machine made it.

The architecture table counts the same lines per component instead of
per part, so its total is `loc`'s: COMPONENTS names each component's
paths, and TEST_RULES says which component a suite of the shared tests/
tree exercises; whatever neither claims is the `everything else` row.
Its coverage cell aggregates the run's figures per component and language
(Rust and C by source file, Tcl by lib/ file), and says when the run was
made: COV_DIR/RUN, which coverage-all-report writes.

Coverage (`coverage`): Rust and C count lines, Tcl counts procedures (a
procedure is covered when any suite called it). The inputs:

  rust/summary.json   `llvm-cov export` over every test binary of the
                      workspace (coverage-rust), or tools/cov-union.py's
                      union of that and the suites' profile (coverage-all)
  c/<ext>.gcov.txt    gcov's per-file summaries for one extension or library
  tcl/<suite>.tsv     one line per lib/ procedure per suite: file, name,
                      called (tests/cov.tcl)
"""
import glob
import json
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))

# ---------------------------------------------------------------------------
# Lines of code

# (part, path prefixes), first match wins; a path matching none is `other`.
PARTS = [
    ('lib/taco (the modules)', ('lib/taco/',)),
    ('lib/ (the other packages)', ('lib/',)),
    ('examples/', ('examples/',)),
    ('tests/ (the suites and peers)', ('tests/',)),
    ('tacky-xmpp (Rust)', ('native/tacky-xmpp/',)),
    ('tacky-core (Rust)', ('native/tacky-core/',)),
    ('tacky-keyring (Rust)', ('native/tacky-keyring/',)),
    ('tacky-crypto (Rust)', ('native/tacky-crypto/',)),
    ('tacky-ratchet (Rust)', ('native/tacky-ratchet/',)),
    ('tacky-media (C, C++)', ('native/tacky-media/',)),
    # Before ext/: first match wins.
    ('tackycrypto', ('ext/tackycrypto/',)),
    ("ext/tackymedia (the native media backends' Tcl binding)", ('ext/tackymedia/',)),
    ('ext/ (the Tcl bindings)', ('ext/',)),
    ('embed/', ('embed/',)),
    ('tools/', ('tools/',)),
    ('build files', ('Makefile', 'deps.mk', 'tcl.mk', 'coverage.mk', 'release.mk',
                     'platforms/', 'docker/', 'Cargo.toml')),
]

SKIP = re.compile(
    r'(^|/)third_party/|(^|/)speexdsp/|(^|/)miniaudio\.h$|(^|/)Cargo\.lock$|^native/tacky-ratchet/tests/picomemo/'
    r'|(^|/)package-lock\.json$|(^|/)LICENSE[^/]*$|(^|/)COPYING[^/]*$')

GENERATED = {
    'native/tacky-core/include/tacky_ffi.h',
    'tests/taco/qt_surface.tcl',
    'tests/taco/ios_surface.tcl',
    'lib/tackywire/methods.tcl',
}

TESTS = re.compile(r'(^|/)tests?/')

# Comment syntax per file: 'c' (// and /* */), 'hash' (#), or None (not code).
C_LIKE = {'.c', '.h', '.cc', '.cpp', '.hpp', '.m', '.mm', '.rs', '.js',
          '.mjs', '.ts', '.java', '.kt', '.swift', '.go'}
HASH = {'.tcl', '.tm', '.py', '.sh', '.mk', '.cmake', '.toml', '.in'}
HASH_NAMES = {'Makefile', 'CMakeLists.txt', 'Dockerfile'}


def syntax(path):
    base = os.path.basename(path)
    if base in HASH_NAMES or base.endswith('.Dockerfile'):
        return 'hash'
    ext = os.path.splitext(base)[1]
    if ext in C_LIKE:
        return 'c'
    if ext in HASH:
        return 'hash'
    return None


def classify(lines, kind):
    """One of 'blank', 'comment', 'code' per line."""
    out = []
    in_block = False
    for raw in lines:
        s = raw.strip()
        if not s:
            out.append('blank')
            continue
        if kind == 'hash':
            out.append('comment' if s.startswith('#') else 'code')
            continue
        if in_block:
            if '*/' in s:
                in_block = False
                rest = s.split('*/', 1)[1].strip()
                out.append('code' if rest and not rest.startswith('//') else 'comment')
            else:
                out.append('comment')
            continue
        if s.startswith('//'):
            out.append('comment')
        elif s.startswith('/*'):
            tail = s[2:]
            if '*/' in tail:
                rest = tail.split('*/', 1)[1].strip()
                out.append('code' if rest and not rest.startswith('//') else 'comment')
            else:
                in_block = True
                out.append('comment')
        else:
            out.append('code')
            opened = s.rfind('/*')
            if opened > s.rfind('*/') and '//' not in s[:opened]:
                in_block = True
    return out


def rust_test_lines(lines):
    """The indices of lines inside a `#[cfg(test)] mod name { ... }` block,
    closed by the first `}` at the `mod` line's own indentation."""
    inside = set()
    i = 0
    while i < len(lines):
        if lines[i].strip() == '#[cfg(test)]':
            j = i + 1
            while j < len(lines) and (not lines[j].strip() or lines[j].strip().startswith('#[')):
                j += 1
            m = re.match(r'^(\s*)(pub(\([^)]*\))?\s+)?mod\s+\w+\s*\{\s*$', lines[j]) if j < len(lines) else None
            if m:
                close = m.group(1) + '}'
                k = j + 1
                while k < len(lines) and lines[k].rstrip() != close:
                    k += 1
                inside.update(range(i, min(k, len(lines) - 1) + 1))
                i = k + 1
                continue
        i += 1
    return inside


def tracked_files(root):
    try:
        out = subprocess.run(['git', '-C', root, 'ls-files', '-z'], check=True,
                             capture_output=True).stdout.decode()
        return sorted(f for f in out.split('\0') if f)
    except (OSError, subprocess.CalledProcessError):
        # No git (or a worktree whose repository is not mounted, as in the
        # container): every file on disk but the build trees, which can
        # count more than a clone would.
        print('stats.py: git ls-files failed in %s: counting the files on disk' % root, file=sys.stderr)
        files = []
        for d, dirs, names in os.walk(root):
            dirs[:] = [x for x in dirs if not x.startswith(('.', '_build', 'target'))]
            for n in names:
                files.append(os.path.relpath(os.path.join(d, n), root))
        return sorted(files)


# The language a code line is counted under in the architecture table's
# total: Tcl, C/C++ (and the other C-like compiled sources) or Rust; the
# build and tool files (make, CMake, Python, sh) are none of them.
def language_of(path):
    ext = os.path.splitext(path)[1]
    if ext in ('.tcl', '.tm'):
        return 'Tcl'
    if ext == '.rs':
        return 'Rust'
    if ext in ('.c', '.h', '.cc', '.cpp', '.hpp', '.m', '.mm'):
        return 'C/C++'
    return None


def part_of(path):
    for name, prefixes in PARTS:
        for p in prefixes:
            if path == p or path.startswith(p):
                return name
    return 'other'


def file_counts(root):
    """(path, {code, comment, tests, generated}) for every file counted."""
    for path in tracked_files(root):
        if SKIP.search(path):
            continue
        kind = syntax(path)
        full = os.path.join(root, path)
        if kind is None or not os.path.isfile(full) or os.path.islink(full):
            continue
        try:
            with open(full, encoding='utf-8', errors='replace') as f:
                lines = f.read().split('\n')
        except OSError:
            continue
        if lines and lines[-1] == '':
            lines.pop()
        row = dict(code=0, comment=0, tests=0, generated=0)
        kinds = classify(lines, kind)
        if path in GENERATED:
            row['generated'] = sum(1 for k in kinds if k != 'blank')
            yield path, row
            continue
        test_idx = set(range(len(lines))) if TESTS.search(path) else set()
        if path.endswith('.rs') and not test_idx:
            test_idx = rust_test_lines(lines)
        for i, k in enumerate(kinds):
            if k == 'blank':
                continue
            if i in test_idx:
                if k == 'code':
                    row['tests'] += 1
            else:
                row[k] += 1
        yield path, row


def count_loc(root):
    """{part: {code, comment, tests, generated, files}} and the totals."""
    parts = {name: dict(code=0, comment=0, tests=0, generated=0, files=0)
             for name, _ in PARTS + [('other', ())]}
    for path, counts in file_counts(root):
        row = parts[part_of(path)]
        row['files'] += 1
        for k, v in counts.items():
            row[k] += v
    return parts


def loc_markdown(root):
    parts = count_loc(root)
    out = ['| part | files | code | comments | tests | generated |',
           '|---|---:|---:|---:|---:|---:|']
    tot = dict(code=0, comment=0, tests=0, generated=0, files=0)
    for name, _ in PARTS + [('other', ())]:
        r = parts[name]
        if not r['files']:
            continue
        out.append('| %s | %d | %d | %d | %d | %d |' % (
            name, r['files'], r['code'], r['comment'], r['tests'], r['generated']))
        for k in tot:
            tot[k] += r[k]
    out.append('| **total** | **%d** | **%d** | **%d** | **%d** | **%d** |' % (
        tot['files'], tot['code'], tot['comment'], tot['tests'], tot['generated']))
    return '\n'.join(out) + '\n'


# ---------------------------------------------------------------------------
# The architecture table: `loc`'s lines again, per component

# (component, language, what it is, the path prefixes of its code). A file
# belongs to the first component one of whose prefixes it starts with, and
# its test lines with it: native/tacky-xmpp/tests/, ext/sqlite3/tests/,
# native/tacky-ratchet/tests/, a Rust #[cfg(test)] module. A lib/<pkg>/ that only
# loads a component's extension (lib/tackycore, lib/tclcrypto, ...) is that
# component's. The component cell is also the key the last coverage figures
# are read back by (readme()).
COMPONENTS = [
    ('`lib/taco`', 'Tcl 9',
     'the client: accounts, roster, messages, MUC, OMEMO, calls, files; one module per area',
     ('lib/taco/',)),
    ('`lib/tackywire`', 'Tcl',
     "the wire: dispatch through the schema's allow-list, replies, events",
     ('lib/tackywire/',)),
    ('`lib/tackystorage`, `ext/sqlite3`', 'Tcl, C',
     'the store: SQLCipher through the `sqlite3` package',
     ('lib/tackystorage/', 'lib/sqlite3/', 'ext/sqlite3/')),
    ('`lib/tackyhttp`', 'Tcl',
     "HTTP/1.1 over libtacky's TLS channel",
     ('lib/tackyhttp/',)),
    ('`lib/jid`, `lib/xmppnode`, `lib/lenpipe`, `lib/libtacky`', 'Tcl',
     'JIDs (RFC 7622), the stanza node, length-prefixed framing, the boot procedures a host calls',
     ('lib/jid/', 'lib/xmppnode/', 'lib/lenpipe/', 'lib/libtacky/')),
    # Before the `ext/` catch-all below: the first matching prefix wins.
    ('`ext/tackycrypto`, `native/tacky-crypto`', 'C, Rust',
     "the crypto the store and the `tclcrypto` package run on: SHA-1/2/3, HMAC, HKDF, PBKDF2, "
     "AES (CBC, CTR, GCM) and X25519 over the RustCrypto crates with a C ABI, and the Tcl binding "
     "(the push envelope, boxes, AEAD, hashcash, digests, HMAC, PBKDF2)",
     ('ext/tackycrypto/', 'native/tacky-crypto/', 'lib/tclcrypto/')),
    ('`ext/tackymedia`', 'C, Tcl',
     "the native media backends' Tcl 9 binding: `tackymedia::rtc` over native/tacky-media's C ABI "
     "(`tacky_media.h`, either implementation, linked or loaded by path), and the Tk viewer "
     "of a frame stream `tackymedia::view`",
     ('ext/tackymedia/',)),
    ('`lib/tackymedia`', 'Tcl',
     'the `tacky::media` contract calls run on, and its backends: the native adapter over '
     '`ext/tackymedia` (`webrtc` or `datachannel`, one per build), `host` and `remote`',
     ('lib/tackymedia/',)),
    ('`ext/tackycore`, `ext/tackykeyring`, `ext/tackyomemo`', 'C, Tcl',
     'the Tcl bindings of tacky-core (the core, the XML boundary, the TLS channel), tacky-keyring '
     'and tacky-ratchet, and the JSON helpers they share',
     # after ext/sqlite3, ext/tackycrypto and ext/tackymedia above: ext/common and the three
     ('ext/', 'lib/tackycore/', 'lib/tackykeyring/', 'lib/tackyomemo/')),
    ('`native/tacky-xmpp`', 'Rust',
     'the sans-io XMPP session: SASL2, Bind 2, FAST, SCRAM, stream management, rustls, SRV, WebSocket',
     ('native/tacky-xmpp/',)),
    ('`native/tacky-core`', 'Rust',
     'the runner, the backend dispatcher, sans-io TLS and the C ABI',
     ('native/tacky-core/',)),
    ('`native/tacky-keyring`', 'Rust',
     'the key vault: Argon2id, XChaCha20-Poly1305',
     ('native/tacky-keyring/',)),
    ('`native/tacky-ratchet`', 'Rust',
     'the OMEMO ratchet: X3DH, the Double Ratchet, XEdDSA, the wire framing and payload cipher of OMEMO 0.3, with a C ABI',
     ('native/tacky-ratchet/',)),
    # native/tacky-media's parts; its build files (Makefile, webrtc.mk, the
    # CMake projects, docker/, tools/) are everything else's.
    ('`native/tacky-media/include`, `src`', 'C',
     "libtackymedia: the media library's C API (`tacky_media.h`) over libdatachannel, rtc-ma "
     'and rtc-mv; its tests hold both implementations to the header',
     ('native/tacky-media/include/', 'native/tacky-media/src/', 'native/tacky-media/tests/')),
    ('`native/tacky-media/rtc-ma`', 'C',
     'the audio engine: miniaudio devices, Opus, the jitter buffer, RTP',
     ('native/tacky-media/rtc-ma/',)),
    ('`native/tacky-media/rtc-mv`', 'C',
     'the video engine: V4L2 and test cameras, VP8 over libvpx, RTP, frame streams',
     ('native/tacky-media/rtc-mv/',)),
    ('`native/tacky-media/webrtc`', 'C++, C',
     'libtackymedia_webrtc: the same C API over libwebrtc, with its frame stream writer',
     ('native/tacky-media/webrtc/',)),
    ('`embed/`', 'C, Rust, Tcl',
     '`tacky.h`: the three functions a host links against, a Rust binding of them, the entry script of the embedded backend, and the browser host\'s event notifier (`tclemnotify.c`, compiled into the wasm binary)',
     ('embed/',)),
]
# Whatever no component claims: examples/, tools/, the build files,
# and tests/'s runner (run.tcl, cov.tcl), build check and
# server scripts.
REST = ('everything else', 'Tcl, Python, sh, make, CMake',
        'examples/, tools/, the test runner and server scripts, the build files (native/tacky-media\'s '
        'among them); not in the total')

# The shared tests/ tree, before the prefixes: first match wins. tests/taco/
# and tests/tcl/ are the client's suites, peers and helpers unless a suite's
# name says it is about another component; tests/taco_integration/ drives
# the client against a real server.
TEST_RULES = [
    (r'^tests/taco/test_tackywire', '`lib/tackywire`'),
    (r'^tests/(taco|tcl)/test_tackystorage', '`lib/tackystorage`, `ext/sqlite3`'),
    (r'^tests/taco/test_tackyhttp', '`lib/tackyhttp`'),
    (r'^tests/taco/(test_media_|media_conformance|mock_media|mock_rtc)', '`lib/tackymedia`'),
    (r'^tests/taco/test_(jid|lenpipe|xmppnode|libtacky_init)\.tcl$|^tests/tcl/test_libtacky\.tcl$',
     '`lib/jid`, `lib/xmppnode`, `lib/lenpipe`, `lib/libtacky`'),
    (r'^tests/tcl/test_profile_lock\.tcl$', '`ext/tackycore`, `ext/tackykeyring`, `ext/tackyomemo`'),
    (r'^tests/embed_host\.c$', '`embed/`'),
    (r'^tests/emnotify/', '`embed/`'),
    (r'^tests/(taco|taco_integration|tcl)/', '`lib/taco`'),
]


def component_of(path):
    """The component a tracked path (or a covered source) belongs to."""
    for rx, name in TEST_RULES:
        if re.search(rx, path):
            return name
    for name, _, _, prefixes in COMPONENTS:
        for p in prefixes:
            if path.startswith(p):
                return name
    return REST[0]


def count_components(root):
    """{component: {code, comment, tests, generated, files, langs}}, REST
    included; langs is {language: code lines} for the total row's split."""
    rows = {c[0]: dict(code=0, comment=0, tests=0, generated=0, files=0, langs={})
            for c in COMPONENTS + [REST]}
    for path, counts in file_counts(root):
        row = rows[component_of(path)]
        row['files'] += 1
        for k, v in counts.items():
            row[k] += v
        lang = language_of(path)
        if lang and counts['code']:
            row['langs'][lang] = row['langs'].get(lang, 0) + counts['code']
    return rows


# The order the architecture table lists the components in: lib/ first,
# then ext/, then the rest, each group by its first path. COMPONENTS itself
# stays in matching order (the ext/ catch-all after the specific ext/ rows).
def display_order(components):
    def key(c):
        first = c[3][0] if c[3] else '~'
        group = 0 if first.startswith('lib/') else 1 if first.startswith('ext/') else 2
        return (group, first)
    return sorted(components, key=key)


TOTAL_LANGS = ('Tcl', 'C/C++', 'Rust')


# The coverage cell: each language the run measured in the component, in
# this order, with its unit.
COV_LANGS = [('Tcl', 'procs'), ('Rust', 'lines'), ('C', 'lines')]


def component_coverage(cov, root):
    """{component: {language: [covered, measured]}} from a coverage run, REST
    and '**total**' included: Rust per source file, C per source file of each
    gcov summary, Tcl per lib/ file."""
    per = {c[0]: {} for c in COMPONENTS + [REST]}
    per['**total**'] = {}
    r, c, t = measure(cov, root)

    def add(lang, path, covered, total):
        for key in (component_of(path), '**total**'):
            cell = per[key].setdefault(lang, [0, 0])
            cell[0] += covered
            cell[1] += total
    if r is not None:
        for files in r[1].values():
            for fn, covered, total in files:
                add('Rust', fn, covered, total)
    for label, covered, total in c:
        path = label.split(': ', 1)[1]
        add('C', path, covered, total)
    for f, covered, total in t or ():
        add('Tcl', 'lib/' + f, covered, total)
    return per


def coverage_cell(langs):
    parts = ['%s %s %% %s' % (lang, pct(*langs[lang]), unit)
             for lang, unit in COV_LANGS if lang in langs and langs[lang][1]]
    return ' · '.join(parts) or '--'


def run_stamp(cov):
    """When and at which commit the run was made: COV_DIR/RUN (coverage.mk's
    coverage-all-report writes `date YYYY-MM-DD` and `commit HASH`), else
    the date of its newest input and no commit."""
    info = {}
    try:
        with open(os.path.join(cov, 'RUN')) as f:
            for line in f:
                k, _, v = line.strip().partition(' ')
                if v:
                    info[k] = v.strip()
    except OSError:
        pass
    if 'date' not in info:
        inputs = glob.glob(os.path.join(cov, 'rust', 'summary.json')) + \
            glob.glob(os.path.join(cov, 'c', '*.gcov.txt')) + glob.glob(os.path.join(cov, 'tcl', '*.tsv'))
        stamp = max((os.path.getmtime(p) for p in inputs), default=time.time())
        info['date'] = time.strftime('%Y-%m-%d', time.gmtime(stamp))
    if info.get('commit'):
        return 'on %s at commit `%s`' % (info['date'], info['commit'])
    return 'on %s, commit not recorded' % info['date']


ARCH_HEAD = ['| component | language | what it is | code | tests | coverage |',
             '|---|---|---|---:|---:|---|']
NO_RUN = 'no `make coverage-all` run is recorded yet'
RUN_RX = re.compile(r'`make coverage-all` run (on \d{4}-\d\d-\d\d[^\n]*?)\.$', re.M)


def old_coverage(section):
    """The coverage cells and the run of an architecture section already in
    the README: ({component: cell}, run or None)."""
    cells = {}
    for line in section.split('\n'):
        cols = [x.strip() for x in line.strip().strip('|').split('|')]
        if len(cols) == len(ARCH_HEAD[0].strip('|').split('|')) and not cols[0].startswith(('component', '---')):
            # The total row's label carries a note; its cell is keyed '**total**'.
            cells['**total**' if cols[0].startswith('**total**') else cols[0]] = cols[-1]
    # The native libraries were `tacky-<name>` at the root until 2026-10-05
    # and are `native/tacky-<name>` since: a README from before reads as today's.
    for k, v in list(cells.items()):
        if k.startswith('`tacky-'):
            cells.setdefault('`native/' + k[1:], v)
    m = RUN_RX.search(section)
    run = m.group(1) if m else None
    return cells, run


def architecture(root, cells, run):
    """The architecture table and its note. cells: {component: coverage
    cell}, the total row's under '**total**'; run: when it was measured."""
    rows = count_components(root)
    out = list(ARCH_HEAD)
    code = tests = 0
    langs = {}
    for name, lang, what, _ in display_order(COMPONENTS) + [REST + ((),)]:
        r = rows[name]
        if name != REST[0]:
            # The total is the components': the build files, tools and
            # examples of the last row are not counted in it.
            code += r['code']
            tests += r['tests']
            for l, n in r['langs'].items():
                langs[l] = langs.get(l, 0) + n
        out.append('| %s | %s | %s | %s | %s | %s |' % (
            name, lang, what, format(r['code'], ','), format(r['tests'], ','), cells.get(name, '--')))
    split = ' · '.join('%s %s' % (l, format(langs[l], ',')) for l in TOTAL_LANGS if langs.get(l))
    out.append('| **total** (without *everything else*) | %s | | **%s** | **%s** | %s |' % (
        split, format(code, ','), format(tests, ','), cells.get('**total**', '--')))
    out += ['',
            '*code*: lines of code, without blank lines, comments and generated files; '
            'the total counts the components alone, by language in its second column, '
            'and leaves the *everything else* row out. '
            '*tests*: the lines of test code that exercise the component '
            '(tools/stats.py\'s `COMPONENTS` and `TEST_RULES` say which go where). '
            'The total and the summary count the library alone, its Tcl, C, C++ and Rust '
            'and their tests; the *everything else* row is shown but not counted. '
            '*coverage*: Tcl the procedures of lib/ some suite called, Rust and C the lines run'
            + (', from the `make coverage-all` run %s.' % run if run else ' (%s).' % NO_RUN)]
    return '\n'.join(out) + '\n', code, tests


# ---------------------------------------------------------------------------
# Test cases defined

# (family, path regex, what counts as one case)
TCL_CASE = re.compile(r'^\s*(test|check)\s+\S', re.M)
RUST_CASE = re.compile(r'^\s*#\[(tokio::)?test\]', re.M)
# A C suite is a program ctest runs, whatever it checks inside.
C_CASE = re.compile(r'^int\s+main\s*\(', re.M)

FAMILIES = [
    ('Tacky unit suites (tests/taco, tests/tcl)', re.compile(r'^tests/(taco|tcl)/test_[^/]+\.tcl$'), TCL_CASE),
    ('Tacky integration suites (tests/taco_integration, need a server)',
     re.compile(r'^tests/taco_integration/test_[^/]+\.tcl$'), TCL_CASE),
    ('Rust: tacky-xmpp', re.compile(r'^native/tacky-xmpp/.*\.rs$'), RUST_CASE),
    ('Rust: tacky-core', re.compile(r'^native/tacky-core/.*\.rs$'), RUST_CASE),
    ('Rust: tacky-keyring', re.compile(r'^native/tacky-keyring/.*\.rs$'), RUST_CASE),
    ('Rust: tacky-crypto', re.compile(r'^native/tacky-crypto/.*\.rs$'), RUST_CASE),
    ('Rust: tacky-ratchet', re.compile(r'^native/tacky-ratchet/.*\.rs$'), RUST_CASE),
    ('Tcl extensions (ext/*)',
     re.compile(r'^ext/[^/]+/tests/.*\.tcl$'),
     TCL_CASE),
    ('C: tacky-media: libtackymedia, rtc-ma, rtc-mv (ctest programs)',
     re.compile(r'^native/tacky-media/(rtc-m[av]/)?tests/.*\.c$'), C_CASE),
    ('C++: tacky-media: webrtc (ctest programs)', re.compile(r'^native/tacky-media/webrtc/tests/.*\.(c|cc|cpp)$'), C_CASE),
]


def count_tests(root):
    counts = [[name, 0, 0] for name, _, _ in FAMILIES]
    for path in tracked_files(root):
        if SKIP.search(path):
            continue
        for row, (_, rx, case) in zip(counts, FAMILIES):
            if rx.search(path):
                try:
                    with open(os.path.join(root, path), encoding='utf-8', errors='replace') as f:
                        text = f.read()
                except OSError:
                    break
                row[1] += 1
                row[2] += len(case.findall(text))
                break
    return counts


def tests_markdown(root):
    out = ['| suite family | files | cases |', '|---|---:|---:|']
    tf = tc = 0
    for name, files, cases in count_tests(root):
        if not files:
            continue
        out.append('| %s | %d | %d |' % (name, files, cases))
        tf += files
        tc += cases
    out.append('| **total** | **%d** | **%d** |' % (tf, tc))
    return '\n'.join(out) + '\n'


# ---------------------------------------------------------------------------
# Coverage

CRATES = [  # (name, path prefix relative to ROOT)
    ('tacky-keyring', 'native/tacky-keyring/src/'),
    ('tacky-xmpp', 'native/tacky-xmpp/src/'),
    ('tacky-core (ffi)', 'native/tacky-core/src/ffi/'),
    ('tacky-core', 'native/tacky-core/src/'),
]


def pct(covered, total):
    return '%.1f' % (100.0 * covered / total) if total else '--'


def rel_source(filename, root):
    """A source path from a coverage export, relative to ROOT. The export
    names files as the run saw them, which is the container's /src/... when
    the report is written on the host: then the path from the first crate
    directory on is taken."""
    rel = os.path.relpath(os.path.realpath(filename), os.path.realpath(root))
    if not rel.startswith('..'):
        return rel
    for _, prefix in CRATES:
        at = filename.find('/' + prefix)
        if at >= 0:
            return filename[at + 1:]
    return rel


def rust_rows(cov, root):
    path = os.path.join(cov, 'rust', 'summary.json')
    if not os.path.exists(path):
        return None
    with open(path) as f:
        data = json.load(f)
    per = {name: [0, 0] for name, _ in CRATES}
    files = {name: [] for name, _ in CRATES}
    for export in data.get('data', []):
        for f in export.get('files', []):
            fn = rel_source(f['filename'], root)
            for name, prefix in CRATES:
                if fn.startswith(prefix):
                    lines = f['summary']['lines']
                    per[name][0] += lines['covered']
                    per[name][1] += lines['count']
                    files[name].append((fn, lines['covered'], lines['count']))
                    break
    return [(n, c, t) for n, (c, t) in per.items()], files


# tacky-media's gcov summaries, by the tree's name (its Makefile's COV_MEDIA_TREES).
TACKY_MEDIA_TREES = ('rtc', 'rtcma', 'rtcmv', 'tacky_media')


def c_rows(cov):
    rows = []
    for path in sorted(glob.glob(os.path.join(cov, 'c', '*.gcov.txt'))):
        ext = os.path.basename(path)[:-len('.gcov.txt')]
        with open(path) as f:
            text = f.read()
        # gcov: "File '<src>'\nLines executed:89.33% of 862"
        for m in re.finditer(r"File '([^']+)'\nLines executed:([0-9.]+)% of (\d+)", text):
            src, p, n = m.group(1), float(m.group(2)), int(m.group(3))
            # The extensions' own sources: ext/<name>/, the embedding's
            # embed/ (coverage.mk's coverage-embed); not the headers of the
            # libraries under them. native/tacky-media's rtc-ma, rtc-mv and
            # libtackymedia (src/tacky_media.c, the tree tacky_media) come
            # from its own `make coverage` (coverage.mk's
            # coverage-tacky-media) as c/<tree>.gcov.txt
            # (c/media-<tree>.gcov.txt from older runs), named by their place
            # in it (rtc-ma's src/speexdsp/ is vendored); checked for first,
            # since the pattern for ext/ would read an older run's engine
            # bindings as ours. The binding over it, ext/tackymedia, is
            # c/tackymedia.gcov.txt.
            prefix = ''
            if ext in TACKY_MEDIA_TREES or ext.startswith('media-'):
                lib = '|src' if ext.endswith('tacky_media') else ''
                m2 = re.search(r'(?:^|/)((?:rtc-m[av]/(?:src|tcl)|ext/(?:rtcma|rtcmv|rtc/tcl)|tcl/tcl%s)/[^/]+\.c)$' % lib, src)
                prefix = 'native/tacky-media/'
            else:
                m2 = re.search(r'(?:^|/)((?:ext/[^/]+|embed)/[^/]+\.c)$', src)
            if not m2:
                continue
            covered = round(p * n / 100.0)
            rows.append(('%s: %s%s' % (ext, prefix, m2.group(1)), covered, n))
    return rows


def tcl_rows(cov):
    tsvs = glob.glob(os.path.join(cov, 'tcl', '*.tsv'))
    if not tsvs:
        return None
    procs = {}  # fq -> [file, called]
    for path in tsvs:
        with open(path) as f:
            for line in f:
                parts = line.rstrip('\n').split('\t')
                if len(parts) != 3:
                    continue
                file, fq, called = parts
                entry = procs.setdefault(fq, [file, False])
                entry[1] = entry[1] or called == '1'
    per = {}
    for fq, (file, called) in procs.items():
        row = per.setdefault(file, [0, 0])
        row[1] += 1
        row[0] += 1 if called else 0
    return sorted((f, c, t) for f, (c, t) in per.items())


def table(title, unit, rows):
    out = ['### %s' % title, '', '| %s | %s | covered | %% |' % ('file' if unit == 'lines' else 'module', unit), '|---|---:|---:|---:|']
    tc = tt = 0
    for name, c, t in rows:
        out.append('| %s | %d | %d | %s |' % (name, t, c, pct(c, t)))
        tc += c
        tt += t
    out.append('| **total** | **%d** | **%d** | **%s** |' % (tt, tc, pct(tc, tt)))
    out.append('')
    return out, tc, tt


def measure(cov, root):
    """The three languages' rows, or None for one not measured."""
    return rust_rows(cov, root), c_rows(cov), tcl_rows(cov)


def report(cov, root):
    lines = ['# Coverage', '',
             'Rust and C: lines executed by the suites. Tcl: procedures of lib/ called',
             'by at least one suite of tests/run.tcl. Written by tools/stats.py',
             'from `make coverage` or `make coverage-all`.', '']
    summary = []
    r, c, t = measure(cov, root)
    if r is not None:
        crates, files = r
        out, cc, ct = table('Rust (per crate)', 'lines', crates)
        lines += out
        summary.append(('Rust', cc, ct))
        for name, _ in CRATES:
            if files[name]:
                out, _, _ = table('Rust: %s (per file)' % name, 'lines', sorted(files[name]))
                lines += out
    else:
        lines += ['### Rust', '', 'not measured (no rust/summary.json)', '']
    if c:
        out, cc, ct = table('C: the Tcl extensions (per file)', 'lines', c)
        lines += out
        summary.append(('C', cc, ct))
    else:
        lines += ['### C', '', 'not measured (no c/*.gcov.txt)', '']
    if t:
        out, tc, tt = table('Tcl: lib/ (per module)', 'procedures', t)
        lines += out
        summary.append(('Tcl (procedures)', tc, tt))
    else:
        lines += ['### Tcl', '', 'not measured (no tcl/*.tsv)', '']
    head = ['## Summary', '', '| part | measured | covered | % |', '|---|---:|---:|---:|']
    for name, c_, t_ in summary:
        head.append('| %s | %d | %d | %s |' % (name, t_, c_, pct(c_, t_)))
    head.append('')
    return '\n'.join(lines[:6] + head + lines[6:]) + '\n'


# The C rows grouped into what a reader knows them as, from the gcov file's
# name (coverage.mk's): an extension, the embedding, a media library.
C_GROUPS = [
    (r'^embed', 'embed/ (the libtacky shim, launcher)'),
    (r'^(media-)?rtc$', 'tacky-media: libdatachannel binding'),
    (r'^(media-)?rtcma$', 'tacky-media: rtc-ma (audio)'),
    (r'^(media-)?rtcmv$', 'tacky-media: rtc-mv (video)'),
    (r'^(media-)?tacky_media$', 'tacky-media: libtackymedia (the C API)'),
]


def c_group(ext, src):
    if src.startswith('ext/sqlite3/'):
        return 'ext/sqlite3 (the SQLCipher provider)'
    for rx, name in C_GROUPS:
        if re.search(rx, ext):
            return name
    return 'binding: ' + ext


def coverage_markdown(cov, root):
    r, c, t = measure(cov, root)
    out = ['| language | unit | measured | covered | % |', '|---|---|---:|---:|---:|']
    if r is not None:
        rc = sum(x[1] for x in r[0])
        rt = sum(x[2] for x in r[0])
        out.append('| Rust | lines | %d | %d | %s |' % (rt, rc, pct(rc, rt)))
    if c:
        cc = sum(x[1] for x in c)
        ct = sum(x[2] for x in c)
        out.append('| C | lines | %d | %d | %s |' % (ct, cc, pct(cc, ct)))
    if t:
        tc = sum(x[1] for x in t)
        tt = sum(x[2] for x in t)
        out.append('| Tcl | procedures | %d | %d | %s |' % (tt, tc, pct(tc, tt)))
    out.append('')
    out += ['| component | measured | covered | % |', '|---|---:|---:|---:|']
    if r is not None:
        for name, cov_, tot in r[0]:
            out.append('| Rust: %s | %d | %d | %s |' % (name, tot, cov_, pct(cov_, tot)))
    if c:
        groups = {}
        for label, cov_, tot in c:
            ext, src = label.split(': ', 1)
            g = groups.setdefault(c_group(ext, src), [0, 0])
            g[0] += cov_
            g[1] += tot
        for name in sorted(groups):
            cov_, tot = groups[name]
            out.append('| C: %s | %d | %d | %s |' % (name, tot, cov_, pct(cov_, tot)))
    out.append('')
    if t:
        below = [row for row in t if row[1] < row[2]]
        out.append('Tcl modules below 100%% of their procedures (%d of %d modules are at 100%%):'
                   % (len(t) - len(below), len(t)))
        out.append('')
        out += ['| file | procedures | covered | % |', '|---|---:|---:|---:|']
        for f, cov_, tot in below:
            out.append('| %s | %d | %d | %s |' % (f, tot, cov_, pct(cov_, tot)))
        out.append('')
    return '\n'.join(out)


# ---------------------------------------------------------------------------
# README.md's sections

def section(text, name):
    """What lies between <!-- stats:NAME --> and <!-- /stats:NAME -->, or None."""
    m = re.search(r'<!-- stats:%s -->\n(.*?)<!-- /stats:%s -->' % (name, name), text, re.S)
    return m.group(1) if m else None


def splice(text, name, body):
    """Replace what lies between <!-- stats:NAME --> and <!-- /stats:NAME -->."""
    rx = re.compile(r'(<!-- stats:%s -->\n)(.*?)(<!-- /stats:%s -->)' % (name, name), re.S)
    if not rx.search(text):
        # A README that carries no such section is left as it is.
        return text
    body = body.rstrip('\n') + '\n'
    return rx.sub(lambda m: m.group(1) + body + m.group(3), text, count=1)


# The lines of test code that drive the client against a real server
# (tests/taco_integration/): counted in `lib/taco`'s tests like the rest,
# and named apart in the summary.
INTEGRATION = re.compile(r'^tests/taco_integration/')


def integration_lines(root):
    return sum(counts['tests'] for path, counts in file_counts(root) if INTEGRATION.search(path))


def summary_line(code, tests, integration, cases, total_cell, run):
    line = ('%s lines of code and %s lines of tests (the table under Architecture), '
            '%s of them the integration suites run against a real server; '
            '%s test cases defined (below).' % (format(code, ','), format(tests, ','),
                                                format(integration, ','), format(cases, ',')))
    if run:
        line += ' Coverage: %s (the `make coverage-all` run %s).' % (total_cell, run)
    return line + '\n'


def readme(root, cov, check, path=None):
    path = path or os.path.join(root, 'README.md')
    with open(path, encoding='utf-8') as f:
        old = f.read()
    new = splice(old, 'loc', loc_markdown(root))
    new = splice(new, 'tests', tests_markdown(root))
    if cov:
        new = splice(new, 'coverage', coverage_markdown(cov, root))
        cells = {k: coverage_cell(v) for k, v in component_coverage(cov, root).items()}
        run = run_stamp(cov)
    else:
        # The coverage column is the record of the last full run, which
        # `make docs` does not repeat: read it back and write it again.
        cells, run = old_coverage(section(old, 'architecture') or '')
    table, code, tests = architecture(root, cells, run)
    new = splice(new, 'architecture', table)
    cases = sum(row[2] for row in count_tests(root))
    new = splice(new, 'summary', summary_line(code, tests, integration_lines(root), cases, cells.get('**total**', '--'), run))
    if check:
        if new != old:
            print('%s: the stats sections are stale: run `make docs`' % path, file=sys.stderr)
            return 1
        return 0
    if new != old:
        with open(path, 'w', encoding='utf-8') as f:
            f.write(new)
    return 0


def main(argv):
    args = argv[1:]
    if not args or args[0] in ('-h', '--help'):
        print(__doc__)
        return 0 if args else 2
    if args[0] == 'coverage':
        if len(args) < 2:
            print(__doc__)
            return 2
        cov = args[1]
        root = args[2] if len(args) > 2 else os.path.join(HERE, '..')
        text = report(cov, root)
        with open(os.path.join(cov, 'REPORT.md'), 'w') as f:
            f.write(text)
        sys.stdout.write(text)
        return 0
    if args[0] == 'loc':
        sys.stdout.write(loc_markdown(args[1] if len(args) > 1 else os.path.join(HERE, '..')))
        return 0
    if args[0] == 'tests':
        sys.stdout.write(tests_markdown(args[1] if len(args) > 1 else os.path.join(HERE, '..')))
        return 0
    if args[0] == '--readme':
        cov = None
        check = False
        rest = []
        it = iter(args[1:])
        for a in it:
            if a == '--cov':
                cov = next(it, None)
            elif a == '--check':
                check = True
            else:
                rest.append(a)
        root = rest[0] if rest else os.path.join(HERE, '..')
        return readme(os.path.abspath(root), cov, check)
    print(__doc__)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
