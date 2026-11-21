//! The stream core's TLS and WebSocket relay: the server end of a test of
//! the stream core (`tacky_stream_*`) and of an XMPP session over it, where
//! a test's own server cannot speak TLS (the design of 2026-10-07, §4.3).
//! Not shipped anywhere; an example, beside tls_test_server.rs, so that
//! rcgen, tungstenite's server half and rustls's stay dev-dependencies.
//! Host-neutral: a suite in any language starts it through a pipe.
//!
//! ```text
//! stream-relay --mode plain|starttls|direct|ws|wss (--echo | --peer HOST:PORT)
//!              [--cert PATH] [--name NAME]... [--domain DOMAIN] [--tls12] [--expired] [--inject]
//! ```
//!
//! Listens on 127.0.0.1, an ephemeral port, and prints `port N` on stdout;
//! with `--cert`, first writes its certificate as PEM to PATH (valid for
//! `localhost`, `127.0.0.1` and every `--name`; `--expired`, only through
//! 2020). Exits when stdin ends. Every connection is served on a thread of
//! its own:
//!
//! | mode | the client's side |
//! |---|---|
//! | `plain` | TCP; a header is answered with a header and empty features |
//! | `starttls` | TCP; the relay speaks RFC 6120's preamble itself (header, features with `<starttls/>`, `<proceed/>`) and upgrades |
//! | `direct` | TLS from the first byte (XEP-0368) |
//! | `ws`, `wss` | RFC 7395 over a WebSocket (subprotocol `xmpp`), `wss` under TLS |
//!
//! `--inject` (starttls) writes a stanza in the clear right behind
//! `<proceed/>`, in the same write. `--tls12` limits the TLS to 1.2 (the server then has no RFC 9266
//! exporter, only the TLS 1.2 one).
//!
//! **`--peer HOST:PORT`**: the plaintext after the TLS (and after the
//! preamble, in `starttls`) is forwarded to a plain TCP socket at
//! HOST:PORT, a peer the suite runs, and back. The relay first writes the
//! peer one line,
//!
//! ```text
//! relay transport=tcp|websocket tls=TLSv1.3|TLSv1.2|- exporter=HEX|- tls12-exporter=HEX|- end-point=HEX|-
//! ```
//!
//! (lower-case hex, `-` for what the connection has not), so the peer can
//! check `-PLUS` and `HT-*` proofs against the channel for real. Over a
//! WebSocket the client's frames reach the peer back to back, and the
//! peer's bytes are split into elements, one frame each (`<open/>` and
//! `<close/>` included).
//!
//! **`--echo`**: the relay is the server: it answers each header with a
//! header (`id` r1, r2, ...) and `<stream:features/>`, answers the client's
//! footer with its own and hangs up, and echoes every element back as it
//! read it, except these, in `https://ns.another.im/relay/0`:
//!
//! | element | what the relay does |
//! |---|---|
//! | `<drop/>` | cuts the connection (the client sees the server's EOF) |
//! | `<footer/>` | writes its stream footer, then goes on reading |
//! | `<restart/>` | answers `<restarted/>`, its next header and empty features in one write, and expects a new header from the client (an RFC 6120 restart whose header sits right behind the element asking for it) |
//! | `<burst n='N'/>` | N `<message xmlns='jabber:client' id='bI'/>`, in one write (or N frames) |
//! | `<big n='N'/>` | one `<message/>` whose `<body/>` holds N bytes |
//! | `<bottomless/>` | 200 nested `<a>` that never close |
//! | `<binding/>` | `<binding exporter='HEX' tls12-exporter='HEX' end-point='HEX'/>`, its view of the channel |
//! | `<garbage/>` | bytes that are not XML |
//! | `<wide n='N'/>` | one `<message/>` with N empty children |
//! | `<attrs n='N'/>` | one `<message/>` with N attributes (its `id` beside them) |
//! | `<ping/>` | a WebSocket Ping (on a WebSocket), then `<pinged/>` |

#![allow(missing_docs, missing_debug_implementations, dead_code, clippy::indexing_slicing)]

