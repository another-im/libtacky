# Trusted senders (`https://ns.another.im/autofetch-senders/0`)

> **Superseded in 1.4.0.** The senders are synced as one entry each in
> the sync store's verified tier (`sender/<jid>`,
> `sender/<room>/<occupant-id>`, [sync-0.md](sync-0.md) §7.4), merged per
> sender. Each device reads this node once, under the rules below, to move
> its list into the store (sync-0.md §7.5), and then neither reads nor
> writes it; it carries no `+notify` any more. Once moved the device
> deletes it (an owner `<delete/>`, once per device; sync-0.md §7.5); a
> device of 1.3.10 puts it back at its next session, still reads and writes it, alone or with other
> 1.3.10 devices, and gets no change from updated devices nor they from it
> until it updates, when its list is merged into the store at its stamp.
> The rest of this file describes the node as 1.3.10 used it.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/autofetch-senders/0` (node and payload) |
| **Status** | Superseded since 1.4.0 by the sync store's verified tier ([sync-0.md](sync-0.md) §7.4); read once per device for the move, never written |
| **Since** | libtacky v1.3.0-beta6 |
| **Code** | `tacky/xmpp/modules/file.tcl` (`trust_sender`, `untrust_sender`, `trusted_senders`, `SenderTrusted`), `tacky/xmpp/modules/pte_seal.tcl` (`tacky_pte_list`) |
| **Disco feature** | `https://ns.another.im/autofetch-senders/0+notify` (XEP-0163 notification filter) until 1.3.10; none since 1.4.0. No plain feature. |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0421, XEP-0477, [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

The people whose files the user wants to come by themselves as a contact's
do, without adding them to the roster ("treat as a contact for
auto-download"), shared by every device of one account. The list names
senders, never servers: the auto-download hosts list
(`urn:tacky:autofetch:0`, gone since 1.1.5) does not come back.

- One list per account; a newer list replaces the older one whole.
- The server must not read the list nor plant entries.
- A device without an OMEMO identity keeps its list to itself.

## 2. Version history

- `https://ns.another.im/autofetch-senders/0`: the only version. Always
  sealed under `https://ns.another.im/sealed/1`, read only when signed by
  this device or one the user verified.
- Since 1.4.0 an own device counts as one the user verified when it is
  trusted here, here as for every `-signer verified` list
  ([sealed-1.md §5.2](sealed-1.md#52-reading)), and only a comparison
  trusts one (the verify window, a scanned code, a device link, or such a
  verification synced); one trusted before 1.4.0 without a comparison
  still counts, and one the blind-trust setting alone covers (undecided)
  does not. The wire is unchanged.

## 3. Wire format

The plaintext (the payload sealed into the item), built by
`tacky/xmpp/modules/file.tcl:SendersItem`:

```xml
<senders xmlns='https://ns.another.im/autofetch-senders/0'>
  <sender jid='alice@example.org'/>
  <sender room='team@conference.example.org' occupant-id='dGhpcyBpcyBhbiBpZA==' nick='bob'/>
</senders>
```

- One `<sender/>` per entry, first trusted first.
- `jid`: a person's bare JID. Written wherever the JID is known: a
  one-to-one stranger, or a room's occupant whose real JID the room showed.
- `room` and `occupant-id`: a room's occupant whose real JID the room hides,
  by the XEP-0421 occupant id that room vouches for. `nick` is the nick
  they had when trusted, for a list's reader to show; it decides nothing.
- No other attributes or children are written.

On the node the item is a XEP-0477 item under `https://ns.another.im/sealed/1`,
item id `current`, stamped with the list's own stamp, published with the
same publish-options as every synced list ([chatpins-0.md](chatpins-0.md)
section 3: persist_items true, max_items 1, send_last_published_item
never, access_model whitelist).

## 4. Node and configuration

As [chatpins-0.md](chatpins-0.md) section 4, on node
`https://ns.another.im/autofetch-senders/0`.

## 5. Processing

Until 1.3.10 declared by `tacky/xmpp/modules/file.tcl` as `pte_seal sync
autofetch-senders` with `-signer verified`, `-stamp sendersTs`, `-snapshot
SendersItem`, `-apply ApplySendersItem`, `-lazy UsesSenders` (the node was
read at `<Ready>` only once the account had a list; another device's list
came as the node's PEP notification), no `-merge`. Since 1.4.0 it is a
`-legacy 1` list (`file.tcl:SendersLegacy`), read only at the move's
`want` with the same `-signer`, `-stamp` and `-apply`; the writer below is
1.3.10's.

Writer:

- The entries and their stamp live in the account's settings
  `autofetch_senders` and `autofetch_senders_ts` (microseconds).
- `trust_sender`/`untrust_sender` stamp the list past both the clock and the
  stamp it had, then publish. One that changes nothing publishes nothing.

Reader (`tacky_pte_list Apply`, then `file.tcl:ApplySendersItem`):

1. The item is opened as [sealed-1.md](sealed-1.md) says, signed by this
   device or another of ours the user verified; otherwise it is refused,
   logged with a fixed reason, never its content.
2. A stamp no newer than `autofetch_senders_ts` is ignored.
3. The plaintext must be `<senders xmlns='https://ns.another.im/autofetch-senders/0'/>`.
   A `<sender/>` with neither a valid bare `jid` nor a valid `room` and an
   `occupant-id` of at most 128 characters is left out; a repeated one is
   kept once; past 500 entries none.
4. The list replaces the one here whole, with the item's stamp; nothing is
   published back; `file <TrustedSenders>` tells the host.

## 6. Business rules

- A trusted sender counts as a contact for `attachment_autofetch` and
  `attachment_autofetch_stickers` (`file.tcl:AdmitsSender`): it follows the
  same policy (`never` refuses them too) and the same host and size rules.
- A `jid` entry counts wherever that person is the sender: a one-to-one
  chat, or a room whose message the room shows to be theirs (by the
  message's occupant id, the JID learnt with it or the occupant now under
  it; else the occupant now under the nick).
- A `room`/`occupant-id` entry counts in that room alone, for a message that
  carries that occupant id, under any nick. Trusting an occupant of a room
  that vouches for no occupant ids, and whose JID it hides, is refused:
  nothing there tells one person from the next holder of a nick.
- Trusting an occupant whose real JID the room shows writes the JID entry;
  untrusting them removes both forms.

## 7. Security considerations

- The server sees the node, the stamp, the size and the recipient device
  ids; not who is trusted.
- It cannot plant an entry (and so have a sender's files fetched without a
  tap): the signature binds the content, node, item id and stamp to this
  device or one the user verified.
- It can withhold the item or hand back an older one of ours; an older
  stamp than the one kept here is never applied.
- A room's word decides who an occupant is: a room (its service) that lies
  about an occupant's real JID can have a stranger's files fetched as a
  trusted sender's or a contact's, which is the trust a room was given
  before 1.2.2 as well.

## 8. Interoperability

No other client reads this node. The node is whitelist, so contacts never
see it. A device of the account without an OMEMO identity neither reads nor
writes the list; its entries stay local.
