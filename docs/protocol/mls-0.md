# MLS for a group chat's messages (`urn:tacky:mls:0`)

| | |
|---|---|
| **Namespace** | `urn:tacky:mls:0` (the `<mls/>`, `<envelope/>`, `<device/>` and `<kp/>` elements; the PEP node of the same name) |
| **Status** | Implemented as a first cut. features.md: 🟡 WIP (unit suites only; native builds only; not tried between two real devices) |
| **Since** | libtacky v1.3.0 |
| **Code** | `tacky/xmpp/modules/mls.tcl`, `tacky-mls` (the state, over OpenMLS), `ext/mls` (`tacky::mls`); hooks in `client.tcl` (`write`), `muc.tcl` (`OnGroupchatMessage`) and `message.tcl` (`Open`) |
| **Disco feature** | `urn:tacky:mls:0`, by a build that carries `tacky::mls` |
| **Depends on** | RFC 9420 (MLS), XEP-0045 (the room), XEP-0163 (the key packages), XEP-0384 OMEMO (the identity that vouches for a device's MLS key), XEP-0380 (the hint) |

## 1. Purpose and requirements

OMEMO wraps a message's key once for every device that reads it, so a
message to a room grows with the room: a few hundred devices bring one
message near the stanza size servers allow. MLS keeps one group secret
that every member derives; a message costs nothing per member.

This runs an MLS group beside an ordinary XEP-0045 room. Requirements: no
server support; the room's own order of messages is the only order used;
a member's MLS key is vouched for by the OMEMO identity the user already
trusts, so there is no second set of keys to verify; a client that does
not speak this sees, in place of each message, a line saying so.

It deliberately leaves such clients out: turned on for a room, its
messages are unreadable to a member without it. A host warns before it
turns it on.

## 2. Version history

- `:0` (v1.3.0): the only version. A first cut; section 5 lists what it
  lacks.

## 3. Wire format

The MLS messages are RFC 9420's, serialized as its `MLSMessage`, base64 in
XML. One ciphersuite: `MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519`, the
RFC's mandatory one. A room's group id is the room's bare JID.

### 3.1 Who a member is

A member's MLS credential is a basic credential whose identity is

```
<bare JID>/<OMEMO device id>/<base64 signature>
```

the signature made by that device's OMEMO identity key (XEdDSA, as its
bundle's) over

```
"urn:tacky:mls:0" 0x00 <bare JID> 0x00 <device id, decimal> 0x00 <MLS signature key, 32 bytes>
```

A reader checks it under the OMEMO identity it pinned for that device
(`mls.tcl:Bound`). A credential that does not check is not added to a
group, and a message from a member whose credential does not check is not
shown: the line for other clients stays.

### 3.2 Key packages

```xml
<item id='D'>
  <device xmlns='urn:tacky:mls:0' id='D'>
    <kp>B64 key package</kp>
  </device>
</item>
```

in the PEP node `urn:tacky:mls:0` of the account, access model `open`, one
item per device, ten key packages. Whoever adds the device takes the
first. A device publishes a fresh set after a welcome used one up.

### 3.3 In the room

```xml
<message to='room@conference.x' type='groupchat' id='m1'>
  <mls xmlns='urn:tacky:mls:0' type='application'>B64</mls>
  <body>This message is encrypted with MLS, which this app cannot read.</body>
  <encryption xmlns='urn:xmpp:eme:0' namespace='urn:tacky:mls:0' name='MLS'/>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

`type` is `application` or `commit`. An application message's plaintext is

```xml
<envelope xmlns='urn:tacky:mls:0'>...</envelope>
```

holding the children the message would have had in the clear, each naming
its namespace: the body, a correction, a reaction, a retraction, a reply.
What the server, the room or the archive must see stays beside the
ciphertext: `<origin-id/>`, `<stanza-id/>`, the hints, `<delay/>`,
`<addresses/>`, the room's own `<x/>`, a `<subject/>`. A message is sealed
when it has a `<body/>` or one of the children above; a chat state or a
read marker alone goes as it is.

The reader puts the envelope's children back into the stanza in place of
`<mls/>`, the `<body/>` beside it and the hint, and takes it from there as
it takes any message.

A `commit` carries no body and makes no message.

### 3.4 Welcome

```xml
<message to='member@x' type='chat'>
  <mls xmlns='urn:tacky:mls:0' type='welcome' room='room@conference.x'>B64</mls>
  <store xmlns='urn:xmpp:hints'/>
</message>
```

to the bare JID of each account a commit added a device of, once the room
has relayed that commit. Every device of the account tries it; the one
whose key package it was made for joins. The ratchet tree rides in the
welcome. A welcome for a room this device already shares a group in with
anyone else is not taken.

### 3.5 Order

The room relays every message to all in one order, and that order is the
only one used. A device sends its commit and keeps it pending; when the
room hands that same commit back, it applies it (and then sends the
welcome). If another device's commit for the epoch its own was made in is
relayed first, it drops its own, applies that one, and makes its change
again on the new epoch. What the user sends while a commit is pending, or
before the group exists, waits and goes out sealed afterwards.

### 3.6 Turning it on

`mls enable` for a room: the device looks up the room's members
(XEP-0045 owner, admin and member lists), reads each one's key packages,
makes the group if it holds none for the room, and adds every device whose
credential checks and that the group lacks. It looks again, at most once a
minute, as the room is spoken in, so a member's new device is added by
whoever speaks next.

## 4. Security considerations

- The server and the room see who sends, when, how much, and the group's
  epoch; not the content.
- A member is whoever the OMEMO identity vouches for. A device the user
  would not trust in OMEMO is added all the same if its signature checks
  under the key pinned for it: this cut reads the pin, not the trust state.
- Whoever is in the group can add anyone whose credential checks. The
  room's member list is where the adder looks, but nothing holds a
  malicious member to it.
- A member who leaves or is removed from the room stays in the group and
  goes on reading until somebody commits their removal, which this cut
  never does.
- A device that misses a commit can read nothing after it and has no way
  back in by itself.

## 5. What this cut lacks

- Removal of a member's devices when they leave or are removed.
- A way back in for a device that fell out of step (an external commit).
- A copy for members without MLS (OMEMO beside it), so a room where not
  everyone has it is split.
- Two devices turning it on for one room at the same moment make two
  groups; the second welcome is not taken, and the room is split until one
  side turns it off.
- Files: a share's metadata rides in the envelope, the file itself is
  uploaded as the chat's other settings say.
- A message stored from the room is not marked as MLS's
  (`Message.encryption`).
- The browser, Android, iOS and static builds: `tacky::mls` is built
  natively only (`make mls`), and is not one of protocols.mk's protocols.
- A group read back from the store opens again a message it opened before
  it was last saved.
- A message from a member whose OMEMO identity this device has not
  fetched yet when the message arrives is not opened, and not tried again
  once the identity is there.
- One-to-one chats.
