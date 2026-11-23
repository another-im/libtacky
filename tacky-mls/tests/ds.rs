//! MLS with the MUX component as Delivery Service and external sender
//! (https://ns.another.im/mls/1), on OpenMLS 0.9: external commit join,
//! external Remove only, SelfRemove, the device side's checks, sizes.

use std::time::Instant;

use tacky_mls::Device;
use tacky_mls::Processed;
use tacky_mls::ds::{self, Service, Verdict};

const G: &[u8] = b"5f1c0a3e9b7d4a21-random-group-id";
const SVC: &[u8] = b"mux.example.org";

/// A credential shaped as mls/0's: bare JID / OMEMO device id / base64 XEdDSA signature (88 chars).
fn ident(user: &str, dev: u32) -> Vec<u8> {
    format!("{user}@example.org/{dev}/{}", "A".repeat(86) + "==").into_bytes()
}

fn said(p: Processed) -> Vec<u8> {
    match p {
        Processed::Application { plaintext, .. } => plaintext,
        other => panic!("not an application message: {other:?}"),
    }
}

fn leaf_of(svc: &Service, who: &[u8]) -> u32 {
    svc.leaves(G).unwrap().into_iter().find(|(_, id, _)| id == who).unwrap().0
}

/// Alice creates the DS group, Bob comes in by a welcome (an offline
/// invitee), the DS tracks the GroupInfo Alice hands in.
fn alice_bob() -> (Service, Device, Device) {
    let mut svc = Service::new(SVC).unwrap();
    let alice = Device::new(&ident("alice", 1)).unwrap();
    let bob = Device::new(&ident("bob", 2)).unwrap();
    alice.create_ds(G, &[svc.external_sender()]).unwrap();
    // The DS learns the group from the creator's first GroupInfo (epoch 0).
    assert_eq!(svc.track(&alice.group_info(G, true).unwrap(), None).unwrap(), (G.to_vec(), 0));
    // (A key package without SelfRemove in its leaf is refused by the
    // group's required_capabilities, OpenMLS's UnsupportedProposals; this
    // crate makes none any more, key_packages_carry_self_remove.)
    let (commit, welcome) = alice.add(G, &[bob.key_package_ds().unwrap()]).unwrap();
    // The DS checks the commit (PublicMessage) before anyone applies it.
    assert!(matches!(svc.check(&commit).unwrap(), Verdict::Commit { epoch: 1, external: false, .. }));
    assert_eq!(alice.merge(G).unwrap(), 1);
    bob.join_ds(&welcome, G).unwrap();
    (svc, alice, bob)
}

