#!/usr/bin/env python3
"""Vectors for tacky-olm (Olm, Megolm and SAS over vodozemac), from a
second implementation: libolm, through its own Python bindings.

python-olm 3.2.16 is matrix-org's binding of libolm 3.2.16, the C++
reference implementation of Olm and Megolm that Element and every older
Matrix client ran before vodozemac; it shares no code with vodozemac. The
wheel is pinned by hash (below), libolm is inside it. libolm draws all its
randomness from the buffers its binding passes in (os.urandom), so the
binding's URANDOM is replaced here by a SHA-256 counter stream over a fixed
seed: a rerun writes the same bytes.

Made with, from the repository root (a throwaway container, nothing on the
host):

    podman run --rm -v $PWD/tests/client/fixtures/matrix:/w:Z \\
        -v $PWD/tacky-olm/tests/fixtures:/c:Z \\
        docker.io/library/python:3.11-slim sh -c '
          printf "%s\\n" \\
            "python-olm==3.2.16 --hash=sha256:d41ce8cf04bfe0986c802986d04d2808fbb0f8ddd7a5a53c1f2eef7a9db76ae1" \\
            "cffi==2.1.1 --hash=sha256:34e261f78cb6ceaaa36f42f2613f4380d94d9c759a9c73c769ee6e0247364632" \\
            "pycparser==3.12 --hash=sha256:a076f3f489b39b43ed13563a1dafe42447445bec2e294154ec5c57fcdda4c85e" \\
            > /tmp/req.txt &&
          pip install -q --root-user-action=ignore --only-binary=:all: \\
              --require-hashes -r /tmp/req.txt &&
          python3 /w/gen.py /w /c'

It writes vectors.txt into each directory it is given (the same bytes: the
Tcl suites read the first, tacky-olm's own tests the second, so the crate
stays whole on its own). One vector per line, `kind name key=value ...`;
base64 is Matrix's unpadded base64, `hex` fields are bytes in hex (the
plaintexts, the canonical JSON, the pickles' passphrase).

libolm's pickles (the `pickle` fields) are libolm's own encrypted format
under the passphrase; tacky-olm reads none of them (vodozemac's
libolm-compat is off in the library). Its test tests/fixtures.rs turns them
into vodozemac pickles with vodozemac's importer, in the test build only,
and writes those to pickles.txt beside vectors.txt (`cargo test -- --ignored
write_pickles`, see that file), which is how a Tcl suite gets the same
accounts and sessions through `tacky::olm ... from_bytes`.

Kinds:
  account  NAME curve25519 ed25519 pickle passphrase(hex)
           an Olm account; bob's also `otk` lines and a `fallback` line
  otk      NAME index key       a one-time key of the account, in order
  fallback NAME key             the account's unpublished fallback key
  signed   NAME key json(hex) signature
           an Ed25519 signature by the account's key over a canonical
           JSON (a DeviceKeys, then a signed_curve25519 KeyObject)
  olm      STEP from type body plain(hex)
           the Olm transcript, in the order it happened: alice opens a
           session with bob's first one-time key and sends a1..a3
           (pre-key messages), bob answers b1 and b2, alice sends a4, a5
           (normal messages now), bob sends b3 and b4; carol opens one with
           bob's fallback key and sends c1
  session  NAME id pickle passphrase(hex)
           libolm session pickles: alice_after_a3 (alice's, before b1),
           alice_after_a5 (hers after sending a5, before b3), bob_after_b2
           (bob's, after sending b2), and the session id both sides share
  megolm   NAME ...             an outbound group session: `key0` its
           session_key at index 0 and its id, `m0`..`m9` ten ciphertexts
           with their plaintexts, `export3` an inbound session made from
           key0 exported at index 3, `key10` the session_key at index 10,
           `pickle` the outbound session's libolm pickle after m9
  sas      NAME ...             a SAS between two libolm SAS objects: both
           public keys, the info string, the six bytes, the seven emoji
           indices and the three decimals the spec derives from them, and
           MACs (hkdf-hmac-sha256.v2, libolm's calculate_mac_fixed_base64)
           of a key and of a key-id list; `secrets` the two private keys
           (hex), which no SAS API takes in, for a test to derive from
  backup   NAME ...             server-side key backup
           (m.megolm_backup.v1.curve25519-aes-sha2, libolm's PkEncryption):
           `key` the backup's private key (hex, the stream's bytes libolm
           drew, recorded), its public key and the recovery key the spec
           derives from it (base58 of 0x8B 0x01, the key and a parity byte,
           written here without the spaces between its groups); `session`
           one session_data, the room key of the Megolm session above
           exported at index 0 as the spec's BackupSessionData, encrypted
           by libolm to that public key (ephemeral, mac, ciphertext, the
           plaintext in hex)
"""

