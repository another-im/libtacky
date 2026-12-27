//! A device's keys: the identity, the signed pre-key with its predecessor,
//! the one-time pre-keys, and the bundle made of their public halves.
//!
//! The host persists what [`Store::to_bytes`] gives it after every change
//! and never sees a secret otherwise; the bundle is what it publishes.
//!
//! One store serves both profiles. The identity is one secret, published
//! as each profile encodes it ([`Profile::identity_key`]). The signed
//! pre-key and the one-time pre-keys are shared too: a bundle of either
//! profile lists the same keys under the same ids, and a pre-key a key
//! exchange of either profile consumed is gone from both. What differs is
//! the signed pre-key's signature, which each profile makes its own way
//! over its own encoding of the key (libsignal's XEdDSA over `0x05 ‖ key`
//! for OMEMO 0.3, Ed25519 over the 32 bytes for OMEMO 2): a signed pre-key
//! carries both. Sharing is safe across the profiles because their KDFs
//! are kept apart by their infos and the two signed messages differ in
//! length; it keeps one rotation, one refill and one count for the host,
//! and XEP-0384 says nothing against it (picomemo, built for one profile
//! at a time, has no opinion).
//!
//! A one-time pre-key a key exchange used leaves the bundle at once. Its
//! secret goes with it, unless the host holds spent pre-keys
//! ([`Store::hold_spent_prekeys`]) while it reads the archive's catch-up:
//! XEP-0384 §6 has the deletion postponed until after the catch-up, since
//! two senders that fetched the same bundle may have picked the same
//! pre-key, and the one read second would otherwise be lost. A held
//! pre-key opens one key exchange per base key, never the same one twice.

use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use crate::protobuf::{self, Value, Writer};
use crate::{Error, Key, KeyPair, Legacy, Profile, Signature, V2, wire};

/// How many one-time pre-keys a bundle offers, libsignal's and picomemo's
/// count: [`Store::refill_prekeys`] tops the store up to it.
pub const PREKEYS: usize = 100;

/// How many base keys of key exchanges without a one-time pre-key a store
/// remembers ([`Store::note_accepted_base`]). Past it the oldest of the
/// sender that has the most goes, so senders who stay within
/// [`MAX_ACCEPTED_BASES_PER_SENDER`] lose theirs only to a crowd of others.
pub const MAX_ACCEPTED_BASES: usize = 2000;

/// How many of those base keys one sender (one identity key) keeps, its
/// oldest forgotten first: one peer repeating key exchanges pushes out only
/// its own, never another's (audit 2026-12-07 L7). A device that starts
/// over that many times within one signed pre-key's life is not one that
/// needs its oldest key exchange refused as a replay.
pub const MAX_ACCEPTED_BASES_PER_SENDER: usize = 64;

/// How many spent one-time pre-keys a store holds at most while the host
/// holds them ([`Store::hold_spent_prekeys`]), the oldest wiped first: a
/// bundle's worth.
pub const MAX_SPENT_PREKEYS: usize = PREKEYS;

/// A one-time pre-key.
#[derive(Debug, Clone, PartialEq, Eq, Zeroize)]
pub struct PreKey {
    /// Its id in the bundle, unique for the store's lifetime.
    pub id: u32,
    /// The pair.
    pub pair: KeyPair,
}

/// The signed pre-key: a pre-key the identity vouches for.
#[derive(Debug, Clone, PartialEq, Eq, Zeroize)]
pub struct SignedPreKey {
    /// Its id, unique for the store's lifetime.
    pub id: u32,
    /// The pair.
    pub pair: KeyPair,
    /// OMEMO 0.3's signature: libsignal's XEdDSA over the key as that
    /// profile encodes it (`0x05 ‖ key`), by the identity.
    pub signature: Signature,
    /// OMEMO 2's: Ed25519 over the 32 bytes, by the identity's Ed25519 form.
    pub signature_v2: Signature,
}

/// The public half of a store: what a bundle carries (XEP-0384 §4.3).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Bundle {
    /// The identity public key.
    pub identity: Key,
    /// The signed pre-key's id, public key and signature.
    pub signed_prekey: (u32, Key, Signature),
    /// Every one-time pre-key's id and public key.
    pub prekeys: Vec<(u32, Key)>,
}

/// A device's keys, wiped when dropped (each pair wipes itself too).
#[derive(Debug, Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct Store {
    identity: KeyPair,
    signed: SignedPreKey,
    /// The signed pre-key before the current one, kept through one rotation
    /// so a pre-key message made against the old bundle still opens.
    previous: Option<SignedPreKey>,
    prekeys: Vec<PreKey>,
    /// The next id a pre-key or signed pre-key takes; never reused. One
    /// counter for both kinds, where libsignal and picomemo keep two: a
    /// pre-key message names each in its own field, so the spaces could
    /// overlap, but one counter is one field less to keep and an id in a
    /// log then means one key. A new store's signed pre-key is 1 and its
    /// pre-keys 2 to 101.
    next_id: u32,
    /// The base keys of the key exchanges accepted without a one-time
    /// pre-key, each with the signed pre-key it was made against and the
    /// sender's identity key, oldest first: such a key exchange consumes
    /// nothing, so without these it could be accepted again once the host
    /// has dropped the session it made. An entry goes with its signed
    /// pre-key, and past [`MAX_ACCEPTED_BASES_PER_SENDER`] or
    /// [`MAX_ACCEPTED_BASES`] as [`Store::note_accepted_base`] says.
    accepted: Vec<(u32, Key, Key)>,
    /// The one-time pre-keys key exchanges used while the host held them
    /// ([`Store::hold_spent_prekeys`]), oldest first: out of the bundle,
    /// their secrets kept for another sender's key exchange made against
    /// the same bundle, until the host lets them go. At most
    /// [`MAX_SPENT_PREKEYS`].
    spent: Vec<PreKey>,
    /// Whether a pre-key a key exchange uses now is held (`spent`) rather
    /// than wiped. Kept in the record, so a store the host reads back (its
    /// own undo of a refused message, an app killed in the catch-up) holds
    /// as the one it replaces did, until the host lets go.
    holding: bool,
}

