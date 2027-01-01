# https://ns.another.im/megolm/0 — Olm and Megolm over XMPP

Status: Implemented, the device side (since 1.3.0-rc9; replaces
[matrix-e2e-0.md](matrix-e2e-0.md), which is retired: neither spoken nor
read, §11). Code: `tacky/xmpp/encryption/olm/matrix.tcl` (the
device; the module and its API keep the name `matrix`), `tacky/xmpp/encryption/olm/megolm-rules.tcl`
(the rules of this document that need no XMPP: ids, items, the binding's
bytes), `tacky/xmpp/encryption/olm/olm-protocol.tcl` (the Matrix JSON, no XMPP), `tacky::olm`
(Olm, Megolm, SAS and Ed25519 over vodozemac, `ext/olm`). Suites:
`tests/client/test_megolm_rules.tcl`, `test_megolm.tcl` (two accounts,
three devices, no gateway), `test_matrix*.tcl` (a gateway that only
translates), `test_megolm_claims.tcl` (§4.1's claim services). Bounds of
this implementation, §4.1: the last choice of a claim service, the keys
published in a day and the used ones not retracted yet outlive a restart,
what other domains list does not; a listed service that has never answered
the device's question gets no pool and is asked again every ten minutes;
as a claimer it asks the 64 lowest JIDs of a domain's disco#items at most,
eight at a time, remembers "none" for an hour, and lets a claim go on to
§4.2 after ten seconds of looking. The private halves of keys handed out
and never used are bounded by the Olm account, which keeps the newest five
thousand one-time keys; those a live claim got are counted over a restart
(§4.2). Changing back and forth between two claim services
(or a server that turns `#claim` on and off) uses up the day's two hundred
keys: from the fourth change within 24 hours, the first pool counted, the
old pool is retracted and no new one may be published, so claims get the
fallback key until the oldest batch is a day old. Not implemented: a
device being removed (its account removed or disabled,
`olm_enabled` turned off) retracts neither its pool items nor its
device item. (The pool items of an id the same device had before, §1.2, do
go, when the pool is next read.)

One protocol for every Megolm chat of an account: a 1:1 chat, a XEP-0045
room, a MUX channel, a MUX voice call's frame keys, and — when the server
runs a Matrix gateway — a Matrix user or room. The cryptography and every
signed object are Matrix's (spec.matrix.org v1.19, "End-to-End
Encryption": `m.olm.v1.curve25519-aes-sha2`, `m.megolm.v1.aes-sha2`,
cross-signing, `m.sas.v1`), byte for byte, so that a gateway can hand them
to the Matrix federation without re-signing anything. The transport is
XMPP's: public keys in the user's PEP, to-device messages as `<message/>`
between accounts, room events as an element of a chat's `<message/>`.

Two XMPP accounts need **no Matrix server and no gateway** for any of it.
A gateway, where a server has one, only translates transport (§10): it
reads the same PEP items, moves the same to-device and room payloads, holds
no private key and decrypts nothing.

Megolm's known limits are accepted: no post-compromise security inside a
session (rotation bounds it, §7), a sender can equivocate between members,
the server sees membership and traffic shape. MLS is not part of this.

## 1. Identities

### 1.1 The user id (decision 1)

Every signed object names a Matrix user id, so it is fixed by the JID
alone and never told by a server. For the bare JID `L@D` (after RFC 7622
preparation: `L` case-folded, `D` lower case):

    user_id = "@" enc(L) ":" ace(D)

- `ace(D)` is `D` with every label in its A-label form (RFC 5891); an IP
  literal or a domain with a port has no user id.
- `enc(L)` keeps the bytes `a-z 0-9 . _ - / +` of `L`'s UTF-8 and writes
  every other byte, `=` included, as `=` and two lower-case hex digits
  (the "=xx" form of the Matrix appendix "Mapping from other character
  sets"; the JID is already case-folded, so its `_` escape for capitals is
  never needed and `_` stands for itself). The mapping is injective.
- A user id over 255 bytes has no devices here: nothing is published for
  such an account and nothing is sent to it.

The reverse, for a user id that came off the wire, is used only to check:
`@l:d` is the bare JID whose user id is `@l:d`; nothing is decoded and
trusted on its own.

**A gateway that federates the server's users MUST use this id**: its
Matrix server name is the XMPP domain (delegation by `.well-known` or SRV
puts the federation endpoint elsewhere), and its localpart is `enc(L)`.
That is what lets federation be switched on later for devices that signed
their keys before it existed.

A Matrix user of another server, `@u:srv`, reached through the account's
own gateway `G` (§10), is the JID `esc(u)%esc(srv)@G` and has the user id
`@u:srv`. Only the gateway this account pinned (§10.1) maps that way;
`x%y@Z` on any other domain is an ordinary JID with the user id of the rule
above.

- `esc(s)`, over the UTF-8 bytes of `s`: `a-z`, `0-9` and
  ``. _ = - + ~ ! $ * ( ) , ; [ ] ^ { } | ` # ?`` stand for themselves; every
  other byte is written `\xx`, two lower-case hex digits. So these are always
  escaped: capitals (`@Bob:srv` is `\42ob%srv`, not the JID of `@bob:srv`: a
  server folds the case of a localpart), `%`, `\`, the characters no
  localpart may hold (space `" & ' / : < > @`), controls, and every byte
  outside ASCII. An ordinary server name is unchanged; a port's colon is
  `\3a`. An id is split at its **first** `:` (`@bob:[::1]:8448` is `bob` at
  `[::1]:8448`, the JID `bob%[\3a\3a1]\3a8448@G`).
- A server name is ASCII. An id whose server name holds a raw letter outside
  it is no valid id and has no JID, and a JID that reads as one names nobody;
  whoever starts from an XMPP domain takes `ace(D)` first.
- A `#` or `!` that begins `u` is escaped too (`\23`, `\21`): `#x%srv@G` and
  `!x%srv@G` are a room's addresses, never a user's.
- The reverse splits the localpart at its **last** `%`, undoes every `\xx`
  and reads the bytes as UTF-8. A `\` without two hex digits after it, bytes
  that are not UTF-8, a NUL, a `:` in `u`, an empty half, an unescaped `#` or
  `!` in front: the JID names no Matrix user.
- One user has one JID. A reader MUST write the id it read back by the rule
  above and compare the localpart with the one it was given (as a server
  prepares it, case folded), byte for byte; where they differ (`\62ob%srv`, a
  raw `é%srv`, `a%b%srv`) the JID names no Matrix user. Otherwise somebody
  could stand beside the real contact as a second one, with a trust and a
  block list of its own.
- A user id over 255 bytes has no such JID.
- Whoever writes such an address writes this form itself, in a bookmark's
  item id too: servers do not all fold it (ejabberd passes a raw capital on
  and folds in its roster alone; item ids are kept as written).
- An address may reach 766 bytes, and a server may hold less (an archive
  that takes no bare JID over 255 bytes): a gateway MAY refuse to make one
  that long.
