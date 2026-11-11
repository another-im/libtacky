//! tacky-matrixrtc's fuzz targets: what the SFU and the other participants
//! hand the crate as bytes, through the C ABI where a caller would.
//!
//! - `matrixrtc_signal`: a WebSocket frame from the server, fed to a session
//!   that has joined and holds a pending track and a held offer; every event
//!   and frame drained and every record read back. The same bytes as a
//!   record and as a client frame, which must not panic either.
//! - `matrixrtc_frame`: a received frame. The first byte picks the codec
//!   (low three bits) and the key frame flag (bit 3); the rest is decrypted
//!   by a cryptor holding a key at the index the frame names and the SFU's
//!   trailer, through the transform as a media engine calls it; then the
//!   same bytes encrypted and decrypted back, which must give them again.
//!
//! A panic, an overflow or a failed assertion is a finding; a status is the
//! boundary doing its job, but never E_INTERNAL nor E_NULL.

use std::ffi::{c_int, c_void};
use std::ptr::{null, null_mut};

use tacky_matrixrtc::ffi::*;
use tacky_matrixrtc::livekit::proto::{JoinResponse, ParticipantInfo, SignalRequest, SignalResponse};
use tacky_matrixrtc::record::Value;
use tacky_matrixrtc::transform::{MediaFrame, tacky_matrixrtc_frame_transform};

fn input<'a>(data: *const u8, len: usize) -> &'a [u8] {
    if data.is_null() || len == 0 {
        &[]
    } else {
        // SAFETY: libFuzzer hands a buffer of `len` bytes that outlives the call.
        unsafe { std::slice::from_raw_parts(data, len) }
    }
}

fn ok(status: c_int) {
    assert!(status != TACKY_MATRIXRTC_E_INTERNAL && status != TACKY_MATRIXRTC_E_NULL, "status {status}");
}

/// Every record a next_* function has, each read back as a record.
fn drain(mut next: impl FnMut(*mut u8, usize, *mut usize) -> c_int, records: bool) {
    let mut buf = vec![0u8; 256];
    for _ in 0..10_000 {
        let mut len = 0;
        let rc = next(buf.as_mut_ptr(), buf.len(), &mut len);
        if rc == TACKY_MATRIXRTC_E_LENGTH {
            buf.resize(len, 0);
            continue;
        }
        ok(rc);
        if rc == 0 {
            return;
        }
        let got = buf.get(..len).expect("the length fits the buffer");
        if records {
            assert!(Value::decode(got).is_some(), "a record that does not read back");
        }
    }
    panic!("a queue that never empties");
}

