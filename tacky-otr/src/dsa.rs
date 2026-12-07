//! OTR's long-term key: DSA with a 1024-bit p and a 160-bit q, signing a
//! 32-byte MAC that is "taken modulo q instead of being truncated (as
//! described in FIPS-186), and not hashed again" (the spec's "Public keys,
//! signatures, and fingerprints").
//!
//! The domain parameters are generated as FIPS 186-4's A.1.1 shape asks (a
//! random 160-bit prime q, then a 1024-bit prime p = kq + 1, then g of order
//! q) with crypto-primes' Baillie-PSW and Miller-Rabin tests; they are
//! public, so that part runs in variable time. The private exponent x and
//! the nonce k only ever meet crypto-bigint's constant-time arithmetic, and
//! k is RFC 6979's deterministic nonce (HMAC-SHA256 as the DRBG), so a
//! weak or failing generator at signing time cannot reveal x.
//!
//! A peer's key is accepted with q of exactly 160 bits (the wire signature
//! is two 20-byte halves) and p of at most 4096 bits, g and y in [2, p-1].
//! Every OTR client makes 1024-bit keys; the bound keeps a peer who has not
//! yet proved anything from making us exponentiate modulo a huge p.

use crypto_bigint::modular::{MontyForm, MontyParams};
use crypto_bigint::{Integer, NonZero, Odd, U192, U256, U1024, U4096, Zero};
use rand_core::OsRng;
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use crate::Error;
use tacky_crypto::hash::{self, Hash};
use crate::group::{uint_from_be, uint_to_be, uint_to_be_padded};
use crate::mpi;

/// p, g and y: up to 4096 bits.
type Wide = U4096;
/// q, x, k, r and s: 160 bits, in the narrowest width that holds them.
type Narrow = U192;

/// The length of each half of a signature, q's length in bytes.
pub const SIG_HALF: usize = 20;
/// A signature on the wire: r then s, 20 bytes each.
pub const SIG_LEN: usize = 2 * SIG_HALF;
/// The fingerprint's length (SHA-1).
pub const FINGERPRINT_LEN: usize = 20;
/// The private key format's version byte.
const KEY_FORMAT: u8 = 0x01;
const Q_BITS: u32 = 160;
const P_BITS: u32 = 1024;
const MAX_P_BYTES: usize = 512;

/// A DSA public key as OTR carries it.
#[derive(Clone, Debug, PartialEq, Eq)]
struct Public {
    p: Wide,
    q: Narrow,
    g: Wide,
    y: Wide,
}

impl Public {
    /// The shape every key here has, ours or a peer's (module comment).
    fn sane(&self) -> bool {
        let two = Wide::from_u8(2);
        self.q.bits_vartime() == Q_BITS
            && bool::from(self.q.is_odd())
            && self.p.bits_vartime() <= Wide::BITS
            && bool::from(self.p.is_odd())
            && self.q.resize::<{ Wide::LIMBS }>().cmp_vartime(&self.p).is_lt()
            && self.g.cmp_vartime(&two).is_ge()
            && self.g.cmp_vartime(&self.p).is_lt()
            && self.y.cmp_vartime(&two).is_ge()
            && self.y.cmp_vartime(&self.p).is_lt()
    }

    /// PUBKEY: SHORT 0x0000 (DSA), then MPIs p, q, g, y.
    fn wire(&self) -> Vec<u8> {
        let mut out = vec![0, 0];
        out.extend(mpi::encode(&uint_to_be(&self.p)));
        out.extend(mpi::encode(&uint_to_be(&self.q)));
        out.extend(mpi::encode(&uint_to_be(&self.g)));
        out.extend(mpi::encode(&uint_to_be(&self.y)));
        out
    }

    /// The four MPIs off the front of `rest`.
    fn read_mpis(rest: &mut &[u8]) -> Option<Self> {
        let p = uint_from_be(mpi::read(rest, MAX_P_BYTES)?)?;
        let q = uint_from_be(mpi::read(rest, Narrow::BYTES)?)?;
        let g = uint_from_be(mpi::read(rest, MAX_P_BYTES)?)?;
        let y = uint_from_be(mpi::read(rest, MAX_P_BYTES)?)?;
        let public = Self { p, q, g, y };
        public.sane().then_some(public)
    }

