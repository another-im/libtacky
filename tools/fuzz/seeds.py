#!/usr/bin/env python3
"""Write the checked-in seed corpora of fuzz.mk's targets.

    python3 tools/fuzz/seeds.py            (from the checkout root, in the container)

Each target's corpus is <home>/fuzz/corpus/<target>/, its home the crate or
library the target is in (fuzz.mk's fuzz-home). The seeds come from the
test fixtures where there are some (tacky-omemo/tests/fixtures: the OMEMO
0.3 and OMEMO 2 stores, sessions and messages; tacky-olm/tests/fixtures:
libolm's Olm and Megolm messages, keys and signatures, and the pickles;
tacky-livekit/tests/vectors: LiveKit's own encrypted frames) and are written out here
where there are none (streams, SDP, RTP, frames), each in the input format
its target's harness documents. keyring_file's seeds are the library's
own files, written by the ignored `seeds` test of tacky-keyring/fuzz
(fuzz.mk's fuzz-seeds). rtcmv_rtp's corpus is rtc-mv's own generator's
(test_rtp_fuzz --emit-corpus). Rerunning this rewrites the same files.
"""

import os
import struct
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))


def corpus(home, target):
    d = os.path.join(ROOT, home, "fuzz", "corpus", target)
    os.makedirs(d, exist_ok=True)
    return d


def put(home, target, name, data):
    if isinstance(data, str):
        data = data.encode()
    with open(os.path.join(corpus(home, target), name), "wb") as f:
        f.write(data)


def fixture(name):
    with open(os.path.join(ROOT, "tacky-omemo", "tests", "fixtures", name), "rb") as f:
        return f.read()


def hexfield(name, key):
    for line in fixture(name).decode().splitlines():
        k, _, v = line.partition(" ")
        if k == key:
            return bytes.fromhex(v)
    raise KeyError(f"{name}: {key}")


# ---- protobuf, just enough to take a message apart -------------------------

def varint(b, i):
    v = s = 0
    while True:
        c = b[i]
        i += 1
        v |= (c & 0x7F) << s
        s += 7
        if c < 0x80:
            return v, i


def fields(b):
    out, i = [], 0
    while i < len(b):
        tag, i = varint(b, i)
        if tag & 7 == 0:
            v, i = varint(b, i)
        else:
            n, i = varint(b, i)
            v, i = b[i:i + n], i + n
        out.append((tag >> 3, v))
    return out


def omemo():
    first, held = fixture("v1-first.prekey"), fixture("v1-held.prekey")
    kex = hexfield("twomemo/twomemo-to-ours.txt", "kex")
    reply = hexfield("twomemo/twomemo-reply.txt", "key")
    ours_kex = hexfield("twomemo/ours-to-twomemo.txt", "kex")
    stores = {
        "v1-alice": fixture("v1-alice.store"),
        "v1-bob": fixture("v1-bob.store"),
        "v2-ours": hexfield("twomemo/ours.store.txt", "store"),
    }
    sessions = {
        "v1-alice": fixture("v1-alice.session"),
        "v1-bob": fixture("v1-bob.session"),
        "v2-ours": hexfield("twomemo/ours-to-twomemo.txt", "session"),
    }
    # The ratchet messages inside the key exchanges: OMEMO 0.3's field 4
    # after the version byte, OMEMO 2's field 5.
    inner_v1 = dict(fields(first[1:]))[4]
    inner_v2 = dict(fields(kex))[5]

    for name, b in [("v1-first", first[1:]), ("v2-kex", kex), ("v2-reply", reply)] + \
            [(f"store-{k}", v) for k, v in stores.items()] + [(f"session-{k}", v) for k, v in sessions.items()]:
        put("tacky-omemo", "omemo_protobuf", name, b)

    # omemo_wire: [selector: bit 0 the profile, (>> 1) % 3 the kind] bytes.
    wire = [
        ("v1-message", 0, inner_v1), ("v2-message", 1, inner_v2), ("v2-reply", 1, reply),
        ("v1-prekey-first", 2, first), ("v1-prekey-held", 2, held),
        ("v2-kex", 3, kex), ("v2-ours-kex", 3, ours_kex),
        ("v1-key", 4, b"\x05" + bytes(range(32))), ("v2-key", 5, bytes(range(32))),
    ]
    for name, sel, b in wire:
        put("tacky-omemo", "omemo_wire", name, bytes([sel]) + b)

    for k, v in stores.items():
        put("tacky-omemo", "omemo_store", k, v)
    for k, v in sessions.items():
        put("tacky-omemo", "omemo_session_record", k, v)

    # omemo_decrypt: [selector: bit 0 the profile, bit 1 a pre-key message,
    # bit 2 a new session] bytes. Bob's store and session are OMEMO 0.3's,
    # ours OMEMO 2's.
    dec = [
        ("v1-message", 0, inner_v1), ("v1-prekey-first", 2, first), ("v1-prekey-held", 2, held),
        ("v1-accept-first", 4, first), ("v1-accept-held", 4, held),
        ("v2-reply", 1, reply), ("v2-kex-as-prekey", 3, kex), ("v2-accept-kex", 5, kex),
    ]
    for name, sel, b in dec:
        put("tacky-omemo", "omemo_decrypt", name, bytes([sel]) + b)


