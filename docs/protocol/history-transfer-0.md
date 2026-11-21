# History handed to another device of the account (`https://ns.another.im/history-transfer/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/history-transfer/0` (the `<request/>`, `<accepted/>`, `<reveal/>`, `<ticket/>`, `<done/>`, `<cancel/>`, `<info/>` and `<transfer/>` elements) |
| **Status** | Implemented. features.md: 🔵 MOSTLY (unit suite and a two-client rig case; not tried between two real devices, nor in a browser) |
| **Since** | libtacky v1.3.0 |
| **Code** | `tacky/xmpp/modules/historytransfer.tcl`, `tacky/xmpp/modules/messagestore.tcl` (`transferRows`, `adoptTransferred`) |
| **Disco feature** | `https://ns.another.im/history-transfer/0` (historytransfer.tcl constructor, `caps addFeature`) |
| **Depends on** | XEP-0384 OMEMO (the identity keys), X25519 (RFC 7748) and HKDF-SHA256 (RFC 5869) for the code, `https://ns.another.im/sealed/1` and `https://ns.another.im/drafts-keys/0` (the ticket's envelope and the key it is sealed to), XEP-0363 (the parts), XEP-0227 and `https://ns.another.im/pie/0` (a row's elements) |

## 1. Purpose and requirements

A device that signs in later cannot read what was end-to-end encrypted
before it had a key: the archive hands it those messages and OMEMO opens
none. A device of the account that read them keeps them in clear in its
store and can hand them over. The device that wants the history is the
*receiver*, the one that has it the *sender*.

Requirements: only a device whose OMEMO identity the user confirmed on the
sender's screen is handed anything; the receiver keeps only what a device
whose identity the user confirmed on its own screen signed; the server
learns neither the key nor the content; nothing is handed over without a
yes on both screens; a secret chat (OTR, MTProto) is never handed over.

This deliberately gives up forward secrecy for what is handed over: that is
the feature.

## 2. Version history

- `:0` (v1.3.0): the only version. A draft of it (PR #40, never released)
  showed a code over the two long-term fingerprints alone; this version
  replaced it before anything shipped.

## 3. Wire format

Every stanza is an `<iq type='set'/>` between two full JIDs of one account.
A stanza whose `from` is not another full JID of this account's bare JID is
answered `<forbidden/>` (`historytransfer.tcl:OnIq`, `IsOwnDevice`).

### 3.1 Request, accept, reveal

```xml
<iq type='set' from='a@x/new' to='a@x/old' id='1'>
  <request xmlns='https://ns.another.im/history-transfer/0' sid='S' device='R' commit='B64'/>
</iq>
<iq type='result' from='a@x/old' to='a@x/new' id='1'>
  <accepted xmlns='https://ns.another.im/history-transfer/0' sid='S' device='D' key='B64'/>
</iq>
<iq type='set' from='a@x/new' to='a@x/old' id='2'>
  <reveal xmlns='https://ns.another.im/history-transfer/0' sid='S' key='B64'/>
</iq>
<iq type='result' from='a@x/old' to='a@x/new' id='2'/>
```

`S` is the receiver's, 32 lowercase hex digits. `R` and `D` are the OMEMO
device ids of the receiver and the sender. Each side draws an X25519
keypair for this transfer alone: `r`/`P_R` on the receiver, `d`/`P_D` on
the sender (32 raw bytes each, base64 on the wire). `commit` is

```
SHA-256( "https://ns.another.im/history-transfer/0" 0x00 "commit" 0x00 S 0x00 R 0x00 P_R )
```

(`R` in decimal). The receiver sends `<request/>` with the commitment, the
sender answers with its own key `P_D`, and only then does the receiver
reveal `P_R`. The sender checks it against the commitment (in constant
time) and answers `<not-acceptable/>` to a key that does not match, ending
the transfer (`bad_commit` there, `refused` on the receiver). The
sender shows the code once the key is revealed (`<Requested>`), the
receiver once its `<reveal/>` was answered (`<Accepted>`).

The sender refuses the request (`OnRequest`): `<service-unavailable/>`
with no OMEMO identity, `<bad-request/>` for a malformed `sid`, `device` or
`commit` or its own device id, `<resource-constraint/>` while another
request that was revealed is under way, too soon after one that ended unconfirmed, or past the count
of exchanges (section 3.8),
`<item-not-found/>` when OMEMO pinned no key for device `R` of this
account (its bundle is then asked for). A `<reveal/>` for no transfer
waiting on one, or from another JID than the request's, is
`<item-not-found/>`.

### 3.2 The code

Both sides compute the X25519 secret `Z` of their own transfer key and
the other's, and take the fingerprint OMEMO pinned for the other device id
among the account's own devices (`F_R`, `F_D`: the identity keys' hex
digits, upper case). With

