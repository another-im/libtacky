# Jingle Encrypted Transports - OMEMO 2

| | |
|---|---|
| **Abstract** | This specification defines how to transport the secret of a Jingle Encrypted Transports (XEP-0391) session in an OMEMO 2 (XEP-0384) message, so that a file sent over Jingle is end-to-end encrypted between devices that speak OMEMO 2. |
| **Status** | ProtoXEP, not submitted. Implemented by libtacky 1.1.0-beta1. |
| **Type** | Standards Track |
| **Namespace** | `https://ns.another.im/jingle/jet-omemo/2` (to be replaced by a `urn:xmpp:` namespace if the XSF accepts the document) |
| **Dependencies** | XMPP Core, XEP-0030, XEP-0166, XEP-0234, XEP-0384 (0.9 or later), XEP-0391, XEP-0420 |
| **Supersedes** | None. XEP-0396 stays the profile for OMEMO 0.3 (`eu.siacs.conversations.axolotl`). |
| **Version** | 0.0.2 (2026-10-21) |

## 1. Introduction

Jingle Encrypted Transports (XEP-0391) encrypts the bytes a Jingle
application sends with a symmetric cipher, and leaves the transport of the
cipher's key and IV -- the *transport secret* -- to an *envelope*: an
end-to-end encryption scheme whose element rides in the Jingle `<security/>`
element. Jingle Encrypted Transports - OMEMO (XEP-0396) defines that envelope
for OMEMO 0.3 (the `eu.siacs.conversations.axolotl` namespace): the secret is
the key material of an OMEMO *key transport message*, an `<encrypted/>`
element without `<payload/>`, and the IV is that element's header `<iv/>`.

OMEMO 2 (XEP-0384 version 0.8 and later, namespace `urn:xmpp:omemo:2`)
changed what that construction stands on:

- an OMEMO 2 header has no `<iv/>`: the payload's key, authentication key and
  IV are all derived from the message key with HKDF;
- an OMEMO 2 `<encrypted/>` without `<payload/>` is an *empty OMEMO message*,
  whose key material is 32 zero bytes by definition and which exists for
  session management (completing a key exchange, a heartbeat, healing a
  session); receivers process it and discard it, and nothing else may be
  carried that way;
- the payload of an OMEMO 2 message is a Stanza Content Encryption (XEP-0420)
  envelope, which binds what it carries to a sender, a recipient and a time.

There is therefore no OMEMO 2 key transport message for XEP-0396 to use, and
implementations that speak OMEMO 2 alone cannot send or receive JET-protected
files. This document defines the OMEMO 2 envelope for XEP-0391: the
transport secret travels as an element inside the XEP-0420 envelope of an
ordinary OMEMO 2 message, bound to the Jingle session and content it keys.

## 2. Requirements

- An entity that speaks OMEMO 2 and not OMEMO 0.3 can protect a Jingle file
  transfer end to end.
- The secret is carried by the OMEMO 2 mechanisms as specified, without
  overloading the empty OMEMO message.
- A secret cannot be moved by a server, or by anyone else on the path, from
  one Jingle session, content or cipher to another.
- Existing XEP-0391 ciphers are reused; AES-256-GCM is available where both
  parties support it.
- Coexistence with XEP-0396: an entity speaking both OMEMO versions can use
  each with a peer that speaks only one.

## 3. Glossary

- **Transport key, IV, transport secret**: as in XEP-0391. The transport
  secret is the transport key followed by the IV.
- **Envelope element**: as in XEP-0391, the element inside `<security/>` that
  carries the transport secret; here an OMEMO 2 `<encrypted/>` element.
- **Secret element**: the `<secret/>` element this document defines, carried
  inside the XEP-0420 `<content/>` of that OMEMO 2 message.

## 4. Discovering Support

An entity that supports this profile MUST advertise the namespace
`https://ns.another.im/jingle/jet-omemo/2` in its XEP-0030 disco#info (and so in its
XEP-0115 capabilities), together with `urn:xmpp:jingle:jet:0`. It SHOULD
advertise the XEP-0391 cipher identifiers it supports, so that the initiator
can choose the strongest cipher both parties have:

