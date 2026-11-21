//! The stream ABI against the relay in echo mode: connect, OPEN, the header
//! and its restart, elements both ways in both framings, the TLS policies,
//! the component mapping, and the end of a connection however it comes.

mod stream_support;

use std::time::{Duration, Instant};

use stream_support::*;
use tacky_core::view::OwnedNode;

fn echoed(c: &Client, id: &str) {
    let wire = c.send_ok(&message(id, "hello"));
    assert!(wire > 40, "{wire}");
    let back = c.expect_element();
    assert_eq!((back.tag.as_str(), back.ns.as_str()), ("message", "jabber:client"));
    assert_eq!(attr(&back, "id"), Some(id));
    assert_eq!(back.children[0].body, "hello");
    assert_eq!(back.children[0].ns, "jabber:client");
}

#[test]
fn a_plain_stream_opens_and_echoes_an_element() {
    let (_r, c, link) = echo(Mode::Plain, TLS_NONE);
    assert_eq!((link.transport.as_str(), link.encrypted, link.opened), ("tcp", false, false));
    assert_eq!((link.endpoint_source.as_str(), link.host.as_str()), ("manual", "127.0.0.1"));
    let h = c.open_and_read();
    assert_eq!((h.tag.as_str(), h.ns.as_str()), ("stream", STREAMS));
    assert_eq!(attr(&h, "id"), Some("r1"));
    assert_eq!(attr(&h, "xmlns"), Some("jabber:client"));
    assert_eq!(attr(&h, "from"), Some("localhost"));
    echoed(&c, "m1");
}

#[test]
fn starttls_required_speaks_the_preamble_as_trace_and_hands_over_the_secured_stream() {
    let r = relay::spawn(RelayConfig::echo(Mode::StartTls));
    let c = Client::new();
    assert_eq!(c.connect(&Cfg::relay(&r, Mode::StartTls, TLS_REQUIRED)), OK);
    let (open, before) = c.until(|e| matches!(e, Ev::Open(_)));
    let Ev::Open(link) = open else { unreachable!() };
    assert!(link.encrypted && !link.direct_tls && !link.opened);
    assert_eq!(link.tls_version, "TLSv1.3");
    assert!(!link.cipher.is_empty());
    assert!(link.cert_subject.contains("stream-relay"), "{}", link.cert_subject);
    let traces: Vec<(i32, String)> =
        before.iter().filter_map(|e| if let Ev::Trace(d, t) = e { Some((*d, t.clone())) } else { None }).collect();
    assert!(traces.iter().any(|(d, t)| *d == 1 && t.contains("<stream:stream")), "{traces:?}");
    assert!(traces.iter().any(|(d, t)| *d == 0 && t.contains("<starttls")), "{traces:?}");
    assert!(traces.iter().any(|(d, t)| *d == 1 && t.contains("<starttls")), "{traces:?}");
    // The host's first header is the secured stream's.
    let h = c.open_and_read();
    assert_eq!(attr(&h, "id"), Some("r1"));
    echoed(&c, "m1");
}

/// RFC 6120 §4.7.4 (PA2 L1): the preamble's header names the user's
/// language when the config does, and nothing when it is "".
#[test]
fn the_starttls_preamble_names_the_configured_language() {
    for (lang, want) in [("uk", Some(" xml:lang='uk'")), ("", None)] {
        let r = relay::spawn(RelayConfig::echo(Mode::StartTls));
        let c = Client::new();
        let mut cfg = Cfg::relay(&r, Mode::StartTls, TLS_REQUIRED);
        cfg.lang = lang.into();
        assert_eq!(c.connect(&cfg), OK);
        let (_, before) = c.until(|e| matches!(e, Ev::Open(_)));
        let header = before
            .iter()
            .find_map(|e| if let Ev::Trace(1, t) = e { t.contains("<stream:stream").then(|| t.clone()) } else { None })
            .expect("the preamble's header");
        match want {
            Some(w) => assert!(header.contains(w), "{header}"),
            None => assert!(!header.contains("xml:lang"), "{header}"),
        }
    }
}

