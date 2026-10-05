//! Find libtacky and link its archive.
//!
//! This crate lives inside libtacky (embed/rust/), so the checkout to
//! link is normally the one two directories up; `$TACKY_ROOT` names another
//! (a Flatpak installs the archive and the header under /app/lib/tacky and
//! points here). Nothing is vendored.
//!
//! What a *binary* that links this crate still has to do itself, in its own
//! build script, is `cargo:rustc-link-arg=-Wl,--exclude-libs,ALL` on Linux
//! and Android: cargo passes a dependency's `rustc-link-lib` and
//! `rustc-link-search` on to the final link, but not its `rustc-link-arg`.
//! The GTK client's build.rs says why that flag matters (the archive's
//! expat would otherwise be what libfontconfig binds to).

use std::path::{Path, PathBuf};

fn main() {
    println!("cargo:rerun-if-env-changed=TACKY_ROOT");
    println!("cargo:rerun-if-changed=build.rs");

    let root = tacky_root().unwrap_or_else(|| {
        panic!(
            "libtacky not found (need embed/tacky.h and dist/libtacky.a).\n\
             This crate is embed/rust/ of a checkout; build the archive there:\n    \
             make -C another-tacky dist      (dist/libtacky.a; win-lib on Windows: dist/libtacky-win.a)\n\
             A checkout elsewhere is named with $TACKY_ROOT."
        )
    });

    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    let archive = root.join("dist");
    let lib_name = lib_name();
    let lib_file = format!("lib{lib_name}.a");
    println!("cargo:rerun-if-changed={}", archive.join(&lib_file).display());
    println!("cargo:rerun-if-env-changed=TACKY_KEEP_RUST");
    println!("cargo:rerun-if-env-changed=ANOTHERIM_KEEP_TACKY_RUST");
    // The archive as built, or a copy whose Rust half keeps to itself; see
    // `hide_rust`.
    let dir = hide_rust(&archive.join(&lib_file)).unwrap_or(archive);
    println!("cargo:rustc-link-search=native={}", dir.display());
    println!("cargo:rustc-link-lib=static={lib_name}");
    // For a host that wants to know where the header and the archive were
    // found (a `links = "tacky"` crate's metadata reaches dependents' build
    // scripts as DEP_TACKY_ROOT).
    println!("cargo:root={}", root.display());

    // What the archive itself reaches for, the same set the Qt client's
    // CMakeLists links: dl and z for Tcl's loader and zlib, m for the maths
    // Tcl and LibreSSL use, rt and pthread for the notifier and the backend
    // thread. libdatachannel is C++, so the archive also needs a C++ runtime
    // -- the Qt client gets that from its own link driver and a Rust binary
    // does not, which is why stdc++ is named here.
    if target_os == "windows" {
        // The MinGW archive, so the host has to be Rust's x86_64-pc-windows-gnu.
        // No libdl, no librt, and no -lz: tcl.mk's merge folds zlib
        // into the archive. What is left is the import libraries
        // the Qt client's CMakeLists names for the same archive: winsock and
        // the crypto and network APIs LibreSSL and the Rust std reach for,
        // winpthread for the backend thread, ntdll for the Rust std's direct
        // Nt* calls, and MinGW's libstdc++ for libdatachannel.
        for lib in [
            "ws2_32", "crypt32", "netapi32", "userenv", "iphlpapi", "bcrypt", "ncrypt", "winpthread", "ssp",
            "ntdll", "stdc++",
        ] {
            println!("cargo:rustc-link-lib=dylib={lib}");
        }
    } else if target_os == "macos" {
        // No libdl or librt there (both are in libSystem), and the C++ runtime
        // is libc++. The frameworks are what the Qt client names for the same
        // archive: CoreFoundation for Tcl's CFRunLoop notifier, Security for
        // the system trust store, SystemConfiguration for the proxy settings.
        // miniaudio loads CoreAudio at run time (rtc-ma), so the audio
        // frameworks are not linked.
        for lib in ["z", "m", "pthread", "c++"] {
            println!("cargo:rustc-link-lib=dylib={lib}");
        }
        for fw in ["CoreFoundation", "Security", "SystemConfiguration"] {
            println!("cargo:rustc-link-lib=framework={fw}");
        }
    } else if target_os == "android" {
        // bionic: no librt or libpthread apart from libc, and libdatachannel's
        // C++ runtime is the NDK's libc++, linked statically so the apk needs
        // no libc++_shared.so beside the application library. liblog is where
        // bionic puts __android_log_write, which the archive's SQLCipher logs
        // through.
        for lib in ["dl", "z", "m", "log"] {
            println!("cargo:rustc-link-lib=dylib={lib}");
        }
        // c++_static and c++abi live in the NDK's sysroot, which the NDK's
        // clang knows and rustc does not; they have to come after the archive
        // on the command line, as linker arguments -- which a dependency's
        // build script cannot pass on. An Android host adds them itself, as
        // the Tauri shell's build.rs does.
    } else {
        for lib in ["dl", "z", "m", "rt", "pthread", "stdc++"] {
            println!("cargo:rustc-link-lib=dylib={lib}");
        }
    }
}

