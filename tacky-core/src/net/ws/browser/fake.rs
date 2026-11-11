//! A stand-in for the page, for the browser backend's tests on the host:
//! what the backend asks of the page goes into a thread-local [`Book`], and
//! a test plays the browser by calling the parent's `on_*` with the
//! mailbox pointer the socket was opened with.

use std::cell::RefCell;
use std::ffi::c_void;

use super::Page;

/// What the backend asked of the page.
#[derive(Debug, Default)]
pub(in crate::net::ws) struct Book {
    next: i32,
    /// Sockets opened: handle, URL, subprotocols, the mailbox.
    pub opened: Vec<(i32, String, String, usize)>,
    /// Frames sent: handle, text or binary, bytes.
    pub sent: Vec<(i32, bool, Vec<u8>)>,
    /// Closes asked: handle, code, reason.
    pub closed: Vec<(i32, u16, String)>,
    /// Sockets deleted.
    pub deleted: Vec<i32>,
    /// Timers live: id, ms, mailbox.
    pub timers: Vec<(i32, f64, usize)>,
    /// What the server chose.
    pub protocol: String,
    /// What `bufferedAmount` says.
    pub buffered: usize,
    /// The browser has no WebSocket.
    pub unsupported: bool,
}

thread_local! {
    static BOOK: RefCell<Book> = RefCell::new(Book::default());
}

/// Read or change the book.
pub(in crate::net::ws) fn book<R>(f: impl FnOnce(&mut Book) -> R) -> R {
    BOOK.with(|b| f(&mut b.borrow_mut()))
}

/// The tests' page.
#[derive(Debug)]
pub(in crate::net::ws) struct Fake;

impl Page for Fake {
    fn supported() -> bool {
        !book(|b| b.unsupported)
    }

    fn open(url: &str, protocols: &str, ud: *mut c_void) -> Result<i32, String> {
        Ok(book(|b| {
            b.next += 1;
            b.opened.push((b.next, url.to_owned(), protocols.to_owned(), ud as usize));
            b.next
        }))
    }

    fn protocol(_h: i32) -> String {
        book(|b| b.protocol.clone())
    }

    fn send_text(h: i32, text: &str) -> Result<(), String> {
        book(|b| b.sent.push((h, true, text.as_bytes().to_vec())));
        Ok(())
    }

    fn send_binary(h: i32, bytes: &[u8]) -> Result<(), String> {
        book(|b| b.sent.push((h, false, bytes.to_vec())));
        Ok(())
    }

    fn buffered(_h: i32) -> usize {
        book(|b| b.buffered)
    }

    fn close(h: i32, code: u16, reason: &str) {
        book(|b| b.closed.push((h, code, reason.to_owned())));
    }

    fn delete(h: i32) {
        book(|b| b.deleted.push(h));
    }

    fn timer(ms: f64, ud: *mut c_void) -> i32 {
        book(|b| {
            b.next += 1;
            b.timers.push((b.next, ms, ud as usize));
            b.next
        })
    }

    fn clear_timer(id: i32) {
        book(|b| b.timers.retain(|t| t.0 != id));
    }
}
