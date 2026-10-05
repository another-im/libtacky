"""The recorded host surfaces in libtacky, from schema/tacky.schema.json and
the hosts' own call sites.

    another-tacky/tests/taco/qt_surface.tcl    the methods whose hosts name desktop
    another-tacky/tests/taco/ios_surface.tcl   the methods whose hosts name swift

Only the `variable surface { ... }` block is generated; the rest of each file
(the header, the hand-recorded `pending` block, `entries`) is libtacky's.
Which methods: the schema's `hosts` (which check-api holds to the sources).
With which kind: the one the host sends it as, read by tools/api/hosts.py, one
line per kind -- a host may send a request-kind method as a notify (it drops
the reply), and test_qt_surface.tcl / test_ios_surface.tcl drive a `request`
line for its token and a `notify` line for existing, as the host does. Without
the host's checkout the schema's kind stands in. Sorted by module, method,
kind, as tools/qt-surface.py and tools/ios-surface.py sorted them.
"""
import os
import re

OUT_QT = 'another-tacky/tests/taco/qt_surface.tcl'
OUT_IOS = 'another-tacky/tests/taco/ios_surface.tcl'

BLOCK_RE = re.compile(r'^([ \t]*)variable surface \{\n(.*?)^([ \t]*)\}\n', re.M | re.S)


def observed(host, workspace):
    """{(module, method): set of kinds} as the host's sources send them, or
    None without its checkout."""
    import hosts as H
    import schema as S
    d = S.where
    if host == 'desktop':
        found, _unresolved = H.scan_desktop(d('anotherim-desktop'))
    elif host == 'swift':
        found = H.scan_swift(d('anotherim-swift'))
    else:
        raise ValueError(host)
    if found is None:
        return None
    return {k: set(v['kinds']) for k, v in found.items()}


def rows(schema, host, workspace):
    seen = observed(host, workspace)
    out = []
    for mname in sorted(schema['modules']):
        for meth, m in sorted(schema['modules'][mname].get('methods', {}).items()):
            if host not in m.get('hosts', []) or m.get('internal'):
                continue
            kinds = (seen or {}).get((mname, meth)) or {m['kind']}
            out += [(k, mname, meth) for k in sorted(kinds)]
    return out


class Surface:
    def __init__(self, out, host, client):
        self.OUT = out
        self.host = host
        # The kinds come from the host's sources, so without its checkout the
        # file cannot be regenerated or checked (generate.outputs skips it).
        self.client = client

    def splice(self, schema, text, workspace):
        m = BLOCK_RE.search(text)
        if not m:
            raise ValueError('%s has no `variable surface {` block' % self.OUT)
        # Each file keeps the indentation its block has (qt 8, ios 4).
        first = re.match(r'([ \t]*)\S', m.group(2) or '')
        pad = first.group(1) if first else m.group(1) + '    '
        body = ''.join('%s%-8s %-10s %s\n' % (pad, k, mod, meth)
                       for k, mod, meth in rows(schema, self.host, workspace))
        block = '%svariable surface {\n%s%s}\n' % (m.group(1), body, m.group(3))
        return text[:m.start()] + block + text[m.end():]

    def summary(self, schema, workspace):
        r = rows(schema, self.host, workspace)
        req = sum(1 for k, _m, _n in r if k == 'request')
        return '%d requests and %d notifies, the %s host\'s' % (req, len(r) - req, self.host)


QT = Surface(OUT_QT, 'desktop', 'anotherim-desktop')
IOS = Surface(OUT_IOS, 'swift', 'anotherim-swift')
