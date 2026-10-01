//! Keyring failures.

use core::fmt;

/// Why a keyring operation failed.
///
/// Until 2026-09-29 these were two variants of the storage crate's error
/// (`Keyring(String)` for everything but a wrong secret, `WrongKey` for
/// that); the messages are the same, split by what a host does about them.
/// Exhaustive on purpose: the C ABI maps every variant to a code.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KeyringError {
    /// The file could not be read, written, renamed into place or deleted;
    /// the message names the path and the OS error.
    Io(String),
    /// The secret does not open its slot.
    ///
    /// The AEAD cannot tell a wrong key from a changed byte, and a slot is
    /// checked for the former: a wrong PIN is the everyday case, a keyring
    /// someone edited is not.
    WrongSecret,
    /// A sealed blob does not open under the key it was sealed with: the
    /// bytes, the nonce or the associated data changed. The answer
    /// [`crate::open`] gives, where the key is known to be right.
    Tampered,
    /// The file is present but not a keyring this build reads: not JSON, a
    /// version this build does not know, a slot with a malformed nonce or a
    /// wrapped key of the wrong size.
    Format(String),
    /// The request cannot be honoured as asked: no such slot, the last slot,
    /// a keyring with no slots, Argon2 parameters outside what this build
    /// derives with, a secret of the wrong kind for the slot's derivation.
    Arg(String),
}

impl fmt::Display for KeyringError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Io(m) | Self::Format(m) | Self::Arg(m) => f.write_str(m),
            Self::WrongSecret => f.write_str("storage key is incorrect"),
            Self::Tampered => f.write_str("the sealed data does not authenticate"),
        }
    }
}

impl core::error::Error for KeyringError {}

/// The crate's result.
pub type Result<T> = core::result::Result<T, KeyringError>;