- **A room** at the gateway, `!opaque:srv` or `#alias:srv`, is the JID
  `!esc(opaque)%esc(srv)@G` or `#esc(alias)%esc(srv)@G`: the sigil stands bare
  in front and is what marks a room, all after it is escaped as a user's is
  (`!AbC:example.org` is `!\41b\43%example.org@G`, `#Räume:example.org` is
  `#\52\c3\a4ume%example.org@G`). A room id that names no server (room
  version 12: `!` and exactly 43 characters of base64url) has no `%`:
  `!\41b\43…@G`; no other id is written or read so. An alias always has a
  server. The reverse reads as a user's does (the last `%`; no `:` in `opaque`
  or `alias`), and the same MUST holds: written back and compared, or the JID
  names no room. A room id or an alias over 255 bytes has no such JID.
- The id's form is the room's identity: everything a gateway originates (an
  invitation, a link, `<room-info/>`, a reference) names the room by it. The
  alias's form is accepted for a join, and may open another room later, when
  the alias moves. Through which server a room is joined is asked of the
  gateway, never said in the address.
- In an `xmpp:` URI (RFC 5122) the localpart is percent-encoded besides: `#`
  is `%23`, `%` is `%25`, `\` is `%5C`; `!` may stay. An invitation to
  `!AbC:example.org`:
  `xmpp:!%5C41b%5C43%25example.org@matrix.example.com?join`; the alias
  `#Räume:example.org`:
  `xmpp:%23%5C52%5Cc3%5Ca4ume%25example.org@matrix.example.com?join`.
- This is not XEP-0106, whose escapes it shares: that one leaves capitals,
  `%` and what is outside ASCII alone, and a `\` where nothing could be
  misread. A JID an earlier gateway wrote with a capital unescaped reached
  its server folded to lower case, and the capital cannot be told from it; one
  it wrote with a raw letter outside ASCII names nobody now.

### 1.2 The device id (decision 3)

A device is one installation's stable resource on the account and its Olm
account's Ed25519 key. Its id is computed, never drawn or assigned:

    device_id = base32( SHA-256( "another.im megolm 0 device" 0x00
                                 bareJID 0x00 resource 0x00 ed25519 ) )[0..15]

(`bareJID` and `resource` as prepared UTF-8, `ed25519` the 32 raw bytes,
RFC 4648 base32 upper case, the first sixteen characters: 80 bits.)

- Anyone who holds a device's keys (§2) and sees a full JID of the account
  (a presence, a non-anonymous room's occupant) can tell whether that
  resource is that device, and nobody has to be told the resource.
- A gateway binds a Matrix device to an XMPP session the same way, from
  the PEP item and the session's JID, and stores nothing.
- A reinstall has a new Ed25519 key, so a new device id even under the old
  resource: peers see a new device, never "the key of a device changed".
- A resource the server makes the device change (a bind conflict) moves
  the device to a new id with the same keys: it publishes the new item and
  retracts the old. A peer that finds a device gone and one with the same
  Ed25519 key in the same item set carries its trust decision over.

## 2. Public keys in PEP

Node `https://ns.another.im/megolm/0` on the account, `pubsub#access_model`
`open`, `pubsub#persist_items` true, `pubsub#max_items` `max`,
`pubsub#notify_retract` true (a device gone is told at once; a server
that will not have the options gets the item without them). A device advertises
`https://ns.another.im/megolm/0+notify` and so learns of every change of
its contacts' and its own items.

### 2.1 A device's item (id = the device id)

```xml
<item id='MFRGGZDFMZTWQ2LK'>
  <device xmlns='https://ns.another.im/megolm/0' id='MFRGGZDFMZTWQ2LK'>
    <keys>{"algorithms":["m.olm.v1.curve25519-aes-sha2","m.megolm.v1.aes-sha2"],
           "device_id":"MFRGGZDFMZTWQ2LK","user_id":"@ann:example.org",
           "keys":{"curve25519:MFRGGZDFMZTWQ2LK":"…","ed25519:MFRGGZDFMZTWQ2LK":"…"},
           "signatures":{"@ann:example.org":{"ed25519:MFRGGZDFMZTWQ2LK":"…","ed25519:SELFSIGNINGPUB":"…"}},
           "unsigned":{"device_display_name":"…"}}</keys>
    <fallback>{"signed_curve25519:AAAAAQ":{"key":"…","fallback":true,
           "signatures":{"@ann:example.org":{"ed25519:MFRGGZDFMZTWQ2LK":"…"}}}}</fallback>
    <omemo device='31415' sig='BASE64' ed-sig='BASE64'/>
  </device>
</item>
```

- `<keys/>` is Matrix's `DeviceKeys`, `<fallback/>` one `signed_curve25519`
  fallback key as `/keys/upload` takes it. JSON crosses as character data;
  every signature is over canonical JSON, which the verifier recomputes.
- A reader takes a device only when: the item id, the `id` attribute and
  `device_id` are one string; `user_id` is the user id of the JID whose
  node it is (§1.1); the object's self-signature verifies under its own
  Ed25519 key. It then knows the device as (user id, device id, Ed25519,
  Curve25519). The fallback key is taken when its signature verifies
  under that Ed25519 key.
- By §1.2 a device's Ed25519 key cannot change under its id. A reader
  cannot check that from the item alone (it does not know the resource),
  so it enforces what it can: an id once seen with one Ed25519 key is
  never taken with another (blocked until the user decides, `<KeyChanged>`);
  and where it learns the device's full JID (a voice call, §9) the id must
  be §1.2's for that JID (`megolm-rules.tcl:bound_to`).
- A device gone from the node is kept as it was last known (its key and
  trust), so one that comes back is the one we knew.
- `<omemo/>` is optional: §8.3.
- The device replaces its fallback key every seven days, keeping the
  private half of the previous one for a day.

### 2.2 The cross-signing item (id = `cross-signing`)

```xml
<item id='cross-signing'>
  <cross-signing xmlns='https://ns.another.im/megolm/0'>
    <master>{"user_id":"@ann:example.org","usage":["master"],"keys":{"ed25519:PUB":"PUB"},"signatures":{…}}</master>
    <self-signing>{… "usage":["self_signing"] …}</self-signing>
    <user-signing>{… "usage":["user_signing"] …}</user-signing>
  </cross-signing>
</item>
```

Matrix's `CrossSigningKey` objects. The self-signing and user-signing
keys are taken only when signed by the master key of the same item. (A
gateway serves `user_signing` to nobody but the account, as Matrix has
it; in PEP it is public, which reveals nothing: it holds no signature of
another user. The signatures we make over other users' master keys are
never published in the open: §8.2.)

### 2.3 Reading (`/keys/query`)

One `pubsub` items request for the node of a bare JID answers what
`/keys/query` answers for that user. A device reads a user's node before
the first send to a chat with them, on the node's `+notify` event (taken
from an account it has met), when its copy is an hour old at a send, and
for the unknown sender of an Olm message. An error that is not
`item-not-found` changes nothing it holds. `item-not-found` (or an empty node) is a user with no devices.
An item gone from the node is a device gone (kept locally, marked gone;
its Olm sessions stay until pruned).

## 3. To-device messages

What Matrix sends "to device" is a `<message/>` to the **bare JID** of the
user, naming the device inside:

