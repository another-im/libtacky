//! XEP-0156 host-meta, read the ways a real front end ends its answer --
//! or fails to: a body delimited by the close (with `close_notify` and
//! without), an answer that grows without end, one that stops half-way and
//! holds the socket, and bytes after the handshake that are not TLS at all.
//! The server is a rustls one on loopback with a certificate made for the
//! test, trusted through `TlsTrust::extra_roots` alone, so verification is
//! on throughout.

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::Arc;
use std::time::{Duration, Instant};

use tacky_core::stream::transport::{HOST_META_TIMEOUT, TlsTrust, discover_websocket_at};

type ServerTls = rustls::StreamOwned<rustls::ServerConnection, TcpStream>;

const XRD: &str = "<?xml version='1.0'?><XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'>\
    <Link rel='urn:xmpp:alt-connections:websocket' href='wss://localhost:5281/xmpp-websocket'/></XRD>";

/// A certificate for `localhost`, and the trust that accepts it.
fn cert() -> (rustls::pki_types::CertificateDer<'static>, rustls::pki_types::PrivateKeyDer<'static>, TlsTrust) {
    let params = rcgen::CertificateParams::new(vec!["localhost".to_string()]).unwrap();
    let key = rcgen::KeyPair::generate().unwrap();
    let c = params.self_signed(&key).unwrap();
    let trust = TlsTrust { extra_roots: vec![c.der().to_vec()], ..Default::default() };
    (c.der().clone(), rustls::pki_types::PrivateKeyDer::try_from(key.serialize_der()).unwrap(), trust)
}

/// One HTTPS connection: the request is read to its blank line, then
/// `answer` has the TLS stream to do with as the test says.
fn serve(answer: impl FnOnce(&mut ServerTls) + Send + 'static) -> (u16, TlsTrust, std::thread::JoinHandle<()>) {
    let (der, key, trust) = cert();
    let cfg = Arc::new(rustls::ServerConfig::builder().with_no_client_auth().with_single_cert(vec![der], key).unwrap());
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let h = std::thread::spawn(move || {
        let (tcp, _) = l.accept().unwrap();
        let mut tls = rustls::StreamOwned::new(rustls::ServerConnection::new(cfg).unwrap(), tcp);
        let mut req = Vec::new();
        let mut buf = [0u8; 4096];
        while !req.windows(4).any(|w| w == b"\r\n\r\n") {
            let n = tls.read(&mut buf).unwrap();
            assert!(n > 0, "the client hung up before its request was whole");
            req.extend_from_slice(&buf[..n]);
        }
        answer(&mut tls);
    });
    (port, trust, h)
}

fn discover(port: u16, trust: &TlsTrust) -> Result<String, String> {
    discover_websocket_at("127.0.0.1", port, "localhost", trust, &|_| ()).map_err(|e| e.to_string())
}

/// No `Content-Length` and no chunks: the body is what comes before the
/// server's `close_notify`, which ends the read as the response's end.
#[test]
fn a_body_the_close_delimits_is_read_to_the_close_notify() {
    let (port, trust, h) = serve(|tls| {
        tls.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: application/xrd+xml\r\n\r\n").unwrap();
        tls.flush().unwrap();
        std::thread::sleep(Duration::from_millis(50));
        tls.write_all(XRD.as_bytes()).unwrap();
        tls.conn.send_close_notify();
        tls.flush().unwrap();
    });
    assert_eq!(discover(port, &trust).unwrap(), "wss://localhost:5281/xmpp-websocket");
    h.join().unwrap();
}

/// The same body ended by a bare TCP close, without `close_notify`: as for
/// the XMPP stream, that is the end of what the server had to say.
#[test]
fn a_body_the_close_delimits_is_read_to_a_close_without_close_notify() {
    let (port, trust, h) = serve(|tls| {
        tls.write_all(format!("HTTP/1.1 200 OK\r\n\r\n{XRD}").as_bytes()).unwrap();
        tls.flush().unwrap();
        tls.sock.shutdown(std::net::Shutdown::Both).unwrap();
    });
    assert_eq!(discover(port, &trust).unwrap(), "wss://localhost:5281/xmpp-websocket");
    h.join().unwrap();
}

/// A response that says it is a megabyte and keeps coming is refused once
/// it is past what a host-meta document may be, not read to the end.
#[test]
fn an_answer_longer_than_a_document_may_be_is_refused_part_way() {
    let (port, trust, h) = serve(|tls| {
        let _ = tls.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 1048576\r\n\r\n");
        let filler = vec![b' '; 16 * 1024];
        for _ in 0..64 {
            if tls.write_all(&filler).is_err() {
                return;
            }
        }
    });
    let e = discover(port, &trust).unwrap_err();
    assert_eq!(e, "io: host-meta: the response is too long");
    h.join().unwrap();
}

/// A server that sends half its answer and then holds the socket is given
/// up on at the read timeout, and the error says so in words rather than
/// "resource temporarily unavailable".
#[test]
fn an_answer_that_stops_half_way_is_given_up_at_the_timeout() {
    let (done_tx, done_rx) = std::sync::mpsc::channel::<()>();
    let (port, trust, h) = serve(move |tls| {
        tls.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 400\r\n\r\n<?xml").unwrap();
        tls.flush().unwrap();
        let _ = done_rx.recv();
    });
    let t0 = Instant::now();
    let e = discover(port, &trust).unwrap_err();
    done_tx.send(()).unwrap();
    assert_eq!(e, format!("io: host-meta: no complete response within {}s", HOST_META_TIMEOUT.as_secs()));
    assert!(t0.elapsed() >= HOST_META_TIMEOUT - Duration::from_millis(100), "{:?}", t0.elapsed());
    h.join().unwrap();
}

/// After the handshake the server writes bytes that are no TLS record: the
/// read fails, and with no certificate refused behind it the error is the
/// read's own, under the host-meta name.
#[test]
fn bytes_that_are_not_tls_after_the_handshake_fail_the_read() {
    let (port, trust, h) = serve(|tls| {
        tls.flush().unwrap();
        tls.sock.write_all(b"HTTP/1.1 200 OK\r\n\r\nthis is not a TLS record").unwrap();
        let mut rest = Vec::new();
        let _ = tls.sock.read_to_end(&mut rest);
    });
    let e = discover(port, &trust).unwrap_err();
    assert!(e.starts_with("io: host-meta: ") && !e.contains("was refused"), "{e}");
    assert!(!e.contains("no complete response") && !e.contains("names no"), "{e}");
    h.join().unwrap();
}
