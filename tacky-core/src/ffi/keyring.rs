//! The keyring: a C ABI over `tacky-keyring` (its README.md).
//!
//! Stateless, no handle: every call that names a keyring file takes its
//! path, reads the file, does one thing and (for the writing calls) saves
//! it atomically. The store the file belongs to is the host's; what crosses
//! here is the DEK the host keys it with, and the primitives the sealed
//! XEP-0227 backup is written with.
//!
//! Typed, one function per method, in the conventions of the rest of
//! tacky-core's ABI: strings in as [`tacky_str_t`] (UTF-8, a pointer and a
//! length), bytes in as a pointer and a length (or a pointer to the fixed
//! length a key has), plain structs and caller-sized arrays out, and the
//! variable-length results (a sealed or an opened message) in a buffer the
//! library allocates and [`tacky_keyring_free`] wipes and frees: plain
//! C structs, not one JSON call with its bytes base64 inside.
//!
//! # Calls
//!
//! | call | in | out |
//! |---|---|---|
//! | [`tacky_keyring_exists`] | path | `*exists` 0 or 1 |
//! | [`tacky_keyring_new`] | path, secret, pending_rekey | the fresh DEK (32 bytes), wrapped under the one slot and the file written. `E_ARG` when a keyring is already there: overwriting it would orphan a store's key. `pending_rekey` writes the adoption marker with the first slot |
//! | [`tacky_keyring_info`] | path | [`tacky_keyring_info_t`]: the slots and the hardware-bound ones as `TACKY_KEYRING_SLOT_*` bits, the autolock delay in effect, the adoption marker |
//! | [`tacky_keyring_unwrap`] | path, secret | the DEK and `*autolock_verified`; `E_WRONG_SECRET`, or `E_IO` for a slot that opens to a key other than the one the keyring records. `autolock_verified` is 0 when the delay in effect is not the one last set with the key (edited in the file, set while locked, changed by a slot deleted from the file, or carried over from a format 1 file); see `tacky_keyring::keyring`. The keyring is brought up to date, best effort |
//! | [`tacky_keyring_check`] | path, secret, DEK | whether the secret opens the keyring to that DEK: `OK`, or unwrap's codes. Never writes |
//! | [`tacky_keyring_set_slot`] | path, secret, DEK | wrap the DEK under the secret's slot, replacing what was there; `E_ARG` for a DEK that is not the keyring's |
//! | [`tacky_keyring_clear_slot`] | path, one slot bit, DEK or NULL | remove the slot; `E_ARG` for the last one. With the DEK a delay that was vouched for stays so |
//! | [`tacky_keyring_set_autolock`] | path, seconds, DEK or NULL | with the DEK (`E_ARG` unless it is the keyring's) the delay is vouched for, without it it is not |
//! | [`tacky_keyring_set_pending_rekey`] | path, 0 or 1 | |
//! | [`tacky_keyring_delete`] | path | a missing file is not an error |
//! | [`tacky_keyring_argon2id`] | text, salt, m (KiB), t, p | a 32-byte key; parameters outside [`tacky_keyring::Argon2Params::checked`]'s bounds are `E_ARG` |
//! | [`tacky_keyring_seal`] | key (32), nonce (24), aad, plain | the ciphertext with its tag, XChaCha20-Poly1305. The nonce is the caller's and must never repeat under one key: draw it from [`tacky_keyring_random`] or a counter that never repeats |
//! | [`tacky_keyring_open`] | key, nonce, aad, sealed | the plaintext, or `E_TAMPERED` |
//! | [`tacky_keyring_random`] | n | n bytes from the operating system |
//! | [`tacky_keyring_params`] | | [`tacky_keyring_params_t`]: what new slots are written with, 65536/3/1 in every build that ships |
//!
//! A secret is a [`tacky_keyring_secret_t`]: its `kind`
//! (`TACKY_KEYRING_SECRET_*`), its `text` (the passphrase or the PIN, UTF-8;
//! not read for `DEVICE`) and its `device` (32 bytes the host keeps; read
//! for `DEVICE` and `PIN_DEVICE` only, which refuse NULL). Every call that
//! reads the file answers `E_IO` when there is none at the path;
//! [`tacky_keyring_new`] is the one that creates it.
//!
//! # Memory
//!
//! What the host hands in is read during the call only. Every secret the
//! library copies (the text, the device key, the DEK, a derived key, an
//! opened plaintext) is held in a wiping buffer and zeroed when dropped; a
//! buffer handed out is zeroed by [`tacky_keyring_free`]. The arrays the
//! host passes for a DEK or a key are the host's to wipe.
//!
//! # Errors
//!
//! [`TACKY_KEYRING_E_ARG`] for a bad call (a NULL that is needed, a string
//! that is not UTF-8, an empty path, an unknown kind or slot bit, no such
//! slot, the last slot, a DEK that is not the keyring's, Argon2 parameters
//! outside the bounds); [`TACKY_KEYRING_E_IO`] when the file cannot be
//! read, written, or is not a keyring this build reads;
//! [`TACKY_KEYRING_E_WRONG_SECRET`] and [`TACKY_KEYRING_E_TAMPERED`] as the
//! table says; [`TACKY_KEYRING_E_PANIC`] for a panic caught at the
//! boundary. The message is in [`tacky_keyring_last_error`], the crate's
//! shared slot; it names arguments, slots and paths, never a secret's bytes.

#![allow(non_camel_case_types)]

use std::ffi::{c_char, c_int};
use std::path::Path;
use std::ptr;

use tacky_keyring::zeroize::{Zeroize, Zeroizing};
use tacky_keyring::{Dek, Keyring, KeyringError, Secret};

use crate::ffi::set_error;
use crate::view::tacky_str_t;

/// Success.
pub const TACKY_KEYRING_OK: c_int = 0;
/// Bad argument: a NULL that is needed, a string that is not UTF-8, an
/// empty path, an unknown kind or slot, no such slot, the last slot, a DEK
/// that is not the keyring's, parameters outside what this build derives
/// with.
pub const TACKY_KEYRING_E_ARG: c_int = 1;
/// The keyring file could not be read or written, is missing, or is not a
/// keyring this build reads.
pub const TACKY_KEYRING_E_IO: c_int = 2;
/// The secret does not open its slot.
pub const TACKY_KEYRING_E_WRONG_SECRET: c_int = 3;
/// Sealed bytes do not authenticate under the key, nonce and associated
/// data given.
pub const TACKY_KEYRING_E_TAMPERED: c_int = 4;
/// A Rust panic below the ABI, caught at the boundary; the message is in
/// [`tacky_keyring_last_error`]. See the crate docs, "Panics".
pub const TACKY_KEYRING_E_PANIC: c_int = 5;

/// [`tacky_keyring_secret_t`] `kind`: a passphrase, the `passphrase` slot.
pub const TACKY_KEYRING_SECRET_PASSPHRASE: c_int = 1;
/// A PIN alone, the `pin` slot.
pub const TACKY_KEYRING_SECRET_PIN: c_int = 2;
/// 32 bytes the host keeps, the `device` slot.
pub const TACKY_KEYRING_SECRET_DEVICE: c_int = 3;
/// A PIN and 32 bytes the device holds, the `pin` slot bound to the device.
pub const TACKY_KEYRING_SECRET_PIN_DEVICE: c_int = 4;

/// The `passphrase` slot, as a bit of [`tacky_keyring_info_t`] and the
/// slot [`tacky_keyring_clear_slot`] names.
pub const TACKY_KEYRING_SLOT_PASSPHRASE: u32 = 1;
/// The `pin` slot.
pub const TACKY_KEYRING_SLOT_PIN: u32 = 2;
/// The `device` slot.
pub const TACKY_KEYRING_SLOT_DEVICE: u32 = 4;

/// The length of a DEK, a KEK and a seal key.
pub const TACKY_KEYRING_KEY_LEN: usize = 32;
/// The length of an XChaCha20-Poly1305 nonce.
pub const TACKY_KEYRING_NONCE_LEN: usize = 24;
/// What [`tacky_keyring_seal`] adds to a message: the Poly1305 tag.
pub const TACKY_KEYRING_TAG_LEN: usize = 16;

/// What unlocks a slot.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_keyring_secret_t {
    /// `TACKY_KEYRING_SECRET_*`.
    pub kind: c_int,
    /// The passphrase or the PIN, UTF-8; not read for `DEVICE`.
    pub text: tacky_str_t,
    /// 32 bytes the host keeps, for `DEVICE` and `PIN_DEVICE` (not NULL
    /// there); not read for the other two.
    pub device: *const u8,
}

