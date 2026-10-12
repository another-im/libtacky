//! tacky-omemo held against picomemo (tests/picomemo, vendored), an
//! independent OMEMO 0.3 ratchet on an independent curve (HACL*): whatever
//! one side wraps, signs or seals, the other must unwrap, verify or open,
//! byte for byte. picomemo's symmetric driver is supplied here from
//! tacky-crypto, as driver.h asks; its randomness and its skipped-key
//! callbacks are its own defaults (getrandom, and keys skipped on its side
//! are dropped, so messages arrive out of order only where we receive).
#![cfg(feature = "oracle")]

use std::ffi::c_int;
use std::mem::{size_of, zeroed};
use std::slice;

use tacky_crypto::aes::{self, Mode};
use tacky_crypto::hash::{self, Hash};
use tacky_omemo::session::{HEARTBEAT_AFTER, PeerBundle, Session};
use tacky_omemo::store::Store;
use tacky_omemo::{KeyPair, Legacy, payload, wire, xeddsa};

/// omemo.h's structs and functions, as compiled without OMEMO2.
#[allow(dead_code, non_camel_case_types)]
mod c {
    use std::ffi::c_int;

    pub type omemoKey = [u8; 32];
    pub type omemoSerializedKey = [u8; 33];

    #[repr(C)]
    pub struct omemoKeyPair {
        pub prv: omemoKey,
        pub public: omemoKey,
    }

    #[repr(C)]
    pub struct omemoPreKey {
        pub id: u32,
        pub kp: omemoKeyPair,
    }

    #[repr(C)]
    pub struct omemoSignedPreKey {
        pub id: u32,
        pub kp: omemoKeyPair,
        pub sig: [u8; 64],
    }

    #[repr(C)]
    pub struct omemoState {
        pub dhs: omemoKeyPair,
        pub dhr: omemoKey,
        pub rk: omemoKey,
        pub cks: omemoKey,
        pub ckr: omemoKey,
        pub ns: u32,
        pub nr: u32,
        pub pn: u32,
    }

    #[repr(C)]
    pub struct omemoStore {
        pub init: bool,
        pub identity: omemoKeyPair,
        pub cursignedprekey: omemoSignedPreKey,
        pub prevsignedprekey: omemoSignedPreKey,
        pub prekeys: [omemoPreKey; 100],
        pub pkcounter: u32,
    }

    #[repr(C)]
    pub struct omemoSession {
        pub init: c_int,
        pub identity: omemoKey,
        pub remoteidentity: omemoKey,
        pub state: omemoState,
        pub usedek: omemoKey,
        pub usedpk_id: u32,
        pub usedspk_id: u32,
    }

    /// OMEMO_INTERNAL_PREKEYHEADER_MAXSIZE + OMEMO_INTERNAL_ENCRYPTED_MAXSIZE.
    #[repr(C)]
    pub struct omemoKeyMessage {
        pub p: [u8; 87 + 106],
        pub n: usize,
        pub isprekey: bool,
    }

    pub const OMEMO_ECORRUPT: c_int = -3;

    unsafe extern "C" {
        pub static picomemoSizes: [usize; 3];
        pub fn omemoSetupStore(store: *mut omemoStore) -> c_int;
        pub fn omemoInitiateSession(
            session: *mut omemoSession,
            store: *const omemoStore,
            spks: *const [u8; 64],
            spk: *const omemoSerializedKey,
            ik: *const omemoSerializedKey,
            pk: *const omemoSerializedKey,
            spk_id: u32,
            pk_id: u32,
        ) -> c_int;
        pub fn omemoEncryptKey(session: *mut omemoSession, msg: *mut omemoKeyMessage, key: *const u8, keyn: usize) -> c_int;
        pub fn omemoDecryptKey(
            session: *mut omemoSession,
            store: *const omemoStore,
            key: *mut u8,
            keyn: *mut usize,
            isprekey: bool,
            msg: *const u8,
            msgn: usize,
        ) -> c_int;
        pub fn omemoHeartbeat(session: *mut omemoSession, store: *const omemoStore, msg: *mut omemoKeyMessage) -> c_int;
        pub fn omemoEncryptMessage(d: *mut u8, key: *mut [u8; 32], iv: *mut [u8; 12], s: *const u8, n: usize) -> c_int;
        pub fn omemoDecryptMessage(d: *mut u8, key: *const u8, keyn: usize, iv: *const [u8; 12], s: *const u8, n: usize) -> c_int;
        pub fn omemoDriverEdSignMod(sig: *mut [u8; 64], public: *mut omemoKey, prv: *mut omemoKey, msg: *mut u8, msgn: usize);
        pub fn omemoDriverEdVerify(sig: *mut [u8; 64], public: *mut omemoKey, msg: *mut u8, msgn: usize) -> bool;
        pub fn omemoDriverCvPrvToEdPub(public: *mut omemoKey, prv: *mut omemoKey);
        pub fn omemoDriverCvPubToEdPub(ed: *mut omemoKey, cv: *mut omemoKey);
    }
}

// The symmetric half of driver.h. picomemo passes buffers it owns, never
// NULL, so the slices are made without checks; any non-zero return is a
// failure to it, and it passes the code on.

/// `n` bytes at `p`; picomemo may hand a dangling pointer with 0.
unsafe fn bytes<'a>(p: *const u8, n: usize) -> &'a [u8] {
    if n == 0 { &[] } else { unsafe { slice::from_raw_parts(p, n) } }
}

/// `result` copied to `d`, which picomemo sized for it.
unsafe fn put(d: *mut u8, result: &[u8]) {
    unsafe { d.copy_from(result.as_ptr(), result.len()) }
}

/// HMAC-SHA256 under a 32-byte key.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn omemoDriverHmac(k: *const u8, input: *const u8, n: usize, out: *mut u8) -> c_int {
    unsafe { put(out, &hash::hmac(Hash::Sha256, bytes(k, 32), bytes(input, n))) };
    0
}

/// AES-256-CBC over `n` bytes, whole blocks, without padding.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn omemoDriverAesEncrypt(k: *const u8, n: usize, iv: *const [u8; 16], s: *const u8, d: *mut u8) -> c_int {
    unsafe { cbc(aes::encrypt, k, n, iv, s, d) }
}

/// The inverse of [`omemoDriverAesEncrypt`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn omemoDriverAesDecrypt(k: *const u8, n: usize, iv: *const [u8; 16], s: *const u8, d: *mut u8) -> c_int {
    unsafe { cbc(aes::decrypt, k, n, iv, s, d) }
}

type Crypt = fn(Mode, &[u8], &[u8; 16], &[u8]) -> Result<Vec<u8>, tacky_crypto::Error>;

unsafe fn cbc(crypt: Crypt, k: *const u8, n: usize, iv: *const [u8; 16], s: *const u8, d: *mut u8) -> c_int {
    match crypt(Mode::CbcNoPadding, unsafe { bytes(k, 32) }, unsafe { &*iv }, unsafe { bytes(s, n) }) {
        Ok(out) => unsafe { put(d, &out) },
        Err(_) => return -1,
    }
    0
}