#[test]
fn q1_external_commit_join_from_a_served_group_info() {
    let (mut svc, alice, bob) = alice_bob();
    let carol = Device::new(&ident("carol", 3)).unwrap();

    // The committer hands the DS its GroupInfo (tree inside); the DS
    // serves it; Carol joins from it alone.
    let info = alice.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    let commit = carol.join_external(&info, None, G).unwrap();
    // The DS checks the external commit against the public state.
    match svc.check(&commit).unwrap() {
        Verdict::Commit { epoch, external, removed, added } => {
            assert_eq!((epoch, external, removed), (2, true, vec![]));
            assert_eq!(added, vec![ident("carol", 3)]);
        }
        v => panic!("{v:?}"),
    }
    assert!(matches!(alice.process(&commit).unwrap(), Processed::Commit { epoch: 2, active: true, .. }));
    assert!(matches!(bob.process(&commit).unwrap(), Processed::Commit { epoch: 2, active: true, .. }));
    assert_eq!(carol.epoch(G).unwrap(), 2);
    assert_eq!(carol.members(G).unwrap().len(), 3);

    // Application messages both ways.
    let m = carol.encrypt(G, b"hi from carol").unwrap();
    assert_eq!(said(alice.process(&m).unwrap()), b"hi from carol");
    assert_eq!(said(bob.process(&m).unwrap()), b"hi from carol");
    let m = alice.encrypt(G, b"welcome carol").unwrap();
    assert_eq!(said(carol.process(&m).unwrap()), b"welcome carol");

    // Two joiners from one GroupInfo: the DS takes the first, refuses the
    // second (epoch); the loser drops its group and joins again from the
    // GroupInfo the winner handed in.
    let info = carol.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    let dave = Device::new(&ident("dave", 4)).unwrap();
    let erin = Device::new(&ident("erin", 5)).unwrap();
    let c_dave = dave.join_external(&info, None, G).unwrap();
    let c_erin = erin.join_external(&info, None, G).unwrap();
    assert!(matches!(svc.check(&c_dave).unwrap(), Verdict::Commit { epoch: 3, external: true, .. }));
    let refused = svc.check(&c_erin).unwrap_err();
    eprintln!("Q1 the second external commit for one epoch: {refused}");
    for d in [&alice, &bob, &carol] {
        d.process(&c_dave).unwrap();
    }
    // OpenMLS 0.9 merged Erin's own external commit already: drop, rejoin.
    assert_eq!(erin.epoch(G).unwrap(), 3);
    erin.delete(G).unwrap();
    let info = dave.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    let c_erin = erin.join_external(&info, None, G).unwrap();
    assert!(matches!(svc.check(&c_erin).unwrap(), Verdict::Commit { epoch: 4, external: true, .. }));
    for d in [&alice, &bob, &carol, &dave] {
        d.process(&c_erin).unwrap();
    }
    let m = erin.encrypt(G, b"erin here").unwrap();
    for d in [&alice, &bob, &carol, &dave] {
        assert_eq!(said(d.process(&m).unwrap()), b"erin here");
    }

    // The tree beside a tree-less GroupInfo (distributionService) joins too.
    let bare = erin.group_info(G, false).unwrap();
    let tree = erin.ratchet_tree(G).unwrap();
    assert!(Device::new(b"f@example.org/6/s").unwrap().join_external(&bare, None, G).is_err(), "no tree, no join");
    svc.track(&bare, Some(&tree)).unwrap();
    let frank = Device::new(&ident("frank", 6)).unwrap();
    let c_frank = frank.join_external(&bare, Some(&tree), G).unwrap();
    assert!(matches!(svc.check(&c_frank).unwrap(), Verdict::Commit { epoch: 5, external: true, .. }));
    alice.process(&c_frank).unwrap();
    let m = frank.encrypt(G, b"frank").unwrap();
    assert_eq!(said(alice.process(&m).unwrap()), b"frank");
}

#[test]
fn q2_external_senders_restricted_to_remove() {
    let (mut svc, alice, bob) = alice_bob();
    let carol = Device::new(&ident("carol", 3)).unwrap();
    let info = alice.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    let c = carol.join_external(&info, None, G).unwrap();
    svc.check(&c).unwrap();
    alice.process(&c).unwrap();
    bob.process(&c).unwrap();

    // Policy takes Bob's access away: the DS proposes his leaf's removal.
    let bob_leaf = leaf_of(&svc, &ident("bob", 2));
    let prop = svc.remove(G, bob_leaf, 0).unwrap();
    assert_eq!(svc.check(&prop).unwrap(), Verdict::Proposal);
    for d in [&alice, &bob, &carol] {
        match d.process(&prop).unwrap() {
            Processed::Proposal { kind, from, leaf } => {
                assert_eq!((kind.as_str(), leaf), ("remove", Some(bob_leaf)));
                assert_eq!(from, "external:0");
            }
            p => panic!("{p:?}"),
        }
    }
    // A commit that leaves the Remove out is visible to the DS as such
    // (removed = []), which its policy refuses; Alice's commit of what she
    // holds removes Bob.
    let (commit, welcome) = alice.commit_pending(G).unwrap();
    assert!(welcome.is_none());
    match svc.check(&commit).unwrap() {
        Verdict::Commit { removed, .. } => assert_eq!(removed, vec![bob_leaf]),
        v => panic!("{v:?}"),
    }
    alice.merge(G).unwrap();
    assert!(matches!(carol.process(&commit).unwrap(), Processed::Commit { active: true, .. }));
    assert!(matches!(bob.process(&commit).unwrap(), Processed::Commit { active: false, .. }));
    assert!(!bob.has(G));
    // Bob reads nothing any more.
    let m = carol.encrypt(G, b"after bob").unwrap();
    assert!(bob.process(&m).is_err());
    assert_eq!(said(alice.process(&m).unwrap()), b"after bob");

    // An external Add (the ghost device) is refused and not kept.
    let ghost = Device::new(&ident("ghost", 66)).unwrap();
    let add = svc.add(G, &ghost.key_package_ds().unwrap(), 0).unwrap();
    let e = alice.process(&add).unwrap_err();
    eprintln!("Q2 external Add: {e}");
    assert!(e.0.contains("refused"));
    assert_eq!(alice.pending_proposals(G).unwrap(), 0);

    // A proposal signed by a key not in external_senders (same JID, other
    // key), and one naming an index past the list, are rejected by OpenMLS.
    let mut rogue = Service::new(SVC).unwrap();
    rogue.track(&alice.group_info(G, true).unwrap(), None).unwrap();
    let carol_leaf = leaf_of(&rogue, &ident("carol", 3));
    let forged = rogue.remove(G, carol_leaf, 0).unwrap();
    let e = alice.process(&forged).unwrap_err();
    eprintln!("Q2 forged external Remove: {e}");
    assert!(svc.check(&forged).is_err(), "the DS itself rejects it too");
    let e = alice.process(&svc.remove(G, carol_leaf, 7).unwrap()).unwrap_err();
    eprintln!("Q2 sender index past external_senders: {e}");
    assert_eq!(alice.pending_proposals(G).unwrap(), 0);
}

