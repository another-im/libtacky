//! The post-quantum primitives (feature `pq`), for tacky-omemo's PQ-OMEMO2
//! profile: ML-KEM-1024 (FIPS 203), ML-DSA-87 (FIPS 204, pure, with a
//! context string) and KMAC256 over cSHAKE256 (NIST SP 800-185).
//!
//! ML-KEM and ML-DSA are libcrux's (the crates monocles' libsignal fork uses,
//! formally verified, portable code); KMAC256 is SP 800-185's construction
//! written here over the `sha3` crate's cSHAKE256, and held to the SP 800-185
//! samples. Keys are kept as their FIPS seeds -- 64 bytes `d ‖ z` for
//! ML-KEM (KeyGen_internal), 32 bytes `ξ` for ML-DSA -- and expanded when
//! used, so a record holds the least secret material and a pair can never be
//! stored inconsistent with itself.

use sha3::digest::{ExtendableOutput, Update, XofReader};
use sha3::{CShake256, CShake256Core};
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use crate::Error;

/// cSHAKE256(X, L, N, S) of SP 800-185 §3, `out.len()` bytes of it: `N`
/// the function name, `S` the customization string. With both empty it is
/// SHAKE256, as the standard says.
pub fn cshake256(data: &[u8], function_name: &[u8], customization: &[u8], out: &mut [u8]) {
    let mut xof = CShake256::from_core(CShake256Core::new_with_function_name(function_name, customization));
    xof.update(data);
    xof.finalize_xof().read(out);
}

/// KMAC256(K, X, L, S) of SP 800-185 §4.3, with L the length of `out` in
/// bits: `cSHAKE256(bytepad(encode_string(K), 136) ‖ X ‖ right_encode(L),
/// L, "KMAC", S)`. The padded key is wiped before it is freed.
pub fn kmac256(key: &[u8], data: &[u8], customization: &[u8], out: &mut [u8]) {
    const RATE: usize = 136;
    let mut padded = Zeroizing::new(Vec::with_capacity(key.len() + 2 * 9 + RATE));
    padded.extend_from_slice(&left_encode(RATE as u64));
    padded.extend_from_slice(&left_encode((key.len() as u64) * 8));
    padded.extend_from_slice(key);
    let fill = (RATE - padded.len() % RATE) % RATE;
    let len = padded.len() + fill;
    padded.resize(len, 0);
    let mut xof = CShake256::from_core(CShake256Core::new_with_function_name(b"KMAC", customization));
    xof.update(&padded);
    xof.update(data);
    xof.update(&right_encode((out.len() as u64) * 8));
    xof.finalize_xof().read(out);
}

/// left_encode(x) of SP 800-185 §2.3.1: the byte count, then x big-endian
/// in as few bytes as hold it (at least one).
fn left_encode(x: u64) -> Vec<u8> {
    let bytes = x.to_be_bytes();
    let skip = bytes.iter().take_while(|&&b| b == 0).count().min(7);
    let mut out = vec![(8 - skip) as u8];
    out.extend_from_slice(&bytes[skip..]);
    out
}

/// right_encode(x) of SP 800-185 §2.3.1: x as `left_encode` writes it, the
/// byte count after it.
fn right_encode(x: u64) -> Vec<u8> {
    let mut out = left_encode(x);
    out.rotate_left(1);
    out
}

/// Fresh randomness of `N` bytes, wiped when dropped.
fn random<const N: usize>() -> Result<Zeroizing<[u8; N]>, Error> {
    let mut bytes = Zeroizing::new([0; N]);
    crate::random::fill(&mut *bytes)?;
    Ok(bytes)
}

/// ML-KEM-1024 (FIPS 203), the KEM of PQXDH under PQ-OMEMO2.
pub mod ml_kem_1024 {
    use libcrux_ml_kem::mlkem1024::{self, MlKem1024Ciphertext, MlKem1024PublicKey};

    use super::*;

    /// An encapsulation key's length.
    pub const PUBLIC_KEY_LEN: usize = 1568;
    /// A ciphertext's length.
    pub const CIPHERTEXT_LEN: usize = 1568;
    /// The shared secret's length.
    pub const SHARED_SECRET_LEN: usize = 32;
    /// The seed `d ‖ z` a key pair is made from (FIPS 203 KeyGen_internal).
    pub const SEED_LEN: usize = 64;

    /// The expanded decapsulation key's length, wiped after each use.
    const fn ml_kem_secret_len() -> usize {
        3168
    }

