//! The C ABI called as C would: a session through a join, a call's keys
//! from the policy into two cryptors, frames through the transform as a
//! media engine would hand them, every refusal, and the header held to the
//! source.
#![allow(clippy::indexing_slicing)]
#![allow(clippy::undocumented_unsafe_blocks)]

use std::collections::BTreeSet;
use std::ffi::{CString, c_char, c_int, c_void};
use std::process::Command;
use std::ptr::{null, null_mut};

use tacky_matrixrtc::ffi::*;
use tacky_matrixrtc::livekit::proto::{JoinResponse, ParticipantInfo, SignalRequest, SignalResponse};
use tacky_matrixrtc::record::Value;
use tacky_matrixrtc::transform::{MediaFrame, tacky_matrixrtc_frame_transform};

fn c(s: &str) -> CString {
    CString::new(s).unwrap()
}

/// A result by the out_cap convention: probe, then fetch.
fn fetch(mut call: impl FnMut(*mut u8, usize, *mut usize) -> c_int) -> (c_int, Vec<u8>) {
    let mut len = 0;
    let rc = call(null_mut(), 0, &mut len);
    if rc != TACKY_MATRIXRTC_E_LENGTH {
        return (rc, Vec::new());
    }
    let mut out = vec![0; len];
    let mut again = 0;
    let rc = call(out.as_mut_ptr(), len, &mut again);
    assert_eq!(again, len);
    (rc, out)
}

fn record(mut call: impl FnMut(*mut u8, usize, *mut usize) -> c_int) -> Option<Value> {
    let (rc, out) = fetch(&mut call);
    match rc {
        1 => Some(Value::decode(&out).expect("a record")),
        0 => None,
        rc => panic!("status {rc}"),
    }
}

fn kind(v: &Value) -> &str {
    v.get("type").and_then(Value::as_str).unwrap()
}

