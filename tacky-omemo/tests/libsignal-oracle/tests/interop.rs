//! tacky-omemo's PQ-OMEMO2 against monocles' libsignal fork, the library the
//! reference clients run: sessions started either way, many messages each
//! way across SPQR's epochs and DH ratchet steps, out of order, a replayed
//! last-resort key exchange refused by each side, each side's bundle and
//! `<pq-auth>` signatures verified by the other's code, and the session
//! records each writes read by the other.
//!
//! The fork's device is an `InMemSignalProtocolStore` with what monocles'
//! `SQLiteAxolotlStore` keeps (identity, registration id = device id, a
//! signed pre-key, one-time pre-keys, an ML-KEM-1024 signed pre-key and
//! one-time KEM pre-keys) and the ML-DSA-87 identity of `pqid`; its bundle
//! is made as monocles' AxolotlService makes it, the KEM binding and the
//! transcript by the fork's own `pq_kem_binding` and `pq_bundle_transcript`.

use std::time::SystemTime;

use futures::executor::block_on;
use libsignal_protocol::{
    CiphertextMessage, DeviceId, GenericSignedPreKey, IdentityKey, IdentityKeyPair, InMemSignalProtocolStore, KexAuthEntry, KeyPair, KyberPreKeyId, KyberPreKeyRecord, KyberPreKeyStore,
    PqIdentityKey, PqIdentityKeyPair, PqSignature, PreKeyBundle, PreKeyRecord, PreKeySignalMessage, PreKeyStore, ProtocolAddress, PublicKey, SessionRecord, SessionStore, SignalMessage, SignedPreKeyRecord,
    SignedPreKeyStore, Timestamp, kem, message_decrypt, message_encrypt, pq_bundle_transcript, pq_bundle_verify, pq_kem_binding, pq_kex_auth_transcript, pq_kex_auth_verify, process_prekey_bundle,
};
use tacky_omemo::Error;
use tacky_omemo::pq::session::{Choice, PqSession};
use tacky_omemo::pq::transcript::{self, HybridSignature, KemPreKey, KexEntry, PqBundle};
use tacky_omemo::store::Store;

const FORK_DEVICE: u32 = 4711;
const OUR_DEVICE: u32 = 31_337;
const FORK_JID: &str = "Monocles@Example.org";
const OUR_JID: &str = "tacky@example.com";
const NOW: u64 = 1_800_000_000;

/// A device of the fork's.
struct Fork {
    store: InMemSignalProtocolStore,
    identity: IdentityKeyPair,
    pq: PqIdentityKeyPair,
    signed: SignedPreKeyRecord,
    prekeys: Vec<PreKeyRecord>,
    kem_signed: KyberPreKeyRecord,
    kem_prekeys: Vec<KyberPreKeyRecord>,
    /// Its address of us.
    peer: ProtocolAddress,
    /// Its own.
    me: ProtocolAddress,
}

fn address(jid: &str, device: u32) -> ProtocolAddress {
    ProtocolAddress::new(jid.to_owned(), DeviceId::try_from(device).unwrap())
}

