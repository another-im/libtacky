//! The C ABI over vodozemac, declared in include/tacky_olm.h; the header is
//! where each function's contract is written down, and the comments here
//! say only how the Rust keeps it.
//!
//! tacky_omemo.h's conventions: every pointer is checked before it becomes a
//! slice or a reference, every result of a length only the call knows lands
//! in a caller's buffer, and no panic crosses the boundary. A call that
//! advances a ratchet or consumes a key does so on a copy (the handle
//! pickled and read back), kept only once its result has been delivered, so
//! a buffer too small changes nothing and the call can be made again.
#![allow(unsafe_code)]

use std::ffi::{CStr, c_char, c_int};
use std::io::{self, Write};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::slice;

use serde::Serialize;
use serde::de::DeserializeOwned;
use vodozemac::megolm::{
    ExportedSessionKey, GroupSession, GroupSessionPickle, InboundGroupSession, InboundGroupSessionPickle,
    MegolmMessage, SessionKey, SessionKeyDecodeError,
};
use vodozemac::olm::{Account, AccountPickle, OlmMessage, PreKeyMessage, Session, SessionPickle};
use vodozemac::sas::{EstablishedSas, Mac, Sas};
use vodozemac::pk_encryption::{Message as PkMessage, PkDecryption, PkEncryption};
use vodozemac::{
    Curve25519PublicKey, Curve25519SecretKey, Ed25519PublicKey, Ed25519SecretKey, Ed25519Signature, base64_decode, base64_encode,
};
use zeroize::{Zeroize, Zeroizing};

use crate::{key_lines, megolm_config, olm_config, recovery_key, recovery_secret};

/// The operating system gave no random bytes. vodozemac panics then, which
/// the boundary reports as [`TACKY_OLM_E_INTERNAL`]; the code is reserved.
pub const TACKY_OLM_E_RANDOM: c_int = -1;
/// Bytes or text that are not what they claim to be: base64 that does not
/// decode, a key of the wrong length, a message or pickle that does not
/// parse, text that is not UTF-8.
pub const TACKY_OLM_E_ENCODING: c_int = -2;
/// A check failed: a MAC, a signature, a key agreement with a key of small
/// order, a pre-key message under another identity than the one named.
pub const TACKY_OLM_E_CRYPTO: c_int = -3;
/// The state does not allow the call: a message whose key is spent or too
/// far ahead, a Megolm index before the session's first, a one-time key the
/// account no longer has, a SAS used out of order.
pub const TACKY_OLM_E_STATE: c_int = -4;
/// A null pointer where something was expected.
pub const TACKY_OLM_E_NULL: c_int = -5;
/// An output buffer too small for the result.
pub const TACKY_OLM_E_LENGTH: c_int = -6;
/// A panic was caught at the boundary.
pub const TACKY_OLM_E_INTERNAL: c_int = -7;

/// The length of a Curve25519 or Ed25519 public key, a session id or a SAS
/// MAC in unpadded base64.
pub const TACKY_OLM_KEY_B64: usize = 43;
/// The length of an Ed25519 signature in unpadded base64.
pub const TACKY_OLM_SIGNATURE_B64: usize = 86;

/// A SAS (`tacky_olm_sas_t`): the ephemeral key until `establish`, the shared
/// secret after it, nothing once a refused key spent it.
pub struct SasHandle(SasState);

enum SasState {
    Fresh(Sas),
    Established(EstablishedSas),
    Spent,
}

impl std::fmt::Debug for SasHandle {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let state = match self.0 {
            SasState::Fresh(_) => "fresh",
            SasState::Established(_) => "established",
            SasState::Spent => "spent",
        };
        f.debug_tuple("SasHandle").field(&state).finish()
    }
}

/// The status of a function body, as the header's codes. Unwind safety is
/// asserted because what a panic interrupts is a copy or a value not yet
/// handed to the caller: handles are written last.
fn run(f: impl FnOnce() -> Result<(), c_int>) -> c_int {
    catch_unwind(AssertUnwindSafe(f)).map_or(TACKY_OLM_E_INTERNAL, |status| status.map_or_else(|code| code, |()| 0))
}

/// The value at `ptr`: a handle.
///
/// # Safety
/// A non-null `ptr` must point to a live `T` for the call.
unsafe fn get<'a, T>(ptr: *const T) -> Result<&'a T, c_int> {
    // SAFETY: by this function's contract.
    unsafe { ptr.as_ref() }.ok_or(TACKY_OLM_E_NULL)
}

/// [`get`] for a place the call writes.
///
/// # Safety
/// A non-null `ptr` must point to a `T` writable and not otherwise borrowed
/// for the call.
unsafe fn get_mut<'a, T>(ptr: *mut T) -> Result<&'a mut T, c_int> {
    // SAFETY: by this function's contract.
    unsafe { ptr.as_mut() }.ok_or(TACKY_OLM_E_NULL)
}

/// `len` bytes at `ptr`; a null pointer is the empty slice when `len` is 0.
///
/// # Safety
/// A non-null `ptr` must be readable for `len` bytes for the call.
unsafe fn bytes<'a>(ptr: *const u8, len: usize) -> Result<&'a [u8], c_int> {
    match (ptr.is_null(), len) {
        (_, 0) => Ok(&[]),
        (true, _) => Err(TACKY_OLM_E_NULL),
        // SAFETY: non-null and readable for `len` bytes by this function's contract.
        (false, _) => Ok(unsafe { slice::from_raw_parts(ptr, len) }),
    }
}

/// [`bytes`] that must be UTF-8 (vodozemac's SAS takes text).
///
/// # Safety
/// As [`bytes`].
unsafe fn text<'a>(ptr: *const u8, len: usize) -> Result<&'a str, c_int> {
    // SAFETY: by this function's contract.
    std::str::from_utf8(unsafe { bytes(ptr, len) }?).map_err(|_| TACKY_OLM_E_ENCODING)
}

