//! tacky-core: one core under every host, with protocol backends behind one
//! trait (ARCHITECTURE.md §8.3-§8.5, step 2).
//!
//! | module | what it holds |
//! |---|---|
//! | [`backend`] | the [`Backend`] trait and its vocabulary: [`Outbound`], [`Inbound`], [`NetworkEvent`], [`Status`], [`Capabilities`], [`Role`], [`OpId`] |
//! | `xmpp` (`net` or `browser`) | [`XmppBackend`]: tacky-xmpp's session driver, one per account, and the settings parser |
//! | [`host`] | [`Core`]: accounts in a role, network facts forwarded, and the frame dispatcher (`call` / `poll`) for the module `core` |
//! | [`tree`] | the JSON node tree a stanza crosses boundaries as |
//! | [`ffi`] | the C ABI every host links: `tacky_core_*` over [`Core`], `tacky_keyring_*` over tacky-keyring, the XML boundary (`axs_*`), a sans-io TLS client for the Tcl channel `tacky::tls` (`tacky_tls_*`) under the transfers' HTTP client in Tcl (lib/tackyhttp); no crypto: OMEMO is tacky-ratchet with omemo.tcl, the push envelope and hashcash tclcrypto over tacky-crypto |
//!
//! The C ABI over [`Core`] -- `tacky_core_open`, `tacky_core_call`,
//! `tacky_core_poll`, `tacky_core_durable`, `tacky_core_free`,
//! `tacky_core_destroy`, `tacky_core_last_error` -- is the [`ffi`] module, and this crate is the
//! one library every host links (`libtacky_core.a` or `libtacky_core.so`;
//! the module's front page says why there is only one). The headers are
//! `include/tacky_core.h` (hand-written) and `include/tacky_ffi.h` (generated
//! by cbindgen). Until 2026-09-29 the module was the crate another-xmpp-ffi.
//! The Tcl binding over that is `ext/tackycore` (`tacky::core
//! open|call|poll|destroy`).
//!
//! # What this step is and is not
//!
//! The items that cross the trait are protocol-level: a stanza as a node
//! tree. The domain vocabulary (a message with its body,
//! reply, reactions and attachments; a marker; a presence; a room join) is
//! step 3, when the domain moves into Rust. So is the liveness policy: the
//! core forwards the host's network facts to every backend, and the XMPP
//! runner keeps its backoff, offline hold and probe grace (LIVENESS.md §9).
//! Every Tacky session is an account on a core (connection.tcl).

#![warn(missing_docs)]

pub mod backend;
pub mod ffi;
pub mod host;
pub mod tree;
#[cfg(any(feature = "net", feature = "browser"))]
pub mod xmpp;

pub use backend::{
    AccountConfig, Backend, BackendError, Capabilities, ConsoleLine, Inbound, NetworkEvent, OpId, Outbound, Role,
    Status, Wake,
};
pub use host::Core;
#[cfg(any(feature = "net", feature = "browser"))]
pub use xmpp::XmppBackend;
