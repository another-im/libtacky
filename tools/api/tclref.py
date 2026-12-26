"""The handbook's Tcl reference: the tacky::* packages a Tcl program, a bot
or a gateway requires directly, from their file headers.

There is no docstring convention: every package file opens with a comment
that lists its commands with their arguments and results, and that block is
the reference. PACKAGES maps each package to its files; for each one

  harvest  the file's leading comment run (`#` lines from the top, a `#!`
           line skipped; in C the leading /* ... */ block), or a README's
           section between its heading and the next `## `
  parse    the public commands, statically, with no interpreter: `proc
           ::ns::name`, `proc name` inside `namespace eval ::ns`, `namespace
           ensemble create` (the namespace, or its -command) and in C
           Tcl_CreateObjCommand's literal name or a command table's
           {"name", Proc} rows; tacky::type (snit) types and TclOO classes'
           bodies are skipped (they are the client's). Public is a last name component that starts with a
           lower-case letter (Dial, Get and Set are internal; open, start,
           send are public)

render() writes them as the handbook's "Tcl reference" part (docs.py).
check() (`api.py check`, so `make check-api`) fails when a public command
the parse finds is not named, as a word, anywhere in its package's header
text, or when a header's code line names a qualified command (`tacky::..`)
that no file of any package defines: a header line starting with an
ensemble or a namespace of commands checks its second word as the
subcommand, except for the ensembles that dispatch by `switch` (SWITCHED),
whose words are the header's own; INHERITED names are not checked.
"""
import os
import re

import api as S

