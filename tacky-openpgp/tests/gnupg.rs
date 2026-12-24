//! tacky_openpgp against GnuPG, the OpenPGP of the XEP-0373/0374
//! and XEP-0027 clients (Gajim's python-gnupg, Dino's and Profanity's
//! gpgme): run when a `gpg` (2.1 or later) is on PATH, else every case says
//! so on stderr and passes (`TACKY_REQUIRE_GPG=1` makes a missing gpg a
//! failure). Each case has a GNUPGHOME of its own. The build image has no
//! gpg; run them in one that does, e.g. an image `FROM libtacky-build:linux`
//! with `apt-get install gnupg gpg-agent`, `TACKY_REQUIRE_GPG=1 cargo test
//! --manifest-path tacky-openpgp/Cargo.toml --test gnupg` (2026-11-18:
//! green against GnuPG 2.4.7, Debian trixie).
//!
//! - our key (keygen: v4 Ed25519 + Cv25519) imports into gpg, public and
//!   secret, and gpg encrypts to it;
//! - [`Format::V1`]: gpg decrypts it (exit 0) and verifies our signature
//!   (GOODSIG, VALIDSIG); Auto to a gpg-made key (which advertises no
//!   SEIPDv2) is SEIPDv1 too and opens, but its anonymous PKESKs make gpg
//!   exit 2 after trying its key on the other recipient's;
//! - V1 to our own key alone (the companion's relays): gpg holding that
//!   key decrypts it;
//! - gpg's signed message to our key: we decrypt it and verify gpg's key;
//! - a gpg key whose primary only certifies, with a signing subkey: both
//!   ways, gpg reads what we sign with it and we what gpg does.
use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};

use tacky_openpgp::{self as openpgp, Format};

static N: AtomicUsize = AtomicUsize::new(0);

struct Gpg {
    home: PathBuf,
}

impl Drop for Gpg {
    fn drop(&mut self) {
        let _ = Command::new("gpgconf").arg("--homedir").arg(&self.home).args(["--kill", "all"]).status();
        let _ = std::fs::remove_dir_all(&self.home);
    }
}

fn have_gpg() -> bool {
    let ok = Command::new("gpg").arg("--version").stdout(Stdio::null()).stderr(Stdio::null()).status().is_ok_and(|s| s.success());
    if !ok {
        assert!(std::env::var("TACKY_REQUIRE_GPG").as_deref() != Ok("1"), "TACKY_REQUIRE_GPG=1 and no gpg on PATH");
        eprintln!("SKIPPED: no gpg on PATH (the GnuPG interop cases need gnupg 2.1+)");
    }
    ok
}

impl Gpg {
    fn new() -> Gpg {
        // Short: gpg-agent's socket lives under it.
        let home = PathBuf::from(format!("/tmp/tg{}-{}", std::process::id(), N.fetch_add(1, Ordering::SeqCst)));
        let _ = std::fs::remove_dir_all(&home);
        std::fs::create_dir_all(&home).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&home, std::fs::Permissions::from_mode(0o700)).unwrap();
        }
        Gpg { home }
    }

    /// gpg ARGS with STDIN: (success, stdout, stderr + status lines).
    fn run(&self, args: &[&str], stdin: &[u8]) -> (bool, Vec<u8>, String) {
        let mut c = Command::new("gpg")
            .arg("--homedir")
            .arg(&self.home)
            .args(["--batch", "--yes", "--no-tty", "--pinentry-mode", "loopback", "--passphrase", "", "--status-fd", "2"])
            .args(["--trust-model", "always"])
            .args(args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .expect("gpg runs");
        c.stdin.take().unwrap().write_all(stdin).unwrap();
        let o = c.wait_with_output().unwrap();
        (o.status.success(), o.stdout, String::from_utf8_lossy(&o.stderr).into_owned())
    }

    fn must(&self, args: &[&str], stdin: &[u8]) -> Vec<u8> {
        let (ok, out, err) = self.run(args, stdin);
        assert!(ok, "gpg {args:?} failed:\n{err}");
        out
    }

    /// A gpg-made key (gpg's default: Ed25519 + Cv25519 in 2.4): {fpr, public}.
    fn keygen(&self, uid: &str) -> (String, Vec<u8>) {
        self.must(&["--quick-gen-key", uid, "default", "default", "never"], b"");
        let out = String::from_utf8(self.must(&["--with-colons", "--list-keys", uid], b"")).unwrap();
        let fpr = out.lines().find(|l| l.starts_with("fpr:")).unwrap().split(':').nth(9).unwrap().to_string();
        (fpr.clone(), self.must(&["--export", &fpr], b""))
    }
}