```xml
<iq type='result' from='romeo@montague.lit/garden' to='juliet@capulet.lit/balcony' id='disco1'>
  <query xmlns='http://jabber.org/protocol/disco#info'>
    <feature var='urn:xmpp:jingle:1'/>
    <feature var='urn:xmpp:jingle:apps:file-transfer:5'/>
    <feature var='urn:xmpp:jingle:jet:0'/>
    <feature var='https://ns.another.im/jingle/jet-omemo/2'/>
    <feature var='urn:xmpp:ciphers:aes-128-gcm-nopadding:0'/>
    <feature var='urn:xmpp:ciphers:aes-256-gcm-nopadding:0'/>
    <feature var='urn:xmpp:omemo:2:devices+notify'/>
  </query>
</iq>
```

An entity MUST NOT advertise `https://ns.another.im/jingle/jet-omemo/2` unless it can
encrypt and decrypt OMEMO 2 messages with XEP-0420 envelopes.

## 5. Use Cases

### 5.1 Juliet sends a file to Romeo

Juliet's client has decided to send a file with Jingle File Transfer
(XEP-0234) under JET to Romeo's device, which advertises
`https://ns.another.im/jingle/jet-omemo/2`, and their chat is encrypted with OMEMO 2.

1. Juliet's client chooses a cipher: AES-256-GCM
   (`urn:xmpp:ciphers:aes-256-gcm-nopadding:0`) when Romeo's device
   advertises it, else AES-128-GCM
   (`urn:xmpp:ciphers:aes-128-gcm-nopadding:0`).
2. It draws a fresh random transport key of the cipher's length (32 or 16
   bytes) and a fresh random 12-byte IV, and encrypts the file with them as
   XEP-0391 says for that cipher.
3. It builds the secret element, binding the secret to the session id, the
   content's name and the cipher:

   ```xml
   <secret xmlns='https://ns.another.im/jingle/jet-omemo/2'
           sid='851ba2'
           name='a-file-offer'
           cipher='urn:xmpp:ciphers:aes-256-gcm-nopadding:0'>
     BASE64(transport key || IV)
   </secret>
   ```

4. It wraps the secret element in a XEP-0420 envelope with the affixes
   XEP-0384 requires for OMEMO 2 (`<rpad/>`, `<from/>` naming Juliet's bare
   JID, `<to/>` naming Romeo's bare JID) and `<time/>`, and encrypts the
   envelope as the payload of an OMEMO 2 message for Romeo's devices (and
   her own, as for any OMEMO 2 message):

   ```xml
   <envelope xmlns='urn:xmpp:sce:1'>
     <content>
       <secret xmlns='https://ns.another.im/jingle/jet-omemo/2' sid='851ba2' name='a-file-offer'
               cipher='urn:xmpp:ciphers:aes-256-gcm-nopadding:0'>3q2+7wAR...wHy4=</secret>
     </content>
     <rpad>e8Fq</rpad>
     <time stamp='2026-10-21T10:00:00Z'/>
     <to jid='romeo@montague.lit'/>
     <from jid='juliet@capulet.lit'/>
   </envelope>
   ```

5. The resulting `<encrypted xmlns='urn:xmpp:omemo:2'/>` element is the
   envelope element of the `<security/>` element of the content it keys:

   ```xml
   <iq type='set' from='juliet@capulet.lit/balcony' to='romeo@montague.lit/garden' id='init1'>
     <jingle xmlns='urn:xmpp:jingle:1' action='session-initiate'
             initiator='juliet@capulet.lit/balcony' sid='851ba2'>
       <content creator='initiator' name='a-file-offer' senders='initiator'>
         <description xmlns='urn:xmpp:jingle:apps:file-transfer:5'>
           <file>
             <media-type>image/jpeg</media-type>
             <name>photo.jpg</name>
             <size>3032449</size>
             <hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>...</hash>
           </file>
         </description>
         <security xmlns='urn:xmpp:jingle:jet:0'
                   name='a-file-offer'
                   cipher='urn:xmpp:ciphers:aes-256-gcm-nopadding:0'
                   type='https://ns.another.im/jingle/jet-omemo/2'>
           <encrypted xmlns='urn:xmpp:omemo:2'>
             <header sid='27183'>
               <keys jid='romeo@montague.lit'>
                 <key rid='31415'>...</key>
               </keys>
               <keys jid='juliet@capulet.lit'>
                 <key rid='12321'>...</key>
               </keys>
             </header>
             <payload>...</payload>
           </encrypted>
         </security>
         <transport xmlns='urn:xmpp:jingle:transports:ibb:1' block-size='4096' sid='ch3d9s71'/>
       </content>
     </jingle>
   </iq>
   ```

