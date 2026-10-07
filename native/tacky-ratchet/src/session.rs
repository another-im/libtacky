//! A session with one peer device: X3DH to start it, the Double Ratchet
//! to run it (Signal's specifications, as libsignal and picomemo apply them
//! to OMEMO).
//!
//! The session wraps and unwraps a payload's key material, nothing more;
//! the payload itself is [`crate::payload`]'s. The host keeps the session's
//! bytes ([`Session::to_bytes`]) after every call that changed it, which is
//! every encrypt and decrypt.
//!
//! The transitions, in the specification's names:
//!
//! - *Initiated* (Alice, [`Session::initiate`]): the root key and a
//!   receiving chain for the peer's signed pre-key come out of X3DH, and a
//!   fresh ratchet pair of ours steps the root once more for the sending
//!   chain. Every message out repeats the key exchange around it (a
//!   pre-key message) until the first message from the peer has been
//!   unwrapped, which proves they have the session too.
//! - *Accepted* (Bob, [`Session::accept`]): the same root key, our signed
//!   pre-key as the ratchet pair and its chain as the sending chain, and no
//!   receiving chain until the peer's first message names their ratchet
//!   key, which it does at once.
//! - *Ratchet step*: a message under a ratchet key that is not the peer's
//!   current one ends their chain (what is left of it up to the message's
//!   `pn` is derived and kept as skipped keys), steps the root for the new
//!   receiving chain, and steps it again with a fresh pair of ours for a
//!   new sending chain, so our next message moves the peer on in turn.
//! - *Restart*: a pre-key message with a base key other than the one this
//!   session was accepted from is the peer having started over; the session
//!   is accepted from it anew, as libsignal does (picomemo keeps the old
//!   state and fails the MAC).
//!
//! A refused message changes nothing: every decrypt works on a copy of the
//! session (and of the store, whose one-time pre-key an X3DH consumes) and
//! swaps the copies in only once the MAC has verified and the key material
//! has decrypted. A message delivered a second time in the current
//! receiving chain finds its key gone and is [`Error::State`], like
//! libsignal's duplicate-message error: nothing failed a check, the ratchet
//! has moved past it. One from a chain the ratchet has left (and whose key
//! was not kept as skipped) names a ratchet key that is no longer the
//! peer's, which reads as a new one; the step it would take fails the MAC,
//! [`Error::Crypto`]. libsignal remembers its last five receiving chains to
//! tell the two apart; picomemo, like this, does not.

use std::marker::PhantomData;

use tacky_crypto::aes::{self, Mode};
use tacky_crypto::hash::{self, Hash};
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use crate::protobuf::{self, Value};
use crate::store::Store;
use crate::wire::{self, Header, PreKeyMessage};
use crate::{Error, Key, KeyPair, Profile};

/// How far ahead a message may be in its chain before it is refused rather
/// than its skipped keys derived and kept: libsignal's limit.
pub const MAX_SKIP: u32 = 2000;

/// How many skipped message keys a session keeps, oldest dropped first.
pub const MAX_SKIPPED_KEYS: usize = 1000;

/// After how many received messages without a reply a heartbeat is due
/// (an empty key message, so the receiving chain is ratcheted and old
/// keys can go): picomemo's and Conversations' practice.
pub const HEARTBEAT_AFTER: u32 = 53;

/// The peer's bundle as the host read it: the identity, the signed pre-key
/// and one one-time pre-key the host picked at random from the list, or
/// none when the bundle had none left.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PeerBundle {
    /// The peer's identity public key.
    pub identity: Key,
    /// The signed pre-key's id and public key.
    pub signed_prekey: (u32, Key),
    /// The signature over the encoded signed pre-key.
    pub signature: crate::Signature,
    /// The one-time pre-key's id and public key, if one was picked.
    pub prekey: Option<(u32, Key)>,
}

/// What a wrapped key came with.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unwrapped {
    /// The key material the sender wrapped: empty for our heartbeats, not
    /// for every client's (picomemo's are 32 zero bytes); a heartbeat is
    /// known by the stanza's missing payload. Wiped when dropped.
    pub key_material: Zeroizing<Vec<u8>>,
    /// The one-time pre-key of ours a pre-key message used and consumed,
    /// for the host to refill the bundle.
    pub used_prekey: Option<u32>,
}

/// The Double Ratchet state with one peer device.
#[derive(Clone, PartialEq, Eq)]
pub struct Session<P: Profile> {
    state: State,
    profile: PhantomData<P>,
}

/// What a session holds, whatever its profile.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
struct State {
    /// The peer's identity public key, which every MAC binds in.
    remote_identity: Key,
    /// RK, stepped by every Diffie-Hellman ratchet step.
    root: Key,
    /// DHs, our current ratchet pair.
    ratchet: KeyPair,
    /// CKs, the sending chain key; Ns, how many messages it has sent; PN,
    /// how many the sending chain before it sent.
    sending: Key,
    sent: u32,
    previous_sent: u32,
    /// DHr, the peer's current ratchet key, none for Bob until their first
    /// message; CKr, its chain; Nr, how many of its keys were derived.
    their_ratchet: Option<Key>,
    receiving: Key,
    received: u32,
    /// MKSKIPPED, oldest first.
    skipped: Vec<SkippedKey>,
    /// Alice's half of the key exchange, repeated in every message out
    /// until the peer has answered.
    pending: Option<Pending>,
    /// Bob's: the base key of the pre-key message this session was
    /// accepted from, to tell the peer repeating it from the peer
    /// starting over.
    accepted_base: Option<Key>,
    /// Messages received since we last sent one, for the heartbeat.
    since_sent: u32,
}

