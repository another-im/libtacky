//! The keyring: `<store>.keys`, the wrapped data-encryption key beside the
//! database.
//!
//! A store is keyed by a random 256-bit **DEK** (SQLCipher's raw-key form,
//! `PRAGMA key = "x'…'"`), never by a passphrase directly. The DEK is kept
//! here, wrapped once per way of unlocking it -- a **slot** -- so that a PIN,
//! a passphrase and a device-held key all open the same file, and adding or
//! removing one of them rewrites a few hundred bytes rather than the
//! database. Each slot is the DEK encrypted with XChaCha20-Poly1305 under a
//! key-encryption key (KEK):
//!
//! | slot         | KEK                                                        |
//! |--------------|------------------------------------------------------------|
//! | `passphrase` | Argon2id(passphrase, salt)                                  |
//! | `pin`        | Argon2id(pin, salt), the same memory-hard parameters       |
//! | `device`     | 32 bytes the host hands in; on Android they sit behind the Android Keystore and a biometric prompt |
//!
//! The slot's name and its whole `kdf` (kind, salt, parameters, `hw`) are
//! the AEAD's associated data (`"aad": 2`; see `slot_aad`), so a blob
//! cannot be moved from one slot to another and no field of its derivation
//! can be changed without the slot failing to open. The file is JSON:
//!
//! ```json
//! {
//!   "version": 2,
//!   "autolock": 900,
//!   "check": {"nonce": "…", "sealed": "…"},
//!   "policy": {"nonce": "…", "sealed": "…"},
//!   "slots": {
//!     "pin": {
//!       "kdf": {"kind": "argon2id", "salt": "<b64 16 bytes>", "m_kib": 65536, "t": 3, "p": 1},
//!       "aad": 2,
//!       "nonce": "<b64 24 bytes>",
//!       "wrapped": "<b64 48 bytes: 32 of DEK + 16 of tag>"
//!     },
//!     "device": {"kdf": {"kind": "none"}, "aad": 2, "nonce": "…", "wrapped": "…"}
//!   }
//! }
//! ```
//!
//! **Format 1 and the move to 2** (review of tacky-crypto and
//! tacky-keyring, 2026-10-07, S5 and S6). A version 1 file's slots bound
//! their name alone (no `"aad"`), it had no `policy`, and its `check` could
//! be missing. This build reads it and writes it back as version 1 for as
//! long as nothing but metadata changes; the first unlock of a slot
//! ([`Keyring::unwrap_recording`]) records the check and the policy if they
//! are missing and wraps that slot again under the binding of format 2 --
//! and under this build's Argon2 parameters, when the slot was written at
//! cheaper ones -- and from then on the file is version 2. A slot not yet
//! unlocked keeps its format 1 binding inside a version 2 file until it is.
//! A build from before this refuses a version 2 file ("keyring format v2,
//! this build reads v1"). A version 2 file always carries its check and
//! policy, and a version 1 file never a format 2 slot: a file stripped back
//! to look older is refused at load, not migrated again.
//!
//! `autolock` (seconds of inactivity before the store locks itself; 0 =
//! never) lives here rather than in the database because it has to be read
//! while the database is locked. It is `null` until the user sets it, and
//! then reads as 900 while a `pin` slot exists and 0 otherwise.
//!
//! `"check": {"nonce": …, "sealed": …}` is an empty message sealed under the
//! DEK itself, with the label `tacky-keyring check` as associated data: it
//! says which key the slots wrap without wrapping it again, so
//! [`Keyring::set_slot`] can refuse a key that is not that one -- a stale
//! DEK after a rekey or another profile's, which would otherwise be wrapped
//! silently and leave the store unreachable once the right slot is cleared
//! -- and [`Keyring::unwrap`] refuses a slot that opens to another key: a
//! slot copied in from another profile's keyring under a passphrase both
//! share (review of 2026-10-07, S6). Written with the first slot, and by
//! [`Keyring::unwrap_recording`] into a keyring from before it existed.
//!
//! `"policy"` is the same under the label `tacky-keyring autolock v2` and
//! the delay in effect ([`Keyring::autolock`]: the file's `autolock`, or
//! the default the slots give a `null`): whoever holds the DEK vouches for
//! the delay, so one changed by hand in the file is seen at the next unlock
//! ([`Keyring::autolock_verified`]) rather than silently obeyed. It covers
//! the delay in effect and not the stored value, because a `null` reads as
//! 900 s with a `pin` slot and 0 without one, and slots are not covered:
//! deleting the pin slot from the file would otherwise turn 900 s into
//! "never" under a policy that still verified (audit of 2026-10-08, S3).
//! [`Keyring::set_slot`] and [`Keyring::clear_slot_vouched`] seal it again
//! when they change the delay in effect of a keyring whose policy held.
//! The delay is still settable while locked ([`Keyring::set_autolock`]); a
//! value set that way is unvouched until it is set again with the key
//! ([`Keyring::set_autolock_vouched`]).
//!
//! What is never vouched for: a format 1 file's delay. Format 1 carried no
//! policy, so its `autolock` is whatever the file says, and a file rolled
//! back to an old format 1 copy (or cut back to look like one) is
//! indistinguishable from an honest one. Its first unlock records a policy
//! that vouches for nothing, and [`Keyring::autolock_verified`] answers
//! false until the delay is set with the key (audit of 2026-10-08, S2).
//! The policy alpha6 wrote (label `tacky-keyring autolock`, the stored
//! value) is read as vouching only for a `null` delay beside a `pin` slot,
//! the one case where the stored value fixes the delay in effect (900 s)
//! and no slot can be deleted to lower it; any other is unvouched until set
//! again with the key.
//!
//! `"pending_rekey": true` is present only between the two halves of
//! `Vault::adopt` -- the keyring written, the file not yet moved off its
//! passphrase -- and is what lets the next unlock finish that adoption. A
//! keyring without it beside a passphrase-keyed file is somebody else's,
//! and the file is never rekeyed to its key (review 2026-09-25, M1).
//!
//! **Honest limit, from the contract:** a 6-digit PIN wraps the DEK, so
//! someone holding the files can try all 10^6 codes offline. Argon2id makes
//! each try cost what one unlock costs the phone, which is minutes to days,
//! not years; the `device` slot is what makes copied files worthless
//! without the phone. There is no escrow: a store whose only slot is `pin`
//! is lost with the PIN, exactly as with a passphrase.
//!
//! The whole module is pure Rust and touches no database, so a build without
//! SQLCipher (the browser's) can still read and write the file.

use std::collections::BTreeMap;
use std::fs;
use std::io::Write as _;
use std::path::{Path, PathBuf};

use argon2::{Algorithm, Argon2, Params, Version};
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use rand_core::{OsRng, RngCore};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::error::{KeyringError, Result};

/// The slot a passphrase unlocks.
pub const SLOT_PASSPHRASE: &str = "passphrase";
/// The slot a PIN unlocks.
pub const SLOT_PIN: &str = "pin";
/// The slot a host-held 32-byte key unlocks.
pub const SLOT_DEVICE: &str = "device";

/// The file format of a keyring whose slots bind their derivation and that
/// carries the vouched autolock; see the module docs.
const VERSION: u32 = 2;
/// The format before it, which this build reads and migrates.
const VERSION_1: u32 = 1;

/// Seconds of inactivity before a store with a `pin` slot locks, when the
/// user has not chosen otherwise.
pub const DEFAULT_AUTOLOCK_WITH_PIN: u32 = 900;

/// Argon2id parameters for the `passphrase` and `pin` slots.
///
/// Tuned for a phone: about 0.3 s on a mid-range handset. 64 MiB, three
/// passes, one lane -- RFC 9106's second recommended setting with the
/// lanes cut to one, since a phone unlocking is not a server hashing in
/// parallel. Measured on the desktop this was written on (release build):
/// 64 MiB/t=3 takes 42 ms, 32 MiB/t=3 21 ms, 128 MiB/t=3 97 ms; the
/// pure-Rust Argon2 runs five to eight times slower on a mid-range ARM
/// core, which puts this setting at 0.2-0.35 s there. A debug build is
/// twenty times slower again (0.7 s here), too slow for a suite that
/// derives often: that wants a release build or `fast-kdf`. Memory rather
/// than passes is what makes an offline guess expensive on a GPU, so `m` is
/// the knob that was pushed.
/// Recorded in every slot, so a later build can raise them without breaking
/// a file written under these; `argon2_parameter_grid` (an ignored test in
/// `tests/argon2_grid.rs`) prints the timings for retuning.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Argon2Params {
    /// Memory, in KiB.
    pub m_kib: u32,
    /// Passes over the memory.
    pub t: u32,
    /// Lanes.
    pub p: u32,
}

impl Argon2Params {
    /// The most memory a recorded parameter set may ask for: 256 MiB, four
    /// times [`ARGON2_FULL`] (1 GiB until the audit of 2026-10-08, N2).
    pub const MAX_M_KIB: u32 = 256 * 1024;
    /// The most passes a recorded parameter set may ask for: 8, against
    /// [`ARGON2_FULL`]'s 3 (32 until 2026-10-08).
    pub const MAX_T: u32 = 8;
    /// The most lanes a recorded parameter set may ask for.
    pub const MAX_P: u32 = 16;
    /// The least memory per lane, in KiB: what the argon2 crate refuses
    /// below (`Params::new`), together with `t >= 1` and `p >= 1`.
    pub const MIN_M_KIB_PER_LANE: u32 = 8;

    /// Refuse parameters a *file* asks for that no build of ours ever wrote.
    ///
    /// The keyring, the sealed backup and the v1 backup all record their
    /// Argon2 parameters and derive with what they find, so a later build
    /// can raise the cost without breaking older files. Read unbounded, that
    /// is an allocation the file chooses: a `.aimbak` someone was sent with
    /// `"m": 4294967295` makes the importing client try to take 4 TiB and
    /// die of it before the passphrase is even checked. One function serves
    /// every reader so none is forgotten.
    ///
    /// The bound, stated: at most 256 MiB, 8 passes and 16 lanes, which is
    /// at most about 10.7 times the work of one unlock at [`ARGON2_FULL`]
    /// (64 MiB, 3 passes: 0.2-0.35 s on a mid-range phone, so a file at the
    /// bound costs a few seconds there, and well under a second on a
    /// desktop) and 256 MiB of memory, which a phone that runs the client
    /// has. No build of ours has written more than [`ARGON2_FULL`]; the
    /// headroom is for a later build that raises the cost. Until the audit
    /// of 2026-10-08 (N2) the bound was 1 GiB and 32 passes, which a
    /// `.aimbak` someone was sent could ask for to have a handset killed
    /// for memory or hang for a minute before the passphrase was checked.
    ///
    /// The floor matters as much as the ceiling: a set the argon2 crate
    /// refuses (`t=0`, `p=0`, less than 8 KiB per lane) derives nothing,
    /// and a reader that went on regardless would be checking the wrapped
    /// key against a KEK it never derived. That is refused here, by name,
    /// before [`crate::argon2id`] refuses it again (review 2026-09-25, M1).
    pub fn checked(self) -> core::result::Result<Self, String> {
        if self.m_kib > Self::MAX_M_KIB || self.t > Self::MAX_T || self.p > Self::MAX_P {
            return Err(format!(
                "argon2 parameters m={} KiB t={} p={} are beyond what this build derives with (at most m={} KiB t={} p={})",
                self.m_kib,
                self.t,
                self.p,
                Self::MAX_M_KIB,
                Self::MAX_T,
                Self::MAX_P
            ));
        }
        // `p` is at most MAX_P here, so the product cannot overflow.
        if self.t < 1 || self.p < 1 || self.m_kib < Self::MIN_M_KIB_PER_LANE * self.p {
            return Err(format!(
                "argon2 parameters m={} KiB t={} p={} are below what argon2 derives with (at least t=1, p=1 and m={} KiB per lane)",
                self.m_kib,
                self.t,
                self.p,
                Self::MIN_M_KIB_PER_LANE
            ));
        }
        Ok(self)
    }
}

/// The parameters a shipped build writes slots and backups with.
pub const ARGON2_FULL: Argon2Params = Argon2Params {
    m_kib: 64 * 1024,
    t: 3,
    p: 1,
};

/// The parameters a slot written by this build uses: [`ARGON2_FULL`], except
/// under the `fast-kdf` feature, which is the *short test suite* and nothing
/// else (`make -f build.mk test-rust`; `test-rust-full` runs without it).
/// The vault, backup and portable-backup suites derive dozens of keys, and a
/// debug build takes about a second per derivation at the full cost, which
/// is what made the storage crate the slowest part of every test run. The
/// cheap parameters keep every code path -- the slot layout, the wrong-key
/// distinction, the tamper checks -- and change only how long a guess takes.
/// Reading follows the parameters recorded in the file, so a fast-kdf build
/// still opens what a full one wrote and the other way round.
///
/// A release or optimised build with the feature on does not build: the
/// crate's build script refuses it whatever the profile's debug assertions
/// are (review of 2026-10-07, S4), and the `compile_error!` below refuses a
/// build without debug assertions. The feature must never reach a shipped
/// client; the ABI's `params` method says which parameters a library was
/// built with, for a smoke test of what ships.
#[cfg(not(feature = "fast-kdf"))]
pub const ARGON2: Argon2Params = ARGON2_FULL;
/// See [`ARGON2_FULL`]: the short test suite's parameters.
#[cfg(feature = "fast-kdf")]
pub const ARGON2: Argon2Params = Argon2Params {
    m_kib: 8 * 1024,
    t: 1,
    p: 1,
};
#[cfg(all(feature = "fast-kdf", not(debug_assertions)))]
compile_error!("fast-kdf weakens the key derivation and exists for the short test suite alone; a release build must not enable it");
#[cfg(all(feature = "test-kdf", not(debug_assertions)))]
compile_error!("test-kdf lets the environment weaken the key derivation and exists for the Tcl suites alone; a release build must not enable it");

/// The environment variable a `test-kdf` build takes the parameters of new
/// slots from, as `M_KIB,T,P` (`8,1,1` is the least argon2 derives with).
/// Unset or empty, a slot gets [`ARGON2`]; a build without the feature never
/// reads it.
pub const TEST_ARGON2_ENV: &str = "TACKY_TEST_ARGON2";

