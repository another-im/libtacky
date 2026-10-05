"""Swift bindings for anotherim-swift, from schema/tacky.schema.json.

    anotherim-swift/AnotherIM/Tacky/Generated/TackyWire.swift

Three namespaces, each an enum with no cases:

  TackyTypes   the schema's enums (String-backed, with an `init(wire:)` that
               takes any word) and its object types as plain structs read off
               a `JSONValue` the way Wire.swift reads its rows (lenient: a
               number may arrive as a string), Codable through `JSONValue`;
               the event argument structs, each with its `TackyEventName`
  TackyWire    one enum per module with a static builder per method (internal
               ones left out) returning the frame: a `TackyNotifyFrame`, or a
               `TackyRequestFrame<Reply>` whose type parameter is the reply
  (top level)  `TackyWireValue`, the frame types, and the `TackyBackend`
               extension that sends a frame: `request` (the reply as a
               `JSONValue`), `call` (decoded), `notify`, and `tell` (a
               request-kind method sent as a notify, its reply dropped)

tools/api/hosts.py reads `TackyWire.<Module>.<method>(` call sites back with
the names `swift_module`/`swift_method` below, so `hosts` stays derived.
tools/api/swift_lint.py checks the output (there is no Swift compiler in the
build image).
"""
import re

import schema as S

OUT = 'anotherim-swift/AnotherIM/Tacky/Generated/TackyWire.swift'
# The host it serves (schema.HOSTS): generate.outputs skips a frozen one.
host = 'swift'

# Keywords that cannot be a bare identifier in a declaration.
KEYWORDS = frozenset('''
associatedtype class deinit enum extension fileprivate func import init inout
internal let open operator private precedencegroup protocol public rethrows
static struct subscript typealias var break case catch continue default defer
do else fallthrough for guard if in repeat return throw switch where while Any
as await false is nil self Self super throws true try _ Type Protocol some any
'''.split())
# Names that mean something after a dot even in backticks (`x.self` is x,
# `T.Type` a metatype, `T.init` the initializer): renamed, not escaped.
POSTFIX = frozenset(['self', 'Self', 'Type', 'Protocol', 'init'])

SCALAR_SWIFT = {
    'string': 'String', 'jid': 'String', 'int': 'Int', 'double': 'Double',
    'bool': 'Bool', 'timestamp_us': 'Int64', 'timestamp_ms': 'Int64',
    'timestamp_s': 'Int64', 'base64': 'Data', 'dict': '[String: JSONValue]',
    'any': 'JSONValue',
}


def pascal(s):
    return ''.join(p[:1].upper() + p[1:] for p in re.split(r'[_\-]+', s) if p)


def camel(s):
    parts = [p for p in re.split(r'[_\-]+', s) if p]
    if not parts:
        return '_'
    head = parts[0]
    out = head + ''.join(p[:1].upper() + p[1:] for p in parts[1:])
    if out[0].isdigit():
        out = '_' + out
    return out


def ident(name):
    """A Swift identifier for a declaration: renamed when it has a postfix
    meaning, backticked when it is a keyword."""
    if name in POSTFIX:
        return name + '_'
    if name in KEYWORDS:
        return '`%s`' % name
    return name


def bare(name):
    """The same identifier usable as a local/parameter name (no backticks)."""
    if name in POSTFIX or name in KEYWORDS:
        return name + '_'
    return name


def swift_module(mname):
    return pascal(mname)


def swift_method(meth):
    """The builder's name as a call site spells it after the dot (without
    backticks); tools/api/hosts.py maps it back."""
    c = camel(meth)
    return c + '_' if c in POSTFIX else c


def field_names(fields):
    """{wire name: swift name}, collisions resolved deterministically: a
    dashed spelling that camel-cases like another name takes `Dashed`."""
    out, taken = {}, {}
    order = sorted(fields, key=lambda n: ('-' in n, n))
    for name in order:
        c = camel(name)
        if c in taken:
            c2 = c + 'Dashed'
            if '-' not in name or c2 in taken:
                raise ValueError('two names camel-case to %s: %s, %s' % (c, taken[c], name))
            c = c2
        taken[c] = name
        out[name] = c
    return out


def swift_type(expr):
    expr = expr.strip()
    t = S.parse_type(expr)
    return _swift(t)


