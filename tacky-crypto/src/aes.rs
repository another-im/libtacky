//! AES: CBC and CTR for libomemo-c and SQLCipher, GCM for the envelopes.
//!
//! Keys of 16, 24 and 32 bytes are all taken, because libomemo-c asked for
//! all three when it was in the tree (`SG_CIPHER_AES_CBC_PKCS5`, `SG_CIPHER_AES_CTR_NOPADDING`);
//! SQLCipher and tackycrypto use 32 alone. Any other key length is
//! [`Error::Length`].
//!
//! Each mode is written once, generic over the block cipher, and the key
//! length is judged in one place, the `keyed!` macro, which picks the AES
//! size.

use ::aes::cipher::block_padding::{NoPadding, Pkcs7};
use ::aes::cipher::consts::{U12, U16};
use ::aes::cipher::generic_array::GenericArray;
use ::aes::cipher::{
    BlockCipher, BlockDecrypt, BlockDecryptMut, BlockEncrypt, BlockEncryptMut, BlockSizeUser,
    InnerIvInit, KeyInit, StreamCipher,
};
use aes_gcm::AesGcm;
use aes_gcm::aead::{Aead, Payload};
use zeroize::{Zeroize, ZeroizeOnDrop};

use crate::Error;

/// Evaluates `$body` with `$aes` bound to the AES cipher keyed by `$key`,
/// AES-128, -192 or -256 by the key's length, and to [`Error::Length`] for
/// any other. A macro rather than a generic function because the three
/// ciphers are three types: the body is compiled once for each, and the
/// match is the one place a key length is judged.
macro_rules! keyed {
    ($key:expr, |$aes:ident| $body:expr) => {
        // `from_slice` panics on a length mismatch, which each arm has
        // already ruled out.
        match $key.len() {
            16 => {
                let $aes = ::aes::Aes128::new(GenericArray::from_slice($key));
                $body
            }
            24 => {
                let $aes = ::aes::Aes192::new(GenericArray::from_slice($key));
                $body
            }
            32 => {
                let $aes = ::aes::Aes256::new(GenericArray::from_slice($key));
                $body
            }
            _ => Err(Error::Length),
        }
    };
}

/// How a block cipher call treats its input.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    /// CBC with PKCS#7 padding: the output is the input rounded up to the
    /// next whole block, and a decrypt refuses bad padding as
    /// [`Error::Invalid`]. libomemo-c's `SG_CIPHER_AES_CBC_PKCS5`.
    CbcPkcs7,
    /// CBC without padding: the input must be whole blocks
    /// ([`Error::Length`] otherwise). SQLCipher's page cipher.
    CbcNoPadding,
    /// CTR with a big-endian 128-bit counter starting at the IV, any input
    /// length. libomemo-c's `SG_CIPHER_AES_CTR_NOPADDING`.
    Ctr,
}

/// Encrypt `plaintext` under `key` and `iv` in `mode`.
pub fn encrypt(mode: Mode, key: &[u8], iv: &[u8; 16], plaintext: &[u8]) -> Result<Vec<u8>, Error> {
    keyed!(key, |aes| encrypt_with(aes, mode, iv, plaintext))
}

/// Decrypt `ciphertext` under `key` and `iv` in `mode`.
///
/// CBC ciphertext is whole blocks in either mode, padded or not, so any
/// other length is [`Error::Length`] before the padding is looked at.
pub fn decrypt(mode: Mode, key: &[u8], iv: &[u8; 16], ciphertext: &[u8]) -> Result<Vec<u8>, Error> {
    keyed!(key, |aes| decrypt_with(aes, mode, iv, ciphertext))
}

/// AES-GCM: `plaintext` under `key` (16, 24 or 32 bytes) and `nonce`, with
/// `aad` authenticated alongside. The nonce is 12 bytes, GCM's own size,
/// or 16, which OMEMO 0.3 clients before 2018 and XEP-0454 files still
/// carry (a 16-byte IV goes through GHASH to the counter, as the
/// specification says, and the aes-gcm crate does that); any other length
/// is [`Error::Length`]. The result is the ciphertext followed by the
/// 16-byte tag, the order the RustCrypto crates, tackycrypto's envelopes
/// (which move the tag in front themselves) and most wire formats use.
pub fn gcm_seal(key: &[u8], nonce: &[u8], aad: &[u8], plaintext: &[u8]) -> Result<Vec<u8>, Error> {
    // GCM's only other refusal on this side is a plaintext past its
    // 2^36 - 32 byte limit, which is a length like any other.
    nonced!(nonce, |N| keyed!(key, |aes| {
        AesGcm::<_, N>::from(aes)
            .encrypt(GenericArray::from_slice(nonce), Payload { msg: plaintext, aad })
            .or(Err(Error::Length))
    }))
}

/// The inverse of [`gcm_seal`]: `sealed` is ciphertext followed by its tag.
/// A tag that does not verify is [`Error::Invalid`], and nothing of the
/// plaintext is returned.
///
/// A `sealed` shorter than the tag is [`Error::Invalid`] as well, not
/// [`Error::Length`]: it is a forgery like any other, and a caller handling
/// a received envelope has one refusal to treat, not two.
pub fn gcm_open(key: &[u8], nonce: &[u8], aad: &[u8], sealed: &[u8]) -> Result<Vec<u8>, Error> {
    nonced!(nonce, |N| keyed!(key, |aes| {
        AesGcm::<_, N>::from(aes)
            .decrypt(GenericArray::from_slice(nonce), Payload { msg: sealed, aad })
            .or(Err(Error::Invalid))
    }))
}

/// AES-GCM under one key, set up once: the key schedule and the GHASH key
/// H are made by [`GcmKey::new`] and serve every [`GcmKey::seal`] and
/// [`GcmKey::open`] after, where [`gcm_seal`] and [`gcm_open`] make them
/// again on every call. For a key that seals many short messages (a call's
/// media frames, fifty a second per track under one key). The same cipher
/// as those two, byte for byte, for 12-byte nonces; any other nonce is
/// [`Error::Length`]. Wiped when dropped, as aes-gcm's state wipes itself
/// (the key schedule by aes's `zeroize`, H by polyval's).
pub struct GcmKey(GcmKeyed);

