//! Digests and what is built on them: HMAC, HKDF and PBKDF2.
//!
//! Seven hashes are enough for the whole tree: SHA-1 only because SQLCipher's
//! provider table offers it, SHA-256 for HMAC, HKDF and PBKDF2 everywhere
//! else, SHA-512 for SQLCipher's default KDF (and libomemo-c's fingerprints, once),
//! and SHA3-256, SHA3-512, BLAKE2b-256 and BLAKE2b-512 because XEP-0300 (by
//! XEP-0414) names them for the files Tacky hashes (tackycrypto's `digest`).

use std::fmt;

use blake2::Blake2b;
use blake2::digest::consts::{U32, U64};
use hmac::Mac;
use sha1::Sha1;
use sha2::digest::{FixedOutputReset, Update};
use sha2::{Sha256, Sha512};
use sha3::{Sha3_256, Sha3_512};

use crate::Error;

/// The hash functions offered. [`Hash::output_len`] is the digest size.
///
/// Non-exhaustive: more may come (BLAKE2b came in 1.3.0), so a `match`
/// outside this crate needs a wildcard arm and does not compile without
/// one:
///
/// ```compile_fail
/// use tacky_crypto::hash::Hash;
/// fn name(h: Hash) -> &'static str {
///     match h {
///         Hash::Sha1 => "sha-1",
///         Hash::Sha256 => "sha-256",
///         Hash::Sha512 => "sha-512",
///         Hash::Sha3_256 => "sha3-256",
///         Hash::Sha3_512 => "sha3-512",
///         Hash::Blake2b256 => "blake2b-256",
///         Hash::Blake2b512 => "blake2b-512",
///     }
/// }
/// ```
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Hash {
    /// SHA-1, 20 bytes: SQLCipher's `SQLCIPHER_HMAC_SHA1` alone.
    Sha1,
    /// SHA-256, 32 bytes.
    Sha256,
    /// SHA-512, 64 bytes.
    Sha512,
    /// SHA3-256 (FIPS 202), 32 bytes.
    Sha3_256,
    /// SHA3-512 (FIPS 202), 64 bytes.
    Sha3_512,
    /// BLAKE2b (RFC 7693) with a 32-byte digest, unkeyed: XEP-0414's
    /// `blake2b-256`.
    Blake2b256,
    /// BLAKE2b (RFC 7693) with a 64-byte digest, unkeyed: XEP-0414's
    /// `blake2b-512`.
    Blake2b512,
}

/// BLAKE2b at the two sizes XEP-0414 names, each its own parameter block
/// (the digest length is in it, so BLAKE2b-256 is no truncated -512).
type Blake2b256 = Blake2b<U32>;
type Blake2b512 = Blake2b<U64>;

impl Hash {
    /// The digest's size in bytes.
    pub fn output_len(self) -> usize {
        match self {
            Hash::Sha1 => 20,
            Hash::Sha256 | Hash::Sha3_256 | Hash::Blake2b256 => 32,
            Hash::Sha512 | Hash::Sha3_512 | Hash::Blake2b512 => 64,
        }
    }
}

/// What a digest and an HMAC have in common: input in pieces, then one
/// output of the hash's size. `digest::DynDigest` would be the ready-made
/// object for this, but it asks for `Reset`, which `hmac::Hmac` has only
/// with the crate's `reset` feature, and nothing here resets a state.
/// `Send`, so that a [`Digest`] or [`Hmac`] may move between threads as any
/// RustCrypto state can.
trait Streaming: Send {
    fn update(&mut self, data: &[u8]);
    fn finish(self: Box<Self>) -> Vec<u8>;
    /// A second state fed what this one was, wiped when dropped as this one is.
    fn copy(&self) -> Box<dyn Streaming>;
}

impl<T: Update + FixedOutputReset + Clone + Send + 'static> Streaming for Wiped<T> {
    fn update(&mut self, data: &[u8]) {
        Update::update(&mut self.0, data);
    }

    fn copy(&self) -> Box<dyn Streaming> {
        Box::new(Wiped(self.0.clone()))
    }

    /// Finished in place (`FixedOutputReset`), so the state is never moved
    /// out of the box that [`Wiped`] zeroes when it is dropped here.
    fn finish(mut self: Box<Self>) -> Vec<u8> {
        self.0.finalize_fixed_reset().to_vec()
    }
}

