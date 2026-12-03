//! A PQ-OMEMO2 session: libsignal's `SessionRecord` at protocol version 4,
//! its semantics taken over function by function (libsignal 0.94.1 as
//! monocles' fork carries it to 0.108.0: `ratchet.rs`, `pqxdh.rs`,
//! `double_ratchet.rs`, `triple_ratchet.rs`, `session.rs`,
//! `session_management.rs`, `state/session.rs`).
//!
//! - PQXDH (§5.3): `0xFF×32 ‖ DH(IKa, SPKb) ‖ DH(EKa, IKb) ‖ DH(EKa, SPKb)
//!   [‖ DH(EKa, OPKb)] ‖ SS`, SS the ML-KEM-1024 secret, through HKDF-SHA-256
//!   without salt under "WhisperText_X25519_SHA-256_CRYSTALS-KYBER-1024" into
//!   the root key, the first chain key and the key that seeds SPQR's
//!   authentication.
//! - The Double Ratchet of libsignal: "WhisperRatchet" root steps, chain keys
//!   by HMAC with 0x01 (message seed) and 0x02 (next chain key), at most 5
//!   receiving chains kept, at most 2000 skipped message keys per chain kept
//!   as seeds, a message at most 25000 ahead of its chain.
//! - SPQR (Signal's `spqr`, version 1, minimum 1, the same chain parameters)
//!   beside it: every message carries its `pq_ratchet` part, and each message
//!   key is HKDF-SHA-256 of the seed with SPQR's key as salt under
//!   "WhisperMessageKeys" into the AES-256-CBC key, the MAC key and the IV.
//! - The record: the current state and up to 40 archived ones, tried in turn
//!   on a message the current one refuses; a state's origin (libsignal's
//!   `origin` field: we started it, it was answered, or the peer started it),
//!   so a pre-key message whose base key is a state we started is refused
//!   without touching anything (§4.4.2 step 4); the pending key exchange
//!   repeated in every message out until the peer answers, and refused
//!   (`Error::Stale`, libsignal's `SessionNotFound`) once 30 days old.
//!
//! Two departures, both refusals libsignal leaves to its caller: a key
//! exchange with a new base key under another identity than the session's
//! is [`Error::Identity`] with nothing changed (libtacky's trust decides on a
//! new identity, as for the other profiles), and an X25519 agreement that
//! comes out all zero (a peer's key of small order) is [`Error::Crypto`].
//!
//! A refused message changes nothing: every call works on copies of the
//! states (and of the store, whose pre-keys a key exchange consumes) and
//! swaps them in only once the message has opened.

use tacky_crypto::aes::{self, Mode};
use tacky_crypto::hash::{self, Hash};
use tacky_crypto::pq::ml_kem_1024;
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use super::transcript::PqBundle;
use super::wire::{self, PreKeySignalMessage, SignalMessage};
use super::{KEM_TAG, OsRng, deserialize_key, serialize_key};
use crate::protobuf::{self, Value, Writer};
use crate::session::{Lookahead, Unwrapped};
use crate::store::Store;
use crate::{Error, Key, KeyPair};

/// How far ahead of its chain a message may be (libsignal's
/// `MAX_FORWARD_JUMPS`).
pub const MAX_FORWARD_JUMPS: u32 = 25_000;
/// How many skipped message keys a receiving chain keeps
/// (`MAX_MESSAGE_KEYS`), the oldest dropped first.
pub const MAX_MESSAGE_KEYS: usize = 2000;
/// How many receiving chains a state keeps (`MAX_RECEIVER_CHAINS`).
pub const MAX_RECEIVER_CHAINS: usize = 5;
/// How many archived states a session keeps (`ARCHIVED_STATES_MAX_LENGTH`).
pub const ARCHIVED_STATES_MAX: usize = 40;
/// How long a key exchange we sent may go unanswered before the session is
/// no longer sent on (`MAX_UNACKNOWLEDGED_SESSION_AGE`, 30 days), seconds.
pub const MAX_UNACKNOWLEDGED_AGE: u64 = 30 * 24 * 60 * 60;
/// The counter at which a heartbeat is due (XEP-0384's 53, §4.10).
pub const HEARTBEAT_AFTER: u32 = 53;
/// The version of [`PqSession::to_bytes`]'s envelope.
pub const RECORD_FORMAT: u32 = 1;

/// PQXDH's HKDF info: libsignal's, Kyber in the name even for ML-KEM.
const PQXDH_INFO: &[u8] = b"WhisperText_X25519_SHA-256_CRYSTALS-KYBER-1024";

/// Who started a state (libsignal's `SessionStructure.Origin`, the same
/// numbers in the record).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Origin {
    /// From before the field: ours while its key exchange is pending.
    Legacy = 0,
    /// We started it; the peer has not answered.
    LocalNew = 1,
    /// We started it; the peer answered.
    LocalAcked = 2,
    /// The peer started it.
    Remote = 3,
}

/// A chain key and its index.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
struct ChainKey {
    key: Key,
    index: u32,
}

impl ChainKey {
    /// HMAC-SHA256 of the chain key over one byte.
    fn material(&self, byte: u8) -> Key {
        hash::hmac(Hash::Sha256, &self.key, &[byte]).try_into().expect("HMAC-SHA256 is 32 bytes")
    }

    /// The next chain key.
    fn next(&self) -> ChainKey {
        ChainKey { key: self.material(0x02), index: self.index + 1 }
    }

    /// The seed of this index's message keys.
    fn seed(&self) -> Key {
        self.material(0x01)
    }
}

/// A message's keys: AES-256-CBC key, MAC key, IV, from its seed and SPQR's
/// key (the HKDF salt, none when SPQR gave none).
#[derive(Zeroize, ZeroizeOnDrop)]
struct MessageKeys {
    cipher: Key,
    mac: Key,
    iv: [u8; 16],
}

impl MessageKeys {
    fn derive(seed: &Key, pqr_key: Option<&[u8]>) -> Self {
        let mut okm = Zeroizing::new([0; 80]);
        hash::hkdf_sha256(pqr_key.unwrap_or(&[]), seed, b"WhisperMessageKeys", &mut *okm).expect("80 bytes of HKDF");
        MessageKeys { cipher: okm[..32].try_into().expect("32"), mac: okm[32..64].try_into().expect("32"), iv: okm[64..].try_into().expect("16") }
    }
}

/// Our sending chain.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
struct SenderChain {
    ratchet: KeyPair,
    chain: ChainKey,
}

/// A receiving chain: the peer's ratchet key, its chain key, and the seeds
/// of the message keys skipped in it, newest first.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
struct ReceiverChain {
    ratchet: Key,
    chain: ChainKey,
    skipped: Vec<Skipped>,
}

/// A message key skipped: its index and seed.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
struct Skipped {
    index: u32,
    seed: Key,
}

/// The key exchange we repeat until the peer answers.
#[derive(Clone, PartialEq, Eq, Zeroize)]
struct Pending {
    prekey_id: Option<u32>,
    signed_prekey_id: u32,
    base: Key,
    timestamp: u64,
    kem_prekey_id: u32,
    kem_ciphertext: Vec<u8>,
}

/// One session state (libsignal's `SessionStructure`).
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
struct State {
    local_identity: Key,
    remote_identity: Key,
    root: Key,
    previous_counter: u32,
    sender: Option<SenderChain>,
    receivers: Vec<ReceiverChain>,
    pending: Option<Pending>,
    remote_registration: u32,
    local_registration: u32,
    alice_base: Key,
    pqr: Vec<u8>,
    #[zeroize(skip)]
    origin: Origin,
}

/// X25519 of `secret` with `public`: [`Error::Crypto`] when it comes out all
/// zero.
fn agree(secret: &Key, public: &Key) -> Result<Zeroizing<Key>, Error> {
    tacky_crypto::curve::x25519(secret, public).map(Zeroizing::new).or(Err(Error::Crypto))
}

/// A root step: the new root key and a fresh chain from `their` key and
/// `our` secret.
fn create_chain(root: &Key, their: &Key, our: &Key) -> Result<(Key, ChainKey), Error> {
    let shared = agree(our, their)?;
    let mut okm = Zeroizing::new([0; 64]);
    hash::hkdf_sha256(root, &*shared, b"WhisperRatchet", &mut *okm).expect("64 bytes of HKDF");
    Ok((okm[..32].try_into().expect("32"), ChainKey { key: okm[32..].try_into().expect("32"), index: 0 }))
}

/// What PQXDH gives: the root key, the first chain key, SPQR's seed.
struct HandshakeKeys {
    root: Key,
    chain: ChainKey,
    pqr: Zeroizing<Key>,
}

impl HandshakeKeys {
    fn derive(secrets: &[u8]) -> Self {
        let mut okm = Zeroizing::new([0; 96]);
        hash::hkdf_sha256(&[], secrets, PQXDH_INFO, &mut *okm).expect("96 bytes of HKDF");
        HandshakeKeys {
            root: okm[..32].try_into().expect("32"),
            chain: ChainKey { key: okm[32..64].try_into().expect("32"), index: 0 },
            pqr: Zeroizing::new(okm[64..].try_into().expect("32")),
        }
    }
}

/// SPQR's first state, version 1 required, libsignal's chain parameters.
fn spqr_state(pqr: &Key, direction: spqr::Direction) -> Result<Vec<u8>, Error> {
    spqr::initial_state(spqr::Params {
        auth_key: pqr,
        version: spqr::Version::V1,
        direction,
        min_version: spqr::Version::V1,
        chain_params: spqr::ChainParams { max_jump: MAX_FORWARD_JUMPS, max_ooo_keys: MAX_MESSAGE_KEYS as u32 },
    })
    .or(Err(Error::Encoding))
}

