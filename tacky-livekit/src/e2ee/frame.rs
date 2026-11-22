//! LiveKit's encrypted frame, as pure functions (client-sdk-js
//! `src/e2ee/worker/FrameCryptor.ts`, livekit-client 2.23.0):
//!
//! ```text
//! header (clear, the AES-GCM additional data) | ciphertext and 16-byte tag | IV (12) | 12 | key index
//! ```
//!
//! The header is the codec's: Opus's TOC byte; VP8's payload header, 10
//! bytes on a key frame and 3 on a delta frame (RFC 6386 9.1), so an SFU
//! still sees key frames; nothing for VP9; for H.264 and H.265 every NAL
//! unit up to the first slice's two header bytes, with 3-byte start codes
//! written as 4 ([`super::nalu`]), and the encrypted rest escaped so it
//! never reads as a start code. AV1 is refused, as LiveKit's SDK refuses it.
//! The IV is the SSRC, the RTP timestamp, and the timestamp less a
//! per-SSRC send counter modulo 0xffff, each a big-endian u32
//! ([`iv`]). The byte after the IV is its length, 12 (its top bit
//! reserved); the last byte is the index of the key in the sender's ring.

use zeroize::Zeroizing;

use super::nalu::{self, NaluCodec};
use crate::Error;

/// The IV's length.
pub const IV_LENGTH: usize = 12;
/// The bytes after the ciphertext: the IV, its length and the key index.
pub const TRAILER_LENGTH: usize = IV_LENGTH + 2;
/// AES-GCM's tag.
pub const TAG_LENGTH: usize = 16;
/// The salt of the key derivation and the ratchet (KEY_PROVIDER_DEFAULTS).
pub const SALT: &[u8] = b"LKFrameEncryptionKey";

/// A frame's codec, numbered as tacky-media's frame transform hook numbers
/// them (`tacky_media_frame.codec`, ABI 1.6), H.265 after them.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum Codec {
    /// Opus audio.
    Opus = 1,
    /// VP8.
    Vp8 = 2,
    /// VP9.
    Vp9 = 3,
    /// H.264.
    H264 = 4,
    /// AV1: refused.
    Av1 = 5,
    /// H.265.
    H265 = 6,
}

impl Codec {
    /// The codec numbered `n`.
    pub fn from_int(n: i32) -> Option<Codec> {
        Some(match n {
            1 => Codec::Opus,
            2 => Codec::Vp8,
            3 => Codec::Vp9,
            4 => Codec::H264,
            5 => Codec::Av1,
            6 => Codec::H265,
            _ => return None,
        })
    }
}

/// How many bytes of `frame` stay in clear, and whether the frame is
/// H.264/H.265 that needs its escaping. An H.264 or H.265 frame whose NAL
/// units do not parse is cut as VP8 is, as LiveKit's SDK falls back.
pub fn unencrypted_bytes(codec: Codec, keyframe: bool, frame: &[u8]) -> Result<(usize, bool), Error> {
    let vp8 = if keyframe { 10 } else { 3 };
    Ok(match codec {
        Codec::Opus => (1, false),
        Codec::Vp8 => (vp8, false),
        Codec::Vp9 => (0, false),
        Codec::Av1 => return Err(Error::Unsupported),
        Codec::H264 | Codec::H265 => {
            let known = if codec == Codec::H264 { NaluCodec::H264 } else { NaluCodec::H265 };
            match nalu::unencrypted_bytes(frame, Some(known)) {
                Ok(Some(n)) => (n, true),
                _ => (vp8, false),
            }
        }
    })
}

/// The IV of a frame: SSRC, RTP timestamp, and the timestamp less the send
/// counter modulo 0xffff, each big-endian, wrapping as JavaScript's
/// `setUint32` wraps.
pub fn iv(ssrc: u32, rtp_timestamp: u32, send_count: u32) -> [u8; IV_LENGTH] {
    let third = rtp_timestamp.wrapping_sub(send_count % 0xffff);
    let mut iv = [0; IV_LENGTH];
    let bytes = ssrc.to_be_bytes().into_iter().chain(rtp_timestamp.to_be_bytes()).chain(third.to_be_bytes());
    for (d, s) in iv.iter_mut().zip(bytes) {
        *d = s;
    }
    iv
}

/// The AES-GCM key of a participant's key material: HKDF-SHA256 with the
/// salt, 128 zero bytes of info, `key_bytes` long (16 for Element Call's
/// keySize 128, 24 or 32).
pub fn derive_key(material: &[u8], salt: &[u8], key_bytes: usize) -> Result<Zeroizing<Vec<u8>>, Error> {
    let mut key = Zeroizing::new(vec![0; key_bytes]);
    tacky_crypto::hash::hkdf_sha256(salt, material, &[0; 128], &mut key)?;
    Ok(key)
}

