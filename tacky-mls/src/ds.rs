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

use openmls::messages::group_info::{GroupInfo, VerifiableGroupInfo};
#[cfg(feature = "testing")]
use openmls::schedule::PreSharedKeyId;
use openmls::prelude::tls_codec::{Deserialize as _, Serialize as _, Size as _};
use openmls::prelude::*;
use openmls_basic_credential::SignatureKeyPair;
use openmls_rust_crypto::{MemoryStorage, OpenMlsRustCrypto};
use serde::{Deserialize, Serialize};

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

/// The bare JID a credential states (`<bare JID>/<device>/<sig>`).
fn jid_of(credential: &[u8]) -> &[u8] {
    credential.split(|&b| b == b'/').next().unwrap_or_default()
}

fn same_jid(a: &[u8], b: &[u8]) -> bool {
    jid_of(a).eq_ignore_ascii_case(jid_of(b))
}

/// What a commit of a service's group may carry (mls/1 §5.2, the A7
/// review's H1), checked before anything is applied: proposals by
/// reference (the ones this device holds: the service's Removes, a
/// moderator's Remove, SelfRemoves, Updates, each checked when it came),
/// an ExternalInit (a join), a SelfRemove, an Update whose leaf keeps its
/// JID, and an inline Remove only of a leaf of the committer's own JID.
/// Never a GroupContextExtensions change, a PreSharedKey, a ReInit or any
/// other type; never a path whose new leaf names another JID. OpenMLS
/// 0.9.2 leaves the removed leaf's identity to the application
/// (public_group/validation.rs:565-571).
pub(crate) fn commit_allowed(group: &MlsGroup, committer: &[u8], staged: &StagedCommit) -> Result<(), String> {
    for q in staged.queued_proposals() {
        let inline = matches!(q.proposal_or_ref_type(), ProposalOrRefType::Proposal);
        match q.proposal() {
            Proposal::Remove(r) if inline => {
                let target = group.member(r.removed()).map(|c| c.serialized_content().to_vec()).unwrap_or_default();
                if !same_jid(&target, committer) {
                    return Err("a commit that removes another member's device".into());
                }
            }
            Proposal::Remove(_) | Proposal::SelfRemove | Proposal::ExternalInit(_) => {}
            Proposal::Update(u) => {
                if let Sender::Member(l) = q.sender() {
                    let before = group.member(*l).map(|c| c.serialized_content().to_vec()).unwrap_or_default();
                    if !same_jid(u.leaf_node().credential().serialized_content(), &before) {
                        return Err("an update that names another JID".into());
                    }
                }
            }
            other => return Err(format!("a commit carrying a {:?} proposal", other.proposal_type())),
        }
    }
    if let Some(leaf) = staged.update_path_leaf_node() {
        if !same_jid(leaf.credential().serialized_content(), committer) {
            return Err("a commit whose path names another JID".into());
        }
    }
    Ok(())
}

