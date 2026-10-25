//! Key material is zeroed before its memory goes back to the allocator
//! (review of tacky-crypto and tacky-keyring, 2026-10-07, S2): SQLCipher's
//! page codec calls the provider's HMAC and cipher with the database key on
//! every page, and each call builds a state from that key, so a state freed
//! unwiped leaves key-equivalent bytes all over the general heap.
//!
//! This binary's allocator looks at every block as it is freed, while a test
//! has armed it, for a pattern the test names: the bytes a state derived from
//! a known key holds. A block that still carries them when it is freed is a
//! hit. Each test first shows the scanner finds the pattern in a state left
//! unwiped on purpose, so that no hit later means the bytes were zeroed and
//! not that the pattern was wrong.
//!
//! The scanner sees the heap alone. The AES key schedules live on the stack
//! of the call that builds them, so the cipher states are checked here boxed,
//! which is what the `zeroize` features on aes, cbc, ctr, ghash and polyval
//! (Cargo.toml) wipe wherever the state lives.

use std::alloc::{GlobalAlloc, Layout, System};
use std::ptr::null;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicU8, AtomicUsize, Ordering};

use tacky_crypto::ffi::*;
use tacky_crypto::hash::{self, Hash};

const PATTERN_LEN: usize = 16;

struct Scanning;

static ARMED: AtomicBool = AtomicBool::new(false);
static HITS: AtomicUsize = AtomicUsize::new(0);
static PATTERN: [AtomicU8; PATTERN_LEN] = [const { AtomicU8::new(0) }; PATTERN_LEN];

// SAFETY: every call goes to the system allocator unchanged; dealloc only
// reads the block it is handed, before handing it on.
unsafe impl GlobalAlloc for Scanning {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        // SAFETY: passed on from the caller.
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        if ARMED.load(Ordering::SeqCst) && layout.size() >= PATTERN_LEN {
            let pattern: [u8; PATTERN_LEN] = std::array::from_fn(|i| PATTERN[i].load(Ordering::SeqCst));
            // Read byte by byte through volatile loads: the block is live
            // until System.dealloc below, and some of it may never have been
            // written (a Vec's spare capacity), which is no concern of a scan.
            let byte = |i: usize| unsafe { ptr.add(i).read_volatile() };
            let found = (0..=layout.size() - PATTERN_LEN).any(|at| (0..PATTERN_LEN).all(|i| byte(at + i) == pattern[i]));
            if found {
                HITS.fetch_add(1, Ordering::SeqCst);
            }
        }
        // SAFETY: passed on from the caller.
        unsafe { System.dealloc(ptr, layout) }
    }
}

#[global_allocator]
static ALLOCATOR: Scanning = Scanning;

/// One scan at a time: the tests of this binary run on threads of their own.
static SCAN: Mutex<()> = Mutex::new(());

/// Zero the 64 KiB of stack below the caller, which `f` is about to use.
///
/// A state is built on the stack and then moved into its box, all of it,
/// padding and the unused part of a union included: aes's `Aes256` is a
/// union of the AES-NI schedule and the larger portable one, and the
/// portable tail of an AES-NI value is whatever the stack held there, which
/// in a test that has just keyed a cipher with KEY is KEY. That is stack
/// residue copied, not a state left unwiped, so the scan starts from a clean
/// stack.
#[inline(never)]
fn scrub_stack() {
    let mut below = [0xffu8; 1 << 16];
    for b in below.iter_mut() {
        // SAFETY: a valid, exclusively borrowed byte.
        unsafe { std::ptr::write_volatile(b, 0) };
    }
    std::hint::black_box(&below);
}

/// How many blocks freed during `f` still held `pattern`.
fn hits_while(pattern: &[u8], f: impl FnOnce()) -> usize {
    let _one = SCAN.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
    for (slot, b) in PATTERN.iter().zip(&pattern[..PATTERN_LEN]) {
        slot.store(*b, Ordering::SeqCst);
    }
    HITS.store(0, Ordering::SeqCst);
    scrub_stack();
    ARMED.store(true, Ordering::SeqCst);
    f();
    ARMED.store(false, Ordering::SeqCst);
    HITS.load(Ordering::SeqCst)
}

