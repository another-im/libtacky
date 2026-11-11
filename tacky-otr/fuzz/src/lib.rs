//! tacky-otr's fuzz target (fuzz.mk, `make fuzz-otr`): OTR's parsers of
//! what a peer sends, through the C ABI. tools/fuzz/shim.c names
//! `tacky_fuzz_otr` as LLVMFuzzerTestOneInput. A panic, an overflow or a
//! failed assertion is a finding; an error code is the function doing its
//! job. The target was tacky-crypto's `crypto_otr` until libtacky 1.3.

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
pub extern "C" fn tacky_fuzz_otr(data: *const u8, len: usize) -> i32 {
    use std::ptr::{null_mut};
    use tacky_otr::ffi::*;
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