#[test]
fn a_session_through_the_abi() {
    unsafe {
        let mut s = null_mut();
        assert_eq!(tacky_matrixrtc_session_new(c("tacky").as_ptr(), null(), 1, &mut s), 0);
        assert_eq!(tacky_matrixrtc_session_state(s), 0);
        // A resume of nothing: refused, and nothing changed.
        let (base, jwt) = (c("wss://sfu.example"), c("a.b.c"));
        let (rc, _) = fetch(|o, cap, l| tacky_matrixrtc_session_connect_url(s, base.as_ptr(), jwt.as_ptr(), 1, o.cast(), cap, l));
        assert_eq!(rc, TACKY_MATRIXRTC_E_STATE);
        // A URL too long for its buffer changes nothing either.
        let mut small = [0u8; 8];
        let mut len = 0;
        let rc = tacky_matrixrtc_session_connect_url(s, base.as_ptr(), jwt.as_ptr(), 0, small.as_mut_ptr().cast(), 8, &mut len);
        assert_eq!((rc, tacky_matrixrtc_session_state(s)), (TACKY_MATRIXRTC_E_LENGTH, 0));
        let (rc, url) = fetch(|o, cap, l| tacky_matrixrtc_session_connect_url(s, base.as_ptr(), jwt.as_ptr(), 0, o.cast(), cap, l));
        assert_eq!(rc, 0);
        assert!(String::from_utf8(url).unwrap().starts_with("wss://sfu.example/rtc?access_token=a.b.c&auto_subscribe=1&sdk=tacky&version="));
        assert_eq!(tacky_matrixrtc_session_state(s), 1);
        let bad = c("ftp://x");
        let (rc, _) = fetch(|o, cap, l| tacky_matrixrtc_session_connect_url(s, bad.as_ptr(), jwt.as_ptr(), 0, o.cast(), cap, l));
        assert_eq!(rc, TACKY_MATRIXRTC_E_ENCODING);

        let join = SignalResponse::Join(JoinResponse {
            participant: Some(ParticipantInfo { sid: "PA_me".into(), identity: "me".into(), ..Default::default() }),
            ..Default::default()
        })
        .encode();
        assert_eq!(tacky_matrixrtc_session_feed(s, b"\x0b".as_ptr(), 1, 0), TACKY_MATRIXRTC_E_ENCODING);
        assert_eq!(tacky_matrixrtc_session_feed(s, join.as_ptr(), join.len(), 1000), 0);
        assert_eq!(tacky_matrixrtc_session_state(s), 2);
        let ev = record(|o, cap, l| tacky_matrixrtc_session_next_event(s, o, cap, l)).unwrap();
        assert_eq!((kind(&ev), ev.get("sid").and_then(Value::as_str)), ("Joined", Some("PA_me")));
        assert_eq!(record(|o, cap, l| tacky_matrixrtc_session_next_event(s, o, cap, l)), None);

        // Every request, read back off the frame queue.
        let (cid, name, sdp, cand, sid) = (c("mic"), c("microphone"), c("v=0"), c("{}"), c("TR_1"));
        assert_eq!(tacky_matrixrtc_session_add_track(s, cid.as_ptr(), name.as_ptr(), 0, 2, 0, 0, 0, 1, 0, 1), 0);
        let mut id = 0;
        assert_eq!(tacky_matrixrtc_session_offer(s, sdp.as_ptr(), &mut id), 0);
        assert_eq!(id, 1);
        assert_eq!(tacky_matrixrtc_session_answer(s, sdp.as_ptr()), 0);
        assert_eq!(tacky_matrixrtc_session_trickle(s, 1, cand.as_ptr(), 0), 0);
        assert_eq!(tacky_matrixrtc_session_mute(s, sid.as_ptr(), 1), 0);
        let mut sids = [sid.as_ptr(), cid.as_ptr()];
        assert_eq!(tacky_matrixrtc_session_subscribe(s, sids.as_mut_ptr(), 2, 0), 0);
        assert_eq!(tacky_matrixrtc_session_subscribe(s, null_mut(), 0, 1), 0);
        assert_eq!(tacky_matrixrtc_session_subscribe(s, null_mut(), 1, 1), TACKY_MATRIXRTC_E_NULL);
        assert_eq!(tacky_matrixrtc_session_track_settings(s, sid.as_ptr(), 1, 0, 320, 240), 0);
        assert_eq!(tacky_matrixrtc_session_sync_state(s), 0);
        assert_eq!(tacky_matrixrtc_session_tick(s, 31_000), 0);
        assert_eq!(tacky_matrixrtc_session_leave(s), 0);
        let mut kinds = Vec::new();
        loop {
            let (rc, f) = fetch(|o, cap, l| tacky_matrixrtc_session_next_frame(s, o, cap, l));
            if rc == 0 {
                break;
            }
            kinds.push(match SignalRequest::decode(&f).unwrap().unwrap() {
                SignalRequest::Offer(_) => "offer",
                SignalRequest::Answer(_) => "answer",
                SignalRequest::Trickle(_) => "trickle",
                SignalRequest::AddTrack(_) => "add_track",
                SignalRequest::Mute(_) => "mute",
                SignalRequest::Subscription(_) => "subscription",
                SignalRequest::TrackSetting(_) => "track_setting",
                SignalRequest::Leave(_) => "leave",
                SignalRequest::SyncState(_) => "sync_state",
                SignalRequest::Ping(_) => "ping",
            });
        }
        // The offer is held: the track was never published.
        assert_eq!(
            kinds,
            ["add_track", "answer", "trickle", "mute", "subscription", "subscription", "track_setting", "sync_state", "ping", "leave"]
        );
        assert_eq!(tacky_matrixrtc_session_state(s), 4);
        assert_eq!(tacky_matrixrtc_session_answer(s, sdp.as_ptr()), TACKY_MATRIXRTC_E_STATE);
        // Refusals at the boundary.
        assert_eq!(tacky_matrixrtc_session_answer(s, null()), TACKY_MATRIXRTC_E_NULL);
        assert_eq!(tacky_matrixrtc_session_answer(s, c"\xff".as_ptr()), TACKY_MATRIXRTC_E_ENCODING);
        assert_eq!(tacky_matrixrtc_session_state(null_mut()), TACKY_MATRIXRTC_E_NULL);
        assert_eq!(tacky_matrixrtc_session_feed(s, null(), 3, 0), TACKY_MATRIXRTC_E_NULL);
        assert_eq!(tacky_matrixrtc_session_next_event(s, null_mut(), 0, null_mut()), TACKY_MATRIXRTC_E_NULL);
        assert_eq!(tacky_matrixrtc_session_offer(s, sdp.as_ptr(), null_mut()), TACKY_MATRIXRTC_E_NULL);
        assert_eq!(tacky_matrixrtc_session_new(null(), null(), 0, null_mut()), TACKY_MATRIXRTC_E_NULL);
        tacky_matrixrtc_session_free(s);
        tacky_matrixrtc_session_free(null_mut());
    }
}

