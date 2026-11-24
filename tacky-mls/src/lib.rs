//! One device's MLS state (RFC 9420) and the handful of operations a group
//! chat needs of it, over OpenMLS.
//!
//! A [`Device`] is a signature key, the key packages it published and the
//! groups it is in. Everything it holds is in one store that
//! [`Device::save`] writes out and [`Device::load`] reads back: the caller
//! keeps those bytes (encrypted, they hold every secret) and nothing else.

#![forbid(unsafe_op_in_unsafe_fn)]

use std::collections::HashMap;
use std::sync::Mutex;

use openmls::prelude::tls_codec::{Deserialize as _, Serialize as _};
use openmls::prelude::*;
use openmls_basic_credential::SignatureKeyPair;
use openmls_rust_crypto::OpenMlsRustCrypto;
use serde::{Deserialize, Serialize};

#[cfg(feature = "capi")]
pub mod ffi;
pub mod ds;

/// The one ciphersuite spoken: the RFC's mandatory one.
pub const CIPHERSUITE: Ciphersuite = Ciphersuite::MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519;

/// How many epochs back a message is still opened: a message sent just
/// before a commit, which the room relays just after it.
pub(crate) const PAST_EPOCHS: usize = 8;

/// Why an operation failed, in words for a log.
#[derive(Debug)]
pub struct Error(pub String);

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Error {}

pub(crate) fn err<E: std::fmt::Debug>(what: &str) -> impl FnOnce(E) -> Error + '_ {
    move |e| Error(format!("{what}: {e:?}"))
}

/// What a device keeps between runs.
#[derive(Serialize, Deserialize)]
struct Saved {
    identity: Vec<u8>,
    signature_public: Vec<u8>,
    store: Vec<(Vec<u8>, Vec<u8>)>,
}

/// What came of a message handed to [`Device::process`].
#[derive(Debug, PartialEq, Eq)]
pub enum Processed {
    /// An application message: who sent it (their credential's identity) and its bytes.
    Application {
        /// The sender's identity, as their credential states it.
        sender: Vec<u8>,
        /// The plaintext.
        plaintext: Vec<u8>,
    },
    /// A commit that was applied: the group is in the next epoch.
    Commit {
        /// The epoch the group is in now.
        epoch: u64,
        /// Whether this device is still a member.
        active: bool,
        /// Who committed it: their credential's identity.
        committer: Vec<u8>,
        /// Whether the committer joined by it (an external commit, RFC 9420 §12.4.3.2).
        external: bool,
    },
    /// A proposal, kept for a later commit: its kind (`remove`,
    /// `self_remove`, `update`, ...), who sent it (`member:LEAF`, or
    /// `external:INDEX` into the group's external_senders) and the leaf a
    /// Remove names. An external proposal is kept only when it is a Remove.
    Proposal {
        /// The proposal's type, in words.
        kind: String,
        /// `member:LEAF` or `external:INDEX` (into external_senders).
        from: String,
        /// The leaf a Remove removes.
        leaf: Option<u32>,
    },
}

/// One device's MLS state.
pub struct Device {
    provider: OpenMlsRustCrypto,
    signer: SignatureKeyPair,
    identity: Vec<u8>,
    /// The groups in use, kept between calls: a group read from the store
    /// anew for each message would open the same message twice, the keys
    /// it used up being back.
    groups: Mutex<HashMap<Vec<u8>, MlsGroup>>,
}

impl std::fmt::Debug for Device {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Device").field("identity", &String::from_utf8_lossy(&self.identity)).finish_non_exhaustive()
    }
}

impl Device {
    /// A new device with a fresh signature key, stating `identity` (for
    /// XMPP: the bare JID, a slash and the device's own id).
    pub fn new(identity: &[u8]) -> Result<Self, Error> {
        let provider = OpenMlsRustCrypto::default();
        let signer = SignatureKeyPair::new(CIPHERSUITE.signature_algorithm()).map_err(err("the signature key"))?;
        signer.store(provider.storage()).map_err(err("storing the signature key"))?;
        Ok(Self { provider, signer, identity: identity.to_vec(), groups: Mutex::default() })
    }

