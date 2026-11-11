//! The net subsystem's C ABI (`tacky_net_*`), over [`crate::net`]: the
//! socket (`tacky_net_socket_*`, a connect handing over a connected TCP
//! socket, not in the browser build) and the
//! sans-io TLS client (`tacky_net_tls_*`, `tacky_tls_*` until 2026-10-07;
//! answering `TACKY_NET_TLS_E_UNAVAILABLE` without the `net` feature) and
//! the WebSocket client (`tacky_net_ws_*`, every build: natively a thread
//! per connection, in the browser the page's WebSocket). The
//! two meet in a host: the socket handed over carries the
//! records the TLS object takes and is fed. One error slot for both
//! (`tacky_net_last_error`, `tacky_net_tls_last_error`), the library's.

#[cfg(all(feature = "net", not(target_os = "emscripten")))]
pub mod socket;
pub mod tls;
pub mod ws;
