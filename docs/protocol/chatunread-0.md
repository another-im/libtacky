# Chats marked unread (`https://ns.another.im/chatunread/0`)

> **Superseded in 1.4.0** by the sync store's open tier, an entry
> `unread/<chat>` `{"ts":MICROSECONDS}` per mark (the moment it was made,
> as `<chat ts/>` below), a tombstone for a mark taken away
> ([sync-0.md](sync-0.md) section 7.4), so marks changed on two devices at
> once both hold. The store's open tier takes an item signed by any own
> device OMEMO encrypts to: the signer rule loosens from verified to usable
> by the owner's ruling. Each device of 1.4.0 reads this node once, under
> the rules below, to move its list into the store (section 7.5, each mark
> at its own moment), and never reads, writes or advertises it again; the
> device deletes the node once moved (an owner `<delete/>`, once per
> device; section 7.5). A device of 1.3.10 puts it back at its next
> session as it last wrote it and goes on reading and writing it, alone or with other 1.3.10
> devices; it gets no mark from an updated device nor they from it, until
> it updates and its list is merged in (nothing of it is lost; a mark taken
> away elsewhere meanwhile may come back). The rest of this file describes
> the node as 1.3.10 used it.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/chatunread/0` (node and payload) |
| **Status** | Superseded in v1.4.0 by `unread/<chat>` in [sync-0.md](sync-0.md) (read once to move it, never written) |
| **Since** | libtacky v1.2.4 |
| **Code** | `tacky/xmpp/modules/chatlist.tcl` (`mark_unread`; `ApplyMarksItem`, the one read since v1.4.0), `tacky/xmpp/modules/pte_seal.tcl` (`tacky_pte_list`) |
| **Disco feature** | `https://ns.another.im/chatunread/0+notify` (XEP-0163 notification filter) until v1.3.10; none since v1.4.0. No plain feature. |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0477, [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

The chats the user marked unread ("mark as unread", as Telegram and other
messengers offer it), shared by every device of one account. No XEP carries
such a mark: XEP-0490 and XEP-0333 move a read point forward only, and a
read point moved back would be read by other clients as messages arriving
unread again. The mark is a flag beside the real unread count, never a
change of it.

- One list per account; a newer list replaces the older one whole.
- The server must not read the list nor plant entries.
- A device without an OMEMO identity keeps its marks to itself.
- Other clients are unaffected: nothing changes in what they read.

## 2. Version history

- `https://ns.another.im/chatunread/0`: the only version. Always sealed under
  `https://ns.another.im/sealed/1`.
- Since 1.4.0 an own device counts as one the user verified when it is
  trusted here, here as for every `-signer verified` list
  ([sealed-1.md §5.2](sealed-1.md#52-reading)), and only a comparison
  trusts one (the verify window, a scanned code, a device link, or such a
  verification synced); one trusted before 1.4.0 without a comparison
  still counts, and one the blind-trust setting alone covers (undecided)
  does not. The wire is unchanged.

## 3. Wire format

The plaintext (the payload sealed into the item), built by
`tacky/xmpp/modules/chatlist.tcl:MarksItem`:

```xml
<chats xmlns='https://ns.another.im/chatunread/0'>
  <chat jid='alice@example.org' ts='1793001243512331'/>
  <chat jid='team@conference.example.org?join' ts='1793001250000000'/>
</chats>
```

- One `<chat/>` per marked chat, in the order they were marked. `jid` is a
  chat JID as the chat list keys it (a bare JID, `room@service?join`, or
  `room@service/nick`), `ts` the moment the chat was marked, microseconds
  since the epoch on the marking device's clock.
- No other attributes or children are written.

On the node it is a XEP-0477 item under `https://ns.another.im/sealed/1`, item id
`current`, stamped with the list's own stamp, with the publish-options of
[chatpins-0.md](chatpins-0.md) section 3 (whitelist, persistent, one item,
`send_last_published_item` never).

## 4. Node and configuration

As [chatpins-0.md](chatpins-0.md) section 4, under the node
`https://ns.another.im/chatunread/0`.

## 5. Processing

Declared by `tacky/xmpp/modules/chatlist.tcl` (constructor) as
`pte_seal sync chatunread` with `-signer verified`, `-stamp marksTs`,
`-snapshot MarksItem`, `-apply ApplyMarksItem`, the default `-ahead` (the
list here goes up after the read when its stamp is newer than the node's),
no `-merge`.

Writer:

- The marks and the list's stamp live in the account's settings
  `chatlist_unread` (a dict of chat JID to the mark's moment) and
  `chatlist_unread_ts` (microseconds).
- `mark_unread` (on or off) and a mark taken away by a read (section 6)
  stamp the list past both the clock and the stamp it had, then publish
  (`chatlist.tcl:MarksChangedHere`). A change that changes nothing
  publishes nothing; a list with stamp 0 is never published.

Reader (`pte_seal.tcl:tacky_pte_list Apply`, then
`chatlist.tcl:ApplyMarksItem`):

1. The item must be a PTE element under `https://ns.another.im/sealed/1`, `by` this
   account, sealed to this device and signed by this device or another of
   ours the user verified ([sealed-1.md](sealed-1.md)); otherwise it is
   refused and logged with a fixed reason.
2. A stamp no newer than `chatlist_unread_ts` is ignored.
3. The plaintext must be `<chats xmlns='https://ns.another.im/chatunread/0'/>`, else
   the item is not read. A `<chat/>` whose `jid` is no chat JID
   (`chatsync.tcl:IsChatJid`) is left out, a repeated one kept once; a
   `ts` that is no non-negative integer is read as 0.
4. The list replaces the marks here whole, with the item's stamp
   (`chatlist.tcl:applyRemoteMarks`), this device's secret chats keeping
   theirs; nothing is published back. Every chat whose mark came or went
   is re-emitted as a chat-list row.

## 6. Business rules

- Marking needs a row for the chat; unmarking does not. A chat already
  marked keeps the moment of its first mark.
- The row's `marked_unread` is 1 while the chat is marked; `unread` stays
  the count of messages past the read point.
- The mark goes when the user reads the chat on this device: a host's
  `message mark_own_read`, or `chats view` of a chat on screen, whether the
  read point moved or not (`message:<ReadHere>`).
- It goes when our read point moves past its moment
  (`chatlist.tcl:OnOwnRead`): a message of ours, a XEP-0490 read point or a
  displayed marker from another device of ours that names a message newer
  than the mark. A read point at an older message (a device catching up on
  what was read before the mark) leaves it.
- A new message from someone else leaves it.
- A secret chat's mark (OTR, MTProto rows) stays on this device: it is
  kept out of the published list and through another device's, and goes
  with `otr forget`.

## 7. Security considerations

As [chatpins-0.md](chatpins-0.md) section 7: the server sees the node, the
stamp, the size and the recipient devices, not which chats are marked; it
can withhold or replay an older item (never applied over a newer stamp
here) and delete the node (the list here goes up at the next change).

## 8. Interoperability

No other client reads this node, and no standard one exists. A read in
another client reaches libtacky as a XEP-0490 read point, which takes a
mark away when it names a message newer than the mark; a client that
neither publishes XEP-0490 nor sends displayed markers to our own devices
leaves the mark until it is read here. Concurrent changes on two devices
are last-writer-wins on the whole list.
