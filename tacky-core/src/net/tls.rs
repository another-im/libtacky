//! The sans-io TLS client under `tacky_net_tls_*` (`ffi::net::tls`): one
//! rustls `ClientConnection` the host feeds ciphertext and takes it from,
//! over the stream core's own `tls_config` (the platform's roots, a PEM
//! anchor beside them, the pins and exceptions, and the verdicts saying
//! which of them let a certificate through), ALPN `http/1.1`. No
//! socket: the host's own connection (`ffi::net::socket`, or any other)
//! carries the bytes.

use std::io::{ErrorKind, Read, Write};
use std::sync::Arc;

use rustls::ClientConnection;
use crate::stream::transport::{TlsTrust, Verdicts, tls_config_flagged};

use crate::view::{CertReportView, tacky_str_t, tacky_net_tls_info_t};

use std::ffi::c_int;
use std::ptr;

use crate::ffi::net::tls::*;

#[cfg(test)]
thread_local! {
    /// Bytes `pump` moved down by dropping taken ones on this thread, for
    /// the tests' bound (kept out of `Tls`, whose layout tests share).
    pub(crate) static SHIFTED: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

/// What `read` found.
pub(crate) enum Got {
    Data(usize),
    WouldBlock,
    Eof,
}

pub(crate) struct Tls {
    conn: ClientConnection,
    server_name: String,
    /// Ciphertext fed and not yet taken in by rustls (its plaintext
    /// buffer was full): `inbuf[inpos..]`, the bytes before `inpos`
    /// taken and not yet dropped (`pump`).
    inbuf: Vec<u8>,
    inpos: usize,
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
    rejected: crate::stream::certtrust::RejectionSlot,
    /// Raised by this connection's verifier when the certificate passed
    /// only by an exception or by a pin, as the stream's link says: `info`
    /// hands them on, so that a host can keep credentials off a connection
    /// whose certificate anyone on the path could have presented.
    verdicts: Verdicts,
    /// What the last `tacky_net_tls_info` handed out points into, kept
    /// until the next one or the handle's end. A cell because the call
    /// takes a const handle; the handle is one thread's at a time.
    info: std::cell::RefCell<Option<InfoStore>>,
}

/// The strings and the report of one `tacky_net_tls_info_t`.
pub(crate) struct InfoStore {
    text: Vec<u8>,
    cert: Option<CertReportView>,
}

impl Drop for InfoStore {
    fn drop(&mut self) {
        crate::view::wipe(&mut self.text);
    }
}

pub(crate) fn new(
    server_name: &str,
    ca_file: &str,
    overrides: Vec<crate::stream::certtrust::CertOverride>,
) -> Result<Tls, (c_int, String)> {
    let name = crate::stream::certtrust::server_name(server_name)
        .map_err(|e| (TACKY_NET_TLS_E_ARG, format!("bad server name {server_name:?}: {e}")))?;
    let mut trust = if ca_file.is_empty() {
        TlsTrust::native()
    } else {
        let pem = std::fs::read_to_string(ca_file).map_err(|e| (TACKY_NET_TLS_E_ARG, format!("ca_file {ca_file}: {e}")))?;
        TlsTrust::from_pem(&pem).map_err(|e| (TACKY_NET_TLS_E_ARG, format!("ca_file {ca_file}: {e}")))?
    };
    trust.overrides = overrides;
    let rejected = trust.rejected.clone();
    let verdicts = Verdicts::default();
    let base = tls_config_flagged(&trust, &verdicts).map_err(|e| (TACKY_NET_TLS_E_TLS, format!("tls: {e}")))?;
    let mut config = (*base).clone();
    config.alpn_protocols = vec![b"http/1.1".to_vec()];
    let mut conn = ClientConnection::new(Arc::new(config), name).map_err(|e| (TACKY_NET_TLS_E_TLS, format!("tls: {e}")))?;
    // Plaintext written during the handshake, and records not yet taken,
    // are held without a bound: the channel above takes after every
    // write and applies its own backpressure.
    conn.set_buffer_limit(None);
    Ok(Tls {
        conn,
        server_name: server_name.to_owned(),
        inbuf: Vec::new(),
        inpos: 0,
        plain: 0,
        peer_closed: false,
        eof: false,
        eof_told: false,
        closed: false,
        failed: None,
        rejected,
        verdicts,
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
        // rustls takes a record or so (about 4 KiB) per read_tls, and
        // takes none while its plaintext buffer is full: what it took is
        // passed over by `inpos` and dropped from the front once at least
        // half the buffer is taken, rather than the rest moved down after
        // every read (a megabyte fed at once was some 250 moves of what
        // remained, and as many again while reads made room).
        let took = self.take_in();
        if self.inpos == self.inbuf.len() {
            self.inbuf.clear();
            self.inpos = 0;
        } else if self.inpos > 0 && self.inpos >= self.inbuf.len() / 2 {
            #[cfg(test)]
            SHIFTED.with(|c| c.set(c.get() + self.inbuf.len() - self.inpos));
            self.inbuf.drain(..self.inpos);
            self.inpos = 0;
        }
        took?;
        if self.inpos < self.inbuf.len() {
            // Its plaintext buffer is full: the rest, and the end after
            // it, wait for a read.
            return Ok(());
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

    /// The ciphertext loop of `pump`: `inbuf[inpos..]` to rustls,
    /// `inpos` past every byte it took (or that follows a close_notify).
    fn take_in(&mut self) -> Result<(), String> {
        while self.inpos < self.inbuf.len() {
            let mut rd: &[u8] = &self.inbuf[self.inpos..];
            match self.conn.read_tls(&mut rd) {
                // close_notify received: whatever follows it is not
                // part of the connection.
                Ok(0) => self.inpos = self.inbuf.len(),
                Ok(n) => self.inpos += n,
                // Its plaintext buffer is full: the rest waits for a read.
                Err(_) if self.plain > 0 => return Ok(()),
                Err(e) => return self.fail(format!("tls: {e}")),
            }
            self.process()?;
        }
        Ok(())
    }

    pub fn feed(&mut self, bytes: &[u8]) -> Result<(), (c_int, String)> {
        self.check().map_err(|m| (TACKY_NET_TLS_E_TLS, m))?;
        if self.eof {
            return Err((TACKY_NET_TLS_E_ARG, "tls: ciphertext fed after the end of the socket".into()));
        }
        self.inbuf.extend_from_slice(bytes);
        self.pump().map_err(|m| (TACKY_NET_TLS_E_TLS, m))
    }

    pub fn take(&mut self) -> Vec<u8> {
        let mut out = Vec::new();
        // Into a Vec a write cannot fail, nor write nothing while one is wanted.
        while self.conn.wants_write() && self.conn.write_tls(&mut out).is_ok_and(|n| n > 0) {}
        out
    }

    pub fn write(&mut self, plain: &[u8]) -> Result<(), (c_int, String)> {
        self.check().map_err(|m| (TACKY_NET_TLS_E_TLS, m))?;
        if self.closed {
            return Err((TACKY_NET_TLS_E_ARG, "tls: write after close".into()));
        }
        if let Err(e) = self.conn.writer().write_all(plain) {
            let m = format!("tls: {e}");
            self.failed = Some(m.clone());
            return Err((TACKY_NET_TLS_E_TLS, m));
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
            s |= TACKY_NET_TLS_HANDSHAKING;
        }
        if self.conn.wants_write() {
            s |= TACKY_NET_TLS_WANTS_WRITE;
        }
        if self.plain > 0 {
            s |= TACKY_NET_TLS_HAS_PLAINTEXT;
        }
        if self.peer_closed {
            s |= TACKY_NET_TLS_PEER_CLOSED;
        }
        if self.failed.is_some() {
            s |= TACKY_NET_TLS_FAILED;
        }
        s
    }

    /// What was negotiated, into `out`, its strings and report kept in
    /// the handle until the next call of this.
    pub fn info_struct(&self, out: &mut tacky_net_tls_info_t) {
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
        *out = tacky_net_tls_info_t {
            protocol,
            cipher,
            alpn,
            server_name,
            error,
            handshaking: u8::from(self.conn.is_handshaking()),
            peer_closed: u8::from(self.peer_closed),
            exception: u8::from(self.verdicts.excepted.get()),
            pinned: u8::from(self.verdicts.pinned.get()),
            certificate: store.cert.as_ref().map_or(ptr::null(), CertReportView::as_ptr),
        };
        *self.info.borrow_mut() = Some(store);
    }

}
