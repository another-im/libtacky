//! The service half of the DS profile (docs/protocol/mux-mls-1.md of the
//! MUX component): what the component does with a handshake before and
//! after its verdict -- the framing read first, a commit staged and either
//! adopted with the committer's GroupInfo or dropped, the state saved and
//! loaded by another instance, the key kept across a restart.

use tacky_mls::Device;
use tacky_mls::Processed;
use tacky_mls::ds::{Origin, Service, Staged};

const G: &[u8] = b"8a2c-a-channel-s-random-group-id";
const SVC: &[u8] = b"mux:mux.example.org";

fn ident(user: &str, dev: u32) -> Vec<u8> {
    format!("{user}@example.org/{dev}/{}", "A".repeat(86) + "==").into_bytes()
}

fn leaf_of(svc: &Service, who: &[u8]) -> u32 {
    svc.leaves(G).unwrap().into_iter().find(|(_, id, _)| id == who).unwrap().0
}

/// Alice creates the group for the service and hands its first GroupInfo in;
/// Bob joins by external commit, staged and adopted with his GroupInfo.
fn alice_bob() -> (Service, Device, Device) {
    let mut svc = Service::new(SVC).unwrap();
    let alice = Device::new(&ident("alice", 1)).unwrap();
    alice.create_ds(G, &[svc.external_sender()]).unwrap();
    assert_eq!(svc.create(&alice.group_info(G, true).unwrap(), None).unwrap(), (G.to_vec(), 0, 1));
    let bob = Device::new(&ident("bob", 2)).unwrap();
    let (info, _, inline) = svc.group_info(G).unwrap();
    assert!(inline);
    let c = bob.join_external(&info, None, G).unwrap();
    match svc.stage(&c).unwrap() {
        Staged::Commit { epoch, external, committer, removed, added, members, .. } => {
            assert_eq!((epoch, external, committer, removed, members), (1, true, None, vec![], 2));
            assert_eq!(added.len(), 1);
            assert_eq!(added[0].identity, ident("bob", 2));
            assert_eq!(added[0].key_package_ref, None);
        }
        v => panic!("{v:?}"),
    }
    assert_eq!(svc.accept(G, Some(&bob.group_info(G, true).unwrap()), None).unwrap(), 1);
    alice.process(&c).unwrap();
    (svc, alice, bob)
}

#[test]
fn create_takes_only_a_group_naming_this_service_alone() {
    let mut svc = Service::new(SVC).unwrap();
    let other = Service::new(SVC).unwrap();
    let alice = Device::new(&ident("alice", 1)).unwrap();
    // Another key under the same name, and this service beside another one.
    alice.create_ds(b"g1", &[other.external_sender()]).unwrap();
    let e = svc.create(&alice.group_info(b"g1", true).unwrap(), None).unwrap_err();
    assert!(e.0.starts_with("not-acceptable:"), "{e}");
    alice.create_ds(b"g2", &[svc.external_sender(), other.external_sender()]).unwrap();
    assert!(svc.create(&alice.group_info(b"g2", true).unwrap(), None).unwrap_err().0.starts_with("not-acceptable:"));
    // A group of the room profile (no external senders) neither.
    alice.create(b"g3").unwrap();
    assert!(svc.create(&alice.group_info(b"g3", true).unwrap(), None).is_err());
    alice.create_ds(b"g4", &[svc.external_sender()]).unwrap();
    assert_eq!(svc.create(&alice.group_info(b"g4", true).unwrap(), None).unwrap(), (b"g4".to_vec(), 0, 1));
    assert!(svc.has(b"g4") && !svc.has(b"g1"));
    // Garbage is an error, never a panic.
    assert!(svc.create(b"\x00\x01garbage", None).is_err());
}

#[test]
fn the_key_survives_a_restart_and_the_external_sender_is_published_whole() {
    let svc = Service::new(SVC).unwrap();
    let again = Service::restore(&svc.secret().unwrap()).unwrap();
    assert_eq!(again.signature_key(), svc.signature_key());
    assert_eq!(again.external_sender(), svc.external_sender());
    let bytes = svc.external_sender_bytes().unwrap();
    assert_eq!(bytes, again.external_sender_bytes().unwrap());
    // RFC 9420 ExternalSender: signature_key<V>, Credential{type u16, identity<V>}.
    // 32-byte Ed25519 key and the identity both under 64 bytes: one-byte lengths.
    assert_eq!(bytes[0] as usize, 32);
    assert_eq!(&bytes[1..33], svc.signature_key().as_slice());
    assert_eq!(&bytes[33..35], &[0, 1]);
    assert_eq!(&bytes[36..], SVC);
    assert!(Service::restore(b"{}").is_err());
}