```xml
<message type='chat' to='bob@example.net' id='td-1'>
  <to-device xmlns='https://ns.another.im/megolm/0' type='m.room.encrypted' txn='t8f3'>
    <device id='GEZDGNBVGY3TQOJQ'>{"algorithm":"m.olm.v1.curve25519-aes-sha2","sender_key":"…","ciphertext":{…}}</device>
    <device id='ONXW2ZJAMRSXM2LD'>{…}</device>
  </to-device>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

- The sending user is the stanza's `from`, bare, mapped by §1.1; the
  sending device is whoever the Olm layer authenticates. A `<to-device/>`
  names one `type` and carries one content object per device; `id='*'` is
  every device of the account (only for the unencrypted types Matrix sends
  so: `m.room_key_request`, a verification request). A stanza stays under
  40000 bytes of JSON; more devices take more stanzas.
- No `<body/>`. A `<to-device/>` to our own bare JID reaches our other
  devices.
- Why the bare JID: the server delivers it to the online resources
  (delivery to the bare JID plus XEP-0280 carbons for the rest) and keeps
  it in the account's XEP-0313 archive (`<store/>`), where a device that
  was offline finds it at its catch-up, in order with the room events it
  opens. A full JID would lose every message to a device that is offline,
  and nothing in XMPP queues per resource. The cost is that each device
  sees the envelopes of its siblings (ciphertext for another device id),
  which it drops unread.
- A device takes a `<device/>` child whose id is its own, or one it had
  before with the same keys (§1.2), or `*`, once:
  a (sender, type, `txn`, device, content) seen before is dropped (the
  last 4096 are kept), so the archive's copy of one taken live changes
  nothing. One whose sender's keys cannot be read waits for them, and the
  sender's later ones with it, for two weeks at most; it holds up nobody
  else's. It never takes a `<to-device/>` out of a groupchat stanza, from
  a room's occupant (a private message), addressed to another account (a
  carbon of what we sent a peer), or its own echo.
- One that comes back as an error (the peer's server or a gateway could
  not deliver it) unmarks the devices it named in every outbound session:
  the next send gives them the room key again (§7).
- Opening an Olm message, the checks on its plaintext (`sender`,
  `recipient`, `keys.ed25519`, `recipient_keys.ed25519`), the unwedging
  `m.dummy` and the types inside (`m.room_key`, `m.forwarded_room_key`,
  `m.room_key.withheld`, `m.secret.*`, the RTC key of §9) are Matrix's
  and unchanged from the matrix-e2e/0 device.

## 4. One-time keys (decision 2)

PEP has no atomic "take one": two claimers reading a pool item at once
would both use the same one-time key, and the second Olm session would not
open. So the open pool is never read by a client. Three ways, tried in
this order by a device that needs an Olm session with device `DEV` of
`bob@example.net`:

### 4.1 The claim service (atomic, the device may be offline)

```xml
<iq type='get' to='bob@example.net' id='c1'>
  <claim xmlns='https://ns.another.im/megolm/0'><key device='GEZDGNBVGY3TQOJQ'/></claim>
</iq>
<iq type='result' …>
  <claim xmlns='https://ns.another.im/megolm/0'>
    <key device='GEZDGNBVGY3TQOJQ' id='signed_curve25519:AAAAHg' fallback='0'>{"key":"…","signatures":{…}}</key>
  </claim>
</iq>
```

**Which service.** An account has at most one claim service:

- its server, when the server advertises
  `https://ns.another.im/megolm/0#claim` in its disco#info (and in that of
  every account's bare JID). The claim is the iq above to the bare JID.
- else, of the entities in the server's disco#items whose disco#info has
  that feature (a gateway, §10, or any component), the one whose JID is
  lowest, the JIDs compared as lower-case bytes. Device and claimer reach
  the same one by the same rule, whatever order the server lists them in.
- else none: §4.2, then §4.3.

Whose list: "the server" is always the server of the account whose keys
are claimed. A device MUST take its claim service only from the
disco#items of its own account's server; a claimer MUST take it only from
the disco#items of the claimed account's server, never from its own
server's list or any other entity's word. The server's own claim wins
whenever the server advertises the feature, also over a service already
chosen or remembered. An entity that advertises the feature but is not in
that list is no claim service: its `<claimed/>` is ignored and it is never
asked.

A device works the choice out at every connect and keeps it for the
session. When it differs from the last one (a service added or removed,
the server gaining the feature), the device takes `<claimed/>` from the
new one only, asks it at once (the iq below) when it is a listed service,
and replaces the pool itself (it retracts its own items before it
publishes any key, below), also when the new one is the server. A listed
service looks at the server's disco#info and disco#items at start and
every hour; while the server has the feature, or a listed entity with a
lower JID has it, the service takes nothing from any pool (it answers the
fallback key) and does not advertise the feature. A claimer remembers a
domain's claim service for a day at most.

**The pool** is the node `https://ns.another.im/megolm/0#otk` on the
account (open, persist, `max_items` `max`), one item per key. The item's
id is `<device id>.<key id>` with the key id WITHOUT its algorithm
(`DEV.AAAAHg`); the payload's `id` attribute carries the algorithm:
`<key xmlns='…megolm/0' device='DEV' id='signed_curve25519:AAAAHg'>JSON</key>`.
Every released device publishes it so. A service compares the ids of its
record and of `<claimed/>` (which carry the algorithm) with the algorithm
put before the item's key id; a service MAY also take an item id that
carries the algorithm, and must then treat the two spellings of one key as
the same key.

A device publishes a pool only when its account has a claim service;
without one a pool could only be misused. It keeps fifty keys there and
tops up under twenty-five, a few at a time with a pause between (five,
three seconds), and publishes at most two hundred new keys a day. A device
MUST NOT publish a one-time key id twice in its pool, nor a fallback key
id twice as a fallback key; a pool key and a fallback key may carry the
same id (the Olm library numbers the two kinds separately), and a claim
service's record holds pool ids only. No client ever reads the pool to use
a key from it.

**No service any more.** Once an account has no claim service (its
server's answer has no `#claim`, and the listed service the pool was for
is no longer listed, or answers without the feature; a timeout or an error
is no such answer), a device retracts its own pool items and those of the
device ids it had before (§1.2), a few at a time, once, and publishes
nothing meanwhile. It keeps the private halves as it keeps any published
one-time key's, so a session begun with a key taken earlier still opens.
When a service comes back, the device fills a fresh pool for it, with key
ids it never used.

**A server's claim** takes one item of the device's pool, retracts it and
answers it, one claim at a time per account; with the pool empty it
answers the fallback key (`fallback='1'`), with no such device
`<missing device/>`.

**A listed service's claim.** The service reads the pool with an ordinary
`pubsub` items request (the node is open) and, one claim at a time per
account:

1. picks an item of that device whose id is not in its record of keys
   handed out;
2. writes the id into that record, durably, **before** it answers;
3. answers the key (`fallback='0'`), and sends the account's bare JID

   ```xml
   <message type='headline' from='service.example.net' to='bob@example.net'>
     <claimed xmlns='https://ns.another.im/megolm/0'><key device='GEZDGNBVGY3TQOJQ' id='signed_curve25519:AAAAHg'/></claimed>
     <no-store xmlns='urn:xmpp:hints'/>
   </message>
   ```