/// HKDF-SHA256.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn omemoDriverHkdf(salt: *const u8, saltn: usize, key: *const u8, keyn: usize, info: *const u8, infon: usize, out: *mut u8, outn: usize) -> c_int {
    let out = unsafe { slice::from_raw_parts_mut(out, outn) };
    hash::hkdf_sha256(unsafe { bytes(salt, saltn) }, unsafe { bytes(key, keyn) }, unsafe { bytes(info, infon) }, out).map_or(-1, |()| 0)
}

/// AES-128-GCM, the tag apart.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn omemoDriverGcmEncrypt(d: *mut u8, key: *const u8, n: usize, iv: *const u8, tag: *mut u8, s: *const u8) -> c_int {
    let Ok(sealed) = aes::gcm_seal(unsafe { bytes(key, 16) }, unsafe { bytes(iv, 12) }, &[], unsafe { bytes(s, n) }) else { return -1 };
    unsafe { put(d, &sealed[..n]) };
    unsafe { put(tag, &sealed[n..]) };
    0
}

/// The inverse of [`omemoDriverGcmEncrypt`], the tag `tagn` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn omemoDriverGcmDecrypt(d: *mut u8, key: *const u8, n: usize, iv: *const u8, tag: *const u8, tagn: usize, s: *const u8) -> c_int {
    let sealed = [unsafe { bytes(s, n) }, unsafe { bytes(tag, tagn) }].concat();
    match aes::gcm_open(unsafe { bytes(key, 16) }, unsafe { bytes(iv, 12) }, &[], &sealed) {
        Ok(plain) => unsafe { put(d, &plain) },
        Err(_) => return -1,
    }
    0
}

/// 0 when equal, as memcmp.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn omemoDriverCompare(a: *const u8, b: *const u8, n: usize) -> c_int {
    (!tacky_crypto::ct_eq(unsafe { bytes(a, n) }, unsafe { bytes(b, n) })).into()
}

/// A picomemo device with one session.
struct Pico {
    store: Box<c::omemoStore>,
    session: Box<c::omemoSession>,
}

impl Pico {
    fn new() -> Self {
        // All zero is what omemo.h's structs start as.
        let mut store: Box<c::omemoStore> = Box::new(unsafe { zeroed() });
        assert_eq!(unsafe { c::omemoSetupStore(&mut *store) }, 0);
        Pico { store, session: Box::new(unsafe { zeroed() }) }
    }

    /// The store's bundle as a host reads it, with its first pre-key picked.
    fn bundle(&self) -> PeerBundle {
        let (signed, prekey) = (&self.store.cursignedprekey, &self.store.prekeys[0]);
        PeerBundle {
            identity: self.store.identity.public,
            signed_prekey: (signed.id, signed.kp.public),
            signature: signed.sig,
            prekey: Some((prekey.id, prekey.kp.public)),
        }
    }

    /// Start the session from our device's bundle and its first pre-key.
    fn initiate(&mut self, bundle: &tacky_omemo::store::Bundle) -> c_int {
        let (spk_id, spk, sig) = bundle.signed_prekey;
        let (pk_id, pk) = bundle.prekeys[0];
        let [ik, spk, pk] = [bundle.identity, spk, pk].map(|key| serialized(&key));
        unsafe { c::omemoInitiateSession(&mut *self.session, &*self.store, &sig, &spk, &ik, &pk, spk_id, pk_id) }
    }

    fn encrypt(&mut self, material: &[u8]) -> (Vec<u8>, bool) {
        let mut message: c::omemoKeyMessage = unsafe { zeroed() };
        assert_eq!(unsafe { c::omemoEncryptKey(&mut *self.session, &mut message, material.as_ptr(), material.len()) }, 0);
        (message.p[..message.n].to_vec(), message.isprekey)
    }

    fn decrypt(&mut self, bytes: &[u8], prekey: bool) -> Result<Vec<u8>, c_int> {
        let mut key = [0; 32];
        let mut n = key.len();
        match unsafe { c::omemoDecryptKey(&mut *self.session, &*self.store, key.as_mut_ptr(), &mut n, prekey, bytes.as_ptr(), bytes.len()) } {
            0 => Ok(key[..n].to_vec()),
            error => Err(error),
        }
    }

    /// The heartbeat picomemo makes after 53 messages received, if due.
    fn heartbeat(&mut self) -> Option<Vec<u8>> {
        let mut message: c::omemoKeyMessage = unsafe { zeroed() };
        assert_eq!(unsafe { c::omemoHeartbeat(&mut *self.session, &*self.store, &mut message) }, 0);
        (message.n > 0).then(|| message.p[..message.n].to_vec())
    }
}

/// Our device with one session.
struct Ours {
    store: Store,
    session: Session<Legacy>,
}

impl Ours {
    fn encrypt(&mut self, material: &[u8]) -> (Vec<u8>, bool) {
        self.session.encrypt_key(&self.store, material).unwrap()
    }

    fn decrypt(&mut self, bytes: &[u8], prekey: bool) -> Vec<u8> {
        self.session.decrypt_key(&mut self.store, bytes, prekey).unwrap().key_material.to_vec()
    }
}

fn serialized(key: &[u8; 32]) -> c::omemoSerializedKey {
    wire::encode_key::<Legacy>(key).try_into().unwrap()
}

/// Key material as a real message carries it: a payload's key and tag.
fn material() -> Vec<u8> {
    payload::seal(b"").unwrap().key_material.to_vec()
}

/// We initiate from picomemo's bundle, picomemo accepts, and it answers.
fn we_initiated() -> (Ours, Pico) {
    let mut pico = Pico::new();
    let store = Store::generate().unwrap();
    let session = Session::initiate(&store, &pico.bundle()).unwrap();
    let mut ours = Ours { store, session };
    let first = material();
    let (bytes, prekey) = ours.encrypt(&first);
    assert!(prekey);
    assert_eq!(pico.decrypt(&bytes, true), Ok(first));
    let reply = material();
    let (bytes, prekey) = pico.encrypt(&reply);
    assert!(!prekey);
    assert_eq!(ours.decrypt(&bytes, false), reply);
    (ours, pico)
}

/// `n` messages from picomemo, each unwrapped by us at once.
fn pico_to_ours(pico: &mut Pico, ours: &mut Ours, n: usize) {
    for _ in 0..n {
        let material = material();
        let (bytes, prekey) = pico.encrypt(&material);
        assert!(!prekey);
        assert_eq!(ours.decrypt(&bytes, false), material);
    }
}

/// `n` messages from us, each unwrapped by picomemo at once.
fn ours_to_pico(ours: &mut Ours, pico: &mut Pico, n: usize) {
    for _ in 0..n {
        let material = material();
        let (bytes, prekey) = ours.encrypt(&material);
        assert!(!prekey);
        assert_eq!(pico.decrypt(&bytes, false), Ok(material));
    }
}

