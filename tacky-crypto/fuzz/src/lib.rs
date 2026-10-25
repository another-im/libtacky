//! tacky-crypto's fuzz target: the C ABI as a host calls it with what a
//! peer sent (an OMEMO 0.3 or XEP-0454 file's AES-GCM envelope, a CBC
//! payload with its padding, a peer's public key), with every length and
//! every output capacity the input's to choose. tools/fuzz/shim.c names
//! `tacky_fuzz_crypto_ffi` as LLVMFuzzerTestOneInput. A panic, an
//! overflow or a failed assertion is a finding; an error code is the
//! function doing its job.

use tacky_crypto::ffi::{
    tacky_crypto_aes_decrypt, tacky_crypto_aes_encrypt, tacky_crypto_aes_gcm_open, tacky_crypto_aes_gcm_seal,
    tacky_crypto_ed25519_to_x25519, tacky_crypto_x25519,
};

fn input<'a>(data: *const u8, len: usize) -> &'a [u8] {
    if data.is_null() || len == 0 {
        &[]
    } else {
        // SAFETY: libFuzzer hands a buffer of `len` bytes that outlives the call.
        unsafe { std::slice::from_raw_parts(data, len) }
    }
}

/// Take `n` bytes off the front, or what is left.
fn take<'a>(rest: &mut &'a [u8], n: usize) -> &'a [u8] {
    let n = n.min(rest.len());
    let (head, tail) = rest.split_at(n);
    *rest = tail;
    head
}

fn byte(rest: &mut &[u8]) -> u8 {
    take(rest, 1).first().copied().unwrap_or(0)
}

/// `[op] [key length] [nonce length] [aad length] [out capacity: u16]
/// key nonce aad data`: each piece in a buffer of exactly its own size, so a
/// read past one is the sanitizer's to see.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_crypto_ffi(data: *const u8, len: usize) -> i32 {
    let mut rest = input(data, len);
    let op = byte(&mut rest);
    let key_len = usize::from(byte(&mut rest) % 40);
    let nonce_len = usize::from(byte(&mut rest) % 20);
    let aad_len = usize::from(byte(&mut rest));
    let cap = usize::from(u16::from_le_bytes([byte(&mut rest), byte(&mut rest)]));
    let key = take(&mut rest, key_len).to_vec();
    let nonce = take(&mut rest, nonce_len).to_vec();
    let aad = take(&mut rest, aad_len).to_vec();
    let body = rest.to_vec();
    let mut iv = [0u8; 16];
    iv[..nonce.len().min(16)].copy_from_slice(&nonce[..nonce.len().min(16)]);
    let mut out = vec![0xa5u8; cap];
    let mut out_len = usize::MAX;
    let mode = i32::from(op >> 3) % 4;
    // SAFETY: every pointer is to a live buffer of the length passed with it.
    let rc = unsafe {
        match op & 7 {
            0 => tacky_crypto_aes_decrypt(mode, key.as_ptr(), key.len(), iv.as_ptr(), body.as_ptr(), body.len(), out.as_mut_ptr(), out.len(), &mut out_len),
            1 => tacky_crypto_aes_encrypt(mode, key.as_ptr(), key.len(), iv.as_ptr(), body.as_ptr(), body.len(), out.as_mut_ptr(), out.len(), &mut out_len),
            2 => tacky_crypto_aes_gcm_open(key.as_ptr(), key.len(), nonce.as_ptr(), nonce.len(), aad.as_ptr(), aad.len(), body.as_ptr(), body.len(), out.as_mut_ptr(), out.len(), &mut out_len),
            3 => tacky_crypto_aes_gcm_seal(key.as_ptr(), key.len(), nonce.as_ptr(), nonce.len(), aad.as_ptr(), aad.len(), body.as_ptr(), body.len(), out.as_mut_ptr(), out.len(), &mut out_len),
            4 => {
                let mut point = [0u8; 32];
                point[..body.len().min(32)].copy_from_slice(&body[..body.len().min(32)]);
                let mut x = [0u8; 32];
                tacky_crypto_ed25519_to_x25519(point.as_ptr(), x.as_mut_ptr())
            }
            _ => {
                let mut secret = [0u8; 32];
                secret[..key.len().min(32)].copy_from_slice(&key[..key.len().min(32)]);
                let mut public = [0u8; 32];
                public[..body.len().min(32)].copy_from_slice(&body[..body.len().min(32)]);
                let mut shared = [0u8; 32];
                tacky_crypto_x25519(secret.as_ptr(), public.as_ptr(), shared.as_mut_ptr())
            }
        }
    };
    if rc == 0 && op & 7 < 4 {
        assert!(out_len <= cap, "out_len {out_len} past the capacity {cap}");
    }
    // A decrypt that succeeds undoes the encrypt of what it returned.
    if rc == 0 && op & 7 == 0 {
        let plain = out[..out_len].to_vec();
        let mut again = vec![0u8; plain.len() + 32];
        let mut again_len = 0usize;
        // SAFETY: as above.
        let rc2 = unsafe {
            tacky_crypto_aes_encrypt(mode, key.as_ptr(), key.len(), iv.as_ptr(), plain.as_ptr(), plain.len(), again.as_mut_ptr(), again.len(), &mut again_len)
        };
        assert_eq!(rc2, 0, "re-encrypting a decrypt failed");
        assert_eq!(&again[..again_len], &body[..], "decrypt then encrypt is not the identity");
    }
    0
}

