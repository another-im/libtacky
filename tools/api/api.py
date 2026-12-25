#!/usr/bin/env python3
"""The wire API: schema/tacky.schema.json, the Tcl that implements it, and
the files generated from it (ROBOTS.md).

    python3 tools/api/api.py check
    python3 tools/api/api.py gen [--ts FILE] [--swift FILE] [--rust FILE]
    python3 tools/api/api.py format
    python3 tools/api/api.py handbook [FILE]

check (`make check-api`) fails, with one line per finding, when:

  schema     the file does not validate, or is not in its canonical form
             (`api.py format` rewrites it); a module's `settings` entry
             lacks a type or a default, or its default is outside its bounds
  tcl        a Tcl module exposes a wire verb the schema does not name, the
             schema names one no module has, or the two disagree on whether
             it answers (a `request` the Tcl never answers hangs its caller)
  replies    tacky::core::wire's reply or event table types a field differently
             from the schema, or names a method or event the schema lacks
  events     a Tcl `emit` of a literal event the schema lacks, or a schema
             event no Tcl emits that is not marked `dynamic` or `dead`
  generated  tacky/core/methods.tcl is not what the schema generates now
  tclref     a public command of a tacky::* package is missing from its
             file header, or a header names a command no file defines
             (tclref.py: the handbook's Tcl reference is those headers)

gen (`make gen-api`) writes this repository's one tracked generated file,
tacky/core/methods.tcl (tcl.py), and with --ts, --swift or --rust the bindings in that
language (bindings.py) at the path given, for a program embedding libtacky
to keep its own copy.

format rewrites the schema in its canonical form: modules, methods, events,
types and their fields sorted by name, two-space indent, and each argument
and field on one line, so a new method is a few lines in one place and a diff
reads as one.

handbook (`make handbook`) writes the handbook (docs.py) to FILE, default
HANDBOOK.md at the repository root: generated, never edited by hand, but
committed so the README can link it; `make docs` refreshes it.
"""
import json
import os
import re
import sys

import tcl

HERE = os.path.dirname(os.path.abspath(__file__))
# This repository's root: the generated files are named relative to it.
ROOT = os.path.dirname(os.path.dirname(HERE))
SCHEMA_PATH = os.path.join(ROOT, 'schema', 'tacky.schema.json')

SCALARS = {
    'string': 'text',
    'int': 'an integer (JSON number)',
    'double': 'a floating-point number',
    'bool': 'true/false in a reply or event; 0/1 is what hosts send as an argument',
    'jid': 'a JID as a string (bare unless the doc says full); normalised on entry per RFC 7622 (localpart and domain lowercased, the resource as given) and emitted in that one spelling',
    'timestamp_us': "microseconds since the epoch: Tacky's message stamp",
    'timestamp_ms': 'milliseconds since the epoch',
    'timestamp_s': 'seconds since the epoch',
    'base64': 'bytes, base64 on the wire',
    'dict': 'an object whose fields are not described (every value a string)',
    'any': 'whatever the method returns; not described',
}
KINDS = ('notify', 'request')
SCOPES = ('process', 'account', 'mixed')
NAME_RE = re.compile(r'^[a-z][A-Za-z0-9_]*$')
# Methods are snake_case: lower-case words joined by single underscores.
METHOD_RE = re.compile(r'^[a-z][a-z0-9]*(?:_[a-z0-9]+)*$')
EVENT_RE = re.compile(r'^[A-Z][A-Za-z0-9]*$')
TYPE_NAME_RE = re.compile(r'^[A-Z][A-Za-z0-9]*$')
# Three numbers through 1.5.0-rc2; since then 1.5-rc3, 1.5, 1.5-1.
VERSION_RE = re.compile(r'^(\d+\.\d+\.\d+(-(alpha|beta|rc)\d+)?|\d+\.\d+(-((alpha|beta|rc)?\d+))?)$')

