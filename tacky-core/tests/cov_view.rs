//! The view's edges the round trips of tests/view.rs do not reach: what
//! tests/cov_tree.rs held for the JSON tree, ported, and what only a C view
//! can get wrong (NULL arrays with a count, NULL strings with a length,
//! bytes that are not UTF-8), the header views, and the trust overrides.

use std::ptr;

use minidom::Element;
use tacky_core::view::*;

fn element_of(n: &OwnedNode, parent: &str) -> Result<Element, String> {
    let v = n.view();
    unsafe { element_from_view(v.root(), parent, None) }
}

fn view_of(el: &Element) -> OwnedNode {
    let v = View::from_element(el, None).unwrap();
    unsafe { OwnedNode::from_view(v.root()) }
}

#[test]
fn a_namespaced_attribute_round_trips_as_itself() {
    let n = OwnedNode::new("x", "urn:a").attr_ns("urn:b", "k", "v").attr("plain", "p");
    let back = view_of(&element_of(&n, "jabber:client").unwrap());
    assert!(back.attrs.contains(&("urn:b".into(), "k".into(), "v".into())), "{:?}", back.attrs);
    assert!(back.attrs.contains(&(String::new(), "plain".into(), "p".into())), "{:?}", back.attrs);
}

/// A namespace declaration is the node's `ns`, never an attribute: built,
/// minidom would write XML no parser accepts.
#[test]
fn a_namespace_declaration_smuggled_in_as_an_attribute_is_refused() {
    for (n, want) in [
        (OwnedNode::new("a", "urn:x").attr("xmlns", "urn:y"), "attribute xmlns"),
        (OwnedNode::new("a", "urn:x").attr_ns(NS_XMLNS, "tns0", "urn:y").attr_ns("urn:q", "k", "1"), "attribute xmlns:tns0"),
        (OwnedNode::new("a", "urn:x").child(OwnedNode::new("b", "").attr_ns(NS_XMLNS, "p", "urn:y")), "attribute xmlns:p"),
        (OwnedNode::new("a", NS_XMLNS), "element a"),
    ] {
        let e = element_of(&n, "jabber:client").expect_err(&format!("{n:?}"));
        assert!(e.starts_with(want) && e.contains("a namespace is declared by a node's ns"), "{n:?}: {e}");
    }
    // What stays legal: an attribute merely named like one in another
    // namespace, and xml:lang.
    let n = OwnedNode::new("a", "urn:x").attr_ns("urn:q", "xmlns", "1").attr_ns(NS_XML, "lang", "en");
    let back = view_of(&element_of(&n, "jabber:client").unwrap());
    assert!(back.attrs.contains(&("urn:q".into(), "xmlns".into(), "1".into())), "{back:?}");
    assert!(back.attrs.contains(&(NS_XML.into(), "lang".into(), "en".into())), "{back:?}");
}

#[test]
fn text_after_a_child_is_its_tail_both_ways() {
    let n = OwnedNode::new("p", "urn:a")
        .text("one ")
        .child(OwnedNode::new("b", "").text("two").tail(" three"))
        .child(OwnedNode::new("i", "").text("four"));
    let el = element_of(&n, "").unwrap();
    assert_eq!(el.text(), "one  three");
    let back = view_of(&el);
    assert_eq!(back.body, "one ");
    assert_eq!(back.children[0].tail, " three");
    assert_eq!(back.children[1].tail, "");
    let bad = OwnedNode::new("p", "urn:a").child(OwnedNode::new("b", "").tail("\u{1}"));
    assert_eq!(element_of(&bad, "").unwrap_err(), "text contains U+0001, which XML cannot carry");
}

#[test]
fn a_view_past_the_readers_caps_is_refused_before_it_is_built() {
    let mut n = OwnedNode::new("leaf", "");
    for _ in 0..MAX_DEPTH {
        n = OwnedNode::new("n", "").child(n);
    }
    assert_eq!(element_of(&n, "urn:a").unwrap_err(), format!("tree nested deeper than {MAX_DEPTH} levels"));
    assert!(element_of(&n.children[0], "urn:a").is_ok(), "exactly at the cap is fine");
    let mut wide = OwnedNode::new("w", "");
    wide.children = vec![OwnedNode::new("c", ""); MAX_ELEMENTS];
    assert_eq!(element_of(&wide, "urn:a").unwrap_err(), format!("tree holds more than {MAX_ELEMENTS} elements"));
    wide.children.pop();
    assert!(element_of(&wide, "urn:a").is_ok());
    // Inbound, the same count: one element more than the reader reads.
    let mut b = minidom::Element::builder("w", "urn:a");
    for _ in 0..MAX_ELEMENTS {
        b = b.append(minidom::Node::Element(Element::builder("c", "urn:a").build()));
    }
    let e = View::from_element(&b.build(), None).unwrap_err();
    assert_eq!(e, format!("element holds more than {MAX_ELEMENTS} elements"));
}

