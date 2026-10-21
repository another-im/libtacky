//! The cryptography of Off-the-Record Messaging, protocol version 3: every
//! primitive and every secret of the protocol, behind objects a caller
//! holds by handle. The protocol itself (message formats, the state
//! machines, fragments, TLVs) is the caller's, which hands public values in
//! and takes public values out; the private exponents, the session keys,
//! the commitment key and SMP's secrets never leave these objects and are
//! wiped when they are dropped.
//!
//! - [`dsa`]: the long-term DSA key (1024-bit p, 160-bit q): generation,
//!   the private format a caller stores, PUBKEY, the fingerprint, signing
//!   a 32-byte MAC mod q with RFC 6979's deterministic nonce, and checking
//!   a peer's signature.
//! - [`ake::Dh`]: a key pair of RFC 3526's 1536-bit MODP group, the AKE's
//!   commitment (r, AES-CTR of g^x, its hash) and the AKE's derived keys
//!   (ssid, c, c', m1, m2, m1', m2'), used through MAC, cipher and verify
//!   calls that name a key rather than reveal it.
//! - [`keys::SessionKeys`]: one pairing of the data phase: AES-CTR under
//!   the sending and receiving keys, HMAC-SHA1 under the MAC keys, the
//!   receiving MAC key revealed once it is forgotten.
//! - [`smp::Smp`]: the Socialist Millionaires' Protocol's arithmetic.
//!
//! Every computation on a secret is constant time (crypto-bigint);
//! comparisons and range checks of public values may not be. Inputs a peer
//! controls (MPIs, PUBKEYs, signatures, SMP payloads) are parsed here with
//! every length bounded, and anything malformed is [`crate::Error::Invalid`]
//! or [`crate::Error::Length`], never a panic.

pub mod ake;
pub mod dsa;
#[cfg(feature = "capi")]
pub mod ffi;
pub(crate) mod group;
pub mod keys;
pub(crate) mod mpi;
pub mod smp;
