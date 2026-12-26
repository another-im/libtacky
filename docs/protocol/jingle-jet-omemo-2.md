# JET-OMEMO 2 (`https://ns.another.im/jingle/jet-omemo/2`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/jingle/jet-omemo/2` (the `<secret/>` element, the XEP-0391 `<security/>` `type`, and the disco feature) |
| **Status** | Implemented. features.md: 🔵 MOSTLY. Full specification, XEP-shaped for the XSF: [../proposals/jet-omemo-2.md](../proposals/jet-omemo-2.md) |
| **Since** | libtacky v1.1.0-beta1 (commit 17ae9a75, not yet in a tag) |
| **Code** | `tacky/xmpp/files/direct/peers.tcl` (`JetProfile`), `tacky/xmpp/files/direct/jet.tcl` (`Jet2Security`, `OpenJet2`), `tacky/xmpp/files/direct/arrivals.tcl` (`HandleSessionInitiate`), `tacky/xmpp/files/direct/offers.tcl` (`ShipInitiate`), `tacky/xmpp/encryption/omemo/omemo.tcl` (`encrypt_content`, `decrypt_content`), `tacky/xmpp/encryption/omemo/read.tcl` (`OpenEnvelope`), `tacky/xmpp/base/sce.tcl` |
| **Disco feature** | `https://ns.another.im/jingle/jet-omemo/2`, added by `jinglefile.tcl:constructor` when `HaveJet2` holds |
| **Depends on** | XEP-0166, XEP-0234, XEP-0384 (OMEMO 2), XEP-0391, XEP-0420 |

This page is the short card for the index. The proposal is the
specification; this card summarises it and pins each rule to the code.

## 1. Purpose and requirements

XEP-0396 carries a JET transport secret in an OMEMO 0.3 key-transport
message (payload-less, IV in the header). OMEMO 2 has neither: its
payload-less message is the empty one (fixed key material, session
management only) and its header has no `<iv/>`. JET-OMEMO 2 carries the
secret (key followed by IV) as an element inside the XEP-0420 envelope of a
full OMEMO 2 message, bound to the Jingle session, the content and the
cipher.

## 2. Version history

- `:2` (v1.1.0-beta1): first version. The number is the OMEMO version it
  profiles, not a revision; there was no `:0` or `:1` of this namespace.

## 3. Wire format

The secret (`jinglefile.tcl:Jet2Security`):

```xml
<secret xmlns='https://ns.another.im/jingle/jet-omemo/2'
        sid='851ba2' name='a-file-offer'
        cipher='urn:xmpp:ciphers:aes-256-gcm-nopadding:0'>BASE64(key || iv)</secret>
```

It is the only child of the envelope's `<content/>`, sealed with
`omemo encrypt_content` (envelope affixes `<rpad/>`, `<time/>`, `<to/>`,
`<from/>`, `tacky/xmpp/base/sce.tcl:wrap`), and the resulting `<encrypted
xmlns='urn:xmpp:omemo:2'/>` is the child of the JET `<security/>`
(`offers.tcl:ShipInitiate`):

```xml
<security xmlns='urn:xmpp:jingle:jet:0' name='a-file-offer'
          cipher='urn:xmpp:ciphers:aes-256-gcm-nopadding:0'
          type='https://ns.another.im/jingle/jet-omemo/2'>
  <encrypted xmlns='urn:xmpp:omemo:2'>
    <header sid='27183'>
      <keys jid='romeo@montague.lit'><key rid='31415'>...</key></keys>
      <keys jid='juliet@capulet.lit'><key rid='12321'>...</key></keys>
    </header>
    <payload>...</payload>
  </encrypted>
</security>
```

The full session-initiate is in the proposal, §5.1. The key is 32 bytes for
`urn:xmpp:ciphers:aes-256-gcm-nopadding:0` and 16 for
`urn:xmpp:ciphers:aes-128-gcm-nopadding:0`; the IV is 12 bytes
(`JET_IV_LEN`, `CipherKeyLen`). The wire carries the AES-GCM ciphertext with
the 16-byte tag appended; `<size/>` stays the file's, and the offered
`<hash/>` is of the bytes that cross.

## 4. Node and configuration

Not applicable.

## 5. Processing

**Advertising** (`peers.tcl:HaveJet2`): JET is available (`HaveJet`: the
OMEMO extension and `tacky::omemo::media_encrypt_with`), the omemo module
speaks OMEMO 2 (`v2` in `::xmpp::client::omemo::PROFILES`) and XEP-0420 is
loaded (`tacky::xmpp::sce::wrap`). It is advertised beside
`urn:xmpp:jingle:jet:0`, `urn:xmpp:jingle:jet-omemo:0` and both cipher
identifiers.