#[test]
fn direct_tls_speaks_tls_from_the_first_byte() {
    let (_r, c, link) = echo(Mode::Direct, TLS_REQUIRED);
    assert!(link.encrypted && link.direct_tls);
    assert_eq!(link.port, _r.port);
    c.open_and_read();
    echoed(&c, "d1");
}

#[test]
fn wss_speaks_rfc7395_framing_with_open_as_the_header() {
    let (_r, c, link) = echo(Mode::Wss, TLS_REQUIRED);
    assert_eq!(link.transport, "websocket");
    assert!(link.encrypted && link.direct_tls);
    let h = c.open_and_read();
    assert_eq!((h.tag.as_str(), h.ns.as_str()), ("open", FRAMING));
    assert_eq!(attr(&h, "xmlns"), Some("jabber:client"));
    for i in 0..5 {
        echoed(&c, &format!("w{i}"));
    }
}

#[test]
fn ws_without_tls_is_not_reported_as_encrypted() {
    let (_r, c, link) = echo(Mode::Ws, TLS_NONE);
    assert_eq!(link.transport, "websocket");
    assert!(!link.encrypted && !link.direct_tls);
    c.open_and_read();
    echoed(&c, "p1");
}

#[test]
fn a_ws_url_under_required_tls_is_refused_before_a_stream() {
    let r = relay::spawn(RelayConfig::echo(Mode::Ws));
    let c = Client::new();
    c.connect(&Cfg::relay(&r, Mode::Ws, TLS_REQUIRED));
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_TLS, "{reason}");
}

#[test]
fn prefer_without_starttls_hands_over_the_header_and_features_in_the_clear() {
    let r = relay::spawn(RelayConfig::echo(Mode::Plain));
    let c = Client::new();
    c.connect(&Cfg::relay(&r, Mode::Plain, TLS_PREFER));
    let link = c.expect_open();
    assert!(link.opened && !link.encrypted);
    let Ev::Header(h) = c.next() else { panic!("HEADER first") };
    assert_eq!(attr(&h, "id"), Some("r1"));
    assert_eq!(c.expect_element().tag, "features");
    // The core's header counts as the first open: sending works at once.
    echoed(&c, "clear");
    // And the host's next open is an ordinary restart (here after the
    // relay's `<restarted/>`, as after a SASL success).
    c.send_ok(&cmd("restart"));
    assert_eq!(c.expect_element().tag, "restarted");
    assert_eq!(c.open(), OK);
    let Ev::Header(h) = c.next() else { panic!("HEADER after the restart") };
    assert_eq!(attr(&h, "id"), Some("r2"));
}

#[test]
fn prefer_with_starttls_offered_secures_the_stream() {
    let (_r, c, link) = echo(Mode::StartTls, TLS_PREFER);
    assert!(link.encrypted && !link.opened);
    c.open_and_read();
}

#[test]
fn starttls_absent_under_required_tls_refuses_rather_than_falls_back() {
    let r = relay::spawn(RelayConfig::echo(Mode::Plain));
    let c = Client::new();
    c.connect(&Cfg::relay(&r, Mode::Plain, TLS_REQUIRED));
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_TLS, "{reason}");
    assert!(reason.contains("starttls"), "{reason}");
}

/// RFC 6120 §4.3.3: the relay writes `<restarted/>` and its next header in
/// one write, so the header sits unparsed behind the element when the host
/// restarts; the restart keeps it.
#[test]
fn a_restart_keeps_the_header_already_read_behind_the_element() {
    let (_r, c, _) = echo(Mode::Direct, TLS_REQUIRED);
    c.open_and_read();
    c.send_ok(&cmd("restart"));
    assert_eq!(c.expect_element().tag, "restarted");
    assert_eq!(c.open(), OK);
    let Ev::Header(h) = c.next() else { panic!("HEADER after the restart") };
    assert_eq!(attr(&h, "id"), Some("r2"));
    assert_eq!(c.expect_element().tag, "features");
    echoed(&c, "after");
}

