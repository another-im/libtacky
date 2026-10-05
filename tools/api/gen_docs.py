"""The wire API reference for people, from schema/tacky.schema.json.

    another-tacky/docs/API.md

Plain GitHub-flavoured Markdown (no HTML): a table of contents, then every
module with its doc, scope, Tcl files and notes, each of its methods (kind,
since, hosts, internal, the arguments with their types, whether required and
their docs, the reply type, notes) and each of its events (since, dynamic,
dead, arguments, notes), then every named type (object or enum, open, values,
fields, notes, and what uses it). Every named type a method, event or field
uses links to its section. Modules, methods, events, types, fields and
arguments are sorted by name, which is also the schema's canonical order, so
the file changes only where the schema does.

The file lives in this repository, so it is written from a clone of
libtacky alone as well (no `host`: generate.outputs never skips it).
"""
import re

import schema as S

OUT = 'another-tacky/docs/API.md'
# The backend's own file, not a client's: never frozen, never skipped.
host = None

# Characters Markdown would read as markup (or as inline HTML, for `<`) in
# prose; inside code spans nothing is escaped.
# An underscore inside a word never emphasises (GFM), so only one at a
# word's edge is escaped.
_ESCAPE_RE = re.compile(r'([\\*<>\[\]|]|(?<![A-Za-z0-9])_|_(?![A-Za-z0-9]))')


def _escape(text, table=False):
    """Prose from the schema as Markdown: markup characters outside code
    spans escaped; in a table cell a `|` is escaped inside code spans too
    (GFM splits cells before it reads code spans) and newlines become
    spaces."""
    parts = re.split(r'(`[^`]*`)', text)
    out = []
    for i, part in enumerate(parts):
        if i % 2:
            out.append(part.replace('|', '\\|') if table else part)
        else:
            out.append(_ESCAPE_RE.sub(r'\\\1', part))
    s = ''.join(out)
    if table:
        s = ' '.join(s.split())
    return s


def slug(heading):
    """GitHub's anchor for a heading's text: lower case, backticks and every
    other character but letters, digits, `_`, `-` and spaces dropped, spaces
    as dashes."""
    text = heading.replace('`', '').lower()
    text = re.sub(r'[^\w\- ]', '', text)
    return text.replace(' ', '-')


def module_heading(mname):
    return 'Module `%s`' % mname


def method_heading(mname, meth):
    return '`%s.%s`' % (mname, meth)


def event_heading(mname, ev):
    return '`%s` event `%s`' % (mname, ev)


def type_heading(tname):
    return 'Type `%s`' % tname


def link(text, heading):
    return '[%s](#%s)' % (text, slug(heading))


def fmt_type(expr):
    """A type expression as Markdown: scalars as code, named types linked to
    their sections, `|` escaped (it reads the same in a table and out)."""
    return _fmt(S.parse_type(expr))


def _fmt(t):
    kind, inner = t
    if kind == 'union':
        return ' \\| '.join(_fmt(a) for a in inner)
    if kind in ('list', 'map'):
        return '`%s<`%s`>`' % (kind, _fmt(inner))
    if kind == 'scalar':
        return '`%s`' % inner
    return link('`%s`' % inner, type_heading(inner))


def _count(n, noun):
    return '%d %s%s' % (n, noun, '' if n == 1 else 's')


def _yes(flag):
    return 'yes' if flag else 'no'


def _fields_table(fields, first):
    if not fields:
        return ['No %ss.' % first.lower(), '']
    rows = ['| %s | Type | Required | Description |' % first, '|---|---|---|---|']
    for name in sorted(fields):
        f = fields[name]
        rows.append('| `%s` | %s | %s | %s |' % (
            name, fmt_type(f['type']), _yes(f.get('required')),
            _escape(f.get('doc', ''), table=True)))
    return rows + ['']


def _uses(schema):
    """{type name: [(heading, label)]}: the methods, events and types that
    name each type, in the order the file lists them."""
    uses = {n: [] for n in schema.get('types', {})}

    def note(expr, heading, label):
        for ref in S.type_refs(expr):
            if ref in uses and (heading, label) not in uses[ref]:
                uses[ref].append((heading, label))

    mods = schema['modules']
    for mname in sorted(mods):
        mod = mods[mname]
        for meth in sorted(mod.get('methods', {})):
            m = mod['methods'][meth]
            h, label = method_heading(mname, meth), '`%s.%s`' % (mname, meth)
            for a in sorted(m.get('args', {})):
                note(m['args'][a]['type'], h, label)
            if 'reply' in m:
                note(m['reply'], h, label)
        for ev in sorted(mod.get('events', {})):
            e = mod['events'][ev]
            h, label = event_heading(mname, ev), '`%s` `%s`' % (mname, ev)
            for a in sorted(e.get('args', {})):
                note(e['args'][a]['type'], h, label)
    for tname in sorted(schema.get('types', {})):
        t = schema['types'][tname]
        for f in sorted(t.get('fields', {})):
            note(t['fields'][f]['type'], type_heading(tname), '`%s`' % tname)
    return uses


