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
unset MAKEFLAGS MFLAGS MAKELEVEL REQUIRE WASM WASM_BUILT WASM_TARGET_DIR WASM_PROFILE WASM_OUT WASM_BUILD \
    MEDIA_BACKEND MEDIA_BACKENDS TACKY_MEDIA_DIR TACKY_MEDIA_BUILD TACKY_MEDIA_DL \
    WITH_OMEMO WITH_OLM WITH_OTR WITH_MTPROTO WITH_LIVEKIT WITH_MATRIXRTC WITH_OPENPGP WITH_CHATMAIL WITH_MLS

# The pinned SQLCipher release, read from deps.mk, so a bump cannot leave a
# case naming a tarball no rule makes (which fails for another reason and
# passes a case that expects a failure).
SQLCIPHER_VER=$(sed -n 's/^SQLCIPHER_VER *:= *//p' deps.mk)

# make's database, for a rule's prerequisites, without building anything.
# Every protocol on unless a case says otherwise, whatever protocols.mk's
# defaults (a later word of the command line wins).
ALL="WITH_OLM=1 WITH_OTR=1 WITH_MTPROTO=1 WITH_LIVEKIT=1 WITH_OPENPGP=1"
database() { $MAKE -f Makefile -pq __no_such_goal__ $ALL "$@" 2>/dev/null; }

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
    echo 'not sqlcipher' > "$tmp/sqlcipher.tar.gz"
    if out=$($MAKE -s -f deps.mk SQLCIPHER_BUILD="$d" SQLCIPHER_URL="file://$tmp/sqlcipher.tar.gz" "$d/sqlcipher-$SQLCIPHER_VER.tar.gz" 2>&1); then
        echo "the fetch of sqlcipher with the wrong checksum succeeded"; return 1; fi
    case $out in *'did NOT match'*) ;; *) echo "the fetch failed, but not on the checksum: $out"; return 1 ;; esac
    [ ! -e "$d/sqlcipher-$SQLCIPHER_VER.tar.gz" ] && [ ! -e "$d/sqlcipher-$SQLCIPHER_VER.tar.gz.part" ] || {
        echo "the unverified sqlcipher download was kept"; return 1; }
}

test_an_offline_build_names_a_tarball_the_staging_missed() {
    d=$tmp/dl-offline; mkdir -p "$d"
    out=$($MAKE -s -f deps.mk SQLCIPHER_BUILD="$d" TCL_OFFLINE=1 SQLCIPHER_URL="file://$tmp/sqlcipher.tar.gz" "$d/sqlcipher-$SQLCIPHER_VER.tar.gz" 2>&1) && {
        echo "an offline build fetched"; return 1; }
    case $out in *TCL_OFFLINE=1*) ;; *) echo "no named error: $out"; return 1 ;; esac
}

# MEDIA_BACKEND (deps.mk): one native media backend per build, never both.
test_the_media_backend_is_webrtc_by_default_and_builds_nothing_of_datachannel() {
    db=$(database)
    printf '%s\n' "$db" | grep -Eq '^media: webrtc *$' || {
        echo "media is not webrtc alone: $(printf '%s\n' "$db" | grep '^media:')"; return 1; }
    printf '%s\n' "$db" | grep -Eq '^floor-test:.*\btest-media-webrtc\b' || {
        echo "floor-test lacks test-media-webrtc"; return 1; }
    if printf '%s\n' "$db" | grep -Eq '^floor-test:.*\btest-media( |$)'; then
        echo "a webrtc build runs datachannel's test-media"; return 1; fi
}

test_a_datachannel_build_builds_datachannel_alone() {
    db=$(database MEDIA_BACKEND=datachannel TACKY_MEDIA_DIR="$tmp/tacky-media")
    printf '%s\n' "$db" | grep -Eq '^media: tacky-media *$' || {
        echo "media is not tacky-media alone: $(printf '%s\n' "$db" | grep '^media:')"; return 1; }
    printf '%s\n' "$db" | grep -Eq '^floor-test:.*\btest-media( |$)' || {
        echo "floor-test lacks test-media"; return 1; }
    if printf '%s\n' "$db" | grep -Eq '^floor-test:.*\btest-media-webrtc\b'; then
        echo "a datachannel build runs the webrtc suite"; return 1; fi
}

test_the_datachannel_build_installs_libtackymedia_with_the_tree_s_libressl_then_links_the_binding() {
    # The sub-make installs libtackymedia with the tree's LibreSSL prefix and
    # no Tcl (tacky-media is C alone), into its stage; the one
    # binding, ext/media, is compiled against the staged tacky_media.h
    # with the machine's Tcl stub library and linked against the staged
    # library, into _build/ext/media beside it. A dry run (make -n)
    # prints the recipe; the checkout check needs a Makefile to find.
    n=$tmp/tacky-media-fake; mkdir -p "$n"; printf 'install:\n' > "$n/Makefile"
    out=$($MAKE -n -s -f deps.mk MEDIA_BACKEND=datachannel TACKY_MEDIA_DIR="$n" \
        LIBRESSL_BUILD="$tmp/ssl" -o "$tmp/ssl/prefix/lib/libssl.a" TCL9_STUB=/x/libtclstub.a JOBS=3 tacky-media 2>&1) || {
        echo "tacky-media failed: $out"; return 1; }
    sub=$(printf '%s\n' "$out" | grep -E "^make -C $n ")
    case $sub in
        *"LIBRESSL_PREFIX=$tmp/ssl/prefix"*"JOBS=3"*"install PREFIX=$root/_build/tacky-media/stage"*) ;;
        *) echo "libtackymedia was not installed as the interface says: $out"; return 1 ;;
    esac
    case $sub in
        *TCL*) echo "the sub-make names Tcl: $sub"; return 1 ;;
    esac
    # The compile is one recipe line continued over three.
    cc=$(printf '%s\n' "$out" | sed -e ':a' -e '/\\$/N; s/\\\n//; ta' | grep -E "media\.c")
    for want in "-I$root/_build/tacky-media/stage/include" "-o ./_build/ext/media/tackymedia.so" \
                "-L$root/_build/tacky-media/stage/lib -ltackymedia" "/x/libtclstub.a" '$ORIGIN'; do
        case $cc in *"$want"*) ;; *) echo "the binding's compile lacks $want: $cc"; return 1 ;; esac
    done
}