# ---- tacky-core -------------------------------------------------------------

STREAM = (
    "<?xml version='1.0'?>"
    "<stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'"
    " from='example.test' id='s1' version='1.0' xml:lang='en'>"
    "<stream:features><starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'><required/></starttls>"
    "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><mechanism>SCRAM-SHA-1</mechanism></mechanisms>"
    "</stream:features>"
    "<message from='a@example.test/r' to='b@example.test' type='chat' id='m1'>"
    "<body>hi &amp; &#x263A; <![CDATA[<raw>]]></body>"
    "<x xmlns:p='urn:p' p:a='1'><p:y/></x></message>"
    "<iq type='result' id='i1'><query xmlns='jabber:iq:roster'><item jid='c@example.test' name='C'/></query></iq>"
    "<presence/>"
    "</stream:stream>"
)
COMPONENT = (
    "<stream:stream xmlns='jabber:component:accept' xmlns:stream='http://etherx.jabber.org/streams'"
    " from='comp.example.test' id='c1'><handshake/>"
    "<message to='x@comp.example.test' from='a@example.test'><body>t</body></message>"
)
FRAMED = (
    "<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' to='example.test' version='1.0'/>"
    "<stream:features xmlns:stream='http://etherx.jabber.org/streams'/>"
    "<message xmlns='jabber:client' to='a@b'><body>x</body></message>"
    "<close xmlns='urn:ietf:params:xml:ns:xmpp-framing' see-other-uri='wss://other.test/ws'/>"
)


def reader(flags, text, points=()):
    head = bytes([flags, len(points)]) + b"".join(struct.pack("<H", p) for p in points)
    return head + text.encode()