#[test]
fn the_mirrored_structs_have_picomemos_sizes() {
    let sizes = [size_of::<c::omemoStore>(), size_of::<c::omemoSession>(), size_of::<c::omemoKeyMessage>()];
    assert_eq!(sizes, unsafe { c::picomemoSizes });
}

#[test]
fn we_initiate_and_picomemo_accepts() {
    let (mut ours, mut pico) = we_initiated();
    for turn in 1..6 {
        ours_to_pico(&mut ours, &mut pico, turn);
        pico_to_ours(&mut pico, &mut ours, turn);
    }
}

#[test]
fn picomemo_initiates_and_we_accept() {
    let mut pico = Pico::new();
    let mut store = Store::generate().unwrap();
    let bundle = store.bundle();
    assert_eq!(pico.initiate(&bundle), 0, "hacl verifies our signed pre-key's signature");

    let first = material();
    let (bytes, prekey) = pico.encrypt(&first);
    assert!(prekey);
    let (session, unwrapped) = Session::<Legacy>::accept(&mut store, &bytes).unwrap();
    assert_eq!((unwrapped.key_material.to_vec(), unwrapped.used_prekey), (first, Some(bundle.prekeys[0].0)));
    let mut ours = Ours { store, session };

    let reply = material();
    let (bytes, prekey) = ours.encrypt(&reply);
    assert!(!prekey);
    assert_eq!(pico.decrypt(&bytes, false), Ok(reply));
    for turn in 1..6 {
        pico_to_ours(&mut pico, &mut ours, turn);
        ours_to_pico(&mut ours, &mut pico, turn);
    }
}

#[test]
fn picomemo_refuses_a_bundle_whose_signature_we_did_not_make() {
    let mut pico = Pico::new();
    let mut bundle = Store::generate().unwrap().bundle();
    bundle.signed_prekey.2[0] ^= 1;
    assert_eq!(pico.initiate(&bundle), c::OMEMO_ECORRUPT);
}

/// picomemo's CalculateCurveSignature and VerifySignature for OMEMO 0.3,
/// over hacl's Ed25519 with libsignal's sign bit in the signature's top bit.
fn hacl_sign(secret: &[u8; 32], message: &[u8], random: &[u8; 64]) -> [u8; 64] {
    // picomemo's secrets are stored clamped; ours are clamped at use.
    let mut prv = *secret;
    prv[0] &= 0xf8;
    prv[31] = prv[31] & 0x7f | 0x40;
    let mut ed = [0; 32];
    let mut buffer = [message, random].concat();
    let mut signature = [0; 64];
    unsafe {
        c::omemoDriverCvPrvToEdPub(&mut ed, &mut prv);
        let sign = ed[31] & 0x80;
        c::omemoDriverEdSignMod(&mut signature, &mut ed, &mut prv, buffer.as_mut_ptr(), message.len());
        signature[63] = signature[63] & 0x7f | sign;
    }
    signature
}

fn hacl_verify(public: &[u8; 32], message: &[u8], signature: &[u8; 64]) -> bool {
    let (mut cv, mut ed, mut signature, mut message) = (*public, [0; 32], *signature, message.to_vec());
    unsafe { c::omemoDriverCvPubToEdPub(&mut ed, &mut cv) };
    ed[31] = ed[31] & 0x7f | signature[63] & 0x80;
    signature[63] &= 0x7f;
    unsafe { c::omemoDriverEdVerify(&mut signature, &mut ed, message.as_mut_ptr(), message.len()) }
}

/// Over a signed pre-key as the protocol signs it, with the same random
/// bytes the two signers make the same signature; keys of either sign bit
/// are all but certain among sixteen.
#[test]
fn xeddsa_agrees_with_hacl_byte_for_byte() {
    for _ in 0..16 {
        let identity = KeyPair::generate().unwrap();
        let message = wire::encode_key::<Legacy>(&KeyPair::generate().unwrap().public);
        let mut random = [0; 64];
        tacky_crypto::random::fill(&mut random).unwrap();

        let ours = xeddsa::sign(&identity.secret, &message, &random);
        let theirs = hacl_sign(&identity.secret, &message, &random);
        assert_eq!(ours, theirs);
        assert!(hacl_verify(&identity.public, &message, &ours));
        assert_eq!(xeddsa::verify(&identity.public, &message, &theirs), Ok(()));

        let mut forged = ours;
        forged[63] ^= 0x80;
        assert!(!hacl_verify(&identity.public, &message, &forged));
    }
}

#[test]
fn payloads_open_on_the_other_side() {
    let text = b"Wohltemperiertes Klavier, BWV 846";
    let (mut ciphertext, mut key, mut iv) = (vec![0; text.len()], [0; 32], [0; 12]);
    assert_eq!(unsafe { c::omemoEncryptMessage(ciphertext.as_mut_ptr(), &mut key, &mut iv, text.as_ptr(), text.len()) }, 0);
    assert_eq!(payload::open(&key, &iv, &ciphertext).unwrap().as_slice(), text);

    let sealed = payload::seal(text).unwrap();
    let mut plain = vec![0; text.len()];
    let open = |material: &[u8; 32], plain: &mut [u8]| unsafe {
        c::omemoDecryptMessage(plain.as_mut_ptr(), material.as_ptr(), 32, &sealed.iv, sealed.ciphertext.as_ptr(), sealed.ciphertext.len())
    };
    assert_eq!(open(&sealed.key_material, &mut plain), 0);
    assert_eq!(plain, text);
    let mut forged = sealed.key_material;
    forged[31] ^= 1;
    assert_ne!(open(&forged, &mut plain), 0);
}

#[test]
fn we_take_picomemos_messages_out_of_order_and_past_a_gap() {
    let (mut ours, mut pico) = we_initiated();
    let sent: Vec<_> = (0..4).map(|_| material()).map(|material| (pico.encrypt(&material).0, material)).collect();
    // Message 1 never arrives.
    for i in [3, 0, 2] {
        assert_eq!(ours.decrypt(&sent[i].0, false), sent[i].1);
    }

    // One more in picomemo's chain, held back while the ratchet turns.
    let (late, _) = pico.encrypt(b"late");
    ours_to_pico(&mut ours, &mut pico, 1);
    let (new, _) = pico.encrypt(b"new chain");
    assert_eq!(ours.decrypt(&new, false), b"new chain");
    assert_eq!(ours.decrypt(&late, false), b"late");
    pico_to_ours(&mut pico, &mut ours, 2);
}

/// picomemo's heartbeat is 32 zero bytes, not empty material: what tells
/// a heartbeat is the missing payload, which is the host's to see. Ours
/// is empty, and picomemo takes that.
#[test]
fn heartbeats_go_both_ways() {
    let (mut ours, mut pico) = we_initiated();
    ours_to_pico(&mut ours, &mut pico, HEARTBEAT_AFTER as usize - 1);
    assert_eq!(pico.heartbeat(), None);
    ours_to_pico(&mut ours, &mut pico, 1);
    let heartbeat = pico.heartbeat().expect("due after 53");
    assert_eq!(ours.decrypt(&heartbeat, false), [0; 32]);

    pico_to_ours(&mut pico, &mut ours, HEARTBEAT_AFTER as usize);
    assert!(ours.session.wants_heartbeat());
    let (bytes, prekey) = ours.encrypt(&[]);
    assert!(!prekey && !ours.session.wants_heartbeat());
    assert_eq!(pico.decrypt(&bytes, false), Ok(vec![]));
}

