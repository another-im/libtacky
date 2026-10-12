//! How a TLS stream ends, and how long its handshakes may take: the polite
//! close's close_notify, the server's hang-up with and without one, before
//! and after its XMPP footer, and handshakes a server dribbles out a byte
//! at a time against the step timeout. The server is a few lines of
//! rustls on loopback, so it can end the TLS exactly where a test needs.

mod stream_support;

use std::io::{Read, Write};
use std::net::TcpStream;
use std::sync::Arc;
use std::sync::mpsc;
use std::time::{Duration, Instant};

use stream_support::*;
use tacky_core::stream::OUTPUT_CAP;
use tacky_core::view::OwnedNode;

type ServerTls = rustls::StreamOwned<rustls::ServerConnection, TcpStream>;

/// A certificate for `localhost` and 127.0.0.1, as a server config and
/// the PEM a client trusts.
fn server_config() -> (Arc<rustls::ServerConfig>, String) {
    let mut params = rcgen::CertificateParams::new(vec!["localhost".to_string()]).unwrap();
    params.subject_alt_names.push(rcgen::SanType::IpAddress(std::net::IpAddr::from([127, 0, 0, 1])));
    let key = rcgen::KeyPair::generate().unwrap();
    let cert = params.self_signed(&key).unwrap();
    let cfg = rustls::ServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(
            vec![rustls::pki_types::CertificateDer::from(cert.der().to_vec())],
            rustls::pki_types::PrivateKeyDer::try_from(key.serialize_der()).unwrap(),
        )
        .unwrap();
    (Arc::new(cfg), relay::pem_of(cert.der()))
}

/// Read from the client until `needle` has arrived.
fn read_until(tls: &mut ServerTls, seen: &mut Vec<u8>, needle: &str) {
    let mut buf = [0u8; 4096];
    while !seen.windows(needle.len()).any(|w| w == needle.as_bytes()) {
        let n = tls.read(&mut buf).expect("the client went early");
        assert!(n > 0, "the client went before sending {needle:?}");
        seen.extend_from_slice(&buf[..n]);
    }
}

/// A direct-TLS server for one client: the handshake, the client's header
/// answered with one and empty features, then `script`.
fn tls_server<R: Send + 'static>(script: impl FnOnce(&mut ServerTls, &mut Vec<u8>) -> R + Send + 'static) -> (u16, String, std::thread::JoinHandle<R>) {
    let (cfg, pem) = server_config();
    let (l, port) = listener();
    let h = std::thread::spawn(move || {
        let (tcp, _) = l.accept().unwrap();
        let mut tls = rustls::StreamOwned::new(rustls::ServerConnection::new(cfg).unwrap(), tcp);
        let mut seen = Vec::new();
        read_until(&mut tls, &mut seen, "<stream:stream");
        read_until(&mut tls, &mut seen, ">");
        seen.clear();
        tls.write_all(
            format!(
                "<?xml version='1.0'?><stream:stream xmlns='jabber:client' xmlns:stream='{STREAMS}' \
                 id='t1' from='localhost' version='1.0'><stream:features/>"
            )
            .as_bytes(),
        )
        .unwrap();
        tls.flush().unwrap();
        script(&mut tls, &mut seen)
    });
    (port, pem, h)
}

/// A client on `port`, direct TLS, its stream open.
fn tls_client(port: u16, pem: &str) -> Client {
    let c = Client::new();
    let mut cfg = Cfg::tcp(port, TLS_REQUIRED);
    cfg.direct_tls = true;
    cfg.ca_pem = pem.to_owned();
    assert_eq!(c.connect(&cfg), OK, "{}", last_error());
    c.expect_open();
    c.open_and_read();
    c
}

/// RFC 8446 §6.1: a polite close ends the TLS with close_notify after the
/// footers, not with a bare TCP close the server logs as truncation.
#[test]
fn a_polite_close_over_tls_sends_close_notify() {
    let (port, pem, server) = tls_server(|tls, seen| {
        read_until(tls, seen, "</stream:stream>");
        tls.write_all(b"</stream:stream>").unwrap();
        tls.flush().unwrap();
        // Ok(0) is close_notify; UnexpectedEof is the TCP close alone.
        let mut buf = [0u8; 1024];
        loop {
            match tls.read(&mut buf) {
                Ok(0) => return Ok(tls.conn.process_new_packets().map(|s| s.peer_has_closed()).unwrap_or(true)),
                Ok(_) => {}
                Err(e) => return Err(e.kind()),
            }
        }
    });
    let c = tls_client(port, &pem);
    assert_eq!(c.close(true), OK);
    assert_eq!(c.expect_closed().0, CLOSED_EOF);
    assert_eq!(server.join().unwrap(), Ok(true), "the client cut the TLS without close_notify");
}

