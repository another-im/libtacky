//! The keyring: a C ABI over `tacky-keyring` (LOCALSTORE.md §3).
//!
//! One stateless call. There is no handle: every method names the `.keys`
//! file by path, reads it, does one thing and (for the writing methods)
//! saves it atomically, so a host's binding is a few lines around
//! [`tacky_keyring_call`]. The store the file belongs to is the host's;
//! what crosses here is the DEK the host keys it with, and the primitives
//! the sealed XEP-0227 backup is written with.
//!
//! # Methods
//!
//! Every `path` is the `.keys` file's path. Bytes are base64 in JSON
//! (standard alphabet, padded, as `tacky_keyring::b64` writes them); text is
//! UTF-8.
//!
//! | method | in | out |
//! |---|---|---|
//! | `exists` | `{path}` | `{exists: bool}` |
//! | `new` | `{path, secret, pending_rekey?}` | `{dek}`: a fresh random DEK wrapped under the one slot, the file written. Refused (`E_ARG`) when a keyring is already there: overwriting it would orphan a store's key. `pending_rekey` (default false) writes the adoption marker with the first slot, so the file is never on disk without it |
//! | `info` | `{path}` | `{slots: [..], hardware: [..], autolock: n, pending_rekey: bool}` |
//! | `unwrap` | `{path, secret}` | `{dek, autolock_verified}`, or `E_WRONG_SECRET`; `E_IO` for a slot that opens to a key other than the one the keyring records (copied from another keyring). `autolock_verified` is false when the delay in the file is not the one last set with the key (edited by hand, or set while locked). The keyring is brought up to date, best effort: a key check and a policy recorded where they are missing, the slot wrapped again when it was written as format 1 or at cheaper Argon2 parameters than this build's |
//! | `set_slot` | `{path, secret, dek}` | `{}`: wrap `dek` under `secret` in the slot it names, replacing what was there. Refused (`E_ARG`) when `dek` is not the key the keyring already wraps (its key check; a keyring from before the check records it at its next `unwrap`) |
//! | `clear_slot` | `{path, slot}` | `{}`; refuses the last slot (`E_ARG`), as `Keyring::clear_slot` does |
//! | `set_autolock` | `{path, seconds, dek?}` | `{}`; with `dek` (refused, `E_ARG`, unless it is the keyring's key) the delay is vouched for, without it it is not |
//! | `set_pending_rekey` | `{path, pending}` | `{}` |
//! | `delete` | `{path}` | `{}` (a missing file is not an error) |
//! | `argon2id` | `{secret, salt, m, t, p}` | `{key}`: `secret` is text, `salt` bytes, `m` in KiB |
//! | `seal` | `{key, nonce, aad, plain}` | `{sealed}` (XChaCha20-Poly1305; `key` 32 bytes, `nonce` 24). The nonce is the caller's, and must never repeat under one key: a repeat gives away the XOR of the two plaintexts and the Poly1305 key, so both can be forged. Draw it from `random` or derive it from a counter that never repeats |
//! | `open` | `{key, nonce, aad, sealed}` | `{plain}`, or `E_TAMPERED` |
//! | `random` | `{n}` | `{bytes}` |
//! | `params` | `{}` | `{argon2: {m_kib, t, p}}`: what this library writes new slots with, 65536/3/1 in every build that ships |
//!
//! A `secret` is `{kind, secret?, device?}`: `kind` is `passphrase`, `pin`,
//! `device` or `pin_device`; `secret` the typed text (not for `device`);
//! `device` 32 bytes the host keeps (for the two device kinds). Every method
//! that reads the file answers `E_IO` when there is none at `path`; `new`
//! is the one that creates it.
//!
//! # Errors
//!
//! [`TACKY_KEYRING_E_ARG`] for a bad call (null, not UTF-8, not JSON, an
//! unknown method, a missing or malformed argument, no such slot, the last
//! slot, Argon2 parameters outside the bounds); [`TACKY_KEYRING_E_IO`] when
//! the file cannot be read, written, or is not a keyring this build reads;
//! [`TACKY_KEYRING_E_WRONG_SECRET`] and [`TACKY_KEYRING_E_TAMPERED`] as the
//! table says; [`TACKY_KEYRING_E_PANIC`] for a panic caught at the boundary.
//! The message is in [`tacky_keyring_last_error`], the crate's shared slot.

use std::ffi::{CStr, CString, c_char, c_int};
use std::path::Path;
use std::ptr;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Value, json};
use tacky_keyring::zeroize::{Zeroize, Zeroizing};
use tacky_keyring::{Dek, Keyring, KeyringError, Secret};

use crate::ffi::set_error;

/// Success.
pub const TACKY_KEYRING_OK: c_int = 0;
/// Bad argument: null pointer, non-UTF-8, malformed JSON, unknown method, a
/// missing or malformed argument, no such slot, the last slot, parameters
/// outside what this build derives with.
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

/// Messages name arguments, slots and paths, never a secret's bytes.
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

type CallResult = Result<Value, CallError>;

fn b64(bytes: &[u8]) -> String {
    STANDARD.encode(bytes)
}

/// `{key: base64 of bytes}`, the string moved into the answer. Not `json!`,
/// which serialises the value it is given into a fresh `Value` (a copy) and
/// drops the original unwiped: the DEK's base64 was left in freed memory by
/// every `unwrap` that way (review of 2026-10-07, S3).
fn answer(key: &str, bytes: &[u8]) -> Value {
    let mut m = serde_json::Map::new();
    m.insert(key.to_owned(), Value::String(b64(bytes)));
    Value::Object(m)
}

fn str_arg<'a>(args: &'a Value, key: &str) -> Result<&'a str, CallError> {
    args.get(key).and_then(Value::as_str).ok_or_else(|| arg_err(format!("missing argument: {key} (a string)")))
}

