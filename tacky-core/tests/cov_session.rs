//! The XML boundary's refusals through the C surface: null pointers, text
//! that is not UTF-8, and a tree that is not an element.

use std::ffi::CStr;
use std::ptr;

use tacky_core::ffi::session::*;

fn last_error() -> String {
    unsafe { CStr::from_ptr(tacky_core::ffi::axs_last_error()) }.to_string_lossy().into_owned()
}

#[test]
fn parse_and_write_refuse_null_pointers() {
    let text = b"<a xmlns='x'/>";
    let mut out: *mut u8 = ptr::null_mut();
    let mut len = 0usize;
    type F = unsafe extern "C" fn(*const u8, usize, *mut *mut u8, *mut usize) -> i32;
    for f in [axs_parse_element as F, axs_write_element as F] {
        assert_eq!(unsafe { f(ptr::null(), 0, &mut out, &mut len) }, AXS_E_ARG);
        assert_eq!(last_error(), "null pointer");
        assert_eq!(unsafe { f(text.as_ptr(), text.len(), ptr::null_mut(), &mut len) }, AXS_E_ARG);
        assert_eq!(unsafe { f(text.as_ptr(), text.len(), &mut out, ptr::null_mut()) }, AXS_E_ARG);
    }
    assert!(out.is_null());
    // A null buffer is nothing to free.
    unsafe { axs_free(ptr::null_mut(), 0) };
}

#[test]
fn text_that_is_not_utf8_is_refused_by_name() {
    let bad = b"<a xmlns='x'>\xff\xfe</a>";
    let mut out: *mut u8 = ptr::null_mut();
    let mut len = 0usize;
    assert_eq!(unsafe { axs_parse_element(bad.as_ptr(), bad.len(), &mut out, &mut len) }, AXS_E_ARG);
    assert!(last_error().starts_with("not utf-8:"), "{}", last_error());
    assert!(out.is_null());
}

#[test]
fn a_tree_that_is_not_an_element_is_refused_before_any_xml_is_written() {
    for tree in [r#"{"ns":"x"}"#, r#"{"tag":"a b","ns":"x"}"#, r#"[1,2]"#] {
        let mut out: *mut u8 = ptr::null_mut();
        let mut len = 0usize;
        assert_eq!(unsafe { axs_write_element(tree.as_ptr(), tree.len(), &mut out, &mut len) }, AXS_E_ARG, "{tree}");
        assert!(out.is_null(), "{tree}");
        assert!(!last_error().is_empty() && !last_error().starts_with("json:"), "{tree}: {}", last_error());
    }
}