/// The server ends the TLS without close_notify before its XMPP footer:
/// the stream was cut, and CLOSED says so rather than passing it off as
/// the server's orderly end (what ffi::net::tls reports as truncation).
#[test]
fn the_server_hanging_up_without_close_notify_is_named_so() {
    let (port, pem, server) = tls_server(|tls, _| {
        tls.flush().unwrap();
        tls.sock.shutdown(std::net::Shutdown::Both).unwrap();
    });
    let c = tls_client(port, &pem);
    server.join().unwrap();
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_IO, "{reason}");
    assert!(reason.contains("close_notify"), "{reason}");
}

/// After its footer, the XMPP stream's own close, a server that skips
/// close_notify has still ended in good order: FOOTER, then CLOSED eof.
/// So has one that sends close_notify without a footer.
#[test]
fn the_server_hanging_up_after_its_footer_or_with_close_notify_is_closed_eof() {
    for footer in [true, false] {
        let (port, pem, server) = tls_server(move |tls, _| {
            if footer {
                tls.write_all(b"</stream:stream>").unwrap();
            } else {
                tls.conn.send_close_notify();
            }
            tls.flush().unwrap();
            tls.sock.shutdown(std::net::Shutdown::Both).unwrap();
        });
        let c = tls_client(port, &pem);
        server.join().unwrap();
        if footer {
            assert!(matches!(c.next(), Ev::Footer(None)));
        }
        let (code, reason) = c.expect_closed();
        assert_eq!(code, CLOSED_EOF, "footer {footer}: {reason}");
    }
}

/// A server that writes `bytes` one at a time, `gap` apart, after reading
/// whatever the client sent first; it holds the socket until `done`.
fn dribbler(bytes: Vec<u8>, gap: Duration, done: mpsc::Receiver<()>) -> u16 {
    let (l, port) = listener();
    std::thread::spawn(move || {
        let (mut tcp, _) = l.accept().unwrap();
        let mut buf = [0u8; 4096];
        let _ = tcp.read(&mut buf);
        for b in bytes {
            if tcp.write_all(&[b]).is_err() {
                break;
            }
            std::thread::sleep(gap);
        }
        let _ = done.recv();
    });
    port
}

/// The first flight of a real TLS server for `localhost`: what a dribbler
/// sends a client that will never get the rest in time.
fn server_hello() -> Vec<u8> {
    let (cfg, _) = server_config();
    let client_cfg = tacky_core::stream::transport::tls_config(&tacky_core::stream::transport::TlsTrust::native()).unwrap();
    let mut client = rustls::ClientConnection::new(client_cfg, "localhost".try_into().unwrap()).unwrap();
    let mut hello = Vec::new();
    client.write_tls(&mut hello).unwrap();
    let mut server = rustls::ServerConnection::new(cfg).unwrap();
    server.read_tls(&mut hello.as_slice()).unwrap();
    server.process_new_packets().unwrap();
    let mut out = Vec::new();
    while server.wants_write() {
        server.write_tls(&mut out).unwrap();
    }
    out
}

/// tacky_core.h bounds each step, a TLS handshake among them, by the
/// step timeout as a whole: a server that sends its handshake a byte at a
/// time, each well inside the timeout, is given up on at it.
#[test]
fn a_tls_handshake_dribbled_byte_by_byte_ends_at_the_step_timeout() {
    let (done, rx) = mpsc::channel();
    let port = dribbler(server_hello(), Duration::from_millis(400), rx);
    let c = Client::new();
    let mut cfg = Cfg::tcp(port, TLS_REQUIRED);
    cfg.direct_tls = true;
    cfg.step_timeout_ms = 1000;
    let t0 = Instant::now();
    assert_eq!(c.connect(&cfg), OK);
    let (code, reason) = c.expect_closed();
    let took = t0.elapsed();
    done.send(()).unwrap();
    assert_eq!(code, CLOSED_TIMEOUT, "{reason}");
    // The step, and the 400 ms read that may straddle it.
    assert!(took < Duration::from_millis(2500), "{took:?}");
}

