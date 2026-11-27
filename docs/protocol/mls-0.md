# MLS for a group chat's messages (`https://ns.another.im/mls/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/mls/0` (the `<mls/>`, `<device/>` and `<kp/>` elements; the PEP node of the same name) |
| **Status** | Implemented, experimental: built only with `WITH_MLS=1` (off by default), native and Android builds. features.md: 🔵 MOSTLY (rig suite on Prosody 13 and ejabberd 26.09; not tried between two real devices) |
| **Since** | libtacky v1.3.0 |
| **Code** | `tacky/xmpp/modules/mls.tcl`, `tacky-mls` (the state, over OpenMLS 0.9), `ext/mls` (`tacky::mls`); hooks in `client.tcl` (`write`), `muc.tcl` (`OnGroupchatMessage`) and `message.tcl` (`Open`, after Matrix's and before OMEMO's) |
| **Disco feature** | `https://ns.another.im/mls/0`, by a build that carries `tacky::mls` |
| **Depends on** | RFC 9420 (MLS), XEP-0045 (the room), XEP-0163 (the key packages), XEP-0384 OMEMO (the identity that vouches for a device's MLS key, and its trust), XEP-0420 (the envelope), XEP-0380 (the hint), XEP-0334 (`<store/>`) |

## 1. Purpose and requirements

OMEMO wraps a message's key once for every device that reads it, so a
message to a room grows with the room: a few hundred devices bring one
message near the stanza size servers allow. MLS keeps one group secret
that every member derives; a message costs nothing per member.

This runs an MLS group beside an ordinary XEP-0045 room, members-only and
non-anonymous (OMEMO's precondition, XEP-0384 §5.7). Requirements: no
server support; the room's own order of messages is the only order used;
a member's MLS key is vouched for by the OMEMO identity the user already
pinned, and a device is in the group exactly when OMEMO would encrypt to
it, so there is no second set of keys to verify and no second trust
model; a client that does not speak this sees, in place of each message,
a line saying so.

A room is never split between MLS and the clear: turning it on is refused
while a member has no device that could be added (§3.8). A member who
joins later without MLS sees the line; a host warns before it turns it on.

## 2. Version history

- `:0` (v1.3.0): the only version, experimental. Section 5 lists what it
  lacks.

## 3. Wire format

The MLS messages are RFC 9420's, serialized as its `MLSMessage`, base64 in
XML (RFC 4648 §4, padded, with no whitespace or line breaks: a reader
refuses what does not decode strictly). One ciphersuite:
`MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519`, the RFC's mandatory one. A
room's group id is the room's bare JID. The ratchet tree rides in every
welcome (RFC 9420 §12.4.3.3). Every message of a group, the handshake
messages (commits, proposals) as well as application messages, is a
`PrivateMessage` (RFC 9420 §6.3; OpenMLS's pure-ciphertext wire-format
policy): the server sees its group id, epoch and content type, not the
key packages a commit adds or the leaves it removes. A `PublicMessage` is
not accepted.

### 3.1 Who a member is

A member's MLS credential is a basic credential whose identity is

```
<bare JID>/<OMEMO device id>/<base64 signature>
```

the signature made by that device's OMEMO identity key (XEdDSA, as its
bundle's) over

```
"https://ns.another.im/mls/0" 0x00 <bare JID> 0x00 <device id, decimal> 0x00 <MLS signature key, 32 bytes>
```

A reader checks it under the OMEMO identity it pinned for that device. A
credential that does not check is never added to a group, and a message
from a member whose credential does not check is not shown.

A device is **added** only when OMEMO would encrypt to it: trusted, or
undecided under blind trust while no device of that JID is verified
(`omemo Usable`). It is **removed** (by whoever speaks next, §3.6) once
OMEMO would not (untrusted, compromised after a key change), once it is
off its JID's OMEMO device list, once its JID has no affiliation in the
room (none, outcast), or once it said `leave`. A device off the list as
the speaker holds it is judged on that list read again first (at most
once in 10 minutes a device): a member that is no contact sends no
+notify, so the list held may be older than the device. A member who merely leaves
the room keeps the affiliation and stays in the group.

### 3.2 Key packages

In the PEP node `https://ns.another.im/mls/0` of the account, access model `open`
(room members are not necessarily contacts), `pubsub#persist_items`
true, `pubsub#max_items` max. One key package per item:

```xml
<item id='kp-7f3a19c0d2e45b68'>               <!-- 16 hex of the package's RFC 9420 reference -->
  <device xmlns='https://ns.another.im/mls/0' id='D'><kp>B64 KeyPackage (MLSMessage)</kp></device>
</item>
<item id='kp-last-D'>                         <!-- the last-resort package of device D -->
  <device xmlns='https://ns.another.im/mls/0' id='D' last='1'><kp>B64</kp></device>
</item>
```

A device keeps ten one-time items and one last-resort item (a key package
with RFC 9420's `last_resort` extension, RFC 9750; OpenMLS keeps its
private key after a welcome used it). An adder takes a **random**
one-time item of the device, and the last-resort item only when none is
left, and checks the package's credential (§3.1) for that JID and device
before adding it. The joiner, once its welcome opened, retracts the
one-time item the welcome used (it knows the package by the welcome's
references) and publishes another. The last-resort item is replaced
weekly; the replaced package's private key is kept a day more, so a
welcome made with it in flight still opens. A key package's lifetime is
OpenMLS's default, 84 days, and an expired one is no package; a one-time
item 42 days old (half of that) is retracted and replaced at the next
top-up, its private key kept a day more alike. A device tops its items up
when its session is ready and its OMEMO identity is, not on every
welcome, and checks its node on each session: an item it holds that the
node lacks (a publish that failed, an item the server evicted) is
published again, the same id, and an item of the device that it no
longer holds (a retract that failed) is retracted. A device of the
account taken off every OMEMO device list (a wipe, from any device of
the account) has all its items retracted from the node by the device
that wiped it, so an adder whose copy of the list is older finds none.

### 3.3 In the room

```xml
<message to='room@conference.x' type='groupchat' id='m1'>
  <mls xmlns='https://ns.another.im/mls/0' type='application'>B64</mls>
  <body>This message is encrypted with MLS, which this app cannot read.</body>
  <encryption xmlns='urn:xmpp:eme:0' namespace='https://ns.another.im/mls/0' name='MLS'/>
  <store xmlns='urn:xmpp:hints'/>
  <origin-id xmlns='urn:xmpp:sid:0' id='m1'/>
</message>
```

`type` is `application`, `commit` or a marker's (§3.5). It says what the
element holds for a client that does not open it; a reader goes by the
MLS message itself: a commit or a proposal (a handshake message) is the
group's business (§3.4) whatever `type` says, anything else an
application message. An application message's plaintext is a XEP-0420
envelope:

```xml
<envelope xmlns='urn:xmpp:sce:1'>
  <content>
    <body xmlns='jabber:client'>…</body>
    <replace xmlns='urn:xmpp:message-correct:0' id='…'/>
    <reactions xmlns='urn:xmpp:reactions:0' id='…'>…</reactions>
    <retract xmlns='urn:xmpp:message-retract:1' id='…'/>
    <reply xmlns='urn:xmpp:reply:0' …/><fallback xmlns='urn:xmpp:fallback:0' …/>
    <file-sharing xmlns='urn:xmpp:sfs:0'>…</file-sharing>
  </content>
  <time stamp='2026-11-17T10:00:00Z'/>
  <to jid='room@conference.x'/>
  <from jid='alice@x'/>
  <rpad>…</rpad>
</envelope>
```

`<content/>` holds the children the message would have had in the clear,
each naming its namespace. `<rpad/>` fills the serialized envelope to a
multiple of 256 bytes (RFC 9420 §15.1). `<from/>` is the sender's bare
JID, `<to/>` the room (XEP-0420 asks for it in a group chat), `<time/>`
advisory: the room's order and `<delay/>` give the time.

What the server, the room or the archive must see, and the signals with
no content of their own, stay beside the ciphertext: `<origin-id/>`,
`<stanza-id/>`, the hints, `<delay/>`, `<addresses/>`, `<occupant-id/>`,
the room's own `<x/>`, a `<subject/>`, XEP-0085 chat states, XEP-0333
markers, XEP-0184 receipts, XEP-0482 call signals, the fallback `<body/>`
and the XEP-0380 hint. A message is sealed when it has any child not on
that list, known to the sender or not (a bodiless live location, an
extension added later); a chat state or a marker alone goes as it is.

A reader opens the message, then takes its content only when three agree:
the envelope's `<from/>`, the credential's bare JID, and the real JID the
**room** names for the stanza's occupant (its presence live, the
occupant-id it vouches for in the archive; never the nick or anything the
occupant wrote). Otherwise the message is not shown and the reason is
logged. The reader puts the content back into the stanza in place of
`<mls/>`, the fallback body and the hint; of the outer children it keeps
only those listed above. A message opened once is not shown a second
time (the last 64 opened are kept by group, epoch and ciphertext hash,
across restarts). A reader that has not fetched the sender device's OMEMO
identity yet (it joined by a welcome and has not looked the members up,
or a commit of the same archive page added the device a moment ago)
fetches it and reads the message then: a live message is not shown
meanwhile, the archive's is kept as a sealed placeholder row (no row the
host sees, not counted) and read again in its turn once the identity is
here -- at the walk's end, or when the fetch ends. One whose identity is
not found is counted as below. A reader fetches the identities of its
group's leaves at a welcome and after each commit, and does not remove a
leaf for a credential it could not check yet (§3.6).

