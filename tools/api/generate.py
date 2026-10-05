#!/usr/bin/env python3
"""Write every file generated from schema/tacky.schema.json (`make gen-api`).

    python3 tools/api/generate.py [--workspace DIR]

Each generator has an OUT path (relative to the workspace) and either a
generate(schema) -> text function, or a splice(schema, old text) -> text one
for a file of which it owns only a part (the surface files: their `variable
surface` block). A module is one generator (gen_ts, gen_java); gen_cpp and
gen_surface hold two each. check.py compares the files on disk with outputs()
so a stale copy fails the build.

    python3 tools/api/generate.py --check FILE   is FILE what the schema
                                                 generates? (check-qt-surface)

Every generator names the host it serves (`host`, one of schema.HOSTS, or
None for gen_docs's docs/API.md, which is this repository's own). A generator
whose host is postponed (schema.FROZEN_HOSTS: the desktop's C++, Java and
qt_surface.tcl) is skipped, so `make gen-api` never writes into the frozen
checkout and `make check-api` does not compare its files; `--all-hosts` runs
it anyway, and so does `--check FILE`, which names its file outright.
"""
import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import schema as S  # noqa: E402
import gen_ts  # noqa: E402
import gen_swift  # noqa: E402

GENERATORS = [gen_ts]
GENERATORS.append(gen_swift)
# The desktop client's C++ and Java, and the two surface files in libtacky.
import gen_cpp  # noqa: E402
import gen_java  # noqa: E402
import gen_surface  # noqa: E402
GENERATORS += [gen_cpp.HEADER, gen_cpp.SOURCE, gen_java, gen_surface.QT, gen_surface.IOS]
# tackywire's table of the methods a frame may name (the dispatcher's gate).
import gen_tcl  # noqa: E402
GENERATORS.append(gen_tcl)
# The human-readable reference, docs/API.md in this repository, and the
# handbook, docs/DOC.md (signatures from the schema, prose from docs/DOC/).
import gen_docs  # noqa: E402
import gen_doc  # noqa: E402
GENERATORS += [gen_docs, gen_doc]


def frozen(gen):
    """Whether the generator serves a postponed host (schema.FROZEN_HOSTS)."""
    return gen.host in S.FROZEN_HOSTS


def outputs(schema, workspace, all_hosts=False):
    """-> {absolute path: text} for every generator whose target tree exists
    and whose host is not frozen (all of them with `all_hosts`)."""
    out = {}
    for gen in GENERATORS:
        if frozen(gen) and not all_hosts:
            continue
        path = S.resolve(gen.OUT)
        # A checkout without that client (a clean clone of this repository,
        # or a partial workspace) has nothing to keep in step; the
        # generator's checkout decides.
        top = S.where(gen.OUT.split('/')[0])
        if not os.path.isdir(top):
            continue
        client = getattr(gen, 'client', None)
        if client and not os.path.isdir(S.where(client)):
            continue
        if hasattr(gen, 'splice'):
            # Owns part of a file another repository keeps: without the file
            # there is nothing to splice into.
            if not os.path.exists(path):
                continue
            with open(path, encoding='utf-8') as f:
                out[path] = gen.splice(schema, f.read(), workspace)
        else:
            out[path] = gen.generate(schema)
    return out


def check_one(schema, workspace, target):
    """--check: 0 when `target` is what the schema generates, else 1."""
    path = os.path.abspath(target)
    # Naming the file is asking for it: a frozen host's too (check-qt-surface).
    outs = outputs(schema, workspace, all_hosts=True)
    rel = S.display(path)
    if path not in outs:
        print('gen-api: %s is not a generated file (or its tree is missing)' % rel, file=sys.stderr)
        return 1
    with open(path, encoding='utf-8') as f:
        if f.read() != outs[path]:
            print('gen-api: %s is not what the schema generates; run `make gen-api`' % rel,
                  file=sys.stderr)
            return 1
    gen = next(g for g in GENERATORS if S.resolve(g.OUT) == path)
    summary = getattr(gen, 'summary', None)
    print('gen-api: %s is current%s' % (rel, ' (%s)' % summary(schema, workspace) if summary else ''))
    return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--workspace', default=S.default_workspace(),
                    help='a directory holding the client checkouts side by side')
    ap.add_argument('--client', action='append', default=[], metavar='NAME=DIR',
                    help='where the client checkout NAME is (anotherim-js=DIR, ...)')
    ap.add_argument('--check', metavar='FILE',
                    help='only say whether FILE is what the schema generates')
    ap.add_argument('--all-hosts', action='store_true',
                    help='write the postponed clients\' files too (schema.FROZEN_HOSTS)')
    args = ap.parse_args()
    S.configure(args.workspace, args.client)
    schema = S.load()
    errs = S.validate(schema)
    if errs:
        for e in errs:
            print('gen-api: schema: ' + e, file=sys.stderr)
        return 1
    if args.check:
        return check_one(schema, args.workspace, args.check)
    for path, text in outputs(schema, args.workspace, all_hosts=args.all_hosts).items():
        os.makedirs(os.path.dirname(path), exist_ok=True)
        old = None
        if os.path.exists(path):
            with open(path, encoding='utf-8') as f:
                old = f.read()
        if old != text:
            with open(path, 'w', encoding='utf-8') as f:
                f.write(text)
            print('gen-api: wrote %s' % S.display(path))
        else:
            print('gen-api: %s is up to date' % S.display(path))
    return 0


if __name__ == '__main__':
    sys.exit(main())