def generate(schema):
    mods = schema['modules']
    types = schema.get('types', {})
    L = []
    w = L.append
    headings = []

    def heading(level, text):
        headings.append(text)
        w('#' * level + ' ' + text)
        w('')

    w('# The Tacky wire API')
    w('')
    w('Generated by `tools/api/gen_docs.py` from `schema/tacky.schema.json`; do not edit '
      '(`make gen-api` rewrites it, `make check-api` fails when it is stale). The '
      'format of the schema, the frames and the rules are in [ROBOTS.md](../ROBOTS.md); the handbook is [HANDBOOK.md](../HANDBOOK.md).')
    w('')
    w('Modules, methods, events, types, fields and arguments are sorted by name '
      '(the schema\'s canonical order). Schema version %s: %d modules, %d methods, '
      '%d events, %d types.' % ((schema.get('version', '?'),) + S.counts(schema)))
    w('')
    w('## Contents')
    headings.append('Contents')
    w('')
    w('- ' + link('Scalar types', 'Scalar types'))
    w('- ' + link('Modules', 'Modules'))
    for mname in sorted(mods):
        mod = mods[mname]
        w('  - %s: %s, %s' % (
            link('`%s`' % mname, module_heading(mname)),
            _count(len(mod.get('methods', {})), 'method'),
            _count(len(mod.get('events', {})), 'event')))
    w('- ' + link('Types', 'Types'))
    for tname in sorted(types):
        w('  - %s (%s)' % (link('`%s`' % tname, type_heading(tname)), types[tname]['kind']))
    w('')

    heading(2, 'Scalar types')
    w('| Type | Meaning |')
    w('|---|---|')
    for name, meaning in S.SCALARS.items():
        w('| `%s` | %s |' % (name, _escape(meaning, table=True)))
    w('| `list<T>` | a JSON array of T |')
    w('| `map<T>` | a JSON object with arbitrary keys, each value a T |')
    w('| `A\\|B` | either, for an argument a host sends both ways |')
    w('')
    w('A method\'s `Required: no` argument may be left out; the schema gives no '
      'defaults, so what leaving it out means is in its description.')
    w('')

    heading(2, 'Modules')
    for mname in sorted(mods):
        mod = mods[mname]
        heading(3, module_heading(mname))
        w(_escape(mod['doc']))
        w('')
        w('- Scope: `%s`' % mod['scope'])
        if mod.get('tcl'):
            w('- Tcl: %s' % ', '.join('`%s`' % p for p in mod['tcl']))
        meths = sorted(mod.get('methods', {}))
        evs = sorted(mod.get('events', {}))
        w('- Methods: %s' % (', '.join(link('`%s`' % m, method_heading(mname, m)) for m in meths)
                             or 'none'))
        w('- Events: %s' % (', '.join(link('`%s`' % e, event_heading(mname, e)) for e in evs)
                            or 'none'))
        w('')
        if mod.get('notes'):
            w('Notes: ' + _escape(mod['notes']))
            w('')
        for meth in meths:
            m = mod['methods'][meth]
            heading(4, method_heading(mname, meth))
            w(_escape(m['doc']))
            w('')
            w('- Kind: %s' % m['kind'])
            if m['kind'] == 'request':
                w('- Reply: %s' % fmt_type(m['reply']))
            w('- Since: %s' % m['since'])
            w('- Hosts: %s' % (', '.join('`%s`' % h for h in m.get('hosts', [])) or 'none'))
            if m.get('internal'):
                w('- Internal: yes (a frame can reach it, no host may call it; '
                  'left out of the bindings)')
            w('')
            L.extend(_fields_table(m.get('args', {}), 'Argument'))
            if m.get('notes'):
                w('Notes: ' + _escape(m['notes']))
                w('')
        for ev in evs:
            e = mod['events'][ev]
            heading(4, event_heading(mname, ev))
            w(_escape(e['doc']))
            w('')
            w('- Since: %s' % e['since'])
            if e.get('dynamic'):
                w('- Dynamic: yes (emitted under a computed name)')
            if e.get('dead'):
                w('- Dead: yes (a host listens for it, no Tcl emits it)')
            w('')
            L.extend(_fields_table(e.get('args', {}), 'Argument'))
            if e.get('notes'):
                w('Notes: ' + _escape(e['notes']))
                w('')

    heading(2, 'Types')
    uses = _uses(schema)
    for tname in sorted(types):
        t = types[tname]
        heading(3, type_heading(tname))
        w(_escape(t['doc']))
        w('')
        w('- Kind: %s' % t['kind'])
        if t['kind'] == 'object':
            w('- Open: %s' % ('yes (fields not listed may arrive, as strings)' if t.get('open')
                              else 'no'))
        else:
            w('- Open: %s' % ('yes (other values may arrive)' if t.get('open') else 'no'))
            w('- Values: %s' % ', '.join('`%s`' % v for v in t['values']))
        users = uses.get(tname) or []
        w('- Used by: %s' % (', '.join(link(label, h) for h, label in users) or 'nothing'))
        w('')
        if t['kind'] == 'object':
            L.extend(_fields_table(t.get('fields', {}), 'Field'))
        if t.get('notes'):
            w('Notes: ' + _escape(t['notes']))
            w('')

    slugs = [slug(h) for h in headings]
    dup = sorted({s for s in slugs if slugs.count(s) > 1})
    if dup:
        raise ValueError('gen_docs: headings share an anchor: %s' % ', '.join(dup))
    while L and L[-1] == '':
        L.pop()
    return '\n'.join(L) + '\n'
