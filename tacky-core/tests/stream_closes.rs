//! Where the connection ends under the I/O thread (the Rust session's
//! runner_closes.rs until 2026-10-07, over the ABI): a close while a long write is under way,
//! a server that never answers the footer or resets instead, a WebSocket
//! write cut short, a STARTTLS that cannot be set up, a frame cut halfway,
//! a WebSocket handshake that stalls. The server is a few lines of script
//! on loopback, in the clear, so it can stop reading, stay silent or hang
//! up exactly where a test needs it to.

mod stream_support;

use std::sync::mpsc;
use std::time::{Duration, Instant};

use stream_support::*;
use tacky_core::stream::{CLOSE_GRACE, ClosedCode, Config, Endpoint, Event, OUTPUT_CAP, Stream, TlsPolicy};
use tacky_core::view::OwnedNode;

/// More than loopback's socket buffers take from a server that does not
/// read, so a write of it blocks until the server reads: eight elements of
/// nearly a mebibyte each, as many as fit under the output cap. It was one
/// element of 16 MiB until the writer was held to the reader's stanza
/// bound (2026-10-07), which refuses an element written longer than 1 MiB,
/// and sixteen of them until the outbox was held to OUTPUT_CAP.
const BIG: usize = 8;

fn big_message(i: usize) -> OwnedNode {
    OwnedNode::new("message", "jabber:client")
        .attr("id", &format!("big{i}"))
        .child(OwnedNode::new("body", "").text(&"x".repeat(1_000_000)))
}

/// Queue the BIG elements, which the I/O thread is then still writing.
fn send_big(c: &Client) {
    for i in 0..BIG {
        c.send_ok(&big_message(i));
    }
}

/// The host closes while the thread is still writing an element the server
/// is slow to read: the footer still goes out after it, and the server's
/// own footer ends the connection at once.
fn a_close_during_a_long_write_still_sends_the_footer_after_it(framed: bool) {
    let (l, port) = listener();
    let (go_tx, go_rx) = mpsc::channel::<()>();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, framed);
        w.answer_open();
        go_rx.recv().unwrap();
        w.wait_for(&format!("id='big{}'", BIG - 1));
        w.wait_for("</message>");
        let footer = w.footer();
        w.wait_for(&footer);
        w.send(&footer);
        let t0 = Instant::now();
        w.until_gone();
        t0.elapsed()
    });
    let c = scripted(port, framed);
    send_big(&c);
    std::thread::sleep(Duration::from_millis(300));
    assert_eq!(c.close(true), OK);
    assert_eq!(c.send(&message("late", "x")).0, E_CLOSED);
    go_tx.send(()).unwrap();
    let gone_after = server.join().unwrap();
    assert!(gone_after < CLOSE_GRACE, "our footer answered, the socket went at once: {gone_after:?}");
    assert_eq!(c.expect_closed().0, CLOSED_EOF);
}

#[test]
fn a_close_during_a_long_write_still_sends_the_footer_after_it_over_tcp() {
    a_close_during_a_long_write_still_sends_the_footer_after_it(false);
}

#[test]
fn a_close_during_a_long_write_still_sends_the_footer_after_it_over_a_websocket() {
    a_close_during_a_long_write_still_sends_the_footer_after_it(true);
}

/// The server resets the WebSocket while a frame is still going out: the
/// write fails, and that is the end of the connection, CLOSED io.
#[test]
fn a_websocket_write_the_server_resets_ends_the_connection() {
    let (l, port) = listener();
    let (go_tx, go_rx) = mpsc::channel::<()>();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, true);
        w.answer_open();
        go_rx.recv().unwrap();
        drop(w);
    });
    let c = scripted(port, true);
    send_big(&c);
    std::thread::sleep(Duration::from_millis(300));
    go_tx.send(()).unwrap();
    server.join().unwrap();
    let (code, reason) = c.expect_closed();
    assert!(code == CLOSED_IO || code == CLOSED_EOF, "{code} {reason}");
}

