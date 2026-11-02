//! Through the C surface, as a binding calls it: a connect started, its
//! wake on the connect's thread, its DONE polled into the event struct and
//! the socket taken over by its descriptor.

use super::*;
use crate::net::socket::tests::{black_hole, dead_port};
use std::ffi::CStr;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::os::fd::FromRawFd;
use std::ptr;
use std::sync::Condvar;
use std::thread::{self, ThreadId};
use std::time::Instant;

struct Flag {
    count: Mutex<u64>,
    cv: Condvar,
    threads: Mutex<Vec<ThreadId>>,
}

fn flag() -> &'static Flag {
    Box::leak(Box::new(Flag { count: Mutex::new(0), cv: Condvar::new(), threads: Mutex::new(Vec::new()) }))
}

unsafe extern "C" fn wake(ud: *mut c_void) {
    // SAFETY: `ud` is the leaked `Flag` the test handed over.
    let f = unsafe { &*(ud as *const Flag) };
    f.threads.lock().unwrap().push(thread::current().id());
    *f.count.lock().unwrap() += 1;
    f.cv.notify_all();
}

/// A name that resolves nowhere without asking any resolver: a label over 63
/// octets is refused by getaddrinfo before a query is made, so neither a
/// search domain (no-such-host.invalid.<search>) nor a slow nameserver can
/// turn the resolve failure into a timeout.
const UNRESOLVABLE: &str = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx.invalid";

fn start(f: &'static Flag, host: &str, port: u16, timeout_ms: u32) -> *mut tacky_net_socket_t {
    let h = unsafe { tacky_net_socket_new(tacky_str_t::of(host), port, timeout_ms, Some(wake), (f as *const Flag).cast_mut().cast()) };
    assert!(!h.is_null(), "{}", last_error());
    h
}

fn last_error() -> String {
    unsafe { CStr::from_ptr(tacky_net_last_error()) }.to_string_lossy().into_owned()
}

fn read(t: tacky_str_t) -> String {
    if t.len == 0 {
        return String::new();
    }
    // SAFETY: an event's string, read before the next poll.
    String::from_utf8(unsafe { std::slice::from_raw_parts(t.p.cast::<u8>(), t.len) }.to_vec()).unwrap()
}

/// DONE, copied out.
#[derive(Debug, PartialEq)]
struct Done {
    ok: c_int,
    fd: i64,
    peer: String,
    port: u16,
    kind: c_int,
    error: String,
}

fn poll(h: *mut tacky_net_socket_t) -> Option<Done> {
    let mut ev = tacky_net_socket_event_t::NONE;
    assert_eq!(unsafe { tacky_net_socket_poll(h, &mut ev) }, TACKY_NET_OK);
    (ev.done == 1).then(|| Done { ok: ev.ok, fd: ev.fd, peer: read(ev.peer), port: ev.port, kind: ev.kind, error: read(ev.error) })
}

/// Wait for the wake, as a host's loop would.
fn woken(f: &Flag, timeout: Duration) {
    let deadline = Instant::now() + timeout;
    let mut g = f.count.lock().unwrap();
    while *g == 0 {
        let left = deadline.saturating_duration_since(Instant::now());
        assert!(!left.is_zero(), "no wake within {timeout:?}");
        g = f.cv.wait_timeout(g, left).unwrap().0;
    }
}

fn done(h: *mut tacky_net_socket_t, f: &Flag) -> Done {
    woken(f, Duration::from_secs(5));
    poll(h).expect("DONE after the wake")
}

#[test]
fn a_listener_is_reached_and_the_descriptor_is_the_hosts_non_blocking() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let f = flag();
    let h = start(f, "127.0.0.1", port, 0);
    let d = done(h, f);
    assert_eq!((d.ok, d.peer.as_str(), d.port, d.kind, d.error.as_str()), (1, "127.0.0.1", port, TACKY_NET_K_NONE, ""));
    assert!(d.fd >= 0);
    let me = thread::current().id();
    assert!(f.threads.lock().unwrap().iter().all(|t| *t != me), "the wake never runs on the host's thread");
    assert_eq!(*f.count.lock().unwrap(), 1, "one wake for the one event");
    // After DONE: nothing more, ever.
    assert!(poll(h).is_none());
    // The descriptor outlives the handle: it is the host's.
    unsafe { tacky_net_socket_destroy(h) };
    let fd = d.fd as i32;
    // SAFETY: plain fcntl on the descriptor the event handed over.
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
    assert!(flags & libc::O_NONBLOCK != 0, "non-blocking");
    // SAFETY: the descriptor is ours to own from here.
    let mut tcp = unsafe { TcpStream::from_raw_fd(fd) };
    tcp.set_nonblocking(false).unwrap();
    let (mut s, _) = l.accept().unwrap();
    tcp.write_all(b"ping").unwrap();
    let mut b = [0u8; 4];
    s.read_exact(&mut b).unwrap();
    assert_eq!(&b, b"ping");
}