/// The parameters a slot written now gets: [`ARGON2`], or in a `test-kdf`
/// build whatever [`TEST_ARGON2_ENV`] names when it is set.
///
/// `test-kdf` exists for the Tcl suites (tests/run.tcl sets the variable for
/// every suite), which go through the C ABI of a debug build and derive
/// hundreds of keys: some 680 in the five storage and backup suites, which
/// took 201 s at [`ARGON2_FULL`] and 105 s at `8,1,1` (2026-11-03). A cargo feature beside `fast-kdf` rather than `fast-kdf`
/// itself because the setting is the environment's, not the build's: the
/// same library runs at the full cost when the variable is unset, so a
/// suite can still derive as a shipped build does. Refused in a release or
/// optimised build like `fast-kdf` (build.rs, and the `compile_error!`
/// above).
///
/// # Errors
///
/// [`KeyringError::Arg`] when the variable is set but not three numbers
/// [`Argon2Params::checked`] accepts.
pub fn argon2_params() -> Result<Argon2Params> {
    #[cfg(feature = "test-kdf")]
    if let Some(v) = std::env::var_os(TEST_ARGON2_ENV).filter(|v| !v.is_empty()) {
        return parse_test_argon2(&v.to_string_lossy());
    }
    Ok(ARGON2)
}

/// [`TEST_ARGON2_ENV`]'s value, `M_KIB,T,P`, as parameters
/// [`Argon2Params::checked`] accepts.
#[cfg(any(feature = "test-kdf", test))]
fn parse_test_argon2(v: &str) -> Result<Argon2Params> {
    let bad = |why: String| KeyringError::Arg(format!("{TEST_ARGON2_ENV}={v:?}: {why}"));
    let n: Vec<u32> = v
        .split(',')
        .map(|x| x.trim().parse::<u32>())
        .collect::<core::result::Result<_, _>>()
        .map_err(|e| bad(format!("not M_KIB,T,P ({e})")))?;
    let [m_kib, t, p] = n[..] else {
        return Err(bad(format!("{} numbers, not M_KIB,T,P", n.len())));
    };
    Argon2Params { m_kib, t, p }.checked().map_err(bad)
}

/// The data-encryption key: what actually keys the database.
///
/// Zeroized on drop. `Debug` is redacted (§4.14).
#[derive(Clone)]
pub struct Dek(Zeroizing<[u8; 32]>);

impl Dek {
    /// A fresh random key.
    pub fn generate() -> Self {
        let mut k = Zeroizing::new([0u8; 32]);
        OsRng.fill_bytes(k.as_mut());
        Self(k)
    }

    /// A key from bytes already held. The array is moved in by value, so
    /// the caller's copy is the caller's to wipe; [`Dek::from_zeroizing`]
    /// takes one that wipes itself.
    pub fn from_bytes(bytes: [u8; 32]) -> Self {
        Self(Zeroizing::new(bytes))
    }

    /// A key from bytes already held in a wiping wrapper, kept in it: no
    /// unwiped copy is made on the way in.
    pub fn from_zeroizing(bytes: Zeroizing<[u8; 32]>) -> Self {
        Self(bytes)
    }

    /// A key from a slice of exactly 32 bytes, copied straight into the
    /// wrapper, or `None` for another length.
    fn from_slice(bytes: &[u8]) -> Option<Self> {
        let mut k = Zeroizing::new([0u8; 32]);
        if bytes.len() != k.len() {
            return None;
        }
        k.copy_from_slice(bytes);
        Some(Self(k))
    }

    /// The raw key bytes.
    pub fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

impl core::fmt::Debug for Dek {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str("Dek(<redacted>)")
    }
}

/// What unlocks a slot.
///
/// Zeroized on drop, `Debug` redacted. The variant names the slot, so a
/// caller never pairs a PIN with the passphrase slot by mistake.
pub enum Secret {
    /// The `passphrase` slot's secret.
    Passphrase(Zeroizing<Vec<u8>>),
    /// The `pin` slot's secret.
    Pin(Zeroizing<Vec<u8>>),
    /// The `device` slot's KEK: 32 raw bytes the host keeps.
    Key(Zeroizing<[u8; 32]>),
    /// The `pin` slot's secret *and* a secret this device holds in hardware.
    ///
    /// This is what makes a PIN worth having. Six digits are twenty bits, so
    /// a slot wrapped under the PIN alone is a million offline guesses for
    /// anyone who copies the keyring -- Argon2 makes each guess cost, which
    /// buys hours, not safety. Mixing in 32 bytes the device will not hand
    /// over turns that search into 2^256 and leaves the file useless away
    /// from the device it belongs to. The ten-attempt wipe guards the running
    /// app; this is what guards a copied file.
    PinWithDevice(Zeroizing<Vec<u8>>, Zeroizing<[u8; 32]>),
}

impl Secret {
    /// A passphrase.
    pub fn passphrase(s: impl AsRef<[u8]>) -> Self {
        Self::Passphrase(Zeroizing::new(s.as_ref().to_vec()))
    }

    /// A PIN.
    pub fn pin(s: impl AsRef<[u8]>) -> Self {
        Self::Pin(Zeroizing::new(s.as_ref().to_vec()))
    }

    /// A device key.
    pub fn key(k: [u8; 32]) -> Self {
        Self::Key(Zeroizing::new(k))
    }

    /// A PIN bound to a secret this device holds. Both are needed, and the
    /// slot records that it was written this way, so the PIN alone is
    /// refused rather than quietly deriving something that opens nothing.
    pub fn pin_with_device(pin: impl AsRef<[u8]>, device: [u8; 32]) -> Self {
        Self::PinWithDevice(Zeroizing::new(pin.as_ref().to_vec()), Zeroizing::new(device))
    }

    /// The slot this secret belongs to.
    pub fn slot(&self) -> &'static str {
        match self {
            Self::Passphrase(_) => SLOT_PASSPHRASE,
            Self::Pin(_) => SLOT_PIN,
            Self::Key(_) => SLOT_DEVICE,
            Self::PinWithDevice(..) => SLOT_PIN,
        }
    }
}

impl core::fmt::Debug for Secret {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        write!(f, "Secret::{}(<redacted>)", self.slot())
    }
}

/// How a slot's KEK is derived from its secret.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
enum Kdf {
    /// Argon2id over the secret with this salt and these parameters.
    Argon2id {
        #[serde(with = "crate::b64")]
        salt: Vec<u8>,
        #[serde(flatten)]
        params: Argon2Params,
        /// The KEK mixes a secret the device holds as well as the typed one.
        /// Absent in every keyring written before this existed, and left out
        /// again when false, so the file of a software-only slot is
        /// unchanged and older builds read it as they always did.
        #[serde(default, skip_serializing_if = "is_false")]
        hw: bool,
    },
    /// The secret is the KEK.
    None,
}

/// One wrapped copy of the DEK.
#[derive(Debug, Clone, Serialize, Deserialize)]
struct Slot {
    kdf: Kdf,
    /// What the AEAD binds: 1 (absent from the file) the slot name alone,
    /// as format 1 wrote it; 2 the name and the whole `kdf` ([`slot_aad`]).
    #[serde(default = "aad_1", skip_serializing_if = "is_aad_1")]
    aad: u32,
    #[serde(with = "crate::b64")]
    nonce: Vec<u8>,
    #[serde(with = "crate::b64")]
    wrapped: Vec<u8>,
}

/// The binding every slot this build writes has.
const AAD_2: u32 = 2;

fn aad_1() -> u32 {
    1
}

fn is_aad_1(aad: &u32) -> bool {
    *aad == 1
}

/// The associated data a slot's wrapped DEK is sealed with.
///
/// Format 1 bound the slot name alone, so nothing in the AEAD covered the
/// salt, the Argon2 parameters or `hw` (review of 2026-10-07, S6). Format 2
/// binds a label, the name and every field of the derivation, each length
/// prefixed or fixed in size so no two slots encode alike. A slot whose
/// `aad` is neither is refused rather than guessed at.
fn slot_aad(name: &str, slot: &Slot) -> Result<Vec<u8>> {
    match slot.aad {
        1 => Ok(name.as_bytes().to_vec()),
        AAD_2 => {
            let mut a = b"tacky-keyring slot v2\0".to_vec();
            a.extend_from_slice(&u32::try_from(name.len()).unwrap_or(u32::MAX).to_le_bytes());
            a.extend_from_slice(name.as_bytes());
            match &slot.kdf {
                Kdf::None => a.push(0),
                Kdf::Argon2id { salt, params, hw } => {
                    a.push(1);
                    a.extend_from_slice(&u32::try_from(salt.len()).unwrap_or(u32::MAX).to_le_bytes());
                    a.extend_from_slice(salt);
                    for n in [params.m_kib, params.t, params.p] {
                        a.extend_from_slice(&n.to_le_bytes());
                    }
                    a.push(u8::from(*hw));
                }
            }
            Ok(a)
        }
        other => Err(KeyringError::Format(format!("{name} slot has an unknown binding (aad {other})"))),
    }
}

/// Which DEK the slots wrap: an empty message sealed under it. See the
/// module docs.
#[derive(Debug, Clone, Serialize, Deserialize)]
struct Check {
    #[serde(with = "crate::b64")]
    nonce: Vec<u8>,
    #[serde(with = "crate::b64")]
    sealed: Vec<u8>,
}

/// The associated data of the key check, so no slot's blob can pass for it.
const CHECK_AAD: &[u8] = b"tacky-keyring check";

impl Check {
    fn of(dek: &Dek) -> Result<Self> {
        Self::sealed(dek, CHECK_AAD)
    }

    fn matches(&self, dek: &Dek) -> bool {
        self.opens(dek, CHECK_AAD)
    }

    /// The autolock policy: the same empty message under the DEK, its
    /// associated data the label and the delay in effect vouched for.
    fn policy(dek: &Dek, effective: u32) -> Result<Self> {
        Self::sealed(dek, &policy_aad(effective))
    }

    /// A policy that vouches for no delay: what a migrated format 1
    /// keyring gets, so the file keeps the shape format 2 promises while
    /// [`Keyring::autolock_verified`] answers false.
    fn unvouched(dek: &Dek) -> Result<Self> {
        Self::sealed(dek, UNVOUCHED_AAD)
    }

    fn vouches(&self, dek: &Dek, effective: u32) -> bool {
        self.opens(dek, &policy_aad(effective))
    }

    /// Whether this is alpha6's policy over a `null` delay (its label and
    /// the stored value, `null`).
    fn vouches_legacy_null(&self, dek: &Dek) -> bool {
        self.opens(dek, LEGACY_NULL_AAD)
    }

    fn sealed(dek: &Dek, aad: &[u8]) -> Result<Self> {
        let (nonce, sealed) = seal(dek.as_bytes(), aad, b"")?;
        Ok(Self { nonce, sealed })
    }

    fn opens(&self, dek: &Dek, aad: &[u8]) -> bool {
        open_sealed(dek.as_bytes(), aad, &self.nonce, &self.sealed).is_ok()
    }
}

/// `tacky-keyring autolock v2`, a NUL, and the delay in effect in decimal
/// seconds ([`Keyring::autolock`]).
fn policy_aad(effective: u32) -> Vec<u8> {
    let mut a = b"tacky-keyring autolock v2\0".to_vec();
    a.extend_from_slice(effective.to_string().as_bytes());
    a
}

/// What alpha6 sealed its policy over for a `null` delay: the label
/// without `v2` and the stored value as the file spells it.
const LEGACY_NULL_AAD: &[u8] = b"tacky-keyring autolock\0null";

/// The associated data of a policy that vouches for nothing. No delay's
/// [`policy_aad`] equals it.
const UNVOUCHED_AAD: &[u8] = b"tacky-keyring autolock unvouched";

/// The file.
#[derive(Debug, Clone, Serialize, Deserialize)]
struct File {
    version: u32,
    /// `None` until the user chooses; see [`Keyring::autolock`].
    #[serde(default)]
    autolock: Option<u32>,
    /// Between `Vault::adopt`'s keyring write and its rekey; see the
    /// module docs and [`Keyring::pending_rekey`].
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pending_rekey: bool,
    /// Absent in a keyring from before the check; see [`Check`].
    #[serde(default, skip_serializing_if = "Option::is_none")]
    check: Option<Check>,
    /// The autolock vouched for by the DEK; absent in format 1. See the
    /// module docs.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    policy: Option<Check>,
    slots: BTreeMap<String, Slot>,
}

impl File {
    /// The version this file is written as: 2 once it carries the policy
    /// or a slot bound as format 2, else 1, so that a format 1 keyring
    /// whose metadata alone changed stays readable by the builds before.
    fn format(&self) -> u32 {
        if self.policy.is_some() || self.slots.values().any(|s| s.aad != 1) { VERSION } else { VERSION_1 }
    }
}

/// The keyring file and what it holds.
///
/// Every mutation saves immediately, by writing a sibling temporary file
/// and renaming it into place, so the file on disk is always a complete
/// one. A keyring with no slots is never written: it would be a database
/// nobody can open.
#[derive(Debug, Clone)]
pub struct Keyring {
    path: PathBuf,
    file: File,
    /// Made by [`Keyring::new`] and not saved yet: the first save must not
    /// replace a keyring another process wrote at the path meanwhile.
    fresh: bool,
}

impl Keyring {
    /// Where the keyring of the database at `db` lives: the same name with
    /// `.keys` appended, in the same directory.
    pub fn path_for(db: &Path) -> PathBuf {
        let mut name = db.file_name().map(|n| n.to_os_string()).unwrap_or_default();
        name.push(".keys");
        db.with_file_name(name)
    }

    /// A keyring that does not exist on disk yet. Nothing is written until a
    /// slot is added.
    pub fn new(path: impl Into<PathBuf>) -> Self {
        Self {
            path: path.into(),
            file: File {
                version: VERSION,
                autolock: None,
                pending_rekey: false,
                check: None,
                policy: None,
                slots: BTreeMap::new(),
            },
            fresh: true,
        }
    }