#[test]
fn a_restored_session_keeps_talking_to_picomemo() {
    let mut pico = Pico::new();
    let store = Store::generate().unwrap();
    let session = Session::initiate(&store, &pico.bundle()).unwrap();
    let mut ours = Ours { store, session };
    let restore = |ours: &mut Ours| ours.session = Session::from_bytes(&ours.session.to_bytes()).unwrap();

    // Still pending: the restored session repeats the key exchange.
    let (first, _) = ours.encrypt(b"first");
    restore(&mut ours);
    let (second, prekey) = ours.encrypt(b"second");
    assert!(prekey);
    assert_eq!(pico.decrypt(&first, true), Ok(b"first".to_vec()));
    assert_eq!(pico.decrypt(&second, true), Ok(b"second".to_vec()));

    // And with a skipped key of ours kept across the restore.
    let (late, _) = pico.encrypt(b"late");
    pico_to_ours(&mut pico, &mut ours, 1);
    restore(&mut ours);
    assert_eq!(ours.decrypt(&late, false), b"late");
    ours_to_pico(&mut ours, &mut pico, 2);
    restore(&mut ours);
    pico_to_ours(&mut pico, &mut ours, 2);
}

/// picomemo starts over (a fresh omemoInitiateSession against our bundle)
/// while we hold a session with it: we take the restart, both sides talk on
/// the new session, and both of its key exchanges replayed are refused.
#[test]
fn picomemo_restarting_against_our_session_is_accepted() {
    let mut pico = Pico::new();
    let mut store = Store::generate().unwrap();
    assert_eq!(pico.initiate(&store.bundle()), 0);
    let (first, _) = pico.encrypt(b"first");
    let (session, _) = Session::<Legacy>::accept(&mut store, &first).unwrap();
    let mut ours = Ours { store, session };
    ours_to_pico(&mut ours, &mut pico, 2);
    pico_to_ours(&mut pico, &mut ours, 2);

    pico.session = Box::new(unsafe { zeroed() });
    let bundle = ours.store.bundle();
    assert_eq!(pico.initiate(&bundle), 0);
    let (restart, prekey) = pico.encrypt(b"from the top");
    assert!(prekey);
    let unwrapped = ours.session.decrypt_key(&mut ours.store, &restart, true).unwrap();
    assert_eq!((unwrapped.key_material.to_vec(), unwrapped.used_prekey), (b"from the top".to_vec(), Some(bundle.prekeys[0].0)));
    ours_to_pico(&mut ours, &mut pico, 3);
    pico_to_ours(&mut pico, &mut ours, 3);

    let (session, store) = (ours.session.to_bytes(), ours.store.clone());
    for replayed in [&first, &restart] {
        assert_eq!(ours.session.decrypt_key(&mut ours.store, replayed, true).unwrap_err(), tacky_omemo::Error::State);
        assert_eq!((ours.session.to_bytes(), &ours.store), (session.clone(), &store));
    }
    pico_to_ours(&mut pico, &mut ours, 1);
}

/// Both sides initiate at once. picomemo refuses a key exchange while its
/// own is unanswered (OMEMO_ESTATE) and keeps its session; we restart from
/// picomemo's and keep ours as the previous state, so the two converge on
/// picomemo's session.
#[test]
fn both_initiating_at_once_with_picomemo_converges_on_its_session() {
    let mut pico = Pico::new();
    let store = Store::generate().unwrap();
    assert_eq!(pico.initiate(&store.bundle()), 0);
    let session = Session::initiate(&store, &pico.bundle()).unwrap();
    let mut ours = Ours { store, session };
    let (from_us, _) = ours.encrypt(b"hello from us");
    let (from_pico, _) = pico.encrypt(b"hello from picomemo");
    assert_eq!(ours.decrypt(&from_pico, true), b"hello from picomemo");
    assert!(pico.decrypt(&from_us, true).is_err(), "picomemo keeps its own exchange");
    // picomemo repeats its key exchange until we answer; then plain both ways.
    let (repeat, prekey) = pico.encrypt(b"again");
    assert!(prekey);
    assert_eq!(ours.decrypt(&repeat, true), b"again");
    ours_to_pico(&mut ours, &mut pico, 1);
    for turn in 1..4 {
        pico_to_ours(&mut pico, &mut ours, turn);
        ours_to_pico(&mut ours, &mut pico, turn);
    }
}

/// A key exchange without a one-time pre-key is ours alone: picomemo needs
/// one (its Bob looks the pre-key up and fails without), so that path is
/// held against libsignal's vector instead (session.rs's
/// x3dh_and_first_chain_match_libsignal_without_a_prekey).
#[test]
fn picomemo_refuses_a_key_exchange_without_a_prekey() {
    let mut pico = Pico::new();
    let store = Store::generate().unwrap();
    let bundle = PeerBundle { prekey: None, ..pico.bundle() };
    let mut session = Session::<Legacy>::initiate(&store, &bundle).unwrap();
    let (bytes, prekey) = session.encrypt_key(&store, b"no pre-key").unwrap();
    assert!(prekey);
    assert!(pico.decrypt(&bytes, true).is_err(), "picomemo's parser requires the pre-key id");
}

/// The same held against picomemo built as OMEMO 2 (tests/picomemo/omemo2.c:
/// omemo.c under `OMEMO2`, its names prefixed `omemo2`), sharing this
/// binary's driver and hacl: our [`tacky_omemo::V2`] profile, the identity's
/// Ed25519 form and signatures, and the OMEMO 2 payload. picomemo's OMEMO 2
/// identity is an Ed25519 key made from a seed, so its sign bit is either;
/// ours is the X25519 identity's Ed25519 form with the bit clear.
mod v2 {
    use std::ffi::c_int;
    use std::mem::{size_of, zeroed};

    use tacky_omemo::session::{HEARTBEAT_AFTER, PeerBundle, Session};
    use tacky_omemo::store::{Bundle, Store};
    use tacky_omemo::{Error, KeyPair, Legacy, Profile, V2, payload, xeddsa};

    use super::c::{omemoKey, omemoPreKey, omemoSession, omemoSignedPreKey, omemoState};

    /// omemo.h's structs that differ under OMEMO2: the store (same
    /// layout, mirrored for the names) and the key message, whose buffer is
    /// OMEMO_INTERNAL_PREKEYHEADER_MAXSIZE + OMEMO_INTERNAL_ENCRYPTED_MAXSIZE
    /// of that build.
    #[allow(dead_code, non_camel_case_types)]
    mod c2 {
        use std::ffi::c_int;

        use super::{omemoKey, omemoPreKey, omemoSession, omemoSignedPreKey};

        #[repr(C)]
        pub struct omemoKeyPair {
            pub prv: omemoKey,
            pub public: omemoKey,
        }

