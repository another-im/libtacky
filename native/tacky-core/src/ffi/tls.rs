//! TLS without a socket: a C ABI over one `rustls::ClientConnection`, for a
//! host that owns its socket and runs its own protocol (HTTP, for the
//! transfers) over it.
//!
//! Sans-io. The host owns the socket: it feeds what it read with
//! [`tacky_tls_feed`], writes out what [`tacky_tls_take`] hands it, puts
//! plaintext in with [`tacky_tls_write`] and gets it out with
//! [`tacky_tls_read`]. Nothing here blocks, spawns or touches a descriptor,
//! so a host's event loop drives it exactly as it drives a plain socket.
//!
//! The configuration is the XMPP connection's own
//! (`tacky_xmpp::transport::tls_config`): the platform's roots, Android's
//! directories, Mozilla's with `bundled-roots`, and a PEM anchor beside them,
//! never instead of them; ALPN offers `http/1.1`. There is no switch that
//! turns verification off.
//!
//! # Life of a connection
//!
//! 1. [`tacky_tls_new`] queues the ClientHello: [`tacky_tls_state`] has
//!    [`TACKY_TLS_WANTS_WRITE`] and [`TACKY_TLS_HANDSHAKING`] at once.
//! 2. The host writes what `take` gives it, feeds what the socket answers,
//!    and takes again after every feed (a feed can produce records to send:
//!    the client's Finished, a key update, an alert), until `HANDSHAKING`
//!    clears. Plaintext written before that is held and sent when the
//!    handshake completes.
//! 3. Records fed after the handshake become plaintext ([`TACKY_TLS_HAS_PLAINTEXT`]).
//!    Ciphertext is always accepted: what rustls cannot decrypt yet (its
//!    plaintext buffer is full) waits here and is processed as `read`
//!    drains the plaintext.
//! 4. [`tacky_tls_close`] queues close_notify; [`tacky_tls_eof`] says the
//!    socket ended. After the plaintext is read out, `read` answers
//!    [`TACKY_TLS_EOF`] when the peer sent close_notify, and
//!    [`TACKY_TLS_E_TLS`] ("truncated") when the socket ended without it: a
//!    cut connection is reported, never passed off as a complete one.
//!
//! A TLS failure (a bad record, a certificate that does not verify, an alert
//! from the peer) is [`TACKY_TLS_E_TLS`] with the reason in the error slot,
//! and sticks: every later feed, write and read answers the same. An alert
//! rustls queued for the peer is still handed out by `take`.
//!
//! # Errors
//!
//! Every function but [`tacky_tls_state`], [`tacky_tls_free`] and
//! [`tacky_tls_destroy`] returns a code; the message of a failure is in
//! [`tacky_tls_last_error`] (the crate's one slot, `axs_last_error`).
//! [`TACKY_TLS_WOULDBLOCK`] and [`TACKY_TLS_EOF`] are outcomes of `read`, not
//! failures, and leave the slot alone. Without the `net` feature (the browser
//! build, which has no rustls) every function answers
//! [`TACKY_TLS_E_UNAVAILABLE`].

use std::ffi::{CStr, c_char, c_int};
use std::ptr;

use crate::ffi::set_error;
pub use crate::view::{tacky_tls_info_t, tacky_trust_override_t};

/// Success.
pub const TACKY_TLS_OK: c_int = 0;
/// Bad argument: a null pointer, a server name that is not UTF-8 or not a
/// DNS name or IP address, a `ca_file` that cannot be read or holds no
/// certificate, a write after [`tacky_tls_close`], a feed after
/// [`tacky_tls_eof`].
pub const TACKY_TLS_E_ARG: c_int = 1;
/// TLS failed: the handshake, a certificate's verification (untrusted root,
/// wrong name, expired), a record, an alert from the peer, a connection cut
/// without close_notify, or no trusted roots at all. The reason is in the
/// error slot, and every later call on the handle answers the same.
pub const TACKY_TLS_E_TLS: c_int = 2;
/// A Rust panic below the ABI, caught at the boundary (see the crate docs).
pub const TACKY_TLS_E_PANIC: c_int = 3;
/// This build has no TLS (no `net` feature: the browser build).
pub const TACKY_TLS_E_UNAVAILABLE: c_int = 4;
/// [`tacky_tls_read`]: no plaintext yet; feed more ciphertext.
pub const TACKY_TLS_WOULDBLOCK: c_int = 5;
/// [`tacky_tls_read`]: the peer's close_notify arrived and every byte before
/// it has been read.
pub const TACKY_TLS_EOF: c_int = 6;

/// [`tacky_tls_state`] bit: the handshake has not completed.
pub const TACKY_TLS_HANDSHAKING: c_int = 1;
/// [`tacky_tls_state`] bit: ciphertext is waiting for [`tacky_tls_take`].
pub const TACKY_TLS_WANTS_WRITE: c_int = 2;
/// [`tacky_tls_state`] bit: plaintext is waiting for [`tacky_tls_read`].
pub const TACKY_TLS_HAS_PLAINTEXT: c_int = 4;
/// [`tacky_tls_state`] bit: the peer's close_notify has been received.
pub const TACKY_TLS_PEER_CLOSED: c_int = 8;
/// [`tacky_tls_state`] bit: the connection failed ([`TACKY_TLS_E_TLS`]).
pub const TACKY_TLS_FAILED: c_int = 16;

/// One TLS client connection. Opaque to C; not synchronised, so one thread
/// at a time, the caller serialising.
pub struct TackyTls {
    #[cfg(feature = "net")]
    inner: imp::Tls,
    #[cfg(not(feature = "net"))]
    _unused: (),
}

impl core::fmt::Debug for TackyTls {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("TackyTls").finish_non_exhaustive()
    }
}

fn fail(code: c_int, msg: impl AsRef<str>) -> c_int {
    set_error(msg);
    code
}

#[cfg(not(feature = "net"))]
fn unavailable() -> c_int {
    fail(TACKY_TLS_E_UNAVAILABLE, "no TLS in this build")
}

#[cfg(feature = "net")]
mod imp {
    use std::io::{ErrorKind, Read, Write};
    use std::sync::Arc;

    use rustls::ClientConnection;
    use rustls::pki_types::ServerName;
    use serde_json::json;
    use tacky_xmpp::transport::{TlsTrust, tls_config};

    use crate::view::{CertReportView, tacky_str_t, tacky_tls_info_t};

    use super::*;

    /// What `read` found.
    pub(super) enum Got {
        Data(usize),
        WouldBlock,
        Eof,
    }

    pub(super) struct Tls {
        conn: ClientConnection,
        server_name: String,
        /// Ciphertext fed and not yet taken in by rustls (its plaintext
        /// buffer was full).
        inbuf: Vec<u8>,
        /// Plaintext bytes rustls holds, as its last `IoState` said and the
        /// reads since then left.
        plain: usize,
        peer_closed: bool,
        /// The host said the socket ended.
        eof: bool,
        /// ... and rustls has been told (after the last fed byte).
        eof_told: bool,
        closed: bool,
        failed: Option<String>,
        /// Where the verifier leaves a refused certificate's report, for
        /// `info` (CERTPIN).
        rejected: tacky_xmpp::certtrust::RejectionSlot,
        /// What the last `tacky_tls_info` handed out points into, kept
        /// until the next one or the handle's end. A cell because the call
        /// takes a const handle; the handle is one thread's at a time.
        info: std::cell::RefCell<Option<InfoStore>>,
    }

    /// The strings and the report of one `tacky_tls_info_t`.
    pub(super) struct InfoStore {
        text: Vec<u8>,
        cert: Option<CertReportView>,
    }

    impl Drop for InfoStore {
        fn drop(&mut self) {
            crate::view::wipe(&mut self.text);
        }
    }

    pub(super) fn new(
        server_name: &str,
        ca_file: &str,
        overrides: Vec<tacky_xmpp::certtrust::CertOverride>,
    ) -> Result<Tls, (c_int, String)> {
        let name = ServerName::try_from(server_name.to_owned())
            .map_err(|e| (TACKY_TLS_E_ARG, format!("bad server name {server_name:?}: {e}")))?;
        let mut trust = if ca_file.is_empty() {
            TlsTrust::native()
        } else {
            let pem = std::fs::read_to_string(ca_file).map_err(|e| (TACKY_TLS_E_ARG, format!("ca_file {ca_file}: {e}")))?;
            TlsTrust::from_pem(&pem).map_err(|e| (TACKY_TLS_E_ARG, format!("ca_file {ca_file}: {e}")))?
        };
        trust.overrides = overrides;
        let rejected = trust.rejected.clone();
        let base = tls_config(&trust).map_err(|e| (TACKY_TLS_E_TLS, format!("tls: {e}")))?;
        let mut config = (*base).clone();
        config.alpn_protocols = vec![b"http/1.1".to_vec()];
        let mut conn = ClientConnection::new(Arc::new(config), name).map_err(|e| (TACKY_TLS_E_TLS, format!("tls: {e}")))?;
        // Plaintext written during the handshake, and records not yet taken,
        // are held without a bound: the channel above takes after every
        // write and applies its own backpressure.
        conn.set_buffer_limit(None);
        Ok(Tls {
            conn,
            server_name: server_name.to_owned(),
            inbuf: Vec::new(),
            plain: 0,
            peer_closed: false,
            eof: false,
            eof_told: false,
            closed: false,
            failed: None,
            rejected,
            info: std::cell::RefCell::new(None),
        })
    }