use std::io::{Read, Write};
use std::net::{Shutdown, SocketAddr, TcpListener, TcpStream};
use std::sync::Arc;
use std::time::{Duration, Instant};

use minidom::Element;
use rustls::pki_types::{CertificateDer, PrivateKeyDer};
use rustls::{ServerConfig, ServerConnection, StreamOwned};
use tacky_core::stream::xml::{Framing, Incoming, NS_FRAMING, NS_STREAM, Reader};

/// The relay's own commands, in echo mode.
pub const NS_RELAY: &str = "https://ns.another.im/relay/0";
const NS_TLS: &str = "urn:ietf:params:xml:ns:xmpp-tls";

/// How the client's side is set up.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Plain,
    StartTls,
    Direct,
    Ws,
    Wss,
}

impl Mode {
    fn parse(s: &str) -> Option<Mode> {
        Some(match s {
            "plain" => Mode::Plain,
            "starttls" => Mode::StartTls,
            "direct" => Mode::Direct,
            "ws" => Mode::Ws,
            "wss" => Mode::Wss,
            _ => return None,
        })
    }

    fn websocket(self) -> bool {
        matches!(self, Mode::Ws | Mode::Wss)
    }

    fn framing(self) -> Framing {
        if self.websocket() { Framing::Framed } else { Framing::Open }
    }
}

/// Where the plaintext goes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Target {
    Echo,
    Peer(SocketAddr),
}

/// What [`spawn`] runs.
#[derive(Debug, Clone)]
pub struct RelayConfig {
    pub mode: Mode,
    pub target: Target,
    pub names: Vec<String>,
    pub domain: String,
    pub tls12: bool,
    pub expired: bool,
    /// STARTTLS: write a stanza in the clear right behind `<proceed/>`, in
    /// the same write (`--inject`), the injection a client must not read
    /// as its secured stream.
    pub inject: bool,
}

impl RelayConfig {
    pub fn echo(mode: Mode) -> Self {
        Self { mode, target: Target::Echo, names: Vec::new(), domain: "localhost".into(), tls12: false, expired: false, inject: false }
    }
}

/// A running relay.
#[derive(Debug)]
pub struct Relay {
    pub port: u16,
    /// The certificate, PEM.
    pub cert_pem: String,
    /// The certificate, DER.
    pub cert_der: Vec<u8>,
}

pub fn pem_of(der: &[u8]) -> String {
    use base64::Engine as _;
    let b64 = base64::engine::general_purpose::STANDARD.encode(der);
    let mut pem = String::from("-----BEGIN CERTIFICATE-----\n");
    for line in b64.as_bytes().chunks(64) {
        pem.push_str(std::str::from_utf8(line).unwrap_or_default());
        pem.push('\n');
    }
    pem.push_str("-----END CERTIFICATE-----\n");
    pem
}

/// Start a relay on an ephemeral port; its threads live as long as the
/// process.
pub fn spawn(cfg: RelayConfig) -> Relay {
    let mut names = vec!["localhost".to_owned()];
    names.extend(cfg.names.iter().cloned());
    let mut params = rcgen::CertificateParams::new(names).expect("certificate names");
    params.subject_alt_names.push(rcgen::SanType::IpAddress(std::net::IpAddr::from([127, 0, 0, 1])));
    params.distinguished_name.push(rcgen::DnType::CommonName, "stream-relay");
    if cfg.expired {
        params.not_before = rcgen::date_time_ymd(2019, 1, 1);
        params.not_after = rcgen::date_time_ymd(2020, 1, 1);
    }
    let key = rcgen::KeyPair::generate().expect("key");
    let cert = params.self_signed(&key).expect("certificate");
    let cert_der = cert.der().to_vec();
    let chain = vec![CertificateDer::from(cert_der.clone())];
    let key = PrivateKeyDer::try_from(key.serialize_der()).expect("key der");
    let builder = if cfg.tls12 {
        ServerConfig::builder_with_protocol_versions(&[&rustls::version::TLS12])
    } else {
        ServerConfig::builder()
    };
    let server = Arc::new(builder.with_no_client_auth().with_single_cert(chain, key).expect("server config"));
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
    let port = listener.local_addr().expect("local addr").port();
    let shared = Arc::new(Ctx { cfg, server, cert_der: cert_der.clone() });
    std::thread::spawn(move || {
        for tcp in listener.incoming().flatten() {
            let ctx = shared.clone();
            std::thread::spawn(move || {
                let _ = serve(&ctx, tcp);
            });
        }
    });
    Relay { port, cert_pem: pem_of(&cert_der), cert_der }
}