# (package, directory, files, harvest). The files are parsed for commands;
# harvest is what the reference shows, in order: a file's header, or
# (README, heading) for that README section. None harvests every file's
# header, the package file first, then the files it sources. The session
# and the component keep their contract in their READMEs (the session's
# file headers describe its internals); tacky::http's is its package file's
# header, with its README's concurrency rules (the other files' headers
# describe its internals).
PACKAGES = [
    ('tacky::xmpp', 'tacky/xmpp',
     ['tacky/xmpp/xmpp.tcl', 'tacky/xmpp/base/jid.tcl', 'tacky/xmpp/base/node.tcl',
      'tacky/xmpp/base/xsearch.tcl', 'tacky/xmpp/base/number.tcl', 'tacky/xmpp/base/forms.tcl',
      'tacky/xmpp/files/share.tcl'], None),
    ('tacky::xmpp::sce', 'tacky/xmpp', ['tacky/xmpp/base/sce.tcl'], None),
    ('tacky::xmpp::otr', 'tacky/xmpp', ['tacky/xmpp/encryption/otr/otr-protocol.tcl'], None),
    ('tacky::xmpp::mtproto', 'tacky/xmpp', ['tacky/xmpp/encryption/mtproto/mtproto-protocol.tcl'], None),
    ('tacky::xmpp::matrix', 'tacky/xmpp', ['tacky/xmpp/encryption/olm/olm-protocol.tcl'], None),
    ('tacky::xmpp::ox', 'tacky/xmpp', ['tacky/xmpp/encryption/openpgp/openpgp-protocol.tcl'], None),
    ('tacky::xmpp::chatmail', 'tacky/xmpp/networks/deltachat',
     ['tacky/xmpp/networks/deltachat/mail-protocol.tcl', 'tacky/xmpp/networks/deltachat/mime.tcl',
      'tacky/xmpp/networks/deltachat/autocrypt.tcl', 'tacky/xmpp/networks/deltachat/securejoin.tcl',
      'tacky/xmpp/networks/deltachat/groups.tcl'], None),
    ('tacky::xmpp::session', 'tacky/xmpp/session',
     ['tacky/xmpp/session/session_pkg.tcl', 'tacky/xmpp/session/bind.tcl',
      'tacky/xmpp/session/console.tcl', 'tacky/xmpp/session/csi.tcl',
      'tacky/xmpp/session/fast.tcl', 'tacky/xmpp/session/liveness.tcl',
      'tacky/xmpp/session/sasl.tcl', 'tacky/xmpp/session/scram.tcl',
      'tacky/xmpp/session/session.tcl', 'tacky/xmpp/session/sm.tcl',
      'tacky/xmpp/session/stream.tcl'],
     [('tacky/xmpp/session/README.md', 'The seam')]),
    ('tacky::xmpp::component', 'tacky/xmpp/services/component',
     ['tacky/xmpp/services/component/component.tcl', 'tacky/xmpp/services/component/component-disco.tcl',
      'tacky/xmpp/services/component/component-adhoc.tcl', 'tacky/xmpp/services/component/upload.tcl'],
     ['tacky/xmpp/services/component/component.tcl',
      ('tacky/xmpp/services/component/README.md', 'Public commands'),
      ('tacky/xmpp/services/component/README.md', 'Events'),
      ('tacky/xmpp/services/component/README.md', 'Service discovery'),
      ('tacky/xmpp/services/component/README.md', 'Ad-hoc commands'),
      ('tacky/xmpp/services/component/README.md', 'Upload slots')]),
    ('tacky::xmpp::component::lease', 'tacky/xmpp/services/component',
     ['tacky/xmpp/services/component/lease.tcl'], ['tacky/xmpp/services/component/lease.tcl']),
    ('tacky::xmpp::mucservice', 'tacky/xmpp/services/mucservice',
     ['tacky/xmpp/services/mucservice/mucservice.tcl', 'tacky/xmpp/services/mucservice/occupants.tcl',
      'tacky/xmpp/services/mucservice/roommessages.tcl', 'tacky/xmpp/services/mucservice/admin.tcl',
      'tacky/xmpp/services/mucservice/room-disco.tcl', 'tacky/xmpp/services/mucservice/room-archive.tcl'],
     ['tacky/xmpp/services/mucservice/mucservice.tcl',
      ('tacky/xmpp/services/mucservice/README.md', 'The backend'),
      ('tacky/xmpp/services/mucservice/README.md', 'Notifies')]),
    ('tacky::xmpp::mucservice::mem', 'tacky/xmpp/services/mucservice',
     ['tacky/xmpp/services/mucservice/membackend.tcl'], None),
    ('tacky::http', 'tacky/http',
     ['tacky/http/http.tcl', 'tacky/http/spec.tcl', 'tacky/http/url.tcl',
      'tacky/http/transfer.tcl', 'tacky/http/connect.tcl', 'tacky/http/request.tcl',
      'tacky/http/response.tcl', 'tacky/http/receive.tcl', 'tacky/http/redirect.tcl',
      'tacky/http/verbs.tcl'],
     ['tacky/http/http.tcl', ('tacky/http/README.md', 'Concurrency')]),
    ('tacky::core::storage', 'tacky/core', ['tacky/core/storage.tcl'], None),
    ('tacky::core::keyring', 'tacky/core', ['tacky/core/keyring.tcl'], None),
    ('tacky::core::build', 'tacky/core', ['tacky/core/build.tcl'], None),
    ('tacky::core::clock', 'tacky/core', ['tacky/core/clock.tcl'], None),
    ('tacky::core::child', 'tacky/core', ['tacky/core/child.tcl'], None),
    ('tacky::core::zip', 'tacky/core', ['tacky/core/zip.tcl'], None),
    ('tacky::media', 'tacky/media', ['tacky/media/media.tcl'], None),
    ('tacky::media::native', 'tacky/media', ['tacky/media/media_native.tcl'], None),
    ('tacky::media::host', 'tacky/media', ['tacky/media/media_host.tcl'], None),
    ('tacky::media::remote', 'tacky/media', ['tacky/media/media_remote.tcl'], None),
    ('tacky::media::e2ee', 'tacky/media', ['tacky/media/media_e2ee.tcl'], None),
    ('tacky::core::wire', 'tacky/core', ['tacky/core/wire.tcl'], None),
    ('tacky::driver', 'tests/driver', ['tests/driver/driver.tcl'], None),
    ('tacky::core', 'ext/core',
     ['ext/core/core.c', 'ext/core/json.c', 'ext/core/net.c', 'ext/core/tls.c',
      'ext/core/ws.c', 'ext/core/xml.c', 'ext/core/keyring.c'], None),
    ('tacky::crypto', 'ext/crypto', ['ext/crypto/crypto.c'], None),
    ('tacky::otr', 'ext/otr', ['ext/otr/otr.c'], None),
    ('tacky::openpgp', 'ext/openpgp', ['ext/openpgp/openpgp.c'], None),
    ('tacky::mtproto', 'ext/mtproto', ['ext/mtproto/mtproto.c'], None),
    ('tacky::omemo', 'ext/omemo', ['ext/omemo/omemo.c'], None),
    ('tacky::media::rtc', 'ext/media', ['ext/media/media.c'], None),
    ('tacky::media::view', 'ext/media', ['ext/media/view.c'], None),
]

