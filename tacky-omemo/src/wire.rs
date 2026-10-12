//! The two messages on the wire (XEP-0384 §4, libsignal's
//! WhisperTextProtocol for OMEMO 0.3, XEP-0384's own schema for OMEMO 2):
//! the ratchet message and the pre-key message that carries the first one,
//! with the profile's version byte, key encoding and MAC around them. OMEMO
//! 0.3 appends the MAC to the message; OMEMO 2 wraps the `OMEMOMessage` and
//! its MAC in an `OMEMOAuthenticatedMessage` (1 the MAC, 2 the message),
//! and its `OMEMOKeyExchange` carries that whole.

use tacky_crypto::hash::{Hash, Hmac};

use crate::protobuf::{self, Value, Writer};
use crate::{Error, Key, Profile};

/// The protobuf field numbers of the two messages, which the two profiles
/// assign differently (OMEMO 0.3 inherited libsignal's, OMEMO 2 renumbered).
#[derive(Debug, Clone, Copy)]
pub struct Fields {
    /// The sender's current ratchet public key.
    pub message_dh: u32,
    /// The message number in the sending chain.
    pub message_n: u32,
    /// The length of the previous sending chain.
    pub message_pn: u32,
    /// The wrapped key material.
    pub message_ciphertext: u32,
    /// OMEMO 0.3's registration id, sent and ignored; OMEMO 2 has none.
    pub prekey_registration: Option<u32>,
    /// The one-time pre-key used, if one was.
    pub prekey_id: u32,
    /// The signed pre-key used.
    pub signed_prekey_id: u32,
    /// The sender's identity key.
    pub prekey_identity: u32,
    /// The sender's ephemeral (base) key.
    pub prekey_base: u32,
    /// The ratchet message inside, whole.
    pub prekey_message: u32,
}

/// The header of a ratchet message: what the receiver needs before it has
/// the message key.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Header {
    /// The sender's current ratchet public key.
    pub dh: Key,
    /// The message number in the sending chain.
    pub n: u32,
    /// The length of the previous sending chain.
    pub pn: u32,
}

/// A ratchet message, parsed: the header and the wrapped key material,
/// with the bytes the MAC covers and the MAC itself kept for the check,
/// which needs a key the header is used to derive.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Message {
    /// The header.
    pub header: Header,
    /// The key material, encrypted under the message key.
    pub ciphertext: Vec<u8>,
    /// What the MAC covers after the identity keys: for OMEMO 0.3
    /// everything before the MAC (the version byte and the protobuf), for
    /// OMEMO 2 the `OMEMOMessage` inside the authenticated message.
    pub signed: Vec<u8>,
    /// The MAC's `MAC_LEN` bytes.
    pub mac: Vec<u8>,
}

/// A pre-key message: the X3DH half the first message of a session
/// carries, around a [`Message`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PreKeyMessage {
    /// The receiver's one-time pre-key the sender used, if any.
    pub prekey_id: Option<u32>,
    /// The receiver's signed pre-key the sender used.
    pub signed_prekey_id: u32,
    /// The sender's identity public key.
    pub identity: Key,
    /// The sender's ephemeral (base) public key.
    pub base: Key,
    /// The ratchet message, as [`encode_message`] produced it.
    pub message: Vec<u8>,
}

/// A public key as the profile puts it on the wire and into the MAC:
/// 33 bytes behind 0x05 for OMEMO 0.3, the 32 bytes alone for OMEMO 2.
pub fn encode_key<P: Profile>(key: &Key) -> Vec<u8> {
    P::KEY_PREFIX.into_iter().chain(key.iter().copied()).collect()
}

/// The inverse of [`encode_key`]; a wrong length or prefix is
/// [`Error::Encoding`].
pub fn decode_key<P: Profile>(bytes: &[u8]) -> Result<Key, Error> {
    strip(P::KEY_PREFIX, bytes)?.try_into().map_err(|_| Error::Encoding)
}