#[test]
fn a_websocket_restart_is_another_open() {
    let (_r, c, _) = echo(Mode::Wss, TLS_REQUIRED);
    c.open_and_read();
    c.send_ok(&cmd("restart"));
    assert_eq!(c.expect_element().tag, "restarted");
    assert_eq!(c.open(), OK);
    let Ev::Header(h) = c.next() else { panic!("HEADER after the restart") };
    assert_eq!((h.tag.as_str(), attr(&h, "id")), ("open", Some("r2")));
    assert_eq!(c.expect_element().tag, "features");
    echoed(&c, "after");
}

/// XEP-0114: the host speaks jabber:client, the wire jabber:component:accept,
/// for the stanza and what inherits its namespace, both ways; a payload in a
/// namespace of its own (a forwarded message) is left as it is.
#[test]
fn a_component_stream_maps_its_namespace_both_ways() {
    let (l, port) = listener();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, false);
        let head = w.read_until("'>");
        assert!(head.contains("xmlns='jabber:component:accept'"), "{head}");
        w.send(&format!(
            "<stream:stream xmlns='jabber:component:accept' xmlns:stream='{STREAMS}' id='c1' from='localhost'>"
        ));
        let got = w.read_until("id='out'");
        let got = got + &w.read_until("</message>");
        assert!(got.contains("<message xmlns='jabber:component:accept'"), "{got}");
        assert!(!got.contains("jabber:client"), "{got}");
        // The forwarding one: its own message stays jabber:client.
        let got = w.read_until("</forwarded></message>");
        assert!(got.contains("<message xmlns='jabber:component:accept'"), "{got}");
        assert!(got.contains("<message xmlns='jabber:client' id='inner'"), "{got}");
        w.send("<message xmlns='jabber:component:accept' id='in'><body>hi</body></message>");
        w.send(
            "<message xmlns='jabber:component:accept' id='in2'><forwarded xmlns='urn:xmpp:forward:0'>\
             <message xmlns='jabber:client' id='carried'><body>x</body></message></forwarded></message>",
        );
        w.until_gone();
    });
    let c = Client::new();
    c.connect(&Cfg::tcp(port, TLS_NONE));
    c.expect_open();
    assert_eq!(c.open_ns("jabber:component:accept"), OK);
    let Ev::Header(h) = c.next() else { panic!("HEADER") };
    assert_eq!(attr(&h, "xmlns"), Some("jabber:component:accept"));
    c.send_ok(&message("out", "x"));
    let fwd = OwnedNode::new("forwarded", "urn:xmpp:forward:0").child(message("inner", "y"));
    c.send_ok(&OwnedNode::new("message", "").attr("id", "fwd").child(fwd));
    let m = c.expect_element();
    assert_eq!((m.ns.as_str(), m.children[0].ns.as_str()), ("jabber:client", "jabber:client"));
    let m = c.expect_element();
    let carried = &m.children[0].children[0];
    assert_eq!((m.ns.as_str(), carried.ns.as_str(), attr(carried, "id")), ("jabber:client", "jabber:client", Some("carried")));
    assert_eq!(c.close(false), OK);
    drop(c);
    server.join().unwrap();
}

#[test]
fn a_polite_close_writes_the_footer_and_ends_when_the_server_answers() {
    let (_r, c, _) = echo(Mode::Direct, TLS_REQUIRED);
    c.open_and_read();
    let t0 = Instant::now();
    assert_eq!(c.close(true), OK);
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_EOF, "{reason}");
    assert!(t0.elapsed() < Duration::from_millis(1500), "{:?}", t0.elapsed());
    // Kind 0 for ever, and only poll, info, stats and destroy answer.
    assert!(c.poll().is_none());
    assert_eq!(c.send(&message("late", "x")).0, E_CLOSED);
    assert_eq!(c.open(), E_CLOSED);
    assert_eq!(c.close(true), E_CLOSED);
    assert_eq!(c.binding(3), Err(E_CLOSED));
    assert!(c.stats().bytes_out > 0);
}

