"""The handbook, from schema/tacky.schema.json and the prose under docs/.

Generated but committed: `make handbook` (`tools/api/api.py handbook`)
writes it to HANDBOOK.md at the repository root, which the README links.

In order: a contents list; "Using the backend" (docs/using.md); the
"Reference", one section per module with its methods and events as
signature lines

    module method {arg: type, arg?: type} -> reply     (a request)
    module method {arg: type}                          (a notify)

and the named types it uses, then docs/modules/<module>.md if present;
"Guides", docs/guides/*.md by file name; the "Tcl reference", the tacky::*
packages' file headers (tclref.py); then the PARTS below. Modules come in
docs/order's order first, the rest by name.
"""
import os
import re

import api as S
import tclref

OUT = 'HANDBOOK.md'

FRAGMENTS = os.path.join(S.ROOT, 'docs')

# The hand-written parts after the guides: (title, file under docs/), each
# file's `## ` headings its sections. Missing files are left out.
PARTS = [('Supported features', 'features.md'), ('Building and testing', 'building.md'), ('Debugging', 'debugging.md'), ('Hacking', 'hacking.md')]

# The signature block's layout: the arrow column, and where a line wraps.
ARROW_COL = 60
WIDTH = 96

_ESCAPE_RE = re.compile(r'([\\*<>\[\]|]|(?<![A-Za-z0-9])_|_(?![A-Za-z0-9]))')


def _escape(text):
    """Prose from the schema as Markdown: markup characters escaped outside
    code spans (the docs use backticks freely; those stay)."""
    out = []
    for i, part in enumerate(text.split('`')):
        out.append(part if i % 2 else _ESCAPE_RE.sub(r'\\\1', part))
    return '`'.join(out)


def slug(heading):
    s = heading.lower()
    s = re.sub(r'[^\w\s-]', '', s)
    return re.sub(r'\s+', '-', s.strip())


def fmt_type(expr):
    return _fmt(S.parse_type(expr))


def _fmt(t):
    kind, inner = t
    if kind == 'union':
        return '|'.join(_fmt(a) for a in inner)
    if kind == 'list':
        return '[%s]' % _fmt(inner)
    if kind == 'map':
        return '{string: %s}' % _fmt(inner)
    return inner


def _args(args):
    """{name: type, name?: type}: required first, each group by name."""
    items = sorted(args.items(), key=lambda kv: (not kv[1].get('required'), kv[0]))
    return ['%s%s: %s' % (n, '' if a.get('required') else '?', fmt_type(a['type'])) for n, a in items]


def _wrap(head, items, tail):
    """`head {items} tail`, the items wrapped at WIDTH and continued under
    the opening brace, the tail on the last line at ARROW_COL when it fits."""
    open_ = head + ' {'
    indent = ' ' * len(open_)
    lines, cur = [], open_
    for i, it in enumerate(items):
        piece = it + (', ' if i < len(items) - 1 else '')
        if cur != open_ and not cur.endswith('{') and len(cur) + len(piece.rstrip()) > WIDTH:
            lines.append(cur.rstrip())
            cur = indent + piece
        else:
            cur += piece
    cur += '}'
    if tail:
        pad = max(ARROW_COL - len(cur), 1) if len(lines) == 0 else 3
        cur += ' ' * pad + tail
    lines.append(cur)
    return lines


def method_lines(mname, name, meth):
    tail = '-> ' + fmt_type(meth['reply']) if meth.get('kind') == 'request' and meth.get('reply') else ''
    return _wrap('%s %s' % (mname, name), _args(meth.get('args', {})), tail)


def event_lines(mname, name, ev):
    tail = ''
    if ev.get('dead'):
        tail = 'reserved, not emitted yet'
    elif ev.get('dynamic'):
        tail = 'dynamic'
    return _wrap('%s <%s>' % (mname, name), _args(ev.get('args', {})), tail)


def type_lines(tname, t):
    if t['kind'] == 'enum':
        return ['%s = %s' % (tname, ' | '.join('"%s"' % v for v in t.get('values', [])))]
    fields = t.get('fields', {})
    items = _args(fields)
    if t.get('open'):
        items.append('...')
    return _wrap(tname + ' =', items, '')