impl Store {
    /// A new device: a fresh identity, a signed pre-key and [`PREKEYS`]
    /// pre-keys. The identity is one whose Ed25519 point has its sign bit
    /// clear, every other key: OMEMO 0.3's signature names the point's own
    /// sign and OMEMO 2's bundle always the clear one, so that a peer that
    /// reads both and compares (python-omemo) held any other for two
    /// identities and refused our key exchanges.
    pub fn generate() -> Result<Self, Error> {
        let identity = loop {
            let pair = KeyPair::generate()?;
            if crate::xeddsa::sign_bit_clear(&pair.secret) {
                break pair;
            }
        };
        let signed = SignedPreKey::generate(1, &identity)?;
        let mut store = Store { identity, signed, previous: None, prekeys: Vec::with_capacity(PREKEYS), next_id: 2, accepted: Vec::new(), spent: Vec::new(), holding: false };
        store.refill_prekeys()?;
        Ok(store)
    }

    /// The identity pair.
    pub fn identity(&self) -> &KeyPair {
        &self.identity
    }

    /// The OMEMO 0.3 bundle to publish.
    pub fn bundle(&self) -> Bundle {
        self.bundle_for::<Legacy>()
    }

    /// The bundle to publish under profile `P`: the identity in its
    /// encoding and the signed pre-key with its signature; the keys and ids
    /// are the same under either.
    pub fn bundle_for<P: Profile>(&self) -> Bundle {
        Bundle {
            identity: P::identity_key(&self.identity),
            signed_prekey: (self.signed.id, self.signed.pair.public, self.signed.signature_for::<P>()),
            prekeys: self.prekeys.iter().map(|prekey| (prekey.id, prekey.pair.public)).collect(),
        }
    }

    /// Generate pre-keys until there are [`PREKEYS`]; how many were made.
    pub fn refill_prekeys(&mut self) -> Result<usize, Error> {
        let missing = PREKEYS.saturating_sub(self.prekeys.len());
        crate::reserve_wiped(&mut self.prekeys, missing);
        for _ in 0..missing {
            let pair = KeyPair::generate()?;
            let id = self.take_id();
            self.prekeys.push(PreKey { id, pair });
        }
        Ok(missing)
    }

    /// A new signed pre-key; the current one becomes the previous
    /// and the one before that is forgotten, with the base keys noted
    /// against it.
    pub fn rotate_signed_prekey(&mut self) -> Result<(), Error> {
        let next = SignedPreKey::generate(self.take_id(), &self.identity)?;
        if let Some(forgotten) = self.previous.replace(std::mem::replace(&mut self.signed, next)) {
            self.accepted.retain(|(id, _, _)| *id != forgotten.id);
        }
        Ok(())
    }

    /// Forget the previous signed pre-key, and the base keys noted against
    /// it, once the messages made against the bundle before the last
    /// rotation have had time to arrive, so its secret lives for that
    /// window rather than until the next rotation. Whether there was one.
    pub fn forget_previous_signed_prekey(&mut self) -> bool {
        let Some(forgotten) = self.previous.take() else { return false };
        self.accepted.retain(|(id, _, _)| *id != forgotten.id);
        true
    }

    /// Note that a key exchange from the identity key `sender` with base
    /// key `base` against the signed pre-key `signed_prekey_id` and without
    /// a one-time pre-key was accepted: [`Error::State`] when it was noted
    /// before, the key exchange being a replay. The sender's oldest goes
    /// past [`MAX_ACCEPTED_BASES_PER_SENDER`] of its own; past
    /// [`MAX_ACCEPTED_BASES`] in all, the oldest of the sender with the
    /// most.
    pub fn note_accepted_base(&mut self, signed_prekey_id: u32, sender: &Key, base: &Key) -> Result<(), Error> {
        if self.accepted.iter().any(|(_, _, seen)| seen == base) {
            return Err(Error::State);
        }
        if self.accepted.iter().filter(|(_, from, _)| from == sender).count() >= MAX_ACCEPTED_BASES_PER_SENDER {
            let oldest = self.accepted.iter().position(|(_, from, _)| from == sender).expect("counted");
            self.accepted.remove(oldest);
        }
        self.accepted.push((signed_prekey_id, *sender, *base));
        while self.accepted.len() > MAX_ACCEPTED_BASES {
            let mut counts: std::collections::HashMap<&Key, usize> = std::collections::HashMap::new();
            for (_, from, _) in &self.accepted {
                *counts.entry(from).or_default() += 1;
            }
            // The first sender (oldest entry first) among those with the most.
            let most = counts.values().copied().max().unwrap_or(0);
            let oldest = self.accepted.iter().position(|(_, from, _)| counts[from] == most).expect("not empty");
            self.accepted.remove(oldest);
        }
        Ok(())
    }

    /// Remove and return the one-time pre-key `id`: a pre-key message used
    /// it, and it is never offered again. `None` when it is gone already.
    /// While the host holds spent pre-keys it is kept among them, and one
    /// held already is returned again (the caller notes the base key, so
    /// one key exchange is not taken twice: [`Store::take_prekey_for`]).
    pub fn take_prekey(&mut self, id: u32) -> Option<KeyPair> {
        if let Some(index) = self.prekeys.iter().position(|prekey| prekey.id == id) {
            let prekey = self.prekeys.remove(index);
            if self.holding {
                if self.spent.len() >= MAX_SPENT_PREKEYS {
                    self.spent.remove(0);
                }
                // Grown by a buffer of its own, the one it outgrows wiped:
                // a plain push would free that one with the held secrets.
                crate::reserve_wiped(&mut self.spent, 1);
                self.spent.push(prekey.clone());
            }
            return Some(prekey.pair.clone());
        }
        self.spent.iter().find(|prekey| prekey.id == id).map(|prekey| prekey.pair.clone())
    }

    /// [`Store::take_prekey`] for a key exchange from the identity key
    /// `sender` with base key `base` against the signed pre-key
    /// `signed_prekey_id`: a pre-key held as
    /// spent, or taken while the host holds them, has the base key noted,
    /// and a base key noted before is [`Error::State`] (the same key
    /// exchange again, a replay). [`Error::Prekey`] when there is no such
    /// pre-key.
    pub fn take_prekey_for(&mut self, id: u32, signed_prekey_id: u32, sender: &Key, base: &Key) -> Result<KeyPair, Error> {
        let held = self.holding || self.spent.iter().any(|prekey| prekey.id == id);
        let pair = self.take_prekey(id).ok_or(Error::Prekey)?;
        if held {
            self.note_accepted_base(signed_prekey_id, sender, base)?;
        }
        Ok(pair)
    }

    /// Hold the one-time pre-keys key exchanges use from now on (`on`), or
    /// stop and wipe every one held (XEP-0384 §6: while the archive's
    /// catch-up is read, and until it is over). Whether the record changed,
    /// for the host to keep it.
    pub fn hold_spent_prekeys(&mut self, on: bool) -> bool {
        self.holding = on;
        if on || self.spent.is_empty() {
            return false;
        }
        self.spent.clear();
        true
    }