/// A key no other allocation in the process holds.
const KEY: [u8; 32] = *b"tacky-crypto wipe test sentinel!";

/// The inner HMAC-SHA256 state of KEY: SHA-256's compression of KEY xor
/// ipad, the 32 bytes that let anyone holding them compute the MAC (with the
/// outer state). As the hmac crate keeps it: eight native-endian words.
fn inner_hmac_sha256_state() -> Vec<u8> {
    let mut block = [0x36u8; 64];
    for (b, k) in block.iter_mut().zip(KEY) {
        *b ^= k;
    }
    let mut state: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ];
    sha2::compress256(&mut state, &[block.into()]);
    state.iter().flat_map(|w| w.to_ne_bytes()).collect()
}

#[test]
fn the_scanner_finds_key_material_left_in_freed_memory() {
    use hmac::Mac;
    let state = inner_hmac_sha256_state();
    let raw = || drop(Box::new(hmac::Hmac::<sha2::Sha256>::new_from_slice(&KEY).unwrap()));
    assert!(hits_while(&state, raw) > 0, "an hmac state boxed by hand is freed as it was");
    assert!(hits_while(&KEY, || drop(Box::new(KEY))) > 0, "a boxed key is freed as it was");
    assert_eq!(hits_while(&KEY, || drop(Box::new([0u8; 32]))), 0);
}

#[test]
fn an_hmac_state_is_zeroed_before_it_is_freed() {
    let state = inner_hmac_sha256_state();
    assert_eq!(hits_while(&state, || drop(hash::hmac(Hash::Sha256, &KEY, b"page"))), 0, "the one-call hmac");
    let streamed = || {
        let mut mac = hash::Hmac::new(Hash::Sha256, &KEY);
        mac.update(b"page");
        drop(mac.finish());
    };
    assert_eq!(hits_while(&state, streamed), 0, "a streamed hmac, finished");
    assert_eq!(hits_while(&state, || drop(hash::Hmac::new(Hash::Sha256, &KEY))), 0, "a streamed hmac, abandoned");
    // The provider's per-page calls, as sqlcipher_tacky.c makes them.
    let provider = || unsafe {
        let mut out = [0u8; 32];
        let mac = tacky_crypto_hmac_new(TACKY_CRYPTO_SHA256, KEY.as_ptr(), KEY.len());
        tacky_crypto_hmac_update(mac, b"page".as_ptr(), 4);
        tacky_crypto_hmac_update(mac, b"\x01\x00\x00\x00".as_ptr(), 4);
        assert_eq!(tacky_crypto_hmac_finish(mac, out.as_mut_ptr(), 32), 0);
        tacky_crypto_hmac_free(tacky_crypto_hmac_new(TACKY_CRYPTO_SHA256, KEY.as_ptr(), KEY.len()));
        assert_eq!(tacky_crypto_hmac(TACKY_CRYPTO_SHA256, KEY.as_ptr(), 32, null(), 0, out.as_mut_ptr(), 32), 0);
    };
    assert_eq!(hits_while(&state, provider), 0, "the C ABI's hmac, streamed and in one call");
    // HKDF holds its PRK in the same kind of state; its key is KEY here.
    let mut okm = [0u8; 32];
    assert_eq!(hits_while(&state, || hash::hkdf_sha256(b"salt", &KEY, b"info", &mut okm).unwrap()), 0, "hkdf");
}