/// What [`tacky_keyring_info`] answers: what a lock screen needs, read
/// while the store is locked.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct tacky_keyring_info_t {
    /// The slots present, `TACKY_KEYRING_SLOT_*` bits.
    pub slots: u32,
    /// The slots that need the device's key as well as the typed secret.
    pub hardware: u32,
    /// Seconds of inactivity before the store locks, 0 never: the user's
    /// choice, else 900 with a pin slot and 0 without.
    pub autolock: u32,
    /// 1 between an adoption's keyring write and its rekey.
    pub pending_rekey: c_int,
}

/// What [`tacky_keyring_params`] answers.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct tacky_keyring_params_t {
    /// Memory, in KiB.
    pub m_kib: u32,
    /// Passes.
    pub t: u32,
    /// Lanes.
    pub p: u32,
}

/// A failure: its code and message. Messages name arguments, slots and
/// paths, never a secret's bytes.
#[derive(Debug)]
struct CallError {
    code: c_int,
    msg: String,
}

fn arg_err(msg: impl Into<String>) -> CallError {
    CallError { code: TACKY_KEYRING_E_ARG, msg: msg.into() }
}

impl From<KeyringError> for CallError {
    fn from(e: KeyringError) -> Self {
        let code = match e {
            KeyringError::Io(_) | KeyringError::Format(_) => TACKY_KEYRING_E_IO,
            KeyringError::WrongSecret => TACKY_KEYRING_E_WRONG_SECRET,
            KeyringError::Tampered => TACKY_KEYRING_E_TAMPERED,
            KeyringError::Arg(_) => TACKY_KEYRING_E_ARG,
        };
        CallError { code, msg: e.to_string() }
    }
}

/// One entry point's body: a panic is `E_PANIC`, an error its code with its
/// message in the slot.
fn run(body: impl FnOnce() -> Result<(), CallError>) -> c_int {
    crate::ffi::guarded(TACKY_KEYRING_E_PANIC, || match body() {
        Ok(()) => TACKY_KEYRING_OK,
        Err(e) => {
            set_error(e.msg);
            e.code
        }
    })
}

/// A pointer the call needs, refused by name when NULL.
fn need<T>(p: *const T, what: &str) -> Result<*const T, CallError> {
    if p.is_null() { Err(arg_err(format!("{what}: NULL"))) } else { Ok(p) }
}

/// `len` bytes at `p`, "" for a length of 0 whatever `p` is.
///
/// # Safety
///
/// `p` readable for `len` bytes during the call, when `len` is not 0.
unsafe fn bytes<'a>(p: *const u8, len: usize, what: &str) -> Result<&'a [u8], CallError> {
    if len == 0 {
        return Ok(&[]);
    }
    // SAFETY: per contract.
    Ok(unsafe { std::slice::from_raw_parts(need(p, what)?, len) })
}

/// `N` bytes at `p`, copied straight into a wiping array.
///
/// # Safety
///
/// `p` readable for `N` bytes, or NULL (refused).
unsafe fn fixed<const N: usize>(p: *const u8, what: &str) -> Result<Zeroizing<[u8; N]>, CallError> {
    let p = need(p, what)?;
    let mut out = Zeroizing::new([0u8; N]);
    // SAFETY: per contract, N readable bytes.
    out.copy_from_slice(unsafe { std::slice::from_raw_parts(p, N) });
    Ok(out)
}

/// The DEK at `p`: 32 bytes into the DEK's own wiping buffer.
///
/// # Safety
///
/// As [`fixed`].
unsafe fn dek_at(p: *const u8) -> Result<Dek, CallError> {
    // SAFETY: per contract.
    Ok(Dek::from_zeroizing(unsafe { fixed::<32>(p, "dek") }?))
}

/// The DEK at `p`, or none for NULL.
///
/// # Safety
///
/// As [`fixed`], NULL allowed.
unsafe fn optional_dek(p: *const u8) -> Result<Option<Dek>, CallError> {
    // SAFETY: per contract.
    if p.is_null() { Ok(None) } else { unsafe { dek_at(p) }.map(Some) }
}

/// The text of a string argument.
///
/// # Safety
///
/// `s` as [`tacky_str_t::as_str`] asks.
unsafe fn text<'a>(s: &tacky_str_t, what: &str) -> Result<&'a str, CallError> {
    // SAFETY: per contract.
    unsafe { s.as_str(what) }.map_err(arg_err)
}

/// The path of a keyring file: UTF-8, not empty.
///
/// # Safety
///
/// As [`text`].
unsafe fn path_arg<'a>(s: &tacky_str_t) -> Result<&'a Path, CallError> {
    // SAFETY: per contract.
    let p = unsafe { text(s, "path") }?;
    if p.is_empty() {
        return Err(arg_err("path: empty"));
    }
    Ok(Path::new(p))
}

/// The secret a [`tacky_keyring_secret_t`] describes, its bytes copied into
/// the variant's wiping buffers.
///
/// # Safety
///
/// `s` NULL or a valid secret whose `text` and `device` are readable as
/// its `kind` says.
unsafe fn secret_arg(s: *const tacky_keyring_secret_t) -> Result<Secret, CallError> {
    // SAFETY: per contract, checked for NULL.
    let s = unsafe { &*need(s, "secret")? };
    // SAFETY: per contract.
    let typed = || unsafe { text(&s.text, "secret.text") }.map(|t| Zeroizing::new(t.as_bytes().to_vec()));
    // SAFETY: per contract.
    let device = || unsafe { fixed::<32>(s.device, "secret.device") };
    Ok(match s.kind {
        TACKY_KEYRING_SECRET_PASSPHRASE => Secret::Passphrase(typed()?),
        TACKY_KEYRING_SECRET_PIN => Secret::Pin(typed()?),
        TACKY_KEYRING_SECRET_DEVICE => Secret::Key(device()?),
        TACKY_KEYRING_SECRET_PIN_DEVICE => Secret::PinWithDevice(typed()?, device()?),
        other => return Err(arg_err(format!("secret.kind: {other} is not one of TACKY_KEYRING_SECRET_*"))),
    })
}

/// The slot name of one `TACKY_KEYRING_SLOT_*` bit.
fn slot_name(bit: u32) -> Result<&'static str, CallError> {
    match bit {
        TACKY_KEYRING_SLOT_PASSPHRASE => Ok(tacky_keyring::SLOT_PASSPHRASE),
        TACKY_KEYRING_SLOT_PIN => Ok(tacky_keyring::SLOT_PIN),
        TACKY_KEYRING_SLOT_DEVICE => Ok(tacky_keyring::SLOT_DEVICE),
        other => Err(arg_err(format!("slot: {other} is not one of TACKY_KEYRING_SLOT_*"))),
    }
}

/// The bits of the slot names given.
fn slot_bits(names: &[&str]) -> u32 {
    names
        .iter()
        .map(|n| match *n {
            tacky_keyring::SLOT_PASSPHRASE => TACKY_KEYRING_SLOT_PASSPHRASE,
            tacky_keyring::SLOT_PIN => TACKY_KEYRING_SLOT_PIN,
            tacky_keyring::SLOT_DEVICE => TACKY_KEYRING_SLOT_DEVICE,
            _ => 0,
        })
        .fold(0, |a, b| a | b)
}

/// The keyring at `path`, which must exist.
fn load(path: &Path) -> Result<Keyring, CallError> {
    Keyring::load(path)?.ok_or_else(|| CallError { code: TACKY_KEYRING_E_IO, msg: format!("no keyring at {}", path.display()) })
}

/// Held across every call that names a keyring file. Each such call reads
/// the file, changes it and saves it, and two at once on one path (a
/// `set_slot` beside a `clear_slot`, from two threads of one host) would
/// each save their own copy and lose the other's change. One lock for the
/// process: the calls are rare and short, apart from a derivation.
static FILES: std::sync::Mutex<()> = std::sync::Mutex::new(());

/// Run `body` under [`FILES`]. A panic under the lock (caught at the
/// boundary) leaves no state behind it worth refusing the next call for.
fn locked<T>(body: impl FnOnce() -> T) -> T {
    let _guard = FILES.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
    body()
}

