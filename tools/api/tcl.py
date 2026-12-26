"""Read the wire API off libtacky's Tcl sources.

What a frame ["module","method",{args},token?] reaches is decided in three
places, and this module reads all three the way they route:

  tacky/core/wire.tcl                `::tacky::core::wire::dispatch`: every frame becomes
                                   `tacky_call ::tacky::backend <module> <method> -k v ...`
  tacky/xmpp/client/installation.tcl       tacky_type: a `component X -public X` is a
                                   process-wide module (account, storage, ...);
                                   `method conn` fans five verbs out over the
                                   accounts and routes the rest; every
                                   other module goes through `delegate method
                                   *` to `_routeToClient`, i.e. to
                                   `[tacky::backend client -acc] <module> <method>`
  tacky/xmpp/client/client.tcl
                                   tacky_client: its `mods` list (each a
                                   tacky_<mod> component) plus conn, iq and bus

A module is a tacky::type or a plain TclOO class (`oo::class create`), read
alike: a class's `my X` is a type's `$self X`. A method is reachable over the
wire when its name starts with a lower-case letter (the tree's convention: an
upper-case first letter is private), TclOO is not told it is private
(`private method`, `method NAME -unexport`), and its argument list is exactly
`args` -- a frame always carries `-k v` pairs, and a positional parameter
would receive "-acc". `delegate method {m x} to c as y` adds `x` to module
`m`.

The reply kind is read off the body: a `tackymethod` answers -command itself
(tacky/xmpp/client/installation.tcl's macro), a plain method that reads its caller's -command or
-onerror (`dict get $args -command`, `$opts(-command)`, ...) answers it by
hand, and one that only forwards `{*}$args` answers the way its target does.
A `-command [mymethod ...]` the body hands an iq of its own is not an answer:
the caller's token is never heard of. Everything else is a notify: a token
sent to it is never answered.

generate(schema) writes tacky/core/methods.tcl, the method table the
dispatcher admits: `::tacky::core::wire::dispatch` refuses a frame whose (module,
method) is not in it, so a frame reaches exactly what the schema names: the
internal verbs (hooks, getters that return instead of answering, verbs that
take a command prefix such as `transfer request -progress`) and a type's own
instance methods (`configure`, `cget`, and `destroy`/`info` except where the
schema names them as wire verbs, `storage destroy`/`storage info`) are not
in it.
"""
import os
import re

# A type: a tacky::type (or snit::type), or a class TclOO makes itself.
TYPE_RE = re.compile(
    r'^(?:(?:snit|tacky)::type'
    r'|(?:::)?oo::(?:class|singleton|abstract|configurable)\s+create)'
    r'\s+(?:::)?(\S+)\s*\{', re.M)
# A method: `private` before it, or -export/-unexport/-private after its
# name, are TclOO's (Tcl 9) and say whether it is public.
METHOD_RE = re.compile(
    r'^    (?:(private)\s+)?(tackymethod|method)\s+(\{[^}]*\}|\S+)\s+'
    r'(?:(-export|-unexport|-private)\s+)?(\{[^}]*\}|\S+)', re.M)
# A plain TclOO method calls its own as `my X`, where a type's said `$self X`.
MY_RE = re.compile(r'(?<![\w$:])my\s')
DELEGATE_RE = re.compile(
    r'^    delegate method\s+(\{[^}]*\}|\S+)\s+(?:to\s+(\S+)(?:\s+as\s+(\S+))?|using\s+(.*))$',
    re.M)
COMPONENT_RE = re.compile(r'^    component\s+(\S+)(\s+-public\s+(\S+))?', re.M)
INSTALL_RE = re.compile(r'install\s+(\S+)\s+using\s+(\S+)')
EMIT_RE = re.compile(
    r'(?:\bemit\b|\(-emit\))\s+([a-z][a-z0-9_]*)\s+<([A-Za-z][A-Za-z0-9]*)>((?:[^\n]*\\\n)*[^\n]*)')