test_a_webrtc_build_builds_the_webrtc_lane_and_a_binding_that_links_none() {
    # tacky-media's webrtc and webrtc-verify through its own make,
    # the prebuilt under the tree's _build/webrtc/<its release>; the library
    # copied to WEBRTC_SO; the binding compiled with no implementation
    # linked in. A dry run, over a stand-in for the media Makefile (make -n
    # runs a recipe that calls $(MAKE)).
    n=$tmp/tacky-media-fake; mkdir -p "$n"; printf 'webrtc:\nwebrtc-verify:\n' > "$n/Makefile"
    out=$($MAKE -n -s -f deps.mk TACKY_MEDIA_DIR="$n" TCL9_STUB=/x/libtclstub.a webrtc 2>&1) || {
        echo "webrtc failed: $out"; return 1; }
    case $(printf '%s\n' "$out" | grep -E "^make -C $n .* webrtc$") in
        *"WEBRTC_PREBUILT=$root/_build/webrtc/\$(WEBRTC_RELEASE)"*) ;;
        *) echo "the webrtc lane is not called with the tree's prebuilt: $out"; return 1 ;;
    esac
    printf '%s\n' "$out" | grep -q "cp -f $root/_build/tacky-media/webrtc/libtackymedia_webrtc.so ./dist/libtackymedia_webrtc.so" || {
        echo "the library is not copied to dist/: $out"; return 1; }
    cc=$(printf '%s\n' "$out" | sed -e ':a' -e '/\\$/N; s/\\\n//; ta' | grep -E "media\.c")
    case $cc in *-DTACKYMEDIA_NO_LINKED*"-I$n/include"*) ;; *) echo "the binding links an implementation: $cc"; return 1 ;; esac
    case $cc in *-ltackymedia*) echo "the binding links libtackymedia: $cc"; return 1 ;; esac
}

test_a_datachannel_build_without_the_checkout_names_the_command() {
    out=$($MAKE -s -f deps.mk MEDIA_BACKEND=datachannel TACKY_DIR="$tmp/no-checkout" tacky-media-checkout 2>&1) && {
        echo "a missing libdatachannel checkout passed"; return 1; }
    case $out in *"git submodule update --init --recursive tacky-media/third_party/libdatachannel"*) ;;
        *) echo "no command named: $out"; return 1 ;; esac
}

test_naming_two_media_backends_is_an_error_that_names_the_three() {
    out=$($MAKE -s -f deps.mk MEDIA_BACKEND="webrtc datachannel" help 2>&1) && {
        echo "two backends were taken"; return 1; }
    case $out in *"webrtc, datachannel or none"*) ;; *) echo "no list of the three: $out"; return 1 ;; esac
    out=$($MAKE -s -f deps.mk MEDIA_BACKEND=nanortc help 2>&1) && {
        echo "MEDIA_BACKEND=nanortc was taken"; return 1; }
    case $out in *"webrtc, datachannel or none"*) ;; *) echo "no list of the three: $out"; return 1 ;; esac
}

# The datachannel backend's earlier values (deps.mk's MEDIA_BACKEND_OLD) are
# read as datachannel, with a warning, for one release.
test_the_old_media_backend_values_are_read_as_datachannel() {
    for old in fartc another-rtc; do
        out=$($MAKE -f Makefile -pq __no_such_goal__ MEDIA_BACKEND=$old TACKY_MEDIA_DIR="$tmp/tacky-media" 2>&1)
        case $out in *"MEDIA_BACKEND=$old is MEDIA_BACKEND=datachannel"*) ;;
            *) echo "no warning for $old"; return 1 ;; esac
        printf '%s\n' "$out" | grep -Eq '^media: tacky-media *$' || {
            echo "MEDIA_BACKEND=$old is not datachannel"; return 1; }
    done
}

test_the_old_media_backends_list_is_refused_with_two_and_read_with_one() {
    out=$($MAKE -s -f deps.mk MEDIA_BACKENDS="datachannel webrtc" help 2>&1) && {
        echo "MEDIA_BACKENDS with both was taken"; return 1; }
    case $out in *"never both"*) ;; *) echo "the error does not explain: $out"; return 1 ;; esac
    out=$($MAKE -f Makefile -pq __no_such_goal__ MEDIA_BACKENDS=datachannel 2>&1)
    case $out in *"MEDIA_BACKENDS=datachannel is MEDIA_BACKEND=datachannel"*) ;; *) echo "no warning"; return 1 ;; esac
    printf '%s\n' "$out" | grep -Eq '^media: tacky-media *$' || {
        echo "MEDIA_BACKENDS=datachannel is not datachannel"; return 1; }
}

# LibreSSL is pinned five times (deps.mk, the three cross builds and
# tacky-media's own Makefile): a bump of deps.mk alone left the Windows and
# Android archives on the old release (the review of PR #32).
test_every_libressl_pin_names_deps_mk_s_release_checksum_and_host() {
    pin() { sed -n "s/^$1 *[?:]= *//p" "$2"; }
    ver=$(pin LIBRESSL_VER deps.mk); sum=$(pin LIBRESSL_SHA256 deps.mk)
    host=$(grep -o 'https://[^/]*/pub/OpenBSD/LibreSSL/' deps.mk | sort -u)
    [ -n "$ver" ] && [ -n "$sum" ] && [ "$(printf '%s\n' "$host" | wc -l)" = 1 ] || {
        echo "deps.mk's pin is not read: '$ver' '$sum' '$host'"; return 1; }
    for f in platforms/android.mk platforms/ios.mk platforms/windows.mk tacky-media/Makefile; do
        [ "$(pin LIBRESSL_VER $f)" = "$ver" ] || { echo "$f pins LibreSSL $(pin LIBRESSL_VER $f), deps.mk $ver"; return 1; }
        [ "$(pin LIBRESSL_SHA256 $f)" = "$sum" ] || { echo "$f's LibreSSL checksum is not deps.mk's"; return 1; }
        other=$(grep -o 'https://[^/]*/pub/OpenBSD/LibreSSL/' $f | grep -v -x -F "$host")
        [ -z "$other" ] || { echo "$f fetches LibreSSL from $other, deps.mk from $host"; return 1; }
    done
}

