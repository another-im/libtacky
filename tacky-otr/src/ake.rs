//! A Diffie-Hellman key pair of OTR's group, with what the authenticated
//! key exchange keeps beside it: the commitment key r, and the AKE's keys
//! (the spec's "Computing AES keys, MAC keys, and the secure session id")
//! once the other side's public key is known.
//!
//! The same pair, its AKE part forgotten, is the first of the data phase's
//! key pairs (keyid 1), and [`crate::keys::SessionKeys`] is derived
//! from it there; every later pair is a fresh [`Dh`] that never commits.

use zeroize::{Zeroize, Zeroizing};

use crate::Error;
use tacky_crypto::hash::{self, Hash};
use crate::group::{self, Int};

/// The private exponent's length: "at least 320 bits".
pub const PRIVATE_BITS: usize = 320;

/// One of the AKE's two AES keys.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AkeCipher {
    /// c: the Reveal Signature's encryption.
    C,
    /// c': the Signature's.
    CPrime,
}

/// One of the AKE's four MAC keys.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AkeMac {
    /// m1: the Reveal Signature's MB.
    M1,
    /// m2: the Reveal Signature's MAC over its encrypted signature.
    M2,
    /// m1': the Signature's MA.
    M1Prime,
    /// m2': the Signature's MAC.
    M2Prime,
}

#[derive(Default)]
struct AkeKeys {
    ssid: [u8; 8],
    c: [u8; 16],
    c_prime: [u8; 16],
    m1: [u8; 32],
    m2: [u8; 32],
    m1_prime: [u8; 32],
    m2_prime: [u8; 32],
}

impl Zeroize for AkeKeys {
    fn zeroize(&mut self) {
        self.ssid.zeroize();
        self.c.zeroize();
        self.c_prime.zeroize();
        self.m1.zeroize();
        self.m2.zeroize();
        self.m1_prime.zeroize();
        self.m2_prime.zeroize();
    }
}

impl Drop for AkeKeys {
    fn drop(&mut self) {
        self.zeroize();
    }
}

/// A key pair, x secret and g^x public; wiped when dropped.
pub struct Dh {
    x: Int,
    gx: Int,
    r: Option<Zeroizing<[u8; 16]>>,
    ake: Option<AkeKeys>,
}

impl std::fmt::Debug for Dh {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Dh").field("committed", &self.r.is_some()).field("agreed", &self.ake.is_some()).finish_non_exhaustive()
    }
}

impl Drop for Dh {
    fn drop(&mut self) {
        self.x.zeroize();
        self.forget_ake();
    }
}

/// SHA-256 of `prefix || secbytes`, h2 of the spec.
fn h2(prefix: u8, secbytes: &[u8]) -> Zeroizing<Vec<u8>> {
    let mut h = hash::Digest::new(Hash::Sha256);
    h.update(&[prefix]);
    h.update(secbytes);
    Zeroizing::new(h.finish())
}

fn copy<const N: usize>(from: &[u8]) -> [u8; N] {
    let mut out = [0u8; N];
    out.copy_from_slice(from.get(..N).expect("a digest at least that long"));
    out
}

impl Dh {
    /// A fresh pair: x of [`PRIVATE_BITS`] random bits.
    pub fn generate() -> Result<Self, Error> {
        let x = group::random_exponent(PRIVATE_BITS)?;
        Ok(Self::from_private(x))
    }

    fn from_private(x: Int) -> Self {
        let gx = group::pow(&group::G, &x);
        Self { x, gx, r: None, ake: None }
    }

    /// MPI(g^x), as the D-H Key message and the Data Messages carry it.
    pub fn public_mpi(&self) -> Vec<u8> {
        group::to_mpi(&self.gx)
    }

    /// The D-H Commit's two fields: AES128-CTR under a fresh r (zero IV) of
    /// MPI(g^x), and SHA256 of MPI(g^x). Once per pair: a second call is
    /// [`Error::Invalid`], since the commitment is to one r.
    pub fn commit(&mut self) -> Result<(Vec<u8>, [u8; 32]), Error> {
        if self.r.is_some() {
            return Err(Error::Invalid);
        }
        let mut r = Zeroizing::new([0u8; 16]);
        tacky_crypto::random::fill(r.as_mut())?;
        let gx = self.public_mpi();
        let encrypted = tacky_crypto::aes::encrypt(tacky_crypto::aes::Mode::Ctr, r.as_ref(), &[0; 16], &gx)?;
        let hashed = copy(&hash::digest(Hash::Sha256, &gx));
        self.r = Some(r);
        Ok((encrypted, hashed))
    }

    /// The commitment's r, which the Reveal Signature message reveals.
    pub fn reveal(&self) -> Result<[u8; 16], Error> {
        self.r.as_ref().map(|r| **r).ok_or(Error::Invalid)
    }

