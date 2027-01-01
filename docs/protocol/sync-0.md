# Account sync store and shared items (`https://ns.another.im/sync/0`, `https://ns.another.im/shared/0`)

| | |
|---|---|
| **Namespaces** | `https://ns.another.im/sync/0` (the private store: payloads, and the nodes `…/sync/0`, `…/sync/0#verified`, `…/sync/0#secret`), `https://ns.another.im/shared/0` (items shared with contacts: nodes and payloads; the bytes in `…#data`) |
| **Status** | Implemented (docs/features.md: 🔵 MOSTLY) |
| **Since** | v1.3.0; the verified and secret tiers and libtacky's own entries since 1.4.0 |
| **Code** | `tacky/xmpp/devices/sync.tcl` (the store), `tacky/xmpp/people/shareditems.tcl` (shared items), `tacky/xmpp/store/cleanup.tcl` (the 1.3 betas' data deleted once), `tacky/xmpp/devices/seal.tcl` (the seal) |
| **Disco feature** | `https://ns.another.im/sync/0+notify`, `https://ns.another.im/sync/0#verified+notify`, `https://ns.another.im/sync/0#secret+notify` (since 1.4.0); `https://ns.another.im/shared/0/open+notify`, `…/presence+notify`, `…/roster+notify`, `…/whitelist+notify` |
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
of these features had its own node and its own code in libtacky; that
data is not carried over (§7.2).

Standard XMPP where it exists: the store is a XEP-0223 private PEP node
with XEP-0477 items; shared items are plain XEP-0060 PEP items under
XEP-0060 access models. Only the payloads are ours.

## 2. Entries, namespaces and keys

An entry is `(ns, key) → value`, with a stamp and its writer:

- `ns`: `shared` for keys every host of the user understands (the
  well-known keys in §7.1), or a host's own name, `[a-z0-9][a-z0-9.-]{0,63}`
  (a reverse-DNS name is a good choice). `tacky` is refused to hosts: it
  is libtacky's own (§7.4); its entries are never told to a host. Every
  version since 1.3.0 accepts it from the wire, keeps and republishes it.
- `key`: UTF-8, 1 to 1024 bytes, no control characters.
- `value`: UTF-8 text, 0 to 16384 bytes, only characters XML 1.0 allows.
- `ts`: a hybrid logical clock in microseconds: a write takes
  `max(now, newest ts seen + 1)`, so a device whose clock lags still
  writes after what it has seen. A stamp more than a day past now is
  never taken (since 1.4.0, §4).
- `dev`: the writing device's OMEMO device id. It breaks a tie of `ts`.
- `del`: a tombstone (a deleted key), kept 90 days.

Limits per node (each tier, §3), keys and values together, tombstones
counting as entries:

| tier | bytes | entries | per bucket |
|---|---|---|---|
| open, since 1.4.0 | 4 MiB | 16384 | 128 KiB |
| open, 1.3.0 to 1.3.10 | 1 MiB | 4096 | 48 KiB |
| verified, secret | 1 MiB | 4096 | 48 KiB |

A write past one is refused (`TACKY SYNC FULL`) and changes nothing. The
limits bound a device's own writes only; what the node holds is merged
whatever its size. Entries spread unevenly, so a bucket can be full before
the node is. A bucket of 128 KiB sealed stays under a 256 KiB stanza; on
the server the open node can take about 6 MiB (base64 and the envelopes).

## 3. The store on the wire

The store is three tiers, one PEP node each, alike in everything but the
rules a reader and a writer apply to the seal (§6):

| tier | node | signer | recipients | holds | since |
|---|---|---|---|---|---|
| open | `https://ns.another.im/sync/0` | usable | usable | hosts' entries; libtacky's chat-list organisation and mute | 1.3.0 |
| verified | `https://ns.another.im/sync/0#verified` | verified | usable | libtacky's security choices (trust, encryption, auto-download senders) and the account's privacy choices (§7.6) | 1.4.0 |
| secret | `https://ns.another.im/sync/0#secret` | compared | compared | the Matrix cross-signing seeds, the OpenPGP key (since 1.5.0) | 1.4.0 |

*usable*: an own device OMEMO would encrypt to; *verified*: this device or
an own device the user verified (not blind trust); *compared* (since
1.5.0; the secret tier was *verified* before): this device or an own device
whose codes were compared for certain, not one that may have been trusted by
a bare tap before 1.4.0 ([megolm-0.md](megolm-0.md) §8.4 says how that is
told: the tier's keys open the older messages that rule is about). Hosts read
and write
the open tier alone; the other two hold `tacky` entries only. Each node
has the XEP-0223 options of
[sealed-1.md §4](sealed-1.md#4-node-and-configuration) with
`pubsub#max_items` `max`, its own head and buckets, and its own limits.
The seal binds `{node, item id}`, so an item copied from one tier into
another does not open. A device of 1.3.10 or earlier knows the open node
alone and ignores the others. In each node: Entries are spread over 64 buckets by the first
byte of `SHA-256(ns 0x00 key)` modulo 64; a bucket is one item, id `b00`
to `b3f`, created when its first entry is. Item `head` lists the buckets.
Every item is a sealed XEP-0477 item under `https://ns.another.im/sealed/1`
(recipients and signer rule of its tier, §6), whose plaintext (the same
namespace in every tier) is:

```xml
<bucket xmlns='https://ns.another.im/sync/0' id='b1c' gc='1756600000000000'>
  <e space='shared' k='draft/romeo@example.net' ts='1764417787512077' dev='1288811541'>{"text":"See you at eight"}</e>
  <e space='org.example.app' k='theme' ts='1764417790000000' dev='402317001' del='1'/>
</bucket>
```

```xml
<head xmlns='https://ns.another.im/sync/0' buckets='64'>
  <b id='b1c' ts='1764417790000001' dev='402317001' sha='47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=' size='3812'/>
</head>
```

- `<e/>`: `space` the entry's `ns`, `k` its key; sorted by `space`, then `k` (byte order); the text is the value.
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
(XEP-0060 §6.5.8); when that is more than 8 of them and the `size`s the
head gives say that the node fits one stanza, it may read every item at
once instead. With nothing changed a connect costs one small item.
A node with no `head` (its writer stopped between a bucket and the head),
or a head this device cannot open, has every item read at once. A resumed
stream (XEP-0198) reads nothing, unless it went down while the connect's
read was on its way: then it reads again. PEP events (`+notify`) bring a
bucket or the head as it changes; a bucket event is merged at once.

### 3.2 Writing

A write changes the local copy and is published after 500 ms, so a burst
of writes to one bucket is one publish. The bucket goes first; once the
server answers, the head with that bucket's new line. A head publish lost
to a crash is repeated at the next `<Ready>` (kept as pending in the
store). A bucket publish the server refuses for a reason that may pass (a
`wait` condition, a timeout, an internal error) is tried again after 5 s,
the wait doubling up to 10 minutes; one refused for good
(`feature-not-implemented`, `service-unavailable`, `not-allowed`,
`forbidden`, `not-authorized`, `not-acceptable`, `policy-violation`,
`bad-request`, `precondition-not-met`, `conflict`) waits for the next
write, merge or connect.

A server that bounds what an account keeps in PEP answers a publish past
its quota with `resource-constraint` (type `wait`): libtacky tells the
host `sync <Failed>` with that reason, which a host shows as "Storage
full", and tries again as for any wait. The store's own limits (§2) are
not the server's: a write past them fails at once with `TACKY SYNC FULL`.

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
  bucket's newest entry or now, whichever is earlier (an entry stamped
  ahead by a device whose clock is wrong moves the horizon no further than
  now); the bucket's `gc` says up to where. A local entry older than a
  bucket's `gc` and absent from it is dropped here (and told to the host
  as deleted), never published back (a device away longer than 90 days
  does not bring a deleted key back), unless it was written here and has
  not gone up yet, or the bucket's item was sealed at or before the item
  that brought the entry here (this device's publish of it, or the item
  it was merged from; since 1.4.0). A device's clock takes the stamp of
  every item it opens, so a copy made by a device that saw that item is
  sealed later; an older item served again, or the copy of a device that
  never saw the entry, drops nothing, whatever the entry's own stamp (an
  old list's element moved in at its list's stamp, §7.5). An item sealed
  more than half a day past now (past what the clock follows; a device
  whose clock is wrong) drops nothing, moves no such moment of a `gc`,
  and what it brings counts as brought now; an entry it alone holds below
  this device's `gc` is not taken, and this device's copy goes up over it
  only at a session's read, never on an event. A `gc` later than now less 90 days by more than a day
  was written by a device whose clock is ahead: it counts as now less 90
  days plus a day.
