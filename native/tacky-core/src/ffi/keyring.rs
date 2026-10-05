//! The keyring: a C ABI over `tacky-keyring` (LOCALSTORE.md §3).
//!
//! One stateless call. There is no handle: every method names the `.keys`
//! file by path, reads it, does one thing and (for the writing methods)
//! saves it atomically, so the Tcl binding (`ext/tackykeyring`) is a few
//! lines around [`tacky_keyring_call`]. The store the file belongs to is
//! the host's (Tcl over the `sqlite3` package); what crosses here is the
//! DEK the host keys it with, and the primitives the sealed XEP-0227 backup
//! is written with.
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
//! | `unwrap` | `{path, secret}` | `{dek}`, or `E_WRONG_SECRET`; a keyring without a key check gets one, best effort |
//! | `set_slot` | `{path, secret, dek}` | `{}`: wrap `dek` under `secret` in the slot it names, replacing what was there. Refused (`E_ARG`) when `dek` is not the key the keyring already wraps (its key check; a keyring from before the check records it at its next `unwrap`) |
//! | `clear_slot` | `{path, slot}` | `{}`; refuses the last slot (`E_ARG`), as `Keyring::clear_slot` does |
//! | `set_autolock` | `{path, seconds}` | `{}` |
//! | `set_pending_rekey` | `{path, pending}` | `{}` |
//! | `delete` | `{path}` | `{}` (a missing file is not an error) |
//! | `argon2id` | `{secret, salt, m, t, p}` | `{key}`: `secret` is text, `salt` bytes, `m` in KiB |
//! | `seal` | `{key, nonce, aad, plain}` | `{sealed}` (XChaCha20-Poly1305; `key` 32 bytes, `nonce` 24) |
//! | `open` | `{key, nonce, aad, sealed}` | `{plain}`, or `E_TAMPERED` |
//! | `random` | `{n}` | `{bytes}` |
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

fn str_arg<'a>(args: &'a Value, key: &str) -> Result<&'a str, CallError> {
    args.get(key).and_then(Value::as_str).ok_or_else(|| arg_err(format!("missing argument: {key} (a string)")))
}

fn bytes_arg(args: &Value, key: &str) -> Result<Vec<u8>, CallError> {
    let s = args.get(key).and_then(Value::as_str).ok_or_else(|| arg_err(format!("missing argument: {key} (base64)")))?;
    STANDARD.decode(s).map_err(|e| arg_err(format!("{key}: not base64: {e}")))
}

fn fixed<const N: usize>(bytes: Vec<u8>, key: &str) -> Result<[u8; N], CallError> {
    let len = bytes.len();
    bytes.try_into().map_err(|_| arg_err(format!("{key}: {len} bytes, need {N}")))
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
    let device = || bytes_arg(s, "device").and_then(|b| fixed::<32>(b, "secret.device"));
    Ok(match kind {
        "passphrase" => Secret::passphrase(text()?),
        "pin" => Secret::pin(text()?),
        "device" => Secret::key(device()?),
        "pin_device" => Secret::pin_with_device(text()?, device()?),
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
            Ok(json!({"dek": b64(dek.as_bytes())}))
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
            Ok(json!({"dek": b64(dek.as_bytes())}))
        }
        "set_slot" => {
            let mut k = load(path_arg(args)?)?;
            let secret = secret_arg(args)?;
            let dek = Dek::from_bytes(fixed::<32>(bytes_arg(args, "dek")?, "dek")?);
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
            k.set_autolock(u32_arg(args, "seconds")?)?;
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
            Ok(json!({"key": b64(&key)}))
        }
        "seal" => {
            let key = fixed::<32>(bytes_arg(args, "key")?, "key")?;
            let nonce = fixed::<{ tacky_keyring::NONCE_LEN }>(bytes_arg(args, "nonce")?, "nonce")?;
            let aad = bytes_arg(args, "aad")?;
            let plain = bytes_arg(args, "plain")?;
            Ok(json!({"sealed": b64(&tacky_keyring::seal(&key, &nonce, &aad, &plain))}))
        }
        "open" => {
            let key = fixed::<32>(bytes_arg(args, "key")?, "key")?;
            let nonce = fixed::<{ tacky_keyring::NONCE_LEN }>(bytes_arg(args, "nonce")?, "nonce")?;
            let aad = bytes_arg(args, "aad")?;
            let sealed = bytes_arg(args, "sealed")?;
            let plain = tacky_keyring::open(&key, &nonce, &aad, &sealed)?;
            Ok(json!({"plain": b64(&plain)}))
        }
        "random" => {
            let n = args.get("n").and_then(Value::as_u64).ok_or_else(|| arg_err("missing argument: n (a count)"))?;
            let n = usize::try_from(n).ok().filter(|n| *n <= 1 << 20).ok_or_else(|| arg_err("n: at most 1 MiB at a time"))?;
            Ok(json!({"bytes": b64(&tacky_keyring::random(n))}))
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
        let args: Value = match unsafe { CStr::from_ptr(json_in) }.to_str().map_err(|e| e.to_string()).and_then(|s| serde_json::from_str(s).map_err(|e| e.to_string())) {
            Ok(v) => v,
            Err(e) => {
                set_error(format!("json: {e}"));
                return TACKY_KEYRING_E_ARG;
            }
        };
        if !args.is_object() {
            set_error("json: the argument is not an object");
            return TACKY_KEYRING_E_ARG;
        }
        match dispatch(method, &args) {
            Ok(v) => {
                // serde_json never emits a NUL; a value that somehow did is a bug
                // reported, not a truncated document handed out.
                match CString::new(v.to_string()) {
                    Ok(c) => {
                        // SAFETY: per contract.
                        unsafe { *json_out = c.into_raw() };
                        TACKY_KEYRING_OK
                    }
                    Err(e) => {
                        set_error(format!("result contains NUL: {e}"));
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
        s.fill(0);
    })
}

/// The message of the last error on this thread, NUL-terminated; the same
/// slot as `axs_last_error`.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_keyring_last_error() -> *const c_char {
    crate::ffi::axs_last_error()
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
        assert_eq!(ok("unwrap", &format!(r#"{{"path":"{path}","secret":{device}}}"#))["dek"], dek);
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

        // Metadata, readable while locked.
        ok("set_autolock", &format!(r#"{{"path":"{path}","seconds":60}}"#));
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
        assert_eq!(tacky_keyring::open(&k, &n, b"label", &STANDARD.decode(&sealed).unwrap()).unwrap(), b"the plaintext");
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
        assert!(msg.starts_with("key: not base64"), "{msg}");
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
