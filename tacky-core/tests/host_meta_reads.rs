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

use tacky_core::stream::transport::{HOST_META_TIMEOUT, TlsTrust, discover_websocket_at, discover_websocket_bounded};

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

/// S1 of the alpha7 core audit: the fetch had a timeout per read and none
/// as a whole, so a server writing its answer one byte at a time, each
/// inside the timeout, held it (and the stream's handle, Connecting) for as
/// long as it kept going. Now one deadline bounds the whole fetch: here a
/// byte every 400 ms against a deadline of 1 s ends at the deadline.
#[test]
fn a_host_meta_answer_dribbled_byte_by_byte_ends_at_its_deadline() {
    let (done_tx, done_rx) = std::sync::mpsc::channel::<()>();
    let (port, trust, h) = serve(move |tls| {
        let answer = format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{XRD}", XRD.len());
        for b in answer.as_bytes() {
            if tls.write_all(&[*b]).and_then(|()| tls.flush()).is_err() {
                return;
            }
            if done_rx.recv_timeout(Duration::from_millis(400)).is_ok() {
                return;
            }
        }
    });
    let t0 = Instant::now();
    let e = discover_websocket_bounded("127.0.0.1", port, "localhost", &trust, Duration::from_secs(1), &|| false, &|_| (), &|_| ())
        .unwrap_err()
        .to_string();
    let took = t0.elapsed();
    let _ = done_tx.send(());
    assert_eq!(e, "io: host-meta: no complete response within 1s");
    assert!(took >= Duration::from_millis(900) && took < Duration::from_millis(1800), "{took:?}");
    h.join().unwrap();
}

/// The same for the handshake: a peer that accepts the connection and
/// answers the ClientHello a byte at a time (the first bytes of a TLS
/// record that never completes) is given up at the deadline too.
#[test]
fn a_handshake_dribbled_byte_by_byte_ends_at_the_deadline() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let (done_tx, done_rx) = std::sync::mpsc::channel::<()>();
    let h = std::thread::spawn(move || {
        let (mut tcp, _) = l.accept().unwrap();
        let mut hello = [0u8; 512];
        let _ = tcp.read(&mut hello);
        // A handshake record's header, then a body of 16 KiB that never comes.
        for b in [0x16u8, 0x03, 0x03, 0x40, 0x00].iter().chain(std::iter::repeat(&0u8).take(64)) {
            if tcp.write_all(&[*b]).is_err() {
                return;
            }
            if done_rx.recv_timeout(Duration::from_millis(400)).is_ok() {
                return;
            }
        }
    });
    let (_, _, trust) = cert();
    let t0 = Instant::now();
    let e = discover_websocket_bounded("127.0.0.1", port, "localhost", &trust, Duration::from_secs(1), &|| false, &|_| (), &|_| ())
        .unwrap_err()
        .to_string();
    let took = t0.elapsed();
    let _ = done_tx.send(());
    assert_eq!(e, "io: host-meta: no complete response within 1s");
    assert!(took < Duration::from_millis(1800), "{took:?}");
    h.join().unwrap();
}

/// The driver's cut reaches the fetch: the socket is handed to `dialled`
/// (the stream core publishes it, so a destroy shuts it down), and `stop`
/// is honoured, so a fetch waiting on a server that says nothing ends at
/// once with "given up", not at its deadline.
#[test]
fn a_cut_socket_and_a_stop_end_the_fetch_at_once() {
    let (done_tx, done_rx) = std::sync::mpsc::channel::<()>();
    let (port, trust, h) = serve(move |_tls| {
        let _ = done_rx.recv();
    });
    let held: std::sync::Mutex<Option<TcpStream>> = std::sync::Mutex::new(None);
    let stopped = std::sync::atomic::AtomicBool::new(false);
    let t0 = Instant::now();
    let e = std::thread::scope(|scope| {
        scope.spawn(|| {
            std::thread::sleep(Duration::from_millis(300));
            stopped.store(true, std::sync::atomic::Ordering::SeqCst);
            if let Some(s) = held.lock().unwrap().as_ref() {
                s.shutdown(std::net::Shutdown::Both).unwrap();
            }
        });
        discover_websocket_bounded(
            "127.0.0.1",
            port,
            "localhost",
            &trust,
            Duration::from_secs(10),
            &|| stopped.load(std::sync::atomic::Ordering::SeqCst),
            &|tcp| *held.lock().unwrap() = Some(tcp.try_clone().unwrap()),
            &|_| (),
        )
        .unwrap_err()
        .to_string()
    });
    let took = t0.elapsed();
    done_tx.send(()).unwrap();
    assert_eq!(e, "io: host-meta: given up");
    assert!(took < Duration::from_secs(2), "{took:?}");
    assert!(held.lock().unwrap().is_some(), "the socket was handed over");
    h.join().unwrap();
}
