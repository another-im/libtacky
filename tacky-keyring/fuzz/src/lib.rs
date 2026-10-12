//! tacky-keyring's fuzz targets: a keyring file someone else wrote, and the
//! sealed envelope under it. Each `tacky_fuzz_*` is one libFuzzer target
//! (fuzz.mk links it under tools/fuzz/shim.c). A panic, an overflow or a
//! failed assertion is a finding; an `Err` is the parser doing its job.

use std::path::PathBuf;
use std::sync::OnceLock;

use tacky_keyring::{Dek, Keyring, Secret};

fn input<'a>(data: *const u8, len: usize) -> &'a [u8] {
    if data.is_null() || len == 0 {
        &[]
    } else {
        // SAFETY: libFuzzer hands a buffer of `len` bytes that outlives the call.
        unsafe { std::slice::from_raw_parts(data, len) }
    }
}

/// The file the target writes each input to: one per process, so parallel
/// fuzzing jobs do not share it.
fn path() -> &'static PathBuf {
    static PATH: OnceLock<PathBuf> = OnceLock::new();
    PATH.get_or_init(|| std::env::temp_dir().join(format!("tacky-fuzz-keyring-{}.keys", std::process::id())))
}

/// Whether every Argon2 slot of the file is cheap enough to derive inside
/// one fuzzing step (a few KiB, one pass): the targets unwrap with typed
/// secrets only then. The bounds a file may ask for are Argon2Params's to
/// enforce, and up to 256 MiB is within them; that cost is not a finding.
fn cheap_kdf(bytes: &[u8]) -> bool {
    let Ok(v) = serde_json::from_slice::<serde_json::Value>(bytes) else { return true };
    let Some(slots) = v.get("slots").and_then(|s| s.as_object()) else { return true };
    slots.values().all(|slot| {
        let kdf = &slot["kdf"];
        let n = |k: &str| kdf.get(k).and_then(|x| x.as_u64());
        match (n("m_kib"), n("t"), n("p")) {
            (Some(m), Some(t), Some(p)) => m <= 64 && t <= 1 && p <= 1,
            _ => true,
        }
    })
}

/// A hostile keyring file: load it, ask it everything a locked store asks,
/// and unwrap it with each kind of secret. Whatever unwraps passes the
/// file's key check, and a keyring brought up to date (`unwrap_recording`)
/// reads back as the same keyring.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_keyring_file(data: *const u8, len: usize) -> i32 {
    let bytes = input(data, len);
    let path = path();
    if std::fs::write(path, bytes).is_err() {
        return 0;
    }
    let Ok(Some(mut ring)) = Keyring::load(path) else { return 0 };
    let slots = ring.slots();
    let _ = ring.hardware_slots();
    let _ = ring.autolock();
    let _ = ring.pending_rekey();
    for s in &slots {
        assert!(ring.has_slot(s));
    }
    let mut secrets = vec![Secret::key([0x42; 32]), Secret::key([0; 32])];
    if cheap_kdf(bytes) {
        secrets.push(Secret::passphrase("fuzz"));
        secrets.push(Secret::pin("1234"));
        secrets.push(Secret::pin_with_device("1234", [7; 32]));
    }
    for (i, secret) in secrets.iter().enumerate() {
        let Ok(dek) = ring.unwrap(secret) else { continue };
        let _ = ring.autolock_verified(&dek);
        // Recording re-wraps a dated typed slot at the full Argon2 cost
        // (64 MiB, three passes): by design, and a step that slow is no
        // fuzzing. The raw keys' slots record without a derivation.
        if i >= 2 {
            continue;
        }
        let again = ring.unwrap_recording(secret).expect("a secret that unwraps unwraps again");
        assert_eq!(again.as_bytes(), dek.as_bytes(), "unwrap_recording unwrapped another key");
        // What it wrote, if anything, is a keyring that still opens.
        let reread = Keyring::load(path).expect("a written keyring reads").expect("and is there");
        let third = reread.unwrap(secret).expect("a written keyring unwraps");
        assert_eq!(third.as_bytes(), dek.as_bytes(), "the rewritten keyring wraps another key");
    }
    let _ = std::fs::remove_file(path);
    0
}

/// The sealed envelope (`tacky_keyring_open`'s, the backup's): a wrong
/// tag, a short input or another nonce is an `Err`, never a panic, and
/// whatever opens was sealed. The first 32 bytes are the key, the next 24
/// the nonce, one byte the AAD's length, then the AAD and the sealed bytes.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_keyring_envelope(data: *const u8, len: usize) -> i32 {
    let bytes = input(data, len);
    let Some((key, rest)) = bytes.split_at_checked(32) else { return 0 };
    let Some((nonce, rest)) = rest.split_at_checked(tacky_keyring::NONCE_LEN) else { return 0 };
    let Some((&alen, rest)) = rest.split_first() else { return 0 };
    let Some((aad, sealed)) = rest.split_at_checked(usize::from(alen).min(rest.len())) else { return 0 };
    let key: [u8; 32] = key.try_into().unwrap();
    let nonce: [u8; tacky_keyring::NONCE_LEN] = nonce.try_into().unwrap();
    let _ = tacky_keyring::open(&key, &nonce, aad, sealed);
    // Sealing the input as plaintext opens to it.
    let s = tacky_keyring::seal(&key, &nonce, aad, sealed);
    let opened = tacky_keyring::open(&key, &nonce, aad, &s).expect("what was sealed opens");
    assert_eq!(opened.as_slice(), sealed);
    let _ = Dek::from_bytes(key);
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The seed corpus (fuzz/corpus/keyring_file): keyrings the library
    /// wrote, under a raw key, a passphrase and a device-bound PIN. Not a
    /// test: run by hand with `--ignored` and FUZZ_SEED_DIR set.
    #[test]
    #[ignore]
    fn seeds() {
        let dir = PathBuf::from(std::env::var("FUZZ_SEED_DIR").expect("FUZZ_SEED_DIR"));
        std::fs::create_dir_all(&dir).unwrap();
        let tmp = std::env::temp_dir().join(format!("tacky-fuzz-seed-{}.keys", std::process::id()));
        let _ = std::fs::remove_file(&tmp);
        let dek = Dek::from_bytes([0x11; 32]);
        let mut ring = Keyring::new(&tmp);
        ring.set_slot(&Secret::key([0x42; 32]), &dek).unwrap();
        std::fs::copy(&tmp, dir.join("key-only.json")).unwrap();
        ring.set_slot(&Secret::passphrase("fuzz"), &dek).unwrap();
        ring.set_autolock_vouched(300, &dek).unwrap();
        std::fs::copy(&tmp, dir.join("key-and-passphrase.json")).unwrap();
        ring.set_slot(&Secret::pin_with_device("1234", [7; 32]), &dek).unwrap();
        std::fs::copy(&tmp, dir.join("three-slots.json")).unwrap();
        ring.set_pending_rekey(true).unwrap();
        std::fs::copy(&tmp, dir.join("pending-rekey.json")).unwrap();
        let _ = std::fs::remove_file(&tmp);
    }
}
