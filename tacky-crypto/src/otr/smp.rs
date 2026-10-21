//! The Socialist Millionaires' Protocol as OTR version 3 runs it (the
//! spec's "Socialist Millionaires' Protocol (SMP)"): the group math of its
//! four messages, with every secret exponent, the hashed secret and the
//! values derived from them kept here. The caller hands in and takes out
//! the TLVs' payloads (INT count, then MPIs: public values only) and keeps
//! the state machine; this object refuses a step out of its order all the
//! same.
//!
//! Alice (who starts) runs [`Smp::step1`], [`Smp::step3`] and
//! [`Smp::step5`]; Bob [`Smp::step2a`] (her message 1 verified),
//! [`Smp::step2b`] (his secret given), then [`Smp::step4`]. Every proof
//! that comes in is checked and every group element range-checked; a
//! failure is [`Error::Invalid`] and leaves the object done, as the spec
//! sends a type 6 TLV and starts over.

use zeroize::{Zeroize, Zeroizing};

use crate::Error;
use crate::hash::{self, Hash};
use crate::otr::group::{self, Int, MAX_BYTES};
use crate::otr::mpi;

/// The random exponents' length: the group's.
pub const EXPONENT_BITS: usize = 1536;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Step {
    /// Nothing sent or received.
    Idle,
    /// Alice: message 1 sent.
    Expect2,
    /// Bob: message 1 verified, the user's secret wanted.
    AwaitSecret,
    /// Bob: message 2 sent.
    Expect3,
    /// Alice: message 3 sent.
    Expect4,
    /// A verdict was reached or a step failed.
    Done,
}

/// One run of SMP; wiped when dropped.
pub struct Smp {
    step: Step,
    /// x (Alice) or y (Bob): the hashed secret.
    secret: Int,
    /// a2 / b2 and a3 / b3.
    e2: Int,
    e3: Int,
    /// The other side's g2 and g3 halves (g2a, g3a for Bob; g2b, g3b for Alice).
    g2o: Int,
    g3o: Int,
    /// The shared g2 and g3.
    g2: Int,
    g3: Int,
    /// Bob's own Pb and Qb.
    pb: Int,
    qb: Int,
    /// Alice's Pa / Pb and Qa / Qb.
    pab: Int,
    qab: Int,
}

impl std::fmt::Debug for Smp {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Smp").field("step", &self.step).finish_non_exhaustive()
    }
}

impl Zeroize for Smp {
    fn zeroize(&mut self) {
        for v in [
            &mut self.secret,
            &mut self.e2,
            &mut self.e3,
            &mut self.g2o,
            &mut self.g3o,
            &mut self.g2,
            &mut self.g3,
            &mut self.pb,
            &mut self.qb,
            &mut self.pab,
            &mut self.qab,
        ] {
            v.zeroize();
        }
    }
}

impl Drop for Smp {
    fn drop(&mut self) {
        self.zeroize();
    }
}

impl Default for Smp {
    fn default() -> Self {
        Self::new()
    }
}

/// Where the random exponents come from: the operating system's generator,
/// or a test's fixed list.
type Rand<'a> = &'a mut dyn FnMut() -> Result<Int, Error>;

fn os_random() -> Result<Int, Error> {
    group::random_exponent(EXPONENT_BITS)
}

/// SHA256(version || MPI(a) [|| MPI(b)]) as an integer: the spec's hash
/// function h, its first byte the step's version number.
fn h(version: u8, a: &Int, b: Option<&Int>) -> Int {
    let mut d = hash::Digest::new(Hash::Sha256);
    d.update(&[version]);
    d.update(&group::to_mpi(a));
    if let Some(b) = b {
        d.update(&group::to_mpi(b));
    }
    group::from_be(&d.finish()).expect("32 bytes fit")
}

/// The hashed secret: SHA256(0x01 || initiator's fingerprint || responder's
/// fingerprint || secure session id || the user's secret).
fn secret_of(initiator: &[u8; 20], responder: &[u8; 20], ssid: &[u8; 8], user: &[u8]) -> Int {
    let mut d = hash::Digest::new(Hash::Sha256);
    d.update(&[0x01]);
    d.update(initiator);
    d.update(responder);
    d.update(ssid);
    d.update(user);
    let out = Zeroizing::new(d.finish());
    group::from_be(&out).expect("32 bytes fit")
}