/// What a member's proposal of a service's group may be: a Remove, a
/// SelfRemove, an Update keeping its JID (checked again when a commit
/// takes it up); nothing else.
pub(crate) fn proposal_allowed(group: &MlsGroup, sender: &Sender, proposal: &Proposal) -> Result<(), String> {
    match proposal {
        Proposal::Remove(_) | Proposal::SelfRemove => Ok(()),
        Proposal::Update(u) => {
            if let Sender::Member(l) = sender {
                let before = group.member(*l).map(|c| c.serialized_content().to_vec()).unwrap_or_default();
                if !same_jid(u.leaf_node().credential().serialized_content(), &before) {
                    return Err("an update that names another JID".into());
                }
            }
            Ok(())
        }
        other => Err(format!("a {:?} proposal", other.proposal_type())),
    }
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
    /// For the suites only (feature `testing`).
    #[cfg(feature = "testing")]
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

    /// A commit a hostile member would make, for the service's tests (the
    /// A7 review's H1: the service must refuse each): `gce` replaces the
    /// group context extensions without external_senders, `psk` carries an
    /// external PreSharedKey, `swap:IDENTITY` puts another identity in this
    /// device's leaf by its update path. Pending; with the GroupInfo after.
    /// Feature `testing` only.
    #[cfg(feature = "testing")]
    pub fn commit_hostile(&self, group_id: &[u8], what: &str) -> Result<(Vec<u8>, Vec<u8>), Error> {
        let bundle = self.with(group_id, |group| {
            let mut builder = group.commit_builder().consume_proposal_store(false).force_self_update(true);
            match what {
                "gce" => {
                    let ext = Extensions::from_vec(vec![Extension::RequiredCapabilities(RequiredCapabilitiesExtension::new(
                        &[],
                        &[ProposalType::SelfRemove],
                        &[],
                    ))])
                    .map_err(err("the extensions"))?;
                    builder = builder.propose_group_context_extensions(ext).map_err(err("the extensions"))?;
                }
                "psk" => {
                    let id = PreSharedKeyId::external(b"hostile-psk".to_vec(), vec![7u8; 32]);
                    id.store(&self.provider, &[9u8; 32]).map_err(err("the psk"))?;
                    builder = builder.add_proposal(Proposal::PreSharedKey(Box::new(PreSharedKeyProposal::new(id))));
                }
                w if w.starts_with("swap:") => {
                    let credential = CredentialWithKey {
                        credential: BasicCredential::new(w[5..].as_bytes().to_vec()).into(),
                        signature_key: self.signer.to_public_vec().into(),
                    };
                    builder = builder.leaf_node_parameters(LeafNodeParameters::builder().with_credential_with_key(credential).build());
                }
                other => return Err(Error(format!("no such hostile commit: {other}"))),
            }
            builder
                .load_psks(self.provider.storage())
                .map_err(err("committing"))?
                .create_group_info(true)
                .use_ratchet_tree_extension(true)
                .build(self.provider.rand(), self.provider.crypto(), &self.signer, |_| true)
                .map_err(err("committing"))?
                .stage_commit(&self.provider)
                .map_err(err("committing"))
        })?;
        let (commit, _, info) = bundle.into_messages();
        let info = info.ok_or_else(|| Error("the commit made no group info".into()))?;
        Ok((commit.tls_serialize_detached().map_err(err("writing the commit"))?, info.tls_serialize_detached().map_err(err("writing the group info"))?))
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

    /// A member's commit mls/1 forbids, for the suites (as
    /// [`Service::add`] is a hostile service's): `external_senders`
    /// replaced by `senders` (a GroupContextExtensions proposal) when
    /// given, else a path whose new leaf states `identity`. Pending, as
    /// [`Device::commit`]'s. Feature `testing` only.
    #[cfg(feature = "testing")]
    pub fn commit_forbidden(&self, group_id: &[u8], senders: Option<&[(Vec<u8>, Vec<u8>)]>, identity: Option<&[u8]>) -> Result<Vec<u8>, Error> {
        let bundle = self.with(group_id, |group| {
            let mut builder = group.commit_builder().force_self_update(true);
            if let Some(senders) = senders {
                let list: ExternalSendersExtension = senders
                    .iter()
                    .map(|(id, key)| ExternalSender::new(key.clone().into(), BasicCredential::new(id.clone()).into()))
                    .collect();
                let ext = Extensions::from_vec(vec![
                    Extension::ExternalSenders(list),
                    Extension::RequiredCapabilities(RequiredCapabilitiesExtension::new(&[], &[ProposalType::SelfRemove], &[])),
                ])
                .map_err(err("the extensions"))?;
                builder = builder.propose_group_context_extensions(ext).map_err(err("committing"))?;
            }
            if let Some(identity) = identity {
                let cwk = CredentialWithKey {
                    credential: BasicCredential::new(identity.to_vec()).into(),
                    signature_key: self.signer.to_public_vec().into(),
                };
                builder = builder.leaf_node_parameters(LeafNodeParameters::builder().with_credential_with_key(cwk).build());
            }
            builder
                .load_psks(self.provider.storage())
                .map_err(err("committing"))?
                .build(self.provider.rand(), self.provider.crypto(), &self.signer, |_| true)
                .map_err(err("committing"))?
                .stage_commit(&self.provider)
                .map_err(err("committing"))
        })?;
        let (commit, _, _) = bundle.into_messages();
        commit.tls_serialize_detached().map_err(err("writing the commit"))
    }

    /// The epoch authenticator (RFC 9420 §8.7): what two members compare
    /// out of band to tell a fork of the group (the A7 review's L9).
    pub fn epoch_authenticator(&self, group_id: &[u8]) -> Result<Vec<u8>, Error> {
        self.with(group_id, |g| Ok(g.epoch_authenticator().as_slice().to_vec()))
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

/// What the DS made of a handshake message it was handed (the spike's
/// one-step [`Service::check`]).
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

/// Who sent a handshake message, as its framing says (before anything
/// is verified): a member's leaf, an external sender's index, or a
/// newcomer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Origin {
    /// A member, by leaf index.
    Member(u32),
    /// An entry of the group's external_senders, by index.
    External(u32),
    /// A newcomer's external commit.
    NewMemberCommit,
    /// A newcomer's external Add of itself.
    NewMemberProposal,
    /// A PrivateMessage: the sender is encrypted.
    Hidden,
}

impl Origin {
    /// The word for the caller's wire: member, external, new_member_commit,
    /// new_member_proposal, hidden.
    pub fn word(&self) -> &'static str {
        match self {
            Origin::Member(_) => "member",
            Origin::External(_) => "external",
            Origin::NewMemberCommit => "new_member_commit",
            Origin::NewMemberProposal => "new_member_proposal",
            Origin::Hidden => "hidden",
        }
    }

    /// The leaf or the external sender's index, where there is one.
    pub fn index(&self) -> Option<u32> {
        match self {
            Origin::Member(l) | Origin::External(l) => Some(*l),
            _ => None,
        }
    }

    fn of(sender: &Sender) -> Self {
        match sender {
            Sender::Member(l) => Origin::Member(l.u32()),
            Sender::External(i) => Origin::External(sender_index(i)),
            Sender::NewMemberCommit => Origin::NewMemberCommit,
            Sender::NewMemberProposal => Origin::NewMemberProposal,
        }
    }
}

/// A message's framing, read without verifying anything ([`Service::peek`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Peeked {
    /// The group it names.
    pub group: Vec<u8>,
    /// The epoch it was built in.
    pub epoch: u64,
    /// `commit`, `proposal` or `application`.
    pub content: &'static str,
    /// Who it says sent it.
    pub from: Origin,
}

