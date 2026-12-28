# Sealed signals and push (`https://ns.another.im/push/sealed-signals/0`)

> **Superseded by [hints-0.md](hints-0.md)** (since 1.4.0): a server names `https://ns.another.im/hints/0#sealed-signals`, and a client takes either feature.
> Read for one release, then removed. What follows describes the old name.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/push/sealed-signals/0` (a disco#info feature of a server) |
| **Status** | Legacy since v1.4.0: accepted beside `https://ns.another.im/hints/0#sealed-signals`; superseded by [hints-0.md](hints-0.md), removed in the release after 1.4.0 |
| **Since** | v1.2.4 |
| **Code** | `tacky/xmpp/messages/message/sealedsignals.tcl` (`form`, `send`, `GiveUp`, `flush`, `ServerTakes`, `OnServerInfo`, `sealable`), `tacky/xmpp/messages/message/tickwait.tcl`, `tacky/xmpp/messages/message/markers.tcl` |
| **Disco feature** | named by a server, never by a client |
| **Depends on** | XEP-0384 (OMEMO 2), XEP-0420, XEP-0357; XEP-0184, XEP-0333, XEP-0444 for the signals |

## 1. Purpose

A push service that counts any OMEMO payload as a message wakes the
recipient's phone, and counts an unread, for every receipt, marker and
reaction sealed in OMEMO 2. A server names this feature to say its push
service tells a bodyless sealed signal from a message. Only then does a
client seal those signals; elsewhere they stay in the clear, as before.

## 2. Wire format

The feature in the server's (the domain's) disco#info:

```xml
<query xmlns='http://jabber.org/protocol/disco#info'>
  ...
  <feature var='https://ns.another.im/push/sealed-signals/0'/>
</query>
```

A sealed signal is an ordinary OMEMO 2 message whose XEP-0420 content is
the receipt, marker or reaction; outside the envelope it carries an
`origin-id`, the XEP-0380 `<encryption/>` and the `<store/>` hint
(XEP-0420's business rules have the sender add it outside).

## 3. Processing (sender)

A receipt or chat marker to a 1:1 chat goes sealed only when (a reaction
no longer asks, since 1.5.0: hints-0.md §4.1):

- the chat is on OMEMO (`OutgoingEncMode` omemo), with no device of the
  peer's on 0.3 alone (`omemo encrypt_bodiless` succeeds);
- our server and the peer's server both name the feature (asked with
  `disco ask` once per domain on each stream, at most 1024 domains kept).

Else it goes in the clear: a room or a room's private chat, a server not
naming it, a device on 0.3 alone.

While a domain has not answered, or the keys are not ready, a signal of a
chat known to be on OMEMO 2 is held (at most 256, for `SignalHoldMs`,
15 s). At the deadline it goes in the clear when the servers never
answered, and is dropped when the keys never came (both servers take
sealed signals, so the clear form would tell the server what the envelope
hides). Any other chat goes on in the clear meanwhile.

A sealed receipt that need not be sent is not (since 1.5-rc7,
`message/tickwait.tcl`): each envelope is a stanza every archive keeps.
It waits 0.2 to 0.7 s on a device in use, 0.7 to 1.8 s on one that is not,
and is dropped when the sent carbon of another device of the account says
the same, or when a `<displayed/>` of this device or another covers it. The
second only where every online device of the contact names
`https://ns.another.im/hints/0`: other clients may show no delivery on a
marker alone. A device with no other of its account online and nobody
looking sends at once. Of the `<displayed/>` markers one chat makes within
half a second of one sent, the newest goes, at its end.

The receiver needs nothing new: a sealed receipt, marker or reaction is
read as any OMEMO 2 content.
