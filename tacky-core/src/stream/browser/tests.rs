//! The browser stream on the host, over the stand-in page (fake.rs): the
//! mailbox and its order, the wake gate, the candidate walk and the TLS
//! policy's schemes, host-meta, the timers, the restart, both closes.
//! Each test plays the browser by calling the callbacks with the mailbox
//! pointer the stream registered.

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use super::sys::{advance, page};
use super::*;

const NS_SASL: &str = "urn:ietf:params:xml:ns:xmpp-sasl";

fn stream() -> (Stream, Arc<AtomicUsize>) {
    let n = Arc::new(AtomicUsize::new(0));
    let c = n.clone();
    (
        Stream::new(Some(Box::new(move || {
            c.fetch_add(1, Ordering::SeqCst);
        }))),
        n,
    )
}

fn woke(n: &AtomicUsize) -> usize {
    n.load(Ordering::SeqCst)
}

fn ud() -> *mut c_void {
    page(|p| p.ud)
}

fn sockets() -> Vec<(c_int, String)> {
    page(|p| p.opened.clone())
}

fn last_socket() -> c_int {
    page(|p| p.opened.last().map(|s| s.0).expect("a socket"))
}

fn sent() -> Vec<String> {
    page(|p| p.sent.iter().map(|s| s.1.clone()).collect())
}

fn drain(s: &mut Stream) -> Vec<Event> {
    std::iter::from_fn(|| s.poll()).collect()
}

/// The events that are not log lines.
fn quiet(evs: Vec<Event>) -> Vec<Event> {
    evs.into_iter().filter(|e| !matches!(e, Event::Log(..))).collect()
}

fn ws(url: &str, tls: TlsPolicy) -> Config {
    Config::new("example.org", Endpoint::WebSocket { url: url.into() }, tls)
}

fn tcp(tls: TlsPolicy) -> Config {
    Config::new("example.org", Endpoint::Tcp { host: "xmpp.example.org".into(), port: 5222, direct_tls: false }, tls)
}

fn header() -> Header {
    Header {
        tag: "open".into(),
        ns: String::new(),
        attrs: vec![
            (String::new(), "to".into(), "example.org".into()),
            (String::new(), "version".into(), "1.0".into()),
        ],
    }
}

fn server_open(id: &str) -> String {
    format!("<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' from='example.org' id='{id}' version='1.0'/>")
}

fn msg(s: &str) {
    on_message(ud(), last_socket(), s.as_bytes());
}

/// A stream connected to wss://example.org/ws and opened by the host.
fn connected() -> (Stream, Arc<AtomicUsize>) {
    let (mut s, n) = stream();
    s.connect(ws("wss://example.org/ws", TlsPolicy::Required)).unwrap();
    on_open(ud(), last_socket());
    let evs = quiet(drain(&mut s));
    assert!(matches!(evs.as_slice(), [Event::Open(_)]), "{evs:?}");
    s.open(&header()).unwrap();
    (s, n)
}

#[test]
fn the_wake_fires_once_per_batch_and_again_only_after_poll_ran_dry() {
    let (mut s, n) = stream();
    s.connect(ws("wss://example.org/ws", TlsPolicy::Required)).unwrap();
    assert_eq!(woke(&n), 1, "connect's log line wakes the host");
    on_open(ud(), last_socket());
    assert_eq!(woke(&n), 1, "not again before a poll ran dry");
    assert!(s.poll().is_some());
    on_message(ud(), last_socket(), server_open("1").as_bytes());
    assert_eq!(woke(&n), 1, "a poll that did not run dry re-arms nothing");
    drain(&mut s);
    assert_eq!(woke(&n), 1);
    msg("<message xmlns='jabber:client'/>");
    msg("<message xmlns='jabber:client'/>");
    assert_eq!(woke(&n), 2, "one wake for the batch");
    drain(&mut s);
    on_closed(ud(), last_socket(), "the server closed the connection (1000)".into());
    assert_eq!(woke(&n), 3);
}

#[test]
fn the_bytes_before_a_close_are_parsed_before_the_close_is_seen() {
    let (mut s, _) = connected();
    msg(&server_open("1"));
    msg("<message xmlns='jabber:client' id='m1'><body>hi</body></message>");
    msg("<stream:error xmlns:stream='http://etherx.jabber.org/streams'><conflict xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>");
    on_closed(ud(), last_socket(), "the server closed the connection (1000)".into());
    let evs = quiet(drain(&mut s));
    assert!(matches!(&evs[0], Event::Header(h) if h.attr("id") == Some("1") && h.attr("xmlns") == Some("jabber:client")));
    assert!(matches!(&evs[1], Event::Element(e) if e.name() == "message" && e.attr("id") == Some("m1")));
    assert!(matches!(&evs[2], Event::Element(e) if e.name() == "error"));
    assert!(matches!(&evs[3], Event::Closed(ClosedCode::Eof, r) if r.contains("1000")), "{evs:?}");
    assert_eq!(evs.len(), 4);
    assert!(s.poll().is_none(), "nothing after CLOSED");
    assert_eq!(s.send(&Element::builder("presence", "jabber:client").build()), Err(StreamError::Closed));
}