/// The three AES sizes as three types, [`GcmKey`]'s choice made once.
enum GcmKeyed {
    Aes128(AesGcm<::aes::Aes128, U12>),
    Aes192(AesGcm<::aes::Aes192, U12>),
    Aes256(AesGcm<::aes::Aes256, U12>),
}

impl std::fmt::Debug for GcmKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // Nothing of the key.
        f.debug_struct("GcmKey").finish_non_exhaustive()
    }
}

impl GcmKey {
    /// The key (16, 24 or 32 bytes) set up; [`Error::Length`] for any
    /// other length.
    pub fn new(key: &[u8]) -> Result<GcmKey, Error> {
        keyed!(key, |aes| Ok(GcmKey(aes.into_keyed())))
    }

    /// [`gcm_seal`] under this key.
    pub fn seal(&self, nonce: &[u8], aad: &[u8], plaintext: &[u8]) -> Result<Vec<u8>, Error> {
        let nonce = nonce12(nonce)?;
        let payload = Payload { msg: plaintext, aad };
        match &self.0 {
            GcmKeyed::Aes128(c) => c.encrypt(nonce, payload),
            GcmKeyed::Aes192(c) => c.encrypt(nonce, payload),
            GcmKeyed::Aes256(c) => c.encrypt(nonce, payload),
        }
        .or(Err(Error::Length))
    }

    /// [`gcm_open`] under this key: a tag that does not verify, or a
    /// `sealed` shorter than the tag, is [`Error::Invalid`].
    pub fn open(&self, nonce: &[u8], aad: &[u8], sealed: &[u8]) -> Result<Vec<u8>, Error> {
        let nonce = nonce12(nonce)?;
        let payload = Payload { msg: sealed, aad };
        match &self.0 {
            GcmKeyed::Aes128(c) => c.decrypt(nonce, payload),
            GcmKeyed::Aes192(c) => c.decrypt(nonce, payload),
            GcmKeyed::Aes256(c) => c.decrypt(nonce, payload),
        }
        .or(Err(Error::Invalid))
    }
}

/// A 12-byte nonce as aes-gcm takes it; [`Error::Length`] for another.
fn nonce12(nonce: &[u8]) -> Result<&GenericArray<u8, U12>, Error> {
    if nonce.len() == 12 { Ok(GenericArray::from_slice(nonce)) } else { Err(Error::Length) }
}

/// [`GcmKey`]'s variant for whichever AES `keyed!` picked.
trait IntoGcmKeyed {
    fn into_keyed(self) -> GcmKeyed;
}

impl IntoGcmKeyed for ::aes::Aes128 {
    fn into_keyed(self) -> GcmKeyed {
        GcmKeyed::Aes128(AesGcm::from(self))
    }
}

impl IntoGcmKeyed for ::aes::Aes192 {
    fn into_keyed(self) -> GcmKeyed {
        GcmKeyed::Aes192(AesGcm::from(self))
    }
}

impl IntoGcmKeyed for ::aes::Aes256 {
    fn into_keyed(self) -> GcmKeyed {
        GcmKeyed::Aes256(AesGcm::from(self))
    }
}

/// AES-GCM fed in pieces, with no associated data: a file too large to
/// hold whole (an attachment of hundreds of megabytes, XEP-0454 or a direct
/// transfer's JET), sealed or opened a buffer at a time in place, the tag
/// computed at the end. The same cipher as [`gcm_seal`] and [`gcm_open`],
/// byte for byte, for a nonce of 12 or 16 bytes. Opening hands out
/// plaintext before the tag is known: the caller keeps it aside (a `.part`
/// file) until [`GcmStream::tag`] matches the tag that came with it.
///
/// Wiped when dropped: the key schedule inside the CTR state (aes's
/// `zeroize`) and the GHASH key H (polyval's) wipe themselves; E_K(J0) and
/// the part block kept for GHASH are wiped here.
pub struct GcmStream {
    ctr: Box<dyn StreamCipher + Send>,
    ghash: ghash::GHash,
    pending: [u8; 16],
    pending_len: usize,
    len: u64,
    ek_j0: [u8; 16],
    seal: bool,
}

impl std::fmt::Debug for GcmStream {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // Nothing of the key, the keystream or the hash state.
        f.debug_struct("GcmStream").field("len", &self.len).field("seal", &self.seal).finish_non_exhaustive()
    }
}

impl GcmStream {
    /// A stream under `key` (16, 24 or 32 bytes) and `nonce` (12 or 16),
    /// sealing when `seal`, else opening; [`Error::Length`] for any other.
    pub fn new(key: &[u8], nonce: &[u8], seal: bool) -> Result<GcmStream, Error> {
        if nonce.len() != 12 && nonce.len() != 16 {
            return Err(Error::Length);
        }
        keyed!(key, |aes| Ok(gcm_stream_with(aes, nonce, seal)))
    }

    /// The next piece, ciphered in place: plaintext to ciphertext when
    /// sealing, the other way when opening.
    pub fn update(&mut self, data: &mut [u8]) {
        if self.seal {
            self.ctr.apply_keystream(data);
            self.hash(data);
        } else {
            self.hash(data);
            self.ctr.apply_keystream(data);
        }
        self.len += data.len() as u64;
    }

    /// GHASH over the ciphertext, whole blocks at a time; a part block is
    /// kept until the next piece fills it.
    fn hash(&mut self, mut c: &[u8]) {
        use ghash::universal_hash::UniversalHash;
        if self.pending_len > 0 {
            let take = (16 - self.pending_len).min(c.len());
            self.pending[self.pending_len..self.pending_len + take].copy_from_slice(&c[..take]);
            self.pending_len += take;
            c = &c[take..];
            if self.pending_len < 16 {
                return;
            }
            self.ghash.update(&[*GenericArray::from_slice(&self.pending)]);
            self.pending_len = 0;
        }
        let whole = c.len() / 16 * 16;
        for block in c[..whole].chunks_exact(16) {
            self.ghash.update(&[*GenericArray::from_slice(block)]);
        }
        let rest = &c[whole..];
        self.pending[..rest.len()].copy_from_slice(rest);
        self.pending_len = rest.len();
    }