METHOD_KEYS = {'kind', 'doc', 'since', 'args', 'reply', 'notes', 'internal'}
EVENT_KEYS = {'doc', 'since', 'args', 'notes', 'dynamic', 'dead'}
ARG_KEYS = {'type', 'required', 'doc'}
MODULE_KEYS = {'doc', 'scope', 'tcl', 'methods', 'events', 'notes', 'settings'}
# A module's `settings`: the keys of the `setting` store it reads, each typed
# so a host can list and edit them (a raw editor) and `setting set` refuses a
# value out of bounds. Values are strings on the wire, so is `default`.
SETTING_KEYS = {'type', 'default', 'min', 'max', 'values', 'scope', 'since', 'doc',
                'readonly_raw', 'secret'}
SETTING_TYPES = ('bool', 'int', 'string', 'enum')
SETTING_SCOPES = ('installation', 'account')
SETTING_NAME_RE = re.compile(r'^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)*$')
INT_RE = re.compile(r'^-?[0-9]+$')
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
        for key, st in mod.get('settings', {}).items():
            errs.extend(setting_problems('%s.settings.%s' % (mname, key), key, st))
    return errs


def setting_problems(w, key, st):
    """-> the problems of one `settings` entry: every setting has a type
    and a default, the default lies within its bounds."""
    if not isinstance(st, dict):
        return ['%s: must be an object' % w]
    errs = []
    if not SETTING_NAME_RE.match(key):
        errs.append('%s: bad key' % w)
    extra = set(st) - SETTING_KEYS
    if extra:
        errs.append('%s: unknown keys %s' % (w, sorted(extra)))
    kind = st.get('type')
    if kind not in SETTING_TYPES:
        return errs + ['%s: type is one of %s' % (w, '/'.join(SETTING_TYPES))]
    if 'default' not in st or not isinstance(st['default'], str):
        return errs + ['%s: needs a default (a string, as the store holds it)' % w]
    if st.get('scope') not in SETTING_SCOPES:
        errs.append('%s: scope is one of %s' % (w, '/'.join(SETTING_SCOPES)))
    if not st.get('doc'):
        errs.append('%s: needs a doc sentence' % w)
    if 'since' in st and not VERSION_RE.match(st['since']):
        errs.append('%s: since is a release version' % w)
    for flag in ('readonly_raw', 'secret'):
        if flag in st and st[flag] is not True:
            errs.append('%s: %s is true or left out' % (w, flag))
    if kind != 'int' and ('min' in st or 'max' in st):
        errs.append('%s: min and max are for an int' % w)
    if kind != 'enum' and 'values' in st:
        errs.append('%s: values are for an enum' % w)
    d = st['default']
    if kind == 'bool' and d not in ('0', '1'):
        errs.append('%s: a bool\'s default is 0 or 1' % w)
    elif kind == 'int':
        lo, hi = st.get('min'), st.get('max')
        if not all(isinstance(v, int) and not isinstance(v, bool) for v in (lo, hi)):
            errs.append('%s: an int needs integer min and max' % w)
        elif lo > hi:
            errs.append('%s: min is above max' % w)
        elif not INT_RE.match(d) or not lo <= int(d) <= hi:
            errs.append('%s: default %r is not an integer from %d to %d' % (w, d, lo, hi))
    elif kind == 'enum':
        vals = st.get('values')
        if not vals or not all(isinstance(v, str) and v for v in vals) or len(set(vals)) != len(vals):
            errs.append('%s: an enum needs distinct non-empty string values' % w)
        elif d not in vals:
            errs.append('%s: default %r is not one of its values' % (w, d))
    return errs


def settings_table(schema):
    """-> [(key, entry)] of every module's settings, sorted by key."""
    out = {}
    for mod in schema['modules'].values():
        out.update(mod.get('settings', {}))
    return sorted(out.items())


