# Sealed state items (`https://ns.another.im/sealed/1`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/sealed/1` (a XEP-0477 mechanism); the keys node is [`https://ns.another.im/drafts-keys/0`](drafts-keys-0.md) |
| **Status** | Implemented, 🔵 MOSTLY in docs/features.md |
| **Since** | v1.0.0-alpha5 (as `urn:libtacky:sealed:1`); `https://ns.another.im/sealed/1` since v1.3.0-beta4 (its `urn:` name of README.md's rename table from v1.0.0-alpha7) |
| **Code** | `tacky/xmpp/devices/seal.tcl` (the seal, the keys, re-sealing, `tacky_pte_list`), `tacky/xmpp/devices/pte.tcl` (the XEP-0477 wrapper), `tacky/xmpp/discovery/pubsub.tcl` (`publishPrivate`, `encryptItem`, `openItem`), `ext/crypto/crypto.c` (`box_seal`) |
| **Disco feature** | `urn:xmpp:pte:0` and `https://ns.another.im/sealed/1` (`seal.tcl:constructor`) |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0477, XEP-0384 (the OMEMO identity and device list), [drafts-keys-0.md](drafts-keys-0.md) |

## 1. Purpose and requirements

The account's own state (mute list, pinned messages, drafts, the chat
list's tags and pinned chats, the auto-fetch host list, the per-chat OMEMO
choice, OMEMO trust decisions) lives in private PEP nodes so that every
device of the account sees it. The server must not be able to read that
state, nor to forge, move or alter an item.

OMEMO cannot do this: a ratchet message opens once per device, and these
nodes are read again by every device at every connect (`pte.tcl` header).
So `https://ns.another.im/sealed/1` is a XEP-0477 mechanism of libtacky's own:

- the payload is encrypted once under a fresh content key (AES-256-GCM);
- the content key is sealed (X25519) to a long-lived *seal key* of each
  own device that OMEMO would encrypt to;
- the whole is signed with the publishing device's OMEMO identity key
  (XEdDSA), over the node, the item id, the stamp and every byte of the
  item.

## 2. Version history

- `https://ns.another.im/sealed/1`: since v1.3.0-beta4 (its `urn:` name of README.md's rename table from v1.0.0-alpha7). Introduced in v1.0.0-alpha5 as
  `urn:libtacky:sealed:1`; renamed in v1.0.0-alpha7 with no migration. The
  namespace leads the associated data, so an item sealed under the old name
  does not open under the new one (commit b0e32d92); old items are left on
  the server unread.
- The predecessor envelope, `<draft xmlns='https://ns.another.im/drafts/1'/>`, sealed
  drafts only, with the chat JID as its context and no XEP-0477 wrapper.
  Never written; opened until v1.4.0, refused since: see [drafts-1.md](drafts-1.md).

## 3. Wire format

An item of a sealed node carries, in its payload's place, one XEP-0477
element (`pte.tcl:wrap`, `seal.tcl:seal`):

```xml
<item id='current'>
  <encrypted xmlns='urn:xmpp:pte:0' by='juliet@example.org'
             type='https://ns.another.im/sealed/1'>
    <sealed xmlns='https://ns.another.im/sealed/1' ts='2026-10-21T14:03:07Z' usec='512077'>
      <payload iv='q9XyS1v0m2c3rBQe'>3b0Y…/tag-included…Rw==</payload>
      <key rid='1288811541'>AowW…(envelope v2)…</key>
      <key rid='402317001'>Ap1c…</key>
      <sig by='1288811541'>u3Q3…(64 bytes)…==</sig>
    </sealed>
  </encrypted>
</item>
```

- `by`: the account's bare JID. `type`: `https://ns.another.im/sealed/1`. Exactly one
  child (`pte.tcl:unwrap`).
- `ts`: whole seconds, `%Y-%m-%dT%H:%M:%SZ`. `usec`: 0 to 999999, the
  microseconds in that second. Together they are the *stamp*, an integer in
  microseconds (`seal.tcl:::xmpp::client::pte_seal::stampOf`; a missing
  or malformed `usec` reads as 0, a missing or malformed `ts` as no stamp).
- `<payload iv>`: base64 of a 12-byte IV; the body is base64 of the
  AES-256-GCM ciphertext with its 16-byte tag appended.
- `<key rid>`: one per recipient device (`rid` an OMEMO device id,
  1 to 2^31-1, `isDeviceId`); the body is base64 of the 32-byte content key
  sealed with `tacky::crypto::box_seal` under the label
  `https://ns.another.im/sealed/1 key`.
- `<sig by>`: `by` the signing device id; the body is base64 of a 64-byte
  XEdDSA signature by that device's OMEMO identity key.

The plaintext is the UTF-8 XML of the node's real payload (for example
`<chats xmlns='https://ns.another.im/mute/0'>…</chats>`); each node's spec gives it.

