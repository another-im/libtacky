//! LiveKit's frame end-to-end encryption as Element Call uses it.
//!
//! [`frame`] is the format; [`Cryptor`] holds the keys: our own ring, which
//! encrypts what we send under the index the key policy ([`crate::keys`])
//! said to use, and one ring per remote participant, each a fixed number of
//! slots (256 for Element Call) of key material and the AES key derived
//! from it. A frame names its key's index in its last byte; when it does not
//! decrypt under the key at that index, the material is ratcheted forward
//! (up to the ratchet window) and kept once a ratchet decrypts it; after
//! more failures than the tolerance in a row the index counts as invalid (one
//! [`Cryptor::next_event`] says so): its frames are tried under the key as it
//! is, with no more ratchets, until one opens or a new key arrives. The
//! failures may have been somebody else's frames, given to this track for a
//! moment, and the key good all along. Frames the SFU injects carry its
//! trailer and pass in clear when they are one of the known placeholder
//! frames.
//!
//! The [`Cryptor`] is `Send`; the C ABI shares it behind a mutex between the
//! caller's thread and the media engine's ([`crate::transform`]).

pub mod frame;
pub mod nalu;

use std::collections::{HashMap, VecDeque};

use zeroize::Zeroizing;

pub use frame::Codec;

use crate::Error;
use crate::record::{Value, record};

/// SHA-256 of the frames LiveKit's server injects (client-sdk-js
/// `src/e2ee/worker/sifPayload.ts`): a VP8 key frame of 8x8, the SPS, PPS
/// and IDR of an H.264 key frame of 2x2, and an Opus silence frame.
const SIF_HASHES: [&str; 5] = [
    "ef0161653d8b2b23aad46624b420af1d03ce48950e9fc85718028f91b50f9219",
    "f0a0e09647d891d6d50aa898bce7108090375d0d55e50a2bb21147afee558e44",
    "61d9665eed71b6d424ae9539330a3bdd5cb386d4d781c808219a6e36750493a7",
    "faffc26b68a2fc09096fa20f3351e706398b6f838a7500c8063472c2e476e90d",
    "aad8d31fc56b2802ca500e58c2fb9d0b29ad71bb7cb52cd6530251eade188988",
];

fn is_sif_payload(data: &[u8]) -> bool {
    let digest = tacky_crypto::hash::digest(tacky_crypto::hash::Hash::Sha256, data);
    let hex: String = digest.iter().map(|b| format!("{b:02x}")).collect();
    SIF_HASHES.contains(&hex.as_str())
}

/// The cryptor's parameters (client-sdk-js `KeyProviderOptions`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Options {
    /// Slots per ring, 1 to 256 (Element Call: 256; LiveKit's default 16).
    pub keyring_size: usize,
    /// The AES key's size in bits: 128 (Element Call and LiveKit), 192 or 256.
    pub key_size: usize,
    /// How many ratchets a failing frame tries (8).
    pub ratchet_window: u32,
    /// Failures in a row before an index is invalid, its frames tried with
    /// no ratchet (10); negative: never.
    pub failure_tolerance: i32,
    /// The HKDF salt ("LKFrameEncryptionKey").
    pub salt: Vec<u8>,
}

impl Default for Options {
    fn default() -> Self {
        Options {
            keyring_size: 256,
            key_size: 128,
            ratchet_window: 8,
            failure_tolerance: 10,
            salt: frame::SALT.to_vec(),
        }
    }
}

struct KeySet {
    material: Zeroizing<Vec<u8>>,
    /// The AES key derived from the material, set up once for every frame
    /// under it: the key schedule and GHASH key were made per frame,
    /// fifty times a second per track, until 2026-11-22 (N07). Wipes
    /// itself when dropped.
    cipher: tacky_crypto::aes::GcmKey,
}

impl KeySet {
    /// The set for `material` and the AES key derived from it.
    fn new(material: Zeroizing<Vec<u8>>, key: &[u8]) -> Result<Self, Error> {
        Ok(KeySet { material, cipher: tacky_crypto::aes::GcmKey::new(key)? })
    }
}

struct Ring {
    slots: Vec<Option<KeySet>>,
    failures: Vec<u32>,
    current: usize,
}

impl Ring {
    fn new(size: usize) -> Self {
        Ring { slots: (0..size).map(|_| None).collect(), failures: vec![0; size], current: 0 }
    }

    fn slot(&self, index: usize) -> Option<&KeySet> {
        self.slots.get(index).and_then(Option::as_ref)
    }

