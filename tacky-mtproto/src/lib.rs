//! Telegram's end-to-end encryption, MTProto 2.0, as secret chats use it
//! (core.telegram.org/api/end-to-end): the Diffie-Hellman exchange over a
//! 2048-bit safe prime the server hands out, the key's fingerprint, sealing
//! and opening one message under the shared key, AES-256-IGE for files and
//! a file key's fingerprint.
//!
//! Bytes in, bytes out, no handles: the shared key outlives the process,
//! so the caller stores it anyway and passes it to every call. The one
//! object is [`Ige`], a streaming cipher for files, which wipes its state
//! when dropped. Every secret this module makes on its way (the private
//! exponent, the shared key and its Montgomery form, the message's AES key
//! and IV, a plaintext) is in a buffer that is zeroed when it goes; what
//! crypto-bigint's exponentiation keeps in its own stack frames while it
//! runs is beyond this module's reach.
//!
//! - [`dh_check`]: the server's `p` and `g` and a peer's `g_a` or `g_b`, as
//!   /mtproto/security_guidelines asks: p a safe 2048-bit prime, g one of 2
//!   to 7 with its condition on p, the peer's value between 2^1984 and
//!   p - 2^1984. A p whose SHA-256 is Telegram's known good prime, or that
//!   passed the primality tests in this process already (the last eight),
//!   skips the tests.
//! - [`dh_keypair`], [`dh_agree`]: a = the operating system's 256 bytes XOR
//!   the server's `random`, g^a mod p, and the shared key peer^a mod p,
//!   256 bytes big-endian, zero-padded on the left. Exponentiation is
//!   crypto-bigint's constant-time Montgomery arithmetic, a fixed-window
//!   exponentiation over all 2048 bits of a.
//! - [`key_fingerprint`]: "the 64 last bits of SHA1(key)", a little-endian
//!   int64, as every client reads it.
//! - [`seal`], [`open`]: one message, `msg_key || AES-256-IGE(len || tl ||
//!   padding)`, the message key and the AES key and IV derived as
//!   [`msg_key`] and [`kdf`] say. `x` is 0 for what the chat's creator
//!   sends and 8 for the other side's. [`open`] compares the message key in
//!   constant time and refuses, all with the one [`Error::Invalid`], a
//!   wrong key, a length prefix past the end, and padding outside 12 to
//!   1024 bytes. MTProto 1.0's SHA-1 message key is not taken.
//! - [`Ige`]: AES-256-IGE (`c_i = E(p_i ^ c_{i-1}) ^ p_{i-1}`, the IV
//!   `c_0 || p_0`), the mode files are encrypted in whole, fed in pieces of
//!   whole blocks.
//! - [`file_fingerprint`]: `md5(key || iv)`, bytes 0..4 XOR bytes 4..8, a
//!   little-endian int32.
//!
//! The vectors the tests check against come from a second implementation
//! (hashlib, tgcrypto and Python integers: tests/client/fixtures/mtproto/
//! gen.py in libtacky's tree, its output copied to tests/mtproto/), and
//! IGE's from OpenSSL's test/igetest.c.
//!
//! The primitives are tacky-crypto's (random bytes, the constant-time
//! comparison, the [`Error`] every call answers with); the protocol is this
//! crate's, over the RustCrypto crates and crypto-bigint, with `ffi` its
//! C face, declared in include/tacky_mtproto.h. It was tacky-crypto's
//! module `mtproto` until libtacky 1.3, when every whole protocol got a
//! crate of its own and tacky-crypto kept the primitives alone.

// Unsafe code is for the C boundary alone: `ffi` allows it on itself.
#![deny(unsafe_code)]

use ::aes::Aes256;
use ::aes::cipher::generic_array::GenericArray;
use ::aes::cipher::consts::U16;
use ::aes::cipher::{BlockDecrypt, BlockEncrypt, BlockSizeUser, KeyInit};
use crypto_bigint::modular::{MontyForm, MontyParams};
use crypto_bigint::{Odd, U2048, Word};
use md5::Md5;
use rand_core::OsRng;
use sha1::Sha1;
use sha2::{Digest, Sha256};
use std::collections::VecDeque;
use std::sync::Mutex;
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

pub use tacky_crypto::Error;
use tacky_crypto::{ct_eq, random};

#[cfg(feature = "capi")]
pub mod ffi;

/// The length of p, of every D-H value and of the shared key: 2048 bits.
pub const KEY_LEN: usize = 256;
/// The message key's length.
pub const MSG_KEY_LEN: usize = 16;
/// The least padding a message carries.
pub const PAD_MIN: usize = 12;
/// The most padding a message may carry.
pub const PAD_MAX: usize = 1024;
/// What [`seal`] adds to a TL object at most: the message key, the length
/// prefix and the most padding there may be. A caller's buffer of the
/// object's length plus this always holds the result.
pub const SEAL_OVERHEAD: usize = MSG_KEY_LEN + 4 + PAD_MAX;

/// The integers of the exchange: 2048 bits.
type Int = U2048;

/// SHA-256 of the primes known to be safe without a test: Telegram's
/// `dh_prime` as /mtproto/security_guidelines prints it ("the current value
/// of dh_prime equals"), `C71CAEB9 ... 2FCC5B`, checked when this table was
/// written (both p and (p-1)/2 prime, p = 2 mod 3, so g = 3 is its
/// generator, as the server sends).
const KNOWN_SAFE: [[u8; 32]; 1] = [[
    0x02, 0xf8, 0x5e, 0x76, 0x87, 0xfc, 0x6f, 0x33, 0xba, 0x67, 0x82, 0x26, 0xa9, 0x63, 0xb3, 0xc8, 0xa1, 0x91, 0xb4, 0x7c,
    0x89, 0x0c, 0xf3, 0x0d, 0xeb, 0xe1, 0x7c, 0x1d, 0x62, 0x3b, 0x5a, 0xf1,
]];