    /// Read the keyring at `path`, or `None` when there is none.
    ///
    /// # Errors
    ///
    /// [`KeyringError::Format`] for a file that is present but not a
    /// keyring this build understands, [`KeyringError::Io`] for one that
    /// cannot be read. That is refused, not deleted: the
    /// file is the only way into the database.
    pub fn load(path: impl Into<PathBuf>) -> Result<Option<Self>> {
        let path = path.into();
        let bytes = match fs::read(&path) {
            Ok(b) => b,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(KeyringError::Io(format!("cannot read {}: {e}", path.display()))),
        };
        let file: File = serde_json::from_slice(&bytes)
            .map_err(|e| KeyringError::Format(format!("{} is not a keyring: {e}", path.display())))?;
        if file.version != VERSION && file.version != VERSION_1 {
            return Err(KeyringError::Format(format!(
                "{} is keyring format v{}, this build reads v{VERSION_1} and v{VERSION}",
                path.display(),
                file.version
            )));
        }
        // A file that says less than its format promises was cut back by
        // hand: a version 2 keyring without its check or its policy, or a
        // version 1 keyring with a slot only version 2 writes. Migrating it
        // again would vouch for whatever the editor left (review of
        // 2026-10-07, S6).
        let stripped = match file.version {
            VERSION => file.check.is_none() || file.policy.is_none(),
            _ => file.policy.is_some() || file.slots.values().any(|s| s.aad != 1),
        };
        if stripped {
            return Err(KeyringError::Format(format!(
                "{} is keyring format v{} without what that format carries",
                path.display(),
                file.version
            )));
        }
        Ok(Some(Self { path, file, fresh: false }))
    }

    /// Whether a keyring exists at `path`.
    ///
    /// `metadata` succeeding, not `is_file`: under Rust's
    /// `wasm32-unknown-emscripten` std on Emscripten 3.1.69 the file-type
    /// bits of `stat` come back wrong (the layout disagreement since
    /// Emscripten 3.1.42), and `is_file()` answered `false` for a keyring the
    /// same process had just written and could `load`. Whether the path can
    /// be stat'ed is the part every host agrees on; a directory at this path
    /// is a misconfiguration `load` reports as an I/O error.
    pub fn exists(path: &Path) -> bool {
        std::fs::metadata(path).is_ok()
    }

    /// The file's path.
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// The slots present, in the fixed order `passphrase`, `pin`, `device`.
    pub fn slots(&self) -> Vec<&'static str> {
        [SLOT_PASSPHRASE, SLOT_PIN, SLOT_DEVICE]
            .into_iter()
            .filter(|s| self.file.slots.contains_key(*s))
            .collect()
    }

    /// Whether `slot` is wrapped under a device-held secret as well as a
    /// typed one. A host asks before prompting: a hardware-bound PIN slot
    /// needs the device key fetched first, and the PIN alone is refused.
    pub fn is_hardware(&self, slot: &str) -> bool {
        matches!(
            self.file.slots.get(slot).map(|s| &s.kdf),
            Some(Kdf::Argon2id { hw: true, .. })
        )
    }

    /// Every slot that needs the device's help, in the same fixed order
    /// [`Keyring::slots`] uses.
    pub fn hardware_slots(&self) -> Vec<&'static str> {
        [SLOT_PASSPHRASE, SLOT_PIN, SLOT_DEVICE]
            .into_iter()
            .filter(|s| self.is_hardware(s))
            .collect()
    }

    /// Whether `slot` is present.
    pub fn has_slot(&self, slot: &str) -> bool {
        self.file.slots.contains_key(slot)
    }

    /// Seconds of inactivity before the store locks; 0 means never.
    ///
    /// The user's choice if there is one, else
    /// [`DEFAULT_AUTOLOCK_WITH_PIN`] while a `pin` slot exists and 0
    /// otherwise -- a passphrase-only store never asked to lock itself.
    pub fn autolock(&self) -> u32 {
        match self.file.autolock {
            Some(s) => s,
            None if self.has_slot(SLOT_PIN) => DEFAULT_AUTOLOCK_WITH_PIN,
            None => 0,
        }
    }

    /// Set the autolock delay and save. Allowed while locked: it is
    /// metadata. Nothing vouches for a delay set this way
    /// ([`Keyring::autolock_verified`] answers false for it) until it is set
    /// with the key, [`Keyring::set_autolock_vouched`].
    pub fn set_autolock(&mut self, seconds: u32) -> Result<()> {
        self.file.autolock = Some(seconds);
        self.save()
    }

    /// Set the autolock delay with the DEK at hand, which vouches for it
    /// (the file's `policy`), and save.
    ///
    /// # Errors
    ///
    /// [`KeyringError::Arg`] when `dek` is not the key this keyring wraps,
    /// or when the keyring does not yet record which key that is (a format
    /// 1 keyring before its first unlock): a policy must not be vouched for
    /// by a key nobody checked.
    pub fn set_autolock_vouched(&mut self, seconds: u32, dek: &Dek) -> Result<()> {
        self.check_key(dek)?;
        let before = self.file.clone();
        self.file.autolock = Some(seconds);
        self.file.policy = Some(Check::policy(dek, seconds)?);
        self.save().inspect_err(|_| self.file = before)
    }

    /// Refuse a key that is not the one this keyring records, or any key
    /// while it records none (a format 1 keyring before its first unlock):
    /// nothing is vouched for by a key nobody checked.
    fn check_key(&self, dek: &Dek) -> Result<()> {
        match &self.file.check {
            Some(check) if check.matches(dek) => Ok(()),
            Some(_) => Err(KeyringError::Arg("the key given is not the one this keyring wraps".into())),
            None => Err(KeyringError::Arg("this keyring does not record its key yet; unlock it first".into())),
        }
    }

    /// Whether the delay in effect ([`Keyring::autolock`]) is the one the
    /// holder of `dek` last vouched for: false for a delay changed in the
    /// file by hand, set while locked, made different by a slot deleted
    /// from the file (a `null` delay follows the `pin` slot), in a format 1
    /// keyring migrated by its first unlock, or in a keyring that has no
    /// policy yet (review of 2026-10-07, S6; audit of 2026-10-08, S2 and
    /// S3). An alpha6 policy counts only for a `null` delay beside a `pin`
    /// slot; see the module docs. A host decides what to do about a false;
    /// the delay [`Keyring::autolock`] reports is the file's either way.
    pub fn autolock_verified(&self, dek: &Dek) -> bool {
        self.file.policy.as_ref().is_some_and(|p| {
            p.vouches(dek, self.autolock())
                || (self.file.autolock.is_none() && self.has_slot(SLOT_PIN) && p.vouches_legacy_null(dek))
        })
    }

    /// After a change to the slots: seal the policy again over the delay
    /// now in effect, when it vouched for the one in effect `before` (the
    /// [`Keyring::autolock_verified`] taken before the change). A policy
    /// that did not hold is left as it is, so a slot change never vouches
    /// for a delay nobody set with the key.
    fn revouch(&mut self, dek: &Dek, held: bool) -> Result<()> {
        if held {
            self.file.policy = Some(Check::policy(dek, self.autolock())?);
        }
        Ok(())
    }

    /// Whether the database beside this keyring is still under the
    /// passphrase its slot was derived from, waiting for `Vault::adopt`'s
    /// rekey. Only a keyring that says so may have that file rekeyed to
    /// its key by the next unlock.
    pub fn pending_rekey(&self) -> bool {
        self.file.pending_rekey
    }

    /// Record, or clear, that the database is still under the passphrase
    /// and waits for its rekey. Saved at once when the keyring is on disk;
    /// set before the first slot, it goes to disk with that slot's write,
    /// so an adoption's keyring is never on disk without its marker.
    pub fn set_pending_rekey(&mut self, pending: bool) -> Result<()> {
        self.file.pending_rekey = pending;
        if self.file.slots.is_empty() {
            return Ok(());
        }
        self.save()
    }

    /// Wrap `dek` under `secret`, in the slot the secret names, replacing
    /// whatever was there, and save.
    ///
    /// # Errors
    ///
    /// [`KeyringError::Arg`] when the keyring already wraps a different key:
    /// every slot has to open the same store. The first slot of a new
    /// keyring records which key that is; a keyring from before the record
    /// existed takes any key until [`Keyring::unwrap_recording`] has
    /// recorded it.
    pub fn set_slot(&mut self, secret: &Secret, dek: &Dek) -> Result<()> {
        let before = self.file.clone();
        let first = self.file.slots.is_empty();
        match &self.file.check {
            Some(check) if !check.matches(dek) => {
                return Err(KeyringError::Arg("the key given is not the one this keyring wraps".into()));
            }
            Some(_) => {}
            None if first => self.file.check = Some(Check::of(dek)?),
            None => {}
        }
        let held = self.autolock_verified(dek);
        // A keyring that knows its key (it was checked just above) and has
        // no policy yet gets one: the first slot of a new keyring vouches
        // for the delay it will have, a format 1 keyring being migrated for
        // none (see the module docs).
        let vouch = self.file.check.is_some() && self.file.policy.is_none() && first;
        if self.file.check.is_some() && self.file.policy.is_none() && !first {
            self.file.policy = Some(Check::unvouched(dek)?);
        }
        // A format 1 keyring that does not know its key yet stays format 1
        // until its first unlock records it; see the module docs.
        let aad = if self.file.check.is_some() { AAD_2 } else { 1 };
        let slot = wrap(secret, dek, aad)?;
        self.file.slots.insert(secret.slot().to_owned(), slot);
        // The delay in effect follows the pin slot while it is `null`.
        if let Err(e) = self.revouch(dek, held || vouch) {
            self.file = before;
            return Err(e);
        }
        self.save().inspect_err(|_| self.file = before)
    }

    /// Remove `slot` and save.
    ///
    /// # Errors
    ///
    /// [`KeyringError::Arg`] if the slot is absent, or if removing it
    /// would leave the DEK wrapped under nothing -- a database nobody can
    /// ever open again is not something a `clear` should be able to make.
    pub fn clear_slot(&mut self, slot: &str) -> Result<()> {
        self.clearing(slot)?;
        let before = self.file.clone();
        self.file.slots.remove(slot);
        self.save().inspect_err(|_| self.file = before)
    }

    /// [`Keyring::clear_slot`] with the DEK at hand, which keeps the delay
    /// vouched for: removing the `pin` slot under a `null` delay turns 900 s
    /// into 0, and a policy that held for the one is sealed again for the
    /// other. Without the key that change reads as unvouched at the next
    /// unlock.
    ///
    /// # Errors
    ///
    /// As [`Keyring::clear_slot`], and [`KeyringError::Arg`] when `dek` is
    /// not the key this keyring wraps (or it records none yet).
    pub fn clear_slot_vouched(&mut self, slot: &str, dek: &Dek) -> Result<()> {
        self.clearing(slot)?;
        self.check_key(dek)?;
        let held = self.autolock_verified(dek);
        let before = self.file.clone();
        self.file.slots.remove(slot);
        if let Err(e) = self.revouch(dek, held) {
            self.file = before;
            return Err(e);
        }
        self.save().inspect_err(|_| self.file = before)
    }

    /// Refuse to clear an absent slot or the last one.
    fn clearing(&self, slot: &str) -> Result<()> {
        if !self.file.slots.contains_key(slot) {
            return Err(KeyringError::Arg(format!("no {slot} slot")));
        }
        if self.file.slots.len() == 1 {
            return Err(KeyringError::Arg(format!(
                "the {slot} slot is the only way to unlock this store"
            )));
        }
        Ok(())
    }

    /// Unwrap the DEK with `secret`.
    ///
    /// # Errors
    ///
    /// [`KeyringError::WrongSecret`] when the secret does not open its slot;
    /// [`KeyringError::Arg`] when the slot does not exist at all, which
    /// a caller should report differently ("no PIN is set" rather than
    /// "wrong PIN").
    ///
    /// [`KeyringError::Format`] when the slot opens but to a key that is
    /// not the one the keyring records (its check): a slot copied in from
    /// another keyring under a secret both share, which used to unwrap to
    /// that keyring's key and leave the host with "file is not a database"
    /// (review of 2026-10-07, S6).
    pub fn unwrap(&self, secret: &Secret) -> Result<Dek> {
        let slot = self
            .file
            .slots
            .get(secret.slot())
            .ok_or_else(|| KeyringError::Arg(format!("no {} slot", secret.slot())))?;
        let aad = slot_aad(secret.slot(), slot)?;
        let kek = derive_existing(secret, &slot.kdf)?;
        if slot.nonce.len() != NONCE_LEN {
            return Err(KeyringError::Format(format!("{} slot has a malformed nonce", secret.slot())));
        }
        let plain = open_sealed(&kek, &aad, &slot.nonce, &slot.wrapped)?;
        // Straight from the AEAD's wiping buffer into the DEK's: no bare
        // array on the stack between them (review of tacky-keyring, S3).
        let dek = Dek::from_slice(&plain)
            .ok_or_else(|| KeyringError::Format(format!("{} slot wraps a key of the wrong size", secret.slot())))?;
        match &self.file.check {
            Some(check) if !check.matches(&dek) => Err(KeyringError::Format(format!(
                "the {} slot does not wrap this keyring's key",
                secret.slot()
            ))),
            _ => Ok(dek),
        }
    }

    /// [`Keyring::unwrap`], and then bring the keyring up to date with the
    /// key just unwrapped, which is the only moment it is known to be the
    /// right one:
    ///
    /// - in a keyring from before the key check, record which key its slots
    ///   wrap, and in one from before the policy, record a policy that
    ///   vouches for no delay (format 1, migrating: its delay is never
    ///   vouched for, since a rolled-back copy looks the same; see the
    ///   module docs);
    /// - wrap the slot just opened again when it is bound as format 1, or
    ///   was derived at Argon2 parameters below this build's [`ARGON2`] --
    ///   an older build's, a `fast-kdf` build's, or a hand-edited file's --
    ///   so a slot written cheap does not stay cheap (review of 2026-10-07,
    ///   S5). That costs one more derivation, once.
    ///
    /// All of it is best effort and saved together: a keyring that cannot be
    /// rewritten still unlocks, and is left as it was. A wrong secret
    /// changes nothing.
    ///
    /// # Errors
    ///
    /// As [`Keyring::unwrap`].
    pub fn unwrap_recording(&mut self, secret: &Secret) -> Result<Dek> {
        let dek = self.unwrap(secret)?;
        let before = self.file.clone();
        let mut changed = false;
        if self.file.check.is_none() {
            if let Ok(check) = Check::of(&dek) {
                self.file.check = Some(check);
                changed = true;
            }
        }
        // A policy that vouches for nothing: a format 1 file's delay is
        // whatever the file says, an honest one or a rolled-back copy alike
        // (audit of 2026-10-08, S2).
        if self.file.check.is_some() && self.file.policy.is_none() {
            if let Ok(policy) = Check::unvouched(&dek) {
                self.file.policy = Some(policy);
                changed = true;
            }
        }
        if self.file.check.is_some() && self.file.slots.get(secret.slot()).is_some_and(Slot::is_dated) {
            if let Ok(slot) = wrap(secret, &dek, AAD_2) {
                self.file.slots.insert(secret.slot().to_owned(), slot);
                changed = true;
            }
        }
        if changed && self.save().is_err() {
            self.file = before;
        }
        Ok(dek)
    }

    /// Delete the file. For a store that has just been decrypted.
    pub fn delete(path: &Path) -> Result<()> {
        match fs::remove_file(path) {
            Ok(()) => Ok(()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(e) => Err(KeyringError::Io(format!("cannot delete {}: {e}", path.display()))),
        }
    }

    /// Write the file: a sibling temporary first, renamed over the target,
    /// then the directory synced so the rename itself survives a power cut
    /// -- otherwise a slot `set_slot` reported written could be gone at the
    /// next boot, and a new passphrase "not work".
    ///
    /// The temporary is created fresh (`create_new`, O_EXCL: never a file or
    /// a link already at that name, so nothing is written through a planted
    /// symlink and the 0600 mode always applies) under a name of its own,
    /// the pid and random bytes appended, so two writers never share one.
    /// Two writers of one keyring still race on the read-modify-write around
    /// this; the ABI serialises its calls for that.
    ///
    /// The first save of a keyring made by [`Keyring::new`] puts the file in
    /// place only if nothing is at the path ([`publish_new`]): the ABI's
    /// `new` checked that before deriving, and a rename would replace a
    /// keyring another process wrote in between, orphaning its store's key
    /// (review of tacky-crypto and tacky-keyring, 2026-10-07, nit 13). That
    /// is [`KeyringError::Arg`], as the ABI's own check is.
    fn save(&mut self) -> Result<()> {
        if self.file.slots.is_empty() {
            return Err(KeyringError::Arg("a keyring with no slots is never written".into()));
        }
        let mut file = self.file.clone();
        file.version = file.format();
        let json = serde_json::to_vec_pretty(&file)
            .map_err(|e| KeyringError::Format(format!("cannot encode keyring: {e}")))?;
        let mut tmp = self.path.clone().into_os_string();
        tmp.push(format!(".tmp.{}.", std::process::id()));
        for b in fresh_bytes(8) {
            tmp.push(format!("{b:02x}"));
        }
        let tmp = PathBuf::from(tmp);
        let io = |e: std::io::Error| KeyringError::Io(format!("cannot write {}: {e}", self.path.display()));
        let written = (|| {
            let mut opts = fs::OpenOptions::new();
            opts.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt as _;
                opts.mode(0o600);
            }
            let mut f = opts.open(&tmp)?;
            f.write_all(&json)?;
            f.sync_all()?;
            drop(f);
            if self.fresh { publish_new(&tmp, &self.path) } else { fs::rename(&tmp, &self.path) }
        })();
        if let Err(e) = written {
            let _ = fs::remove_file(&tmp);
            if self.fresh && e.kind() == std::io::ErrorKind::AlreadyExists {
                return Err(KeyringError::Arg(format!("a keyring exists at {}; delete it first", self.path.display())));
            }
            if self.fresh && e.kind() == std::io::ErrorKind::WouldBlock {
                return Err(KeyringError::Arg(format!(
                    "a keyring is being created at {} by another process; try again",
                    self.path.display()
                )));
            }
            return Err(io(e));
        }
        self.fresh = false;
        sync_parent(&self.path);
        Ok(())
    }
}

