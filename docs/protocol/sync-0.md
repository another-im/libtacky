# Account sync store and shared items (`https://ns.another.im/sync/0`, `https://ns.another.im/shared/0`)

| | |
|---|---|
| **Namespaces** | `https://ns.another.im/sync/0` (the private store: node and payloads), `https://ns.another.im/shared/0` (items shared with contacts: nodes and payloads; the bytes in `…#data`) |
| **Status** | Implemented (docs/features.md: 🔵 MOSTLY) |
| **Since** | v1.3.0 |
| **Code** | `tacky/xmpp/modules/sync.tcl` (the store), `tacky/xmpp/modules/syncmerge.tcl` (§4.1's merge), `tacky/xmpp/modules/shared.tcl` (shared items), `tacky/xmpp/modules/syncmigrate.tcl` (the one-time move), `tacky/xmpp/modules/pte_seal.tcl` (the seal) |
| **Disco feature** | `https://ns.another.im/sync/0+notify`; `https://ns.another.im/shared/0/open+notify`, `…/presence+notify`, `…/roster+notify`, `…/whitelist+notify` |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0477, [sealed-1.md](sealed-1.md), [drafts-keys-0.md](drafts-keys-0.md) |

## 1. Purpose

libtacky keeps two generic places for what a host wants to carry beyond
one device, and nothing feature-specific:

- **The store** (`sync/0`): key/value entries for the account's own
  devices only (drafts, pinned messages, chat-list organisation such as
  workspaces, a host's preferences). Sealed and signed as every private
  node of ours ([sealed-1.md](sealed-1.md)); the server reads nothing.
- **Shared items** (`shared/0`): values the user shows to others (a
  profile style, a cover picture), published in PEP under an access model
  the user picks: everyone, contacts with a presence subscription, chosen
  roster groups, or a list of JIDs.

libtacky never reads a value. The host defines its JSON (or any text);
libtacky stores, seals, merges, pages and publishes it. Before 1.3.0 each
of these features had its own node and its own code in libtacky; §7 moves
them over once.

Standard XMPP where it exists: the store is a XEP-0223 private PEP node
with XEP-0477 items; shared items are plain XEP-0060 PEP items under
XEP-0060 access models. Only the payloads are ours.

## 2. Entries, namespaces and keys

An entry is `(ns, key) → value`, with a stamp and its writer:

- `ns`: `shared` for keys every host of the user understands (the
  well-known keys in §7.2), or a host's own name, `[a-z0-9][a-z0-9.-]{0,63}`
  (a reverse-DNS name is a good choice). `tacky` is libtacky's own and
  refused to hosts.
- `key`: UTF-8, 1 to 1024 bytes, no control characters.
- `value`: UTF-8 text, 0 to 16384 bytes, only characters XML 1.0 allows.
- `ts`: a hybrid logical clock in microseconds: a write takes
  `max(now, newest ts seen + 1)`, so a device whose clock lags still
  writes after what it has seen.
- `dev`: the writing device's OMEMO device id. It breaks a tie of `ts`.
- `del`: a tombstone (a deleted key), kept 90 days.
- `pre`: written before its device saw the account's move done (§7.3: its
  own copies moved and `tacky`/`migrated` in its store), on a key §4.1
  merges. Such an entry may lack what the move brings; §4.1 merges it with
  that instead of letting either win.

Limits per account: 1 MiB of keys and values together, 4096 entries
(tombstones count), 48 KiB per bucket (§3). A write past one is refused
(`TACKY SYNC FULL`) and changes nothing.

## 3. The store on the wire

One PEP node, `https://ns.another.im/sync/0`, XEP-0223 options of
[sealed-1.md §4](sealed-1.md#4-node-and-configuration) with
`pubsub#max_items` `max`. Entries are spread over 64 buckets by the first
byte of `SHA-256(ns 0x00 key)` modulo 64; a bucket is one item, id `b00`
to `b3f`, created when its first entry is. Item `head` lists the buckets.
Every item is a sealed XEP-0477 item under `https://ns.another.im/sealed/1`
(recipients and signer rule `usable`, §6), whose plaintext is:

```xml
<bucket xmlns='https://ns.another.im/sync/0' id='b1c' gc='1756600000000000'>
  <e space='shared' k='draft/romeo@example.net' ts='1764417787512077' dev='1288811541'>{"text":"See you at eight"}</e>
  <e space='org.example.app' k='theme' ts='1764417790000000' dev='402317001' del='1'/>
  <e space='shared' k='pins/romeo@example.net' ts='1764417791000000' dev='402317001' pre='1'>[{"id":"5c1e","at":1764417791,"also":[]}]</e>
</bucket>
```

```xml
<head xmlns='https://ns.another.im/sync/0' buckets='64'>
  <b id='b1c' ts='1764417790000001' dev='402317001' sha='47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=' size='3812'/>
</head>
```

- `<e/>`: `space` the entry's `ns`, `k` its key; sorted by `space`, then `k` (byte order); the text is the value; `pre='1'` for a `pre` entry (§2; since 1.3.0-rc9, absent otherwise; a reader that does not know it reads the entry as any other, and one of 1.3.0-rc8 publishing the bucket again drops it).
- `gc`: entries (tombstones included) older than this stamp were dropped
  from the bucket (§4); absent: none.
- `<b/>`: one per bucket item. `ts`/`dev`: the bucket's last write, `sha`:
  base64 SHA-256 of the bucket's plaintext as published, `size` its bytes.
- `buckets`: the bucket count. A reader that meets another count does not
  write (a later version's layout).
- The sealed stamp of an item is its `ts`.

### 3.1 Reading (paging)

On `<Ready>` a device fetches `head` alone, then only the buckets whose
`sha` differs from the copy it holds, by item id, at most 8 per request
(XEP-0060 §6.5.8). With nothing changed a connect costs one small item.
A node with no `head` (its writer stopped between a bucket and the head),
or a head this device cannot open, has every item read at once. A resumed
stream (XEP-0198) reads nothing. PEP events (`+notify`) bring a
bucket or the head as it changes; a bucket event is merged at once.

### 3.2 Writing

A write changes the local copy and is published after 500 ms, so a burst
of writes to one bucket is one publish. The bucket goes first; once the
server answers, the head with that bucket's new line. A head publish lost
to a crash is repeated at the next `<Ready>` (kept as pending in the
store).

## 4. Merge

Per entry, last writer wins: the higher `(ts, dev)`. A tombstone is an
entry like any other, so a delete beats an older write and loses to a
newer one.

- A bucket from the node is merged entry by entry into the local copy.
  When the local copy then holds an entry the node's bucket lacks or holds
  older, the device publishes the merged bucket after a random 0.2 to 2 s,
  cancelled when an event brings a bucket that already holds it. Two
  devices writing one bucket at once each see the other's publish, merge,
  and converge on the union in one more round.
- The head merges per bucket line the same way (higher `(ts, dev)`). A
  device whose knowledge of a bucket is newer than the node's head line
  publishes the head again after the same jitter.
- Tombstones are dropped from a bucket when older than 90 days before the
  bucket's newest entry; the bucket's `gc` says up to where. A local entry
  older than a bucket's `gc` and absent from it is dropped here, never
  published back (a device away longer than 90 days does not bring a
  deleted key back), unless it was written here and has not gone up yet.
- A bucket or the head this device cannot open yet (sealed before it
  joined, or signed by an own device whose identity is not in yet) is not
  published over at first: the changes wait here until it opens (re-read
  when our own devices change, or the copy another device seals again for
  us arrives), for two minutes at most, and not at all once its signer is
  no device of ours any more. Then this device's entries go up over it:
  every device keeps its own entries, and the one that sealed it merges
  what the copy lacks when it is back.
- A replay of an older item changes nothing: each entry in it is older
  than or equal to what the device holds, or below `gc`.

### 4.1 Merging the well-known keys (since 1.3.0-rc9)

The one-time move (§7) writes old values under their old stamps, some
while after a device first opens the store. A write made before then,
by a host that did not hold it, is newer and would win; the move's
value would be lost once the old nodes are deleted. So, for these keys
of `shared`, two versions that meet are merged instead where the newer
was written without the older in view:

| Key | Merge |
|---|---|
| `workspaces` | Per workspace: each at the version with the newer `ts`; one with a `removed` stamp no older than it is dropped; `removed` and `gone` united, the newest stamp per id or key; `enabled` as the newer `enabled_ts` set it; the order of the value with the newer stamps, a workspace only the other has after the one it follows there (first if it follows none); members nobody reads kept, the leading value's over the other's. A host's own rules on top (an automatic workspace of a `gone` key) are the host's when it reads. |
| `pins/<chat>` | United by message `id`: the newer list in its order, a pin only the older has after the pin it follows there (first if it follows none). |
| `chatstyle`, `chatstyle/<chat>` | Per field: the newer value's fields, and those only the older sets; `image` is one field. |

Every other key (`draft/<chat>`, `style-publish`, a host's own) stays last
writer wins: a draft typed before the move is newer by the user's own
doing, and the rest is one value.

When they merge:

- The newer is `pre` and the older a live entry that is not (the move's,
  or one written by a device that had seen the move): a value is merged;
  a `pre` tombstone gives the older value back, since its writer deleted
  only what it wrote itself. Wherever the two meet: a host's write, the
  move's put, another device's bucket (§4), the move reading back (§7.3).
- The move's own value meets a live entry: merged when the move's is
  the newer (the old node was written after the store entry), when the
  entry is `pre`, and for `workspaces` always (every part of it is
  stamped, so its merge is exact whoever saw what). Otherwise the newer
  entry wins: it was written with the moved value in view.

A device writes `pre` only on these keys, and only until it has moved its
own copies and holds `tacky`/`migrated`. A write in that time over a live
value that is not `pre` is merged at once (the host learns the merged
value); a delete then of a value that is not `pre` is a plain delete (its
writer saw what it deleted). Within that window a pin taken away or a
style field cleared from a value the move brought may come back: losing
nothing is preferred to keeping such a removal, and a host that holds its
writes until `sync status` says `migrated` never meets it.

The merge is written by the device that made it under a fresh stamp from
its own clock (`dev` its own, never `pre`), and published as any write:
every device takes it as newer, and two devices merging the same two
versions at once write the same value, the newer stamp winning. A merge
that cannot be made (a value that is not the JSON its key holds, or a
result over 16384 bytes) leaves the newer as it is; when the move's value
was the one to merge, the move does not take it (§7.3, its old node stays).

## 5. Shared items on the wire

Four PEP nodes, one per audience (XEP-0060 sets the access model per
node, not per item):

| Node | `pubsub#access_model` | Who reads |
|---|---|---|
| `https://ns.another.im/shared/0/open` | `open` | anyone |
| `https://ns.another.im/shared/0/presence` | `presence` | contacts subscribed to our presence (the default) |
| `https://ns.another.im/shared/0/roster` | `roster`, `pubsub#roster_groups_allowed` | contacts in the chosen roster groups |
| `https://ns.another.im/shared/0/whitelist` | `whitelist`, members by XEP-0060 §8.9 affiliations | the listed JIDs |

Each node's items: id the host's key (`[a-z0-9][a-z0-9._-]{0,63}`), one key
in one audience at a time (moving a key publishes it in the new node, then
retracts it from the old one):

```xml
<item id='profile-style'>
  <shared xmlns='https://ns.another.im/shared/0' ts='1764417787512077' type='application/json'>
    <value>{"accent":"#c9a0dc","background":"image","wallpaper":"8ad1…"}</value>
    <blob hash='8ad1f3e0…' bytes='98114' type='image/jpeg'/>
  </shared>
</item>
```

- `ts`: microseconds; `type`: the value's media type (default
  `application/json`); `<value/>`: at most 16384 bytes.
- `<blob/>`, at most 4: bytes the value names, `hash` the lower-case hex
  SHA-256 of the bytes, `bytes` their size (at most 73728), `type` one of
  `image/png`, `image/jpeg`, `image/webp`, `image/gif`,
  `application/octet-stream`.

The bytes live in the audience's data node, `<node>#data`, under the same
access model, item id the hash, as XEP-0084 keeps an avatar's:

```xml
<item id='8ad1f3e0…'>
  <data xmlns='https://ns.another.im/shared/0#data'>/9j/4AAQ…</data>
</item>
```

Rules:

- Publishing: the data items first, the item only after the server's
  result. Data items no item of that audience names any more are retracted
  after the item's publish.
- Every publish carries the node's access model in publish-options; on
  `precondition-not-met` the node is configured and the publish sent again,
  never bare. A server that refuses an audience (`roster` or `whitelist`
  where its PEP lacks them) answers `TACKY SHARED UNSUPPORTED`.
- The readers of `roster` (its groups) and `whitelist` (its members) are
  set on the node when the host chooses them (`shared set_audience`), and
  after the publish that makes the node (a disco#info on it answered
  `item-not-found` before), never by a later publish: they are kept per
  device, so a device with an older choice would otherwise undo another
  device's (a member removed there added back).
- Reading: events are taken from a roster contact's or our own bare JID
  only. A contact's bytes are fetched only while the host shows the
  contact (`shared visible`), ours always; bytes whose SHA-256 is not the
  hash, or over 1 MiB, are dropped. Bytes are kept once per hash.
- A key found in two audiences of one JID: the higher `ts` wins.
- A retraction, purge or delete removes the key.

## 6. Security

- The store is sealed: the server sees the node, the bucket ids, sizes,
  stamps and the recipient device ids, not the keys or values. It cannot
  plant or alter an item (signed, [sealed-1.md §7](sealed-1.md#7-security-considerations)).
  It can withhold or delete items; a replay is harmless (§4).
- Signer and recipients `usable`: an own device OMEMO would encrypt to.
  Such a device already reads and sends our messages, so trusting its
  drafts or workspaces adds nothing. A host must not put security
  decisions (trust, encryption choices) in the store; libtacky keeps its
  own (omemo-chats, omemo-trust, autofetch-senders) on their nodes under a
  verified signer.
- A device without an OMEMO identity keeps the store to itself (`sync
  status` says `local`).
- Shared items are not encrypted: whoever the access model admits reads
  them, as an avatar.

## 7. Moving the 1.2 and 1.3-beta nodes (one time)

### 7.1 What moves

| From | To |
|---|---|
| `drafts/0` (per chat) | store `shared` `draft/<chat>` |
| `pins/0` | store `shared` `pins/<chat>` |
| `tags/0` (tags and workspaces) | store `shared` `workspaces` |
| `chatstyle/0`, `style-publish/0` | store `shared` `chatstyle/<chat>`, `chatstyle`, `style-publish` |
| `profile-style/0` (+ `#wallpaper`) | shared item `profile-style` (+ its blob), same audience |
| `cover/0#metadata` (+ `#data`) | shared item `cover` (+ its blob), audience by the cover's access model |
| the 1.2 names `urn:tacky:drafts:0`, `…:pins:0`, `…:tags:0` | as their 1.3 names above |
| the 1.2 names `urn:tacky:mute:0`, `…:chatpins:0`, `…:chatunread:0`, `…:omemo-chats:0`, `…:omemo-trust:0`, `…:autofetch-senders:0`, `…:drafts-keys:0` | nothing new: their 1.3 nodes hold the same lists (an upgraded device kept them locally and publishes them); the old nodes are only deleted |

`chatpins/0`, `chatunread/0`, `mute/0`, the OMEMO lists and
`autofetch-senders/0` are libtacky's own state and stay on their nodes.

### 7.2 Well-known `shared` keys (written by the move)

The move writes these values; afterwards they are the hosts' to keep.

- `draft/<chat>`: `{"text": "…"}`. `<chat>` is the chat list's key (bare
  JID, `room@service?join`, `room@service/nick`).
- `pins/<chat>`: `[{"id": "…", "at": 1764417787, "also": ["…"]}, …]` in
  pin order (`at` in seconds).
- `workspaces`: `{"enabled": bool, "enabled_ts": µs, "workspaces": [{"id": "…",
  "name": "…", "filter": TagFilter, "ts": µs}, …], "removed": [{"id": "…",
  "ts": µs}], "gone": [{"key": "…", "ts": µs}]}`, in the workspaces' order,
  TagFilter as `workspaces list` answered it in 1.3.0-rc7, each `ts` the
  workspace's own stamp so a host merges per workspace; the same value in
  every account's store (the active workspace stays on the device).
- `chatstyle/<chat>` and `chatstyle` (the account's default): ChatStyle as
  `chats style` answered it in 1.3.0-rc7 without what is the device's own
  (no `jid`, the image without `path` or `encrypted`): `{"wallpaper",
  "accent", "dim", "blur", "look", "color", "label", "image": {"url":
  "aesgcm://…", "type", "size", "width", "height", "hash": "sha-256:…"}}`,
  each only when set.
- `style-publish`: `{"on": bool}`.
- Shared `profile-style`: `{"accent", "background", "wallpaper": hash}` with
  its blob; audience `open` for an old public style, `whitelist` (the
  account alone) for an old private one. Shared `cover`: `{"image": hash,
  "width", "height"}` with its blob; audience `open` or `presence` as the
  old cover's node had it (the profile's visibility: `open` for basic or
  public). Hashes are SHA-256 (hex). Each is published only when the
  account has no item under its key yet, and never without its image: an
  image whose bytes are not on this device nor on the old data node, or
  are over a shared item's 73728 bytes, leaves the item unpublished and
  its old nodes in place (named in `<Migrated>`'s `unmoved`), for the host
  to publish one that fits.

Each entry is stamped with the old item's own stamp, so two devices
moving the same data write the same entries, and a newer edit already in
the store wins, but where §4.1 merges. The pins, the chat styles and the publish flag were whole
lists: one is taken only when newer than the newest a move already took
(`tacky`/`migrate-lists`, their stamps), and a chat an older list put that
the newer one lacks gets a tombstone at the newer list's stamp. A draft
cleared on this device after its newest copy (or an empty newest) is a
tombstone too. A secret chat's draft, pins and style (an OTR chat, an
MTProto secret chat, under either of its JID shapes) never move: they were
the device's alone and stay in its settings.

### 7.3 Procedure

Per device, once (a mark in the device's own state, never synced), in any
settled state of the store, `local` too (no OMEMO identity, no private
PEP): this device's legacy copies (the settings the old modules kept:
drafts, pins, chat styles, the publish flag, the tags list) are written
into the store under their own stamps by §7.2's rules. Nothing is read
from or deleted on the server; the store publishes them when it can.

Per account, on the first settle once the store's own read is `ready`,
unless the store holds `tacky`/`migrated` (another device did it):

1. Read each old node (both names). Open each item with the mechanism it
   was sealed under (`https://ns.another.im/sealed/1`, or
   `urn:tacky:sealed:1` for a 1.2 item: the same seal key, its own
   associated data). Also take this device's own legacy copies, as above.
2. Write the entries (§7.2) and publish; publish the shared items the
   account has none of yet (our own items read afresh first).
3. Read the store back from the server and check every moved entry is
   there at its stamp or newer, and each shared item exists. Waited for
   past the store's grace for a bucket not readable here (§4), so the
   move does not give up each session while one is. An entry found newer
   but `pre` is merged here (§4.1); when that gives this device something
   newer, it goes up and the store is read back again (three times at
   most a session).
4. Only then delete each old node (XEP-0060 §8.4) whose items were all
   taken here or which was empty. A node is left:
   - to be tried again: an item another device of ours may open (not
     sealed to this one, or signed by a device of ours whose key is not
     in yet), an entry the store refused, a shared item not there, a kept
     list's 1.3 node still empty, a read or a delete that failed;
   - for good, never deleted: an item nobody can open or parse (signed by
     a device no longer in our device list, not sealed, not XML of its
     kind).
5. Write `tacky`/`migrated` `{"v":1}` whatever was left, and the nodes to
   try again as `tacky`/`migrate-left` (a JSON array of node names), then
   `<Migrated>`.

A later session (once per stream) reads only the nodes `migrate-left`
names that are due: what opens now is moved (its entries only: no device
copies, no shared item published), and the node deleted by step 4's rule;
a profile node goes once the account has the shared item, whoever
published it. `migrate-left` is rewritten with what is still left, a
tombstone once empty; `<Migrated>` is told only when something moved or
was deleted. Each device keeps its own backoff per node (never synced):
due at the next session after the account's move, then an hour after the
try before, the wait doubling up to a week; after ten tries (some ten
days at the least) the device gives the node up: it is logged, kept in
the device's state, never deleted, and no longer read here. Another
device may still move it: `migrate-left` keeps naming it.

`sync status`'s `migrated` is this device's: its own copies moved, and
the account's move done (the marker, nodes left or not) or the store
`local`. Once true it stays true on this device (kept in its state), even
when a store `local` for a while then reaches the server before the
account's move is done: the writes its host makes meanwhile are `pre`
and merged into what the move brings (§4.1). A host may hold its writes
to the moved keys until `migrated` (what it shows is then whole); it no
longer needs to for their sake.

Safe to run on two devices at once: both write the same stamped entries;
a delete answered `item-not-found` counts as done; a node already deleted
reads as empty. A device of an older release still writing an old node
after the move is not read again: its users upgrade.

## 8. Interoperability

No other client reads these nodes. A host that does not know a key leaves
it as it is (entries are merged per key, never per bucket). Shared items
are plain PEP: another client may read them if it wants the JSON.
