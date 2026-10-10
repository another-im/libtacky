//! With the `oracle` feature, picomemo's ratchet and its HACL* curve
//! arithmetic (tests/picomemo, vendored, ISC) are compiled into the build
//! for the interop tests; the symmetric driver picomemo expects (driver.h)
//! is supplied by the tests themselves in Rust, so no C crypto library is
//! linked; shim.c, ours, gives the tests the sizes of picomemo's structs.
//! omemo2.c, ours, compiles omemo.c a second time as OMEMO 2 (`OMEMO2`),
//! its exported names prefixed `omemo2`, for the OMEMO 2 half of
//! tests/interop.rs.
//! Without the feature this script does nothing.
fn main() {
    println!("cargo:rerun-if-changed=tests/picomemo");
    if std::env::var_os("CARGO_FEATURE_ORACLE").is_none() {
        return;
    }
    #[cfg(feature = "oracle")]
    cc::Build::new()
        .files(["tests/picomemo/omemo.c", "tests/picomemo/omemo2.c", "tests/picomemo/hacl.c", "tests/picomemo/shim.c"])
        .include("tests/picomemo")
        // hacl.c wants glibc's endian.h helpers, which gnu11 exposes; the
        // vendored files are not ours to make warning-clean.
        .std("gnu11")
        .warnings(false)
        .compile("picomemo");
}