/// The MAC a message carries: HMAC-SHA256 under `mac_key` over the two
/// encoded identity keys in the order given (the sender's first for OMEMO
/// 0.3, the initiator's for OMEMO 2: the session orders them) and then
/// `signed`, truncated to the profile's `MAC_LEN`.
pub fn mac<P: Profile>(mac_key: &Key, sender: &Key, receiver: &Key, signed: &[u8]) -> Vec<u8> {
    let mut hmac = Hmac::new(Hash::Sha256, mac_key);
    hmac.update(&encode_key::<P>(sender));
    hmac.update(&encode_key::<P>(receiver));
    hmac.update(signed);
    let mut tag = hmac.finish();
    tag.truncate(P::MAC_LEN);
    tag
}

/// A ratchet message's bytes: the version byte, the protobuf of `header`
/// and `ciphertext`, and the MAC over them under `mac_key` between the
/// `sender`'s and `receiver`'s identity keys; for OMEMO 2 the protobuf and
/// its MAC in an `OMEMOAuthenticatedMessage`. The fields are written in the
/// order of their numbers, as libsignal and picomemo write them.
pub fn encode_message<P: Profile>(header: &Header, ciphertext: &[u8], mac_key: &Key, sender: &Key, receiver: &Key) -> Vec<u8> {
    let f = P::FIELDS;
    let dh = encode_key::<P>(&header.dh);
    let mut fields = [
        (f.message_dh, Value::Bytes(&dh)),
        (f.message_n, Value::Varint(header.n.into())),
        (f.message_pn, Value::Varint(header.pn.into())),
        (f.message_ciphertext, Value::Bytes(ciphertext)),
    ];
    fields.sort_by_key(|(number, _)| *number);
    let mut writer = Writer::new();
    for (number, value) in fields {
        match value {
            Value::Varint(value) => writer.uint(number, value),
            Value::Bytes(data) => writer.bytes(number, data),
        };
    }
    let mut bytes = versioned::<P>(writer);
    let tag = mac::<P>(mac_key, sender, receiver, &bytes);
    if P::AUTHENTICATED {
        let mut outer = Writer::new();
        outer.bytes(1, &tag).bytes(2, &bytes);
        return outer.finish();
    }
    bytes.extend(tag);
    bytes
}

/// A ratchet message parsed, the MAC not yet checked (the session checks
/// it with [`mac`] once it has the key). A wrong version byte, a missing
/// field, a key of the wrong length, fewer bytes than a MAC or (OMEMO 2) a
/// MAC of another length is [`Error::Encoding`]; but `pn` may be missing
/// and is then 0, as libsignal's parser has it (`previousCounter` is the
/// one optional field, and a writer that leaves out zero values leaves it
/// out).
pub fn parse_message<P: Profile>(bytes: &[u8]) -> Result<Message, Error> {
    let f = P::FIELDS;
    let (signed, mac) = if P::AUTHENTICATED {
        let outer = protobuf::fields(bytes)?;
        let mac = required(protobuf::bytes(&outer, 1))?;
        if mac.len() != P::MAC_LEN {
            return Err(Error::Encoding);
        }
        (required(protobuf::bytes(&outer, 2))?, mac)
    } else {
        let signed_len = bytes.len().checked_sub(P::MAC_LEN).ok_or(Error::Encoding)?;
        bytes.split_at(signed_len)
    };
    let fields = protobuf::fields(strip_version::<P>(signed)?)?;
    Ok(Message {
        header: Header {
            dh: decode_key::<P>(required(protobuf::bytes(&fields, f.message_dh))?)?,
            n: required(uint32(&fields, f.message_n))?,
            pn: uint32(&fields, f.message_pn)?.unwrap_or(0),
        },
        ciphertext: required(protobuf::bytes(&fields, f.message_ciphertext))?.to_vec(),
        signed: signed.to_vec(),
        mac: mac.to_vec(),
    })
}

