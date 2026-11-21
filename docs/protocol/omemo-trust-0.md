# OMEMO trust decisions (`https://ns.another.im/omemo-trust/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/omemo-trust/0` (node and payload) |
| **Status** | Implemented (docs/features.md: 🔵 MOSTLY) |
| **Since** | libtacky v1.0.0-beta4 |
| **Code** | `tacky/xmpp/modules/omemo.tcl` (section "Synced with our other devices: trust decisions"), `tacky/xmpp/modules/pte_seal.tcl` (`tacky_pte_list`) |
| **Disco feature** | `https://ns.another.im/omemo-trust/0+notify` (XEP-0163 notification filter; `tacky/xmpp/modules/pte_seal.tcl:tacky_pte_list` constructor). No plain feature. |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0384, XEP-0477, [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

What the user decided about OMEMO devices -- trusted after checking a key,
untrusted, taken back to undecided, or a changed key accepted -- carried to
the account's other devices, so a key checked once is checked everywhere.

- Each decision is bound to the fingerprint of the key it is about and
  applied elsewhere only to that same key.
- A synced decision never pins a key: it applies only to a key the
  receiving device already holds for that device (or, for `accepted`, has
  seen claimed).
- Blind trust is never synced as trust; only the user's word is. A key
  the user had verified and then moved to blind trust ("Accepted") is a
  word too: the verification taken back, synced as `undecided` marked
  `blind='1'` (since 1.2.5).
- The server must not be able to make a device trusted: only this device
  or a device of ours the user verified may write the list.
- Decisions are merged per device, the newest stamp winning, not replaced
  whole.

## 2. Version history

- `https://ns.another.im/omemo-trust/0`: the only version, always sealed under
  `https://ns.another.im/sealed/1`.

## 3. Wire format

The plaintext, built by `tacky/xmpp/modules/omemo.tcl:DecisionsItem`:

```xml
<decisions xmlns='https://ns.another.im/omemo-trust/0'>
  <device jid='alice@example.org' id='1418829013'
          fp='05a3c1...e9' state='trusted' ts='1761037200123456'/>
  <device jid='bob@example.net' id='88231'
          fp='05f07b...21' state='accepted' ts='1761037311000042'/>
  <device jid='me@example.org' id='2011735'
          fp='0571aa...0c' state='untrusted' ts='1761037400000001'/>
  <device jid='carol@example.com' id='5050'
          fp='05be12...7d' state='undecided' blind='1' ts='1761037500000003'/>
</decisions>
```

- One `<device/>` per device decided about, every decision kept each time,
  in sorted order of JID and device id (`omemo.tcl:decisionsSnapshot`).
- `jid`: the device owner's bare JID (a contact's or our own).
- `id`: the OMEMO device id.
- `fp`: the fingerprint of the key the decision is about, lowercase hex, at
  least 64 digits (`omemo.tcl:isFingerprint`), as `trust_list` gives it.
