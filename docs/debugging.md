**The log.** Every backend writes one log through `jlog`, redacted
(passwords, PINs, tokens and OMEMO keys never reach it; `lib/taco/redact.tcl`).
Without a file it goes to the host's stderr. The constructor options
`-debug-level` (`none`, `error`, `warning`, `info`, `debug`; `warning` by
default) and `-debug-file` set it at start; `dist/tackyd-json` takes them as
`--debug-level` and `--debug-file`. At run time the `log` module does the
same from the host: `log set_level`, `log set_file` and `log set_enabled`,
`log get_file`, and `log read` hands back the file's tail for a log screen.
The native layers log through the same file at their own levels:
`log set_native_level {source, level}` for `libdatachannel`, `rtcma`,
`rtcmv` and `webrtc`, or the matching `-<source>-debug-level` constructor
options. The session's own lines, the stream core's among them (what it
resolved, which address it dialled, the TLS upgrade), are Tcl's, filed
under `::tacky::session` at the level `log set_level` sets. `log write` puts a host's own
line into the same file, so one file tells the whole story.

**The stream.** `account xml_console {acc, enabled: true}` turns on
`account <XmlConsole>`: every top-level element written to or read from the
account's stream, stream headers and SASL included, credentials redacted.
A console opened after the fact has history only if it was asked for: with
the installation setting `xml_console_backlog` at N (`setting set {key:
xml_console_backlog, value: 500}`), each account's session keeps the last N
elements, rendered and redacted the same way and 2 MiB of text at most,
while the console is closed, and `xml_console`'s reply carries them as
`backlog` (oldest first, `{dir, xml, bytes, ts}`); the events follow from
there. Like the console it is per account and in memory only: never stored,
never logged, gone with the process; 0 (the default) keeps nothing.
`debugtap on` is the lower tap for a stanza console: `<Stanza>` events as
they pass, and `debugtap write` sends a raw stanza through it.

**Reproducing by hand.** `dist/tackyd-json` (`make tackyd-json`) is the
whole backend as a process that reads length-prefixed JSON on stdin (Using
the backend); a request typed into it is the shortest reproduction of a bug.
The Tk example is the same backend behind a window: `wish9.0
examples/tacky-tk/tacky-tk.tcl -transient` runs from a checkout against the
extensions in `_build/ext/`. Both take the `--debug-*` flags.

**A failing test.** `tclsh9.0 tests/run.tcl -v test_<name>` prints the
failing case with its expected and actual result and the Tcl stack. The
suites' peers are in `tests/taco/`: `mock_conn` records every stanza the
client sent and answers what the test scripts, so a protocol bug is
reproduced by scripting the peer, not by running a server. A Rust failure is
`cargo test -p tacky-core <name>` in the container (`docker/run.sh bash`,
then `cargo` with `--manifest-path Cargo.toml`); a C extension's is its
`tests/` under `ext/<name>/`, run by `make test-<name>`.

**Background errors.** An error in a callback that no `-onerror` catches
reaches `jlog` through `bgerror` and the host as `error <Background>`; a
method's error without a token is `error <MethodError>`. Both carry the
redacted stack.

**Builds.** A dependency that will not fetch or compile is named by the
goal that owns it (`make help`); `docker/run.sh bash` gives the toolchain
shell to retry a step in, every tree under `_build/linux/`. `make test-build`
checks the makefiles themselves. A certificate problem on a test server is
the `<CertificateUntrusted>` event with its reason and `sha256`, answered
with `trust_certificate` or `ignore_certificate_errors`.
