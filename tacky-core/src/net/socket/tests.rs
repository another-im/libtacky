//! The connect against loopback listeners: a listener answers, a closed
//! port refuses, a black hole times out, a cancel ends a lookup and an
//! attempt, literal addresses go without the resolver and `localhost`
//! through it.

use super::*;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::thread;
use std::time::Instant;

/// A port whose SYNs the kernel drops: a listener with a backlog of zero and
/// its one queue slot taken by a filler. A connect to it hangs as one to a
/// black-holed address does, with no network involved.
pub(crate) fn black_hole() -> (u16, Vec<TcpStream>) {
    use std::os::fd::AsRawFd;
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    // SAFETY: a plain libc call on the listener's own descriptor.
    assert_eq!(unsafe { libc::listen(l.as_raw_fd(), 0) }, 0);
    let addr = l.local_addr().unwrap();
    let mut fillers = Vec::new();
    for _ in 0..8 {
        match TcpStream::connect_timeout(&addr, Duration::from_millis(300)) {
            Ok(s) => fillers.push(s),
            Err(_) => break,
        }
    }
    assert!(!fillers.is_empty() && fillers.len() < 8, "no black hole on this kernel: {} fillers", fillers.len());
    // Kept alive by leaking it: dropping it would turn the hole into a reset.
    std::mem::forget(l);
    (addr.port(), fillers)
}

/// A port nothing listens on.
pub(crate) fn dead_port() -> u16 {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    l.local_addr().unwrap().port()
}

/// A name that resolves nowhere without asking any resolver: a label over 63
/// octets is refused by getaddrinfo before a query is made, so neither a
/// search domain (no-such-host.invalid.<search>) nor a slow nameserver can
/// turn the resolve failure into a timeout.
const UNRESOLVABLE: &str = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx.invalid";

const T: Duration = Duration::from_secs(5);

#[test]
fn a_listener_is_reached_and_the_socket_carries_bytes_both_ways() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let srv = thread::spawn(move || {
        let (mut s, _) = l.accept().unwrap();
        let mut b = [0u8; 4];
        s.read_exact(&mut b).unwrap();
        s.write_all(b"pong").unwrap();
        b
    });
    let (mut tcp, peer) = connect("127.0.0.1", port, T, &Control::new()).unwrap();
    assert_eq!(peer, SocketAddr::from(([127, 0, 0, 1], port)));
    tcp.write_all(b"ping").unwrap();
    let mut b = [0u8; 4];
    tcp.read_exact(&mut b).unwrap();
    assert_eq!((&b, &srv.join().unwrap()), (b"pong", b"ping"));
}

#[test]
fn a_closed_port_is_refused_in_words() {
    let f = connect("127.0.0.1", dead_port(), T, &Control::new()).unwrap_err();
    assert_eq!(f, Failure { kind: Kind::Refused, error: "connection refused".into() });
    assert_eq!(f.to_string(), "connection refused");
}

#[test]
fn a_black_hole_times_out_at_about_the_bound() {
    let (port, _fillers) = black_hole();
    let t0 = Instant::now();
    let f = connect("127.0.0.1", port, Duration::from_millis(300), &Control::new()).unwrap_err();
    assert_eq!(f.kind, Kind::Timeout);
    // Under load the kernel may give up on the SYN a moment before the
    // bound does: the same timeout in its own words.
    assert!(f.error.starts_with("no answer within") || f.error == "connection timed out", "{f:?}");
    assert!(t0.elapsed() < Duration::from_secs(1), "{:?}", t0.elapsed());
}

