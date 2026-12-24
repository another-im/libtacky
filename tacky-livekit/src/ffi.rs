//! The C ABI, declared in include/tacky_livekit.h; the header is where
//! each function's contract is written down, and the comments here say only
//! how the Rust keeps it.
//!
//! tacky_omemo.h's conventions: every pointer is checked before it becomes a
//! slice or a reference, every result of a length only the call knows lands
//! in a caller's buffer (a refused `next_*` keeps its record for the next
//! call), and no panic crosses the boundary. The cryptor is shared with the
//! media thread ([`crate::transform`]) behind a mutex; the session and the
//! policy are the caller's thread's.
#![allow(unsafe_code)]

use std::ffi::{CStr, c_char, c_int, c_void};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::slice;
use std::sync::{Arc, Mutex, MutexGuard};

use crate::Error;
use crate::e2ee::{self, Codec, Cryptor, Outcome};
use crate::keys::{Params, Policy};
use crate::livekit::{Options, Session, SessionState, TrackKind};

/// A frame passed through unchanged (an empty frame).
pub const TACKY_LIVEKIT_PASS: c_int = 1;
/// The operating system gave no random bytes.
pub const TACKY_LIVEKIT_E_RANDOM: c_int = -1;
/// Bytes or text that are not what they claim to be.
pub const TACKY_LIVEKIT_E_ENCODING: c_int = -2;
/// A frame did not decrypt.
pub const TACKY_LIVEKIT_E_CRYPTO: c_int = -3;
/// The state does not allow the call.
pub const TACKY_LIVEKIT_E_STATE: c_int = -4;
/// A NULL pointer where something was expected.
pub const TACKY_LIVEKIT_E_NULL: c_int = -5;
/// An output buffer too small for the result.
pub const TACKY_LIVEKIT_E_LENGTH: c_int = -6;
/// A panic was caught at the boundary.
pub const TACKY_LIVEKIT_E_INTERNAL: c_int = -7;
/// A parameter out of range.
pub const TACKY_LIVEKIT_E_ARGUMENT: c_int = -8;
/// A codec the frame encryption does not support.
pub const TACKY_LIVEKIT_E_UNSUPPORTED: c_int = -9;

pub(crate) fn code(e: Error) -> c_int {
    match e {
        Error::Random => TACKY_LIVEKIT_E_RANDOM,
        Error::Encoding => TACKY_LIVEKIT_E_ENCODING,
        Error::Crypto => TACKY_LIVEKIT_E_CRYPTO,
        Error::State => TACKY_LIVEKIT_E_STATE,
        Error::Argument => TACKY_LIVEKIT_E_ARGUMENT,
        Error::Unsupported => TACKY_LIVEKIT_E_UNSUPPORTED,
    }
}

/// The status of a function body. Unwind safety is asserted because a
/// panic would interrupt a state no caller can observe half-written: the
/// handles' fields are each written whole.
fn run(f: impl FnOnce() -> Result<c_int, c_int>) -> c_int {
    catch_unwind(AssertUnwindSafe(f)).map_or(TACKY_LIVEKIT_E_INTERNAL, |r| r.unwrap_or_else(|c| c))
}

fn ok(r: Result<(), Error>) -> Result<c_int, c_int> {
    r.map(|()| 0).map_err(code)
}

/// # Safety
/// A non-null `ptr` must point to a live `T` for the call.
unsafe fn get_mut<'a, T>(ptr: *mut T) -> Result<&'a mut T, c_int> {
    // SAFETY: by this function's contract.
    unsafe { ptr.as_mut() }.ok_or(TACKY_LIVEKIT_E_NULL)
}

/// `len` bytes at `ptr`; NULL is the empty slice when `len` is 0.
///
/// # Safety
/// A non-null `ptr` must be readable for `len` bytes for the call.
unsafe fn bytes<'a>(ptr: *const u8, len: usize) -> Result<&'a [u8], c_int> {
    match (ptr.is_null(), len) {
        (_, 0) => Ok(&[]),
        (true, _) => Err(TACKY_LIVEKIT_E_NULL),
        // SAFETY: non-null and readable for `len` bytes by this function's contract.
        (false, _) => Ok(unsafe { slice::from_raw_parts(ptr, len) }),
    }
}

