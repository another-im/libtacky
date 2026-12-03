//! What PQ-OMEMO2 adds to a device's [`Store`]: the ML-DSA-87 half of the
//! hybrid identity, the KEM signed pre-key (the last resort), with the ones
//! rotation retired kept for a grace period (§4.5.1), the one-time KEM
//! pre-keys (32, topped up once a quarter is used), and the tracker of
//! key exchanges against a last-resort key (§4.5.2, §6.4).
//!
//! The EC part of the bundle is the store's own, shared with the other
//! profiles: the identity, the signed pre-key (its OMEMO 0.3 signature is
//! the very one libsignal makes) and the one-time pre-keys. KEM pre-key ids
//! come from the store's one id counter too.

use tacky_crypto::pq::{ml_dsa_87, ml_kem_1024};
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use super::transcript::{self, HybridSignature, KemPreKey as PublicKemPreKey, KexEntry, PqBundle};
use super::{KEM_KEY_LEN, KEM_TAG, PQ_CONTEXT};
use crate::protobuf::{self, Value, Writer};
use crate::store::Store;
use crate::{Error, Key, KeyPair, Signature, xeddsa};

/// How many one-time KEM pre-keys a bundle offers (§4.5.1: about 32).
pub const KEM_PREKEYS: usize = 32;

/// Below this many one-time KEM pre-keys the store tops them up again: once
/// a quarter of the batch is used (§4.5.1, fewer than 24 of 32).
pub const KEM_REFILL_BELOW: usize = KEM_PREKEYS - KEM_PREKEYS / 4;

/// How many spent one-time KEM pre-keys are held at most while the host
/// holds spent pre-keys, the oldest wiped first.
pub const MAX_SPENT_KEM_PREKEYS: usize = KEM_PREKEYS;

/// A KEM pre-key of ours: its id, the pair, and the identity's XEdDSA
/// signature over its wire form (`0x0A ‖ key`).
#[derive(Debug, Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct KemPreKey {
    /// Its id, from the store's counter.
    pub id: u32,
    /// The ML-KEM-1024 pair, kept as its seed.
    pub pair: ml_kem_1024::KeyPair,
    /// `<kem-spks>` or the `<kem-pk>`'s `sig`.
    pub signature: Signature,
}

/// A KEM signed pre-key rotation replaced, kept so a key exchange made
/// against a bundle fetched before still opens, and when it was retired.
#[derive(Debug, Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct RetiredKemPreKey {
    /// The key.
    pub key: KemPreKey,
    /// When it was retired, in the host's seconds.
    pub retired: u64,
}

/// A key exchange against a last-resort key: (KEM pre-key id, EC signed
/// pre-key id, base key), libsignal's `markKyberPreKeyUsed` triple.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Zeroize)]
pub struct LastResortUse {
    /// The KEM pre-key it encapsulated to.
    pub kem_prekey_id: u32,
    /// The EC signed pre-key it used.
    pub signed_prekey_id: u32,
    /// Its base key.
    pub base: Key,
}

/// PQ-OMEMO2's keys in a store.
#[derive(Debug, Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct PqKeys {
    /// The ML-DSA-87 identity, never rotated.
    identity: ml_dsa_87::KeyPair,
    /// The KEM signed pre-key, the last resort.
    signed: KemPreKey,
    /// The ones rotation retired, oldest first.
    retired: Vec<RetiredKemPreKey>,
    /// The one-time KEM pre-keys, in the order the bundle lists them.
    prekeys: Vec<KemPreKey>,
    /// One-time KEM pre-keys used while the host held spent pre-keys.
    spent: Vec<KemPreKey>,
    /// Key exchanges against a last-resort key, or a held one-time key.
    uses: Vec<LastResortUse>,
}

impl KemPreKey {
    /// A fresh KEM pre-key `id`, signed by `identity`.
    fn generate(id: u32, identity: &KeyPair) -> Result<Self, Error> {
        let pair = ml_kem_1024::KeyPair::generate().or(Err(Error::Random))?;
        let random = super::random::<64>()?;
        let signature = xeddsa::sign(&identity.secret, &wire_form(pair.public()), &random);
        Ok(KemPreKey { id, pair, signature })
    }

    /// The bundle's view of it.
    fn public(&self) -> PublicKemPreKey {
        PublicKemPreKey { id: self.id, key: wire_form(self.pair.public()).to_vec(), signature: self.signature }
    }
}