def core():
    put("tacky-core", "core_xml_reader", "stream-whole", reader(0, STREAM))
    put("tacky-core", "core_xml_reader", "stream-split", reader(0, STREAM, (1, 30, 31, 200, 201, 202, 400)))
    put("tacky-core", "core_xml_reader", "component", reader(0, COMPONENT, (17, 90)))
    put("tacky-core", "core_xml_reader", "framed", reader(1, FRAMED, (88, 158, 225)))
    put("tacky-core", "core_xml_reader", "dup-attr", reader(0, STREAM[:200] + "<message to='a' to='b'/>"))
    # core_xml_stream: the live stream's reader, whose over-cap stanzas are
    # skipped to a stub: too deep (framed too) and too many attributes, each
    # with a stanza behind it (an element bomb is 264 KiB: not a seed).
    head = STREAM[:STREAM.index("<stream:features>")]
    after = "<message id='after'><body>ok</body></message>"
    put("tacky-core", "core_xml_stream", "deep", reader(0, head + "<message id='d'>" + "<a>" * 102 + "</a>" * 102 + "</message>" + after, (60, 300)))
    put("tacky-core", "core_xml_stream", "attributes", reader(0, head + "<message id='x' " + " ".join(f"a{i}='v'" for i in range(300)) + "/>" + after))
    put("tacky-core", "core_xml_stream", "framed-deep", reader(1, "<message xmlns='jabber:client' id='d'>" + "<a>" * 102 + "</a>" * 102 + "</message>"))
    for i, el in enumerate([
        "<message xmlns='jabber:client' to='a@b' type='chat'><body>hi</body></message>",
        "<iq xmlns='jabber:client' type='set' id='1'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><resource>r</resource></bind></iq>",
        "<a xmlns='urn:x' xmlns:p='urn:p' p:x='1' xml:lang='en'><p:b>t&lt;</p:b>tail<c/></a>",
        "<x xmlns='jabber:x:data' type='form'><field var='v'><value>1</value></field></x>",
    ]):
        put("tacky-core", "core_xml_element", f"el{i}", el)
    xrd = ("<?xml version='1.0' encoding='utf-8'?><XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'>"
           "<Link rel='urn:xmpp:alt-connections:xbosh' href='https://example.test/http-bind'/>"
           "<Link rel='urn:xmpp:alt-connections:websocket' href='wss://example.test/xmpp-websocket'/></XRD>")
    put("tacky-core", "core_hostmeta", "length",
        f"HTTP/1.1 200 OK\r\nContent-Type: application/xrd+xml\r\nContent-Length: {len(xrd)}\r\n\r\n{xrd}")
    put("tacky-core", "core_hostmeta", "chunked",
        f"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n{len(xrd[:40]):x}\r\n{xrd[:40]}\r\n"
        f"{len(xrd[40:]):x};ext=1\r\n{xrd[40:]}\r\n0\r\n\r\n")
    put("tacky-core", "core_hostmeta", "close-delimited", f"HTTP/1.0 200 OK\r\n\r\n{xrd}")
    put("tacky-core", "core_hostmeta", "redirect", "HTTP/1.1 301 Moved\r\nLocation: https://x/\r\n\r\n")

    def rec(pri, w, port, which, target):
        t = target.encode()
        return struct.pack("<HHHBB", pri, w, port, which, len(t)) + t
    put("tacky-core", "core_srv", "two-names",
        b"\x2a" + rec(10, 60, 5222, 1, "a.example.") + rec(10, 0, 5222, 1, "b.example.")
        + rec(5, 20, 5223, 0, "c.example.") + rec(20, 65535, 5222, 1, "d.example."))
    put("tacky-core", "core_srv", "no-service", b"\x01" + rec(0, 0, 0, 1, "."))

    # core_ws: [flags] [n] [n x u16 split points] and a server's frames
    # (unmasked, as a server sends them); flags bit 1 sends first, bit 2
    # closes first.
    def frame(op, payload, fin=True):
        n = len(payload)
        head = bytes([(0x80 if fin else 0) | op])
        if n < 126:
            head += bytes([n])
        elif n < 65536:
            head += bytes([126]) + struct.pack(">H", n)
        else:
            head += bytes([127]) + struct.pack(">Q", n)
        return head + payload
    put("tacky-core", "core_ws", "text", bytes([0, 0]) + frame(1, b"hello"))
    put("tacky-core", "core_ws", "binary-split", bytes([1, 2]) + struct.pack("<HH", 3, 9) + frame(2, bytes(range(8))))
    put("tacky-core", "core_ws", "fragments", bytes([0, 0]) + frame(1, b"he", fin=False) + frame(0, b"llo"))
    put("tacky-core", "core_ws", "ping-pong", bytes([2, 0]) + frame(9, b"p") + frame(10, b"q"))
    put("tacky-core", "core_ws", "close", bytes([0, 0]) + frame(8, struct.pack(">H", 4000) + b"bye"))
    put("tacky-core", "core_ws", "close-ours", bytes([4, 0]) + frame(8, struct.pack(">H", 1000)))
    put("tacky-core", "core_ws", "too-big", bytes([0, 0, 0x82, 127]) + struct.pack(">Q", (1 << 20) + 1))
    put("tacky-core", "core_ws", "bad-utf8", bytes([0, 0]) + frame(1, b"\xff\xfe"))
    put("tacky-core", "core_ws", "masked", bytes([0, 0, 0x81, 0x82, 1, 2, 3, 4, 0x69, 0x6b]))


# ---- tacky-keyring, tacky-crypto, tacky-otr, tacky-mtproto -------------------