# A LibreSSL bump in a warm tree: the CMake tree configured for the old
# release refused the new source, so the rule removes it with the source.
test_a_libressl_rebuild_removes_the_cmake_tree_of_the_release_before() {
    b=$tmp/ssl
    out=$($MAKE -n LIBRESSL_BUILD="$b" "$b/prefix/lib/libssl.a" 2>&1)
    printf '%s\n' "$out" | grep -q -e "^rm -rf .*$b/build\( \|\$\)" || {
        echo "the rebuild keeps $b/build: $(printf '%s\n' "$out" | grep -e '^rm -rf' | head -2)"; return 1; }
}

test_the_amalgamation_is_generated_by_the_bundled_tclsh_when_the_machine_has_none() {
    s=$tmp/sqlc
    out=$($MAKE -n TCLSH9=/nonexistent/tclsh9.0 SQLCIPHER_BUILD="$s" "$s/sqlcipher-$SQLCIPHER_VER/sqlite3.c" 2>&1)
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

test_the_daemon_is_a_host_of_the_shipped_archive() {
    database | grep -Eq '^dist/tackyd-json: .*/tackyd\.o dist/libtacky\.a$' || {
        echo "dist/tackyd-json is not embed/tackyd.c linked with dist/libtacky.a"; return 1; }
}

test_a_skipped_suite_passes_and_fails_under_require() {
    out=$($MAKE -s test-media-webrtc WEBRTC_SO=/nonexistent/libtackymedia_webrtc.so 2>&1) || {
        echo "the skip failed without REQUIRE: $out"; return 1; }
    case $out in skip:*) ;; *) echo "no skip line: $out"; return 1 ;; esac
    if $MAKE -s test-media-webrtc WEBRTC_SO=/nonexistent/libtackymedia_webrtc.so REQUIRE=1 >/dev/null 2>&1; then
        echo "REQUIRE=1 let the skip pass"; return 1; fi
}

# A library calling _dl_find_object asks for GLIBC_2.35, as the webrtc
# library did when it carried EL9's static libgcc_eh.a; one calling puts asks
# for nothing above 2.2.5.
glibc_probe_libs() {
    mkdir -p "$tmp/new/webrtc" "$tmp/old/webrtc"
    printf '#define _GNU_SOURCE\n#include <dlfcn.h>\nint tacky_media_probe(void *pc) { struct dl_find_object o; return _dl_find_object(pc, &o); }\n' \
        > "$tmp/new.c"
    printf '#include <stdio.h>\nint tacky_media_probe(void) { return puts("x"); }\n' > "$tmp/old.c"
    cc -shared -fPIC -o "$tmp/new/webrtc/libtackymedia_webrtc.so" "$tmp/new.c" &&
        cc -shared -fPIC -o "$tmp/old/webrtc/libtackymedia_webrtc.so" "$tmp/old.c"
}

test_an_el9_webrtc_library_needing_glibc_2_35_fails_the_media_suite() {
    glibc_probe_libs || { echo "the probe libraries did not build"; return 1; }
    if out=$($MAKE -s test-media-webrtc WEBRTC_EL9_SO="$tmp/new/webrtc/libtackymedia_webrtc.so" \
            WEBRTC_SO=/nonexistent/libtackymedia_webrtc.so 2>&1); then
        echo "a GLIBC_2.35 library passed: $out"; return 1; fi
    case $out in *GLIBC_2.35*) ;; *) echo "the refusal does not name GLIBC_2.35: $out"; return 1 ;; esac
    $MAKE -s test-media-webrtc WEBRTC_EL9_SO="$tmp/old/webrtc/libtackymedia_webrtc.so" \
        WEBRTC_SO=/nonexistent/libtackymedia_webrtc.so >/dev/null 2>&1 || {
        echo "a GLIBC_2.2.5 library was refused"; return 1; }
}

test_webrtc_verify_refuses_a_glibc_floor_above_its_maximum() {
    glibc_probe_libs || { echo "the probe libraries did not build"; return 1; }
    if out=$($MAKE -s -C tacky-media webrtc-verify BUILD_DIR="$tmp/new" WEBRTC_GLIBC_MAX=2.34 2>&1); then
        echo "a GLIBC_2.35 library passed: $out"; return 1; fi
    case $out in *"_dl_find_object (GLIBC_2.35)"*) ;; *) echo "the refusal does not name the symbol: $out"; return 1 ;; esac
    $MAKE -s -C tacky-media webrtc-verify BUILD_DIR="$tmp/old" WEBRTC_GLIBC_MAX=2.34 >/dev/null 2>&1 || {
        echo "a GLIBC_2.2.5 library was refused"; return 1; }
}

# The release's glibc floor (tools/release/glibc-floor.sh, issue #127): a
# shared object or an archive asking for a newer glibc is refused by symbol,
# the archive by all its objects.
test_the_release_refuses_a_file_above_the_glibc_floor() {
    glibc_probe_libs || { echo "the probe libraries did not build"; return 1; }
    for k in old new; do
        cc -fPIC -c -o "$tmp/$k.o" "$tmp/$k.c" && rm -f "$tmp/$k.a" && ar rcs "$tmp/$k.a" "$tmp/$k.o" || return 1
    done
    for f in "$tmp/new/webrtc/libtackymedia_webrtc.so" "$tmp/new.a"; do
        if out=$(tools/release/glibc-floor.sh 2.34 "$tmp/old.a" "$f" 2>&1); then echo "$f passed: $out"; return 1; fi
        case $out in *"_dl_find_object (GLIBC_2.35)"*) ;; *) echo "the refusal does not name the symbol: $out"; return 1 ;; esac
    done
    out=$(tools/release/glibc-floor.sh 2.34 "$tmp/old/webrtc/libtackymedia_webrtc.so" "$tmp/old.a" 2>&1) || {
        echo "GLIBC_2.2.5 files were refused: $out"; return 1; }
    if out=$(tools/release/glibc-floor.sh 2.34 2>&1); then echo "no file to check passed: $out"; return 1; fi
    database | grep -Eq '^release:.*\brelease-glibc\b' || { echo "make release does not check the floor"; return 1; }
}