# -- the canonical text ------------------------------------------------------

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
    if key in ('args', 'fields', 'settings') and isinstance(value, dict):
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
        order = ['doc', 'scope', 'tcl', 'notes', 'settings', 'methods', 'events']
        mod = {k: mod[k] for k in order if k in mod}
        if 'settings' in mod:
            sorder = ['type', 'default', 'min', 'max', 'values', 'scope', 'since',
                      'readonly_raw', 'secret', 'doc']
            mod['settings'] = {k: {f: mod['settings'][k][f] for f in sorder if f in mod['settings'][k]}
                               for k in sorted(mod['settings'])}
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
    order = (['kind', 'doc', 'since', 'internal', 'args', 'reply', 'notes'] if is_method
             else ['doc', 'since', 'dynamic', 'dead', 'args', 'notes'])
    out = {k: m[k] for k in order if k in m}
    if 'args' in out:
        out['args'] = _sort_fields(out['args'])
    return out


def dumps(schema):
    return _dump(_sorted(schema), 0, None) + '\n'


def counts(schema):
    mods = schema['modules']
    methods = sum(len(m.get('methods', {})) for m in mods.values())
    events = sum(len(m.get('events', {})) for m in mods.values())
    return len(mods), methods, events, len(schema.get('types', {}))


# -- the checks -------------------------------------------------------------------

def norm_type(expr, types, stack=()):
    """A schema type as tacky::core::wire's table would spell its shape, for the
    comparison: jid is a string, stamps are ints, named objects expand (a
    type that contains itself stops at ('rec',))."""
    return _norm(parse_type(expr), types, stack)


def _norm(t, types, stack):
    kind, inner = t
    if kind == 'union':
        return 'string'  # Tcl reads every argument as a string anyway
    if kind in ('list', 'map'):
        return (kind, _norm(inner, types, stack))
    if kind == 'scalar':
        return {'jid': 'string', 'timestamp_us': 'int', 'timestamp_ms': 'int',
                'timestamp_s': 'int', 'dict': ('dict', ()), 'any': 'string'}.get(inner, inner)
    td = types[inner]
    if td['kind'] == 'enum':
        return 'string'
    if inner in stack:
        return ('rec',)
    fields = tuple(sorted((f, _norm(parse_type(v['type']), types, stack + (inner,)))
                          for f, v in td.get('fields', {}).items()))
    return ('dict', fields)


def norm_hint(hint, table_types, stack=()):
    words = tcl.tcl_list(hint)
    base = words[0] if words else 'dict'
    if base in ('string', 'int', 'double', 'bool', 'base64'):
        return base
    if base == 'list':
        return ('list', norm_hint(words[1], table_types, stack) if len(words) > 1 else 'string')
    if base == 'map':
        return ('map', norm_hint(words[1], table_types, stack))
    if base in ('dict', 'tuples'):
        pairs = tcl.tcl_list(words[1]) if len(words) > 1 else []
        fields = tuple(sorted((pairs[i], norm_hint(pairs[i + 1], table_types, stack))
                              for i in range(0, len(pairs) - 1, 2)))
        d = ('dict', fields)
        return ('list', d) if base == 'tuples' else d
    if base in table_types:
        if base in stack:
            return ('rec',)
        # A named type is always a dict schema: its value is the field list.
        return norm_hint('dict {%s}' % table_types[base], table_types, stack + (base,))
    return 'string'