#[test]
fn a_refused_port_a_black_hole_and_a_name_nobody_has_are_their_kinds() {
    let f = flag();
    let h = start(f, "127.0.0.1", dead_port(), 0);
    let d = done(h, f);
    assert_eq!(d, Done { ok: 0, fd: -1, peer: String::new(), port: 0, kind: TACKY_NET_K_REFUSED, error: "connection refused".into() });
    unsafe { tacky_net_socket_destroy(h) };

    let (port, _fillers) = black_hole();
    let f = flag();
    let t0 = Instant::now();
    let h = start(f, "127.0.0.1", port, 300);
    let d = done(h, f);
    assert_eq!((d.ok, d.fd, d.kind), (0, -1, TACKY_NET_K_TIMEOUT));
    // Under load the kernel may give up on the SYN a moment before the
    // bound does: the same timeout in its own words.
    assert!(d.error.starts_with("no answer within") || d.error == "connection timed out", "{d:?}");
    assert!(t0.elapsed() < Duration::from_secs(1), "{:?}", t0.elapsed());
    unsafe { tacky_net_socket_destroy(h) };

    let f = flag();
    let h = start(f, UNRESOLVABLE, 80, 0);
    assert_eq!(done(h, f).kind, TACKY_NET_K_RESOLVE);
    unsafe { tacky_net_socket_destroy(h) };
}

#[test]
fn a_cancel_mid_connect_and_mid_lookup_is_done_cancelled_at_once() {
    let (port, _fillers) = black_hole();
    for host in ["127.0.0.1", crate::stream::transport::SLOW_RESOLVE_HOST] {
        let f = flag();
        let h = start(f, host, port, 20_000);
        thread::sleep(Duration::from_millis(150));
        assert!(poll(h).is_none(), "{host}: nothing before the end");
        let t0 = Instant::now();
        assert_eq!(unsafe { tacky_net_socket_cancel(h) }, TACKY_NET_OK);
        let d = done(h, f);
        assert_eq!((d.ok, d.fd, d.kind, d.error.as_str()), (0, -1, TACKY_NET_K_CANCELLED, "cancelled"), "{host}");
        assert!(t0.elapsed() < Duration::from_millis(500), "{host}: {:?}", t0.elapsed());
        // After DONE a cancel is nothing.
        assert_eq!(unsafe { tacky_net_socket_cancel(h) }, TACKY_NET_OK);
        assert!(poll(h).is_none());
        unsafe { tacky_net_socket_destroy(h) };
    }
}

#[test]
fn a_cancel_after_the_connect_and_before_the_poll_closes_the_socket() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let f = flag();
    let h = start(f, "127.0.0.1", port, 0);
    woken(f, Duration::from_secs(5));
    assert_eq!(unsafe { tacky_net_socket_cancel(h) }, TACKY_NET_OK);
    let d = poll(h).unwrap();
    assert_eq!((d.ok, d.fd, d.kind), (0, -1, TACKY_NET_K_CANCELLED));
    let (mut s, _) = l.accept().unwrap();
    s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    let mut b = [0u8; 1];
    assert_eq!(s.read(&mut b).unwrap(), 0, "the connected socket was closed");
    unsafe { tacky_net_socket_destroy(h) };
}

#[test]
fn literal_ipv4_and_ipv6_with_or_without_brackets_and_localhost_by_name() {
    let l4 = TcpListener::bind("127.0.0.1:0").unwrap();
    let p4 = l4.local_addr().unwrap().port();
    let mut cases = vec![("127.0.0.1", p4, "127.0.0.1"), ("localhost", p4, "127.0.0.1")];
    let l6 = TcpListener::bind("[::1]:0").ok();
    if let Some(l6) = &l6 {
        let p6 = l6.local_addr().unwrap().port();
        cases.push(("::1", p6, "::1"));
        cases.push(("[::1]", p6, "::1"));
    }
    for (host, port, peer) in cases {
        let f = flag();
        let h = start(f, host, port, 0);
        let d = done(h, f);
        assert_eq!((d.ok, d.peer.as_str(), d.port), (1, peer, port), "{host}");
        // SAFETY: the descriptor the event handed over, closed by the drop.
        drop(unsafe { TcpStream::from_raw_fd(d.fd as i32) });
        unsafe { tacky_net_socket_destroy(h) };
    }
}