# `make release` outside: whatever else was asked and the browser backend in
# the linux image, then the packages in the EL9 one.
test_make_release_builds_the_linux_files_in_the_el9_image() {
    out=$($MAKE -n IN_CONTAINER= HOST= release vendor 2>&1) || { echo "$out"; return 1; }
    runs=$(printf '%s\n' "$out" | sed -n 's/^docker\/run\.sh \(el9 \)\{0,1\}docker\/in-image\.sh \([a-z-]*\) .*/\1\2/p' | tr '\n' ',')
    [ "$runs" = "vendor,release-wasm,el9 release," ] || { echo "the runs are '$runs': $out"; return 1; }
    out=$($MAKE -n IN_CONTAINER= HOST= release WASM=0 2>&1)
    case $out in *release-wasm*) echo "WASM=0 still builds the browser backend: $out"; return 1 ;; esac
}

# `release` asked directly where there is no emcc (the EL9 image) stops,
# rather than leave the browser's package out unsaid; WASM=0 asks for that.
test_a_release_without_emcc_is_refused_unless_wasm_0_is_said() {
    p=/usr/bin:/bin # emcc is in emsdk's own directory (docker/linux.Dockerfile)
    if out=$(PATH=$p $MAKE -n release 2>&1); then echo "a release without emcc went on"; return 1; fi
    case $out in *"WASM=0"*) ;; *) echo "the refusal does not say WASM=0: $out"; return 1 ;; esac
    PATH=$p $MAKE -n release WASM=0 >/dev/null 2>&1 || { echo "WASM=0 was refused"; return 1; }
    PATH=$p $MAKE -n release-build >/dev/null 2>&1 || { echo "release-build alone was refused"; return 1; }
}

# One Rust for the archive's crates and the browser's, which the manifest and
# the notices name once.
test_the_el9_image_has_the_linux_image_s_rust() {
    for a in RUST_VERSION RUSTUP_VERSION RUSTUP_SHA256; do
        l=$(sed -n "s/^ARG $a=//p" docker/linux.Dockerfile); e=$(sed -n "s/^ARG $a=//p" docker/el9.Dockerfile)
        [ -n "$l" ] && [ "$l" = "$e" ] || { echo "$a: linux '$l', el9 '$e'"; return 1; }
    done
}

# THIRD-PARTY (tools/release/notices.py, issue #128): a component without a
# licence text stops it, and the tarballs read are the pinned ones.
test_the_notices_refuse_a_component_without_a_licence_text() {
    d=$tmp/notices; mkdir -p "$d/lib-1.0" "$d/none-1.0"
    echo 'Copyright A. Author' > "$d/lib-1.0/COPYING"; echo x > "$d/none-1.0/README"
    tar czf "$d/lib-1.0.tar.gz" -C "$d" lib-1.0 && tar czf "$d/none-1.0.tar.gz" -C "$d" none-1.0
    n() { python3 tools/release/notices.py --out "$d/out" --title T "$@" 2>&1; }
    out=$(n --part "lib|1.0|$d/lib-1.0.tar.gz:COPYING") && grep -q '^lib 1.0 \[1\]$' "$d/out" \
        && grep -q 'Copyright A. Author' "$d/out" || { echo "a good component failed: $out"; return 1; }
    for s in "$d/none-1.0.tar.gz:COPYING" "$d/gone.tar.gz:COPYING" "$d/gone/NOTICE"; do
        rm -f "$d/out"
        if out=$(n --part "lib|1.0|$d/lib-1.0.tar.gz:COPYING" --part "none|1.0|$s"); then echo "$s passed"; return 1; fi
        case $out in *'none has no licence text'*) ;; *) echo "$s: the error does not say so: $out"; return 1 ;; esac
        [ ! -e "$d/out" ] || { echo "$s: a file was written all the same"; return 1; }
    done
}

test_the_notices_refuse_a_crate_without_a_licence_text() {
    d=$tmp/crate; mkdir -p "$d/c" "$d/doc/licenses"; echo 'Apache text' > "$d/doc/licenses/Apache-2.0.txt"
    python3 - "$d" <<'EOF'
import sys
sys.path.insert(0, "tools/release")
sys.dont_write_bytecode = True
import notices
d = sys.argv[1]
open(d + "/c/Cargo.toml", "w").close()
def add(licence, ours=False):
    n = notices.Notices()
    notices.add_crate(n, ("c", "1.0", licence, d + "/c", ours), d + "/doc")
    return n
for licence in "MIT", "MIT OR Apache-2.0 AND ISC", "ISC AND (MIT OR Apache-2.0)":
    try:
        add(licence)
    except SystemExit as e:
        assert "c 1.0 has no licence text" in str(e), e
    else:
        sys.exit(f"a crate declaring {licence} with no text passed")
for licence in "Apache-2.0", "MIT OR Apache-2.0", "MIT/Apache-2.0":
    assert add(licence).texts == ["Apache text"], licence
assert add("GPL-3.0-or-later", True).parts == []
open(d + "/c/LICENSE-MIT", "w").write("Copyright C")
assert add("MIT").texts == ["Copyright C"]
EOF
}