/// A NUL-terminated string (the base64 arguments); not UTF-8 is
/// [`TACKY_OLM_E_ENCODING`].
///
/// # Safety
/// A non-null `ptr` must point to a NUL-terminated string readable for the
/// call.
unsafe fn cstr<'a>(ptr: *const c_char) -> Result<&'a str, c_int> {
    if ptr.is_null() {
        return Err(TACKY_OLM_E_NULL);
    }
    // SAFETY: non-null and NUL-terminated by this function's contract.
    unsafe { CStr::from_ptr(ptr) }.to_str().map_err(|_| TACKY_OLM_E_ENCODING)
}

/// A result of a length only the call knows: its length to `*out_len`, and
/// its bytes to `out` when `out_cap` holds them, else
/// [`TACKY_OLM_E_LENGTH`] with only the length written. Both pointers are
/// checked before either is written.
///
/// # Safety
/// A non-null `out` must be writable for `out_cap` bytes and a non-null
/// `out_len` writable.
unsafe fn deliver(result: &[u8], out: *mut u8, out_cap: usize, out_len: *mut usize) -> Result<(), c_int> {
    // SAFETY: by this function's contract.
    let out_len = unsafe { get_mut(out_len) }?;
    if out.is_null() && out_cap > 0 {
        return Err(TACKY_OLM_E_NULL);
    }
    *out_len = result.len();
    if result.len() > out_cap {
        return Err(TACKY_OLM_E_LENGTH);
    }
    if !result.is_empty() {
        // SAFETY: `out` is non-null (out_cap >= len > 0) and writable for `out_cap` bytes.
        unsafe { slice::from_raw_parts_mut(out, result.len()) }.copy_from_slice(result);
    }
    Ok(())
}

/// A fixed-size base64 result (a key, an id, a signature, a MAC): exactly
/// `n` bytes to `out`, no NUL.
///
/// # Safety
/// A non-null `out` must be writable for `n` bytes.
unsafe fn fixed(text: &str, out: *mut c_char, n: usize) -> Result<(), c_int> {
    if out.is_null() {
        return Err(TACKY_OLM_E_NULL);
    }
    let bytes = text.as_bytes();
    // vodozemac's encodings of these values have exactly these lengths;
    // anything else would be a fault of its own.
    assert_eq!(bytes.len(), n, "a base64 value of an unexpected length");
    // SAFETY: `out` is non-null and writable for `n` bytes by this function's contract.
    unsafe { slice::from_raw_parts_mut(out.cast::<u8>(), n) }.copy_from_slice(bytes);
    Ok(())
}

/// A handle for C to hold until it frees it.
fn boxed<T>(value: T) -> *mut T {
    Box::into_raw(Box::new(value))
}

/// Free a handle; NULL is ignored.
///
/// # Safety
/// `ptr` is null or from [`boxed`], and never used again.
unsafe fn free<T>(ptr: *mut T) {
    if !ptr.is_null() {
        // SAFETY: from Box::into_raw, and given up by the caller here.
        drop(unsafe { Box::from_raw(ptr) });
    }
}

/// Counts what serde_json writes, so the pickle's buffer is allocated once
/// at its final size and never reallocated (a reallocation would free a
/// copy of the secrets unwiped).
struct Counter(usize);

impl Write for Counter {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.0 += buf.len();
        Ok(buf.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

/// A pickle as JSON, in a buffer wiped when dropped.
fn to_json<T: Serialize>(pickle: &T) -> Zeroizing<Vec<u8>> {
    // Serialising these structs into memory cannot fail: every field is a
    // byte array, a number, a bool or a sequence of them.
    let mut counter = Counter(0);
    serde_json::to_writer(&mut counter, pickle).expect("a pickle serialises");
    let mut json = Zeroizing::new(Vec::with_capacity(counter.0));
    serde_json::to_writer(&mut *json, pickle).expect("a pickle serialises");
    json
}

/// A pickle from its JSON; anything else is [`TACKY_OLM_E_ENCODING`].
fn from_json<T: DeserializeOwned>(json: &[u8]) -> Result<T, c_int> {
    serde_json::from_slice(json).map_err(|_| TACKY_OLM_E_ENCODING)
}

/// Text handed out and then wiped (a session key, an exported key).
fn wiped(mut text: String) -> Zeroizing<Vec<u8>> {
    let copy = Zeroizing::new(text.as_bytes().to_vec());
    text.zeroize();
    copy
}

fn curve_key(text: &str) -> Result<Curve25519PublicKey, c_int> {
    Curve25519PublicKey::from_base64(text).map_err(|_| TACKY_OLM_E_ENCODING)
}

fn session_key_error(error: SessionKeyDecodeError) -> c_int {
    match error {
        SessionKeyDecodeError::Signature(_) => TACKY_OLM_E_CRYPTO,
        _ => TACKY_OLM_E_ENCODING,
    }
}

// Copies of the handles, through their pickles: vodozemac's types are not
// Clone, and a call that may yet be refused for want of room works on one.
fn account_copy(account: &Account) -> Account {
    Account::from_pickle(account.pickle())
}
fn session_copy(session: &Session) -> Session {
    Session::from_pickle(session.pickle())
}
fn group_copy(group: &GroupSession) -> GroupSession {
    GroupSession::from_pickle(group.pickle())
}
fn inbound_copy(inbound: &InboundGroupSession) -> InboundGroupSession {
    InboundGroupSession::from_pickle(inbound.pickle())
}

// ---- the account -------------------------------------------------------------

/// A new account.
///
/// # Safety
/// As the header states for `tacky_olm_account_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_new(out: *mut *mut Account) -> c_int {
    run(|| {
        // SAFETY: the header asks for a writable handle at `out`.
        let out = unsafe { get_mut(out) }?;
        *out = boxed(Account::new());
        Ok(())
    })
}

/// An account from its pickle.
///
/// # Safety
/// As the header states for `tacky_olm_account_from_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_from_bytes(data: *const u8, len: usize, out: *mut *mut Account) -> c_int {
    run(|| {
        // SAFETY: the header asks for `len` readable bytes at `data` and a writable handle at `out`.
        let (data, out) = unsafe { (bytes(data, len)?, get_mut(out)?) };
        let pickle: AccountPickle = from_json(data)?;
        *out = boxed(Account::from_pickle(pickle));
        Ok(())
    })
}

