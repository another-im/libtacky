"""C++ bindings for the desktop client, from schema/tacky.schema.json.

    anotherim-desktop/backend/generated/TackyApi.h
    anotherim-desktop/backend/generated/TackyApi.cpp

Over TackyBackend's own entry points (call, request, notify, subscribe):

  TackyApi::<module>::<method>     a method as a value: RequestMethod for a
                                   request-kind method, NotifyMethod for a
                                   notify. call() and request() take only a
                                   RequestMethod, so waiting on a notify does
                                   not compile; tell() takes either.
  TackyApi::<module>::<Method>Args the arguments as a struct (std::optional for
                                   the optional ones), toVariantMap(), and the
                                   method it belongs to (kMethod), so
                                   TackyApi::call(backend, args, ...) needs no
                                   descriptor.
  TackyApi::<module>::<Name>Event  an event's name (kModule, kName) and its
                                   arguments, fromVariantMap(); subscribe<E>().
  the schema's enums               enum class, toString() and parse<Name>().

A name that is a C++ keyword gets a trailing underscore (`register_`,
`message::goto_`, `file::export_`); tools/api/hosts.py reads the same names
back through cpp_name(). Internal methods are left out.
"""
import re
import textwrap

import schema as S

OUT_H = 'anotherim-desktop/backend/generated/TackyApi.h'
OUT_CPP = 'anotherim-desktop/backend/generated/TackyApi.cpp'

# C++ keywords and alternative tokens, Qt's keyword macros, and the lower-case
# macros windows.h is known to define (the MinGW build includes it somewhere).
RESERVED = set('''
alignas alignof and and_eq asm auto bitand bitor bool break case catch char
char8_t char16_t char32_t class compl concept const consteval constexpr
constinit const_cast continue co_await co_return co_yield decltype default
delete do double dynamic_cast else enum explicit export extern false float for
friend goto if inline int long mutable namespace new noexcept not not_eq
nullptr operator or or_eq private protected public register reinterpret_cast
requires return short signed sizeof static static_assert static_cast struct
switch template this thread_local throw true try typedef typeid typename union
unsigned using virtual void volatile wchar_t while xor xor_eq
signals slots emit foreach forever
min max interface small near far
'''.split())


def cpp_name(name):
    """A wire name (module, method, argument) as a C++ identifier: a dashed
    key in camel case (`thumb-width` is thumbWidth, beside account add's
    `websocket_url` and `websocket-url`), a keyword with a trailing underscore."""
    parts = name.split('-')
    ident = parts[0] + ''.join(p[:1].upper() + p[1:] for p in parts[1:])
    ident = re.sub(r'[^A-Za-z0-9_]', '_', ident)
    return ident + '_' if ident in RESERVED else ident


def _unique(where, names):
    seen = {}
    for n in names:
        c = cpp_name(n)
        if c in seen:
            raise ValueError('%s: %r and %r are both %s in C++' % (where, seen[c], n, c))
        seen[c] = n


def pascal(s):
    return ''.join(p[:1].upper() + p[1:] for p in re.split(r'[_\-]+', s) if p)


def enum_value(v):
    ident = pascal(re.sub(r'[^A-Za-z0-9]+', '_', v))
    return ident if ident and not ident[0].isdigit() else 'V' + ident


def live_methods(mod):
    return {k: v for k, v in sorted(mod.get('methods', {}).items()) if not v.get('internal')}


def cpp_type(expr, types):
    """-> (C++ type, how to encode it into a QVariant, how to decode a QVariant `v`)."""
    t = S.parse_type(expr)
    return _cpp(t, types)


