#!/usr/bin/env python3
"""Lay libtacky out as an install prefix: the release packages (release.mk's
`make release`, a relocatable tree per platform) and `make install` (a
prefix such as /usr under DESTDIR) write the same tree. Standard library only.

    python3 tools/release/stage.py --root DIR [--prefix /usr] [options]

DIR is where the prefix's files go: the package directory, or
$(DESTDIR)$(PREFIX). The tree, relative to the prefix:

    include/tacky/            tacky.h (the host ABI), tacky_core.h, tacky_ffi.h
    LIBDIR/libtacky.a         the archive a host links (its platform's name:
                              libtacky-win.a, libtacky-android.a)
    LIBDIR/libtacky/          what a host ships beside its executable and opens
                              by path: libtackymedia_webrtc.so (or the
                              platform's), webrtc-android.jar
    LIBDIR/pkgconfig/libtacky.pc
    LIBDIR/cmake/libtacky/    libtackyConfig.cmake (+ ConfigVersion), the
                              imported target tacky::tacky
    share/libtacky/manifest.json   what this tree is (below)
    share/libtacky/VERSION         the version alone, one line
    share/libtacky/tacky.schema.json  the wire API the version speaks
    share/libtacky/tcl/tacky/      the script tree (the archive carries the
                              same as its zipfs image; for hosts that boot
                              from disk and for reading)
    share/libtacky/embed-cflags    the flags the archive's own entry points
                              were compiled with, for a host's over
                              embed/extensions.h
    share/libtacky/wasm/      the browser backend (platforms/wasm.mk's
                              WASM_OUT: lib/ include/ fs/), when built
    share/libtacky/SHA256SUMS every file above, relative to the prefix
    share/doc/libtacky/       LICENSE, HANDBOOK.md, CHANGELOG.md, and in a
                              release package THIRD-PARTY (notices.py)

manifest.json: name, version (LibraryVersion), commit, describe, dirty,
platform, abi (tacky.h's TACKY_ABI_VERSION), wire (the schema's version),
build (MEDIA_BACKEND, CARGO_PROFILE, the WITH_* switches, protocols) and
files (each part's path relative to the prefix). A front-end pins
version, abi and wire; anotherim-js's LIBTACKY_PREBUILT refuses a tree
whose three differ from its LIBTACKY_VERSION.

Without --prefix the .pc and the CMake file find the prefix from where
they lie (${pcfiledir}, CMAKE_CURRENT_LIST_DIR), so the tree can be
unpacked anywhere; with it they name it.
"""

import argparse
import hashlib
import json
import os
import shutil
import sys


# Every file written, for SHA256SUMS: under an install's prefix (/usr) the
# tree holds far more than this one package.
WRITTEN = []


def copy(src, dst):
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    shutil.copy2(src, dst)
    WRITTEN.append(dst)


