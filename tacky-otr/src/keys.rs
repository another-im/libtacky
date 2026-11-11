//! The keys of one pairing of the data phase (the spec's "Computing AES
//! keys, MAC keys ..." for Data Messages): one of our key pairs with one of
//! the other side's public keys gives a sending and a receiving AES key
//! and MAC key, and the extra symmetric key, all kept here.

use zeroize::{Zeroize, Zeroizing};

use crate::Error;
use tacky_crypto::hash::{self, Hash};
use crate::ake::Dh;
use crate::group;

/// A pairing's keys; wiped when dropped.
pub struct SessionKeys {
    send_enc: [u8; 16],
    send_mac: [u8; 20],
    recv_enc: [u8; 16],
    recv_mac: [u8; 20],
    extra: [u8; 32],
}

impl std::fmt::Debug for SessionKeys {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SessionKeys").finish_non_exhaustive()
    }
}

impl Drop for SessionKeys {
    fn drop(&mut self) {
        self.send_enc.zeroize();
        self.send_mac.zeroize();
        self.recv_enc.zeroize();
        self.recv_mac.zeroize();
        self.extra.zeroize();
    }
}

fn sha1_of(prefix: u8, secbytes: &[u8]) -> Zeroizing<Vec<u8>> {
    let mut h = hash::Digest::new(Hash::Sha1);
    h.update(&[prefix]);
    h.update(secbytes);
    Zeroizing::new(h.finish())
}

fn fixed<const N: usize>(from: &[u8]) -> [u8; N] {
    let mut out = [0u8; N];
    out.copy_from_slice(from.get(..N).expect("a digest at least that long"));
    out
}

impl SessionKeys {
    /// The keys of `ours` with the other side's MPI(g^y), which must be
    /// exactly an MPI of a legal value ([`Error::Invalid`] otherwise). The
    /// end whose public key is numerically greater sends with 0x01 and
    /// receives with 0x02, the other the other way round.
    pub fn derive(ours: &Dh, their_mpi: &[u8]) -> Result<Self, Error> {
        let theirs = group::element_from_mpi(their_mpi).ok_or(Error::Invalid)?;
        let secbytes = Zeroizing::new(group::to_mpi(&Zeroizing::new(group::pow(&theirs, ours.private()))));
        let high = ours.public().cmp_vartime(&theirs).is_gt();
        let (send, recv) = if high { (0x01, 0x02) } else { (0x02, 0x01) };
        let send_enc: [u8; 16] = fixed(&sha1_of(send, &secbytes));
        let recv_enc: [u8; 16] = fixed(&sha1_of(recv, &secbytes));
        let mut extra = hash::Digest::new(Hash::Sha256);
        extra.update(&[0xff]);
        extra.update(&secbytes);
        Ok(Self {
            send_enc,
            send_mac: fixed(&Zeroizing::new(hash::digest(Hash::Sha1, &send_enc))),
            recv_enc,
            recv_mac: fixed(&Zeroizing::new(hash::digest(Hash::Sha1, &recv_enc))),
            extra: fixed(&Zeroizing::new(extra.finish())),
        })
    }

    fn iv(ctr: &[u8; 8]) -> [u8; 16] {
        let mut iv = [0u8; 16];
        iv[..8].copy_from_slice(ctr);
        iv
    }

    /// AES128-CTR under the sending key, the counter's eight bytes the top
    /// half of the IV.
    pub fn encrypt(&self, ctr: &[u8; 8], data: &[u8]) -> Result<Vec<u8>, Error> {
        tacky_crypto::aes::encrypt(tacky_crypto::aes::Mode::Ctr, &self.send_enc, &Self::iv(ctr), data)
    }

    /// The same under the receiving key.
    pub fn decrypt(&self, ctr: &[u8; 8], data: &[u8]) -> Result<Vec<u8>, Error> {
        tacky_crypto::aes::encrypt(tacky_crypto::aes::Mode::Ctr, &self.recv_enc, &Self::iv(ctr), data)
    }

    /// HMAC-SHA1 of `data` under the sending MAC key.
    pub fn mac(&self, data: &[u8]) -> [u8; 20] {
        fixed(&Zeroizing::new(hash::hmac(Hash::Sha1, &self.send_mac, data)))
    }