#[test]
fn q3_self_remove() {
    // mls/0's groups (PURE_CIPHERTEXT) cannot: SelfRemove is a PublicMessage.
    let a = Device::new(b"a@example.org/1/s").unwrap();
    let b = Device::new(b"b@example.org/2/s").unwrap();
    a.create(b"room@conference.example.org").unwrap();
    let (_, w) = a.add(b"room@conference.example.org", &[b.key_package().unwrap()]).unwrap();
    a.merge(b"room@conference.example.org").unwrap();
    b.join(&w, b"room@conference.example.org").unwrap();
    let e = b.self_remove(b"room@conference.example.org").unwrap_err();
    eprintln!("Q3 SelfRemove in a ciphertext-only group: {e}");

    let (mut svc, alice, bob) = alice_bob();
    let bob_leaf = leaf_of(&svc, &ident("bob", 2));
    let prop = bob.self_remove(G).unwrap();
    assert_eq!(svc.check(&prop).unwrap(), Verdict::Proposal);
    match alice.process(&prop).unwrap() {
        Processed::Proposal { kind, from, .. } => assert_eq!((kind.as_str(), from), ("self_remove", format!("member:{bob_leaf}"))),
        p => panic!("{p:?}"),
    }
    let (commit, _) = alice.commit_pending(G).unwrap();
    match svc.check(&commit).unwrap() {
        Verdict::Commit { removed, .. } => assert_eq!(removed, vec![bob_leaf]),
        v => panic!("{v:?}"),
    }
    alice.merge(G).unwrap();
    assert!(matches!(bob.process(&commit).unwrap(), Processed::Commit { active: false, .. }));

    // Nobody online to commit: the next joiner's external commit takes the
    // cached SelfRemove up (OpenMLS: SelfRemoves only).
    let carol = Device::new(&ident("carol", 3)).unwrap();
    let info = alice.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    let c = carol.join_external(&info, None, G).unwrap();
    svc.check(&c).unwrap();
    alice.process(&c).unwrap();
    let carol_leaf = leaf_of(&svc, &ident("carol", 3));
    let leave = carol.self_remove(G).unwrap();
    svc.check(&leave).unwrap();
    alice.process(&leave).unwrap();
    let info = alice.group_info(G, true).unwrap();
    let dave = Device::new(&ident("dave", 4)).unwrap();
    let c = dave.join_external_with(&info, None, G, std::slice::from_ref(&leave)).unwrap();
    match svc.check(&c).unwrap() {
        Verdict::Commit { removed, external, .. } => assert_eq!((removed, external), (vec![carol_leaf], true)),
        v => panic!("{v:?}"),
    }
    alice.process(&c).unwrap();
    assert!(matches!(carol.process(&c).unwrap(), Processed::Commit { active: false, .. }));
    assert_eq!(alice.members(G).unwrap().len(), 2);

    // The fallback without SelfRemove: a plain Remove of one's own leaf.
    // An external commit cannot take it up, and it dies with its epoch:
    // a commit landing first leaves it stale, and the leaver is gone.
    let leave = dave.self_remove_plain(G).unwrap();
    let erin = Device::new(&ident("erin", 5)).unwrap();
    let info = alice.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    svc.check(&leave).unwrap();
    let c = erin.join_external_with(&info, None, G, std::slice::from_ref(&leave)).unwrap();
    match svc.check(&c).unwrap() {
        Verdict::Commit { removed, .. } => assert!(removed.is_empty(), "the external commit ignored the plain Remove"),
        v => panic!("{v:?}"),
    }
    alice.process(&c).unwrap();
    let e = alice.process(&leave).unwrap_err();
    eprintln!("Q3 a cached plain Remove after the epoch moved: {e}");
    // Left to the DS: an external Remove at the new epoch.
    let dave_leaf = leaf_of(&svc, &ident("dave", 4));
    let prop = svc.remove(G, dave_leaf, 0).unwrap();
    svc.check(&prop).unwrap();
    alice.process(&prop).unwrap();
    let (commit, _) = alice.commit_pending(G).unwrap();
    assert!(matches!(svc.check(&commit).unwrap(), Verdict::Commit { .. }));
}

