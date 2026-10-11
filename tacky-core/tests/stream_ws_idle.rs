//! A WebSocket I/O thread whose sweep stopped at the queue's cap reads on
//! without waiting only while tungstenite still holds frames: once a read
//! finds nothing it waits in poll(2) again rather than spinning. One test in
//! its own binary, since it measures the process's CPU time.

#![cfg(all(unix, feature = "net"))]

use std::net::TcpListener;
use std::time::{Duration, Instant};

use tacky_core::stream::{Config, Endpoint, Event, Stream, TlsPolicy};
use tungstenite::handshake::server::{Request, Response};
use tungstenite::Message;

fn cpu_secs() -> f64 {
    // SAFETY: getrusage writes the zeroed struct it is given.
    let mut ru: libc::rusage = unsafe { std::mem::zeroed() };
    unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut ru) };
    let t = |tv: libc::timeval| tv.tv_sec as f64 + tv.tv_usec as f64 / 1e6;
    t(ru.ru_utime) + t(ru.ru_stime)
}

fn frame(n: usize) -> String {
    format!("<message xmlns='jabber:client'><body>{}</body></message>", "x".repeat(n))
}

#[test]
fn a_websocket_quiet_after_a_sweep_stopped_at_the_cap_does_not_spin() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    std::thread::spawn(move || {
        let (s, _) = l.accept().unwrap();
        let mut ws = tungstenite::accept_hdr(s, |_r: &Request, mut resp: Response| {
            resp.headers_mut().insert("Sec-WebSocket-Protocol", "xmpp".parse().unwrap());
            Ok(resp)
        })
        .unwrap();
        ws.send(Message::Text(
            "<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' from='localhost' id='1' version='1.0'/>".into(),
        ))
        .unwrap();
        // Just under the cap, unpolled.
        for _ in 0..15 {
            ws.send(Message::Text(frame(65_500).into())).unwrap();
        }
        std::thread::sleep(Duration::from_millis(700));
        // One frame past the room left: the sweep stops at the cap with
        // nothing left behind in tungstenite.
        ws.send(Message::Text(frame(100_000).into())).unwrap();
        // Then silence, the connection kept open.
        std::thread::sleep(Duration::from_secs(30));
    });

    let mut s = Stream::new(None);
    let cfg = Config::new("localhost", Endpoint::WebSocket { url: format!("ws://127.0.0.1:{port}/") }, TlsPolicy::None);
    s.connect(cfg).unwrap();
    std::thread::sleep(Duration::from_millis(1500));
    let mut elements = 0;
    let t0 = Instant::now();
    while elements < 16 && t0.elapsed() < Duration::from_secs(10) {
        match s.poll() {
            Some(Event::Element(_)) => elements += 1,
            Some(Event::Closed(c, r)) => panic!("closed {c:?} {r}"),
            Some(_) => {}
            None => std::thread::sleep(Duration::from_millis(10)),
        }
    }
    assert_eq!(elements, 16);

    // The server says nothing: the process should be all but idle.
    let c0 = cpu_secs();
    let w0 = Instant::now();
    while w0.elapsed() < Duration::from_secs(2) {
        assert!(s.poll().is_none());
        std::thread::sleep(Duration::from_millis(100));
    }
    let used = cpu_secs() - c0;
    assert!(used < 0.5, "{used:.2} s of CPU in 2 s of silence");
}
