# Seal keys (`https://ns.another.im/drafts-keys/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/drafts-keys/0` (PEP node and payload) |
| **Status** | Implemented, part of the `https://ns.another.im/sealed/1` row in docs/features.md (🔵 MOSTLY) |
| **Since** | v0.9.9-alpha3 (under an older prefix); `https://ns.another.im/drafts-keys/0` since v1.3.0-beta4 (its `urn:` name of README.md's rename table from v1.0.0-alpha7) |
| **Code** | `tacky/xmpp/modules/pte_seal.tcl` (`PublishOwnKey`, `ApplyKeyItem`, `VerifiedKey`, `RetireOwnKeys`, `keyMessage`), `tacky/xmpp/modules/keypair.tcl` |
| **Disco feature** | `https://ns.another.im/drafts-keys/0+notify` (`pte_seal.tcl:constructor`) |
| **Depends on** | XEP-0163, XEP-0223, XEP-0384 (device ids, identity keys), [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

Every device of the account publishes one X25519 public key, its *seal
key*, to which the content keys of [sealed items](sealed-1.md) are sealed.
The server must not be able to substitute a key of its own, so each key is
signed by the device's OMEMO identity key and is used only when that
signature verifies under the identity OMEMO already holds for the device.

The name comes from the drafts, which were the first thing sealed; the key
now serves every sealed node.

## 2. Version history

- `https://ns.another.im/drafts-keys/0` since v1.3.0-beta4 (its `urn:` name of README.md's rename table from v1.0.0-alpha7); `urn:libtacky:drafts-keys:0`
  v0.9.9-alpha6 to v1.0.0-alpha6, and an older prefix before that (since
  v0.9.9-alpha3). The old nodes are not read; keys are published again
  under the new name.
- The format has not changed.

## 3. Wire format

One item per device, the item id the device's OMEMO device id
(`pte_seal.tcl:PublishOwnKey`):

```xml
<item id='1288811541'>
  <key xmlns='https://ns.another.im/drafts-keys/0' device='1288811541'>
    <pub>9fN2…(32 bytes, base64)…=</pub>
    <sig>Zp0q…(64 bytes, base64)…==</sig>
  </key>
</item>
```

- `device` equals the item id, a device id 1 to 2^31-1.
- `<pub>`: base64 of the 32-byte X25519 public key.
- `<sig>`: base64 of the 64-byte XEdDSA signature by the device's OMEMO
  identity key over (`keyMessage`):

  ```
  "https://ns.another.im/drafts-keys/0" 0x00 accountBareJid 0x00 deviceId(u32 BE) pub
  ```

The keys are public; the items are not sealed.

## 4. Node and configuration

PEP node `https://ns.another.im/drafts-keys/0` on the account, published with the
private publish-options of [sealed-1.md §4](sealed-1.md#4-node-and-configuration)
and `pubsub#max_items` = `max` (`privateOptions max`): whitelist,
persistent, `send_last_published_item` never. Read with an `items` request
on `<Ready>` (`OnReady`, before the lists that need it); changes arrive as
PEP events (`OnKeysEvent`); a purge or delete event forgets every key, a
retract forgets that device's. Since 1.3.0, an own device OMEMO encrypts
to (its identity in, trusted) with no key here has the node read again
(`AskMissingKeys`): 5 s later, then 15 s and 45 s while it is still
missing, at most three reads a connection, so a missed event does not
leave that device out of every sealed item until the next `<Ready>`.

## 5. Processing

- **The key pair** (`DraftKeypair`, `keypair.tcl:ensure`): made once per
  account and device with `tacky::crypto::generate_keypair`, kept in the
  account's module store under `chatsync`/`drafts_private_key` and
  `drafts_public_key`. Never the push envelope key.
- **Publishing** (`PublishOwnKey`): after the node's read answers, and on
  `omemo <IdentityReady>`. Skipped without an OMEMO identity or without
  PEP, and when the node already holds this exact key with a signature that
  verifies.
- **Retiring** (`RetireOwnKeys`, `OnOwnKeyRetired`): every device id this
  installation has published a key under is kept (`drafts_key_devices`).
  When the OMEMO identity is renewed under a new device id, the old ids'
  items are retracted (`<retract notify='true'>`), so other devices stop
  sealing to a key whose owner is gone. An id is forgotten once the server
  answers the retraction (an error too), not on a timeout.
- **Reading** (`ApplyKeyItem`): an item is kept only when the item id is a
  device id, `device` equals it, and `pub`/`sig` are strict base64 of 32
  and 64 bytes. Nothing is believed yet.
- **Using** (`VerifiedKey`, `SealRecipients`): a key is sealed to only when
  its signature verifies, at that moment, under the identity OMEMO holds
  for that device of our account, and OMEMO would encrypt to that device
  (trusted, or undecided under blind trust while no own device is
  verified). A new usable key triggers re-sealing ([sealed-1.md
  §5.4](sealed-1.md#54-sealing-again-for-a-new-device)).

## 6. Business rules

- One key per device; one item per device.
- A device without an OMEMO identity publishes no key and is sealed to by
  no one.

## 7. Security considerations

- The server sees each device's id and public seal key, and can withhold or
  retract them (the device then gets nothing new sealed to it), or serve an
  old key (it must carry a valid signature by that device's identity).
- It cannot add a key that is sealed to unless it also controls an OMEMO
  identity OMEMO would encrypt to: see the blind-trust note in
  [sealed-1.md §7](sealed-1.md#7-security-considerations).
- The private half never leaves the device's store and is never logged.

## 8. Interoperability

No other client reads or writes this node. A device of a release before
v1.0.0-alpha7 publishes its key under the old name and is not sealed to by
newer devices.