/// Q4: n leaves, every one but the creator joined by external commit (so
/// every leaf has filled its path: the steady state's tree), the DS
/// checking each; then sizes and times.
fn grow(n: usize) {
    let mut svc = Service::new(SVC).unwrap();
    let alice = Device::new(&ident("user0000", 1_000_000_000)).unwrap();
    alice.create_ds(G, &[svc.external_sender()]).unwrap();
    let mut info = alice.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    let mut last = None;
    let (mut t_join, mut t_check, mut t_follow) = (0f64, 0f64, 0f64);
    let mut commit_len = 0;
    for i in 1..n {
        let d = Device::new(&ident(&format!("user{i:04}"), 1_000_000_000 + i as u32)).unwrap();
        let t = Instant::now();
        let c = d.join_external(&info, None, G).unwrap();
        let dt_join = t.elapsed().as_secs_f64();
        let t = Instant::now();
        svc.check(&c).unwrap();
        let dt_check = t.elapsed().as_secs_f64();
        let t = Instant::now();
        alice.process(&c).unwrap();
        let dt_follow = t.elapsed().as_secs_f64();
        if i == n - 1 {
            (t_join, t_check, t_follow, commit_len) = (dt_join, dt_check, dt_follow, c.len());
        }
        info = d.group_info(G, true).unwrap();
        last = Some(d);
    }
    let last = last.unwrap();
    let s = last.group_info_sizes(G).unwrap();
    let m = last.encrypt(G, b"x").unwrap();
    assert_eq!(said(alice.process(&m).unwrap()), b"x");
    // The same n by one Add commit of n-1 key packages (the welcome path):
    // a sparse tree (only the committer's path filled), and its welcome.
    let bob = Device::new(&ident("adder", 1)).unwrap();
    bob.create_ds(b"g2", &[svc.external_sender()]).unwrap();
    let kps: Vec<Vec<u8>> = (1..n).map(|i| Device::new(&ident(&format!("u{i:04}"), i as u32)).unwrap().key_package_ds().unwrap()).collect();
    let (_, welcome) = bob.add(b"g2", &kps).unwrap();
    bob.merge(b"g2").unwrap();
    let s2 = bob.group_info_sizes(b"g2").unwrap();
    let b64 = |x: usize| x.div_ceil(3) * 4;
    eprintln!(
        "Q4 n={n:>3} | full tree: GI+tree {} B (base64 {}), GI alone {} B, tree {} B | last external commit {} B: build {:.1} ms, DS check {:.1} ms, member apply {:.1} ms | one-Add path: GI+tree {} B, tree {} B, welcome {} B (base64 {})",
        s.with_tree,
        b64(s.with_tree),
        s.without_tree,
        s.tree,
        commit_len,
        t_join * 1e3,
        t_check * 1e3,
        t_follow * 1e3,
        s2.with_tree,
        s2.tree,
        welcome.len(),
        b64(welcome.len())
    );
}

/// Run in release: cargo test --release --test ds -- --ignored --nocapture
#[test]
#[ignore = "measurement; release build"]
fn q4_group_info_sizes() {
    for n in [10, 100, 300, 500, 1000] {
        grow(n);
    }
}