        #[repr(C)]
        pub struct omemoStore {
            pub init: bool,
            pub identity: omemoKeyPair,
            pub cursignedprekey: omemoSignedPreKey,
            pub prevsignedprekey: omemoSignedPreKey,
            pub prekeys: [omemoPreKey; 100],
            pub pkcounter: u32,
        }

        #[repr(C)]
        pub struct omemoKeyMessage {
            pub p: [u8; 83 + 132],
            pub n: usize,
            pub isprekey: bool,
        }

        unsafe extern "C" {
            pub static picomemo2Sizes: [usize; 3];
            pub fn omemo2SetupStore(store: *mut omemoStore) -> c_int;
            pub fn omemo2InitiateSession(
                session: *mut omemoSession,
                store: *const omemoStore,
                spks: *const [u8; 64],
                spk: *const omemoKey,
                ik: *const omemoKey,
                pk: *const omemoKey,
                spk_id: u32,
                pk_id: u32,
            ) -> c_int;
            pub fn omemo2EncryptKey(session: *mut omemoSession, msg: *mut omemoKeyMessage, key: *const u8, keyn: usize) -> c_int;
            pub fn omemo2DecryptKey(
                session: *mut omemoSession,
                store: *const omemoStore,
                key: *mut u8,
                keyn: *mut usize,
                isprekey: bool,
                msg: *const u8,
                msgn: usize,
            ) -> c_int;
            pub fn omemo2Heartbeat(session: *mut omemoSession, store: *const omemoStore, msg: *mut omemoKeyMessage) -> c_int;
            pub fn omemo2EncryptMessage(d: *mut u8, key: *mut [u8; 48], s: *mut u8, n: usize) -> c_int;
            pub fn omemo2DecryptMessage(d: *mut u8, outn: *mut usize, key: *const u8, keyn: usize, s: *const u8, n: usize) -> c_int;
            pub fn omemoDriverEdSignMod(sig: *mut [u8; 64], public: *mut omemoKey, prv: *mut omemoKey, msg: *mut u8, msgn: usize);
            pub fn omemoDriverEdVerify(sig: *mut [u8; 64], public: *mut omemoKey, msg: *mut u8, msgn: usize) -> bool;
            pub fn omemoDriverCvPrvToEdPub(public: *mut omemoKey, prv: *mut omemoKey);
            pub fn omemoDriverEdPubToCvPub(cv: *mut omemoKey, ed: *mut omemoKey);
        }
    }

    const OMEMO_ECORRUPT: c_int = -3;

    /// A picomemo OMEMO 2 device with one session.
    ///
    /// picomemo's MAC takes the sender's identity key first in OMEMO 2 as
    /// in OMEMO 0.3, where XEP-0384 (AD = IK_A ‖ IK_B), python-twomemo and
    /// libomemo-c take the initiator's whichever way a message goes, and so
    /// do we. That is its one difference from them here, and the tests
    /// bridge it: `encrypt` and `decrypt` hand picomemo its session's two
    /// identity keys swapped where the two orders differ (the responder
    /// sending, the initiator receiving), the store's key with them where
    /// picomemo checks the session is the store's. `encrypt_as_built`
    /// shows the difference unbridged.
    struct Pico {
        store: Box<c2::omemoStore>,
        session: Box<omemoSession>,
        /// Whether picomemo's session is one it initiated.
        initiator: bool,
    }

    impl Pico {
        fn new() -> Self {
            let mut store: Box<c2::omemoStore> = Box::new(unsafe { zeroed() });
            assert_eq!(unsafe { c2::omemo2SetupStore(&mut *store) }, 0);
            Pico { store, session: Box::new(unsafe { zeroed() }), initiator: false }
        }

        /// The session's two identity keys swapped, and the store's
        /// identity with them when `store` (so picomemo's check that the
        /// session is the store's still holds), around `call`.
        fn swapped<T>(&mut self, store: bool, call: impl FnOnce(&mut Self) -> T) -> T {
            let swap = |pico: &mut Self| {
                let session = &mut *pico.session;
                std::mem::swap(&mut session.identity, &mut session.remoteidentity);
                if store {
                    pico.store.identity.public = pico.session.identity;
                }
            };
            let own = self.store.identity.public;
            swap(self);
            let result = call(self);
            swap(self);
            self.store.identity.public = own;
            result
        }

        /// Its bundle as a host reads it, with its pre-key `index` picked.
        fn bundle(&self, index: usize) -> PeerBundle {
            let (signed, prekey) = (&self.store.cursignedprekey, &self.store.prekeys[index]);
            PeerBundle {
                identity: self.store.identity.public,
                signed_prekey: (signed.id, signed.kp.public),
                signature: signed.sig,
                prekey: Some((prekey.id, prekey.kp.public)),
            }
        }

        /// Start the session from our OMEMO 2 bundle and its pre-key `index`.
        fn initiate(&mut self, bundle: &Bundle, index: usize) -> c_int {
            let (spk_id, spk, sig) = bundle.signed_prekey;
            let (pk_id, pk) = bundle.prekeys[index];
            self.initiator = true;
            unsafe { c2::omemo2InitiateSession(&mut *self.session, &*self.store, &sig, &spk, &bundle.identity, &pk, spk_id, pk_id) }
        }

        /// picomemo's own wrap, its MAC over the sender's key first.
        fn encrypt_as_built(&mut self, material: &[u8]) -> (Vec<u8>, bool) {
            let mut message: c2::omemoKeyMessage = unsafe { zeroed() };
            assert_eq!(unsafe { c2::omemo2EncryptKey(&mut *self.session, &mut message, material.as_ptr(), material.len()) }, 0);
            (message.p[..message.n].to_vec(), message.isprekey)
        }

        /// A wrap with the MAC over the initiator's key first.
        fn encrypt(&mut self, material: &[u8]) -> (Vec<u8>, bool) {
            if self.initiator { self.encrypt_as_built(material) } else { self.swapped(false, |pico| pico.encrypt_as_built(material)) }
        }

        fn decrypt_as_built(&mut self, bytes: &[u8], prekey: bool) -> Result<Vec<u8>, c_int> {
            let mut key = [0; 48];
            let mut n = key.len();
            match unsafe { c2::omemo2DecryptKey(&mut *self.session, &*self.store, key.as_mut_ptr(), &mut n, prekey, bytes.as_ptr(), bytes.len()) } {
                0 => Ok(key[..n].to_vec()),
                error => Err(error),
            }
        }

        /// An unwrap checking the MAC over the initiator's key first. A key
        /// exchange makes picomemo the responder (or is refused while its
        /// own is unanswered, before any MAC).
        fn decrypt(&mut self, bytes: &[u8], prekey: bool) -> Result<Vec<u8>, c_int> {
            if prekey {
                let result = self.decrypt_as_built(bytes, true);
                if result.is_ok() {
                    self.initiator = false;
                }
                return result;
            }
            if self.initiator { self.swapped(true, |pico| pico.decrypt_as_built(bytes, false)) } else { self.decrypt_as_built(bytes, false) }
        }

