//! A WebSocket server for a host's tests of the WebSocket client
//! (`tacky_net_ws_*` and its bindings): RFC 6455 over tungstenite's server
//! half, plain and under rustls with a certificate made at start by rcgen
//! and written as PEM for the client to trust. Not shipped anywhere; an
//! example so that rcgen and the server halves stay dev-dependencies.
//!
//! ```text
//! ws-test-server --cert PATH
//! ```
//!
//! Listens on 127.0.0.1 twice, ephemeral ports, plain and TLS (the
//! certificate valid for `localhost` and `127.0.0.1`, written to PATH),
//! and prints `port N tls M` on stdout. Exits when stdin ends. Every
//! connection on a thread of its own.
//!
//! The Upgrade: the path `/refuse` is answered 403; `/force` names the
//! subprotocol `forced` whatever was offered; otherwise the first
//! subprotocol offered is chosen. Then every text and binary message is
//! echoed, except these text messages:
//!
//! | message | what the server does |
//! |---|---|
//! | `headers` | a text message: the Upgrade's headers, `name: value` lines, names lower-case |
//! | `close CODE REASON` | its close frame with CODE and REASON (`close` alone: one without a code) |
//! | `drop` | cuts the connection without a close frame |
//! | `ping DATA` | a ping with DATA; once the pong comes, a text `pong DATA` |
//! | `big N` | a binary message of N bytes |
//! | `deaf` | reads nothing more and keeps the connection 8 s |

#![allow(missing_docs, clippy::indexing_slicing)]

use std::io::{Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::sync::Arc;
use std::time::Duration;

use rustls::pki_types::{CertificateDer, PrivateKeyDer};
use rustls::{ServerConfig, ServerConnection, StreamOwned};
use tungstenite::handshake::server::{ErrorResponse, Request, Response};
use tungstenite::protocol::CloseFrame;
use tungstenite::protocol::frame::coding::CloseCode;
use tungstenite::{Message, WebSocket};

fn pem_of(der: &[u8]) -> String {
    use base64::Engine as _;
    let b64 = base64::engine::general_purpose::STANDARD.encode(der);
    let mut pem = String::from("-----BEGIN CERTIFICATE-----\n");
    for line in b64.as_bytes().chunks(64) {
        pem.push_str(std::str::from_utf8(line).unwrap_or_default());
        pem.push('\n');
    }
    pem.push_str("-----END CERTIFICATE-----\n");
    pem
}

trait Io: Read + Write + Send {
    fn cut(&self);
}

impl Io for TcpStream {
    fn cut(&self) {
        let _ = self.shutdown(Shutdown::Both);
    }
}

impl Io for StreamOwned<ServerConnection, TcpStream> {
    fn cut(&self) {
        let _ = self.sock.shutdown(Shutdown::Both);
    }
}

fn main() {
    let mut args = std::env::args().skip(1);
    let cert_path = match (args.next().as_deref(), args.next()) {
        (Some("--cert"), Some(p)) => p,
        _ => {
            eprintln!("usage: ws-test-server --cert PATH");
            std::process::exit(2);
        }
    };
    let mut params = rcgen::CertificateParams::new(vec!["localhost".to_owned()]).expect("certificate names");
    params.subject_alt_names.push(rcgen::SanType::IpAddress(std::net::IpAddr::from([127, 0, 0, 1])));
    params.distinguished_name.push(rcgen::DnType::CommonName, "ws-test-server");
    let key = rcgen::KeyPair::generate().expect("key");
    let cert = params.self_signed(&key).expect("certificate");
    std::fs::write(&cert_path, pem_of(cert.der())).expect("write the certificate");
    let chain = vec![CertificateDer::from(cert.der().to_vec())];
    let key = PrivateKeyDer::try_from(key.serialize_der()).expect("key der");
    let mut config = ServerConfig::builder().with_no_client_auth().with_single_cert(chain, key).expect("server config");
    config.alpn_protocols = vec![b"http/1.1".to_vec()];
    let config = Arc::new(config);

    let plain = TcpListener::bind("127.0.0.1:0").expect("bind");
    let tls = TcpListener::bind("127.0.0.1:0").expect("bind");
    println!("port {} tls {}", plain.local_addr().expect("addr").port(), tls.local_addr().expect("addr").port());
    let _ = std::io::stdout().flush();

    std::thread::spawn(|| {
        let mut sink = Vec::new();
        let _ = std::io::stdin().lock().read_to_end(&mut sink);
        std::process::exit(0);
    });
    std::thread::spawn(move || {
        for tcp in tls.incoming().flatten() {
            let config = config.clone();
            std::thread::spawn(move || {
                if let Ok(conn) = ServerConnection::new(config) {
                    serve(Box::new(StreamOwned::new(conn, tcp)));
                }
            });
        }
    });
    for tcp in plain.incoming().flatten() {
        std::thread::spawn(move || serve(Box::new(tcp)));
    }
}

fn serve(io: Box<dyn Io>) {
    let mut headers = String::new();
    let cb = |req: &Request, mut resp: Response| -> Result<Response, ErrorResponse> {
        for (k, v) in req.headers() {
            headers.push_str(&format!("{}: {}\n", k.as_str().to_ascii_lowercase(), v.to_str().unwrap_or("")));
        }
        let path = req.uri().path();
        if path == "/refuse" {
            let mut e = ErrorResponse::new(Some("refused".into()));
            *e.status_mut() = tungstenite::http::StatusCode::FORBIDDEN;
            return Err(e);
        }
        let chosen = if path == "/force" {
            Some("forced".to_owned())
        } else {
            req.headers()
                .get("Sec-WebSocket-Protocol")
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.split(',').next())
                .map(|p| p.trim().to_owned())
        };
        if let Some(p) = chosen
            && let Ok(v) = p.parse()
        {
            resp.headers_mut().insert("Sec-WebSocket-Protocol", v);
        }
        Ok(resp)
    };
    let Ok(mut ws) = tungstenite::accept_hdr(io, cb) else { return };
    let mut pinged: Option<Vec<u8>> = None;
    loop {
        let m = match ws.read() {
            Ok(m) => m,
            Err(_) => return,
        };
        let r = match m {
            Message::Text(t) => command(&mut ws, t.as_str(), &headers, &mut pinged),
            Message::Binary(b) => ws.send(Message::Binary(b)).map(|_| true),
            Message::Pong(p) => match pinged.take() {
                Some(d) if d == p.to_vec() => {
                    ws.send(Message::text(format!("pong {}", String::from_utf8_lossy(&d)))).map(|_| true)
                }
                other => {
                    pinged = other;
                    Ok(true)
                }
            },
            _ => Ok(true),
        };
        match r {
            Ok(true) => {}
            _ => return,
        }
    }
}