/// A record too big for the buffer stays for the next call.
#[test]
fn a_refused_record_is_kept() {
    unsafe {
        let mut p = null_mut();
        assert_eq!(tacky_matrixrtc_policy_new(10_000, 5_000, 0, &mut p), 0);
        assert_eq!(tacky_matrixrtc_policy_current_index(p), TACKY_MATRIXRTC_E_STATE);
        let bob = c("bob");
        let mut members = [bob.as_ptr()];
        assert_eq!(tacky_matrixrtc_policy_membership(p, 0, members.as_mut_ptr(), 1), 0);
        let mut small = [0u8; 4];
        let mut len = 0;
        assert_eq!(tacky_matrixrtc_policy_next_action(p, small.as_mut_ptr(), 4, &mut len), TACKY_MATRIXRTC_E_LENGTH);
        assert!(len > 4);
        let a = record(|o, cap, l| tacky_matrixrtc_policy_next_action(p, o, cap, l)).unwrap();
        assert_eq!(kind(&a), "new_key");
        assert_eq!(tacky_matrixrtc_policy_current_index(p), 0);
        assert_eq!(tacky_matrixrtc_policy_tick(p, 1), 0);
        assert_eq!(tacky_matrixrtc_policy_new(-1, 0, 0, &mut p), TACKY_MATRIXRTC_E_ARGUMENT);
        assert_eq!(tacky_matrixrtc_policy_membership(p, 0, null_mut(), 2), TACKY_MATRIXRTC_E_NULL);
        tacky_matrixrtc_policy_free(p);
        tacky_matrixrtc_policy_free(null_mut());
    }
}

fn cryptor() -> *mut CryptorHandle {
    let mut h = null_mut();
    assert_eq!(unsafe { tacky_matrixrtc_cryptor_new(256, 128, 8, 10, null(), 0, &mut h) }, 0);
    h
}

fn frame(codec: c_int, keyframe: bool, ssrc: u32, data: &[u8], out: &mut [u8]) -> MediaFrame {
    MediaFrame {
        abi: 1,
        kind: if codec == 1 { 1 } else { 2 },
        codec,
        keyframe: c_int::from(keyframe),
        ssrc,
        rtp_timestamp: 90_000,
        in_: data.as_ptr(),
        in_len: data.len(),
        out: out.as_mut_ptr(),
        out_cap: out.len(),
        out_len: 0,
    }
}

