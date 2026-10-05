# ROBOTS.md: for AI agents working in libtacky

Read [ARCHITECTURE.md](ARCHITECTURE.md) first. The rules below are not
optional.

## Where things are

- `lib/taco/modules/*.tcl`: one module per protocol area. Most features
  are Tcl.
- `native/tacky-xmpp/src`: the XMPP session (stream, auth, SM, transport).
  `native/tacky-core/src`: runner, TLS, C ABI. `tacky-keyring`: the vault.
- `ext/*`: the C Tcl bindings for the Rust crates, SQLCipher and TLS.
  `embed/`: the host-facing C API.
- `schema/tacky.schema.json`: the wire contract. `tools/api/`: its checker and
  generators; `docs/API.md` (tables) and `docs/DOC.md` (the handbook: the
  signatures from the schema, the prose from `docs/DOC/`) come from it.
- `tests/taco/`: the Tcl suites (`mock_conn.tcl`, `fakepeer.tcl` and
  `xmlpeer.tcl` are the peers). The Rust tests are in each crate's
  `tests/`.

## Rules

1. **Build and test only in the container** (`docker/run.sh …`), with every
   core (`make -j$(nproc)`, `tests/run.tcl -j $(nproc)`). The gate is
   `docker/in-image.sh all test REQUIRE=1`: a missing prerequisite fails,
   it never skips.
2. **Never start real XMPP servers or other containers** unless asked. Use
   the in-process peers.
3. **The wire contract.** A method not in the schema does not exist. Add it
   to `schema/tacky.schema.json` with a doc string, run `make gen-api`, and
   commit the regenerated files (in libtacky and in the clients beside it).
   `make check-api` must pass. Every method is `snake_case` (the older camelCase
   ones were renamed before the API froze, and check-api refuses a new one),
   events `<PascalCase>`, types `PascalCase`. Generated files (`docs/API.md`,
   `lib/tackywire/methods.tcl`, `tacky_ffi.h`, the surfaces, the clients'
   `api.ts` and `TackyWire.swift`) are never edited by hand.
4. **Every fix gets a test that fails without it.** Tests are named as
   sentences, in the style of the suite beside them.
5. **Commits.** Small, one per change. The message is one descriptive
   paragraph saying what changed and why. No `Co-Authored-By`.
6. **Security.** Never trust a peer's `from`, `<delay>` stamp, hash or id
   unchecked. Never log secrets (use `redact`). Never accept a certificate
   except through the pin or the 7-day exception. Never run peer data
   through `eval`, `subst` or a command prefix.
7. **XMPP only.** No Telegram, Matrix or mail code comes back.

## Adding a XEP, in short

1. Write a module in `lib/taco/modules/<name>.tcl` (a snit type like its
   neighbours), register it in `lib/taco/taco.tcl`, and add its disco
   feature to `caps.tcl`.
2. Handle stanzas through the client bus (`OnMessage` / IQ handlers). Check
   who sent each one.
3. Expose methods and events in the schema, run `make gen-api`, and give
   tackywire the reply types.
4. Test with `mock_conn` in `tests/taco/test_<name>.tcl`: the happy path, a
   spoofed sender, and errors.
5. Run `make test` and `make check-api` in the container.

XEP-0333 chat markers are a complete worked example: inbound parsing,
storage, the `message mark_displayed` method and the `<OwnRead>` event are
all in `lib/taco/modules/message.tcl`, and their tests are in
`tests/taco/test_message*.tcl`.