A device the room's group does not hold yet may be about to join it: it
has seen a commit of the room (perhaps the one that adds it) in the last
60 seconds, or a welcome to the room is on its way (waiting for the join,
for its signer's identity, or being looked over). The committer sends the
welcome and the messages it held in one go (§3.7), and a device added
while away finds the commit and what followed it in the room's archive
before it takes the welcome from its own, so such a device keeps the
room's application messages meanwhile -- a live one not shown, the
archive's as a sealed placeholder row -- at most 60 seconds each and 256
at once, and reads them once the welcome is taken: those of the epoch the
welcome brings, or later, open as any other; those of an earlier epoch
cannot, by design (MLS gives a joiner no key of an epoch before it), and
are counted as below. A welcome refused or not joined ends the wait for
what comes after it; what is kept when the wait ends unanswered is the
sender's line marked unreadable, as below. A device that holds a group
for the room which cannot open a message (of a later epoch, or the
group is a stale one) keeps it the same way while a welcome may be on
its way to it -- it said `rejoin` less than 2 minutes ago, or a welcome
to the room is waiting or being looked at -- and reads it in the group
the welcome brings; one whose wait ends is counted as below. What is
kept lives in the process: after a restart the room's archive hands it
over again, and a device that expected a welcome when it stopped (in the
10 minutes before) keeps it again for the full time. Past 256 kept at
once, the oldest by arrival (in whichever room) gives way first: its wait
ends at once and it is marked unreadable, the newest kept.

Our own message to a room MLS seals is stored marked `mls` as well, and
so is the row our correction of it changes; one that waited for the group and goes in the clear after all (`disable`
before the group was there) loses the mark, told by a `<Status>` with
`encryption` empty.

A file sent to a room MLS seals is always uploaded encrypted (XEP-0454,
AES-256-GCM), whatever `file_never_plain` says, and its share goes as
inside an OMEMO 2 envelope: the aesgcm:// url as the body, the XEP-0447
`<file-sharing/>` with its XEP-0448 `<encrypted/>` source (the key, the
iv, the https url), the thumbnail's XEP-0231 `<data/>` and the XEP-0428
fallback for `urn:xmpp:sfs:0`; no OOB and no SIMS. All of it is content,
so nothing of the url, the key, the file's hash or its picture stands
beside the ciphertext. An album goes one message per file; an encrypted
file forwarded in keeps its url and key (inside the envelope), never
uploaded again. A reader opens such a share from the message it opened
as from an OMEMO one. One that waited for the group and goes in the
clear after all drops the share and the thumbnail and goes as its
aesgcm:// body and OOB, as a file in a chat without encryption does. A
host that uploads itself asks `message upload_encrypt` (or
`upload_slot`'s `encrypt`), which say 1 for such a room.

A message this device cannot read is stored as the sender's line marked
`unreadable:https://ns.another.im/mls/0` when the device is in no group for the room;
when it is in the group but the message is of an epoch before it joined
(or more than 8 epochs back), it is counted in the chat's run of messages
this device could not read, so another device of the account can hand it
over (history relay).

Nothing is scheduled into a room MLS seals (schedule-0.md): a scheduler
sends the stanza it was handed, outside the group, so it would go in the
clear. Since 1.3.0 `schedule supported` says `mls` there and a send with
`at` is refused {SCHEDULE MLS}, as in a secret chat; what waits for a
scheduler in a room (or MUX channel) when MLS comes on there -- at its
`<Status>`, a sign-in's list or a submit about to go -- is cancelled at
the scheduler, or dropped before it reaches one, and the chat gets a
notice (`schedule_cancelled`, with `count`).

### 3.4 Commits and welcomes

A commit:

```xml
<message to='room@conference.x' type='groupchat' id='mls-…'>
  <mls xmlns='https://ns.another.im/mls/0' type='commit'>B64</mls>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

no body, no row. A commit removes leaves and adds devices (at most 32,
both by value, RFC 9420 §12.4.1, with the committer's path), or is empty
(its path alone, an update).

A welcome, once the room relayed the commit that added the devices:

```xml
<message to='member@x' type='chat'>
  <mls xmlns='https://ns.another.im/mls/0' type='welcome' room='room@conference.x'>B64</mls>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

to the bare JID of each account a commit added a device of, sent by the
device that made the commit. The room's members need not be contacts: a
client that drops messages from strangers lets a bare welcome (nothing
beside it but hints, ids and a delay) for a room it knows through, and
the rules below say whether it is taken. Every device of the account tries it; the
one whose key package it was made for joins and seals what it sends to
the room from then on.

Who may send one, and when one is taken. A device takes a welcome only
when all of these hold:

1. the `room` is one its client is in (or joining: a welcome from offline
   storage waits for the join);
2. the welcome's group (its GroupInfo's group id) is that room's bare
   JID; one naming another group is refused before anything changes;
3. the member whose signature the welcome's GroupInfo carries (its
   `signer` leaf, verified against the welcome's tree) has a credential
   that checks (§3.1), and its JID is the bare JID the welcome came from;
   while the OMEMO identity of the device it names is not fetched yet,
   the device fetches it and looks at the welcome again once the fetch
   ended (a fetch that finds nothing is made again a few times), and
   meanwhile makes no group of its own (§3.7, §3.8);
4. that JID has an affiliation in the room (its owner, admin or member
   list);
5. the device asked for one: it holds no group for the room; or it is
   making the room's group and its first commit is not applied yet (§3.7);
   or it said `rejoin` less than 2 minutes ago and the welcome carries its
   group on, for a later epoch: its signer is a leaf of the group the
   device holds, or the group the welcome would join holds a leaf of that
   group other than the device's own at the same leaf index (same
   credential and signature key: a device added after this one fell
   behind made it, and a group carried on keeps its members' leaves where
   they were; a fresh group of the signer's has the signer at leaf 0 and
   the devices it added after it).