- An entry of a bucket from the node that this device does not hold,
  stamped below this device's own `gc` of the bucket, from a copy whose
  `gc` is behind that and that was sealed at or before the moment this
  device's `gc` moved (its compaction, or the item that brought the
  `gc`), is not taken nor told (since 1.4.0): it is one deleted and
  forgotten here, served again in an older item; this device's copy goes
  up over it (one publish for each such item served). A copy sealed since
  with no `gc` (put up over an item its device could not read) or an
  older one is a device's that has not read ours, and its entries are
  taken. A bucket emptied here keeps its `gc`. An entry a device away
  longer than 90 days wrote and never put up, stamped below that horizon,
  is lost the same way.
- Two windows are left. A device that compacts a bucket past an old
  list's element (§7.5) while another device moves that element in, each
  before reading the other, drops it on both: the mover's entry goes for
  the compacting copy, sealed after its own. And a device without these
  rules (1.4.0's release candidates, a 1.3.10 device on the open tier)
  takes an older item served again and puts what it brought back up with
  a current `gc`, which every device then takes as a live entry.
- A copy published over an item its publisher could not read (unverified,
  its fetch failed with an error other than `item-not-found` in that
  session, or unreadable past the two minutes or its signer gone, below)
  carries no `gc` and is not compacted for the 90 days after (since
  1.4.0): it does not descend from what that item held, so its horizon
  would drop the entries only that item had on every device merging it.
- A bucket or the head this device cannot open yet (sealed before it
  joined, or signed by an own device whose identity is not in yet) is not
  published over at first: the changes wait here until it opens (re-read
  when our own devices change, or the copy another device seals again for
  us arrives), for two minutes at most, and not at all once its signer is
  no device of ours any more. The two minutes count from the first read
  that found it unreadable, across sessions and restarts (until a read
  that completes no longer finds it so; a failed read changes nothing),
  so short sessions do not hold the changes back for good. Then this device's entries go up over it:
  every device keeps its own entries, and the one that sealed it merges
  what the copy lacks when it is back.
- A stamp more than a day past now (a device whose clock is that far
  ahead, or one that lies, wrote it) is never taken (since 1.4.0): such
  an entry is left out of the merge (an entry held here for its key
  stays, and is no reason to publish), such a head line moves nothing but
  still names its bucket to fetch, and such a seal moves no clock. At the
  read of a session a bucket that held such an entry, or a head with such
  a line, goes up again from this device without it; never on a PEP
  event, so a device that keeps putting it back and this one do not take
  turns. A device whose clock is more than a day ahead is therefore not
  heard until its clock is right. While a device without the rule keeps
  putting such an entry back, a fixed device's own write of that key
  reaches the others by PEP event but the node may end with the unfixed
  copy; a fixed device that was away reads it there and misses the write
  until one of the others goes over the bucket at its next session read:
  the store converges, later. The clock follows a stamp from elsewhere up
  to half a day past now, so a write here is never one a sibling a little
  behind leaves out (a write of a key held stamped later still goes just
  past it), and a clock further ahead than that (this device's own was
  wrong for a while) is now again at the next write. A store kept from
  before the rule heals at the next start: an entry so stamped that this
  device wrote is stamped now (its bucket goes up again); another
  device's keeps its value here, stamped 1 so any real write beats it,
  and is neither published nor counted as unsent (its writer heals its
  own); a head line so stamped is stamped now, and a clock that far ahead
  is now. An explicit stamp an owner passes that far ahead is the next
  stamp of the key.
  A clock and entry or head line the seal cannot carry no longer stops
  the store: through 1.4.0-rc4 one entry stamped 10^30 stopped every
  publish of the tier on every device that merged it.
- A replay of an older item changes nothing: each entry in it is older
  than or equal to what the device holds, or below `gc`.
- Verified and secret tiers: a bucket or head signed by an own device the
  user has not verified here (on the secret tier: not compared) is never merged and counts as absent. At the
  read of a session (once per connect, never on a PEP event, so two
  devices that disagree do not take turns) a device holding entries of
  such a bucket publishes its own copy over it at once, and a head of such
  a device is read past (every bucket) and replaced, naming the buckets
  left there with an empty `sha` so a device that can read them fetches
  them. Such a bucket copy carries no `gc` (above). Both are read again
  when the user's trust in our own devices changes. One merely not sealed
  to this device keeps the two-minute rule above.
- Every tier (since 1.5.0): an item refused for its signature (no good one,
  or by a device that is not trusted here) is treated the same way. Once the
  user has verified one own device, blind trust ends for the others, and
  what they sign is refused rather than unverified; through 1.5.0-rc1 such
  an item was only skipped: nobody put it right, a head so signed read as an
  empty store, and its owners were told that nothing was there.
- Two devices of the account that only a tap of before 1.4.0 trusts each keep
  what they hold of the secret tier and share nothing new of it, each putting
  its copy up at its own session, until their codes are compared.
- When the user verifies one more own device, the read again that follows
  may publish over such items as a session's does, once: what goes up is
  sealed to that device (since 1.5.0).
- An owner of a type asks whether a key's bucket is known (`blocked`): it is
  not while an item left out so stands there and its signer is on the
  account's device list. An item of a device gone from the list, or that
  names no signer, is absent: nobody would ever put it right. Another
  counted device's copy arriving ends it; this device's own copies of that
  bucket still carry no `gc` for the 90 days (above), since that copy may
  have gone up over the item as well. Where no counted device has anything
  in the bucket, only the user ends it, by verifying the device that signed
  it or taking it off the account's list.
- Known and left: such a device's own older entry goes up over the item, so
  at its next session the bucket is its own and `blocked` says no more, though
  the newer entry of a device that has been away since is not in it. A Matrix
  key backup the user turned off on that device can so be made again once,
  until it is back and its newer word wins (§7.4). It takes an own device not
  verified having written in that very bucket.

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
  `item-not-found` before), never by a later publish: a device's choice is
  its own, so one with an older choice would otherwise undo another
  device's (a member removed there added back).
