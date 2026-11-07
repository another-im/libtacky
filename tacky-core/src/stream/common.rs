//! What both implementations of the stream share: the vocabulary of the
//! handle's interface (where to connect, the TLS policy, why a connection
//! ended, a log line's level, a header, the counters, a refused call) and
//! the stream header's text both ways. The native I/O thread
//! (`conn`) and the page's WebSocket (`browser`) each define the
//! rest -- [`crate::stream::Config`], [`crate::stream::Link`],
//! [`crate::stream::Event`] and [`crate::stream::Stream`] -- over these.

use std::time::Duration;

use minidom::Element;
use super::xml::{Framing, NS_CLIENT, NS_COMPONENT, NS_FRAMING, NS_STREAM};

const NS_XML: &str = "http://www.w3.org/XML/1998/namespace";

/// How long a polite close waits for the server's footer (the runner's
/// `CLOSE_GRACE`).
pub const CLOSE_GRACE: Duration = Duration::from_secs(2);

/// Bytes the host may have sent that are not on the wire yet (`queued_out`):
/// eight of the writer's largest elements. A send that would pass it ends
/// the connection, CLOSED io, instead of growing the outbox behind a server
/// that has stopped reading.
pub const OUTPUT_CAP: usize = 8 << 20;

const _: () = assert!(OUTPUT_CAP >= 8 * super::xml::MAX_STANZA_BYTES);

/// The CLOSED reason of a send past [`OUTPUT_CAP`].
pub(crate) fn output_cap_reason(queued: u64, len: usize) -> String {
    format!(
        "the server is not reading: {queued} bytes wait to go out, and {len} more would pass the bound of {OUTPUT_CAP}"
    )
}

/// Where to connect.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Endpoint {
    /// Look the domain up: SRV (`_xmpps-client`, `_xmpp-client`), then the
    /// domain on 5222.
    Srv,
    /// A named host: TLS from the first byte with `direct_tls`, else
    /// STARTTLS as the policy says. Port 0 is 5222, or 5223 with direct TLS.
    Tcp {
        /// The host to dial.
        host: String,
        /// The port; 0 for the default.
        port: u16,
        /// XEP-0368 direct TLS.
        direct_tls: bool,
    },
    /// RFC 7395: `ws://` or `wss://`.
    WebSocket {
        /// The URL.
        url: String,
    },
}

/// What the connection does about TLS.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TlsPolicy {
    /// STARTTLS or direct TLS, or no stream.
    Required,
    /// STARTTLS when offered; features without it are handed over in the
    /// clear (the core's header then counts as the host's first open).
    Prefer,
    /// Plain TCP: components and tests.
    None,
}

/// Why the connection ended; the numbers are `TACKY_STREAM_CLOSED_*`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum ClosedCode {
    /// A socket error, or the server's XML refused (not well-formed).
    Io = 1,
    /// The handshake or a record failed, or TLS was required and not to be had.
    Tls = 2,
    /// The certificate was refused (a CERT event came first; never in the browser).
    Cert = 3,
    /// A step outlived its timeout.
    Timeout = 4,
    /// No address for the domain.
    Resolve = 5,
    /// The connection ended: the server's EOF, or the host's close.
    Eof = 6,
    /// Every candidate refused the connection.
    Refused = 7,
    /// The reader refused a stanza too large to skip: past the skip
    /// ceiling, or with a token past the token bound (a stanza over one of
    /// the per-stanza caps short of that is skipped, not fatal). The host
    /// does not resume such a stream: the server would replay the stanza.
    Oversize = 8,
}

/// A LOG event's level; the numbers are `TACKY_STREAM_LOG_*`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum LogLevel {
    /// Error.
    Error = 1,
    /// Warning.
    Warn = 2,
    /// Information.
    Info = 3,
    /// Debugging detail.
    Debug = 4,
}

/// A TRACE event's direction; the numbers are `TACKY_STREAM_TRACE_*`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum TraceDir {
    /// From the server.
    In = 0,
    /// To the server.
    Out = 1,
}

/// A refused call; the variants are `TACKY_STREAM_E_*`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StreamError {
    /// A value the call does not take.
    Arg(String),
    /// Not in this state.
    State(String),
    /// The connection has ended.
    Closed,
    /// No such binding here.
    Unavailable(String),
}

impl core::fmt::Display for StreamError {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::Arg(m) | Self::State(m) | Self::Unavailable(m) => f.write_str(m),
            Self::Closed => f.write_str("the connection has ended"),
        }
    }
}

/// A stream header, either way: the server's (HEADER) and the one the host
/// writes ([`crate::stream::Stream::open`], which reads only the attributes). The
/// attributes are `(namespace, name, value)`, the namespace "" for an
/// unqualified one; an unqualified `xmlns` is the stream's content
/// namespace, the one attribute that declares one.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Header {
    /// `stream` or `open`.
    pub tag: String,
    /// `http://etherx.jabber.org/streams` or the framing namespace.
    pub ns: String,
    /// The attributes.
    pub attrs: Vec<(String, String, String)>,
}

impl Header {
    /// The value of the unqualified attribute `name`.
    pub fn attr(&self, name: &str) -> Option<&str> {
        self.attrs.iter().find(|(ns, n, _)| ns.is_empty() && n == name).map(|(_, _, v)| v.as_str())
    }
}

/// Counters, as `tacky_stream_stats_t`.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Stats {
    /// Plaintext bytes read.
    pub bytes_in: u64,
    /// Plaintext bytes written.
    pub bytes_out: u64,
    /// [`now_ms`] of the last read; 0 none yet.
    pub last_read_ms: u64,
    /// Bytes the host sent that are not on the wire yet.
    pub queued_out: u64,
}

