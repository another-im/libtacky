# History handed to another device of the account (`urn:tacky:history-transfer:0`)

| | |
|---|---|
| **Namespace** | `urn:tacky:history-transfer:0` (the `<request/>`, `<accepted/>`, `<ticket/>`, `<cancel/>`, `<info/>` and `<transfer/>` elements) |
| **Status** | Implemented. features.md: 🟡 WIP (unit suite only; not tried between two real devices) |
| **Since** | libtacky v1.2.14 |
| **Code** | `tacky/xmpp/modules/historytransfer.tcl`, `tacky/xmpp/modules/messagestore.tcl` (`transferRows`, `adoptTransferred`) |
| **Disco feature** | `urn:tacky:history-transfer:0` (historytransfer.tcl constructor, `caps addFeature`) |
| **Depends on** | XEP-0384 OMEMO (the identity keys), `urn:tacky:sealed:1` and `urn:tacky:drafts-keys:0` (the ticket's envelope and the key it is sealed to), XEP-0363 (the parts), XEP-0227 and `urn:tacky:pie:0` (a row's elements) |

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

- `:0` (v1.2.14): the only version.

## 3. Wire format

Every stanza is an `<iq type='set'/>` between two full JIDs of one account.
A stanza whose `from` is not another full JID of this account's bare JID is
answered `<forbidden/>` (`historytransfer.tcl:OnIq`, `IsOwnDevice`).

### 3.1 Request

```xml
<iq type='set' from='a@x/new' to='a@x/old' id='1'>
  <request xmlns='urn:tacky:history-transfer:0' sid='S' device='R'/>
</iq>
<iq type='result' from='a@x/old' to='a@x/new' id='1'>
  <accepted xmlns='urn:tacky:history-transfer:0' sid='S' device='D'/>
</iq>
```

`S` is the receiver's, 32 lowercase hex digits. `R` and `D` are the OMEMO
device ids of the receiver and the sender. The sender refuses
(`OnRequest`): `<service-unavailable/>` with no OMEMO identity,
`<bad-request/>` for a malformed `sid` or `device` or its own device id,
`<resource-constraint/>` while another request waits or within 30 s of one
that was cancelled or ran out, `<item-not-found/>` when OMEMO pinned no key
for device `R` of this account (its bundle is then asked for).

### 3.2 The code

Each side takes the fingerprint OMEMO pinned for the other device id among
the account's own devices and its own fingerprint, and shows the SAS of the
two (`sas.tcl:calls_sas`: the fingerprints normalised and sorted, SHA-256,
seven of Matrix's sixty-four emoji). The two screens show the same seven
only when each device holds the other's real identity key. The user
compares and confirms on both. A confirmation is this transfer's check
alone: it does not change OMEMO trust (the other device is not marked
verified, and the account's other devices that rely on blind trust keep
it; marking one own device verified would end blind trust for all the
others). A key that is no longer the pinned one when the
user confirms ends the transfer.

### 3.3 The parts

The sender (`ExportStep`, `WritePart`) writes the rows of
`messagestore transferRows`: messages whose `encryption` is neither empty
nor `otr` nor `mtproto`, that are not a run or a placeholder of unreadable
messages, a notice, a call, a send still waiting or failed, or an ephemeral
row past its end, and never a row of a secret chat.

A part's plaintext is a sequence of records, each the decimal byte length,
a line feed, and that many bytes of UTF-8: the XEP-0227 archive element the
backup writes for the row,

```xml
<result xmlns='urn:xmpp:mam:2' id='...'>
  <forwarded xmlns='urn:xmpp:forward:0'>
    <delay xmlns='urn:xmpp:delay' stamp='...'/>
    <message xmlns='jabber:client' .../>
  </forwarded>
  <row xmlns='urn:tacky:pie:0' chat='...' ts='...' .../>
</result>
```

(`backup.tcl:MessageElement`, `RowExtension`; pie-0.md). A part holds at
most 4 MiB of records before compression. It is gzipped and sealed with
AES-256-GCM under one 32-byte key drawn for the transfer and a fresh
12-byte IV, the associated data

```
"urn:tacky:history-transfer:0" 0x00 <sid> 0x00 <part index, decimal from 0>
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
  <ticket xmlns='urn:tacky:history-transfer:0' sid='S'>
    <sealed xmlns='urn:tacky:sealed:1' .../>
  </ticket>
</iq>
```

The `<sealed/>` is sealed-1.md's envelope under the context
`{urn:tacky:history-transfer:0, S}`, sealed to the seal key of device `R`
alone (drafts-keys-0.md, its signature checked under the identity pinned
for `R`) and signed by the sender's OMEMO identity. Its text:

```xml
<transfer xmlns='urn:tacky:history-transfer:0' sid='S' key='B64' rows='N'>
  <part url='https://...' iv='B64' size='BYTES' rows='N'/>
</transfer>
```

The receiver (`OnTicket`, `Open`) takes one ticket, for the transfer it
asked for, from the JID it asked, after `<accepted/>`; anything else is
`<item-not-found/>`. It opens the ticket only after the user confirmed
there: the signing device must be `D`, its pinned key the one the code was
shown for, the signature good, the envelope open with this device's seal
key; the `sid` must match, the key be 32 bytes, each part an `https:` URL
with a 12-byte IV and a size of at most 64 MiB, at most 4096 parts. A part
that does not open, or inflates past 64 MiB, ends the transfer.

### 3.5 Keeping the rows

Each record becomes a row (`backup.tcl:RowFromResult`) and is kept by
`messagestore adoptTransferred` unless: it is not an end-to-end encrypted
message; the user deleted it here; or it is here already (`IsDuplicate`).
A placeholder for the same message is replaced. A message counted in a run
of unreadable messages is taken out of the count, and the run goes with
its last one. A chat's read mark moves up to its newest kept message.

### 3.6 Which device

```xml
<iq type='get' from='a@x/new' to='a@x/old'><info xmlns='urn:tacky:history-transfer:0'/></iq>
<iq type='result'><info xmlns='urn:tacky:history-transfer:0' device='D'/></iq>
```

A device may ask another which OMEMO device it is, for the list the user
picks from (`devices`, `OnInfo`): the asking device then shows the name
device `D` gave itself, its OMEMO 2 label read under the key pinned for
`D`. The answer proves nothing and nothing rests on it; a device that
does not answer in five seconds is listed by its resource.

### 3.7 Cancel

```xml
<iq type='set'><cancel xmlns='urn:tacky:history-transfer:0' sid='S'/></iq>
```

Either side, at any stage. A request nobody confirmed ends after five
minutes, a confirmed transfer after an hour; both tell the other side so.

## 4. Security considerations

- A device signed in by somebody else can ask. The sender's screen then
  shows a code no screen of the user's shows; the host must make the
  comparison explicit, and should ask for the store's unlock before
  `confirm` on the sender.
- The server can serve another key for either device id: the two codes
  then differ.
- The parts stay on the upload service until it expires them. They are
  ciphertext under a key the ticket alone carries; the URLs are in the
  ticket too.
- The receiver trusts the content of what a verified device of its own
  signed, as a restored backup's.
- Reactions, read receipts, call logs and unencrypted messages are not
  handed over.
