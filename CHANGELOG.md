# Changes

## Unreleased

Rust
- The build image's Rust is 1.99.1 from rustup (rustup-init 1.29.2, pinned
  by checksum; it was Debian's 1.85), with the llvm-tools coverage-rust now
  takes; the Windows image moves from 1.98.1 to 1.99.1. The wasm build keeps
  a second rustup toolchain, 1.85.1 with the wasm32-unknown-emscripten std:
  the newest Rust that links with Debian trixie's emscripten 3.1.69 and
  binaryen 120, which the app's web image builds its worker with.
- The crates' `rust-version` stays 1.85 for that worker (cargo refuses a
  crate whose floor is above its toolchain); tacky-core's lock stays on
  icu 2.1, as icu 2.4 and idna_adapter 1.2.2 need 1.86 to 1.88.
- Every lock file (the four crates' and their fuzz packages', eight) is
  `cargo update`d within semver and that floor, on 1.1.20's: aws-lc-rs
  1.19.0 with aws-lc-sys 0.47.0, tokio 1.54.1, hickory-resolver 0.24.4,
  webpki-roots 1.0.11, log 0.4.35, utf8_iter 1.1.0. The dev-only time
  0.3.55 and rcgen 0.14.10 (with yasna 0.6) are kept past the floor with
  `cargo update --precise`, so RUSTSEC-2026-0009 is retired and only the
  tests need 1.88. `make audit`: no advisory.
- No crate changes major version. Left at theirs: hickory-resolver 0.24
  (0.26 is async-only and reads Android's and Apple's DNS settings through
  their platform APIs) and the RustCrypto 0.10 generation with crypto-bigint
  0.6 (0.7 comes with rand_core 0.10, aes 0.9, sha2 0.11, curve25519-dalek 5
  and the rest; audit.toml keeps both advisories with their reasons).
- What 1.99.1 refuses or warns about, fixed with no behaviour change, all in
  tests and fuzz: explicit reborrows in tacky-omemo's tests/wipe.rs
  (dangerous_implicit_autorefs is deny), a for loop in tacky-crypto's
  tests/consumers.rs, two dead assignments in tacky-core's
  tests/cov_stream.rs, the fuzz package following Writer::stanza's Result.