    /// The device [`Device::save`] wrote.
    pub fn load(bytes: &[u8]) -> Result<Self, Error> {
        let saved: Saved = serde_json::from_slice(bytes).map_err(err("the saved state"))?;
        let provider = OpenMlsRustCrypto::default();
        {
            let mut values = provider.storage().values.write().map_err(err("the store"))?;
            *values = saved.store.into_iter().collect::<HashMap<_, _>>();
        }
        let signer = SignatureKeyPair::read(provider.storage(), &saved.signature_public, CIPHERSUITE.signature_algorithm())
            .ok_or_else(|| Error("the saved state has no signature key".into()))?;
        Ok(Self { provider, signer, identity: saved.identity, groups: Mutex::default() })
    }

    /// Everything this device holds, secrets included.
    pub fn save(&self) -> Result<Vec<u8>, Error> {
        let values = self.provider.storage().values.read().map_err(err("the store"))?;
        let mut store: Vec<(Vec<u8>, Vec<u8>)> = values.iter().map(|(k, v)| (k.clone(), v.clone())).collect();
        store.sort();
        serde_json::to_vec(&Saved { identity: self.identity.clone(), signature_public: self.signer.to_public_vec(), store })
            .map_err(err("writing the state"))
    }

    /// The identity this device states.
    pub fn identity(&self) -> &[u8] {
        &self.identity
    }

    /// State another identity from now on: for a caller whose identity
    /// vouches for [`Device::signature_key`], which exists only once the
    /// device does. What was made before (key packages, groups joined)
    /// keeps the identity it was made with.
    pub fn set_identity(&mut self, identity: &[u8]) {
        self.identity = identity.to_vec();
    }

    /// The identity and signature key a key package states, once the
    /// package itself verifies: who would be added with it.
    pub fn key_package_identity(key_package: &[u8]) -> Result<(Vec<u8>, Vec<u8>), Error> {
        let message = MlsMessageIn::tls_deserialize_exact(key_package).map_err(err("the key package"))?;
        let MlsMessageBodyIn::KeyPackage(package) = message.extract() else {
            return Err(Error("not a key package".into()));
        };
        let crypto = openmls_rust_crypto::RustCrypto::default();
        let package = package.validate(&crypto, ProtocolVersion::Mls10).map_err(err("the key package"))?;
        let leaf = package.leaf_node();
        Ok((leaf.credential().serialized_content().to_vec(), leaf.signature_key().as_slice().to_vec()))
    }

    /// The public half of the signature key: what another party pins, or
    /// has vouched for, to know this device.
    pub fn signature_key(&self) -> Vec<u8> {
        self.signer.to_public_vec()
    }

    fn credential(&self) -> CredentialWithKey {
        CredentialWithKey {
            credential: BasicCredential::new(self.identity.clone()).into(),
            signature_key: self.signer.to_public_vec().into(),
        }
    }

    fn create_config() -> MlsGroupCreateConfig {
        MlsGroupCreateConfig::builder()
            .ciphersuite(CIPHERSUITE)
            .use_ratchet_tree_extension(true)
            .max_past_epochs(PAST_EPOCHS)
            .build()
    }

    fn join_config() -> MlsGroupJoinConfig {
        MlsGroupJoinConfig::builder().use_ratchet_tree_extension(true).max_past_epochs(PAST_EPOCHS).build()
    }

    /// Do `f` with the group, read from the store the first time.
    fn with<T>(&self, group_id: &[u8], f: impl FnOnce(&mut MlsGroup) -> Result<T, Error>) -> Result<T, Error> {
        let mut groups = self.groups.lock().map_err(err("the groups"))?;
        if !groups.contains_key(group_id) {
            let group = MlsGroup::load(self.provider.storage(), &GroupId::from_slice(group_id))
                .map_err(err("reading the group"))?
                .ok_or_else(|| Error("not in that group".into()))?;
            groups.insert(group_id.to_vec(), group);
        }
        f(groups.get_mut(group_id).expect("just put there"))
    }

    /// A fresh key package, to publish: someone adds this device to a group with it, once.
    pub fn key_package(&self) -> Result<Vec<u8>, Error> {
        Ok(self.key_package_with(false)?.0)
    }