/// The payload: INT count, then the MPIs.
fn build(values: &[&Int]) -> Vec<u8> {
    let mut out = u32::try_from(values.len()).expect("at most 11").to_be_bytes().to_vec();
    for v in values {
        out.extend(group::to_mpi(v));
    }
    out
}

/// A payload of exactly `n` MPIs of at most 1536 bits each.
fn parse(payload: &[u8], n: usize) -> Result<Vec<Int>, Error> {
    let mut rest = payload;
    if mpi::read_u32(&mut rest).and_then(|c| usize::try_from(c).ok()) != Some(n) {
        return Err(Error::Invalid);
    }
    let mut out = Vec::with_capacity(n);
    for _ in 0..n {
        let magnitude = mpi::read(&mut rest, MAX_BYTES).ok_or(Error::Invalid)?;
        out.push(group::from_be(magnitude).ok_or(Error::Invalid)?);
    }
    if !rest.is_empty() {
        return Err(Error::Invalid);
    }
    Ok(out)
}

fn ranged(values: &[&Int]) -> Result<(), Error> {
    if values.iter().all(|v| group::in_range(v)) { Ok(()) } else { Err(Error::Invalid) }
}

/// a^x * b^y mod p.
fn pow2(a: &Int, x: &Int, b: &Int, y: &Int) -> Int {
    group::mul(&group::pow(a, x), &group::pow(b, y))
}

fn expect(c: &Int, computed: &Int) -> Result<(), Error> {
    if c == computed { Ok(()) } else { Err(Error::Invalid) }
}

impl Smp {
    /// A run that has not begun.
    pub fn new() -> Self {
        Self {
            step: Step::Idle,
            secret: Int::ZERO,
            e2: Int::ZERO,
            e3: Int::ZERO,
            g2o: Int::ZERO,
            g3o: Int::ZERO,
            g2: Int::ZERO,
            g3: Int::ZERO,
            pb: Int::ZERO,
            qb: Int::ZERO,
            pab: Int::ZERO,
            qab: Int::ZERO,
        }
    }

    fn require(&self, step: Step) -> Result<(), Error> {
        if self.step == step { Ok(()) } else { Err(Error::Invalid) }
    }

    /// The outcome of a step: on any failure the run is over.
    fn settle<T>(&mut self, result: Result<T, Error>) -> Result<T, Error> {
        if result.is_err() {
            self.zeroize();
            self.step = Step::Done;
        }
        result
    }

    /// Alice: message 1 (TLV 2, or 7 with the question before it, which is
    /// the caller's to prepend). `ours` and `theirs` are the two long-term
    /// fingerprints, `ssid` the session's id, `secret` the user's.
    pub fn step1(&mut self, ours: &[u8; 20], theirs: &[u8; 20], ssid: &[u8; 8], secret: &[u8]) -> Result<Vec<u8>, Error> {
        self.step1_with(ours, theirs, ssid, secret, &mut os_random)
    }

    fn step1_with(&mut self, ours: &[u8; 20], theirs: &[u8; 20], ssid: &[u8; 8], secret: &[u8], rand: Rand<'_>) -> Result<Vec<u8>, Error> {
        self.require(Step::Idle)?;
        let r = (|| {
            let a2 = Zeroizing::new(rand()?);
            let a3 = Zeroizing::new(rand()?);
            let r2 = Zeroizing::new(rand()?);
            let r3 = Zeroizing::new(rand()?);
            let g2a = group::pow_g(&a2);
            let g3a = group::pow_g(&a3);
            let c2 = h(1, &group::pow_g(&r2), None);
            let d2 = group::zkp_d(&r2, &a2, &c2);
            let c3 = h(2, &group::pow_g(&r3), None);
            let d3 = group::zkp_d(&r3, &a3, &c3);
            self.secret = secret_of(ours, theirs, ssid, secret);
            self.e2 = *a2;
            self.e3 = *a3;
            self.step = Step::Expect2;
            Ok(build(&[&g2a, &c2, &d2, &g3a, &c3, &d3]))
        })();
        self.settle(r)
    }

