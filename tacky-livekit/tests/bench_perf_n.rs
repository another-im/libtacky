//! Benchmark of N07 of the performance audit of 2026-11-22: the frame
//! cryptor made the AES key schedule and GHASH key again for every frame.
//! A benchmark, not a test: ignored, nothing asserted about time. It prints
//! tests/client/perfbench.tcl's line,
//!
//!   perf<TAB>ID<TAB>SIZE<TAB>N<TAB>MILLISECONDS<TAB>TITLE
//!
//! honouring PERF_SIZE (small|big|insane). Run in the build image, from
//! tacky-matrixrtc/:
//!
//!   cargo test --offline --release --test bench_perf_n -- --ignored --nocapture

use std::time::Instant;

use tacky_livekit::e2ee::{Codec, Cryptor, Options, Outcome};

/// N frames of Opus (120 bytes, 50 a second: small is a minute of a call's
/// audio, big an hour, insane twenty) encrypted by us and decrypted by the
/// other side, under one key.
#[test]
#[ignore]
fn n07_frame_cryptor() {
    let only = std::env::var("PERF_SIZE").ok().filter(|s| !s.is_empty());
    for (label, n) in [("small", 3_000usize), ("big", 180_000), ("insane", 3_600_000)] {
        if only.as_deref().is_some_and(|s| s != label) {
            continue;
        }
        let mut ours = Cryptor::new(Options::default()).unwrap();
        let mut theirs = Cryptor::new(Options::default()).unwrap();
        ours.set_key(None, 0, &[7; 32]).unwrap();
        theirs.set_key(Some("@ann:a.test:DEV"), 0, &[7; 32]).unwrap();
        let frame = vec![0x42u8; 120];
        let t0 = Instant::now();
        for i in 0..n {
            let Outcome::Frame(sealed) = ours.encrypt(Codec::Opus, false, 1, i as u32 * 960, &frame).unwrap() else { panic!() };
            let Outcome::Frame(plain) = theirs.decrypt("@ann:a.test:DEV", Codec::Opus, false, &sealed).unwrap() else { panic!() };
            assert_eq!(plain.len(), frame.len());
        }
        let ms = t0.elapsed().as_secs_f64() * 1000.0;
        println!("perf\tN07\t{label}\t{n}\t{ms:.3}\tMatrixRTC frame cryptor: Opus frames sealed by us and opened by the peer under one key -- N = 120-byte frames (50 a second)");
    }
}