The `<size/>` is the size of the file. The bytes that cross the transport
are the ciphertext followed by the 16-byte GCM tag, as XEP-0391 has it, and
a `<hash/>` in the description, if any, SHOULD be of those bytes, not of the
file (see Security Considerations).

### 5.2 Romeo receives the file

Romeo's client sees a `<security/>` of type `https://ns.another.im/jingle/jet-omemo/2`
and:

1. checks that the `<security/>` names the content it is in (XEP-0391), that
   it holds exactly one OMEMO 2 `<encrypted/>` element, and that its cipher is
   one it supports;
2. decrypts the OMEMO 2 message as it would a message from Juliet, including
   the XEP-0420 checks: `<from/>` names the bare JID the session-initiate came
   from, `<to/>` is present and names Romeo's bare JID, and `<time/>` is
   present and no more than five minutes before or after Romeo's clock (a
   session-initiate is processed as it arrives, so its secret was sealed
   moments before; the window allows for clock skew and slow delivery, and
   bounds how long a captured envelope stays usable);
3. checks that the envelope's `<content/>` holds no `<body/>`, finds exactly
   one `<secret/>` of this namespace in it, and checks that its `sid` is the Jingle session's id, its
   `name` the content's name and its `cipher` the `<security/>` element's
   cipher;
4. decodes the secret and checks that it is as long as the cipher's key plus
   12 bytes;
5. accepts the session, and decrypts the received bytes with the transport
   key and IV, accepting the file only if the GCM tag verifies.

If any of these fails, Romeo's client MUST NOT accept the content and SHOULD
terminate the session with the reason `<security-error/>`:

```xml
<iq type='set' from='romeo@montague.lit/garden' to='juliet@capulet.lit/balcony' id='term1'>
  <jingle xmlns='urn:xmpp:jingle:1' action='session-terminate' sid='851ba2'>
    <reason><security-error/></reason>
  </jingle>
</iq>
```

## 6. Business Rules

1. The `<secret/>` element MUST carry the attributes `sid` (the Jingle session
   id), `name` (the name of the Jingle content the secret keys) and `cipher`
   (the XEP-0391 cipher identifier), and its character data MUST be the
   Base64 (RFC 4648 §4) encoding of the transport key followed by the IV.
2. The IV MUST be 12 bytes. The transport key MUST be 16 bytes for
   `urn:xmpp:ciphers:aes-128-gcm-nopadding:0` and 32 bytes for
   `urn:xmpp:ciphers:aes-256-gcm-nopadding:0`.
3. A transport key and IV MUST be generated freshly at random for every
   content of every session, and MUST NOT be used for anything else.
4. The initiator SHOULD use AES-256-GCM when the responder advertises
   `urn:xmpp:ciphers:aes-256-gcm-nopadding:0`, and MAY use AES-128-GCM
   otherwise.
5. The `type` attribute of the `<security/>` element MUST be
   `https://ns.another.im/jingle/jet-omemo/2`, and its child MUST be one
   `<encrypted xmlns='urn:xmpp:omemo:2'/>` element. A receiver MUST refuse an
   OMEMO 0.3 element under this type, and an OMEMO 2 element under any type
   that names XEP-0396 or OMEMO 0.3.
6. The OMEMO 2 message MUST be a full OMEMO 2 message with a payload (never
   an empty OMEMO message) whose XEP-0420 envelope carries `<from/>`, `<to/>`
   and `<rpad/>` as XEP-0384 requires, and `<time/>` stamped when the
   secret is sealed. Its `<content/>` MUST NOT carry a `<body/>`, and a
   receiver MUST refuse an envelope whose `<content/>` does; a receiver
   ignores elements of other namespaces in it.
7. The receiver MUST check the envelope's affixes as XEP-0384 and XEP-0420
   require for a one-to-one message, and more: `<to/>` MUST be present (a
   one-to-one message may leave it out; a secret may not) and name the
   receiver's bare JID, and `<time/>` MUST be present and within five
   minutes of the receiver's clock either way. It MUST refuse a secret whose
   `sid`, `name` or `cipher` does not match the session, the content and the
   `<security/>` element.
8. The receiver SHOULD apply its OMEMO trust policy to the sending device as
   it would to a message: a secret from a device the user has distrusted
   SHOULD be refused.