def keyring_crypto():
    key, nonce, aad = bytes(range(32)), bytes(range(24)), b"slot"
    put("tacky-keyring", "keyring_envelope", "short", key + nonce + bytes([len(aad)]) + aad + bytes(16))
    put("tacky-keyring", "keyring_envelope", "long", key + nonce + b"\x00" + bytes(range(256)))

    # crypto_ffi: [op] [key len] [nonce len] [aad len] [cap: u16] key nonce aad data.
    def op(o, mode, k, n, a, cap, data):
        return bytes([o | (mode << 3), len(k), len(n), len(a)]) + struct.pack("<H", cap) + k + n + a + data
    k16, k32 = bytes(16), bytes(range(32))
    put("tacky-crypto", "crypto_ffi", "cbc-decrypt", op(0, 1, k32, bytes(16), b"", 64, bytes(32)))
    put("tacky-crypto", "crypto_ffi", "cbc-nopad", op(0, 2, k16, bytes(16), b"", 64, bytes(48)))
    put("tacky-crypto", "crypto_ffi", "ctr", op(0, 3, k32, bytes(16), b"", 64, bytes(33)))
    put("tacky-crypto", "crypto_ffi", "gcm-open-12", op(2, 0, k32, bytes(12), b"aad", 64, bytes(40)))
    put("tacky-crypto", "crypto_ffi", "gcm-open-16", op(2, 0, k16, bytes(16), b"", 4, bytes(20)))
    put("tacky-crypto", "crypto_ffi", "gcm-seal", op(3, 0, k32, bytes(12), b"", 128, b"plain"))
    put("tacky-crypto", "crypto_ffi", "ed-to-x", op(4, 0, b"", b"", b"", 0, bytes(range(32))))
    put("tacky-crypto", "crypto_ffi", "x25519", op(5, 0, k32, b"", b"", 0, b"\x09" + bytes(31)))

    # otr (tacky-otr): [op] data -- a D-H key, a PUBKEY and signature, an AKE MAC,
    # SMP messages 1 to 4 (shaped right, their proofs wrong).
    p = int("FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD"
            "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
            "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F"
            "83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA237327FFFFFFFFFFFFFFFF", 16)

    def mpi(n):
        b = n.to_bytes((n.bit_length() + 7) // 8, "big") if n else b""
        return struct.pack(">I", len(b)) + b

    gx = pow(2, 0x1234567890ABCDEF, p)
    put("tacky-otr", "otr", "dh-key", b"\x00" + mpi(gx))
    pubkey = b"\x00\x00" + mpi(gx) + mpi((1 << 159) + 7) + mpi(2) + mpi(gx - 5)
    put("tacky-otr", "otr", "dsa-verify", b"\x01" + struct.pack(">H", len(pubkey)) + pubkey + bytes(32) + bytes(range(40)))
    put("tacky-otr", "otr", "ake-mac", b"\x02\x02" + bytes(20) + b"data")
    put("tacky-otr", "otr", "open-commit", b"\x07" + bytes(range(16)) + bytes(32) + mpi(gx))
    for step, count in ((3, 6), (4, 11), (5, 8), (6, 3)):
        put("tacky-otr", "otr", f"smp-{step - 2}", bytes([step]) + struct.pack(">I", count) + b"".join(mpi(gx + i) for i in range(count)))

    # mtproto (tacky-mtproto): [op] data -- messages under the vectors' key
    # (tacky-mtproto/tests/mtproto/vectors.txt, gen.py's: genuine ones and
    # forged framing), the D-H checks over Telegram's prime and RFC 3526's,
    # and IGE fed in pieces.
    vectors = {}
    with open(os.path.join(ROOT, "tacky-mtproto", "tests", "mtproto", "vectors.txt")) as f:
        for line in f:
            kind, name, *fields = line.split()
            vectors[(kind, name)] = {k: (v if k in ("fp", "g", "x", "verdict") else bytes.fromhex(v))
                                     for k, v in (w.split("=", 1) for w in fields)}
    for kind, name in (("seal", "x0-text-pad79"), ("seal", "x8-layer-pad28"), ("seal", "x0-long-pad1024"),
                       ("forged", "pad11"), ("forged", "past-end"), ("forged", "pad1024")):
        v = vectors[(kind, name)]
        op = b"\x00" if v["x"] == "0" else b"\x01"
        put("tacky-mtproto", "mtproto", f"open-{kind}-{name}", op + v["out"])
    dh = vectors[("dh", "telegram-g3")]
    put("tacky-mtproto", "mtproto", "dh-telegram", b"\x02\x03" + dh["p"] + dh["ga"])
    put("tacky-mtproto", "mtproto", "dh-bad-peer", b"\x02\x03" + dh["p"] + b"\x01")
    modp = vectors[("prime", "modp2048-g2")]["p"]
    put("tacky-mtproto", "mtproto", "dh-modp", b"\x02\x02" + modp + (1 << 1984).to_bytes(256, "big"))
    put("tacky-mtproto", "mtproto", "dh-notsafe", b"\x02\x02" + vectors[("prime", "notsafe-g2")]["p"])
    put("tacky-mtproto", "mtproto", "ige-pieces", b"\x03\x03\x10\x05\x20" + bytes(range(80)))

    # openpgp (tacky-openpgp): [op] data -- a key, a message to another key and
    # a passphrase message, other implementations' (tests/openpgp), and armor
    for op, name, path in ((0, "key", "bob.pub.asc"), (0, "secret", "rfc9580-v4-legacy.tsk.asc"),
                           (1, "message", "rfc9580-v4-legacy.seipdv2.msg"), (2, "password", "sym-password.msg"),
                           (3, "armor", "alice-autocrypt.pub.asc")):
        with open(os.path.join(ROOT, "tacky-openpgp", "tests", "openpgp", path), "rb") as f:
            put("tacky-openpgp", "openpgp", name, bytes([op]) + f.read())


# ---- tacky-media --------------------------------------------------------------

SDP_OFFER = (
    "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n"
    "a=group:BUNDLE 0 1 2\r\na=extmap-allow-mixed\r\n"
    "m=audio 9 UDP/TLS/RTP/SAVPF 111 63 9 0 8 13 110 126\r\nc=IN IP4 0.0.0.0\r\n"
    "a=mid:0\r\na=sendrecv\r\n"
    "a=extmap:1 urn:ietf:params:rtp-hdrext:ssrc-audio-level\r\n"
    "a=rtpmap:111 opus/48000/2\r\na=rtcp-fb:111 transport-cc\r\n"
    "a=fmtp:111 minptime=10;useinbandfec=1;sprop-stereo=1;maxaveragebitrate=64000;maxplaybackrate=24000;usedtx=1;cbr=0\r\n"
    "a=rtpmap:63 red/48000/2\r\na=fmtp:63 111/111\r\na=rtpmap:13 CN/8000\r\n"
    "a=rtpmap:110 telephone-event/48000\r\n"
    "m=video 9 UDP/TLS/RTP/SAVPF 96 97 98\r\nc=IN IP4 0.0.0.0\r\n"
    "a=mid:1 \r\na=recvonly\r\n"
    "a=rtpmap:96 VP8/90000\r\na=rtcp-fb:96 goog-remb\r\na=rtcp-fb:96 nack pli\r\n"
    "a=rtpmap:97 rtx/90000\r\na=fmtp:97 apt=96\r\na=rtpmap:98 VP9/90000\r\n"
    "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=mid:2\r\na=sctp-port:5000\r\n"
)
SDP_JINGLE = (
    "v=0\no=- 0 0 IN IP4 0.0.0.0\ns=-\nt=0 0\nm=audio 1 RTP/SAVPF 111\na=mid:audio\n"
    "a=rtpmap:111 OPUS/48000/2\na=fmtp:111 stereo=1;sprop-stereo=0\n"
)


def rtp(pt, seq, ts, payload, cc=0, ext=None, pad=0):
    b0 = 0x80 | (0x20 if pad else 0) | (0x10 if ext is not None else 0) | cc
    h = bytes([b0, pt & 0x7F]) + struct.pack(">HII", seq, ts, 0x1234) + bytes(4 * cc)
    if ext is not None:
        h += struct.pack(">HH", 0xBEDE, len(ext) // 4) + ext
    p = bytes(pad - 1) + bytes([pad]) if pad else b""
    return h + payload + p


def media():
    put("tacky-media", "rtcma_sdp", "offer", bytes([111]) + SDP_OFFER.encode())
    put("tacky-media", "rtcma_sdp", "jingle", bytes([111]) + SDP_JINGLE.encode())
    put("tacky-media", "tacky_media_sdp", "offer", SDP_OFFER)
    put("tacky-media", "tacky_media_sdp", "jingle", SDP_JINGLE)

    # rtcma_recv: [setup: bit 0 stereo, bits 1-7 pt - 96] then records:
    # an odd op is a packet ([len: u16 BE] [bytes]), an even one pulls
    # (bits 1-3: how many). The PT 111 is 96 + 15, so setup (15 << 1).
    def packet(b):
        return b"\x01" + struct.pack(">H", len(b)) + b
    toc_20ms = 0xF8   # CELT fullband, 20 ms, one frame
    toc_60ms = 0x1B   # SILK NB, 60 ms, one frame
    frame = bytes([toc_20ms]) + bytes(range(1, 60))
    seq = [packet(rtp(111, 100 + i, 960 * i, frame)) + (b"\x00" if i % 2 else b"") for i in range(8)]
    put("tacky-media", "rtcma_recv", "steady", bytes([15 << 1]) + b"".join(seq) + b"\x0e\x0e")
    reorder = [packet(rtp(111, s, 960 * s, frame)) for s in (1, 0, 3, 2, 6, 5)]
    put("tacky-media", "rtcma_recv", "reorder-gap", bytes([15 << 1 | 1]) + b"".join(reorder) + b"\x0e" * 4)
    mixed = [packet(rtp(13, 1, 0, b"\x00")), packet(rtp(111, 2, 960, bytes([toc_60ms, 0, 0, 0]),
             cc=2, ext=bytes(8), pad=4)), packet(b"\x80"), b"\x0e"]
    put("tacky-media", "rtcma_recv", "mixed", bytes([15 << 1]) + b"".join(mixed))

    # rtcmv_frame_reader: [n] [n x u16 split points] the stream.
    def frame_bytes(w, h, key, pts, extra=0):
        plen = w * h + 2 * ((w + 1) // 2) * ((h + 1) // 2)
        hdr = struct.pack("<IHHIIIIIIq", 0x31465654, 1, 40 + extra, 0x30323449, key, w, h, plen, 0, pts)
        return hdr + bytes(extra) + bytes((i * 7) & 0xFF for i in range(plen))
    two = frame_bytes(4, 3, 1, 1000) + frame_bytes(2, 2, 0, 2000, extra=8)
    put("tacky-media", "rtcmv_frame_reader", "two-frames", b"\x00" + two)
    put("tacky-media", "rtcmv_frame_reader", "two-frames-split",
        b"\x03" + struct.pack("<HHH", 5, 40, 70) + two)
    put("tacky-media", "rtcmv_frame_reader", "odd-size", b"\x01" + struct.pack("<H", 20) + frame_bytes(3, 5, 1, 7))


# ---- tacky-olm: [selector] then the input (tacky-olm/fuzz/src/lib.rs) -------

def olm_vectors():
    out = {}
    with open(os.path.join(ROOT, "tacky-olm", "tests", "fixtures", "vectors.txt")) as f:
        for line in f:
            kind, name, *fields = line.split()
            out[(kind, name)] = dict(x.split("=", 1) for x in fields)
    return out


def olm():
    v = olm_vectors()
    with open(os.path.join(ROOT, "tacky-olm", "tests", "fixtures", "pickles.txt")) as f:
        pickles = dict(line.split() for line in f)
    t = "olm"
    for i in range(3):
        put("tacky-olm", t, f"megolm-m{i}", b"\x00" + v[("megolm", f"m{i}")]["ciphertext"].encode())
    put("tacky-olm", t, "prekey-a1", b"\x01" + v[("olm", "a1")]["body"].encode())
    put("tacky-olm", t, "prekey-c1", b"\x01" + v[("olm", "c1")]["body"].encode())
    put("tacky-olm", t, "normal-b1", b"\x02" + v[("olm", "b1")]["body"].encode())
    put("tacky-olm", t, "normal-a4", b"\x02" + v[("olm", "a4")]["body"].encode())
    selector = {"account": 3, "session": 4, "megolm": 5}
    for name, hexed in sorted(pickles.items()):
        put("tacky-olm", t, f"pickle-{name}", bytes([selector[name.split("_")[0]]]) + bytes.fromhex(hexed))
    put("tacky-olm", t, "sas-key", b"\x07" + v[("sas", "keys")]["a"].encode())
    put("tacky-olm", t, "sas-key-zero", b"\x07" + b"A" * 43)
    put("tacky-olm", t, "megolm-export3", b"\x08" + v[("megolm", "export3")]["key"].encode())
    put("tacky-olm", t, "megolm-key0", b"\x08" + v[("megolm", "key0")]["key"].encode())
    signed = v[("signed", "device_keys")]
    put("tacky-olm", t, "verify-device-keys", b"\x09" + signed["key"].encode() + b"\x00"
        + bytes.fromhex(signed["json"]) + b"\x00" + signed["signature"].encode())


# ---- tacky-livekit (tacky-livekit/fuzz/src/lib.rs) ----------------------

def pb_varint(v):
    out = b""
    while v >= 0x80:
        out += bytes([(v & 0x7F) | 0x80])
        v >>= 7
    return out + bytes([v])


def pb_len(field, data):
    if isinstance(data, str):
        data = data.encode()
    return pb_varint(field << 3 | 2) + pb_varint(len(data)) + data


def pb_int(field, v):
    return pb_varint(field << 3) + pb_varint(v)


def livekit():
    """livekit_signal: one SignalResponse a LiveKit server sends, as livekit_rtc.proto
    numbers it. livekit_frame: LiveKit's own encrypted frames of
    tacky-livekit/tests/vectors/livekit-e2ee.json behind their selector byte
    (codec in the low three bits, the key frame flag in bit 3)."""
    import json
    home, t = "tacky-livekit", "livekit_signal"
    track = pb_len(1, "TR_b") + pb_int(2, 1) + pb_len(11, "video/VP8") + pb_len(12, "1") + pb_int(16, 1)
    bob = pb_len(1, "PA_bob") + pb_len(2, "@bob:b.test:BOB") + pb_int(3, 2) + pb_len(4, track)
    ice = pb_len(1, "turn:turn.example:3478") + pb_len(2, "u") + pb_len(3, "c")
    put(home, t, "join", pb_len(1, pb_len(1, pb_len(2, "!r:e")) + pb_len(2, pb_len(1, "PA_me")) + pb_len(3, bob)
                         + pb_len(5, ice) + pb_int(6, 1) + pb_int(10, 15) + pb_int(11, 5) + pb_len(13, b"\xc0\xff")))
    sd = pb_len(1, "offer") + pb_len(2, "v=0\r\n") + pb_int(3, 4) + pb_len(4, pb_len(1, "0") + pb_len(2, "TR_b"))
    put(home, t, "offer", pb_len(3, sd))
    put(home, t, "answer", pb_len(2, sd))
    put(home, t, "trickle", pb_len(4, pb_len(1, '{"candidate":"c"}') + pb_int(2, 1)))
    put(home, t, "update", pb_len(5, pb_len(1, bob)))
    put(home, t, "published", pb_len(6, pb_len(1, "mic") + pb_len(2, track)))
    put(home, t, "leave-resume", pb_len(8, pb_int(1, 1) + pb_int(3, 1)))
    put(home, t, "speakers", pb_len(10, pb_len(1, pb_len(1, "PA_bob") + b"\x15\x00\x00\x80\x3e" + pb_int(3, 1))))
    put(home, t, "refresh", pb_len(16, "a.b.c"))
    put(home, t, "reconnect", pb_len(19, pb_len(1, ice)))
    put(home, t, "pong", pb_len(20, pb_int(1, 1000) + pb_int(2, 2000)))
    # Empty repeated elements, two bytes each: a participant of 2000 empty
    # tracks, past proto.rs's MAX_REPEATED.
    put(home, t, "empty-tracks", pb_len(5, pb_len(1, b"".join(pb_len(4, b"") for _ in range(2000)))))
    t = "livekit_frame"
    codecs = {"opus": 1, "vp8": 2, "vp9": 3, "h264": 4}
    with open(os.path.join(ROOT, home, "tests", "vectors", "livekit-e2ee.json")) as f:
        v = json.load(f)
    for fr in v["frames"]:
        sel = codecs[fr["codec"]] | (8 if fr["keyframe"] else 0)
        put(home, t, fr["name"], bytes([sel]) + bytes.fromhex(fr["encrypted"]))
    put(home, t, "sif-silence", b"\x01" + bytes.fromhex(v["sif"]["silence_in"])[:-6] + b"\xc0\xff")


def main():
    omemo()
    core()
    keyring_crypto()
    olm()
    media()
    livekit()
    return 0


if __name__ == "__main__":
    sys.exit(main())
