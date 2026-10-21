#!/usr/bin/env python3
"""An independent SMP (OTR version 3) over Python's integers, for the
known-answer vectors in src/otr/smp.rs: prints the SHA-256 of each
message's payload when the n-th random exponent of a side is 2^n mod p,
n counting from 101 (Alice) and 201 (Bob)."""
import hashlib

P = int("FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1"
        "29024E088A67CC74020BBEA63B139B22514A08798E3404DD"
        "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245"
        "E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
        "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3D"
        "C2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F"
        "83655D23DCA3AD961C62F356208552BB9ED529077096966D"
        "670C354E4ABC9804F1746C08CA237327FFFFFFFFFFFFFFFF", 16)
Q = (P - 1) // 2
G = 2


def mpi(n):
    b = n.to_bytes((n.bit_length() + 7) // 8, "big") if n else b""
    return len(b).to_bytes(4, "big") + b


def h(v, a, b=None):
    data = bytes([v]) + mpi(a) + (mpi(b) if b is not None else b"")
    return int.from_bytes(hashlib.sha256(data).digest(), "big")


def secret(init_fp, resp_fp, ssid, user):
    return int.from_bytes(hashlib.sha256(b"\x01" + init_fp + resp_fp + ssid + user).digest(), "big")


def payload(vals):
    return len(vals).to_bytes(4, "big") + b"".join(mpi(v) for v in vals)


def rng(start):
    n = start
    while True:
        n += 1
        yield pow(G, n, P)


def inv(x):
    return pow(x, P - 2, P)


FA, FB, SSID = b"\xaa" * 20, b"\xbb" * 20, bytes(range(1, 9))
ra, rb = rng(100), rng(200)

# Alice, message 1
x = secret(FA, FB, SSID, b"secret")
a2, a3, r2, r3 = next(ra), next(ra), next(ra), next(ra)
g2a, g3a = pow(G, a2, P), pow(G, a3, P)
c2 = h(1, pow(G, r2, P)); d2 = (r2 - a2 * c2) % Q
c3 = h(2, pow(G, r3, P)); d3 = (r3 - a3 * c3) % Q
m1 = payload([g2a, c2, d2, g3a, c3, d3])

# Bob, message 2
y = secret(FA, FB, SSID, b"secret")
b2, b3, r2, r3, r4, r5, r6 = (next(rb) for _ in range(7))
g2b, g3b = pow(G, b2, P), pow(G, b3, P)
c2 = h(3, pow(G, r2, P)); d2 = (r2 - b2 * c2) % Q
c3 = h(4, pow(G, r3, P)); d3 = (r3 - b3 * c3) % Q
g2, g3 = pow(g2a, b2, P), pow(g3a, b3, P)
pb = pow(g3, r4, P); qb = pow(G, r4, P) * pow(g2, y, P) % P
cp = h(5, pow(g3, r5, P), pow(G, r5, P) * pow(g2, r6, P) % P)
d5 = (r5 - r4 * cp) % Q; d6 = (r6 - y * cp) % Q
m2 = payload([g2b, c2, d2, g3b, c3, d3, pb, qb, cp, d5, d6])

# Alice, message 3
g2_, g3_ = pow(g2b, a2, P), pow(g3b, a3, P)
assert (g2_, g3_) == (g2, g3)
r4, r5, r6, r7 = next(ra), next(ra), next(ra), next(ra)
pa = pow(g3, r4, P); qa = pow(G, r4, P) * pow(g2, x, P) % P
cp = h(6, pow(g3, r5, P), pow(G, r5, P) * pow(g2, r6, P) % P)
d5 = (r5 - r4 * cp) % Q; d6 = (r6 - x * cp) % Q
qab = qa * inv(qb) % P
ra_ = pow(qab, a3, P)
cr = h(7, pow(G, r7, P), pow(qab, r7, P)); d7 = (r7 - a3 * cr) % Q
m3 = payload([pa, qa, cp, d5, d6, ra_, cr, d7])

# Bob, message 4
r7 = next(rb)
rb_ = pow(qab, b3, P)
cr = h(8, pow(G, r7, P), pow(qab, r7, P)); d7 = (r7 - b3 * cr) % Q
m4 = payload([rb_, cr, d7])
assert pow(ra_, b3, P) == pa * inv(pb) % P
assert pow(rb_, a3, P) == pa * inv(pb) % P

for m in (m1, m2, m3, m4):
    print(hashlib.sha256(m).hexdigest())