def _module_types(mod, types):
    """The named types a module's methods and events reach, directly and
    through other named types, in first-use order."""
    seen, order = set(), []

    def take(expr):
        for r in S.type_refs(expr):
            if r in types and r not in seen:
                seen.add(r)
                order.append(r)
                for f in types[r].get('fields', {}).values():
                    take(f['type'])
    for meth in sorted(mod.get('methods', {}).items()):
        for a in sorted(meth[1].get('args', {}).values(), key=lambda a: a['type']):
            take(a['type'])
        if meth[1].get('reply'):
            take(meth[1]['reply'])
    for ev in sorted(mod.get('events', {}).items()):
        for a in sorted(ev[1].get('args', {}).values(), key=lambda a: a['type']):
            take(a['type'])
    return order


def _fragment(*parts):
    path = os.path.join(FRAGMENTS, *parts)
    if not os.path.exists(path):
        return ''
    with open(path, encoding='utf-8') as f:
        return f.read().strip('\n')


def _module_order(mods):
    listed = [l.strip() for l in _fragment('order').splitlines() if l.strip() and not l.startswith('#')]
    listed = [m for m in listed if m in mods]
    return listed + [m for m in sorted(mods) if m not in listed]


def _guides():
    """[(title, body)] from docs/guides/*.md: the body's first `## `
    heading is the title and is left in place."""
    d = os.path.join(FRAGMENTS, 'guides')
    out = []
    if not os.path.isdir(d):
        return out
    for name in sorted(os.listdir(d)):
        if not name.endswith('.md'):
            continue
        body = _fragment('guides', name)
        m = re.match(r'##\s+(.+)', body)
        if not m:
            raise S.SchemaError('docs/guides/%s does not start with a `## Title` heading' % name)
        out.append((m.group(1).strip(), body))
    return out


# Where a module's doc describes its settings one after another: a sentence
# that opens with the key (or two), its values in brackets.
_SETTING = re.compile(r'(?<=[.):]) (?=`\w+`(?: and `\w+`)?,? \()')


def _doc_lines(mod):
    """A module's doc: the paragraph as it is, but one bullet per setting
    where it has settings."""
    if not mod.get('settings'):
        return [_escape(mod['doc'])]
    first, *rest = _SETTING.split(mod['doc'])
    return [_escape(first), ''] + ['- ' + _escape(p) for p in rest] if rest else [_escape(first)]


