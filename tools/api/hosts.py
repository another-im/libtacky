"""Read the frames each host sends off its own sources.

Every scanner returns {(module, method): {kind, ...}} where kind is the
strongest use seen: `request` when any call site waits for a reply, else
`notify`. A host may send a request-kind method as a notify (it drops the
reply); the other way round it waits for a reply that never comes.

  desktop          anotherim-desktop/backend/*.{cpp,h}   TackyApi::<module>::<method>
                                                          (generated/TackyApi.h) and
                                                          any string-built frame left
  desktop-android  anotherim-desktop/android/**/*.java   TackyFrames.<builder>(...)
                                                          and frame("module","method",...)
  swift            anotherim-swift/**/*.swift            backend.request/notify literals
                                                          and the generated TackyWire
  web              anotherim-web/ui/src/**/*.ts          backend.request/notify and
                                                          the feature files' helpers
  web-android      anotherim-web/src-tauri/gen/android/**/*.kt   frame(...)

A call site whose module or method is not a literal and is not one of the
helpers read below is reported as unresolved, so a new helper cannot hide a
method from the check.
"""
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
TOOLS = os.path.dirname(HERE)


def merge(found, module, method, kind, where, keys=()):
    """`kind` ends up the strongest use; `kinds` keeps every one, which is what
    the surface files record (tools/api/gen_surface.py)."""
    entry = found.setdefault((module, method), {'kind': kind, 'kinds': set(), 'where': set(),
                                                'keys': set()})
    entry['kinds'].add(kind)
    if kind == 'request':
        entry['kind'] = 'request'
    entry['where'].add(where)
    entry['keys'] |= set(keys)


# -- desktop (Qt C++) -------------------------------------------------------

class qt:
    """Reading a string-built frame's module and method off the C++ (what
    tools/qt-surface.py did until the surface was generated, 2026-09-29)."""

    # Modules named through a file-scope constant rather than a literal
    # (`const auto kAdhoc = QStringLiteral("adhoc");`) are read off each
    # file's own declarations; these are the fallback for a constant declared
    # elsewhere than the file that uses it.
    CONSTANTS = {'kStorage': 'storage', 'kRegister': 'register'}
    CONSTANT_RE = re.compile(
        r'\bconst\s+(?:auto|QString)\s+(k[A-Za-z0-9_]+)\s*=\s*'
        r'(?:QStringLiteral|QLatin1String)\(\s*"([^"]*)"\s*\)')

    @staticmethod
    def constants(src):
        table = dict(qt.CONSTANTS)
        for m in qt.CONSTANT_RE.finditer(src):
            table[m.group(1)] = m.group(2)
        return table

    @staticmethod
    def split_args(inner):
        parts, depth, cur = [], 0, ''
        for ch in inner:
            if ch in '([{':
                depth += 1
            elif ch in ')]}':
                depth -= 1
            if ch == ',' and depth == 0:
                parts.append(cur)
                cur = ''
            else:
                cur += ch
        parts.append(cur)
        return [p.strip() for p in parts]

    @staticmethod
    def literal(expr, table=None):
        m = re.fullmatch(r'(?:QStringLiteral|QLatin1String)?\(?\s*"([^"]*)"\s*\)?', expr)
        if m:
            return m.group(1)
        return (table if table is not None else qt.CONSTANTS).get(expr.strip())


# `m_backend->call(...)` is TackyBackend::call, a request with its reply
# routed (2026-09-28). None is left in the client since its frames moved onto
# the generated bindings (2026-09-29); the reader stays so a string-built frame
# cannot come back unseen.
QT_CALL_RE = re.compile(r'(?:->|\.)\s*(call|request|notify)\s*\(')
QT_FUNC_RE = re.compile(r'^[A-Za-z][\w:<>,\s\*&]*?\b(\w+)::(~?\w+)\s*\(([^)]*)\)', re.M)
QT_EXTRA_CONSTANTS = {'kSetting': 'setting'}


def _paren(src, start):
    """The text between the ( ending at `start` and its partner."""
    i, depth = start, 1
    while i < len(src) and depth:
        depth += (src[i] == '(') - (src[i] == ')')
        i += 1
    return src[start:i - 1], i


