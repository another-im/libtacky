//! The browser backend: the page's own WebSocket (Emscripten's
//! `emscripten/websocket.h`, the stream core's browser driver's), whose
//! callbacks queue the module's events and wake the host. The browser
//! dials, resolves, proxies and checks certificates itself and answers
//! pings itself; a page can send no ping and set no header, so those
//! options are refused here ([`Refusal::Unavailable`]), as are a proxy and
//! the trust options. The connect's timeout and the close's wait are the
//! page's timers.
//!
//! The callbacks run on the one thread there is, between the host's calls
//! or inside one of them (a browser may fail a socket from inside a send):
//! the connection's state is in cells and in [`Shared`], never borrowed
//! across a call into the page.

use std::cell::Cell;
use std::ffi::c_void;
use std::sync::Arc;

use super::{
    CLOSE_WAIT, DEFAULT_TIMEOUT, Event, FailKind, MAX_MESSAGE, Message, OUTPUT_CAP, Options, Phase, Refusal, Request, Shared,
    Target, WakeFn,
};

#[cfg(target_os = "emscripten")]
pub(super) mod sys;
#[cfg(test)]
pub(super) mod fake;

/// What the backend asks of the page; `sys::Emscripten` is the browser's,
/// `fake::Fake` the tests'.
pub(super) trait Page {
    /// Whether the page has WebSockets.
    fn supported() -> bool;
    /// A socket to `url` offering `protocols` (comma-separated, "" none), its
    /// callbacks carrying `ud`; the browser's handle.
    fn open(url: &str, protocols: &str, ud: *mut c_void) -> Result<i32, String>;
    /// The subprotocol the server chose.
    fn protocol(h: i32) -> String;
    /// One text frame.
    fn send_text(h: i32, text: &str) -> Result<(), String>;
    /// One binary frame.
    fn send_binary(h: i32, bytes: &[u8]) -> Result<(), String>;
    /// What the browser holds unsent (`bufferedAmount`).
    fn buffered(h: i32) -> usize;
    /// Start the close handshake.
    fn close(h: i32, code: u16, reason: &str);
    /// Close and release: no callback comes after it.
    fn delete(h: i32);
    /// A timer that calls [`on_timer`] with `ud` after `ms`; its id.
    fn timer(ms: f64, ud: *mut c_void) -> i32;
    /// Cancel a timer.
    fn clear_timer(id: i32);
}

/// The connection's state, where the callbacks find it (their `ud`).
#[derive(Debug)]
pub(super) struct Mailbox {
    shared: Arc<Shared>,
    handle: Cell<i32>,
    timer: Cell<Option<i32>>,
    secure: bool,
    port: u16,
    timeout_ms: f64,
    /// The page's close callback: (the page's handle) -> (). A plain fn so
    /// the callbacks can reach the page without a type parameter.
    hooks: Hooks,
}

#[derive(Debug, Clone, Copy)]
struct Hooks {
    protocol: fn(i32) -> String,
    close: fn(i32, u16, &str),
    delete: fn(i32),
    timer: fn(f64, *mut c_void) -> i32,
    clear_timer: fn(i32),
}

/// The handle's side.
#[derive(Debug)]
pub(super) struct Browser<P: Page> {
    mailbox: Box<Mailbox>,
    page: std::marker::PhantomData<P>,
}

impl<P: Page> Browser<P> {
    pub(super) fn open(req: Request, target: Target, opts: Options, wake: Option<WakeFn>) -> Result<Self, Refusal> {
        if !req.headers.is_empty() {
            return Err(Refusal::Unavailable("a page sets no header on a WebSocket".into()));
        }
        if opts.proxy.is_some() {
            return Err(Refusal::Unavailable("the browser's WebSocket goes through the browser's own proxy".into()));
        }
        if !opts.ca_file.is_empty() || !opts.overrides.is_empty() {
            return Err(Refusal::Unavailable("the browser checks the certificate itself".into()));
        }
        if !P::supported() {
            return Err(Refusal::Unavailable("this browser has no WebSocket".into()));
        }
        if req.url.contains('\0') || req.protocols.iter().any(|p| p.contains('\0')) {
            return Err(Refusal::Arg("a NUL in the URL".into()));
        }
        let mailbox = Box::new(Mailbox {
            shared: Shared::new(wake),
            handle: Cell::new(0),
            timer: Cell::new(None),
            secure: target.secure,
            port: target.port,
            timeout_ms: opts.timeout.unwrap_or(DEFAULT_TIMEOUT).as_secs_f64() * 1000.0,
            hooks: Hooks { protocol: P::protocol, close: P::close, delete: P::delete, timer: P::timer, clear_timer: P::clear_timer },
        });
        let ud = (&*mailbox as *const Mailbox).cast_mut().cast::<c_void>();
        let h = P::open(&req.url, &req.protocols.join(","), ud).map_err(Refusal::Io)?;
        mailbox.handle.set(h);
        mailbox.arm(mailbox.timeout_ms);
        Ok(Browser { mailbox, page: std::marker::PhantomData })
    }

    pub(super) fn send(&self, m: Message) -> Result<(), Refusal> {
        let mb = &self.mailbox;
        mb.open_now()?;
        let h = mb.handle.get();
        if P::buffered(h) + m.len() > OUTPUT_CAP {
            return Err(Refusal::Full(format!("{} bytes wait to be written", P::buffered(h))));
        }
        match m {
            Message::Text(t) if t.contains('\0') => Err(Refusal::Arg("a page sends no NUL in a text message".into())),
            Message::Text(t) => P::send_text(h, &t).map_err(Refusal::State),
            Message::Binary(b) => P::send_binary(h, &b).map_err(Refusal::State),
        }
    }