struct Ctx {
    cfg: RelayConfig,
    server: Arc<ServerConfig>,
    cert_der: Vec<u8>,
}

// ---------------------------------------------------------------------------
// Sockets

enum Bytes {
    Plain(TcpStream),
    Tls(Box<StreamOwned<ServerConnection, TcpStream>>),
}

impl Bytes {
    fn tcp(&self) -> &TcpStream {
        match self {
            Self::Plain(s) => s,
            Self::Tls(s) => s.get_ref(),
        }
    }
}

impl Read for Bytes {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        match self {
            Self::Plain(s) => s.read(buf),
            Self::Tls(s) => s.read(buf),
        }
    }
}

impl Write for Bytes {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        match self {
            Self::Plain(s) => s.write(buf),
            Self::Tls(s) => s.write(buf),
        }
    }
    fn flush(&mut self) -> std::io::Result<()> {
        match self {
            Self::Plain(s) => s.flush(),
            Self::Tls(s) => s.flush(),
        }
    }
}

enum Sock {
    Bytes(Bytes),
    Ws(Box<tungstenite::WebSocket<Bytes>>),
}

fn would_block(e: &std::io::Error) -> bool {
    matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut)
}

impl Sock {
    fn tcp(&self) -> &TcpStream {
        match self {
            Self::Bytes(b) => b.tcp(),
            Self::Ws(ws) => ws.get_ref().tcp(),
        }
    }

    fn tls(&self) -> Option<&ServerConnection> {
        let b = match self {
            Self::Bytes(b) => b,
            Self::Ws(ws) => ws.get_ref(),
        };
        match b {
            Bytes::Tls(s) => Some(&s.conn),
            Bytes::Plain(_) => None,
        }
    }

    /// Append what arrived; `Ok(false)` at the end of the stream, `Ok(true)`
    /// otherwise (nothing appended when the read timed out).
    fn read(&mut self, out: &mut Vec<u8>) -> std::io::Result<bool> {
        match self {
            Self::Bytes(b) => {
                let mut chunk = [0u8; 16384];
                match b.read(&mut chunk) {
                    Ok(0) => Ok(false),
                    Ok(n) => {
                        out.extend_from_slice(&chunk[..n]);
                        Ok(true)
                    }
                    Err(e) if would_block(&e) => Ok(true),
                    Err(e) if e.kind() == std::io::ErrorKind::UnexpectedEof => Ok(false),
                    Err(e) => Err(e),
                }
            }
            Self::Ws(ws) => match ws.read() {
                Ok(tungstenite::Message::Text(t)) => {
                    out.extend_from_slice(t.as_bytes());
                    Ok(true)
                }
                Ok(tungstenite::Message::Binary(b)) => {
                    out.extend_from_slice(&b);
                    Ok(true)
                }
                Ok(tungstenite::Message::Close(_)) => Ok(false),
                Ok(_) => Ok(true),
                Err(tungstenite::Error::Io(e)) if would_block(&e) => Ok(true),
                Err(tungstenite::Error::ConnectionClosed | tungstenite::Error::AlreadyClosed) => Ok(false),
                Err(tungstenite::Error::Io(e)) => Err(e),
                Err(e) => Err(std::io::Error::other(e.to_string())),
            },
        }
    }

