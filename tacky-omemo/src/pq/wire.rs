//! libsignal's messages at protocol version 4, as PQ-OMEMO2 carries them in
//! `<key>` (§4.4.3): the `SignalMessage` (a version byte, the protobuf with
//! its `pq_ratchet` field, an 8-byte MAC) and the `PreKeySignalMessage`
//! around one (a version byte, the protobuf with the KEM pre-key id and
//! ciphertext). Fields are written in tag order and as libsignal's prost
//! writes them (proto2 `optional`: present whenever set, zero included), so
//! the bytes are libsignal's own.
//!
//! Only version 4 is this profile's: a message of version 3 (X3DH alone) is
//! [`Error::Encoding`], as are 5 and above, which libsignal does not know.

use tacky_crypto::hash::{self, Hash};

use super::{KEM_CIPHERTEXT_LEN, KEM_TAG, deserialize_key, serialize_key};
use crate::protobuf::{self, Writer};
use crate::{Error, Key};

/// The protocol version: libsignal's `CIPHERTEXT_MESSAGE_CURRENT_VERSION`.
pub const VERSION: u8 = 4;

/// The version byte: the message's version in the high nibble, the
/// sender's current version in the low one.
pub const VERSION_BYTE: u8 = (VERSION << 4) | VERSION;

/// How many bytes of the HMAC-SHA256 a `SignalMessage` carries.
pub const MAC_LEN: usize = 8;

/// A `SignalMessage`, read: what the ratchet needs and the bytes its MAC
/// covers.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SignalMessage<'a> {
    /// The sender's current ratchet key.
    pub ratchet_key: Key,
    /// The message's number in its chain.
    pub counter: u32,
    /// The length of the sender's previous chain.
    pub previous_counter: u32,
    /// The AES-256-CBC ciphertext of the wrapped key.
    pub ciphertext: &'a [u8],
    /// The SPQR message, empty when the sender had none.
    pub pq_ratchet: &'a [u8],
    /// Whether the message carries libsignal's sealed-sender `addresses`
    /// (field 6), which only Signal's service ids fill: an OMEMO peer never
    /// sends it, and libsignal fails such a message's MAC check against
    /// any XMPP address, so it is refused there too.
    pub addresses: bool,
    /// The version byte and the protobuf: what the MAC is over.
    pub signed: &'a [u8],
    /// The MAC.
    pub mac: [u8; MAC_LEN],
}

/// A `PreKeySignalMessage`, read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PreKeySignalMessage<'a> {
    /// The sender's registration id (monocles: its device id).
    pub registration_id: u32,
    /// The one-time EC pre-key it used, if any.
    pub prekey_id: Option<u32>,
    /// The EC signed pre-key it used.
    pub signed_prekey_id: u32,
    /// The KEM pre-key it encapsulated to: a one-time one, or the KEM
    /// signed pre-key (the last resort).
    pub kem_prekey_id: u32,
    /// The KEM ciphertext, tag 0x0A and 1568 bytes.
    pub kem_ciphertext: &'a [u8],
    /// The sender's base key (the PQXDH ephemeral).
    pub base_key: Key,
    /// The sender's identity.
    pub identity: Key,
    /// The `SignalMessage` inside, as bytes.
    pub message: &'a [u8],
}

/// The MAC of a `SignalMessage`: HMAC-SHA256 under `mac_key` over the
/// sender's and the receiver's identity (each `0x05 ‖ key`) and the
/// message, cut to [`MAC_LEN`] bytes.
pub fn mac(mac_key: &[u8; 32], sender_identity: &Key, receiver_identity: &Key, signed: &[u8]) -> [u8; MAC_LEN] {
    let mut hmac = hash::Hmac::new(Hash::Sha256, mac_key);
    hmac.update(&serialize_key(sender_identity));
    hmac.update(&serialize_key(receiver_identity));
    hmac.update(signed);
    hmac.finish()[..MAC_LEN].try_into().expect("HMAC-SHA256 is 32 bytes")
}

/// A `SignalMessage` as libsignal writes it, MAC appended.
#[allow(clippy::too_many_arguments)]
pub fn encode_signal_message(
    mac_key: &[u8; 32],
    sender_identity: &Key,
    receiver_identity: &Key,
    ratchet_key: &Key,
    counter: u32,
    previous_counter: u32,
    ciphertext: &[u8],
    pq_ratchet: &[u8],
) -> Vec<u8> {
    let mut writer = Writer::with_capacity(1 + 48 + ciphertext.len() + pq_ratchet.len() + 16 + MAC_LEN);
    writer.raw(&[VERSION_BYTE]);
    writer.bytes(1, &serialize_key(ratchet_key)).uint(2, counter.into()).uint(3, previous_counter.into()).bytes(4, ciphertext);
    if !pq_ratchet.is_empty() {
        writer.bytes(5, pq_ratchet);
    }
    let mut bytes = writer.finish();
    let mac = mac(mac_key, sender_identity, receiver_identity, &bytes);
    bytes.extend_from_slice(&mac);
    bytes
}