#[test]
fn a_callback_from_inside_send_finds_the_mailbox_free() {
    let (mut s, _) = connected();
    drain(&mut s);
    page(|p| p.fail_on_send = true);
    // The fake page calls the close callback from inside send_text: the
    // mailbox must not be borrowed then.
    s.send(&Element::builder("presence", "jabber:client").build()).unwrap();
    let evs = quiet(drain(&mut s));
    assert_eq!(evs.len(), 1, "{evs:?}");
    assert!(matches!(&evs[0], Event::Closed(ClosedCode::Eof, r) if r.contains("1006")));
}

#[test]
fn a_failure_delivered_while_registering_moves_the_walk_on() {
    let (mut s, n) = stream();
    page(|p| p.fail_on_register = true);
    s.connect(tcp(TlsPolicy::Prefer)).unwrap();
    assert_eq!(woke(&n), 1);
    let evs = quiet(drain(&mut s));
    assert_eq!(
        sockets().iter().map(|s| s.1.as_str()).collect::<Vec<_>>(),
        ["wss://xmpp.example.org/xmpp-websocket", "ws://xmpp.example.org/xmpp-websocket"]
    );
    assert!(matches!(evs.as_slice(), [Event::Closed(ClosedCode::Io, r)] if r.starts_with("ws://")), "{evs:?}");
    let opened: Vec<c_int> = sockets().iter().map(|s| s.0).collect();
    assert!(opened.iter().all(|h| page(|p| p.deleted.contains(h))), "every socket closed and deleted");
}

#[test]
fn the_tls_policy_picks_the_schemes_of_a_named_host() {
    for (tls, want) in [
        (TlsPolicy::Required, vec!["wss://xmpp.example.org/xmpp-websocket"]),
        (TlsPolicy::Prefer, vec!["wss://xmpp.example.org/xmpp-websocket", "ws://xmpp.example.org/xmpp-websocket"]),
        (TlsPolicy::None, vec!["ws://xmpp.example.org/xmpp-websocket"]),
    ] {
        page(|p| p.opened.clear());
        let (mut s, _) = stream();
        s.connect(tcp(tls)).unwrap();
        for _ in 0..want.len() {
            on_error(ud(), last_socket());
            drain(&mut s);
        }
        assert_eq!(sockets().iter().map(|s| s.1.as_str()).collect::<Vec<_>>(), want, "{tls:?}");
    }
}

#[test]
fn required_refuses_a_ws_url_and_prefer_takes_it_as_given() {
    let (mut s, _) = stream();
    s.connect(ws("ws://example.org/ws", TlsPolicy::Required)).unwrap();
    assert!(sockets().is_empty(), "nothing dialled");
    let evs = quiet(drain(&mut s));
    assert!(matches!(evs.as_slice(), [Event::Closed(ClosedCode::Tls, r)] if r.contains("TLS is required")), "{evs:?}");

    let (mut s, _) = stream();
    s.connect(ws("ws://example.org:5280/ws", TlsPolicy::Prefer)).unwrap();
    on_open(ud(), last_socket());
    let evs = quiet(drain(&mut s));
    let Event::Open(l) = &evs[0] else { panic!("{evs:?}") };
    assert_eq!((l.transport, l.host.as_str(), l.port, l.encrypted, l.endpoint_source), ("websocket", "example.org", 5280, false, "manual"));
    assert_eq!(s.link(), Some(l));
}

#[test]
fn srv_is_unavailable_without_discovery() {
    let (mut s, n) = stream();
    let cfg = Config::new("example.org", Endpoint::Srv, TlsPolicy::Required);
    assert!(matches!(s.connect(cfg), Err(StreamError::Unavailable(_))));
    assert_eq!(woke(&n), 0);
    assert!(page(|p| p.fetches.is_empty() && p.opened.is_empty()));
    // The handle is still unconnected.
    s.connect(ws("wss://example.org/ws", TlsPolicy::Required)).unwrap();
    assert_eq!(sockets().len(), 1);
}

