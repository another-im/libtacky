//! The fragment API's refusals through the C surface, what tests/cov_session.rs
//! held for the JSON fragments until 2026-10-07: text that is not UTF-8 and a view that is not an element,
//! each refused by name with nothing handed out.

use std::ffi::CStr;
use std::ptr;

use tacky_core::ffi::err::*;
use tacky_core::ffi::xml::*;
use tacky_core::view::OwnedNode;

fn last_error() -> String {
    unsafe { CStr::from_ptr(tacky_stream_last_error()) }.to_string_lossy().into_owned()
}

#[test]
fn text_that_is_not_utf8_is_refused_by_name() {
    let bad = b"<a xmlns='x'>\xff\xfe</a>";
    let mut doc = ptr::null_mut();
    assert_eq!(unsafe { tacky_xml_parse(bad.as_ptr(), bad.len(), &mut doc) }, TACKY_STREAM_E_ARG);
    assert!(last_error().starts_with("not utf-8:"), "{}", last_error());
    assert!(doc.is_null());
}

#[test]
fn a_view_that_is_not_an_element_is_refused_before_any_xml_is_written() {
    for n in [OwnedNode::new("", "x"), OwnedNode::new("a b", "x"), OwnedNode::new("a", "x").attr("", "v")] {
        let v = n.view();
        let mut out = ptr::null_mut();
        let mut len = 7usize;
        assert_eq!(unsafe { tacky_xml_write(v.root(), &mut out, &mut len) }, TACKY_STREAM_E_ARG, "{n:?}");
        assert!(out.is_null() && len == 0, "{n:?}");
        assert!(!last_error().is_empty(), "{n:?}");
    }
}

#[test]
fn a_fragment_past_a_mebibyte_is_refused() {
    let body = "x".repeat(1 << 20);
    let xml = format!("<a xmlns='x'>{body}</a>");
    let mut doc = ptr::null_mut();
    assert_eq!(unsafe { tacky_xml_parse(xml.as_ptr(), xml.len(), &mut doc) }, TACKY_STREAM_E_ARG);
    assert!(doc.is_null());
}

#[test]
fn a_root_without_a_namespace_is_written_without_one() {
    let n = OwnedNode::new("a", "").child(OwnedNode::new("b", ""));
    let v = n.view();
    let mut out = ptr::null_mut();
    let mut len = 0usize;
    assert_eq!(unsafe { tacky_xml_write(v.root(), &mut out, &mut len) }, TACKY_STREAM_OK);
    let s = String::from_utf8(unsafe { std::slice::from_raw_parts(out, len) }.to_vec()).unwrap();
    unsafe { tacky_xml_bytes_free(out, len) };
    assert_eq!(s, "<a><b/></a>");
}