/// A member an Add or an external commit brings in.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Added {
    /// Its credential's identity.
    pub identity: Vec<u8>,
    /// The reference of the key package an Add used (none for an external commit).
    pub key_package_ref: Option<Vec<u8>>,
    /// Whether that package is a last-resort one (its reuse is no fault).
    pub last_resort: bool,
}

/// What [`Service::stage`] found: checked against the public state and held
/// until [`Service::accept`] or [`Service::discard`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Staged {
    /// A commit valid for the current epoch.
    Commit {
        /// The epoch it leads to.
        epoch: u64,
        /// Whether a newcomer committed it (an external commit).
        external: bool,
        /// The committer: its leaf (a member's commit) and its credential's identity.
        committer: Option<u32>,
        /// The committer's identity.
        committer_identity: Vec<u8>,
        /// The leaves it removes (Removes, SelfRemoves, a rejoiner's old leaf).
        removed: Vec<u32>,
        /// Who it brings in.
        added: Vec<Added>,
        /// How many leaves the group has after it.
        members: usize,
        /// Every proposal it carries, by reference or inline.
        proposals: Vec<CommitProposal>,
        /// The credential its update path puts in the committer's leaf.
        path_credential: Option<Vec<u8>>,
    },
    /// A proposal for the current epoch.
    Proposal {
        /// `remove`, `self_remove`, `update`, `add`, ... in words.
        kind: String,
        /// Who sent it.
        from: Origin,
        /// The leaf a Remove names.
        leaf: Option<u32>,
        /// The credential an Update puts in its sender's leaf.
        credential: Option<Vec<u8>>,
    },
}

enum Pending {
    Commit(Box<StagedCommit>),
    Proposal(Box<QueuedProposal>),
}

/// One group the DS orders: its public state (OpenMLS's `PublicGroup`) in a
/// store of its own (so [`Service::save`] writes exactly it), the GroupInfo
/// it serves, and what [`Service::stage`] holds.
struct Group {
    storage: MemoryStorage,
    public: PublicGroup,
    group_info: Vec<u8>,
    pending: Option<Pending>,
}

/// What [`Service::save`] writes for one group.
#[derive(Serialize, Deserialize)]
struct SavedGroup {
    group: Vec<u8>,
    group_info: Vec<u8>,
    store: Vec<(Vec<u8>, Vec<u8>)>,
}

/// What [`Service::secret`] writes: the service's signature key.
#[derive(Serialize, Deserialize)]
struct SavedKey {
    identity: Vec<u8>,
    /// The key pair, TLS-serialised.
    key: Vec<u8>,
}

/// The component's side: one signature key, the public state of the
/// groups it is the DS of.
pub struct Service {
    provider: OpenMlsRustCrypto,
    signer: SignatureKeyPair,
    identity: Vec<u8>,
    groups: HashMap<Vec<u8>, Group>,
}

impl std::fmt::Debug for Service {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Service").field("identity", &String::from_utf8_lossy(&self.identity)).finish_non_exhaustive()
    }
}

/// The tree a GroupInfo carries, else `tree`, else none.
fn tree_of(info: &VerifiableGroupInfo, tree: Option<&[u8]>) -> Result<Option<RatchetTreeIn>, Error> {
    if let Some(t) = info.extensions().ratchet_tree() {
        return Ok(Some(t.ratchet_tree().clone()));
    }
    match tree {
        Some(t) => Ok(Some(RatchetTreeIn::tls_deserialize_exact(t).map_err(err("the tree"))?)),
        None => Ok(None),
    }
}