/// Alice's policy makes her key, the key reaches Bob's cryptor as Olm would
/// carry it, and frames go from Alice's transform to Bob's.
#[test]
fn a_call_through_policy_cryptors_and_transform() {
    unsafe {
        let (alice, bob) = (cryptor(), cryptor());
        let mut p = null_mut();
        assert_eq!(tacky_matrixrtc_policy_new(10_000, 1_000, 0, &mut p), 0);
        let who = c("@bob:b|BOB|1");
        let mut members = [who.as_ptr()];
        assert_eq!(tacky_matrixrtc_policy_membership(p, 0, members.as_mut_ptr(), 1), 0);
        let alice_id = c("@alice:a:ALICE");
        let material = [9u8; 32];
        while let Some(a) = record(|o, cap, l| tacky_matrixrtc_policy_next_action(p, o, cap, l)) {
            let index = a.get("index").and_then(Value::as_int).unwrap() as u8;
            match kind(&a) {
                "new_key" => assert_eq!(tacky_matrixrtc_cryptor_set_key(alice, null(), index, material.as_ptr(), 32), 0),
                "use" => assert_eq!(tacky_matrixrtc_cryptor_use_key(alice, index), 0),
                "send" => {
                    assert_eq!(a.get("to").and_then(Value::as_list).unwrap(), [Value::str("@bob:b|BOB|1")]);
                    assert_eq!(tacky_matrixrtc_cryptor_set_key(bob, alice_id.as_ptr(), index, material.as_ptr(), 32), 0);
                }
                other => panic!("{other}"),
            }
        }
        let (tx, rx) = (tacky_matrixrtc_cryptor_transform_ctx(alice), tacky_matrixrtc_cryptor_transform_ctx(bob));
        assert!(!tx.is_null() && !rx.is_null());
        // Freeing the handles leaves the cryptors to the contexts.
        let track = c("TR_alice_cam");
        assert_eq!(tacky_matrixrtc_cryptor_bind_track(bob, track.as_ptr(), alice_id.as_ptr()), 0);
        tacky_matrixrtc_cryptor_free(alice);
        tacky_matrixrtc_cryptor_free(bob);

        let plain = b"\x50\x02\x00\x9d\x01\x2a\x10\x00\x10\x00 a key frame, as VP8 starts one";
        let mut sealed = vec![0u8; plain.len() + 64];
        let mut f = frame(2, true, 1234, plain, &mut sealed);
        assert_eq!(tacky_matrixrtc_frame_transform(tx, 0, null(), &mut f), 0);
        let n = f.out_len;
        assert_eq!(n, plain.len() + 30);
        sealed.truncate(n);
        let mut opened = vec![0u8; n + 64];
        let mut g = frame(2, true, 1234, &sealed, &mut opened);
        assert_eq!(tacky_matrixrtc_frame_transform(rx, 1, track.as_ptr(), &mut g), 0);
        assert_eq!(&opened[..g.out_len], plain);
        // Empty frames pass; unbound tracks, no track, odd directions, an
        // unknown codec, AV1, another abi, a NULL context or frame and no
        // room are dropped.
        let mut out = [0u8; 256];
        let mut e = frame(1, false, 1, &[], &mut out);
        assert_eq!(tacky_matrixrtc_frame_transform(tx, 0, null(), &mut e), 1);
        let other = c("TR_other");
        let mut g = frame(2, true, 1234, &sealed, &mut opened);
        assert_eq!(tacky_matrixrtc_frame_transform(rx, 1, other.as_ptr(), &mut g), -1);
        assert_eq!(tacky_matrixrtc_frame_transform(rx, 1, null(), &mut g), -1);
        assert_eq!(tacky_matrixrtc_frame_transform(rx, 2, track.as_ptr(), &mut g), -1);
        assert_eq!(tacky_matrixrtc_frame_transform(rx, 1, c"\xff".as_ptr(), &mut g), -1);
        let mut x = frame(9, true, 1, plain, &mut out);
        assert_eq!(tacky_matrixrtc_frame_transform(tx, 0, null(), &mut x), -1);
        let mut x = frame(5, true, 1, plain, &mut out);
        assert_eq!(tacky_matrixrtc_frame_transform(tx, 0, null(), &mut x), -1);
        let mut x = frame(2, true, 1, plain, &mut out);
        x.abi = 2;
        assert_eq!(tacky_matrixrtc_frame_transform(tx, 0, null(), &mut x), -1);
        let mut x = frame(2, true, 1, plain, &mut out[..10]);
        assert_eq!(tacky_matrixrtc_frame_transform(tx, 0, null(), &mut x), -1);
        let mut x = frame(2, true, 1, plain, &mut out);
        x.in_ = null();
        assert_eq!(tacky_matrixrtc_frame_transform(tx, 0, null(), &mut x), -1);
        let mut x = frame(2, true, 1, plain, &mut out);
        x.out = null_mut();
        assert_eq!(tacky_matrixrtc_frame_transform(tx, 0, null(), &mut x), -1);
        assert_eq!(tacky_matrixrtc_frame_transform(null_mut(), 0, null(), &mut x), -1);
        assert_eq!(tacky_matrixrtc_frame_transform(tx, 0, null(), null_mut()), -1);
        tacky_matrixrtc_transform_ctx_release(tx);
        tacky_matrixrtc_transform_ctx_release(rx);
        tacky_matrixrtc_transform_ctx_release(null_mut());
        assert!(tacky_matrixrtc_cryptor_transform_ctx(null_mut()).is_null());
        tacky_matrixrtc_policy_free(p);
    }
}

