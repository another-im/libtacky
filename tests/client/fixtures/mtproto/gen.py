#!/usr/bin/env python3
"""Vectors for tacky-crypto's MTProto 2.0 end-to-end primitives, from a
second implementation.

Telegram's secret chats (core.telegram.org/api/end-to-end, /mtproto/
description, /mtproto/security_guidelines) are checked here by code that
shares nothing with tacky-crypto's src/mtproto.rs: hashlib for SHA-1,
SHA-256 and MD5, tgcrypto (pinned below; Pyrogram's C AES, the IGE every
Python Telegram client runs) for AES-256-IGE, Python's own integers for the
Diffie-Hellman arithmetic, and the message key and KDF written out from the
formulas of /api/end-to-end:

    msg_key_large = SHA256(substr(key, 88 + x, 32) + plaintext)
    msg_key       = substr(msg_key_large, 8, 16)
    sha256_a      = SHA256(msg_key + substr(key, x, 36))
    sha256_b      = SHA256(substr(key, 40 + x, 36) + msg_key)
    aes_key       = substr(sha256_a, 0, 8) + substr(sha256_b, 8, 16) + substr(sha256_a, 24, 8)
    aes_iv        = substr(sha256_b, 0, 8) + substr(sha256_a, 8, 16) + substr(sha256_b, 24, 8)

The plaintext is the TL object prepended by its length (4 bytes, little
endian) and followed by 12 to 1024 bytes of padding, a multiple of 16 in
all; the message on the wire is key_fingerprint || msg_key || ciphertext,
and the vectors here are msg_key || ciphertext (the fingerprint is the
key's, see keyfp).

Made with, from the repository root (a throwaway container, nothing on the
host):

    podman run --rm -v $PWD/tests/client/fixtures/mtproto:/w:Z \\
        -v $PWD/tacky-crypto/tests/mtproto:/c:Z \\
        docker.io/library/python:3.11-slim \\
        sh -c 'pip install -q --only-binary=:all: tgcrypto==1.2.5 && python3 /w/gen.py /w /c'

It writes vectors.txt into each directory it is given (the same bytes: the
Tcl suite reads the first, tacky-crypto's own tests the second, so the
crate stays whole on its own). One vector per line, `kind name key=hex ...`
(an integer in decimal where the field says so); every random value comes
from a fixed seed, so a rerun writes the same bytes.

Kinds:
  ige      AES-256-IGE by tgcrypto: key iv(32) plain cipher
  keyfp    key(256) fp: the last 8 bytes of SHA-1(key), a signed
           little-endian int64, in decimal
  filefp   key(32) iv(32) fp: md5(key + iv), bytes 0..4 XOR bytes 4..8,
           a signed little-endian int32, in decimal
  kdf      key x plain msgkey aeskey aesiv
  seal     key x tl pad out (msg_key || ciphertext)
  forged   key x out verdict: a message whose msg_key is right for what it
           holds but whose framing a receiver must refuse (invalid: padding
           under 12 or over 1024, a length past the end) or take (ok, tl:
           padding of exactly 12 or 1024)
  dh       p g a b ga gb key fp: g^a, g^b and (g^b)^a, all 256 bytes
           big-endian, the key's fingerprint as keyfp
  prime    p g verdict: a 2048-bit p the D-H check accepts with g (ok) or
           refuses (notsafe: p prime, (p-1)/2 not; composite: p not prime;
           generator: p safe, g's condition on p not met)
"""
import hashlib
import os
import random
import sys

import tgcrypto

# security_guidelines: "the current value of dh_prime equals (in big-endian
# byte order)", the known good prime, generator 3.
TELEGRAM_P = int(
    "C71CAEB9C6B1C9048E6C522F70F13F73980D40238E3E21C14934D037563D930F"
    "48198A0AA7C14058229493D22530F4DBFA336F6E0AC925139543AED44CCE7C37"
    "20FD51F69458705AC68CD4FE6B6B13ABDC9746512969328454F18FAF8C595F64"
    "2477FE96BB2A941D5BCD1D4AC8CC49880708FA9B378E3C4F3A9060BEE67CF9A4"
    "A4A695811051907E162753B56B0F6B410DBA74D8A84B2A14B3144E0EF1284754"
    "FD17ED950D5965B4B9DD46582DB1178D169C6BC465B0D6FF9CA3928FEF5B9AE4"
    "E418FC15E83EBEA0F87FA9FF5EED70050DED2849F47BF959D956850CE929851F"
    "0D8115F635B105EE2E4E15D04B2454BF6F4FADF034B10403119CD8E3B92FCC5B", 16)

