//! Refuses a build of this crate that is optimised or in the release
//! profile with the `fast-kdf` or the `test-kdf` feature on (review of
//! tacky-crypto and tacky-keyring, 2026-10-07, S4; `test-kdf`, which takes
//! the parameters from the environment, since 2026-11-03).
//!
//! `fast-kdf` cuts Argon2id to 8 MiB and one pass for the short test suite,
//! and every slot a build writes records the parameters it used, so a
//! shipped build with it would leave PIN slots that cost an offline guesser
//! a tenth of what they should. The `compile_error!` in src/keyring.rs keys
//! on `debug_assertions`, which a release profile with
//! `debug-assertions = true` or `RUSTFLAGS="-C debug-assertions"` turns
//! back on; what cargo tells a build script about the profile does not
//! change with either. tests/build/test_build.sh runs both builds and
//! expects this refusal from each.

fn main() {
    println!("cargo::rerun-if-changed=build.rs");
    let feature = if std::env::var_os("CARGO_FEATURE_FAST_KDF").is_some() {
        "fast-kdf"
    } else if std::env::var_os("CARGO_FEATURE_TEST_KDF").is_some() {
        "test-kdf"
    } else {
        return;
    };
    let profile = std::env::var("PROFILE").unwrap_or_default();
    let opt_level = std::env::var("OPT_LEVEL").unwrap_or_default();
    if profile == "release" || opt_level != "0" {
        eprintln!(
            "tacky-keyring: the {feature} feature weakens the key derivation and exists for the test suites alone; \
             it is refused in a release or optimised build (profile {profile}, opt-level {opt_level})"
        );
        std::process::exit(1);
    }
}