/// An ML-KEM-1024 public key as libsignal serialises it, tag first.
pub fn wire_form(public: &[u8; ml_kem_1024::PUBLIC_KEY_LEN]) -> [u8; KEM_KEY_LEN] {
    let mut out = [KEM_TAG; KEM_KEY_LEN];
    out[1..].copy_from_slice(public);
    out
}

impl PqKeys {
    /// A fresh set: identity, a KEM signed pre-key and [`KEM_PREKEYS`]
    /// one-time ones, ids drawn from `next_id`.
    fn generate(identity: &KeyPair, next_id: &mut dyn FnMut() -> u32) -> Result<Self, Error> {
        let pq_identity = ml_dsa_87::KeyPair::generate().or(Err(Error::Random))?;
        let signed = KemPreKey::generate(next_id(), identity)?;
        let mut keys = PqKeys { identity: pq_identity, signed, retired: Vec::new(), prekeys: Vec::new(), spent: Vec::new(), uses: Vec::new() };
        keys.top_up(identity, next_id)?;
        Ok(keys)
    }

    /// One-time KEM pre-keys made until there are [`KEM_PREKEYS`]; how many.
    fn top_up(&mut self, identity: &KeyPair, next_id: &mut dyn FnMut() -> u32) -> Result<usize, Error> {
        let missing = KEM_PREKEYS.saturating_sub(self.prekeys.len());
        crate::reserve_wiped(&mut self.prekeys, missing);
        for _ in 0..missing {
            self.prekeys.push(KemPreKey::generate(next_id(), identity)?);
        }
        Ok(missing)
    }

    /// The ML-DSA-87 identity's public key (`<pq-ik>`).
    pub fn identity(&self) -> &[u8; ml_dsa_87::PUBLIC_KEY_LEN] {
        self.identity.public()
    }

    /// Both signatures over `transcript`: the ML-DSA-87 one under
    /// [`PQ_CONTEXT`] and the classical identity's XEdDSA.
    fn sign(&self, identity: &KeyPair, transcript: &[u8]) -> Result<HybridSignature, Error> {
        let pq_signature = self.identity.sign(transcript, PQ_CONTEXT).or(Err(Error::Random))?;
        let random = super::random::<64>()?;
        Ok(HybridSignature { pq_identity: self.identity().to_vec(), pq_signature: pq_signature.to_vec(), identity_signature: xeddsa::sign(&identity.secret, transcript, &random) })
    }