    /// A PUBKEY that is exactly `bytes`.
    fn parse(bytes: &[u8]) -> Option<Self> {
        let (kind, mut rest) = bytes.split_first_chunk::<2>()?;
        if kind != &[0, 0] {
            return None;
        }
        let public = Self::read_mpis(&mut rest)?;
        rest.is_empty().then_some(public)
    }

    fn p_params(&self) -> MontyParams<{ Wide::LIMBS }> {
        MontyParams::new_vartime(Odd::new(self.p).expect("p was checked odd"))
    }

    fn q_params(&self) -> MontyParams<{ Narrow::LIMBS }> {
        MontyParams::new_vartime(Odd::new(self.q).expect("q is odd: it has 160 bits and is checked prime-shaped"))
    }

    /// `n` reduced mod q, through the width of `n`.
    fn reduce(&self, m: &[u8; 32]) -> Narrow {
        let wide: U256 = uint_from_be(m).expect("32 bytes fit 256 bits");
        let q = NonZero::new(self.q.resize::<{ U256::LIMBS }>()).expect("q has 160 bits");
        wide.rem(&q).resize()
    }

    /// x mod q of a value of p's width.
    fn wide_mod_q(&self, x: &Wide) -> Narrow {
        let q = NonZero::new(self.q.resize::<{ Wide::LIMBS }>()).expect("q has 160 bits");
        x.rem(&q).resize()
    }

    /// FIPS 186-4 4.7, with the digest already the integer m mod q.
    fn verify(&self, z: &Narrow, r: &Narrow, s: &Narrow) -> bool {
        let q = self.q;
        let in_range = |v: &Narrow| bool::from(!v.is_zero()) && v.cmp_vartime(&q).is_lt();
        if !in_range(r) || !in_range(s) {
            return false;
        }
        let qp = self.q_params();
        let w = invert_mod_q(s, &q, qp);
        let u1 = (MontyForm::new(z, qp) * MontyForm::new(&w, qp)).retrieve();
        let u2 = (MontyForm::new(r, qp) * MontyForm::new(&w, qp)).retrieve();
        let pp = self.p_params();
        let v = MontyForm::new(&self.g, pp).pow_bounded_exp(&u1, Q_BITS) * MontyForm::new(&self.y, pp).pow_bounded_exp(&u2, Q_BITS);
        self.wide_mod_q(&v.retrieve()) == *r
    }
}

/// a^-1 mod q as a^(q-2): q is prime for every key that signs here, and
/// for a peer's key whose q is not, the inverse is merely wrong and the
/// signature fails to verify.
fn invert_mod_q(a: &Narrow, q: &Narrow, params: MontyParams<{ Narrow::LIMBS }>) -> Narrow {
    MontyForm::new(a, params).pow_bounded_exp(&q.wrapping_sub(&Narrow::from_u8(2)), Q_BITS).retrieve()
}

/// Our long-term key: the public part and x. Wiped when dropped; its
/// Debug shows the public part and never x.
pub struct DsaKey {
    public: Public,
    x: Narrow,
}

impl std::fmt::Debug for DsaKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("DsaKey").field("public", &self.public).field("x", &"<redacted>").finish()
    }
}

impl Zeroize for DsaKey {
    fn zeroize(&mut self) {
        self.x.zeroize();
    }
}

impl Drop for DsaKey {
    fn drop(&mut self) {
        self.zeroize();
    }
}

impl ZeroizeOnDrop for DsaKey {}

