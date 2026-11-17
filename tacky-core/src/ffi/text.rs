//! Text: `tacky_text_*`, the Unicode normalisation and PRECIS check of
//! [`crate::text`] for a host whose language has no Unicode tables.
//!
//! Two calls and a free, no handle and no state: any thread may call them.
//! Strings in and out are UTF-8 with a length; what a call hands out is
//! freed once with [`tacky_text_free`]. A failure is a code with its message
//! in [`tacky_text_last_error`] (the one slot every subsystem shares).

use std::ffi::{c_char, c_int};
use std::ptr;

use crate::ffi::{guarded, guarded_unit, set_error};
use crate::text::{self, Class, Form};

/// Success.
pub const TACKY_TEXT_OK: c_int = 0;
/// Bad argument: a NULL that is needed, bytes that are not UTF-8, an
/// unknown form or class.
pub const TACKY_TEXT_E_ARG: c_int = 1;
/// A Rust panic below the ABI, caught at the boundary.
pub const TACKY_TEXT_E_PANIC: c_int = 2;

/// [`tacky_text_normalize`] `form`: Unicode NFC.
pub const TACKY_TEXT_NFC: c_int = 1;
/// [`tacky_text_normalize`] `form`: Unicode NFKC.
pub const TACKY_TEXT_NFKC: c_int = 2;

/// [`tacky_text_precis`] `class`: PRECIS IdentifierClass (RFC 8264 4.2).
pub const TACKY_TEXT_IDENTIFIER: c_int = 1;
/// [`tacky_text_precis`] `class`: PRECIS FreeformClass (RFC 8264 4.3).
pub const TACKY_TEXT_FREEFORM: c_int = 2;

fn input<'a>(text: *const u8, len: usize) -> Result<&'a str, c_int> {
    if text.is_null() && len > 0 {
        set_error("null pointer");
        return Err(TACKY_TEXT_E_ARG);
    }
    let bytes = if len == 0 {
        &[][..]
    } else {
        // SAFETY: readable for `len` bytes per the callers' contract.
        unsafe { std::slice::from_raw_parts(text, len) }
    };
    std::str::from_utf8(bytes).map_err(|e| {
        set_error(format!("not utf-8: {e}"));
        TACKY_TEXT_E_ARG
    })
}

/// Hand `s` out through `out`/`out_len`.
///
/// # Safety
///
/// Both pointers valid.
unsafe fn give(s: String, out: *mut *mut u8, out_len: *mut usize) {
    let b = s.into_bytes().into_boxed_slice();
    // SAFETY: valid per contract.
    unsafe {
        *out_len = b.len();
        *out = Box::into_raw(b).cast::<u8>();
    }
}

/// `len` bytes of UTF-8 at `text` in normalisation form `form`
/// (`TACKY_TEXT_NFC` or `TACKY_TEXT_NFKC`), into `*out` and `*out_len`,
/// freed with [`tacky_text_free`]. On failure `*out` is NULL.
///
/// # Safety
///
/// `text` readable for `len` bytes (it may be NULL when `len` is 0); `out`
/// and `out_len` valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_text_normalize(
    form: c_int,
    text: *const u8,
    len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> c_int {
    guarded(TACKY_TEXT_E_PANIC, || {
        if out.is_null() || out_len.is_null() {
            set_error("null pointer");
            return TACKY_TEXT_E_ARG;
        }
        // SAFETY: valid per contract.
        unsafe {
            *out = ptr::null_mut();
            *out_len = 0;
        }
        let form = match form {
            TACKY_TEXT_NFC => Form::Nfc,
            TACKY_TEXT_NFKC => Form::Nfkc,
            _ => {
                set_error(format!("unknown normalisation form {form}"));
                return TACKY_TEXT_E_ARG;
            }
        };
        let s = match input(text, len) {
            Ok(s) => s,
            Err(rc) => return rc,
        };
        // SAFETY: checked above.
        unsafe { give(text::normalize(form, s), out, out_len) };
        TACKY_TEXT_OK
    })
}

/// Whether every code point of `len` bytes of UTF-8 at `text` is valid in
/// the PRECIS string class `class` (`TACKY_TEXT_IDENTIFIER` or
/// `TACKY_TEXT_FREEFORM`): `TACKY_TEXT_OK` with `*why` NULL when it is,
/// `TACKY_TEXT_OK` with `*why`/`*why_len` the reason (the first refused code
/// point as U+XXXX and its category, freed with [`tacky_text_free`]) when it
/// is not. The string is checked as given: map and normalise it first.
///
/// # Safety
///
/// `text` readable for `len` bytes (it may be NULL when `len` is 0); `why`
/// and `why_len` valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_text_precis(
    class: c_int,
    text: *const u8,
    len: usize,
    why: *mut *mut u8,
    why_len: *mut usize,
) -> c_int {
    guarded(TACKY_TEXT_E_PANIC, || {
        if why.is_null() || why_len.is_null() {
            set_error("null pointer");
            return TACKY_TEXT_E_ARG;
        }
        // SAFETY: valid per contract.
        unsafe {
            *why = ptr::null_mut();
            *why_len = 0;
        }
        let class = match class {
            TACKY_TEXT_IDENTIFIER => Class::Identifier,
            TACKY_TEXT_FREEFORM => Class::Freeform,
            _ => {
                set_error(format!("unknown PRECIS class {class}"));
                return TACKY_TEXT_E_ARG;
            }
        };
        let s = match input(text, len) {
            Ok(s) => s,
            Err(rc) => return rc,
        };
        if let Some(reason) = text::precis_check(class, s) {
            // SAFETY: checked above.
            unsafe { give(reason, why, why_len) };
        }
        TACKY_TEXT_OK
    })
}

