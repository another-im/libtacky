# Messages asked of a verified device of the account (`https://ns.another.im/history-relay/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/history-relay/0` (the `<info/>`, `<request/>`, `<relay/>`, `<ask/>`, `<told/>`, `<msg/>` and `<missing/>` elements) |
| **Status** | Implemented. features.md: 🔵 MOSTLY (unit suite and the two-device rig; not tried between two real devices with a person at each) |
| **Since** | libtacky v1.3.0 |
| **Code** | `tacky/xmpp/modules/historyrelay.tcl`, `tacky/xmpp/modules/messagestore.tcl` (`transferLookup`, `unreadableList`, `adoptTransferred`) |
| **Disco feature** | `https://ns.another.im/history-relay/0` (historyrelay.tcl constructor, `caps addFeature`) |
| **Depends on** | XEP-0384 OMEMO (the identity keys and the user's verification of an own device), `https://ns.another.im/sealed/1` and `https://ns.another.im/drafts-keys/0` (the envelopes and the keys they are sealed to), XEP-0420 (its `<rpad/>` element), XEP-0227 and `https://ns.another.im/pie/0` (a message's elements) |

## 1. Purpose and requirements

A device holds messages it cannot read: sent before it had a key, or not
encrypted for it. Another device of the account read them. history-transfer-0
hands such a device everything at once, on the word of two people at two
screens. This is its other half: once the user has verified a device of
theirs, that device is answered when it asks for messages by their ids, and
nobody is asked anything.

Requirements: only a device the user verified is told anything, and only a
device the user verified is believed; an unverified device learns nothing
from a refusal; the server learns neither which messages are asked for nor
their content; a secret chat (OTR, MTProto) is never handed over; a device
answers a bounded amount.

"Verified" is OMEMO's verification of an own device by the user (`omemo
trust`, the device-link of omemo-link-0), not blind trust: a device the
server adds to the account is trusted blindly and must be told nothing.
The emoji of a history transfer verify nothing and do not count.

The answer is sealed to a key the asker draws for that request alone and
forgets when it ends, so an answer somebody kept cannot be opened later
(section 4).

## 2. Version history

- `:0` (v1.3.0): the only version.

## 3. Wire format

Every stanza is an `<iq/>` between two full JIDs of one account. One whose
`from` is not another full JID of this account's bare JID is answered
`<forbidden/>`. The device that asks is the *asker*, the other the *holder*.

### 3.1 Which device

```xml
<iq type='get' from='a@x/new' to='a@x/old'><info xmlns='https://ns.another.im/history-relay/0'/></iq>
<iq type='result'><info xmlns='https://ns.another.im/history-relay/0' device='D'/></iq>
```

The asker needs the holder's OMEMO device id to seal to. It takes it on no
more than that: it seals only to a seal key that verifies under the
identity OMEMO pinned for `D`, only when the user verified `D`, and what
counts is the signature of the answer (3.3). A holder with no OMEMO
identity, or with the relay turned off, answers `<service-unavailable/>`.
The disco feature is advertised whatever the setting: it says the build
speaks this, the `<info/>` answer says the relay is on there, so a device
that turns it on or off needs no new presence. history-transfer-0.md asks
the same question under its own namespace.

### 3.2 Request

```xml
<iq type='set' from='a@x/new' to='a@x/old' id='1'>
  <request xmlns='https://ns.another.im/history-relay/0' id='R'>
    <sealed xmlns='https://ns.another.im/sealed/1' .../>
  </request>