    fn failures(&self, index: usize) -> u32 {
        self.failures.get(index).copied().unwrap_or(0)
    }

    fn reset(&mut self, index: usize) {
        if let Some(f) = self.failures.get_mut(index) {
            *f = 0;
        }
    }
}

/// What a frame call did when it did not fail.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    /// The frame to send or decode instead.
    Frame(Vec<u8>),
    /// Leave the frame as it was (an empty frame).
    Pass,
}

/// Every key of a call, ours and the other participants'.
pub struct Cryptor {
    options: Options,
    key_bytes: usize,
    local: Ring,
    remote: HashMap<String, Ring>,
    tracks: HashMap<String, String>,
    send_counts: HashMap<u32, u32>,
    sif_trailer: Vec<u8>,
    events: VecDeque<Value>,
}

impl std::fmt::Debug for Cryptor {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Cryptor")
            .field("options", &self.options)
            .field("participants", &self.remote.len())
            .field("tracks", &self.tracks.len())
            .finish_non_exhaustive()
    }
}

impl Cryptor {
    /// An empty cryptor. A ring size outside 1..=256, a key size other than
    /// 128, 192 or 256 bits, or an empty salt is [`Error::Argument`].
    pub fn new(options: Options) -> Result<Self, Error> {
        if !(1..=256).contains(&options.keyring_size)
            || !matches!(options.key_size, 128 | 192 | 256)
            || options.salt.is_empty()
        {
            return Err(Error::Argument);
        }
        Ok(Cryptor {
            key_bytes: options.key_size / 8,
            local: Ring::new(options.keyring_size),
            remote: HashMap::new(),
            tracks: HashMap::new(),
            send_counts: HashMap::new(),
            sif_trailer: Vec::new(),
            events: VecDeque::new(),
            options,
        })
    }

    fn ring(&mut self, participant: Option<&str>) -> Result<&mut Ring, Error> {
        match participant {
            None => Ok(&mut self.local),
            Some("") => Err(Error::Argument),
            Some(p) => {
                let size = self.options.keyring_size;
                Ok(self.remote.entry(p.to_string()).or_insert_with(|| Ring::new(size)))
            }
        }
    }

    fn index(&self, index: u8) -> Result<usize, Error> {
        let i = usize::from(index);
        if i < self.options.keyring_size { Ok(i) } else { Err(Error::Argument) }
    }

    /// Sets the key material (1 to 256 bytes; MatrixRTC sends 32) at
    /// `index` of a participant's ring, `None` for our own. A remote
    /// participant's current index moves to it and its failures are
    /// forgotten; our own current index moves only by [`Cryptor::use_key`],
    /// so a new key can be sent before it is used.
    pub fn set_key(&mut self, participant: Option<&str>, index: u8, material: &[u8]) -> Result<(), Error> {
        let i = self.index(index)?;
        if material.is_empty() || material.len() > 256 {
            return Err(Error::Argument);
        }
        let key = frame::derive_key(material, &self.options.salt, self.key_bytes)?;
        let set = KeySet::new(Zeroizing::new(material.to_vec()), &key)?;
        let local = participant.is_none();
        let ring = self.ring(participant)?;
        if let Some(slot) = ring.slots.get_mut(i) {
            *slot = Some(set);
        }
        ring.reset(i);
        if !local {
            ring.current = i;
        }
        Ok(())
    }

    /// Encrypts what we send from now on under our key at `index`. No key
    /// there is [`Error::State`].
    pub fn use_key(&mut self, index: u8) -> Result<(), Error> {
        let i = self.index(index)?;
        if self.local.slot(i).is_none() {
            return Err(Error::State);
        }
        self.local.current = i;
        Ok(())
    }

    /// The index our frames go out under.
    pub fn current_index(&self) -> u8 {
        u8::try_from(self.local.current).unwrap_or(0)
    }

    /// Ratchets the material at `index` of a participant's ring (`None` for
    /// ours) one step, keeps the result there and returns it: the material
    /// a new joiner can be given in place of the old (utils.ts's `ratchet`).
    /// No key there is [`Error::State`].
    pub fn ratchet(&mut self, participant: Option<&str>, index: u8) -> Result<Zeroizing<Vec<u8>>, Error> {
        let i = self.index(index)?;
        let salt = self.options.salt.clone();
        let key_bytes = self.key_bytes;
        let ring = self.ring(participant)?;
        let set = ring.slot(i).ok_or(Error::State)?;
        let material = frame::ratchet(&set.material, &salt)?;
        let key = frame::derive_key(&material, &salt, key_bytes)?;
        let set = KeySet::new(material.clone(), &key)?;
        if let Some(slot) = ring.slots.get_mut(i) {
            *slot = Some(set);
        }
        ring.reset(i);
        Ok(material)
    }