/// A GroupInfo the service may serve: of this crate's one ciphersuite, and
/// carrying `external_pub` (without it nobody can join by external commit).
fn info_usable(info: &VerifiableGroupInfo) -> Result<(), Error> {
    if info.ciphersuite() != CIPHERSUITE {
        return Err(Error(format!("another ciphersuite: {:?}", info.ciphersuite())));
    }
    if info.extensions().external_pub().is_none() {
        return Err(Error("no external_pub".into()));
    }
    Ok(())
}

/// The signer's leaf index of a verified GroupInfo: the last four bytes of
/// its to-be-signed part (OpenMLS keeps the field to itself).
fn group_info_signer(verified: &GroupInfo) -> Result<u32, Error> {
    let all = verified.tls_serialize_detached().map_err(err("the group info"))?;
    let tail = all.len().checked_sub(verified.signature().tls_serialized_len() + 4).ok_or_else(|| Error("the group info is short".into()))?;
    Ok(u32::from_be_bytes(all[tail..tail + 4].try_into().map_err(err("the group info's signer"))?))
}

/// An error whose words start with what went wrong, for the caller's
/// error table: `conflict:` (another epoch), `invalid:` (it does not verify).
fn verdict_error<E: std::fmt::Debug>(what: &str) -> impl FnOnce(E) -> Error + '_ {
    move |e| {
        let words = format!("{e:?}");
        let kind = if words.contains("WrongEpoch") { "conflict" } else { "invalid" };
        Error(format!("{kind}: {what}: {words}"))
    }
}

fn proposal_words(proposal: &Proposal) -> (String, Option<u32>) {
    let word = |w: &str| w.to_string();
    match proposal {
        Proposal::Remove(r) => (word("remove"), Some(r.removed().u32())),
        Proposal::SelfRemove => (word("self_remove"), None),
        Proposal::Update(_) => (word("update"), None),
        Proposal::Add(_) => (word("add"), None),
        Proposal::PreSharedKey(_) => (word("psk"), None),
        Proposal::ReInit(_) => (word("reinit"), None),
        Proposal::ExternalInit(_) => (word("external_init"), None),
        Proposal::GroupContextExtensions(_) => (word("group_context_extensions"), None),
        other => (format!("{:?}", other.proposal_type()).to_lowercase(), None),
    }
}

/// The credential an Update proposal puts in its sender's leaf.
fn proposal_credential(proposal: &Proposal) -> Option<Vec<u8>> {
    match proposal {
        Proposal::Update(u) => Some(u.leaf_node().credential().serialized_content().to_vec()),
        _ => None,
    }
}

/// One proposal a commit carries, as the service's policy reads it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CommitProposal {
    /// `remove`, `self_remove`, `update`, `add`, `psk`, `reinit`,
    /// `external_init`, `group_context_extensions`, ... in words.
    pub kind: String,
    /// Who proposed it.
    pub from: Origin,
    /// Whether the commit names it by reference (a proposal the service held).
    pub by_reference: bool,
    /// The leaf a Remove names.
    pub leaf: Option<u32>,
    /// The credential an Update puts in its sender's leaf.
    pub credential: Option<Vec<u8>>,
}

impl Service {
    /// A service with a fresh signature key, stating `identity` (for MUX:
    /// `mux:<domain>`).
    pub fn new(identity: &[u8]) -> Result<Self, Error> {
        let signer = SignatureKeyPair::new(CIPHERSUITE.signature_algorithm()).map_err(err("the signature key"))?;
        Ok(Self { provider: OpenMlsRustCrypto::default(), signer, identity: identity.to_vec(), groups: HashMap::new() })
    }

    /// The service [`Service::secret`] wrote: the same signature key, so the
    /// same external sender in every group (a restart, a standby taking over).
    pub fn restore(secret: &[u8]) -> Result<Self, Error> {
        let saved: SavedKey = serde_json::from_slice(secret).map_err(err("the saved key"))?;
        let signer = SignatureKeyPair::tls_deserialize_exact(saved.key).map_err(err("the saved key"))?;
        Ok(Self { provider: OpenMlsRustCrypto::default(), signer, identity: saved.identity, groups: HashMap::new() })
    }

    /// The signature key and identity, private key included: the caller keeps
    /// it as it keeps its other secrets.
    pub fn secret(&self) -> Result<Vec<u8>, Error> {
        serde_json::to_vec(&SavedKey { identity: self.identity.clone(), key: self.signer.tls_serialize_detached().map_err(err("the key"))? })
        .map_err(err("writing the key"))
    }

    /// The service's signature key, and as a group's external sender entry.
    pub fn signature_key(&self) -> Vec<u8> {
        self.signer.to_public_vec()
    }

    /// (identity, signature key): what goes into `external_senders`.
    pub fn external_sender(&self) -> (Vec<u8>, Vec<u8>) {
        (self.identity.clone(), self.signature_key())
    }

