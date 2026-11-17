//! libtacky's cryptographic primitives.
//!
//! Three C parts of libtacky called a libcrypto, and this crate was written
//! for them (2026-10-07): the two last call it now, and the first (native/
//! tacky-omemo's C provider, a different, deleted crate that once held
//! this name) went the same day, when OMEMO moved to the Rust ratchet,
//! tacky-omemo, which runs on this crate too:
//!
//! - native/tacky-omemo's provider for libomemo-c (src/crypto.c,
//!   deleted): random bytes, a streaming HMAC-SHA256, a streaming SHA-512, AES-CBC
//!   with PKCS#7 padding and AES-CTR without, for keys of 16, 24 and 32
//!   bytes, and the Ed25519 to X25519 public-key conversion;
//! - the host's binding of the push envelope and the general primitives
//!   (in libtacky the package tackycrypto): X25519 key pairs and agreement, HKDF-SHA256 and AES-256-GCM for its sealed envelopes,
//!   SHA-2 and SHA-3 digests, HMAC and PBKDF2;
//! - the host's SQLCipher crypto provider: HMAC and
//!   PBKDF2 over SHA-1, SHA-256 and SHA-512, and AES-256-CBC without padding
//!   over whole pages.
//!
//! Each module is a thin, documented face over one RustCrypto crate; [`ffi`]
//! is the same face for C, declared in include/tacky_crypto.h. Nothing here
//! implements a primitive itself, and nothing here is a whole protocol:
//! those have crates of their own over this one -- the OMEMO ratchet
//! (tacky-omemo), OTR version 3 (tacky-otr) and MTProto 2.0's end-to-end
//! encryption (tacky-mtproto), the last two this crate's modules `otr` and
//! `mtproto` until libtacky 1.3.

// Unsafe code is for the C boundary alone: `ffi` allows it on itself, and
// every raw pointer it takes is checked there before it becomes a slice.
#![deny(unsafe_code)]

pub mod aes;
pub mod curve;
#[cfg(feature = "capi")]
pub mod ffi;
pub mod hash;
#[cfg(feature = "openpgp")]
#[cfg_attr(docsrs, doc(cfg(feature = "openpgp")))]
pub mod openpgp;
#[cfg(feature = "capi")]
pub mod openpgp_ffi;
pub mod random;

/// What can go wrong. Primitives do not fail for other reasons: a wrong
/// length is refused before any work, and the rest is deterministic.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Error {
    /// The operating system gave no random bytes.
    Random,
    /// A key, IV, nonce, input or output length the primitive does not take.
    Length,
    /// Padding or an authentication tag did not verify, a public key was not
    /// a point on the curve, or a shared secret came out all zero.
    Invalid,
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Error::Random => "the operating system gave no random bytes",
            Error::Length => "a length the primitive does not take",
            Error::Invalid => "padding, tag or key did not verify",
        })
    }
}

impl std::error::Error for Error {}

/// Whether two byte strings are equal, in time that depends on their
/// lengths alone: for tags, hashes and keys, where an early exit on the
/// first differing byte would tell an observer how much of a guess was right.
pub fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    use subtle::ConstantTimeEq;
    a.len() == b.len() && bool::from(a.ct_eq(b))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn errors_say_what_went_wrong() {
        for (error, word) in [(Error::Random, "random"), (Error::Length, "length"), (Error::Invalid, "verify")] {
            assert!(error.to_string().contains(word), "{error:?}: {error}");
        }
    }

    #[test]
    fn ct_eq_compares_whole_strings_only() {
        assert!(ct_eq(b"tag", b"tag"));
        assert!(!ct_eq(b"tag", b"tah"));
        assert!(!ct_eq(b"tag", b"ta"), "a prefix is not equal");
        assert!(ct_eq(b"", b""));
    }
}
