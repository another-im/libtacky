#!/usr/bin/env python3
"""Check schema/tacky.schema.json against the Tcl that implements it and the hosts
that call it (docs/ROBOTS.md).

    python3 tools/api/check.py [--workspace DIR] [--client NAME=DIR ...]

Fails (exit 1) with one line per finding when:

  schema     the file does not validate, or is not in its canonical form
             (`python3 tools/api/schema.py --format` rewrites it)
  tcl        a Tcl module exposes a wire verb the schema does not name, the
             schema names one no module has, or the two disagree on whether
             it answers (a `request` the Tcl never answers hangs its caller)
  replies    tackywire's reply or event table types a field differently
             from the schema, or names a method or event the schema lacks
  events     a Tcl `emit` of a literal event the schema lacks, or a schema
             event no Tcl emits that is not marked `dynamic` or `dead`
  hosts      a host sends a method the schema lacks or marks internal, waits
             for a reply from a notify, or a method's `hosts` list is not the
             set of hosts that call it; a call site no scanner can read
  web        the web client subscribes to an event the schema lacks; its
             mock transport answers a method the schema lacks
  generated  a generated file is not what the generators write from the
             schema now (`make gen-api` rewrites them); a frozen host's
             (schema.FROZEN_HOSTS) only with --all-hosts
"""
import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import schema as S  # noqa: E402
import tcl_api  # noqa: E402
import hosts as H  # noqa: E402
import generate  # noqa: E402
import swift_lint  # noqa: E402


def norm_type(expr, types, stack=()):
    """A schema type as tackywire's table would spell its shape, for the
    comparison: jid is a string, stamps are ints, named objects expand (a
    type that contains itself stops at ('rec',))."""
    return _norm(S.parse_type(expr), types, stack)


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
    fields = tuple(sorted((f, _norm(S.parse_type(v['type']), types, stack + (inner,)))
                          for f, v in td.get('fields', {}).items()))
    return ('dict', fields)


def norm_hint(hint, table_types, stack=()):
    words = tcl_api.tcl_list(hint)
    base = words[0] if words else 'dict'
    if base in ('string', 'int', 'double', 'bool', 'base64'):
        return base
    if base == 'list':
        return ('list', norm_hint(words[1], table_types, stack) if len(words) > 1 else 'string')
    if base == 'map':
        return ('map', norm_hint(words[1], table_types, stack))
    if base in ('dict', 'tuples'):
        pairs = tcl_api.tcl_list(words[1]) if len(words) > 1 else []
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
    """tackywire lists only the fields it types; an unlisted one crosses as a
    string. So every field the table lists must match, and every field the
    schema types as something other than a string must be listed."""
    if ('rec',) in (schema_shape, table_shape):
        return
    if isinstance(table_shape, tuple) and table_shape[0] == 'dict':
        if not (isinstance(schema_shape, tuple) and schema_shape[0] == 'dict'):
            out.append('%s: tackywire has an object, the schema %s' % (where, _show(schema_shape)))
            return
        sfields = dict(schema_shape[1])
        tfields = dict(table_shape[1])
        for f, th in sorted(tfields.items()):
            if f not in sfields:
                if th != 'string':
                    out.append('%s.%s: typed %s in tackywire, missing from the schema'
                               % (where, f, _show(th)))
                continue
            compare_shape('%s.%s' % (where, f), sfields[f], th, out)
        for f, sh in sorted(sfields.items()):
            if f not in tfields and sh != 'string':
                out.append('%s.%s: the schema says %s, but tackywire leaves it untyped, so it '
                           'crosses as a string' % (where, f, _show(sh)))
        return
    if isinstance(table_shape, tuple):
        if not (isinstance(schema_shape, tuple) and schema_shape[0] == table_shape[0]):
            out.append('%s: tackywire says %s, the schema %s' % (where, _show(table_shape), _show(schema_shape)))
            return
        compare_shape(where + '[]', schema_shape[1], table_shape[1], out)
        return
    if schema_shape != table_shape:
        out.append('%s: tackywire says %s, the schema %s' % (where, _show(table_shape), _show(schema_shape)))


def _show(shape):
    if isinstance(shape, tuple):
        if shape[0] == 'dict':
            return 'object'
        return '%s<%s>' % (shape[0], _show(shape[1]))
    return shape