    pub(super) fn ping(&self, _payload: &[u8]) -> Result<(), Refusal> {
        Err(Refusal::Unavailable("a page sends no ping: the browser keeps the connection alive".into()))
    }

    pub(super) fn close(&self, code: u16, reason: &str) -> Result<(), Refusal> {
        let mb = &self.mailbox;
        mb.open_now()?;
        mb.shared.set_phase(Phase::Closing);
        mb.arm(CLOSE_WAIT.as_secs_f64() * 1000.0);
        (mb.hooks.close)(mb.handle.get(), code, reason);
        Ok(())
    }

    pub(super) fn poll(&self) -> Option<Event> {
        self.mailbox.shared.pop().0
    }
}

impl<P: Page> Drop for Browser<P> {
    fn drop(&mut self) {
        let mb = &self.mailbox;
        mb.shared.end();
        mb.disarm();
        let h = mb.handle.replace(0);
        if h > 0 {
            (mb.hooks.delete)(h);
        }
    }
}

impl Mailbox {
    fn open_now(&self) -> Result<(), Refusal> {
        match self.shared.phase() {
            Phase::Open => Ok(()),
            Phase::Connecting => Err(Refusal::State("not open yet".into())),
            Phase::Closing => Err(Refusal::State("closing".into())),
            Phase::Ended => Err(Refusal::State("the connection is over".into())),
        }
    }

    fn arm(&self, ms: f64) {
        self.disarm();
        let ud = (self as *const Mailbox).cast_mut().cast::<c_void>();
        self.timer.set(Some((self.hooks.timer)(ms, ud)));
    }

    fn disarm(&self) {
        if let Some(id) = self.timer.take() {
            (self.hooks.clear_timer)(id);
        }
    }

    /// The end: the socket released, the timer cancelled, `events` the last.
    fn finish(&self, events: Vec<Event>) {
        self.disarm();
        let h = self.handle.replace(0);
        if h > 0 {
            (self.hooks.delete)(h);
        }
        self.shared.push(events);
    }

    /// Whether a callback is about this mailbox's live socket.
    fn live(&self, h: i32) -> bool {
        h > 0 && self.handle.get() == h && !self.shared.gone() && self.shared.phase() != Phase::Ended
    }
}

/// # Safety (of the four below)
///
/// `ud` is a [`Mailbox`] the socket was registered with: alive until the
/// handle's drop, which deletes the socket (unregistering its callbacks)
/// and cancels its timer first.
fn mailbox<'a>(ud: *mut c_void) -> Option<&'a Mailbox> {
    // SAFETY: as above.
    unsafe { ud.cast::<Mailbox>().as_ref() }
}

pub(super) fn on_open(ud: *mut c_void, h: i32) {
    let Some(mb) = mailbox(ud) else { return };
    if !mb.live(h) || mb.shared.phase() != Phase::Connecting {
        return;
    }
    mb.disarm();
    mb.shared.set_phase(Phase::Open);
    mb.shared.push([Event::Open {
        protocol: (mb.hooks.protocol)(h),
        peer: String::new(),
        port: mb.port,
        tls: mb.secure,
        exception: false,
        pinned: false,
    }]);
}

pub(super) fn on_message(ud: *mut c_void, h: i32, bytes: &[u8], text: bool) {
    let Some(mb) = mailbox(ud) else { return };
    if !mb.live(h) {
        return;
    }
    if bytes.len() > MAX_MESSAGE {
        (mb.hooks.close)(h, 1009, "message too big");
        let why = format!("a message of {} bytes, past the bound of {MAX_MESSAGE}", bytes.len());
        mb.finish(vec![Event::Error(why.clone()), Event::Close { code: 1009, reason: why, clean: false }]);
        return;
    }
    let e = if text { Event::Text(String::from_utf8_lossy(bytes).into_owned()) } else { Event::Binary(bytes.to_vec()) };
    mb.shared.push([e]);
}

pub(super) fn on_error(ud: *mut c_void, h: i32) {
    // The browser says nothing of why, by design; its close event follows
    // and carries the end.
    let _ = (ud, h);
}

pub(super) fn on_close(ud: *mut c_void, h: i32, code: u16, reason: String, clean: bool) {
    let Some(mb) = mailbox(ud) else { return };
    if !mb.live(h) {
        return;
    }
    let events = if mb.shared.phase() == Phase::Connecting {
        vec![Event::Failed { kind: FailKind::Io, error: format!("the browser could not open the WebSocket ({code})") }]
    } else if clean {
        vec![Event::Close { code, reason, clean }]
    } else {
        let why = if reason.is_empty() { "the connection ended without a close frame".to_owned() } else { reason };
        vec![Event::Error(why.clone()), Event::Close { code, reason: why, clean }]
    };
    mb.finish(events);
}

pub(super) fn on_timer(ud: *mut c_void) {
    let Some(mb) = mailbox(ud) else { return };
    mb.timer.set(None);
    if mb.shared.gone() {
        return;
    }
    match mb.shared.phase() {
        Phase::Connecting => {
            let ms = mb.timeout_ms;
            mb.finish(vec![Event::Failed { kind: FailKind::Timeout, error: format!("no answer within {}s", ms / 1000.0) }]);
        }
        Phase::Closing => mb.finish(vec![Event::Close {
            code: 1006,
            reason: format!("no close frame from the server within {}s", CLOSE_WAIT.as_secs()),
            clean: false,
        }]),
        _ => {}
    }
}