    fn sender_entry(&self) -> ExternalSender {
        ExternalSender::new(self.signature_key().into(), BasicCredential::new(self.identity.clone()).into())
    }

    /// The `ExternalSender` struct (RFC 9420 §12.1.8.1) TLS-serialised: what
    /// a channel's `mls#external-sender` publishes.
    pub fn external_sender_bytes(&self) -> Result<Vec<u8>, Error> {
        self.sender_entry().tls_serialize_detached().map_err(err("writing the external sender"))
    }

    fn adopt(&self, group_info: &[u8], tree: Option<&[u8]>) -> Result<Group, Error> {
        let info = group_info_in(group_info)?;
        info_usable(&info).map_err(|e| Error(format!("invalid-group-info: {}", e.0)))?;
        let tree = tree_of(&info, tree)?.ok_or_else(|| Error("invalid-group-info: no tree".into()))?;
        let storage = MemoryStorage::default();
        let (public, _) = PublicGroup::from_external(self.provider.crypto(), &storage, tree, info, ProposalStore::new())
            .map_err(err("invalid-group-info"))?;
        Ok(Group { storage, public, group_info: group_info.to_vec(), pending: None })
    }

    /// Take a GroupInfo a committer handed in as the group's state: its
    /// signature and tree verified (OpenMLS `PublicGroup::from_external`).
    /// The group id and epoch. (The spike's; [`Service::create`] checks more.)
    pub fn track(&mut self, group_info: &[u8], tree: Option<&[u8]>) -> Result<(Vec<u8>, u64), Error> {
        let group = self.adopt(group_info, tree)?;
        let id = group.public.group_id().as_slice().to_vec();
        let epoch = group.public.group_context().epoch().as_u64();
        self.groups.insert(id.clone(), group);
        Ok((id, epoch))
    }

    /// A group the DS has no state of yet, from its creator's GroupInfo: it
    /// verifies, its `external_senders` is exactly this service, it requires
    /// SelfRemove. The group id, its epoch and how many leaves it has (the
    /// caller wants epoch 0 and one leaf, the creator's).
    pub fn create(&mut self, group_info: &[u8], tree: Option<&[u8]>) -> Result<(Vec<u8>, u64, usize), Error> {
        self.create_for(group_info, tree, None)
    }

    /// [`Service::create`] for the group id `expected` (the channel's): a
    /// GroupInfo naming another id, or an id this service holds already, is
    /// refused before anything is kept (a creator must not take over or
    /// wipe another group).
    pub fn create_for(&mut self, group_info: &[u8], tree: Option<&[u8]>, expected: Option<&[u8]>) -> Result<(Vec<u8>, u64, usize), Error> {
        let named = group_info_in(group_info)?.group_id().as_slice().to_vec();
        if expected.is_some_and(|e| e != named.as_slice()) {
            return Err(Error("not-acceptable: the group info names another group".into()));
        }
        if self.groups.contains_key(&named) {
            return Err(Error("conflict: the service holds that group already".into()));
        }
        let group = self.adopt(group_info, tree)?;
        let context = group.public.group_context();
        let mine = self.sender_entry().tls_serialize_detached().map_err(err("the external sender"))?;
        let senders = context.extensions().external_senders().ok_or_else(|| Error("not-acceptable: no external_senders".into()))?;
        let listed: Vec<Vec<u8>> = senders.iter().map(|s| s.tls_serialize_detached().unwrap_or_default()).collect();
        if listed != vec![mine] {
            return Err(Error("not-acceptable: external_senders is not exactly this service".into()));
        }
        let required = context.extensions().required_capabilities();
        if !required.is_some_and(|r| r.proposal_types().contains(&ProposalType::SelfRemove)) {
            return Err(Error("not-acceptable: the group does not require SelfRemove".into()));
        }
        let id = group.public.group_id().as_slice().to_vec();
        let epoch = context.epoch().as_u64();
        let leaves = group.public.members().count();
        self.groups.insert(id.clone(), group);
        Ok((id, epoch, leaves))
    }

    /// Whether the DS holds a state of `group_id`.
    pub fn has(&self, group_id: &[u8]) -> bool {
        self.groups.contains_key(group_id)
    }

    /// The group's epoch as the DS has it.
    pub fn epoch(&self, group_id: &[u8]) -> Result<u64, Error> {
        Ok(self.group(group_id)?.public.group_context().epoch().as_u64())
    }

    fn group(&self, group_id: &[u8]) -> Result<&Group, Error> {
        self.groups.get(group_id).ok_or_else(|| Error("no such group".into()))
    }

    fn group_mut(&mut self, group_id: &[u8]) -> Result<&mut Group, Error> {
        self.groups.get_mut(group_id).ok_or_else(|| Error("no such group".into()))
    }