def copytree(src, dst):
    if os.path.isdir(dst):
        shutil.rmtree(dst)
    shutil.copytree(src, dst, symlinks=False)
    for d, _, names in os.walk(dst):
        WRITTEN.extend(os.path.join(d, n) for n in names)


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    WRITTEN.append(path)


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--root", required=True, help="where the prefix's files go")
    p.add_argument("--prefix", default="", help="the installed prefix; empty: relocatable")
    p.add_argument("--libdir", default="lib", help="LIBDIR relative to the prefix")
    p.add_argument("--version", required=True)
    p.add_argument("--commit", default="unknown")
    p.add_argument("--describe", default="unknown")
    p.add_argument("--platform", required=True)
    p.add_argument("--abi", required=True)
    p.add_argument("--wire", required=True)
    p.add_argument("--archive", help="the archive a host links")
    p.add_argument("--private", action="append", default=[],
                   help="a file for LIBDIR/libtacky/ (the media library, the jar)")
    p.add_argument("--header", action="append", default=[])
    p.add_argument("--schema")
    p.add_argument("--scripts", help="the script tree (tacky/)")
    p.add_argument("--embed-cflags", help="the file of the shim's flags")
    p.add_argument("--wasm", help="platforms/wasm.mk's WASM_OUT")
    p.add_argument("--doc", action="append", default=[])
    p.add_argument("--build", action="append", default=[], help="KEY=VALUE, a build switch")
    p.add_argument("--libs-private", default="")
    a = p.parse_args()

    if os.path.isabs(a.libdir):
        if not a.prefix or os.path.commonpath([a.libdir, a.prefix]) != a.prefix:
            sys.exit(f"stage.py: LIBDIR {a.libdir} is not under PREFIX {a.prefix}")
        a.libdir = os.path.relpath(a.libdir, a.prefix)
    root = a.root
    os.makedirs(root, exist_ok=True)
    lib = a.libdir
    files = {}

    if a.archive:
        name = os.path.basename(a.archive)
        copy(a.archive, os.path.join(root, lib, name))
        files["archive"] = f"{lib}/{name}"
    for h in a.header:
        copy(h, os.path.join(root, "include", "tacky", os.path.basename(h)))
    if a.header:
        files["include"] = "include/tacky"
    for f in a.private:
        name = os.path.basename(f)
        copy(f, os.path.join(root, lib, "libtacky", name))
        key = "jar" if name.endswith(".jar") else "media"
        files[key] = f"{lib}/libtacky/{name}"
    share = os.path.join(root, "share", "libtacky")
    os.makedirs(share, exist_ok=True)
    if a.schema:
        copy(a.schema, os.path.join(share, "tacky.schema.json"))
        files["schema"] = "share/libtacky/tacky.schema.json"
    if a.scripts:
        copytree(a.scripts, os.path.join(share, "tcl", os.path.basename(a.scripts.rstrip("/"))))
        files["scripts"] = "share/libtacky/tcl"
    if a.embed_cflags:
        copy(a.embed_cflags, os.path.join(share, "embed-cflags"))
        files["embed_cflags"] = "share/libtacky/embed-cflags"
    if a.wasm:
        copytree(a.wasm, os.path.join(share, "wasm"))
        files["wasm"] = "share/libtacky/wasm"
    for d in a.doc:
        copy(d, os.path.join(root, "share", "doc", "libtacky", os.path.basename(d)))

    build = {}
    for kv in a.build:
        k, _, v = kv.partition("=")
        build[k] = int(v) if v.isdigit() else v

    # The relocatable spelling finds the prefix from the file's own place:
    # LIBDIR/pkgconfig, LIBDIR/cmake/libtacky.
    depth = len([x for x in lib.split("/") if x])
    if a.archive or a.header:
        prefix = a.prefix or "${pcfiledir}/" + "/".join([".."] * (depth + 1))
        pc = [
            f"prefix={prefix}",
            f"libdir=${{prefix}}/{lib}",
            "includedir=${prefix}/include",
            "datadir=${prefix}/share",
            "privlibdir=${libdir}/libtacky",
            "manifest=${datadir}/libtacky/manifest.json",
            f"abi={a.abi}",
            f"wire={a.wire}",
            f"commit={a.commit}",
            f"platform={a.platform}",
        ]
        if "media" in files:
            pc.append("media=${prefix}/" + files["media"])
        if "wasm" in files:
            pc.append("wasmdir=${datadir}/libtacky/wasm")
        if "scripts" in files:
            pc.append("scriptdir=${datadir}/libtacky/tcl")
        arch = os.path.basename(files.get("archive", "libtacky.a"))
        link = arch[3:-2] if arch.startswith("lib") and arch.endswith(".a") else "tacky"
        pc += [
            "",
            "Name: libtacky",
            "Description: the Tacky XMPP client library (a static Tcl interpreter, its script tree and the native protocol crates; C ABI tacky.h)",
            f"Version: {a.version}",
            "URL: https://dev.another.im/another-im/libtacky",
            f"Libs: -L${{libdir}} -l{link}",
            f"Libs.private: {a.libs_private}",
            "Cflags: -I${includedir}/tacky",
            "",
        ]
        write(os.path.join(root, lib, "pkgconfig", "libtacky.pc"), "\n".join(pc))
        files["pkgconfig"] = f"{lib}/pkgconfig/libtacky.pc"

        cm = os.path.join(root, lib, "cmake", "libtacky")
        os.makedirs(cm, exist_ok=True)
        cprefix = a.prefix or "${CMAKE_CURRENT_LIST_DIR}/" + "/".join([".."] * (depth + 2))
        libs = ";".join(x[2:] for x in a.libs_private.split() if x.startswith("-l"))
        write(os.path.join(cm, "libtackyConfig.cmake"), (
                "# libtacky as a CMake package: find_package(libtacky REQUIRED), then\n"
                "# target_link_libraries(app PRIVATE tacky::tacky). Written by tools/release/stage.py.\n"
                f'get_filename_component(LIBTACKY_PREFIX "{cprefix}" ABSOLUTE)\n'
                f'set(LIBTACKY_VERSION "{a.version}")\n'
                f'set(LIBTACKY_ABI {a.abi})\n'
                f'set(LIBTACKY_WIRE {a.wire})\n'
                f'set(LIBTACKY_COMMIT "{a.commit}")\n'
                f'set(LIBTACKY_MANIFEST "${{LIBTACKY_PREFIX}}/share/libtacky/manifest.json")\n'
                + (f'set(LIBTACKY_MEDIA "${{LIBTACKY_PREFIX}}/{files["media"]}")\n' if "media" in files else "")
                + "if(NOT TARGET tacky::tacky)\n"
                "  add_library(tacky::tacky STATIC IMPORTED)\n"
                "  set_target_properties(tacky::tacky PROPERTIES\n"
                f'    IMPORTED_LOCATION "${{LIBTACKY_PREFIX}}/{files.get("archive", lib + "/libtacky.a")}"\n'
                '    INTERFACE_INCLUDE_DIRECTORIES "${LIBTACKY_PREFIX}/include/tacky"\n'
                f'    INTERFACE_LINK_LIBRARIES "{libs}")\n'
                "endif()\n"
            ))
        write(os.path.join(cm, "libtackyConfigVersion.cmake"), (
                "# The version must be the one asked for, exactly (a pre-release line\n"
                "# promises no compatibility between betas).\n"
                f'set(PACKAGE_VERSION "{a.version}")\n'
                "if(NOT PACKAGE_FIND_VERSION OR PACKAGE_FIND_VERSION VERSION_EQUAL PACKAGE_VERSION\n"
                "   OR \"${PACKAGE_FIND_VERSION_COMPLETE}\" STREQUAL PACKAGE_VERSION)\n"
                "  set(PACKAGE_VERSION_COMPATIBLE TRUE)\n"
                "  set(PACKAGE_VERSION_EXACT TRUE)\n"
                "else()\n"
                "  set(PACKAGE_VERSION_COMPATIBLE FALSE)\n"
                "endif()\n"
            ))
        files["cmake"] = f"{lib}/cmake/libtacky"

    write(os.path.join(share, "VERSION"), a.version + "\n")
    manifest = {
        "name": "libtacky",
        "version": a.version,
        "commit": a.commit,
        "describe": a.describe,
        "dirty": a.describe.endswith("-dirty"),
        "platform": a.platform,
        "abi": int(a.abi),
        "wire": int(a.wire),
        "build": build,
        "files": files,
    }
    write(os.path.join(share, "manifest.json"), json.dumps(manifest, indent=2, sort_keys=True) + "\n")

    sums = []
    for full in sorted(set(WRITTEN)):
        h = hashlib.sha256()
        with open(full, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        sums.append(f"{h.hexdigest()}  {os.path.relpath(full, root)}")
    with open(os.path.join(share, "SHA256SUMS"), "w") as f:
        f.write("\n".join(sorted(sums, key=lambda s: s[66:])) + "\n")


if __name__ == "__main__":
    main()
