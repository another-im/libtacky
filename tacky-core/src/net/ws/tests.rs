//! The WebSocket client's tests: the URL and request checks, the native
//! backend against a tungstenite server on a loopback socket (plain, TLS
//! under an rcgen certificate, through a SOCKS5 proxy of the test's own),
//! and the browser backend against the fake page.

use std::sync::Arc;
use std::time::{Duration, Instant};

use super::*;

// ---- the URL and the request ------------------------------------------------

#[test]
fn urls_are_taken_apart() {
    let t = Target::parse("wss://sfu.example.org/rtc?access_token=x").unwrap();
    assert_eq!(
        t,
        Target {
            secure: true,
            host: "sfu.example.org".into(),
            port: 443,
            authority: "sfu.example.org".into(),
            resource: "/rtc?access_token=x".into()
        }
    );
    let t = Target::parse("ws://127.0.0.1:8080").unwrap();
    assert_eq!((t.secure, t.host.as_str(), t.port, t.authority.as_str(), t.resource.as_str()), (false, "127.0.0.1", 8080, "127.0.0.1:8080", "/"));
    let t = Target::parse("WSS://[2001:db8::1]:443?q").unwrap();
    assert_eq!((t.host.as_str(), t.port, t.authority.as_str(), t.resource.as_str()), ("2001:db8::1", 443, "[2001:db8::1]", "/?q"));
    let t = Target::parse("ws://[::1]:9/").unwrap();
    assert_eq!((t.host.as_str(), t.authority.as_str()), ("::1", "[::1]:9"));
    assert_eq!(Target::parse("ws://h:80/x").unwrap().authority, "h");
}

#[test]
fn bad_urls_are_refused() {
    for url in [
        "http://h/",
        "wss:/h",
        "wss://",
        "wss://:443/",
        "wss://user:pw@h/",
        "wss://h:0/",
        "wss://h:65536/",
        "wss://h:+1/",
        "wss://h/a b",
        "wss://h/#frag",
        "wss://[::1/",
        "wss://[nope]/",
        "wss://[::1]x/",
        "wss://h/\u{e9}",
    ] {
        assert!(Target::parse(url).is_err(), "{url} was taken");
    }
}

fn req(url: &str) -> Request {
    Request { url: url.into(), ..Request::default() }
}

#[test]
fn headers_and_protocols_are_checked() {
    let mut r = req("wss://h/");
    r.headers = vec![("Authorization".into(), "Bearer x".into())];
    r.protocols = vec!["livekit".into(), "v2".into()];
    assert!(r.check().is_ok());
    for (name, value) in [("Host", "x"), ("sec-websocket-key", "x"), ("Upgrade", "x"), ("a b", "x"), ("", "x"), ("X", "a\r\nb"), ("X", "a\0")] {
        let mut r = req("wss://h/");
        r.headers = vec![(name.into(), value.into())];
        assert!(r.check().is_err(), "{name:?}: {value:?} was taken");
    }
    let mut r = req("wss://h/");
    r.headers = (0..=MAX_HEADERS).map(|i| (format!("X-{i}"), "v".into())).collect();
    assert!(r.check().is_err());
    let mut r = req("wss://h/");
    r.headers = vec![("X".into(), "v".repeat(MAX_HEADER_BYTES))];
    assert!(r.check().is_err());
    for p in [vec!["a b".to_owned()], vec!["".to_owned()], vec!["x".to_owned(), "X".to_owned()], (0..=MAX_PROTOCOLS).map(|i| format!("p{i}")).collect()] {
        let mut r = req("wss://h/");
        r.protocols = p.clone();
        assert!(r.check().is_err(), "{p:?} was taken");
    }
}

#[test]
fn close_codes_and_sizes_are_checked() {
    assert_eq!(close_args(0, ""), Ok(1000));
    assert_eq!(close_args(1000, "bye"), Ok(1000));
    assert_eq!(close_args(3000, ""), Ok(3000));
    assert_eq!(close_args(4999, ""), Ok(4999));
    for c in [999, 1001, 1005, 1006, 1015, 2999, 5000] {
        assert!(matches!(close_args(c, ""), Err(Refusal::Arg(_))), "{c}");
    }
    assert!(close_args(1000, &"r".repeat(MAX_REASON)).is_ok());
    assert!(close_args(1000, &"r".repeat(MAX_REASON + 1)).is_err());
    assert!(send_args(&Message::Binary(vec![0; MAX_MESSAGE])).is_ok());
    assert!(send_args(&Message::Binary(vec![0; MAX_MESSAGE + 1])).is_err());
    assert!(Message::Text(String::new()).is_empty());
}