#[test]
fn a_namespaced_attribute_with_a_bad_name_is_refused_by_name() {
    let n = OwnedNode::new("x", "urn:a").attr_ns("urn:b", "no good", "v");
    assert_eq!(element_of(&n, "").unwrap_err(), "bad attribute name \"no good\"");
}

/// What a C host can hand in that a Rust one cannot: arrays NULL with a
/// count, strings NULL with a length or not UTF-8. Each is refused by name.
#[test]
fn a_malformed_c_view_is_refused_and_nothing_is_read_past_it() {
    let base = OwnedNode::new("a", "urn:x").attr("k", "v").child(OwnedNode::new("b", ""));
    let lent = base.view();
    let good = unsafe { *lent.root() };
    let check = |n: tacky_xml_node_t, want: &str| {
        let e = unsafe { element_from_view(&n, "", None) }.unwrap_err();
        assert!(e.starts_with(want), "{want}: {e}");
    };
    check(tacky_xml_node_t { attrs: ptr::null(), ..good }, "attrs: NULL with a count of 1");
    check(tacky_xml_node_t { children: ptr::null(), ..good }, "children: NULL with a count of 1");
    check(tacky_xml_node_t { tag: tacky_str_t { p: ptr::null(), len: 3 }, ..good }, "tag: NULL with a length");
    let latin1 = b"caf\xe9";
    check(tacky_xml_node_t { body: tacky_str_t { p: latin1.as_ptr().cast(), len: 4 }, ..good }, "body: not UTF-8");
    let bad_attr = [tacky_xml_attr_t { ns: tacky_str_t::EMPTY, name: tacky_str_t::of("k"), value: tacky_str_t { p: latin1.as_ptr().cast(), len: 4 } }];
    check(tacky_xml_node_t { attrs: bad_attr.as_ptr(), ..good }, "attribute value: not UTF-8");
    assert_eq!(unsafe { element_from_view(ptr::null(), "", None) }.unwrap_err(), "null node");
    // A length of 0 is "" whatever the pointer: NULL arrays and strings are
    // fine with nothing in them.
    let bare = tacky_xml_node_t { attrs: ptr::null(), n_attrs: 0, children: ptr::null(), n_children: 0, body: tacky_str_t { p: ptr::null(), len: 0 }, ..good };
    assert!(unsafe { element_from_view(&bare, "", None) }.is_ok());
    // A garbage count is refused before a slice is formed from it: the
    // pointers are real but the counts run far past them.
    check(tacky_xml_node_t { n_attrs: usize::MAX / 2, ..good }, "element a has 9223372036854775807 attributes");
    check(tacky_xml_node_t { n_children: usize::MAX / 2, ..good }, "element a has 9223372036854775807 children");
}

#[test]
fn an_inbound_view_points_nowhere_it_should_not() {
    let el: Element = "<a xmlns='urn:x'><b/>t<c k='1'/></a>".parse().unwrap();
    let v = View::from_element(&el, None).unwrap();
    assert!(!v.is_empty());
    let root = unsafe { &*v.root() };
    // No attributes, no array; the empty strings are a static "", never NULL.
    assert!(root.attrs.is_null() && root.n_attrs == 0);
    assert!(!root.body.p.is_null() && root.body.len == 0);
    assert!(root.tail.len == 0);
    // Children contiguous, in order, the tail with its child.
    let kids = unsafe { std::slice::from_raw_parts(root.children, root.n_children) };
    assert_eq!(kids.len(), 2);
    assert_eq!(unsafe { kids[0].tail.as_str("t") }.unwrap(), "t");
    assert_eq!(kids[1].n_attrs, 1);
    assert!(format!("{v:?}").contains("nodes: 3"));
}

