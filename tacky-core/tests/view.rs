//! The element view through the C surface, tacky_stream.h's fragment API:
//! the conversion tests of the JSON tree (src/tree.rs, src/ffi/session.rs)
//! ported to the view that replaces it, the same cases and the same bounds.

use std::ffi::CStr;
use std::ptr;
use std::time::{Duration, Instant};

use minidom::{Element, Node};
use tacky_core::ffi::err::*;
use tacky_core::ffi::xml::*;
use tacky_core::view::{MAX_DEPTH, MAX_ELEMENTS, NS_XML, NsMap, OwnedNode, View, element_from_view};

fn last_error() -> String {
    unsafe { CStr::from_ptr(tacky_stream_last_error()) }.to_string_lossy().into_owned()
}

/// XML text to the owned copy of its view, through tacky_xml_parse.
fn parsed(xml: &str) -> OwnedNode {
    try_parse(xml).unwrap_or_else(|(rc, m)| panic!("{rc}: {m}"))
}

fn try_parse(xml: &str) -> Result<OwnedNode, (i32, String)> {
    let mut doc = ptr::null_mut();
    let rc = unsafe { tacky_xml_parse(xml.as_ptr(), xml.len(), &mut doc) };
    if rc != TACKY_STREAM_OK {
        assert!(doc.is_null());
        return Err((rc, last_error()));
    }
    let n = unsafe { OwnedNode::from_view(tacky_xml_root(doc)) };
    unsafe { tacky_xml_free(doc) };
    Ok(n)
}

/// A view to XML text, through tacky_xml_write.
fn written(n: &OwnedNode) -> String {
    try_write(n).unwrap_or_else(|(rc, m)| panic!("{rc}: {m}"))
}

fn try_write(n: &OwnedNode) -> Result<String, (i32, String)> {
    let v = n.view();
    let mut out = ptr::null_mut();
    let mut len = 0usize;
    let rc = unsafe { tacky_xml_write(v.root(), &mut out, &mut len) };
    if rc != TACKY_STREAM_OK {
        assert!(out.is_null());
        return Err((rc, last_error()));
    }
    let s = String::from_utf8(unsafe { std::slice::from_raw_parts(out, len) }.to_vec()).unwrap();
    unsafe { tacky_xml_bytes_free(out, len) };
    Ok(s)
}

fn view_of(el: &Element) -> Result<OwnedNode, String> {
    View::from_element(el, None).map(|v| unsafe { OwnedNode::from_view(v.root()) })
}

fn element_of(n: &OwnedNode, parent: &str) -> Result<Element, String> {
    let v = n.view();
    unsafe { element_from_view(v.root(), parent, None) }
}

fn nested_xml(levels: usize, close: bool) -> String {
    let mut s = String::from("<a xmlns='x'>");
    s.extend((1..levels).map(|_| "<a>"));
    if close {
        s.extend((0..levels).map(|_| "</a>"));
    }
    s
}

fn nested_node(levels: usize) -> OwnedNode {
    let mut n = OwnedNode::new("a", "");
    for _ in 1..levels {
        n = OwnedNode::new("a", "").child(n);
    }
    n
}

fn nested_element(levels: usize) -> Element {
    let mut el = Element::builder("a", "x").build();
    for _ in 1..levels {
        el = Element::builder("a", "x").append(Node::Element(el)).build();
    }
    el
}

fn depth(n: &OwnedNode) -> usize {
    1 + n.children.first().map_or(0, depth)
}

fn attr<'a>(n: &'a OwnedNode, ns: &str, name: &str) -> Option<&'a str> {
    n.attrs.iter().find(|(a, b, _)| a == ns && b == name).map(|(_, _, v)| v.as_str())
}

