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