    /// A decapsulation key, kept as its seed, and the encapsulation key it
    /// makes. The seed is wiped when the pair is dropped.
    #[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
    pub struct KeyPair {
        seed: [u8; SEED_LEN],
        #[zeroize(skip)]
        public: Box<[u8; PUBLIC_KEY_LEN]>,
    }

    impl std::fmt::Debug for KeyPair {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.debug_struct("KeyPair").field("public", &&self.public[..8]).finish_non_exhaustive()
        }
    }

    impl KeyPair {
        /// A fresh pair from the operating system's randomness.
        pub fn generate() -> Result<Self, Error> {
            Ok(Self::from_seed(&*random::<SEED_LEN>()?))
        }

        /// The pair the seed `d ‖ z` makes.
        pub fn from_seed(seed: &[u8; SEED_LEN]) -> Self {
            let (mut secret, public) = mlkem1024::generate_key_pair(*seed).into_parts();
            secret[0..ml_kem_secret_len()].zeroize();
            KeyPair { seed: *seed, public: Box::new(*public.as_slice()) }
        }

        /// The seed, for a record of the pair.
        pub fn seed(&self) -> &[u8; SEED_LEN] {
            &self.seed
        }

        /// The encapsulation key.
        pub fn public(&self) -> &[u8; PUBLIC_KEY_LEN] {
            &self.public
        }

        /// The shared secret in `ciphertext`; [`Error::Length`] for a
        /// ciphertext of another length. A ciphertext not made for this key
        /// decapsulates to an unrelated secret (implicit rejection), as the
        /// standard has it.
        pub fn decapsulate(&self, ciphertext: &[u8]) -> Result<Zeroizing<[u8; SHARED_SECRET_LEN]>, Error> {
            let ciphertext = MlKem1024Ciphertext::try_from(ciphertext).or(Err(Error::Length))?;
            let (mut secret, _) = mlkem1024::generate_key_pair(self.seed).into_parts();
            let shared = mlkem1024::decapsulate(&secret, &ciphertext);
            secret[0..ml_kem_secret_len()].zeroize();
            Ok(Zeroizing::new(shared))
        }
    }

    /// A ciphertext and the shared secret it carries to the holder of
    /// `public`'s decapsulation key, with fresh randomness: [`Error::Length`]
    /// for a key of another length, [`Error::Invalid`] for one that fails
    /// FIPS 203's encapsulation key check (its coefficients reduced mod q).
    pub fn encapsulate(public: &[u8]) -> Result<([u8; CIPHERTEXT_LEN], Zeroizing<[u8; SHARED_SECRET_LEN]>), Error> {
        encapsulate_with(public, &*random::<32>()?)
    }

    /// [`encapsulate`] with the randomness `m` given, for known answers.
    pub fn encapsulate_with(public: &[u8], m: &[u8; 32]) -> Result<([u8; CIPHERTEXT_LEN], Zeroizing<[u8; SHARED_SECRET_LEN]>), Error> {
        let public = MlKem1024PublicKey::try_from(public).or(Err(Error::Length))?;
        if !mlkem1024::validate_public_key(&public) {
            return Err(Error::Invalid);
        }
        let (ciphertext, shared) = mlkem1024::encapsulate(&public, *m);
        Ok((*ciphertext.as_slice(), Zeroizing::new(shared)))
    }
}

/// ML-DSA-87 (FIPS 204), the post-quantum half of PQ-OMEMO2's hybrid
/// identity: the pure (not pre-hashed) signature with a context string,
/// hedged with fresh randomness.
pub mod ml_dsa_87 {
    use libcrux_ml_dsa::ml_dsa_87::{self, MLDSA87Signature, MLDSA87VerificationKey};

    use super::*;

    /// A verification key's length.
    pub const PUBLIC_KEY_LEN: usize = 2592;
    /// A signature's length.
    pub const SIGNATURE_LEN: usize = 4627;
    /// The seed `ξ` a key pair is made from (FIPS 204 ML-DSA.KeyGen_internal).
    pub const SEED_LEN: usize = 32;

    /// A signing key, kept as its seed, and the verification key it makes.
    /// The seed is wiped when the pair is dropped.
    #[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
    pub struct KeyPair {
        seed: [u8; SEED_LEN],
        #[zeroize(skip)]
        public: Box<[u8; PUBLIC_KEY_LEN]>,
    }

