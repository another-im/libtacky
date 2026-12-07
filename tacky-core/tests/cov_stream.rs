//! The stream core's less travelled paths, for the coverage lane: connect's
//! refusals, the candidate walk (SRV, a refused port, a name that does not
//! resolve, host-meta's WebSocket last), the preamble's failures and its
//! step timeout, and the Rust handle's own surface.

mod stream_support;

use std::io::{Read, Write};
use std::sync::Arc;
use std::time::{Duration, Instant};

use stream_support::*;
use tacky_core::stream::{ClosedCode, Config, Endpoint, Event, Header, Stream, StreamError, TlsPolicy};
use tacky_core::stream::srv::{SrvLookup, SrvRecord};
use tacky_core::stream::transport::TlsTrust;

/// Poll a Rust handle until `pred`, sleeping between empty polls.
fn rust_until(s: &mut Stream, mut pred: impl FnMut(&Event) -> bool) -> (Event, Vec<Event>) {
    let deadline = Instant::now() + T;
    let mut seen = Vec::new();
    loop {
        match s.poll() {
            Some(ev) if pred(&ev) => return (ev, seen),
            Some(ev) => seen.push(ev),
            None => {
                assert!(Instant::now() < deadline, "{seen:?}");
                std::thread::sleep(Duration::from_millis(5));
            }
        }
    }
}

fn closed(s: &mut Stream) -> (ClosedCode, String) {
    match rust_until(s, |e| matches!(e, Event::Closed(..))).0 {
        Event::Closed(c, r) => (c, r),
        _ => unreachable!(),
    }
}

fn srv(records: Vec<SrvRecord>) -> SrvLookup {
    let records = Arc::new(records);
    SrvLookup(Arc::new(move |name: &str| {
        let direct = name.starts_with("_xmpps");
        Ok(records.iter().filter(|r| r.direct_tls == direct).cloned().collect())
    }))
}

/// A name that resolves nowhere without asking any resolver: a label over 63
/// octets is refused by getaddrinfo before a query is made, so neither a
/// search domain (no-such-host.invalid.<search>) nor a slow nameserver can
/// turn the resolve failure into a timeout.
const UNRESOLVABLE: &str = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx.invalid";

fn record(target: &str, port: u16, direct_tls: bool) -> SrvRecord {
    SrvRecord { priority: 0, weight: 0, port, target: target.into(), direct_tls }
}

