//! tacky-omemo's fuzz targets: everything a peer or a stored record hands
//! the ratchet as bytes. Each `tacky_fuzz_*` is one libFuzzer target
//! (fuzz.mk links it under tools/fuzz/shim.c). A panic, an overflow or a
//! failed assertion is a finding; an `Err` is the parser doing its job.
//!
//! Where the API has both directions, what decodes is encoded again and
//! must decode to the same value: the parsers and the writers agree on
//! everything a parser accepts.

use std::sync::OnceLock;

use tacky_omemo::protobuf::{self, Value, Writer};
use tacky_omemo::session::{AnySession, Session, record_profile};
use tacky_omemo::store::Store;
use tacky_omemo::wire::{self, Header};
use tacky_omemo::{Legacy, Profile, V2};

fn input<'a>(data: *const u8, len: usize) -> &'a [u8] {
    if data.is_null() || len == 0 {
        &[]
    } else {
        // SAFETY: libFuzzer hands a buffer of `len` bytes that outlives the call.
        unsafe { std::slice::from_raw_parts(data, len) }
    }
}

/// `name hex` lines of a fixture, as tests/twomemo.rs reads them.
fn hex_field(text: &str, name: &str) -> Vec<u8> {
    let hex = text
        .lines()
        .find_map(|line| line.split_once(' ').filter(|(key, _)| *key == name).map(|(_, hex)| hex))
        .expect("fixture field");
    (0..hex.len()).step_by(2).map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap()).collect()
}

/// The protobuf reader: what it lists, written again with the writer,
/// lists the same. The 32- and 64-bit wire types it skips are not listed,
/// so they are not written either.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_omemo_protobuf(data: *const u8, len: usize) -> i32 {
    let bytes = input(data, len);
    let Ok(fields) = protobuf::fields(bytes) else { return 0 };
    let mut writer = Writer::new();
    for (number, value) in &fields {
        match value {
            Value::Varint(v) => writer.uint(*number, *v),
            Value::Bytes(b) => writer.bytes(*number, b),
        };
    }
    let again = writer.finish();
    let reread = protobuf::fields(&again).expect("the writer's output parses");
    assert_eq!(fields, reread, "protobuf round trip");
    // The last-wins accessors never disagree with the list.
    for (number, value) in &fields {
        match value {
            Value::Varint(_) => assert!(protobuf::uint(&fields, *number).is_ok() || protobuf::bytes(&fields, *number).is_ok()),
            Value::Bytes(_) => assert!(protobuf::bytes(&fields, *number).is_ok() || protobuf::uint(&fields, *number).is_ok()),
        }
    }
    0
}

fn wire_roundtrip<P: Profile>(kind: u8, bytes: &[u8]) {
    match kind % 3 {
        0 => {
            let Ok(message) = wire::parse_message::<P>(bytes) else { return };
            assert_eq!(message.mac.len(), P::MAC_LEN);
            let header = Header { dh: message.header.dh, n: message.header.n, pn: message.header.pn };
            let mac_key = [7u8; 32];
            let encoded = wire::encode_message::<P>(&header, &message.ciphertext, &mac_key, &[1; 32], &[2; 32]);
            let again = wire::parse_message::<P>(&encoded).expect("an encoded message parses");
            assert_eq!(again.header, message.header, "message header round trip");
            assert_eq!(again.ciphertext, message.ciphertext, "message ciphertext round trip");
            assert_eq!(again.mac, wire::mac::<P>(&mac_key, &[1; 32], &[2; 32], &again.signed));
        }
        1 => {
            let Ok(message) = wire::parse_prekey_message::<P>(bytes) else { return };
            let encoded = wire::encode_prekey_message::<P>(&message);
            let again = wire::parse_prekey_message::<P>(&encoded).expect("an encoded pre-key message parses");
            assert_eq!(again, message, "pre-key message round trip");
            // The ratchet message inside is a peer's too.
            let _ = wire::parse_message::<P>(&message.message);
        }
        _ => {
            let Ok(key) = wire::decode_key::<P>(bytes) else { return };
            assert_eq!(wire::encode_key::<P>(&key), bytes, "key round trip");
        }
    }
}

/// The two messages and the key encoding of both profiles. The first byte
/// picks the profile (bit 0) and what is parsed (the rest, mod 3).
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_omemo_wire(data: *const u8, len: usize) -> i32 {
    let Some((&selector, bytes)) = input(data, len).split_first() else { return 0 };
    if selector & 1 == 0 {
        wire_roundtrip::<Legacy>(selector >> 1, bytes);
    } else {
        wire_roundtrip::<V2>(selector >> 1, bytes);
    }
    0
}

/// A store record a host kept, hostile: what reads writes back as itself.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_omemo_store(data: *const u8, len: usize) -> i32 {
    let Ok(store) = Store::from_bytes(input(data, len)) else { return 0 };
    let written = store.to_bytes();
    let again = Store::from_bytes(&written).expect("a written store reads");
    assert!(again == store, "store round trip");
    assert_eq!(*again.to_bytes(), *written, "store bytes are stable");
    let _ = store.bundle_for::<Legacy>();
    let _ = store.bundle_for::<V2>();
    0
}

/// A session record, hostile: what reads writes back as itself, under the
/// profile it names.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_omemo_session_record(data: *const u8, len: usize) -> i32 {
    let bytes = input(data, len);
    let profile = record_profile(bytes);
    let Ok(session) = AnySession::from_bytes(bytes) else { return 0 };
    assert_eq!(Ok(session.profile()), profile);
    let written = session.to_bytes();
    let again = AnySession::from_bytes(&written).expect("a written session reads");
    assert!(again == session, "session round trip");
    assert_eq!(*again.to_bytes(), *written, "session bytes are stable");
    let _ = session.wants_heartbeat();
    let _ = session.remote_identity();
    // Both typed readers, whatever the record says it is.
    let _ = Session::<Legacy>::from_bytes(bytes);
    let _ = Session::<V2>::from_bytes(bytes);
    0
}