    /// The AKE's keys from the other side's MPI(g^y) (exactly an MPI, and a
    /// legal value: 2 <= g^y <= p-2, else [`Error::Invalid`]); the secure
    /// session id is returned, for the user to compare.
    pub fn agree(&mut self, their_mpi: &[u8]) -> Result<[u8; 8], Error> {
        let theirs = group::element_from_mpi(their_mpi).ok_or(Error::Invalid)?;
        let secbytes = Zeroizing::new(group::to_mpi(&Zeroizing::new(group::pow(&theirs, &self.x))));
        let h = h2(0x00, &secbytes);
        let mut keys = AkeKeys { ssid: copy(&h), ..AkeKeys::default() };
        let h = h2(0x01, &secbytes);
        keys.c = copy(&h);
        keys.c_prime = copy(h.get(16..).expect("32 bytes"));
        keys.m1 = copy(&h2(0x02, &secbytes));
        keys.m2 = copy(&h2(0x03, &secbytes));
        keys.m1_prime = copy(&h2(0x04, &secbytes));
        keys.m2_prime = copy(&h2(0x05, &secbytes));
        let ssid = keys.ssid;
        self.ake = Some(keys);
        Ok(ssid)
    }

    fn keys(&self) -> Result<&AkeKeys, Error> {
        self.ake.as_ref().ok_or(Error::Invalid)
    }

    /// HMAC-SHA256 of `data` under one of the AKE's MAC keys.
    pub fn mac(&self, which: AkeMac, data: &[u8]) -> Result<[u8; 32], Error> {
        let keys = self.keys()?;
        let key = match which {
            AkeMac::M1 => &keys.m1,
            AkeMac::M2 => &keys.m2,
            AkeMac::M1Prime => &keys.m1_prime,
            AkeMac::M2Prime => &keys.m2_prime,
        };
        Ok(copy(&Zeroizing::new(hash::hmac(Hash::Sha256, key, data))))
    }

    /// Whether `mac` (20 or 32 bytes: the spec sends the first 160 bits)
    /// is the start of [`Dh::mac`] of `data`, compared in constant time.
    pub fn verify(&self, which: AkeMac, data: &[u8], mac: &[u8]) -> Result<bool, Error> {
        if mac.len() != 20 && mac.len() != 32 {
            return Err(Error::Length);
        }
        let full = Zeroizing::new(self.mac(which, data)?);
        Ok(tacky_crypto::ct_eq(full.get(..mac.len()).unwrap_or(&[]), mac))
    }

    /// AES128-CTR of `data` under c or c', the IV zero: the same call
    /// encrypts and decrypts.
    pub fn crypt(&self, which: AkeCipher, data: &[u8]) -> Result<Vec<u8>, Error> {
        let keys = self.keys()?;
        let key = match which {
            AkeCipher::C => &keys.c,
            AkeCipher::CPrime => &keys.c_prime,
        };
        tacky_crypto::aes::encrypt(tacky_crypto::aes::Mode::Ctr, key, &[0; 16], data)
    }

    /// Forget r and the AKE's keys, keeping the pair: done when the AKE is.
    pub fn forget_ake(&mut self) {
        self.r = None;
        self.ake = None;
    }

    pub(crate) fn private(&self) -> &Int {
        &self.x
    }

    pub(crate) fn public(&self) -> &Int {
        &self.gx
    }
}

/// The other side's commitment opened, once its r is revealed: AES128-CTR
/// of `encrypted` under r (zero IV), which must hash (SHA-256) to `hash`,
/// compared in constant time; [`Error::Invalid`] otherwise. What comes out
/// is their MPI(g^x), public from then on.
pub fn open_commitment(r: &[u8; 16], encrypted: &[u8], hash: &[u8; 32]) -> Result<Vec<u8>, Error> {
    let opened = tacky_crypto::aes::decrypt(tacky_crypto::aes::Mode::Ctr, r, &[0; 16], encrypted)?;
    if tacky_crypto::ct_eq(&hash::digest(Hash::Sha256, &opened), hash) { Ok(opened) } else { Err(Error::Invalid) }
}