def _param_names(params):
    names = []
    for p in params.split(','):
        p = p.split('=')[0].strip()
        m = re.search(r'(\w+)\s*$', p)
        names.append(m.group(1) if m else '')
    return names


def _qt_keys(text, table):
    """The keys of the QVariantMap initialisers in `text`: {"k", v} pairs."""
    keys = re.findall(r'\{\s*(?:QStringLiteral|QLatin1String)\(\s*"([a-z][A-Za-z_0-9]*)"\s*\)\s*,', text)
    for k in re.findall(r'\{\s*(k[A-Z]\w*)\s*,', text):
        if k in table:
            keys.append(table[k])
    return keys


def scan_desktop(client_dir):
    """-> (found, unresolved). Helpers that pass a module or method through
    (`ChatModel::tell(method, ...)`) are resolved from their callers in the
    same file, recursively, so no table has to be kept by hand."""
    backend = os.path.join(client_dir, 'backend')
    if not os.path.isdir(backend):
        return None, []
    found, unresolved = {}, []
    api_names = _desktop_api_names()
    for name in sorted(os.listdir(backend)):
        if not name.endswith(('.cpp', '.h')):
            continue
        if name.startswith('tst_') or name in ('ChatPageTest.h', 'FakeWire.h',
                                               'TackyBackend.cpp', 'TackyBackend.h'):
            continue
        src = open(os.path.join(backend, name), encoding='utf-8').read()
        table = dict(QT_EXTRA_CONSTANTS)
        table.update(qt.constants(src))
        for m in re.finditer(r'\bconst\s+QLatin1String\s+(k\w+)\s*\(\s*"([^"]*)"\s*\)', src):
            table[m.group(1)] = m.group(2)
        funcs = [(m.start(), m.group(1), m.group(2), _param_names(m.group(3)))
                 for m in QT_FUNC_RE.finditer(src)]

        def enclosing(pos):
            best = None
            for start, cls, fn, params in funcs:
                if start < pos:
                    best = (cls, fn, params)
            return best

        # pending: (kind, module expr or literal, method expr or literal, pos)
        def sites():
            for m in QT_CALL_RE.finditer(src):
                inner, _end = _paren(src, m.end())
                parts = qt.split_args(inner)
                if len(parts) < 2:
                    continue
                kind = 'notify' if m.group(1) == 'notify' else 'request'
                # The args map only: a call()'s callbacks build maps of their own.
                keys = _qt_keys(parts[2] if len(parts) > 2 else '', table)
                yield kind, parts[0], parts[1], m.start(), keys

        def resolve(kind, mod_expr, meth_expr, pos, keys, depth=0):
            mod = qt.literal(mod_expr, table)
            meth = qt.literal(meth_expr, table)
            if mod and meth:
                merge(found, mod, meth, kind, name, keys)
                return
            tern = re.fullmatch(r'.*\?\s*(QStringLiteral\("\w+"\))\s*:\s*(QStringLiteral\("\w+"\))',
                                meth_expr.strip(), re.S)
            if mod and tern:
                for alt in tern.groups():
                    merge(found, mod, qt.literal(alt, table), kind, name, keys)
                return
            tern = re.fullmatch(r'.*\?\s*(QStringLiteral\("\w+"\))\s*:\s*(QStringLiteral\("\w+"\))',
                                mod_expr.strip(), re.S)
            if tern and not meth:
                t2 = re.fullmatch(r'.*\?\s*(QStringLiteral\("\w+"\))\s*:\s*(QStringLiteral\("\w+"\))',
                                  meth_expr.strip(), re.S)
                if t2:
                    for a, b in zip(tern.groups(), t2.groups()):
                        merge(found, qt.literal(a, table), qt.literal(b, table), kind, name, keys)
                    return
            enc = enclosing(pos)
            if enc is None or depth > 3:
                unresolved.append('%s: %s(%s, %s)' % (name, kind, mod_expr, meth_expr))
                return
            cls, fn, params = enc
            idx_mod = params.index(mod_expr.strip()) if not mod and mod_expr.strip() in params else None
            idx_meth = params.index(meth_expr.strip()) if not meth and meth_expr.strip() in params else None
            if (not mod and idx_mod is None) or (not meth and idx_meth is None):
                unresolved.append('%s: %s::%s sends %s(%s, %s)' % (name, cls, fn, kind, mod_expr, meth_expr))
                return
            callers = 0
            for m in re.finditer(r'(?<![\w:>.])' + re.escape(fn) + r'\s*\(', src):
                if any(start == m.start() or src.rfind('::', 0, m.start()) == m.start() - 2
                       for start, _c, f, _p in funcs if f == fn):
                    continue
                if src[m.start() - 2:m.start()] == '::':
                    continue
                inner, _end = _paren(src, m.end())
                args = qt.split_args(inner)
                me = args[idx_meth] if idx_meth is not None and idx_meth < len(args) else meth_expr
                mo = args[idx_mod] if idx_mod is not None and idx_mod < len(args) else mod_expr
                callers += 1
                rest = [a for i, a in enumerate(args) if i not in (idx_mod, idx_meth)]
                more = _qt_keys(','.join(rest), table)
                resolve(kind, mo, me, m.start(), keys + more, depth + 1)
            if not callers:
                unresolved.append('%s: %s::%s has no caller in the file' % (name, cls, fn))

        for kind, mo, me, pos, keys in list(sites()):
            resolve(kind, mo, me, pos, keys)
        _scan_desktop_api(src, name, api_names, found, unresolved)
    return found, unresolved