impl Fork {
    fn new() -> Self {
        let mut rng = rand::rng();
        let identity = IdentityKeyPair::generate(&mut rng);
        let mut store = InMemSignalProtocolStore::new(identity, FORK_DEVICE).unwrap();
        let pair = KeyPair::generate(&mut rng);
        let signature = identity.private_key().calculate_signature(&pair.public_key.serialize(), &mut rng).unwrap();
        let signed = SignedPreKeyRecord::new(7.into(), Timestamp::from_epoch_millis(0), &pair, &signature);
        block_on(store.save_signed_pre_key(7.into(), &signed)).unwrap();
        let prekeys: Vec<PreKeyRecord> = (10..15).map(|id| PreKeyRecord::new(id.into(), &KeyPair::generate(&mut rng))).collect();
        for record in &prekeys {
            block_on(store.save_pre_key(record.id().unwrap(), record)).unwrap();
        }
        let kem_signed = KyberPreKeyRecord::generate(kem::KeyType::MLKEM1024, 100.into(), identity.private_key()).unwrap();
        let kem_prekeys: Vec<KyberPreKeyRecord> = (101..105).map(|id| KyberPreKeyRecord::generate(kem::KeyType::MLKEM1024, id.into(), identity.private_key()).unwrap()).collect();
        for record in std::iter::once(&kem_signed).chain(&kem_prekeys) {
            block_on(store.save_kyber_pre_key(record.id().unwrap(), record)).unwrap();
        }
        Fork { store, identity, pq: PqIdentityKeyPair::generate(&mut rng), signed, prekeys, kem_signed, kem_prekeys, peer: address(OUR_JID, OUR_DEVICE), me: address(FORK_JID, FORK_DEVICE) }
    }

    /// The fork's bundle as our PqBundle, signed as monocles signs it.
    fn bundle(&self) -> PqBundle {
        let mut rng = rand::rng();
        let one_time: Vec<(KyberPreKeyId, Box<[u8]>)> = self.kem_prekeys.iter().map(|record| (record.id().unwrap(), record.public_key().unwrap().serialize())).collect();
        let listed: Vec<(KyberPreKeyId, &[u8])> = one_time.iter().map(|(id, key)| (*id, &key[..])).collect();
        let kem_signed_key = self.kem_signed.public_key().unwrap().serialize();
        let binding = pq_kem_binding(self.kem_signed.id().unwrap(), &kem_signed_key, &listed);
        let signed_public = self.signed.public_key().unwrap();
        let transcript = pq_bundle_transcript(self.identity.identity_key(), &self.pq.public_key(), self.signed.id().unwrap(), &signed_public, &binding);
        let kem = |record: &KyberPreKeyRecord| KemPreKey { id: record.id().unwrap().into(), key: record.public_key().unwrap().serialize().to_vec(), signature: record.signature().unwrap().try_into().unwrap() };
        PqBundle {
            identity: self.identity.public_key().public_key_bytes().try_into().unwrap(),
            signed_prekey: (7, signed_public.public_key_bytes().try_into().unwrap(), self.signed.signature().unwrap().try_into().unwrap()),
            prekeys: self.prekeys.iter().map(|record| (record.id().unwrap().into(), record.public_key().unwrap().public_key_bytes().try_into().unwrap())).collect(),
            kem_signed_prekey: kem(&self.kem_signed),
            kem_prekeys: self.kem_prekeys.iter().map(kem).collect(),
            hybrid: HybridSignature {
                pq_identity: self.pq.public_key().serialize().to_vec(),
                pq_signature: self.pq.sign(&transcript, &mut rng).unwrap().serialize().to_vec(),
                identity_signature: self.identity.private_key().calculate_signature(&transcript, &mut rng).unwrap()[..].try_into().unwrap(),
            },
        }
    }

    /// Start a session from our bundle as monocles does: parse, attach the
    /// hybrid identity with the KEM binding recomputed by the fork, and
    /// `process_prekey_bundle`, which verifies every signature.
    fn initiate(&mut self, ours: &PqBundle, prekey: usize, kem_prekey: Option<usize>) {
        let bundle = to_libsignal(ours, prekey, kem_prekey);
        block_on(process_prekey_bundle(&self.peer, &self.me, &mut self.store.session_store, &mut self.store.identity_store, &bundle, SystemTime::now(), &mut rand::rng())).unwrap();
    }

    fn encrypt(&mut self, plaintext: &[u8]) -> (Vec<u8>, bool) {
        let message = block_on(message_encrypt(plaintext, &self.peer, &self.me, &mut self.store.session_store, &mut self.store.identity_store, SystemTime::now(), &mut rand::rng())).unwrap();
        (message.serialize().to_vec(), matches!(message, CiphertextMessage::PreKeySignalMessage(_)))
    }