EMIT_KEY_RE = re.compile(r'(?<![\w$])-([a-z][A-Za-z0-9_]*)\b')
ARG_RES = [
    re.compile(r'dict\s+(?:get|exists|getdef|getwithdefault)\s+\$args\s+-([A-Za-z][A-Za-z0-9_-]*[A-Za-z0-9_])'),
    re.compile(r'\bopts\(-([A-Za-z][A-Za-z0-9_-]*[A-Za-z0-9_])\)'),
    re.compile(r'\$a\(-([A-Za-z][A-Za-z0-9_-]*[A-Za-z0-9_])\)'),
]
FORWARD_RE = re.compile(
    r'\$(client|self|backend|\w+)\s+([a-z]\w*)(?:\s+([A-Za-z]\w*))?\s+\{\*\}'
    r'(?:\$args|\[(?:dict\s+(?:set|remove|merge|replace)\s+\$?args|array\s+get\s+opts)[^\]]*\])')

# A read of the caller's own -command or -onerror: out of the argument dict
# (or a dict merged from it) or out of an array set from it.
READS_COMMAND_RE = re.compile(
    r'dict\s+(?:get|getdef|getwithdefault|exists)\s+\$\w+\s+-(?:command|onerror)\b'
    r'|\b\w+\(-(?:command|onerror)\)')


def reads_command(text):
    """Does a method body read the caller's -command or -onerror? Naming
    `-command` is not enough: `$client iq request ... -command [mymethod X]`
    is the iq's, and a method that only has that answers nobody."""
    return bool(READS_COMMAND_RE.search(text))


# Keys every frame may carry that are the transport's, not the method's.
TRANSPORT_KEYS = {'command', 'onerror'}


def strip(name):
    return name[1:-1].strip() if name.startswith('{') else name


def type_bodies(src):
    """-> {type name: body text} for every top-level tacky::type (or
    snit::type) and `oo::class create` (or singleton, abstract, configurable)."""
    out = {}
    for m in TYPE_RE.finditer(src):
        start = m.end()
        end = re.compile(r'^\}', re.M).search(src, start)
        out[m.group(1)] = src[start:end.start() if end else len(src)]
    return out


def method_bodies(body):
    """-> [(macro, name, arglist, text, hidden)] for the type's own methods;
    hidden when TclOO is told the method is not public (`private method`,
    `method -unexport`/`-private`). A body's `my X` reads as `$self X`."""
    marks = list(METHOD_RE.finditer(body))
    out = []
    for i, m in enumerate(marks):
        stop = marks[i + 1].start() if i + 1 < len(marks) else len(body)
        text = body[m.start():stop]
        close = re.compile(r'^    \}', re.M).search(text)
        if close:
            text = text[:close.end()]
        hidden = bool(m.group(1)) or m.group(4) in ('-unexport', '-private')
        out.append((m.group(2), strip(m.group(3)), strip(m.group(5)),
                    MY_RE.sub('$self ', text), hidden))
    return out


def comment_above(body, name):
    """The comment block directly above `method name`, as one string."""
    m = re.search(r'((?:^    #[^\n]*\n)+)^    (?:private\s+)?(?:tackymethod|method)\s+%s\s'
                  % re.escape(name), body, re.M)
    if not m:
        return ''
    lines = [l.strip()[1:].strip() for l in m.group(1).splitlines()]
    return ' '.join(l for l in lines if l)


class TclType:
    def __init__(self, name, path, body):
        self.name = name
        self.path = path
        self.body = body
        self.methods = {}      # wire name -> dict
        self.private = set()   # names not reachable over the wire
        self.components = {}   # component -> public name or None
        self.delegates = {}    # wire name -> (component, target)
        for macro, name_, arglist, text, hidden in method_bodies(body):
            if ' ' in name_:
                continue
            if name_[0].islower() and arglist == 'args' and not hidden:
                args = set()
                for rx in ARG_RES:
                    args |= set(rx.findall(text))
                fwd = [(a, b, c) for a, b, c in FORWARD_RE.findall(text)]
                self.methods[name_] = {
                    'macro': macro,
                    'args': sorted(args - TRANSPORT_KEYS),
                    'answers': macro == 'tackymethod' or reads_command(text),
                    'forwards': fwd,
                    'comment': comment_above(body, name_),
                    'text': text,
                }
            else:
                self.private.add(name_)
        # A body that hands $args to a private helper answering -command
        # (engine's) answers through it.
        helpers = {}
        for macro, name_, arglist, text, hidden in method_bodies(body):
            if (name_[:1].isupper() or hidden) and reads_command(text):
                helpers[name_] = True
        for info in self.methods.values():
            if info['answers']:
                continue
            for hm in re.finditer(r'\$self\s+(\w+)\b([^\n\]]*)', info['text']):
                if hm.group(1) in helpers and '$args' in hm.group(2):
                    info['answers'] = True
                    break
        for m in COMPONENT_RE.finditer(body):
            self.components[m.group(1)] = m.group(3)
        for m in DELEGATE_RE.finditer(body):
            name_ = strip(m.group(1))
            self.delegates[name_] = (m.group(2), m.group(3), m.group(4))


