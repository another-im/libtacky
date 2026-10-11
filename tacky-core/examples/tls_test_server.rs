//! A small HTTPS server for a host's tests of the TLS client (`tacky_net_tls_*`)
//! and of an HTTP client over it: HTTP/1.1 over the same rustls the client
//! links, with a certificate made at start by rcgen and written as PEM for
//! the client to trust. Not shipped anywhere; an example rather than a
//! binary so that rcgen stays a dev-dependency.
//!
//! ```text
//! tls-test-server --cert PATH [--name NAME]... [--expired] [--nul-in-subject]
//! ```
//!
//! Listens on 127.0.0.1, an ephemeral port; writes the certificate (valid
//! for `localhost`, `127.0.0.1` and every `--name`; with `--expired`, valid
//! only through 2020, for the suites of the certificates a user accepts
//! although they do not verify) to PATH, then prints
//! `port N` on stdout. Exits when stdin ends, so a test that opened it as a
//! pipe only has to close the pipe. One request per connection; every
//! answer carries `Connection: close`, and the connection ends with
//! close_notify unless the route says otherwise.
//!
//! | route | answer |
//! |---|---|
//! | `/hello` | 200, `hello over tls`, Content-Length |
//! | `/bytes/N` | 200, N bytes of `a`..`z` repeating, Content-Length |
//! | `/drip/N` | the same N bytes in 1 KiB pieces 20 ms apart |
//! | `/echo` | 200, the request's body; `X-Method` its method, `X-Content-Type` its Content-Type |
//! | `/headers` | 200, the request's head (request line and headers) as the body |
//! | `/body?TEXT` | 200, TEXT percent-decoded as the body, `Content-Type: application/json` (a document a test writes in its URL) |
//! | `/status/N` | status N, `status N` |
//! | `/redirect/N?to=URL` | status N, `Location: URL` (the rest of the target after `to=`, as it is) |
//! | `/chunked` | 200, `hello world` in two chunks |
//! | `/close` | 200 without Content-Length: the body ends with the connection, closed cleanly |
//! | `/truncate` | the same, but the socket is cut without close_notify |
//! | `/slow/MS` | `/hello` after MS milliseconds |
//! | `/hang` | nothing, until the client goes away |
//! | anything else | 404 |

use std::io::{BufRead, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::sync::Arc;
use std::time::Duration;

use rustls::pki_types::{CertificateDer, PrivateKeyDer};
use rustls::{ServerConfig, ServerConnection, StreamOwned};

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

fn usage() -> ! {
    eprintln!("usage: tls-test-server --cert PATH [--name NAME]... [--expired] [--nul-in-subject]");
    std::process::exit(2);
}

fn main() {
    let mut cert_path = None;
    let mut names = vec!["localhost".to_owned()];
    let mut expired = false;
    let mut nul_in_subject = false;
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        match a.as_str() {
            "--cert" => cert_path = Some(args.next().unwrap_or_else(|| usage())),
            "--name" => names.push(args.next().unwrap_or_else(|| usage())),
            "--expired" => expired = true,
            "--nul-in-subject" => nul_in_subject = true,
            _ => usage(),
        }
    }
    let cert_path = cert_path.unwrap_or_else(|| usage());

    let mut params = rcgen::CertificateParams::new(names).expect("certificate names");
    params.subject_alt_names.push(rcgen::SanType::IpAddress(std::net::IpAddr::from([127, 0, 0, 1])));
    params.distinguished_name.push(rcgen::DnType::CommonName, "tls-test-server");
    if nul_in_subject {
        params.distinguished_name.push(rcgen::DnType::OrganizationName, "bank.example\0.attacker");
    }
    if expired {
        params.not_before = rcgen::date_time_ymd(2019, 1, 1);
        params.not_after = rcgen::date_time_ymd(2020, 1, 1);
    }
    let key = rcgen::KeyPair::generate().expect("key");
    let cert = params.self_signed(&key).expect("certificate");
    std::fs::write(&cert_path, pem_of(cert.der())).expect("write the certificate");
    let chain = vec![CertificateDer::from(cert.der().to_vec())];
    let key = PrivateKeyDer::try_from(key.serialize_der()).expect("key der");
    let mut config = ServerConfig::builder().with_no_client_auth().with_single_cert(chain, key).expect("server config");
    config.alpn_protocols = vec![b"http/1.1".to_vec()];
    let config = Arc::new(config);

    let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
    let port = listener.local_addr().expect("local addr").port();
    println!("port {port}");
    let _ = std::io::stdout().flush();

    // The end of stdin is the end of the server.
    std::thread::spawn(|| {
        let mut sink = Vec::new();
        let _ = std::io::stdin().lock().read_to_end(&mut sink);
        std::process::exit(0);
    });

    for tcp in listener.incoming().flatten() {
        let config = config.clone();
        std::thread::spawn(move || serve(tcp, config));
    }
}

struct Request {
    method: String,
    target: String,
    head: String,
    content_type: String,
    body: Vec<u8>,
}

type Tls = StreamOwned<ServerConnection, TcpStream>;