```
I = "https://ns.another.im/history-transfer/0" 0x00 S 0x00 R 0x00 D 0x00 F_R 0x00 F_D 0x00 P_R P_D
```

the code is the first 42 bits of `HKDF-SHA256(salt = empty, IKM = Z,
info = "sas" 0x00 I, 6 bytes)`, read six at a time as seven indices into
the sixty-four SAS emoji Matrix standardised (`sas.tcl`, the call SAS's
table), and the binding key is `B = HKDF-SHA256(salt = empty, IKM = Z,
info = "bind" 0x00 I, 32 bytes)`. The events carry the indices (`sas`),
the emoji (`sas_emoji`) and their names (`sas_names`), as calls
<Security> does.

The two screens show the same seven only when nothing sits between the two
devices and each holds the other's real identity key. Since the receiver
committed to `P_R` before it saw `P_D`, and the sender chose `P_D` before
it saw `P_R`, a party between them cannot pick its keys to make two
exchanges show one code: each exchange matches with a chance of 2^-42.
An exchange that missed is not seen, though: a request never revealed is
shown to nobody, so such a party could run the exchange with the receiver,
read the code off what it sent, and ask the sender again and again,
revealing only for the exchange whose code is the same. The sender
therefore counts the exchanges it answers (section 3.8): at most 5 guesses
in 10 minutes. Every transfer has a code of its own. The user compares and confirms on both. A confirmation is this
transfer's check
alone: it does not change OMEMO trust (the other device is not marked
verified, and the account's other devices that rely on blind trust keep
it; marking one own device verified would end blind trust for all the
others). A key that is no longer the pinned one when the user confirms
ends the transfer (`key_changed`).

### 3.3 The parts

The sender (`ExportStep`, `WritePart`) writes the rows of
`messagestore transferRows`, chosen by an allow-list: messages whose
`encryption` is `omemo` or `mls` (what another device of the account could
have read itself; cleartext, OTR, MTProto, Matrix, an `unreadable:<namespace>`
method and any kind added later are left out), in a chat that is no secret
chat on the sender (OTR, MTProto), that are not a run or a placeholder of
unreadable messages, a notice, a call, or a send still waiting or failed.
A retracted or moderated row goes as its tombstone, and an ephemeral row
whose end has not come goes with its end (`eph_expires`), as the backup
has them; one whose end has passed is left out. `mls` rows are written by a
build that carries MLS for rooms (mls-0.md); a receiver keeps them
whatever it carries (§3.5).

A part's plaintext is a sequence of records, each the decimal byte length,
a line feed, and that many bytes of UTF-8: the XEP-0227 archive element the
backup writes for the row,

```xml
<result xmlns='urn:xmpp:mam:2' id='...'>
  <forwarded xmlns='urn:xmpp:forward:0'>
    <delay xmlns='urn:xmpp:delay' stamp='...'/>
    <message xmlns='jabber:client' .../>
  </forwarded>
  <row xmlns='https://ns.another.im/pie/0' chat='...' ts='...' .../>
</result>
```

(`backup.tcl:MessageElement`, `RowExtension`; pie-0.md). A part holds at
most 4 MiB of records before compression. It is gzipped and sealed with
AES-256-GCM under the part key and a fresh 12-byte IV. The part key is

