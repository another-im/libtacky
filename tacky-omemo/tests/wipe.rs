//! What the crate frees holds no secret: a global allocator that, while a
//! case is armed, looks through every block handed back for the secrets the
//! case watches (message key seeds, X3DH agreements, pre-key secrets) and
//! counts each one it finds. `Zeroizing` and `ZeroizeOnDrop` wipe the last
//! buffer a value lives in; this is what catches the ones before it, left
//! behind when a `Vec` grew by reallocation.
//!
//! The secrets are computed here from what the crate hands out (the store's
//! and the session's bytes, the pre-key message) with tacky-crypto, before
//! the case runs. The cases take one lock, since the allocator is the whole
//! test binary's; frees on other threads while a case is armed are looked
//! through too, which can only add to what is found.

use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Mutex, MutexGuard};

use tacky_crypto::hash::{self, Hash};
use tacky_omemo::protobuf::{self, Value, Writer};
use tacky_omemo::session::{PeerBundle, Session};
use tacky_omemo::store::Store;
use tacky_omemo::{Key, Legacy, Profile, V2, payload, wire, xeddsa};

type Omemo = Session<Legacy>;

/// At most this many secrets are watched at once.
const WATCHED: usize = 64;

/// The watched secrets. Written only while disarmed and no look is under
/// way (found_while waits for LOOKING to drain), read only while armed: no
/// lock, so that a look on one thread never makes one on another skip.
struct Watch(UnsafeCell<[Key; WATCHED]>);

// SAFETY: see Watch: writes and reads never overlap.
unsafe impl Sync for Watch {}

static WATCH: Watch = Watch(UnsafeCell::new([[0; 32]; WATCHED]));
static WATCH_LEN: AtomicUsize = AtomicUsize::new(0);
static LOOKING: AtomicUsize = AtomicUsize::new(0);
static ARMED: AtomicBool = AtomicBool::new(false);
static FOUND: AtomicUsize = AtomicUsize::new(0);
static CASE: Mutex<()> = Mutex::new(());

/// The system allocator, looking through what it is given back.
struct Looking;

// SAFETY: every call is passed to the system allocator unchanged; the look
// reads only the block being freed, before it is freed.
unsafe impl GlobalAlloc for Looking {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        // SAFETY: the block is the caller's, live until the call below.
        unsafe { look(ptr, layout.size()) };
        unsafe { System.dealloc(ptr, layout) }
    }

    /// Always a new block, the old one looked through and freed, so that a
    /// block grown in place by the system's realloc is seen too.
    unsafe fn realloc(&self, ptr: *mut u8, layout: Layout, new_size: usize) -> *mut u8 {
        // SAFETY: as GlobalAlloc's realloc asks of the caller.
        unsafe {
            let new = System.alloc(Layout::from_size_align_unchecked(new_size, layout.align()));
            if !new.is_null() {
                std::ptr::copy_nonoverlapping(ptr, new, layout.size().min(new_size));
                look(ptr, layout.size());
                System.dealloc(ptr, layout);
            }
            new
        }
    }
}

/// Count the watched secrets in a block about to be freed.
///
/// # Safety
/// `ptr` is readable for `size` bytes.
unsafe fn look(ptr: *mut u8, size: usize) {
    if size < 32 {
        return;
    }
    LOOKING.fetch_add(1, Ordering::SeqCst);
    if ARMED.load(Ordering::SeqCst) {
        // SAFETY: armed, so the watch is not being written (see Watch).
        let keys = unsafe { &(&*WATCH.0.get())[..WATCH_LEN.load(Ordering::SeqCst)] };
        // SAFETY: by this function's contract.
        let block = unsafe { std::slice::from_raw_parts(ptr, size) };
        for key in keys {
            if block.windows(32).any(|window| window == key) {
                FOUND.fetch_add(1, Ordering::SeqCst);
            }
        }
    }
    LOOKING.fetch_sub(1, Ordering::SeqCst);
}

#[global_allocator]
static ALLOCATOR: Looking = Looking;

/// The case's lock, held for its length.
fn case() -> MutexGuard<'static, ()> {
    CASE.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// How many times a watched secret turned up in freed memory while `run`