#[test]
fn connect_refuses_a_config_that_cannot_work() {
    let c = Client::new();
    let mut cfg = Cfg::tcp(1, TLS_NONE);
    cfg.domain.clear();
    assert_eq!(c.connect(&cfg), E_ARG);
    assert!(last_error().contains("domain"), "{}", last_error());
    let mut cfg = Cfg::tcp(1, TLS_NONE);
    cfg.endpoint = 9;
    assert_eq!(c.connect(&cfg), E_ARG);
    let mut cfg = Cfg::tcp(1, 9);
    cfg.tls = 9;
    assert_eq!(c.connect(&cfg), E_ARG);
    let mut cfg = Cfg::tcp(1, TLS_NONE);
    cfg.host.clear();
    assert_eq!(c.connect(&cfg), E_ARG);
    assert_eq!(c.connect(&Cfg::ws(String::new(), TLS_NONE)), E_ARG);
    // Not UTF-8.
    let bad = [0xffu8, 0xfe];
    let mut raw = tacky_core::ffi::stream::tacky_stream_config_t {
        domain: tacky_core::view::tacky_str_t { p: bad.as_ptr().cast(), len: 2 },
        endpoint: 0,
        host: tacky_core::view::tacky_str_t::EMPTY,
        url: tacky_core::view::tacky_str_t::EMPTY,
        port: 0,
        direct_tls: 0,
        tls: 0,
        ca_pem: tacky_core::view::tacky_str_t::EMPTY,
        overrides: std::ptr::null(),
        n_overrides: 0,
        discover_websocket: 0,
        step_timeout_ms: 0,
        proxy_host: tacky_core::view::tacky_str_t::EMPTY,
        proxy_port: 0,
        proxy_username: tacky_core::view::tacky_str_t::EMPTY,
        proxy_password: tacky_core::view::tacky_str_t::EMPTY,
        happy_eyeballs: 0,
        lang: tacky_core::view::tacky_str_t::EMPTY,
        public_only: 0,
    };
    // SAFETY: a live handle and a readable config.
    assert_eq!(unsafe { tacky_core::ffi::stream::tacky_stream_connect(c.s, &raw) }, E_ARG);
    raw.domain = tacky_core::view::tacky_str_t::EMPTY;
    raw.n_overrides = 1;
    // SAFETY: as above; a NULL array with a count is refused, not read.
    assert_eq!(unsafe { tacky_core::ffi::stream::tacky_stream_connect(c.s, &raw) }, E_ARG);
    // A proxy with no port.
    raw.domain = tacky_core::view::tacky_str_t::of("example.org");
    raw.n_overrides = 0;
    raw.proxy_host = tacky_core::view::tacky_str_t::of("127.0.0.1");
    // SAFETY: as above.
    assert_eq!(unsafe { tacky_core::ffi::stream::tacky_stream_connect(c.s, &raw) }, E_ARG);
    assert!(last_error().contains("proxy without a port"), "{}", last_error());
    // The Rust config is checked the same way.
    let mut s = Stream::default();
    let mut rc = Config::new("", Endpoint::Srv, TlsPolicy::Required);
    assert!(matches!(s.connect(rc.clone()), Err(StreamError::Arg(_))));
    rc.domain = "x".into();
    rc.endpoint = Endpoint::Tcp { host: String::new(), port: 0, direct_tls: false };
    assert!(matches!(s.connect(rc.clone()), Err(StreamError::Arg(_))));
    rc.endpoint = Endpoint::WebSocket { url: String::new() };
    assert!(matches!(s.connect(rc), Err(StreamError::Arg(_))));
    assert_eq!(StreamError::Closed.to_string(), "the connection has ended");
}

#[test]
fn a_port_nobody_listens_on_is_closed_refused() {
    let c = Client::new();
    c.connect(&Cfg::tcp(closed_port(), TLS_NONE));
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_REFUSED, "{reason}");
}

#[test]
fn a_name_that_does_not_resolve_is_closed_resolve() {
    let c = Client::new();
    let mut cfg = Cfg::tcp(5222, TLS_NONE);
    cfg.host = UNRESOLVABLE.into();
    c.connect(&cfg);
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_RESOLVE, "{reason}");
}

#[test]
fn an_srv_set_that_says_no_service_is_closed_resolve() {
    let mut cfg = Config::new("localhost", Endpoint::Srv, TlsPolicy::Required);
    cfg.srv_lookup = Some(srv(vec![record(".", 0, false)]));
    cfg.discover_websocket = true;
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (code, reason) = closed(&mut s);
    assert_eq!(code, ClosedCode::Resolve, "{reason}");
}

/// The walk steps over a target that refuses, and secures the next: a
/// direct-TLS SRV target behind a dead one.
#[test]
fn the_srv_walk_steps_over_a_dead_target_to_the_next() {
    let r = relay::spawn(RelayConfig::echo(Mode::Direct));
    let mut cfg = Config::new("localhost", Endpoint::Srv, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&r.cert_pem).unwrap();
    let mut dead = record("127.0.0.1", closed_port(), true);
    dead.priority = 0;
    let mut live = record("127.0.0.1", r.port, true);
    live.priority = 5;
    cfg.srv_lookup = Some(srv(vec![dead, live]));
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (open, logs) = rust_until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
    let Event::Open(link) = open else { panic!("{open:?}") };
    assert_eq!((link.endpoint_source, link.direct_tls), ("srv", true));
    assert!(logs.iter().any(|e| matches!(e, Event::Log(_, t) if t.contains("SRV lookup"))), "{logs:?}");
    assert_eq!(s.link().map(|l| l.port), Some(r.port));
    assert!(s.binding(3).is_ok());
}

