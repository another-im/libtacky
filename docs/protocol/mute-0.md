# Synced mute list (`https://ns.another.im/mute/0`)

> **Superseded in 1.4.0** by the sync store's open tier: one entry
> `mute/<chat>` per chat ([sync-0.md §7.4](sync-0.md#74-libtackys-own-entries-space-tacky-since-140)).
> This node is read once per device to move its list into the store
> (§7.5 there), then never read, written, sealed again or advertised; once
> moved the device deletes it (an owner `<delete/>`, once per device), and
> a 1.3.10 device puts it back with its next mute change. What follows describes the node as 1.3.10 and older use it.
> A 1.3.10 device sees the list as it was last written here, and goes on
> reading and writing it with other 1.3.10 devices; it gets no change from
> updated devices nor they from it until it updates, when its list is
> merged in at its stamp. A room's mute still reaches it through the
> bookmark's XEP-0492 setting where the host writes one. A device without
> an OMEMO identity no longer publishes its list in clear: its store stays
> on the device.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/mute/0` (PEP node and payload) |
| **Status** | Superseded in v1.4.0 by `mute/<chat>` entries of [sync/0](sync-0.md) (read once to move, never written) |
| **Since** | v0.9.9-alpha3 (under an older prefix); `https://ns.another.im/mute/0` since v1.3.0-beta4 (its `urn:` name of README.md's rename table from v1.0.0-alpha7); sealed since v1.0.0-alpha5; `back` since v1.0.5; stamp order since 1.1.0-beta1; `quiet` since v1.3.0 |
| **Code** | `tacky/xmpp/modules/chatsync.tcl` (since 1.4.0 the move: `OnSettled`, `OnOldRead`, `OldPayload`, `OldApply`, `Move`; until 1.3.10 `PublishMutes`, `StatePayloadOut`, `StatePayloadIn`, `ApplyMuteItem`), `tacky/xmpp/modules/notify.tcl` (the policy), `tacky/xmpp/modules/push.tcl` (push mute lists) |
| **Disco feature** | `https://ns.another.im/mute/0+notify` until v1.3.10; none since v1.4.0 |
| **Depends on** | XEP-0163, XEP-0223, [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

The account's per-chat notification policy (muted, mentions, quiet, until
when, and for a room the level it returns to) is the same on all its devices.
The whole list is one item; the last writer wins.

## 2. Version history

- Under an older prefix since v0.9.9-alpha3, in clear; `urn:libtacky:mute:0`
  from v0.9.9-alpha6; sealed under `sealed:1` since v1.0.0-alpha5;
  `https://ns.another.im/mute/0` since v1.3.0-beta4 (its `urn:` name of README.md's rename table from v1.0.0-alpha7). Old names are not read.
- `back` added in v1.0.5; a list without it is read as before (§5).
- `quiet` added in v1.3.0 (libtacky#57), and `back='quiet'`; a list
  without it is read as before (§5).
- An item in clear is still read by a device without an OMEMO identity
  (while no stamp is kept here, §5) and, from such a device, still written.
  Since 1.1.5 a device with an OMEMO identity reads none, stamp or not.
- Since 1.1.0-beta1 a sealed list is applied only when newer than the one
  here (§5). The wire is unchanged: every sealed list ever written carries
  its stamp on `<sealed/>`, covered by the signature, so the lists of
  v1.0.0-alpha5 to 1.0.x are ordered the same way.
- Superseded in v1.4.0: read once to move into the sync store under the
  reader's rules of §5 (no publish, no `+notify`, no re-seal, no event
  handled); never written again, in clear or sealed.

## 3. Wire format

One item, id `current`. The payload (sealed, or in clear without an OMEMO
identity) is (`PublishMutes`):

```xml
<chats xmlns='https://ns.another.im/mute/0'>
  <chat jid='romeo@example.net' muted='1' mentions='1' until='never'/>
  <chat jid='council@rooms.example.org?join' muted='1' mentions='0'
        until='2026-10-21T22:00:00Z' back='all'/>
  <chat jid='nurse@example.org' muted='0' mentions='1' quiet='0'/>
  <chat jid='busy@rooms.example.org?join' muted='0' mentions='1' quiet='1'/>
</chats>
```

- `jid`: the chat key: a bare JID, or `room@service?join` for a room.
- `muted`, `mentions`: `0`/`1` (read as true for `1`, `true`, `yes`, `on`).
- `until`: `never`, or an RFC 3339 UTC time; absent for no mute end.
- `quiet`: `0`/`1`, written on every chat that is not muted (since
  v1.3.0): `1` for a chat on every message whose alerts make no sound
  unless they mention us. Never on a muted chat.
- `back`: `all`, `quiet` (since v1.3.0), `mentions` or `none`, only on a
  room's mute with an end: what the room returns to when the mute lapses.

Sealed, the item is a PTE element as in [sealed-1.md §3](sealed-1.md#3-wire-format)
with this as its plaintext; in clear, the `<chats/>` element is the item's
payload.

## 4. Node and configuration

PEP node `https://ns.another.im/mute/0`, private publish-options with
`pubsub#max_items` = `1` ([sealed-1.md §4](sealed-1.md#4-node-and-configuration)).
Read on `<Ready>`; events via `+notify`; resealable (one item).

## 5. Processing

Writer:

- The policy lives in the notify module; every change it reports
  (`notify <Settings>`) that did not come from this node is mirrored in the
  account's settings (`chatsync_mutes`) and the whole list is published
  (`OnSettings`, `PublishMutes`).
- A mute whose end has passed is published as what the lapse made of it
  (the default, or `back`), never as the mute with its end cut off.
- `StatePayloadOut`: sealed when this device has an OMEMO identity, else the
  `<chats/>` in clear (logged once a connection). Sealed, the stamp is the
  later of the clock and one past the stamp here (a list from a device whose
  clock runs ahead), and becomes the stamp here (the account setting
  `chatsync_mutes_ts`, microseconds).
- Nothing is published over a list not yet known (`Known`): until the
  node's read answers, or while its item is not readable here, a change is
  held (`HeldMutes`) and goes up over the account's list once it is read,
  the list's other chats kept (`MutesState`). An item not readable here
  (sealed by an own device that has not sealed it to this one yet) holds
  them until that device seals it again (it does at its next connect) or
  is no longer one of ours (the replaced phone, off the own device list
  after `PruneIdleOwn`'s 30 days or removed by the user); then the item is
  nobody's, the node counts as known and what is held goes up over it,
  logged (`UnreadableSigner`, since 1.1.5). Never on a timer: a list
  published over one this device never read would reset every entry it
  lacks on every other device.

Reader (`StatePayloadIn`, `ApplyMuteItem`):

- No PTE element, so no stamp: the `<chats/>` in clear is applied, and an
  item with neither (or a purge or delete event) empties the list, only
  while no stamp is kept here (`chatsync_mutes_ts` 0: nothing sealed was
  read or written on this device) and this device has no OMEMO identity.
  Otherwise it is ignored and logged ("not stamped, and a newer list was
  read here", or "not sealed, and this device seals"): a device that seals
  would sign what it took in clear for every device at its next change.
- A PTE element: well formed and by this account (`pteEnvelope`), with a
  stamp (else refused). A stamp no newer than the one here is ignored: an
  older one is a replay, an equal one this device's own publish or the
  same list sealed again for a new device. Then `openPte` (signer
  `usable`); `UNREADABLE` marks the node unreadable and it is read again on
  `omemo <TrustList>`; any other failure changes nothing. The plaintext
  must be a `<chats/>` of this namespace. Applied, its stamp becomes the
  one here.
- The remote list is the truth: each listed chat takes its policy; an entry
  whose `jid` is no chat key is dropped; a chat no longer listed returns to
  its kind's default (`notify.tcl:DefaultPolicy`: a room muted with mentions
  on, a one-to-one chat unmuted). Held chats keep this device's policy.
- `back` is taken only on a room's entry with a numeric end. An entry
  without `back` that otherwise equals this device's keeps this device's
  `back` (an older device republishing the list).
- `quiet` is taken only on an entry that is not muted. An entry without
  the attribute whose `muted` and `mentions` equal this device's keeps
  this device's `quiet` (an older device republishing the list).
- A purge or delete event empties the list, under the rule for what
  carries no stamp.

## 6. Business rules

- A chat not listed has the default policy.
- A room's mute silences mentions too unless `mentions='1'` (mentions only).
- `unmute` lands on the default, not on "every message". (Devices since
  1.4.3 put a room back to its level before the mute, which their entries in
  the sync store carry as `before`, [sync-0.md §7.4](sync-0.md#74-libtackys-own-entries-space-tacky-since-140);
  this node, written by none of them, never had it. A mute moved from it
  for good has no earlier level and unmutes to the default.)
- A quiet chat alerts with no sound unless the message mentions us; a
  mute ends it.
- The list also feeds push registrations (`push.tcl`: `apushMuted`,
  `apushMentionsOnly`, `apushQuiet`), from the notify module's view of it.

## 7. Security considerations

- Sealed, the server sees only that the list changed and its size. In clear
  (a device without OMEMO), it reads the list.
- The server cannot replay an older list the account signed once a device
  holds a stamp (since 1.1.0-beta1). A device that holds none yet (a fresh
  install, a device upgraded from 1.0.x before it reads or seals a list)
  takes the newest sealed list it is shown; a list in clear, which the
  server could have written, only when it has no OMEMO identity itself. It can withhold the item or empty the node; a device holding
  a stamp keeps its list.

## 8. Interoperability

No other client reads the node. A release before v1.0.0-alpha5 cannot read a
sealed list and shows every chat with the default policy.