    /// Forgets a participant's keys and tracks (a leaver's).
    pub fn remove_participant(&mut self, participant: &str) {
        self.remote.remove(participant);
        self.tracks.retain(|_, p| p != participant);
    }

    /// Frames received on `track` are a participant's.
    pub fn bind_track(&mut self, track: &str, participant: &str) -> Result<(), Error> {
        if track.is_empty() || participant.is_empty() {
            return Err(Error::Argument);
        }
        self.tracks.insert(track.to_string(), participant.to_string());
        Ok(())
    }

    /// Forgets a track's participant.
    pub fn unbind_track(&mut self, track: &str) {
        self.tracks.remove(track);
    }

    /// The participant a track is bound to.
    pub fn track_participant(&self, track: &str) -> Option<&str> {
        self.tracks.get(track).map(String::as_str)
    }

    /// The trailer the SFU marks its own frames with (`JoinResponse.
    /// sif_trailer`); empty: none is recognised.
    pub fn set_sif_trailer(&mut self, trailer: &[u8]) {
        self.sif_trailer = trailer.to_vec();
    }

    /// The next thing the cryptor has to say, oldest first: `{type
    /// undecryptable participant P index N}` when an index of P's has just
    /// failed more often than the tolerance (once per crossing), and `{type
    /// decryptable ...}` when a frame opens under it again with no new key.
    pub fn next_event(&mut self) -> Option<Value> {
        self.events.pop_front()
    }

    /// Encrypts one of our frames under our current key. An empty frame
    /// passes; no key yet is [`Error::State`]; the frame's own faults are
    /// [`frame::encrypt`]'s. The send counter of each SSRC starts at a random
    /// value below 0xffff, as LiveKit's does.
    pub fn encrypt(
        &mut self,
        codec: Codec,
        keyframe: bool,
        ssrc: u32,
        rtp_timestamp: u32,
        data: &[u8],
    ) -> Result<Outcome, Error> {
        if data.is_empty() {
            return Ok(Outcome::Pass);
        }
        let index = self.local.current;
        let set = self.local.slot(index).ok_or(Error::State)?;
        let count = match self.send_counts.get(&ssrc) {
            Some(c) => *c,
            None => {
                let mut b = [0u8; 2];
                tacky_crypto::random::fill(&mut b)?;
                u32::from(u16::from_le_bytes(b)) % 0xffff
            }
        };
        let iv = frame::iv(ssrc, rtp_timestamp, count);
        let out = frame::encrypt_with(&set.cipher, u8::try_from(index).unwrap_or(0), codec, keyframe, &iv, data)?;
        self.send_counts.insert(ssrc, count.wrapping_add(1));
        Ok(Outcome::Frame(out))
    }

    /// Decrypts a participant's frame. An empty frame passes; a frame with
    /// the SFU's trailer is a placeholder of the SFU's, returned without the
    /// trailer when it is one of the known ones and [`Error::Encoding`] when
    /// not. A participant or index with no key is [`Error::State`], and so
    /// is a frame that does not open under an index marked invalid; any
    /// other no key decrypts is [`Error::Crypto`].
    pub fn decrypt(&mut self, participant: &str, codec: Codec, keyframe: bool, data: &[u8]) -> Result<Outcome, Error> {
        if data.is_empty() {
            return Ok(Outcome::Pass);
        }
        if !self.sif_trailer.is_empty()
            && let Some(body) = data.strip_suffix(self.sif_trailer.as_slice())
        {
            return if is_sif_payload(body) { Ok(Outcome::Frame(body.to_vec())) } else { Err(Error::Encoding) };
        }
        if participant.is_empty() {
            return Err(Error::Argument);
        }
        let index = usize::from(frame::key_index(data).unwrap_or(0));
        let tolerance = self.options.failure_tolerance;
        let window = self.options.ratchet_window;
        let salt = self.options.salt.clone();
        let key_bytes = self.key_bytes;
        let ring = self.remote.get_mut(participant).ok_or(Error::State)?;
        let invalid = tolerance >= 0 && i64::from(ring.failures(index)) > i64::from(tolerance);
        let Some(set) = ring.slot(index) else {
            self.failed(participant, index);
            return Err(Error::State);
        };
        match frame::decrypt_with(&set.cipher, codec, keyframe, data) {
            Ok(plain) => {
                ring.reset(index);
                if invalid {
                    self.say("decryptable", participant, index);
                }
                return Ok(Outcome::Frame(plain));
            }
            Err(Error::Crypto) if invalid => return Err(Error::State),
            Err(Error::Crypto) => {}
            Err(e) => return Err(e),
        }
        let mut material = Zeroizing::new(set.material.to_vec());
        for _ in 0..window {
            material = frame::ratchet(&material, &salt)?;
            let key = frame::derive_key(&material, &salt, key_bytes)?;
            // A key the cipher refused fails the frame, as its decrypt did.
            let Ok(cipher) = tacky_crypto::aes::GcmKey::new(&key) else { continue };
            if let Ok(plain) = frame::decrypt_with(&cipher, codec, keyframe, data) {
                if let Some(slot) = ring.slots.get_mut(index) {
                    *slot = Some(KeySet { material, cipher });
                }
                ring.current = index;
                ring.reset(index);
                return Ok(Outcome::Frame(plain));
            }
        }
        self.failed(participant, index);
        Err(Error::Crypto)
    }