/// A polite close to a server that reads the footer and then says nothing:
/// the core waits CLOSE_GRACE for the answer, no longer, and hangs up.
#[test]
fn a_footer_nobody_answers_is_waited_for_the_grace_and_no_longer() {
    let (l, port) = listener();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, false);
        w.answer_open();
        w.wait_for("</stream:stream>");
        let t0 = Instant::now();
        w.until_gone();
        t0.elapsed()
    });
    let c = scripted(port, false);
    assert_eq!(c.close(true), OK);
    let waited = server.join().unwrap();
    assert!(waited >= CLOSE_GRACE - Duration::from_millis(200), "{waited:?}");
    assert!(waited < CLOSE_GRACE + Duration::from_secs(3), "{waited:?}");
    assert_eq!(c.expect_closed().0, CLOSED_EOF);
}

/// A server that resets instead of answering the footer: the wait ends
/// there, well inside the grace.
#[test]
fn a_footer_answered_with_a_reset_ends_the_wait() {
    let (l, port) = listener();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, false);
        w.answer_open();
        let mut one = [0u8; 1];
        w.tcp().peek(&mut one).unwrap();
        drop(w);
    });
    let c = scripted(port, false);
    let t0 = Instant::now();
    assert_eq!(c.close(true), OK);
    server.join().unwrap();
    assert_eq!(c.expect_closed().0, CLOSED_EOF);
    assert!(t0.elapsed() < CLOSE_GRACE, "{:?}", t0.elapsed());
}

/// The server's footer in two reads still ends the wait at once: the
/// polite close keeps only the last bytes of what it read, enough for a
/// footer split anywhere.
#[test]
fn a_footer_answered_in_two_pieces_still_ends_the_wait() {
    let (l, port) = listener();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, false);
        w.answer_open();
        w.wait_for("</stream:stream>");
        w.send("<message xmlns='jabber:client' id='late'/></stream:");
        w.tcp().set_nodelay(true).unwrap();
        std::thread::sleep(Duration::from_millis(300));
        w.send("stream>");
        let t0 = Instant::now();
        w.until_gone();
        t0.elapsed()
    });
    let c = scripted(port, false);
    assert_eq!(c.close(true), OK);
    let gone = server.join().unwrap();
    assert!(gone < Duration::from_secs(1), "the second half did not end the wait: {gone:?}");
    assert_eq!(c.expect_closed().0, CLOSED_EOF);
}

/// A trust anchor that is not a certificate is caught when the STARTTLS
/// upgrade builds its TLS configuration: CLOSED tls, saying why. (The C
/// config refuses such a PEM at connect; the Rust config can carry one.)
#[test]
fn a_starttls_upgrade_that_cannot_be_set_up_ends_the_connection() {
    let r = relay::spawn(RelayConfig::echo(Mode::StartTls));
    let mut cfg = Config::new("localhost", Endpoint::Tcp { host: "127.0.0.1".into(), port: r.port, direct_tls: false }, TlsPolicy::Required);
    cfg.trust.extra_roots = vec![b"not a certificate".to_vec()];
    let mut s = Stream::new(None);
    s.connect(cfg).unwrap();
    let deadline = Instant::now() + T;
    loop {
        match s.poll() {
            Some(Event::Closed(code, reason)) => {
                assert_eq!(code, ClosedCode::Tls, "{reason}");
                assert!(reason.contains("bad trust anchor"), "{reason}");
                break;
            }
            Some(_) => {}
            None => {
                assert!(Instant::now() < deadline);
                std::thread::sleep(Duration::from_millis(10));
            }
        }
    }
}

/// A WebSocket frame that stops halfway holds the I/O thread in its read;
/// the host's watchdog (the host's now) gives up with close(0): CLOSED at once,
/// and the socket cut is what returns the read.
#[test]
fn a_websocket_frame_cut_off_halfway_is_cut_by_an_impolite_close() {
    let (l, port) = listener();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, true);
        w.wait_for("<open ");
        if let Sock::Ws(ws) = &mut w.sock {
            use std::io::Write;
            ws.get_mut().write_all(b"\x81\x64<open xmln").unwrap();
        }
        w.tcp().set_read_timeout(Some(T)).unwrap();
        let t0 = Instant::now();
        w.until_gone();
        t0.elapsed()
    });
    let c = Client::new();
    c.connect(&Cfg::ws(format!("ws://127.0.0.1:{port}/xmpp-websocket"), TLS_NONE));
    c.expect_open();
    assert_eq!(c.open(), OK);
    std::thread::sleep(Duration::from_millis(300));
    assert_eq!(c.close(false), OK);
    assert_eq!(c.expect_closed(), (CLOSED_EOF, "closed by the host".to_owned()));
    let gone = server.join().unwrap();
    assert!(gone < Duration::from_secs(3), "{gone:?}");
}

