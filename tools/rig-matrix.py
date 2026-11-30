#!/usr/bin/env python3
"""The integration suites per server: which cases each rig runs and which it
skips, and why. Standard library only, like tools/stats.py, which calls it
for `make stats`.

    python3 tools/rig-matrix.py [--logs DIR] [--check] [ROOT]
        rewrite docs/rigs.md's generated sections, each between its markers:
          <!-- stats:rigs -->          ... <!-- /stats:rigs -->
          <!-- stats:rigs-measured --> ... <!-- /stats:rigs-measured -->
        --check writes nothing and fails when the file would change.
    python3 tools/rig-matrix.py --print [--logs DIR] [ROOT]
        print both sections instead.
    python3 tools/rig-matrix.py --flakes DIR... [--root ROOT]
        the cases that failed in some of several sharded.sh runs (each DIR
        one run's logs) and not in the others: per server, each case with
        the runs it failed in. A case that failed in every run is listed
        apart, as a failure rather than a flake.

`rigs` is read from the sources, so it is the same on every clone of one
commit: each `test` of tests/integration/test_*.tcl with its -constraints,
against each server that has a launcher (tests/servers/with_<server>.sh).
The per-server marks (notProsody, notEjabberd, ...) and the server each one
names are read from tests/run.tcl's `foreach {name server}` list and any
`testConstraint not...` of tests/integration/helpers.tcl, never from a list
kept here, so a new server's mark is counted the day it is added. A case
counts as

  runs      no mark of this server and no other constraint than withServer
  marked    a mark of this server: the server lacks what the case needs
  depends   no mark, but a constraint the rig or the build decides when the
            suite loads (realMedia, httpsUpload, a lane_*, ...): it runs or
            skips by the build and the rig's environment; the measured
            section says which

and a case marked on every server is dead: no rig ever runs it. A case
whose name or constraints come from a loop (`test name-$x ...`) counts once:
the measured section has the real totals.

`rigs-measured` is the record of one tests/servers/sharded.sh run (its logs,
_build/shards/<server>-<i>.log by default): per suite and server the
cases passed, failed and skipped, the constraint each skip named (run.tcl
-skips, which sharded.sh passes), and the totals row of the README's rig
table. Without --logs it is read back from docs/rigs.md and written again,
as stats.py keeps the coverage of the last full run: `make stats` does not
repeat the run. `make stats RIG_LOGS=_build/shards` records one.

ROOT is the libtacky checkout (default: this file's parent directory).
"""
import glob
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DOC = os.path.join('docs', 'rigs.md')
SUITES = os.path.join('tests', 'integration')
SERVERS = os.path.join('tests', 'servers')

# The servers' names as the README's rig table gives them.
TITLES = {'prosody': 'Prosody', 'ejabberd': 'ejabberd',
          'mongooseim': 'MongooseIM', 'openfire': 'Openfire'}


# ---------------------------------------------------------------------------
# Tcl, as far as reading a `test` command takes: words, braces, quotes,
# brackets, backslash-newline and {*}.

def skip_braced(s, i):
    """s[i] is '{': the index after its matching '}'."""
    depth = 0
    n = len(s)
    while i < n:
        c = s[i]
        if c == '\\':
            i += 2
            continue
        if c == '{':
            depth += 1
        elif c == '}':
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return n


def skip_bracketed(s, i):
    """s[i] is '[': the index after its matching ']' (braces and quotes inside)."""
    depth = 0
    n = len(s)
    while i < n:
        c = s[i]
        if c == '\\':
            i += 2
            continue
        if c == '{':
            i = skip_braced(s, i)
            continue
        if c == '"':
            i = skip_quoted(s, i)
            continue
        if c == '[':
            depth += 1
        elif c == ']':
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return n


def skip_quoted(s, i):
    """s[i] is '"': the index after the closing quote."""
    i += 1
    n = len(s)
    while i < n:
        c = s[i]
        if c == '\\':
            i += 2
            continue
        if c == '[':
            i = skip_bracketed(s, i)
            continue
        if c == '"':
            return i + 1
        i += 1
    return n