/// Free what [`tacky_text_normalize`] or [`tacky_text_precis`] handed out;
/// NULL is a no-op.
///
/// # Safety
///
/// `p` and `len` exactly as handed out, freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_text_free(p: *mut u8, len: usize) {
    guarded_unit(|| {
        if p.is_null() {
            return;
        }
        // SAFETY: from Box::into_raw of a boxed slice of this length.
        drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(p, len)) });
    })
}

/// The message of the last failure on this thread (the slot every
/// subsystem shares), NUL-terminated; empty if none.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_text_last_error() -> *const c_char {
    crate::ffi::last_error()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CStr;

    fn take(p: *mut u8, len: usize) -> Option<String> {
        if p.is_null() {
            return None;
        }
        // SAFETY: handed out by this module for this length.
        let s = String::from_utf8(unsafe { std::slice::from_raw_parts(p, len) }.to_vec()).unwrap();
        // SAFETY: as handed out.
        unsafe { tacky_text_free(p, len) };
        Some(s)
    }

    fn norm(form: c_int, s: &[u8]) -> (c_int, Option<String>) {
        let (mut out, mut len) = (ptr::null_mut(), 0usize);
        // SAFETY: valid pointers.
        let rc = unsafe { tacky_text_normalize(form, s.as_ptr(), s.len(), &mut out, &mut len) };
        (rc, take(out, len))
    }

    fn precis(class: c_int, s: &[u8]) -> (c_int, Option<String>) {
        let (mut out, mut len) = (ptr::null_mut(), 0usize);
        // SAFETY: valid pointers.
        let rc = unsafe { tacky_text_precis(class, s.as_ptr(), s.len(), &mut out, &mut len) };
        (rc, take(out, len))
    }

    fn last() -> String {
        // SAFETY: the slot's pointer.
        unsafe { CStr::from_ptr(tacky_text_last_error()) }.to_string_lossy().into_owned()
    }

    #[test]
    fn normalize_answers_each_form_and_refuses_what_it_cannot_read() {
        assert_eq!(norm(TACKY_TEXT_NFC, "e\u{301}".as_bytes()), (TACKY_TEXT_OK, Some("\u{e9}".into())));
        assert_eq!(norm(TACKY_TEXT_NFKC, "\u{fb01}".as_bytes()), (TACKY_TEXT_OK, Some("fi".into())));
        assert_eq!(norm(TACKY_TEXT_NFC, b""), (TACKY_TEXT_OK, Some(String::new())));
        assert_eq!(norm(TACKY_TEXT_NFC, b"\xff"), (TACKY_TEXT_E_ARG, None));
        assert!(last().starts_with("not utf-8"));
        assert_eq!(norm(9, b"x"), (TACKY_TEXT_E_ARG, None));
        assert_eq!(last(), "unknown normalisation form 9");
        // SAFETY: deliberately NULL out-pointers.
        let rc = unsafe { tacky_text_normalize(TACKY_TEXT_NFC, b"x".as_ptr(), 1, ptr::null_mut(), ptr::null_mut()) };
        assert_eq!(rc, TACKY_TEXT_E_ARG);
        let (mut out, mut len) = (ptr::null_mut(), 0usize);
        // SAFETY: a NULL text with a length.
        let rc = unsafe { tacky_text_normalize(TACKY_TEXT_NFC, ptr::null(), 3, &mut out, &mut len) };
        assert_eq!((rc, out.is_null()), (TACKY_TEXT_E_ARG, true));
    }

    #[test]
    fn precis_answers_a_reason_only_for_a_refused_string() {
        assert_eq!(precis(TACKY_TEXT_IDENTIFIER, b"juliet"), (TACKY_TEXT_OK, None));
        assert_eq!(
            precis(TACKY_TEXT_IDENTIFIER, "\u{2603}".as_bytes()),
            (TACKY_TEXT_OK, Some("U+2603 is a symbol".into()))
        );
        assert_eq!(precis(TACKY_TEXT_FREEFORM, "\u{2603}".as_bytes()), (TACKY_TEXT_OK, None));
        assert_eq!(precis(TACKY_TEXT_FREEFORM, b"\x07").0, TACKY_TEXT_OK);
        assert!(precis(TACKY_TEXT_FREEFORM, b"\x07").1.unwrap().contains("control"));
        assert_eq!(precis(0, b"x"), (TACKY_TEXT_E_ARG, None));
        assert_eq!(precis(TACKY_TEXT_FREEFORM, b"\xc3"), (TACKY_TEXT_E_ARG, None));
        // SAFETY: deliberately NULL out-pointers.
        let rc = unsafe { tacky_text_precis(TACKY_TEXT_FREEFORM, b"x".as_ptr(), 1, ptr::null_mut(), ptr::null_mut()) };
        assert_eq!(rc, TACKY_TEXT_E_ARG);
        // SAFETY: NULL is a no-op.
        unsafe { tacky_text_free(ptr::null_mut(), 0) };
    }
}