#[test]
fn the_framing_is_read_before_anything_verifies() {
    let (mut svc, alice, bob) = alice_bob();
    let (commit, _) = alice.commit(G, &[], &[]).unwrap();
    let p = Service::peek(&commit).unwrap();
    assert_eq!((p.group.as_slice(), p.epoch, p.content, p.from.clone()), (G, 1, "commit", Origin::Member(0)));
    let m = bob.encrypt(G, b"hi").unwrap();
    let p = Service::peek(&m).unwrap();
    assert_eq!((p.epoch, p.content, p.from), (1, "application", Origin::Hidden));
    let r = svc.hold_remove(G, leaf_of(&svc, &ident("bob", 2))).unwrap();
    assert_eq!(Service::peek(&r).unwrap().from, Origin::External(0));
    let info = svc.group_info(G).unwrap().0;
    let carol = Device::new(&ident("carol", 3)).unwrap();
    let c = carol.join_external(&info, None, G).unwrap();
    assert_eq!(Service::peek(&c).unwrap().from, Origin::NewMemberCommit);
    assert!(Service::peek(b"nonsense").unwrap_err().0.starts_with("invalid:"));
}

#[test]
fn a_commit_counts_only_with_a_group_info_of_the_state_it_leads_to() {
    let (mut svc, alice, bob) = alice_bob();
    let before = alice.group_info(G, true).unwrap();
    let (commit, _) = alice.commit(G, &[], &[]).unwrap();
    match svc.stage(&commit).unwrap() {
        Staged::Commit { epoch, external, committer, committer_identity, members, .. } => {
            assert_eq!((epoch, external, committer, members), (2, false, Some(0), 2));
            assert_eq!(committer_identity, ident("alice", 1));
        }
        v => panic!("{v:?}"),
    }
    // The GroupInfo of the epoch before: refused, the state unchanged.
    let e = svc.accept(G, Some(&before), None).unwrap_err();
    assert!(e.0.starts_with("invalid-group-info:"), "{e}");
    assert_eq!(svc.epoch(G).unwrap(), 1);
    assert!(svc.accept(G, None, None).is_err(), "nothing is staged any more");
    // Staged again and adopted with the right one; garbage is refused too.
    svc.stage(&commit).unwrap();
    assert!(svc.accept(G, Some(b"garbage"), None).unwrap_err().0.starts_with("invalid-group-info:"));
    svc.stage(&commit).unwrap();
    alice.merge(G).unwrap();
    let after = alice.group_info(G, true).unwrap();
    assert_eq!(svc.accept(G, Some(&after), None).unwrap(), 2);
    assert_eq!(svc.group_info(G).unwrap().0, after);
    bob.process(&commit).unwrap();
    // A tree-less GroupInfo with the tree beside it, and one with none
    // given (the DS's own tree is the one it describes).
    let (commit, _) = bob.commit(G, &[], &[]).unwrap();
    svc.stage(&commit).unwrap();
    bob.merge(G).unwrap();
    assert_eq!(svc.accept(G, Some(&bob.group_info(G, false).unwrap()), None).unwrap(), 3);
    let (_, _, inline) = svc.group_info(G).unwrap();
    assert!(!inline);
    alice.process(&commit).unwrap();
    // A discarded commit leaves nothing behind.
    let (commit, _) = alice.commit(G, &[], &[]).unwrap();
    svc.stage(&commit).unwrap();
    svc.discard(G).unwrap();
    assert_eq!(svc.epoch(G).unwrap(), 3);
}

#[test]
fn another_epoch_is_a_conflict_and_a_bad_message_invalid() {
    let (mut svc, alice, bob) = alice_bob();
    let (first, _) = alice.commit(G, &[], &[]).unwrap();
    let (second, _) = bob.commit(G, &[], &[]).unwrap();
    svc.stage(&first).unwrap();
    alice.merge(G).unwrap();
    svc.accept(G, Some(&alice.group_info(G, true).unwrap()), None).unwrap();
    let e = svc.stage(&second).unwrap_err();
    assert!(e.0.starts_with("conflict:"), "{e}");
    let mut bad = first.clone();
    let n = bad.len();
    bad[n - 5] ^= 0x55;
    assert!(svc.stage(&bad).is_err());
    assert!(svc.stage(&alice.encrypt(G, b"app").unwrap()).unwrap_err().0.starts_with("invalid:"));
}