#[test]
fn srv_with_discovery_dials_what_host_meta_names_first() {
    let (mut s, _) = stream();
    let mut cfg = Config::new("example.org", Endpoint::Srv, TlsPolicy::Required);
    cfg.discover_websocket = true;
    s.connect(cfg).unwrap();
    let (fetch, url) = page(|p| p.fetches[0].clone());
    assert_eq!(url, "https://example.org/.well-known/host-meta");
    assert!(sockets().is_empty(), "the dial waits for the answer");
    let xrd = "<XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'>\
               <Link rel='urn:xmpp:alt-connections:websocket' href='wss://ws.example.org:5443/xmpp'/></XRD>";
    on_fetched(ud(), fetch, Ok(xrd.as_bytes().to_vec()));
    drain(&mut s);
    assert_eq!(sockets()[0].1, "wss://ws.example.org:5443/xmpp");
    // It fails before opening: the conventional URL on the domain.
    on_closed(ud(), last_socket(), "the server closed the connection (1006)".into());
    drain(&mut s);
    assert_eq!(sockets()[1].1, "wss://example.org/xmpp-websocket");
    on_open(ud(), last_socket());
    let evs = quiet(drain(&mut s));
    assert!(matches!(&evs[0], Event::Open(l) if l.endpoint_source == "manual" && l.port == 443 && l.encrypted));
}

/// A host-meta answer past what a document may be is no answer: the
/// native fetch stops reading at [`hostmeta::MAX_BYTES`], and the page's,
/// which has buffered it all by then, refuses it the same, so what it names
/// is not dialled.
#[test]
fn a_host_meta_answer_past_the_documents_bound_is_no_answer() {
    let (mut s, _) = stream();
    let mut cfg = Config::new("example.org", Endpoint::Srv, TlsPolicy::Required);
    cfg.discover_websocket = true;
    s.connect(cfg).unwrap();
    let fetch = page(|p| p.fetches[0].0);
    let xrd = format!(
        "<XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'>\
         <Link rel='urn:xmpp:alt-connections:websocket' href='wss://ws.example.org:5443/xmpp'/>{}</XRD>",
        " ".repeat(hostmeta::MAX_BYTES)
    );
    on_fetched(ud(), fetch, Ok(xrd.into_bytes()));
    let evs = drain(&mut s);
    assert!(evs.iter().any(|e| matches!(e, Event::Log(_, t) if t.contains("more than"))), "{evs:?}");
    assert_eq!(sockets()[0].1, "wss://example.org/xmpp-websocket");
}

/// The page's config is checked as the native one is: an override with no
/// host or a fingerprint that is not one, and a `ca_pem` without a
/// certificate, are E_ARG, though a browser has nothing to apply them to.
#[test]
fn trust_the_native_build_refuses_is_refused_in_the_browser_too() {
    use crate::ffi::stream::{tacky_stream_config_t, trust_of};
    use crate::view::{tacky_str_t, tacky_trust_override_t};
    let check = |pem: &str, ov: &[tacky_trust_override_t]| {
        let c = tacky_stream_config_t {
            domain: tacky_str_t::of("example.org"),
            endpoint: 2,
            host: tacky_str_t::EMPTY,
            url: tacky_str_t::of("wss://example.org/ws"),
            port: 0,
            direct_tls: 0,
            tls: 0,
            ca_pem: tacky_str_t::of(pem),
            overrides: if ov.is_empty() { std::ptr::null() } else { ov.as_ptr() },
            n_overrides: ov.len(),
            discover_websocket: 0,
            step_timeout_ms: 0,
            proxy_host: tacky_str_t::EMPTY,
            proxy_port: 0,
            proxy_username: tacky_str_t::EMPTY,
            proxy_password: tacky_str_t::EMPTY,
            happy_eyeballs: 0,
            lang: tacky_str_t::EMPTY,
            public_only: 0,
        };
        // SAFETY: a config readable for the call.
        unsafe { trust_of(&c) }.map(|_| ())
    };
    let ov = |host: &'static str, hex: &'static str| tacky_trust_override_t {
        host: tacky_str_t::of(host),
        sha256_hex: tacky_str_t::of(hex),
        ignore_until: 0,
        ignore_sha256_hex: tacky_str_t::EMPTY,
    };
    assert!(check("", &[]).is_ok());
    assert!(check("", &[ov("example.org", "")]).is_ok());
    assert!(check("", &[ov("", "")]).unwrap_err().contains("names no host"));
    assert!(check("", &[ov("example.org", "abcd")]).unwrap_err().contains("not a SHA-256"));
    assert!(check("not a certificate", &[]).unwrap_err().contains("ca_pem"));
}