/// How many primes verified at run time are remembered.
const VERIFIED_MAX: usize = 8;

/// SHA-256 of the primes the tests passed in this process, newest last.
fn verified() -> &'static Mutex<VecDeque<[u8; 32]>> {
    static VERIFIED: Mutex<VecDeque<[u8; 32]>> = Mutex::new(VecDeque::new());
    &VERIFIED
}

fn is_verified(digest: &[u8; 32]) -> bool {
    KNOWN_SAFE.contains(digest) || verified().lock().unwrap_or_else(|e| e.into_inner()).contains(digest)
}

/// Remember a prime's digest, forgetting the oldest past [`VERIFIED_MAX`].
fn remember(digest: [u8; 32]) {
    let mut cache = verified().lock().unwrap_or_else(|e| e.into_inner());
    if cache.len() == VERIFIED_MAX {
        cache.pop_front();
    }
    cache.push_back(digest);
}

/// `bytes` (big-endian) modulo a small `m`, for g's conditions on p.
fn small_mod(bytes: &[u8], m: u32) -> u32 {
    bytes.iter().fold(0, |r, &b| (r * 256 + u32::from(b)) % m)
}

/// Whether g is one of 2 to 7 and p satisfies its condition
/// (security_guidelines: "p mod 8 = 7 for g = 2; p mod 3 = 2 for g = 3; no
/// extra condition for g = 4; p mod 5 = 1 or 4 for g = 5; p mod 24 = 19 or
/// 23 for g = 6; and p mod 7 = 3, 5 or 6 for g = 7"): g then generates the
/// subgroup of order (p-1)/2.
fn generator_ok(p: &[u8; KEY_LEN], g: i32) -> bool {
    match g {
        2 => small_mod(p, 8) == 7,
        3 => small_mod(p, 3) == 2,
        4 => true,
        5 => matches!(small_mod(p, 5), 1 | 4),
        6 => matches!(small_mod(p, 24), 19 | 23),
        7 => matches!(small_mod(p, 7), 3 | 5 | 6),
        _ => false,
    }
}

/// p as Montgomery parameters once it is a safe prime of exactly 2048
/// bits ("2^2047 < p < 2^2048"), else [`Error::Invalid`]. p is public:
/// the tests run in variable time.
fn safe_prime(p: &[u8; KEY_LEN]) -> Result<MontyParams<{ Int::LIMBS }>, Error> {
    if p[0] & 0x80 == 0 {
        return Err(Error::Invalid);
    }
    let n = Int::from_be_slice(p);
    let digest: [u8; 32] = Sha256::digest(p).into();
    if !is_verified(&digest) {
        if !crypto_primes::is_safe_prime_with_rng(&mut OsRng, &n) {
            return Err(Error::Invalid);
        }
        remember(digest);
    }
    // A safe prime above 2^2047 is odd.
    Ok(MontyParams::new_vartime(Odd::new(n).expect("a safe prime is odd")))
}

/// A peer's public value, at most 256 bytes big-endian, if it lies in
/// [2^1984, p - 2^1984] (security_guidelines: "greater than 1 and less than
/// dh_prime - 1" and "between 2^{2048-64} and dh_prime - 2^{2048-64}"; the
/// second range is inside the first).
fn peer_value(p: &[u8; KEY_LEN], peer: &[u8]) -> Result<Int, Error> {
    if peer.len() > KEY_LEN {
        return Err(Error::Invalid);
    }
    let mut buf = [0u8; KEY_LEN];
    buf[KEY_LEN - peer.len()..].copy_from_slice(peer);
    let v = Int::from_be_slice(&buf);
    let bound = Int::ONE.shl_vartime(2048 - 64);
    let top = Int::from_be_slice(p).wrapping_sub(&bound);
    if v.cmp_vartime(&bound).is_lt() || v.cmp_vartime(&top).is_gt() {
        return Err(Error::Invalid);
    }
    Ok(v)
}

/// `x` as exactly 256 big-endian bytes, into `out` (a secret's buffer is
/// the caller's to wipe).
fn to_bytes(x: &Int, out: &mut [u8; KEY_LEN]) {
    for (chunk, word) in out.chunks_exact_mut(size_of::<Word>()).zip(x.as_words().iter().rev()) {
        chunk.copy_from_slice(&word.to_be_bytes());
    }
}

/// The server's `p` and `g`, and a peer's `g_a` or `g_b` when one is given:
/// `Ok` when all of them pass security_guidelines' checks (see the module's
/// documentation), else [`Error::Invalid`]. Cheap checks first: g, p's
/// length and g's condition on p before the primality tests.
pub fn dh_check(p: &[u8; KEY_LEN], g: i32, peer: Option<&[u8]>) -> Result<(), Error> {
    if !generator_ok(p, g) {
        return Err(Error::Invalid);
    }
    safe_prime(p)?;
    if let Some(peer) = peer {
        peer_value(p, peer)?;
    }
    Ok(())
}

/// A fresh private exponent and its public value: a = 256 bytes from the
/// operating system XOR `server_random` (the `random` of
/// messages.dhConfig, so a weak generator on one side alone gives nothing
/// away), and g^a mod p, 256 bytes. p and g are checked as [`dh_check`]
/// does; an a whose g^a falls outside the range a peer accepts (one in
/// 2^63) is drawn again.
pub fn dh_keypair(p: &[u8; KEY_LEN], g: i32, server_random: &[u8; KEY_LEN]) -> Result<(Zeroizing<[u8; KEY_LEN]>, [u8; KEY_LEN]), Error> {
    dh_check(p, g, None)?;
    let params = safe_prime(p)?;
    let base = MontyForm::new(&Int::from_u8(g as u8), params);
    let draw = || -> Result<(Zeroizing<[u8; KEY_LEN]>, [u8; KEY_LEN]), Error> {
        let mut a = Zeroizing::new([0u8; KEY_LEN]);
        random::fill(a.as_mut())?;
        a.iter_mut().zip(server_random).for_each(|(a, r)| *a ^= r);
        let exponent = Zeroizing::new(Int::from_be_slice(a.as_ref()));
        let mut g_a = [0u8; KEY_LEN];
        to_bytes(&base.pow(&exponent).retrieve(), &mut g_a);
        Ok((a, g_a))
    };
    std::iter::repeat_with(draw)
        .find(|drawn| drawn.as_ref().map_or(true, |(_, g_a)| peer_value(p, g_a).is_ok()))
        .expect("repeat_with never ends")
}