    /// Decrypts a frame received on a bound track ([`Cryptor::bind_track`]);
    /// an unbound track is [`Error::State`].
    pub fn decrypt_track(&mut self, track: &str, codec: Codec, keyframe: bool, data: &[u8]) -> Result<Outcome, Error> {
        if data.is_empty() {
            return Ok(Outcome::Pass);
        }
        let participant = self.tracks.get(track).cloned().ok_or(Error::State)?;
        self.decrypt(&participant, codec, keyframe, data)
    }

    fn failed(&mut self, participant: &str, index: usize) {
        let tolerance = self.options.failure_tolerance;
        if tolerance < 0 {
            return;
        }
        let Some(ring) = self.remote.get_mut(participant) else { return };
        let Some(f) = ring.failures.get_mut(index) else { return };
        *f = f.saturating_add(1);
        if i64::from(*f) == i64::from(tolerance) + 1 {
            self.say("undecryptable", participant, index);
        }
    }

    fn say(&mut self, what: &'static str, participant: &str, index: usize) {
        self.events.push_back(record(
            what,
            vec![("participant", Value::str(participant)), ("index", Value::Int(index as i64))],
        ));
    }
}

#[cfg(test)]
#[allow(clippy::indexing_slicing)]
mod tests {
    use super::*;

    const VP8_DELTA: &[u8] = b"\x31\x02\x00 a delta frame of some length";

    fn pair() -> (Cryptor, Cryptor) {
        let mut a = Cryptor::new(Options::default()).unwrap();
        let mut b = Cryptor::new(Options::default()).unwrap();
        a.set_key(None, 0, &[1; 32]).unwrap();
        b.set_key(Some("alice"), 0, &[1; 32]).unwrap();
        (a, b)
    }

    fn sealed(o: Outcome) -> Vec<u8> {
        match o {
            Outcome::Frame(f) => f,
            Outcome::Pass => panic!("passed"),
        }
    }

    #[test]
    fn options_are_checked() {
        for o in [
            Options { keyring_size: 0, ..Options::default() },
            Options { keyring_size: 257, ..Options::default() },
            Options { key_size: 64, ..Options::default() },
            Options { salt: vec![], ..Options::default() },
        ] {
            assert_eq!(Cryptor::new(o).err(), Some(Error::Argument));
        }
        let small = Cryptor::new(Options { keyring_size: 4, key_size: 256, ..Options::default() });
        let mut small = small.unwrap();
        assert_eq!(small.set_key(None, 4, &[1; 32]), Err(Error::Argument));
        assert_eq!(small.set_key(None, 3, &[]), Err(Error::Argument));
        assert_eq!(small.set_key(None, 3, &[1; 257]), Err(Error::Argument));
        assert_eq!(small.set_key(Some(""), 3, &[1; 32]), Err(Error::Argument));
        small.set_key(None, 3, &[1; 32]).unwrap();
        assert!(format!("{small:?}").contains("Cryptor"));
    }

