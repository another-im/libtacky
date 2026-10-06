//! The one trait every protocol implements, and the vocabulary it speaks.
//!
//! ARCHITECTURE.md §8.4 sketched it; this is the shape the code needed. In
//! this step (§8.5 step 2) [`Outbound`] and [`Inbound`] carry
//! *protocol-level* items: a stanza as the JSON node tree the FFI already
//! uses. The domain vocabulary the sketch names -- a
//! message with its body, reply, reactions and attachments, a read marker, a
//! presence, a room join -- is step 3's, when the domain moves into Rust and
//! each backend learns to turn those into its own wire.

use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use serde_json::{Value, json};

/// "Something is waiting in a queue, come and poll." Called from whatever
/// thread produced it (a transport thread); it must do
/// nothing but nudge the host's event loop.
pub type Wake = Arc<dyn Fn() + Send + Sync>;

/// Names one submitted operation, so its acknowledgement can be matched to
/// it. Unique across every backend in the process.
pub type OpId = u64;

static NEXT_OP: AtomicU64 = AtomicU64::new(1);

/// A fresh [`OpId`].
pub fn next_op() -> OpId {
    NEXT_OP.fetch_add(1, Ordering::Relaxed)
}

/// Whether this core is a client (one person's accounts) or a component (a
/// gateway host serving many through one server connection). In this step it
/// decides one default -- an XMPP account configured without a `mode` in the
/// component role is an XEP-0114 component -- and is reported by
/// `capabilities`; what else differs between the two is the domain's, step 3.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Role {
    /// One person's accounts.
    #[default]
    Client,
    /// A component: the directory host.
    Component,
}

impl Role {
    /// The word the frames use: `client` or `component`.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Client => "client",
            Self::Component => "component",
        }
    }

    /// The inverse of [`Role::as_str`].
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "client" => Some(Self::Client),
            "component" => Some(Self::Component),
            _ => None,
        }
    }
}

/// What a backend is configured with: the account, the core's role, and the
/// protocol's own settings as JSON (for XMPP the object
/// [`crate::xmpp::config_from_value`] reads, which the Tcl side builds with
/// `tacky::core settings`).
#[derive(Debug, Clone)]
pub struct AccountConfig {
    /// The account's name in the core (for XMPP, conventionally the bare JID).
    pub acc: String,
    /// The core's role.
    pub role: Role,
    /// The protocol's settings.
    pub settings: Value,
}

/// A fact about the network, from the host (LIVENESS.md §9).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NetworkEvent {
    /// Whether there is a network at all.
    Online(bool),
    /// An interface came or went, the address moved, the process woke up.
    Changed,
    /// Whether the user is looking (XEP-0352 for XMPP).
    Active(bool),
}

/// Something for a backend to send.
#[derive(Debug, Clone)]
pub enum Outbound {
    /// An XMPP stanza as a JSON node tree ([`crate::tree`]).
    Stanza(Value),
}

/// Something a backend has for the host, drained with [`Backend::poll`].
#[derive(Debug, Clone, PartialEq)]
pub enum Inbound {
    /// The unified connection state changed (the runner's words: `STATES` in
    /// tacky-xmpp).
    State(&'static str),
    /// The session is up. Follows `State("connected")`.
    Ready {
        /// A resume rather than a fresh bind.
        resumed: bool,
        /// The bound address, when the protocol has one.
        jid: Option<String>,
        /// What the server offered after authentication.
        features: Vec<String>,
        /// What was enabled inline (XEP-0386 Bind 2).
        inline: Vec<String>,
    },
    /// An inbound stanza and its stream count, for [`Backend::handled`].
    Stanza {
        /// The count.
        h: u32,
        /// The tree; `Null` for one that would not convert (never reached:
        /// the reader refuses such a stanza first).
        node: Value,
    },
    /// The server acknowledged these stanzas, oldest first: their ops where
    /// the backend knew them, and the stanzas themselves.
    Acked {
        /// The ops matched to acknowledged stanzas.
        ops: Vec<OpId>,
        /// The acknowledged stanzas as trees.
        stanzas: Vec<Value>,
    },
    /// A transport failure that will be retried.
    ConnError {
        /// Why.
        reason: String,
        /// The server's condition word, if it gave one.
        condition: Option<String>,
        /// The wait before the retry.
        retry_in_ms: u64,
    },
    /// Authentication or binding was refused; never retried.
    AuthError {
        /// Why.
        reason: String,
        /// The condition word.
        condition: Option<String>,
        /// The account's only credential (an XMPP FAST token) was refused
        /// as dead: the device has to be linked again. The credential is
        /// kept, for a refusal that turns out to be the server's mistake.
        relink: bool,
    },
    /// A failure that will not be retried (reconnect off).
    Disconnected {
        /// Why.
        reason: String,
        /// The condition word.
        condition: Option<String>,
    },
    /// One line of the backend's own log.
    Log {
        /// `verbose`, `debug`, `info` or `warning`.
        level: &'static str,
        /// The line.
        text: String,
    },
    /// A protocol event the core has no word of its own for yet: an XMPP
    /// extra such as an issued FAST token (`module` `xmpp`, `name`
    /// `FastToken`).
    Event {
        /// The module it came from.
        module: String,
        /// Its name.
        name: String,
        /// Its arguments.
        args: Value,
    },
}

/// One element of an account's stream as its XML console kept it
/// ([`Backend::console_backlog`]): the same fields as the `Console` event,
/// and when it was written or read.
#[derive(Clone, PartialEq, Eq)]
pub struct ConsoleLine {
    /// `in` or `out`.
    pub dir: &'static str,
    /// The element as text, credentials redacted, bounded.
    pub xml: String,
    /// The element's whole size in bytes.
    pub bytes: u64,
    /// When, milliseconds since the Unix epoch.
    pub ts: u64,
}

impl core::fmt::Debug for ConsoleLine {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        // The text is the user's to look at, not a log's.
        f.debug_struct("ConsoleLine").field("dir", &self.dir).field("bytes", &self.bytes).field("ts", &self.ts).finish()
    }
}

