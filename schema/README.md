# schema/

The machine-readable descriptions of libtacky, both generated into or
checked against the rest of the tree:

| file | what | tools |
|---|---|---|
| `tacky.schema.json` | the wire contract every host speaks to libtacky: each module, method, argument, reply, event and type. A method not in the schema does not exist. | `make gen-api` writes everything generated from it (lib/tackywire/methods.tcl, docs/API.md, HANDBOOK.md with the prose under docs/, the hosts' bindings and recorded surfaces); `make check-api` fails when the schema, the Tcl and the hosts disagree (`tools/api/`) |
| `tacky.doap` | the project's DOAP (XEP-0453): what libtacky is and the XEPs it supports, with their status, which xmpp.org's software list reads | generated from README.md's feature table by `make doap` (`tools/doap.py`; `--check` says whether it is current); part of `make docs` |

[HANDBOOK.md](../HANDBOOK.md) is the handbook and [docs/API.md](../docs/API.md) the reference as tables, both generated from the schema;
[ROBOTS.md](../ROBOTS.md) says how to add a method.