test_the_notices_follow_the_pins() {
    out=$($MAKE -n IN_CONTAINER=1 release $ALL MEDIA_BACKEND=webrtc WASM=0 LIBRESSL_VER=9.8.7 2>&1)
    line=$(printf '%s\n' "$out" | grep -e 'notices.py.*/THIRD-PARTY')
    for w in 'LibreSSL|9.8.7|' 'libressl-9.8.7.tar.gz:COPYING' "sqlcipher-$SQLCIPHER_VER.tar.gz" \
             "$(sed -n 's/^WEBRTC_RELEASE *?= *//p' tacky-media/webrtc.mk)/linux-x86_64/NOTICE"; do
        case $out in *"$w"*) ;; *) echo "make release's notices do not name $w: $line"; return 1 ;; esac
    done
    # Every crate the archive merges.
    for c in core crypto omemo olm otr mtproto livekit openpgp; do
        case $out in *"/tacky-$c/Cargo.toml|"*) ;; *) echo "no crates of tacky-$c"; return 1 ;; esac
    done
    # And none it does not.
    out=$($MAKE -n IN_CONTAINER=1 release WITH_OTR=0 MEDIA_BACKEND=webrtc WASM=0 2>&1)
    case $out in *"/tacky-otr/Cargo.toml|"*) echo "tacky-otr is named in a build without it"; return 1 ;; esac
    case $out in *"/tacky-omemo/Cargo.toml|"*) ;; *) echo "no crates of tacky-omemo by default"; return 1 ;; esac
}

test_the_header_check_refuses_a_cbindgen_of_another_version() {
    printf '#!/bin/sh\necho "cbindgen 0.26.0"\n' > "$tmp/cbindgen"; chmod +x "$tmp/cbindgen"
    if $MAKE -s check-cbindgen CBINDGEN="$tmp/cbindgen" >/dev/null 2>&1; then
        echo "a cbindgen 0.26.0 was accepted"; return 1; fi
    printf '#!/bin/sh\necho "cbindgen 0.29.4"\n' > "$tmp/cbindgen"
    $MAKE -s check-cbindgen CBINDGEN="$tmp/cbindgen" >/dev/null 2>&1 || {
        echo "the pinned cbindgen 0.29.4 was refused"; return 1; }
}

test_the_stream_header_check_passes_on_the_checked_in_header() {
    python3 tools/check-core-header.py >/dev/null || { echo "tacky_core.h does not match the Rust"; return 1; }
}

test_the_stream_header_check_fails_on_a_parameter_the_rust_lacks() {
    sed 's/int tacky_stream_close(tacky_stream_t \*s, int polite);/int tacky_stream_close(tacky_stream_t *s, int polite, int extra);/' \
        tacky-core/include/tacky_core.h > "$tmp/tacky_core.h"
    cmp -s "$tmp/tacky_core.h" tacky-core/include/tacky_core.h && { echo "the edit did not apply"; return 1; }
    if python3 tools/check-core-header.py "$tmp/tacky_core.h" tacky-core/src >/dev/null 2>&1; then
        echo "a parameter the Rust lacks passed"; return 1; fi
}

test_the_stream_header_check_fails_on_a_function_the_header_lacks() {
    grep -v 'tacky_stream_last_error(void);' tacky-core/include/tacky_core.h > "$tmp/tacky_core.h"
    if python3 tools/check-core-header.py "$tmp/tacky_core.h" tacky-core/src >/dev/null 2>&1; then
        echo "a missing prototype passed"; return 1; fi
}

test_floor_clean_removes_an_extension_directory_it_no_longer_builds() {
    mkdir -p "$tmp/ext/tclwuffs" "$tmp/ext/sqlite3"
    out=$($MAKE -n floor-clean EXT_DIR="$tmp/ext" 2>&1)
    printf '%s\n' "$out" | grep -q "rm -rf .*$tmp/ext/tclwuffs/" || {
        echo "floor-clean leaves _build/ext/tclwuffs"; return 1; }
}

test_the_load_check_puts_only_built_extensions_on_auto_path() {
    out=$(database | sed -n '/^another-tacky:/,/^$/p')
    printf '%s\n' "$out" | grep -q 'glob -type d' && { echo "the load check globs _build/ext/*"; return 1; }
    printf '%s\n' "$out" | grep -qF 'foreach e {$(EXT_NAMES)}' || { echo "the load check names no extensions"; return 1; }
    database | grep -Eq '^EXT_NAMES := sqlite3 ' || { echo "EXT_NAMES is not the list of built extensions"; return 1; }
}

test_every_cargo_build_holds_to_the_lockfile() {
    # rust: now builds tacky-keyring and tacky-core by their own manifests,
    # neither a Cargo workspace member (two `cargo build` lines, not one):
    # every one of them must hold --locked, not just one of the two.
    out=$($MAKE -n -B rust 2>&1 | grep 'cargo build')
    [ -n "$out" ] || { echo "rust built nothing: $out"; return 1; }
    printf '%s\n' "$out" | grep -v -e '--locked' && { echo "cargo build without --locked: $out"; return 1; }
    out=$($MAKE -n -B -f platforms/wasm.mk wasm-toolchain "$(pwd)/_build/wasm/target/wasm32-unknown-emscripten/release/libtacky_core.a" 2>&1 | grep 'rustc')
    printf '%s\n' "$out" | grep -q -e '--locked' || { echo "the wasm core without --locked: $out"; return 1; }
    return 0
}

test_the_wasm_backend_builds_the_release_rust_core_by_default() {
    out=$($MAKE -n -B -f platforms/wasm.mk "$(pwd)/_build/wasm/target/wasm32-unknown-emscripten/release/libtacky_core.a" 2>&1)
    printf '%s\n' "$out" | grep -q -e '--release' || { echo "no --release: $out"; return 1; }
    out=$($MAKE -n -B -f platforms/wasm.mk WASM_PROFILE=debug "$(pwd)/_build/wasm/target/wasm32-unknown-emscripten/debug/libtacky_core.a" 2>&1)
    printf '%s\n' "$out" | grep -q -e '--release' && { echo "WASM_PROFILE=debug still built release"; return 1; }
    return 0
}