    /// Every id the keys hold, for the store's check that none repeats.
    pub(crate) fn ids(&self) -> impl Iterator<Item = u32> + '_ {
        std::iter::once(&self.signed).chain(self.retired.iter().map(|retired| &retired.key)).chain(&self.prekeys).chain(&self.spent).map(|key| key.id)
    }

    /// How many one-time KEM pre-keys the bundle offers.
    pub fn prekey_count(&self) -> usize {
        self.prekeys.len()
    }

    /// The key exchanges against last-resort keys remembered.
    pub fn uses(&self) -> &[LastResortUse] {
        &self.uses
    }

    /// Forget every use whose KEM pre-key the keys no longer hold (§6.4:
    /// pruned by the key's absence, never by age).
    fn forget_orphaned_uses(&mut self) {
        let ids: Vec<u32> = self.ids().collect();
        self.uses.retain(|used| ids.contains(&used.kem_prekey_id));
    }

    /// Note a key exchange against a key that does not go with one use (a
    /// last resort, or a held one-time key): [`Error::State`] when it was
    /// noted before, the exchange being a replay.
    fn note_use(&mut self, used: LastResortUse) -> Result<(), Error> {
        if self.uses.contains(&used) {
            return Err(Error::State);
        }
        self.uses.push(used);
        Ok(())
    }

    /// The bytes of the keys in a store record (field 9 of
    /// [`Store::to_bytes`]): 1 the ML-DSA-87 seed; 2 the KEM signed
    /// pre-key, a message of 1 id, 2 seed (64 bytes), 3 signature; 3 a
    /// retired one, repeated, the same message and 4 when it was retired;
    /// 4 a one-time KEM pre-key, repeated, as 2; 5 a held spent one, as 2;
    /// 6 a last-resort use, repeated, a message of 1 the KEM pre-key id, 2
    /// the signed pre-key id, 3 the base key.
    pub(crate) fn write(&self, writer: &mut Writer) {
        writer.bytes(1, self.identity.seed());
        writer.nested(2, kem_len(&self.signed, None));
        write_kem(writer, &self.signed, None);
        for retired in &self.retired {
            writer.nested(3, kem_len(&retired.key, Some(retired.retired)));
            write_kem(writer, &retired.key, Some(retired.retired));
        }
        for key in &self.prekeys {
            writer.nested(4, kem_len(key, None));
            write_kem(writer, key, None);
        }
        for key in &self.spent {
            writer.nested(5, kem_len(key, None));
            write_kem(writer, key, None);
        }
        for used in &self.uses {
            writer.nested(6, use_len(used));
            writer.uint(1, used.kem_prekey_id.into()).uint(2, used.signed_prekey_id.into()).bytes(3, &used.base);
        }
    }

    /// What [`PqKeys::write`] writes, in bytes.
    pub(crate) fn encoded_len(&self) -> usize {
        use protobuf::bytes_len;
        bytes_len(1, ml_dsa_87::SEED_LEN)
            + bytes_len(2, kem_len(&self.signed, None))
            + self.retired.iter().map(|retired| bytes_len(3, kem_len(&retired.key, Some(retired.retired)))).sum::<usize>()
            + self.prekeys.iter().map(|key| bytes_len(4, kem_len(key, None))).sum::<usize>()
            + self.spent.iter().map(|key| bytes_len(5, kem_len(key, None))).sum::<usize>()
            + self.uses.iter().map(|used| bytes_len(6, use_len(used))).sum::<usize>()
    }

    /// The inverse of [`PqKeys::write`], each KEM pre-key's signature
    /// verified under `identity` ([`Error::Encoding`] otherwise, as for the
    /// store's signed pre-keys).
    pub(crate) fn read(bytes: &[u8], identity: &KeyPair) -> Result<Self, Error> {
        let fields = protobuf::fields(bytes)?;
        let seed: [u8; ml_dsa_87::SEED_LEN] = fixed(protobuf::bytes(&fields, 1)?)?;
        let read_key = |value: &Value| match value {
            Value::Bytes(message) => read_kem(message, identity),
            Value::Varint(_) => Err(Error::Encoding),
        };
        let retired = crate::read_repeated(&fields, 3, |value| {
            let (key, retired) = read_key(value)?;
            Ok(RetiredKemPreKey { key, retired: retired.ok_or(Error::Encoding)? })
        })?;
        let plain = |number| crate::read_repeated(&fields, number, |value| match read_key(value)? {
            (key, None) => Ok(key),
            (_, Some(_)) => Err(Error::Encoding),
        });
        let uses = crate::read_repeated(&fields, 6, |value| match value {
            Value::Bytes(message) => {
                let fields = protobuf::fields(message)?;
                Ok(LastResortUse { kem_prekey_id: id(protobuf::uint(&fields, 1)?)?, signed_prekey_id: id(protobuf::uint(&fields, 2)?)?, base: fixed(protobuf::bytes(&fields, 3)?)? })
            }
            Value::Varint(_) => Err(Error::Encoding),
        })?;
        let signed = match read_key(&Value::Bytes(protobuf::bytes(&fields, 2)?.ok_or(Error::Encoding)?))? {
            (key, None) => key,
            (_, Some(_)) => return Err(Error::Encoding),
        };
        let keys = PqKeys { identity: ml_dsa_87::KeyPair::from_seed(&seed), signed, retired, prekeys: plain(4)?, spent: plain(5)?, uses };
        if keys.spent.len() > MAX_SPENT_KEM_PREKEYS {
            return Err(Error::Encoding);
        }
        Ok(keys)
    }
}

/// The length of a KEM pre-key's message in [`PqKeys::write`].
fn kem_len(key: &KemPreKey, retired: Option<u64>) -> usize {
    protobuf::uint_len(1, key.id.into())
        + protobuf::bytes_len(2, ml_kem_1024::SEED_LEN)
        + protobuf::bytes_len(3, key.signature.len())
        + retired.map_or(0, |at| protobuf::uint_len(4, at))
}

/// A KEM pre-key's message.
fn write_kem(writer: &mut Writer, key: &KemPreKey, retired: Option<u64>) {
    writer.uint(1, key.id.into()).bytes(2, key.pair.seed()).bytes(3, &key.signature);
    if let Some(at) = retired {
        writer.uint(4, at);
    }
}

/// The length of a last-resort use's message.
fn use_len(used: &LastResortUse) -> usize {
    protobuf::uint_len(1, used.kem_prekey_id.into()) + protobuf::uint_len(2, used.signed_prekey_id.into()) + protobuf::bytes_len(3, used.base.len())
}