def compare_shape(where, schema_shape, table_shape, out):
    """tacky::core::wire lists only the fields it types; an unlisted one crosses as a
    string. So every field the table lists must match, and every field the
    schema types as something other than a string must be listed."""
    if ('rec',) in (schema_shape, table_shape):
        return
    if isinstance(table_shape, tuple) and table_shape[0] == 'dict':
        if not (isinstance(schema_shape, tuple) and schema_shape[0] == 'dict'):
            out.append('%s: tacky::core::wire has an object, the schema %s' % (where, _show(schema_shape)))
            return
        sfields = dict(schema_shape[1])
        tfields = dict(table_shape[1])
        for f, th in sorted(tfields.items()):
            if f not in sfields:
                if th != 'string':
                    out.append('%s.%s: typed %s in tacky::core::wire, missing from the schema'
                               % (where, f, _show(th)))
                continue
            compare_shape('%s.%s' % (where, f), sfields[f], th, out)
        for f, sh in sorted(sfields.items()):
            if f not in tfields and sh != 'string':
                out.append('%s.%s: the schema says %s, but tacky::core::wire leaves it untyped, so it '
                           'crosses as a string' % (where, f, _show(sh)))
        return
    if isinstance(table_shape, tuple):
        if not (isinstance(schema_shape, tuple) and schema_shape[0] == table_shape[0]):
            out.append('%s: tacky::core::wire says %s, the schema %s' % (where, _show(table_shape), _show(schema_shape)))
            return
        compare_shape(where + '[]', schema_shape[1], table_shape[1], out)
        return
    if schema_shape != table_shape:
        out.append('%s: tacky::core::wire says %s, the schema %s' % (where, _show(table_shape), _show(schema_shape)))


def _show(shape):
    if isinstance(shape, tuple):
        if shape[0] == 'dict':
            return 'object'
        return '%s<%s>' % (shape[0], _show(shape[1]))
    return shape