#[test]
fn no_host_meta_or_none_in_time_is_the_conventional_url() {
    // A refusal (CORS is status 0).
    let (mut s, _) = stream();
    let mut cfg = Config::new("example.org", Endpoint::Srv, TlsPolicy::Required);
    cfg.discover_websocket = true;
    s.connect(cfg.clone()).unwrap();
    let fetch = page(|p| p.fetches[0].0);
    on_fetched(ud(), fetch, Err(0));
    let evs = drain(&mut s);
    assert!(evs.iter().any(|e| matches!(e, Event::Log(_, t) if t.contains("status 0"))), "{evs:?}");
    // The JSON document is asked next (since 1.2.0); refused as well.
    let (json, url) = page(|p| p.fetches.last().unwrap().clone());
    assert_eq!(url, "https://example.org/.well-known/host-meta.json");
    assert!(sockets().is_empty());
    on_fetched(ud(), json, Err(0));
    drain(&mut s);
    assert_eq!(sockets()[0].1, "wss://example.org/xmpp-websocket");

    // No answer: the deadline; an early timer changes nothing.
    page(|p| p.opened.clear());
    let (mut s, _) = stream();
    s.connect(cfg).unwrap();
    let fetch = page(|p| p.fetches.last().unwrap().0);
    advance(Duration::from_secs(1));
    on_timer(ud());
    drain(&mut s);
    assert!(sockets().is_empty());
    advance(hostmeta::FETCH_TIMEOUT);
    on_timer(ud());
    drain(&mut s);
    assert!(page(|p| p.aborted.contains(&fetch)), "the late fetch is aborted");
    assert_eq!(sockets()[0].1, "wss://example.org/xmpp-websocket");
    // Its answer, arriving after all, is for no one.
    on_fetched(ud(), fetch, Ok(Vec::new()));
    assert!(quiet(drain(&mut s)).is_empty());
}

#[test]
fn a_socket_that_does_not_open_in_time_is_a_timeout() {
    let (mut s, _) = stream();
    let mut cfg = ws("wss://example.org/ws", TlsPolicy::Required);
    cfg.step_timeout = Duration::from_secs(2);
    s.connect(cfg).unwrap();
    assert_eq!(page(|p| p.timers.clone()).last().map(|t| t.1), Some(2000.0));
    let h = last_socket();
    advance(Duration::from_secs(2));
    on_timer(ud());
    let evs = quiet(drain(&mut s));
    assert!(matches!(evs.as_slice(), [Event::Closed(ClosedCode::Timeout, _)]), "{evs:?}");
    assert!(page(|p| p.deleted.contains(&h)));
}

#[test]
fn a_socket_the_walk_moved_on_from_is_not_heard() {
    let (mut s, _) = stream();
    s.connect(tcp(TlsPolicy::Prefer)).unwrap();
    let first = last_socket();
    on_closed(ud(), first, "the server closed the connection (1006)".into());
    drain(&mut s);
    let second = last_socket();
    assert_ne!(first, second);
    on_open(ud(), first);
    on_message(ud(), first, server_open("stale").as_bytes());
    assert!(quiet(drain(&mut s)).is_empty());
    on_open(ud(), second);
    let evs = quiet(drain(&mut s));
    assert!(matches!(&evs[0], Event::Open(l) if !l.encrypted && l.port == 80));
}

#[test]
fn a_restart_keeps_what_followed_the_element_that_asked_for_it() {
    let (mut s, _) = connected();
    assert_eq!(sent()[0], "<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' to='example.org' version='1.0'/>");
    msg(&server_open("1"));
    msg(&format!("<success xmlns='{NS_SASL}'/>"));
    msg(&server_open("2"));
    msg("<stream:features xmlns:stream='http://etherx.jabber.org/streams'/>");
    let mut evs = quiet(std::iter::from_fn(|| s.poll()).take(2).collect());
    assert!(matches!(&evs[0], Event::Header(h) if h.attr("id") == Some("1")));
    assert!(matches!(&evs[1], Event::Element(e) if e.name() == "success"));
    assert_eq!(s.open(&header()).unwrap(), sent()[1].len());
    evs = quiet(drain(&mut s));
    assert!(matches!(&evs[0], Event::Header(h) if h.attr("id") == Some("2")), "{evs:?}");
    assert!(matches!(&evs[1], Event::Element(e) if e.name() == "features"));
    let n = s.send(&Element::builder("presence", "jabber:client").build()).unwrap();
    assert_eq!(sent()[2].len(), n);
    let st = s.stats();
    assert_eq!(st.bytes_out, sent().iter().map(|t| t.len() as u64).sum::<u64>());
    assert!(st.bytes_in > 0 && st.last_read_ms > 0);
    page(|p| p.buffered = 7);
    assert_eq!(s.stats().queued_out, 7);
}

#[test]
fn the_component_namespace_is_recorded_for_the_view() {
    let (mut s, _) = connected();
    assert!(!s.component());
    let mut h = header();
    h.attrs.push((String::new(), "xmlns".into(), "jabber:component:accept".into()));
    s.open(&h).unwrap();
    assert!(s.component());
}

