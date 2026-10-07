// Known answers for the X3DH and the first chains, included by
// src/session.rs's tests (this directory has no main.rs, so cargo builds
// nothing of its own from it).
//
// From libsignal-protocol-java, tests/src/test/java/org/whispersystems/
// libsignal/ratchet/RatchetingSessionTest.java (signalapp, master,
// fde96d22004f32a391554e4991e4e1f0a14c2d50), testRatchetingSessionAsBob and
// testRatchetingSessionAsAlice, whose bytes libsignal-protocol-c's
// tests/test_ratchet.c repeats: the keys without their 0x05 type byte, no
// one-time pre-key, and the chain both tests expect (Bob's sending chain,
// Alice's receiving chain under Bob's ratchet key).

pub const BOB_IDENTITY_PRIVATE: &str = "4875cc69ddf8ea0719ec947d61081135868d5fd801f02c0225e516df2156605e";
pub const BOB_IDENTITY_PUBLIC: &str = "f1f43874f6966956c2dd473f8fa15adeb71d1cb991b2341692324cefb1c5e626";
pub const BOB_SIGNED_PREKEY_PRIVATE: &str = "583900131fb727998b7803fe6ac22cc591f342e4e42a8c8d5d78194209b8d253";
pub const BOB_SIGNED_PREKEY_PUBLIC: &str = "ac248a8f263be6863576eb0362e28c828f0107a3379d34bab1586bf8c770cd67";
pub const ALICE_IDENTITY_PRIVATE: &str = "9040f0d4e09cf38f6dc7c13779c908c015a1da4fa78737a080eb0a6f4f5f8f58";
pub const ALICE_IDENTITY_PUBLIC: &str = "b4a8455660ada65b401007f615e654041746432e3339c6875149bceefcb42b4a";
pub const ALICE_BASE_PRIVATE: &str = "11ae7c64d1e61cd596b76a0db5012673391cae66edbfcf073b4da80516a47449";
pub const ALICE_BASE_PUBLIC: &str = "472d1fb1a9862c3af6beaca8920277e2b26f4a79213ec7c906aeb35e03cf8950";
pub const ALICE_EPHEMERAL_PRIVATE: &str = "d1ba38cea91743d33939c33c84986509280161b8b60fc7870c599c1d46201248";
pub const SENDER_AND_RECEIVER_CHAIN: &str = "9797caca53c989bbe229a40ca7727010eb2604fc14945d77958a0aeda088b44d";

// libsignal-protocol-c, tests/test_ratchet.c, test_chain_key_derivation_v3:
// a chain key, its first message's cipher and MAC keys, and the next chain.
pub const CHAIN_SEED: &str = "8ab72d6f4cc5ac0d387eaf463378ddb28edd07385b1cb01250c715982e7ad48f";
pub const CHAIN_MESSAGE_KEY: &str = "bf51e9d75e0e31031051f82a2491ffc084fa298b7793bd9db620056febf45217";
pub const CHAIN_MAC_KEY: &str = "c6c77d6a73a354337a56435e34607dfe48e3ace14e77314dc6abc172e7a7030b";
pub const CHAIN_NEXT: &str = "28e8f8fee54b801eef7c5cfb2f17f32c7b334485bbb70fac6ec10342a246d15d";

// ALICE_BASE_PRIVATE is not clamped: ALICE_BASE_PUBLIC is its scalar as it
// stands times the base point, and libsignal's test provider multiplies
// without clamping. X25519 as RFC 7748 has it, tacky-crypto's, clamps
// first, which every generated key is already, so Alice's half of the
// vector names a different key here (CLAMPED_ALICE_BASE_PUBLIC) and Bob's
// half alone meets SENDER_AND_RECEIVER_CHAIN. What Alice derives from her
// half is checked against the values below, computed apart from this crate
// and from tacky-crypto with pyca/cryptography 50.0.1 (X25519 and HKDF over
// SHA-256, the KDF as the X3DH and Double Ratchet specifications write it).
// The variant with a one-time pre-key adds ONE_TIME_PREKEY_PRIVATE,
// SHA-256 of "tacky-omemo one-time pre-key", there being no libsignal
// vector with one.
pub const CLAMPED_ALICE_BASE_PUBLIC: &str = "e2c05860f2ac6b2b57ba564b421ffe71e4b128c591e46e0491cc9b33dbf22a27";
pub const ALICE_EPHEMERAL_PUBLIC: &str = "b3176b246f6e07f0dd5b083acaec9f7603f568a5ea96b18a90b6d6015f6d8640";
pub const ONE_TIME_PREKEY_PRIVATE: &str = "09f4afa75abe1479650f06cd71fb48f6ff2c497565e9e101d12a81755d3ad9b1";
pub const ONE_TIME_PREKEY_PUBLIC: &str = "0e97a6cbcbbfecb6170b05b668cfe5f26b66587d9d7cbc72c0009df6b8f5ce14";
/// Without, then with, the one-time pre-key: the X3DH root key and chain,
/// and Alice's root and sending chain after her first ratchet step with
/// ALICE_EPHEMERAL_PRIVATE against Bob's signed pre-key.
pub const X3DH: [(&str, &str, &str, &str); 2] = [
    (
        "cdbd35392e300db7b28f9e8501eb21b224cd8ca0a009c8339fbe89614035bcb2",
        "ab9be50e5cb22a925446ab90ee5670545f4fd32902459ec274b6ad0ae5d6031a",
        "42b8bccb25d2470ff6e088c811f317af826e8c2315f442cfbeb12507191d1cd0",
        "eac66d5a23ecd9acfe0a197547b74be760bc5b77199fdcf590d7b91c254c09e9",
    ),
    (
        "9237ae7125d7ba77442d4a59915ec7a50f6960dc81593facc473b08a7047c67a",
        "73aea98af585f33795c8b0c228fc92308b69f2f5e47135f1faa2bf68f3fa3531",
        "cb3d58da9c7cecd2a2f1eb5a7a5934bc898db917db8cc4f352a9c2869a766d78",
        "3009a5f74e63f0444eccbd0de65aa291a0c30322756077e4af09c23d64db39ba",
    ),
];
