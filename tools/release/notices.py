#!/usr/bin/env python3
"""THIRD-PARTY: the licence texts of the third-party code in a release
package's binaries (release.mk, issue #128), collected from the sources they
were built from. Standard library only, no network: cargo runs --offline.

    python3 tools/release/notices.py --out FILE --title TEXT
        [--part 'NAME|VERSION|SOURCE[|SOURCE...]' ...]
        [--crates 'MANIFEST|TARGET|CARGO FLAGS' ...] [--rust-doc DIR]

A SOURCE is a text file, or TARBALL:GLOB for the members of a pinned tarball
(the GLOB under the tarball's one top directory). Each must exist: what has
no licence text is an error, never a component left out.

--crates takes every crate that MANIFEST's library links for TARGET (cargo
tree's normal edges, neither build scripts nor proc macros nor tests), with
the licence and notice files the crate ships. A crate that ships none is an
error, but for one under Apache-2.0 or offering it as a choice: that text
names no copyright holder, and it is the Rust toolchain's own copy, under
--rust-doc. Crates of
this repository are its LICENSE's; only their NOTICE is taken. With --crates
the Rust standard library, linked into each of them, comes too, from the
toolchain's COPYRIGHT-library.html.

The same text is written once, under a number the components name.
"""

import argparse
import fnmatch
import glob
import html.parser
import os
import re
import subprocess
import sys
import tarfile

LICENCE_FILE = re.compile(r"(licen[cs]e|copying|copyright|notice|unlicense)", re.I)
# What a crate puts under such a name and is no text (LICENSE.rs, a .png).
NOT_TEXT = re.compile(r"\.(rs|html|png|svg|toml|json)$", re.I)


def fail(msg):
    sys.exit(f"notices.py: {msg}")


class Notices:
    def __init__(self):
        self.parts = []     # (name version, declared licence, [text number])
        self.texts = []
        self.numbers = {}

    def number(self, where, data):
        text = data if isinstance(data, str) else data.decode("utf-8", "replace")
        text = "\n".join(x.rstrip() for x in text.replace("\r\n", "\n").split("\n")).strip("\n")
        if not text.strip():
            fail(f"{where} is empty")
        # A text reflowed or indented differently is the same text.
        key = " ".join(text.split())
        if key not in self.numbers:
            self.texts.append(text)
            self.numbers[key] = len(self.texts)
        return self.numbers[key]

    def add(self, name, declared, numbers):
        if not numbers:
            fail(f"{name} has no licence text")
        self.parts.append((name, declared, sorted(set(numbers))))


def source_texts(name, source):
    """[(where, bytes)] of one SOURCE."""
    if os.path.isfile(source):
        with open(source, "rb") as f:
            return [(source, f.read())]
    tarball, colon, pattern = source.rpartition(":")
    if not colon:
        fail(f"{name} has no licence text: no file {source}")
    if not os.path.isfile(tarball):
        fail(f"{name} has no licence text: no source tarball {tarball}")
    found = []
    with tarfile.open(tarball) as t:
        for m in t:
            if m.isfile() and fnmatch.fnmatchcase(m.name.partition("/")[2], pattern):
                found.append((f"{tarball}:{m.name}", t.extractfile(m).read()))
    if not found:
        fail(f"{name} has no licence text: no {pattern} in {tarball}")
    return found


def linked_crates(manifest, target, flags):
    """[(name, version, declared licence, source directory, ours)] of the
    crates MANIFEST's library links on TARGET. By cargo tree, not cargo
    metadata, which wants the tests' crates downloaded too."""
    cmd = [os.environ.get("CARGO", "cargo"), "tree", "--offline", "--locked", "--manifest-path", manifest,
           "--target", target, *flags, "-e", "normal,no-proc-macro", "--prefix", "none", "--format", "{p}|{l}"]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode:
        fail(f"{' '.join(cmd)} failed (a crate not in CARGO_HOME comes with `make fetch`):\n{r.stderr}")
    crates = set()
    for line in r.stdout.splitlines():
        m = re.fullmatch(r"(\S+) v(\S+?)(?: \((.*)\))?\|(.*?)(?: \(\*\))?", line)
        if not m:
            fail(f"cargo tree says '{line}'")
        name, version, path, declared = m.groups()
        if path and not os.path.isdir(path):
            fail(f"{name} {version} comes from {path}, neither crates.io nor this repository")
        crates.add((name, version, declared, path or registry_dir(name, version), bool(path)))
    if not crates:
        fail(f"cargo tree names no crate of {manifest}")
    return crates


def registry_dir(name, version):
    home = os.environ.get("CARGO_HOME") or os.path.expanduser("~/.cargo")
    found = glob.glob(os.path.join(glob.escape(home), "registry", "src", "*", f"{name}-{version}"))
    if not found:
        fail(f"{name} {version} has no licence text: no source of it in {home}/registry/src")
    return found[0]