/// A RustCrypto state zeroed when it is dropped (review of 2026-10-07, S2).
///
/// An HMAC's state is the compression state of its key xor ipad and xor
/// opad, which computes the MAC as well as the key does; HKDF's is the PRK's
/// HMAC state. hmac 0.12, sha1, sha2, sha3 and hkdf 0.12 have no `zeroize`
/// feature, so the states are wiped here, as the whole flat value: they are
/// arrays of words and counters with no pointer and no drop glue (checked at
/// compile time below), so zero bytes are all there is to them and nothing
/// reads them afterwards. What this cannot reach is inside the crates: the
/// copies they make on the stack while finishing (HMAC's outer hash clones
/// the opad state, HKDF's expand clones the PRK state per block, PBKDF2 keys
/// an HMAC on the stack for the whole derivation) and a state's move into
/// its box when it is built. Those are stack, which the next call
/// overwrites; the heap, where a freed block stays as it was until reused,
/// is what this wipes.
struct Wiped<T>(T);

impl<T> Drop for Wiped<T> {
    #[allow(unsafe_code)]
    fn drop(&mut self) {
        const { assert!(!std::mem::needs_drop::<T>(), "a wiped state is flat: no drop glue to run on its zeroes") };
        // SAFETY: `self.0` is a live, exclusively borrowed T, so the pointer
        // is valid and aligned for a write of size_of::<T>() bytes. T holds
        // no pointer or reference (the RustCrypto states above) and has no
        // drop glue (the assertion), so overwriting it leaks nothing and
        // nothing observes the zeroes before the memory is freed.
        unsafe { zeroize::zeroize_flat_type(&mut self.0) }
    }
}

/// A digest or an HMAC under way, the choice of hash made once, when the
/// state is built, so feeding and finishing are the same code for all ten.
struct Running {
    hash: Hash,
    state: Box<dyn Streaming>,
}

impl Running {
    fn update(&mut self, data: &[u8]) {
        self.state.update(data);
    }

    fn finish(self) -> Vec<u8> {
        self.state.finish()
    }

    fn copy(&self) -> Running {
        Running { hash: self.hash, state: self.state.copy() }
    }
}

/// The hash alone: an HMAC's state is derived from its key, and a debug
/// print is no place for that.
impl fmt::Debug for Running {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Running").field("hash", &self.hash).finish_non_exhaustive()
    }
}

/// The digest of `data` in one call.
pub fn digest(hash: Hash, data: &[u8]) -> Vec<u8> {
    let mut digest = Digest::new(hash);
    digest.update(data);
    digest.finish()
}

/// A digest fed in pieces: libomemo-c's SHA-512 context (init, update,
/// final) is one of these.
#[derive(Debug)]
pub struct Digest(Running);

impl Digest {
    /// Start a digest.
    pub fn new(hash: Hash) -> Self {
        // Wiped too: a digest of a secret (SCRAM's salted password, a
        // passphrase hashed by a caller) holds that secret's last block.
        let state: Box<dyn Streaming> = match hash {
            Hash::Sha1 => Box::new(Wiped(Sha1::default())),
            Hash::Sha256 => Box::new(Wiped(Sha256::default())),
            Hash::Sha512 => Box::new(Wiped(Sha512::default())),
            Hash::Sha3_256 => Box::new(Wiped(Sha3_256::default())),
            Hash::Sha3_512 => Box::new(Wiped(Sha3_512::default())),
            Hash::Blake2b256 => Box::new(Wiped(Blake2b256::default())),
            Hash::Blake2b512 => Box::new(Wiped(Blake2b512::default())),
        };
        Digest(Running { hash, state })
    }

    /// Feed more input.
    pub fn update(&mut self, data: &[u8]) {
        self.0.update(data);
    }

    /// The digest of everything fed so far.
    pub fn finish(self) -> Vec<u8> {
        self.0.finish()
    }

    /// A second digest fed what this one was, to go on from there apart:
    /// a constant prefix hashed once and finished under many suffixes
    /// (the hashcash solver's tries).
    pub fn copy(&self) -> Self {
        Digest(self.0.copy())
    }
}

