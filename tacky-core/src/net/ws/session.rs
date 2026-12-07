//! The client half of a WebSocket over any byte stream, tungstenite's: the
//! Upgrade ([`handshake`]), then [`Session`], which turns the host's
//! commands into frames and the server's frames into [`Event`]s, and ends
//! the connection the one way the module documentation promises (an
//! optional [`Event::Error`], then one [`Event::Close`]). The native
//! backend runs it over a non-blocking socket; the fuzz target over bytes
//! in memory ([`Session::raw`]).

use std::io::{ErrorKind, Read, Write};

use tungstenite::protocol::frame::coding::CloseCode;
use tungstenite::protocol::{CloseFrame, Role, WebSocket, WebSocketConfig};

use super::{Command, Event, FailKind, MAX_MESSAGE, Message, Request, Target};

/// tungstenite's limits: a message or frame past [`MAX_MESSAGE`] is refused
/// before it is buffered, rather than at its 64 MiB default.
pub fn config() -> WebSocketConfig {
    WebSocketConfig::default().max_message_size(Some(MAX_MESSAGE)).max_frame_size(Some(MAX_MESSAGE))
}

/// The Upgrade request for `req` (checked, `t` its URL taken apart).
pub fn request(req: &Request, t: &Target) -> Result<tungstenite::http::Request<()>, String> {
    let mut b = tungstenite::http::Request::builder()
        .uri(req.url.as_str())
        .header("Host", t.authority.as_str())
        .header("Connection", "Upgrade")
        .header("Upgrade", "websocket")
        .header("Sec-WebSocket-Version", "13")
        .header("Sec-WebSocket-Key", tungstenite::handshake::client::generate_key());
    if !req.protocols.is_empty() {
        b = b.header("Sec-WebSocket-Protocol", req.protocols.join(", "));
    }
    for (name, value) in &req.headers {
        b = b.header(name.as_str(), value.as_str());
    }
    b.body(()).map_err(|e| format!("bad request: {e}"))
}

/// Whether an I/O error is TLS's (rustls hands its failures up as
/// `InvalidData` with its own error inside).
fn is_tls(e: &std::io::Error) -> bool {
    e.get_ref().is_some_and(|i| i.downcast_ref::<rustls::Error>().is_some())
}

/// The reason an I/O error gives, in words.
fn io_words(e: &std::io::Error) -> String {
    match e.get_ref() {
        Some(inner) => inner.to_string(),
        None => e.to_string(),
    }
}

/// Run the Upgrade over `stream` (blocking; its bound is the caller's):
/// the socket and the subprotocol the server chose, or why not.
pub fn handshake<S: Read + Write>(req: &Request, t: &Target, stream: S) -> Result<(WebSocket<S>, String), (FailKind, String)> {
    let request = request(req, t).map_err(|e| (FailKind::Io, e))?;
    match tungstenite::client::client_with_config(request, stream, Some(config())) {
        Ok((ws, response)) => {
            let protocol = response
                .headers()
                .get("Sec-WebSocket-Protocol")
                .and_then(|v| v.to_str().ok())
                .unwrap_or("")
                .to_owned();
            Ok((ws, protocol))
        }
        // A read or write that timed out is WouldBlock to tungstenite, which
        // reports it as a handshake to resume; nothing resumes it.
        Err(tungstenite::HandshakeError::Interrupted(_)) => Err((FailKind::Timeout, "no answer to the upgrade in time".into())),
        Err(tungstenite::HandshakeError::Failure(e)) => Err(handshake_failure(e)),
    }
}

fn handshake_failure(e: tungstenite::Error) -> (FailKind, String) {
    use tungstenite::Error as E;
    match e {
        E::Http(resp) => {
            let s = resp.status();
            (FailKind::Handshake, format!("the server answered {} {}", s.as_u16(), s.canonical_reason().unwrap_or("")).trim_end().to_owned())
        }
        E::Io(e) if is_tls(&e) => (FailKind::Tls, format!("tls: {}", io_words(&e))),
        E::Io(e) if matches!(e.kind(), ErrorKind::TimedOut | ErrorKind::WouldBlock) => (FailKind::Timeout, "no answer to the upgrade in time".into()),
        E::Io(e) if e.kind() == ErrorKind::UnexpectedEof => (FailKind::Handshake, "the server hung up before answering the upgrade".into()),
        E::Io(e) => (FailKind::Io, io_words(&e)),
        E::Tls(e) => (FailKind::Tls, format!("tls: {e}")),
        E::Protocol(e) => (FailKind::Handshake, e.to_string()),
        E::Capacity(e) => (FailKind::Handshake, format!("the upgrade's answer: {e}")),
        e => (FailKind::Handshake, e.to_string()),
    }
}