    #[test]
    fn frames_round_trip_and_pass() {
        let (mut a, mut b) = pair();
        let enc = sealed(a.encrypt(Codec::Vp8, false, 5, 3000, VP8_DELTA).unwrap());
        assert_eq!(sealed(b.decrypt("alice", Codec::Vp8, false, &enc).unwrap()), VP8_DELTA);
        // The send counter advances per SSRC.
        let enc2 = sealed(a.encrypt(Codec::Vp8, false, 5, 3000, VP8_DELTA).unwrap());
        assert_ne!(enc[enc.len() - 6..enc.len() - 2], enc2[enc2.len() - 6..enc2.len() - 2]);
        assert_eq!(a.encrypt(Codec::Opus, false, 5, 0, &[]), Ok(Outcome::Pass));
        assert_eq!(b.decrypt("alice", Codec::Opus, false, &[]), Ok(Outcome::Pass));
        // Over a bound track.
        assert_eq!(b.decrypt_track("t1", Codec::Vp8, false, &enc), Err(Error::State));
        b.bind_track("t1", "alice").unwrap();
        assert_eq!(b.track_participant("t1"), Some("alice"));
        assert_eq!(sealed(b.decrypt_track("t1", Codec::Vp8, false, &enc).unwrap()), VP8_DELTA);
        assert_eq!(b.decrypt_track("t1", Codec::Vp8, false, &[]), Ok(Outcome::Pass));
        b.unbind_track("t1");
        assert_eq!(b.decrypt_track("t1", Codec::Vp8, false, &enc), Err(Error::State));
        assert_eq!(b.bind_track("", "alice"), Err(Error::Argument));
        assert_eq!(b.bind_track("t", ""), Err(Error::Argument));
        // Unknown participant; empty participant; no key yet to send with.
        assert_eq!(b.decrypt("bob", Codec::Vp8, false, &enc), Err(Error::State));
        assert_eq!(b.decrypt("", Codec::Vp8, false, &enc), Err(Error::Argument));
        assert_eq!(b.encrypt(Codec::Vp8, false, 1, 1, VP8_DELTA), Err(Error::State));
        // A participant that left is forgotten, with its tracks.
        b.bind_track("t2", "alice").unwrap();
        b.remove_participant("alice");
        assert_eq!(b.decrypt("alice", Codec::Vp8, false, &enc), Err(Error::State));
        assert_eq!(b.track_participant("t2"), None);
    }

    #[test]
    fn our_key_changes_only_when_used() {
        let (mut a, mut b) = pair();
        a.set_key(None, 1, &[2; 32]).unwrap();
        assert_eq!(a.current_index(), 0);
        let enc = sealed(a.encrypt(Codec::Opus, false, 1, 1, b"\xfcabc").unwrap());
        assert_eq!(enc.last(), Some(&0));
        assert_eq!(a.use_key(2), Err(Error::State));
        a.use_key(1).unwrap();
        assert_eq!(a.current_index(), 1);
        let enc = sealed(a.encrypt(Codec::Opus, false, 1, 1, b"\xfcabc").unwrap());
        assert_eq!(enc.last(), Some(&1));
        assert_eq!(b.decrypt("alice", Codec::Opus, false, &enc), Err(Error::State));
        b.set_key(Some("alice"), 1, &[2; 32]).unwrap();
        assert_eq!(sealed(b.decrypt("alice", Codec::Opus, false, &enc).unwrap()), b"\xfcabc");
    }

    #[test]
    fn the_ratchet_window_recovers_a_ratcheted_sender() {
        let (mut a, mut b) = pair();
        for _ in 0..3 {
            a.ratchet(None, 0).unwrap();
        }
        let enc = sealed(a.encrypt(Codec::Vp8, false, 9, 1, VP8_DELTA).unwrap());
        assert_eq!(sealed(b.decrypt("alice", Codec::Vp8, false, &enc).unwrap()), VP8_DELTA);
        // The ring kept the ratcheted key: the next frame needs no ratchet,
        // and a fourth ratchet on the sender is one step for the receiver.
        a.ratchet(None, 0).unwrap();
        let enc = sealed(a.encrypt(Codec::Vp8, false, 9, 2, VP8_DELTA).unwrap());
        assert_eq!(sealed(b.decrypt("alice", Codec::Vp8, false, &enc).unwrap()), VP8_DELTA);
        // Beyond the window: nine steps.
        for _ in 0..9 {
            a.ratchet(None, 0).unwrap();
        }
        let enc = sealed(a.encrypt(Codec::Vp8, false, 9, 3, VP8_DELTA).unwrap());
        assert_eq!(b.decrypt("alice", Codec::Vp8, false, &enc), Err(Error::Crypto));
        // A ratchet the receiver asks for itself, and its result shared.
        let m = b.ratchet(Some("alice"), 0).unwrap();
        assert_eq!(m.len(), 32);
        assert_eq!(b.ratchet(Some("alice"), 9), Err(Error::State));
    }