/// A NUL-terminated UTF-8 string.
///
/// # Safety
/// A non-null `ptr` must be a NUL-terminated string for the call.
unsafe fn text<'a>(ptr: *const c_char) -> Result<&'a str, c_int> {
    if ptr.is_null() {
        return Err(TACKY_LIVEKIT_E_NULL);
    }
    // SAFETY: non-null and NUL-terminated by this function's contract.
    unsafe { CStr::from_ptr(ptr) }.to_str().map_err(|_| TACKY_LIVEKIT_E_ENCODING)
}

/// [`text`], NULL being `None`.
///
/// # Safety
/// As [`text`].
unsafe fn opt_text<'a>(ptr: *const c_char) -> Result<Option<&'a str>, c_int> {
    // SAFETY: as this function's contract.
    if ptr.is_null() { Ok(None) } else { unsafe { text(ptr) }.map(Some) }
}

/// `n` strings at `ptr`.
///
/// # Safety
/// A non-null `ptr` must hold `n` NUL-terminated strings for the call.
unsafe fn texts<'a>(ptr: *mut *const c_char, n: usize) -> Result<Vec<&'a str>, c_int> {
    if n == 0 {
        return Ok(Vec::new());
    }
    if ptr.is_null() {
        return Err(TACKY_LIVEKIT_E_NULL);
    }
    // SAFETY: `n` pointers at `ptr` by this function's contract.
    let ptrs = unsafe { slice::from_raw_parts(ptr, n) };
    // SAFETY: each a string by this function's contract.
    ptrs.iter().map(|p| unsafe { text(*p) }).collect()
}

/// Copies `data` into `out` when it fits; its length goes to `out_len`
/// either way.
///
/// # Safety
/// `out` must be writable for `out_cap` bytes when non-null, `out_len`
/// writable when non-null.
pub(crate) unsafe fn deliver(data: &[u8], out: *mut u8, out_cap: usize, out_len: *mut usize) -> Result<(), c_int> {
    // SAFETY: by this function's contract.
    let out_len = unsafe { get_mut(out_len) }?;
    *out_len = data.len();
    if data.len() > out_cap {
        return Err(TACKY_LIVEKIT_E_LENGTH);
    }
    if data.is_empty() {
        return Ok(());
    }
    if out.is_null() {
        return Err(TACKY_LIVEKIT_E_NULL);
    }
    // SAFETY: `out` holds `out_cap` >= `data.len()` writable bytes, not
    // overlapping `data` (the header forbids it).
    unsafe { std::ptr::copy_nonoverlapping(data.as_ptr(), out, data.len()) };
    Ok(())
}

/// The next record of a queue, kept in `peeked` when it did not fit:
/// 1 delivered, 0 none (`*out_len` 0).
///
/// # Safety
/// As [`deliver`].
unsafe fn next_record(
    peeked: &mut Option<Vec<u8>>,
    source: impl FnOnce() -> Option<Vec<u8>>,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> Result<c_int, c_int> {
    if peeked.is_none() {
        *peeked = source();
    }
    let Some(record) = peeked.as_ref() else {
        // SAFETY: by this function's contract.
        *unsafe { get_mut(out_len) }? = 0;
        return Ok(0);
    };
    // SAFETY: by this function's contract.
    unsafe { deliver(record, out, out_cap, out_len) }?;
    *peeked = None;
    Ok(1)
}

// ---- the session ----------------------------------------------------------

/// A session handle (`tacky_livekit_session_t`).
#[derive(Debug)]
pub struct SessionHandle {
    session: Session,
    event: Option<Vec<u8>>,
    frame: Option<Vec<u8>>,
}

/// The header's name for [`SessionHandle`].
#[allow(non_camel_case_types)]
pub type tacky_livekit_session = SessionHandle;

/// A new session.
///
/// # Safety
/// As the header states for `tacky_livekit_session_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_new(
    sdk: *const c_char,
    version: *const c_char,
    auto_subscribe: c_int,
    out: *mut *mut SessionHandle,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for strings or NULL and a writable handle place.
        let (sdk, version, out) = unsafe { (opt_text(sdk)?, opt_text(version)?, get_mut(out)?) };
        let d = Options::default();
        let options = Options {
            sdk: sdk.map_or(d.sdk, str::to_string),
            version: version.map_or(d.version, str::to_string),
            auto_subscribe: auto_subscribe != 0,
        };
        *out = Box::into_raw(Box::new(SessionHandle { session: Session::new(options), event: None, frame: None }));
        Ok(0)
    })
}