#[test]
fn the_shared_queue_keeps_its_bounds() {
    let s = Shared::new(None);
    assert!(matches!(s.command(Command::Ping(vec![])), Err(Refusal::State(_))));
    s.set_phase(Phase::Open);
    s.command(Command::Send(Message::Binary(vec![0; OUTPUT_CAP]))).unwrap();
    assert!(matches!(s.command(Command::Send(Message::Binary(vec![0]))), Err(Refusal::Full(_))));
    assert_eq!(s.take_commands().len(), 1);
    s.written(OUTPUT_CAP);
    s.command(Command::Send(Message::Binary(vec![0]))).unwrap();
    s.command(Command::Close(1000, String::new())).unwrap();
    assert!(matches!(s.command(Command::Ping(vec![])), Err(Refusal::State(_))));
    // Events past INPUT_CAP stop the reading; a poll under it says so.
    s.push([Event::Binary(vec![0; INPUT_CAP])]);
    assert!(s.input_full());
    let (e, under) = s.pop();
    assert!(e.is_some() && under && !s.input_full());
    s.push([Event::Close { code: 1000, reason: String::new(), clean: true }, Event::Text("late".into())]);
    assert_eq!(s.phase(), Phase::Ended);
    assert!(matches!(s.pop().0, Some(Event::Close { .. })));
    assert_eq!(s.pop().0, None, "nothing follows the end");
    s.end();
    s.push([Event::Text("gone".into())]);
    assert_eq!(s.pop().0, None);
}

// ---- the native backend -----------------------------------------------------

#[cfg(feature = "net")]
mod native {
    use std::io::{Read, Write};
    use std::net::{TcpListener, TcpStream};
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::mpsc;

    use rustls::pki_types::{CertificateDer, PrivateKeyDer};
    use tungstenite::handshake::server::{ErrorResponse, Request as HsRequest, Response};
    use tungstenite::protocol::CloseFrame;
    use tungstenite::protocol::frame::coding::CloseCode;

    use super::*;

    /// What the server saw of the Upgrade.
    #[derive(Debug, Default, Clone)]
    struct Seen {
        headers: Vec<(String, String)>,
        path: String,
    }

    type Script = Box<dyn FnOnce(&mut tungstenite::WebSocket<Box<dyn RW>>) + Send>;

    trait RW: Read + Write + Send {}
    impl<T: Read + Write + Send> RW for T {}

    /// A server for one connection: `protocol` chosen when the client
    /// offers it, `status` (other than 101) refusing the Upgrade, `tls`
    /// its rustls config, `script` run over the socket.
    struct Server {
        port: u16,
        seen: mpsc::Receiver<Seen>,
    }

    fn server(protocol: Option<&'static str>, status: Option<u16>, tls: Option<Arc<rustls::ServerConfig>>, script: Script) -> Server {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        let (tx, seen) = mpsc::channel();
        std::thread::spawn(move || {
            let Ok((tcp, _)) = l.accept() else { return };
            let stream: Box<dyn RW> = match tls {
                Some(cfg) => Box::new(rustls::StreamOwned::new(rustls::ServerConnection::new(cfg).unwrap(), tcp)),
                None => Box::new(tcp),
            };
            let cb = |req: &HsRequest, mut resp: Response| -> Result<Response, ErrorResponse> {
                let headers = req.headers().iter().map(|(k, v)| (k.as_str().to_owned(), v.to_str().unwrap_or("").to_owned())).collect();
                let _ = tx.send(Seen { headers, path: req.uri().to_string() });
                if let Some(s) = status {
                    let mut e = ErrorResponse::new(Some("no".into()));
                    *e.status_mut() = tungstenite::http::StatusCode::from_u16(s).unwrap();
                    return Err(e);
                }
                if let Some(p) = protocol {
                    resp.headers_mut().insert("Sec-WebSocket-Protocol", p.parse().unwrap());
                }
                Ok(resp)
            };
            let Ok(mut ws) = tungstenite::accept_hdr(stream, cb) else { return };
            script(&mut ws);
        });
        Server { port, seen }
    }

    /// An echo script: every text or binary message back, until the close.
    fn echo() -> Script {
        Box::new(|ws| {
            loop {
                match ws.read() {
                    Ok(m @ (tungstenite::Message::Text(_) | tungstenite::Message::Binary(_))) => {
                        if ws.send(m).is_err() {
                            return;
                        }
                    }
                    Ok(_) => {}
                    Err(_) => return,
                }
            }
        })
    }

