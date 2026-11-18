## Ways to run it

All three speak the same requests and events.

### C library

`make` builds `dist/libtacky.a`: the Tcl interpreter, the scripts and every
native part in one archive. Link the host with a C++ linker (`g++`,
`clang++`). The API is `embed/tacky.h`:

    tacky *tacky_create(const char *const *backend_args, tacky_emit_fn emit, void *ud);
    void   tacky_send(tacky *t, const char *json, size_t len);
    void   tacky_destroy(tacky *t);
    void   tacky_destroy_wait(tacky *t, unsigned int max_ms);

- `tacky_create` starts the backend on its own thread. `backend_args` is a
  NULL-terminated list of options, such as `"-transient", "0"` or
  `"-data-dir", path`. The default profile is throwaway; an app that keeps
  its data passes `"-transient", "0"` and an `-app-name`.
- `tacky_send` queues one JSON request. It copies the bytes and may be
  called from any thread.
- `emit` receives one JSON reply or event on the backend's thread. Copy the
  bytes and return quickly.
- If startup fails, the backend emits `["event","backend","Dead",{"error":"..."}]`.
  Destroy the handle anyway.
- `tacky_destroy` stops the backend. No callback fires after it returns.
- `tacky_destroy_wait` is `tacky_destroy` with the host's own bound, in
  milliseconds. `tacky_destroy` waits two seconds and leaves a slower
  destroy to finish on its own; a host about to end its process passes a
  generous bound (15000, say), or the process's exit runs under a destroy
  still writing its store. 0 is no bound: a destroy that never ends never
  returns.

### JSON subprocess