/// Frees a session; NULL is ignored.
///
/// # Safety
/// As the header states for `tacky_livekit_session_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_free(s: *mut SessionHandle) {
    if !s.is_null() {
        // SAFETY: a handle from tacky_livekit_session_new, freed once.
        let _ = catch_unwind(AssertUnwindSafe(|| drop(unsafe { Box::from_raw(s) })));
    }
}

/// The URL to open the WebSocket at.
///
/// # Safety
/// As the header states for `tacky_livekit_session_connect_url`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_connect_url(
    s: *mut SessionHandle,
    base: *const c_char,
    jwt: *const c_char,
    resume: c_int,
    out: *mut c_char,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and two strings.
        let (h, base, jwt) = unsafe { (get_mut(s)?, text(base)?, text(jwt)?) };
        // The URL is made first and the session changed only once it fits.
        let url = crate::livekit::connect_url(
            base,
            jwt,
            &options_of(&h.session),
            (resume != 0).then_some(h.session.sid()),
        )
        .map_err(code)?;
        if resume != 0 && h.session.sid().is_empty() {
            return Err(TACKY_LIVEKIT_E_STATE);
        }
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(url.as_bytes(), out.cast(), out_cap, out_len) }?;
        h.session.connect_url(base, jwt, resume != 0).map_err(code)?;
        h.event = None;
        h.frame = None;
        Ok(0)
    })
}

fn options_of(s: &Session) -> Options {
    s.options().clone()
}

/// Takes one WebSocket frame from the server.
///
/// # Safety
/// As the header states for `tacky_livekit_session_feed`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_feed(
    s: *mut SessionHandle,
    data: *const u8,
    len: usize,
    now_ms: i64,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and `len` readable bytes.
        let (h, data) = unsafe { (get_mut(s)?, bytes(data, len)?) };
        ok(h.session.feed(data, now_ms))
    })
}

/// The next event, as a record.
///
/// # Safety
/// As the header states for `tacky_livekit_session_next_event`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_next_event(
    s: *mut SessionHandle,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle.
        let h = unsafe { get_mut(s) }?;
        let session = &mut h.session;
        // SAFETY: the header asks for `out_cap` writable bytes and a writable `out_len`.
        unsafe { next_record(&mut h.event, || session.next_event().map(|e| e.to_record().encode()), out, out_cap, out_len) }
    })
}

/// The next frame to send.
///
/// # Safety
/// As the header states for `tacky_livekit_session_next_frame`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_next_frame(
    s: *mut SessionHandle,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle.
        let h = unsafe { get_mut(s) }?;
        let session = &mut h.session;
        // SAFETY: the header asks for `out_cap` writable bytes and a writable `out_len`.
        unsafe { next_record(&mut h.frame, || session.next_frame(), out, out_cap, out_len) }
    })
}

/// Announces a track to publish.
///
/// # Safety
/// As the header states for `tacky_livekit_session_add_track`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_add_track(
    s: *mut SessionHandle,
    cid: *const c_char,
    name: *const c_char,
    video: c_int,
    source: c_int,
    width: u32,
    height: u32,
    muted: c_int,
    stereo: c_int,
    disable_dtx: c_int,
    encrypted: c_int,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and two strings.
        let (h, cid, name) = unsafe { (get_mut(s)?, text(cid)?, text(name)?) };
        let kind = if video != 0 { TrackKind::Video } else { TrackKind::Audio };
        ok(h.session.add_track(
            cid,
            name,
            kind,
            source,
            width,
            height,
            muted != 0,
            stereo != 0,
            disable_dtx != 0,
            encrypted != 0,
        ))
    })
}