    /// The tag over everything ciphered: what sealing appends, what opening
    /// compares (in constant time, the caller's) with the one received.
    pub fn tag(mut self) -> [u8; 16] {
        use ghash::universal_hash::UniversalHash;
        if self.pending_len > 0 {
            self.ghash.update_padded(&self.pending[..self.pending_len]);
        }
        let mut lengths = [0u8; 16];
        lengths[8..].copy_from_slice(&(self.len * 8).to_be_bytes());
        self.ghash.update(&[lengths.into()]);
        // A copy to finish (finalize takes the state, and Drop keeps
        // `self` whole); the copy wipes itself as the original does.
        let mut s = self.ghash.clone().finalize();
        let mut tag = [0u8; 16];
        for i in 0..16 {
            tag[i] = s[i] ^ self.ek_j0[i];
        }
        s.as_mut_slice().zeroize();
        tag
    }
}

impl GcmStream {
    /// What Drop wipes of its own.
    fn wipe(&mut self) {
        self.ek_j0.zeroize();
        self.pending.zeroize();
        self.pending_len = 0;
    }
}

impl Drop for GcmStream {
    fn drop(&mut self) {
        self.wipe();
    }
}

impl ZeroizeOnDrop for GcmStream {}

fn gcm_stream_with<C: Aes + Clone + Send + 'static>(aes: C, nonce: &[u8], seal: bool) -> GcmStream {
    use ghash::universal_hash::{KeyInit as _, UniversalHash};
    let mut h = GenericArray::default();
    aes.encrypt_block(&mut h);
    // J0: the nonce and a counter of 1 for 12 bytes, else GHASH of the
    // nonce and its length (NIST SP 800-38D, 7.1).
    let mut j0: [u8; 16] = if nonce.len() == 12 {
        let mut j = [0u8; 16];
        j[..12].copy_from_slice(nonce);
        j[15] = 1;
        j
    } else {
        let mut g = ghash::GHash::new(&h);
        g.update_padded(nonce);
        let mut lengths = [0u8; 16];
        lengths[8..].copy_from_slice(&((nonce.len() as u64) * 8).to_be_bytes());
        g.update(&[lengths.into()]);
        g.finalize().into()
    };
    let mut ek_j0 = GenericArray::from(j0);
    aes.encrypt_block(&mut ek_j0);
    let mut first = j0;
    let counter = u32::from_be_bytes(first[12..].try_into().expect("four bytes")).wrapping_add(1);
    first[12..].copy_from_slice(&counter.to_be_bytes());
    let core = ctr::CtrCore::inner_iv_init(aes, &first.into());
    let stream = GcmStream {
        ctr: Box::new(ctr::Ctr32BE::<C>::from_core(core)),
        ghash: ghash::GHash::new(&h),
        pending: [0; 16],
        pending_len: 0,
        len: 0,
        ek_j0: ek_j0.into(),
        seal,
    };
    // The stack copies: H, J0 (with a 16-byte nonce, GHASH of it under H),
    // the first counter block and E_K(J0).
    h.as_mut_slice().zeroize();
    ek_j0.as_mut_slice().zeroize();
    j0.zeroize();
    first.zeroize();
    stream
}

/// Evaluates `$body` with `$n` the type-level length of `$nonce`, 12 or 16
/// bytes, and to [`Error::Length`] for any other: the one place a nonce
/// length is judged, as [`keyed!`] is for keys.
macro_rules! nonced {
    ($nonce:expr, |$n:ident| $body:expr) => {
        match $nonce.len() {
            12 => {
                type $n = U12;
                $body
            }
            16 => {
                type $n = U16;
                $body
            }
            _ => Err(Error::Length),
        }
    };
}
use nonced;

/// What the modes need of a block cipher: 128-bit blocks, both directions.
/// The three AES sizes are it, and a named bound keeps it out of every
/// signature below.
trait Aes: BlockCipher + BlockEncrypt + BlockDecrypt + BlockSizeUser<BlockSize = U16> {}

impl<C: BlockCipher + BlockEncrypt + BlockDecrypt + BlockSizeUser<BlockSize = U16>> Aes for C {}

fn encrypt_with<C: Aes>(aes: C, mode: Mode, iv: &[u8; 16], plaintext: &[u8]) -> Result<Vec<u8>, Error> {
    if mode == Mode::Ctr {
        return Ok(keystream(aes, iv, plaintext));
    }
    let cbc = cbc::Encryptor::<C>::inner_iv_init(aes, iv.into());
    Ok(match mode {
        Mode::CbcPkcs7 => cbc.encrypt_padded_vec_mut::<Pkcs7>(plaintext),
        // `NoPadding` panics on a partial last block rather than refusing
        // it, so the length is checked first.
        _ => cbc.encrypt_padded_vec_mut::<NoPadding>(whole_blocks(plaintext)?),
    })
}

fn decrypt_with<C: Aes>(aes: C, mode: Mode, iv: &[u8; 16], ciphertext: &[u8]) -> Result<Vec<u8>, Error> {
    if mode == Mode::Ctr {
        return Ok(keystream(aes, iv, ciphertext));
    }
    let cbc = cbc::Decryptor::<C>::inner_iv_init(aes, iv.into());
    let ciphertext = whole_blocks(ciphertext)?;
    // With whole blocks in hand only the PKCS#7 padding check can fail.
    match mode {
        Mode::CbcPkcs7 => cbc.decrypt_padded_vec_mut::<Pkcs7>(ciphertext),
        _ => cbc.decrypt_padded_vec_mut::<NoPadding>(ciphertext),
    }
    .or(Err(Error::Invalid))
}