# The generated bindings (backend/generated/TackyApi.h, tools/api/gen_cpp.py).
# `TackyApi::<module>::<method>` is a method as a value and
# `TackyApi::<module>::<Method>Args` its argument struct. A value's use is the
# call it is an argument of: TackyApi::call or ::request (a request),
# TackyApi::tell (a notify), or a helper of the same file whose
# `TackyApi::...Method` parameter goes to one of those three
# (`ChatModel::tell`, `MucRoomModel::sendAction`). An Args struct counts with
# the schema's kind; the compiler holds it to its method.
QT_API_REF_RE = re.compile(r'\bTackyApi\s*::\s*(\w+)\s*::\s*(\w+)\b')
QT_API_SEND = {'call': 'request', 'request': 'request', 'tell': 'notify'}
QT_API_HELPER_RE = re.compile(
    r'^[A-Za-z][\w:<>,\s\*&]*?\b\w+::(\w+)\s*\(([^)]*\bTackyApi::(?:Request|Notify)?Method\b[^)]*)\)\s*(?:const\s*)?\{',
    re.M)


def _desktop_api_names():
    import gen_cpp
    import schema as S
    sch = S.load()
    kinds = {(m, n): e['kind'] for m, mod in sch['modules'].items()
             for n, e in mod.get('methods', {}).items()}
    return {k: (v, kinds[v]) for k, v in gen_cpp.names(sch).items()}


def _enclosing_call(src, pos):
    """The name of the innermost call whose parentheses hold `pos`, and
    whether it is spelled TackyApi::<name>."""
    depth, i = 0, pos - 1
    while i >= 0:
        c = src[i]
        if c == ')':
            depth += 1
        elif c == '(':
            if depth == 0:
                m = re.search(r'((?:TackyApi\s*::\s*)?)(\w+)\s*$', src[:i])
                return (m.group(2), bool(m.group(1))) if m else (None, False)
            depth -= 1
        elif c in ';}' and depth == 0:
            return None, False
        i -= 1
    return None, False


def _desktop_api_helpers(src):
    """{helper name: kind} for the file's functions that take a TackyApi
    method value and send it."""
    defs = []
    for m in QT_API_HELPER_RE.finditer(src):
        params = [p for p in m.group(2).split(',') if 'TackyApi::' in p and 'Method' in p]
        body, _end = _brace(src, m.end())
        defs.append((m.group(1), [_param_names(p)[0] for p in params], body))
    out = {}
    # A helper may hand its method to another helper (ChatModel::issueGoto to
    # issuePage), so the table is grown until nothing changes.
    for _round in range(4):
        for fn, pnames, body in defs:
            for pname in pnames:
                p = re.escape(pname)
                for c in re.finditer(r'\bTackyApi\s*::\s*(call|request|tell)\s*\(\s*[^,()]+,\s*' + p + r'\b',
                                     body):
                    if out.get(fn) != 'request':
                        out[fn] = QT_API_SEND[c.group(1)]
                for c in re.finditer(r'(?<![\w:.>])(\w+)\s*\(([^;]*?)\b' + p + r'\b', body):
                    kind = out.get(c.group(1))
                    if kind and c.group(1) != fn and out.get(fn) != 'request':
                        out[fn] = kind
    return out