/// A pre-key message's bytes: the version byte and the protobuf. The
/// registration id, where the profile has one, is written as 0 and
/// ignored on reading, as every OMEMO client does.
pub fn encode_prekey_message<P: Profile>(message: &PreKeyMessage) -> Vec<u8> {
    let f = P::FIELDS;
    let mut writer = Writer::new();
    if let Some(registration) = f.prekey_registration {
        writer.uint(registration, 0);
    }
    if let Some(id) = message.prekey_id {
        writer.uint(f.prekey_id, id.into());
    }
    writer
        .uint(f.signed_prekey_id, message.signed_prekey_id.into())
        .bytes(f.prekey_identity, &encode_key::<P>(&message.identity))
        .bytes(f.prekey_base, &encode_key::<P>(&message.base))
        .bytes(f.prekey_message, &message.message);
    versioned::<P>(writer)
}

/// The inverse of [`encode_prekey_message`].
pub fn parse_prekey_message<P: Profile>(bytes: &[u8]) -> Result<PreKeyMessage, Error> {
    let f = P::FIELDS;
    let fields = protobuf::fields(strip_version::<P>(bytes)?)?;
    Ok(PreKeyMessage {
        // Optional under both profiles, though XEP-0384 declares OMEMO 2's
        // OMEMOKeyExchange.pk_id required (python-twomemo and libomemo-c
        // refuse one without): an OMEMO 2 exchange without it is taken as
        // an OMEMO 0.3 one from a bundle with no one-time pre-key left is,
        // the store noting its base key against replay.
        prekey_id: uint32(&fields, f.prekey_id)?,
        signed_prekey_id: required(uint32(&fields, f.signed_prekey_id))?,
        identity: decode_key::<P>(required(protobuf::bytes(&fields, f.prekey_identity))?)?,
        base: decode_key::<P>(required(protobuf::bytes(&fields, f.prekey_base))?)?,
        message: required(protobuf::bytes(&fields, f.prekey_message))?.to_vec(),
    })
}

/// `bytes` without its version byte, when the profile has one. libsignal
/// reads the message version from the high nibble and takes the low one,
/// the sender's current version, as it comes; here the high nibble must be
/// the profile's and the low one at least that, since a sender writing
/// version 3 runs version 3 or later: 0x34 is a version 3 message as 0x33
/// is, and 0x32, 0x43 or 0x23 is none. The MAC covers the byte as sent.
fn strip_version<P: Profile>(bytes: &[u8]) -> Result<&[u8], Error> {
    match P::VERSION {
        Some(version) => match bytes.split_first() {
            Some((&byte, rest)) if byte >> 4 == version >> 4 && byte & 0xf >= version & 0xf => Ok(rest),
            _ => Err(Error::Encoding),
        },
        None => Ok(bytes),
    }
}

/// The profile's version byte, if it has one, in front of `writer`'s
/// protobuf.
fn versioned<P: Profile>(writer: Writer) -> Vec<u8> {
    P::VERSION.into_iter().chain(writer.finish()).collect()
}

/// `bytes` without a leading `byte` (the profile's key prefix), which must
/// be there when the profile has one.
fn strip(byte: Option<u8>, bytes: &[u8]) -> Result<&[u8], Error> {
    match byte {
        Some(byte) => bytes.strip_prefix(&[byte]).ok_or(Error::Encoding),
        None => Ok(bytes),
    }
}

/// A field every message of its kind carries; its absence is a malformed
/// message, not a default.
fn required<T>(field: Result<Option<T>, Error>) -> Result<T, Error> {
    field?.ok_or(Error::Encoding)
}