/// A message key derived ahead of its message: the ratchet key and number
/// that will name it, and the seed its keys come from. Wiped when dropped:
/// one used, or the oldest dropped past [`MAX_SKIPPED_KEYS`], goes on its
/// own, not with the state.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
struct SkippedKey {
    dh: Key,
    n: u32,
    seed: Key,
}

/// What an initiator's pre-key messages carry besides the message.
#[derive(Clone, PartialEq, Eq, Zeroize)]
struct Pending {
    base: Key,
    prekey_id: Option<u32>,
    signed_prekey_id: u32,
}

impl<P: Profile> Session<P> {
    /// Start a session as the initiator (X3DH's Alice) from the peer's
    /// bundle: the signed pre-key's signature is verified under their
    /// identity ([`Error::Crypto`] otherwise), the four Diffie-Hellman
    /// results become the root key, and the first message out will be a
    /// pre-key message until the peer replies.
    pub fn initiate(store: &Store, bundle: &PeerBundle) -> Result<Self, Error> {
        State::initiate::<P>(store, bundle).map(Self::typed)
    }

    /// Accept a session as the responder (Bob) from the first message a
    /// peer sent us: a pre-key message. The one-time pre-key it names is
    /// taken from the store (consumed; [`Error::State`] when the store no
    /// longer has it or the signed pre-key), X3DH runs with our keys, and
    /// the message inside is unwrapped at once.
    pub fn accept(store: &mut Store, prekey_message: &[u8]) -> Result<(Self, Unwrapped), Error> {
        let (state, next_store, unwrapped) = State::receive_prekey::<P>(None, store, prekey_message)?;
        *store = next_store;
        Ok((Self::typed(state), unwrapped))
    }

    /// Wrap `key_material` for the peer: the bytes for the `<key>` element,
    /// and whether they are a pre-key message (`prekey='true'`). Empty
    /// material is a heartbeat.
    pub fn encrypt_key(&mut self, store: &Store, key_material: &[u8]) -> Result<(Vec<u8>, bool), Error> {
        self.state.send::<P>(&store.identity().public, key_material)
    }

    /// Unwrap what the peer sent, a ratchet message or (when `prekey`) a
    /// pre-key message. A pre-key message whose base key is the one this
    /// session was accepted from is the peer repeating the key exchange
    /// because they have not seen a reply yet, and its inner message is
    /// taken as is; one with another base key restarts the session from
    /// our side with the store's keys, as the peer evidently did from
    /// theirs. The MAC is checked before anything is believed
    /// ([`Error::Crypto`]); a message too far ahead is [`Error::State`].
    pub fn decrypt_key(&mut self, store: &mut Store, bytes: &[u8], prekey: bool) -> Result<Unwrapped, Error> {
        if prekey {
            let (state, next_store, unwrapped) = State::receive_prekey::<P>(Some(&self.state), store, bytes)?;
            (self.state, *store) = (state, next_store);
            return Ok(unwrapped);
        }
        let mut state = self.state.clone();
        let key_material = state.receive::<P>(&store.identity().public, bytes)?;
        self.state = state;
        Ok(Unwrapped { key_material, used_prekey: None })
    }

    /// Whether a heartbeat is due: [`HEARTBEAT_AFTER`] messages received
    /// since we last sent one.
    pub fn wants_heartbeat(&self) -> bool {
        self.state.since_sent >= HEARTBEAT_AFTER
    }

    /// The peer's identity public key, for trust.
    pub fn remote_identity(&self) -> &Key {
        &self.state.remote_identity
    }

    /// The session as bytes for the host to keep: a protobuf of this
    /// module's own field numbers, documented in the function. The secrets
    /// are in it; the host stores it as it stores the store.
    ///
    /// 1 the peer's identity, 2 the root key, 3 our ratchet secret (its
    /// public half is recomputed), 4 the sending chain key, 5 its message
    /// count, 6 the previous sending chain's, 7 the peer's ratchet key
    /// (absent until known), 8 the receiving chain key, 9 its message
    /// count, 10 a skipped key, repeated oldest first (a message of 1 the
    /// ratchet key, 2 the message number, 3 the seed), 11 the pending key
    /// exchange (a message of 1 the base key, 2 the one-time pre-key id if
    /// any, 3 the signed pre-key id), 12 the accepted base key, 13 the
    /// messages received since our last send. The keys are 32 raw bytes,
    /// the counts varints. Nothing in it depends on the profile. It wipes
    /// itself when dropped.
    pub fn to_bytes(&self) -> Zeroizing<Vec<u8>> {
        let state = &self.state;
        let mut writer = protobuf::Writer::new();
        writer
            .bytes(1, &state.remote_identity)
            .bytes(2, &state.root)
            .bytes(3, &state.ratchet.secret)
            .bytes(4, &state.sending)
            .uint(5, state.sent.into())
            .uint(6, state.previous_sent.into())
            .bytes(8, &state.receiving)
            .uint(9, state.received.into())
            .uint(13, state.since_sent.into());
        if let Some(their_ratchet) = &state.their_ratchet {
            writer.bytes(7, their_ratchet);
        }
        for skipped in &state.skipped {
            let mut entry = protobuf::Writer::new();
            entry.bytes(1, &skipped.dh).uint(2, skipped.n.into()).bytes(3, &skipped.seed);
            writer.bytes(10, &entry.finish_secret());
        }
        if let Some(pending) = &state.pending {
            let mut entry = protobuf::Writer::new();
            entry.bytes(1, &pending.base).uint(3, pending.signed_prekey_id.into());
            if let Some(id) = pending.prekey_id {
                entry.uint(2, id.into());
            }
            writer.bytes(11, &entry.finish());
        }
        if let Some(base) = &state.accepted_base {
            writer.bytes(12, base);
        }
        writer.finish_secret()
    }