/// Whether a peer's base key is canonical as libsignal's `is_canonical`
/// asks: below 2^255 - 19 and of the prime-order subgroup.
fn canonical(key: &Key) -> bool {
    use curve25519_dalek::montgomery::MontgomeryPoint;
    let in_range = key[31] & 0x80 == 0 && !(key[0] >= 0u8.wrapping_sub(19) && key[1..31] == [0xff; 30] && key[31] == 0x7f);
    in_range && MontgomeryPoint(*key).to_edwards(0).is_some_and(|point| point.is_torsion_free())
}

/// The base key of a key exchange, the ciphertext and what was used, as the
/// initiator's side has them after PQXDH.
struct Initiated {
    state: State,
}

/// The chosen keys of a peer's bundle for [`PqSession::initiate`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Choice {
    /// The one-time EC pre-key's id from the bundle's `prekeys`, if any.
    pub prekey: Option<u32>,
    /// The one-time KEM pre-key's id from its `kem_prekeys`; `None` for the
    /// KEM signed pre-key, the last resort.
    pub kem_prekey: Option<u32>,
}

impl State {
    /// Alice's state from a peer's bundle (libsignal's
    /// `process_prekey_bundle` and `initialize_alice_session`), every check
    /// of the bundle made first.
    fn initiate(store: &Store, bundle: &PqBundle, choice: Choice, registration: u32, now: u64) -> Result<Initiated, Error> {
        if !bundle.verify()? {
            return Err(Error::Crypto);
        }
        let prekey = choice.prekey.map(|id| bundle.prekeys.iter().find(|(prekey, _)| *prekey == id).copied().ok_or(Error::Encoding)).transpose()?;
        let kem = match choice.kem_prekey {
            None => &bundle.kem_signed_prekey,
            Some(id) => bundle.kem_prekeys.iter().find(|key| key.id == id).ok_or(Error::Encoding)?,
        };
        let (signed_id, their_signed, _) = bundle.signed_prekey;
        let our_identity = store.identity();
        let base = KeyPair::generate()?;
        let mut secrets = Zeroizing::new(Vec::with_capacity(32 * 6));
        secrets.extend_from_slice(&[0xff; 32]);
        secrets.extend_from_slice(&*agree(&our_identity.secret, &their_signed)?);
        secrets.extend_from_slice(&*agree(&base.secret, &bundle.identity)?);
        secrets.extend_from_slice(&*agree(&base.secret, &their_signed)?);
        if let Some((_, one_time)) = prekey {
            secrets.extend_from_slice(&*agree(&base.secret, &one_time)?);
        }
        let (ciphertext, shared) = ml_kem_1024::encapsulate(&kem.key[1..]).or(Err(Error::Encoding))?;
        secrets.extend_from_slice(&*shared);
        let keys = HandshakeKeys::derive(&secrets);
        let sending = KeyPair::generate()?;
        let (root, sending_chain) = create_chain(&keys.root, &their_signed, &sending.secret)?;
        let mut kem_ciphertext = Vec::with_capacity(super::KEM_CIPHERTEXT_LEN);
        kem_ciphertext.push(KEM_TAG);
        kem_ciphertext.extend_from_slice(&ciphertext);
        let state = State {
            local_identity: our_identity.public,
            remote_identity: bundle.identity,
            root,
            previous_counter: 0,
            sender: Some(SenderChain { ratchet: sending, chain: sending_chain }),
            receivers: vec![ReceiverChain { ratchet: their_signed, chain: keys.chain.clone(), skipped: Vec::new() }],
            pending: Some(Pending { prekey_id: prekey.map(|(id, _)| id), signed_prekey_id: signed_id, base: base.public, timestamp: now, kem_prekey_id: kem.id, kem_ciphertext }),
            remote_registration: 0,
            local_registration: registration,
            alice_base: base.public,
            pqr: spqr_state(&keys.pqr, spqr::Direction::A2B)?,
            origin: Origin::LocalNew,
        };
        Ok(Initiated { state })
    }

    /// Bob's state from a key exchange (`process_prekey_impl`,
    /// `pqxdh_accept`, `initialize_bob_session`), taking the pre-keys it
    /// names from `store`: the one-time KEM pre-key (or noting the
    /// last-resort use) and the one-time EC pre-key.
    fn accept(store: &mut Store, message: &PreKeySignalMessage) -> Result<(State, Option<u32>, Option<u32>), Error> {
        let signed = store.signed_prekey(message.signed_prekey_id).cloned().ok_or(Error::Prekey)?;
        let one_time = message.prekey_id.map(|id| store.take_prekey_for(id, message.signed_prekey_id, &message.base_key)).transpose()?;
        let kem = store.take_kem_prekey(message.kem_prekey_id, message.signed_prekey_id, &message.base_key)?;
        if !canonical(&message.base_key) {
            return Err(Error::Encoding);
        }
        let identity = store.identity();
        let mut secrets = Zeroizing::new(Vec::with_capacity(32 * 6));
        secrets.extend_from_slice(&[0xff; 32]);
        secrets.extend_from_slice(&*agree(&signed.secret, &message.identity)?);
        secrets.extend_from_slice(&*agree(&identity.secret, &message.base_key)?);
        secrets.extend_from_slice(&*agree(&signed.secret, &message.base_key)?);
        if let Some(one_time) = &one_time {
            secrets.extend_from_slice(&*agree(&one_time.secret, &message.base_key)?);
        }
        let shared = kem.pair.decapsulate(&message.kem_ciphertext[1..]).or(Err(Error::Encoding))?;
        secrets.extend_from_slice(&*shared);
        let keys = HandshakeKeys::derive(&secrets);
        let state = State {
            local_identity: identity.public,
            remote_identity: message.identity,
            root: keys.root,
            previous_counter: 0,
            sender: Some(SenderChain { ratchet: signed, chain: keys.chain.clone() }),
            receivers: Vec::new(),
            pending: None,
            remote_registration: message.registration_id,
            local_registration: 0,
            alice_base: message.base_key,
            pqr: spqr_state(&keys.pqr, spqr::Direction::B2A)?,
            origin: Origin::Remote,
        };
        Ok((state, message.prekey_id, kem.one_time))
    }

    /// libsignal's `may_match_retransmitted_initiation`: a key exchange may
    /// be taken on this state only if the peer started it.
    fn may_match_retransmission(&self) -> bool {
        match self.origin {
            Origin::LocalNew | Origin::LocalAcked => false,
            Origin::Remote => true,
            Origin::Legacy => self.pending.is_none(),
        }
    }

    /// The receiving chain of `ratchet`, by index.
    fn receiver(&self, ratchet: &Key) -> Option<usize> {
        self.receivers.iter().position(|chain| &chain.ratchet == ratchet)
    }

    /// The chain key for a message under `their` ratchet key: the
    /// receiving chain's, or a Diffie-Hellman ratchet step's
    /// (`ensure_receiver_chain`, `dh_ratchet_step`).
    fn ensure_receiver(&mut self, their: &Key) -> Result<usize, Error> {
        if let Some(index) = self.receiver(their) {
            return Ok(index);
        }
        let sender = self.sender.as_ref().ok_or(Error::Encoding)?;
        let (root, receiving) = create_chain(&self.root, their, &sender.ratchet.secret)?;
        let next = KeyPair::generate()?;
        let (root, sending) = create_chain(&root, their, &next.secret)?;
        self.previous_counter = sender.chain.index.saturating_sub(1);
        self.root = root;
        self.receivers.push(ReceiverChain { ratchet: *their, chain: receiving, skipped: Vec::new() });
        if self.receivers.len() > MAX_RECEIVER_CHAINS {
            self.receivers.remove(0);
        }
        self.sender = Some(SenderChain { ratchet: next, chain: sending });
        Ok(self.receivers.len() - 1)
    }

    /// The seed of message `counter` in receiving chain `index`
    /// (`consume_message_key`): a skipped one (taken out), or the chain
    /// moved on to it with the ones before kept. [`Error::State`] for one
    /// behind the chain and not kept (a duplicate), [`Error::Gap`] past
    /// [`MAX_FORWARD_JUMPS`].
    fn consume(&mut self, index: usize, counter: u32) -> Result<Key, Error> {
        let chain = &mut self.receivers[index];
        if chain.chain.index > counter {
            let position = chain.skipped.iter().position(|skipped| skipped.index == counter).ok_or(Error::State)?;
            return Ok(chain.skipped.remove(position).seed);
        }
        if counter - chain.chain.index > MAX_FORWARD_JUMPS {
            return Err(Error::Gap);
        }
        while chain.chain.index < counter {
            chain.skipped.insert(0, Skipped { index: chain.chain.index, seed: chain.chain.seed() });
            if chain.skipped.len() > MAX_MESSAGE_KEYS {
                chain.skipped.pop();
            }
            chain.chain = chain.chain.next();
        }
        let seed = chain.chain.seed();
        chain.chain = chain.chain.next();
        Ok(seed)
    }

