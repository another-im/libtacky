//! The Diffie-Hellman group every OTR exponentiation is in: RFC 3526's
//! 1536-bit MODP group, generator 2, whose order is the prime
//! q = (p - 1) / 2 (p is a safe prime and 2 a quadratic residue mod p), and
//! the integers and MPIs around it.
//!
//! Every operation that touches a secret is crypto-bigint's constant-time
//! arithmetic: Montgomery multiplication, a fixed-window exponentiation
//! over all 1536 bits of the exponent, the inverse as b^(p-2), and the
//! reductions mod q as full-width divisions. Only public values are ever
//! compared or measured in variable time.

use crypto_bigint::modular::{MontyForm, MontyParams};
use crypto_bigint::{NonZero, Odd, U1536, Uint, Word};
use std::sync::OnceLock;
use zeroize::Zeroizing;

use crate::Error;
use crate::mpi;

/// The integers of the group: 1536 bits.
pub(crate) type Int = U1536;

/// RFC 3526, section 2: the 1536-bit MODP group's prime.
pub(crate) const P: Int = Int::from_be_hex(concat!(
    "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1",
    "29024E088A67CC74020BBEA63B139B22514A08798E3404DD",
    "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245",
    "E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED",
    "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3D",
    "C2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F",
    "83655D23DCA3AD961C62F356208552BB9ED529077096966D",
    "670C354E4ABC9804F1746C08CA237327FFFFFFFFFFFFFFFF"
));

/// The group's generator.
pub(crate) const G: Int = Int::from_u8(2);

/// The longest MPI the group has a use for: 192 bytes, p's own length.
pub(crate) const MAX_BYTES: usize = 192;

struct Moduli {
    p: MontyParams<{ Int::LIMBS }>,
    q: MontyParams<{ Int::LIMBS }>,
    q_int: Int,
}

fn moduli() -> &'static Moduli {
    static M: OnceLock<Moduli> = OnceLock::new();
    M.get_or_init(|| {
        let q_int = P.shr_vartime(1);
        Moduli {
            p: MontyParams::new_vartime(Odd::new(P).expect("p is odd")),
            q: MontyParams::new_vartime(Odd::new(q_int).expect("q is odd")),
            q_int,
        }
    })
}

/// q = (p - 1) / 2, the order of the subgroup 2 generates.
#[cfg(test)]
pub(crate) fn q() -> Int {
    moduli().q_int
}

/// base^exponent mod p, constant time in both. `base` must be below p.
pub(crate) fn pow(base: &Int, exponent: &Int) -> Int {
    MontyForm::new(base, moduli().p).pow(exponent).retrieve()
}

/// 2^exponent mod p.
pub(crate) fn pow_g(exponent: &Int) -> Int {
    pow(&G, exponent)
}

/// a * b mod p, for a and b below p.
pub(crate) fn mul(a: &Int, b: &Int) -> Int {
    let params = moduli().p;
    (MontyForm::new(a, params) * MontyForm::new(b, params)).retrieve()
}

/// a / b mod p, b in the group (so invertible): a * b^(p - 2).
pub(crate) fn div(a: &Int, b: &Int) -> Int {
    let params = moduli().p;
    let p_minus_2 = P.wrapping_sub(&Int::from_u8(2));
    (MontyForm::new(a, params) * MontyForm::new(b, params).pow(&p_minus_2)).retrieve()
}

/// `x` reduced mod q, in time independent of `x`.
pub(crate) fn mod_q(x: &Int) -> Int {
    x.rem(&NonZero::new(moduli().q_int).expect("q is not zero"))
}

/// r - x * c mod q, the D values of SMP's proofs ("the D values are
/// calculated modulo q"), constant time in all three.
pub(crate) fn zkp_d(r: &Int, x: &Int, c: &Int) -> Int {
    let params = moduli().q;
    let (r, x, c) = (Zeroizing::new(mod_q(r)), Zeroizing::new(mod_q(x)), Zeroizing::new(mod_q(c)));
    let xc = Zeroizing::new((MontyForm::new(&x, params) * MontyForm::new(&c, params)).retrieve());
    r.sub_mod(&xc, &moduli().q_int)
}

