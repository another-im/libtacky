# tacky-tk: the reference client

Tacky in a Tk window, in one file, as small as a working chat client can
be. It exists to be read: every client built on libtacky (a Qt desktop, a
web page, a Swift app) drives the same library through the same methods
and events, and this one does it in Tacky's own language with nothing in
the way. It shows the accounts, the chat list and a conversation, and sends
text. Calls, files, rooms, OMEMO and settings are each a method away in the
same style; libtacky's `schema/tacky.schema.json` names them all (HANDBOOK.md, docs/API.md).

`tacky-tk.tcl` is the whole client. `test.tcl` is its smoke test.

## Running it

From a checkout of libtacky whose `make` has been done (README.md,
"From this clone"), so `_build/ext/` holds the extensions a machine's own
Tcl 9 loads:

```sh
wish9.0 examples/tacky-tk/tacky-tk.tcl              # a profile of its own
wish9.0 examples/tacky-tk/tacky-tk.tcl -transient   # nothing written to disk
```

The profile is `~/.config/libtacky/tacky-tk` (taco's `-app-name`), with the
data and cache roots beside it, so it never shares an account list with
another product on the machine.

## One executable

```sh
make tacky-tk        # -> dist/tacky-tk
./dist/tacky-tk      # on any x86-64 Linux with X11; -transient works the same
```

The same recipe the daemon uses (`tackyd-json` in the root Makefile), with
another-zippy's wish launcher instead of its tclsh: Tk built from source
into the binary, `lib/` and this example as the zipfs image, the static
packages `embed/tackyd_static.c` registers. Inside the image the example's
`_build/ext/` glob finds nothing and `package require sqlite3` (and
`tackykeyring`) resolves to the linked-in archive, which is why the file needs no change to be run
either way. From the superproject: `make -f build.mk tacky-tk` in the
linux container (`docker/run.sh linux`), which is where the shipped one is
built.

## What it shows

1. **Boot.** `package require libtacky`, then `tacky_init` with the four
   options a host has to settle: whether stores live on disk, which
   product owns the profile, what the client calls itself on the wire, and
   which media backend calls run on (`auto`: webrtc or datachannel, whichever the
   build carries; `remote` when it carries neither, since this client draws no calls).
   From here on `tacky` is the library.
2. **Accounts.** `account list` answers the bare JIDs; `account add` and
   `account enable` take a new one; `observe conn <State>` answers the
   connection state at once and on every change.
3. **The chat list.** `chatlist get` answers every row with its newest
   message and unread count; `<Item>` replaces one row, `<Remove>` drops
   one, `<Changed>` says to read the list again.
4. **A conversation.** `message history` answers the newest page; `<New>`
   is each message stored from then on, ours echoed back as well as
   theirs; `<Status>` moves a sent message's mark; `message send` sends,
   `message mark_own_read` moves the read watermark.
5. **Errors.** A method that fails after answering nothing reports as
   `error <MethodError>`; a background error is Tk's own dialog.

The four verbs, as the file's header lists them:

```
tacky <module> <method> -key value ...              a notify: no answer
tacky <module> <method> ... -command CMD            a request: CMD gets the answer
tacky listen ?-tag T? <module> <Event> ?-key v? CMD CMD gets each event's args
tacky observe ...                                   listen, and the current value at once
```

An event's arguments come as one `-key value` list, so `dict get $ev -acc`
reads them. A request's answer is what the schema says: a list, a dict or
a word. `unlisten T` drops every listener and pending answer tagged `T`,
which is how the client changes account or chat cleanly.

In this interpreter a method without `-command` answers in place (the read
watermark uses that); with `-command` the same code also works when Tacky
runs in a thread (`tacky_init_threaded` in `lib/libtacky/tacky.tcl`); a
separate process is the JSON daemon's (`examples/tackyd-json`).

## The test

`test.tcl` runs the client under a display with `-transient`, adds an
account on a domain that cannot resolve, and checks that the window came
up, the state went to `connecting` or `waiting`, the chat list is empty and
the dialogs open and close. No server is started. `make test-tk-example`
runs it under Xvfb and skips when `wish9.0` or `xvfb-run` is missing.