    /// How many spent one-time pre-keys are held.
    pub fn spent_prekeys(&self) -> usize {
        self.spent.len()
    }

    /// The ids of the spent one-time pre-keys held, oldest first: for a
    /// host that gives each its own deadline.
    pub fn spent_prekey_ids(&self) -> Vec<u32> {
        self.spent.iter().map(|prekey| prekey.id).collect()
    }

    /// Wipe the held spent pre-key `id` (its own hold ran out), the others
    /// held as they are. Whether there was one (persist the store).
    pub fn wipe_spent_prekey(&mut self, id: u32) -> bool {
        let before = self.spent.len();
        self.spent.retain(|prekey| prekey.id != id);
        self.spent.len() != before
    }

    /// The signed pre-key `id`: the current one or the previous.
    pub fn signed_prekey(&self, id: u32) -> Option<&KeyPair> {
        std::iter::once(&self.signed).chain(&self.previous).find(|signed| signed.id == id).map(|signed| &signed.pair)
    }

    /// The fingerprint clients show and compare: the identity public key's
    /// 32 bytes as 64 lowercase hex digits (Conversations' and Gajim's form
    /// for OMEMO 0.3, without the 0x05 byte; for OMEMO 2 the Ed25519 key's
    /// bytes, as Kaidan and python-omemo show it).
    pub fn fingerprint(identity: &Key) -> String {
        identity.iter().map(|byte| format!("{byte:02x}")).collect()
    }

    /// The store as bytes for the host to keep: a protobuf of this
    /// module's own field numbers, documented in the function. Every secret
    /// of the device is in it, so it wipes itself when dropped.
    pub fn to_bytes(&self) -> Zeroizing<Vec<u8>> {
        // Only secrets are kept, never the public halves: each public key
        // is X25519 of its secret and is computed again on reading, so a
        // record cannot hold a pair that does not belong together.
        //
        //   1  identity secret            bytes
        //   2  signed pre-key             message: 1 id, 2 secret, 3 signature,
        //                                 4 OMEMO 2's signature (absent from
        //                                 records before 2026-10-10, made
        //                                 anew on reading)
        //   3  previous signed pre-key    the same message, absent when none
        //   4  one-time pre-key, repeated message: 1 id, 2 secret
        //   5  next id                    uint32
        //   6  accepted base key, repeated message: 1 signed pre-key id, 2 base key,
        //      3 the sender's identity key (absent from records before
        //      2026-10-07, read as none; 3 since 1.3.5, absent read as 32
        //      zero bytes, one sender of its own)
        //   7  held spent one-time pre-key, repeated message: 1 id, 2 secret
        //      (since 1.3.0-beta6; absent, read as none)
        //   8  holding                    uint32 1 while spent pre-keys are
        //                                 held (since 1.3.0-beta6; absent: 0)
        //
        // Written in one pass into one buffer of `encoded_len` bytes, each
        // nested message in place rather than in a buffer of its own.
        let len = self.encoded_len();
        let mut store = Writer::with_capacity(len);
        store.bytes(1, &self.identity.secret);
        store.nested(2, self.signed.encoded_len());
        self.signed.write(&mut store);
        if let Some(previous) = &self.previous {
            store.nested(3, previous.encoded_len());
            previous.write(&mut store);
        }
        for prekey in &self.prekeys {
            store.nested(4, prekey_len(prekey)).uint(1, prekey.id.into()).bytes(2, &prekey.pair.secret);
        }
        store.uint(5, self.next_id.into());
        for (id, sender, base) in &self.accepted {
            store.nested(6, accepted_len(*id, sender, base)).uint(1, (*id).into()).bytes(2, base).bytes(3, sender);
        }
        for prekey in &self.spent {
            store.nested(7, prekey_len(prekey)).uint(1, prekey.id.into()).bytes(2, &prekey.pair.secret);
        }
        if self.holding {
            store.uint(8, 1);
        }
        assert_eq!(store.len(), len, "the record's length as computed");
        store.finish_secret()
    }

    /// The length of [`Store::to_bytes`], computed without writing it.
    pub fn encoded_len(&self) -> usize {
        use protobuf::{bytes_len, uint_len};
        bytes_len(1, self.identity.secret.len())
            + bytes_len(2, self.signed.encoded_len())
            + self.previous.as_ref().map_or(0, |previous| bytes_len(3, previous.encoded_len()))
            + self.prekeys.iter().map(|prekey| bytes_len(4, prekey_len(prekey))).sum::<usize>()
            + uint_len(5, self.next_id.into())
            + self.accepted.iter().map(|(id, sender, base)| bytes_len(6, accepted_len(*id, sender, base))).sum::<usize>()
            + self.spent.iter().map(|prekey| bytes_len(7, prekey_len(prekey))).sum::<usize>()
            + if self.holding { uint_len(8, 1) } else { 0 }
    }

    /// The inverse of [`Store::to_bytes`]; anything else is
    /// [`Error::Encoding`], a record whose keys do not hold together among
    /// it: an id 0 or used twice, a next id not above every id, a signed
    /// pre-key whose signature (either) does not verify under the identity.
    /// Each would otherwise surface as peers failing to start sessions. A
    /// record written before OMEMO 2 (2026-10-10) has no OMEMO 2 signature;
    /// it is made here, which takes randomness ([`Error::Random`] when the
    /// system has none), and `to_bytes` writes it from then on. Everything
    /// else of such a record reads as it did.
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, Error> {
        let fields = protobuf::fields(bytes)?;
        let prekeys = crate::read_repeated(&fields, 4, PreKey::from_field)?;
        let spent = crate::read_repeated(&fields, 7, PreKey::from_field)?;
        if spent.len() > MAX_SPENT_PREKEYS {
            return Err(Error::Encoding);
        }
        let accepted = crate::read_repeated(&fields, 6, |value| match value {
            Value::Bytes(message) => {
                let fields = protobuf::fields(message)?;
                let sender = match protobuf::bytes(&fields, 3)? {
                    None => [0; 32],
                    sender => array(sender)?,
                };
                Ok((id(protobuf::uint(&fields, 1)?)?, sender, array(protobuf::bytes(&fields, 2)?)?))
            }
            Value::Varint(_) => Err(Error::Encoding),
        })?;
        if accepted.len() > MAX_ACCEPTED_BASES {
            return Err(Error::Encoding);
        }
        let identity = KeyPair::from_secret(array(protobuf::bytes(&fields, 1)?)?);
        let store = Store {
            identity: identity.clone(),
            signed: SignedPreKey::from_bytes(protobuf::bytes(&fields, 2)?.ok_or(Error::Encoding)?, &identity)?,
            previous: protobuf::bytes(&fields, 3)?.map(|bytes| SignedPreKey::from_bytes(bytes, &identity)).transpose()?,
            prekeys,
            next_id: id(protobuf::uint(&fields, 5)?)?,
            accepted,
            spent,
            holding: match protobuf::uint(&fields, 8)? {
                None | Some(0) => false,
                Some(1) => true,
                Some(_) => return Err(Error::Encoding),
            },
        };
        store.check()?;
        Ok(store)
    }