def check(schema):
    findings = {k: [] for k in ('schema', 'tcl', 'replies', 'events', 'generated', 'tclref', 'clock')}
    findings['schema'] = validate(schema)
    if findings['schema']:
        return findings
    with open(SCHEMA_PATH, encoding='utf-8') as f:
        if f.read() != dumps(schema):
            findings['schema'].append('schema/tacky.schema.json is not in canonical form; '
                                      'run `python3 tools/api/api.py format`')
    types = schema['types']
    mods = schema['modules']
    methods = {(m, n): e for m, mod in mods.items() for n, e in mod.get('methods', {}).items()}
    events = {(m, n): e for m, mod in mods.items() for n, e in mod.get('events', {}).items()}

    # -- tcl ------------------------------------------------------------------
    tacky = ROOT
    tree = tcl.TclTree(tacky)
    verbs = tree.verbs()
    for key in sorted(set(verbs) - set(methods)):
        v = verbs[key]
        findings['tcl'].append('%s.%s: a wire verb of %s (%s) the schema does not name'
                               % (key[0], key[1], v['owners'][0], v['path']))
    for key in sorted(set(methods) - set(verbs)):
        findings['tcl'].append('%s.%s: in the schema, but no Tcl module has it' % key)
    for key in sorted(set(methods) & set(verbs)):
        want = 'request' if verbs[key]['answers'] else 'notify'
        if methods[key]['kind'] != want:
            findings['tcl'].append('%s.%s: the schema says %s, the Tcl %s (%s)'
                                   % (key[0], key[1], methods[key]['kind'],
                                      'answers -command' if want == 'request' else 'never answers',
                                      verbs[key]['path']))

    # -- replies ----------------------------------------------------------------
    table = tcl.reply_table(tacky)
    for key, hint in sorted(table['schemas'].items()):
        mod, name = key.split('/', 1)
        if name.startswith('<'):
            ev = events.get((mod, name.strip('<>')))
            if ev is None:
                findings['replies'].append('%s: tacky::core::wire types an event the schema lacks' % key)
                continue
            fields = tuple(sorted((f, norm_type(v['type'], types)) for f, v in ev.get('args', {}).items()))
            compare_shape(key, ('dict', fields), norm_hint(hint, table['types']), findings['replies'])
            continue
        m = methods.get((mod, name))
        if m is None:
            findings['replies'].append('%s: tacky::core::wire types a reply of a method the schema lacks' % key)
            continue
        if m['kind'] != 'request':
            continue
        compare_shape(key, norm_type(m['reply'], types), norm_hint(hint, table['types']),
                      findings['replies'])
    for key, m in sorted(methods.items()):
        if m['kind'] == 'request' and '%s/%s' % key not in table['schemas']:
            shape = norm_type(m['reply'], types)
            if shape not in ('string',):
                findings['replies'].append(
                    '%s.%s: the schema types the reply %s, but tacky::core::wire has no entry, so it '
                    'crosses as a string' % (key[0], key[1], m['reply']))
    # An event the table has no entry for crosses with every argument a
    # string (a `"0"` is truthy in JS), so one whose schema types any
    # argument otherwise must have one (AUDIT 2026-10-25 #25).
    for (mod, name), ev in sorted(events.items()):
        if '%s/<%s>' % (mod, name) in table['schemas']:
            continue
        fields = tuple(sorted((f, norm_type(v['type'], types)) for f, v in ev.get('args', {}).items()))
        compare_shape('%s/<%s> (no tacky::core::wire entry)' % (mod, name), ('dict', fields),
                      ('dict', ()), findings['replies'])
    for key, hint in sorted(table['argschemas'].items()):
        mod, name = key.split('/', 1)
        m = methods.get((mod, name))
        if m is None:
            findings['replies'].append('%s: tacky::core::wire decodes arguments of a method the schema lacks' % key)
            continue
        words = tcl.tcl_list(hint)
        for i in range(0, len(words) - 1, 2):
            a = m.get('args', {}).get(words[i])
            if a is None or a['type'] != 'base64':
                findings['replies'].append('%s.%s: tacky::core::wire decodes it as base64; the schema %s'
                                           % (key, words[i], 'lacks it' if a is None else 'says ' + a['type']))

    # -- events -------------------------------------------------------------------
    emitted = tree.events()
    known = set(mods)
    for key in sorted(emitted):
        if key[0] not in known:
            continue  # prose that reads like an emit
        if key not in events:
            findings['events'].append('%s <%s>: emitted by the Tcl, not in the schema' % key)
            continue
        # A key the emit names that the event's args lack reaches the host
        # untyped and undocumented (`acc` is tacky_client emit's own).
        for k in sorted(set(emitted[key]) - set(events[key].get('args', {})) - {'acc'}):
            findings['events'].append('%s <%s>: the Tcl emits -%s, which the schema\'s args lack'
                                      % (key[0], key[1], k))
    for key, e in sorted(events.items()):
        if key in emitted:
            if e.get('dead'):
                findings['events'].append('%s <%s>: marked dead, but the Tcl emits it' % key)
            continue
        if not (e.get('dynamic') or e.get('dead')):
            findings['events'].append('%s <%s>: no Tcl emits it by name; mark it dynamic (a computed '
                                      'name) or dead' % key)

    # -- generated ---------------------------------------------------------------------------
    for path, text in outputs(schema).items():
        rel = os.path.relpath(path)
        if not os.path.exists(path):
            findings['generated'].append('%s: missing; run `make gen-api`' % rel)
            continue
        with open(path, encoding='utf-8') as f:
            if f.read() != text:
                findings['generated'].append('%s: not what the schema generates; run `make gen-api`' % rel)

    # -- tclref ---------------------------------------------------------------------------
    import tclref
    findings['tclref'] = tclref.check()
    findings['clock'] = clock_check()
    return findings


# -- the process's clock ------------------------------------------------------------
# The library reads the time and sets its timers through tacky::clock
# (tacky/core/clock.tcl), which a suite stops and moves; a read of Tcl's clock
# or a timer of Tcl's after in it stays on real time when a suite has stopped
# the clock. Comment lines are not read, nor a line that continues the one
# before it with `after` as its first word (a list's word, not a timer).
CLOCK_READ = re.compile(r'(\[|\{\s*)clock (milliseconds|microseconds|seconds)\b')
CLOCK_AFTER = re.compile(r'(\[|^\s*|\{\s*|catch \{)after (idle|cancel|info|\$|[0-9]|\[)')