def _cpp(t, types):
    kind, inner = t
    if kind == 'union':
        return ('QVariant', '{}', '{v}')
    if kind == 'list':
        if inner[0] == 'scalar' and inner[1] in ('string', 'jid'):
            return ('QStringList', '{}', '{v}.toStringList()')
        return ('QVariantList', '{}', '{v}.toList()')
    if kind == 'map':
        return ('QVariantMap', '{}', '{v}.toMap()')
    if kind == 'scalar':
        return {
            'string': ('QString', '{}', '{v}.toString()'),
            'jid': ('QString', '{}', '{v}.toString()'),
            'base64': ('QString', '{}', '{v}.toString()'),
            'int': ('qint64', 'qlonglong({})', '{v}.toLongLong()'),
            'timestamp_us': ('qint64', 'qlonglong({})', '{v}.toLongLong()'),
            'timestamp_ms': ('qint64', 'qlonglong({})', '{v}.toLongLong()'),
            'timestamp_s': ('qint64', 'qlonglong({})', '{v}.toLongLong()'),
            'double': ('double', '{}', '{v}.toDouble()'),
            # Hosts send 0/1: a JSON true reaches Tcl as the string "true".
            'bool': ('bool', '({} ? 1 : 0)', '{v}.toBool()'),
            'dict': ('QVariantMap', '{}', '{v}.toMap()'),
            'any': ('QVariant', '{}', '{v}'),
        }[inner]
    td = types[inner]
    if td['kind'] == 'enum':
        return (inner, 'QString::fromLatin1(toString({}))', None)
    return ('QVariantMap', '{}', '{v}.toMap()')


def comment(text, indent, width=100):
    if not text:
        return []
    pad = indent + '// '
    return textwrap.wrap(text, width=width, initial_indent=pad, subsequent_indent=pad,
                         break_long_words=False, break_on_hyphens=False)


def _field_decl(name, f, types, indent, arg):
    ctype, _enc, _dec = cpp_type(f['type'], types)
    out = comment(f.get('doc', ''), indent)
    required = f.get('required')
    ident = cpp_name(name)
    if required:
        init = {'qint64': ' = 0', 'double': ' = 0', 'bool': ' = false'}.get(ctype, '')
        if ctype in types and types[ctype]['kind'] == 'enum':
            if arg:
                init = ' = %s::%s' % (ctype, enum_value(types[ctype]['values'][0]))
            else:
                ctype = 'std::optional<%s>' % ctype
                init = ''
        out.append('%s%s %s%s;' % (indent, ctype, ident, init))
    else:
        out.append('%sstd::optional<%s> %s;' % (indent, ctype, ident))
    return out


def modules_with_methods(mods):
    return [m for m in sorted(mods) if live_methods(mods[m])]