/// The account's pickle.
///
/// # Safety
/// As the header states for `tacky_olm_account_to_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_to_bytes(account: *const Account, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header asks for a live account, `out_cap` writable bytes at `out` and a writable `out_len`.
    run(|| unsafe { deliver(&to_json(&get(account)?.pickle()), out, out_cap, out_len) })
}

/// Free an account.
///
/// # Safety
/// As the header states for `tacky_olm_account_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_free(account: *mut Account) {
    // SAFETY: the header asks for an account from this ABI, given up here.
    unsafe { free(account) }
}

/// The account's Curve25519 identity key.
///
/// # Safety
/// As the header states for `tacky_olm_account_curve25519`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_curve25519(account: *const Account, out: *mut c_char) -> c_int {
    // SAFETY: the header asks for a live account and 43 writable bytes at `out`.
    run(|| unsafe { fixed(&get(account)?.curve25519_key().to_base64(), out, TACKY_OLM_KEY_B64) })
}

/// The account's Ed25519 identity key.
///
/// # Safety
/// As the header states for `tacky_olm_account_ed25519`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_ed25519(account: *const Account, out: *mut c_char) -> c_int {
    // SAFETY: the header asks for a live account and 43 writable bytes at `out`.
    run(|| unsafe { fixed(&get(account)?.ed25519_key().to_base64(), out, TACKY_OLM_KEY_B64) })
}

/// Sign bytes with the account's Ed25519 key.
///
/// # Safety
/// As the header states for `tacky_olm_account_sign`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_sign(account: *const Account, message: *const u8, len: usize, out: *mut c_char) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live account, `len` readable bytes at `message` and 86 writable bytes at `out`.
        let (account, message) = unsafe { (get(account)?, bytes(message, len)?) };
        if out.is_null() {
            return Err(TACKY_OLM_E_NULL);
        }
        // SAFETY: as above.
        unsafe { fixed(&account.sign(message).to_base64(), out, TACKY_OLM_SIGNATURE_B64) }
    })
}

/// Generate one-time keys.
///
/// # Safety
/// As the header states for `tacky_olm_account_generate_one_time_keys`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_generate_one_time_keys(account: *mut Account, count: usize) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live account no one else uses during the call.
        let account = unsafe { get_mut(account) }?;
        account.generate_one_time_keys(count);
        Ok(())
    })
}

/// The unpublished one-time keys, as lines.
///
/// # Safety
/// As the header states for `tacky_olm_account_one_time_keys`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_one_time_keys(account: *const Account, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header asks for a live account, `out_cap` writable bytes at `out` and a writable `out_len`.
    run(|| unsafe { deliver(key_lines(&get(account)?.one_time_keys()).as_bytes(), out, out_cap, out_len) })
}

/// Generate a fallback key.
///
/// # Safety
/// As the header states for `tacky_olm_account_generate_fallback_key`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_generate_fallback_key(account: *mut Account) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live account no one else uses during the call.
        unsafe { get_mut(account) }?.generate_fallback_key();
        Ok(())
    })
}

/// The unpublished fallback key, as a line, or nothing.
///
/// # Safety
/// As the header states for `tacky_olm_account_fallback_key`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_fallback_key(account: *const Account, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header asks for a live account, `out_cap` writable bytes at `out` and a writable `out_len`.
    run(|| unsafe { deliver(key_lines(&get(account)?.fallback_key()).as_bytes(), out, out_cap, out_len) })
}

/// Forget the previous fallback key.
///
/// # Safety
/// As the header states for `tacky_olm_account_forget_fallback_key`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_forget_fallback_key(account: *mut Account) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live account no one else uses during the call.
        unsafe { get_mut(account) }?.forget_fallback_key();
        Ok(())
    })
}

/// Mark the one-time and fallback keys published.
///
/// # Safety
/// As the header states for `tacky_olm_account_mark_published`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_mark_published(account: *mut Account) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live account no one else uses during the call.
        unsafe { get_mut(account) }?.mark_keys_as_published();
        Ok(())
    })
}

/// How many one-time keys the server should hold at most; 0 for NULL.
///
/// # Safety
/// As the header states for `tacky_olm_account_max_one_time_keys`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_account_max_one_time_keys(account: *const Account) -> usize {
    // SAFETY: the header asks for a live account or NULL.
    unsafe { account.as_ref() }.map_or(0, Account::max_number_of_one_time_keys)
}

// ---- Olm sessions ----------------------------------------------------------

/// A session to a device from its identity key and a claimed one-time key.
///
/// # Safety
/// As the header states for `tacky_olm_session_outbound`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_session_outbound(
    account: *mut Account,
    their_identity: *const c_char,
    their_one_time: *const c_char,
    out: *mut *mut Session,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live account, two strings and a writable handle at `out`.
        let (account, identity, one_time, out) =
            unsafe { (get(account)?, cstr(their_identity)?, cstr(their_one_time)?, get_mut(out)?) };
        let (identity, one_time) = (curve_key(identity)?, curve_key(one_time)?);
        let session = account.create_outbound_session(olm_config(), identity, one_time).map_err(|_| TACKY_OLM_E_CRYPTO)?;
        *out = boxed(session);
        Ok(())
    })
}

