# Per-chat OMEMO choice (`https://ns.another.im/omemo-chats/0`)

> **Superseded by sync/0 in 1.4.0.** Each chat's choice is an entry
> `omemo-chat/<jid>` of the sync store's verified tier
> ([sync-0.md §7.4](sync-0.md#74-libtackys-own-entries-space-tacky-since-140)),
> merged per chat. An updated device reads this node once, under the rules
> below, to move its list into the store (§7.5), and never writes it,
> subscribes to it (`+notify`) or seals it again; once moved it deletes it
> (an owner `<delete/>`, once per device; sync-0.md §7.5). A 1.3.10 device
> puts it back at its next session and sees it as it last wrote it and goes on reading
> and writing it, alone or with other 1.3.10 devices: it gets no choice made
> on an updated device, nor they one of its, until it updates and its list
> is put into the store at the list's stamp (a newer entry there wins; a
> chat switched back to the default meanwhile elsewhere may come back). The
> rest of this file describes the node as 1.3.10 wrote it.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/omemo-chats/0` (node and payload) |
| **Status** | Superseded in v1.4.0 by `omemo-chat/<jid>` in [sync/0](sync-0.md) (read once to move, never written) |
| **Since** | libtacky v1.0.0-beta4 |
| **Code** | `tacky/xmpp/modules/omemo.tcl` (section "Synced with our other devices: the chats' switches and modes"), `tacky/xmpp/modules/pte_seal.tcl` (`tacky_pte_list`) |
| **Disco feature** | `https://ns.another.im/omemo-chats/0+notify` (XEP-0163 notification filter) until 1.3.10; none since 1.4.0. No plain feature. |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0384, XEP-0477, [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

Every chat where the user made an explicit OMEMO choice -- the encryption
switch (`omemo set_enabled`) and the profile mode (`omemo set_mode`: `auto`,
`modern` for OMEMO 2 alone, `legacy` for OMEMO 0.3 alone) -- as one list
shared by the account's devices.

- A newer list replaces the choices whole; a chat it does not list goes
  back to the default.
- The server must not be able to switch a chat's encryption off: it can
  neither plant a list, nor replay an older one, nor sign one with a device
  it added to the account's device list.

## 2. Version history

- `https://ns.another.im/omemo-chats/0`: the only version, always sealed under
  `https://ns.another.im/sealed/1`.
- Since 1.4.0 an own device counts as one the user verified when it is
  trusted here, here as for every `-signer verified` list
  ([sealed-1.md §5.2](sealed-1.md#52-reading)), and only a comparison
  trusts one (the verify window, a scanned code, a device link, or such a
  verification synced); one trusted before 1.4.0 without a comparison
  still counts, and one the blind-trust setting alone covers (undecided)
  does not. The wire is unchanged.

## 3. Wire format

The plaintext, built by `tacky/xmpp/modules/omemo.tcl:ChatsItem`:

```xml
<chats xmlns='https://ns.another.im/omemo-chats/0'>
  <chat jid='alice@example.org' enabled='1' mode='modern'/>
  <chat jid='bob@example.net' enabled='0' mode='auto'/>
  <chat jid='team@conference.example.org' mode='legacy'/>
</chats>
```

- One `<chat/>` per chat with an explicit choice, sorted by JID
  (`omemo.tcl:chatsSnapshot`). `jid` is the chat's bare JID: a contact's,
  or a room's (a room is listed by its bare JID, without `?join`).
- `enabled`: `1` or `0`; absent when the user never switched the chat.
- `mode`: `auto`, `modern` or `legacy`; always written, `auto` when not set.
  A reader takes a missing `mode` as `auto`.

On the node the item is a XEP-0477 item under `https://ns.another.im/sealed/1`, item id
`current`, published with the private options; see
[chatpins-0.md](chatpins-0.md) section 3 for the full publish, which differs
only in the node name.

## 4. Node and configuration

- Node `https://ns.another.im/omemo-chats/0` on the account's own PEP service, one
  item, id `current`.
- Publish-options (`pte_seal.tcl:privateOptions` with 1):
  `pubsub#persist_items` true, `pubsub#max_items` 1,
  `pubsub#send_last_published_item` never, `pubsub#access_model`
  whitelist; through `pubsub.tcl:publishPrivate` only.
- PEP notifications with `+notify`; events from the account's own bare JID
  only.

## 5. Processing

Declared by the omemo module (`omemo.tcl`, constructor) as `pte_seal sync
omemo-chats` with: `-signer verified`, `-stamp chatsTs`, `-snapshot
ChatsItem`, `-apply ApplyChatsItem`; no `-merge`, no `-ahead`.

Writer:

- The choices are the account settings `omemo.enabled.<jid>` and
  `omemo.mode.<jid>`; the list's stamp is `omemo.chats_ts` (microseconds).
- Every `set_enabled` or `set_mode` stamps past the clock and the old stamp
  and publishes (`omemo.tcl:ChatChoiceChanged`).
- A list never stamped (0) is not published; after the read on `<Ready>`
  the list goes up when its stamp is newer than the node's.

Reader (`pte_seal.tcl:tacky_pte_list Apply`, then
`omemo.tcl:ApplyChatsItem` and `omemo.tcl:applyRemoteChats`):

1. Sealed, by this account, stamped, opened as [sealed-1.md](sealed-1.md)
   says, and signed by this device or by a device of ours **the user
   verified** (`-signer verified`, `pte_seal.tcl:openSealed`). A device
   OMEMO encrypts to only through blind trust does not qualify, since the
   server can add such a device to our device list. An item signed by a
   device that is merely undecided under blind trust is ignored (not
   refused) and read again when our own devices' trust changes (`omemo
   <TrustList>` for our JID).
2. A stamp no newer than `omemo.chats_ts` is ignored, so an old "off"
   cannot be replayed.
3. The plaintext must be `<chats xmlns='https://ns.another.im/omemo-chats/0'/>`. A
   `<chat/>` is left out when its `jid` ends in `?join` or is no chat JID
   (`chatsync.tcl:IsChatJid`), its `enabled` is none of empty, `0`, `1`,
   its `mode` is no mode, or its JID was seen before (the first is kept).
4. The list replaces the choices whole: a chat it does not list gets its
   switch and mode cleared. The stamp is taken from the item; nothing is
   published back. Every chat whose choice moved is told to the host as
   the user's own switch would be: `omemo <Enabled>`, `<ChatState>`, and
   `<RoomStatus>` for a room.

## 6. Business rules

- Only chats with an explicit choice are listed; the default (no switch,
  mode `auto`) is the absence of an entry.
- Switching a room on still requires it to be eligible here
  (`omemo.tcl:set_enabled`); a synced switch is applied as a setting
  without that check, and the room's status says whether it holds.
- Without an OMEMO identity nothing is sealed, so the choices stay on the
  device.

## 7. Security considerations

- The server sees the node, item id, stamp, size and recipient device ids;
  not which chats are encrypted.
- It cannot plant a list nor alter one (signature over content, node, item
  id and stamp), cannot replay an older one (stamp), and cannot use a
  device it added to the device list (verified signer only).
- It can withhold the item or delete the node: the choices here stay as
  they are.

## 8. Interoperability

No other client reads this node; the node is whitelist. A device of ours
that has no verified device besides itself publishes its choices but reads
none of the others' until the user verifies the device that wrote them.
