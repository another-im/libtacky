//! A group of three devices: created, grown, spoken in, saved and loaded,
//! with two commits racing for one epoch.

use tacky_mls::{Device, Processed};

const ROOM: &[u8] = b"room@conference.example.org";

fn said(p: Processed) -> (Vec<u8>, Vec<u8>) {
    match p {
        Processed::Application { sender, plaintext } => (sender, plaintext),
        other => panic!("not an application message: {other:?}"),
    }
}

#[test]
fn three_devices_speak_and_survive_a_restart() {
    let alice = Device::new(b"alice@example.org/1").unwrap();
    let bob = Device::new(b"bob@example.org/2").unwrap();
    let carol = Device::new(b"carol@example.org/3").unwrap();

    alice.create(ROOM).unwrap();
    let (commit, welcome) = alice.add(ROOM, &[bob.key_package().unwrap()]).unwrap();
    assert_eq!(Device::peek(&commit).unwrap(), (ROOM.to_vec(), 0, true));
    assert_eq!(alice.merge(ROOM).unwrap(), 1);
    assert_eq!(bob.join(&welcome, ROOM).unwrap(), ROOM);
    assert!(bob.has(ROOM) && !carol.has(ROOM));

    let hello = alice.encrypt(ROOM, b"hello bob").unwrap();
    assert_eq!(Device::peek(&hello).unwrap(), (ROOM.to_vec(), 1, false));
    assert_eq!(said(bob.process(&hello).unwrap()), (b"alice@example.org/1".to_vec(), b"hello bob".to_vec()));
    // A message opens once: its key is used up.
    assert!(bob.process(&hello).is_err());

    // Bob restarts: everything it needs is in what it saved.
    let bob = Device::load(&bob.save().unwrap()).unwrap();
    assert_eq!(bob.identity(), b"bob@example.org/2");

    // Bob adds Carol; Alice follows the commit.
    let (commit, welcome) = bob.add(ROOM, &[carol.key_package().unwrap()]).unwrap();
    assert_eq!(bob.merge(ROOM).unwrap(), 2);
    assert!(matches!(alice.process(&commit).unwrap(), Processed::Commit { epoch: 2, active: true, .. }));
    carol.join(&welcome, ROOM).unwrap();
    assert_eq!(carol.members(ROOM).unwrap().len(), 3);

    let all = carol.encrypt(ROOM, b"hello all").unwrap();
    assert_eq!(said(alice.process(&all).unwrap()).1, b"hello all");
    assert_eq!(said(bob.process(&all).unwrap()).1, b"hello all");
    // What Carol was not there for stays closed to her.
    assert!(carol.process(&hello).is_err());
}

#[test]
fn of_two_commits_for_one_epoch_the_group_takes_the_first() {
    let alice = Device::new(b"alice@example.org/1").unwrap();
    let bob = Device::new(b"bob@example.org/2").unwrap();
    let carol = Device::new(b"carol@example.org/3").unwrap();
    let dave = Device::new(b"dave@example.org/4").unwrap();
    alice.create(ROOM).unwrap();
    let (_, welcome) = alice.add(ROOM, &[bob.key_package().unwrap()]).unwrap();
    alice.merge(ROOM).unwrap();
    bob.join(&welcome, ROOM).unwrap();

    // Both add someone at epoch 1; the room relays Alice's first.
    let (alices, carols_welcome) = alice.add(ROOM, &[carol.key_package().unwrap()]).unwrap();
    let (_bobs, _) = bob.add(ROOM, &[dave.key_package().unwrap()]).unwrap();
    alice.merge(ROOM).unwrap();
    bob.discard(ROOM).unwrap();
    assert!(matches!(bob.process(&alices).unwrap(), Processed::Commit { epoch: 2, active: true, .. }));
    carol.join(&carols_welcome, ROOM).unwrap();

    // Bob adds Dave again, on the epoch the group is in now.
    let (commit, welcome) = bob.add(ROOM, &[dave.key_package().unwrap()]).unwrap();
    bob.merge(ROOM).unwrap();
    alice.process(&commit).unwrap();
    carol.process(&commit).unwrap();
    dave.join(&welcome, ROOM).unwrap();
    assert_eq!(alice.epoch(ROOM).unwrap(), 3);
    assert_eq!(dave.members(ROOM).unwrap().len(), 4);
}

