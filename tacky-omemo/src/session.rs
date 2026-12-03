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
//!   state and fails the MAC). The state it replaces is kept as the
//!   *previous* one, libsignal's archived session state cut to one: a
//!   message the current state refuses is tried on it, and whichever opens
//!   it becomes current. That is what lets two devices that initiated at
//!   once, each restarting from the other's key exchange, find each other
//!   again: each one's next message opens on the other's previous state.
//! - *Replay*: the base keys of the last [`MAX_ACCEPTED_BASES`] key
//!   exchanges the session was accepted or restarted from are kept, and a
//!   pre-key message naming one that is no longer the current or the
//!   previous state's is [`Error::State`]. A one-time pre-key cannot be
//!   used twice anyway, but a key exchange without one (a bundle that had
//!   none left) could otherwise be replayed after the peer restarted,
//!   showing its message again and replacing the live session with one the
//!   peer no longer has. The store keeps the same for a session the host
//!   dropped ([`Store`]'s accepted base keys, per signed pre-key).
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

/// How many base keys of accepted key exchanges a session remembers to
/// refuse their replay: libsignal's count of archived session states.
pub const MAX_ACCEPTED_BASES: usize = 40;

/// The version of [`Session::to_bytes`]'s record: 2 since the previous
/// state and the accepted base keys were added. A record without a
/// version is version 1, read and upgraded in place.
pub const SESSION_FORMAT: u32 = 2;

/// The counter at which a heartbeat is due (an empty key message, so the
/// receiving chain is ratcheted and old keys can go): XEP-0384 §6, "the
/// first message for a given ratchet key with a counter of 53 or higher",
/// counted as picomemo and Conversations count it, the 53rd message of a
/// chain. Once per ratchet key: a peer that has not read our answer yet
/// (an archive of its messages, read in one go) keeps its key, and gets
/// one heartbeat for it, not one per 53 messages more.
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
#[derive(Clone, PartialEq, Eq)]
pub struct Unwrapped {
    /// The key material the sender wrapped: empty for our heartbeats, not
    /// for every client's (picomemo's are 32 zero bytes); a heartbeat is
    /// known by the stanza's missing payload. Wiped when dropped.
    pub key_material: Zeroizing<Vec<u8>>,
    /// The one-time pre-key of ours a pre-key message used and consumed,
    /// for the host to refill the bundle.
    pub used_prekey: Option<u32>,
}

/// The key material stays out of every debug print: its length is shown.
impl std::fmt::Debug for Unwrapped {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Unwrapped").field("key_material_len", &self.key_material.len()).field("used_prekey", &self.used_prekey).finish()
    }
}

/// What unwrapping a message would cost the session, read off the
/// message's header before any key is derived ([`Session::lookahead`]):
/// for a host reading an archive newest first, which decides from it
/// whether to unwrap out of order now or to wait for the message's turn.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Lookahead {
    /// How many message keys the unwrap would derive ahead of the message
    /// and keep for the messages before it: the chain's counters up to
    /// the message's, and, for a ratchet step, the rest of the chain it
    /// leaves. 0 for a message whose key is kept already, and for one
    /// behind the chain (which the unwrap refuses).
    pub derive: u32,
    /// Whether the keys kept after the unwrap all fit [`MAX_SKIPPED_KEYS`]:
    /// when they do not, the oldest are dropped, which are the keys of the
    /// messages still to come in order.
    pub fits: bool,
    /// Whether the message's ratchet key is not the peer's current one, so
    /// the unwrap takes a ratchet step.
    pub step: bool,
    /// Whether the message is a key exchange with a new base key, which
    /// accepts the session anew and lets the state before the previous one
    /// go.
    pub fresh: bool,
}

/// The Double Ratchet state with one peer device.
#[derive(Clone, PartialEq, Eq)]
pub struct Session<P: Profile> {
    state: State,
    /// The state the last restart replaced, tried when the current one
    /// refuses a message.
    previous: Option<State>,
    /// The base keys of the key exchanges this session was accepted or
    /// restarted from, oldest first, at most [`MAX_ACCEPTED_BASES`].
    accepted: Vec<Key>,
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
    /// Messages received since we last sent one; kept in the record, no
    /// longer what the heartbeat is decided by.
    since_sent: u32,
    /// Whether a message of the peer's current ratchet key was the first of
    /// that key at the heartbeat's counter ([`HEARTBEAT_AFTER`]) and nothing
    /// has been sent since: the heartbeat is due. Not in the record: the
    /// host asks right after the unwrap.
    heartbeat_due: bool,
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

impl SkippedKey {
    /// The length of its message in field 10 of [`Session::to_bytes`].
    fn encoded_len(&self) -> usize {
        protobuf::bytes_len(1, self.dh.len()) + protobuf::uint_len(2, self.n.into()) + protobuf::bytes_len(3, self.seed.len())
    }
}

/// What an initiator's pre-key messages carry besides the message.
#[derive(Clone, PartialEq, Eq, Zeroize)]
struct Pending {
    base: Key,
    prekey_id: Option<u32>,
    signed_prekey_id: u32,
}

impl Pending {
    /// The length of its message in field 11 of [`Session::to_bytes`].
    fn encoded_len(&self) -> usize {
        protobuf::bytes_len(1, self.base.len())
            + protobuf::uint_len(3, self.signed_prekey_id.into())
            + self.prekey_id.map_or(0, |id| protobuf::uint_len(2, id.into()))
    }
}

impl<P: Profile> Session<P> {
    /// Start a session as the initiator (X3DH's Alice) from the peer's
    /// bundle: the signed pre-key's signature is verified under their
    /// identity ([`Error::Crypto`] otherwise), the four Diffie-Hellman
    /// results become the root key, and the first message out will be a
    /// pre-key message until the peer replies.
    pub fn initiate(store: &Store, bundle: &PeerBundle) -> Result<Self, Error> {
        Ok(Self::typed(State::initiate::<P>(store, bundle)?, None, Vec::new()))
    }

    /// Start the session over from the peer's bundle, as
    /// [`Session::initiate`] does, keeping the state it replaces as the
    /// previous one (the one before that is let go): a message the peer
    /// still sends under the old state opens on it, as after a restart
    /// from the peer's side, until the peer has taken the new key exchange.
    /// A host re-keying a session that may still be good -- on a message
    /// refused before any check, which anyone can forge -- loses nothing
    /// that worked. [`Error::Identity`] when the bundle's identity is not
    /// the session's, with nothing changed: that is a new session, not
    /// this one started over.
    pub fn restart(&mut self, store: &Store, bundle: &PeerBundle) -> Result<(), Error> {
        let state = State::initiate::<P>(store, bundle)?;
        if state.remote_identity != self.state.remote_identity {
            return Err(Error::Identity);
        }
        self.previous = Some(std::mem::replace(&mut self.state, state));
        Ok(())
    }

    /// Accept a session as the responder (Bob) from the first message a
    /// peer sent us: a pre-key message. The one-time pre-key it names is
    /// taken from the store (consumed; [`Error::Prekey`] when the store no
    /// longer has it or the signed pre-key), X3DH runs with our keys, and
    /// the message inside is unwrapped at once.
    pub fn accept(store: &mut Store, prekey_message: &[u8]) -> Result<(Self, Unwrapped), Error> {
        let message = wire::parse_prekey_message::<P>(prekey_message)?;
        let (state, next_store, unwrapped) = State::accept::<P>(store, &message)?;
        *store = next_store;
        Ok((Self::typed(state, None, vec![message.base]), unwrapped))
    }

    /// Wrap `key_material` for the peer: the bytes for the `<key>` element,
    /// and whether they are a pre-key message (`prekey='true'`). Empty
    /// material is a heartbeat.
    pub fn encrypt_key(&mut self, store: &Store, key_material: &[u8]) -> Result<(Vec<u8>, bool), Error> {
        self.state.send::<P>(&P::identity_key(store.identity()), key_material)
    }

    /// Unwrap what the peer sent, a ratchet message or (when `prekey`) a
    /// pre-key message. A pre-key message whose base key is the one this
    /// session was accepted from is the peer repeating the key exchange
    /// because they have not seen a reply yet, and its inner message is
    /// taken as is (so is one from the previous state's, which then
    /// becomes current); one with a base key accepted before and no longer
    /// either state's is a replay, [`Error::State`]; one with a new base key
    /// restarts the session from our side with the store's keys, as the
    /// peer evidently did from theirs, and the state it replaces is kept as
    /// the previous. A ratchet message the current state refuses is tried
    /// on the previous one, which becomes current if it opens it; one the
    /// previous state has read before is [`Error::State`] whatever the
    /// current one said. The MAC
    /// is checked before anything is believed ([`Error::Crypto`]); a
    /// message too far ahead is [`Error::Gap`], a restart naming a pre-key
    /// the store no longer has [`Error::Prekey`], both refused before any
    /// check and so possibly forged. A restart under another
    /// identity key than the session's is [`Error::Identity`], once the
    /// message has verified, and changes nothing: anyone can make a valid
    /// key exchange from our public bundle, so a new identity under a
    /// device we have a session with is for the host to decide on, through
    /// [`Session::accept`] and its trust, as for a device it never saw.
    pub fn decrypt_key(&mut self, store: &mut Store, bytes: &[u8], prekey: bool) -> Result<Unwrapped, Error> {
        let our_identity = P::identity_key(store.identity());
        if prekey {
            let message = wire::parse_prekey_message::<P>(bytes)?;
            // The key exchange of the current state, or of the previous one,
            // repeated by a peer that has not seen an answer yet.
            for current in [true, false] {
                let candidate = if current { Some(&self.state) } else { self.previous.as_ref() };
                let Some(candidate) = candidate.filter(|state| state.accepted_base == Some(message.base)) else { continue };
                let mut state = candidate.clone();
                let key_material = state.receive_from::<P>(&our_identity, &message.message, true)?;
                self.keep(state, current);
                return Ok(Unwrapped { key_material, used_prekey: None });
            }
            if self.accepted.contains(&message.base) {
                return Err(Error::State);
            }
            let (state, next_store, unwrapped) = State::accept::<P>(store, &message)?;
            if state.remote_identity != self.state.remote_identity {
                return Err(Error::Identity);
            }
            self.previous = Some(std::mem::replace(&mut self.state, state));
            self.accepted.push(message.base);
            let excess = self.accepted.len().saturating_sub(MAX_ACCEPTED_BASES);
            self.accepted.drain(..excess);
            *store = next_store;
            return Ok(unwrapped);
        }
        let mut state = self.state.clone();
        let refused = match state.receive::<P>(&our_identity, bytes) {
            Ok(key_material) => {
                self.state = state;
                return Ok(Unwrapped { key_material, used_prekey: None });
            }
            Err(error) => error,
        };
        if let Some(previous) = self.previous.as_ref().filter(|_| refused != Error::Encoding) {
            let mut state = previous.clone();
            match state.receive::<P>(&our_identity, bytes) {
                Ok(key_material) => {
                    self.keep(state, false);
                    return Ok(Unwrapped { key_material, used_prekey: None });
                }
                // Read before, under the previous state: a duplicate, as
                // libsignal answers whichever of its states knows the
                // message, not the current state's failure to take it as
                // a ratchet step (Crypto), which a host heals.
                Err(Error::State) => return Err(Error::State),
                Err(_) => {}
            }
        }
        Err(refused)
    }

    /// What [`Session::decrypt_key`] of `bytes` would cost, with nothing
    /// derived, checked or changed: the header alone is read, so a forged
    /// one reads as whatever it claims. A pre-key message is judged on the
    /// state its base key was accepted by (the current or the previous),
    /// as `fresh` when neither has it, and as [`Error::State`] when it is
    /// a replay; a ratchet message on the current state only (the previous
    /// one is a fallback the decrypt tries on its own). [`Error::Gap`] as
    /// the decrypt would say, [`Error::Encoding`] for what is no message.
    pub fn lookahead(&self, bytes: &[u8], prekey: bool) -> Result<Lookahead, Error> {
        if prekey {
            let message = wire::parse_prekey_message::<P>(bytes)?;
            let header = wire::parse_message::<P>(&message.message)?.header;
            for state in [Some(&self.state), self.previous.as_ref()].into_iter().flatten() {
                if state.accepted_base == Some(message.base) {
                    return state.lookahead(&header, true);
                }
            }
            if self.accepted.contains(&message.base) {
                return Err(Error::State);
            }
            return Self::lookahead_fresh(bytes);
        }
        self.state.lookahead(&wire::parse_message::<P>(bytes)?.header, false)
    }

    /// [`Session::lookahead`] of a pre-key message where there is no session
    /// to judge it on, or whose base key is new to the session: accepted
    /// anew ([`Session::accept`]), the state has no receiving chain until
    /// the message names the ratchet key, then its counter is skipped to.
    pub fn lookahead_fresh(bytes: &[u8]) -> Result<Lookahead, Error> {
        let message = wire::parse_prekey_message::<P>(bytes)?;
        let header = wire::parse_message::<P>(&message.message)?.header;
        if header.n > MAX_SKIP {
            return Err(Error::Gap);
        }
        Ok(Lookahead { derive: header.n, fits: header.n as usize <= MAX_SKIPPED_KEYS, step: false, fresh: true })
    }

    /// `state`, advanced past a message, in place of the current state or
    /// (`current` false) of the previous one, which then becomes current
    /// and the current one previous.
    fn keep(&mut self, state: State, current: bool) {
        if current {
            self.state = state;
        } else {
            self.previous = Some(std::mem::replace(&mut self.state, state));
        }
    }

    /// Whether a heartbeat is due: a message of the peer's current ratchet
    /// key was the first of it to reach [`HEARTBEAT_AFTER`], and nothing was
    /// sent since.
    pub fn wants_heartbeat(&self) -> bool {
        self.state.heartbeat_due
    }

