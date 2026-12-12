# Pinned chats (`https://ns.another.im/chatpins/0`)

> **Superseded in 1.4.0** by the sync store's open tier, an entry
> `chatpin/<chat>` `{"weight":N}` per pinned chat
> ([sync-0.md](sync-0.md) section 7.4), so pins made on two devices at
> once both hold. The store's open tier takes an item signed by any own
> device OMEMO encrypts to: the signer rule loosens from verified to usable
> by the owner's ruling (chat-list organisation decides nothing about
> security). Each device of 1.4.0 reads this node once, under the rules
> below, to move its list into the store (section 7.5), and never reads,
> writes or advertises it again; once moved it deletes the node (an owner
> `<delete/>`, once per device; section 7.5). A device of 1.3.10 puts it
> back at its next session as it last wrote it and goes on reading and
> writing it, alone or with other 1.3.10 devices; it gets no pin from an
> updated device nor they from it, until it updates and its list is merged
> in (the union at its stamp: nothing of it is lost, a pin taken away
> elsewhere meanwhile may come back). The rest of this file describes the
> node as 1.3.10 used it.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/chatpins/0` (node and payload) |
| **Status** | Superseded in v1.4.0 by `chatpin/<chat>` in [sync-0.md](sync-0.md) (read once to move it, never written) |
| **Since** | libtacky v1.0.0-beta1 |
| **Code** | `tacky/xmpp/modules/chatlist.tcl` (`pin`, `unpin`, `move`), `tacky/xmpp/modules/pte_seal.tcl` (`tacky_pte_list`) |
| **Disco feature** | `https://ns.another.im/chatpins/0+notify` (XEP-0163 notification filter) until v1.3.10; none since v1.4.0. No plain feature. |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0477, [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

The chats a user pinned to the top of the chat list, in pin order, shared by
every device of one account. XEP-0469 pins bookmarks, which are rooms only;
this list pins any chat: a one-to-one chat, a room, a room private message.

- One ordered list per account; a newer list replaces the older one whole.
- The server must not read the list nor plant or reorder entries.
- A device without an OMEMO identity keeps its pins to itself.

## 2. Version history

- `https://ns.another.im/chatpins/0`: the only version. Always sealed under
  `https://ns.another.im/sealed/1`.
- Since 1.1.0-beta1 a list is read only when signed by this device or one
  the user verified; before, any own device OMEMO would encrypt to. The
  wire is unchanged.
