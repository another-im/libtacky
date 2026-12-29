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
  its data passes `"-transient", "0"` and an `-app-name`, and turns the
  store's encryption on ([Storage layout](#storage-layout)).
- Calls need a media backend, `-media-backend`: `webrtc`, `datachannel`,
  `host` (your app's own stack), `remote` (a browser page's), or `auto`, the
  one of the first two this build has. Without the option it is `auto`
  (since 1.5.0; an older library does not start without it). Where none
  opens, calls are off and the rest works; `media status` says why.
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

    # from a built checkout, ROOT
    lappend auto_path ROOT/tacky ROOT/tests/driver {*}[glob -type d ROOT/_build/ext/*]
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

Both are called with the handle first. `opened` then gets `{ok 1 ...}` or
`{ok 0 kind K error E}`; `heard` gets each text or binary message, pongs,
and last a `close` with its code. Messages are limited to 1 MiB. In the browser build the page's own WebSocket is
used, and extra headers and pings are not available.

### Headless: tackyd

`make tackyd` builds `dist/tackyd`, the same library running a Tcl program
with no UI: `tackyd SCRIPT ?ARG ...?`, or the program it carries,
`tackyd stickers`.

A program with a C extension of its own (since 1.5.0) names it in a table and
links `dist/tackyd_main.o`, as it is, beside the archive (`embed/tackyd.h`):

    #include "tackyd.h"
    extern int Mine_Init(Tcl_Interp *);
    const TackydPackage tackyd_packages[] = {{"Mine", Mine_Init}, {NULL, NULL}};

    cc -c -I_build/local/include -Iembed packages.c mine.c
    c++ -o program packages.o mine.o dist/tackyd_main.o dist/libtacky.a \
        -pthread -ldl -lz -lm -lrt

`make lib` writes the object. `tcl.h` is the one the build made, in
`_build/local/include`. `dist/embed-cflags` holds the flags the archive was compiled with, for a host
that compiles an entry point of its own over `embed/extensions.h`.

### Parts for a gateway

A gateway is a component (`tacky::xmpp::component`,
tacky/xmpp/services/component/README.md). Since 1.5.0 the library has the parts most of
them need, none of which loads a client or a store:

- `jid nick-safe NAME` makes a foreign name into a nick every server routes,
  `jid nick-fold NICK` gives the form two nicks are the same by.
- `tacky::xmpp::component upload` finds the server's upload service and gets
  slots from it.
- `tacky::xmpp::share::read` and `::nodes` read and write the files a message
  shares.
- `tacky::core::child` runs a helper program and speaks JSON lines with it.

## Storage layout

Three directories, each overridable with `-config-dir`, `-data-dir` and
`-cache-dir`. `-app-name myapp` adds `myapp` as the last path component.

|        | Linux                              | macOS                                          | Windows                                |
| ------ | ---------------------------------- | ---------------------------------------------- | -------------------------------------- |
| config | `$XDG_CONFIG_HOME/libtacky/<app>`  | `~/Library/Application Support/libtacky/<app>` | `%APPDATA%\libtacky\<app>`             |
| data   | `$XDG_DATA_HOME/libtacky/<app>`    | `~/Library/Application Support/libtacky/<app>` | `%LOCALAPPDATA%\libtacky\<app>\data`   |
| cache  | `$XDG_CACHE_HOME/libtacky/<app>`   | `~/Library/Caches/libtacky/<app>`              | `%LOCALAPPDATA%\libtacky\<app>\cache`  |

- config: the account list.
- data: one database per account and the downloaded files. `account remove`
  deletes the database; the files stay, as accounts share them.
- cache: anything that can be rebuilt.

**A new profile is not encrypted.** Until your app asks for it, the databases
are plain SQLite: anyone who can read the files can read the messages, the
OMEMO keys and the account's password (`accounts.db`). Turn encryption on at
the first start, before the first `account add`, with one of a passphrase, a
PIN or a 32-byte key (base64) kept in the platform's key store:

    ["storage", "status", {}, 1]                            → "plaintext"
    ["storage", "encrypt", {"key": "base64 of 32 bytes"}, 2]

From then on every database is SQLCipher's, and each start finds `storage
status` at `locked` until `storage unlock` with the same secret. A lost
secret is lost data. `storage encrypt` works later too and converts what is
there; the sessions reconnect. The throwaway profile (`-transient 1`, the
default) keeps its databases in memory and has nothing to encrypt.

To ask for the passphrase, the PIN or the device key again while the store
is open, use `storage verify` (since 1.5.0): it fails as `storage unlock`
does (`incorrect pin`) and changes nothing. The library keeps no count of
wrong PINs, for `unlock` or `verify`. If your app limits them, count both
together.

### Backup and restore

`storage export` writes the whole installation to one file: `sealed` under a
passphrase, or `plain`, which anyone can read, passwords included unless
`passwords` is 0. `storage import` restores either onto a fresh install (no
accounts, not encrypted). The restored store is encrypted from the start:
the `passphrase` given to `import` is its first secret, also for a plain
file, and a `pin` can be added.

A restored profile is a new device. It has the messages, contacts,
bookmarks, settings and the trust given to contacts' keys. It does not have:

- the user-agent id and the FAST token: new ones are made at the next
  sign-in, with the password. An account that signed in without one (a FAST
  token or OAuth alone), or whose backup left the passwords out, has to be
  signed in again;
- the OMEMO identity and sessions: it publishes a new device, and messages
  sealed to the old one alone cannot be read;
- the account's own Matrix and OpenPGP keys, and the secret chats;
- push registrations: register again with `push enable`;
- caches and downloaded files: fetched again when needed.

The enabled accounts connect as soon as the restore is done, the way they did
before (since 1.5.0): through the same `proxy`, Tor or I2P, to the same host,
with the same `sasl2`, held to the sign-in they had reached. Where the proxy
or Tor cannot be reached on the new device, they stay offline and never
connect directly. Two things to tell the user:

- A backup written before 1.5.0 says nothing of a proxy, Tor or I2P, and the
  library cannot know there was one: those accounts connect directly, unless
  they are restored with `enable` 0 (below).
- A proxy's password is only in a `sealed` backup that holds the passwords.
  After any other the proxy refuses the account until the password is given
  again.

The resource is restored as it was. If the old device is still signed in
under it, one of the two gets another.

To ask the user something first, or to set a proxy, Tor or I2P before the
first connection, restore with `enable` 0 (since 1.5.0):

1. `storage import` with `enable` 0. Every account is restored disabled, and
   none connects or makes an HTTP request. The reply's `enabled` lists the accounts that were enabled
   in the backup. Nothing else says it, so store the list until step 3 is
   done.
2. `account set` with the route, for each account that needs one.
3. `account enable` for each account in that list.

Do not use `conn set_online` for this. It says whether there is a network and
does not hold back an account's first connection.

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
  mutes are in the closed tier, so they are yours to apply. Since 1.5.0
  its `name` is the name a 1:1 message gives its sender (XEP-0172's
  `<nick/>`, as a gateway names its contacts), for a chat you keep no
  name for: the sender's own word, like a stranger's. Also since 1.5.0
  the full client leaves its call tier a few hints as the main tier
  closes, so `<Sealed>` stays quiet about a stranger's message while
  `messages_from_strangers` is off and an OMEMO message not keyed for this
  device, says `mention` for a room's message that names us (a XEP-0452
  mention notification, a MUC/Sub room's event; never one inside an OMEMO
  message, nor a mention of a whole group), and the archive walk tells
  each message it seals with its ids and archive stamp, but for what was
  told before or read on another device. To show how many messages are
  new, count a chat's `<Sealed>` events: each message is one, also when
  this device has no key for it (`unreadable`), the second of those and
  later with `quiet` 1, to be counted with no new alert. Start again at 0
  on `<SealedRead>`, and take the chat list's `unread` once the main tier
  opens. Since 1.1.20
  `notify <SealedRead>` says a chat was read or written on another device
  (our own send's carbon, a `<displayed/>` marker's, a XEP-0490 read
  position), so you can withdraw what you told of it. An account
  whose main tier has not been opened since this release has no such key
  yet: messages are dropped as before, and only the archive (MAM) brings
  them back. So it is with an inbox past 50,000 messages or 64 MiB, and,
  since 1.5.0, with what somebody the account does not know sends past 200
  messages or 1 MiB (10,000 or 16 MiB for all of them together). Since 1.5.0
  you are told of these messages all the same.
- Since 1.5.0 `calls_from_strangers` (unset, `messages_from_strangers`)
  holds in `call` too. A stranger's call does not ring, the caller is told
  nothing, and you get `message <Blocked>` with `reason` `stranger`: where
  the push alone made the device ring, stop. The setting and the contacts
  are those of the moment the main tier closed. A caller who was no
  contact then waits up to 5 seconds for the server's contact list and
  the archive, so a contact added on another device meanwhile still
  rings. When something could not be read in that time, whoever is still
  not known is refused all the same. Such a call is not lost. It
  rings late, after its `<Blocked>`, if an answer then names the caller
  within the ring. Only where the main tier was not closed once since the
  update does every call ring. Every refused call is judged again when the
  main tier opens, once the contact list and the archive are read there: it
  shows as a missed call if the caller is known by then (`reason`
  `stranger` where the refusal had been in doubt), and a stranger's leaves
  nothing in the history, as on an unlocked device. Turning
  the setting on or off on another device counts here from the next
  unlock.
- Since 1.1.9 each fresh session in `call` also walks the account's
  archive (MAM) forward from where the account last was, and seals what
  it finds the same way, a page at a time: what the server kept while no
  session took it live (a process frozen behind the lock screen, a start
  for a push alone) is in by the time the main tier opens.
  `message <CatchupStarted>` and `<CatchupDone>` with an empty `jid` say
  when it runs, so a host that connects in `call` for a push can stop once
  it is done. A call that waits to be judged as a stranger's or not (above)
  is told first: `<CatchupDone>` comes after its ring or its `<Blocked>`. Where it starts is one archive id and its time, kept in the
  account list's database, readable with the call tier's key; nothing
  else of the messages is.

A store that was never split works as before.

### From 1.4, and back

1.5 opens a store of 1.4.6 as it is, and 1.4.6 opens it again afterwards: same
device, same trust, what waited to be sent is sent.
Take a copy of the store first all the same.

## Requests, replies, events

A request is a module, a method, the arguments and an optional token:

    ["account", "add", {"acc": "user@example.com", "password": "secret"}]
    ["account", "list", {}, 1]

With a token, the request gets one reply:

    ["result", 1, ["alice@example.com", "bob@example.com"]]
    ["error", 1, "no such account: nobody@example.com"]

A host started with the option `-error-detail 1` (`--error-detail 1` for
`tackyd-json`; since 1.5.0) gets a fourth element in an error reply when a
stanza error is behind it, with the defined condition and the type (RFC
6120, 8.3). Without the option an error reply always has three elements, as
before 1.5.0, so turn it on only in a host whose reader takes four. An
older library does not know the option and does not start with it:

    ["error", 1, "Not possible here", {"condition": "forbidden", "type": "auth"}]

The message is the same with or without it. `condition` is `unknown` when the
error named none, `type` is `""` when it had none. libtacky answers some
requests itself in the same words: `remote-server-timeout` (`wait`) when no
answer came, `policy-violation` (`modify`) for a request too large to send,
`undefined-condition` (`cancel`) when the account was closed or disabled
meanwhile. An error without `condition` is one of the call itself (a
bad argument, no such account), or one libtacky cannot put down to a single
refusal. A request made of several (a file's upload slot, a list out of many
nodes) names the refusal it failed on.

An error the library raises with a code of its own has it as `code`, the
code's words joined by spaces, so a host need not match the message:

    ["error", 2, "...", {"code": "CHATS ENCRYPT"}]
    ["error", 3, "...", {"code": "TACKY MODULE_OFF ox"}]

These are the codes the handbook writes in braces ({CHATS ENCRYPT}, {WEBXDC
ENCRYPTED}, {OMEMO FINGERPRINT_MISMATCH}); one it writes without its last
words (a limit in bytes, a name) is given without them too. The words never
hold a path, an address or a peer's text. An error with no code has none.

A refusal's own words are in `text`, at most 500 characters, when it had any:

    ["error", 4, "The action could not be completed",
     {"condition": "resource-constraint", "type": "wait", "text": "Too many admins"}]

They are a stranger's, in whatever language the service speaks: show them
quoted, as plain text, and keep them out of logs. The object is `ErrorDetail` in the schema; read every field as optional, and
leave alone what you do not know.

Without a token, nothing comes back, and errors arrive as
`error <MethodError>`.

Methods come in two kinds:

- A request, shown as `-> type`, replies with that type.
- A notify never replies. Its outcome arrives as events.

Events arrive on their own:

    ["event", "message", "New", {"acc": "me@host", "jid": "peer@host", "message": {...}}]

Per-account events carry `acc`. In the `message` events `jid` is the chat,
what the methods take as `chat`. To get the current state instead of waiting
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

## The user's own devices

The user's devices share trust decisions, privacy choices and keys only with
the devices the user verified. One that is on the account's device list and not
verified can still write there. Where its copy was the last one on the server,
the others do not make a new secret unasked: no Matrix keys, no key backup
(`backup_enable` waits too), no OpenPGP key. Often that ends by itself, when a
verified device puts its own copy back. If it does not, only the user can end
it, so say so: "Verify this device or remove it", with `omemo trust_list` for
which one.

A Matrix device of the user's own that was only marked as trusted (`matrix
trust` with `verified`) reads new messages. The messages from before it was
linked come to it once codes were compared, on both devices: `matrix devices`
says `compared`. Offer `verify start` or `matrix verify_user` for it rather
than a tap. Where your own window shows both Ed25519 keys and the user says
that they are the same, pass the key as `compared_key`.

The account's own keys go the same way: the Matrix signing keys, the key of the
Matrix key backup and the OpenPGP key pass only between devices whose codes were
compared. Two devices that the user trusted by a tap before 1.4.0 keep the keys
and messages they have, and go on reading new ones. They no longer share a change
of those keys: a new backup key, or the backup switched off. A device that has
not got the keys yet shows `cross_signing` `unavailable` or `backup_status`
`waiting`. Offer `verify start` for it once; the keys follow by themselves.

## Messages told once

`notify <Notify>` tells of each message once (since 1.5-rc3). It does not
come again after a restart, nor for a message `notify <Sealed>` told of while
the main tier was closed. The message stays unread and counted.

What a push alone made your shell or service worker show, the library cannot
know. Say it with `notify told {acc, chat, ids}`: the push's `archive_id`,
or its `id` where it has none. Do so as the app starts, before
`account enable`, so that it comes before what the archive brings. A message
that is not here yet may be named too. Do not name a push that only woke
the app and showed nothing.

Can your app be killed, or its notifications be off, while the main tier is
shut? Then say `notify confirms` at each start. A message given by
`<Sealed>` counts as told only when you say so, after the notice stands:
`notify told` with `shown` `words`, `name` (who wrote, not what) or
`nothing`. One you never spoke of is given again at the next start. One shown
by `name` comes as a silent `<Notify>` after the unlock, with `told` `name`:
put its words into the notice, unless the person swiped it away.

- A host that never says `confirms` finds everything as before, but that it
  may now call `notify told` while the main tier is shut.
- What is given again comes after the archive's walk and before its
  `<CatchupDone>`, fifty at most in one run of your app. The rest waits for
  the unlock.
- `more` is there only where something was left out, never as 0.
- The unlock waits for no word: `<Notify>` may ring at once for what you have
  not spoken of. Say what you showed before the unlock. A word that comes
  after that `<Notify>` still counts, for every later start.
- An id the library does not know yet, of a notice your push made, is kept
  and matched when the message comes, whether the main tier is shut or open.

## Large messages

A message is read up to 256 KiB and 8192 elements, live, from the archive, as
a carbon or in a room. That is what most servers take from a client (RFC 6120
13.12 lets a server set any bound of 10000 bytes or more). One over it is not
lost without a word: its row stands where the message would, with who sent it
and when, the words "[A message here was too large to be read.]" and
`encryption` `unreadable:too-large`. Draw it as a notice, with no lock. Its text
and files are not kept, and changing the setting later does not bring them
back to that row.

The setting `message_max_kib` changes the size: 10 to 1024, or 0 for no bound
but the stream's own (1 MiB, 65536 elements; a stanza over that is skipped). The
count of elements goes with it: 0 turns both off. The size counts the
characters of names, values and text, never more than the bytes on the wire:
what a server's limit of the same size let through is within it. Requests and their answers (`iq`) and presence are not held to it.

No other client can learn this bound: a server announces its own (XEP-0478),
which libtacky keeps to when it sends, and that XEP leaves a client's out on
purpose.