    /// The inverse of [`Session::to_bytes`]; anything else is
    /// [`Error::Encoding`].
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, Error> {
        let fields = protobuf::fields(bytes)?;
        let skipped = fields
            .iter()
            .filter(|(number, _)| *number == 10)
            .map(|(_, value)| {
                let Value::Bytes(entry) = value else { return Err(Error::Encoding) };
                let entry = protobuf::fields(entry)?;
                Ok(SkippedKey { dh: required_key(&entry, 1)?, n: required_number(&entry, 2)?, seed: required_key(&entry, 3)? })
            })
            .collect::<Result<_, _>>()?;
        let pending = protobuf::bytes(&fields, 11)?
            .map(|entry| {
                let entry = protobuf::fields(entry)?;
                Ok::<_, Error>(Pending {
                    base: required_key(&entry, 1)?,
                    prekey_id: optional_number(&entry, 2)?,
                    signed_prekey_id: required_number(&entry, 3)?,
                })
            })
            .transpose()?;
        Ok(Self::typed(State {
            remote_identity: required_key(&fields, 1)?,
            root: required_key(&fields, 2)?,
            ratchet: KeyPair::from_secret(required_key(&fields, 3)?),
            sending: required_key(&fields, 4)?,
            sent: required_number(&fields, 5)?,
            previous_sent: required_number(&fields, 6)?,
            their_ratchet: optional_key(&fields, 7)?,
            receiving: required_key(&fields, 8)?,
            received: required_number(&fields, 9)?,
            skipped,
            pending,
            accepted_base: optional_key(&fields, 12)?,
            since_sent: required_number(&fields, 13)?,
        }))
    }

    /// The state under this session's profile.
    fn typed(state: State) -> Self {
        Session { state, profile: PhantomData }
    }
}

impl State {
    /// X3DH as Alice, against the peer's bundle.
    fn initiate<P: Profile>(store: &Store, bundle: &PeerBundle) -> Result<Self, Error> {
        let (signed_prekey_id, signed_prekey) = bundle.signed_prekey;
        crate::xeddsa::verify(&bundle.identity, &wire::encode_key::<P>(&signed_prekey), &bundle.signature)?;
        let base = KeyPair::generate()?;
        let identity = store.identity();
        let mut agreements = Zeroizing::new(vec![
            dh(&identity.secret, &signed_prekey)?,
            dh(&base.secret, &bundle.identity)?,
            dh(&base.secret, &signed_prekey)?,
        ]);
        if let Some((_, prekey)) = &bundle.prekey {
            agreements.push(dh(&base.secret, prekey)?);
        }
        let (root, chain) = x3dh::<P>(&agreements)?;
        // libsignal's Alice: the X3DH chain receives under the signed
        // pre-key, and a ratchet pair of her own, not the base key as
        // picomemo has it, sends.
        let mut state = State::fresh(bundle.identity, root, KeyPair::generate()?);
        state.their_ratchet = Some(signed_prekey);
        state.receiving = chain;
        state.sending = state.root_step::<P>(&signed_prekey)?;
        state.pending = Some(Pending { base: base.public, prekey_id: bundle.prekey.map(|(id, _)| id), signed_prekey_id });
        Ok(state)
    }

    /// X3DH as Bob: the signed pre-key and the one-time pre-key the message
    /// names, the latter taken out of `store`, against the peer's identity
    /// and base key.
    fn respond<P: Profile>(store: &mut Store, message: &PreKeyMessage) -> Result<Self, Error> {
        let signed = store.signed_prekey(message.signed_prekey_id).ok_or(Error::State)?.clone();
        let prekey = message.prekey_id.map(|id| store.take_prekey(id).ok_or(Error::State)).transpose()?;
        let identity = store.identity();
        let mut agreements = Zeroizing::new(vec![
            dh(&signed.secret, &message.identity)?,
            dh(&identity.secret, &message.base)?,
            dh(&signed.secret, &message.base)?,
        ]);
        if let Some(prekey) = &prekey {
            agreements.push(dh(&prekey.secret, &message.base)?);
        }
        let (root, chain) = x3dh::<P>(&agreements)?;
        // libsignal's Bob: the X3DH chain would send under the signed
        // pre-key, though the peer's first message ratchets past it before
        // anything is sent.
        let mut state = State::fresh(message.identity, root, signed);
        state.sending = chain;
        state.accepted_base = Some(message.base);
        Ok(state)
    }

    /// A state with the root key and ratchet pair given and nothing else
    /// yet, for the two kinds of X3DH to fill in.
    fn fresh(remote_identity: Key, root: Key, ratchet: KeyPair) -> Self {
        State {
            remote_identity,
            root,
            ratchet,
            sending: [0; 32],
            sent: 0,
            previous_sent: 0,
            their_ratchet: None,
            receiving: [0; 32],
            received: 0,
            skipped: Vec::new(),
            pending: None,
            accepted_base: None,
            since_sent: 0,
        }
    }