#[test]
fn proposals_are_staged_with_their_kind_and_held() {
    let (mut svc, alice, bob) = alice_bob();
    let bob_leaf = leaf_of(&svc, &ident("bob", 2));
    let leave = bob.self_remove(G).unwrap();
    match svc.stage(&leave).unwrap() {
        Staged::Proposal { kind, from, leaf, .. } => assert_eq!((kind.as_str(), from, leaf), ("self_remove", Origin::Member(bob_leaf), None)),
        v => panic!("{v:?}"),
    }
    assert!(svc.held(G).unwrap().is_empty(), "staged, not held");
    svc.accept(G, None, None).unwrap();
    assert_eq!(svc.held(G).unwrap(), vec![("self_remove".to_string(), Origin::Member(bob_leaf), None)]);
    alice.process(&leave).unwrap();
    let (commit, _) = alice.commit_pending(G).unwrap();
    match svc.stage(&commit).unwrap() {
        Staged::Commit { removed, members, .. } => assert_eq!((removed, members), (vec![bob_leaf], 1)),
        v => panic!("{v:?}"),
    }
    alice.merge(G).unwrap();
    svc.accept(G, Some(&alice.group_info(G, true).unwrap()), None).unwrap();
    assert!(svc.held(G).unwrap().is_empty(), "the epoch took them");
}

#[test]
fn an_add_names_its_key_package() {
    let (mut svc, alice, bob) = alice_bob();
    let carol = Device::new(&ident("carol", 3)).unwrap();
    let kp = carol.key_package_ds().unwrap();
    let reference = Device::key_package_ref(&kp).unwrap();
    let (commit, welcome) = alice.add(G, &[kp]).unwrap();
    match svc.stage(&commit).unwrap() {
        Staged::Commit { added, members, external, .. } => {
            assert!(!external);
            assert_eq!(members, 3);
            assert_eq!(added.len(), 1);
            assert_eq!(added[0].identity, ident("carol", 3));
            assert_eq!(added[0].key_package_ref.as_deref(), Some(reference.as_slice()));
            assert!(!added[0].last_resort);
        }
        v => panic!("{v:?}"),
    }
    alice.merge(G).unwrap();
    svc.accept(G, Some(&alice.group_info(G, true).unwrap()), None).unwrap();
    bob.process(&commit).unwrap();
    carol.join_ds(&welcome, G).unwrap();
    let m = carol.encrypt(G, b"hello").unwrap();
    assert!(matches!(bob.process(&m).unwrap(), Processed::Application { .. }));
}

#[test]
fn the_state_saved_is_loaded_by_another_instance() {
    let (mut svc, alice, _bob) = alice_bob();
    let bob_leaf = leaf_of(&svc, &ident("bob", 2));
    let r = svc.hold_remove(G, bob_leaf).unwrap();
    let state = svc.save(G).unwrap();
    let secret = svc.secret().unwrap();
    let mut standby = Service::restore(&secret).unwrap();
    assert_eq!(standby.load(&state).unwrap(), (G.to_vec(), 1));
    assert_eq!(standby.leaves(G).unwrap(), svc.leaves(G).unwrap());
    assert_eq!(standby.held(G).unwrap(), vec![("remove".to_string(), Origin::External(0), Some(bob_leaf))]);
    assert_eq!(standby.group_info(G).unwrap(), svc.group_info(G).unwrap());
    // The standby goes on at the same epoch: the commit taking the Remove up.
    alice.process(&r).unwrap();
    let (commit, _) = alice.commit_pending(G).unwrap();
    match standby.stage(&commit).unwrap() {
        Staged::Commit { removed, .. } => assert_eq!(removed, vec![bob_leaf]),
        v => panic!("{v:?}"),
    }
    alice.merge(G).unwrap();
    assert_eq!(standby.accept(G, Some(&alice.group_info(G, true).unwrap()), None).unwrap(), 2);
    standby.forget(G);
    assert!(!standby.has(G));
    assert!(standby.load(b"{}").is_err());
}