def _swift(t):
    kind, inner = t
    if kind == 'union':
        return 'JSONValue'
    if kind == 'list':
        return '[%s]' % _swift(inner)
    if kind == 'map':
        return '[String: %s]' % _swift(inner)
    if kind == 'scalar':
        return SCALAR_SWIFT[inner]
    return 'TackyTypes.%s' % inner


def arg_swift_type(expr):
    t = S.parse_type(expr.strip())
    if t == ('scalar', 'dict'):
        return 'TackyArgs'
    return _swift(t)


def arg_value(expr, v, types):
    """Swift expression turning the argument `v` of schema type `expr` into a
    JSONValue, as hosts send it (a bool as 0/1)."""
    return _arg_value(S.parse_type(expr.strip()), v, types, 0)


def _arg_value(t, v, types, depth):
    kind, inner = t
    if kind == 'union':
        return v
    if kind == 'scalar':
        if inner in ('string', 'jid'):
            return 'JSONValue.string(%s)' % v
        if inner in ('int', 'timestamp_us', 'timestamp_ms', 'timestamp_s'):
            return 'JSONValue.number(Double(%s))' % v
        if inner == 'double':
            return 'JSONValue.number(%s)' % v
        if inner == 'bool':
            return 'JSONValue.number(%s ? 1 : 0)' % v
        if inner == 'base64':
            return 'JSONValue.string(%s.base64EncodedString())' % v
        if inner == 'dict':
            return 'JSONValue.object(%s)' % v
        return v  # any
    if kind in ('list', 'map'):
        e = 'e%d' % depth
        body = _arg_value(inner, e, types, depth + 1)
        if kind == 'list':
            return 'JSONValue.array(%s.map { %s in %s })' % (v, e, body)
        return 'JSONValue.object(%s.mapValues { %s in %s })' % (v, e, body)
    if types[inner]['kind'] == 'enum':
        return 'JSONValue.string(%s.wire)' % v
    return '%s.wireValue' % v


def doc_lines(text, indent):
    text = ' '.join((text or '').split())
    if not text:
        return []
    return ['%s/// %s' % (indent, text)]


# -- emitters -----------------------------------------------------------------

def emit_enum(w, name, t):
    vals = t['values']
    cases = [(camel(v), v) for v in vals]
    seen = set()
    for c, v in cases:
        if c in seen:
            raise ValueError('enum %s: two values camel-case to %s' % (name, c))
        seen.add(c)
    for line in doc_lines(t['doc'], '    '):
        w(line)
    if t.get('open'):
        w('    enum %s: Equatable, Hashable, Sendable, TackyWireValue, Codable {' % name)
        for c, v in cases:
            w('        case %s' % ident(c))
        w('        /// A word the schema does not list, kept as it came.')
        w('        case other(String)')
        w('')
        w('        /// Every word the schema lists, in its order.')
        w('        static let known: [%s] = [%s]' % (name, ', '.join('.' + ident(c) for c, _ in cases)))
        w('')
        w('        init(wire: String) {')
        w('            switch wire {')
        for c, v in cases:
            w('            case "%s": self = .%s' % (v, ident(c)))
        w('            default: self = .other(wire)')
        w('            }')
        w('        }')
        w('')
        w('        var wire: String {')
        w('            switch self {')
        for c, v in cases:
            w('            case .%s: return "%s"' % (ident(c), v))
        w('            case .other(let word): return word')
        w('            }')
        w('        }')
    else:
        first = ident(cases[0][0])
        w('    enum %s: String, CaseIterable, Equatable, Hashable, Sendable, TackyWireValue, Codable {' % name)
        for c, v in cases:
            if c == v:
                w('        case %s' % ident(c))
            else:
                w('        case %s = "%s"' % (ident(c), v))
        w('')
        w('        /// A word the schema does not list reads as `.%s`, the first it lists.' % first.strip('`'))
        w('        init(wire: String) {')
        w('            self = %s(rawValue: wire) ?? .%s' % (name, first))
        w('        }')
        w('')
        w('        var wire: String { rawValue }')
    w('')
    w('        init(fromWire value: JSONValue) {')
    w('            self.init(wire: value.stringValue)')
    w('        }')
    w('')
    w('        var wireValue: JSONValue { .string(wire) }')
    w('')
    w('        init(from decoder: Decoder) throws {')
    w('            self.init(fromWire: try JSONValue(from: decoder))')
    w('        }')
    w('')
    w('        func encode(to encoder: Encoder) throws {')
    w('            try wireValue.encode(to: encoder)')
    w('        }')
    w('    }')


