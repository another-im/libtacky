//! Known answers from LiveKit's own E2EE worker.
//!
//! tests/vectors/livekit-e2ee.json was written by
//! tests/vectors/gen-livekit-e2ee.mjs, which runs the npm package
//! livekit-client 2.23.0's dist/livekit-client.e2ee.worker.mjs (the
//! FrameCryptor and ParticipantKeyHandler of client-sdk-js
//! src/e2ee/worker/) under Node: each frame went through the worker's own
//! `encode` transform with Element Call's key options (HKDF material, 128-bit
//! keys, a ring of 256) and its send counter pinned, and back through its
//! `decode` transform. The script is the source; nothing in the file was
//! computed by this crate. Element Call publishes no frame vectors of its
//! own (it runs this same worker).
#![allow(clippy::indexing_slicing)]

use serde_json::Value as Json;
use tacky_matrixrtc::e2ee::{Codec, Cryptor, Options, Outcome, frame};

fn hex(s: &str) -> Vec<u8> {
    (0..s.len()).step_by(2).map(|i| u8::from_str_radix(s.get(i..i + 2).unwrap(), 16).unwrap()).collect()
}

fn vectors() -> Json {
    serde_json::from_str(include_str!("vectors/livekit-e2ee.json")).unwrap()
}

fn codec(name: &str) -> Codec {
    match name {
        "opus" => Codec::Opus,
        "vp8" => Codec::Vp8,
        "vp9" => Codec::Vp9,
        "h264" => Codec::H264,
        other => panic!("codec {other}"),
    }
}

#[test]
fn the_source_is_named() {
    let v = vectors();
    assert!(v["source"].as_str().unwrap().contains("livekit-client 2.23.0"));
    assert_eq!(v["options"]["ratchetSalt"], "LKFrameEncryptionKey");
    assert_eq!(v["frames"].as_array().unwrap().len(), 10);
}

/// Our encryption gives LiveKit's bytes, exactly, for the same key, IV
/// inputs and frame: every codec's header, the trailer, the key index, the
/// H.264 escaping, a sender's ratchet.
#[test]
fn encrypt_matches_livekit() {
    for f in vectors()["frames"].as_array().unwrap() {
        let name = f["name"].as_str().unwrap();
        let mut material = zeroize::Zeroizing::new(hex(f["key"].as_str().unwrap()));
        for _ in 0..f["ratchets"].as_u64().unwrap() {
            material = frame::ratchet(&material, frame::SALT).unwrap();
        }
        let key = frame::derive_key(&material, frame::SALT, 16).unwrap();
        let iv = frame::iv(
            f["ssrc"].as_u64().unwrap() as u32,
            f["rtp_timestamp"].as_u64().unwrap() as u32,
            f["send_count"].as_u64().unwrap() as u32,
        );
        let out = frame::encrypt(
            &key,
            f["key_index"].as_u64().unwrap() as u8,
            codec(f["codec"].as_str().unwrap()),
            f["keyframe"].as_bool().unwrap(),
            &iv,
            &hex(f["plain"].as_str().unwrap()),
        )
        .unwrap();
        assert_eq!(out, hex(f["encrypted"].as_str().unwrap()), "{name}");
    }
}

/// LiveKit's frames decrypt here under the key as it was sent, ratcheted
/// ones through the ratchet window -- three steps too, which LiveKit's own
/// decoder does not recover (`decrypted: null` in the file: its window
/// re-derives one step from the stored key on every attempt).
#[test]
fn decrypt_livekit_frames() {
    for f in vectors()["frames"].as_array().unwrap() {
        let name = f["name"].as_str().unwrap();
        let mut c = Cryptor::new(Options::default()).unwrap();
        c.set_key(Some("sender"), f["key_index"].as_u64().unwrap() as u8, &hex(f["key"].as_str().unwrap())).unwrap();
        let got = c
            .decrypt(
                "sender",
                codec(f["codec"].as_str().unwrap()),
                f["keyframe"].as_bool().unwrap(),
                &hex(f["encrypted"].as_str().unwrap()),
            )
            .unwrap_or_else(|e| panic!("{name}: {e}"));
        let want = match f["decrypted"].as_str() {
            Some(d) => hex(d),
            None => {
                assert_eq!(name, "vp8-ratcheted-3");
                hex(f["plain"].as_str().unwrap())
            }
        };
        assert_eq!(got, Outcome::Frame(want), "{name}");
    }
}

/// A frame ending in the SFU's trailer passes when its body is a known
/// placeholder (the Opus silence frame here) and is dropped when not, as the
/// worker did.
#[test]
fn server_injected_frames_as_livekit() {
    let v = vectors();
    let s = &v["sif"];
    let mut c = Cryptor::new(Options::default()).unwrap();
    c.set_sif_trailer(&hex(s["trailer"].as_str().unwrap()));
    assert_eq!(
        c.decrypt("anyone", Codec::Opus, false, &hex(s["silence_in"].as_str().unwrap())),
        Ok(Outcome::Frame(hex(s["silence_out"].as_str().unwrap())))
    );
    assert_eq!(s["other_passed"], 0);
    assert!(c.decrypt("anyone", Codec::Opus, false, &hex(s["other_in"].as_str().unwrap())).is_err());
}
