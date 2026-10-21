//! Fragments: tacky_core.h's `tacky_xml_*`, the element view for XML that
//! never was an element on the wire.
//!
//! An OMEMO SCE envelope recovered from a decrypted payload, a bookmark's
//! `<extensions/>`, a push payload: XML a stanza *carries*, which the host
//! owns as a tree and should not need a parser for. [`tacky_xml_parse`](crate::ffi::xml::tacky_xml_parse)
//! reads it under the stream reader's bounds (1 MiB, 100 levels, 65,536
//! elements, refused while building, never after), and [`tacky_xml_write`](crate::ffi::xml::tacky_xml_write)
//! serialises a view under the same bounds and the refusals of
//! [`crate::view::element_from_view`]. Until 2026-10-07 fragments crossed
//! as JSON text.
//!
//! The codes are the stream's ([`crate::ffi::err`]); the view's ownership is
//! tacky_core.h's: a parsed document holds its arena until
//! [`tacky_xml_free`](crate::ffi::xml::tacky_xml_free), which zeroes it, and the bytes [`tacky_xml_write`](crate::ffi::xml::tacky_xml_write)
//! hands out are zeroed by [`tacky_xml_bytes_free`](crate::ffi::xml::tacky_xml_bytes_free). Every function may be
//! called from any thread.

use std::ffi::c_int;
use std::ptr;

use crate::ffi::err::{TACKY_STREAM_E_ARG, TACKY_STREAM_OK, fail, guard, guard_unit};
use crate::view::{View, element_from_view, tacky_xml_node_t};

/// One parsed element and the arena its view lives in; `tacky_xml_doc_t`,
/// opaque, in tacky_core.h.
#[allow(non_camel_case_types)]
#[derive(Debug)]
pub struct tacky_xml_doc {
    view: View,
}

/// Parse exactly one element from `len` bytes of UTF-8 at `text` into
/// `*out`, freed with [`tacky_xml_free`]; `*out` is NULL on failure.
///
/// A NULL, bytes that are not UTF-8, XML that is not one complete
/// well-formed element (whitespace may follow it, nothing else may), or XML
/// past 1 MiB, 100 levels or 65,536 elements is `TACKY_STREAM_E_ARG`, the
/// message naming what tripped.
///
/// # Safety
///
/// `text` readable for `len` bytes; `out` valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_xml_parse(text: *const u8, len: usize, out: *mut *mut tacky_xml_doc) -> c_int {
    guard(|| {
        if out.is_null() {
            return fail(TACKY_STREAM_E_ARG, "null pointer");
        }
        // SAFETY: valid per contract.
        unsafe { *out = ptr::null_mut() };
        if text.is_null() {
            return fail(TACKY_STREAM_E_ARG, "null pointer");
        }
        // SAFETY: per contract.
        let bytes = unsafe { std::slice::from_raw_parts(text, len) };
        let s = match std::str::from_utf8(bytes) {
            Ok(s) => s,
            Err(e) => return fail(TACKY_STREAM_E_ARG, format!("not utf-8: {e}")),
        };
        // Never `s.parse::<Element>()`: that builds as deep as the bytes say,
        // and the result is dropped recursively. This refuses while building.
        let el = match crate::stream::xml::parse_element(s) {
            Ok(el) => el,
            Err(e) => return fail(TACKY_STREAM_E_ARG, format!("xml: {e}")),
        };
        match View::from_element(&el, None) {
            Ok(view) => {
                // SAFETY: valid per contract.
                unsafe { *out = Box::into_raw(Box::new(tacky_xml_doc { view })) };
                TACKY_STREAM_OK
            }
            Err(m) => fail(TACKY_STREAM_E_ARG, m),
        }
    })
}

/// The parsed element, valid until [`tacky_xml_free`]; NULL for NULL.
///
/// # Safety
///
/// `d` NULL or a live document.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_xml_root(d: *const tacky_xml_doc) -> *const tacky_xml_node_t {
    if d.is_null() {
        return ptr::null();
    }
    // SAFETY: live per contract.
    unsafe { &*d }.view.root()
}

/// Zero and free a parsed document; NULL is ignored.
///
/// # Safety
///
/// `d` NULL or a live document, freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_xml_free(d: *mut tacky_xml_doc) {
    guard_unit(|| {
        if !d.is_null() {
            // SAFETY: from `tacky_xml_parse`, freed once per contract; the
            // view zeroes itself as it drops.
            drop(unsafe { Box::from_raw(d) });
        }
    })
}

/// Serialise the view at `el` to UTF-8 in `*out`, `*out_len` bytes, freed
/// with [`tacky_xml_bytes_free`]; `*out` is NULL on failure.
///
/// The root inherits no namespace (a carried element declares its own; one
/// that does not is written without). A view the writer could not serialise
/// is `TACKY_STREAM_E_ARG` before anything is built: see
/// [`crate::view::element_from_view`]. So is one longer written than
/// [`tacky_xml_parse`] reads back (the stanza bound, 1 MiB): nothing is
/// handed out that this library would refuse.
///
/// # Safety
///
/// `el` NULL or a view readable during the call; `out`, `out_len` valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_xml_write(el: *const tacky_xml_node_t, out: *mut *mut u8, out_len: *mut usize) -> c_int {
    guard(|| {
        if out.is_null() || out_len.is_null() {
            return fail(TACKY_STREAM_E_ARG, "null pointer");
        }
        // SAFETY: valid per contract.
        unsafe {
            *out = ptr::null_mut();
            *out_len = 0;
        }
        // SAFETY: per contract.
        let element = match unsafe { element_from_view(el, "", None) } {
            Ok(e) => e,
            Err(m) => return fail(TACKY_STREAM_E_ARG, m),
        };
        let mut buf = match crate::stream::xml::write_element(&element) {
            Ok(b) => b,
            Err(e) => return fail(TACKY_STREAM_E_ARG, format!("xml: {e}")),
        };
        if let Err(m) = crate::stream::xml::check_written(buf.len()) {
            crate::view::wipe(&mut buf);
            return fail(TACKY_STREAM_E_ARG, m);
        }
        let b = buf.into_boxed_slice();
        // SAFETY: valid per contract.
        unsafe {
            *out_len = b.len();
            *out = Box::into_raw(b).cast::<u8>();
        }
        TACKY_STREAM_OK
    })
}

/// Zero and free what [`tacky_xml_write`] handed out; NULL is ignored.
///
/// # Safety
///
/// `p`/`len` exactly as handed out, freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_xml_bytes_free(p: *mut u8, len: usize) {
    guard_unit(|| {
        if p.is_null() {
            return;
        }
        // SAFETY: a boxed slice's raw parts, capacity equal to length.
        unsafe {
            let mut v = Vec::from_raw_parts(p, len, len);
            crate::view::wipe(&mut v);
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_root_of_no_document_is_null() {
        // SAFETY: NULL is allowed.
        assert!(unsafe { tacky_xml_root(ptr::null()) }.is_null());
    }
}