#[test]
fn an_impolite_close_is_closed_at_once_and_drops_what_was_not_polled() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    c.send_ok(&cmd("burst").attr("n", "50"));
    std::thread::sleep(Duration::from_millis(100));
    assert_eq!(c.close(false), OK);
    // Nothing of the burst: CLOSED is next.
    match c.poll() {
        Some(Ev::Closed(code, reason)) => assert_eq!((code, reason.as_str()), (CLOSED_EOF, "closed by the host")),
        e => panic!("{e:?}"),
    }
    assert!(c.poll().is_none());
}

#[test]
fn a_polite_close_shows_nothing_more_of_what_the_server_had_sent() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    c.send_ok(&cmd("burst").attr("n", "50"));
    std::thread::sleep(Duration::from_millis(100));
    assert_eq!(c.close(true), OK);
    // The burst was queued before the close: no ELEMENT or FOOTER follows
    // it (tacky_core.h), CLOSED alone.
    let (closed, before) = c.until(|e| matches!(e, Ev::Closed(..)));
    assert!(matches!(closed, Ev::Closed(CLOSED_EOF, _)), "{closed:?}");
    assert!(!before.iter().any(|e| matches!(e, Ev::Element(_) | Ev::Footer(_))), "{before:?}");
    assert!(c.poll().is_none());
}

#[test]
fn the_servers_footer_is_a_footer_event_then_its_eof_closed() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    c.send_ok(&cmd("footer"));
    match c.next() {
        Ev::Footer(None) => {}
        e => panic!("{e:?}"),
    }
    c.send_ok(&cmd("drop"));
    let (code, _) = c.expect_closed();
    assert_eq!(code, CLOSED_EOF);
}

#[test]
fn a_websocket_footer_carries_its_close_element() {
    let (_r, c, _) = echo(Mode::Ws, TLS_NONE);
    c.open_and_read();
    c.send_ok(&cmd("footer"));
    match c.next() {
        Ev::Footer(Some(n)) => assert_eq!((n.tag.as_str(), n.ns.as_str()), ("close", FRAMING)),
        e => panic!("{e:?}"),
    }
}

/// The relay's `<drop/>` cuts the connection with no footer: in the clear
/// that is the server's EOF; under TLS, with no close_notify either, it is
/// a cut connection, and says so (stream_tls_close.rs has the rest).
#[test]
fn the_server_hanging_up_is_closed_eof_in_the_clear_and_io_under_tls() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    c.send_ok(&cmd("drop"));
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_EOF, "{reason}");
    let (_r, c, _) = echo(Mode::Direct, TLS_REQUIRED);
    c.open_and_read();
    c.send_ok(&cmd("drop"));
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_IO, "{reason}");
    assert!(reason.contains("close_notify"), "{reason}");
}

#[test]
fn calls_out_of_order_are_refused_with_the_state() {
    let c = Client::new();
    assert_eq!(c.send(&message("x", "y")).0, E_STATE);
    assert_eq!(c.open(), E_STATE);
    assert_eq!(c.close(true), E_STATE);
    assert_eq!(c.binding(1), Err(E_STATE));
    let mut link = std::ptr::null();
    // SAFETY: a live handle.
    assert_eq!(unsafe { tacky_core::ffi::stream::tacky_stream_info(c.s, &mut link) }, E_STATE);
    assert!(link.is_null());
    let r = relay::spawn(RelayConfig::echo(Mode::Plain));
    assert_eq!(c.connect(&Cfg::relay(&r, Mode::Plain, TLS_NONE)), OK);
    assert_eq!(c.connect(&Cfg::relay(&r, Mode::Plain, TLS_NONE)), E_STATE);
    // Connecting: no stream yet.
    assert_eq!(c.open(), E_STATE);
    c.expect_open();
    // Connected, not opened: nothing to send an element in yet.
    assert_eq!(c.send(&message("x", "y")).0, E_STATE);
    assert!(last_error().contains("not open"), "{}", last_error());
    // SAFETY: a live handle.
    assert_eq!(unsafe { tacky_core::ffi::stream::tacky_stream_info(c.s, &mut link) }, OK);
    // SAFETY: valid until destroy.
    assert_eq!(link_copy(unsafe { &*link }).transport, "tcp");
}

