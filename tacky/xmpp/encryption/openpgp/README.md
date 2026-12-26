# openpgp

OpenPGP for XMPP. In a build with WITH_OPENPGP=1 only.

| file | |
|---|---|
| `openpgp.tcl` (ox) | our key and our contacts', and messages under them |
| `openpgp-protocol.tcl` | the two forms on the wire, without a client (package `tacky::xmpp::ox`) |

| XEP | |
|---|---|
| 0027 Current Jabber OpenPGP Usage | `openpgp-protocol.tcl` |
| 0373 OpenPGP for XMPP | `openpgp.tcl` |
| 0374 OpenPGP for Instant Messaging | `openpgp-protocol.tcl`, `openpgp.tcl` |