/// A KEM pre-key's message, its signature verified under `identity`, and
/// when it was retired if it says.
fn read_kem(message: &[u8], identity: &KeyPair) -> Result<(KemPreKey, Option<u64>), Error> {
    let fields = protobuf::fields(message)?;
    let seed: Zeroizing<[u8; ml_kem_1024::SEED_LEN]> = Zeroizing::new(fixed(protobuf::bytes(&fields, 2)?)?);
    let key = KemPreKey { id: id(protobuf::uint(&fields, 1)?)?, pair: ml_kem_1024::KeyPair::from_seed(&seed), signature: fixed(protobuf::bytes(&fields, 3)?)? };
    xeddsa::verify(&identity.public, &wire_form(key.pair.public()), &key.signature).or(Err(Error::Encoding))?;
    Ok((key, protobuf::uint(&fields, 4)?))
}

/// A field of exactly `N` bytes.
fn fixed<const N: usize>(field: Option<&[u8]>) -> Result<[u8; N], Error> {
    field.ok_or(Error::Encoding)?.try_into().or(Err(Error::Encoding))
}

/// An id: present, within 32 bits, not 0.
fn id(field: Option<u64>) -> Result<u32, Error> {
    match field.map(u32::try_from) {
        Some(Ok(id)) if id != 0 => Ok(id),
        _ => Err(Error::Encoding),
    }
}

/// What a key exchange took from the store: the KEM pair to decapsulate
/// with, and the one-time KEM pre-key consumed, if it was one.
#[derive(Debug)]
pub struct TakenKem {
    /// The pair.
    pub pair: ml_kem_1024::KeyPair,
    /// The one-time KEM pre-key used up, `None` for a last resort.
    pub one_time: Option<u32>,
}

impl Store {
    /// The store's PQ-OMEMO2 keys: [`Error::State`] when it has none (a
    /// store kept before the profile was built; [`Store::refill_kem_prekeys`]
    /// makes them).
    pub fn pq_keys(&self) -> Result<&PqKeys, Error> {
        self.pq.as_ref().ok_or(Error::State)
    }

    fn pq_keys_mut(&mut self) -> Result<&mut PqKeys, Error> {
        self.pq.as_mut().ok_or(Error::State)
    }

    /// Make the PQ-OMEMO2 keys of a store that has none.
    pub(crate) fn generate_pq(&mut self) -> Result<(), Error> {
        let identity = self.identity().clone();
        let keys = PqKeys::generate(&identity, &mut || self.take_id())?;
        self.pq = Some(keys);
        Ok(())
    }

    /// The bundle to publish under PQ-OMEMO2: the EC part as OMEMO 0.3's
    /// (the same keys and signature), the KEM signed pre-key and the
    /// one-time KEM pre-keys, and both identities' signatures over the v4
    /// transcript of exactly this bundle, made afresh.
    pub fn pq_bundle(&self) -> Result<PqBundle, Error> {
        let keys = self.pq_keys()?;
        let ec = self.bundle();
        let mut bundle = PqBundle {
            identity: ec.identity,
            signed_prekey: ec.signed_prekey,
            prekeys: ec.prekeys,
            kem_signed_prekey: keys.signed.public(),
            kem_prekeys: keys.prekeys.iter().map(KemPreKey::public).collect(),
            hybrid: HybridSignature { pq_identity: Vec::new(), pq_signature: Vec::new(), identity_signature: [0; 64] },
        };
        bundle.hybrid.pq_identity = keys.identity().to_vec();
        bundle.hybrid = keys.sign(self.identity(), &bundle.transcript())?;
        Ok(bundle)
    }

    /// Top the one-time KEM pre-keys up to [`KEM_PREKEYS`] once fewer than
    /// [`KEM_REFILL_BELOW`] are left; how many were made. A store without
    /// PQ-OMEMO2 keys gets them all here.
    pub fn refill_kem_prekeys(&mut self) -> Result<usize, Error> {
        if self.pq.is_none() {
            self.generate_pq()?;
            return Ok(KEM_PREKEYS);
        }
        if self.pq_keys()?.prekeys.len() >= KEM_REFILL_BELOW {
            return Ok(0);
        }
        let identity = self.identity().clone();
        let mut keys = self.pq.take().expect("checked above");
        let made = keys.top_up(&identity, &mut || self.take_id());
        self.pq = Some(keys);
        made
    }