### 3.1 Cryptography

`seal.tcl:::xmpp::client::pte_seal::seal`:

1. A fresh 32-byte content key K and a 12-byte IV.
2. `ct = AES-256-GCM(K, IV, AAD, plaintext)`, with
   `AAD = "https://ns.another.im/sealed/1" 0x00 node 0x00 itemId 0x00 stamp` (`aad`,
   `contextBytes`); `stamp` is the decimal microsecond stamp in ASCII,
   strings in UTF-8.
3. For each recipient `{device, pub}`: `box_seal("https://ns.another.im/sealed/1 key",
   pub, K)`. The envelope (`ext/crypto/crypto.c`, version 2) is
   `0x02 || ephemeral X25519 public key (32) || nonce (12) || tag (16) ||
   ciphertext`; its AES-256-GCM key is HKDF-SHA256(salt = 32 zero bytes,
   IKM = X25519(eph, pub), info = label || eph pub || recipient pub), and
   the label is also its AAD. `box_open` still reads version 1 envelopes
   (info = label alone).
4. The signature is `XEdDSA(identity, M)` (`omemo.tcl:sign`) over
   (`sigMessage`):

   ```
   "https://ns.another.im/sealed/1" 0x00 accountBareJid 0x00 deviceId(u32 BE)
   node 0x00 itemId 0x00 stamp 0x00
   len(IV) IV  len(ct) ct  nKeys
   for each <key/> in document order: rid(u32 BE) len(sealedKey) sealedKey
   ```

   every `len` and `nKeys` a big-endian u32.

So an item copied to another node, under another id or with another stamp,
fails both the AEAD and the signature; recipients cannot be added, dropped
or reordered.

## 4. Node and configuration

A sealed node is a private PEP node on the account's own service, published
with these publish-options (`seal.tcl:::xmpp::client::pte_seal::privateOptions`):

| field | value |
|---|---|
| `pubsub#persist_items` | `true` |
| `pubsub#max_items` | `1` for the single-item lists, `max` for per-chat nodes (drafts) |
| `pubsub#send_last_published_item` | `never` |
| `pubsub#access_model` | `whitelist` |

```xml
<iq type='set' id='p1'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='https://ns.another.im/mute/0'>
      <item id='current'><encrypted xmlns='urn:xmpp:pte:0' …/></item>
    </publish>
    <publish-options>
      <x xmlns='jabber:x:data' type='submit'>
        <field var='FORM_TYPE' type='hidden'>
          <value>http://jabber.org/protocol/pubsub#publish-options</value>
        </field>
        <field var='pubsub#persist_items'><value>true</value></field>
        <field var='pubsub#max_items'><value>1</value></field>
        <field var='pubsub#send_last_published_item'><value>never</value></field>
        <field var='pubsub#access_model'><value>whitelist</value></field>
      </x>
    </publish-options>
  </pubsub>
</iq>
```

`pubsub.tcl:publishPrivate` refuses to publish when the account has no PEP
or no `#publish-options` (XEP-0223 §4: private data must not be stored
then). On `precondition-not-met` it configures the node to these fields
(`max_items` falling back to a number the server takes) and publishes
again, never bare. Each node's namespace is in our caps with `+notify`, so
changes arrive as PEP events; the nodes are also read with an `items`
request on every `<Ready>`.

The nodes sealed this way: [mute-0.md](mute-0.md), [pins-0.md](pins-0.md),
[drafts-0.md](drafts-0.md), [chatpins-0.md](chatpins-0.md),
[chatunread-0.md](chatunread-0.md), [folders-0.md](folders-0.md) §3, [tags-0.md](tags-0.md),
[omemo-chats-0.md](omemo-chats-0.md), [omemo-trust-0.md](omemo-trust-0.md),
[autofetch-senders-0.md](autofetch-senders-0.md).
`pubsub.tcl:encryptItem` and `openItem` offer the mechanism to any other
module (no caller today).