def crate_files(root):
    names = {n for n in os.listdir(root) if LICENCE_FILE.match(n) and not NOT_TEXT.search(n)}
    with open(os.path.join(root, "Cargo.toml"), encoding="utf-8") as f:
        names.update(re.findall(r'^license-file *= *"(.*)"', f.read(), re.M))
    files = []
    for n in sorted(names):
        p = os.path.join(root, n)
        files += [os.path.join(p, x) for x in sorted(os.listdir(p))] if os.path.isdir(p) else [p]
    return [f for f in files if os.path.isfile(f)]


def add_crate(notices, crate, rust_doc):
    name, version, declared, root, ours = crate
    files = crate_files(root)
    if ours:
        files = [f for f in files if os.path.basename(f).upper().startswith("NOTICE")]
        if not files:
            return
    if not files and "Apache-2.0" in re.split(r" OR |/", declared):
        files = [os.path.join(rust_doc, "licenses", "Apache-2.0.txt")]
        if not os.path.isfile(files[0]):
            fail(f"{name} {version} ships no licence text, and there is no {files[0]}")
    # A crate whose authors ship none: the text we keep for that very version.
    kept = os.path.join(os.path.dirname(os.path.abspath(__file__)), "licences", f"{name}-{version}.txt")
    if not files and os.path.isfile(kept):
        files = [kept]
    numbers = []
    for f in files:
        with open(f, "rb") as h:
            numbers.append(notices.number(f, h.read()))
    notices.add(f"{name} {version}", declared, numbers)


class RustStd(html.parser.HTMLParser):
    """COPYRIGHT-library.html as text, each licence in it (a <pre>) numbered."""

    BREAKS = {"p", "h1", "h2", "h3", "li", "summary", "div", "details", "br", "ul"}

    def __init__(self, notices):
        super().__init__()
        self.notices, self.out, self.numbers = notices, [], []
        self.pre, self.skip = None, False

    def handle_starttag(self, tag, attrs):
        if tag == "pre":
            self.pre = []
        elif tag == "title":
            self.skip = True
        elif tag in self.BREAKS:
            self.out.append("\n")

    def handle_endtag(self, tag):
        if tag == "pre" and self.pre is not None:
            text, self.pre = "".join(self.pre), None
            if text.strip():
                n = self.notices.number("the Rust standard library's notices", text)
                self.numbers.append(n)
                self.out.append(f" [{n}]\n")
        elif tag == "title":
            self.skip = False
        elif tag in self.BREAKS:
            self.out.append("\n")

    def handle_data(self, data):
        if self.pre is not None:
            self.pre.append(data)
        elif not self.skip:
            self.out.append(data)

    def text(self):
        lines = (" ".join(x.split()) for x in "".join(self.out).split("\n"))
        return "\n".join(x for x in lines if x)


def add_rust_std(notices, rust_doc):
    page = os.path.join(rust_doc, "COPYRIGHT-library.html")
    if not os.path.isfile(page):
        fail(f"the Rust standard library has no licence text: no {page} (RELEASE_RUST_DOC names the toolchain's share/doc/rust)")
    std = RustStd(notices)
    with open(page, encoding="utf-8") as f:
        std.feed(f.read())
    std.close()
    if not std.numbers:
        fail(f"the Rust standard library has no licence text: none found in {page}")
    # Its own page names each of its licences by number, so it stands for them.
    notices.add("Rust standard library", "MIT OR Apache-2.0", [notices.number(page, std.text())])


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--out", required=True)
    p.add_argument("--title", required=True)
    p.add_argument("--part", action="append", default=[])
    p.add_argument("--crates", action="append", default=[])
    p.add_argument("--rust-doc", default="")
    a = p.parse_args()

    notices = Notices()
    for part in dict.fromkeys(a.part):      # two binaries of one package may share one
        name, version, *sources = part.split("|")
        if not name or not version or not sources:
            fail(f"--part '{part}' is not NAME|VERSION|SOURCE")
        numbers = [notices.number(w, d) for s in sources for w, d in source_texts(name, s)]
        notices.add(f"{name} {version}", "", numbers)
    if a.crates:
        add_rust_std(notices, a.rust_doc)
        crates = set()
        for spec in a.crates:
            manifest, target, flags = (spec.split("|") + ["", ""])[:3]
            crates |= linked_crates(manifest, target, flags.split())
        for c in sorted(crates):
            add_crate(notices, c, a.rust_doc)

    out = [a.title, "",
           "The third-party code in these files, and its licences. A number in brackets",
           "is the text of that number below; libtacky's own licence is LICENSE.", ""]
    for name, declared, numbers in notices.parts:
        refs = " ".join(f"[{n}]" for n in numbers)
        out.append(f"{name}{f' ({declared})' if declared else ''} {refs}")
    for n, text in enumerate(notices.texts, 1):
        out += ["", "=" * 78, f"[{n}]", "", text]
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    with open(a.out, "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")
    print(f"{a.out}: {len(notices.parts)} components, {len(notices.texts)} texts")


if __name__ == "__main__":
    main()
