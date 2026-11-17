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

/// The one ciphersuite spoken: the RFC's mandatory one.
pub const CIPHERSUITE: Ciphersuite = Ciphersuite::MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519;

/// How many epochs back a message is still opened: a message sent just
/// before a commit, which the room relays just after it.
const PAST_EPOCHS: usize = 8;

/// Why an operation failed, in words for a log.
#[derive(Debug)]
pub struct Error(pub String);

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Error {}

fn err<E: std::fmt::Debug>(what: &str) -> impl FnOnce(E) -> Error + '_ {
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
    },
    /// A proposal, kept for a later commit.
    Proposal,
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
        let bundle = KeyPackage::builder()
            .build(CIPHERSUITE, &self.provider, &self.signer, self.credential())
            .map_err(err("the key package"))?;
        MlsMessageOut::from(bundle.key_package().clone()).tls_serialize_detached().map_err(err("writing the key package"))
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

    /// Apply this device's own pending commit: the group saw it first.
    pub fn merge(&self, group_id: &[u8]) -> Result<u64, Error> {
        self.with(group_id, |group| {
            group.merge_pending_commit(&self.provider).map_err(err("merging"))?;
            Ok(group.epoch().as_u64())
        })
    }

    /// Drop this device's own pending commit: another one came first.
    pub fn discard(&self, group_id: &[u8]) -> Result<(), Error> {
        self.with(group_id, |group| group.clear_pending_commit(self.provider.storage()).map_err(err("discarding")))
    }

    /// Join the group a welcome names; its id.
    pub fn join(&self, welcome: &[u8]) -> Result<Vec<u8>, Error> {
        let message = MlsMessageIn::tls_deserialize_exact(welcome).map_err(err("the welcome"))?;
        let MlsMessageBodyIn::Welcome(welcome) = message.extract() else {
            return Err(Error("not a welcome".into()));
        };
        let group = StagedWelcome::new_from_welcome(&self.provider, &Self::join_config(), welcome, None)
            .map_err(err("the welcome"))?
            .into_group(&self.provider)
            .map_err(err("joining"))?;
        let id = group.group_id().as_slice().to_vec();
        self.groups.lock().map_err(err("the groups"))?.insert(id.clone(), group);
        Ok(id)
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
        let message = MlsMessageIn::tls_deserialize_exact(message).map_err(err("the message"))?;
        let protocol: ProtocolMessage = message.try_into_protocol_message().map_err(err("the message"))?;
        let id = protocol.group_id().as_slice().to_vec();
        self.with(&id, |group| {
            let processed = group.process_message(&self.provider, protocol).map_err(err("opening"))?;
            let sender = processed.credential().serialized_content().to_vec();
            match processed.into_content() {
                ProcessedMessageContent::ApplicationMessage(m) => Ok(Processed::Application { sender, plaintext: m.into_bytes() }),
                ProcessedMessageContent::StagedCommitMessage(staged) => {
                    group.merge_staged_commit(&self.provider, *staged).map_err(err("applying the commit"))?;
                    Ok(Processed::Commit { epoch: group.epoch().as_u64(), active: group.is_active() })
                }
                ProcessedMessageContent::ProposalMessage(p) => {
                    group.store_pending_proposal(self.provider.storage(), *p).map_err(err("keeping the proposal"))?;
                    Ok(Processed::Proposal)
                }
                ProcessedMessageContent::ExternalJoinProposalMessage(_) => Ok(Processed::Proposal),
            }
        })
    }
}