# The stock package, built from SQLCipher's amalgamation: one line, no parse.
STOCK = [
    ('sqlite3', 'ext/sqlite3',
     'The stock SQLite Tcl package, built over SQLCipher (the store\'s encryption): '
     'its commands are SQLite\'s, documented at https://sqlite.org/tclsqlite.html.'),
]

# Ensembles that dispatch their subcommands with `switch -- $cmd` in one
# proc: the header's words after them are not checked against the parse.
SWITCHED = {'::jid', '::xsearch'}

# Names a header may mention that no proc defines: snit objects made at load
# time (wire.tcl's shared converter).
INHERITED = {'::tacky::core::wire::jsonify'}


def _read(rel):
    with open(os.path.join(S.ROOT, rel), encoding='utf-8') as f:
        return f.read()


# -- harvest ---------------------------------------------------------------------

def header(rel):
    """The leading comment of a file, as plain text lines."""
    text = _read(rel)
    out = []
    if rel.endswith(('.c', '.h')):
        m = re.match(r'\s*/\*(.*?)\*/', text, re.S)
        if not m:
            return []
        for line in m.group(1).split('\n'):
            out.append(re.sub(r'^\s*\*( |$)', '', line).rstrip())
    else:
        for i, line in enumerate(text.split('\n')):
            if i == 0 and line.startswith('#!'):
                continue
            if not line.startswith('#'):
                break
            out.append(re.sub(r'^#( |$)', '', line).rstrip())
    while out and not out[0].strip():
        out.pop(0)
    while out and not out[-1].strip():
        out.pop()
    return out


def section(rel, prefix):
    """A README's `## prefix...` section, without its heading, as Markdown
    lines, its own sub-headings demoted under the handbook's levels."""
    lines = _read(rel).split('\n')
    out, inside = [], False
    for line in lines:
        if line.startswith('## '):
            if inside:
                break
            inside = line[3:].startswith(prefix)
            continue
        if inside:
            out.append(re.sub(r'^(#+) ', lambda m: '#' * min(len(m.group(1)) + 1, 6) + ' ', line)
                       if line.startswith('###') else line)
    if not inside and not out:
        raise S.SchemaError('%s: no `## %s` section' % (rel, prefix))
    while out and not out[0].strip():
        out.pop(0)
    while out and not out[-1].strip():
        out.pop()
    return out


# -- parse --------------------------------------------------------------------------

_NS_EVAL = re.compile(r'^\s*namespace\s+eval\s+(\S+)\s+\{')
_PROC = re.compile(r'^\s*proc\s+(\S+)\s+')
_SNIT = re.compile(r'^\s*(?:(?:::)?snit::(?:type|widget|widgetadaptor|typeadaptor)|(?:::)?tacky::type'
                   r'|(?:::)?oo::(?:class|singleton|abstract|configurable)\s+create)\s+\S+\s+\{')
_ENSEMBLE = re.compile(r'namespace\s+ensemble\s+create(.*)')


def _resolve(ns, name):
    if name.startswith('::'):
        return name
    return (ns.rstrip(':') if ns != '::' else '') + '::' + name


def _braces(line):
    depth = 0
    i = 0
    while i < len(line):
        c = line[i]
        if c == '\\':
            i += 2
            continue
        if c == '{':
            depth += 1
        elif c == '}':
            depth -= 1
        i += 1
    return depth