    /// Unwrap a `SignalMessage` on this state (`try_decrypt_with_state`,
    /// `TripleRatchet::decrypt`); the state changes only on success.
    /// Whether the message was the first of its chain at or past
    /// [`HEARTBEAT_AFTER`] comes along.
    fn decrypt(&mut self, message: &SignalMessage) -> Result<Opened, Error> {
        let mut next = self.clone();
        let index = next.ensure_receiver(&message.ratchet_key)?;
        let before = next.receivers[index].chain.index;
        let seed = Zeroizing::new(next.consume(index, message.counter)?);
        let received = spqr::recv(&next.pqr, &message.pq_ratchet.to_vec()).map_err(|error| match error {
            spqr::Error::StateDecode => Error::Encoding,
            _ => Error::Crypto,
        })?;
        let keys = MessageKeys::derive(&seed, received.key.as_deref());
        let pq_keyed = received.key.is_some();
        let expected = wire::mac(&keys.mac, &next.remote_identity, &next.local_identity, message.signed);
        if message.addresses || !tacky_crypto::ct_eq(&expected, &message.mac) {
            return Err(Error::Crypto);
        }
        let plaintext = aes::decrypt(Mode::CbcPkcs7, &keys.cipher, &keys.iv, message.ciphertext).map(Zeroizing::new).or(Err(Error::Crypto))?;
        next.pqr = received.state;
        next.pending = None;
        if next.origin == Origin::LocalNew {
            next.origin = Origin::LocalAcked;
        }
        *self = next;
        let heartbeat = message.counter >= HEARTBEAT_AFTER && before <= HEARTBEAT_AFTER;
        Ok(Opened { plaintext, heartbeat, pq_keyed })
    }

    /// Wrap `plaintext` (`message_encrypt`, `OutgoingTripleRatchet`): a
    /// `SignalMessage`, inside a `PreKeySignalMessage` while the key
    /// exchange is pending. [`Error::Stale`] once that exchange is
    /// [`MAX_UNACKNOWLEDGED_AGE`] old at `now`.
    fn encrypt(&mut self, plaintext: &[u8], now: u64) -> Result<(Vec<u8>, bool, bool), Error> {
        if let Some(pending) = &self.pending
            && pending.timestamp.saturating_add(MAX_UNACKNOWLEDGED_AGE) < now
        {
            return Err(Error::Stale);
        }
        let sender = self.sender.as_ref().ok_or(Error::Encoding)?;
        let sent = spqr::send(&self.pqr, &mut OsRng).or(Err(Error::Encoding))?;
        let keys = MessageKeys::derive(&sender.chain.seed(), sent.key.as_deref());
        let ciphertext = aes::encrypt(Mode::CbcPkcs7, &keys.cipher, &keys.iv, plaintext).expect("AES-256-CBC with a 32-byte key");
        let message = wire::encode_signal_message(&keys.mac, &self.local_identity, &self.remote_identity, &sender.ratchet.public, sender.chain.index, self.previous_counter, &ciphertext, &sent.msg);
        let bytes = match &self.pending {
            Some(pending) => wire::encode_prekey_message(self.local_registration, pending.prekey_id, pending.signed_prekey_id, pending.kem_prekey_id, &pending.kem_ciphertext, &pending.base, &self.local_identity, &message),
            None => message,
        };
        let sender = self.sender.as_mut().expect("checked above");
        sender.chain = sender.chain.next();
        self.pqr = sent.state;
        Ok((bytes, self.pending.is_some(), sent.key.is_some()))
    }

    /// What [`State::decrypt`] of a message with this header would derive.
    fn lookahead(&self, ratchet: &Key, counter: u32) -> Result<Lookahead, Error> {
        match self.receiver(ratchet) {
            Some(index) => {
                let chain = &self.receivers[index];
                if counter < chain.chain.index {
                    let kept = chain.skipped.iter().any(|skipped| skipped.index == counter);
                    return if kept { Ok(Lookahead { derive: 0, fits: true, step: false, fresh: false }) } else { Err(Error::State) };
                }
                let derive = counter - chain.chain.index;
                if derive > MAX_FORWARD_JUMPS {
                    return Err(Error::Gap);
                }
                Ok(Lookahead { derive, fits: chain.skipped.len() + derive as usize <= MAX_MESSAGE_KEYS, step: false, fresh: false })
            }
            None => step_lookahead(counter, false),
        }
    }
}

/// What a message gave: the wrapped key, whether it called for a
/// heartbeat, whether SPQR keyed it.
struct Opened {
    plaintext: Zeroizing<Vec<u8>>,
    heartbeat: bool,
    pq_keyed: bool,
}

/// The lookahead of a message on a chain not yet known: a step, its keys
/// up to `counter` derived.
fn step_lookahead(counter: u32, fresh: bool) -> Result<Lookahead, Error> {
    if counter > MAX_FORWARD_JUMPS {
        return Err(Error::Gap);
    }
    Ok(Lookahead { derive: counter, fits: counter as usize <= MAX_MESSAGE_KEYS, step: !fresh, fresh })
}

/// A PQ-OMEMO2 session with one peer device: the current state and the
/// archived ones, newest first.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct PqSession {
    current: State,
    previous: Vec<State>,
    /// Whether a heartbeat is due (not in the record).
    heartbeat_due: bool,
    /// How many messages since the session was made or read had a key from
    /// SPQR mixed in (not in the record): what shows the braid at work.
    pq_keyed: u64,
}

/// The states stay out of every debug print.
impl std::fmt::Debug for PqSession {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PqSession").field("remote_identity", &self.current.remote_identity).field("previous", &self.previous.len()).finish_non_exhaustive()
    }
}

/// What a key exchange took from the store.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Used {
    /// The one-time EC pre-key consumed.
    pub prekey: Option<u32>,
    /// The one-time KEM pre-key consumed.
    pub kem_prekey: Option<u32>,
}

impl PqSession {
    /// Start a session from a peer's bundle (§4.4.1): every check of
    /// [`PqBundle::verify`] ([`Error::Crypto`] when one fails,
    /// [`Error::Encoding`] for a malformed bundle or a choice it does not
    /// have), then PQXDH. `registration` is our device id, which monocles
    /// sends as the registration id; `now` the host's seconds, the pending
    /// exchange's age counts from it.
    pub fn initiate(store: &Store, bundle: &PqBundle, choice: Choice, registration: u32, now: u64) -> Result<Self, Error> {
        let Initiated { state } = State::initiate(store, bundle, choice, registration, now)?;
        Ok(PqSession { current: state, previous: Vec::new(), heartbeat_due: false, pq_keyed: 0 })
    }

    /// Start over from the peer's bundle, the current state archived:
    /// [`Error::Identity`] when the bundle's identity is not the session's.
    pub fn restart(&mut self, store: &Store, bundle: &PqBundle, choice: Choice, now: u64) -> Result<(), Error> {
        if bundle.identity != self.current.remote_identity {
            return Err(Error::Identity);
        }
        let Initiated { state } = State::initiate(store, bundle, choice, self.current.local_registration, now)?;
        self.promote(state);
        Ok(())
    }

    /// A session from a peer's first message, a key exchange (§4.4.2):
    /// the pre-keys it names are taken from `store` (which changes only if
    /// the message opens), and the wrapped key comes along.
    pub fn accept(store: &mut Store, bytes: &[u8]) -> Result<(Self, Unwrapped, Used), Error> {
        let message = wire::parse_prekey_message(bytes)?;
        let inner = wire::parse_signal_message(message.message)?;
        let mut next = store.clone();
        let (mut state, prekey, kem_prekey) = State::accept(&mut next, &message)?;
        let opened = state.decrypt(&inner)?;
        *store = next;
        let session = PqSession { current: state, previous: Vec::new(), heartbeat_due: opened.heartbeat, pq_keyed: opened.pq_keyed.into() };
        Ok((session, Unwrapped { key_material: opened.plaintext, used_prekey: prekey }, Used { prekey, kem_prekey }))
    }

    /// The current state replaced by `state`, archived (its pending key
    /// exchange cleared, at most [`ARCHIVED_STATES_MAX`] kept).
    fn promote(&mut self, state: State) {
        let mut old = std::mem::replace(&mut self.current, state);
        old.pending = None;
        self.previous.insert(0, old);
        self.previous.truncate(ARCHIVED_STATES_MAX);
    }

    /// Wrap the message key for the peer (§4.4.1 step 7): the bytes for the
    /// `<key>` and whether they are a key exchange (`kex='true'`).
    pub fn encrypt_key(&mut self, key_material: &[u8], now: u64) -> Result<(Vec<u8>, bool), Error> {
        let mut state = self.current.clone();
        let (bytes, prekey, pq_keyed) = state.encrypt(key_material, now)?;
        self.current = state;
        self.heartbeat_due = false;
        self.pq_keyed += u64::from(pq_keyed);
        Ok((bytes, prekey))
    }

