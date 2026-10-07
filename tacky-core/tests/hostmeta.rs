//! XEP-0156 host-meta over real HTTPS: the runner's last way in when
//! nothing is named and no TCP endpoint answers. The server here is a
//! rustls one on loopback with a certificate made for the test, trusted
//! through `TlsTrust::extra_roots` alone, so verification is on.

use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::Arc;

use tacky_core::stream::transport::{TlsTrust, discover_websocket_at};

struct Cert {
    der: Vec<u8>,
    key: Vec<u8>,
}

fn cert() -> Cert {
    let params = rcgen::CertificateParams::new(vec!["localhost".to_string()]).unwrap();
    let key = rcgen::KeyPair::generate().unwrap();
    let c = params.self_signed(&key).unwrap();
    Cert { der: c.der().to_vec(), key: key.serialize_der() }
}

/// One HTTPS answer: `reply` to whatever request arrives, then the close;
/// the request is handed back when the thread is joined.
fn serve(c: &Cert, reply: String) -> (u16, std::thread::JoinHandle<String>) {
    serve_and(c, reply, false)
}

/// [`serve`], or with `hold` the keep-alive front end that ignores
/// `Connection: close`: after the reply it keeps the connection and reads
/// until the client is gone.
fn serve_and(c: &Cert, reply: String, hold: bool) -> (u16, std::thread::JoinHandle<String>) {
    let cfg = Arc::new(
        rustls::ServerConfig::builder()
            .with_no_client_auth()
            .with_single_cert(
                vec![rustls::pki_types::CertificateDer::from(c.der.clone())],
                rustls::pki_types::PrivateKeyDer::try_from(c.key.clone()).unwrap(),
            )
            .unwrap(),
    );
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let h = std::thread::spawn(move || {
        let Ok((tcp, _)) = l.accept() else { return String::new() };
        let conn = rustls::ServerConnection::new(cfg).unwrap();
        let mut tls = rustls::StreamOwned::new(conn, tcp);
        let mut req = Vec::new();
        let mut buf = [0u8; 4096];
        while !req.windows(4).any(|w| w == b"\r\n\r\n") {
            match tls.read(&mut buf) {
                Ok(0) | Err(_) => return String::from_utf8_lossy(&req).into_owned(),
                Ok(n) => req.extend_from_slice(&buf[..n]),
            }
        }
        let _ = tls.write_all(reply.as_bytes());
        if hold {
            let _ = tls.flush();
            while !matches!(tls.read(&mut buf), Ok(0) | Err(_)) {}
        } else {
            tls.conn.send_close_notify();
            let _ = tls.flush();
        }
        String::from_utf8_lossy(&req).into_owned()
    });
    (port, h)
}

fn trust(c: &Cert) -> TlsTrust {
    TlsTrust { extra_roots: vec![c.der.clone()], ..Default::default() }
}

const XRD: &str = "<?xml version='1.0'?><XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'>\
    <Link rel='urn:xmpp:alt-connections:websocket' href='wss://localhost:5281/xmpp-websocket'/></XRD>";

#[test]
fn the_websocket_endpoint_comes_from_the_domains_host_meta() {
    let c = cert();
    let (port, h) = serve(
        &c,
        format!("HTTP/1.1 200 OK\r\nContent-Type: application/xrd+xml\r\nContent-Length: {}\r\n\r\n{XRD}", XRD.len()),
    );
    let url = discover_websocket_at("127.0.0.1", port, "localhost", &trust(&c), &|_| ()).unwrap();
    assert_eq!(url, "wss://localhost:5281/xmpp-websocket");
    let req = h.join().unwrap();
    assert!(req.starts_with("GET /.well-known/host-meta HTTP/1.1\r\n"), "{req}");
    assert!(req.contains("\r\nHost: localhost\r\n"), "the domain, not the address dialled: {req}");
}

#[test]
fn a_host_meta_the_certificate_does_not_vouch_for_is_not_read() {
    let c = cert();
    let (port, h) = serve(&c, format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{XRD}", XRD.len()));
    let other = cert();
    let r = discover_websocket_at("127.0.0.1", port, "localhost", &trust(&other), &|_| ());
    assert!(r.is_err(), "{r:?}");
    let _ = h.join();
}

/// A front end that keeps the connection open after a complete answer is
/// read by the answer's own framing, not waited out to the read timeout.
#[test]
fn a_complete_host_meta_is_read_from_a_server_that_never_closes() {
    let c = cert();
    let (port, h) = serve_and(
        &c,
        format!("HTTP/1.1 200 OK\r\nContent-Type: application/xrd+xml\r\nContent-Length: {}\r\n\r\n{XRD}", XRD.len()),
        true,
    );
    let t0 = std::time::Instant::now();
    let url = discover_websocket_at("127.0.0.1", port, "localhost", &trust(&c), &|_| ()).unwrap();
    assert_eq!(url, "wss://localhost:5281/xmpp-websocket");
    assert!(t0.elapsed() < tacky_core::stream::transport::HOST_META_TIMEOUT, "not waited out: {:?}", t0.elapsed());
    let _ = h.join();
}

/// The web front's certificate is not the XMPP server's: a refusal of it is
/// said in the lookup's error, for the log, and never left in the account's
/// slot, where the host would show it as the stream's refusal and an
/// exception taken on it would cover every later XMPP handshake.
#[test]
fn a_refused_host_meta_certificate_is_named_in_the_error_and_kept_out_of_the_accounts_slot() {
    let c = cert();
    let (port, h) = serve(&c, format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{XRD}", XRD.len()));
    let account = trust(&cert());
    let e = discover_websocket_at("127.0.0.1", port, "localhost", &account, &|_| ()).unwrap_err();
    assert!(e.to_string().contains("certificate for localhost was refused"), "{e}");
    assert!(e.to_string().contains("sha256 "), "{e}");
    assert_eq!(account.rejected.peek(), None, "the host-meta refusal is not the account's");
    let _ = h.join();
}

#[test]
fn a_redirect_is_not_followed_and_a_document_without_wss_names_nothing() {
    let c = cert();
    let (port, h) = serve(&c, "HTTP/1.1 302 Found\r\nLocation: https://evil.example/\r\nContent-Length: 0\r\n\r\n".into());
    let e = discover_websocket_at("127.0.0.1", port, "localhost", &trust(&c), &|_| ()).unwrap_err();
    assert!(e.to_string().contains("302"), "{e}");
    let _ = h.join();
    let doc = "<XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'>\
        <Link rel='urn:xmpp:alt-connections:websocket' href='ws://localhost/plain'/></XRD>";
    let (port, h) = serve(&c, format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{doc}", doc.len()));
    let e = discover_websocket_at("127.0.0.1", port, "localhost", &trust(&c), &|_| ()).unwrap_err();
    assert!(e.to_string().contains("no wss://"), "{e}");
    let _ = h.join();
}