**Choosing the profile** (`peers.tcl:JetProfile`): with a peer device
advertising `urn:xmpp:jingle:jet:0`, JET-OMEMO 2 when this build has it, the
device advertises `https://ns.another.im/jingle/jet-omemo/2` and the chat's OMEMO
profiles include OMEMO 2; AES-256-GCM when the device advertises it, else
AES-128-GCM. To such a device in such a chat (or one whose profiles cannot
be told) it is JET-OMEMO 2 or no JET: never XEP-0396, the file going by
upload instead. Otherwise XEP-0396 (AES-128-GCM) when the device advertises
`urn:xmpp:jingle:jet-omemo:0`: a chat set to OMEMO 0.3, or, in a chat that
writes OMEMO 2, a device that advertises XEP-0396 alone of a peer with a
usable device off its OMEMO 2 list. A device on the peer's OMEMO 2 list, or
proven to speak OMEMO 2 and off it, is left out of the XEP-0396 key
(`omemo.tcl:keyTransport`): the advertisement is the server's to strip, and
such a device gets JET-OMEMO 2 or an upload. A seal that cannot be made
fails the session and the file goes by upload (`ShipInitiate`).

**Receiving** (`arrivals.tcl:HandleSessionInitiate`, `OpenJet2`): a
`<security/>` whose `type` is this namespace must hold an OMEMO 2
`<encrypted/>` (`omemo FindEncrypted`, which refuses two of one profile), a
cipher of known length, and `name` equal to the content's name. The element
is opened with `omemo decrypt_content` (a message's sessions, trust and
healing; envelope `<from/>` the sender's bare JID, `<to/>` ours when present,
`tacky/xmpp/encryption/omemo/read.tcl:OpenEnvelope`), and then (`OpenJet2`, since
1.1.0-beta1) `<to/>` must be present, `<time/>` present and within five
minutes of the clock here either way (`JET2_TIME_SKEW`, 300 s), and the
content must hold no `<body/>`. Exactly one `<secret/>` of this
namespace must be in the content; its `sid`, `name` and `cipher` must equal
the session's, the content's and the `<security/>`'s; its text must decode
(strict Base64) to key length plus 12 bytes. A device marked `untrusted` or
`compromised` is refused. Any failure: `session-terminate` with
`<security-error/>`. A secret from a device the user does not trust now (not
usable: undecided without blind trust, or beside a verified device of the
peer) is taken, but its row is flagged `untrusted_sender` as a message from
that device is (the row keeps the device's key, `sender_fp`), and the file is
not fetched until the user asks (`MayAutoAccept` of the direct transfers). The offer's
`<file/>` is not authenticated: its media type is not taken (the name's own
mapping stands in) and the row's attachment says `name_unauthenticated`.

## 6. Business rules

See the proposal, §6. In addition, as implemented: no thumbnail is named in a
JET offer (`jinglefile.tcl:send`, "Not under JET"), and the received file is
kept only if its GCM tag verifies. The file is sealed and its tag checked in
memory, so JET carries at most `JET_MAX`, 256 MiB, at both ends: a larger
file in an OMEMO chat goes by upload (`target`, `send`), and a larger JET
offer is refused `<not-acceptable/>` before its secret is opened
(`HandleSessionInitiate`). The wire format is unchanged.

## 7. Security considerations

See the proposal, §8. The server sees the file's name, size, media type and
the hash of the ciphertext, and the ICE candidates; the data channel's DTLS
fingerprint is protected separately by
[https://ns.another.im/jingle/dtls-omemo/0](jingle-dtls-omemo-0.md).

Replay: the secret is bound to our bare JID and to a five-minute window, not
to a device, so the server can replay a session-initiate to another of our
devices within the window, and that device takes it as a new offer (a
duplicate of the file from the same sender). The device that took the
original cannot stop this; it refuses an initiate whose `sid` and sender's
full JID it has read in the last ten minutes (`jinglefile.tcl:SeenInitiate`,
`SEEN_INITIATE_MS`, at most `SEEN_INITIATES_MAX` remembered) with
`<conflict/>`. XEP-0396 (OMEMO 0.3) carries no time at all, so its replay to
another device has no time bound.

## 8. Interoperability

No other implementation exists. A peer without the feature is offered
XEP-0396 under OMEMO 0.3 if it advertises that, and otherwise the file goes by
HTTP upload in an OMEMO chat (an encrypted chat never sends a file in clear).
If the XSF accepts the proposal, the namespace becomes
`urn:xmpp:jingle:jet-omemo:2`.