    fn decrypt(&mut self, (bytes, prekey): &(Vec<u8>, bool)) -> Result<Vec<u8>, String> {
        let message = if *prekey {
            CiphertextMessage::PreKeySignalMessage(PreKeySignalMessage::try_from(&bytes[..]).map_err(|e| e.to_string())?)
        } else {
            CiphertextMessage::SignalMessage(SignalMessage::try_from(&bytes[..]).map_err(|e| e.to_string())?)
        };
        let store = &mut self.store;
        block_on(message_decrypt(&message, &self.peer, &self.me, &mut store.session_store, &mut store.identity_store, &mut store.pre_key_store, &store.signed_pre_key_store, &mut store.kyber_pre_key_store, &mut rand::rng())).map_err(|e| e.to_string())
    }

    fn record(&self) -> SessionRecord {
        block_on(self.store.session_store.load_session(&self.peer)).unwrap().unwrap()
    }
}

/// Our bundle as the fork's `PreKeyBundle` with the hybrid identity, the
/// pre-keys at the given positions (the KEM signed pre-key without one).
fn to_libsignal(ours: &PqBundle, prekey: usize, kem_prekey: Option<usize>) -> PreKeyBundle {
    let (pk_id, pk) = ours.prekeys[prekey];
    let (spk_id, spk, spk_signature) = ours.signed_prekey;
    let kem = kem_prekey.map_or(&ours.kem_signed_prekey, |index| &ours.kem_prekeys[index]);
    let listed: Vec<(KyberPreKeyId, &[u8])> = ours.kem_prekeys.iter().map(|key| (key.id.into(), key.key.as_slice())).collect();
    let binding = pq_kem_binding(ours.kem_signed_prekey.id.into(), &ours.kem_signed_prekey.key, &listed);
    PreKeyBundle::new(
        0,
        DeviceId::try_from(OUR_DEVICE).unwrap(),
        Some((pk_id.into(), PublicKey::from_djb_public_key_bytes(&pk).unwrap())),
        spk_id.into(),
        PublicKey::from_djb_public_key_bytes(&spk).unwrap(),
        spk_signature.to_vec(),
        kem.id.into(),
        kem::PublicKey::deserialize(&kem.key).unwrap(),
        kem.signature.to_vec(),
        IdentityKey::new(PublicKey::from_djb_public_key_bytes(&ours.identity).unwrap()),
    )
    .unwrap()
    .with_pq_identity(
        PqIdentityKey::deserialize(&ours.hybrid.pq_identity).unwrap(),
        PqSignature::deserialize(&ours.hybrid.pq_signature).unwrap(),
        ours.hybrid.identity_signature.to_vec(),
        binding.to_vec(),
    )
}

/// Our device.
struct Ours {
    store: Store,
    session: Option<PqSession>,
}

impl Ours {
    fn new() -> Self {
        Ours { store: Store::generate().unwrap(), session: None }
    }

    fn encrypt(&mut self, plaintext: &[u8]) -> (Vec<u8>, bool) {
        self.session.as_mut().unwrap().encrypt_key(plaintext, NOW).unwrap()
    }

    fn decrypt(&mut self, (bytes, prekey): &(Vec<u8>, bool)) -> Result<Vec<u8>, Error> {
        match &mut self.session {
            Some(session) => session.decrypt_key(&mut self.store, bytes, *prekey).map(|(unwrapped, _)| unwrapped.key_material.to_vec()),
            None => {
                let (session, unwrapped, _) = PqSession::accept(&mut self.store, bytes)?;
                self.session = Some(session);
                Ok(unwrapped.key_material.to_vec())
            }
        }
    }
}

fn key(n: u32) -> Vec<u8> {
    let mut key = vec![0xa5; 32];
    key[..4].copy_from_slice(&n.to_be_bytes());
    key
}