#[test]
fn an_element_a_stanza_carried_parses_to_a_view() {
    // An OMEMO SCE envelope, which reaches the host as plaintext bytes and
    // never as an element on the wire.
    let v = parsed(
        "<envelope xmlns='urn:xmpp:sce:1'><content>\
         <body xmlns='jabber:client'>meet me</body></content><rpad>xyz</rpad></envelope>",
    );
    assert_eq!((v.tag.as_str(), v.ns.as_str()), ("envelope", "urn:xmpp:sce:1"));
    assert_eq!(v.children[0].children[0].body, "meet me");
    assert_eq!(v.children[0].children[0].ns, "jabber:client");
    assert_eq!(v.children[1].body, "xyz");
    assert_eq!(v.children[1].ns, "urn:xmpp:sce:1", "inbound ns is always resolved");
}

#[test]
fn a_carried_element_survives_text_and_back() {
    let once = parsed(
        "<extensions xmlns='urn:xmpp:bookmarks:1'>\
         <state xmlns='urn:example:1' pinned='true'>a &amp; b</state></extensions>",
    );
    let twice = parsed(&written(&once));
    assert_eq!(once, twice);
    // The escaping came back as text, not as an entity in the value.
    assert_eq!(twice.children[0].body, "a & b");
    assert_eq!(attr(&twice.children[0], "", "pinned"), Some("true"));
}

#[test]
fn a_bottomless_carried_element_is_refused_and_the_next_parse_works() {
    for xml in [nested_xml(10_000, false), nested_xml(10_000, true), nested_xml(MAX_DEPTH + 1, true)] {
        let (rc, m) = try_parse(&xml).unwrap_err();
        assert_eq!(rc, TACKY_STREAM_E_ARG);
        assert!(m.contains("depth"), "{m}");
    }
    assert_eq!(parsed("<a xmlns='x'><b/></a>").children[0].tag, "b");
}

#[test]
fn a_bottomless_view_is_refused_on_the_way_to_xml() {
    // At the cap is fine, one past is refused by name, and neither direction
    // builds anything that deep.
    assert!(element_of(&nested_node(MAX_DEPTH), "x").is_ok());
    let e = element_of(&nested_node(MAX_DEPTH + 1), "x").unwrap_err();
    assert!(e.contains("deeper than"), "{e}");
    // Through the C surface, a 10,000-deep view: refused, not a stack.
    let (rc, m) = try_write(&OwnedNode { ns: "x".into(), ..nested_node(10_000) }).unwrap_err();
    assert_eq!(rc, TACKY_STREAM_E_ARG);
    assert!(m.contains("deeper than"), "{m}");
    // The element count, for a wide view rather than a deep one.
    let mut wide = OwnedNode::new("r", "x");
    wide.children = vec![OwnedNode::new("a", ""); MAX_ELEMENTS];
    let e = element_of(&wide, "").unwrap_err();
    assert!(e.contains("elements"), "{e}");
    // The inbound converter has the same bound.
    assert!(view_of(&nested_element(MAX_DEPTH)).is_ok());
    let e = view_of(&nested_element(MAX_DEPTH + 1)).unwrap_err();
    assert!(e.contains("deeper than"), "{e}");
}

#[test]
fn a_stanza_at_both_caps_at_once_converts_in_linear_time() {
    // H1 of the 2026-09-25 review: depth times width is what a contact
    // sends. 99 nested <a> around 60,000 <b/> is under every reader cap
    // (100 levels, 65,536 elements, 1 MiB) and converts in one pass.
    const DEPTH: usize = 99;
    const WIDTH: usize = 60_000;
    let mut row = Element::builder("row", "x");
    for _ in 0..WIDTH {
        row = row.append(Node::Element(Element::builder("b", "x").build()));
    }
    let mut el = row.build();
    for _ in 1..DEPTH {
        el = Element::builder("a", "x").append(Node::Element(el)).build();
    }
    let started = Instant::now();
    let view = View::from_element(&el, None).unwrap();
    let took = started.elapsed();
    assert!(took < Duration::from_secs(3), "the conversion took {took:?}");
    assert_eq!(view.len(), DEPTH + WIDTH);
    let mut node = unsafe { &*view.root() };
    for _ in 1..DEPTH {
        assert_eq!(node.n_children, 1);
        node = unsafe { &*node.children };
    }
    assert_eq!(node.n_children, WIDTH);
    // And through the C surface, parsed under the reader's caps.
    let xml = String::from(&el);
    assert!(xml.len() < 1 << 20, "{} bytes", xml.len());
    let started = Instant::now();
    let mut doc = ptr::null_mut();
    assert_eq!(unsafe { tacky_xml_parse(xml.as_ptr(), xml.len(), &mut doc) }, TACKY_STREAM_OK);
    let took = started.elapsed();
    assert!(took < Duration::from_secs(3), "the parse took {took:?}");
    // Written back from the view, the same bytes the element writes.
    let mut out = ptr::null_mut();
    let mut len = 0;
    assert_eq!(unsafe { tacky_xml_write(tacky_xml_root(doc), &mut out, &mut len) }, TACKY_STREAM_OK);
    assert_eq!(unsafe { std::slice::from_raw_parts(out, len) }, xml.as_bytes());
    unsafe {
        tacky_xml_bytes_free(out, len);
        tacky_xml_free(doc);
    }
}