- `state`: `trusted` (the user checked the key; never a blind trust),
  `untrusted`, `undecided` (a decision taken back) or `accepted` (`fp`
  accepted as the device's new key).
- `ts`: when the decision was taken, microseconds since the epoch.
- `blind` (since 1.2.5, optional): `1` on an `undecided` alone, a
  verification taken back while the key stays trusted blind on the device
  that took it (the user moved a verified key to "Accepted"). Absent
  otherwise; on any other state, or with another value, it is ignored. A
  reader older than 1.2.5 reads the entry as a plain `undecided`.

On the node the item is a XEP-0477 item under `https://ns.another.im/sealed/1`, item id
`current`, published with the private options; see
[chatpins-0.md](chatpins-0.md) section 3 for the full publish, which differs
only in the node name.

## 4. Node and configuration

- Node `https://ns.another.im/omemo-trust/0` on the account's own PEP service, one
  item, id `current`.
- Publish-options (`pte_seal.tcl:privateOptions` with 1):
  `pubsub#persist_items` true, `pubsub#max_items` 1,
  `pubsub#send_last_published_item` never, `pubsub#access_model`
  whitelist; through `pubsub.tcl:publishPrivate` only.
- PEP notifications with `+notify`; events from the account's own bare JID
  only.

## 5. Processing

Declared by the omemo module (`omemo.tcl`, constructor) as `pte_seal sync
omemo-trust` with: `-signer verified`, `-stamp TrustSyncTs`, `-snapshot
DecisionsItem`, `-apply ApplyDecisionsItem`, `-merge 1`, `-ahead
DecisionsAhead`, `-published TrustPublished`.

Recording a decision (`omemo.tcl:RecordDecision`):

- Made by `omemo trust` without `-blind` (trusted, untrusted, undecided)
  and by `accept_identity` (accepted). `omemo trust -blind 1` records
  `undecided` with `blind` when the device was verified here (trusted, not
  blind) or the decision kept about it is a `trusted` for its current key
  (since 1.2.5; before, nothing was recorded and the other devices kept the
  verification). Nothing is recorded about this device itself, or for a
  device whose key is not known here.
- Kept in the store module `omemo_decision` as `{jid device} -> {fp state
  ts done ?blind?}`. The stamp is past the clock, the last decision about
  the same device, and the last list stamp (`omemo.trust_sync_ts`), so a
  decision not yet published is newer than any list. Then the list is
  published.
- A decision the same as the one kept (key, state, `blind`) is not
  recorded again unless the device's row moved from what the user saw
  (verified, trusted blind, untrusted, undecided) since 1.2.5: the row may
  have changed without a decision, and the other devices may hold what it
  no longer says.

Publishing:

- The list stamp is the publishing time, past `omemo.trust_sync_ts`, the
  newest stamp the node showed this connection and every decision in the
  list (`omemo.tcl:DecisionsItem`). No decisions, nothing published.
- After a publish, `omemo.trust_sync_ts` takes the list stamp
  (`omemo.tcl:TrustPublished`).
- After the read on `<Ready>`, the list goes up when the node showed
  nothing readable, showed something older than the last list here, or a
  decision was taken here since that list (`omemo.tcl:DecisionsAhead`).

Reader (`pte_seal.tcl:tacky_pte_list Apply`, then
`omemo.tcl:ApplyDecisionsItem`, `applyRemoteDecisions`, `TryDecision`):

1. Sealed, by this account, stamped, opened as [sealed-1.md](sealed-1.md)
   says, and signed by this device or by a device of ours the user
   verified (`-signer verified`); one signed by a device trusted only
   blindly is ignored and read again when our own devices' trust changes.
2. A list stamp no newer than `omemo.trust_sync_ts` is not read.
3. The plaintext must be `<decisions xmlns='https://ns.another.im/omemo-trust/0'/>`. A
   `<device/>` is left out when `jid` is no normalised bare JID, `id` no
   device id, `fp` no fingerprint, `state` none of the four, or `ts` no
   positive integer; of two for one device the newer is kept.
   `omemo.trust_sync_ts` takes the list stamp.
4. Per device, an entry newer than the decision kept here replaces it. One
   about this device itself is kept (and carried on in later lists) but
   never applied: no device decides its own trust.
5. A replaced decision is tried (`omemo.tcl:TryDecision`):
   - `accepted`: when `fp` is already the device's pinned key, done; when it
     is the new key the device has been seen claiming, the key is accepted
     here (`AcceptKey`); otherwise it waits.
   - `trusted`, `untrusted`, `undecided`: applied only when `fp` is the key
     this device holds for that device; a compromised device moves only by
     an `accepted`. A synced `trusted` is recorded as a verification
     (`NoteVerified`), which ends blind trust for that contact as a
     verification here does.
   - `undecided` with `blind='1'` (since 1.2.5, `omemo.tcl:TakeBackBlind`):
     a device trusted here stays trusted, blind, its verification gone
     (blind trust for the contact may take over again); one not trusted
     here becomes `undecided`, as a plain take-back. It never makes a
     device trusted that is not.
   - A decision that cannot apply yet waits and is tried again when a
     message makes the device's row or changes its key
     (`omemo.tcl:RetryDecisions`).
6. With `-merge 1`: when what is kept here has a decision the list lacks or
   holds older, the list goes up again with the union.

## 6. Business rules

- Decisions are never removed from the list; a decision taken back is an
  `undecided` entry.
- Blind trust (`omemo trust -blind`, or the blind-trust setting taking a
  key) is never recorded or synced as trust. Moving a verified key to
  blind trust is recorded as the verification taken back (`undecided`,
  `blind='1'`), so a later verification goes up again and the other
  devices never keep a verification the user withdrew.
- A device older than 1.2.5 that carries an entry with `blind='1'` on
  republishes it without the attribute (same stamp); a device that reads
  that copy first takes the device back to `undecided` rather than trusted
  blind: a downgrade, never an upgrade.
- A synced entry never pins a key (security invariant 3 in `omemo.tcl`'s
  header: a key is pinned only once a bundle's signature or the ratchet
  vouched for it on this device).

## 7. Security considerations

- The server sees the node, item id, stamp, size and recipient device ids;
  not which contacts or devices were decided about.
- It cannot plant or alter decisions (signature), and cannot use a device it
  added to our device list to sign one (verified signer only).
- It can replay an older list of ours; a list no newer than the last one
  applied or published is not read, and each entry is compared per device
  by its own stamp.
- It can withhold the item; then decisions simply do not travel. Each
  device keeps its own decisions and re-publishes the union when it sees
  the node behind.

## 8. Interoperability

No other client reads this node; XEP-0450 (Automatic Trust Management) is
reserved in the API and not spoken. A device with no device of ours
verified reads no other device's decisions until the user verifies one.