/// Many messages both ways in runs of 1 to 4 (each change of direction a
/// DH ratchet step, and SPQR's braid fed in both directions), every key
/// arriving intact; then whether SPQR keyed our side's messages.
fn converse(ours: &mut Ours, fork: &mut Fork, rounds: u32) {
    let mut n = 1000;
    for round in 0..rounds {
        for _ in 0..(round % 4 + 1) {
            let message = ours.encrypt(&key(n));
            assert_eq!(fork.decrypt(&message).unwrap(), key(n), "ours to the fork, round {round}");
            n += 1;
        }
        for _ in 0..((round + 2) % 3 + 1) {
            let message = fork.encrypt(&key(n));
            assert_eq!(ours.decrypt(&message).unwrap(), key(n), "the fork's to ours, round {round}");
            n += 1;
        }
    }
    assert!(ours.session.as_ref().unwrap().pq_keyed_messages() > rounds as u64, "SPQR keyed messages: {}", ours.session.as_ref().unwrap().pq_keyed_messages());
}

/// The fork verifies our bundle (process_prekey_bundle checks the EC and
/// KEM signatures and both v4 transcript signatures with its own KEM
/// binding) and starts a session; its key exchange opens here, consuming
/// the one-time EC and KEM pre-keys it named; a long conversation follows,
/// and each side's record reads on the other.
#[test]
fn the_fork_starts_a_session_from_our_bundle() {
    let (mut ours, mut fork) = (Ours::new(), Fork::new());
    let bundle = ours.store.pq_bundle().unwrap();
    let ec = bundle.prekeys[3].0;
    let kem = bundle.kem_prekeys[5].id;
    fork.initiate(&bundle, 3, Some(5));
    let first = fork.encrypt(&key(1));
    assert!(first.1, "a PreKeySignalMessage");
    let message = tacky_omemo::pq::wire::parse_prekey_message(&first.0).unwrap();
    assert_eq!(message.registration_id, FORK_DEVICE, "monocles' registration id is its device id");
    let (session, unwrapped, used) = PqSession::accept(&mut ours.store, &first.0).unwrap();
    assert_eq!(*unwrapped.key_material, key(1));
    assert_eq!((used.prekey, used.kem_prekey), (Some(ec), Some(kem)));
    ours.session = Some(session);
    // The fork repeats its key exchange until it reads an answer.
    let second = fork.encrypt(&key(2));
    assert!(second.1);
    assert_eq!(ours.decrypt(&second).unwrap(), key(2));
    converse(&mut ours, &mut fork, 60);
    // Each side's record, read by the other.
    let theirs = fork.record().serialize().unwrap();
    let read = PqSession::from_record(&theirs).unwrap();
    assert_eq!(read.remote_identity(), &bundle.identity);
    let our_record = ours.session.as_ref().unwrap().record();
    let parsed = SessionRecord::deserialize(&our_record).unwrap();
    assert_eq!(parsed.remote_registration_id().unwrap(), FORK_DEVICE);
    assert_eq!(*parsed.serialize().unwrap(), *our_record, "libsignal writes our record back byte for byte");
}

/// We verify the fork's bundle (its signatures made by the fork's code)
/// and start a session; the fork opens our key exchange and the
/// conversation runs; with the last-resort KEM key too.
#[test]
fn we_start_a_session_from_the_forks_bundle() {
    for last_resort in [false, true] {
        let (mut ours, mut fork) = (Ours::new(), Fork::new());
        let bundle = fork.bundle();
        assert_eq!(bundle.verify(), Ok(true), "the fork's signatures verify here");
        let choice = Choice { prekey: Some(12), kem_prekey: (!last_resort).then_some(103) };
        ours.session = Some(PqSession::initiate(&ours.store, &bundle, choice, OUR_DEVICE, NOW).unwrap());
        let first = ours.encrypt(&key(1));
        assert!(first.1);
        assert_eq!(fork.decrypt(&first).unwrap(), key(1), "last resort {last_resort}");
        assert!(block_on(fork.store.pre_key_store.get_pre_key(12.into())).is_err(), "the fork consumed its EC pre-key");
        let second = ours.encrypt(&key(2));
        assert!(second.1, "repeated until answered");
        assert_eq!(fork.decrypt(&second).unwrap(), key(2));
        converse(&mut ours, &mut fork, 60);
        assert_eq!(fork.record().remote_registration_id().unwrap(), OUR_DEVICE, "our registration id is our device id");
    }
}