/// Whether 2 <= x <= p - 2, the spec's "legal value" of a D-H public key
/// and of every group element SMP receives. On public values only.
pub(crate) fn in_range(x: &Int) -> bool {
    let p_minus_2 = P.wrapping_sub(&Int::from_u8(2));
    x.cmp_vartime(&Int::ONE).is_gt() && x.cmp_vartime(&p_minus_2).is_le()
}

/// The big-endian magnitude of `bytes` (at most [`MAX_BYTES`] of them) as
/// an integer; `None` when longer.
pub(crate) fn from_be(bytes: &[u8]) -> Option<Int> {
    uint_from_be(bytes)
}

/// `x` as an MPI: four bytes of length, then the minimum-length magnitude.
pub(crate) fn to_mpi(x: &Int) -> Vec<u8> {
    let bytes = Zeroizing::new(uint_to_be(x));
    mpi::encode(&bytes)
}

/// An MPI that is exactly `bytes` (length included) and a group element
/// (2 <= x <= p - 2), or `None`.
pub(crate) fn element_from_mpi(bytes: &[u8]) -> Option<Int> {
    let mut rest = bytes;
    let magnitude = mpi::read(&mut rest, MAX_BYTES)?;
    if !rest.is_empty() {
        return None;
    }
    from_be(magnitude).filter(in_range)
}

/// A random exponent of `bits` bits (the top ones zero), from the
/// operating system's generator.
pub(crate) fn random_exponent(bits: usize) -> Result<Int, Error> {
    let mut buf = Zeroizing::new(vec![0u8; bits.div_ceil(8)]);
    tacky_crypto::random::fill(&mut buf)?;
    let extra = buf.len() * 8 - bits;
    if let Some(first) = buf.first_mut() {
        *first &= 0xffu8 >> extra;
    }
    Ok(from_be(&buf).expect("a random exponent fits the group's width"))
}

/// `bytes` as a big-endian integer of any width, `None` when it does not fit.
pub(crate) fn uint_from_be<const L: usize>(bytes: &[u8]) -> Option<Uint<L>> {
    let width = Uint::<L>::BYTES;
    if bytes.len() > width {
        return None;
    }
    let mut buf = Zeroizing::new(vec![0u8; width]);
    buf.get_mut(width - bytes.len()..)?.copy_from_slice(bytes);
    Some(Uint::<L>::from_be_slice(&buf))
}

/// The minimum-length big-endian magnitude of `x` (empty for zero).
pub(crate) fn uint_to_be<const L: usize>(x: &Uint<L>) -> Vec<u8> {
    let mut out = Vec::with_capacity(Uint::<L>::BYTES);
    for word in x.as_words().iter().rev() {
        out.extend_from_slice(&Word::to_be_bytes(*word));
    }
    let skip = out.iter().take_while(|&&b| b == 0).count();
    out.drain(..skip);
    out
}