    /// A fresh key package and its hash reference (RFC 9420 §5.2, what a
    /// welcome names it by). A `last_resort` one (RFC 9750's, OpenMLS's
    /// `LastResortExtension`) is kept after a welcome used it, so it opens
    /// any number of welcomes until it is replaced; any other is used once.
    pub fn key_package_with(&self, last_resort: bool) -> Result<(Vec<u8>, Vec<u8>), Error> {
        // The leaf states it understands the last-resort extension, which a
        // last-resort package carries (a package carrying an extension its
        // own leaf does not list does not validate), and SelfRemove, which a
        // group with the service as Delivery Service requires of every leaf
        // (https://ns.another.im/mls/1); a room's group (mls/0) ignores it.
        let mut builder = KeyPackage::builder().leaf_node_capabilities(ds::ds_capabilities());
        if last_resort {
            builder = builder.mark_as_last_resort();
        }
        let bundle = builder.build(CIPHERSUITE, &self.provider, &self.signer, self.credential()).map_err(err("the key package"))?;
        let reference = bundle.key_package().hash_ref(self.provider.crypto()).map_err(err("the key package's reference"))?;
        let bytes = MlsMessageOut::from(bundle.key_package().clone()).tls_serialize_detached().map_err(err("writing the key package"))?;
        Ok((bytes, reference.as_slice().to_vec()))
    }

    /// Forget a key package this device made, by its reference: one
    /// replaced, whose welcome will not come any more.
    pub fn forget_key_package(&self, reference: &[u8]) -> Result<(), Error> {
        use openmls_traits::storage::StorageProvider as _;
        // A reference is a TLS variable-length vector on the wire.
        let wire = tls_codec::VLBytes::new(reference.to_vec()).tls_serialize_detached().map_err(err("the reference"))?;
        let reference = KeyPackageRef::tls_deserialize_exact(&wire[..]).map_err(err("the reference"))?;
        self.provider.storage().delete_key_package(&reference).map_err(err("forgetting the key package"))
    }

    /// The hash reference of a key package (it verifies first).
    pub fn key_package_ref(key_package: &[u8]) -> Result<Vec<u8>, Error> {
        let message = MlsMessageIn::tls_deserialize_exact(key_package).map_err(err("the key package"))?;
        let MlsMessageBodyIn::KeyPackage(package) = message.extract() else {
            return Err(Error("not a key package".into()));
        };
        let crypto = openmls_rust_crypto::RustCrypto::default();
        let package = package.validate(&crypto, ProtocolVersion::Mls10).map_err(err("the key package"))?;
        Ok(package.hash_ref(&crypto).map_err(err("the key package's reference"))?.as_slice().to_vec())
    }

    /// The key packages a welcome is for, by their references: which of
    /// this device's a welcome used up.
    pub fn welcome_refs(welcome: &[u8]) -> Result<Vec<Vec<u8>>, Error> {
        let message = MlsMessageIn::tls_deserialize_exact(welcome).map_err(err("the welcome"))?;
        let MlsMessageBodyIn::Welcome(welcome) = message.extract() else {
            return Err(Error("not a welcome".into()));
        };
        Ok(welcome.secrets().iter().map(|s| s.new_member().as_slice().to_vec()).collect())
    }

    /// A new group with this device its only member.
    pub fn create(&self, group_id: &[u8]) -> Result<(), Error> {
        let group =
            MlsGroup::new_with_group_id(&self.provider, &self.signer, &Self::create_config(), GroupId::from_slice(group_id), self.credential())
                .map_err(err("creating the group"))?;
        self.groups.lock().map_err(err("the groups"))?.insert(group_id.to_vec(), group);
        Ok(())
    }

    /// Whether this device is in the group, and active in it.
    pub fn has(&self, group_id: &[u8]) -> bool {
        self.with(group_id, |g| Ok(g.is_active())).unwrap_or(false)
    }

    /// The group's epoch.
    pub fn epoch(&self, group_id: &[u8]) -> Result<u64, Error> {
        self.with(group_id, |g| Ok(g.epoch().as_u64()))
    }

