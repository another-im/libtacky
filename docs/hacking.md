## Layout

| directory | what |
|---|---|
| `tacky-*/` | the libraries: Rust crates, the OMEMO ratchet, media |
| `ext/` | their Tcl bindings |
| `tacky/` | the Tcl packages; `tacky/xmpp/` is most of the client, `tacky/xmpp/session/` the XMPP session |
| `embed/` | the C API a host links |
| `schema/` | the wire contract |
| `docs/` | this handbook's prose |

## Adding a method

1. Add it to `schema/tacky.schema.json`, with types and a doc string.
2. Run `make gen-api`.
3. Implement it in the module.
4. Run `make check-api`.

Naming: methods `snake_case`, events `<PascalCase>`, types `PascalCase`.

A host can generate typed bindings from the schema:

    python3 tools/api/api.py gen --ts api.ts --swift TackyWire.swift --rust tacky_api.rs

## Adding a XEP

- a module `tacky/xmpp/<folder>/<name>.tcl`, with a line in
  `tacky/xmpp/modules.tcl` and in the folder's README.md
- its methods and events in the schema
- a suite `tests/client/test_<name>.tcl`: the normal case, a spoofed sender,
  the errors

## Generated files

Never edit these by hand; `make docs` rewrites them all.

- `tacky/core/methods.tcl`
- `tacky-core/include/tacky_ffi.h`
- the README's figures and docs/tests.md's tables
- `schema/tacky.doap`
- the handbook, `HANDBOOK.md` (`make handbook`), committed so the README
  can link it. Its Tcl reference part comes from the file headers of the
  `tacky::*` packages: a public command goes in its file's header, or
  `make check-api` fails

## The crate repositories

`tacky-core`, `tacky-crypto`, `tacky-keyring`, `tacky-omemo`, `tacky-otr`,
`tacky-mtproto` and `tacky-media` are also published as repositories of their own. They are
mirrors made from this one, not places to commit: change a crate here, and
the next publish carries the change over.

    make subtree-dry-run    # split each crate, print what would be pushed
    make subtree-push       # split and push each one as its repository's main

Both run on the host, from a clean tree (`tools/subtree.sh`).