/// Announces a track to publish, a video one as simulcast layers.
///
/// # Safety
/// As the header states for `tacky_livekit_session_add_track_layers`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_add_track_layers(
    s: *mut SessionHandle,
    cid: *const c_char,
    name: *const c_char,
    video: c_int,
    source: c_int,
    width: u32,
    height: u32,
    muted: c_int,
    stereo: c_int,
    disable_dtx: c_int,
    encrypted: c_int,
    layers: u32,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and two strings.
        let (h, cid, name) = unsafe { (get_mut(s)?, text(cid)?, text(name)?) };
        let kind = if video != 0 { TrackKind::Video } else { TrackKind::Audio };
        ok(h.session.add_track_layers(
            cid,
            name,
            kind,
            source,
            width,
            height,
            muted != 0,
            stereo != 0,
            disable_dtx != 0,
            encrypted != 0,
            layers,
        ))
    })
}

/// Our publisher offer.
///
/// # Safety
/// As the header states for `tacky_livekit_session_offer`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_offer(s: *mut SessionHandle, sdp: *const c_char, id: *mut u32) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle, a string and a writable id.
        let (h, sdp, id) = unsafe { (get_mut(s)?, text(sdp)?, get_mut(id)?) };
        *id = h.session.offer(sdp).map_err(code)?;
        Ok(0)
    })
}

/// Our subscriber answer.
///
/// # Safety
/// As the header states for `tacky_livekit_session_answer`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_answer(s: *mut SessionHandle, sdp: *const c_char) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and a string.
        let (h, sdp) = unsafe { (get_mut(s)?, text(sdp)?) };
        ok(h.session.answer(sdp))
    })
}

/// A local candidate.
///
/// # Safety
/// As the header states for `tacky_livekit_session_trickle`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_trickle(
    s: *mut SessionHandle,
    subscriber: c_int,
    candidate: *const c_char,
    last: c_int,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and a string.
        let (h, candidate) = unsafe { (get_mut(s)?, text(candidate)?) };
        ok(h.session.trickle(subscriber != 0, candidate, last != 0))
    })
}

/// Forgets a track that waits for our permission.
///
/// # Safety
/// As the header states for `tacky_livekit_session_drop_track`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_drop_track(s: *mut SessionHandle, cid: *const c_char) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and a string.
        let (h, cid) = unsafe { (get_mut(s)?, text(cid)?) };
        ok(h.session.drop_track(cid))
    })
}

/// Mutes or unmutes one of our tracks.
///
/// # Safety
/// As the header states for `tacky_livekit_session_mute`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_mute(s: *mut SessionHandle, sid: *const c_char, muted: c_int) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and a string.
        let (h, sid) = unsafe { (get_mut(s)?, text(sid)?) };
        ok(h.session.mute(sid, muted != 0))
    })
}

/// Subscribes to tracks or unsubscribes.
///
/// # Safety
/// As the header states for `tacky_livekit_session_subscribe`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_subscribe(
    s: *mut SessionHandle,
    sids: *mut *const c_char,
    n: usize,
    subscribe: c_int,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and `n` strings.
        let (h, sids) = unsafe { (get_mut(s)?, texts(sids, n)?) };
        ok(h.session.subscribe(&sids, subscribe != 0))
    })
}

/// What we want of a subscribed track.
///
/// # Safety
/// As the header states for `tacky_livekit_session_track_settings`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_track_settings(
    s: *mut SessionHandle,
    sid: *const c_char,
    disabled: c_int,
    quality: c_int,
    width: u32,
    height: u32,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and a string.
        let (h, sid) = unsafe { (get_mut(s)?, text(sid)?) };
        ok(h.session.track_settings(sid, disabled != 0, quality, width, height))
    })
}

/// We leave.
///
/// # Safety
/// As the header states for `tacky_livekit_session_leave`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_leave(s: *mut SessionHandle) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle.
        ok(unsafe { get_mut(s) }?.session.leave())
    })
}

/// Our state after a resume.
///
/// # Safety
/// As the header states for `tacky_livekit_session_sync_state`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_sync_state(s: *mut SessionHandle) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle.
        ok(unsafe { get_mut(s) }?.session.sync_state())
    })
}