impl DsaKey {
    /// A fresh key: new domain parameters (a second or so), then x and y.
    pub fn generate() -> Result<Self, Error> {
        let mut rng = OsRng;
        let q: U192 = crypto_primes::generate_prime_with_rng(&mut rng, Q_BITS);
        let q_wide = q.resize::<{ U1024::LIMBS }>();
        let two_q = NonZero::new(q_wide.shl_vartime(1)).expect("q is not zero");
        let p = loop {
            let mut bytes = Zeroizing::new([0u8; 128]);
            tacky_crypto::random::fill(bytes.as_mut())?;
            bytes[0] |= 0x80;
            let x: U1024 = uint_from_be(bytes.as_ref()).expect("128 bytes fit 1024 bits");
            let c = x.rem(&two_q);
            let p = x.wrapping_sub(&c).wrapping_add(&U1024::ONE);
            if p.bits_vartime() == P_BITS && crypto_primes::is_prime_with_rng(&mut rng, &p) {
                break p;
            }
        };
        let p_wide: Wide = p.resize();
        // e = (p - 1) / q; g = h^e for the first h in 2, 3, ... that is not 1.
        let (e, _) = p_wide.wrapping_sub(&Wide::ONE).div_rem_vartime(&NonZero::new(q.resize::<{ Wide::LIMBS }>()).expect("q is not zero"));
        let pp = MontyParams::new_vartime(Odd::new(p_wide).expect("p is odd"));
        let mut h = 2u8;
        let g = loop {
            let g = MontyForm::new(&Wide::from_u8(h), pp).pow(&e).retrieve();
            if g != Wide::ONE {
                break g;
            }
            h = h.checked_add(1).ok_or(Error::Invalid)?;
        };
        let mut public = Public { p: p_wide, q, g, y: Wide::ZERO };
        let x = loop {
            let mut bytes = Zeroizing::new([0u8; 20]);
            tacky_crypto::random::fill(bytes.as_mut())?;
            let x: Narrow = uint_from_be(bytes.as_ref()).expect("20 bytes fit 192 bits");
            if bool::from(!x.is_zero()) && x.cmp_vartime(&q).is_lt() {
                break x;
            }
        };
        public.y = MontyForm::new(&public.g, public.p_params()).pow_bounded_exp(&x, Q_BITS).retrieve();
        Ok(Self { public, x })
    }

    /// A key in the private format:
    ///
    /// ```text
    /// BYTE 0x01, MPI p, MPI q, MPI g, MPI y, MPI x
    /// ```
    ///
    /// with x in [1, q-1] and y = g^x mod p, so a damaged key is refused
    /// rather than signing with something else.
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, Error> {
        let (&version, mut rest) = bytes.split_first().ok_or(Error::Invalid)?;
        if version != KEY_FORMAT {
            return Err(Error::Invalid);
        }
        let public = Public::read_mpis(&mut rest).ok_or(Error::Invalid)?;
        let x: Narrow = mpi::read(&mut rest, Narrow::BYTES).and_then(uint_from_be).ok_or(Error::Invalid)?;
        if !rest.is_empty() || bool::from(x.is_zero()) || x.cmp_vartime(&public.q).is_ge() {
            return Err(Error::Invalid);
        }
        let key = Self { public, x };
        let y = MontyForm::new(&key.public.g, key.public.p_params()).pow_bounded_exp(&key.x, Q_BITS).retrieve();
        if y != key.public.y {
            return Err(Error::Invalid);
        }
        Ok(key)
    }

    /// The key in [`DsaKey::from_bytes`]'s format; wiped when dropped.
    pub fn to_bytes(&self) -> Zeroizing<Vec<u8>> {
        let mut out = Zeroizing::new(vec![KEY_FORMAT]);
        let public = self.public.wire();
        out.extend_from_slice(public.get(2..).unwrap_or(&[]));
        let x = Zeroizing::new(uint_to_be(&self.x));
        out.extend_from_slice(&Zeroizing::new(mpi::encode(&x)));
        out
    }

    /// PUBKEY, the public key as the AKE carries it.
    pub fn public_wire(&self) -> Vec<u8> {
        self.public.wire()
    }

    /// SHA-1 of PUBKEY without its two type bytes, the spec's exception
    /// that libotr follows, so the 40 hex digits match what its clients show.
    pub fn fingerprint(&self) -> [u8; FINGERPRINT_LEN] {
        fingerprint_of(&self.public_wire()).expect("our own key is well formed")
    }

    /// The signature of the 32-byte `m` (an AKE's MAC), r and s 20 bytes each.
    pub fn sign(&self, m: &[u8; 32]) -> [u8; SIG_LEN] {
        let z = self.public.reduce(m);
        self.sign_reduced(&z)
    }

