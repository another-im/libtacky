//! LiveKit's signalling (MatrixRTC's one transport, `type: livekit` in a
//! membership's foci, `m.livekit` in MSC4143's transports; a MUC2 voice
//! channel's SFU).
//!
//! [`proto`] is the signalling's protobuf; [`Session`] the client's state
//! machine over it.

pub mod proto;
mod session;

pub use session::{Event, Options, PROTOCOL, Session, SessionState, TrackKind, connect_url};