# RFC 3526, section 3: the 2048-bit MODP group, a safe prime that is not
# Telegram's (so the check runs its primality tests on it), generator 2.
MODP_2048 = int(
    "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74"
    "020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437"
    "4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
    "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05"
    "98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB"
    "9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B"
    "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718"
    "3995497CEA956AE515D2261898FA051015728E5A8AACAA68FFFFFFFFFFFFFFFF", 16)

RNG = random.Random(20261025)


def det(n):
    return bytes(RNG.getrandbits(8) for _ in range(n))


def miller_rabin(n, rounds=48):
    if n < 4:
        return n in (2, 3)
    if n % 2 == 0:
        return False
    d, s = n - 1, 0
    while d % 2 == 0:
        d //= 2
        s += 1
    for _ in range(rounds):
        a = RNG.randrange(2, n - 2)
        y = pow(a, d, n)
        if y in (1, n - 1):
            continue
        for _ in range(s - 1):
            y = pow(y, 2, n)
            if y == n - 1:
                break
        else:
            return False
    return True


def be256(n):
    return n.to_bytes(256, "big")


def key_fp(key):
    return int.from_bytes(hashlib.sha1(key).digest()[12:20], "little", signed=True)


def file_fp(key, iv):
    d = hashlib.md5(key + iv).digest()
    return int.from_bytes(bytes(a ^ b for a, b in zip(d[0:4], d[4:8])), "little", signed=True)


def msg_key(key, x, plain):
    return hashlib.sha256(key[88 + x:88 + x + 32] + plain).digest()[8:24]


def kdf(key, x, mk):
    a = hashlib.sha256(mk + key[x:x + 36]).digest()
    b = hashlib.sha256(key[40 + x:40 + x + 36] + mk).digest()
    return a[0:8] + b[8:24] + a[24:32], b[0:8] + a[8:24] + b[24:32]


def seal(key, x, tl, pad):
    plain = len(tl).to_bytes(4, "little") + tl + pad
    assert len(plain) % 16 == 0 and 12 <= len(pad) <= 1024
    mk = msg_key(key, x, plain)
    k, iv = kdf(key, x, mk)
    return mk + tgcrypto.ige256_encrypt(plain, k, iv)


def line(kind, name, **fields):
    out = [kind, name]
    for k, v in fields.items():
        out.append(f"{k}={v.hex() if isinstance(v, bytes) else v}")
    return " ".join(out)


