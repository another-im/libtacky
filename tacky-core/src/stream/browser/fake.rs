//! A stand-in for the page, for the browser stream's tests on the host:
//! sys.rs's three types with its signatures, recording what the stream asks
//! of the browser in a thread-local [`Page`] and letting a test play the
//! browser's part by calling the parent module's `on_*` callbacks with the
//! mailbox pointer the stream registered. The clock is the test's.

use std::cell::RefCell;
use std::ffi::{c_int, c_void};
use std::time::{Duration, Instant};

/// What the stream asked of the page, and how the page is to answer.
#[derive(Debug)]
pub(super) struct Page {
    next: c_int,
    /// Every socket opened, in order: its handle and URL.
    pub opened: Vec<(c_int, String)>,
    /// The mailbox the last socket, fetch or timer was registered with.
    pub ud: *mut c_void,
    /// Every frame sent: the socket and the text.
    pub sent: Vec<(c_int, String)>,
    /// Sockets closed and deleted (dropped).
    pub deleted: Vec<c_int>,
    /// Every GET started: its handle and URL.
    pub fetches: Vec<(c_int, String)>,
    /// Fetches aborted (dropped).
    pub aborted: Vec<c_int>,
    /// Timers set and not cleared: id and milliseconds.
    pub timers: Vec<(c_int, f64)>,
    /// URLs whose socket the browser refuses to create.
    pub refuse: Vec<String>,
    /// The browser refuses to start a GET.
    pub refuse_fetch: bool,
    /// The socket's failure is delivered from inside `send_text`, which
    /// then fails: the re-entrancy the module documentation is about.
    pub fail_on_send: bool,
    /// `send_text` fails without the socket saying anything first.
    pub refuse_send: bool,
    /// The socket's failure is delivered from inside `on_events` (a
    /// connection that failed before its handlers were registered).
    pub fail_on_register: bool,
    /// What `bufferedAmount` says.
    pub buffered: u64,
    origin: Instant,
    clock: Duration,
}

impl Default for Page {
    fn default() -> Self {
        Self {
            next: 0,
            opened: Vec::new(),
            ud: std::ptr::null_mut(),
            sent: Vec::new(),
            deleted: Vec::new(),
            fetches: Vec::new(),
            aborted: Vec::new(),
            timers: Vec::new(),
            refuse: Vec::new(),
            refuse_fetch: false,
            fail_on_send: false,
            refuse_send: false,
            fail_on_register: false,
            buffered: 0,
            origin: Instant::now(),
            clock: Duration::ZERO,
        }
    }
}

thread_local! {
    pub(super) static PAGE: RefCell<Page> = RefCell::new(Page::default());
}

/// Read or change the page.
pub(super) fn page<R>(f: impl FnOnce(&mut Page) -> R) -> R {
    PAGE.with(|p| f(&mut p.borrow_mut()))
}

/// Move the test's clock on.
pub(super) fn advance(d: Duration) {
    page(|p| p.clock += d);
}

pub(super) fn now() -> Instant {
    page(|p| p.origin + p.clock)
}

fn handle() -> c_int {
    page(|p| {
        p.next += 1;
        p.next
    })
}

#[derive(Debug)]
pub(super) struct SocketError(String);

impl core::fmt::Display for SocketError {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str(&self.0)
    }
}

#[derive(Debug)]
pub(super) struct Fetch {
    handle: c_int,
}

impl Fetch {
    pub(super) fn get(url: &str, ud: *mut c_void) -> Result<Self, SocketError> {
        if page(|p| p.refuse_fetch) {
            return Err(SocketError("the browser refused the request (code -1)".into()));
        }
        let h = handle();
        page(|p| {
            p.fetches.push((h, url.to_owned()));
            p.ud = ud;
        });
        Ok(Self { handle: h })
    }

    pub(super) fn is(&self, handle: c_int) -> bool {
        self.handle == handle
    }
}

impl Drop for Fetch {
    fn drop(&mut self) {
        let h = self.handle;
        page(|p| p.aborted.push(h));
    }
}

#[derive(Debug)]
pub(super) struct Socket {
    handle: c_int,
}

impl Socket {
    pub(super) fn open(url: &str) -> Result<Self, SocketError> {
        if page(|p| p.refuse.iter().any(|u| u == url)) {
            return Err(SocketError("the browser refused to open the socket (code -1)".into()));
        }
        let h = handle();
        page(|p| p.opened.push((h, url.to_owned())));
        Ok(Self { handle: h })
    }

    pub(super) fn on_events(&self, ud: *mut c_void) {
        let fail = page(|p| {
            p.ud = ud;
            p.fail_on_register
        });
        if fail {
            super::on_error(ud, self.handle);
        }
    }

    pub(super) fn send_text(&self, bytes: &[u8]) -> Result<(), SocketError> {
        let (fail, refuse, ud) = page(|p| (p.fail_on_send, p.refuse_send, p.ud));
        if refuse {
            return Err(SocketError("the socket refused a frame (-3)".into()));
        }
        if fail {
            super::on_closed(ud, self.handle, "the server closed the connection (1006)".into());
            return Err(SocketError("the socket refused a frame (-3)".into()));
        }
        let text = String::from_utf8_lossy(bytes).into_owned();
        page(|p| p.sent.push((self.handle, text)));
        Ok(())
    }

    pub(super) fn is(&self, handle: c_int) -> bool {
        self.handle == handle
    }

    pub(super) fn handle(&self) -> c_int {
        self.handle
    }

    pub(super) fn buffered_amount(&self) -> u64 {
        page(|p| p.buffered)
    }
}

impl Drop for Socket {
    fn drop(&mut self) {
        let h = self.handle;
        page(|p| p.deleted.push(h));
    }
}

#[derive(Debug)]
pub(super) struct Timer {
    id: c_int,
}

impl Timer {
    pub(super) fn after(ms: f64, ud: *mut c_void) -> Self {
        let id = handle();
        page(|p| {
            p.timers.push((id, ms));
            p.ud = ud;
        });
        Self { id }
    }
}

impl Drop for Timer {
    fn drop(&mut self) {
        let id = self.id;
        page(|p| p.timers.retain(|(t, _)| *t != id));
    }
}
