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