    /// A new KEM signed pre-key; the current one is retired at `now` and
    /// kept until [`Store::prune_kem_prekeys`].
    pub fn rotate_kem_signed_prekey(&mut self, now: u64) -> Result<(), Error> {
        self.pq_keys()?;
        let identity = self.identity().clone();
        let id = self.take_id();
        let next = KemPreKey::generate(id, &identity)?;
        let keys = self.pq_keys_mut()?;
        let old = std::mem::replace(&mut keys.signed, next);
        keys.retired.push(RetiredKemPreKey { key: old, retired: now });
        Ok(())
    }

    /// Wipe the retired KEM signed pre-keys retired before `before`, and the
    /// last-resort uses of keys no longer held; how many keys went.
    pub fn prune_kem_prekeys(&mut self, before: u64) -> usize {
        let Some(keys) = self.pq.as_mut() else { return 0 };
        let count = keys.retired.len();
        keys.retired.retain(|retired| retired.retired >= before);
        let gone = count - keys.retired.len();
        keys.forget_orphaned_uses();
        gone
    }

    /// The `<pq-auth>` of a header with a key exchange: both identities'
    /// signatures over the handshake transcript of our bare JID `sender`,
    /// our device id `sid` and the header's `entries`.
    pub fn kex_auth_sign(&self, sender: &str, sid: u32, entries: &[KexEntry]) -> Result<HybridSignature, Error> {
        let keys = self.pq_keys()?;
        let transcript = transcript::kex_auth_transcript(sender, sid, &self.identity().public, keys.identity(), entries);
        keys.sign(self.identity(), &transcript)
    }

    /// The KEM pair a key exchange with base key `base` against the EC
    /// signed pre-key `signed_prekey_id` names by `kem_prekey_id`, taken as
    /// libsignal's `markKyberPreKeyUsed` takes it: a one-time key leaves the
    /// store (held as spent while the host holds them, its base key noted);
    /// a last-resort key (the KEM signed pre-key or a retired one) stays,
    /// its (id, signed pre-key id, base key) noted, and the same triple
    /// again is [`Error::State`], a replay (§4.5.2). [`Error::Prekey`] when
    /// the store has no such key.
    pub fn take_kem_prekey(&mut self, kem_prekey_id: u32, signed_prekey_id: u32, base: &Key) -> Result<TakenKem, Error> {
        let holding = self.holding;
        let keys = self.pq_keys_mut().or(Err(Error::Prekey))?;
        let used = LastResortUse { kem_prekey_id, signed_prekey_id, base: *base };
        let last_resort = std::iter::once(&keys.signed).chain(keys.retired.iter().map(|retired| &retired.key)).find(|key| key.id == kem_prekey_id).map(|key| key.pair.clone());
        if let Some(pair) = last_resort {
            keys.note_use(used)?;
            return Ok(TakenKem { pair, one_time: None });
        }
        if let Some(index) = keys.prekeys.iter().position(|key| key.id == kem_prekey_id) {
            let key = keys.prekeys.remove(index);
            let pair = key.pair.clone();
            if holding {
                keys.note_use(used)?;
                if keys.spent.len() >= MAX_SPENT_KEM_PREKEYS {
                    keys.spent.remove(0);
                }
                keys.spent.push(key);
                keys.forget_orphaned_uses();
            }
            return Ok(TakenKem { pair, one_time: Some(kem_prekey_id) });
        }
        let pair = keys.spent.iter().find(|key| key.id == kem_prekey_id).map(|key| key.pair.clone()).ok_or(Error::Prekey)?;
        keys.note_use(used)?;
        Ok(TakenKem { pair, one_time: Some(kem_prekey_id) })
    }