# The native Rust is release unless CARGO_PROFILE=debug is asked for (debug
# was the default until 1.3.0, and hosts shipped a debug tacky-core): the
# crates build with --release into target/release, the archive merges that
# tacky-core, and the dist line names the profile.
test_the_native_rust_core_is_release_by_default() {
    out=$($MAKE -n -B rust 2>&1)
    printf '%s\n' "$out" | grep 'cargo' | grep -q -e '--release' || { echo "rust: no --release: $out"; return 1; }
    printf '%s\n' "$out" | grep -q 'test-kdf' && { echo "a release core with test-kdf: $out"; return 1; }
    out=$($MAKE -n -B CARGO_PROFILE=debug rust 2>&1)
    printf '%s\n' "$out" | grep 'cargo' | grep -q -e '--release' && { echo "CARGO_PROFILE=debug still built release: $out"; return 1; }
    out=$($MAKE -n -B dist/libtacky.a 2>&1)
    printf '%s\n' "$out" | grep -q 'ready: tacky-core release (.*/release/libtacky_core.a)' \
        || { echo "dist names no release tacky-core: $(printf '%s\n' "$out" | grep ready)"; return 1; }
    out=$($MAKE -n -B CARGO_PROFILE=debug dist/libtacky.a 2>&1)
    printf '%s\n' "$out" | grep -q 'a debug tacky-core, not for shipping' \
        || { echo "a debug dist says nothing: $(printf '%s\n' "$out" | grep ready)"; return 1; }
}

# tacky-keyring's fast-kdf (8 MiB, one pass) and test-kdf (the parameters
# from TACKY_TEST_ARGON2) never build optimised or in release (review of
# tacky-crypto and tacky-keyring, 2026-10-07, S4): its build script refuses,
# whatever the profile's debug assertions. The one
# case here that runs cargo, as a check (nothing is linked) into a scratch
# target tree; the build script's own message is required, so a cargo that
# failed for another reason (no registry, no network) does not pass.
test_a_release_build_of_the_keyring_with_a_cheap_kdf_is_refused() {
    command -v cargo >/dev/null 2>&1 || { echo "no cargo on PATH"; return 1; }
    for feature in fast-kdf test-kdf; do
    for flags in "" "-C debug-assertions"; do
        out=$(RUSTFLAGS="$flags" CARGO_TARGET_DIR="$tmp/fast-kdf-target" cargo check --release --locked \
            --manifest-path tacky-keyring/Cargo.toml --features $feature 2>&1) && {
            echo "a release build with $feature (RUSTFLAGS=$flags) succeeded"; return 1; }
        case $out in *"the $feature feature"*"it is refused in a release or optimised build"*) ;;
            *) echo "$feature, RUSTFLAGS=$flags: failed, but not by the build script: $out"; return 1 ;; esac
    done
    done
}

# The end-to-end encryption protocols' knobs (protocols.mk, since 1.3.0).
# What a build carries when nobody says a word, and what follows one named.
test_the_default_set_is_omemo_alone() {
    out=$($MAKE -s -f deps.mk config 2>&1) || { echo "config failed: $out"; return 1; }
    printf '%s\n' "$out" | grep -qx '  protocols       omemo' || { echo "the default set: $out"; return 1; }
    out=$($MAKE -s -f deps.mk WITH_OLM=1 config 2>&1) || { echo "WITH_OLM=1 failed: $out"; return 1; }
    printf '%s\n' "$out" | grep -qx '  protocols       omemo olm' || { echo "with Olm: $out"; return 1; }
    out=$($MAKE -s -f deps.mk WITH_LIVEKIT=1 config 2>&1) || { echo "WITH_LIVEKIT=1 failed: $out"; return 1; }
    printf '%s\n' "$out" | grep -qx '  protocols       omemo livekit' || { echo "with LiveKit: $out"; return 1; }
    out=$($MAKE -s -f deps.mk WITH_OLM=1 WITH_LIVEKIT=1 config 2>&1) || { echo "Olm and LiveKit failed: $out"; return 1; }
    printf '%s\n' "$out" | grep -qx '  protocols       omemo olm livekit matrixrtc' || { echo "with Olm and LiveKit: $out"; return 1; }
    out=$($MAKE -s -f deps.mk WITH_OPENPGP=1 config 2>&1) || { echo "WITH_OPENPGP=1 failed: $out"; return 1; }
    printf '%s\n' "$out" | grep -qx '  protocols       omemo openpgp chatmail' || { echo "with OpenPGP: $out"; return 1; }
    out=$($MAKE -s -f deps.mk $ALL config 2>&1) || { echo "the whole set failed: $out"; return 1; }
    printf '%s\n' "$out" | grep -qx '  protocols       omemo olm otr mtproto livekit matrixrtc openpgp chatmail' || { echo "the whole set: $out"; return 1; }
}

test_matrixrtc_without_olm_is_a_configure_error() {
    out=$($MAKE -s -f deps.mk $ALL WITH_OLM=0 WITH_MATRIXRTC=1 config 2>&1) && {
        echo "WITH_MATRIXRTC=1 WITH_OLM=0 configured"; return 1; }
    case $out in *'WITH_MATRIXRTC=1 needs WITH_OLM=1'*) ;; *) echo "failed, but not on the dependency: $out"; return 1 ;; esac
    # Olm off alone takes MatrixRTC with it, quietly.
    out=$($MAKE -s -f deps.mk $ALL WITH_OLM=0 config 2>&1) || { echo "WITH_OLM=0 alone failed: $out"; return 1; }
}

test_matrixrtc_without_livekit_is_a_configure_error() {
    out=$($MAKE -s -f deps.mk $ALL WITH_LIVEKIT=0 WITH_MATRIXRTC=1 config 2>&1) && {
        echo "WITH_MATRIXRTC=1 WITH_LIVEKIT=0 configured"; return 1; }
    case $out in *'WITH_MATRIXRTC=1 needs WITH_LIVEKIT=1'*) ;; *) echo "failed, but not on the dependency: $out"; return 1 ;; esac
    # LiveKit off alone takes MatrixRTC with it, quietly.
    out=$($MAKE -s -f deps.mk $ALL WITH_LIVEKIT=0 config 2>&1) || { echo "WITH_LIVEKIT=0 alone failed: $out"; return 1; }
    case $out in *'matrixrtc       off  (WITH_MATRIXRTC=0)'*) ;; *) echo "WITH_LIVEKIT=0 left MatrixRTC on: $out"; return 1 ;; esac
}

test_a_protocol_knob_takes_only_0_or_1() {
    out=$($MAKE -s -f deps.mk $ALL WITH_OTR=no config 2>&1) && { echo "WITH_OTR=no configured"; return 1; }
    case $out in *'WITH_OTR=no: 1 builds the protocol, 0 leaves it out'*) ;; *) echo "failed otherwise: $out"; return 1 ;; esac
}