/// A session from a pre-key message, and the message's plaintext.
///
/// # Safety
/// As the header states for `tacky_olm_session_inbound`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_session_inbound(
    account: *mut Account,
    their_identity: *const c_char,
    prekey_body: *const c_char,
    out: *mut *mut Session,
    plain: *mut u8,
    plain_cap: usize,
    plain_len: *mut usize,
) -> c_int {
    use vodozemac::olm::SessionCreationError as E;
    run(|| {
        // SAFETY: the header asks for a live account, two strings and a writable handle at `out`.
        let (account, identity, body, out) = unsafe { (get_mut(account)?, cstr(their_identity)?, cstr(prekey_body)?, get_mut(out)?) };
        let identity = curve_key(identity)?;
        let message = PreKeyMessage::from_base64(body).map_err(|_| TACKY_OLM_E_ENCODING)?;
        let mut copy = account_copy(account);
        let created = copy.create_inbound_session(olm_config(), identity, &message).map_err(|error| match error {
            E::MissingOneTimeKey(_) => TACKY_OLM_E_STATE,
            E::MismatchedSessionConfig { .. } => TACKY_OLM_E_ENCODING,
            E::MismatchedIdentityKey(..) | E::Decryption(_) | E::NonContributoryKey => TACKY_OLM_E_CRYPTO,
        })?;
        let plaintext = Zeroizing::new(created.plaintext);
        // SAFETY: the header asks for `plain_cap` writable bytes at `plain` and a writable `plain_len`.
        unsafe { deliver(&plaintext, plain, plain_cap, plain_len) }?;
        *account = copy;
        *out = boxed(created.session);
        Ok(())
    })
}

/// The session's id.
///
/// # Safety
/// As the header states for `tacky_olm_session_id`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_session_id(session: *const Session, out: *mut c_char) -> c_int {
    // SAFETY: the header asks for a live session and 43 writable bytes at `out`.
    run(|| unsafe { fixed(&get(session)?.session_id(), out, TACKY_OLM_KEY_B64) })
}

/// Encrypt for the peer.
///
/// # Safety
/// As the header states for `tacky_olm_session_encrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_session_encrypt(
    session: *mut Session,
    plain: *const u8,
    len: usize,
    kind: *mut c_int,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live session, `len` readable bytes at `plain` and a writable `kind`.
        let (session, plain, kind) = unsafe { (get_mut(session)?, bytes(plain, len)?, get_mut(kind)?) };
        let mut copy = session_copy(session);
        let message = copy.encrypt(plain).map_err(|_| TACKY_OLM_E_CRYPTO)?;
        let (message_type, ciphertext) = message.to_parts();
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(base64_encode(ciphertext).as_bytes(), out, out_cap, out_len) }?;
        *kind = if message_type == 0 { 0 } else { 1 };
        *session = copy;
        Ok(())
    })
}

/// Decrypt a message from the peer.
///
/// # Safety
/// As the header states for `tacky_olm_session_decrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_session_decrypt(
    session: *mut Session,
    kind: c_int,
    body: *const c_char,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    use vodozemac::olm::DecryptionError as E;
    run(|| {
        // SAFETY: the header asks for a live session and a string at `body`.
        let (session, body) = unsafe { (get_mut(session)?, cstr(body)?) };
        let kind = usize::try_from(kind).map_err(|_| TACKY_OLM_E_ENCODING)?;
        let ciphertext = base64_decode(body).map_err(|_| TACKY_OLM_E_ENCODING)?;
        let message = OlmMessage::from_parts(kind, &ciphertext).map_err(|_| TACKY_OLM_E_ENCODING)?;
        let mut copy = session_copy(session);
        let plaintext = Zeroizing::new(copy.decrypt(&message).map_err(|error| match error {
            E::MissingMessageKey(_) | E::TooBigMessageGap(..) => TACKY_OLM_E_STATE,
            _ => TACKY_OLM_E_CRYPTO,
        })?);
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(&plaintext, out, out_cap, out_len) }?;
        *session = copy;
        Ok(())
    })
}

/// 1 once the session has decrypted a message, else 0 (and for NULL).
///
/// # Safety
/// As the header states for `tacky_olm_session_has_received`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_session_has_received(session: *const Session) -> c_int {
    // SAFETY: the header asks for a live session or NULL.
    c_int::from(unsafe { session.as_ref() }.is_some_and(Session::has_received_message))
}

/// The session's pickle.
///
/// # Safety
/// As the header states for `tacky_olm_session_to_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_session_to_bytes(session: *const Session, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header asks for a live session, `out_cap` writable bytes at `out` and a writable `out_len`.
    run(|| unsafe { deliver(&to_json(&get(session)?.pickle()), out, out_cap, out_len) })
}

/// A session from its pickle.
///
/// # Safety
/// As the header states for `tacky_olm_session_from_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_session_from_bytes(data: *const u8, len: usize, out: *mut *mut Session) -> c_int {
    run(|| {
        // SAFETY: the header asks for `len` readable bytes at `data` and a writable handle at `out`.
        let (data, out) = unsafe { (bytes(data, len)?, get_mut(out)?) };
        let pickle: SessionPickle = from_json(data)?;
        *out = boxed(Session::from_pickle(pickle));
        Ok(())
    })
}

/// Free a session.
///
/// # Safety
/// As the header states for `tacky_olm_session_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_session_free(session: *mut Session) {
    // SAFETY: the header asks for a session from this ABI, given up here.
    unsafe { free(session) }
}

// ---- Megolm, outbound --------------------------------------------------------

/// A new outbound group session.
///
/// # Safety
/// As the header states for `tacky_olm_group_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_group_new(out: *mut *mut GroupSession) -> c_int {
    run(|| {
        // SAFETY: the header asks for a writable handle at `out`.
        let out = unsafe { get_mut(out) }?;
        *out = boxed(GroupSession::new(megolm_config()));
        Ok(())
    })
}

