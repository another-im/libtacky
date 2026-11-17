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

#[allow(dead_code)]
mod stream_support;

#[path = "../examples/stream_relay.rs"]
#[allow(dead_code)]
mod relay;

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

/// One address that fails at once with an error other than a refusal
/// (a multicast group takes no TCP connection) and one that refuses: the
/// walk is not "every address refused" and says the plain I/O failure.
#[test]
fn a_walk_whose_failures_are_not_all_refusals_is_not_refused() {
    use tacky_core::stream::transport::dial_addresses;
    let refused = {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        l.local_addr().unwrap().port()
    };
    let unreachable: std::net::SocketAddr = "224.0.0.1:9".parse().unwrap();
    let step = std::time::Duration::from_secs(3);
    let e = dial_addresses("example.test", 9, &[unreachable], step, &|| false, &|_| ()).unwrap_err();
    assert!(matches!(&e, Error::Io(k, _) if *k != Kind::Refused && *k != Kind::TimedOut), "{e:?}");
    let both = [unreachable, format!("127.0.0.1:{refused}").parse().unwrap()];
    let e = dial_addresses("example.test", refused, &both, step, &|| false, &|_| ()).unwrap_err();
    assert!(matches!(&e, Error::Io(Kind::Io, _)), "{e:?}");
}

#[test]
fn fresh_rejections_keep_the_roots_and_overrides_but_not_the_slot() {
    let mut t = TlsTrust::native();
    assert!(t.is_native_only());
    t.extra_roots.push(vec![1, 2, 3]);
    t.overrides.push(tacky_core::stream::certtrust::CertOverride { host: "h".into(), sha256: None, ignore_until: Some(1), ignore_sha256: None });
    let f = t.with_fresh_rejections();
    assert!(!f.is_native_only());
    assert_eq!((f.extra_roots, f.overrides.len()), (t.extra_roots.clone(), 1));
    assert!(f.rejected.take().is_none());
}

#[test]
fn host_meta_for_a_domain_that_does_not_resolve_is_a_resolve_error() {
    let e = tacky_core::stream::transport::discover_websocket("no-such-host.invalid", &TlsTrust::native(), &|_| ()).unwrap_err();
    assert!(matches!(&e, Error::Io(Kind::Resolve | Kind::TimedOut, _)), "{e:?}");
}

/// The host-meta fetch asks `stop` before its handshake and between reads:
/// a stop raised once the socket is up, or once the request is out, ends it
/// as given up.
#[test]
fn a_host_meta_fetch_stopped_before_or_during_the_exchange_is_given_up() {
    use std::cell::Cell;
    use std::time::Duration;
    use tacky_core::stream::transport::discover_websocket_bounded;
    let r = relay::spawn(relay::RelayConfig::echo(relay::Mode::Direct));
    let trust = TlsTrust::from_pem(&r.cert_pem).unwrap();
    // asked: how many times stop() was asked since the socket was handed over;
    // the stop is raised from the `at`th question on.
    for at in [1u32, 2] {
        let asked = Cell::new(None::<u32>);
        let stop = || match asked.get() {
            None => false,
            Some(n) => {
                asked.set(Some(n + 1));
                n + 1 >= at
            }
        };
        let e = discover_websocket_bounded("127.0.0.1", r.port, "localhost", &trust, Duration::from_secs(5), &stop, &|_| asked.set(Some(0)), &|_| ())
            .unwrap_err();
        assert!(e.to_string().contains("given up"), "{at}: {e}");
        assert_eq!(asked.get(), Some(at), "{e}");
    }
}

/// XEP-0495 over one SRV priority group: the targets are resolved
/// together and raced, so a first target that swallows the SYN does not
/// hold the group for the step before the one that answers; the
/// winner's index names its target.
#[test]
fn happy_eyeballs_races_the_targets_of_a_group() {
    use std::time::{Duration, Instant};
    use tacky_core::stream::transport::race_group;
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    // A first target whose connect hangs (TEST-NET-1 where the kernel
    // keeps no stalled queue, which a network may refuse at once instead).
    let stall = stream_support::stalled_port();
    let first = match &stall {
        Some((_, _, p)) => Candidate::StartTls { host: "127.0.0.1".into(), port: *p },
        None => Candidate::StartTls { host: "192.0.2.1".into(), port: 9 },
    };
    let group = [first, Candidate::DirectTls { host: "127.0.0.1".into(), port }];
    let lines = Mutex::new(Vec::new());
    let trace = |l: String| lines.lock().unwrap().push(l);
    let t0 = Instant::now();
    let (tcp, i) = race_group(&group, Duration::from_secs(10), &|| false, &trace).unwrap();
    assert!(t0.elapsed() < Duration::from_secs(3), "{:?}", t0.elapsed());
    assert_eq!((i, tcp.peer_addr().unwrap().port()), (1, port));
    let lines = lines.lock().unwrap();
    assert!(lines.iter().any(|l| l.contains("127.0.0.1:") && l.contains("resolves to")), "{lines:?}");
    assert!(lines.iter().any(|l| l.contains("connected in") && l.contains("happy eyeballs")), "{lines:?}");
}

