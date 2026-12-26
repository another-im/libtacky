# The call SAS commitment (`https://ns.another.im/jingle/sas-commit/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/jingle/sas-commit/0` (children of XEP-0353 `<propose/>` and `<proceed/>`, and of a XEP-0166 `<jingle action='session-initiate'/>`) |
| **Status** | Implemented |
| **Since** | v1.3.5 |
| **Code** | `tacky/xmpp/calls/emoji.tcl` (`SasCertificate`, `SasJmiElements`, `NoteSasCommit`, `NoteSasNonce`, `CheckSasBinding`, `CheckOwnBinding`, `UpdateSecurity`), `tacky/xmpp/calls/fingerprints.tcl` (`OpenFingerprints`), `tacky/xmpp/encryption/sas.tcl` (`calls_sas_nonce`, `calls_sas_commitment`, `calls_sas_committed`), tacky-media's `tacky_media_generate_certificate` and `tacky_media_peer_config.certificate` (ABI 1.9) |
| **Disco feature** | none: the elements are offered and the older SAS is the fallback |
| **Depends on** | XEP-0353, XEP-0166, XEP-0167, XEP-0320 |

## 1. Purpose

A one-to-one call's short authentication string (calls.tcl, "The SAS")
is read aloud to catch a DTLS fingerprint swapped in the signalling. The
older one is seven emoji, 42 bits, over the two sides' fingerprints alone,
and a party in the middle chooses its own fingerprints after it has seen
the others': with a callee that keeps one certificate it matches the two
codes in about 2^21 tries, and in any case it can grind a certificate of
its own against a code that is fixed already.

Here each side fixes everything its half of the code depends on before
it learns anything the other side chooses at random, ZRTP's way: the
caller commits to a nonce and to the fingerprint of a certificate made for
the call before its peer connection exists; the callee answers with its
own nonce and the fingerprint of its own certificate, made the same way;
only then does the caller reveal its nonce. A party in the middle has to
commit to its own fingerprints before it sees a nonce, so no certificate
it can make afterwards changes the code: its eight emoji (48 bits) match
by chance, one in 2^48.

## 2. Wire format

The caller makes a DTLS certificate for the call (tacky-media's
`tacky_media_generate_certificate`, ABI 1.9) and a fresh nonce, 32 random
bytes written as 64 lower-case hex digits. Its `<propose/>` carries the
commitment: SHA-256, as lower-case hex, over the nonce's text, a newline
(`\n`) and the certificate's SHA-256 fingerprint normalised (its hex
digits alone, upper case):

```xml
<propose xmlns='urn:xmpp:jingle-message:0' id='…'>
  <description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/>
  <commit xmlns='https://ns.another.im/jingle/sas-commit/0' hash='sha-256'>9f…(64 hex)</commit>
</propose>
```

A callee that understands it, and can make its certificate ahead, makes
one and answers in its `<proceed/>` with a nonce of its own and that
certificate's fingerprint:

```xml
<proceed xmlns='urn:xmpp:jingle-message:0' id='…'>
  <nonce xmlns='https://ns.another.im/jingle/sas-commit/0'>3c…(64 hex)</nonce>
  <fingerprint xmlns='https://ns.another.im/jingle/sas-commit/0' hash='sha-256'>AB:CD:…</fingerprint>
</proceed>
```

Each side makes its peer connection with its own certificate, so its
descriptions carry exactly the fingerprint it bound. The caller reveals
its nonce as a child of the session-initiate's `<jingle/>`:

```xml
<jingle xmlns='urn:xmpp:jingle:1' action='session-initiate' sid='…' initiator='…'>
  <content …/>
  <reveal xmlns='https://ns.another.im/jingle/sas-commit/0'>a1…(64 hex)</reveal>
</jingle>
```

## 3. Rules

- The callee, at the session-initiate (its fingerprints opened, when OMEMO
  sealed them): the description's fingerprints must be one, and SHA-256
  over the revealed nonce, a newline and that fingerprint must be the
  commitment. A mismatch, or no reveal after a commitment it answered,
  fails the call closed (session-terminate `security-error`): a server
  that stripped the reveal would otherwise force the older code.
- The caller, at the session-accept (and any later description or
  transport-info): the callee's fingerprints must be the one its proceed
  bound, or the call fails closed the same way.
- Each side checks its own description too: a fingerprint other than the
  one it bound (a backend that did not use the certificate) fails the
  call rather than show a code over it.
- The committed SAS: SHA-256 over the lines `tacky-sas-commit/0`, every
  fingerprint of both sides normalised (each side's deduplicated, then all
  sorted), and the two nonces sorted, joined by `\n`; the first 48 bits,
  read six at a time, are eight indices into the same sixty-four emoji.
  Order-free, so both ends compute the same eight.
- No commitment in the propose, or no nonce and fingerprint in the
  proceed: neither side goes further, and both show the older seven.
  `<Security>` and the call's row say which (`sas_committed`), so a host
  shows the older code as weaker. A side whose media backend cannot make
  its certificate ahead (a host's or a page's own peer connection) sends
  none of it. A server stripping the commitment from the propose gets
  both sides there, visibly.
- A propose to several devices of the callee carries one commitment; the
  device that proceeds sends its nonce and fingerprint. Group-call legs
  (no JMI), Matrix calls and a gateway's calls carry none.

## 4. Version history

- v1.3.5: first version (the audit of 2026-12-07, M5/E4).