class TclTree:
    """The Tcl side of the API, as the frames reach it."""

    def __init__(self, tacky_dir):
        self.root = tacky_dir
        self.types = {}
        xmpp = os.path.join(tacky_dir, 'tacky', 'xmpp')
        first = os.path.join(xmpp, 'client', 'installation.tcl')
        files = [first] + sorted(
            (os.path.join(d, f) for d, _dirs, names in os.walk(xmpp) for f in names
             if f.endswith('.tcl') and os.path.join(d, f) != first
             and not d.startswith(os.path.join(xmpp, 'services'))),
            key=os.path.basename)
        self.sources = {}
        for path in files:
            src = open(path, encoding='utf-8').read()
            self.sources[path] = src
            for tname, body in type_bodies(src).items():
                self.types[tname] = TclType(tname, path, body)
        self._parts()
        self.modules = self._route()

    def _parts(self):
        """A module's verb that is one of its parts' (`install COMP using
        TYPE`): handed on whole, by a delegate or by a tackymethod whose body
        is `$COMP NAME {*}$args`, it takes and answers what the part's does."""
        for t in list(self.types.values()):
            installs = dict(INSTALL_RE.findall(t.body))
            for name, (comp, target, _using) in t.delegates.items():
                part = self.types.get(installs.get(comp))
                info = part and part.methods.get(target or name)
                if info and name[0].islower() and ' ' not in name and name not in t.methods:
                    t.methods[name] = info
            for name, info in t.methods.items():
                m = re.match(r'\s*\w+ \S+ \{args\} \{ \$(\w+) (\w+) \{\*\}\$args \}\n', info['text'])
                part = m and self.types.get(installs.get(m.group(1)))
                there = part and part.methods.get(m.group(2))
                if there:
                    t.methods[name] = dict(info, args=there['args'], comment=there['comment'],
                                           answers=info['answers'] or there['answers'])

    def rel(self, path):
        return os.path.relpath(path, self.root)

    def _route(self):
        """-> {wire module: [(scope, TclType)]} in routing order."""
        backend = self.types['tacky_type']
        tacky_src = self.sources[os.path.join(self.root, 'tacky', 'xmpp', 'client', 'installation.tcl')]
        installs = {}
        for m in INSTALL_RE.finditer(tacky_src):
            installs[m.group(1)] = m.group(2)
        mods = {}
        for comp, public in backend.components.items():
            tname = installs.get(comp)
            if public and tname in self.types:
                mods.setdefault(public, []).append(('process', self.types[tname]))
        client = self.types['tacky_client']
        m = re.search(r'set mods \{([^}]*)\}', client.body)
        for mod in m.group(1).split():
            mods.setdefault(mod, []).append(('account', self.types['tacky_' + mod]))
        for comp, tname in (('conn', 'conn'), ('iq', 'iq'),
                            ('bus', 'tacky_client_bus')):
            mods.setdefault(comp, []).append(('account', self.types[tname]))
        # `gateway resolve -acc` is the client's delegate to search.
        self.client_delegates = client.delegates
        self.tacky_delegates = backend.delegates
        return mods

    def verbs(self):
        """-> {(module, method): info} for every verb a frame can reach."""
        out = {}
        for mod, owners in self.modules.items():
            for scope, t in owners:
                for name, info in t.methods.items():
                    key = (mod, name)
                    if key in out:
                        out[key]['owners'].append(t.name)
                        continue
                    out[key] = dict(info, scope=scope, owners=[t.name],
                                    path=self.rel(t.path))
        # A type's own `info`/`destroy` on an instance, renamed by a delegate.
        for delegates, scope in ((self.tacky_delegates, 'process'),
                                 (self.client_delegates, 'account')):
            for name, (comp, target, using) in delegates.items():
                if using or ' ' not in name:
                    continue
                mod, verb = name.split()
                src = None
                for s, t in self.modules.get(comp, []) + self.modules.get(mod, []):
                    if target in t.methods or target in t.private:
                        src = t
                        break
                if src is None:
                    continue
                info = src.methods.get(target)
                if info is None:
                    info = {'macro': 'method', 'args': [], 'answers': False,
                            'forwards': [], 'comment': '', 'text': ''}
                    # A positional target (disco describe):
                    # read its body for the answer and the options anyway.
                    for macro, n, _a, text, _h in method_bodies(src.body):
                        if n == target:
                            args = set()
                            for rx in ARG_RES:
                                args |= set(rx.findall(text))
                            info = {'macro': macro, 'args': sorted(args - TRANSPORT_KEYS),
                                    'answers': macro == 'tackymethod' or reads_command(text),
                                    'forwards': [], 'comment': comment_above(src.body, target),
                                    'text': text}
                out[(mod, verb)] = dict(info, scope=scope, owners=[src.name],
                                        path=self.rel(src.path), delegate=target)
        # The backend's own fan-out verbs of `conn` (no -acc) answer nothing
        # (they return a count, which no -command ever hears); with -acc they
        # reach the connection's own method of the same name.
        tacky_src = self.sources[os.path.join(self.root, 'tacky', 'xmpp', 'client', 'installation.tcl')]
        m = re.search(r'method conn \{method args\} \{\s*if \{\$method ni \{([^}]*)\}',
                      tacky_src)
        self.conn_fanout = m.group(1).split() if m else []
        for verb in self.conn_fanout:
            key = ('conn', verb)
            base = out.get(key, {'macro': 'method', 'args': [], 'forwards': [],
                                 'comment': '', 'text': '', 'owners': ['tacky_type'],
                                 'path': 'tacky/xmpp/client/installation.tcl'})
            out[key] = dict(base, answers=False, scope='both', fanout=True)
        # `_routeToClient`'s own detour: the host's answers to `file
        # <Transfer>` (`file transfer_progress|transfer_done`) carry no -acc and
        # reach the backend's transfer object as `progress` / `done`.
        m = re.search(r'method _routeToClient \{module method args\} \{(.*?)^    \}', tacky_src, re.S | re.M)
        if m:
            for dm in re.finditer(r'\$module eq "(\w+)" && \$method in \{([^}]*)\}', m.group(1)):
                mod = dm.group(1)
                for verb in dm.group(2).split():
                    target = verb[len('transfer_'):] if verb.startswith('transfer_') else verb
                    tinfo = self.types['tacky_transfer'].methods.get(target)
                    if tinfo is None:
                        continue
                    out[(mod, verb)] = dict(tinfo, scope='process', owners=['tacky_transfer'],
                                            path=self.rel(self.types['tacky_transfer'].path),
                                            delegate=target)
        self._resolve_forwards(out)
        return out

    def _resolve_forwards(self, verbs):
        """A plain method that only forwards {*}$args answers as its target."""
        by_type = {}
        for (mod, verb), info in verbs.items():
            for owner in info['owners']:
                by_type.setdefault(owner, {})[verb] = info

        def target(owner_type, holder, a, b):
            if holder == 'client' and b and (a, b) in verbs:
                return verbs.get((a, b))
            if holder == 'client' and b and b[:1].isupper():
                # $client <module> <Internal> {*}$args: a capitalised
                # method of the module's type, no wire verb of its own.
                for _s, tt in self.modules.get(a, []):
                    for macro, n, _a, text, _h in method_bodies(tt.body):
                        if n == b:
                            return {'answers': macro == 'tackymethod' or reads_command(text)}
                return None
            if holder == 'client':
                # A tacky_client method of its own (change_password, unregister).
                return self.types['tacky_client'].methods.get(a)
            if holder == 'self' and not b:
                return by_type.get(owner_type, {}).get(a)
            if holder == 'self' and b:
                # $self <component> <method> {*}$args
                t = self.types.get(owner_type)
                comp_type = None
                if t and a in t.components:
                    for s, tt in self.modules.get(a, []):
                        comp_type = tt
                if comp_type:
                    return comp_type.methods.get(b)
            return None

        for _ in range(4):
            for (mod, verb), info in verbs.items():
                if info.get('answers') or info.get('fanout'):
                    continue
                for holder, a, b in info.get('forwards', []):
                    tgt = target(info['owners'][0], holder, a, b)
                    if tgt and tgt.get('answers'):
                        info['answers'] = True
                        break

    def events(self):
        """-> {(module, Event): set(arg keys)} for every literal emit."""
        out = {}
        paths = [p for p in self.sources]
        extra_dirs = [os.path.join(self.root, 'tacky', d) for d in ('media',)]
        for d in extra_dirs:
            if os.path.isdir(d):
                paths += [os.path.join(d, f) for f in sorted(os.listdir(d))
                          if f.endswith('.tcl')]
        for path in paths:
            src = self.sources.get(path) or open(path, encoding='utf-8').read()
            for m in EMIT_RE.finditer(src):
                mod, ev, rest = m.group(1), m.group(2), m.group(3)
                if mod in ('callback',):
                    continue
                keys = set(EMIT_KEY_RE.findall(rest.split(';')[0]))
                out.setdefault((mod, ev), set()).update(keys)
        return out