def tcl_commands(rel):
    """{full name: kind} of the commands a Tcl file defines."""
    found = {}
    stack = []  # (namespace or None for a snit body, depth inside it)
    depth = 0
    for line in re.sub(r'\\\n\s*', ' ', _read(rel)).split('\n'):
        if line.lstrip().startswith('#'):
            continue
        ns = '::'
        snit = False
        for name, _ in stack:
            if name is None:
                snit = True
            else:
                ns = name
        m = _NS_EVAL.match(line)
        if m and not snit:
            stack.append((_resolve(ns, m.group(1)), depth + 1))
        elif _SNIT.match(line):
            stack.append((None, depth + 1))
        m = _PROC.match(line)
        if m and not snit and not m.group(1).startswith(('$', '[')):
            found[_resolve(ns, m.group(1))] = 'proc'
        m = _ENSEMBLE.search(line)
        if m and not snit:
            # `namespace eval ::X [list namespace ensemble create ..]` makes
            # it in ::X; a -map ensemble's words are not procs of its own.
            em = re.search(r'namespace\s+eval\s+(\S+)\s+\[list\s+namespace\s+ensemble', line)
            where = _resolve(ns, em.group(1)) if em else ns
            kind = 'map' if re.search(r'-map\b', m.group(1)) else 'ensemble'
            cm = re.search(r'-command\s+(\S+)', m.group(1))
            if cm and not cm.group(1).startswith(('$', '[')):
                found[_resolve(where, cm.group(1))] = kind
            elif not cm:
                found[where] = kind
        depth += _braces(line)
        while stack and depth < stack[-1][1]:
            stack.pop()
    return found


def c_commands(rel):
    text = _read(rel)
    text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
    m = re.search(r'#define\s+NS\s+"([^"]*)"', text)
    prefix = m.group(1) if m else ''
    found = {}
    for m in re.finditer(r'Tcl_CreateObjCommand2?\(\s*\w+\s*,\s*"([^"]+)"', text):
        found[m.group(1)] = 'command'
    for m in re.finditer(r'\{\s*"((?:::)?[A-Za-z][\w:-]*)"\s*,\s*[A-Za-z_]\w*\s*\}', text):
        name = m.group(1)
        found[name if name.startswith('::') else prefix + name] = 'command'
    for m in re.finditer(r'namespace eval (::[\w:]+) \{[^"]*?namespace ensemble create', text):
        found[m.group(1)] = 'ensemble'
    return {('::' + n.lstrip(':')): k for n, k in found.items()}


def commands(rel):
    return c_commands(rel) if rel.endswith('.c') else tcl_commands(rel)


def last(name):
    return name.rsplit('::', 1)[-1]


def is_public(name):
    return re.match(r'[a-z]', last(name)) is not None


def packages():
    """[{package, directory, sources: [(label, lines, is_markdown)],
    commands: {full: (kind, file)}}] in PACKAGES order."""
    out = []
    for pkg, d, files, harvest in PACKAGES:
        cmds, sources = {}, []
        for rel in files:
            for name, kind in commands(rel).items():
                cmds.setdefault(name, (kind, rel))
        for item in files if harvest is None else harvest:
            if isinstance(item, tuple):
                rel, prefix = item
                sources.append(('%s, %s' % (rel, prefix), section(rel, prefix), True))
            else:
                sources.append((item, header(item), False))
        out.append({'package': pkg, 'directory': d, 'sources': sources, 'commands': cmds})
    return out


# -- check ---------------------------------------------------------------------------

def _word(name):
    return re.compile(r'(?<![\w-])%s(?![\w-])' % re.escape(name))


def _code_lines(lines, markdown):
    """The lines of a header that are code: indented by two or more spaces
    (four in a README, whose prose lists indent by two)."""
    want = 4 if markdown else 2
    return [l for l in lines if len(l) - len(l.lstrip(' ')) >= want and l.strip()]