import hashlib
import json
import os
import sys

import olm
import olm.account
import olm.group_session
import olm.pk
import olm.sas
import olm.session

SEED = b"tacky-olm fixtures 2026-10-25"
PASSPHRASE = b"tacky-olm fixture"


class Stream:
    """SHA-256 in counter mode over the seed: libolm's randomness, fixed."""

    def __init__(self, seed):
        self.seed = seed
        self.counter = 0

    def __call__(self, n):
        out = b""
        while len(out) < n:
            out += hashlib.sha256(self.seed + self.counter.to_bytes(8, "big")).digest()
            self.counter += 1
        return out[:n]


stream = Stream(SEED)
for module in (olm.account, olm.session, olm.group_session, olm.pk, olm.sas):
    module.URANDOM = stream

lines = []


def emit(kind, name, **fields):
    parts = [kind, name] + ["%s=%s" % (k, v) for k, v in fields.items()]
    for part in parts:
        assert " " not in part and "\n" not in part, part
    lines.append(" ".join(parts))


def canonical(obj):
    """Matrix's canonical JSON: keys sorted, no whitespace, UTF-8."""
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def text_of(pickle):
    """A pickle as the binding returns it (bytes), as text."""
    return pickle.decode() if isinstance(pickle, bytes) else pickle


def account(name, a):
    keys = a.identity_keys
    emit("account", name, curve25519=keys["curve25519"], ed25519=keys["ed25519"],
         pickle=text_of(a.pickle(PASSPHRASE.decode())), passphrase=PASSPHRASE.hex())


# ---- accounts and signatures ------------------------------------------------

alice = olm.Account()
bob = olm.Account()
carol = olm.Account()
bob.generate_one_time_keys(5)
bob.generate_fallback_key()
bob_otks = list(bob.one_time_keys["curve25519"].values())
bob_fallback = list(bob.fallback_key["curve25519"].values())[0]

account("alice", alice)
account("bob", bob)
account("carol", carol)
for i, key in enumerate(bob_otks):
    emit("otk", "bob", index=i, key=key)
emit("fallback", "bob", key=bob_fallback)

device_keys = {
    "user_id": "@alice:example.test",
    "device_id": "ALICEDEVICE",
    "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
    "keys": {
        "curve25519:ALICEDEVICE": alice.identity_keys["curve25519"],
        "ed25519:ALICEDEVICE": alice.identity_keys["ed25519"],
    },
}
signed = canonical(device_keys)
emit("signed", "device_keys", key=alice.identity_keys["ed25519"], json=signed.hex(), signature=alice.sign(signed))
key_object = canonical({"key": bob_otks[0]})
emit("signed", "key_object", key=bob.identity_keys["ed25519"], json=key_object.hex(), signature=bob.sign(key_object))

# ---- Olm ---------------------------------------------------------------------


def plain(step, sender, recipient):
    return canonical({
        "type": "m.room_key",
        "content": {"step": step, "text": "Olm message %s, pas d'été sans ü" % step},
        "sender": "@%s:example.test" % sender,
        "recipient": "@%s:example.test" % recipient,
    })


def send(session, step, sender, recipient):
    text = plain(step, sender, recipient)
    message = session.encrypt(text)
    emit("olm", step, **{"from": sender}, type=message.message_type, body=message.ciphertext, plain=text.hex())
    return message, text