    struct Counted(Arc<AtomicUsize>);

    fn open(url: &str, opts: Options) -> (Ws, Arc<AtomicUsize>) {
        let wakes = Arc::new(AtomicUsize::new(0));
        let w = Counted(wakes.clone());
        let ws = Ws::open(req(url), opts, Some(Box::new(move || {
            w.0.fetch_add(1, Ordering::SeqCst);
        })))
        .unwrap();
        (ws, wakes)
    }

    /// The next event within 10 s.
    fn next(ws: &Ws) -> Event {
        let end = Instant::now() + Duration::from_secs(10);
        loop {
            if let Some(e) = ws.poll() {
                return e;
            }
            assert!(Instant::now() < end, "no event in 10 s");
            std::thread::sleep(Duration::from_millis(2));
        }
    }

    fn opened(ws: &Ws) -> Event {
        let e = next(ws);
        assert!(matches!(e, Event::Open { .. }), "{e:?}");
        e
    }

    #[test]
    fn text_and_binary_go_both_ways_and_a_close_ends_it_cleanly() {
        let s = server(None, None, None, echo());
        let (ws, wakes) = open(&format!("ws://127.0.0.1:{}/x?y=1", s.port), Options::default());
        let Event::Open { protocol, peer, port, tls, exception, pinned } = opened(&ws) else { unreachable!() };
        assert_eq!((protocol.as_str(), peer.as_str(), port, tls, exception, pinned), ("", "127.0.0.1", s.port, false, false, false));
        let seen = s.seen.recv().unwrap();
        assert_eq!(seen.path, "/x?y=1");
        ws.send(Message::Text("héllo".into())).unwrap();
        ws.send(Message::Binary(vec![0, 1, 2, 255])).unwrap();
        ws.send(Message::Text(String::new())).unwrap();
        assert_eq!(next(&ws), Event::Text("héllo".into()));
        assert_eq!(next(&ws), Event::Binary(vec![0, 1, 2, 255]));
        assert_eq!(next(&ws), Event::Text(String::new()));
        let big = vec![7u8; MAX_MESSAGE];
        ws.send(Message::Binary(big.clone())).unwrap();
        assert_eq!(next(&ws), Event::Binary(big));
        ws.close(3001, "done").unwrap();
        assert!(matches!(ws.send(Message::Text("x".into())), Err(Refusal::State(_))));
        assert!(matches!(ws.close(1000, ""), Err(Refusal::State(_))));
        assert_eq!(next(&ws), Event::Close { code: 3001, reason: "done".into(), clean: true });
        assert!(wakes.load(Ordering::SeqCst) > 0);
        assert!(matches!(ws.send(Message::Text("x".into())), Err(Refusal::State(_))));
        assert_eq!(ws.poll(), None);
    }

    #[test]
    fn headers_and_subprotocols_reach_the_server_and_the_choice_comes_back() {
        let s = server(Some("livekit"), None, None, echo());
        let mut r = req(&format!("ws://localhost:{}/rtc", s.port));
        r.headers = vec![("Authorization".into(), "Bearer t0k".into()), ("X-Thing".into(), "1".into())];
        r.protocols = vec!["livekit".into(), "other".into()];
        let ws = Ws::open(r, Options::default(), None).unwrap();
        let Event::Open { protocol, .. } = opened(&ws) else { unreachable!() };
        assert_eq!(protocol, "livekit");
        let seen = s.seen.recv().unwrap();
        let get = |n: &str| seen.headers.iter().find(|(k, _)| k.eq_ignore_ascii_case(n)).map(|(_, v)| v.clone());
        assert_eq!(get("authorization").as_deref(), Some("Bearer t0k"));
        assert_eq!(get("x-thing").as_deref(), Some("1"));
        assert_eq!(get("sec-websocket-protocol").as_deref(), Some("livekit, other"));
        assert_eq!(get("host"), Some(format!("localhost:{}", s.port)));
        assert_eq!(get("sec-websocket-extensions"), None, "no compression is offered");
    }

    #[test]
    fn a_protocol_not_offered_fails_the_handshake() {
        let s = server(Some("livekit"), None, None, echo());
        let (ws, _) = open(&format!("ws://127.0.0.1:{}/", s.port), Options::default());
        let e = next(&ws);
        assert!(matches!(e, Event::Failed { kind: FailKind::Handshake, .. }), "{e:?}");
        assert_eq!(ws.poll(), None);
    }

