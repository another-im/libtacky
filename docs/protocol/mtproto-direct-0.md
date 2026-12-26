# https://ns.another.im/mtproto-direct/0 — Telegram-style secret chats between two XMPP devices

Status: **Parked to 2.0** (since 1.3.0; experimental 1.2.0 to 1.3.0-rc7).
Telegram's secret chat protocol run directly between two XMPP devices,
with no Telegram and no gateway: the DH halves (Telegram's prime, g 3) and
the sealed messages as iqs between the two full JIDs, the chat a local JID
`<contact>/mtproto-<n>`. The device code, this document's full text and
its suites (tests/client/test_mtproto_direct.tcl,
tests/integration/test_mtproto_direct.tcl) are kept by the tag
`park/mls-1.4`. Until it comes back a device neither advertises the
namespace nor answers its iqs, and a chat of it in a store loads `ended`,
reason `parked`, its history kept. The end-to-end engine it ran
(`tacky/xmpp/encryption/mtproto/mtproto-protocol.tcl`, tacky-mtproto) is the gateway mode's,
[mtproto-1.md](mtproto-1.md), and stays tested there.