</iq>
```

`R` is the asker's, 32 lowercase hex digits. The `<sealed/>` is sealed-1.md's
envelope under the context `{https://ns.another.im/history-relay/0, R}`, sealed to the
holder's seal key alone and signed by the asker's OMEMO identity. Its text:

```xml
<ask xmlns='https://ns.another.im/history-relay/0' id='R' key='B64'>
  <msg chat='bob@x' id='STANZA-ID' origin='ORIGIN-ID' from='bob@x'/>
  <rpad xmlns='urn:xmpp:sce:1'>...</rpad>
</ask>
```

at most 50 `<msg/>`: the chat as the asker's store names it, the stanza-id
the archive gave the message (XEP-0359), and for a message without one its
origin-id and sender.

`key` is a fresh X25519 public key (32 bytes, base64) the asker draws for
this request alone; the answer is sealed to it (3.3). It is inside the
sealed and signed text, so the server cannot replace it.

`<rpad/>` is XEP-0420's random padding element, the text's last child: the
asker pads the text with random letters to the next multiple of 1024 bytes
(UTF-8). A reader drops it. It is defined for the SCE envelope; here it pads
this envelope's text the same way, named by its namespace.

The holder (`OnRequest`) answers `<forbidden/>`, saying nothing of why,
unless all of: the relay is on; the envelope is signed by a device of this
account under the key OMEMO pinned for it, and opens with this device's
seal key; the user verified that device here; the envelope's stamp is
within five minutes of now; `R` was not answered before; the text is an
`<ask/>` for `R` whose `key` decodes to 32 bytes, naming 1 to 50 messages.
A device that asks more than 120 times, or for more than 2000 messages, in
an hour is answered `<resource-constraint/>`.

### 3.3 Answer

```xml
<iq type='result' from='a@x/old' to='a@x/new' id='1'>
  <relay xmlns='https://ns.another.im/history-relay/0' id='R'>
    <sealed xmlns='https://ns.another.im/sealed/1' .../>
  </relay>
</iq>
```

sealed under the same context to the request's `key` alone, signed by the
holder's OMEMO identity: the envelope has one `<key/>`, whose `rid` is the
asker's device id (so a sealed-1 reader finds its entry) and which is
`box_seal` of the payload key to `key` (sealed-1.md 3.1, any X25519 key
works). The asker opens it with the secret it kept for `R` and forgets the
secret when the request ends, answered or not. Its text:

```xml
<told xmlns='https://ns.another.im/history-relay/0' id='R'>
  <result xmlns='urn:xmpp:mam:2' id='...'>...</result>
  <missing chat='bob@x' id='STANZA-ID' origin='ORIGIN-ID'/>
  <rpad xmlns='urn:xmpp:sce:1'>...</rpad>
</told>
```

padded as the request is, to the next multiple of 16 KiB.

A `<result/>` is the element a history transfer writes for a message
(history-transfer-0.md 3.3). The holder hands over a message it holds
readable whose `encryption` is `omemo` or `mls`, that is no notice or
call, was not refused by the server and has not run out, and never one of
a secret chat (`messagestore transferLookup`); every other message asked
for is `<missing/>`. A message is found by its stanza-id, else by its
origin-id and sender, and a message of the holder's own that has no
stanza-id yet (its own send, before a catch-up gave it one) is found so
even when the asker gave a stanza-id; the asker matches such a result,
which carries no stanza-id, to what it asked by chat and origin-id, and
keeps it under the stanza-id it asked by. The holder hands on a message another device of the account
handed it (by a transfer or by this relay): nothing in the record says it
was second hand, and the asker marks it with this holder alone. A result
that would take the text past 128 KiB before the pad is left out, with the
rest of the request, of both lists (the first always goes); they are asked
for again.

The asker (`OnRelay`) keeps an answer only from the JID it asked, for the
`R` it sent, signed by the device it asked under its pinned key, that the
user still verifies. It keeps only messages it asked for in this request,
as a transfer's rows are kept (history-transfer-0.md 3.5: in place of the
run, `transferred_from` set to the holder's device id, without the sending
device's fingerprint, the read mark moved no further than a transfer moves
it), and tells each chat as a transfer does (message `<CatchupDone>` with
the count kept there; one it tells itself starts no asking).

### 3.4 When a device asks, and whom

What: the messages its runs of unreadable messages count, then its
placeholders, newest first, 50 at a time; never one of a secret chat, nor
one from a sender a room did not name (no device of the account could have
read those).

Whom: the account's devices online that advertise the feature and that the
user verified here. A device does not know which OMEMO device a resource is
before its `<info/>` answer; it asks no `<info/>` at all while it holds no
own device verified, does not ask a resource again whose device it learned
is not verified, and asks a resource not known yet only while a verified
device of its own is matched to no resource online that it may ask now (a
resource it lets be matches nothing). A resource whose answer to the request
fails the checks above is forgotten: it is asked which device it is again,
and a resource that only claimed a verified device keeps nobody out.
Present devices first
(away, xa and dnd after), then the one whose OMEMO messages were read here
last. One device at a time, one request at a time, 500 ms between two.