```
HKDF-SHA256( salt = K, IKM = B, info = "https://ns.another.im/history-transfer/0" 0x00 "parts" 0x00 S, 32 bytes )
```

with `K` 32 random bytes the sender draws for the transfer and puts in the
ticket, and `B` the binding key of section 3.2: the parts open only for
the device that took part in the exchange whose code was compared. The
associated data

```
"https://ns.another.im/history-transfer/0" 0x00 <sid> 0x00 <part index, decimal from 0>
```

the tag appended. Each part is uploaded to the account's XEP-0363 service.

Where the backend moves no files itself (the browser worker, `-transfer
memory` or `none`), the host moves the parts, and nothing on the wire
differs: the sender asks for the slot and hands the host the bytes and the
slot (`historytransfer <Upload>`, answered `part_uploaded`), the receiver
hands it the URL (`<Download>`, answered `part_fetched` with the bytes);
`part_failed` ends the transfer (`historytransfer.tcl:HostMoves`). The
host sees ciphertext only. In a browser the upload service must allow the
page's origin (CORS), as for any attachment.

### 3.4 The ticket

```xml
<iq type='set' from='a@x/old' to='a@x/new' id='2'>
  <ticket xmlns='https://ns.another.im/history-transfer/0' sid='S'>
    <sealed xmlns='https://ns.another.im/sealed/1' .../>
  </ticket>
</iq>
```

The `<sealed/>` is sealed-1.md's envelope under the context
`{https://ns.another.im/history-transfer/0, S}`, sealed to the seal key of device `R`
alone (drafts-keys-0.md, its signature checked under the identity pinned
for `R`) and signed by the sender's OMEMO identity. Its text:

```xml
<transfer xmlns='https://ns.another.im/history-transfer/0' sid='S' key='B64' rows='N'>
  <part url='https://...' iv='B64' size='BYTES' rows='N'/>
</transfer>
```

`key` is `K` (section 3.3). The receiver (`OnTicket`, `Open`) takes one
ticket, for the transfer it asked for, from the JID it asked, after its
`<reveal/>` was answered; anything else is
`<item-not-found/>`. It opens the ticket only after the user confirmed
there: the signing device must be `D`, its pinned key the one the code was
shown for, the signature good, the envelope open with this device's seal
key; the `sid` must match, the key be 32 bytes, each part an `https:` URL
with a 12-byte IV, a size of at most 64 MiB and a count of rows, at most
4096 parts. A part that is not of the size the ticket names, does not open,
inflates past 64 MiB or holds another number of records than its `rows`
ends the transfer (`bad_part`).

### 3.5 Keeping the rows

Each record becomes a row (`backup.tcl:RowFromResult`) and is kept by
`messagestore adoptTransferred` unless: its `encryption` is not `omemo`
or `mls` (the same allow-list; an `mls` row is kept in any build, MLS
or not: it is plaintext another device of ours read, mls-0.md); its chat is a secret chat here; the user deleted it here; or
it is here already (`IsDuplicate`). A kept row is the other device's
word, not this device's own reading: its `sender_fp` is cleared (no trust
is read from it) and it is marked with the sending device's id
(`transferred_from`, Message.transferred_from), so a host shows it as
handed over and not with the mark of a message it decrypted. The mark is
not in the backup's `https://ns.another.im/pie/0` row.
A placeholder for the same message is replaced. A message counted in a run
of unreadable messages is taken out of the count; the run is read again off
the messages it still counts (its counts, first and last stamps, last
sender) and stands at the last of them, or goes with its last one
(`messagestore SettleRun`; `settleRuns` does it for every run, for a store
an earlier build left with a run at its old stamp). A chat's read mark moves up to its newest kept message, but
not past a message this device received itself and has not read
(`messagestore markTransferredRead`). Each chat that gained rows is then
told as a catch-up tells it, message `<CatchupDone>` with the count kept
there, so a host reads an open chat's page again; a kept row never
alerts.

When every part is in and its rows are kept the receiver says so
(`Finish`):

```xml
<iq type='set' from='a@x/new' to='a@x/old'><done xmlns='https://ns.another.im/history-transfer/0' sid='S'/></iq>
```