/// What one [`Session::pump`] left.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Pumped {
    /// Frames wait for the socket to take them: wait for it to be writable.
    pub want_write: bool,
    /// Everything taken so far is on the wire.
    pub flushed: bool,
    /// The server's close frame came: the host may send nothing more.
    pub peer_closed: bool,
    /// The connection is over; its last events are out.
    pub ended: bool,
    /// The read stopped on its budget or its room, not on an empty
    /// socket: what tungstenite or TLS holds already no poll announces,
    /// so read again before waiting.
    pub more: bool,
}

/// A WebSocket after its Upgrade.
#[derive(Debug)]
pub struct Session<S> {
    ws: WebSocket<S>,
    /// The server's close frame: its code and reason.
    peer_close: Option<(u16, String)>,
    /// We sent ours.
    sent_close: bool,
    ended: bool,
}

/// How a failure ends the connection: the code the Close reports, and
/// whether a close frame is sent to the server first.
enum Fatal {
    /// The socket or TLS failed, or the server hung up without a frame:
    /// 1006, nothing sent.
    Abnormal(String),
    /// The server broke the protocol (1002), sent text that is not UTF-8
    /// (1007), or a message past the bound (1009): that code sent.
    Violation(u16, String),
}

impl<S: Read + Write> Session<S> {
    /// After [`handshake`].
    pub fn new(ws: WebSocket<S>) -> Self {
        Session { ws, peer_close: None, sent_close: false, ended: false }
    }

    /// A client over `stream` with no Upgrade, the frames from the first
    /// byte (the fuzz target's).
    pub fn raw(stream: S) -> Self {
        Self::new(WebSocket::from_raw_socket(stream, Role::Client, Some(config())))
    }

    /// The stream.
    pub fn get_ref(&self) -> &S {
        self.ws.get_ref()
    }

    /// The stream, mutable.
    pub fn get_mut(&mut self) -> &mut S {
        self.ws.get_mut()
    }

    /// Whether the connection is over.
    pub fn ended(&self) -> bool {
        self.ended
    }

    /// Whether the server's close frame came.
    pub fn peer_closed(&self) -> bool {
        self.peer_close.is_some()
    }

    /// Hand `commands` to the socket, read what is there when `read`
    /// (until the socket would block, `budget` messages, or events that
    /// weigh `room` bytes: the host's room under its input bound, checked
    /// after each message so one message at most goes past it), and
    /// flush. Events go to `out`.
    pub fn pump(&mut self, commands: Vec<Command>, read: bool, budget: usize, room: usize, out: &mut Vec<Event>) -> Pumped {
        if self.ended {
            return Pumped { ended: true, ..Pumped::default() };
        }
        for c in commands {
            let r = match c {
                // The server's frame came first: what the host sent behind it
                // has nowhere to go (tungstenite refuses it), and the end is
                // on its way.
                Command::Send(_) | Command::Ping(_) if self.peer_close.is_some() || self.sent_close => continue,
                Command::Send(Message::Text(t)) => self.ws.write(tungstenite::Message::text(t)),
                Command::Send(Message::Binary(b)) => self.ws.write(tungstenite::Message::binary(b)),
                Command::Ping(p) => self.ws.write(tungstenite::Message::Ping(p.into())),
                Command::Close(..) if self.peer_close.is_some() || self.sent_close => continue,
                Command::Close(code, reason) => {
                    self.sent_close = true;
                    self.ws.close(Some(CloseFrame { code: CloseCode::from(code), reason: reason.into() }))
                }
            };
            if let Err(e) = r
                && let Some(()) = self.failed(e, out)
            {
                return self.result(false);
            }
        }
        let mut more = false;
        if read {
            let mut n = 0;
            let mut weight = 0usize;
            loop {
                if n >= budget || weight >= room {
                    more = true;
                    break;
                }
                match self.ws.read() {
                    Ok(m) => {
                        n += 1;
                        weight = weight.saturating_add(match &m {
                            tungstenite::Message::Text(t) => t.len(),
                            tungstenite::Message::Binary(b) | tungstenite::Message::Pong(b) => b.len(),
                            _ => 0,
                        });
                        match m {
                            tungstenite::Message::Text(t) => out.push(Event::Text(t.as_str().to_owned())),
                            tungstenite::Message::Binary(b) => out.push(Event::Binary(b.to_vec())),
                            tungstenite::Message::Pong(p) => out.push(Event::Pong(p.to_vec())),
                            // Answered by tungstenite, written by the flush below.
                            tungstenite::Message::Ping(_) => {}
                            tungstenite::Message::Close(f) => {
                                self.peer_close = Some(match f {
                                    Some(f) => (u16::from(f.code), f.reason.as_str().to_owned()),
                                    None => (1005, String::new()),
                                });
                            }
                            tungstenite::Message::Frame(_) => {}
                        }
                    }
                    Err(e) => {
                        if self.failed(e, out).is_some() {
                            return self.result(false);
                        }
                        break;
                    }
                }
            }
        }
        let mut p = match self.ws.flush() {
            Ok(()) => self.result(true),
            Err(e) => {
                let _ = self.failed(e, out);
                self.result(false)
            }
        };
        p.more = more && !p.ended;
        p
    }