#[test]
fn a_removed_device_reads_nothing_after() {
    let alice = Device::new(b"alice@example.org/1").unwrap();
    let bob = Device::new(b"bob@example.org/2").unwrap();
    alice.create(ROOM).unwrap();
    let (_, welcome) = alice.add(ROOM, &[bob.key_package().unwrap()]).unwrap();
    alice.merge(ROOM).unwrap();
    bob.join(&welcome, ROOM).unwrap();

    let commit = alice.remove(ROOM, &[b"bob@example.org/2".to_vec()]).unwrap();
    alice.merge(ROOM).unwrap();
    assert!(matches!(bob.process(&commit).unwrap(), Processed::Commit { epoch: 2, active: false, .. }));
    assert!(!bob.has(ROOM));
    let after = alice.encrypt(ROOM, b"without bob").unwrap();
    assert!(bob.process(&after).is_err());
    assert_eq!(alice.members(ROOM).unwrap().len(), 1);
}

#[test]
fn one_commit_adds_and_removes_and_an_empty_one_updates() {
    let alice = Device::new(b"alice@example.org/1").unwrap();
    let bob = Device::new(b"bob@example.org/2").unwrap();
    let carol = Device::new(b"carol@example.org/3").unwrap();
    alice.create(ROOM).unwrap();
    let (_, welcome) = alice.commit(ROOM, &[bob.key_package().unwrap()], &[]).unwrap();
    alice.merge(ROOM).unwrap();
    bob.join(&welcome.unwrap(), ROOM).unwrap();
    let bob_leaf = bob.own_leaf(ROOM).unwrap();
    assert!(alice.leaves(ROOM).unwrap().iter().any(|(i, id, _)| *i == bob_leaf && id == b"bob@example.org/2"));
    // Bob out, Carol in, in one commit.
    let (commit, welcome) = alice.commit(ROOM, &[carol.key_package().unwrap()], &[bob_leaf]).unwrap();
    alice.merge(ROOM).unwrap();
    assert!(matches!(bob.process(&commit).unwrap(), Processed::Commit { active: false, ref committer, .. } if committer == b"alice@example.org/1"));
    carol.join(&welcome.unwrap(), ROOM).unwrap();
    assert_eq!(alice.members(ROOM).unwrap().len(), 2);
    // Nobody can remove itself.
    assert!(alice.commit(ROOM, &[], &[alice.own_leaf(ROOM).unwrap()]).is_err());
    // An empty commit: a new epoch, nobody added, no welcome.
    let (update, none) = carol.commit(ROOM, &[], &[]).unwrap();
    assert!(none.is_none());
    assert_eq!(carol.merge(ROOM).unwrap(), 3);
    assert!(matches!(alice.process(&update).unwrap(), Processed::Commit { epoch: 3, active: true, .. }));
    let m = alice.encrypt(ROOM, b"after the update").unwrap();
    assert_eq!(said(carol.process(&m).unwrap()).1, b"after the update");
}

#[test]
fn a_last_resort_package_opens_two_welcomes_and_a_one_time_one_only_one() {
    let alice = Device::new(b"alice@example.org/1").unwrap();
    let bob = Device::new(b"bob@example.org/2").unwrap();
    let (once, once_ref) = bob.key_package_with(false).unwrap();
    let (last, last_ref) = bob.key_package_with(true).unwrap();
    assert_eq!(Device::key_package_ref(&once).unwrap(), once_ref);
    assert_ne!(once_ref, last_ref);
    let rooms: [&[u8]; 4] = [b"r1@c.example.org", b"r2@c.example.org", b"r3@c.example.org", b"r4@c.example.org"];
    for r in rooms {
        alice.create(r).unwrap();
    }
    let (_, w1) = alice.add(rooms[0], &[once.clone()]).unwrap();
    alice.merge(rooms[0]).unwrap();
    let (_, w2) = alice.add(rooms[1], &[once]).unwrap();
    alice.merge(rooms[1]).unwrap();
    assert_eq!(Device::welcome_refs(&w1).unwrap(), vec![once_ref.clone()]);
    bob.join(&w1, rooms[0]).unwrap();
    assert!(bob.join(&w2, rooms[1]).is_err());
    let (_, w3) = alice.add(rooms[2], &[last.clone()]).unwrap();
    alice.merge(rooms[2]).unwrap();
    let (_, w4) = alice.add(rooms[3], &[last]).unwrap();
    alice.merge(rooms[3]).unwrap();
    bob.join(&w3, rooms[2]).unwrap();
    bob.join(&w4, rooms[3]).unwrap();
    // Forgotten, the last-resort package opens nothing more.
    bob.forget_key_package(&last_ref).unwrap();
    alice.create(b"r5@c.example.org").unwrap();
    let (_, w5) = alice.add(b"r5@c.example.org", &[bob.key_package_with(true).unwrap().0]).unwrap();
    bob.join(&w5, b"r5@c.example.org").unwrap();
}