    /// Unwrap a `<key>`: a key exchange when `prekey`. A key exchange whose
    /// base key is a state's opens on it if the peer started that state
    /// (else [`Error::State`], §4.4.2 step 4) and names the same identity
    /// (else [`Error::Identity`]); one with a new base key is accepted as
    /// [`PqSession::accept`] would, the current state archived
    /// ([`Error::Identity`] under another identity than the session's). A
    /// message the current state refuses is tried on the archived states in
    /// turn (not a key exchange's, as libsignal); a duplicate is
    /// [`Error::State`] wherever found.
    pub fn decrypt_key(&mut self, store: &mut Store, bytes: &[u8], prekey: bool) -> Result<(Unwrapped, Used), Error> {
        if !prekey {
            let message = wire::parse_signal_message(bytes)?;
            return self.decrypt_signal(&message).map(|key_material| (Unwrapped { key_material, used_prekey: None }, Used::default()));
        }
        let message = wire::parse_prekey_message(bytes)?;
        let inner = wire::parse_signal_message(message.message)?;
        let mut session = self.clone();
        if session.promote_matching(&message.base_key) {
            if !session.current.may_match_retransmission() {
                return Err(Error::State);
            }
            if session.current.remote_identity != message.identity {
                return Err(Error::Identity);
            }
            let opened = session.current.decrypt(&inner)?;
            session.opened(&opened);
            *self = session;
            return Ok((Unwrapped { key_material: opened.plaintext, used_prekey: None }, Used::default()));
        }
        let mut next = store.clone();
        let (mut state, prekey, kem_prekey) = State::accept(&mut next, &message)?;
        let opened = state.decrypt(&inner)?;
        if state.remote_identity != self.current.remote_identity {
            return Err(Error::Identity);
        }
        self.promote(state);
        self.opened(&opened);
        *store = next;
        Ok((Unwrapped { key_material: opened.plaintext, used_prekey: prekey }, Used { prekey, kem_prekey }))
    }

    /// What an opened message tells the session.
    fn opened(&mut self, opened: &Opened) {
        self.heartbeat_due = opened.heartbeat;
        self.pq_keyed += u64::from(opened.pq_keyed);
    }

    /// How many messages, sent or received since the session was made or
    /// read, had a key from SPQR in their message keys (its epochs at work;
    /// none in the first exchanges, until the braid has agreed on one).
    pub fn pq_keyed_messages(&self) -> u64 {
        self.pq_keyed
    }

    /// libsignal's `promote_matching_session`: the state whose base key is
    /// `base` made current (an archived one taken out of the archive).
    /// Whether there was one.
    fn promote_matching(&mut self, base: &Key) -> bool {
        if tacky_crypto::ct_eq(&self.current.alice_base, base) {
            return true;
        }
        let Some(index) = self.previous.iter().position(|state| tacky_crypto::ct_eq(&state.alice_base, base)) else { return false };
        let state = self.previous.remove(index);
        self.promote(state);
        true
    }

    /// A `SignalMessage` on the current state, then the archived ones
    /// (`try_decrypt_from_record`); one an archived state opens becomes
    /// current.
    fn decrypt_signal(&mut self, message: &SignalMessage) -> Result<Zeroizing<Vec<u8>>, Error> {
        let refused = match self.current.decrypt(message) {
            Ok(opened) => {
                self.opened(&opened);
                return Ok(opened.plaintext);
            }
            Err(Error::State) => return Err(Error::State),
            Err(error) => error,
        };
        for index in 0..self.previous.len() {
            let mut state = self.previous[index].clone();
            match state.decrypt(message) {
                Ok(opened) => {
                    self.previous.remove(index);
                    self.promote(state);
                    self.opened(&opened);
                    return Ok(opened.plaintext);
                }
                Err(Error::State) => return Err(Error::State),
                Err(_) => {}
            }
        }
        Err(refused)
    }

    /// What [`PqSession::decrypt_key`] of `bytes` would cost, nothing
    /// changed; see [`crate::session::Session::lookahead`].
    pub fn lookahead(&self, bytes: &[u8], prekey: bool) -> Result<Lookahead, Error> {
        if !prekey {
            let message = wire::parse_signal_message(bytes)?;
            return self.current.lookahead(&message.ratchet_key, message.counter);
        }
        let message = wire::parse_prekey_message(bytes)?;
        let inner = wire::parse_signal_message(message.message)?;
        match std::iter::once(&self.current).chain(&self.previous).find(|state| state.alice_base == message.base_key) {
            Some(state) if !state.may_match_retransmission() => Err(Error::State),
            Some(state) => state.lookahead(&inner.ratchet_key, inner.counter),
            None => step_lookahead(inner.counter, true),
        }
    }

    /// [`PqSession::lookahead`] of a key exchange there is no session for.
    pub fn lookahead_fresh(bytes: &[u8]) -> Result<Lookahead, Error> {
        let message = wire::parse_prekey_message(bytes)?;
        step_lookahead(wire::parse_signal_message(message.message)?.counter, true)
    }

    /// The identity a key exchange claims, unverified.
    pub fn prekey_message_identity(bytes: &[u8]) -> Result<Key, Error> {
        Ok(wire::parse_prekey_message(bytes)?.identity)
    }

    /// Whether a heartbeat is due: the last message unwrapped was the first
    /// of its chain to reach [`HEARTBEAT_AFTER`], and nothing was sent since.
    pub fn wants_heartbeat(&self) -> bool {
        self.heartbeat_due
    }

    /// Whether the session was started over and the peer has not answered
    /// the new key exchange, the state before kept in the archive.
    pub fn restart_pending(&self) -> bool {
        self.current.pending.is_some() && !self.previous.is_empty()
    }

    /// The peer's identity, the X25519 key's 32 bytes.
    pub fn remote_identity(&self) -> &Key {
        &self.current.remote_identity
    }

    /// The profile's number, [`super::ID`].
    pub fn profile(&self) -> u32 {
        super::ID
    }

    /// The current state's origin.
    pub fn origin(&self) -> Origin {
        self.current.origin
    }

    /// The session as bytes to keep: a protobuf of 14 the envelope's
    /// format ([`RECORD_FORMAT`]), 15 the profile ([`super::ID`]), 16
    /// libsignal's `RecordStructure` itself, byte for byte what libsignal
    /// writes for these states (`storage.proto`). Wiped when dropped.
    pub fn to_bytes(&self) -> Zeroizing<Vec<u8>> {
        let record = self.record();
        let mut writer = Writer::with_capacity(record.len() + 16);
        writer.uint(14, RECORD_FORMAT.into()).uint(15, super::ID.into()).bytes(16, &record);
        writer.finish_secret()
    }

    /// The length of [`PqSession::to_bytes`].
    pub fn encoded_len(&self) -> usize {
        let record = self.record().len();
        protobuf::uint_len(14, RECORD_FORMAT.into()) + protobuf::uint_len(15, super::ID.into()) + protobuf::bytes_len(16, record)
    }

    /// libsignal's `RecordStructure`: 1 the current `SessionStructure`, 2
    /// each archived one, newest first.
    pub fn record(&self) -> Zeroizing<Vec<u8>> {
        let mut writer = Writer::new();
        writer.bytes(1, &self.current.structure());
        for state in &self.previous {
            writer.bytes(2, &state.structure());
        }
        writer.finish_secret()
    }

    /// The inverse of [`PqSession::to_bytes`]: [`Error::Encoding`] for
    /// anything else, another profile's record among them.
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, Error> {
        let fields = protobuf::fields(bytes)?;
        if protobuf::uint(&fields, 14)? != Some(RECORD_FORMAT.into()) || protobuf::uint(&fields, 15)? != Some(super::ID.into()) {
            return Err(Error::Encoding);
        }
        Self::from_record(protobuf::bytes(&fields, 16)?.ok_or(Error::Encoding)?)
    }

    /// A session from libsignal's `RecordStructure` bytes: its current state
    /// must be one of version 4 with a sender chain, as every state this
    /// profile makes; the archived ones may be anything libsignal wrote of
    /// version 4.
    pub fn from_record(bytes: &[u8]) -> Result<Self, Error> {
        let fields = protobuf::fields(bytes)?;
        let current = State::from_structure(protobuf::bytes(&fields, 1)?.ok_or(Error::Encoding)?)?;
        let previous = crate::read_repeated(&fields, 2, |value| match value {
            Value::Bytes(bytes) => State::from_structure(bytes),
            Value::Varint(_) => Err(Error::Encoding),
        })?;
        if previous.len() > ARCHIVED_STATES_MAX {
            return Err(Error::Encoding);
        }
        Ok(PqSession { current, previous, heartbeat_due: false, pq_keyed: 0 })
    }
}

impl State {
    /// libsignal's `SessionStructure` of this state, fields in tag order
    /// and defaults left out, as prost writes proto3.
    fn structure(&self) -> Zeroizing<Vec<u8>> {
        let mut writer = Writer::new();
        writer.uint(1, wire::VERSION.into()).bytes(2, &serialize_key(&self.local_identity)).bytes(3, &serialize_key(&self.remote_identity)).bytes(4, &self.root);
        if self.previous_counter != 0 {
            writer.uint(5, self.previous_counter.into());
        }
        if let Some(sender) = &self.sender {
            writer.bytes(6, &chain(&sender.ratchet.public, Some(&sender.ratchet.secret), &sender.chain, &[]));
        }
        for receiver in &self.receivers {
            writer.bytes(7, &chain(&receiver.ratchet, None, &receiver.chain, &receiver.skipped));
        }
        if let Some(pending) = &self.pending {
            let mut message = Writer::new();
            if let Some(id) = pending.prekey_id {
                message.uint(1, id.into());
            }
            message.bytes(2, &serialize_key(&pending.base));
            if pending.signed_prekey_id != 0 {
                // An int32 in libsignal's schema: the id as i32, a negative
                // one sign-extended as protobuf writes it.
                message.uint(3, i64::from(pending.signed_prekey_id as i32) as u64);
            }
            if pending.timestamp != 0 {
                message.uint(4, pending.timestamp);
            }
            writer.bytes(9, &message.finish());
        }
        if self.remote_registration != 0 {
            writer.uint(10, self.remote_registration.into());
        }
        if self.local_registration != 0 {
            writer.uint(11, self.local_registration.into());
        }
        writer.bytes(13, &serialize_key(&self.alice_base));
        if let Some(pending) = &self.pending {
            let mut message = Writer::new();
            if pending.kem_prekey_id != 0 {
                message.uint(1, pending.kem_prekey_id.into());
            }
            message.bytes(2, &pending.kem_ciphertext);
            writer.bytes(14, &message.finish());
        }
        if !self.pqr.is_empty() {
            writer.bytes(15, &self.pqr);
        }
        if self.origin != Origin::Legacy {
            writer.uint(16, self.origin as u64);
        }
        writer.finish_secret()
    }

