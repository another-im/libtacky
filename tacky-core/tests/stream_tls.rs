//! TLS through the stream ABI: certificates refused and reported, pins and
//! exceptions, the channel bindings as the server sees them, and a
//! WebSocket's pings. (The transport cases of the Rust session's
//! tests/tls.rs until 2026-10-07; its STARTTLS, direct TLS, wss and ws
//! cases are in stream_echo.rs.)

mod stream_support;

use std::ffi::c_int;

use stream_support::*;

fn closed_with_cert(c: &Client) -> (CertCopy, c_int, String) {
    let (ev, _) = c.until(|e| matches!(e, Ev::Cert(_) | Ev::Closed(..) | Ev::Open(_)));
    let Ev::Cert(cert) = ev else { panic!("expected CERT, got {ev:?}") };
    match c.next() {
        Ev::Closed(code, reason) => (cert, code, reason),
        e => panic!("expected CLOSED after CERT, got {e:?}"),
    }
}

#[test]
fn an_untrusted_certificate_is_refused_with_its_report() {
    let r = relay::spawn(RelayConfig::echo(Mode::Direct));
    let c = Client::new();
    let mut cfg = Cfg::relay(&r, Mode::Direct, TLS_REQUIRED);
    cfg.ca_pem.clear();
    c.connect(&cfg);
    let (cert, code, _) = closed_with_cert(&c);
    assert_eq!(code, CLOSED_CERT);
    assert_eq!((cert.host.as_str(), cert.reason.as_str()), ("localhost", "self_signed"));
    assert!(!cert.detail.is_empty());
    assert_eq!(hexs(&cert.sha256), hexs(&tacky_core::stream::certtrust::fingerprint(&r.cert_der)));
}

#[test]
fn a_certificate_for_another_name_is_refused() {
    let r = relay::spawn(RelayConfig::echo(Mode::StartTls));
    let c = Client::new();
    let mut cfg = Cfg::relay(&r, Mode::StartTls, TLS_REQUIRED);
    cfg.domain = "chat.example".into();
    c.connect(&cfg);
    let (cert, code, _) = closed_with_cert(&c);
    assert_eq!(code, CLOSED_CERT);
    assert_eq!((cert.host.as_str(), cert.reason.as_str()), ("chat.example", "hostname_mismatch"));
}

#[test]
fn an_expired_certificate_is_refused_as_expired() {
    let r = relay::spawn(RelayConfig { expired: true, ..RelayConfig::echo(Mode::Direct) });
    let c = Client::new();
    c.connect(&Cfg::relay(&r, Mode::Direct, TLS_REQUIRED));
    let (cert, code, _) = closed_with_cert(&c);
    assert_eq!((code, cert.reason.as_str()), (CLOSED_CERT, "expired"));
    assert!(cert.not_after > 0 && cert.not_after < 1_600_000_000, "{}", cert.not_after);
}

#[test]
fn a_wss_certificate_refused_is_reported_the_same_way() {
    let r = relay::spawn(RelayConfig::echo(Mode::Wss));
    let c = Client::new();
    let mut cfg = Cfg::relay(&r, Mode::Wss, TLS_REQUIRED);
    cfg.ca_pem.clear();
    c.connect(&cfg);
    let (cert, code, _) = closed_with_cert(&c);
    assert_eq!((code, cert.reason.as_str()), (CLOSED_CERT, "self_signed"));
}

#[test]
fn a_pinned_certificate_passes_and_is_said_to_be_pinned() {
    let r = relay::spawn(RelayConfig::echo(Mode::Direct));
    let c = Client::new();
    let mut cfg = Cfg::relay(&r, Mode::Direct, TLS_REQUIRED);
    cfg.ca_pem.clear();
    cfg.overrides = vec![("localhost".into(), hexs(&tacky_core::stream::certtrust::fingerprint(&r.cert_der)), 0, String::new())];
    c.connect(&cfg);
    let link = c.expect_open();
    assert!(link.pinned && !link.exception && link.encrypted);
    assert_eq!(link.cert_sha256, tacky_core::stream::certtrust::fingerprint(&r.cert_der));
    c.open_and_read();
}

/// `pinned` says the certificate passed by the user's pin, not that a pin
/// for it exists: one that verifies against the roots passed on its own,
/// and the pin was never asked.
#[test]
fn a_pinned_certificate_that_verifies_anyway_is_not_said_to_be_pinned() {
    let r = relay::spawn(RelayConfig::echo(Mode::Direct));
    let c = Client::new();
    let mut cfg = Cfg::relay(&r, Mode::Direct, TLS_REQUIRED);
    cfg.overrides = vec![("localhost".into(), hexs(&tacky_core::stream::certtrust::fingerprint(&r.cert_der)), 0, String::new())];
    c.connect(&cfg);
    let link = c.expect_open();
    assert!(!link.pinned && !link.exception && link.encrypted, "{link:?}");
}

