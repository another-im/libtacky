//! Text preparation a host's protocol code needs and Tcl has no tables for:
//! RFC 4013 SASLprep, the stringprep (RFC 3454) profile RFC 5802 §2.2 and
//! RFC 7677 apply to a SCRAM password and username before they are hashed
//! or sent (the session's scram.tcl and sasl.tcl, since 2026-11-20).
//!
//! The string is prepared as a *query* (RFC 5802 §2.2: "unassigned Unicode
//! code points are allowed"): non-ASCII spaces become U+0020, the characters
//! "commonly mapped to nothing" go, the result is NFKC, and prohibited output
//! (RFC 4013 §2.3) or a bidirectional violation (RFC 3454 §6) is refused with
//! a message naming what tripped. The tables are the `stringprep` crate's,
//! NFKC is `unicode-normalization`'s. A string of printable ASCII comes back
//! as it went in.
//!
//! The bytes [`tacky_saslprep`](crate::ffi::saslprep::tacky_saslprep) hands
//! out are freed (and zeroed: a password) by
//! [`tacky_xml_bytes_free`](crate::ffi::xml::tacky_xml_bytes_free).

use std::ffi::c_int;
use std::ptr;

use stringprep::tables;
use unicode_normalization::UnicodeNormalization;

use crate::ffi::err::{TACKY_STREAM_E_ARG, TACKY_STREAM_OK, fail, guard};

/// RFC 4013 SASLprep of `s` as a query string, or why it is refused.
///
/// # Errors
///
/// The prohibited character (as U+XXXX) or the bidirectional rule broken.
pub fn saslprep(s: &str) -> Result<String, String> {
    if s.chars().all(|c| c.is_ascii() && !tables::ascii_control_character(c)) {
        return Ok(s.to_owned());
    }
    // 2.1: mapping.
    let mapped = s
        .chars()
        .filter(|&c| !tables::commonly_mapped_to_nothing(c))
        .map(|c| if tables::non_ascii_space_character(c) { ' ' } else { c });
    // 2.2: NFKC.
    let out: String = mapped.nfkc().collect();
    // 2.3: prohibited output.
    if let Some(c) = out.chars().find(|&c| {
        tables::non_ascii_space_character(c)
            || tables::ascii_control_character(c)
            || tables::non_ascii_control_character(c)
            || tables::private_use(c)
            || tables::non_character_code_point(c)
            || tables::surrogate_code(c)
            || tables::inappropriate_for_plain_text(c)
            || tables::inappropriate_for_canonical_representation(c)
            || tables::change_display_properties_or_deprecated(c)
            || tables::tagging_character(c)
    }) {
        return Err(format!("U+{:04X} is prohibited (RFC 4013 2.3)", u32::from(c)));
    }
    // 2.4: bidirectional characters (RFC 3454 §6).
    if out.chars().any(tables::bidi_r_or_al) {
        if out.chars().any(tables::bidi_l) {
            return Err("right-to-left and left-to-right characters mixed (RFC 3454 6)".into());
        }
        let first = out.chars().next().is_some_and(tables::bidi_r_or_al);
        let last = out.chars().next_back().is_some_and(tables::bidi_r_or_al);
        if !first || !last {
            return Err("right-to-left text that does not begin and end right-to-left (RFC 3454 6)".into());
        }
    }
    // 2.5: unassigned code points are allowed in a query.
    Ok(out)
}

