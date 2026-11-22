//! Benchmarks of worker N's findings of the performance audit of 2026-11-22
//! that live below the Tcl bindings: N02 (the two SRV names looked up one
//! after the other) and N04 (the sans-io TLS client moving its input queue
//! down after every record). Benchmarks, not tests: ignored, and nothing is
//! asserted about time. Each prints tests/client/perfbench.tcl's line,
//!
//!   perf<TAB>ID<TAB>SIZE<TAB>N<TAB>MILLISECONDS<TAB>TITLE
//!
//! honouring PERF_SIZE (small|big|insane) and PERF_ONLY (an exact ID). Run
//! in the build image, from tacky-core/:
//!
//!   cargo test --offline --release --test bench_perf_n -- --ignored --nocapture --test-threads 1

use std::sync::Arc;
use std::time::{Duration, Instant};

use tacky_core::stream::srv::{SrvLookup, SrvRecord, resolve_with_ranked};

fn env(key: &str) -> Option<String> {
    std::env::var(key).ok().filter(|v| !v.is_empty())
}

/// Runs `body(n)` for each size PERF_SIZE lets through, after `setup(n)`
/// (untimed), and prints the perf line.
fn case<S>(id: &str, title: &str, sizes: [(&str, usize); 3], mut setup: impl FnMut(usize) -> S, mut body: impl FnMut(usize, S)) {
    if env("PERF_ONLY").is_some_and(|only| only != id) {
        return;
    }
    for (label, n) in sizes {
        if env("PERF_SIZE").is_some_and(|size| size != label) {
            continue;
        }
        let state = setup(n);
        let t0 = Instant::now();
        body(n, state);
        let ms = t0.elapsed().as_secs_f64() * 1000.0;
        println!("perf\t{id}\t{label}\t{n}\t{ms:.3}\t{title}");
    }
}

/// N02: a domain's SRV lookup through a resolver that takes N ms to answer
/// each name (a near one, a far one, one that times out at 5 s): asked one
/// after the other the two names cost 2N, together N.
#[test]
#[ignore]
fn n02_srv_lookups() {
    case(
        "N02",
        "SRV: both names of a domain looked up through a resolver that answers each name after a delay -- N = ms per name",
        [("small", 5), ("big", 50), ("insane", 5000)],
        |ms| {
            SrvLookup(Arc::new(move |name: &str| {
                std::thread::sleep(Duration::from_millis(ms as u64));
                let direct_tls = name.starts_with("_xmpps");
                Ok(vec![SrvRecord { priority: 0, weight: 0, port: if direct_tls { 5223 } else { 5222 }, target: "xmpp.example.test.".into(), direct_tls }])
            }))
        },
        |_, lookup| {
            let got = resolve_with_ranked("example.test", &lookup);
            assert_eq!(got.len(), 2);
        },
    );
}

/// A client handle mid-connection with an in-memory rustls server: the
/// handshake done, the server's `n` bytes of plaintext as the ciphertext
/// that carries them.