#[test]
fn cryptor_calls_and_refusals() {
    unsafe {
        let h = cryptor();
        let bob = c("bob");
        let key = [3u8; 32];
        let mut out = [0u8; 512];
        let mut len = 0;
        let data = b"\xfc an opus frame";
        // No key yet.
        assert_eq!(
            tacky_matrixrtc_cryptor_encrypt(h, 1, 0, 1, 1, data.as_ptr(), data.len(), out.as_mut_ptr(), 512, &mut len),
            TACKY_MATRIXRTC_E_STATE
        );
        assert_eq!(tacky_matrixrtc_cryptor_use_key(h, 0), TACKY_MATRIXRTC_E_STATE);
        assert_eq!(tacky_matrixrtc_cryptor_set_key(h, null(), 0, key.as_ptr(), 32), 0);
        assert_eq!(tacky_matrixrtc_cryptor_set_key(h, bob.as_ptr(), 0, key.as_ptr(), 32), 0);
        assert_eq!(tacky_matrixrtc_cryptor_set_key(h, null(), 0, key.as_ptr(), 0), TACKY_MATRIXRTC_E_ARGUMENT);
        assert_eq!(tacky_matrixrtc_cryptor_set_key(h, null(), 0, null(), 32), TACKY_MATRIXRTC_E_NULL);
        assert_eq!(tacky_matrixrtc_cryptor_use_key(h, 0), 0);
        let (rc, sealed) =
            fetch(|o, cap, l| tacky_matrixrtc_cryptor_encrypt(h, 1, 0, 7, 960, data.as_ptr(), data.len(), o, cap, l));
        assert_eq!((rc, sealed.len()), (0, data.len() + 30));
        let (rc, plain) =
            fetch(|o, cap, l| tacky_matrixrtc_cryptor_decrypt(h, bob.as_ptr(), 1, 0, sealed.as_ptr(), sealed.len(), o, cap, l));
        assert_eq!((rc, plain.as_slice()), (0, &data[..]));
        // Empty frames pass; unknown codecs and AV1 are refused.
        assert_eq!(tacky_matrixrtc_cryptor_encrypt(h, 1, 0, 7, 0, null(), 0, null_mut(), 0, &mut len), TACKY_MATRIXRTC_PASS);
        assert_eq!(len, 0);
        assert_eq!(
            tacky_matrixrtc_cryptor_decrypt(h, bob.as_ptr(), 1, 0, null(), 0, null_mut(), 0, &mut len),
            TACKY_MATRIXRTC_PASS
        );
        assert_eq!(
            tacky_matrixrtc_cryptor_encrypt(h, 0, 0, 7, 0, data.as_ptr(), data.len(), out.as_mut_ptr(), 512, &mut len),
            TACKY_MATRIXRTC_E_ARGUMENT
        );
        assert_eq!(
            tacky_matrixrtc_cryptor_encrypt(h, 5, 1, 7, 0, data.as_ptr(), data.len(), out.as_mut_ptr(), 512, &mut len),
            TACKY_MATRIXRTC_E_UNSUPPORTED
        );
        // A tampered frame, enough times to mark the index.
        let mut bad = sealed.clone();
        bad[3] ^= 1;
        for _ in 0..11 {
            assert_eq!(
                tacky_matrixrtc_cryptor_decrypt(h, bob.as_ptr(), 1, 0, bad.as_ptr(), bad.len(), out.as_mut_ptr(), 512, &mut len),
                TACKY_MATRIXRTC_E_CRYPTO
            );
        }
        let ev = record(|o, cap, l| tacky_matrixrtc_cryptor_next_event(h, o, cap, l)).unwrap();
        assert_eq!((kind(&ev), ev.get("participant").and_then(Value::as_str)), ("undecryptable", Some("bob")));
        assert_eq!(record(|o, cap, l| tacky_matrixrtc_cryptor_next_event(h, o, cap, l)), None);
        // Ratchet: the size is refused before the ring moves.
        let mut m = [0u8; 32];
        assert_eq!(tacky_matrixrtc_cryptor_ratchet(h, null(), 0, m.as_mut_ptr(), 31, &mut len), TACKY_MATRIXRTC_E_LENGTH);
        assert_eq!(len, 32);
        assert_eq!(tacky_matrixrtc_cryptor_ratchet(h, null(), 0, m.as_mut_ptr(), 32, &mut len), 0);
        assert_ne!(m, key);
        assert_eq!(tacky_matrixrtc_cryptor_ratchet(h, null(), 1, m.as_mut_ptr(), 32, &mut len), TACKY_MATRIXRTC_E_STATE);
        // The SFU's trailer and placeholders; tracks; leavers.
        let trailer = [1u8, 2, 3];
        assert_eq!(tacky_matrixrtc_cryptor_set_sif_trailer(h, trailer.as_ptr(), 3), 0);
        let t = c("TR_x");
        assert_eq!(tacky_matrixrtc_cryptor_bind_track(h, t.as_ptr(), bob.as_ptr()), 0);
        assert_eq!(tacky_matrixrtc_cryptor_unbind_track(h, t.as_ptr()), 0);
        assert_eq!(tacky_matrixrtc_cryptor_bind_track(h, t.as_ptr(), c("").as_ptr()), TACKY_MATRIXRTC_E_ARGUMENT);
        assert_eq!(tacky_matrixrtc_cryptor_remove_participant(h, bob.as_ptr()), 0);
        assert_eq!(
            tacky_matrixrtc_cryptor_decrypt(h, bob.as_ptr(), 1, 0, sealed.as_ptr(), sealed.len(), out.as_mut_ptr(), 512, &mut len),
            TACKY_MATRIXRTC_E_STATE
        );
        // Bad options.
        let mut x = null_mut();
        assert_eq!(tacky_matrixrtc_cryptor_new(0, 128, 8, 10, null(), 0, &mut x), TACKY_MATRIXRTC_E_ARGUMENT);
        assert_eq!(tacky_matrixrtc_cryptor_new(16, 100, 8, 10, null(), 0, &mut x), TACKY_MATRIXRTC_E_ARGUMENT);
        let salt = b"other salt";
        assert_eq!(tacky_matrixrtc_cryptor_new(16, 256, 0, -1, salt.as_ptr(), salt.len(), &mut x), 0);
        assert_eq!(tacky_matrixrtc_cryptor_set_key(x, null(), 16, key.as_ptr(), 32), TACKY_MATRIXRTC_E_ARGUMENT);
        tacky_matrixrtc_cryptor_free(x);
        assert_eq!(tacky_matrixrtc_cryptor_use_key(null_mut(), 0), TACKY_MATRIXRTC_E_NULL);
        tacky_matrixrtc_cryptor_free(h);
        tacky_matrixrtc_cryptor_free(null_mut());
    }
}