#[test]
fn a_cancel_ends_an_attempt_and_a_lookup_at_once() {
    let (port, _fillers) = black_hole();
    for host in ["127.0.0.1", crate::stream::transport::SLOW_RESOLVE_HOST] {
        let ctl = Control::new();
        let c2 = ctl.clone();
        let host2 = host.to_owned();
        let worker = thread::spawn(move || connect(&host2, port, Duration::from_secs(20), &c2));
        thread::sleep(Duration::from_millis(150));
        let t0 = Instant::now();
        ctl.cancel();
        let f = worker.join().unwrap().unwrap_err();
        assert_eq!(f, Failure { kind: Kind::Cancelled, error: "cancelled".into() }, "{host}");
        assert!(t0.elapsed() < Duration::from_millis(500), "{host}: {:?}", t0.elapsed());
    }
    // Cancelled before it starts: nothing is dialled.
    let ctl = Control::new();
    ctl.cancel();
    ctl.cancel();
    assert_eq!(connect("127.0.0.1", port, T, &ctl).unwrap_err().kind, Kind::Cancelled);
}

#[test]
fn a_slow_lookup_is_bounded_by_the_timeout_as_a_whole() {
    let t0 = Instant::now();
    let f = connect(crate::stream::transport::SLOW_RESOLVE_HOST, 80, Duration::from_millis(300), &Control::new()).unwrap_err();
    assert_eq!(f.kind, Kind::Timeout);
    assert!(t0.elapsed() < Duration::from_secs(1), "{:?}", t0.elapsed());
}

#[test]
fn literal_addresses_with_or_without_brackets_and_localhost_by_name() {
    let l4 = TcpListener::bind("127.0.0.1:0").unwrap();
    let p4 = l4.local_addr().unwrap().port();
    let (_, peer) = connect("127.0.0.1", p4, T, &Control::new()).unwrap();
    assert!(peer.is_ipv4());
    let (_, peer) = connect("localhost", p4, T, &Control::new()).unwrap();
    assert_eq!(peer, SocketAddr::from(([127, 0, 0, 1], p4)), "localhost reaches the IPv4 listener");
    // IPv6 where the machine has a loopback for it.
    if let Ok(l6) = TcpListener::bind("[::1]:0") {
        let p6 = l6.local_addr().unwrap().port();
        for host in ["::1", "[::1]"] {
            let (_, peer) = connect(host, p6, T, &Control::new()).unwrap();
            assert_eq!(peer.ip(), std::net::IpAddr::V6(std::net::Ipv6Addr::LOCALHOST), "{host}");
        }
    }
    assert_eq!(bare_host("[::1]"), "::1");
    assert_eq!(bare_host("::1"), "::1");
    assert_eq!(bare_host("h"), "h");
}

#[test]
fn a_name_that_does_not_resolve_is_a_resolve_failure() {
    let f = connect(UNRESOLVABLE, 80, T, &Control::new()).unwrap_err();
    assert_eq!(f.kind, Kind::Resolve, "{f:?}");
    assert!(!f.error.is_empty());
}

#[test]
fn the_kinds_have_their_words() {
    let words: Vec<&str> = [Kind::Resolve, Kind::Refused, Kind::Timeout, Kind::Io, Kind::Cancelled].iter().map(|k| k.word()).collect();
    assert_eq!(words, ["resolve", "refused", "timeout", "io", "cancelled"]);
    assert_eq!(plain("No such file or directory (os error 2)"), "no such file or directory");
    assert_eq!(plain(""), "");
}

#[test]
fn a_dead_proxy_is_named_in_the_failure_not_taken_for_the_server() {
    let port = dead_port();
    let proxy = Proxy::new("127.0.0.1", port);
    let f = connect_via("example.org", 443, Some(&proxy), T, &Control::new()).unwrap_err();
    assert_eq!(f.kind, Kind::Refused);
    assert_eq!(f.error, format!("socks5 127.0.0.1:{port}: connection refused"));
}