/// Write `n` bytes to `out`, a caller's buffer.
///
/// # Safety
///
/// `out` writable for `src.len()` bytes, or NULL (refused).
unsafe fn write_out(out: *mut u8, src: &[u8], what: &str) -> Result<(), CallError> {
    if out.is_null() {
        return Err(arg_err(format!("{what}: NULL")));
    }
    // SAFETY: per contract.
    unsafe { ptr::copy_nonoverlapping(src.as_ptr(), out, src.len()) };
    Ok(())
}

/// `src` copied into a buffer of exactly its length, handed out through
/// `out`/`out_len` for [`tacky_keyring_free`]. Exact so that no growth or
/// shrink leaves a copy behind: the boxed slice is made at its size and
/// filled.
///
/// # Safety
///
/// `out` and `out_len` writable (the callers check them first).
unsafe fn hand_out(src: &[u8], out: *mut *mut u8, out_len: *mut usize) -> Result<(), CallError> {
    let mut b = vec![0u8; src.len()].into_boxed_slice();
    b.copy_from_slice(src);
    let len = b.len();
    // SAFETY: per contract; freed by tacky_keyring_free with this length.
    unsafe {
        *out = Box::into_raw(b).cast::<u8>();
        *out_len = len;
    }
    Ok(())
}

/// Clear `out`/`out_len` first, so a failure hands out nothing.
///
/// # Safety
///
/// Each writable or NULL.
unsafe fn clear_out(out: *mut *mut u8, out_len: *mut usize) {
    // SAFETY: per contract.
    unsafe {
        if !out.is_null() {
            *out = ptr::null_mut();
        }
        if !out_len.is_null() {
            *out_len = 0;
        }
    }
}

/// Whether a keyring file exists at `path`: `*exists` 1 or 0.
///
/// # Safety
///
/// `path` readable as [`tacky_str_t`] says; `exists` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_exists(path: tacky_str_t, exists: *mut c_int) -> c_int {
    run(|| {
        // SAFETY: per contract.
        let path = unsafe { path_arg(&path) }?;
        if exists.is_null() {
            return Err(arg_err("exists: NULL"));
        }
        let e = locked(|| Keyring::exists(path));
        // SAFETY: per contract, checked.
        unsafe { *exists = c_int::from(e) };
        Ok(())
    })
}

/// Make a keyring at `path` around a fresh random DEK, wrapped under
/// `secret`'s slot, and write it; the DEK goes to `dek_out` (32 bytes).
/// `pending_rekey` non-zero writes the adoption marker with the first slot,
/// so the file is never on disk without it. `E_ARG` when a keyring is
/// already there.
///
/// # Safety
///
/// `path` as [`tacky_str_t`] says; `secret` a valid secret; `dek_out`
/// writable for 32 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_new(path: tacky_str_t, secret: *const tacky_keyring_secret_t, pending_rekey: c_int, dek_out: *mut u8) -> c_int {
    run(|| {
        // SAFETY: per contract.
        let path = unsafe { path_arg(&path) }?;
        // SAFETY: per contract.
        let secret = unsafe { secret_arg(secret) }?;
        if dek_out.is_null() {
            return Err(arg_err("dek_out: NULL"));
        }
        locked(|| {
            if Keyring::exists(path) {
                return Err(arg_err(format!("a keyring exists at {}; delete it first", path.display())));
            }
            let dek = Dek::generate();
            let mut k = Keyring::new(path);
            k.set_pending_rekey(pending_rekey != 0)?;
            k.set_slot(&secret, &dek)?;
            // SAFETY: per contract, 32 writable bytes.
            unsafe { write_out(dek_out, dek.as_bytes(), "dek_out") }
        })
    })
}

/// What the lock screen needs, read while the store is locked.
///
/// # Safety
///
/// `path` as [`tacky_str_t`] says; `out` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_info(path: tacky_str_t, out: *mut tacky_keyring_info_t) -> c_int {
    run(|| {
        // SAFETY: per contract.
        let path = unsafe { path_arg(&path) }?;
        if out.is_null() {
            return Err(arg_err("out: NULL"));
        }
        let k = locked(|| load(path))?;
        let info = tacky_keyring_info_t {
            slots: slot_bits(&k.slots()),
            hardware: slot_bits(&k.hardware_slots()),
            autolock: k.autolock(),
            pending_rekey: c_int::from(k.pending_rekey()),
        };
        // SAFETY: per contract, checked.
        unsafe { *out = info };
        Ok(())
    })
}

/// Unwrap the DEK with `secret` into `dek_out` (32 bytes), and say in
/// `*autolock_verified` (1 or 0) whether the delay in effect is the one
/// last set with the key; see the module docs. A keyring from before the
/// key check records it now, a format 1 slot or one at cheaper Argon2
/// parameters is wrapped again, best effort. Nothing is written to the
/// outputs on a failure.
///
/// # Safety
///
/// `path` as [`tacky_str_t`] says; `secret` a valid secret; `dek_out`
/// writable for 32 bytes; `autolock_verified` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_unwrap(path: tacky_str_t, secret: *const tacky_keyring_secret_t, dek_out: *mut u8, autolock_verified: *mut c_int) -> c_int {
    run(|| {
        // SAFETY: per contract.
        let path = unsafe { path_arg(&path) }?;
        // SAFETY: per contract.
        let secret = unsafe { secret_arg(secret) }?;
        if dek_out.is_null() || autolock_verified.is_null() {
            return Err(arg_err("dek_out or autolock_verified: NULL"));
        }
        let (dek, verified) = locked(|| {
            let mut k = load(path)?;
            let dek = k.unwrap_recording(&secret)?;
            let verified = k.autolock_verified(&dek);
            Ok::<_, CallError>((dek, verified))
        })?;
        // SAFETY: per contract, 32 writable bytes and a writable flag.
        unsafe {
            write_out(dek_out, dek.as_bytes(), "dek_out")?;
            *autolock_verified = c_int::from(verified);
        }
        Ok(())
    })
}

/// Whether `secret` opens the keyring at `path` to `dek` (32 bytes), the
/// key its store is open under: `OK`, or the code [`tacky_keyring_unwrap`]
/// would answer, `E_WRONG_SECRET` too when the keyring's key is another one.
/// The file is only read: what an unwrap records on the way is left to the
/// next unlock. Costs one derivation, as an unwrap does.
///
/// # Safety
///
/// `path` as [`tacky_str_t`] says; `secret` a valid secret; `dek` readable
/// for 32 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_check(path: tacky_str_t, secret: *const tacky_keyring_secret_t, dek: *const u8) -> c_int {
    run(|| {
        // SAFETY: per contract.
        let (path, secret, dek) = unsafe { (path_arg(&path)?, secret_arg(secret)?, dek_at(dek)?) };
        let opened = locked(|| Ok::<_, CallError>(load(path)?.unwrap(&secret)?))?;
        if opened.as_bytes() != dek.as_bytes() {
            return Err(KeyringError::WrongSecret.into());
        }
        Ok(())
    })
}

/// Wrap `dek` (32 bytes) under `secret` in the slot it names, replacing
/// what was there, and save. `E_ARG` when `dek` is not the key the keyring
/// already wraps.
///
/// # Safety
///
/// `path` as [`tacky_str_t`] says; `secret` a valid secret; `dek` readable
/// for 32 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_set_slot(path: tacky_str_t, secret: *const tacky_keyring_secret_t, dek: *const u8) -> c_int {
    run(|| {
        // SAFETY: per contract.
        let (path, secret, dek) = unsafe { (path_arg(&path)?, secret_arg(secret)?, dek_at(dek)?) };
        locked(|| Ok(load(path)?.set_slot(&secret, &dek)?))
    })
}

/// Remove `slot` (one `TACKY_KEYRING_SLOT_*` bit) and save; the last slot
/// is refused. With `dek` (32 bytes, or NULL), a delay that was vouched for
/// stays so though removing the pin slot changes the delay in effect;
/// without it, such a change reads as unvouched at the next unlock.
///
/// # Safety
///
/// `path` as [`tacky_str_t`] says; `dek` NULL or readable for 32 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_clear_slot(path: tacky_str_t, slot: u32, dek: *const u8) -> c_int {
    run(|| {
        // SAFETY: per contract.
        let (path, dek) = unsafe { (path_arg(&path)?, optional_dek(dek)?) };
        let slot = slot_name(slot)?;
        locked(|| {
            let mut k = load(path)?;
            match dek {
                Some(dek) => k.clear_slot_vouched(slot, &dek)?,
                None => k.clear_slot(slot)?,
            }
            Ok(())
        })
    })
}

