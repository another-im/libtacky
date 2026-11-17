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
    assert_eq!(bob.join(&welcome).unwrap(), ROOM);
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
    assert_eq!(alice.process(&commit).unwrap(), Processed::Commit { epoch: 2, active: true });
    carol.join(&welcome).unwrap();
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
    bob.join(&welcome).unwrap();

    // Both add someone at epoch 1; the room relays Alice's first.
    let (alices, carols_welcome) = alice.add(ROOM, &[carol.key_package().unwrap()]).unwrap();
    let (_bobs, _) = bob.add(ROOM, &[dave.key_package().unwrap()]).unwrap();
    alice.merge(ROOM).unwrap();
    bob.discard(ROOM).unwrap();
    assert_eq!(bob.process(&alices).unwrap(), Processed::Commit { epoch: 2, active: true });
    carol.join(&carols_welcome).unwrap();

    // Bob adds Dave again, on the epoch the group is in now.
    let (commit, welcome) = bob.add(ROOM, &[dave.key_package().unwrap()]).unwrap();
    bob.merge(ROOM).unwrap();
    alice.process(&commit).unwrap();
    carol.process(&commit).unwrap();
    dave.join(&welcome).unwrap();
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
    bob.join(&welcome).unwrap();

    let commit = alice.remove(ROOM, &[b"bob@example.org/2".to_vec()]).unwrap();
    alice.merge(ROOM).unwrap();
    assert_eq!(bob.process(&commit).unwrap(), Processed::Commit { epoch: 2, active: false });
    assert!(!bob.has(ROOM));
    let after = alice.encrypt(ROOM, b"without bob").unwrap();
    assert!(bob.process(&after).is_err());
    assert_eq!(alice.members(ROOM).unwrap().len(), 1);
}