#[test]
fn a_polite_close_waits_for_the_servers_close_or_the_grace() {
    let (mut s, _) = connected();
    msg(&server_open("1"));
    drain(&mut s);
    s.close(true).unwrap();
    assert_eq!(sent().last().unwrap(), "<close xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>");
    assert_eq!(s.close(true), Err(StreamError::Closed));
    assert_eq!(s.send(&Element::builder("presence", "jabber:client").build()), Err(StreamError::Closed));
    msg("<message xmlns='jabber:client'/>");
    assert!(quiet(drain(&mut s)).is_empty(), "nothing after our close reaches the host");
    msg("<close xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>");
    let evs = quiet(drain(&mut s));
    assert!(matches!(evs.as_slice(), [Event::Closed(ClosedCode::Eof, r)] if r == "closed by the host"), "{evs:?}");

    let (mut s, _) = connected();
    s.close(true).unwrap();
    advance(CLOSE_GRACE);
    on_timer(ud());
    let evs = quiet(drain(&mut s));
    assert!(matches!(evs.as_slice(), [Event::Closed(ClosedCode::Eof, _)]), "{evs:?}");
}

#[test]
fn a_close_at_once_drops_what_was_not_polled_and_wakes_the_host() {
    let (mut s, n) = connected();
    drain(&mut s);
    let before = woke(&n);
    msg(&server_open("1"));
    msg("<message xmlns='jabber:client'/>");
    assert_eq!(woke(&n), before + 1);
    let h = last_socket();
    s.close(false).unwrap();
    assert!(page(|p| p.deleted.contains(&h)));
    let evs = drain(&mut s);
    assert!(matches!(evs.as_slice(), [Event::Closed(ClosedCode::Eof, r)] if r == "closed by the host"), "{evs:?}");

    // Closing before the socket opened does the same; the wake fires for
    // it when the host had polled dry.
    let (mut s, n) = stream();
    s.connect(ws("wss://example.org/ws", TlsPolicy::Required)).unwrap();
    drain(&mut s);
    s.close(true).unwrap();
    assert_eq!(woke(&n), 2);
    assert!(matches!(quiet(drain(&mut s)).as_slice(), [Event::Closed(ClosedCode::Eof, _)]));
}

#[test]
fn the_drop_empties_the_gate_and_unregisters_everything() {
    let (mut s, _) = stream();
    let mut cfg = Config::new("example.org", Endpoint::Srv, TlsPolicy::Required);
    cfg.discover_websocket = true;
    s.connect(cfg).unwrap();
    let fetch = page(|p| p.fetches.last().unwrap().0);
    assert_eq!(page(|p| p.timers.len()), 1);
    drop(s);
    assert!(page(|p| p.aborted.contains(&fetch) && p.timers.is_empty()));

    let (s, n2) = connected();
    let h = last_socket();
    let before = woke(&n2);
    drop(s);
    assert!(page(|p| p.deleted.contains(&h) && p.timers.is_empty()));
    assert_eq!(woke(&n2), before);
}

#[test]
fn there_is_no_channel_binding_in_a_browser() {
    let (mut s, _) = stream();
    assert!(matches!(s.binding(1), Err(StreamError::State(_))));
    s.connect(ws("wss://example.org/ws", TlsPolicy::Required)).unwrap();
    on_open(ud(), last_socket());
    drain(&mut s);
    for kind in 1..=3 {
        assert!(matches!(s.binding(kind), Err(StreamError::Unavailable(_))));
    }
    assert!(matches!(s.binding(4), Err(StreamError::Arg(_))));
    s.close(false).unwrap();
    assert_eq!(s.binding(1), Err(StreamError::Closed));
}

/// A frame the socket refuses is our write failing: CLOSED io, as a failed
/// write is in the native build, not the server's EOF.
#[test]
fn a_refused_frame_is_closed_io() {
    let (mut s, _) = connected();
    msg(&server_open("1"));
    drain(&mut s);
    page(|p| p.refuse_send = true);
    s.send(&Element::builder("presence", "jabber:client").build()).unwrap();
    page(|p| p.refuse_send = false);
    let evs = quiet(drain(&mut s));
    assert!(matches!(evs.as_slice(), [Event::Closed(ClosedCode::Io, r)] if r.contains("refused a frame")), "{evs:?}");
}

#[test]
fn input_that_is_not_xml_ends_the_connection_not_the_process() {
    let (mut s, _) = connected();
    msg(&server_open("1"));
    msg("<<<");
    msg("<message xmlns='jabber:client'/>");
    let evs = quiet(drain(&mut s));
    assert!(matches!(evs.last(), Some(Event::Closed(ClosedCode::Io, _))), "{evs:?}");
    assert!(!evs.iter().any(|e| matches!(e, Event::Element(_))));
}