A welcome that passes replaces a group of that id the device held; a group
shared with others is replaced in no other case. Looking at a welcome uses
nothing up: a one-time key package is spent only by the welcome taken.

### 3.5 Markers

Bodyless groupchat messages with `<store/>`, from the device that says
them, `device` its OMEMO device id:

```xml
<mls xmlns='https://ns.another.im/mls/0' type='hello' device='D'/>
<mls xmlns='https://ns.another.im/mls/0' type='rejoin' device='D'/>
<mls xmlns='https://ns.another.im/mls/0' type='leave' device='D'/>
```

- `hello`: a device that published key packages, is in a room whose
  messages carry `<mls/>` and holds no group for it, says it once, again
  after 2 minutes if no welcome came, then at most hourly, and at once
  when a member's welcome for it did not join (its key package used up).
  The next speaker adds it, if its JID has an affiliation and it passes
  §3.1, removing in the same commit a leaf of that device if one is left
  (a device that says hello holds no group, so that leaf is one whose
  welcome never opened). A hello said less than 2 minutes after a commit
  added its device is its seeing that commit before its welcome, and is
  not acted on; it says hello again if the welcome does not open. The
  time is the hello's own (the archive's stamp for the archive's copy,
  put on the device's clock by the server's offset from it, XEP-0202,
  where the device knows it), so a copy the archive hands over later (a
  page of history read back) is weighed as it was then. The first hello such a device says after the
  add is taken so too however late it arrives (a server that held it
  back, a stream resumed late): a device whose welcome did not open says
  hello again, and that one is acted on. A device taken out since that
  add (its `leave`, a member's removal) is no longer one it added: its
  hello is acted on at once. A hello is
  answered by the first commit that applies after it, whoever made it
  (its committer saw the same hellos, in the room's order), and a device
  that joins by a welcome takes the hellos it saw before as answered by
  the group it joined: neither acts on such a hello again, which would
  take a working member out. A hello that went unanswered is said again.
- `rejoin`: a device of the group that met a message of an epoch it never
  had (a lost commit) says it. The epoch a message states is read before
  anything is checked, so it alone is not enough: the message must not
  open, and the room must name its sender as an occupant whose JID is one
  of the group's leaves. A commit of the device's epoch that applies
  afterwards ends the wait for a welcome. The next speaker removes its old leaf and
  adds it with a fresh key package in one commit, and sends a welcome.
  A rejoin, like a hello, ends a `leave` the device said before, and is
  answered by the first commit that applies after it.
- `leave`: a device that turned MLS off for the room says it, then sends
  in the clear. The next speaker removes its leaf and does not add it back
  until it says `hello`.

A marker the archive hands over again that was said before a commit the
device applied since (or before the welcome it joined by) was answered by
it and is not acted on again: a `hello` or `rejoin` would take a working
member out, an old `leave` one that came back.

A reader takes the marker's JID from the room (as in §3.3), never from the
marker; `device` names a device of that JID only, so an occupant can steer
nothing but its own devices.

### 3.6 Whoever speaks next

Before a message is sealed the sending device reconciles the group with
the room: the room's member JIDs (its owner, admin and member lists) ×
each JID's devices' key packages × OMEMO's trust (§3.1) × the markers
seen → leaves to remove and devices to add. If there are either, it
commits them in one commit (at most 32 adds; the group holds at most 128
devices); it waits for the room to hand
the commit back, sends the welcomes, and goes on until nothing is left to
do; then it seals and sends the message. The members are looked up at
most once a minute, sooner after a marker or a change of membership. Any
member may commit anyone's removal (RFC 9420 §12.1.3), so nothing here
needs an admin; a device cannot commit its own removal, so `leave` is a
request.

Each device commits an empty commit (an update of its own leaf, for
post-compromise security) a day after its last commit, at a minute of the
day fixed for the room and the device; weekly in a group of more than 50
devices.

### 3.7 Order

The room relays every message to all in one order, and that order is the
only one used. A device sends its commit and keeps it pending; when the
room hands that same commit back, it applies it. If another device's
commit for the epoch its own was made in is relayed first and applies (a
valid commit: one of this group's, for this epoch, from a member, which
the device applies), that one counts: the device's own is dropped and its
change made again on the new epoch. A commit that does not apply drops
nothing: it may be anyone's garbage, and the device's own still comes
back and counts. The pending commit and the welcomes it owes are kept
across a restart, so the room's echo still counts and the welcomes go.
A commit the room does not hand back (lost on the way) is written again,
the same bytes, after 30 s, 1, 2, 4 and 8 minutes; then it is dropped
and its change made again. A commit is written only while the device is
in the room: one made or kept over a restart before the room answered
the join goes at the room's self-presence (status 110), the waits
counted from then, since the room bounces what an occupant-to-be sends
and the next copy would go a whole wait later, past the minute the new
device keeps what comes before its welcome (§3.3). What the user sends while a commit is
pending, or before the group exists, waits and goes out sealed
afterwards. Messages of up to
8 past epochs still open.

Two devices that make the room's group at once each send a first commit.
The device whose commit the room relays second meets, while its own first
commit is unmerged, a first-epoch commit it cannot apply. A valid commit
of the other group and garbage look the same to it (the other group is
closed to it), so it keeps its group, drops its first commit (whose
welcomes then never go) and says `hello`, holding what is sent. The other
group's next speaker adds it, and that welcome replaces its group (§3.4).
If no welcome comes within 2 minutes the commit was not the other group's,
and it sends its first commit again. Two groups never persist, and an
occupant's garbage delays an `enable` by 2 minutes but never ends it.

### 3.8 Turning it on

`mls enable` for a room looks up the members and their key packages, and
is refused, so the room is not split:

| Reason | When |
|---|---|
| `not_available` | no `tacky::mls` in the build, or no OMEMO identity yet |
| `not_private` | the room is not members-only and non-anonymous |
| `members_without_mls` | a member none of whose devices published a key package (the JIDs named) |
| `members_untrusted` | a member none of whose devices passes §3.1 (the JIDs named) |
| `too_many_devices` | more than 128 devices to add |

Then the device makes the group and adds the devices (§3.6), unless the
room may have one already: `enable` on a device that is out of a room's
existing group (it held one, turned MLS off, said `hello`, or saw the
room's `<mls/>` messages) says hello and waits, holding what is sent; it
makes the group only when no welcome came within 2 minutes, and not while
a welcome that came waits for its signer's OMEMO identity (§3.4). `enable`
on a device that said `leave` and still holds the group drops it first:
the others take its leaf out for the leave and add it back only after a
hello, so sealing with it would be a group of its own. A group made
beside the room's would be one nobody else takes: its commit is for an
epoch the others are past, and its welcome is one they did not ask for.
`disable` says `leave` and sends in the clear from then on (§3.5).

## 4. Security considerations

- **The server** sees who sends, when, how much, the epoch, the size of
  each welcome (and so roughly the group's size), and the key packages
  in the members' PEP nodes, which are public (not which of them a commit
  adds: commits are `PrivateMessage`s, §3). It cannot read content, forge a member's message
  (every message is signed by its leaf, and the leaf's credential by a
  pinned OMEMO identity), re-attribute one to another occupant (§3.3's
  check), or replay one (its keys are used up, and the replay list). It
  can drop or delay commits and welcomes: a device then falls out of step
  and says `rejoin`, or holds no group and says `hello`. It can make a
  device say `rejoin` by a message stating a later epoch; the welcome
  that device then takes must still come from a leaf of its group (§3.4).
- **Trust** is OMEMO's: a device the user declined, or one whose key
  changed, is removed at the next speak, and its messages until then are
  shown as from an untrusted device (`untrusted_sender`). Under blind trust
  a device the server adds to an account's list and that has a pinned key
  is added, as OMEMO would encrypt to it; verifying one device of a
  contact ends that.
- **A malicious member** (RFC 9420 §16.8 leaves membership policy to the
  application) can:
  - add a device of any JID whose credential checks. Refusing such a
    commit would fork the group, so a reader applies it, counts the device
    in `<Status> strangers`, writes a notice naming who added whom, and the
    next speaker removes it: the stranger reads the room between those two
    messages.
  - add a device whose credential does not check (a key package of their
    own making naming any JID, or a device whose OMEMO identity nobody
    pinned): a reader applies it the same way, counts it in `strangers`
    and writes a notice that names no JID for it, once the fetch of the
    device's OMEMO identity (§3.3) has ended without one that checks. A
    commit from such a leaf is told as made by "a member whose key does
    not check": the committer's credential is believed only when it
    checks.
  - remove anyone: the removed device says `hello` and is added back by
    the next speaker; persistent abuse is a moderation matter (an outcast
    is removed for good).
  - not impersonate another member (§3.3), nor poison an adder with a
    package of someone else's (each package's credential is checked for
    the JID and device whose item it is).
  - flood the room with markers or commits, as any member can flood a room.
  - make a device say `rejoin` by a message stating a later epoch, and
    then, being a leaf of its group, send it a welcome to a group of their
    own that it takes (§3.4): the device seals to that group until the
    next legitimate speaker removes and re-adds it. A member reads the
    room anyway; the others see the fallback line meanwhile.
  - not make a device take a welcome while it holds a group shared with
    others and did not say `rejoin`, nor for a room the welcome does not
    name (§3.4).
- **Forward secrecy** per message is the secret tree's (RFC 9420 §9),
  except for the keys of the last 8 epochs kept for messages that crossed
  a commit, and what the store holds in clear (the rows). A last-resort
  key package reused across welcomes weakens the forward secrecy of those
  welcomes' joiner secrets until the joiner's first update.
- **Post-compromise security**: the group heals from a compromised device
  when its leaf is updated (the daily update) or removed (a trust change,
  at the next speak).
- A former member reads until the next speak after its affiliation went.
- Handing MLS rows to another device of the account (history transfer or
  relay) gives up forward secrecy for those rows, as for OMEMO's.

## 5. What this cut lacks

- The browser and iOS builds (and the Windows archive): `tacky::mls` is
  built for native and Android only, and only with `WITH_MLS=1`.
- External commits (RFC 9420 §12.4.3.2) and GroupInfo publication: a
  device out of step waits for the next speaker instead.
- A device that joined by a welcome and has not spoken yet has not looked
  the room's members up: a stranger (whose credential checks) a member
  adds is applied there with no notice and not counted in `strangers`
  until it speaks. No notice names
  the member who removed this device.
- A message to a room MLS is on for waits while the device holds no group
  (until a welcome, or `disable`), with no event saying so and no time
  limit.
- A message kept for a welcome (§3.3) that is taken more than 60 seconds
  after the message came stays the sender's line marked unreadable: the
  welcome does not open it again, nor does a restart (the archive's copy
  is no longer kept), nor the history relay (which hands over only
  messages of an epoch before the device joined). The ciphertext is not
  kept past the wait. A member's message of the welcome's epoch said in
  that minute is lost on the new device so.
- An `enable` that waited 2 minutes for a welcome in vain makes a group
  (§3.8) even when the room's group exists and its members were only
  silent; the two meet again when one of them speaks (`rejoin`, §3.5).
- An owner's room-wide off: `disable` is per device.
- One-to-one chats.