    /// The leaves: each one's index, identity and signature key.
    pub fn leaves(&self, group_id: &[u8]) -> Result<Vec<(u32, Vec<u8>, Vec<u8>)>, Error> {
        self.with(group_id, |g| {
            Ok(g.members().map(|m| (m.index.u32(), m.credential.serialized_content().to_vec(), m.signature_key)).collect())
        })
    }

    /// This device's own leaf index in the group.
    pub fn own_leaf(&self, group_id: &[u8]) -> Result<u32, Error> {
        self.with(group_id, |g| Ok(g.own_leaf_index().u32()))
    }

    /// The members: each one's identity and signature key.
    pub fn members(&self, group_id: &[u8]) -> Result<Vec<(Vec<u8>, Vec<u8>)>, Error> {
        self.with(group_id, |g| Ok(g.members().map(|m| (m.credential.serialized_content().to_vec(), m.signature_key)).collect()))
    }

    /// A commit that adds the devices of `key_packages`, and the welcome
    /// for them. The commit is pending: [`Device::merge`] applies it once
    /// the group saw it, [`Device::discard`] drops it when another commit
    /// came first.
    pub fn add(&self, group_id: &[u8], key_packages: &[Vec<u8>]) -> Result<(Vec<u8>, Vec<u8>), Error> {
        let mut packages = Vec::with_capacity(key_packages.len());
        for bytes in key_packages {
            let message = MlsMessageIn::tls_deserialize_exact(bytes).map_err(err("a key package"))?;
            let MlsMessageBodyIn::KeyPackage(package) = message.extract() else {
                return Err(Error("not a key package".into()));
            };
            packages.push(package.validate(self.provider.crypto(), ProtocolVersion::Mls10).map_err(err("a key package"))?);
        }
        let (commit, welcome, _info) =
            self.with(group_id, |group| group.add_members(&self.provider, &self.signer, &packages).map_err(err("adding")))?;
        Ok((
            commit.tls_serialize_detached().map_err(err("writing the commit"))?,
            welcome.tls_serialize_detached().map_err(err("writing the welcome"))?,
        ))
    }

    /// A commit that removes every member stating one of `identities`. Pending, as [`Device::add`]'s.
    pub fn remove(&self, group_id: &[u8], identities: &[Vec<u8>]) -> Result<Vec<u8>, Error> {
        let commit = self.with(group_id, |group| {
            let leaves: Vec<LeafNodeIndex> = group
                .members()
                .filter(|m| identities.iter().any(|i| i.as_slice() == m.credential.serialized_content()))
                .map(|m| m.index)
                .collect();
            if leaves.is_empty() {
                return Err(Error("no such member".into()));
            }
            Ok(group.remove_members(&self.provider, &self.signer, &leaves).map_err(err("removing"))?.0)
        })?;
        commit.tls_serialize_detached().map_err(err("writing the commit"))
    }

    /// One commit that removes the leaves `remove` (by index) and adds the
    /// devices of `key_packages` (by value, RFC 9420 §12.4.1), with the
    /// committer's path, and the welcome for those added (none when nobody
    /// is); with neither, an empty commit whose path alone refreshes this
    /// device's leaf (RFC 9420 §12.4). Pending, as [`Device::add`]'s.
    pub fn commit(&self, group_id: &[u8], key_packages: &[Vec<u8>], remove: &[u32]) -> Result<(Vec<u8>, Option<Vec<u8>>), Error> {
        let packages = Self::packages_in(&self.provider, key_packages)?;
        let bundle = self.with(group_id, |group| {
            if remove.contains(&group.own_leaf_index().u32()) {
                return Err(Error("a device cannot remove itself".into()));
            }
            group.clear_pending_proposals(self.provider.storage()).map_err(err("clearing the proposals"))?;
            group
                .commit_builder()
                .force_self_update(true)
                .propose_removals(remove.iter().map(|&l| LeafNodeIndex::new(l)))
                .propose_adds(packages)
                .load_psks(self.provider.storage())
                .map_err(err("committing"))?
                .build(self.provider.rand(), self.provider.crypto(), &self.signer, |_| true)
                .map_err(err("committing"))?
                .stage_commit(&self.provider)
                .map_err(err("committing"))
        })?;
        let (commit, welcome, _) = bundle.into_messages();
        let welcome = match welcome {
            Some(w) => Some(w.tls_serialize_detached().map_err(err("writing the welcome"))?),
            None => None,
        };
        Ok((commit.tls_serialize_detached().map_err(err("writing the commit"))?, welcome))
    }