def words(s, i):
    """The words of the command starting at s[i], up to its end (a newline or
    ';' outside any word), as (text, braced) pairs: a braced word without its
    braces, any other as written."""
    out = []
    n = len(s)
    while i < n:
        # Space between words, backslash-newline included.
        while i < n and (s[i] in ' \t' or s.startswith('\\\n', i)):
            i += 2 if s[i] == '\\' else 1
        if i >= n or s[i] in '\n;':
            break
        expand = s.startswith('{*}', i) and i + 3 < n and s[i + 3] not in ' \t\n'
        if expand:
            i += 3
        start = i
        if s[i] == '{':
            i = skip_braced(s, i)
            word, braced = s[start + 1:i - 1], True
        elif s[i] == '"':
            i = skip_quoted(s, i)
            word, braced = s[start + 1:i - 1], False
        else:
            while i < n and s[i] not in ' \t\n;':
                if s[i] == '\\':
                    i += 2
                    continue
                if s[i] == '[':
                    i = skip_bracketed(s, i)
                    continue
                i += 1
            word, braced = s[start:i], False
        out.append(('{*}' + word if expand else word, braced))
    return out


def list_words(s):
    """A Tcl list's elements (enough for an option list: braces, quotes,
    bare words, newlines as spaces)."""
    out = []
    i = 0
    s = s.replace('\n', ' ')
    while True:
        ws = words(s, i)
        out.extend(w for w, _ in ws)
        # words() stops at ';' only; an option list has none worth reading.
        nxt = s.find(';', i)
        if nxt < 0:
            break
        i = nxt + 1
    return out


# ---------------------------------------------------------------------------
# The suites' cases

TEST_AT = re.compile(r'(?m)^[ \t]*(?:::tcltest::)?test[ \t]+(?=\S)')
SET_AT = re.compile(r'(?m)^[ \t]*(?:set|variable)[ \t]+([A-Za-z_][\w:]*)[ \t]+')
IDENT = re.compile(r'(!?)\s*([A-Za-z_]\w*)')


def option_lists(text):
    """Every `set NAME {...}` / `variable NAME {...}` of a file, by offset:
    what {*}$NAME may expand to at a later `test`."""
    out = []
    for m in SET_AT.finditer(text):
        ws = words(text, m.end())
        if len(ws) != 1:
            continue
        val, braced = ws[0]
        m2 = re.match(r'\[(list|concat)\s', val) if not braced else None
        if m2:
            # [list ...] or [concat {...} [...]]: the literal words only (an
            # option list's -constraints is written out, the rest computed);
            # concat splices a braced word's contents, list keeps it one word.
            inner = words(val[1:-1].replace('\n', ' '), 0)[1:]
            keep = m2.group(1) == 'list'
            val = ' '.join('{%s}' % w if b and keep else w for w, b in inner
                           if not w.startswith(('[', '$')))
        elif not braced:
            continue
        out.append((m.start(), m.group(1).split('::')[-1], val))
    return out


def resolve(name, at, sets):
    """The last option list named NAME set before offset AT, or None."""
    best = None
    for off, n, val in sets:
        if off < at and n == name:
            best = val
    return best