## 5. Processing

### 5.1 Recipients (writer)

`seal.tcl:SealRecipients`: this device, always, and each own device
whose key in [drafts-keys-0.md](drafts-keys-0.md) carries a signature that
verifies under the identity OMEMO holds for that device (`VerifiedKey`) and
that OMEMO would encrypt to (`OwnDeviceTrusted`): trusted, or undecided
under blind trust while no own device has been verified. A list declared
`-recipients compared` (since 1.5.0, `verified` before; the sync store's
secret tier: the Matrix cross-signing seeds, the key backup's key, the
OpenPGP key) is
sealed only to this device and the own devices whose codes were compared
(`OwnDeviceCompared`), never one the blind-trust setting alone
covers or one that may have been trusted by a bare tap before 1.4.0. No OMEMO identity: no recipients, nothing sealed (`sealFor` logs it
once a connection by the caller's name, `seal` returns "").

### 5.2 Reading

An item is applied only when all of these hold, in this order:

1. The PTE element is well formed: one child, `by` a bare JID, a `type`
   (`pte.tcl:unwrap`).
2. `by` is this account's bare JID, whatever the server put in the event's
   `from` (`seal.tcl:pteEnvelope`).
3. `type` is `https://ns.another.im/sealed/1` and the child is `<sealed/>` of it. An
   OMEMO 2 item is refused on these nodes: a device could open it once only.
4. The signature is well formed (`signature`) and verifies under the
   identity OMEMO holds for the signing device (`Verify`).
5. The signer is this device, or one OMEMO would encrypt to
   (`OwnDeviceTrusted`). The sync store's verified and secret tiers
   (`…/sync/0#verified`, `…/sync/0#secret`, since 1.4.0), and the old
   synced lists (omemo-chats, omemo-trust, tags, chatpins, chatunread,
   chatfolders, autofetch-senders) where they are still read, ask for
   `-signer verified`: this device or
   one the user verified, not one blind trust alone takes (`openSealed`,
   `UNVERIFIED`); the store's open tier, the mute list, pins and drafts
   take `usable`. Since 1.5.0 the secret tier asks for `compared`, which
   leaves out one that may have been trusted by a bare tap (§5.1). For the
   account's own devices "verified" is "trusted" (`OwnDeviceVerified`,
   since 1.4.0): the row is `trusted`, under the key it holds now. From
   1.4.0 only a comparison makes an own device trusted -- the verify
   window (verify-0.md), a scanned code, a device link, or such a
   verification synced from an own device that counts (omemo-trust-0.md
   non-blind, XEP-0450); the host's `omemo trust` and `accept_identity`
   refuse an own device (`OWN_VERIFY`). One trusted before 1.4.0 by a
   bare tap still counts (§7). An undecided device the blind-trust
   setting covers, an untrusted and a compromised one do not count.
   Before 1.4.0 only a compared key or a device link did.
6. A `<key/>` for this device opens with its seal key, and the payload
   opens under the AAD rebuilt from the node, the item id and the stamp
   (`open`); the plaintext is strict UTF-8.

Failures carry an errorcode and one fixed reason, never the content
(`openSealed`):

- `REFUSED`: malformed, another account, another mechanism, a bad signature,
  an untrusted signer. Ignored and logged.
- `UNREADABLE`: no identity here; no key for this device (it joined later);
  the signer may be ours but its key is not known yet (`mayBeOwn`).
  Remembered and read again on `omemo <TrustList>` for our own JID.
- `UNVERIFIED`: signed by an own device OMEMO encrypts to that the user
  has not verified (undecided under blind trust), under `-signer
  verified`. Read again once it is verified. Its stamp
  counts as the node's all the same, as an `UNREADABLE` item's does: a
  synced list here that is older does not go up over it at a connect
  (since 1.1.5).

### 5.3 Ordering and replay

The stamp is signed. The synced lists (`tacky_pte_list:Apply`), and until
1.3.10 the drafts, the mute list and the pins, apply only an item
strictly newer than the one held; an equal stamp is the device's own
publish, or the same item sealed again (§5.4). See their specs for what
carries no stamp.

### 5.4 Sealing again for a new device