/// The group session's id.
///
/// # Safety
/// As the header states for `tacky_olm_group_id`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_group_id(group: *const GroupSession, out: *mut c_char) -> c_int {
    // SAFETY: the header asks for a live group session and 43 writable bytes at `out`.
    run(|| unsafe { fixed(&get(group)?.session_id(), out, TACKY_OLM_KEY_B64) })
}

/// The session key at the current index, for `m.room_key`.
///
/// # Safety
/// As the header states for `tacky_olm_group_session_key`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_group_session_key(group: *const GroupSession, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header asks for a live group session, `out_cap` writable bytes at `out` and a writable `out_len`.
    run(|| unsafe { deliver(&wiped(get(group)?.session_key().to_base64()), out, out_cap, out_len) })
}

/// Encrypt for the room.
///
/// # Safety
/// As the header states for `tacky_olm_group_encrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_group_encrypt(
    group: *mut GroupSession,
    plain: *const u8,
    len: usize,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live group session and `len` readable bytes at `plain`.
        let (group, plain) = unsafe { (get_mut(group)?, bytes(plain, len)?) };
        let mut copy = group_copy(group);
        let message = copy.encrypt(plain);
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(message.to_base64().as_bytes(), out, out_cap, out_len) }?;
        *group = copy;
        Ok(())
    })
}

/// The index the next message will have; 0 for NULL.
///
/// # Safety
/// As the header states for `tacky_olm_group_index`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_group_index(group: *const GroupSession) -> u32 {
    // SAFETY: the header asks for a live group session or NULL.
    unsafe { group.as_ref() }.map_or(0, GroupSession::message_index)
}

/// The group session's pickle.
///
/// # Safety
/// As the header states for `tacky_olm_group_to_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_group_to_bytes(group: *const GroupSession, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header asks for a live group session, `out_cap` writable bytes at `out` and a writable `out_len`.
    run(|| unsafe { deliver(&to_json(&get(group)?.pickle()), out, out_cap, out_len) })
}

/// A group session from its pickle.
///
/// # Safety
/// As the header states for `tacky_olm_group_from_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_group_from_bytes(data: *const u8, len: usize, out: *mut *mut GroupSession) -> c_int {
    run(|| {
        // SAFETY: the header asks for `len` readable bytes at `data` and a writable handle at `out`.
        let (data, out) = unsafe { (bytes(data, len)?, get_mut(out)?) };
        let pickle: GroupSessionPickle = from_json(data)?;
        *out = boxed(GroupSession::from_pickle(pickle));
        Ok(())
    })
}

/// Free a group session.
///
/// # Safety
/// As the header states for `tacky_olm_group_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_group_free(group: *mut GroupSession) {
    // SAFETY: the header asks for a group session from this ABI, given up here.
    unsafe { free(group) }
}

// ---- Megolm, inbound ---------------------------------------------------------

/// An inbound group session from an `m.room_key`'s session key.
///
/// # Safety
/// As the header states for `tacky_olm_inbound_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_inbound_new(session_key: *const c_char, out: *mut *mut InboundGroupSession) -> c_int {
    run(|| {
        // SAFETY: the header asks for a string and a writable handle at `out`.
        let (key, out) = unsafe { (cstr(session_key)?, get_mut(out)?) };
        let key = SessionKey::from_base64(key).map_err(session_key_error)?;
        *out = boxed(InboundGroupSession::new(&key, megolm_config()));
        Ok(())
    })
}

/// An inbound group session from an exported key.
///
/// # Safety
/// As the header states for `tacky_olm_inbound_import`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_inbound_import(exported: *const c_char, out: *mut *mut InboundGroupSession) -> c_int {
    run(|| {
        // SAFETY: the header asks for a string and a writable handle at `out`.
        let (key, out) = unsafe { (cstr(exported)?, get_mut(out)?) };
        let key = ExportedSessionKey::from_base64(key).map_err(session_key_error)?;
        *out = boxed(InboundGroupSession::import(&key, megolm_config()));
        Ok(())
    })
}

/// The inbound session's id (the sender's group session's).
///
/// # Safety
/// As the header states for `tacky_olm_inbound_id`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_inbound_id(inbound: *const InboundGroupSession, out: *mut c_char) -> c_int {
    // SAFETY: the header asks for a live inbound session and 43 writable bytes at `out`.
    run(|| unsafe { fixed(&get(inbound)?.session_id(), out, TACKY_OLM_KEY_B64) })
}

/// Decrypt a room event's ciphertext.
///
/// # Safety
/// As the header states for `tacky_olm_inbound_decrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_inbound_decrypt(
    inbound: *mut InboundGroupSession,
    ciphertext: *const c_char,
    index: *mut u32,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    use vodozemac::megolm::DecryptionError as E;
    run(|| {
        // SAFETY: the header asks for a live inbound session, a string and a writable `index`.
        let (inbound, ciphertext, index) = unsafe { (get_mut(inbound)?, cstr(ciphertext)?, get_mut(index)?) };
        let message = MegolmMessage::from_base64(ciphertext).map_err(|_| TACKY_OLM_E_ENCODING)?;
        let mut copy = inbound_copy(inbound);
        let decrypted = copy.decrypt(&message).map_err(|error| match error {
            E::UnknownMessageIndex(..) => TACKY_OLM_E_STATE,
            _ => TACKY_OLM_E_CRYPTO,
        })?;
        let plaintext = Zeroizing::new(decrypted.plaintext);
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(&plaintext, out, out_cap, out_len) }?;
        *index = decrypted.message_index;
        *inbound = copy;
        Ok(())
    })
}