With no item left that it has not handed out it answers the fallback key
of the device's item, read for that claim (`fallback='1'`); with no such
device `<missing device/>`.

For one account the read of the node, the pick, the write of the record
and its clean-up happen one after another, never interleaved: a claim
reads the node after the claim before it has written its record. The
service drops an id from its record only when a read of the node that
began after every claim that handed that id out, or could have picked it,
shows the item gone; the read of the claim in hand is such a read, and no
other is used. A service SHOULD keep an id in its record for a while after
its item was seen gone (a week, say, and bounded), and never hands out an
id that is in the record: a server that was killed may have lost the
retraction and show the item again. When an item whose id is in the record
is in the pool again, the service names it in its answer to the device's
question at connect, whether or not it was seen gone in between, so that
the device retracts the returned item a second time. A service that has
**no record** for an account (its first claim there, or its store was
lost) hands out nothing it finds: it records every item then in the pool
as handed out, names them all in `<claimed/>` and answers that claim with
the fallback key.

A service bounds what one asker takes: at most ten pool keys of one device
an hour for one claiming server (a Matrix server, or the whole domain of
an XMPP claimer of another server, where new accounts may cost nothing) or
for one bare JID of its own server, and a pool key at all only for a
claimer who shares a room or a direct chat with the account, where the
service can know that (a Matrix gateway can); every other claim is
answered with the fallback key, never an error.

The notice is of type `headline`, with `<no-store/>` beside it: a server
keeps no headline for an account that is offline, so a lost notice reaches
nobody late (the device's question at connect covers it), and it goes to
every online resource.

**The device.** It takes `<claimed/>` only in a message whose `from` is
its pinned claim service (never from a room, an occupant, another account
or a carbon of one), of any type but `error` and `groupchat` (a released
service may still send `normal`). For each key named with its own device
id it retracts the item and tops up. At every connect, where it counts its
pool, it asks the service

```xml
<iq type='get' to='service.example.net' id='p1'>
  <claimed xmlns='https://ns.another.im/megolm/0' device='GEZDGNBVGY3TQOJQ'/>
</iq>
```

and the result lists, as `<key id/>` children, the keys of that device the
service holds as handed out (asked by the account itself only; anyone else
gets `forbidden`); it retracts those too. This question makes the
service's record for the account when there is none (everything then in
the pool counts as handed out), so a device MUST ask it before it first
publishes a pool to a service, and after a change of the chosen service:
the record then starts empty and no first pool is wasted. A listed service
also stands down while the server's disco#items does not list it, and when
it stands down for another service it drops its records. Retracting an
item does not forget its private half: the device keeps it as it keeps any
published one-time key, until a pre-key message uses it. A device that
uses a one-time key from an inbound pre-key message retracts its item if
it is still there. It retracts pool items for one other reason only: when
its claim service changes and a listed service has had this pool, it
retracts all its own pool items before it publishes any key for the new
service (the old service may have handed some out with the notices lost,
and the new one, the server above all, knows nothing of that). It
remembers that a listed service has had the pool until the pool has been
replaced, so listed service, then none, then the server is covered too; a
device that never had a listed service keeps its pool. What remains: a
claim the server serves before the retraction arrives; and another device
of the account that is offline at the change, which retracts its own items
only when it next connects: until then the server may hand out a key of
that device which the old service already gave. (Retracting a removed
device's items together with its device item is not implemented; see
Status.)

**A claimer on XMPP** sends the iq above to the bare JID first. On
`service-unavailable` it looks for the account's listed claim service
(disco#items of the account's domain, the one the rule above names;
remembered per domain for a day at most) and, if there is one, sends it

```xml
<iq type='get' to='service.example.net' id='c2'>
  <claim xmlns='https://ns.another.im/megolm/0' jid='bob@example.net'><key device='GEZDGNBVGY3TQOJQ'/></claim>
</iq>
```

answered as above. Then §4.2, then §4.3. A claimer verifies the key's
signature under the device's Ed25519 key whoever answered, so a claim
service is trusted for availability only: it can waste keys or refuse
them, it cannot substitute one. It does learn who claims whose device, and
when: the same metadata the account's server sees of a server-side claim.

Any other server answers the bare-JID iq `service-unavailable` (RFC 6121
§8.5.2.1.1), and the claimer goes on.

### 4.2 The live claim (atomic, the device is online)

The same `<claim/>` as an iq to the device's **full JID**, when the
claimer knows one: a resource of the account whose device id by §1.2 is
`DEV` (from presence; by §1.2 only that device's resource has that id, so
the claim cannot be sent to another device of the account). The device answers with a
fresh one-time key it makes for that answer and never publishes (at most
ten a minute per asking bare JID, and at most two hundred keys in any 24
hours, twenty of them to one bare JID, that no message has used yet; over
that, and while keys of its own wait to be published, its fallback key,
`fallback='1'`). The claimer takes the answer only from the JID it asked,
and only while `DEV` is still §1.2's id for that JID and the Ed25519 key it
holds of the device (§2.1); otherwise it goes on to §4.3. It answers a claim for
itself only: a `<key/>` naming another device is answered `<missing
device/>` in the result, as §4.1 does, never an error.

### 4.3 The fallback key

Else the fallback key of the device's item (§2.1). This is what Matrix
does when a pool is empty: the first Olm message of several peers shares
one key until the device replaces it (§2.1), so those first messages lose
forward secrecy against a later theft of that one private key, for at most
a day after its replacement. Every later message of the session is under
the ratchet.

**Why this and not a claim service alone**: that would make first contact
with an offline device depend on one being installed, and the brief of
this protocol is that it works with none. Where there is one, the
server's own or a listed service that needs no privilege (§4.1), it is
also what answers the federation's `/keys/claim`; the fallback key carries
every other case, at the cost Matrix already accepts.

## 5. Rooms

A "room" is whatever shares one Megolm session per sender:

| Chat | Members | `room_id` in the plaintext |
|---|---|---|
| 1:1 with `P` | the two bare JIDs | `!` b64u(SHA-256("another.im megolm 0 dm" 0x00 lesser 0x00 greater)) `:` ace(domain of lesser) |
| XEP-0045 room `R` (members-only, non-anonymous) | the bare JIDs of its owner, admin and member lists | `!` b64u(SHA-256("another.im megolm 0 room" 0x00 R)) `:` ace(domain of R) |
| MUX channel `C` in Megolm mode (§5.2) | the same lists, which the service answers for who sees the channel | as a XEP-0045 room, of `C` |
| a chat at the pinned gateway `G` | `<room-info/>` (§10) | the Matrix room's own id |

(`b64u` is unpadded URL-safe base64; `lesser`/`greater` the two bare JIDs
in byte order.) A room that is anonymous or semi-anonymous, or open to
non-members, has no Megolm: nobody could name the devices to give the key
to. Its text stays as it is (plain, or XEP-0384 where that works).

### 5.1 Is this chat Megolm?

- A chat at the pinned gateway: when its room is encrypted (§10).
- A MUX channel: when its item `requires` this namespace (§5.2). Never
  the user's choice.