    /// The leaves: index, identity, signature key.
    pub fn leaves(&self, group_id: &[u8]) -> Result<Vec<(u32, Vec<u8>, Vec<u8>)>, Error> {
        Ok(self.group(group_id)?.public.members().map(|m| (m.index.u32(), m.credential.serialized_content().to_vec(), m.signature_key)).collect())
    }

    /// The GroupInfo the DS serves (the last one adopted, as handed in), the
    /// ratchet tree of its state TLS-serialised, and whether that GroupInfo
    /// carries the tree itself.
    pub fn group_info(&self, group_id: &[u8]) -> Result<(Vec<u8>, Vec<u8>, bool), Error> {
        let g = self.group(group_id)?;
        let tree = g.public.export_ratchet_tree().tls_serialize_detached().map_err(err("writing the tree"))?;
        let inline = group_info_in(&g.group_info)?.extensions().ratchet_tree().is_some();
        Ok((g.group_info.clone(), tree, inline))
    }

    /// The proposals held for the current epoch: kind, sender, leaf.
    pub fn held(&self, group_id: &[u8]) -> Result<Vec<(String, Origin, Option<u32>)>, Error> {
        let g = self.group(group_id)?;
        let queued = g.public.queued_proposals(&g.storage).map_err(err("the held proposals"))?;
        Ok(queued
            .into_iter()
            .map(|(_, q)| {
                let (kind, leaf) = proposal_words(q.proposal());
                (kind, Origin::of(q.sender()), leaf)
            })
            .collect())
    }

    /// A message's group, epoch, content type and sender, from its framing
    /// alone: what the caller decides `forbidden` and `conflict` by before
    /// anything is verified.
    pub fn peek(message: &[u8]) -> Result<Peeked, Error> {
        let message = MlsMessageIn::tls_deserialize_exact(message).map_err(err("invalid: the message"))?;
        let protocol: ProtocolMessage = message.try_into_protocol_message().map_err(err("invalid: the message"))?;
        let content = match protocol.content_type() {
            ContentType::Commit => "commit",
            ContentType::Proposal => "proposal",
            ContentType::Application => "application",
        };
        let from = match &protocol {
            ProtocolMessage::PublicMessage(m) => Origin::of(m.sender()),
            ProtocolMessage::PrivateMessage(_) => Origin::Hidden,
        };
        Ok(Peeked { group: protocol.group_id().as_slice().to_vec(), epoch: protocol.epoch().as_u64(), content, from })
    }

    /// Check a handshake message (a PublicMessage) against the group's state
    /// and hold it, the state unchanged, for [`Service::accept`] or
    /// [`Service::discard`]. A message for another epoch fails with words
    /// starting `conflict:`, one that does not verify with `invalid:`.
    pub fn stage(&mut self, message: &[u8]) -> Result<Staged, Error> {
        let message = MlsMessageIn::tls_deserialize_exact(message).map_err(err("invalid: the message"))?;
        let protocol: ProtocolMessage = message.try_into_protocol_message().map_err(err("invalid: the message"))?;
        if !matches!(protocol, ProtocolMessage::PublicMessage(_)) {
            return Err(Error("invalid: a handshake is a PublicMessage here".into()));
        }
        let id = protocol.group_id().as_slice().to_vec();
        let crypto = self.provider.crypto();
        let g = self.groups.get_mut(&id).ok_or_else(|| Error("invalid: no such group".into()))?;
        let before = g.public.members().count();
        let processed = g.public.process_message(crypto, protocol).map_err(verdict_error("checking"))?;
        let from = Origin::of(processed.sender());
        let identity = processed.credential().serialized_content().to_vec();
        match processed.into_content() {
            ProcessedMessageContent::StagedCommitMessage(staged) => {
                let external = matches!(from, Origin::NewMemberCommit);
                let mut removed: Vec<u32> = staged.remove_proposals().map(|p| p.remove_proposal().removed().u32()).collect();
                // SelfRemoves name no leaf: the sender's own is the one.
                removed.extend(staged.queued_proposals().filter_map(|q| match (q.proposal(), q.sender()) {
                    (Proposal::SelfRemove, Sender::Member(l)) => Some(l.u32()),
                    _ => None,
                }));
                removed.sort_unstable();
                removed.dedup();
                let mut added = Vec::new();
                for p in staged.add_proposals() {
                    let kp = p.add_proposal().key_package();
                    added.push(Added {
                        identity: kp.leaf_node().credential().serialized_content().to_vec(),
                        key_package_ref: Some(kp.hash_ref(crypto).map_err(err("the key package's reference"))?.as_slice().to_vec()),
                        last_resort: kp.last_resort(),
                    });
                }
                if external {
                    added.push(Added { identity: identity.clone(), key_package_ref: None, last_resort: false });
                }
                let members = before + added.len() - removed.len().min(before + added.len());
                let epoch = g.public.group_context().epoch().as_u64() + 1;
                let proposals = staged
                    .queued_proposals()
                    .map(|q| {
                        let (kind, leaf) = proposal_words(q.proposal());
                        CommitProposal {
                            kind,
                            from: Origin::of(q.sender()),
                            by_reference: matches!(q.proposal_or_ref_type(), ProposalOrRefType::Reference),
                            leaf,
                            credential: proposal_credential(q.proposal()),
                        }
                    })
                    .collect();
                let path_credential = staged.update_path_leaf_node().map(|l| l.credential().serialized_content().to_vec());
                g.pending = Some(Pending::Commit(staged));
                Ok(Staged::Commit {
                    epoch,
                    external,
                    committer: from.index().filter(|_| !external),
                    committer_identity: identity,
                    removed,
                    added,
                    members,
                    proposals,
                    path_credential,
                })
            }
            ProcessedMessageContent::ProposalMessage(p) => {
                let (kind, leaf) = proposal_words(p.proposal());
                let credential = proposal_credential(p.proposal());
                g.pending = Some(Pending::Proposal(p));
                Ok(Staged::Proposal { kind, from, leaf, credential })
            }
            ProcessedMessageContent::ExternalJoinProposalMessage(_) => Err(Error("invalid: an external join proposal is refused".into())),
            _ => Err(Error("invalid: not a handshake".into())),
        }
    }