    /// Wipe the held spent one-time KEM pre-keys (the hold is over).
    /// Whether there were any.
    pub(crate) fn wipe_spent_kem_prekeys(&mut self) -> bool {
        let Some(keys) = self.pq.as_mut() else { return false };
        if keys.spent.is_empty() {
            return false;
        }
        keys.spent.clear();
        keys.forget_orphaned_uses();
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store() -> Store {
        Store::generate().unwrap()
    }

    #[test]
    fn a_new_store_has_its_pq_keys_and_their_bundle_verifies() {
        let store = store();
        let keys = store.pq_keys().unwrap();
        assert_eq!(keys.prekey_count(), KEM_PREKEYS);
        let bundle = store.pq_bundle().unwrap();
        assert_eq!(bundle.verify(), Ok(true));
        assert_eq!(bundle.identity, store.identity().public);
        assert_eq!(bundle.kem_prekeys.len(), KEM_PREKEYS);
        assert_eq!(bundle.signed_prekey, store.bundle().signed_prekey, "the EC part is OMEMO 0.3's");
        // Each call signs afresh; both verify.
        let again = store.pq_bundle().unwrap();
        assert_ne!(again.hybrid.pq_signature, bundle.hybrid.pq_signature);
        assert_eq!(again.verify(), Ok(true));
        // A KEM key swapped for another of ours breaks the binding.
        let mut swapped = bundle.clone();
        swapped.kem_prekeys.swap(0, 1);
        assert_eq!(swapped.verify(), Ok(false));
        let mut dropped = bundle.clone();
        dropped.kem_prekeys.pop();
        assert_eq!(dropped.verify(), Ok(false), "a server dropping a key");
    }

    #[test]
    fn the_store_record_keeps_the_pq_keys() {
        let mut store = store();
        store.rotate_kem_signed_prekey(1000).unwrap();
        let base = [5; 32];
        let retired_id = store.pq_keys().unwrap().retired[0].key.id;
        store.take_kem_prekey(retired_id, 1, &base).unwrap();
        store.hold_spent_prekeys(true);
        let one = store.pq_keys().unwrap().prekeys[0].id;
        store.take_kem_prekey(one, 1, &base).unwrap();
        let bytes = store.to_bytes();
        assert_eq!(bytes.len(), store.encoded_len());
        let back = Store::from_bytes(&bytes).unwrap();
        assert_eq!(back, store);
        assert_eq!(back.pq_keys().unwrap().uses().len(), 2);
    }

    #[test]
    fn a_record_whose_kem_signature_fails_or_ids_repeat_is_refused() {
        let mut store = store();
        let mut bad = store.clone();
        bad.pq.as_mut().unwrap().prekeys[3].signature[0] ^= 1;
        assert_eq!(Store::from_bytes(&bad.to_bytes()), Err(Error::Encoding));
        let mut twice = store.clone();
        let keys = twice.pq.as_mut().unwrap();
        keys.prekeys[1].id = keys.prekeys[0].id;
        assert_eq!(Store::from_bytes(&twice.to_bytes()), Err(Error::Encoding));
        let mut clash = store.clone();
        clash.pq.as_mut().unwrap().signed.id = clash.bundle().prekeys[0].0;
        assert_eq!(Store::from_bytes(&clash.to_bytes()), Err(Error::Encoding), "a KEM id an EC pre-key has");
        store.hold_spent_prekeys(true);
        for _ in 0..=MAX_SPENT_KEM_PREKEYS {
            let id = store.pq_keys().unwrap().prekeys[0].id;
            store.take_kem_prekey(id, 1, &[1; 32]).unwrap();
            store.refill_kem_prekeys().unwrap();
        }
        assert_eq!(store.pq_keys().unwrap().spent.len(), MAX_SPENT_KEM_PREKEYS, "the oldest wiped");
        let mut many = store.clone();
        let extra = many.pq.as_ref().unwrap().prekeys[0].clone();
        many.pq.as_mut().unwrap().prekeys.remove(0);
        many.pq.as_mut().unwrap().spent.push(extra);
        assert_eq!(Store::from_bytes(&many.to_bytes()), Err(Error::Encoding), "more held than are kept");
    }

    /// A record field by field, each flaw refused.
    #[test]
    fn malformed_pq_records_are_refused() {
        let store = store();
        let identity = store.identity().clone();
        let keys = store.pq_keys().unwrap();
        let kem = |key: &KemPreKey, retired: Option<u64>| {
            let mut writer = Writer::new();
            write_kem(&mut writer, key, retired);
            writer.finish()
        };
        let read = |build: &dyn Fn(&mut Writer)| {
            let mut writer = Writer::new();
            build(&mut writer);
            PqKeys::read(&writer.finish(), &identity).map(|_| ())
        };
        let seed = keys.identity.seed().to_vec();
        let signed = kem(&keys.signed, None);
        assert_eq!(read(&|w| _ = w.bytes(1, &seed).bytes(2, &signed)), Ok(()));
        assert_eq!(read(&|w| _ = w.bytes(2, &signed)), Err(Error::Encoding), "no identity");
        assert_eq!(read(&|w| _ = w.bytes(1, &seed[1..]).bytes(2, &signed)), Err(Error::Encoding));
        assert_eq!(read(&|w| _ = w.bytes(1, &seed)), Err(Error::Encoding), "no signed KEM key");
        assert_eq!(read(&|w| _ = w.bytes(1, &seed).bytes(2, &kem(&keys.signed, Some(5)))), Err(Error::Encoding), "a current key retired");
        assert_eq!(read(&|w| _ = w.bytes(1, &seed).bytes(2, &signed).bytes(3, &signed)), Err(Error::Encoding), "a retired key without its time");
        assert_eq!(read(&|w| _ = w.bytes(1, &seed).bytes(2, &signed).bytes(4, &kem(&keys.prekeys[0], Some(1)))), Err(Error::Encoding));
        assert_eq!(read(&|w| _ = w.bytes(1, &seed).bytes(2, &signed).uint(4, 1)), Err(Error::Encoding));
        assert_eq!(read(&|w| _ = w.bytes(1, &seed).uint(2, 1)), Err(Error::Encoding));
        assert_eq!(read(&|w| _ = w.bytes(1, &seed).bytes(2, &signed).uint(6, 1)), Err(Error::Encoding));
        let mut bad_use = Writer::new();
        bad_use.uint(1, 0).uint(2, 1).bytes(3, &[0; 32]);
        let bad_use = bad_use.finish();
        assert_eq!(read(&|w| _ = w.bytes(1, &seed).bytes(2, &signed).bytes(6, &bad_use)), Err(Error::Encoding), "id 0");
        let mut no_seed = Writer::new();
        no_seed.uint(1, 9).bytes(3, &keys.signed.signature);
        let no_seed = no_seed.finish();
        assert_eq!(read(&|w| _ = w.bytes(1, &seed).bytes(2, &no_seed)), Err(Error::Encoding));
    }

    #[test]
    fn one_time_kem_prekeys_go_once_and_refill_after_a_quarter() {
        let mut store = store();
        let first = store.pq_keys().unwrap().prekeys[0].id;
        let taken = store.take_kem_prekey(first, 1, &[1; 32]).unwrap();
        assert_eq!(taken.one_time, Some(first));
        assert_eq!(store.take_kem_prekey(first, 1, &[2; 32]).unwrap_err(), Error::Prekey, "gone");
        assert_eq!(store.refill_kem_prekeys().unwrap(), 0, "31 of 32 left");
        for _ in 0..KEM_PREKEYS - KEM_REFILL_BELOW {
            let id = store.pq_keys().unwrap().prekeys[0].id;
            store.take_kem_prekey(id, 1, &[1; 32]).unwrap();
        }
        assert_eq!(store.pq_keys().unwrap().prekey_count(), KEM_REFILL_BELOW - 1);
        assert_eq!(store.refill_kem_prekeys().unwrap(), KEM_PREKEYS - KEM_REFILL_BELOW + 1);
        assert_eq!(store.pq_keys().unwrap().prekey_count(), KEM_PREKEYS);
        assert!(store.pq_keys().unwrap().uses().is_empty(), "nothing noted for a one-time key not held");
        assert_eq!(store.take_kem_prekey(99_999, 1, &[1; 32]).unwrap_err(), Error::Prekey);
    }

    #[test]
    fn a_last_resort_exchange_is_taken_once_per_triple() {
        let mut store = store();
        let signed = store.pq_keys().unwrap().signed.id;
        let taken = store.take_kem_prekey(signed, 1, &[1; 32]).unwrap();
        assert_eq!(taken.one_time, None);
        assert_eq!(taken.pair, store.pq_keys().unwrap().signed.pair);
        assert_eq!(store.take_kem_prekey(signed, 1, &[1; 32]).unwrap_err(), Error::State, "the replay");
        store.take_kem_prekey(signed, 1, &[2; 32]).unwrap();
        store.take_kem_prekey(signed, 2, &[1; 32]).unwrap();
        // Rotated: the old key still opens exchanges, until pruned, and its
        // uses go with it.
        store.rotate_kem_signed_prekey(100).unwrap();
        store.rotate_kem_signed_prekey(200).unwrap();
        assert_eq!(store.take_kem_prekey(signed, 1, &[1; 32]).unwrap_err(), Error::State);
        store.take_kem_prekey(signed, 1, &[3; 32]).unwrap();
        assert_eq!(store.prune_kem_prekeys(100), 0, "retired at 100: not before 100");
        assert_eq!(store.prune_kem_prekeys(150), 1);
        assert_eq!(store.take_kem_prekey(signed, 1, &[4; 32]).unwrap_err(), Error::Prekey);
        assert!(store.pq_keys().unwrap().uses().is_empty(), "the pruned key's uses are gone");
        assert_eq!(store.prune_kem_prekeys(1000), 1);
        assert_eq!(store.prune_kem_prekeys(1000), 0);
    }

    #[test]
    fn held_one_time_kem_prekeys_open_one_exchange_per_base_key() {
        let mut store = store();
        store.hold_spent_prekeys(true);
        let id = store.pq_keys().unwrap().prekeys[0].id;
        store.take_kem_prekey(id, 1, &[1; 32]).unwrap();
        assert_eq!(store.take_kem_prekey(id, 1, &[1; 32]).unwrap_err(), Error::State);
        assert_eq!(store.take_kem_prekey(id, 1, &[2; 32]).unwrap().one_time, Some(id), "another sender's");
        assert!(store.hold_spent_prekeys(false));
        assert_eq!(store.take_kem_prekey(id, 1, &[3; 32]).unwrap_err(), Error::Prekey);
        assert!(store.pq_keys().unwrap().uses().is_empty());
        assert!(!store.wipe_spent_kem_prekeys());
    }

    #[test]
    fn a_store_without_pq_keys_gets_them_on_refill() {
        let mut store = store();
        store.pq = None;
        assert_eq!(store.pq_bundle().unwrap_err(), Error::State);
        assert_eq!(store.kex_auth_sign("a@b", 1, &[]).unwrap_err(), Error::State);
        assert_eq!(store.rotate_kem_signed_prekey(1).unwrap_err(), Error::State);
        assert_eq!(store.take_kem_prekey(1, 1, &[0; 32]).unwrap_err(), Error::Prekey);
        assert_eq!(store.prune_kem_prekeys(1), 0);
        assert!(!store.wipe_spent_kem_prekeys());
        let back = Store::from_bytes(&store.to_bytes()).unwrap();
        assert!(back.pq_keys().is_err(), "no field 9");
        assert_eq!(store.refill_kem_prekeys().unwrap(), KEM_PREKEYS);
        assert_eq!(store.pq_bundle().unwrap().verify(), Ok(true));
    }

    #[test]
    fn kex_auth_signatures_verify_as_the_transcript_says() {
        let store = store();
        let entries = [KexEntry { jid: "Bob@Example.org", rid: 3, message: b"pkm" }];
        let auth = store.kex_auth_sign("alice@example.com", 42, &entries).unwrap();
        let identity = store.identity().public;
        assert_eq!(transcript::kex_auth_verify("alice@example.com", 42, &identity, &auth, &entries), Ok(true));
        assert_eq!(transcript::kex_auth_verify("ALICE@example.com", 42, &identity, &auth, &entries), Ok(true), "case-folded");
        assert_eq!(transcript::kex_auth_verify("alice@example.com", 43, &identity, &auth, &entries), Ok(false));
        assert_eq!(transcript::kex_auth_verify("alice@example.com", 42, &[9; 32], &auth, &entries), Ok(false));
        assert_eq!(transcript::kex_auth_verify("alice@example.com", 42, &identity, &auth, &[]), Ok(false));
        let mut short = auth.clone();
        short.pq_signature.pop();
        assert_eq!(transcript::kex_auth_verify("alice@example.com", 42, &identity, &short, &entries), Err(Error::Encoding));
        let mut forged = auth.clone();
        forged.identity_signature[3] ^= 1;
        assert_eq!(transcript::kex_auth_verify("alice@example.com", 42, &identity, &forged, &entries), Ok(false), "the classical half");
    }

    #[test]
    fn malformed_bundles_are_refused_before_any_check() {
        let bundle = store().pq_bundle().unwrap();
        let mut kyber = bundle.clone();
        kyber.kem_signed_prekey.key[0] = 0x08;
        assert_eq!(kyber.verify(), Err(Error::Encoding));
        let mut short = bundle.clone();
        short.kem_prekeys[5].key.pop();
        assert_eq!(short.verify(), Err(Error::Encoding));
        let mut pq = bundle.clone();
        pq.hybrid.pq_identity.push(0);
        assert_eq!(pq.verify(), Err(Error::Encoding));
        let mut spk = bundle.clone();
        spk.signed_prekey.2[0] ^= 1;
        assert_eq!(spk.verify(), Ok(false));
        let mut kem_sig = bundle.clone();
        kem_sig.kem_prekeys[7].signature[0] ^= 1;
        assert_eq!(kem_sig.verify(), Ok(false));
    }
}
