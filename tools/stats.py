#!/usr/bin/env python3
"""libtacky's numbers: lines of code per component, the test cases the
tree defines, and the coverage of a finished coverage run. Standard library
only.

    python3 tools/stats.py coverage COV_DIR [ROOT]
        COV_DIR/REPORT.md from what the coverage targets leave there (and
        print it): coverage.mk's coverage-all-report runs this.
    python3 tools/stats.py --readme [--cov COV_DIR] [--check] [ROOT]
        rewrite README.md's generated sections, each between its markers:
          <!-- stats:architecture --> ... <!-- /stats:architecture -->
          <!-- stats:summary -->   ... <!-- /stats:summary -->
          <!-- stats:tests -->     ... <!-- /stats:tests -->
        architecture is the component table (COMPONENTS): each one's code
        and test lines, and its coverage; summary one line of the totals;
        tests the test cases defined, per suite family. Without --cov the
        coverage column, its run and the summary's coverage are read back
        from the README's architecture table and written again: they are
        the record of the last full run, which `make docs` does not repeat.
        --check writes nothing and fails when the file would change.

ROOT is the libtacky checkout (default: this file's parent directory).

What is counted: the files git tracks, so a count is the same on
every clone of one commit. Skipped: third_party/ and the other vendored
sources, lockfiles, and prose and data
(Markdown, text, JSON, YAML, images). A line is blank, comment or code;
a file under a tests/ directory is test code, and so is a Rust
`#[cfg(test)]` module inside a source file. Generated files (the C ABI
header cbindgen writes, tacky::wire's method table) are not counted. The
counting is this file's own, not cloc's: the build images carry no cloc, and
a count must not depend on which machine made it.

The architecture table counts those lines per component: COMPONENTS names
each component's paths, and TEST_RULES says which component a suite of the shared tests/
tree exercises; whatever neither claims is the `everything else` row.
Its coverage cell aggregates the run's figures per component and language
(Rust and C by source file, Tcl by tacky/ file), and says when the run was
made: COV_DIR/RUN, which coverage-all-report writes.

Coverage (`coverage`): Rust and C count lines, Tcl counts procedures (a
procedure is covered when any suite called it). The inputs:

  rust/summary.json   `llvm-cov export` over every test binary of the
                      four crates (coverage-rust), or tools/cov-union.py's
                      union of that and the suites' profile (coverage-all)
  c/<ext>.gcov.txt    gcov's per-file summaries for one extension or library
  tcl/<suite>.tsv     one line per tacky/ procedure per suite: file, name,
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

SKIP = re.compile(
    r'(^|/)third_party/|(^|/)speexdsp/|(^|/)miniaudio\.h$|(^|/)Cargo\.lock$|^tacky-omemo/tests/picomemo/'
    r'|(^|/)package-lock\.json$|(^|/)LICENSE[^/]*$|(^|/)COPYING[^/]*$')

GENERATED = {
    'tacky-core/include/tacky_ffi.h',
    'tacky/wire/methods.tcl',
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


def file_counts(root):
    """(path, {code, comment, tests}) for every file counted."""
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
        if path in GENERATED:
            continue
        row = dict(code=0, comment=0, tests=0)
        kinds = classify(lines, kind)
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


# ---------------------------------------------------------------------------
# The architecture table: the lines per component

# (component, language, what it is, the path prefixes of its code). A file
# belongs to the first component one of whose prefixes it starts with, and
# its test lines with it: tacky-core/tests/, ext/sqlite3/tests/,
# tacky-omemo/tests/, a Rust #[cfg(test)] module. The component cell
# is also the key the last coverage figures are read back by (readme()).
COMPONENTS = [
    # Before `tacky/xmpp/client`: the first matching prefix wins.
    ('`tacky/xmpp/session`', 'Tcl 9',
     'the XMPP session over the stream core: SASL2, Bind 2, FAST, SCRAM, stream management, CSI, '
     'liveness and reconnects, the XML console',
     ('tacky/xmpp/session/',)),
    ('`tacky/xmpp/client`', 'Tcl 9',
     'the client: accounts, roster, messages, MUC, OMEMO, calls, files; one module per area '
     '(tacky/xmpp/modules, which the component loads too)',
     ('tacky/xmpp/client/', 'tacky/xmpp/modules/')),
    ('`tacky/wire`', 'Tcl',
     "the wire: dispatch through the schema's allow-list, replies, events",
     ('tacky/wire/',)),
    ('`tacky/storage`, `ext/sqlite3`', 'Tcl, C',
     'the store: SQLCipher through the `sqlite3` package',
     ('tacky/storage/', 'ext/sqlite3/')),
    ('`tacky/https`', 'Tcl',
     "HTTP/1.1 over libtacky's TLS channel",
     ('tacky/https/',)),
    ('`tacky/xmpp/component`', 'Tcl',
     'the XEP-0114 component host: a handle over one `tacky::xmpp::session`, the iq router and addressing '
     'rule, and the XEP-0030 and XEP-0050 responders, with no client loaded',
     ('tacky/xmpp/component/',)),
    ('`tacky/xmpp`, `tests/driver`', 'Tcl',
     'JIDs (RFC 7622) and the stanza node, and taco driven in process for the test suites and the Tk example',
     ('tacky/xmpp/', 'tests/driver/')),
    # Before the `ext/` catch-all below: the first matching prefix wins.
    ('`ext/crypto`, `tacky-crypto`', 'C, Rust',
     "the crypto the store and the `tacky::crypto` package run on: SHA-1/2/3, HMAC, HKDF, PBKDF2, "
     "AES (CBC, CTR, GCM) and X25519 over the RustCrypto crates with a C ABI, and the Tcl binding "
     "(the push envelope, boxes, AEAD, hashcash, digests, HMAC, PBKDF2); the SQLCipher provider "
     "(`sqlcipher/sqlcipher_tacky.c`) counts here too, by path",
     ('ext/crypto/', 'tacky-crypto/')),
    ('`ext/media`', 'C, Tcl',
     "the native media backends' Tcl 9 binding: `tacky::media::rtc` over tacky-media's C ABI "
     "(`tacky_media.h`, either implementation, linked or loaded by path), and the Tk viewer "
     "of a frame stream `tacky::media::view`",
     ('ext/media/',)),
    ('`tacky/media`', 'Tcl',
     'the `tacky::media` contract calls run on, and its backends: the native adapter over '
     '`ext/media` (`webrtc` or `datachannel`, one per build), `host` and `remote`',
     ('tacky/media/',)),
    ('`ext/core`, `ext/keyring`, `ext/omemo`', 'C, Tcl',
     'the Tcl bindings of tacky-core (the stream, the XML fragments, the TLS channel), tacky-keyring '
     'and tacky-omemo, and the header and fault shim they share',
     # after ext/sqlite3, ext/crypto and ext/media above: ext/common.h and the three
     # bindings left under ext/ (the fault shim they share is attributed by
     # path below: it moved out to tests/c/fault_shim.c)
     ('ext/', 'tacky/keyring/')),
    ('`tacky-core`', 'Rust',
     'the stream core: SRV and host-meta, TCP, STARTTLS, direct TLS and WebSocket over rustls, the '
     'certificate verdicts, the bounded XML stream; sans-io TLS and the C ABI',
     ('tacky-core/',)),
    ('`tacky-keyring`', 'Rust',
     'the key vault: Argon2id, XChaCha20-Poly1305',
     ('tacky-keyring/',)),
    ('`tacky-omemo`', 'Rust',
     'the OMEMO ratchet: X3DH, the Double Ratchet, XEdDSA, the wire framing and payload cipher of OMEMO 0.3, with a C ABI',
     ('tacky-omemo/',)),
    # tacky-media's parts; its build files (Makefile, webrtc.mk, the
    # CMake projects, docker/, tools/) are everything else's.
    ('`tacky-media/include`, `src`', 'C',
     "libtackymedia: the media library's C API (`tacky_media.h`) over libdatachannel, rtc-ma "
     'and rtc-mv; its tests hold both implementations to the header',
     ('tacky-media/include/', 'tacky-media/src/', 'tacky-media/tests/')),
    ('`tacky-media/rtc-ma`', 'C',
     'the audio engine: miniaudio devices, Opus, the jitter buffer, RTP',
     ('tacky-media/rtc-ma/',)),
    ('`tacky-media/rtc-mv`', 'C',
     'the video engine: V4L2 and test cameras, VP8 over libvpx, RTP, frame streams',
     ('tacky-media/rtc-mv/',)),
    ('`tacky-media/webrtc`', 'C++, C',
     'libtackymedia_webrtc: the same C API over libwebrtc, with its frame stream writer',
     ('tacky-media/webrtc/',)),
    ('`embed/`', 'C, Tcl',
     '`tacky.h`: the three functions a host links against, the daemon `tackyd.c` that hosts them on stdin/stdout, the image builder `tclimage.tcl`, and the browser host\'s event notifier (`tclemnotify.c`, compiled into the wasm binary)',
     ('embed/',)),
]
# Whatever no component claims: examples/, tools/, the build files,
# and tests/'s runner (run.tcl, cov.tcl), build check and
# server scripts.
REST = ('everything else', 'Tcl, Python, sh, make, CMake',
        'examples/, tools/, the test runner and server scripts, the build files (tacky-media\'s '
        'among them); not in the total')

# The shared tests/ tree, before the prefixes: first match wins. tests/client/
# and tests/tcl/ are the client's suites, peers and helpers unless a suite's
# name says it is about another component; tests/integration/ drives
# the client against a real server.
TEST_RULES = [
    (r'^tests/client/test_wire', '`tacky/wire`'),
    (r'^tests/client/(test_session_|session_rig|session_auth_rig|mock_stream)', '`tacky/xmpp/session`'),
    (r'^tests/(client|tcl)/test_storage_package', '`tacky/storage`, `ext/sqlite3`'),
    (r'^tests/client/test_https', '`tacky/https`'),
    (r'^tests/client/(test_media_|media_conformance|mock_media|mock_rtc)', '`tacky/media`'),
    (r'^tests/client/test_(jid|xmppnode|driver_init)\.tcl$|^tests/tcl/test_driver\.tcl$',
     '`tacky/xmpp`, `tests/driver`'),
    (r'^tests/tcl/test_profile_lock\.tcl$', '`ext/core`, `ext/keyring`, `ext/omemo`'),
    (r'^tests/c/fault_shim\.c$', '`ext/core`, `ext/keyring`, `ext/omemo`'),
    (r'^tests/embed_host\.c$', '`embed/`'),
    (r'^tests/emnotify/', '`embed/`'),
    (r'^tests/(client|integration)/test_component', '`tacky/xmpp/component`'),
    (r'^tests/(client|integration|tcl)/', '`tacky/xmpp/client`'),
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


# The lines of test code that drive the client against a real server
# (tests/integration/): counted in `tacky/xmpp/client`'s tests like the rest,
# and named apart in the summary.
INTEGRATION = re.compile(r'^tests/integration/')


def count_components(root):
    """({component: {code, comment, tests, langs}}, integration test lines),
    REST included; langs is {language: code lines} for the total row's split."""
    rows = {c[0]: dict(code=0, comment=0, tests=0, langs={}) for c in COMPONENTS + [REST]}
    integration = 0
    for path, counts in file_counts(root):
        row = rows[component_of(path)]
        for k, v in counts.items():
            row[k] += v
        lang = language_of(path)
        if lang and counts['code']:
            row['langs'][lang] = row['langs'].get(lang, 0) + counts['code']
        if INTEGRATION.search(path):
            integration += counts['tests']
    return rows, integration