def _documented(words, every, namespaces, packages):
    """None when a header's code line names a command that exists (or is
    not a command line at all), else the name it got stuck at. The first
    word is followed through namespaces and export ensembles by the words
    after it; a -map or `switch` ensemble's words are its header's own."""
    w0 = words[0]
    if not re.match(r'^(::)?tacky::[\w:-]*[\w-]$', w0):
        return None
    name, i = '::' + w0.lstrip(':'), 1
    if name in packages and name not in every:
        return None  # the package itself, named in a table of the layers
    while True:
        if name in INHERITED or name in SWITCHED:
            return None
        more = i < len(words) and re.match(r'^[a-z][\w-]*$', words[i])
        if name in every:
            if every[name][0] == 'ensemble' and more:
                name, i = name + '::' + words[i], i + 1
                continue
            return None
        if name in namespaces and more:
            name, i = name + '::' + words[i], i + 1
            continue
        return name.lstrip(':').replace('::', ' ', 0)


def check():
    errs = []
    pkgs = packages()
    every = {}
    for p in pkgs:
        for name, (kind, rel) in p['commands'].items():
            every.setdefault(name, (kind, rel))
    namespaces = set()
    for n in every:
        parts = n.split('::')
        for i in range(2, len(parts)):
            namespaces.add('::'.join(parts[:i]))
    names = {'::' + p['package'] for p in pkgs}
    for p in pkgs:
        text = '\n'.join(l for _, lines, _ in p['sources'] for l in lines)
        for name, (kind, rel) in sorted(p['commands'].items()):
            if not is_public(name):
                continue
            if not _word(last(name)).search(text):
                errs.append('%s: %s, a public command of %s, is missing from the file header; '
                            'add its line (signature, -> result, meaning) to the header of %s'
                            % (rel, name, p['package'], rel))
        for label, lines, md in p['sources']:
            for line in _code_lines(lines, md):
                bad = _documented(line.split(), every, namespaces, names)
                if bad:
                    errs.append('%s: the header names %s, which no file defines; fix the name or '
                                'remove the line' % (label, bad))
    return errs


# -- render ---------------------------------------------------------------------------

def _blocks(lines, markdown):
    """[('p', text) | ('code', [lines]) | ('md', [lines])]"""
    if markdown:
        return [('md', lines)]
    out, para, code = [], [], []

    def flush():
        if para:
            out.append(('p', ' '.join(para)))
            para.clear()
        if code:
            out.append(('code', list(code)))
            code.clear()
    def indented(line):
        return len(line) - len(line.lstrip(' ')) >= 2
    for i, line in enumerate(lines):
        if not line.strip():
            following = next((l for l in lines[i + 1:] if l.strip()), '')
            if code and indented(following):
                code.append('')  # a blank inside one indented block
            else:
                flush()
        elif indented(line):
            if para:
                out.append(('p', ' '.join(para)))
                para.clear()
            code.append(line)
        else:
            if code:
                out.append(('code', list(code)))
                code.clear()
            if para and para[-1].endswith('/'):
                para[-1] += line.strip()  # a path or a word/word wrapped at its slash
            else:
                para.append(line.strip())
    flush()
    return out


def heading(p):
    return '%s (%s)' % (p['package'], p['directory'])


def headings():
    return [heading(p) for p in packages()] + ['%s (%s)' % (n, d) for n, d, _ in STOCK]


def render(escape):
    L = []
    w = L.append
    w('# Tcl reference')
    w('')
    w('The Tcl packages a program requires directly (a bot, a gateway, a component), '
      'generated from each package\'s file headers by `make handbook`; `make check-api` '
      'fails when a public command is missing from its header. Out of scope: the client '
      '(`tacky::xmpp::client`), whose API is the wire reference above.')
    w('')
    for p in packages():
        w('## ' + heading(p))
        w('')
        many = len(p['sources']) > 1
        for label, lines, md in p['sources']:
            if many:
                w('### ' + (label.rsplit('/', 1)[-1] if not md
                            else 'README: ' + label.split(', ', 1)[1]))
                w('')
            for kind, body in _blocks(lines, md):
                if kind == 'p':
                    w(escape(body))
                elif kind == 'code':
                    w('```')
                    L.extend(body)
                    w('```')
                else:
                    L.extend(body)
                w('')
        public = sorted(n.lstrip(':') for n in p['commands'] if is_public(n))
        if public:
            w('Commands: ' + ', '.join('`%s`' % n for n in public))
            w('')
    for name, d, line in STOCK:
        w('## %s (%s)' % (name, d))
        w('')
        w(escape(line))
        w('')
    return L