/// An endpoint that takes the TCP connection and says nothing, where a
/// WebSocket's TLS and HTTP Upgrade run inside the dial: destroy lets the
/// socket go at once rather than when the handshake's timeout ends it.
fn a_stalled_websocket_handshake_is_cut_by_destroy(secure: bool) {
    let (l, port) = listener();
    let (taken, server) = stall_one_told(l);
    let scheme = if secure { "wss" } else { "ws" };
    let c = Client::new();
    c.connect(&Cfg::ws(format!("{scheme}://127.0.0.1:{port}/xmpp-websocket"), TLS_NONE));
    taken.recv_timeout(T).expect("the connection came");
    std::thread::sleep(Duration::from_millis(300));
    let t0 = Instant::now();
    drop(c);
    let gone = server.join().unwrap().map(|at| at.saturating_duration_since(t0));
    assert!(gone.is_some_and(|d| d < Duration::from_secs(2)), "the socket was let go after {gone:?}");
}

#[test]
fn a_stalled_websocket_handshake_is_cut_by_destroy_over_tls() {
    a_stalled_websocket_handshake_is_cut_by_destroy(true);
}

#[test]
fn a_stalled_websocket_handshake_is_cut_by_destroy_in_the_clear() {
    a_stalled_websocket_handshake_is_cut_by_destroy(false);
}

/// Left alone, the stalled handshake ends at the transport's connect
/// timeout (10 s), CLOSED timeout.
#[test]
fn a_stalled_websocket_handshake_left_alone_ends_at_the_connect_timeout() {
    let (l, port) = listener();
    // Held well past the timeout, so the end is the client's.
    let _server = std::thread::spawn(move || {
        let (sock, _) = l.accept().unwrap();
        std::thread::sleep(Duration::from_secs(20));
        drop(sock);
    });
    let c = Client::new();
    c.connect(&Cfg::ws(format!("ws://127.0.0.1:{port}/xmpp-websocket"), TLS_NONE));
    let t0 = Instant::now();
    let deadline = t0 + Duration::from_secs(15);
    let (code, reason) = loop {
        let seen = c.wakes();
        if let Some(Ev::Closed(code, reason)) = std::iter::from_fn(|| c.poll()).find(|e| matches!(e, Ev::Closed(..))) {
            break (code, reason);
        }
        assert!(Instant::now() < deadline);
        c.wait(seen, deadline - Instant::now());
    };
    assert_eq!(code, CLOSED_TIMEOUT, "{reason}");
    assert!(t0.elapsed() >= Duration::from_secs(9), "{:?}", t0.elapsed());
}

/// A server that stops reading: the footer cannot even be written behind
/// what is queued. The grace counts from the close, and the socket is cut
/// when it ends: CLOSED comes on time all the same.
///
/// The server holds the socket until the test has seen CLOSED, not for a
/// fixed time from the accept: send() serialises the 16 MiB element on the
/// caller's thread, about 0.25 s in the plain test build but about 4 s under
/// -C instrument-coverage with the other tests running beside it, and a
/// fixed six-second hold then ran out inside the grace, so the server's
/// hang-up, not the grace, ended the close (CLOSED after 0.5 s). The
/// bounds are the behaviour itself, measured from the close: not before
/// the grace (less a little for the clocks), and within a second of it,
/// which the cut is a sleep and a shutdown away from.
#[test]
fn a_polite_close_to_a_server_that_stops_reading_ends_at_the_grace() {
    let (l, port) = listener();
    let (done_tx, done_rx) = mpsc::channel::<()>();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, false);
        w.answer_open();
        // Never reads again; a test that fails drops the sender.
        let _ = done_rx.recv();
        drop(w);
    });
    let c = scripted(port, false);
    send_big(&c);
    std::thread::sleep(Duration::from_millis(200));
    let t0 = Instant::now();
    assert_eq!(c.close(true), OK);
    assert_eq!(c.expect_closed(), (CLOSED_EOF, "closed by the host".to_owned()));
    let took = t0.elapsed();
    done_tx.send(()).unwrap();
    assert!(took >= CLOSE_GRACE - Duration::from_millis(100) && took < CLOSE_GRACE + Duration::from_secs(1), "{took:?}");
    server.join().unwrap();
}