        fn heartbeat(&mut self) -> Option<Vec<u8>> {
            let call = |pico: &mut Self| {
                let mut message: c2::omemoKeyMessage = unsafe { zeroed() };
                assert_eq!(unsafe { c2::omemo2Heartbeat(&mut *pico.session, &*pico.store, &mut message) }, 0);
                (message.n > 0).then(|| message.p[..message.n].to_vec())
            };
            if self.initiator { call(self) } else { self.swapped(false, call) }
        }
    }

    /// Our device with one OMEMO 2 session.
    struct Ours {
        store: Store,
        session: Session<V2>,
    }

    impl Ours {
        fn encrypt(&mut self, material: &[u8]) -> (Vec<u8>, bool) {
            self.session.encrypt_key(&self.store, material).unwrap()
        }

        fn decrypt(&mut self, bytes: &[u8], prekey: bool) -> Vec<u8> {
            self.session.decrypt_key(&mut self.store, bytes, prekey).unwrap().key_material.to_vec()
        }
    }

    /// Key material as an OMEMO 2 message carries it: 48 bytes.
    fn material() -> Vec<u8> {
        payload::seal_v2(b"").unwrap().key_material.to_vec()
    }

    fn we_initiated() -> (Ours, Pico) {
        let mut pico = Pico::new();
        let store = Store::generate().unwrap();
        let session = Session::<V2>::initiate(&store, &pico.bundle(0)).unwrap();
        let mut ours = Ours { store, session };
        let first = material();
        let (bytes, prekey) = ours.encrypt(&first);
        assert!(prekey);
        assert_eq!(pico.decrypt(&bytes, true), Ok(first));
        let reply = material();
        let (bytes, prekey) = pico.encrypt(&reply);
        assert!(!prekey);
        assert_eq!(ours.decrypt(&bytes, false), reply);
        (ours, pico)
    }

    fn pico_to_ours(pico: &mut Pico, ours: &mut Ours, n: usize) {
        for _ in 0..n {
            let material = material();
            let (bytes, prekey) = pico.encrypt(&material);
            assert!(!prekey);
            assert_eq!(ours.decrypt(&bytes, false), material);
        }
    }

    fn ours_to_pico(ours: &mut Ours, pico: &mut Pico, n: usize) {
        for _ in 0..n {
            let material = material();
            let (bytes, prekey) = ours.encrypt(&material);
            assert!(!prekey);
            assert_eq!(pico.decrypt(&bytes, false), Ok(material));
        }
    }

    #[test]
    fn the_mirrored_omemo2_structs_have_picomemos_sizes() {
        let sizes = [size_of::<c2::omemoStore>(), size_of::<omemoSession>(), size_of::<c2::omemoKeyMessage>()];
        assert_eq!(sizes, unsafe { c2::picomemo2Sizes });
        // The state is laid out as in the OMEMO 0.3 build.
        assert_eq!(size_of::<omemoState>(), 6 * 32 + 12);
    }

    /// picomemo's OMEMO 2 build as it is: its MAC takes the sender's key
    /// first, so the messages of whichever side did not initiate fail the
    /// other's check, both ways; bridged, they open.
    #[test]
    fn picomemo2_as_built_binds_the_sender_first_where_xep_0384_binds_the_initiator() {
        let (mut ours, mut pico) = we_initiated();
        let (bytes, _) = pico.encrypt_as_built(b"sender first");
        assert_eq!(ours.session.decrypt_key(&mut ours.store, &bytes, false).unwrap_err(), Error::Crypto);
        let (bytes, _) = pico.encrypt(b"initiator first");
        assert_eq!(ours.decrypt(&bytes, false), b"initiator first");

        let mut pico = Pico::new();
        let mut store = Store::generate().unwrap();
        assert_eq!(pico.initiate(&store.bundle_for::<V2>(), 0), 0);
        let (first, _) = pico.encrypt(b"first");
        let (mut session, _) = Session::<V2>::accept(&mut store, &first).unwrap();
        let (reply, _) = session.encrypt_key(&store, b"reply").unwrap();
        let backup = (*pico.session).state.rk;
        assert_eq!(pico.decrypt_as_built(&reply, false), Err(OMEMO_ECORRUPT));
        assert_eq!((*pico.session).state.rk, backup, "refused, picomemo kept its state");
        assert_eq!(pico.decrypt(&reply, false), Ok(b"reply".to_vec()));
    }

    #[test]
    fn we_initiate_and_picomemo2_accepts() {
        let (mut ours, mut pico) = we_initiated();
        assert_eq!(ours.session.remote_identity(), &pico.store.identity.public, "its Ed25519 key, as published");
        for turn in 1..6 {
            ours_to_pico(&mut ours, &mut pico, turn);
            pico_to_ours(&mut pico, &mut ours, turn);
        }
    }

    #[test]
    fn picomemo2_initiates_and_we_accept() {
        let mut pico = Pico::new();
        let mut store = Store::generate().unwrap();
        let bundle = store.bundle_for::<V2>();
        assert_eq!(pico.initiate(&bundle, 0), 0, "hacl's Ed25519 verifies our OMEMO 2 signature");
        let first = material();
        let (bytes, prekey) = pico.encrypt(&first);
        assert!(prekey);
        assert_eq!(tacky_omemo::wire::parse_prekey_message::<V2>(&bytes).unwrap().identity, pico.store.identity.public);
        let (session, unwrapped) = Session::<V2>::accept(&mut store, &bytes).unwrap();
        assert_eq!((unwrapped.key_material.to_vec(), unwrapped.used_prekey), (first, Some(bundle.prekeys[0].0)));
        assert_eq!(session.remote_identity(), &pico.store.identity.public);
        let mut ours = Ours { store, session };
        let reply = material();
        let (bytes, prekey) = ours.encrypt(&reply);
        assert!(!prekey);
        assert_eq!(pico.decrypt(&bytes, false), Ok(reply));
        for turn in 1..6 {
            pico_to_ours(&mut pico, &mut ours, turn);
            ours_to_pico(&mut ours, &mut pico, turn);
        }
    }

    /// Every sign bit of picomemo's identity, and of ours, among several
    /// pairs: the conversions on either side hold for both.
    #[test]
    fn sessions_hold_for_identities_of_either_sign_bit() {
        let mut seen = [false; 2];
        for _ in 0..24 {
            let (mut ours, mut pico) = we_initiated();
            seen[usize::from(pico.store.identity.public[31] >> 7)] = true;
            ours_to_pico(&mut ours, &mut pico, 1);
            assert_eq!(V2::identity_key(ours.store.identity())[31] & 0x80, 0, "ours always clear");
        }
        assert_eq!(seen, [true; 2], "24 seeds see both signs but about once in 8 million");
    }