    /// The signature of the integer `z` (below q), the nonce derived from
    /// x and `z` itself as RFC 6979 3.2 derives it: the value signed and the
    /// value the nonce comes from are the same bits, so two messages signed
    /// with one k are the same message (AUDIT-2026-10-22 item 9: before, k
    /// came from m's first 160 bits while z was all of m mod q).
    fn sign_reduced(&self, z: &Narrow) -> [u8; SIG_LEN] {
        let public = &self.public;
        let qp = public.q_params();
        let pp = public.p_params();
        let mut nonces = Rfc6979::new(&self.x, &public.q, z);
        loop {
            let k = Zeroizing::new(nonces.next());
            let r = public.wide_mod_q(&MontyForm::new(&public.g, pp).pow_bounded_exp(&*k, Q_BITS).retrieve());
            if bool::from(r.is_zero()) {
                continue;
            }
            let kinv = Zeroizing::new(invert_mod_q(&k, &public.q, qp));
            let xr = Zeroizing::new((MontyForm::new(&self.x, qp) * MontyForm::new(&r, qp)).retrieve());
            let sum = Zeroizing::new(z.add_mod(&xr, &public.q));
            let s = (MontyForm::new(&*kinv, qp) * MontyForm::new(&*sum, qp)).retrieve();
            if bool::from(s.is_zero()) {
                continue;
            }
            let mut out = [0u8; SIG_LEN];
            out[..SIG_HALF].copy_from_slice(&uint_to_be_padded(&r, SIG_HALF));
            out[SIG_HALF..].copy_from_slice(&uint_to_be_padded(&s, SIG_HALF));
            return out;
        }
    }
}

/// The fingerprint of a PUBKEY, or `None` when it is no acceptable key.
pub fn fingerprint_of(public_wire: &[u8]) -> Option<[u8; FINGERPRINT_LEN]> {
    Public::parse(public_wire)?;
    let digest = hash::digest(Hash::Sha1, public_wire.get(2..)?);
    digest.try_into().ok()
}

/// Whether `sig` (r then s, 20 bytes each) is the signature of the 32-byte
/// `m`, taken mod q, under `public_wire` (a PUBKEY, exactly). A key that
/// is not acceptable (module comment) is [`Error::Invalid`]; a wrong
/// signature is `Ok(false)`.
pub fn verify(public_wire: &[u8], m: &[u8; 32], sig: &[u8]) -> Result<bool, Error> {
    let public = Public::parse(public_wire).ok_or(Error::Invalid)?;
    if sig.len() != SIG_LEN {
        return Err(Error::Length);
    }
    let (r, s) = sig.split_at(SIG_HALF);
    let r: Narrow = uint_from_be(r).expect("20 bytes fit 192 bits");
    let s: Narrow = uint_from_be(s).expect("20 bytes fit 192 bits");
    Ok(public.verify(&public.reduce(m), &r, &s))
}

/// RFC 6979 3.2's generator of k for a 160-bit q, HMAC-SHA256 its HMAC.
struct Rfc6979 {
    k: [u8; 32],
    v: [u8; 32],
    q: Narrow,
}

impl Drop for Rfc6979 {
    fn drop(&mut self) {
        self.k.zeroize();
        self.v.zeroize();
    }
}

impl Rfc6979 {
    fn hmac(key: &[u8; 32], parts: &[&[u8]]) -> [u8; 32] {
        let mut mac = hash::Hmac::new(Hash::Sha256, key);
        for part in parts {
            mac.update(part);
        }
        let out = Zeroizing::new(mac.finish());
        let mut fixed = [0u8; 32];
        fixed.copy_from_slice(&out);
        fixed
    }

    /// 3.2 steps b to f: x as int2octets, h1 as bits2octets.
    fn new(x: &Narrow, q: &Narrow, z: &Narrow) -> Self {
        let x_octets = Zeroizing::new(uint_to_be_padded(x, SIG_HALF));
        let h_octets = Zeroizing::new(uint_to_be_padded(z, SIG_HALF));
        let mut g = Self { k: [0; 32], v: [1; 32], q: *q };
        g.k = Self::hmac(&g.k, &[&g.v, &[0x00], &x_octets, &h_octets]);
        g.v = Self::hmac(&g.k, &[&g.v]);
        g.k = Self::hmac(&g.k, &[&g.v, &[0x01], &x_octets, &h_octets]);
        g.v = Self::hmac(&g.k, &[&g.v]);
        g
    }