def cases_of(path):
    """[(name, constraints-or-None, loop)] for one suite file: constraints the
    -constraints option's text ('' when the test has none), None when it
    could not be read (an expansion of something this reader cannot
    resolve); loop is true when the name is computed."""
    with open(path, encoding='utf-8', errors='replace') as f:
        text = f.read()
    sets = option_lists(text)
    out = []
    for m in TEST_AT.finditer(text):
        # A `test` inside a comment line is not one.
        line_start = text.rfind('\n', 0, m.start()) + 1
        if text[line_start:m.start()].lstrip().startswith('#'):
            continue
        ws = words(text, m.end())
        if len(ws) < 3:
            continue          # `test` as a word of prose, or a proc called test
        name = ws[0][0]
        args = []
        unread = False
        for w, braced in ws[2:]:
            if w.startswith('{*}$'):
                val = resolve(w[4:], m.start(), sets)
                if val is None:
                    unread = True
                    continue
                args.extend(list_words(val))
            else:
                args.append(w)
        cons = ''
        if '-constraints' in args:
            # tcltest takes the last of a repeated option ({*}$common
            # -constraints {...} overrides the common list's).
            k = len(args) - 1 - args[::-1].index('-constraints')
            cons = args[k + 1] if k + 1 < len(args) else ''
        elif len(args) >= 2 and not args[0].startswith('-'):
            # tcltest's old form: test name desc constraints body result.
            cons = args[0] if len(args) >= 3 else ''
        elif unread:
            cons = None
        out.append((name, cons, '$' in name or '[' in name))
    return out


def constraint_terms(cons):
    """{name: negated} of a -constraints value, list or expression form; the
    second value is true when the expression has an `||` (not a plain
    conjunction)."""
    terms = {}
    for neg, name in IDENT.findall(cons):
        terms[name] = bool(neg)
    return terms, '||' in cons


# ---------------------------------------------------------------------------
# Servers and their marks

def marks_of(root):
    """{mark: server} as run.tcl (and helpers.tcl) set them."""
    marks = {}
    with open(os.path.join(root, 'tests', 'run.tcl'), encoding='utf-8') as f:
        text = f.read()
    for m in re.finditer(r'foreach\s*\{name server\}\s*\{([^}]*)\}', text):
        ws = m.group(1).split()
        for k in range(0, len(ws) - 1, 2):
            marks[ws[k]] = ws[k + 1]
    helpers = os.path.join(root, SUITES, 'helpers.tcl')
    if os.path.exists(helpers):
        with open(helpers, encoding='utf-8') as f:
            for name in re.findall(r'testConstraint\s+(not[A-Z]\w*)', f.read()):
                marks.setdefault(name, name[3:].lower())
    return marks


def servers_of(root, marks):
    """[(launcher, run.tcl's name)] in launcher order: each
    tests/servers/with_<server>.sh, matched to the mark's server name it
    starts with (mongooseim runs as mongoose)."""
    names = set(marks.values())
    order = ['prosody', 'ejabberd', 'mongooseim', 'openfire']
    # with_mux.sh is a component on a server's rig (sharded.sh's MUX rig,
    # its log <server>-mux.log among the server's), not a server.
    found = [os.path.basename(p)[5:-3] for p in glob.glob(os.path.join(root, SERVERS, 'with_*.sh'))]
    found = [s for s in found if s != 'mux']
    found = sorted(found, key=lambda s: (order.index(s) if s in order else len(order), s))
    out = []
    for s in found:
        run = next((n for n in sorted(names, key=len, reverse=True) if s.startswith(n)), s)
        out.append((s, run))
    return out


def suites_of(root):
    return sorted(glob.glob(os.path.join(root, SUITES, 'test_*.tcl')))


def classify(cons, run_name, marks):
    """runs, marked, depends or unread for one case on one server."""
    if cons is None:
        return 'unread'
    terms, disjunct = constraint_terms(cons)
    mine = [m for m, s in marks.items() if s == run_name]
    for m in mine:
        if m in terms and not terms[m] and not disjunct:
            return 'marked'
    others = [t for t in terms if t != 'withServer' and t not in marks]
    # A mark negated (!notX: the case is for server X only) marks every other server.
    for t, neg in terms.items():
        if t in marks and neg and marks[t] != run_name and not disjunct:
            return 'marked'
    if others or disjunct:
        return 'depends'
    return 'runs'