/// CTR is its own inverse: the keystream XORed onto the input, either way.
fn keystream<C: Aes>(aes: C, iv: &[u8; 16], input: &[u8]) -> Vec<u8> {
    let mut output = input.to_vec();
    let core = ctr::CtrCore::inner_iv_init(aes, iv.into());
    ctr::Ctr128BE::<C>::from_core(core).apply_keystream(&mut output);
    output
}

/// `input` if it is whole AES blocks, [`Error::Length`] if not.
fn whole_blocks(input: &[u8]) -> Result<&[u8], Error> {
    if input.len() % 16 == 0 { Ok(input) } else { Err(Error::Length) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_gcm_stream_wipes_itself_when_dropped() {
        fn wiped<T: ZeroizeOnDrop>(_: &T) {}
        let mut s = GcmStream::new(&[7u8; 32], &[1u8; 16], false).unwrap();
        wiped(&s);
        s.update(&mut [5u8; 21]);
        assert_ne!(s.ek_j0, [0; 16]);
        assert_ne!(s.pending[..5], [0; 5]);
        s.wipe();
        assert_eq!((s.ek_j0, s.pending, s.pending_len), ([0; 16], [0; 16], 0));
    }

    fn hex(s: &str) -> Vec<u8> {
        assert!(s.len() % 2 == 0, "odd hex string");
        (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()
    }

    fn iv(s: &str) -> [u8; 16] {
        hex(s).try_into().unwrap()
    }

    // NIST SP 800-38A, "Recommendation for Block Cipher Modes of Operation"
    // (2001), appendix F: one plaintext and key per AES size for every mode.
    const SP800_38A_PLAINTEXT: &str = "6bc1bee22e409f96e93d7e117393172a\
        ae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411e5fbc1191a0a52ef\
        f69f2445df4f9b17ad2b417be66c3710";
    const SP800_38A_KEYS: [&str; 3] = [
        "2b7e151628aed2a6abf7158809cf4f3c",
        "8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b",
        "603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4",
    ];

    // F.2.1, F.2.3 and F.2.5: CBC-AES128, -AES192 and -AES256.Encrypt.
    const CBC_IV: &str = "000102030405060708090a0b0c0d0e0f";
    const CBC_CIPHERTEXTS: [&str; 3] = [
        "7649abac8119b246cee98e9b12e9197d5086cb9b507219ee95db113a917678b2\
         73bed6b8e3c1743b7116e69e222295163ff1caa1681fac09120eca307586e1a7",
        "4f021db243bc633d7178183a9fa071e8b4d9ada9ad7dedf4e5e738763f69145a\
         571b242012fb7ae07fa9baac3df102e008b0e27988598881d920a9e64f5615cd",
        "f58c4c04d6e5f1ba779eabfb5f7bfbd69cfc4e967edb808d679f777bc6702c7d\
         39f23369a9d9bacfa530e26304231461b2eb05e2c39be9fcda6c19078c6a9d1b",
    ];

    // F.5.1, F.5.3 and F.5.5: CTR-AES128, -AES192 and -AES256.Encrypt, with
    // the four counter blocks the appendix lists. The second carries into
    // the fifteenth byte, which a 64-bit or 32-bit counter would also do;
    // `ctr_counter_is_128_bits` tells those apart.
    const CTR_COUNTER_BLOCKS: [&str; 4] = [
        "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff",
        "f0f1f2f3f4f5f6f7f8f9fafbfcfdff00",
        "f0f1f2f3f4f5f6f7f8f9fafbfcfdff01",
        "f0f1f2f3f4f5f6f7f8f9fafbfcfdff02",
    ];
    const CTR_CIPHERTEXTS: [&str; 3] = [
        "874d6191b620e3261bef6864990db6ce9806f66b7970fdff8617187bb9fffdff\
         5ae4df3edbd5d35e5b4f09020db03eab1e031dda2fbe03d1792170a0f3009cee",
        "1abc932417521ca24f2b0459fe7e6e0b090339ec0aa6faefd5ccc2c6f4ce8e94\
         1e36b26bd1ebc670d1bd1d665620abf74f78a7f6d29809585a97daec58c6b050",
        "601ec313775789a5b7a7f504bbf3d228f443e3ca4d62b59aca84e990cacaf5c5\
         2b0930daa23de94ce87017ba2d84988ddfc9c58db67aada613c2dd08457941a6",
    ];

    /// One block through the bare cipher: CBC of a single block under an
    /// all-zero IV is exactly that.
    fn ecb(key: &[u8], block: &[u8]) -> Vec<u8> {
        encrypt(Mode::CbcNoPadding, key, &[0; 16], block).unwrap()
    }

    #[test]
    fn cbc_known_answers() {
        let plaintext = hex(SP800_38A_PLAINTEXT);
        for (key, ciphertext) in SP800_38A_KEYS.iter().zip(CBC_CIPHERTEXTS) {
            let (key, ciphertext) = (hex(key), hex(ciphertext));
            assert_eq!(encrypt(Mode::CbcNoPadding, &key, &iv(CBC_IV), &plaintext), Ok(ciphertext.clone()));
            assert_eq!(decrypt(Mode::CbcNoPadding, &key, &iv(CBC_IV), &ciphertext), Ok(plaintext.clone()));
        }
    }

    #[test]
    fn ctr_known_answers() {
        let plaintext = hex(SP800_38A_PLAINTEXT);
        let counter = iv(CTR_COUNTER_BLOCKS[0]);
        for (key, ciphertext) in SP800_38A_KEYS.iter().zip(CTR_CIPHERTEXTS) {
            let (key, ciphertext) = (hex(key), hex(ciphertext));
            assert_eq!(encrypt(Mode::Ctr, &key, &counter, &plaintext), Ok(ciphertext.clone()));
            assert_eq!(decrypt(Mode::Ctr, &key, &counter, &ciphertext), Ok(plaintext.clone()));
            // The keystream is the published counter blocks enciphered.
            for (i, block) in CTR_COUNTER_BLOCKS.iter().enumerate() {
                let keystream: Vec<u8> =
                    (16 * i..16 * i + 16).map(|j| plaintext[j] ^ ciphertext[j]).collect();
                assert_eq!(ecb(&key, &hex(block)), keystream);
            }
            // Any length, not only whole blocks: a prefix of the stream.
            assert_eq!(encrypt(Mode::Ctr, &key, &counter, &plaintext[..23]), Ok(ciphertext[..23].to_vec()));
        }
    }

    /// OpenSSL's `EVP_aes_*_ctr`, which libomemo-c was written against,
    /// counts over all sixteen bytes: after all ones comes all zeros.
    #[test]
    fn ctr_counter_is_128_bits() {
        let key = hex(SP800_38A_KEYS[0]);
        let stream = encrypt(Mode::Ctr, &key, &[0xff; 16], &[0; 32]).unwrap();
        assert_eq!(stream[..16], ecb(&key, &[0xff; 16]));
        assert_eq!(stream[16..], ecb(&key, &[0; 16]));
    }

    #[test]
    fn pkcs7_round_trips() {
        let iv = iv(CBC_IV);
        for key in SP800_38A_KEYS.map(hex) {
            for len in [0, 1, 15, 16, 17] {
                let plaintext = vec![0x5a; len];
                let ciphertext = encrypt(Mode::CbcPkcs7, &key, &iv, &plaintext).unwrap();
                // Always at least one byte of padding, so a whole block of
                // input gains a whole block.
                assert_eq!(ciphertext.len(), (len / 16 + 1) * 16);
                assert_eq!(decrypt(Mode::CbcPkcs7, &key, &iv, &ciphertext), Ok(plaintext));
            }
        }
    }

    #[test]
    fn pkcs7_refuses_bad_padding() {
        let (key, iv) = (hex(SP800_38A_KEYS[2]), iv(CBC_IV));
        let mut ciphertext = encrypt(Mode::CbcPkcs7, &key, &iv, b"seventeen bytes!!").unwrap();
        // The last block decrypts to noise, which for this key and message
        // does not end in valid padding (a random block would, about one
        // time in 256).
        *ciphertext.last_mut().unwrap() ^= 1;
        assert_eq!(decrypt(Mode::CbcPkcs7, &key, &iv, &ciphertext), Err(Error::Invalid));
        // Nothing at all has no padding block to check either.
        assert_eq!(decrypt(Mode::CbcPkcs7, &key, &iv, &[]), Err(Error::Invalid));
    }

    #[test]
    fn cbc_refuses_partial_blocks() {
        let (key, iv) = (hex(SP800_38A_KEYS[0]), iv(CBC_IV));
        assert_eq!(encrypt(Mode::CbcNoPadding, &key, &iv, &[0; 17]), Err(Error::Length));
        assert_eq!(decrypt(Mode::CbcNoPadding, &key, &iv, &[0; 15]), Err(Error::Length));
        assert_eq!(decrypt(Mode::CbcPkcs7, &key, &iv, &[0; 31]), Err(Error::Length));
    }

    #[test]
    fn wrong_key_lengths() {
        for key in [&[0u8; 0][..], &[0; 15], &[0; 33]] {
            for mode in [Mode::CbcPkcs7, Mode::CbcNoPadding, Mode::Ctr] {
                assert_eq!(encrypt(mode, key, &[0; 16], &[0; 16]), Err(Error::Length));
                assert_eq!(decrypt(mode, key, &[0; 16], &[0; 16]), Err(Error::Length));
            }
            assert_eq!(gcm_seal(key, &[0; 12], &[], &[]), Err(Error::Length));
            assert_eq!(gcm_open(key, &[0; 12], &[], &[0; 16]), Err(Error::Length));
        }
        // And a nonce of any length but 12 or 16, under a good key.
        for nonce in [&[0u8; 0][..], &[0; 11], &[0; 13], &[0; 15], &[0; 17]] {
            assert_eq!(gcm_seal(&[0; 16], nonce, &[], &[]), Err(Error::Length), "{}", nonce.len());
            assert_eq!(gcm_open(&[0; 16], nonce, &[], &[0; 16]), Err(Error::Length), "{}", nonce.len());
        }
    }

    // McGrew and Viega, "The Galois/Counter Mode of Operation (GCM)",
    // revised 2005, appendix B: Test Cases 1-4 (AES-128), 7-8 (AES-192) and
    // 13-16 (AES-256), the vectors NIST's GCM validation was built from.
    const GCM_KEY_3: &str = "feffe9928665731c6d6a8f9467308308";
    const GCM_NONCE_3: &str = "cafebabefacedbaddecaf888";
    const GCM_PLAINTEXT_3: &str = "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72\
        1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255";
    const GCM_AAD_4: &str = "feedfacedeadbeeffeedfacedeadbeefabaddad2";

    struct Gcm {
        case: u32,
        key: String,
        nonce: &'static str,
        aad: &'static str,
        plaintext: &'static str,
        ciphertext: &'static str,
        tag: &'static str,
    }

    fn gcm_cases() -> Vec<Gcm> {
        let zeros = |bytes| "00".repeat(bytes);
        let (z12, z16) = ("000000000000000000000000", "00000000000000000000000000000000");
        let (k3, k15) = (GCM_KEY_3.to_owned(), GCM_KEY_3.repeat(2));
        let (n3, p3, a4) = (GCM_NONCE_3, GCM_PLAINTEXT_3, GCM_AAD_4);
        // Cases 4 and 16 drop the last four bytes of the plaintext.
        let p4 = &GCM_PLAINTEXT_3[..120];
        let case = |case, key, nonce, aad, plaintext, ciphertext, tag| Gcm {
            case,
            key,
            nonce,
            aad,
            plaintext,
            ciphertext,
            tag,
        };
        vec![
            case(1, zeros(16), z12, "", "", "", "58e2fccefa7e3061367f1d57a4e7455a"),
            case(2, zeros(16), z12, "", z16, "0388dace60b6a392f328c2b971b2fe78", "ab6e47d42cec13bdf53a67b21257bddf"),
            case(3, k3.clone(), n3, "", p3,
                "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e\
                 21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091473f5985",
                "4d5c2af327cd64a62cf35abd2ba6fab4"),
            case(4, k3, n3, a4, p4,
                "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e\
                 21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091",
                "5bc94fbc3221a5db94fae95ae7121a47"),
            case(7, zeros(24), z12, "", "", "", "cd33b28ac773f74ba00ed1f312572435"),
            case(8, zeros(24), z12, "", z16, "98e7247c07f0fe411c267e4384b0f600", "2ff58d80033927ab8ef4d4587514f0fb"),
            case(13, zeros(32), z12, "", "", "", "530f8afbc74536b9a963b4f1c4cb738b"),
            case(14, zeros(32), z12, "", z16, "cea7403d4d606b6e074ec5d3baf39d18", "d0d1c8a799996bf0265b98b5d48ab919"),
            case(15, k15.clone(), n3, "", p3,
                "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa\
                 8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662898015ad",
                "b094dac5d93471bdec1a502270e3cc6c"),
            case(16, k15, n3, a4, p4,
                "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa\
                 8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662",
                "76fc6ece0f4e1768cddf8853bb2d551b"),
        ]
    }

    #[test]
    fn gcm_known_answers() {
        for c in gcm_cases() {
            let (key, nonce, aad) = (hex(&c.key), hex(c.nonce), hex(c.aad));
            let sealed = [hex(c.ciphertext), hex(c.tag)].concat();
            assert_eq!(gcm_seal(&key, &nonce, &aad, &hex(c.plaintext)), Ok(sealed.clone()), "test case {}", c.case);
            assert_eq!(gcm_open(&key, &nonce, &aad, &sealed), Ok(hex(c.plaintext)), "test case {}", c.case);
        }
    }

    #[test]
    fn gcm_refuses_tampering() {
        let c = &gcm_cases()[3];
        let (key, nonce, aad) = (hex(&c.key), hex(c.nonce), hex(c.aad));
        let sealed = [hex(c.ciphertext), hex(c.tag)].concat();
        let flipped = |bytes: &[u8], at: usize| {
            let mut bytes = bytes.to_vec();
            bytes[at] ^= 0x80;
            bytes
        };
        assert_eq!(gcm_open(&key, &nonce, &aad, &flipped(&sealed, sealed.len() - 1)), Err(Error::Invalid));
        assert_eq!(gcm_open(&key, &nonce, &aad, &flipped(&sealed, 0)), Err(Error::Invalid));
        assert_eq!(gcm_open(&key, &nonce, &flipped(&aad, 0), &sealed), Err(Error::Invalid));
    }

    /// Project Wycheproof's aes_gcm_test.json (testvectors/aes_gcm_test.json,
    /// AeadTest), the cases by their tcId: 128-bit IVs, which take the GHASH
    /// path to the counter, under AES-128 and AES-256, with and without
    /// associated data, an empty plaintext, and counters that wrap at 32
    /// and at 128 bits; a tag flipped at its first and last bit, all bits,
    /// all zero and all one under 96-bit IVs, refused; and an empty IV,
    /// refused as a length (review of tacky-crypto and tacky-keyring,
    /// 2026-10-07: the 16-byte path was pinned only by a vector Python
    /// derived). Python's cryptography (OpenSSL) gives the same for every
    /// valid case.
    #[test]
    fn wycheproof_gcm_cases() {
        let cases: [(u32, bool, &str, &str, &str, &str, &str, &str); 20] = [
            // tcId 41: AES-128, 96-bit IV, invalid, Flipped bit 0 in tag.
            (41, false, "000102030405060708090a0b0c0d0e0f", "505152535455565758595a5b",
             "", "202122232425262728292a2b2c2d2e2f",
             "eb156d081ed6b6b55f4612f021d87b39", "d9847dbc326a06e988c77ad3863e6083"),
            // tcId 59: AES-128, 96-bit IV, invalid, Flipped bit 127 in tag.
            (59, false, "000102030405060708090a0b0c0d0e0f", "505152535455565758595a5b",
             "", "202122232425262728292a2b2c2d2e2f",
             "eb156d081ed6b6b55f4612f021d87b39", "d8847dbc326a06e988c77ad3863e6003"),
            // tcId 63: AES-128, 96-bit IV, invalid, all bits of tag flipped.
            (63, false, "000102030405060708090a0b0c0d0e0f", "505152535455565758595a5b",
             "", "202122232425262728292a2b2c2d2e2f",
             "eb156d081ed6b6b55f4612f021d87b39", "277b8243cd95f9167738852c79c19f7c"),
            // tcId 64: AES-128, 96-bit IV, invalid, Tag changed to all zero.
            (64, false, "000102030405060708090a0b0c0d0e0f", "505152535455565758595a5b",
             "", "202122232425262728292a2b2c2d2e2f",
             "eb156d081ed6b6b55f4612f021d87b39", "00000000000000000000000000000000"),
            // tcId 65: AES-128, 96-bit IV, invalid, tag changed to all 1.
            (65, false, "000102030405060708090a0b0c0d0e0f", "505152535455565758595a5b",
             "", "202122232425262728292a2b2c2d2e2f",
             "eb156d081ed6b6b55f4612f021d87b39", "ffffffffffffffffffffffffffffffff"),
            // tcId 71: AES-128, 128-bit IV, valid.
            (71, true, "2034a82547276c83dd3212a813572bce", "3254202d854734812398127a3d134421",
             "1a0293d8f90219058902139013908190bc490890d3ff12a3", "02efd2e5782312827ed5d230189a2a342b277ce048462193",
             "64069c2d58690561f27ee199e6b479b6369eec688672bde9", "9b7abadd6e69c1d9ec925786534f5075"),
            // tcId 72: AES-128, 128-bit IV, valid.
            (72, true, "b67b1a6efdd40d37080fbe8f8047aeb9", "fa294b129972f7fc5bbd5b96bba837c9",
             "", "",
             "", "a2cf26481517ec25085c5b17d0786183"),
            // tcId 79: AES-128, 128-bit IV, valid, J0:ffffffffffffffffffffffffffffffff.
            (79, true, "00112233445566778899aabbccddeeff", "1a552e67cdc4dc1a33b824874ebf0bed",
             "", "00000000000000000000000000000000000000000000000000000000000000000000000000000000",
             "948ca37a8e6649e88aeffb1c598f3607007702417ea0e0bc3c60ad5a949886de968cf53ea6462aed", "99b381bfa2af9751c39d1b6e86d1be6a"),
            // tcId 82: AES-128, 128-bit IV, valid, J0:000102030405060708090a0bffffffff.
            (82, true, "00112233445566778899aabbccddeeff", "99821c2dd5daecded07300f577f7aff1",
             "", "00000000000000000000000000000000000000000000000000000000000000000000000000000000",
             "127af9b39ecdfc57bb11a2847c7c2d3d8f938f40f877e0c4af37d0fe9af033052bd537c4ae978f60", "07eb2fe4a958f8434d40684899507c7c"),
            // tcId 130: AES-256, 96-bit IV, invalid, Flipped bit 0 in tag.
            (130, false, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", "505152535455565758595a5b",
             "", "202122232425262728292a2b2c2d2e2f",
             "b2061457c0759fc1749f174ee1ccadfa", "9de8fef6d8ab1bf1bf887232eab590dd"),
            // tcId 148: AES-256, 96-bit IV, invalid, Flipped bit 127 in tag.
            (148, false, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", "505152535455565758595a5b",
             "", "202122232425262728292a2b2c2d2e2f",
             "b2061457c0759fc1749f174ee1ccadfa", "9ce8fef6d8ab1bf1bf887232eab5905d"),
            // tcId 152: AES-256, 96-bit IV, invalid, all bits of tag flipped.
            (152, false, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", "505152535455565758595a5b",
             "", "202122232425262728292a2b2c2d2e2f",
             "b2061457c0759fc1749f174ee1ccadfa", "631701092754e40e40778dcd154a6f22"),
            // tcId 153: AES-256, 96-bit IV, invalid, Tag changed to all zero.
            (153, false, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", "505152535455565758595a5b",
             "", "202122232425262728292a2b2c2d2e2f",
             "b2061457c0759fc1749f174ee1ccadfa", "00000000000000000000000000000000"),
            // tcId 154: AES-256, 96-bit IV, invalid, tag changed to all 1.
            (154, false, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", "505152535455565758595a5b",
             "", "202122232425262728292a2b2c2d2e2f",
             "b2061457c0759fc1749f174ee1ccadfa", "ffffffffffffffffffffffffffffffff"),
            // tcId 241: AES-256, 128-bit IV, valid, J0:00000000000000000000000000000000.
            (241, true, "00112233445566778899aabbccddeeff102132435465768798a9bacbdcedfe0f", "57b3a81f2c36b6b06577ca0fbab8fa8e",
             "", "00000000000000000000000000000000000000000000000000000000000000000000000000000000",
             "cceebeb4fe4cd90c514e52d2327a2ecd75393661006cf2476d8620149aef3d1cdce491fff3e7a7a3", "8132e865b69d64ef37db261f80cbbe24"),
            // tcId 245: AES-256, 128-bit IV, valid, J0:000102030405060708090a0bffffffff.
            (245, true, "00112233445566778899aabbccddeeff102132435465768798a9bacbdcedfe0f", "ecd52120af240e9b4bf3b9d1eeb49434",
             "", "00000000000000000000000000000000000000000000000000000000000000000000000000000000",
             "36b3fbecd09178d04527fb37544f5579d20d60a41266f685c48098e1a52804ca387d90709d3268dd", "033e0ef2953ebfd8425737c7d393f89a"),
            // tcId 254: AES-256, 128-bit IV, valid.
            (254, true, "b4cd11db0b3e0b9b34eafd9fe027746976379155e76116afde1b96d21298e34f", "00c49f4ebb07393f07ebc3825f7b0830",
             "", "",
             "", "306fe8c9645cc849823e333a685b90b2"),
            // tcId 258: AES-256, 128-bit IV, valid.
            (258, true, "4f84782bfbb64a973c3de3dcfa3430367fd68bc0b4c3b31e5d7c8141ba3e6a67", "5d1bde6fa0994b33efd8f23f531248a7",
             "", "78cb6650a1908a842101ea85804fed00cc56fbdafafba0ef4d1ca607dcae57b6",
             "cb960201fa5ad41d41d1c2c8037c71d52b72e76b16b589d71b976627c9734c9d", "8dfce16467c3a6ebb3e7242c9a551962"),
            // tcId 311: AES-128, 0-bit IV, invalid, 0 size IV is not valid.
            (311, false, "8f3f52e3c75c58f5cb261f518f4ad30a", "",
             "", "",
             "", "cf71978ffcc778f3c85ac9c31b6fe191"),
            // tcId 315: AES-256, 0-bit IV, invalid, 0 size IV is not valid.
            (315, false, "3f8ca47b9a940582644e8ecf9c2d44e8138377a8379c5c11aafe7fec19856cf1", "",
             "", "",
             "", "1726aa695fbaa21a1db88455c670a4b0"),
        ];
        for (tc, valid, key, iv, aad, msg, ct, tag) in cases {
            let (key, iv, aad) = (hex(key), hex(iv), hex(aad));
            let sealed = [hex(ct), hex(tag)].concat();
            if iv.is_empty() {
                assert_eq!(gcm_seal(&key, &iv, &aad, &hex(msg)), Err(Error::Length), "tcId {tc}");
                assert_eq!(gcm_open(&key, &iv, &aad, &sealed), Err(Error::Length), "tcId {tc}");
            } else if valid {
                assert_eq!(gcm_seal(&key, &iv, &aad, &hex(msg)), Ok(sealed.clone()), "tcId {tc}");
                assert_eq!(gcm_open(&key, &iv, &aad, &sealed), Ok(hex(msg)), "tcId {tc}");
            } else {
                assert_eq!(gcm_open(&key, &iv, &aad, &sealed), Err(Error::Invalid), "tcId {tc}");
            }
        }
    }

    #[test]
    fn gcm_stream_matches_the_one_call_cipher_in_any_pieces() {
        let mut seed = 7u32;
        let mut next = move || {
            seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            (seed >> 8) as usize
        };
        for key_len in [16, 24, 32] {
            for nonce_len in [12, 16] {
                for len in [0, 1, 15, 16, 17, 31, 32, 33, 100, 1000, 4099] {
                    let key: Vec<u8> = (0..key_len).map(|_| next() as u8).collect();
                    let nonce: Vec<u8> = (0..nonce_len).map(|_| next() as u8).collect();
                    let plain: Vec<u8> = (0..len).map(|_| next() as u8).collect();
                    let sealed = gcm_seal(&key, &nonce, &[], &plain).unwrap();
                    // Sealed in pieces of random sizes.
                    let mut s = GcmStream::new(&key, &nonce, true).unwrap();
                    let mut out = plain.clone();
                    let mut at = 0;
                    while at < out.len() {
                        let n = (next() % 40).min(out.len() - at);
                        s.update(&mut out[at..at + n]);
                        at += n;
                    }
                    out.extend_from_slice(&s.tag());
                    assert_eq!(out, sealed, "seal {key_len}/{nonce_len}/{len}");
                    // Opened in other pieces.
                    let mut o = GcmStream::new(&key, &nonce, false).unwrap();
                    let mut back = sealed[..len].to_vec();
                    let mut at = 0;
                    while at < back.len() {
                        let n = (next() % 23).min(back.len() - at);
                        o.update(&mut back[at..at + n]);
                        at += n;
                    }
                    assert_eq!(back, plain, "open {key_len}/{nonce_len}/{len}");
                    assert_eq!(o.tag()[..], sealed[len..], "tag {key_len}/{nonce_len}/{len}");
                }
            }
        }
        assert!(GcmStream::new(&[0; 32], &[0; 8], true).is_err());
        assert!(GcmStream::new(&[0; 20], &[0; 12], true).is_err());
    }

    /// A key set up once seals and opens as the one-call functions do,
    /// byte for byte, at every key size, and refuses what they refuse.
    #[test]
    fn a_gcm_key_set_up_once_is_the_one_call_cipher() {
        for key_len in [16, 24, 32] {
            let key: Vec<u8> = (0..key_len as u8).collect();
            let g = GcmKey::new(&key).unwrap();
            for (i, len) in [0usize, 1, 15, 16, 17, 100, 1000].into_iter().enumerate() {
                let nonce = [i as u8; 12];
                let aad = vec![0xaa; i * 3];
                let plain: Vec<u8> = (0..len).map(|b| b as u8).collect();
                let sealed = gcm_seal(&key, &nonce, &aad, &plain).unwrap();
                assert_eq!(g.seal(&nonce, &aad, &plain).unwrap(), sealed);
                assert_eq!(g.open(&nonce, &aad, &sealed).unwrap(), plain);
                let mut forged = sealed.clone();
                forged[0] ^= 1;
                assert_eq!(g.open(&nonce, &aad, &forged), Err(Error::Invalid));
                assert_eq!(g.open(&nonce, &aad, &sealed[..sealed.len().min(15)]), Err(Error::Invalid));
            }
            assert_eq!(g.seal(&[0; 16], b"", b"x"), Err(Error::Length));
            assert_eq!(g.open(&[0; 8], b"", &[0; 32]), Err(Error::Length));
        }
        assert!(GcmKey::new(&[0; 20]).is_err());
        assert_eq!(format!("{:?}", GcmKey::new(&[7; 16]).unwrap()), "GcmKey { .. }");
    }

    #[test]
    fn gcm_refuses_short_sealed() {
        let key = [0; 16];
        assert_eq!(gcm_open(&key, &[0; 12], &[], &[]), Err(Error::Invalid));
        assert_eq!(gcm_open(&key, &[0; 12], &[], &[0; 15]), Err(Error::Invalid));
    }

    /// A 16-byte IV, the size the pre-2018 OMEMO 0.3 clients and XEP-0454
    /// files use: not GCM's native size, so the counter comes from GHASH of
    /// the IV. The aes-gcm crate checks that path against NIST's CAVP
    /// vectors itself; here the round trip, the tag and that it differs from
    /// the 12-byte case under the same key are checked, and test case 16's
    /// inputs under the IV cafebabefacedbaddecaf888feedface give what
    /// Python's cryptography (OpenSSL) gives: neither NIST's CAVP files nor
    /// the GCM paper have a 16-byte IV.
    #[test]
    fn a_16_byte_nonce_is_taken_too() {
        let (k15, aad) = (hex(&GCM_KEY_3.repeat(2)), hex(GCM_AAD_4));
        let sealed = gcm_seal(&k15, &hex("cafebabefacedbaddecaf888feedface"), &aad, &hex(&GCM_PLAINTEXT_3[..120])).unwrap();
        assert_eq!(sealed, hex("3dabe8c2c442b078986cd191bd84ec31ee311189a8ad97ab7964cb95f3b90dc13164021ff694951f66f88dbf\
                                c72d41e3469c881a08e02d29b37cfeb37f69084b3da90040aba0ba1012f8efaf"));

        let key = [7u8; 32];
        let sealed = gcm_seal(&key, &[1; 16], b"aad", b"an older client's payload").unwrap();
        assert_eq!(sealed.len(), 25 + 16);
        assert_eq!(gcm_open(&key, &[1; 16], b"aad", &sealed).unwrap(), b"an older client's payload");
        let mut forged = sealed.clone();
        forged[30] ^= 0x80;
        assert_eq!(gcm_open(&key, &[1; 16], b"aad", &forged), Err(Error::Invalid));
        assert_ne!(gcm_seal(&key, &[1; 12], b"aad", b"an older client's payload").unwrap(), sealed);
    }
}
