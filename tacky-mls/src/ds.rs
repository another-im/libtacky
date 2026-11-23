//! The service as Delivery Service (https://ns.another.im/mls/1, the MUX
//! component's MLS text channels; docs/protocol/mls-1.md).
//!
//! Two halves:
//! - the device's side of such a group, more [`Device`] operations: a group
//!   made for a service (its one external sender in `external_senders`,
//!   handshakes as PublicMessage for the service to check, SelfRemove
//!   required of every leaf), its GroupInfo exported and a served one
//!   inspected, a join by external commit from a served GroupInfo, a
//!   SelfRemove, a commit that keeps the proposals the device holds;
//! - a [`Service`]: what the component runs, a signature key named in every
//!   group's external_senders, the public state of each group (OpenMLS's
//!   `PublicGroup`, from the GroupInfo a committer hands in) to check
//!   commits against, and external Remove proposals.

use std::collections::HashMap;

use openmls::messages::group_info::VerifiableGroupInfo;
use openmls::prelude::tls_codec::{Deserialize as _, Serialize as _, Size as _};
use openmls::prelude::*;
use openmls_basic_credential::SignatureKeyPair;
use openmls_rust_crypto::OpenMlsRustCrypto;

use crate::{CIPHERSUITE, Device, Error, PAST_EPOCHS, err};

/// Handshake in the clear for the service to check, application messages
/// encrypted (OpenMLS encrypts those whatever the policy says).
pub const DS_WIRE_FORMAT: WireFormatPolicy = MIXED_PLAINTEXT_WIRE_FORMAT_POLICY;

/// What a leaf states it supports: the last-resort extension (a last-resort
/// key package carries it) and SelfRemove (draft-ietf-mls-extensions,
/// proposal type 0x000a), which a service's group requires.
pub fn ds_capabilities() -> Capabilities {
    Capabilities::new(None, None, Some(&[ExtensionType::LastResort]), Some(&[ProposalType::SelfRemove]), None)
}

/// Whether a credential (`<bare JID>/<device>/<signature>`, mls/0's
/// shape) states the bare JID `jid`, case aside.
pub fn credential_names(credential: &[u8], jid: &[u8]) -> bool {
    let named = credential.split(|&b| b == b'/').next().unwrap_or_default();
    named.eq_ignore_ascii_case(jid)
}

/// An external sender's index as a number.
pub(crate) fn sender_index(index: &SenderExtensionIndex) -> u32 {
    // SenderExtensionIndex keeps its number to the crate; its TLS form is
    // the u32 itself.
    let bytes = index.tls_serialize_detached().unwrap_or_default();
    bytes.try_into().map(u32::from_be_bytes).unwrap_or(u32::MAX)
}

fn ds_create_config(senders: ExternalSendersExtension) -> Result<MlsGroupCreateConfig, Error> {
    let extensions = Extensions::from_vec(vec![
        Extension::ExternalSenders(senders),
        Extension::RequiredCapabilities(RequiredCapabilitiesExtension::new(&[], &[ProposalType::SelfRemove], &[])),
    ])
    .map_err(err("the group's extensions"))?;
    Ok(MlsGroupCreateConfig::builder()
        .ciphersuite(CIPHERSUITE)
        .use_ratchet_tree_extension(true)
        .max_past_epochs(PAST_EPOCHS)
        .wire_format_policy(DS_WIRE_FORMAT)
        .capabilities(ds_capabilities())
        .with_group_context_extensions(extensions)
        .build())
}

fn ds_join_config() -> MlsGroupJoinConfig {
    MlsGroupJoinConfig::builder()
        .use_ratchet_tree_extension(true)
        .max_past_epochs(PAST_EPOCHS)
        .wire_format_policy(DS_WIRE_FORMAT)
        .build()
}

fn group_info_in(bytes: &[u8]) -> Result<VerifiableGroupInfo, Error> {
    let message = MlsMessageIn::tls_deserialize_exact(bytes).map_err(err("the group info"))?;
    match message.extract() {
        MlsMessageBodyIn::GroupInfo(info) => Ok(info),
        _ => Err(Error("not a group info".into())),
    }
}

