#!/usr/bin/env python3
"""relay-keys.txt: one person's OpenPGP key in the states test_chatmail_relays.tcl
needs, which no binding here can make: a direct key signature with chatmail
core's notation relays@chatmail.at (src/key.rs secret_key_to_public_key, core
5b0a5909). Fixed seeds, fixed times: the same file each time. The keys are for
tests and nobody's.

    python3 gen-relay-keys.py > relay-keys.txt      (needs `cryptography`)

One `name base64` a line. dora is one key (dora@one.example); its certificates:
  secret  its transferable secret key, no direct signature
  plain   no direct signature
  one     listing dora@one.example alone, 2026-12-01
  two     listing dora@one.example and dora@two.example, 2026-12-10
  many    seven addresses, one twice, one no address, 2026-12-12
  none    a direct signature with no list, 2026-12-14
  revoked `two`'s list dated 2026-12-20 in a key its holder revoked
  forged  a list dated 2026-12-20 whose signature does not verify
  subless `two` dated 2026-12-11 without its encryption subkey
other is another key naming dora@two.example in a list of its own.
"""
import base64
import hashlib
import struct

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

MADE = 1764547200           # 2025-12-01
DAY = 86400
DEC1 = 1796083200           # 2026-12-01
ED_OID = bytes.fromhex("092b06010401da470f01")
CV_OID = bytes.fromhex("0a2b060104019755010501")


def mpi(b):
    b = b.lstrip(b"\0")
    return struct.pack(">H", (len(b) - 1) * 8 + b[0].bit_length() if b else 0) + b


def packet(tag, body):
    n = len(body)
    head = bytes([n]) if n < 192 else bytes([((n - 192) >> 8) + 192, (n - 192) & 255])
    return bytes([0xC0 | tag]) + head + body


def sub(typ, data):
    n = len(data) + 1
    head = bytes([n]) if n < 192 else bytes([((n - 192) >> 8) + 192, (n - 192) & 255])
    return head + bytes([typ]) + data


def checksum(b):
    return struct.pack(">H", sum(b) & 0xFFFF)


class Person:
    def __init__(self, seed, uid):
        self.key = Ed25519PrivateKey.from_private_bytes(hashlib.sha256(seed + b"/sign").digest())
        raw = bytearray(hashlib.sha256(seed + b"/encrypt").digest())
        raw[0] &= 248
        raw[31] = raw[31] & 127 | 64
        self.sub = X25519PrivateKey.from_private_bytes(bytes(raw))
        public = self.key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
        self.body = b"\x04" + struct.pack(">I", MADE) + b"\x16" + ED_OID + mpi(b"\x40" + public)
        subpub = self.sub.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
        # ECDH's KDF: SHA-256, AES-128.
        self.subbody = b"\x04" + struct.pack(">I", MADE) + b"\x12" + CV_OID + mpi(b"\x40" + subpub) + b"\x03\x01\x08\x07"
        self.seed = hashlib.sha256(seed + b"/sign").digest()
        self.scalar = bytes(raw)[::-1]
        self.fpr = hashlib.sha1(self.framed(self.body)).digest()
        self.uid = uid.encode()

    @staticmethod
    def framed(body):
        return b"\x99" + struct.pack(">H", len(body)) + body

    def signature(self, typ, at, more, subject):
        hashed = sub(2, struct.pack(">I", at)) + more + sub(33, b"\x04" + self.fpr)
        head = bytes([4, typ, 22, 8]) + struct.pack(">H", len(hashed)) + hashed
        digest = hashlib.sha256(self.framed(self.body) + subject + head + b"\x04\xff" + struct.pack(">I", len(head))).digest()
        sig = self.key.sign(digest)
        unhashed = sub(16, self.fpr[-8:])
        return packet(2, head + struct.pack(">H", len(unhashed)) + unhashed + digest[:2] + mpi(sig[:32]) + mpi(sig[32:]))

    # Features: both SEIPD versions. The key certifies and signs.
    COMMON = sub(27, b"\x03") + sub(30, b"\x09") + sub(11, b"\x09\x07") + sub(21, b"\x08\x0a")

    def direct(self, at, relays):
        more = self.COMMON
        if relays is not None:
            name, value = b"relays@chatmail.at", relays.encode()
            more += sub(20, b"\x80\0\0\0" + struct.pack(">HH", len(name), len(value)) + name + value)
        return self.signature(0x1F, at, more, b"")

    def rest(self, secret=False):
        uid = packet(13, self.uid) + self.signature(
            0x13, MADE, self.COMMON, b"\xb4" + struct.pack(">I", len(self.uid)) + self.uid)
        body = self.subbody
        if secret:
            m = mpi(self.scalar)
            body = body + b"\0" + m + checksum(m)
        return uid, packet(7 if secret else 14, body) + self.signature(
            0x18, MADE, sub(27, b"\x0c"), self.framed(self.subbody))

    def public(self, *direct, subkey=True, revocation=b""):
        uid, key = self.rest()
        return packet(6, self.body) + revocation + b"".join(direct) + uid + (key if subkey else b"")

    def secret(self):
        uid, key = self.rest(True)
        m = mpi(self.seed)
        return packet(5, self.body + b"\0" + m + checksum(m)) + uid + key


def main():
    dora = Person(b"libtacky test dora", "<dora@one.example>")
    other = Person(b"libtacky test other", "<other@else.example>")
    two = "dora@one.example,dora@two.example"
    late = DEC1 + 19 * DAY
    good = dora.direct(late, "mallory@evil.example")
    forged = good[:-1] + bytes([good[-1] ^ 1])
    many = "dora@one.example,not an address,dora@two.example,Dora@Two.example," \
        "a@r.example,b@r.example,c@r.example,d@r.example"
    keys = {
        "secret": dora.secret(),
        "plain": dora.public(),
        "one": dora.public(dora.direct(DEC1, "dora@one.example")),
        "two": dora.public(dora.direct(DEC1 + 9 * DAY, two)),
        "many": dora.public(dora.direct(DEC1 + 11 * DAY, many)),
        "none": dora.public(dora.direct(DEC1 + 13 * DAY, None)),
        "revoked": dora.public(dora.direct(late, two),
                               revocation=dora.signature(0x20, late, sub(29, b"\0"), b"")),
        "forged": dora.public(forged),
        "subless": dora.public(dora.direct(DEC1 + 10 * DAY, two), subkey=False),
        "other-secret": other.secret(),
        "other": other.public(other.direct(late, "other@else.example,dora@two.example")),
    }
    for name, key in keys.items():
        print(name, base64.b64encode(key).decode())


main()