/// Out of order both ways: a batch of each side's messages read shuffled,
/// across a ratchet step, and an old chain's message read late.
#[test]
fn out_of_order_delivery_both_ways() {
    let (mut ours, mut fork) = (Ours::new(), Fork::new());
    let bundle = fork.bundle();
    ours.session = Some(PqSession::initiate(&ours.store, &bundle, Choice { prekey: Some(10), kem_prekey: Some(101) }, OUR_DEVICE, NOW).unwrap());
    let early: Vec<_> = (0..6).map(|i| ours.encrypt(&key(i))).collect();
    for i in [3, 0, 5, 1, 4, 2] {
        assert_eq!(fork.decrypt(&early[i]).unwrap(), key(i as u32), "our key exchange {i}");
    }
    converse(&mut ours, &mut fork, 30);
    for round in 0..6 {
        let ours_batch: Vec<_> = (0..7).map(|i| ours.encrypt(&key(100 * round + i))).collect();
        let fork_batch: Vec<_> = (0..7).map(|i| fork.encrypt(&key(100 * round + 50 + i))).collect();
        for i in [6, 2, 0, 5, 1, 3, 4] {
            assert_eq!(fork.decrypt(&ours_batch[i]).unwrap(), key(100 * round + i as u32));
            assert_eq!(ours.decrypt(&fork_batch[i]).unwrap(), key(100 * round + 50 + i as u32));
        }
        assert!(ours.decrypt(&fork_batch[3]).is_err(), "a duplicate");
        assert!(fork.decrypt(&ours_batch[3]).is_err(), "a duplicate there too");
    }
    // A message held back over two direction changes still opens.
    let late = fork.encrypt(&key(9000));
    converse(&mut ours, &mut fork, 2);
    assert_eq!(ours.decrypt(&late).unwrap(), key(9000));
    let late = ours.encrypt(&key(9001));
    converse(&mut ours, &mut fork, 2);
    assert_eq!(fork.decrypt(&late).unwrap(), key(9001));
}

/// §4.5.2 / §6.4: a key exchange against the last-resort KEM key opens
/// once; replayed after the session is gone, each side refuses it.
#[test]
fn a_replayed_last_resort_key_exchange_is_refused_by_both() {
    // Ours to the fork, without a one-time EC pre-key either, so nothing
    // but the tuple tracker stands in the replay's way.
    let (mut ours, mut fork) = (Ours::new(), Fork::new());
    ours.session = Some(PqSession::initiate(&ours.store, &fork.bundle(), Choice { prekey: None, kem_prekey: None }, OUR_DEVICE, NOW).unwrap());
    let first = ours.encrypt(&key(1));
    assert_eq!(fork.decrypt(&first).unwrap(), key(1));
    block_on(fork.store.session_store.store_session(&fork.peer, &SessionRecord::new_fresh())).unwrap();
    let refused = fork.decrypt(&first).unwrap_err();
    assert!(refused.contains("reused base key"), "{refused}");
    // The fork's to ours.
    let (mut ours, mut fork) = (Ours::new(), Fork::new());
    let mut bundle = ours.store.pq_bundle().unwrap();
    // A bundle whose one-time EC pre-keys are spent: libsignal needs one in
    // its PreKeyBundle, so offer one, then drop it from our store.
    fork.initiate(&bundle, 0, None);
    let first = fork.encrypt(&key(1));
    let ec = bundle.prekeys.remove(0).0;
    let (_, unwrapped, used) = PqSession::accept(&mut ours.store, &first.0).unwrap();
    assert_eq!((unwrapped.key_material.to_vec(), used.kem_prekey), (key(1), None));
    assert_eq!(used.prekey, Some(ec));
    assert_eq!(PqSession::accept(&mut ours.store, &first.0).map(|_| ()), Err(Error::Prekey), "its EC pre-key is gone");
    ours.store.hold_spent_prekeys(true);
    let mut held = Ours::new();
    let bundle = held.store.pq_bundle().unwrap();
    held.store.hold_spent_prekeys(true);
    let mut fork = Fork::new();
    fork.initiate(&bundle, 0, None);
    let first = fork.encrypt(&key(1));
    PqSession::accept(&mut held.store, &first.0).unwrap();
    assert_eq!(PqSession::accept(&mut held.store, &first.0).map(|_| ()), Err(Error::State), "the last-resort tuple, the EC pre-key held");
}