def received(session, message, text):
    assert session.decrypt(message).encode("utf-8") == text


a_session = olm.OutboundSession(alice, bob.identity_keys["curve25519"], bob_otks[0])
a1 = send(a_session, "a1", "alice", "bob")
a2 = send(a_session, "a2", "alice", "bob")
a3 = send(a_session, "a3", "alice", "bob")
alice_after_a3 = text_of(a_session.pickle(PASSPHRASE.decode()))

b_session = olm.InboundSession(bob, a1[0], alice.identity_keys["curve25519"])
bob.remove_one_time_keys(b_session)
for message, text in (a1, a2, a3):
    received(b_session, message, text)
b1 = send(b_session, "b1", "bob", "alice")
b2 = send(b_session, "b2", "bob", "alice")
bob_after_b2 = text_of(b_session.pickle(PASSPHRASE.decode()))
for message, text in (b1, b2):
    received(a_session, message, text)
a4 = send(a_session, "a4", "alice", "bob")
a5 = send(a_session, "a5", "alice", "bob")
alice_after_a5 = text_of(a_session.pickle(PASSPHRASE.decode()))
for message, text in (a4, a5):
    received(b_session, message, text)
b3 = send(b_session, "b3", "bob", "alice")
b4 = send(b_session, "b4", "bob", "alice")
received(a_session, *b4)
received(a_session, *b3)
assert a_session.id == b_session.id

c_session = olm.OutboundSession(carol, bob.identity_keys["curve25519"], bob_fallback)
c1 = send(c_session, "c1", "carol", "bob")

emit("session", "alice_after_a3", id=a_session.id, pickle=alice_after_a3, passphrase=PASSPHRASE.hex())
emit("session", "alice_after_a5", id=a_session.id, pickle=alice_after_a5, passphrase=PASSPHRASE.hex())
emit("session", "bob_after_b2", id=b_session.id, pickle=bob_after_b2, passphrase=PASSPHRASE.hex())

# ---- Megolm ------------------------------------------------------------------

outbound = olm.OutboundGroupSession()
key0 = outbound.session_key
emit("megolm", "key0", id=outbound.id, index=outbound.message_index, key=key0)
inbound = olm.InboundGroupSession(key0)
for i in range(10):
    text = canonical({
        "type": "m.room.message",
        "content": {"msgtype": "m.text", "body": "Megolm message %d" % i},
        "room_id": "!room:example.test",
    })
    ciphertext = outbound.encrypt(text)
    decrypted, index = inbound.decrypt(ciphertext)
    assert decrypted.encode("utf-8") == text and index == i
    emit("megolm", "m%d" % i, index=i, ciphertext=ciphertext, plain=text.hex())
emit("megolm", "export3", index=3, key=inbound.export_session(3))
emit("megolm", "key10", id=outbound.id, index=outbound.message_index, key=outbound.session_key)
emit("megolm", "pickle", id=outbound.id, index=outbound.message_index,
     pickle=text_of(outbound.pickle(PASSPHRASE.decode())), passphrase=PASSPHRASE.hex())

# ---- SAS ---------------------------------------------------------------------

# The SAS objects' private keys are the stream's next bytes, recorded on the
# way through (nothing more is drawn), so a test can derive what libolm
# derived from them and hold a SAS of its own against libolm's.
drawn = []


def recorded(n):
    out = stream(n)
    drawn.append(out)
    return out


olm.sas.URANDOM = recorded
sas_a = olm.sas.Sas()
sas_b = olm.sas.Sas()
olm.sas.URANDOM = stream
assert len(drawn) == 2 and all(len(d) == 32 for d in drawn), drawn
sas_a.set_their_pubkey(sas_b.pubkey)
sas_b.set_their_pubkey(sas_a.pubkey)
txn = "fixtureTxn1"
info = "MATRIX_KEY_VERIFICATION_SAS|@alice:example.test|ALICEDEVICE|%s|@bob:example.test|BOBDEVICE|%s|%s" % (
    sas_a.pubkey, sas_b.pubkey, txn)
