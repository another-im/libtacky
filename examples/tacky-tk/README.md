# tacky-tk: the reference client

Tacky in a Tk window, in one file, as small as a working chat client can
be. It exists to be read: every client built on libtacky (a Tauri desktop
shell, a web page, a Swift app) drives the same library through the same methods
and events, and this one does it in Tacky's own language with nothing in
the way. It shows the accounts, the chat list and a conversation, and sends
text. Calls, files, rooms, OMEMO and settings are each a method away in the
same style; libtacky's `schema/tacky.schema.json` names them all (the
handbook, `make handbook`).

`tacky-tk.tcl` is the whole client. `test.tcl` is its smoke test.

## Running it

From a checkout of libtacky whose `make` has been done (README.md,
"How to use it"), so `_build/ext/` holds the extensions a machine's own
Tcl 9 loads:

```sh
wish9.0 examples/tacky-tk/tacky-tk.tcl              # a profile of its own
wish9.0 examples/tacky-tk/tacky-tk.tcl -transient   # nothing written to disk
```

The profile is `~/.config/libtacky/tacky-tk` (backend's `-app-name`), with the
data and cache roots beside it, so it never shares an account list with
another product on the machine.

## Where it runs

Only from a checkout, under the machine's own `wish9.0`: it loads
`tests/driver` and the rest of `tacky/` from the tree beside it and the C
extensions from `_build/ext/`. There is no one-file build of it; the
backend ships as `dist/libtacky.a` for hosts that link it and as
`dist/tackyd-json` for hosts that spawn it, and neither carries Tk.

## What it shows

1. **Boot.** `package require tacky::driver` (`tests/driver`), then
   `tacky_init` with the four options a host has to settle: whether stores
   live on disk, which product owns the profile, what the client calls itself on the wire, and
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
watermark uses that); with `-command` the answer comes through the same
callback tokens a host over the JSON contract gets (`tacky/core/wire.tcl`), so
the code reads the same either way.

## The test

`test.tcl` runs the client under a display with `-transient`, adds an
account on a domain that cannot resolve, and checks that the window came
up, the state went to `connecting` or `waiting`, the chat list is empty and
the dialogs open and close. No server is started. `make test-tk-example`
runs it under Xvfb and skips when `wish9.0` or `xvfb-run` is missing.