#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_matrixrtc_signal(data: *const u8, len: usize) -> i32 {
    let bytes = input(data, len);
    let _ = Value::decode(bytes);
    let _ = SignalRequest::decode(bytes);
    // SAFETY: every pointer below is a live local or the session made here.
    unsafe {
        let mut s = null_mut();
        assert_eq!(tacky_matrixrtc_session_new(null(), null(), 1, &mut s), 0);
        let (base, jwt) = (c"wss://sfu.example", c"jwt");
        let mut url = [0u8; 512];
        let mut n = 0;
        assert_eq!(tacky_matrixrtc_session_connect_url(s, base.as_ptr(), jwt.as_ptr(), 0, url.as_mut_ptr().cast(), 512, &mut n), 0);
        let join = SignalResponse::Join(JoinResponse {
            participant: Some(ParticipantInfo { sid: "PA_me".into(), ..Default::default() }),
            ..Default::default()
        })
        .encode();
        assert_eq!(tacky_matrixrtc_session_feed(s, join.as_ptr(), join.len(), 0), 0);
        assert_eq!(tacky_matrixrtc_session_add_track(s, c"mic".as_ptr(), c"m".as_ptr(), 0, 2, 0, 0, 0, 0, 0, 1), 0);
        let mut id = 0;
        assert_eq!(tacky_matrixrtc_session_offer(s, c"v=0".as_ptr(), &mut id), 0);
        ok(tacky_matrixrtc_session_feed(s, bytes.as_ptr(), bytes.len(), 1000));
        ok(tacky_matrixrtc_session_tick(s, 100_000));
        if tacky_matrixrtc_session_state(s) != 4 {
            ok(tacky_matrixrtc_session_answer(s, c"v=0".as_ptr()));
            ok(tacky_matrixrtc_session_sync_state(s));
        }
        drain(|o, cap, l| tacky_matrixrtc_session_next_event(s, o, cap, l), true);
        drain(|o, cap, l| tacky_matrixrtc_session_next_frame(s, o, cap, l), false);
        tacky_matrixrtc_session_free(s);
    }
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_matrixrtc_frame(data: *const u8, len: usize) -> i32 {
    let bytes = input(data, len);
    let Some((&head, frame)) = bytes.split_first() else { return 0 };
    let codec = c_int::from(head & 7);
    let keyframe = c_int::from(head & 8 != 0);
    // SAFETY: every pointer below is a live local or the cryptor made here.
    unsafe {
        let mut c = null_mut();
        assert_eq!(tacky_matrixrtc_cryptor_new(256, 128, 8, 2, null(), 0, &mut c), 0);
        let key = [7u8; 32];
        let index = frame.last().copied().unwrap_or(0);
        assert_eq!(tacky_matrixrtc_cryptor_set_key(c, c"p".as_ptr(), index, key.as_ptr(), 32), 0);
        assert_eq!(tacky_matrixrtc_cryptor_set_key(c, null(), 0, key.as_ptr(), 32), 0);
        assert_eq!(tacky_matrixrtc_cryptor_use_key(c, 0), 0);
        assert_eq!(tacky_matrixrtc_cryptor_bind_track(c, c"t".as_ptr(), c"p".as_ptr()), 0);
        assert_eq!(tacky_matrixrtc_cryptor_set_sif_trailer(c, [0xc0u8, 0xff].as_ptr(), 2), 0);
        let ctx: *mut c_void = tacky_matrixrtc_cryptor_transform_ctx(c);
        let mut out = vec![0u8; frame.len() + 64];
        let mut f = MediaFrame {
            abi: 1,
            kind: 2,
            codec,
            keyframe,
            ssrc: 1,
            rtp_timestamp: 2,
            in_: frame.as_ptr(),
            in_len: frame.len(),
            out: out.as_mut_ptr(),
            out_cap: out.len(),
            out_len: 0,
        };
        let rc = tacky_matrixrtc_frame_transform(ctx, 1, c"t".as_ptr(), &mut f);
        assert!(matches!(rc, -1..=1), "transform {rc}");
        assert!(f.out_len <= frame.len(), "a decrypted frame longer than its input");
        // Encrypted and back, through the C ABI: the same bytes.
        let mut sealed = vec![0u8; frame.len() * 2 + 64];
        let mut n = 0;
        let rc = tacky_matrixrtc_cryptor_encrypt(c, codec, keyframe, 1, 2, frame.as_ptr(), frame.len(), sealed.as_mut_ptr(), sealed.len(), &mut n);
        ok(rc);
        if rc == 0 {
            let mut c2 = null_mut();
            assert_eq!(tacky_matrixrtc_cryptor_new(256, 128, 8, 10, null(), 0, &mut c2), 0);
            assert_eq!(tacky_matrixrtc_cryptor_set_key(c2, c"me".as_ptr(), 0, key.as_ptr(), 32), 0);
            let mut back = vec![0u8; n];
            let mut m = 0;
            let sealed = sealed.get(..n).expect("fits");
            let rc = tacky_matrixrtc_cryptor_decrypt(c2, c"me".as_ptr(), codec, keyframe, sealed.as_ptr(), n, back.as_mut_ptr(), n, &mut m);
            // Opus, VP8 and VP9 come back exactly. H.264 and H.265 need not:
            // the clear header's 3-byte start codes are written as 4, and a
            // frame whose NAL units do not parse is cut as VP8 is, which the
            // ciphertext can make a receiver read otherwise (LiveKit's format
            // has the same edge).
            if codec != 4 && codec != 6 {
                assert_eq!(rc, 0, "our own frame does not decrypt");
                assert_eq!(back.get(..m), Some(frame), "the round trip changed the frame");
            } else {
                ok(rc);
            }
            tacky_matrixrtc_cryptor_free(c2);
        }
        drain(|o, cap, l| tacky_matrixrtc_cryptor_next_event(c, o, cap, l), true);
        tacky_matrixrtc_cryptor_free(c);
        tacky_matrixrtc_transform_ctx_release(ctx);
    }
    0
}
