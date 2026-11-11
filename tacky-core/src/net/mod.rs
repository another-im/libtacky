//! The net subsystem: what a host needs for a protocol of its own over the
//! network, beside the stream core and over the same resolver, dial and
//! trust. Its C ABI is `ffi::net` (`tacky_net_*`).
//!
//! | module | holds |
//! |---|---|
//! | `socket` | a connected TCP socket by the stream core's resolve and RFC 8305 dial, within one timeout, cancellable (not in the browser build) |
//! | `tls` | the sans-io TLS client: one rustls connection the host moves the bytes of, under the stream core's `tls_config` and `TlsTrust` |
//! | `ws` | a WebSocket client: a thread per connection over the socket's dial, the stream core's TLS and a proxy, tungstenite's framing; in the browser build the page's WebSocket |

#[cfg(all(feature = "net", not(target_os = "emscripten")))]
pub mod socket;
#[cfg(feature = "net")]
pub(crate) mod tls;
pub mod ws;