/// A peer's address is judged after it resolves: every spelling of the
/// loopback or the unspecified address, a name for it included, is
/// refused as `resolve` and no connect reaches the listener.
#[test]
fn connect_remote_dials_no_spelling_of_this_device() {
    let l4 = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l4.local_addr().unwrap().port();
    l4.set_nonblocking(true).unwrap();
    let l6 = TcpListener::bind(("::1", port)).ok();
    for host in [
        "127.0.0.1",
        "127.1.2.3",
        "0",
        "0.0.0.0",
        "2130706433",
        "0x7f.1",
        "0x7f000001",
        "::1",
        "[::1]",
        "0:0:0:0:0:0:0:1",
        "0::1",
        "::",
        "::ffff:7f00:1",
        "::ffff:127.0.0.1",
        "::127.0.0.1",
        "localhost",
    ] {
        let f = connect_remote(host, port, T, &Control::new()).unwrap_err();
        assert_eq!(f.kind, Kind::Resolve, "{host}: {f:?}");
    }
    assert_eq!(l4.accept().map_err(|e| e.kind()).unwrap_err(), std::io::ErrorKind::WouldBlock);
    if let Some(l6) = l6 {
        l6.set_nonblocking(true).unwrap();
        assert_eq!(l6.accept().map_err(|e| e.kind()).unwrap_err(), std::io::ErrorKind::WouldBlock);
    }
    // The ordinary connect still reaches it.
    assert!(connect("127.0.0.1", port, T, &Control::new()).is_ok());
}

#[test]
fn this_device_is_the_loopback_and_the_unspecified_address_only() {
    use crate::stream::transport::is_this_device;
    for a in ["127.0.0.1", "127.255.0.9", "0.0.0.0", "0.1.2.3", "::1", "::", "::ffff:127.0.0.1", "::ffff:0.0.0.0", "::127.0.0.1"] {
        assert!(is_this_device(a.parse().unwrap()), "{a}");
    }
    for a in ["192.0.2.1", "10.0.0.1", "169.254.1.1", "2001:db8::1", "fe80::1", "::ffff:192.0.2.1", "::2:1"] {
        assert!(!is_this_device(a.parse().unwrap()), "{a}");
    }
}

/// A fetch nobody asked for dials only the public internet: the loopback,
/// a private, link-local or unique-local address, spelt any way, is
/// refused as `resolve` and no connect reaches the listener.
#[test]
fn connect_public_dials_no_private_address() {
    let l4 = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l4.local_addr().unwrap().port();
    l4.set_nonblocking(true).unwrap();
    for host in ["127.0.0.1", "0x7f000001", "::ffff:127.0.0.1", "localhost", "10.0.0.1", "192.168.1.1", "172.16.0.1", "169.254.169.254", "100.64.0.1", "fe80::1", "fd00::1", "::ffff:192.168.0.1", "64:ff9b::a00:1"] {
        let f = connect_public(host, port, T, &Control::new()).unwrap_err();
        assert_eq!(f.kind, Kind::Resolve, "{host}: {f:?}");
    }
    assert_eq!(l4.accept().map_err(|e| e.kind()).unwrap_err(), std::io::ErrorKind::WouldBlock);
}

#[test]
fn public_is_none_of_the_local_or_private_ranges() {
    use crate::stream::transport::is_public;
    for a in [
        "127.0.0.1", "0.0.0.0", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.0.1", "100.64.0.1", "100.127.255.255",
        "169.254.169.254", "224.0.0.1", "255.255.255.255", "240.0.0.1", "::1", "::", "fe80::1", "febf::1", "fc00::1", "fdff::1",
        "ff02::1", "::ffff:10.0.0.1", "::ffff:127.0.0.1", "::127.0.0.1", "64:ff9b::c0a8:1",
        // The IANA special-purpose blocks (audit L2, 2026-10-27).
        "192.0.0.8", "192.0.2.1", "198.18.0.1", "198.19.255.255", "198.51.100.7", "203.0.113.9", "192.88.99.1",
        "fec0::1", "64:ff9b:1::a00:1", "2002:c0a8:0101::1", "2002:7f00:1::1", "2001::1", "2001:0:4136:e378::1",
        "2001:db8::1", "100::1",
    ] {
        assert!(!is_public(a.parse().unwrap()), "{a}");
    }
    for a in [
        "8.8.8.8", "172.32.0.1", "100.128.0.1", "198.20.0.1", "2a00:1450::1", "::ffff:8.8.8.8", "64:ff9b::808:808",
        "2002:808:808::1", "2001:4860::8888", "64:ff9b:2::1",
    ] {
        assert!(is_public(a.parse().unwrap()), "{a}");
    }
}