/// The same for a WebSocket's HTTP Upgrade, its answer a byte at a time.
#[test]
fn a_websocket_handshake_dribbled_byte_by_byte_ends_at_the_step_timeout() {
    let (done, rx) = mpsc::channel();
    let answer = b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n".to_vec();
    let port = dribbler(answer, Duration::from_millis(400), rx);
    let c = Client::new();
    let mut cfg = Cfg::ws(format!("ws://127.0.0.1:{port}/xmpp-websocket"), TLS_NONE);
    cfg.step_timeout_ms = 1000;
    let t0 = Instant::now();
    assert_eq!(c.connect(&cfg), OK);
    let (code, reason) = c.expect_closed();
    let took = t0.elapsed();
    done.send(()).unwrap();
    assert_eq!(code, CLOSED_TIMEOUT, "{reason}");
    assert!(took < Duration::from_millis(2500), "{took:?}");
}

/// The STARTTLS preamble reads with what is left of its step, not a whole
/// step per read: a server that says one byte just before the deadline and
/// then nothing is given up on at the deadline, not a step after it.
#[test]
fn a_preamble_answered_late_and_then_not_at_all_ends_at_the_step_timeout() {
    let (done, rx) = mpsc::channel();
    let (l, port) = listener();
    std::thread::spawn(move || {
        let (mut tcp, _) = l.accept().unwrap();
        let mut buf = [0u8; 4096];
        let _ = tcp.read(&mut buf);
        std::thread::sleep(Duration::from_millis(800));
        let _ = tcp.write_all(b"<");
        let _ = rx.recv();
    });
    let c = Client::new();
    let mut cfg = Cfg::tcp(port, TLS_REQUIRED);
    cfg.step_timeout_ms = 1000;
    let t0 = Instant::now();
    assert_eq!(c.connect(&cfg), OK);
    let (code, reason) = c.expect_closed();
    let took = t0.elapsed();
    done.send(()).unwrap();
    assert_eq!(code, CLOSED_TIMEOUT, "{reason}");
    // A whole step after the byte would be 1.8 s.
    assert!(took < Duration::from_millis(1500), "{took:?}");
}

/// The output cap over TLS, where a write parks inside rustls (its
/// complete_io writing records the server does not read) rather than in a
/// plain write: the outbox fills to OUTPUT_CAP and no further, the send
/// past it is refused E_CLOSED and ends the stream, CLOSED io naming the
/// bound, and the server sees the socket go.
#[test]
fn a_tls_server_that_stops_reading_ends_the_stream_at_the_output_cap() {
    let (done_tx, done_rx) = mpsc::channel::<()>();
    let (port, pem, server) = tls_server(move |tls, _seen| {
        // Never reads again until the test is done with the client.
        let _ = done_rx.recv();
        let t0 = Instant::now();
        let mut buf = vec![0u8; 256 * 1024];
        while matches!(tls.read(&mut buf), Ok(n) if n > 0) {}
        t0.elapsed()
    });
    let c = tls_client(port, &pem);
    let big = |i: usize| {
        OwnedNode::new("message", "jabber:client")
            .attr("id", &format!("big{i}"))
            .child(OwnedNode::new("body", "").text(&"x".repeat(1_000_000)))
    };
    let mut refused = None;
    let mut len = 0u64;
    for i in 0..256 {
        // Only the I/O thread's writes lower it, so it is no less when the
        // send looks.
        let queued = c.stats().queued_out;
        let (rc, n) = c.send(&big(i));
        if rc != OK {
            refused = Some((rc, queued));
            break;
        }
        len = n as u64;
        assert!(c.stats().queued_out <= OUTPUT_CAP as u64, "the outbox stays under the cap");
    }
    let (rc, queued) = refused.expect("a send was refused before 256 MB went to a server that reads nothing");
    assert_eq!(rc, E_CLOSED, "{}", last_error());
    assert!(queued + len + 2 > OUTPUT_CAP as u64, "refused only at the cap: {queued} queued, {len} more");
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_IO, "{reason}");
    assert!(reason.contains("not reading") && reason.contains(&OUTPUT_CAP.to_string()), "{reason}");
    done_tx.send(()).unwrap();
    let gone_after = server.join().unwrap();
    assert!(gone_after < Duration::from_secs(5), "the socket was cut: {gone_after:?}");
}