#[test]
fn the_view_is_what_the_tree_was() {
    // The shape, spelt out: the text before the first child is the body,
    // text after a child is that child's tail.
    let el: Element = "<m xmlns='j' a='1'>lead<x>in</x>mid<y xmlns='n' q:z='2' xmlns:q='urn:q'/>end</m>".parse().unwrap();
    let want = OwnedNode::new("m", "j")
        .attr("a", "1")
        .text("lead")
        .child(OwnedNode::new("x", "j").text("in").tail("mid"))
        .child(OwnedNode::new("y", "n").attr_ns("urn:q", "z", "2").tail("end"));
    assert_eq!(view_of(&el).unwrap(), want);
}

#[test]
fn sixty_levels_still_convert_both_ways() {
    let v = parsed(&nested_xml(60, true));
    assert_eq!(depth(&v), 60);
    let xml = written(&v);
    assert_eq!(xml.matches("<a").count(), 60);
    assert_eq!(parsed(&xml), v);
}

#[test]
fn a_parse_that_cannot_work_is_an_argument_error() {
    for bad in ["<open", "", "<a xmlns='x'/><b xmlns='x'/>", "<a xmlns='x'/>stray"] {
        assert_eq!(try_parse(bad).unwrap_err().0, TACKY_STREAM_E_ARG, "{bad:?}");
    }
    // Whitespace after the root is fine.
    assert_eq!(parsed("<a xmlns='x'/>\n ").tag, "a");
}

#[test]
fn a_stanza_survives_the_view_round_trip() {
    let xml = "<message xmlns='jabber:client' to='a@b' type='chat' xml:lang='en'>lead\
               <body>hi &amp; bye</body>tail<x xmlns='urn:x'><y/></x></message>";
    let el: Element = xml.parse().unwrap();
    let v = view_of(&el).unwrap();
    assert_eq!((v.tag.as_str(), v.ns.as_str(), v.body.as_str()), ("message", "jabber:client", "lead"));
    assert_eq!(v.children[0].tail, "tail");
    assert_eq!(v.children[0].body, "hi & bye");
    assert_eq!(v.children[1].ns, "urn:x");
    assert_eq!(attr(&v, NS_XML, "lang"), Some("en"));
    let back = element_of(&v, "jabber:client").unwrap();
    assert_eq!(String::from(&back), String::from(&el));
}

#[test]
fn an_empty_ns_inherits_and_a_bad_view_is_refused() {
    let v = OwnedNode::new("iq", "")
        .attr("type", "get")
        .child(OwnedNode::new("query", "jabber:iq:roster"))
        .child(OwnedNode::new("x", "").text("t"));
    let el = element_of(&v, "jabber:client").unwrap();
    assert_eq!(el.ns(), "jabber:client");
    assert!(el.get_child("query", "jabber:iq:roster").is_some());
    assert!(el.get_child("x", "jabber:client").is_some(), "{}", String::from(&el));
    assert_eq!(element_of(&OwnedNode::new("", "a"), "b").unwrap_err(), "node has no tag");
    assert!(element_of(&OwnedNode::new("a", "").attr("bad name", "v"), "b").is_err());
}