sas_bytes = sas_a.generate_bytes(info, 6)
assert sas_bytes == sas_b.generate_bytes(info, 6)
bits = int.from_bytes(sas_bytes, "big")
emoji = [(bits >> (48 - 6 * (i + 1))) & 63 for i in range(7)]
decimals = [((bits >> (48 - 13 * (i + 1))) & 0x1FFF) + 1000 for i in range(3)]
emit("sas", "keys", a=sas_a.pubkey, b=sas_b.pubkey, txn=txn)
emit("sas", "secrets", a=drawn[0].hex(), b=drawn[1].hex())
emit("sas", "bytes", info=info.encode().hex(), bytes=bytes(sas_bytes).hex(),
     emoji=",".join(map(str, emoji)), decimals=",".join(map(str, decimals)))
mac_base = "MATRIX_KEY_VERIFICATION_MAC@alice:example.testALICEDEVICE@bob:example.testBOBDEVICE%s" % txn
key_id = "ed25519:ALICEDEVICE"
mac_info = mac_base + key_id
mac = sas_a.calculate_mac_fixed_base64(alice.identity_keys["ed25519"], mac_info)
assert mac == sas_b.calculate_mac_fixed_base64(alice.identity_keys["ed25519"], mac_info)
emit("sas", "mac_key", input=alice.identity_keys["ed25519"].encode().hex(), info=mac_info.encode().hex(), mac=mac)
keys_info = mac_base + "KEY_IDS"
keys_mac = sas_a.calculate_mac_fixed_base64(key_id, keys_info)
emit("sas", "mac_key_ids", input=key_id.encode().hex(), info=keys_info.encode().hex(), mac=keys_mac)

# ---- Key backup --------------------------------------------------------------

# The backup's private key is the stream's next 32 bytes, recorded as the
# SAS keys are; the ephemeral key of the encryption is drawn after it.
BASE58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"


def recovery_key(secret):
    """The spec's recovery key: base58 of 0x8B 0x01, the key and the XOR of
    all those bytes (bitcoin's alphabet), without the spaces."""
    raw = bytes([0x8B, 0x01]) + secret
    parity = 0
    for b in raw:
        parity ^= b
    raw += bytes([parity])
    n = int.from_bytes(raw, "big")
    out = ""
    while n:
        n, r = divmod(n, 58)
        out = BASE58[r] + out
    for b in raw:
        if b != 0:
            break
        out = "1" + out
    return out


drawn_pk = []


def recorded_pk(n):
    out = stream(n)
    drawn_pk.append(out)
    return out


olm.pk.URANDOM = recorded_pk
backup = olm.pk.PkDecryption()
olm.pk.URANDOM = stream
assert len(drawn_pk) == 1 and len(drawn_pk[0]) == 32, drawn_pk
emit("backup", "key", secret=drawn_pk[0].hex(), public=backup.public_key, recovery=recovery_key(drawn_pk[0]))
session_data = canonical({
    "algorithm": "m.megolm.v1.aes-sha2",
    "forwarding_curve25519_key_chain": [],
    "sender_claimed_keys": {"ed25519": alice.identity_keys["ed25519"]},
    "sender_key": alice.identity_keys["curve25519"],
    "session_key": inbound.export_session(0),
})
sealed = olm.pk.PkEncryption(backup.public_key).encrypt(session_data.decode("utf-8"))
assert backup.decrypt(sealed).encode("utf-8") == session_data
emit("backup", "session", id=outbound.id, ephemeral=sealed.ephemeral_key, mac=sealed.mac,
     ciphertext=sealed.ciphertext, plain=session_data.hex())

text = "\n".join(lines) + "\n"
for directory in sys.argv[1:] or [os.path.dirname(os.path.abspath(__file__))]:
    with open(os.path.join(directory, "vectors.txt"), "w", encoding="utf-8") as f:
        f.write(text)
