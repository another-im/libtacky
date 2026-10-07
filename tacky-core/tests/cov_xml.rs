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

/// B1 of the alpha7 audit through the C surface: an attribute of 64 KiB
/// and one of 512 KiB are parsed (rxml's 8 KiB token bound refused them),
/// and one past the stanza bound is refused as the stanza bound refuses,
/// not as a token error.
#[test]
fn a_long_attribute_is_parsed_and_one_past_the_bound_refused_as_the_bound_refuses() {
    for size in [64 * 1024, 512 * 1024] {
        let xml = format!("<a xmlns='x' v='{}'/>", "A".repeat(size));
        let mut doc = ptr::null_mut();
        assert_eq!(unsafe { tacky_xml_parse(xml.as_ptr(), xml.len(), &mut doc) }, TACKY_STREAM_OK, "{}", last_error());
        let root = unsafe { OwnedNode::from_view(tacky_xml_root(doc)) };
        unsafe { tacky_xml_free(doc) };
        assert_eq!(root.attrs.len(), 1);
        assert_eq!(root.attrs[0].2.len(), size);
    }
    let xml = format!("<a xmlns='x' v='{}'/>", "A".repeat(1 << 20));
    let mut doc = ptr::null_mut();
    assert_eq!(unsafe { tacky_xml_parse(xml.as_ptr(), xml.len(), &mut doc) }, TACKY_STREAM_E_ARG);
    assert!(doc.is_null());
    assert!(last_error().contains("stanza exceeds") && !last_error().contains("long name"), "{}", last_error());
}

/// What tacky_xml_write hands out is what tacky_xml_parse takes back: an
/// element longer written than the stanza bound, or with more attributes
/// than a start tag may carry once the writer declares their namespaces,
/// is refused with nothing handed out; at the bound it round-trips.
#[test]
fn the_writer_refuses_what_the_reader_would() {
    let write = |n: &OwnedNode| {
        let v = n.view();
        let mut out = ptr::null_mut();
        let mut len = 7usize;
        let rc = unsafe { tacky_xml_write(v.root(), &mut out, &mut len) };
        let bytes = if out.is_null() { Vec::new() } else { unsafe { std::slice::from_raw_parts(out, len) }.to_vec() };
        unsafe { tacky_xml_bytes_free(out, len) };
        (rc, bytes, len)
    };
    // `<a xmlns="x" v="..."/>`: 19 bytes around the value.
    let fits = (1 << 20) - 19;
    let (rc, bytes, _) = write(&OwnedNode::new("a", "x").attr("v", &"A".repeat(fits)));
    assert_eq!((rc, bytes.len()), (TACKY_STREAM_OK, 1 << 20), "{}", last_error());
    let mut doc = ptr::null_mut();
    assert_eq!(unsafe { tacky_xml_parse(bytes.as_ptr(), bytes.len(), &mut doc) }, TACKY_STREAM_OK, "{}", last_error());
    unsafe { tacky_xml_free(doc) };
    let (rc, bytes, len) = write(&OwnedNode::new("a", "x").attr("v", &"A".repeat(fits + 1)));
    assert_eq!((rc, bytes.len(), len), (TACKY_STREAM_E_ARG, 0, 0));
    assert!(last_error().contains("1048577 bytes written"), "{}", last_error());
    // 255 attributes and the default xmlns: 256, the reader's cap.
    let mut n = OwnedNode::new("a", "x");
    for i in 0..255 {
        n = n.attr(&format!("a{i}"), "v");
    }
    let (rc, bytes, _) = write(&n);
    assert_eq!(rc, TACKY_STREAM_OK, "{}", last_error());
    let mut doc = ptr::null_mut();
    assert_eq!(unsafe { tacky_xml_parse(bytes.as_ptr(), bytes.len(), &mut doc) }, TACKY_STREAM_OK, "{}", last_error());
    unsafe { tacky_xml_free(doc) };
    // One more, or one in a namespace of its own (another declaration).
    let (rc, _, _) = write(&n.clone().attr("over", "v"));
    assert_eq!(rc, TACKY_STREAM_E_ARG);
    assert!(last_error().contains("over the 256"), "{}", last_error());
    let mut m = OwnedNode::new("a", "x");
    for i in 0..253 {
        m = m.attr(&format!("a{i}"), "v");
    }
    let (rc, bytes, _) = write(&m.clone().attr_ns("urn:y", "k", "v"));
    assert_eq!(rc, TACKY_STREAM_OK, "{}", last_error());
    let mut doc = ptr::null_mut();
    assert_eq!(unsafe { tacky_xml_parse(bytes.as_ptr(), bytes.len(), &mut doc) }, TACKY_STREAM_OK, "{}", last_error());
    unsafe { tacky_xml_free(doc) };
    let (rc, _, _) = write(&m.attr_ns("urn:y", "k", "v").attr_ns("urn:z", "k", "v"));
    assert_eq!(rc, TACKY_STREAM_E_ARG);
}