/// The A7 review's H1: what a commit carries is reported whole, so the
/// service's policy can refuse an inline Remove of another's leaf, a
/// GroupContextExtensions change, a PreSharedKey and a credential swap.
#[test]
fn a_commit_reports_every_proposal_it_carries_and_the_path_credential() {
    let (mut svc, alice, bob) = alice_bob();
    let bob_leaf = leaf_of(&svc, &ident("bob", 2));
    let kinds = |s: &Staged| match s {
        Staged::Commit { proposals, .. } => proposals.iter().map(|p| (p.kind.clone(), p.by_reference, p.leaf)).collect::<Vec<_>>(),
        v => panic!("{v:?}"),
    };
    // An inline Remove of bob's leaf.
    let (c, _, _) = alice.commit_ds(G, &[], &[bob_leaf]).unwrap();
    let st = svc.stage(&c).unwrap();
    assert_eq!(kinds(&st), vec![("remove".to_string(), false, Some(bob_leaf))]);
    svc.discard(G).unwrap();
    alice.discard(G).unwrap();
    // external_senders dropped by a GroupContextExtensions proposal.
    let (c, _) = alice.commit_hostile(G, "gce").unwrap();
    assert_eq!(kinds(&svc.stage(&c).unwrap())[0].0, "group_context_extensions");
    svc.discard(G).unwrap();
    alice.discard(G).unwrap();
    // An external PSK nobody else has.
    let (c, _) = alice.commit_hostile(G, "psk").unwrap();
    assert_eq!(kinds(&svc.stage(&c).unwrap())[0].0, "psk");
    svc.discard(G).unwrap();
    alice.discard(G).unwrap();
    // A credential swap in the update path.
    let (c, _) = alice.commit_hostile(G, "swap:mallory@example.org/9/sig").unwrap();
    match svc.stage(&c).unwrap() {
        Staged::Commit { path_credential, proposals, .. } => {
            assert_eq!(path_credential.as_deref(), Some(b"mallory@example.org/9/sig".as_slice()));
            assert!(proposals.is_empty());
        }
        v => panic!("{v:?}"),
    }
    svc.discard(G).unwrap();
    alice.discard(G).unwrap();
    // A held proposal comes by reference; an Update carries its credential.
    let leave = bob.self_remove(G).unwrap();
    svc.stage(&leave).unwrap();
    svc.accept(G, None, None).unwrap();
    alice.process(&leave).unwrap();
    let (c, _, _) = alice.commit_ds(G, &[], &[]).unwrap();
    assert_eq!(kinds(&svc.stage(&c).unwrap()), vec![("self_remove".to_string(), true, None)]);
}

/// The A7 review's L1: a GroupInfo without external_pub is refused, and the
/// signer of an adopted one must be a leaf naming the committer.
#[test]
fn a_group_info_must_be_joinable_and_signed_by_the_committer() {
    let (mut svc, alice, _bob) = alice_bob();
    let (c, _, gi) = alice.commit_ds(G, &[], &[]).unwrap();
    svc.stage(&c).unwrap();
    let e = svc.accept_signed(G, Some(&gi), None, Some(b"bob@example.org")).unwrap_err();
    assert!(e.0.starts_with("invalid-group-info:"), "{e}");
    svc.stage(&c).unwrap();
    assert_eq!(svc.accept_signed(G, Some(&gi), None, Some(b"alice@example.org")).unwrap(), 2);
}

/// The DSR review's H1: a creator naming a group the service holds (another
/// channel's) or a group other than the one expected changes nothing.
#[test]
fn create_never_takes_over_a_group_held() {
    let (mut svc, alice, _bob) = alice_bob();
    let mallory = Device::new(&ident("mallory", 6)).unwrap();
    mallory.create_ds(G, &[svc.external_sender()]).unwrap();
    let gi = mallory.group_info(G, true).unwrap();
    assert!(svc.create(&gi, None).unwrap_err().0.starts_with("conflict:"));
    assert!(svc.create_for(&gi, None, Some(b"another-channel")).unwrap_err().0.starts_with("not-acceptable:"));
    assert_eq!(svc.epoch(G).unwrap(), 1);
    assert_eq!(svc.leaves(G).unwrap().len(), 2);
    drop(alice);
}
