//! The stream reader at its edges: RFC 7395 framing's header and close, a
//! closed stream staying closed, malformed input, and the byte cap tripping
//! in the middle of a tag that has not finished yet.

use tacky_core::stream::error::Error;
use tacky_core::stream::xml::{
    Framing, Incoming, MAX_ATTRIBUTES, MAX_STANZA_BYTES, NS_FRAMING, Reader, Writer,
};

const HEADER: &str = "<?xml version='1.0'?><stream:stream to='test' \
    version='1.0' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>";

fn opened() -> Reader {
    let mut r = Reader::new(Framing::Open);
    r.feed(HEADER.as_bytes());
    assert!(matches!(r.next(), Ok(Some(Incoming::Header(_)))));
    r
}

#[test]
fn framed_open_stanza_and_close_arrive_as_header_stanza_and_closed() {
    let w = Writer::new(Framing::Framed);
    let mut r = Reader::new(Framing::Framed);
    assert_eq!(r.framing(), Framing::Framed);
    r.feed(w.header("example.test", None).as_bytes());
    match r.next() {
        Ok(Some(Incoming::Header(el))) => {
            assert!(el.is("open", NS_FRAMING));
            assert_eq!(el.attr("to"), Some("example.test"));
        }
        other => panic!("expected the <open/> header, got {other:?}"),
    }
    r.feed(b"<message xmlns='jabber:client'><body>hi</body></message>");
    match r.next() {
        Ok(Some(Incoming::Stanza(el))) => {
            // The frame itself, not its first child.
            assert!(el.is("message", "jabber:client"));
        }
        other => panic!("expected the message, got {other:?}"),
    }
    r.feed(w.footer().as_bytes());
    assert!(matches!(r.next(), Ok(Some(Incoming::Closed))));
}

#[test]
fn a_closed_stream_yields_nothing_more_whatever_arrives() {
    let mut r = opened();
    r.feed(b"</stream:stream>");
    assert!(matches!(r.next(), Ok(Some(Incoming::Closed))));
    // Bytes after the close are not a new stream, and not an error either.
    r.feed(b"<message><body>late</body></message>");
    assert!(matches!(r.next(), Ok(None)));
    assert!(matches!(r.next(), Ok(None)));
    // A reset is what starts a new document.
    r.reset();
    r.feed(HEADER.as_bytes());
    assert!(matches!(r.next(), Ok(Some(Incoming::Header(_)))));
}

#[test]
fn malformed_input_is_an_xml_error() {
    for bad in [
        "<message><body>x</wrong></message>",
        "<message><body>&undefined;</body></message>",
        "<undeclared:tag/>",
    ] {
        let mut r = opened();
        r.feed(bad.as_bytes());
        let got = loop {
            match r.next() {
                Ok(Some(Incoming::Stanza(_))) => continue,
                other => break other,
            }
        };
        match got {
            Err(Error::Xml(msg)) => assert!(!msg.is_empty(), "{bad}"),
            other => panic!("{bad}: expected an xml error, got {other:?}"),
        }
    }
}

/// XML 1.0 §3.1 (WFC: Unique Att Spec): an attribute named twice makes the
/// document not well-formed, and RFC 6120 §11.4 wants a `not-well-formed`
/// stream error for it. Until 2026-09-29 the reader accepted it and the last
/// value silently won, so `<message to='a' to='b'/>` read as addressed to `b`
/// -- a parser differential with anything that keeps the first.
#[test]
fn a_duplicated_attribute_is_not_well_formed() {
    let mut r = opened();
    r.feed(b"<message to='a@example.test' to='b@example.test'><body>x</body></message>");
    match r.next() {
        Err(Error::Xml(_)) => {}
        other => panic!("a duplicated attribute was accepted: {other:?}"),
    }
    assert!(
        tacky_core::stream::xml::parse_element("<a xmlns='x' b='1' b='2'/>").is_err(),
        "parse_element accepted a duplicated attribute"
    );
}