- A 1:1 chat or a XEP-0045 room: when the user turned it on
  (`matrix set_encrypted`), which needs every member to have at least one
  device (`matrix state` says `can_encrypt`, and the `reason` when not).
  The first Megolm event that opens in a chat that is neither Megolm nor
  OMEMO (plain) turns it on there too; one that does not open changes
  nothing (anyone can send a stanza). A Megolm event that opens in a chat
  whose OMEMO is on never switches it: it is read and shown, the chat
  stays OMEMO, and the device offers the switch to the user (who may take
  it with `matrix set_encrypted`). Otherwise whoever can send as a member
  (the member's server, anyone holding the member's password) could take
  a verified OMEMO chat out of OMEMO's trust with no word from the user.
  OMEMO stays the default end-to-end encryption between XMPP accounts;
  this document adds a second one and removes none.
- One chat has one mode. A chat turned to Megolm sends Megolm only: its
  OMEMO switch is off and is not offered back. An OMEMO message that
  still comes from a peer's device without Megolm is read.
- A chat once Megolm never goes plain, or back to OMEMO, on anyone's
  word: a send that cannot be encrypted fails, also on a device where
  Megolm is switched off or not built.

### 5.2 A MUX channel's mode (decision 5, and the service's side)

A MUX service's channels other than the lobby are members-only,
non-anonymous rooms that refuse a body without OMEMO. Megolm is a second
**channel mode**, chosen at creation and never changed, not a bypass of
that rule:

```xml
<channel xmlns='https://ns.another.im/mux/0' kind='text' …>
  <requires><feature var='https://ns.another.im/megolm/0'/></requires>
  <megolm xmlns='https://ns.another.im/megolm/0' rotation_period_ms='604800000' rotation_period_msgs='100'/>
</channel>
```

- In a channel that requires `https://ns.another.im/megolm/0` the service
  lets any member's session join and read (a client without this
  protocol sees the fallback bodies) and refuses (`not-acceptable` +
  `<not-encrypted xmlns='…megolm/0'/>`) a
  groupchat stanza that has a `<body/>` and no `<event
  xmlns='…megolm/0' type='m.room.encrypted'/>`, and one that carries an
  OMEMO `<encrypted/>`; in an OMEMO channel it keeps refusing a body
  without OMEMO, a Megolm `<event/>` included. One channel, one mode. The
  service parses nothing of the event.
- Everything else of the channel is as an OMEMO channel's: the member
  lists, the affiliation-change notices, the archive (the ciphertext, as
  it came), MUC/Sub wake-ups.
- `<megolm/>` carries the rotation periods (the defaults when absent).
  With a `jid` attribute the channel's live traffic is a room at the
  service's own gateway (the mirror of the retired
  `https://ns.another.im/mux-megolm/0`, for Matrix guests): `jid`, `room`,
  `alias` as there, under this namespace. Without it, which is the only
  form a service without a gateway offers, events are groupchat stanzas
  at `C` itself.
- **Legacy XMPP clients** (XEP-0045 with or without OMEMO, no Megolm):
  the lobby is theirs as before (in the clear, semi-anonymous) and so is
  every OMEMO channel, where a device of this protocol speaks OMEMO to
  them as it does today. A Megolm channel shows them its fallback body
  and the XEP-0380 hint; they cannot post there (the service refuses
  their plain or OMEMO body) and get no voice. A room that must keep
  legacy members talking uses OMEMO channels; one that wants Matrix
  guests or Megolm voice makes Megolm channels. Text only: there is no
  bridge of ciphertext between the two modes, and no member ever
  re-encrypts another's message.

## 6. Room events

```xml
<message type='groupchat' to='team.dev@mux.example.org' id='a1b2'>
  <body>Encrypted message</body>
  <encryption xmlns='urn:xmpp:eme:0' namespace='https://ns.another.im/megolm/0' name='Megolm'/>
  <event xmlns='https://ns.another.im/megolm/0' type='m.room.encrypted'>{"algorithm":"m.megolm.v1.aes-sha2","sender_key":"…","device_id":"…","session_id":"…","ciphertext":"…"}</event>
  <origin-id xmlns='urn:xmpp:sid:0' id='a1b2'/>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

`type='chat'` to the peer's bare JID in a 1:1 chat. The Megolm plaintext
is Matrix's `{"type", "content", "room_id"}`, the content what a Matrix
client writes for that type (`m.room.message` and its msgtypes,
`m.reaction`, `m.sticker`, `m.location`, edits by `m.replace`, replies by
`m.in_reply_to`), with `"net.process-one.xmpp-id"` the stanza's id.

- **The event id.** Outside a gateway no server names an event, so the
  event id is `$` followed by the stanza's origin-id, which the sender
  knows as it writes and every reader derives. A reader checks that the
  plaintext's `net.process-one.xmpp-id` is the stanza's origin-id (a
  relabelled stanza is refused), and relations name events by that id. At
  a gateway the id is the gateway's (`id` on the `<event/>`, and `<sent/>`
  to the sender), §10.
- **The sender** is the device whose Olm session brought the room key
  (the trusted-session rule); the event's own `sender_key` and `device_id`
  only pick among the bindings of one session id. The stanza's author —
  the 1:1 peer's bare JID, the occupant's real JID in a non-anonymous
  room, our own account for a carbon — must be the JID of that device's
  user, else the event is refused. `room_id` must be the chat's (§5).
- **Mentions.** Outside a gateway an event that names people carries
  Matrix's `m.mentions` (`user_ids`, and `room` for everybody) and beside it
  `"https://ns.another.im/megolm/0#mentions"`, an array of at most 64 objects
  `{"begin","end","uri","kind","jid","occupant_id","role"}`: the place in
  `body` (code points, `end` past the last), the `xmpp:` address, and what
  XEP-0513 says of a mention (`kind` `user`, `everyone` or `role`; a person
  by `occupant_id` or bare `jid`). An edit carries both inside
  `m.new_content`. A reader takes the array when it is there, leaving out
  each object that is no range of the body or names no `xmpp:` address, and
  `m.mentions` alone otherwise. Nothing of it stands outside the encryption
  but the sign of [hints-0.md](hints-0.md) that somebody is named.
- A Megolm index seen under another event id is a replay and dropped. An
  event whose key is not here is a placeholder row, opened in place when
  the key comes; `m.room_key_request` goes only to our own devices whose
  codes were compared (§8.4; until 1.5-rc3 to every verified one), and is
  answered only to one. The request of an own device not
  compared is answered `m.room_key.withheld` and kept (a thousand in all, a
  week long), and answered once its codes are compared, never before: one
  the user only marked as trusted gets the new lines' keys and no older. A
  device asks again when the codes of another of its account are compared, at
  its first start as a new version, and otherwise after ten minutes, twenty
  and so on, eight times, at most twenty requests a minute, for the newest
  messages first. An event from before the first index of the key
  held goes on waiting: a compared own device's `m.forwarded_room_key` of an
  earlier index is taken when its ratchet, advanced to the index held, is
  the one held, and changes nothing else of what is known of the session.
- **Retraction.** Outside a gateway: an `m.room.redaction` event inside
  Megolm, `{"type":"m.room.redaction","content":{"redacts":"$id"},"room_id"}`,
  applied only when its sender is the user who sent the event it names.
  The row is retracted with its content kept as a revision; nothing is
  deleted. A room's moderators use the room's own moderation (XEP-0425),
  which the service applies to the stanza it archived.
- **Files.** Matrix's `EncryptedFile` (AES-256-CTR, SHA-256 of the
  ciphertext, the key as a JWK) in the event's content. Outside a gateway
  its `url` is the `https:` URL of the ciphertext on the sender's XEP-0363
  service; at a gateway it is the `mxc:` the gateway mints (§10). The
  receiver fetches it under its usual rules for a share's host, checks the
  SHA-256 of the ciphertext before anything else and decrypts. (A row
  keeps it as `megolm+https://…#<iv, key, hash in hex>`, redacted from
  every log, as it keeps an mxc with its key.)
  A picture's thumbnail (`info.thumbnail_file`, or a plain
  `thumbnail_url` at a gateway) is fetched by the receiver's library
  itself, under the rules an automatic download of the file has, the size
  that counts being the thumbnail's own, at most 256 KiB; it is checked and
  decrypted as the file is, taken only as a PNG, JPEG or WebP picture by
  its bytes, and shown as the row's preview. Its url and key stay in the
  library. A larger thumbnail is not shown.