def reply_table(tacky_dir):
    """tacky::core::wire's -types and -schemas tables, parsed as Tcl lists."""
    path = os.path.join(tacky_dir, 'tacky', 'core', 'wire.tcl')
    src = open(path, encoding='utf-8').read()
    out = {}
    for opt in ('-types', '-schemas', '-argschemas'):
        m = re.search(re.escape(opt) + r' \{\n(.*?)\n    \}', src, re.S)
        table = {}
        if m:
            words = tcl_list(m.group(1))
            for i in range(0, len(words) - 1, 2):
                table[words[i]] = words[i + 1]
        out[opt[1:]] = table
    return out


def tcl_list(text):
    """Split a Tcl list (braces only, which is all these tables use)."""
    out, i, n = [], 0, len(text)
    while i < n:
        while i < n and text[i].isspace():
            i += 1
        if i >= n:
            break
        if text[i] == '{':
            depth, j = 1, i + 1
            while j < n and depth:
                depth += (text[j] == '{') - (text[j] == '}')
                j += 1
            out.append(text[i + 1:j - 1])
            i = j
        else:
            j = i
            while j < n and not text[j].isspace():
                j += 1
            out.append(text[i:j])
            i = j
    return out


# -- tacky/core/methods.tcl -----------------------------------------------------