/// A snapshot of one account's backend.
#[derive(Debug, Clone, PartialEq)]
pub struct Status {
    /// The unified state word.
    pub state: &'static str,
    /// Whether items flow right now.
    pub ready: bool,
    /// The protocol's own snapshot (for XMPP the object `axs_status` gives).
    pub detail: Value,
}

/// What an account's protocol can do, so a host decides by data rather than
/// by which module is present. Coarse in this step; the domain's words
/// (edit, react, threads, e2e, calls) come with step 3.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Capabilities {
    /// `xmpp`.
    pub protocol: &'static str,
    /// Takes [`Outbound::Stanza`].
    pub stanzas: bool,
    /// Keeps a session across a reconnect (XEP-0198 resume).
    pub resume: bool,
    /// [`Backend::suspend`] means something.
    pub suspend: bool,
    /// [`NetworkEvent::Active`] reaches the wire (XEP-0352 offered).
    pub csi: bool,
    /// What the current connection's server offered, when known.
    pub features: Vec<String>,
}

impl Capabilities {
    /// The frame shape.
    pub fn to_json(&self) -> Value {
        json!({
            "protocol": self.protocol,
            "stanzas": self.stanzas,
            "resume": self.resume,
            "suspend": self.suspend,
            "csi": self.csi,
            "features": self.features,
        })
    }
}

/// Why a backend refused.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BackendError {
    /// A malformed argument: settings that do not parse, a tree that is not
    /// a stanza.
    Arg(String),
    /// Nothing configured to connect with.
    Closed(String),
    /// A thread or a process could not be started.
    Io(String),
    /// This protocol does not do that.
    Unsupported(&'static str),
}

impl core::fmt::Display for BackendError {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::Arg(m) | Self::Closed(m) | Self::Io(m) => f.write_str(m),
            Self::Unsupported(m) => write!(f, "unsupported: {m}"),
        }
    }
}

impl std::error::Error for BackendError {}

/// One account on one protocol. The core owns the account's lifecycle; the
/// backend owns the wire. In this step the liveness policy (backoff, the
/// offline hold, the probe grace) still lives in the XMPP runner and the core
/// only forwards [`NetworkEvent`]s; moving that policy up here, so a backend
/// reports facts and the core decides for every protocol, is step 3's.
pub trait Backend: Send {
    /// `xmpp`.
    fn kind(&self) -> &'static str;
    /// Store the settings; they take effect at the next [`Backend::connect`].
    fn configure(&mut self, account: &AccountConfig) -> Result<(), BackendError>;
    /// Dial.
    fn connect(&mut self) -> Result<(), BackendError>;
    /// Polite close: the resumable session is dropped, retries stop.
    fn close(&mut self);
    /// Keep the session for a host about to freeze; whether there was one.
    fn suspend(&mut self) -> bool;
    /// A fact about the network; whether anything was done beyond noting it.
    fn network(&mut self, ev: NetworkEvent) -> bool;
    /// Turn the account's XML console on or off; whether it is on now (a
    /// protocol without one says false), and, turned on, what its backlog
    /// held before (see [`Backend::console_ring`]), oldest first, in the
    /// same step. While on, every element written or read is also an
    /// [`Inbound::Event`] `Console`.
    fn console(&mut self, _on: bool) -> (bool, Vec<ConsoleLine>) {
        (false, Vec::new())
    }
    /// The console's backlog: keep the last `count` elements written or
    /// read, at most `bytes` bytes of their text, in memory, whether the
    /// console is on or not; 0 keeps nothing. The bounds now kept to
    /// ((0, 0) for a protocol without a console).
    fn console_ring(&mut self, _count: usize, _bytes: usize) -> (usize, usize) {
        (0, 0)
    }
    /// What the console's backlog holds, oldest first; it keeps holding it.
    fn console_backlog(&mut self) -> Vec<ConsoleLine> {
        Vec::new()
    }
    /// Queue something to send; the op names it in [`Inbound::Acked`].
    fn submit(&mut self, op: Outbound) -> Result<OpId, BackendError>;
    /// The host has written everything the inbound item `h` caused (the
    /// XMPP ack gate, §4.1). Recorded until [`Backend::durable`]; a no-op
    /// elsewhere.
    fn handled(&mut self, _h: u32) {}
    /// Everything the host has handled is on disk: release the acks it was
    /// holding (LOCALSTORE.md §4). A no-op elsewhere.
    fn durable(&mut self) {}
    /// The host has stored this credential, which an [`Inbound::Event`]
    /// issued (XMPP: the `FastToken` event's token), where its next process
    /// reads it: the backend may present it from now on. A no-op elsewhere.
    fn credential_stored(&mut self, _token: &str) {}
    /// The oldest undelivered item.
    fn poll(&mut self) -> Option<Inbound>;
    /// A snapshot.
    fn status(&self) -> Status;
    /// What this protocol can do.
    fn capabilities(&self) -> Capabilities;
}