/// Set the autolock delay, 0 for never. With `dek` (32 bytes, `E_ARG`
/// unless it is the keyring's key) the delay is vouched for; with NULL it
/// is not, which is how it is set while the store is locked.
///
/// # Safety
///
/// `path` as [`tacky_str_t`] says; `dek` NULL or readable for 32 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_set_autolock(path: tacky_str_t, seconds: u32, dek: *const u8) -> c_int {
    run(|| {
        // SAFETY: per contract.
        let (path, dek) = unsafe { (path_arg(&path)?, optional_dek(dek)?) };
        locked(|| {
            let mut k = load(path)?;
            match dek {
                Some(dek) => k.set_autolock_vouched(seconds, &dek)?,
                None => k.set_autolock(seconds)?,
            }
            Ok(())
        })
    })
}

/// Set (non-zero) or clear the adoption marker, and save.
///
/// # Safety
///
/// `path` as [`tacky_str_t`] says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_set_pending_rekey(path: tacky_str_t, pending: c_int) -> c_int {
    run(|| {
        // SAFETY: per contract.
        let path = unsafe { path_arg(&path) }?;
        locked(|| Ok(load(path)?.set_pending_rekey(pending != 0)?))
    })
}

/// Delete the keyring file; a missing one is not an error.
///
/// # Safety
///
/// `path` as [`tacky_str_t`] says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_delete(path: tacky_str_t) -> c_int {
    run(|| {
        // SAFETY: per contract.
        let path = unsafe { path_arg(&path) }?;
        locked(|| Ok(Keyring::delete(path)?))
    })
}

/// Argon2id over `secret` (UTF-8 text) and `salt` with `m_kib` KiB, `t`
/// passes and `p` lanes, the 32-byte key into `key_out`. Parameters
/// outside the bounds a file may ask for (at most 256 MiB, 8 passes, 16
/// lanes; at least what argon2 derives with) and a salt shorter than 8
/// bytes are `E_ARG`, before anything is derived.
///
/// # Safety
///
/// `secret` as [`tacky_str_t`] says; `salt` readable for `salt_len` bytes;
/// `key_out` writable for 32.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_argon2id(secret: tacky_str_t, salt: *const u8, salt_len: usize, m_kib: u32, t: u32, p: u32, key_out: *mut u8) -> c_int {
    run(|| {
        // SAFETY: per contract.
        let (secret, salt) = unsafe { (text(&secret, "secret")?, bytes(salt, salt_len, "salt")?) };
        if key_out.is_null() {
            return Err(arg_err("key_out: NULL"));
        }
        let key = tacky_keyring::argon2id(secret.as_bytes(), salt, m_kib, t, p)?;
        // SAFETY: per contract, 32 writable bytes.
        unsafe { write_out(key_out, &*key, "key_out") }
    })
}

/// Seal `plain` under `key` (32 bytes) and `nonce` (24) with
/// XChaCha20-Poly1305, binding `aad`: the ciphertext and its 16-byte tag
/// into a buffer handed out through `out`/`out_len`, freed with
/// [`tacky_keyring_free`]. The nonce must never repeat under one key.
///
/// # Safety
///
/// `key` readable for 32 bytes, `nonce` for 24, `aad` and `plain` for
/// their lengths; `out` and `out_len` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_seal(key: *const u8, nonce: *const u8, aad: *const u8, aad_len: usize, plain: *const u8, plain_len: usize, out: *mut *mut u8, out_len: *mut usize) -> c_int {
    run(|| {
        // SAFETY: per contract.
        unsafe { clear_out(out, out_len) };
        if out.is_null() || out_len.is_null() {
            return Err(arg_err("out: NULL"));
        }
        // SAFETY: per contract.
        let (key, nonce, aad, plain) = unsafe {
            (
                fixed::<32>(key, "key")?,
                fixed::<{ tacky_keyring::NONCE_LEN }>(nonce, "nonce")?,
                bytes(aad, aad_len, "aad")?,
                bytes(plain, plain_len, "plain")?,
            )
        };
        let sealed = tacky_keyring::seal(&key, &nonce, aad, plain);
        // SAFETY: per contract.
        unsafe { hand_out(&sealed, out, out_len) }
    })
}

/// Open what [`tacky_keyring_seal`] made: the plaintext into a buffer
/// handed out through `out`/`out_len` (wiped and freed by
/// [`tacky_keyring_free`]), or `E_TAMPERED` when it does not authenticate
/// under this key, nonce and `aad`.
///
/// # Safety
///
/// As [`tacky_keyring_seal`], `sealed` readable for `sealed_len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_open(key: *const u8, nonce: *const u8, aad: *const u8, aad_len: usize, sealed: *const u8, sealed_len: usize, out: *mut *mut u8, out_len: *mut usize) -> c_int {
    run(|| {
        // SAFETY: per contract.
        unsafe { clear_out(out, out_len) };
        if out.is_null() || out_len.is_null() {
            return Err(arg_err("out: NULL"));
        }
        // SAFETY: per contract.
        let (key, nonce, aad, sealed) = unsafe {
            (
                fixed::<32>(key, "key")?,
                fixed::<{ tacky_keyring::NONCE_LEN }>(nonce, "nonce")?,
                bytes(aad, aad_len, "aad")?,
                bytes(sealed, sealed_len, "sealed")?,
            )
        };
        let plain = tacky_keyring::open(&key, &nonce, aad, sealed)?;
        // SAFETY: per contract.
        unsafe { hand_out(&plain, out, out_len) }
    })
}

/// Wipe and free a buffer from [`tacky_keyring_seal`] or
/// [`tacky_keyring_open`]. NULL is a no-op.
///
/// # Safety
///
/// `p`/`len` exactly what a call handed out, freed once, or NULL.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_free(p: *mut u8, len: usize) {
    crate::ffi::guarded_unit(|| {
        if p.is_null() {
            return;
        }
        // SAFETY: from Box::into_raw of a boxed slice of this length.
        let mut b = unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(p, len)) };
        // zeroize's volatile writes, not `fill(0)`: a plain store just
        // before the deallocation is a dead store the optimiser may drop.
        b.zeroize();
    })
}

/// Fill `out` with `n` bytes from the operating system's generator.
///
/// # Safety
///
/// `out` writable for `n` bytes (NULL only with `n` 0).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_random(out: *mut u8, n: usize) -> c_int {
    run(|| {
        if n == 0 {
            return Ok(());
        }
        let bytes = Zeroizing::new(tacky_keyring::random(n));
        // SAFETY: per contract, n writable bytes.
        unsafe { write_out(out, &bytes, "out") }
    })
}

/// The Argon2id parameters this library writes new slots with: 65536 KiB,
/// 3 passes and 1 lane in every build that ships, so a smoke test can see a
/// library is not the short test suite's.
///
/// # Safety
///
/// `out` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_params(out: *mut tacky_keyring_params_t) -> c_int {
    run(|| {
        if out.is_null() {
            return Err(arg_err("out: NULL"));
        }
        // What a slot written now gets: ARGON2, or in a test-kdf build what
        // TACKY_TEST_ARGON2 names, so a suite can see its setting took.
        let a = tacky_keyring::argon2_params()?;
        // SAFETY: per contract, checked.
        unsafe { *out = tacky_keyring_params_t { m_kib: a.m_kib, t: a.t, p: a.p } };
        Ok(())
    })
}

