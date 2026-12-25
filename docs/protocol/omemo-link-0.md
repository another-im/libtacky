# OMEMO verification through a device link (`https://ns.another.im/omemo-link/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/omemo-link/0` (PEP node and `<claim/>` element); the link's `omemo`, `ofp` and `osec` URI parameters |
| **Status** | Implemented. features.md: 🔵 MOSTLY (not tried on two phones by hand) |
| **Since** | libtacky v1.0.0-beta7 |
| **Code** | `tacky/xmpp/modules/omemolink.tcl`, `tacky/xmpp/modules/account.tcl` (`LoginUri`, `LinkToken`, `add_from_uri`) |
| **Disco feature** | `https://ns.another.im/omemo-link/0+notify` (omemolink.tcl constructor, `caps addFeature`) |
| **Depends on** | RFC 5122 / XEP-0147 URIs, XEP-0163 PEP, XEP-0223 private PEP, XEP-0384 OMEMO, XEP-0484 (FAST, the link's token) |

## 1. Purpose and requirements

An account already signed in on one device (the *showing* device) can add a
second device by a QR code (`account link_device`; the second device, the
*scanning* one, runs `account add_from_uri`). The code travels from screen
to camera and never through the server, so it can carry a verification:
after the link, both devices hold the other's OMEMO identity as verified by
the user, without comparing fingerprints by hand.

Requirements: the server must never be able to make either device verify a
key the server chose; a link without the OMEMO part still signs in and
verifies nothing; a link's secret is single use.

## 2. Version history

- `:0` (v1.0.0-beta7): the only version. Never existed under an older prefix.

## 3. Wire format

### 3.1 The link

The device link is an `xmpp:` URI with the `login` query type
(`account.tcl:LoginUri`):

```
xmpp:alice@example.org?login;token=<t>;ua=<ua>;mech=<mech>[;ws=<url>][;way=tor|i2p|proxy]
    [;omemo=<device id>;ofp=<fingerprint>;osec=<secret>]
```

| parameter | value |
|---|---|
| `omemo` | the showing device's OMEMO device id, 1..2^31-1 |
| `ofp` | its identity key's fingerprint, lowercase hex, at least 64 digits (as `omemo trust_list` shows it) |
| `osec` | a one-time secret, 32 random bytes, base64url without padding |

`way` (since 1.5.0) says that the showing device does not reach the server
directly, and how: `tor`, `i2p` or `proxy`, never the proxy's address or
login. A new word is of 1 to 16 lowercase letters and digits; a link with
any other is refused, and a word a reader does not know still means "not
directly".

The three go together: a link with some but not all of them is refused
("the link's OMEMO verification is incomplete"); a malformed one is refused
too (`account.tcl:LoginUri parse`). The showing device includes them only
when it has an OMEMO identity (`account.tcl:LinkToken`,
`omemolink.tcl:offer`).

### 3.2 The claim

The scanning device publishes one item to its account's own PEP node
`https://ns.another.im/omemo-link/0`, item id its own device id
(`omemolink.tcl:SendClaim`):

```xml
<iq type='set' id='p1'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='https://ns.another.im/omemo-link/0'>
      <item id='4711'>
        <claim xmlns='https://ns.another.im/omemo-link/0'
               device='4711'
               fp='3f9c...a07e'
               for='1234'
               mac='Zm9vYmFy...='/>
      </item>
    </publish>
    <publish-options>
      <x xmlns='jabber:x:data' type='submit'>
        <field var='FORM_TYPE' type='hidden'>
          <value>http://jabber.org/protocol/pubsub#publish-options</value>
        </field>
        <field var='pubsub#persist_items'><value>true</value></field>
        <field var='pubsub#max_items'><value>16</value></field>
        <field var='pubsub#send_last_published_item'><value>never</value></field>
        <field var='pubsub#access_model'><value>whitelist</value></field>
      </x>
    </publish-options>
  </pubsub>
</iq>
```

| attribute | value |
|---|---|
| `device` | the scanning device's OMEMO device id (B) |
| `fp` | B's identity fingerprint (FB), lowercase hex |
| `for` | the showing device's id from the link (D) |
| `mac` | base64 of HMAC-SHA-256(secret, `"https://ns.another.im/omemo-link/0" NUL account NUL D NUL B NUL FB`), 32 bytes |

`account` is the account's bare JID; the integers are written in decimal;
the message is UTF-8 (`omemolink.tcl:Mac`).

The showing device retracts the item once it has used it
(`omemolink.tcl:Retract`).

## 4. Node and configuration

| | |
|---|---|
| node | `https://ns.another.im/omemo-link/0` on the account's own PEP service |
| item id | the claiming device's OMEMO device id |
| access model | `whitelist` (XEP-0223) |
| persist_items | `true` |
| max_items | `16` |
| send_last_published_item | `never` |
| notify | `+notify` in our caps; events taken from our own account only (`pubsub handler -own-only`) |

The options go as publish-options; a server answering
`precondition-not-met` gets the node configured and the publish tried again
(`pubsub.tcl:publishPrivate`, `OnPrivatePublished`). A server without PEP or
without publish-options gets no claim (`feature-not-implemented`): the link
then verifies the showing device on the scanning one only.

## 5. Processing

### 5.1 Showing device

- `offer`: draws 32 random bytes, keeps them in the account's store (module
  `omemo_link`, key `offer/<hex of the first 8 bytes>`, with the creation
  time in microseconds), so a link used after a restart still verifies. At
  most 8 offers are kept (the oldest dropped), each for 86400 s
  (`omemolink.tcl:offer`, `Offers`).