    /// Whether the session was started over ([`Session::restart`]) and the
    /// peer has not answered the new key exchange yet: the current state
    /// still sends it, the previous one is the state before. Another restart
    /// now would let that previous state go, which the peer may still be
    /// sending under; a host that wants the exchange through sends the
    /// current state's next message, which carries it again.
    pub fn restart_pending(&self) -> bool {
        self.state.pending.is_some() && self.previous.is_some()
    }

    /// The peer's identity public key, in the profile's encoding (X25519
    /// for OMEMO 0.3, Ed25519 as the peer published it for OMEMO 2), for
    /// trust.
    pub fn remote_identity(&self) -> &Key {
        &self.state.remote_identity
    }

    /// The session as bytes for the host to keep: a protobuf of this
    /// module's own field numbers, documented in the function. The secrets
    /// are in it; the host stores it as it stores the store. It wipes
    /// itself when dropped.
    ///
    /// The current state's fields: 1 the peer's identity, 2 the root key,
    /// 3 our ratchet secret (its public half is recomputed), 4 the sending
    /// chain key, 5 its message count, 6 the previous sending chain's, 7
    /// the peer's ratchet key (absent until known), 8 the receiving chain
    /// key, 9 its message count, 10 a skipped key, repeated oldest first (a
    /// message of 1 the ratchet key, 2 the message number, 3 the seed), 11
    /// the pending key exchange (a message of 1 the base key, 2 the
    /// one-time pre-key id if any, 3 the signed pre-key id), 12 the
    /// accepted base key, 13 the messages received since our last send.
    /// Then the session's: 14 the format, [`SESSION_FORMAT`]; 15 the
    /// profile's [`Profile::ID`]; 16 the previous state, if any, a message
    /// of fields 1 to 13; 17 an accepted base key, repeated oldest first.
    /// The keys are 32 raw bytes, the counts varints.
    ///
    /// A record without field 14 is version 1, an older one:
    /// fields 1 to 13 alone, of OMEMO 0.3. [`Session::from_bytes`] reads it
    /// as a session with no previous state whose one accepted base key is
    /// field 12, and `to_bytes` writes it back as version 2.
    ///
    /// Written in one pass into one buffer of [`Session::encoded_len`]
    /// bytes, the nested messages (the previous state, each skipped key) in
    /// place rather than each into a buffer of its own and copied: a
    /// session holding [`MAX_SKIPPED_KEYS`] keys was that many buffers
    /// more, written and wiped at every call the host keeps it after.
    pub fn to_bytes(&self) -> Zeroizing<Vec<u8>> {
        let len = self.encoded_len();
        let mut writer = protobuf::Writer::with_capacity(len);
        self.state.write(&mut writer);
        writer.uint(14, SESSION_FORMAT.into()).uint(15, P::ID.into());
        if let Some(previous) = &self.previous {
            writer.nested(16, previous.encoded_len());
            previous.write(&mut writer);
        }
        for base in &self.accepted {
            writer.bytes(17, base);
        }
        assert_eq!(writer.len(), len, "the record's length as computed");
        writer.finish_secret()
    }

    /// The length of [`Session::to_bytes`], computed without writing it:
    /// what a host asking for the size of the buffer to pass is told.
    pub fn encoded_len(&self) -> usize {
        self.state.encoded_len()
            + protobuf::uint_len(14, SESSION_FORMAT.into())
            + protobuf::uint_len(15, P::ID.into())
            + self.previous.as_ref().map_or(0, |previous| protobuf::bytes_len(16, previous.encoded_len()))
            + self.accepted.iter().map(|base| protobuf::bytes_len(17, base.len())).sum::<usize>()
    }

    /// The inverse of [`Session::to_bytes`], version 1 records included;
    /// anything else, another version or another profile's record among
    /// them, is [`Error::Encoding`].
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, Error> {
        let fields = protobuf::fields(bytes)?;
        let state = State::read(&fields)?;
        let Some(format) = optional_number(&fields, 14)? else {
            // Version 1: OMEMO 0.3's, and nothing but the one state.
            if P::ID != crate::Legacy::ID || [15, 16, 17].iter().any(|number| fields.iter().any(|(n, _)| n == number)) {
                return Err(Error::Encoding);
            }
            let accepted = state.accepted_base.into_iter().collect();
            return Ok(Self::typed(state, None, accepted));
        };
        if format != SESSION_FORMAT || required_number(&fields, 15)? != P::ID {
            return Err(Error::Encoding);
        }
        let previous = protobuf::bytes(&fields, 16)?.map(|entry| State::read(&protobuf::fields(entry)?)).transpose()?;
        let accepted = crate::read_repeated(&fields, 17, |value| match value {
            Value::Bytes(base) => Key::try_from(*base).map_err(|_| Error::Encoding),
            Value::Varint(_) => Err(Error::Encoding),
        })?;
        if accepted.len() > MAX_ACCEPTED_BASES {
            return Err(Error::Encoding);
        }
        Ok(Self::typed(state, previous, accepted))
    }

    /// The profile's [`Profile::ID`].
    pub fn profile(&self) -> u32 {
        P::ID
    }

    /// The states under this session's profile.
    fn typed(state: State, previous: Option<State>, accepted: Vec<Key>) -> Self {
        Session { state, previous, accepted, profile: PhantomData }
    }
}

/// A session of either profile, for a host (the C ABI) that holds both
/// kinds under one handle type: every call goes to the session's own.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AnySession {
    /// An OMEMO 0.3 session.
    Legacy(Session<crate::Legacy>),
    /// An OMEMO 2 session.
    V2(Session<crate::V2>),
    /// A PQ-OMEMO2 session (feature `pq`).
    #[cfg(feature = "pq")]
    Pq(crate::pq::session::PqSession),
}

/// `$body` with `$s` the session inside `$any`, whichever profile it is.
macro_rules! each {
    ($any:expr, $s:ident => $body:expr) => {
        match $any {
            AnySession::Legacy($s) => $body,
            AnySession::V2($s) => $body,
            #[cfg(feature = "pq")]
            AnySession::Pq($s) => $body,
        }
    };
}

/// The host's clock in seconds, for PQ-OMEMO2's pending key exchanges.
#[cfg(feature = "pq")]
fn now() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |since| since.as_secs())
}

impl AnySession {
    /// [`Session::initiate`] under the profile numbered `profile`
    /// ([`Error::Encoding`] for a number no profile has).
    /// A PQ-OMEMO2 session takes its whole bundle
    /// ([`crate::pq::session::PqSession::initiate`]): under its number this
    /// is [`Error::Encoding`] too.
    pub fn initiate(profile: u32, store: &Store, bundle: &PeerBundle) -> Result<Self, Error> {
        match profile {
            crate::Legacy::ID => Ok(AnySession::Legacy(Session::initiate(store, bundle)?)),
            crate::V2::ID => Ok(AnySession::V2(Session::initiate(store, bundle)?)),
            _ => Err(Error::Encoding),
        }
    }

    /// [`Session::accept`] under the profile numbered `profile`.
    pub fn accept(profile: u32, store: &mut Store, prekey_message: &[u8]) -> Result<(Self, Unwrapped), Error> {
        Self::accept_used(profile, store, prekey_message).map(|(session, unwrapped, _)| (session, unwrapped))
    }

    /// [`AnySession::accept`], and the one-time KEM pre-key a PQ-OMEMO2 key
    /// exchange consumed (none under the other profiles).
    pub fn accept_used(profile: u32, store: &mut Store, prekey_message: &[u8]) -> Result<(Self, Unwrapped, Option<u32>), Error> {
        match profile {
            crate::Legacy::ID => Session::accept(store, prekey_message).map(|(s, u)| (AnySession::Legacy(s), u, None)),
            crate::V2::ID => Session::accept(store, prekey_message).map(|(s, u)| (AnySession::V2(s), u, None)),
            #[cfg(feature = "pq")]
            crate::pq::ID => crate::pq::session::PqSession::accept(store, prekey_message).map(|(s, u, used)| (AnySession::Pq(s), u, used.kem_prekey)),
            _ => Err(Error::Encoding),
        }
    }

    /// [`Session::from_bytes`] under the profile the record names
    /// ([`record_profile`]).
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, Error> {
        match record_profile(bytes)? {
            crate::Legacy::ID => Ok(AnySession::Legacy(Session::from_bytes(bytes)?)),
            crate::V2::ID => Ok(AnySession::V2(Session::from_bytes(bytes)?)),
            #[cfg(feature = "pq")]
            crate::pq::ID => Ok(AnySession::Pq(crate::pq::session::PqSession::from_bytes(bytes)?)),
            _ => Err(Error::Encoding),
        }
    }

    /// [`Session::restart`]; a PQ-OMEMO2 session restarts from its whole
    /// bundle ([`crate::pq::session::PqSession::restart`]): [`Error::Encoding`].
    pub fn restart(&mut self, store: &Store, bundle: &PeerBundle) -> Result<(), Error> {
        match self {
            AnySession::Legacy(s) => s.restart(store, bundle),
            AnySession::V2(s) => s.restart(store, bundle),
            #[cfg(feature = "pq")]
            AnySession::Pq(_) => Err(Error::Encoding),
        }
    }

    /// [`Session::encrypt_key`]; a PQ-OMEMO2 session's pending key exchange
    /// ages by the system clock.
    pub fn encrypt_key(&mut self, store: &Store, key_material: &[u8]) -> Result<(Vec<u8>, bool), Error> {
        match self {
            AnySession::Legacy(s) => s.encrypt_key(store, key_material),
            AnySession::V2(s) => s.encrypt_key(store, key_material),
            #[cfg(feature = "pq")]
            AnySession::Pq(s) => s.encrypt_key(key_material, now()),
        }
    }

    /// [`Session::decrypt_key`].
    pub fn decrypt_key(&mut self, store: &mut Store, bytes: &[u8], prekey: bool) -> Result<Unwrapped, Error> {
        self.decrypt_key_used(store, bytes, prekey).map(|(unwrapped, _)| unwrapped)
    }

    /// [`AnySession::decrypt_key`], and the one-time KEM pre-key a
    /// PQ-OMEMO2 key exchange consumed.
    pub fn decrypt_key_used(&mut self, store: &mut Store, bytes: &[u8], prekey: bool) -> Result<(Unwrapped, Option<u32>), Error> {
        match self {
            AnySession::Legacy(s) => s.decrypt_key(store, bytes, prekey).map(|u| (u, None)),
            AnySession::V2(s) => s.decrypt_key(store, bytes, prekey).map(|u| (u, None)),
            #[cfg(feature = "pq")]
            AnySession::Pq(s) => s.decrypt_key(store, bytes, prekey).map(|(u, used)| (u, used.kem_prekey)),
        }
    }

    /// [`Session::lookahead`].
    pub fn lookahead(&self, bytes: &[u8], prekey: bool) -> Result<Lookahead, Error> {
        each!(self, s => s.lookahead(bytes, prekey))
    }

    /// [`Session::lookahead_fresh`] under the profile numbered `profile`.
    pub fn lookahead_fresh(profile: u32, bytes: &[u8]) -> Result<Lookahead, Error> {
        match profile {
            crate::Legacy::ID => Session::<crate::Legacy>::lookahead_fresh(bytes),
            crate::V2::ID => Session::<crate::V2>::lookahead_fresh(bytes),
            #[cfg(feature = "pq")]
            crate::pq::ID => crate::pq::session::PqSession::lookahead_fresh(bytes),
            _ => Err(Error::Encoding),
        }
    }

    /// [`Session::wants_heartbeat`].
    pub fn wants_heartbeat(&self) -> bool {
        each!(self, s => s.wants_heartbeat())
    }

    /// [`Session::restart_pending`].
    pub fn restart_pending(&self) -> bool {
        each!(self, s => s.restart_pending())
    }

    /// [`Session::remote_identity`], in the session's profile's encoding.
    pub fn remote_identity(&self) -> &Key {
        each!(self, s => s.remote_identity())
    }

    /// [`Session::to_bytes`].
    pub fn to_bytes(&self) -> Zeroizing<Vec<u8>> {
        each!(self, s => s.to_bytes())
    }

    /// [`Session::encoded_len`].
    pub fn encoded_len(&self) -> usize {
        each!(self, s => s.encoded_len())
    }

    /// [`Session::profile`].
    pub fn profile(&self) -> u32 {
        each!(self, s => s.profile())
    }
}

/// The [`Profile::ID`] of a record [`Session::to_bytes`] wrote, so that a
/// host holding records of either profile knows which `from_bytes` to read
/// it with: field 15, or OMEMO 0.3's for a version 1 record (no field 14).
/// Only the session's own fields are looked at; `from_bytes` checks the rest.
pub fn record_profile(bytes: &[u8]) -> Result<u32, Error> {
    let fields = protobuf::fields(bytes)?;
    match optional_number(&fields, 14)? {
        None => Ok(crate::Legacy::ID),
        Some(_) => required_number(&fields, 15),
    }
}

