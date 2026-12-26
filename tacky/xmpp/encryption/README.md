# encryption

One folder for each way to encrypt a chat. Which a build has is set in protocols.mk: OMEMO unless it is taken out, the others where they are asked for.

| file | |
|---|---|
| `mediaseal.tcl` | random bytes, digests, and files sealed under a key of their own (XEP-0454) |
| `sas.tcl` | the short string two people compare by eye: seven emoji of a key |

- `omemo/` OMEMO
- `openpgp/` OpenPGP
- `otr/` OTR, chats of their own beside the ordinary one
- `mtproto/` secret chats as Telegram has them
- `olm/` Olm and Megolm, between XMPP accounts and with Matrix