- Since 1.4.0 an own device counts as one the user verified when it is
  trusted here, here as for every `-signer verified` list
  ([sealed-1.md §5.2](sealed-1.md#52-reading)), and only a comparison
  trusts one (the verify window, a scanned code, a device link, or such a
  verification synced); one trusted before 1.4.0 without a comparison
  still counts, and one the blind-trust setting alone covers (undecided)
  does not. The wire is unchanged.

## 3. Wire format

The plaintext (the payload sealed into the item), built by
`tacky/xmpp/modules/chatlist.tcl:PinsItem`:

```xml
<chats xmlns='https://ns.another.im/chatpins/0'>
  <chat jid='alice@example.org'/>
  <chat jid='team@conference.example.org?join'/>
  <chat jid='team@conference.example.org/bob'/>
</chats>
```

- One `<chat/>` per pinned chat, first pinned first. `jid` is a chat JID as
  the chat list keys it: a bare JID for a one-to-one chat,
  `room@service?join` for a room, `room@service/nick` for a room private
  message.
- No other attributes or children are written.

On the node the item is a XEP-0477 item under `https://ns.another.im/sealed/1`, item id
`current`, stamped with the list's own stamp (section 5):

```xml
<iq type='set' id='p1'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='https://ns.another.im/chatpins/0'>
      <item id='current'>
        <encrypted xmlns='urn:xmpp:pte:0' by='me@example.org' type='https://ns.another.im/sealed/1'>
          <sealed xmlns='https://ns.another.im/sealed/1' ts='2026-10-21T09:14:03Z' usec='512331'>
            <payload iv='...'>...</payload>
            <key rid='1234567'>...</key>
            <key rid='7654321'>...</key>
            <sig by='1234567'>...</sig>
          </sealed>
        </encrypted>
      </item>
    </publish>
    <publish-options>
      <x xmlns='jabber:x:data' type='submit'>
        <field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>
        <field var='pubsub#persist_items'><value>true</value></field>
        <field var='pubsub#max_items'><value>1</value></field>
        <field var='pubsub#send_last_published_item'><value>never</value></field>
        <field var='pubsub#access_model'><value>whitelist</value></field>
      </x>
    </publish-options>
  </pubsub>
</iq>
```

## 4. Node and configuration

- Node `https://ns.another.im/chatpins/0` on the account's own PEP service, one item,
  id `current` (`tacky/xmpp/modules/pte_seal.tcl:tacky_pte_list`, `ITEM`).
- Publish-options (`tacky/xmpp/modules/pte_seal.tcl:privateOptions` with 1):
  `pubsub#persist_items` true, `pubsub#max_items` 1,
  `pubsub#send_last_published_item` never, `pubsub#access_model`
  whitelist.
- Published only through `tacky/xmpp/modules/pubsub.tcl:publishPrivate`:
  never to a server without PEP or without publish-options; a
  precondition-not-met is answered by configuring the node to those options
  and publishing again, never by a bare publish.
- Changes reach other devices as PEP notifications (`+notify` in caps);
  events are taken only from the account's own bare JID (`pubsub handler
  -own-only`).

## 5. Processing

Declared by `tacky/xmpp/modules/chatlist.tcl` (constructor) as
`pte_seal sync chatpins` with: `-signer verified`, `-stamp
pinsTs`, `-snapshot PinsItem`, `-apply ApplyPinsItem`, `-ahead PinsAhead`,
no `-merge`.

Writer:

- The order and its stamp live in the account's settings `chatlist_pinned`
  (a list of chat JIDs) and `chatlist_pinned_ts` (microseconds).
- `pin`/`unpin`/`move` stamp the list past both the clock and the stamp it
  had (`chatlist.tcl:FreshPinsTs`), so a change here is newer than a list
  from a device whose clock runs ahead, then publish
  (`chatlist.tcl:PinsChangedHere`). A pin, unpin or move that changes
  nothing publishes nothing.
- A list with stamp 0 is never published (`pte_seal.tcl:tacky_pte_list
  publish`).
- After the read on `<Ready>`, the list here goes up when its stamp is newer
  than the newest stamp the node showed (`chatlist.tcl:PinsAhead`). Pins
  made before the sync existed have stamp 0: they are stamped and published
  only when the node showed no list at all and there is something pinned;
  a list already there wins and replaces them.

Reader (`pte_seal.tcl:tacky_pte_list Apply`, then
`chatlist.tcl:ApplyPinsItem`):

1. The item must be a PTE element under `https://ns.another.im/sealed/1`, `by` this
   account, carrying a stamp; it must verify and open as
   [sealed-1.md](sealed-1.md) says, signed by this device or another of ours the user verified (`-signer verified`;
   one blind trust alone takes is ignored, `UNVERIFIED`, and read again once
   verified).
   Otherwise it is refused, logged with a fixed reason, never its content.
2. A stamp no newer than `chatlist_pinned_ts` is ignored.
3. The plaintext must be `<chats xmlns='https://ns.another.im/chatpins/0'/>`, else the
   item is not read. A `<chat/>` whose `jid` is no chat JID
   (`chatsync.tcl:IsChatJid`) is left out; a repeated one is kept once, at
   its first place.
4. The list replaces the pins here whole, with the item's stamp
   (`chatlist.tcl:applyRemotePins`); nothing is published back. Every chat
   in the old or the new order is re-emitted as a chat-list row.

## 6. Business rules

- A pinned chat's place is its 1-based index in the list. A chat the list
  names that has no row on this device yet keeps its place, and the places
  count it, so a row's `pinned` may skip a number until that chat appears.
- Pinning needs a row for the chat (`chatlist.tcl:pin`); unpinning does not.
- `move` (since 1.2.3) takes a pinned chat with a row to a 1-based place in
  the list, the others shifting; a place before the first is the first, any
  place after the foot the foot (`chatlist.tcl:move`). A secret chat's pin
  moves among the others here and still stays out of the published list.
- A change here whose published list is the one already there (only a
  secret chat's pin moved, pinned or unpinned) is kept on this device with
  the stamp it had and is not published.
- A newer list from another device keeps this device's secret pins, each
  right after the pin before it here that the list still holds, at the head
  when there is none (`chatlist.tcl:applyRemotePins`).
- Closed chats are this device's alone (`chatlist_closed`); closing a chat
  does not touch the pin list.

## 7. Security considerations

- The server sees the node, its item id, the stamp (whole seconds and
  microseconds in clear on `<sealed/>`), the size and the recipient device
  ids; not which chats are pinned.
- It cannot plant or alter a list: the signature binds the content, node,
  item id and stamp to a device of ours, and that device must be this one
  or one the user verified (since 1.1.0-beta1; 1.0.x took any own device
  OMEMO would encrypt to), so a device the server adds to our OMEMO device
  list under blind trust signs nothing that is read.
- It can withhold the item, or hand back an older one sealed by one of our
  devices: an older stamp than the one kept here is never applied, but a
  device that kept nothing (a fresh install) takes the newest it is shown.
- It can delete or purge the node; the list here stays and goes back up at
  the next change.

## 8. Interoperability

No other client reads this node. The node is whitelist, so contacts never
see it. A device of the account without an OMEMO identity neither reads nor
writes the list; its pins stay local.