/// Put the written temporary `tmp` at `path` only if nothing is there yet:
/// a hard link, which fails on an existing name as a rename does not, and
/// then the temporary's own name removed. Where hard links are refused
/// (Emscripten's file system; Android's SELinux policy for app data), see
/// [`publish_by_claim`].
fn publish_new(tmp: &Path, path: &Path) -> std::io::Result<()> {
    publish_new_with(tmp, path, |a, b| fs::hard_link(a, b), |a, b| fs::rename(a, b))
}

/// [`publish_new`] with the link and the rename passed in, so a test can
/// refuse the link and watch the path at the rename.
fn publish_new_with(
    tmp: &Path,
    path: &Path,
    link: impl Fn(&Path, &Path) -> std::io::Result<()>,
    rename: impl Fn(&Path, &Path) -> std::io::Result<()>,
) -> std::io::Result<()> {
    match link(tmp, path) {
        Ok(()) => {
            let _ = fs::remove_file(tmp);
            Ok(())
        }
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => Err(e),
        Err(_) => publish_by_claim(tmp, path, rename),
    }
}

/// How old a claim left by a creator that died may be before the next
/// creator takes it over. A live creator holds it for one rename.
const CLAIM_STALE: std::time::Duration = std::time::Duration::from_secs(60);

/// The no-hard-link publish: the name is claimed with an O_EXCL side file
/// `<path>.claim` (the mutual exclusion between two creators), `path` is
/// checked to be free, the temporary renamed to it (the atomic publish) and
/// the claim removed. `path` therefore never exists without its whole
/// content; until 2026-10-27 the claim was an empty file at `path` itself,
/// and a crash before the rename left an empty keyring beside a new store
/// (audit 2026-10-27 native L3). A crash now leaves at worst the claim
/// beside a complete keyring, or beside nothing, where a claim older than
/// [`CLAIM_STALE`] is taken over.
///
/// Since the final audit of 2026-10-27 (L6): a claim whose time is in the
/// future by [`CLAIM_STALE`] or more (the clock set back after a crash; one
/// less far ahead is live, the delta audit's D4) is stale too, where it used to
/// block every create until deleted by hand; a claim a live creator holds
/// is `WouldBlock` ("being created"), not the `AlreadyExists` of a keyring
/// that is there; and a stale claim is taken over by renaming it to a name
/// of this creator's own first, which one of two creators racing for it can
/// do, so the other finds the new claim and backs off rather than both
/// holding it and the second rename replacing the first keyring.
fn publish_by_claim(tmp: &Path, path: &Path, rename: impl Fn(&Path, &Path) -> std::io::Result<()>) -> std::io::Result<()> {
    let mut claim = path.as_os_str().to_owned();
    claim.push(".claim");
    let claim = PathBuf::from(claim);
    let take = || fs::OpenOptions::new().write(true).create_new(true).open(&claim).map(drop);
    match take() {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
            if fs::symlink_metadata(path).is_ok() {
                return Err(e);
            }
            let busy = || std::io::Error::new(std::io::ErrorKind::WouldBlock, "a keyring is being created");
            let stale = match fs::symlink_metadata(&claim).and_then(|m| m.modified()) {
                // Dated ahead by less than CLAIM_STALE (a clock stepped
                // back a little under a live creator) it is still live,
                // and self-heals once the clock passes it (delta audit D4).
                Ok(t) => match t.elapsed() {
                    Ok(age) => age >= CLAIM_STALE,
                    Err(ahead) => ahead.duration() >= CLAIM_STALE,
                },
                Err(_) => false,
            };
            if !stale {
                return Err(busy());
            }
            let mut mine = claim.as_os_str().to_owned();
            let nanos = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_or(0, |d| d.as_nanos());
            mine.push(format!(".{}.{nanos}", std::process::id()));
            let mine = PathBuf::from(mine);
            if fs::rename(&claim, &mine).is_err() {
                return Err(busy());
            }
            let _ = fs::remove_file(&mine);
            take().map_err(|e| if e.kind() == std::io::ErrorKind::AlreadyExists { busy() } else { e })?;
        }
        Err(e) => return Err(e),
    }
    let published = if fs::symlink_metadata(path).is_ok() {
        Err(std::io::Error::from(std::io::ErrorKind::AlreadyExists))
    } else {
        rename(tmp, path)
    };
    let _ = fs::remove_file(&claim);
    published
}

/// Sync the directory holding `path`, so a rename into it is durable. Best
/// effort: where a directory cannot be opened or synced (Windows, which has
/// no such call for directories; Emscripten's IDBFS, whose fsync is a stub)
/// the rename stands as the platform leaves it.
fn sync_parent(path: &Path) {
    #[cfg(unix)]
    {
        let dir = match path.parent() {
            Some(d) if !d.as_os_str().is_empty() => d,
            _ => Path::new("."),
        };
        if let Ok(d) = fs::File::open(dir) {
            let _ = d.sync_all();
        }
    }
    #[cfg(not(unix))]
    {
        let _ = path;
    }
}

/// XChaCha20-Poly1305's nonce: 24 bytes, long enough to draw at random for
/// every seal without a counter to keep.
pub(crate) const NONCE_LEN: usize = 24;

/// The salt a fresh Argon2id derivation gets.
pub(crate) const SALT_LEN: usize = 16;

/// A fresh random salt for [`argon2id`].
pub(crate) fn fresh_salt() -> Vec<u8> {
    let mut salt = vec![0u8; SALT_LEN];
    OsRng.fill_bytes(&mut salt);
    salt
}

/// Encrypt `msg` under `kek` with XChaCha20-Poly1305 and a fresh random
/// nonce, binding `aad`; returns `(nonce, ciphertext)`.
///
/// This is the one wrap this crate does: a slot wraps the DEK with the slot
/// name as `aad`, and a backup wraps its own key and its manifest the same
/// way with labels of its own. One function, so the two cannot drift apart
/// in nonce length or associated-data handling.
pub(crate) fn seal(kek: &[u8; 32], aad: &[u8], msg: &[u8]) -> Result<(Vec<u8>, Vec<u8>)> {
    let mut nonce = [0u8; NONCE_LEN];
    OsRng.fill_bytes(&mut nonce);
    let cipher = XChaCha20Poly1305::new(kek.into());
    let ct = cipher
        .encrypt(XNonce::from_slice(&nonce), Payload { msg, aad })
        .map_err(|_| KeyringError::Arg("sealing failed".into()))?;
    Ok((nonce.to_vec(), ct))
}

/// [`seal`] with a nonce the caller chose: for a stream of chunks whose
/// nonces are a prefix and a counter, so a chunk cannot be moved. The
/// crate's [`crate::seal`]. Infallible: the AEAD refuses only a message
/// longer than this crate can hold in memory.
pub(crate) fn seal_with_nonce(kek: &[u8; 32], nonce: &[u8; NONCE_LEN], aad: &[u8], msg: &[u8]) -> Vec<u8> {
    let cipher = XChaCha20Poly1305::new(kek.into());
    cipher
        .encrypt(XNonce::from_slice(nonce), Payload { msg, aad })
        .expect("XChaCha20-Poly1305 seals any message that fits in memory")
}

/// `n` random bytes.
pub(crate) fn fresh_bytes(n: usize) -> Vec<u8> {
    let mut out = vec![0u8; n];
    OsRng.fill_bytes(&mut out);
    out
}

/// The inverse of [`seal`]. A failure is [`KeyringError::WrongSecret`]: the
/// AEAD cannot tell a wrong key from a changed byte, and the caller knows
/// which of the two it was checking for.
pub(crate) fn open_sealed(
    kek: &[u8; 32],
    aad: &[u8],
    nonce: &[u8],
    ct: &[u8],
) -> Result<Zeroizing<Vec<u8>>> {
    if nonce.len() != NONCE_LEN {
        return Err(KeyringError::WrongSecret);
    }
    let cipher = XChaCha20Poly1305::new(kek.into());
    cipher
        .decrypt(XNonce::from_slice(nonce), Payload { msg: ct, aad })
        .map(Zeroizing::new)
        .map_err(|_| KeyringError::WrongSecret)
}

/// For `skip_serializing_if`: a false flag is left out of the file entirely,
/// so a software-only slot serialises exactly as it did before hardware
/// binding existed.
fn is_false(b: &bool) -> bool {
    !*b
}

/// The Argon2 input for a device-bound slot: the typed secret with the
/// device's 32 bytes appended.
///
/// Concatenation rather than an HKDF step, which would mean another
/// dependency on every target this crate builds for, the browser included.
/// It is unambiguous because the device part is always exactly 32 bytes at
/// the end, so no (pin, device) pair can produce the same input as another,
/// and the whole of it goes through the same memory-hard function -- an
/// attacker missing the device bytes is searching 2^256, not 10^6.
fn pin_and_device(pin: &[u8], device: &[u8; 32]) -> Zeroizing<Vec<u8>> {
    let mut v = Zeroizing::new(Vec::with_capacity(pin.len() + 32));
    v.extend_from_slice(pin);
    v.extend_from_slice(device);
    v
}

impl Slot {
    /// Whether the slot should be wrapped again the next time it is opened:
    /// bound as format 1, or derived at less memory or fewer passes than
    /// this build's [`ARGON2`] ([`argon2_params`]: in a `test-kdf` build
    /// the environment's, so a slot the suite wrote cheap is not dated).
    fn is_dated(&self) -> bool {
        let now = argon2_params().unwrap_or(ARGON2);
        self.aad != AAD_2
            || matches!(&self.kdf, Kdf::Argon2id { params, .. } if params.m_kib < now.m_kib || params.t < now.t)
    }
}

/// `dek` wrapped under `secret` as a fresh slot: a new salt and this build's
/// parameters, a new nonce, bound as `aad` says.
fn wrap(secret: &Secret, dek: &Dek, aad: u32) -> Result<Slot> {
    let (kdf, kek) = derive_new(secret)?;
    let mut slot = Slot {
        kdf,
        aad,
        nonce: Vec::new(),
        wrapped: Vec::new(),
    };
    let (nonce, wrapped) = seal(&kek, &slot_aad(secret.slot(), &slot)?, dek.as_bytes())?;
    slot.nonce = nonce;
    slot.wrapped = wrapped;
    Ok(slot)
}