    /// The pre-key message in `bytes` unwrapped: by `current` when it is
    /// the state accepted from that very key exchange, else by a state
    /// accepted from it now. The state, the store and what was unwrapped
    /// are returned for the caller to keep, so a failure leaves it its own.
    fn receive_prekey<P: Profile>(current: Option<&Self>, store: &Store, bytes: &[u8]) -> Result<(Self, Store, Unwrapped), Error> {
        let message = wire::parse_prekey_message::<P>(bytes)?;
        let mut store = store.clone();
        let (mut state, used_prekey) = match current {
            Some(current) if current.accepted_base == Some(message.base) => (current.clone(), None),
            _ => (State::respond::<P>(&mut store, &message)?, message.prekey_id),
        };
        let key_material = state.receive::<P>(&store.identity().public, &message.message)?;
        Ok((state, store, Unwrapped { key_material, used_prekey }))
    }

    /// RatchetEncrypt: the sending chain stepped once for a message, which
    /// carries the key exchange while it is pending.
    fn send<P: Profile>(&mut self, our_identity: &Key, key_material: &[u8]) -> Result<(Vec<u8>, bool), Error> {
        let (seed, sending) = chain_step(&self.sending);
        let keys = message_keys::<P>(&seed)?;
        let ciphertext = aes::encrypt(Mode::CbcPkcs7, &keys[..32], &iv(&keys), key_material).map_err(crypto)?;
        let header = Header { dh: self.ratchet.public, n: self.sent, pn: self.previous_sent };
        let message = wire::encode_message::<P>(&header, &ciphertext, &key(&keys[32..64]), our_identity, &self.remote_identity);
        self.sending = sending;
        self.sent += 1;
        self.since_sent = 0;
        Ok(match &self.pending {
            None => (message, false),
            Some(pending) => {
                let prekey_message = PreKeyMessage {
                    prekey_id: pending.prekey_id,
                    signed_prekey_id: pending.signed_prekey_id,
                    identity: *our_identity,
                    base: pending.base,
                    message,
                };
                (wire::encode_prekey_message::<P>(&prekey_message), true)
            }
        })
    }

    /// RatchetDecrypt: the key material of a ratchet message, the state
    /// advanced past it. On failure the state is left half-stepped, so the
    /// callers run this on a copy.
    fn receive<P: Profile>(&mut self, our_identity: &Key, bytes: &[u8]) -> Result<Zeroizing<Vec<u8>>, Error> {
        let message = wire::parse_message::<P>(bytes)?;
        let Header { dh: their_ratchet, n, pn } = message.header;
        let seed = match self.take_skipped(&their_ratchet, n) {
            Some(seed) => seed,
            None => {
                if self.their_ratchet != Some(their_ratchet) {
                    self.skip(pn)?;
                    self.dh_ratchet::<P>(their_ratchet)?;
                } else if n < self.received {
                    // Behind the chain and not among the skipped keys:
                    // unwrapped before, or dropped as too old.
                    return Err(Error::State);
                }
                self.skip(n)?;
                self.next_receiving_seed()
            }
        };
        let keys = message_keys::<P>(&seed)?;
        let mac = wire::mac::<P>(&key(&keys[32..64]), &self.remote_identity, our_identity, &message.signed);
        if !tacky_crypto::ct_eq(&mac, &message.mac) {
            return Err(Error::Crypto);
        }
        let key_material = Zeroizing::new(aes::decrypt(Mode::CbcPkcs7, &keys[..32], &iv(&keys), &message.ciphertext).map_err(crypto)?);
        // The peer has the session: our messages need not carry the key
        // exchange any longer.
        self.pending = None;
        self.since_sent = self.since_sent.saturating_add(1);
        Ok(key_material)
    }

    /// KDF_RK: the root key stepped with our ratchet pair against
    /// `their_ratchet`; the new chain key comes out.
    fn root_step<P: Profile>(&mut self, their_ratchet: &Key) -> Result<Key, Error> {
        let agreement = Zeroizing::new(dh(&self.ratchet.secret, their_ratchet)?);
        let out = hkdf::<64>(&self.root, &*agreement, P::INFO_ROOT)?;
        self.root = key(&out[..32]);
        Ok(key(&out[32..]))
    }

    /// DHRatchet: the peer's new ratchet key opens a receiving chain, and a
    /// fresh pair of ours a sending chain the peer will step to in turn.
    fn dh_ratchet<P: Profile>(&mut self, their_ratchet: Key) -> Result<(), Error> {
        self.previous_sent = self.sent;
        self.sent = 0;
        self.received = 0;
        self.their_ratchet = Some(their_ratchet);
        self.receiving = self.root_step::<P>(&their_ratchet)?;
        self.ratchet = KeyPair::generate()?;
        self.sending = self.root_step::<P>(&their_ratchet)?;
        Ok(())
    }

    /// SkipMessageKeys: the receiving chain's keys up to message `until`,
    /// kept for messages still on their way. Nothing without a receiving
    /// chain; [`Error::State`] past [`MAX_SKIP`], so a forged counter
    /// cannot make us derive without end.
    fn skip(&mut self, until: u32) -> Result<(), Error> {
        let Some(dh) = self.their_ratchet else { return Ok(()) };
        if until.saturating_sub(self.received) > MAX_SKIP {
            return Err(Error::State);
        }
        while self.received < until {
            let n = self.received;
            let seed = self.next_receiving_seed();
            self.skipped.push(SkippedKey { dh, n, seed });
        }
        let excess = self.skipped.len().saturating_sub(MAX_SKIPPED_KEYS);
        self.skipped.drain(..excess);
        Ok(())
    }