#[test]
fn an_exception_passes_and_is_said_to_be_one() {
    let r = relay::spawn(RelayConfig::echo(Mode::StartTls));
    let c = Client::new();
    let mut cfg = Cfg::relay(&r, Mode::StartTls, TLS_REQUIRED);
    cfg.ca_pem.clear();
    let fp = hexs(&tacky_core::stream::certtrust::fingerprint(&r.cert_der));
    cfg.overrides = vec![("localhost".into(), String::new(), 4_000_000_000, fp)];
    c.connect(&cfg);
    let link = c.expect_open();
    assert!(link.exception && !link.pinned);
}

/// An exception names the leaf the user was shown: another certificate on
/// its host -- what an attacker in the middle presents -- is refused and
/// reported, the stream closing before anything is said over it.
#[test]
fn an_exception_for_another_certificate_is_refused_and_reported() {
    let r = relay::spawn(RelayConfig::echo(Mode::StartTls));
    let c = Client::new();
    let mut cfg = Cfg::relay(&r, Mode::StartTls, TLS_REQUIRED);
    cfg.ca_pem.clear();
    let shown = hexs(&tacky_core::stream::certtrust::fingerprint(b"the certificate the user was shown"));
    cfg.overrides = vec![("localhost".into(), String::new(), 4_000_000_000, shown)];
    c.connect(&cfg);
    let (cert, code, _) = closed_with_cert(&c);
    assert_eq!(code, CLOSED_CERT);
    assert_eq!(hexs(&cert.sha256), hexs(&tacky_core::stream::certtrust::fingerprint(&r.cert_der)), "the report is of what was presented");
}

/// An exception stored before exceptions named their leaf accepts nothing.
#[test]
fn an_exception_bound_to_no_leaf_excuses_nothing() {
    let r = relay::spawn(RelayConfig::echo(Mode::Direct));
    let c = Client::new();
    let mut cfg = Cfg::relay(&r, Mode::Direct, TLS_REQUIRED);
    cfg.ca_pem.clear();
    cfg.overrides = vec![("localhost".into(), String::new(), 4_000_000_000, String::new())];
    c.connect(&cfg);
    let (_, code, _) = closed_with_cert(&c);
    assert_eq!(code, CLOSED_CERT);
}

#[test]
fn an_exception_that_has_ended_excuses_nothing() {
    let r = relay::spawn(RelayConfig::echo(Mode::Direct));
    let c = Client::new();
    let mut cfg = Cfg::relay(&r, Mode::Direct, TLS_REQUIRED);
    cfg.ca_pem.clear();
    let fp = hexs(&tacky_core::stream::certtrust::fingerprint(&r.cert_der));
    cfg.overrides = vec![("localhost".into(), String::new(), 1_000_000, fp)];
    c.connect(&cfg);
    let (_, code, _) = closed_with_cert(&c);
    assert_eq!(code, CLOSED_CERT);
}

/// The bindings the client hands out are the ones the server computes.
#[test]
fn tls13_gives_the_exporter_and_the_end_point_and_no_tls12_exporter() {
    let (_r, c, link) = echo(Mode::Direct, TLS_REQUIRED);
    assert_eq!(link.tls_version, "TLSv1.3");
    c.open_and_read();
    let exporter = c.binding(1).unwrap();
    let end_point = c.binding(3).unwrap();
    assert_eq!(exporter.len(), 32);
    assert_eq!(c.binding(2), Err(E_UNAVAILABLE));
    assert!(last_error().contains("TLS 1.2"), "{}", last_error());
    c.send_ok(&cmd("binding"));
    let b = c.expect_element();
    assert_eq!(attr(&b, "exporter"), Some(hexs(&exporter).as_str()));
    assert_eq!(attr(&b, "end-point"), Some(hexs(&end_point).as_str()));
}

#[test]
fn tls12_gives_its_exporter_under_extended_master_secret() {
    let r = relay::spawn(RelayConfig { tls12: true, ..RelayConfig::echo(Mode::StartTls) });
    let c = Client::new();
    c.connect(&Cfg::relay(&r, Mode::StartTls, TLS_REQUIRED));
    let link = c.expect_open();
    assert_eq!(link.tls_version, "TLSv1.2");
    c.open_and_read();
    assert_eq!(c.binding(1), Err(E_UNAVAILABLE));
    let e12 = c.binding(2).unwrap();
    c.send_ok(&cmd("binding"));
    let b = c.expect_element();
    assert_eq!(attr(&b, "tls12-exporter"), Some(hexs(&e12).as_str()));
    assert_eq!(attr(&b, "end-point"), Some(hexs(&c.binding(3).unwrap()).as_str()));
}