#[test]
fn header_and_source_name_the_same_functions() {
    let ident = |c: char| !(c.is_ascii_alphanumeric() || c == '_');
    let source = [include_str!("../src/ffi.rs"), include_str!("../src/transform.rs")].concat();
    let defined: BTreeSet<&str> =
        source.split("#[unsafe(no_mangle)]").skip(1).filter_map(|s| s.split_once(" fn ")?.1.split('(').next()).collect();
    let header = include_str!("../include/tacky_matrixrtc.h");
    let code: String = header.split("/*").map(|s| s.split_once("*/").map_or(s, |(_, code)| code)).collect();
    let declared: BTreeSet<&str> =
        code.split('(').filter_map(|s| s.rsplit(ident).next()).filter(|name| name.starts_with("tacky_matrixrtc_")).collect();
    assert_eq!(defined.len(), 38);
    assert_eq!(defined, declared);
}

#[test]
fn header_codes_and_layout_match_the_source() {
    let header = include_str!("../include/tacky_matrixrtc.h");
    let defined: Vec<(&str, c_int)> = header
        .lines()
        .filter_map(|line| line.strip_prefix("#define TACKY_MATRIXRTC_"))
        .filter(|rest| rest.starts_with("E_") || rest.starts_with("PASS"))
        .map(|rest| {
            let (name, value) = rest.split_once(char::is_whitespace).unwrap();
            (name, value.trim().trim_matches(|c| c == '(' || c == ')').parse().unwrap())
        })
        .collect();
    assert_eq!(
        defined,
        [
            ("PASS", TACKY_MATRIXRTC_PASS),
            ("E_RANDOM", TACKY_MATRIXRTC_E_RANDOM),
            ("E_ENCODING", TACKY_MATRIXRTC_E_ENCODING),
            ("E_CRYPTO", TACKY_MATRIXRTC_E_CRYPTO),
            ("E_STATE", TACKY_MATRIXRTC_E_STATE),
            ("E_NULL", TACKY_MATRIXRTC_E_NULL),
            ("E_LENGTH", TACKY_MATRIXRTC_E_LENGTH),
            ("E_INTERNAL", TACKY_MATRIXRTC_E_INTERNAL),
            ("E_ARGUMENT", TACKY_MATRIXRTC_E_ARGUMENT),
            ("E_UNSUPPORTED", TACKY_MATRIXRTC_E_UNSUPPORTED),
        ]
    );
    for (name, codec) in [("OPUS", 1), ("VP8", 2), ("VP9", 3), ("H264", 4), ("AV1", 5), ("H265", 6)] {
        assert!(header.contains(&format!("#define TACKY_MATRIXRTC_CODEC_{name:<4} {codec}\n")), "{name}");
    }
    // The frame struct as the hook lays it out, field by field.
    use std::mem::{offset_of, size_of};
    let p = size_of::<usize>();
    assert_eq!(offset_of!(MediaFrame, ssrc), 16);
    assert_eq!(offset_of!(MediaFrame, in_), 24);
    assert_eq!(offset_of!(MediaFrame, in_len), 24 + p);
    assert_eq!(offset_of!(MediaFrame, out_len), 24 + 4 * p);
    assert!(header.contains("    uint8_t   *out;     size_t out_cap, out_len;   /* out_cap >= in_len + 64 */\n} tacky_media_frame;"));
    let _: unsafe extern "C" fn(*mut c_void, c_int, *const c_char, *mut MediaFrame) -> c_int = tacky_matrixrtc_frame_transform;
}

/// A C compiler is part of the build image, so its absence is a failure.
#[test]
fn header_compiles_as_c() {
    let header = concat!(env!("CARGO_MANIFEST_DIR"), "/include/tacky_matrixrtc.h");
    for std in ["-std=c11", "-std=c99"] {
        let status = Command::new("cc")
            .args(["-fsyntax-only", "-Wall", "-Wextra", "-Wpedantic", "-Werror", std, "-x", "c", header])
            .status();
        assert!(status.expect("no cc on PATH to compile the header with").success(), "the header does not compile");
    }
}