#[test]
fn the_calls_refuse_what_the_state_does_not_allow() {
    let (mut s, _) = stream();
    assert!(matches!(s.close(true), Err(StreamError::State(_))));
    assert!(matches!(s.open(&header()), Err(StreamError::State(_))));
    assert!(matches!(s.connect(Config::new("", Endpoint::Srv, TlsPolicy::Required)), Err(StreamError::Arg(_))));
    assert!(matches!(s.connect(ws("", TlsPolicy::Required)), Err(StreamError::Arg(_))));
    s.connect(ws("wss://example.org/ws", TlsPolicy::Required)).unwrap();
    assert!(matches!(s.connect(ws("wss://example.org/ws", TlsPolicy::Required)), Err(StreamError::State(_))));
    assert!(matches!(s.open(&header()), Err(StreamError::State(_))), "not open yet");
    on_open(ud(), last_socket());
    drain(&mut s);
    assert!(matches!(s.send(&Element::builder("presence", "jabber:client").build()), Err(StreamError::State(_))));
}

#[test]
fn the_link_reads_the_urls_host_and_port() {
    let l = link_of(&Candidate { url: "wss://[::1]:5281/xmpp?x=1".into(), source: "manual" });
    assert_eq!((l.host.as_str(), l.port, l.encrypted), ("::1", 5281, true));
    let l = link_of(&Candidate { url: "WS://user@h.example".into(), source: "host-meta" });
    assert_eq!((l.host.as_str(), l.port, l.encrypted, l.endpoint_source), ("h.example", 80, false, "host-meta"));
    let l = link_of(&Candidate { url: "wss://h.example/".into(), source: "manual" });
    assert_eq!((l.host.as_str(), l.port, l.tls_version.as_str(), l.certificate_free()), ("h.example", 443, "", true));
}

impl Link {
    /// The browser's link has no certificate facts at all.
    fn certificate_free(&self) -> bool {
        !self.exception && !self.pinned && !self.direct_tls && self.cipher.is_empty()
    }
}

/// B1 of the alpha7 audit in the browser build: a frame whose attribute
/// is far past rxml's default token bound (8 KiB) is read, the writer
/// refuses an element longer than the stanza bound with nothing sent, a
/// frame over that bound is skipped (a stub naming the cap, the stream
/// going on), and a single attribute longer than the token bound, which
/// the parser cannot read past, ends the stream as CLOSED oversize.
#[test]
fn a_frame_with_a_512_kib_attribute_is_read_and_the_bound_is_the_stanzas() {
    let (mut s, _) = connected();
    msg(&server_open("1"));
    let value = "A".repeat(512 * 1024);
    msg(&format!("<message xmlns='jabber:client' id='{value}'/>"));
    let evs = quiet(drain(&mut s));
    assert!(matches!(&evs[1], Event::Element(e) if e.attr("id").map(str::len) == Some(value.len())), "{:?}", evs.len());
    let before = sent().len();
    let big = Element::builder("message", "jabber:client").attr(nc("data"), "A".repeat(1 << 20)).build();
    assert!(matches!(s.send(&big), Err(StreamError::Arg(m)) if m.contains("bytes written")));
    assert_eq!(sent().len(), before, "nothing went out");
    msg(&format!("<message xmlns='jabber:client' id='x' a='{}' b='{}'/>", "A".repeat(1 << 19), "A".repeat(1 << 19)));
    msg("<message xmlns='jabber:client' id='after'/>");
    let evs = quiet(drain(&mut s));
    assert!(
        matches!(evs.as_slice(), [Event::Element(stub), Event::Element(next)]
            if stub.attr("id") == Some("x")
                && stub.get_child("refused", crate::stream::xml::NS_REFUSED).and_then(|r| r.attr("cap")) == Some("bytes")
                && next.attr("id") == Some("after")),
        "{evs:?}"
    );
    msg(&format!("<message xmlns='jabber:client' id='{}'/>", "A".repeat((1 << 20) + 1)));
    let evs = quiet(drain(&mut s));
    assert!(
        matches!(evs.last(), Some(Event::Closed(ClosedCode::Oversize, r)) if r.contains("stanza exceeds") && !r.contains("long name")),
        "{evs:?}"
    );
}

/// A send that would take the socket's `bufferedAmount` past the output
/// cap ends the connection, CLOSED io, and writes nothing; one that fits
/// goes out.
#[test]
fn a_send_past_the_output_cap_ends_the_connection() {
    let (mut s, n) = connected();
    msg(&server_open("1"));
    drain(&mut s);
    let el = Element::builder("message", "jabber:client").attr(nc("id"), "x").build();
    let len = {
        let mut out = Vec::new();
        el.write_to(&mut out).unwrap();
        out.len() as u64
    };
    page(|p| p.buffered = OUTPUT_CAP as u64 - len);
    assert_eq!(s.send(&el).unwrap() as u64, len);
    let frames = sent().len();
    page(|p| p.buffered = OUTPUT_CAP as u64 - len + 1);
    let before = woke(&n);
    assert_eq!(s.send(&el), Err(StreamError::Closed));
    assert_eq!(sent().len(), frames, "nothing written");
    assert!(woke(&n) > before, "the host is woken for the CLOSED");
    let evs = quiet(drain(&mut s));
    assert!(
        matches!(evs.as_slice(), [Event::Closed(ClosedCode::Io, r)] if r.contains("not reading") && r.contains(&OUTPUT_CAP.to_string())),
        "{evs:?}"
    );
    assert_eq!(s.send(&el), Err(StreamError::Closed));
}

