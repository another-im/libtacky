#!/usr/bin/env python3
"""A syntax sanity pass over generated Swift, for a build with no Swift
compiler (tools/api/gen_swift.py's output; check.py runs it).

    python3 tools/api/swift_lint.py FILE...

It is not a parser. It checks, outside string literals and comments:

  braces     (), [] and {} balance and nest
  cases      no enum declares the same case name twice
  members    no type declares the same stored property or static builder
             name twice (an overload by label is fine: `name(label:` differs)
  keywords   no Swift keyword is a bare identifier where one is declared
             (after case/var/let/func/enum/struct, or as a parameter name);
             a keyword there must be in backticks

Exits 1 with one line per finding.
"""
import re
import sys

KEYWORDS = frozenset('''
associatedtype class deinit enum extension fileprivate func import init inout
internal let open operator private precedencegroup protocol public rethrows
static struct subscript typealias var break case catch continue default defer
do else fallthrough for guard if in repeat return throw switch where while Any
as await false is nil self Self super throws true try _ Type Protocol some any
'''.split())
# Keywords a declaration may still use unescaped in these positions.
LABEL_OK = frozenset()

DECL_RE = re.compile(r'\b(case|var|let|func|enum|struct|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*|`[^`]+`)')
PARAM_RE = re.compile(r'([A-Za-z_`][A-Za-z0-9_`]*)(?:\s+([A-Za-z_`][A-Za-z0-9_`]*))?\s*:\s*[A-Z\[(]')


def strip(src):
    """The source with string literals and comments blanked (lengths kept)."""
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if src.startswith('//', i):
            j = src.find('\n', i)
            j = n if j < 0 else j
            out.append(' ' * (j - i))
            i = j
        elif src.startswith('/*', i):
            j = src.find('*/', i + 2)
            j = n if j < 0 else j + 2
            out.append(re.sub(r'[^\n]', ' ', src[i:j]))
            i = j
        elif c == '"':
            j = i + 1
            while j < n and src[j] != '"' and src[j] != '\n':
                j += 2 if src[j] == '\\' else 1
            out.append('"' + ' ' * (j - i - 1) + ('"' if j < n and src[j] == '"' else ''))
            i = j + 1
        else:
            out.append(c)
            i += 1
    return ''.join(out)


def lint(text, where='<generated>'):
    errs = []
    code = strip(text)
    lines = code.split('\n')

    # braces
    pairs = {')': '(', ']': '[', '}': '{'}
    stack = []
    for lno, line in enumerate(lines, 1):
        for col, ch in enumerate(line, 1):
            if ch in '([{':
                stack.append((ch, lno, col))
            elif ch in ')]}':
                if not stack or stack[-1][0] != pairs[ch]:
                    errs.append('%s:%d:%d: unbalanced %r' % (where, lno, col, ch))
                    return errs
                stack.pop()
    for ch, lno, col in stack:
        errs.append('%s:%d:%d: %r never closed' % (where, lno, col, ch))
    if errs:
        return errs

    # scopes: one set of names per brace level that opened a type
    scopes = [('file', 0, {}, {})]  # (kind, depth, cases, members)
    depth = 0
    pending = None
    for lno, line in enumerate(lines, 1):
        for m in DECL_RE.finditer(line):
            kw, name = m.group(1), m.group(2)
            bare = name.strip('`')
            if not name.startswith('`') and bare in KEYWORDS:
                errs.append('%s:%d: the keyword %s declared as a %s name without backticks'
                            % (where, lno, bare, kw))
            scope = scopes[-1]
            if kw == 'case':
                # `case .x:` / `case "x":` in a switch are not declarations.
                if scope[0] == 'enum' and depth == scope[1] + 1:
                    for part in re.split(r',', line[m.start(2):]):
                        cm = re.match(r'\s*([A-Za-z_][A-Za-z0-9_]*|`[^`]+`)', part)
                        if not cm:
                            continue
                        cname = cm.group(1).strip('`')
                        if cname in scope[2]:
                            errs.append('%s:%d: case %s declared twice in one enum (first at line %d)'
                                        % (where, lno, cname, scope[2][cname]))
                        scope[2][cname] = lno
            elif kw in ('var', 'let', 'func') and depth == scope[1] + 1 and scope[0] in ('enum', 'struct'):
                sig = bare
                if kw == 'func':
                    rest = line[m.end():]
                    labels = re.findall(r'[(,]\s*([A-Za-z_`][A-Za-z0-9_`]*)[^,:()]*:', rest)
                    sig = '%s(%s)' % (bare, ':'.join(l.strip('`') for l in labels))
                key = ('static ' if re.search(r'\bstatic\s+$', line[:m.start()]) else '') + sig
                if key in scope[3]:
                    errs.append('%s:%d: %s declared twice in one type (first at line %d)'
                                % (where, lno, sig, scope[3][key]))
                scope[3][key] = lno
            if kw in ('enum', 'struct', 'protocol'):
                pending = kw
        if re.match(r'\s*extension\b', line):
            pending = 'extension'
        # parameter names of a func declaration
        fm = re.search(r'\b(?:func\s+\S+?|init)\s*\((.*)\)', line)
        if fm and re.search(r'\bfunc\b|\binit\s*\(', line) and not line.strip().startswith(('self.init', 'return')):
            for pm in PARAM_RE.finditer(fm.group(1)):
                for word in (pm.group(1), pm.group(2)):
                    if word and not word.startswith('`') and word in KEYWORDS and word != '_':
                        errs.append('%s:%d: the keyword %s used as a parameter name without backticks'
                                    % (where, lno, word))
        for ch in line:
            if ch == '{':
                depth += 1
                if pending:
                    scopes.append((pending, depth - 1, {}, {}))
                    pending = None
            elif ch == '}':
                depth -= 1
                if len(scopes) > 1 and scopes[-1][1] == depth:
                    scopes.pop()
    return errs


def main(argv):
    errs = []
    for path in argv[1:]:
        with open(path, encoding='utf-8') as f:
            errs += lint(f.read(), path)
    for e in errs:
        print('swift-lint: ' + e, file=sys.stderr)
    return 1 if errs else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