/// The next material of a ratchet: HKDF-SHA256 of the material with the
/// same salt and info, 32 bytes (utils.ts's `ratchet`).
pub fn ratchet(material: &[u8], salt: &[u8]) -> Result<Zeroizing<Vec<u8>>, Error> {
    derive_key(material, salt, 32)
}

/// The key index a frame's last byte names; `None` for an empty frame.
pub fn key_index(frame: &[u8]) -> Option<u8> {
    frame.last().copied()
}

/// `frame` encrypted under `key` (an AES key of 16, 24 or 32 bytes) at
/// `key_index`, with the IV given. An empty frame is the caller's to pass
/// through (LiveKit never encrypts one); a frame shorter than its codec's
/// clear header is [`Error::Encoding`].
pub fn encrypt(
    key: &[u8],
    key_index: u8,
    codec: Codec,
    keyframe: bool,
    iv: &[u8; IV_LENGTH],
    frame: &[u8],
) -> Result<Vec<u8>, Error> {
    encrypt_by(|aad, body| tacky_crypto::aes::gcm_seal(key, iv, aad, body), key_index, codec, keyframe, iv, frame)
}

/// [`encrypt`] under a key set up once ([`Cryptor`](super::Cryptor) keeps
/// one per slot): the same frame, without the key schedule made again for
/// every frame.
pub fn encrypt_with(
    cipher: &tacky_crypto::aes::GcmKey,
    key_index: u8,
    codec: Codec,
    keyframe: bool,
    iv: &[u8; IV_LENGTH],
    frame: &[u8],
) -> Result<Vec<u8>, Error> {
    encrypt_by(|aad, body| cipher.seal(iv, aad, body), key_index, codec, keyframe, iv, frame)
}

/// [`encrypt`]'s body, `seal` (the additional data, the plaintext) the
/// AES-GCM under the key and IV.
fn encrypt_by(
    seal: impl FnOnce(&[u8], &[u8]) -> Result<Vec<u8>, tacky_crypto::Error>,
    key_index: u8,
    codec: Codec,
    keyframe: bool,
    iv: &[u8; IV_LENGTH],
    frame: &[u8],
) -> Result<Vec<u8>, Error> {
    let (n, nalu) = unencrypted_bytes(codec, keyframe, frame)?;
    let (header, body) = frame.split_at_checked(n).ok_or(Error::Encoding)?;
    let header = if nalu { nalu::normalize_start_codes(header) } else { header.to_vec() };
    let mut rest = seal(&header, body)?;
    rest.extend_from_slice(iv);
    rest.extend_from_slice(&[IV_LENGTH as u8, key_index]);
    let rest = if nalu { nalu::escape(&rest) } else { rest };
    let mut out = header;
    out.extend_from_slice(&rest);
    Ok(out)
}

/// `frame` decrypted under `key`. The key index is the caller's to have
/// read ([`key_index`]) and picked the key by. A frame too short for its
/// header and trailer, or whose trailer names another IV length than 12, is
/// [`Error::Encoding`]; a tag that does not verify is [`Error::Crypto`].
pub fn decrypt(key: &[u8], codec: Codec, keyframe: bool, frame: &[u8]) -> Result<Vec<u8>, Error> {
    decrypt_by(|iv, aad, sealed| tacky_crypto::aes::gcm_open(key, iv, aad, sealed), codec, keyframe, frame)
}

/// [`decrypt`] under a key set up once, as [`encrypt_with`].
pub fn decrypt_with(cipher: &tacky_crypto::aes::GcmKey, codec: Codec, keyframe: bool, frame: &[u8]) -> Result<Vec<u8>, Error> {
    decrypt_by(|iv, aad, sealed| cipher.open(iv, aad, sealed), codec, keyframe, frame)
}

/// [`decrypt`]'s body, `open` (the IV, the additional data, ciphertext and
/// tag) the AES-GCM under the key.
fn decrypt_by(
    open: impl FnOnce(&[u8], &[u8], &[u8]) -> Result<Vec<u8>, tacky_crypto::Error>,
    codec: Codec,
    keyframe: bool,
    frame: &[u8],
) -> Result<Vec<u8>, Error> {
    let (n, nalu) = unencrypted_bytes(codec, keyframe, frame)?;
    let (header, data) = frame.split_at_checked(n).ok_or(Error::Encoding)?;
    let unescaped;
    let data = if nalu && nalu::needs_unescaping(data) {
        unescaped = nalu::unescape(data);
        unescaped.as_slice()
    } else {
        data
    };
    let sealed_len = data.len().checked_sub(TRAILER_LENGTH).filter(|l| *l >= TAG_LENGTH).ok_or(Error::Encoding)?;
    let (sealed, trailer) = data.split_at(sealed_len);
    let (iv, tail) = trailer.split_at(IV_LENGTH);
    if tail.first() != Some(&(IV_LENGTH as u8)) {
        return Err(Error::Encoding);
    }
    let plain = Zeroizing::new(open(iv, header, sealed)?);
    let mut out = header.to_vec();
    out.extend_from_slice(&plain);
    Ok(out)
}