/// The device side's own checks (docs/protocol/mls-1.md §8): what a joiner
/// reads out of a served GroupInfo before its external commit, the group's
/// external_senders against the service's published one.
#[test]
fn a_served_group_info_inspected() {
    let (mut svc, alice, bob) = alice_bob();
    let info = bob.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    let view = ds::inspect_group_info(&info, None).unwrap();
    assert_eq!((view.group_id.as_slice(), view.epoch), (G, 1));
    let bob_leaf = leaf_of(&svc, &ident("bob", 2));
    assert_eq!(view.signer, bob_leaf, "bob signed it");
    assert_eq!(view.leaves.len(), 2);
    assert!(view.leaves.iter().any(|(_, id, _)| *id == ident("alice", 1)));
    let (sid, skey) = svc.external_sender();
    let published = ds::external_sender(&sid, &skey).unwrap();
    assert_eq!(view.external_senders, vec![published.clone()]);
    assert_eq!(alice.external_senders(G).unwrap(), vec![published.clone()]);
    // The tree beside a tree-less GroupInfo inspects the same.
    let bare = bob.group_info(G, false).unwrap();
    assert!(ds::inspect_group_info(&bare, None).is_err(), "no tree");
    let view2 = ds::inspect_group_info(&bare, Some(&bob.ratchet_tree(G).unwrap())).unwrap();
    assert_eq!((view2.signer, view2.leaves.len()), (bob_leaf, 2));
    // A GroupInfo whose signature does not verify is refused.
    let mut bad = info.clone();
    let n = bad.len();
    bad[n - 3] ^= 0x55;
    assert!(ds::inspect_group_info(&bad, None).is_err(), "a broken signature");

    // A group made from the published bytes holds exactly them.
    let carol = Device::new(&ident("carol", 3)).unwrap();
    carol.create_ds_raw(b"g3", std::slice::from_ref(&published)).unwrap();
    assert_eq!(carol.external_senders(b"g3").unwrap(), vec![published]);
}

/// A commit that keeps the proposals this device holds and adds a device
/// by key package in the same commit; a refused commit dropped with its
/// proposals kept; the external flag on an external commit; exporter
/// secrets agree.
#[test]
fn commit_ds_keeps_held_proposals() {
    let (mut svc, alice, bob) = alice_bob();
    let bob_leaf = leaf_of(&svc, &ident("bob", 2));
    let prop = svc.remove(G, bob_leaf, 0).unwrap();
    svc.check(&prop).unwrap();
    alice.process(&prop).unwrap();
    bob.process(&prop).unwrap();
    assert_eq!(alice.pending_proposals(G).unwrap(), 1);

    // Today's `commit` drops held proposals (mls/0's rule); a service
    // would refuse the result (the Remove left out).
    let carol = Device::new(&ident("carol", 3)).unwrap();
    let (c, _, _) = alice.commit_ds(G, &[carol.key_package().unwrap()], &[]).unwrap();
    // The service refuses it for a reason of its own: the proposals stay.
    alice.discard_keeping(G, true).unwrap();
    assert_eq!(alice.pending_proposals(G).unwrap(), 1, "kept");
    drop(c);
    let (commit, welcome, after) = alice.commit_ds(G, &[carol.key_package().unwrap()], &[]).unwrap();
    // The GroupInfo the commit hands the service describes the epoch after
    // it, signed by alice, with the external_pub a joiner needs.
    let view = ds::inspect_group_info(&after, None).unwrap();
    assert_eq!(view.epoch, 2);
    assert_eq!(view.leaves.len(), 2, "alice and carol (bob removed)");
    match svc.check(&commit).unwrap() {
        Verdict::Commit { removed, added, external, .. } => {
            assert_eq!(removed, vec![bob_leaf]);
            assert_eq!(added, vec![ident("carol", 3)]);
            assert!(!external);
        }
        v => panic!("{v:?}"),
    }
    alice.merge(G).unwrap();
    assert!(matches!(bob.process(&commit).unwrap(), Processed::Commit { active: false, external: false, .. }));
    // A joiner from that GroupInfo, the one the commit made.
    svc.track(&after, None).unwrap();
    let gina = Device::new(&ident("gina", 7)).unwrap();
    let probe = gina.join_external(&after, None, G).unwrap();
    assert!(ds::inspect_group_info(&after, None).is_ok());
    gina.delete(G).unwrap();
    drop(probe);
    carol.join_ds(&welcome.unwrap(), G).unwrap();
    let m = carol.encrypt(G, b"carol by welcome").unwrap();
    assert_eq!(said(alice.process(&m).unwrap()), b"carol by welcome");
    // A welcome that does not open changes nothing (and is no group).
    assert!(Device::new(b"z@example.org/1/s").unwrap().join_ds(b"garbage", G).is_err());

    // An external commit says so.
    let dave = Device::new(&ident("dave", 4)).unwrap();
    let info = carol.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    let c = dave.join_external(&info, None, G).unwrap();
    svc.check(&c).unwrap();
    match alice.process(&c).unwrap() {
        Processed::Commit { external, committer, .. } => assert!(external && committer == ident("dave", 4)),
        p => panic!("{p:?}"),
    }
    carol.process(&c).unwrap();
    let a = alice.export_secret(G, "frame-key", b"ctx", 32).unwrap();
    assert_eq!(a.len(), 32);
    assert_eq!(a, dave.export_secret(G, "frame-key", b"ctx", 32).unwrap());
    assert_ne!(a, alice.export_secret(G, "frame-key", b"other", 32).unwrap());

    // A joiner refused (another commit first) joins again over its own
    // stale group: join_external replaces it.
    let erin = Device::new(&ident("erin", 5)).unwrap();
    let frank = Device::new(&ident("frank", 6)).unwrap();
    let info = dave.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    let c_erin = erin.join_external(&info, None, G).unwrap();
    let c_frank = frank.join_external(&info, None, G).unwrap();
    svc.check(&c_erin).unwrap();
    assert!(svc.check(&c_frank).is_err());
    for d in [&alice, &carol, &dave] {
        d.process(&c_erin).unwrap();
    }
    let info = erin.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    let c_frank = frank.join_external(&info, None, G).unwrap();
    assert!(matches!(svc.check(&c_frank).unwrap(), Verdict::Commit { epoch: 5, .. }));
}