/// A copy of libtacky.a whose Rust objects are one object with every symbol
/// local except those the archive's own C code calls.
///
/// The archive carries tacky-core's Rust staticlib, and a staticlib
/// carries a whole Rust std. The host binary brings its own. When one
/// toolchain built both the link works by luck -- the archive's std objects
/// satisfy the binary's references and the second copy's twins are never
/// pulled -- and when two did (the archive from the build container, the
/// host from the machine), both copies are pulled and meet on the unmangled
/// symbols: `duplicate symbol: rust_eh_personality`. Allowing the
/// duplicates would leave two stds interposing on each other in one
/// process, which is how a process segfaults. Making the archive's Rust
/// local does neither: each std resolves to itself, and the one door between
/// them stays what it was meant to be, the C functions libtacky's Tcl
/// extensions call.
///
/// `ld -r` first, so the Rust objects' references to one another are resolved
/// before they are made local; then `objcopy --keep-global-symbols` with the
/// set the C members leave undefined. ELF only; anywhere else, or with any
/// tool missing, the archive is linked as it is. `TACKY_KEEP_RUST=1` skips it
/// (`ANOTHERIM_KEEP_TACKY_RUST=1`, its older name, still does).
fn hide_rust(archive: &Path) -> Option<PathBuf> {
    use std::collections::BTreeSet;
    use std::process::Command;

    // Linux only: the tools below are the host's binutils, which will not
    // relink aarch64 objects. On Android both halves are built by one
    // toolchain, the case the archive links as it is.
    let os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    if os != "linux"
        || std::env::var_os("TACKY_KEEP_RUST").is_some()
        || std::env::var_os("ANOTHERIM_KEEP_TACKY_RUST").is_some()
    {
        return None;
    }
    let out = PathBuf::from(std::env::var("OUT_DIR").ok()?).join("tacky");
    let work = out.join("rust");
    let _ = std::fs::remove_dir_all(&out);
    std::fs::create_dir_all(&work).ok()?;

    let run = |cmd: &mut Command| -> Option<String> {
        let o = cmd.output().ok()?;
        if !o.status.success() {
            println!("cargo:warning=hiding libtacky's Rust: {:?} failed: {}", cmd, String::from_utf8_lossy(&o.stderr).trim());
            return None;
        }
        Some(String::from_utf8_lossy(&o.stdout).into_owned())
    };

    let members = run(Command::new("ar").arg("t").arg(archive))?;
    let rust: Vec<&str> = members.lines().filter(|m| m.ends_with(".rcgu.o")).collect();
    if rust.is_empty() {
        return None;
    }

    // What the C half calls: undefined in some member that is not Rust.
    let undefined = run(Command::new("nm").args(["-A", "-u", "--format=posix"]).arg(archive))?;
    let mut wanted = BTreeSet::new();
    for line in undefined.lines() {
        // "archive[member]: sym U" or "archive:member: sym U"
        let Some((who, rest)) = line.rsplit_once(": ") else { continue };
        if who.contains(".rcgu.o") {
            continue;
        }
        if let Some(sym) = rest.split_whitespace().next() {
            wanted.insert(sym.to_owned());
        }
    }

    run(Command::new("ar").arg("x").arg(archive).args(&rust).current_dir(&work))?;
    let joined = out.join("tacky-rust.o");
    run(Command::new("ld").arg("-r").arg("-o").arg(&joined).args(&rust).current_dir(&work))?;

    let defined = run(Command::new("nm").args(["-g", "--defined-only", "--format=posix"]).arg(&joined))?;
    let keep: Vec<&str> = defined
        .lines()
        .filter_map(|l| l.split_whitespace().next())
        .filter(|s| wanted.contains(*s))
        .collect();
    let keep_file = out.join("keep.txt");
    std::fs::write(&keep_file, keep.join("\n")).ok()?;
    let hidden = out.join("tacky-rust-local.o");
    // And no COMDAT groups: the one there is (`DW.ref.rust_eh_personality`)
    // would be merged with the binary's same-named group and discarded,
    // leaving the now-local references pointing into nothing. A local
    // symbol has nothing to be merged with, so its section stays its own.
    run(Command::new("objcopy")
        .arg("--remove-section=.group")
        .arg(format!("--keep-global-symbols={}", keep_file.display()))
        .arg(&joined)
        .arg(&hidden))?;

    let copy = out.join("libtacky.a");
    std::fs::copy(archive, &copy).ok()?;
    run(Command::new("ar").arg("d").arg(&copy).args(&rust))?;
    run(Command::new("ar").arg("rs").arg(&copy).arg(&hidden))?;
    let _ = std::fs::remove_dir_all(&work);
    Some(out)
}

fn tacky_root() -> Option<PathBuf> {
    let manifest = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").ok()?);
    let candidates = [
        std::env::var("TACKY_ROOT").ok().map(PathBuf::from),
        // embed/rust/ -> embed/ -> the libtacky checkout this crate is part of.
        Some(manifest.join("..").join("..")),
    ];
    candidates.into_iter().flatten().find(|p| complete(p))
}

/// The archive's name for the target platform. libtacky names the
/// Windows archive apart (`make win-lib` writes dist/libtacky-win.a,
/// cross-built with MinGW) and android.mk's cross-built one likewise
/// (dist/libtacky-android.a); every other platform's is dist/libtacky.a.
fn lib_name() -> &'static str {
    match std::env::var("CARGO_CFG_TARGET_OS").as_deref() {
        Ok("windows") => "tacky-win",
        Ok("android") => "tacky-android",
        _ => "tacky",
    }
}

/// The header and the archive for the target platform (`lib_name`): a
/// checkout with the header but a different platform's archive is not it.
fn complete(root: &Path) -> bool {
    let lib = format!("lib{}.a", lib_name());
    root.join("embed").join("tacky.h").is_file() && root.join("dist").join(lib).is_file()
}