/// One text message: a command or an echo. `Ok(false)` ends the connection.
fn command(ws: &mut WebSocket<Box<dyn Io>>, t: &str, headers: &str, pinged: &mut Option<Vec<u8>>) -> tungstenite::Result<bool> {
    let (word, rest) = t.split_once(' ').unwrap_or((t, ""));
    match word {
        "headers" => ws.send(Message::text(headers)).map(|_| true),
        "close" => {
            let frame = if t == "close" {
                None
            } else {
                let (code, reason) = rest.split_once(' ').unwrap_or((rest, ""));
                Some(CloseFrame { code: CloseCode::from(code.parse::<u16>().unwrap_or(1000)), reason: reason.to_owned().into() })
            };
            ws.close(frame)?;
            // Drive the handshake to its end.
            loop {
                match ws.read() {
                    Ok(_) => {}
                    Err(_) => return Ok(false),
                }
            }
        }
        "drop" => {
            ws.get_ref().cut();
            Ok(false)
        }
        "ping" => {
            *pinged = Some(rest.as_bytes().to_vec());
            ws.send(Message::Ping(rest.as_bytes().to_vec().into())).map(|_| true)
        }
        "big" => {
            let n = rest.parse::<usize>().unwrap_or(0);
            // The client may hang up at the frame's header: a failed write ends it.
            Ok(ws.send(Message::binary(vec![b'b'; n])).is_ok())
        }
        "deaf" => {
            std::thread::sleep(Duration::from_secs(8));
            Ok(false)
        }
        _ => ws.send(Message::text(t)).map(|_| true),
    }
}