/// What the uniqueness rule does not forbid: the same name on another
/// element, the same local name under another prefix, and a name that ends
/// one tag and starts the next.
#[test]
fn the_same_name_on_another_element_or_prefix_is_not_a_duplicate() {
    let mut r = opened();
    r.feed(
        b"<message to='a@example.test' xmlns:x='urn:x' x:to='z'>\
          <body>x</body><thread to='t'/></message>\
          <message to='b@example.test' id='2'/>",
    );
    match r.next() {
        Ok(Some(Incoming::Stanza(el))) => {
            assert_eq!(el.attr("to"), Some("a@example.test"));
            assert_eq!(el.get_child("thread", "jabber:client").and_then(|t| t.attr("to")), Some("t"));
        }
        other => panic!("first stanza: {other:?}"),
    }
    match r.next() {
        Ok(Some(Incoming::Stanza(el))) => assert_eq!(el.attr("to"), Some("b@example.test")),
        other => panic!("second stanza: {other:?}"),
    }
    // A repeat in the stream header is refused like any other.
    let mut h = tacky_core::stream::xml::Reader::new(tacky_core::stream::xml::Framing::Open);
    h.feed(b"<stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' version='1.0' version='2.0'>");
    assert!(matches!(h.next(), Err(Error::Xml(_))), "a header with a repeated attribute was accepted");
}

/// One start tag with tens of thousands of attributes fits the byte cap
/// (` a1f=''` is seven bytes), and the duplicate check used to scan the
/// names seen so far for each one: 80,000 took four seconds under the
/// session's lock, from any contact's message. The tag is refused at
/// MAX_ATTRIBUTES instead, and a tag at the cap still parses, in the stream
/// and through parse_element. "At once" is read off what is left unparsed,
/// not off a clock: the reader stopped at the 257th attribute, so nearly
/// all of the tag is still there, however slow the machine.
#[test]
fn a_start_tag_with_more_attributes_than_the_cap_is_refused_at_once() {
    let attrs = |n: usize| -> String { (0..n).map(|i| format!(" a{i:x}=''")).collect() };
    let mut r = opened();
    let tag = format!("<message><x xmlns='urn:x'{}/></message>", attrs(50_000));
    r.feed(tag.as_bytes());
    match r.next() {
        Err(Error::Xml(msg)) => assert!(msg.contains("attributes"), "{msg}"),
        other => panic!("50,000 attributes in one tag were accepted: {other:?}"),
    }
    let shown = format!("{r:?}");
    let left: usize = shown.split("buffered: ").nth(1).and_then(|t| t.split([',', ' ', '}']).next()).unwrap().parse().unwrap();
    assert!(left > tag.len() * 9 / 10, "the reader read on past the cap: {left} of {} bytes left", tag.len());
    // xmlns counts against the cap like any other attribute.
    let at_cap = format!("<x xmlns='urn:x'{}/>", attrs(MAX_ATTRIBUTES - 1));
    assert_eq!(tacky_core::stream::xml::parse_element(&at_cap).expect("at the cap").attrs().len(), MAX_ATTRIBUTES - 1);
    let over = format!("<x xmlns='urn:x'{}/>", attrs(MAX_ATTRIBUTES));
    assert!(tacky_core::stream::xml::parse_element(&over).is_err(), "one past the cap was accepted");
    let mut r = opened();
    r.feed(format!("<message{}><body>x</body></message>", attrs(MAX_ATTRIBUTES)).as_bytes());
    assert!(matches!(r.next(), Ok(Some(Incoming::Stanza(_)))), "a stanza tag at the cap was refused");
}

#[test]
fn a_stanza_crossing_the_byte_cap_inside_an_unfinished_tag_is_refused() {
    // Text that stays just under the cap as events, then a start tag whose
    // attribute never closes: no event fires for it, so only the charge on
    // the "need more data" path can see the stanza pass the cap.
    let mut r = opened();
    r.feed(b"<message><body>");
    r.feed("x".repeat(MAX_STANZA_BYTES - 100).as_bytes());
    r.feed(b"<b a='");
    r.feed("y".repeat(400).as_bytes());
    let err = loop {
        match r.next() {
            Err(e) => break e,
            Ok(None) => panic!("the byte cap was not enforced on a half-read tag"),
            Ok(Some(other)) => panic!("expected a refusal, got {other:?}"),
        }
    };
    match err {
        Error::Xml(msg) => assert!(msg.contains("byte parser limit"), "{msg}"),
        other => panic!("expected an xml error, got {other}"),
    }
}

