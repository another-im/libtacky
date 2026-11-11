//! MTProto's plaintexts and the IGE cipher's key schedule and chain are zeroed before its memory goes back to the allocator, as
//! tacky-crypto's tests/wipe.rs checks the primitives' (review of
//! tacky-crypto and tacky-keyring, 2026-10-07, S2): this binary's allocator
//! looks at every block as it is freed, while a test has armed it, for a
//! pattern the test names, and a block that still carries it is a hit. Each
//! test first shows the scanner finds the pattern in a value left unwiped on
//! purpose, so that no hit later means the bytes were zeroed and not that
//! the pattern was wrong. The scanner sees the heap alone.

use std::alloc::{GlobalAlloc, Layout, System};
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicU8, AtomicUsize, Ordering};

use tacky_mtproto::ffi::*;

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
const KEY: [u8; 32] = *b"tacky-mtproto wipe test sentinel";

/// MTProto's message plaintext and the IGE cipher's chain and schedule,
/// through the C ABI as a host calls it.
#[test]
fn mtproto_plaintexts_and_ige_ciphers_are_zeroed() {
    assert!(hits_while(&KEY, || drop(Box::new(KEY))) > 0, "a boxed key is freed as it was");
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