def generate_header(schema):
    types = schema['types']
    mods = schema['modules']
    enums = [n for n in sorted(types) if types[n]['kind'] == 'enum']
    L = []
    w = L.append
    w('// GENERATED by tools/api/gen_cpp.py from schema/tacky.schema.json. Do not edit:')
    w('// change the schema and run `make gen-api` (check-api fails on a stale copy).')
    w('//')
    w('// The wire as the schema defines it, over TackyBackend. A method is a value')
    w('// (TackyApi::message::history), sent with TackyApi::call (a request, its reply')
    w('// routed), TackyApi::request (a request, the bare token) or TackyApi::tell (no')
    w('// token: a notify, or a request whose reply the caller drops). call() and')
    w('// request() take only a RequestMethod, so waiting on a notify does not compile.')
    w('// The arguments go as a QVariantMap, or as the method\'s Args struct.')
    w('#ifndef TACKYAPI_GENERATED_H')
    w('#define TACKYAPI_GENERATED_H')
    w('')
    w('#include <functional>')
    w('#include <optional>')
    w('#include <type_traits>')
    w('')
    w('#include <QString>')
    w('#include <QStringList>')
    w('#include <QVariant>')
    w('#include <QVariantList>')
    w('#include <QVariantMap>')
    w('')
    w('#include "TackyBackend.h"')
    w('')
    w('namespace TackyApi {')
    w('')
    w('// A wire method: the frame\'s first two elements.')
    w('struct Method {')
    w('    const char *module;')
    w('    const char *name;')
    w('};')
    w('// One the Tcl answers: a token sent with it gets exactly one reply.')
    w('struct RequestMethod : Method {};')
    w('// One the Tcl never answers: send it without a token.')
    w('struct NotifyMethod : Method {};')
    w('')
    w('enum class Kind { Notify, Request };')
    w('// The schema\'s kind of module/method; nullopt for a method a host may not')
    w('// call (unknown, or internal).')
    w('std::optional<Kind> methodKind(const QString &module, const QString &method);')
    w('')
    w('using ReplyFn = TackyBackend::ReplyFn;')
    w('using FailFn = TackyBackend::FailFn;')
    w('')
    w('// TackyBackend::call: a request with its reply routed to onOk / onErr.')
    w('int call(TackyBackend *backend, const RequestMethod &method, const QVariant &args,')
    w('         QObject *ctx, ReplyFn onOk, FailFn onErr = {});')
    w('// TackyBackend::request: a request; the reply arrives as result(token, ...).')
    w('int request(TackyBackend *backend, const RequestMethod &method,')
    w('            const QVariant &args = QVariantMap());')
    w('// TackyBackend::notify: no token, no reply.')
    w('void tell(TackyBackend *backend, const Method &method, const QVariant &args = QVariantMap());')
    w('')
    w('template <class A>')
    w('using if_request_args = std::enable_if_t<std::is_base_of_v<RequestMethod, std::decay_t<decltype(A::kMethod)>>, int>;')
    w('template <class A>')
    w('using if_args = std::enable_if_t<std::is_base_of_v<Method, std::decay_t<decltype(A::kMethod)>>, int>;')
    w('')
    w('// The same with a method\'s Args struct, which names its method.')
    w('template <class A, if_request_args<A> = 0>')
    w('int call(TackyBackend *backend, const A &args, QObject *ctx, ReplyFn onOk, FailFn onErr = {})')
    w('{')
    w('    return call(backend, A::kMethod, args.toVariantMap(), ctx, std::move(onOk), std::move(onErr));')
    w('}')
    w('template <class A, if_request_args<A> = 0>')
    w('int request(TackyBackend *backend, const A &args)')
    w('{')
    w('    return request(backend, A::kMethod, args.toVariantMap());')
    w('}')
    w('template <class A, if_args<A> = 0>')
    w('void tell(TackyBackend *backend, const A &args)')
    w('{')
    w('    tell(backend, A::kMethod, args.toVariantMap());')
    w('}')
    w('')
    w('// TackyBackend::subscribe with the event decoded: fn gets E::fromVariantMap.')
    w('template <class E>')
    w('void subscribe(TackyBackend *backend, QObject *ctx, std::function<void(const E &)> fn,')
    w('               const QString &acc = {})')
    w('{')
    w('    backend->subscribe(QLatin1String(E::kModule), QLatin1String(E::kName), ctx,')
    w('                       [fn = std::move(fn)](const QVariantMap &args) { fn(E::fromVariantMap(args)); },')
    w('                       acc);')
    w('}')
    w('')
    w('// -- enums ------------------------------------------------------------------')
    for name in enums:
        t = types[name]
        w('')
        L.extend(comment(t['doc'] + (' Other words may arrive; parse() says nullopt for them.'
                                     if t.get('open') else ''), ''))
        w('enum class %s {' % name)
        for v in t['values']:
            w('    %s, // "%s"' % (enum_value(v), v))
        w('};')
        w('const char *toString(%s value);' % name)
        w('std::optional<%s> parse%s(const QString &word);' % (name, name))
    for mname in sorted(mods):
        mod = mods[mname]
        live = live_methods(mod)
        evs = mod.get('events', {})
        if not live and not evs:
            continue
        ns = cpp_name(mname)
        w('')
        w('// -- %s %s' % (mname, '-' * max(3, 72 - len(mname))))
        L.extend(comment(mod['doc'], ''))
        w('namespace %s {' % ns)
        for meth, m in live.items():
            w('')
            doc = m['doc']
            if m.get('notes'):
                doc += ' ' + m['notes']
            if m['kind'] == 'request':
                doc += ' Reply: %s.' % m['reply']
            L.extend(comment(doc, ''))
            base = 'RequestMethod' if m['kind'] == 'request' else 'NotifyMethod'
            w('inline constexpr %s %s{{"%s", "%s"}};' % (base, cpp_name(meth), mname, meth))
            aname = '%sArgs' % pascal(meth)
            _unique('%s %s' % (mname, meth), m.get('args', {}))
            w('struct %s {' % aname)
            w('    static constexpr %s kMethod{{"%s", "%s"}};' % (base, mname, meth))
            for arg, f in sorted(m.get('args', {}).items()):
                L.extend(_field_decl(arg, f, types, '    ', True))
            w('    QVariantMap toVariantMap() const;')
            w('};')
        for ev, e in sorted(evs.items()):
            w('')
            L.extend(comment(e['doc'] + (' No Tacky module emits it today.' if e.get('dead') else ''), ''))
            _unique('%s <%s>' % (mname, ev), e.get('args', {}))
            w('struct %sEvent {' % ev)
            w('    static constexpr const char *kModule = "%s";' % mname)
            w('    static constexpr const char *kName = "%s";' % ev)
            for arg, f in sorted(e.get('args', {}).items()):
                L.extend(_field_decl(arg, f, types, '    ', False))
            w('    static %sEvent fromVariantMap(const QVariantMap &args);' % ev)
            w('};')
        w('} // namespace %s' % ns)
    w('')
    w('} // namespace TackyApi')
    w('')
    w('#endif // TACKYAPI_GENERATED_H')
    return '\n'.join(L) + '\n'


