# deltachat

Delta Chat, through a gateway that is a mail server (docs/protocol/mail-0.md). In a build with WITH_CHATMAIL=1, which WITH_OPENPGP=1 brings only.

| file | |
|---|---|
| `deltachat.tcl` (chatmail) | the module `chatmail`: contacts, invitations, messages, groups |
| `deltachatcall.tcl` (chatmailcall) | calls with a Delta Chat contact |
| `mail-protocol.tcl` | a Delta Chat message, read and written, without XMPP (package `tacky::xmpp::chatmail`) |
| `mime.tcl` | the mail's MIME |
| `autocrypt.tcl` | the keys in a mail's headers |
| `securejoin.tcl` | joining by an invitation code |
| `groups.tcl` | a group's id and member list |