/// HMAC (RFC 2104) of `data` under `key` in one call. A key of any length,
/// as the RFC allows.
pub fn hmac(hash: Hash, key: &[u8], data: &[u8]) -> Vec<u8> {
    let mut mac = Hmac::new(hash, key);
    mac.update(data);
    mac.finish()
}

/// An HMAC fed in pieces: libomemo-c's HMAC-SHA256 context.
#[derive(Debug)]
pub struct Hmac(Running);

impl Hmac {
    /// Start an HMAC under `key`.
    pub fn new(hash: Hash, key: &[u8]) -> Self {
        // `new_from_slice` returns a Result only because `Mac` is shared with
        // fixed-key MACs; HMAC hashes a key longer than a block and pads a
        // shorter one, so no length is refused.
        const ANY_KEY: &str = "HMAC takes a key of any length";
        let state: Box<dyn Streaming> = match hash {
            Hash::Sha1 => Box::new(Wiped(hmac::Hmac::<Sha1>::new_from_slice(key).expect(ANY_KEY))),
            Hash::Sha256 => Box::new(Wiped(hmac::Hmac::<Sha256>::new_from_slice(key).expect(ANY_KEY))),
            Hash::Sha512 => Box::new(Wiped(hmac::Hmac::<Sha512>::new_from_slice(key).expect(ANY_KEY))),
            Hash::Sha3_256 => Box::new(Wiped(hmac::Hmac::<Sha3_256>::new_from_slice(key).expect(ANY_KEY))),
            Hash::Sha3_512 => Box::new(Wiped(hmac::Hmac::<Sha3_512>::new_from_slice(key).expect(ANY_KEY))),
            // BLAKE2b's core is no block-level hash the Hmac type takes;
            // SimpleHmac is RFC 2104 over the whole digest, its 128-byte
            // block the same.
            Hash::Blake2b256 => {
                Box::new(Wiped(hmac::SimpleHmac::<Blake2b256>::new_from_slice(key).expect(ANY_KEY)))
            }
            Hash::Blake2b512 => {
                Box::new(Wiped(hmac::SimpleHmac::<Blake2b512>::new_from_slice(key).expect(ANY_KEY)))
            }
        };
        Hmac(Running { hash, state })
    }

    /// Feed more input.
    pub fn update(&mut self, data: &[u8]) {
        self.0.update(data);
    }

    /// The tag over everything fed so far.
    pub fn finish(self) -> Vec<u8> {
        self.0.finish()
    }
}

/// HKDF-SHA256 (RFC 5869): extract `ikm` under `salt`, then expand with
/// `info` to fill `out`. An empty `salt` is the RFC's default of 32 zero
/// bytes. More than 255 × 32 bytes out is [`Error::Length`].
pub fn hkdf_sha256(salt: &[u8], ikm: &[u8], info: &[u8], out: &mut [u8]) -> Result<(), Error> {
    // HMAC pads an empty key with zeros to the block size, exactly as it does
    // the RFC's 32 zero bytes, so tackycrypto's explicit zero salt and an empty
    // one give the same key; `None` is the crate's spelling of that default.
    // The PRK's HMAC state, wiped when the derivation is done.
    let prk = Wiped(hkdf::Hkdf::<Sha256>::new((!salt.is_empty()).then_some(salt), ikm));
    prk.0.expand(info, out).map_err(|_| Error::Length)
}