fn read_request(tls: &mut Tls) -> Option<Request> {
    let mut reader = std::io::BufReader::new(tls);
    let mut head = String::new();
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line).ok()? == 0 {
            return None;
        }
        if line == "\r\n" || line == "\n" {
            break;
        }
        head.push_str(&line);
    }
    let mut lines = head.lines();
    let mut first = lines.next()?.split_whitespace();
    let method = first.next()?.to_owned();
    let target = first.next()?.to_owned();
    let mut length = 0usize;
    let mut content_type = String::new();
    for l in lines {
        if let Some((k, v)) = l.split_once(':') {
            let v = v.trim();
            if k.eq_ignore_ascii_case("content-length") {
                length = v.parse().ok()?;
            } else if k.eq_ignore_ascii_case("content-type") {
                content_type = v.to_owned();
            }
        }
    }
    let mut body = vec![0u8; length];
    reader.read_exact(&mut body).ok()?;
    Some(Request { method, target, head, content_type, body })
}

/// `%XX` decoded (and `+` left as it is): the query of a `/body` request.
fn percent_decode(s: &str) -> Vec<u8> {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            if let Some(v) = std::str::from_utf8(&b[i + 1..i + 3]).ok().and_then(|h| u8::from_str_radix(h, 16).ok()) {
                out.push(v);
                i += 3;
                continue;
            }
        }
        out.push(b[i]);
        i += 1;
    }
    out
}

fn pattern(n: usize) -> Vec<u8> {
    (0..n).map(|i| b'a' + (i % 26) as u8).collect()
}

fn reason(code: u16) -> &'static str {
    match code {
        200 => "OK",
        301 => "Moved Permanently",
        302 => "Found",
        303 => "See Other",
        307 => "Temporary Redirect",
        308 => "Permanent Redirect",
        404 => "Not Found",
        500 => "Internal Server Error",
        _ => "Status",
    }
}

fn answer(tls: &mut Tls, code: u16, extra: &[(&str, String)], body: &[u8]) {
    let mut out = format!("HTTP/1.1 {code} {}\r\nContent-Length: {}\r\nConnection: close\r\n", reason(code), body.len());
    for (k, v) in extra {
        out.push_str(&format!("{k}: {v}\r\n"));
    }
    out.push_str("\r\n");
    let _ = tls.write_all(out.as_bytes());
    let _ = tls.write_all(body);
}

/// The polite end: close_notify, then wait for the client to go (a close
/// with unread bytes in the socket would be a reset that loses the answer).
fn finish(mut tls: Tls) {
    tls.conn.send_close_notify();
    let _ = tls.flush();
    let _ = tls.sock.shutdown(Shutdown::Write);
    let _ = tls.sock.set_read_timeout(Some(Duration::from_secs(5)));
    let mut buf = [0u8; 4096];
    while matches!(tls.sock.read(&mut buf), Ok(n) if n > 0) {}
}

fn serve(tcp: TcpStream, config: Arc<ServerConfig>) {
    let Ok(conn) = ServerConnection::new(config) else { return };
    let mut tls = StreamOwned::new(conn, tcp);
    let Some(req) = read_request(&mut tls) else { return };
    let path = req.target.split('?').next().unwrap_or_default().to_owned();
    let parts: Vec<&str> = path.trim_start_matches('/').split('/').collect();
    match parts.as_slice() {
        ["hello"] => answer(&mut tls, 200, &[], b"hello over tls"),
        ["bytes", n] => answer(&mut tls, 200, &[], &pattern(n.parse().unwrap_or(0))),
        ["drip", n] => {
            let body = pattern(n.parse().unwrap_or(0));
            let head = format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
            let _ = tls.write_all(head.as_bytes());
            for piece in body.chunks(1024) {
                if tls.write_all(piece).and_then(|()| tls.flush()).is_err() {
                    return;
                }
                std::thread::sleep(Duration::from_millis(20));
            }
        }
        ["echo"] => {
            let extra = [("X-Method", req.method.clone()), ("X-Content-Type", req.content_type.clone())];
            answer(&mut tls, 200, &extra, &req.body);
        }
        ["headers"] => answer(&mut tls, 200, &[], req.head.as_bytes()),
        ["body"] => {
            let query = req.target.split_once('?').map(|(_, q)| q).unwrap_or_default();
            answer(&mut tls, 200, &[("Content-Type", "application/json".to_owned())], &percent_decode(query));
        }
        ["status", n] => {
            let code = n.parse().unwrap_or(500);
            answer(&mut tls, code, &[], format!("status {code}").as_bytes());
        }
        ["redirect", n] => {
            let code = n.parse().unwrap_or(302);
            let to = req.target.split_once("to=").map(|(_, t)| t.to_owned()).unwrap_or_default();
            answer(&mut tls, code, &[("Location", to)], b"");
        }
        ["chunked"] => {
            let _ = tls.write_all(b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n6\r\nhello \r\n5\r\nworld\r\n0\r\n\r\n");
        }
        ["close"] => {
            let _ = tls.write_all(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nclosed cleanly");
        }
        ["truncate"] => {
            let _ = tls.write_all(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\ncut short");
            let _ = tls.flush();
            let _ = tls.sock.shutdown(Shutdown::Both);
            return;
        }
        ["slow", ms] => {
            std::thread::sleep(Duration::from_millis(ms.parse().unwrap_or(0)));
            answer(&mut tls, 200, &[], b"hello over tls");
        }
        ["hang"] => {
            let mut buf = [0u8; 1024];
            while matches!(tls.sock.read(&mut buf), Ok(n) if n > 0) {}
            return;
        }
        _ => answer(&mut tls, 404, &[], b"not found"),
    }
    finish(tls);
}