/// The message of the last error on this thread, NUL-terminated; the same
/// slot as `tacky_stream_last_error` and `tacky_net_tls_last_error`.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_keyring_last_error() -> *const c_char {
    crate::ffi::last_error()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CStr;
    use std::path::PathBuf;

    fn last() -> String {
        // SAFETY: the slot's pointer, read before any other call.
        unsafe { CStr::from_ptr(tacky_keyring_last_error()) }.to_str().unwrap().to_owned()
    }

    /// A code and, for a failure, its message.
    fn rc(code: c_int) -> (c_int, String) {
        (code, if code == TACKY_KEYRING_OK { String::new() } else { last() })
    }

    fn temp(tag: &str) -> (PathBuf, String) {
        let mut p = std::env::temp_dir();
        p.push(format!("tacky-keyring-ffi-{}-{tag}.keys", std::process::id()));
        let _ = std::fs::remove_file(&p);
        let s = p.to_str().unwrap().to_owned();
        (p, s)
    }

    fn s(v: &str) -> tacky_str_t {
        tacky_str_t::of(v)
    }

    const DEVICE: [u8; 32] = [1u8; 32];

    fn passphrase(t: &str) -> tacky_keyring_secret_t {
        tacky_keyring_secret_t { kind: TACKY_KEYRING_SECRET_PASSPHRASE, text: s(t), device: ptr::null() }
    }
    fn pin(t: &str) -> tacky_keyring_secret_t {
        tacky_keyring_secret_t { kind: TACKY_KEYRING_SECRET_PIN, text: s(t), device: ptr::null() }
    }
    fn device(k: &[u8; 32]) -> tacky_keyring_secret_t {
        tacky_keyring_secret_t { kind: TACKY_KEYRING_SECRET_DEVICE, text: tacky_str_t::EMPTY, device: k.as_ptr() }
    }
    fn pin_device(t: &str, k: &[u8; 32]) -> tacky_keyring_secret_t {
        tacky_keyring_secret_t { kind: TACKY_KEYRING_SECRET_PIN_DEVICE, text: s(t), device: k.as_ptr() }
    }

    fn exists(path: &str) -> bool {
        let mut e = -1;
        assert_eq!(unsafe { tacky_keyring_exists(s(path), &mut e) }, TACKY_KEYRING_OK);
        e == 1
    }
    fn new(path: &str, secret: &tacky_keyring_secret_t, pending: bool) -> (c_int, [u8; 32]) {
        let mut dek = [0u8; 32];
        (unsafe { tacky_keyring_new(s(path), secret, c_int::from(pending), dek.as_mut_ptr()) }, dek)
    }
    fn info(path: &str) -> (c_int, tacky_keyring_info_t) {
        let mut i = tacky_keyring_info_t::default();
        (unsafe { tacky_keyring_info(s(path), &mut i) }, i)
    }
    fn unwrap(path: &str, secret: &tacky_keyring_secret_t) -> (c_int, [u8; 32], c_int) {
        let mut dek = [0u8; 32];
        let mut v = -1;
        (unsafe { tacky_keyring_unwrap(s(path), secret, dek.as_mut_ptr(), &mut v) }, dek, v)
    }

    /// This test binary's allocator looks at every block freed on a thread
    /// that has armed it for the patterns that thread named, and counts the
    /// blocks that still hold one (the same scanner as tacky-crypto's
    /// tests/wipe.rs).
    /// Per thread, so the other tests of the binary, on threads of their
    /// own, are neither scanned nor counted.
    mod scan {
        use std::alloc::{GlobalAlloc, Layout, System};
        use std::cell::Cell;

        pub const LEN: usize = 16;
        pub const MAX: usize = 4;

        thread_local! {
            static ARMED: Cell<bool> = const { Cell::new(false) };
            static PATTERNS: Cell<[[u8; LEN]; MAX]> = const { Cell::new([[0; LEN]; MAX]) };
            static COUNT: Cell<usize> = const { Cell::new(0) };
            static HITS: Cell<[usize; MAX]> = const { Cell::new([0; MAX]) };
            static BIG: Cell<usize> = const { Cell::new(usize::MAX) };
            static BIG_DIRTY: Cell<usize> = const { Cell::new(0) };
        }

        pub struct Scanning;

        // SAFETY: every call goes to the system allocator unchanged; dealloc
        // only reads the block it is handed, before handing it on.
        unsafe impl GlobalAlloc for Scanning {
            unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
                // SAFETY: passed on from the caller.
                unsafe { System.alloc(layout) }
            }

            unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
                if ARMED.try_with(Cell::get).unwrap_or(false) && layout.size() >= LEN {
                    let patterns = PATTERNS.with(Cell::get);
                    let mut hits = HITS.with(Cell::get);
                    // SAFETY: the block is live until System.dealloc below;
                    // volatile, as some of it may never have been written.
                    let byte = |i: usize| unsafe { ptr.add(i).read_volatile() };
                    for (n, pattern) in patterns.iter().enumerate().take(COUNT.with(Cell::get)) {
                        if (0..=layout.size() - LEN).any(|at| (0..LEN).all(|i| byte(at + i) == pattern[i])) {
                            hits[n] += 1;
                        }
                    }
                    HITS.with(|h| h.set(hits));
                    if layout.size() >= BIG.with(Cell::get) {
                        // SAFETY: as above.
                        if (0..layout.size()).any(|i| unsafe { ptr.add(i).read_volatile() } != 0) {
                            BIG_DIRTY.with(|d| d.set(d.get() + 1));
                        }
                    }
                }
                // SAFETY: passed on from the caller.
                unsafe { System.dealloc(ptr, layout) }
            }
        }

        /// How many freed blocks held each of `patterns` (the first `LEN`
        /// bytes of each) while `f` ran on this thread.
        pub fn hits_while(patterns: &[&[u8]], f: impl FnOnce()) -> Vec<usize> {
            assert!(patterns.len() <= MAX);
            let mut set = [[0u8; LEN]; MAX];
            for (slot, p) in set.iter_mut().zip(patterns) {
                slot.copy_from_slice(&p[..LEN]);
            }
            PATTERNS.with(|p| p.set(set));
            COUNT.with(|c| c.set(patterns.len()));
            HITS.with(|h| h.set([0; MAX]));
            ARMED.with(|a| a.set(true));
            f();
            ARMED.with(|a| a.set(false));
            HITS.with(Cell::get)[..patterns.len()].to_vec()
        }

        /// How many blocks of at least `min` bytes were freed holding
        /// anything but zeros while `f` ran on this thread: working memory
        /// whose contents are not known in advance (Argon2's).
        pub fn dirty_big_frees_while(min: usize, f: impl FnOnce()) -> usize {
            COUNT.with(|c| c.set(0));
            BIG.with(|b| b.set(min));
            BIG_DIRTY.with(|d| d.set(0));
            ARMED.with(|a| a.set(true));
            f();
            ARMED.with(|a| a.set(false));
            BIG.with(|b| b.set(usize::MAX));
            BIG_DIRTY.with(Cell::get)
        }
    }

    #[global_allocator]
    static ALLOCATOR: scan::Scanning = scan::Scanning;

    /// A call
    /// leaves no copy of the passphrase, the DEK or an opened plaintext in
    /// the memory it frees, the buffer handed out and freed again included.
    #[test]
    fn no_call_leaves_a_secret_it_carried_in_the_memory_it_frees() {
        const PASS: &str = "sentinel-passphrase-123";
        const DEK: [u8; 32] = *b"keyring wipe test sentinel DEK!!";
        const PLAIN: &[u8] = b"sentinel plaintext, opened here";
        // The scanner first: it finds what is left in a block freed as it was.
        assert_eq!(scan::hits_while(&[PASS.as_bytes()], || drop(PASS.to_owned())), vec![1]);
        assert_eq!(scan::hits_while(&[&DEK], || drop(Box::new(DEK))), vec![1]);

        let (p, path) = temp("wipe");
        let mut k = Keyring::new(&p);
        k.set_slot(&Secret::passphrase(PASS), &Dek::from_bytes(DEK)).unwrap();
        let patterns: [&[u8]; 2] = [PASS.as_bytes(), &DEK];
        let pass = passphrase(PASS);
        assert_eq!(scan::hits_while(&patterns, || assert_eq!(unwrap(&path, &pass).0, TACKY_KEYRING_OK)), vec![0, 0], "unwrap");
        let dev = device(&DEVICE);
        let set_slot = || assert_eq!(unsafe { tacky_keyring_set_slot(s(&path), &dev, DEK.as_ptr()) }, TACKY_KEYRING_OK);
        assert_eq!(scan::hits_while(&patterns, set_slot), vec![0, 0], "set_slot");
        // A refused call carrying the same secrets wipes them too.
        let refused = || {
            let other = [9u8; 32];
            assert_eq!(unsafe { tacky_keyring_set_slot(s(&path), &pass, other.as_ptr()) }, TACKY_KEYRING_E_ARG);
        };
        assert_eq!(scan::hits_while(&patterns, refused), vec![0, 0], "refused call");

        let nonce = [3u8; 24];
        let sealed = tacky_keyring::seal(&DEK, &nonce, b"", PLAIN);
        let open = || {
            let (mut out, mut len) = (ptr::null_mut(), 0);
            let code = unsafe { tacky_keyring_open(DEK.as_ptr(), nonce.as_ptr(), ptr::null(), 0, sealed.as_ptr(), sealed.len(), &mut out, &mut len) };
            assert_eq!(code, TACKY_KEYRING_OK);
            assert_eq!(unsafe { std::slice::from_raw_parts(out, len) }, PLAIN);
            unsafe { tacky_keyring_free(out, len) };
        };
        assert_eq!(scan::hits_while(&[PLAIN, &DEK], open), vec![0, 0], "open");
        let _ = std::fs::remove_file(&p);
    }

    /// Argon2's working memory, whose last block
    /// is one hash from the KEK, is wiped before it is freed. At 64 KiB, so
    /// the scan is quick; the scanner first sees a dirty block as dirty.
    #[test]
    fn argon2_leaves_no_working_memory_in_what_it_frees() {
        assert_eq!(scan::dirty_big_frees_while(65536, || drop(vec![7u8; 65536])), 1);
        let salt = [5u8; 16];
        let derive = || {
            let mut key = [0u8; 32];
            let code = unsafe { tacky_keyring_argon2id(s("sentinel-passphrase-123"), salt.as_ptr(), salt.len(), 64, 1, 1, key.as_mut_ptr()) };
            assert_eq!(code, TACKY_KEYRING_OK);
        };
        assert_eq!(scan::dirty_big_frees_while(65536, derive), 0);
    }

    #[test]
    fn a_keyring_is_made_read_changed_and_deleted_through_the_abi() {
        let (p, path) = temp("life");
        assert!(!exists(&path));
        let (code, msg) = rc(info(&path).0);
        assert_eq!(code, TACKY_KEYRING_E_IO, "{msg}");
        assert!(msg.starts_with("no keyring at "), "{msg}");

        // A device slot first: no KDF, so the whole cycle is instant.
        let dev = device(&DEVICE);
        let (code, dek) = new(&path, &dev, false);
        assert_eq!(code, TACKY_KEYRING_OK);
        assert_ne!(dek, [0u8; 32]);
        assert!(exists(&path));
        assert_eq!(info(&path), (TACKY_KEYRING_OK, tacky_keyring_info_t { slots: TACKY_KEYRING_SLOT_DEVICE, hardware: 0, autolock: 0, pending_rekey: 0 }));
        assert_eq!(unwrap(&path, &dev), (TACKY_KEYRING_OK, dek, 1), "a new keyring's delay is vouched for");
        let (code, msg) = rc(new(&path, &dev, false).0);
        assert_eq!(code, TACKY_KEYRING_E_ARG, "{msg}");
        assert!(msg.contains("delete it first"), "{msg}");

        let other = [2u8; 32];
        let (code, msg) = rc(unwrap(&path, &device(&other)).0);
        assert_eq!((code, msg.as_str()), (TACKY_KEYRING_E_WRONG_SECRET, "storage key is incorrect"));
        let (code, msg) = rc(unwrap(&path, &pin("1234")).0);
        assert_eq!((code, msg.as_str()), (TACKY_KEYRING_E_ARG, "no pin slot"));
        // A DEK that is not the keyring's is refused, and nothing is wrapped.
        let (code, msg) = rc(unsafe { tacky_keyring_set_slot(s(&path), &device(&other), other.as_ptr()) });
        assert_eq!((code, msg.as_str()), (TACKY_KEYRING_E_ARG, "the key given is not the one this keyring wraps"));
        assert_eq!(unsafe { tacky_keyring_set_slot(s(&path), &passphrase("x"), dek.as_ptr()) }, TACKY_KEYRING_OK);
        assert_eq!(info(&path).1.slots, TACKY_KEYRING_SLOT_PASSPHRASE | TACKY_KEYRING_SLOT_DEVICE);

        // Clearing: the last slot is refused by name.
        assert_eq!(unsafe { tacky_keyring_clear_slot(s(&path), TACKY_KEYRING_SLOT_DEVICE, ptr::null()) }, TACKY_KEYRING_OK);
        let (code, msg) = rc(unsafe { tacky_keyring_clear_slot(s(&path), TACKY_KEYRING_SLOT_PASSPHRASE, ptr::null()) });
        assert_eq!(code, TACKY_KEYRING_E_ARG, "{msg}");
        assert!(msg.contains("only way to unlock"), "{msg}");
        let (code, msg) = rc(unsafe { tacky_keyring_clear_slot(s(&path), 3, ptr::null()) });
        assert_eq!((code, msg.as_str()), (TACKY_KEYRING_E_ARG, "slot: 3 is not one of TACKY_KEYRING_SLOT_*"));
        assert_eq!(unwrap(&path, &passphrase("x")).1, dek);

        // The delay: set while locked it is not vouched for, with the key it is.
        assert_eq!(unsafe { tacky_keyring_set_autolock(s(&path), 60, ptr::null()) }, TACKY_KEYRING_OK);
        assert_eq!(unwrap(&path, &passphrase("x")).2, 0);
        assert_eq!(unsafe { tacky_keyring_set_autolock(s(&path), 60, dek.as_ptr()) }, TACKY_KEYRING_OK);
        assert_eq!(unwrap(&path, &passphrase("x")).2, 1);
        let (code, msg) = rc(unsafe { tacky_keyring_set_autolock(s(&path), 5, other.as_ptr()) });
        assert_eq!((code, msg.as_str()), (TACKY_KEYRING_E_ARG, "the key given is not the one this keyring wraps"));
        assert_eq!(unsafe { tacky_keyring_set_pending_rekey(s(&path), 1) }, TACKY_KEYRING_OK);
        assert_eq!(info(&path).1, tacky_keyring_info_t { slots: TACKY_KEYRING_SLOT_PASSPHRASE, hardware: 0, autolock: 60, pending_rekey: 1 });
        assert_eq!(unsafe { tacky_keyring_set_pending_rekey(s(&path), 0) }, TACKY_KEYRING_OK);
        assert_eq!(info(&path).1.pending_rekey, 0);

        assert_eq!(unsafe { tacky_keyring_delete(s(&path)) }, TACKY_KEYRING_OK);
        assert!(!p.exists());
        assert_eq!(unsafe { tacky_keyring_delete(s(&path)) }, TACKY_KEYRING_OK, "a missing file is no error");
        assert!(!exists(&path));
    }

    /// Through the ABI: clearing the pin slot with
    /// the key keeps the delay vouched for, without it it is not.
    #[test]
    fn clearing_the_pin_slot_with_the_key_keeps_the_delay_vouched_for() {
        let (p, path) = temp("clear-vouched");
        let dev = device(&DEVICE);
        let (_, dek) = new(&path, &dev, false);
        assert_eq!(unsafe { tacky_keyring_set_slot(s(&path), &pin("1234"), dek.as_ptr()) }, TACKY_KEYRING_OK);
        assert_eq!((info(&path).1.autolock, unwrap(&path, &dev).2), (900, 1));
        assert_eq!(unsafe { tacky_keyring_clear_slot(s(&path), TACKY_KEYRING_SLOT_PIN, dek.as_ptr()) }, TACKY_KEYRING_OK);
        assert_eq!((info(&path).1.autolock, unwrap(&path, &dev).2), (0, 1));
        assert_eq!(unsafe { tacky_keyring_set_slot(s(&path), &pin("1234"), dek.as_ptr()) }, TACKY_KEYRING_OK);
        assert_eq!(unsafe { tacky_keyring_clear_slot(s(&path), TACKY_KEYRING_SLOT_PIN, ptr::null()) }, TACKY_KEYRING_OK);
        assert_eq!((info(&path).1.autolock, unwrap(&path, &dev).2), (0, 0));
        let other = [2u8; 32];
        assert_eq!(unsafe { tacky_keyring_set_slot(s(&path), &pin("1234"), dek.as_ptr()) }, TACKY_KEYRING_OK);
        assert_eq!(unsafe { tacky_keyring_clear_slot(s(&path), TACKY_KEYRING_SLOT_PIN, other.as_ptr()) }, TACKY_KEYRING_E_ARG);
        let _ = std::fs::remove_file(&p);
    }

    /// The file the ABI writes is the file the crate writes: one made by
    /// either unwraps through the other, hardware binding included.
    #[test]
    fn the_abi_and_the_crate_read_each_others_files() {
        let (p, path) = temp("compat");
        let (code, dek) = new(&path, &pin_device("482913", &DEVICE), true);
        assert_eq!(code, TACKY_KEYRING_OK);

        let k = Keyring::load(&p).unwrap().expect("written");
        assert_eq!(k.slots(), vec!["pin"]);
        assert_eq!(k.hardware_slots(), vec!["pin"]);
        assert!(k.pending_rekey(), "the marker landed with the first slot");
        assert_eq!(k.unwrap(&Secret::pin_with_device("482913", DEVICE)).unwrap().as_bytes(), &dek);
        assert_eq!(info(&path).1, tacky_keyring_info_t { slots: TACKY_KEYRING_SLOT_PIN, hardware: TACKY_KEYRING_SLOT_PIN, autolock: 900, pending_rekey: 1 });
        // The PIN alone is refused by name, not as a wrong secret.
        let (code, msg) = rc(unwrap(&path, &pin("482913")).0);
        assert_eq!(code, TACKY_KEYRING_E_ARG, "{msg}");
        assert!(msg.contains("bound to this device"), "{msg}");

        // The crate adds a slot; the ABI unwraps it.
        let mut k = k;
        k.set_slot(&Secret::key(DEVICE), &Dek::from_bytes(dek)).unwrap();
        assert_eq!(unwrap(&path, &device(&DEVICE)).1, dek);
        let _ = std::fs::remove_file(&p);
    }

    #[test]
    fn calls_on_one_keyring_from_two_threads_neither_fail_nor_lose_a_change() {
        let (p, path) = temp("threads");
        new(&path, &device(&DEVICE), false);
        let a = {
            let path = path.clone();
            std::thread::spawn(move || (0..50u32).filter(|i| unsafe { tacky_keyring_set_autolock(s(&path), *i, ptr::null()) } != TACKY_KEYRING_OK).count())
        };
        let b = {
            let path = path.clone();
            std::thread::spawn(move || (0..50).filter(|i| unsafe { tacky_keyring_set_pending_rekey(s(&path), i % 2) } != TACKY_KEYRING_OK).count())
        };
        assert_eq!((a.join().unwrap(), b.join().unwrap()), (0, 0), "every call succeeded");
        let i = info(&path).1;
        assert_eq!((i.autolock, i.pending_rekey), (49, 1), "each thread's last change stands");
        let _ = std::fs::remove_file(&p);
    }

    #[test]
    fn a_passphrase_slot_derives_and_a_wrong_passphrase_is_wrong_secret() {
        let (p, path) = temp("passphrase");
        let (_, dek) = new(&path, &passphrase("correct horse"), false);
        assert_eq!(unwrap(&path, &passphrase("correct horse")).1, dek);
        assert_eq!(unwrap(&path, &passphrase("correct hoarse")).0, TACKY_KEYRING_E_WRONG_SECRET);
        // A passphrase with a NUL in it is text like any other.
        let (q, other) = temp("passphrase-nul");
        let (_, dek2) = new(&other, &passphrase("a\0b"), false);
        assert_eq!(unwrap(&other, &passphrase("a\0b")).1, dek2);
        assert_eq!(unwrap(&other, &passphrase("a")).0, TACKY_KEYRING_E_WRONG_SECRET);
        // A file that is not a keyring is an I/O-class failure, not an argument.
        std::fs::write(&p, b"{\"version\": 7, \"slots\": {}}").unwrap();
        let (code, msg) = rc(info(&path).0);
        assert_eq!(code, TACKY_KEYRING_E_IO, "{msg}");
        assert!(msg.contains("keyring format v7"), "{msg}");
        let _ = std::fs::remove_file(&p);
        let _ = std::fs::remove_file(&q);
    }

    /// The check answers as an unwrap does and never writes, not even what
    /// an unwrap records in a keyring from before the key check.
    #[test]
    fn a_check_answers_as_an_unwrap_and_leaves_the_file_as_it_was() {
        let check = |path: &str, secret: &tacky_keyring_secret_t, dek: &[u8; 32]| unsafe { tacky_keyring_check(s(path), secret, dek.as_ptr()) };
        let (p, path) = temp("check");
        let (_, dek) = new(&path, &passphrase("pp"), false);
        assert_eq!(unsafe { tacky_keyring_set_slot(s(&path), &pin_device("1234", &DEVICE), dek.as_ptr()) }, TACKY_KEYRING_OK);
        let before = std::fs::read(&p).unwrap();

        assert_eq!(check(&path, &passphrase("pp"), &dek), TACKY_KEYRING_OK);
        assert_eq!(check(&path, &pin_device("1234", &DEVICE), &dek), TACKY_KEYRING_OK);
        assert_eq!(check(&path, &passphrase("no"), &dek), TACKY_KEYRING_E_WRONG_SECRET);
        assert_eq!(check(&path, &pin_device("0000", &DEVICE), &dek), TACKY_KEYRING_E_WRONG_SECRET);
        assert_eq!(check(&path, &passphrase("pp"), &[7u8; 32]), TACKY_KEYRING_E_WRONG_SECRET, "another key's slot");
        assert_eq!(check(&path, &pin("1234"), &dek), TACKY_KEYRING_E_ARG, "a bound slot, the pin alone");
        assert_eq!(check(&path, &device(&DEVICE), &dek), TACKY_KEYRING_E_ARG, "no such slot");
        assert_eq!(unsafe { tacky_keyring_check(s(&path), &passphrase("pp"), ptr::null()) }, TACKY_KEYRING_E_ARG);
        assert_eq!(std::fs::read(&p).unwrap(), before);

        // A format 1 file, which an unwrap brings up to date.
        use base64::Engine as _;
        let b64 = |b: &[u8]| base64::engine::general_purpose::STANDARD.encode(b);
        let (nonce, mut sealed, mut sealed_len) = ([3u8; 24], ptr::null_mut(), 0);
        let code = unsafe { tacky_keyring_seal(DEVICE.as_ptr(), nonce.as_ptr(), b"device".as_ptr(), 6, dek.as_ptr(), 32, &mut sealed, &mut sealed_len) };
        assert_eq!(code, TACKY_KEYRING_OK);
        let wrapped = b64(unsafe { std::slice::from_raw_parts(sealed, sealed_len) });
        unsafe { tacky_keyring_free(sealed, sealed_len) };
        let old = format!(
            r#"{{"version": 1, "autolock": null, "slots": {{"device": {{"kdf": {{"kind": "none"}}, "nonce": "{}", "wrapped": "{wrapped}"}}}}}}"#,
            b64(&nonce)
        );
        std::fs::write(&p, &old).unwrap();
        assert_eq!(check(&path, &device(&DEVICE), &dek), TACKY_KEYRING_OK);
        assert_eq!(std::fs::read_to_string(&p).unwrap(), old);
        assert_eq!(unwrap(&path, &device(&DEVICE)).1, dek);
        assert_ne!(std::fs::read_to_string(&p).unwrap(), old, "an unwrap does");
        let _ = std::fs::remove_file(&p);
    }

    #[test]
    fn the_primitives_round_trip_and_tampering_is_its_own_code() {
        let (mut key, mut nonce, mut again) = ([0u8; 32], [0u8; 24], [0u8; 32]);
        assert_eq!(unsafe { tacky_keyring_random(key.as_mut_ptr(), 32) }, TACKY_KEYRING_OK);
        assert_eq!(unsafe { tacky_keyring_random(nonce.as_mut_ptr(), 24) }, TACKY_KEYRING_OK);
        assert_eq!(unsafe { tacky_keyring_random(again.as_mut_ptr(), 32) }, TACKY_KEYRING_OK);
        assert_ne!(key, again);
        assert_eq!(unsafe { tacky_keyring_random(ptr::null_mut(), 0) }, TACKY_KEYRING_OK, "nothing to fill");
        assert_eq!(unsafe { tacky_keyring_random(ptr::null_mut(), 1) }, TACKY_KEYRING_E_ARG);

        let (mut sealed, mut sealed_len) = (ptr::null_mut(), 0);
        let plain = b"the plaintext";
        let code = unsafe { tacky_keyring_seal(key.as_ptr(), nonce.as_ptr(), b"label".as_ptr(), 5, plain.as_ptr(), plain.len(), &mut sealed, &mut sealed_len) };
        assert_eq!(code, TACKY_KEYRING_OK);
        assert_eq!(sealed_len, plain.len() + TACKY_KEYRING_TAG_LEN);
        let ct = unsafe { std::slice::from_raw_parts(sealed, sealed_len) }.to_vec();
        unsafe { tacky_keyring_free(sealed, sealed_len) };
        let (mut out, mut out_len) = (ptr::null_mut(), 0);
        let code = unsafe { tacky_keyring_open(key.as_ptr(), nonce.as_ptr(), b"label".as_ptr(), 5, ct.as_ptr(), ct.len(), &mut out, &mut out_len) };
        assert_eq!(code, TACKY_KEYRING_OK);
        assert_eq!(unsafe { std::slice::from_raw_parts(out, out_len) }, plain);
        unsafe { tacky_keyring_free(out, out_len) };
        let (code, msg) = rc(unsafe { tacky_keyring_open(key.as_ptr(), nonce.as_ptr(), b"other".as_ptr(), 5, ct.as_ptr(), ct.len(), &mut out, &mut out_len) });
        assert_eq!((code, msg.as_str()), (TACKY_KEYRING_E_TAMPERED, "the sealed data does not authenticate"));
        assert!(out.is_null() && out_len == 0, "nothing handed out");
        // And the same bytes open with the crate's own function.
        assert_eq!(tacky_keyring::open(&key, &nonce, b"label", &ct).unwrap().as_slice(), plain);
        let code = unsafe { tacky_keyring_seal(ptr::null(), nonce.as_ptr(), ptr::null(), 0, ptr::null(), 0, &mut out, &mut out_len) };
        assert_eq!(rc(code), (TACKY_KEYRING_E_ARG, "key: NULL".to_owned()));
        // An empty message seals to its tag alone.
        let code = unsafe { tacky_keyring_seal(key.as_ptr(), nonce.as_ptr(), ptr::null(), 0, ptr::null(), 0, &mut out, &mut out_len) };
        assert_eq!((code, out_len), (TACKY_KEYRING_OK, TACKY_KEYRING_TAG_LEN));
        unsafe { tacky_keyring_free(out, out_len) };

        // Argon2id: the reference vector at small parameters, `secret` as text.
        let mut k = [0u8; 32];
        let code = unsafe { tacky_keyring_argon2id(s("password"), b"somesalt".as_ptr(), 8, 256, 2, 1, k.as_mut_ptr()) };
        assert_eq!(code, TACKY_KEYRING_OK);
        let hex: String = k.iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(hex, "9dfeb910e80bad0311fee20f9c0e2b12c17987b4cac90c2ef54d5b3021c68bfe");
        let (code, msg) = rc(unsafe { tacky_keyring_argon2id(s("password"), b"somesalt".as_ptr(), 8, 256, 0, 1, k.as_mut_ptr()) });
        assert_eq!(code, TACKY_KEYRING_E_ARG, "{msg}");
        assert!(msg.contains("below what argon2 derives"), "{msg}");
        // 1 GiB and 32 passes are refused before deriving.
        let (code, msg) = rc(unsafe { tacky_keyring_argon2id(s("password"), b"somesalt".as_ptr(), 8, 1024 * 1024, 32, 1, k.as_mut_ptr()) });
        assert_eq!(code, TACKY_KEYRING_E_ARG, "{msg}");
        assert!(msg.contains("beyond what this build derives"), "{msg}");
    }

    /// What a
    /// library writes new slots with is asked of it, so a smoke test of the
    /// library that ships can see it is not `fast-kdf`'s (this test binary
    /// is built with that feature, so it sees the crate's constant).
    #[test]
    fn the_lengths_the_header_states_are_the_crate_s() {
        assert_eq!(TACKY_KEYRING_NONCE_LEN, tacky_keyring::NONCE_LEN);
        assert_eq!(tacky_keyring::seal(&[0; 32], &[0; 24], b"", b"").len(), TACKY_KEYRING_TAG_LEN);
    }

    #[test]
    fn the_argon2_parameters_new_slots_get_are_reported() {
        let a = tacky_keyring::ARGON2;
        let mut p = tacky_keyring_params_t::default();
        assert_eq!(unsafe { tacky_keyring_params(&mut p) }, TACKY_KEYRING_OK);
        assert_eq!(p, tacky_keyring_params_t { m_kib: a.m_kib, t: a.t, p: a.p });
        assert_eq!(unsafe { tacky_keyring_params(ptr::null_mut()) }, TACKY_KEYRING_E_ARG);
    }

    #[test]
    fn a_bad_call_is_an_argument_error_and_names_what() {
        let (p, path) = temp("bad");
        let dev = device(&DEVICE);
        let mut flag = 0;
        let mut dek = [0u8; 32];
        let cases: Vec<((c_int, String), &str)> = vec![
            (rc(unsafe { tacky_keyring_exists(s(""), &mut flag) }), "path: empty"),
            (rc(unsafe { tacky_keyring_exists(s(&path), ptr::null_mut()) }), "exists: NULL"),
            (rc(unsafe { tacky_keyring_exists(tacky_str_t { p: ptr::null(), len: 3 }, &mut flag) }), "path: NULL with a length"),
            (rc(unsafe { tacky_keyring_new(s(&path), ptr::null(), 0, dek.as_mut_ptr()) }), "secret: NULL"),
            (rc(unsafe { tacky_keyring_new(s(&path), &dev, 0, ptr::null_mut()) }), "dek_out: NULL"),
            (rc(unsafe { tacky_keyring_new(s(&path), &tacky_keyring_secret_t { kind: 9, ..dev }, 0, dek.as_mut_ptr()) }), "secret.kind: 9 is not one of TACKY_KEYRING_SECRET_*"),
            (rc(unsafe { tacky_keyring_new(s(&path), &tacky_keyring_secret_t { device: ptr::null(), ..dev }, 0, dek.as_mut_ptr()) }), "secret.device: NULL"),
            (rc(unsafe { tacky_keyring_new(s(&path), &tacky_keyring_secret_t { device: ptr::null(), ..pin_device("1", &DEVICE) }, 0, dek.as_mut_ptr()) }), "secret.device: NULL"),
            (rc(unsafe { tacky_keyring_set_slot(s(&path), &dev, ptr::null()) }), "dek: NULL"),
        ];
        for (got, want) in cases {
            assert_eq!(got, (TACKY_KEYRING_E_ARG, want.to_owned()));
        }
        assert!(!p.exists(), "nothing written by a refused call");
        // Text that is not UTF-8 is refused, the bytes left unnamed.
        let bad = tacky_str_t { p: b"\xff\xfe".as_ptr().cast(), len: 2 };
        let code = unsafe { tacky_keyring_new(s(&path), &tacky_keyring_secret_t { text: bad, ..passphrase("") }, 0, dek.as_mut_ptr()) };
        assert_eq!(code, TACKY_KEYRING_E_ARG);
        assert!(last().starts_with("secret.text: not UTF-8"), "{}", last());
        let (mut v, mut out, mut len) = (0, ptr::null_mut(), 0);
        assert_eq!(unsafe { tacky_keyring_unwrap(s(&path), &dev, dek.as_mut_ptr(), ptr::null_mut()) }, TACKY_KEYRING_E_ARG);
        assert_eq!(unsafe { tacky_keyring_unwrap(s(&path), &dev, ptr::null_mut(), &mut v) }, TACKY_KEYRING_E_ARG);
        assert_eq!(unsafe { tacky_keyring_open(dek.as_ptr(), dek.as_ptr(), ptr::null(), 0, ptr::null(), 1, &mut out, &mut len) }, TACKY_KEYRING_E_ARG);
        assert_eq!(last(), "sealed: NULL");
        assert_eq!(unsafe { tacky_keyring_open(dek.as_ptr(), dek.as_ptr(), ptr::null(), 0, ptr::null(), 0, ptr::null_mut(), &mut len) }, TACKY_KEYRING_E_ARG);
        // A free of NULL is a no-op.
        unsafe { tacky_keyring_free(ptr::null_mut(), 0) };
    }

    #[test]
    fn a_null_out_pointer_is_named_by_info_argon2_and_seal() {
        let (_p, path) = temp("nullout");
        let key = [7u8; 32];
        let nonce = [1u8; 24];
        let salt = [2u8; 16];
        let mut len = 0;
        let cases = [
            (rc(unsafe { tacky_keyring_info(s(&path), ptr::null_mut()) }), "out: NULL"),
            (rc(unsafe { tacky_keyring_argon2id(s("pw"), salt.as_ptr(), salt.len(), 8, 1, 1, ptr::null_mut()) }), "key_out: NULL"),
            (rc(unsafe { tacky_keyring_seal(key.as_ptr(), nonce.as_ptr(), ptr::null(), 0, ptr::null(), 0, ptr::null_mut(), &mut len) }), "out: NULL"),
        ];
        for (got, want) in cases {
            assert_eq!(got, (TACKY_KEYRING_E_ARG, want.to_owned()));
        }
    }

    #[test]
    fn a_slot_name_the_abi_does_not_know_adds_no_bit() {
        assert_eq!(slot_bits(&["bogus"]), 0);
        assert_eq!(slot_bits(&[tacky_keyring::SLOT_PIN, "bogus"]), TACKY_KEYRING_SLOT_PIN);
    }
}