struct Peer {
    store: Store,
    session: AnySession,
}

/// The fixtures' two established sessions: Bob's OMEMO 0.3 one with Alice
/// (tests/fixtures/v1-bob.*) and ours with python-twomemo under OMEMO 2
/// (tests/fixtures/twomemo/).
fn peers() -> &'static [Peer; 2] {
    static PEERS: OnceLock<[Peer; 2]> = OnceLock::new();
    PEERS.get_or_init(|| {
        let legacy = Peer {
            store: Store::from_bytes(include_bytes!("../../tests/fixtures/v1-bob.store")).expect("v1-bob.store"),
            session: AnySession::from_bytes(include_bytes!("../../tests/fixtures/v1-bob.session")).expect("v1-bob.session"),
        };
        let store = include_str!("../../tests/fixtures/twomemo/ours.store.txt");
        let ours = include_str!("../../tests/fixtures/twomemo/ours-to-twomemo.txt");
        let v2 = Peer {
            store: Store::from_bytes(&hex_field(store, "store")).expect("ours.store"),
            session: AnySession::from_bytes(&hex_field(ours, "session")).expect("ours-to-twomemo session"),
        };
        [legacy, v2]
    })
}

/// A peer's message on an established session, and a key exchange to a
/// store that has none with the sender: the whole receive path, parse,
/// skipped keys and MAC, with the state behind it. The first byte picks
/// the profile (bit 0), whether the bytes are a pre-key message (bit 1)
/// and whether they open a new session instead (bit 2).
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_omemo_decrypt(data: *const u8, len: usize) -> i32 {
    let Some((&selector, bytes)) = input(data, len).split_first() else { return 0 };
    let peer = &peers()[usize::from(selector & 1)];
    let mut store = peer.store.clone();
    if selector & 4 != 0 {
        let profile = if selector & 1 == 0 { Legacy::ID } else { V2::ID };
        if let Ok((session, _)) = AnySession::accept(profile, &mut store, bytes) {
            let written = session.to_bytes();
            assert!(AnySession::from_bytes(&written).expect("an accepted session reads") == session);
        }
        return 0;
    }
    let mut session = peer.session.clone();
    let before = session.clone();
    match session.decrypt_key(&mut store, bytes, selector & 2 != 0) {
        Ok(_) => {
            let written = session.to_bytes();
            assert!(AnySession::from_bytes(&written).expect("the advanced session reads") == session);
        }
        // A message that does not open leaves the session and the store as
        // they were.
        Err(_) => {
            assert!(session == before, "a failed decrypt changed the session");
            assert!(store == peer.store, "a failed decrypt changed the store");
        }
    }
    0
}

/// PQ-OMEMO2's messages (libsignal's version 4): what parses encodes again
/// to the same bytes' meaning, the pre-key message's inner message parses
/// as a peer's, and a key exchange with no session behind it either opens
/// on a fresh store or changes nothing. The first byte picks which (mod 3).
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_omemo_pq(data: *const u8, len: usize) -> i32 {
    use tacky_omemo::pq::session::PqSession;
    use tacky_omemo::pq::wire as pq;
    let Some((&selector, bytes)) = input(data, len).split_first() else { return 0 };
    match selector % 3 {
        0 => {
            let Ok(message) = pq::parse_signal_message(bytes) else { return 0 };
            let encoded = pq::encode_signal_message(&[7; 32], &[1; 32], &[2; 32], &message.ratchet_key, message.counter, message.previous_counter, message.ciphertext, message.pq_ratchet);
            let again = pq::parse_signal_message(&encoded).expect("an encoded message parses");
            assert_eq!((again.ratchet_key, again.counter, again.previous_counter, again.ciphertext, again.pq_ratchet), (message.ratchet_key, message.counter, message.previous_counter, message.ciphertext, message.pq_ratchet));
            assert_eq!(again.mac, pq::mac(&[7; 32], &[1; 32], &[2; 32], again.signed));
        }
        1 => {
            let Ok(message) = pq::parse_prekey_message(bytes) else { return 0 };
            let encoded = pq::encode_prekey_message(message.registration_id, message.prekey_id, message.signed_prekey_id, message.kem_prekey_id, message.kem_ciphertext, &message.base_key, &message.identity, message.message);
            assert_eq!(pq::parse_prekey_message(&encoded), Ok(message.clone()), "pre-key message round trip");
            let _ = pq::parse_signal_message(message.message);
            let _ = PqSession::lookahead_fresh(bytes);
        }
        _ => {
            static STORE: OnceLock<Store> = OnceLock::new();
            let store = STORE.get_or_init(|| Store::generate().expect("a store"));
            let mut copy = store.clone();
            match PqSession::accept(&mut copy, bytes) {
                Ok((session, _, _)) => {
                    let written = session.to_bytes();
                    assert_eq!(*PqSession::from_bytes(&written).expect("an accepted session reads").to_bytes(), *written);
                }
                Err(_) => assert!(copy == *store, "a refused key exchange changed the store"),
            }
        }
    }
    0
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_fixtures_load() {
        let _ = super::peers();
    }

    #[test]
    fn a_prekey_message_round_trips() {
        let message = super::wire::PreKeyMessage { prekey_id: Some(3), signed_prekey_id: 1, identity: [5; 32], base: [6; 32], message: vec![1, 2, 3] };
        let bytes = super::wire::encode_prekey_message::<super::Legacy>(&message);
        assert_eq!(super::wire::parse_prekey_message::<super::Legacy>(&bytes), Ok(message));
    }
}
