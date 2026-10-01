#!/bin/sh
# The build's own suite (deps.mk `test-build`, in floor-test): what the
# makefiles promise about fetching, skipping, pinning and the generated
# headers, checked by running make on scratch trees, dry-running it
# (make -n) or reading its database (make -p), never by building anything.
# Each case is a function named for what it checks; the runner prints
# `ok`/`FAIL` per case and fails when any did.
#
#   sh tests/build/test_build.sh [case ...]
set -u
self=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root" || exit 1
tmp=$(mktemp -d "${TMPDIR:-/tmp}/tacky-build-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
MAKE=${MAKE:-make}
# The suite's makes must not see the caller's command line (build.mk's or the
# gate's trees) through MAKEFLAGS, nor the variables a make exports from its
# command line into the environment (the gate's REQUIRE=1, its target trees):
# each case names what it depends on.
unset MAKEFLAGS MFLAGS MAKELEVEL REQUIRE WASM_TARGET_DIR WASM_PROFILE WASM_OUT WASM_BUILD

# make's database, for a rule's prerequisites, without building anything.
database() { $MAKE -f Makefile -pq __no_such_goal__ "$@" 2>/dev/null; }

test_a_tcl_tarball_that_fails_its_checksum_is_not_kept() {
    d=$tmp/tcl-deps; mkdir -p "$d"
    echo 'not a tarball' > "$tmp/bogus.tar.gz"
    if $MAKE -s -f tcl.mk DEPSDIR="$d" TCL_URL="file://$tmp/bogus.tar.gz" "$d/tcl9.0.3-src.tar.gz" >/dev/null 2>&1; then
        echo "the fetch of a tarball with the wrong checksum succeeded"; return 1; fi
    [ ! -e "$d/tcl9.0.3-src.tar.gz" ] || { echo "the unverified tarball was kept under its name"; return 1; }
    [ ! -e "$d/tcl9.0.3-src.tar.gz.part" ] || { echo "the unverified download was left as .part"; return 1; }
}

test_a_tcl_tarball_that_is_an_http_error_is_not_kept() {
    d=$tmp/tcl-deps-404; mkdir -p "$d"
    if $MAKE -s -f tcl.mk DEPSDIR="$d" TCL_URL="file://$tmp/no-such-file.tar.gz" "$d/tcl9.0.3-src.tar.gz" >/dev/null 2>&1; then
        echo "a failed download succeeded"; return 1; fi
    [ ! -e "$d/tcl9.0.3-src.tar.gz" ] || { echo "a failed download left a tarball"; return 1; }
}

test_a_deps_tarball_that_fails_its_checksum_is_not_kept() {
    d=$tmp/dl; mkdir -p "$d"
    echo 'not opus' > "$tmp/opus.tar.gz"
    if $MAKE -s -f deps.mk MEDIA_DL="$d" OPUS_URL="file://$tmp/opus.tar.gz" "$d/opus-1.6.1.tar.gz" >/dev/null 2>&1; then
        echo "the fetch of opus with the wrong checksum succeeded"; return 1; fi
    [ ! -e "$d/opus-1.6.1.tar.gz" ] && [ ! -e "$d/opus-1.6.1.tar.gz.part" ] || {
        echo "the unverified opus download was kept"; return 1; }
}

test_an_offline_build_names_a_tarball_the_staging_missed() {
    d=$tmp/dl-offline; mkdir -p "$d"
    out=$($MAKE -s -f deps.mk MEDIA_DL="$d" TCL_OFFLINE=1 OPUS_URL="file://$tmp/opus.tar.gz" "$d/opus-1.6.1.tar.gz" 2>&1) && {
        echo "an offline build fetched"; return 1; }
    case $out in *TCL_OFFLINE=1*) ;; *) echo "no named error: $out"; return 1 ;; esac
}

test_the_amalgamation_is_generated_by_the_bundled_tclsh_when_the_machine_has_none() {
    s=$tmp/sqlc
    out=$($MAKE -n TCLSH9=/nonexistent/tclsh9.0 SQLCIPHER_BUILD="$s" "$s/sqlcipher-4.14.0/sqlite3.c" 2>&1)
    line=$(printf '%s\n' "$out" | grep -e '--with-tclsh=')
    case $line in
        *'command -v /nonexistent/'*) echo "configure is handed the missing tclsh: $line"; return 1 ;;
        *'/bin/tclsh9.0)'*) ;;
        *) echo "no configure line naming tcl.mk's tclsh: $line"; return 1 ;;
    esac
}

test_the_daemon_suite_builds_the_daemon_first() {
    database | grep -Eq '^test-tackyd-json:.*\btackyd-json\b' || {
        echo "test-tackyd-json does not depend on tackyd-json"; return 1; }
}

test_a_skipped_suite_passes_and_fails_under_require() {
    out=$($MAKE -s test-media-webrtc WEBRTC_SO=/nonexistent/libtacky_webrtc.so 2>&1) || {
        echo "the skip failed without REQUIRE: $out"; return 1; }
    case $out in skip:*) ;; *) echo "no skip line: $out"; return 1 ;; esac
    if $MAKE -s test-media-webrtc WEBRTC_SO=/nonexistent/libtacky_webrtc.so REQUIRE=1 >/dev/null 2>&1; then
        echo "REQUIRE=1 let the skip pass"; return 1; fi
}