/// One external sender as RFC 9420 §12.1.8.1 writes it (TLS): signature key
/// and a basic credential stating `identity`. What a service publishes
/// (`mls#external-sender`) and what a group's extension holds.
pub fn external_sender(identity: &[u8], signature_key: &[u8]) -> Result<Vec<u8>, Error> {
    ExternalSender::new(signature_key.to_vec().into(), BasicCredential::new(identity.to_vec()).into())
        .tls_serialize_detached()
        .map_err(err("writing the external sender"))
}

fn external_sender_in(bytes: &[u8]) -> Result<ExternalSender, Error> {
    ExternalSender::tls_deserialize_exact(bytes).map_err(err("the external sender"))
}

fn senders_out(senders: Option<&ExternalSendersExtension>) -> Result<Vec<Vec<u8>>, Error> {
    senders
        .map(|s| s.iter().map(|e| e.tls_serialize_detached().map_err(err("writing an external sender"))).collect())
        .unwrap_or_else(|| Ok(Vec::new()))
}

/// Sizes of what a service stores and serves for one group.
#[derive(Debug, Clone, Copy)]
pub struct GroupInfoSizes {
    /// GroupInfo with the ratchet_tree extension.
    pub with_tree: usize,
    /// GroupInfo without it (ratchet-tree-options' distributionService).
    pub without_tree: usize,
    /// The ratchet tree alone, TLS-serialised.
    pub tree: usize,
}

/// A GroupInfo a service served, checked: its signature verified against
/// the leaf of the tree that signed it, the tree verified (every leaf's
/// signature, the parent hashes).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GroupInfoView {
    /// The group's id.
    pub group_id: Vec<u8>,
    /// The epoch the GroupInfo describes.
    pub epoch: u64,
    /// The leaf that signed it.
    pub signer: u32,
    /// The group's external_senders, each as [`external_sender`] writes one.
    pub external_senders: Vec<Vec<u8>>,
    /// Every leaf: index, identity, signature key.
    pub leaves: Vec<(u32, Vec<u8>, Vec<u8>)>,
}

/// Check a served GroupInfo (the tree inside it, or `tree` beside it) and
/// say what it holds, changing nothing: what a joiner looks at before its
/// external commit.
pub fn inspect_group_info(group_info: &[u8], tree: Option<&[u8]>) -> Result<GroupInfoView, Error> {
    let info = group_info_in(group_info)?;
    let tree = match (info.extensions().ratchet_tree(), tree) {
        (_, Some(t)) => RatchetTreeIn::tls_deserialize_exact(t).map_err(err("the tree"))?,
        (Some(t), None) => t.ratchet_tree().clone(),
        (None, None) => return Err(Error("the group info has no tree".into())),
    };
    let provider = OpenMlsRustCrypto::default();
    let (group, verified) = PublicGroup::from_external(provider.crypto(), provider.storage(), tree, info, ProposalStore::new())
        .map_err(err("the group info"))?;
    // GroupInfoTBS ends with the signer's leaf index (uint32), and the
    // signature follows the TBS: OpenMLS keeps the field to itself.
    let all = verified.tls_serialize_detached().map_err(err("the group info"))?;
    let tail = all.len().checked_sub(verified.signature().tls_serialized_len() + 4).ok_or_else(|| Error("the group info is short".into()))?;
    let signer = u32::from_be_bytes(all[tail..tail + 4].try_into().map_err(err("the group info's signer"))?);
    Ok(GroupInfoView {
        group_id: group.group_id().as_slice().to_vec(),
        epoch: group.group_context().epoch().as_u64(),
        signer,
        external_senders: senders_out(group.group_context().extensions().external_senders())?,
        leaves: group.members().map(|m| (m.index.u32(), m.credential.serialized_content().to_vec(), m.signature_key)).collect(),
    })
}

impl Device {
    /// A new group made for a service: `external_senders` (identity,
    /// signature key) in its context, handshake as PublicMessage, SelfRemove
    /// required.
    pub fn create_ds(&self, group_id: &[u8], external_senders: &[(Vec<u8>, Vec<u8>)]) -> Result<(), Error> {
        let senders = external_senders
            .iter()
            .map(|(identity, key)| ExternalSender::new(key.clone().into(), BasicCredential::new(identity.clone()).into()))
            .collect();
        self.create_ds_with(group_id, senders)
    }

    /// [`Device::create_ds`] with the external senders as the service
    /// published them (each as [`external_sender`] writes one).
    pub fn create_ds_raw(&self, group_id: &[u8], external_senders: &[Vec<u8>]) -> Result<(), Error> {
        let senders = external_senders.iter().map(|b| external_sender_in(b)).collect::<Result<_, _>>()?;
        self.create_ds_with(group_id, senders)
    }

