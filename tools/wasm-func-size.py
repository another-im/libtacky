#!/usr/bin/env python3
"""Byte sizes of the functions in a WebAssembly module or object file.

    tools/wasm-func-size.py FILE.wasm|FILE.o [--top N] [--min NAME=BYTES ...]

Prints the N largest function bodies (by name where the file names them:
the "name" section of a linked module, the symbol table of a relocatable
object). Each --min NAME=BYTES fails the run (exit 1) unless the function
NAME is there with a body of at least BYTES -- the check platforms/wasm.mk
runs on Tcl's bytecode engine (TEBCresume) and on SQLite's sqlite3VdbeExec
and yy_reduce (the parser), each of which must stay larger than the
largest function JavaScriptCore compiles with its optimizing tier (OMG,
maximumOMGCandidateCost: 100000 bytes): compiling it there takes WebKit
over a minute and gigabytes, and an iPhone's tab is killed for it.
"""
import sys


def leb(d, i):
    n = s = 0
    while True:
        b = d[i]
        i += 1
        n |= (b & 0x7F) << s
        s += 7
        if b < 0x80:
            return n, i


def name_str(d, i):
    n, i = leb(d, i)
    return d[i:i + n].decode('utf-8', 'replace'), i + n


def skip_limits(d, j):
    flags = d[j]
    _, j = leb(d, j + 1)
    if flags & 1:
        _, j = leb(d, j)
    return j


def functions(path):
    """[(name, body bytes)] for every function defined in the file."""
    d = open(path, 'rb').read()
    if d[:4] != b'\0asm':
        raise SystemExit(f'{path}: not a WebAssembly file')
    i, imported, sizes, names = 8, 0, [], {}
    while i < len(d):
        sid = d[i]
        n, i = leb(d, i + 1)
        end = i + n
        if sid == 2:  # imports: function imports come first in the index space
            cnt, j = leb(d, i)
            for _ in range(cnt):
                _, j = name_str(d, j)
                _, j = name_str(d, j)
                kind = d[j]
                j += 1
                if kind == 0:
                    _, j = leb(d, j)
                    imported += 1
                elif kind == 1:
                    j = skip_limits(d, j + 1)
                elif kind == 2:
                    j = skip_limits(d, j)
                elif kind == 3:
                    j += 2
                elif kind == 4:
                    _, j = leb(d, j + 1)
        elif sid == 10:
            cnt, j = leb(d, i)
            for _ in range(cnt):
                sz, j = leb(d, j)
                sizes.append(sz)
                j += sz
        elif sid == 0:
            sec, j = name_str(d, i)
            if sec == 'name':
                while j < end:
                    sub = d[j]
                    ln, j = leb(d, j + 1)
                    if sub == 1:
                        cnt, k = leb(d, j)
                        for _ in range(cnt):
                            idx, k = leb(d, k)
                            names[idx], k = name_str(d, k)
                    j += ln
            elif sec == 'linking':
                _, j = leb(d, j)  # version
                while j < end:
                    sub = d[j]
                    ln, j = leb(d, j + 1)
                    if sub == 8:  # WASM_SYMBOL_TABLE
                        cnt, k = leb(d, j)
                        for _ in range(cnt):
                            kind = d[k]
                            flags, k = leb(d, k + 1)
                            if kind in (0, 2, 4, 5):  # function, global, event/tag, table
                                idx, k = leb(d, k)
                                undefined = flags & 0x10
                                if not undefined or flags & 0x40:
                                    nm, k = name_str(d, k)
                                    if kind == 0:
                                        names.setdefault(idx, nm)
                            elif kind == 1:  # data
                                _, k = name_str(d, k)
                                if not flags & 0x10:
                                    _, k = leb(d, k)
                                    _, k = leb(d, k)
                                    _, k = leb(d, k)
                            elif kind == 3:  # section
                                _, k = leb(d, k)
                    j += ln
        i = end
    return [(names.get(imported + k, f'#{k}'), sz) for k, sz in enumerate(sizes)]


def main(argv):
    args = argv[1:]
    top, mins, path = 10, [], None
    while args:
        a = args.pop(0)
        if a == '--top':
            top = int(args.pop(0))
        elif a == '--min':
            nm, _, b = args.pop(0).rpartition('=')
            mins.append((nm, int(b)))
        else:
            path = a
    if not path:
        raise SystemExit(__doc__)
    funcs = functions(path)
    for nm, sz in sorted(funcs, key=lambda f: -f[1])[:top]:
        print(f'{sz:8d}  {nm}')
    bad = 0
    for nm, want in mins:
        have = max((sz for n, sz in funcs if n == nm), default=None)
        if have is None:
            print(f'{path}: no function {nm}', file=sys.stderr)
            bad = 1
        elif have < want:
            print(f'{path}: {nm} is {have} bytes, under {want}', file=sys.stderr)
            bad = 1
        else:
            print(f'{nm}: {have} bytes (at least {want})')
    return bad


if __name__ == '__main__':
    sys.exit(main(sys.argv))