    /// Whether `mac` is HMAC-SHA1 of `data` under the receiving MAC key, in
    /// constant time.
    pub fn verify(&self, data: &[u8], mac: &[u8]) -> bool {
        let expect = Zeroizing::new(hash::hmac(Hash::Sha1, &self.recv_mac, data));
        tacky_crypto::ct_eq(&expect, mac)
    }

    /// The receiving MAC key, which "Revealing MAC Keys" publishes once the
    /// pairing is forgotten: no longer a secret by then.
    pub fn reveal(&self) -> [u8; 20] {
        self.recv_mac
    }

    /// The extra symmetric key (SHA256(0xff || secbytes)).
    pub fn extra(&self) -> [u8; 32] {
        self.extra
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ake::tests::fixed as dh;
    use crate::group::Int;

    #[test]
    fn the_two_ends_mirror_each_other() {
        let a = Dh::generate().unwrap();
        let b = Dh::generate().unwrap();
        let ka = SessionKeys::derive(&a, &b.public_mpi()).unwrap();
        let kb = SessionKeys::derive(&b, &a.public_mpi()).unwrap();
        let ctr = [0, 0, 0, 0, 0, 0, 0, 1];
        let ct = ka.encrypt(&ctr, b"hello").unwrap();
        assert_eq!(kb.decrypt(&ctr, &ct).unwrap(), b"hello");
        let ct2 = kb.encrypt(&ctr, b"back").unwrap();
        assert_eq!(ka.decrypt(&ctr, &ct2).unwrap(), b"back");
        assert_ne!(ka.encrypt(&ctr, b"hello").unwrap(), kb.encrypt(&ctr, b"hello").unwrap(), "two directions, two keys");
        let mac = ka.mac(b"msg");
        assert!(kb.verify(b"msg", &mac));
        assert!(!kb.verify(b"msG", &mac));
        assert!(!kb.verify(b"msg", &mac[..19]));
        assert_eq!(ka.reveal(), kb.mac_key_for_test());
        assert_eq!(ka.extra(), kb.extra());
        assert!(format!("{ka:?}").starts_with("SessionKeys"));
    }

    impl SessionKeys {
        fn mac_key_for_test(&self) -> [u8; 20] {
            self.send_mac
        }
    }

    /// Against the spec, computed from the hash primitives: the greater
    /// public key sends with 0x01.
    #[test]
    fn keys_follow_the_spec() {
        let a = dh(5);
        let b = dh(7);
        let k = SessionKeys::derive(&b, &a.public_mpi()).unwrap();
        let secbytes = group::to_mpi(&group::pow_g(&Int::from_u8(35)));
        let h1 = |p: u8| {
            let mut v = vec![p];
            v.extend_from_slice(&secbytes);
            hash::digest(Hash::Sha1, &v)
        };
        // 2^7 > 2^5: b is the high end.
        let send_enc = &h1(1)[..16];
        let ctr = [9u8; 8];
        let mut iv = [0u8; 16];
        iv[..8].copy_from_slice(&ctr);
        assert_eq!(k.encrypt(&ctr, b"abc").unwrap(), tacky_crypto::aes::encrypt(tacky_crypto::aes::Mode::Ctr, send_enc, &iv, b"abc").unwrap());
        let recv_enc = &h1(2)[..16];
        assert_eq!(k.decrypt(&ctr, b"abc").unwrap(), tacky_crypto::aes::encrypt(tacky_crypto::aes::Mode::Ctr, recv_enc, &iv, b"abc").unwrap());
        let send_mac = hash::digest(Hash::Sha1, send_enc);
        assert_eq!(k.mac(b"m").to_vec(), hash::hmac(Hash::Sha1, &send_mac, b"m"));
        assert_eq!(k.reveal().to_vec(), hash::digest(Hash::Sha1, recv_enc));
        let mut e = vec![0xff];
        e.extend_from_slice(&secbytes);
        assert_eq!(k.extra().to_vec(), hash::digest(Hash::Sha256, &e));
    }

    #[test]
    fn an_illegal_public_key_derives_nothing() {
        let a = Dh::generate().unwrap();
        assert_eq!(SessionKeys::derive(&a, &group::to_mpi(&Int::ONE)).err(), Some(Error::Invalid));
        assert_eq!(SessionKeys::derive(&a, &[]).err(), Some(Error::Invalid));
    }
}