/// XEP-0495: with happy_eyeballs the targets of one SRV priority are raced,
/// so a dead target (a port whose SYNs are dropped) weighted first does
/// not cost the step before the live one of the same priority is secured;
/// a lower priority waits for the group.
#[test]
fn happy_eyeballs_races_an_srv_priority_group() {
    let r = relay::spawn(RelayConfig::echo(Mode::Direct));
    let mut cfg = Config::new("localhost", Endpoint::Srv, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&r.cert_pem).unwrap();
    cfg.happy_eyeballs = true;
    // A target whose connect hangs; without one (another kernel) the
    // TEST-NET-1 address, which a network may refuse at once instead.
    let stall = stalled_port();
    let mut dead = match &stall {
        Some((_, _, port)) => record("127.0.0.1", *port, true),
        None => record("192.0.2.1", 9, true),
    };
    dead.weight = 65535;
    let mut live = record("127.0.0.1", r.port, true);
    live.weight = 1;
    let mut later = record("127.0.0.1", closed_port(), true);
    later.priority = 9;
    cfg.srv_lookup = Some(srv(vec![dead, live, later]));
    let t0 = Instant::now();
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (open, logs) = rust_until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
    let Event::Open(link) = open else { panic!("{open:?} {logs:?}") };
    assert!(t0.elapsed() < Duration::from_secs(4), "{:?}", t0.elapsed());
    assert_eq!((link.endpoint_source, link.direct_tls), ("srv", true));
    assert_eq!(s.link().map(|l| l.port), Some(r.port));
    assert!(logs.iter().any(|e| matches!(e, Event::Log(_, t) if t.contains("(happy eyeballs)"))), "{logs:?}");
}

/// XEP-0495: a group whose every target refuses gives way to the next
/// priority, which is dialled as before.
#[test]
fn happy_eyeballs_moves_to_the_next_priority_when_the_group_fails() {
    let r = relay::spawn(RelayConfig::echo(Mode::Direct));
    let mut cfg = Config::new("localhost", Endpoint::Srv, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&r.cert_pem).unwrap();
    cfg.happy_eyeballs = true;
    let mut live = record("127.0.0.1", r.port, true);
    live.priority = 5;
    cfg.srv_lookup = Some(srv(vec![record("127.0.0.1", closed_port(), true), record("127.0.0.1", closed_port(), false), live]));
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (open, logs) = rust_until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
    let Event::Open(_) = open else { panic!("{open:?} {logs:?}") };
    assert_eq!(s.link().map(|l| l.port), Some(r.port));
    assert!(logs.iter().any(|e| matches!(e, Event::Log(_, t) if t.contains("happy eyeballs over 2 target(s)"))), "{logs:?}");
}

