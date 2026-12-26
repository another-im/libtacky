# mtproto

Secret chats by MTProto 2.0, as Telegram has them, over a gateway that sees only ciphertext (https://ns.another.im/mtproto/1). In a build with WITH_MTPROTO=1 only.

| file | |
|---|---|
| `mtproto.tcl` | the chats: request, accept, messages and files, timers |
| `mtproto-protocol.tcl` | the protocol without XMPP (package `tacky::xmpp::mtproto`) |