def generate(schema):
    mods = schema['modules']
    types = schema.get('types', {})
    order = _module_order(mods)
    guides = _guides()
    L = []
    w = L.append

    w('# The libtacky handbook')
    w('')
    w('Generated from `schema/tacky.schema.json` and `docs/` by `make handbook`. Do not edit.')
    w('')
    w('libtacky is a headless XMPP client: a host drives it with requests and gets back '
      'replies and events. Schema version %s: %d modules, %d methods, %d events, %d types.'
      % ((schema.get('version', '?'),) + S.counts(schema)))
    w('')
    w('## Contents')
    w('')
    using = _fragment('using.md')
    using_heads = re.findall(r'^##\s+(.+)$', using, re.M)
    w('- [Using the backend](#using-the-backend)')
    for h in using_heads:
        w('  - [%s](#%s)' % (h, slug(h)))
    w('- [Reference](#reference)')
    for m in order:
        w('  - [%s](#%s)' % (m, slug(m)))
    if guides:
        w('- [Guides](#guides)')
        for title, _ in guides:
            w('  - [%s](#%s)' % (title, slug(title)))
    w('- [Tcl reference](#tcl-reference)')
    for h in tclref.headings():
        w('  - [%s](#%s)' % (h, slug(h)))
    for title, name in PARTS:
        body = _fragment(name)
        if body:
            w('- [%s](#%s)' % (title, slug(title)))
            for h in re.findall(r'^##\s+(.+)$', body, re.M):
                w('  - [%s](#%s)' % (h, slug(h)))
    w('')

    w('# Using the backend')
    w('')
    if using:
        w(using)
    else:
        w('*docs/using.md is not written yet.*')
    w('')

    w('# Reference')
    w('')
    w('How to read the signatures:')
    w('')
    w('- `account list` is a method; `account <Added>` is an event.')
    w('- `-> type` marks a request and its reply. A notify has no arrow and never replies.')
    w('- `arg?` is optional.')
    w('- `[T]` is a list, `{string: T}` a map, `A|B` either.')
    w('- `jid` is a bare JID unless the doc says full. Every `jid` and `list<jid>` argument is normalised on entry as RFC 7622 compares JIDs: the localpart and the domain lowercased, a resource (and a room\'s `?join`) as given; accounts and chats are stored and emitted in that one spelling, so `account list` is the source of truth for an account\'s JID. `base64` is bytes.')
    w('- A named type is spelled out under the first module that uses it.')
    w('')
    shown = set()
    for mname in order:
        mod = mods[mname]
        w('## %s' % mname)
        w('')
        L.extend(_doc_lines(mod))
        w('')
        meths = sorted(mod.get('methods', {}).items())
        public = [(n, m) for n, m in meths if not m.get('internal')]
        internal = [(n, m) for n, m in meths if m.get('internal')]
        if public:
            for n, m in public:
                for line in method_lines(mname, n, m):
                    w('    ' + line)
            w('')
        tnames = [t for t in _module_types(mod, types) if t not in shown]
        if tnames:
            for t in tnames:
                shown.add(t)
                for line in type_lines(t, types[t]):
                    w('    ' + line)
            w('')
        if mod.get('notes'):
            w(_escape(mod['notes']))
            w('')
        if mod.get('settings'):
            w('The typed keys (`setting set` refuses a value outside its type and bounds; '
              'read-only: a raw editor shows but never writes it; secret: it shows only whether it is set):')
            w('')
            w('| key | scope | type | default | since | |')
            w('|---|---|---|---|---|---|')
            for key, st in sorted(mod['settings'].items()):
                kind = st['type']
                if kind == 'int':
                    kind = 'int %d..%d' % (st['min'], st['max'])
                elif kind == 'enum':
                    kind = ' / '.join('`%s`' % v for v in st['values'])
                flags = [f for f, on in (('read-only', st.get('readonly_raw')), ('secret', st.get('secret'))) if on]
                w('| `%s` | %s | %s | %s | %s | %s |' % (
                    key, st['scope'], kind, '`%s`' % st['default'] if st['default'] else 'unset',
                    st.get('since', ''), _escape(' '.join(['**%s**' % f for f in flags] + [st['doc']]))))
            w('')
        if public:
            for n, m in public:
                doc = m.get('doc', '')
                if m.get('notes'):
                    doc = (doc + ' ' + m['notes']).strip()
                w('- `%s`: %s' % (n, _escape(doc)))
            w('')
        if internal:
            w('Internal, the modules\' own plumbing rather than an API: %s.'
              % ', '.join('`%s`' % n for n, _ in internal))
            w('')
        for t in tnames:
            td = types[t]
            doc = td.get('doc', '')
            if td.get('notes'):
                doc = (doc + ' ' + td['notes']).strip()
            fields = td.get('fields', {})
            field_docs = ['`%s`: %s' % (f, _escape(fields[f]['doc'])) for f in sorted(fields) if fields[f].get('doc')]
            if doc or field_docs:
                w('`%s`: %s%s' % (t, _escape(doc), (' ' + ' '.join(field_docs)) if field_docs else ''))
                w('')
        evs = sorted(mod.get('events', {}).items())
        if evs:
            w('Events:')
            w('')
            for n, ev in evs:
                for line in event_lines(mname, n, ev):
                    w('    ' + line)
            w('')
            for n, ev in evs:
                doc = ev.get('doc', '')
                if ev.get('notes'):
                    doc = (doc + ' ' + ev['notes']).strip()
                w('- `<%s>`: %s' % (n, _escape(doc)))
            w('')
        prose = _fragment('modules', mname + '.md')
        if prose:
            w(prose)
            w('')

    if guides:
        w('# Guides')
        w('')
        for _, body in guides:
            w(body.replace('](../', '](docs/'))  # HANDBOOK.md is at the root
            w('')
    L.extend(tclref.render(_escape))
    for title, name in PARTS:
        body = _fragment(name)
        if body:
            w('# ' + title)
            w('')
            w(body)
            w('')
    return '\n'.join(L).rstrip('\n') + '\n'