#[test]
fn destroy_before_the_poll_closes_the_socket_and_no_wake_follows() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let f = flag();
    let h = start(f, "127.0.0.1", port, 0);
    woken(f, Duration::from_secs(5));
    unsafe { tacky_net_socket_destroy(h) };
    let (mut s, _) = l.accept().unwrap();
    s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    let mut b = [0u8; 1];
    assert_eq!(s.read(&mut b).unwrap(), 0, "the unpolled socket was closed");

    // Destroyed mid-connect: at once, and the wake never runs after.
    let (port, _fillers) = black_hole();
    let f = flag();
    let h = start(f, "127.0.0.1", port, 20_000);
    thread::sleep(Duration::from_millis(100));
    let t0 = Instant::now();
    unsafe { tacky_net_socket_destroy(h) };
    assert!(t0.elapsed() < Duration::from_millis(100), "{:?}", t0.elapsed());
    thread::sleep(Duration::from_millis(300));
    assert_eq!(*f.count.lock().unwrap(), 0, "a wake after destroy");
}

#[test]
fn a_bad_argument_is_refused_with_its_reason_and_nulls_are_nothing() {
    let new = |host: tacky_str_t, port: u16| unsafe { tacky_net_socket_new(host, port, 0, None, ptr::null_mut()) };
    assert!(new(tacky_str_t::EMPTY, 80).is_null());
    assert_eq!(last_error(), "connect: no host");
    assert!(new(tacky_str_t::of("[]"), 80).is_null());
    assert!(new(tacky_str_t::of("h"), 0).is_null());
    assert_eq!(last_error(), "connect: port 0");
    let bad = [0xffu8];
    assert!(new(tacky_str_t { p: bad.as_ptr().cast(), len: 1 }, 80).is_null());
    assert!(last_error().contains("not UTF-8"), "{}", last_error());
    let mut ev = tacky_net_socket_event_t::NONE;
    unsafe {
        assert_eq!(tacky_net_socket_poll(ptr::null_mut(), &mut ev), TACKY_NET_E_ARG);
        assert_eq!(tacky_net_socket_cancel(ptr::null_mut()), TACKY_NET_E_ARG);
        tacky_net_socket_release(ptr::null_mut());
        tacky_net_socket_destroy(ptr::null_mut());
    }
    // A host that polls on its own schedule: no wake, DONE all the same.
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let h = new(tacky_str_t::of("127.0.0.1"), l.local_addr().unwrap().port());
    assert!(!h.is_null());
    assert_eq!(unsafe { tacky_net_socket_poll(h, ptr::null_mut()) }, TACKY_NET_E_ARG);
    let deadline = Instant::now() + Duration::from_secs(5);
    let d = loop {
        if let Some(d) = poll(h) {
            break d;
        }
        assert!(Instant::now() < deadline);
        thread::sleep(Duration::from_millis(5));
    };
    assert_eq!(d.ok, 1);
    unsafe { tacky_net_socket_release(h) };
    // SAFETY: the descriptor the event handed over, closed by the drop.
    drop(unsafe { TcpStream::from_raw_fd(d.fd as i32) });
    unsafe { tacky_net_socket_destroy(h) };
}

/// The event as a C compiler lays tacky_ffi.h's declaration out on LP64.
#[test]
#[cfg(target_pointer_width = "64")]
fn the_layout_is_the_headers() {
    use std::mem::{offset_of, size_of};
    // done, ok; fd; peer; port (padded to the next int); kind; error.
    assert_eq!(offset_of!(tacky_net_socket_event_t, fd), 8);
    assert_eq!(offset_of!(tacky_net_socket_event_t, peer), 16);
    assert_eq!(offset_of!(tacky_net_socket_event_t, port), 32);
    assert_eq!(offset_of!(tacky_net_socket_event_t, kind), 36);
    assert_eq!((size_of::<tacky_net_socket_event_t>(), offset_of!(tacky_net_socket_event_t, error)), (56, 40));
}