/// OTR's parsers of what a peer sends, through the C ABI: `[op] data`.
///
/// - 0: a D-H public key (`tacky_otr_dh_check`, `_dh_agree`, `_keys_new`)
/// - 1: a PUBKEY and a signature (`[pubkey length: u16] pubkey m(32) sig`)
///   to `tacky_otr_dsa_verify` and `tacky_otr_fingerprint`
/// - 2: an AKE MAC to `tacky_otr_dh_verify` (`[which] mac data`)
/// - 3 to 6: an SMP payload as message 1, 2, 3 or 4 of a run brought to
///   the step that reads it
/// - 7: a commitment opened (`tacky_otr_open_commit`: `r(16) hash(32) encrypted`)
///
/// A panic, an overflow or a failed assertion is a finding; every
/// rejection is an error code.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_crypto_otr(data: *const u8, len: usize) -> i32 {
    use std::ptr::{null_mut};
    use tacky_crypto::otr::ffi::*;
    let mut rest = input(data, len);
    let op = byte(&mut rest) % 8;
    let body = rest.to_vec();
    let fp = [3u8; 20];
    let ssid = [4u8; 8];
    let mut out = vec![0u8; TACKY_OTR_SMP_MAX];
    let mut out_len = 0usize;
    let mut flag = -1;
    // SAFETY: every pointer is to a live buffer of the length passed with it,
    // and every object is made, used once and freed here.
    unsafe {
        let mut dh = null_mut();
        assert_eq!(tacky_otr_dh_new(&mut dh), 0);
        match op {
            0 => {
                let ok = tacky_otr_dh_check(body.as_ptr(), body.len());
                let mut ssid = [0u8; 8];
                assert_eq!(tacky_otr_dh_agree(dh, body.as_ptr(), body.len(), ssid.as_mut_ptr()), ok);
                let mut keys = null_mut();
                assert_eq!(tacky_otr_keys_new(dh, body.as_ptr(), body.len(), &mut keys), ok);
                tacky_otr_keys_free(keys);
            }
            1 => {
                let mut r = &body[..];
                let n = usize::from(u16::from_be_bytes([byte(&mut r), byte(&mut r)]));
                let public = take(&mut r, n).to_vec();
                let mut m = [0u8; 32];
                let mt = take(&mut r, 32);
                m[..mt.len()].copy_from_slice(mt);
                let sig = r.to_vec();
                let rc = tacky_otr_dsa_verify(public.as_ptr(), public.len(), m.as_ptr(), sig.as_ptr(), sig.len(), &mut flag);
                assert!(rc != 0 || flag == 0 || flag == 1);
                let mut fpo = [0u8; 20];
                tacky_otr_fingerprint(public.as_ptr(), public.len(), fpo.as_mut_ptr());
            }
            2 => {
                let mut r = &body[..];
                let which = i32::from(byte(&mut r) % 6);
                let mac = take(&mut r, 32).to_vec();
                let mine = {
                    let mut o = vec![0u8; TACKY_OTR_MPI_MAX];
                    let mut l = 0;
                    tacky_otr_dh_public(dh, o.as_mut_ptr(), o.len(), &mut l);
                    o.truncate(l);
                    o
                };
                let mut ssid = [0u8; 8];
                assert_eq!(tacky_otr_dh_agree(dh, mine.as_ptr(), mine.len(), ssid.as_mut_ptr()), 0);
                tacky_otr_dh_verify(dh, which, r.as_ptr(), r.len(), mac.as_ptr(), mac.len(), &mut flag);
            }
            7 => {
                let mut r = &body[..];
                let mut key = [0u8; 16];
                let k = take(&mut r, 16);
                key[..k.len()].copy_from_slice(k);
                let mut hash = [0u8; 32];
                let h = take(&mut r, 32);
                hash[..h.len()].copy_from_slice(h);
                let rc = tacky_otr_open_commit(key.as_ptr(), r.as_ptr(), r.len(), hash.as_ptr(), out.as_mut_ptr(), out.len(), &mut out_len);
                assert!(rc != 0 || out_len == r.len());
            }
            _ => {
                let (mut a, mut b) = (null_mut(), null_mut());
                assert_eq!(tacky_otr_smp_new(&mut a), 0);
                assert_eq!(tacky_otr_smp_new(&mut b), 0);
                let s = b"s";
                if op == 3 {
                    tacky_otr_smp_step2a(b, body.as_ptr(), body.len());
                } else {
                    assert_eq!(tacky_otr_smp_step1(a, fp.as_ptr(), fp.as_ptr(), ssid.as_ptr(), s.as_ptr(), 1, out.as_mut_ptr(), out.len(), &mut out_len), 0);
                    if op == 4 {
                        tacky_otr_smp_step3(a, body.as_ptr(), body.len(), out.as_mut_ptr(), out.len(), &mut out_len);
                    } else {
                        let m1 = out[..out_len].to_vec();
                        assert_eq!(tacky_otr_smp_step2a(b, m1.as_ptr(), m1.len()), 0);
                        assert_eq!(tacky_otr_smp_step2b(b, fp.as_ptr(), fp.as_ptr(), ssid.as_ptr(), s.as_ptr(), 1, out.as_mut_ptr(), out.len(), &mut out_len), 0);
                        if op == 5 {
                            tacky_otr_smp_step4(b, body.as_ptr(), body.len(), out.as_mut_ptr(), out.len(), &mut out_len, &mut flag);
                        } else {
                            let m2 = out[..out_len].to_vec();
                            assert_eq!(tacky_otr_smp_step3(a, m2.as_ptr(), m2.len(), out.as_mut_ptr(), out.len(), &mut out_len), 0);
                            tacky_otr_smp_step5(a, body.as_ptr(), body.len(), &mut flag);
                        }
                    }
                }
                tacky_otr_smp_free(a);
                tacky_otr_smp_free(b);
            }
        }
        tacky_otr_dh_free(dh);
    }
    0
}