/// The shared key, peer^a mod p as 256 bytes, zero-padded on the left as
/// /api/end-to-end asks. p must be a safe prime and the peer's value in
/// range, as [`dh_check`] has it ([`Error::Invalid`] otherwise).
pub fn dh_agree(p: &[u8; KEY_LEN], a: &[u8; KEY_LEN], peer: &[u8]) -> Result<Zeroizing<[u8; KEY_LEN]>, Error> {
    let params = safe_prime(p)?;
    let peer = peer_value(p, peer)?;
    let exponent = Zeroizing::new(Int::from_be_slice(a));
    // The Montgomery form of g^ab is the shared key too: wiped on its drop
    // as the retrieved value is (MontyForm is Zeroize, not ZeroizeOnDrop).
    let monty = Zeroizing::new(MontyForm::new(&peer, params).pow(&exponent));
    let shared = Zeroizing::new(monty.retrieve());
    let mut key = Zeroizing::new([0u8; KEY_LEN]);
    to_bytes(&shared, &mut key);
    Ok(key)
}

/// "The 64 last bits of SHA1(key)", read as a little-endian int64.
pub fn key_fingerprint(key: &[u8; KEY_LEN]) -> i64 {
    let digest: [u8; 20] = Sha1::digest(key).into();
    let mut last = [0u8; 8];
    last.copy_from_slice(&digest[12..]);
    i64::from_le_bytes(last)
}

/// `md5(key || iv)`, bytes 0..4 XOR bytes 4..8, read as a little-endian
/// int32: the `key_fingerprint` of an encrypted file (/api/end-to-end,
/// "Sending encrypted files").
pub fn file_fingerprint(key: &[u8; 32], iv: &[u8; 32]) -> i32 {
    let digest: [u8; 16] = Md5::new().chain_update(key).chain_update(iv).finalize().into();
    let mut fp = [0u8; 4];
    fp.iter_mut().enumerate().for_each(|(i, b)| *b = digest[i] ^ digest[i + 4]);
    i32::from_le_bytes(fp)
}

/// `x`, checked: 0 or 8.
fn side(x: usize) -> Result<usize, Error> {
    match x {
        0 | 8 => Ok(x),
        _ => Err(Error::Invalid),
    }
}

/// `n` bytes of the key from `at`. Every caller's range is inside the key
/// for the two values of x [`side`] lets through.
fn part(key: &[u8; KEY_LEN], at: usize, n: usize) -> &[u8] {
    key.get(at..at + n).unwrap_or_default()
}

/// The message key of a plaintext (length prefix and padding included):
/// the middle 128 bits of `SHA256(substr(key, 88 + x, 32) + plaintext)`.
/// `x` is the sender's: 0 for the chat's creator, 8 for the other side
/// ([`Error::Invalid`] for another value).
pub fn msg_key(key: &[u8; KEY_LEN], x: usize, plaintext: &[u8]) -> Result<[u8; MSG_KEY_LEN], Error> {
    let x = side(x)?;
    let large: [u8; 32] = Sha256::new().chain_update(part(key, 88 + x, 32)).chain_update(plaintext).finalize().into();
    let mut out = [0u8; MSG_KEY_LEN];
    out.copy_from_slice(&large[8..24]);
    Ok(out)
}

/// The AES key and IV of a message from its message key, MTProto 2.0's
/// KDF: `sha256_a = SHA256(msg_key + substr(key, x, 36))`, `sha256_b =
/// SHA256(substr(key, 40 + x, 36) + msg_key)`, `aes_key = a[0..8] +
/// b[8..24] + a[24..32]`, `aes_iv = b[0..8] + a[8..24] + b[24..32]`.
pub fn kdf(key: &[u8; KEY_LEN], x: usize, msg_key: &[u8; MSG_KEY_LEN]) -> Result<(Zeroizing<[u8; 32]>, Zeroizing<[u8; 32]>), Error> {
    let x = side(x)?;
    let a = Zeroizing::new(<[u8; 32]>::from(Sha256::new().chain_update(msg_key).chain_update(part(key, x, 36)).finalize()));
    let b = Zeroizing::new(<[u8; 32]>::from(Sha256::new().chain_update(part(key, 40 + x, 36)).chain_update(msg_key).finalize()));
    let (mut aes_key, mut aes_iv) = (Zeroizing::new([0u8; 32]), Zeroizing::new([0u8; 32]));
    aes_key[..8].copy_from_slice(&a[..8]);
    aes_key[8..24].copy_from_slice(&b[8..24]);
    aes_key[24..].copy_from_slice(&a[24..]);
    aes_iv[..8].copy_from_slice(&b[..8]);
    aes_iv[8..24].copy_from_slice(&a[8..24]);
    aes_iv[24..].copy_from_slice(&b[24..]);
    Ok((aes_key, aes_iv))
}