/// SASLprep (RFC 4013, as a query) the `len` bytes of UTF-8 at `text` into
/// `*out`/`*out_len`, freed with
/// [`tacky_xml_bytes_free`](crate::ffi::xml::tacky_xml_bytes_free); `*out`
/// is NULL on failure.
///
/// Bytes that are not UTF-8, prohibited output and a bidirectional violation
/// are `TACKY_STREAM_E_ARG`, the message naming what tripped. An empty string
/// is an empty answer (`*out` NULL, `*out_len` 0, TACKY_STREAM_OK).
///
/// # Safety
///
/// `text` readable for `len` bytes (NULL only with `len` 0); `out`, `out_len`
/// valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_saslprep(text: *const u8, len: usize, out: *mut *mut u8, out_len: *mut usize) -> c_int {
    guard(|| {
        if out.is_null() || out_len.is_null() || (text.is_null() && len > 0) {
            return fail(TACKY_STREAM_E_ARG, "null pointer");
        }
        // SAFETY: valid per contract.
        unsafe {
            *out = ptr::null_mut();
            *out_len = 0;
        }
        if len == 0 {
            return TACKY_STREAM_OK;
        }
        // SAFETY: readable for len bytes per contract.
        let bytes = unsafe { std::slice::from_raw_parts(text, len) };
        let Ok(s) = std::str::from_utf8(bytes) else {
            return fail(TACKY_STREAM_E_ARG, "saslprep: not UTF-8");
        };
        let prepared = match saslprep(s) {
            Ok(p) => p,
            Err(m) => return fail(TACKY_STREAM_E_ARG, format!("saslprep: {m}")),
        };
        let b = prepared.into_bytes().into_boxed_slice();
        // SAFETY: valid per contract.
        unsafe {
            *out_len = b.len();
            *out = Box::into_raw(b).cast::<u8>();
        }
        TACKY_STREAM_OK
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// RFC 4013 §3's examples, U+0007 refused, and the query rule.
    #[test]
    fn the_rfc_4013_examples_prepare_as_the_rfc_says() {
        assert_eq!(saslprep("I\u{00AD}X").unwrap(), "IX");
        assert_eq!(saslprep("user").unwrap(), "user");
        assert_eq!(saslprep("USER").unwrap(), "USER");
        assert_eq!(saslprep("\u{00AA}").unwrap(), "a");
        assert_eq!(saslprep("\u{2168}").unwrap(), "IX");
        assert!(saslprep("\u{0007}").unwrap_err().contains("U+0007"));
        assert!(saslprep("\u{0627}\u{0031}").unwrap_err().contains("right-to-left"));
        // A non-ASCII space is a space; NFKC composes a decomposed letter.
        assert_eq!(saslprep("pass\u{00A0}word").unwrap(), "pass word");
        assert_eq!(saslprep("e\u{0301}t\u{00E9}").unwrap(), "\u{00E9}t\u{00E9}");
        assert_eq!(saslprep("\u{FB01}x").unwrap(), "fix");
        // Unassigned code points are allowed in a query (RFC 5802 2.2).
        assert_eq!(saslprep("a\u{0378}").unwrap(), "a\u{0378}");
        // Printable ASCII goes through as it is.
        assert_eq!(saslprep("p@ss w0rd!~").unwrap(), "p@ss w0rd!~");
    }

    #[test]
    fn the_c_entry_point_hands_out_the_prepared_bytes_and_refuses_what_saslprep_refuses() {
        let mut out = ptr::null_mut();
        let mut n = 0usize;
        let s = "I\u{00AD}X";
        // SAFETY: valid pointers.
        assert_eq!(unsafe { tacky_saslprep(s.as_ptr(), s.len(), &raw mut out, &raw mut n) }, TACKY_STREAM_OK);
        // SAFETY: handed out above.
        assert_eq!(unsafe { std::slice::from_raw_parts(out, n) }, b"IX");
        // SAFETY: handed out above, freed once.
        unsafe { crate::ffi::xml::tacky_xml_bytes_free(out, n) };
        let bad = [0xffu8, 0x41];
        // SAFETY: valid pointers.
        assert_eq!(unsafe { tacky_saslprep(bad.as_ptr(), 2, &raw mut out, &raw mut n) }, TACKY_STREAM_E_ARG);
        assert!(out.is_null());
        // SAFETY: valid pointers; NULL with length 0.
        assert_eq!(unsafe { tacky_saslprep(ptr::null(), 0, &raw mut out, &raw mut n) }, TACKY_STREAM_OK);
        assert_eq!(n, 0);
    }
}