    impl Tls {
        fn fail<T>(&mut self, msg: String) -> Result<T, String> {
            self.failed = Some(msg.clone());
            Err(msg)
        }

        fn check(&self) -> Result<(), String> {
            match &self.failed {
                Some(m) => Err(m.clone()),
                None => Ok(()),
            }
        }

        fn process(&mut self) -> Result<(), String> {
            match self.conn.process_new_packets() {
                Ok(st) => {
                    self.plain = st.plaintext_bytes_to_read();
                    self.peer_closed = st.peer_has_closed();
                    Ok(())
                }
                Err(e) => self.fail(format!("tls: {e}")),
            }
        }

        /// Hand rustls whatever ciphertext it will take, then the end of
        /// the socket if that came and every byte before it is in.
        fn pump(&mut self) -> Result<(), String> {
            self.check()?;
            while !self.inbuf.is_empty() {
                let mut rd: &[u8] = &self.inbuf;
                match self.conn.read_tls(&mut rd) {
                    // close_notify received: whatever follows it is not
                    // part of the connection.
                    Ok(0) => self.inbuf.clear(),
                    Ok(n) => {
                        self.inbuf.drain(..n);
                    }
                    // Its plaintext buffer is full: the rest waits for a read.
                    Err(_) if self.plain > 0 => return Ok(()),
                    Err(e) => return self.fail(format!("tls: {e}")),
                }
                self.process()?;
            }
            if self.eof && !self.eof_told {
                // An empty read is how rustls learns the transport ended --
                // but with its plaintext buffer full it refuses that read
                // before noting the end, so the end is told again once
                // reads have made room (`read` pumps when `plain` is 0).
                // Marked told only when it took: otherwise the drained
                // buffer answered WOULDBLOCK for ever instead of
                // "truncated".
                match self.conn.read_tls(&mut &[][..]) {
                    Ok(_) => {
                        self.eof_told = true;
                        self.process()?;
                    }
                    Err(_) if self.plain > 0 => {}
                    Err(e) => return self.fail(format!("tls: {e}")),
                }
            }
            Ok(())
        }

        pub fn feed(&mut self, bytes: &[u8]) -> Result<(), (c_int, String)> {
            self.check().map_err(|m| (TACKY_TLS_E_TLS, m))?;
            if self.eof {
                return Err((TACKY_TLS_E_ARG, "tls: ciphertext fed after the end of the socket".into()));
            }
            self.inbuf.extend_from_slice(bytes);
            self.pump().map_err(|m| (TACKY_TLS_E_TLS, m))
        }

        pub fn take(&mut self) -> Vec<u8> {
            let mut out = Vec::new();
            while self.conn.wants_write() {
                match self.conn.write_tls(&mut out) {
                    Ok(0) | Err(_) => break,
                    Ok(_) => {}
                }
            }
            out
        }

        pub fn write(&mut self, plain: &[u8]) -> Result<(), (c_int, String)> {
            self.check().map_err(|m| (TACKY_TLS_E_TLS, m))?;
            if self.closed {
                return Err((TACKY_TLS_E_ARG, "tls: write after close".into()));
            }
            if let Err(e) = self.conn.writer().write_all(plain) {
                let m = format!("tls: {e}");
                self.failed = Some(m.clone());
                return Err((TACKY_TLS_E_TLS, m));
            }
            Ok(())
        }

        pub fn read(&mut self, buf: &mut [u8]) -> Result<Got, String> {
            self.check()?;
            if buf.is_empty() {
                return Ok(Got::WouldBlock);
            }
            match self.conn.reader().read(buf) {
                Ok(0) => Ok(Got::Eof),
                Ok(n) => {
                    self.plain = self.plain.saturating_sub(n);
                    // What waited for room goes in now; a failure in it is
                    // kept for the next call, these bytes are good.
                    if self.plain == 0 {
                        let _ = self.pump();
                    }
                    Ok(Got::Data(n))
                }
                Err(e) if e.kind() == ErrorKind::WouldBlock => Ok(Got::WouldBlock),
                Err(e) if e.kind() == ErrorKind::UnexpectedEof => {
                    if self.conn.is_handshaking() {
                        self.fail("tls: the connection closed during the handshake".into())
                    } else {
                        self.fail("tls: the connection closed without close_notify (truncated)".into())
                    }
                }
                Err(e) => self.fail(format!("tls: {e}")),
            }
        }

        pub fn eof(&mut self) -> Result<(), String> {
            self.eof = true;
            self.pump()
        }

        pub fn close(&mut self) {
            if !self.closed {
                self.closed = true;
                self.conn.send_close_notify();
            }
        }

        pub fn state(&self) -> c_int {
            let mut s = 0;
            if self.conn.is_handshaking() {
                s |= TACKY_TLS_HANDSHAKING;
            }
            if self.conn.wants_write() {
                s |= TACKY_TLS_WANTS_WRITE;
            }
            if self.plain > 0 {
                s |= TACKY_TLS_HAS_PLAINTEXT;
            }
            if self.peer_closed {
                s |= TACKY_TLS_PEER_CLOSED;
            }
            if self.failed.is_some() {
                s |= TACKY_TLS_FAILED;
            }
            s
        }

        /// What was negotiated, into `out`, its strings and report kept in
        /// the handle until the next call of this.
        pub fn info_struct(&self, out: &mut tacky_tls_info_t) {
            let protocol = self.conn.protocol_version().map(|v| format!("{v:?}")).unwrap_or_default();
            let cipher = self.conn.negotiated_cipher_suite().map(|c| format!("{:?}", c.suite())).unwrap_or_default();
            let alpn = self.conn.alpn_protocol().map(|a| String::from_utf8_lossy(a).into_owned()).unwrap_or_default();
            let error = self.failed.clone().unwrap_or_default();
            let parts = [protocol.as_str(), cipher.as_str(), alpn.as_str(), self.server_name.as_str(), error.as_str()];
            let store = InfoStore {
                text: parts.concat().into_bytes(),
                cert: self.rejected.peek().map(|r| CertReportView::new(&r)),
            };
            let mut spans = [tacky_str_t::EMPTY; 5];
            let mut off = 0;
            for (slot, p) in spans.iter_mut().zip(parts) {
                if !p.is_empty() {
                    // SAFETY: within `store.text`, which holds the parts in
                    // this order; its heap buffer does not move with it.
                    *slot = tacky_str_t { p: unsafe { store.text.as_ptr().add(off) }.cast(), len: p.len() };
                }
                off += p.len();
            }
            let [protocol, cipher, alpn, server_name, error] = spans;
            *out = tacky_tls_info_t {
                protocol,
                cipher,
                alpn,
                server_name,
                error,
                handshaking: u8::from(self.conn.is_handshaking()),
                peer_closed: u8::from(self.peer_closed),
                certificate: store.cert.as_ref().map_or(ptr::null(), CertReportView::as_ptr),
            };
            *self.info.borrow_mut() = Some(store);
        }

        pub fn info(&self) -> String {
            let protocol = self.conn.protocol_version().map(|v| format!("{v:?}")).unwrap_or_default();
            let cipher = self.conn.negotiated_cipher_suite().map(|c| format!("{:?}", c.suite())).unwrap_or_default();
            let alpn = self.conn.alpn_protocol().map(|a| String::from_utf8_lossy(a).into_owned()).unwrap_or_default();
            json!({
                "handshake": if self.conn.is_handshaking() { "pending" } else { "done" },
                "protocol": protocol,
                "cipher": cipher,
                "alpn": alpn,
                "server_name": self.server_name,
                "peer_closed": self.peer_closed,
                "error": self.failed.clone().unwrap_or_default(),
                "certificate": self.rejected.peek().map(|r| crate::xmpp::cert_report_json(&r)),
            })
            .to_string()
        }
    }
}