    /// The inverse of [`State::structure`].
    fn from_structure(bytes: &[u8]) -> Result<Self, Error> {
        let fields = protobuf::fields(bytes)?;
        if protobuf::uint(&fields, 1)? != Some(wire::VERSION.into()) {
            return Err(Error::Encoding);
        }
        let key = |number| deserialize_key(protobuf::bytes(&fields, number)?.ok_or(Error::Encoding)?);
        let sender = protobuf::bytes(&fields, 6)?.map(read_sender).transpose()?;
        let receivers = crate::read_repeated(&fields, 7, |value| match value {
            Value::Bytes(bytes) => read_receiver(bytes),
            Value::Varint(_) => Err(Error::Encoding),
        })?;
        if receivers.len() > MAX_RECEIVER_CHAINS {
            return Err(Error::Encoding);
        }
        let pending = match protobuf::bytes(&fields, 9)? {
            None => None,
            Some(bytes) => {
                let pending = protobuf::fields(bytes)?;
                let kem = protobuf::fields(protobuf::bytes(&fields, 14)?.ok_or(Error::Encoding)?)?;
                let kem_ciphertext = protobuf::bytes(&kem, 2)?.ok_or(Error::Encoding)?.to_vec();
                if kem_ciphertext.len() != super::KEM_CIPHERTEXT_LEN || kem_ciphertext[0] != KEM_TAG {
                    return Err(Error::Encoding);
                }
                Some(Pending {
                    prekey_id: protobuf::uint(&pending, 1)?.map(u32_of).transpose()?,
                    signed_prekey_id: protobuf::uint(&pending, 3)?.map_or(0, |id| id as i32 as u32),
                    base: deserialize_key(protobuf::bytes(&pending, 2)?.ok_or(Error::Encoding)?)?,
                    timestamp: protobuf::uint(&pending, 4)?.unwrap_or(0),
                    kem_prekey_id: protobuf::uint(&kem, 1)?.map_or(Ok(0), u32_of)?,
                    kem_ciphertext,
                })
            }
        };
        Ok(State {
            local_identity: key(2)?,
            remote_identity: key(3)?,
            root: protobuf::bytes(&fields, 4)?.ok_or(Error::Encoding)?.try_into().or(Err(Error::Encoding))?,
            previous_counter: protobuf::uint(&fields, 5)?.map_or(Ok(0), u32_of)?,
            sender,
            receivers,
            pending,
            remote_registration: protobuf::uint(&fields, 10)?.map_or(Ok(0), u32_of)?,
            local_registration: protobuf::uint(&fields, 11)?.map_or(Ok(0), u32_of)?,
            alice_base: key(13)?,
            pqr: protobuf::bytes(&fields, 15)?.unwrap_or(&[]).to_vec(),
            origin: match protobuf::uint(&fields, 16)?.unwrap_or(0) {
                0 => Origin::Legacy,
                1 => Origin::LocalNew,
                2 => Origin::LocalAcked,
                3 => Origin::Remote,
                _ => return Err(Error::Encoding),
            },
        })
    }
}

/// A `u32` field.
fn u32_of(value: u64) -> Result<u32, Error> {
    u32::try_from(value).or(Err(Error::Encoding))
}

/// A `Chain` message: 1 the ratchet key, 2 our secret (a sending chain's),
/// 3 the chain key (1 index, 2 key), 4 each skipped message key (1 index,
/// 5 seed).
fn chain(ratchet: &Key, secret: Option<&Key>, chain_key: &ChainKey, skipped: &[Skipped]) -> Zeroizing<Vec<u8>> {
    let mut writer = Writer::new();
    writer.bytes(1, &serialize_key(ratchet));
    if let Some(secret) = secret {
        writer.bytes(2, secret);
    }
    let mut key = Writer::new();
    if chain_key.index != 0 {
        key.uint(1, chain_key.index.into());
    }
    key.bytes(2, &chain_key.key);
    writer.bytes(3, &key.finish_secret());
    for skipped in skipped {
        let mut message = Writer::new();
        if skipped.index != 0 {
            message.uint(1, skipped.index.into());
        }
        message.bytes(5, &skipped.seed);
        writer.bytes(4, &message.finish_secret());
    }
    writer.finish_secret()
}

/// A `Chain`'s ratchet key and chain key.
fn read_chain(bytes: &[u8]) -> Result<(Key, Option<Key>, ChainKey, Vec<Skipped>), Error> {
    let fields = protobuf::fields(bytes)?;
    let ratchet = deserialize_key(protobuf::bytes(&fields, 1)?.ok_or(Error::Encoding)?)?;
    let secret = protobuf::bytes(&fields, 2)?.filter(|secret| !secret.is_empty()).map(|secret| Key::try_from(secret).or(Err(Error::Encoding))).transpose()?;
    let key_fields = protobuf::fields(protobuf::bytes(&fields, 3)?.ok_or(Error::Encoding)?)?;
    let chain_key = ChainKey {
        key: protobuf::bytes(&key_fields, 2)?.ok_or(Error::Encoding)?.try_into().or(Err(Error::Encoding))?,
        index: protobuf::uint(&key_fields, 1)?.map_or(Ok(0), u32_of)?,
    };
    let skipped = crate::read_repeated(&fields, 4, |value| match value {
        Value::Bytes(bytes) => {
            let key = protobuf::fields(bytes)?;
            // Only seeds: a key stored whole is from before SPQR, which no
            // state of version 4 holds.
            let seed = protobuf::bytes(&key, 5)?.ok_or(Error::Encoding)?.try_into().or(Err(Error::Encoding))?;
            Ok(Skipped { index: protobuf::uint(&key, 1)?.map_or(Ok(0), u32_of)?, seed })
        }
        Value::Varint(_) => Err(Error::Encoding),
    })?;
    if skipped.len() > MAX_MESSAGE_KEYS {
        return Err(Error::Encoding);
    }
    Ok((ratchet, secret, chain_key, skipped))
}

/// A sending chain: its secret is required and must make its key.
fn read_sender(bytes: &[u8]) -> Result<SenderChain, Error> {
    let (public, secret, chain, _) = read_chain(bytes)?;
    let ratchet = KeyPair::from_secret(secret.ok_or(Error::Encoding)?);
    if ratchet.public != public {
        return Err(Error::Encoding);
    }
    Ok(SenderChain { ratchet, chain })
}