    /// Bob: Alice's message 1 (its payload, the question already taken
    /// off a TLV 7), its two proofs checked; the user's secret is wanted next.
    pub fn step2a(&mut self, payload: &[u8]) -> Result<(), Error> {
        self.require(Step::Idle)?;
        let r = (|| {
            let v = parse(payload, 6)?;
            let [g2a, c2, d2, g3a, c3, d3] = v.as_slice() else { unreachable!("six values") };
            ranged(&[g2a, g3a])?;
            expect(c2, &h(1, &pow2(&group::G, d2, g2a, c2), None))?;
            expect(c3, &h(2, &pow2(&group::G, d3, g3a, c3), None))?;
            self.g2o = *g2a;
            self.g3o = *g3a;
            self.step = Step::AwaitSecret;
            Ok(())
        })();
        self.settle(r)
    }

    /// Bob, with the user's secret: message 2 (TLV 3). `ours` and `theirs`
    /// as in [`Smp::step1`], from Bob's side: Alice's is the initiator's.
    pub fn step2b(&mut self, ours: &[u8; 20], theirs: &[u8; 20], ssid: &[u8; 8], secret: &[u8]) -> Result<Vec<u8>, Error> {
        self.step2b_with(ours, theirs, ssid, secret, &mut os_random)
    }

    fn step2b_with(&mut self, ours: &[u8; 20], theirs: &[u8; 20], ssid: &[u8; 8], secret: &[u8], rand: Rand<'_>) -> Result<Vec<u8>, Error> {
        self.require(Step::AwaitSecret)?;
        let r = (|| {
            let y = Zeroizing::new(secret_of(theirs, ours, ssid, secret));
            let b2 = Zeroizing::new(rand()?);
            let b3 = Zeroizing::new(rand()?);
            let r2 = Zeroizing::new(rand()?);
            let r3 = Zeroizing::new(rand()?);
            let r4 = Zeroizing::new(rand()?);
            let r5 = Zeroizing::new(rand()?);
            let r6 = Zeroizing::new(rand()?);
            let g2b = group::pow_g(&b2);
            let g3b = group::pow_g(&b3);
            let c2 = h(3, &group::pow_g(&r2), None);
            let d2 = group::zkp_d(&r2, &b2, &c2);
            let c3 = h(4, &group::pow_g(&r3), None);
            let d3 = group::zkp_d(&r3, &b3, &c3);
            let g2 = group::pow(&self.g2o, &b2);
            let g3 = group::pow(&self.g3o, &b3);
            let pb = group::pow(&g3, &r4);
            let qb = pow2(&group::G, &r4, &g2, &y);
            let cp = h(5, &group::pow(&g3, &r5), Some(&pow2(&group::G, &r5, &g2, &r6)));
            let d5 = group::zkp_d(&r5, &r4, &cp);
            let d6 = group::zkp_d(&r6, &y, &cp);
            self.secret = *y;
            self.g2 = g2;
            self.g3 = g3;
            self.e3 = *b3;
            self.pb = pb;
            self.qb = qb;
            self.step = Step::Expect3;
            Ok(build(&[&g2b, &c2, &d2, &g3b, &c3, &d3, &pb, &qb, &cp, &d5, &d6]))
        })();
        self.settle(r)
    }

    /// Alice: Bob's message 2, its proofs checked; message 3 (TLV 4).
    pub fn step3(&mut self, payload: &[u8]) -> Result<Vec<u8>, Error> {
        self.step3_with(payload, &mut os_random)
    }

    fn step3_with(&mut self, payload: &[u8], rand: Rand<'_>) -> Result<Vec<u8>, Error> {
        self.require(Step::Expect2)?;
        let r = (|| {
            let v = parse(payload, 11)?;
            let [g2b, c2, d2, g3b, c3, d3, pb, qb, cp, d5, d6] = v.as_slice() else { unreachable!("eleven values") };
            ranged(&[g2b, g3b, pb, qb])?;
            expect(c2, &h(3, &pow2(&group::G, d2, g2b, c2), None))?;
            expect(c3, &h(4, &pow2(&group::G, d3, g3b, c3), None))?;
            let g2 = group::pow(g2b, &self.e2);
            let g3 = group::pow(g3b, &self.e3);
            let u = group::mul(&pow2(&group::G, d5, &g2, d6), &group::pow(qb, cp));
            expect(cp, &h(5, &pow2(&g3, d5, pb, cp), Some(&u)))?;
            let r4 = Zeroizing::new(rand()?);
            let r5 = Zeroizing::new(rand()?);
            let r6 = Zeroizing::new(rand()?);
            let r7 = Zeroizing::new(rand()?);
            let pa = group::pow(&g3, &r4);
            let qa = pow2(&group::G, &r4, &g2, &self.secret);
            let cp = h(6, &group::pow(&g3, &r5), Some(&pow2(&group::G, &r5, &g2, &r6)));
            let d5 = group::zkp_d(&r5, &r4, &cp);
            let d6 = group::zkp_d(&r6, &self.secret, &cp);
            let qab = group::div(&qa, qb);
            let ra = group::pow(&qab, &self.e3);
            let cr = h(7, &group::pow_g(&r7), Some(&group::pow(&qab, &r7)));
            let d7 = group::zkp_d(&r7, &self.e3, &cr);
            self.g3o = *g3b;
            self.pab = group::div(&pa, pb);
            self.qab = qab;
            self.step = Step::Expect4;
            Ok(build(&[&pa, &qa, &cp, &d5, &d6, &ra, &cr, &d7]))
        })();
        self.settle(r)
    }