#[cfg(test)]
#[allow(clippy::indexing_slicing)]
mod tests {
    use super::*;

    #[test]
    fn codecs_by_number() {
        for c in [Codec::Opus, Codec::Vp8, Codec::Vp9, Codec::H264, Codec::Av1, Codec::H265] {
            assert_eq!(Codec::from_int(c as i32), Some(c));
        }
        assert_eq!(Codec::from_int(0), None);
        assert_eq!(Codec::from_int(7), None);
    }

    #[test]
    fn header_sizes() {
        assert_eq!(unencrypted_bytes(Codec::Opus, false, &[1, 2]), Ok((1, false)));
        assert_eq!(unencrypted_bytes(Codec::Vp8, true, &[]), Ok((10, false)));
        assert_eq!(unencrypted_bytes(Codec::Vp8, false, &[]), Ok((3, false)));
        assert_eq!(unencrypted_bytes(Codec::Vp9, true, &[]), Ok((0, false)));
        assert_eq!(unencrypted_bytes(Codec::Av1, true, &[]), Err(Error::Unsupported));
        // H.264 that is not Annex B falls back to VP8's sizes.
        assert_eq!(unencrypted_bytes(Codec::H264, true, &[9, 9, 9, 9, 1]), Ok((10, false)));
        assert_eq!(unencrypted_bytes(Codec::H265, false, &[0, 0, 1, 0x26, 1, 2, 3]), Ok((5, true)));
    }

    #[test]
    fn iv_wraps() {
        assert_eq!(iv(1, 5, 65469), [0, 0, 0, 1, 0, 0, 0, 5, 0xff, 0xff, 0x00, 0x48]);
        // The counter is taken modulo 0xffff, not 0x10000.
        assert_eq!(iv(0, 100, 0xffff + 3)[8..], 97u32.to_be_bytes());
    }

    #[test]
    fn round_trip_and_refusals() {
        let key = [7u8; 16];
        let ivb = iv(1, 2, 3);
        let frame = b"\x50\x02\x00\x9d\x01\x2a\x10\x00\x10\x00 and the rest of a key frame";
        let enc = encrypt(&key, 4, Codec::Vp8, true, &ivb, frame).unwrap();
        assert_eq!(enc.len(), frame.len() + TAG_LENGTH + TRAILER_LENGTH);
        assert_eq!(&enc[..10], &frame[..10]);
        assert_eq!(key_index(&enc), Some(4));
        assert_eq!(decrypt(&key, Codec::Vp8, true, &enc).unwrap(), frame);
        // The header is authenticated.
        let mut bad = enc.clone();
        bad[0] ^= 1;
        assert_eq!(decrypt(&key, Codec::Vp8, true, &bad), Err(Error::Crypto));
        // Another key.
        assert_eq!(decrypt(&[8; 16], Codec::Vp8, true, &enc), Err(Error::Crypto));
        // Too short for the header, for the trailer and tag; a wrong IV length.
        assert_eq!(encrypt(&key, 0, Codec::Vp8, true, &ivb, b"short"), Err(Error::Encoding));
        assert_eq!(decrypt(&key, Codec::Vp8, true, b"short"), Err(Error::Encoding));
        assert_eq!(decrypt(&key, Codec::Opus, false, &[0; 30]), Err(Error::Encoding));
        let mut wrong_iv_len = enc.clone();
        let l = wrong_iv_len.len();
        wrong_iv_len[l - 2] = 16;
        assert_eq!(decrypt(&key, Codec::Vp8, true, &wrong_iv_len), Err(Error::Encoding));
        assert_eq!(encrypt(&key, 0, Codec::Av1, true, &ivb, frame), Err(Error::Unsupported));
        // A key of a size AES does not have.
        assert_eq!(encrypt(&[1; 5], 0, Codec::Opus, false, &ivb, b"xyz"), Err(Error::Argument));
        assert_eq!(key_index(&[]), None);
    }

    #[test]
    fn derivation_shapes() {
        let m = [1u8; 32];
        let k16 = derive_key(&m, SALT, 16).unwrap();
        let k32 = derive_key(&m, SALT, 32).unwrap();
        // HKDF's output is a prefix of a longer one: the 128-bit key is the
        // start of the ratchet's next material, as WebCrypto's are.
        assert_eq!(&k32[..16], &k16[..]);
        assert_eq!(&ratchet(&m, SALT).unwrap()[..], &k32[..]);
        assert_ne!(derive_key(&m, b"other salt", 16).unwrap(), k16);
    }
}