    #[test]
    fn a_refused_upgrade_is_a_handshake_failure_with_the_status() {
        let s = server(None, Some(403), None, echo());
        let (ws, _) = open(&format!("ws://127.0.0.1:{}/", s.port), Options::default());
        let Event::Failed { kind, error } = next(&ws) else { panic!() };
        assert_eq!(kind, FailKind::Handshake);
        assert!(error.contains("403"), "{error}");
    }

    #[test]
    fn pings_are_answered_both_ways() {
        let (tx, rx) = mpsc::channel();
        let s = server(None, None, None, Box::new(move |ws| {
            ws.send(tungstenite::Message::Ping(b"srv".to_vec().into())).unwrap();
            loop {
                match ws.read() {
                    Ok(tungstenite::Message::Pong(p)) => {
                        let _ = tx.send(p.to_vec());
                    }
                    Ok(_) => {}
                    Err(_) => return,
                }
            }
        }));
        let (ws, _) = open(&format!("ws://127.0.0.1:{}/", s.port), Options::default());
        opened(&ws);
        assert_eq!(rx.recv_timeout(Duration::from_secs(10)).unwrap(), b"srv", "the client answered the server's ping");
        ws.ping(b"cli").unwrap();
        assert_eq!(next(&ws), Event::Pong(b"cli".to_vec()));
        assert!(matches!(ws.ping(&[0; MAX_CONTROL + 1]), Err(Refusal::Arg(_))));
    }

    #[test]
    fn the_servers_close_code_and_reason_are_reported() {
        let s = server(None, None, None, Box::new(|ws| {
            let _ = ws.close(Some(CloseFrame { code: CloseCode::from(4000), reason: "bye".into() }));
            while ws.read().is_ok() {}
        }));
        let (ws, _) = open(&format!("ws://127.0.0.1:{}/", s.port), Options::default());
        opened(&ws);
        assert_eq!(next(&ws), Event::Close { code: 4000, reason: "bye".into(), clean: true });
    }

    #[test]
    fn a_close_frame_without_a_code_is_1005() {
        let s = server(None, None, None, Box::new(|ws| {
            let _ = ws.close(None);
            while ws.read().is_ok() {}
        }));
        let (ws, _) = open(&format!("ws://127.0.0.1:{}/", s.port), Options::default());
        opened(&ws);
        assert_eq!(next(&ws), Event::Close { code: 1005, reason: String::new(), clean: true });
    }

    #[test]
    fn a_dropped_connection_is_an_error_and_1006() {
        let s = server(None, None, None, Box::new(|ws| {
            ws.send(tungstenite::Message::text("last")).unwrap();
            // Gone without a close frame.
        }));
        let (ws, _) = open(&format!("ws://127.0.0.1:{}/", s.port), Options::default());
        opened(&ws);
        assert_eq!(next(&ws), Event::Text("last".into()));
        let Event::Error(why) = next(&ws) else { panic!() };
        assert!(why.contains("dropped"), "{why}");
        assert!(matches!(next(&ws), Event::Close { code: 1006, clean: false, .. }));
    }

    #[test]
    fn a_message_past_the_bound_ends_it_with_1009() {
        // The client stops at the frame's header, so the server's write of
        // the payload may meet a closed socket: what it hears is not checked.
        let s = server(None, None, None, Box::new(move |ws| {
            let _ = ws.send(tungstenite::Message::binary(vec![1u8; MAX_MESSAGE + 1]));
        }));
        let (ws, _) = open(&format!("ws://127.0.0.1:{}/", s.port), Options::default());
        opened(&ws);
        let Event::Error(why) = next(&ws) else { panic!() };
        assert!(why.contains(&format!("{}", MAX_MESSAGE)), "{why}");
        assert!(matches!(next(&ws), Event::Close { code: 1009, clean: false, .. }));
    }

    #[test]
    fn a_server_that_never_answers_the_close_is_given_up_on() {
        let s = server(None, None, None, Box::new(|ws| {
            // Reads nothing more, holds the socket.
            std::thread::sleep(CLOSE_WAIT + Duration::from_secs(2));
            let _ = ws;
        }));
        let (ws, _) = open(&format!("ws://127.0.0.1:{}/", s.port), Options::default());
        opened(&ws);
        let t0 = Instant::now();
        ws.close(1000, "").unwrap();
        let e = next(&ws);
        assert!(matches!(e, Event::Close { code: 1006, clean: false, .. }), "{e:?}");
        assert!(t0.elapsed() >= CLOSE_WAIT - Duration::from_millis(100));
    }

