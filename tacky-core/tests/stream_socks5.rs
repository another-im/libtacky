//! The stream through a SOCKS5 proxy: a forwarding proxy on loopback in
//! front of the relay, the TLS end to end through it, and nothing asked
//! around it -- no SRV lookup and no host-meta fetch for a domain dialled
//! through a proxy.

mod stream_support;

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use stream_support::*;
use tacky_core::stream::socks5::Proxy;
use tacky_core::stream::srv::SrvLookup;
use tacky_core::stream::transport::TlsTrust;
use tacky_core::stream::{ClosedCode, Config, Endpoint, Event, Stream, TlsPolicy};

/// What a proxy was asked for, as `host:port`, in order.
type Asked = Arc<Mutex<Vec<String>>>;

/// A SOCKS5 proxy taking no login that connects every request to
/// 127.0.0.1 on the asked port (the name is only recorded: `localhost`
/// is the relay's certificate name) and copies both ways; `refuse` answers
/// every request with reply code 4 instead, as Tor does for a name that
/// does not resolve.
fn forwarding_proxy(refuse: bool) -> (Proxy, Asked) {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let asked: Asked = Arc::default();
    let seen = asked.clone();
    std::thread::spawn(move || {
        for s in l.incoming() {
            let Ok(mut s) = s else { return };
            let seen = seen.clone();
            std::thread::spawn(move || {
                let mut b = [0u8; 2];
                s.read_exact(&mut b).unwrap();
                let mut methods = vec![0; usize::from(b[1])];
                s.read_exact(&mut methods).unwrap();
                s.write_all(&[5, 0]).unwrap();
                let mut req = [0u8; 4];
                s.read_exact(&mut req).unwrap();
                assert_eq!(req[3], 3, "the target goes as a name");
                let mut len = [0u8; 1];
                s.read_exact(&mut len).unwrap();
                let mut name = vec![0; usize::from(len[0])];
                s.read_exact(&mut name).unwrap();
                let mut p = [0u8; 2];
                s.read_exact(&mut p).unwrap();
                let port = u16::from_be_bytes(p);
                seen.lock().unwrap().push(format!("{}:{port}", String::from_utf8(name).unwrap()));
                if refuse {
                    let _ = s.write_all(&[5, 4, 0, 1, 0, 0, 0, 0, 0, 0]);
                    return;
                }
                let Ok(up) = TcpStream::connect(("127.0.0.1", port)) else {
                    let _ = s.write_all(&[5, 5, 0, 1, 0, 0, 0, 0, 0, 0]);
                    return;
                };
                s.write_all(&[5, 0, 0, 1, 127, 0, 0, 1, 0, 0]).unwrap();
                let (mut a, mut b) = (s.try_clone().unwrap(), up.try_clone().unwrap());
                let (mut c, mut d) = (up, s);
                std::thread::spawn(move || {
                    let _ = std::io::copy(&mut a, &mut b);
                    let _ = b.shutdown(std::net::Shutdown::Write);
                });
                let _ = std::io::copy(&mut c, &mut d);
                let _ = d.shutdown(std::net::Shutdown::Write);
            });
        }
    });
    (Proxy::new("127.0.0.1", port), asked)
}

