//! What keeping a session costs the host: `tacky_omemo_session_to_bytes`
//! (and the store's) asked for the length first, as every caller does
//! (NULL, 0), then for the record. A session holding MAX_SKIPPED_KEYS
//! skipped keys wrote its record twice for that, each skipped key into a
//! buffer of its own (2026-11-22, N01): a thousand allocations and wipes
//! per question. The length is answered now without writing anything, and
//! the record is written into one buffer, allocated once. Allocations on
//! this thread are counted, a number no load on the machine changes.

use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::ptr::null_mut;

use tacky_omemo::ffi::*;
use tacky_omemo::session::{AnySession, PeerBundle};
use tacky_omemo::store::Store;

struct Counting;

thread_local! {
    static ALLOCATIONS: Cell<usize> = const { Cell::new(0) };
}

// SAFETY: System's allocation, counted on the calling thread.
unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        let _ = ALLOCATIONS.try_with(|n| n.set(n.get() + 1));
        // SAFETY: passed on.
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        // SAFETY: passed on.
        unsafe { System.dealloc(ptr, layout) }
    }

    unsafe fn realloc(&self, ptr: *mut u8, layout: Layout, new_size: usize) -> *mut u8 {
        let _ = ALLOCATIONS.try_with(|n| n.set(n.get() + 1));
        // SAFETY: passed on.
        unsafe { System.realloc(ptr, layout, new_size) }
    }
}

#[global_allocator]
static GLOBAL: Counting = Counting;

/// The allocations `f` makes on this thread.
fn allocations<T>(f: impl FnOnce() -> T) -> (usize, T) {
    let before = ALLOCATIONS.with(Cell::get);
    let out = f();
    (ALLOCATIONS.with(Cell::get) - before, out)
}

/// Bob's session after Alice's last of `count` messages reached him
/// first: every key before it kept as skipped, up to the cap.
fn session_with_skipped(count: u32) -> (AnySession, Store) {
    let alice = Store::generate().unwrap();
    let mut bob = Store::generate().unwrap();
    let bundle = bob.bundle();
    let (id, public, signature) = bundle.signed_prekey;
    let peer = PeerBundle { identity: bundle.identity, signed_prekey: (id, public), signature, prekey: Some(bundle.prekeys[0]) };
    let mut a = AnySession::initiate(1, &alice, &peer).unwrap();
    let (first, _) = a.encrypt_key(&alice, b"first").unwrap();
    let (mut b, _) = AnySession::accept(1, &mut bob, &first).unwrap();
    let (reply, _) = b.encrypt_key(&bob, b"reply").unwrap();
    let mut alice = alice;
    a.decrypt_key(&mut alice, &reply, false).unwrap();
    let mut last = Vec::new();
    for i in 0..count {
        last = a.encrypt_key(&alice, &i.to_be_bytes()).unwrap().0;
    }
    b.decrypt_key(&mut bob, &last, false).unwrap();
    (b, bob)
}

#[test]
fn a_record_s_length_is_answered_without_writing_it_and_written_into_one_buffer() {
    let (session, store) = session_with_skipped(1100);
    let expected = session.to_bytes();
    assert!(expected.len() > 70_000, "{} bytes: the skipped keys are in it", expected.len());

    let mut len = 0;
    // SAFETY: a live session, no buffer, a writable length.
    let (asked, rc) = allocations(|| unsafe { tacky_omemo_session_to_bytes(&session, null_mut(), 0, &mut len) });
    assert_eq!((rc, len), (TACKY_OMEMO_E_LENGTH, expected.len()));
    assert_eq!(asked, 0, "the length question wrote the record");

    let mut out = vec![0u8; len];
    // SAFETY: as above, and `len` writable bytes.
    let (written, rc) = allocations(|| unsafe { tacky_omemo_session_to_bytes(&session, out.as_mut_ptr(), out.len(), &mut len) });
    assert_eq!(rc, 0);
    assert_eq!(out, *expected);
    assert_eq!(written, 1, "allocations to write one record");

    let expected = store.to_bytes();
    // SAFETY: a live store, no buffer, a writable length.
    let (asked, rc) = allocations(|| unsafe { tacky_omemo_store_to_bytes(&store, null_mut(), 0, &mut len) });
    assert_eq!((rc, len), (TACKY_OMEMO_E_LENGTH, expected.len()));
    assert_eq!(asked, 0, "the length question wrote the store");
    let mut out = vec![0u8; len];
    // SAFETY: as above.
    let (written, rc) = allocations(|| unsafe { tacky_omemo_store_to_bytes(&store, out.as_mut_ptr(), out.len(), &mut len) });
    assert_eq!(rc, 0);
    assert_eq!(out, *expected);
    assert_eq!(written, 1, "allocations to write the store");
}
