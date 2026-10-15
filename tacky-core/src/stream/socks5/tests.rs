//! The handshake against a SOCKS5 proxy played on loopback: what it is
//! told, how its answers become the dial's failures, and that the target's
//! name goes to it rather than to the resolver.

use super::*;
use std::net::TcpListener;
use std::sync::mpsc;
use std::thread;

const T: Duration = Duration::from_secs(5);

/// What the proxy saw: the methods offered, the login, the request.
#[derive(Debug, Default, PartialEq, Eq)]
struct Seen {
    methods: Vec<u8>,
    login: Option<(String, String)>,
    atyp: u8,
    host: String,
    port: u16,
}

/// How the proxy answers.
#[derive(Clone, Copy)]
struct Script {
    /// The method it picks.
    method: u8,
    /// RFC 1929's status, when it asks for a login.
    auth_status: u8,
    /// The version byte of that reply.
    auth_version: u8,
    /// The CONNECT reply's code.
    reply: u8,
    /// The bound address type of a successful reply.
    bound: u8,
    /// Silent after the greeting.
    hang: bool,
}

impl Default for Script {
    fn default() -> Self {
        Self { method: METHOD_NONE, auth_status: 0, auth_version: AUTH_VERSION, reply: 0, bound: ATYP_V4, hang: false }
    }
}

/// A proxy that answers one connection as `script` says and then, on
/// success, echoes what the tunnel carries with a "target:" prefix.
fn proxy(script: Script) -> (Proxy, mpsc::Receiver<Seen>) {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let (tx, rx) = mpsc::channel();
    thread::spawn(move || {
        let (mut s, _) = l.accept().unwrap();
        let mut seen = Seen::default();
        let mut head = [0u8; 2];
        s.read_exact(&mut head).unwrap();
        assert_eq!(head[0], VERSION);
        seen.methods = vec![0; usize::from(head[1])];
        s.read_exact(&mut seen.methods).unwrap();
        s.write_all(&[VERSION, script.method]).unwrap();
        if script.hang {
            let _ = tx.send(seen);
            thread::sleep(Duration::from_secs(10));
            return;
        }
        if script.method == METHOD_REFUSED {
            let _ = tx.send(seen);
            return;
        }
        if script.method == METHOD_PASSWORD {
            let mut v = [0u8; 2];
            s.read_exact(&mut v).unwrap();
            let mut user = vec![0; usize::from(v[1])];
            s.read_exact(&mut user).unwrap();
            let mut plen = [0u8; 1];
            s.read_exact(&mut plen).unwrap();
            let mut pass = vec![0; usize::from(plen[0])];
            s.read_exact(&mut pass).unwrap();
            seen.login = Some((String::from_utf8(user).unwrap(), String::from_utf8(pass).unwrap()));
            s.write_all(&[script.auth_version, script.auth_status]).unwrap();
            if script.auth_status != 0 || ![AUTH_VERSION, VERSION].contains(&script.auth_version) {
                let _ = tx.send(seen);
                return;
            }
        }
        let mut req = [0u8; 4];
        s.read_exact(&mut req).unwrap();
        assert_eq!(&req[..3], &[VERSION, CMD_CONNECT, 0]);
        seen.atyp = req[3];
        seen.host = match req[3] {
            ATYP_V4 => {
                let mut a = [0u8; 4];
                s.read_exact(&mut a).unwrap();
                std::net::Ipv4Addr::from(a).to_string()
            }
            ATYP_V6 => {
                let mut a = [0u8; 16];
                s.read_exact(&mut a).unwrap();
                std::net::Ipv6Addr::from(a).to_string()
            }
            _ => {
                let mut len = [0u8; 1];
                s.read_exact(&mut len).unwrap();
                let mut name = vec![0; usize::from(len[0])];
                s.read_exact(&mut name).unwrap();
                String::from_utf8(name).unwrap()
            }
        };
        let mut p = [0u8; 2];
        s.read_exact(&mut p).unwrap();
        seen.port = u16::from_be_bytes(p);
        let mut reply = vec![VERSION, script.reply, 0, script.bound];
        match script.bound {
            ATYP_V6 => reply.extend_from_slice(&[0; 16]),
            ATYP_NAME => {
                reply.push(9);
                reply.extend_from_slice(b"bound.tor");
            }
            _ => reply.extend_from_slice(&[10, 0, 0, 1]),
        }
        reply.extend_from_slice(&[0x13, 0x88]);
        s.write_all(&reply).unwrap();
        let _ = tx.send(seen);
        if script.reply == 0 {
            let mut b = [0u8; 4];
            if s.read_exact(&mut b).is_ok() {
                let mut out = b"target:".to_vec();
                out.extend_from_slice(&b);
                let _ = s.write_all(&out);
            }
        }
    });
    (Proxy::new("127.0.0.1", port), rx)
}