    /// Drop what [`Service::stage`] holds (the caller refused it).
    pub fn discard(&mut self, group_id: &[u8]) -> Result<(), Error> {
        self.group_mut(group_id)?.pending = None;
        Ok(())
    }

    /// What [`Service::stage`] holds counts: a proposal is held for the
    /// epoch, a commit is applied once `group_info` (the committer's, after
    /// the commit; its tree inside or `tree` beside it, else the DS's own)
    /// verifies and describes exactly the state the commit leads to, which
    /// it then is what the DS serves. A GroupInfo that does not is refused
    /// with words starting `invalid-group-info:` and the commit dropped,
    /// nothing changed. The epoch after.
    pub fn accept(&mut self, group_id: &[u8], group_info: Option<&[u8]>, tree: Option<&[u8]>) -> Result<u64, Error> {
        self.accept_signed(group_id, group_info, tree, None)
    }

    /// [`Service::accept`], the GroupInfo's signer also required to be a leaf
    /// whose credential names `signer_jid` (the committer's bare JID).
    pub fn accept_signed(&mut self, group_id: &[u8], group_info: Option<&[u8]>, tree: Option<&[u8]>, signer_jid: Option<&[u8]>) -> Result<u64, Error> {
        let crypto = self.provider.crypto();
        let g = self.groups.get_mut(group_id).ok_or_else(|| Error("no such group".into()))?;
        let pending = g.pending.take().ok_or_else(|| Error("nothing staged".into()))?;
        match pending {
            Pending::Proposal(p) => {
                g.public.add_proposal(&g.storage, *p).map_err(err("keeping the proposal"))?;
            }
            Pending::Commit(staged) => {
                let snapshot = g.storage.values.read().map_err(err("the store"))?.clone();
                g.public.merge_commit(&g.storage, *staged).map_err(err("applying"))?;
                if let Some(bytes) = group_info {
                    if let Err(e) = Self::verify_info(crypto, &g.public, bytes, tree, signer_jid) {
                        *g.storage.values.write().map_err(err("the store"))? = snapshot;
                        g.public = PublicGroup::load(&g.storage, &GroupId::from_slice(group_id))
                            .map_err(err("reloading"))?
                            .ok_or_else(|| Error("reloading: the state is gone".into()))?;
                        return Err(e);
                    }
                    g.group_info = bytes.to_vec();
                }
            }
        }
        Ok(g.public.group_context().epoch().as_u64())
    }