/// The session exported at an index, for `m.forwarded_room_key`.
///
/// # Safety
/// As the header states for `tacky_olm_inbound_export`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_inbound_export(
    inbound: *const InboundGroupSession,
    index: u32,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live inbound session.
        let mut copy = inbound_copy(unsafe { get(inbound) }?);
        let exported = copy.export_at(index).ok_or(TACKY_OLM_E_STATE)?;
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(&wiped(exported.to_base64()), out, out_cap, out_len) }
    })
}

/// The first index the session can decrypt; 0 for NULL.
///
/// # Safety
/// As the header states for `tacky_olm_inbound_first_index`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_inbound_first_index(inbound: *const InboundGroupSession) -> u32 {
    // SAFETY: the header asks for a live inbound session or NULL.
    unsafe { inbound.as_ref() }.map_or(0, InboundGroupSession::first_known_index)
}

/// The inbound session's pickle.
///
/// # Safety
/// As the header states for `tacky_olm_inbound_to_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_inbound_to_bytes(inbound: *const InboundGroupSession, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header asks for a live inbound session, `out_cap` writable bytes at `out` and a writable `out_len`.
    run(|| unsafe { deliver(&to_json(&get(inbound)?.pickle()), out, out_cap, out_len) })
}

/// An inbound session from its pickle.
///
/// # Safety
/// As the header states for `tacky_olm_inbound_from_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_inbound_from_bytes(data: *const u8, len: usize, out: *mut *mut InboundGroupSession) -> c_int {
    run(|| {
        // SAFETY: the header asks for `len` readable bytes at `data` and a writable handle at `out`.
        let (data, out) = unsafe { (bytes(data, len)?, get_mut(out)?) };
        let pickle: InboundGroupSessionPickle = from_json(data)?;
        *out = boxed(InboundGroupSession::from_pickle(pickle));
        Ok(())
    })
}

/// Free an inbound session.
///
/// # Safety
/// As the header states for `tacky_olm_inbound_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_inbound_free(inbound: *mut InboundGroupSession) {
    // SAFETY: the header asks for an inbound session from this ABI, given up here.
    unsafe { free(inbound) }
}

// ---- Ed25519 -------------------------------------------------------------------

/// Verify an Ed25519 signature.
///
/// # Safety
/// As the header states for `tacky_olm_verify`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_verify(key: *const c_char, message: *const u8, len: usize, signature: *const c_char) -> c_int {
    run(|| {
        // SAFETY: the header asks for two strings and `len` readable bytes at `message`.
        let (key, message, signature) = unsafe { (cstr(key)?, bytes(message, len)?, cstr(signature)?) };
        // Not Ed25519PublicKey::from_base64: it lets 44 characters of
        // unpadded base64 through its length check and then copies their 33
        // bytes into 32, a panic (vodozemac 0.10.0 to 0.11.1; mended in
        // 0.11.2, kept here all the same; the fuzz target found it,
        // fuzz/regressions/olm/ed25519-44).
        let key = base64_decode(key).map_err(|_| TACKY_OLM_E_ENCODING)?;
        let key = <&[u8; 32]>::try_from(key.as_slice()).map_err(|_| TACKY_OLM_E_ENCODING)?;
        let key = Ed25519PublicKey::from_slice(key).map_err(|_| TACKY_OLM_E_ENCODING)?;
        let signature = Ed25519Signature::from_base64(signature).map_err(|_| TACKY_OLM_E_ENCODING)?;
        key.verify(message, &signature).map_err(|_| TACKY_OLM_E_CRYPTO)
    })
}

// ---- Ed25519 keypairs ------------------------------------------------------------

/// A new Ed25519 keypair from fresh randomness.
///
/// # Safety
/// As the header states for `tacky_olm_keypair_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_keypair_new(out: *mut *mut Ed25519SecretKey) -> c_int {
    run(|| {
        // SAFETY: the header asks for a writable handle at `out`.
        let out = unsafe { get_mut(out) }?;
        *out = boxed(Ed25519SecretKey::new());
        Ok(())
    })
}

/// The Ed25519 keypair of a 32-byte seed (RFC 8032's private key).
///
/// # Safety
/// As the header states for `tacky_olm_keypair_from_seed`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_keypair_from_seed(seed: *const u8, out: *mut *mut Ed25519SecretKey) -> c_int {
    run(|| {
        // SAFETY: the header asks for 32 readable bytes at `seed` and a writable handle at `out`.
        let (seed, out) = unsafe { (bytes(seed, 32)?, get_mut(out)?) };
        let mut copy = Zeroizing::new([0u8; 32]);
        copy.copy_from_slice(seed);
        *out = boxed(Ed25519SecretKey::from_slice(&copy));
        Ok(())
    })
}

/// The keypair's public key.
///
/// # Safety
/// As the header states for `tacky_olm_keypair_public`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_keypair_public(keypair: *const Ed25519SecretKey, out: *mut c_char) -> c_int {
    // SAFETY: the header asks for a live keypair and 43 writable bytes at `out`.
    run(|| unsafe { fixed(&get(keypair)?.public_key().to_base64(), out, TACKY_OLM_KEY_B64) })
}

/// Sign bytes with the keypair.
///
/// # Safety
/// As the header states for `tacky_olm_keypair_sign`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_keypair_sign(
    keypair: *const Ed25519SecretKey,
    message: *const u8,
    len: usize,
    out: *mut c_char,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live keypair, `len` readable bytes at `message` and 86 writable bytes at `out`.
        let (keypair, message) = unsafe { (get(keypair)?, bytes(message, len)?) };
        // SAFETY: as above.
        unsafe { fixed(&keypair.sign(message).to_base64(), out, TACKY_OLM_SIGNATURE_B64) }
    })
}

/// Free a keypair; NULL is ignored.
///
/// # Safety
/// As the header states for `tacky_olm_keypair_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_keypair_free(keypair: *mut Ed25519SecretKey) {
    // SAFETY: the header hands the handle back, never to be used again.
    unsafe { free(keypair) }
}

