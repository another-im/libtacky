# A gateway's call SAS (`https://ns.another.im/jingle/gateway-sas/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/jingle/gateway-sas/0` (a payload of a XEP-0166 `session-info`) |
| **Status** | Implemented (read; tackygram writes it) |
| **Since** | v1.1.15 (under the `urn:tacky:` prefix until v1.3.0-beta4) |
| **Code** | `tacky/xmpp/calls/jinglenodes.tcl` (`NS_GW_SAS`), `tacky/xmpp/calls/emoji.tcl` (`HandleGatewaySas`, `GatewayAsked`, `TakeGatewaySas`, `LearnGateway`, `SasFields`), `tacky/xmpp/calls/holdmute.tcl` (`HandleSessionInfo`), `tacky/xmpp/calls/calls.tcl` (the file header's "A gateway's SAS") |
| **Disco feature** | none |
| **Depends on** | XEP-0166, XEP-0167, XEP-0320 (DTLS-SRTP); a disco#info identity of category `gateway` on the peer's domain |

## 1. Purpose

A call to a gateway's user (a Telegram user behind tackygram) has its DTLS
leg end at the gateway, not at the person. Our own SAS (seven emoji over
the two DTLS fingerprints) covers only that leg, which nobody on the
other network can compare. The person compares the emoji their own
network shows for the call's key (Telegram's four); the gateway sends
those so both sides see the same.

## 2. Wire format

```xml
<iq type='set' from='123@telegram.example/tg' to='alice@example.org/phone' id='s1'>
  <jingle xmlns='urn:xmpp:jingle:1' action='session-info' sid='SID'>
    <sas xmlns='https://ns.another.im/jingle/gateway-sas/0' network='telegram'>
      <emoji>😀</emoji>
      <emoji>🐶</emoji>
      <emoji>🍎</emoji>
      <emoji>🚗</emoji>
    </sas>
  </jingle>
</iq>
```

- `<sas/>` is the session-info's only child.
- 1 to 8 `<emoji/>`, each 1 to 16 characters; `network` names the other
  network and is not read.

## 3. Processing (receiver)

- A malformed one (no emoji, more than 8, an empty or over-long one) is
  answered `bad-request`; a well-formed one is acknowledged at once.
- It becomes the call's SAS only when the peer's domain is a gateway (its
  disco#info names an identity of category `gateway`, asked once per
  domain and kept) and, since 1.5.0, one the account itself uses: the domain
  is in its roster at subscription `to` or `both`, as after registering
  (XEP-0100), or is its Matrix gateway. Never for a peer with an OMEMO device
  or a call sealed with OMEMO, and only the first one per call. From any other
  peer it changes nothing: what a domain says of itself is written by any
  server on the way, and the emoji are there to find that one out.
- Taken, `calls <Security>` is told again, and `calls list` answers the
  same: `-sas {}` (no indices into our table), `-sas_emoji` the gateway's,
  `-sas_names` empty.
- A gateway's call, the account's own or not, shows no SAS of ours before
  the gateway's comes (they
  would not be comparable), and carries `gateway` (the identity's type).

Nothing of this is sent by libtacky; no feature is advertised.