    fn verify_info(crypto: &impl OpenMlsCrypto, state: &PublicGroup, bytes: &[u8], tree: Option<&[u8]>, signer_jid: Option<&[u8]>) -> Result<(), Error> {
        let bad = |why: String| Error(format!("invalid-group-info: {why}"));
        let info = group_info_in(bytes).map_err(|e| bad(e.0))?;
        info_usable(&info).map_err(|e| bad(e.0))?;
        if info.group_id() != state.group_id() {
            return Err(bad("another group".into()));
        }
        let tree = match tree_of(&info, tree).map_err(|e| bad(e.0))? {
            Some(t) => t,
            None => {
                let mine = state.export_ratchet_tree().tls_serialize_detached().map_err(|e| bad(format!("{e:?}")))?;
                RatchetTreeIn::tls_deserialize_exact(mine).map_err(|e| bad(format!("{e:?}")))?
            }
        };
        let scratch = MemoryStorage::default();
        let (public, verified) = PublicGroup::from_external(crypto, &scratch, tree, info, ProposalStore::new()).map_err(|e| bad(format!("{e:?}")))?;
        if let Some(jid) = signer_jid {
            let signer = group_info_signer(&verified).map_err(|e| bad(e.0))?;
            let named = public.leaf(LeafNodeIndex::new(signer)).is_some_and(|l| credential_names(l.credential().serialized_content(), jid));
            if !named {
                return Err(bad("its signer is no leaf of the committer's".into()));
            }
        }
        let theirs = public.group_context().tls_serialize_detached().map_err(|e| bad(format!("{e:?}")))?;
        let ours = state.group_context().tls_serialize_detached().map_err(|e| bad(format!("{e:?}")))?;
        if theirs != ours || public.confirmation_tag() != state.confirmation_tag() {
            return Err(bad("it does not describe the state after the commit".into()));
        }
        Ok(())
    }

    /// Check a handshake message and, valid, count it at once: a commit
    /// applied (without a GroupInfo), a proposal held. The spike's one step.
    pub fn check(&mut self, message: &[u8]) -> Result<Verdict, Error> {
        let staged = self.stage(message)?;
        let id = Self::peek(message)?.group;
        match staged {
            Staged::Commit { external, removed, added, .. } => {
                let epoch = self.accept(&id, None, None)?;
                Ok(Verdict::Commit { epoch, external, removed, added: added.into_iter().map(|a| a.identity).collect() })
            }
            Staged::Proposal { .. } => {
                self.accept(&id, None, None)?;
                Ok(Verdict::Proposal)
            }
        }
    }

    /// An external Remove proposal of `leaf`, signed as external sender
    /// `sender_index` at the group's current epoch. The DS hands it to
    /// [`Service::check`] (or [`Service::hold`]) too before the fan-out, so
    /// the commit that takes it up checks.
    pub fn remove(&self, group_id: &[u8], leaf: u32, sender_index: u32) -> Result<Vec<u8>, Error> {
        let epoch = self.group(group_id)?.public.group_context().epoch();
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

    /// [`Service::remove`] of `leaf` as external sender 0, held at once: the
    /// proposal to fan out.
    pub fn hold_remove(&mut self, group_id: &[u8], leaf: u32) -> Result<Vec<u8>, Error> {
        let proposal = self.remove(group_id, leaf, 0)?;
        match self.stage(&proposal)? {
            Staged::Proposal { .. } => {
                self.accept(group_id, None, None)?;
                Ok(proposal)
            }
            Staged::Commit { .. } => Err(Error("not a proposal".into())),
        }
    }

    /// An external Add proposal: what a hostile service would send (the
    /// ghost device); clients must refuse it.
    pub fn add(&self, group_id: &[u8], key_package: &[u8], sender_index: u32) -> Result<Vec<u8>, Error> {
        let epoch = self.group(group_id)?.public.group_context().epoch();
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

    /// The public state of `group_id` as bytes (the tree, the context, the
    /// transcript hash, the confirmation tag, the held proposals, the
    /// GroupInfo served), for the caller's store: nothing secret is in it.
    /// What is staged is not saved.
    pub fn save(&self, group_id: &[u8]) -> Result<Vec<u8>, Error> {
        let g = self.group(group_id)?;
        let values = g.storage.values.read().map_err(err("the store"))?;
        let mut store: Vec<(Vec<u8>, Vec<u8>)> = values.iter().map(|(k, v)| (k.clone(), v.clone())).collect();
        store.sort();
        serde_json::to_vec(&SavedGroup { group: group_id.to_vec(), group_info: g.group_info.clone(), store }).map_err(err("writing the state"))
    }

    /// A group [`Service::save`] wrote, taken up (replacing any state of
    /// that group): its id and epoch.
    pub fn load(&mut self, state: &[u8]) -> Result<(Vec<u8>, u64), Error> {
        let saved: SavedGroup = serde_json::from_slice(state).map_err(err("the saved state"))?;
        let storage = MemoryStorage::default();
        *storage.values.write().map_err(err("the store"))? = saved.store.into_iter().collect::<HashMap<_, _>>();
        let public = PublicGroup::load(&storage, &GroupId::from_slice(&saved.group))
            .map_err(err("the saved state"))?
            .ok_or_else(|| Error("the saved state holds no group".into()))?;
        let epoch = public.group_context().epoch().as_u64();
        self.groups.insert(saved.group.clone(), Group { storage, public, group_info: saved.group_info, pending: None });
        Ok((saved.group, epoch))
    }

    /// The group forgotten (MLS turned off for its channel).
    pub fn forget(&mut self, group_id: &[u8]) {
        self.groups.remove(group_id);
    }
}