// ---- key backup -------------------------------------------------------------------

/// A backup's private key from 32 bytes.
fn backup_key(secret: &[u8]) -> Result<PkDecryption, c_int> {
    let secret = <&[u8; 32]>::try_from(secret).map_err(|_| TACKY_OLM_E_NULL)?;
    Ok(PkDecryption::from_key(Curve25519SecretKey::from_slice(secret)))
}

/// A fresh backup private key.
///
/// # Safety
/// As the header states for `tacky_olm_backup_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_backup_new(out: *mut u8) -> c_int {
    run(|| {
        if out.is_null() {
            return Err(TACKY_OLM_E_NULL);
        }
        let mut secret = Curve25519SecretKey::new().to_bytes();
        // SAFETY: the header asks for 32 writable bytes at `out`.
        unsafe { slice::from_raw_parts_mut(out, 32) }.copy_from_slice(&*secret);
        secret.as_mut().zeroize();
        Ok(())
    })
}

/// The public key of a backup's private key.
///
/// # Safety
/// As the header states for `tacky_olm_backup_public`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_backup_public(secret: *const u8, out: *mut c_char) -> c_int {
    run(|| {
        // SAFETY: the header asks for 32 readable bytes at `secret`.
        let key = backup_key(unsafe { bytes(secret, 32) }?)?;
        // SAFETY: the header asks for 43 writable bytes at `out`.
        unsafe { fixed(&key.public_key().to_base64(), out, TACKY_OLM_KEY_B64) }
    })
}

/// A backup's session_data: the plaintext encrypted to the backup's public
/// key, as `{"ciphertext":..,"ephemeral":..,"mac":..}`.
///
/// # Safety
/// As the header states for `tacky_olm_backup_encrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_backup_encrypt(
    public: *const c_char,
    plain: *const u8,
    len: usize,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a string and `len` readable bytes at `plain`.
        let (public, plain) = unsafe { (cstr(public)?, bytes(plain, len)?) };
        let encryption = PkEncryption::from_key(curve_key(public)?);
        // A key of small order makes a shared secret of zeroes.
        let message = encryption.encrypt(plain).map_err(|_| TACKY_OLM_E_CRYPTO)?;
        // Canonical JSON (keys in order; base64 needs no escape).
        let json = format!(
            "{{\"ciphertext\":\"{}\",\"ephemeral\":\"{}\",\"mac\":\"{}\"}}",
            base64_encode(&message.ciphertext),
            message.ephemeral_key.to_base64(),
            base64_encode(&message.mac)
        );
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(json.as_bytes(), out, out_cap, out_len) }
    })
}

/// A backup's session_data opened with the backup's private key.
///
/// # Safety
/// As the header states for `tacky_olm_backup_decrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_backup_decrypt(
    secret: *const u8,
    ephemeral: *const c_char,
    mac: *const c_char,
    ciphertext: *const c_char,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for 32 readable bytes at `secret` and three strings.
        let (secret, ephemeral, mac, ciphertext) =
            unsafe { (bytes(secret, 32)?, cstr(ephemeral)?, cstr(mac)?, cstr(ciphertext)?) };
        let key = backup_key(secret)?;
        let message = PkMessage::from_base64(ciphertext, mac, ephemeral).map_err(|_| TACKY_OLM_E_ENCODING)?;
        let plain = Zeroizing::new(key.decrypt(&message).map_err(|_| TACKY_OLM_E_CRYPTO)?);
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(&plain, out, out_cap, out_len) }
    })
}

/// The recovery key of a backup's private key, for the user to write down.
///
/// # Safety
/// As the header states for `tacky_olm_recovery_key_encode`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_recovery_key_encode(secret: *const u8, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    run(|| {
        // SAFETY: the header asks for 32 readable bytes at `secret`.
        let secret = <&[u8; 32]>::try_from(unsafe { bytes(secret, 32) }?).map_err(|_| TACKY_OLM_E_NULL)?;
        let text = recovery_key(secret);
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(text.as_bytes(), out, out_cap, out_len) }
    })
}

/// The backup private key a recovery key names.
///
/// # Safety
/// As the header states for `tacky_olm_recovery_key_decode`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_recovery_key_decode(text: *const c_char, out: *mut u8) -> c_int {
    run(|| {
        // SAFETY: the header asks for a string.
        let text = unsafe { cstr(text) }?;
        if out.is_null() {
            return Err(TACKY_OLM_E_NULL);
        }
        let secret = recovery_secret(text).ok_or(TACKY_OLM_E_ENCODING)?;
        // SAFETY: the header asks for 32 writable bytes at `out`.
        unsafe { slice::from_raw_parts_mut(out, 32) }.copy_from_slice(&*secret);
        Ok(())
    })
}

// ---- SAS -------------------------------------------------------------------------

/// A new SAS with a fresh ephemeral key.
///
/// # Safety
/// As the header states for `tacky_olm_sas_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_sas_new(out: *mut *mut SasHandle) -> c_int {
    run(|| {
        // SAFETY: the header asks for a writable handle at `out`.
        let out = unsafe { get_mut(out) }?;
        *out = boxed(SasHandle(SasState::Fresh(Sas::new())));
        Ok(())
    })
}

/// Our ephemeral public key.
///
/// # Safety
/// As the header states for `tacky_olm_sas_public_key`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_sas_public_key(sas: *const SasHandle, out: *mut c_char) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live SAS.
        let key = match &unsafe { get(sas) }?.0 {
            SasState::Fresh(sas) => sas.public_key(),
            SasState::Established(sas) => sas.our_public_key(),
            SasState::Spent => return Err(TACKY_OLM_E_STATE),
        };
        // SAFETY: the header asks for 43 writable bytes at `out`.
        unsafe { fixed(&key.to_base64(), out, TACKY_OLM_KEY_B64) }
    })
}