    /// Key packages read and validated.
    fn packages_in(provider: &OpenMlsRustCrypto, key_packages: &[Vec<u8>]) -> Result<Vec<KeyPackage>, Error> {
        let mut packages = Vec::with_capacity(key_packages.len());
        for bytes in key_packages {
            let message = MlsMessageIn::tls_deserialize_exact(bytes).map_err(err("a key package"))?;
            let MlsMessageBodyIn::KeyPackage(package) = message.extract() else {
                return Err(Error("not a key package".into()));
            };
            packages.push(package.validate(provider.crypto(), ProtocolVersion::Mls10).map_err(err("a key package"))?);
        }
        Ok(packages)
    }

    /// Forget the group: this device is out of it (it dropped a group the
    /// room did not take, or leaves for a fresh welcome).
    pub fn delete(&self, group_id: &[u8]) -> Result<(), Error> {
        let mut groups = self.groups.lock().map_err(err("the groups"))?;
        let group = match groups.remove(group_id) {
            Some(g) => Some(g),
            None => MlsGroup::load(self.provider.storage(), &GroupId::from_slice(group_id)).map_err(err("reading the group"))?,
        };
        if let Some(mut group) = group {
            group.delete(self.provider.storage()).map_err(err("forgetting the group"))?;
        }
        Ok(())
    }

    /// Apply this device's own pending commit: the group saw it first.
    pub fn merge(&self, group_id: &[u8]) -> Result<u64, Error> {
        self.with(group_id, |group| {
            group.merge_pending_commit(&self.provider).map_err(err("merging"))?;
            Ok(group.epoch().as_u64())
        })
    }

    /// Drop this device's own pending commit: another one came first.
    pub fn discard(&self, group_id: &[u8]) -> Result<(), Error> {
        self.discard_keeping(group_id, false)
    }

    /// [`Device::discard`], the proposals this device holds kept when
    /// `keep_proposals`: a commit the service refused for something other
    /// than its epoch (the proposals it took up are still due).
    pub fn discard_keeping(&self, group_id: &[u8], keep_proposals: bool) -> Result<(), Error> {
        self.with(group_id, |group| {
            group.clear_pending_commit(self.provider.storage()).map_err(err("discarding"))?;
            if keep_proposals {
                return Ok(());
            }
            group.clear_pending_proposals(self.provider.storage()).map_err(err("discarding"))
        })
    }

    /// A welcome opened and staged for `group_id`, the group of that id
    /// this device holds (if any) left as it is: refused when the welcome
    /// names another group. Opening a welcome uses up the one-time key
    /// package it was made for, so a caller restores the store after one
    /// it does not take.
    fn stage(&self, welcome: &[u8], group_id: &[u8]) -> Result<StagedWelcome, Error> {
        self.stage_with(welcome, group_id, &Self::join_config())
    }

    pub(crate) fn stage_with(&self, welcome: &[u8], group_id: &[u8], config: &MlsGroupJoinConfig) -> Result<StagedWelcome, Error> {
        let message = MlsMessageIn::tls_deserialize_exact(welcome).map_err(err("the welcome"))?;
        let MlsMessageBodyIn::Welcome(welcome) = message.extract() else {
            return Err(Error("not a welcome".into()));
        };
        let processed =
            ProcessedWelcome::new_from_welcome(&self.provider, config, welcome).map_err(err("the welcome"))?;
        if processed.unverified_group_info().group_id().as_slice() != group_id {
            return Err(Error("the welcome is for another group".into()));
        }
        JoinBuilder::new(&self.provider, processed).replace_old_group().build().map_err(err("the welcome"))
    }

    /// The store as it is now, for [`Device::restore`].
    fn snapshot(&self) -> Result<HashMap<Vec<u8>, Vec<u8>>, Error> {
        Ok(self.provider.storage().values.read().map_err(err("the store"))?.clone())
    }