    fn create_ds_with(&self, group_id: &[u8], senders: ExternalSendersExtension) -> Result<(), Error> {
        let group = MlsGroup::new_with_group_id(
            &self.provider,
            &self.signer,
            &ds_create_config(senders)?,
            GroupId::from_slice(group_id),
            self.credential(),
        )
        .map_err(err("creating the group"))?;
        self.groups.lock().map_err(err("the groups"))?.insert(group_id.to_vec(), group);
        Ok(())
    }

    /// A key package (its leaf supports SelfRemove, as every package of
    /// this device's does now): [`Device::key_package`].
    pub fn key_package_ds(&self) -> Result<Vec<u8>, Error> {
        self.key_package()
    }

    /// The group's external_senders, each as [`external_sender`] writes
    /// one: what a member compares with the service's published one.
    pub fn external_senders(&self, group_id: &[u8]) -> Result<Vec<Vec<u8>>, Error> {
        self.with(group_id, |g| senders_out(g.extensions().external_senders()))
    }

    /// The group's GroupInfo, signed by this device, with the ratchet tree
    /// in it when `with_tree` (and the external_pub either way): what a
    /// committer hands the service after its commit.
    pub fn group_info(&self, group_id: &[u8], with_tree: bool) -> Result<Vec<u8>, Error> {
        self.with(group_id, |g| g.export_group_info(self.provider.crypto(), &self.signer, with_tree).map_err(err("the group info")))?
            .tls_serialize_detached()
            .map_err(err("writing the group info"))
    }

    /// The ratchet tree alone (served beside a tree-less GroupInfo).
    pub fn ratchet_tree(&self, group_id: &[u8]) -> Result<Vec<u8>, Error> {
        self.with(group_id, |g| g.export_ratchet_tree().tls_serialize_detached().map_err(err("writing the tree")))
    }

    /// The three sizes of [`GroupInfoSizes`].
    pub fn group_info_sizes(&self, group_id: &[u8]) -> Result<GroupInfoSizes, Error> {
        Ok(GroupInfoSizes {
            with_tree: self.group_info(group_id, true)?.len(),
            without_tree: self.group_info(group_id, false)?.len(),
            tree: self.ratchet_tree(group_id)?.len(),
        })
    }

    /// Join the group `group_id` by an external commit from a GroupInfo
    /// alone (the tree inside it, or `tree` beside it); the commit to hand
    /// the service. OpenMLS 0.9 applies it at once (`finalize` merges): when
    /// the service refuses it (another commit came first), [`Device::delete`]
    /// and join again from the newer GroupInfo.
    pub fn join_external(&self, group_info: &[u8], tree: Option<&[u8]>, group_id: &[u8]) -> Result<Vec<u8>, Error> {
        self.join_external_with(group_info, tree, group_id, &[])
    }

    /// [`Device::join_external`], the external commit also taking up
    /// `self_removes` (SelfRemove proposals the service holds: OpenMLS lets
    /// an external commit cover those and nothing else).
    pub fn join_external_with(&self, group_info: &[u8], tree: Option<&[u8]>, group_id: &[u8], self_removes: &[Vec<u8>]) -> Result<Vec<u8>, Error> {
        let mut proposals = Vec::with_capacity(self_removes.len());
        for bytes in self_removes {
            let message = MlsMessageIn::tls_deserialize_exact(bytes).map_err(err("a proposal"))?;
            match message.extract() {
                MlsMessageBodyIn::PublicMessage(m) => proposals.push(m),
                _ => return Err(Error("a proposal is no PublicMessage".into())),
            }
        }
        let info = group_info_in(group_info)?;
        if info.group_id().as_slice() != group_id {
            return Err(Error("the group info is for another group".into()));
        }
        let mut builder = MlsGroup::external_commit_builder().with_config(ds_join_config()).with_proposals(proposals);
        if let Some(tree) = tree {
            builder = builder.with_ratchet_tree(RatchetTreeIn::tls_deserialize_exact(tree).map_err(err("the tree"))?);
        }
        // A group of that id this device held (one the service never took)
        // goes: the external commit replaces it.
        self.delete(group_id)?;
        let (group, bundle) = builder
            .build_group(&self.provider, info, self.credential())
            .map_err(err("the external commit"))?
            .leaf_node_parameters(LeafNodeParameters::builder().with_capabilities(ds_capabilities()).build())
            .load_psks(self.provider.storage())
            .map_err(err("the external commit"))?
            .build(self.provider.rand(), self.provider.crypto(), &self.signer, |_| true)
            .map_err(err("the external commit"))?
            .finalize(&self.provider)
            .map_err(err("the external commit"))?;
        let (commit, _, _) = bundle.into_messages();
        self.groups.lock().map_err(err("the groups"))?.insert(group_id.to_vec(), group);
        commit.tls_serialize_detached().map_err(err("writing the commit"))
    }

