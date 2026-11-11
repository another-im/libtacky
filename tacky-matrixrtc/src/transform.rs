//! The per-frame function a media engine calls, native to native: the
//! generic frame transform hook of tacky-media (ABI 1.5,
//! `tacky_media_set_frame_transform`), which knows nothing of Matrix or
//! LiveKit. Its frame struct and function type are repeated verbatim in
//! include/tacky_matrixrtc.h, so the two libraries never include each
//! other's headers; [`tacky_matrixrtc_frame_transform`] has that function
//! type and its context is a [`crate::ffi::tacky_matrixrtc_cryptor_transform_ctx`].
//!
//! It runs on the media engine's thread for every encoded frame of every
//! track of a connection: outgoing frames are encrypted under our current
//! key; incoming ones are decrypted under the keys of the participant their
//! track is bound to. It takes the cryptor's lock for one frame's work and
//! never blocks otherwise.
#![allow(unsafe_code)]

use std::ffi::{CStr, c_char, c_int, c_void};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::Mutex;

use crate::e2ee::{Codec, Cryptor, Outcome};
use crate::ffi::lock;

/// The frame struct's version this code reads (`tacky_media_frame.abi`).
pub const TACKY_MEDIA_FRAME_ABI: u32 = 1;

/// One encoded frame, as tacky-media hands it (`tacky_media_frame`).
#[repr(C)]
#[derive(Debug)]
pub struct MediaFrame {
    /// 1.
    pub abi: u32,
    /// Audio 1, video 2.
    pub kind: c_int,
    /// [`Codec`]'s numbers.
    pub codec: c_int,
    /// A video key frame.
    pub keyframe: c_int,
    /// The RTP SSRC.
    pub ssrc: u32,
    /// The RTP timestamp.
    pub rtp_timestamp: u32,
    /// The frame.
    pub in_: *const u8,
    /// Its length.
    pub in_len: usize,
    /// Where a changed frame goes.
    pub out: *mut u8,
    /// Its room (at least `in_len` + 64).
    pub out_cap: usize,
    /// The changed frame's length.
    pub out_len: usize,
}

/// The header's name for [`MediaFrame`].
#[allow(non_camel_case_types)]
pub type tacky_media_frame = MediaFrame;

/// Use `out`.
pub const TRANSFORM_USE_OUT: c_int = 0;
/// Pass `in` on unchanged.
pub const TRANSFORM_PASS: c_int = 1;
/// Drop the frame.
pub const TRANSFORM_DROP: c_int = -1;

fn transform(cryptor: &Mutex<Cryptor>, direction: c_int, track: Option<&str>, f: &mut MediaFrame) -> c_int {
    if f.abi != TACKY_MEDIA_FRAME_ABI {
        return TRANSFORM_DROP;
    }
    let Some(codec) = Codec::from_int(f.codec) else { return TRANSFORM_DROP };
    let data: &[u8] = match (f.in_.is_null(), f.in_len) {
        (_, 0) => &[],
        (true, _) => return TRANSFORM_DROP,
        // SAFETY: tacky-media hands `in_len` readable bytes at `in_` for the call.
        (false, n) => unsafe { std::slice::from_raw_parts(f.in_, n) },
    };
    let keyframe = f.keyframe != 0;
    let result = {
        let mut c = lock(cryptor);
        match (direction, track) {
            (0, _) => c.encrypt(codec, keyframe, f.ssrc, f.rtp_timestamp, data),
            (1, Some(t)) => c.decrypt_track(t, codec, keyframe, data),
            _ => return TRANSFORM_DROP,
        }
    };
    match result {
        Ok(Outcome::Pass) => TRANSFORM_PASS,
        Ok(Outcome::Frame(out)) => {
            if f.out.is_null() || out.len() > f.out_cap {
                return TRANSFORM_DROP;
            }
            // SAFETY: tacky-media hands `out_cap` writable bytes at `out`,
            // apart from `in_`.
            unsafe { std::ptr::copy_nonoverlapping(out.as_ptr(), f.out, out.len()) };
            f.out_len = out.len();
            TRANSFORM_USE_OUT
        }
        Err(_) => TRANSFORM_DROP,
    }
}

/// The frame transform: `ctx` from
/// [`crate::ffi::tacky_matrixrtc_cryptor_transform_ctx`], `direction` 0 for
/// a frame we send and 1 for one we receive, `track` the id the received
/// track was bound by ([`crate::e2ee::Cryptor::bind_track`]). Returns 0 when
/// `out` holds the frame to use, 1 to pass the frame on unchanged (an empty
/// frame), and -1 to drop it: no key, a frame that does not decrypt, an
/// unbound track, a codec it cannot encrypt, a frame struct of another
/// version, no room in `out`.
///
/// # Safety
/// `ctx` must be a live transform context; `track` NULL or a NUL-terminated
/// string; `f` a frame whose `in_` is readable for `in_len` bytes and whose
/// `out` is writable for `out_cap` bytes, for the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_matrixrtc_frame_transform(
    ctx: *mut c_void,
    direction: c_int,
    track: *const c_char,
    f: *mut tacky_media_frame,
) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        if ctx.is_null() {
            return TRANSFORM_DROP;
        }
        // SAFETY: a live frame by this function's contract.
        let Some(f) = (unsafe { f.as_mut() }) else { return TRANSFORM_DROP };
        f.out_len = 0;
        // SAFETY: a context is a live Arc<Mutex<Cryptor>> by this function's contract.
        let cryptor = unsafe { &*ctx.cast_const().cast::<Mutex<Cryptor>>() };
        let track = if track.is_null() {
            None
        } else {
            // SAFETY: a NUL-terminated string by this function's contract.
            match unsafe { CStr::from_ptr(track) }.to_str() {
                Ok(t) => Some(t),
                Err(_) => return TRANSFORM_DROP,
            }
        };
        transform(cryptor, direction, track, f)
    }))
    .unwrap_or(TRANSFORM_DROP)
}
