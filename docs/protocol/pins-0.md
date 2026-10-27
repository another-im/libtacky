# Pinned messages (`urn:tacky:pins:0`)

| | |
|---|---|
| **Namespace** | `urn:tacky:pins:0` (PEP node and payload) |
| **Status** | Implemented, 🔵 MOSTLY in docs/features.md |
| **Since** | v0.9.9-alpha6 (as `urn:libtacky:pins:0`); `urn:tacky:pins:0` since v1.0.0-alpha7; sealed since v1.0.0-alpha5; stamp order since 1.1.0-beta1 |
| **Code** | `tacky/xmpp/modules/chatsync.tcl` (`pin_message`, `unpin_message`, `pinned_messages`, `PinId`, `PublishPins`, `ApplyPinsItem`) |
| **Disco feature** | `urn:tacky:pins:0+notify` (`chatsync.tcl:constructor`) |
| **Depends on** | XEP-0163, XEP-0223, XEP-0359 (message ids), [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

The account's pinned messages, per chat, on every device of the account.
Pins are the account's own: nothing is sent to the chat's peer.

## 2. Version history

`urn:libtacky:pins:0` from v0.9.9-alpha6; sealed since v1.0.0-alpha5;
`urn:tacky:pins:0` since v1.0.0-alpha7. The old name is not read. An item in
clear is still read (while no stamp is kept here) and, from a device without
an OMEMO identity, still written. Since 1.1.0-beta1 a sealed list is applied
only when newer than the one here; the wire is unchanged (the stamp on
`<sealed/>`, which every sealed list carries).

## 3. Wire format

One item, id `current`, every chat's pins (`PublishPins`):

```xml
<pins xmlns='urn:tacky:pins:0'>
  <chat jid='romeo@example.net'>
    <message id='2d6f1c0a-8a1e-4f0e-9b8c-6a0d2c5e7f10' at='2026-10-21T13:58:02Z'/>
    <message id='kX9vQ2' at='2026-10-21T14:01:40Z'/>
  </chat>
  <chat jid='council@rooms.example.org?join'>
    <message id='1729511234567890' at='2026-10-20T08:00:00Z'/>
  </chat>
</pins>
```

- `jid`: the chat key (a bare JID, or `room@service?join`).
- `id`: the message's XEP-0359 server stanza-id, else its origin-id, else the
  id we sent it under (`PinId`): an id every device of the account can find
  it by.
- `at`: when it was pinned, RFC 3339 UTC, whole seconds.
- Order: pinning order.

Sealed as in [sealed-1.md §3](sealed-1.md#3-wire-format), or the `<pins/>`
element in clear as the payload from a device without an OMEMO identity.

## 4. Node and configuration

PEP node `urn:tacky:pins:0`, private publish-options with
`pubsub#max_items` = `1` ([sealed-1.md §4](sealed-1.md#4-node-and-configuration)).
Read on `<Ready>`; events via `+notify`; resealable.

## 5. Processing

Writer: `pin_message` appends `{id, at}` unless the id is pinned already;
`unpin_message` removes every pin naming the message by any of its ids (or
resolving to its timestamp). The list is kept in the account's settings
(`chatsync_pins`), published whole (`PublishPins`), sealed or in clear
(`StatePayloadOut`: sealed, stamped past the clock and the stamp here,
which it becomes, the account setting `chatsync_pins_ts`), and
`chats <PinnedMessages>` is emitted per chat. As
with the mute list, a change made before the node's list is known is held
(`HeldPins`) and goes up over it once known, under the same rule as the
mute list's for an item not readable here (`UnreadableSigner`).

Reader (`StatePayloadIn`, `ApplyPinsItem`): the same rules as the
[mute list](mute-0.md#5-processing), stamp order included (`chatsync_pins_ts`). The remote list replaces the local one,
held chats excepted; entries whose `jid` is no chat key, and `<message/>`s
without an `id`, are dropped; an unparseable `at` reads as 0. Every chat
whose pins moved is told (`<PinnedMessages>`). A purge or delete empties
the list while no stamp is kept here, and, like a list in clear, never on a
device with an OMEMO identity.

## 6. Business rules

- Last writer wins; a chat not listed has no pins.
- A pin names a message by id; a message not stored on a device (yet)
  answers timestamp 0 in `pinned_messages`.

## 7. Security considerations

Sealed, the server sees the list's size and changes only; in clear, it
reads which messages are pinned. A sealed list no newer than the one here
is never applied, so the server cannot replay an older one the account
signed to a device that holds a stamp; one that holds none yet takes the
newest it is shown. See [sealed-1.md §7](sealed-1.md#7-security-considerations).

## 8. Interoperability

No other client reads the node; peers see nothing of a pin.