9. The ratchet consumes the message key: an envelope element opens once per
   receiving device, and a repeated session-initiate with the same element
   will not open again. An initiator that needs a new session sends a new
   secret.
10. An entity that speaks both OMEMO versions MUST use this profile when
    the chat with the responder is encrypted with OMEMO 2 and the responder
    advertises `https://ns.another.im/jingle/jet-omemo/2`, and MUST NOT fall back to
    XEP-0396 there: if it cannot produce this profile's envelope, rule 11
    applies. It uses XEP-0396 when the chat is encrypted with OMEMO 0.3 and
    the responder advertises `urn:xmpp:jingle:jet-omemo:0`, and MAY use it
    in a chat encrypted with OMEMO 2 toward a responder that advertises
    `urn:xmpp:jingle:jet-omemo:0` but not this profile (see Downgrade), but
    MUST NOT write the XEP-0396 key transport to a device on the
    responder's OMEMO 2 device list, or to one proven to speak OMEMO 2:
    such a device gets this profile or no JET.
    XEP-0396 is used with AES-128-GCM.
11. A sender that cannot produce the envelope element (no OMEMO 2 session can
    be built with any of the responder's devices, the user's trust settings
    exclude them all) MUST NOT send the file unencrypted under JET's
    namespace; it may use another way to share the file.
12. A receiver checks the GCM tag over the whole file before it keeps it,
    and a sender seals the whole file, so an implementation that does
    either in memory SHOULD set a size limit and apply it at both ends: a
    sender does not offer a larger file under JET (it may use another way
    to share it), and a receiver refuses a larger offer before it opens the
    secret (an IQ error `<not-acceptable/>`), since opening it spends the
    ratchet's message key. libtacky's limit is 256 MiB, which a phone can
    hold. The limit changes nothing on the wire.

## 7. Implementation Notes

### 7.1 Why not an empty OMEMO 2 message

XEP-0396 uses a payload-less OMEMO 0.3 message whose key material is the
transport key, with the IV in the header. Mapping that onto OMEMO 2 would
have the receiver treat a payload-less element as a key transport only when
it arrives inside a `<security/>`, while XEP-0384 defines the same element as
an empty OMEMO message whose material is fixed and whose purpose is session
management. Implementations that process such elements generically (healing,
heartbeats, key-exchange acknowledgement) would act on it, and there is no
header field for the IV. An ordinary OMEMO 2 message carrying an XEP-0420
envelope needs nothing new from OMEMO 2, and its affixes bind the secret to
the two parties and to a time without further work.

### 7.2 Why bind sid, name and cipher

The `<security/>` element and its attributes are not protected: they travel
in clear in the Jingle stanza. The secret element repeats what matters about
them inside the authenticated envelope, so that a server cannot take a
secret from one session-initiate and place it into another session or
content, nor change the cipher identifier (for example to make a receiver
use a 32-byte key as a 16-byte one).

### 7.3 Relation to XEP-0391's registry of envelope elements

XEP-0391 identifies the envelope by the `type` attribute. XEP-0396 uses the
namespace of the OMEMO 0.3 element as that type. This profile uses its own
namespace instead of `urn:xmpp:omemo:2`, because the envelope element alone
does not say how the transport secret is found in it: the type names the
profile, and the profile names the OMEMO version.

## 8. Security Considerations

- **End-to-end protection.** The file's confidentiality and integrity rest
  on AES-GCM under a key only the two parties' devices (and the sender's own
  other devices) obtain from OMEMO 2. A receiver MUST NOT keep or show a file
  whose GCM tag does not verify.
- **Metadata.** As with XEP-0391 in general, the file's name, size, media type
  and any thumbnail named in the XEP-0234 description travel in clear in the
  Jingle signalling. Implementations SHOULD NOT name a thumbnail in a JET
  offer (fetching it would show the picture to the server). A `<hash/>` of
  the plaintext in the description would let the server confirm a file it
  already knows; implementations SHOULD hash the bytes that cross (the
  ciphertext and tag), or name no hash, since the GCM tag already proves the
  file.
- **Binding.** The envelope's `<from/>` and `<to/>` bind the secret to the two
  accounts, its `<time/>` limits replay, and the `sid`, `name` and `cipher`
  attributes bind it to one content of one session (7.2). A receiver that
  skipped these checks would accept a secret replayed into a session the
  attacker controls the transport of; the AES-GCM tag alone does not prevent
  this, since the attacker does not need to know the key to relay ciphertext.
