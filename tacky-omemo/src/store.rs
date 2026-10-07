//! A device's keys: the identity, the signed pre-key with its predecessor,
//! the one-time pre-keys, and the bundle made of their public halves.
//!
//! The host persists what [`Store::to_bytes`] gives it after every change
//! and never sees a secret otherwise; the bundle is what it publishes.

use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use crate::protobuf::{self, Value, Writer};
use crate::{Error, Key, KeyPair, Legacy, Signature, wire, xeddsa};

/// How many one-time pre-keys a bundle offers, libsignal's and picomemo's
/// count: [`Store::refill_prekeys`] tops the store up to it.
pub const PREKEYS: usize = 100;

/// How many base keys of key exchanges without a one-time pre-key a store
/// remembers ([`Store::note_accepted_base`]), oldest forgotten first.
pub const MAX_ACCEPTED_BASES: usize = 2000;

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
    /// XEdDSA over the encoded public key, by the identity.
    pub signature: Signature,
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
    /// pre-key, each with the signed pre-key it was made against, oldest
    /// first: such a key exchange consumes nothing, so without these it
    /// could be accepted again once the host has dropped the session it
    /// made. An entry goes with its signed pre-key, and the oldest past
    /// [`MAX_ACCEPTED_BASES`].
    accepted: Vec<(u32, Key)>,
}

impl Store {
    /// A new device: a fresh identity, a signed pre-key and [`PREKEYS`]
    /// pre-keys.
    pub fn generate() -> Result<Self, Error> {
        let identity = KeyPair::generate()?;
        let signed = SignedPreKey::generate(1, &identity)?;
        let mut store = Store { identity, signed, previous: None, prekeys: Vec::with_capacity(PREKEYS), next_id: 2, accepted: Vec::new() };
        store.refill_prekeys()?;
        Ok(store)
    }

    /// The identity pair.
    pub fn identity(&self) -> &KeyPair {
        &self.identity
    }

    /// The bundle to publish.
    pub fn bundle(&self) -> Bundle {
        Bundle {
            identity: self.identity.public,
            signed_prekey: (self.signed.id, self.signed.pair.public, self.signed.signature),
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
            self.accepted.retain(|(id, _)| *id != forgotten.id);
        }
        Ok(())
    }

    /// Forget the previous signed pre-key, and the base keys noted against
    /// it, once the messages made against the bundle before the last
    /// rotation have had time to arrive, so its secret lives for that
    /// window rather than until the next rotation. Whether there was one.
    pub fn forget_previous_signed_prekey(&mut self) -> bool {
        let Some(forgotten) = self.previous.take() else { return false };
        self.accepted.retain(|(id, _)| *id != forgotten.id);
        true
    }

    /// Note that a key exchange with base key `base` against the signed
    /// pre-key `signed_prekey_id` and without a one-time pre-key was
    /// accepted: [`Error::State`] when it was noted before, the key
    /// exchange being a replay.
    pub fn note_accepted_base(&mut self, signed_prekey_id: u32, base: &Key) -> Result<(), Error> {
        if self.accepted.iter().any(|(_, seen)| seen == base) {
            return Err(Error::State);
        }
        self.accepted.push((signed_prekey_id, *base));
        let excess = self.accepted.len().saturating_sub(MAX_ACCEPTED_BASES);
        self.accepted.drain(..excess);
        Ok(())
    }

    /// Remove and return the one-time pre-key `id`: a pre-key message used
    /// it, and it is never used again. `None` when it is gone already.
    pub fn take_prekey(&mut self, id: u32) -> Option<KeyPair> {
        let index = self.prekeys.iter().position(|prekey| prekey.id == id)?;
        Some(self.prekeys.remove(index).pair)
    }

    /// The signed pre-key `id`: the current one or the previous.
    pub fn signed_prekey(&self, id: u32) -> Option<&KeyPair> {
        std::iter::once(&self.signed).chain(&self.previous).find(|signed| signed.id == id).map(|signed| &signed.pair)
    }