/// [`Error::Encoding`] unless `byte` is a version byte of version 4.
fn check_version(byte: Option<&u8>) -> Result<(), Error> {
    match byte {
        Some(byte) if byte >> 4 == VERSION => Ok(()),
        _ => Err(Error::Encoding),
    }
}

/// A protobuf `uint32`: present, and within 32 bits.
fn required_u32(fields: &[(u32, protobuf::Value)], number: u32) -> Result<u32, Error> {
    optional_u32(fields, number)?.ok_or(Error::Encoding)
}

/// A protobuf `optional uint32`.
fn optional_u32(fields: &[(u32, protobuf::Value)], number: u32) -> Result<Option<u32>, Error> {
    protobuf::uint(fields, number)?.map(|value| u32::try_from(value).or(Err(Error::Encoding))).transpose()
}

/// A key field libsignal serialised.
fn required_key(fields: &[(u32, protobuf::Value)], number: u32) -> Result<Key, Error> {
    deserialize_key(protobuf::bytes(fields, number)?.ok_or(Error::Encoding)?)
}

/// Read a `SignalMessage`: [`Error::Encoding`] for another version, a
/// message too short for its MAC, a protobuf that does not parse, a missing
/// ratchet key, counter or ciphertext.
pub fn parse_signal_message(bytes: &[u8]) -> Result<SignalMessage<'_>, Error> {
    if bytes.len() < 1 + MAC_LEN {
        return Err(Error::Encoding);
    }
    check_version(bytes.first())?;
    let (signed, mac) = bytes.split_at(bytes.len() - MAC_LEN);
    let fields = protobuf::fields(&signed[1..])?;
    Ok(SignalMessage {
        ratchet_key: required_key(&fields, 1)?,
        counter: required_u32(&fields, 2)?,
        previous_counter: optional_u32(&fields, 3)?.unwrap_or(0),
        ciphertext: protobuf::bytes(&fields, 4)?.ok_or(Error::Encoding)?,
        pq_ratchet: protobuf::bytes(&fields, 5)?.unwrap_or(&[]),
        addresses: protobuf::bytes(&fields, 6)?.is_some(),
        signed,
        mac: mac.try_into().expect("split at MAC_LEN"),
    })
}

/// A `PreKeySignalMessage` as libsignal writes it around `message`.
#[allow(clippy::too_many_arguments)]
pub fn encode_prekey_message(
    registration_id: u32,
    prekey_id: Option<u32>,
    signed_prekey_id: u32,
    kem_prekey_id: u32,
    kem_ciphertext: &[u8],
    base_key: &Key,
    identity: &Key,
    message: &[u8],
) -> Vec<u8> {
    let mut writer = Writer::with_capacity(1 + 100 + kem_ciphertext.len() + message.len() + 30);
    writer.raw(&[VERSION_BYTE]);
    if let Some(id) = prekey_id {
        writer.uint(1, id.into());
    }
    writer
        .bytes(2, &serialize_key(base_key))
        .bytes(3, &serialize_key(identity))
        .bytes(4, message)
        .uint(5, registration_id.into())
        .uint(6, signed_prekey_id.into())
        .uint(7, kem_prekey_id.into())
        .bytes(8, kem_ciphertext);
    writer.finish()
}

/// Read a `PreKeySignalMessage`: [`Error::Encoding`] for another version
/// (version 3, X3DH without a KEM, among them), a missing base key,
/// identity, message or signed pre-key id, a KEM pre-key id without its
/// ciphertext or the other way round, none of them (version 4 requires
/// them), or a ciphertext that is not ML-KEM-1024's.
pub fn parse_prekey_message(bytes: &[u8]) -> Result<PreKeySignalMessage<'_>, Error> {
    check_version(bytes.first())?;
    let fields = protobuf::fields(&bytes[1..])?;
    let kem_ciphertext = protobuf::bytes(&fields, 8)?.ok_or(Error::Encoding)?;
    if kem_ciphertext.len() != KEM_CIPHERTEXT_LEN || kem_ciphertext[0] != KEM_TAG {
        return Err(Error::Encoding);
    }
    Ok(PreKeySignalMessage {
        registration_id: optional_u32(&fields, 5)?.unwrap_or(0),
        prekey_id: optional_u32(&fields, 1)?,
        signed_prekey_id: signed_prekey_id(protobuf::uint(&fields, 6)?.ok_or(Error::Encoding)?)?,
        kem_prekey_id: required_u32(&fields, 7)?,
        kem_ciphertext,
        base_key: required_key(&fields, 2)?,
        identity: required_key(&fields, 3)?,
        message: protobuf::bytes(&fields, 4)?.ok_or(Error::Encoding)?,
    })
}

