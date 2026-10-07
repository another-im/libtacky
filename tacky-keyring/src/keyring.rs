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
//! The slot name is the AEAD's associated data, so a blob cannot be moved
//! from one slot to another. The file is JSON:
//!
//! ```json
//! {
//!   "version": 1,
//!   "autolock": 900,
//!   "slots": {
//!     "pin": {
//!       "kdf": {"kind": "argon2id", "salt": "<b64 16 bytes>", "m_kib": 65536, "t": 3, "p": 1},
//!       "nonce": "<b64 24 bytes>",
//!       "wrapped": "<b64 48 bytes: 32 of DEK + 16 of tag>"
//!     },
//!     "device": {"kdf": {"kind": "none"}, "nonce": "…", "wrapped": "…"}
//!   }
//! }
//! ```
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
//! silently and leave the store unreachable once the right slot is cleared.
//! Written with the first slot, and by [`Keyring::unwrap_recording`] into a
//! keyring from before it existed, which older builds read as they always
//! did.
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

/// The file format this build writes and the only one it reads.
const VERSION: u32 = 1;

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
    /// The most memory a recorded parameter set may ask for: 1 GiB, sixteen
    /// times [`ARGON2_FULL`].
    pub const MAX_M_KIB: u32 = 1024 * 1024;
    /// The most passes a recorded parameter set may ask for.
    pub const MAX_T: u32 = 32;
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
    /// die of it before the passphrase is even checked. The bounds are far
    /// above anything a client would tune to and far below what a machine
    /// has, and one function serves every reader so none is forgotten.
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
/// A release build with the feature on does not compile (below): the
/// feature must never reach a shipped client.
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
    #[serde(with = "crate::b64")]
    nonce: Vec<u8>,
    #[serde(with = "crate::b64")]
    wrapped: Vec<u8>,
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
        let (nonce, sealed) = seal(dek.as_bytes(), CHECK_AAD, b"")?;
        Ok(Self { nonce, sealed })
    }

    fn matches(&self, dek: &Dek) -> bool {
        open_sealed(dek.as_bytes(), CHECK_AAD, &self.nonce, &self.sealed).is_ok()
    }
}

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
    slots: BTreeMap<String, Slot>,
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
                slots: BTreeMap::new(),
            },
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
        if file.version != VERSION {
            return Err(KeyringError::Format(format!(
                "{} is keyring format v{}, this build reads v{VERSION}",
                path.display(),
                file.version
            )));
        }
        Ok(Some(Self { path, file }))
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

    /// Set the autolock delay and save. Allowed while locked: it is metadata.
    pub fn set_autolock(&mut self, seconds: u32) -> Result<()> {
        self.file.autolock = Some(seconds);
        self.save()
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
        match &self.file.check {
            Some(check) if !check.matches(dek) => {
                return Err(KeyringError::Arg("the key given is not the one this keyring wraps".into()));
            }
            Some(_) => {}
            None if self.file.slots.is_empty() => self.file.check = Some(Check::of(dek)?),
            None => {}
        }
        let (kdf, kek) = derive_new(secret)?;
        let (nonce, wrapped) = seal(&kek, secret.slot().as_bytes(), dek.as_bytes())?;
        self.file.slots.insert(
            secret.slot().to_owned(),
            Slot {
                kdf,
                nonce,
                wrapped,
            },
        );
        self.save()
    }

    /// Remove `slot` and save.
    ///
    /// # Errors
    ///
    /// [`KeyringError::Arg`] if the slot is absent, or if removing it
    /// would leave the DEK wrapped under nothing -- a database nobody can
    /// ever open again is not something a `clear` should be able to make.
    pub fn clear_slot(&mut self, slot: &str) -> Result<()> {
        if !self.file.slots.contains_key(slot) {
            return Err(KeyringError::Arg(format!("no {slot} slot")));
        }
        if self.file.slots.len() == 1 {
            return Err(KeyringError::Arg(format!(
                "the {slot} slot is the only way to unlock this store"
            )));
        }
        self.file.slots.remove(slot);
        self.save()
    }

    /// Unwrap the DEK with `secret`.
    ///
    /// # Errors
    ///
    /// [`KeyringError::WrongSecret`] when the secret does not open its slot;
    /// [`KeyringError::Arg`] when the slot does not exist at all, which
    /// a caller should report differently ("no PIN is set" rather than
    /// "wrong PIN").
    pub fn unwrap(&self, secret: &Secret) -> Result<Dek> {
        let slot = self
            .file
            .slots
            .get(secret.slot())
            .ok_or_else(|| KeyringError::Arg(format!("no {} slot", secret.slot())))?;
        let kek = derive_existing(secret, &slot.kdf)?;
        if slot.nonce.len() != NONCE_LEN {
            return Err(KeyringError::Format(format!("{} slot has a malformed nonce", secret.slot())));
        }
        let plain = open_sealed(&kek, secret.slot().as_bytes(), &slot.nonce, &slot.wrapped)?;
        // Straight from the AEAD's wiping buffer into the DEK's: no bare
        // array on the stack between them (review of tacky-keyring, S3).
        Dek::from_slice(&plain)
            .ok_or_else(|| KeyringError::Format(format!("{} slot wraps a key of the wrong size", secret.slot())))
    }

    /// [`Keyring::unwrap`], and then, in a keyring from before the key check
    /// existed, record which key its slots wrap -- the one just unwrapped,
    /// which is the only moment the key is known to be the right one. The
    /// record is best effort: a keyring that cannot be rewritten still
    /// unlocks.
    ///
    /// # Errors
    ///
    /// As [`Keyring::unwrap`].
    pub fn unwrap_recording(&mut self, secret: &Secret) -> Result<Dek> {
        let dek = self.unwrap(secret)?;
        if self.file.check.is_none() {
            if let Ok(check) = Check::of(&dek) {
                self.file.check = Some(check);
                if self.save().is_err() {
                    self.file.check = None;
                }
            }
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
    fn save(&self) -> Result<()> {
        if self.file.slots.is_empty() {
            return Err(KeyringError::Arg("a keyring with no slots is never written".into()));
        }
        let json = serde_json::to_vec_pretty(&self.file)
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
            fs::rename(&tmp, &self.path)
        })();
        if let Err(e) = written {
            let _ = fs::remove_file(&tmp);
            return Err(io(e));
        }
        sync_parent(&self.path);
        Ok(())
    }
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