test_config_says_what_the_build_carries() {
    out=$($MAKE -s -f deps.mk $ALL WITH_OTR=0 WITH_MTPROTO=0 config 2>&1) || { echo "config failed: $out"; return 1; }
    for want in 'omemo           on   tacky-omemo' 'olm             on   tacky-olm' 'otr             off  (WITH_OTR=0)' \
                'mtproto         off  (WITH_MTPROTO=0)' 'protocols       omemo olm'; do
        case $out in *"$want"*) ;; *) echo "config does not say \"$want\": $out"; return 1 ;; esac
    done
}

test_a_protocol_left_out_is_not_linked_or_initialised() {
    # The archive's members and the shim's flags, from make's database.
    db=$(database WITH_OTR=0 WITH_OLM=0)
    libs=$(printf '%s\n' "$db" | sed -n 's/^TACKY_STATIC_LIBS := //p')
    case $libs in *libtackyotr.a*|*libtacky_otr.a*|*libtackyolm.a*|*libtacky_olm.a*)
        echo "the archive still merges OTR or Olm: $libs"; return 1 ;; esac
    case $libs in *libtackyomemo.a*libtacky_omemo.a*) ;; *) echo "OMEMO is not merged: $libs"; return 1 ;; esac
    flags=$(printf '%s\n' "$db" | sed -n 's/^PROTO_EMBED_CFLAGS := //p')
    [ "$flags" = "-DTACKY_WITHOUT_OLM -DTACKY_WITHOUT_OTR -DTACKY_WITH_LIVEKIT" ] || { echo "the shim's flags: $flags"; return 1; }
    floor=$(printf '%s\n' "$db" | sed -n 's/^floor: //p')
    case $floor in *' otr '*|*' olm '*) echo "floor builds a binding left out: $floor"; return 1 ;; esac
}

test_livekit_is_on_with_its_crate_and_matrixrtc_off_on_its_own() {
    ver=$(sed -n 's/^version *= *"\(.*\)"/\1/p' tacky-livekit/Cargo.toml | head -1)
    out=$($MAKE -s -f deps.mk $ALL config 2>&1) || { echo "config failed: $out"; return 1; }
    case $out in *"livekit         on   tacky-livekit $ver"*) ;; *) echo "config does not say livekit on $ver: $out"; return 1 ;; esac
    case $out in *"matrixrtc       on   over tacky-livekit $ver"*) ;; *) echo "config does not say matrixrtc on over livekit: $out"; return 1 ;; esac
    out=$($MAKE -s -f deps.mk $ALL WITH_MATRIXRTC=0 config 2>&1) || { echo "config failed: $out"; return 1; }
    case $out in *'matrixrtc       off  (WITH_MATRIXRTC=0)'*) ;; *) echo "WITH_MATRIXRTC=0: $out"; return 1 ;; esac
    case $out in *'olm             on   tacky-olm'*) ;; *) echo "WITH_MATRIXRTC=0 took Olm: $out"; return 1 ;; esac
    case $out in *"livekit         on   tacky-livekit"*) ;; *) echo "WITH_MATRIXRTC=0 took LiveKit: $out"; return 1 ;; esac
    db=$(database)
    libs=$(printf '%s\n' "$db" | sed -n 's/^TACKY_STATIC_LIBS := //p')
    case $libs in *libtackylivekit.a*libtacky_livekit.a*) ;; *) echo "LiveKit is not merged: $libs"; return 1 ;; esac
    case $libs in *matrixrtc*) echo "an archive of MatrixRTC's own is merged: $libs"; return 1 ;; esac
    flags=$(printf '%s\n' "$db" | sed -n 's/^PROTO_EMBED_CFLAGS := //p')
    [ "$flags" = "-DTACKY_WITH_LIVEKIT -DTACKY_WITH_MATRIXRTC" ] || { echo "the shim's flags by default: $flags"; return 1; }
    floor=$(printf '%s\n' "$db" | sed -n 's/^floor: //p')
    case $floor in *' livekit '*) ;; *) echo "floor does not build the LiveKit binding: $floor"; return 1 ;; esac
    db=$(database WITH_MATRIXRTC=0)
    libs=$(printf '%s\n' "$db" | sed -n 's/^TACKY_STATIC_LIBS := //p')
    case $libs in *libtackylivekit.a*libtacky_livekit.a*) ;; *) echo "WITH_MATRIXRTC=0 dropped LiveKit: $libs"; return 1 ;; esac
    flags=$(printf '%s\n' "$db" | sed -n 's/^PROTO_EMBED_CFLAGS := //p')
    [ "$flags" = "-DTACKY_WITH_LIVEKIT" ] || { echo "the shim's flags without MatrixRTC: $flags"; return 1; }
    db=$(database WITH_LIVEKIT=0)
    libs=$(printf '%s\n' "$db" | sed -n 's/^TACKY_STATIC_LIBS := //p')
    case $libs in *livekit*) echo "the archive still merges LiveKit: $libs"; return 1 ;; esac
    flags=$(printf '%s\n' "$db" | sed -n 's/^PROTO_EMBED_CFLAGS := //p')
    [ -z "$flags" ] || { echo "the shim's flags without LiveKit: $flags"; return 1; }
    floor=$(printf '%s\n' "$db" | sed -n 's/^floor: //p')
    case $floor in *livekit*) echo "floor builds LiveKit's binding: $floor"; return 1 ;; esac
    fuzz=$(printf '%s\n' "$db" | sed -n 's/^FUZZ_RUST_TARGETS := //p')
    case $fuzz in *livekit*) echo "a LiveKit fuzz target is left: $fuzz"; return 1 ;; esac
    return 0
}