#[test]
fn what_the_xml_writer_would_panic_on_is_refused_up_front() {
    // minidom's builder takes any element name and its encoder then panics;
    // each of these is an error instead.
    let bad = [
        OwnedNode::new("a b", ""),
        OwnedNode::new("a", "").text("ctl\u{1}"),
        OwnedNode::new("a", "").attr("k", "v\u{0}"),
        OwnedNode::new("a", "").child(OwnedNode::new("b", "").tail("\u{c}")),
        OwnedNode::new("a", "").attr_ns("urn:x", "k", "\u{fffe}"),
    ];
    for v in &bad {
        let e = element_of(v, "jabber:client").expect_err(&format!("{v:?}"));
        assert!(e.contains("XML cannot carry") || e.contains("bad element name"), "{e}");
    }
    // What XML does allow still passes, the awkward legal ones included.
    let ok = OwnedNode::new("a", "").text("tab\t nl\n cr\r \u{e000} \u{10ffff}").attr("k", "<>&\"'");
    let el = element_of(&ok, "jabber:client").unwrap();
    assert!(String::from(&el).contains("&lt;&gt;&amp;"), "{}", String::from(&el));
}

#[test]
fn both_helpers_refuse_nulls_and_bad_text() {
    let text = b"<a xmlns='x'/>";
    let mut doc = ptr::null_mut();
    assert_eq!(unsafe { tacky_xml_parse(ptr::null(), 0, &mut doc) }, TACKY_STREAM_E_ARG);
    assert_eq!(last_error(), "null pointer");
    assert_eq!(unsafe { tacky_xml_parse(text.as_ptr(), text.len(), ptr::null_mut()) }, TACKY_STREAM_E_ARG);
    let bad = b"<a xmlns='x'>\xff</a>";
    assert_eq!(unsafe { tacky_xml_parse(bad.as_ptr(), bad.len(), &mut doc) }, TACKY_STREAM_E_ARG);
    assert!(last_error().starts_with("not utf-8: "), "{}", last_error());
    let mut out = ptr::null_mut();
    let mut len = 0usize;
    assert_eq!(unsafe { tacky_xml_write(ptr::null(), &mut out, &mut len) }, TACKY_STREAM_E_ARG);
    assert_eq!(last_error(), "null node");
    let n = OwnedNode::new("a", "x");
    let v = n.view();
    assert_eq!(unsafe { tacky_xml_write(v.root(), ptr::null_mut(), &mut len) }, TACKY_STREAM_E_ARG);
    assert_eq!(unsafe { tacky_xml_write(v.root(), &mut out, ptr::null_mut()) }, TACKY_STREAM_E_ARG);
    assert!(out.is_null() && doc.is_null());
    // NULL is nothing to free, and a NULL doc has no root.
    unsafe {
        tacky_xml_free(ptr::null_mut());
        tacky_xml_bytes_free(ptr::null_mut(), 0);
        assert!(tacky_xml_root(ptr::null()).is_null());
    }
}

#[test]
fn a_component_stream_maps_its_namespace_both_ways() {
    // Inbound, jabber:component:accept, the stanza's and what inherits it,
    // reaches the host as jabber:client; other namespaces pass as they are.
    let el: Element = "<message xmlns='jabber:component:accept' to='a@b'><body>hi</body><x xmlns='urn:x'/></message>"
        .parse()
        .unwrap();
    let map = NsMap::for_stream("jabber:component:accept", true);
    assert_eq!(map, Some(NsMap::COMPONENT_IN));
    let v = View::from_element(&el, map).unwrap();
    let n = unsafe { OwnedNode::from_view(v.root()) };
    assert_eq!((n.ns.as_str(), n.children[0].ns.as_str(), n.children[1].ns.as_str()), ("jabber:client", "jabber:client", "urn:x"));
    // Outbound, the host's jabber:client (stated or inherited) is written
    // in the component namespace.
    let out = NsMap::for_stream("jabber:component:accept", false);
    let back = unsafe { element_from_view(n.view().root(), "jabber:client", out) }.unwrap();
    assert_eq!(String::from(&back), String::from(&el));
    let inherited = OwnedNode::new("presence", "").child(OwnedNode::new("show", ""));
    let el = unsafe { element_from_view(inherited.view().root(), "jabber:client", out) }.unwrap();
    assert_eq!(el.ns(), "jabber:component:accept");
    assert!(el.get_child("show", "jabber:component:accept").is_some());
    // A client stream maps nothing.
    assert_eq!(NsMap::for_stream("jabber:client", true), None);
}