/// `<pq-auth>` (§4.9.7) over real key exchanges: the fork's transcript and
/// signatures verify here, ours there, and either refuses the other's
/// signature over another stanza's transcript.
#[test]
fn kex_auth_signatures_verify_both_ways() {
    let (ours, fork) = (Ours::new(), Fork::new());
    let mut alice = Ours { store: ours.store.clone(), session: None };
    alice.session = Some(PqSession::initiate(&alice.store, &fork.bundle(), Choice { prekey: Some(11), kem_prekey: Some(102) }, OUR_DEVICE, NOW).unwrap());
    let ours_kex = alice.encrypt(&key(1)).0;
    let mut fork2 = Fork::new();
    fork2.initiate(&ours.store.pq_bundle().unwrap(), 1, Some(1));
    let fork_kex = fork2.encrypt(&key(1)).0;
    let entries = [
        (FORK_JID, FORK_DEVICE, ours_kex.as_slice()),
        ("Tacky@Example.COM", OUR_DEVICE + 1, fork_kex.as_slice()),
        ("bob@example.net", 9, b"other key exchange".as_slice()),
    ];
    let theirs: Vec<KexAuthEntry> = entries.iter().map(|(jid, rid, message)| KexAuthEntry { recipient_jid: jid, recipient_device_id: *rid, prekey_message: message }).collect();
    let mine: Vec<KexEntry> = entries.iter().map(|(jid, rid, message)| KexEntry { jid, rid: *rid, message }).collect();
    // Ours, verified by the fork.
    let auth = ours.store.kex_auth_sign(OUR_JID, OUR_DEVICE, &mine).unwrap();
    let identity = IdentityKey::new(PublicKey::from_djb_public_key_bytes(&ours.store.identity().public).unwrap());
    assert!(pq_kex_auth_verify("TACKY@example.com", OUR_DEVICE, &identity, &auth.pq_identity, &auth.pq_signature, &auth.identity_signature, &theirs));
    assert!(!pq_kex_auth_verify(OUR_JID, OUR_DEVICE + 1, &identity, &auth.pq_identity, &auth.pq_signature, &auth.identity_signature, &theirs));
    assert!(!pq_kex_auth_verify(OUR_JID, OUR_DEVICE, &identity, &auth.pq_identity, &auth.pq_signature, &auth.identity_signature, &theirs[..2]));
    // The fork's, verified here, the identity read off its key exchange.
    let transcript = pq_kex_auth_transcript(FORK_JID, FORK_DEVICE, fork.identity.identity_key(), &fork.pq.public_key(), &theirs);
    let ours_transcript = transcript::kex_auth_transcript(FORK_JID, FORK_DEVICE, &fork.identity.public_key().public_key_bytes().try_into().unwrap(), &fork.pq.public_key().serialize(), &mine);
    assert_eq!(transcript, ours_transcript, "one transcript, byte for byte");
    let mut rng = rand::rng();
    let signed = HybridSignature {
        pq_identity: fork.pq.public_key().serialize().to_vec(),
        pq_signature: fork.pq.sign(&transcript, &mut rng).unwrap().serialize().to_vec(),
        identity_signature: fork.identity.private_key().calculate_signature(&transcript, &mut rng).unwrap()[..].try_into().unwrap(),
    };
    let fork_identity = PqSession::prekey_message_identity(&fork_kex).unwrap();
    assert_eq!(fork_identity, <[u8; 32]>::try_from(fork2.identity.public_key().public_key_bytes()).unwrap());
    let fork_identity: [u8; 32] = fork.identity.public_key().public_key_bytes().try_into().unwrap();
    assert_eq!(transcript::kex_auth_verify("monocles@example.org", FORK_DEVICE, &fork_identity, &signed, &mine), Ok(true));
    assert_eq!(transcript::kex_auth_verify(FORK_JID, FORK_DEVICE, &fork_identity, &signed, &mine[1..]), Ok(false));
}