- **Replay to another device.** The envelope's `<to/>` names the recipient's
  account, not one of its devices, and the time window is five minutes either
  way. Within that window a server can deliver a copy of a session-initiate it
  carried to another device of the same account (the secret is encrypted to
  every device of the account), which opens it as a fresh offer. The device
  that took the original cannot prevent this. A receiver SHOULD refuse a
  session-initiate whose `sid` and sender's full JID it has already seen
  within the window (libtacky remembers them for ten minutes); the residual is
  that another device of the account may receive the same file a second time,
  under the same key, with the same sender. XEP-0396 has no `<time/>` and so
  no time bound at all: under OMEMO 0.3 such a replay works on any device of
  the account that has not yet opened that key transport, however late.
- **Downgrade.** An attacker who controls the server can remove
  `https://ns.another.im/jingle/jet-omemo/2` from the capabilities a client sees, steering
  it to XEP-0396 (still end-to-end encrypted, under OMEMO 0.3) or, where
  neither profile is left, to whatever the client does without JET. A client
  SHOULD apply the protection against OMEMO version downgrade it applies to
  messages (for example, not writing OMEMO 0.3 to a device proven to speak
  OMEMO 2), and SHOULD NOT fall back to an unencrypted transfer in a chat
  encrypted with OMEMO. A sender never steps down to XEP-0396 on its own
  account toward a device that advertises this profile in a chat encrypted
  with OMEMO 2 (rule 10); toward a device that advertises XEP-0396 alone it
  may, which is the downgrade an attacker who edits capabilities can still
  cause, and the file then stays end-to-end encrypted under OMEMO 0.3. The
  XEP-0396 key is never written to a device on the responder's OMEMO 2
  device list or proven to speak OMEMO 2 (rule 10), so the downgrade reaches
  only devices that never showed OMEMO 2.
- **Trust.** The trust the user placed in the sending device is the trust
  the received file deserves; clients SHOULD show it as they show it for a
  message, and SHOULD NOT fetch a file from a device the user does not trust
  without asking.
- **The description.** The XEP-0234 `<file/>` (name, media type, size) is
  not authenticated. A receiver SHOULD NOT let the offered media type or
  name decide how the file is shown or opened as if the encryption vouched
  for them.
- **The transport.** JET protects the file, not the Jingle transport.
  Addresses exchanged in ICE candidates, for example, are visible to the
  server. A transport with its own encryption, such as the DTLS of XEP-0343's
  WebRTC data channel, can be authenticated by sealing its DTLS fingerprint
  with OMEMO (libtacky does so under its own feature
  `https://ns.another.im/jingle/dtls-omemo/0`, as one-to-one calls do with the
  `http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification` draft); that
  is outside this document.

## 9. IANA Considerations

This document requires no interaction with the Internet Assigned Numbers
Authority (IANA).

## 10. XMPP Registrar Considerations

### 10.1 Protocol Namespaces

If accepted, the XMPP Registrar shall include `urn:xmpp:jingle:jet-omemo:2`
(replacing `https://ns.another.im/jingle/jet-omemo/2`) in its registry of protocol
namespaces.

### 10.2 Namespace Versioning

The version number in the namespace is that of OMEMO it profiles; if the
protocol changes incompatibly, a new namespace will be used.

## 11. XML Schema

```xml
<?xml version='1.0' encoding='UTF-8'?>

<xs:schema
    xmlns:xs='http://www.w3.org/2001/XMLSchema'
    targetNamespace='https://ns.another.im/jingle/jet-omemo/2'
    xmlns='https://ns.another.im/jingle/jet-omemo/2'
    elementFormDefault='qualified'>

  <xs:element name='secret'>
    <xs:complexType>
      <xs:simpleContent>
        <xs:extension base='xs:base64Binary'>
          <xs:attribute name='sid' type='xs:string' use='required'/>
          <xs:attribute name='name' type='xs:string' use='required'/>
          <xs:attribute name='cipher' type='xs:anyURI' use='required'/>
        </xs:extension>
      </xs:simpleContent>
    </xs:complexType>
  </xs:element>

</xs:schema>
```

## 12. Acknowledgements

The construction follows XEP-0391 and XEP-0396 by Paul Schaub, and the
OMEMO 2 and XEP-0420 work of their authors.