    /// The skipped key for message `n` under ratchet key `dh`, removed: a
    /// key opens one message.
    fn take_skipped(&mut self, dh: &Key, n: u32) -> Option<Key> {
        let index = self.skipped.iter().position(|skipped| skipped.dh == *dh && skipped.n == n)?;
        Some(self.skipped.remove(index).seed)
    }

    /// The receiving chain stepped once; the step's message key seed.
    fn next_receiving_seed(&mut self) -> Key {
        let (seed, receiving) = chain_step(&self.receiving);
        self.receiving = receiving;
        self.received += 1;
        seed
    }
}

/// X3DH's KDF: 32 bytes of 0xFF (the specification's F, which keeps the
/// input off any valid curve point) and the agreements, into the root key
/// and the first chain key.
fn x3dh<P: Profile>(agreements: &[Key]) -> Result<(Key, Key), Error> {
    let mut master = Zeroizing::new(vec![0xFF; 32]);
    master.extend(agreements.iter().flatten());
    let out = hkdf::<64>(&[], &master, P::INFO_X3DH)?;
    Ok((key(&out[..32]), key(&out[32..])))
}

/// The secrets stay out of every debug print.
impl<P: Profile> std::fmt::Debug for Session<P> {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Session").finish_non_exhaustive()
    }
}

/// X25519, an all-zero result (a low-order key from the peer) refused.
fn dh(secret: &Key, public: &Key) -> Result<Key, Error> {
    tacky_crypto::curve::x25519(secret, public).map_err(crypto)
}

/// tacky-crypto's failures, each a key or check that did not hold: only an
/// agreement coming out all zero and padding that is not PKCS #7 can
/// happen here, the lengths being right by construction.
fn crypto(_: tacky_crypto::Error) -> Error {
    Error::Crypto
}

/// HKDF-SHA256 into `N` bytes; an empty salt is 32 zero bytes.
fn hkdf<const N: usize>(salt: &[u8], ikm: &[u8], info: &[u8]) -> Result<Zeroizing<[u8; N]>, Error> {
    let mut out = Zeroizing::new([0; N]);
    hash::hkdf_sha256(salt, ikm, info, &mut *out).map_err(crypto)?;
    Ok(out)
}

/// KDF_CK: a chain key gives a message key seed (HMAC over 0x01) and the
/// next chain key (HMAC over 0x02).
/// The HMACs' own buffers are wiped once the keys are out of them.
fn chain_step(chain: &Key) -> (Key, Key) {
    let seed = Zeroizing::new(hash::hmac(Hash::Sha256, chain, &[1]));
    let next = Zeroizing::new(hash::hmac(Hash::Sha256, chain, &[2]));
    (key(&seed), key(&next))
}

/// A seed's 80 bytes of message keys: the AES-256 key, the MAC key and the
/// IV, in that order.
fn message_keys<P: Profile>(seed: &Key) -> Result<Zeroizing<[u8; 80]>, Error> {
    hkdf::<80>(&[], seed, P::INFO_MESSAGE)
}

/// The IV at the end of the message keys.
fn iv(keys: &[u8; 80]) -> [u8; 16] {
    let mut iv = [0; 16];
    iv.copy_from_slice(&keys[64..]);
    iv
}

/// 32 bytes the caller has sliced as such, as a [`Key`].
fn key(bytes: &[u8]) -> Key {
    let mut key = [0; 32];
    key.copy_from_slice(bytes);
    key
}