    /// What [`Store::from_bytes`] asks of a record beyond its encoding.
    fn check(&self) -> Result<(), Error> {
        let mut ids: Vec<u32> = self.prekeys.iter().chain(&self.spent).map(|prekey| prekey.id).chain(std::iter::once(&self.signed).chain(&self.previous).map(|signed| signed.id)).collect();
        ids.sort_unstable();
        let unique = ids.windows(2).all(|pair| pair[0] != pair[1]);
        if !unique || ids.first() == Some(&0) || ids.last().is_some_and(|&last| self.next_id <= last) {
            return Err(Error::Encoding);
        }
        for signed in std::iter::once(&self.signed).chain(&self.previous) {
            signed.verify::<Legacy>(&self.identity).map_err(|_| Error::Encoding)?;
            signed.verify::<V2>(&self.identity).map_err(|_| Error::Encoding)?;
        }
        Ok(())
    }

    /// A store of the keys given, the signed pre-key unsigned: for the
    /// known-answer tests, which bring the keys of their vectors.
    #[cfg(test)]
    pub(crate) fn with_keys(identity: KeyPair, signed: (u32, KeyPair), prekey: Option<(u32, KeyPair)>) -> Self {
        let (id, pair) = signed;
        Store {
            identity,
            signed: SignedPreKey { id, pair, signature: [0; 64], signature_v2: [0; 64] },
            previous: None,
            prekeys: prekey.map(|(id, pair)| PreKey { id, pair }).into_iter().collect(),
            next_id: 1000,
            accepted: Vec::new(),
            spent: Vec::new(),
            holding: false,
        }
    }

    /// Every one-time pre-key replaced by fresh ones numbered from
    /// `first`: for the tests of ids past a byte and up to 2^32 - 1.
    #[cfg(test)]
    pub(crate) fn renumber_prekeys(&mut self, first: u32) -> Result<(), Error> {
        self.prekeys.clear();
        self.next_id = first;
        self.refill_prekeys().map(|_| ())
    }

    /// The next id, counted on. After 2^32 - 1 keys the counter wraps
    /// past 0, which no key may have; no device lives that long.
    fn take_id(&mut self) -> u32 {
        let id = self.next_id;
        self.next_id = id.wrapping_add(1).max(1);
        id
    }
}

impl PreKey {
    /// A one-time pre-key's nested message (fields 4 and 7 of
    /// [`Store::to_bytes`]).
    fn from_field(value: &Value) -> Result<Self, Error> {
        match value {
            Value::Bytes(message) => {
                let fields = protobuf::fields(message)?;
                Ok(PreKey { id: id(protobuf::uint(&fields, 1)?)?, pair: KeyPair::from_secret(array(protobuf::bytes(&fields, 2)?)?) })
            }
            Value::Varint(_) => Err(Error::Encoding),
        }
    }
}

/// The length of a one-time pre-key's message in fields 4 and 7 of
/// [`Store::to_bytes`].
fn prekey_len(prekey: &PreKey) -> usize {
    protobuf::uint_len(1, prekey.id.into()) + protobuf::bytes_len(2, prekey.pair.secret.len())
}

/// The length of an accepted base key's message in field 6 of
/// [`Store::to_bytes`].
fn accepted_len(id: u32, sender: &Key, base: &Key) -> usize {
    protobuf::uint_len(1, id.into()) + protobuf::bytes_len(2, base.len()) + protobuf::bytes_len(3, sender.len())
}

impl SignedPreKey {
    /// A fresh signed pre-key `id`, signed by `identity` under both
    /// profiles over its public key as each encodes it: the 0x05 byte
    /// included for OMEMO 0.3, which is what libsignal and every OMEMO 0.3
    /// client sign and verify, and the 32 bytes alone for OMEMO 2.
    fn generate(id: u32, identity: &KeyPair) -> Result<Self, Error> {
        let pair = KeyPair::generate()?;
        let signature = sign::<Legacy>(identity, &pair.public)?;
        let signature_v2 = sign::<V2>(identity, &pair.public)?;
        Ok(SignedPreKey { id, pair, signature, signature_v2 })
    }

    /// The signature profile `P` publishes.
    fn signature_for<P: Profile>(&self) -> Signature {
        if P::ID == V2::ID { self.signature_v2 } else { self.signature }
    }

    /// Whether profile `P`'s signature verifies under `identity`.
    fn verify<P: Profile>(&self, identity: &KeyPair) -> Result<(), Error> {
        P::verify(&P::identity_key(identity), &wire::encode_key::<P>(&self.pair.public), &self.signature_for::<P>())
    }

    /// The nested message of fields 2 and 3 of [`Store::to_bytes`], on its
    /// own: what the tests read back ([`Store::to_bytes`] writes it in
    /// place).
    #[cfg(test)]
    fn to_bytes(&self) -> Zeroizing<Vec<u8>> {
        let mut message = Writer::with_capacity(self.encoded_len());
        self.write(&mut message);
        message.finish_secret()
    }

    /// The fields of [`SignedPreKey::to_bytes`] into `writer`.
    fn write(&self, writer: &mut Writer) {
        writer.uint(1, self.id.into()).bytes(2, &self.pair.secret).bytes(3, &self.signature).bytes(4, &self.signature_v2);
    }

    /// The length of [`SignedPreKey::to_bytes`].
    fn encoded_len(&self) -> usize {
        protobuf::uint_len(1, self.id.into())
            + protobuf::bytes_len(2, self.pair.secret.len())
            + protobuf::bytes_len(3, self.signature.len())
            + protobuf::bytes_len(4, self.signature_v2.len())
    }