def emit_struct(w, name, doc, fields, event=None):
    names = field_names(fields)
    for line in doc_lines(doc, '    '):
        w(line)
    conformances = 'Equatable, Sendable'
    w('    struct %s: %s {' % (name, conformances))
    if event:
        w('        static let event = TackyEventName(module: "%s", name: "%s")' % event)
        w('')
    for fname in sorted(fields, key=lambda n: names[n]):
        f = fields[fname]
        for line in doc_lines(f.get('doc', ''), '        '):
            w(line)
        st = swift_type(f['type'])
        if f.get('required'):
            w('        var %s: %s' % (ident(names[fname]), st))
        else:
            w('        var %s: %s?' % (ident(names[fname]), st))
    w('        /// The object as it came, with the fields the schema does not name.')
    w('        var raw: JSONValue = .null')
    w('    }')


def emit_struct_ext(w, name, fields, event=False):
    names = field_names(fields)
    protos = 'TackyEventArgs, Codable' if event else 'TackyWireValue, Codable'
    w('extension TackyTypes.%s: %s {' % (name, protos))
    w('    init(fromWire value: JSONValue) {')
    order = sorted(fields, key=lambda n: names[n])
    if not order:
        w('        self.init(raw: value)')
    else:
        w('        self.init(')
        parts = []
        for fname in order:
            f = fields[fname]
            st = swift_type(f['type'])
            label = ident(names[fname])
            if f.get('required'):
                parts.append('            %s: %s(fromWire: value["%s"])' % (label, st, fname))
            else:
                parts.append('            %s: value["%s"].isNull ? nil : %s(fromWire: value["%s"])'
                             % (label, fname, st, fname))
        parts.append('            raw: value')
        w(',\n'.join(parts))
        w('        )')
    w('    }')
    w('')
    w('    var wireValue: JSONValue {')
    w('        var out = raw.objectValue')
    for fname in order:
        f = fields[fname]
        prop = 'self.%s' % ident(names[fname])
        if f.get('required'):
            w('        out["%s"] = %s.wireValue' % (fname, prop))
        else:
            w('        if let value = %s { out["%s"] = value.wireValue }' % (prop, fname))
    w('        return .object(out)')
    w('    }')
    w('')
    w('    init(from decoder: Decoder) throws {')
    w('        self.init(fromWire: try JSONValue(from: decoder))')
    w('    }')
    w('')
    w('    func encode(to encoder: Encoder) throws {')
    w('        try wireValue.encode(to: encoder)')
    w('    }')
    w('}')


def emit_builder(w, mname, meth, m, types):
    args = m.get('args', {})
    names = field_names(args)
    req = sorted([a for a in args if args[a].get('required')], key=lambda n: names[n])
    opt = sorted([a for a in args if not args[a].get('required')], key=lambda n: names[n])
    params = []
    for a in req + opt:
        label = names[a]
        local = bare(label)
        lab = ident(label)
        decl = lab if lab == local else '%s %s' % (lab, local)
        st = arg_swift_type(args[a]['type'])
        if a in req:
            params.append('%s: %s' % (decl, st))
        else:
            params.append('%s: %s? = nil' % (decl, st))
    doc = m['doc'] + ((' ' + m['notes']) if m.get('notes') else '')
    for line in doc_lines(doc, '        '):
        w(line)
    if m['kind'] == 'request':
        ret = 'TackyRequestFrame<%s>' % swift_type(m['reply'])
    else:
        ret = 'TackyNotifyFrame'
    fname = ident(camel(meth))
    w('        static func %s(%s) -> %s {' % (fname, ', '.join(params), ret))
    if not args:
        w('            %s(module: "%s", method: "%s", args: [:])' % (ret, mname, meth))
        w('        }')
        return
    w('            var args: TackyArgs = [:]')
    for a in req:
        w('            args["%s"] = %s' % (a, arg_value(args[a]['type'], bare(names[a]), types)))
    for a in opt:
        local = bare(names[a])
        w('            if let value = %s { args["%s"] = %s }' % (local, a, arg_value(args[a]['type'], 'value', types)))
    w('            return %s(module: "%s", method: "%s", args: args)' % (ret, mname, meth))
    w('        }')


