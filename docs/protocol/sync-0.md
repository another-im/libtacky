# Account sync store and shared items (`https://ns.another.im/sync/0`, `https://ns.another.im/shared/0`)

| | |
|---|---|
| **Namespaces** | `https://ns.another.im/sync/0` (the private store: node and payloads), `https://ns.another.im/shared/0` (items shared with contacts: nodes and payloads; the bytes in `…#data`) |
| **Status** | Implemented (docs/features.md: 🔵 MOSTLY) |
| **Since** | v1.3.0 |
| **Code** | `tacky/xmpp/modules/sync.tcl` (the store), `tacky/xmpp/modules/shared.tcl` (shared items), `tacky/xmpp/modules/cleanup.tcl` (the 1.3 betas' data deleted once), `tacky/xmpp/modules/pte_seal.tcl` (the seal) |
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
of these features had its own node and its own code in libtacky; that
data is not carried over (§7.2).

Standard XMPP where it exists: the store is a XEP-0223 private PEP node
with XEP-0477 items; shared items are plain XEP-0060 PEP items under
XEP-0060 access models. Only the payloads are ours.

## 2. Entries, namespaces and keys

An entry is `(ns, key) → value`, with a stamp and its writer:

- `ns`: `shared` for keys every host of the user understands (the
  well-known keys in §7.1), or a host's own name, `[a-z0-9][a-z0-9.-]{0,63}`
  (a reverse-DNS name is a good choice). `tacky` is refused to hosts
  (rc8's move kept its marker there; nothing reads it).
- `key`: UTF-8, 1 to 1024 bytes, no control characters.
- `value`: UTF-8 text, 0 to 16384 bytes, only characters XML 1.0 allows.
- `ts`: a hybrid logical clock in microseconds: a write takes
  `max(now, newest ts seen + 1)`, so a device whose clock lags still
  writes after what it has seen.
- `dev`: the writing device's OMEMO device id. It breaks a tie of `ts`.
- `del`: a tombstone (a deleted key), kept 90 days.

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
(XEP-0060 §6.5.8). With nothing changed a connect costs one small item.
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
  not gone up yet. A `gc` later than now less 90 days by more than a day
  was written by a device whose clock is ahead: it counts as now less 90
  days plus a day.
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
  (12-byte IV, 32-byte key, the fragment as XEP-0454's `aesgcm://`); an
  `aesgcm://` URL of the 0.9.0 release candidates is still read, never
  written.
- `style-publish`: `{"on": bool}`.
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

## 8. Interoperability

No other client reads these nodes. A host that does not know a key leaves
it as it is (entries are merged per key, never per bucket). Shared items
are plain PEP: another client may read them if it wants the JSON.