    /// Join a service's group by a welcome (an offline invitee a member
    /// added from its PEP key package): as [`Device::join`], with the
    /// service's wire format (the policy is local, not in the group
    /// context). A welcome that does not open changes nothing.
    pub fn join_ds(&self, welcome: &[u8], group_id: &[u8]) -> Result<Vec<u8>, Error> {
        let before = self.snapshot()?;
        let result = self.stage_with(welcome, group_id, &ds_join_config()).and_then(|staged| {
            self.delete(group_id)?;
            let group = staged.into_group(&self.provider).map_err(err("joining"))?;
            self.groups.lock().map_err(err("the groups"))?.insert(group_id.to_vec(), group);
            Ok(group_id.to_vec())
        });
        if result.is_err() {
            self.restore(before)?;
        }
        result
    }

    /// Leave by a SelfRemove proposal (draft-ietf-mls-extensions): another
    /// member's commit, or a joiner's external commit, takes it up.
    pub fn self_remove(&self, group_id: &[u8]) -> Result<Vec<u8>, Error> {
        self.with(group_id, |g| g.leave_group_via_self_remove(&self.provider, &self.signer).map_err(err("leaving")))?
            .tls_serialize_detached()
            .map_err(err("writing the proposal"))
    }

    /// A plain Remove proposal of this device's own leaf (RFC 9420
    /// §12.1.3). Not a way to leave a service's group: it dies with its
    /// epoch and no external commit takes it up; [`Device::self_remove`] is.
    pub fn self_remove_plain(&self, group_id: &[u8]) -> Result<Vec<u8>, Error> {
        self.with(group_id, |g| g.leave_group(&self.provider, &self.signer).map_err(err("leaving")))?
            .tls_serialize_detached()
            .map_err(err("writing the proposal"))
    }

    /// A commit of every proposal this device holds (external Removes,
    /// SelfRemoves) with its own path; pending, as [`Device::commit`]'s.
    pub fn commit_pending(&self, group_id: &[u8]) -> Result<(Vec<u8>, Option<Vec<u8>>), Error> {
        let (commit, welcome, _) = self.commit_ds(group_id, &[], &[])?;
        Ok((commit, welcome))
    }

    /// One commit of the proposals this device holds (the service's
    /// external Removes, SelfRemoves, Updates: a service refuses a commit
    /// that leaves a Remove it holds out) plus the leaves `remove` and the
    /// devices of `key_packages`, with the committer's path; the welcome
    /// for those added; and the GroupInfo after it (with the tree and the
    /// external_pub, signed by this device), which the commit hands the
    /// service. Pending, as [`Device::commit`]'s (which drops the held
    /// proposals first, mls/0's rule): merged on the service's verdict.
    pub fn commit_ds(&self, group_id: &[u8], key_packages: &[Vec<u8>], remove: &[u32]) -> Result<(Vec<u8>, Option<Vec<u8>>, Vec<u8>), Error> {
        let packages = Self::packages_in(&self.provider, key_packages)?;
        let bundle = self.with(group_id, |group| {
            if remove.contains(&group.own_leaf_index().u32()) {
                return Err(Error("a device cannot remove itself".into()));
            }
            group
                .commit_builder()
                .consume_proposal_store(true)
                .force_self_update(true)
                .propose_removals(remove.iter().map(|&l| LeafNodeIndex::new(l)))
                .propose_adds(packages)
                .load_psks(self.provider.storage())
                .map_err(err("committing"))?
                .create_group_info(true)
                .use_ratchet_tree_extension(true)
                .build(self.provider.rand(), self.provider.crypto(), &self.signer, |_| true)
                .map_err(err("committing"))?
                .stage_commit(&self.provider)
                .map_err(err("committing"))
        })?;
        let (commit, welcome, info) = bundle.into_messages();
        let welcome = match welcome {
            Some(w) => Some(w.tls_serialize_detached().map_err(err("writing the welcome"))?),
            None => None,
        };
        let info = info.ok_or_else(|| Error("the commit made no group info".into()))?;
        Ok((
            commit.tls_serialize_detached().map_err(err("writing the commit"))?,
            welcome,
            info.tls_serialize_detached().map_err(err("writing the group info"))?,
        ))
    }