/// The name a raced SRV target's certificate is verified for: the XMPP
/// domain, never the target (RFC 6120 §13.7.2.1, RFC 6125's reference
/// identity is the source domain), on direct TLS and STARTTLS alike, as
/// the walk without the race does. The relay's certificate names
/// 127.0.0.1, the targets' address, and not the domain: were the target's
/// name handed to the TLS, the race would open; it is refused, and the
/// refusal names the domain. With the domain on the certificate the race
/// opens. Two targets of one priority, so that the race runs.
#[test]
fn happy_eyeballs_verifies_the_winners_certificate_for_the_domain_not_the_target() {
    for (mode, direct) in [(Mode::Direct, true), (Mode::StartTls, false)] {
        for named in [false, true] {
            let mut rc = RelayConfig::echo(mode);
            rc.domain = "chat.example".into();
            if named {
                rc.names.push("chat.example".into());
            }
            let r = relay::spawn(rc);
            let mut cfg = Config::new("chat.example", Endpoint::Srv, TlsPolicy::Required);
            cfg.trust = TlsTrust::from_pem(&r.cert_pem).unwrap();
            cfg.happy_eyeballs = true;
            cfg.srv_lookup = Some(srv(vec![record("127.0.0.1", closed_port(), direct), record("127.0.0.1", r.port, direct)]));
            let mut s = Stream::new(None);
            s.connect(cfg).unwrap();
            let (ev, logs) = rust_until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
            assert!(
                logs.iter().any(|e| matches!(e, Event::Log(_, t) if t.contains("happy eyeballs"))),
                "{mode:?}: the race did not run: {logs:?}"
            );
            match (named, ev) {
                (true, Event::Open(link)) => {
                    assert_eq!((link.direct_tls, link.encrypted), (direct, true), "{mode:?}");
                    assert_eq!(link.certificate.as_ref().map(|c| c.host.as_str()), Some("chat.example"), "{mode:?}");
                }
                (false, Event::Closed(code, reason)) => {
                    assert_eq!(code, ClosedCode::Cert, "{mode:?}: {reason}");
                    assert!(reason.contains("chat.example"), "{mode:?}: {reason}");
                }
                (_, ev) => panic!("{mode:?} named={named}: {ev:?} after {logs:?}"),
            }
        }
    }
}

/// XEP-0156 lets host-meta name a WebSocket on another host: its TLS is
/// verified for that host (the URL's, whose certificate here does not
/// name the XMPP domain), the stream's own checks stay the domain's (the
/// header's `from`, SASL: the session's), and the document itself only
/// counts when it came over HTTPS with a certificate for the domain.
#[test]
fn host_meta_may_name_a_websocket_on_another_host_verified_for_that_host() {
    let r = relay::spawn(RelayConfig::echo(Mode::Wss));
    let (hm_port, hm_cert) = host_meta_server_named(&format!("wss://localhost:{}/xmpp-websocket", r.port), false, "chat.example");
    let pem = format!("{}{}", r.cert_pem, relay::pem_of(&hm_cert));
    let mut cfg = Config::new("chat.example", Endpoint::Srv, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&pem).unwrap();
    cfg.srv_lookup = Some(srv(vec![record("127.0.0.1", closed_port(), false)]));
    cfg.discover_websocket = true;
    cfg.host_meta_at = Some(("127.0.0.1".into(), hm_port));
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (open, logs) = rust_until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
    let Event::Open(link) = open else { panic!("{open:?} after {logs:?}") };
    assert_eq!((link.transport, link.endpoint_source, link.host.as_str()), ("websocket", "host-meta", "localhost"));
    assert_eq!(link.certificate.as_ref().map(|c| c.host.as_str()), Some("localhost"));
    // The same document from a server whose certificate is for another
    // name than the domain is not read: the walk ends with nothing open.
    let (hm_port, hm_cert) = host_meta_server_named(&format!("wss://localhost:{}/xmpp-websocket", r.port), false, "evil.example");
    let pem = format!("{}{}", r.cert_pem, relay::pem_of(&hm_cert));
    let mut cfg = Config::new("chat.example", Endpoint::Srv, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&pem).unwrap();
    cfg.srv_lookup = Some(srv(vec![record("127.0.0.1", closed_port(), false)]));
    cfg.discover_websocket = true;
    cfg.host_meta_at = Some(("127.0.0.1".into(), hm_port));
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (ev, logs) = rust_until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
    assert!(matches!(ev, Event::Closed(..)), "{ev:?} after {logs:?}");
}

/// An HTTPS server on loopback with a certificate of its own for
/// `localhost`, answering one request for host-meta with an XRD naming
/// `url`; its port and its certificate, DER.
fn host_meta_server(url: &str) -> (u16, Vec<u8>) {
    host_meta_server_with(url, false)
}

