# Stories viewed (`https://ns.another.im/stories-viewed/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/stories-viewed/0` (node and payload) |
| **Status** | Implemented (docs/features.md: 🔵 MOSTLY, the XEP-0501 row) |
| **Since** | libtacky v1.3.0 |
| **Code** | `tacky/xmpp/modules/stories.tcl` (`mark_viewed`, `ViewedItem`, `ApplyViewedItem`), `tacky/xmpp/modules/pte_seal.tcl` (`tacky_pte_list`) |
| **Disco feature** | `https://ns.another.im/stories-viewed/0+notify` (XEP-0163 notification filter; `tacky/xmpp/modules/pte_seal.tcl:tacky_pte_list` constructor). No plain feature. |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0477, XEP-0501, [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

The XEP-0501 stories the user has viewed, shared by every device of one
account, so a story seen on the phone is not offered as new on the
desktop. XEP-0501 has no viewed state: a XEP-0470 `<noticed/>` would tell
the story's publisher and everyone reading its attachments, which a
viewed mark must not.

- One list per account; views are joined, never taken back.
- An entry lasts as long as its story; the list carries nothing older.
- The server must not read the list nor plant entries.
- A device without an OMEMO identity keeps its views to itself.

## 2. Version history

- `https://ns.another.im/stories-viewed/0`: the only version. Always sealed under
  `https://ns.another.im/sealed/1`.

## 3. Wire format

The plaintext (the payload sealed into the item), built by
`tacky/xmpp/modules/stories.tcl:ViewedItem`:

```xml
<stories xmlns='https://ns.another.im/stories-viewed/0'>
  <story jid='alice@example.org' id='5a7c0e1f9b2d4c6e8f10a2b3' expires='1794979908'/>
</stories>
```

- One `<story/>` per viewed story not yet expired, at most 512 (the
  latest to expire, ties by `{jid id}`; since 1.3.0 before it shipped, the
  writer was unbounded): `jid` the bare JID of
  the stories node's owner, `id` the story's item id on that node,
  `expires` when the story expires, seconds since the epoch (the
  publisher's node's `pubsub#item_expire` from its publication, or a day;
  a story not seen here yet a week from the view).
- No other attributes or children are written.

On the node it is a XEP-0477 item under `https://ns.another.im/sealed/1`, item id
`current`, stamped with the list's own stamp, with the publish-options of
[chatpins-0.md](chatpins-0.md) section 3 (whitelist, persistent, one item,
`send_last_published_item` never).

## 4. Node and configuration

As [chatpins-0.md](chatpins-0.md) section 4, under the node
`https://ns.another.im/stories-viewed/0`.

## 5. Processing

Declared by `tacky/xmpp/modules/stories.tcl` (constructor) as
`pte_seal sync stories-viewed` with `-signer verified`, `-stamp viewedTs`,
`-snapshot ViewedItem`, `-apply ApplyViewedItem`, `-merge 1` and
`-lazy UsesStories`: the node is read at a connect only once the account
has stories about (a view, a story kept, one of its own), else at the first
story told or listed in the session.

Writer:

- The views live in the account's module store (`stories` `viewed`: the
  key {jid id} to the expiry) with the list's stamp (`stories`
  `viewed_ts`, microseconds).
- `mark_viewed` of a story not viewed yet stamps the list past both the
  clock and the stamp it had, then publishes
  (`stories.tcl:ViewedChanged`). Marking a viewed one again publishes
  nothing; a list with stamp 0 is never published.

Reader (`pte_seal.tcl:tacky_pte_list Apply`, then
`stories.tcl:ApplyViewedItem`):

1. The item must be a PTE element under `https://ns.another.im/sealed/1`, `by` this
   account, sealed to this device and signed by this device or another of
   ours the user verified ([sealed-1.md](sealed-1.md)); otherwise it is
   refused and logged with a fixed reason.
2. A stamp no newer than `viewed_ts` is ignored.
3. The plaintext must be `<stories xmlns='https://ns.another.im/stories-viewed/0'/>`,
   else the item is not read. A `<story/>` whose `jid` is no bare JID,
   whose `id` is empty or over 256 characters, or whose `expires` is no
   integer or has passed is left out; an expiry more than a week ahead is
   read as a week; of the rest the 512 latest to expire are read (ties by
   `{jid id}`, the writer's rule), not the first 512 in document order.
4. Its entries are added to the views here (a story kept here then reads
   `viewed`; one held on both sides keeps the later expiry); none here is
   taken away but by the bound, which then keeps the 512 latest to expire
   of the union. When what is kept here holds a view the list lacks, or a
   later expiry for one, the stamp here becomes the list's plus one and
   the list goes up again; else it takes the list's stamp. A view the
   bound dropped never sends the list up, so two devices agree after one
   round instead of publishing to each other for good.

## 6. Business rules

- A view is never taken back: there is no "unview".
- A view goes when its story expires, at most 512 are kept and written
  (the soonest to expire dropped first, the same rule on every device), and a story's retraction by its publisher
  drops this device's entry (another device's list may bring it back
  until it expires; it names a story no longer there).
- No event tells a view that came from another device; `stories list`
  answers it in `Story.viewed`.

## 7. Security considerations

As [chatpins-0.md](chatpins-0.md) section 7: the server sees the node, the
stamp, the size and the recipient devices, not which stories were viewed;
it can withhold or replay an older item (never applied over a newer stamp
here) and delete the node (the list goes up at the next view).

## 8. Interoperability

No other client reads this node, and no standard one exists. Concurrent
views on two devices are joined: the union is what both end up with.