    #[test]
    fn too_many_failures_mark_the_index_invalid() {
        let (mut a, mut b) = pair();
        let mut bad = sealed(a.encrypt(Codec::Vp8, false, 1, 1, VP8_DELTA).unwrap());
        bad[5] ^= 1;
        for _ in 0..11 {
            assert_eq!(b.decrypt("alice", Codec::Vp8, false, &bad), Err(Error::Crypto));
        }
        let ev = b.next_event().unwrap();
        assert_eq!(ev.get("type").and_then(Value::as_str), Some("undecryptable"));
        assert_eq!(ev.get("participant").and_then(Value::as_str), Some("alice"));
        assert_eq!(ev.get("index").and_then(Value::as_int), Some(0));
        assert_eq!(b.next_event(), None);
        // Bad frames go on being dropped, with nothing said and no ratchet
        // tried: one under the next key stays shut.
        assert_eq!(b.decrypt("alice", Codec::Vp8, false, &bad), Err(Error::State));
        let mut next = Cryptor::new(Options::default()).unwrap();
        next.set_key(None, 0, &[1; 32]).unwrap();
        next.ratchet(None, 0).unwrap();
        let ahead = sealed(next.encrypt(Codec::Vp8, false, 1, 2, VP8_DELTA).unwrap());
        assert_eq!(b.decrypt("alice", Codec::Vp8, false, &ahead), Err(Error::State));
        assert_eq!(b.next_event(), None);
        // The key was good all along: its first frame opens, which is told.
        let good = sealed(a.encrypt(Codec::Vp8, false, 1, 2, VP8_DELTA).unwrap());
        assert!(b.decrypt("alice", Codec::Vp8, false, &good).is_ok());
        let ev = b.next_event().unwrap();
        assert_eq!(ev.get("type").and_then(Value::as_str), Some("decryptable"));
        assert_eq!(ev.get("index").and_then(Value::as_int), Some(0));
        assert!(b.decrypt("alice", Codec::Vp8, false, &ahead).is_ok());
        assert_eq!(b.next_event(), None);
        b.set_key(Some("alice"), 0, &[1; 32]).unwrap();
        assert!(b.decrypt("alice", Codec::Vp8, false, &good).is_ok());
        // A frame naming an index with no key counts as a failure too.
        let mut other = good.clone();
        *other.last_mut().unwrap() = 9;
        for _ in 0..11 {
            assert_eq!(b.decrypt("alice", Codec::Vp8, false, &other), Err(Error::State));
        }
        assert_eq!(b.next_event().and_then(|e| e.get("index").and_then(Value::as_int)), Some(9));
        // A frame that does not parse is not a key's failure.
        assert_eq!(b.decrypt("alice", Codec::Vp8, false, &[0x31, 2, 0, 0]), Err(Error::Encoding));
        // With no tolerance, nothing is ever invalid.
        let mut c = Cryptor::new(Options { failure_tolerance: -1, ratchet_window: 0, ..Options::default() }).unwrap();
        c.set_key(Some("alice"), 0, &[1; 32]).unwrap();
        for _ in 0..20 {
            assert_eq!(c.decrypt("alice", Codec::Vp8, false, &bad), Err(Error::Crypto));
        }
        assert_eq!(c.decrypt("alice", Codec::Vp8, false, &other), Err(Error::State));
        assert!(c.decrypt("alice", Codec::Vp8, false, &good).is_ok());
        assert_eq!(c.next_event(), None);
    }

    #[test]
    fn server_injected_frames() {
        let (_, mut b) = pair();
        let silence: Vec<u8> = [&[0xf8, 0xff, 0xfe][..], &[0; 77]].concat();
        let trailer = [0xc0, 0xff, 0xee];
        // Without a trailer set, it is an ordinary frame (that does not decrypt).
        let framed = [&silence[..], &trailer].concat();
        assert!(b.decrypt("alice", Codec::Opus, false, &framed).is_err());
        b.set_sif_trailer(&trailer);
        assert_eq!(b.decrypt("nobody", Codec::Opus, false, &framed), Ok(Outcome::Frame(silence.clone())));
        let mut other = framed.clone();
        other[4] = 1;
        assert_eq!(b.decrypt("alice", Codec::Opus, false, &other), Err(Error::Encoding));
    }
}
