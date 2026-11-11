//! The WebSocket ABI's own checks: its arguments, its codes, and one
//! connection through it against an echo server, the event struct read as
//! C reads it.

use std::ffi::CStr;
use std::net::TcpListener;
use std::ptr;
use std::time::{Duration, Instant};

use super::*;

fn s(x: &str) -> tacky_str_t {
    tacky_str_t::of(x)
}

fn last() -> String {
    // SAFETY: the slot's pointer, read before any other call.
    unsafe { CStr::from_ptr(tacky_net_ws_last_error()) }.to_string_lossy().into_owned()
}

fn config(url: &str) -> tacky_net_ws_config_t {
    tacky_net_ws_config_t {
        url: s(url),
        headers: ptr::null(),
        n_headers: 0,
        protocols: ptr::null(),
        n_protocols: 0,
        timeout_ms: 0,
        proxy_host: tacky_str_t::EMPTY,
        proxy_port: 0,
        proxy_username: tacky_str_t::EMPTY,
        proxy_password: tacky_str_t::EMPTY,
        ca_file: tacky_str_t::EMPTY,
        overrides: ptr::null(),
        n_overrides: 0,
    }
}

fn new(c: &tacky_net_ws_config_t) -> Result<*mut tacky_net_ws_t, c_int> {
    let mut h = ptr::null_mut();
    // SAFETY: a valid config and out pointer.
    match unsafe { tacky_net_ws_new(c, None, ptr::null_mut(), &mut h) } {
        TACKY_NET_WS_OK => Ok(h),
        rc => Err(rc),
    }
}

#[test]
fn bad_arguments_are_arg() {
    let mut h = ptr::null_mut();
    // SAFETY: NULLs are what is checked.
    assert_eq!(unsafe { tacky_net_ws_new(ptr::null(), None, ptr::null_mut(), &mut h) }, TACKY_NET_WS_E_ARG);
    assert_eq!(new(&config("http://x/")).unwrap_err(), TACKY_NET_WS_E_ARG);
    assert!(last().contains("ws or wss"), "{}", last());
    let hs = [s("Host"), s("x")];
    let mut c = config("ws://h/");
    c.headers = hs.as_ptr();
    c.n_headers = 1;
    assert_eq!(new(&c).unwrap_err(), TACKY_NET_WS_E_ARG);
    let mut c = config("ws://h/");
    c.n_protocols = 2;
    assert_eq!(new(&c).unwrap_err(), TACKY_NET_WS_E_ARG, "NULL with a count");
    let mut c = config("ws://h/");
    c.proxy_host = s("127.0.0.1");
    assert_eq!(new(&c).unwrap_err(), TACKY_NET_WS_E_ARG, "a proxy without a port");
    let o = [tacky_trust_override_t { host: s(""), sha256_hex: s(""), ignore_until: 0, ignore_sha256_hex: s("") }];
    let mut c = config("wss://h/");
    c.overrides = o.as_ptr();
    c.n_overrides = 1;
    assert_eq!(new(&c).unwrap_err(), TACKY_NET_WS_E_ARG, "an override with no host");
    // SAFETY: NULL handles are what is checked.
    unsafe {
        assert_eq!(tacky_net_ws_send(ptr::null_mut(), 0, ptr::null(), 0), TACKY_NET_WS_E_ARG);
        assert_eq!(tacky_net_ws_ping(ptr::null_mut(), ptr::null(), 0), TACKY_NET_WS_E_ARG);
        assert_eq!(tacky_net_ws_close(ptr::null_mut(), 0, tacky_str_t::EMPTY), TACKY_NET_WS_E_ARG);
        assert_eq!(tacky_net_ws_poll(ptr::null_mut(), ptr::null_mut()), TACKY_NET_WS_E_ARG);
        tacky_net_ws_release(ptr::null_mut());
        tacky_net_ws_destroy(ptr::null_mut());
    }
}