PRELUDE = '''\
// GENERATED by tools/api/gen_swift.py from schema/tacky.schema.json. Do not edit:
// change the schema and run `make gen-api` (check-api fails on a stale copy).
//
// The wire as the schema defines it (ROBOTS.md, Architecture; HANDBOOK.md): the object and
// enum types in `TackyTypes`, one builder per method in `TackyWire`, and the
// frames they return, which `TackyBackend` sends. The hand-written readers in
// Wire.swift and the typed face in TackyAPI.swift sit on top of this file.

import Foundation

// MARK: - Values

/// A value that crosses the wire: read off a `JSONValue` leniently (a field
/// the backend's typed table leaves out arrives as a string, and `.null`
/// reads as the type's empty value), written back as one.
protocol TackyWireValue: Sendable {
    init(fromWire value: JSONValue)
    var wireValue: JSONValue { get }
}

extension String: TackyWireValue {
    init(fromWire value: JSONValue) { self = value.stringValue }
    var wireValue: JSONValue { .string(self) }
}

extension Int: TackyWireValue {
    init(fromWire value: JSONValue) { self = value.intValue }
    var wireValue: JSONValue { .number(Double(self)) }
}

extension Int64: TackyWireValue {
    init(fromWire value: JSONValue) { self = value.int64Value }
    var wireValue: JSONValue { .number(Double(self)) }
}

extension Double: TackyWireValue {
    init(fromWire value: JSONValue) { self = value.double ?? 0 }
    var wireValue: JSONValue { .number(self) }
}

extension Bool: TackyWireValue {
    init(fromWire value: JSONValue) { self = value.boolValue }
    var wireValue: JSONValue { .bool(self) }
}

extension Data: TackyWireValue {
    /// Base64 on the wire; unreadable text reads as no bytes.
    init(fromWire value: JSONValue) { self = value.base64Data ?? Data() }
    var wireValue: JSONValue { .string(base64EncodedString()) }
}

extension JSONValue: TackyWireValue {
    init(fromWire value: JSONValue) { self = value }
    var wireValue: JSONValue { self }
}

extension Array: TackyWireValue where Element: TackyWireValue {
    init(fromWire value: JSONValue) { self = value.arrayValue.map { Element(fromWire: $0) } }
    var wireValue: JSONValue { .array(map { $0.wireValue }) }
}

extension Dictionary: TackyWireValue where Key == String, Value: TackyWireValue {
    init(fromWire value: JSONValue) {
        var out: [String: Value] = [:]
        for (key, entry) in value.objectValue {
            out[key] = Value(fromWire: entry)
        }
        self = out
    }

    var wireValue: JSONValue { .object(mapValues { $0.wireValue }) }
}

// MARK: - Frames

/// Whether the backend answers a method (`request`) or not (`notify`).
enum TackyMethodKind: String, Equatable, Sendable {
    case notify
    case request
}

/// `["module","method",{args}]`: no reply ever comes.
struct TackyNotifyFrame: Equatable, Sendable {
    let module: String
    let method: String
    var args: TackyArgs

    /// The same frame with more arguments: for a method whose schema says it
    /// takes fields beyond the ones it names (`media host_event`).
    func merging(_ extra: TackyArgs) -> TackyNotifyFrame {
        TackyNotifyFrame(module: module, method: method, args: args.merging(extra) { current, _ in current })
    }
}

/// `["module","method",{args},token]`: one reply, which reads as `Reply`.
struct TackyRequestFrame<Reply: TackyWireValue>: Equatable, Sendable {
    let module: String
    let method: String
    var args: TackyArgs

    /// The same method sent without a token (its reply dropped).
    var asNotify: TackyNotifyFrame {
        TackyNotifyFrame(module: module, method: method, args: args)
    }

    func merging(_ extra: TackyArgs) -> TackyRequestFrame<Reply> {
        TackyRequestFrame(module: module, method: method, args: args.merging(extra) { current, _ in current })
    }
}

extension TackyBackend {
    /// Send a request; the reply as it came.
    func request<Reply>(
        _ frame: TackyRequestFrame<Reply>,
        timeout: Duration = TackyBackend.defaultTimeout
    ) async throws -> JSONValue {
        try await request(frame.module, frame.method, frame.args, timeout: timeout)
    }

    /// Send a request; the reply read as the schema's reply type.
    func call<Reply>(
        _ frame: TackyRequestFrame<Reply>,
        timeout: Duration = TackyBackend.defaultTimeout
    ) async throws -> Reply {
        Reply(fromWire: try await request(frame.module, frame.method, frame.args, timeout: timeout))
    }

    func notify(_ frame: TackyNotifyFrame) {
        notify(frame.module, frame.method, frame.args)
    }

    /// A request-kind method sent as a notify: no token, the reply dropped.
    func tell<Reply>(_ frame: TackyRequestFrame<Reply>) {
        notify(frame.module, frame.method, frame.args)
    }
}

// MARK: - Events

/// An event's module and bare name, as `TackyEvent` carries them.
struct TackyEventName: Hashable, Sendable {
    let module: String
    let name: String
}

/// The arguments of one event, with the event they belong to.
protocol TackyEventArgs: TackyWireValue {
    static var event: TackyEventName { get }
}

extension TackyEvent {
    func matches(_ event: TackyEventName) -> Bool {
        matches(event.module, event.name)
    }

    /// The arguments read as `type`, or nil when this is another event.
    func decode<Args: TackyEventArgs>(_ type: Args.Type) -> Args? {
        matches(Args.event) ? Args(fromWire: args) : nil
    }
}
'''