def check(workspace, all_hosts=False):
    findings = {k: [] for k in ('schema', 'tcl', 'replies', 'events', 'hosts', 'web', 'generated')}
    schema = S.load()
    for e in S.validate(schema):
        findings['schema'].append(e)
    if findings['schema']:
        return findings, schema
    with open(S.SCHEMA_PATH, encoding='utf-8') as f:
        if f.read() != S.dumps(schema):
            findings['schema'].append('schema/tacky.schema.json is not in canonical form; '
                                      'run `python3 tools/api/schema.py --format`')
    types = schema['types']
    mods = schema['modules']
    methods = {(m, n): e for m, mod in mods.items() for n, e in mod.get('methods', {}).items()}
    events = {(m, n): e for m, mod in mods.items() for n, e in mod.get('events', {}).items()}

    # -- tcl ------------------------------------------------------------------
    tacky = S.where('another-tacky')
    tree = tcl_api.TclTree(tacky)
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
    table = tcl_api.reply_table(tacky)
    for key, hint in sorted(table['schemas'].items()):
        mod, name = key.split('/', 1)
        if name.startswith('<'):
            ev = events.get((mod, name.strip('<>')))
            if ev is None:
                findings['replies'].append('%s: tackywire types an event the schema lacks' % key)
                continue
            fields = tuple(sorted((f, norm_type(v['type'], types)) for f, v in ev.get('args', {}).items()))
            compare_shape(key, ('dict', fields), norm_hint(hint, table['types']), findings['replies'])
            continue
        m = methods.get((mod, name))
        if m is None:
            findings['replies'].append('%s: tackywire types a reply of a method the schema lacks' % key)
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
                    '%s.%s: the schema types the reply %s, but tackywire has no entry, so it '
                    'crosses as a string' % (key[0], key[1], m['reply']))
    for key, hint in sorted(table['argschemas'].items()):
        mod, name = key.split('/', 1)
        m = methods.get((mod, name))
        if m is None:
            findings['replies'].append('%s: tackywire decodes arguments of a method the schema lacks' % key)
            continue
        words = tcl_api.tcl_list(hint)
        for i in range(0, len(words) - 1, 2):
            a = m.get('args', {}).get(words[i])
            if a is None or a['type'] != 'base64':
                findings['replies'].append('%s.%s: tackywire decodes it as base64; the schema %s'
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
        # A key the emit names that the event's args lack reaches the hosts
        # untyped and undocumented (`acc` is taco_client emit's own).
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

    # -- hosts ------------------------------------------------------------------------
    scan = H.scan_all(workspace)
    if not all_hosts:
        # A postponed client is neither scanned nor compared (schema.FROZEN_HOSTS).
        for h in S.FROZEN_HOSTS:
            scan['hosts'][h] = None
            scan['unresolved'].pop(h, None)
    seen_by = {key: [] for key in methods}
    for host, calls in scan['hosts'].items():
        if calls is None:
            continue
        for key, use in sorted(calls.items()):
            m = methods.get(key)
            where = ', '.join(sorted(use['where'])[:3])
            if m is None:
                findings['hosts'].append('%s: sends %s.%s, which the schema lacks (%s)'
                                         % (host, key[0], key[1], where))
                continue
            seen_by[key].append(host)
            if m.get('internal'):
                findings['hosts'].append('%s: sends %s.%s, which the schema marks internal (%s)'
                                         % (host, key[0], key[1], where))
            if use['kind'] == 'request' and m['kind'] == 'notify':
                findings['hosts'].append('%s: waits for a reply from %s.%s, a notify that never '
                                         'answers (%s)' % (host, key[0], key[1], where))
    present = [h for h, c in scan['hosts'].items() if c is not None]
    for key, m in sorted(methods.items()):
        want = sorted(seen_by[key], key=S.HOSTS.index)
        have = [h for h in m.get('hosts', []) if h in present]
        if have != want:
            findings['hosts'].append('%s.%s: "hosts" says %s, the sources say %s'
                                     % (key[0], key[1], have, want))
    for host, sites in scan['unresolved'].items():
        for site in sites:
            findings['hosts'].append('%s: a call site no scanner can read: %s (name it in tools/api/hosts.py)'
                                     % (host, site))

    # -- web events and mock --------------------------------------------------------------
    for key, files in sorted((scan['web_events'] or {}).items()):
        if key not in events:
            findings['web'].append('web: listens for %s <%s>, which the schema lacks (%s)'
                                   % (key[0], key[1], ', '.join(sorted(files))))
    for key, files in sorted((scan['web_mock'] or {}).items()):
        if key[0] == 'mock':
            continue  # the mock's own controls
        if key not in methods:
            findings['web'].append('web mock: answers %s.%s, which the schema lacks (%s)'
                                   % (key[0], key[1], ', '.join(sorted(files))))

    # -- generated ---------------------------------------------------------------------------
    # A frozen host's generated files are not compared either (--all-hosts does).
    generated = generate.outputs(schema, workspace, all_hosts=all_hosts)
    for path, text in generated.items():
        rel = S.display(path)
        if not os.path.exists(path):
            findings['generated'].append('%s: missing; run `make gen-api`' % rel)
            continue
        with open(path, encoding='utf-8') as f:
            if f.read() != text:
                findings['generated'].append('%s: not what the schema generates; run `make gen-api`' % rel)
    # No Swift compiler in the build image: a syntax sanity pass instead.
    for path, text in generated.items():
        if path.endswith('.swift'):
            findings['generated'] += swift_lint.lint(text, S.display(path))
    return findings, schema


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--workspace', default=S.default_workspace(),
                    help='a directory holding the client checkouts side by side')
    ap.add_argument('--client', action='append', default=[], metavar='NAME=DIR',
                    help='where the client checkout NAME is (anotherim-js=DIR, ...)')
    ap.add_argument('--all-hosts', action='store_true',
                    help='scan the postponed clients and compare their generated '
                         'files too (schema.FROZEN_HOSTS)')
    args = ap.parse_args()
    S.configure(args.workspace, args.client)
    findings, schema = check(args.workspace, all_hosts=args.all_hosts)
    total = 0
    for section, lines in findings.items():
        for line in lines:
            print('check-api: %-9s %s' % (section, line), file=sys.stderr)
            total += 1
    if total:
        print('check-api: %d finding%s' % (total, '' if total == 1 else 's'), file=sys.stderr)
        return 1
    print('check-api: %d modules, %d methods, %d events, %d types; Tcl, tackywire, '
          'hosts and generated files agree' % S.counts(schema))
    return 0


if __name__ == '__main__':
    sys.exit(main())