/// `x` as exactly `n` big-endian bytes (n at least its length).
pub(crate) fn uint_to_be_padded<const L: usize>(x: &Uint<L>, n: usize) -> Vec<u8> {
    let bytes = Zeroizing::new(uint_to_be(x));
    let mut out = vec![0u8; n.saturating_sub(bytes.len())];
    out.extend_from_slice(&bytes);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn q_is_half_of_p_minus_one_and_two_has_order_q() {
        let q = q();
        assert_eq!(q.shl_vartime(1).wrapping_add(&Int::ONE), P);
        assert_eq!(pow_g(&q), Int::ONE, "2 is a quadratic residue: 2^q = 1");
        assert_ne!(pow_g(&Int::from_u8(2)), Int::ONE);
    }

    #[test]
    fn arithmetic_agrees_with_small_cases() {
        assert_eq!(pow_g(&Int::from_u8(10)), Int::from_u16(1024));
        assert_eq!(mul(&Int::from_u8(6), &Int::from_u8(7)), Int::from_u8(42));
        assert_eq!(div(&Int::from_u8(42), &Int::from_u8(7)), Int::from_u8(6));
        let a = pow_g(&Int::from_u16(12345));
        let b = pow_g(&Int::from_u16(999));
        assert_eq!(div(&mul(&a, &b), &b), a);
        // (p - 1) * (p - 1) = 1 mod p
        let m1 = P.wrapping_sub(&Int::ONE);
        assert_eq!(mul(&m1, &m1), Int::ONE);
    }

    #[test]
    fn zkp_d_reduces_mod_q() {
        let q = q();
        // r - x c with small values
        assert_eq!(zkp_d(&Int::from_u8(10), &Int::from_u8(2), &Int::from_u8(3)), Int::from_u8(4));
        // wraps below zero
        assert_eq!(zkp_d(&Int::from_u8(1), &Int::from_u8(1), &Int::from_u8(2)), q.wrapping_sub(&Int::ONE));
        // inputs at or above q are reduced first
        assert_eq!(zkp_d(&q.wrapping_add(&Int::from_u8(5)), &q, &Int::from_u8(9)), Int::from_u8(5));
        // and the identity the proofs rest on: g^D * (g^x)^c = g^r
        let (r, x, c) = (Int::from_u64(0xdead_beef), Int::from_u64(0x1234_5678_9abc), Int::from_u64(77));
        let d = zkp_d(&r, &x, &c);
        assert_eq!(mul(&pow_g(&d), &pow(&pow_g(&x), &c)), pow_g(&r));
    }

    #[test]
    fn range_is_two_to_p_minus_two() {
        assert!(!in_range(&Int::ZERO));
        assert!(!in_range(&Int::ONE));
        assert!(in_range(&Int::from_u8(2)));
        assert!(in_range(&P.wrapping_sub(&Int::from_u8(2))));
        assert!(!in_range(&P.wrapping_sub(&Int::ONE)));
        assert!(!in_range(&P));
    }

    #[test]
    fn mpis_round_trip_with_the_minimum_length() {
        assert_eq!(to_mpi(&Int::ZERO), vec![0, 0, 0, 0]);
        assert_eq!(to_mpi(&Int::from_u16(0x0102)), vec![0, 0, 0, 2, 1, 2]);
        let x = pow_g(&Int::from_u16(4242));
        assert_eq!(element_from_mpi(&to_mpi(&x)), Some(x));
        assert_eq!(element_from_mpi(&to_mpi(&Int::ONE)), None, "1 is not a legal value");
        let mut long = to_mpi(&x);
        long.push(0);
        assert_eq!(element_from_mpi(&long), None, "trailing bytes");
        assert_eq!(element_from_mpi(&[0, 0, 0, 2, 0, 5]), None, "a leading zero byte");
        let p_mpi = to_mpi(&P);
        assert_eq!(element_from_mpi(&p_mpi), None, "p itself");
        let mut too_long = vec![0, 0, 0, 193, 1];
        too_long.extend(vec![0u8; 192]);
        assert_eq!(element_from_mpi(&too_long), None, "longer than p");
    }

    #[test]
    fn random_exponents_have_their_width() {
        for bits in [1usize, 7, 8, 320, 1536] {
            let x = random_exponent(bits).unwrap();
            assert!(x.bits_vartime() as usize <= bits, "{bits}");
        }
        assert_ne!(random_exponent(320).unwrap(), random_exponent(320).unwrap());
    }

    #[test]
    fn padded_and_minimal_encodings() {
        assert_eq!(uint_to_be_padded(&Int::from_u8(5), 3), vec![0, 0, 5]);
        assert_eq!(uint_to_be(&Int::ZERO), Vec::<u8>::new());
        assert_eq!(uint_from_be::<{ Int::LIMBS }>(&[0u8; 193]), None);
        assert_eq!(uint_from_be::<{ Int::LIMBS }>(&[]), Some(Int::ZERO));
    }
}