    /// Bob: Alice's message 3, its proofs checked; message 4 (TLV 5) and
    /// the verdict: whether the two secrets were equal.
    pub fn step4(&mut self, payload: &[u8]) -> Result<(Vec<u8>, bool), Error> {
        self.step4_with(payload, &mut os_random)
    }

    fn step4_with(&mut self, payload: &[u8], rand: Rand<'_>) -> Result<(Vec<u8>, bool), Error> {
        self.require(Step::Expect3)?;
        let r = (|| {
            let v = parse(payload, 8)?;
            let [pa, qa, cp, d5, d6, ra, cr, d7] = v.as_slice() else { unreachable!("eight values") };
            ranged(&[pa, qa, ra])?;
            let u = group::mul(&pow2(&group::G, d5, &self.g2, d6), &group::pow(qa, cp));
            expect(cp, &h(6, &pow2(&self.g3, d5, pa, cp), Some(&u)))?;
            let qab = group::div(qa, &self.qb);
            expect(cr, &h(7, &pow2(&group::G, d7, &self.g3o, cr), Some(&pow2(&qab, d7, ra, cr))))?;
            let r7 = Zeroizing::new(rand()?);
            let rb = group::pow(&qab, &self.e3);
            let cr = h(8, &group::pow_g(&r7), Some(&group::pow(&qab, &r7)));
            let d7 = group::zkp_d(&r7, &self.e3, &cr);
            let rab = group::pow(ra, &self.e3);
            let pab = group::div(pa, &self.pb);
            let matched = bool::from(subtle::ConstantTimeEq::ct_eq(&rab, &pab));
            Ok((build(&[&rb, &cr, &d7]), matched))
        })();
        let r = self.settle(r);
        self.zeroize();
        self.step = Step::Done;
        r
    }

    /// Alice: Bob's message 4, its proof checked; the verdict.
    pub fn step5(&mut self, payload: &[u8]) -> Result<bool, Error> {
        self.require(Step::Expect4)?;
        let r = (|| {
            let v = parse(payload, 3)?;
            let [rb, cr, d7] = v.as_slice() else { unreachable!("three values") };
            ranged(&[rb])?;
            expect(cr, &h(8, &pow2(&group::G, d7, &self.g3o, cr), Some(&pow2(&self.qab, d7, rb, cr))))?;
            let rab = group::pow(rb, &self.e3);
            Ok(bool::from(subtle::ConstantTimeEq::ct_eq(&rab, &self.pab)))
        })();
        let r = self.settle(r);
        self.zeroize();
        self.step = Step::Done;
        r
    }

