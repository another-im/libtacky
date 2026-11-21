# Shared pins (`https://ns.another.im/pin/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/pin/0` (message payload and disco feature) |
| **Status** | Implemented, 🔵 MOSTLY in docs/features.md |
| **Since** | v1.2.3 |
| **Code** | `tacky/xmpp/modules/chats.tcl` (`pin_shared`, `unpin_shared`, `shared_pins`, `SharedPinVerdict`, `AdminNow`, `ApplySharedPin`); `message.tcl` `ParsePatch` |
| **Disco feature** | `https://ns.another.im/pin/0` (`chats.tcl:constructor`) |
| **Depends on** | XEP-0045, XEP-0359, XEP-0421, XEP-0428, XEP-0334, XEP-0384 |

## 1. Purpose and requirements

A message pinned for everyone in a chat, which every client of the chat
that reads this namespace shows as pinned. Beside the account's own pins
([pins-0.md](pins-0.md), "pin for me"), which nothing here changes.

- In a 1:1 chat either party may pin while their subscription is mutual.
- In a room a moderator, admin or owner may pin.
- Anyone allowed to pin may unpin any shared pin.
- No XEP covers this; XEP-0461 and XEP-0444 lend the way a message is named.

## 2. Version history

New in v1.2.3. Since v1.3.0 the marker has no body: 1.2.x sent the
fallback "pinned a message" (XEP-0428), which clients that do not read
this namespace showed as a message. Readers take both forms.

## 3. Wire format

A message to the chat (type `chat` or `groupchat`):

```xml
<message to='council@rooms.example.org' type='groupchat' id='pin-1730000000000000'>
  <origin-id xmlns='urn:xmpp:sid:0' id='pin-1730000000000000'/>
  <pin xmlns='https://ns.another.im/pin/0' id='1729511234567890' action='pin'/>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

- `id`: the message pinned, as the chat references it: the room's
  stanza-id in a room, the origin-id (else the message's id) in a 1:1
  chat, as XEP-0461 replies and XEP-0444 reactions name it. A reader
  finds a room's message by its stanza-id alone: an origin-id is the
  occupant's to choose.
- `action`: `pin` or `unpin`.
- No body, as a XEP-0444 reaction has none: a client that does not read
  the namespace shows nothing. `<store/>` keeps the marker in the archive
  and offline storage, where a device that was away reads it. A 1.2.x
  sender's body (`pinned a message`, `unpinned a message`, marked whole
  by XEP-0428) is never shown here.
- The message's own id is an ordinary send id: nothing outside an
  envelope says it is a pin.
- Nothing else is read. A later version may add an optional `by`, for a
  marker the room itself sends on a moderator's behalf.

Under OMEMO the marker goes inside the OMEMO 2 (XEP-0420) envelope, the
envelope holding `<pin/>` alone; beside the ciphertext stand only the
XEP-0380 hint, the origin-id and `<store/>`. Where the chat reaches a
device on OMEMO 0.3 alone, which has no envelope, the marker goes in the
clear: the pinned message's id and the action, what 1.2.x's 0.3 form
showed beside its ciphertext as well. A reader still takes an outer
`<pin/>` beside a 0.3 ciphertext (1.2.x senders); a 0.3 message carrying
one that this device cannot open is dropped, not shown as unreadable.

## 4. Processing

Sending (`chats pin_shared`, `unpin_shared`): refused locally unless we
may pin there (section 1: our subscription with the contact is `both`;
our role in the room is moderator or our affiliation admin or owner; a
room's private chat, OTR, MTProto and encrypted Matrix chats are refused),
and refused while the stream is down. The new state applies here at once,
stamped by our clock until the server's copy (a room's echo, the archive)
gives its stamp; an error bounce of the marker puts the state back.

Receiving: a message carrying `<pin/>` is never stored as a message, a
1.2.x sender's fallback body included. It is accepted when it is:

- from one of our own devices (a carbon, the archive, a room's echo); a
  room's marker from history is ours only by the occupant id the room
  vouches for;
- in a 1:1 chat, from the contact while the subscription is `both`, in a
  message of type `chat` or `normal`;
- in a room, live: from an occupant whose role is moderator or whose
  affiliation is admin or owner now, by the room's presence (the
  occupant id must match where the room vouches for ids);
- in a room, from history (the join's replay or the archive): from an
  admin or owner now, identified by the occupant id the room vouches for
  (an occupant present with it, or the real JID the room once showed for
  it). A room without XEP-0421 occupant ids has live pins only.

Anything else is dropped (logged once per sender). Per pinned message the
newest accepted marker decides; a marker whose own id was applied already
changes nothing; unpins are kept, so an older pin read later from the
archive does not bring a message back. A marker naming a message not stored
here is kept by its id.

## 5. Business rules

- An unpin changes pin state only; the message stays.
- `<SharedPins>` names every shared pin of the chat after a change.
- Kept per chat on the device (module state), rebuilt from the markers,
  and forgotten with the chat (OTR and MTProto forget, a declined room).
- At most 50 pins and 200 kept unpins per chat: past that the oldest
  unpins go, then the oldest pins of messages not stored here, and a pin
  still past the cap is dropped.

## 6. Security considerations

The rules are each client's: a peer or occupant not allowed can send a
marker, and other clients that read it may show it. A room's history
counts a marker only for an admin or owner now, so a moderator who lost
the role cannot pin from the archive, and neither can whoever held a nick
before. Where a 0.3 device is reached the server sees which message was pinned
and whether it was pinned or unpinned, and can forge a clear marker from
a sender allowed to pin (as it can a clear message there).
Room history counts only senders known by occupant id, so a sender's own
`muc#user` item or a reused nick proves nothing.

## 7. Interoperability

Other clients show nothing: there is no body, and no XEP covers message
pins (Conversations, Dino, Fluux, Kaidan ignore the element). A 1.2.x
reader takes the bodiless form in a 1:1 chat; in a room it drops a
bodiless groupchat message live and reads the marker from the room's
archive. Clients reading this namespace
advertise `https://ns.another.im/pin/0`.