    #[test]
    fn a_refused_port_and_a_bad_name_fail_the_connect() {
        let port = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let (ws, _) = open(&format!("ws://127.0.0.1:{port}/"), Options::default());
        assert!(matches!(next(&ws), Event::Failed { kind: FailKind::Refused, .. }));
        let (ws, _) = open("ws://no-such-host.invalid/", Options::default());
        assert!(matches!(next(&ws), Event::Failed { kind: FailKind::Resolve, .. }));
    }

    #[test]
    fn a_silent_server_times_out() {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        let hold = std::thread::spawn(move || l.accept().map(|(s, _)| {
            std::thread::sleep(Duration::from_secs(2));
            drop(s);
        }));
        let t0 = Instant::now();
        let (ws, _) = open(&format!("ws://127.0.0.1:{port}/"), Options { timeout: Some(Duration::from_millis(300)), ..Options::default() });
        let e = next(&ws);
        assert!(matches!(e, Event::Failed { kind: FailKind::Timeout, .. }), "{e:?}");
        assert!(t0.elapsed() < Duration::from_secs(2));
        let _ = hold.join();
    }

    #[test]
    fn a_handle_dropped_mid_connect_wakes_nobody() {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        let hold = std::thread::spawn(move || l.accept().map(|(s, _)| {
            std::thread::sleep(Duration::from_secs(1));
            drop(s);
        }));
        let (ws, wakes) = open(&format!("ws://127.0.0.1:{port}/"), Options::default());
        assert!(matches!(ws.send(Message::Text("x".into())), Err(Refusal::State(_))), "not open yet");
        std::thread::sleep(Duration::from_millis(100));
        drop(ws);
        let _ = hold.join();
        std::thread::sleep(Duration::from_millis(100));
        assert_eq!(wakes.load(Ordering::SeqCst), 0);
    }

    fn peer() -> (String, Arc<rustls::ServerConfig>) {
        let params = rcgen::CertificateParams::new(vec!["localhost".to_owned()]).unwrap();
        let key = rcgen::KeyPair::generate().unwrap();
        let cert = params.self_signed(&key).unwrap();
        let der = cert.der().to_vec();
        use base64::Engine as _;
        let b64 = base64::engine::general_purpose::STANDARD.encode(&der);
        let mut pem = String::from("-----BEGIN CERTIFICATE-----\n");
        for line in b64.as_bytes().chunks(64) {
            pem.push_str(std::str::from_utf8(line).unwrap());
            pem.push('\n');
        }
        pem.push_str("-----END CERTIFICATE-----\n");
        let key = PrivateKeyDer::try_from(key.serialize_der()).unwrap();
        let config = rustls::ServerConfig::builder().with_no_client_auth().with_single_cert(vec![CertificateDer::from(der)], key).unwrap();
        (pem, Arc::new(config))
    }

    #[test]
    fn wss_is_checked_against_the_anchors_given() {
        let (pem, cfg) = peer();
        let path = std::env::temp_dir().join(format!("tacky-ws-{}.pem", std::process::id()));
        std::fs::write(&path, pem).unwrap();
        let s = server(None, None, Some(cfg.clone()), echo());
        let opts = Options { ca_file: path.to_string_lossy().into_owned(), ..Options::default() };
        let (ws, _) = open(&format!("wss://localhost:{}/", s.port), opts);
        let Event::Open { tls, exception, pinned, .. } = opened(&ws) else { unreachable!() };
        assert!(tls && !exception && !pinned);
        ws.send(Message::Text("over tls".into())).unwrap();
        assert_eq!(next(&ws), Event::Text("over tls".into()));
        ws.close(1000, "").unwrap();
        assert!(matches!(next(&ws), Event::Close { code: 1000, clean: true, .. }));
        // The same server's certificate, unanchored: refused.
        let s = server(None, None, Some(cfg), echo());
        let (ws, _) = open(&format!("wss://localhost:{}/", s.port), Options::default());
        let e = next(&ws);
        assert!(matches!(e, Event::Failed { kind: FailKind::Tls, .. }), "{e:?}");
        let _ = std::fs::remove_file(path);
        assert!(matches!(
            Ws::open(req("wss://h/"), Options { ca_file: "/nonexistent.pem".into(), ..Options::default() }, None),
            Err(Refusal::Arg(_))
        ));
    }