/// Every key package carries SelfRemove now: a service's group takes one
/// made by `key_package` (the room's groups of mls/0 still take it too).
#[test]
fn key_packages_carry_self_remove() {
    let (mut svc, alice, _bob) = alice_bob();
    let carol = Device::new(&ident("carol", 3)).unwrap();
    let (kp, _reference) = carol.key_package_with(true).unwrap();
    let (commit, welcome) = alice.add(G, &[kp.clone()]).unwrap();
    svc.check(&commit).unwrap();
    alice.merge(G).unwrap();
    carol.join_ds(&welcome, G).unwrap();
    let room = Device::new(b"r@example.org/1/s").unwrap();
    room.create(b"room@conference.example.org").unwrap();
    let dave = Device::new(b"d@example.org/4/s").unwrap();
    room.add(b"room@conference.example.org", &[dave.key_package().unwrap()]).unwrap();
}

/// The service's group admits nobody but by their own external commit
/// (mls/1 §4, the user's ruling: nobody is added without knowing it): a
/// member's commit that adds a device is refused by process_ds before
/// anything is applied, as is a handshake whose credential is not the JID
/// the service stamped; the group stays where it was and reads on.
#[test]
fn process_ds_refuses_adds_and_a_foreign_stamp_unapplied() {
    let (mut svc, alice, bob) = alice_bob();
    let carol = Device::new(&ident("carol", 3)).unwrap();
    let (commit, _, _) = alice.commit_ds(G, &[carol.key_package().unwrap()], &[]).unwrap();
    svc.check(&commit).unwrap();
    let e = bob.process_ds(&commit, b"alice@example.org").unwrap_err();
    assert!(e.0.contains("adds"), "{e}");
    assert_eq!(bob.epoch(G).unwrap(), 1, "nothing applied");
    alice.discard(G).unwrap();

    // A plain update by alice, stamped as someone else's: refused unapplied;
    // stamped as alice's: applied.
    let (update, _, _) = alice.commit_ds(G, &[], &[]).unwrap();
    let e = bob.process_ds(&update, b"mallory@example.org").unwrap_err();
    assert!(e.0.contains("stamped"), "{e}");
    assert_eq!(bob.epoch(G).unwrap(), 1);
    assert!(matches!(bob.process_ds(&update, b"Alice@Example.org").unwrap(), Processed::Commit { epoch: 2, .. }));
    alice.merge(G).unwrap();
    let m = alice.encrypt(G, b"still reading").unwrap();
    assert_eq!(said(bob.process_ds(&m, b"").unwrap()), b"still reading");
}