    /// The store put back as [`Device::snapshot`] took it. The groups in
    /// use stay as they are: between the two only a welcome was opened.
    fn restore(&self, before: HashMap<Vec<u8>, Vec<u8>>) -> Result<(), Error> {
        *self.provider.storage().values.write().map_err(err("the store"))? = before;
        Ok(())
    }

    /// Who made a welcome for `group_id`, without taking it: the identity
    /// and signature key of the member that signed its group info (the
    /// signature verified against the welcome's tree), and the epoch it
    /// would join at. Changes nothing, the key package it would use up
    /// included; refused when the welcome names another group.
    pub fn welcome_sender(&self, welcome: &[u8], group_id: &[u8]) -> Result<(Vec<u8>, Vec<u8>, u64), Error> {
        let before = self.snapshot()?;
        let result = self.stage(welcome, group_id).and_then(|staged| {
            let sender = staged.welcome_sender().map_err(err("the welcome's sender"))?;
            Ok((
                sender.credential().serialized_content().to_vec(),
                sender.signature_key().as_slice().to_vec(),
                staged.group_context().epoch().as_u64(),
            ))
        });
        self.restore(before)?;
        result
    }

    /// The leaves of the group a welcome for `group_id` would join, as
    /// [`Device::leaves`] has them (index, identity, signature key), without
    /// taking it: whether it carries a group this device holds on. Changes
    /// nothing; refused when the welcome names another group.
    pub fn welcome_members(&self, welcome: &[u8], group_id: &[u8]) -> Result<Vec<(u32, Vec<u8>, Vec<u8>)>, Error> {
        let before = self.snapshot()?;
        let result = self.stage(welcome, group_id).map(|staged| {
            staged.members().map(|m| (m.index.u32(), m.credential.serialized_content().to_vec(), m.signature_key)).collect()
        });
        self.restore(before)?;
        result
    }

    /// Join the group `group_id` by a welcome; its id. Refused, before
    /// anything changes, when the welcome names another group. A group of
    /// that id this device was in is dropped once the welcome opened: the
    /// welcome replaces it (a device that fell out of step and asked to be
    /// added again; the caller decides whether a welcome is one to take).
    /// A welcome that does not open changes nothing.
    pub fn join(&self, welcome: &[u8], group_id: &[u8]) -> Result<Vec<u8>, Error> {
        let before = self.snapshot()?;
        let result = self.stage(welcome, group_id).and_then(|staged| {
            self.delete(group_id)?;
            let group = staged.into_group(&self.provider).map_err(err("joining"))?;
            let id = group.group_id().as_slice().to_vec();
            self.groups.lock().map_err(err("the groups"))?.insert(id.clone(), group);
            Ok(id)
        });
        if result.is_err() {
            self.restore(before)?;
        }
        result
    }

    /// Encrypt an application message to the group.
    pub fn encrypt(&self, group_id: &[u8], plaintext: &[u8]) -> Result<Vec<u8>, Error> {
        self.with(group_id, |group| group.create_message(&self.provider, &self.signer, plaintext).map_err(err("encrypting")))?
            .tls_serialize_detached()
            .map_err(err("writing the message"))
    }

    /// The group and epoch a message of the group says it is for, without
    /// opening it: what the caller orders commits by.
    pub fn peek(message: &[u8]) -> Result<(Vec<u8>, u64, bool), Error> {
        let message = MlsMessageIn::tls_deserialize_exact(message).map_err(err("the message"))?;
        let protocol: ProtocolMessage = message.try_into_protocol_message().map_err(err("the message"))?;
        let handshake = matches!(protocol.content_type(), ContentType::Commit | ContentType::Proposal);
        Ok((protocol.group_id().as_slice().to_vec(), protocol.epoch().as_u64(), handshake))
    }

    /// Open a message of a group this device is in; a commit is applied.
    pub fn process(&self, message: &[u8]) -> Result<Processed, Error> {
        self.process_with(message, None)
    }

    /// [`Device::process`] for a service's group (https://ns.another.im/mls/1):
    /// a commit or proposal that adds anyone is refused, and a handshake
    /// whose sender's credential does not state `stamped` (the bare JID
    /// the service stamped on it; empty: not checked) is refused too --
    /// in both cases before anything is applied: the group stays where it
    /// was. Nobody joins such a group but by their own external commit.
    pub fn process_ds(&self, message: &[u8], stamped: &[u8]) -> Result<Processed, Error> {
        self.process_with(message, Some(stamped))
    }

