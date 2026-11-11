# Building on FreeBSD

FreeBSD 15 builds the Rust crates and the Tcl extensions (`make floor`) and
runs the reference Tk client, `examples/tacky-tk`, on the machine itself:
no container and no media backend. Tested on FreeBSD 15.1-RELEASE, amd64,
on 2026-11-10.

## Packages

    pkg install gmake bash git rust pkgconf curl harfbuzz \
        libX11 libXext libXft libXScrnSaver libXcursor fontconfig freetype2

The packaged Rust (1.98.1 on 15.1) is enough: the crates ask for 1.91.
`xorg-vfbserver` and `xauth` as well for running the Tk client without a
display.

## Tcl 9.1, Tk 9.1 and tcllib

FreeBSD packages Tcl and Tk 9.0 only. Build 9.1 into a prefix of its own,
so it never meets a packaged Tcl; `/opt/tcl91` here. Check each tarball
against its SHA-256 first: `tcl.mk` pins Tcl's (`TCL_SHA256`) and tcllib's
(`TCLLIB_SHA256`); Tk is not pinned anywhere.

    tar xzf tcl9.1.0-src.tar.gz && cd tcl9.1.0/unix
    ./configure --prefix=/opt/tcl91 && gmake -j8 && sudo gmake install

    tar xzf tk9.1.0-src.tar.gz && cd tk9.1.0/unix
    ./configure --prefix=/opt/tcl91 --with-tcl=/opt/tcl91/lib --disable-zipfs
    gmake -j8 && sudo gmake install

    tar xzf tcllib-2.0.tar.gz && cd tcllib-2.0
    ./configure --prefix=/opt/tcl91 --with-tclsh=/opt/tcl91/bin/tclsh9.1
    sudo gmake install-libraries

Tk 9.1 wants HarfBuzz for its bidirectional text, and `--disable-zipfs`
when built against an installed Tcl (its library zip needs Tcl's build
tree). tcllib is what the client loads at start (snit, base64).

## The build

From the checkout:

    export ANOTHER_IM_TCLSH9=/opt/tcl91/bin/tclsh9.1
    export ANOTHER_IM_TCL9_INCLUDE=/opt/tcl91/include
    export ANOTHER_IM_TCL9_STUB=/opt/tcl91/lib/libtclstub.a
    gmake HOST=1 MEDIA_BACKEND=none floor

`HOST=1` on every `gmake`: without it the Makefile hands the goal to
libtacky's Linux container. `floor` ends with a load check that prints
`ok` for `tacky::xmpp`, `tacky::xmpp::client` and `tacky::core::wire`.

Every end-to-end encryption protocol is built unless its `WITH_*` knob
leaves it out (`WITH_OTR=0` and the others, `protocols.mk`); `gmake HOST=1
config` prints what a build carries. The tree tried was 1.2's: the crates
1.3 adds, tacky-otr, tacky-mtproto and tacky-matrixrtc, have not been built
on FreeBSD yet.

## The Tk client

    /opt/tcl91/bin/wish9.1 examples/tacky-tk/tacky-tk.tcl

Its smoke test, headless:

    Xvfb :99 -nolisten tcp &
    DISPLAY=:99 /opt/tcl91/bin/wish9.1 examples/tacky-tk/test.tcl

It prints `tacky-tk smoke: ok`. Calls are off: the build has no media
backend.

## The Tcl suites

    /opt/tcl91/bin/tclsh9.1 tests/run.tcl -j 8

What differs from Linux (7841 of 7892 passed on 15.1):

- The suites that play the server with tdom do not load: FreeBSD has no
  tdom package.
- `test_jinglefile_s5b.tcl` needs the loopback addresses 127.0.0.2 to
  127.0.0.30, which FreeBSD does not answer on until they are aliases of
  `lo0`:

      for i in $(seq 2 30); do sudo ifconfig lo0 alias 127.0.0.$i/32; done

  With them, SOCKS5 file transfers still fail, five to nine of the
  suite's tests, a different set each run: the file never arrives and the
  suite takes minutes (seconds on Linux). Not yet understood. A transfer
  that fails over SOCKS5 goes on by IBB or an upload.
- `test_https.tcl`'s `http-connect-deadline-and-cancel` fails: its connect
  that hangs is one to a full listen queue, which Linux leaves unanswered
  and FreeBSD resets.

## Not tried on FreeBSD yet

The media backends (webrtc and datachannel), `dist/libtacky.a` and
`dist/tackyd-json` (`gmake HOST=1 all`), and the gate and the integration
rigs, which run Linux containers.
