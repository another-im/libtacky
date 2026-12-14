# OMEMO trust decisions (`https://ns.another.im/omemo-trust/0`)

> **Superseded by sync/0 in 1.4.0.** Each decision is an entry
> `omemo-trust/<jid>/<device>` `{"fp","state","blind"}` of the sync store's
> verified tier at the decision's own stamp
> ([sync-0.md §7.4](sync-0.md#74-libtackys-own-entries-space-tacky-since-140)),
> merged per device as before; §1, §5 steps 4-5 and §6 still say how one
> is recorded and applied. An updated device reads this node once, under
> the rules below, to move its list into the store (each decision at its
> own stamp, the newer per device winning, §7.5), and never writes it,
> subscribes to it (`+notify`) or seals it again; once moved it deletes it
> (an owner `<delete/>`, once per device; sync-0.md §7.5), and a 1.3.10
> device puts it back at its next session.
> A pull of `<NewDevice>` at a start waits for the tier's read, and on a
> device not moved yet for this node's read after it. What the move adds
> to the list, and how a verification from before it is applied, is
> section 9.
>
> A 1.3.10 device keeps reading and writing this node, alone or with other
> 1.3.10 devices; it never reads the store's `omemo-trust` entries (the
> verified tier is a node it does not know). A decision taken on an
> updated device reaches it only as the XEP-0434/0450 trust message the
> updated device sends when the account has automatic trust on, as
> before; nothing reaches it otherwise. Its own decisions reach the
> updated devices the same way, or when it updates (its list then goes
> into the store at each decision's stamp, a newer decision per device
> winning). It never sees a `blind` from an updated device here (it
> leaves that state out anyway, §3). The rest of this file describes the
> node as 1.3.10 wrote it.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/omemo-trust/0` (node and payload) |
| **Status** | Superseded in v1.4.0 by `omemo-trust/<jid>/<device>` in [sync/0](sync-0.md) (read once to move, never written) |
| **Since** | libtacky v1.0.0-beta4 |
| **Code** | `tacky/xmpp/modules/omemo.tcl` (section "Synced with our other devices: trust decisions"), `tacky/xmpp/modules/pte_seal.tcl` (`tacky_pte_list`) |
| **Disco feature** | `https://ns.another.im/omemo-trust/0+notify` (XEP-0163 notification filter) until 1.3.10; none since 1.4.0. No plain feature. |
| **Depends on** | XEP-0060, XEP-0163, XEP-0223, XEP-0384, XEP-0477, [sealed-1.md](sealed-1.md) |

## 1. Purpose and requirements

What the user decided about OMEMO devices -- trusted after checking a key,
trusted without checking it ("trust blind"), untrusted, taken back to
undecided, or a changed key accepted -- carried to
the account's other devices, so a key checked once is checked everywhere.

- Each decision is bound to the fingerprint of the key it is about and
  applied elsewhere only to that same key.
- A synced decision never pins a key: it applies only to a key the
  receiving device already holds for that device (or, for `accepted`, has
  seen claimed).
- Blind trust is never synced as a verification. Only the user's word is
  synced: a key the user trusted blind themselves goes as `blind` (after
  1.3.10), trusted but never verified on the other devices; what the
  blind-trust setting takes on its own is no word and is not synced, each
  device derives it itself. A key the user had verified and then moved to
  blind trust ("Accepted") is a word too: the verification taken back,
  synced as `undecided` marked `blind='1'` (since 1.2.5).
- A synced blind trust never takes a verification back: a key verified on
  the receiving device stays verified.
- The server must not be able to make a device trusted: only this device
  or a device of ours that is trusted here may write the list
  (`pte_seal.tcl:OwnDeviceVerified`: for the account's own devices
  "trusted" is "verified"). From 1.4.0 only a comparison makes an own
  device trusted (the verify window of verify-0.md, a scanned code, a
  device link, or such a verification synced here); one trusted before
  1.4.0 by a bare tap, blind or not, still counts (section 7). Before
  1.4.0 only one the user verified with a compared key or a device link
  counted. Never one the blind-trust setting alone covers (undecided).
- An own device is never trusted blind from the list (since 1.4.0): a
  `blind` entry whose JID is the account's own is not applied, and none
  is written, since the host can no longer trust an own device blind.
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
  <device jid='dave@example.com' id='6060'
          fp='05c4d2...a8' state='blind' ts='1761037600000004'/>
</decisions>
```

- One `<device/>` per device decided about, every decision kept each time,
  in sorted order of JID and device id (`omemo.tcl:decisionsSnapshot`).
- `jid`: the device owner's bare JID (a contact's or our own).
- `id`: the OMEMO device id.
- `fp`: the fingerprint of the key the decision is about, lowercase hex, at
  least 64 digits (`omemo.tcl:isFingerprint`), as `trust_list` gives it.
- `state`: `trusted` (the user checked the key; never a blind trust),
  `blind` (after 1.3.10: the user trusted the key without checking it),
  `untrusted`, `undecided` (a decision taken back) or `accepted` (`fp`
  accepted as the device's new key).
- `ts`: when the decision was taken, microseconds since the epoch.
- `blind` (since 1.2.5, optional): `1` on an `undecided` alone, a
  verification taken back while the key stays trusted blind on the device
  that took it (the user moved a verified key to "Accepted"). Absent
  otherwise; on any other state, or with another value, it is ignored. A
  reader older than 1.2.5 reads the entry as a plain `undecided`.
- `blind` as a state is a new value, not `trusted` with `blind='1'`: every
  reader since the node first shipped (1.0.0-beta4) leaves out an entry
  whose `state` is not one it knows, while a reader of 1.3.10 or older
  would take `state='trusted'` with the attribute for a verification. So a
  reader of 1.3.10 or older skips a `blind` entry: the device stays as it
  was there (the user is asked there as before), and nothing it does with
  its own list removes the entry for good (section 6). The change is
  additive; the namespace stays `/0`.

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
  and by `accept_identity` (accepted). For a device of the account's own
  the host's `omemo trust -state trusted` and `accept_identity` are
  refused (`OWN_VERIFY`, since 1.4.0); its `trusted` comes from a
  comparison (verify-0.md, a scanned code, a device link), and the
  re-pin at `verify start` of a key-changed own device records nothing. `omemo trust -blind 1` records
  `undecided` with `blind` when the device was verified here (trusted, not
  blind) or the decision kept about it is a `trusted` for its current key
  (since 1.2.5; before, nothing was recorded and the other devices kept the
  verification), and `blind` otherwise (after 1.3.10; before, nothing).
  Nothing is recorded about this device itself, or for a device whose key
  is not known here.
- Blind trust the setting `omemo.blind_trust` gives on its own (a new
  device encrypted to while no device of the contact is verified, a changed
  key taken under it) leaves the device `undecided` and goes through no
  `omemo trust` call: nothing is recorded. Rows a Conversations backup
  import marks blind are not recorded either.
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
   trusts (`-signer verified`, section 1); one signed by a device that is
   only undecided under the blind-trust setting is ignored and read again
   when our own devices' trust changes.
2. A list stamp no newer than `omemo.trust_sync_ts` is not read.
3. The plaintext must be `<decisions xmlns='https://ns.another.im/omemo-trust/0'/>`. A
   `<device/>` is left out when `jid` is no normalised bare JID, `id` no
   device id, `fp` no fingerprint, `state` none of the five, or `ts` no
   positive integer; of two for one device the newer is kept.
   `omemo.trust_sync_ts` takes the list stamp.
4. Per device, an entry newer than the decision kept here replaces it. One
   about this device itself is kept (and carried on in later lists) but
   never applied: no device decides its own trust.
5. A replaced decision is tried (`omemo.tcl:TryDecision`):
   - `accepted`: when `fp` is already the device's pinned key, done; when it
     is the new key the device has been seen claiming, the key is accepted
     here (`AcceptKey`); otherwise it waits. The device starts over
     undecided (untrusted stays): for an own device too, since 1.4.0, so
     it is trusted again only through a comparison.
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
   - `blind` (after 1.3.10): a device `undecided` or `untrusted` here
     becomes trusted, blind (not verified: blind trust for the contact's
     other devices is not ended, `<TrustChanged>` says `trusted`); one
     trusted here, verified or blind, stays as it is. A synced blind trust
     never takes a verification back; only an `undecided` with `blind='1'`
     does. Against `untrusted` and `undecided` the newer stamp wins, as
     between any two decisions (step 4). Since 1.4.0 a `blind` whose JID
     is the account's own is not applied (marked done, kept and carried
     on): an own device is trusted only through a comparison.
   - An `undecided` with `blind='1'` for an own device trusted here (one a
     device before 1.4.0 can still write) leaves it trusted blind, as for
     a contact: it only takes a verification back, and such a device keeps
     counting as one trusted before 1.4.0 (section 7). A plain
     `undecided` or `untrusted` takes it back.
   - A decision that cannot apply yet waits and is tried again when a
     message makes the device's row or changes its key
     (`omemo.tcl:RetryDecisions`).
6. With `-merge 1`: when what is kept here has a decision the list lacks or
   holds older, the list goes up again with the union.

## 6. Business rules

- Decisions are never removed from the list; a decision taken back is an
  `undecided` entry.
- Blind trust is never recorded or synced as a verification. The user's
  own blind trust (`omemo trust -blind 1`) goes as `blind`; the blind-trust
  setting taking a key on its own is not recorded at all. Moving a
  verified key to blind trust is recorded as the verification taken back
  (`undecided`, `blind='1'`), so a later verification goes up again and
  the other devices never keep a verification the user withdrew.
- Merging stays newest-per-device; only applying a `blind` spares a
  verification. So a device that was offline across both a verification
  taken back and a later `blind` for the same key (the list holds the
  newest decision per device alone) keeps the key verified: the key is
  trusted either way, it only stays marked verified there until the user
  moves it. A trust message (XEP-0450) older than a kept `blind` still
  verifies the key; an older distrust gives way to it.
- A device of 1.3.10 or older drops a `blind` entry when it reads the list,
  and a list it puts up later (for a decision of its own) lacks it. A newer device that holds the entry
  reads that list, finds the entry missing, and puts the union up again
  (`-merge 1`); the older device reads that and has nothing to add, so the
  two do not take turns. A `blind`, as a decision by hand, is kept for good
  (not compacted).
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
  added to our device list to sign one while the user has not decided to
  trust that device (verified signer only).
- **An own device trusted before 1.4.0 by a bare tap.** From 1.4.0 no
  own device becomes trusted without a comparison: the emoji or the
  fingerprints in the verify window (verify-0.md), a scanned code, or a
  device link (omemo-link-0); the host's `omemo trust -state trusted` and
  `omemo accept_identity` refuse one (`OWN_VERIFY`), and a synced `blind`
  entry for one is not applied. The only exposure left is an own device
  trusted by a bare tap (Trust or Trust blind, an accepted new key) BEFORE
  1.4.0: it keeps counting, so it is handed the account's encrypted
  history, its signature is taken on the synced lists and the Matrix
  cross-signing seeds are sealed to it; a device the server once added to
  the account would be one. Taking its trust back (`omemo trust -state
  undecided` or `untrusted`) ends that; the verify window then trusts it
  again with a comparison.
- It can replay an older list of ours; a list no newer than the last one
  applied or published is not read, and each entry is compared per device
  by its own stamp.
- It can withhold the item; then decisions simply do not travel. Each
  device keeps its own decisions and re-publishes the union when it sees
  the node behind.

## 8. Interoperability

No other client reads this node. XEP-0450 (Automatic Trust Management over
XEP-0434 trust messages) is spoken beside it, per account, on by default
since 1.4.0-rc2 (`omemo set_auto_trust` turns it off): it is the standard way other clients, and
devices on either side of the 1.4.0 move, learn of a verification. A
device with no other device of ours it trusts (since 1.4.0, through a
comparison) reads no other device's decisions until it trusts one.

## 9. The update from 1.3.10 (after 1.4.0-beta1)

Two things changed together in 1.4.0: an own device trusted by a bare tap
now signs for the list (section 1), so decisions a device ignored all
through 1.3.10 apply at its update; and until 1.3.10 a blind trust by hand
recorded nothing (section 5), so a moved list held a contact's
verification without the blind trusts of that contact's other devices. On
another device of ours those were only undecided, encrypted to under the
blind-trust setting, and the verification, ending blind trust for the
contact, took them out of every send with nobody asked (1.4.0-beta1).
Since then:

- **The move carries the blind trusts** (`omemo.tcl:CarryBlind`). Each
  row of a contact trusted blind on the moving device goes into the store
  as `blind`: at stamp `1` when no decision is kept about its device (when
  the tap was is not known, so every decision by hand outranks it), else
  one past the decision in force the row left behind (a refusal or a
  take-back before the tap, an accepted or an older key). A `trusted`
  kept for the key of a row that is blind (a verification moved to blind
  trust before 1.2.5) goes as the verification taken back (`undecided`,
  `blind`), one past it. A waiting decision, an own device and a row
  without a key are left alone. A device that moved under 1.4.0-beta1
  does this once at its next settle of the verified tier
  (`omemo.trust_blind_carried`); a device that lost a contact's devices
  to the moved verification takes them back as trusted blind when that
  entry comes (section 5), on 1.4.0-beta1 too.
- **A verification from before the move keeps the devices in use**
  (`omemo.tcl:KeepBlindTrusted`). A `trusted` for a contact's device that
  has just come in (not one that waited for its key), stamped before this
  device moved (`omemo.trust_moved_at`; on a device that moved under
  1.4.0-beta1, its first settle after; everything, while it has not
  moved), and that ends blind trust for the contact here: the contact's
  other devices that are undecided with a key pinned, the ones the setting
  had this device encrypt to, become trusted blind here (told as
  `<TrustChanged>`), and stay in the sends. No decision is recorded for
  them and the move does not carry them (the row's `kept`, until the user
  next decides about it): it is this device keeping what it used, not the
  user's word. A device that shows up later waits for the user, a refusal
  in the same list is a refusal, and a verification taken since the move
  ends blind trust as section 5 says.

What does not come back by itself: on a device already hit under
1.4.0-beta1, the devices the verification took out stay undecided until
the device that verified updates and carries its blind trusts, or the user
trusts them again; a device that verified and never trusted the others
(it does not encrypt to them itself) has nothing to carry.