def static_matrix(root):
    marks = marks_of(root)
    servers = servers_of(root, marks)
    rows = []
    dead = []
    for path in suites_of(root):
        suite = os.path.basename(path)
        cases = cases_of(path)
        cells = []
        for launcher, run in servers:
            c = {'runs': 0, 'marked': 0, 'depends': 0, 'unread': 0}
            for name, cons, _ in cases:
                c[classify(cons, run, marks)] += 1
            cells.append(c)
        for name, cons, _ in cases:
            if cons is not None and servers and all(
                    classify(cons, run, marks) == 'marked' for _, run in servers):
                dead.append((suite, name, cons))
        rows.append((suite, len(cases), cells))
    return servers, rows, dead


def rigs_markdown(root):
    servers, rows, dead = static_matrix(root)
    head = '| suite | cases | ' + ' | '.join(TITLES.get(s, s) for s, _ in servers) + ' |'
    out = ['Each cell: cases that run / are marked off this server / depend on the',
           'rig or build (and `?` for cases whose constraints this reader could not',
           'resolve).', '', head, '|---|---:|' + '---:|' * len(servers)]
    tot = [{'runs': 0, 'marked': 0, 'depends': 0, 'unread': 0} for _ in servers]
    ncases = 0

    def cell(c):
        s = '%d / %d / %d' % (c['runs'], c['marked'], c['depends'])
        return s + (' / %d?' % c['unread'] if c['unread'] else '')

    for suite, n, cells in rows:
        ncases += n
        for t, c in zip(tot, cells):
            for k in t:
                t[k] += c[k]
        out.append('| %s | %d | %s |' % (suite, n, ' | '.join(cell(c) for c in cells)))
    out.append('| **total** | **%d** | %s |' % (ncases, ' | '.join('**%s**' % cell(c) for c in tot)))
    out.append('')
    if dead:
        out.append('Dead cases, marked off every server (%d):' % len(dead))
        out.append('')
        for suite, name, cons in dead:
            out.append('- `%s` %s (`%s`)' % (suite, name, cons))
    else:
        out.append('Dead cases, marked off every server: none.')
    return '\n'.join(out) + '\n'


# ---------------------------------------------------------------------------
# One sharded.sh run's logs

SUITE_LINE = re.compile(r'^(test_\S+\.tcl)\s+(\d+) tests\s+(\d+) passed\s+(\d+) failed')
SKIP_LINE = re.compile(r'^\+\+\+\+ (\S+) SKIPPED: (.*)$')
FAIL_LINE = re.compile(r'^==== (\S+) .*FAILED\s*$')
COUNT_LINE = re.compile(r'^\t(\d+)\t(\S.*)$')


def read_logs(logdir, servers):
    """{launcher: {'suites': {suite: [total, passed, failed, skipped,
    {constraint: n}, [failed names]]}, 'rigs': n}} from DIR/<server>-<i>.log.
    The skip and failure lines a suite prints come before its line in
    run.tcl -v's output, so each is the next suite line's."""
    out = {}
    for launcher, _ in servers:
        logs = sorted(glob.glob(os.path.join(logdir, '%s-*.log' % launcher)))
        if not logs:
            continue
        suites = {}
        for log in logs:
            skips, fails, counted, counting, skipped = {}, [], {}, False, []
            with open(log, encoding='utf-8', errors='replace') as f:
                for line in f:
                    line = line.rstrip('\n')
                    # tcltest's own summary, when a suite ends in
                    # cleanupTests: the skips per constraint, which a log
                    # made without -skips has no other record of.
                    if line.startswith('Number of tests skipped for each constraint:'):
                        counting = True
                        continue
                    m = COUNT_LINE.match(line) if counting else None
                    if m:
                        counted[m.group(2)] = counted.get(m.group(2), 0) + int(m.group(1))
                        continue
                    counting = False
                    m = SKIP_LINE.match(line)
                    if m:
                        skipped.append((m.group(1), m.group(2).strip()))
                        for c in m.group(2).split():
                            # tcltest names the first unmet constraint, or the
                            # whole expression of the expression form.
                            skips[c] = skips.get(c, 0) + 1
                            break
                        continue
                    m = FAIL_LINE.match(line)
                    if m:
                        # tcltest opens and closes a failure's report with it.
                        if m.group(1) not in fails:
                            fails.append(m.group(1))
                        continue
                    m = SUITE_LINE.match(line)
                    if m:
                        t, p, fl = int(m.group(2)), int(m.group(3)), int(m.group(4))
                        suites[m.group(1)] = [t, p, fl, t - p - fl, skips or counted, fails, skipped]
                        skips, fails, counted, skipped = {}, [], {}, []
        out[launcher] = {'suites': suites, 'rigs': len(logs)}
    return out