def generate(schema):
    types = schema['types']
    mods = schema['modules']
    L = []
    w = L.append
    L.append(PRELUDE)
    w('// MARK: - Types')
    w('')
    w('/// The schema\'s object and enum types, and every event\'s arguments.')
    w('enum TackyTypes {')
    first = True
    for name in sorted(types):
        t = types[name]
        if not first:
            w('')
        first = False
        if t['kind'] == 'enum':
            emit_enum(w, name, t)
        else:
            doc = t['doc'] + (' Other fields may arrive, as strings.' if t.get('open') else '')
            emit_struct(w, name, doc, t.get('fields', {}))
    for mname in sorted(mods):
        for ev, e in sorted(mods[mname].get('events', {}).items()):
            w('')
            doc = '`%s %s`: %s' % (mname, ev, e['doc'])
            if e.get('dead'):
                doc += ' No Tacky module emits it today.'
            emit_struct(w, '%s%sEvent' % (pascal(mname), ev), doc, e.get('args', {}), event=(mname, ev))
    w('}')
    for name in sorted(types):
        t = types[name]
        if t['kind'] == 'enum':
            continue
        w('')
        emit_struct_ext(w, name, t.get('fields', {}))
    for mname in sorted(mods):
        for ev, e in sorted(mods[mname].get('events', {}).items()):
            w('')
            emit_struct_ext(w, '%s%sEvent' % (pascal(mname), ev), e.get('args', {}), event=True)
    w('')
    w('// MARK: - Methods')
    w('')
    w('/// One enum per module, one builder per method: `backend.request(TackyWire.Account.get(acc: acc))`.')
    w('enum TackyWire {')
    kinds = []
    first = True
    for mname in sorted(mods):
        mod = mods[mname]
        live = {k: v for k, v in sorted(mod.get('methods', {}).items()) if not v.get('internal')}
        if not live:
            continue
        if not first:
            w('')
        first = False
        for line in doc_lines('`%s`: %s' % (mname, mod['doc']), '    '):
            w(line)
        w('    enum %s {' % swift_module(mname))
        inner_first = True
        for meth, m in live.items():
            kinds.append((mname, meth, m['kind']))
            if not inner_first:
                w('')
            inner_first = False
            emit_builder(w, mname, meth, m, types)
        w('    }')
    w('')
    w('    /// Every method a host may call, `module.method` to its kind.')
    w('    static let methodKinds: [String: TackyMethodKind] = [')
    for i, (mname, meth, kind) in enumerate(kinds):
        w('        "%s.%s": .%s%s' % (mname, meth, kind, ',' if i < len(kinds) - 1 else ''))
    w('    ]')
    w('}')
    return '\n'.join(L) + '\n'