#[test]
fn aes_cbc_ctr_and_gcm_states_are_zeroed_when_dropped() {
    use aes::cipher::{InnerIvInit, KeyInit, KeyIvInit};
    // Round key 0 of an AES-256 schedule is the key's first half, in the
    // AES-NI layout and the portable one alike before its bitslicing.
    let schedule = || aes::Aes256::new((&KEY).into());
    assert_eq!(hits_while(&KEY, || drop(Box::new(schedule()))), 0, "aes");
    let iv = [7u8; 16];
    assert_eq!(hits_while(&KEY, || drop(Box::new(cbc::Encryptor::<aes::Aes256>::new((&KEY).into(), (&iv).into())))), 0, "cbc encrypt");
    assert_eq!(hits_while(&KEY, || drop(Box::new(cbc::Decryptor::<aes::Aes256>::new((&KEY).into(), (&iv).into())))), 0, "cbc decrypt");
    let ctr = || ctr::Ctr128BE::<aes::Aes256>::from_core(ctr::CtrCore::inner_iv_init(schedule(), (&iv).into()));
    assert_eq!(hits_while(&KEY, || drop(Box::new(ctr()))), 0, "ctr");
    assert_eq!(hits_while(&KEY, || drop(Box::new(aes_gcm::Aes256Gcm::new((&KEY).into())))), 0, "gcm");
    // And through the C ABI, which builds each of them per call.
    let calls = || unsafe {
        let (mut out, mut len) = ([0u8; 48], 0usize);
        assert_eq!(tacky_crypto_aes_encrypt(TACKY_CRYPTO_AES_CBC_NOPAD, KEY.as_ptr(), 32, iv.as_ptr(), [0u8; 32].as_ptr(), 32, out.as_mut_ptr(), 48, &mut len), 0);
        assert_eq!(tacky_crypto_aes_decrypt(TACKY_CRYPTO_AES_CBC_NOPAD, KEY.as_ptr(), 32, iv.as_ptr(), [0u8; 32].as_ptr(), 32, out.as_mut_ptr(), 48, &mut len), 0);
        assert_eq!(tacky_crypto_aes_gcm_seal(KEY.as_ptr(), 32, iv.as_ptr(), 12, null(), 0, [0u8; 32].as_ptr(), 32, out.as_mut_ptr(), 48, &mut len), 0);
    };
    assert_eq!(hits_while(&KEY, calls), 0, "the C ABI's ciphers");
}

/// OTR's secrets are integers kept in little-endian limbs: the pattern is
/// the integer's low 16 bytes in that order (a little-endian target, as
/// every one this crate ships for is).
fn low_limbs(be: &[u8]) -> Vec<u8> {
    be.iter().rev().take(PATTERN_LEN).copied().collect()
}

/// RFC 6979 A.2.1's DSA-1024 key in OTR's private format; its x is known.
const DSA_X: &str = "411602CB19A6CCC34494D79D98EF1E7ED5AF25F7";