/// The clock.
///
/// # Safety
/// As the header states for `tacky_livekit_session_tick`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_tick(s: *mut SessionHandle, now_ms: i64) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle.
        unsafe { get_mut(s) }?.session.tick(now_ms);
        Ok(0)
    })
}

/// Where the session is, 0 to 4.
///
/// # Safety
/// As the header states for `tacky_livekit_session_state`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_session_state(s: *mut SessionHandle) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle.
        Ok(match unsafe { get_mut(s) }?.session.state() {
            SessionState::Idle => 0,
            SessionState::Connecting => 1,
            SessionState::Joined => 2,
            SessionState::Resuming => 3,
            SessionState::Closed => 4,
        })
    })
}

// ---- the cryptor ----------------------------------------------------------

/// A cryptor handle (`tacky_livekit_cryptor_t`): the cryptor, shared with
/// every transform context made from it, and an event the caller's buffer
/// was too small for.
#[derive(Debug)]
pub struct CryptorHandle {
    pub(crate) cryptor: Arc<Mutex<Cryptor>>,
    event: Option<Vec<u8>>,
}

/// The header's name for [`CryptorHandle`].
#[allow(non_camel_case_types)]
pub type tacky_livekit_cryptor = CryptorHandle;

/// The cryptor, whoever panicked holding it last: every field of it is
/// written whole, so a poisoned lock holds a usable state.
pub(crate) fn lock(c: &Mutex<Cryptor>) -> MutexGuard<'_, Cryptor> {
    c.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// A new cryptor.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_new(
    keyring_size: usize,
    key_size: usize,
    ratchet_window: u32,
    failure_tolerance: c_int,
    salt: *const u8,
    salt_len: usize,
    out: *mut *mut CryptorHandle,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for `salt_len` readable bytes and a writable handle place.
        let (salt, out) = unsafe { (bytes(salt, salt_len)?, get_mut(out)?) };
        let options = e2ee::Options {
            keyring_size,
            key_size,
            ratchet_window,
            failure_tolerance,
            salt: if salt.is_empty() { e2ee::frame::SALT.to_vec() } else { salt.to_vec() },
        };
        let cryptor = Cryptor::new(options).map_err(code)?;
        *out = Box::into_raw(Box::new(CryptorHandle { cryptor: Arc::new(Mutex::new(cryptor)), event: None }));
        Ok(0)
    })
}

/// Frees a cryptor handle; NULL is ignored.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_free(c: *mut CryptorHandle) {
    if !c.is_null() {
        // SAFETY: a handle from tacky_livekit_cryptor_new, freed once.
        let _ = catch_unwind(AssertUnwindSafe(|| drop(unsafe { Box::from_raw(c) })));
    }
}

/// # Safety
/// A non-null `c` must be a live cryptor handle.
unsafe fn cryptor<'a>(c: *mut CryptorHandle) -> Result<&'a mut CryptorHandle, c_int> {
    // SAFETY: by this function's contract.
    unsafe { get_mut(c) }
}

/// Sets key material.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_set_key`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_set_key(
    c: *mut CryptorHandle,
    participant: *const c_char,
    index: u8,
    material: *const u8,
    len: usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle, a string or NULL and `len` readable bytes.
        let (h, p, m) = unsafe { (cryptor(c)?, opt_text(participant)?, bytes(material, len)?) };
        ok(lock(&h.cryptor).set_key(p, index, m))
    })
}

/// Switches our frames to a key.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_use_key`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_use_key(c: *mut CryptorHandle, index: u8) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle.
        let h = unsafe { cryptor(c) }?;
        ok(lock(&h.cryptor).use_key(index))
    })
}

/// Ratchets a key one step and returns the new material.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_ratchet`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_ratchet(
    c: *mut CryptorHandle,
    participant: *const c_char,
    index: u8,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and a string or NULL.
        let (h, p) = unsafe { (cryptor(c)?, opt_text(participant)?) };
        // SAFETY: the header asks for a writable `out_len`.
        let len = unsafe { get_mut(out_len) }?;
        // The material is 32 bytes: refused before the ring moves.
        if out_cap < 32 {
            *len = 32;
            return Err(TACKY_LIVEKIT_E_LENGTH);
        }
        let m = lock(&h.cryptor).ratchet(p, index).map_err(code)?;
        // SAFETY: the header asks for `out_cap` writable bytes at `out`.
        unsafe { deliver(&m, out, out_cap, len) }?;
        Ok(0)
    })
}