#[cfg(feature = "net")]
#[test]
fn a_connection_through_the_abi() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    std::thread::spawn(move || {
        let (tcp, _) = l.accept().unwrap();
        let mut ws = tungstenite::accept(tcp).unwrap();
        while let Ok(m) = ws.read() {
            if (m.is_text() || m.is_binary()) && ws.send(m).is_err() {
                return;
            }
        }
    });
    let url = format!("ws://127.0.0.1:{port}/");
    let h = new(&config(&url)).unwrap();
    let mut ev = tacky_net_ws_event_t::NONE;
    let mut poll = |want: c_int| -> tacky_net_ws_event_t {
        let end = Instant::now() + Duration::from_secs(10);
        loop {
            // SAFETY: a live handle and a writable event.
            assert_eq!(unsafe { tacky_net_ws_poll(h, &mut ev) }, TACKY_NET_WS_OK);
            if ev.r#type != TACKY_NET_WS_EV_NONE {
                assert_eq!(ev.r#type, want);
                return ev;
            }
            assert!(Instant::now() < end);
            std::thread::sleep(Duration::from_millis(2));
        }
    };
    // SAFETY: a live handle.
    assert_eq!(unsafe { tacky_net_ws_send(h, 0, b"x".as_ptr(), 1) }, TACKY_NET_WS_E_STATE);
    let e = poll(TACKY_NET_WS_EV_OPEN);
    assert_eq!((e.port, e.tls), (port, 0));
    // SAFETY: a live handle and readable bytes.
    unsafe {
        assert_eq!(tacky_net_ws_send(h, 0, [0xff].as_ptr(), 1), TACKY_NET_WS_E_ARG, "text must be UTF-8");
        assert_eq!(tacky_net_ws_send(h, 0, b"hi".as_ptr(), 2), TACKY_NET_WS_OK);
        assert_eq!(tacky_net_ws_send(h, 1, [0, 1].as_ptr(), 2), TACKY_NET_WS_OK);
        assert_eq!(tacky_net_ws_ping(h, [0; 126].as_ptr(), 126), TACKY_NET_WS_E_ARG);
        assert_eq!(tacky_net_ws_ping(h, b"p".as_ptr(), 1), TACKY_NET_WS_OK);
    }
    let e = poll(TACKY_NET_WS_EV_TEXT);
    // SAFETY: the event's bytes, the handle's until the next poll.
    assert_eq!(unsafe { std::slice::from_raw_parts(e.data, e.len) }, b"hi");
    let e = poll(TACKY_NET_WS_EV_BINARY);
    // SAFETY: as above.
    assert_eq!(unsafe { std::slice::from_raw_parts(e.data, e.len) }, [0, 1]);
    let e = poll(TACKY_NET_WS_EV_PONG);
    assert_eq!(e.len, 1);
    // SAFETY: a live handle.
    unsafe {
        tacky_net_ws_release(h);
        assert_eq!(tacky_net_ws_close(h, 999, tacky_str_t::EMPTY), TACKY_NET_WS_E_ARG);
        assert_eq!(tacky_net_ws_close(h, 0, s("ok")), TACKY_NET_WS_OK);
    }
    let e = poll(TACKY_NET_WS_EV_CLOSE);
    assert_eq!((e.code, e.clean), (1000, 1));
    // SAFETY: the reason's bytes, the handle's until the next poll.
    assert_eq!(unsafe { e.text.as_str("reason") }.unwrap(), "ok");
    // SAFETY: a live handle, not used again.
    unsafe { tacky_net_ws_destroy(h) };

    let dead = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let h = new(&config(&format!("ws://127.0.0.1:{dead}/"))).unwrap();
    let mut ev = tacky_net_ws_event_t::NONE;
    let end = Instant::now() + Duration::from_secs(10);
    // SAFETY: a live handle and a writable event.
    while unsafe { tacky_net_ws_poll(h, &mut ev) } == TACKY_NET_WS_OK && ev.r#type == TACKY_NET_WS_EV_NONE && Instant::now() < end {
        std::thread::sleep(Duration::from_millis(2));
    }
    assert_eq!((ev.r#type, ev.kind), (TACKY_NET_WS_EV_FAILED, TACKY_NET_WS_K_REFUSED));
    // SAFETY: a live handle, not used again.
    unsafe { tacky_net_ws_destroy(h) };
}