    /// A SOCKS5 proxy for one connection, no login: it reads the greeting
    /// and the CONNECT, answers success, records the host asked for, and
    /// relays both ways.
    fn socks5() -> (crate::stream::socks5::Proxy, mpsc::Receiver<String>) {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            let Ok((mut c, _)) = l.accept() else { return };
            let mut b = [0u8; 2];
            c.read_exact(&mut b).unwrap();
            let mut m = vec![0u8; b[1] as usize];
            c.read_exact(&mut m).unwrap();
            c.write_all(&[5, 0]).unwrap();
            let mut h = [0u8; 4];
            c.read_exact(&mut h).unwrap();
            let host = match h[3] {
                3 => {
                    let mut n = [0u8; 1];
                    c.read_exact(&mut n).unwrap();
                    let mut name = vec![0u8; n[0] as usize];
                    c.read_exact(&mut name).unwrap();
                    String::from_utf8(name).unwrap()
                }
                1 => {
                    let mut a = [0u8; 4];
                    c.read_exact(&mut a).unwrap();
                    std::net::Ipv4Addr::from(a).to_string()
                }
                _ => panic!("address type"),
            };
            let mut p = [0u8; 2];
            c.read_exact(&mut p).unwrap();
            let port = u16::from_be_bytes(p);
            let _ = tx.send(format!("{host}:{port}"));
            let up = TcpStream::connect(("127.0.0.1", port)).unwrap();
            c.write_all(&[5, 0, 0, 1, 127, 0, 0, 1, 0, 0]).unwrap();
            let (mut a, b) = (c.try_clone().unwrap(), up.try_clone().unwrap());
            std::thread::spawn(move || std::io::copy(&mut a, &mut b.try_clone().unwrap()).map(|_| b.shutdown(std::net::Shutdown::Write)));
            let (mut c2, mut up2) = (c, up);
            let _ = std::io::copy(&mut up2, &mut c2);
            let _ = c2.shutdown(std::net::Shutdown::Write);
        });
        (crate::stream::socks5::Proxy::new("127.0.0.1", port), rx)
    }

    #[test]
    fn a_proxy_is_asked_for_the_host_and_carries_the_connection() {
        let s = server(None, None, None, echo());
        let (proxy, asked) = socks5();
        let proxy_port = proxy.port;
        let (ws, _) = open(&format!("ws://localhost:{}/", s.port), Options { proxy: Some(proxy), ..Options::default() });
        let Event::Open { peer, port, .. } = opened(&ws) else { unreachable!() };
        assert_eq!((peer.as_str(), port), ("127.0.0.1", proxy_port), "the peer is the proxy");
        assert_eq!(asked.recv().unwrap(), format!("localhost:{}", s.port), "the proxy resolves the name");
        ws.send(Message::Binary(vec![9; 1000])).unwrap();
        assert_eq!(next(&ws), Event::Binary(vec![9; 1000]));
    }

    /// A socket of the bytes a server wrote, then WouldBlock, as a
    /// non-blocking one with nothing more to read; what the client writes
    /// is kept.
    struct Mem {
        rx: std::io::Cursor<Vec<u8>>,
        tx: Vec<u8>,
    }

    impl Read for Mem {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            match self.rx.read(buf)? {
                0 => Err(std::io::ErrorKind::WouldBlock.into()),
                n => Ok(n),
            }
        }
    }

    impl Write for Mem {
        fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
            self.tx.extend_from_slice(buf);
            Ok(buf.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    /// A client session over the frames `messages`, as the server wrote them.
    fn mem_session(messages: Vec<tungstenite::Message>) -> super::session::Session<Mem> {
        use tungstenite::protocol::Role;
        let mut srv = tungstenite::WebSocket::from_raw_socket(
            Mem { rx: std::io::Cursor::new(Vec::new()), tx: Vec::new() },
            Role::Server,
            None,
        );
        for m in messages {
            srv.write(m).unwrap();
        }
        srv.flush().unwrap();
        let bytes = srv.get_ref().tx.clone();
        let ws = tungstenite::WebSocket::from_raw_socket(
            Mem { rx: std::io::Cursor::new(bytes), tx: Vec::new() },
            Role::Client,
            Some(super::session::config()),
        );
        super::session::Session::new(ws)
    }

    #[test]
    fn a_read_turn_stops_at_the_hosts_room() {
        // Ten messages of 1000 bytes and room for 2500: three are read (the
        // one that crosses the room is the last), the rest wait for the
        // next turn, which is asked for.
        let mut s = mem_session((0..10).map(|_| tungstenite::Message::binary(vec![1u8; 1000])).collect());
        let mut out = Vec::new();
        let p = s.pump(Vec::new(), true, 64, 2500, &mut out);
        assert_eq!(out.len(), 3);
        assert!(p.more);
        let mut out = Vec::new();
        let p = s.pump(Vec::new(), true, 64, 1 << 20, &mut out);
        assert_eq!(out.len(), 7);
        assert!(!p.more, "the socket is empty");
    }

    #[test]
    fn a_read_turn_of_pings_alone_asks_for_another() {
        // More pings than one turn's budget, then a text: the turn queues
        // no event, yet the text is already in tungstenite's buffer, where
        // no poll of the socket would announce it.
        let mut msgs: Vec<_> = (0..100).map(|_| tungstenite::Message::Ping(vec![0u8; 4].into())).collect();
        msgs.push(tungstenite::Message::text("after the pings"));
        let mut s = mem_session(msgs);
        let mut out = Vec::new();
        let p = s.pump(Vec::new(), true, 64, 1 << 20, &mut out);
        assert!(out.is_empty());
        assert!(p.more, "a turn cut short by its budget must say so");
        let mut out = Vec::new();
        s.pump(Vec::new(), true, 64, 1 << 20, &mut out);
        assert_eq!(out, vec![Event::Text("after the pings".into())]);
    }

    #[test]
    fn the_thread_reads_at_most_one_message_past_the_input_cap() {
        // A host that never polls: the reading stops within one message
        // of INPUT_CAP, however much the server has sent by then.
        let count = INPUT_CAP / MAX_MESSAGE + 40;
        let s = server(None, None, None, Box::new(move |ws| {
            for _ in 0..count {
                if ws.send(tungstenite::Message::binary(vec![3u8; MAX_MESSAGE])).is_err() {
                    return;
                }
            }
            while ws.read().is_ok() {}
        }));
        let (ws, _) = open(&format!("ws://127.0.0.1:{}/", s.port), Options::default());
        let end = Instant::now() + Duration::from_secs(20);
        while ws.held() < INPUT_CAP && Instant::now() < end {
            std::thread::sleep(Duration::from_millis(20));
        }
        std::thread::sleep(Duration::from_millis(500));
        let held = ws.held();
        assert!(held >= INPUT_CAP && held <= INPUT_CAP + MAX_MESSAGE, "{held}");
    }

    #[test]
    fn a_host_that_stops_polling_holds_the_reading_back() {
        // Enough messages to pass INPUT_CAP: the thread stops at the cap,
        // and every message still arrives once the host polls.
        let count = INPUT_CAP / MAX_MESSAGE + 4;
        let s = server(None, None, None, Box::new(move |ws| {
            for _ in 0..count {
                if ws.send(tungstenite::Message::binary(vec![3u8; MAX_MESSAGE])).is_err() {
                    return;
                }
            }
            while ws.read().is_ok() {}
        }));
        let (ws, _) = open(&format!("ws://127.0.0.1:{}/", s.port), Options::default());
        opened(&ws);
        std::thread::sleep(Duration::from_millis(500));
        for _ in 0..count {
            assert!(matches!(next(&ws), Event::Binary(b) if b.len() == MAX_MESSAGE));
        }
    }
}

// ---- the browser backend, against the fake page ------------------------------

mod page {
    use std::ffi::c_void;

    use super::super::browser::fake::{Fake, book};
    use super::super::browser::{Browser, on_close, on_error, on_message, on_open, on_timer};
    use super::*;

    fn open(r: Request, opts: Options) -> Result<Browser<Fake>, Refusal> {
        let t = r.check().map_err(Refusal::Arg)?;
        Browser::<Fake>::open(r, t, opts, None)
    }

    /// The mailbox and handle of the last socket opened.
    fn last() -> (*mut c_void, i32) {
        book(|b| {
            let (h, _, _, ud) = b.opened.last().cloned().unwrap();
            (ud as *mut c_void, h)
        })
    }

    #[test]
    fn a_page_socket_opens_carries_messages_and_closes() {
        book(|b| b.protocol = "livekit".into());
        let mut r = req("wss://sfu.example/rtc");
        r.protocols = vec!["livekit".into(), "x".into()];
        let ws = open(r, Options::default()).unwrap();
        let (ud, h) = last();
        assert_eq!(book(|b| b.opened.last().unwrap().2.clone()), "livekit,x");
        assert!(matches!(ws.send(Message::Text("early".into())), Err(Refusal::State(_))));
        assert_eq!(book(|b| b.timers.len()), 1, "the connect's timer");
        on_open(ud, h);
        assert_eq!(book(|b| b.timers.len()), 0);
        assert_eq!(
            ws.poll(),
            Some(Event::Open { protocol: "livekit".into(), peer: String::new(), port: 443, tls: true, exception: false, pinned: false })
        );
        ws.send(Message::Text("t".into())).unwrap();
        ws.send(Message::Binary(vec![1, 2])).unwrap();
        assert!(matches!(ws.send(Message::Text("a\0b".into())), Err(Refusal::Arg(_))));
        book(|b| b.buffered = OUTPUT_CAP);
        assert!(matches!(ws.send(Message::Binary(vec![1])), Err(Refusal::Full(_))));
        book(|b| b.buffered = 0);
        assert_eq!(book(|b| b.sent.clone()), vec![(h, true, b"t".to_vec()), (h, false, vec![1, 2])]);
        assert!(matches!(ws.ping(b"x"), Err(Refusal::Unavailable(_))));
        on_message(ud, h, b"in", true);
        on_message(ud, h, &[0, 9], false);
        on_message(ud, h + 100, b"another socket's", true);
        on_error(ud, h);
        assert_eq!(ws.poll(), Some(Event::Text("in".into())));
        assert_eq!(ws.poll(), Some(Event::Binary(vec![0, 9])));
        assert_eq!(ws.poll(), None);
        ws.close(3000, "bye").unwrap();
        assert!(book(|b| b.closed.contains(&(h, 3000, "bye".into()))));
        assert!(matches!(ws.close(1000, ""), Err(Refusal::State(_))));
        on_close(ud, h, 3000, "bye".into(), true);
        assert_eq!(ws.poll(), Some(Event::Close { code: 3000, reason: "bye".into(), clean: true }));
        assert!(book(|b| b.deleted.contains(&h)));
        drop(ws);
    }

    #[test]
    fn what_a_page_cannot_do_is_refused() {
        let mut r = req("wss://h/");
        r.headers = vec![("Authorization".into(), "x".into())];
        assert!(matches!(open(r, Options::default()), Err(Refusal::Unavailable(_))));
        let o = Options { ca_file: "/x.pem".into(), ..Options::default() };
        assert!(matches!(open(req("wss://h/"), o), Err(Refusal::Unavailable(_))));
        #[cfg(feature = "net")]
        {
            let o = Options { proxy: Some(crate::stream::socks5::Proxy::new("p", 1080)), ..Options::default() };
            assert!(matches!(open(req("wss://h/"), o), Err(Refusal::Unavailable(_))));
        }
        book(|b| b.unsupported = true);
        assert!(matches!(open(req("wss://h/"), Options::default()), Err(Refusal::Unavailable(_))));
        book(|b| b.unsupported = false);
    }

    #[test]
    fn a_connect_that_does_not_open_fails_by_the_timer_or_the_close() {
        let ws = open(req("ws://h/"), Options { timeout: Some(Duration::from_millis(250)), ..Options::default() }).unwrap();
        let (ud, h) = last();
        assert_eq!(book(|b| b.timers.last().unwrap().1), 250.0);
        on_timer(ud);
        assert!(matches!(ws.poll(), Some(Event::Failed { kind: FailKind::Timeout, .. })));
        assert!(book(|b| b.deleted.contains(&h)));
        on_open(ud, h);
        assert_eq!(ws.poll(), None, "nothing after the end");
        let ws = open(req("ws://h/"), Options::default()).unwrap();
        let (ud, h) = last();
        on_close(ud, h, 1006, String::new(), false);
        assert!(matches!(ws.poll(), Some(Event::Failed { kind: FailKind::Io, .. })));
    }

    #[test]
    fn a_large_message_and_an_unanswered_close_end_the_connection() {
        let ws = open(req("ws://h/"), Options::default()).unwrap();
        let (ud, h) = last();
        on_open(ud, h);
        let _ = ws.poll();
        on_message(ud, h, &vec![0; MAX_MESSAGE + 1], false);
        assert!(book(|b| b.closed.contains(&(h, 1009, "message too big".into()))));
        assert!(matches!(ws.poll(), Some(Event::Error(_))));
        assert!(matches!(ws.poll(), Some(Event::Close { code: 1009, clean: false, .. })));

        let ws = open(req("ws://h/"), Options::default()).unwrap();
        let (ud, h) = last();
        on_open(ud, h);
        let _ = ws.poll();
        ws.close(1000, "").unwrap();
        on_timer(ud);
        assert!(matches!(ws.poll(), Some(Event::Close { code: 1006, clean: false, .. })));

        let ws = open(req("ws://h/"), Options::default()).unwrap();
        let (ud, h) = last();
        on_open(ud, h);
        let _ = ws.poll();
        on_close(ud, h, 1006, String::new(), false);
        assert!(matches!(ws.poll(), Some(Event::Error(_))));
        assert!(matches!(ws.poll(), Some(Event::Close { code: 1006, clean: false, .. })));
    }
}