/// Milliseconds on the monotonic clock, from an origin of this process's
/// choosing (never 0).
pub fn now_ms() -> u64 {
    crate::ffi::err::now_ms()
}

/// The header as the event carries it: its attributes, and the content
/// namespace as `xmlns`.
pub(crate) fn header_event(h: &Element, framing: Framing) -> Header {
    let content = match framing {
        Framing::Open => h.prefixes.get(&None).cloned().unwrap_or_else(|| NS_CLIENT.to_owned()),
        Framing::Framed => NS_CLIENT.to_owned(),
    };
    let mut attrs: Vec<(String, String, String)> =
        h.attrs().iter().map(|((ns, name), value)| (ns.to_string(), name.to_string(), value.clone())).collect();
    attrs.push((String::new(), "xmlns".into(), content));
    Header { tag: h.name().to_owned(), ns: h.ns(), attrs }
}

pub(crate) fn nc(name: &'static str) -> rxml::NcName {
    rxml::NcName::try_from(name).unwrap_or_else(|_| unreachable!("{name} is an NcName"))
}

/// Text for an attribute value, or why XML cannot carry it.
pub(crate) fn escape(s: &str) -> Result<String, String> {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '\'' => out.push_str("&apos;"),
            '"' => out.push_str("&quot;"),
            '\t' | '\n' | '\r' => out.push_str(&format!("&#{};", c as u32)),
            c if (c as u32) < 0x20 || c == '\u{fffe}' || c == '\u{ffff}' => {
                return Err(format!("U+{:04X} is not an XML character", c as u32));
            }
            c => out.push(c),
        }
    }
    Ok(out)
}

/// Every CERTIFICATE block in a PEM text, as DER. Text outside the blocks is
/// ignored, which is what lets a file that carries a human-readable dump
/// beside each certificate (Android's system store does) be read as it is.
/// A block that does not close, or one that is not base64, is an error: a
/// trust anchor that silently added nothing would leave the handshake failing
/// for a reason nothing names. Here rather than beside the native trust, so
/// that the browser build refuses the `ca_pem` the native one does.
pub(crate) fn pem_certificates(pem: &str) -> Result<Vec<Vec<u8>>, String> {
    use base64::Engine;
    use base64::prelude::BASE64_STANDARD;

    let mut certs = Vec::new();
    let mut body: Option<String> = None;
    for line in pem.lines() {
        let line = line.trim();
        if line == "-----BEGIN CERTIFICATE-----" {
            body = Some(String::new());
        } else if line == "-----END CERTIFICATE-----" {
            let b64 = body.take().ok_or("pem: END CERTIFICATE without BEGIN")?;
            let der = BASE64_STANDARD.decode(b64).map_err(|e| format!("pem: bad base64 in certificate: {e}"))?;
            certs.push(der);
        } else if let Some(b) = body.as_mut() {
            b.push_str(line);
        }
    }
    if body.is_some() {
        return Err("pem: BEGIN CERTIFICATE without END".into());
    }
    Ok(certs)
}

/// The text of a stream header in `framing` from the host's `header`
/// (only its attributes are read; an unqualified `xmlns` is the content
/// namespace, `jabber:client` when absent), and whether that namespace is
/// `jabber:component:accept`. An attribute given twice is refused.
pub(crate) fn header_text(header: &Header, framing: Framing) -> Result<(String, bool), StreamError> {
    let mut content = NS_CLIENT.to_owned();
    let mut attrs = String::new();
    let mut names = std::collections::HashSet::new();
    for (ns, name, value) in &header.attrs {
        // Written as given, a name twice is a header no server parses.
        if !names.insert((ns.as_str(), name.as_str())) {
            return Err(StreamError::Arg(format!("open: attribute {name} given twice")));
        }
        if ns.is_empty() && name == "xmlns" {
            content.clone_from(value);
            continue;
        }
        let shown = if ns.is_empty() {
            if rxml::NcName::try_from(name.as_str()).is_err() {
                return Err(StreamError::Arg(format!("open: {name:?} is not an attribute name")));
            }
            name.clone()
        } else if ns == NS_XML && rxml::NcName::try_from(name.as_str()).is_ok() {
            format!("xml:{name}")
        } else {
            return Err(StreamError::Arg(format!("open: a header attribute in {ns}")));
        };
        attrs.push_str(&format!(" {shown}='{}'", escape(value).map_err(StreamError::Arg)?));
    }
    let content_esc = escape(&content).map_err(StreamError::Arg)?;
    let text = match framing {
        Framing::Open => {
            format!("<?xml version='1.0'?><stream:stream xmlns='{content_esc}' xmlns:stream='{NS_STREAM}'{attrs}>")
        }
        Framing::Framed => format!("<open xmlns='{NS_FRAMING}'{attrs}/>"),
    };
    // The reader's bounds, which a header written here must pass on the
    // other side too: its attributes with the declarations above among
    // them, and its length.
    let declared = names.len() - usize::from(names.contains(&("", "xmlns"))) + match framing {
        Framing::Open => 2,
        Framing::Framed => 1,
    };
    if declared > super::xml::MAX_ATTRIBUTES {
        return Err(StreamError::Arg(format!(
            "open: {declared} attributes with the declarations, over the {} a start tag may carry",
            super::xml::MAX_ATTRIBUTES
        )));
    }
    super::xml::check_written(text.len()).map_err(|m| StreamError::Arg(format!("open: {m}")))?;
    Ok((text, content == NS_COMPONENT))
}