An item is sealed to the recipients of the moment. When the recipients grow
(a key arrives, or a device becomes one OMEMO encrypts to: `omemo
<TrustList>` for our JID, `<BlindTrust>`), `seal.tcl:CheckRecipients`
compares them with `reseal_covered` in the module store and, if a new one
is there, waits a random 0.5 to 5 s (`RESEAL_JITTER_MS`) and runs `Reseal`.
`ResealItem` reads every resealable node and re-publishes each item it can
open (under that node's signer rule) that lacks a `<key/>` for a current
recipient: the same plaintext, the **same stamp**, sealed to today's
recipients plus the devices it was sealed to before whose keys still verify
and that are not untrusted or compromised, signed by this device. The
jitter lets one device do it and the others find it done.

A node's owner can keep the last word on its items (`resealable`'s
`current`): the drafts are sealed again only when the item is the chat's
current draft here, and a change that crossed the copy is put right after
it ([drafts-0.md §5](drafts-0.md#5-processing)).

The new device hears of that copy as the node's event. Since an event can
be missed, a synced list (`tacky_pte_list`), and until 1.3.10 the
drafts, the mute list and the pins, whose read found an
item sealed to other devices only fetch the node again 10 s, 30 s, 2 and
10 min later (`REFETCH_MS`, once each a connection), until a read opens it.

## 6. Business rules

- One identity, one seal key per device; the seal key is never the push key
  (`keypair.tcl`).
- A device without an OMEMO identity publishes no sealed item. Drafts, tags,
  pinned chats, auto-fetch hosts and OMEMO choices then stay on the device;
  until 1.3.10 the mute list and pins went out in clear.
- No key and no plaintext is ever logged.

## 7. Security considerations

- The server sees: that the nodes exist, their names (and so which kinds of
  state the account syncs), item ids (for drafts, the chat JIDs that have a
  draft), stamps, sizes, the recipient device ids, the signing device id and
  when items change.
- The server cannot read the payloads, nor plant an item: it holds every
  public seal key (it serves the keys node) and could seal to us, which is
  why an unsigned item is refused, and the signature binds the item to an
  own device's OMEMO identity.
- The server can withhold, delete or purge items, and replay an older item
  this account itself signed. Stamp ordering stops a replay on the lists,
  drafts, mute list and pins once a device holds a stamp; a device that holds
  none yet (a fresh install, or one upgraded from 1.0.x that has read
  nothing since) takes the newest item it is shown.
- The server controls our OMEMO device list. Under blind trust a device it
  adds is one OMEMO encrypts to, so it would become a recipient and a
  trusted signer; this is why the sync store's verified and secret tiers
  (since 1.4.0: what changes OMEMO itself, the senders trusted for
  auto-download, the Matrix verifications and seeds), and the synced lists
  before them, require a verified
  signer (since 1.4.0: one trusted here, which only a comparison makes
  it, §5.2), and why
  blind trust stops covering own devices once one is verified with a
  compared key or a link (`OwnDeviceTrusted`, `OwnVerified`: a blind
  trust does not end it).
- **An own device trusted before 1.4.0 by a bare tap.** From 1.4.0 no
  own device becomes trusted without a comparison: the emoji or the
  fingerprints in the verify window (verify-0.md), a scanned code, or a
  device link (omemo-link-0); the host's `omemo trust -state trusted` and
  `omemo accept_identity` refuse one (`OWN_VERIFY`), and a synced `blind`
  entry for one is not applied. The only exposure left is an own device
  trusted by a bare tap (Trust or Trust blind, an accepted new key) BEFORE
  1.4.0: it keeps counting, so it is handed the account's encrypted
  history, its signature is taken on the sync store's verified tier (the synced lists before
  1.4.0). Since 1.5.0 the Matrix cross-signing seeds are no longer sealed to
  it nor taken from it (§5.1); what it was given before stays with it. A device the server once added to
  the account would be one. Taking its trust back (`omemo trust -state
  undecided` or `untrusted`) ends that; the verify window then trusts it
  again with a comparison.
- A compromised own device can read and write everything sealed; removing
  it from trust stops further sealing to it, not what it already read.

## 8. Interoperability

No other client speaks `https://ns.another.im/sealed/1`. Clients that do not know it see
whitelist nodes they are not subscribed to; a client of the account that
lists them sees XEP-0477 items under a mechanism it does not speak and
cannot open. A device of a libtacky release before v1.0.0-alpha7
reads none of these items.