def _brace(src, start):
    """The text between the { ending at `start` and its partner."""
    i, depth = start, 1
    while i < len(src) and depth:
        depth += (src[i] == '{') - (src[i] == '}')
        i += 1
    return src[start:i - 1], i


def _scan_desktop_api(src, name, api_names, found, unresolved):
    helpers = _desktop_api_helpers(src)
    for m in QT_API_REF_RE.finditer(src):
        ns, ident = m.group(1), m.group(2)
        if ident[:1].isupper() and ident.endswith('Event'):
            continue  # an event's decoder, not a frame the client sends
        hit = api_names.get((ns, ident))
        if hit is None:
            if ident in ('RequestMethod', 'NotifyMethod', 'Method'):
                continue
            # Under its C++ spelling, which check.py reports as unknown.
            merge(found, 'TackyApi::' + ns, ident, 'request', name)
            continue
        (module, method), schema_kind = hit
        if ident.endswith('Args'):
            merge(found, module, method, schema_kind, name)
            continue
        fn, qualified = _enclosing_call(src, m.start())
        if qualified and fn in QT_API_SEND:
            kind = QT_API_SEND[fn]
        elif fn in helpers:
            kind = helpers[fn]
        else:
            unresolved.append('%s: TackyApi::%s::%s is not an argument of TackyApi::call/request/tell '
                              'or of a helper that sends it' % (name, ns, ident))
            continue
        merge(found, module, method, kind, name)


# -- swift ------------------------------------------------------------------

def scan_swift(client_dir):
    if not os.path.isdir(os.path.join(client_dir, 'AnotherIM', 'Tacky')):
        return None
    found = {}
    for kind, module, method in scan_swift_literals(client_dir):
        merge(found, module, method, kind, 'AnotherIM')
    for key, use in scan_swift_wire(client_dir).items():
        for kind in use['kinds']:
            merge(found, key[0], key[1], kind, 'AnotherIM')
    return found


# The generated builders (AnotherIM/Tacky/Generated/TackyWire.swift, from
# tools/api/gen_swift.py): `TackyWire.<Module>.<method>(` builds the frame of
# the schema's kind; `backend.tell(TackyWire...)` or `.asNotify` after it sends
# a request-kind method as a notify.
SWIFT_WIRE_RE = re.compile(r'\bTackyWire\s*\.\s*([A-Z]\w*)\s*\.\s*`?([A-Za-z_]\w*)`?\s*\(')
SWIFT_TELL_RE = re.compile(r'\btell\s*\(\s*$')


def scan_swift_wire(client_dir):
    """-> {(module, method): {kind, where, keys}} for the generated call
    shape; a builder the schema does not have lands under its Swift spelling
    (`TackyWire.Foo`, `bar`), which check.py reports as unknown."""
    import gen_swift
    import schema as S
    table = {}
    for mname, mod in S.load()['modules'].items():
        for meth, m in mod.get('methods', {}).items():
            table[(gen_swift.swift_module(mname), gen_swift.swift_method(meth))] = (mname, meth, m['kind'])
    found = {}
    for base, dirs, names in os.walk(client_dir):
        dirs[:] = [d for d in dirs if not d.startswith('.') and d not in ('Generated', 'another-tacky')
                   and 'Tests' not in d]
        for name in sorted(names):
            if not name.endswith('.swift'):
                continue
            path = os.path.join(base, name)
            src = open(path, encoding='utf-8').read()
            rel = os.path.relpath(path, client_dir)
            for m in SWIFT_WIRE_RE.finditer(src):
                hit = table.get((m.group(1), m.group(2)))
                if hit is None:
                    merge(found, 'TackyWire.' + m.group(1), m.group(2), 'request', rel)
                    continue
                module, method, kind = hit
                _inner, end = _paren(src, m.end())
                if SWIFT_TELL_RE.search(src[max(0, m.start() - 40):m.start()]) \
                        or re.match(r'\s*\.\s*asNotify\b', src[end:]):
                    kind = 'notify'
                merge(found, module, method, kind, rel)
    return found