#[test]
fn a_reader_debugs_as_its_framing_and_backlog() {
    let mut r = Reader::new(Framing::Open);
    r.feed(b"<?xml");
    let shown = format!("{r:?}");
    assert!(shown.contains("Open") && shown.contains("buffered: 5"), "{shown}");
}

/// RFC 7395's `<close/>` ends the stream as `</stream:stream>` does: what
/// follows it, a frame that would parse, is nothing.
#[test]
fn a_framed_close_yields_nothing_more_whatever_arrives() {
    let w = Writer::new(Framing::Framed);
    let mut r = Reader::new(Framing::Framed);
    r.feed(w.header("example.test", None).as_bytes());
    assert!(matches!(r.next(), Ok(Some(Incoming::Header(_)))));
    r.feed(w.footer().as_bytes());
    assert!(matches!(r.next(), Ok(Some(Incoming::Closed))));
    r.feed(b"<message xmlns='jabber:client'><body>late</body></message>");
    assert!(matches!(r.next(), Ok(None)));
    assert!(matches!(r.next(), Ok(None)));
}

/// What arrives after the footer is not kept: a server that goes on
/// sending grows nothing, and past one stanza's worth of it the reader says
/// so, once.
#[test]
fn bytes_after_the_footer_are_not_buffered() {
    for framing in [Framing::Open, Framing::Framed] {
        let mut r = Reader::new(framing);
        let w = Writer::new(framing);
        r.feed(w.header("example.test", None).as_bytes());
        assert!(matches!(r.next(), Ok(Some(Incoming::Header(_)))));
        r.feed(w.footer().as_bytes());
        assert!(matches!(r.next(), Ok(Some(Incoming::Closed))));
        let chunk = vec![b' '; 64 * 1024];
        let mut refused = 0;
        for _ in 0..(MAX_STANZA_BYTES / chunk.len() + 2) {
            r.feed(&chunk);
            match r.next() {
                Ok(None) => {}
                Err(Error::Xml(m)) => {
                    assert!(m.contains("after"), "{m}");
                    refused += 1;
                }
                other => panic!("{framing:?}: {other:?}"),
            }
            assert!(format!("{r:?}").contains("buffered: 0"), "{framing:?}: {r:?}");
        }
        assert_eq!(refused, 1, "{framing:?}: said once");
        assert!(matches!(r.next(), Ok(None)));
    }
}

/// In RFC 6120 framing the root is the stream header and nothing else: a
/// `<message/>` (or a `<stream>` in another namespace) as the root is not a
/// stream, and is refused rather than reported as its HEADER.
#[test]
fn a_root_that_is_not_a_stream_header_is_refused() {
    for root in [
        "<message xmlns='jabber:client'>",
        "<stream xmlns='urn:not:streams'>",
        "<s:stream xmlns:s='http://etherx.jabber.org/streams' xmlns='jabber:client'>",
    ] {
        let mut r = Reader::new(Framing::Open);
        r.feed(root.as_bytes());
        match r.next() {
            Err(Error::Xml(m)) if root.starts_with("<s:") => panic!("{root}: a prefixed stream header was refused: {m}"),
            Ok(Some(Incoming::Header(h))) if root.starts_with("<s:") => assert!(h.is("stream", "http://etherx.jabber.org/streams")),
            Err(Error::Xml(m)) => assert!(m.contains("not a stream header"), "{root}: {m}"),
            other => panic!("{root}: {other:?}"),
        }
    }
}

/// The byte cap is one stanza's, its start tag included: a stanza whose
/// attributes spend most of a mebibyte and whose body spends most of
/// another is past it, though each half alone is under.
#[test]
fn a_stanza_whose_start_tag_and_body_together_pass_the_cap_is_refused() {
    let mut r = opened();
    let value = "v".repeat(900 * 1024 / 255);
    let attrs: String = (0..255).map(|i| format!(" a{i}='{value}'")).collect();
    r.feed(format!("<message{attrs}><body>").as_bytes());
    r.feed("x".repeat(900 * 1024).as_bytes());
    r.feed(b"</body></message>");
    let got = loop {
        match r.next() {
            Ok(None) => panic!("nothing came of it"),
            other => break other,
        }
    };
    assert!(matches!(&got, Err(Error::Xml(m)) if m.contains("limit")), "{got:?}");
}