- Reads the node at `<Ready>` and on each event (`OnReady`, `OnItems`,
  `OnEvent`). For each `<claim/>` (`Claim`):
  1. a claim whose `for` is not this device's id is not ours: skipped
     silently;
  2. `device` must be a valid device id other than ours, `fp` a valid
     fingerprint, `mac` base64 of exactly 32 bytes; else logged and ignored
     (the item id is not compared with `device`: the MAC binds `device`);
  3. the MAC is recomputed under every kept offer and compared in constant
     time (`tacky::crypto::equal`); no match: logged and ignored;
  4. a match spends the offer (deleted from the store) and retracts the
     item; device B waits in memory until OMEMO has pinned a key for it.
- `Settle`/`Decide`: once a key is pinned for B (fetched through
  `omemo FetchBundle` under every profile our device lists name it), it is
  compared with FB. Equal: `omemo trust -state trusted` and
  `omemo <LinkVerified> -role shown`; different: nothing is verified and
  `omemo <LinkVerifyFailed> -reason key_mismatch -role shown`.

### 5.2 Scanning device

- `expect D F S` (called from `account add_from_uri`): keeps
  `{device fingerprint secret created}` in the store under key `expect`
  (`omemolink.tcl:expect`); it expires after 86400 s (`Expected`).
- `Settle`: once OMEMO pinned a key for our device D (under its bundle's
  signature, `omemo.tcl:SetBundle`), it is compared with F (`Decide`, role
  `scanned`). Different: `<LinkVerifyFailed>` and the expectation is
  dropped; no claim is published. Equal: D is trusted, the expectation is
  marked verified, and only then the claim is published (`SendClaim`).
- The expectation goes when the publish succeeds (`OnPublished`); a failed
  publish is retried at the next connection (`OnReady` -> `OnSelfReady`).

Both sides re-run `Settle` on `omemo:<SelfReady>`, when our own device list
and keys settle.

## 6. Business rules

- The verification is the user's own (`omemo trust`, not `-blind`): it ends
  blind trust for our devices and is synced to our other devices through
  [omemo-trust-0.md](omemo-trust-0.md).
- One link, one use: a matched offer is deleted at once; a replayed claim
  finds no offer.
- `<LinkVerified>` is followed by `<TrustChanged>` and `<TrustList>` as for
  any verification.

## 7. Security considerations

- The secret exists only in the QR code and the showing device's store, so
  a claim with a valid MAC was made by whoever read the code, and names that
  device's key. The showing device's key was in the code itself.
- The server can: replay a claim (the offer is spent, nothing happens);
  withhold or delete it (the showing device verifies nothing); serve another
  key for either device (`key_mismatch`, nothing verified). It cannot make
  a device verify a key it chose.
- The node is whitelist-only, and claims are read from our own account's
  PEP service only (`-own-only`); a stranger's `<event/>` is dropped.
- Whoever photographs the code also holds the account's FAST token, which is
  the larger loss; the OMEMO part adds nothing to it.
- The secret is never logged; the store holding offers is the account's
  encrypted store.

## 8. Interoperability

Other clients do not read the link's `omemo`/`ofp`/`osec` parameters (the
`login` query type is ours) nor the node. A claim item left on the server
(for example when the showing device never returns) is visible only to the
account's own devices and is ignored by other clients.