/// An `<open/>` that would take `bufferedAmount` past the output cap ends
/// the connection as a send does: CLOSED at the call, nothing written,
/// then CLOSED io.
#[test]
fn an_open_past_the_output_cap_ends_the_connection() {
    let (mut s, _) = connected();
    msg(&server_open("1"));
    drain(&mut s);
    let frames = sent().len();
    page(|p| p.buffered = OUTPUT_CAP as u64);
    assert_eq!(s.open(&header()), Err(StreamError::Closed));
    assert_eq!(sent().len(), frames, "nothing written");
    let evs = quiet(drain(&mut s));
    assert!(matches!(evs.as_slice(), [Event::Closed(ClosedCode::Io, r)] if r.contains("not reading")), "{evs:?}");
}

#[test]
fn a_stream_without_a_wake_is_polled_all_the_same() {
    let mut s = Stream::default();
    assert!(format!("{s:?}").starts_with("Stream {"));
    assert_eq!(s.max_bytes(), None);
    s.set_max_bytes(4096);
    assert_eq!(s.max_bytes(), Some(4096));
    s.set_max_bytes(0);
    assert_eq!(s.max_bytes(), None);
    s.connect(ws("wss://example.org/ws", TlsPolicy::Required)).unwrap();
    on_open(ud(), last_socket());
    let evs = quiet(drain(&mut s));
    assert!(matches!(evs.as_slice(), [Event::Open(_)]), "{evs:?}");
    assert!(format!("{s:?}").contains("wss://example.org/ws"));
}

#[test]
fn a_tcp_endpoint_without_a_host_is_refused() {
    let (mut s, _) = stream();
    let cfg = Config::new("example.org", Endpoint::Tcp { host: String::new(), port: 5222, direct_tls: false }, TlsPolicy::Prefer);
    assert!(matches!(s.connect(cfg), Err(StreamError::Arg(m)) if m.contains("without a host")));
}

#[test]
fn a_host_meta_request_the_page_refuses_is_the_conventional_url_at_once() {
    let (mut s, _) = stream();
    page(|p| p.refuse_fetch = true);
    let mut cfg = Config::new("example.org", Endpoint::Srv, TlsPolicy::Required);
    cfg.discover_websocket = true;
    s.connect(cfg).unwrap();
    page(|p| p.refuse_fetch = false);
    let evs = drain(&mut s);
    assert!(evs.iter().any(|e| matches!(e, Event::Log(_, t) if t.contains("refused the request"))), "{evs:?}");
    assert_eq!(sockets()[0].1, "wss://example.org/xmpp-websocket");
}

#[test]
fn a_host_meta_naming_no_websocket_is_the_conventional_url() {
    let (mut s, _) = stream();
    let mut cfg = Config::new("example.org", Endpoint::Srv, TlsPolicy::Required);
    cfg.discover_websocket = true;
    s.connect(cfg).unwrap();
    let fetch = page(|p| p.fetches[0].0);
    on_fetched(ud(), fetch, Ok(b"<XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'/>".to_vec()));
    let mut evs = drain(&mut s);
    let json = page(|p| p.fetches.last().unwrap().0);
    on_fetched(ud(), json, Err(404));
    evs.extend(drain(&mut s));
    assert!(evs.iter().any(|e| matches!(e, Event::Log(_, t) if t.contains("names no wss://"))), "{evs:?}");
    assert!(evs.iter().any(|e| matches!(e, Event::Log(_, t) if t.contains("no host-meta.json"))), "{evs:?}");
    assert_eq!(sockets()[0].1, "wss://example.org/xmpp-websocket");
}

/// XEP-0156's JSON host-meta (since 1.2.0): a domain whose XML document is
/// not there names its endpoint in host-meta.json, which is dialled first;
/// one whose XML document was too long is not asked again.
#[test]
fn the_json_host_meta_is_asked_when_the_xml_one_names_nothing() {
    let (mut s, _) = stream();
    let mut cfg = Config::new("example.org", Endpoint::Srv, TlsPolicy::Required);
    cfg.discover_websocket = true;
    s.connect(cfg.clone()).unwrap();
    let fetch = page(|p| p.fetches.last().unwrap().0);
    on_fetched(ud(), fetch, Err(404));
    drain(&mut s);
    let (json, url) = page(|p| p.fetches.last().unwrap().clone());
    assert_eq!(url, "https://example.org/.well-known/host-meta.json");
    let jrd = r#"{"links":[{"rel":"urn:xmpp:alt-connections:websocket","href":"wss://ws.example.org/json"}]}"#;
    on_fetched(ud(), json, Ok(jrd.as_bytes().to_vec()));
    let evs = drain(&mut s);
    assert!(evs.iter().any(|e| matches!(e, Event::Log(_, t) if t.contains("host-meta.json names wss://ws.example.org/json"))), "{evs:?}");
    assert_eq!(sockets()[0].1, "wss://ws.example.org/json");
    on_open(ud(), last_socket());
    let evs = quiet(drain(&mut s));
    assert!(matches!(&evs[0], Event::Open(l) if l.endpoint_source == "host-meta"), "{evs:?}");
}