/// The mapping is the stream's default namespace, so it covers the run of
/// elements that inherit it from the root down, and stops at the first
/// element in another namespace: a forwarded `<message/>` (XEP-0297, and
/// carbons, MAM and MUC history over it) must be `jabber:client` on the
/// wire whoever forwards it, and a component's payload nested that way is
/// left alone both ways.
#[test]
fn component_mapping_leaves_forwarded_payloads() {
    let out = NsMap::for_stream("jabber:component:accept", false);
    let host = OwnedNode::new("message", "jabber:client").attr("to", "a@b").child(OwnedNode::new("body", "").text("outer")).child(
        OwnedNode::new("forwarded", "urn:xmpp:forward:0").child(
            OwnedNode::new("message", "jabber:client")
                .attr("from", "c@d")
                .child(OwnedNode::new("body", "").text("inner")),
        ),
    );
    let el = unsafe { element_from_view(host.view().root(), "jabber:client", out) }.unwrap();
    assert_eq!(el.ns(), "jabber:component:accept");
    assert!(el.get_child("body", "jabber:component:accept").is_some(), "{}", String::from(&el));
    let fwd = el.get_child("forwarded", "urn:xmpp:forward:0").unwrap();
    let inner = fwd.get_child("message", "jabber:client").unwrap_or_else(|| panic!("{}", String::from(&el)));
    assert!(inner.get_child("body", "jabber:client").is_some(), "{}", String::from(&el));

    // Inbound, the same shape from the server keeps its jabber:client
    // payload, and a component-namespace element under a foreign parent is
    // the payload's own business.
    let inbound = NsMap::for_stream("jabber:component:accept", true);
    let wire: Element = "<message xmlns='jabber:component:accept'><body>outer</body>\
        <forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:component:accept'><body>inner</body></message></forwarded>\
        </message>"
        .parse()
        .unwrap();
    let v = View::from_element(&wire, inbound).unwrap();
    let n = unsafe { OwnedNode::from_view(v.root()) };
    assert_eq!((n.ns.as_str(), n.children[0].ns.as_str()), ("jabber:client", "jabber:client"));
    let inner = &n.children[1].children[0];
    assert_eq!((inner.ns.as_str(), inner.children[0].ns.as_str()), ("jabber:component:accept", "jabber:component:accept"));
}

/// An attribute value carrying a tab, a newline and a carriage return comes
/// back as it went: the writer escapes them as character references, since
/// a receiver normalises each raw one to a space (XML 1.0 §3.3.3), and the
/// reader keeps what the references name. (In text a raw CR would become
/// a LF, XML 1.0 §2.11; the writer escapes it there too.)
#[test]
fn attribute_values_with_tab_newline_cr_round_trip() {
    let value = "a\tb\nc\rd \r\n e";
    let n = OwnedNode::new("m", "urn:x").attr("v", value).attr_ns("urn:y", "w", value).text(value);
    let text = written(&n);
    let start_tag = &text[..text.find('>').unwrap()];
    assert!(!start_tag.contains(['\t', '\n', '\r']), "{text:?}");
    let back = parsed(&text);
    assert_eq!(back.attrs.iter().map(|(_, _, v)| v.as_str()).collect::<Vec<_>>(), [value, value]);
    assert_eq!(back.body, value);
}
