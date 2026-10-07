//! A benchmark rather than a test, so it is ignored: run it by hand when
//! retuning [`tacky_keyring::ARGON2`] on new hardware.

/// `cargo test --release -p tacky-keyring --test argon2_grid -- --ignored --nocapture`
/// prints how long one derivation takes at a few settings. The public
/// [`tacky_keyring::argon2id`] derives exactly as a slot does, and every
/// setting here is within the bounds it checks.
#[test]
#[ignore]
fn argon2_parameter_grid() {
    for (m_mib, t) in [(32, 2), (32, 3), (64, 2), (64, 3), (128, 2), (128, 3)] {
        let start = std::time::Instant::now();
        tacky_keyring::argon2id(b"482913", &[0u8; 16], m_mib * 1024, t, 1).expect("within the bounds");
        println!("m={m_mib} MiB t={t}: {:?}", start.elapsed());
    }
}