When: 10 s after a session starts (a device that still holds messages it
cannot read asks though nothing new came; first its runs are settled where
an earlier build left them, history-transfer-0.md 3.5), and 10 s after the last catch-up
that stored something (a catch-up of many chats tells many); when an own device that speaks this comes online; when
the user verifies an own device; when the host says so (`historyrelay
ask`); once when a history transfer on this device ends. Never while a
history transfer is under way here (it would fetch twice); what the
transfer did not bring is asked of the others when it ends. While there is
something to ask for and no device to ask (right after a sign-in the other
devices' presence and caps are often not in yet, or the ones there are
deaf), it looks again every 15 s, 20 times in a row at most, counted from
the last of the above or the last request.

A message a device answered, with a `<result/>` or a `<missing/>`, is not
asked of that device again in the session, nor one asked in a request that
was refused or answered nothing usable; one asked in a request that was not
answered in time, and one the answer left out of both lists (3.3) is asked for again in a
later request. An answer that names nothing it was asked counts as one
that gave nothing to keep. A device that refused or gave nothing to keep
is not asked for 10 minutes; one that did not answer within 30 s (the
`<info/>` or the request: an answer can wait that long behind a large one
on a shaped stream) for a minute; one that answered
`<resource-constraint/>` for an hour. A
device asleep answers nothing (servers push for messages with a body, not
for iqs): it is found so cheaply and asked again later, and nothing wakes
it.

## 4. Security considerations

- A verified device that is later taken over can ask for everything the
  account's other devices hold, and nobody sees a question. The hourly
  bound slows it; revoking the device's verification stops it. A host
  should make the setting (`history_relay`) easy to find.
- The answer, which carries the bodies, is sealed to the request's one-time
  key, whose secret the asker forgets when the request ends: an answer
  somebody kept is dead after that, even to whoever later takes a device's
  long-lived keys. The request is sealed to the holder's long-lived seal
  key; it names chats and stanza-ids, which the account's server archives
  anyway. The iq stanzas are not archived, but a server can keep them.
- The server sees that a request was made, when, and the sizes of both
  sides in steps of 1 KiB and 16 KiB, not the number of messages.
- A refusal is the same for every cause, so a device that is not verified
  cannot tell whether the relay is off, its key unknown or its request
  malformed.
- The asker takes the content on the holder's word and marks it so
  (`transferred_from`). A holder cannot add messages nobody asked for: a
  device taken over can plant a message only where the asker has a
  placeholder for it, within the hourly bound.
- Reactions, read receipts, call logs and unencrypted messages are not
  handed over.

## Members of an MLS channel (since libtacky 1.3.0-beta7)

A MUX text channel with MLS (`https://ns.another.im/mls/1`, the channel's
`requires`) gives a device only what came since it joined (`history
since-join`). Where the channel's `history-from-members` is 1 its members'
devices may fill each other in, by this protocol between two accounts:

- The asker asks a device of another account that is a **vouched member**
  of the channel's MLS group (its credential checks under its OMEMO
  identity, mls-1 §8) and that the user **verified** (OMEMO's verification
  of that contact's device), online (its presence) and listing this
  namespace in its caps.
- `<info xmlns='https://ns.another.im/history-relay/0' channel='CHANNEL'/>`
  (get). The asked device answers only a JID with a vouched device in that
  channel's group, for a channel whose `history-from-members` is 1 here:
  `<info device='D' key='B64'/>`, `key` a one-time X25519 key it drew for
  this asker (the asker has no seal key of another account's to seal to);
  it is forgotten once a request used it, or after five minutes.
- `<request id='R' channel='CHANNEL'><sealed/></request>` (set): the `<ask/>`
  as above, sealed to that one-time key and signed by the asker's OMEMO
  identity. The asked device answers only when the signing device is one it
  verified and a vouched member of the channel's group now, and only with
  messages of that channel's chat (`CHANNEL?join`); anything else asked is
  `<missing/>`. The answer is sealed to the request's own one-time key, as
  between one's own devices. Limits per asking device as above.
- What the asker keeps is marked handed over (`transferred_from` the
  holder's device id); historyrelay `<Relayed>` names the holder's `jid`.