/// A fresh KDF description for `secret` and the KEK it yields.
fn derive_new(secret: &Secret) -> Result<(Kdf, Zeroizing<[u8; 32]>)> {
    Ok(match secret {
        Secret::Key(k) => (Kdf::None, k.clone()),
        Secret::Passphrase(s) | Secret::Pin(s) => {
            let params = argon2_params()?;
            let salt = fresh_salt();
            let kek = argon2id(s, &salt, params)?;
            (
                Kdf::Argon2id {
                    salt,
                    params,
                    hw: false,
                },
                kek,
            )
        }
        Secret::PinWithDevice(pin, device) => {
            let params = argon2_params()?;
            let salt = fresh_salt();
            let kek = argon2id(&pin_and_device(pin, device), &salt, params)?;
            (
                Kdf::Argon2id {
                    salt,
                    params,
                    hw: true,
                },
                kek,
            )
        }
    })
}

/// The KEK for `secret` under the KDF a slot was written with.
fn derive_existing(secret: &Secret, kdf: &Kdf) -> Result<Zeroizing<[u8; 32]>> {
    match (secret, kdf) {
        (Secret::Key(k), Kdf::None) => Ok(k.clone()),
        (
            Secret::Passphrase(s) | Secret::Pin(s),
            Kdf::Argon2id {
                salt,
                params,
                hw: false,
            },
        ) => argon2id(s, salt, params.checked().map_err(KeyringError::Arg)?),
        (
            Secret::PinWithDevice(pin, device),
            Kdf::Argon2id {
                salt,
                params,
                hw: true,
            },
        ) => argon2id(&pin_and_device(pin, device), salt, params.checked().map_err(KeyringError::Arg)?),
        // The two halves of the mismatch, each said plainly: a host that has
        // lost its device key should be told that, not handed a KEK that
        // opens nothing and looks like a wrong PIN.
        (Secret::Pin(_), Kdf::Argon2id { hw: true, .. }) => Err(KeyringError::Arg(
            "the pin slot is bound to this device; unlocking it needs the device key too".into(),
        )),
        (Secret::PinWithDevice(..), Kdf::Argon2id { hw: false, .. }) => Err(KeyringError::Arg(
            "the pin slot is not bound to a device key; unlock it with the pin alone".into(),
        )),
        (s, _) => Err(KeyringError::Arg(format!(
            "{} slot was written with a different kind of key derivation",
            s.slot()
        ))),
    }
}

