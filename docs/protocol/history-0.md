# The archive of one's own devices (`https://ns.another.im/history/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/history/0` (the `<info/>`, `<query/>`, `<page/>`, `<ask/>`, `<msg/>`, `<chats/>`, `<told/>`, `<gz/>`, `<answer/>`, `<chat/>`, `<missing/>`, `<pending/>` and `<ready/>` elements) |
| **Status** | Implemented. features.md: 🔵 MOSTLY (unit suite and the two-device rig on ejabberd and Prosody; not tried between two real devices) |
| **Since** | libtacky v1.3.0 |
| **Code** | `tacky/xmpp/modules/history.tcl`, `tacky/xmpp/modules/messagestore.tcl` (`transferQuery`, `transferChats`, `transferLookup`, `unreadableList`, `adoptTransferred`) |
| **Disco feature** | `https://ns.another.im/history/0` (history.tcl constructor, `caps addFeature`) |
| **Depends on** | XEP-0384 OMEMO (the identity keys and the user's verification of an own device), XEP-0313 and XEP-0059 (the query, its form and its paging), `https://ns.another.im/sealed/1` and `https://ns.another.im/drafts-keys/0` (the envelopes and the keys they are sealed to), XEP-0420 (its `<rpad/>` element), XEP-0227 and `https://ns.another.im/pie/0` (a message's elements) |
| **Replaces** | `https://ns.another.im/history-transfer/0` and `https://ns.another.im/history-relay/0` (section 6) |

## 1. Purpose and requirements

The server's archive (XEP-0313) hands a device every message, and OMEMO
opens only those encrypted to it: what was sent before the device had a
key, or to a device list it was not on, stays closed. Another device of
the account read those messages and keeps them in clear in its store. So
every device is an archive too, and this protocol asks it the way the
server's is asked: a XEP-0313 query, by chat, by time, by ids, in pages.
The device that asks is the *asker*, the one that answers the *holder*.

Requirements:

- The gate is the trust of an own device, needed on both sides. In this
  document a *verified* own device is one whose OMEMO row is `trusted`,
  under the key it holds now (`pte_seal.tcl:OwnDeviceVerified`): for the
  account's own devices "trusted" and "verified" are one thing (the
  owner's ruling of 2026-12-12). From 1.4.0 only a comparison makes an
  own device trusted: the interactive verification (verify-0.md: the
  emoji, the fingerprints or its code), a scanned trust URI, the device
  link of omemo-link-0, or such a verification synced from an own device
  that itself counts (omemo-trust-0.md, non-blind entries; XEP-0450 trust
  messages); the host's `omemo trust -state trusted` and `omemo
  accept_identity` refuse an own device (`OWN_VERIFY`). An own device
  trusted before 1.4.0 by a bare tap (blind or not) keeps counting
  (section 5).
  The blind-trust *setting* does not count: a device the server adds to
  the account, which OMEMO encrypts to while it is undecided, must be
  told nothing and believed in nothing until the user decides.
- No code is compared and nobody is asked, on either device: verified
  both ways is the permission (since 1.4.0; before, the holder's user was
  asked once for each device too, section 3.4). The one way to stop a
  verified device is to take its verification back; the setting
  `history_sync` "0" turns the protocol off for the account.
- An unverified device learns nothing from a refusal.
- The server learns neither keys nor content nor which messages are asked
  for.
- A secret chat (OTR, MTProto) is never handed over.
- A holder does a bounded amount of work per answer and per hour.
- A holder that is away answers when it is back, with nothing kept on the
  server meanwhile.

This gives up forward secrecy for what is handed over, and for nothing
else: that is the feature. A page is sealed to a key the asker draws for
that one query and forgets, so a page somebody kept cannot be opened
later (section 5).

## 2. Version history

- `:0` (v1.3.0): the only version. It takes the place of
  history-transfer/0 and history-relay/0, which shipped in release
  candidates of 1.3.0 only.
- v1.4.0, same namespace: `<chats all='true'/>` lists every chat, the
  ones nothing is handed of counted 0 (section 3.2).
- v1.4.0, same namespace: the holder no longer asks its user. A query
  from a verified device is answered; `<pending/>` and `<ready/>` are
  sent no more and read as before (section 3.4). An own device counts
  when it is trusted, which from 1.4.0 only a comparison makes it; one
  trusted before by a bare tap still counts (sections 1, 5).

## 3. Wire format

Every stanza is an `<iq/>` between two full JIDs of one account. One whose
`from` is not another full JID of this account's bare JID is answered
`<forbidden/>`.

### 3.1 Which device

```xml
<iq type='get' from='a@x/new' to='a@x/old'><info xmlns='https://ns.another.im/history/0'/></iq>
<iq type='result'><info xmlns='https://ns.another.im/history/0' device='D'/></iq>
```

The asker needs the holder's OMEMO device id to seal to, and takes it on
no more than that: it seals only to a seal key that verifies under the
identity OMEMO pinned for `D`, only when the user verified `D`, and what
counts is the signature of the answer. A holder with no OMEMO identity, or
with the setting off, answers `<service-unavailable/>`. The disco feature
says the build speaks this; the `<info/>` answer says it is on.

### 3.2 The query

```xml
<iq type='set' from='a@x/new' to='a@x/old' id='1'>
  <query xmlns='https://ns.another.im/history/0' id='Q'>
    <sealed xmlns='https://ns.another.im/sealed/1' .../>
  </query>