#[test]
fn a_socket_the_browser_will_not_create_moves_the_walk_on() {
    let (mut s, _) = stream();
    page(|p| p.refuse.push("wss://xmpp.example.org/xmpp-websocket".into()));
    s.connect(tcp(TlsPolicy::Prefer)).unwrap();
    page(|p| p.refuse.clear());
    assert_eq!(sockets().iter().map(|s| s.1.as_str()).collect::<Vec<_>>(), ["ws://xmpp.example.org/xmpp-websocket"]);
    on_open(ud(), last_socket());
    let evs = drain(&mut s);
    assert!(
        evs.iter().any(|e| matches!(e, Event::Log(LogLevel::Warn, t) if t.starts_with("wss://") && t.contains("refused"))),
        "{evs:?}"
    );
    assert!(evs.iter().any(|e| matches!(e, Event::Open(l) if !l.encrypted)), "{evs:?}");
}

#[test]
fn a_socket_that_drops_during_a_polite_close_finishes_it() {
    let (mut s, _) = connected();
    msg(&server_open("1"));
    drain(&mut s);
    s.close(true).unwrap();
    on_closed(ud(), last_socket(), "the server closed the connection (1000)".into());
    let evs = quiet(drain(&mut s));
    assert!(matches!(evs.as_slice(), [Event::Closed(ClosedCode::Eof, r)] if r == "closed by the host"), "{evs:?}");
}

#[test]
fn a_see_other_uri_close_is_a_footer_carrying_it() {
    let (mut s, _) = connected();
    msg(&server_open("1"));
    msg("<close xmlns='urn:ietf:params:xml:ns:xmpp-framing' see-other-uri='wss://other.example.org/ws'/>");
    let evs = quiet(drain(&mut s));
    assert!(
        evs.iter().any(|e| matches!(e, Event::Footer(Some(c)) if c.attr("see-other-uri") == Some("wss://other.example.org/ws"))),
        "{evs:?}"
    );
}

#[test]
fn an_abort_ends_the_handle_without_a_poll() {
    let (mut s, _) = connected();
    msg(&server_open("1"));
    let h = last_socket();
    s.abort();
    assert!(page(|p| p.deleted.contains(&h)));
    assert!(s.poll().is_none(), "the CLOSED went to the caller");
    assert_eq!(s.close(false), Err(StreamError::Closed));
}

#[test]
fn a_close_after_the_end_and_before_its_closed_was_polled_is_refused() {
    let (mut s, _) = connected();
    msg(&server_open("1"));
    drain(&mut s);
    page(|p| p.buffered = OUTPUT_CAP as u64);
    assert_eq!(s.send(&Element::builder("presence", "jabber:client").build()), Err(StreamError::Closed));
    page(|p| p.buffered = 0);
    assert_eq!(s.close(false), Err(StreamError::Closed));
    assert!(matches!(quiet(drain(&mut s)).as_slice(), [Event::Closed(ClosedCode::Io, _)]));
}

#[test]
fn a_bracketed_host_without_its_bracket_is_read_whole() {
    let l = link_of(&Candidate { url: "wss://[::1/xmpp".into(), source: "manual" });
    assert_eq!((l.host.as_str(), l.port), ("::1", 443));
}

#[test]
fn the_servers_close_while_open_is_a_footer() {
    let (mut s, _) = connected();
    msg(&server_open("1"));
    msg("<close xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>");
    let evs = quiet(drain(&mut s));
    assert!(matches!(evs.last(), Some(Event::Footer(Some(c))) if c.name() == "close" && c.attr("see-other-uri").is_none()), "{evs:?}");
}

/// A wake whose own drop posts to the mailbox finds the gate borrowed by
/// the handle's drop: that post wakes nothing and panics nothing.
#[test]
fn a_post_from_inside_the_gates_drop_is_not_a_wake() {
    struct PostOnDrop;
    impl Drop for PostOnDrop {
        fn drop(&mut self) {
            on_message(ud(), 0, b"late");
        }
    }
    let p = PostOnDrop;
    let mut s = Stream::new(Some(Box::new(move || {
        let _ = &p;
    })));
    s.connect(ws("wss://example.org/ws", TlsPolicy::Required)).unwrap();
    drain(&mut s);
    drop(s);
}