OUT = 'tacky/core/methods.tcl'

WIDTH = 78


def wrap(words, indent):
    lines, line = [], indent
    for w in words:
        if line.strip() and len(line) + 1 + len(w) > WIDTH:
            lines.append(line)
            line = indent
        line += (' ' if line.strip() else '') + w
    if line.strip():
        lines.append(line)
    return lines


def arg_check(expr, types):
    """What dispatch can check of an argument's value: int, double, bool,
    list, list_int (of integers), list_dict (of objects) or dict, or None (a
    string, an enum, a union: anything goes)."""
    import api
    kind, inner = api.parse_type(expr)
    if kind == 'list':
        element = arg_check_parsed(inner, types)
        return {'int': 'list_int', 'dict': 'list_dict'}.get(element, 'list')
    return arg_check_parsed((kind, inner), types)


def arg_check_parsed(t, types):
    kind, inner = t
    if kind == 'list':
        return 'list'
    if kind == 'map':
        return 'dict'
    if kind == 'named':
        return 'dict' if types[inner]['kind'] == 'object' else None
    if kind == 'scalar':
        return {'int': 'int', 'timestamp_us': 'int', 'timestamp_ms': 'int', 'timestamp_s': 'int',
                'double': 'double', 'bool': 'bool', 'dict': 'dict'}.get(inner)
    return None


