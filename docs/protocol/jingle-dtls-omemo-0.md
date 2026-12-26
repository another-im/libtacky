# Sealed DTLS fingerprints for direct file transfers (`https://ns.another.im/jingle/dtls-omemo/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/jingle/dtls-omemo/0` (a disco feature only; no element of this namespace is ever sent). The sealed element itself is `<fingerprint xmlns='http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification'/>`. |
| **Status** | Implemented. features.md: 🔵 MOSTLY |
| **Since** | libtacky v1.1.0-beta1 (commit 17ae9a75, not yet in a tag) |
| **Code** | `tacky/xmpp/files/direct/datachannel.tcl` (`SealTransport`), `tacky/xmpp/calls/jingleseal.tcl` (`jingle_seal_transport`, `jingle_open_transport`), `tacky/xmpp/encryption/omemo/omemo.tcl` (`encrypt`, `encrypt_content`, `decryptElement`) |
| **Disco feature** | `https://ns.another.im/jingle/dtls-omemo/0`, added by `jinglefile.tcl:constructor` when `HaveSeal` holds |
| **Depends on** | XEP-0166, XEP-0176, XEP-0234, XEP-0320, XEP-0343, XEP-0384 (OMEMO 0.3 and OMEMO 2), XEP-0420; the OMEMO-verified DTLS draft calls use; [JET-OMEMO 2](jingle-jet-omemo-2.md) for the profile choice |

## 1. Purpose and requirements

A Jingle file transfer over a WebRTC data channel (XEP-0343) is protected by
DTLS, authenticated only by the fingerprint in the Jingle signalling. A
server on the path can replace that fingerprint and sit in the middle of the
handshake. One-to-one calls already defend against this by sealing the
fingerprint with OMEMO (the `dlts-srtp-verification` draft that
Conversations, Dino and Monal speak), with the OMEMO devices announced in
Jingle Message Initiation. A file transfer has no JMI, so it needs another
way to learn that the peer device wants its fingerprint sealed.

This feature is that signal: a device advertising
`https://ns.another.im/jingle/dtls-omemo/0` seals its own data-channel DTLS fingerprints
and requires the peer's sealed. Requirements:

- the server cannot replace a data-channel fingerprint unnoticed between two
  devices that both advertise the feature;