/// A varint field declared `uint32`: a larger value is no message a client
/// wrote.
fn uint32(fields: &[(u32, Value<'_>)], number: u32) -> Result<Option<u32>, Error> {
    protobuf::uint(fields, number)?.map(|value| u32::try_from(value).map_err(|_| Error::Encoding)).transpose()
}

#[cfg(test)]
mod tests {
    use tacky_crypto::hash::hmac;

    use super::*;
    use crate::Legacy;

    const ALICE: &str = "c5116a6589a914d7da7b8ece727fb393a2f7fabd95ef6e26e5ffebe770cd985a";
    const BOB: &str = "a123b23184e4602169a2b4391f7ff9e0907972df1d03a94dbb3e62598a32931f";
    const DH: &str = "b7bc4d332869ae7ca1618795db1a93aed559967228de10d1817e2126d93a3c44";
    const BASE: &str = "8236fb5165e47939127386aa53607973761b56afb1e421c6fda3758e68acf6e9";
    const MAC_KEY: &str = "8177811a181458ec2a477da55c4d062144b4f3d1360d7d89c66b3c4227e7931d";
    const CIPHERTEXT: &str = "44ed55b3977044d2c0957b19d582166070a977983c679e107510c1e01c29fd8cb15011a506c708e74431ec5f298b787d";

    fn hex(text: &str) -> Vec<u8> {
        (0..text.len()).step_by(2).map(|i| u8::from_str_radix(&text[i..i + 2], 16).unwrap()).collect()
    }

    fn key(text: &str) -> Key {
        hex(text).try_into().unwrap()
    }

    /// OMEMO 2's numbering and sizes without its other differences: enough
    /// to run the generic paths a profile without a version byte or key
    /// prefix takes.
    #[derive(Clone, PartialEq, Eq)]
    struct Bare;

    impl Profile for Bare {
        const ID: u32 = 0xb0;
        const VERSION: Option<u8> = None;
        const KEY_PREFIX: Option<u8> = None;
        const MAC_LEN: usize = 16;
        const AUTHENTICATED: bool = false;
        const AD_INITIATOR_FIRST: bool = false;
        const INFO_X3DH: &'static [u8] = b"";
        const INFO_ROOT: &'static [u8] = b"";
        const INFO_MESSAGE: &'static [u8] = b"";
        const FIELDS: Fields = Fields {
            message_dh: 3,
            message_n: 1,
            message_pn: 2,
            message_ciphertext: 4,
            prekey_registration: None,
            prekey_id: 1,
            signed_prekey_id: 2,
            prekey_identity: 3,
            prekey_base: 4,
            prekey_message: 5,
        };

        fn identity_key(identity: &crate::KeyPair) -> Key {
            identity.public
        }

        fn agreement_key(identity: &Key) -> Result<Key, Error> {
            Ok(*identity)
        }

        fn sign(_: &Key, _: &[u8], _: &[u8; 64]) -> crate::Signature {
            [0; 64]
        }

        fn verify(_: &Key, _: &[u8], _: &crate::Signature) -> Result<(), Error> {
            Ok(())
        }
    }

    /// Alice's SignalMessage to Bob with n 1 and pn 0, assembled by hand
    /// from WhisperTextProtocol.proto, and its MAC from the formula.
    fn signal_message() -> Vec<u8> {
        let mut bytes = hex(&format!("33 0a21 05{DH} 1001 1800 2230 {CIPHERTEXT}").replace(' ', ""));
        let input = hex(&format!("05{ALICE}05{BOB}"));
        let tag = hmac(Hash::Sha256, &hex(MAC_KEY), &[input, bytes.clone()].concat());
        bytes.extend(&tag[..8]);
        bytes
    }

    /// Alice's PreKeySignalMessage around it: registration id 0, pre-key
    /// 7, signed pre-key 300, her identity key and base key, the message
    /// (98 bytes).
    fn prekey_signal_message() -> Vec<u8> {
        let head = format!("33 2800 0807 30ac02 1a21 05{ALICE} 1221 05{BASE} 2262").replace(' ', "");
        [hex(&head), signal_message()].concat()
    }

    #[test]
    fn keys_carry_the_profile_prefix() {
        assert_eq!(encode_key::<Legacy>(&key(DH)), hex(&format!("05{DH}")));
        assert_eq!(decode_key::<Legacy>(&hex(&format!("05{DH}"))), Ok(key(DH)));
        assert_eq!(decode_key::<Legacy>(&hex(DH)), Err(Error::Encoding));
        assert_eq!(decode_key::<Legacy>(&hex(&format!("06{DH}"))), Err(Error::Encoding));
        assert_eq!(encode_key::<Bare>(&key(DH)), hex(DH));
        assert_eq!(decode_key::<Bare>(&hex(DH)), Ok(key(DH)));
        assert_eq!(decode_key::<Bare>(&hex(&format!("05{DH}"))), Err(Error::Encoding));
    }

    #[test]
    fn a_signal_message_parses_and_encodes_to_the_same_bytes() {
        let bytes = signal_message();
        let message = parse_message::<Legacy>(&bytes).unwrap();
        assert_eq!(message.header, Header { dh: key(DH), n: 1, pn: 0 });
        assert_eq!(message.ciphertext, hex(CIPHERTEXT));
        assert_eq!(message.signed, bytes[..bytes.len() - 8]);
        assert_eq!(message.mac, bytes[bytes.len() - 8..]);
        assert_eq!(mac::<Legacy>(&key(MAC_KEY), &key(ALICE), &key(BOB), &message.signed), message.mac);
        let encoded = encode_message::<Legacy>(&message.header, &message.ciphertext, &key(MAC_KEY), &key(ALICE), &key(BOB));
        assert_eq!(encoded, bytes);
    }

    /// The receiver checks with the sender's identity first; the other
    /// order is a different MAC.
    #[test]
    fn the_mac_puts_the_sender_first() {
        let signed = &parse_message::<Legacy>(&signal_message()).unwrap().signed;
        let forward = mac::<Legacy>(&key(MAC_KEY), &key(ALICE), &key(BOB), signed);
        assert_ne!(mac::<Legacy>(&key(MAC_KEY), &key(BOB), &key(ALICE), signed), forward);
        assert_eq!(mac::<Bare>(&key(MAC_KEY), &key(ALICE), &key(BOB), signed).len(), 16);
    }

    #[test]
    fn a_prekey_signal_message_parses_and_encodes_to_the_same_bytes() {
        let bytes = prekey_signal_message();
        let message = parse_prekey_message::<Legacy>(&bytes).unwrap();
        assert_eq!(
            message,
            PreKeyMessage {
                prekey_id: Some(7),
                signed_prekey_id: 300,
                identity: key(ALICE),
                base: key(BASE),
                message: signal_message(),
            }
        );
        assert_eq!(encode_prekey_message::<Legacy>(&message), bytes);
    }

    /// Clients send their registration id; it is read past and sent back
    /// as 0.
    #[test]
    fn the_registration_id_is_ignored() {
        let mut bytes = prekey_signal_message();
        bytes.splice(1..3, hex("28b960"));
        let message = parse_prekey_message::<Legacy>(&bytes).unwrap();
        assert_eq!(encode_prekey_message::<Legacy>(&message), prekey_signal_message());
    }

    #[test]
    fn a_profile_without_version_or_prefix_round_trips() {
        let header = Header { dh: key(DH), n: 70000, pn: 3 };
        let bytes = encode_message::<Bare>(&header, &hex(CIPHERTEXT), &key(MAC_KEY), &key(ALICE), &key(BOB));
        assert_eq!(bytes[0], 0x08, "no version byte; field 1 (n) first, in the order of the numbers");
        let dh = [&[0x1a, 32], &hex(DH)[..]].concat();
        assert!(bytes.windows(34).any(|window| window == dh), "the key without its prefix");
        let message = parse_message::<Bare>(&bytes).unwrap();
        assert_eq!((message.header, message.mac.len()), (header, 16));

        // Its identity is the key itself, as OMEMO 0.3's; it signs nothing.
        let pair = crate::KeyPair::from_secret([1; 32]);
        assert_eq!((Bare::identity_key(&pair), Bare::agreement_key(&key(ALICE))), (pair.public, Ok(key(ALICE))));
        assert_eq!((Bare::sign(&pair.secret, b"", &[0; 64]), Bare::verify(&pair.public, b"", &[0; 64])), ([0; 64], Ok(())));
        let prekey = PreKeyMessage { prekey_id: None, signed_prekey_id: 1, identity: key(ALICE), base: key(BASE), message: bytes };
        let encoded = encode_prekey_message::<Bare>(&prekey);
        assert_eq!(parse_prekey_message::<Bare>(&encoded), Ok(prekey));
    }

    #[test]
    fn malformed_messages_are_refused() {
        let message = signal_message();
        let prekey = prekey_signal_message();
        let refused = |bytes: &[u8]| parse_message::<Legacy>(bytes) == Err(Error::Encoding);
        let prekey_refused = |bytes: &[u8]| parse_prekey_message::<Legacy>(bytes) == Err(Error::Encoding);
        assert!(refused(&[&[0x32], &message[1..]].concat()), "a wrong version byte");
        assert!(prekey_refused(&[&[0x32], &prekey[1..]].concat()), "a wrong version byte");
        assert!(refused(&message[1..]), "no version byte");
        assert!(refused(&message[message.len() - 8..]), "a MAC and nothing else");
        assert!(refused(&message[..7]), "shorter than a MAC");
        assert!(prekey_refused(&prekey[1..]), "no version byte");
        assert!(prekey_refused(&[]), "nothing");
        assert!(refused(&[&message[..1], &[0x0f], &message[1..]].concat()), "a protobuf that does not parse");
        // Version 3 is the high nibble, as libsignal reads it.
        for byte in [0x43, 0x23, 0x32] {
            assert!(refused(&[&[byte], &message[1..]].concat()) && prekey_refused(&[&[byte], &prekey[1..]].concat()), "{byte:#x}");
        }
        let newer = parse_message::<Legacy>(&[&[0x34], &message[1..]].concat()).unwrap();
        assert_eq!((newer.header, newer.signed[0]), (parse_message::<Legacy>(&message).unwrap().header, 0x34), "0x34 read, its byte kept for the MAC");
        assert!(parse_prekey_message::<Legacy>(&[&[0x34], &prekey[1..]].concat()).is_ok());
    }

    /// Each field of each message dropped in turn, and the keys and
    /// counters replaced by ones of the wrong size.
    #[test]
    fn a_missing_or_malformed_field_is_refused() {
        let ciphertext = hex(CIPHERTEXT);
        let dh = encode_key::<Legacy>(&key(DH));
        let message = |skip: u32, dh: &[u8], n: u64| {
            let mut writer = Writer::new();
            for (field, value) in [(1, Value::Bytes(dh)), (2, Value::Varint(n)), (3, Value::Varint(0)), (4, Value::Bytes(&ciphertext))] {
                match value {
                    _ if field == skip => &mut writer,
                    Value::Varint(value) => writer.uint(field, value),
                    Value::Bytes(data) => writer.bytes(field, data),
                };
            }
            parse_message::<Legacy>(&[&[0x33], &writer.finish()[..], &[0; 8]].concat())
        };
        assert!(message(0, &dh, 1).is_ok());
        for field in [1, 2, 4] {
            assert_eq!(message(field, &dh, 1), Err(Error::Encoding), "field {field}");
        }
        assert_eq!(message(3, &dh, 1).map(|message| message.header.pn), Ok(0), "pn missing is 0, as libsignal reads it");
        assert_eq!(message(0, &dh[1..], 1), Err(Error::Encoding), "a key of 32 bytes");
        assert_eq!(message(0, &dh, 1 << 32), Err(Error::Encoding), "a counter past a u32");

        let full = parse_prekey_message::<Legacy>(&prekey_signal_message()).unwrap();
        let prekey = |skip: u32| {
            let mut writer = Writer::new();
            for field in [1, 6] {
                if field != skip {
                    writer.uint(field, 7);
                }
            }
            for (field, data) in [(3, encode_key::<Legacy>(&full.identity)), (2, encode_key::<Legacy>(&full.base)), (4, full.message.clone())] {
                if field != skip {
                    writer.bytes(field, &data);
                }
            }
            parse_prekey_message::<Legacy>(&[&[0x33], &writer.finish()[..]].concat())
        };
        assert_eq!(prekey(1).unwrap().prekey_id, None, "the one-time pre-key is optional");
        for field in [6, 3, 2, 4] {
            assert_eq!(prekey(field), Err(Error::Encoding), "field {field}");
        }
    }
    /// Alice's first OMEMO 2 message (session.rs's known answer): an
    /// OMEMOAuthenticatedMessage with its 16-byte MAC and the OMEMOMessage
    /// (n 0, pn 0, the ratchet key, 64 bytes of ciphertext).
    const AUTH_MESSAGE: &str = "0a10ea2005723e569bd848e96cc92417a9451268080010001a20219e4d800da968d2a5fcb009c784f4746c7138edb9ee4844b739e830b05cf42422402cbf6a132db454b939a89ccbee7ef64b109f10eeb68607e7ad4614f83fd99bcdd33b3f5c682b90146f2844148987e16c6777551839d22c823249f05bfcf123ce";

    #[test]
    fn an_omemo_2_message_parses_and_encodes_to_the_same_bytes() {
        let bytes = hex(AUTH_MESSAGE);
        let message = parse_message::<crate::V2>(&bytes).unwrap();
        assert_eq!(message.header, Header { dh: key("219e4d800da968d2a5fcb009c784f4746c7138edb9ee4844b739e830b05cf424"), n: 0, pn: 0 });
        assert_eq!((&message.mac[..], message.ciphertext.len()), (&bytes[2..18], 64));
        assert_eq!(message.signed, bytes[20..]);
        let alice = key("be3ee60d2c6c9d61791e9ec02825f7268654ac8c914a8839efff3070f3a9ff29");
        let bob = key("b3ab197660780808bbd59159910a802dfc663753935707bf859001770486e700");
        let mac_key = key("61aff93dc924d1f98c613294437190ce033aef3d2e75ccf2b0a86c26cea69b89");
        assert_eq!(mac::<crate::V2>(&mac_key, &alice, &bob, &message.signed), message.mac);
        assert_eq!(encode_message::<crate::V2>(&message.header, &message.ciphertext, &mac_key, &alice, &bob), bytes);
    }

    #[test]
    fn a_malformed_omemo_2_message_is_refused() {
        let bytes = hex(AUTH_MESSAGE);
        let refused = |bytes: &[u8]| parse_message::<crate::V2>(bytes) == Err(Error::Encoding);
        let inner = &bytes[20..];
        let outer = |mac: &[u8], message: Option<&[u8]>| {
            let mut writer = Writer::new();
            writer.bytes(1, mac);
            if let Some(message) = message {
                writer.bytes(2, message);
            }
            writer.finish()
        };
        assert!(parse_message::<crate::V2>(&outer(&[0; 16], Some(inner))).is_ok());
        assert!(refused(&outer(&[0; 8], Some(inner))), "a MAC of OMEMO 0.3's length");
        assert!(refused(&outer(&[0; 32], Some(inner))), "an untruncated MAC");
        assert!(refused(&outer(&[0; 16], None)), "no message");
        assert!(refused(&inner[..]), "the message without its envelope");
        assert!(refused(&outer(&[0; 16], Some(&inner[1..]))), "a message that does not parse");
        let mut writer = Writer::new();
        writer.bytes(2, inner);
        assert!(refused(&writer.finish()), "no MAC");
        assert!(refused(&[]), "nothing");
    }
}
