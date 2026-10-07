## Layout

| directory | what |
|---|---|
| `tacky-*/` | the libraries: Rust crates, the OMEMO ratchet, media |
| `ext/` | their Tcl bindings |
| `tacky/` | the Tcl packages; `tacky/xmpp/client/modules/` is most of the client, `tacky/xmpp/session/` the XMPP session |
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

    python3 tools/api/api.py gen --ts api.ts --swift TackyWire.swift

## Adding a XEP

- a module `tacky/xmpp/client/modules/<name>.tcl`
- its methods and events in the schema
- a suite `tests/client/test_<name>.tcl`: the normal case, a spoofed sender,
  the errors

## Generated files

Never edit these by hand; `make docs` rewrites them all.

- `tacky/wire/methods.tcl`
- `tacky-core/include/tacky_ffi.h`
- the README's tables
- `schema/tacky.doap`
- the handbook, `dist/HANDBOOK.md` (`make handbook`); a build output, not
  tracked in git. Its Tcl reference part comes from the file headers of the
  `tacky::*` packages: a public command goes in its file's header, or
  `make check-api` fails