/// Seal a TL object (without its length prefix) under the shared key, as
/// the side `x` names: `msg_key || AES-256-IGE(len || tl || padding)`, the
/// padding random, to the next multiple of 16 and then one to four blocks
/// more (16 to 79 bytes, as Telegram for Android pads). What goes on the
/// wire is [`key_fingerprint`]'s eight bytes and then this.
pub fn seal(key: &[u8; KEY_LEN], x: usize, tl: &[u8]) -> Result<Vec<u8>, Error> {
    let mut extra = [0u8; 1];
    random::fill(&mut extra)?;
    let mut pad = Zeroizing::new(vec![0u8; pad_len(tl.len(), extra[0])]);
    random::fill(&mut pad)?;
    seal_padded(key, x, tl, &pad)
}

/// [`seal`]'s padding length for a TL object of `tl_len` bytes: to the next
/// multiple of 16, then one to four blocks more as the low two bits of the
/// random byte `r` pick (16 to 79 bytes).
fn pad_len(tl_len: usize, r: u8) -> usize {
    (16 - (4 + tl_len) % 16) % 16 + 16 * (1 + usize::from(r & 3))
}

/// [`seal`] with the padding given: 12 to 1024 bytes that make the whole a
/// multiple of 16 ([`Error::Length`] otherwise). For vectors; a message
/// sent wants [`seal`]'s random padding.
pub fn seal_padded(key: &[u8; KEY_LEN], x: usize, tl: &[u8], pad: &[u8]) -> Result<Vec<u8>, Error> {
    side(x)?;
    let len = u32::try_from(tl.len()).map_err(|_| Error::Length)?;
    if !(PAD_MIN..=PAD_MAX).contains(&pad.len()) || (4 + tl.len() + pad.len()) % 16 != 0 {
        return Err(Error::Length);
    }
    let mut plain = Zeroizing::new(Vec::with_capacity(MSG_KEY_LEN + 4 + tl.len() + pad.len()));
    plain.extend_from_slice(&len.to_le_bytes());
    plain.extend_from_slice(tl);
    plain.extend_from_slice(pad);
    let mk = msg_key(key, x, &plain)?;
    let (aes_key, aes_iv) = kdf(key, x, &mk)?;
    Ige::new(&aes_key, &aes_iv, true).update(&mut plain)?;
    let mut out = Vec::with_capacity(MSG_KEY_LEN + plain.len());
    out.extend_from_slice(&mk);
    out.extend_from_slice(&plain);
    Ok(out)
}

/// Open a message sealed by the side `x` names (the SENDER's: 0 when the
/// chat's creator sent it): `ciphertext` is what follows the fingerprint
/// and the message key. The message key is compared in constant time with
/// the one of what came out, then the length prefix must leave 12 to 1024
/// bytes of padding; any failure is [`Error::Invalid`], the same for each,
/// and nothing of the plaintext is kept. The result is the TL object
/// without its length prefix.
pub fn open(key: &[u8; KEY_LEN], x: usize, msg_key_in: &[u8; MSG_KEY_LEN], ciphertext: &[u8]) -> Result<Vec<u8>, Error> {
    side(x)?;
    if ciphertext.len() < 16 || ciphertext.len() % 16 != 0 {
        return Err(Error::Invalid);
    }
    let (aes_key, aes_iv) = kdf(key, x, msg_key_in)?;
    let mut plain = Zeroizing::new(ciphertext.to_vec());
    Ige::new(&aes_key, &aes_iv, false).update(&mut plain)?;
    if !ct_eq(&msg_key(key, x, &plain)?, msg_key_in) {
        return Err(Error::Invalid);
    }
    let mut prefix = [0u8; 4];
    prefix.copy_from_slice(&plain[..4]);
    let len = usize::try_from(u32::from_le_bytes(prefix)).map_err(|_| Error::Invalid)?;
    let pad = (plain.len() - 4).checked_sub(len).ok_or(Error::Invalid)?;
    if !(PAD_MIN..=PAD_MAX).contains(&pad) {
        return Err(Error::Invalid);
    }
    Ok(plain[4..4 + len].to_vec())
}

/// IGE over any block cipher: `c_i = E(p_i ^ c_{i-1}) ^ p_{i-1}` to
/// encrypt, `p_i = D(c_i ^ p_{i-1}) ^ c_{i-1}` to decrypt, `prev_c` and
/// `prev_p` the chain (the IV's halves at the start), `data` whole blocks
/// changed in place.
fn ige<C: BlockEncrypt + BlockDecrypt + BlockSizeUser<BlockSize = U16>>(cipher: &C, encrypt: bool, prev_c: &mut [u8; 16], prev_p: &mut [u8; 16], data: &mut [u8]) {
    for block in data.chunks_exact_mut(16) {
        let mut input = Zeroizing::new([0u8; 16]);
        input.copy_from_slice(block);
        let (xor_in, xor_out) = if encrypt { (&*prev_c, &*prev_p) } else { (&*prev_p, &*prev_c) };
        let mut b = GenericArray::from([0u8; 16]);
        b.iter_mut().zip(input.iter().zip(xor_in)).for_each(|(o, (i, v))| *o = i ^ v);
        if encrypt {
            cipher.encrypt_block(&mut b);
        } else {
            cipher.decrypt_block(&mut b);
        }
        block.iter_mut().zip(b.iter().zip(xor_out)).for_each(|(o, (i, v))| *o = i ^ v);
        b.zeroize();
        if encrypt {
            prev_c.copy_from_slice(block);
            prev_p.copy_from_slice(input.as_ref());
        } else {
            prev_c.copy_from_slice(input.as_ref());
            prev_p.copy_from_slice(block);
        }
    }
}

/// AES-256-IGE in pieces: a file is encrypted whole, one chain from the
/// first block to the last, and fed here as it is read. The IV is 32 bytes,
/// `c_0 || p_0` (OpenSSL's, tgcrypto's and Telegram's order). The key
/// schedule and the chain are wiped when the object is dropped.
pub struct Ige {
    cipher: Aes256,
    encrypt: bool,
    prev_c: [u8; 16],
    prev_p: [u8; 16],
}

impl std::fmt::Debug for Ige {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Ige").field("encrypt", &self.encrypt).finish_non_exhaustive()
    }
}