/// A string argument: NULL is "", anything else must be UTF-8.
///
/// # Safety
///
/// `p` null or a valid NUL-terminated string.
unsafe fn opt_str<'a>(p: *const c_char, what: &str) -> Result<&'a str, c_int> {
    if p.is_null() {
        return Ok("");
    }
    // SAFETY: NUL-terminated per contract.
    unsafe { CStr::from_ptr(p) }
        .to_str()
        .map_err(|_| fail(TACKY_TLS_E_ARG, format!("{what}: not UTF-8")))
}

/// Hand a buffer to C: `*out`/`*len`, null and 0 when empty.
///
/// # Safety
///
/// `out` and `len` valid.
unsafe fn hand_out(bytes: Vec<u8>, out: *mut *mut u8, len: *mut usize) {
    // SAFETY: valid per contract.
    unsafe {
        if bytes.is_empty() {
            *out = ptr::null_mut();
            *len = 0;
        } else {
            let b = bytes.into_boxed_slice();
            *len = b.len();
            *out = Box::into_raw(b).cast::<u8>();
        }
    }
}

/// A new client connection for `server_name` (a DNS name, verified against
/// the certificate, and sent as SNI; or an IP address), its ClientHello
/// queued for [`tacky_tls_take`].
///
/// `ca_file` NULL or "" trusts the platform's roots only; otherwise the PEM
/// bundle at that path is trusted beside them (every CERTIFICATE block in
/// it; a file with none is refused). `*out` receives the handle, or null on
/// failure.
///
/// # Safety
///
/// `server_name` a valid NUL-terminated string; `ca_file` null or one;
/// `out` valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_new(server_name: *const c_char, ca_file: *const c_char, out: *mut *mut TackyTls) -> c_int {
    // SAFETY: the same contract, and no overrides.
    unsafe { tacky_tls_new_trusting(server_name, ca_file, ptr::null(), 0, out) }
}

/// [`tacky_tls_new`] with the certificates the user accepted although they
/// do not verify (CERTPIN): `overrides`, `n_overrides` entries (NULL and 0
/// for none), each the pin of one exact leaf (`sha256_hex`), an exception
/// until a moment (`ignore_until`, seconds since the epoch, 0 or less for
/// none), or both, for the server name `host` (`tacky_trust_override_t` in
/// tacky_stream.h; `tacky_xmpp::certtrust`). Consulted only after the normal
/// verification refused; the handshake signature is checked as always. A
/// refusal they do not answer fails the handshake as before, and
/// [`tacky_tls_info`]'s `certificate` then holds the report. An entry with
/// no host, or a `sha256_hex` that is not 32 bytes of hex, is
/// [`TACKY_TLS_E_ARG`]; the array is read during the call only.
///
/// # Safety
///
/// As [`tacky_tls_new`]; `overrides` readable for `n_overrides` entries.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_new_trusting(
    server_name: *const c_char,
    ca_file: *const c_char,
    overrides: *const tacky_trust_override_t,
    n_overrides: usize,
    out: *mut *mut TackyTls,
) -> c_int {
    crate::ffi::guarded(TACKY_TLS_E_PANIC, || {
        if out.is_null() || server_name.is_null() {
            return fail(TACKY_TLS_E_ARG, "null pointer");
        }
        // SAFETY: `out` valid per contract.
        unsafe { *out = ptr::null_mut() };
        // SAFETY: NUL-terminated per contract.
        let name = match unsafe { opt_str(server_name, "server_name") } {
            Ok(s) => s,
            Err(rc) => return rc,
        };
        // SAFETY: null or NUL-terminated per contract.
        let ca = match unsafe { opt_str(ca_file, "ca_file") } {
            Ok(s) => s,
            Err(rc) => return rc,
        };
        #[cfg(feature = "net")]
        {
            // SAFETY: readable per contract.
            let trusting = match unsafe { crate::view::trust_overrides(overrides, n_overrides) } {
                Ok(v) => v,
                Err(m) => return fail(TACKY_TLS_E_ARG, m),
            };
            match imp::new(name, ca, trusting) {
                Ok(inner) => {
                    // SAFETY: `out` valid per contract.
                    unsafe { *out = Box::into_raw(Box::new(TackyTls { inner })) };
                    TACKY_TLS_OK
                }
                Err((rc, msg)) => fail(rc, msg),
            }
        }
        #[cfg(not(feature = "net"))]
        {
            let _ = (name, ca, overrides, n_overrides);
            unavailable()
        }
    })
}

/// [`tacky_tls_new_trusting`] with the overrides as JSON text, from before
/// the stream core: leaving in M4 of the stream-core design, once the host
/// binding has moved to the struct form; nothing new should call it.
///
/// The certificates the user accepted although they
/// do not verify (CERTPIN): `overrides` NULL or "" for none, or a JSON array
/// of `{"host": H, "sha256": HEX?, "ignore_until": SECONDS?}` -- the pin of
/// one exact leaf, an exception until a moment, or both, for the server
/// name `host` (the settings' `tls_overrides`; `tacky_xmpp::certtrust`).
/// Consulted only after the normal verification refused; the handshake
/// signature is checked as always. A refusal they do not answer fails the
/// handshake as before, and [`tacky_tls_info`]'s `certificate` then holds
/// the report (host, reason, sha256, subject, issuer, not_before,
/// not_after, detail). A malformed array is [`TACKY_TLS_E_ARG`].
///
/// # Safety
///
/// As [`tacky_tls_new`]; `overrides` null or a valid NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_new_trusting_json(
    server_name: *const c_char,
    ca_file: *const c_char,
    overrides: *const c_char,
    out: *mut *mut TackyTls,
) -> c_int {
    crate::ffi::guarded(TACKY_TLS_E_PANIC, || {
        if out.is_null() || server_name.is_null() {
            return fail(TACKY_TLS_E_ARG, "null pointer");
        }
        // SAFETY: `out` valid per contract.
        unsafe { *out = ptr::null_mut() };
        // SAFETY: NUL-terminated per contract.
        let name = match unsafe { opt_str(server_name, "server_name") } {
            Ok(s) => s,
            Err(rc) => return rc,
        };
        // SAFETY: null or NUL-terminated per contract.
        let ca = match unsafe { opt_str(ca_file, "ca_file") } {
            Ok(s) => s,
            Err(rc) => return rc,
        };
        // SAFETY: null or NUL-terminated per contract.
        let trusting = match unsafe { opt_str(overrides, "overrides") } {
            Ok(s) => s,
            Err(rc) => return rc,
        };
        #[cfg(feature = "net")]
        {
            let trusting = match crate::xmpp::tls_overrides_json(trusting) {
                Ok(v) => v,
                Err(m) => return fail(TACKY_TLS_E_ARG, m),
            };
            match imp::new(name, ca, trusting) {
                Ok(inner) => {
                    // SAFETY: `out` valid per contract.
                    unsafe { *out = Box::into_raw(Box::new(TackyTls { inner })) };
                    TACKY_TLS_OK
                }
                Err((rc, msg)) => fail(rc, msg),
            }
        }
        #[cfg(not(feature = "net"))]
        {
            let _ = (name, ca, trusting);
            unavailable()
        }
    })
}

/// Ciphertext read from the socket, `len` bytes (`in` may be null when
/// `len` is 0). All of it is accepted; records complete in it are processed
/// at once, and a failure among them is [`TACKY_TLS_E_TLS`]. Take after
/// every feed: the answer to the handshake is produced here.
///
/// # Safety
///
/// `t` a live handle; `in` readable for `len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_feed(t: *mut TackyTls, r#in: *const u8, len: usize) -> c_int {
    crate::ffi::guarded(TACKY_TLS_E_PANIC, || {
        if t.is_null() || (r#in.is_null() && len > 0) {
            return fail(TACKY_TLS_E_ARG, "null pointer");
        }
        let bytes: &[u8] = if len == 0 {
            &[]
        } else {
            // SAFETY: `len` readable bytes per contract.
            unsafe { std::slice::from_raw_parts(r#in, len) }
        };
        #[cfg(feature = "net")]
        {
            // SAFETY: live handle per contract.
            match unsafe { &mut (*t).inner }.feed(bytes) {
                Ok(()) => TACKY_TLS_OK,
                Err((rc, msg)) => fail(rc, msg),
            }
        }
        #[cfg(not(feature = "net"))]
        {
            let _ = bytes;
            unavailable()
        }
    })
}

/// All ciphertext waiting to be written to the socket: `*out`/`*len`, freed
/// with [`tacky_tls_free`]; null and 0 when there is none.
///
/// # Safety
///
/// `t` a live handle; `out` and `len` valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_take(t: *mut TackyTls, out: *mut *mut u8, len: *mut usize) -> c_int {
    crate::ffi::guarded(TACKY_TLS_E_PANIC, || {
        if t.is_null() || out.is_null() || len.is_null() {
            return fail(TACKY_TLS_E_ARG, "null pointer");
        }
        #[cfg(feature = "net")]
        {
            // SAFETY: live handle per contract.
            let bytes = unsafe { &mut (*t).inner }.take();
            // SAFETY: valid per contract.
            unsafe { hand_out(bytes, out, len) };
            TACKY_TLS_OK
        }
        #[cfg(not(feature = "net"))]
        {
            // SAFETY: valid per contract.
            unsafe { hand_out(Vec::new(), out, len) };
            unavailable()
        }
    })
}