    /// Whether the run reached a verdict or failed: a new run needs a new object.
    pub fn done(&self) -> bool {
        self.step == Step::Done
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const FA: [u8; 20] = [0xaa; 20];
    const FB: [u8; 20] = [0xbb; 20];
    const SSID: [u8; 8] = [1, 2, 3, 4, 5, 6, 7, 8];

    fn run(alice: &[u8], bob: &[u8]) -> (bool, bool) {
        let (mut a, mut b) = (Smp::new(), Smp::new());
        let m1 = a.step1(&FA, &FB, &SSID, alice).unwrap();
        b.step2a(&m1).unwrap();
        let m2 = b.step2b(&FB, &FA, &SSID, bob).unwrap();
        let m3 = a.step3(&m2).unwrap();
        let (m4, bob_says) = b.step4(&m3).unwrap();
        let alice_says = a.step5(&m4).unwrap();
        assert!(a.done() && b.done());
        (alice_says, bob_says)
    }

    #[test]
    fn equal_secrets_succeed_and_different_ones_fail() {
        assert_eq!(run(b"the same", b"the same"), (true, true));
        assert_eq!(run(b"one thing", b"another"), (false, false));
        assert_eq!(run(b"", b""), (true, true));
    }

    #[test]
    fn the_fingerprints_and_ssid_are_part_of_the_secret() {
        let (mut a, mut b) = (Smp::new(), Smp::new());
        let m1 = a.step1(&FA, &FB, &SSID, b"s").unwrap();
        b.step2a(&m1).unwrap();
        // Bob believes he talks to someone else: his initiator fingerprint differs.
        let m2 = b.step2b(&FB, &[0xcc; 20], &SSID, b"s").unwrap();
        let m3 = a.step3(&m2).unwrap();
        let (m4, bob_says) = b.step4(&m3).unwrap();
        assert!(!bob_says);
        assert!(!a.step5(&m4).unwrap());
    }

    /// Steps out of order are refused and change nothing.
    #[test]
    fn order_is_enforced() {
        let mut a = Smp::new();
        assert_eq!(a.step3(&[]).err(), Some(Error::Invalid));
        assert_eq!(a.step5(&[]).err(), Some(Error::Invalid));
        assert_eq!(a.step2b(&FA, &FB, &SSID, b"").err(), Some(Error::Invalid));
        let m1 = a.step1(&FA, &FB, &SSID, b"s").unwrap();
        assert_eq!(a.step1(&FA, &FB, &SSID, b"s").err(), Some(Error::Invalid));
        let mut b = Smp::new();
        assert_eq!(b.step4(&m1).err(), Some(Error::Invalid));
        assert!(!b.done(), "a step out of order changes nothing");
        let mut b = Smp::new();
        b.step2a(&m1).unwrap();
        assert_eq!(b.step2a(&m1).err(), Some(Error::Invalid));
        assert!(format!("{b:?}").contains("AwaitSecret"));
    }

    fn corrupt(payload: &[u8], at: usize) -> Vec<u8> {
        let mut v = payload.to_vec();
        v[at] ^= 1;
        v
    }

    /// A proof that does not verify, at every step, ends the run.
    #[test]
    fn bad_proofs_are_refused() {
        let (mut a, mut b) = (Smp::new(), Smp::new());
        let m1 = a.step1(&FA, &FB, &SSID, b"s").unwrap();
        let mut b2 = Smp::new();
        // flip a bit in the last MPI (D3)
        assert_eq!(b2.step2a(&corrupt(&m1, m1.len() - 1)).err(), Some(Error::Invalid));
        assert!(b2.done());
        b.step2a(&m1).unwrap();
        let m2 = b.step2b(&FB, &FA, &SSID, b"s").unwrap();
        let mut a2 = Smp::new();
        a2.step1(&FA, &FB, &SSID, b"s").unwrap();
        assert_eq!(a2.step3(&m2).err(), Some(Error::Invalid), "another run's message 2");
        assert_eq!(a.step3(&corrupt(&m2, m2.len() - 1)).err(), Some(Error::Invalid), "D6 flipped");
        assert!(a.done());
    }

    #[test]
    fn bad_proofs_in_messages_three_and_four_are_refused() {
        let (mut a, mut b) = (Smp::new(), Smp::new());
        let m1 = a.step1(&FA, &FB, &SSID, b"s").unwrap();
        b.step2a(&m1).unwrap();
        let m2 = b.step2b(&FB, &FA, &SSID, b"s").unwrap();
        let m3 = a.step3(&m2).unwrap();
        assert_eq!(b.step4(&corrupt(&m3, m3.len() - 1)).err(), Some(Error::Invalid), "D7 flipped");
        let (mut a, mut b) = (Smp::new(), Smp::new());
        let m1 = a.step1(&FA, &FB, &SSID, b"s").unwrap();
        b.step2a(&m1).unwrap();
        let m2 = b.step2b(&FB, &FA, &SSID, b"s").unwrap();
        let m3 = a.step3(&m2).unwrap();
        let (m4, _) = b.step4(&m3).unwrap();
        assert_eq!(a.step5(&corrupt(&m4, m4.len() - 1)).err(), Some(Error::Invalid));
        // the c of message 3's first proof
        let (mut a, mut b) = (Smp::new(), Smp::new());
        let m1 = a.step1(&FA, &FB, &SSID, b"s").unwrap();
        b.step2a(&m1).unwrap();
        let m2 = b.step2b(&FB, &FA, &SSID, b"s").unwrap();
        let m3 = a.step3(&m2).unwrap();
        let v = parse(&m3, 8).unwrap();
        let mut w: Vec<&Int> = v.iter().collect();
        let other = group::from_be(&[1]).unwrap();
        w[2] = &other;
        assert_eq!(b.step4(&build(&w)).err(), Some(Error::Invalid), "cP replaced");
    }

    #[test]
    fn payloads_of_the_wrong_shape_are_refused() {
        for payload in [vec![0, 0, 0, 5], vec![0, 0, 0], build(&[&Int::from_u8(2)])] {
            assert!(parse(&payload, 6).is_err(), "{payload:?}");
            assert_eq!(Smp::new().step2a(&payload).err(), Some(Error::Invalid));
        }
        assert!(parse(&build(&[&Int::from_u8(2)]), 1).is_ok());
        let mut trailing = build(&[&Int::ONE; 6]);
        trailing.push(0);
        assert!(parse(&trailing, 6).is_err());
        let mut long = vec![0, 0, 0, 1, 0, 0, 0, 193, 1];
        long.extend(vec![0u8; 192]);
        assert!(parse(&long, 1).is_err(), "past 1536 bits");
        let leading_zero = [0, 0, 0, 1, 0, 0, 0, 1, 0];
        assert!(parse(&leading_zero, 1).is_err());
        // Elements out of range: g2a = 1.
        assert_eq!(Smp::new().step2a(&build(&[&Int::ONE; 6])).err(), Some(Error::Invalid));
    }

    /// A fixed sequence of exponents, for the vectors.
    fn seq(start: u64) -> impl FnMut() -> Result<Int, Error> {
        let mut n = start;
        move || {
            n += 1;
            Ok(group::pow_g(&Int::from_u64(n)))
        }
    }

    fn sha(v: &[u8]) -> String {
        hash::digest(Hash::Sha256, v).iter().map(|b| format!("{b:02x}")).collect()
    }

    /// Known answers from an independent implementation over Python's
    /// integers (tests/otr/smp_kat.py prints them): the SHA-256 of each
    /// message's payload under fixed exponents (the n-th exponent is
    /// 2^n mod p, n counting from start + 1).
    #[test]
    fn known_answer_vectors() {
        let (mut a, mut b) = (Smp::new(), Smp::new());
        let mut ra = seq(100);
        let mut rb = seq(200);
        let m1 = a.step1_with(&FA, &FB, &SSID, b"secret", &mut ra).unwrap();
        b.step2a(&m1).unwrap();
        let m2 = b.step2b_with(&FB, &FA, &SSID, b"secret", &mut rb).unwrap();
        let m3 = a.step3_with(&m2, &mut ra).unwrap();
        let (m4, ok) = b.step4_with(&m3, &mut rb).unwrap();
        assert!(ok);
        assert!(a.step5(&m4).unwrap());
        let got = [sha(&m1), sha(&m2), sha(&m3), sha(&m4)];
        assert_eq!(got, KAT, "{got:#?}");
    }

    const KAT: [&str; 4] = [
        "f6544aa189b7837318e18a905f904ffb3fd17748a4d30944d1cd26f465b0c38f",
        "35e57aaf125f2bc720edca8bd0b728571480719ee328073c175aad969df390c3",
        "fe43fc0988c60818527ff6788ae8229aaf37e0b952a54297445ef8c93fbc1799",
        "4f3f68fea9cc6362ce77ab5a11734f4e50d159df0ee3867fc005213983e2462d",
    ];

    #[test]
    fn random_failure_ends_the_run() {
        let mut a = Smp::new();
        let mut fail = || Err(Error::Random);
        assert_eq!(a.step1_with(&FA, &FB, &SSID, b"", &mut fail).err(), Some(Error::Random));
        assert!(a.done());
        let _ = Smp::default();
    }
}