/// The bytes a base64 argument decodes to, in a buffer wiped when dropped:
/// `dek`, `key`, `plain` and a secret's `device` are among them (review of
/// 2026-10-07, S3). base64 decodes into one allocation of the estimated
/// size and truncates it, so no smaller copy is left behind.
///
/// For the arguments that are secrets the error says which argument and no
/// more: base64's own message names the offending symbol and its offset,
/// a byte of the secret, and reaches the host through
/// `tacky_keyring_last_error` (review of 2026-10-07, nit 9).
fn bytes_arg(args: &Value, key: &str) -> Result<Zeroizing<Vec<u8>>, CallError> {
    let s = args.get(key).and_then(Value::as_str).ok_or_else(|| arg_err(format!("missing argument: {key} (base64)")))?;
    STANDARD.decode(s).map(Zeroizing::new).map_err(|e| {
        if SECRET_ARGS.contains(&key) {
            arg_err(format!("{key}: not base64"))
        } else {
            arg_err(format!("{key}: not base64: {e}"))
        }
    })
}

/// The base64 arguments that carry a secret: a DEK, a key, a plaintext, a
/// device key.
const SECRET_ARGS: [&str; 4] = ["dek", "key", "plain", "device"];

/// A fixed-size argument copied straight from its wiping buffer into a
/// wiping array: no bare `[u8; N]` on the way.
fn fixed<const N: usize>(bytes: &[u8], key: &str) -> Result<Zeroizing<[u8; N]>, CallError> {
    if bytes.len() != N {
        return Err(arg_err(format!("{key}: {} bytes, need {N}", bytes.len())));
    }
    let mut out = Zeroizing::new([0u8; N]);
    out.copy_from_slice(bytes);
    Ok(out)
}

/// Zero every string in `v` where it lies, before `v` is dropped: the call's
/// argument carries the passphrase, PIN, DEK and keys as JSON strings and
/// its result the DEK, a derived key or an opened plaintext as base64, and
/// serde_json frees a `Value`'s strings unwiped (review of 2026-10-07, S3).
/// Object keys are the method's argument names, nothing secret.
fn wipe(v: &mut Value) {
    match v {
        Value::String(s) => s.zeroize(),
        Value::Array(items) => items.iter_mut().for_each(wipe),
        Value::Object(members) => members.values_mut().for_each(wipe),
        Value::Null | Value::Bool(_) | Value::Number(_) => {}
    }
}

/// Counts what a serialiser writes, to size the document before it is made.
struct Counted(usize);