/// Plaintext to send, `len` bytes. Accepted whole: held until the handshake
/// completes, then encrypted into records for [`tacky_tls_take`].
///
/// # Safety
///
/// `t` a live handle; `plain` readable for `len` bytes (null when 0).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_write(t: *mut TackyTls, plain: *const u8, len: usize) -> c_int {
    crate::ffi::guarded(TACKY_TLS_E_PANIC, || {
        if t.is_null() || (plain.is_null() && len > 0) {
            return fail(TACKY_TLS_E_ARG, "null pointer");
        }
        let bytes: &[u8] = if len == 0 {
            &[]
        } else {
            // SAFETY: `len` readable bytes per contract.
            unsafe { std::slice::from_raw_parts(plain, len) }
        };
        #[cfg(feature = "net")]
        {
            // SAFETY: live handle per contract.
            match unsafe { &mut (*t).inner }.write(bytes) {
                Ok(()) => TACKY_TLS_OK,
                Err((rc, msg)) => fail(rc, msg),
            }
        }
        #[cfg(not(feature = "net"))]
        {
            let _ = bytes;
            unavailable()
        }
    })
}

/// Plaintext received, up to `cap` bytes into `buf`; `*got` says how many.
/// [`TACKY_TLS_OK`] with `*got` > 0; [`TACKY_TLS_WOULDBLOCK`] (`*got` 0)
/// when there is none yet; [`TACKY_TLS_EOF`] after the peer's close_notify
/// once everything before it is read; [`TACKY_TLS_E_TLS`] on a failure,
/// including a socket that ended without close_notify (truncation) or
/// during the handshake.
///
/// # Safety
///
/// `t` a live handle; `buf` writable for `cap` bytes; `got` valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_read(t: *mut TackyTls, buf: *mut u8, cap: usize, got: *mut usize) -> c_int {
    crate::ffi::guarded(TACKY_TLS_E_PANIC, || {
        if t.is_null() || got.is_null() || (buf.is_null() && cap > 0) {
            return fail(TACKY_TLS_E_ARG, "null pointer");
        }
        // SAFETY: valid per contract.
        unsafe { *got = 0 };
        #[cfg(feature = "net")]
        {
            let out: &mut [u8] = if cap == 0 {
                &mut []
            } else {
                // SAFETY: `cap` writable bytes per contract.
                unsafe { std::slice::from_raw_parts_mut(buf, cap) }
            };
            // SAFETY: live handle per contract.
            match unsafe { &mut (*t).inner }.read(out) {
                Ok(imp::Got::Data(n)) => {
                    // SAFETY: valid per contract.
                    unsafe { *got = n };
                    TACKY_TLS_OK
                }
                Ok(imp::Got::WouldBlock) => TACKY_TLS_WOULDBLOCK,
                Ok(imp::Got::Eof) => TACKY_TLS_EOF,
                Err(msg) => fail(TACKY_TLS_E_TLS, msg),
            }
        }
        #[cfg(not(feature = "net"))]
        {
            let _ = (buf, cap);
            unavailable()
        }
    })
}

/// The connection's state as bits: [`TACKY_TLS_HANDSHAKING`],
/// [`TACKY_TLS_WANTS_WRITE`], [`TACKY_TLS_HAS_PLAINTEXT`],
/// [`TACKY_TLS_PEER_CLOSED`], [`TACKY_TLS_FAILED`]. -1 for a null handle, a
/// caught panic, or a build without TLS.
///
/// # Safety
///
/// `t` null or a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_state(t: *const TackyTls) -> c_int {
    crate::ffi::guarded(-1, || {
        if t.is_null() {
            return fail(-1, "null pointer");
        }
        #[cfg(feature = "net")]
        {
            // SAFETY: live handle per contract.
            unsafe { &(*t).inner }.state()
        }
        #[cfg(not(feature = "net"))]
        {
            let _ = unavailable();
            -1
        }
    })
}

/// What was negotiated, into `*info` (`tacky_tls_info_t` in
/// tacky_stream.h): `protocol` ("TLSv1_3", ...), `cipher`, `alpn`
/// ("http/1.1" or ""), `server_name`, `error` (the failure, "" when none),
/// `handshaking` and `peer_closed` (0 or 1), and `certificate`: NULL, or
/// the report of the certificate the verifier refused. The empty strings
/// stand for what is not known yet. Everything it points at is the
/// handle's, valid until the next call of this on it or its destroy.
///
/// # Safety
///
/// `t` a live handle; `info` valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_info(t: *const TackyTls, info: *mut tacky_tls_info_t) -> c_int {
    crate::ffi::guarded(TACKY_TLS_E_PANIC, || {
        if t.is_null() || info.is_null() {
            return fail(TACKY_TLS_E_ARG, "null pointer");
        }
        #[cfg(feature = "net")]
        {
            // SAFETY: live handle and valid out per contract.
            unsafe { &(*t).inner }.info_struct(unsafe { &mut *info });
            TACKY_TLS_OK
        }
        #[cfg(not(feature = "net"))]
        {
            unavailable()
        }
    })
}

/// [`tacky_tls_info`] as a JSON object, from before the stream core:
/// leaving in M4 of the stream-core design, once the host binding reads the
/// struct; nothing new should call it.
///
/// What was negotiated, as a JSON object (`*out`/`*len`, freed with
/// [`tacky_tls_free`]): `handshake` ("pending" or "done"), `protocol`
/// ("TLSv1_3", ...), `cipher`, `alpn` ("http/1.1" or ""), `server_name`,
/// `peer_closed` (bool), `error` (the failure, "" when none) and
/// `certificate` (null, or the report of the certificate the verifier
/// refused: `host reason sha256 subject issuer not_before not_after
/// detail`, as [`tacky_tls_new_trusting`] says). The empty strings stand
/// for what is not known yet.
///
/// # Safety
///
/// `t` a live handle; `out` and `len` valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_info_json(t: *const TackyTls, out: *mut *mut u8, len: *mut usize) -> c_int {
    crate::ffi::guarded(TACKY_TLS_E_PANIC, || {
        if t.is_null() || out.is_null() || len.is_null() {
            return fail(TACKY_TLS_E_ARG, "null pointer");
        }
        #[cfg(feature = "net")]
        {
            // SAFETY: live handle per contract.
            let s = unsafe { &(*t).inner }.info();
            // SAFETY: valid per contract.
            unsafe { hand_out(s.into_bytes(), out, len) };
            TACKY_TLS_OK
        }
        #[cfg(not(feature = "net"))]
        {
            // SAFETY: valid per contract.
            unsafe { hand_out(Vec::new(), out, len) };
            unavailable()
        }
    })
}

/// Queue close_notify for [`tacky_tls_take`]; later writes are refused.
/// Closing twice is nothing to do.
///
/// # Safety
///
/// `t` a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_close(t: *mut TackyTls) -> c_int {
    crate::ffi::guarded(TACKY_TLS_E_PANIC, || {
        if t.is_null() {
            return fail(TACKY_TLS_E_ARG, "null pointer");
        }
        #[cfg(feature = "net")]
        {
            // SAFETY: live handle per contract.
            unsafe { &mut (*t).inner }.close();
            TACKY_TLS_OK
        }
        #[cfg(not(feature = "net"))]
        {
            unavailable()
        }
    })
}

/// The socket ended (a read of zero bytes). Plaintext already received can
/// still be read; after it [`tacky_tls_read`] answers [`TACKY_TLS_EOF`] if
/// the peer's close_notify came, and [`TACKY_TLS_E_TLS`] ("truncated", or
/// "closed during the handshake") if it did not. [`TACKY_TLS_E_TLS`] here
/// only for a failure already standing or found in ciphertext still held.
///
/// # Safety
///
/// `t` a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_eof(t: *mut TackyTls) -> c_int {
    crate::ffi::guarded(TACKY_TLS_E_PANIC, || {
        if t.is_null() {
            return fail(TACKY_TLS_E_ARG, "null pointer");
        }
        #[cfg(feature = "net")]
        {
            // SAFETY: live handle per contract.
            match unsafe { &mut (*t).inner }.eof() {
                Ok(()) => TACKY_TLS_OK,
                Err(msg) => fail(TACKY_TLS_E_TLS, msg),
            }
        }
        #[cfg(not(feature = "net"))]
        {
            unavailable()
        }
    })
}