    /// Write: one frame over a WebSocket, so one element.
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<()> {
        match self {
            Self::Bytes(b) => {
                b.write_all(bytes)?;
                b.flush()
            }
            Self::Ws(ws) => ws
                .send(tungstenite::Message::Text(String::from_utf8_lossy(bytes).into_owned().into()))
                .map_err(|e| std::io::Error::other(e.to_string())),
        }
    }

    fn shutdown(&self) {
        let _ = self.tcp().shutdown(Shutdown::Both);
    }
}

/// Drive a server handshake to its end on a blocking socket.
fn handshake(conn: &mut ServerConnection, tcp: &mut TcpStream) -> std::io::Result<()> {
    let deadline = Instant::now() + Duration::from_secs(10);
    while conn.is_handshaking() {
        if Instant::now() > deadline {
            return Err(std::io::Error::new(std::io::ErrorKind::TimedOut, "tls handshake stalled"));
        }
        if conn.wants_write() {
            conn.write_tls(tcp)?;
            continue;
        }
        match conn.read_tls(tcp) {
            Ok(0) => return Err(std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "client went away")),
            Ok(_) => {
                conn.process_new_packets().map_err(|e| std::io::Error::other(e.to_string()))?;
            }
            Err(e) if would_block(&e) => {}
            Err(e) => return Err(e),
        }
    }
    while conn.wants_write() {
        conn.write_tls(tcp)?;
    }
    Ok(())
}

