# api/

`tacky.schema.json` is the wire contract every host speaks to libtacky:
each module, method, argument, reply, event and type. A method not in the
schema does not exist. `make gen-api` writes everything generated from
it, and `make check-api` fails when the schema, the Tcl and the hosts
disagree.

[docs/API.md](../docs/API.md) is the reference, generated from this file;
[docs/ROBOTS.md](../docs/ROBOTS.md) says how to add a method.
