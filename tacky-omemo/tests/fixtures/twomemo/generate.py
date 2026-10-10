"""Fixtures from python-twomemo (Syndace's OMEMO 2 backend for python-omemo),
the second oracle of tests/twomemo.rs. Not run by the tests: the fixtures it
wrote are checked in. Run in an image with python-omemo and twomemo (the
tests/servers/omemo-bot image has both), alternating with the Rust side:

    cargo test --test twomemo -- --ignored generate   # 1: our store and bundle
    python3 generate.py init                          # 2: twomemo's bundle, its key exchange to us
    cargo test --test twomemo -- --ignored generate   # 3: our key exchange to twomemo
    python3 generate.py reply                         # 4: twomemo accepts it and replies

Every value is one line `name hex` in a .txt file of this directory;
twomemo's own state between the steps is state.json, not kept. To
regenerate, delete every .txt here first.
"""
import asyncio, json, os, sys

import x3dh
from omemo.storage import Storage, Just, Nothing
from twomemo.twomemo import (Twomemo, BundleImpl, KeyExchangeImpl, EncryptedKeyMaterialImpl,
                             ContentImpl, PlainKeyMaterialImpl)

HERE = os.path.dirname(os.path.abspath(__file__))
OURS, THEIRS = ("tacky@example.org", 1001), ("twomemo@example.org", 2002)


def read(name):
    with open(os.path.join(HERE, name + ".txt")) as f:
        return {k: bytes.fromhex(v) for k, v in (line.split() for line in f if line.strip())}


def write(name, values):
    with open(os.path.join(HERE, name + ".txt"), "w") as f:
        for k, v in values.items():
            f.write(f"{k} {v.hex()}\n")


class FileStorage(Storage):
    def __init__(self):
        super().__init__(disable_cache=True)
        self.path = os.path.join(HERE, "state.json")
        self.data = json.load(open(self.path)) if os.path.exists(self.path) else {}

    async def _load(self, key):
        return Just(self.data[key]) if key in self.data else Nothing()

    async def _store(self, key, value):
        self.data[key] = value
        json.dump(self.data, open(self.path, "w"), indent=1, sort_keys=True)

    async def _delete(self, key):
        self.data.pop(key, None)
        json.dump(self.data, open(self.path, "w"), indent=1, sort_keys=True)


async def init(backend):
    await backend.generate_pre_keys(100)
    bundle = await backend.get_bundle(*THEIRS)
    pre_key = sorted(bundle.pre_key_ids.items(), key=lambda item: item[1])[0]
    write("twomemo-bundle", {
        "identity": bundle.identity_key,
        "signed_prekey_id": bundle.signed_pre_key_id.to_bytes(4, "big"),
        "signed_prekey": bundle.bundle.signed_pre_key,
        "signature": bundle.bundle.signed_pre_key_sig,
        "prekey_id": pre_key[1].to_bytes(4, "big"),
        "prekey": pre_key[0],
    })
    ours = read("ours-bundle")
    their_view = BundleImpl(
        OURS[0], OURS[1],
        x3dh.Bundle(ours["identity"], ours["signed_prekey"], ours["signature"], frozenset([ours["prekey"]])),
        int.from_bytes(ours["signed_prekey_id"], "big"),
        {ours["prekey"]: int.from_bytes(ours["prekey_id"], "big")},
    )
    content, plain = await backend.encrypt_plaintext(b"from twomemo")
    session, encrypted = await backend.build_session_active(*OURS, their_view, plain)
    await backend.store_session(session)
    write("twomemo-to-ours", {
        "kex": session.key_exchange.serialize(encrypted.serialize()),
        "ciphertext": content.ciphertext,
        "key_material": plain.key + plain.auth_tag,
    })


async def reply(backend):
    ours = read("ours-to-twomemo")
    key_exchange, authenticated = KeyExchangeImpl.parse(ours["kex"])
    encrypted = EncryptedKeyMaterialImpl.parse(authenticated, *OURS)
    session, plain = await backend.build_session_passive(*OURS, key_exchange, encrypted)
    text = await backend.decrypt_plaintext(ContentImpl(ours["ciphertext"]), plain)
    assert text == b"from tacky", text
    content, plain = await backend.encrypt_plaintext(b"reply from twomemo")
    encrypted = await backend.encrypt_key_material(session, plain)
    await backend.store_session(session)
    write("twomemo-reply", {"key": encrypted.serialize(), "ciphertext": content.ciphertext})


async def main(step):
    backend = Twomemo(FileStorage())
    await {"init": init, "reply": reply}[step](backend)


asyncio.run(main(sys.argv[1]))