/// A fresh KDF description for `secret` and the KEK it yields.
fn derive_new(secret: &Secret) -> Result<(Kdf, Zeroizing<[u8; 32]>)> {
    Ok(match secret {
        Secret::Key(k) => (Kdf::None, k.clone()),
        Secret::Passphrase(s) | Secret::Pin(s) => {
            let salt = fresh_salt();
            let kek = argon2id(s, &salt, ARGON2)?;
            (
                Kdf::Argon2id {
                    salt,
                    params: ARGON2,
                    hw: false,
                },
                kek,
            )
        }
        Secret::PinWithDevice(pin, device) => {
            let salt = fresh_salt();
            let kek = argon2id(&pin_and_device(pin, device), &salt, ARGON2)?;
            (
                Kdf::Argon2id {
                    salt,
                    params: ARGON2,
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
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into(secret, salt, out.as_mut())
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
            let (nonce, wrapped) = seal(&zeros, SLOT_PASSPHRASE.as_bytes(), planted.as_bytes()).unwrap();
            let mut file = k.file.clone();
            file.slots.insert(
                SLOT_PASSPHRASE.to_owned(),
                Slot {
                    kdf: Kdf::Argon2id {
                        salt: fresh_salt(),
                        params,
                        hw: false,
                    },
                    nonce,
                    wrapped,
                },
            );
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
        assert_eq!(at("/version"), 1);
        assert!(at("/autolock").is_null());
        assert_eq!(at("/slots/pin/kdf/kind"), "argon2id");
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

    #[test]
    fn a_keyring_from_before_the_check_records_it_at_its_first_unwrap() {
        let path = temp("late-check");
        let dek = Dek::generate();
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([6u8; 32]), &dek).unwrap();
        let mut k = edited(&path, |v| {
            v.as_object_mut().unwrap().remove("check");
        });
        assert_eq!(k.unwrap_recording(&Secret::key([6u8; 32])).unwrap().as_bytes(), dek.as_bytes());
        let v: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert!(v.pointer("/check/sealed").is_some(), "recorded on disk");
        let mut k = Keyring::load(&path).unwrap().unwrap();
        assert!(matches!(k.set_slot(&Secret::pin("1234"), &Dek::generate()), Err(KeyringError::Arg(_))));
        k.set_slot(&Secret::pin("1234"), &dek).unwrap();
        // A wrong secret records nothing, and changes nothing.
        let mut k = edited(&path, |v| {
            v.as_object_mut().unwrap().remove("check");
        });
        assert_eq!(k.unwrap_recording(&Secret::key([9u8; 32])).unwrap_err(), KeyringError::WrongSecret);
        let v: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert!(v.pointer("/check").is_none());
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn unlock_cost_is_what_the_module_doc_claims() {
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
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([6u8; 32]), &dek).unwrap();
        let mut k = edited(&path, |v| {
            v.as_object_mut().unwrap().remove("check");
        });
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
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([6u8; 32]), &dek).unwrap();
        let mut k = edited(&path, |v| {
            v.as_object_mut().unwrap().remove("check");
        });
        // The directory goes and a plain file takes its name: no write
        // under it can succeed, whoever runs this.
        fs::remove_dir_all(&dir).unwrap();
        fs::write(&dir, b"not a directory").unwrap();
        assert_eq!(k.unwrap_recording(&Secret::key([6u8; 32])).unwrap().as_bytes(), dek.as_bytes());
        assert!(k.file.check.is_none(), "a record that was not saved is not kept");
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
                let fields: &[&str] = if at == "/check" { &["nonce", "sealed"] } else { &["kdf", "nonce", "wrapped"] };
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
        v["version"] = 2.into();
        fs::write(&path, serde_json::to_vec(&v).unwrap()).unwrap();
        let err = Keyring::load(&path).unwrap_err();
        assert_eq!(err, KeyringError::Format(format!("{} is keyring format v2, this build reads v1", path.display())));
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

    #[test]
    fn a_slot_that_opens_to_a_key_of_the_wrong_size_is_a_format_error() {
        let path = temp("wrong-size");
        let mut k = Keyring::new(&path);
        k.set_slot(&Secret::key([3u8; 32]), &Dek::generate()).unwrap();
        // Sealed correctly under the slot's KEK, but 31 bytes.
        let (nonce, wrapped) = seal(&[3u8; 32], SLOT_DEVICE.as_bytes(), &[0u8; 31]).unwrap();
        let slot = k.file.slots.get_mut(SLOT_DEVICE).unwrap();
        slot.nonce = nonce;
        slot.wrapped = wrapped;
        assert_eq!(
            k.unwrap(&Secret::key([3u8; 32])).unwrap_err(),
            KeyringError::Format("device slot wraps a key of the wrong size".into())
        );
        let _ = fs::remove_file(&path);
    }
}