#[test]
fn views_the_writer_refuses_are_refused_with_nothing_written() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    let before = c.stats().bytes_out;
    assert_eq!(c.send(&OwnedNode::new("bad name", "jabber:client")).0, E_ARG);
    assert_eq!(c.send(&OwnedNode::new("m", "jabber:client").attr("xmlns", "x")).0, E_ARG);
    assert_eq!(c.send(&OwnedNode::new("m", "jabber:client").text("\u{1}")).0, E_ARG);
    // An attribute given twice is not well-formed, and minidom would keep
    // one of them: refused, as the reader refuses it inbound.
    assert_eq!(c.send(&OwnedNode::new("m", "jabber:client").attr("to", "a@b").attr("to", "c@d")).0, E_ARG);
    assert!(last_error().contains("given twice"), "{}", last_error());
    assert_eq!(c.send(&OwnedNode::new("m", "jabber:client").attr_ns("urn:x", "k", "1").attr_ns("urn:x", "k", "2")).0, E_ARG);
    let doubled = OwnedNode::new("stream", STREAMS).attr("to", "localhost").attr("to", "elsewhere");
    let v = doubled.view();
    // SAFETY: a live handle, a readable view.
    assert_eq!(unsafe { tacky_core::ffi::stream::tacky_stream_open(c.s, v.root()) }, E_ARG);
    assert!(last_error().contains("given twice"), "{}", last_error());
    let header_with_child = OwnedNode::new("stream", STREAMS).child(OwnedNode::new("x", ""));
    let v = header_with_child.view();
    // SAFETY: a live handle, a readable view.
    assert_eq!(unsafe { tacky_core::ffi::stream::tacky_stream_open(c.s, v.root()) }, E_ARG);
    let bad_attr = OwnedNode::new("stream", STREAMS).attr_ns("urn:other", "a", "b");
    let v = bad_attr.view();
    // SAFETY: as above.
    assert_eq!(unsafe { tacky_core::ffi::stream::tacky_stream_open(c.s, v.root()) }, E_ARG);
    // Still a working stream, and nothing went out.
    std::thread::sleep(Duration::from_millis(50));
    assert_eq!(c.stats().bytes_out, before);
    echoed(&c, "fine");
}

/// B1 of the alpha7 audit, end to end: a stanza whose attribute is far
/// past rxml's default token bound (8 KiB) goes out and comes back whole,
/// over TCP and over a WebSocket, and the stream goes on after it.
#[test]
fn a_512_kib_attribute_goes_out_and_comes_back_in_both_framings() {
    for mode in [Mode::Plain, Mode::Wss] {
        let tls = if mode == Mode::Plain { TLS_NONE } else { TLS_REQUIRED };
        let (_r, c, _) = echo(mode, tls);
        c.open_and_read();
        let value = "A".repeat(512 * 1024);
        c.send_ok(&message("long", "x").attr("data", &value));
        let back = c.expect_element();
        assert_eq!(attr(&back, "data").map(str::len), Some(value.len()), "{mode:?}");
        echoed(&c, "after");
    }
}