/// PBKDF2-HMAC (RFC 8018) of `password` under `salt` for `rounds`
/// iterations, filling `out`. SQLCipher's key derivation.
///
/// The crate keys its HMAC with `password` on the stack for the whole
/// derivation and does not wipe it ([`Wiped`] says why that is out of reach);
/// `out` is the caller's to wipe.
///
/// RFC 8018 requires a positive count, and the `pbkdf2` crate would quietly
/// run one iteration for 0; a count of 0 is a mistake in the caller's
/// configuration, so it is [`Error::Length`] here rather than a weak key.
pub fn pbkdf2(hash: Hash, password: &[u8], salt: &[u8], rounds: u32, out: &mut [u8]) -> Result<(), Error> {
    if rounds == 0 {
        return Err(Error::Length);
    }
    match hash {
        Hash::Sha1 => pbkdf2::pbkdf2_hmac::<Sha1>(password, salt, rounds, out),
        Hash::Sha256 => pbkdf2::pbkdf2_hmac::<Sha256>(password, salt, rounds, out),
        Hash::Sha512 => pbkdf2::pbkdf2_hmac::<Sha512>(password, salt, rounds, out),
        Hash::Sha3_256 => pbkdf2::pbkdf2_hmac::<Sha3_256>(password, salt, rounds, out),
        Hash::Sha3_512 => pbkdf2::pbkdf2_hmac::<Sha3_512>(password, salt, rounds, out),
        Hash::Blake2b256 => pbkdf2::pbkdf2::<hmac::SimpleHmac<Blake2b256>>(password, salt, rounds, out)
            .map_err(|_| Error::Length)?,
        Hash::Blake2b512 => pbkdf2::pbkdf2::<hmac::SimpleHmac<Blake2b512>>(password, salt, rounds, out)
            .map_err(|_| Error::Length)?,
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(s: &str) -> Vec<u8> {
        (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()
    }

    const ALL: [Hash; 7] = [
        Hash::Sha1,
        Hash::Sha256,
        Hash::Sha512,
        Hash::Sha3_256,
        Hash::Sha3_512,
        Hash::Blake2b256,
        Hash::Blake2b512,
    ];

    // "abc": the one-block examples of FIPS 180-2 appendices A.1, B.1 and C.1
    // (NIST's examples for FIPS 180-4), RFC 6234 §8.4 TEST1.
    const SHA1_ABC: &str = "a9993e364706816aba3e25717850c26c9cd0d89d";
    const SHA256_ABC: &str = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
    const SHA512_ABC: &str = "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a\
                              2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f";
    // "abc" and the empty message for SHA-3: NIST's FIPS 202 examples
    // (SHA3-256_Msg0, SHA3-512_Msg0 and the "abc" ones in the CSRC example
    // values), cross-checked against Python's hashlib.
    const SHA3_256_ABC: &str = "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532";
    const SHA3_512_ABC: &str = "b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e\
                                10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0";
    const SHA3_256_EMPTY: &str = "a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a";
    const SHA3_512_EMPTY: &str = "a69f73cca23a9ac5c8b567dc185a756e97c982164fe25859e0d1dcc1475c80a6\
                                  15b2123af1f5f94c11e3e9402c3ac558f500199d95b6d3e301758586281dcd26";
    // BLAKE2b-512("abc"): RFC 7693 Appendix A. The rest (BLAKE2b-256 of
    // "abc", both of the empty message and of a million "a") are Python's
    // hashlib.blake2b with digest_size 32 or 64, the reference code's.
    const BLAKE2B_512_ABC: &str = "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d1\
                                   7d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923";
    const BLAKE2B_256_ABC: &str = "bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319";
    const BLAKE2B_512_EMPTY: &str = "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419\
                                     d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce";
    const BLAKE2B_256_EMPTY: &str = "0e5751c026e543b2e8ab2eb06099daa1d1e5df47778f7787faab45cdf12fe3a8";
    const BLAKE2B_256_MILLION_A: &str = "0741850f36cba4259628355d1073e24ddb9ca0e1bfac36fd39ae5dc2101e23a4";
    const BLAKE2B_512_MILLION_A: &str = "98fb3efb7206fd19ebf69b6f312cf7b64e3b94dbe1a17107913975a793f177e1\
                                         d077609d7fba363cbba00d05f7aa4e4fa8715d6428104c0a75643b0ff3fd3eaf";
    // The empty message: NIST CAVP SHAVS, byte-oriented ShortMsg, Len = 0.
    const SHA1_EMPTY: &str = "da39a3ee5e6b4b0d3255bfef95601890afd80709";
    const SHA256_EMPTY: &str = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
    const SHA512_EMPTY: &str = "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce\
                                47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e";
    // One million "a": FIPS 180-2 appendices A.3, B.3 and C.3, RFC 6234 §8.4 TEST3.
    const SHA1_MILLION_A: &str = "34aa973cd4c4daa4f61eeb2bdbad27316534016f";
    const SHA256_MILLION_A: &str = "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0";
    const SHA512_MILLION_A: &str = "e718483d0ce769644e2e42c7bc15b4638e1f98b13b2044285632a803afa973eb\
                                    de0ff244877ea60a4cb0432ce577c31beb009c5c2c49aa2e4eadb217ad8cc09b";
    // FIPS 202 publishes no million-"a" vector; these are Python's hashlib's.
    const SHA3_256_MILLION_A: &str = "5c8875ae474a3634ba4fd55ec85bffd661f32aca75c6d699d0cdcb6c115891c1";
    const SHA3_512_MILLION_A: &str = "3c3a876da14034ab60627c077bb98f7e120a2a5370212dffb3385a18d4f38859\
                                      ed311d0a9d5141ce9cc5c66ee689b266a8aa18ace8282a0e0db596c90b0a7b87";

    #[test]
    fn output_len_is_the_digest_size() {
        assert_eq!(ALL.map(Hash::output_len), [20, 32, 64, 32, 64, 32, 64]);
        for hash in ALL {
            assert_eq!(digest(hash, b"").len(), hash.output_len());
        }
    }

    #[test]
    fn digest_known_answers() {
        let cases = [
            (Hash::Sha1, SHA1_ABC, SHA1_EMPTY),
            (Hash::Sha256, SHA256_ABC, SHA256_EMPTY),
            (Hash::Sha512, SHA512_ABC, SHA512_EMPTY),
            (Hash::Sha3_256, SHA3_256_ABC, SHA3_256_EMPTY),
            (Hash::Sha3_512, SHA3_512_ABC, SHA3_512_EMPTY),
            (Hash::Blake2b256, BLAKE2B_256_ABC, BLAKE2B_256_EMPTY),
            (Hash::Blake2b512, BLAKE2B_512_ABC, BLAKE2B_512_EMPTY),
        ];
        for (hash, abc, empty) in cases {
            assert_eq!(digest(hash, b"abc"), hex(abc), "{hash:?}");
            assert_eq!(digest(hash, b""), hex(empty), "{hash:?}");
        }
    }

    /// 997 is prime, so the pieces end at every offset within the 64- and
    /// 128-byte blocks (and SHA-3's 136- and 72-byte rates) in turn: where
    /// the input is cut must not matter.
    #[test]
    fn digest_in_pieces() {
        let message = vec![b'a'; 1_000_000];
        let cases = [
            (Hash::Sha1, SHA1_MILLION_A),
            (Hash::Sha256, SHA256_MILLION_A),
            (Hash::Sha512, SHA512_MILLION_A),
            (Hash::Sha3_256, SHA3_256_MILLION_A),
            (Hash::Sha3_512, SHA3_512_MILLION_A),
            (Hash::Blake2b256, BLAKE2B_256_MILLION_A),
            (Hash::Blake2b512, BLAKE2B_512_MILLION_A),
        ];
        for (hash, expected) in cases {
            let mut digest = Digest::new(hash);
            for piece in message.chunks(997) {
                digest.update(piece);
            }
            assert_eq!(digest.finish(), hex(expected), "{hash:?}");
        }
    }

    /// A copy goes on from where the original was, mid-block included, and
    /// neither disturbs the other: the original finished after its copies
    /// is still the digest of what it alone was fed.
    #[test]
    fn digest_copy_goes_on_apart() {
        let hashes = [
            Hash::Sha1,
            Hash::Sha256,
            Hash::Sha512,
            Hash::Sha3_256,
            Hash::Sha3_512,
            Hash::Blake2b256,
            Hash::Blake2b512,
        ];
        for hash in hashes {
            for cut in [0, 1, 63, 64, 65, 135, 200] {
                let prefix = vec![b'p'; cut];
                let mut base = Digest::new(hash);
                base.update(&prefix);
                for suffix in [&b""[..], b"7", b"123456789012345678901234567890"] {
                    let mut copy = base.copy();
                    copy.update(suffix);
                    assert_eq!(copy.finish(), digest(hash, &[&prefix[..], suffix].concat()), "{hash:?} {cut}");
                }
                assert_eq!(base.finish(), digest(hash, &prefix), "{hash:?} {cut}");
            }
        }
    }

    // RFC 4231 test cases 1, 2 and 6 (a 131-byte key, longer than a block),
    // and RFC 2202 test cases 1 and 2 for SHA-1.
    const HI_THERE: &[u8] = b"Hi There";
    const JEFE: &[u8] = b"what do ya want for nothing?";
    const LONG_KEY: &[u8] = b"Test Using Larger Than Block-Size Key - Hash Key First";
    const HMAC_SHA1_1: &str = "b617318655057264e28bc0b6fb378c8ef146be00";
    const HMAC_SHA1_2: &str = "effcdf6ae5eb2fa2d27416d5f184df9c259a7c79";
    const HMAC_SHA256_1: &str = "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7";
    const HMAC_SHA256_2: &str = "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843";
    const HMAC_SHA256_6: &str = "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54";
    const HMAC_SHA512_1: &str = "87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cde\
                                 daa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854";
    const HMAC_SHA512_2: &str = "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea250554\
                                 9758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737";
    const HMAC_SHA512_6: &str = "80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f352\
                                 6b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598";
    // NIST's HMAC-SHA3 examples (CSRC example values, "keylen<blocklen": the
    // key 00 01 .. of the digest's size), cross-checked against Python's hmac.
    const SAMPLE: &[u8] = b"Sample message for keylen<blocklen";
    const HMAC_SHA3_256_SAMPLE: &str = "4fe8e202c4f058e8dddc23d8c34e467343e23555e24fc2f025d598f558f67205";
    const HMAC_SHA3_512_SAMPLE: &str = "4efd629d6c71bf86162658f29943b1c308ce27cdfa6db0d9c3ce81763f9cbce5\
                                        f7ebe9868031db1a8f8eb7b6b95e5c5e3f657a8996c86a2f6527e307f0213196";
    // HMAC over BLAKE2b (RFC 2104 with its 128-byte block) has no published
    // vector; Python's hmac over hashlib.blake2b is the referee.
    const HMAC_BLAKE2B_512_2: &str = "6ff884f8ddc2a6586b3c98a4cd6ebdf14ec10204b6710073eb5865ade37a2643\
                                      b8807c1335d107ecdb9ffeaeb6828c4625ba172c66379efcd222c2de11727ab4";
    const HMAC_BLAKE2B_256_6: &str = "8211788e2a5a2113c9297ab147e9e0cf0630e83a52f1c7d46241bbe0e1fc7bdc";
    // RFC 4231 case 1's key and data, the same referee.
    const HMAC_BLAKE2B_256_1: &str = "b6996ecae165cdb17a02becfbf442b5dee41c5075ded9a5763185cd68bd261d0";
    const HMAC_BLAKE2B_512_1: &str = "358a6a184924894fc34bee5680eedf57d84a37bb38832f288e3b27dc63a98cc8\
                                      c91e76da476b508bc6b2d408a248857452906e4a20b48c6b4b55d2df0fe1dd24";

    #[test]
    fn hmac_known_answers() {
        let key_1 = [0x0b; 20];
        let key_6 = [0xaa; 131];
        let counting: Vec<u8> = (0..64).collect();
        let cases: [(Hash, &[u8], &[u8], &str); 14] = [
            (Hash::Sha1, &key_1, HI_THERE, HMAC_SHA1_1),
            (Hash::Sha1, b"Jefe", JEFE, HMAC_SHA1_2),
            (Hash::Sha256, &key_1, HI_THERE, HMAC_SHA256_1),
            (Hash::Sha256, b"Jefe", JEFE, HMAC_SHA256_2),
            (Hash::Sha256, &key_6, LONG_KEY, HMAC_SHA256_6),
            (Hash::Sha512, &key_1, HI_THERE, HMAC_SHA512_1),
            (Hash::Sha512, b"Jefe", JEFE, HMAC_SHA512_2),
            (Hash::Sha512, &key_6, LONG_KEY, HMAC_SHA512_6),
            (Hash::Sha3_256, &counting[..32], SAMPLE, HMAC_SHA3_256_SAMPLE),
            (Hash::Sha3_512, &counting, SAMPLE, HMAC_SHA3_512_SAMPLE),
            (Hash::Blake2b512, b"Jefe", JEFE, HMAC_BLAKE2B_512_2),
            (Hash::Blake2b256, &key_6, LONG_KEY, HMAC_BLAKE2B_256_6),
            (Hash::Blake2b256, &key_1, HI_THERE, HMAC_BLAKE2B_256_1),
            (Hash::Blake2b512, &key_1, HI_THERE, HMAC_BLAKE2B_512_1),
        ];
        for (hash, key, data, expected) in cases {
            assert_eq!(hmac(hash, key, data), hex(expected), "{hash:?} {key:02x?}");
            let mut mac = Hmac::new(hash, key);
            for piece in data.chunks(3) {
                mac.update(piece);
            }
            assert_eq!(mac.finish(), hex(expected), "{hash:?} in pieces");
        }
    }

    #[test]
    fn debug_shows_no_key() {
        let printed = format!("{:?} {:?}", Digest::new(Hash::Sha1), Hmac::new(Hash::Sha256, b"secret"));
        assert_eq!(printed, "Digest(Running { hash: Sha1, .. }) Hmac(Running { hash: Sha256, .. })");
    }

    // RFC 5869 appendix A.1 to A.3. The RFC lists the inputs of A.2 as byte
    // ranges, and so are they here.
    const HKDF_1: &str = "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf\
                          34007208d5b887185865";
    const HKDF_2: &str = "b11e398dc80327a1c8e7f78c596a49344f012eda2d4efad8a050cc4c19afa97c\
                          59045a99cac7827271cb41c65e590e09da3275600c2f09b8367793a9aca3db71\
                          cc30c58179ec3e87c14c01d5c1f3434f1d87";
    const HKDF_3: &str = "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d\
                          9d201395faa4b61a96c8";

    #[test]
    fn hkdf_known_answers() {
        let ikm = [0x0b; 22];
        let mut out = [0; 42];
        hkdf_sha256(&hex("000102030405060708090a0b0c"), &ikm, &hex("f0f1f2f3f4f5f6f7f8f9"), &mut out).unwrap();
        assert_eq!(out[..], hex(HKDF_1));

        let range = |r: std::ops::RangeInclusive<u8>| r.collect::<Vec<u8>>();
        let mut out = [0; 82];
        hkdf_sha256(&range(0x60..=0xaf), &range(0x00..=0x4f), &range(0xb0..=0xff), &mut out).unwrap();
        assert_eq!(out[..], hex(HKDF_2));

        // A.3 has no salt; tackycrypto passes the default's 32 zero bytes
        // explicitly, and both must give the RFC's answer.
        for salt in [&[][..], &[0; 32]] {
            let mut out = [0; 42];
            hkdf_sha256(salt, &ikm, b"", &mut out).unwrap();
            assert_eq!(out[..], hex(HKDF_3), "salt of {} bytes", salt.len());
        }
    }

    #[test]
    fn hkdf_refuses_more_than_255_blocks() {
        let mut out = vec![0; 255 * 32 + 1];
        assert_eq!(hkdf_sha256(b"", b"ikm", b"", &mut out), Err(Error::Length));
        assert_eq!(hkdf_sha256(b"", b"ikm", b"", &mut out[..255 * 32]), Ok(()));
    }

    // RFC 6070 for SHA-1. For SHA-256 and SHA-512, the same inputs as
    // published with the SHA-2 test vectors of Stack Overflow question
    // 5130513 (and cross-checked against OpenSSL and Python's hashlib), and
    // RFC 7914 §11's PBKDF2-HMAC-SHA256 vector, two blocks of output.
    const PBKDF2_SHA1_1: &str = "0c60c80f961f0e71f3a9b524af6012062fe037a6";
    const PBKDF2_SHA1_4096: &str = "4b007901b765489abead49d926f721d065a429c1";
    const PBKDF2_SHA256_1: &str = "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b";
    const PBKDF2_SHA256_4096: &str = "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a";
    const PBKDF2_SHA256_RFC7914: &str = "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc\
                                         49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783";
    const PBKDF2_SHA512_1: &str = "867f70cf1ade02cff3752599a3a53dc4af34c7a669815ae5d513554e1c8cf252\
                                   c02d470a285a0501bad999bfe943c08f050235d7d68b1da55e63f73b60a57fce";
    const PBKDF2_SHA512_4096: &str = "d197b1b33db0143e018b12f3d1d1479e6cdebdcc97c5c0f87f6902e072f457b5\
                                      143f30602641b3d55cd335988cb36b84376060ecd532e039b742a239434af2d5";
    // No published vector for SHA-3; Python's hashlib.pbkdf2_hmac is the referee.
    const PBKDF2_SHA3_256_1: &str = "94613f3ee2ea730e0b06754f3fc816d4f87c9be9cbd8556b5d59b52330e333a8";
    const PBKDF2_SHA3_512_1: &str = "f7a2684630ec0f81f23abbf606278deeaad1a35053db3c066903d9114ed3fd6e\
                                     44c23dd5bddbe4e81626880cef267ef7dcf13b183194a5530f154ec57f646e2d";
    // Nor for BLAKE2b: hashlib.pbkdf2_hmac('blake2b') for -512, the same
    // construction over hmac and blake2b(digest_size=32) for -256.
    const PBKDF2_BLAKE2B_256_1: &str = "2ae662d8acc3fd98ab694ad1fb998e6edf22153ddaa7ab6b7e659f0f3d4686f2";
    const PBKDF2_BLAKE2B_512_1: &str = "684e7cc1dd9b241d2c977f38a896645da49b85eb13cf8f5c021efc167aad7993\
                                        43c06f50e2959de06a0bca80a154457d8e92e70ebdcdb3722dcf9badd6ff1dfb";
    // hashlib.pbkdf2_hmac('blake2b', b"password", b"salt", 2, 64).
    const PBKDF2_BLAKE2B_512_2: &str = "40b77cc2ee4b4c44eeb5babc299be14af5670e39ea3ce14c0fe70e6c99369886\
                                        ab4d693bad8bd811ed64c5cf65a4cc5260993e17bbf2423c77164752fcbf5a60";

    #[test]
    fn pbkdf2_known_answers() {
        let cases: [(Hash, &[u8], u32, &str); 12] = [
            (Hash::Sha1, b"password", 1, PBKDF2_SHA1_1),
            (Hash::Sha1, b"password", 4096, PBKDF2_SHA1_4096),
            (Hash::Sha256, b"password", 1, PBKDF2_SHA256_1),
            (Hash::Sha256, b"password", 4096, PBKDF2_SHA256_4096),
            (Hash::Sha256, b"passwd", 1, PBKDF2_SHA256_RFC7914),
            (Hash::Sha512, b"password", 1, PBKDF2_SHA512_1),
            (Hash::Sha512, b"password", 4096, PBKDF2_SHA512_4096),
            (Hash::Sha3_256, b"password", 1, PBKDF2_SHA3_256_1),
            (Hash::Sha3_512, b"password", 1, PBKDF2_SHA3_512_1),
            (Hash::Blake2b256, b"password", 1, PBKDF2_BLAKE2B_256_1),
            (Hash::Blake2b512, b"password", 1, PBKDF2_BLAKE2B_512_1),
            (Hash::Blake2b512, b"password", 2, PBKDF2_BLAKE2B_512_2),
        ];
        for (hash, password, rounds, expected) in cases {
            let mut out = vec![0; expected.len() / 2];
            pbkdf2(hash, password, b"salt", rounds, &mut out).unwrap();
            assert_eq!(out, hex(expected), "{hash:?} {rounds}");
        }
    }

    /// RFC 6070 §2's two cases with inputs of their own: a 25-byte output,
    /// two blocks of PBKDF2 with the second cut short, from a 24-byte
    /// password and a 36-byte salt; and a password and a salt with a NUL
    /// inside, which must reach HMAC whole (the third case, c = 16777216,
    /// is left out for its time).
    #[test]
    fn pbkdf2_rfc6070_long_and_nul_inputs() {
        let cases: [(&[u8], &[u8], &str); 2] = [
            (b"passwordPASSWORDpassword", b"saltSALTsaltSALTsaltSALTsaltSALTsalt", "3d2eec4fe41c849b80c8d83662c0e44a8b291a964cf2f07038"),
            (b"pass\0word", b"sa\0lt", "56fa6aa75548099dcc37d7f03425e0c3"),
        ];
        for (password, salt, expected) in cases {
            let mut out = vec![0; expected.len() / 2];
            pbkdf2(Hash::Sha1, password, salt, 4096, &mut out).unwrap();
            assert_eq!(out, hex(expected), "{password:?}");
        }
    }

    #[test]
    fn pbkdf2_refuses_zero_rounds() {
        let mut out = [0; 20];
        assert_eq!(pbkdf2(Hash::Sha1, b"password", b"salt", 0, &mut out), Err(Error::Length));
        assert_eq!(out, [0; 20], "nothing derived");
    }
}