/// [`host_meta_server`], or with `json` a domain that has the JSON
/// document alone (XEP-0156 §3): the XML request answered 404, the next
/// connection's request for host-meta.json with a JRD naming `url`.
fn host_meta_server_with(url: &str, json: bool) -> (u16, Vec<u8>) {
    host_meta_server_named(url, json, "localhost")
}

/// [`host_meta_server_with`], its certificate for `name` (and 127.0.0.1).
fn host_meta_server_named(url: &str, json: bool, name: &str) -> (u16, Vec<u8>) {
    let mut params = rcgen::CertificateParams::new(vec![name.to_string()]).unwrap();
    params.subject_alt_names.push(rcgen::SanType::IpAddress(std::net::IpAddr::from([127, 0, 0, 1])));
    let key = rcgen::KeyPair::generate().unwrap();
    let cert = params.self_signed(&key).unwrap();
    let server_cfg = Arc::new(
        rustls::ServerConfig::builder()
            .with_no_client_auth()
            .with_single_cert(
                vec![rustls::pki_types::CertificateDer::from(cert.der().to_vec())],
                rustls::pki_types::PrivateKeyDer::try_from(key.serialize_der()).unwrap(),
            )
            .unwrap(),
    );
    let (l, hm_port) = listener();
    let xrd = format!(
        "<?xml version='1.0'?><XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'>\
         <Link rel='urn:xmpp:alt-connections:websocket' href='{url}'/></XRD>"
    );
    let jrd = format!(r#"{{"links":[{{"rel":"urn:xmpp:alt-connections:websocket","href":"{url}"}}]}}"#);
    std::thread::spawn(move || {
        for _ in 0..(if json { 2 } else { 1 }) {
            let (tcp, _) = l.accept().unwrap();
            let mut tls = rustls::StreamOwned::new(rustls::ServerConnection::new(server_cfg.clone()).unwrap(), tcp);
            let mut req = Vec::new();
            let mut buf = [0u8; 4096];
            while !req.windows(4).any(|w| w == b"\r\n\r\n") {
                // A client that refused the certificate hangs up here.
                match tls.read(&mut buf) {
                    Ok(n) if n > 0 => req.extend_from_slice(&buf[..n]),
                    _ => return,
                }
            }
            let asked_json = req.starts_with(b"GET /.well-known/host-meta.json ");
            let reply = match (json, asked_json) {
                (false, _) => format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{xrd}", xrd.len()),
                (true, true) => format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{jrd}", jrd.len()),
                (true, false) => "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".to_owned(),
            };
            tls.write_all(reply.as_bytes()).unwrap();
            tls.conn.send_close_notify();
            tls.flush().unwrap();
        }
    });
    (hm_port, cert.der().to_vec())
}

/// Every TCP candidate refuses; the domain's host-meta names a wss://
/// endpoint, and that is where the stream goes.
#[test]
fn host_meta_names_the_websocket_when_every_target_refuses() {
    let r = relay::spawn(RelayConfig::echo(Mode::Wss));
    let (hm_port, hm_cert) = host_meta_server(&format!("wss://localhost:{}/xmpp-websocket", r.port));
    let pem = format!("{}{}", r.cert_pem, relay::pem_of(&hm_cert));
    let mut cfg = Config::new("localhost", Endpoint::Srv, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&pem).unwrap();
    cfg.srv_lookup = Some(srv(vec![record("127.0.0.1", closed_port(), false)]));
    cfg.discover_websocket = true;
    cfg.host_meta_at = Some(("127.0.0.1".into(), hm_port));
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (open, logs) = rust_until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
    let Event::Open(link) = open else { panic!("{open:?} after {logs:?}") };
    assert_eq!((link.transport, link.endpoint_source, link.encrypted), ("websocket", "host-meta", true));
    assert!(!link.exception && !link.pinned, "{link:?}");
    // The stream runs.
    s.open(&Header { attrs: vec![(String::new(), "to".into(), "localhost".into())], ..Header::default() }).unwrap();
    let (h, _) = rust_until(&mut s, |e| matches!(e, Event::Header(_)));
    let Event::Header(h) = h else { unreachable!() };
    assert_eq!((h.tag.as_str(), h.attr("id")), ("open", Some("r1")));
}

/// XEP-0156's JSON host-meta (since 1.2.0): a domain without the XML
/// document names its WebSocket in host-meta.json, asked next within the
/// same deadline, and the stream goes there.
#[test]
fn the_json_host_meta_names_the_websocket_when_the_xml_one_is_not_there() {
    let r = relay::spawn(RelayConfig::echo(Mode::Wss));
    let (hm_port, hm_cert) = host_meta_server_with(&format!("wss://localhost:{}/xmpp-websocket", r.port), true);
    let pem = format!("{}{}", r.cert_pem, relay::pem_of(&hm_cert));
    let mut cfg = Config::new("localhost", Endpoint::Srv, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&pem).unwrap();
    cfg.srv_lookup = Some(srv(vec![record("127.0.0.1", closed_port(), false)]));
    cfg.discover_websocket = true;
    cfg.host_meta_at = Some(("127.0.0.1".into(), hm_port));
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (open, logs) = rust_until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
    let Event::Open(link) = open else { panic!("{open:?} after {logs:?}") };
    assert_eq!((link.transport, link.endpoint_source), ("websocket", "host-meta"));
    assert!(logs.iter().any(|e| matches!(e, Event::Log(_, t) if t.contains("/.well-known/host-meta: "))), "{logs:?}");
}

/// A time-limited exception for the domain accepts the leaf the user was
/// shown, unverified (possibly an attacker's), and the link says so. It
/// must not reach the host-meta fetch: there it would let whoever answers
/// on 443 name a `wss://` host with a real certificate of its own, and the
/// stream would open there saying `exception=0`. The host-meta server's
/// certificate is untrusted, an exception covers `localhost`, and the
/// WebSocket the document names verifies: the walk does not land on it.
#[test]
fn host_meta_under_an_exception_is_not_trusted() {
    let r = relay::spawn(RelayConfig::echo(Mode::Wss));
    let (hm_port, hm_cert) = host_meta_server(&format!("wss://localhost:{}/xmpp-websocket", r.port));
    let mut cfg = Config::new("localhost", Endpoint::Srv, TlsPolicy::Required);
    // The WebSocket's certificate verifies; the host-meta server's does not,
    // and the exception names it.
    cfg.trust = TlsTrust::from_pem(&r.cert_pem).unwrap();
    cfg.trust.overrides = vec![tacky_core::stream::certtrust::CertOverride {
        host: "localhost".into(),
        sha256: None,
        ignore_until: Some(4_000_000_000),
        ignore_sha256: Some(tacky_core::stream::certtrust::fingerprint(&hm_cert)),
    }];
    cfg.srv_lookup = Some(srv(vec![record("127.0.0.1", closed_port(), false)]));
    cfg.discover_websocket = true;
    cfg.host_meta_at = Some(("127.0.0.1".into(), hm_port));
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (end, logs) = rust_until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
    let Event::Closed(code, reason) = end else { panic!("the stream went where host-meta said: {end:?} after {logs:?}") };
    assert_eq!(code, ClosedCode::Refused, "{reason}");
    let said = |e: &Event| matches!(e, Event::Log(_, t) if t.contains("XEP-0156") && t.contains("was refused"));
    assert!(logs.iter().any(said), "{logs:?}");
    assert!(!logs.iter().any(|e| matches!(e, Event::Cert(_))), "host-meta's refusal is not the stream's: {logs:?}");
}

/// S1 of the alpha7 core audit: the host-meta fetch's socket was never
/// published, so a destroy could not reach it, and the I/O thread and its
/// socket stayed for as long as the server held them. Now a destroy while
/// the fetch waits on a server that says nothing ends it at once: the
/// server sees its connection closed, not the fetch's deadline.
#[test]
fn a_destroy_during_the_host_meta_fetch_cuts_its_socket() {
    let (l, port) = listener();
    let server = stall_one(l);
    let mut cfg = Config::new("localhost", Endpoint::Srv, TlsPolicy::Required);
    cfg.srv_lookup = Some(srv(vec![record("127.0.0.1", closed_port(), false)]));
    cfg.discover_websocket = true;
    cfg.host_meta_at = Some(("127.0.0.1".into(), port));
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let connected = format!("tcp 127.0.0.1:{port}: connected");
    rust_until(&mut s, |e| matches!(e, Event::Log(_, t) if t.starts_with(&connected)));
    // The ClientHello is out and the fetch waits for an answer.
    std::thread::sleep(Duration::from_millis(100));
    let t0 = Instant::now();
    drop(s);
    let eof = server.join().unwrap().expect("the server saw the connection end");
    assert!(eof.duration_since(t0) < Duration::from_secs(1), "{:?}", eof.duration_since(t0));
}

/// Without a host-meta to ask, every target refusing ends the walk refused.
#[test]
fn a_walk_whose_targets_all_refuse_is_closed_refused_even_after_host_meta() {
    let mut cfg = Config::new("localhost", Endpoint::Srv, TlsPolicy::Required);
    cfg.srv_lookup = Some(srv(vec![record("127.0.0.1", closed_port(), false), record("127.0.0.1", closed_port(), true)]));
    cfg.discover_websocket = true;
    cfg.host_meta_at = Some(("127.0.0.1".into(), closed_port()));
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (code, reason) = closed(&mut s);
    assert_eq!(code, ClosedCode::Refused, "{reason}");
}

/// TACKY_STREAM_CLOSED_REFUSED is "every candidate refused us": a walk
/// whose first target timed out and whose last refused is not that, and a
/// host keying its retry on the code must not back off as if the domain
/// were down. Nor is a last target that does not resolve CLOSED resolve,
/// "no address for the domain", when the first one did.
#[test]
fn a_walk_with_one_refusal_among_timeouts_is_not_closed_refused() {
    for (last, not) in [(record("127.0.0.1", closed_port(), false), ClosedCode::Refused), (record(UNRESOLVABLE, 5222, false), ClosedCode::Resolve)] {
        let (l, port) = listener();
        let _server = stall_one(l);
        let mut first = record("127.0.0.1", port, false);
        first.priority = 0;
        let mut last = last;
        last.priority = 5;
        let mut cfg = Config::new("localhost", Endpoint::Srv, TlsPolicy::Required);
        cfg.step_timeout = Duration::from_millis(300);
        cfg.srv_lookup = Some(srv(vec![first, last]));
        let mut s = Stream::new(None);
        s.connect(cfg).unwrap();
        let (code, reason) = closed(&mut s);
        assert_ne!(code, not, "{reason}");
        // The unresolvable name goes to the machine's resolver within the
        // same 300 ms step: on a loaded machine its answer can miss the
        // step, which ends the walk timed out rather than in error. Either
        // is "not every target refused / did not resolve", the point here.
        if not == ClosedCode::Resolve {
            assert!(matches!(code, ClosedCode::Io | ClosedCode::Timeout), "{code:?}: {reason}");
        } else {
            assert_eq!(code, ClosedCode::Io, "{reason}");
        }
    }
}

/// A scripted pre-TLS server, answering the client's preamble header with
/// `reply`.
fn preamble_server(reply: &'static str, then: &'static str) -> u16 {
    let (l, port) = listener();
    std::thread::spawn(move || {
        let mut w = Wire::accept(&l, false);
        w.wait_for("'>");
        w.send(&format!("<stream:stream xmlns='jabber:client' xmlns:stream='{STREAMS}' id='p' from='localhost' version='1.0'>{reply}"));
        if !then.is_empty() {
            w.wait_for("<starttls");
            w.send(then);
        }
        w.until_gone();
    });
    port
}

#[test]
fn a_starttls_the_server_refuses_is_closed_tls() {
    let port = preamble_server(
        "<stream:features><starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/></stream:features>",
        "<failure xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>",
    );
    let c = Client::new();
    c.connect(&Cfg::tcp(port, TLS_REQUIRED));
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_TLS, "{reason}");
}