/// The key agreement with the peer's ephemeral key.
///
/// # Safety
/// As the header states for `tacky_olm_sas_establish`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_sas_establish(sas: *mut SasHandle, their_key: *const c_char) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live SAS no one else uses during the call, and a string.
        let (sas, their_key) = unsafe { (get_mut(sas)?, cstr(their_key)?) };
        // The key is read first, so one that does not decode leaves the
        // SAS as it was; one of small order spends it (vodozemac takes the
        // ephemeral secret by value).
        let their_key = curve_key(their_key)?;
        match std::mem::replace(&mut sas.0, SasState::Spent) {
            SasState::Fresh(fresh) => {
                sas.0 = SasState::Established(fresh.diffie_hellman(their_key).map_err(|_| TACKY_OLM_E_CRYPTO)?);
                Ok(())
            }
            other => {
                sas.0 = other;
                Err(TACKY_OLM_E_STATE)
            }
        }
    })
}

/// The established SAS, else [`TACKY_OLM_E_STATE`].
fn established(sas: &SasHandle) -> Result<&EstablishedSas, c_int> {
    match &sas.0 {
        SasState::Established(sas) => Ok(sas),
        _ => Err(TACKY_OLM_E_STATE),
    }
}

/// The six SAS bytes for an info string.
///
/// # Safety
/// As the header states for `tacky_olm_sas_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_sas_bytes(sas: *const SasHandle, info: *const u8, len: usize, out: *mut u8) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live SAS, `len` readable bytes at `info` and 6 writable bytes at `out`.
        let (sas, info) = unsafe { (established(get(sas)?)?, text(info, len)?) };
        if out.is_null() {
            return Err(TACKY_OLM_E_NULL);
        }
        let result = sas.bytes(info);
        // SAFETY: as above.
        unsafe { slice::from_raw_parts_mut(out, 6) }.copy_from_slice(result.as_bytes());
        Ok(())
    })
}

/// A MAC of `input` under the SAS secret and `info` (`hkdf-hmac-sha256.v2`).
///
/// # Safety
/// As the header states for `tacky_olm_sas_mac`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_sas_mac(
    sas: *const SasHandle,
    input: *const u8,
    input_len: usize,
    info: *const u8,
    info_len: usize,
    out: *mut c_char,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live SAS and the two byte ranges readable.
        let (sas, input, info) = unsafe { (established(get(sas)?)?, text(input, input_len)?, text(info, info_len)?) };
        // SAFETY: the header asks for 43 writable bytes at `out`.
        unsafe { fixed(&sas.calculate_mac(input, info).to_base64(), out, TACKY_OLM_KEY_B64) }
    })
}

/// Check the peer's MAC of `input`.
///
/// # Safety
/// As the header states for `tacky_olm_sas_verify_mac`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_sas_verify_mac(
    sas: *const SasHandle,
    input: *const u8,
    input_len: usize,
    info: *const u8,
    info_len: usize,
    mac: *const c_char,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live SAS, the two byte ranges readable and a string at `mac`.
        let (sas, input, info, mac) =
            unsafe { (established(get(sas)?)?, text(input, input_len)?, text(info, info_len)?, cstr(mac)?) };
        let mac = Mac::from_base64(mac).map_err(|_| TACKY_OLM_E_ENCODING)?;
        sas.verify_mac(input, info, &mac).map_err(|_| TACKY_OLM_E_CRYPTO)
    })
}

/// Free a SAS.
///
/// # Safety
/// As the header states for `tacky_olm_sas_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_olm_sas_free(sas: *mut SasHandle) {
    // SAFETY: the header asks for a SAS from this ABI, given up here.
    unsafe { free(sas) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_panic_is_internal() {
        assert_eq!(run(|| panic!("a fault of the crate's own")), TACKY_OLM_E_INTERNAL);
        assert_eq!(run(|| Err(TACKY_OLM_E_STATE)), TACKY_OLM_E_STATE);
        assert_eq!(run(|| Ok(())), 0);
    }

    #[test]
    fn fixed_refuses_a_wrong_length() {
        let mut out = [0 as c_char; 4];
        assert_eq!(run(|| unsafe { fixed("abc", out.as_mut_ptr(), 4) }), TACKY_OLM_E_INTERNAL);
        assert_eq!(unsafe { fixed("abcd", std::ptr::null_mut(), 4) }, Err(TACKY_OLM_E_NULL));
    }

    #[test]
    fn the_counter_counts() {
        let mut counter = Counter(0);
        counter.write_all(b"12345").unwrap();
        counter.flush().unwrap();
        assert_eq!(counter.0, 5);
    }

    #[test]
    fn debug_names_the_state() {
        let mut sas = SasHandle(SasState::Fresh(Sas::new()));
        assert_eq!(format!("{sas:?}"), "SasHandle(\"fresh\")");
        let theirs = Sas::new().public_key();
        let SasState::Fresh(fresh) = std::mem::replace(&mut sas.0, SasState::Spent) else { unreachable!() };
        assert_eq!(format!("{sas:?}"), "SasHandle(\"spent\")");
        sas.0 = SasState::Established(fresh.diffie_hellman(theirs).unwrap());
        assert_eq!(format!("{sas:?}"), "SasHandle(\"established\")");
    }

    #[test]
    fn a_session_key_error_is_crypto_only_for_a_signature() {
        let group = GroupSession::new(megolm_config());
        let mut key = group.session_key().to_bytes();
        let last = key.len() - 1;
        key[last] ^= 1;
        let error = SessionKey::from_bytes(&key).err().unwrap();
        assert_eq!(session_key_error(error), TACKY_OLM_E_CRYPTO);
        let error = SessionKey::from_bytes(&[2]).err().unwrap();
        assert_eq!(session_key_error(error), TACKY_OLM_E_ENCODING);
    }
}