#[test]
fn a_plain_stream_has_no_binding_and_a_short_buffer_is_told_the_length() {
    let (_r, c, _) = echo(Mode::Plain, TLS_NONE);
    for k in 1..=3 {
        assert_eq!(c.binding(k), Err(E_UNAVAILABLE));
    }
    let (_r2, t, _) = echo(Mode::Direct, TLS_REQUIRED);
    let mut out = [0u8; 4];
    let mut n = 0usize;
    // SAFETY: a live handle; `out` writable for its length.
    let rc = unsafe { tacky_core::ffi::stream::tacky_stream_binding(t.s, 1, out.as_mut_ptr(), out.len(), &mut n) };
    assert_eq!((rc, n, out), (E_LENGTH, 32, [0; 4]));
    // SAFETY: as above.
    assert_eq!(unsafe { tacky_core::ffi::stream::tacky_stream_binding(t.s, 9, out.as_mut_ptr(), 4, &mut n) }, E_ARG);
}

#[test]
fn ws_pings_are_answered_and_are_not_the_stream() {
    let (_r, c, _) = echo(Mode::Wss, TLS_REQUIRED);
    c.open_and_read();
    c.send_ok(&cmd("ping"));
    assert_eq!(c.expect_element().tag, "pinged");
    c.send_ok(&message("after", "x"));
    assert_eq!(attr(&c.expect_element(), "id"), Some("after"));
}

#[test]
fn a_bad_trust_anchor_or_override_is_refused_by_connect() {
    let c = Client::new();
    let mut cfg = Cfg::tcp(5222, TLS_REQUIRED);
    cfg.ca_pem = "not a certificate".into();
    assert_eq!(c.connect(&cfg), E_ARG);
    assert!(last_error().contains("ca_pem"), "{}", last_error());
    let mut cfg = Cfg::tcp(5222, TLS_REQUIRED);
    cfg.overrides = vec![("localhost".into(), "abcd".into(), 0, String::new())];
    assert_eq!(c.connect(&cfg), E_ARG);
    cfg.overrides = vec![("localhost".into(), String::new(), 5, "abcd".into())];
    assert_eq!(c.connect(&cfg), E_ARG);
    cfg.overrides = vec![(String::new(), String::new(), 5, String::new())];
    assert_eq!(c.connect(&cfg), E_ARG);
    // Nothing was started: the handle still takes a good config.
    let r = relay::spawn(RelayConfig::echo(Mode::Plain));
    assert_eq!(c.connect(&Cfg::relay(&r, Mode::Plain, TLS_NONE)), OK);
    c.expect_open();
}

/// Plaintext written right behind `<proceed/>` is never read as the secured
/// stream: the preamble's reader and what it read go with the upgrade. The
/// relay writes the injection in the same write as `<proceed/>`, so the
/// preamble reads both and the handshake that follows is clean: the stream
/// opens, and of everything that arrives on it nothing is the injection.
#[test]
fn plaintext_injected_after_proceed_never_reaches_the_host() {
    let r = relay::spawn(RelayConfig { inject: true, ..RelayConfig::echo(Mode::StartTls) });
    let c = Client::new();
    c.connect(&Cfg::relay(&r, Mode::StartTls, TLS_REQUIRED));
    let (ev, before) = c.until(|e| matches!(e, Ev::Open(_) | Ev::Closed(..)));
    let Ev::Open(link) = ev else { panic!("the stream did not open: {ev:?} after {before:?}") };
    assert!(link.encrypted);
    c.open_and_read();
    c.send_ok(&message("mine", "x"));
    let (m, skipped) = c.until(|e| matches!(e, Ev::Element(_)));
    let Ev::Element(m) = m else { unreachable!() };
    assert_eq!(attr(&m, "id"), Some("mine"), "the first element after the features is the echo");
    let injected = |e: &Ev| matches!(e, Ev::Element(n) if attr(n, "id") == Some("injected"));
    assert!(!skipped.iter().any(injected), "{skipped:?}");
    let trace_in = |e: &Ev| matches!(e, Ev::Trace(0, t) if t.contains("injected"));
    assert!(before.iter().any(trace_in), "the injection was not even in the preamble's trace: {before:?}");
}
