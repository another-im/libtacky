**Where things are.** [ROBOTS.md](ROBOTS.md) has the architecture and the
layout: `native/` the libraries (the Rust crates tacky-core, the stream
core, and tacky-keyring; tacky-crypto; tacky-ratchet, the OMEMO ratchet;
tacky-media), `ext/` their Tcl bindings, `lib/` the Tcl packages
(`lib/taco/modules/*.tcl`, one module per protocol area, is most of the
client, and `lib/taco/session/` the XMPP session), `embed/` the C a host links, `schema/` the
wire contract, `docs/` this handbook's sources. The rules there are not
optional: build and test in the container, no real servers in tests,
peers' input is checked, secrets are redacted, one small commit per change
with a descriptive paragraph.

**The contract first.** `schema/tacky.schema.json` is the API: a method
not in it does not exist, and `lib/tackywire` refuses the frame. To add or
change a method: edit the schema (its format is `schema/README.md`), give
every argument and the reply a type and a doc string, run `make gen-api`
(it rewrites `lib/tackywire/methods.tcl`, `docs/API.md`, this handbook, and the
clients' `api.ts` and `TackyWire.swift` when their checkouts sit beside this
one), implement the `tackymethod` in the module, give `lib/tackywire`'s
reply table the reply's type when it is not a string, and run `make
check-api`, which compares the schema with the Tcl that implements it and
with the hosts that call it. Methods are `snake_case`, events
`<PascalCase>`, types `PascalCase`; a getter is a bare noun or `get_x`, a
setter `set_x`, a predicate `is_x` or `has_x`.

**A new XEP** is a module in `lib/taco/modules/<name>.tcl` (a snit type
like its neighbours), registered in `lib/taco/taco.tcl`, its disco feature
added in `caps.tcl`, its stanzas handled through the client bus with the
sender checked, its methods and events in the schema, and a suite
`tests/taco/test_<name>.tcl` over `mock_conn`: the happy path, a spoofed
sender, the errors. XEP-0333 chat markers in `message.tcl` and
`tests/taco/test_message*.tcl` are the worked example. Every fix gets a test
that fails without it.

**This handbook** is generated: the signatures from the schema, the prose
from `docs/`. `docs/using.md`, `docs/building.md`, `docs/debugging.md` and
`docs/hacking.md` are its hand-written parts; `docs/modules/<module>.md`
is spliced after that module's signatures (none exist yet: write one when a
module needs more than its doc strings say); `docs/guides/NN-title.md` are
the guides, each starting with its `## Title`; `docs/order` is the modules'
order. `make gen-api` rewrites `HANDBOOK.md`, `make check-api` fails when it
is stale.

**Generated, never edited.** `docs/API.md`, `HANDBOOK.md`,
`lib/tackywire/methods.tcl`, the surfaces `tests/taco/{qt,ios}_surface.tcl`,
`native/tacky-core/include/tacky_ffi.h` (`make headers`, cbindgen) and the
README's tables (`make stats`, `tools/stats.py`) and `schema/tacky.doap`
(`make doap`). `make docs` runs all of it.
