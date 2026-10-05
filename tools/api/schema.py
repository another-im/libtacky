"""Load, validate and write schema/tacky.schema.json (docs/ROBOTS.md, the wire contract).

    python3 tools/api/schema.py            validate; print the counts
    python3 tools/api/schema.py --format   rewrite the file in canonical form

The canonical form is what `check.py` compares the file against: modules,
methods, events, types and their fields sorted by name, two-space indent, and
each argument, field and host list on one line, so a new method is a few lines
in one place and a diff reads as one.
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
# This repository's root: the API is the backend's (ARCHITECTURE.md §9.2 in
# the superproject), so the schema and these tools live in libtacky, and a
# client runs them from its nested checkout (`tacky/tools/api/generate.py
# --client anotherim-js=.`).
ROOT = os.path.dirname(os.path.dirname(HERE))
TACKY = ROOT
SCHEMA_PATH = os.path.join(ROOT, 'schema', 'tacky.schema.json')

# Where the clients are. The generators' OUT paths and the host scanners name
# a checkout by its repository name (anotherim-js/..., anotherim-swift/...,
# another-tacky/... for this one); `configure` says where each is: a
# --client NAME=DIR given outright, else NAME under the --workspace directory
# (the old superproject layout, or any directory holding the clients side by
# side), else nowhere -- a client that is not there is not scanned, not
# compared and not generated for, silently, which is what a clean clone of
# this repository alone has.
CLIENT_NAMES = ('anotherim-js', 'anotherim-swift', 'anotherim-desktop')
WORKSPACE = None
CLIENTS = {}


def default_workspace():
    """The directory beside this checkout when it holds a client (the
    workspace layout: the backend is one of its checkouts), else None."""
    parent = os.path.dirname(ROOT)
    if any(os.path.isdir(os.path.join(parent, n)) for n in CLIENT_NAMES):
        return parent
    return None


def configure(workspace=None, clients=()):
    global WORKSPACE
    WORKSPACE = os.path.abspath(workspace) if workspace else None
    for spec in clients:
        name, sep, path = spec.partition('=')
        if not sep or not path:
            raise SystemExit('--client wants NAME=DIR, got %r' % spec)
        CLIENTS[name] = os.path.abspath(path)


def where(name):
    """The directory of the checkout called `name`; a path that does not
    exist when there is none."""
    if name == 'another-tacky':
        return ROOT
    if name in CLIENTS:
        return CLIENTS[name]
    if WORKSPACE:
        return os.path.join(WORKSPACE, name)
    return os.path.join(ROOT, '.no-checkout', name)


def display(path):
    """A path as the findings print it: relative to the working directory."""
    return os.path.relpath(path)


def resolve(rel):
    """A workspace-relative path (`anotherim-js/ui/...`) on disk."""
    head, _sep, rest = rel.partition('/')
    return os.path.join(where(head), rest) if rest else where(head)

SCALARS = {
    'string': 'text',
    'int': 'an integer (JSON number)',
    'double': 'a floating-point number',
    'bool': 'true/false in a reply or event; 0/1 is what hosts send as an argument',
    'jid': 'a JID as a string (bare unless the doc says full)',
    'timestamp_us': "microseconds since the epoch: Tacky's message stamp and a row's key",
    'timestamp_ms': 'milliseconds since the epoch',
    'timestamp_s': 'seconds since the epoch',
    'base64': 'bytes, base64 on the wire',
    'dict': 'an object whose fields are not described (every value a string)',
    'any': 'whatever the method returns; not described',
}
HOSTS = ('desktop', 'desktop-android', 'swift', 'web', 'web-android')
# Hosts the user postponed (2026-09-29: "we skip qt and gtk clients for now"):
# their sources are not scanned and their `hosts` entries are not compared,
# so a frozen client cannot block the check; `check.py --all-hosts` scans
# them anyway.
FROZEN_HOSTS = ('desktop', 'desktop-android')
KINDS = ('notify', 'request')
SCOPES = ('process', 'account', 'mixed')
NAME_RE = re.compile(r'^[a-z][A-Za-z0-9_]*$')
# Methods are snake_case: lower-case words joined by single underscores.
METHOD_RE = re.compile(r'^[a-z][a-z0-9]*(?:_[a-z0-9]+)*$')
EVENT_RE = re.compile(r'^[A-Z][A-Za-z0-9]*$')
TYPE_NAME_RE = re.compile(r'^[A-Z][A-Za-z0-9]*$')
VERSION_RE = re.compile(r'^\d+\.\d+\.\d+(-[a-z0-9.]+)?$')

METHOD_KEYS = {'kind', 'doc', 'since', 'args', 'reply', 'hosts', 'notes', 'internal'}
EVENT_KEYS = {'doc', 'since', 'args', 'notes', 'dynamic', 'dead'}
ARG_KEYS = {'type', 'required', 'doc'}
MODULE_KEYS = {'doc', 'scope', 'tcl', 'methods', 'events', 'notes'}
TYPE_KEYS = {'doc', 'kind', 'fields', 'values', 'open', 'notes'}


class SchemaError(Exception):
    pass


def _split_union(expr):
    parts, depth, cur = [], 0, ''
    for ch in expr:
        depth += (ch == '<') - (ch == '>')
        if ch == '|' and depth == 0:
            parts.append(cur)
            cur = ''
        else:
            cur += ch
    parts.append(cur)
    return [p.strip() for p in parts]


def parse_type(expr):
    """'list<map<Message>>' -> ('list', ('map', ('named', 'Message')));
    'int|string' -> ('union', [...]), for an argument a host may send either way."""
    expr = expr.strip()
    alts = _split_union(expr)
    if len(alts) > 1:
        return ('union', [parse_type(a) for a in alts])
    m = re.fullmatch(r'(list|map)<(.+)>', expr)
    if m:
        return (m.group(1), parse_type(m.group(2)))
    if expr in SCALARS:
        return ('scalar', expr)
    if TYPE_NAME_RE.match(expr):
        return ('named', expr)
    raise SchemaError('not a type expression: %r' % expr)


def type_refs(expr):
    return _refs(parse_type(expr))


def _refs(t):
    if t[0] == 'union':
        return [r for a in t[1] for r in _refs(a)]
    if t[0] in ('list', 'map'):
        return _refs(t[1])
    return [t[1]] if t[0] == 'named' else []


def load(path=SCHEMA_PATH):
    with open(path, encoding='utf-8') as f:
        return json.load(f)


def validate(schema):
    """-> list of problems (empty when the schema is well formed)."""
    errs = []
    types = schema.get('types', {})
    mods = schema.get('modules', {})

    def check_type(where, expr):
        try:
            for ref in type_refs(expr):
                if ref not in types:
                    errs.append('%s: unknown type %s' % (where, ref))
        except SchemaError as e:
            errs.append('%s: %s' % (where, e))

    def check_fields(where, fields, need_doc):
        if not isinstance(fields, dict):
            errs.append('%s: args/fields must be an object' % where)
            return
        for name, f in fields.items():
            w = '%s.%s' % (where, name)
            if not re.match(r'^[A-Za-z_][A-Za-z0-9_-]*$', name):
                errs.append('%s: bad name' % w)
            if not isinstance(f, dict) or 'type' not in f:
                errs.append('%s: needs a type' % w)
                continue
            extra = set(f) - ARG_KEYS
            if extra:
                errs.append('%s: unknown keys %s' % (w, sorted(extra)))
            check_type(w, f['type'])
            if need_doc and not f.get('doc'):
                errs.append('%s: needs a doc sentence' % w)
            if 'required' in f and not isinstance(f['required'], bool):
                errs.append('%s: required is true or false' % w)

    for tname, t in types.items():
        w = 'types.%s' % tname
        if not TYPE_NAME_RE.match(tname):
            errs.append('%s: a type name is PascalCase' % w)
        if tname in SCALARS:
            errs.append('%s: shadows a scalar' % w)
        extra = set(t) - TYPE_KEYS
        if extra:
            errs.append('%s: unknown keys %s' % (w, sorted(extra)))
        if not t.get('doc'):
            errs.append('%s: needs a doc' % w)
        if t.get('kind') == 'object':
            check_fields(w, t.get('fields', {}), False)
        elif t.get('kind') == 'enum':
            vals = t.get('values')
            if not vals or not all(isinstance(v, str) for v in vals):
                errs.append('%s: an enum needs string values' % w)
            elif len(set(vals)) != len(vals):
                errs.append('%s: duplicate enum values' % w)
        else:
            errs.append('%s: kind is object or enum' % w)

    seen = set()
    for mname, mod in mods.items():
        w = 'modules.%s' % mname
        if not NAME_RE.match(mname):
            errs.append('%s: bad module name' % w)
        extra = set(mod) - MODULE_KEYS
        if extra:
            errs.append('%s: unknown keys %s' % (w, sorted(extra)))
        if not mod.get('doc'):
            errs.append('%s: needs a doc' % w)
        if mod.get('scope') not in SCOPES:
            errs.append('%s: scope is one of %s' % (w, '/'.join(SCOPES)))
        for meth, m in mod.get('methods', {}).items():
            mw = '%s.%s' % (mname, meth)
            if (mname, meth) in seen:
                errs.append('%s: duplicate method' % mw)
            seen.add((mname, meth))
            if not METHOD_RE.match(meth):
                errs.append('%s: a method name is snake_case' % mw)
            extra = set(m) - METHOD_KEYS
            if extra:
                errs.append('%s: unknown keys %s' % (mw, sorted(extra)))
            if m.get('kind') not in KINDS:
                errs.append('%s: kind is notify or request' % mw)
            if not m.get('doc'):
                errs.append('%s: needs a doc sentence' % mw)
            if not VERSION_RE.match(m.get('since', '')):
                errs.append('%s: since is a release version' % mw)
            check_fields(mw, m.get('args', {}), True)
            if m.get('kind') == 'request':
                if 'reply' not in m:
                    errs.append('%s: a request names its reply type' % mw)
                else:
                    check_type(mw + ' reply', m['reply'])
            elif 'reply' in m:
                errs.append('%s: a notify has no reply' % mw)
            hosts = m.get('hosts')
            if not isinstance(hosts, list) or any(h not in HOSTS for h in hosts):
                errs.append('%s: hosts is a list of %s' % (mw, ', '.join(HOSTS)))
        for ev, e in mod.get('events', {}).items():
            ew = '%s <%s>' % (mname, ev)
            if not EVENT_RE.match(ev):
                errs.append('%s: an event name is PascalCase, without <>' % ew)
            extra = set(e) - EVENT_KEYS
            if extra:
                errs.append('%s: unknown keys %s' % (ew, sorted(extra)))
            if not e.get('doc'):
                errs.append('%s: needs a doc' % ew)
            if not VERSION_RE.match(e.get('since', '')):
                errs.append('%s: since is a release version' % ew)
            check_fields(ew, e.get('args', {}), False)
    return errs


# -- the canonical text ------------------------------------------------------

INLINE = object()


def _dump(value, indent, inline_depth):
    pad = '  ' * indent
    if isinstance(value, dict):
        if not value:
            return '{}'
        if inline_depth is not None and inline_depth <= 0:
            return json.dumps(value, ensure_ascii=False, separators=(', ', ': '))
        items = []
        for k in value:
            v = value[k]
            nd = None if inline_depth is None else inline_depth - 1
            items.append('%s  %s: %s' % (pad, json.dumps(k), _dump_child(k, v, indent + 1, nd)))
        return '{\n' + ',\n'.join(items) + '\n' + pad + '}'
    if isinstance(value, list):
        return json.dumps(value, ensure_ascii=False, separators=(', ', ': '))
    return json.dumps(value, ensure_ascii=False)


def _dump_child(key, value, indent, inline_depth):
    # An argument or field map: one line per entry.
    if key in ('args', 'fields') and isinstance(value, dict):
        return _dump(value, indent, 1)
    return _dump(value, indent, inline_depth)


def _sorted(schema):
    out = {}
    for k in ('about', 'version', 'types', 'modules'):
        if k in schema:
            out[k] = schema[k]
    for k in schema:
        if k not in out:
            out[k] = schema[k]
    out['types'] = {n: _sort_type(out['types'][n]) for n in sorted(out.get('types', {}))}
    mods = {}
    for n in sorted(out.get('modules', {})):
        mod = dict(out['modules'][n])
        order = ['doc', 'scope', 'tcl', 'notes', 'methods', 'events']
        mod = {k: mod[k] for k in order if k in mod}
        mod['methods'] = {m: _sort_member(mod.get('methods', {})[m], True)
                          for m in sorted(mod.get('methods', {}))}
        mod['events'] = {e: _sort_member(mod.get('events', {})[e], False)
                         for e in sorted(mod.get('events', {}))}
        mods[n] = mod
    out['modules'] = mods
    return out


def _sort_fields(fields):
    return {n: {k: fields[n][k] for k in ('type', 'required', 'doc') if k in fields[n]}
            for n in sorted(fields)}


def _sort_type(t):
    order = ['doc', 'kind', 'open', 'values', 'fields', 'notes']
    t = {k: t[k] for k in order if k in t}
    if 'fields' in t:
        t['fields'] = _sort_fields(t['fields'])
    return t


def _sort_member(m, is_method):
    order = (['kind', 'doc', 'since', 'hosts', 'internal', 'args', 'reply', 'notes'] if is_method
             else ['doc', 'since', 'dynamic', 'dead', 'args', 'notes'])
    out = {k: m[k] for k in order if k in m}
    if 'args' in out:
        out['args'] = _sort_fields(out['args'])
    if 'hosts' in out:
        out['hosts'] = sorted(out['hosts'], key=HOSTS.index)
    return out


def dumps(schema):
    return _dump(_sorted(schema), 0, None) + '\n'


def counts(schema):
    mods = schema['modules']
    methods = sum(len(m.get('methods', {})) for m in mods.values())
    events = sum(len(m.get('events', {})) for m in mods.values())
    return len(mods), methods, events, len(schema.get('types', {}))


def main(argv):
    path = SCHEMA_PATH
    schema = load(path)
    errs = validate(schema)
    for e in errs:
        print('schema: ' + e, file=sys.stderr)
    if '--format' in argv:
        with open(path, 'w', encoding='utf-8') as f:
            f.write(dumps(schema))
    if errs:
        return 1
    print('schema: %d modules, %d methods, %d events, %d types' % counts(schema))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