def measured_markdown(root, logdir, stamp):
    marks = marks_of(root)
    servers = servers_of(root, marks)
    got = read_logs(logdir, servers)
    present = [(s, r) for s, r in servers if s in got]
    if not present:
        return None
    out = ['Measured %s: %s.' % (stamp, ', '.join(
        '%s %d rig%s' % (TITLES.get(s, s), got[s]['rigs'], '' if got[s]['rigs'] == 1 else 's')
        for s, _ in present)), '']
    # The README's rig table: one row per server.
    out += ['| server | passed | failed | skipped |', '|---|---:|---:|---:|']
    for s, _ in present:
        t = [0, 0, 0, 0]
        for row in got[s]['suites'].values():
            for k in range(4):
                t[k] += row[k]
        out.append('| %s | %d | %d | %d |' % (TITLES.get(s, s), t[1], t[2], t[3]))
    out.append('')
    out.append('Per suite (passed / failed / skipped), with what the skips named:')
    out.append('')
    out.append('| suite | ' + ' | '.join(TITLES.get(s, s) for s, _ in present) + ' |')
    out.append('|---|' + '---|' * len(present))
    names = sorted(set().union(*(got[s]['suites'].keys() for s, _ in present)))
    everywhere = None
    for suite in names:
        cells = []
        for s, _ in present:
            row = got[s]['suites'].get(suite)
            if row is None:
                cells.append('--')
                continue
            c = '%d / %d / %d' % (row[1], row[2], row[3])
            if row[4]:
                c += ' (%s)' % ', '.join('%s %d' % (k, v) for k, v in sorted(row[4].items()))
            cells.append(c)
        out.append('| %s | %s |' % (suite, ' | '.join(cells)))
    fails = [(s, suite, n) for s, _ in present for suite, row in sorted(got[s]['suites'].items())
             for n in row[5]]
    # Skipped on every server measured, by name (run.tcl -skips): the
    # cases no rig ran, whatever their marks say.
    names = None
    reasons = {}
    for s, _ in present:
        mine = set()
        for suite, row in got[s]['suites'].items():
            for n, why in row[6]:
                mine.add((suite, n))
                reasons.setdefault((suite, n), set()).add('%s: %s' % (TITLES.get(s, s), why))
        names = mine if names is None else names & mine
    out.append('')
    if names and len(present) > 1:
        out.append('Skipped on every rig measured (%d):' % len(names))
        out.append('')
        for suite, n in sorted(names):
            out.append('- `%s` %s (%s)' % (suite, n, '; '.join(sorted(reasons[(suite, n)]))))
    elif len(present) > 1:
        out.append('Skipped on every rig measured: none.')
    out.append('')
    if fails:
        out.append('Failed in this run:')
        out.append('')
        for s, suite, n in fails:
            out.append('- %s `%s` %s' % (TITLES.get(s, s), suite, n))
    else:
        out.append('Failed in this run: none.')
    return '\n'.join(out) + '\n'


# ---------------------------------------------------------------------------
# docs/rigs.md's sections, the stats.py way

def section(text, name):
    m = re.search(r'<!-- stats:%s -->\n(.*?)<!-- /stats:%s -->' % (name, name), text, re.S)
    return m.group(1) if m else None