fn dial(host: &str, port: u16, step: Duration) -> Result<TcpStream, Error> {
    super::super::transport::dial_via(host, port, None, step, &|| false, &|_| {})
}

fn go(p: &Proxy, host: &str, port: u16) -> Result<TcpStream, Error> {
    connect(p, host, port, T, &|| false, &|_| {}, &dial)
}

#[test]
fn a_name_goes_to_the_proxy_unresolved_and_the_tunnel_carries_bytes() {
    let (p, seen) = proxy(Script::default());
    // .invalid resolves nowhere (RFC 2606): only the proxy can have reached it.
    let mut tcp = go(&p, "xmpp.example.invalid", 5222).unwrap();
    tcp.write_all(b"ping").unwrap();
    let mut b = [0u8; 11];
    tcp.read_exact(&mut b).unwrap();
    assert_eq!(&b, b"target:ping");
    let seen = seen.recv().unwrap();
    assert_eq!((seen.atyp, seen.host.as_str(), seen.port), (ATYP_NAME, "xmpp.example.invalid", 5222));
    assert_eq!(seen.methods, vec![METHOD_NONE], "no login offered without one");
}

#[test]
fn literal_addresses_go_as_addresses_of_their_family() {
    for (host, atyp) in [("192.0.2.7", ATYP_V4), ("2001:db8::7", ATYP_V6)] {
        let (p, seen) = proxy(Script::default());
        go(&p, host, 443).unwrap();
        let seen = seen.recv().unwrap();
        assert_eq!((seen.atyp, seen.host.as_str(), seen.port), (atyp, host, 443));
    }
}

#[test]
fn a_login_is_offered_and_sent_when_the_proxy_asks_for_it() {
    let (mut p, seen) = proxy(Script { method: METHOD_PASSWORD, ..Script::default() });
    p.username = "circuit-a".into();
    p.password = "s3cret".into();
    go(&p, "example.org", 5222).unwrap();
    let seen = seen.recv().unwrap();
    assert_eq!(seen.methods, vec![METHOD_NONE, METHOD_PASSWORD]);
    assert_eq!(seen.login, Some(("circuit-a".into(), "s3cret".into())));
}

#[test]
fn a_refused_login_is_a_refusal() {
    let (mut p, _seen) = proxy(Script { method: METHOD_PASSWORD, auth_status: 1, ..Script::default() });
    p.username = "u".into();
    p.password = "wrong".into();
    let e = go(&p, "example.org", 5222).unwrap_err();
    assert_eq!(e.kind(), Kind::Refused);
    assert!(e.to_string().contains("refused the username and password"), "{e}");
}

#[test]
fn a_login_reply_of_another_version_is_no_answer() {
    let (mut p, _seen) = proxy(Script { method: METHOD_PASSWORD, auth_version: 9, ..Script::default() });
    p.username = "u".into();
    p.password = "pw".into();
    let e = go(&p, "example.org", 5222).unwrap_err();
    assert_eq!(e.kind(), Kind::Io);
    assert!(e.to_string().contains("not a SOCKS5 login reply (version 9)"), "{e}");
}