def generate_source(schema):
    types = schema['types']
    mods = schema['modules']
    enums = [n for n in sorted(types) if types[n]['kind'] == 'enum']
    L = []
    w = L.append
    w('// GENERATED by tools/api/gen_cpp.py from schema/tacky.schema.json. Do not edit:')
    w('// change the schema and run `make gen-api` (check-api fails on a stale copy).')
    w('#include "TackyApi.h"')
    w('')
    w('#include <algorithm>')
    w('#include <cstring>')
    w('#include <iterator>')
    w('')
    w('namespace TackyApi {')
    w('')
    w('int call(TackyBackend *backend, const RequestMethod &method, const QVariant &args,')
    w('         QObject *ctx, ReplyFn onOk, FailFn onErr)')
    w('{')
    w('    return backend->call(QLatin1String(method.module), QLatin1String(method.name), args, ctx,')
    w('                         std::move(onOk), std::move(onErr));')
    w('}')
    w('')
    w('int request(TackyBackend *backend, const RequestMethod &method, const QVariant &args)')
    w('{')
    w('    return backend->request(QLatin1String(method.module), QLatin1String(method.name), args);')
    w('}')
    w('')
    w('void tell(TackyBackend *backend, const Method &method, const QVariant &args)')
    w('{')
    w('    backend->notify(QLatin1String(method.module), QLatin1String(method.name), args);')
    w('}')
    w('')
    w('namespace {')
    w('struct KindRow {')
    w('    const char *key; // "module/method", sorted')
    w('    Kind kind;')
    w('};')
    w('const KindRow kKinds[] = {')
    rows = []
    for mname in sorted(mods):
        for meth, m in live_methods(mods[mname]).items():
            rows.append(('%s/%s' % (mname, meth), m['kind']))
    rows.sort(key=lambda r: r[0].encode())
    for key, kind in rows:
        w('    {"%s", Kind::%s},' % (key, 'Request' if kind == 'request' else 'Notify'))
    w('};')
    w('} // namespace')
    w('')
    w('std::optional<Kind> methodKind(const QString &module, const QString &method)')
    w('{')
    w("    const QByteArray key = (module + QLatin1Char('/') + method).toLatin1();")
    w('    const auto it = std::lower_bound(std::begin(kKinds), std::end(kKinds), key,')
    w('        [](const KindRow &row, const QByteArray &k) { return std::strcmp(row.key, k.constData()) < 0; });')
    w('    if (it == std::end(kKinds) || key != it->key)')
    w('        return std::nullopt;')
    w('    return it->kind;')
    w('}')
    for name in enums:
        t = types[name]
        w('')
        w('const char *toString(%s value)' % name)
        w('{')
        w('    switch (value) {')
        for v in t['values']:
            w('    case %s::%s: return "%s";' % (name, enum_value(v), v))
        w('    }')
        w('    return "";')
        w('}')
        w('')
        w('std::optional<%s> parse%s(const QString &word)' % (name, name))
        w('{')
        for v in t['values']:
            w('    if (word == QLatin1String("%s"))' % v)
            w('        return %s::%s;' % (name, enum_value(v)))
        w('    return std::nullopt;')
        w('}')
    for mname in sorted(mods):
        mod = mods[mname]
        live = live_methods(mod)
        evs = mod.get('events', {})
        if not live and not evs:
            continue
        ns = cpp_name(mname)
        w('')
        w('namespace %s {' % ns)
        for meth, m in live.items():
            aname = '%sArgs' % pascal(meth)
            args = m.get('args', {})
            w('')
            w('QVariantMap %s::toVariantMap() const' % aname)
            w('{')
            w('    QVariantMap out;')
            for arg, f in sorted(args.items()):
                _ctype, enc, _dec = cpp_type(f['type'], types)
                ident = cpp_name(arg)
                if f.get('required'):
                    w('    out.insert(QStringLiteral("%s"), %s);' % (arg, enc.format(ident)))
                else:
                    w('    if (%s)' % ident)
                    w('        out.insert(QStringLiteral("%s"), %s);' % (arg, enc.format('*' + ident)))
            w('    return out;')
            w('}')
        for ev, e in sorted(evs.items()):
            w('')
            w('%sEvent %sEvent::fromVariantMap(const QVariantMap &%s)' % (ev, ev, 'args' if e.get('args') else ''))
            w('{')
            w('    %sEvent e;' % ev)
            for arg, f in sorted(e.get('args', {}).items()):
                ctype, _enc, dec = cpp_type(f['type'], types)
                ident = cpp_name(arg)
                getter = 'args.value(QStringLiteral("%s"))' % arg
                if dec is None:  # an enum: nullopt for a word it does not know
                    w('    e.%s = parse%s(%s.toString());' % (ident, ctype, getter))
                elif f.get('required'):
                    w('    e.%s = %s;' % (ident, dec.format(v=getter)))
                else:
                    w('    if (args.contains(QStringLiteral("%s")))' % arg)
                    w('        e.%s = %s;' % (ident, dec.format(v=getter)))
            w('    return e;')
            w('}')
        w('')
        w('} // namespace %s' % ns)
    w('')
    w('} // namespace TackyApi')
    return '\n'.join(L) + '\n'


class _Out:
    def __init__(self, out, fn):
        self.OUT = out
        self._fn = fn
        # The host it serves (schema.HOSTS): generate.outputs skips a frozen one.
        self.host = 'desktop'

    def generate(self, schema):
        return self._fn(schema)


HEADER = _Out(OUT_H, generate_header)
SOURCE = _Out(OUT_CPP, generate_source)


def names(schema):
    """C++ spelling -> wire name, for tools/api/hosts.py: {(ns, ident): (module,
    method)} for the descriptors and {(ns, ArgsName): (module, method)} for the
    argument structs."""
    out = {}
    for mname, mod in schema['modules'].items():
        for meth in live_methods(mod):
            out[(cpp_name(mname), cpp_name(meth))] = (mname, meth)
            out[(cpp_name(mname), pascal(meth) + 'Args')] = (mname, meth)
    return out