Only then does the sender tell its user the history went (`OnDone`,
`<Done>`). The answer to the ticket's iq says no more than that the ticket
arrived: the receiver's user may not have confirmed yet, and a part may
still fail. Until `<done/>` the sender waits (`<Progress>` phase `wait`)
and is busy (3.8); a `<cancel/>` or the end of the transfer's hour ends it
as not handed over. A `<done/>` for anything but the transfer whose ticket
went, from the JID it went to, is `<item-not-found/>`.

### 3.6 Which device

```xml
<iq type='get' from='a@x/new' to='a@x/old'><info xmlns='https://ns.another.im/history-transfer/0'/></iq>
<iq type='result'><info xmlns='https://ns.another.im/history-transfer/0' device='D'/></iq>
```

A device may ask another which OMEMO device it is, for the list the user
picks from (`devices`, `OnInfo`): the asking device then shows the name
device `D` gave itself, its OMEMO 2 label read under the key pinned for
`D`. The answer proves nothing and nothing rests on it; a device that
does not answer in five seconds is listed by its resource.
history-relay-0 §3.1 asks the same question under its namespace; a device
answers both or neither.

### 3.7 Cancel

```xml
<iq type='set'><cancel xmlns='https://ns.another.im/history-transfer/0' sid='S'/></iq>
```

Either side, at any stage. A request nobody confirmed ends after five
minutes, a confirmed transfer after an hour; both tell the other side so.

### 3.8 Asking again

One rule, in three parts, all answered `<resource-constraint/>` before any
transfer key goes out (`OnRequest`):

- A device answers one request at a time. A request whose key was not
  revealed yet was shown to nobody: a new request takes its place, and
  the one it displaced is cancelled (`<cancel/>`); its device did
  nothing and is not backed off, nor does the 30 s for every device
  start. Without that, asking again and never revealing would keep
  every other device out, unseen; the count of exchanges bounds it. The
  new request meets the two parts below first: one they refuse displaces
  nothing.
- After a request that was cancelled or ran out before both confirmed, the
  sender refuses every request for 30 s, and the next one from the same
  requesting device for a gap that starts at 30 s and doubles with each
  such request, up to an hour. A transfer from that device that ends well
  forgets its gap; the gaps last as long as the sender's session. The
  sender keeps a gap for 64 devices; a 65th takes the place of the one
  whose gap ends first, never of all of them.
- Whoever asks, under whichever device id, the sender answers at most 5
  requests with its transfer key in 10 minutes, whether they are then
  revealed, cancelled or left to run out (`Exchanged`): each is one guess
  at the code for a party in the middle (section 3.2).

The device id in a request is the asker's word, so whoever can send a
request in the account's name (the server, a device signed in with the
password) can make a device of the account wait by asking as it and
letting the request lapse; asking under new ids meets the count instead.

## 4. Security considerations

- A device signed in by somebody else can ask. The sender's screen then
  shows a code no screen of the user's shows; the host must make the
  comparison explicit, and should ask for the store's unlock before
  `confirm` on the sender. Such a device cannot keep the question on the
  user's screens: its requests back off (section 3.8), and it can hold the
  user's other devices off for as long as its own gaps last.
- The server can serve another key for either device id, or answer in
  the other device's place: the two codes then differ. It cannot search
  for keys that make them agree: the commitment fixes the receiver's
  transfer key before the sender's is known, and the sender's is chosen
  before the receiver's is revealed (section 3.2). It gets one chance in
  2^42 per exchange, and the sender answers 5 exchanges in 10 minutes
  (section 3.8).
- A confirmation verifies nothing for OMEMO: the account's trust and its
  other devices' blind trust stay as they were.
- The parts stay on the upload service until it expires them. They are
  ciphertext under a key the ticket alone carries; the URLs are in the
  ticket too.
- The receiver keeps what a device of its own signed, under a code the
  user compared, as that device's word: the rows are marked as handed
  over and carry no sender fingerprint, so they never show as verified
  messages from their senders.
- Reactions, read receipts, call logs and unencrypted messages are not
  handed over.