    impl std::fmt::Debug for KeyPair {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.debug_struct("KeyPair").field("public", &&self.public[..8]).finish_non_exhaustive()
        }
    }

    impl KeyPair {
        /// A fresh pair from the operating system's randomness.
        pub fn generate() -> Result<Self, Error> {
            Ok(Self::from_seed(&*random::<SEED_LEN>()?))
        }

        /// The pair the seed `ξ` makes.
        pub fn from_seed(seed: &[u8; SEED_LEN]) -> Self {
            let mut pair = ml_dsa_87::generate_key_pair(*seed);
            pair.signing_key.as_mut_slice().zeroize();
            KeyPair { seed: *seed, public: Box::new(*pair.verification_key.as_ref()) }
        }

        /// The seed, for a record of the pair.
        pub fn seed(&self) -> &[u8; SEED_LEN] {
            &self.seed
        }

        /// The verification key.
        pub fn public(&self) -> &[u8; PUBLIC_KEY_LEN] {
            &self.public
        }

        /// ML-DSA.Sign(sk, message, context), hedged with fresh randomness.
        /// [`Error::Length`] for a context over 255 bytes.
        pub fn sign(&self, message: &[u8], context: &[u8]) -> Result<Box<[u8; SIGNATURE_LEN]>, Error> {
            self.sign_with(message, context, &*random::<32>()?)
        }

        /// [`KeyPair::sign`] with the randomness `rnd` given (all zero is
        /// FIPS 204's deterministic variant), for known answers.
        pub fn sign_with(&self, message: &[u8], context: &[u8], rnd: &[u8; 32]) -> Result<Box<[u8; SIGNATURE_LEN]>, Error> {
            if context.len() > 255 {
                return Err(Error::Length);
            }
            let mut pair = ml_dsa_87::generate_key_pair(self.seed);
            let signed = ml_dsa_87::sign(&pair.signing_key, message, context, *rnd);
            pair.signing_key.as_mut_slice().zeroize();
            // With a context of 255 bytes at most, libcrux fails only by its
            // rejection loop running out, which FIPS 204 bounds far beyond
            // any real chance: a failure says the randomness was bad.
            let signature = signed.or(Err(Error::Random))?;
            Ok(Box::new(*signature.as_ref()))
        }
    }

    /// Whether `signature` is ML-DSA-87's by `public` over `message` under
    /// `context`: [`Error::Length`] for a key, signature or context of the
    /// wrong length, otherwise `Ok(true)` or `Ok(false)`.
    pub fn verify(public: &[u8], message: &[u8], context: &[u8], signature: &[u8]) -> Result<bool, Error> {
        let public: [u8; PUBLIC_KEY_LEN] = public.try_into().or(Err(Error::Length))?;
        let signature: [u8; SIGNATURE_LEN] = signature.try_into().or(Err(Error::Length))?;
        if context.len() > 255 {
            return Err(Error::Length);
        }
        let public = MLDSA87VerificationKey::new(public);
        Ok(ml_dsa_87::verify(&public, message, context, &MLDSA87Signature::new(signature)).is_ok())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(text: &str) -> Vec<u8> {
        let text: String = text.split_whitespace().collect();
        (0..text.len()).step_by(2).map(|i| u8::from_str_radix(&text[i..i + 2], 16).unwrap()).collect()
    }

    fn kmac(key: &[u8], data: &[u8], custom: &[u8], len: usize) -> Vec<u8> {
        let mut out = vec![0; len];
        kmac256(key, data, custom, &mut out);
        out
    }

    /// NIST's KMAC samples (SP 800-185's example values, KMAC_samples.pdf),
    /// samples 4 to 6, KMAC256: the key 0x40..0x5F, the data 00 01 02 03 or
    /// 0x00..0xC7, S empty or "My Tagged Application", L 512.
    #[test]
    fn kmac256_matches_the_sp_800_185_samples() {
        let key: Vec<u8> = (0x40..=0x5f).collect();
        let short = hex("00010203");
        let long: Vec<u8> = (0x00..=0xc7).collect();
        let tagged = b"My Tagged Application";
        assert_eq!(
            kmac(&key, &short, tagged, 64),
            hex("20C570C31346F703C9AC36C61C03CB64C3970D0CFC787E9B79599D273A68D2F7
                 F69D4CC3DE9D104A351689F27CF6F5951F0103F33F4F24871024D9C27773A8DD"),
            "sample 4"
        );
        assert_eq!(
            kmac(&key, &long, b"", 64),
            hex("75358CF39E41494E949707927CEE0AF20A3FF553904C86B08F21CC414BCFD691
                 589D27CF5E15369CBBFF8B9A4C2EB17800855D0235FF635DA82533EC6B759B69"),
            "sample 5"
        );
        assert_eq!(
            kmac(&key, &long, tagged, 64),
            hex("B58618F71F92E1D56C1B8C55DDD7CD188B97B4CA4D99831EB2699A837DA2E4D9
                 70FBACFDE50033AEA585F1A2708510C32D07880801BD182898FE476876FC8965"),
            "sample 6"
        );
    }

    /// NIST's cSHAKE samples 3 and 4 (cSHAKE256, N "", S "Email
    /// Signature", L 512), and SHAKE256 for both strings empty.
    #[test]
    fn cshake256_matches_the_sp_800_185_samples() {
        let mut out = [0; 64];
        cshake256(&hex("00010203"), b"", b"Email Signature", &mut out);
        assert_eq!(
            out.to_vec(),
            hex("D008828E2B80AC9D2218FFEE1D070C48B8E4C87BFF32C9699D5B6896EEE0EDD1
                 64020E2BE0560858D9C00C037E34A96937C561A74C412BB4C746469527281C8C")
        );
        let long: Vec<u8> = (0x00..=0xc7).collect();
        cshake256(&long, b"", b"Email Signature", &mut out);
        assert_eq!(
            out.to_vec(),
            hex("07DC27B11E51FBAC75BC7B3C1D983E8B4B85FB1DEFAF218912AC864302730917
                 27F42B17ED1DF63E8EC118F04B23633C1DFB1574C8FB55CB45DA8E25AFB092BB")
        );
        let mut shake = [0; 32];
        cshake256(b"", b"", b"", &mut shake);
        assert_eq!(shake.to_vec(), hex("46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f"), "SHAKE256 of nothing");
    }

    /// The encodings at their edges: 0 is one byte of 0, and a value of
    /// every width up to eight bytes counts its bytes.
    #[test]
    fn encodings_count_their_bytes() {
        assert_eq!(left_encode(0), vec![1, 0]);
        assert_eq!(right_encode(0), vec![0, 1]);
        assert_eq!(left_encode(136), vec![1, 136]);
        assert_eq!(left_encode(256), vec![2, 1, 0]);
        assert_eq!(right_encode(512), vec![2, 0, 2]);
        assert_eq!(left_encode(u64::MAX), [vec![8], vec![0xff; 8]].concat());
        // A key whose encoding fills the rate exactly pads nothing more.
        let mut a = [0; 32];
        kmac256(&[7; 132], b"x", b"", &mut a);
        let mut b = [0; 32];
        kmac256(&[7; 133], b"x", b"", &mut b);
        assert_ne!(a, b);
    }

    #[test]
    fn ml_kem_1024_round_trips_and_rejects_implicitly() {
        let pair = ml_kem_1024::KeyPair::generate().unwrap();
        let (ciphertext, shared) = ml_kem_1024::encapsulate(pair.public()).unwrap();
        assert_eq!(*pair.decapsulate(&ciphertext).unwrap(), *shared);
        let mut other = ciphertext;
        other[5] ^= 1;
        assert_ne!(*pair.decapsulate(&other).unwrap(), *shared, "implicit rejection");
        assert_eq!(pair.decapsulate(&ciphertext[1..]).unwrap_err(), Error::Length);
        let again = ml_kem_1024::KeyPair::from_seed(pair.seed());
        assert_eq!(again, pair);
        assert_eq!(*again.decapsulate(&ciphertext).unwrap(), *shared);
        assert_eq!(ml_kem_1024::encapsulate(&pair.public()[1..]).unwrap_err(), Error::Length);
        // A coefficient of q or more (the first 12-bit coefficient 0xFFF)
        // is no encapsulation key.
        let mut bad = *pair.public();
        bad[0] = 0xff;
        bad[1] |= 0x0f;
        assert_eq!(ml_kem_1024::encapsulate(&bad).unwrap_err(), Error::Invalid);
        assert!(format!("{pair:?}").contains("KeyPair"));
        assert!(!format!("{pair:?}").contains(&format!("{:?}", &pair.seed()[..8])));
    }

    #[test]
    fn ml_dsa_87_signs_with_its_context_only() {
        let pair = ml_dsa_87::KeyPair::generate().unwrap();
        let signature = pair.sign(b"transcript", b"ctx").unwrap();
        assert_eq!(ml_dsa_87::verify(pair.public(), b"transcript", b"ctx", &*signature), Ok(true));
        assert_eq!(ml_dsa_87::verify(pair.public(), b"transcript", b"cty", &*signature), Ok(false));
        assert_eq!(ml_dsa_87::verify(pair.public(), b"transcripu", b"ctx", &*signature), Ok(false));
        assert_eq!(ml_dsa_87::verify(pair.public(), b"transcript", b"", &*signature), Ok(false));
        assert_eq!(ml_dsa_87::verify(&pair.public()[1..], b"transcript", b"ctx", &*signature), Err(Error::Length));
        assert_eq!(ml_dsa_87::verify(pair.public(), b"transcript", b"ctx", &signature[1..]), Err(Error::Length));
        assert_eq!(ml_dsa_87::verify(pair.public(), b"t", &[0; 256], &*signature), Err(Error::Length));
        assert_eq!(pair.sign(b"t", &[0; 256]).unwrap_err(), Error::Length);
        let again = ml_dsa_87::KeyPair::from_seed(pair.seed());
        assert_eq!(again, pair);
        // Hedged: two signatures differ, both verify; the deterministic
        // variant repeats itself.
        let second = pair.sign(b"transcript", b"ctx").unwrap();
        assert_ne!(signature, second);
        assert_eq!(ml_dsa_87::verify(pair.public(), b"transcript", b"ctx", &*second), Ok(true));
        assert_eq!(pair.sign_with(b"m", b"", &[0; 32]).unwrap(), pair.sign_with(b"m", b"", &[0; 32]).unwrap());
        assert!(!format!("{pair:?}").contains(&format!("{:?}", &pair.seed()[..8])));
    }

    /// libcrux's ML-KEM-1024 is RustCrypto's (an independent reading of
    /// FIPS 203): from one seed `d ‖ z` the same encapsulation key, and with
    /// the same `m` the same ciphertext and secret, each side's ciphertext
    /// opened by the other's decapsulation key.
    #[test]
    fn ml_kem_1024_is_the_rustcrypto_one() {
        use ml_kem::kem::Decapsulate;
        use ml_kem::{B32, EncapsulateDeterministic, EncodedSizeUser, KemCore, MlKem1024};
        for round in 0u8..4 {
            let seed: [u8; 64] = std::array::from_fn(|i| (i as u8).wrapping_mul(29).wrapping_add(round));
            let (d, z): ([u8; 32], [u8; 32]) = (seed[..32].try_into().unwrap(), seed[32..].try_into().unwrap());
            let ours = ml_kem_1024::KeyPair::from_seed(&seed);
            let (dk, ek) = MlKem1024::generate_deterministic(&B32::from(d), &B32::from(z));
            assert_eq!(ek.as_bytes().as_slice(), ours.public().as_slice(), "round {round}");
            let m = [round ^ 0x5a; 32];
            let (ciphertext, shared) = ml_kem_1024::encapsulate_with(ours.public(), &m).unwrap();
            let (theirs, their_shared) = ek.encapsulate_deterministic(&B32::from(m)).unwrap();
            assert_eq!(theirs.as_slice(), ciphertext.as_slice());
            assert_eq!(their_shared.as_slice(), shared.as_slice());
            assert_eq!(dk.decapsulate(&theirs).unwrap().as_slice(), ours.decapsulate(&ciphertext).unwrap().as_slice());
        }
    }

    /// libcrux's ML-DSA-87 is RustCrypto's: from one seed `ξ` the same
    /// verification key, the deterministic signatures (context included)
    /// the same bytes, and each side's hedged signature verified by the other.
    #[test]
    fn ml_dsa_87_is_the_rustcrypto_one() {
        use ml_dsa::{B32, KeyGen, MlDsa87, Signature, VerifyingKey};
        for round in 0u8..2 {
            let seed: [u8; 32] = std::array::from_fn(|i| (i as u8).wrapping_mul(13) ^ round);
            let ours = ml_dsa_87::KeyPair::from_seed(&seed);
            let theirs = MlDsa87::key_gen_internal(&B32::from(seed));
            let encoded = theirs.verifying_key().encode();
            assert_eq!(encoded.as_slice(), ours.public().as_slice());
            let context = b"monocles:omemo2:pqid:v1";
            let their_signature = theirs.signing_key().sign_deterministic(b"transcript", context).unwrap().encode();
            assert_eq!(*ours.sign_with(b"transcript", context, &[0; 32]).unwrap(), their_signature.as_slice());
            assert_eq!(ml_dsa_87::verify(ours.public(), b"transcript", context, their_signature.as_slice()), Ok(true));
            let hedged = ours.sign(b"other", context).unwrap();
            let signature = Signature::<MlDsa87>::decode(hedged.as_slice().try_into().unwrap()).unwrap();
            assert!(VerifyingKey::<MlDsa87>::decode(&encoded).verify_with_context(b"other", context, &signature));
            assert!(!VerifyingKey::<MlDsa87>::decode(&encoded).verify_with_context(b"other", b"", &signature));
        }
    }
}
