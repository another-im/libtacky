//! The transport's dial as the stream core's I/O thread reaches it, through
//! `Transport::connect` with a StartTls candidate: a dial that connects and
//! a refused port, with the trace lines each says and the kind the refusal
//! carries. Loopback only.
//!
//! Until 2026-09-29 this file drove `transport::dial_with`, the cancellable
//! dial tacky-core's HTTP client shared with the Rust session's runner; that client moved to
//! the host and took the abort, the deadline and the helper thread
//! with it, so only the resolve-and-connect cases remain.

use std::net::TcpListener;
use std::sync::Mutex;

use tacky_core::stream::error::Error;
use tacky_core::stream::error::Kind;
use tacky_core::stream::transport::{Candidate, TlsTrust, Transport};

fn starttls(port: u16) -> Candidate {
    Candidate::StartTls { host: "127.0.0.1".into(), port }
}

#[test]
fn a_dial_to_a_listening_port_connects_and_traces_the_address_and_the_connect() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let lines = Mutex::new(Vec::new());
    let trace = |l: String| lines.lock().unwrap().push(l);
    let t = Transport::connect(&starttls(port), "localhost", &TlsTrust::native(), &trace).unwrap();
    assert_eq!(t.tcp().unwrap().peer_addr().unwrap().port(), port);
    assert!(!t.is_encrypted());
    let lines = lines.into_inner().unwrap();
    assert_eq!(lines[0], format!("127.0.0.1:{port} resolves to 127.0.0.1"), "{lines:?}");
    assert!(lines[1].starts_with(&format!("tcp 127.0.0.1:{port}: connected in ")), "{lines:?}");
}

#[test]
fn a_refused_port_names_the_host_the_port_and_the_error() {
    // A port that was listening a moment ago and is not now.
    let port = {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        l.local_addr().unwrap().port()
    };
    let lines = Mutex::new(Vec::new());
    let trace = |l: String| lines.lock().unwrap().push(l);
    let m = match Transport::connect(&starttls(port), "localhost", &TlsTrust::native(), &trace) {
        Err(Error::Io(Kind::Refused, m)) => m,
        other => panic!("expected a refusal, got {:?}", other.map(|_| ())),
    };
    assert!(m.starts_with(&format!("connecting to 127.0.0.1:{port}: ")), "{m}");
    let lines = lines.into_inner().unwrap();
    assert!(lines.iter().any(|l| l.starts_with(&format!("tcp 127.0.0.1:{port}: ")) && l.contains(" after ")), "{lines:?}");
}

/// The WebSocket handshake's `Host` is the URL's authority. It was the
/// account's domain, so `ws://xmpp.example.com:5443/ws` for `example.com`
/// asked `xmpp.example.com` for `example.com`, and a proxy routing on the
/// virtual host sent it elsewhere or answered 404.
#[test]
fn a_websocket_handshake_names_the_urls_host_and_port_not_the_account_domain() {
    use std::io::{BufRead, BufReader};
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let peer = std::thread::spawn(move || {
        let (sock, _) = listener.accept().unwrap();
        let mut head = Vec::new();
        for line in BufReader::new(sock).lines() {
            let line = line.unwrap();
            if line.is_empty() {
                break;
            }
            head.push(line);
        }
        head // dropped here: the handshake fails, which is not the point
    });
    let url = format!("ws://127.0.0.1:{port}/xmpp-websocket");
    let _ = Transport::connect(&Candidate::WebSocket { url }, "example.test", &TlsTrust::native(), &|_| ());
    let head = peer.join().unwrap();
    let host: Vec<_> = head.iter().filter(|l| l.to_ascii_lowercase().starts_with("host:")).collect();
    assert_eq!(host, [&format!("Host: 127.0.0.1:{port}")], "{head:?}");
}

/// A WebSocket endpoint that accepts the TCP connection and never answers
/// the TLS ClientHello: the dial gives up after `CONNECT_TIMEOUT`, saying
/// so, rather than wait as long as the peer holds the connection.
#[test]
fn a_websocket_handshake_nobody_answers_ends_after_the_connect_timeout() {
    use tacky_core::stream::transport::CONNECT_TIMEOUT;
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    std::thread::spawn(move || {
        let held = listener.accept();
        std::thread::sleep(CONNECT_TIMEOUT * 3);
        drop(held);
    });
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let url = format!("wss://127.0.0.1:{port}/xmpp-websocket");
        let _ = tx.send(Transport::connect(&Candidate::WebSocket { url }, "example.test", &TlsTrust::native(), &|_| ()).err());
    });
    let err = rx.recv_timeout(CONNECT_TIMEOUT + std::time::Duration::from_secs(3)).expect("the dial still waits");
    let m = err.expect("a dial nobody answers fails").to_string();
    assert!(m.contains("no answer from 127.0.0.1:") && m.contains(&format!("within {}s", CONNECT_TIMEOUT.as_secs())), "{m}");
}

/// RFC 8305: with more than one address, the next is tried after a short
/// head start rather than after the whole step: a first address that
/// swallows the SYN (RFC 5737's TEST-NET-1 here) does not hold the dial for
/// the step's ten seconds before the one that answers.
#[test]
fn a_dead_first_address_does_not_cost_the_whole_step() {
    use std::time::{Duration, Instant};
    use tacky_core::stream::transport::dial_addresses;
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let addrs: Vec<std::net::SocketAddr> = vec!["192.0.2.1:9".parse().unwrap(), format!("127.0.0.1:{port}").parse().unwrap()];
    let lines = Mutex::new(Vec::new());
    let trace = |l: String| lines.lock().unwrap().push(l);
    let t0 = Instant::now();
    let tcp = dial_addresses("example.test", port, &addrs, Duration::from_secs(10), &|| false, &trace).unwrap();
    assert!(t0.elapsed() < Duration::from_secs(3), "{:?}", t0.elapsed());
    assert_eq!(tcp.peer_addr().unwrap().port(), port);
    // The whole walk still ends within the step when nothing answers. A
    // network whose router rejects TEST-NET-1 answers refused at once.
    let dead: Vec<std::net::SocketAddr> = vec!["192.0.2.1:9".parse().unwrap(), "192.0.2.2:9".parse().unwrap()];
    let t0 = Instant::now();
    let e = dial_addresses("example.test", 9, &dead, Duration::from_millis(800), &|| false, &|_| ()).unwrap_err();
    assert!(t0.elapsed() < Duration::from_secs(3), "{:?}", t0.elapsed());
    assert!(matches!(&e, Error::Io(Kind::TimedOut | Kind::Refused, _)), "{e:?}");
}