# The order the architecture table lists the components in: tacky/ first,
# then ext/, then the rest, each group by its first path. COMPONENTS itself
# stays in matching order (the ext/ catch-all after the specific ext/ rows).
def display_order(components):
    def key(c):
        first = c[3][0] if c[3] else '~'
        group = 0 if first.startswith('tacky/') else 1 if first.startswith('ext/') else 2
        return (group, first)
    return sorted(components, key=key)


TOTAL_LANGS = ('Tcl', 'C/C++', 'Rust')


# The coverage cell: each language the run measured in the component, in
# this order, with its unit.
COV_LANGS = [('Tcl', 'procs'), ('Rust', 'lines'), ('C', 'lines')]


def component_coverage(cov, root):
    """{component: {language: [covered, measured]}} from a coverage run, REST
    and '**total**' included: Rust per source file, C per source file of each
    gcov summary, Tcl per tacky/ file."""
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
        add('Tcl', 'tacky/' + f, covered, total)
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
    m = RUN_RX.search(section)
    run = m.group(1) if m else None
    return cells, run


def architecture(root, cells, run):
    """The architecture table and its note, and the code, test and
    integration test lines. cells: {component: coverage cell}, the total
    row's under '**total**'; run: when it was measured."""
    rows, integration = count_components(root)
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
            '*coverage*: Tcl the procedures of tacky/ some suite called, Rust and C the lines run'
            + (', from the `make coverage-all` run %s.' % run if run else ' (%s).' % NO_RUN)]
    return '\n'.join(out) + '\n', code, tests, integration