def jid_kind(expr):
    """How dispatch normalises an argument's JIDs: 'jid' for a JID, 'list'
    for a list of them, or None."""
    import api
    kind, inner = api.parse_type(expr)
    if kind == 'scalar' and inner == 'jid':
        return 'jid'
    if kind == 'list' and inner == ('scalar', 'jid'):
        return 'list'
    return None


def tcl_word(text):
    """A plain word as a Tcl list element: {} for the empty string."""
    if text == '':
        return '{}'
    if not re.match(r'^[A-Za-z0-9_.:/+-]+$', text):
        raise ValueError('setting default %r is not a plain word' % text)
    return text


def generate(schema):
    import api
    types = schema.get('types', {})
    methods = [(mname, n, m) for mname in sorted(schema['modules'])
               for n, m in sorted(schema['modules'][mname].get('methods', {}).items())
               if not m.get('internal')]
    L = []
    w = L.append
    w('# GENERATED by tools/api/tcl.py from schema/tacky.schema.json. Do not edit:')
    w('# change the schema and run `make gen-api` (check-api fails on a stale copy).')
    w('#')
    w('# methods: the (module, method) pairs a frame may name, every method of')
    w('# the schema that is not `internal`. ::tacky::core::wire::dispatch refuses any')
    w('# other pair, so a host cannot reach a Tcl hook, a verb that takes a')
    w("# command prefix, or a type's configure/cget/destroy/info on a module")
    w("# (`storage destroy` and `storage info` are the schema's own verbs).")
    w('# required: the arguments a frame must carry. argtypes: the arguments')
    w('# whose value dispatch checks (int, double, bool, list, list_int, list_dict, dict).')
    w('# jidargs: the arguments typed jid (jid) or list<jid> (list), each JID')
    w('# of which tacky_call hands the method as `jid norm` writes it.')
    w('# settings: the setting keys the schema types, each its type, default and')
    w('# bounds (min/max of an int, values of an enum); `setting set` refuses a')
    w('# value outside them (setting.tcl tacky_setting_check).')
    w('namespace eval ::tacky::core::wire {')
    w('    variable methods {')
    for mname in sorted(schema['modules']):
        names = [n for mod, n, _ in methods if mod == mname]
        if not names:
            continue
        w('        %s {' % mname)
        L.extend(wrap(names, ' ' * 12))
        w('        }')
    w('    }')
    w('    variable required {')
    for mname, n, m in methods:
        req = sorted(a for a, d in m.get('args', {}).items() if d.get('required'))
        if req:
            w('        %s/%s {%s}' % (mname, n, ' '.join(req)))
    w('    }')
    w('    variable argtypes {')
    for mname, n, m in methods:
        checks = [(a, arg_check(d['type'], types)) for a, d in sorted(m.get('args', {}).items())]
        checks = ['%s %s' % (a, c) for a, c in checks if c]
        if checks:
            w('        %s/%s {%s}' % (mname, n, ' '.join(checks)))
    w('    }')
    w('    variable jidargs {')
    for mname, n, m in methods:
        jids = [(a, jid_kind(d['type'])) for a, d in sorted(m.get('args', {}).items())]
        jids = ['%s %s' % (a, k) for a, k in jids if k]
        if jids:
            w('        %s/%s {%s}' % (mname, n, ' '.join(jids)))
    w('    }')
    w('    variable settings {')
    for key, st in api.settings_table(schema):
        words = ['type', st['type'], 'default', tcl_word(st['default']), 'scope', st['scope']]
        if st['type'] == 'int':
            words += ['min', str(st['min']), 'max', str(st['max'])]
        if st['type'] == 'enum':
            words += ['values', '{%s}' % ' '.join(st['values'])]
        w('        %s {%s}' % (key, ' '.join(words)))
    w('    }')
    w('}')
    return '\n'.join(L) + '\n'