def clock_check():
    out = []
    for d, _, files in sorted(os.walk(os.path.join(ROOT, 'tacky'))):
        for name in sorted(files):
            if not name.endswith('.tcl'):
                continue
            rel = os.path.relpath(os.path.join(d, name), ROOT)
            if rel == os.path.join('tacky', 'core', 'clock.tcl'):
                continue
            with open(os.path.join(ROOT, rel), encoding='utf-8') as f:
                lines = f.read().split('\n')
            for i, line in enumerate(lines):
                if line.lstrip().startswith('#'):
                    continue
                m = CLOCK_READ.search(line)
                if m:
                    out.append('%s:%d: `clock %s`; read it as `tacky::clock %s`, the clock a '
                               'suite stops' % (rel, i + 1, m.group(2), m.group(2)))
                for m in CLOCK_AFTER.finditer(line):
                    if m.group(1).strip() == '' and i and lines[i - 1].rstrip().endswith('\\'):
                        continue
                    out.append('%s:%d: a timer of Tcl\'s `after`; set it with `tacky::clock after`, '
                               'on the clock a suite stops' % (rel, i + 1))
    return out


# -- the generated files --------------------------------------------------------

def outputs(schema):
    """-> {absolute path: text} for every file generated in this repository
    and held to the schema by `check` (the handbook is generated too, but
    refreshed by `make docs` rather than checked; see `handbook`)."""
    return {os.path.join(ROOT, tcl.OUT): tcl.generate(schema)}


def write(path, text, label='gen-api'):
    old = None
    if os.path.exists(path):
        with open(path, encoding='utf-8') as f:
            old = f.read()
    if old == text:
        print('%s: %s is up to date' % (label, os.path.relpath(path)))
        return
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text)
    print('%s: wrote %s' % (label, os.path.relpath(path)))


def main(argv):
    # docs.py and bindings.py import this file as `api`: run as a script, it
    # is that module too rather than a second copy.
    sys.modules.setdefault('api', sys.modules[__name__])
    cmd, rest = (argv[0], argv[1:]) if argv else ('', [])
    if (cmd not in ('check', 'gen', 'format', 'handbook')
            or (cmd in ('check', 'format') and rest)
            or (cmd == 'handbook' and len(rest) > 1)):
        print(__doc__, file=sys.stderr)
        return 2
    schema = load()
    if cmd == 'format':
        errs = validate(schema)
        with open(SCHEMA_PATH, 'w', encoding='utf-8') as f:
            f.write(dumps(schema))
        for e in errs:
            print('schema: ' + e, file=sys.stderr)
        return 1 if errs else 0
    if cmd == 'handbook':
        errs = validate(schema)
        if errs:
            for e in errs:
                print('handbook: schema: ' + e, file=sys.stderr)
            return 1
        import docs
        path = rest[0] if rest else os.path.join(ROOT, docs.OUT)
        write(path, docs.generate(schema), 'handbook')
        return 0
    if cmd == 'check':
        findings = check(schema)
        total = 0
        for section, lines in findings.items():
            for line in lines:
                print('check-api: %-9s %s' % (section, line), file=sys.stderr)
                total += 1
        if total:
            print('check-api: %d finding%s' % (total, '' if total == 1 else 's'), file=sys.stderr)
            return 1
        print('check-api: %d modules, %d methods, %d events, %d types; Tcl, tacky::core::wire '
              'and generated files agree, every tacky::* package header names its '
              'public commands, and the library keeps time by tacky::clock' % counts(schema))
        return 0
    errs = validate(schema)
    if errs:
        for e in errs:
            print('gen-api: schema: ' + e, file=sys.stderr)
        return 1
    files = outputs(schema)
    langs = {'--ts': 'typescript', '--swift': 'swift', '--rust': 'rust'}
    if len(rest) % 2 or any(flag not in langs for flag in rest[::2]):
        print(__doc__, file=sys.stderr)
        return 2
    if rest:
        import bindings
        for flag, path in zip(rest[::2], rest[1::2]):
            files[path] = getattr(bindings, langs[flag])(schema)
    for path, text in files.items():
        write(path, text)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
