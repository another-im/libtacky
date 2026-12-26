# schema/

The machine-readable descriptions of libtacky, both generated into or
checked against the rest of the tree:

| file | what | tools |
|---|---|---|
| `tacky.schema.json` | the wire contract every host speaks to libtacky: each module, method, argument, reply, event and type. A method not in the schema does not exist. | `make gen-api` writes what is generated from it in this repository (tacky/core/methods.tcl), `make handbook` the handbook (HANDBOOK.md, with the prose under docs/), and `tools/api/api.py gen --ts FILE`, `--swift FILE` or `--rust FILE` a host's bindings; `make check-api` fails when the schema and the Tcl disagree (`tools/api/`) |
| `tacky.doap` | the project's DOAP (XEP-0453): what libtacky is and the XEPs it supports, with their status, which xmpp.org's software list reads | generated from README.md's feature table by `make doap` (`tools/doap.py`; `--check` says whether it is current); part of `make docs` |

[HANDBOOK.md](../HANDBOOK.md) is the handbook, generated from the schema by `make
handbook`; [ROBOTS.md](../ROBOTS.md) says how to add a method.