#[test]
fn a_header_view_carries_its_xmlns_and_reads_back() {
    let h = View::header("stream", "http://etherx.jabber.org/streams", &[
        ("", "xmlns", "jabber:client"),
        ("", "id", "s1"),
        (NS_XML, "lang", "en"),
    ]);
    let n = unsafe { OwnedNode::from_view(h.root()) };
    assert_eq!(n.tag, "stream");
    assert_eq!(n.attrs[0], (String::new(), "xmlns".into(), "jabber:client".into()));
    // The host's header as tacky_stream_open reads it: xmlns allowed.
    let (tag, attrs) = unsafe { header_from_view(h.root()) }.unwrap();
    assert_eq!(tag, "stream");
    assert_eq!(attrs.len(), 3);
    // Refused: children, text, a declaration in the xmlns namespace, a bad
    // name, NULL.
    let bad = [
        OwnedNode::new("open", "").child(OwnedNode::new("x", "")),
        OwnedNode::new("open", "").text("x"),
        OwnedNode::new("open", "").attr_ns(NS_XMLNS, "stream", "x"),
        OwnedNode::new("open", "").attr("a b", "x"),
        OwnedNode::new("o pen", ""),
    ];
    for b in &bad {
        assert!(unsafe { header_from_view(b.view().root()) }.is_err(), "{b:?}");
    }
    assert!(unsafe { header_from_view(ptr::null()) }.is_err());
    // Whitespace is no text.
    assert!(unsafe { header_from_view(OwnedNode::new("open", "").text("\n ").view().root()) }.is_ok());
}

#[cfg(feature = "net")]
#[test]
fn trust_overrides_are_read_from_the_array_and_refused_by_name() {
    let hex = "AB".repeat(32);
    let ov = |host: &str, sha: &str, until: i64| tacky_trust_override_t {
        host: tacky_str_t::of(host),
        sha256_hex: tacky_str_t::of(sha),
        ignore_until: until,
        ignore_sha256_hex: tacky_str_t::EMPTY,
    };
    let host = String::from("example.org");
    let cd = "CD".repeat(32);
    let bound = tacky_trust_override_t { ignore_sha256_hex: tacky_str_t::of(&cd), ..ov(&host, "", 99) };
    let arr = [ov(&host, &hex, 0), bound, ov(&host, "", -5)];
    let got = unsafe { trust_overrides(arr.as_ptr(), arr.len()) }.unwrap();
    assert_eq!(got.len(), 3);
    assert_eq!(got[0].sha256, Some([0xab; 32]));
    assert_eq!((got[0].ignore_until, got[0].ignore_sha256), (None, None));
    assert_eq!((got[1].sha256, got[1].ignore_until, got[1].ignore_sha256), (None, Some(99), Some([0xcd; 32])));
    assert_eq!(got[2].ignore_until, None, "a negative is no exception");
    let bad = tacky_trust_override_t { ignore_sha256_hex: tacky_str_t::of("zz"), ..ov(&host, "", 99) };
    let e = unsafe { trust_overrides([bad].as_ptr(), 1) }.unwrap_err();
    assert!(e.contains("is not a SHA-256 fingerprint"), "{e}");
    assert!(unsafe { trust_overrides(ptr::null(), 0) }.unwrap().is_empty());
    assert!(unsafe { trust_overrides(ptr::null(), 1) }.unwrap_err().contains("NULL"));
    let e = unsafe { trust_overrides([ov("", &hex, 0)].as_ptr(), 1) }.unwrap_err();
    assert_eq!(e, "tls_overrides: an entry names no host");
    let e = unsafe { trust_overrides([ov(&host, "zz", 0)].as_ptr(), 1) }.unwrap_err();
    assert!(e.contains("is not a SHA-256 fingerprint"), "{e}");
}

#[cfg(feature = "net")]
#[test]
fn a_cert_report_view_holds_its_strings() {
    let r = tacky_core::stream::certtrust::CertReport {
        host: "h.example".into(),
        reason: "expired",
        detail: "".into(),
        sha256: [7; 32],
        subject: "CN=h".into(),
        issuer: "CN=ca".into(),
        not_before: Some(10),
        not_after: None,
    };
    let v = CertReportView::new(&r);
    let c = unsafe { &*v.as_ptr() };
    let s = |t: &tacky_str_t| unsafe { t.as_str("r") }.unwrap().to_owned();
    assert_eq!((s(&c.host), s(&c.reason), s(&c.detail), s(&c.subject), s(&c.issuer)),
               ("h.example".into(), "expired".into(), String::new(), "CN=h".into(), "CN=ca".into()));
    assert_eq!(c.sha256, [7; 32]);
    assert_eq!((c.not_before, c.not_after), (10, i64::MIN));
    assert_eq!(v.get().not_before, 10);
    assert_eq!(tacky_cert_report_t::EMPTY.not_after, i64::MIN);
}