    /// 3.2 step h: the next candidate in [1, q-1].
    fn next(&mut self) -> Narrow {
        loop {
            self.v = Self::hmac(&self.k, &[&self.v]);
            let k = bits2int(&self.v);
            if bool::from(!k.is_zero()) && k.cmp_vartime(&self.q).is_lt() {
                // Ready for the next call, should this k give r or s of 0.
                self.k = Self::hmac(&self.k, &[&self.v, &[0x00]]);
                self.v = Self::hmac(&self.k, &[&self.v]);
                return k;
            }
            self.k = Self::hmac(&self.k, &[&self.v, &[0x00]]);
            self.v = Self::hmac(&self.k, &[&self.v]);
        }
    }
}

/// RFC 6979 2.3.2 for qlen = 160: the leftmost 160 bits of `b`, which is
/// its first 20 bytes (or `b` itself when shorter).
fn bits2int(b: &[u8]) -> Narrow {
    uint_from_be(b.get(..b.len().min(SIG_HALF)).unwrap_or(&[])).expect("20 bytes fit 192 bits")
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    /// RFC 6979 A.2.1: the 1024-bit DSA key.
    pub(crate) fn rfc6979_key() -> DsaKey {
        let h = |s: &str| -> Vec<u8> { (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect() };
        let p = h(concat!(
            "86F5CA03DCFEB225063FF830A0C769B9DD9D6153AD91D7CE27F787C43278B447",
            "E6533B86B18BED6E8A48B784A14C252C5BE0DBF60B86D6385BD2F12FB763ED88",
            "73ABFD3F5BA2E0A8C0A59082EAC056935E529DAF7C610467899C77ADEDFC846C",
            "881870B7B19B2B58F9BE0521A17002E3BDD6B86685EE90B3D9A1B02B782B1779"
        ));
        let q = h("996F967F6C8E388D9E28D01E205FBA957A5698B1");
        let g = h(concat!(
            "07B0F92546150B62514BB771E2A0C0CE387F03BDA6C56B505209FF25FD3C133D",
            "89BBCD97E904E09114D9A7DEFDEADFC9078EA544D2E401AEECC40BB9FBBF78FD",
            "87995A10A1C27CB7789B594BA7EFB5C4326A9FE59A070E136DB77175464ADCA4",
            "17BE5DCE2F40D10A46A3A3943F26AB7FD9C0398FF8C76EE0A56826A8A88F1DBD"
        ));
        let x = h("411602CB19A6CCC34494D79D98EF1E7ED5AF25F7");
        let y = h(concat!(
            "5DF5E01DED31D0297E274E1691C192FE5868FEF9E19A84776454B100CF16F653",
            "92195A38B90523E2542EE61871C0440CB87C322FC4B4D2EC5E1E7EC766E1BE8D",
            "4CE935437DC11C3C8FD426338933EBFE739CB3465F4D3668C5E473508253B1E6",
            "82F65CBDC4FAE93C2EA212390E54905A86E2223170B44EAA7DA5DD9FFCFB7F3B"
        ));
        let mut bytes = vec![KEY_FORMAT];
        for part in [&p, &q, &g, &y, &x] {
            bytes.extend(mpi::encode(part));
        }
        DsaKey::from_bytes(&bytes).unwrap()
    }

    /// `{:?}` of our key shows its public part and never x (audit
    /// 2026-12-07 L8): a derived Debug printed the long-term private key
    /// into any log or panic message that formatted it.
    #[test]
    fn debug_never_prints_the_private_key() {
        let key = rfc6979_key();
        let shown = format!("{key:?} {key:#?}").to_lowercase();
        assert!(!shown.contains("411602cb19a6ccc34494d79d98ef1e7ed5af25f7"), "{shown}");
        assert!(shown.contains("dsakey") && shown.contains("5df5e01ded31d029"), "{shown}");
    }

    fn sha256(data: &[u8]) -> [u8; 32] {
        hash::digest(Hash::Sha256, data).try_into().unwrap()
    }

    /// The RFC's two SHA-256 vectors, through the generic signer with
    /// bits2int as the digest's integer: k, and so r and s, must agree.
    #[test]
    fn rfc6979_a_2_1_sha256_vectors() {
        let key = rfc6979_key();
        for (msg, r, s) in [
            (&b"sample"[..], "81F2F5850BE5BC123C43F71A3033E9384611C545", "4CDD914B65EB6C66A8AAAD27299BEE6B035F5E89"),
            (&b"test"[..], "22518C127299B0F6FDC9872B282B9E70D0790812", "6837EC18F150D55DE95B5E29BE7AF5D01E4FE160"),
        ] {
            let h1 = sha256(msg);
            let mut z = bits2int(&h1);
            if z.cmp_vartime(&key.public.q).is_ge() {
                z = z.wrapping_sub(&key.public.q);
            }
            let sig = key.sign_reduced(&z);
            let hex: String = sig.iter().map(|b| format!("{b:02X}")).collect();
            assert_eq!(&hex[..40], r, "r for {msg:?}");
            assert_eq!(&hex[40..], s, "s for {msg:?}");
            assert!(key.public.verify(&z, &bits2int(&sig[..20]), &bits2int(&sig[20..])));
        }
    }

    #[test]
    fn rfc6979_k_for_sample() {
        let key = rfc6979_key();
        let h1 = sha256(b"sample");
        let mut z = bits2int(&h1);
        if z.cmp_vartime(&key.public.q).is_ge() {
            z = z.wrapping_sub(&key.public.q);
        }
        let mut g = Rfc6979::new(&key.x, &key.public.q, &z);
        let k = g.next();
        let hex: String = k.to_be_bytes().iter().skip(4).map(|b| format!("{b:02X}")).collect();
        assert_eq!(hex, "519BA0546D0C39202A7D34D7DFA5E760B318BCFB");
    }

    /// A peer's PUBKEY whose q is even (or not below p) is refused at the
    /// parse, never reaching the Montgomery parameters, which want an odd
    /// modulus and panicked on it (AUDIT-2026-10-22 item 2).
    #[test]
    fn a_key_with_an_even_q_is_refused_not_panicked() {
        let mut p = vec![0u8; 128];
        p[0] = 0x80;
        p[127] = 0x01;
        let mut q = vec![0u8; 20];
        q[0] = 0x80;
        q[19] = 0x02;
        let wire = |q: &[u8]| {
            let mut out = vec![0u8, 0u8];
            for part in [&p[..], q, &[2u8][..], &[3u8][..]] {
                out.extend(mpi::encode(part));
            }
            out
        };
        let m = [0u8; 32];
        let mut sig = [0u8; 40];
        sig[19] = 1;
        sig[39] = 1;
        assert_eq!(fingerprint_of(&wire(&q)), None);
        assert_eq!(verify(&wire(&q), &m, &sig), Err(Error::Invalid));
        q[19] = 0x03;
        assert!(fingerprint_of(&wire(&q)).is_some(), "the odd neighbour parses");
        assert_eq!(verify(&wire(&q), &m, &sig), Ok(false));
        // q not below p: a p of 160 bits under this q.
        let mut small = vec![0u8; 20];
        small[0] = 0x80;
        small[19] = 0x01;
        let mut out = vec![0u8, 0u8];
        for part in [&small[..], &q[..], &[2u8][..], &[3u8][..]] {
            out.extend(mpi::encode(part));
        }
        assert_eq!(fingerprint_of(&out), None);
    }

    #[test]
    fn sign_verify_round_trip_and_tamper() {
        let key = rfc6979_key();
        let m = sha256(b"an AKE's MAC");
        let sig = key.sign(&m);
        let public = key.public_wire();
        assert_eq!(verify(&public, &m, &sig), Ok(true));
        assert_eq!(key.sign(&m), sig, "deterministic");
        let mut bad = sig;
        bad[5] ^= 1;
        assert_eq!(verify(&public, &m, &bad), Ok(false));
        let mut m2 = m;
        m2[31] ^= 1;
        assert_eq!(verify(&public, &m2, &sig), Ok(false));
        assert_eq!(verify(&public, &m, &sig[..39]), Err(Error::Length));
        assert_eq!(verify(&public[..public.len() - 1], &m, &sig), Err(Error::Invalid));
        // r or s of zero or at q
        let mut zero = sig;
        zero[..20].fill(0);
        assert_eq!(verify(&public, &m, &zero), Ok(false));
        let mut at_q = sig;
        at_q[20..].copy_from_slice(&uint_to_be_padded(&key.public.q, 20));
        assert_eq!(verify(&public, &m, &at_q), Ok(false));
    }

    /// m is reduced mod q, not truncated: m and m + q (as 256-bit
    /// integers) are one message.
    #[test]
    fn digest_is_taken_mod_q() {
        let key = rfc6979_key();
        let m = [0xffu8; 32];
        let as_int: U256 = uint_from_be(&m).unwrap();
        let q256 = key.public.q.resize::<{ U256::LIMBS }>();
        let other: U256 = as_int.wrapping_sub(&q256);
        let m2: [u8; 32] = other.to_be_bytes().into();
        let sig = key.sign(&m);
        assert_eq!(verify(&key.public_wire(), &m2, &sig), Ok(true));
    }

    #[test]
    fn private_format_round_trips_and_refuses_damage() {
        let key = rfc6979_key();
        let bytes = key.to_bytes();
        let again = DsaKey::from_bytes(&bytes).unwrap();
        assert_eq!(again.public, key.public);
        assert_eq!(*again.to_bytes(), *bytes);
        let mut bad = bytes.to_vec();
        bad[0] = 2;
        assert_eq!(DsaKey::from_bytes(&bad).err(), Some(Error::Invalid), "version");
        let mut bad = bytes.to_vec();
        let last = bad.len() - 1;
        bad[last] ^= 1;
        assert_eq!(DsaKey::from_bytes(&bad).err(), Some(Error::Invalid), "x not y's");
        let mut bad = bytes.to_vec();
        bad.push(0);
        assert_eq!(DsaKey::from_bytes(&bad).err(), Some(Error::Invalid), "trailing");
        assert_eq!(DsaKey::from_bytes(&[]).err(), Some(Error::Invalid));
        assert_eq!(DsaKey::from_bytes(&bytes[..10]).err(), Some(Error::Invalid));
    }

    #[test]
    fn fingerprint_is_sha1_of_the_mpis() {
        let key = rfc6979_key();
        let public = key.public_wire();
        let expect: [u8; 20] = hash::digest(Hash::Sha1, &public[2..]).try_into().unwrap();
        assert_eq!(key.fingerprint(), expect);
        assert_eq!(fingerprint_of(&[1, 0]), None);
        let mut wrong_type = public.clone();
        wrong_type[1] = 1;
        assert_eq!(fingerprint_of(&wrong_type), None);
    }

    #[test]
    fn public_keys_of_the_wrong_shape_are_refused() {
        let key = rfc6979_key();
        let pk = &key.public;
        let rebuilt = |p: &Wide, q: &Narrow, g: &Wide, y: &Wide| {
            let mut out = vec![0, 0];
            out.extend(mpi::encode(&uint_to_be(p)));
            out.extend(mpi::encode(&uint_to_be(q)));
            out.extend(mpi::encode(&uint_to_be(g)));
            out.extend(mpi::encode(&uint_to_be(y)));
            out
        };
        assert!(Public::parse(&rebuilt(&pk.p, &pk.q, &pk.g, &pk.y)).is_some());
        assert!(Public::parse(&rebuilt(&pk.p, &pk.q.shr_vartime(1), &pk.g, &pk.y)).is_none(), "q of 159 bits");
        assert!(Public::parse(&rebuilt(&pk.p, &pk.q, &Wide::ONE, &pk.y)).is_none(), "g = 1");
        assert!(Public::parse(&rebuilt(&pk.p, &pk.q, &pk.g, &pk.p)).is_none(), "y = p");
        assert!(Public::parse(&rebuilt(&pk.p.wrapping_add(&Wide::ONE), &pk.q, &pk.g, &pk.y)).is_none(), "even p");
        let mut long = vec![0, 0, 0, 0, 2, 1];
        long.extend(vec![1u8; 513]);
        assert!(Public::parse(&long).is_none(), "p past 4096 bits");
    }

    #[test]
    fn bits2int_takes_the_leftmost_160_bits() {
        let short = bits2int(&[1, 2]);
        assert_eq!(short, Narrow::from_u16(0x0102));
        let long = bits2int(&[0xab; 32]);
        assert_eq!(uint_to_be(&long), vec![0xab; 20]);
    }

    #[test]
    fn generate_makes_a_working_1024_160_key() {
        let key = DsaKey::generate().unwrap();
        assert_eq!(key.public.p.bits_vartime(), P_BITS);
        assert_eq!(key.public.q.bits_vartime(), Q_BITS);
        let m = sha256(b"x");
        assert_eq!(verify(&key.public_wire(), &m, &key.sign(&m)), Ok(true));
        let again = DsaKey::from_bytes(&key.to_bytes()).unwrap();
        assert_eq!(again.fingerprint(), key.fingerprint());
    }
}
