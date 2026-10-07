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
/// and through parse_element.
#[test]
fn a_start_tag_with_more_attributes_than_the_cap_is_refused_at_once() {
    let attrs = |n: usize| -> String { (0..n).map(|i| format!(" a{i:x}=''")).collect() };
    let started = std::time::Instant::now();
    let mut r = opened();
    r.feed(format!("<message><x xmlns='urn:x'{}/></message>", attrs(50_000)).as_bytes());
    match r.next() {
        Err(Error::Xml(msg)) => assert!(msg.contains("attributes"), "{msg}"),
        other => panic!("50,000 attributes in one tag were accepted: {other:?}"),
    }
    assert!(
        started.elapsed() < std::time::Duration::from_millis(500),
        "refusing took {:?}",
        started.elapsed()
    );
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