/// The writer's bounds are the reader's: an element longer written than
/// the stanza bound, or one whose start tag would carry more than 256
/// attributes with its declarations, is refused with nothing written, and
/// so is a header past either.
#[test]
fn what_the_reader_would_refuse_is_never_written() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    let before = c.stats().bytes_out;
    let big = OwnedNode::new("message", "jabber:client").attr("data", &"A".repeat(1 << 20));
    assert_eq!(c.send(&big).0, E_ARG);
    assert!(last_error().contains("bytes written, over the 1048576"), "{}", last_error());
    let mut many = OwnedNode::new("message", "jabber:client");
    for i in 0..256 {
        many = many.attr(&format!("a{i}"), "v");
    }
    assert_eq!(c.send(&many).0, E_ARG);
    assert!(last_error().contains("over the 256"), "{}", last_error());
    let mut header = OwnedNode::new("stream", STREAMS);
    for i in 0..255 {
        header = header.attr(&format!("a{i}"), "v");
    }
    let v = header.view();
    // SAFETY: a live handle, a readable view.
    assert_eq!(unsafe { tacky_core::ffi::stream::tacky_stream_open(c.s, v.root()) }, E_ARG);
    assert!(last_error().contains("over the 256"), "{}", last_error());
    let long = OwnedNode::new("stream", STREAMS).attr("to", &"a".repeat(1 << 20));
    let v = long.view();
    // SAFETY: as above.
    assert_eq!(unsafe { tacky_core::ffi::stream::tacky_stream_open(c.s, v.root()) }, E_ARG);
    std::thread::sleep(Duration::from_millis(50));
    assert_eq!(c.stats().bytes_out, before);
    echoed(&c, "fine");
}

/// XEP-0478: once the host set the server's `max-bytes`, an element longer
/// written than it is refused with nothing written, and one inside it goes
/// out; 0 lifts the limit again (the writer's own 1 MiB stays), and a
/// limit above 1 MiB does not lift that bound. Both framings.
#[test]
fn an_element_over_the_servers_limit_is_refused_and_one_under_it_goes() {
    use tacky_core::ffi::stream::tacky_stream_set_max_bytes;
    for mode in [Mode::Plain, Mode::Ws] {
        let (_r, c, _) = echo(mode, TLS_NONE);
        c.open_and_read();
        // SAFETY: a live handle.
        assert_eq!(unsafe { tacky_stream_set_max_bytes(c.s, 4096) }, OK);
        let before = c.stats().bytes_out;
        let over = message("over", &"x".repeat(5000));
        assert_eq!(c.send(&over), (E_ARG, 0), "{mode:?}");
        let said = last_error();
        assert!(said.contains("over the 4096 this stream's server accepts"), "{said}");
        std::thread::sleep(Duration::from_millis(50));
        assert_eq!(c.stats().bytes_out, before, "{mode:?}: nothing of it written");
        let under = message("under", &"x".repeat(4000));
        let wire = c.send_ok(&under);
        assert!(wire > 4000 && wire <= 4096, "{wire}");
        let back = c.expect_element();
        assert_eq!(back.children[0].body.len(), 4000);
        // SAFETY: as above.
        assert_eq!(unsafe { tacky_stream_set_max_bytes(c.s, 0) }, OK);
        c.send_ok(&over);
        assert_eq!(c.expect_element().children[0].body.len(), 5000);
        // SAFETY: as above.
        assert_eq!(unsafe { tacky_stream_set_max_bytes(c.s, 4 << 20) }, OK);
        let big = OwnedNode::new("message", "jabber:client").attr("data", &"A".repeat(1 << 20));
        assert_eq!(c.send(&big).0, E_ARG);
        assert!(last_error().contains("over the 1048576"), "{}", last_error());
    }
}

#[test]
fn stats_count_both_ways_and_the_last_read() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    assert_eq!(c.stats().last_read_ms, 0);
    c.open_and_read();
    let wire = c.send_ok(&message("s", "count me"));
    c.expect_element();
    let st = c.stats();
    assert!(st.bytes_out >= wire as u64, "{st:?}");
    assert!(st.bytes_in > wire as u64, "{st:?}");
    assert!(st.last_read_ms > 0 && st.last_read_ms <= tacky_core::ffi::err::tacky_stream_now_ms());
    assert_eq!(st.queued_out, 0);
}

#[test]
fn release_drops_the_last_view_and_poll_goes_on() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    c.send_ok(&message("r", "x"));
    c.expect_element();
    // SAFETY: a live handle.
    unsafe { tacky_core::ffi::stream::tacky_stream_release(c.s) };
    unsafe { tacky_core::ffi::stream::tacky_stream_release(c.s) };
    echoed(&c, "again");
}