# ---------------------------------------------------------------------------
# Test cases defined

# (family, path regex, what counts as one case)
TCL_CASE = re.compile(r'^\s*(test|check)\s+\S', re.M)
RUST_CASE = re.compile(r'^\s*#\[(tokio::)?test\]', re.M)
# A C suite is a program ctest runs, whatever it checks inside.
C_CASE = re.compile(r'^int\s+main\s*\(', re.M)

FAMILIES = [
    ('Tacky unit suites (tests/client, tests/tcl)', re.compile(r'^tests/(client|tcl)/test_[^/]+\.tcl$'), TCL_CASE),
    ('Tacky integration suites (tests/integration, need a server)',
     re.compile(r'^tests/integration/test_[^/]+\.tcl$'), TCL_CASE),
    ('Rust: tacky-core', re.compile(r'^tacky-core/.*\.rs$'), RUST_CASE),
    ('Rust: tacky-keyring', re.compile(r'^tacky-keyring/.*\.rs$'), RUST_CASE),
    ('Rust: tacky-crypto', re.compile(r'^tacky-crypto/.*\.rs$'), RUST_CASE),
    ('Rust: tacky-omemo', re.compile(r'^tacky-omemo/.*\.rs$'), RUST_CASE),
    ('Tcl extensions (ext/*)',
     re.compile(r'^ext/[^/]+/tests/.*\.tcl$'),
     TCL_CASE),
    ('C: tacky-media: libtackymedia, rtc-ma, rtc-mv (ctest programs)',
     re.compile(r'^tacky-media/(rtc-m[av]/)?tests/.*\.c$'), C_CASE),
    ('C++: tacky-media: webrtc (ctest programs)', re.compile(r'^tacky-media/webrtc/tests/.*\.(c|cc|cpp)$'), C_CASE),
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
    ('tacky-keyring', 'tacky-keyring/src/'),
    ('tacky-core (ffi)', 'tacky-core/src/ffi/'),
    ('tacky-core', 'tacky-core/src/'),
    ('tacky-crypto', 'tacky-crypto/src/'),
    ('tacky-omemo', 'tacky-omemo/src/'),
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
TACKY_MEDIA_TREES = ('rtcma', 'rtcmv', 'tacky_media')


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
            # libraries under them. tacky-media's rtc-ma, rtc-mv and
            # libtackymedia (src/tacky_media.c, the tree tacky_media) come
            # from its own `make coverage` (coverage.mk's
            # coverage-tacky-media) as c/<tree>.gcov.txt, named by their
            # place in it (rtc-ma's src/speexdsp/ is vendored). The binding
            # over it, ext/media, is c/media.gcov.txt.
            prefix = ''
            if ext in TACKY_MEDIA_TREES:
                lib = '|src' if ext == 'tacky_media' else ''
                m2 = re.search(r'(?:^|/)((?:rtc-m[av]/src%s)/[^/]+\.c)$' % lib, src)
                prefix = 'tacky-media/'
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
             'Rust and C: lines executed by the suites. Tcl: procedures of tacky/ called',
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
        out, tc, tt = table('Tcl: tacky/ (per module)', 'procedures', t)
        lines += out
        summary.append(('Tcl (procedures)', tc, tt))
    else:
        lines += ['### Tcl', '', 'not measured (no tcl/*.tsv)', '']
    head = ['## Summary', '', '| part | measured | covered | % |', '|---|---:|---:|---:|']
    for name, c_, t_ in summary:
        head.append('| %s | %d | %d | %s |' % (name, t_, c_, pct(c_, t_)))
    head.append('')
    return '\n'.join(lines[:6] + head + lines[6:]) + '\n'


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
    new = splice(old, 'tests', tests_markdown(root))
    if cov:
        cells = {k: coverage_cell(v) for k, v in component_coverage(cov, root).items()}
        run = run_stamp(cov)
    else:
        # The coverage column is the record of the last full run, which
        # `make docs` does not repeat: read it back and write it again.
        cells, run = old_coverage(section(old, 'architecture') or '')
    table, code, tests, integration = architecture(root, cells, run)
    new = splice(new, 'architecture', table)
    cases = sum(row[2] for row in count_tests(root))
    new = splice(new, 'summary', summary_line(code, tests, integration, cases, cells.get('**total**', '--'), run))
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