test_the_header_check_refuses_a_cbindgen_of_another_version() {
    printf '#!/bin/sh\necho "cbindgen 0.26.0"\n' > "$tmp/cbindgen"; chmod +x "$tmp/cbindgen"
    if $MAKE -s check-cbindgen CBINDGEN="$tmp/cbindgen" >/dev/null 2>&1; then
        echo "a cbindgen 0.26.0 was accepted"; return 1; fi
    printf '#!/bin/sh\necho "cbindgen 0.29.4"\n' > "$tmp/cbindgen"
    $MAKE -s check-cbindgen CBINDGEN="$tmp/cbindgen" >/dev/null 2>&1 || {
        echo "the pinned cbindgen 0.29.4 was refused"; return 1; }
}

test_the_core_header_check_passes_on_the_checked_in_header() {
    python3 tools/check-core-header.py >/dev/null || { echo "tacky_core.h does not match the Rust"; return 1; }
}

test_the_core_header_check_fails_on_a_parameter_the_rust_lacks() {
    sed 's/int tacky_core_durable(TackyCore \*c);/int tacky_core_durable(TackyCore *c, int extra);/' \
        tacky-core/include/tacky_core.h > "$tmp/tacky_core.h"
    cmp -s "$tmp/tacky_core.h" tacky-core/include/tacky_core.h && { echo "the edit did not apply"; return 1; }
    if python3 tools/check-core-header.py "$tmp/tacky_core.h" tacky-core/src >/dev/null 2>&1; then
        echo "a parameter the Rust lacks passed"; return 1; fi
}

test_the_core_header_check_fails_on_a_function_the_header_lacks() {
    grep -v 'tacky_core_last_error(void);' tacky-core/include/tacky_core.h > "$tmp/tacky_core.h"
    if python3 tools/check-core-header.py "$tmp/tacky_core.h" tacky-core/src >/dev/null 2>&1; then
        echo "a missing prototype passed"; return 1; fi
}

test_floor_clean_removes_an_extension_directory_it_no_longer_builds() {
    mkdir -p "$tmp/ext/tclwuffs" "$tmp/ext/sqlite3"
    out=$($MAKE -n floor-clean EXT_DIR="$tmp/ext" 2>&1)
    printf '%s\n' "$out" | grep -q "rm -rf .*$tmp/ext/tclwuffs/" || {
        echo "floor-clean leaves ext-tcl9/tclwuffs"; return 1; }
}

test_the_load_check_puts_only_built_extensions_on_auto_path() {
    out=$(database | sed -n '/^another-tacky:/,/^$/p')
    printf '%s\n' "$out" | grep -q 'glob -type d' && { echo "the load check globs ext-tcl9/*"; return 1; }
    printf '%s\n' "$out" | grep -qF 'foreach e {$(EXT_NAMES)}' || { echo "the load check names no extensions"; return 1; }
    database | grep -Eq '^EXT_NAMES := sqlite3 ' || { echo "EXT_NAMES is not the list of built extensions"; return 1; }
}

test_every_cargo_build_holds_to_the_lockfile() {
    out=$($MAKE -n -B rust 2>&1 | grep 'cargo build')
    printf '%s\n' "$out" | grep -q -e '--locked' || { echo "cargo build without --locked: $out"; return 1; }
    out=$($MAKE -n -B -f platforms/wasm.mk wasm-toolchain "$(pwd)/_build/wasm/target/wasm32-unknown-emscripten/release/libtacky_core.a" 2>&1 | grep 'rustc')
    printf '%s\n' "$out" | grep -q -e '--locked' || { echo "the wasm core without --locked: $out"; return 1; }
}

test_the_wasm_backend_builds_the_release_rust_core_by_default() {
    out=$($MAKE -n -B -f platforms/wasm.mk "$(pwd)/_build/wasm/target/wasm32-unknown-emscripten/release/libtacky_core.a" 2>&1)
    printf '%s\n' "$out" | grep -q -e '--release' || { echo "no --release: $out"; return 1; }
    out=$($MAKE -n -B -f platforms/wasm.mk WASM_PROFILE=debug "$(pwd)/_build/wasm/target/wasm32-unknown-emscripten/debug/libtacky_core.a" 2>&1)
    printf '%s\n' "$out" | grep -q -e '--release' && { echo "WASM_PROFILE=debug still built release"; return 1; }
    return 0
}

# The cases are read from this file by its absolute path: the cd above
# made a relative $0 point nowhere (the gate's first run found none).
cases=${*:-$(sed -n 's/^\(test_[a-z0-9_]*\)() {$/\1/p' "$self")}
[ -n "$cases" ] || { echo "test-build: no cases found in $self" >&2; exit 1; }
pass=0; fail=0
for c in $cases; do
    if msg=$($c 2>&1); then pass=$((pass + 1)); echo "ok   $c"
    else fail=$((fail + 1)); echo "FAIL $c"; printf '%s\n' "$msg" | sed 's/^/     /'; fi
done
echo "test-build: $pass passed, $fail failed"
[ "$fail" = 0 ]
