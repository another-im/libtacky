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