- Who reads is what the server says, not what a device remembers: a
  device choosing the members of `whitelist` reads the affiliations of both
  nodes, the items' and `#data` (XEP-0060 §8.9.1), and sets `none` for every
  owner, publisher and member but the account itself that is not chosen,
  whichever device let them in; for `roster` it replaces the whole list of
  groups. The choice holds only once both nodes took it, and fails when
  either's list cannot be read or changed (one node may have taken it by
  then: choose again). A node that does not exist has no readers and gets
  them when it is made. `shared audience` asks both nodes too and says
  whose word it answers: `server`, or `device` where the server could not be
  asked or has neither node, for this device's own last choice.
- Reading: events are taken from a roster contact's or our own bare JID
  only. A contact's bytes are fetched only while the host shows the
  contact (`shared visible`), ours always, except those of our own keys
  starting `saved.` (since 1.4.0, §7.1): their items are read and told as
  any, their bytes fetched only when the host asks (`shared fetch`, a few
  ids a request, the answer naming the hashes fetched and those missing,
  a request the stream refuses or drops counting its hashes missing);
  bytes whose SHA-256 is not the hash, or over 1 MiB, are dropped. Bytes
  are kept once per hash.
- At most 900 distinct items in one audience's data node (since 1.4.0):
  a default ejabberd keeps 1000 a node (mod_pubsub's `max_items_node`) and
  drops the oldest past it without a word, so libtacky refuses, before
  sending anything, bytes that would take the node past 900, counting the
  hashes our own items of that audience name (read at every start, a lazy
  item's too) and the bytes put and not yet named; a hash already there
  costs nothing; bytes on their way count from the moment they are sent,
  so puts side by side cannot pass it together, and bytes put that no item
  names are retracted after our next publish or retraction, else at a
  sign-in an hour or more later, and then only after a whole, successful
  read of every one of our item nodes that session (an error, a timeout,
  the stream's end mid-read or a short page sweeps nothing; a node the
  server says is absent is never swept on that alone, nor anything when
  this device published there before). Only bytes this device put are
  ever swept; the one window left is the same plain bytes put by another
  device that has not yet published its item (sealed parts and pictures
  never share a hash). The refusal has the quota's words (`shared put_blob:
  storage full: …`, errorcode `TACKY SHARED NODE_FULL`). 900 parts of 73728
  bytes are about 63 MiB, the most an account keeps as saved items (§7.1).
  A deployment that wants more raises `max_items_node`; libtacky's limit
  stays as it is.
- A publish of bytes or of an item refused with `resource-constraint` (the
  server's quota of the account's PEP) fails with words starting `storage
  full` (`shared put_blob`, `shared publish`), any other refusal naming its
  condition.
- A key found in two audiences of one JID: the higher `ts` wins. A publisher
  gives an item a `ts` above that of every item of the key it knows of,
  whatever its clock says.
- A key moved to another audience: the new item is published first, then the
  old one retracted from the old audience's node. Until the server took it
  away the old one can still be read, so a device remembers the old audience
  (over a restart) and retracts again at the key's next publish or
  retraction and at the next start, there only when the node, read whole,
  still holds that very item (its `ts`). A node the device could not read,
  or a publish there whose answer never came, counts as one that may hold
  an item: it is asked too, and remembered with the `ts` of what may be
  there. Where nothing of it is known, any item there counts as old that is
  no newer than the request, by the server's clock (XEP-0202) where that is
  earlier than the device's. With a server that does not tell its time, or a
  device over 12 hours ahead, an item another device published in between
  can be taken for an old one. A node that answers `forbidden`, with nothing
  known of an item there, holds none. Publishes and retractions of one key go one after another.
- `TACKY SHARED OLD_COPY` means that what was asked is done and an older item
  may still be read in the audience the error names: from `shared publish`
  the new item is out, from `shared retract` the item is gone. Any other
  error of `shared retract` is a plain refusal (`Could not retract KEY from
  NODE: …`): the item itself is still there and still held. An error of
  `shared publish` with no answer from the server (a timeout, the stream
  gone) leaves open whether the item is out; the next publish, retraction or
  start sets it right.
- Old copies left by a device before 1.5 are not noted anywhere. A device
  that finds a key in two audiences shows the newer and takes neither away
  by itself; `shared publish` or `shared retract` of the key, once, leaves
  no other.
- The bytes an item named are retracted once it is moved, replaced or
  retracted and no other item of ours in that audience names them; the device
  asks again until the server has done it. Bytes another device put go at a
  start an hour or more later: it may have just put them again for its next
  item. None go from an audience whose items are not known.
- A retraction, purge or delete removes the key.

## 6. Security

- The store is sealed: the server sees the node, the bucket ids, sizes,
  stamps and the recipient device ids, not the keys or values. It cannot
  plant or alter an item (signed, [sealed-1.md §7](sealed-1.md#7-security-considerations)).
  It can withhold or delete items; a replay is harmless (§4) while every
  device of the account has 1.4.0's rules: a device without them (a
  1.3.10 one on the open tier) can take an older item served again and
  put its entries back up for all.
- A copy put up over an item its publisher could not read carries no
  `gc` for 90 days (§4), so a device the publisher does not verify, or
  whose item it cannot open, never loses entries to that publisher's
  horizon.
- Open tier, signer and recipients `usable`: an own device OMEMO would
  encrypt to. Such a device already reads and sends our messages, so
  trusting its drafts, workspaces, pins or mute settings adds nothing. A
  host must not put security decisions (trust, encryption choices) in the
  store.
- Verified tier, signer `verified`: under blind trust a device the server
  adds to our device list is one OMEMO encrypts to, so it could read the
  open tier and write to it; it cannot write here. Trust decisions,
  per-chat encryption, auto-download senders and the privacy choices go here: such a device
  may read them (recipients `usable`), it cannot change them.
- Secret tier, signer and recipients `verified`: nothing is sealed to a
  device the user has not verified; only the Matrix cross-signing seeds,
  which must not reach a device blind trust alone takes, go here.
- A device without an OMEMO identity keeps the store to itself (`sync
  status` says `local`).
- Shared items are not encrypted: whoever the access model admits reads
  them, as an avatar.

## 7. Well-known keys and the data of earlier versions

### 7.1 Well-known `shared` keys

The values every host of the user reads and writes under these keys; the
hosts keep them, libtacky reads none of them.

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
  "shared:…", "type", "size", "width", "height", "hash": "sha-256:…"}}`,
  each only when set. `image.url` is
  `shared:<owner bare JID>/picture.<16 hex>/<blob SHA-256 hex>#<IV hex><key hex>`
  (12-byte IV, 32-byte key, the fragment as XEP-0454's `aesgcm://`). Pictures of
  before (`aesgcm://` URLs on a personal storage) are not read.
- `style-publish`: `{"on": bool}`.
- `gif/<sha256>` (a saved GIF): `{"name", "type", "size", "width",
  "height", "added", "key", "iv", "parts": […]}`; `app/<sha256>` (a saved
  WebXDC app): `{"name", "size", "added", "key", "iv", "parts": […]}`
  (since 1.4.0). `<sha256>` is the lower-case hex SHA-256 of the plaintext
  bytes, `added` in seconds; there is no url. The host seals the bytes
  once with AES-256-GCM under a fresh 32-byte `key` and 12-byte `iv` (both
  lower-case hex in the entry), the tag appended, cuts the ciphertext into
  parts of at most 73728 bytes and publishes each as a blob of a shared
  item `saved.<16 hex>.<n>` (below); `parts` lists the blobs' SHA-256
  (hex) in order. One saved item is at most 4 MiB of plaintext. A host
  fetches the parts, joins them, opens them with the key and checks the
  plaintext against `<sha256>`; removing one is `sync delete` and the
  retraction of its shared items. Either entry may carry `"used"`, seconds,
  when the item was last sent (absent: `added` stands for it); a host
  writes it again on a send only when the value held is more than a day
  old, so a GIF sent often costs no publish each time. The saved items
  share one pool, the whitelist audience's data node kept under its 900
  items (section 5): a host that has no room for a new item, or is refused
  by the server's quota, makes room by removing whole items, the least
  recently used first (their entries and their shared items, never some
  parts of one), until the new one fits, and says so; an item that would
  not fit an empty pool is refused.
- Shared `profile-style`: `{"accent", "background", "wallpaper": hash}` with
  its blob, audience `open` for a public style, `whitelist` (the account
  alone) for a private one. Shared `cover`: `{"image": hash, "width",
  "height"}` with its blob, audience `open` or `presence`. Hashes are
  SHA-256 (hex).
- Shared `picture.<16 hex>` (the first 16 hex digits of its blob's hash):
  `{}` with one `application/octet-stream` blob, audience `whitelist` with
  no members (the account alone): a chat style's or a workspace's picture,
  sealed by the host with AES-256-GCM under a fresh key, at most 73728
  bytes with the tag (the host re-encodes the picture to fit one blob). The
  server holds ciphertext only; the key and IV are in the sealed store
  entry that names the picture (`chatstyle…` `image.url`, a workspace's
  `wallpaper` `image shared:…`). The host retracts the item when no entry
  names it any more.
- Shared `saved.<16 hex>.<n>` (since 1.4.0; the first 16 hex digits of
  the saved item's plaintext SHA-256, `n` from 0): `{}` with at most 4
  `application/octet-stream` blobs, the consecutive parts of a saved GIF's
  or app's ciphertext (`gif/…`, `app/…` above), audience `whitelist` with
  no members (the account alone). The server holds ciphertext only; the
  key and IV are in the sealed store entry. The host retracts the items
  when the entry is deleted. The whitelist data node holds at most 900
  parts (§5), about 63 MiB of saved items an account; a part past it is
  refused as storage full. Lazy (§5): a device fetches a saved item's
  parts only when its host asks (`shared fetch`), so a new device does not
  download every saved item at sign-in.

### 7.2 The data of 1.3 betas (not carried over)

Builds before 1.3.0-rc9 kept drafts, pins, the chat-list tags and
workspaces, chat styles, the publish flag, the profile style and the cover
on nodes of their own, and rc8 moved them into the store once. That data
is not carried over: the user sets pins, wallpapers and workspaces again.
Each device deletes it once instead, without reading it:

- the account's own PEP nodes of the 1.3 betas (XEP-0060 §8.4), each
  `https://ns.another.im/…`: `drafts/0`, `pins/0`, `tags/0`,
  `chatstyle/0`, `style-publish/0`, `profile-style/0` and its
  `#wallpaper`, `cover/0#metadata` and `#data`, `autofetch/0`;
  `item-not-found`, `feature-not-implemented` and `service-unavailable`
  count as deleted;
- the device's own copies the old modules kept (the account settings
  `draft:*`, `draft_cleared:*`, `chatsync_pins*`, `chatsync_styles*`,
  `chatsync_style_publish*`, the drafts and pins among them carried into
  the store first, 7.3; the profile style's and the cover's state; the
  move's own state; the installation's `tags_custom`, `tags_ts` and
  `workspaces_default`).

Done is marked on the device, never synced. A delete that fails otherwise
is logged and tried again at the next session; nothing waits on it. A 1.3
beta still running on another device of the account loses what it kept
there. The `tacky` entries an rc8 move wrote (`tacky`/`migrated` and the
rest) stay in the store unread; an rc8 device that finds no marker runs
its move, finds nothing, and writes it.

The 1.2 line's nodes (`urn:tacky:drafts:0`, `urn:tacky:pins:0`,
`urn:tacky:tags:0`, `urn:tacky:mute:0` and the other `urn:tacky:*` lists)
are neither read nor deleted: they are the data of 1.2 devices, which may
run beside this one.

### 7.3 The drafts and pins of 1.2 (carried over once)

libtacky 1.2 (the app's 0.8) keeps a user's unsent drafts and pinned
messages in the account's settings: `draft:<chat>` a `{TS TEXT}` list
(microseconds), `draft_cleared:<chat>` when the draft was last cleared,
`chatsync_pins` every chat's pins (`{<chat> {{id ID at SECS} ...}}`) and
`chatsync_pins_ts` the list's stamp. Before the cleanup deletes them
(7.2), each device writes them once into the store at their own stamps,
as the hosts keep them (7.1):

- a draft as `draft/<chat>` `{"text": TEXT}` at TS; one cleared at or
  after TS as a tombstone at the clear's stamp;
- a chat's pins as `pins/<chat>` `[{"id": ID, "at": SECS}, ...]` in pin
  order, at `chatsync_pins_ts` (else the chat's newest pin's time).

An entry the store holds newer (another device's) wins as any write
would; the entries go up at the first session. An entry the store
refuses (larger than its limits) is logged by key and left out.

A secret chat's draft and pins (an OTR chat, an MTProto secret chat still
on the device) never go into the store, which every device of the
account reads. They stay where 1.2 kept them, on this device alone: the
cleanup leaves that chat's `draft:<chat>` and `draft_cleared:<chat>`, and
leaves `chatsync_pins` holding those chats' pins only (with
`chatsync_pins_ts`); the rest of these settings goes. A host reads them
with `setting get -acc A -key K` (and `setting list`), takes them into its
own place for a secret chat's draft and pins, and clears them
(`setting set` with an empty value). A backup leaves them out, as it
leaves out everything of a secret chat.

### 7.4 libtacky's own entries (space `tacky`, since 1.4.0)

The lists libtacky kept on nodes of their own move into the store, one
entry per element, so concurrent changes on two devices merge per element
(the old whole-list nodes lost one side). The type is the key's first
segment; values are compact JSON; a missing key is the default, a removed
element a tombstone. Each type's lane fills in its row's details.

| old node | tier | key | value | since |
|---|---|---|---|---|
| `mute/0` | open | `mute/<chat>` (a bare JID, `room@service?join` for a room) | `{"muted":b,"mentions":b,"quiet":b,"until":"never"\|RFC 3339,"back":"all\|quiet\|mentions\|none","before":"all\|quiet\|mentions\|none","unset":"back\|before","bookmark":[…]}` in this order, the old `<chat/>` attributes and three more, absent ones left out: `quiet` on every chat not muted, `until` only for a mute with an end or `never`, `back` only on a room's mute with an end, `before` (since 1.5.0) on any room's mute whose earlier level is known: the level from before the room was muted at all, where an unmute on any device puts it (a room muted for good and then for a time: `back` `none`, `before` the level before both); on a 1:1 chat's mute `quiet` alone, for one that was. `unset` (since 1.5.0) on a mute of a chat that had no level of its own before it: `back`, it has none again when the mute ends, by itself or by hand; `before`, it had none before the mute for good this one is or runs over; `back` and `before` say beside it what the chat was at, for a reader that does not know `unset`. `bookmark` (since 1.5.0) on a room: the XEP-0492 settings of its bookmark as the writing device knew them when the level was chosen, an array of `[level]`, `[level,category]` or `[level,category,type]`, `[]` for none, left out when not known: a reader whose bookmark now resolves to another level for its own identity knows the bookmark is the newer of the two. A reader older than 1.5.0 ignores these three; an entry without `before` or `unset` that otherwise equals the one here keeps the one here, and an unmute with none goes to `back` unless that is `none`, else to the default. Every chat a policy was set for has one (an unmuted one too: it comes before a room's XEP-0492 setting); never a secret chat. A tombstone: the chat has no level of its own, so a room follows its bookmark's setting, else the kind's default. Since 1.5.0 a device writes one when the user takes the level away, and when a mute with `unset` ends by itself: that one is stamped one past the entry whose mute ended, whenever the device gets to it, so any change made since is newer | 1.4.0 |
| `chatpins/0` | open | `chatpin/<chat>` | `{"weight":N}`, the order ascending weight, ties by key; a pin goes after the highest weight: that + 1024, or since 1.5-rc3 the clock's microseconds since 1970 where they are more, so that pins made on two devices that did not hear each other stand in the order they were made, not one of each in turn; a move writes the moved chat alone midway between its new neighbours while there is room, else every pin again 1024 apart; an unpin is a tombstone | 1.4.0 |
| `chatunread/0` | open | `unread/<chat>` | `{"ts":N}`, the moment the mark was made (microseconds, the old `<chat ts/>`); a mark taken away is a tombstone | 1.4.0 |
| `folders/0` private list | open | `folders/<room>` | `["name",…]`, the room's groups (trimmed, not empty, at most 64, sorted) for a room with no bookmark, `<room>` its bare JID in lower case | 1.4.0 |
| `chatlist-channels/0` | open | `channels/<room>` | `["jid",…]`, the channels' bare JIDs in order, the room's own never; no node: each device moves its bookmarks' old element once, at that moment's stamp, for a room the store holds nothing for | 1.4.0 |
| `autofetch-senders/0` | verified | `sender/<jid>` (a bare JID), `sender/<room>/<occupant-id>` (a room's occupant whose JID it hides, or, since 1.5, whose JID is a room's: the room speaking itself) | `{}`; `{"nick":N}` for an occupant (the nick when trusted, at most 128 characters, deciding nothing); the old list's stamp at the move | 1.4.0 |
| `omemo-chats/0` | verified | `omemo-chat/<jid>` | `{"enabled":true\|false,"mode":"auto\|modern\|legacy"}`: `<jid>` a chat's bare JID (a room's without `?join`), `enabled` left out when the chat was never switched, `mode` always written; the default (no switch, `auto`) is no entry. Applied once the device moved; an entry whose JID, `enabled` or `mode` is not one of these is left out | 1.4.0 |
| `omemo-trust/0` | verified | `omemo-trust/<jid>/<device>` | `{"fp":F,"state":S}` and `"blind":true` on an `undecided` that takes a verification back (the old `<device/>`'s attributes; `<jid>` bare, `<device>` the device id), at the decision's own stamp: `fp` the key's fingerprint, `state` `trusted`, `blind`, `untrusted`, `undecided` or `accepted`. Applied under omemo-trust-0.md §5's rules (same key, waiting for the pin, a verification kept, an entry about this device kept but never applied); a compacted accepted key is a tombstone just past its decision, which drops an older accepted key on the other devices and never a decision by hand | 1.4.0 |
| `matrix-verified/0` | verified | `matrix-verified/<mxid>` | `{"master","signed"}`: the master key we verified and our user-signing key's signature of it (canonical JSON as a string; left out when there is none), at the verification's own stamp; the newer stamp wins per user as in the old list; a tombstone drops the verification (the user's devices keep their trust) | 1.4.0 |
| `matrix-secrets/0` | secret | `matrix-secrets` | `{"master","self","user","backup"}`: the three seeds (base64 of 32 bytes) and the key backup's `<backup/>` as XML text (`version` and `key`, or `state='off'`; left out when there is none), at the newer of the seeds' and the backup's stamps; a tombstone is ignored. No device makes seeds while the tier's read failed or the key's bucket did not open there | 1.4.0 |
| (none; the 1.3 betas' `openpgp-secret/0` is not read) | secret | `openpgp-secret` | `{"fpr","created","secret"}`: the account's OpenPGP key (XEP-0373), its fingerprint in uppercase hex, its date (XEP-0082) and the transferable secret key in base64, written by the device that made or restored it, at that moment's stamp. A device with OpenPGP on and no key takes it when `secret` has the fingerprint `fpr`; one that has another key keeps its own and does not overwrite the entry; a tombstone is ignored. No device makes a key while the tier's read failed or the key's bucket did not open there, unless the user says so | 1.5.0 |
| (none) | verified | `mux-lobby/<room>` (a room's bare JID) | `{"choice":"encrypt"}`: the user was asked whether to go on encrypting in a MUX room whose lobby is in the clear (mux-0 §6.4 rule 4) and said yes; another device does not ask again. "No" is `omemo-chat/<room>` switched off; a dismissed question is not written. Never deleted | 1.5.0-rc1 |
| (none: installation settings) | verified | `privacy/<key>` | `0` or `1` (JSON numbers), the account's value of one privacy choice (§7.6); a tombstone is unset | 1.4.0 |
| (none) | verified | `privacy-device/<dev>` | `{"local":b}`: device `<dev>` (its OMEMO device id) follows the `privacy/` entries (`false`) or keeps its own values (`true`), written at its first read after the update and when its switch changes; never deleted | 1.4.0 |
| (none) | open | `webxdc-self` | `{"seed":B}`: 32 random bytes in base64, the secret of our ids for WebXDC apps in rooms that give no occupant id: the first 16 bytes, in hex, of HMAC-SHA256 of the room's bare JID (UTF-8) under it. Written by the first device that needs one once its read says there is none; when two write at once the newer stands. Never deleted | 1.5.0 |
| (marker) | the type's tier | `moved/<type>` | `{}`, never deleted (§7.5) | 1.4.0 |

What stays outside: a room's XEP-0492 `<notify/>` and XEP-0469 `<pinned/>`
bookmark extensions (other clients and older devices follow them), the
`folders/0` bookmark extension and its gateway query, and a secret chat's
(OTR, MTProto) pins and unread state, which stay on the device.

### 7.5 Moving a list into the store (since 1.4.0)

The owner of each type keeps its local copy as the working copy: a local
change goes into the store, a change from the store is applied locally
under the type's old rules per element. Once per type and device (marked
on the device), at the first read of its tier in a session:

1. When this device held the list before (a local copy or stamp), or the
   tier holds no `moved/<type>` marker, it reads the old node once under
   the old rules. A fresh device on an account already moved skips this:
   the old node is stale by then. A read that fails (an error other than
   `item-not-found`, which is an empty node: a timeout, the stream gone)
   ends the move for that session: nothing is written, marked or deleted,
   and the next session reads the node again.
2. It writes every element of the resulting list into the store at the
   element's own stamp (the list's where elements have none), puts only,
   never a tombstone for an element the store holds and the list lacks;
   then applies every entry of the type the store holds newer.
3. It marks the device, and writes `moved/<type>` once the server has
   acknowledged the tier's buckets and head with the list in them (since
   1.5.0: another device deletes the node on that word), unless it could
   not read the old node (below). From then on the old node is neither read (no
   handler, no `+notify`) nor published. When the store refused an element
   for want of room (`TACKY SYNC FULL`) neither is written, and the next
   session moves the list again (since 1.5.0).

An old list sealed more than half a day past now is refused at that read
(its stamp is taken nowhere), and a resealable item so sealed is not
sealed again for a new device (since 1.4.0). A list stamp or record stamp
an owner kept that far ahead (a device whose store clock a far entry
shifted on 1.4.0-rc4: the mute, pinned chats, unread marks, room groups,
trusted senders and OMEMO chat lists, 1.3.10's trust list, the Matrix
seeds, backup and verified users) counts as 1 from the next start, saved
so: it only lowers that floor, so the value here stays until a real list
or entry comes, and nothing is published for it.
4. The device then deletes the old node (since 1.4.0): an owner
   `<delete/>` (XEP-0060 §8.4) on its own PEP service. Nothing goes before
   it was read and the store has it (since 1.5.0), so all of this holds:
   - the device is marked, its store is not local, the tier's read of this
     session did not fail, and nothing of the tier, its head included, is
     still on its way up;
   - it read the node itself (a list it opened, one no newer than its own,
     or none), or never had to and found `moved/<type>`, the word of a
     device that did. A node whose list it could not open or take (not
     sealed to it, signed by an own device not verified here, stamped too
     far ahead) or did not read (no OMEMO identity at the move) stays, for
     the device that can, and `moved/<type>` is not written for it, so the
     next fresh device reads it too.

   `item-not-found`, `feature-not-implemented` and `service-unavailable`
   count as gone; another refusal is tried again at the next session, and
   left after a second; a `wait` error (a timeout) is tried again at the
   next session.
5. A device of 1.3 puts its nodes back: it publishes its own list when it
   finds none. Since 1.5.0, which supports none beside it, a device that
   deleted before lists the account's nodes once a session (disco#items to
   its own bare JID, XEP-0060 §5.2) and deletes each old node there again
   under the conditions of step 4: one try a node and session, none at a
   resume, unread. What such a node holds is that device's own list, which
   it keeps and brings in by steps 1 to 3 when it updates.

Seeds a device finds on `matrix-secrets/0` and cannot open, while it holds
none, are not moved past (since 1.5.0): it makes no new seeds, and reads
the node again when an own device's trust changes and at each session.

The nodes: `mute/0`, `chatpins/0`, `chatunread/0`, `folders/0` (the
private list; never the bookmarks' folders/0 or chatlist-channels/0
extensions), `autofetch-senders/0`, `omemo-chats/0`, `omemo-trust/0`,
`matrix-verified/0`, `matrix-secrets/0`. `drafts-keys/0` (every device's
seal key) is never deleted.

`mute/0` is not deleted: its item `current` is retracted (XEP-0060 §7.2,
without `notify`), and the empty node stays; step 5 asks which items
it holds (disco#items on the node) and retracts only when there is one, or when the server
does not say (Openfire answers that question `item-not-found`). A server may tell a deletion
(Prosody does, to every device with the node's `+notify`; ejabberd's PEP
does not), and a 1.3 device with no OMEMO identity takes a `<delete/>` or
`<purge/>` event of `mute/0` for an emptied list and unmutes every chat;
with an identity it ignores both. The other lists' readers in 1.3 ignore
both always, and no reader there reads anything in a retraction.

The trust decisions' move also carries what 1.3.10 never recorded, a
contact's devices trusted blind by hand, and a verification from before
the move leaves the devices in use trusted blind
([omemo-trust-0.md §9](omemo-trust-0.md#9-the-update-from-1310-after-140-beta1)).

A device without an OMEMO identity keeps its store local, so its mute
list is no longer published in clear.

A device of 1.3 beside an updated one is not supported since 1.5.0
(`history <DeviceOutdated>` names it to the host). It keeps every list it
has: a node gone takes nothing from it, and it publishes its list again at
its next session (`mute/0` at its next mute change). What is set on it
stays on it, and nothing set elsewhere reaches it, until it updates and
step 2 merges its lists in (the union at their stamps: nothing of them is
lost; an element deleted on another device meanwhile may come back). A
fresh sign-in of 1.3 finds the lists empty: no mutes, pins, groups,
trusted senders or trust decisions, and Matrix cross-signing unavailable.
What the user then sets there goes up as a new, short list, and another
1.3 device, which replaces its mutes, pins, marks, groups, trusted senders
and per-chat OMEMO choices whole by a newer list, drops its own for it;
trust decisions and verified Matrix users are merged and lose nothing.
The lists already moved are safe in the store.

A room's XEP-0492 notification setting and XEP-0469 pin, as `bookmarks
set_notification` and `bookmarks pin` write them in its bookmark, keep
flowing both ways (`chats mute` and `chatlist pin` write neither, and a
`mute/<room>` entry outranks the bookmark's setting).

### 7.6 The privacy choices (since 1.4.0)

The rows a host shows under "Unknown users" and "What the people you talk
to see" say what others see of the account, not of a device (a contact
cannot tell which device read a message), so they are the account's:

| key | unset | the private value | read by |
|---|---|---|---|
| `messages_from_strangers` | `0` | `0` | libtacky |
| `calls_from_strangers` | follows `messages_from_strangers` | `0` | libtacky |
| `contacts_first` | `0` | `1` (ask a stranger to add us first) | the host |
| `send_chat_markers` | `1` | `0` | libtacky |
| `room_markers_public` | `0` | `0` | libtacky |
| `send_chat_states` | `1` | `0` | libtacky |
| `send_idle` | `1` | `0` | the host |

Each is an account setting (`setting set -acc A`). The installation's
value is the starting value of an account without its own: it decides for
the account until the account's first read (below). After that the
account's value is the whole truth on every device, and an unset value
(a key nobody chose, or a tombstone taken from another device) means the
key's unset column above, never this installation's value. An account
that never reads the verified tier (an anonymous one, one with no OMEMO
identity, one on a server without PEP) keeps the installation's value.
`setting privacy_status -acc A` gives each key's effective value, the
one the gates use now in every state of the account (`values`, 0 or 1),
where it comes from (`sources`: `account`, `installation` or `default`)
and whether the account joined (`joined`), so a host never resolves an
unset value itself. A write without `-acc` (a host of before 1.4.0) sets
every account's value too, a disabled account's included, but only when
it changes the installation's value: a host that writes the same value
again at every start does not undo a choice synced since. The
account's value goes into the verified tier as `privacy/<key>` and comes
back from it, the newer `(ts, dev)` winning as for every entry, and an
entry another device wrote is told once (`setting <Changed>` with `synced`
and `dev`). Only this device or an own device that counts as verified can
write the verified tier (§6): one whose OMEMO trust here is `trusted`
(pte_seal OwnDeviceVerified), which includes a device the user trusted by
hand without comparing keys, but not one trusted only by blind trust
before verification. A device the server adds to our device list, or a
forgotten one never verified, cannot turn a row on here. Such a device's
entries are never opened as values here, so nobody is asked about them;
the host's verification reminder is the way to bring that device in.

The first read after the update. Devices already disagree, so once per
device and account, at the verified tier's first read of a session
(`moved/privacy`, the device's mark `sync_moved:privacy`), key by key:

- Nothing chosen on this device (no account value and no installation
  value; for `calls_from_strangers`, whose unset follows
  `messages_from_strangers`, none of that either): the device has no value
  to bring. It takes the tier's value, less private than the default too
  (a choice the user made on a verified device), told as a synced change
  with that device, and puts nothing, neither into the tier nor as the
  account's value. A key the tier holds nothing of stays unset, the
  default on every device. So a new phone never resets the account, and a
  default nobody chose never beats a later device's real choice.
- A value chosen here (the account's, else the installation's) meets the
  tier's: the more private wins. This device puts its value only where the
  tier holds none or a less private one, takes the tier's where that is
  the more private, and the winner becomes the account's value here; a
  move of the gate is told even where the stored string stays. So the
  first device to update does not make its value the account's by being
  first: the account ends with the most private chosen value of its
  updated devices. A tombstone in the
tier is the account's value unset and ranks as the unset column says:
`calls_from_strangers` unset ranks as the `messages_from_strangers` value
it follows on its own side (this device's, or the tier's where the tier
holds one; between `0` and `1` where that is not known), so an unset that
follows a `1` never erases an explicit `1`; `contacts_first` unset is the
less private `0`. An equal rank keeps the tier's value. While
the tier's read failed, or left one of the keys' buckets unreadable (not
yet sealed to this device), nothing is put or taken and the next session
tries again. Until then every value stays this device's own. A client
with no installation behind it (no backend) joins nothing.

A key whose bucket an own device not verified here signed last is not
waited for (a device never verified would hold the read off forever), but
it is not read as empty either: its value in the tier is unknown here,
and such a device re-signs the verified devices' entries it merged. There
nothing is taken; a value chosen here is put only when it is the private
value (which can lower nothing), and otherwise stays this device's own
without being put; with nothing chosen nothing is put. So no first read ever
lowers what the verified devices hold; the bucket is merged once the
user verifies that device (by stamp, as below).

A device that keeps its own rules. The account setting `privacy_local`
(this device alone, never synced) at `1`: nothing is put, nothing taken
(at the first read too, where a value chosen here becomes the account's
value here and a key nobody chose stays unset), and the device's
`privacy-device/` entry says so. Back at `0` the device
takes the tier's value of each key it holds (told as above) and puts
nothing, so a device that lived apart does not overwrite the others when
it rejoins; a key the tier holds no entry for keeps this device's value.

Mixed versions. A device of an older build keeps its installation values
and ignores these entries; it writes no `privacy-device/` entry, so a host
names it from `setting privacy_status` (the devices that wrote one) and
the account's device list.

The rule never makes a value less private without the user's own act on
a verified device. Four windows are left, each known:

- A change made on a device after it joined and a later device's first
  read can meet so that the later device's more private value wins over a
  deliberate change made in between (the rule cannot tell the two apart).
  This errs on the private side.
- Two devices whose first reads fall within the publish latency both see
  no entry and both put their own value; the newer stamp wins, which can
  be the less private one. No later rule can catch it without also
  undoing a deliberate change made on a verified device, so none does;
  a host shows each synced change (`setting <Changed>` with `synced`),
  and the user sees it.
- A value a device that chose nothing takes at its first read is set back
  to unset when marking that read fails, so the next read does not count
  it as the device's choice; a process killed between the take and the
  mark leaves it as one, and the next read then ranks it as a choice,
  which can only keep the account at least as private.
- A bucket that was unverified at a device's first read and is verified
  later is merged by the newer stamp, not the more private value; until
  then that device keeps its own less private value, as before the update.

## 8. Interoperability

No other client reads these nodes. A host that does not know a key leaves
it as it is (entries are merged per key, never per bucket). Shared items
are plain PEP: another client may read them if it wants the JSON.