/// The group's failures as the walk reads them: every address refusing is
/// refused, no target resolving is a resolve failure, a WebSocket is no
/// TCP candidate, and a stop gives up.
#[test]
fn happy_eyeballs_failures_say_the_groups_kind() {
    use std::time::Duration;
    use tacky_core::stream::transport::race_group;
    let refused = |_: ()| {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        l.local_addr().unwrap().port()
    };
    let step = Duration::from_secs(3);
    let both = [starttls(refused(())), starttls(refused(()))];
    let e = race_group(&both, step, &|| false, &|_| ()).unwrap_err();
    assert!(matches!(&e, Error::Io(Kind::Refused, _)), "{e:?}");
    let bad = "x".repeat(64) + ".invalid";
    let none = [Candidate::StartTls { host: bad.clone(), port: 5222 }, Candidate::StartTls { host: bad, port: 5223 }];
    let e = race_group(&none, step, &|| false, &|_| ()).unwrap_err();
    assert!(matches!(&e, Error::Io(Kind::Resolve, _)), "{e:?}");
    let ws = [Candidate::WebSocket { url: "wss://example.test/ws".into() }];
    assert!(race_group(&ws, step, &|| false, &|_| ()).is_err());
    let e = race_group(&both, step, &|| true, &|_| ()).unwrap_err();
    assert!(e.to_string().contains("given up"), "{e}");
}

/// A group whose IPv6 target is dead (the documentation prefix,
/// 2001:db8::/32: no route, or a SYN nobody answers) still reaches its
/// IPv4 target within the attempt delay, whichever is dialled first.
#[test]
fn happy_eyeballs_tries_ipv6_first_and_still_reaches_ipv4() {
    use std::time::{Duration, Instant};
    use tacky_core::stream::transport::race_group;
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let group = [starttls(port), Candidate::StartTls { host: "2001:db8::1".into(), port: 9 }];
    let lines = Mutex::new(Vec::new());
    let trace = |l: String| lines.lock().unwrap().push(l);
    let t0 = Instant::now();
    let (tcp, i) = race_group(&group, Duration::from_secs(10), &|| false, &trace).unwrap();
    assert!(t0.elapsed() < Duration::from_secs(3), "{:?}", t0.elapsed());
    assert_eq!((i, tcp.peer_addr().unwrap().port()), (0, port));
    let lines = lines.lock().unwrap();
    assert!(lines.iter().any(|l| l.starts_with("tcp 127.0.0.1:") && l.contains("connected")), "{lines:?}");
}

/// How many of this host's sockets are still connecting (SYN_SENT) to
/// 127.0.0.1:`port`, read from /proc/net/tcp.
#[cfg(target_os = "linux")]
fn connecting_to(port: u16) -> usize {
    let peer = format!("0100007F:{port:04X}");
    std::fs::read_to_string("/proc/net/tcp")
        .unwrap()
        .lines()
        .skip(1)
        .filter(|l| {
            let f: Vec<_> = l.split_whitespace().collect();
            f.len() > 3 && f[2] == peer && f[3] == "02"
        })
        .count()
}

/// Waits up to `within` for the attempts to 127.0.0.1:`port` to be gone,
/// answering how many are left.
#[cfg(target_os = "linux")]
fn connecting_after(port: u16, within: std::time::Duration) -> usize {
    let until = std::time::Instant::now() + within;
    loop {
        let n = connecting_to(port);
        if n == 0 || std::time::Instant::now() >= until {
            return n;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
}

/// N2: the attempt that loses a race is cut once the winner is secured,
/// its socket closed then and not at its own bound (the step's ten
/// seconds here): a group's race and one host's walk alike.
#[cfg(target_os = "linux")]
#[test]
fn a_losing_attempt_is_closed_once_the_race_has_a_winner() {
    use std::time::Duration;
    use tacky_core::stream::transport::{dial_addresses, race_group};
    let Some((_l, _fill, stall)) = stream_support::stalled_port() else { return };
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let step = Duration::from_secs(10);
    let group = [starttls(stall), starttls(port)];
    let (tcp, i) = race_group(&group, step, &|| false, &|_| ()).unwrap();
    assert_eq!((i, tcp.peer_addr().unwrap().port()), (1, port));
    assert_eq!(connecting_after(stall, Duration::from_secs(1)), 0, "the losing SYN is still out");
    let addrs: Vec<std::net::SocketAddr> = vec![format!("127.0.0.1:{stall}").parse().unwrap(), format!("127.0.0.1:{port}").parse().unwrap()];
    let tcp = dial_addresses("example.test", port, &addrs, step, &|| false, &|_| ()).unwrap();
    assert_eq!(tcp.peer_addr().unwrap().port(), port);
    assert_eq!(connecting_after(stall, Duration::from_secs(1)), 0, "the losing SYN is still out");
}

/// A race given up (`stop`) cuts its attempts as a winner does.
#[cfg(target_os = "linux")]
#[test]
fn a_race_given_up_closes_its_attempts() {
    use std::time::{Duration, Instant};
    use tacky_core::stream::transport::{dial_addresses, race_group};
    let Some((_l, _fill, stall)) = stream_support::stalled_port() else { return };
    let step = Duration::from_secs(10);
    let t0 = Instant::now();
    let stop = || t0.elapsed() > Duration::from_millis(300);
    let e = race_group(&[starttls(stall)], step, &stop, &|_| ()).unwrap_err();
    assert!(e.to_string().contains("given up"), "{e}");
    assert_eq!(connecting_after(stall, Duration::from_secs(1)), 0, "the cut SYN is still out");
    let t0 = Instant::now();
    let stop = || t0.elapsed() > Duration::from_millis(300);
    let addr: std::net::SocketAddr = format!("127.0.0.1:{stall}").parse().unwrap();
    let e = dial_addresses("example.test", stall, &[addr], step, &stop, &|_| ()).unwrap_err();
    assert!(e.to_string().contains("given up"), "{e}");
    assert_eq!(connecting_after(stall, Duration::from_secs(1)), 0, "the cut SYN is still out");
}
