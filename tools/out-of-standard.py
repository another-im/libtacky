#!/usr/bin/env python3
"""docs/out-of-standard.md against the code (`make check-api`).

Fails, one line per finding, when a https://ns.another.im/ name in the
shipped code (comments aside) is not in the page, or a name in the page is
nowhere in that code. The rows shared with the server's page of the same
kind are compared in the server's repository (its tests/out-of-standard.sh
with the path of our page).
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PAGE = ROOT / 'docs/out-of-standard.md'
CODE = ['tacky', 'ext', 'embed'] + sorted(p.name for p in ROOT.glob('tacky-*') if p.is_dir())
SUFFIXES = {'.tcl', '.c', '.cc', '.cpp', '.h', '.hpp', '.m', '.mm', '.rs', '.js', '.java', '.kt'}
SKIP = {'tests', 'test', 'examples', 'fuzz', 'benches', 'target', 'third_party', 'node_modules'}
COMMENT = re.compile(r'\s*(#(?!\[|define|include)|//|/\*|\*|--)')
NAME = re.compile(r'https://ns\.another\.im/([A-Za-z0-9/_.-]*)(\*?)')

# Names in the page that libtacky hands to the program on top unread, so
# that the code has none of them.
PASSED_ON = {'gateway-login/1', 'push/webpush/0', 'push/fcm/0'}


def names(text):
    """The names in TEXT, without #fragment; `a/b/...` and `a/*` name none."""
    out = set()
    for m in NAME.finditer(text):
        if m[2] or m[1].endswith('...'):
            continue
        name = m[1].rstrip('./-')
        if name:
            out.add(name)
    return out


def code_names():
    """{name: where} of the code's lines, and every name, comments too."""
    used, known = {}, set()
    for top in CODE:
        for path in sorted((ROOT / top).rglob('*')):
            rel = path.relative_to(ROOT)
            if path.suffix not in SUFFIXES or SKIP & set(rel.parts) or not path.is_file():
                continue
            text = path.read_text(encoding='utf-8', errors='replace')
            if 'ns.another.im/' not in text:
                continue
            for no, line in enumerate(text.splitlines(), 1):
                found = names(line)
                known |= found
                if not COMMENT.match(line):
                    for name in found:
                        used.setdefault(name, '%s:%d' % (rel, no))
    return used, known


def main():
    page = names(PAGE.read_text(encoding='utf-8'))
    used, known = code_names()
    bad = ['%s: https://ns.another.im/%s is not in the page' % (used[n], n)
           for n in sorted(set(used) - page)]
    bad += ['the page names https://ns.another.im/%s, which the code does not have' % n
            for n in sorted(page - known - PASSED_ON)]
    for line in bad:
        print('out-of-standard: ' + line, file=sys.stderr)
    if bad:
        return 1
    print('out-of-standard: %d names in the code, all in docs/out-of-standard.md' % len(used))
    return 0


if __name__ == '__main__':
    sys.exit(main())
