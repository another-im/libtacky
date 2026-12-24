//! tacky-openpgp's fuzz target (fuzz.mk, `make fuzz-openpgp`): what a peer
//! sends, through the C ABI. tools/fuzz/shim.c names `tacky_fuzz_openpgp` as
//! LLVMFuzzerTestOneInput. A panic, an overflow or a failed assertion is a
//! finding; an error code is the function doing its job.
//!
//! `[op] data`: 0 a public key (minimal, info, and encrypted to when it
//! reads), 1 a message to a fixed key, 2 a passphrase message, 3 armor.

use std::ptr::{null, null_mut};
use std::sync::OnceLock;

use tacky_openpgp::ffi::*;

fn keys() -> &'static (Vec<u8>, Vec<u8>) {
    static KEYS: OnceLock<(Vec<u8>, Vec<u8>)> = OnceLock::new();
    KEYS.get_or_init(|| {
        let k = tacky_openpgp::keygen("", "a@b").expect("a key");
        (k.secret.to_vec(), k.public)
    })
}

/// The target: see the module's header.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_openpgp(data: *const u8, len: usize) -> i32 {
    if data.is_null() || len == 0 {
        return 0;
    }
    // SAFETY: libFuzzer hands a buffer of `len` bytes that outlives the call.
    let input = unsafe { std::slice::from_raw_parts(data, len) };
    let (op, body) = (input[0] % 4, &input[1..]);
    let (secret, public) = keys();
    let mut r = null_mut();
    // SAFETY: every pointer is to a live buffer of the length passed with it,
    // and every result is freed once.
    unsafe {
        match op {
            0 => {
                if tacky_openpgp_minimal(body.as_ptr(), body.len(), &mut r) == 0 {
                    let mut n = 0;
                    let p = tacky_openpgp_data(r, &mut n);
                    let mut again = null_mut();
                    assert_eq!(tacky_openpgp_minimal(p, n, &mut again), 0, "a minimal key does not read");
                    tacky_openpgp_free(again);
                    let (to, lens) = ([p], [n]);
                    let mut m = null_mut();
                    tacky_openpgp_encrypt(b"x".as_ptr(), 1, to.as_ptr(), lens.as_ptr(), 1, null(), 0, null(), 0, 0, &mut m);
                    tacky_openpgp_free(m);
                }
                let mut i = null_mut();
                tacky_openpgp_info(body.as_ptr(), body.len(), &mut i);
                tacky_openpgp_info_free(i);
            }
            1 => {
                let (to, lens) = ([public.as_ptr()], [public.len()]);
                tacky_openpgp_decrypt(body.as_ptr(), body.len(), secret.as_ptr(), secret.len(), null(), 0,
                                      to.as_ptr(), lens.as_ptr(), 1, 1 << 20, &mut r);
            }
            2 => {
                tacky_openpgp_symmetric_decrypt(body.as_ptr(), body.len(), b"pw".as_ptr(), 2, null(), null(), 0, 1 << 20, &mut r);
            }
            _ => {
                tacky_openpgp_dearmor(body.as_ptr(), body.len(), &mut r);
            }
        }
        tacky_openpgp_free(r);
    }
    0
}