/// A second device of a member's own account joins as anyone does: by its
/// own external commit from the served GroupInfo; the first device applies
/// it (process_ds, stamped with their shared JID) and both read each other.
#[test]
fn a_second_own_device_joins_by_external_commit() {
    let (mut svc, alice, bob) = alice_bob();
    let alice2 = Device::new(&ident("alice", 11)).unwrap();
    let info = bob.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    let c = alice2.join_external(&info, None, G).unwrap();
    match svc.check(&c).unwrap() {
        Verdict::Commit { external, added, .. } => assert!(external && added == vec![ident("alice", 11)]),
        v => panic!("{v:?}"),
    }
    assert!(matches!(alice.process_ds(&c, b"alice@example.org").unwrap(), Processed::Commit { external: true, .. }));
    bob.process_ds(&c, b"alice@example.org").unwrap();
    let m = alice2.encrypt(G, b"from my laptop").unwrap();
    assert_eq!(said(alice.process_ds(&m, b"").unwrap()), b"from my laptop");
}

/// The A7 review's H1: a commit of a service's group may carry only the
/// proposals mls/1 allows; process_ds refuses the rest unapplied (OpenMLS
/// would apply them): an inline Remove of another member's device, a
/// GroupContextExtensions change replacing external_senders, a path whose
/// new leaf names another JID. An inline Remove of the committer's own
/// other device is allowed.
#[test]
fn process_ds_refuses_forbidden_proposals_unapplied() {
    let (mut svc, alice, bob) = alice_bob();
    let alice2 = Device::new(&ident("alice", 11)).unwrap();
    let info = bob.group_info(G, true).unwrap();
    svc.track(&info, None).unwrap();
    let c = alice2.join_external(&info, None, G).unwrap();
    svc.check(&c).unwrap();
    alice.process_ds(&c, b"alice@example.org").unwrap();
    bob.process_ds(&c, b"alice@example.org").unwrap();
    let epoch = bob.epoch(G).unwrap();
    let alice_leaf = alice.own_leaf(G).unwrap();
    let alice2_leaf = alice2.own_leaf(G).unwrap();
    let bob_leaf = bob.own_leaf(G).unwrap();

    // Bob removes alice's device inline: refused by alice2, unapplied.
    let (kick, _, _) = bob.commit_ds(G, &[], &[alice_leaf]).unwrap();
    let e = alice2.process_ds(&kick, b"bob@example.org").unwrap_err();
    assert!(e.0.contains("another member's device"), "{e}");
    assert_eq!(alice2.epoch(G).unwrap(), epoch);
    bob.discard(G).unwrap();

    // A GroupContextExtensions change (a new external sender): refused.
    let rogue = Service::new(b"muc2:rogue.example.org").unwrap();
    let gce = bob.commit_forbidden(G, Some(&[rogue.external_sender()]), None).unwrap();
    let e = alice.process_ds(&gce, b"bob@example.org").unwrap_err();
    assert!(e.0.contains("GroupContextExtensions"), "{e}");
    assert_eq!(alice.epoch(G).unwrap(), epoch);
    bob.discard(G).unwrap();

    // A path whose leaf now names another JID: refused.
    let swap = bob.commit_forbidden(G, None, Some(&ident("alice", 77))).unwrap();
    let e = alice.process_ds(&swap, b"bob@example.org").unwrap_err();
    assert!(e.0.contains("names another JID"), "{e}");
    assert_eq!(alice.epoch(G).unwrap(), epoch);
    bob.discard(G).unwrap();

    // Alice removes her own other device inline: allowed.
    let (own, _, _) = alice.commit_ds(G, &[], &[alice2_leaf]).unwrap();
    assert!(matches!(bob.process_ds(&own, b"alice@example.org").unwrap(), Processed::Commit { .. }));
    assert_ne!(bob_leaf, alice2_leaf);
}
