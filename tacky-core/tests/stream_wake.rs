//! The wake contract of tacky_stream.h: it fires when poll goes from
//! nothing to something, again only after poll has once answered nothing,
//! and never once destroy has returned; destroy cuts without waiting.

mod stream_support;

use std::time::{Duration, Instant};

use stream_support::*;
use tacky_core::ffi::stream::{tacky_stream_destroy, tacky_stream_new};

/// Poll until nothing waits, counting what came.
fn drain(c: &Client) -> usize {
    std::iter::from_fn(|| c.poll()).count()
}

#[test]
fn the_first_event_wakes_a_host_that_never_polled() {
    let r = relay::spawn(RelayConfig::echo(Mode::Plain));
    let c = Client::new();
    c.connect(&Cfg::relay(&r, Mode::Plain, TLS_NONE));
    c.wait(0, T);
    assert!(c.wakes() >= 1);
    c.expect_open();
}

/// The bytes the relay's `<burst n='N'/>` writes.
fn burst_bytes(n: usize) -> u64 {
    (0..n).map(|i| format!("<message xmlns='jabber:client' id='b{i}'/>").len() as u64).sum()
}

/// Wait, within `T`, until the I/O thread has read `bytes` more than
/// `base`: then every frame is queued, and every wake its pushes could fire
/// has fired.
fn read_in(c: &Client, base: u64, bytes: u64) {
    let deadline = Instant::now() + T;
    while c.stats().bytes_in < base + bytes {
        assert!(Instant::now() < deadline, "only {} of {bytes} bytes read", c.stats().bytes_in - base);
        std::thread::sleep(Duration::from_millis(5));
    }
}

/// The counts are read once what they count has happened, not after a
/// sleep a loaded machine may outlast: the wake for the burst has run, and
/// the I/O thread has read every byte of it.
#[test]
fn a_burst_wakes_once_until_poll_has_run_dry() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    drain(&c);
    let w0 = c.wakes();
    let base = c.stats().bytes_in;
    c.send_ok(&cmd("burst").attr("n", "300"));
    c.wait(w0, T);
    read_in(&c, base, burst_bytes(300));
    assert_eq!(c.wakes(), w0 + 1, "one wake for the whole burst while nobody polled");
    // A poll that leaves something waiting re-arms nothing.
    assert!(c.poll().is_some());
    let base = c.stats().bytes_in;
    c.send_ok(&cmd("burst").attr("n", "5"));
    read_in(&c, base, burst_bytes(5));
    assert_eq!(c.wakes(), w0 + 1);
    assert_eq!(drain(&c), 299 + 5);
    // Dry: the next arrival wakes again.
    c.send_ok(&message("again", "x"));
    c.wait(w0 + 1, T);
    assert_eq!(c.wakes(), w0 + 2);
    assert_eq!(attr(&c.expect_element(), "id"), Some("again"));
}

/// The host frees its user data right after destroy: a wake after that
/// would run on freed memory. A server that floods while the host keeps
/// re-arming the wake, destroy right after asking for more: no wake runs
/// once destroy has returned.
#[test]
fn no_wake_runs_once_destroy_has_returned() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    c.open_and_read();
    for _ in 0..20 {
        c.send_ok(&cmd("burst").attr("n", "200"));
        c.until(|e| matches!(e, Ev::Element(n) if attr(n, "id") == Some("b199")));
        drain(&c);
    }
    c.send_ok(&cmd("burst").attr("n", "2000"));
    std::thread::sleep(Duration::from_millis(2));
    let waker: *const Waker = &*c.waker;
    // SAFETY: the handle, once; the client is forgotten (its waker leaked,
    // so the pointer stays readable).
    unsafe { tacky_stream_destroy(c.s) };
    std::mem::forget(c);
    // SAFETY: leaked above.
    let after = || *unsafe { &*waker }.count.lock().unwrap();
    let n = after();
    std::thread::sleep(Duration::from_millis(300));
    assert_eq!(after(), n);
}

/// A dial stuck in a preamble the server never answers: destroy returns at
/// once and the socket is let go, not held for the step's timeout. The
/// server says when the client's header has arrived, so the destroy lands
/// inside the preamble's read whatever the machine's load; the bounds are
/// what tell "at once" from the step's ten seconds.
#[test]
fn destroy_during_a_stalled_dial_returns_at_once_and_lets_the_socket_go() {
    use std::io::Read;
    let (l, port) = listener();
    let (heard_tx, heard_rx) = std::sync::mpsc::channel::<()>();
    let server = std::thread::spawn(move || {
        let (mut sock, _) = l.accept().unwrap();
        sock.set_read_timeout(Some(T)).unwrap();
        let mut seen = Vec::new();
        let mut buf = [0u8; 4096];
        loop {
            match sock.read(&mut buf) {
                Ok(0) => return Some(Instant::now()),
                Ok(n) => {
                    seen.extend_from_slice(&buf[..n]);
                    if seen.windows(14).any(|w| w == b"<stream:stream") {
                        let _ = heard_tx.send(());
                    }
                }
                Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => return None,
                Err(_) => return Some(Instant::now()),
            }
        }
    });
    let c = Client::new();
    c.connect(&Cfg::tcp(port, TLS_REQUIRED));
    heard_rx.recv_timeout(T).expect("the client's header");
    let t0 = Instant::now();
    drop(c);
    assert!(t0.elapsed() < Duration::from_secs(2), "{:?}", t0.elapsed());
    let gone = server.join().unwrap().map(|at| at.saturating_duration_since(t0));
    assert!(gone.is_some_and(|d| d < Duration::from_secs(3)), "{gone:?}");
}

#[test]
fn a_host_without_a_wake_polls_on_its_own_schedule() {
    let r = relay::spawn(RelayConfig::echo(Mode::Plain));
    // SAFETY: no callback.
    let s = unsafe { tacky_stream_new(None, std::ptr::null_mut()) };
    let c = Client { s, waker: Box::default() };
    c.connect(&Cfg::relay(&r, Mode::Plain, TLS_NONE));
    let deadline = Instant::now() + T;
    let open = loop {
        if let Some(ev) = c.poll() {
            if !ev.is_log() {
                break ev;
            }
        }
        assert!(Instant::now() < deadline);
        std::thread::sleep(Duration::from_millis(10));
    };
    assert!(matches!(open, Ev::Open(_)));
    assert_eq!(c.wakes(), 0);
}

#[test]
fn destroying_a_handle_never_connected_is_quiet() {
    let c = Client::new();
    drop(c);
    // SAFETY: NULL is ignored.
    unsafe { tacky_stream_destroy(std::ptr::null_mut()) };
}