impl State {
    /// Fields 1 to 13 of [`Session::to_bytes`] into `writer`.
    fn write(&self, writer: &mut protobuf::Writer) {
        let state = self;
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
            // In place: no buffer of its own holding the seed.
            writer.nested(10, skipped.encoded_len());
            writer.bytes(1, &skipped.dh).uint(2, skipped.n.into()).bytes(3, &skipped.seed);
        }
        if let Some(pending) = &state.pending {
            writer.nested(11, pending.encoded_len());
            writer.bytes(1, &pending.base).uint(3, pending.signed_prekey_id.into());
            if let Some(id) = pending.prekey_id {
                writer.uint(2, id.into());
            }
        }
        if let Some(base) = &state.accepted_base {
            writer.bytes(12, base);
        }
    }

    /// What [`State::write`] writes, in bytes.
    fn encoded_len(&self) -> usize {
        use protobuf::{bytes_len, uint_len};
        bytes_len(1, self.remote_identity.len())
            + bytes_len(2, self.root.len())
            + bytes_len(3, self.ratchet.secret.len())
            + bytes_len(4, self.sending.len())
            + uint_len(5, self.sent.into())
            + uint_len(6, self.previous_sent.into())
            + bytes_len(8, self.receiving.len())
            + uint_len(9, self.received.into())
            + uint_len(13, self.since_sent.into())
            + self.their_ratchet.as_ref().map_or(0, |key| bytes_len(7, key.len()))
            + self.skipped.iter().map(|skipped| bytes_len(10, skipped.encoded_len())).sum::<usize>()
            + self.pending.as_ref().map_or(0, |pending| bytes_len(11, pending.encoded_len()))
            + self.accepted_base.as_ref().map_or(0, |key| bytes_len(12, key.len()))
    }

    /// Fields 1 to 13 of [`Session::to_bytes`] out of `fields`.
    fn read(fields: &[(u32, Value<'_>)]) -> Result<Self, Error> {
        let skipped = crate::read_repeated(fields, 10, |value| {
            let Value::Bytes(entry) = value else { return Err(Error::Encoding) };
            let entry = protobuf::fields(entry)?;
            Ok(SkippedKey { dh: required_key(&entry, 1)?, n: required_number(&entry, 2)?, seed: required_key(&entry, 3)? })
        })?;
        let pending = protobuf::bytes(fields, 11)?
            .map(|entry| {
                let entry = protobuf::fields(entry)?;
                Ok::<_, Error>(Pending {
                    base: required_key(&entry, 1)?,
                    prekey_id: optional_number(&entry, 2)?,
                    signed_prekey_id: required_number(&entry, 3)?,
                })
            })
            .transpose()?;
        // What to_bytes never writes: more skipped keys than are kept, a
        // count of keys received with no chain to receive on, a pending key
        // exchange of ours beside an accepted one of theirs.
        let state = State {
            remote_identity: required_key(fields, 1)?,
            root: required_key(fields, 2)?,
            ratchet: KeyPair::from_secret(required_key(fields, 3)?),
            sending: required_key(fields, 4)?,
            sent: required_number(fields, 5)?,
            previous_sent: required_number(fields, 6)?,
            their_ratchet: optional_key(fields, 7)?,
            receiving: required_key(fields, 8)?,
            received: required_number(fields, 9)?,
            skipped,
            pending,
            accepted_base: optional_key(fields, 12)?,
            since_sent: required_number(fields, 13)?,
            heartbeat_due: false,
        };
        if state.skipped.len() > MAX_SKIPPED_KEYS
            || (state.received > 0 && state.their_ratchet.is_none())
            || (state.pending.is_some() && state.accepted_base.is_some())
        {
            return Err(Error::Encoding);
        }
        Ok(state)
    }

    /// X3DH as Alice, against the peer's bundle.
    fn initiate<P: Profile>(store: &Store, bundle: &PeerBundle) -> Result<Self, Error> {
        let signed_prekey = bundle.signed_prekey.1;
        P::verify(&bundle.identity, &wire::encode_key::<P>(&signed_prekey), &bundle.signature)?;
        State::initiate_with::<P>(store.identity(), bundle, KeyPair::generate()?, KeyPair::generate()?)
    }

    /// X3DH as Alice with the base pair and first ratchet pair given, the
    /// bundle's signature taken as checked: [`State::initiate`]'s body, and
    /// what the known-answer tests drive.
    fn initiate_with<P: Profile>(identity: &KeyPair, bundle: &PeerBundle, base: KeyPair, ratchet: KeyPair) -> Result<Self, Error> {
        let (signed_prekey_id, signed_prekey) = bundle.signed_prekey;
        // Room for all four at once: a push past the capacity would free
        // the first three unwiped.
        let mut agreements = Zeroizing::new(Vec::with_capacity(4));
        agreements.push(dh(&identity.secret, &signed_prekey)?);
        agreements.push(dh(&base.secret, &P::agreement_key(&bundle.identity)?)?);
        agreements.push(dh(&base.secret, &signed_prekey)?);
        if let Some((_, prekey)) = &bundle.prekey {
            agreements.push(dh(&base.secret, prekey)?);
        }
        let (root, chain) = x3dh::<P>(&agreements)?;
        // libsignal's Alice: the X3DH chain receives under the signed
        // pre-key, and a ratchet pair of her own, not the base key as
        // picomemo has it, sends.
        let mut state = State::fresh(bundle.identity, root, ratchet);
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
        let signed = store.signed_prekey(message.signed_prekey_id).ok_or(Error::Prekey)?.clone();
        let prekey = match message.prekey_id {
            // A pre-key held as spent (the host's catch-up, XEP-0384 §6)
            // opens one key exchange per base key.
            Some(id) => Some(store.take_prekey_for(id, message.signed_prekey_id, &message.base)?),
            // Nothing is consumed, so the store remembers the base key
            // instead, for as long as the signed pre-key lives.
            None => {
                store.note_accepted_base(message.signed_prekey_id, &message.base)?;
                None
            }
        };
        let identity = store.identity();
        let mut agreements = Zeroizing::new(Vec::with_capacity(4));
        agreements.push(dh(&signed.secret, &P::agreement_key(&message.identity)?)?);
        agreements.push(dh(&identity.secret, &message.base)?);
        agreements.push(dh(&signed.secret, &message.base)?);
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
            heartbeat_due: false,
        }
    }

    /// A state accepted from `message` now, with what it unwrapped and the
    /// store with the one-time pre-key consumed (or the base key noted), for
    /// the caller to keep, so a failure leaves it its own.
    fn accept<P: Profile>(store: &Store, message: &PreKeyMessage) -> Result<(Self, Store, Unwrapped), Error> {
        let mut store = store.clone();
        let mut state = State::respond::<P>(&mut store, message)?;
        let key_material = state.receive::<P>(&P::identity_key(store.identity()), &message.message)?;
        Ok((state, store, Unwrapped { key_material, used_prekey: message.prekey_id }))
    }

    /// RatchetEncrypt: the sending chain stepped once for a message, which
    /// carries the key exchange while it is pending.
    fn send<P: Profile>(&mut self, our_identity: &Key, key_material: &[u8]) -> Result<(Vec<u8>, bool), Error> {
        // A counter at its end refuses (a peer's forged one, or a chain
        // 2^32 messages long) rather than wrapping.
        let sent = self.sent.checked_add(1).ok_or(Error::State)?;
        let (seed, sending) = chain_step(&self.sending);
        let keys = message_keys::<P>(&seed)?;
        let ciphertext = aes::encrypt(Mode::CbcPkcs7, &keys[..32], &iv(&keys), key_material).map_err(crypto)?;
        let header = Header { dh: self.ratchet.public, n: self.sent, pn: self.previous_sent };
        let (first, second) = self.mac_order::<P>(our_identity, &self.remote_identity, true);
        let message = wire::encode_message::<P>(&header, &ciphertext, &Zeroizing::new(key(&keys[32..64])), first, second);
        self.sending = *sending;
        self.sent = sent;
        self.since_sent = 0;
        self.heartbeat_due = false;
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
        self.receive_from::<P>(our_identity, bytes, false)
    }

    /// [`State::receive`] for the message inside a repeat of the key
    /// exchange this state was accepted from (`repeat`): the initiator
    /// sends those only on its first chain, so one under another ratchet
    /// key than the peer's current one, and not among the skipped keys, is
    /// a replay from a chain this state has left, [`Error::State`], rather
    /// than a ratchet step to try.
    fn receive_from<P: Profile>(&mut self, our_identity: &Key, bytes: &[u8], repeat: bool) -> Result<Zeroizing<Vec<u8>>, Error> {
        let message = wire::parse_message::<P>(bytes)?;
        let Header { dh: their_ratchet, n, pn } = message.header;
        // The first message of this ratchet key to reach the heartbeat's
        // counter: none before it on the chain did (keys derived so far, 0
        // for a new chain), and it is not a late one from the skipped keys.
        let mut heartbeat_due = false;
        let seed = match self.take_skipped(&their_ratchet, n) {
            Some(seed) => seed,
            None => {
                let before = if self.their_ratchet == Some(their_ratchet) { self.received } else { 0 };
                heartbeat_due = n.saturating_add(1) >= HEARTBEAT_AFTER && before < HEARTBEAT_AFTER;
                if repeat && self.their_ratchet.is_some_and(|current| current != their_ratchet) {
                    return Err(Error::State);
                }
                if self.their_ratchet != Some(their_ratchet) {
                    self.skip(pn)?;
                    self.dh_ratchet::<P>(their_ratchet)?;
                } else if n < self.received {
                    // Behind the chain and not among the skipped keys:
                    // unwrapped before, or dropped as too old.
                    return Err(Error::State);
                }
                self.skip(n)?;
                self.next_receiving_seed()?
            }
        };
        let keys = message_keys::<P>(&seed)?;
        let (first, second) = self.mac_order::<P>(&self.remote_identity, our_identity, false);
        let mac = wire::mac::<P>(&Zeroizing::new(key(&keys[32..64])), first, second, &message.signed);
        if !tacky_crypto::ct_eq(&mac, &message.mac) {
            return Err(Error::Crypto);
        }
        let key_material = Zeroizing::new(aes::decrypt(Mode::CbcPkcs7, &keys[..32], &iv(&keys), &message.ciphertext).map_err(crypto)?);
        // The peer has the session: our messages need not carry the key
        // exchange any longer.
        self.pending = None;
        self.since_sent = self.since_sent.saturating_add(1);
        // Due until we send; a new ratchet key of the peer's (it has read
        // something of ours) answers it too (dh_ratchet).
        self.heartbeat_due |= heartbeat_due;
        Ok(key_material)
    }

    /// The identity keys in the order a message's MAC binds them, given its
    /// `sender` and `receiver` and whether we send it: OMEMO 0.3 puts the
    /// sender first (libsignal's MAC); OMEMO 2 binds XEP-0384's associated
    /// data, AD = IK_A ‖ IK_B, the initiator's key first whichever way the
    /// message goes, as python-twomemo and libomemo-c (Kaidan, Dino) do.
    /// picomemo's OMEMO 2 build puts the sender first there too, and so
    /// fails our replies when it initiated and we fail its when we did. We
    /// are the initiator when the state was not accepted from a key
    /// exchange.
    fn mac_order<'a, P: Profile>(&self, sender: &'a Key, receiver: &'a Key, we_send: bool) -> (&'a Key, &'a Key) {
        let we_initiated = self.accepted_base.is_none();
        if !P::AD_INITIATOR_FIRST || we_initiated == we_send { (sender, receiver) } else { (receiver, sender) }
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
        self.heartbeat_due = false;
        self.their_ratchet = Some(their_ratchet);
        self.receiving = self.root_step::<P>(&their_ratchet)?;
        self.ratchet = KeyPair::generate()?;
        self.sending = self.root_step::<P>(&their_ratchet)?;
        Ok(())
    }

    /// SkipMessageKeys: the receiving chain's keys up to message `until`,
    /// kept for messages still on their way. Nothing without a receiving
    /// chain; [`Error::Gap`] past [`MAX_SKIP`], so a forged counter
    /// cannot make us derive without end.
    fn skip(&mut self, until: u32) -> Result<(), Error> {
        let Some(dh) = self.their_ratchet else { return Ok(()) };
        if until.saturating_sub(self.received) > MAX_SKIP {
            return Err(Error::Gap);
        }
        // Room first: the state is a clone whose vector is full, and a
        // push past it would free every seed in it unwiped.
        crate::reserve_wiped(&mut self.skipped, until.saturating_sub(self.received) as usize);
        while self.received < until {
            let n = self.received;
            let seed = self.next_receiving_seed()?;
            self.skipped.push(SkippedKey { dh, n, seed: *seed });
        }
        let excess = self.skipped.len().saturating_sub(MAX_SKIPPED_KEYS);
        self.skipped.drain(..excess);
        Ok(())
    }

    /// What [`State::receive_from`] of a message with `header` would
    /// derive and keep on this state ([`Session::lookahead`]): nothing for
    /// a key kept already; the counters up to the message's on the current
    /// chain; for another ratchet key the rest of the current chain to
    /// `pn` and the new chain to `n` (a repeat of the key exchange takes no
    /// step: [`Error::State`], as the unwrap says). [`Error::Gap`] where
    /// [`State::skip`] would refuse.
    fn lookahead(&self, header: &Header, repeat: bool) -> Result<Lookahead, Error> {
        let Header { dh, n, pn } = *header;
        let mut out = Lookahead { derive: 0, fits: true, step: false, fresh: false };
        if self.skipped.iter().any(|skipped| skipped.dh == dh && skipped.n == n) {
            return Ok(out);
        }
        if self.their_ratchet == Some(dh) {
            if n > self.received {
                out.derive = n - self.received;
            }
        } else {
            if repeat && self.their_ratchet.is_some() {
                return Err(Error::State);
            }
            out.step = true;
            if self.their_ratchet.is_some() {
                out.derive = pn.saturating_sub(self.received);
            }
            if out.derive > MAX_SKIP || n > MAX_SKIP {
                return Err(Error::Gap);
            }
            out.derive = out.derive.saturating_add(n);
        }
        if out.derive > MAX_SKIP && !out.step {
            return Err(Error::Gap);
        }
        out.fits = self.skipped.len().saturating_add(out.derive as usize) <= MAX_SKIPPED_KEYS;
        Ok(out)
    }

    /// The skipped key for message `n` under ratchet key `dh`, removed: a
    /// key opens one message.
    fn take_skipped(&mut self, dh: &Key, n: u32) -> Option<Zeroizing<Key>> {
        let index = self.skipped.iter().position(|skipped| skipped.dh == *dh && skipped.n == n)?;
        Some(Zeroizing::new(self.skipped.remove(index).seed))
    }

    /// The receiving chain stepped once; the step's message key seed.
    /// [`Error::State`] at the end of the counter: a wrapped count would
    /// let a message behind the chain read as ahead of it.
    fn next_receiving_seed(&mut self) -> Result<Zeroizing<Key>, Error> {
        let received = self.received.checked_add(1).ok_or(Error::State)?;
        let (seed, receiving) = chain_step(&self.receiving);
        self.receiving = *receiving;
        self.received = received;
        Ok(seed)
    }
}