    /// The inverse of [`SignedPreKey::to_bytes`]; a record without OMEMO
    /// 2's signature (field 4) has it made by `identity`.
    fn from_bytes(message: &[u8], identity: &KeyPair) -> Result<Self, Error> {
        let fields = protobuf::fields(message)?;
        let pair = KeyPair::from_secret(array(protobuf::bytes(&fields, 2)?)?);
        let signature_v2 = match protobuf::bytes(&fields, 4)? {
            Some(bytes) => array(Some(bytes))?,
            None => sign::<V2>(identity, &pair.public)?,
        };
        Ok(SignedPreKey { id: id(protobuf::uint(&fields, 1)?)?, pair, signature: array(protobuf::bytes(&fields, 3)?)?, signature_v2 })
    }
}

/// `identity`'s signature over the signed pre-key `public` as profile `P`
/// encodes and signs it, with fresh randomness.
fn sign<P: Profile>(identity: &KeyPair, public: &Key) -> Result<Signature, Error> {
    let mut random = Zeroizing::new([0; 64]);
    tacky_crypto::random::fill(&mut *random).or(Err(Error::Random))?;
    Ok(P::sign(&identity.secret, &wire::encode_key::<P>(public), &random))
}

/// A key or signature field: present and of exactly its length.
fn array<const N: usize>(field: Option<&[u8]>) -> Result<[u8; N], Error> {
    field.ok_or(Error::Encoding)?.try_into().or(Err(Error::Encoding))
}