    #[test]
    fn picomemo2_refuses_signatures_we_did_not_make_for_omemo2() {
        let mut pico = Pico::new();
        let store = Store::generate().unwrap();
        let mut bundle = store.bundle_for::<V2>();
        bundle.signed_prekey.2[0] ^= 1;
        assert_eq!(pico.initiate(&bundle, 0), OMEMO_ECORRUPT);
        // OMEMO 0.3's signature (over 0x05 ‖ key) is not OMEMO 2's.
        let mut bundle = store.bundle_for::<V2>();
        bundle.signed_prekey.2 = store.bundle().signed_prekey.2;
        assert_eq!(pico.initiate(&bundle, 0), OMEMO_ECORRUPT);
        // Nor is the identity's X25519 form its <ik>.
        let mut bundle = store.bundle_for::<V2>();
        bundle.identity = store.identity().public;
        assert_ne!(pico.initiate(&bundle, 0), 0);
    }

    #[test]
    fn we_refuse_a_picomemo2_bundle_with_a_bad_signature() {
        let pico = Pico::new();
        let store = Store::generate().unwrap();
        let mut bundle = pico.bundle(0);
        bundle.signature[5] ^= 1;
        assert_eq!(Session::<V2>::initiate(&store, &bundle).unwrap_err(), Error::Crypto);
        assert!(Session::<Legacy>::initiate(&store, &pico.bundle(0)).is_err(), "nor is it read as OMEMO 0.3's");
    }

    /// With the same random bytes, our OMEMO 2 signature is hacl's
    /// `EdSignMod` over the same scalar and Ed25519 key byte for byte, and
    /// each verifier takes the other's; our Ed25519 form of the identity is
    /// hacl's point of the secret with the sign bit cleared, and maps back
    /// to the X25519 key.
    #[test]
    fn ed25519_signatures_and_identity_agree_with_hacl() {
        let mut seen = [false; 2];
        for _ in 0..32 {
            let identity = KeyPair::generate().unwrap();
            let message = KeyPair::generate().unwrap().public;
            let mut random = [0; 64];
            tacky_crypto::random::fill(&mut random).unwrap();

            let mut prv = identity.secret;
            prv[0] &= 0xf8;
            prv[31] = prv[31] & 0x7f | 0x40;
            let mut point = [0; 32];
            unsafe { c2::omemoDriverCvPrvToEdPub(&mut point, &mut prv) };
            seen[usize::from(point[31] >> 7)] = true;
            let ed = V2::identity_key(&identity);
            assert_eq!(ed, { let mut p = point; p[31] &= 0x7f; p });
            let mut cv = [0; 32];
            unsafe { c2::omemoDriverEdPubToCvPub(&mut cv, &mut ed.clone()) };
            assert_eq!(cv, identity.public);
            assert_eq!(xeddsa::montgomery_to_ed25519(&identity.public), Ok(ed));
            assert_eq!(xeddsa::ed25519_to_montgomery(&ed), Ok(identity.public));

            // hacl signs with the scalar a whose point is `ed`: k, or -k
            // when k's point had its sign bit set.
            let scalar = {
                use curve25519_dalek::scalar::Scalar;
                let k = Scalar::from_bytes_mod_order(prv);
                if point[31] & 0x80 != 0 { -k } else { k }
            };
            let mut a = scalar.to_bytes();
            let mut theirs = [0; 64];
            let mut buffer = [&message[..], &random[..]].concat();
            unsafe { c2::omemoDriverEdSignMod(&mut theirs, &mut ed.clone(), &mut a, buffer.as_mut_ptr(), 32) };
            let ours = xeddsa::sign_ed25519(&identity.secret, &message, &random);
            assert_eq!(ours, theirs);
            assert!(unsafe { c2::omemoDriverEdVerify(&mut ours.clone(), &mut ed.clone(), message.to_vec().as_mut_ptr(), 32) });
            assert_eq!(xeddsa::verify_ed25519(&ed, &message, &theirs), Ok(()));
            let mut forged = ours;
            forged[10] ^= 1;
            assert!(!unsafe { c2::omemoDriverEdVerify(&mut forged, &mut ed.clone(), message.to_vec().as_mut_ptr(), 32) });
        }
        assert_eq!(seen, [true; 2]);
    }

    /// picomemo's own signed pre-key signatures, by a seed-made identity,
    /// verify under its published key.
    #[test]
    fn picomemo2_signatures_verify_here() {
        for _ in 0..8 {
            let pico = Pico::new();
            let signed = &pico.store.cursignedprekey;
            assert_eq!(xeddsa::verify_ed25519(&pico.store.identity.public, &signed.kp.public, &signed.sig), Ok(()));
            assert_eq!(V2::verify(&pico.store.identity.public, &signed.kp.public, &signed.sig), Ok(()));
        }
    }

    #[test]
    fn omemo2_payloads_open_on_the_other_side() {
        for text in [&b""[..], b"x", b"sixteen bytes!!!", b"<envelope xmlns='urn:xmpp:sce:1'><content><body xmlns='jabber:client'>Kunst der Fuge</body></content></envelope>"] {
            // picomemo's: the buffer holds the padding after the text.
            let pad = 16 - text.len() % 16;
            let mut source = [text, &vec![0; pad][..]].concat();
            let mut ciphertext = vec![0; source.len()];
            let mut key = [0; 48];
            assert_eq!(unsafe { c2::omemo2EncryptMessage(ciphertext.as_mut_ptr(), &mut key, source.as_mut_ptr(), text.len()) }, 0);
            assert_eq!(payload::open_v2(&key, &ciphertext).unwrap().as_slice(), text);

            let sealed = payload::seal_v2(text).unwrap();
            assert_eq!(sealed.ciphertext.len(), text.len() + pad);
            let open = |material: &[u8; 48]| {
                let mut plain = vec![0; sealed.ciphertext.len()];
                let mut n = 0;
                let rc = unsafe { c2::omemo2DecryptMessage(plain.as_mut_ptr(), &mut n, material.as_ptr(), 48, sealed.ciphertext.as_ptr(), sealed.ciphertext.len()) };
                (rc, plain[..n.min(plain.len())].to_vec())
            };
            assert_eq!(open(&sealed.key_material), (0, text.to_vec()));
            let mut forged = sealed.key_material;
            forged[47] ^= 1;
            assert_ne!(open(&forged).0, 0);
        }
    }

    #[test]
    fn we_take_picomemo2s_messages_out_of_order_and_past_a_gap() {
        let (mut ours, mut pico) = we_initiated();
        let sent: Vec<_> = (0..4).map(|_| material()).map(|material| (pico.encrypt(&material).0, material)).collect();
        for i in [3, 0, 2] {
            assert_eq!(ours.decrypt(&sent[i].0, false), sent[i].1);
        }
        let (late, _) = pico.encrypt(b"late");
        ours_to_pico(&mut ours, &mut pico, 1);
        let (new, _) = pico.encrypt(b"new chain");
        assert_eq!(ours.decrypt(&new, false), b"new chain");
        assert_eq!(ours.decrypt(&late, false), b"late");
        pico_to_ours(&mut pico, &mut ours, 2);
    }