    /// How many proposals this device holds for the next commit.
    pub fn pending_proposals(&self, group_id: &[u8]) -> Result<usize, Error> {
        self.with(group_id, |g| Ok(g.pending_proposals().count()))
    }

    /// A secret of the group's current epoch (RFC 9420 §8.5, the exporter):
    /// `length` bytes for `label` and `context`, the same on every member.
    pub fn export_secret(&self, group_id: &[u8], label: &str, context: &[u8], length: usize) -> Result<Vec<u8>, Error> {
        self.with(group_id, |g| g.export_secret(self.provider.crypto(), label, context, length).map_err(err("exporting")))
    }
}

/// What the DS made of a handshake message it was handed.
#[derive(Debug, PartialEq, Eq)]
pub enum Verdict {
    /// A commit, valid for the current epoch, applied to the public state.
    Commit {
        /// The epoch the group is in now.
        epoch: u64,
        /// Whether a new member committed it (an external commit).
        external: bool,
        /// The leaves it removed.
        removed: Vec<u32>,
        /// The identities it added (by Add or by the external commit).
        added: Vec<Vec<u8>>,
    },
    /// A proposal, kept to check the commit that takes it up.
    Proposal,
}

/// The component's side: one signature key, the public state of the
/// groups it is the DS of.
pub struct Service {
    provider: OpenMlsRustCrypto,
    signer: SignatureKeyPair,
    identity: Vec<u8>,
    groups: HashMap<Vec<u8>, PublicGroup>,
}

impl std::fmt::Debug for Service {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Service").field("identity", &String::from_utf8_lossy(&self.identity)).finish_non_exhaustive()
    }
}

impl Service {
    /// A service with a fresh signature key, stating `identity` (the
    /// component's JID).
    pub fn new(identity: &[u8]) -> Result<Self, Error> {
        let signer = SignatureKeyPair::new(CIPHERSUITE.signature_algorithm()).map_err(err("the signature key"))?;
        Ok(Self { provider: OpenMlsRustCrypto::default(), signer, identity: identity.to_vec(), groups: HashMap::new() })
    }

    /// The service's signature key, and as a group's external sender entry.
    pub fn signature_key(&self) -> Vec<u8> {
        self.signer.to_public_vec()
    }

    /// (identity, signature key): what goes into `external_senders`.
    pub fn external_sender(&self) -> (Vec<u8>, Vec<u8>) {
        (self.identity.clone(), self.signature_key())
    }

    /// Take a GroupInfo a committer handed in as the group's state: its
    /// signature and tree verified (OpenMLS `PublicGroup::from_external`).
    /// The group id and epoch.
    pub fn track(&mut self, group_info: &[u8], tree: Option<&[u8]>) -> Result<(Vec<u8>, u64), Error> {
        let info = group_info_in(group_info)?;
        let tree = match info.extensions().ratchet_tree() {
            Some(t) => t.ratchet_tree().clone(),
            None => RatchetTreeIn::tls_deserialize_exact(tree.ok_or_else(|| Error("no tree".into()))?).map_err(err("the tree"))?,
        };
        let (group, _info) = PublicGroup::from_external(self.provider.crypto(), self.provider.storage(), tree, info, ProposalStore::new())
            .map_err(err("the group info"))?;
        let id = group.group_id().as_slice().to_vec();
        let epoch = group.group_context().epoch().as_u64();
        self.groups.insert(id.clone(), group);
        Ok((id, epoch))
    }

    /// The group's epoch as the DS has it.
    pub fn epoch(&self, group_id: &[u8]) -> Result<u64, Error> {
        Ok(self.group(group_id)?.group_context().epoch().as_u64())
    }