/// The signed pre-key id of a pre-key message: a `uint32`, read as
/// libsignal reads it.
fn signed_prekey_id(value: u64) -> Result<u32, Error> {
    u32::try_from(value).or(Err(Error::Encoding))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ciphertext() -> Vec<u8> {
        let mut ct = vec![3; KEM_CIPHERTEXT_LEN];
        ct[0] = KEM_TAG;
        ct
    }

    #[test]
    fn a_signal_message_round_trips_and_its_mac_binds_both_identities() {
        let key = [9; 32];
        let bytes = encode_signal_message(&key, &[1; 32], &[2; 32], &[3; 32], 7, 5, b"ciphertext", b"spqr");
        assert_eq!(bytes[0], 0x44);
        let message = parse_signal_message(&bytes).unwrap();
        assert_eq!((message.ratchet_key, message.counter, message.previous_counter), ([3; 32], 7, 5));
        assert_eq!((message.ciphertext, message.pq_ratchet, message.addresses), (&b"ciphertext"[..], &b"spqr"[..], false));
        assert_eq!(mac(&key, &[1; 32], &[2; 32], message.signed), message.mac);
        assert_ne!(mac(&key, &[2; 32], &[1; 32], message.signed), message.mac, "the sender's first");
        // Counters of zero are written, as prost writes a proto2 optional;
        // an empty SPQR message is left out.
        let bytes = encode_signal_message(&key, &[1; 32], &[2; 32], &[3; 32], 0, 0, b"c", b"");
        let fields = protobuf::fields(&bytes[1..bytes.len() - MAC_LEN]).unwrap();
        assert_eq!(fields.iter().map(|(n, _)| *n).collect::<Vec<_>>(), [1, 2, 3, 4]);
        assert_eq!(parse_signal_message(&bytes).unwrap().pq_ratchet, b"");
    }

    #[test]
    fn a_signal_message_of_another_shape_is_refused() {
        let good = encode_signal_message(&[9; 32], &[1; 32], &[2; 32], &[3; 32], 7, 5, b"c", b"");
        let mut v3 = good.clone();
        v3[0] = 0x33;
        assert_eq!(parse_signal_message(&v3), Err(Error::Encoding));
        let mut v5 = good.clone();
        v5[0] = 0x54;
        assert_eq!(parse_signal_message(&v5), Err(Error::Encoding));
        assert_eq!(parse_signal_message(&good[..8]), Err(Error::Encoding));
        let message = |build: &dyn Fn(&mut Writer)| {
            let mut writer = Writer::new();
            writer.raw(&[VERSION_BYTE]);
            build(&mut writer);
            let mut bytes = writer.finish();
            bytes.extend_from_slice(&[0; MAC_LEN]);
            parse_signal_message(&bytes).map(|message| message.addresses)
        };
        let key = serialize_key(&[3; 32]);
        assert!(message(&|w| _ = w.bytes(1, &key).uint(2, 1).bytes(4, b"c")).is_ok(), "no previous counter: 0");
        assert_eq!(message(&|w| _ = w.uint(2, 1).bytes(4, b"c")), Err(Error::Encoding), "no ratchet key");
        assert_eq!(message(&|w| _ = w.bytes(1, &key[1..]).uint(2, 1).bytes(4, b"c")), Err(Error::Encoding), "a key without 0x05");
        assert_eq!(message(&|w| _ = w.bytes(1, &key).bytes(4, b"c")), Err(Error::Encoding), "no counter");
        assert_eq!(message(&|w| _ = w.bytes(1, &key).uint(2, 1 << 32).bytes(4, b"c")), Err(Error::Encoding), "a counter past 32 bits");
        assert_eq!(message(&|w| _ = w.bytes(1, &key).uint(2, 1)), Err(Error::Encoding), "no ciphertext");
        assert!(message(&|w| _ = w.bytes(1, &key).uint(2, 1).bytes(4, b"c").bytes(6, b"addr")).unwrap());
        assert_eq!(message(&|w| _ = w.bytes(1, &key).uint(2, 1).uint(3, 1 << 33).bytes(4, b"c")), Err(Error::Encoding));
    }

    #[test]
    fn a_prekey_message_round_trips_in_tag_order() {
        let ct = ciphertext();
        let bytes = encode_prekey_message(1234, Some(77), 5, 300, &ct, &[4; 32], &[6; 32], b"inner");
        assert_eq!(bytes[0], 0x44);
        let fields = protobuf::fields(&bytes[1..]).unwrap();
        assert_eq!(fields.iter().map(|(n, _)| *n).collect::<Vec<_>>(), [1, 2, 3, 4, 5, 6, 7, 8]);
        let message = parse_prekey_message(&bytes).unwrap();
        assert_eq!(message, PreKeySignalMessage {
            registration_id: 1234,
            prekey_id: Some(77),
            signed_prekey_id: 5,
            kem_prekey_id: 300,
            kem_ciphertext: &ct,
            base_key: [4; 32],
            identity: [6; 32],
            message: b"inner",
        });
        let without = encode_prekey_message(0, None, u32::MAX, 1, &ct, &[4; 32], &[6; 32], b"inner");
        let message = parse_prekey_message(&without).unwrap();
        assert_eq!((message.prekey_id, message.signed_prekey_id, message.registration_id), (None, u32::MAX, 0));
    }

    #[test]
    fn a_prekey_message_without_its_kem_part_is_refused() {
        let ct = ciphertext();
        let message = |build: &dyn Fn(&mut Writer)| {
            let mut writer = Writer::new();
            writer.raw(&[VERSION_BYTE]);
            build(&mut writer);
            parse_prekey_message(&writer.finish()).map(|_| ())
        };
        let base = serialize_key(&[4; 32]);
        let whole = |w: &mut Writer| _ = w.bytes(2, &base).bytes(3, &base).bytes(4, b"m").uint(6, 1).uint(7, 2).bytes(8, &ct);
        assert!(message(&whole).is_ok());
        assert_eq!(message(&|w| _ = w.bytes(2, &base).bytes(3, &base).bytes(4, b"m").uint(6, 1).uint(7, 2)), Err(Error::Encoding), "no ciphertext");
        assert_eq!(message(&|w| _ = w.bytes(2, &base).bytes(3, &base).bytes(4, b"m").uint(6, 1).bytes(8, &ct)), Err(Error::Encoding), "no KEM id");
        assert_eq!(message(&|w| _ = w.bytes(2, &base).bytes(3, &base).bytes(4, b"m").uint(6, 1)), Err(Error::Encoding), "X3DH alone");
        let mut kyber = ct.clone();
        kyber[0] = 0x08;
        assert_eq!(message(&|w| _ = w.bytes(2, &base).bytes(3, &base).bytes(4, b"m").uint(6, 1).uint(7, 2).bytes(8, &kyber)), Err(Error::Encoding), "Round-3 Kyber");
        assert_eq!(message(&|w| _ = w.bytes(2, &base).bytes(3, &base).bytes(4, b"m").uint(6, 1).uint(7, 2).bytes(8, &ct[1..])), Err(Error::Encoding));
        assert_eq!(message(&|w| _ = w.bytes(3, &base).bytes(4, b"m").uint(6, 1).uint(7, 2).bytes(8, &ct)), Err(Error::Encoding), "no base key");
        assert_eq!(message(&|w| _ = w.bytes(2, &base).bytes(4, b"m").uint(6, 1).uint(7, 2).bytes(8, &ct)), Err(Error::Encoding), "no identity");
        assert_eq!(message(&|w| _ = w.bytes(2, &base).bytes(3, &base).uint(6, 1).uint(7, 2).bytes(8, &ct)), Err(Error::Encoding), "no message");
        assert_eq!(message(&|w| _ = w.bytes(2, &base).bytes(3, &base).bytes(4, b"m").uint(7, 2).bytes(8, &ct)), Err(Error::Encoding), "no signed pre-key");
        assert_eq!(message(&|w| _ = w.bytes(2, &base).bytes(3, &base).bytes(4, b"m").uint(6, 1 << 32).uint(7, 2).bytes(8, &ct)), Err(Error::Encoding));
        let mut v3 = Writer::new();
        v3.raw(&[0x33]);
        whole(&mut v3);
        assert_eq!(parse_prekey_message(&v3.finish()), Err(Error::Encoding), "version 3");
        assert_eq!(parse_prekey_message(&[]), Err(Error::Encoding));
    }
}
