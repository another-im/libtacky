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

use std::io::Write;
use std::ptr;
use std::sync::Arc;
use std::time::{Duration, Instant};

use tacky_core::ffi::net::tls::*;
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
fn tls_with_answer(n: usize) -> (*mut tacky_net_tls_t, Vec<u8>, std::path::PathBuf) {
    let key = rcgen::KeyPair::generate().unwrap();
    let cert = rcgen::CertificateParams::new(vec!["localhost".to_string()]).unwrap().self_signed(&key).unwrap();
    let der = cert.der().to_vec();
    let pem = {
        use std::fmt::Write as _;
        let b64 = base64_encode(&der);
        let mut pem = String::from("-----BEGIN CERTIFICATE-----\n");
        for line in b64.as_bytes().chunks(64) {
            writeln!(pem, "{}", std::str::from_utf8(line).unwrap()).unwrap();
        }
        pem.push_str("-----END CERTIFICATE-----\n");
        pem
    };
    let ca = std::env::temp_dir().join(format!("tacky-bench-n04-{}-{n}.pem", std::process::id()));
    std::fs::write(&ca, pem).unwrap();
    let mut config = rustls::ServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(vec![rustls::pki_types::CertificateDer::from(der)], rustls::pki_types::PrivateKeyDer::try_from(key.serialize_der()).unwrap())
        .unwrap();
    config.alpn_protocols = vec![b"http/1.1".to_vec()];
    let mut s = rustls::ServerConnection::new(Arc::new(config)).unwrap();
    let name = std::ffi::CString::new("localhost").unwrap();
    let ca_c = std::ffi::CString::new(ca.to_str().unwrap()).unwrap();
    let mut t = ptr::null_mut();
    // SAFETY: valid strings and out pointer.
    assert_eq!(unsafe { tacky_net_tls_new(name.as_ptr(), ca_c.as_ptr(), &mut t) }, TACKY_NET_TLS_OK);
    // The handshake, both ways until quiet.
    for _ in 0..20 {
        let mut p = ptr::null_mut();
        let mut len = 0;
        // SAFETY: live handle, out pointers.
        assert_eq!(unsafe { tacky_net_tls_take(t, &mut p, &mut len) }, TACKY_NET_TLS_OK);
        if !p.is_null() {
            // SAFETY: a buffer of `len` bytes handed out, freed once.
            let mut rd: &[u8] = unsafe { std::slice::from_raw_parts(p, len) };
            while !rd.is_empty() {
                s.read_tls(&mut rd).unwrap();
                s.process_new_packets().unwrap();
            }
            unsafe { tacky_net_tls_free(p, len) };
        }
        let mut wire = Vec::new();
        while s.wants_write() {
            s.write_tls(&mut wire).unwrap();
        }
        if !wire.is_empty() {
            // SAFETY: live handle, readable bytes.
            assert_eq!(unsafe { tacky_net_tls_feed(t, wire.as_ptr(), wire.len()) }, TACKY_NET_TLS_OK);
        }
        // SAFETY: live handle.
        if unsafe { tacky_net_tls_state(t) } & TACKY_NET_TLS_HANDSHAKING == 0 && !s.is_handshaking() {
            break;
        }
    }
    s.set_buffer_limit(None);
    let chunk = vec![0x5a; 1 << 16];
    let mut left = n;
    while left > 0 {
        let k = left.min(chunk.len());
        s.writer().write_all(&chunk[..k]).unwrap();
        left -= k;
    }
    let mut wire = Vec::new();
    while s.wants_write() {
        s.write_tls(&mut wire).unwrap();
    }
    (t, wire, ca)
}

fn base64_encode(bytes: &[u8]) -> String {
    const A: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::new();
    for c in bytes.chunks(3) {
        let v = (u32::from(c[0]) << 16) | (u32::from(*c.get(1).unwrap_or(&0)) << 8) | u32::from(*c.get(2).unwrap_or(&0));
        for i in 0..4 {
            if i <= c.len() {
                out.push(A[(v >> (18 - 6 * i) & 63) as usize] as char);
            } else {
                out.push('=');
            }
        }
    }
    out
}

/// N04: N bytes of a server's answer fed to the sans-io client in one
/// feed (the Tcl binding feeds 18 KiB; a host of its own may feed what it
/// read), then read out in 16 KiB reads.
#[test]
#[ignore]
fn n04_tls_input_queue() {
    case(
        "N04",
        "sans-io TLS client: a server's answer fed in one feed, then read out in 16 KiB reads -- N = bytes of plaintext in the feed",
        [("small", 18 << 10), ("big", 1 << 20), ("insane", 64 << 20)],
        tls_with_answer,
        |n, (t, wire, ca)| {
            // SAFETY: live handle, readable bytes.
            assert_eq!(unsafe { tacky_net_tls_feed(t, wire.as_ptr(), wire.len()) }, TACKY_NET_TLS_OK);
            let mut buf = vec![0u8; 16 << 10];
            let mut got_all = 0;
            loop {
                let mut got = 0;
                // SAFETY: live handle, writable buffer.
                let rc = unsafe { tacky_net_tls_read(t, buf.as_mut_ptr(), buf.len(), &mut got) };
                if rc != TACKY_NET_TLS_OK {
                    break;
                }
                got_all += got;
            }
            assert_eq!(got_all, n);
            // SAFETY: live handle, destroyed once.
            unsafe { tacky_net_tls_destroy(t) };
            let _ = std::fs::remove_file(ca);
        },
    );
}