    /// The fingerprint clients show and compare: the identity public key's
    /// 32 bytes as 64 lowercase hex digits (Conversations' and Gajim's form
    /// for OMEMO 0.3, without the 0x05 byte).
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
        //   2  signed pre-key             message: 1 id, 2 secret, 3 signature
        //   3  previous signed pre-key    the same message, absent when none
        //   4  one-time pre-key, repeated message: 1 id, 2 secret
        //   5  next id                    uint32
        //   6  accepted base key, repeated message: 1 signed pre-key id, 2 base key
        //      (absent from records before 2026-10-07, read as none)
        let mut store = Writer::new();
        store.bytes(1, &self.identity.secret).bytes(2, &self.signed.to_bytes());
        if let Some(previous) = &self.previous {
            store.bytes(3, &previous.to_bytes());
        }
        for prekey in &self.prekeys {
            let mut message = Writer::new();
            message.uint(1, prekey.id.into()).bytes(2, &prekey.pair.secret);
            store.bytes(4, &message.finish_secret());
        }
        store.uint(5, self.next_id.into());
        for (id, base) in &self.accepted {
            let mut message = Writer::new();
            message.uint(1, (*id).into()).bytes(2, base);
            store.bytes(6, &message.finish());
        }
        store.finish_secret()
    }

    /// The inverse of [`Store::to_bytes`]; anything else is
    /// [`Error::Encoding`], a record whose keys do not hold together among
    /// it: an id 0 or used twice, a next id not above every id, a signed
    /// pre-key whose signature does not verify under the identity. Each
    /// would otherwise surface as peers failing to start sessions.
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, Error> {
        let fields = protobuf::fields(bytes)?;
        let prekeys = crate::read_repeated(&fields, 4, |value| match value {
            Value::Bytes(message) => {
                let fields = protobuf::fields(message)?;
                Ok(PreKey { id: id(protobuf::uint(&fields, 1)?)?, pair: KeyPair::from_secret(array(protobuf::bytes(&fields, 2)?)?) })
            }
            Value::Varint(_) => Err(Error::Encoding),
        })?;
        let accepted = crate::read_repeated(&fields, 6, |value| match value {
            Value::Bytes(message) => {
                let fields = protobuf::fields(message)?;
                Ok((id(protobuf::uint(&fields, 1)?)?, array(protobuf::bytes(&fields, 2)?)?))
            }
            Value::Varint(_) => Err(Error::Encoding),
        })?;
        if accepted.len() > MAX_ACCEPTED_BASES {
            return Err(Error::Encoding);
        }
        let store = Store {
            identity: KeyPair::from_secret(array(protobuf::bytes(&fields, 1)?)?),
            signed: SignedPreKey::from_bytes(protobuf::bytes(&fields, 2)?.ok_or(Error::Encoding)?)?,
            previous: protobuf::bytes(&fields, 3)?.map(SignedPreKey::from_bytes).transpose()?,
            prekeys,
            next_id: id(protobuf::uint(&fields, 5)?)?,
            accepted,
        };
        store.check()?;
        Ok(store)
    }

    /// What [`Store::from_bytes`] asks of a record beyond its encoding.
    fn check(&self) -> Result<(), Error> {
        let mut ids: Vec<u32> = self.prekeys.iter().map(|prekey| prekey.id).chain(std::iter::once(&self.signed).chain(&self.previous).map(|signed| signed.id)).collect();
        ids.sort_unstable();
        let unique = ids.windows(2).all(|pair| pair[0] != pair[1]);
        if !unique || ids.first() == Some(&0) || ids.last().is_some_and(|&last| self.next_id <= last) {
            return Err(Error::Encoding);
        }
        for signed in std::iter::once(&self.signed).chain(&self.previous) {
            xeddsa::verify(&self.identity.public, &wire::encode_key::<Legacy>(&signed.pair.public), &signed.signature).map_err(|_| Error::Encoding)?;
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
            signed: SignedPreKey { id, pair, signature: [0; 64] },
            previous: None,
            prekeys: prekey.map(|(id, pair)| PreKey { id, pair }).into_iter().collect(),
            next_id: 1000,
            accepted: Vec::new(),
        }
    }

    /// The next id, counted on. After 2^32 - 1 keys the counter wraps
    /// past 0, which no key may have; no device lives that long.
    fn take_id(&mut self) -> u32 {
        let id = self.next_id;
        self.next_id = id.wrapping_add(1).max(1);
        id
    }
}

impl SignedPreKey {
    /// A fresh signed pre-key `id`, signed by `identity` over its public
    /// key as the wire encodes it, the 0x05 byte included, which is what
    /// libsignal and every OMEMO 0.3 client sign and verify.
    fn generate(id: u32, identity: &KeyPair) -> Result<Self, Error> {
        let pair = KeyPair::generate()?;
        let mut random = [0; 64];
        tacky_crypto::random::fill(&mut random).or(Err(Error::Random))?;
        let signature = xeddsa::sign(&identity.secret, &wire::encode_key::<Legacy>(&pair.public), &random);
        Ok(SignedPreKey { id, pair, signature })
    }

    /// The nested message of fields 2 and 3 of [`Store::to_bytes`].
    fn to_bytes(&self) -> Zeroizing<Vec<u8>> {
        let mut message = Writer::new();
        message.uint(1, self.id.into()).bytes(2, &self.pair.secret).bytes(3, &self.signature);
        message.finish_secret()
    }

    fn from_bytes(message: &[u8]) -> Result<Self, Error> {
        let fields = protobuf::fields(message)?;
        Ok(SignedPreKey {
            id: id(protobuf::uint(&fields, 1)?)?,
            pair: KeyPair::from_secret(array(protobuf::bytes(&fields, 2)?)?),
            signature: array(protobuf::bytes(&fields, 3)?)?,
        })
    }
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
        store.note_accepted_base(store.signed.id, &[9; 32]).unwrap();
        store.note_accepted_base(store.previous.as_ref().unwrap().id, &[8; 32]).unwrap();
        assert_eq!(store.note_accepted_base(store.signed.id, &[8; 32]), Err(Error::State));
        assert_eq!(Store::from_bytes(&store.to_bytes()).unwrap(), store);
        // The rotation that forgets a signed pre-key forgets its base keys.
        store.rotate_signed_prekey().unwrap();
        assert_eq!(store.accepted.len(), 1);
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
        store.note_accepted_base(first, &[4; 32]).unwrap();
        assert!(store.signed_prekey(first).is_some());
        assert!(store.forget_previous_signed_prekey());
        assert_eq!((store.signed_prekey(first), store.accepted.len()), (None, 0));
        assert!(store.signed_prekey(store.signed.id).is_some(), "the current one stays");
        assert_eq!(Store::from_bytes(&store.to_bytes()).unwrap(), store);
    }

    #[test]
    fn ids_wrap_past_zero() {
        let mut store = Store::generate().unwrap();
        store.next_id = u32::MAX;
        assert_eq!(store.take_id(), u32::MAX);
        assert_eq!(store.take_id(), 1);
    }
}