#[test]
fn a_stream_error_in_the_preamble_is_closed_io_naming_it() {
    let port = preamble_server("<stream:error><host-unknown xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>", "");
    let c = Client::new();
    c.connect(&Cfg::tcp(port, TLS_REQUIRED));
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_IO, "{reason}");
    assert!(reason.contains("host-unknown"), "{reason}");
}

#[test]
fn something_else_before_tls_is_closed_io() {
    let port = preamble_server("<message xmlns='jabber:client'/>", "");
    let c = Client::new();
    c.connect(&Cfg::tcp(port, TLS_REQUIRED));
    assert_eq!(c.expect_closed().0, CLOSED_IO);
}

#[test]
fn a_server_closing_in_the_preamble_is_closed_eof() {
    let port = preamble_server("</stream:stream>", "");
    let c = Client::new();
    c.connect(&Cfg::tcp(port, TLS_REQUIRED));
    assert_eq!(c.expect_closed().0, CLOSED_EOF);
}

#[test]
fn a_preamble_the_server_never_answers_ends_at_the_step_timeout() {
    let (l, port) = listener();
    let _server = stall_one(l);
    let c = Client::new();
    let mut cfg = Cfg::tcp(port, TLS_REQUIRED);
    cfg.step_timeout_ms = 300;
    let t0 = Instant::now();
    c.connect(&cfg);
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_TIMEOUT, "{reason}");
    assert!(t0.elapsed() < Duration::from_secs(3), "{:?}", t0.elapsed());
}

