# The call SAS commitment (`https://ns.another.im/jingle/sas-commit/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/jingle/sas-commit/0` (children of XEP-0353 `<propose/>` and `<proceed/>`, and of a XEP-0166 `<jingle action='session-initiate'/>`) |
| **Status** | Implemented |
| **Since** | v1.3.5 |
| **Code** | `tacky/xmpp/modules/calls.tcl` (`SasJmiElement`, `NoteSasCommit`, `NoteSasNonce`, `CheckSasReveal`, `UpdateSecurity`, `OnLocalDescription`), `tacky/xmpp/modules/sas.tcl` (`calls_sas_nonce`, `calls_sas_commitment`, `calls_sas_committed`) |
| **Disco feature** | none: the elements are offered and the older SAS is the fallback |
| **Depends on** | XEP-0353, XEP-0166, XEP-0167, XEP-0320 |

## 1. Purpose

A one-to-one call's short authentication string (calls.tcl, "The SAS")
is read aloud to catch a DTLS fingerprint swapped in the signalling. The
older one is seven emoji, 42 bits, over the two sides' fingerprints alone:
a party in the middle that knows the callee's fingerprint ahead (a client
that keeps one certificate) can choose both of its own after the caller's
is out, and match the two codes with about 2^21 tries. The commitment
makes the caller fix its share before it sees the callee's, ZRTP's way,
and the code grows to eight emoji, 48 bits; the middle is left grinding a
certificate against a fixed code, 2^48 tries during the call's setup.

## 2. Wire format

The caller's `<propose/>` carries a commitment to a fresh nonce, 32
random bytes written as 64 lower-case hex digits; the commitment is
SHA-256 over that hex text, as hex:

```xml
<propose xmlns='urn:xmpp:jingle-message:0' id='…'>
  <description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/>
  <commit xmlns='https://ns.another.im/jingle/sas-commit/0' hash='sha-256'>9f…(64 hex)</commit>
</propose>
```

A callee that understands it answers in its `<proceed/>` with a nonce of
its own (same form), and only then:

```xml
<proceed xmlns='urn:xmpp:jingle-message:0' id='…'>
  <nonce xmlns='https://ns.another.im/jingle/sas-commit/0'>3c…(64 hex)</nonce>
</proceed>
```

The caller, having the callee's nonce, reveals its own as a child of the
session-initiate's `<jingle/>`:

```xml
<jingle xmlns='urn:xmpp:jingle:1' action='session-initiate' sid='…' initiator='…'>
  <content …/>
  <reveal xmlns='https://ns.another.im/jingle/sas-commit/0'>a1…(64 hex)</reveal>
</jingle>
```

## 3. Rules

- The callee checks SHA-256 of the revealed text against the commitment
  before either fingerprint counts. A reveal that does not match, or none
  after a commitment it answered with a nonce, fails the call closed
  (session-terminate `security-error`): a server that stripped the reveal
  would otherwise force the older code.
- The committed SAS: SHA-256 over the lines `tacky-sas-commit/0`, every
  fingerprint of both sides normalised (hex digits, upper case; each side's
  deduplicated, then all sorted), and the two nonces sorted, joined by
  `\n`; the first 48 bits, read six at a time, are eight indices into the
  same sixty-four emoji. Order-free, so both ends compute the same eight.
- No commitment in the propose, or no nonce in the proceed: neither side
  goes further, and both show the older seven. `<Security>` and the call's
  row say which (`sas_committed`), so a host shows the older code as
  weaker. A server stripping the commitment from the propose gets both
  sides there, visibly.
- A propose to several devices of the callee carries one commitment; the
  device that proceeds sends its nonce. Group-call legs (no JMI), Matrix
  calls and a gateway's calls carry none.

## 4. Version history

- v1.3.5: first version (the audit of 2026-12-07, M5/E4).
