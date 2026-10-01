//! SASL edges: what the mechanism picker refuses, what the `HT-*` client
//! refuses from a server that is not speaking it, and what the credential
//! types keep out of `Debug`.

use tacky_xmpp::auth::{
    Credentials, FastToken, HashedToken, HtBindings, ht_responder, select,
};
use tacky_xmpp::error::Error;
use sasl::client::{Mechanism, MechanismError};
use sasl::common::ChannelBinding;

fn offered(names: &[&str]) -> Vec<String> {
    names.iter().map(|s| s.to_string()).collect()
}

#[test]
fn a_server_offering_only_unknown_mechanisms_is_no_mechanism() {
    let creds = Credentials::new("me", "pw");
    for names in [&["DIGEST-MD5", "X-OAUTH2"][..], &[][..]] {
        match select(&offered(names), &creds, ChannelBinding::None, true) {
            Err(Error::NoMechanism) => {}
            Err(e) => panic!("{names:?}: expected NoMechanism, got {e}"),
            Ok(m) => panic!("{names:?}: expected NoMechanism, got {}", m.name()),
        }
    }
}

/// RFC 5802 §6: a client able to bind that is not offered -PLUS must send
/// `y`, not `n`, so a server that supports binding sees the stripped list
/// for the downgrade it is. The picker used to send `n,,` whenever -PLUS was
/// missing, and a TLS man in the middle with a trusted certificate could
/// strip it undetected.
#[test]
fn scram_without_plus_on_a_bindable_stream_says_y_in_its_gs2_header() {
    let creds = Credentials::new("me", "pw");
    let exporter = || ChannelBinding::TlsExporter(vec![7; 32]);
    let first = |names: &[&str], cb| {
        let mut m = select(&offered(names), &creds, cb, true).unwrap();
        (m.name().to_string(), String::from_utf8(m.initial()).unwrap())
    };
    let (name, msg) = first(&["SCRAM-SHA-256", "PLAIN"], exporter());
    assert_eq!(name, "SCRAM-SHA-256");
    assert!(msg.starts_with("y,,n=me,r="), "{msg}");
    let (name, msg) = first(&["SCRAM-SHA-256-PLUS", "SCRAM-SHA-256"], exporter());
    assert_eq!(name, "SCRAM-SHA-256-PLUS");
    assert!(msg.starts_with("p=tls-exporter,,n=me,r="), "{msg}");
    let (_, msg) = first(&["SCRAM-SHA-256"], ChannelBinding::None);
    assert!(msg.starts_with("n,,n=me,r="), "nothing to bind to: {msg}");
}

#[test]
fn plain_is_taken_under_tls_when_nothing_better_is_offered() {
    let creds = Credentials::new("me", "pw");
    let mut m = select(&offered(&["PLAIN"]), &creds, ChannelBinding::None, true).unwrap();
    assert_eq!(m.name(), "PLAIN");
    assert_eq!(m.initial(), b"\0me\0pw");
}

#[test]
fn a_tls_unique_binding_serves_only_the_uniq_token() {
    let unique = HtBindings {
        channel: ChannelBinding::TlsUnique(vec![7; 12]),
        end_point: None,
        tls12_exporter: None,
    };
    assert_eq!(unique.data_for("HT-SHA-256-UNIQ"), Some(vec![7; 12]));
    // The exporter is a different binding: a -UNIQ stream cannot honour -EXPR.
    assert_eq!(unique.data_for("HT-SHA-256-EXPR"), None);
    // And an exporter stream cannot honour -UNIQ.
    let expr = HtBindings {
        channel: ChannelBinding::TlsExporter(vec![1; 32]),
        end_point: None,
        tls12_exporter: None,
    };
    assert_eq!(expr.data_for("HT-SHA-256-UNIQ"), None);
    // A mechanism outside the family has no binding at all, not an empty one.
    assert_eq!(expr.data_for("SCRAM-SHA-256"), None);
    assert_eq!(expr.data_for("HT-SHA-512-NONE"), None);
}

#[test]
fn hashed_token_refuses_a_challenge_a_premature_success_and_a_short_proof() {
    let mut m = HashedToken::new("HT-SHA-256-NONE", "me", "secret-token", Vec::new());
    assert_eq!(m.name(), "HT-SHA-256-NONE");
    // A success before we said anything proves nothing.
    assert!(matches!(
        m.success(&ht_responder("secret-token", b"")),
        Err(MechanismError::InvalidState)
    ));
    let _ = m.initial();
    // HT is one round: a challenge means the server is speaking another mechanism.
    assert!(matches!(m.response(b"r=abc,s=xyz,i=4096"), Err(MechanismError::InvalidState)));
    // A proof of the wrong length is refused, not compared past its end.
    assert!(matches!(
        m.success(b"short"),
        Err(MechanismError::InvalidSignatureInSuccessResponse)
    ));
    assert!(matches!(m.success(b""), Err(MechanismError::NoSignatureInSuccessResponse)));
    // The right one still passes after all of that.
    assert!(m.success(&ht_responder("secret-token", b"")).is_ok());
}

#[test]
fn hashed_token_cannot_be_built_from_password_credentials() {
    let creds = sasl::common::Credentials::default()
        .with_username("me")
        .with_password("pw");
    assert!(matches!(
        HashedToken::from_credentials(creds),
        Err(MechanismError::InvalidState)
    ));
}

#[test]
fn debug_output_never_carries_a_secret() {
    let mut token = FastToken::new("tok-SECRET-1", "HT-SHA-256-EXPR");
    token.count = Some(3);
    let shown = format!("{token:?}");
    assert!(!shown.contains("tok-SECRET-1"), "{shown}");
    assert!(shown.contains("<redacted>") && shown.contains("HT-SHA-256-EXPR") && shown.contains('3'), "{shown}");

    let mut creds = Credentials::new("alice", "hunter2-SECRET");
    creds.fast_token = Some(token);
    let shown = format!("{creds:?}");
    assert!(!shown.contains("hunter2-SECRET") && !shown.contains("tok-SECRET-1"), "{shown}");
    assert!(shown.contains("alice"), "{shown}");

    let m = HashedToken::new("HT-SHA-256-NONE", "alice", "tok-SECRET-2", vec![9; 4]);
    let shown = format!("{m:?}");
    assert!(!shown.contains("tok-SECRET-2"), "{shown}");
    assert!(shown.contains("alice") && shown.contains("HT-SHA-256-NONE"), "{shown}");
}