/// Forgets a participant.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_remove_participant`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_remove_participant(
    c: *mut CryptorHandle,
    participant: *const c_char,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and a string.
        let (h, p) = unsafe { (cryptor(c)?, text(participant)?) };
        lock(&h.cryptor).remove_participant(p);
        Ok(0)
    })
}

/// Binds a received track to a participant.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_bind_track`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_bind_track(
    c: *mut CryptorHandle,
    track: *const c_char,
    participant: *const c_char,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and two strings.
        let (h, t, p) = unsafe { (cryptor(c)?, text(track)?, text(participant)?) };
        ok(lock(&h.cryptor).bind_track(t, p))
    })
}

/// Forgets a track.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_unbind_track`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_unbind_track(c: *mut CryptorHandle, track: *const c_char) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and a string.
        let (h, t) = unsafe { (cryptor(c)?, text(track)?) };
        lock(&h.cryptor).unbind_track(t);
        Ok(0)
    })
}

/// The SFU's trailer.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_set_sif_trailer`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_set_sif_trailer(
    c: *mut CryptorHandle,
    trailer: *const u8,
    len: usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and `len` readable bytes.
        let (h, t) = unsafe { (cryptor(c)?, bytes(trailer, len)?) };
        lock(&h.cryptor).set_sif_trailer(t);
        Ok(0)
    })
}

fn codec_of(codec: c_int) -> Result<Codec, c_int> {
    Codec::from_int(codec).ok_or(TACKY_LIVEKIT_E_ARGUMENT)
}

/// A frame result into the caller's buffer.
///
/// # Safety
/// As [`deliver`].
unsafe fn frame_out(r: Result<Outcome, Error>, out: *mut u8, out_cap: usize, out_len: *mut usize) -> Result<c_int, c_int> {
    match r.map_err(code)? {
        // SAFETY: by this function's contract.
        Outcome::Frame(f) => unsafe { deliver(&f, out, out_cap, out_len) }.map(|()| 0),
        Outcome::Pass => {
            // SAFETY: by this function's contract.
            *unsafe { get_mut(out_len) }? = 0;
            Ok(TACKY_LIVEKIT_PASS)
        }
    }
}

/// Encrypts one of our frames.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_encrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_encrypt(
    c: *mut CryptorHandle,
    codec: c_int,
    keyframe: c_int,
    ssrc: u32,
    rtp_timestamp: u32,
    data: *const u8,
    len: usize,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and `len` readable bytes.
        let (h, data) = unsafe { (cryptor(c)?, bytes(data, len)?) };
        let codec = codec_of(codec)?;
        let r = lock(&h.cryptor).encrypt(codec, keyframe != 0, ssrc, rtp_timestamp, data);
        // SAFETY: the header asks for `out_cap` writable bytes and a writable `out_len`.
        unsafe { frame_out(r, out, out_cap, out_len) }
    })
}

/// Decrypts a participant's frame.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_decrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_decrypt(
    c: *mut CryptorHandle,
    participant: *const c_char,
    codec: c_int,
    keyframe: c_int,
    data: *const u8,
    len: usize,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle, a string and `len` readable bytes.
        let (h, p, data) = unsafe { (cryptor(c)?, text(participant)?, bytes(data, len)?) };
        let codec = codec_of(codec)?;
        let r = lock(&h.cryptor).decrypt(p, codec, keyframe != 0, data);
        // SAFETY: the header asks for `out_cap` writable bytes and a writable `out_len`.
        unsafe { frame_out(r, out, out_cap, out_len) }
    })
}

/// The next cryptor event, as a record.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_next_event`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_next_event(
    c: *mut CryptorHandle,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle.
        let h = unsafe { cryptor(c) }?;
        let shared = h.cryptor.clone();
        // SAFETY: the header asks for `out_cap` writable bytes and a writable `out_len`.
        unsafe { next_record(&mut h.event, || lock(&shared).next_event().map(|e| e.encode()), out, out_cap, out_len) }
    })
}