# Every `backend.request("module", "method", ...)` and `backend.notify(...)`
# literal in the Swift (what tools/ios-surface.py read until 2026-09-29).
SWIFT_CALL_RE = re.compile(
    r'\bbackend\s*\.\s*(request|notify)\s*\(\s*"([A-Za-z0-9_]+)"\s*,\s*"([A-Za-z0-9_<>]+)"')


def scan_swift_literals(client_dir):
    """-> set of (kind, module, method)"""
    found = set()
    for base, _dirs, names in os.walk(client_dir):
        if '/.' in base or '/another-tacky' in base or 'Tests' in base:
            continue
        for name in sorted(names):
            if not name.endswith('.swift'):
                continue
            src = open(os.path.join(base, name), encoding='utf-8').read()
            for m in SWIFT_CALL_RE.finditer(src):
                found.add((m.group(1), m.group(2), m.group(3)))
    return found


# -- Java / Kotlin frame builders ------------------------------------------

# The generated builders (anotherim-desktop's android/.../generated/
# TackyFrames.java, tools/api/gen_java.py): `TackyFrames.<module><Method>(`,
# always three elements, so a notify.
JVM_BUILDER_RE = re.compile(r'\bTackyFrames\s*\.\s*([a-z]\w*)\s*\(')

JVM_FRAME_RE = re.compile(r'\bframe\s*\(\s*"([A-Za-z0-9_]+)"\s*,\s*"([A-Za-z0-9_]+)"([^;]*)')
JVM_ARRAY_RE = re.compile(
    r'JSONArray\(\)\s*\.put\(\s*"([A-Za-z0-9_]+)"\s*\)\s*\.put\(\s*"([A-Za-z0-9_]+)"\s*\)')


def scan_jvm(root, exts):
    if not os.path.isdir(root):
        return None
    import gen_java
    import schema as S
    builders = gen_java.names(S.load())
    found = {}
    for base, dirs, names in os.walk(root):
        dirs[:] = [d for d in dirs if d not in ('build', '.gradle', 'generated')]
        for name in sorted(names):
            if not name.endswith(exts):
                continue
            path = os.path.join(base, name)
            src = open(path, encoding='utf-8').read()
            rel = os.path.relpath(path, root)
            for m in JVM_FRAME_RE.finditer(src):
                keys = re.findall(r'"([a-z][A-Za-z0-9_]*)"\s*,', m.group(3))
                # Every builder in the shells writes three elements: no token.
                merge(found, m.group(1), m.group(2), 'notify', rel, keys)
            for m in JVM_ARRAY_RE.finditer(src):
                merge(found, m.group(1), m.group(2), 'notify', rel)
            for m in JVM_BUILDER_RE.finditer(src):
                if m.group(1) == 'frame':
                    continue  # the generic builder: its caller names the method
                hit = builders.get(m.group(1))
                # A builder the schema lacks lands under its Java spelling.
                module, method = hit if hit else ('TackyFrames', m.group(1))
                merge(found, module, method, 'notify', rel)
    return found


def scan_desktop_android(client_dir):
    return scan_jvm(os.path.join(client_dir, 'android'), ('.java', '.kt'))


def scan_web_android(client_dir):
    return scan_jvm(os.path.join(client_dir, 'src-tauri', 'gen', 'android'), ('.kt', '.java'))


# -- web (TypeScript) -------------------------------------------------------

TS_STR = r"'([A-Za-z0-9_]+)'"
# backend.request<T>('module', 'method' ...) and backend.notify('module', 'method' ...)
TS_CALL_RE = re.compile(
    r'\b(request|notify)\s*(?:<(?:[^<>]|<[^<>]*>)*>)?\(\s*' + TS_STR + r'\s*,\s*' + TS_STR)
# Any call on a backend with a non-literal module or method: must be a helper.
TS_ANY_RE = re.compile(
    r'\bbackend\s*\.\s*(request|notify)\s*(?:<(?:[^<>]|<[^<>]*>)*>)?\(\s*([^,)]+)\s*,\s*([^,)]+)')