#[test]
fn a_login_reply_versioned_as_socks5_is_read_as_curl_reads_it() {
    let (mut p, seen) = proxy(Script { method: METHOD_PASSWORD, auth_version: VERSION, ..Script::default() });
    p.username = "u".into();
    p.password = "pw".into();
    go(&p, "example.org", 5222).unwrap();
    assert_eq!(seen.recv().unwrap().login, Some(("u".into(), "pw".into())));
}

#[test]
fn a_proxy_that_wants_a_login_we_do_not_have_is_a_refusal() {
    let (p, _seen) = proxy(Script { method: METHOD_PASSWORD, ..Script::default() });
    let e = go(&p, "example.org", 5222).unwrap_err();
    assert_eq!(e.kind(), Kind::Refused);
}

#[test]
fn a_proxy_that_accepts_no_method_is_a_refusal() {
    let (p, _seen) = proxy(Script { method: METHOD_REFUSED, ..Script::default() });
    let e = go(&p, "example.org", 5222).unwrap_err();
    assert_eq!(e.kind(), Kind::Refused);
}

#[test]
fn the_reply_codes_become_the_dials_kinds() {
    for (code, kind) in [(1, Kind::Io), (2, Kind::Refused), (4, Kind::Resolve), (5, Kind::Refused), (6, Kind::TimedOut)] {
        let (p, _seen) = proxy(Script { reply: code, ..Script::default() });
        let e = go(&p, "example.org", 5222).unwrap_err();
        assert_eq!(e.kind(), kind, "reply {code}: {e}");
        assert!(e.to_string().contains("example.org:5222"), "{e}");
    }
}

#[test]
fn a_reply_bound_to_a_name_or_an_ipv6_address_is_read_past() {
    for bound in [ATYP_NAME, ATYP_V6] {
        let (p, _seen) = proxy(Script { bound, ..Script::default() });
        let mut tcp = go(&p, "example.org", 5222).unwrap();
        tcp.write_all(b"ping").unwrap();
        let mut b = [0u8; 11];
        tcp.read_exact(&mut b).unwrap();
        assert_eq!(&b, b"target:ping", "bound type {bound}");
    }
}

#[test]
fn a_proxy_that_stops_answering_times_out_within_the_step() {
    let (p, _seen) = proxy(Script { hang: true, ..Script::default() });
    let t0 = Instant::now();
    let e = connect(&p, "example.org", 5222, Duration::from_millis(400), &|| false, &|_| {}, &dial).unwrap_err();
    assert_eq!(e.kind(), Kind::TimedOut, "{e}");
    assert!(t0.elapsed() < Duration::from_secs(3), "took {:?}", t0.elapsed());
}

#[test]
fn a_stop_ends_the_handshake() {
    let (p, _seen) = proxy(Script { hang: true, ..Script::default() });
    let stopped = std::sync::atomic::AtomicBool::new(false);
    let t0 = Instant::now();
    let r = thread::scope(|sc| {
        sc.spawn(|| {
            thread::sleep(Duration::from_millis(200));
            stopped.store(true, std::sync::atomic::Ordering::SeqCst);
        });
        connect(&p, "example.org", 5222, T, &|| stopped.load(std::sync::atomic::Ordering::SeqCst), &|_| {}, &dial)
    });
    let e = r.unwrap_err();
    assert!(e.to_string().contains("given up"), "{e}");
    assert!(t0.elapsed() < Duration::from_secs(2), "took {:?}", t0.elapsed());
}

#[test]
fn an_unreachable_proxy_is_named_in_the_failure() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    drop(l);
    let e = go(&Proxy::new("127.0.0.1", port), "example.org", 5222).unwrap_err();
    assert_eq!(e.kind(), Kind::Refused);
    assert!(e.to_string().contains(&format!("socks5 127.0.0.1:{port}")), "{e}");
}

#[test]
fn the_login_is_never_in_the_debug_form() {
    let mut p = Proxy::new("127.0.0.1", 9050);
    p.username = "user-x".into();
    p.password = "hunter2".into();
    let s = format!("{p:?} {p}");
    assert!(!s.contains("user-x") && !s.contains("hunter2"), "{s}");
}