/// close(0) may follow a polite close still under way, and cuts at once.
///
/// The server holds the socket, unread, until the test is done with it,
/// not for a fixed time from the accept: send() of the 16 MiB element takes
/// about 4 s under -C instrument-coverage with the other tests beside it
/// (about 0.25 s plain), and a fixed four-second hold let the server hang
/// up first, so the connection had ended before the polite close was even
/// asked for. The 500 ms bound stays: close(0) queues CLOSED on the
/// caller's thread, with no I/O to wait for, in any build.
#[test]
fn an_impolite_close_cuts_a_polite_one_short() {
    let (l, port) = listener();
    let (done_tx, done_rx) = mpsc::channel::<()>();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, false);
        w.answer_open();
        // Never reads again; a test that fails drops the sender.
        let _ = done_rx.recv();
        drop(w);
    });
    let c = scripted(port, false);
    send_big(&c);
    assert_eq!(c.close(true), OK);
    assert_eq!(c.close(true), E_CLOSED);
    let t0 = Instant::now();
    assert_eq!(c.close(false), OK);
    assert_eq!(c.expect_closed().0, CLOSED_EOF);
    let took = t0.elapsed();
    assert!(took < Duration::from_millis(500), "{took:?}");
    assert_eq!(c.close(false), E_CLOSED);
    done_tx.send(()).unwrap();
    server.join().unwrap();
}

/// A server that stops reading: the outbox fills to OUTPUT_CAP and no
/// further. The send that would pass it is refused (E_CLOSED, nothing
/// queued) and ends the connection, CLOSED io, naming the bound; the
/// thread parked in its write is cut and the server sees the socket go.
fn a_server_that_stops_reading_ends_the_stream_at_the_output_cap(framed: bool) {
    let (l, port) = listener();
    let (done_tx, done_rx) = mpsc::channel::<()>();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, framed);
        w.answer_open();
        // Never reads again until the test is done with the client.
        let _ = done_rx.recv();
        let t0 = Instant::now();
        w.until_gone();
        t0.elapsed()
    });
    let c = scripted(port, framed);
    let one = big_message(0);
    let mut refused = None;
    let mut len = 0u64;
    // However much the socket buffers take, the server reads none of it:
    // the outbox reaches the cap after a bounded number of elements.
    for i in 0..256 {
        // Only the I/O thread's writes lower it, so it is no less when the
        // send looks.
        let queued = c.stats().queued_out;
        let (rc, n) = c.send(&big_message(i));
        if rc != OK {
            refused = Some((rc, queued));
            break;
        }
        len = n as u64;
        assert!(c.stats().queued_out <= OUTPUT_CAP as u64, "the outbox stays under the cap");
    }
    let (rc, queued) = refused.expect("a send was refused before 256 MB went to a server that reads nothing");
    assert_eq!(rc, E_CLOSED, "{}", last_error());
    assert!(queued + len + 2 > OUTPUT_CAP as u64, "refused only at the cap: {queued} queued, {len} more");
    let (code, reason) = c.expect_closed();
    assert_eq!(code, CLOSED_IO, "{reason}");
    assert!(reason.contains("not reading") && reason.contains(&OUTPUT_CAP.to_string()), "{reason}");
    assert_eq!(c.send(&one).0, E_CLOSED);
    done_tx.send(()).unwrap();
    let gone_after = server.join().unwrap();
    assert!(gone_after < Duration::from_secs(5), "the socket was cut: {gone_after:?}");
}

#[test]
fn a_server_that_stops_reading_ends_the_stream_at_the_output_cap_over_tcp() {
    a_server_that_stops_reading_ends_the_stream_at_the_output_cap(false);
}

#[test]
fn a_server_that_stops_reading_ends_the_stream_at_the_output_cap_over_a_websocket() {
    a_server_that_stops_reading_ends_the_stream_at_the_output_cap(true);
}
