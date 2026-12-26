# Pinned messages (`https://ns.another.im/pins/0`)

> **Removed in 1.3.0.** This node is no longer written or read by libtacky:
> its data is the hosts', kept in the sync store or shared items
> ([sync-0.md](sync-0.md)). Its data is not carried over: each device
> deletes this node once, unread (sync-0.md section 7.2); the 1.2 line's
> `urn:tacky:` node is left to 1.2 devices. The rest of this file describes
> the format 1.3 betas wrote.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/pins/0` (PEP node and payload) |
| **Status** | Implemented, 🔵 MOSTLY in docs/features.md |
| **Since** | v0.9.9-alpha6 (as `urn:libtacky:pins:0`); `https://ns.another.im/pins/0` since v1.3.0-beta4 (its `urn:` name of README.md's rename table from v1.0.0-alpha7); sealed since v1.0.0-alpha5; stamp order since 1.1.0-beta1; `<also/>` since 1.3.0 |
| **Code** | Until 1.3.0: `tacky/xmpp/notify/mute.tcl` (`pin_message`, `unpin_message`, `pinned_messages`, `RowIds`, `PinTs`, `PublishPins`, `ApplyPinsItem`, `OnInserted`, `FetchUnresolved`) |
| **Disco feature** | `https://ns.another.im/pins/0+notify` (`mute.tcl:constructor`) |
| **Depends on** | XEP-0163, XEP-0223, XEP-0359 (message ids), [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

The account's pinned messages, per chat, on every device of the account.
Pins are the account's own: nothing is sent to the chat's peer.

## 2. Version history

`urn:libtacky:pins:0` from v0.9.9-alpha6; sealed since v1.0.0-alpha5;
`https://ns.another.im/pins/0` since v1.3.0-beta4 (its `urn:` name of README.md's rename table from v1.0.0-alpha7). The old name is not read. An item in
clear is still read (while no stamp is kept here) and, from a device without
an OMEMO identity, still written. Since 1.1.0-beta1 a sealed list is applied
only when newer than the one here; the wire is unchanged (the stamp on
`<sealed/>`, which every sealed list carries). Since 1.3.0 a `<message/>`
may carry `<also/>` children; a reader without them ignores them (and
drops them when it next publishes the list).

## 3. Wire format

One item, id `current`, every chat's pins (`PublishPins`):

```xml
<pins xmlns='https://ns.another.im/pins/0'>
  <chat jid='romeo@example.net'>
    <message id='2d6f1c0a-8a1e-4f0e-9b8c-6a0d2c5e7f10' at='2026-10-21T13:58:02Z'>
      <also id='b3c1e7d2-5f0a-4c8e-9d61-1a2b3c4d5e6f'/>
    </message>
    <message id='kX9vQ2' at='2026-10-21T14:01:40Z'/>
  </chat>
  <chat jid='council@rooms.example.org?join'>
    <message id='1729511234567890' at='2026-10-20T08:00:00Z'/>
  </chat>
</pins>
```

- `jid`: the chat key (a bare JID, or `room@service?join`).
- `id`: the message's XEP-0359 server stanza-id, else its origin-id, else the
  id we sent it under (`RowIds`): an id every device of the account can find
  it by. In a room: the room's stanza-id, else (our own send the room has
  not given one yet) the id we sent it under; never an origin-id, which is
  the occupant's to choose.
- `<also id/>` (optional, at most four are read): the message's other ids
  (its origin-id, the id we sent it under), for a device that holds it
  under one of those alone: a 1:1 message sent from one device has no
  stanza-id there, while the carbon gave the others one. Never in a room's
  `<chat/>` (a reader ignores them there).
- `at`: when it was pinned, RFC 3339 UTC, whole seconds.
- Order: pinning order.

Sealed as in [sealed-1.md §3](sealed-1.md#3-wire-format), or the `<pins/>`
element in clear as the payload from a device without an OMEMO identity.

## 4. Node and configuration

PEP node `https://ns.another.im/pins/0`, private publish-options with
`pubsub#max_items` = `1` ([sealed-1.md §4](sealed-1.md#4-node-and-configuration)).
Read on `<Ready>`; events via `+notify`; resealable.

## 5. Processing

Writer: `pin_message` appends `{id, at, also}` (`RowIds`: stanza-id,
origin-id, own id, the first as `id`) unless a pin names the message by
any of them already; `unpin_message` removes every pin naming the message
by any of its ids (or resolving to its timestamp). The list is kept in the account's settings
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
whose pins moved is told (`<PinnedMessages>`).

A pin resolves by `id`, then each `<also/>`; in a room by `id` alone, as
the room's stanza-id or the id of a send of ours (`refTargetTs`,
`ownTargetTs`), never by an occupant's origin-id. One naming a message not
stored here is kept; when a row carrying one of its ids is stored (live,
a catch-up or history page, any batch: `messagestore:<Inserted>`) the
chat's pins are told again (`OnInserted`). One still unresolved is asked
of the chat's archive by its `id` alone, one query per pin, `max` 1
(XEP-0313 `ids` field, `mam queryChat -ids`): an origin-id or our own id
is no stanza-id of the archive, and ejabberd answers item-not-found for a
whole query naming one; a pin the archive does not hold fails its own
query alone. An archive that takes no `ids` field (no
`urn:xmpp:mam:2#extended`: ejabberd through 26.09) is paged to it
instead: RSM `after` the pinned id, `max` 1, then `before` the message
that came (or the newest when none came), `max` 1, keeping only a result
under the pinned id (`FetchAround`). Held while the chat syncs and asked
once it settles, once per pin a session and at most 64 a session
(`FetchUnresolved`); a room we are neither in nor have bookmarked is not
asked. What comes is stored as a fetched island when it carries the id
(`message pages storeFetched`). A purge or delete empties
the list while no stamp is kept here, and, like a list in clear, never on a
device with an OMEMO identity.

## 6. Business rules

- Last writer wins; a chat not listed has no pins.
- A pin names a message by id; a message not stored on a device (yet)
  answers timestamp 0 in `pinned_messages` until it is stored, when
  `<PinnedMessages>` tells the chat again.

## 7. Security considerations

Sealed, the server sees the list's size and changes only; in clear, it
reads which messages are pinned. A sealed list no newer than the one here
is never applied, so the server cannot replay an older one the account
signed to a device that holds a stamp; one that holds none yet takes the
newest it is shown. See [sealed-1.md §7](sealed-1.md#7-security-considerations).
A device that lacks a pinned message asks the archive for it by its id,
so the server (or a room's archive) learns that this account wanted that
message, as it would from a history page reaching it; a secret chat's
pins are never asked for, nor those of a room we are neither in nor have
bookmarked. In a room an occupant chooses its messages' origin-ids, so a
room's pin names and finds its message by the room's stanza-id (or our
own send's id) alone: an occupant's message cannot stand for the pinned
one on a device that lacks it.

## 8. Interoperability

No other client reads the node; peers see nothing of a pin.
