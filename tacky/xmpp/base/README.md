# base

What every other folder stands on: addresses, XML nodes, forms, errors, the log. Nothing here knows an account, and nearly nothing a network. `xmpp.tcl` loads most of it as the package `tacky::xmpp`.

| file | |
|---|---|
| `jid.tcl` | the `jid` command: addresses parsed, checked and prepared for comparison (RFC 7622) |
| `nicktables.tcl` | the character tables `jid nick-safe` needs; made by tools/nicktables.py, not edited |
| `node.tcl` | a stanza as a dict, and `j`, which builds one |
| `xsearch.tcl` | search and filter in such a dict |
| `number.tcl` | reads a number that came off the wire, by its length first |
| `sha1.tcl` | SHA-1, the digest XEPs name things by: tacky::crypto's, or tcllib's in a build without it |
| `forms.tcl` | data forms |
| `fail.tcl` | how a handler of a request fails: the one rule of the client and the component |
| `msglimit.tcl` | how large a received message may be and still be read |
| `sce.tcl` | the envelope that OMEMO 2 and others encrypt (package `tacky::xmpp::sce`) |
| `bob-element.tcl` | a small blob named by its hash: its id, its check, its element |
| `bob.tcl` | the module over it: blobs we serve, and fetch from others |
| `rsm.tcl` | paged requests and answers |
| `bus.tcl` | the events between the modules of one client or component |
| `hashcash.tcl` | the proof of work a registration or a CAPTCHA may ask for |
| `log.tcl` (jlog) | the log: levels, sinks, stanzas with their secrets taken out |
| `redact.tcl` | takes secrets out of what is logged |
| `reserved.tcl` | the error of a method that is in the API and not written yet |

| XEP | |
|---|---|
| 0004 Data Forms, 0068 Field Standardization for Data Forms, 0221 Data Forms Media Element | `forms.tcl` |
| 0059 Result Set Management | `rsm.tcl` |
| 0158 proof of work | `hashcash.tcl` |
| 0231 Bits of Binary | `bob-element.tcl`, `bob.tcl` |
| 0420 Stanza Content Encryption | `sce.tcl` |
