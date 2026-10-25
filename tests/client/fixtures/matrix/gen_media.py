#!/usr/bin/env python3
"""A vector for Matrix's encrypted attachments (spec.matrix.org v1.19,
"End-to-End Encryption", "Sending encrypted attachments"), from a second
implementation: Python's `cryptography` (OpenSSL's AES-256-CTR) and
hashlib's SHA-256, sharing no code with tacky-crypto.

Made with cryptography 50.0.1 (checked below: another version is refused,
so a rerun is the same implementation), from the repository root:

    python3 tests/client/fixtures/matrix/gen_media.py tests/client/fixtures/matrix

Nothing in it is random: the key, the IV's first 8 bytes and the 1000-byte
plaintext are SHA-256 counter streams over fixed seeds, so a rerun writes
the same media.txt. One `name=value` per line; hex fields are bytes in hex,
`file` is the EncryptedFile as matrix-js-sdk's encryptAttachment writes it
(JSON.stringify of {v, key {alg, key_ops, kty, k, ext}, iv, hashes}, k
base64url and unpadded, iv and the hash standard base64 unpadded) with the
url the client sets after its upload.
"""
import base64
import hashlib
import json
import os
import sys

import cryptography
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

PINNED = "50.0.1"
if cryptography.__version__ != PINNED:
    sys.exit(f"cryptography {PINNED} wanted, {cryptography.__version__} found")


def stream(seed, n):
    out = b""
    i = 0
    while len(out) < n:
        out += hashlib.sha256(seed + i.to_bytes(4, "big")).digest()
        i += 1
    return out[:n]


def b64(b):
    return base64.b64encode(b).decode().rstrip("=")


def b64url(b):
    return base64.urlsafe_b64encode(b).decode().rstrip("=")


key = stream(b"tacky media key", 32)
iv = stream(b"tacky media iv", 8) + bytes(8)
plain = stream(b"tacky media plaintext", 1000)
enc = Cipher(algorithms.AES(key), modes.CTR(iv)).encryptor()
ct = enc.update(plain) + enc.finalize()
sha = hashlib.sha256(ct).digest()
mxc = "mxc://example.org/FHyPlCeYUSFFxlgbQYZmoEoe"
file = {
    "v": "v2",
    "key": {"alg": "A256CTR", "key_ops": ["encrypt", "decrypt"], "kty": "oct",
            "k": b64url(key), "ext": True},
    "iv": b64(iv),
    "hashes": {"sha256": b64(sha)},
    "url": mxc,
}
lines = [
    f"key={key.hex()}",
    f"iv={iv.hex()}",
    f"plaintext={plain.hex()}",
    f"ciphertext={ct.hex()}",
    f"sha256={b64(sha)}",
    f"mxc={mxc}",
    "file=" + json.dumps(file, separators=(",", ":")),
]
with open(os.path.join(sys.argv[1], "media.txt"), "w") as f:
    f.write("\n".join(lines) + "\n")