/// The key tests/mtproto/vectors.txt seals its messages under (gen.py's),
/// so the seeds tools/fuzz/seeds.py takes from there open here.
fn mtproto_key() -> &'static [u8] {
    static KEY: std::sync::OnceLock<Vec<u8>> = std::sync::OnceLock::new();
    KEY.get_or_init(|| {
        let line = include_str!("../../tests/mtproto/vectors.txt").lines().find(|l| l.starts_with("seal ")).expect("a seal vector");
        let hex = line.split(' ').find_map(|w| w.strip_prefix("key=")).expect("its key");
        (0..hex.len()).step_by(2).map(|i| u8::from_str_radix(&hex[i..i + 2], 16).expect("hex")).collect()
    })
}

/// MTProto 2.0's parsers and checks of what a peer or the server sends,
/// through the C ABI: `[op] data`.
///
/// - 0, 1: a message (`msg_key(16) ciphertext`) opened under the vectors' key as
///   the creator's (x 0) or the other side's (x 8); one that opens gives a
///   TL object no longer than its framing allows, and sealing that object
///   again opens to it once more
/// - 2: `[g] p(256) peer` to `tacky_mtproto_dh_check` (p and g, then the
///   peer) and the peer to `tacky_mtproto_dh_agree`, which must agree with
///   the check about it
/// - 3: AES-256-IGE fed in pieces whose lengths the input picks
///   (`[n] [len]*n data`): a piece of other than whole blocks is refused
///   and changes nothing, and decrypting what was encrypted, in the same
///   pieces, gives the data back
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_crypto_mtproto(data: *const u8, len: usize) -> i32 {
    use tacky_crypto::ffi::*;
    let mut rest = input(data, len);
    let op = byte(&mut rest) % 4;
    let key = mtproto_key();
    assert_eq!(key.len(), 256);
    // SAFETY: every pointer is to a live buffer of the length passed with it,
    // and every cipher is made, used and freed here.
    unsafe {
        match op {
            0 | 1 => {
                let x = if op == 0 { 0 } else { 8 };
                let mut mk = [0u8; 16];
                let m = take(&mut rest, 16);
                mk[..m.len()].copy_from_slice(m);
                let ct = rest.to_vec();
                let mut out = vec![0u8; ct.len()];
                let mut out_len = 0usize;
                let rc = tacky_mtproto_open(key.as_ptr(), x, mk.as_ptr(), ct.as_ptr(), ct.len(), out.as_mut_ptr(), out.len(), &mut out_len);
                if rc == 0 {
                    assert!(out_len + 4 + 12 <= ct.len(), "a TL object of {out_len} from {} bytes", ct.len());
                    let tl = out[..out_len].to_vec();
                    let mut sealed = vec![0u8; tl.len() + TACKY_MTPROTO_SEAL_OVERHEAD];
                    let mut sealed_len = 0usize;
                    assert_eq!(tacky_mtproto_seal(key.as_ptr(), x, tl.as_ptr(), tl.len(), sealed.as_mut_ptr(), sealed.len(), &mut sealed_len), 0);
                    let (m2, c2) = sealed[..sealed_len].split_at(16);
                    let mut again = vec![0u8; c2.len()];
                    let mut again_len = 0usize;
                    assert_eq!(tacky_mtproto_open(key.as_ptr(), x, m2.as_ptr(), c2.as_ptr(), c2.len(), again.as_mut_ptr(), again.len(), &mut again_len), 0);
                    assert_eq!(&again[..again_len], &tl[..], "seal then open is not the identity");
                } else {
                    assert!(rc == TACKY_CRYPTO_E_INVALID || rc == TACKY_CRYPTO_E_LENGTH, "open: {rc}");
                }
            }
            2 => {
                let g = i32::from(byte(&mut rest) % 10);
                let mut p = [0u8; 256];
                let pt = take(&mut rest, 256);
                p[..pt.len()].copy_from_slice(pt);
                let peer = rest.to_vec();
                let group = tacky_mtproto_dh_check(p.as_ptr(), g, std::ptr::null(), 0);
                let with_peer = tacky_mtproto_dh_check(p.as_ptr(), g, peer.as_ptr(), peer.len());
                assert!(group == 0 || with_peer == group, "a peer made a bad group good");
                let mut shared = [0u8; 256];
                let agreed = tacky_mtproto_dh_agree(p.as_ptr(), [3u8; 256].as_ptr(), peer.as_ptr(), peer.len(), shared.as_mut_ptr());
                if group == 0 {
                    assert_eq!(agreed, with_peer, "dh_agree and dh_check disagree about the peer");
                }
            }
            _ => {
                let n = usize::from(byte(&mut rest) % 8);
                let cuts: Vec<usize> = (0..n).map(|_| usize::from(byte(&mut rest))).collect();
                let plain = rest.to_vec();
                let (k, iv) = ([0x11u8; 32], [0x22u8; 32]);
                let (enc, dec) = (tacky_mtproto_ige_new(k.as_ptr(), iv.as_ptr(), 1), tacky_mtproto_ige_new(k.as_ptr(), iv.as_ptr(), 0));
                let mut ct = Vec::new();
                let mut at = 0;
                let mut pieces = Vec::new();
                for cut in cuts.into_iter().chain(std::iter::once(usize::MAX)) {
                    let piece = &plain[at..at + cut.min(plain.len() - at)];
                    let mut out = vec![0u8; piece.len()];
                    let rc = tacky_mtproto_ige_update(enc, piece.as_ptr(), piece.len(), out.as_mut_ptr());
                    if piece.len() % 16 == 0 {
                        assert_eq!(rc, 0);
                        ct.extend_from_slice(&out);
                        pieces.push(piece.len());
                        at += piece.len();
                    } else {
                        assert_eq!(rc, TACKY_CRYPTO_E_LENGTH);
                    }
                }
                let mut back = Vec::new();
                let mut from = 0;
                for piece in pieces {
                    let mut out = vec![0u8; piece];
                    assert_eq!(tacky_mtproto_ige_update(dec, ct[from..].as_ptr(), piece, out.as_mut_ptr()), 0);
                    back.extend_from_slice(&out);
                    from += piece;
                }
                assert_eq!(&back[..], &plain[..at], "IGE decrypt of encrypt is not the identity");
                tacky_mtproto_ige_free(enc);
                tacky_mtproto_ige_free(dec);
            }
        }
    }
    0
}