def main(dirs):
    lines = []

    # -- AES-256-IGE, one block, two, and seventeen (a file's piece) --------
    for blocks in (1, 2, 17):
        key, iv, plain = det(32), det(32), det(16 * blocks)
        ct = tgcrypto.ige256_encrypt(plain, key, iv)
        assert tgcrypto.ige256_decrypt(ct, key, iv) == plain
        lines.append(line("ige", f"blocks-{blocks}", key=key, iv=iv, plain=plain, cipher=ct))

    # -- fingerprints -------------------------------------------------------
    for i in range(3):
        key = det(256)
        lines.append(line("keyfp", f"random-{i}", key=key, fp=key_fp(key)))
    lines.append(line("keyfp", "zero", key=bytes(256), fp=key_fp(bytes(256))))
    for i in range(3):
        key, iv = det(32), det(32)
        lines.append(line("filefp", f"random-{i}", key=key, iv=iv, fp=file_fp(key, iv)))

    # -- the message key and the KDF, both sides ----------------------------
    key = det(256)
    for x in (0, 8):
        plain = det(64)
        mk = msg_key(key, x, plain)
        k, iv = kdf(key, x, mk)
        lines.append(line("kdf", f"x{x}", key=key, x=x, plain=plain, msgkey=mk, aeskey=k, aesiv=iv))

    # -- whole messages: the shortest, Android's padding, the longest -------
    for x in (0, 8):
        for name, tl_len, pad_len in (("empty-pad12", 0, 12), ("layer-pad28", 32, 28),
                                       ("text-pad79", 45, 79), ("long-pad1024", 44, 1024)):
            tl, pad = det(tl_len), det(pad_len)
            lines.append(line("seal", f"x{x}-{name}", key=key, x=x, tl=tl, pad=pad, out=seal(key, x, tl, pad)))

    # -- authentic messages with framing a receiver refuses, and the bounds -
    def forge(x, plain):
        mk = msg_key(key, x, plain)
        k, iv = kdf(key, x, mk)
        return mk + tgcrypto.ige256_encrypt(plain, k, iv)

    def frame(length, body):
        return length.to_bytes(4, "little") + det(body)

    for name, x, plain, verdict in (
        ("pad8", 0, frame(4, 12), "invalid"),
        ("pad11", 8, frame(1, 12), "invalid"),
        ("pad1036", 0, frame(0, 1036), "invalid"),
        ("past-end", 8, frame(29, 28), "invalid"),
        ("len-max", 0, frame(0xFFFFFFFF, 28), "invalid"),
        ("pad12", 8, frame(16, 28), "ok"),
        ("pad1024", 0, frame(12, 1036), "ok"),
    ):
        fields = dict(key=key, x=x, out=forge(x, plain), verdict=verdict)
        if verdict == "ok":
            n = int.from_bytes(plain[:4], "little")
            fields["tl"] = plain[4:4 + n]
        lines.append(line("forged", name, **fields))

    # -- Diffie-Hellman over Telegram's prime, g = 3 ------------------------
    assert miller_rabin(TELEGRAM_P) and miller_rabin((TELEGRAM_P - 1) // 2)
    lo, hi = 1 << (2048 - 64), TELEGRAM_P - (1 << (2048 - 64))
    a, b = int.from_bytes(det(256), "big"), int.from_bytes(det(256), "big")
    ga, gb = pow(3, a, TELEGRAM_P), pow(3, b, TELEGRAM_P)
    assert lo <= ga <= hi and lo <= gb <= hi
    key = pow(gb, a, TELEGRAM_P)
    assert key == pow(ga, b, TELEGRAM_P)
    lines.append(line("dh", "telegram-g3", p=be256(TELEGRAM_P), g=3, a=be256(a), b=be256(b),
                      ga=be256(ga), gb=be256(gb), key=be256(key), fp=key_fp(be256(key))))

    # -- primes the check accepts and refuses -------------------------------
    assert miller_rabin(MODP_2048) and miller_rabin((MODP_2048 - 1) // 2)
    assert MODP_2048 % 8 == 7
    lines.append(line("prime", "modp2048-g2", p=be256(MODP_2048), g=2, verdict="ok"))
    lines.append(line("prime", "telegram-g3", p=be256(TELEGRAM_P), g=3, verdict="ok"))
    # Telegram's p is 3 mod 8, so 2 is no quadratic residue mod p.
    assert TELEGRAM_P % 8 == 3
    lines.append(line("prime", "telegram-g2", p=be256(TELEGRAM_P), g=2, verdict="generator"))
    # A prime p = 7 mod 8 (so g = 2's condition holds) whose (p-1)/2 is not
    # prime, and a composite of the same shape.
    while True:
        p = RNG.getrandbits(2048) | (1 << 2047) | 7
        if miller_rabin(p, 8) and miller_rabin(p) and not miller_rabin((p - 1) // 2):
            break
    lines.append(line("prime", "notsafe-g2", p=be256(p), g=2, verdict="notsafe"))
    while True:
        p = RNG.getrandbits(2048) | (1 << 2047) | 7
        if not miller_rabin(p):
            break
    lines.append(line("prime", "composite-g2", p=be256(p), g=2, verdict="composite"))

    text = "".join(f"{l}\n" for l in lines)
    for d in dirs:
        with open(os.path.join(d, "vectors.txt"), "w") as f:
            f.write(text)


if __name__ == "__main__":
    main(sys.argv[1:] or [os.path.dirname(os.path.abspath(__file__))])