/// Whether `mpi` is exactly an MPI of a legal D-H public key.
pub fn check_public(mpi: &[u8]) -> bool {
    group::element_from_mpi(mpi).is_some()
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) fn fixed(x: u64) -> Dh {
        Dh::from_private(Int::from_u64(x))
    }

    #[test]
    fn both_sides_derive_the_same_keys() {
        let mut a = Dh::generate().unwrap();
        let mut b = Dh::generate().unwrap();
        let ssid_a = a.agree(&b.public_mpi()).unwrap();
        let ssid_b = b.agree(&a.public_mpi()).unwrap();
        assert_eq!(ssid_a, ssid_b);
        for which in [AkeMac::M1, AkeMac::M2, AkeMac::M1Prime, AkeMac::M2Prime] {
            let mac = a.mac(which, b"data").unwrap();
            assert_eq!(b.mac(which, b"data").unwrap(), mac);
            assert!(b.verify(which, b"data", &mac).unwrap());
            assert!(b.verify(which, b"data", &mac[..20]).unwrap());
            assert!(!b.verify(which, b"datA", &mac[..20]).unwrap());
            assert_eq!(b.verify(which, b"data", &mac[..19]), Err(Error::Length));
        }
        for which in [AkeCipher::C, AkeCipher::CPrime] {
            let ct = a.crypt(which, b"signature").unwrap();
            assert_ne!(&ct[..], b"signature");
            assert_eq!(b.crypt(which, &ct).unwrap(), b"signature");
        }
        // 32 bytes: one byte under the two keys matched by chance one run in 256.
        let block = [0x78u8; 32];
        assert_ne!(a.crypt(AkeCipher::C, &block).unwrap(), a.crypt(AkeCipher::CPrime, &block).unwrap());
    }

    /// Against an independent derivation: s = 2^(x y), the keys as the
    /// spec lists them, computed here from the hash primitives alone.
    #[test]
    fn keys_follow_the_spec() {
        let mut a = fixed(0x1234_5678);
        let b = fixed(0x9abc_def0);
        let ssid = a.agree(&b.public_mpi()).unwrap();
        let s = group::pow_g(&Int::from_u64(0x1234_5678).wrapping_mul(&Int::from_u64(0x9abc_def0)));
        let secbytes = group::to_mpi(&s);
        let h = |b: u8| {
            let mut v = vec![b];
            v.extend_from_slice(&secbytes);
            hash::digest(Hash::Sha256, &v)
        };
        assert_eq!(&ssid[..], &h(0)[..8]);
        let c = &h(1)[..16];
        let pt = b"hello";
        assert_eq!(a.crypt(AkeCipher::C, pt).unwrap(), tacky_crypto::aes::encrypt(tacky_crypto::aes::Mode::Ctr, c, &[0; 16], pt).unwrap());
        let cp = &h(1)[16..];
        assert_eq!(a.crypt(AkeCipher::CPrime, pt).unwrap(), tacky_crypto::aes::encrypt(tacky_crypto::aes::Mode::Ctr, cp, &[0; 16], pt).unwrap());
        for (which, b) in [(AkeMac::M1, 2), (AkeMac::M2, 3), (AkeMac::M1Prime, 4), (AkeMac::M2Prime, 5)] {
            assert_eq!(a.mac(which, b"d").unwrap().to_vec(), hash::hmac(Hash::Sha256, &h(b), b"d"), "{which:?}");
        }
    }

    #[test]
    fn a_commitment_opens_with_its_r_only() {
        let mut a = Dh::generate().unwrap();
        let (enc, hashed) = a.commit().unwrap();
        let r = a.reveal().unwrap();
        assert_eq!(open_commitment(&r, &enc, &hashed).unwrap(), a.public_mpi());
        let mut wrong = r;
        wrong[0] ^= 1;
        assert_eq!(open_commitment(&wrong, &enc, &hashed), Err(Error::Invalid));
        let mut other = hashed;
        other[31] ^= 1;
        assert_eq!(open_commitment(&r, &enc, &other), Err(Error::Invalid));
    }

    #[test]
    fn commit_and_reveal() {
        let mut a = Dh::generate().unwrap();
        assert_eq!(a.reveal(), Err(Error::Invalid));
        let (enc, hashed) = a.commit().unwrap();
        assert_eq!(a.commit().err(), Some(Error::Invalid), "one r per pair");
        let r = a.reveal().unwrap();
        let gx = tacky_crypto::aes::decrypt(tacky_crypto::aes::Mode::Ctr, &r, &[0; 16], &enc).unwrap();
        assert_eq!(gx, a.public_mpi());
        assert_eq!(hash::digest(Hash::Sha256, &gx), hashed.to_vec());
        a.forget_ake();
        assert_eq!(a.reveal(), Err(Error::Invalid));
    }

    #[test]
    fn keys_before_agreement_and_bad_public_keys() {
        let mut a = Dh::generate().unwrap();
        assert_eq!(a.mac(AkeMac::M1, b"").err(), Some(Error::Invalid));
        assert_eq!(a.crypt(AkeCipher::C, b"").err(), Some(Error::Invalid));
        assert_eq!(a.verify(AkeMac::M1, b"", &[0; 20]).err(), Some(Error::Invalid));
        assert_eq!(a.agree(&group::to_mpi(&Int::ONE)).err(), Some(Error::Invalid));
        assert_eq!(a.agree(&[0, 0, 0]).err(), Some(Error::Invalid));
        assert!(check_public(&a.public_mpi()));
        assert!(!check_public(&group::to_mpi(&group::P)));
        assert!(format!("{a:?}").contains("agreed: false"));
    }

    #[test]
    fn private_exponents_have_320_bits() {
        let a = Dh::generate().unwrap();
        assert!(a.private().bits_vartime() as usize <= PRIVATE_BITS);
        assert_eq!(group::pow_g(a.private()), *a.public());
    }
}