/// An id field: present and within 32 bits.
fn id(field: Option<u64>) -> Result<u32, Error> {
    field.ok_or(Error::Encoding)?.try_into().or(Err(Error::Encoding))
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use crate::xeddsa;

    use super::*;

    /// Every id the bundle names, the signed pre-key's included.
    fn ids(store: &Store) -> Vec<u32> {
        let bundle = store.bundle();
        bundle.prekeys.iter().map(|(id, _)| *id).chain([bundle.signed_prekey.0]).collect()
    }

    #[test]
    fn round_trip() {
        let mut store = Store::generate().unwrap();
        assert_eq!(Store::from_bytes(&store.to_bytes()).unwrap(), store);
        // Once more with a previous signed pre-key and a pre-key gone.
        store.rotate_signed_prekey().unwrap();
        store.take_prekey(50).unwrap();
        assert_eq!(Store::from_bytes(&store.to_bytes()).unwrap(), store);
        // And with base keys of key exchanges noted, which a second note
        // refuses.
        store.note_accepted_base(store.signed.id, &[3; 32], &[9; 32]).unwrap();
        store.note_accepted_base(store.previous.as_ref().unwrap().id, &[4; 32], &[8; 32]).unwrap();
        assert_eq!(store.note_accepted_base(store.signed.id, &[3; 32], &[8; 32]), Err(Error::State));
        assert_eq!(Store::from_bytes(&store.to_bytes()).unwrap(), store);
        // The rotation that forgets a signed pre-key forgets its base keys.
        store.rotate_signed_prekey().unwrap();
        assert_eq!(store.accepted.len(), 1);
    }

    /// One peer's key exchanges cannot push another's base keys out of
    /// the list (audit 2026-12-07 L7): a flood from one sender evicts only
    /// its own, so the other's earlier key exchange is still a replay.
    #[test]
    fn one_sender_cannot_evict_another_senders_base_keys() {
        let mut store = Store::generate().unwrap();
        let signed = store.signed.id;
        store.note_accepted_base(signed, &[0xa1; 32], &[1; 32]).unwrap();
        for n in 0..MAX_ACCEPTED_BASES as u32 + 5 {
            let mut base = [2; 32];
            base[..4].copy_from_slice(&n.to_le_bytes());
            store.note_accepted_base(signed, &[0xb2; 32], &base).unwrap();
        }
        assert_eq!(store.note_accepted_base(signed, &[0xa1; 32], &[1; 32]), Err(Error::State), "the other sender's key exchange is still refused");
        assert_eq!(store.accepted.len(), 1 + MAX_ACCEPTED_BASES_PER_SENDER, "the flooding sender keeps its own cap's worth");
        // A crowd of senders filling the store pushes out the biggest
        // sender's oldest first, the lone one's last.
        for n in 0..MAX_ACCEPTED_BASES as u32 {
            let mut sender = [0xc3; 32];
            sender[..4].copy_from_slice(&n.to_le_bytes());
            let mut base = [4; 32];
            base[..4].copy_from_slice(&n.to_le_bytes());
            store.note_accepted_base(signed, &sender, &base).unwrap();
        }
        assert_eq!(store.accepted.len(), MAX_ACCEPTED_BASES);
        assert!(store.accepted.iter().all(|(_, from, _)| *from != [0xb2; 32]), "the flooder's went first");
        assert_eq!(Store::from_bytes(&store.to_bytes()).unwrap(), store, "senders are in the record");
    }

    /// Held spent pre-keys: kept while held, returned again, at most a
    /// bundle's worth (the oldest wiped first), in the record, and wiped
    /// when the hold ends; not held, a used pre-key is gone.
    #[test]
    fn spent_prekeys_are_held_until_released() {
        let mut store = Store::generate().unwrap();
        let first = store.bundle().prekeys[0].0;
        let pair = store.take_prekey(first).unwrap();
        assert_eq!(store.take_prekey(first), None, "not held: gone");
        store.refill_prekeys().unwrap();
        assert!(!store.hold_spent_prekeys(true));
        let held = store.bundle().prekeys[0].0;
        let pair = (pair, store.take_prekey(held).unwrap());
        assert!(store.bundle().prekeys.iter().all(|(id, _)| *id != held), "out of the bundle");
        assert_eq!(store.take_prekey(held).as_ref(), Some(&pair.1), "held: there again");
        assert_eq!(store.take_prekey_for(held, store.signed.id, &[6; 32], &[7; 32]).unwrap(), pair.1);
        assert_eq!(store.take_prekey_for(held, store.signed.id, &[6; 32], &[7; 32]), Err(Error::State), "one key exchange once");
        let back = Store::from_bytes(&store.to_bytes()).unwrap();
        assert_eq!((back.spent_prekeys(), back.holding), (1, true), "the record holds as the store did");
        for _ in 0..MAX_SPENT_PREKEYS + 5 {
            store.refill_prekeys().unwrap();
            let id = store.bundle().prekeys[0].0;
            store.take_prekey(id).unwrap();
        }
        assert_eq!(store.spent_prekeys(), MAX_SPENT_PREKEYS);
        assert_eq!(store.take_prekey(held), None, "the oldest wiped first");
        assert!(store.hold_spent_prekeys(false));
        assert!(!store.hold_spent_prekeys(false), "nothing more to wipe");
        assert_eq!(store.spent_prekeys(), 0);
        let back = Store::from_bytes(&store.to_bytes()).unwrap();
        assert_eq!((back.spent_prekeys(), back.holding), (0, false));
    }

    /// A record holding more spent pre-keys than a store keeps, or one
    /// whose id another key has, is not a store.
    #[test]
    fn a_record_of_too_many_spent_prekeys_is_refused() {
        let mut store = Store::generate().unwrap();
        store.hold_spent_prekeys(true);
        let id = store.bundle().prekeys[0].0;
        store.take_prekey(id).unwrap();
        let mut twice = store.clone();
        twice.prekeys.push(twice.spent[0].clone());
        assert_eq!(Store::from_bytes(&twice.to_bytes()), Err(Error::Encoding));
        let mut many = store.clone();
        while many.spent.len() <= MAX_SPENT_PREKEYS {
            let next = PreKey { id: many.take_id(), pair: KeyPair::generate().unwrap() };
            many.spent.push(next);
        }
        assert_eq!(Store::from_bytes(&many.to_bytes()), Err(Error::Encoding));
    }

    /// The store written in one pass is the record written before (each
    /// nested message into a writer of its own, then copied in), byte for
    /// byte, and its length is known before it is written (2026-11-22,
    /// N01): ids of one to five varint bytes, both signed pre-keys,
    /// accepted base keys.
    #[test]
    fn the_record_written_in_one_pass_is_the_record_written_before() {
        fn nested(store: &Store) -> Vec<u8> {
            let signed = |signed: &SignedPreKey| {
                let mut message = Writer::new();
                message.uint(1, signed.id.into()).bytes(2, &signed.pair.secret).bytes(3, &signed.signature).bytes(4, &signed.signature_v2);
                message.finish()
            };
            let mut out = Writer::new();
            out.bytes(1, &store.identity.secret).bytes(2, &signed(&store.signed));
            if let Some(previous) = &store.previous {
                out.bytes(3, &signed(previous));
            }
            for prekey in &store.prekeys {
                let mut message = Writer::new();
                message.uint(1, prekey.id.into()).bytes(2, &prekey.pair.secret);
                out.bytes(4, &message.finish());
            }
            out.uint(5, store.next_id.into());
            for (id, sender, base) in &store.accepted {
                let mut message = Writer::new();
                message.uint(1, (*id).into()).bytes(2, base).bytes(3, sender);
                out.bytes(6, &message.finish());
            }
            for prekey in &store.spent {
                let mut message = Writer::new();
                message.uint(1, prekey.id.into()).bytes(2, &prekey.pair.secret);
                out.bytes(7, &message.finish());
            }
            if store.holding {
                out.uint(8, 1);
            }
            out.finish()
        }
        // (2, not 1: the generated store's first signed pre-key has id 1,
        // and a record whose ids collide is refused on reading.)
        for first in [2, 120, 20_000, 3_000_000, u32::MAX - 200] {
            for held in [false, true] {
                let mut store = Store::generate().unwrap();
                store.renumber_prekeys(first).unwrap();
                store.rotate_signed_prekey().unwrap();
                store.note_accepted_base(store.signed.id, &[3; 32], &[9; 32]).unwrap();
                store.note_accepted_base(store.previous.as_ref().unwrap().id, &[4; 32], &[8; 32]).unwrap();
                if held {
                    store.hold_spent_prekeys(true);
                    let (one, two) = (store.bundle().prekeys[0].0, store.bundle().prekeys[1].0);
                    store.take_prekey(one).unwrap();
                    store.take_prekey(two).unwrap();
                    assert_eq!(store.spent_prekeys(), 2);
                }
                let bytes = store.to_bytes();
                assert_eq!(store.encoded_len(), bytes.len(), "{first} held {held}");
                assert_eq!(*bytes, nested(&store), "{first} held {held}");
                assert_eq!(store.signed.to_bytes().len(), store.signed.encoded_len());
                let back = Store::from_bytes(&bytes).unwrap();
                assert_eq!((back.spent_prekeys(), back.holding), (if held { 2 } else { 0 }, held));
            }
        }
    }

    /// The bytes hold every secret of the device, and are of a type that
    /// wipes itself.
    #[test]
    fn the_bytes_are_zeroize_on_drop() {
        fn wiped_on_drop<T: zeroize::ZeroizeOnDrop>(_: &T) {}
        let store = Store::generate().unwrap();
        wiped_on_drop(&store.to_bytes());
        wiped_on_drop(&store.signed.to_bytes());
    }

    /// A reader of both profiles (python-omemo) takes one identity from
    /// either bundle: the Ed25519 point of OMEMO 0.3's key under the sign bit
    /// its signature carries is the key OMEMO 2's bundle publishes.
    #[test]
    fn both_bundles_of_a_new_device_name_one_ed25519_identity() {
        for _ in 0..24 {
            let store = Store::generate().unwrap();
            let legacy = store.bundle();
            let mut point = xeddsa::montgomery_to_ed25519(&legacy.identity).unwrap();
            point[31] |= legacy.signed_prekey.2[63] & 0x80;
            assert_eq!(point, store.bundle_for::<V2>().identity);
        }
    }

    #[test]
    fn bundle_is_signed() {
        let store = Store::generate().unwrap();
        let bundle = store.bundle();
        assert_eq!(bundle.identity, store.identity().public);
        assert_eq!(bundle.prekeys.len(), PREKEYS);
        let (id, public, signature) = bundle.signed_prekey;
        assert_eq!(id, 1);
        assert_eq!(bundle.prekeys.first().unwrap().0, 2);
        assert_eq!(bundle.prekeys.last().unwrap().0, 101);
        xeddsa::verify(&bundle.identity, &wire::encode_key::<Legacy>(&public), &signature).unwrap();
        // Over the bare 32 bytes it does not: the 0x05 byte is signed too.
        assert_eq!(xeddsa::verify(&bundle.identity, &public, &signature), Err(Error::Crypto));
    }

    #[test]
    fn refill_never_repeats_an_id() {
        let mut store = Store::generate().unwrap();
        assert_eq!(store.refill_prekeys().unwrap(), 0);
        let mut seen: HashSet<u32> = ids(&store).into_iter().collect();
        for id in 20..30 {
            store.take_prekey(id).unwrap();
        }
        assert_eq!(store.refill_prekeys().unwrap(), 10);
        assert_eq!(store.bundle().prekeys.len(), PREKEYS);
        let fresh: Vec<u32> = ids(&store).into_iter().filter(|id| !(20..30).contains(id)).filter(|id| !seen.contains(id)).collect();
        assert_eq!(fresh.len(), 10);
        seen.extend(fresh);
        store.rotate_signed_prekey().unwrap();
        assert!(!seen.contains(&store.signed.id));
    }

    #[test]
    fn rotation_keeps_one_previous() {
        let mut store = Store::generate().unwrap();
        let mut signed = vec![store.signed.clone()];
        for _ in 0..3 {
            store.rotate_signed_prekey().unwrap();
            signed.push(store.signed.clone());
        }
        let [first, second, previous, current] = &signed[..] else { unreachable!() };
        assert_eq!(store.signed_prekey(current.id), Some(&current.pair));
        assert_eq!(store.signed_prekey(previous.id), Some(&previous.pair));
        assert_eq!(store.signed_prekey(second.id), None);
        assert_eq!(store.signed_prekey(first.id), None);
        assert_eq!(store.signed_prekey(9999), None);
        let (_, public, signature) = store.bundle().signed_prekey;
        assert_eq!(public, current.pair.public);
        xeddsa::verify(&store.identity().public, &wire::encode_key::<Legacy>(&public), &signature).unwrap();
    }

    #[test]
    fn prekey_taken_once() {
        let mut store = Store::generate().unwrap();
        let public = store.bundle().prekeys[0].1;
        assert_eq!(store.take_prekey(2).unwrap().public, public);
        assert_eq!(store.take_prekey(2), None);
        assert_eq!(store.bundle().prekeys.len(), PREKEYS - 1);
    }

    #[test]
    fn fingerprint() {
        let key: Key = std::array::from_fn(|i| (i * 8) as u8);
        assert_eq!(Store::fingerprint(&key), "0008101820283038404850586068707880889098a0a8b0b8c0c8d0d8e0e8f0f8");
    }

    #[test]
    fn debug_hides_secrets() {
        let store = Store::generate().unwrap();
        let debug = format!("{store:?}");
        assert!(debug.contains(&format!("{:?}", store.identity.public)));
        assert!(!debug.contains(&format!("{:?}", store.identity.secret)));
        assert!(!debug.contains(&format!("{:?}", store.signed.pair.secret)));
        assert!(!debug.contains(&format!("{:?}", store.prekeys[0].pair.secret)));
        // A sealed payload's and an unwrapped key's: session.rs's
        // debug_hides_key_material.
    }

    #[test]
    fn refusals() {
        let store = Store::generate().unwrap();
        let signed = store.signed.to_bytes();
        let identity = &store.identity.secret;
        assert_eq!(Store::from_bytes(&[]), Err(Error::Encoding));
        assert_eq!(Store::from_bytes(&[0xff; 8]), Err(Error::Encoding));
        // Each record is whole but for one flaw.
        let record = |build: &dyn Fn(&mut Writer)| {
            let mut writer = Writer::new();
            build(&mut writer);
            Store::from_bytes(&writer.finish())
        };
        assert_eq!(record(&|w| _ = w.bytes(1, identity).bytes(2, &signed).uint(5, 200)).unwrap().signed, store.signed);
        assert_eq!(record(&|w| _ = w.bytes(1, identity).uint(5, 200)), Err(Error::Encoding));
        assert_eq!(record(&|w| _ = w.bytes(2, &signed).uint(5, 200)), Err(Error::Encoding));
        assert_eq!(record(&|w| _ = w.bytes(1, &identity[..31]).bytes(2, &signed).uint(5, 200)), Err(Error::Encoding));
        assert_eq!(record(&|w| _ = w.bytes(1, identity).bytes(2, &signed[..signed.len() - 1]).uint(5, 200)), Err(Error::Encoding));
        assert_eq!(record(&|w| _ = w.bytes(1, identity).bytes(2, &signed)), Err(Error::Encoding));
        assert_eq!(record(&|w| _ = w.bytes(1, identity).bytes(2, &signed).uint(5, 1 << 32)), Err(Error::Encoding));
        assert_eq!(record(&|w| _ = w.bytes(1, identity).bytes(2, &signed).uint(4, 7).uint(5, 200)), Err(Error::Encoding));
        assert_eq!(record(&|w| _ = w.bytes(1, identity).bytes(2, &signed).bytes(4, &[0xff]).uint(5, 200)), Err(Error::Encoding));
        assert_eq!(record(&|w| _ = w.bytes(1, identity).bytes(2, &signed).bytes(4, &[]).uint(5, 200)), Err(Error::Encoding));
        assert_eq!(record(&|w| _ = w.bytes(1, identity).bytes(2, &signed).uint(5, 200).uint(6, 1)), Err(Error::Encoding), "an accepted base key that is a number");
        let too_many = |w: &mut Writer| {
            w.bytes(1, identity).bytes(2, &signed).uint(5, 200);
            for _ in 0..=MAX_ACCEPTED_BASES {
                let mut entry = Writer::new();
                entry.uint(1, 1).bytes(2, &[7; 32]);
                w.bytes(6, &entry.finish());
            }
        };
        assert_eq!(record(&too_many), Err(Error::Encoding), "more accepted base keys than are kept");
    }

    #[test]
    fn from_bytes_refuses_duplicate_ids_and_a_stale_counter() {
        let store = Store::generate().unwrap();
        assert!(Store::from_bytes(&store.to_bytes()).is_ok());
        let refused = |change: &dyn Fn(&mut Store)| {
            let mut bad = store.clone();
            change(&mut bad);
            Store::from_bytes(&bad.to_bytes())
        };
        assert_eq!(refused(&|s| s.prekeys[1].id = s.prekeys[0].id), Err(Error::Encoding), "a pre-key id twice");
        assert_eq!(refused(&|s| s.prekeys[0].id = s.signed.id), Err(Error::Encoding), "a pre-key's id the signed pre-key's");
        assert_eq!(refused(&|s| s.prekeys[0].id = 0), Err(Error::Encoding), "id 0");
        assert_eq!(refused(&|s| s.next_id = 101), Err(Error::Encoding), "a counter that would reissue 101");
        assert_eq!(refused(&|s| s.signed.signature[0] ^= 1), Err(Error::Encoding), "a signature that does not verify");
        let mut rotated = store.clone();
        rotated.rotate_signed_prekey().unwrap();
        assert!(Store::from_bytes(&rotated.to_bytes()).is_ok());
        rotated.previous.as_mut().unwrap().signature[5] ^= 1;
        assert_eq!(Store::from_bytes(&rotated.to_bytes()), Err(Error::Encoding), "nor the previous one's");
    }

    #[test]
    fn forgetting_the_previous_signed_prekey_forgets_it_and_its_base_keys() {
        let mut store = Store::generate().unwrap();
        assert!(!store.forget_previous_signed_prekey(), "none yet");
        let first = store.signed.id;
        store.rotate_signed_prekey().unwrap();
        store.note_accepted_base(first, &[5; 32], &[4; 32]).unwrap();
        assert!(store.signed_prekey(first).is_some());
        assert!(store.forget_previous_signed_prekey());
        assert_eq!((store.signed_prekey(first), store.accepted.len()), (None, 0));
        assert!(store.signed_prekey(store.signed.id).is_some(), "the current one stays");
        assert_eq!(Store::from_bytes(&store.to_bytes()).unwrap(), store);
    }

    // A signed-byte reading of an id (upstream tacky's zippy, 2026-10-12)
    // would turn 128 into -128; ids are protobuf varints here, read back as
    // u32 whatever their size, and refused only past it.
    #[test]
    fn prekey_ids_past_a_byte_survive_to_bytes() {
        let wide = [127, 128, 255, 256, 300, 65_535, 65_536, (1 << 24) - 1, 1 << 24, (1 << 31) - 1, 1 << 31, u32::MAX - 1];
        let mut store = Store::generate().unwrap();
        store.prekeys.truncate(wide.len());
        for (prekey, id) in store.prekeys.iter_mut().zip(wide) {
            prekey.id = id;
        }
        store.next_id = u32::MAX;
        let back = Store::from_bytes(&store.to_bytes()).unwrap();
        assert_eq!(back, store);
        assert_eq!(back.bundle().prekeys.iter().map(|(id, _)| *id).collect::<Vec<_>>(), wide);
        for id in wide {
            assert!(back.clone().take_prekey(id).is_some(), "pre-key {id}");
        }
        // A refill from such a store numbers on past the byte too.
        let mut renumbered = Store::generate().unwrap();
        renumbered.renumber_prekeys(126).unwrap();
        let ids = ids(&Store::from_bytes(&renumbered.to_bytes()).unwrap());
        assert!(ids.contains(&127) && ids.contains(&128) && ids.contains(&225), "{ids:?}");
    }

    #[test]
    fn ids_wrap_past_zero() {
        let mut store = Store::generate().unwrap();
        store.next_id = u32::MAX;
        assert_eq!(store.take_id(), u32::MAX);
        assert_eq!(store.take_id(), 1);
    }
    #[test]
    fn the_omemo_2_bundle_shares_the_keys_and_signs_its_own_way() {
        let store = Store::generate().unwrap();
        let (legacy, modern) = (store.bundle(), store.bundle_for::<V2>());
        assert_eq!(modern.identity, V2::identity_key(store.identity()));
        assert_eq!(xeddsa::ed25519_to_montgomery(&modern.identity), Ok(legacy.identity), "one identity, two encodings");
        assert_eq!((modern.signed_prekey.0, modern.signed_prekey.1, &modern.prekeys), (legacy.signed_prekey.0, legacy.signed_prekey.1, &legacy.prekeys));
        let (_, public, signature) = modern.signed_prekey;
        assert_eq!(xeddsa::verify_ed25519(&modern.identity, &public, &signature), Ok(()), "over the raw 32 bytes");
        assert_eq!(xeddsa::verify_ed25519(&modern.identity, &wire::encode_key::<Legacy>(&public), &signature), Err(Error::Crypto));
        assert_ne!(signature, legacy.signed_prekey.2);
        // A rotation signs the new key both ways.
        let mut store = store;
        store.rotate_signed_prekey().unwrap();
        let (_, public, signature) = store.bundle_for::<V2>().signed_prekey;
        assert_eq!(xeddsa::verify_ed25519(&modern.identity, &public, &signature), Ok(()));
    }

    #[test]
    fn a_bad_omemo_2_signature_is_refused_on_reading() {
        let mut store = Store::generate().unwrap();
        store.signed.signature_v2[3] ^= 1;
        assert_eq!(Store::from_bytes(&store.to_bytes()), Err(Error::Encoding));
        let mut store = Store::generate().unwrap();
        store.rotate_signed_prekey().unwrap();
        store.previous.as_mut().unwrap().signature_v2[3] ^= 1;
        assert_eq!(Store::from_bytes(&store.to_bytes()), Err(Error::Encoding), "nor the previous one's");
        // Of the wrong length.
        let store = Store::generate().unwrap();
        let mut signed = Writer::new();
        signed.uint(1, 1).bytes(2, &store.signed.pair.secret).bytes(3, &store.signed.signature).bytes(4, &[0; 63]);
        let mut record = Writer::new();
        record.bytes(1, &store.identity.secret).bytes(2, &signed.finish()).uint(5, 200);
        assert_eq!(Store::from_bytes(&record.finish()), Err(Error::Encoding));
    }

    /// A store written before OMEMO 2 (tests/fixtures, version 1): its
    /// OMEMO 0.3 keys and bundle read as they were, OMEMO 2's signature is
    /// made on reading and kept from then on, and the old code's record is
    /// a prefix of what is written back, field for field.
    #[test]
    fn a_store_from_before_omemo_2_reads_and_gains_its_signature() {
        const DIR: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/");
        for name in ["alice", "bob"] {
            let old = std::fs::read(format!("{DIR}v1-{name}.store")).unwrap();
            let fields = protobuf::fields(&old).unwrap();
            let signed = protobuf::fields(protobuf::bytes(&fields, 2).unwrap().unwrap()).unwrap();
            assert!(protobuf::bytes(&signed, 4).unwrap().is_none(), "the fixture has no OMEMO 2 signature");
            let store = Store::from_bytes(&old).unwrap();
            assert_eq!(store.signed.signature, array::<64>(protobuf::bytes(&signed, 3).unwrap()).unwrap(), "OMEMO 0.3's as it was");
            assert_eq!(store.identity.secret, array::<32>(protobuf::bytes(&fields, 1).unwrap()).unwrap());
            store.signed.verify::<V2>(&store.identity).unwrap();
            let again = store.to_bytes();
            let reread = Store::from_bytes(&again).unwrap();
            assert_eq!(reread, store, "the signature made once is kept");
            assert_eq!(reread.bundle(), store.bundle());
        }
    }
}