impl std::io::Write for Counted {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.0 += buf.len();
        Ok(buf.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

/// `v` as the NUL-terminated document the caller gets, written into one
/// buffer made at its exact size, NUL included. `v.to_string()` grows its
/// buffer as it writes and `CString::new` may grow it again for the NUL,
/// each growth leaving the smaller copy of the DEK's base64 to the allocator
/// unwiped. An `Err` is a message: serde_json never writes a NUL, and a
/// value that somehow held one is a bug reported, not a truncated document;
/// the bytes are wiped then too.
fn document(v: &Value) -> Result<CString, String> {
    let mut size = Counted(0);
    serde_json::to_writer(&mut size, v).map_err(|e| format!("cannot encode the result: {e}"))?;
    let mut doc = Vec::with_capacity(size.0 + 1);
    serde_json::to_writer(&mut doc, v).map_err(|e| format!("cannot encode the result: {e}"))?;
    doc.push(0);
    CString::from_vec_with_nul(doc).map_err(|e| {
        let msg = format!("result contains NUL: {e}");
        e.into_bytes().zeroize();
        msg
    })
}

fn u32_arg(args: &Value, key: &str) -> Result<u32, CallError> {
    args.get(key)
        .and_then(Value::as_u64)
        .and_then(|n| u32::try_from(n).ok())
        .ok_or_else(|| arg_err(format!("missing argument: {key} (a count)")))
}

fn bool_arg(args: &Value, key: &str) -> Result<bool, CallError> {
    match args.get(key) {
        Some(Value::Bool(b)) => Ok(*b),
        Some(Value::Number(n)) => Ok(n.as_i64().unwrap_or(0) != 0),
        Some(Value::String(s)) if s == "0" || s == "1" || s == "true" || s == "false" => Ok(s == "1" || s == "true"),
        _ => Err(arg_err(format!("missing argument: {key} (a boolean)"))),
    }
}

/// The `secret` object.
fn secret_arg(args: &Value) -> Result<Secret, CallError> {
    let s = args.get("secret").filter(|v| v.is_object()).ok_or_else(|| arg_err("missing argument: secret (an object)"))?;
    let kind = str_arg(s, "kind")?;
    let text = || str_arg(s, "secret").map_err(|_| arg_err(format!("secret: a {kind} secret needs `secret`, its text")));
    let device = || bytes_arg(s, "device").and_then(|b| fixed::<32>(&b, "secret.device"));
    Ok(match kind {
        "passphrase" => Secret::passphrase(text()?),
        "pin" => Secret::pin(text()?),
        // The variants themselves, so the device key stays in its wrapper.
        "device" => Secret::Key(device()?),
        "pin_device" => Secret::PinWithDevice(Zeroizing::new(text()?.as_bytes().to_vec()), device()?),
        other => return Err(arg_err(format!("secret.kind: {other} is not passphrase, pin, device or pin_device"))),
    })
}

fn path_arg(args: &Value) -> Result<&Path, CallError> {
    str_arg(args, "path").map(Path::new)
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

fn dispatch(method: &str, args: &Value) -> CallResult {
    let _guard = if args.get("path").is_some() {
        // A panic under the lock (caught at the boundary) leaves no state
        // behind it worth refusing the next call for.
        Some(FILES.lock().unwrap_or_else(std::sync::PoisonError::into_inner))
    } else {
        None
    };
    match method {
        "exists" => Ok(json!({"exists": Keyring::exists(path_arg(args)?)})),
        "new" => {
            let path = path_arg(args)?;
            if Keyring::exists(path) {
                return Err(arg_err(format!("a keyring exists at {}; delete it first", path.display())));
            }
            let secret = secret_arg(args)?;
            let pending = match args.get("pending_rekey") {
                None | Some(Value::Null) => false,
                Some(_) => bool_arg(args, "pending_rekey")?,
            };
            let dek = Dek::generate();
            let mut k = Keyring::new(path);
            k.set_pending_rekey(pending)?;
            k.set_slot(&secret, &dek)?;
            Ok(answer("dek", dek.as_bytes()))
        }
        "info" => {
            let k = load(path_arg(args)?)?;
            Ok(json!({
                "slots": k.slots(),
                "hardware": k.hardware_slots(),
                "autolock": k.autolock(),
                "pending_rekey": k.pending_rekey(),
            }))
        }
        "unwrap" => {
            // Recording: a keyring from before the key check gets it now,
            // from the one key known to be right, so set_slot can refuse
            // any other from here on.
            let mut k = load(path_arg(args)?)?;
            let dek = k.unwrap_recording(&secret_arg(args)?)?;
            let mut v = answer("dek", dek.as_bytes());
            v["autolock_verified"] = Value::Bool(k.autolock_verified(&dek));
            Ok(v)
        }
        "set_slot" => {
            let mut k = load(path_arg(args)?)?;
            let secret = secret_arg(args)?;
            let dek = Dek::from_zeroizing(fixed::<32>(&bytes_arg(args, "dek")?, "dek")?);
            k.set_slot(&secret, &dek)?;
            Ok(json!({}))
        }
        "clear_slot" => {
            let mut k = load(path_arg(args)?)?;
            k.clear_slot(str_arg(args, "slot")?)?;
            Ok(json!({}))
        }
        "set_autolock" => {
            let mut k = load(path_arg(args)?)?;
            let seconds = u32_arg(args, "seconds")?;
            match args.get("dek") {
                None | Some(Value::Null) => k.set_autolock(seconds)?,
                Some(_) => k.set_autolock_vouched(seconds, &Dek::from_zeroizing(fixed::<32>(&bytes_arg(args, "dek")?, "dek")?))?,
            }
            Ok(json!({}))
        }
        "set_pending_rekey" => {
            let mut k = load(path_arg(args)?)?;
            k.set_pending_rekey(bool_arg(args, "pending")?)?;
            Ok(json!({}))
        }
        "delete" => {
            Keyring::delete(path_arg(args)?)?;
            Ok(json!({}))
        }
        "argon2id" => {
            let secret = str_arg(args, "secret")?;
            let salt = bytes_arg(args, "salt")?;
            let key = tacky_keyring::argon2id(secret.as_bytes(), &salt, u32_arg(args, "m")?, u32_arg(args, "t")?, u32_arg(args, "p")?)?;
            Ok(answer("key", &*key))
        }
        "seal" => {
            let key = fixed::<32>(&bytes_arg(args, "key")?, "key")?;
            let nonce = fixed::<{ tacky_keyring::NONCE_LEN }>(&bytes_arg(args, "nonce")?, "nonce")?;
            let aad = bytes_arg(args, "aad")?;
            let plain = bytes_arg(args, "plain")?;
            Ok(answer("sealed", &tacky_keyring::seal(&key, &nonce, &aad, &plain)))
        }
        "open" => {
            let key = fixed::<32>(&bytes_arg(args, "key")?, "key")?;
            let nonce = fixed::<{ tacky_keyring::NONCE_LEN }>(&bytes_arg(args, "nonce")?, "nonce")?;
            let aad = bytes_arg(args, "aad")?;
            let sealed = bytes_arg(args, "sealed")?;
            let plain = tacky_keyring::open(&key, &nonce, &aad, &sealed)?;
            Ok(answer("plain", &plain))
        }
        "random" => {
            let n = args.get("n").and_then(Value::as_u64).ok_or_else(|| arg_err("missing argument: n (a count)"))?;
            let n = usize::try_from(n).ok().filter(|n| *n <= 1 << 20).ok_or_else(|| arg_err("n: at most 1 MiB at a time"))?;
            Ok(answer("bytes", &Zeroizing::new(tacky_keyring::random(n))))
        }
        "params" => {
            let a = tacky_keyring::ARGON2;
            Ok(json!({"argon2": {"m_kib": a.m_kib, "t": a.t, "p": a.p}}))
        }
        other => Err(arg_err(format!("unknown method: {other}"))),
    }
}

/// Call one keyring method with a JSON argument, receiving a JSON result.
///
/// `method` and `json_in` are NUL-terminated UTF-8. On [`TACKY_KEYRING_OK`]
/// `*json_out` is a NUL-terminated JSON document the caller frees with
/// [`tacky_keyring_free`]; on any other return `*json_out` is null and
/// [`tacky_keyring_last_error`] names the failure. The methods are the
/// module's table.
///
/// # Safety
///
/// `method` and `json_in` must be valid NUL-terminated strings; `json_out`
/// a valid pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_call(method: *const c_char, json_in: *const c_char, json_out: *mut *mut c_char) -> c_int {
    crate::ffi::guarded(TACKY_KEYRING_E_PANIC, || {
        if method.is_null() || json_in.is_null() || json_out.is_null() {
            set_error("null pointer");
            return TACKY_KEYRING_E_ARG;
        }
        // SAFETY: per contract.
        unsafe { *json_out = ptr::null_mut() };
        // SAFETY: NUL-terminated per contract.
        let method = match unsafe { CStr::from_ptr(method) }.to_str() {
            Ok(m) => m,
            Err(_) => {
                set_error("method is not UTF-8");
                return TACKY_KEYRING_E_ARG;
            }
        };
        // SAFETY: NUL-terminated per contract.
        let mut args: Value = match unsafe { CStr::from_ptr(json_in) }.to_str().map_err(|e| e.to_string()).and_then(|s| serde_json::from_str(s).map_err(|e| e.to_string())) {
            Ok(v) => v,
            Err(e) => {
                set_error(format!("json: {e}"));
                return TACKY_KEYRING_E_ARG;
            }
        };
        if !args.is_object() {
            wipe(&mut args);
            set_error("json: the argument is not an object");
            return TACKY_KEYRING_E_ARG;
        }
        let result = dispatch(method, &args);
        // The argument's strings are the passphrase, the PIN, the DEK and
        // the keys; wiped before serde_json frees them. (A string the parser
        // had to unescape went through its scratch buffer first, which is
        // serde_json's and not reached from here.)
        wipe(&mut args);
        match result {
            Ok(mut v) => {
                let doc = document(&v);
                wipe(&mut v);
                match doc {
                    Ok(c) => {
                        // SAFETY: per contract.
                        unsafe { *json_out = c.into_raw() };
                        TACKY_KEYRING_OK
                    }
                    Err(e) => {
                        set_error(e);
                        TACKY_KEYRING_E_PANIC
                    }
                }
            }
            Err(e) => {
                set_error(e.msg);
                e.code
            }
        }
    })
}

/// Free a document from [`tacky_keyring_call`]. Zeroed first: it may carry
/// the DEK.
///
/// # Safety
///
/// `p` must be exactly what `tacky_keyring_call` handed out, freed once, or
/// null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_keyring_free(p: *mut c_char) {
    crate::ffi::guarded_unit(|| {
        if p.is_null() {
            return;
        }
        // SAFETY: from CString::into_raw in tacky_keyring_call, freed once.
        let mut s = unsafe { CString::from_raw(p) }.into_bytes_with_nul();
        // zeroize's volatile writes, not `fill(0)`: a plain store just
        // before the deallocation is a dead store the optimiser may drop.
        s.zeroize();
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
    use std::path::PathBuf;

    fn call(method: &str, args: &str) -> (c_int, Value, String) {
        let m = CString::new(method).unwrap();
        let a = CString::new(args).unwrap();
        let mut out: *mut c_char = ptr::null_mut();
        let rc = unsafe { tacky_keyring_call(m.as_ptr(), a.as_ptr(), &mut out) };
        let (v, msg) = if rc == TACKY_KEYRING_OK {
            assert!(!out.is_null());
            let s = unsafe { CStr::from_ptr(out) }.to_str().unwrap().to_owned();
            unsafe { tacky_keyring_free(out) };
            (serde_json::from_str(&s).unwrap(), String::new())
        } else {
            assert!(out.is_null(), "no document on failure");
            (Value::Null, unsafe { CStr::from_ptr(tacky_keyring_last_error()) }.to_str().unwrap().to_owned())
        };
        (rc, v, msg)
    }

    fn ok(method: &str, args: &str) -> Value {
        let (rc, v, msg) = call(method, args);
        assert_eq!(rc, TACKY_KEYRING_OK, "{method} {args}: {msg}");
        v
    }

    fn fails(method: &str, args: &str) -> (c_int, String) {
        let (rc, _, msg) = call(method, args);
        assert_ne!(rc, TACKY_KEYRING_OK, "{method} {args} succeeded");
        (rc, msg)
    }

    fn temp(tag: &str) -> (PathBuf, String) {
        let mut p = std::env::temp_dir();
        p.push(format!("tacky-keyring-ffi-{}-{tag}.keys", std::process::id()));
        let _ = std::fs::remove_file(&p);
        let s = p.to_str().unwrap().to_owned();
        (p, s)
    }

    const DEVICE: &str = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="; // [1u8; 32]

    /// This test binary's allocator looks at every block freed on a thread
    /// that has armed it for the patterns that thread named, and counts the
    /// blocks that still hold one (review of tacky-crypto and tacky-keyring,
    /// 2026-10-07, S3; the same scanner as tacky-crypto's tests/wipe.rs).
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
    }

    #[global_allocator]
    static ALLOCATOR: scan::Scanning = scan::Scanning;

    /// One call through the C ABI with its document freed by
    /// `tacky_keyring_free`, as a binding makes it, the strings made by the
    /// caller beforehand: what is freed inside is the ABI's alone.
    fn raw_call(m: &CStr, a: &CStr) -> c_int {
        let mut out: *mut c_char = ptr::null_mut();
        let rc = unsafe { tacky_keyring_call(m.as_ptr(), a.as_ptr(), &mut out) };
        unsafe { tacky_keyring_free(out) };
        rc
    }

    /// Review of tacky-crypto and tacky-keyring, 2026-10-07, S3: a call
    /// leaves no copy of the passphrase, the DEK (raw or base64) or an
    /// opened plaintext in the memory it frees -- not in the parsed
    /// argument, the decoded bytes, the answer built nor the document
    /// handed out and freed again.
    #[test]
    fn no_call_leaves_a_secret_it_carried_in_the_memory_it_frees() {
        const PASS: &str = "sentinel-passphrase-123";
        const DEK: [u8; 32] = *b"keyring wipe test sentinel DEK!!";
        const PLAIN: &[u8] = b"sentinel plaintext, opened here";
        let dek64 = STANDARD.encode(DEK);
        // The scanner first: it finds what is left in a block freed as it was.
        assert_eq!(scan::hits_while(&[PASS.as_bytes()], || drop(PASS.to_owned())), vec![1]);
        assert_eq!(scan::hits_while(&[&DEK], || drop(Box::new(DEK))), vec![1]);

        let (p, path) = temp("wipe");
        let mut k = Keyring::new(&p);
        k.set_slot(&Secret::passphrase(PASS), &Dek::from_bytes(DEK)).unwrap();
        let patterns: [&[u8]; 3] = [PASS.as_bytes(), &DEK, dek64.as_bytes()];
        let unwrap = (c"unwrap", CString::new(format!(r#"{{"path":"{path}","secret":{{"kind":"passphrase","secret":"{PASS}"}}}}"#)).unwrap());
        assert_eq!(scan::hits_while(&patterns, || assert_eq!(raw_call(unwrap.0, &unwrap.1), TACKY_KEYRING_OK)), vec![0, 0, 0], "unwrap");
        let set_slot = (c"set_slot", CString::new(format!(r#"{{"path":"{path}","secret":{{"kind":"device","device":"{DEVICE}"}},"dek":"{dek64}"}}"#)).unwrap());
        assert_eq!(scan::hits_while(&patterns, || assert_eq!(raw_call(set_slot.0, &set_slot.1), TACKY_KEYRING_OK)), vec![0, 0, 0], "set_slot");
        // A bad call carrying the same secrets wipes them too.
        let unknown = CString::new(format!(r#"{{"path":"{path}","secret":{{"kind":"passphrase","secret":"{PASS}"}},"dek":"{dek64}","x":["{PASS}"]}}"#)).unwrap();
        let not_object = CString::new(format!(r#"["{PASS}","{dek64}"]"#)).unwrap();
        let refusals = || {
            assert_eq!(raw_call(c"no such method", &unknown), TACKY_KEYRING_E_ARG);
            assert_eq!(raw_call(c"unwrap", &not_object), TACKY_KEYRING_E_ARG);
        };
        assert_eq!(scan::hits_while(&patterns, refusals), vec![0, 0, 0], "refused calls");

        let sealed = STANDARD.encode(tacky_keyring::seal(&DEK, &[3u8; 24], b"", PLAIN));
        let nonce = STANDARD.encode([3u8; 24]);
        let open = (c"open", CString::new(format!(r#"{{"key":"{dek64}","nonce":"{nonce}","aad":"","sealed":"{sealed}"}}"#)).unwrap());
        let plain64 = STANDARD.encode(PLAIN);
        let opened: [&[u8]; 4] = [PLAIN, plain64.as_bytes(), &DEK, dek64.as_bytes()];
        assert_eq!(scan::hits_while(&opened, || assert_eq!(raw_call(open.0, &open.1), TACKY_KEYRING_OK)), vec![0, 0, 0, 0], "open");
        let _ = std::fs::remove_file(&p);
    }

    /// Review of 2026-10-07, S3: the JSON values the call parses and builds
    /// are wiped in place before they are dropped. Each string is looked at
    /// where it lay, after the wipe: `zeroize` keeps a String's buffer
    /// allocated (its capacity), so that is live memory still.
    #[test]
    fn a_wiped_value_has_every_string_zeroed_where_it_lies() {
        let mut v = json!({
            "path": "/x.keys",
            "secret": {"kind": "passphrase", "secret": "correct horse battery staple"},
            "list": ["a DEK's base64", {"deeper": "a device key"}],
            "n": 7,
        });
        let mut spans = Vec::new();
        fn collect(v: &Value, spans: &mut Vec<(*const u8, usize)>) {
            match v {
                Value::String(s) => spans.push((s.as_ptr(), s.len())),
                Value::Array(a) => a.iter().for_each(|x| collect(x, spans)),
                Value::Object(o) => o.values().for_each(|x| collect(x, spans)),
                _ => {}
            }
        }
        collect(&v, &mut spans);
        assert_eq!(spans.len(), 5);
        wipe(&mut v);
        for (at, len) in spans {
            // SAFETY: each String still owns its buffer after zeroize (capacity kept).
            assert!(unsafe { std::slice::from_raw_parts(at, len) }.iter().all(|b| *b == 0));
        }
        assert_eq!(v["secret"]["secret"], "", "and the strings are empty");
        assert_eq!(v["n"], 7, "numbers are no secret");
    }

    /// The document is written once into a buffer of its exact size, NUL
    /// included, so no growth leaves a smaller copy behind; a value with a
    /// NUL in it is refused, not handed out.
    #[test]
    fn a_document_is_made_in_one_buffer_of_its_exact_size() {
        let doc = document(&json!({"dek": "AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA="})).unwrap();
        let bytes = doc.into_bytes_with_nul();
        assert_eq!(bytes.capacity(), bytes.len());
        assert_eq!(&bytes[..], b"{\"dek\":\"AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA=\"}\0");
        // A string with a NUL in it is escaped by serde_json, never written raw.
        assert!(document(&json!({"s": "a\u{0}b"})).is_ok());
    }

    /// The decoded arguments come in wiping wrappers: the DEK, a key, a
    /// device secret and a plaintext are dropped zeroed.
    #[test]
    fn decoded_arguments_are_held_in_wiping_buffers() {
        let args = json!({"dek": STANDARD.encode([9u8; 32]), "short": "AQ=="});
        let dek: Zeroizing<Vec<u8>> = bytes_arg(&args, "dek").unwrap();
        let fixed32: Zeroizing<[u8; 32]> = fixed::<32>(&dek, "dek").unwrap();
        assert_eq!(*fixed32, [9u8; 32]);
        let err = fixed::<32>(&bytes_arg(&args, "short").unwrap(), "short").unwrap_err();
        assert_eq!(err.msg, "short: 1 bytes, need 32");
        let mut z = fixed32;
        z.zeroize();
        assert_eq!(*z, [0u8; 32]);
    }

    #[test]
    fn a_keyring_is_made_read_changed_and_deleted_through_the_abi() {
        let (p, path) = temp("life");
        assert_eq!(ok("exists", &format!(r#"{{"path":"{path}"}}"#)), json!({"exists": false}));
        let (rc, msg) = fails("info", &format!(r#"{{"path":"{path}"}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_IO, "{msg}");
        assert!(msg.starts_with("no keyring at "), "{msg}");

        // A device slot first: no KDF, so the whole cycle is instant.
        let device = format!(r#"{{"kind":"device","device":"{DEVICE}"}}"#);
        let dek = ok("new", &format!(r#"{{"path":"{path}","secret":{device}}}"#))["dek"].as_str().unwrap().to_owned();
        assert_eq!(STANDARD.decode(&dek).unwrap().len(), 32);
        assert_eq!(ok("exists", &format!(r#"{{"path":"{path}"}}"#)), json!({"exists": true}));
        assert_eq!(
            ok("info", &format!(r#"{{"path":"{path}"}}"#)),
            json!({"slots": ["device"], "hardware": [], "autolock": 0, "pending_rekey": false})
        );
        assert_eq!(
            ok("unwrap", &format!(r#"{{"path":"{path}","secret":{device}}}"#)),
            json!({"dek": dek, "autolock_verified": true})
        );
        // A second `new` would orphan the store's key.
        let (rc, msg) = fails("new", &format!(r#"{{"path":"{path}","secret":{device}}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_ARG, "{msg}");
        assert!(msg.contains("delete it first"), "{msg}");

        // A wrong device key is the wrong-secret code, not tampering.
        let other = r#"{"kind":"device","device":"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI="}"#;
        let (rc, msg) = fails("unwrap", &format!(r#"{{"path":"{path}","secret":{other}}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_WRONG_SECRET, "{msg}");
        assert_eq!(msg, "storage key is incorrect");
        // A slot that is not there is named, as an argument error.
        let (rc, msg) = fails("unwrap", &format!(r#"{{"path":"{path}","secret":{{"kind":"pin","secret":"1234"}}}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_ARG, "{msg}");
        assert_eq!(msg, "no pin slot");

        // A second slot with the same DEK, then the first is cleared.
        ok("set_slot", &format!(r#"{{"path":"{path}","secret":{other},"dek":"{dek}"}}"#));
        let (rc, msg) = fails("set_slot", &format!(r#"{{"path":"{path}","secret":{other},"dek":"c2hvcnQ="}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_ARG, "{msg}");
        assert_eq!(msg, "dek: 5 bytes, need 32");
        // A key that is not this keyring's -- a stale one, another
        // profile's -- is refused rather than wrapped.
        let stranger = STANDARD.encode([9u8; 32]);
        let (rc, msg) = fails("set_slot", &format!(r#"{{"path":"{path}","secret":{other},"dek":"{stranger}"}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_ARG, "{msg}");
        assert_eq!(msg, "the key given is not the one this keyring wraps");
        assert_eq!(ok("unwrap", &format!(r#"{{"path":"{path}","secret":{other}}}"#))["dek"], dek);
        let (rc, msg) = fails("clear_slot", &format!(r#"{{"path":"{path}","slot":"pin"}}"#));
        assert_eq!((rc, msg.as_str()), (TACKY_KEYRING_E_ARG, "no pin slot"));
        // The device slot is the only one (the second write replaced it in
        // the same slot), so clearing it is refused.
        let (rc, msg) = fails("clear_slot", &format!(r#"{{"path":"{path}","slot":"device"}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_ARG, "{msg}");
        assert!(msg.contains("only way to unlock"), "{msg}");
        // With a second way in, the device slot goes.
        let pass = r#"{"kind":"passphrase","secret":"correct horse"}"#;
        ok("set_slot", &format!(r#"{{"path":"{path}","secret":{pass},"dek":"{dek}"}}"#));
        assert_eq!(ok("clear_slot", &format!(r#"{{"path":"{path}","slot":"device"}}"#)), json!({}));
        assert_eq!(ok("info", &format!(r#"{{"path":"{path}"}}"#))["slots"], json!(["passphrase"]));
        assert_eq!(ok("unwrap", &format!(r#"{{"path":"{path}","secret":{pass}}}"#))["dek"], dek);

        // Metadata, readable while locked; a delay set without the key is
        // not vouched for, one set with it is, and a stranger's key is refused.
        ok("set_autolock", &format!(r#"{{"path":"{path}","seconds":60}}"#));
        assert_eq!(ok("unwrap", &format!(r#"{{"path":"{path}","secret":{pass}}}"#))["autolock_verified"], false);
        ok("set_autolock", &format!(r#"{{"path":"{path}","seconds":60,"dek":"{dek}"}}"#));
        assert_eq!(ok("unwrap", &format!(r#"{{"path":"{path}","secret":{pass}}}"#))["autolock_verified"], true);
        let (rc, msg) = fails("set_autolock", &format!(r#"{{"path":"{path}","seconds":5,"dek":"{stranger}"}}"#));
        assert_eq!((rc, msg.as_str()), (TACKY_KEYRING_E_ARG, "the key given is not the one this keyring wraps"));
        ok("set_pending_rekey", &format!(r#"{{"path":"{path}","pending":true}}"#));
        let info = ok("info", &format!(r#"{{"path":"{path}"}}"#));
        assert_eq!(info["autolock"], 60);
        assert_eq!(info["pending_rekey"], true);
        ok("set_pending_rekey", &format!(r#"{{"path":"{path}","pending":"0"}}"#));
        assert_eq!(ok("info", &format!(r#"{{"path":"{path}"}}"#))["pending_rekey"], false);

        ok("delete", &format!(r#"{{"path":"{path}"}}"#));
        assert!(!p.exists());
        ok("delete", &format!(r#"{{"path":"{path}"}}"#));
        assert_eq!(ok("exists", &format!(r#"{{"path":"{path}"}}"#)), json!({"exists": false}));
    }

    /// The file the ABI writes is the file the crate writes: one made by
    /// either unwraps through the other, hardware binding included.
    #[test]
    fn the_abi_and_the_crate_read_each_others_files() {
        let (p, path) = temp("compat");
        let pin_device = format!(r#"{{"kind":"pin_device","secret":"482913","device":"{DEVICE}"}}"#);
        let dek = ok("new", &format!(r#"{{"path":"{path}","secret":{pin_device},"pending_rekey":true}}"#))["dek"].as_str().unwrap().to_owned();
        let dek_bytes: [u8; 32] = STANDARD.decode(&dek).unwrap().try_into().unwrap();

        let k = Keyring::load(&p).unwrap().expect("written");
        assert_eq!(k.slots(), vec!["pin"]);
        assert_eq!(k.hardware_slots(), vec!["pin"]);
        assert!(k.pending_rekey(), "the marker landed with the first slot");
        assert_eq!(k.unwrap(&Secret::pin_with_device("482913", [1u8; 32])).unwrap().as_bytes(), &dek_bytes);
        assert_eq!(
            ok("info", &format!(r#"{{"path":"{path}"}}"#)),
            json!({"slots": ["pin"], "hardware": ["pin"], "autolock": 900, "pending_rekey": true})
        );
        // The PIN alone is refused by name, not as a wrong secret.
        let (rc, msg) = fails("unwrap", &format!(r#"{{"path":"{path}","secret":{{"kind":"pin","secret":"482913"}}}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_ARG, "{msg}");
        assert!(msg.contains("bound to this device"), "{msg}");

        // The crate adds a slot; the ABI unwraps it.
        let mut k = k;
        k.set_slot(&Secret::key([1u8; 32]), &Dek::from_bytes(dek_bytes)).unwrap();
        let device = format!(r#"{{"kind":"device","device":"{DEVICE}"}}"#);
        assert_eq!(ok("unwrap", &format!(r#"{{"path":"{path}","secret":{device}}}"#))["dek"], dek);
        let _ = std::fs::remove_file(&p);
    }

    #[test]
    fn calls_on_one_keyring_from_two_threads_neither_fail_nor_lose_a_change() {
        let (p, path) = temp("threads");
        let device = format!(r#"{{"kind":"device","device":"{DEVICE}"}}"#);
        ok("new", &format!(r#"{{"path":"{path}","secret":{device}}}"#));
        let a = {
            let path = path.clone();
            std::thread::spawn(move || {
                (0..50u32)
                    .filter(|i| call("set_autolock", &format!(r#"{{"path":"{path}","seconds":{i}}}"#)).0 != TACKY_KEYRING_OK)
                    .count()
            })
        };
        let b = {
            let path = path.clone();
            std::thread::spawn(move || {
                (0..50u32)
                    .filter(|i| call("set_pending_rekey", &format!(r#"{{"path":"{path}","pending":{}}}"#, i % 2 == 1)).0 != TACKY_KEYRING_OK)
                    .count()
            })
        };
        assert_eq!((a.join().unwrap(), b.join().unwrap()), (0, 0), "every call succeeded");
        let info = ok("info", &format!(r#"{{"path":"{path}"}}"#));
        assert_eq!((info["autolock"].clone(), info["pending_rekey"].clone()), (json!(49), json!(true)), "each thread's last change stands");
        let _ = std::fs::remove_file(&p);
    }

    #[test]
    fn a_passphrase_slot_derives_and_a_wrong_passphrase_is_wrong_secret() {
        let (p, path) = temp("passphrase");
        let dek = ok("new", &format!(r#"{{"path":"{path}","secret":{{"kind":"passphrase","secret":"correct horse"}}}}"#))["dek"].clone();
        assert_eq!(ok("unwrap", &format!(r#"{{"path":"{path}","secret":{{"kind":"passphrase","secret":"correct horse"}}}}"#))["dek"], dek);
        let (rc, _) = fails("unwrap", &format!(r#"{{"path":"{path}","secret":{{"kind":"passphrase","secret":"correct hoarse"}}}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_WRONG_SECRET);
        // A file that is not a keyring is an I/O-class failure, not an argument.
        std::fs::write(&p, b"{\"version\": 7, \"slots\": {}}").unwrap();
        let (rc, msg) = fails("info", &format!(r#"{{"path":"{path}"}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_IO, "{msg}");
        assert!(msg.contains("keyring format v7"), "{msg}");
        let _ = std::fs::remove_file(&p);
    }

    #[test]
    fn the_primitives_round_trip_and_tampering_is_its_own_code() {
        let key = ok("random", r#"{"n":32}"#)["bytes"].as_str().unwrap().to_owned();
        let nonce = ok("random", r#"{"n":24}"#)["bytes"].as_str().unwrap().to_owned();
        assert_eq!(STANDARD.decode(&key).unwrap().len(), 32);
        assert_ne!(ok("random", r#"{"n":32}"#)["bytes"], key);
        assert_eq!(ok("random", r#"{"n":0}"#), json!({"bytes": ""}));
        let (rc, msg) = fails("random", r#"{"n":2000000}"#);
        assert_eq!(rc, TACKY_KEYRING_E_ARG, "{msg}");

        let plain = b64(b"the plaintext");
        let aad = b64(b"label");
        let sealed = ok("seal", &format!(r#"{{"key":"{key}","nonce":"{nonce}","aad":"{aad}","plain":"{plain}"}}"#))["sealed"].as_str().unwrap().to_owned();
        assert_eq!(STANDARD.decode(&sealed).unwrap().len(), 13 + 16);
        assert_eq!(ok("open", &format!(r#"{{"key":"{key}","nonce":"{nonce}","aad":"{aad}","sealed":"{sealed}"}}"#))["plain"], plain);
        let other_aad = b64(b"other");
        let (rc, msg) = fails("open", &format!(r#"{{"key":"{key}","nonce":"{nonce}","aad":"{other_aad}","sealed":"{sealed}"}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_TAMPERED, "{msg}");
        assert_eq!(msg, "the sealed data does not authenticate");
        // And the same bytes open with the crate's own function.
        let k: [u8; 32] = STANDARD.decode(&key).unwrap().try_into().unwrap();
        let n: [u8; 24] = STANDARD.decode(&nonce).unwrap().try_into().unwrap();
        assert_eq!(tacky_keyring::open(&k, &n, b"label", &STANDARD.decode(&sealed).unwrap()).unwrap().as_slice(), b"the plaintext");
        let (rc, msg) = fails("seal", &format!(r#"{{"key":"{nonce}","nonce":"{nonce}","aad":"","plain":""}}"#));
        assert_eq!((rc, msg.as_str()), (TACKY_KEYRING_E_ARG, "key: 24 bytes, need 32"));

        // Argon2id: the reference vector at small parameters, `secret` as text.
        let salt = b64(b"somesalt");
        let key = ok("argon2id", &format!(r#"{{"secret":"password","salt":"{salt}","m":256,"t":2,"p":1}}"#))["key"].as_str().unwrap().to_owned();
        let hex: String = STANDARD.decode(&key).unwrap().iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(hex, "9dfeb910e80bad0311fee20f9c0e2b12c17987b4cac90c2ef54d5b3021c68bfe");
        let (rc, msg) = fails("argon2id", &format!(r#"{{"secret":"password","salt":"{salt}","m":256,"t":0,"p":1}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_ARG, "{msg}");
        assert!(msg.contains("below what argon2 derives"), "{msg}");
    }

    /// Review of tacky-crypto and tacky-keyring, 2026-10-07, S4: what a
    /// library writes new slots with is asked of it, so a smoke test of the
    /// library that ships can see it is not `fast-kdf`'s (this test binary
    /// is built with that feature, so it sees the crate's constant).
    #[test]
    fn the_argon2_parameters_new_slots_get_are_reported() {
        let a = tacky_keyring::ARGON2;
        assert_eq!(ok("params", "{}"), json!({"argon2": {"m_kib": a.m_kib, "t": a.t, "p": a.p}}));
    }

    #[test]
    fn a_flag_is_a_boolean_a_number_or_one_of_four_words_and_nothing_else() {
        let (_p, path) = temp("flags");
        let device = format!(r#"{{"kind":"device","device":"{DEVICE}"}}"#);
        ok("new", &format!(r#"{{"path":"{path}","secret":{device},"pending_rekey":1}}"#));
        let pending = || ok("info", &format!(r#"{{"path":"{path}"}}"#))["pending_rekey"].clone();
        assert_eq!(pending(), true, "a number other than 0 is true");
        for (flag, want) in [("0", false), ("true", true), ("\"false\"", false), ("\"1\"", true), ("\"true\"", true), ("2", true)] {
            ok("set_pending_rekey", &format!(r#"{{"path":"{path}","pending":{flag}}}"#));
            assert_eq!(pending(), want, "{flag}");
        }
        for flag in [r#""yes""#, "null", "[]"] {
            let (rc, msg) = fails("set_pending_rekey", &format!(r#"{{"path":"{path}","pending":{flag}}}"#));
            assert_eq!((rc, msg.as_str()), (TACKY_KEYRING_E_ARG, "missing argument: pending (a boolean)"), "{flag}");
        }
        let (rc, msg) = fails("set_pending_rekey", &format!(r#"{{"path":"{path}"}}"#));
        assert_eq!((rc, msg.as_str()), (TACKY_KEYRING_E_ARG, "missing argument: pending (a boolean)"));
        assert_eq!(pending(), true, "a refused flag changes nothing");
        ok("delete", &format!(r#"{{"path":"{path}"}}"#));
    }

    #[test]
    fn a_bad_call_is_an_argument_error_and_nothing_is_handed_out() {
        let (rc, msg) = fails("nope", "{}");
        assert_eq!((rc, msg.as_str()), (TACKY_KEYRING_E_ARG, "unknown method: nope"));
        let (rc, msg) = fails("exists", "{}");
        assert_eq!((rc, msg.as_str()), (TACKY_KEYRING_E_ARG, "missing argument: path (a string)"));
        let (rc, msg) = fails("exists", "[]");
        assert_eq!((rc, msg.as_str()), (TACKY_KEYRING_E_ARG, "json: the argument is not an object"));
        let (rc, msg) = fails("exists", "{");
        assert_eq!(rc, TACKY_KEYRING_E_ARG);
        assert!(msg.starts_with("json: "), "{msg}");
        let (rc, msg) = fails("random", r#"{"n":"many"}"#);
        assert_eq!((rc, msg.as_str()), (TACKY_KEYRING_E_ARG, "missing argument: n (a count)"));
        let (rc, msg) = fails("seal", r#"{"key":"not base64!","nonce":"","aad":"","plain":""}"#);
        assert_eq!(rc, TACKY_KEYRING_E_ARG);
        // A secret argument's message names it and not its bytes (review
        // of 2026-10-07, nit 9: base64's message said "Invalid symbol 32,
        // offset 3.", a byte of the key); one that is no secret keeps it.
        assert_eq!(msg, "key: not base64");
        let nonce = STANDARD.encode([0u8; 24]);
        let (rc, msg) = fails("seal", &format!(r#"{{"key":"{DEVICE}","nonce":"{nonce}","aad":"","plain":"s3cr*t"}}"#));
        assert_eq!((rc, msg.as_str()), (TACKY_KEYRING_E_ARG, "plain: not base64"));
        for arg in SECRET_ARGS {
            assert_eq!(bytes_arg(&json!({arg: "s3cr*t"}), arg).unwrap_err().msg, format!("{arg}: not base64"));
        }
        let (rc, msg) = fails("seal", &format!(r#"{{"key":"{DEVICE}","nonce":"A*AA","aad":"","plain":""}}"#));
        assert_eq!(rc, TACKY_KEYRING_E_ARG);
        assert!(msg.starts_with("nonce: not base64: Invalid symbol"), "{msg}");
        let (_, path) = temp("badsecret");
        for (secret, want) in [
            (r#"{"kind":"pin"}"#, "secret: a pin secret needs `secret`, its text"),
            (r#"{"kind":"device"}"#, "missing argument: device (base64)"),
            (r#"{"kind":"device","device":"AQ=="}"#, "secret.device: 1 bytes, need 32"),
            (r#"{"kind":"fingerprint"}"#, "secret.kind: fingerprint is not passphrase, pin, device or pin_device"),
            ("7", "missing argument: secret (an object)"),
        ] {
            let (rc, msg) = fails("new", &format!(r#"{{"path":"{path}","secret":{secret}}}"#));
            assert_eq!((rc, msg.as_str()), (TACKY_KEYRING_E_ARG, want));
        }

        // Nulls, and a method that is not UTF-8.
        let m = CString::new("exists").unwrap();
        let a = CString::new("{}").unwrap();
        let mut out: *mut c_char = ptr::null_mut();
        assert_eq!(unsafe { tacky_keyring_call(ptr::null(), a.as_ptr(), &mut out) }, TACKY_KEYRING_E_ARG);
        assert_eq!(unsafe { tacky_keyring_call(m.as_ptr(), ptr::null(), &mut out) }, TACKY_KEYRING_E_ARG);
        assert_eq!(unsafe { tacky_keyring_call(m.as_ptr(), a.as_ptr(), ptr::null_mut()) }, TACKY_KEYRING_E_ARG);
        assert_eq!(unsafe { CStr::from_ptr(tacky_keyring_last_error()) }.to_str().unwrap(), "null pointer");
        let bad = CString::new([0xffu8, 0xfe].to_vec()).unwrap();
        assert_eq!(unsafe { tacky_keyring_call(bad.as_ptr(), a.as_ptr(), &mut out) }, TACKY_KEYRING_E_ARG);
        assert_eq!(unsafe { CStr::from_ptr(tacky_keyring_last_error()) }.to_str().unwrap(), "method is not UTF-8");
        assert!(out.is_null());
        unsafe { tacky_keyring_free(ptr::null_mut()) };
    }

    #[test]
    fn a_count_that_is_missing_and_a_document_that_is_not_utf8_are_refused() {
        let (p, path) = temp("no-seconds");
        let device = format!(r#"{{"kind":"device","device":"{DEVICE}"}}"#);
        ok("new", &format!(r#"{{"path":"{path}","secret":{device}}}"#));
        let (rc, msg) = fails("set_autolock", &format!(r#"{{"path":"{path}"}}"#));
        assert_eq!((rc, msg.as_str()), (TACKY_KEYRING_E_ARG, "missing argument: seconds (a count)"));
        let _ = std::fs::remove_file(p);
        let m = CString::new("random").unwrap();
        let bad = CString::new(vec![b'{', 0xff, b'}']).unwrap();
        let mut out: *mut c_char = ptr::null_mut();
        assert_eq!(unsafe { tacky_keyring_call(m.as_ptr(), bad.as_ptr(), &mut out) }, TACKY_KEYRING_E_ARG);
        assert!(out.is_null());
        let msg = unsafe { CStr::from_ptr(tacky_keyring_last_error()) }.to_str().unwrap().to_owned();
        assert!(msg.starts_with("json: invalid utf-8"), "{msg}");
    }
}