#[test]
fn a_welcome_for_a_group_held_replaces_it() {
    let alice = Device::new(b"alice@example.org/1").unwrap();
    let bob = Device::new(b"bob@example.org/2").unwrap();
    alice.create(ROOM).unwrap();
    let (_, w) = alice.add(ROOM, &[bob.key_package().unwrap()]).unwrap();
    alice.merge(ROOM).unwrap();
    bob.join(&w, ROOM).unwrap();
    let bob_leaf = alice.leaves(ROOM).unwrap().into_iter().find(|(_, id, _)| id == b"bob@example.org/2").unwrap().0;
    // Bob fell out of step; Alice takes the old leaf out and adds it anew,
    // in one commit.
    let (_, w) = alice.commit(ROOM, &[bob.key_package().unwrap()], &[bob_leaf]).unwrap();
    alice.merge(ROOM).unwrap();
    assert_eq!(bob.join(&w.unwrap(), ROOM).unwrap(), ROOM);
    assert_eq!(bob.epoch(ROOM).unwrap(), 2);
    let m = alice.encrypt(ROOM, b"back").unwrap();
    assert_eq!(said(bob.process(&m).unwrap()).1, b"back");
    // Gone, the group is not there.
    bob.delete(ROOM).unwrap();
    assert!(!bob.has(ROOM));
}

#[test]
fn garbage_is_an_error_never_a_panic() {
    let alice = Device::new(b"alice@example.org/1").unwrap();
    alice.create(ROOM).unwrap();
    let good = alice.key_package().unwrap();
    let mut inputs: Vec<Vec<u8>> = vec![vec![], vec![0], vec![0xff; 300]];
    for i in (0..good.len()).step_by(7) {
        let mut flipped = good.clone();
        flipped[i] ^= 0x41;
        inputs.push(flipped);
        inputs.push(good[..i].to_vec());
    }
    for bytes in &inputs {
        let _ = Device::key_package_identity(bytes);
        let _ = Device::key_package_ref(bytes);
        let _ = Device::peek(bytes);
        let _ = Device::welcome_refs(bytes);
        let _ = alice.process(bytes);
        let _ = alice.join(bytes, ROOM);
        let _ = alice.welcome_sender(bytes, ROOM);
        let _ = alice.welcome_members(bytes, ROOM);
    }
}

#[test]
fn a_welcome_for_another_group_changes_nothing() {
    // Bob is in the room's group with Alice. Mallory makes a group of the
    // room's id and adds Bob, sending the welcome as one for another room.
    let alice = Device::new(b"alice@example.org/1").unwrap();
    let bob = Device::new(b"bob@example.org/2").unwrap();
    let mallory = Device::new(b"mallory@example.org/6").unwrap();
    alice.create(ROOM).unwrap();
    let (_, w) = alice.add(ROOM, &[bob.key_package().unwrap()]).unwrap();
    alice.merge(ROOM).unwrap();
    bob.join(&w, ROOM).unwrap();
    let (once, _) = bob.key_package_with(false).unwrap();
    mallory.create(ROOM).unwrap();
    let (_, stray) = mallory.add(ROOM, &[once]).unwrap();
    mallory.merge(ROOM).unwrap();
    const OTHER: &[u8] = b"other@conference.example.org";
    assert!(bob.join(&stray, OTHER).is_err());
    assert!(bob.welcome_sender(&stray, OTHER).is_err());
    // Bob's group is the one it shared with Alice, untouched.
    assert!(bob.has(ROOM));
    assert_eq!(bob.members(ROOM).unwrap().iter().map(|m| m.0.clone()).collect::<Vec<_>>().len(), 2);
    let m = alice.encrypt(ROOM, b"still here").unwrap();
    assert_eq!(said(bob.process(&m).unwrap()).1, b"still here");
    // Who made it is told without taking it, as often as asked: the
    // one-time package it was made for is not used up by asking.
    for _ in 0..2 {
        let (identity, _key, epoch) = bob.welcome_sender(&stray, ROOM).unwrap();
        assert_eq!((identity.as_slice(), epoch), (&b"mallory@example.org/6"[..], 1));
    }
    // The group it would join is told the same way: Mallory and Bob.
    let mut who: Vec<_> = bob.welcome_members(&stray, ROOM).unwrap().into_iter().map(|m| m.1).collect();
    who.sort();
    assert_eq!(who, vec![b"bob@example.org/2".to_vec(), b"mallory@example.org/6".to_vec()]);
    assert!(bob.welcome_members(&stray, OTHER).is_err());
    let m = alice.encrypt(ROOM, b"and still").unwrap();
    assert_eq!(said(bob.process(&m).unwrap()).1, b"and still");
    // Taken for the room's id, it replaces the group (the caller decides).
    assert_eq!(bob.join(&stray, ROOM).unwrap(), ROOM);
    assert!(bob.members(ROOM).unwrap().iter().any(|m| m.0 == b"mallory@example.org/6"));
    // And the one-time package is used up now.
    assert!(bob.welcome_sender(&stray, ROOM).is_err());
}