#[test]
fn our_key_imports_and_gpg_encrypts_to_it() {
    if !have_gpg() {
        return;
    }
    let g = Gpg::new();
    let a = openpgp::keygen("Ann", "ann@example.org").unwrap();
    g.must(&["--import"], &a.public);
    let list = String::from_utf8(g.must(&["--with-colons", "--list-keys", &a.fpr], b"")).unwrap();
    assert!(list.lines().any(|l| l.starts_with("sub:") && l.split(':').nth(3) == Some("18")), "{list}");
    let msg = g.must(&["--encrypt", "--recipient", &a.fpr], b"to ann from gpg");
    let d = openpgp::decrypt(&msg, &a.secret, b"", &[], 0).unwrap();
    assert_eq!(&d.plain[..], b"to ann from gpg");
    // And the secret key imports too (XEP-0373 5: another client takes it).
    let (ok, _, err) = g.run(&["--import"], &a.secret);
    assert!(ok, "secret import: {err}");
    assert!(err.contains("IMPORT_OK"), "{err}");
}

#[test]
fn gpg_reads_v1_and_verifies_our_signature() {
    if !have_gpg() {
        return;
    }
    let g = Gpg::new();
    let (gfpr, gpub) = g.keygen("Gee <gee@example.net>");
    let a = openpgp::keygen("Ann", "ann@example.org").unwrap();
    g.must(&["--import"], &a.public);
    for format in [Format::V1, Format::Auto] {
        let m = openpgp::encrypt_format(b"hello gpg", &[&gpub, &a.public], Some((&a.secret, b"")), true, format).unwrap();
        let (ok, out, err) = g.run(&["--decrypt"], &m);
        // Auto's PKESKs are anonymous (chatmail's): gpg tries its secret
        // key on each, opens the message, and still exits 2 for the one it
        // could not -- what V1's named PKESKs are for.
        assert!(ok || format == Format::Auto, "{format:?}: gpg --decrypt failed:\n{err}");
        assert!(err.contains("GOODMDC") && err.contains("DECRYPTION_OKAY"), "{format:?}:\n{err}");
        assert_eq!(out, b"hello gpg");
        assert!(err.contains(&format!("VALIDSIG {}", a.fpr)), "{format:?}: no VALIDSIG of ours:\n{err}");
        assert!(err.contains("GOODSIG"), "{format:?}:\n{err}");
        // armored too (XEP-0027 carries armor)
        let armored = openpgp::armor(&m).unwrap();
        assert_eq!(g.run(&["--decrypt"], armored.as_bytes()).1, b"hello gpg");
    }
    assert_eq!(gfpr.len(), 40);
}

#[test]
fn gpg_with_our_key_reads_a_v1_message_to_it_alone() {
    if !have_gpg() {
        return;
    }
    // The companion's relay: to the user's own key only, which advertises
    // SEIPDv2 (Auto would write v2); V1 is what a gpg client holding the
    // same key opens.
    let g = Gpg::new();
    let a = openpgp::keygen("", "ann@example.org").unwrap();
    g.must(&["--import"], &a.secret);
    let m = openpgp::encrypt_format(b"<signcrypt/>", &[&a.public], Some((&a.secret, b"")), false, Format::V1).unwrap();
    let (ok, out, err) = g.run(&["--decrypt"], &m);
    assert!(ok, "{err}");
    assert_eq!(out, b"<signcrypt/>");
    assert!(err.contains(&format!("VALIDSIG {}", a.fpr)), "{err}");
    let v2 = openpgp::encrypt_format(b"x", &[&a.public], None, false, Format::Auto).unwrap();
    let (ok2, _, _) = g.run(&["--decrypt"], &v2);
    eprintln!("gpg on a SEIPDv2 message to our key: {}", if ok2 { "read" } else { "refused (why -format v1)" });
}