/// A transform context: a reference to the cryptor that outlives the handle
/// until released.
///
/// # Safety
/// As the header states for `tacky_livekit_cryptor_transform_ctx`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_cryptor_transform_ctx(c: *mut CryptorHandle) -> *mut c_void {
    catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: the header asks for a live handle.
        match unsafe { cryptor(c) } {
            Ok(h) => Arc::into_raw(h.cryptor.clone()).cast_mut().cast(),
            Err(_) => std::ptr::null_mut(),
        }
    }))
    .unwrap_or(std::ptr::null_mut())
}

/// Releases a transform context; NULL is ignored.
///
/// # Safety
/// As the header states for `tacky_livekit_transform_ctx_release`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_transform_ctx_release(ctx: *mut c_void) {
    if !ctx.is_null() {
        // SAFETY: a context from tacky_livekit_cryptor_transform_ctx, released once.
        let _ = catch_unwind(AssertUnwindSafe(|| drop(unsafe { Arc::from_raw(ctx.cast_const().cast::<Mutex<Cryptor>>()) })));
    }
}

// ---- the key policy -------------------------------------------------------

/// A policy handle (`tacky_livekit_policy_t`).
#[derive(Debug)]
pub struct PolicyHandle {
    policy: Policy,
    action: Option<Vec<u8>>,
}

/// The header's name for [`PolicyHandle`].
#[allow(non_camel_case_types)]
pub type tacky_livekit_policy = PolicyHandle;

/// A new policy.
///
/// # Safety
/// As the header states for `tacky_livekit_policy_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_policy_new(
    grace_ms: i64,
    use_delay_ms: i64,
    participant_limit: usize,
    out: *mut *mut PolicyHandle,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a writable handle place.
        let out = unsafe { get_mut(out) }?;
        if grace_ms < 0 || use_delay_ms < 0 {
            return Err(TACKY_LIVEKIT_E_ARGUMENT);
        }
        let policy = Policy::new(Params { grace_ms, use_delay_ms, participant_limit });
        *out = Box::into_raw(Box::new(PolicyHandle { policy, action: None }));
        Ok(0)
    })
}

/// Frees a policy; NULL is ignored.
///
/// # Safety
/// As the header states for `tacky_livekit_policy_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_policy_free(p: *mut PolicyHandle) {
    if !p.is_null() {
        // SAFETY: a handle from tacky_livekit_policy_new, freed once.
        let _ = catch_unwind(AssertUnwindSafe(|| drop(unsafe { Box::from_raw(p) })));
    }
}

/// The call's other members changed.
///
/// # Safety
/// As the header states for `tacky_livekit_policy_membership`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_policy_membership(
    p: *mut PolicyHandle,
    now_ms: i64,
    members: *mut *const c_char,
    n: usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle and `n` strings.
        let (h, members) = unsafe { (get_mut(p)?, texts(members, n)?) };
        h.policy.membership(now_ms, &members);
        Ok(0)
    })
}

/// The clock.
///
/// # Safety
/// As the header states for `tacky_livekit_policy_tick`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_policy_tick(p: *mut PolicyHandle, now_ms: i64) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle.
        unsafe { get_mut(p) }?.policy.tick(now_ms);
        Ok(0)
    })
}

/// The next action, as a record.
///
/// # Safety
/// As the header states for `tacky_livekit_policy_next_action`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_policy_next_action(
    p: *mut PolicyHandle,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle.
        let h = unsafe { get_mut(p) }?;
        let policy = &mut h.policy;
        // SAFETY: the header asks for `out_cap` writable bytes and a writable `out_len`.
        unsafe {
            next_record(&mut h.action, || policy.next_action().map(|a| a.to_record().encode()), out, out_cap, out_len)
        }
    })
}

/// Our key's index.
///
/// # Safety
/// As the header states for `tacky_livekit_policy_current_index`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_livekit_policy_current_index(p: *mut PolicyHandle) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live handle.
        let h = unsafe { get_mut(p) }?;
        h.policy.current_index().map(c_int::from).ok_or(TACKY_LIVEKIT_E_STATE)
    })
}