/// Namespaces in XML §6.3: two prefixes bound to one namespace naming the
/// same local attribute are the same attribute given twice. minidom keys
/// attributes by the resolved name and would keep one of them.
#[test]
fn an_attribute_given_twice_under_two_prefixes_of_one_namespace_is_refused() {
    let mut r = opened();
    r.feed(b"<message xmlns:a='urn:u' xmlns:b='urn:u' a:x='1' b:x='2'/>");
    let got = r.next();
    assert!(matches!(&got, Err(Error::Xml(m)) if m.contains("given twice")), "{got:?}");
    // A prefix declared further up counts the same.
    let mut r = opened();
    r.feed(b"<message xmlns:a='urn:u'><x xmlns:b='urn:u' a:y='1' b:y='2'/></message>");
    assert!(matches!(r.next(), Err(Error::Xml(_))));
    // Two namespaces, or one and none, are two attributes.
    let mut r = opened();
    r.feed(b"<message xmlns:a='urn:u' xmlns:b='urn:v' a:x='1' b:x='2' x='3'/>");
    let got = r.next();
    assert!(matches!(&got, Ok(Some(Incoming::Stanza(el))) if el.attrs().len() == 3), "{got:?}");
    assert!(tacky_core::stream::xml::parse_element("<m xmlns='x' xmlns:a='urn:u' xmlns:b='urn:u' a:x='1' b:x='2'/>").is_err());
}

/// RFC 6120 §11.1: a stream carries no DTD, no comment and no processing
/// instruction, and a peer that sends one is answered with a
/// restricted-xml stream error. The reader leaves this to rxml, so it is
/// pinned here: each is an error before the header, inside the stream and
/// inside a stanza, never something skipped.
#[test]
fn a_doctype_comment_or_processing_instruction_is_refused() {
    for bad in ["<!DOCTYPE stream>", "<!-- a comment -->", "<?pi data?>"] {
        let mut r = Reader::new(Framing::Open);
        r.feed(format!("{bad}{HEADER}").as_bytes());
        assert!(matches!(r.next(), Err(Error::Xml(_))), "{bad} before the header");
        let mut r = opened();
        r.feed(bad.as_bytes());
        assert!(matches!(r.next(), Err(Error::Xml(_))), "{bad} between stanzas");
        let mut r = opened();
        r.feed(format!("<message>{bad}<body>x</body></message>").as_bytes());
        assert!(matches!(r.next(), Err(Error::Xml(_))), "{bad} in a stanza");
        assert!(tacky_core::stream::xml::parse_element(&format!("<a xmlns='x'>{bad}</a>")).is_err(), "{bad} in a fragment");
    }
}

/// A character reference must name a character XML has (XML 1.0 §4.1, WFC:
/// Legal Character): `&#0;`, a surrogate and U+FFFE are not, in text or in
/// an attribute, and would otherwise reach the host as text no writer can
/// put back. A tab by reference is a character like any other.
#[test]
fn a_char_ref_outside_xml_char_is_refused() {
    for bad in ["&#0;", "&#x1;", "&#xD800;", "&#xDFFF;", "&#xFFFE;", "&#xFFFF;", "&#x110000;"] {
        let mut r = opened();
        r.feed(format!("<message><body>a{bad}b</body></message>").as_bytes());
        assert!(matches!(r.next(), Err(Error::Xml(_))), "{bad} in text");
        let mut r = opened();
        r.feed(format!("<message id='a{bad}b'/>").as_bytes());
        assert!(matches!(r.next(), Err(Error::Xml(_))), "{bad} in an attribute");
    }
    let mut r = opened();
    r.feed(b"<message id='&#x9;'><body>&#x9;&#xA;&#xD;&#x10FFFF;</body></message>");
    let got = r.next();
    let Ok(Some(Incoming::Stanza(el))) = &got else { panic!("{got:?}") };
    assert_eq!(el.attr("id"), Some("\t"));
    assert_eq!(el.get_child("body", "jabber:client").map(|b| b.text()), Some("\t\n\r\u{10FFFF}".to_owned()));
}