#[test]
fn the_generated_header_declares_the_net_surface() {
    let header = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/include/tacky_ffi.h")).unwrap();
    for line in [
        "typedef struct tacky_net_socket_t tacky_net_socket_t;",
        "} tacky_net_socket_event_t;",
        "int tacky_net_socket_poll(tacky_net_socket_t *h, tacky_net_socket_event_t *ev);",
        "int tacky_net_socket_cancel(tacky_net_socket_t *h);",
        "void tacky_net_socket_release(tacky_net_socket_t *h);",
        "void tacky_net_socket_destroy(tacky_net_socket_t *h);",
        "const char *tacky_net_last_error(void);",
    ] {
        assert!(header.contains(line), "missing from the header: {line}");
    }
    assert!(header.contains("tacky_net_socket_t *tacky_net_socket_new(tacky_str_t host,"), "tacky_net_socket_new");
    assert!(header.contains("tacky_net_socket_t *tacky_net_socket_new_remote(tacky_str_t host,"), "tacky_net_socket_new_remote");
    for (name, value) in [
        ("TACKY_NET_OK", TACKY_NET_OK),
        ("TACKY_NET_E_ARG", TACKY_NET_E_ARG),
        ("TACKY_NET_E_STATE", TACKY_NET_E_STATE),
        ("TACKY_NET_E_IO", TACKY_NET_E_IO),
        ("TACKY_NET_E_PANIC", TACKY_NET_E_PANIC),
        ("TACKY_NET_K_NONE", TACKY_NET_K_NONE),
        ("TACKY_NET_K_RESOLVE", TACKY_NET_K_RESOLVE),
        ("TACKY_NET_K_REFUSED", TACKY_NET_K_REFUSED),
        ("TACKY_NET_K_TIMEOUT", TACKY_NET_K_TIMEOUT),
        ("TACKY_NET_K_IO", TACKY_NET_K_IO),
        ("TACKY_NET_K_CANCELLED", TACKY_NET_K_CANCELLED),
    ] {
        assert!(header.contains(&format!("#define {name} {value}\n")), "{name} = {value}");
    }
}

/// A one-shot SOCKS5 proxy on loopback taking no login: answers `reply`
/// to the request, and on 0 says "tunnel" down it; the name it was asked
/// for comes back through the channel.
fn socks5_once(reply: u8) -> (u16, std::sync::mpsc::Receiver<String>) {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let (tx, rx) = std::sync::mpsc::channel();
    thread::spawn(move || {
        let (mut s, _) = l.accept().unwrap();
        let mut b = [0u8; 3];
        s.read_exact(&mut b).unwrap();
        s.write_all(&[5, 0]).unwrap();
        let mut req = [0u8; 5];
        s.read_exact(&mut req).unwrap();
        let mut name = vec![0; usize::from(req[4]) + 2];
        s.read_exact(&mut name).unwrap();
        let port = u16::from_be_bytes([name[name.len() - 2], name[name.len() - 1]]);
        name.truncate(name.len() - 2);
        let _ = tx.send(format!("{}:{port}", String::from_utf8(name).unwrap()));
        s.write_all(&[5, reply, 0, 1, 0, 0, 0, 0, 0, 0]).unwrap();
        if reply == 0 {
            s.write_all(b"tunnel").unwrap();
        }
    });
    (port, rx)
}

fn start_via(f: &'static Flag, host: &str, port: u16, proxy_port: u16) -> *mut tacky_net_socket_t {
    let h = unsafe {
        tacky_net_socket_new_via(
            tacky_str_t::of(host),
            port,
            tacky_str_t::of("127.0.0.1"),
            proxy_port,
            tacky_str_t::EMPTY,
            tacky_str_t::EMPTY,
            0,
            Some(wake),
            (f as *const Flag).cast_mut().cast(),
        )
    };
    assert!(!h.is_null(), "{}", last_error());
    h
}

#[test]
fn through_a_proxy_the_name_goes_to_it_and_the_socket_is_the_tunnel() {
    let (pport, asked) = socks5_once(0);
    let f = flag();
    let h = start_via(f, "upload.example.invalid", 443, pport);
    let d = done(h, f);
    assert_eq!((d.ok, d.peer.as_str(), d.port), (1, "127.0.0.1", pport), "{d:?}");
    assert_eq!(asked.recv().unwrap(), "upload.example.invalid:443");
    unsafe { tacky_net_socket_destroy(h) };
    // SAFETY: the descriptor is ours to own from here.
    let mut tcp = unsafe { TcpStream::from_raw_fd(d.fd as i32) };
    tcp.set_nonblocking(false).unwrap();
    let mut b = [0u8; 6];
    tcp.read_exact(&mut b).unwrap();
    assert_eq!(&b, b"tunnel");
}

