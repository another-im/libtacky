//! The stream core's I/O thread on the paths the other suites leave: a
//! WebSocket `<close/>` naming another URI, host-meta's WebSocket failing
//! (refused, or its certificate), a polite close before the header, a
//! destroy while the input queue is full, a frame the WebSocket cannot
//! take behind one it can, a pre-TLS root that is no stream, and the
//! bindings' Debug.

mod stream_support;

use std::io::{Read, Write};
use std::sync::Arc;
use std::time::{Duration, Instant};

use minidom::Element;
use stream_support::*;
use tacky_core::stream::srv::{SrvLookup, SrvRecord};
use tacky_core::stream::transport::TlsTrust;
use tacky_core::stream::{Bindings, ClosedCode, Config, Endpoint, Event, Header, INPUT_CAP, Stream, TlsPolicy};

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

fn srv_refusing() -> SrvLookup {
    let port = closed_port();
    SrvLookup(Arc::new(move |name: &str| {
        Ok(vec![SrvRecord { priority: 0, weight: 0, port, target: "127.0.0.1".into(), direct_tls: name.starts_with("_xmpps") }])
    }))
}

/// An HTTPS server on loopback answering one host-meta request with an XRD
/// naming `url`; its port and its certificate, DER.
fn host_meta_server(url: &str) -> (u16, Vec<u8>) {
    let mut params = rcgen::CertificateParams::new(vec!["localhost".to_string()]).unwrap();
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
    let (l, port) = listener();
    let xrd = format!(
        "<?xml version='1.0'?><XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'>\
         <Link rel='urn:xmpp:alt-connections:websocket' href='{url}'/></XRD>"
    );
    std::thread::spawn(move || {
        let (tcp, _) = l.accept().unwrap();
        let mut tls = rustls::StreamOwned::new(rustls::ServerConnection::new(server_cfg).unwrap(), tcp);
        let mut req = Vec::new();
        let mut buf = [0u8; 4096];
        while !req.windows(4).any(|w| w == b"\r\n\r\n") {
            match tls.read(&mut buf) {
                Ok(n) if n > 0 => req.extend_from_slice(&buf[..n]),
                _ => return,
            }
        }
        let reply = format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{xrd}", xrd.len());
        tls.write_all(reply.as_bytes()).unwrap();
        tls.conn.send_close_notify();
        tls.flush().unwrap();
    });
    (port, cert.der().to_vec())
}

fn via_host_meta(url: &str, trust_ws: Option<&str>) -> (Event, Vec<Event>) {
    let (hm_port, hm_cert) = host_meta_server(url);
    let pem = format!("{}{}", relay::pem_of(&hm_cert), trust_ws.unwrap_or(""));
    let mut cfg = Config::new("localhost", Endpoint::Srv, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&pem).unwrap();
    cfg.srv_lookup = Some(srv_refusing());
    cfg.discover_websocket = true;
    cfg.host_meta_at = Some(("127.0.0.1".into(), hm_port));
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    rust_until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)))
}

#[test]
fn a_websocket_host_meta_names_that_refuses_is_one_more_refusal() {
    let (end, logs) = via_host_meta(&format!("wss://localhost:{}/xmpp-websocket", closed_port()), None);
    let Event::Closed(code, reason) = end else { panic!("{end:?}") };
    assert_eq!(code, ClosedCode::Refused, "{reason}");
    assert!(logs.iter().any(|e| matches!(e, Event::Log(_, t) if t.starts_with("websocket wss://localhost:"))), "{logs:?}");
}

#[test]
fn a_websocket_host_meta_names_with_an_untrusted_certificate_ends_the_walk_closed_cert() {
    let r = relay::spawn(RelayConfig::echo(Mode::Wss));
    let (end, logs) = via_host_meta(&format!("wss://localhost:{}/xmpp-websocket", r.port), None);
    let Event::Closed(code, reason) = end else { panic!("{end:?}") };
    assert_eq!(code, ClosedCode::Cert, "{reason}");
    assert!(logs.iter().any(|e| matches!(e, Event::Cert(c) if c.host == "localhost")), "{logs:?}");
}

/// RFC 7395 §3.6.1: a `<close/>` with `see-other-uri` is the footer, and the
/// URI rides on it.
#[test]
fn a_websocket_close_naming_another_uri_is_a_footer_carrying_it() {
    let (l, port) = listener();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, true);
        w.answer_open();
        w.send(&format!("<close xmlns='{FRAMING}' see-other-uri='wss://elsewhere.example/ws'/>"));
        w.until_gone();
    });
    let c = scripted(port, true);
    let Ev::Footer(Some(f)) = c.next() else { panic!("no footer") };
    assert_eq!((f.tag.as_str(), attr(&f, "see-other-uri")), ("close", Some("wss://elsewhere.example/ws")));
    drop(c);
    server.join().unwrap();
}