    fn result(&self, flushed: bool) -> Pumped {
        Pumped {
            want_write: !self.ended && !flushed,
            flushed,
            peer_closed: self.peer_close.is_some(),
            ended: self.ended,
            more: false,
        }
    }

    /// The close handshake ran out of time ([`super::CLOSE_WAIT`]): the end
    /// as it stands.
    pub fn expire(&mut self, out: &mut Vec<Event>) {
        if self.ended {
            return;
        }
        self.ended = true;
        match self.peer_close.take() {
            // Both frames went: only the server's hang-up is missing.
            Some((code, reason)) => out.push(Event::Close { code, reason, clean: true }),
            None => out.push(Event::Close {
                code: 1006,
                reason: format!("no close frame from the server within {}s", super::CLOSE_WAIT.as_secs()),
                clean: false,
            }),
        }
    }

    /// The connection's socket failed under it from outside (a read the
    /// native thread made on its own, a poll): the end, abnormal.
    pub fn abort(&mut self, why: String, out: &mut Vec<Event>) {
        if !self.ended {
            self.end(Fatal::Abnormal(why), out);
        }
    }

    /// A tungstenite error met: `None` when it only means "not now"
    /// (WouldBlock), else the connection is over and its events are out.
    fn failed(&mut self, e: tungstenite::Error, out: &mut Vec<Event>) -> Option<()> {
        use tungstenite::Error as E;
        use tungstenite::error::{CapacityError, ProtocolError};
        let fatal = match e {
            E::Io(e) if e.kind() == ErrorKind::WouldBlock => return None,
            E::ConnectionClosed | E::AlreadyClosed => {
                self.ended = true;
                match self.peer_close.take() {
                    Some((code, reason)) => out.push(Event::Close { code, reason, clean: true }),
                    None => out.push(Event::Close { code: 1006, reason: String::new(), clean: false }),
                }
                return Some(());
            }
            // After the server's close frame, a hang-up is how a server ends
            // a closed connection.
            E::Protocol(ProtocolError::ResetWithoutClosingHandshake) | E::Io(_) if self.peer_close.is_some() => {
                self.ended = true;
                if let Some((code, reason)) = self.peer_close.take() {
                    out.push(Event::Close { code, reason, clean: true });
                }
                return Some(());
            }
            E::Protocol(ProtocolError::ResetWithoutClosingHandshake) => {
                Fatal::Abnormal("the server dropped the connection without a close frame".into())
            }
            E::Io(e) if e.kind() == ErrorKind::UnexpectedEof || e.kind() == ErrorKind::ConnectionReset => {
                Fatal::Abnormal("the server dropped the connection without a close frame".into())
            }
            E::Io(e) if is_tls(&e) => Fatal::Abnormal(format!("tls: {}", io_words(&e))),
            E::Io(e) => Fatal::Abnormal(io_words(&e)),
            E::Tls(e) => Fatal::Abnormal(format!("tls: {e}")),
            E::Capacity(CapacityError::MessageTooLong { size, max_size }) => {
                Fatal::Violation(1009, format!("a message of {size} bytes, past the bound of {max_size}"))
            }
            E::Capacity(e) => Fatal::Violation(1009, e.to_string()),
            E::Utf8(e) => Fatal::Violation(1007, format!("a text message that is not UTF-8: {e}")),
            E::Protocol(e) => Fatal::Violation(1002, format!("the server broke the protocol: {e}")),
            e => Fatal::Abnormal(e.to_string()),
        };
        self.end(fatal, out);
        Some(())
    }

    fn end(&mut self, fatal: Fatal, out: &mut Vec<Event>) {
        self.ended = true;
        match fatal {
            Fatal::Abnormal(why) => {
                out.push(Event::Error(why.clone()));
                out.push(Event::Close { code: 1006, reason: why, clean: false });
            }
            Fatal::Violation(code, why) => {
                // Said to the server once, on a best-effort write: the
                // connection ends here whatever it does.
                if !self.sent_close {
                    self.sent_close = true;
                    let reason = match code {
                        1009 => "message too big",
                        1007 => "invalid text",
                        _ => "protocol error",
                    };
                    let _ = self.ws.close(Some(CloseFrame { code: CloseCode::from(code), reason: reason.into() }));
                    let _ = self.ws.flush();
                }
                out.push(Event::Error(why.clone()));
                out.push(Event::Close { code, reason: why, clean: false });
            }
        }
    }
}