fn hex(s: &str) -> Vec<u8> {
    (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()
}

fn rfc6979_private() -> Vec<u8> {
    let mpi = |h: &str| {
        let b = hex(h);
        let mut out = (b.len() as u32).to_be_bytes().to_vec();
        out.extend(b);
        out
    };
    let mut out = vec![1u8];
    for h in [
        "86F5CA03DCFEB225063FF830A0C769B9DD9D6153AD91D7CE27F787C43278B447E6533B86B18BED6E8A48B784A14C252C5BE0DBF60B86D6385BD2F12FB763ED8873ABFD3F5BA2E0A8C0A59082EAC056935E529DAF7C610467899C77ADEDFC846C881870B7B19B2B58F9BE0521A17002E3BDD6B86685EE90B3D9A1B02B782B1779",
        "996F967F6C8E388D9E28D01E205FBA957A5698B1",
        "07B0F92546150B62514BB771E2A0C0CE387F03BDA6C56B505209FF25FD3C133D89BBCD97E904E09114D9A7DEFDEADFC9078EA544D2E401AEECC40BB9FBBF78FD87995A10A1C27CB7789B594BA7EFB5C4326A9FE59A070E136DB77175464ADCA417BE5DCE2F40D10A46A3A3943F26AB7FD9C0398FF8C76EE0A56826A8A88F1DBD",
        "5DF5E01DED31D0297E274E1691C192FE5868FEF9E19A84776454B100CF16F65392195A38B90523E2542EE61871C0440CB87C322FC4B4D2EC5E1E7EC766E1BE8D4CE935437DC11C3C8FD426338933EBFE739CB3465F4D3668C5E473508253B1E682F65CBDC4FAE93C2EA212390E54905A86E2223170B44EAA7DA5DD9FFCFB7F3B",
        DSA_X,
    ] {
        out.extend(mpi(h));
    }
    out
}

#[test]
fn otr_secrets_are_zeroed_when_their_objects_are_freed() {
    use tacky_crypto::otr::ffi::*;
    let x = low_limbs(&hex(DSA_X));
    assert!(hits_while(&x, || drop(Box::new(x.clone()))) > 0, "the pattern, boxed and dropped, is seen");
    let key_bytes = rfc6979_private();
    let dsa = || unsafe {
        let mut key = std::ptr::null_mut();
        assert_eq!(tacky_otr_dsa_import(key_bytes.as_ptr(), key_bytes.len(), &mut key), 0);
        let mut sig = [0u8; 40];
        assert_eq!(tacky_otr_dsa_sign(key, [5u8; 32].as_ptr(), sig.as_mut_ptr()), 0);
        tacky_otr_dsa_free(key);
    };
    assert_eq!(hits_while(&x, dsa), 0, "the DSA key's x, after an import and a signature");

    // SMP's hashed secret: SHA256(0x01 || fp || fp || ssid || secret).
    let (fp, ssid, secret) = ([0x11u8; 20], [0x22u8; 8], b"wipe me");
    let mut input = vec![1u8];
    input.extend_from_slice(&fp);
    input.extend_from_slice(&fp);
    input.extend_from_slice(&ssid);
    input.extend_from_slice(secret);
    let hashed = low_limbs(&hash::digest(Hash::Sha256, &input));
    let smp = || unsafe {
        let mut s = std::ptr::null_mut();
        assert_eq!(tacky_otr_smp_new(&mut s), 0);
        let mut out = vec![0u8; TACKY_OTR_SMP_MAX];
        let mut len = 0;
        assert_eq!(tacky_otr_smp_step1(s, fp.as_ptr(), fp.as_ptr(), ssid.as_ptr(), secret.as_ptr(), secret.len(), out.as_mut_ptr(), out.len(), &mut len), 0);
        tacky_otr_smp_free(s);
    };
    assert_eq!(hits_while(&hashed, smp), 0, "SMP's hashed secret, after message 1");
}

/// MTProto's message plaintext and the IGE cipher's chain and schedule,
/// through the C ABI as a host calls it.
#[test]
fn mtproto_plaintexts_and_ige_ciphers_are_zeroed() {
    let key = [0x42u8; 256];
    let tl = *b"a secret chat's TL object, 47 bytes long, here.";
    assert_eq!(tl.len(), 47);
    let mut sealed = [0u8; 47 + TACKY_MTPROTO_SEAL_OVERHEAD];
    let mut len = 0usize;
    let seal = || unsafe {
        assert_eq!(tacky_mtproto_seal(key.as_ptr(), 0, tl.as_ptr(), tl.len(), sealed.as_mut_ptr(), sealed.len(), &mut len), 0);
    };
    assert_eq!(hits_while(&tl, seal), 0, "seal's plaintext");
    let mut out = [0u8; 64];
    let mut out_len = 0usize;
    let open = || unsafe {
        let ct = &sealed[16..len];
        assert_eq!(tacky_mtproto_open(key.as_ptr(), 0, sealed.as_ptr(), ct.as_ptr(), ct.len(), out.as_mut_ptr(), out.len(), &mut out_len), 0);
    };
    assert_eq!(hits_while(&tl, open), 0, "open's plaintext");
    assert_eq!(out[..out_len], tl);

    let iv = *b"an IGE chain: c_0 then the p_0..";
    let ige = || unsafe {
        let c = tacky_mtproto_ige_new(KEY.as_ptr(), iv.as_ptr(), 1);
        tacky_mtproto_ige_free(c);
    };
    assert_eq!(hits_while(&KEY, ige), 0, "the IGE key schedule");
    assert_eq!(hits_while(&iv, ige), 0, "the IGE chain");
    assert_eq!(hits_while(&iv[16..], ige), 0, "the IGE chain's second half");
}