impl Ige {
    /// A cipher under `key` from `iv`, encrypting or decrypting.
    pub fn new(key: &[u8; 32], iv: &[u8; 32], encrypt: bool) -> Self {
        let (mut prev_c, mut prev_p) = ([0u8; 16], [0u8; 16]);
        prev_c.copy_from_slice(&iv[..16]);
        prev_p.copy_from_slice(&iv[16..]);
        Ige { cipher: Aes256::new(GenericArray::from_slice(key)), encrypt, prev_c, prev_p }
    }

    /// The next piece, in place: whole blocks ([`Error::Length`], nothing
    /// changed, otherwise).
    pub fn update(&mut self, data: &mut [u8]) -> Result<(), Error> {
        if data.len() % 16 != 0 {
            return Err(Error::Length);
        }
        ige(&self.cipher, self.encrypt, &mut self.prev_c, &mut self.prev_p, data);
        Ok(())
    }
}

impl Drop for Ige {
    fn drop(&mut self) {
        // The key schedule wipes itself (aes's `zeroize`).
        self.prev_c.zeroize();
        self.prev_p.zeroize();
    }
}

impl ZeroizeOnDrop for Ige {}


#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    fn hex(s: &str) -> Vec<u8> {
        (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()
    }

    fn arr<const N: usize>(bytes: &[u8]) -> [u8; N] {
        bytes.try_into().unwrap()
    }

    type Fields = BTreeMap<String, String>;

    /// The vectors of one kind in tests/mtproto/vectors.txt (gen.py's).
    fn vectors(kind: &str) -> Vec<(String, Fields)> {
        let all: Vec<_> = include_str!("../tests/mtproto/vectors.txt")
            .lines()
            .filter_map(|l| {
                let mut words = l.split(' ');
                (words.next() == Some(kind)).then(|| {
                    let name = words.next().unwrap().to_string();
                    let fields = words.map(|w| w.split_once('=').unwrap()).map(|(k, v)| (k.to_string(), v.to_string())).collect();
                    (name, fields)
                })
            })
            .collect();
        assert!(!all.is_empty(), "no {kind} vectors");
        all
    }

    fn bytes(f: &Fields, k: &str) -> Vec<u8> {
        hex(&f[k])
    }

    fn int(f: &Fields, k: &str) -> i64 {
        f[k].parse().unwrap()
    }

    fn dh_vector() -> Fields {
        vectors("dh").remove(0).1
    }

    fn telegram_p() -> [u8; KEY_LEN] {
        arr(&bytes(&dh_vector(), "p"))
    }

    /// The tests that read or fill the cache of verified primes, one at a
    /// time (the cache is the process's).
    static CACHE: Mutex<()> = Mutex::new(());

    /// A message sealed with any plaintext at all, the checks seal_padded
    /// makes skipped: what a forger who holds the key could send.
    fn forge(key: &[u8; KEY_LEN], x: usize, plain: &[u8]) -> ([u8; 16], Vec<u8>) {
        let mk = msg_key(key, x, plain).unwrap();
        let (k, iv) = kdf(key, x, &mk).unwrap();
        let mut ct = plain.to_vec();
        Ige::new(&k, &iv, true).update(&mut ct).unwrap();
        (mk, ct)
    }

    fn split(sealed: &[u8]) -> ([u8; 16], &[u8]) {
        (arr(&sealed[..16]), &sealed[16..])
    }

    // ---- IGE ------------------------------------------------------------

    /// OpenSSL's test/igetest.c, ige_test_vectors: AES-128 (IGE is the
    /// same mode over any block cipher, and these are the vectors there
    /// are), vector 0 encrypting and vector 1 decrypting.
    #[test]
    fn ige_agrees_with_openssl() {
        let key = hex("000102030405060708090a0b0c0d0e0f");
        let cipher = ::aes::Aes128::new(GenericArray::from_slice(&key));
        let iv = hex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f");
        let (mut c, mut p) = (arr(&iv[..16]), arr(&iv[16..]));
        let mut data = [0u8; 32];
        ige(&cipher, true, &mut c, &mut p, &mut data);
        assert_eq!(data.to_vec(), hex("1a8519a6557be652e9da8e43da4ef4453cf456b4ca488aa383c79c98b34797cb"));
        let (mut c, mut p) = (arr(&iv[..16]), arr(&iv[16..]));
        ige(&cipher, false, &mut c, &mut p, &mut data);
        assert_eq!(data, [0u8; 32], "decrypting from the same IV gives the zeros back");

        let key = hex("5468697320697320616e20696d706c65");
        let cipher = ::aes::Aes128::new(GenericArray::from_slice(&key));
        let iv = hex("6d656e746174696f6e206f6620494745206d6f646520666f72204f70656e5353");
        let (mut c, mut p) = (arr(&iv[..16]), arr(&iv[16..]));
        let mut data: [u8; 32] = arr(&hex("4c2e204c6574277320686f70652042656e20676f74206974207269676874210a"));
        ige(&cipher, false, &mut c, &mut p, &mut data);
        assert_eq!(data.to_vec(), hex("99706487a1cde613bc6de0b6f24b1c7aa448c8b9c3403e3467a8cad89340f53b"));
    }

    /// tgcrypto's AES-256-IGE (gen.py), whole and in pieces: the chain runs
    /// across update calls.
    #[test]
    fn ige_agrees_with_tgcrypto_whole_and_in_pieces() {
        for (name, v) in vectors("ige") {
            let (key, iv, plain, cipher) = (arr(&bytes(&v, "key")), arr(&bytes(&v, "iv")), bytes(&v, "plain"), bytes(&v, "cipher"));
            let mut data = plain.clone();
            Ige::new(&key, &iv, true).update(&mut data).unwrap();
            assert_eq!(data, cipher, "{name} encrypt");
            Ige::new(&key, &iv, false).update(&mut data).unwrap();
            assert_eq!(data, plain, "{name} decrypt");
            for piece in [16, 32, 48] {
                let (mut enc, mut dec) = (Ige::new(&key, &iv, true), Ige::new(&key, &iv, false));
                let mut data = plain.clone();
                for chunk in data.chunks_mut(piece) {
                    enc.update(chunk).unwrap();
                }
                assert_eq!(data, cipher, "{name} encrypt in pieces of {piece}");
                for chunk in data.chunks_mut(piece) {
                    dec.update(chunk).unwrap();
                }
                assert_eq!(data, plain, "{name} decrypt in pieces of {piece}");
            }
        }
    }

    #[test]
    fn ige_refuses_part_blocks_and_keeps_its_chain() {
        let (_, v) = vectors("ige").remove(1);
        let (key, iv, plain, cipher) = (arr(&bytes(&v, "key")), arr(&bytes(&v, "iv")), bytes(&v, "plain"), bytes(&v, "cipher"));
        let mut ige = Ige::new(&key, &iv, true);
        let mut data = plain.clone();
        let mut odd = data[..15].to_vec();
        assert_eq!(ige.update(&mut odd), Err(Error::Length));
        assert_eq!(odd, plain[..15], "nothing changed");
        ige.update(&mut data).unwrap();
        assert_eq!(data, cipher, "the refused call left the chain where it was");
        assert_eq!(ige.update(&mut []), Ok(()));
        let shown = format!("{ige:?}");
        assert!(shown.contains("encrypt: true") && !shown.contains("prev"), "{shown}");
    }

    // ---- fingerprints -------------------------------------------------------

    #[test]
    fn key_fingerprints_agree_with_hashlib() {
        for (name, v) in vectors("keyfp") {
            assert_eq!(key_fingerprint(&arr(&bytes(&v, "key"))), int(&v, "fp"), "{name}");
        }
    }

    #[test]
    fn file_fingerprints_agree_with_hashlib() {
        for (name, v) in vectors("filefp") {
            assert_eq!(i64::from(file_fingerprint(&arr(&bytes(&v, "key")), &arr(&bytes(&v, "iv")))), int(&v, "fp"), "{name}");
        }
    }

    // ---- the message key, the KDF, whole messages ------------------------------

    #[test]
    fn msg_key_and_kdf_agree_with_the_formulas() {
        for (name, v) in vectors("kdf") {
            let (key, x) = (arr(&bytes(&v, "key")), int(&v, "x") as usize);
            let mk = msg_key(&key, x, &bytes(&v, "plain")).unwrap();
            assert_eq!(mk.to_vec(), bytes(&v, "msgkey"), "{name}");
            let (k, iv) = kdf(&key, x, &mk).unwrap();
            assert_eq!(k.to_vec(), bytes(&v, "aeskey"), "{name}");
            assert_eq!(iv.to_vec(), bytes(&v, "aesiv"), "{name}");
        }
    }

    #[test]
    fn sides_other_than_0_and_8_are_refused() {
        let key = [7u8; KEY_LEN];
        for x in [1, 4, 16, 88] {
            assert_eq!(msg_key(&key, x, b""), Err(Error::Invalid));
            assert_eq!(kdf(&key, x, &[0; 16]).err(), Some(Error::Invalid));
            assert_eq!(seal(&key, x, b"tl"), Err(Error::Invalid));
            assert_eq!(open(&key, x, &[0; 16], &[0; 32]), Err(Error::Invalid));
        }
    }

    #[test]
    fn whole_messages_agree_with_gen_py_and_open() {
        for (name, v) in vectors("seal") {
            let (key, x, tl) = (arr(&bytes(&v, "key")), int(&v, "x") as usize, bytes(&v, "tl"));
            let out = seal_padded(&key, x, &tl, &bytes(&v, "pad")).unwrap();
            assert_eq!(out, bytes(&v, "out"), "{name}");
            let (mk, ct) = split(&out);
            assert_eq!(open(&key, x, &mk, ct).unwrap(), tl, "{name}");
            assert_eq!(open(&key, 8 - x, &mk, ct), Err(Error::Invalid), "{name}: the other side's x");
        }
    }

    #[test]
    fn every_padding_length_round_trips_on_both_sides() {
        let key: [u8; KEY_LEN] = std::array::from_fn(|i| i as u8);
        for x in [0, 8] {
            for pad in PAD_MIN..=PAD_MAX {
                let tl = vec![0x5a; (16 - (4 + pad) % 16) % 16 + 16];
                let sealed = seal_padded(&key, x, &tl, &vec![0xc3; pad]).unwrap();
                let (mk, ct) = split(&sealed);
                assert_eq!(open(&key, x, &mk, ct).unwrap(), tl, "x {x} pad {pad}");
            }
        }
    }

    #[test]
    fn seal_pads_16_to_79_bytes_at_random() {
        let key = [9u8; KEY_LEN];
        // Every length and every random byte: the padding stays in bounds,
        // the whole is whole blocks, and all five block counts occur.
        let mut seen = std::collections::BTreeSet::new();
        for len in 0..100 {
            let mut lens = std::collections::BTreeSet::new();
            for r in 0..=u8::MAX {
                let pad = pad_len(len, r);
                assert!((16..=79).contains(&pad), "{len} {r}: {pad}");
                assert_eq!((4 + len + pad) % 16, 0);
                assert!(MSG_KEY_LEN + 4 + len + pad <= len + SEAL_OVERHEAD);
                seen.insert(pad.div_ceil(16));
                lens.insert(pad);
            }
            assert_eq!(lens.len(), 4, "{len}: one to four blocks beyond the next 16: {lens:?}");
        }
        assert_eq!(seen.len(), 5, "one to four blocks beyond the next 16 (plus a rounding one): {seen:?}");
        // seal itself, with its random byte: each sample in bounds and opening again.
        for x in [0, 8] {
            for len in 0..100 {
                let tl = vec![1u8; len];
                let sealed = seal(&key, x, &tl).unwrap();
                let pad = sealed.len() - 16 - 4 - len;
                assert!((16..=79).contains(&pad), "{pad}");
                assert_eq!((pad + 4 + len) % 16, 0);
                assert_eq!((sealed.len() - 16) % 16, 0);
                assert!(sealed.len() <= len + SEAL_OVERHEAD);
                let (mk, ct) = split(&sealed);
                assert_eq!(open(&key, x, &mk, ct).unwrap(), tl);
            }
        }
        assert_ne!(seal(&key, 0, b"same").unwrap(), seal(&key, 0, b"same").unwrap(), "the padding is random");
    }

    #[test]
    fn seal_padded_refuses_padding_the_spec_does_not_allow() {
        let key = [1u8; KEY_LEN];
        assert_eq!(seal_padded(&key, 0, &[0; 4], &[0; 8]), Err(Error::Length), "under 12");
        assert_eq!(seal_padded(&key, 0, &[0; 12], &[0; 1040]), Err(Error::Length), "over 1024");
        assert_eq!(seal_padded(&key, 0, &[0; 4], &[0; 13]), Err(Error::Length), "not a multiple of 16");
        assert_eq!(seal_padded(&key, 4, &[0; 4], &[0; 24]), Err(Error::Invalid), "x");
    }

    #[test]
    fn open_refuses_every_damaged_message_alike() {
        let key = [3u8; KEY_LEN];
        let sealed = seal(&key, 8, b"a TL object").unwrap();
        let (mk, ct) = split(&sealed);
        let mut bad_mk = mk;
        bad_mk[15] ^= 1;
        assert_eq!(open(&key, 8, &bad_mk, ct), Err(Error::Invalid), "a flipped msg_key byte");
        for at in [0, ct.len() / 2, ct.len() - 1] {
            let mut bad = ct.to_vec();
            bad[at] ^= 0x80;
            assert_eq!(open(&key, 8, &mk, &bad), Err(Error::Invalid), "a flipped ciphertext byte at {at}");
        }
        let mut other = key;
        other[100] ^= 1;
        assert_eq!(open(&other, 8, &mk, ct), Err(Error::Invalid), "another key");
        for short in [0, 15, 17, ct.len() - 1] {
            assert_eq!(open(&key, 8, &mk, &ct[..short]), Err(Error::Invalid), "{short} bytes");
        }
        assert_eq!(open(&key, 8, &mk, &ct[..ct.len() - 16]), Err(Error::Invalid), "a block short");
        // Authentic messages (the msg_key right) whose framing is not.
        let frame = |len: u32, body: usize| [&len.to_le_bytes()[..], &vec![0x11; body]].concat();
        for (why, plain) in [
            ("padding 8", frame(4, 12)),
            ("padding 11", frame(1, 12)),
            ("padding 1036", frame(0, 1036)),
            ("a length past the end", frame(29, 28)),
            ("a length of 2^32 - 1", frame(u32::MAX, 28)),
        ] {
            let (mk, ct) = forge(&key, 0, &plain);
            assert_eq!(open(&key, 0, &mk, &ct), Err(Error::Invalid), "{why}");
        }
        let (mk, ct) = forge(&key, 0, &frame(16, 28));
        assert_eq!(open(&key, 0, &mk, &ct).unwrap(), vec![0x11; 16], "padding 12 is the least that opens");
        let (mk, ct) = forge(&key, 0, &frame(12, 1036));
        assert_eq!(open(&key, 0, &mk, &ct).unwrap(), vec![0x11; 12], "padding 1024 the most");
    }

    #[test]
    fn open_judges_python_forged_framing_alike() {
        for (name, v) in vectors("forged") {
            let (key, x, out) = (arr(&bytes(&v, "key")), int(&v, "x") as usize, bytes(&v, "out"));
            let (mk, ct) = split(&out);
            match v["verdict"].as_str() {
                "ok" => assert_eq!(open(&key, x, &mk, ct).unwrap(), bytes(&v, "tl"), "{name}"),
                _ => assert_eq!(open(&key, x, &mk, ct), Err(Error::Invalid), "{name}"),
            }
        }
    }

    // ---- Diffie-Hellman -------------------------------------------------------

    #[test]
    fn dh_agrees_with_python_over_telegrams_prime() {
        let v = dh_vector();
        let (p, g) = (telegram_p(), int(&v, "g") as i32);
        let (a, b, ga, gb) = (arr(&bytes(&v, "a")), arr(&bytes(&v, "b")), bytes(&v, "ga"), bytes(&v, "gb"));
        assert_eq!(dh_check(&p, g, Some(&ga)), Ok(()));
        assert_eq!(dh_check(&p, g, Some(&gb)), Ok(()));
        let key = dh_agree(&p, &a, &gb).unwrap();
        assert_eq!(key.to_vec(), bytes(&v, "key"));
        assert_eq!(*dh_agree(&p, &b, &ga).unwrap(), *key);
        assert_eq!(key_fingerprint(&key), int(&v, "fp"));
    }

    #[test]
    fn a_fresh_keypair_agrees_with_the_other_side() {
        let v = dh_vector();
        let (p, b, gb) = (telegram_p(), arr(&bytes(&v, "b")), bytes(&v, "gb"));
        let (a, ga) = dh_keypair(&p, 3, &[0x5c; KEY_LEN]).unwrap();
        assert_eq!(dh_check(&p, 3, Some(&ga)), Ok(()), "g_a is in the range a peer accepts");
        assert_eq!(*dh_agree(&p, &a, &gb).unwrap(), *dh_agree(&p, &b, &ga).unwrap());
        let (a2, ga2) = dh_keypair(&p, 3, &[0x5c; KEY_LEN]).unwrap();
        assert_ne!(*a, *a2, "the server's random alone does not make a");
        assert_ne!(ga, ga2);
    }

    #[test]
    fn a_keypair_is_refused_in_a_group_that_fails_the_checks() {
        let p = telegram_p();
        assert_eq!(dh_keypair(&p, 2, &[0; KEY_LEN]).err(), Some(Error::Invalid), "g = 2 with p = 3 mod 8");
        let composite = vectors("prime").into_iter().find(|(n, _)| n == "composite-g2").unwrap().1;
        assert_eq!(dh_keypair(&arr(&bytes(&composite, "p")), 2, &[0; KEY_LEN]).err(), Some(Error::Invalid));
    }

    #[test]
    fn the_prime_check_accepts_safe_primes_and_refuses_the_rest() {
        let _cache = CACHE.lock().unwrap_or_else(|e| e.into_inner());
        for (name, v) in vectors("prime") {
            let (p, g): ([u8; KEY_LEN], i32) = (arr(&bytes(&v, "p")), int(&v, "g") as i32);
            let expect = if v["verdict"] == "ok" { Ok(()) } else { Err(Error::Invalid) };
            assert_eq!(dh_check(&p, g, None), expect, "{name}");
            let digest: [u8; 32] = Sha256::digest(p).into();
            match v["verdict"].as_str() {
                "ok" => assert!(is_verified(&digest), "{name} is remembered"),
                "notsafe" | "composite" => assert!(!is_verified(&digest), "{name} is not"),
                _ => {}
            }
            // Twice: the second time from the cache, with the same answer.
            assert_eq!(dh_check(&p, g, None), expect, "{name} again");
        }
        // Below 2^2047: refused before any test.
        let mut low = telegram_p();
        low[0] &= 0x7f;
        assert_eq!(dh_check(&low, 4, None), Err(Error::Invalid));
    }

    #[test]
    fn generators_are_2_to_7_with_their_conditions() {
        let p = telegram_p();
        // Telegram's p: 3 mod 8, 2 mod 3, 3 mod 5, 11 mod 24, 6 mod 7.
        for (g, ok) in [(-1, false), (0, false), (1, false), (2, false), (3, true), (4, true), (5, false), (6, false), (7, true), (8, false)] {
            assert_eq!(dh_check(&p, g, None).is_ok(), ok, "g = {g}");
        }
        // The other residues, on small numbers.
        let n = |v: u32| {
            let mut b = [0u8; KEY_LEN];
            b[KEY_LEN - 4..].copy_from_slice(&v.to_be_bytes());
            b
        };
        assert!(generator_ok(&n(7), 2) && generator_ok(&n(4), 5) && generator_ok(&n(19), 6) && generator_ok(&n(23), 6));
        assert!(generator_ok(&n(3), 7) && generator_ok(&n(5), 7) && !generator_ok(&n(4), 7));
        assert_eq!(small_mod(&[1, 0], 7), 256 % 7);
    }

    #[test]
    fn peer_values_must_lie_between_2_to_the_1984_and_p_minus_that() {
        let p = telegram_p();
        let pi = Int::from_be_slice(&p);
        let bound = Int::ONE.shl_vartime(1984);
        let be = |x: Int| {
            let mut b = [0u8; KEY_LEN];
            to_bytes(&x, &mut b);
            b
        };
        for (what, value, ok) in [
            ("1", Int::ONE, false),
            ("p - 1", pi.wrapping_sub(&Int::ONE), false),
            ("2^1984 - 1", bound.wrapping_sub(&Int::ONE), false),
            ("p - 2^1984 + 1", pi.wrapping_sub(&bound).wrapping_add(&Int::ONE), false),
            ("p", pi, false),
            ("2^1984", bound, true),
            ("p - 2^1984", pi.wrapping_sub(&bound), true),
        ] {
            assert_eq!(dh_check(&p, 3, Some(&be(value))).is_ok(), ok, "{what}");
            assert_eq!(dh_agree(&p, &[1; KEY_LEN], &be(value)).is_ok(), ok, "{what}");
        }
        // Shorter is the same number (leading zeros dropped), longer is refused.
        let v = be(bound);
        assert_eq!(dh_check(&p, 3, Some(&v[1..])), Ok(()));
        assert_eq!(dh_check(&p, 3, Some(&[&[0u8][..], &v[..]].concat())), Err(Error::Invalid));
        assert_eq!(dh_check(&p, 3, Some(&[])), Err(Error::Invalid));
    }

    #[test]
    fn agreeing_needs_a_safe_prime() {
        let v = dh_vector();
        let composite = vectors("prime").into_iter().find(|(n, _)| n == "composite-g2").unwrap().1;
        assert_eq!(dh_agree(&arr(&bytes(&composite, "p")), &[1; KEY_LEN], &bytes(&v, "gb")).err(), Some(Error::Invalid));
    }

    #[test]
    fn the_cache_keeps_the_last_eight() {
        let _cache = CACHE.lock().unwrap_or_else(|e| e.into_inner());
        let fakes: Vec<[u8; 32]> = (0..=VERIFIED_MAX as u8).map(|i| [i ^ 0xee; 32]).collect();
        for f in &fakes {
            remember(*f);
        }
        assert!(!is_verified(&fakes[0]), "the oldest went");
        assert!(fakes[1..].iter().all(is_verified));
        assert_eq!(verified().lock().unwrap().len(), VERIFIED_MAX);
        assert!(is_verified(&KNOWN_SAFE[0]), "the built-in table is not the cache");
    }

    #[test]
    fn integers_become_256_bytes_with_leading_zeros() {
        let mut out = [0xffu8; KEY_LEN];
        to_bytes(&Int::from_u16(0x0102), &mut out);
        assert_eq!(out[..254], [0u8; 254]);
        assert_eq!(out[254..], [1, 2]);
    }
}