def splice(text, name, body):
    rx = re.compile(r'(<!-- stats:%s -->\n)(.*?)(<!-- /stats:%s -->)' % (name, name), re.S)
    if not rx.search(text):
        return text
    body = body.rstrip('\n') + '\n'
    return rx.sub(lambda m: m.group(1) + body + m.group(3), text, count=1)


def log_stamp(logdir, root):
    """When and at what the logs were made: the newest log's date, and the
    commit in DIR/COMMIT when the run left one (sharded.sh writes it)."""
    logs = glob.glob(os.path.join(logdir, '*.log'))
    import time
    when = time.strftime('%Y-%m-%d', time.gmtime(max(os.path.getmtime(p) for p in logs))) if logs else '?'
    commit = ''
    cf = os.path.join(logdir, 'COMMIT')
    if os.path.exists(cf):
        with open(cf) as f:
            commit = f.read().strip()
    return 'on %s%s by tests/servers/sharded.sh' % (when, ' at commit `%s`' % commit if commit else '')


def update(root, logdir, check, path=None):
    path = path or os.path.join(root, DOC)
    if not os.path.exists(path):
        return 0
    with open(path, encoding='utf-8') as f:
        old = f.read()
    new = splice(old, 'rigs', rigs_markdown(root))
    if logdir:
        body = measured_markdown(root, logdir, log_stamp(logdir, root))
        if body:
            new = splice(new, 'rigs-measured', body)
    if check:
        if new != old:
            print('%s: the rig matrix is stale: run `make stats`' % path, file=sys.stderr)
            return 1
        return 0
    if new != old:
        with open(path, 'w', encoding='utf-8') as f:
            f.write(new)
    return 0


def flakes(root, dirs):
    marks = marks_of(root)
    servers = servers_of(root, marks)
    runs = [read_logs(d, servers) for d in dirs]
    out = []
    for s, _ in servers:
        seen = [r[s]['suites'] for r in runs if s in r]
        if not seen:
            continue
        failed = {}
        for k, r in enumerate(runs):
            for suite, row in (r[s]['suites'].items() if s in r else ()):
                for name in row[5]:
                    failed.setdefault((suite, name), []).append(k + 1)
        ran = len(seen)
        out.append('%s: %d run%s' % (TITLES.get(s, s), ran, '' if ran == 1 else 's'))
        for (suite, name), ks in sorted(failed.items()):
            # A run whose suite never reported (its rig never started, or
            # the suite would not load) says nothing.
            n = sum(1 for suites in seen if suite in suites)
            kind = 'FAILED every run' if len(ks) == n else 'flaky'
            out.append('  %s %s: failed in %d of the %d runs it ran in (run %s) (%s)' % (
                suite, name, len(ks), n, ', '.join(map(str, ks)), kind))
        if not failed:
            out.append('  no case failed')
    return '\n'.join(out) + '\n'


def main(argv):
    args = argv[1:]
    if args and args[0] in ('-h', '--help'):
        print(__doc__)
        return 0
    if args and args[0] == '--flakes':
        dirs, root = [], os.path.join(HERE, '..')
        it = iter(args[1:])
        for a in it:
            if a == '--root':
                root = next(it, root)
            else:
                dirs.append(a)
        sys.stdout.write(flakes(os.path.abspath(root), dirs))
        return 0
    logdir = None
    check = printing = False
    rest = []
    it = iter(args)
    for a in it:
        if a == '--logs':
            logdir = next(it, None)
        elif a == '--check':
            check = True
        elif a == '--print':
            printing = True
        else:
            rest.append(a)
    root = os.path.abspath(rest[0] if rest else os.path.join(HERE, '..'))
    if printing:
        sys.stdout.write(rigs_markdown(root))
        if logdir:
            sys.stdout.write('\n' + (measured_markdown(root, logdir, log_stamp(logdir, root)) or 'no logs\n'))
        return 0
    return update(root, logdir, check)


if __name__ == '__main__':
    sys.exit(main(sys.argv))