#[test]
fn we_read_gpgs_signed_message() {
    if !have_gpg() {
        return;
    }
    let g = Gpg::new();
    let (gfpr, gpub) = g.keygen("Gee <gee@example.net>");
    let a = openpgp::keygen("Ann", "ann@example.org").unwrap();
    g.must(&["--import"], &a.public);
    let m = g.must(&["--sign", "--encrypt", "--local-user", &gfpr, "--recipient", &a.fpr], b"signed by gee");
    let d = openpgp::decrypt(&m, &a.secret, b"", &[&gpub], 0).unwrap();
    assert_eq!(&d.plain[..], b"signed by gee");
    assert!(d.valid);
    assert_eq!(d.signed_by, gfpr);
    // armored, as XEP-0027 hands it over
    let am = g.must(&["--armor", "--sign", "--encrypt", "--local-user", &gfpr, "--recipient", &a.fpr], b"armored");
    let d = openpgp::decrypt(&am, &a.secret, b"", &[&gpub], 0).unwrap();
    assert_eq!(&d.plain[..], b"armored");
    assert!(d.valid);
}

#[test]
fn a_gpg_key_whose_primary_only_certifies_signs_both_ways() {
    if !have_gpg() {
        return;
    }
    let g = Gpg::new();
    g.must(&["--quick-generate-key", "Gee <gee@example.net>", "ed25519", "cert", "0"], b"");
    let list = String::from_utf8(g.must(&["--with-colons", "--list-keys", "gee@example.net"], b"")).unwrap();
    let fpr = list.lines().find(|l| l.starts_with("fpr:")).unwrap().split(':').nth(9).unwrap().to_string();
    g.must(&["--quick-add-key", &fpr, "ed25519", "sign", "0"], b"");
    g.must(&["--quick-add-key", &fpr, "cv25519", "encr", "0"], b"");
    let public = g.must(&["--export", &fpr], b"");
    let secret = g.must(&["--export-secret-keys", &fpr], b"");
    let a = openpgp::keygen("", "ann@example.org").unwrap();
    g.must(&["--import"], &a.public);
    // gpg's message, read here.
    let m = g.must(&["--sign", "--encrypt", "--local-user", &fpr, "--recipient", &a.fpr], b"by gpg");
    let d = openpgp::decrypt(&m, &a.secret, b"", &[&public], 0).unwrap();
    assert_eq!((d.valid, &d.signed_by, &d.plain[..]), (true, &fpr, &b"by gpg"[..]));
    // Ours with the same key, read by gpg: a message and a detached one.
    let m = openpgp::encrypt_format(b"by us", &[&public], Some((&secret, b"")), false, Format::V1).unwrap();
    let (ok, out, err) = g.run(&["--decrypt"], &m);
    assert!(ok, "{err}");
    assert_eq!(out, b"by us");
    // VALIDSIG names the subkey first and the primary key last.
    let valid = err.lines().find(|l| l.contains("VALIDSIG")).unwrap_or_else(|| panic!("no VALIDSIG:\n{err}"));
    assert!(valid.ends_with(&fpr) && !valid.contains(&format!("VALIDSIG {fpr}")), "{valid}");
    let sig = g.home.join("detached.sig");
    std::fs::write(&sig, openpgp::sign(b"data", &secret, b"").unwrap()).unwrap();
    let (ok, _, err) = g.run(&["--verify", sig.to_str().unwrap(), "-"], b"data");
    assert!(ok && err.contains("GOODSIG"), "{err}");
}