## 7. Sharing and rotating the room key (decision 4)

Before a send the device reads the members (§5), reads their items (§2.3),
makes sure of an Olm session with every device that has not had the
current outbound session (§4), and sends each `m.room_key` inside Olm in
`<to-device/>` stanzas, our own other devices included; a blocked device
gets `m.room_key.withheld` `m.blacklisted`, one with no usable key
`m.no_olm`. Then the event.

- **Verified users, as OMEMO.** Once the user verified a member (§8: the
  member's master key, or any device of theirs, by a SAS, a
  cross-signing chain, a bound OMEMO device the user verified, or by
  hand), that member's devices that are not verified get no room key:
  `m.room_key.withheld` `m.unverified`, and the user is told. A device
  verified later gets the session at its current index at the next send.
  Our own account counts as verified once another device of ours is
  (holding our own seeds is no decision of the user's). This is OMEMO's
  rule (XEP-0384's trust after a verification: nobody new is trusted on
  sight), so a device a member's server adds reads nothing until the user
  looks at it. Since 1.5 that holds too when the verified device is gone, its
  app installed anew for one, and a line that nobody else could read, as no
  device of such a member is trusted, is not sent: it fails, and the user is
  told to verify the member or trust a device. Taking the trust of the last
  trusted device back ends the rule.
- **A member whose identity changed** (§8.2, since 1.5): none of their
  devices gets the key, the ones verified before included, but one the user
  verified since the change: `m.unverified`, and the user is told. The other
  members' devices get it and read on. A line that nobody but such members
  could read is not sent at all: it fails, and the user is told why. The
  members with no device at all are no readers.
- **The events of a verification** are the one exception to both: in an
  encrypted chat, where a line would leave a device of that user out, they are
  sealed to all of that user's devices that are not blocked, or nobody could be
  verified from the chat, under an outbound session made for that verification
  alone, which no line ever goes under.
- **Who may have a session's key** is written down before the key goes out.
  A `<to-device/>` that comes back as an error has the key sent again and
  takes nobody off that list: a device on it that is to read no more
  (blocked, gone, its user's identity changed) ends the session.
- **What was read before this session is old** (since 1.5). A node's event is
  said once, to who is there, so the nodes read in an earlier session are read
  again before the first line of a new one (a resumed stream is no new one):
  all members of whom the user verified something, and of the others at most
  50 a line, the ones read longest ago first. The rule of an hour stands
  beside it. A line waits for the verified ones, and for one never read; for
  the others five seconds, and who has not answered by then is not waited for
  again for a minute.

- **No history for newcomers.** A device gets the session **at its
  current index**: it opens what is sent from then on and nothing sent
  before, whatever the room's archive hands it. There is no setting that
  shares earlier keys with another user. (A new device of *our own*
  account asks those of ours whose codes were compared, §6.)
- **Rotation.** A new outbound session is made when: a member is no
  longer a member (the affiliation change's notice, or a member list read
  again that lacks them); a device we shared it with is gone from its
  user's node; the user blocks a device that has it (or the OMEMO device
  it is bound to, §8.3); a member becomes verified and a device of theirs
  that is not has it, so nothing written after the verification is
  readable to that device; a verified member's master key is another one
  (§8.2); the session is
  `rotation_period_ms` old (7 days) or has sent `rotation_period_msgs`
  (100) events. So someone who left reads nothing sent after the device
  learned of it; what a sender wrote before its device saw the leave is
  readable to them, as in Matrix. A device that *comes* (a member's new
  device, a new member) rotates nothing: it gets the session as it stands.
- The member list is the one the room module keeps: read at the join and
  followed by every affiliation notice (XEP-0045 §9, status-less
  `<x xmlns='…muc#user'><item affiliation jid/>`). A room that does not
  say who its members are just now keeps the ones last known.

## 8. Trust: one flow

A device's trust is `verified`, `unverified` or `blocked`, and a chat
shows attention when a member has a device that is neither verified nor
blocked while the user has verified that member (such a device gets no
room key, §7). A device new on a verified user, our own account
included, is told to the user. Three things verify,
and they feed one decision, so the user never verifies the same person
twice:

### 8.1 SAS

`m.sas.v1` (seven emoji or three decimals; `hkdf-hmac-sha256.v2`),
to-device (§3) or, in a 1:1 chat, as room events. A finished SAS verifies
the device and, when the peer's master key was MACed, the user.
The start whose text both sides hash for the commitment is the event's
content without §6's `net.process-one.xmpp-id`, which is the stanza's
binding and no part of the verification.

### 8.2 Cross-signing

A user whose master key the account verified has every device that its
self-signing key signed verified. Since 1.4.0 the account's own seeds
travel between its devices whose codes were compared (§8.4; verified
ones until 1.5.0) in the sync store's secret tier (key
`matrix-secrets`), and the master keys we verified, with our
user-signing key's signatures, in its verified tier (one key
`matrix-verified/<mxid>` each, merged per user): [sync-0.md](sync-0.md)
§7.4. The public halves are §2.2's item.