    fn group(&self, group_id: &[u8]) -> Result<&PublicGroup, Error> {
        self.groups.get(group_id).ok_or_else(|| Error("no such group".into()))
    }

    /// The leaves: index, identity, signature key.
    pub fn leaves(&self, group_id: &[u8]) -> Result<Vec<(u32, Vec<u8>, Vec<u8>)>, Error> {
        Ok(self.group(group_id)?.members().map(|m| (m.index.u32(), m.credential.serialized_content().to_vec(), m.signature_key)).collect())
    }

    /// Check a handshake message (PublicMessage) against the group's state:
    /// a commit for another epoch, badly signed or not applying is refused
    /// (the IQ's `conflict` / `bad-request`); a valid one is applied.
    pub fn check(&mut self, message: &[u8]) -> Result<Verdict, Error> {
        let message = MlsMessageIn::tls_deserialize_exact(message).map_err(err("the message"))?;
        let protocol: ProtocolMessage = message.try_into_protocol_message().map_err(err("the message"))?;
        let id = protocol.group_id().as_slice().to_vec();
        let group = self.groups.get_mut(&id).ok_or_else(|| Error("no such group".into()))?;
        let processed = group.process_message(self.provider.crypto(), protocol).map_err(err("checking"))?;
        let external = matches!(processed.sender(), Sender::NewMemberCommit);
        let joiner = processed.credential().serialized_content().to_vec();
        match processed.into_content() {
            ProcessedMessageContent::StagedCommitMessage(staged) => {
                let mut removed: Vec<u32> = staged.remove_proposals().map(|p| p.remove_proposal().removed().u32()).collect();
                // SelfRemoves name no leaf: the sender's own is the one.
                removed.extend(staged.queued_proposals().filter_map(|q| match (q.proposal(), q.sender()) {
                    (Proposal::SelfRemove, Sender::Member(l)) => Some(l.u32()),
                    _ => None,
                }));
                let mut added: Vec<Vec<u8>> =
                    staged.add_proposals().map(|p| p.add_proposal().key_package().leaf_node().credential().serialized_content().to_vec()).collect();
                if external {
                    added.push(joiner);
                }
                group.merge_commit(self.provider.storage(), *staged).map_err(err("applying"))?;
                Ok(Verdict::Commit { epoch: group.group_context().epoch().as_u64(), external, removed, added })
            }
            ProcessedMessageContent::ProposalMessage(p) => {
                group.add_proposal(self.provider.storage(), *p).map_err(err("keeping the proposal"))?;
                Ok(Verdict::Proposal)
            }
            other => Err(Error(format!("not a handshake the DS takes: {other:?}"))),
        }
    }

    /// An external Remove proposal of `leaf`, signed as external sender
    /// `sender_index` at the group's current epoch. The DS hands it to
    /// [`Service::check`] too before the fan-out, so the commit that takes
    /// it up checks.
    pub fn remove(&self, group_id: &[u8], leaf: u32, sender_index: u32) -> Result<Vec<u8>, Error> {
        let epoch = self.group(group_id)?.group_context().epoch();
        let message = ExternalProposal::new_remove::<OpenMlsRustCrypto>(
            LeafNodeIndex::new(leaf),
            GroupId::from_slice(group_id),
            epoch,
            &self.signer,
            SenderExtensionIndex::new(sender_index),
        )
        .map_err(err("the remove proposal"))?;
        message.tls_serialize_detached().map_err(err("writing the proposal"))
    }

    /// An external Add proposal: what a hostile service would send (the
    /// ghost device); clients must refuse it.
    pub fn add(&self, group_id: &[u8], key_package: &[u8], sender_index: u32) -> Result<Vec<u8>, Error> {
        let epoch = self.group(group_id)?.group_context().epoch();
        let message = MlsMessageIn::tls_deserialize_exact(key_package).map_err(err("the key package"))?;
        let MlsMessageBodyIn::KeyPackage(package) = message.extract() else {
            return Err(Error("not a key package".into()));
        };
        let package = package.validate(self.provider.crypto(), ProtocolVersion::Mls10).map_err(err("the key package"))?;
        ExternalProposal::new_add::<OpenMlsRustCrypto>(package, GroupId::from_slice(group_id), epoch, &self.signer, SenderExtensionIndex::new(sender_index))
            .map_err(err("the add proposal"))?
            .tls_serialize_detached()
            .map_err(err("writing the proposal"))
    }
}
