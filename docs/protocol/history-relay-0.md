# Messages asked of a verified device of the account (`urn:tacky:history-relay:0`)

| | |
|---|---|
| **Namespace** | `urn:tacky:history-relay:0` (the `<info/>`, `<request/>`, `<relay/>`, `<ask/>`, `<told/>`, `<msg/>` and `<missing/>` elements) |
| **Status** | Implemented. features.md: 🟡 WIP (unit suite only; not tried between two real devices) |
| **Since** | libtacky v1.3.0 |
| **Code** | `tacky/xmpp/modules/historyrelay.tcl`, `tacky/xmpp/modules/messagestore.tcl` (`transferLookup`, `unreadableList`, `adoptTransferred`) |
| **Disco feature** | `urn:tacky:history-relay:0` (historyrelay.tcl constructor, `caps addFeature`) |
| **Depends on** | XEP-0384 OMEMO (the identity keys and the user's verification of an own device), `urn:tacky:sealed:1` and `urn:tacky:drafts-keys:0` (the envelopes and the keys they are sealed to), XEP-0227 and `urn:tacky:pie:0` (a message's elements) |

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

This gives up forward secrecy for what is handed over, as a transfer does.

## 2. Version history

- `:0` (v1.3.0): the only version.

## 3. Wire format

Every stanza is an `<iq/>` between two full JIDs of one account. One whose
`from` is not another full JID of this account's bare JID is answered
`<forbidden/>`. The device that asks is the *asker*, the other the *holder*.

### 3.1 Which device

```xml
<iq type='get' from='a@x/new' to='a@x/old'><info xmlns='urn:tacky:history-relay:0'/></iq>
<iq type='result'><info xmlns='urn:tacky:history-relay:0' device='D'/></iq>
```

The asker needs the holder's OMEMO device id to seal to. It takes it on no
more than that: it seals only to a seal key that verifies under the
identity OMEMO pinned for `D`, only when the user verified `D`, and what
counts is the signature of the answer (3.3). A holder with no OMEMO
identity, or with the relay turned off, answers `<service-unavailable/>`.

### 3.2 Request

```xml
<iq type='set' from='a@x/new' to='a@x/old' id='1'>
  <request xmlns='urn:tacky:history-relay:0' id='R'>
    <sealed xmlns='urn:tacky:sealed:1' .../>
  </request>
</iq>
```

`R` is the asker's, 32 lowercase hex digits. The `<sealed/>` is sealed-1.md's
envelope under the context `{urn:tacky:history-relay:0, R}`, sealed to the
holder's seal key alone and signed by the asker's OMEMO identity. Its text:

```xml
<ask xmlns='urn:tacky:history-relay:0' id='R'>
  <msg chat='bob@x' id='STANZA-ID' origin='ORIGIN-ID' from='bob@x'/>
</ask>
```

at most 50 `<msg/>`: the chat as the asker's store names it, the stanza-id
the archive gave the message (XEP-0359), and for a message without one its
origin-id and sender.

The holder (`OnRequest`) answers `<forbidden/>`, saying nothing of why,
unless all of: the relay is on; the envelope is signed by a device of this
account under the key OMEMO pinned for it, and opens with this device's
seal key; the user verified that device here; the envelope's stamp is
within five minutes of now; `R` was not answered before; the text is an
`<ask/>` for `R` naming 1 to 50 messages. A device that asks more than 120
times, or for more than 5000 messages, in an hour is answered
`<resource-constraint/>`.

### 3.3 Answer

```xml
<iq type='result' from='a@x/old' to='a@x/new' id='1'>
  <relay xmlns='urn:tacky:history-relay:0' id='R'>
    <sealed xmlns='urn:tacky:sealed:1' .../>
  </relay>
</iq>
```

sealed under the same context to the asker's seal key alone, signed by the
holder's OMEMO identity. Its text:

```xml
<told xmlns='urn:tacky:history-relay:0' id='R'>
  <result xmlns='urn:xmpp:mam:2' id='...'>...</result>
  <missing chat='bob@x' id='STANZA-ID' origin='ORIGIN-ID'/>
</told>
```

A `<result/>` is the element a history transfer writes for a message
(history-transfer-0.md 3.3). The holder hands over a message it holds
readable whose `encryption` is `omemo`, that is no notice or call, was not
refused by the server and has not run out, and never one of a secret chat
(`messagestore transferLookup`); every other message asked for is
`<missing/>`. Once the results pass 128 KiB the rest of the request is left
out of both lists.

The asker (`OnRelay`) keeps an answer only from the JID it asked, for the
`R` it sent, signed by the device it asked under its pinned key, that the
user still verifies. It keeps only messages it asked for in this request,
as a transfer's rows are kept (history-transfer-0.md 3.5: in place of the
run, marked `transferred`, without the sending device's fingerprint, the
read mark moved no further than a transfer moves it).

### 3.4 When a device asks

After a catch-up stored something, and when the host says so
(`historyrelay ask`): for the messages its runs of unreadable messages
count and its placeholders, newest first, one request at a time, of one
device at a time among the account's devices online that advertise the
feature. A message asked of a device is not asked of that device again in
the session, whatever came of it; a device that refused, or gave no
answer to keep, is not asked again in the session.

## 4. Security considerations

- A verified device that is later taken over can ask for everything the
  account's other devices hold, and nobody sees a question. The hourly
  bound slows it; revoking the device's verification stops it. A host
  should make the setting (`history_relay`) easy to find.
- The envelopes are sealed to a device's long-lived seal key, so the
  requests and answers of a session can be read by whoever later takes
  that key and kept the stanzas. They are iq stanzas: a server does not
  archive them, but it can keep them.
- The server sees that a request was made and the sizes of both sides,
  from which the number of messages can be guessed.
- A refusal is the same for every cause, so a device that is not verified
  cannot tell whether the relay is off, its key unknown or its request
  malformed.
- The asker takes the content on the holder's word and marks it so
  (`transferred`). A holder cannot add messages nobody asked for.
- Reactions, read receipts, call logs and unencrypted messages are not
  handed over.
