## Ways to run it

Three ways to run the backend. All of them speak the same requests and
events, so the rest of this document applies whichever you pick.

### C library

`make` builds `dist/libtacky.a`, one archive with the Tcl interpreter, the
script tree and every native piece inside, so link order does not matter;
it holds C++ (the webrtc backend is loaded at run time, but the archive's
own C++ runtime is needed), so link the host with `g++` or `clang++`. The
ABI is `embed/tacky.h`, three functions:

    tacky *tacky_create(const char *const *backend_args, tacky_emit_fn emit, void *ud);
    void   tacky_send(tacky *t, const char *json, size_t len);
    void   tacky_destroy(tacky *t);

- `tacky_create` starts the backend on its own thread and returns at once.
  `backend_args` is a NULL-terminated array of constructor options
  (`"-transient", "0"`, `"-data-dir", path`, ...), or NULL. The backend
  defaults to `-transient 1`, a throwaway profile, so an app that keeps its
  data passes `"-transient", "0"` and an `-app-name`.
- `tacky_send` queues one complete JSON request; the bytes are copied, the
  caller keeps them. Callable from any thread.
- The emit callback delivers one complete JSON reply or event, on the
  backend's thread: copy the bytes out before returning (they are invalid
  afterwards), hand them to your own loop, do not block.
- Startup failure: the backend emits
  `["event","backend","Dead",{"error":"..."}]` and goes dead; no replies
  arrive, and the handle must still be destroyed.
- `tacky_destroy` stops the backend, joins the thread and frees the handle.
  No callback fires after it returns, so `ud` may be freed then.

`make host-swift` wraps the same three functions for Swift
(`TackyWire.swift`, generated from the schema like `api.ts` for the web
client).

### JSON subprocess

`make tackyd-json` builds `dist/tackyd-json` (`make` alone does not): a
small C program (`embed/tackyd.c`) that links `libtacky.a` and moves
frames between its stdin and stdout and the three functions above. Each
message is length-prefixed:

    <byte_count>\n<payload>

The payload is UTF-8 and the count is bytes, not characters. Read:
`len = readline()`, `data = read(len)`, decode UTF-8; repeat. Write:
`body = payload.encode("utf-8")`, then `write(str(len(body)) + "\n" + body)`;
flush. A count that is not a decimal number means the stream is out of step
(a writer that counted characters) and nothing after it can be framed again,
so the daemon says so on stderr and exits.

    msg='["account", "list", {}, 1]'
    printf '%d\n%s' ${#msg} "$msg" | dist/tackyd-json; echo

EOF on stdin, SIGTERM or SIGINT ends the daemon politely: every session
closes with a stream footer first, then it exits 0. The daemon takes the
backend's options as arguments, `--name value` or `-name value`
(`--transient 0`, `--data-dir`, `--debug-level`, ...; the names are the
constructor's below). Logs go to stderr or `--debug-file`, never to stdout,
which is the wire.

### Tcl, in process

A Tcl program loads `package require tackydriver` and runs taco in its own
interpreter, on the same thread; the test suites and the reference Tk client
(`examples/tacky-tk`, run with `wish9.0` from a checkout) do:

    tacky_init {*}$backendArgs      ;# ::tacky over a new taco
    tacky listen  ?-tag T? module <Event> ?-field value ...? command
    tacky observe ?-tag T? module <Event> ?-field value ...? command
    tacky unlisten T
    tacky module method ?-arg value ...? ?-command cb? ?-onerror ecb?

`listen` runs `command` with each matching event's arguments appended, the
`-field value` pairs filtering on them (`-acc`, `-jid`); `observe` is `listen`
plus the current value at once, for the events a module can `pull`.
Tcl keys take a `-` and event names take `<>`; the JSON wire carries both
bare. A reply goes to `-command`, an error to `-onerror`, else to the
`error <MethodError>` event. Nothing here crosses the wire, so the
schema's allow-list does not apply: this is a way to develop and test
against taco, not to ship a client.

## Storage layout

Three roots, set with `-config-dir`, `-data-dir` and `-cache-dir`, each
falling back to a platform default under the product's name: with
`-app-name myapp`, every root gains `myapp` as a leaf, so two products on
one machine keep their accounts, stores and XMPP resources apart. Without
one the roots are libtacky's own. All three are created mode 0700 where
file modes exist.

|        | Linux                              | macOS                                          | Windows                                |
| ------ | ---------------------------------- | ---------------------------------------------- | -------------------------------------- |
| config | `$XDG_CONFIG_HOME/libtacky/<app>`  | `~/Library/Application Support/libtacky/<app>` | `%APPDATA%\libtacky\<app>`             |
| data   | `$XDG_DATA_HOME/libtacky/<app>`    | `~/Library/Application Support/libtacky/<app>` | `%LOCALAPPDATA%\libtacky\<app>\data`   |
| cache  | `$XDG_CACHE_HOME/libtacky/<app>`   | `~/Library/Caches/libtacky/<app>`              | `%LOCALAPPDATA%\libtacky\<app>\cache`  |

config holds the account list; data one SQLCipher database per account
(`<jid>.aps`) and the downloaded attachments; cache only what can be
regenerated. The data key that opens the databases is sealed in the keyring
file beside them (`<store>.keys`, Argon2id), under a passphrase, a PIN or a
device key: that is the [storage](#storage) module. `-transient 1` (the
default) uses a throwaway profile that is deleted on exit.

## Requests, replies, events

A request is a JSON array: a module, a method, an object of keyword
arguments, and an optional token.

    ["module", "method", {"arg1": "val1", ...}]
    ["module", "method", {"arg1": "val1", ...}, token]

The token (any integer) asks for a reply tagged with that same token. Leave
it off and the request is fire-and-forget: no reply, and an error reaches the
`error <MethodError>` event instead. Only the methods in the schema are
dispatched: a module or method not there, or an argument the schema does not
name, is refused with an error reply (or dropped with an event) before it
reaches the client. Arguments typed `base64` are decoded to bytes before
dispatch; `bool` takes `true`/`false`, `1`/`0` and their string forms. The
backend is otherwise untyped on the way in: `5` and `"5"` mean the same.

    ["account", "add", {"acc": "user@example.com", "password": "secret"}]
    ["account", "list", {}, 1]

A request with a token gets at most one reply: a result if it worked, an
error if it did not.

    ["result", token, data]
    ["error", token, message]

    ["result", 1, ["alice@example.com", "bob@example.com"]]
    ["error", 1, "no such account: nobody@example.com"]

The reference below marks every method as one of two kinds. A *request*
(`-> type`) answers its token with a result of that type. A *notify* has no
arrow and never answers: `account add` says nothing back, a bad password
arrives as `conn <AuthError>`, a success as `conn <State>`. A notify sent
with a token gets a result only when it fails synchronously (an error
reply); otherwise the token is never answered, so do not wait on it.

Events are pushed whenever something happens; they are not tied to a
request.

    ["event", "module", "EventName", {payload}]
    ["event", "message", "New", {"acc": "me@host", "jid": "peer@host", "message": {...}}]

Subscription and filtering are the host's business. Per-account events
carry an `acc`; most hosts filter on it. When you want the current state
rather than the next change, call a getter, or the module's `pull` where it
has one (`conn`, `message`, `omemo`, `otr`, `setting`): it re-fires the named
event with the value as it stands now.

    ["conn", "pull", {"acc": "me@host", "event": "State"}]
