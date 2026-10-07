## The log

Passwords, PINs, tokens and keys never reach the log. Without a file, it
goes to stderr.

- At start: `-debug-level` (`none`, `error`, `warning`, `info`, `debug`) and
  `-debug-file`. `tackyd-json` takes `--debug-level` and `--debug-file`.
- At run time: `log set_level`, `log set_file`, `log read`.
- Native layers: `log set_native_level {source, level}` for `rust`,
  `libdatachannel`, `rtcma`, `rtcmv` and `webrtc`.
- `log write` adds a line of the host's own.

## The XML stream

    ["account", "xml_console", {"acc": "me@host", "enabled": true}]

This streams every element in and out as `account <XmlConsole>`, with
credentials hidden. To get recent history when the console opens, set
`xml_console_backlog`:

    ["setting", "set", {"key": "xml_console_backlog", "value": 500}]

## Reproducing a bug

- Type the request into `dist/tackyd-json`.
- Or run the Tk example: `wish9.0 examples/tacky-tk/tacky-tk.tcl -transient`.

## A failing test

    tclsh9.0 tests/run.tcl -v test_<name>
    cargo test -p tacky-core <name>        # inside docker/run.sh bash

## Uncaught errors

They arrive as `error <Background>` or `error <MethodError>`, with the
stack.