#[test]
fn a_proxy_that_cannot_reach_the_host_is_the_connects_failure() {
    let (pport, _asked) = socks5_once(4);
    let f = flag();
    let h = start_via(f, "nowhere.invalid", 443, pport);
    let d = done(h, f);
    assert_eq!((d.ok, d.kind), (0, TACKY_NET_K_RESOLVE), "{d:?}");
    assert!(d.error.contains("cannot reach that host"), "{d:?}");
    unsafe { tacky_net_socket_destroy(h) };
}

#[test]
fn a_proxy_without_a_port_is_refused_and_an_empty_one_is_no_proxy() {
    let f = flag();
    let h = unsafe {
        tacky_net_socket_new_via(
            tacky_str_t::of("example.org"),
            443,
            tacky_str_t::of("127.0.0.1"),
            0,
            tacky_str_t::EMPTY,
            tacky_str_t::EMPTY,
            0,
            Some(wake),
            (f as *const Flag).cast_mut().cast(),
        )
    };
    assert!(h.is_null());
    assert!(last_error().contains("proxy without a port"), "{}", last_error());
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let h = unsafe {
        tacky_net_socket_new_via(
            tacky_str_t::of("127.0.0.1"),
            port,
            tacky_str_t::EMPTY,
            0,
            tacky_str_t::EMPTY,
            tacky_str_t::EMPTY,
            0,
            Some(wake),
            (f as *const Flag).cast_mut().cast(),
        )
    };
    let d = done(h, f);
    assert_eq!((d.ok, d.port), (1, port), "{d:?}");
    unsafe { tacky_net_socket_destroy(h) };
    // SAFETY: the descriptor is ours to close.
    drop(unsafe { TcpStream::from_raw_fd(d.fd as i32) });
}

#[test]
fn a_proxy_that_does_not_speak_socks5_is_an_io_failure() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let pport = l.local_addr().unwrap().port();
    thread::spawn(move || {
        let (mut s, _) = l.accept().unwrap();
        let mut b = [0u8; 3];
        s.read_exact(&mut b).unwrap();
        s.write_all(&[4, 0]).unwrap();
        let _ = s.read(&mut b);
    });
    let f = flag();
    let h = start_via(f, "example.org", 443, pport);
    assert!(format!("{:?}", unsafe { &*h }).starts_with("tacky_net_socket_t"));
    let d = done(h, f);
    assert_eq!((d.ok, d.kind), (0, TACKY_NET_K_IO), "{d:?}");
    assert!(d.error.starts_with("socks5 127.0.0.1:"), "{d:?}");
    unsafe { tacky_net_socket_destroy(h) };
}

#[test]
fn new_public_connects_to_no_local_or_private_address() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    l.set_nonblocking(true).unwrap();
    for host in ["127.0.0.1", "localhost", "10.0.0.1", "169.254.169.254"] {
        let f = flag();
        let h = unsafe { tacky_net_socket_new_public(tacky_str_t::of(host), port, 0, Some(wake), (f as *const Flag).cast_mut().cast()) };
        assert!(!h.is_null(), "{}", last_error());
        let d = done(h, f);
        assert_eq!((d.ok, d.fd, d.kind), (0, -1, TACKY_NET_K_RESOLVE), "{host}: {d:?}");
        unsafe { tacky_net_socket_destroy(h) };
    }
    assert_eq!(l.accept().map_err(|e| e.kind()).unwrap_err(), std::io::ErrorKind::WouldBlock);
}

#[test]
fn new_remote_connects_to_no_address_of_this_device() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    l.set_nonblocking(true).unwrap();
    for host in ["127.0.0.1", "2130706433", "::ffff:7f00:1", "localhost"] {
        let f = flag();
        let h = unsafe { tacky_net_socket_new_remote(tacky_str_t::of(host), port, 0, Some(wake), (f as *const Flag).cast_mut().cast()) };
        assert!(!h.is_null(), "{}", last_error());
        let d = done(h, f);
        assert_eq!((d.ok, d.fd, d.kind), (0, -1, TACKY_NET_K_RESOLVE), "{host}: {d:?}");
        unsafe { tacky_net_socket_destroy(h) };
    }
    assert_eq!(l.accept().map_err(|e| e.kind()).unwrap_err(), std::io::ErrorKind::WouldBlock);
}