fn until(s: &mut Stream, mut pred: impl FnMut(&Event) -> bool) -> (Event, Vec<Event>) {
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

#[test]
fn a_direct_tls_stream_goes_through_the_proxy_by_name() {
    let r = relay::spawn(RelayConfig::echo(Mode::Direct));
    let (proxy, asked) = forwarding_proxy(false);
    let ep = Endpoint::Tcp { host: "localhost".into(), port: r.port, direct_tls: true };
    let mut cfg = Config::new("localhost", ep, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&r.cert_pem).unwrap();
    cfg.proxy = Some(proxy);
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (open, seen) = until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
    let Event::Open(link) = open else { panic!("{open:?} after {seen:?}") };
    assert!(link.encrypted && link.direct_tls, "{link:?}");
    assert_eq!(*asked.lock().unwrap(), vec![format!("localhost:{}", r.port)]);
}

#[test]
fn a_starttls_stream_upgrades_through_the_proxy() {
    let r = relay::spawn(RelayConfig::echo(Mode::StartTls));
    let (proxy, asked) = forwarding_proxy(false);
    let ep = Endpoint::Tcp { host: "localhost".into(), port: r.port, direct_tls: false };
    let mut cfg = Config::new("localhost", ep, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&r.cert_pem).unwrap();
    cfg.proxy = Some(proxy);
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (open, seen) = until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
    let Event::Open(link) = open else { panic!("{open:?} after {seen:?}") };
    assert!(link.encrypted && !link.direct_tls, "{link:?}");
    assert_eq!(asked.lock().unwrap().len(), 1);
}

#[test]
fn a_websocket_goes_through_the_proxy_too() {
    let r = relay::spawn(RelayConfig::echo(Mode::Wss));
    let (proxy, asked) = forwarding_proxy(false);
    let ep = Endpoint::WebSocket { url: format!("wss://localhost:{}/xmpp-websocket", r.port) };
    let mut cfg = Config::new("localhost", ep, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&r.cert_pem).unwrap();
    cfg.proxy = Some(proxy);
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (open, seen) = until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
    let Event::Open(link) = open else { panic!("{open:?} after {seen:?}") };
    assert_eq!(link.transport, "websocket");
    assert_eq!(*asked.lock().unwrap(), vec![format!("localhost:{}", r.port)]);
}

/// The SRV endpoint through a proxy asks neither the SRV lookup nor
/// host-meta: the proxy is asked for the domain on 5222, and when it
/// cannot reach that, the stream ends with the proxy's answer.
#[test]
fn through_a_proxy_nothing_is_looked_up_around_it() {
    let (proxy, asked) = forwarding_proxy(true);
    let lookups = Arc::new(AtomicUsize::new(0));
    let counted = lookups.clone();
    let hm = TcpListener::bind("127.0.0.1:0").unwrap();
    let hm_port = hm.local_addr().unwrap().port();
    hm.set_nonblocking(true).unwrap();
    let mut cfg = Config::new("example.invalid", Endpoint::Srv, TlsPolicy::Required);
    cfg.srv_lookup = Some(SrvLookup(Arc::new(move |_: &str| {
        counted.fetch_add(1, Ordering::SeqCst);
        Ok(Vec::new())
    })));
    cfg.discover_websocket = true;
    cfg.host_meta_at = Some(("127.0.0.1".into(), hm_port));
    cfg.proxy = Some(proxy);
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (closed, _) = until(&mut s, |e| matches!(e, Event::Closed(..)));
    let Event::Closed(code, reason) = closed else { unreachable!() };
    assert_eq!(code, ClosedCode::Resolve, "{reason}");
    assert!(reason.contains("socks5"), "{reason}");
    // The error says the server must be named (PA2 L4): the lookup that
    // would find it stays skipped.
    assert!(reason.contains("SRV records are not looked up") && reason.contains("example.invalid:5222"), "{reason}");
    assert_eq!(*asked.lock().unwrap(), vec!["example.invalid:5222".to_owned()]);
    assert_eq!(lookups.load(Ordering::SeqCst), 0, "an SRV lookup went around the proxy");
    assert!(hm.accept().is_err(), "host-meta was fetched around the proxy");
}

/// XEP-0495 on (the default since 1.3.0) changes nothing through a proxy:
/// an SRV set that would be raced is never asked for, nothing is resolved
/// here, and the proxy is dialled once and asked for the domain by name,
/// as with it off (RFC 1928, the proxy resolves).
#[test]
fn happy_eyeballs_through_a_proxy_dials_the_proxy_once() {
    use tacky_core::stream::srv::SrvRecord;
    let (proxy, asked) = forwarding_proxy(true);
    let lookups = Arc::new(AtomicUsize::new(0));
    let counted = lookups.clone();
    let mut cfg = Config::new("example.invalid", Endpoint::Srv, TlsPolicy::Required);
    cfg.srv_lookup = Some(SrvLookup(Arc::new(move |_: &str| {
        counted.fetch_add(1, Ordering::SeqCst);
        Ok(["a.example.invalid", "b.example.invalid"]
            .iter()
            .map(|t| SrvRecord { priority: 0, weight: 0, port: 5222, target: (*t).into(), direct_tls: false })
            .collect())
    })));
    cfg.happy_eyeballs = true;
    cfg.proxy = Some(proxy);
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (closed, _) = until(&mut s, |e| matches!(e, Event::Closed(..)));
    let Event::Closed(code, reason) = closed else { unreachable!() };
    assert_eq!(code, ClosedCode::Resolve, "{reason}");
    assert_eq!(*asked.lock().unwrap(), vec!["example.invalid:5222".to_owned()]);
    assert_eq!(lookups.load(Ordering::SeqCst), 0, "an SRV lookup went around the proxy");
}

#[test]
fn a_dead_proxy_fails_the_dial_and_nothing_is_dialled_directly() {
    let r = relay::spawn(RelayConfig::echo(Mode::Direct));
    let ep = Endpoint::Tcp { host: "127.0.0.1".into(), port: r.port, direct_tls: true };
    let mut cfg = Config::new("localhost", ep, TlsPolicy::Required);
    cfg.trust = TlsTrust::from_pem(&r.cert_pem).unwrap();
    cfg.proxy = Some(Proxy::new("127.0.0.1", closed_port()));
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let (closed, seen) = until(&mut s, |e| matches!(e, Event::Open(_) | Event::Closed(..)));
    let Event::Closed(code, reason) = closed else { panic!("opened around a dead proxy: {seen:?}") };
    assert_eq!(code, ClosedCode::Refused, "{reason}");
    assert!(reason.contains("socks5"), "{reason}");
    // A named server through a proxy needs no hint about SRV.
    assert!(!reason.contains("SRV"), "{reason}");
}