</iq>
```

`Q` is the asker's, 32 lowercase hex digits. The `<sealed/>` is
sealed-1.md's envelope under the context `{https://ns.another.im/history/0, Q}`,
sealed to the holder's seal key alone and signed by the asker's OMEMO
identity. Its text is an `<ask/>` with one of three questions in it:

```xml
<ask xmlns='https://ns.another.im/history/0' id='Q' key='B64'>
  <!-- a range of one chat: a XEP-0313 query -->
  <query xmlns='urn:xmpp:mam:2' queryid='Q'>
    <x xmlns='jabber:x:data' type='submit'>
      <field var='FORM_TYPE' type='hidden'><value>urn:xmpp:mam:2</value></field>
      <field var='with'><value>bob@x</value></field>
      <field var='start'><value>2026-01-01T00:00:00Z</value></field>
      <field var='end'><value>2026-11-29T10:00:00Z</value></field>
    </x>
    <set xmlns='http://jabber.org/protocol/rsm'><max>250</max><before>CURSOR</before></set>
  </query>
  <!-- or messages by their ids, of any chats -->
  <msg chat='bob@x' id='STANZA-ID' origin='ORIGIN-ID' from='bob@x'/>
  <!-- or the chats the holder has something of -->
  <chats end='2026-11-29T10:00:00Z' after='CURSOR' max='500' all='true'/>
  <rpad xmlns='urn:xmpp:sce:1'>...</rpad>
</ask>
```

`key` is a fresh X25519 public key (32 bytes, base64) the asker draws for
this query alone; the page is sealed to it. It is inside the sealed and
signed text, so the server cannot replace it. `<rpad/>` is XEP-0420's
padding, the text's last child: random letters up to the next multiple of
1024 bytes.

**A range.** The `<query/>` is XEP-0313's, read as section 4 of that XEP
reads it, with these differences:

- The archive is the holder's store. `with` is required and names one
  chat as the store names it: a bare JID, `room@service?join` for a
  room, `room@service/nick` for a private chat in one.
- `start` and `end` are read against the stamps the holder keeps for its
  messages. `before-id`, `after-id` and `ids` are not read: a message of
  several chats is asked for by `<msg/>`, which can also name one that
  has no stanza-id.
- Paging is XEP-0059's `<max/>` with `<before/>` or `<after/>`. A cursor
  is the holder's, opaque, and good for that holder's chat only. An empty
  `<before/>` is the newest page, as in XEP-0313; with no `<before/>` the
  walk goes forward from `<after/>` or the start. At most 250 messages a
  page, whatever `<max/>` says.

**By ids.** 1 to 50 `<msg/>`: the chat, the stanza-id the archive gave the
message (XEP-0359), and for one without it the origin-id and the sender.

**Chats.** The chats the holder has messages of that it may hand over,
no later than `end`, 500 at a time in the order of their names (`after`
is the last name of the page before).
With `all='true'` (since 1.4.0, same namespace) the list names every
chat the holder has a message of, whatever its encryption, a secret chat
excepted: one it hands nothing of has `count='0'`, and `first` and `last`
are then the stamps of all the chat's messages. No content goes with it;
cleartext stays the server archive's to give. The asker reads the list as
the account's chats: those inside its first-sync window that it has no
row of are asked of the server's archive (XEP-0313, `with` the chat), so
a chat neither its roster nor its read points name is listed too. A
holder before 1.4.0 does not read the attribute and answers as above; an
asker before 1.4.0 passes over a chat counted 0.
The asker asks the next page after the last chat the page names, one
counted 0 too, until `<fin/>` says complete or a page names nothing new;
it stops after 100,000 chats in all. (1.4.0-rc3 to rc6 went on only after
the last chat with a count, so a page of 500 chats counted 0, as a
gateway's contacts, which sort before names that start with a letter,
can fill, ended the list there; 1.4.0 begins such a pull again once,
section 4.)

The holder answers `<forbidden/>`, saying nothing of why, unless all of:
the setting is on; the envelope is signed by a device of this account
under the key OMEMO pinned for it, and opens with this device's seal key;
the user verified that device here; the envelope's stamp is within five minutes of now; `Q` was not
answered before; the text is an `<ask/>` for `Q` whose `key` decodes to
32 bytes and that holds exactly one well-formed question. A device that
asks more than 600 times, or is handed more than 60000 messages, in an
hour is answered `<resource-constraint/>`.

### 3.3 The page

```xml
<iq type='result' from='a@x/old' to='a@x/new' id='1'>
  <page xmlns='https://ns.another.im/history/0' id='Q'>
    <sealed xmlns='https://ns.another.im/sealed/1' .../>
  </page>
</iq>
```

sealed under the same context to the query's `key` alone (one `<key/>`,
its `rid` the asker's device id), signed by the holder's OMEMO identity.
The asker opens it with the secret it kept for `Q` and forgets the secret
when the query ends, answered or not. Its text:

```xml
<told xmlns='https://ns.another.im/history/0' id='Q'>
  <gz>BASE64</gz>
  <rpad xmlns='urn:xmpp:sce:1'>...</rpad>
</told>
```

padded to the next multiple of 8 KiB. `<gz/>` is the gzip (RFC 1952) of
the answer:

```xml
<answer xmlns='https://ns.another.im/history/0'>
  <result xmlns='urn:xmpp:mam:2' queryid='Q' id='...'>
    <forwarded xmlns='urn:xmpp:forward:0'>
      <delay xmlns='urn:xmpp:delay' stamp='...'/>
      <message xmlns='jabber:client' .../>
    </forwarded>
    <row xmlns='https://ns.another.im/pie/0' chat='...' ts='...' .../>
  </result>
  <missing chat='bob@x' id='STANZA-ID' origin='ORIGIN-ID'/>
  <chat jid='bob@x' count='412' first='...' last='...'/>
  <fin xmlns='urn:xmpp:mam:2' complete='true'>
    <set xmlns='http://jabber.org/protocol/rsm'><first>C1</first><last>C2</last></set>
  </fin>
</answer>
```

A `<result/>` is the XEP-0227 archive element the backup writes for a
message (`backup.tcl:MessageElement`, `RowExtension`; pie-0.md), in the
archive's order, oldest first, whichever way the page was asked. Its `id`
is the stanza-id the server's archive gave the message where it has one,
so a result of this archive and one of the server's name the same message
by the same id. `<fin/>` is XEP-0313's: `<first/>` and `<last/>` are the
cursors of the page's ends, `complete` says there is nothing further the
way the walk goes. By ids, each message asked for is a `<result/>` or a
`<missing/>`. For chats, each is a `<chat/>` with the count of messages
the holder would hand over, the stamps of the first and the last, and
`<fin/>` says whether the list is complete.

What a holder hands over is chosen by an allow-list
(`messagestore TransferWhere`): a message it holds readable whose
`encryption` is `omemo` (or `mls`, in a store that has such rows), that is
no notice or call, was not refused by the server, is not a send still on
its way, and has not run out; a retracted or moderated one goes as its
tombstone. Cleartext is the server archive's to give. Never a message of
a secret chat (OTR, MTProto), nor one of Matrix's or of any method added
later. A holder hands on what another device handed it: nothing in the
record says it was second hand.

Bounds: an answer holds at most 1 MiB of records before the gzip and at
most 96 KiB after it. One that would be larger ends earlier: a range's
`<fin/>` then names the last message that went and is not `complete`, and
by ids the rest is named in neither list and is asked for again. A single
message too large to go alone is skipped (by ids: `<missing/>`).

The asker (`OnPage`) keeps an answer only from the JID it asked, for the
`Q` it sent, signed by the device it asked under its pinned key, that the
user still verifies; `<gz/>` must inflate to at most 4 MiB. Of a range it
keeps the messages of the chat it asked for, no later than its `end`; by
ids only the messages it asked for. A kept message is the other device's
word, not this device's own reading: its `sender_fp` is cleared and it is
marked with the holder's device id (`Message.transferred_from`). It is
not kept when it is here already (the same stanza-id, or origin-id and
sender), when the user deleted it here, or when its chat is a secret chat
here. It takes the place of the placeholder or of its count in a run of
unreadable messages. The chat's read mark moves up to the newest kept
message but not past one this device received itself and has not read. A
kept message never alerts; each chat is told as a catch-up tells it
(message `<CatchupDone>` with the count kept there).

### 3.4 Before 1.4.0

A holder of 1.3.0 to 1.3.10 also asked its user, once for each verified
device, whether that device may fetch from it (`history allow`, `history
deny`, kept with the identity key they were given for), unless its
setting was "auto". A verified device nobody had decided about was
answered

```xml
<iq type='error'>
  <error type='auth'>
    <forbidden xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>
    <pending xmlns='https://ns.another.im/history/0'/>
  </error>
</iq>
```

and, once the user said yes, sent

```xml
<iq type='set' from='a@x/old' to='a@x/new'><ready xmlns='https://ns.another.im/history/0'/></iq>
```

to the full JIDs it had answered `<pending/>`.

A holder of 1.4.0 sends neither and keeps no yes or no: what an older
version kept is deleted. An asker of 1.4.0 still reads both from an
older holder: told `<pending/>` it waits (`history <Waiting>`) and asks
again after a minute, or at once on `<ready/>`. `<ready/>` proves
nothing: from another full JID of the account it makes the asker ask
that JID again now, under every check there is. An older asker gets its
page from a newer holder at once, with nothing to change on its side.

Since 1.4.3 a device also asks `<info/>` of a device of the account that
comes online and announces itself as one before 1.4.0: it has the feature
`https://ns.another.im/omemo-trust/0+notify` and not
`https://ns.another.im/sync/0#verified+notify`. The answer tells which
OMEMO device it is, for the user to be told which one to update; nothing
else is asked of it on that account.

## 4. When a device asks, and whom

Whom: the account's devices online that advertise the feature and that
the user verified here, one at a time, present ones first (away, xa, dnd
after), then the one whose OMEMO messages were read here last. A device
asks no `<info/>` at all while it holds no own device verified. A
resource whose answer fails the checks is forgotten and asked which
device it is again.

**Filling in, next to the archive.** What the server's archive brought
and OMEMO could not open is asked for by ids, newest first, 50 at a time:
3 s after the last catch-up that stored something, at a session's start,
when a verified device comes online, when the user verifies one, and when
the host says so (`history ask`, for one chat or all). To the user the
two archives answer one question: the server's page comes, and what it
left closed opens a moment later.

**The whole history.** Once for each own device it verified, a device
pulls what that device holds from before the pull began (`end`): first
the chats, then each chat from its newest page back, the chats with the
newest messages first. A chat is passed over when this device already
holds as many such messages of it as the holder counts. Where it stopped
is kept (per holder: the chats left and each one's cursor), so a pull
goes on in the next session, and when the holder is back from being away.
`history pull` starts one over. A pull that began on or after 2026-12-13
and had listed its chats (it ended, or was walking them), whose list a
release candidate of 1.4.0 may have cut short at a page of chats counted
0, is begun again once, at the first start of 1.4.0 (module store
`relisted`).

One query is out at a time, 500 ms after the answer to the last. A
message a device answered, with a `<result/>` or a `<missing/>`, is not
asked of it again in the session. A device that refused or gave nothing
usable is not asked for 10 minutes; one that did not answer within 30 s
for a minute; one that answered `<resource-constraint/>` for an hour.
While there is something to ask and nobody to ask, the device looks again
every 15 s, 20 times in a row at most. A device asleep answers nothing
(servers push for messages with a body, not for iqs): it is asked when
its presence is back.

The setting `history_sync` "0" turns the asking and the answering off for
the account; any other value ("auto", "1") or none leaves them on.

## 5. Security considerations

- **An own device trusted before 1.4.0 by a bare tap.** From 1.4.0 no
  own device becomes trusted without a comparison: the emoji or the
  fingerprints in the verify window (verify-0.md), a scanned code, or a
  device link (omemo-link-0); the host's `omemo trust -state trusted` and
  `omemo accept_identity` refuse one (`OWN_VERIFY`), and a synced `blind`
  entry for one is not applied. The only exposure left is an own device
  trusted by a bare tap (Trust or Trust blind, an accepted new key) BEFORE
  1.4.0: it keeps counting, so it is handed the account's encrypted
  history, its signature is taken on the synced lists and the Matrix
  cross-signing seeds are sealed to it; a device the server once added to
  the account would be one. Taking its trust back (`omemo trust -state
  undecided` or `untrusted`) ends that; the verify window then trusts it
  again with a comparison.
- A verified device that is later taken over can ask for everything the
  account's other devices hold, and nobody sees a question. The hourly
  bound slows it; taking the device's verification back stops it. The
  same device already reads every new message.
- Whoever holds a device unlocked can read it, and nothing here changes
  that. What this protocol adds to a device link is the past: a device
  linked in a moment's access to an unlocked device would otherwise carry
  the whole encrypted history away, and keep reading. A device linked by
  a QR code is verified without a look at a fingerprint, and since
  1.4.0 it gets the past with no further question: the verification is
  the gate, and there is no second look. So a host must ask for the
  device's own unlock (biometry, PIN, passphrase) before it shows a link
  (`account link_device`) or verifies a device, and should tell the
  account's other devices that a device was linked.
- The page, which carries the bodies, is sealed to the query's one-time
  key, whose secret the asker forgets when the query ends: a page
  somebody kept is dead after that, even to whoever later takes a
  device's long-lived keys. The query is sealed to the holder's
  long-lived seal key; it names chats, stamps and stanza-ids, which the
  account's server archives anyway.
- The server sees that a query was made, between which two devices, when,
  and the sizes of both sides in steps of 1 KiB and 8 KiB after
  compression, not the question, the chat or the number of messages. The
  iq stanzas are not archived, but a server can keep them.
- A refusal is the same for every cause, so a device that is not verified
  cannot tell whether the feature is off, its key unknown or its query
  malformed.
- The asker takes the content on the holder's word and marks it so. By
  ids a holder cannot add a message nobody asked for. In a range it can:
  a verified device taken over can plant messages in a chat's past,
  marked as handed over by it and never as verified messages of their
  senders. Before this version the same held under a code compared on
  two screens.
- Reactions, read receipts, call logs and unencrypted messages are not
  handed over.
- The holder keeps the query ids it answered and the hourly bounds in
  memory only: after it restarts, a query it answered before can be
  answered once more while still fresh (five minutes from its stamp),
  and the hour's count starts again. Whoever replays one gets a page
  sealed to the asker's one-time key, which only the asker could open,
  so a replay costs the holder work and tells the replayer nothing.

## 6. What it replaces

history-transfer/0 handed over everything at once after a code compared
on two screens; history-relay/0 answered a verified device by ids. A
relay was a transfer of a few named messages, and the code was there only
because the transfer did not ask for OMEMO's verification. With the
verification as the gate neither the code nor the second protocol is
needed.

- Both namespaces, their modules (`historytransfer`, `historyrelay`),
  their methods, events and settings are gone in 1.3.0 with no period of
  both. They never shipped in a final release.
- A device of a 1.3.0 release candidate still advertises the old
  features. A device of this version neither advertises nor answers them:
  the old device's iq gets `<service-unavailable/>`, which it reads as a
  device to leave alone. Nothing is lost; both sides keep their runs of
  unreadable messages until both speak history/0.
- The setting `history_relay` is read as `history_sync` where the latter
  was never set.
- What the old protocols stored is unchanged: `Message.transferred_from`
  marks a message handed over under any of the three.
- history-relay/0's addendum for members of an MLS channel is parked with
  MLS; when MLS returns it is to be written over this protocol's
  `<query/>`.

## 7. Later versions

Not in `:0`, and what the shape leaves room for:

- **One merged catch-up.** The asker sends the server's XEP-0313 query and
  this one for the same chat and range at once and merges the two result
  streams by stanza-id (the `<result/>` ids agree) and origin-id. `:0`
  asks after the server's page instead.
- **What the server's archive lacks.** A scope field in the form (`all`)
  for which a holder also hands over cleartext messages, for a server
  whose archive expired or was never on. `:0` leaves cleartext to the
  server.
- **A stream for the bulk.** A page is a self-contained sealed blob, so a
  run of pages can go over any byte stream: a Jingle file transfer
  (XEP-0234 over a data channel, SOCKS5 or IBB, as files go between
  devices) from the holder to the asker would carry a whole history past
  the server's stanza shaper. `:0` sends pages in iqs only: a stream costs
  an ICE and DTLS handshake per run, needs the media backend on both
  sides, and is no help for the usual question of a few dozen messages.
- **Which device holds what.** A small entry per device in the account's
  sync store (sync-0.md) naming how far back it holds, so an asker picks
  the holder without asking.