fn wrap_tls(ctx: &Ctx, mut tcp: TcpStream) -> std::io::Result<Bytes> {
    let mut conn = ServerConnection::new(ctx.server.clone()).map_err(|e| std::io::Error::other(e.to_string()))?;
    handshake(&mut conn, &mut tcp)?;
    Ok(Bytes::Tls(Box::new(StreamOwned::new(conn, tcp))))
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

/// The channel as the server sees it: (TLS version, exporter, TLS 1.2
/// exporter, end-point), hex, "" for what it has not.
fn channel(ctx: &Ctx, sock: &Sock) -> (String, String, String, String) {
    let Some(conn) = sock.tls() else { return (String::new(), String::new(), String::new(), String::new()) };
    let mut out = [0u8; 32];
    // RFC 9266's zero-length context, as the servers give it (under TLS 1.2
    // the form without one is another value).
    let exported = conn.export_keying_material(&mut out, b"EXPORTER-Channel-Binding", Some(&[])).is_ok();
    let v13 = conn.protocol_version() == Some(rustls::ProtocolVersion::TLSv1_3);
    let version = if v13 { "TLSv1.3" } else { "TLSv1.2" };
    let (e13, e12) = match (exported, v13) {
        (true, true) => (hex(&out), String::new()),
        (true, false) => (String::new(), hex(&out)),
        _ => (String::new(), String::new()),
    };
    (version.into(), e13, e12, hex(&tacky_core::stream::certtrust::tls_server_end_point(&ctx.cert_der).unwrap_or_default()))
}

// ---------------------------------------------------------------------------
// Serving one connection

fn header(framing: Framing, domain: &str, id: u32, content_ns: &str) -> String {
    match framing {
        Framing::Open => format!(
            "<?xml version='1.0'?><stream:stream from='{domain}' id='r{id}' version='1.0' xmlns='{content_ns}' xmlns:stream='{NS_STREAM}'>"
        ),
        Framing::Framed => format!("<open xmlns='{NS_FRAMING}' from='{domain}' id='r{id}' version='1.0'/>"),
    }
}

fn features(framing: Framing, inner: &str) -> String {
    match framing {
        Framing::Framed => format!("<stream:features xmlns:stream='{NS_STREAM}'>{inner}</stream:features>"),
        Framing::Open => format!("<stream:features>{inner}</stream:features>"),
    }
}

fn footer(framing: Framing) -> String {
    match framing {
        Framing::Framed => format!("<close xmlns='{NS_FRAMING}'/>"),
        Framing::Open => "</stream:stream>".into(),
    }
}

fn serve(ctx: &Ctx, tcp: TcpStream) -> std::io::Result<()> {
    let _ = tcp.set_nodelay(true);
    tcp.set_read_timeout(Some(Duration::from_secs(10)))?;
    let mode = ctx.cfg.mode;
    let bytes = match mode {
        Mode::Plain | Mode::StartTls | Mode::Ws => Bytes::Plain(tcp),
        Mode::Direct | Mode::Wss => wrap_tls(ctx, tcp)?,
    };
    let mut sock = if mode.websocket() {
        let ws = tungstenite::accept_hdr(
            bytes,
            |_req: &tungstenite::handshake::server::Request, mut res: tungstenite::handshake::server::Response| {
                res.headers_mut().insert("Sec-WebSocket-Protocol", tungstenite::http::HeaderValue::from_static("xmpp"));
                Ok(res)
            },
        )
        .map_err(|e| std::io::Error::other(e.to_string()))?;
        Sock::Ws(Box::new(ws))
    } else {
        Sock::Bytes(bytes)
    };
    if mode == Mode::StartTls {
        sock = preamble(ctx, sock)?;
    }
    sock.tcp().set_read_timeout(Some(Duration::from_millis(10)))?;
    match ctx.cfg.target {
        Target::Echo => echo(ctx, sock),
        Target::Peer(addr) => forward(ctx, sock, addr),
    }
}

/// RFC 6120 §5 on the server's side, to `<proceed/>` and the handshake.
fn preamble(ctx: &Ctx, mut sock: Sock) -> std::io::Result<Sock> {
    let mut reader = Reader::new(Framing::Open);
    let mut buf = Vec::new();
    loop {
        buf.clear();
        if !sock.read(&mut buf)? {
            return Err(std::io::Error::other("the client left during STARTTLS"));
        }
        reader.feed(&buf);
        while let Some(item) = reader.next().map_err(|e| std::io::Error::other(e.to_string()))? {
            match item {
                Incoming::Header(_) => {
                    let out = header(Framing::Open, &ctx.cfg.domain, 0, "jabber:client")
                        + &features(Framing::Open, &format!("<starttls xmlns='{NS_TLS}'><required/></starttls>"));
                    sock.write(out.as_bytes())?;
                }
                Incoming::Stanza(el) if el.is("starttls", NS_TLS) => {
                    let mut proceed = format!("<proceed xmlns='{NS_TLS}'/>");
                    if ctx.cfg.inject {
                        proceed.push_str("<message xmlns='jabber:client' id='injected'/>");
                    }
                    sock.write(proceed.as_bytes())?;
                    let Sock::Bytes(Bytes::Plain(tcp)) = sock else {
                        return Err(std::io::Error::other("STARTTLS on a socket that is not plain"));
                    };
                    return Ok(Sock::Bytes(wrap_tls(ctx, tcp)?));
                }
                _ => return Err(std::io::Error::other("unexpected input before TLS")),
            }
        }
    }
}

fn echo(ctx: &Ctx, mut sock: Sock) -> std::io::Result<()> {
    let framing = ctx.cfg.mode.framing();
    let mut reader = Reader::new(framing);
    let mut id = 0u32;
    // A header already went out ahead of the client's (`<restart/>`).
    let mut answered = false;
    let mut buf = Vec::new();
    loop {
        buf.clear();
        if !sock.read(&mut buf)? {
            sock.shutdown();
            return Ok(());
        }
        if buf.is_empty() {
            continue;
        }
        reader.feed(&buf);
        loop {
            let item = match reader.next() {
                Ok(Some(item)) => item,
                Ok(None) => break,
                Err(_) => {
                    sock.shutdown();
                    return Ok(());
                }
            };
            match item {
                Incoming::Header(h) => {
                    if std::mem::take(&mut answered) {
                        continue;
                    }
                    id += 1;
                    let ns = h.prefixes.get(&None).cloned().unwrap_or_else(|| "jabber:client".into());
                    let ns = if framing == Framing::Framed { "jabber:client".to_owned() } else { ns };
                    sock.write(header(framing, &ctx.cfg.domain, id, &ns).as_bytes())?;
                    sock.write(features(framing, "").as_bytes())?;
                }
                Incoming::Closed | Incoming::Redirect(_) => {
                    let _ = sock.write(footer(framing).as_bytes());
                    std::thread::sleep(Duration::from_millis(50));
                    sock.shutdown();
                    return Ok(());
                }
                Incoming::Stanza(el) if el.ns() == NS_RELAY => {
                    if !command(ctx, &mut sock, framing, &el, &mut id, &mut reader, &mut answered)? {
                        sock.shutdown();
                        return Ok(());
                    }
                }
                Incoming::Stanza(el) => {
                    sock.write(String::from(&el).as_bytes())?;
                }
            }
        }
    }
}

/// One of the relay's commands; false to hang up.
fn command(
    ctx: &Ctx,
    sock: &mut Sock,
    framing: Framing,
    el: &Element,
    id: &mut u32,
    reader: &mut Reader,
    answered: &mut bool,
) -> std::io::Result<bool> {
    let n = el.attr("n").and_then(|n| n.parse::<usize>().ok()).unwrap_or(1);
    match el.name() {
        "drop" => return Ok(false),
        "footer" => sock.write(footer(framing).as_bytes())?,
        "restart" => {
            *id += 1;
            let restarted = format!("<restarted xmlns='{NS_RELAY}'/>");
            match framing {
                Framing::Open => {
                    // A restart's header right behind the element that asked
                    // for it, in one write.
                    let all = restarted + &header(framing, &ctx.cfg.domain, *id, "jabber:client") + &features(framing, "");
                    sock.write(all.as_bytes())?;
                    reader.restart();
                    *answered = true;
                }
                Framing::Framed => {
                    sock.write(restarted.as_bytes())?;
                    sock.write(header(framing, &ctx.cfg.domain, *id, "jabber:client").as_bytes())?;
                    sock.write(features(framing, "").as_bytes())?;
                    *answered = true;
                }
            }
        }
        "burst" => {
            let one = |i: usize| format!("<message xmlns='jabber:client' id='b{i}'/>");
            if framing == Framing::Framed {
                for i in 0..n {
                    sock.write(one(i).as_bytes())?;
                }
            } else {
                let all: String = (0..n).map(one).collect();
                sock.write(all.as_bytes())?;
            }
        }
        "big" => {
            let body = "x".repeat(n);
            sock.write(format!("<message xmlns='jabber:client' id='big'><body>{body}</body></message>").as_bytes())?;
        }
        "bottomless" => {
            let deep = format!("<a xmlns='{NS_RELAY}'>") + &"<a>".repeat(199);
            sock.write(deep.as_bytes())?;
        }
        "deep" => {
            let (open, close) = ("<a>".repeat(n), "</a>".repeat(n));
            sock.write(format!("<message xmlns='jabber:client' id='deep'>{open}{close}</message>").as_bytes())?;
        }
        "garbage" => sock.write(b"<<<&&&not xml")?,
        "wide" => {
            let kids = "<x/>".repeat(n);
            sock.write(format!("<message xmlns='jabber:client' id='wide'>{kids}</message>").as_bytes())?;
        }
        "attrs" => {
            let attrs: String = (0..n).map(|i| format!(" a{i}='v'")).collect();
            sock.write(format!("<message xmlns='jabber:client' id='attrs'{attrs}/>").as_bytes())?;
        }
        "ping" => {
            if let Sock::Ws(ws) = sock {
                ws.send(tungstenite::Message::Ping(b"relay".to_vec().into())).map_err(|e| std::io::Error::other(e.to_string()))?;
            }
            sock.write(format!("<pinged xmlns='{NS_RELAY}'/>").as_bytes())?;
        }
        "binding" => {
            let (_, e13, e12, ep) = channel(ctx, sock);
            let reply = format!("<binding xmlns='{NS_RELAY}' exporter='{e13}' tls12-exporter='{e12}' end-point='{ep}'/>");
            sock.write(reply.as_bytes())?;
        }
        _ => sock.write(String::from(el).as_bytes())?,
    }
    Ok(true)
}

fn forward(ctx: &Ctx, mut sock: Sock, addr: SocketAddr) -> std::io::Result<()> {
    let mut peer = TcpStream::connect(addr)?;
    let _ = peer.set_nodelay(true);
    let (version, e13, e12, ep) = channel(ctx, &sock);
    let dash = |s: &str| if s.is_empty() { "-".to_owned() } else { s.to_owned() };
    let transport = if ctx.cfg.mode.websocket() { "websocket" } else { "tcp" };
    let line = format!(
        "relay transport={transport} tls={} exporter={} tls12-exporter={} end-point={}\n",
        dash(&version),
        dash(&e13),
        dash(&e12),
        dash(&ep)
    );
    peer.write_all(line.as_bytes())?;
    peer.set_read_timeout(Some(Duration::from_millis(10)))?;
    let framed = ctx.cfg.mode.websocket();
    let mut split = Reader::new(Framing::Framed);
    let mut buf = Vec::new();
    let mut chunk = [0u8; 16384];
    loop {
        buf.clear();
        if !sock.read(&mut buf)? {
            let _ = peer.shutdown(Shutdown::Both);
            return Ok(());
        }
        if !buf.is_empty() {
            peer.write_all(&buf)?;
        }
        match peer.read(&mut chunk) {
            Ok(0) => {
                sock.shutdown();
                return Ok(());
            }
            Ok(n) if framed => {
                split.feed(&chunk[..n]);
                while let Some(item) = split.next().map_err(|e| std::io::Error::other(e.to_string()))? {
                    let frame = match item {
                        Incoming::Header(h) | Incoming::Stanza(h) => String::from(&h),
                        Incoming::Closed => footer(Framing::Framed),
                        Incoming::Redirect(uri) => format!("<close xmlns='{NS_FRAMING}' see-other-uri='{uri}'/>"),
                    };
                    sock.write(frame.as_bytes())?;
                }
            }
            Ok(n) => sock.write(&chunk[..n])?,
            Err(e) if would_block(&e) => {}
            Err(e) => return Err(e),
        }
    }
}

fn usage() -> ! {
    eprintln!(
        "usage: stream-relay --mode plain|starttls|direct|ws|wss (--echo | --peer HOST:PORT) \
         [--cert PATH] [--name NAME]... [--domain DOMAIN] [--tls12] [--expired] [--inject]"
    );
    std::process::exit(2);
}

fn main() {
    let mut mode = None;
    let mut target = None;
    let mut cert_path = None;
    let mut cfg = RelayConfig::echo(Mode::Plain);
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        match a.as_str() {
            "--mode" => mode = Some(Mode::parse(&args.next().unwrap_or_else(|| usage())).unwrap_or_else(|| usage())),
            "--echo" => target = Some(Target::Echo),
            "--peer" => {
                let addr = args.next().unwrap_or_else(|| usage());
                let addr = std::net::ToSocketAddrs::to_socket_addrs(&addr)
                    .ok()
                    .and_then(|mut a| a.next())
                    .unwrap_or_else(|| usage());
                target = Some(Target::Peer(addr));
            }
            "--cert" => cert_path = Some(args.next().unwrap_or_else(|| usage())),
            "--name" => cfg.names.push(args.next().unwrap_or_else(|| usage())),
            "--domain" => cfg.domain = args.next().unwrap_or_else(|| usage()),
            "--tls12" => cfg.tls12 = true,
            "--expired" => cfg.expired = true,
            "--inject" => cfg.inject = true,
            _ => usage(),
        }
    }
    cfg.mode = mode.unwrap_or_else(|| usage());
    cfg.target = target.unwrap_or_else(|| usage());
    let relay = spawn(cfg);
    if let Some(p) = cert_path {
        std::fs::write(&p, &relay.cert_pem).expect("write the certificate");
    }
    println!("port {}", relay.port);
    let _ = std::io::stdout().flush();
    // The end of stdin is the end of the relay.
    let mut sink = Vec::new();
    let _ = std::io::stdin().lock().read_to_end(&mut sink);
}