/// X3DH's KDF: 32 bytes of 0xFF (the specification's F, which keeps the
/// input off any valid curve point) and the agreements, into the root key
/// and the first chain key.
fn x3dh<P: Profile>(agreements: &[Key]) -> Result<(Key, Key), Error> {
    let mut master = Zeroizing::new(Vec::with_capacity(32 * (1 + agreements.len())));
    master.extend([0xFF; 32]);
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
fn chain_step(chain: &Key) -> (Zeroizing<Key>, Zeroizing<Key>) {
    let seed = Zeroizing::new(hash::hmac(Hash::Sha256, chain, &[1]));
    let next = Zeroizing::new(hash::hmac(Hash::Sha256, chain, &[2]));
    (Zeroizing::new(key(&seed)), Zeroizing::new(key(&next)))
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
                assert_eq!(Omemo::accept(&mut bob.clone(), &first).unwrap_err(), Error::Prekey, "and cannot be used again");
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

    // XEP-0384 §6: two senders that fetched one bundle and picked the same
    // one-time pre-key, read in the archive's catch-up. Without the hold
    // the second is lost (a second OMEMO contact's whole backlog
    // unreadable, crypto); held, both open, a
    // repeat of either key exchange is still refused, and once the hold
    // ends the pre-key is gone for good.
    #[test]
    fn a_prekey_two_senders_picked_opens_for_both_while_held() {
        for hold in [false, true] {
            let mut bob = Store::generate().unwrap();
            let bundle = bundle_of(&bob, true);
            let (carol, dave) = (Store::generate().unwrap(), Store::generate().unwrap());
            let (first, _) = Omemo::initiate(&carol, &bundle).unwrap().encrypt_key(&carol, b"carol").unwrap();
            let (second, _) = Omemo::initiate(&dave, &bundle).unwrap().encrypt_key(&dave, b"dave").unwrap();
            assert!(!bob.hold_spent_prekeys(hold));
            let (_, unwrapped) = Omemo::accept(&mut bob, &first).unwrap();
            assert_eq!(unwrapped.used_prekey, bundle.prekey.map(|(id, _)| id));
            assert!(bob.bundle().prekeys.iter().all(|(id, _)| Some(*id) != unwrapped.used_prekey), "out of the bundle");
            if !hold {
                assert_eq!(Omemo::accept(&mut bob, &second).unwrap_err(), Error::Prekey);
                continue;
            }
            let (_, unwrapped) = Omemo::accept(&mut bob, &second).unwrap();
            assert_eq!(*unwrapped.key_material, b"dave");
            assert_eq!(Omemo::accept(&mut bob.clone(), &first).unwrap_err(), Error::State, "a replay");
            let mut kept = Store::from_bytes(&bob.to_bytes()).unwrap();
            assert_eq!(kept.spent_prekeys(), 1, "kept in the record");
            assert!(bob.hold_spent_prekeys(false));
            assert_eq!(bob.spent_prekeys(), 0);
            let third = Store::generate().unwrap();
            let (late, _) = Omemo::initiate(&third, &bundle).unwrap().encrypt_key(&third, b"late").unwrap();
            assert_eq!(Omemo::accept(&mut bob, &late).unwrap_err(), Error::Prekey, "released");
            assert_eq!(*Omemo::accept(&mut kept, &late).unwrap().1.key_material, b"late", "a record read back still holds it");
            assert_eq!(kept.spent_prekeys(), 1);
        }
    }

    // Each spent pre-key its own deadline (FR13 C5): the host wipes one
    // whose hold ran out, the others still open their second sender.
    #[test]
    fn a_held_prekey_wiped_alone_leaves_the_others_held() {
        let mut bob = Store::generate().unwrap();
        let bundle = bundle_of(&bob, true);
        let second_prekey = bob.bundle().prekeys[1];
        let other = PeerBundle { prekey: Some(second_prekey), ..bundle.clone() };
        assert!(!bob.hold_spent_prekeys(true));
        let send = |bundle: &PeerBundle, text: &[u8]| {
            let sender = Store::generate().unwrap();
            Omemo::initiate(&sender, bundle).unwrap().encrypt_key(&sender, text).unwrap().0
        };
        Omemo::accept(&mut bob, &send(&bundle, b"one")).unwrap();
        Omemo::accept(&mut bob, &send(&other, b"two")).unwrap();
        let (first, second) = (bundle.prekey.unwrap().0, second_prekey.0);
        assert_eq!(bob.spent_prekey_ids(), vec![first, second], "oldest first");
        assert!(bob.wipe_spent_prekey(first));
        assert!(!bob.wipe_spent_prekey(first), "gone already");
        assert_eq!(bob.spent_prekey_ids(), vec![second]);
        assert_eq!(Omemo::accept(&mut bob, &send(&bundle, b"three")).unwrap_err(), Error::Prekey, "wiped");
        assert_eq!(*Omemo::accept(&mut bob, &send(&other, b"four")).unwrap().1.key_material, b"four", "still held");
        assert_eq!(Store::from_bytes(&bob.to_bytes()).unwrap().spent_prekey_ids(), vec![second], "the record keeps the rest");
    }

    // A pre-key id past 127 (an implementation reading ids as a signed byte
    // finds no key for it): the id crosses the wire and the store as a u32
    // varint.
    #[test]
    fn a_prekey_id_past_a_byte_is_found_and_consumed() {
        for first in [128, 255, 256, 70_000, (1 << 24) + 5, (1 << 31) + 7, u32::MAX - 200] {
            let alice = Store::generate().unwrap();
            let mut bob = Store::generate().unwrap();
            bob.renumber_prekeys(first).unwrap();
            let bundle = bundle_of(&bob, true);
            assert_eq!(bundle.prekey.unwrap().0, first);
            let mut a = Omemo::initiate(&alice, &bundle).unwrap();
            let (message, _) = a.encrypt_key(&alice, b"wide").unwrap();
            let mut bob = Store::from_bytes(&bob.to_bytes()).unwrap();
            let (_, unwrapped) = Omemo::accept(&mut bob, &message).unwrap();
            assert_eq!(unwrapped.used_prekey, Some(first), "pre-key {first}");
            assert!(bob.bundle().prekeys.iter().all(|(id, _)| *id != first), "consumed");
        }
    }

    /// [`Session::to_bytes`] as the nested writer wrote it: each
    /// nested message (a skipped key, the pending exchange, the previous
    /// state) into a writer of its own, then copied in. The one-pass
    /// writing must give these bytes exactly.
    fn to_bytes_nested(session: &Omemo) -> Vec<u8> {
        fn state(state: &State, writer: &mut protobuf::Writer) {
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
        }
        let mut writer = protobuf::Writer::new();
        state(&session.state, &mut writer);
        writer.uint(14, SESSION_FORMAT.into()).uint(15, Legacy::ID.into());
        if let Some(previous) = &session.previous {
            let mut entry = protobuf::Writer::new();
            state(previous, &mut entry);
            writer.bytes(16, &entry.finish_secret());
        }
        for base in &session.accepted {
            writer.bytes(17, base);
        }
        writer.finish()
    }

    /// The record written in one pass is the record written before, byte
    /// for byte, and its length is known before it is written: with
    /// skipped keys up to the cap (message numbers past one and two varint
    /// bytes), a pending key exchange, a previous state and accepted base
    /// keys.
    #[test]
    fn the_record_written_in_one_pass_is_the_record_written_before() {
        let check = |s: &Omemo| {
            let bytes = s.to_bytes();
            assert_eq!(s.encoded_len(), bytes.len());
            assert_eq!(*bytes, to_bytes_nested(s));
            assert_eq!(Omemo::from_bytes(&bytes).unwrap().to_bytes(), bytes);
        };
        let (mut alice, mut a, mut bob, mut b) = started();
        check(&a);
        check(&b);
        deliver(&bob, &mut b, &mut alice, &mut a, b"reply");
        // Skipped keys numbered past 127 and 16383, up to the cap.
        let mut last = Vec::new();
        for i in 0..MAX_SKIPPED_KEYS as u32 + 20 {
            last = a.encrypt_key(&alice, &i.to_be_bytes()).unwrap().0;
        }
        b.decrypt_key(&mut bob, &last, false).unwrap();
        assert_eq!(b.state.skipped.len(), MAX_SKIPPED_KEYS);
        check(&b);
        // A restart: a pending exchange, a previous state with its keys.
        b.restart(&bob, &bundle_of(&alice, true)).unwrap();
        assert!(b.previous.as_ref().is_some_and(|p| p.skipped.len() == MAX_SKIPPED_KEYS));
        check(&b);
        b.restart(&bob, &bundle_of(&alice, false)).unwrap();
        check(&b);
        let mut at = AnySession::Legacy(b.clone());
        assert_eq!(at.encoded_len(), at.to_bytes().len());
        at = AnySession::from_bytes(&at.to_bytes()).unwrap();
        assert_eq!(at, AnySession::Legacy(b));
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

        // And after the session has been put away and taken out again.
        let (again, _) = a.encrypt_key(&alice, b"once more").unwrap();
        b.decrypt_key(&mut bob, &again, false).unwrap();
        let mut restored = Omemo::from_bytes(&b.to_bytes()).unwrap();
        let before = restored.to_bytes();
        assert_eq!(restored.decrypt_key(&mut bob, &again, false).unwrap_err(), Error::State);
        assert_eq!(restored.to_bytes(), before);
        // A message opened from a skipped key, and a pre-key message after
        // a restart: replay_of_a_message_opened_from_a_skipped_key_is_refused
        // and a_replayed_prekey_message_without_a_prekey_is_refused.
    }

    #[test]
    fn a_replayed_prekey_message_after_the_ratchet_moved_on_is_state() {
        let mut alice = Store::generate().unwrap();
        let mut bob = Store::generate().unwrap();
        let mut a = Omemo::initiate(&alice, &bundle_of(&bob, true)).unwrap();
        let (first, _) = a.encrypt_key(&alice, b"first").unwrap();
        let (mut b, _) = Omemo::accept(&mut bob, &first).unwrap();
        deliver(&bob, &mut b, &mut alice, &mut a, b"reply");
        deliver(&alice, &mut a, &mut bob, &mut b, b"on a new chain");
        // The exchange is the session's own, but its chain is left: not a
        // ratchet step to try (which would be Crypto), a replay.
        let before = b.to_bytes();
        assert_eq!(b.decrypt_key(&mut bob, &first, true).unwrap_err(), Error::State);
        assert_eq!(b.to_bytes(), before);
    }

    #[test]
    fn replay_of_a_message_opened_from_a_skipped_key_is_refused() {
        let (alice, mut a, mut bob, mut b) = established();
        let sent: Vec<_> = (0..2).map(|i| a.encrypt_key(&alice, &[i]).unwrap().0).collect();
        b.decrypt_key(&mut bob, &sent[1], false).unwrap();
        assert_eq!(*b.decrypt_key(&mut bob, &sent[0], false).unwrap().key_material, [0], "late, from its skipped key");
        let before = b.to_bytes();
        for message in &sent {
            assert_eq!(b.decrypt_key(&mut bob, message, false).unwrap_err(), Error::State);
            assert_eq!(b.to_bytes(), before);
        }
    }

    #[test]
    fn a_gap_past_max_skip_in_the_previous_chain_is_refused() {
        let (mut alice, mut a, mut bob, mut b) = established();
        deliver(&alice, &mut a, &mut bob, &mut b, b"seen");
        for _ in 0..MAX_SKIP + 2 {
            a.encrypt_key(&alice, b"never delivered").unwrap();
        }
        // Alice ratchets on Bob's answer; her next message says her last
        // chain was MAX_SKIP + 3 long, of which Bob has seen one.
        deliver(&bob, &mut b, &mut alice, &mut a, b"answer");
        let (next, _) = a.encrypt_key(&alice, b"new chain").unwrap();
        assert_eq!(wire::parse_message::<Legacy>(&next).unwrap().header.pn, MAX_SKIP + 3);
        let before = b.to_bytes();
        assert_eq!(b.decrypt_key(&mut bob, &next, false).unwrap_err(), Error::Gap);
        assert_eq!(b.to_bytes(), before);
    }

    #[test]
    fn lookahead_counts_the_keys_an_out_of_order_unwrap_keeps_and_changes_nothing() {
        let (alice, mut a, mut bob, mut b) = established();
        deliver(&alice, &mut a, &mut bob, &mut b, b"on the chain");
        let sent: Vec<_> = (0..5).map(|_| a.encrypt_key(&alice, b"k").unwrap().0).collect();
        let before = b.to_bytes();
        assert_eq!(b.lookahead(&sent[4], false).unwrap(), Lookahead { derive: 4, fits: true, step: false, fresh: false });
        assert_eq!(b.lookahead(&sent[0], false).unwrap(), Lookahead { derive: 0, fits: true, step: false, fresh: false });
        assert_eq!(b.to_bytes(), before, "a lookahead derives nothing");
        b.decrypt_key(&mut bob, &sent[4], false).unwrap();
        assert_eq!(b.state.skipped.len(), 4);
        // Kept already: nothing more to derive. Behind the chain and not
        // kept: nothing either (the unwrap refuses it).
        assert_eq!(b.lookahead(&sent[0], false).unwrap().derive, 0);
        assert_eq!(b.lookahead(&sent[4], false).unwrap().derive, 0);
        assert_eq!(b.decrypt_key(&mut bob, &sent[4], false).unwrap_err(), Error::State);
        assert_eq!(b.lookahead(b"\xff", false).unwrap_err(), Error::Encoding);
    }

    #[test]
    fn lookahead_of_a_ratchet_step_counts_the_rest_of_the_chain_it_leaves() {
        let (mut alice, mut a, mut bob, mut b) = established();
        deliver(&alice, &mut a, &mut bob, &mut b, b"seen");
        for _ in 0..3 {
            a.encrypt_key(&alice, b"not yet seen").unwrap();
        }
        deliver(&bob, &mut b, &mut alice, &mut a, b"answer");
        let next: Vec<_> = (0..2).map(|_| a.encrypt_key(&alice, b"new chain").unwrap().0).collect();
        assert_eq!(b.lookahead(&next[1], false).unwrap(), Lookahead { derive: 3 + 1, fits: true, step: true, fresh: false });
        b.decrypt_key(&mut bob, &next[1], false).unwrap();
        assert_eq!(b.state.skipped.len(), 4);
    }

    #[test]
    fn lookahead_says_when_the_kept_keys_would_not_fit_and_when_the_gap_is_refused() {
        let (alice, mut a, mut bob, mut b) = established();
        deliver(&alice, &mut a, &mut bob, &mut b, b"on the chain");
        let sent: Vec<_> = (0..MAX_SKIP + 2).map(|_| a.encrypt_key(&alice, b"k").unwrap().0).collect();
        let at = |n: usize| b.lookahead(&sent[n], false);
        assert_eq!(at(MAX_SKIPPED_KEYS).unwrap(), Lookahead { derive: MAX_SKIPPED_KEYS as u32, fits: true, step: false, fresh: false });
        assert_eq!(at(MAX_SKIPPED_KEYS + 1).unwrap(), Lookahead { derive: MAX_SKIPPED_KEYS as u32 + 1, fits: false, step: false, fresh: false });
        assert_eq!(at(MAX_SKIP as usize).unwrap().derive, MAX_SKIP);
        assert_eq!(at(MAX_SKIP as usize + 1).unwrap_err(), Error::Gap);
        // Kept keys count against the room left.
        b.decrypt_key(&mut bob, &sent[600], false).unwrap();
        assert_eq!(b.state.skipped.len(), 600);
        assert!(b.lookahead(&sent[1001], false).unwrap().fits, "600 kept + 400 more");
        assert!(!b.lookahead(&sent[1002], false).unwrap().fits, "600 kept + 401 more");
    }

    #[test]
    fn lookahead_of_a_key_exchange_tells_a_repeat_from_a_fresh_one_and_a_replay() {
        let (alice, mut a, bob, b) = started();
        // Alice has not heard back: her messages repeat the exchange.
        let sent: Vec<_> = (0..3).map(|_| a.encrypt_key(&alice, b"again").unwrap().0).collect();
        // Bob read the first message, counter 0: the fourth is 3 on, two
        // keys to keep for the two between.
        assert_eq!(b.lookahead(&sent[2], true).unwrap(), Lookahead { derive: 2, fits: true, step: false, fresh: false });
        // Another device of alice's, from the same bundle: a session anew.
        let other = Store::generate().unwrap();
        let mut o = Omemo::initiate(&other, &bundle_of(&bob, true)).unwrap();
        let fresh: Vec<_> = (0..2).map(|_| o.encrypt_key(&other, b"fresh").unwrap().0).collect();
        assert_eq!(b.lookahead(&fresh[1], true).unwrap(), Lookahead { derive: 1, fits: true, step: false, fresh: true });
        assert_eq!(Omemo::lookahead_fresh(&fresh[1]).unwrap(), b.lookahead(&fresh[1], true).unwrap(), "with no session to judge it on");
        assert_eq!(Omemo::lookahead_fresh(b"\xff").unwrap_err(), Error::Encoding, "no pre-key message");
        // Alice starting over twice: the first exchange is neither state's
        // any more, a replay.
        let (alice, mut a, mut bob, mut b) = started();
        let (first, _) = a.encrypt_key(&alice, b"first again").unwrap();
        for _ in 0..2 {
            a.restart(&alice, &bundle_of(&bob, true)).unwrap();
            deliver(&alice, &mut a, &mut bob, &mut b, b"started over");
        }
        assert_eq!(b.lookahead(&first, true).unwrap_err(), Error::State);
        assert_eq!(b.decrypt_key(&mut bob, &first, true).unwrap_err(), Error::State);
    }

    #[test]
    fn skipped_keys_are_capped_across_several_chains() {
        let (mut alice, mut a, mut bob, mut b) = established();
        let first: Vec<_> = (0..601).map(|_| a.encrypt_key(&alice, b"chain one").unwrap().0).collect();
        b.decrypt_key(&mut bob, &first[600], false).unwrap();
        assert_eq!(b.state.skipped.len(), 600);
        deliver(&bob, &mut b, &mut alice, &mut a, b"answer");
        let second: Vec<_> = (0..601).map(|_| a.encrypt_key(&alice, b"chain two").unwrap().0).collect();
        b.decrypt_key(&mut bob, &second[600], false).unwrap();
        assert_eq!(b.state.skipped.len(), MAX_SKIPPED_KEYS, "1200 skipped, the oldest 200 gone");
        // The first chain's oldest are gone; its key, no longer the peer's,
        // reads as a new one whose step fails the MAC.
        assert_eq!(b.decrypt_key(&mut bob, &first[199], false).unwrap_err(), Error::Crypto);
        assert_eq!(*b.decrypt_key(&mut bob, &first[200], false).unwrap().key_material, b"chain one");
        assert_eq!(*b.decrypt_key(&mut bob, &second[0], false).unwrap().key_material, b"chain two");
    }

    #[test]
    fn a_prekey_message_against_the_previous_signed_prekey_opens_and_one_two_rotations_old_is_state() {
        let alice = Store::generate().unwrap();
        let mut bob = Store::generate().unwrap();
        let mut a = Omemo::initiate(&alice, &bundle_of(&bob, true)).unwrap();
        let (first, _) = a.encrypt_key(&alice, b"first").unwrap();
        bob.rotate_signed_prekey().unwrap();
        let (_, unwrapped) = Omemo::accept(&mut bob.clone(), &first).unwrap();
        assert_eq!(*unwrapped.key_material, b"first", "one rotation old");
        bob.rotate_signed_prekey().unwrap();
        let store = bob.clone();
        assert_eq!(Omemo::accept(&mut bob, &first).unwrap_err(), Error::Prekey, "two rotations old");
        assert_eq!(bob, store);
    }

    #[test]
    fn forgotten_previous_signed_prekey_refuses_a_late_prekey_message() {
        let alice = Store::generate().unwrap();
        let mut bob = Store::generate().unwrap();
        let mut a = Omemo::initiate(&alice, &bundle_of(&bob, true)).unwrap();
        let (late, _) = a.encrypt_key(&alice, b"late").unwrap();
        bob.rotate_signed_prekey().unwrap();
        assert!(Omemo::accept(&mut bob.clone(), &late).is_ok(), "within the window");
        bob.forget_previous_signed_prekey();
        let store = bob.clone();
        assert_eq!(Omemo::accept(&mut bob, &late).unwrap_err(), Error::Prekey);
        assert_eq!(bob, store);
    }

    #[test]
    fn tampered_header_fields_fail_the_mac() {
        let (alice, mut a, mut bob, mut b) = established();
        let (bytes, _) = a.encrypt_key(&alice, b"intact").unwrap();
        let message = wire::parse_message::<Legacy>(&bytes).unwrap();
        // The header changed inside the MACed protobuf, the MAC kept.
        let with = |header: Header| {
            let mut forged = wire::encode_message::<Legacy>(&header, &message.ciphertext, &[0; 32], &[0; 32], &[0; 32]);
            let at = forged.len() - 8;
            forged[at..].copy_from_slice(&message.mac);
            forged
        };
        let header = message.header;
        let mut dh = header.dh;
        dh[5] ^= 1;
        let (session, store) = (b.to_bytes(), bob.clone());
        for forged in [with(Header { n: header.n + 1, ..header }), with(Header { pn: header.pn + 1, ..header }), with(Header { dh, ..header })] {
            assert_eq!(b.decrypt_key(&mut bob, &forged, false).unwrap_err(), Error::Crypto);
            assert_eq!((b.to_bytes(), &bob), (session.clone(), &store));
        }
        assert_eq!(with(header), bytes, "re-encoded unchanged, the same bytes");
        assert_eq!(*b.decrypt_key(&mut bob, &bytes, false).unwrap().key_material, b"intact");
    }

    #[test]
    fn a_gap_past_max_skip_is_refused_and_the_oldest_skipped_keys_go() {
        let (alice, mut a, mut bob, mut b) = established();
        let sent: Vec<_> = (0..MAX_SKIP + 2).map(|_| a.encrypt_key(&alice, b"k").unwrap().0).collect();
        let last = sent.len() - 1;

        let before = b.to_bytes();
        assert_eq!(b.decrypt_key(&mut bob, &sent[last], false).unwrap_err(), Error::Gap);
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
        let bytes = wire::encode_message::<Legacy>(&header, &ciphertext, &Zeroizing::new(key(&keys[32..64])), &alice.identity().public, &bob.identity().public);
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
            (PreKeyMessage { prekey_id: Some(u32::MAX), ..parsed.clone() }, Error::Prekey),
            (PreKeyMessage { signed_prekey_id: u32::MAX, ..parsed.clone() }, Error::Prekey),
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
    fn a_heartbeat_is_due_once_per_ratchet_key() {
        // XEP-0384 §6: the first message of a ratchet key at the counter,
        // not every 53 since we last sent. A peer that has not read our
        // heartbeat (its archived messages, read in one go) keeps writing on
        // the same key: no second heartbeat for it.
        let (mut alice, mut a, mut bob, mut b) = established();
        let held: Vec<_> = (0..3 * HEARTBEAT_AFTER).map(|_| a.encrypt_key(&alice, b"old").unwrap().0).collect();
        let mut beats = 0;
        for bytes in &held {
            assert_eq!(*b.decrypt_key(&mut bob, bytes, false).unwrap().key_material, b"old");
            if b.wants_heartbeat() {
                beats += 1;
                let (heartbeat, _) = b.encrypt_key(&bob, &[]).unwrap();
                // Read by alice only later: her chain stays the same here.
                drop(heartbeat);
            }
        }
        assert_eq!(beats, 1);
        // A new key of hers, after she read something of ours: due again
        // at its own counter.
        deliver(&bob, &mut b, &mut alice, &mut a, b"reply");
        for _ in 0..HEARTBEAT_AFTER - 1 {
            deliver(&alice, &mut a, &mut bob, &mut b, b"ping");
            assert!(!b.wants_heartbeat());
        }
        deliver(&alice, &mut a, &mut bob, &mut b, b"ping");
        assert!(b.wants_heartbeat());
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

        // Records whole but for a state to_bytes never makes.
        let (_, _, _, b) = started();
        let mut state = b.state.clone();
        let refused = |state: &State| {
            let mut writer = protobuf::Writer::new();
            state.write(&mut writer);
            Omemo::from_bytes(&writer.finish())
        };
        state.skipped = (0..MAX_SKIPPED_KEYS as u32).map(|n| SkippedKey { dh: [1; 32], n, seed: [2; 32] }).collect();
        assert!(refused(&state).is_ok(), "as many skipped keys as are kept");
        state.skipped.push(SkippedKey { dh: [1; 32], n: 5000, seed: [2; 32] });
        assert_eq!(refused(&state).unwrap_err(), Error::Encoding, "one more");
        let mut state = b.state.clone();
        (state.their_ratchet, state.received) = (None, 1);
        assert_eq!(refused(&state).unwrap_err(), Error::Encoding, "received with no chain");
        let mut state = b.state.clone();
        state.pending = Some(Pending { base: [3; 32], prekey_id: None, signed_prekey_id: 1 });
        assert_eq!(refused(&state).unwrap_err(), Error::Encoding, "pending beside accepted");
    }

    #[test]
    fn counters_at_u32_max_are_refused() {
        let (alice, mut a, mut bob, mut b) = established();
        deliver(&alice, &mut a, &mut bob, &mut b, b"on Alice's chain");
        let with = |session: &Omemo, field: fn(&mut protobuf::Writer)| {
            let mut writer = protobuf::Writer::new();
            field(&mut writer);
            Omemo::from_bytes(&[&session.to_bytes()[..], &writer.finish()[..]].concat()).unwrap()
        };
        // Bob one message from the end of Alice's chain; hers says u32::MAX.
        let mut b = with(&b, |w| _ = w.uint(9, u64::from(u32::MAX) - 1));
        let (bytes, _) = a.encrypt_key(&alice, b"far").unwrap();
        let header = Header { n: u32::MAX, ..wire::parse_message::<Legacy>(&bytes).unwrap().header };
        let forged = wire::encode_message::<Legacy>(&header, &[0; 16], &[0; 32], &alice.identity().public, &bob.identity().public);
        let before = b.to_bytes();
        assert_eq!(b.decrypt_key(&mut bob, &forged, false).unwrap_err(), Error::State);
        assert_eq!(b.to_bytes(), before);
        // Alice with a sending chain at its end.
        let mut a = with(&a, |w| _ = w.uint(5, u32::MAX.into()));
        let before = a.to_bytes();
        assert_eq!(a.encrypt_key(&alice, b"one too many").unwrap_err(), Error::State);
        assert_eq!(a.to_bytes(), before);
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
        // A message neither the new state nor the one it replaced opens.
        let (mut forged, _) = again.encrypt_key(&alice, b"tampered").unwrap();
        *forged.last_mut().unwrap() ^= 1;
        assert_eq!(b.decrypt_key(&mut bob, &forged, false).unwrap_err(), Error::Crypto);
    }

    include!("../tests/vectors/libsignal.rs");

    fn hex32(text: &str) -> Key {
        std::array::from_fn(|i| u8::from_str_radix(&text[2 * i..2 * i + 2], 16).unwrap())
    }

    /// Bob's half of libsignal's RatchetingSessionTest: his sending chain is
    /// the vector's; Alice's half from her keys, against values computed
    /// apart (tests/vectors/libsignal.rs says why the two differ).
    #[test]
    fn x3dh_and_first_chain_match_libsignal_without_a_prekey() {
        let bob = Store::with_keys(KeyPair::from_secret(hex32(BOB_IDENTITY_PRIVATE)), (1, KeyPair::from_secret(hex32(BOB_SIGNED_PREKEY_PRIVATE))), None);
        assert_eq!(bob.identity().public, hex32(BOB_IDENTITY_PUBLIC));
        let message = |base: &str, prekey_id| PreKeyMessage { prekey_id, signed_prekey_id: 1, identity: hex32(ALICE_IDENTITY_PUBLIC), base: hex32(base), message: Vec::new() };
        let state = State::respond::<Legacy>(&mut bob.clone(), &message(ALICE_BASE_PUBLIC, None)).unwrap();
        assert_eq!(state.sending, hex32(SENDER_AND_RECEIVER_CHAIN), "libsignal's Bob");
        x3dh_matches(0, &bob, None);
    }

    #[test]
    fn x3dh_and_first_chain_match_libsignal_with_a_prekey() {
        let prekey = KeyPair::from_secret(hex32(ONE_TIME_PREKEY_PRIVATE));
        assert_eq!(prekey.public, hex32(ONE_TIME_PREKEY_PUBLIC));
        let bob = Store::with_keys(KeyPair::from_secret(hex32(BOB_IDENTITY_PRIVATE)), (1, KeyPair::from_secret(hex32(BOB_SIGNED_PREKEY_PRIVATE))), Some((7, prekey)));
        x3dh_matches(1, &bob, Some((7, hex32(ONE_TIME_PREKEY_PUBLIC))));
    }

    /// Alice's X3DH from the vector's keys, and Bob's against her clamped
    /// base key, give X3DH[case]'s root and chain, and Alice's first step
    /// its second root and sending chain.
    fn x3dh_matches(case: usize, bob: &Store, prekey: Option<(u32, Key)>) {
        let (root, chain, root2, sending) = X3DH[case];
        let alice = KeyPair::from_secret(hex32(ALICE_IDENTITY_PRIVATE));
        assert_eq!(alice.public, hex32(ALICE_IDENTITY_PUBLIC));
        let base = KeyPair::from_secret(hex32(ALICE_BASE_PRIVATE));
        assert_eq!(base.public, hex32(CLAMPED_ALICE_BASE_PUBLIC));
        let ratchet = KeyPair::from_secret(hex32(ALICE_EPHEMERAL_PRIVATE));
        assert_eq!(ratchet.public, hex32(ALICE_EPHEMERAL_PUBLIC));
        let bundle = PeerBundle { identity: hex32(BOB_IDENTITY_PUBLIC), signed_prekey: (1, hex32(BOB_SIGNED_PREKEY_PUBLIC)), signature: [0; 64], prekey };
        let a = State::initiate_with::<Legacy>(&alice, &bundle, base, ratchet).unwrap();
        assert_eq!((a.receiving, a.root, a.sending), (hex32(chain), hex32(root2), hex32(sending)), "case {case}: Alice");
        assert_eq!(a.their_ratchet, Some(hex32(BOB_SIGNED_PREKEY_PUBLIC)));
        let message = PreKeyMessage { prekey_id: prekey.map(|(id, _)| id), signed_prekey_id: 1, identity: alice.public, base: hex32(CLAMPED_ALICE_BASE_PUBLIC), message: Vec::new() };
        let b = State::respond::<Legacy>(&mut bob.clone(), &message).unwrap();
        assert_eq!((b.root, b.sending), (hex32(root), hex32(chain)), "case {case}: Bob");
    }

    #[test]
    fn chain_and_message_keys_match_libsignal() {
        let (seed, next) = chain_step(&hex32(CHAIN_SEED));
        let keys = message_keys::<Legacy>(&seed).unwrap();
        assert_eq!((key(&keys[..32]), key(&keys[32..64]), *next), (hex32(CHAIN_MESSAGE_KEY), hex32(CHAIN_MAC_KEY), hex32(CHAIN_NEXT)));
    }

    /// Alice initiates from Bob's bundle without a one-time pre-key and
    /// Bob accepts: the key exchange consumes nothing.
    fn started_without_a_prekey() -> (Store, Omemo, Store, Omemo, Vec<u8>) {
        let alice = Store::generate().unwrap();
        let mut bob = Store::generate().unwrap();
        let mut a = Omemo::initiate(&alice, &bundle_of(&bob, false)).unwrap();
        let (first, _) = a.encrypt_key(&alice, b"first").unwrap();
        let (b, unwrapped) = Omemo::accept(&mut bob, &first).unwrap();
        assert_eq!(unwrapped.used_prekey, None);
        (alice, a, bob, b, first)
    }

    /// Alice starts over, without a one-time pre-key, and Bob takes the
    /// restart; her new session is returned.
    fn restart(alice: &Store, bob: &mut Store, b: &mut Omemo) -> Omemo {
        let mut again = Omemo::initiate(alice, &bundle_of(bob, false)).unwrap();
        let (bytes, _) = again.encrypt_key(alice, b"from the top").unwrap();
        assert_eq!(*b.decrypt_key(bob, &bytes, true).unwrap().key_material, b"from the top");
        again
    }

    #[test]
    fn a_replayed_prekey_message_without_a_prekey_is_refused() {
        let (mut alice, _, mut bob, mut b, first) = started_without_a_prekey();
        // One restart: the first exchange is the previous state's, whose
        // key for it is spent. Two: it is neither state's, only remembered.
        for restarts in 1..=2 {
            let mut a = restart(&alice, &mut bob, &mut b);
            for _ in 1..restarts {
                a = restart(&alice, &mut bob, &mut b);
            }
            let (session, store) = (b.to_bytes(), bob.clone());
            assert_eq!(b.decrypt_key(&mut bob, &first, true).unwrap_err(), Error::State, "after {restarts} restarts");
            assert_eq!((b.to_bytes(), &bob), (session, &store), "nothing changed");
            deliver(&bob, &mut b, &mut alice, &mut a, b"still talking");
            deliver(&alice, &mut a, &mut bob, &mut b, b"to the restarted session");
        }
    }

    #[test]
    fn a_replayed_prekey_message_without_a_prekey_is_refused_once_the_session_is_dropped() {
        let (_, _, mut bob, b, first) = started_without_a_prekey();
        drop(b);
        let store = bob.clone();
        assert_eq!(Omemo::accept(&mut bob, &first).unwrap_err(), Error::State);
        assert_eq!(bob, store);
        // Remembered for as long as the signed pre-key it was made against:
        // after the rotation that forgets that key it is refused for that.
        bob.rotate_signed_prekey().unwrap();
        assert_eq!(Omemo::accept(&mut bob.clone(), &first).unwrap_err(), Error::State);
        bob.rotate_signed_prekey().unwrap();
        assert_eq!(Omemo::accept(&mut bob, &first).unwrap_err(), Error::Prekey);
    }

    #[test]
    fn debug_hides_key_material() {
        let (alice, mut a, mut bob, mut b) = started();
        let sealed = crate::payload::seal(b"text").unwrap();
        let (bytes, _) = a.encrypt_key(&alice, &sealed.key_material).unwrap();
        let unwrapped = b.decrypt_key(&mut bob, &bytes, true).unwrap();
        let material = format!("{:?}", sealed.key_material);
        let inner = format!("{:?}", &sealed.key_material[..]);
        for debug in [format!("{sealed:?}"), format!("{unwrapped:?}")] {
            assert!(!debug.contains(&material) && !debug.contains(&inner) && debug.contains("key_material_len: 32"), "{debug}");
        }
        assert!(format!("{sealed:?}").contains(&format!("{:?}", sealed.iv)));
    }

    #[test]
    fn a_restart_from_another_identity_is_refused() {
        for with_prekey in [false, true] {
            let (mut alice, mut a, mut bob, mut b) = established();
            let mallory = Store::generate().unwrap();
            let mut m = Omemo::initiate(&mallory, &bundle_of(&bob, with_prekey)).unwrap();
            let (bytes, prekey) = m.encrypt_key(&mallory, b"it is me, alice").unwrap();
            assert!(prekey);
            let (session, store) = (b.to_bytes(), bob.clone());
            assert_eq!(b.decrypt_key(&mut bob, &bytes, true).unwrap_err(), Error::Identity);
            assert_eq!(b.remote_identity(), &alice.identity().public);
            assert_eq!((b.to_bytes(), &bob), (session, &store), "nothing changed, no pre-key spent");
            // A tampered one is no identity claim: it fails the MAC first.
            let mut tampered = bytes.clone();
            *tampered.last_mut().unwrap() ^= 1;
            assert_eq!(b.decrypt_key(&mut bob, &tampered, true).unwrap_err(), Error::Crypto);
            // The host may accept it as the new device it is.
            assert_eq!(Omemo::accept(&mut bob.clone(), &bytes).unwrap().0.remote_identity(), &mallory.identity().public);
            deliver(&alice, &mut a, &mut bob, &mut b, b"the real alice");
            deliver(&bob, &mut b, &mut alice, &mut a, b"still hers");
        }
    }

    #[test]
    fn both_sides_initiating_at_once_converge() {
        for with_prekey in [true, false] {
            let mut alice = Store::generate().unwrap();
            let mut bob = Store::generate().unwrap();
            let mut a = Omemo::initiate(&alice, &bundle_of(&bob, with_prekey)).unwrap();
            let mut b = Omemo::initiate(&bob, &bundle_of(&alice, with_prekey)).unwrap();
            let (from_alice, _) = a.encrypt_key(&alice, b"hello from alice").unwrap();
            let (from_bob, _) = b.encrypt_key(&bob, b"hello from bob").unwrap();
            assert_eq!(*b.decrypt_key(&mut bob, &from_alice, true).unwrap().key_material, b"hello from alice");
            assert_eq!(*a.decrypt_key(&mut alice, &from_bob, true).unwrap().key_material, b"hello from bob");
            for i in 0..3 {
                deliver(&alice, &mut a, &mut bob, &mut b, format!("alice {i}").as_bytes());
            }
            for i in 0..3 {
                deliver(&bob, &mut b, &mut alice, &mut a, format!("bob {i}").as_bytes());
            }
            // And interleaved, and across to_bytes, from then on.
            for i in 0..4 {
                deliver(&alice, &mut a, &mut bob, &mut b, format!("ping {i}").as_bytes());
                deliver(&bob, &mut b, &mut alice, &mut a, format!("pong {i}").as_bytes());
                (a, b) = (Omemo::from_bytes(&a.to_bytes()).unwrap(), Omemo::from_bytes(&b.to_bytes()).unwrap());
            }
        }
    }

    #[test]
    fn the_accepted_base_keys_are_capped() {
        let (alice, _, mut bob, mut b, first) = started_without_a_prekey();
        for _ in 0..MAX_ACCEPTED_BASES + 5 {
            restart(&alice, &mut bob, &mut b);
        }
        assert_eq!(b.accepted.len(), MAX_ACCEPTED_BASES);
        assert!(!b.accepted.contains(&wire::parse_prekey_message::<Legacy>(&first).unwrap().base));
        // Forgotten by the session, the first key exchange is still the
        // store's to refuse.
        assert_eq!(b.decrypt_key(&mut bob, &first, true).unwrap_err(), Error::State);
        let b2 = Omemo::from_bytes(&b.to_bytes()).unwrap();
        assert_eq!(b2, b);
    }

    /// A version 1 record (no format field),
    /// kept in tests/fixtures: Alice pending after three messages, Bob
    /// having accepted the first and read the third, the second held back.
    #[test]
    fn a_version_1_record_loads_and_is_upgraded_in_place() {
        const DIR: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/");
        let read = |name: &str| std::fs::read(format!("{DIR}v1-{name}")).unwrap();
        let (mut alice, mut bob) = (Store::from_bytes(&read("alice.store")).unwrap(), Store::from_bytes(&read("bob.store")).unwrap());
        let (old_a, old_b) = (read("alice.session"), read("bob.session"));
        assert!(protobuf::uint(&protobuf::fields(&old_b).unwrap(), 14).unwrap().is_none(), "the fixture is version 1");
        let mut a = Omemo::from_bytes(&old_a).unwrap();
        let mut b = Omemo::from_bytes(&old_b).unwrap();
        let first = read("first.prekey");
        let base = wire::parse_prekey_message::<Legacy>(&first).unwrap().base;
        assert_eq!((b.accepted.clone(), b.previous.is_none()), (vec![base], true));
        assert!(a.accepted.is_empty() && a.state.pending.is_some());

        // Written back as version 2, of OMEMO 0.3, and read as the same.
        let upgraded = b.to_bytes();
        let fields = protobuf::fields(&upgraded).unwrap();
        assert_eq!((protobuf::uint(&fields, 14), protobuf::uint(&fields, 15)), (Ok(Some(2)), Ok(Some(1))));
        assert_eq!(Omemo::from_bytes(&upgraded).unwrap(), b);

        // The session goes on: the held message opens from its skipped key,
        // the first is a replay, and the two sides talk.
        assert_eq!(*b.decrypt_key(&mut bob, &read("held.prekey"), true).unwrap().key_material, b"held back");
        assert_eq!(b.decrypt_key(&mut bob, &first, true).unwrap_err(), Error::State);
        deliver(&bob, &mut b, &mut alice, &mut a, b"answer");
        deliver(&alice, &mut a, &mut bob, &mut b, b"onwards");
    }

    #[test]
    fn from_bytes_refuses_another_version_or_profile() {
        let (_, a, _, mut b) = started();
        let (_, _, mut bob, _) = started();
        let _ = &mut bob;
        let good = a.to_bytes();
        let with = |record: &[u8], field: &dyn Fn(&mut protobuf::Writer)| {
            let mut writer = protobuf::Writer::new();
            field(&mut writer);
            Omemo::from_bytes(&[record, &writer.finish()[..]].concat())
        };
        assert!(Omemo::from_bytes(&good).is_ok());
        assert_eq!(with(&good, &|w| _ = w.uint(14, 3)), Err(Error::Encoding), "a version to come");
        assert_eq!(with(&good, &|w| _ = w.uint(14, 1)), Err(Error::Encoding), "version 1 has no number");
        assert_eq!(with(&good, &|w| _ = w.uint(15, 2)), Err(Error::Encoding), "another profile's");
        assert_eq!(with(&good, &|w| _ = w.bytes(17, &[0; 31])), Err(Error::Encoding), "a base key of 31 bytes");
        assert_eq!(with(&good, &|w| _ = w.uint(17, 7)), Err(Error::Encoding), "a base key that is a number");
        assert_eq!(with(&good, &|w| _ = w.bytes(16, b"\xff")), Err(Error::Encoding), "a previous state that does not parse");

        // Version 1 is fields 1 to 13 alone.
        let mut v1 = protobuf::Writer::new();
        b.state.write(&mut v1);
        let v1 = v1.finish();
        assert!(Omemo::from_bytes(&v1).is_ok());
        for number in [15, 16, 17] {
            assert_eq!(with(&v1, &|w| _ = w.bytes(number, &[0; 32])), Err(Error::Encoding), "field {number} in version 1");
        }
        // No more accepted base keys than a session keeps.
        b.accepted = vec![[7; 32]; MAX_ACCEPTED_BASES];
        assert!(Omemo::from_bytes(&b.to_bytes()).is_ok());
        assert_eq!(with(&b.to_bytes(), &|w| _ = w.bytes(17, &[8; 32])), Err(Error::Encoding));
    }

    /// OMEMO 2 sessions: the same ratchet under the [`crate::V2`] profile,
    /// against known answers computed apart (pyca/cryptography, from
    /// XEP-0384 0.8's KDF infos and protobuf schema) and in whole exchanges.
    mod v2 {
        use super::*;
        use crate::V2;

        type Omemo2 = Session<V2>;

        // Secrets of 32 equal bytes each; the publics and every value after
        // them computed with pyca/cryptography.
        const ALICE_IDENTITY_ED25519: &str = "be3ee60d2c6c9d61791e9ec02825f7268654ac8c914a8839efff3070f3a9ff29";
        const BOB_IDENTITY_X25519: &str = "0faa684ed28867b97f4a6a2dee5df8ce974e76b7018e3f22a1c4cf2678570f20";
        const BOB_IDENTITY_ED25519: &str = "b3ab197660780808bbd59159910a802dfc663753935707bf859001770486e700";
        const SPK_PUBLIC: &str = "7b0d47d93427f8311160781c7c733fd89f88970aef490d8aa0ee19a4cb8a1b14";
        const OPK_PUBLIC: &str = "ff2ee45601ec1b67310c7790404585ae697331eee1c1f8cf2419731c1fff3e6b";
        const X3DH_ROOT: &str = "002804f7845e524bff1d9ab36160eca9ab7510fefc77426c993205dbea5752bd";
        const X3DH_CHAIN: &str = "75e20ec1d98a7c06d246f0bec041198fb734efbb290dca0bf375ff81354d8aed";
        const ROOT2: &str = "7b13f2e011c48557139cc32400be77c80fd94eeff98ab5f6136349c68d32f7ba";
        const SENDING: &str = "b69b8a00438c08727fdece0c3aab643e5bda4e32a541526ed1b6c0bf147dc352";
        const MK_CIPHER: &str = "f5df08870b23393a12172316176a30f988b11935ac81d85d685ff9ecbcedf4e6";
        const MK_MAC: &str = "61aff93dc924d1f98c613294437190ce033aef3d2e75ccf2b0a86c26cea69b89";
        /// Alice's first message, 48 bytes of 0xAA wrapped under the first
        /// sending chain, in its OMEMOKeyExchange (pre-key 7, signed pre-key 1).
        const KEX: &str = "080710011a20be3ee60d2c6c9d61791e9ec02825f7268654ac8c914a8839efff3070f3a9ff29222038ab664bd86f77d7e66bdd9ae0792913a94fd8b33a1260027e4b46c1f4884c672a7c0a10ea2005723e569bd848e96cc92417a9451268080010001a20219e4d800da968d2a5fcb009c784f4746c7138edb9ee4844b739e830b05cf42422402cbf6a132db454b939a89ccbee7ef64b109f10eeb68607e7ad4614f83fd99bcdd33b3f5c682b90146f2844148987e16c6777551839d22c823249f05bfcf123ce";

        fn hex(text: &str) -> Vec<u8> {
            (0..text.len()).step_by(2).map(|i| u8::from_str_radix(&text[i..i + 2], 16).unwrap()).collect()
        }

        fn bob() -> Store {
            Store::with_keys(KeyPair::from_secret([0x22; 32]), (1, KeyPair::from_secret([0x33; 32])), Some((7, KeyPair::from_secret([0x44; 32]))))
        }

        #[test]
        fn the_identity_has_its_x25519_and_ed25519_forms() {
            let bob = bob();
            assert_eq!(<crate::Legacy as Profile>::identity_key(bob.identity()), hex32(BOB_IDENTITY_X25519));
            assert_eq!(V2::identity_key(bob.identity()), hex32(BOB_IDENTITY_ED25519));
            assert_eq!(V2::agreement_key(&hex32(BOB_IDENTITY_ED25519)), Ok(hex32(BOB_IDENTITY_X25519)));
            assert_eq!(V2::agreement_key(&[0; 32]), Err(Error::Encoding), "not a point of large order");
        }

        #[test]
        fn x3dh_first_chain_and_first_message_match_known_answers() {
            let alice = KeyPair::from_secret([0x11; 32]);
            let bundle = PeerBundle {
                identity: hex32(BOB_IDENTITY_ED25519),
                signed_prekey: (1, hex32(SPK_PUBLIC)),
                signature: [0; 64],
                prekey: Some((7, hex32(OPK_PUBLIC))),
            };
            let state = State::initiate_with::<V2>(&alice, &bundle, KeyPair::from_secret([0x55; 32]), KeyPair::from_secret([0x66; 32])).unwrap();
            assert_eq!((state.receiving, state.root, state.sending), (hex32(X3DH_CHAIN), hex32(ROOT2), hex32(SENDING)));
            let (seed, _) = chain_step(&state.sending);
            let keys = message_keys::<V2>(&seed).unwrap();
            assert_eq!((key(&keys[..32]), key(&keys[32..64])), (hex32(MK_CIPHER), hex32(MK_MAC)));

            // The whole first message, byte for byte: nothing in a send is random.
            let mut a = Omemo2::typed(state, None, Vec::new());
            let mut alice_store = Store::with_keys(alice, (1, KeyPair::from_secret([1; 32])), None);
            let (bytes, kex) = a.encrypt_key(&alice_store, &[0xaa; 48]).unwrap();
            assert!(kex);
            assert_eq!(bytes, hex(KEX));
            assert_eq!(V2::identity_key(alice_store.identity()), hex32(ALICE_IDENTITY_ED25519));

            // Bob's X3DH from it gives the same root, and the message opens.
            let mut bob = bob();
            let message = wire::parse_prekey_message::<V2>(&bytes).unwrap();
            let b = State::respond::<V2>(&mut bob.clone(), &message).unwrap();
            assert_eq!((b.root, b.sending), (hex32(X3DH_ROOT), hex32(X3DH_CHAIN)));
            let (mut b, unwrapped) = Omemo2::accept(&mut bob, &bytes).unwrap();
            assert_eq!((&unwrapped.key_material[..], unwrapped.used_prekey), (&[0xaa; 48][..], Some(7)));
            assert_eq!(b.remote_identity(), &hex32(ALICE_IDENTITY_ED25519));
            let (reply, kex) = b.encrypt_key(&bob, b"reply").unwrap();
            assert!(!kex);
            assert_eq!(*a.decrypt_key(&mut alice_store, &reply, false).unwrap().key_material, b"reply");
        }

        /// The same message read as OMEMO 0.3's is no message at all, and
        /// the other way round.
        #[test]
        fn a_message_of_one_profile_is_not_the_others() {
            let bytes = hex(KEX);
            assert_eq!(Session::<crate::Legacy>::accept(&mut bob(), &bytes).unwrap_err(), Error::Encoding);
            let (alice, mut a, _, _) = super::started();
            let (legacy, _) = a.encrypt_key(&alice, b"0.3").unwrap();
            assert_eq!(Omemo2::accept(&mut bob(), &legacy).unwrap_err(), Error::Encoding);
        }

        fn bundle_v2(store: &Store, with_prekey: bool) -> PeerBundle {
            let bundle = store.bundle_for::<V2>();
            let (id, public, signature) = bundle.signed_prekey;
            PeerBundle { identity: bundle.identity, signed_prekey: (id, public), signature, prekey: with_prekey.then(|| bundle.prekeys[0]) }
        }

        fn send(from_store: &Store, from: &mut Omemo2, to_store: &mut Store, to: &mut Omemo2, material: &[u8]) {
            let (bytes, kex) = from.encrypt_key(from_store, material).unwrap();
            assert_eq!(*to.decrypt_key(to_store, &bytes, kex).unwrap().key_material, material);
        }

        /// Initiate, accept, both directions, out of order, a heartbeat, a
        /// restart and the session put away and taken out, under OMEMO 2.
        #[test]
        fn a_whole_omemo2_exchange() {
            for with_prekey in [true, false] {
                let mut alice = Store::generate().unwrap();
                let mut bob = Store::generate().unwrap();
                let bundle = bundle_v2(&bob, with_prekey);
                let mut a = Omemo2::initiate(&alice, &bundle).unwrap();
                assert_eq!((a.remote_identity(), a.profile()), (&V2::identity_key(bob.identity()), 2));
                let (first, kex) = a.encrypt_key(&alice, b"first").unwrap();
                let (second, _) = a.encrypt_key(&alice, b"second").unwrap();
                assert!(kex);
                let (mut b, unwrapped) = Omemo2::accept(&mut bob, &first).unwrap();
                assert_eq!(unwrapped.used_prekey, bundle.prekey.map(|(id, _)| id));
                assert_eq!(*b.decrypt_key(&mut bob, &second, true).unwrap().key_material, b"second");
                send(&bob, &mut b, &mut alice, &mut a, b"reply");
                let (plain, kex) = a.encrypt_key(&alice, b"plain").unwrap();
                assert!(!kex);
                assert_eq!(*b.decrypt_key(&mut bob, &plain, false).unwrap().key_material, b"plain");

                // Out of order, across a ratchet step.
                let held: Vec<_> = (0..3u8).map(|i| a.encrypt_key(&alice, &[i]).unwrap().0).collect();
                for i in [2, 0] {
                    assert_eq!(*b.decrypt_key(&mut bob, &held[i], false).unwrap().key_material, [i as u8]);
                }
                send(&bob, &mut b, &mut alice, &mut a, b"answer");
                send(&alice, &mut a, &mut bob, &mut b, b"new chain");
                assert_eq!(*b.decrypt_key(&mut bob, &held[1], false).unwrap().key_material, [1]);

                // A heartbeat after 53 unanswered.
                for _ in 0..HEARTBEAT_AFTER {
                    send(&alice, &mut a, &mut bob, &mut b, b"ping");
                }
                assert!(b.wants_heartbeat());
                send(&bob, &mut b, &mut alice, &mut a, &[0; 32]);
                assert!(!b.wants_heartbeat());

                // Put away and taken out.
                (a, b) = (Omemo2::from_bytes(&a.to_bytes()).unwrap(), Omemo2::from_bytes(&b.to_bytes()).unwrap());
                assert_eq!(record_profile(&a.to_bytes()), Ok(2));
                send(&alice, &mut a, &mut bob, &mut b, b"restored");

                // Alice starts over; Bob takes the restart.
                let mut again = Omemo2::initiate(&alice, &bundle_v2(&bob, with_prekey)).unwrap();
                send(&alice, &mut again, &mut bob, &mut b, b"from the top");
                send(&bob, &mut b, &mut alice, &mut again, b"welcome back");
                let (reply, _) = b.encrypt_key(&bob, b"to the old one").unwrap();
                assert_eq!(a.decrypt_key(&mut alice, &reply, false).unwrap_err(), Error::Crypto);
            }
        }

        #[test]
        fn an_omemo2_restart_from_another_identity_is_refused() {
            let mut alice = Store::generate().unwrap();
            let mut bob = Store::generate().unwrap();
            let mut a = Omemo2::initiate(&alice, &bundle_v2(&bob, true)).unwrap();
            let (first, _) = a.encrypt_key(&alice, b"first").unwrap();
            let (mut b, _) = Omemo2::accept(&mut bob, &first).unwrap();
            send(&bob, &mut b, &mut alice, &mut a, b"reply");
            let mallory = Store::generate().unwrap();
            let mut m = Omemo2::initiate(&mallory, &bundle_v2(&bob, true)).unwrap();
            let (bytes, _) = m.encrypt_key(&mallory, b"it is me").unwrap();
            let (session, store) = (b.to_bytes(), bob.clone());
            assert_eq!(b.decrypt_key(&mut bob, &bytes, true).unwrap_err(), Error::Identity);
            assert_eq!((b.to_bytes(), &bob), (session, &store));
            assert_eq!(wire::parse_prekey_message::<V2>(&bytes).unwrap().identity, V2::identity_key(mallory.identity()));
        }

        #[test]
        fn an_omemo2_bundle_signed_the_other_way_is_refused() {
            let alice = Store::generate().unwrap();
            let bob = Store::generate().unwrap();
            let mut bundle = bundle_v2(&bob, true);
            bundle.signature = bob.bundle().signed_prekey.2;
            assert_eq!(Omemo2::initiate(&alice, &bundle).unwrap_err(), Error::Crypto);
            let mut bundle = bundle_v2(&bob, true);
            bundle.identity = bob.identity().public;
            assert!(Omemo2::initiate(&alice, &bundle).is_err(), "the X25519 form is not the <ik>");
            let mut bundle = bundle_v2(&bob, true);
            bundle.identity = [0; 32];
            assert_eq!(Omemo2::initiate(&alice, &bundle).unwrap_err(), Error::Encoding);
        }

        /// A key exchange whose identity is not a point is refused before
        /// anything is consumed.
        #[test]
        fn an_omemo2_key_exchange_with_an_identity_that_is_no_key_is_refused() {
            let mut bob = bob();
            let mut message = wire::parse_prekey_message::<V2>(&hex(KEX)).unwrap();
            message.identity = [0; 32];
            let store = bob.clone();
            assert_eq!(Omemo2::accept(&mut bob, &wire::encode_prekey_message::<V2>(&message)).unwrap_err(), Error::Encoding);
            assert_eq!(bob, store);
        }

        #[test]
        fn any_session_dispatches_to_its_profile() {
            let mut alice = Store::generate().unwrap();
            let mut bob = Store::generate().unwrap();
            for profile in [1, 2] {
                let bundle = if profile == 1 { super::bundle_of(&bob, true) } else { bundle_v2(&bob, true) };
                let mut a = AnySession::initiate(profile, &alice, &bundle).unwrap();
                assert_eq!(a.profile(), profile);
                let (first, kex) = a.encrypt_key(&alice, b"first").unwrap();
                assert!(kex);
                let (mut b, unwrapped) = AnySession::accept(profile, &mut bob, &first).unwrap();
                assert_eq!(*unwrapped.key_material, b"first");
                let identity = if profile == 1 { alice.identity().public } else { V2::identity_key(alice.identity()) };
                assert_eq!(b.remote_identity(), &identity);
                let (reply, _) = b.encrypt_key(&bob, b"reply").unwrap();
                assert_eq!(*a.decrypt_key(&mut alice, &reply, false).unwrap().key_material, b"reply");
                assert!(!a.wants_heartbeat());
                let restored = AnySession::from_bytes(&b.to_bytes()).unwrap();
                assert_eq!((restored.profile(), &restored), (profile, &b));
                assert_eq!(format!("{restored:?}").contains("Session"), true);
            }
            assert_eq!(AnySession::initiate(3, &alice, &bundle_v2(&bob, true)).unwrap_err(), Error::Encoding);
            assert_eq!(AnySession::accept(0, &mut bob, b"").unwrap_err(), Error::Encoding);
        }

        #[test]
        fn record_profile_reads_the_record_and_from_bytes_follows_it() {
            let (_, a, _, b) = super::started();
            assert_eq!(record_profile(&a.to_bytes()), Ok(1));
            // A version 1 record, of fields 1 to 13 alone, is OMEMO 0.3's.
            let mut v1 = protobuf::Writer::new();
            b.state.write(&mut v1);
            let v1 = v1.finish();
            assert_eq!(record_profile(&v1), Ok(1));
            assert!(matches!(AnySession::from_bytes(&v1), Ok(AnySession::Legacy(_))));
            // A version 2 record without a profile, or of one to come.
            let mut bad = protobuf::Writer::new();
            b.state.write(&mut bad);
            bad.uint(14, 2);
            let bad = bad.finish();
            assert_eq!(record_profile(&bad), Err(Error::Encoding));
            let mut future = bad.clone();
            future.extend([0x78, 3]);
            assert_eq!(record_profile(&future), Ok(3));
            assert_eq!(AnySession::from_bytes(&future).unwrap_err(), Error::Encoding);
            assert_eq!(record_profile(b"\xff"), Err(Error::Encoding));
            // An OMEMO 0.3 record is not read as OMEMO 2's, nor a version 1 one.
            assert_eq!(Omemo2::from_bytes(&a.to_bytes()).unwrap_err(), Error::Encoding);
            assert_eq!(Omemo2::from_bytes(&v1).unwrap_err(), Error::Encoding);
        }
    }

    /// What holds a secret is of a type that wipes itself when dropped:
    /// the state, a skipped key taken out of it or dropped as the oldest,
    /// what a message unwrapped, and the session's bytes. That nothing is
    /// left in freed memory is observed in tests/wipe.rs.
    #[test]
    fn what_holds_a_secret_is_zeroize_on_drop() {
        fn wiped_on_drop<T: ZeroizeOnDrop>() {}
        wiped_on_drop::<State>();
        wiped_on_drop::<SkippedKey>();
        wiped_on_drop::<Store>();
        wiped_on_drop::<Zeroizing<Vec<u8>>>();
        let (alice, mut a, mut bob, mut b) = started();
        let (bytes, _) = a.encrypt_key(&alice, b"second").unwrap();
        let _: Zeroizing<Vec<u8>> = b.decrypt_key(&mut bob, &bytes, true).unwrap().key_material;
        let _: Zeroizing<Vec<u8>> = b.to_bytes();
    }

    #[test]
    fn a_prekey_message_naming_a_prekey_we_lack_on_a_session_is_prekey_and_changes_nothing() {
        let (alice, _, mut bob, mut b) = established();
        // A key exchange against a one-time pre-key id Bob never had, as
        // anyone can make one from his bundle: refused before any check.
        let mut lacking = bundle_of(&bob, true);
        lacking.prekey = lacking.prekey.map(|(_, key)| (u32::MAX, key));
        let mut forged = Omemo::initiate(&alice, &lacking).unwrap();
        let (bytes, prekey) = forged.encrypt_key(&alice, b"never read").unwrap();
        assert!(prekey);
        let (session, store) = (b.to_bytes(), bob.clone());
        assert_eq!(b.decrypt_key(&mut bob, &bytes, true).unwrap_err(), Error::Prekey);
        assert_eq!((b.to_bytes(), &bob), (session.clone(), &store));
        // The same against a signed pre-key Bob does not have.
        let mut unsigned = bundle_of(&bob, true);
        unsigned.signed_prekey.0 = u32::MAX;
        let (bytes, _) = Omemo::initiate(&alice, &unsigned).unwrap().encrypt_key(&alice, b"never read").unwrap();
        assert_eq!(b.decrypt_key(&mut bob, &bytes, true).unwrap_err(), Error::Prekey);
        assert_eq!((b.to_bytes(), &bob), (session, &store));
    }

    #[test]
    fn a_restart_keeps_the_old_state_and_both_sides_converge() {
        let (mut alice, mut a, mut bob, mut b) = established();
        // Bob re-keys a session that still works (a forged refusal made
        // him); Alice has not seen his key exchange yet and goes on.
        b.restart(&bob, &bundle_of(&alice, true)).unwrap();
        let (heal, prekey) = b.encrypt_key(&bob, b"").unwrap();
        assert!(prekey, "the new state's first message carries its key exchange");
        deliver(&alice, &mut a, &mut bob, &mut b, b"under the old state");
        deliver(&bob, &mut b, &mut alice, &mut a, b"answered under it too");
        // The key exchange reaches her: she starts over from it, and the
        // two talk under the new state.
        assert_eq!(*a.decrypt_key(&mut alice, &heal, true).unwrap().key_material, b"");
        deliver(&alice, &mut a, &mut bob, &mut b, b"under the new state");
        deliver(&bob, &mut b, &mut alice, &mut a, b"and back");
        deliver(&alice, &mut a, &mut bob, &mut b, b"onwards");
        let restored = Omemo::from_bytes(&b.to_bytes()).unwrap();
        assert_eq!(restored, b);
    }

    #[test]
    fn a_gap_past_max_skip_is_gap_and_a_restart_brings_the_peer_back() {
        let (mut alice, mut a, mut bob, mut b) = established();
        let sent: Vec<_> = (0..MAX_SKIP + 2).map(|_| a.encrypt_key(&alice, b"k").unwrap().0).collect();
        let (session, store) = (b.to_bytes(), bob.clone());
        assert_eq!(b.decrypt_key(&mut bob, &sent[sent.len() - 1], false).unwrap_err(), Error::Gap);
        assert_eq!((b.to_bytes(), &bob), (session, &store));
        // Bob starts over; Alice takes his key exchange, and her next
        // message reads, while the old chain stays out of reach.
        b.restart(&bob, &bundle_of(&alice, true)).unwrap();
        let (heal, _) = b.encrypt_key(&bob, b"").unwrap();
        a.decrypt_key(&mut alice, &heal, true).unwrap();
        deliver(&alice, &mut a, &mut bob, &mut b, b"read again");
        deliver(&bob, &mut b, &mut alice, &mut a, b"and answered");
    }

    #[test]
    fn a_restart_from_another_identitys_bundle_is_identity_and_changes_nothing() {
        let (alice, _, bob, mut b) = established();
        let stranger = Store::generate().unwrap();
        let before = b.to_bytes();
        assert_eq!(b.restart(&bob, &bundle_of(&stranger, true)).unwrap_err(), Error::Identity);
        assert_eq!(b.to_bytes(), before);
        assert!(b.restart(&bob, &bundle_of(&alice, false)).is_ok());
    }

    #[test]
    fn a_message_read_before_a_restart_and_delivered_again_is_state() {
        let (mut alice, mut a, mut bob, mut b) = established();
        let (read, _) = a.encrypt_key(&alice, b"read once").unwrap();
        assert_eq!(*b.decrypt_key(&mut bob, &read, false).unwrap().key_material, b"read once");
        b.restart(&bob, &bundle_of(&alice, true)).unwrap();
        let (session, store) = (b.to_bytes(), bob.clone());
        assert_eq!(b.decrypt_key(&mut bob, &read, false).unwrap_err(), Error::State, "not the new state's Crypto");
        assert_eq!((b.to_bytes(), &bob), (session, &store));
        // And once the peer has taken the restart, the same.
        let (heal, _) = b.encrypt_key(&bob, b"").unwrap();
        a.decrypt_key(&mut alice, &heal, true).unwrap();
        deliver(&alice, &mut a, &mut bob, &mut b, b"under the new state");
        assert_eq!(b.decrypt_key(&mut bob, &read, false).unwrap_err(), Error::State);
    }

    #[test]
    fn a_restart_is_pending_until_the_peer_answers_it() {
        let (mut alice, mut a, mut bob, mut b) = established();
        assert!(!b.restart_pending(), "an established session");
        assert!(!Omemo::initiate(&bob, &bundle_of(&alice, true)).unwrap().restart_pending(), "a fresh one has no previous state");
        b.restart(&bob, &bundle_of(&alice, true)).unwrap();
        assert!(b.restart_pending());
        let (heal, _) = b.encrypt_key(&bob, b"").unwrap();
        assert!(Omemo::from_bytes(&b.to_bytes()).unwrap().restart_pending(), "kept in the record");
        a.decrypt_key(&mut alice, &heal, true).unwrap();
        deliver(&alice, &mut a, &mut bob, &mut b, b"answered");
        assert!(!b.restart_pending());
    }

    /// AnySession's dispatch of what PQ-OMEMO2 added: another profile's
    /// number is ENCODING, OMEMO 2's restart and fresh lookahead its own.
    #[test]
    fn any_session_dispatches_by_profile() {
        let (alice, mut bob) = (Store::generate().unwrap(), Store::generate().unwrap());
        assert_eq!(AnySession::accept(9, &mut bob, b"x").map(|_| ()), Err(Error::Encoding));
        assert_eq!(AnySession::lookahead_fresh(9, b"x"), Err(Error::Encoding));
        let bundle = bob.bundle_for::<crate::V2>();
        let peer = PeerBundle { identity: bundle.identity, signed_prekey: (bundle.signed_prekey.0, bundle.signed_prekey.1), signature: bundle.signed_prekey.2, prekey: Some(bundle.prekeys[0]) };
        let mut session = AnySession::initiate(crate::V2::ID, &alice, &peer).unwrap();
        let (message, _) = session.encrypt_key(&alice, &[1; 48]).unwrap();
        assert!(AnySession::lookahead_fresh(crate::V2::ID, &message).unwrap().fresh);
        let peer = PeerBundle { prekey: Some(bundle.prekeys[1]), ..peer };
        session.restart(&alice, &peer).unwrap();
        assert!(session.restart_pending());
    }
}