# MLS is not in 1.3 to 1.5 (parked for 2.0, tag park/mls-1.4): WITH_MLS=0 is still
# accepted, WITH_MLS=1 stops the build, and no build file names the crate.
test_mls_is_parked() {
    out=$($MAKE -s -f deps.mk $ALL WITH_MLS=0 config 2>&1) || { echo "WITH_MLS=0 refused: $out"; return 1; }
    case $out in *mls*) echo "config still lists mls: $out"; return 1 ;; esac
    if out=$($MAKE -s -f deps.mk $ALL WITH_MLS=1 config 2>&1); then echo "WITH_MLS=1 accepted: $out"; return 1; fi
    case $out in *"parked for 2.0, tag park/mls-1.4"*) ;; *) echo "WITH_MLS=1 fails without saying why: $out"; return 1 ;; esac
    for f in Makefile deps.mk protocols.mk platforms/ios.mk platforms/windows.mk platforms/wasm.mk platforms/android.mk; do
        ! grep -q 'tacky-mls\|libtackymls' "$f" || { echo "$f still names MLS's crate or binding"; return 1; }
    done
    return 0
}

# OpenPGP (back in 1.5.0): a crate and a binding of its own like OTR; with
# WITH_OPENPGP=0 neither is compiled, linked, initialised or fuzzed, and
# tacky-crypto carries nothing of it either way.
test_openpgp_is_a_protocol_of_its_own() {
    out=$($MAKE -s -f deps.mk $ALL WITH_OPENPGP=0 config 2>&1) || { echo "WITH_OPENPGP=0 refused: $out"; return 1; }
    case $out in *'openpgp         off  (WITH_OPENPGP=0)'*) ;; *) echo "config does not say openpgp is off: $out"; return 1 ;; esac
    db=$(database WITH_OPENPGP=1)
    libs=$(printf '%s\n' "$db" | sed -n 's/^TACKY_STATIC_LIBS := //p')
    case $libs in *libtackyopenpgp.a*libtacky_openpgp.a*) ;; *) echo "OpenPGP is not merged: $libs"; return 1 ;; esac
    db=$(database WITH_OPENPGP=0)
    libs=$(printf '%s\n' "$db" | sed -n 's/^TACKY_STATIC_LIBS := //p')
    case $libs in *openpgp*) echo "the archive still merges OpenPGP: $libs"; return 1 ;; esac
    flags=$(printf '%s\n' "$db" | sed -n 's/^PROTO_EMBED_CFLAGS := //p')
    [ "$flags" = "-DTACKY_WITHOUT_OPENPGP -DTACKY_WITHOUT_CHATMAIL -DTACKY_WITH_LIVEKIT -DTACKY_WITH_MATRIXRTC" ] || { echo "the shim's flags: $flags"; return 1; }
    floor=$(printf '%s\n' "$db" | sed -n 's/^floor: //p')
    case $floor in *openpgp*) echo "floor builds OpenPGP's binding: $floor"; return 1 ;; esac
    fuzz=$(printf '%s\n' "$db" | sed -n 's/^FUZZ_RUST_TARGETS := //p')
    case $fuzz in *openpgp*) echo "an OpenPGP fuzz target is left: $fuzz"; return 1 ;; esac
    for f in tacky-*/Cargo.lock; do
        [ "$f" = tacky-openpgp/Cargo.lock ] || ! grep -q '^name = "pgp"' "$f" || { echo "$f carries rPGP"; return 1; }
    done
    # audit.toml lets two advisories through for tacky-openpgp alone, and it
    # is on a release of rPGP with no pre-release crate in it.
    for f in tacky-*/Cargo.lock; do
        case $f in tacky-openpgp/*) continue ;; esac
        ! grep -q '^name = "rsa"' "$f" || { echo "$f carries rsa (RUSTSEC-2023-0071)"; return 1; }
        ! grep -A1 '^name = "curve25519-dalek"' "$f" | grep -q '"[0-4]\.\|"5\.0\.' || {
            echo "$f locks a curve25519-dalek before 5.1 (RUSTSEC-2026-0620)"; return 1; }
    done
    ! grep -B1 '^version = "[0-9.]*-' tacky-openpgp/Cargo.lock | grep '^name' || {
        echo "tacky-openpgp locks a pre-release of the crates above"; return 1; }
    return 0
}

# Delta Chat (since 1.5.0) is Tcl over OpenPGP's binding: no archive, no
# binding of its own, off with OpenPGP, never on without it.
test_chatmail_follows_openpgp() {
    out=$($MAKE -s -f deps.mk $ALL config 2>&1) || { echo "config failed: $out"; return 1; }
    case $out in *'chatmail        on   over tacky-openpgp'*) ;; *) echo "config does not say chatmail on over openpgp: $out"; return 1 ;; esac
    out=$($MAKE -s -f deps.mk $ALL WITH_OPENPGP=0 config 2>&1) || { echo "WITH_OPENPGP=0 alone failed: $out"; return 1; }
    case $out in *'chatmail        off  (WITH_CHATMAIL=0)'*) ;; *) echo "WITH_OPENPGP=0 left chatmail on: $out"; return 1 ;; esac
    out=$($MAKE -s -f deps.mk $ALL WITH_OPENPGP=0 WITH_CHATMAIL=1 config 2>&1) && {
        echo "WITH_CHATMAIL=1 WITH_OPENPGP=0 configured"; return 1; }
    case $out in *'WITH_CHATMAIL=1 needs WITH_OPENPGP=1'*) ;; *) echo "failed, but not on the dependency: $out"; return 1 ;; esac
    db=$(database WITH_CHATMAIL=0)
    libs=$(printf '%s\n' "$db" | sed -n 's/^TACKY_STATIC_LIBS := //p')
    case $libs in *libtackyopenpgp.a*) ;; *) echo "WITH_CHATMAIL=0 took OpenPGP: $libs"; return 1 ;; esac
    flags=$(printf '%s\n' "$db" | sed -n 's/^PROTO_EMBED_CFLAGS := //p')
    [ "$flags" = "-DTACKY_WITHOUT_CHATMAIL -DTACKY_WITH_LIVEKIT -DTACKY_WITH_MATRIXRTC" ] || { echo "the shim's flags: $flags"; return 1; }
    db=$(database)
    libs=$(printf '%s\n' "$db" | sed -n 's/^TACKY_STATIC_LIBS := //p')
    case $libs in *chatmail*) echo "an archive of its own is merged: $libs"; return 1 ;; esac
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