/// The 32-byte field `number`, if present.
fn optional_key(fields: &[(u32, Value<'_>)], number: u32) -> Result<Option<Key>, Error> {
    protobuf::bytes(fields, number)?.map(|bytes| Key::try_from(bytes).map_err(|_| Error::Encoding)).transpose()
}

/// The 32-byte field `number`, which must be present.
fn required_key(fields: &[(u32, Value<'_>)], number: u32) -> Result<Key, Error> {
    optional_key(fields, number)?.ok_or(Error::Encoding)
}

/// The `uint32` field `number`, if present.
fn optional_number(fields: &[(u32, Value<'_>)], number: u32) -> Result<Option<u32>, Error> {
    protobuf::uint(fields, number)?.map(|value| u32::try_from(value).map_err(|_| Error::Encoding)).transpose()
}

/// The `uint32` field `number`, which must be present.
fn required_number(fields: &[(u32, Value<'_>)], number: u32) -> Result<u32, Error> {
    optional_number(fields, number)?.ok_or(Error::Encoding)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Legacy;

    type Omemo = Session<Legacy>;

    /// `store`'s bundle as a host reads it, with its first one-time
    /// pre-key picked or none.
    fn bundle_of(store: &Store, with_prekey: bool) -> PeerBundle {
        let bundle = store.bundle();
        let (id, public, signature) = bundle.signed_prekey;
        PeerBundle { identity: bundle.identity, signed_prekey: (id, public), signature, prekey: with_prekey.then(|| bundle.prekeys[0]) }
    }

    /// Alice has initiated and sent one pre-key message, Bob has accepted
    /// it; nothing has gone back yet.
    fn started() -> (Store, Omemo, Store, Omemo) {
        let alice = Store::generate().unwrap();
        let mut bob = Store::generate().unwrap();
        let mut a = Omemo::initiate(&alice, &bundle_of(&bob, true)).unwrap();
        let (first, prekey) = a.encrypt_key(&alice, b"first").unwrap();
        assert!(prekey);
        let (b, unwrapped) = Omemo::accept(&mut bob, &first).unwrap();
        assert_eq!(*unwrapped.key_material, b"first");
        (alice, a, bob, b)
    }

    /// As [`started`], and Bob's reply has reached Alice.
    fn established() -> (Store, Omemo, Store, Omemo) {
        let (mut alice, mut a, bob, mut b) = started();
        deliver(&bob, &mut b, &mut alice, &mut a, b"reply");
        (alice, a, bob, b)
    }

    /// `material` wrapped by one side and unwrapped by the other, as a
    /// pre-key message or not as the sender says.
    fn deliver(from_store: &Store, from: &mut Omemo, to_store: &mut Store, to: &mut Omemo, material: &[u8]) {
        let (bytes, prekey) = from.encrypt_key(from_store, material).unwrap();
        assert_eq!(*to.decrypt_key(to_store, &bytes, prekey).unwrap().key_material, material);
    }

    #[test]
    fn alice_starts_from_a_bundle_and_bob_accepts_with_and_without_a_prekey() {
        for with_prekey in [true, false] {
            let mut alice = Store::generate().unwrap();
            let mut bob = Store::generate().unwrap();
            let bundle = bundle_of(&bob, with_prekey);
            let mut a = Omemo::initiate(&alice, &bundle).unwrap();
            assert_eq!(a.remote_identity(), &bob.identity().public);

            // Every message before an answer carries the key exchange.
            let (first, prekey) = a.encrypt_key(&alice, b"one").unwrap();
            assert!(prekey);
            let (second, prekey) = a.encrypt_key(&alice, b"two").unwrap();
            assert!(prekey);

            let (mut b, unwrapped) = Omemo::accept(&mut bob, &first).unwrap();
            assert_eq!(unwrapped, Unwrapped { key_material: Zeroizing::new(b"one".to_vec()), used_prekey: bundle.prekey.map(|(id, _)| id) });
            assert_eq!(b.remote_identity(), &alice.identity().public);
            if let Some((id, _)) = bundle.prekey {
                assert!(bob.bundle().prekeys.iter().all(|(other, _)| *other != id), "the pre-key is consumed");
                assert_eq!(Omemo::accept(&mut bob.clone(), &first).unwrap_err(), Error::State, "and cannot be used again");
            }

            // The repeat is taken by the session it started, consuming nothing.
            let unwrapped = b.decrypt_key(&mut bob, &second, true).unwrap();
            assert_eq!(unwrapped, Unwrapped { key_material: Zeroizing::new(b"two".to_vec()), used_prekey: None });

            // Bob answers; from then on Alice sends plain ratchet messages.
            let (reply, prekey) = b.encrypt_key(&bob, b"three").unwrap();
            assert!(!prekey);
            assert_eq!(*a.decrypt_key(&mut alice, &reply, false).unwrap().key_material, b"three");
            let (next, prekey) = a.encrypt_key(&alice, b"four").unwrap();
            assert!(!prekey);
            assert_eq!(*b.decrypt_key(&mut bob, &next, false).unwrap().key_material, b"four");
        }
    }

    #[test]
    fn a_long_conversation_steps_the_ratchet_both_ways() {
        let (mut alice, mut a, mut bob, mut b) = established();
        for turn in 0..30 {
            for i in 0..turn % 4 + 1 {
                let material = format!("turn {turn}, message {i}").into_bytes();
                if turn % 2 == 0 {
                    deliver(&alice, &mut a, &mut bob, &mut b, &material);
                } else {
                    deliver(&bob, &mut b, &mut alice, &mut a, &material);
                }
            }
        }
    }

    #[test]
    fn late_messages_open_from_skipped_keys_within_and_across_chains() {
        let (mut alice, mut a, mut bob, mut b) = established();
        let sent: Vec<_> = (0..3u8).map(|i| a.encrypt_key(&alice, &[i]).unwrap().0).collect();
        for i in [2, 0, 1] {
            assert_eq!(*b.decrypt_key(&mut bob, &sent[i], false).unwrap().key_material, [i as u8]);
        }

        // One more in Alice's old chain, held back while she ratchets.
        let (late, _) = a.encrypt_key(&alice, b"late").unwrap();
        deliver(&bob, &mut b, &mut alice, &mut a, b"answer");
        let (new, _) = a.encrypt_key(&alice, b"new chain").unwrap();
        assert_eq!(*b.decrypt_key(&mut bob, &new, false).unwrap().key_material, b"new chain");
        assert_eq!(*b.decrypt_key(&mut bob, &late, false).unwrap().key_material, b"late");
        assert!(b.state.skipped.is_empty());
    }

    #[test]
    fn a_replayed_message_is_refused_and_changes_nothing() {
        let (alice, mut a, mut bob, mut b) = established();
        let (bytes, _) = a.encrypt_key(&alice, b"once").unwrap();
        b.decrypt_key(&mut bob, &bytes, false).unwrap();
        let before = b.to_bytes();
        // In the current chain the key is gone: State.
        assert_eq!(b.decrypt_key(&mut bob, &bytes, false).unwrap_err(), Error::State);
        assert_eq!(b.to_bytes(), before);

        // From a chain the ratchet has left, the ratchet key looks new and
        // the step it would take fails the MAC: Crypto.
        let mut alice = alice;
        deliver(&bob, &mut b, &mut alice, &mut a, b"answer");
        deliver(&alice, &mut a, &mut bob, &mut b, b"new chain");
        let before = b.to_bytes();
        assert_eq!(b.decrypt_key(&mut bob, &bytes, false).unwrap_err(), Error::Crypto);
        assert_eq!(b.to_bytes(), before);
    }

    #[test]
    fn a_gap_past_max_skip_is_refused_and_the_oldest_skipped_keys_go() {
        let (alice, mut a, mut bob, mut b) = established();
        let sent: Vec<_> = (0..MAX_SKIP + 2).map(|_| a.encrypt_key(&alice, b"k").unwrap().0).collect();
        let last = sent.len() - 1;

        let before = b.to_bytes();
        assert_eq!(b.decrypt_key(&mut bob, &sent[last], false).unwrap_err(), Error::State);
        assert_eq!(b.to_bytes(), before);

        // 1500 keys skipped, the oldest 500 of them dropped at once.
        b.decrypt_key(&mut bob, &sent[1500], false).unwrap();
        assert_eq!(b.state.skipped.len(), MAX_SKIPPED_KEYS);
        assert_eq!(b.decrypt_key(&mut bob, &sent[499], false).unwrap_err(), Error::State);
        b.decrypt_key(&mut bob, &sent[500], false).unwrap();

        // Within reach now, and the session goes on.
        b.decrypt_key(&mut bob, &sent[last], false).unwrap();
        assert_eq!(b.state.skipped.len(), MAX_SKIPPED_KEYS);
    }

    #[test]
    fn tampered_and_malformed_messages_are_refused_and_change_nothing() {
        let (alice, mut a, mut bob, mut b) = established();
        let (bytes, _) = a.encrypt_key(&alice, b"intact").unwrap();
        let flip = |at: usize| {
            let mut bytes = bytes.clone();
            bytes[at] ^= 1;
            bytes
        };
        let mut version = bytes.clone();
        version[0] = 0x32;
        let cases = [
            (flip(bytes.len() - 1), Error::Crypto), // the MAC
            (flip(bytes.len() - 9), Error::Crypto), // the ciphertext's last byte
            (version, Error::Encoding),
            (b"\x33garbage".to_vec(), Error::Encoding),
        ];
        let (session, store) = (b.to_bytes(), bob.clone());
        for (bad, error) in cases {
            assert_eq!(b.decrypt_key(&mut bob, &bad, false).unwrap_err(), error);
            assert_eq!(b.decrypt_key(&mut bob, &bad, true).unwrap_err(), Error::Encoding);
            assert_eq!((b.to_bytes(), &bob), (session.clone(), &store));
        }
        assert_eq!(*b.decrypt_key(&mut bob, &bytes, false).unwrap().key_material, b"intact");
    }

    #[test]
    fn bad_padding_under_a_good_mac_is_refused_and_changes_nothing() {
        // Only a sender holding the message key can do this: Alice's next
        // message key, by hand, over a block that does not unpad.
        let (alice, a, mut bob, mut b) = established();
        let (seed, _) = chain_step(&a.state.sending);
        let keys = message_keys::<Legacy>(&seed).unwrap();
        let ciphertext = aes::encrypt(Mode::CbcNoPadding, &keys[..32], &iv(&keys), &[0; 16]).unwrap();
        let header = Header { dh: a.state.ratchet.public, n: a.state.sent, pn: a.state.previous_sent };
        let bytes = wire::encode_message::<Legacy>(&header, &ciphertext, &key(&keys[32..64]), &alice.identity().public, &bob.identity().public);
        let before = b.to_bytes();
        assert_eq!(b.decrypt_key(&mut bob, &bytes, false).unwrap_err(), Error::Crypto);
        assert_eq!(b.to_bytes(), before);
    }

    #[test]
    fn a_tampered_prekey_message_consumes_nothing() {
        let alice = Store::generate().unwrap();
        let mut bob = Store::generate().unwrap();
        let mut a = Omemo::initiate(&alice, &bundle_of(&bob, true)).unwrap();
        let (mut first, _) = a.encrypt_key(&alice, b"first").unwrap();
        let (mut second, _) = a.encrypt_key(&alice, b"second").unwrap();
        *first.last_mut().unwrap() ^= 1;
        let store = bob.clone();
        assert_eq!(Omemo::accept(&mut bob, &first).unwrap_err(), Error::Crypto);
        assert_eq!(bob, store, "the pre-key is still there");

        // The same on a session that exists: the repeat fails, nothing moves.
        let (mut b, _) = Omemo::accept(&mut bob, &a.encrypt_key(&alice, b"third").unwrap().0).unwrap();
        *second.last_mut().unwrap() ^= 1;
        let (session, store) = (b.to_bytes(), bob.clone());
        assert_eq!(b.decrypt_key(&mut bob, &second, true).unwrap_err(), Error::Crypto);
        assert_eq!((b.to_bytes(), bob), (session, store));
    }

    #[test]
    fn prekey_messages_naming_keys_we_lack_are_refused() {
        let alice = Store::generate().unwrap();
        let mut bob = Store::generate().unwrap();
        let mut a = Omemo::initiate(&alice, &bundle_of(&bob, true)).unwrap();
        let (first, _) = a.encrypt_key(&alice, b"first").unwrap();
        let parsed = wire::parse_prekey_message::<Legacy>(&first).unwrap();
        let cases = [
            (PreKeyMessage { prekey_id: Some(u32::MAX), ..parsed.clone() }, Error::State),
            (PreKeyMessage { signed_prekey_id: u32::MAX, ..parsed.clone() }, Error::State),
            // A low-order base key makes an all-zero agreement.
            (PreKeyMessage { base: [0; 32], ..parsed }, Error::Crypto),
        ];
        let store = bob.clone();
        for (bad, error) in cases {
            assert_eq!(Omemo::accept(&mut bob, &wire::encode_prekey_message::<Legacy>(&bad)).unwrap_err(), error);
            assert_eq!(bob, store);
        }
    }

    #[test]
    fn a_bundle_with_a_bad_signature_is_refused() {
        let alice = Store::generate().unwrap();
        let bob = Store::generate().unwrap();
        let mut bundle = bundle_of(&bob, true);
        bundle.signature[0] ^= 1;
        assert_eq!(Omemo::initiate(&alice, &bundle).unwrap_err(), Error::Crypto);
    }

    #[test]
    fn a_heartbeat_is_due_after_unanswered_messages_and_unwraps_empty() {
        let (mut alice, mut a, mut bob, mut b) = established();
        for _ in 0..HEARTBEAT_AFTER {
            assert!(!b.wants_heartbeat());
            deliver(&alice, &mut a, &mut bob, &mut b, b"ping");
        }
        assert!(b.wants_heartbeat());
        let (heartbeat, prekey) = b.encrypt_key(&bob, &[]).unwrap();
        assert!(!prekey && !b.wants_heartbeat());
        assert_eq!(*a.decrypt_key(&mut alice, &heartbeat, false).unwrap().key_material, b"");
    }

    #[test]
    fn sessions_survive_to_bytes_mid_conversation() {
        // Alice still pending, Bob holding a skipped key: every field set.
        let (mut alice, mut a, mut bob, mut b) = started();
        let (held, _) = a.encrypt_key(&alice, b"held back").unwrap();
        deliver(&alice, &mut a, &mut bob, &mut b, b"overtakes");
        assert!(a.state.pending.is_some() && b.state.skipped.len() == 1);

        let mut a2 = Omemo::from_bytes(&a.to_bytes()).unwrap();
        let mut b2 = Omemo::from_bytes(&b.to_bytes()).unwrap();
        assert_eq!((&a2, &b2), (&a, &b));
        assert_eq!(a2.clone(), a2);
        assert_eq!(format!("{a2:?}"), "Session { .. }");

        assert_eq!(*b2.decrypt_key(&mut bob, &held, true).unwrap().key_material, b"held back");
        deliver(&bob, &mut b2, &mut alice, &mut a2, b"answer");
        deliver(&alice, &mut a2, &mut bob, &mut b2, b"onwards");
        let mut a3 = Omemo::from_bytes(&a2.to_bytes()).unwrap();
        assert_eq!(a3, a2);
        deliver(&bob, &mut b2, &mut alice, &mut a3, b"and on");
    }

    #[test]
    fn from_bytes_refuses_what_to_bytes_does_not_make() {
        let (_, a, _, _) = started();
        let good = a.to_bytes();
        // Each appended field overrides or adds to a good record.
        let with = |field: fn(&mut protobuf::Writer)| {
            let mut writer = protobuf::Writer::new();
            field(&mut writer);
            [good.to_vec(), writer.finish()].concat()
        };
        let bad = [
            b"\xff".to_vec(),
            Vec::new(),
            with(|w| {
                w.bytes(1, &[0; 31]);
            }),
            with(|w| {
                w.uint(5, u64::from(u32::MAX) + 1);
            }),
            with(|w| {
                w.uint(10, 1);
            }),
            with(|w| {
                w.bytes(10, b"");
            }),
            with(|w| {
                w.bytes(11, b"");
            }),
        ];
        for bytes in bad {
            assert_eq!(Omemo::from_bytes(&bytes).unwrap_err(), Error::Encoding);
        }
    }

    #[test]
    fn the_peer_starting_over_is_accepted_as_a_restart() {
        let (mut alice, mut a, mut bob, mut b) = established();
        let bundle = bundle_of(&bob, true);
        let mut again = Omemo::initiate(&alice, &bundle).unwrap();
        let (bytes, prekey) = again.encrypt_key(&alice, b"from the top").unwrap();
        assert!(prekey);
        let unwrapped = b.decrypt_key(&mut bob, &bytes, true).unwrap();
        assert_eq!(unwrapped, Unwrapped { key_material: Zeroizing::new(b"from the top".to_vec()), used_prekey: bundle.prekey.map(|(id, _)| id) });

        let (reply, _) = b.encrypt_key(&bob, b"welcome back").unwrap();
        assert_eq!(a.decrypt_key(&mut alice, &reply, false).unwrap_err(), Error::Crypto, "the old session is over");
        assert_eq!(*again.decrypt_key(&mut alice, &reply, false).unwrap().key_material, b"welcome back");
    }

    /// What holds a secret wipes it when dropped: the state, a skipped key
    /// taken out of it or dropped as the oldest, what a message unwrapped,
    /// and the session's bytes.
    #[test]
    fn secrets_are_wiped_when_dropped() {
        fn wiped_on_drop<T: ZeroizeOnDrop>() {}
        wiped_on_drop::<State>();
        wiped_on_drop::<SkippedKey>();
        wiped_on_drop::<Zeroizing<Vec<u8>>>();
        let (alice, mut a, mut bob, mut b) = started();
        let (bytes, _) = a.encrypt_key(&alice, b"second").unwrap();
        let _: Zeroizing<Vec<u8>> = b.decrypt_key(&mut bob, &bytes, true).unwrap().key_material;
        let _: Zeroizing<Vec<u8>> = b.to_bytes();
    }
}
