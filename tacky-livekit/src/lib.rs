//! A LiveKit client for a native device, without I/O.
//!
//! A call on a LiveKit SFU -- a Matrix call (MatrixRTC, MSC4143), a MUC2
//! voice channel -- runs its media through it: every participant opens one
//! WebSocket to it for signalling and two PeerConnections, publishes its own
//! tracks and subscribes to the others', and may encrypt each encoded frame
//! with a key of its own that it hands to the others (MatrixRTC: over Olm).
//! This crate is the part of that which is binary, hot or rule-heavy:
//!
//! - [`livekit`]: LiveKit's signalling, protocol 17. [`livekit::proto`] is
//!   the protobuf subset a client needs, written and read without a schema
//!   compiler; [`livekit::Session`] is the client's state machine: WebSocket
//!   frames in, frames to send and [`livekit::Event`]s out.
//! - [`e2ee`]: LiveKit's frame encryption as its JavaScript SDK makes it
//!   (client-sdk-js `src/e2ee/`, the worker Element Call runs): per-frame
//!   AES-GCM under a key derived by HKDF from each participant's material,
//!   the codec's header bytes left in clear and authenticated, the IV and key
//!   index in a trailer, the key ring with its ratchet window, and the
//!   frames the SFU injects. [`e2ee::Cryptor`] holds every participant's
//!   keys; [`e2ee::frame`] is the format itself as pure functions.
//! - [`keys`]: when to make, send and start using our own key, the rules of
//!   matrix-js-sdk's `RTCEncryptionManager`, as pure functions of the time
//!   and the membership.
//!
//! Nothing here opens a socket, reads a clock, starts a thread or parses
//! Matrix's JSON or anyone's membership: the caller passes `now_ms`,
//! carries the bytes, makes the random key bytes it is told to make (or
//! lets [`e2ee::Cryptor`] do it), sends the keys and owns the membership and
//! the token. The C ABI is
//! [`ffi`] (include/tacky_livekit.h); [`transform`] is the one function a
//! media engine calls per frame, with the generic signature of the frame
//! transform hook (tacky-media's ABI 1.6).

// Unsafe code is for the C boundary alone: `ffi` and `transform` allow it on
// themselves, and every raw pointer is checked there before it is used.
#![deny(unsafe_code)]

pub mod e2ee;
#[cfg(feature = "capi")]
pub mod ffi;
pub mod keys;
pub mod livekit;
pub mod record;
#[cfg(feature = "capi")]
pub mod transform;

/// What can go wrong.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Error {
    /// The operating system gave no random bytes.
    Random,
    /// Bytes that are not what they claim to be: a protobuf that does not
    /// parse, a URL the session cannot use, a frame too short for its
    /// trailer, text that is not UTF-8.
    Encoding,
    /// A frame did not decrypt under any key the ring holds or could ratchet
    /// to (AES-GCM's tag did not verify).
    Crypto,
    /// The state does not allow the call: no key at the index a frame names,
    /// a key marked invalid after too many failures, a session closed.
    State,
    /// A parameter out of range: a key ring size, a key size, a key index,
    /// an empty participant.
    Argument,
    /// A codec this format cannot encrypt (AV1, as in LiveKit's own SDK).
    Unsupported,
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Error::Random => "the operating system gave no random bytes",
            Error::Encoding => "not the bytes or text it claims to be",
            Error::Crypto => "a frame did not decrypt",
            Error::State => "the state does not allow it",
            Error::Argument => "a parameter out of range",
            Error::Unsupported => "a codec the frame encryption does not support",
        })
    }
}

impl std::error::Error for Error {}

impl From<tacky_crypto::Error> for Error {
    fn from(e: tacky_crypto::Error) -> Self {
        match e {
            tacky_crypto::Error::Random => Error::Random,
            tacky_crypto::Error::Length => Error::Argument,
            tacky_crypto::Error::Invalid => Error::Crypto,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn errors_say_what_went_wrong() {
        for (e, word) in [
            (Error::Random, "random"),
            (Error::Encoding, "claims"),
            (Error::Crypto, "decrypt"),
            (Error::State, "state"),
            (Error::Argument, "range"),
            (Error::Unsupported, "codec"),
        ] {
            assert!(e.to_string().contains(word), "{e}");
        }
        assert_eq!(Error::from(tacky_crypto::Error::Random), Error::Random);
        assert_eq!(Error::from(tacky_crypto::Error::Length), Error::Argument);
        assert_eq!(Error::from(tacky_crypto::Error::Invalid), Error::Crypto);
    }
}