    /// picomemo's OMEMO 2 heartbeat wraps 32 zero bytes, as XEP-0384 0.8's
    /// empty message does; ours wraps what the host gives, here nothing.
    #[test]
    fn omemo2_heartbeats_go_both_ways() {
        let (mut ours, mut pico) = we_initiated();
        ours_to_pico(&mut ours, &mut pico, HEARTBEAT_AFTER as usize);
        let heartbeat = pico.heartbeat().expect("due after 53");
        assert_eq!(ours.decrypt(&heartbeat, false), [0; 32]);
        pico_to_ours(&mut pico, &mut ours, HEARTBEAT_AFTER as usize);
        assert!(ours.session.wants_heartbeat());
        let (bytes, prekey) = ours.encrypt(&[]);
        assert!(!prekey && !ours.session.wants_heartbeat());
        assert_eq!(pico.decrypt(&bytes, false), Ok(vec![]));
        let (bytes, _) = ours.encrypt(&[0; 32]);
        assert_eq!(pico.decrypt(&bytes, false), Ok(vec![0; 32]));
    }

    #[test]
    fn a_restored_omemo2_session_keeps_talking_to_picomemo2() {
        let mut pico = Pico::new();
        let store = Store::generate().unwrap();
        let session = Session::<V2>::initiate(&store, &pico.bundle(0)).unwrap();
        let mut ours = Ours { store, session };
        let restore = |ours: &mut Ours| ours.session = Session::from_bytes(&ours.session.to_bytes()).unwrap();
        let (first, _) = ours.encrypt(b"first");
        restore(&mut ours);
        let (second, prekey) = ours.encrypt(b"second");
        assert!(prekey);
        assert_eq!(pico.decrypt(&first, true), Ok(b"first".to_vec()));
        assert_eq!(pico.decrypt(&second, true), Ok(b"second".to_vec()));
        let (late, _) = pico.encrypt(b"late");
        pico_to_ours(&mut pico, &mut ours, 1);
        restore(&mut ours);
        ours.store = Store::from_bytes(&ours.store.to_bytes()).unwrap();
        assert_eq!(ours.decrypt(&late, false), b"late");
        ours_to_pico(&mut ours, &mut pico, 2);
        restore(&mut ours);
        pico_to_ours(&mut pico, &mut ours, 2);
    }

    #[test]
    fn picomemo2_restarting_against_our_session_is_accepted() {
        let mut pico = Pico::new();
        let mut store = Store::generate().unwrap();
        assert_eq!(pico.initiate(&store.bundle_for::<V2>(), 0), 0);
        let (first, _) = pico.encrypt(b"first");
        let (session, _) = Session::<V2>::accept(&mut store, &first).unwrap();
        let mut ours = Ours { store, session };
        ours_to_pico(&mut ours, &mut pico, 2);
        pico_to_ours(&mut pico, &mut ours, 2);

        pico.session = Box::new(unsafe { zeroed() });
        let bundle = ours.store.bundle_for::<V2>();
        assert_eq!(pico.initiate(&bundle, 0), 0);
        let (restart, prekey) = pico.encrypt(b"from the top");
        assert!(prekey);
        let unwrapped = ours.session.decrypt_key(&mut ours.store, &restart, true).unwrap();
        assert_eq!((unwrapped.key_material.to_vec(), unwrapped.used_prekey), (b"from the top".to_vec(), Some(bundle.prekeys[0].0)));
        ours_to_pico(&mut ours, &mut pico, 3);
        pico_to_ours(&mut pico, &mut ours, 3);
        let (session, store) = (ours.session.to_bytes(), ours.store.clone());
        for replayed in [&first, &restart] {
            assert_eq!(ours.session.decrypt_key(&mut ours.store, replayed, true).unwrap_err(), Error::State);
            assert_eq!((ours.session.to_bytes(), &ours.store), (session.clone(), &store));
        }
    }

    #[test]
    fn both_initiating_at_once_with_picomemo2_converges_on_its_session() {
        let mut pico = Pico::new();
        let store = Store::generate().unwrap();
        assert_eq!(pico.initiate(&store.bundle_for::<V2>(), 0), 0);
        let session = Session::<V2>::initiate(&store, &pico.bundle(0)).unwrap();
        let mut ours = Ours { store, session };
        let (from_us, _) = ours.encrypt(b"hello from us");
        let (from_pico, _) = pico.encrypt(b"hello from picomemo");
        assert_eq!(ours.decrypt(&from_pico, true), b"hello from picomemo");
        assert!(pico.decrypt(&from_us, true).is_err());
        let (repeat, _) = pico.encrypt(b"again");
        assert_eq!(ours.decrypt(&repeat, true), b"again");
        ours_to_pico(&mut ours, &mut pico, 1);
        for turn in 1..4 {
            pico_to_ours(&mut pico, &mut ours, turn);
            ours_to_pico(&mut ours, &mut pico, turn);
        }
    }

    /// One store, one identity, a session of each profile: picomemo built
    /// as OMEMO 0.3 and as OMEMO 2 each start one against our two bundles,
    /// which share their keys, so the one-time pre-key one of them used is
    /// gone for the other.
    #[test]
    fn one_store_serves_a_legacy_and_an_omemo2_peer() {
        let mut store = Store::generate().unwrap();
        let (legacy, modern) = (store.bundle(), store.bundle_for::<V2>());
        assert_eq!((legacy.signed_prekey.0, legacy.signed_prekey.1, &legacy.prekeys), (modern.signed_prekey.0, modern.signed_prekey.1, &modern.prekeys));
        assert_eq!(xeddsa::ed25519_to_montgomery(&modern.identity), Ok(legacy.identity));

        let mut old = super::Pico::new();
        assert_eq!(old.initiate(&legacy), 0);
        let (bytes, _) = old.encrypt(b"from OMEMO 0.3");
        let (mut a, _) = Session::<Legacy>::accept(&mut store, &bytes).unwrap();

        let mut new = Pico::new();
        assert_eq!(new.initiate(&modern, 0), 0, "the same pre-key, from the bundle as it was");
        let (bytes, _) = new.encrypt(b"from OMEMO 2");
        assert_eq!(Session::<V2>::accept(&mut store.clone(), &bytes).unwrap_err(), Error::Prekey, "the pre-key went with the other");
        new.session = Box::new(unsafe { zeroed() });
        assert_eq!(new.initiate(&store.bundle_for::<V2>(), 0), 0);
        let (bytes, _) = new.encrypt(b"from OMEMO 2");
        let (mut b, unwrapped) = Session::<V2>::accept(&mut store, &bytes).unwrap();
        assert_eq!(*unwrapped.key_material, b"from OMEMO 2");

        let (bytes, _) = a.encrypt_key(&store, b"to 0.3").unwrap();
        assert_eq!(old.decrypt(&bytes, false), Ok(b"to 0.3".to_vec()));
        let (bytes, _) = b.encrypt_key(&store, b"to 2").unwrap();
        assert_eq!(new.decrypt(&bytes, false), Ok(b"to 2".to_vec()));
        // Each session's bytes name its profile and read only as it.
        assert!(Session::<V2>::from_bytes(&a.to_bytes()).is_err() && Session::<Legacy>::from_bytes(&b.to_bytes()).is_err());
    }
}