#[test]
fn the_rust_handle_answers_state_before_and_closed_after() {
    let mut s = Stream::new(None);
    assert!(format!("{s:?}").contains("Idle"));
    assert!(s.poll().is_none());
    assert!(matches!(s.close(true), Err(StreamError::State(_))));
    assert!(matches!(s.binding(0), Err(StreamError::Arg(_))));
    assert!(matches!(s.open(&Header::default()), Err(StreamError::State(_))));
    assert!(s.link().is_none() && !s.component());
    assert_eq!(s.stats().bytes_in, 0);
    let r = relay::spawn(RelayConfig::echo(Mode::Plain));
    s.connect(Config::new("localhost", Endpoint::Tcp { host: "127.0.0.1".into(), port: r.port, direct_tls: false }, TlsPolicy::None))
        .unwrap();
    rust_until(&mut s, |e| matches!(e, Event::Open(_)));
    let bad = Header { attrs: vec![(String::new(), "bad name".into(), "x".into())], ..Header::default() };
    assert!(matches!(s.open(&bad), Err(StreamError::Arg(_))));
    let bad = Header { attrs: vec![(String::new(), "to".into(), "\u{1}".into())], ..Header::default() };
    assert!(matches!(s.open(&bad), Err(StreamError::Arg(_))));
    let lang = Header {
        attrs: vec![("http://www.w3.org/XML/1998/namespace".into(), "lang".into(), "en".into())],
        ..Header::default()
    };
    assert!(s.open(&lang).is_ok());
    s.close(false).unwrap();
    assert!(matches!(s.close(false), Err(StreamError::Closed)));
    assert!(matches!(closed(&mut s), (ClosedCode::Eof, _)));
    assert!(s.poll().is_none());
    assert!(s.link().is_some());
    assert!(tacky_core::stream::now_ms() >= 1);
}
