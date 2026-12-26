# otr

Off-the-Record chats, each a chat of its own beside the contact's ordinary one. In a build with WITH_OTR=1 only.

| file | |
|---|---|
| `otr.tcl` | the chats: start, verify, end |
| `otr-protocol.tcl` | OTR version 3 without XMPP (package `tacky::xmpp::otr`) |

| XEP | |
|---|---|
| 0364 OTR, 0378 OTR Discovery | `otr.tcl` |
