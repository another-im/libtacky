//! LiveKit, the one MatrixRTC transport implemented (`type: livekit` in a
//! membership's foci, `m.livekit` in MSC4143's transports); others would be
//! siblings of this module.
//!
//! [`proto`] is the signalling's protobuf; [`Session`] the client's state
//! machine over it.

pub mod proto;
mod session;

pub use session::{Event, Options, PROTOCOL, Session, SessionState, TrackKind, connect_url};