/// The bundles: the fork's `pq_bundle_verify` accepts ours and refuses it
/// with any KEM key changed or the classical signature off; ours accepts
/// the fork's and refuses it with a KEM key dropped.
#[test]
fn each_side_verifies_the_others_bundle() {
    let (ours, fork) = (Ours::new(), Fork::new());
    let bundle = ours.store.pq_bundle().unwrap();
    let verify = |bundle: &PqBundle| {
        let listed: Vec<(KyberPreKeyId, &[u8])> = bundle.kem_prekeys.iter().map(|key| (key.id.into(), key.key.as_slice())).collect();
        let binding = pq_kem_binding(bundle.kem_signed_prekey.id.into(), &bundle.kem_signed_prekey.key, &listed);
        pq_bundle_verify(
            &IdentityKey::new(PublicKey::from_djb_public_key_bytes(&bundle.identity).unwrap()),
            &PqIdentityKey::deserialize(&bundle.hybrid.pq_identity).unwrap(),
            &PqSignature::deserialize(&bundle.hybrid.pq_signature).unwrap(),
            &bundle.hybrid.identity_signature,
            bundle.signed_prekey.0.into(),
            &PublicKey::from_djb_public_key_bytes(&bundle.signed_prekey.1).unwrap(),
            &binding,
        )
    };
    assert!(verify(&bundle));
    let mut swapped = bundle.clone();
    swapped.kem_prekeys[0].key = swapped.kem_prekeys[1].key.clone();
    assert!(!verify(&swapped));
    let mut classical = bundle.clone();
    classical.hybrid.identity_signature[0] ^= 1;
    assert!(!verify(&classical));
    // KEM and EC signatures as libsignal checks them.
    let identity = IdentityKey::new(PublicKey::from_djb_public_key_bytes(&bundle.identity).unwrap());
    for kem in std::iter::once(&bundle.kem_signed_prekey).chain(&bundle.kem_prekeys) {
        assert!(identity.public_key().verify_signature(&kem.key, &kem.signature));
    }
    let spk = PublicKey::from_djb_public_key_bytes(&bundle.signed_prekey.1).unwrap();
    assert!(identity.public_key().verify_signature(&spk.serialize(), &bundle.signed_prekey.2));
    let theirs = fork.bundle();
    assert_eq!(theirs.verify(), Ok(true));
    let mut dropped = theirs.clone();
    dropped.kem_prekeys.pop();
    assert_eq!(dropped.verify(), Ok(false));
    // The hybrid fingerprint over the fork's keys, as §4.9.3 defines it.
    let fingerprint = transcript::hybrid_fingerprint(&theirs.identity, &theirs.hybrid.pq_identity);
    assert_eq!(fingerprint.len(), 64);
}
