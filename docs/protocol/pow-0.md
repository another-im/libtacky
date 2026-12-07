# Proof of work before an anonymous session (`https://ns.another.im/pow/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/pow/0` (an element among the pre-authentication `<stream:features/>`) |
| **Status** | Implemented (the client side; the server is anotherim-server's `mod_guests` over `mod_register_pow`) |
| **Since** | v1.3.0-rc1 |
| **Code** | `tacky/xmpp/session/sasl.tcl` (`NS_POW`, `Begin`, `Start`, `PowLabel`, `PowBegin`, `PowSolved`, `PowFailed`, `PowFailure`, `POW_DEADLINE_MS`, `POW_MAX_DIGITS`), `tacky/xmpp/modules/hashcash.tcl` (`::tacky::hashcash::solve`, `problem`), `tacky/xmpp/modules/connection.tcl` (the codes `POW_REQUIRED`, `POW_REJECTED`, the `pow` events) |
| **Disco feature** | none: the stream feature is the offer |
| **Depends on** | RFC 6120 SASL or XEP-0388 SASL2, RFC 4505 ANONYMOUS; the hashcash of XEP-0158's SHA-256 proof of work (`mod_register_pow`) |

## 1. Purpose

A server that lets guests in with SASL ANONYMOUS (a MUX room's guests)
makes each new session cost some CPU, as `mod_register_pow` does for
in-band registration, so a flood of anonymous accounts is expensive. The
challenge is bound to the one stream that receives it.

## 2. Wire format

Beside the mechanisms, before authentication:

```xml
<stream:features>
  <mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>
    <mechanism>ANONYMOUS</mechanism>
  </mechanisms>
  <pow xmlns='https://ns.another.im/pow/0' algo='sha-256' prefix='PREFIX'>SUFFIX</pow>
</stream:features>
```

- `algo`: the digest; `sha-256` (the default when absent) is the only one.
- `prefix`: issued by the server for this stream alone; required.
- The text: SUFFIX, lower-case hex digits.

The answer is the ANONYMOUS trace (RFC 4505), UTF-8:
`pow:PREFIX:SUFFIX:COUNTER`, where COUNTER is a decimal number such that
the hex SHA-256 of PREFIX followed by COUNTER ends with SUFFIX. It goes as
`<auth mechanism='ANONYMOUS'>` (base64) or, over SASL2, as the
`<initial-response/>` of `<authenticate mechanism='ANONYMOUS'/>`. Without
`<pow/>` the trace stays empty (`=`).

## 3. Processing (client)

- Only an anonymous session (`-anonymous 1`) reads it; a password sign-in
  ignores it.
- Refused before any work, the session ending with the condition
  `pow-required`: another `algo`, no `prefix`, a SUFFIX that is no hex or
  longer than `POW_MAX_DIGITS` (8), no solver in the build.
- Solved in event-loop slices (`::tacky::hashcash::solve`) under
  `POW_DEADLINE_MS` (90 s), the connect watchdog held meanwhile; the host
  hears `pow` events (`solving`, `progress` every 500 ms, `solved`,
  `failed`). Past the deadline: `pow-required`.
- After a solution was sent, a `<failure/>` of `not-authorized`, or one
  whose text names the proof of work, ends with `pow-rejected`; any other
  failure (a guest cap's `temporary-auth-failure`) takes the usual way and
  is retried when passing. A `<failure/>` whose text says "proof of work
  required" to a session that sent none ends with `pow-required`.
- It proves nothing and carries no secret, so the clear-text and
  certificate-exception rules for credentials do not apply to it.

## 4. Security

The prefix is the server's for this stream, so a solution cannot be
replayed on another stream or relayed to another server. The cap on the
difficulty keeps a hostile server from making a guest burn the whole
deadline on every attempt.