`make tackyd-json` builds `dist/tackyd-json`, which speaks the same JSON on
stdin and stdout. Each message is a byte count, a newline, then the UTF-8
payload:

    msg='["account", "list", {}, 1]'
    printf '%d\n%s' ${#msg} "$msg" | dist/tackyd-json; echo

Options are passed as `--name value`, for example `--transient 0` or
`--data-dir DIR`. Logs go to stderr or `--debug-file`, never to stdout. EOF,
SIGTERM or SIGINT closes every session and exits.

### Tcl, in process

    package require tacky::driver
    tacky_init {*}$backendArgs
    tacky listen  ?-tag T? module <Event> ?-field value ...? command
    tacky observe ?-tag T? module <Event> ?-field value ...? command
    tacky unlisten T
    tacky module method ?-arg value ...? ?-command cb? ?-onerror ecb?

`observe` is `listen` plus the current value at once. This is for tests and
development; it skips the schema's checks.

A method's error reaches `-onerror`, whether the call fails at once or a
server refuses it later. With a `-command` and no `-onerror` it is an
`error <MethodError>` naming the module, the method and the account, so a
caller waiting on `-command` always hears back.

### WebSocket

A Tcl program can open a WebSocket of its own beside the XMPP stream,
with the same dial, proxy and certificate checks:

    set ws [tacky::core::net::ws::connect wss://example.org/socket \
                -protocols {chat} -command opened -event heard]
    $ws send -text hello
    $ws close

`opened` gets `{ok 1 ...}` or `{ok 0 kind K error E}`; `heard` gets each
text or binary message, pongs, and last a `close` with its code. Messages
are limited to 1 MiB. In the browser build the page's own WebSocket is
used, and extra headers and pings are not available.

### Headless: tackyd

`make tackyd` builds `dist/tackyd`, the same library running a Tcl program
with no UI: `tackyd SCRIPT ?ARG ...?`, or one of the programs it carries,
`tackyd directory`, `tackyd stickers` and `tackyd companion`.

**A Delta Chat companion.** `tackyd companion run` signs in as the user
beside their OpenPGP client and translates between the domain's Delta
Chat gateway and it (docs/modules/chatmail.md, "Companion"):

    tackyd companion run -acc ann@example.net -password-file ~/.ann-pass \
        -data-dir /var/lib/companion/ann -mode ox -backup-code-file ~/.ann-code

- `-mode`: `ox` for XEP-0374 clients (Gajim, Profanity, the default),
  `legacy` for XEP-0027 (Dino), `both`. It sets `chatmail_companion`.
- The account's OpenPGP key must be on the companion: `-backup-code-file`
  (the code from `ox backup`) restores it when the device has none, or
  verify the companion from another device.
- `-data-dir` keeps the device across restarts. Without it each start is a
  new device, and mail that came while it was stopped is not relayed.
- `-password`, `-backup-code` and the environment variables
  `TACKY_COMPANION_PASSWORD`, `TACKY_COMPANION_BACKUP_CODE` work too; files
  keep secrets off the command line. `-tls-ca`, `-connect-host` and
  `-connect-port` are for a test server.
- It runs until stopped and logs to stderr. Exit 2 is a usage error, 1 a
  sign-in the server refused.

## Storage layout

Three directories, each overridable with `-config-dir`, `-data-dir` and
`-cache-dir`. `-app-name myapp` adds `myapp` as the last path component.

|        | Linux                              | macOS                                          | Windows                                |
| ------ | ---------------------------------- | ---------------------------------------------- | -------------------------------------- |
| config | `$XDG_CONFIG_HOME/libtacky/<app>`  | `~/Library/Application Support/libtacky/<app>` | `%APPDATA%\libtacky\<app>`             |
| data   | `$XDG_DATA_HOME/libtacky/<app>`    | `~/Library/Application Support/libtacky/<app>` | `%LOCALAPPDATA%\libtacky\<app>\data`   |
| cache  | `$XDG_CACHE_HOME/libtacky/<app>`   | `~/Library/Caches/libtacky/<app>`              | `%LOCALAPPDATA%\libtacky\<app>\cache`  |

- config: the account list.
- data: one encrypted database per account and the downloaded files.
- cache: anything that can be rebuilt.

### Two tiers

An encrypted store can be split in two with `storage split`:

- The call tier: the account list in the config directory, under the key
  in `accounts.db.keys`. It holds what signing in needs.
- The main tier: every account's database, under a second key in
  `data.keys`. It holds the history, the contacts and the encryption keys.

Give the main tier's device slot a key the platform releases only with the
person present (Face ID, Windows Hello, a fingerprint), as `mainKey`, and
keep the call tier's device key ungated. Then:

- `storage unlock` with the call tier's key alone answers status `call`:
  calls can be signed in and answered, nothing else is readable. Keep the
  UI locked.
- `storage unlock` with `mainKey` (or the passphrase, or the PIN with
  `mainDeviceKey`) opens everything, from `locked` or from `call`. A call in
  progress is not dropped. A PIN or passphrase in the request is checked
  even when `mainKey` opens the main tier: a wrong one is `incorrect pin`,
  and the store stays in `call`.
- Never send the call tier's key as `mainKey` or `mainDeviceKey`: `split`,
  `set_pin` and `set_device_key` refuse it, and an unlock does not store it.
- On a split store a PIN always goes with `mainDeviceKey`: `set_pin`, and
  `split` with a `pin`, refuse one without it (since 1.1.5), since data.keys'
  PIN slot would then open to the six digits alone.
- `storage info` says `split`, `tier` and the main tier's slots.
- `storage close_main` closes the main tier again, from `unlocked` to
  `call`: for a host that drops the main tier's key when the device locks
  and asks for it at the next show. It waits while a call is up or a file
  is on its way (`pending` says which) and then closes by itself, unless
  cancelled.
- In `call` every message that is not a call is kept sealed in the account
  list's database, to a key only the main tier holds, and filed into the
  history when the main tier opens: receipts, markers and encrypted
  messages too. `notify <Sealed>` says who wrote, never what; names and
  mutes are in the closed tier, so they are yours to apply. Since 1.1.20
  `notify <SealedRead>` says a chat was read or written on another device
  (our own send's carbon, a `<displayed/>` marker's, a XEP-0490 read
  position), so you can withdraw what you told of it. An account
  whose main tier has not been opened since this release has no such key
  yet, and an inbox past 50,000 messages or 64 MiB is full: then messages
  are dropped as before, and only the archive (MAM) brings them back.
- Since 1.1.9 each fresh session in `call` also walks the account's
  archive (MAM) forward from where the account last was, and seals what
  it finds the same way, a page at a time: what the server kept while no
  session took it live (a process frozen behind the lock screen, a start
  for a push alone) is in by the time the main tier opens.
  `message <CatchupStarted>` and `<CatchupDone>` with an empty `jid` say
  when it runs, so a host that connects in `call` for a push can stop once
  it is done. Where it starts is one archive id and its time, kept in the
  account list's database, readable with the call tier's key; nothing
  else of the messages is.

A store that was never split works as before.

## Requests, replies, events

A request is a module, a method, the arguments and an optional token:

    ["account", "add", {"acc": "user@example.com", "password": "secret"}]
    ["account", "list", {}, 1]

With a token, the request gets one reply:

    ["result", 1, ["alice@example.com", "bob@example.com"]]
    ["error", 1, "no such account: nobody@example.com"]

Without a token, nothing comes back, and errors arrive as
`error <MethodError>`.

Methods come in two kinds:

- A request, shown as `-> type`, replies with that type.
- A notify never replies. Its outcome arrives as events.

Events arrive on their own:

    ["event", "message", "New", {"acc": "me@host", "jid": "peer@host", "message": {...}}]

Per-account events carry `acc`. To get the current state instead of waiting
for a change, call a getter or the module's `pull`:

    ["conn", "pull", {"acc": "me@host", "event": "State"}]

## History from a gateway's contacts

Some contacts keep an archive of their own: a gateway's users (XEP-0100)
can answer XEP-0313 at their own JID, with the history of the other
network. libtacky reads it with nothing for the host to do:

- Paging back with `message history -before` past the oldest message your
  server's archive holds goes on in the contact's archive.
- Opening a chat (a `message history` with no cursor) fills in, from the
  contact's archive, what came after the newest message held. The first
  time a chat is filled it reads back from the contact archive's newest
  instead (at most 200 messages, or down to the oldest message held), so
  a message dropped earlier between two held ones turns up. The fill
  runs inside `message <CatchupStarted>` and `<CatchupDone>` for that
  chat, so reload the open chat on `<CatchupDone>` as after a catch-up.

A message both archives hold is stored once. A contact that refuses its
archive is left alone for a day.

A gateway asks for its users' presence on their behalf. A subscription
request from a user of a gateway the account is subscribed to (the
gateway's domain in the roster at `to` or `both`) is approved without a
question, and asked back so it ends at both: `roster <Subscribe>` comes
with `preauth` 1, which a host shows as done rather than as a request.
A JID the account blocks is never approved this way.