/// Free a buffer from [`tacky_tls_take`] or [`tacky_tls_info_json`]. A null
/// pointer is a no-op.
///
/// # Safety
///
/// `p`/`len` exactly what a call handed out, freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_free(p: *mut u8, len: usize) {
    crate::ffi::guarded_unit(|| {
        if !p.is_null() {
            // SAFETY: from Box::into_raw of a boxed slice of this length.
            unsafe { drop(Box::from_raw(ptr::slice_from_raw_parts_mut(p, len))) };
        }
    })
}

/// Destroy a handle. Null is a no-op. Nothing is sent: queue
/// [`tacky_tls_close`] and write out [`tacky_tls_take`] first for a polite
/// end.
///
/// # Safety
///
/// `t` null or a live handle, destroyed once and not used after.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_tls_destroy(t: *mut TackyTls) {
    crate::ffi::guarded_unit(|| {
        if !t.is_null() {
            // SAFETY: from Box::into_raw in tacky_tls_new, destroyed once.
            drop(unsafe { Box::from_raw(t) });
        }
    })
}

/// The message of the last error on this thread, NUL-terminated; the same
/// slot as `axs_last_error`.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_tls_last_error() -> *const c_char {
    crate::ffi::axs_last_error()
}

#[cfg(all(test, feature = "net"))]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::sync::Arc;

    use rustls::pki_types::{CertificateDer, PrivateKeyDer};

    fn last_error() -> String {
        // SAFETY: the slot's pointer, read before any other call.
        unsafe { CStr::from_ptr(tacky_tls_last_error()) }.to_string_lossy().into_owned()
    }

    /// A self-signed certificate for `names`, and a server config over it
    /// that speaks http/1.1: the rcgen arrangement of the http module's
    /// tests and tacky-xmpp's tests/tls.rs.
    struct Peer {
        pem: String,
        der: Vec<u8>,
        config: Arc<rustls::ServerConfig>,
    }

    fn peer(names: &[&str]) -> Peer {
        let params = rcgen::CertificateParams::new(names.iter().map(|s| s.to_string()).collect::<Vec<_>>()).unwrap();
        let key = rcgen::KeyPair::generate().unwrap();
        let cert = params.self_signed(&key).unwrap();
        let der = cert.der().to_vec();
        let pem = pem_of(&der);
        let chain = vec![CertificateDer::from(der.clone())];
        let key = PrivateKeyDer::try_from(key.serialize_der()).unwrap();
        let mut config = rustls::ServerConfig::builder().with_no_client_auth().with_single_cert(chain, key).unwrap();
        config.alpn_protocols = vec![b"http/1.1".to_vec()];
        Peer { pem, der, config: Arc::new(config) }
    }

    /// DER to PEM: rcgen's own `pem` is behind a feature this workspace
    /// leaves off.
    fn pem_of(der: &[u8]) -> String {
        use base64::Engine as _;
        let b64 = base64::engine::general_purpose::STANDARD.encode(der);
        let mut pem = String::from("-----BEGIN CERTIFICATE-----\n");
        for line in b64.as_bytes().chunks(64) {
            pem.push_str(std::str::from_utf8(line).unwrap());
            pem.push('\n');
        }
        pem.push_str("-----END CERTIFICATE-----\n");
        pem
    }

    fn pem_file(p: &Peer, tag: &str) -> std::path::PathBuf {
        let path = std::env::temp_dir().join(format!("tacky-tls-{tag}-{}.pem", std::process::id()));
        std::fs::write(&path, &p.pem).unwrap();
        path
    }

    fn cstr(s: &str) -> std::ffi::CString {
        std::ffi::CString::new(s).unwrap()
    }

    fn new(name: &str, ca: Option<&std::path::Path>) -> Result<*mut TackyTls, (c_int, String)> {
        let n = cstr(name);
        let ca = ca.map(|p| cstr(p.to_str().unwrap()));
        let mut t = ptr::null_mut();
        // SAFETY: valid strings and out pointer.
        let rc = unsafe { tacky_tls_new(n.as_ptr(), ca.as_ref().map_or(ptr::null(), |c| c.as_ptr()), &mut t) };
        if rc == TACKY_TLS_OK { Ok(t) } else { Err((rc, last_error())) }
    }

    fn take(t: *mut TackyTls) -> Vec<u8> {
        let mut p = ptr::null_mut();
        let mut n = 0;
        // SAFETY: live handle, valid out pointers.
        assert_eq!(unsafe { tacky_tls_take(t, &mut p, &mut n) }, TACKY_TLS_OK);
        if p.is_null() {
            assert_eq!(n, 0);
            return Vec::new();
        }
        // SAFETY: a buffer of n bytes handed out above, freed once.
        let v = unsafe { std::slice::from_raw_parts(p, n) }.to_vec();
        unsafe { tacky_tls_free(p, n) };
        v
    }

    fn feed(t: *mut TackyTls, bytes: &[u8]) -> c_int {
        // SAFETY: live handle, readable bytes.
        unsafe { tacky_tls_feed(t, bytes.as_ptr(), bytes.len()) }
    }

    fn state(t: *mut TackyTls) -> c_int {
        // SAFETY: live handle.
        unsafe { tacky_tls_state(t) }
    }

    /// Read until WOULDBLOCK/EOF/error: the bytes and the final code.
    fn read_all(t: *mut TackyTls) -> (Vec<u8>, c_int) {
        let mut out = Vec::new();
        loop {
            let mut buf = [0u8; 7];
            let mut got = 0;
            // SAFETY: live handle, writable buffer.
            let rc = unsafe { tacky_tls_read(t, buf.as_mut_ptr(), buf.len(), &mut got) };
            if rc != TACKY_TLS_OK {
                return (out, rc);
            }
            assert!(got > 0);
            out.extend_from_slice(&buf[..got]);
        }
    }

    fn info(t: *mut TackyTls) -> serde_json::Value {
        let mut p = ptr::null_mut();
        let mut n = 0;
        // SAFETY: live handle, valid out pointers.
        assert_eq!(unsafe { tacky_tls_info_json(t, &mut p, &mut n) }, TACKY_TLS_OK);
        // SAFETY: a buffer of n bytes handed out above, freed once.
        let v = serde_json::from_slice(unsafe { std::slice::from_raw_parts(p, n) }).unwrap();
        unsafe { tacky_tls_free(p, n) };
        v
    }

    /// Move bytes both ways between the client handle and an in-memory
    /// server until neither has anything to say; `chunk` bounds each feed
    /// to the client (1 for the one-byte case).
    fn shuttle(t: *mut TackyTls, s: &mut rustls::ServerConnection, chunk: usize) -> c_int {
        let mut rounds = 0;
        loop {
            assert!(rounds < 1000, "the two sides never went quiet");
            rounds += 1;
            let mut moved = false;
            let c2s = take(t);
            if !c2s.is_empty() {
                moved = true;
                let mut rd: &[u8] = &c2s;
                while !rd.is_empty() {
                    s.read_tls(&mut rd).unwrap();
                    if s.process_new_packets().is_err() {
                        // The server refused: let its alert reach the client.
                        break;
                    }
                }
            }
            let mut s2c = Vec::new();
            while s.wants_write() {
                s.write_tls(&mut s2c).unwrap();
            }
            if !s2c.is_empty() {
                moved = true;
                for piece in s2c.chunks(chunk) {
                    let rc = feed(t, piece);
                    if rc != TACKY_TLS_OK {
                        return rc;
                    }
                }
            }
            if !moved {
                return TACKY_TLS_OK;
            }
        }
    }

    fn server(p: &Peer) -> rustls::ServerConnection {
        rustls::ServerConnection::new(p.config.clone()).unwrap()
    }

    fn handshake_and_round_trip(chunk: usize) {
        let p = peer(&["localhost"]);
        let ca = pem_file(&p, &format!("rt{chunk}"));
        let t = new("localhost", Some(&ca)).unwrap();
        assert_eq!(state(t) & (TACKY_TLS_HANDSHAKING | TACKY_TLS_WANTS_WRITE), TACKY_TLS_HANDSHAKING | TACKY_TLS_WANTS_WRITE);
        assert_eq!(info(t)["handshake"], "pending");
        // Plaintext written before the handshake is held and sent after it.
        let req = b"GET / HTTP/1.1\r\nHost: localhost\r\n\r\n";
        // SAFETY: live handle, readable bytes.
        assert_eq!(unsafe { tacky_tls_write(t, req.as_ptr(), req.len()) }, TACKY_TLS_OK);
        let mut s = server(&p);
        assert_eq!(shuttle(t, &mut s, chunk), TACKY_TLS_OK);
        assert_eq!(state(t) & TACKY_TLS_HANDSHAKING, 0);
        let i = info(t);
        assert_eq!((i["handshake"].as_str(), i["alpn"].as_str(), i["server_name"].as_str()), (Some("done"), Some("http/1.1"), Some("localhost")));
        assert!(i["protocol"].as_str().unwrap().starts_with("TLSv1_"), "{i}");
        let mut got = vec![0u8; req.len()];
        s.reader().read_exact(&mut got).unwrap();
        assert_eq!(got, req);
        // Nothing to read yet.
        assert_eq!(read_all(t), (Vec::new(), TACKY_TLS_WOULDBLOCK));
        s.writer().write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nsecure").unwrap();
        s.send_close_notify();
        assert_eq!(shuttle(t, &mut s, chunk), TACKY_TLS_OK);
        assert_ne!(state(t) & TACKY_TLS_HAS_PLAINTEXT, 0);
        assert_ne!(state(t) & TACKY_TLS_PEER_CLOSED, 0);
        let (body, rc) = read_all(t);
        assert_eq!(body, b"HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nsecure");
        assert_eq!(rc, TACKY_TLS_EOF);
        // Our own close_notify goes out; writes after it are refused.
        // SAFETY: live handle.
        assert_eq!(unsafe { tacky_tls_close(t) }, TACKY_TLS_OK);
        assert_eq!(unsafe { tacky_tls_close(t) }, TACKY_TLS_OK);
        assert!(!take(t).is_empty());
        assert_eq!(unsafe { tacky_tls_write(t, req.as_ptr(), req.len()) }, TACKY_TLS_E_ARG);
        // SAFETY: live handle, destroyed once.
        unsafe { tacky_tls_destroy(t) };
        let _ = std::fs::remove_file(ca);
    }

    #[test]
    fn a_handshake_and_a_round_trip() {
        handshake_and_round_trip(usize::MAX);
    }

    #[test]
    fn ciphertext_fed_one_byte_at_a_time() {
        handshake_and_round_trip(1);
    }

    #[test]
    fn a_large_answer_waits_for_reads_and_all_of_it_arrives() {
        // More than rustls's received-plaintext buffer, fed in one go: the
        // rest waits here and goes in as reads make room.
        let p = peer(&["localhost"]);
        let ca = pem_file(&p, "large");
        let t = new("localhost", Some(&ca)).unwrap();
        let mut s = server(&p);
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_OK);
        let big: Vec<u8> = (0..300_000u32).map(|i| (i % 251) as u8).collect();
        s.set_buffer_limit(None);
        s.writer().write_all(&big).unwrap();
        s.send_close_notify();
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_OK);
        let mut out = Vec::new();
        let rc = loop {
            let mut buf = vec![0u8; 5000];
            let mut got = 0;
            let rc = unsafe { tacky_tls_read(t, buf.as_mut_ptr(), buf.len(), &mut got) };
            if rc != TACKY_TLS_OK {
                break rc;
            }
            out.extend_from_slice(&buf[..got]);
        };
        assert_eq!(rc, TACKY_TLS_EOF);
        assert_eq!(out.len(), big.len());
        assert!(out == big);
        unsafe { tacky_tls_destroy(t) };
        let _ = std::fs::remove_file(ca);
    }

    #[test]
    fn a_ca_file_anchor_is_trusted_and_nothing_else_is() {
        let p = peer(&["localhost"]);
        // The platform's roots alone do not know a self-signed certificate.
        let t = new("localhost", None).unwrap();
        let mut s = server(&p);
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_E_TLS);
        let msg = last_error();
        assert!(msg.contains("UnknownIssuer") || msg.contains("invalid peer certificate"), "{msg}");
        assert_ne!(state(t) & TACKY_TLS_FAILED, 0);
        assert_eq!(info(t)["error"].as_str(), Some(msg.as_str()));
        // The failure sticks.
        assert_eq!(feed(t, b"more"), TACKY_TLS_E_TLS);
        assert_eq!(unsafe { tacky_tls_write(t, b"x".as_ptr(), 1) }, TACKY_TLS_E_TLS);
        assert_eq!(read_all(t).1, TACKY_TLS_E_TLS);
        assert_eq!(unsafe { tacky_tls_eof(t) }, TACKY_TLS_E_TLS);
        // The alert rustls queued for the peer is still handed out.
        assert!(!take(t).is_empty());
        unsafe { tacky_tls_destroy(t) };
        // A different certificate as the anchor does not help either.
        let other = peer(&["localhost"]);
        let ca = pem_file(&other, "other");
        let t = new("localhost", Some(&ca)).unwrap();
        let mut s = server(&p);
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_E_TLS);
        unsafe { tacky_tls_destroy(t) };
        let _ = std::fs::remove_file(ca);
        // The right one does, beside the platform's roots.
        let ca = pem_file(&p, "right");
        let t = new("localhost", Some(&ca)).unwrap();
        let mut s = server(&p);
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_OK);
        assert_eq!(state(t) & TACKY_TLS_HANDSHAKING, 0);
        unsafe { tacky_tls_destroy(t) };
        let _ = std::fs::remove_file(ca);
        let _ = p.der;
    }

    fn new_trusting(name: &str, overrides: &str) -> Result<*mut TackyTls, (c_int, String)> {
        let n = cstr(name);
        let o = cstr(overrides);
        let mut t = ptr::null_mut();
        // SAFETY: valid strings and out pointer.
        let rc = unsafe { tacky_tls_new_trusting_json(n.as_ptr(), ptr::null(), o.as_ptr(), &mut t) };
        if rc == TACKY_TLS_OK { Ok(t) } else { Err((rc, last_error())) }
    }

    #[test]
    fn a_refused_certificate_is_reported_in_the_info_and_its_pin_lets_it_through() {
        let p = peer(&["localhost"]);
        let sha = tacky_xmpp::certtrust::fingerprint_hex(&tacky_xmpp::certtrust::fingerprint(&p.der));
        let t = new("localhost", None).unwrap();
        assert!(info(t)["certificate"].is_null(), "nothing refused yet");
        let mut s = server(&p);
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_E_TLS);
        let c = info(t)["certificate"].clone();
        assert_eq!((c["host"].as_str(), c["reason"].as_str()), (Some("localhost"), Some("self_signed")));
        assert_eq!(c["sha256"].as_str(), Some(sha.as_str()));
        unsafe { tacky_tls_destroy(t) };
        // The pin of exactly that certificate, and the handshake completes.
        let t = new_trusting("localhost", &format!(r#"[{{"host":"localhost","sha256":"{sha}"}}]"#)).unwrap();
        let mut s = server(&p);
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_OK);
        assert_eq!(state(t) & TACKY_TLS_HANDSHAKING, 0);
        assert!(info(t)["certificate"].is_null());
        unsafe { tacky_tls_destroy(t) };
        // A pin for another host does nothing here; an exception does.
        let t = new_trusting("localhost", &format!(r#"[{{"host":"elsewhere","sha256":"{sha}"}}]"#)).unwrap();
        assert_eq!(shuttle(t, &mut server(&p), usize::MAX), TACKY_TLS_E_TLS);
        unsafe { tacky_tls_destroy(t) };
        let t = new_trusting("localhost", r#"[{"host":"localhost","ignore_until":99999999999}]"#).unwrap();
        assert_eq!(shuttle(t, &mut server(&p), usize::MAX), TACKY_TLS_OK);
        unsafe { tacky_tls_destroy(t) };
        // Empty text is none; a malformed array is refused.
        let t = new_trusting("localhost", "").unwrap();
        unsafe { tacky_tls_destroy(t) };
        assert_eq!(new_trusting("localhost", "{").unwrap_err().0, TACKY_TLS_E_ARG);
        assert_eq!(new_trusting("localhost", r#"[{"host":"x","sha256":"zz"}]"#).unwrap_err().0, TACKY_TLS_E_ARG);
    }

    fn new_trusting_c(name: &str, overrides: &[(&str, &str, i64)]) -> Result<*mut TackyTls, (c_int, String)> {
        let n = cstr(name);
        let ov: Vec<tacky_trust_override_t> = overrides
            .iter()
            .map(|(h, s, u)| tacky_trust_override_t {
                host: crate::view::tacky_str_t::of(h),
                sha256_hex: crate::view::tacky_str_t::of(s),
                ignore_until: *u,
            })
            .collect();
        let mut t = ptr::null_mut();
        // SAFETY: valid strings, array and out pointer.
        let rc = unsafe { tacky_tls_new_trusting(n.as_ptr(), ptr::null(), ov.as_ptr(), ov.len(), &mut t) };
        if rc == TACKY_TLS_OK { Ok(t) } else { Err((rc, last_error())) }
    }

    /// The struct form: what `tacky_tls_info` fills, its strings and report
    /// read back as a host reads them.
    struct Info {
        protocol: String,
        alpn: String,
        server_name: String,
        error: String,
        handshaking: u8,
        cert: Option<(String, String, [u8; 32], i64)>,
    }

    fn info_c(t: *mut TackyTls) -> Info {
        let mut i = std::mem::MaybeUninit::<tacky_tls_info_t>::uninit();
        // SAFETY: live handle, valid out pointer.
        assert_eq!(unsafe { tacky_tls_info(t, i.as_mut_ptr()) }, TACKY_TLS_OK);
        // SAFETY: filled on OK.
        let i = unsafe { i.assume_init() };
        let s = |x: &crate::view::tacky_str_t| unsafe { x.as_str("info") }.unwrap().to_owned();
        Info {
            protocol: s(&i.protocol),
            alpn: s(&i.alpn),
            server_name: s(&i.server_name),
            error: s(&i.error),
            handshaking: i.handshaking,
            cert: (!i.certificate.is_null()).then(|| {
                // SAFETY: the handle's report, alive until the next info.
                let c = unsafe { &*i.certificate };
                (s(&c.host), s(&c.reason), c.sha256, c.not_after)
            }),
        }
    }

    #[test]
    fn the_struct_forms_pin_report_and_describe_like_the_json_ones() {
        let p = peer(&["localhost"]);
        let fp = tacky_xmpp::certtrust::fingerprint(&p.der);
        let sha = tacky_xmpp::certtrust::fingerprint_hex(&fp);
        // Refused, and the report is in the struct.
        let t = new_trusting_c("localhost", &[]).unwrap();
        let i = info_c(t);
        assert!(i.cert.is_none() && i.handshaking == 1 && i.protocol.is_empty(), "nothing refused yet");
        assert_eq!(i.server_name, "localhost");
        assert_eq!(shuttle(t, &mut server(&p), usize::MAX), TACKY_TLS_E_TLS);
        let i = info_c(t);
        let (host, reason, hash, not_after) = i.cert.unwrap();
        assert_eq!((host.as_str(), reason.as_str(), hash), ("localhost", "self_signed", fp));
        assert!(not_after > 0, "rcgen's certificate has a notAfter");
        assert!(i.error.starts_with("tls: "), "{}", i.error);
        unsafe { tacky_tls_destroy(t) };
        // Pinned by its hash (colons and all), the handshake completes and
        // the struct says what was negotiated.
        let t = new_trusting_c("localhost", &[("localhost", &sha, 0)]).unwrap();
        assert_eq!(shuttle(t, &mut server(&p), usize::MAX), TACKY_TLS_OK);
        let i = info_c(t);
        assert!(i.cert.is_none());
        assert_eq!((i.handshaking, i.alpn.as_str(), i.error.as_str()), (0, "http/1.1", ""));
        assert!(i.protocol.starts_with("TLSv1_"), "{}", i.protocol);
        unsafe { tacky_tls_destroy(t) };
        // Another host's pin does nothing; an exception does; a negative
        // ignore_until is none.
        let t = new_trusting_c("localhost", &[("elsewhere", &sha, 0)]).unwrap();
        assert_eq!(shuttle(t, &mut server(&p), usize::MAX), TACKY_TLS_E_TLS);
        unsafe { tacky_tls_destroy(t) };
        let t = new_trusting_c("localhost", &[("localhost", "", 99_999_999_999)]).unwrap();
        assert_eq!(shuttle(t, &mut server(&p), usize::MAX), TACKY_TLS_OK);
        unsafe { tacky_tls_destroy(t) };
        let t = new_trusting_c("localhost", &[("localhost", "", -1)]).unwrap();
        assert_eq!(shuttle(t, &mut server(&p), usize::MAX), TACKY_TLS_E_TLS);
        unsafe { tacky_tls_destroy(t) };
        // Refused by name: no host, a hash that is not one.
        assert_eq!(new_trusting_c("localhost", &[("", &sha, 0)]).unwrap_err().0, TACKY_TLS_E_ARG);
        let (rc, m) = new_trusting_c("localhost", &[("x", "zz", 0)]).unwrap_err();
        assert!(rc == TACKY_TLS_E_ARG && m.contains("SHA-256"), "{rc} {m}");
    }

    #[test]
    fn a_wrong_name_is_refused() {
        let p = peer(&["localhost"]);
        let ca = pem_file(&p, "name");
        let t = new("elsewhere.test", Some(&ca)).unwrap();
        let mut s = server(&p);
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_E_TLS);
        let msg = last_error();
        assert!(msg.contains("not valid for name"), "{msg}");
        unsafe { tacky_tls_destroy(t) };
        let _ = std::fs::remove_file(ca);
    }

    #[test]
    fn truncation_is_reported_and_close_notify_is_not() {
        let p = peer(&["localhost"]);
        let ca = pem_file(&p, "trunc");
        // Truncated: the data, then the socket ends with no close_notify.
        let t = new("localhost", Some(&ca)).unwrap();
        let mut s = server(&p);
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_OK);
        s.writer().write_all(b"partial").unwrap();
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_OK);
        assert_eq!(unsafe { tacky_tls_eof(t) }, TACKY_TLS_OK);
        let (body, rc) = read_all(t);
        assert_eq!((body.as_slice(), rc), (&b"partial"[..], TACKY_TLS_E_TLS));
        assert!(last_error().contains("truncated"), "{}", last_error());
        // Nothing may be fed after the end.
        assert_eq!(feed(t, b"x"), TACKY_TLS_E_TLS);
        unsafe { tacky_tls_destroy(t) };
        // Clean: close_notify, then the socket ends.
        let t = new("localhost", Some(&ca)).unwrap();
        let mut s = server(&p);
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_OK);
        s.writer().write_all(b"whole").unwrap();
        s.send_close_notify();
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_OK);
        // What follows close_notify on the socket is not the connection's.
        assert_eq!(feed(t, b"stray bytes after the close"), TACKY_TLS_OK);
        assert_eq!(unsafe { tacky_tls_eof(t) }, TACKY_TLS_OK);
        assert_eq!(feed(t, b"x"), TACKY_TLS_E_ARG);
        let (body, rc) = read_all(t);
        assert_eq!((body.as_slice(), rc), (&b"whole"[..], TACKY_TLS_EOF));
        unsafe { tacky_tls_destroy(t) };
        // During the handshake.
        let t = new("localhost", Some(&ca)).unwrap();
        let _ = take(t);
        assert_eq!(unsafe { tacky_tls_eof(t) }, TACKY_TLS_OK);
        assert_eq!(read_all(t).1, TACKY_TLS_E_TLS);
        assert!(last_error().contains("during the handshake"), "{}", last_error());
        unsafe { tacky_tls_destroy(t) };
        let _ = std::fs::remove_file(ca);
    }

    /// More plaintext pending than rustls buffers (16 KiB) when the end of
    /// the socket is told: rustls refused that empty read before it noted
    /// the end, the refusal was dropped and never retried, and once the
    /// plaintext was read out every read answered WOULDBLOCK where the
    /// truncation should have been reported.
    #[test]
    fn truncation_is_reported_when_the_end_comes_with_a_full_plaintext_buffer() {
        let p = peer(&["localhost"]);
        let ca = pem_file(&p, "trunc-full");
        let t = new("localhost", Some(&ca)).unwrap();
        let mut s = server(&p);
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_OK);
        let big = vec![b'z'; 32_768];
        s.writer().write_all(&big).unwrap();
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_OK);
        assert_eq!(unsafe { tacky_tls_eof(t) }, TACKY_TLS_OK);
        let mut out = Vec::new();
        let rc = loop {
            let mut buf = vec![0u8; 4096];
            let mut got = 0;
            let rc = unsafe { tacky_tls_read(t, buf.as_mut_ptr(), buf.len(), &mut got) };
            if rc != TACKY_TLS_OK {
                break rc;
            }
            out.extend_from_slice(&buf[..got]);
        };
        assert_eq!(out.len(), big.len());
        assert_eq!(rc, TACKY_TLS_E_TLS, "{}", last_error());
        assert!(last_error().contains("truncated"), "{}", last_error());
        unsafe { tacky_tls_destroy(t) };
        let _ = std::fs::remove_file(ca);
    }

    #[test]
    fn garbage_from_the_peer_is_a_tls_error() {
        let t = new("localhost", None).unwrap();
        let _ = take(t);
        assert_eq!(feed(t, b"HTTP/1.1 400 Bad Request\r\n\r\n"), TACKY_TLS_E_TLS);
        assert!(last_error().starts_with("tls: "), "{}", last_error());
        unsafe { tacky_tls_destroy(t) };
    }

    #[test]
    fn bad_arguments() {
        assert_eq!(new("not a name!", None).unwrap_err().0, TACKY_TLS_E_ARG);
        assert_eq!(new("", None).unwrap_err().0, TACKY_TLS_E_ARG);
        let (rc, msg) = new("localhost", Some(std::path::Path::new("/nonexistent/ca.pem"))).unwrap_err();
        assert!(rc == TACKY_TLS_E_ARG && msg.contains("ca_file"), "{rc} {msg}");
        let empty = std::env::temp_dir().join(format!("tacky-tls-empty-{}.pem", std::process::id()));
        std::fs::write(&empty, "no certificate here\n").unwrap();
        assert_eq!(new("localhost", Some(&empty)).unwrap_err().0, TACKY_TLS_E_ARG);
        let _ = std::fs::remove_file(empty);
        // An IP address is a name too.
        let t = new("127.0.0.1", None).unwrap();
        unsafe { tacky_tls_destroy(t) };
        // Nulls.
        let mut out = ptr::null_mut();
        assert_eq!(unsafe { tacky_tls_new(ptr::null(), ptr::null(), &mut out) }, TACKY_TLS_E_ARG);
        let n = cstr("localhost");
        assert_eq!(unsafe { tacky_tls_new(n.as_ptr(), ptr::null(), ptr::null_mut()) }, TACKY_TLS_E_ARG);
        let bad = [0xffu8, 0];
        assert_eq!(unsafe { tacky_tls_new(bad.as_ptr().cast(), ptr::null(), &mut out) }, TACKY_TLS_E_ARG);
        assert_eq!(unsafe { tacky_tls_new(n.as_ptr(), bad.as_ptr().cast(), &mut out) }, TACKY_TLS_E_ARG);
        assert_eq!(unsafe { tacky_tls_new_trusting_json(n.as_ptr(), ptr::null(), bad.as_ptr().cast(), &mut out) }, TACKY_TLS_E_ARG);
        assert_eq!(last_error(), "overrides: not UTF-8");
        let mut p = ptr::null_mut();
        let mut len = 0;
        let mut got = 0;
        let null = ptr::null_mut::<TackyTls>();
        assert_eq!(unsafe { tacky_tls_feed(null, ptr::null(), 0) }, TACKY_TLS_E_ARG);
        assert_eq!(unsafe { tacky_tls_take(null, &mut p, &mut len) }, TACKY_TLS_E_ARG);
        assert_eq!(unsafe { tacky_tls_write(null, ptr::null(), 0) }, TACKY_TLS_E_ARG);
        assert_eq!(unsafe { tacky_tls_read(null, ptr::null_mut(), 0, &mut got) }, TACKY_TLS_E_ARG);
        assert_eq!(unsafe { tacky_tls_state(null) }, -1);
        assert_eq!(unsafe { tacky_tls_info_json(null, &mut p, &mut len) }, TACKY_TLS_E_ARG);
        let mut st = std::mem::MaybeUninit::<tacky_tls_info_t>::uninit();
        assert_eq!(unsafe { tacky_tls_info(null, st.as_mut_ptr()) }, TACKY_TLS_E_ARG);
        let live = new("localhost", None).unwrap();
        assert_eq!(unsafe { tacky_tls_info(live, ptr::null_mut()) }, TACKY_TLS_E_ARG);
        unsafe { tacky_tls_destroy(live) };
        assert_eq!(unsafe { tacky_tls_new_trusting(n.as_ptr(), ptr::null(), ptr::null(), 1, &mut out) }, TACKY_TLS_E_ARG);
        assert!(last_error().contains("NULL"), "{}", last_error());
        assert_eq!(unsafe { tacky_tls_close(null) }, TACKY_TLS_E_ARG);
        assert_eq!(unsafe { tacky_tls_eof(null) }, TACKY_TLS_E_ARG);
        unsafe { tacky_tls_free(ptr::null_mut(), 0) };
        unsafe { tacky_tls_destroy(null) };
        // Empty feeds, writes and reads are fine on a live handle.
        let t = new("localhost", None).unwrap();
        assert_eq!(unsafe { tacky_tls_feed(t, ptr::null(), 0) }, TACKY_TLS_OK);
        assert_eq!(unsafe { tacky_tls_write(t, ptr::null(), 0) }, TACKY_TLS_OK);
        assert_eq!(unsafe { tacky_tls_read(t, ptr::null_mut(), 0, &mut got) }, TACKY_TLS_WOULDBLOCK);
        assert_eq!(unsafe { tacky_tls_feed(t, ptr::null(), 1) }, TACKY_TLS_E_ARG);
        unsafe { tacky_tls_destroy(t) };
    }


    /// A ServerHello claiming 65,520 bytes, in records of 16 KiB: within
    /// what TLS allows a handshake message, past the 64 KiB rustls buffers
    /// for one (record headers included). Refused as a TLS error, whether a
    /// feed or the end of the socket is what finds the buffer full.
    #[test]
    fn a_handshake_message_past_the_buffer_is_refused_by_the_feed_or_the_end() {
        let mut wire = Vec::new();
        let mut payload = vec![2u8, 0x00, 0xff, 0xf0];
        payload.resize(0xfff4, 0);
        for chunk in payload.chunks(16384) {
            wire.extend_from_slice(&[22, 3, 3]);
            wire.extend_from_slice(&u16::try_from(chunk.len()).unwrap().to_be_bytes());
            wire.extend_from_slice(chunk);
        }
        // A byte at a time, to find where the buffer fills.
        let t = new("localhost", None).unwrap();
        let _ = take(t);
        let taken = wire.iter().position(|b| feed(t, std::slice::from_ref(b)) != TACKY_TLS_OK).expect("refused before the end");
        assert_eq!(last_error(), "tls: message buffer full");
        assert_ne!(state(t) & TACKY_TLS_FAILED, 0);
        assert!(info(t)["error"].as_str().unwrap().contains("buffer full"));
        unsafe { tacky_tls_destroy(t) };
        // All of it in one feed: refused there.
        let t = new("localhost", None).unwrap();
        let _ = take(t);
        assert_eq!(feed(t, &wire), TACKY_TLS_E_TLS);
        assert_eq!(last_error(), "tls: message buffer full");
        unsafe { tacky_tls_destroy(t) };
        // Exactly what fits, then the end of the socket: the end is what
        // cannot be told, and that is the error.
        let t = new("localhost", None).unwrap();
        let _ = take(t);
        assert_eq!(feed(t, &wire[..taken]), TACKY_TLS_OK);
        assert_eq!(state(t) & TACKY_TLS_FAILED, 0);
        assert_eq!(unsafe { tacky_tls_eof(t) }, TACKY_TLS_E_TLS);
        assert_eq!(last_error(), "tls: message buffer full");
        assert_eq!(read_all(t).1, TACKY_TLS_E_TLS);
        unsafe { tacky_tls_destroy(t) };
    }

    /// A server that will not speak the client's protocol says so with an
    /// alert, which reaches the client as the failure.
    #[test]
    fn a_server_refusing_the_alpn_is_a_tls_error_with_its_alert() {
        let p = peer(&["localhost"]);
        let ca = pem_file(&p, "alpn");
        let mut config = (*p.config).clone();
        config.alpn_protocols = vec![b"h2".to_vec()];
        let t = new("localhost", Some(&ca)).unwrap();
        let mut s = rustls::ServerConnection::new(Arc::new(config)).unwrap();
        assert_eq!(shuttle(t, &mut s, usize::MAX), TACKY_TLS_E_TLS);
        let msg = last_error();
        assert!(msg.contains("NoApplicationProtocol"), "{msg}");
        assert_ne!(state(t) & TACKY_TLS_FAILED, 0);
        unsafe { tacky_tls_destroy(t) };
        let _ = std::fs::remove_file(ca);
    }

    #[test]
    fn a_handle_debugs_as_opaque() {
        let t = new("localhost", None).unwrap();
        // SAFETY: live handle.
        assert_eq!(format!("{:?}", unsafe { &*t }), "TackyTls { .. }");
        unsafe { tacky_tls_destroy(t) };
    }
}