# A helper: a function or arrow with a `method: string` parameter (and maybe
# `module: string`) whose body sends backend.X(<module>, method, ...).
TS_HELPER_DEF_RE = re.compile(
    r'(#?[A-Za-z_]\w*)\s*(?:=\s*(?:async\s*)?)?(?:<[^>()]*>)?\(((?:[^()]|\([^()]*\))*?\bmethod\s*:\s*string(?:[^()]|\([^()]*\))*)\)')
# The generated wire (protocol/generated/api.ts): `wire.<module>.<method>(`
# sends the schema's kind, `wire.tell.<module>.<method>(` a notify.
TS_WIRE_RE = re.compile(r'\bwire\s*\.\s*(tell\s*\.\s*)?([a-z]\w*)\s*\.\s*([a-z]\w*)\s*(?:<(?:[^<>]|<(?:[^<>]|<[^<>]*>)*>)*>)?\(')
TS_EVENT_RE = re.compile(r'\bbackend\s*\.\s*on\(\s*' + TS_STR + r'\s*,\s*' + TS_STR)

# Call sites no regex can read: (file, what the site names) -> the frames it
# may send. Each is a ternary or a table in the file named. None today.
TS_DYNAMIC = {}


def _ts_files(src_dir):
    for base, dirs, names in os.walk(src_dir):
        dirs[:] = [d for d in dirs if d not in ('mock', 'generated')]
        for name in sorted(names):
            if name.endswith('.ts') and not name.endswith('.d.ts'):
                yield os.path.join(base, name)


def _split_ts(inner):
    parts, depth, cur, quote = [], 0, '', None
    for ch in inner:
        if quote:
            cur += ch
            if ch == quote:
                quote = None
            continue
        if ch in "'`\"":
            quote = ch
        elif ch in '([{<':
            depth += 1
        elif ch in ')]}>':
            depth -= 1
        if ch == ',' and depth == 0:
            parts.append(cur.strip())
            cur = ''
        else:
            cur += ch
    if cur.strip():
        parts.append(cur.strip())
    return parts


def _ts_keys(src, pos, first=False):
    """The keys of the object literal that is the call's next argument (or,
    with first, its first: `pos` is at the call's open paren)."""
    m = re.match(r'\(\s*\{' if first else r'\s*,\s*\{', src[pos:])
    if not m:
        return []
    i, depth, start = pos + m.end(), 1, pos + m.end()
    while i < len(src) and depth:
        depth += (src[i] in '{([') - (src[i] in '})]')
        i += 1
    body = src[start:i - 1]
    flat, depth = '', 0
    for ch in body:
        if ch in '{([':
            depth += 1
        elif ch in '})]':
            depth -= 1
        elif depth == 0:
            flat += ch
    keys = []
    for part in flat.split(','):
        part = part.strip()
        if not part or part.startswith('...'):
            continue
        km = re.match(r"^'?([A-Za-z_][\w-]*)'?\s*(?::|$)", part)
        if km:
            keys.append(km.group(1))
    return keys


def _helpers(src):
    """-> {helper name: (kind, module or None, method index, module index)}."""
    out = {}
    for m in TS_HELPER_DEF_RE.finditer(src):
        name = m.group(1)
        params = [p.split(':')[0].strip().lstrip('.') for p in _split_ts(m.group(2))]
        if 'method' not in params:
            continue
        body = src[m.end():m.end() + 700]
        call = re.search(r'backend\s*\.?\s*(?:\n\s*)?\.?(request|notify)\s*(?:<(?:[^<>]|<[^<>]*>)*>)?\(\s*'
                         r"(?:'([A-Za-z0-9_]+)'|module)\s*,\s*method\b", body)
        if not call:
            continue
        idx_mod = params.index('module') if call.group(2) is None and 'module' in params else None
        if call.group(2) is None and idx_mod is None:
            continue
        out[name] = (call.group(1), call.group(2), params.index('method'), idx_mod)
    return out


def _schema_kinds():
    import schema as S
    kinds = {}
    for mname, mod in S.load()['modules'].items():
        for meth, m in mod.get('methods', {}).items():
            kinds[(mname, meth)] = m['kind']
    return kinds