/// ran.
fn found_while(secrets: &[Key], run: impl FnOnce()) -> usize {
    // Disarmed (every case ends so), and no look still reading.
    while LOOKING.load(Ordering::SeqCst) != 0 {
        std::hint::spin_loop();
    }
    // SAFETY: disarmed and no look under way: nothing reads the watch.
    unsafe { (&mut *WATCH.0.get())[..secrets.len()].copy_from_slice(secrets) };
    WATCH_LEN.store(secrets.len(), Ordering::SeqCst);
    FOUND.store(0, Ordering::SeqCst);
    ARMED.store(true, Ordering::SeqCst);
    run();
    ARMED.store(false, Ordering::SeqCst);
    while LOOKING.load(Ordering::SeqCst) != 0 {
        std::hint::spin_loop();
    }
    FOUND.load(Ordering::SeqCst)
}

fn bundle_of(store: &Store) -> PeerBundle {
    let bundle = store.bundle();
    let (id, public, signature) = bundle.signed_prekey;
    PeerBundle { identity: bundle.identity, signed_prekey: (id, public), signature, prekey: Some(bundle.prekeys[0]) }
}

/// A 32-byte field of a record.
fn key_field(fields: &[(u32, Value<'_>)], number: u32) -> Key {
    protobuf::bytes(fields, number).unwrap().unwrap().try_into().unwrap()
}

/// KDF_CK as the specification has it: the seed of a chain key's message
/// key, and the next chain key.
fn chain_step(chain: &Key) -> (Key, Key) {
    let seed = hash::hmac(Hash::Sha256, chain, &[1]).try_into().unwrap();
    let next = hash::hmac(Hash::Sha256, chain, &[2]).try_into().unwrap();
    (seed, next)
}

/// Alice and Bob with a session both ways.
fn established() -> (Store, Omemo, Store, Omemo) {
    let mut alice = Store::generate().unwrap();
    let mut bob = Store::generate().unwrap();
    let mut a = Omemo::initiate(&alice, &bundle_of(&bob)).unwrap();
    let (first, _) = a.encrypt_key(&alice, b"first").unwrap();
    let (mut b, _) = Omemo::accept(&mut bob, &first).unwrap();
    let (reply, _) = b.encrypt_key(&bob, b"reply").unwrap();
    a.decrypt_key(&mut alice, &reply, false).unwrap();
    (alice, a, bob, b)
}

#[test]
fn skipping_keys_leaves_no_seed_in_freed_memory() {
    let _case = case();
    let (alice, mut a, mut bob, mut b) = established();
    // Bob on Alice's current sending chain, so the skip stays in it.
    let (on_chain, _) = a.encrypt_key(&alice, b"on the chain").unwrap();
    b.decrypt_key(&mut bob, &on_chain, false).unwrap();
    let sent: Vec<_> = (0..11).map(|_| a.encrypt_key(&alice, b"k").unwrap().0).collect();
    // Bob's receiving chain as it stands, and the seeds of the ten keys the
    // last message makes him skip.
    let record = b.to_bytes();
    let mut chain = key_field(&protobuf::fields(&record).unwrap(), 8);
    let seeds: Vec<Key> = (0..10)
        .map(|_| {
            let (seed, next) = chain_step(&chain);
            chain = next;
            seed
        })
        .collect();
    let found = found_while(&seeds, || {
        b.decrypt_key(&mut bob, &sent[10], false).unwrap();
        // Kept, read back with its ten skipped keys, and used up.
        let mut restored = Omemo::from_bytes(&b.to_bytes()).unwrap();
        for message in &sent[..10] {
            restored.decrypt_key(&mut bob, message, false).unwrap();
        }
        drop(restored);
        drop(b);
    });
    assert_eq!(found, 0, "a skipped key's seed was freed unwiped");
}

#[test]
fn an_x3dh_with_a_prekey_leaves_no_agreement_in_freed_memory() {
    let _case = case();
    let alice = Store::generate().unwrap();
    let mut bob = Store::generate().unwrap();
    let mut a = Omemo::initiate(&alice, &bundle_of(&bob)).unwrap();
    let (first, _) = a.encrypt_key(&alice, b"first").unwrap();
    // Bob's four agreements, from his record and the message.
    let message = wire::parse_prekey_message::<Legacy>(&first).unwrap();
    let record = bob.to_bytes();
    let fields = protobuf::fields(&record).unwrap();
    let identity = key_field(&fields, 1);
    let signed = key_field(&protobuf::fields(protobuf::bytes(&fields, 2).unwrap().unwrap()).unwrap(), 2);
    let prekey = fields
        .iter()
        .filter(|(number, _)| *number == 4)
        .map(|(_, value)| match value {
            Value::Bytes(entry) => protobuf::fields(entry).unwrap(),
            Value::Varint(_) => unreachable!(),
        })
        .find(|entry| protobuf::uint(entry, 1).unwrap() == message.prekey_id.map(u64::from))
        .map(|entry| key_field(&entry, 2))
        .unwrap();
    let x25519 = |secret: &Key, public: &Key| tacky_crypto::curve::x25519(secret, public).unwrap();
    let agreements = [x25519(&signed, &message.identity), x25519(&identity, &message.base), x25519(&signed, &message.base), x25519(&prekey, &message.base)];
    let found = found_while(&agreements, || {
        let (session, unwrapped) = Omemo::accept(&mut bob, &first).unwrap();
        drop((session, unwrapped));
    });
    assert_eq!(found, 0, "an X3DH agreement was freed unwiped");
}

/// The same under OMEMO 2, whose key exchange names the peer's identity in
/// its Ed25519 form: the agreement with it is converted first.
#[test]
fn an_omemo2_x3dh_with_a_prekey_leaves_no_agreement_in_freed_memory() {
    let _case = case();
    let alice = Store::generate().unwrap();
    let mut bob = Store::generate().unwrap();
    let bundle = bob.bundle_for::<V2>();
    let (id, public, signature) = bundle.signed_prekey;
    let peer = PeerBundle { identity: bundle.identity, signed_prekey: (id, public), signature, prekey: Some(bundle.prekeys[0]) };
    let mut a = Session::<V2>::initiate(&alice, &peer).unwrap();
    let (first, _) = a.encrypt_key(&alice, b"first").unwrap();
    let message = wire::parse_prekey_message::<V2>(&first).unwrap();
    let record = bob.to_bytes();
    let fields = protobuf::fields(&record).unwrap();
    let identity = key_field(&fields, 1);
    let signed = key_field(&protobuf::fields(protobuf::bytes(&fields, 2).unwrap().unwrap()).unwrap(), 2);
    let prekey = fields
        .iter()
        .filter(|(number, _)| *number == 4)
        .map(|(_, value)| match value {
            Value::Bytes(entry) => protobuf::fields(entry).unwrap(),
            Value::Varint(_) => unreachable!(),
        })
        .find(|entry| protobuf::uint(entry, 1).unwrap() == message.prekey_id.map(u64::from))
        .map(|entry| key_field(&entry, 2))
        .unwrap();
    let x25519 = |secret: &Key, public: &Key| tacky_crypto::curve::x25519(secret, public).unwrap();
    let their_identity = xeddsa::ed25519_to_montgomery(&message.identity).unwrap();
    let agreements = [x25519(&signed, &their_identity), x25519(&identity, &message.base), x25519(&signed, &message.base), x25519(&prekey, &message.base)];
    let found = found_while(&agreements, || {
        let (session, unwrapped) = Session::<V2>::accept(&mut bob, &first).unwrap();
        drop((session, unwrapped));
    });
    assert_eq!(found, 0, "an OMEMO 2 X3DH agreement was freed unwiped");
}

/// An OMEMO 2 payload sealed and opened leaves neither its key nor the
/// keys HKDF derives from it behind; nor does an OMEMO 2 signature leave
/// the identity's scalar, which signing negates into a value of its own.
#[test]
fn omemo2_payloads_and_signatures_leave_no_key_in_freed_memory() {
    let _case = case();
    let sealed = payload::seal_v2(b"<envelope xmlns='urn:xmpp:sce:1'/>").unwrap();
    let key: Key = sealed.key_material[..32].try_into().unwrap();
    let mut derived = [0; 80];
    hash::hkdf_sha256(&[0; 32], &key, b"OMEMO Payload", &mut derived).unwrap();
    let mac_key: Key = derived[32..64].try_into().unwrap();
    let ciphertext = sealed.ciphertext.clone();
    let material = sealed.key_material;
    let found = found_while(&[key, mac_key], || {
        drop(payload::open_v2(&material, &ciphertext).unwrap());
        drop(sealed);
    });
    assert_eq!(found, 0, "a payload key was freed unwiped");

    let store = Store::generate().unwrap();
    let secret = store.identity().secret;
    let found = found_while(&[secret], || {
        let signature = V2::sign(&secret, b"a message to sign", &[7; 64]);
        std::hint::black_box(signature);
        drop(Store::from_bytes(&store.to_bytes()).unwrap());
    });
    assert_eq!(found, 0, "the identity secret was freed unwiped");
}

#[test]
fn reading_records_leaves_no_secret_in_freed_memory() {
    let _case = case();
    let store = Store::generate().unwrap();
    let record = store.to_bytes();
    let fields = protobuf::fields(&record).unwrap();
    // The first secrets read, which the vector they are read into would
    // leave behind first as it grew.
    let secrets: Vec<Key> = fields
        .iter()
        .filter(|(number, _)| *number == 4)
        .take(WATCHED)
        .map(|(_, value)| match value {
            Value::Bytes(entry) => key_field(&protobuf::fields(entry).unwrap(), 2),
            Value::Varint(_) => unreachable!(),
        })
        .collect();
    let found = found_while(&secrets, || drop(Store::from_bytes(&record).unwrap()));
    assert_eq!(found, 0, "a pre-key secret was freed unwiped");
}

#[test]
fn the_writer_leaves_nothing_in_the_buffers_it_outgrows() {
    let _case = case();
    let secret: Key = std::array::from_fn(|i| i as u8 ^ 0x5a);
    let found = found_while(&[secret], || {
        let mut writer = Writer::new();
        writer.bytes(1, &secret);
        for _ in 0..64 {
            writer.bytes(2, &[0; 100]);
        }
        drop(writer.finish_secret());
    });
    assert_eq!(found, 0);
}

/// The allocator does see a secret left behind: a vector of keys grown by
/// pushing, then dropped unwiped.
#[test]
fn the_look_finds_what_is_left_behind() {
    let _case = case();
    let secret: Key = [0xa5; 32];
    let found = found_while(&[secret], || {
        let mut keys = std::hint::black_box(vec![secret]);
        keys.extend([[0; 32]; 8]);
        drop(std::hint::black_box(keys));
    });
    assert!(found >= 1, "{found}");
}

/// Pre-keys key exchanges use while the host holds them are kept among the
/// spent ones; the list they are kept in grows by pushing, and the buffers
/// it outgrows must not take their secrets with them (audit 2026-12-07 L6).
#[test]
fn holding_spent_prekeys_leaves_no_secret_in_freed_memory() {
    let _case = case();
    let mut store = Store::generate().unwrap();
    let record = store.to_bytes();
    let prekeys: Vec<(u32, Key)> = protobuf::fields(&record)
        .unwrap()
        .iter()
        .filter(|(number, _)| *number == 4)
        .take(9)
        .map(|(_, value)| match value {
            Value::Bytes(entry) => {
                let entry = protobuf::fields(entry).unwrap();
                (protobuf::uint(&entry, 1).unwrap().unwrap() as u32, key_field(&entry, 2))
            }
            Value::Varint(_) => unreachable!(),
        })
        .collect();
    let secrets: Vec<Key> = prekeys.iter().map(|(_, secret)| *secret).collect();
    store.hold_spent_prekeys(true);
    let found = found_while(&secrets, || {
        for (id, _) in &prekeys {
            drop(store.take_prekey(*id).unwrap());
        }
        assert_eq!(store.spent_prekeys(), prekeys.len());
        store.hold_spent_prekeys(false);
        drop(store);
    });
    assert_eq!(found, 0, "a held pre-key's secret was freed unwiped");
}