A user whose node shows another master key than the one verified, on this
device or another of the account, has a **changed identity** (since 1.5;
Matrix's clients call it a verification violation): the account was made anew,
or somebody else has it. So has one of whom a device alone was verified (a SAS
without the master key, a comparison, by hand, a bound OMEMO device), when the
master key is another than at that time; a device's own verification counts
under that master key only, whether the device is still listed or not, and is
kept over its leaving and coming back. One who never had a master key cannot be
`changed`: once a device of theirs was verified, a new one gets no key until
it is verified too. A master key that is gone from a node is no change:
the one held stays. Where this device never saw one, and another of the
account verified one, the user is `changed`, and having none can be accepted
as another key is. §7 says what goes to them. It stays so until the user
verifies them again, or takes the new master key as it is: then they are as a
user never verified, by that key alone; yet another key is a change again. The
word is reckoned from the verified key on file, so it can be asked for at any
time, and that choice stays on the device it was made on. Our own account
is never `changed`: its seeds (below) say which key is its own.

Superseded in 1.4.0: before, the seeds were one sealed item
(`https://ns.another.im/sealed/1`) of the private node
`https://ns.another.im/matrix-secrets/0` and the verified users one of
`https://ns.another.im/matrix-verified/0` ([matrix-e2e-0.md](matrix-e2e-0.md)
describes both). A 1.4.0 device reads each once to move it into the store
(sync-0.md §7.5), then never reads, publishes or advertises them again,
and deletes each once moved. Since 1.5.0 no device of 1.3 is supported
beside an updated one: the node one puts back is deleted again, unread,
once a session, and its lists are merged in at their stamps when it
updates. A fresh 1.3 device finds no seeds there: on an account already
cross-signed it makes none and says cross-signing is unavailable;
resetting it there would give the account a new identity.

A device that finds the account cross-signed (§2.2's item is there) and
has no seeds waits for them: it never makes keys of its own unasked, which
would unverify the account for everyone who verified it. Nor does a device
that finds no cross-signing item while the secret tier's read failed or
its `matrix-secrets` entry is there but not readable here (sealed before
the device was verified, or signed by one of ours not verified here). When none came
in thirty seconds (no other device of the account, or none that has the
seeds and trusts this one) it tells its user so (`cross_signing`
`unavailable`); seeds that come later are taken as ever. New keys are
made only on the user's word (`reset_cross_signing`), and replace §2.2's
item: the account's users verify it again.

### 8.3 The OMEMO binding

A device that also has an OMEMO identity (XEP-0384) says so in its item,
both ways:

    sig    = XEdDSA( OMEMO identity key,
                     "another.im megolm omemo 0" 0x00 bareJID 0x00 device_id 0x00 ed25519 )
    ed-sig = Ed25519( device key,
                     "another.im megolm omemo 0" 0x00 bareJID 0x00 decimal(omemo device) 0x00 omemo identity )

(`ed25519` and `omemo identity` raw, 32 bytes; the identity in the
Curve25519 form OMEMO 0.3 publishes.) When both verify — `sig` under the
identity key the reader holds for that OMEMO device of that JID, `ed-sig`
under the item's Ed25519 key — the two are one device, and a trust
decision on either is a decision on both:

- an OMEMO device the user verified (a fingerprint compared, a QR, a
  device link) makes its Megolm device verified;
- a finished SAS, or a cross-signing chain, makes the bound OMEMO device
  verified; so does the user's word alone on a contact's device, never on
  a device of the reader's own account, which only a comparison makes
  trusted (since 1.4.0; omemo-trust-0.md §7);
- `blocked` crosses the same way; blind trust (OMEMO's "trust on first
  use") verifies nothing here.

So a bound pair has one trust word, reported on both views
(`MatrixDevice.bound`, `omemo_device`; `OmemoTrust.megolm_device`), and
every change of a device's trust is told (`matrix <DeviceTrust>`).

A binding that names an OMEMO device the reader does not know, or whose
signature fails, is ignored and logged; it never lowers a decision. It is
outside the signed Matrix JSON, so a gateway serves `<keys/>` untouched,
and a Matrix user is verified by SAS or cross-signing as Matrix has it.

### 8.4 Codes compared, and the user's word alone (since 1.5.0)

Trust given to another device of the reader's own account opens two doors:
the keys of what is written from then on, and the keys of what was written
before. The second opens only where codes were compared. That is a device
verified

- by a SAS (§8.1), or by the host's word that the user compared its Ed25519
  key, which names the key (`matrix trust` with `compared_key`; one that is
  not the device's changes nothing);
- by the chain of the account's own signing key (§8.2): the seeds of that
  key leave a device in the sync store's secret tier, sealed to the devices
  whose codes were compared alone (the backup's key goes with them);
- by its bound OMEMO device (§8.3), where the trust in that one is known to
  rest on a comparison (verify-0.md, a scanned code, a device link).

Not a device the user marked (`matrix trust` with `verified` alone, stored as
`manual`). It is trusted as before in everything else: it gets the room keys
of new lines, and its calls are its own. Its `m.room_key_request` is answered
`m.unauthorised` and kept (§6); it is asked for nothing, and what it forwards
is refused. A comparison made later, by any of the ways above, opens the door
and what was kept is answered.

Taking the trust back (`unverified`, or `blocked`) closes it: the signing
key's signature gives the device no trust any more, and a mark by hand after
that stays a mark, until the codes are compared anew. What the device was
given stays with it.

Rows written before 1.5.0: a SAS and the chain were stored as such and count;
`manual` counts as a mark, though the user may have compared the key before
he tapped, which nobody can tell. A device verified through its OMEMO device
counts once the binding is judged again (the next session), unless the OMEMO
trust may be a tap of before 1.4.0: its decision is no newer than the last
list of 1.3.10 this device took or wrote (`omemo.trust_sync_ts`), or none is
on record (1.3.10 was the first to keep one; nor is there one where only
another client's trust message, XEP-0450, trusted the device). The user
compares the codes of
such a device once more. What this cannot see: a tap of before 1.4.0 made on
another device and learnt by a store that never ran 1.3; and a device that,
trusted by such a tap, was given the seeds before 1.5.0 and signed itself (it
holds the key backup's key by the same way). Neither is taken from it.

## 9. Voice: a MUX voice channel as a MatrixRTC session

A voice channel in Megolm mode (§5.2, `kind='voice'`) is a MatrixRTC
session whose media runs through the service's LiveKit SFU, each
participant encrypting its frames under a key of its own (MSC4143's
`m.per_member`; the frame format and key policy of
[matrix-rtc-0.md](matrix-rtc-0.md), `tacky-livekit`).

- **Who is in the call** is the channel's occupancy, as the service
  publishes it (mux-voice-0): each item gives the participant's real full
  JID, hence its user id (§1.1) and device id (§1.2), which must be a
  device of that user's node (§2.1) — the strong rule of §2.1 applies: an
  occupant whose JID is not that device's is given no key.
- **The frame keys.** A participant sends its key to every other
  participant's device as `io.element.call.encryption_keys` (stable
  `m.rtc.encryption_key`) inside Olm, in `<to-device/>` (§3), content
  `{"room_id","media_key":{"index":N,"key":"BASE64"},"keys":{"index":N,"key":"BASE64"},
  "member":{"claimed_device_id","id","user_id","device_id"},"device_id","call_id":"","sent_ts"}`
  as Element Call writes it: `keys` the same object as `media_key` (an
  Element Call before `media_key` reads `keys` as that object), and
  `member.claimed_device_id` the sender's device, which Element Call
  requires. A reader takes `media_key`, else `keys` as an object or an
  array's first element; the key in standard or URL-safe base64, padded
  or not (Element Call writes padded standard base64, we write it
  unpadded); `room_id` is the channel's (§5). It makes a new key when a participant leaves (after the
  key policy's delay) and sends its current key to one who joins. A device
  not verified gets it, as the call says so (below); a blocked one does not,
  nor (since 1.5) one of a participant whose identity changed (§8.2) that the
  room key would be withheld from as well: that participant is to the key
  policy as one who left, so a change during the call makes a new key. A key is
  taken only from the Olm session of the device the occupancy names for
  that participant.
- **Authenticated** when every other participant's device is verified
  (§8): Olm authenticates each key to its device, so there is no call
  code to compare. With an unverified device the call runs and says so.
  The pairwise mode of mux-voice-0 §9.1, with its OMEMO binding
  ([mux-voice-omemo-0.md](mux-voice-omemo-0.md)), stays the mode of OMEMO
  channels.
- **Matrix participants** (Element Call), when the channel has a gateway
  room (`<megolm jid/>`): the gateway carries the room's `m.rtc.member`
  (MSC4143) and legacy `org.matrix.msc3401.call.member` events both ways
  and the same to-device keys; both generations are read and the one the
  room's other members use is written (matrix-rtc-0.md). A XEP-0045 or
  OMEMO-only client gets no voice.

## 10. A Matrix gateway (optional)

A server's gateway `G` (disco identity `gateway/matrix`, feature
`https://ns.another.im/megolm/0`) makes the server's users Matrix users
(§1.1) and Matrix users JIDs (`u%srv@G`, rooms `!id%srv@G`,
`#alias%srv@G`). It **translates** and nothing else:

| Matrix federation | XMPP |
|---|---|
| `/user/keys/query`, `/user/devices` for a local user | the user's node (§2), read through XEP-0356 (`pubsub`/`iq` permission); the JSON as published |
| `/user/keys/claim` for a local user | §4.1's claim service: the server's, or the gateway itself as the listed service |
| `m.device_list_update` EDU, outbound | a change of a local user's node |
| a remote user's devices and cross-signing keys | `pubsub` items of the node `…megolm/0` at `u%srv@G`, items shaped as §2 (no `<omemo/>`), and its `+notify` event on a remote `m.device_list_update` |
| `/user/keys/claim` for a remote device | §4.1's `<claim/>` to `u%srv@G` |
| `m.direct_to_device` EDU | `<to-device/>` (§3) between `u%srv@G` and the local bare JID, each content object unchanged |
| a PDU `m.room.encrypted` (and the forwarded plain set) | `<event/>` (§6) with `id room sender ts` set by the gateway; `<sent id event room/>` to the sender's devices |

The gateway signs federation requests with the server's key; it never
signs for a user and holds no device, one-time or cross-signing private
key. What rooms need of a homeserver stays as iqs to `G` or the chat,
under this namespace and otherwise as matrix-e2e/0 had them: `<room-info/>`,
`<encryption/>`, `<redact/>`, `<event-id/>`, `<media-id/>`,
`<media-fetch/>`, `<backup/>` (feature `…megolm/0#backup`), and the
legacy VoIP gate `…megolm/0#calls`. **Gone**: `<device/>`, `<keys-upload/>`,
`<signing-keys/>`, `<keys-query/>`, `<keys-claim/>`, `<to-device/>` as an
iq, `<resume/>` and the gateway's per-device queue with `<devices-changed/>`,
`<keys-count/>` and `<device-deleted/>` — PEP, §3 and §4 replace them, and
the gateway has no per-device state left, but for the ids of the pool keys
it handed out when it is an account's listed claim service (§4.1).

In a room of `G`, a member whose server name is the account's own domain is
that server's account: its keys are read, claimed and sent to at its own
bare JID (§2.3, §3, §4), not at `G`, which serves remote users alone. An
`m.room.encrypted` for `G` carries its content's `m.relates_to` beside the
ciphertext too, as Matrix has it (an edit's, a reply's, a reaction's with
its emoji); a relation that stands there alone is read as the content's,
the sealed one winning where both are. What stands in the clear is seen by
the gateway and the homeservers and not protected from them: they learn
which message an edit, a reply or a reaction belongs to and a reaction's
emoji, and where the sealed content names none they can set or change them.
An `m.replace` that stands in the clear alone is an edit only when the
sealed content has `m.new_content`; else the message is one of its own.

### 10.1 Which gateway

An account has one Matrix gateway, never two: the first one its server
lists in its disco#items (a roster transport that is one only when the
server lists none), pinned to the account when first chosen, so that what
comes from it is known as a gateway's before any disco answers at the next
start. Another domain that says it is one is not taken for one.

The gateway moves to another host when the account's server lists another
gateway and no more the pinned one, and the pinned one answers disco#info
as something else, or an error says there is no such server; an error that
may pass counts only when it is there again in a later session, and no
answer at all moves nothing. The pin is then the new one's, for good.
Kept are every message and key, whom and which devices the user verified
(all by user id), and the key backup's version and key. The chats at the
old address stay to be read and take nothing more; the same rooms go on in
the chats at the new one, encrypted as they were; nothing
of this protocol is asked of the old address again.

An
`<event/>` with gateway attributes (`id`, `room`), a `<sent/>` and a
`u%srv@…` mapping are honoured only for that domain; an event that names
an id or a room is never taken as one between XMPP accounts.

### 10.2 A client that does not write Megolm (since 1.5.0)

A client with Megolm off, or built without it, has to know which chats of
the gateway are encrypted all the same: the gateway refuses a body in the
clear there, and would have read it first.

- The gateway answers `<room-info/>` to any local member, whether or not the
  client announces this protocol or has a device; `encryption` is there when
  the room is encrypted. It refuses an unencrypted message into such a room
  with `not-acceptable` and `<not-encrypted xmlns='…megolm/0'/>`, from the
  chat's JID with the message's id, and passes `m.room.encryption` and
  `m.room.encrypted` on as `<event/>`s to every client.
- The client asks for the `<room-info/>` of a room as it joins, and of a
  one-to-one chat before the first thing it writes there in a session.
  Messages, files, corrections, reactions and retractions wait for the
  answer. `item-not-found` (no chat yet) and an answer without `encryption`
  let them go; an encrypted chat's fail, and so do those of a chat of which
  the answer is another error.
- Either event, or the refusal, says as well that the chat is encrypted.
  That is kept in the store and never taken back (§5.1). It is believed from
  the account's gateway alone (§10.1); while the account has none yet, the
  refusal counts only for a message this client sent to that JID.
- Such a client asks the gateway for nothing else: no node of keys, no
  claim, no backup.

## 11. From matrix-e2e/0

Not carried over (since 1.3.0-rc9). A device whose store holds a
matrix-e2e/0 device (a stored device id that is not §1.2's sixteen
characters) deletes all of it once: the Olm account, its Olm and Megolm
sessions, its trust decisions. It then starts as a new device (§1.2, §2):
peers see a new device to verify, and messages its old sessions would
have opened stay unreadable. The account's sealed lists (§8.2) are this
protocol's and stay.

The old namespace is neither spoken nor read: stored and archived stanzas
carrying `<event xmlns='https://ns.another.im/matrix-e2e/0'/>` stay
placeholders, and an old gateway's queue iqs are answered
`service-unavailable`, as any iq nothing here handles. A gateway of the old protocol and a device of the new one do not
interoperate: they are upgraded together (no deployment ran the old
gateway).

## 12. Not here

Key backup without a gateway (a homeserver function; `<backup/>` stays a
gateway feature, and a device puts up no session of a chat between XMPP
accounts and asks for none: their room ids (§5) say who writes to whom), sharing history with newcomers, Megolm in anonymous
rooms, read receipts inside Megolm, post-compromise security (MLS).