- sealing does not depend on the chat's OMEMO switch, and applies under JET
  too (the file bytes are end-to-end already; the session's DTLS is not);
- a peer that does not advertise the feature gets plain fingerprints, as
  before.

## 2. Version history

- `:0` (v1.1.0-beta1): first and only version.

## 3. Wire format

The element is the calls draft's. Inside the `<transport
xmlns='urn:xmpp:jingle:transports:ice-udp:1'/>` that XEP-0343 wraps, the
plain `<fingerprint xmlns='urn:xmpp:jingle:apps:dtls:0'/>` is replaced by
one in the draft's namespace, with the same `hash` and `setup` attributes,
holding an OMEMO `<encrypted/>` whose plaintext is the fingerprint text
(`jingleseal.tcl:jingle_seal_transport`):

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
      <transport xmlns='urn:xmpp:jingle:transports:webrtc-datachannel:1'
                 sctp-port='5000' max-message-size='262144'>
        <transport xmlns='urn:xmpp:jingle:transports:ice-udp:1' ufrag='8hhy' pwd='asd88fgpdd777uzjYhagZg'>
          <fingerprint xmlns='http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification'
                       hash='sha-256' setup='actpass'>
            <encrypted xmlns='eu.siacs.conversations.axolotl'>
              <header sid='27183'>
                <key rid='31415'>...</key>
                <iv>...</iv>
              </header>
              <payload>...</payload>
            </encrypted>
          </fingerprint>
          <candidate .../>
        </transport>
      </transport>
    </content>
  </jingle>
</iq>
```

The `<encrypted/>` is one of two profiles (`datachannel.tcl:SealTransport`,
`SealProfile`):

- **OMEMO 2** (`urn:xmpp:omemo:2`) when this build speaks JET-OMEMO 2
  (`HaveJet2`), the peer device advertises `https://ns.another.im/jingle/jet-omemo/2`,
  and the chat writes OMEMO 2 (`omemo ChatProfiles`). The fingerprint text is
  the `<body xmlns='jabber:client'/>` of the XEP-0420 envelope
  (`omemo.tcl:encrypt_content`).
- **OMEMO 0.3** (`eu.siacs.conversations.axolotl`) otherwise, its payload the
  fingerprint text, exactly as a call seals it (`omemo.tcl:encrypt`).

The same sealing applies to every Jingle action that carries a data-channel
transport: `session-initiate`, `session-accept`, and the `transport-replace`
and `transport-accept` of a data-channel retry (`datachannel.tcl:OnLocalDescription`
calls `WithSealed` for each).

## 4. Node and configuration

Not applicable: no PEP node; the feature is read from the peer resource's
XEP-0115 capabilities (`peers.tcl:PeerFeatures`).

## 5. Processing

**Advertising.** `peers.tcl:HaveSeal`: the client has the omemo module
(not the call tier's client) and the OMEMO native extension is present.

**Whether a session seals** (`peers.tcl:SealWanted`): this build can seal
and the peer's full JID advertises the feature. The chat's OMEMO switch is
not consulted. A session also seals once a sealed fingerprint has been
received from the peer (`OpenSealed` sets `seal 1`).

**Sending** (`datachannel.tcl:WithSealed`): a data-channel transport is sealed
before it is sent. Keys still being fetched (`TACKY_OMEMO_NOT_READY`) hold it
up to `SEAL_WAIT_STEPS` (20) steps of `SEAL_WAIT_STEP_MS` (250 ms); any other
failure, or running out of steps, ends the session `security-error`, and a
send falls back to upload.

**Receiving** (`datachannel.tcl:OpenSealed`, over `jingleseal.tcl:jingle_open_transport`),
for every ice-udp transport inside a data-channel transport:

1. a transport with both a plain and a sealed fingerprint fails when the
   session seals (the peer advertises the feature);
2. a sealed fingerprint when this build has no OMEMO fails;
3. the `<encrypted/>` is opened with `omemo decryptElement` under a message's
   rules (same sessions, trust, healing); one that does not open fails;
4. a seal from a device the user marked `untrusted` or `compromised` fails;
5. the plaintext must match `^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2})+$`, else it
   fails; it is put back as a plain `urn:xmpp:jingle:apps:dtls:0`
   fingerprint for the media backend;
6. transports sealed by two different devices fail;
7. a sealed transport beside an unsealed one fails;
8. when the session seals and nothing was sealed, it fails ("the device
   advertises sealed DTLS but sent its fingerprint unsealed").

A failure ends the session with `session-terminate` `<security-error/>`
(`HandleSessionInitiate` and the other callers). A sealed fingerprint is
opened from any peer, whether or not it advertises the feature. The sealing
device and its trust are kept on the session (`dtls_device`, `dtls_trust`).

## 6. Business rules

1. A device MUST NOT advertise the feature unless it can seal and open OMEMO
   elements.
2. With a peer that advertises it, every data-channel fingerprint MUST be sent
   sealed, and never both sealed and plain.
3. A receiver MUST refuse a plain fingerprint from a peer that advertises it.
4. The profile is OMEMO 2 only where the peer advertises JET-OMEMO 2 and the
   chat writes OMEMO 2; otherwise OMEMO 0.3.
5. SOCKS5 and IBB transports carry no DTLS fingerprint and are not affected.

## 7. Security considerations

- The server still sees the session's metadata (file name, size, hash, ICE
  candidates); only the fingerprint is protected.
- The server can strip the disco feature from the peer's capabilities. Then
  plain fingerprints are exchanged, as with a peer that does not speak the
  feature. Within a JET transfer the file stays end-to-end encrypted anyway.
- A device the server adds to the account's OMEMO device list can seal; the
  trust recorded with the session is what a host may show.
- OMEMO 2 seals are consumed by the ratchet: a replayed sealed element does
  not open twice.

## 8. Interoperability

Conversations, Dino, Monal and older libtacky builds do not advertise the
feature and receive plain fingerprints. A sealed fingerprint from any of
them (were they to send one) is opened and answered sealed. Calls are not
affected by this feature: they use JMI's device announcement (calls.tcl).