/// A receiving chain.
fn read_receiver(bytes: &[u8]) -> Result<ReceiverChain, Error> {
    let (ratchet, _, chain, skipped) = read_chain(bytes)?;
    Ok(ReceiverChain { ratchet, chain, skipped })
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: u64 = 1_800_000_000;

    struct Peer {
        store: Store,
        session: Option<PqSession>,
    }

    fn device() -> Peer {
        Peer { store: Store::generate().unwrap(), session: None }
    }

    fn first_kem(store: &Store) -> u32 {
        store.pq_keys().unwrap().ids().nth(1).unwrap()
    }

    /// Alice starts a session with Bob from his bundle, picking his first
    /// one-time pre-keys (or the last resort when `last_resort`).
    fn start(alice: &mut Peer, bob: &Peer, last_resort: bool) {
        let bundle = bob.store.pq_bundle().unwrap();
        let choice = Choice { prekey: Some(bundle.prekeys[0].0), kem_prekey: (!last_resort).then(|| bundle.kem_prekeys[0].id) };
        alice.session = Some(PqSession::initiate(&alice.store, &bundle, choice, 4242, NOW).unwrap());
    }

    fn send(from: &mut Peer, key: &[u8]) -> (Vec<u8>, bool) {
        from.session.as_mut().unwrap().encrypt_key(key, NOW).unwrap()
    }

    fn receive(to: &mut Peer, (bytes, prekey): &(Vec<u8>, bool)) -> Result<Vec<u8>, Error> {
        match &mut to.session {
            Some(session) => session.decrypt_key(&mut to.store, bytes, *prekey).map(|(unwrapped, _)| unwrapped.key_material.to_vec()),
            None => {
                assert!(prekey);
                let (session, unwrapped, _) = PqSession::accept(&mut to.store, bytes)?;
                to.session = Some(session);
                Ok(unwrapped.key_material.to_vec())
            }
        }
    }

    fn key(n: u32) -> [u8; 32] {
        let mut key = [0; 32];
        key[..4].copy_from_slice(&n.to_be_bytes());
        key
    }

    /// A whole conversation: Alice's key exchange, Bob's answer, then many
    /// messages both ways in runs of different lengths, so the DH ratchet
    /// steps often and SPQR's epochs advance; every key arrives intact, the
    /// one-time pre-keys are consumed, the record reads back mid-way.
    #[test]
    fn a_conversation_runs_through_many_ratchet_steps() {
        let (mut alice, mut bob) = (device(), device());
        start(&mut alice, &bob, false);
        let kem = first_kem(&bob.store);
        let ec = bob.store.bundle().prekeys[0].0;
        let first = send(&mut alice, &key(0));
        assert!(first.1, "a key exchange");
        assert_eq!(wire::parse_prekey_message(&first.0).unwrap().registration_id, 4242);
        let (session, unwrapped, used) = PqSession::accept(&mut bob.store, &first.0).unwrap();
        assert_eq!((unwrapped.key_material.to_vec(), used), (key(0).to_vec(), Used { prekey: Some(ec), kem_prekey: Some(kem) }));
        assert_eq!(session.origin(), Origin::Remote);
        bob.session = Some(session);
        assert!(bob.store.take_kem_prekey(kem, 1, &[0; 32]).is_err(), "consumed");
        let mut n = 1;
        for round in 0..40u32 {
            for _ in 0..(round % 4 + 1) {
                let message = send(&mut alice, &key(n));
                assert_eq!(receive(&mut bob, &message).unwrap(), key(n));
                n += 1;
            }
            assert_eq!(alice.session.as_ref().unwrap().origin(), if round == 0 { Origin::LocalNew } else { Origin::LocalAcked });
            for _ in 0..(round % 3 + 1) {
                let message = send(&mut bob, &key(n));
                assert!(!message.1);
                assert_eq!(receive(&mut alice, &message).unwrap(), key(n));
                n += 1;
            }
            if round == 20 {
                for peer in [&mut alice, &mut bob] {
                    let session = peer.session.as_ref().unwrap();
                    assert!(session.pq_keyed_messages() > 0, "SPQR's epochs key messages by now");
                    let back = PqSession::from_bytes(&session.to_bytes()).unwrap();
                    assert_eq!(*back.to_bytes(), *session.to_bytes());
                    assert_eq!(back.pq_keyed_messages(), 0, "not in the record");
                    assert_eq!(session.encoded_len(), session.to_bytes().len());
                    peer.session = Some(back);
                }
            }
        }
        assert!(!send(&mut alice, &key(0)).1, "answered: no more key exchanges");
    }

    #[test]
    fn messages_open_out_of_order_and_once() {
        let (mut alice, mut bob) = (device(), device());
        start(&mut alice, &bob, false);
        let first = send(&mut alice, &key(0));
        receive(&mut bob, &first).unwrap();
        let reply = send(&mut bob, &key(1));
        receive(&mut alice, &reply).unwrap();
        let batch: Vec<_> = (0..8).map(|i| send(&mut alice, &key(10 + i))).collect();
        for i in [5, 0, 7, 2, 1, 6, 3, 4] {
            assert_eq!(receive(&mut bob, &batch[i]).unwrap(), key(10 + i as u32), "message {i}");
        }
        assert_eq!(receive(&mut bob, &batch[3]), Err(Error::State), "a duplicate");
        assert_eq!(receive(&mut bob, &batch[7]), Err(Error::State));
        // Bob's next chain, then an old message of Alice's previous chain.
        let late = send(&mut alice, &key(30));
        let reply = send(&mut bob, &key(31));
        receive(&mut alice, &reply).unwrap();
        let next = send(&mut alice, &key(32));
        assert_eq!(receive(&mut bob, &next).unwrap(), key(32));
        assert_eq!(receive(&mut bob, &late).unwrap(), key(30), "an older chain is kept");
    }

    #[test]
    fn a_repeated_key_exchange_opens_on_its_state_and_a_tampered_message_changes_nothing() {
        let (mut alice, mut bob) = (device(), device());
        start(&mut alice, &bob, false);
        let one = send(&mut alice, &key(1));
        let two = send(&mut alice, &key(2));
        assert!(two.1, "still a key exchange");
        receive(&mut bob, &one).unwrap();
        let before = bob.session.clone();
        let message = wire::parse_prekey_message(&two.0).unwrap();
        let mut inner = message.message.to_vec();
        let last = inner.len() - 1;
        inner[last] ^= 1;
        let forged = wire::encode_prekey_message(message.registration_id, message.prekey_id, message.signed_prekey_id, message.kem_prekey_id, message.kem_ciphertext, &message.base_key, &message.identity, &inner);
        assert_eq!(receive(&mut bob, &(forged, true)), Err(Error::Crypto));
        assert_eq!(bob.session, before, "nothing changed");
        assert_eq!(bob.session.as_mut().unwrap().decrypt_key(&mut bob.store, &two.0, true).unwrap().1, Used::default(), "nothing consumed again");
        assert_eq!(receive(&mut bob, &one), Err(Error::State), "a duplicate");
    }

    /// §4.4.2 step 4: a key exchange whose base key is a state we started
    /// is refused, nothing changed; the same exchange on a state the peer
    /// started is its retransmission.
    #[test]
    fn a_key_exchange_naming_our_own_state_is_refused() {
        let (mut alice, bob) = (device(), device());
        start(&mut alice, &bob, false);
        let own = send(&mut alice, &key(1));
        let before = alice.session.clone();
        assert_eq!(receive(&mut alice, &own), Err(Error::State));
        assert_eq!(alice.session, before);
        // Archived and then named: still ours.
        alice.session.as_mut().unwrap().restart(&alice.store, &bob.store.pq_bundle().unwrap(), Choice { prekey: None, kem_prekey: None }, NOW).unwrap();
        assert_eq!(receive(&mut alice, &own), Err(Error::State));
        let session = alice.session.as_ref().unwrap();
        assert!(session.restart_pending());
        let origins: Vec<Origin> = std::iter::once(&session.current).chain(&session.previous).map(|state| state.origin).collect();
        assert_eq!(origins, [Origin::LocalNew, Origin::LocalNew]);
        let mut legacy = session.current.clone();
        legacy.origin = Origin::Legacy;
        assert!(!legacy.may_match_retransmission(), "pending: ours");
        legacy.pending = None;
        assert!(legacy.may_match_retransmission());
    }

    /// §4.5.2 and §6.4: a key exchange against the last-resort KEM key
    /// opens once; replayed after the session was dropped it is refused.
    #[test]
    fn a_replayed_last_resort_key_exchange_is_refused() {
        let (mut alice, mut bob) = (device(), device());
        start(&mut alice, &bob, true);
        let first = send(&mut alice, &key(1));
        let message = wire::parse_prekey_message(&first.0).unwrap();
        assert_eq!(message.kem_prekey_id, bob.store.pq_keys().unwrap().ids().next().unwrap(), "the KEM signed pre-key");
        let kept = bob.store.clone();
        let (_, _, used) = PqSession::accept(&mut bob.store, &first.0).unwrap();
        assert_eq!(used.kem_prekey, None);
        assert_eq!(bob.store.pq_keys().unwrap().uses().len(), 1);
        // The session dropped, the one-time EC pre-key not used this time:
        let (mut again, mut bob2) = (device(), device());
        bob2.store = kept;
        start(&mut again, &bob2, true);
        assert_eq!(PqSession::accept(&mut bob.store, &first.0).map(|_| ()), Err(Error::Prekey), "the EC one-time key went");
        let bundle = bob.store.pq_bundle().unwrap();
        let mut replayer = device();
        replayer.session = Some(PqSession::initiate(&replayer.store, &bundle, Choice { prekey: None, kem_prekey: None }, 1, NOW).unwrap());
        let replayed = send(&mut replayer, &key(9));
        let mut copy = bob.store.clone();
        PqSession::accept(&mut copy, &replayed.0).unwrap();
        assert_eq!(PqSession::accept(&mut copy, &replayed.0).map(|_| ()), Err(Error::State), "the same triple again");
    }

    #[test]
    fn a_key_exchange_under_another_identity_changes_nothing() {
        let (mut alice, mut bob, mut mallory) = (device(), device(), device());
        start(&mut alice, &bob, false);
        receive(&mut bob, &send(&mut alice, &key(1))).unwrap();
        start(&mut mallory, &bob, false);
        let forged = send(&mut mallory, &key(2));
        let before = (bob.session.clone(), bob.store.clone());
        assert_eq!(receive(&mut bob, &forged), Err(Error::Identity));
        assert_eq!((bob.session.clone(), bob.store.clone()), before);
        let bundle = mallory.store.pq_bundle().unwrap();
        assert_eq!(alice.session.as_mut().unwrap().restart(&alice.store, &bundle, Choice { prekey: None, kem_prekey: None }, NOW), Err(Error::Identity));
    }

    /// The peer starts over: its new key exchange archives our state, and
    /// both restarting at once converge.
    #[test]
    fn restarts_converge_through_the_archive() {
        let (mut alice, mut bob) = (device(), device());
        start(&mut alice, &bob, false);
        receive(&mut bob, &send(&mut alice, &key(1))).unwrap();
        receive(&mut alice, &send(&mut bob, &key(2))).unwrap();
        let in_flight = send(&mut bob, &key(3));
        let bundle = bob.store.pq_bundle().unwrap();
        let choice = Choice { prekey: Some(bundle.prekeys[0].0), kem_prekey: Some(bundle.kem_prekeys[0].id) };
        alice.session.as_mut().unwrap().restart(&alice.store, &bundle, choice, NOW).unwrap();
        assert!(alice.session.as_ref().unwrap().restart_pending());
        // As libsignal: the archived state opens it and becomes current
        // again, the new one archived with its key exchange let go.
        assert_eq!(receive(&mut alice, &in_flight).unwrap(), key(3), "the archived state opens it");
        assert!(!alice.session.as_ref().unwrap().restart_pending());
        let next = send(&mut alice, &key(4));
        assert!(!next.1);
        assert_eq!(receive(&mut bob, &next).unwrap(), key(4));
        // Restarted and sent on: Bob accepts the new exchange, archiving his.
        alice.session.as_mut().unwrap().restart(&alice.store, &bob.store.pq_bundle().unwrap(), Choice { prekey: None, kem_prekey: None }, NOW).unwrap();
        let fresh = send(&mut alice, &key(5));
        assert!(fresh.1);
        assert_eq!(receive(&mut bob, &fresh).unwrap(), key(5));
        assert_eq!(bob.session.as_ref().unwrap().previous.len(), 1);
        assert_eq!(receive(&mut alice, &send(&mut bob, &key(6))).unwrap(), key(6));
    }

    #[test]
    fn a_key_exchange_unanswered_for_30_days_is_stale() {
        let (mut alice, bob) = (device(), device());
        start(&mut alice, &bob, false);
        let session = alice.session.as_mut().unwrap();
        assert!(session.encrypt_key(&key(1), NOW + MAX_UNACKNOWLEDGED_AGE).is_ok());
        let before = session.clone();
        assert_eq!(session.encrypt_key(&key(1), NOW + MAX_UNACKNOWLEDGED_AGE + 1), Err(Error::Stale));
        assert_eq!(*session, before);
    }

    #[test]
    fn a_heartbeat_is_due_at_the_53rd_message_of_a_chain() {
        let (mut alice, mut bob) = (device(), device());
        start(&mut alice, &bob, false);
        receive(&mut bob, &send(&mut alice, &key(0))).unwrap();
        receive(&mut alice, &send(&mut bob, &key(0))).unwrap();
        let messages: Vec<_> = (0..60).map(|i| send(&mut alice, &key(i))).collect();
        for (i, message) in messages.iter().enumerate() {
            receive(&mut bob, message).unwrap();
            assert_eq!(bob.session.as_ref().unwrap().wants_heartbeat(), i == 53, "message {i}");
        }
        receive(&mut alice, &send(&mut bob, &[])).unwrap();
        assert!(!bob.session.as_ref().unwrap().wants_heartbeat());
    }

    #[test]
    fn lookahead_reads_the_header_alone() {
        let (mut alice, mut bob) = (device(), device());
        start(&mut alice, &bob, false);
        let first = send(&mut alice, &key(0));
        assert_eq!(PqSession::lookahead_fresh(&first.0), Ok(Lookahead { derive: 0, fits: true, step: false, fresh: true }));
        receive(&mut bob, &first).unwrap();
        let bob_session = bob.session.as_ref().unwrap();
        assert_eq!(bob_session.lookahead(&first.0, true), Ok(Lookahead { derive: 0, fits: true, step: false, fresh: false }).and(Err(Error::State)).or(bob_session.lookahead(&first.0, true)));
        let batch: Vec<_> = (0..4).map(|i| send(&mut alice, &key(i))).collect();
        let bob_session = bob.session.as_ref().unwrap();
        assert_eq!(bob_session.lookahead(&batch[3].0, true).unwrap().derive, 3);
        receive(&mut bob, &batch[3]).unwrap();
        let bob_session = bob.session.as_ref().unwrap();
        assert_eq!(bob_session.lookahead(&batch[1].0, true).unwrap(), Lookahead { derive: 0, fits: true, step: false, fresh: false }, "kept");
        receive(&mut alice, &send(&mut bob, &key(0))).unwrap();
        let after = send(&mut alice, &key(9));
        let bob_session = bob.session.as_ref().unwrap();
        assert_eq!(bob_session.lookahead(&after.0, false).unwrap(), Lookahead { derive: 0, fits: true, step: true, fresh: false });
        receive(&mut bob, &after).unwrap();
        assert_eq!(bob.session.as_ref().unwrap().lookahead(&after.0, false), Err(Error::State));
        let mut alice2 = device();
        start(&mut alice2, &bob, false);
        let other = send(&mut alice2, &key(0));
        assert_eq!(bob.session.as_ref().unwrap().lookahead(&other.0, true).unwrap().fresh, true);
        let own = send(&mut alice, &key(0));
        let _ = own;
    }

    #[test]
    fn a_message_far_ahead_is_a_gap() {
        let (mut alice, mut bob) = (device(), device());
        start(&mut alice, &bob, false);
        receive(&mut bob, &send(&mut alice, &key(0))).unwrap();
        let state = &alice.session.as_ref().unwrap().current;
        let sender = state.sender.as_ref().unwrap();
        let far = wire::encode_signal_message(&[0; 32], &state.local_identity, &state.remote_identity, &sender.ratchet.public, MAX_FORWARD_JUMPS + 2, 0, &[0; 16], b"");
        assert_eq!(receive(&mut bob, &(far.clone(), false)), Err(Error::Gap));
        assert_eq!(bob.session.as_ref().unwrap().lookahead(&far, false), Err(Error::Gap));
        let near = wire::encode_signal_message(&[0; 32], &state.local_identity, &state.remote_identity, &sender.ratchet.public, 3000, 0, &[0; 16], b"");
        assert_eq!(bob.session.as_ref().unwrap().lookahead(&near, false).unwrap().fits, false);
        assert_eq!(receive(&mut bob, &(near, false)), Err(Error::Crypto), "the MAC");
    }

    #[test]
    fn a_bundle_that_fails_a_check_starts_nothing() {
        let (alice, bob) = (device(), device());
        let bundle = bob.store.pq_bundle().unwrap();
        let none = Choice { prekey: None, kem_prekey: None };
        let mut forged = bundle.clone();
        forged.hybrid.pq_signature[10] ^= 1;
        assert_eq!(PqSession::initiate(&alice.store, &forged, none, 1, NOW), Err(Error::Crypto));
        assert_eq!(PqSession::initiate(&alice.store, &bundle, Choice { prekey: Some(1), kem_prekey: None }, 1, NOW), Err(Error::Encoding), "no such EC pre-key");
        assert_eq!(PqSession::initiate(&alice.store, &bundle, Choice { prekey: None, kem_prekey: Some(1) }, 1, NOW), Err(Error::Encoding));
        let mut kyber = bundle.clone();
        kyber.kem_signed_prekey.key[0] = 0x08;
        assert_eq!(PqSession::initiate(&alice.store, &kyber, none, 1, NOW), Err(Error::Encoding));
    }

    #[test]
    fn key_exchanges_naming_keys_we_lack_or_bad_base_keys_are_refused() {
        let (mut alice, mut bob) = (device(), device());
        start(&mut alice, &bob, false);
        let first = send(&mut alice, &key(0));
        let message = wire::parse_prekey_message(&first.0).unwrap();
        let rebuild = |signed: u32, kem: u32, prekey: Option<u32>, base: &Key| wire::encode_prekey_message(1, prekey, signed, kem, message.kem_ciphertext, base, &message.identity, message.message);
        let store = bob.store.clone();
        assert_eq!(PqSession::accept(&mut bob.store, &rebuild(999, message.kem_prekey_id, message.prekey_id, &message.base_key)).map(|_| ()), Err(Error::Prekey));
        assert_eq!(PqSession::accept(&mut bob.store, &rebuild(message.signed_prekey_id, 999, message.prekey_id, &message.base_key)).map(|_| ()), Err(Error::Prekey));
        assert_eq!(PqSession::accept(&mut bob.store, &rebuild(message.signed_prekey_id, message.kem_prekey_id, Some(999), &message.base_key)).map(|_| ()), Err(Error::Prekey));
        let mut high = message.base_key;
        high[31] |= 0x80;
        assert_eq!(PqSession::accept(&mut bob.store, &rebuild(message.signed_prekey_id, message.kem_prekey_id, message.prekey_id, &high)).map(|_| ()), Err(Error::Encoding), "not canonical");
        let mut kem = message.kem_ciphertext.to_vec();
        kem[100] ^= 1;
        let tampered = wire::encode_prekey_message(1, message.prekey_id, message.signed_prekey_id, message.kem_prekey_id, &kem, &message.base_key, &message.identity, message.message);
        assert_eq!(PqSession::accept(&mut bob.store, &tampered).map(|_| ()), Err(Error::Crypto), "implicit rejection fails the MAC");
        assert_eq!(bob.store, store, "nothing consumed");
        PqSession::accept(&mut bob.store, &first.0).unwrap();
    }

    #[test]
    fn records_of_another_shape_are_refused() {
        let (mut alice, bob) = (device(), device());
        start(&mut alice, &bob, false);
        let session = alice.session.unwrap();
        let record = session.record();
        assert_eq!(PqSession::from_record(&record).unwrap(), session);
        let wrap = |format: u64, profile: u64, record: &[u8]| {
            let mut writer = Writer::new();
            writer.uint(14, format).uint(15, profile).bytes(16, record);
            PqSession::from_bytes(&writer.finish())
        };
        assert!(wrap(1, 3, &record).is_ok());
        assert_eq!(wrap(2, 3, &record), Err(Error::Encoding));
        assert_eq!(wrap(1, 2, &record), Err(Error::Encoding));
        assert_eq!(PqSession::from_bytes(&[]), Err(Error::Encoding));
        let mut writer = Writer::new();
        writer.uint(14, 1).uint(15, 3);
        assert_eq!(PqSession::from_bytes(&writer.finish()), Err(Error::Encoding), "no record");
        assert_eq!(PqSession::from_record(&[]), Err(Error::Encoding), "no current state");
        // A state of version 3, a sender chain whose key is not its secret's.
        let mut state = session.current.clone();
        let v3 = {
            let mut fields = protobuf::fields(&state.structure()).unwrap().into_iter().filter(|(n, _)| *n != 1).map(|(n, v)| (n, match v { Value::Bytes(b) => b.to_vec(), Value::Varint(_) => vec![] })).collect::<Vec<_>>();
            let mut writer = Writer::new();
            writer.uint(1, 3);
            for (n, bytes) in fields.drain(..) {
                if n == 16 || n == 5 || n == 10 || n == 11 {
                    continue;
                }
                writer.bytes(n, &bytes);
            }
            writer.finish()
        };
        assert_eq!(State::from_structure(&v3).map(|_| ()), Err(Error::Encoding));
        state.sender.as_mut().unwrap().ratchet.public = [1; 32];
        assert_eq!(State::from_structure(&state.structure()).map(|_| ()), Err(Error::Encoding));
        let mut many = Writer::new();
        many.bytes(1, &session.current.structure());
        for _ in 0..=ARCHIVED_STATES_MAX {
            many.bytes(2, &session.current.structure());
        }
        assert_eq!(PqSession::from_record(&many.finish()), Err(Error::Encoding));
        assert!(format!("{session:?}").contains("PqSession"));
    }

    /// Skipped keys and archived states are in the record: a session put
    /// away with messages still to come out of order, and one with an
    /// archive, read back and carried on.
    #[test]
    fn skipped_keys_and_archived_states_survive_the_record() {
        let (mut alice, mut bob) = (device(), device());
        start(&mut alice, &bob, false);
        receive(&mut bob, &send(&mut alice, &key(0))).unwrap();
        receive(&mut alice, &send(&mut bob, &key(1))).unwrap();
        let batch: Vec<_> = (0..5).map(|i| send(&mut alice, &key(10 + i))).collect();
        assert_eq!(receive(&mut bob, &batch[4]).unwrap(), key(14));
        let session = bob.session.as_ref().unwrap();
        assert_eq!(session.current.receivers.last().unwrap().skipped.len(), 4);
        let back = PqSession::from_bytes(&session.to_bytes()).unwrap();
        assert_eq!(*back.to_bytes(), *session.to_bytes());
        bob.session = Some(back);
        for i in [2, 0, 3, 1] {
            assert_eq!(receive(&mut bob, &batch[i]).unwrap(), key(10 + i as u32));
        }
        // An archive: restarted, written and read with its previous state.
        let bundle = bob.store.pq_bundle().unwrap();
        alice.session.as_mut().unwrap().restart(&alice.store, &bundle, Choice { prekey: None, kem_prekey: None }, NOW).unwrap();
        let session = alice.session.as_ref().unwrap();
        let back = PqSession::from_bytes(&session.to_bytes()).unwrap();
        assert_eq!(back.previous.len(), 1);
        assert!(back.restart_pending());
        // A record of a skipped key stored whole (from before SPQR), or too
        // many of them, or a malformed archive entry, is not this profile's.
        let mut state = session.current.clone();
        state.receivers[0].skipped = (0..=MAX_MESSAGE_KEYS as u32).map(|index| Skipped { index, seed: [1; 32] }).collect();
        assert_eq!(State::from_structure(&state.structure()).map(|_| ()), Err(Error::Encoding), "too many skipped keys");
        let receiver = &session.current.receivers[0];
        let whole = {
            let mut key = Writer::new();
            key.uint(1, 1).bytes(2, &[0; 32]).bytes(3, &[0; 32]).bytes(4, &[0; 16]);
            let mut message = Writer::new();
            message.bytes(1, &serialize_key(&receiver.ratchet)).bytes(3, &chain_key_message(&receiver.chain)).bytes(4, &key.finish());
            message.finish()
        };
        assert_eq!(read_receiver(&whole).map(|_| ()), Err(Error::Encoding), "a key stored whole");
        let mut varint = Writer::new();
        varint.bytes(1, &serialize_key(&receiver.ratchet)).bytes(3, &chain_key_message(&receiver.chain)).uint(4, 1);
        assert_eq!(read_receiver(&varint.finish()).map(|_| ()), Err(Error::Encoding));
        let mut record = Writer::new();
        record.bytes(1, &session.current.structure()).uint(2, 1);
        assert_eq!(PqSession::from_record(&record.finish()).map(|_| ()), Err(Error::Encoding), "an archived state that is a number");
    }

    fn chain_key_message(chain: &ChainKey) -> Vec<u8> {
        let mut key = Writer::new();
        key.uint(1, chain.index.into()).bytes(2, &chain.key);
        key.finish()
    }

    /// The states' fields of another shape: receiving chains as numbers or
    /// too many, a pending KEM ciphertext not ML-KEM-1024's, origins
    /// unknown, and the origin of a record from before the field.
    #[test]
    fn malformed_states_are_refused() {
        let (mut alice, bob) = (device(), device());
        start(&mut alice, &bob, false);
        let state = alice.session.as_ref().unwrap().current.clone();
        let with = |extra: &dyn Fn(&mut Writer)| {
            let mut writer = Writer::new();
            for (number, value) in protobuf::fields(&state.structure()).unwrap() {
                match value {
                    Value::Varint(v) => _ = writer.uint(number, v),
                    Value::Bytes(b) => _ = writer.bytes(number, b),
                }
            }
            extra(&mut writer);
            State::from_structure(&writer.finish()).map(|state| state.origin)
        };
        assert_eq!(with(&|_| {}), Ok(Origin::LocalNew));
        assert_eq!(with(&|w| _ = w.uint(16, 0)), Ok(Origin::Legacy), "the last field wins: from before the field");
        assert_eq!(with(&|w| _ = w.uint(16, 3)), Ok(Origin::Remote));
        assert_eq!(with(&|w| _ = w.uint(16, 2)), Ok(Origin::LocalAcked));
        assert_eq!(with(&|w| _ = w.uint(16, 9)), Err(Error::Encoding));
        assert_eq!(with(&|w| _ = w.uint(7, 1)), Err(Error::Encoding), "a receiving chain that is a number");
        let chain = chain(&state.receivers[0].ratchet, None, &state.receivers[0].chain, &[]);
        assert_eq!(with(&|w| for _ in 0..MAX_RECEIVER_CHAINS { w.bytes(7, &chain); }), Err(Error::Encoding), "six receiving chains");
        let mut kem = Writer::new();
        kem.uint(1, 5).bytes(2, &[0x08; super::super::KEM_CIPHERTEXT_LEN]);
        let kem = kem.finish();
        assert_eq!(with(&|w| _ = w.bytes(14, &kem)), Err(Error::Encoding), "a Round-3 ciphertext pending");
        let mut corrupt = state.clone();
        corrupt.pqr = vec![0xff; 8];
        let message = wire::encode_signal_message(&[0; 32], &[1; 32], &[2; 32], &state.receivers[0].ratchet, 0, 0, &[0; 16], b"");
        let mut session = PqSession { current: corrupt, previous: Vec::new(), heartbeat_due: false, pq_keyed: 0 };
        assert_eq!(session.decrypt_key(&mut alice.store, &message, false).map(|_| ()), Err(Error::Encoding), "SPQR's state does not decode");
    }

    /// A key exchange naming the session's base key under another identity
    /// is IDENTITY; a duplicate found in an archived state is STATE; a key
    /// exchange too far ahead is GAP to the fresh lookahead too.
    #[test]
    fn retransmissions_archives_and_gaps() {
        let (mut alice, mut bob, mallory) = (device(), device(), device());
        start(&mut alice, &bob, false);
        let first = send(&mut alice, &key(1));
        receive(&mut bob, &first).unwrap();
        let message = wire::parse_prekey_message(&first.0).unwrap();
        let swapped = wire::encode_prekey_message(message.registration_id, message.prekey_id, message.signed_prekey_id, message.kem_prekey_id, message.kem_ciphertext, &message.base_key, &mallory.store.identity().public, message.message);
        assert_eq!(receive(&mut bob, &(swapped, true)), Err(Error::Identity));
        // A message Bob read, delivered again once his state is archived.
        let reply = send(&mut bob, &key(2));
        receive(&mut alice, &reply).unwrap();
        let read = send(&mut alice, &key(3));
        receive(&mut bob, &read).unwrap();
        let mut alice2 = Peer { store: alice.store.clone(), session: None };
        start(&mut alice2, &bob, false);
        receive(&mut bob, &send(&mut alice2, &key(4))).unwrap();
        assert_eq!(bob.session.as_ref().unwrap().previous.len(), 1);
        assert_eq!(receive(&mut bob, &read), Err(Error::State), "a duplicate the archive knows");
        let mut forged = send(&mut alice, &key(5));
        let last = forged.0.len() - 1;
        forged.0[last] ^= 1;
        assert_eq!(receive(&mut bob, &forged), Err(Error::Crypto), "neither the current state nor the archive opens it");
        // The fresh lookahead of a key exchange whose message is far ahead.
        let state = &alice.session.as_ref().unwrap().current;
        let inner = wire::encode_signal_message(&[0; 32], &[1; 32], &[2; 32], &state.sender.as_ref().unwrap().ratchet.public, MAX_FORWARD_JUMPS + 1, 0, &[0; 16], b"");
        let far = wire::encode_prekey_message(1, None, message.signed_prekey_id, message.kem_prekey_id, message.kem_ciphertext, &[9; 32], &message.identity, &inner);
        assert_eq!(PqSession::lookahead_fresh(&far), Err(Error::Gap));
    }
}