def scan_web(client_dir):
    src_dir = os.path.join(client_dir, 'ui', 'src')
    if not os.path.isdir(src_dir):
        return None, None, None
    found, events, unresolved = {}, {}, []
    kinds = _schema_kinds()
    modules = {m for m, _ in kinds}
    for path in _ts_files(src_dir):
        rel = os.path.relpath(path, src_dir)
        src = open(path, encoding='utf-8').read()
        helpers = _helpers(src)
        for m in TS_WIRE_RE.finditer(src):
            if m.group(2) == 'tell' and not m.group(1):
                continue
            key_ = (m.group(2), m.group(3))
            if key_[0] not in modules:
                continue  # another `wire` (a form's), not the generated one; tsc checks that one
            kind = 'notify' if m.group(1) else kinds.get(key_, 'request')
            merge(found, key_[0], key_[1], kind, rel, _ts_keys(src, m.end() - 1, first=True))
        for m in TS_CALL_RE.finditer(src):
            # `#request('omemo', ...)` style helpers of one argument are read
            # below; a two-literal call is a frame whatever the callee is called.
            merge(found, m.group(2), m.group(3), m.group(1), rel, _ts_keys(src, m.end()))
        for hname, (kind, module, i_meth, i_mod) in helpers.items():
            for m in re.finditer(r'(?<![\w#])' + re.escape(hname) + r'\s*(?:<(?:[^<>]|<[^<>]*>)*>)?\(', src):
                if src[m.start() - 1:m.start()] == '.' and src[m.start() - 5:m.start()] != 'this.':
                    continue
                inner, _end = _paren(src, m.end())
                args = _split_ts(inner)
                if len(args) <= i_meth:
                    continue
                me = re.fullmatch(TS_STR, args[i_meth])
                mo = module if i_mod is None else (
                    re.fullmatch(TS_STR, args[i_mod]).group(1)
                    if i_mod < len(args) and re.fullmatch(TS_STR, args[i_mod]) else None)
                if me and mo:
                    merge(found, mo, me.group(1), kind, rel)
        for m in TS_ANY_RE.finditer(src):
            mod, meth = m.group(2).strip(), m.group(3).strip()
            lit = re.fullmatch(r"'[A-Za-z0-9_]+'", mod) and re.fullmatch(r"'[A-Za-z0-9_]+'", meth)
            if lit:
                continue
            if meth == 'method' and (mod == 'module' or re.fullmatch(r"'[A-Za-z0-9_]+'", mod)) \
                    and any(0 <= m.start() - d.end() <= 700 for d in TS_HELPER_DEF_RE.finditer(src)
                            if d.group(1) in helpers):
                # The body of a helper read above; the helper's callers count.
                continue
            key = (rel, meth)
            if key in TS_DYNAMIC:
                for kind, module, method in TS_DYNAMIC[key]:
                    merge(found, module, method, kind, rel)
                continue
            unresolved.append('%s: backend.%s(%s, %s, ...)' % (rel, m.group(1), mod, meth))
        for m in TS_EVENT_RE.finditer(src):
            events.setdefault((m.group(1), m.group(2).strip('<>')), set()).add(rel)
    return found, events, unresolved


def scan_web_mock(client_dir):
    """The mock transport's answers: 'module.method' case labels."""
    mock = os.path.join(client_dir, 'ui', 'src', 'protocol', 'mock')
    if not os.path.isdir(mock):
        return None
    out = {}
    for name in sorted(os.listdir(mock)):
        if not name.endswith('.ts'):
            continue
        src = open(os.path.join(mock, name), encoding='utf-8').read()
        for m in re.finditer(r"(?:case\s+|^\s*)'([a-z][a-z0-9_]*)\.([A-Za-z][A-Za-z0-9_]*)'\s*[:,]",
                             src, re.M):
            out.setdefault((m.group(1), m.group(2)), set()).add(name)
    return out


def scan_all(workspace):
    import schema as S
    d = S.where
    web, web_events, web_unresolved = scan_web(d('anotherim-web'))
    desktop, desktop_unresolved = scan_desktop(d('anotherim-desktop'))
    return {
        'hosts': {
            'desktop': desktop,
            'desktop-android': scan_desktop_android(d('anotherim-desktop')),
            'swift': scan_swift(d('anotherim-swift')),
            'web': web,
            'web-android': scan_web_android(d('anotherim-web')),
        },
        'web_events': web_events,
        'unresolved': {'web': web_unresolved or [], 'desktop': desktop_unresolved},
        'web_mock': scan_web_mock(d('anotherim-web')),
    }