/// A frame the WebSocket cannot take, right behind one it can in the same
/// read: the sweep's read fails, and the element before it still arrives.
#[test]
fn a_bad_frame_behind_a_good_one_ends_the_stream_after_it() {
    let (l, port) = listener();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, true);
        w.answer_open();
        let Sock::Ws(ws) = &mut w.sock else { unreachable!() };
        let payload = b"<message xmlns='jabber:client' id='m1'/>";
        let mut raw = vec![0x81, payload.len() as u8];
        raw.extend_from_slice(payload);
        // Opcode 3 is reserved (RFC 6455 §5.2).
        raw.extend_from_slice(&[0x83, 0x00]);
        ws.get_mut().write_all(&raw).unwrap();
        w.until_gone();
    });
    let c = scripted(port, true);
    let el = c.expect_element();
    assert_eq!(attr(&el, "id"), Some("m1"));
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_IO, "{reason}");
    drop(c);
    server.join().unwrap();
}

/// Before the stream is opened there is no footer to send; the polite close
/// still ends a `wss://` TLS with close_notify, and the end is EOF.
#[test]
fn a_polite_close_before_the_header_sends_no_footer() {
    let r = relay::spawn(RelayConfig::echo(Mode::Wss));
    let mut cfg = Config::new("localhost", Endpoint::WebSocket { url: format!("wss://localhost:{}/xmpp-websocket", r.port) }, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&r.cert_pem).unwrap();
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    rust_until(&mut s, |e| matches!(e, Event::Open(_)));
    let t0 = Instant::now();
    s.close(true).unwrap();
    let (end, _) = rust_until(&mut s, |e| matches!(e, Event::Closed(..)));
    assert!(matches!(end, Event::Closed(ClosedCode::Eof, _)), "{end:?}");
    assert!(t0.elapsed() < Duration::from_secs(1), "{:?}", t0.elapsed());
    assert_eq!(s.stats().bytes_out, 0);
}

/// The I/O thread of a full queue waits on the wakeup alone; a destroy then
/// stops it at its next look.
#[test]
fn a_destroy_while_the_input_queue_is_full_stops_the_thread() {
    let r = relay::spawn(RelayConfig::echo(Mode::Plain));
    let mut s = Stream::new(None);
    s.connect(Config::new("localhost", Endpoint::Tcp { host: "127.0.0.1".into(), port: r.port, direct_tls: false }, TlsPolicy::None))
        .unwrap();
    rust_until(&mut s, |e| matches!(e, Event::Open(_)));
    s.open(&Header { attrs: vec![(String::new(), "to".into(), "localhost".into())], ..Header::default() }).unwrap();
    rust_until(&mut s, |e| matches!(e, Event::Element(el) if el.name() == "features"));
    let polled = s.stats().bytes_in;
    s.send(&Element::builder("big", NS_RELAY).attr(minidom::rxml::NcName::try_from("n").unwrap(), (2 * INPUT_CAP).to_string()).build())
        .unwrap();
    let deadline = Instant::now() + T;
    while s.stats().bytes_in < polled + INPUT_CAP as u64 {
        assert!(Instant::now() < deadline, "{:?}", s.stats());
        std::thread::sleep(Duration::from_millis(5));
    }
    // The thread has looked at the queue again and found it full.
    std::thread::sleep(Duration::from_millis(50));
    let was = s.stats().bytes_in;
    std::thread::sleep(Duration::from_millis(50));
    assert_eq!(s.stats().bytes_in, was, "the thread still reads");
    drop(s);
    std::thread::sleep(Duration::from_millis(100));
}

/// In the clear, the server's first root must be a stream header.
#[test]
fn a_pre_tls_root_that_is_no_stream_is_closed_io() {
    let (l, port) = listener();
    std::thread::spawn(move || {
        let mut w = Wire::accept(&l, false);
        w.wait_for("'>");
        w.send("<html xmlns='http://www.w3.org/1999/xhtml'>");
        w.until_gone();
    });
    let c = Client::new();
    c.connect(&Cfg::tcp(port, TLS_REQUIRED));
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_IO, "{reason}");
    assert!(reason.contains("not a stream header"), "{reason}");
}

#[test]
fn the_bindings_debug_says_which_there_are_never_the_bytes() {
    let b = Bindings { exporter: Some(vec![0xab; 32]), tls12_exporter: None, end_point: Some(vec![0xcd; 32]) };
    let d = format!("{b:?}");
    assert_eq!(d, "Bindings { exporter: true, tls12_exporter: false, end_point: true }");
}

/// tacky_stream_config_t's public_only (since 1.3.8): a target the server
/// named is dialled on the public internet only, so a loopback host is
/// never connected to and the stream closes as a resolve, while the same
/// config without it connects (audit 2026-12-07 B6).
#[test]
fn public_only_through_the_c_abi_dials_no_loopback_address() {
    let (l, port) = listener();
    l.set_nonblocking(true).unwrap();
    let c = Client::new();
    c.connect(&Cfg { public_only: true, ..Cfg::tcp(port, TLS_NONE) });
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_RESOLVE, "{reason}");
    assert!(reason.contains("no public address"), "{reason}");
    assert!(l.accept().is_err(), "nothing connected");
    let c = Client::new();
    c.connect(&Cfg::tcp(port, TLS_NONE));
    c.expect_open();
}