/// Argon2id over `secret` and `salt` to a 32-byte KEK. Crate-visible so
/// [`crate::argon2id`] derives exactly as a slot does. Parameters read from a
/// file go through [`Argon2Params::checked`] first.
///
/// A parameter set the argon2 crate refuses is an error, never a key. This
/// used to hand back the zero-initialised buffer when `Params::new`
/// failed, on the theory that a KEK of zeros "opens nothing" -- but a
/// file's writer knows those zeros as well as anyone, so a slot recording
/// `t=0` with its key wrapped under thirty-two zero bytes unwrapped for
/// every passphrase typed (review 2026-09-25, M1).
pub(crate) fn argon2id(secret: &[u8], salt: &[u8], p: Argon2Params) -> Result<Zeroizing<[u8; 32]>> {
    let params = Params::new(p.m_kib, p.t, p.p, Some(32)).map_err(|e| {
        KeyringError::Arg(format!(
            "argon2 parameters m={} KiB t={} p={} are refused by argon2: {e}",
            p.m_kib, p.t, p.p
        ))
    })?;
    let mut out = Zeroizing::new([0u8; 32]);
    // The working memory is ours, wiped when dropped: hash_password_into
    // frees its own unwiped, and with p = 1 the KEK is one hash of its last
    // block (audit 2026-10-12, crypto L1).
    let mut memory = Zeroizing::new(vec![argon2::Block::default(); params.block_count()]);
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into_with_memory(secret, salt, out.as_mut(), memory.as_mut_slice())
        .map_err(|e| KeyringError::Arg(format!("argon2 could not derive a key: {e}")))?;
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp(tag: &str) -> PathBuf {
        let mut p = std::env::temp_dir();
        p.push(format!("axs-keyring-{}-{tag}.keys", std::process::id()));
        let _ = fs::remove_file(&p);
        p
    }

    #[test]
    fn a_wrapped_key_unwraps_under_every_slot_and_no_other_secret() {
        let path = temp("roundtrip");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::passphrase("correct horse"), &dek).unwrap();
        k.set_slot(&Secret::pin("482913"), &dek).unwrap();
        k.set_slot(&Secret::key([7u8; 32]), &dek).unwrap();
        assert_eq!(k.slots(), vec!["passphrase", "pin", "device"]);

        // Fresh from disk, as the next launch sees it.
        let k = Keyring::load(&path).unwrap().expect("written");
        for s in [
            Secret::passphrase("correct horse"),
            Secret::pin("482913"),
            Secret::key([7u8; 32]),
        ] {
            assert_eq!(k.unwrap(&s).unwrap().as_bytes(), dek.as_bytes());
        }
        assert!(matches!(
            k.unwrap(&Secret::pin("482914")),
            Err(KeyringError::WrongSecret)
        ));
        // A PIN does not open the passphrase slot even when it matches the PIN.
        assert_eq!(k.unwrap(&Secret::passphrase("482913")).unwrap_err(), KeyringError::WrongSecret);
        assert!(matches!(
            k.unwrap(&Secret::key([8u8; 32])),
            Err(KeyringError::WrongSecret)
        ));
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn the_last_slot_cannot_be_cleared_and_a_missing_one_is_named() {
        let path = temp("last-slot");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        assert!(matches!(k.clear_slot("pin"), Err(KeyringError::Arg(_))));
        assert!(matches!(
            k.unwrap(&Secret::passphrase("x")),
            Err(KeyringError::Arg(m)) if m.contains("no passphrase slot")
        ));
        k.set_slot(&Secret::passphrase("x"), &dek).unwrap();
        k.clear_slot("pin").unwrap();
        assert_eq!(k.slots(), vec!["passphrase"]);
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn autolock_defaults_follow_the_pin_slot_until_the_user_chooses() {
        let path = temp("autolock");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::passphrase("x"), &dek).unwrap();
        assert_eq!(k.autolock(), 0);
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        assert_eq!(k.autolock(), DEFAULT_AUTOLOCK_WITH_PIN);
        k.set_autolock(60).unwrap();
        k.clear_slot("pin").unwrap();
        assert_eq!(Keyring::load(&path).unwrap().unwrap().autolock(), 60);
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn a_slot_asking_for_absurd_argon2_parameters_is_refused_before_deriving() {
        let path = temp("absurd");
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::passphrase("correct horse"), &Dek::generate()).unwrap();
        let mut v: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        // 4 TiB, from a file: with no bound the argon2 crate tries to allocate it.
        *v.pointer_mut("/slots/passphrase/kdf/m_kib").unwrap() = serde_json::Value::from(u32::MAX);
        fs::write(&path, serde_json::to_vec(&v).unwrap()).unwrap();
        let k = Keyring::load(&path).unwrap().unwrap();
        let err = k.unwrap(&Secret::passphrase("correct horse")).unwrap_err();
        assert!(matches!(&err, KeyringError::Arg(m) if m.contains("beyond what this build derives")), "{err:?}");
        // The bound is wide enough for every parameter set we ever wrote.
        assert_eq!(ARGON2_FULL.checked(), Ok(ARGON2_FULL));
        assert_eq!(ARGON2.checked(), Ok(ARGON2));
        assert!(Argon2Params { t: 33, ..ARGON2_FULL }.checked().is_err());
        assert!(Argon2Params { p: 17, ..ARGON2_FULL }.checked().is_err());
        let _ = fs::remove_file(&path);
    }

    /// `TACKY_TEST_ARGON2` (a `test-kdf` build's) is three numbers argon2
    /// accepts, or an argument error naming the variable; the parse alone,
    /// since a test that set the variable would race every other test that
    /// derives.
    #[test]
    fn the_test_argon2_variable_is_three_numbers_argon2_accepts() {
        assert_eq!(parse_test_argon2("8,1,1"), Ok(Argon2Params { m_kib: 8, t: 1, p: 1 }));
        assert_eq!(parse_test_argon2(" 65536, 3 ,1"), Ok(ARGON2_FULL));
        for (v, why) in [
            ("8,1", "2 numbers"),
            ("8,1,1,1", "4 numbers"),
            ("8,x,1", "not M_KIB,T,P"),
            ("-8,1,1", "not M_KIB,T,P"),
            ("4,1,1", "below what argon2 derives"),
            ("8,0,1", "below what argon2 derives"),
            ("1048576,1,1", "beyond what this build derives"),
        ] {
            let err = parse_test_argon2(v).unwrap_err();
            assert!(matches!(&err, KeyringError::Arg(m) if m.contains(TEST_ARGON2_ENV) && m.contains(why)), "{v}: {err:?}");
        }
    }

    /// Without `test-kdf` the variable is never read: a slot gets ARGON2
    /// whatever the environment says.
    #[cfg(not(feature = "test-kdf"))]
    #[test]
    fn without_test_kdf_new_slots_get_the_build_s_parameters() {
        assert_eq!(argon2_params(), Ok(ARGON2));
    }

    /// Audit of 2026-10-08, N2: a backup someone sent could ask for 1 GiB
    /// and 32 passes, an OOM kill or a minute's hang on a phone before the
    /// passphrase was checked. The bound is 256 MiB and 8 passes now: at
    /// most about ten unlocks' work, and reached at its edge.
    #[test]
    fn a_file_may_ask_for_at_most_256_mib_and_8_passes() {
        let edge = Argon2Params { m_kib: 256 * 1024, t: 8, p: 1 };
        assert_eq!(edge.checked(), Ok(edge));
        for p in [
            Argon2Params { m_kib: 1024 * 1024, t: 32, p: 1 },
            Argon2Params { m_kib: 256 * 1024 + 1, t: 3, p: 1 },
            Argon2Params { m_kib: 65536, t: 9, p: 1 },
        ] {
            assert!(p.checked().unwrap_err().contains("beyond what this build derives"), "{p:?}");
        }
        // The primitive a backup's reader calls refuses it before deriving.
        assert!(matches!(crate::argon2id(b"x", b"saltsalt", 1024 * 1024, 32, 1), Err(KeyringError::Arg(_))));
    }

    /// Review 2026-09-25, M1: a slot recording parameters argon2 refuses
    /// used to derive a KEK of thirty-two zeros and go on to unwrap with
    /// it. A file whose `wrapped` blob was sealed under those zeros then
    /// opened under *any* passphrase, to a DEK its writer chose.
    #[test]
    fn a_slot_recording_parameters_argon2_rejects_is_refused_not_opened() {
        // The primitive first: no parameter set below argon2's floor yields a key.
        for p in [
            Argon2Params { t: 0, ..ARGON2 },
            Argon2Params { p: 0, ..ARGON2 },
            Argon2Params { m_kib: 4, p: 1, ..ARGON2 },
            Argon2Params { m_kib: 16, p: 4, ..ARGON2 },
        ] {
            assert!(p.checked().unwrap_err().contains("below what argon2 derives"), "{p:?}");
            assert!(argon2id(b"482913", &[0u8; 16], p).is_err(), "{p:?}");
        }
        assert_eq!(ARGON2.checked(), Ok(ARGON2));

        // Then the attack as the review describes it: the planted slot.
        let path = temp("zero-kek");
        let planted = Dek::generate();
        let zeros = [0u8; 32];
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::passphrase("whatever"), &planted).unwrap();
        for (tag, params) in [
            ("t", Argon2Params { t: 0, ..ARGON2 }),
            ("p", Argon2Params { p: 0, ..ARGON2 }),
            ("m", Argon2Params { m_kib: 4, ..ARGON2 }),
        ] {
            let mut slot = Slot {
                kdf: Kdf::Argon2id {
                    salt: fresh_salt(),
                    params,
                    hw: false,
                },
                aad: AAD_2,
                nonce: Vec::new(),
                wrapped: Vec::new(),
            };
            (slot.nonce, slot.wrapped) = seal(&zeros, &slot_aad(SLOT_PASSPHRASE, &slot).unwrap(), planted.as_bytes()).unwrap();
            let mut file = k.file.clone();
            file.slots.insert(SLOT_PASSPHRASE.to_owned(), slot);
            fs::write(&path, serde_json::to_vec(&file).unwrap()).unwrap();
            let loaded = Keyring::load(&path).unwrap().unwrap();
            for pw in ["correct horse", "whatever", ""] {
                let err = loaded.unwrap(&Secret::passphrase(pw)).unwrap_err();
                let KeyringError::Arg(m) = &err else { panic!("{tag} {pw:?}: {err:?}") };
                assert!(m.contains("below what argon2 derives"), "{tag} {pw:?}: {m}");
            }
        }
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn the_file_is_the_documented_json() {
        let path = temp("shape");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        k.set_slot(&Secret::key([1u8; 32]), &dek).unwrap();
        let v: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let at = |p: &str| v.pointer(p).cloned().unwrap_or(serde_json::Value::Null);
        assert_eq!(at("/version"), 2);
        assert!(at("/autolock").is_null());
        assert_eq!(at("/slots/pin/kdf/kind"), "argon2id");
        assert_eq!((at("/slots/pin/aad"), at("/slots/device/aad")), (2.into(), 2.into()));
        assert!(at("/policy/nonce").is_string() && at("/policy/sealed").is_string());
        assert_eq!(at("/slots/pin/kdf/m_kib"), ARGON2.m_kib);
        assert_eq!(at("/slots/device/kdf/kind"), "none");
        assert!(at("/slots/device/kdf/salt").is_null());
        assert!(at("/check/nonce").is_string() && at("/check/sealed").is_string());
        let _ = fs::remove_file(&path);
    }

    #[cfg(unix)]
    #[test]
    fn a_save_writes_through_no_link_or_file_planted_at_a_temporary_name() {
        use std::os::unix::fs::PermissionsExt as _;
        let path = temp("planted");
        let victim = temp("victim");
        fs::write(&victim, b"untouched").unwrap();
        // The name every save used to write first, and open without O_EXCL.
        let mut old_tmp = path.clone().into_os_string();
        old_tmp.push(".tmp");
        let old_tmp = PathBuf::from(old_tmp);
        let _ = fs::remove_file(&old_tmp);
        std::os::unix::fs::symlink(&victim, &old_tmp).unwrap();
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([2u8; 32]), &dek).unwrap();
        k.set_autolock(60).unwrap();
        assert_eq!(fs::read(&victim).unwrap(), b"untouched");
        let meta = fs::symlink_metadata(&path).unwrap();
        assert!(meta.file_type().is_file(), "the keyring is a file of its own, not the link");
        assert_eq!(meta.permissions().mode() & 0o777, 0o600);
        assert_eq!(Keyring::load(&path).unwrap().unwrap().autolock(), 60);
        // No temporary is left beside it.
        let dir = path.parent().unwrap();
        let stem = path.file_name().unwrap().to_str().unwrap().to_owned();
        let left: Vec<_> = fs::read_dir(dir)
            .unwrap()
            .filter_map(|e| e.ok())
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .filter(|n| n.starts_with(&format!("{stem}.tmp.")))
            .collect();
        assert!(left.is_empty(), "{left:?}");
        for p in [&path, &victim, &old_tmp] {
            let _ = fs::remove_file(p);
        }
    }

    #[test]
    fn a_slot_is_refused_for_a_key_that_is_not_the_one_the_keyring_wraps() {
        let path = temp("wrong-dek");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::passphrase("correct horse"), &dek).unwrap();
        let stale = Dek::generate();
        let refused = KeyringError::Arg("the key given is not the one this keyring wraps".into());
        assert_eq!(k.set_slot(&Secret::pin("1234"), &stale).unwrap_err(), refused);
        // As the next launch sees it, too.
        let mut k = Keyring::load(&path).unwrap().unwrap();
        assert_eq!(k.set_slot(&Secret::pin("1234"), &stale).unwrap_err(), refused);
        assert_eq!(k.slots(), vec!["passphrase"], "nothing was wrapped");
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        assert_eq!(k.unwrap(&Secret::pin("1234")).unwrap().as_bytes(), dek.as_bytes());
        let _ = fs::remove_file(&path);
    }

    /// A keyring as format 1 wrote it before the key check existed: one
    /// device slot under `key`, bound by its name alone, no check, no
    /// policy, `autolock` as given.
    fn format_1(path: &Path, key: [u8; 32], dek: &Dek, autolock: Option<u32>) -> Keyring {
        use base64::Engine as _;
        let b64 = |b: &[u8]| base64::engine::general_purpose::STANDARD.encode(b);
        let (nonce, wrapped) = seal(&key, SLOT_DEVICE.as_bytes(), dek.as_bytes()).unwrap();
        let v = serde_json::json!({
            "version": 1,
            "autolock": autolock,
            "slots": {"device": {"kdf": {"kind": "none"}, "nonce": b64(&nonce), "wrapped": b64(&wrapped)}},
        });
        fs::write(path, serde_json::to_vec_pretty(&v).unwrap()).unwrap();
        Keyring::load(path).unwrap().unwrap()
    }

    #[test]
    fn a_keyring_from_before_the_check_records_it_at_its_first_unwrap() {
        let path = temp("late-check");
        let dek = Dek::generate();
        let mut k = format_1(&path, [6u8; 32], &dek, None);
        assert_eq!(k.unwrap_recording(&Secret::key([6u8; 32])).unwrap().as_bytes(), dek.as_bytes());
        let v: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert!(v.pointer("/check/sealed").is_some(), "recorded on disk");
        let mut k = Keyring::load(&path).unwrap().unwrap();
        assert!(matches!(k.set_slot(&Secret::pin("1234"), &Dek::generate()), Err(KeyringError::Arg(_))));
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        // A wrong secret records nothing, and changes nothing.
        let mut k = format_1(&path, [6u8; 32], &dek, None);
        let before = fs::read(&path).unwrap();
        assert_eq!(k.unwrap_recording(&Secret::key([9u8; 32])).unwrap_err(), KeyringError::WrongSecret);
        assert_eq!(fs::read(&path).unwrap(), before);
        let _ = fs::remove_file(&path);
    }

    /// Review of tacky-crypto and tacky-keyring, 2026-10-07, S6: the
    /// migration. A format 1 keyring unlocks; its first unlock records the
    /// check and the policy and wraps the slot again bound as format 2, and
    /// the file is version 2 from then on, opening as before.
    #[test]
    fn a_format_1_keyring_unlocks_and_moves_to_format_2_at_its_first_unlock() {
        let path = temp("format-1");
        let dek = Dek::generate();
        let mut k = format_1(&path, [6u8; 32], &dek, Some(60));
        assert_eq!(k.unwrap(&Secret::key([6u8; 32])).unwrap().as_bytes(), dek.as_bytes(), "read as it is");
        // Metadata alone keeps it format 1, for the builds before this one.
        k.set_autolock(120).unwrap();
        let v: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert_eq!((v["version"].clone(), v.pointer("/slots/device/aad").cloned()), (1.into(), None));
        assert_eq!(k.unwrap_recording(&Secret::key([6u8; 32])).unwrap().as_bytes(), dek.as_bytes());
        let v: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert_eq!((v["version"].clone(), v["slots"]["device"]["aad"].clone()), (2.into(), 2.into()));
        let mut k = Keyring::load(&path).unwrap().unwrap();
        assert_eq!(k.unwrap(&Secret::key([6u8; 32])).unwrap().as_bytes(), dek.as_bytes());
        assert!(!k.autolock_verified(&dek), "the delay a format 1 file carried is never vouched for");
        assert_eq!(k.autolock(), 120);
        k.set_autolock_vouched(120, &dek).unwrap();
        assert!(Keyring::load(&path).unwrap().unwrap().autolock_verified(&dek), "until it is set with the key");
        let _ = fs::remove_file(&path);
    }

    /// Audit of 2026-10-08, S2: a format 1 keyring put back whole (an old
    /// copy, or a migrated file cut back to look like one) loads, and its
    /// first unlock used to vouch for the delay it carried, a forged
    /// "never" included. Neither that unlock nor the next vouches for it.
    #[test]
    fn a_format_1_keyring_s_delay_is_not_vouched_for_by_its_migration() {
        let path = temp("format-1-rollback");
        let dek = Dek::generate();
        for autolock in [Some(0), None, Some(900)] {
            let mut k = format_1(&path, [6u8; 32], &dek, autolock);
            let unlocked = k.unwrap_recording(&Secret::key([6u8; 32])).unwrap();
            assert!(!k.autolock_verified(&unlocked), "{autolock:?}: not at the migrating unlock");
            let mut k = Keyring::load(&path).unwrap().unwrap();
            assert_eq!(k.file.version, VERSION, "{autolock:?}: migrated");
            let unlocked = k.unwrap_recording(&Secret::key([6u8; 32])).unwrap();
            assert!(!k.autolock_verified(&unlocked), "{autolock:?}: nor at the next");
            // Adding a slot while unlocked does not vouch for it either.
            k.set_slot(&Secret::pin("1234"), &dek).unwrap();
            assert!(!k.autolock_verified(&dek), "{autolock:?}: nor by a new slot");
        }
        let _ = fs::remove_file(&path);
    }

    /// Audit of 2026-10-08, S3: the policy covers the delay in effect. A
    /// `null` delay is 900 s beside a pin slot and 0 without one, and
    /// slots are not covered by the policy, so deleting the pin slot from
    /// the file used to turn 900 s into "never" under a policy that still
    /// verified.
    #[test]
    fn deleting_the_pin_slot_from_the_file_unvouches_the_default_delay() {
        let path = temp("pin-deleted");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        k.set_slot(&Secret::key([3u8; 32]), &dek).unwrap();
        assert!(k.autolock_verified(&dek) && k.autolock() == DEFAULT_AUTOLOCK_WITH_PIN);
        let mut k = edited(&path, |v| drop(v["slots"].as_object_mut().unwrap().remove("pin")));
        let unlocked = k.unwrap_recording(&Secret::key([3u8; 32])).unwrap();
        assert_eq!(k.autolock(), 0);
        assert!(!k.autolock_verified(&unlocked), "the delay in effect changed, so the vouch is gone");
        let _ = fs::remove_file(&path);
    }

    /// The other side of S3: a slot change made with the key keeps the
    /// delay vouched for, whichever way it moves the delay in effect, and
    /// one made without it (clear_slot) leaves it unvouched.
    #[test]
    fn a_slot_change_with_the_key_keeps_the_delay_vouched_for() {
        let path = temp("slot-revouch");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::passphrase("x"), &dek).unwrap();
        assert!(k.autolock_verified(&dek) && k.autolock() == 0);
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        assert!(k.autolock_verified(&dek) && k.autolock() == DEFAULT_AUTOLOCK_WITH_PIN, "0 -> 900 by a new pin slot");
        k.clear_slot_vouched("pin", &dek).unwrap();
        assert!(k.autolock_verified(&dek) && k.autolock() == 0, "900 -> 0 by clearing it with the key");
        assert!(Keyring::load(&path).unwrap().unwrap().autolock_verified(&dek), "and saved so");
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        k.clear_slot("pin").unwrap();
        assert!(!k.autolock_verified(&dek), "cleared without the key: unvouched");
        assert!(matches!(k.clear_slot_vouched("passphrase", &Dek::generate()), Err(KeyringError::Arg(_))));
        // A policy that did not hold is not laundered by a slot change.
        k.set_slot(&Secret::pin("5678"), &dek).unwrap();
        k.set_autolock(0).unwrap();
        k.clear_slot_vouched("pin", &dek).unwrap();
        assert!(!k.autolock_verified(&dek), "set while locked stays unvouched");
        let _ = fs::remove_file(&path);
    }

    /// The policy alpha6 wrote counts for a `null` delay beside a pin slot
    /// (900 s, which no slot deletion can lower without changing what it
    /// verifies against) and for nothing else.
    #[test]
    fn an_alpha6_policy_counts_only_for_the_default_beside_a_pin_slot() {
        let path = temp("legacy-policy");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        k.set_slot(&Secret::key([3u8; 32]), &dek).unwrap();
        k.file.policy = Some(Check::sealed(&dek, LEGACY_NULL_AAD).unwrap());
        k.save().unwrap();
        assert!(k.autolock_verified(&dek));
        let k = edited(&path, |v| drop(v["slots"].as_object_mut().unwrap().remove("pin")));
        assert!(!k.autolock_verified(&dek));
        let _ = fs::remove_file(&path);
    }

    /// A file cut back to look older is refused, not migrated again: a
    /// version 2 keyring without its check or its policy, and a version 1
    /// keyring holding a slot only version 2 writes.
    #[test]
    fn a_keyring_stripped_of_what_its_format_carries_is_refused_at_load() {
        let path = temp("stripped");
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([6u8; 32]), &Dek::generate()).unwrap();
        let pristine: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let edits: [(&str, fn(&mut serde_json::Value)); 3] = [
            ("v2 without check", |v| drop(v.as_object_mut().unwrap().remove("check"))),
            ("v2 without policy", |v| drop(v.as_object_mut().unwrap().remove("policy"))),
            ("v1 with a v2 slot", |v| {
                let o = v.as_object_mut().unwrap();
                o.remove("check");
                o.remove("policy");
                o.insert("version".into(), 1.into());
            }),
        ];
        for (what, edit) in edits {
            let mut v = pristine.clone();
            edit(&mut v);
            fs::write(&path, serde_json::to_vec(&v).unwrap()).unwrap();
            let err = Keyring::load(&path).unwrap_err();
            assert!(matches!(&err, KeyringError::Format(m) if m.contains("without what that format carries")), "{what}: {err:?}");
        }
        let _ = fs::remove_file(&path);
    }

    /// A regression guard, not the module doc's claim (64 MiB, about 0.3 s
    /// on a phone): under `fast-kdf` it times 8 MiB and one pass. Named for
    /// what it checks since 2026-10-07 (review of tacky-crypto and
    /// tacky-keyring, nit 11: it was `unlock_cost_is_what_the_module_doc_claims`).
    #[test]
    fn one_unwrap_at_this_build_s_parameters_takes_under_five_seconds() {
        let dek = Dek::generate();
        let mut k = Keyring::new(temp("cost"));
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        let t = std::time::Instant::now();
        k.unwrap(&Secret::pin("1234")).unwrap();
        let took = t.elapsed();
        println!("argon2id {ARGON2:?}: one unwrap took {took:?}");
        // Generous: a CI box under load. The point is a regression that
        // makes unlock take seconds on a phone, not a benchmark.
        assert!(took.as_secs() < 5, "an unwrap took {took:?}");
        let _ = fs::remove_file(k.path());
    }

    #[test]
    fn debug_output_names_the_slot_and_never_the_key() {
        let dek = Dek::from_bytes([0x5a; 32]);
        assert_eq!(format!("{dek:?}"), "Dek(<redacted>)");
        for (s, want) in [
            (Secret::passphrase("correct horse"), "Secret::passphrase(<redacted>)"),
            (Secret::pin("482913"), "Secret::pin(<redacted>)"),
            (Secret::key([0x5a; 32]), "Secret::device(<redacted>)"),
            (Secret::pin_with_device("482913", [0x5a; 32]), "Secret::pin(<redacted>)"),
        ] {
            assert_eq!(format!("{s:?}"), want);
        }
        // The keyring's own Debug shows its slots (wrapped, so nothing to
        // hide) and not the DEK they wrap.
        let path = temp("debug");
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([7u8; 32]), &dek).unwrap();
        let dbg = format!("{k:?}");
        assert!(dbg.contains("Slot") && dbg.contains("device") && dbg.contains("None"), "{dbg}");
        assert!(!dbg.contains("90, 90, 90, 90"), "the DEK's bytes: {dbg}");
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn the_keyring_of_a_database_is_its_name_with_keys_appended() {
        assert_eq!(Keyring::path_for(Path::new("/data/tacky/chat.db")), PathBuf::from("/data/tacky/chat.db.keys"));
        assert_eq!(Keyring::path_for(Path::new("chat.db")), PathBuf::from("chat.db.keys"));
        assert_eq!(Keyring::path_for(Path::new("/data/store")), PathBuf::from("/data/store.keys"));
    }

    #[test]
    fn a_directory_where_the_keyring_should_be_is_an_io_error_not_an_absent_keyring() {
        let mut dir = std::env::temp_dir();
        dir.push(format!("axs-keyring-{}-dir.keys", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir(&dir).unwrap();
        assert!(Keyring::exists(&dir), "exists is whether the path can be stat'ed");
        let err = Keyring::load(&dir).unwrap_err();
        assert!(matches!(&err, KeyringError::Io(m) if m.starts_with("cannot read ")), "{err:?}");
        let err = Keyring::delete(&dir).unwrap_err();
        assert!(matches!(&err, KeyringError::Io(m) if m.starts_with("cannot delete ")), "{err:?}");
        assert!(dir.is_dir(), "a failed delete leaves it be");
        fs::remove_dir(&dir).unwrap();
    }

    #[test]
    fn metadata_alone_never_writes_a_keyring_with_no_slots() {
        let path = temp("no-slots");
        let mut k = Keyring::new(&path);
        let err = k.set_autolock(60).unwrap_err();
        assert!(matches!(&err, KeyringError::Arg(m) if m.contains("no slots is never written")), "{err:?}");
        // The marker waits for the first slot rather than failing.
        k.set_pending_rekey(true).unwrap();
        assert!(!path.exists(), "nothing on disk before a slot");
        k.set_slot(&Secret::key([3u8; 32]), &Dek::generate()).unwrap();
        let k = Keyring::load(&path).unwrap().unwrap();
        assert!(k.pending_rekey(), "the marker went to disk with the slot");
        let _ = fs::remove_file(&path);
    }

    /// Edit the file on disk as `f` says and load it again.
    fn edited(path: &Path, f: impl FnOnce(&mut serde_json::Value)) -> Keyring {
        let mut v: serde_json::Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
        f(&mut v);
        fs::write(path, serde_json::to_vec(&v).unwrap()).unwrap();
        Keyring::load(path).unwrap().unwrap()
    }

    #[test]
    fn a_slot_with_a_nonce_of_the_wrong_length_is_a_format_error() {
        let path = temp("short-nonce");
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([4u8; 32]), &Dek::generate()).unwrap();
        let k = edited(&path, |v| *v.pointer_mut("/slots/device/nonce").unwrap() = "AQIDBAU=".into());
        let err = k.unwrap(&Secret::key([4u8; 32])).unwrap_err();
        assert_eq!(err, KeyringError::Format("device slot has a malformed nonce".into()));
        // And the primitive underneath refuses one rather than panicking in
        // the AEAD's fixed-size nonce.
        assert_eq!(open_sealed(&[0u8; 32], b"", &[0u8; 5], b"x").unwrap_err(), KeyringError::WrongSecret);
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn a_slot_whose_derivation_does_not_fit_its_secret_is_refused_by_name() {
        let path = temp("kdf-mismatch");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::passphrase("correct horse"), &dek).unwrap();
        k.set_slot(&Secret::key([5u8; 32]), &dek).unwrap();
        // Swap the two slots' derivations: a passphrase slot claiming the
        // raw-key form, a device slot claiming Argon2id.
        let k = edited(&path, |v| {
            let pass = v.pointer("/slots/passphrase/kdf").unwrap().clone();
            let dev = v.pointer("/slots/device/kdf").unwrap().clone();
            *v.pointer_mut("/slots/passphrase/kdf").unwrap() = dev;
            *v.pointer_mut("/slots/device/kdf").unwrap() = pass;
        });
        for (s, slot) in [(Secret::passphrase("correct horse"), "passphrase"), (Secret::key([5u8; 32]), "device")] {
            assert_eq!(
                k.unwrap(&s).unwrap_err(),
                KeyringError::Arg(format!("{slot} slot was written with a different kind of key derivation"))
            );
        }
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn a_device_bound_pin_is_refused_for_a_slot_written_from_the_pin_alone() {
        let path = temp("pin-not-hw");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::pin("482913"), &dek).unwrap();
        assert!(!k.is_hardware("pin"));
        assert_eq!(
            k.unwrap(&Secret::pin_with_device("482913", [0x5a; 32])).unwrap_err(),
            KeyringError::Arg("the pin slot is not bound to a device key; unlock it with the pin alone".into())
        );
        assert_eq!(k.unwrap(&Secret::pin("482913")).unwrap().as_bytes(), dek.as_bytes());
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn a_keyring_from_before_the_check_takes_a_new_slot_for_any_key() {
        let path = temp("pre-check-slot");
        let dek = Dek::generate();
        let mut k = format_1(&path, [6u8; 32], &dek, None);
        // Nothing records which key the slots wrap, so nothing can refuse
        // one -- and nothing is recorded by the write either.
        let other = Dek::generate();
        k.set_slot(&Secret::pin("1234"), &other).unwrap();
        assert_eq!(k.unwrap(&Secret::pin("1234")).unwrap().as_bytes(), other.as_bytes());
        let v: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert!(v.pointer("/check").is_none());
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn a_keyring_that_cannot_be_rewritten_still_unlocks_and_records_nothing() {
        let mut dir = std::env::temp_dir();
        dir.push(format!("axs-keyring-{}-gone-dir", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let _ = fs::remove_file(&dir);
        fs::create_dir(&dir).unwrap();
        let path = dir.join("store.keys");
        let dek = Dek::generate();
        let mut k = format_1(&path, [6u8; 32], &dek, None);
        // The directory goes and a plain file takes its name: no write
        // under it can succeed, whoever runs this.
        fs::remove_dir_all(&dir).unwrap();
        fs::write(&dir, b"not a directory").unwrap();
        assert_eq!(k.unwrap_recording(&Secret::key([6u8; 32])).unwrap().as_bytes(), dek.as_bytes());
        assert!(k.file.check.is_none() && k.file.policy.is_none(), "a record that was not saved is not kept");
        assert_eq!(k.file.slots[SLOT_DEVICE].aad, 1, "nor the slot wrapped again");
        let err = k.set_autolock(60).unwrap_err();
        assert!(matches!(&err, KeyringError::Io(m) if m.starts_with("cannot write ")), "{err:?}");
        fs::remove_file(&dir).unwrap();
    }

    #[test]
    fn a_keyring_named_without_a_directory_is_written_in_the_current_one() {
        let name = format!("axs-keyring-{}-bare-name.keys", std::process::id());
        let path = PathBuf::from(&name);
        let _ = fs::remove_file(&path);
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([8u8; 32]), &dek).unwrap();
        let k = Keyring::load(std::env::current_dir().unwrap().join(&name)).unwrap().unwrap();
        assert_eq!(k.unwrap(&Secret::key([8u8; 32])).unwrap().as_bytes(), dek.as_bytes());
        Keyring::delete(&path).unwrap();
        assert!(!Keyring::exists(&path));
    }

    /// serde reads a struct from a JSON array as well as from an object, so
    /// a slot or check written positionally opens like the documented form.
    #[test]
    fn a_slot_and_a_check_written_as_arrays_read_as_their_fields() {
        let path = temp("positional");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([9u8; 32]), &dek).unwrap();
        let mut k = edited(&path, |v| {
            for at in ["/slots/device", "/check"] {
                let o = v.pointer(at).unwrap().as_object().unwrap().clone();
                let fields: &[&str] = if at == "/check" { &["nonce", "sealed"] } else { &["kdf", "aad", "nonce", "wrapped"] };
                *v.pointer_mut(at).unwrap() = fields.iter().map(|f| o[*f].clone()).collect();
            }
        });
        assert_eq!(k.unwrap(&Secret::key([9u8; 32])).unwrap().as_bytes(), dek.as_bytes());
        assert!(matches!(k.set_slot(&Secret::pin("1234"), &Dek::generate()), Err(KeyringError::Arg(_))));
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        // An array short of a field is not a slot.
        let mut v: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        *v.pointer_mut("/slots/device").unwrap() = serde_json::json!([{"kind": "none"}]);
        fs::write(&path, serde_json::to_vec(&v).unwrap()).unwrap();
        let err = Keyring::load(&path).unwrap_err();
        assert!(matches!(&err, KeyringError::Format(m) if m.contains("is not a keyring")), "{err:?}");
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn a_pin_bound_to_the_device_needs_both_and_says_so() {
        let path = temp("hw-pin");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::passphrase("correct horse"), &dek).unwrap();
        assert!(k.hardware_slots().is_empty());
        k.set_slot(&Secret::pin_with_device("482913", [5u8; 32]), &dek).unwrap();
        let k = Keyring::load(&path).unwrap().unwrap();
        assert!(k.is_hardware("pin") && !k.is_hardware("passphrase") && !k.is_hardware("device"));
        assert_eq!(k.hardware_slots(), vec!["pin"]);
        assert_eq!(k.unwrap(&Secret::pin_with_device("482913", [5u8; 32])).unwrap().as_bytes(), dek.as_bytes());
        assert_eq!(k.unwrap(&Secret::pin_with_device("482913", [6u8; 32])).unwrap_err(), KeyringError::WrongSecret);
        assert_eq!(k.unwrap(&Secret::pin_with_device("482914", [5u8; 32])).unwrap_err(), KeyringError::WrongSecret);
        assert_eq!(
            k.unwrap(&Secret::pin("482913")).unwrap_err(),
            KeyringError::Arg("the pin slot is bound to this device; unlocking it needs the device key too".into())
        );
        let _ = fs::remove_file(&path);
    }

    /// Every way a load ends, through one path type.
    #[test]
    fn a_load_is_none_a_keyring_or_says_why_not() {
        let path = temp("load-ends");
        assert!(Keyring::load(&path).unwrap().is_none(), "nothing there is no keyring, not an error");
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([1u8; 32]), &Dek::generate()).unwrap();
        assert_eq!(Keyring::load(&path).unwrap().unwrap().slots(), vec!["device"]);
        let mut v: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        v["version"] = 3.into();
        fs::write(&path, serde_json::to_vec(&v).unwrap()).unwrap();
        let err = Keyring::load(&path).unwrap_err();
        assert_eq!(err, KeyringError::Format(format!("{} is keyring format v3, this build reads v1 and v2", path.display())));
        fs::write(&path, b"{\"version\": 1").unwrap();
        let err = Keyring::load(&path).unwrap_err();
        assert!(matches!(&err, KeyringError::Format(m) if m.contains("is not a keyring")), "{err:?}");
        fs::remove_file(&path).unwrap();
        fs::create_dir(&path).unwrap();
        let err = Keyring::load(&path).unwrap_err();
        assert!(matches!(&err, KeyringError::Io(m) if m.starts_with("cannot read ")), "{err:?}");
        fs::remove_dir(&path).unwrap();
    }

    #[test]
    fn metadata_on_a_keyring_with_slots_is_saved_at_once() {
        let path = temp("pending-saved");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([2u8; 32]), &dek).unwrap();
        k.set_pending_rekey(true).unwrap();
        assert!(Keyring::load(&path).unwrap().unwrap().pending_rekey());
        k.set_pending_rekey(false).unwrap();
        assert!(!Keyring::load(&path).unwrap().unwrap().pending_rekey());
        // Clearing a slot that is not there is refused by name, and changes nothing.
        assert_eq!(k.clear_slot("pin").unwrap_err(), KeyringError::Arg("no pin slot".into()));
        assert_eq!(Keyring::load(&path).unwrap().unwrap().slots(), vec!["device"]);
        // A keyring that records its key already is not rewritten by an unwrap.
        let before = fs::read(&path).unwrap();
        assert_eq!(k.unwrap_recording(&Secret::key([2u8; 32])).unwrap().as_bytes(), dek.as_bytes());
        assert_eq!(fs::read(&path).unwrap(), before);
        let _ = fs::remove_file(&path);
    }

    /// Review of tacky-crypto and tacky-keyring, 2026-10-07, S6: a slot
    /// copied from another profile's keyring, under a passphrase both
    /// share, opens -- its KEK is the passphrase's -- but to the other
    /// profile's key, which the key check refuses by name.
    #[test]
    fn a_slot_copied_from_another_keyring_is_refused_not_unwrapped_to_its_key() {
        let (a, b) = (temp("copied-a"), temp("copied-b"));
        let (dek_a, dek_b) = (Dek::generate(), Dek::generate());
        let mut ka = Keyring::new(&a);
        ka.set_slot(&Secret::passphrase("shared horse"), &dek_a).unwrap();
        let mut kb = Keyring::new(&b);
        kb.set_slot(&Secret::passphrase("shared horse"), &dek_b).unwrap();
        kb.set_slot(&Secret::key([7u8; 32]), &dek_b).unwrap();
        let from_a: serde_json::Value = serde_json::from_slice(&fs::read(&a).unwrap()).unwrap();
        let mut kb = edited(&b, |v| v["slots"]["passphrase"] = from_a["slots"]["passphrase"].clone());
        let refused = KeyringError::Format("the passphrase slot does not wrap this keyring's key".into());
        assert_eq!(kb.unwrap(&Secret::passphrase("shared horse")).unwrap_err(), refused);
        let before = fs::read(&b).unwrap();
        assert_eq!(kb.unwrap_recording(&Secret::passphrase("shared horse")).unwrap_err(), refused);
        assert_eq!(fs::read(&b).unwrap(), before, "and nothing is recorded from it");
        assert_eq!(kb.unwrap(&Secret::key([7u8; 32])).unwrap().as_bytes(), dek_b.as_bytes(), "the keyring's own slot still opens");
        for p in [&a, &b] {
            let _ = fs::remove_file(p);
        }
    }

    /// Format 2 binds every field of a slot's derivation, and the binding
    /// itself: each one changed gives other associated data, and a slot
    /// whose `aad` is taken off reads as format 1 and does not open.
    #[test]
    fn every_field_of_a_slot_s_derivation_is_in_its_associated_data() {
        let slot = |kdf: Kdf| Slot { kdf, aad: AAD_2, nonce: vec![], wrapped: vec![] };
        let argon = |salt: &[u8], m_kib, t, p, hw| slot(Kdf::Argon2id { salt: salt.to_vec(), params: Argon2Params { m_kib, t, p }, hw });
        let base = slot_aad("pin", &argon(b"0123456789abcdef", 65536, 3, 1, false)).unwrap();
        for other in [
            argon(b"0123456789abcdeF", 65536, 3, 1, false),
            argon(b"0123456789abcde", 65536, 3, 1, false),
            argon(b"0123456789abcdef", 8192, 3, 1, false),
            argon(b"0123456789abcdef", 65536, 1, 1, false),
            argon(b"0123456789abcdef", 65536, 3, 2, false),
            argon(b"0123456789abcdef", 65536, 3, 1, true),
            slot(Kdf::None),
        ] {
            assert_ne!(slot_aad("pin", &other).unwrap(), base, "{other:?}");
        }
        assert_ne!(slot_aad("passphrase", &argon(b"0123456789abcdef", 65536, 3, 1, false)).unwrap(), base);
        assert_eq!(slot_aad("pin", &Slot { aad: 1, ..argon(b"x", 1, 1, 1, false) }).unwrap(), b"pin");
        assert!(matches!(slot_aad("pin", &Slot { aad: 3, ..slot(Kdf::None) }), Err(KeyringError::Format(_))));

        let path = temp("binding");
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([4u8; 32]), &Dek::generate()).unwrap();
        let k = edited(&path, |v| drop(v["slots"]["device"].as_object_mut().unwrap().remove("aad")));
        assert_eq!(k.unwrap(&Secret::key([4u8; 32])).unwrap_err(), KeyringError::WrongSecret);
        let _ = fs::remove_file(&path);
    }

    /// Review of tacky-crypto and tacky-keyring, 2026-10-07, S6: the
    /// autolock delay changed in the file by hand is seen at the next
    /// unlock; one set with the key is vouched for.
    #[test]
    fn a_tampered_autolock_is_seen_at_the_next_unlock() {
        let path = temp("autolock-tamper");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        assert!(k.autolock_verified(&dek), "the first slot vouches for the default");
        k.set_autolock_vouched(60, &dek).unwrap();
        let k = Keyring::load(&path).unwrap().unwrap();
        assert!(k.autolock_verified(&dek) && k.autolock() == 60);
        let mut k = edited(&path, |v| v["autolock"] = 0.into());
        let unlocked = k.unwrap_recording(&Secret::pin("1234")).unwrap();
        assert_eq!(k.autolock(), 0, "the file's delay is the one reported");
        assert!(!k.autolock_verified(&unlocked), "but not vouched for");
        assert!(!Keyring::load(&path).unwrap().unwrap().autolock_verified(&dek), "and the unlock did not vouch for it either");
        // Set while locked: the same, until it is set with the key.
        k.set_autolock(30).unwrap();
        assert!(!k.autolock_verified(&dek));
        k.set_autolock_vouched(30, &dek).unwrap();
        assert!(k.autolock_verified(&dek));
        assert!(!k.autolock_verified(&Dek::generate()), "vouched for by this keyring's key alone");
        assert_eq!(
            k.set_autolock_vouched(5, &Dek::generate()).unwrap_err(),
            KeyringError::Arg("the key given is not the one this keyring wraps".into())
        );
        assert_eq!(Keyring::load(&path).unwrap().unwrap().autolock(), 30, "a refused vouch changes nothing");
        let _ = fs::remove_file(&path);
    }

    /// A pin slot as an older or a `fast-kdf` build wrote it: Argon2id at
    /// `params`, bound as format 2.
    fn plant_pin(k: &mut Keyring, pin: &[u8], dek: &Dek, params: Argon2Params) {
        let salt = fresh_salt();
        let kek = argon2id(pin, &salt, params).unwrap();
        let mut slot = Slot {
            kdf: Kdf::Argon2id { salt, params, hw: false },
            aad: AAD_2,
            nonce: Vec::new(),
            wrapped: Vec::new(),
        };
        (slot.nonce, slot.wrapped) = seal(&kek, &slot_aad(SLOT_PIN, &slot).unwrap(), dek.as_bytes()).unwrap();
        k.file.slots.insert(SLOT_PIN.to_owned(), slot);
        k.save().unwrap();
    }

    /// Review of tacky-crypto and tacky-keyring, 2026-10-07, S5: a slot
    /// derived at less memory or fewer passes than this build's is wrapped
    /// again at this build's on its next unlock, and still opens; a wrong
    /// PIN leaves the file as it was.
    #[test]
    fn a_slot_written_at_cheaper_argon2_parameters_is_raised_when_it_is_unlocked() {
        let path = temp("raise");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([2u8; 32]), &dek).unwrap();
        let cheap = Argon2Params { m_kib: 1024, t: 1, p: 1 };
        plant_pin(&mut k, b"482913", &dek, cheap);
        let mut k = Keyring::load(&path).unwrap().unwrap();
        let before = fs::read(&path).unwrap();
        assert_eq!(k.unwrap_recording(&Secret::pin("482914")).unwrap_err(), KeyringError::WrongSecret);
        assert_eq!(fs::read(&path).unwrap(), before, "a wrong PIN changes nothing");
        assert_eq!(k.unwrap_recording(&Secret::pin("482913")).unwrap().as_bytes(), dek.as_bytes());
        let v: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert_eq!((v["slots"]["pin"]["kdf"]["m_kib"].clone(), v["slots"]["pin"]["kdf"]["t"].clone()), (ARGON2.m_kib.into(), ARGON2.t.into()));
        let k = Keyring::load(&path).unwrap().unwrap();
        assert_eq!(k.unwrap(&Secret::pin("482913")).unwrap().as_bytes(), dek.as_bytes());
        // At this build's parameters already, the slot is left alone.
        let mut k = k;
        let before = fs::read(&path).unwrap();
        k.unwrap_recording(&Secret::pin("482913")).unwrap();
        assert_eq!(fs::read(&path).unwrap(), before);
        let _ = fs::remove_file(&path);
    }

    /// Review of tacky-crypto and tacky-keyring, 2026-10-07, nit 13: two
    /// processes that each found no keyring and each made one -- the second
    /// to save is refused, and the first one's keyring stands.
    #[test]
    fn a_new_keyring_never_replaces_one_written_at_its_path_meanwhile() {
        let path = temp("raced");
        let (ours, theirs) = (Dek::generate(), Dek::generate());
        let mut late = Keyring::new(&path);
        let mut early = Keyring::new(&path);
        early.set_slot(&Secret::key([1u8; 32]), &theirs).unwrap();
        assert_eq!(
            late.set_slot(&Secret::key([2u8; 32]), &ours).unwrap_err(),
            KeyringError::Arg(format!("a keyring exists at {}; delete it first", path.display()))
        );
        let k = Keyring::load(&path).unwrap().unwrap();
        assert_eq!(k.slots(), vec!["device"]);
        assert_eq!(k.unwrap(&Secret::key([1u8; 32])).unwrap().as_bytes(), theirs.as_bytes(), "the first keyring stands");
        // No temporary is left beside it, and later saves replace as before.
        let dir = path.parent().unwrap();
        let stem = path.file_name().unwrap().to_str().unwrap().to_owned();
        let left = fs::read_dir(dir).unwrap().filter_map(|e| e.ok()).filter(|e| e.file_name().to_string_lossy().starts_with(&format!("{stem}.tmp."))).count();
        assert_eq!(left, 0);
        early.set_autolock(60).unwrap();
        assert_eq!(Keyring::load(&path).unwrap().unwrap().autolock(), 60);
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn a_slot_that_opens_to_a_key_of_the_wrong_size_is_a_format_error() {
        let path = temp("wrong-size");
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([3u8; 32]), &Dek::generate()).unwrap();
        // Sealed correctly under the slot's KEK, but 31 bytes.
        let slot = k.file.slots.get_mut(SLOT_DEVICE).unwrap();
        (slot.nonce, slot.wrapped) = seal(&[3u8; 32], &slot_aad(SLOT_DEVICE, slot).unwrap(), &[0u8; 31]).unwrap();
        assert_eq!(
            k.unwrap(&Secret::key([3u8; 32])).unwrap_err(),
            KeyringError::Format("device slot wraps a key of the wrong size".into())
        );
        let _ = fs::remove_file(&path);
    }

    // ---- the no-hard-link publish (audit 2026-10-27 native L3) ----------

    fn refuse_link(_: &Path, _: &Path) -> std::io::Result<()> {
        Err(std::io::Error::from(std::io::ErrorKind::Unsupported))
    }

    fn claim_of(path: &Path) -> PathBuf {
        let mut c = path.as_os_str().to_owned();
        c.push(".claim");
        PathBuf::from(c)
    }

    #[test]
    fn without_hard_links_the_path_never_holds_an_empty_keyring() {
        let path = temp("nolink");
        let tmp = path.with_extension("keys.tmp.nolink");
        fs::write(&tmp, b"{\"whole\": true}").unwrap();
        let _ = fs::remove_file(claim_of(&path));
        // The rename is the last step: at that instant nothing may be at
        // the path, neither the keyring nor an empty stand-in for it. A
        // kill there (the rename failing stands in for it) leaves no file.
        let killed = publish_new_with(&tmp, &path, refuse_link, |_, p| {
            assert!(fs::symlink_metadata(p).is_err(), "something at {} before the rename", p.display());
            Err(std::io::Error::other("killed"))
        });
        assert!(killed.is_err());
        assert!(fs::symlink_metadata(&path).is_err(), "a kill before the rename leaves no keyring file at all");
        assert!(!claim_of(&path).exists(), "the claim is given back on failure");

        publish_new_with(&tmp, &path, refuse_link, |a, b| {
            assert!(fs::symlink_metadata(b).is_err());
            fs::rename(a, b)
        })
        .unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"{\"whole\": true}");
        assert!(!tmp.exists() && !claim_of(&path).exists());
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn without_hard_links_an_existing_keyring_or_a_live_claim_is_refused() {
        let path = temp("nolink-exists");
        let tmp = path.with_extension("keys.tmp.exists");
        let claim = claim_of(&path);
        let _ = fs::remove_file(&claim);
        fs::write(&tmp, b"new").unwrap();
        fs::write(&path, b"old").unwrap();
        let e = publish_new_with(&tmp, &path, refuse_link, |a, b| fs::rename(a, b)).unwrap_err();
        assert_eq!(e.kind(), std::io::ErrorKind::AlreadyExists);
        assert_eq!(fs::read(&path).unwrap(), b"old", "never replaced");
        assert!(!claim.exists());
        fs::remove_file(&path).unwrap();

        // Another creator holds the claim: refused as busy (not as a
        // keyring that is there; final audit L6), its claim left alone.
        fs::write(&claim, b"").unwrap();
        let e = publish_new_with(&tmp, &path, refuse_link, |a, b| fs::rename(a, b)).unwrap_err();
        assert_eq!(e.kind(), std::io::ErrorKind::WouldBlock);
        assert!(claim.exists() && !path.exists());

        // A claim a dead creator left long ago is taken over.
        let old = std::time::SystemTime::now() - CLAIM_STALE - std::time::Duration::from_secs(5);
        fs::OpenOptions::new().write(true).open(&claim).unwrap().set_modified(old).unwrap();
        publish_new_with(&tmp, &path, refuse_link, |a, b| fs::rename(a, b)).unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"new");
        assert!(!claim.exists());
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn without_hard_links_a_claim_from_the_future_is_stale() {
        // The clock set back after a crash (final audit 2026-10-27 L6): a
        // claim dated ahead used never to go stale.
        let path = temp("nolink-future");
        let tmp = path.with_extension("keys.tmp.future");
        let claim = claim_of(&path);
        let _ = fs::remove_file(&path);
        fs::write(&tmp, b"new").unwrap();
        fs::write(&claim, b"").unwrap();
        // A little ahead (a clock stepped back under a live creator; delta
        // audit D4): still that creator's, busy.
        let near = std::time::SystemTime::now() + CLAIM_STALE / 2;
        fs::OpenOptions::new().write(true).open(&claim).unwrap().set_modified(near).unwrap();
        let e = publish_new_with(&tmp, &path, refuse_link, |a, b| fs::rename(a, b)).unwrap_err();
        assert_eq!(e.kind(), std::io::ErrorKind::WouldBlock);
        assert!(claim.exists() && !path.exists());
        let ahead = std::time::SystemTime::now() + std::time::Duration::from_secs(3600);
        fs::OpenOptions::new().write(true).open(&claim).unwrap().set_modified(ahead).unwrap();
        publish_new_with(&tmp, &path, refuse_link, |a, b| fs::rename(a, b)).unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"new");
        assert!(!claim.exists());
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn without_hard_links_a_stale_claim_goes_to_one_creator() {
        // Two creators see the same stale claim: the second, whose takeover
        // finds it gone (the first renamed it away and holds a new one),
        // backs off; the first's keyring is not replaced.
        let path = temp("nolink-race");
        let tmp1 = path.with_extension("keys.tmp.race1");
        let tmp2 = path.with_extension("keys.tmp.race2");
        let claim = claim_of(&path);
        let _ = fs::remove_file(&path);
        fs::write(&tmp1, b"first").unwrap();
        fs::write(&tmp2, b"second").unwrap();
        fs::write(&claim, b"").unwrap();
        let old = std::time::SystemTime::now() - CLAIM_STALE - std::time::Duration::from_secs(5);
        fs::OpenOptions::new().write(true).open(&claim).unwrap().set_modified(old).unwrap();
        // The first creator, at its rename, lets the second run against the
        // claim it now holds (fresh, so not stale).
        let second = std::cell::RefCell::new(None);
        publish_new_with(&tmp1, &path, refuse_link, |a, b| {
            *second.borrow_mut() = Some(publish_new_with(&tmp2, &path, refuse_link, |x, y| fs::rename(x, y)));
            fs::rename(a, b)
        })
        .unwrap();
        assert_eq!(second.into_inner().unwrap().unwrap_err().kind(), std::io::ErrorKind::WouldBlock);
        assert_eq!(fs::read(&path).unwrap(), b"first");
        assert!(!claim.exists());
        let _ = fs::remove_file(&path);
        let _ = fs::remove_file(&tmp2);
    }

    #[test]
    fn a_fresh_keyring_is_written_whole_when_hard_links_work() {
        let path = temp("link");
        let tmp = path.with_extension("keys.tmp.link");
        fs::write(&tmp, b"whole").unwrap();
        publish_new_with(&tmp, &path, |a, b| fs::hard_link(a, b), |_, _| panic!("no rename on the link path")).unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"whole");
        assert!(!tmp.exists());
        let _ = fs::remove_file(&path);
    }
}