    fn process_with(&self, message: &[u8], ds: Option<&[u8]>) -> Result<Processed, Error> {
        let message = MlsMessageIn::tls_deserialize_exact(message).map_err(err("the message"))?;
        let protocol: ProtocolMessage = message.try_into_protocol_message().map_err(err("the message"))?;
        let id = protocol.group_id().as_slice().to_vec();
        self.with(&id, |group| {
            let processed = group.process_message(&self.provider, protocol).map_err(err("opening"))?;
            let sender = processed.credential().serialized_content().to_vec();
            let external = matches!(processed.sender(), Sender::NewMemberCommit);
            if let Some(stamped) = ds {
                let handshake = matches!(
                    processed.content(),
                    ProcessedMessageContent::StagedCommitMessage(_) | ProcessedMessageContent::ProposalMessage(_)
                );
                let member = matches!(processed.sender(), Sender::Member(_) | Sender::NewMemberCommit);
                if handshake && member && !stamped.is_empty() && !ds::credential_names(&sender, stamped) {
                    return Err(Error("refused: the sender's credential is not the JID the service stamped".into()));
                }
                match processed.content() {
                    ProcessedMessageContent::StagedCommitMessage(staged) if staged.add_proposals().next().is_some() => {
                        return Err(Error("refused: a commit that adds a member".into()));
                    }
                    ProcessedMessageContent::StagedCommitMessage(staged) => {
                        ds::commit_allowed(group, &sender, staged).map_err(|why| Error(format!("refused: {why}")))?;
                    }
                    ProcessedMessageContent::ProposalMessage(p) if matches!(p.proposal(), Proposal::Add(_)) => {
                        return Err(Error("refused: an add proposal".into()));
                    }
                    ProcessedMessageContent::ProposalMessage(p) => {
                        ds::proposal_allowed(group, p.sender(), p.proposal()).map_err(|why| Error(format!("refused: {why}")))?;
                    }
                    _ => {}
                }
            }
            match processed.into_content() {
                ProcessedMessageContent::ApplicationMessage(m) => Ok(Processed::Application { sender, plaintext: m.into_bytes() }),
                ProcessedMessageContent::StagedCommitMessage(staged) => {
                    group.merge_staged_commit(&self.provider, *staged).map_err(err("applying the commit"))?;
                    Ok(Processed::Commit { epoch: group.epoch().as_u64(), active: group.is_active(), committer: sender, external })
                }
                ProcessedMessageContent::ProposalMessage(p) => {
                    let from = match p.sender() {
                        Sender::Member(l) => format!("member:{}", l.u32()),
                        Sender::External(i) => format!("external:{}", ds::sender_index(i)),
                        other => format!("{other:?}"),
                    };
                    let (kind, leaf) = match p.proposal() {
                        Proposal::Remove(r) => ("remove".to_string(), Some(r.removed().u32())),
                        Proposal::SelfRemove => ("self_remove".to_string(), None),
                        other => (format!("{:?}", other.proposal_type()).to_lowercase(), None),
                    };
                    // The service is an external sender for Removes only
                    // (https://ns.another.im/mls/1 §8): any other external
                    // proposal (an Add: a ghost device) is refused and never
                    // kept. OpenMLS itself would keep it.
                    if matches!(p.sender(), Sender::External(_)) && kind != "remove" {
                        return Err(Error(format!("an external {kind} proposal is refused")));
                    }
                    group.store_pending_proposal(self.provider.storage(), *p).map_err(err("keeping the proposal"))?;
                    Ok(Processed::Proposal { kind, from, leaf })
                }
                // A new member asking to be added (an external Add of itself):
                // refused as any external Add is.
                ProcessedMessageContent::ExternalJoinProposalMessage(_) => Err(Error("an external join proposal is refused".into())),
                // This device's own message or pending commit, handed back:
                // the caller knows its own (it matches its pending commit
                // and remembers what it sealed).
                _ => Err(Error("this device's own message".into())),
            }
        })
    }
}
