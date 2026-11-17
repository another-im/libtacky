# The libtacky handbook

Generated from `schema/tacky.schema.json` and `docs/` by `make handbook`. Do not edit.

libtacky is a headless XMPP client: a host drives it with requests and gets back replies and events. Schema version 1: 76 modules, 684 methods, 234 events, 216 types.

## Contents

- [Using the backend](#using-the-backend)
  - [Ways to run it](#ways-to-run-it)
  - [Storage layout](#storage-layout)
  - [Requests, replies, events](#requests-replies-events)
  - [History from a gateway's contacts](#history-from-a-gateways-contacts)
- [Reference](#reference)
  - [storage](#storage)
  - [account](#account)
  - [register](#register)
  - [conn](#conn)
  - [setting](#setting)
  - [chatlist](#chatlist)
  - [chats](#chats)
  - [tags](#tags)
  - [roster](#roster)
  - [blocking](#blocking)
  - [presence](#presence)
  - [caps](#caps)
  - [message](#message)
  - [muc](#muc)
  - [mucsub](#mucsub)
  - [mam](#mam)
  - [notify](#notify)
  - [omemo](#omemo)
  - [avatar](#avatar)
  - [nick](#nick)
  - [vcard](#vcard)
  - [file](#file)
  - [transfer](#transfer)
  - [http](#http)
  - [calls](#calls)
  - [groupcall](#groupcall)
  - [media](#media)
  - [audio](#audio)
  - [video](#video)
  - [push](#push)
  - [log](#log)
  - [error](#error)
  - [activity](#activity)
  - [adhoc](#adhoc)
  - [author](#author)
  - [bookmarks](#bookmarks)
  - [captcha](#captcha)
  - [chatmail](#chatmail)
  - [chatsync](#chatsync)
  - [clients](#clients)
  - [color](#color)
  - [debugtap](#debugtap)
  - [disco](#disco)
  - [ephemeral](#ephemeral)
  - [extdisco](#extdisco)
  - [gateway](#gateway)
  - [geoloc](#geoloc)
  - [historytransfer](#historytransfer)
  - [ibb](#ibb)
  - [iq](#iq)
  - [jinglefile](#jinglefile)
  - [library](#library)
  - [linkmeta](#linkmeta)
  - [matrix](#matrix)
  - [meetings](#meetings)
  - [microblog](#microblog)
  - [mix](#mix)
  - [mood](#mood)
  - [mtproto](#mtproto)
  - [omemolink](#omemolink)
  - [otr](#otr)
  - [ox](#ox)
  - [payment](#payment)
  - [polls](#polls)
  - [pte_seal](#pte_seal)
  - [pubsub](#pubsub)
  - [schedule](#schedule)
  - [search](#search)
  - [signal](#signal)
  - [sm](#sm)
  - [spaces](#spaces)
  - [status](#status)
  - [stickers](#stickers)
  - [stories](#stories)
  - [tune](#tune)
  - [webxdc](#webxdc)
- [Guides](#guides)
  - [Accounts and sign-in](#accounts-and-sign-in)
- [Tcl reference](#tcl-reference)
  - [tacky::xmpp (tacky/xmpp)](#tackyxmpp-tackyxmpp)
  - [tacky::xmpp::sce (tacky/xmpp)](#tackyxmppsce-tackyxmpp)
  - [tacky::xmpp::otr (tacky/xmpp)](#tackyxmppotr-tackyxmpp)
  - [tacky::xmpp::mtproto (tacky/xmpp)](#tackyxmppmtproto-tackyxmpp)
  - [tacky::xmpp::matrix (tacky/xmpp)](#tackyxmppmatrix-tackyxmpp)
  - [tacky::xmpp::session (tacky/xmpp/session)](#tackyxmppsession-tackyxmppsession)
  - [tacky::xmpp::component (tacky/xmpp/component)](#tackyxmppcomponent-tackyxmppcomponent)
  - [tacky::xmpp::directory (tacky/xmpp/directory)](#tackyxmppdirectory-tackyxmppdirectory)
  - [tacky::http (tacky/http)](#tackyhttp-tackyhttp)
  - [tacky::core::storage (tacky/core)](#tackycorestorage-tackycore)
  - [tacky::core::keyring (tacky/core)](#tackycorekeyring-tackycore)
  - [tacky::core::build (tacky/core)](#tackycorebuild-tackycore)
  - [tacky::media (tacky/media)](#tackymedia-tackymedia)
  - [tacky::media::native (tacky/media)](#tackymedianative-tackymedia)
  - [tacky::media::host (tacky/media)](#tackymediahost-tackymedia)
  - [tacky::media::remote (tacky/media)](#tackymediaremote-tackymedia)
  - [tacky::media::e2ee (tacky/media)](#tackymediae2ee-tackymedia)
  - [tacky::core::wire (tacky/core)](#tackycorewire-tackycore)
  - [tacky::driver (tests/driver)](#tackydriver-testsdriver)
  - [tacky::core (ext/core)](#tackycore-extcore)
  - [tacky::crypto (ext/crypto)](#tackycrypto-extcrypto)
  - [tacky::otr (ext/otr)](#tackyotr-extotr)
  - [tacky::mtproto (ext/mtproto)](#tackymtproto-extmtproto)
  - [tacky::omemo (ext/omemo)](#tackyomemo-extomemo)
  - [tacky::media::rtc (ext/media)](#tackymediartc-extmedia)
  - [tacky::media::view (ext/media)](#tackymediaview-extmedia)
  - [sqlite3 (ext/sqlite3)](#sqlite3-extsqlite3)
- [Supported features](#supported-features)
  - [Supported features](#supported-features)
- [Building and testing](#building-and-testing)
  - [Building](#building)
  - [Testing](#testing)
- [Debugging](#debugging)
  - [The log](#the-log)
  - [The XML stream](#the-xml-stream)
  - [Reproducing a bug](#reproducing-a-bug)
  - [A failing test](#a-failing-test)
  - [Uncaught errors](#uncaught-errors)
- [Hacking](#hacking)
  - [Layout](#layout)
  - [Adding a method](#adding-a-method)
  - [Adding a XEP](#adding-a-xep)
  - [Generated files](#generated-files)
  - [The crate repositories](#the-crate-repositories)

# Using the backend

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

# Reference

How to read the signatures:

- `account list` is a method; `account <Added>` is an event.
- `-> type` marks a request and its reply. A notify has no arrow and never replies.
- `arg?` is optional.
- `[T]` is a list, `{string: T}` a map, `A|B` either.
- `jid` is a bare JID unless the doc says full. Every `jid` and `list<jid>` argument is normalised on entry as RFC 7622 compares JIDs: the localpart and the domain lowercased, a resource (and a room's `?join`) as given; accounts and chats are stored and emitted in that one spelling, so `account list` is the source of truth for an account's JID. `base64` is bytes.
- A named type is spelled out under the first module that uses it.

## storage

The encrypted store: lock screen, unlock, encryption on and off, PIN and device keys, backups.

    storage cancel_pending {}                                   -> string
    storage clear_device_key {}                                 -> string
    storage clear_pin {}                                        -> string
    storage close_main {cancel?: bool}                          -> StorageCloseMainReply
    storage decrypt {}                                          -> string
    storage destroy {}                                          -> string
    storage encrypt {deviceKey?: base64, key?: base64, passphrase?: string, pin?: string} -> string
    storage export {path: string, format?: BackupFormat, passphrase?: string, passwords?: bool} -> BackupSummary
    storage import {passphrase: string, path: string, pin?: string} -> BackupSummary
    storage info {}                                             -> StorageInfoReply
    storage inspect_backup {path: string}                       -> BackupInfo
    storage lock {}                                             -> string
    storage request_decrypt {}                                  -> string
    storage request_encrypt {}                                  -> string
    storage set_autolock {seconds: int}                         -> string
    storage set_device_key {key: base64, mainKey?: base64}      -> string
    storage set_passphrase {passphrase: string}                 -> string
    storage set_pin {pin: string, deviceKey?: base64, mainDeviceKey?: base64} -> string
    storage split {deviceKey?: base64, mainDeviceKey?: base64, mainKey?: base64,
                   passphrase?: string, pin?: string}   -> string
    storage status {}                                           -> StorageStatus
    storage unlock {deviceKey?: base64, key?: base64, mainDeviceKey?: base64, mainKey?: base64,
                    passphrase?: string, pin?: string}   -> string

    StorageCloseMainReply = {closed?: bool, pending?: string}
    BackupFormat = "sealed" | "plain"
    BackupSummary = {accounts: [string], bytes: int, entries?: [BackupEntry], ...}
    BackupEntry = {size?: int, ...}
    StorageInfoReply = {autolock?: int, autolockVerified?: bool, hardware?: [string],
                        mainHardware?: [string], mainSlots?: [string], slots?: [string],
                        split?: bool, tier?: string, ...}
    BackupInfo = {created: int, entries: int, version: int, encrypted?: bool, format?: string, ...}
    StorageStatus = "locked" | "plaintext" | "call" | "unlocked" | "pending-encrypt" | "pending-decrypt"

- `cancel_pending`: Drop a pending migration and boot as the store is.
- `clear_device_key`: Remove the device key slot.
- `clear_pin`: Remove the PIN slot.
- `close_main`: Close the main tier again and keep the call tier open: `unlocked` to `call` on a split store, for a host that drops the main tier's key when the device locks and asks the person for it at the next show (`unlock -mainKey` from `call`). Every client is committed, acked and closed, the main tier's key dropped, `<Locked> -reason main` emitted, and every enabled account built again in its call tier, where a call still rings and every other message is kept sealed in accounts.db to a key only the main tier holds, filed into the history by the account's next full client (`notify <Sealed>` says who wrote, never what). Not while a call is up, ringing ones included, or a file is on its way: the reply says which, and the close happens by itself once nothing is in the way, unless cancelled. Refused on a store that is not split or not unlocked; from `call` it answers closed.
- `decrypt`: Answer a pending decrypt: write the store back out as plaintext.
- `destroy`: Destroy the whole store and every key that opened it. Tcl: the `destroy_store` method (snit keeps `destroy` for itself).
- `encrypt`: Turn encryption on with a passphrase, a PIN or a device key as the first slot. With `key` (since 1.0.0-beta7) the device slot is the first and only one: the store opens with 32 bytes the host keeps in the platform's key store (Android Keystore, Apple Keychain, an OS keyring), no passphrase at all, and losing them loses the data; a PIN may be added beside it once open (set_pin).
- `export`: Write the install to a XEP-0227 backup file.
- `import`: Restore a backup onto a fresh install.
- `info`: What the lock screen needs before unlock: slots, autolock, hardware. Tcl: the `lock_info` method (snit keeps `info` for itself).
- `inspect_backup`: What a backup file says about itself, before its passphrase.
- `lock`: Lock the store: disconnect everything and drop the key.
- `request_decrypt`: Ask for decryption at the next start.
- `request_encrypt`: Ask for encryption at the next start.
- `set_autolock`: Store the host's inactivity lock delay in seconds, 0 never; libtacky runs no timer, the host locks with `lock`.
- `set_device_key`: Add or replace the device key slot.
- `set_passphrase`: Add the main tier's passphrase slot on a split store whose passphrase (checked against the call keyring) opens the call tier but not yet the main one.
- `set_pin`: Add or replace the PIN slot.
- `split`: Split an unlocked, unsplit store into the call tier (accounts.db, today's key) and the main tier (every per-account store under a new key, keyring data.keys): the main keyring is written with the slots the given secrets allow, every per-account store is re-encrypted through the staged migration, accounts.db is untouched.
- `status`: The store's state word: locked, plaintext, call, unlocked, pending-encrypt or pending-decrypt. A bare string, not an object: there is no tacky::core::wire schema entry, so it crosses as a JSON string.
- `unlock`: Unlock with one of a passphrase, a PIN or a device key. On a split store a request without a main-tier secret opens the call tier only (status `call`); from `call`, a request with one opens the main tier.

Internal, the modules' own plumbing rather than an API: `destroy_store`, `lock_info`.

`StorageCloseMainReply`: What `storage close_main` did. `closed`: Whether the main tier is closed now (status `call`). `pending`: What the close waits for when it is not closed yet: `call` (a call is up or ringing) or `transfer` (a file is being sent or received); "" otherwise. The close then happens by itself once nothing is in the way.

`BackupFormat`: Which file `storage export` writes.

`BackupSummary`: A backup written or restored. `accounts`: The account JIDs it carries. `bytes`: The size of the file.

`BackupEntry`: One store inside a backup.

`StorageInfoReply`: A reply or event object; fields not listed arrive as strings. `autolockVerified`: Whether the last unlock found the autolock delay set with the key. False when it was edited in the keyring file, changed by a slot deleted from it, set while locked, or carried over from an older keyring. libtacky runs no timer: the host locks after `autolock` itself, and decides whether to trust an unvouched value (ask the user, lock sooner). True before any unlock in this process. `mainHardware`: Since 1.0.4. The main keyring's slots that need the 32 bytes the device holds (K2); on a store not split, `hardware`. `mainSlots`: Since 1.0.4. The main keyring's slots; on a store not split, `slots`. `split`: Since 1.0.4. Whether the store is in two tiers: accounts.db (the call tier) and the per-account stores (the main tier, keyring data.keys) under keys of their own. `tier`: Since 1.0.4. What is open: `none` (plaintext or locked), `call` (accounts.db only) or `main` (everything; an unlocked store that is not split).

`BackupInfo`: What a backup file says about itself.

`StorageStatus`: The store's state word, a bare string (`storage status`). Since 1.0.4 `call`: the call tier is open and the per-account stores are closed; only calls work. Since 1.2.6 a request then for a module the call tier has not (chats, avatar, message and the rest but calls, presence, caps, disco, extdisco, push and mam) is answered with the error `<module> <method>: the main tier is closed (storage `call`): ...`, and a notify for one (`chats show`, `chats hide`, `avatar visible`) is dropped; before, both failed with a bare Tcl error, the notify's in the backend's log alone.

Events:

    storage <Destroyed> {}
    storage <Exported> {accounts?: [string], bytes?: int, entries?: int, format?: string,
                        path?: string}
    storage <Imported> {accounts?: [string]}
    storage <Locked> {reason?: string}
    storage <MigrateProgress> {done?: int, total?: int}         reserved, not emitted yet
    storage <Split> {}
    storage <Unlocked> {tier?: string}

- `<Destroyed>`: The store was destroyed.
- `<Exported>`: A backup was written.
- `<Imported>`: A backup was restored.
- `<Locked>`: The store locked.
- `<MigrateProgress>`: Progress of a store migration. Both clients listen for it (StorageController.cpp, state/storage.ts) and the web mock sends it; no Tacky module emits it today.
- `<Split>`: The store was split into two tiers.
- `<Unlocked>`: The store unlocked.

## account

The account list: add, change, enable and remove accounts, and link a second device (account.tcl).

    account add {acc: jid, domain?: string, fast_token?: string, host?: string, i2p?: bool,
                 oauth_client_id?: string, oauth_client_secret?: string,
                 oauth_refresh_token?: string, oauth_token?: string, oauth_token_endpoint?: string,
                 password?: string, port?: int|string, proxy?: string, tls?: string, token?: string,
                 token-mechanism?: string, tor?: bool, user-agent-id?: string, username?: string,
                 websocket-url?: string, websocket_url?: string}
    account add_from_uri {uri: string}                          -> string
    account certificates {acc: jid}                             -> [CertificateTrust]
    account change_password {acc: jid, password: string, old_password?: string} -> string
    account disable {acc: jid}
    account enable {acc: jid}
    account exists {acc: jid}                                   -> bool
    account get {acc: jid, field?: string}                      -> AccountInfo
    account ignore_certificate_errors {acc: jid, host: string, sha256?: string} -> timestamp_s
    account invalidate_fast_token {acc: jid}                    -> bool
    account link_device {acc: jid, device?: int, device-name?: string, timeout?: int} -> DeviceLink
    account list {enabled?: int}                                -> [string]
    account oauth_begin {acc: jid, authorization_endpoint?: string, client_id?: string,
                         client_name?: string, client_uri?: string, redirect_uri?: string}   -> OAuthBegin
    account oauth_finish {acc: jid, code?: string, oauth_pending?: string, state?: string,
                          url?: string}   -> string
    account outage_status {acc: jid}                            -> OutageStatus
    account parse_uri {uri: string}                             -> XmppLink
    account remove {acc: jid}
    account server_info {acc: jid}                              -> ServerInfo
    account set {acc: jid, domain?: string, host?: string, i2p?: bool, password?: string,
                 port?: int|string, proxy?: string, tls?: string, tor?: bool, username?: string,
                 websocket_url?: string}
    account trust_certificate {acc: jid, host: string, sha256: string} -> CertificatePin
    account unregister {acc: jid}                               -> string
    account untrust_certificate {acc: jid, host: string}        -> string
    account user_agent_id {acc: jid}                            -> string
    account xml_console {acc: jid, enabled: bool}               -> XmlConsoleState

    CertificateTrust = {expired: bool, host: string, ignore_sha256: string,
                        ignore_until: timestamp_s, ignored_at: timestamp_s, sha256: string,
                        trusted_at: timestamp_s}
    AccountInfo = {enabled: bool, acc?: string, fast_token_count?: int, host?: string, i2p?: bool,
                   jid?: jid, oauth_client_id?: string, oauth_client_secret?: string,
                   oauth_refresh_token?: string, oauth_token?: string,
                   oauth_token_endpoint?: string, password?: string, port?: int, proxy?: string,
                   resource?: string, tls?: string, tor?: bool, websocket_url?: string, ...}
    DeviceLink = {jid: jid, mech: string, omemo_device: int, omemo_fingerprint: string,
                  token: string, ua: string, uri: string, ws: string}
    OAuthBegin = {flow: string, oauth_pending: string, redirect_uri: string, state: string,
                  url: string}
    OutageStatus = {active: bool, addresses: [string], beginning: timestamp_s, error: string,
                    expected_end: timestamp_s, fetched_at: timestamp_s, message: string,
                    messages: {string: string}, planned: bool, url: string}
    XmppLink = {action: string, domain: string, ibr: bool, jid: string, name: string,
                params: {string: string}, preauth: string, username: string}
    ServerInfo = {connection: ServerConnection, domain: string, features: [string],
                  forms: [ServerForm], http_upload: ServerUpload, identities: [ServerIdentity],
                  our_caps: OwnCaps, push: ServerPush, xeps: [XepSupport],
                  server_software?: ServerSoftware}
    ServerConnection = {bind2: bool, channel_binding: string, cipher: string,
                        connected_since: timestamp_ms, csi: bool, direct_tls: bool,
                        endpoint_source: string, fast: bool, host: string, port: int, sasl2: bool,
                        sasl_mechanism: string, sm: string, tls_version: string, transport: string}
    ServerForm = {fields: {string: [string]}, form_type: string}
    ServerUpload = {service: string, max_file_size?: int}
    ServerIdentity = {category: string, name: string, type: string}
    OwnCaps = {features: [string], hash: string, identities: [ServerIdentity], node: string,
               ver: string, hashes?: {string: string}}
    ServerPush = {supported: bool, targets: int}
    ServerSoftware = {name: string, os: string, version: string}
    XepSupport = {name: string, supported: bool, xep: string, detail?: string}
    CertificatePin = {host: string, sha256: string}
    XmlConsoleState = {backlog: [XmlConsoleLine], enabled: bool}
    XmlConsoleLine = {bytes: int, dir: string, ts: timestamp_ms, xml: string}

- `add`: Create the account, or update its fields when it exists; with -token, the linked-device form, and with -oauth_token the OAuth form (no password either way). A notify: a bad password comes back as `conn <AuthError>`, not as a reply.
- `add_from_uri`: Add the account a device-link `xmpp:...?login` URI names, and answer its bare JID. For an account already on this device it links the device again (what `conn <AuthError>` with `relink` 1 asks for): the link's token, mechanism and user-agent id replace the account's, the old token's expiry, count and any invalidation asked for it are forgotten, the link's websocket endpoint is taken only when the account holds no password and no OAuth token, and an enabled account reconnects. Given an XEP-0445 invitation (`xmpp:[user@]domain?register;preauth=TOKEN`, since 1.0.0-beta2) it makes no account: the token is held for the domain, presented by the next `register connect` to it (with the user name the link names filled into the form) until a registration there succeeds, and the answer is the JID the link names, or the domain. `account parse_uri` says which a link is. Since 1.0.0-beta7 a login link may also carry the showing device's OMEMO device id, fingerprint and a one-time secret (`omemo`, `ofp`, `osec`, all three or none; a link with only some, or malformed ones, is refused): the account's client verifies that device once our server serves exactly that key for it, and proves its own key back to it (omemolink; omemo \<LinkVerified\>, or \<LinkVerifyFailed\> when the key differs).
- `certificates`: The certificates the user accepted for the account although they do not verify: one entry per host, its pin and/or its exception.
- `change_password`: Change the account's password at the server (XEP-0077). A server that answers with its password-change form (3.3) is sent it filled, once, with the username, the current password and the new one; a form asking for anything else is an error naming it.
- `disable`: Disconnect the account and keep it disabled, across restarts: the per-account offline mode. While the stream is up, every push target the account declared (`push set_target`) is first disabled on the server (XEP-0357 `disable`, waiting at most 2 s for the answers; the targets stay declared and the device token is untouched, and the first fresh session after `enable` enables them again); then what the account has going ends (calls hang up, transfers fail, requests still out are answered `account disabled`), its stream closes and the account dials nothing (`connect`, `conn resume`, `network_changed`, `set_online`, a resource conflict, the connect at unlock) and makes no link preview until `enable`; its outbox is kept for that connect. An `enable` before the push answers keeps the stream and enables the targets again at once. Its conn state is `disconnected`. Since 1.2.0 the push withdrawal is done here (it was the installation `offline` setting's, now removed).
- `enable`: Enable the account and connect it.
- `exists`: Whether an account with this JID is configured.
- `get`: The account's stored fields, or one of them with -field.
- `ignore_certificate_errors`: Accept the certificate the last `<CertificateUntrusted>` for the host named, and no other, for seven days, answering the end (seconds since the epoch); an enabled account reconnects. Since 1.2.0 the exception is bound to that certificate (before, it accepted any certificate on the host): another one there is refused before anything of the stream or the transfer goes over it, and `<CertificateUntrusted>` comes with changed and previous_sha256 naming the accepted one. An error when no `<CertificateUntrusted>` for the host was emitted since the backend started. A pin held for the host stays, so a changed certificate is flagged again once the week is over. After the end the next connect fails and `<CertificateUntrusted>` comes again with exception_ended. Since 1.2.11, on a stream the exception let through, a SCRAM server-first asking for fewer than 4096 iterations ends the sign-in with an auth error naming the count, before any proof is sent. The browser build cannot honour it.
- `invalidate_fast_token`: Have the next sign-in with the account's FAST token ask the server to invalidate it and issue a replacement (XEP-0484), for a token the user thinks leaked; an enabled account reconnects to do it at once. Answers whether there was a token. The replacement arrives as it does on any sign-in and is stored in place of the old token; a server that invalidates without issuing one leaves the account without a token, and a device with no password then has to be linked again.
- `link_device`: Ask the server for a token a second device can sign in with (XEP-0484), answered as {jid token ua mech ws uri omemo_device omemo_fingerprint}. Signs in with the password or the OAuth token the account holds. Since 1.0.0-beta7, when this device has an OMEMO identity the URI also carries its device id, its identity key's fingerprint and a one-time secret (`;omemo=<id>;ofp=<hex>;osec=<base64url>`), and the two devices end up verified for each other's OMEMO identity once the new device signs in (omemolink; omemo \<LinkVerified\> on both).
- `list`: The bare JIDs of the configured accounts, or only the enabled ones. Send -enabled as the number 1, not JSON true: the filter compares an INTEGER column, and true reads as 0.
- `oauth_begin`: Start an OAuth sign-in and answer the authorization URL for the host to open in a browser or a window of its own. On a server with XEP-0493 (Prosody's mod_http_oauth2): learn the authorization server from the XMPP server (OAUTHBEARER discovery, RFC 8414 metadata), register this client there when needed (RFC 7591), the code flow with a PKCE S256 challenge (RFC 7636) and a random state (`flow` code). On ejabberd, which offers its own X-OAUTH2 and no OAUTHBEARER (since 1.0.0-beta7): its page /oauth/authorization_token, the implicit grant with scope sasl_auth, a random state and the account's JID fixed on the page, so the user types only the password (`flow` implicit); the page is authorization_endpoint when given, else the first of the account's WebSocket origin, https://\<domain\> and https://\<domain\>:5443 that answers ejabberd's password form. The host brings the URL the browser came back to (or the code and state) to oauth_finish; one sign-in per account at a time, a new one replacing it. The account need not exist yet. Errors: the server offers neither OAUTHBEARER nor X-OAUTH2, the metadata cannot be read or lacks an endpoint, ejabberd's page was not found, client registration refused, timeout.
- `oauth_finish`: Finish the OAuth sign-in oauth_begin started, from what the redirect brought back: `url`, the whole URL the browser came back to (since 1.0.0-beta7; its query and fragment are read, an `error` there fails the sign-in with the server's words), or the `code` and `state`. Checks the state; in the code flow exchanges the code (with the PKCE verifier) for the account's tokens, in ejabberd's implicit flow takes the bearer access token (its scope must hold sasl_auth); stores them (creating the account, with no password, when there is none) and signs in when the account is new or enabled. Answers the bare JID. Errors: no sign-in under way, the state does not match, the authorization server answered an error, a token that is not bearer or lacks sasl_auth, the token endpoint refused the code, an oauth_pending refused.
- `outage_status`: XEP-0455 Service Outage Status: the status addresses the account's server lists in its disco#info (a urn:xmpp:sos:0 form's external-status-addresses, recorded on every fresh session, replaced when they change and dropped when the form goes) and the last status fetched from one of them. A fetch is made when a connect fails with a transport error (never an auth refusal) and addresses are known: once per failure burst and at most once every 5 minutes, over the library's HTTPS as the account, https addresses only, each in turn until one answers. Before any fetch the status fields are false, 0 or empty.
- `parse_uri`: What an xmpp: link does, read without acting on it: a device sign-in link (`?login`), a registration link (`?register`, an XEP-0445 invitation when it carries `preauth`) or a XEP-0379 contact invitation (`?roster`, with `ibr=y` when its token also registers an account), and since 1.2.0 any other query type of XEP-0147's registry with its parameters (XmppLink's `params`). Fails on a query type not in the registry, a path that is no address for those, a link naming no server or account, percent-encoding that does not decode, or a token that is empty, longer than 1024 characters or holds a space or control character.
- `remove`: Remove the account and its local data.
- `server_info`: What the account's server is and does, for a "server info" screen like Conversations': the connection as negotiated (transport, TLS, SASL, SM), the server's software (XEP-0092, asked with a 5 s bound and left out when it does not say), its disco#info with the XEP-0128 forms, a checklist of the XEPs a client cares about, each read from what the session already learned (stream features, the server's and the account's disco#info, the domain's services) and never guessed, HTTP upload, push, and the caps this client advertises. Answers within about 5 s whatever the server does; what is not known yet is false or empty.
- `set`: Change stored fields of an existing account without enabling or creating anything.
- `trust_certificate`: Pin the exact certificate a `<CertificateUntrusted>` named for its host, until removed; an exception held there ends, and an enabled account reconnects. Only that certificate is accepted on the host, whatever the verification said of it (issuer, expiry, name); the TLS handshake's signature is still checked. The browser build cannot honour it: the page's TLS is the browser's.
- `unregister`: Remove the account at the server (XEP-0077 3.2, a \<remove/\> with no `to`). Answers "" on the server's result, from whichever of the server, the bare JID or this session's full JID sends it, or when the server ends the stream while the removal is out as 3.2 says it SHOULD: with \<conflict/\> (ejabberd, "User removed") or \<not-authorized/\> (Prosody), with its footer once it has acknowledged the \<remove/\> (XEP-0198, or the ping that stands in for it), or by refusing the next dial's sign-in as not-authorized. Any other stream error (a restart, a timeout, a redirect), a footer or WebSocket close the ack has not preceded, and a link that drops are no answer: the request waits. The account is disabled before the answer (`<Disabled>`) and dials no more until it is enabled again; its row and data stay until `remove`. A refusal is an error reply with the server's words, and so is a request made with the link down that its deadline answers; that request is then withdrawn, the server never gets it.
- `untrust_certificate`: Forget the pin and the exception for the host: its next certificate is judged as any other. No reconnect.
- `user_agent_id`: This device's XEP-0388 user-agent id for the account, made once and kept.
- `xml_console`: Turn the account's XML console on or off. While on, every top-level element written to or read from the account's stream (headers, SASL, stream management, every stanza) is an `account <XmlConsole>`, credentials redacted. Per account, in memory only, off at start and after a restart, never persisted and never written to the log. A host counts the traffic by summing the events' bytes. With the installation setting `xml_console_backlog` at N \> 0 the session also keeps the last N elements (and 2 MiB of their text at most) while the console is off, and turning it on answers them as `backlog`, so a console opened after something went wrong shows what led to it.

Internal, the modules' own plumbing rather than an API: `clear_fast_token`, `fast_token_used`, `live_client`, `reroll_resource`, `resource`, `store_fast_token`.

`CertificateTrust`: One host's entry in `account certificates` or `setting certificates`: the pin and/or the exception the user accepted. `expired`: The exception has ended. `ignore_sha256`: Since 1.2.0: the SHA-256 (AB:CD:...) of the one certificate the exception accepts, empty when there is none. An exception stored before 1.2.0-rc3 names none and reads as expired. `ignore_until`: The end of the exception, 0 when there is none. `ignored_at`: When the exception was taken, 0 when there is none. `sha256`: The pinned leaf's SHA-256 (AB:CD:...), empty when none is pinned. `trusted_at`: When it was pinned, 0 when not.

`AccountInfo`: An account row. `fast_token_count`: How many times the account's XEP-0484 FAST token has been presented (its last `count`); null when no token is held or it was never presented. `host`: A TCP endpoint named by hand (schema v8), for a server whose XMPP host is not its domain: the host dialled in place of the domain ("" for none), its port (a number; null or absent for the default, 5222 or 5223 under direct TLS) and `tls`, `starttls` or `direct`, "" meaning STARTTLS. The URL above outranks them; with all of them unset the backend looks the domain up (SRV) and falls back to the domain. `i2p`: Since 1.0.0-rc8. Whether the account's connections go through I2P (account add's `i2p`). `oauth_client_id`: The OAuth client id the account's tokens were issued to (XEP-0493; RFC 7591 registration or the host's); "" for none. `oauth_client_secret`: The secret registration issued with oauth_client_id, sent with every token request (client_secret_post); "" for a public client. `oauth_refresh_token`: The OAuth refresh token that renews oauth_token when the server refuses it (RFC 6749 §6); "" for none. `oauth_token`: The OAuth 2.0 access token the account signs in with by OAUTHBEARER (XEP-0493), after a FAST token and before the password; "" for none. Forgotten when refused and not renewed. `oauth_token_endpoint`: The RFC 6749 token endpoint that renews the OAuth token; "" for none. `proxy`: The account's SOCKS5 proxy, `socks5://[user:pass@]host:port`, or "" to dial directly (account add's `proxy`). `tor`: Whether the account's connections go through Tor (account add's `tor`). `websocket_url`: The RFC 7395 WebSocket endpoint the backend dials instead of any TCP one; "" means none.

`DeviceLink`: What `account link_device` answers: the URI to show as a QR code and its parts. `omemo_device`: Since 1.0.0-beta7: this device's OMEMO device id the URI carries for the verification, 0 when it carries none (no OMEMO identity here). `omemo_fingerprint`: Since 1.0.0-beta7: the fingerprint of this device's identity key the URI carries (lowercase hex, as OmemoTrust's), "" when none.

`OAuthBegin`: What `account oauth_begin` answers: the authorization URL to open in a browser, the state its redirect must bring back, the flow and the redirect the URL names. `flow`: `code` (XEP-0493: a code and PKCE) or `implicit` (ejabberd: an access token in the redirect) (since 1.0.0-beta7). `oauth_pending`: The sign-in under way, opaque, for a host that may be restarted before the browser comes back (a page that goes to the authorization server in its own window): kept by the host and given back to oauth_finish as oauth_pending. It carries the PKCE verifier and the registered client's secret, so it is kept as a password is and dropped once the sign-in is over; never logged (since 1.2.16). `redirect_uri`: The redirect the URL names, which the host watches for (since 1.0.0-beta7).

`OutageStatus`: What `account outage_status` answers (XEP-0455). `active`: The last status describes an outage. `addresses`: The status addresses the server listed, in its order; empty when it lists none. `beginning`: When it began or begins, 0 when unknown. `error`: Why the last fetch of this session read nothing (refused, not https, an HTTP status, not a JSON object); empty when it succeeded or none was made. `expected_end`: When it is expected to end, 0 when unknown. `fetched_at`: When it was read, 0 before any. `message`: The text in the user's language, chosen as `<ServiceOutage>` chooses it. `messages`: Every text of the document by its key (`default` or a BCP 47 tag). `planned`: It was planned. `url`: Where the last status was read from, empty before any.

`XmppLink`: What `account parse_uri` answers: what an xmpp: link does, so the host knows which flow to start (since 1.0.0-beta2). `action`: `login`: a device sign-in link, for `account add_from_uri`; `register`: an in-band registration link (XEP-0445 when `preauth` is set, an invitation that opens a closed registration), for `register connect` at `domain` (or `account add_from_uri`, which holds the token for it); `roster`: a XEP-0379 contact invitation, for `roster accept_invite`. Since 1.2.0 also the other query types of XEP-0147's registry, read for the host to act on with the user: `message` (open a chat with `jid`, the body and subject in `params`), `join` (the room `jid`), `invite`, `subscribe`, `unsubscribe`, `remove`, `vcard`, `command`, `disco`, `pubsub`, `recvfile`, `sendfile`, `unregister`, and XEP-0434's `trust-message` (for `omemo apply_trust_uri` with the link itself). `domain`: The server the link is about: the account's, the one to register at, the inviter's. `ibr`: A `roster` invitation whose token also registers an account at the inviter's server (XEP-0445 3.2, `ibr=y`): someone without an account registers there with it first. `jid`: The account the link names (bare); "" for a registration link that names only its server. `name`: A `roster` invitation's display name for the inviter; "" otherwise. `params`: The query's parameters for the other XEP-0147 query types (since 1.2.0), each registered key the link carries as given (percent-decoded; others dropped): message body, from, id, subject, thread, type; join password; invite jid (bare), password; command action, node; disco node, request, type; pubsub action, node; recvfile mime-type, name, sid, size; trust-message encryption. Empty for login, register and roster, and for the types with no keys (subscribe, unsubscribe, remove, vcard, sendfile, unregister). `preauth`: The invitation token (XEP-0379, XEP-0445); "" when the link carries none. A login link's token is not repeated here. `username`: The local part of `jid`: for a registration link, the account the invitation is for, filled into the form's username.

`ServerInfo`: What `account server_info` answers: the account's server as this session knows it. `connection`: The connection as negotiated; all empty while disconnected. `domain`: The account's domain. `features`: The server's disco#info features, sorted. `forms`: The XEP-0128 extended information of the server's disco#info, e.g. the XEP-0157 contact addresses (FORM_TYPE http://jabber.org/network/serverinfo). `http_upload`: XEP-0363 HTTP File Upload. `identities`: The server's disco#info identities, in its order. `our_caps`: What this client advertises (XEP-0115). `push`: XEP-0357 Push Notifications. `server_software`: The server's XEP-0092 answer; absent when it did not answer within 5 s, refused, or there is no connection. `xeps`: The checklist, in a fixed order.

`ServerConnection`: The account's current connection, as the session negotiated it (tacky/xmpp/session over the stream core). A field nobody could know is "", 0 or false, never invented: a browser's WebSocket hides its TLS, so tls_version and cipher are "" there. `bind2`: XEP-0386 Bind 2 was used. `channel_binding`: The channel binding authentication used: `tls-exporter`, `tls-server-end-point`, `tls-unique`, or "" for none. `cipher`: The negotiated cipher suite as rustls names it, e.g. `TLS13_AES_256_GCM_SHA384`; "" when unknown. `connected_since`: When this stream became ready; 0 while disconnected. `csi`: The server offered XEP-0352 Client State Indication on this stream. `direct_tls`: TLS from the first byte (XEP-0368 direct TLS, or wss://) rather than STARTTLS. `endpoint_source`: How the endpoint was found: `srv` (looked up: the domain's RFC 6120 / XEP-0368 SRV records, or the domain on 5222 when it has none), `host-meta` (XEP-0156, the WebSocket the domain names), `manual` (named in the account), "" when unknown. `fast`: XEP-0484 FAST: the server offered it, or a token was used. `host`: The host dialled: the SRV target, the manual host, or the WebSocket URL's host. `port`: The port dialled; 0 when unknown. `sasl2`: XEP-0388 SASL2 was used. `sasl_mechanism`: The SASL mechanism that authenticated the stream, e.g. `SCRAM-SHA-256-PLUS` or a FAST `HT-SHA-256-EXPR`. `sm`: XEP-0198 on this stream: `resumed` (a held session was resumed), `enabled`, or `off`. `tls_version`: `TLSv1.3`, `TLSv1.2`, or "". `transport`: `tcp` (RFC 6120: STARTTLS or direct TLS) or `websocket` (RFC 7395); "" while disconnected.

`ServerForm`: One XEP-0128 extended-information form of a disco#info. `fields`: Every other field: its var, and its values in order. `form_type`: Its FORM_TYPE.

`ServerUpload`: The account's XEP-0363 upload service. `max_file_size`: Its limit in bytes; null when it states none. `service`: Its JID, "" when the domain lists none (or the walk has not finished).

`ServerIdentity`: A disco#info identity. `category`: The identity's category (server, client, pubsub, ...). `name`: Its name, "" when it has none. `type`: Its type (im, pc, pep, ...).

`OwnCaps`: The XEP-0115 entity capabilities this client advertises in its presence, with the XEP-0390 hashes beside them (since 1.2.0). `features`: Our disco#info features, sorted. `hash`: The hash function, `sha-1`. `hashes`: XEP-0390 Entity Capabilities 2.0: our Capability Hash Set, XEP-0300 function name to base64 hash (sha-256 and sha3-256), sent beside the XEP-0115 ver; empty when caps 2.0 is off or the build cannot hash it. Since 1.2.0. `identities`: Our disco#info identities. `node`: The caps node. `ver`: The verification string.

`ServerPush`: XEP-0357 on the account. `supported`: The account advertises urn:xmpp:push:0. `targets`: How many push targets this device has declared (`push set_target`).

`ServerSoftware`: An XEP-0092 answer. `name`: The software's name. `os`: The operating system, "" when the server keeps it to itself. `version`: Its version.

`XepSupport`: One line of `server_info`'s checklist. `detail`: A word more when there is one: the service's JID, the upload limit, the mechanism; "" otherwise. `name`: What the line is about. `supported`: Whether the server (or the account, or this connection, as the line says) has it, from what the session learned; false when unknown. `xep`: The XEP's number, four digits (`0198`), or `RFC 6121` for roster versioning.

`CertificatePin`: What `account trust_certificate` and `setting trust_certificate` answer: the host and the fingerprint as stored.

`XmlConsoleState`: What `account xml_console` answers. `backlog`: Turning the console on: the elements the session kept before this call while the installation setting `xml_console_backlog` is above 0, oldest first, taken in the same step as the console went on, so every later element is an `<XmlConsole>` and none of these is. The backlog is not emptied by this and keeps filling, console on or off. Empty when turning the console off, and when the setting is 0 or unset. `enabled`: Whether the console is on now.

`XmlConsoleLine`: One element of the account's stream the session kept for the console's backlog (the `xml_console_backlog` setting): the fields of `account <XmlConsole>`, without `acc`. `bytes`: The element's whole size in bytes, as `<XmlConsole>`'s. `dir`: `in` from the server, `out` to it. `ts`: When the session wrote or read the element. `xml`: The element as text, redacted and bounded as `<XmlConsole>`'s.

Events:

    account <Added> {acc?: jid}
    account <CertificateUntrusted> {acc: jid, changed: bool, host: string, reason: string,
                                    sha256: string, source: string, detail?: string,
                                    exception_ended?: bool, issuer?: string,
                                    not_after?: timestamp_s, not_before?: timestamp_s,
                                    previous_sha256?: string, registration?: bool, subject?: string,
                                    token?: string}
    account <Disabled> {acc?: jid}
    account <Enabled> {acc?: jid}
    account <Removed> {acc?: jid}
    account <ServiceOutage> {acc: jid, active: bool, beginning: timestamp_s,
                             expected_end: timestamp_s, message: string, planned: bool, url: string}
    account <XmlConsole> {acc: jid, bytes: int, dir: string, ts: timestamp_ms, xml: string}

- `<Added>`: An account was added, or is known at start.
- `<CertificateUntrusted>`: A connection of the account refused the server's certificate (unknown issuer or self-signed, expired or not yet valid, a name it does not carry); the connect failed as before, and `trust_certificate` or `ignore_certificate_errors` is the user's answer. Emitted once per host, fingerprint and reason until the user answers or the account is enabled again (a registration: until the user answers or connects it again); the session's own retries do not repeat it. Never from the browser build, whose TLS is the page's. A request of no account (`http request`, the directory lookup) reports as `setting <CertificateUntrusted>` instead.
- `<Disabled>`: An account was disabled.
- `<Enabled>`: An account was enabled.
- `<Removed>`: An account was removed.
- `<ServiceOutage>`: XEP-0455: a status document was read from one of the server's status addresses after a connect failed with a transport error (`account outage_status` says when). Emitted on every fetch that read a document, an outage that is over (`active` false: the document is an empty object) included; a fetch that read nothing emits nothing and leaves its reason in `outage_status`'s `error`.
- `<XmlConsole>`: One element of the account's stream, while `xml_console` has the console on: SASL, SASL2 and FAST payloads, the XEP-0198 resume id, passwords (XEP-0077, a room's), private data-form fields and an upload slot's Authorization header are `[redacted]`; an element over 64 KiB is cut there with a `[truncated: N of M bytes shown]` marker. Nothing is emitted while the console is off.

## register

XEP-0077 in-band registration of a new account, one session per token.

    register cancel {token?: string}
    register connect {challenge?: string, domain?: string, host?: string, i2p?: bool, port?: int,
                      preauth?: string, proxy?: string, tls?: string, token?: string, tor?: bool,
                      url?: string}
    register create_account {acc: jid, roster?: bool, username?: string} -> string
    register form {token?: string}                              -> DataForm
    register invite {acc: jid}                                  -> string
    register media {var: string, token?: string}                -> base64
    register set_challenge {challenge: string, token?: string}
    register submit {values: dict, token?: string}

    DataForm = {fields: [FormField], instructions?: string, items?: [[DataFormItems]],
                legacy?: bool, reported?: [dict], title?: string, type?: string, ...}
    FormField = {label: string, required: bool, type: string, value: [string], desc?: string,
                 media?: DataFormFieldMedia, name?: string, options?: [DataFormFieldOptions],
                 var?: string, ...}
    DataFormFieldMedia = {cid?: string, height?: int, type?: string, uri?: string,
                          uri_type?: string, uris?: [dict], width?: int, ...}
    DataFormFieldOptions = {label?: string, value?: string, ...}
    DataFormItems = {value?: [string], ...}

- `cancel`: Abandon a registration session.
- `connect`: Open a registration session with a server; events follow under -token. It dials as an account with the same host, port, tls and websocket_url does (`account add`): with none of host, port and direct TLS named, the domain's SRV records (\_xmpps-client, then \_xmpp-client), then the domain on 5222.
- `create_account`: Ask the account's server to set an account aside for someone (XEP-0401, its urn:xmpp:invite#create-account ad-hoc command) and answer the xmpp: URI it hands back (xmpp:user@server?register;preauth=...), with which they register exactly that account. Since 1.2.0. Runs urn:xmpp:invite#create-account, sending its form back filled (username, roster-subscription) under the server's session, and reads the invitation's uri. ejabberd 26.09 lets the users its access_create_account rule names; Prosody 13 keeps it to its admins.
- `form`: The server's registration form for a session, with the fields of the XEP-0158 challenge not answered left out (a proof of work's field is always hidden: libtacky solves it).
- `invite`: Ask the account's server for an account invitation (XEP-0401, its urn:xmpp:invite#invite ad-hoc command) and answer the xmpp: URI it hands back (a XEP-0445 xmpp:inviter@server?roster;preauth=...;ibr=y), with which someone registers an account on that server and is added to the inviter's roster. Since 1.2.0. Runs urn:xmpp:invite#invite at the account's server through the account's XEP-0050 commands and reads the invitation form's uri (FORM_TYPE urn:xmpp:invite#invitation, or none, as Prosody writes it); a refusal reaches the error in words. ejabberd 26.09 (mod_invites) and Prosody 13 (mod_invites_adhoc, allow_user_invites) hand them out.
- `media`: A media element of the registration form (a CAPTCHA image), by field.
- `set_challenge`: Answer the other XEP-0158 challenge of a form that offers both (since 1.0.0-beta7): the form is rebuilt with that challenge's fields, and `<Form>` fires again (with `challenges` and `challenge`), followed by `<MediaReady>` for a CAPTCHA's image. Errors: no form, a challenge the form does not offer, a proof of work being solved.
- `submit`: Submit the registration form. A stream the server closed while the form was open (an idle timeout: nothing goes on the wire until now) is no \<Error\>: the submit dials again, asks for the form again and sends the answers in it, the new challenge and proof of work included, with no new \<Form\> unless the new form needs the user (a captcha image, a required field the answers leave empty). A close while waiting for the answer, or a dial again that fails, is the \<Error\> "The server closed the connection, try again".

Internal, the modules' own plumbing rather than an API: `session`.

`DataForm`: A XEP-0004 data form as form.tcl encodes it. `instructions`: Every \<instructions\> of the form, one per line. `items`: The table's rows: each a list of {var, values}. `legacy`: Set on a form made from a service's legacy fields (XEP-0055 without data forms); passed back as it came, it is answered the same way. `reported`: A result table's columns (XEP-0004 §3.4), when the form has one. `type`: `form` (questions), `result` (an answer, read-only), `submit`, `cancel`; absent reads as `form`.

`FormField`: One field of a data form. `type`: XEP-0004 field type: `fixed`, `boolean`, `text-multi`, `list-single`, `list-multi`, `text-private`, `jid-single`, ... `value`: A single-valued field's answer; `fixed` puts its prose here. `var`: The field's name, which the answer is keyed by.

`DataFormFieldMedia`: A form field's XEP-0221 media: the XEP-0231 blob it names inline (its bytes arrive with the form: `adhoc` stage media, `register media`, a `captcha <Challenge>`'s media), and/or the https renderings the host may fetch (a XEP-0158 CAPTCHA offers either). `cid`: The first cid: rendering's content id, whose bytes came inline and matched it; absent when the form names none. `height`: The rendering's height in pixels (the \<media\> height), when the form gives one. `type`: The MIME type of the cid rendering, else of the first https one. `uri`: The first https: rendering the form offers, which Tacky never fetches by itself; the host may, with `http download`, under the account's HTTP rules. A plain http: one is never passed on. `uri_type`: That https: rendering's MIME type. `uris`: Every https: rendering as {type, uri}, in the element's order. `width`: The rendering's width in pixels (the \<media\> width), when the form gives one.

`DataFormFieldOptions`: A reply or event object; fields not listed arrive as strings.

`DataFormItems`: A reply or event object; fields not listed arrive as strings.

## conn

The connection: the host's lifecycle words (suspend, resume, network, activity) fanned out over the accounts, and one account's session state.

    conn bound_jid {acc: jid}                                   -> string
    conn network_changed {acc?: jid}
    conn pull {acc: jid, event: string}
    conn resume {acc?: jid}
    conn set_active {active: bool, acc?: jid}
    conn set_online {online: bool, acc?: jid}
    conn suspend {acc?: jid}

    ConnState = "disconnected" | "connecting" | "authenticating" | "binding" | "connected" | "waiting" | "suspended" | "offline"

- `bound_jid`: The full JID the server bound this device's current session to (RFC 6120 bind, XEP-0386 Bind 2, which may choose another resource than the one asked for, or kept by a XEP-0198 resume), for telling this device apart in a session list (`clients list`, presence). "" while there is no stream: before the first ready and from the moment the stream goes (waiting, offline, suspended, disconnected) until the next ready. `conn <Bound>` says every change of it; `pull -event <Bound>` re-sends the current one.
- `network_changed`: The host's network changed: a waiting session dials now, a connected one is probed. Without -acc the backend fans it out over the enabled accounts and replies nothing (a count no -command hears); with -acc it reaches that account's session.
- `pull`: Re-emit the session's current state as the event named, for a host that attaches late.
- `resume`: Come back from `suspend`: resume the held session, or bind afresh. Fanned out without -acc, like network_changed.
- `set_active`: XEP-0352: whether the user is looking; remembered for accounts built later. The fan-out form (no -acc) is what every host sends; it is remembered for accounts built later. It is also what chats looking means by an active app, and becoming active reads the views chats view held meanwhile.
- `set_online`: Whether the host has a network (LIVENESS.md §9); remembered for accounts built later. As set_active: fanned out without -acc and remembered.
- `suspend`: The host is about to freeze: drop every socket without a footer and wait to be resumed. Fanned out without -acc, like network_changed.

Internal, the modules' own plumbing rather than an API: `csi_supported`, `durable`, `features`, `inline`, `state`, `status`.

`ConnState`: A session's state, as `conn <State>` reports it (connection.tcl). `offline` is `waiting` for a host that said there is no network (`conn set_online 0`): nothing is counted down, the session dials when the network is back. A disabled account (`account disable`) is `disconnected`; since 1.2.0 no state belongs to the removed installation `offline` setting, which never had one of its own.

Events:

    conn <AuthError> {acc: jid, message?: string, relink?: bool}
    conn <Bound> {acc: jid, jid: string}
    conn <ConnError> {acc: jid, message?: string}
    conn <Disconnected> {acc: jid, message?: string}
    conn <Features> {acc: jid, features?: string}
    conn <State> {acc: jid, state: ConnState, attempt?: int, retry_in?: int}

- `<AuthError>`: Sign-in was refused.
- `<Bound>`: The full JID of the account's current session (`bound_jid`) changed: on every ready, a fresh bind, a Bind 2 bind or a resume (which keeps the JID bound before), with the JID the server bound; and with "" once when the stream goes (waiting, offline, suspended, disconnected).
- `<ConnError>`: A connection failure the session retries by itself.
- `<Disconnected>`: The session ended for good.
- `<Features>`: The server's post-auth features, on every ready, and again when the server's own come after it (a SASL2 + Bind 2 sign-in, where the ready carries the bind's inline features and what the pre-auth features offered the session).
- `<State>`: The session's state changed; `waiting` carries retry_in and attempt.

## setting

Installation-wide settings, a key/value store the host reads and writes, and the installation's answers about certificates that do not verify for the requests of no account (CERTPIN). Keys are free-form. `attachment_autofetch` and `attachment_autofetch_stickers` (since 1.2.2 each `contacts`, `never` or `anyone`; unset is `contacts`): whether a file or picture a sender shares (`file download -auto`, `http download -auto`), and for the second a sticker (`http download -auto 1 -sticker 1`), is downloaded without a tap. `contacts`, the default of both (the stickers' was `everyone` before 1.2.2): only from mutual contacts since 1.2.5, a contact with a subscription both ways (`both`; to or from was enough before), or the account itself; a room's occupant is no contact whoever the room says is behind the nick, so a room's pictures and stickers, and those of a room's private messages, are not downloaded by themselves (until 1.2.2 an occupant whose real JID the room showed counted as that contact). A service of the account's own server counts as a contact since 1.2.2: a JID with no localpart and no resource whose domain is the account's or a subdomain of it (pubsub.example.org for example.org: the sticker catalogue's service, and a pack sheet served from there); another server's service does not, nor a user of the account's server who is not a contact. `never`: none. `anyone`: from any sender. WARNING: `anyone` lets any sender, strangers included, make this device fetch a URL of their choosing by itself, which tells that host the user's IP address and that they are online, and fetches content nobody vetted; a host should not offer it to its users. The older value `everyone` is `contacts`, not `anyone`: a store holding it is rewritten as `contacts` when it opens (the installation's settings and an account's copy, logged once at inform), and any other unknown value reads as `contacts` too. `attachment_autofetch_foreign` (the host) and `attachment_autofetch_max` (the size) apply on top of `attachment_autofetch`. `happy_eyeballs` (`0` off, unset or anything else on; since 1.2.0, on by default since 1.3.0, before which only `1` was on): XEP-0495 Happy Eyeballs, each account's SRV dial racing the targets of one SRV priority together (IPv6 first, the families alternating, 250 ms apart) before it tries the next priority, the losing attempts closed once one wins; read at each connect. An account with a proxy never races: it dials the proxy once and the proxy resolves the domain. `iap` (`1` on, unset or anything else off, since 1.2.0): XEP-0509 Initial Authentication Pipelining, a redial's SASL2 authentication sent with the stream open, before the features, where the server advertised a config version on an earlier stream (no server known to the rigs does yet). Since 1.3.0 the version and the server's pre-authentication offer are kept in the account's store, never a credential, so the first dial after a restart pipelines too; dropped when the server reports a changed configuration or the account's server changes. `preserve_history` (`0` or `1`, unset is `1`, since 1.0.0-rc1; on by default since 1.1.3): the master switch of kept history. On, no message is ever deleted: every account keeps the earlier forms of a message a correction or retraction replaces (`message revisions`), a retracted message's downloaded files stay, and `message clear_history` archives rows instead of deleting them. `0`: a correction overwrites and keeps nothing, a retraction leaves only its tombstone and deletes the message's downloaded files, `clear_history` deletes; turning it off PURGES at once, with no undo, everything kept so far: every message's kept revisions (what corrections and retractions replaced), every archived row and the downloaded files only those named, from every account's store (an account not loaded as its client starts), so a host should ask the user to confirm before it writes `0`; set to `1` again, keeping starts from then and nothing purged comes back. A build before 1.1.3 reads an unset key as off and purges the same way when it starts. `xml_console_backlog` (a count; unset or 0 is none, at most 100000): each account's session keeps the last that many elements of its stream in memory, rendered and redacted as the XML console's and 2 MiB of text at most, whether the console is on or not, for `account xml_console` to answer as its `backlog`; applied to every account at once when set, never stored beyond the setting itself and never logged; 0 drops what was kept. `otr_enabled` (`0` or `1`, unset is `1`, since 1.1.0): OTR v3 secret chats (module `otr`); at 0 nothing of them is offered and an OTR message is the foreign-encryption notice. `mtproto_enabled` (`0` or `1`, unset is `1`, since 1.1.3): MTProto secret chats over a gateway (module `mtproto`); at 0 the feature is not advertised, nothing is started or accepted and the gateway's relaying is refused. `software_info_public` (`0` or `1`, unset is `0`, since 1.2.0): at 1 every account's disco#info carries a XEP-0232 software information form (XEP-0128; FORM_TYPE urn:xmpp:dataforms:softwareinfo) naming the software and the library's version as XEP-0092 would, never the OS; public, unlike `software_version_private`'s answer, since anyone may ask a client's disco#info, and hashed into the caps ver, which peers learn from the next presence. `mail_enabled` (`0` or `1`, unset is `1`, since 1.3.0): Delta Chat through the domain's mail gateway (module `chatmail`, urn:tacky:mail:0); at 0 the feature is not advertised and mail from the gateway is stored as its notice. `matrix_e2e_enabled` (`0` or `1`, since 1.2.0; unset is `1` since 1.3.0, `0` in 1.2): Matrix end-to-end encryption through a gateway (module `matrix`); at 0 nothing is advertised or registered and the gateway's iqs are refused; on, an account whose server has no Matrix gateway registers nothing and advertises nothing of Matrix until one is found. `matrix_encrypt_dms` (`0` or `1`, unset is `1`, since 1.2.0): a new Matrix DM we start is created encrypted. `matrix_rtc_private_focus` (`0` or `1`, unset is `0`, since 1.3.0): at `1` a MatrixRTC call's server and its JWT service may be on a private or loopback address (a test rig); at `0` they must be on public addresses. Either way they are dialled over https and wss only, never plain http or ws. An account's own setting (`setting set -acc A`, the account's scope, not the installation's): `retract_hint` (`0` or `1`, unset is `1`, since 1.2.4): in a chat on OMEMO 2 a retraction rides inside the encryption, and on, a bare `<retract id/>` stands beside the ciphertext, which the server's archive (ejabberd's mod_mam) deletes the original message by; the server learns which message was retracted. At `0` nothing of the retraction is outside the envelope and the archive keeps the original's ciphertext; a retraction that cannot be sealed (a device on OMEMO 0.3 alone aside, which gets it in the clear as always) is then not sent at all, where on it goes as the bare `<retract/>`. Read at each retraction; not synced between devices. `legacy_file_metadata` (`0` or `1`, since 1.2.1; unset is `0` since 1.2.8, `1` before): at `1` an uploaded file sent under OMEMO 0.3, which has no envelope, carries its XEP-0385 SIMS beside the ciphertext so a 0.3 reader shows it by name and a voice note as one: the file's name, size and media type and a note's length go in the clear, to the peer's server and into both sides' archives (never the thumbnail, the hash or the source, which is the encrypted aesgcm:// body); at `0` or unset nothing of the file stands beside the ciphertext, the body alone, and a 0.3 reader shows a file with no name. OMEMO 2 seals the metadata either way, and the account's own server sees the name, the size and the type in the upload slot request whatever this says. `file_never_plain` (`0` or `1`, unset is `1`, since 1.2.9): at `1` every file sent through an upload (`message send_file`, `send_album`, a forward of an encrypted file, `retry_upload`, a scheduled file, `upload_slot`'s `encrypt` for a host that uploads itself) goes up encrypted (XEP-0454, AES-256-GCM), its aesgcm:// url carrying the key, in a chat without OMEMO too: one-to-one, a room, a channel, a gateway's user (a gateway that cannot open aesgcm:// refuses the message, and the row fails with its words; tackygram from 0.4.3). Without OMEMO the url and its key go in the clear in the message, so this keeps the file off the server's disk in the clear, not from anyone who reads the message, the server's operator included; such a share carries no thumbnail and no hash, its name, size and type only as `legacy_file_metadata` allows, and an album goes as one message per file. A client without XEP-0454 shows a link it cannot open. At `0` a chat without OMEMO uploads in the clear as before 1.2.9. OMEMO chats are encrypted either way; stickers already on a server (a pack's) are sent by their url and uploaded by nobody. Since 1.2.11 a file for a user or a room behind a gateway the account is registered with, in a chat without OMEMO, goes to the gateway's own upload service when the peer's bare JID lists urn:xmpp:http:upload:0 in its disco#info (a gateway serving its users' uploads advertises it on their and its rooms' JIDs, never on its domain), in the clear over TLS whatever this says: the gateway is the recipient's side and hands the bytes on to its network, so nothing of the file is stored on the account's server (`file upload` `peer`); a gateway with no such service, or that gives no slot, gets the file through the account's own service as above (so too a file whose PUT to the gateway failed, tried once more there). An album to such a chat keeps its one-row form, each file asked of the gateway first. A scheduled file still goes through the account's own service. `file_direct_fallback` (`0` or `1`, unset is `1`, since 1.2.9): at `1` a file whose upload failed for any reason but the user's cancel (the server's limit, its quota, a refused slot, the network) goes straight to the contact's device where a one-to-one chat allows (JINGLE-FT.md: a contact, not a gateway's user, with a device online that takes XEP-0234, in an OMEMO chat XEP-0391 too); at `0` the row fails and its `<Status>` says with `direct` whether `message send_direct` can still send it, for the host to ask. A file over the server's known limit, or for a server known to have no upload service, is not tried: it fails or goes direct at once. Before 1.2.9 only that case went direct, whatever was set. `messages_from_strangers` (`0` or `1`, unset is `0`): at 0 a one-to-one stanza (message, sealed or not, file offer, captcha, mediated invite, and a call propose where `calls_from_strangers` is unset) from a stranger is dropped unread and told as message `<Blocked>` with reason `stranger`. Not a stranger, as ejabberd's mod_block_strangers allows: a roster item at subscription to, from or both; a user of a transport (XEP-0100), that is a sender whose domain part is a bare domain JID in the roster at subscription to or both (the account registered with and subscribed to that gateway; a gateway at from or none vouches for nobody), whether or not the user is a roster item; a server or component (a JID with no localpart); a room joined or subscribed to; the account's own copies; someone this account has written to in a one-to-one chat (a message of ours in the chat of that bare JID, sent here or by another device of ours and stored from a carbon or the archive), so a stranger's answer to us is kept; someone this account has asked to subscribe to while the request waits (a roster item at subscription none with ask subscribe). The archive catch-up applies the same rule, a page of the archive judged as a whole: a message of ours on the page to the sender counts as one stored, and what the rule dropped earlier in the same catch-up run (500 at most) is stored once a later page of the run brings our message to its sender (since 1.2.0). Only messages of ours in the store count: one `message clear_history` moved away, or one older than anything this device read from the archive, does not, so a device may keep a stranger's answer another device drops. `calls_from_strangers` (`0` or `1`; unset follows `messages_from_strangers`; since 1.2.0): the same rule for a call propose (XEP-0353) alone, so a host can let strangers write but not ring, or the other way round. At 0 a stranger's propose, a stranger as `messages_from_strangers` has it, is dropped before anything is answered: no `<ringing/>` (which would tell the caller the device is online and its full JID), no `<reject/>`, no calls `<Incoming>`, no call record; it is told as message `<Blocked>` with reason `stranger`. A server or component (a JID with no localpart) is no stranger here either, as mod_block_strangers has it for messages, so whoever runs a domain can ring from its bare domain. Read at each propose. A client in the call tier (storage `call`) applies neither rule: the roster is in the shut store. `ice_relay_only` (`0` or `1`, unset is `0`, since 1.2.13): at `1` no peer learns this device's address. Calls (one-to-one, group-call legs) open their peer connection with the ICE transport policy relay on every media backend (tacky_media_peer_config.relay_only, the host's createPeer relayOnly, the page's \<MediaOpen\> relay_only), with only the TURN services the account's server lists (XEP-0215), and no host or server-reflexive candidate is ever sent (any the backend still reports is dropped); a call where the server lists no TURN service, or none answers with credentials, fails with reason `relay-unavailable` (calls \<Failed\>) and the peer gets \<failed-transport/\>, rather than go direct. Direct file transfers (XEP-0234) use only relayed transports: the data channel over TURN with the same policy, SOCKS5 with no listener or address of ours offered and only our own server's XEP-0065 proxy dialled or offered (a candidate of the peer's own proxy on another server is not tried), and IBB; with no TURN service a data channel is skipped for the next transport (as the sender) or replaced with IBB (as the receiver), and a file that cannot go so goes by upload. Read at each call and transfer; a host should say the setting needs a TURN service of the account's server (`extdisco fetch` answers its URLs). `offline` (since 1.1.5) was removed in 1.2.0: the installation-wide offline mode is gone, a written key is kept and does nothing; an account is taken off the network on its own with `account disable` (its push targets disabled on the server first) and brought back with `account enable`. `link_previews` (`never`, `sender` or `always`; unset, or any other word, is `sender`; since 1.1.6, module `linkmeta`): XEP-0511 link previews. `never`: none is attached to what we send and none shown (Message.link_metadata absent, a received one not even kept); `sender`: the previews others attached are shown, none is made of ours; `always`: as `sender`, and `message send` attaches a preview of the body's first https link, which this device fetches (the site sees our address, as opening the link would), and `linkmeta preview` answers. A receiver never fetches anything for a preview.

    setting certificates {}                                     -> [CertificateTrust]
    setting get {key: string, acc?: jid}                        -> string
    setting get_many {keys: [string], acc?: jid}                -> {string: string}
    setting ignore_certificate_errors {host: string, sha256?: string} -> timestamp_s
    setting list {}                                             -> [string]
    setting pull {key: string, event?: string}                  -> string
    setting set {key: string, value: string, acc?: jid}
    setting trust_certificate {host: string, sha256: string}    -> CertificatePin
    setting untrust_certificate {host: string}                  -> string

- `certificates`: The certificates the user accepted although they do not verify for the requests of no account (`http request`: the SSO broker; the directory lookup): one entry per host, its pin and/or its exception. The installation's list, kept beside tls_ca_file and not a setting (`setting list` does not show it). An account's connection and transfers use the account's list instead (`account certificates`).
- `get`: A setting's value, empty when unset.
- `get_many`: Since 1.2.0. Several settings' values at once, keyed by the setting key as given: each the value `get` answers for that key (empty when unset), so a host reading many at start makes one round trip.
- `ignore_certificate_errors`: Accept the certificate the last `setting <CertificateUntrusted>` for the host named, and no other, for seven days in the requests of no account, answering the end (seconds since the epoch). As `account ignore_certificate_errors`: since 1.2.0 bound to that certificate, another one there refused and reported as changed, and an error when none was reported for the host. A pin held for the host stays. Nothing is retried: the host repeats the request it made.
- `list`: The setting keys.
- `pull`: Re-emit a setting's \<Changed\>.
- `set`: Write a setting; emits \<Changed\>.
- `trust_certificate`: Pin the exact certificate a `setting <CertificateUntrusted>` named for its host, for the requests of no account, until removed; an exception held there ends. As `account trust_certificate`: only that certificate is accepted, and the handshake's signature is still checked. Nothing is retried: the host repeats the request it made. The browser build cannot honour it.
- `untrust_certificate`: Forget the installation's pin and exception for the host: its next certificate is judged as any other.

Events:

    setting <CertificateUntrusted> {changed: bool, host: string, reason: string, sha256: string,
                                    source: string, detail?: string, exception_ended?: bool,
                                    issuer?: string, not_after?: timestamp_s,
                                    not_before?: timestamp_s, previous_sha256?: string,
                                    subject?: string}
    setting <Changed> {key?: string, value?: string}

- `<CertificateUntrusted>`: A request of no account (`http request`: the SSO broker; the directory lookup) refused the server's certificate; the request failed as before, and `setting trust_certificate` or `setting ignore_certificate_errors` is the user's answer. The account event's fields without `acc`. The same refusal is reported once a minute at most, so a lookup per keystroke does not ask per keystroke; an answer lets the next one through at once. Never from the browser build, whose TLS is the page's.
- `<Changed>`: A setting changed.

## chatlist

The chat list: one row per chat with its last message, unread counts and pin order.

    chatlist close {acc: jid, jid: jid}                         -> string
    chatlist get {acc: jid}                                     -> [ChatEntry]
    chatlist mark_unread {acc: jid, jid: jid, on: bool}         -> string
    chatlist move {acc: jid, jid: jid, place: int}              -> string
    chatlist pin {acc: jid, jid: jid}                           -> string
    chatlist reopen {acc: jid, jid: jid}                        -> string
    chatlist unpin {acc: jid, jid: jid}                         -> string

    ChatEntry = {approved: bool, autojoin: bool, groupchat: bool, groups: [string], jid: jid,
                 last_activity: timestamp_us, unread: int, unread_mentions: int, acc?: string,
                 ask?: string, bot?: bool, callable?: bool, channel?: bool, closed?: bool,
                 draft?: string, draft_ts?: string, encrypted_possible?: bool,
                 idle_since?: timestamp_us, invited?: bool, kind?: string, last_message?: Message,
                 marked_unread?: bool, matrix?: MatrixChatEntry, mtproto_capable?: bool,
                 mtproto_device?: string, mtproto_direct?: bool, mtproto_direct_capable?: bool,
                 mtproto_owner?: string, mtproto_state?: MtprotoChatState, mtproto_ttl?: int,
                 mtproto_verified?: bool, muted_until?: string, name?: string, name_source?: string,
                 nick?: string, notify?: string, otr_capable?: bool, otr_fingerprint_changed?: bool,
                 otr_state?: OtrState, otr_tagged?: bool, otr_trust?: OtrTrust, peer?: jid,
                 pinned?: int, pm?: bool, presence?: string, resource?: string, room?: jid,
                 room_error?: string, room_name?: string, room_reason?: string, room_state?: string,
                 source?: string, space?: jid, space_verified?: bool, status?: string,
                 subscription?: string, ...}
    Message = {edited: bool, edited_ts: timestamp_us, is_outgoing: bool, mentions_me: bool,
               reply_to_ts: timestamp_us, retracted: bool, sticker: bool, timestamp: timestamp_us,
               actions?: [QuickAction], caption_id?: string, caption_ts?: timestamp_us,
               content?: MessageContent, encryption?: string, error?: string,
               expires_at?: timestamp_us, fail_reason?: string, fault?: string,
               forward_author?: string, forward_chat?: jid, forward_date?: int, forward_from?: jid,
               forward_timestamp?: timestamp_us, from_jid?: jid, has_history?: bool, id?: string,
               jid?: jid, link_metadata?: [LinkMetadata], links?: [string], me?: bool,
               me_text?: string, media?: string, mentions?: [Mention], moderated_by?: string,
               newtimestamp?: timestamp_us, nick?: string, occupant_id?: string,
               omemo_left_out?: [jid], omemo_profiles?: [string], origin_id?: string,
               own_id?: string, reactions?: {string: Reaction}, remote_status?: string,
               reply_author_jid?: jid, reply_body?: string, reply_id?: string, reply_kind?: string,
               reply_to?: jid, reply_to_id?: string, responses?: [QuickResponse],
               retract_reason?: string, schedule_id?: string, scheduled_at?: timestamp_us,
               sender_fp?: string, server_id?: string, server_status?: string, silent?: bool,
               spans?: [Span], sticker_pack?: string, sticker_pack_uri?: string,
               styled?: [StyledBlock], thread?: string, thread_parent?: string,
               thread_root_id?: string, thread_root_ts?: timestamp_us, transferred_from?: int,
               ttl?: int, unreadable?: string, untrusted_sender?: bool, ...}
    QuickAction = {id: string, label: string, ...}
    MessageContent = {type: string, accuracy?: double, active?: bool, actor?: jid, address?: string,
                      attachments?: [Attachment], attrs?: dict, body?: string, caption?: string,
                      count?: int, crypto?: int, device?: int, direction?: string,
                      duration_ms?: int, first_ts?: timestamp_us, heading?: int, id?: string,
                      inviter?: jid, jid?: jid, kind?: string, last_ts?: timestamp_us, lat?: double,
                      live?: bool, live_stopped?: bool, live_until?: timestamp_us, lon?: double,
                      matches?: [TextRange], name?: string, new_nick?: string, nick?: string,
                      not_for_us?: int, own?: bool, poll?: Poll, profile?: string, reason?: string,
                      room?: jid, sid?: string, state?: string, tel?: [string], text?: string,
                      unknown_sender?: int, uri?: string, video?: bool, ...}
    Attachment = {mime: string, name: string, path: string, size: int, thumb: string,
                  thumb_height: int, thumb_width: int, type: string, url: string, date?: int,
                  desc?: string, downloaded?: bool, duration?: int, encrypted?: bool, hash?: string,
                  height?: int, kind?: string, localpath?: string, name_unauthenticated?: bool,
                  p2p?: bool, p2p_from?: string, p2p_sid?: string, p2p_state?: string,
                  p2p_to?: string, sfs_id?: string, unreadable?: string, verified?: bool,
                  width?: int, ...}
    TextRange = {length: int, offset: int, ...}
    Poll = {allow_multiple: bool, closed: bool, hide_results: bool, id: string, my_choices: [int],
            options: [PollOption], question: string, results: bool, total: int,
            votes: {string: [int]}, closes?: string, deadline?: timestamp_us, description?: string,
            verified?: bool, ...}
    PollOption = {count: int, emoji: string, label: string, voters: [string], ...}
    LinkMetadata = {url: string, description?: string, image?: string, site?: string,
                    title?: string, ...}
    Mention = {begin: int, end: int, uri: string, active?: bool, jid?: jid, kind?: MentionKind,
               noping?: bool, occupant_id?: string, role?: string, ...}
    MentionKind = "user" | "everyone" | "role"
    Reaction = {mine?: bool, reactors?: [string], ...}
    QuickResponse = {label: string, value: string, ...}
    Span = {begin: int, end: int, kind: string, href?: string, ...}
    StyledBlock = {kind: string, blocks?: [StyledBlock], depth?: int, fence?: bool, lang?: string,
                   runs?: [StyledRun], text?: string, ...}
    StyledRun = {marker: bool, styles: [string], text: string, ...}
    MatrixChatEntry = {encrypted: bool, trust: MatrixChatTrust}
    MatrixChatTrust = "verified" | "unverified" | "mixed" | "none"
    MtprotoChatState = "requested" | "offered" | "ready" | "ended" | "elsewhere"
    OtrState = "pending" | "plaintext" | "awaiting" | "encrypted" | "finished"
    OtrTrust = "untrusted" | "smp" | "manual"

- `close`: Close a chat: it leaves the list of conversations while its history, its roster item or bookmark, its pin and its mute are kept, and its row is re-emitted with `closed` set. A new message in it, ours or theirs, or `reopen` brings it back. Kept per account on this device (setting chatlist_closed), not synced. Fails on a chat the list has no row for.
- `get`: Every chat row, with its last message and unread counts.
- `mark_unread`: Mark a chat unread, or take the mark away: its row is re-emitted with `marked_unread`, and `unread` keeps the real count. The mark goes by itself when the chat is read on this device (`message mark_own_read`, `chats view` of the chat on screen, whether or not the read point moves) and when our read point moves past the moment it was made (a message of ours, or a XEP-0490 read point or displayed marker from another device of ours read after it); a new message from someone else leaves it. The marks are the account's and synced to its other devices through the private PEP node urn:tacky:chatunread:0, sealed to the account's own devices and signed as the pins are (pte_seal); a newer list from another device replaces them whole, and without an OMEMO identity they stay on this device. A secret chat's mark stays on this device. Marking a marked chat, or unmarking one that is not marked, changes nothing. Fails on a chat the list has no row for (marking only).
- `move`: Move a pinned chat to another place in the pinned run, the chats between shifting by one: a place before the first is the first, any place after the foot the foot. Places count as ChatEntry.pinned does, a chat pinned on another device that has no row here among them. Every pinned row this device has is re-emitted with its place, and the new order is synced as `pin`'s is; a secret chat's pin stays on this device wherever it moves and keeps its place through another device's list, and a move that changes only where a secret chat's pin sits is kept here, not synced. A move to the place the chat has changes nothing. Fails on a chat the list has no row for and on one that is not pinned ("not pinned: J"). Answers the pin list.
- `pin`: Pin a chat to the foot of the pinned run. The pin order is the account's and synced to its other devices through the private PEP node urn:tacky:chatpins:0, sealed to the account's own devices and signed as drafts are (pte_seal); a newer list from another device replaces it whole, and without an OMEMO identity it stays on this device. Pinning a pinned chat changes nothing. Fails on a chat the list has no row for.
- `reopen`: Bring a closed chat back into the list of conversations, as when the user opens it again; its row is re-emitted. A chat that was not closed is left alone.
- `unpin`: Unpin a chat; the chats behind it move up. Synced as `pin` is; unpinning a chat that is not pinned changes nothing.

`ChatEntry`: One chat list row. `ask`: `subscribe` while our own request is unanswered. `bot`: Since 1.2.0. A 1:1 chat whose contact is a bot: its disco identity (through the XEP-0115 caps of a device online, or a disco#info answer of theirs) has category `client` type `bot`, on any server, a gateway's users among them. Learnt lazily and kept in the account's store, so a restart has it before any answer; a later answer that says otherwise changes it and the row is said again. False for a room, a room PM, a secret chat and a contact not (yet) known to be a bot. `callable`: Whether the peer can take a call right now: an online resource of a 1:1 contact advertises the Jingle call features (`tacky_caps`), or the chat is a Matrix user's through a gateway that carries calls (urn:tacky:matrix-e2e:0#calls, since 1.2.0). `channel`: Since 1.2.0. A room (kind `muc`) that is a broadcast channel: its disco#info carries a `urn:tacky:room:1` form whose `kind` is `channel` (a gateway's Telegram channel). Learnt from the room's disco#info and kept in the account's store, so a restart has it before the room answers again; a later answer that says otherwise changes it and the row is said again. False for every other room (a group, supergroup, forum or gigagroup, and a plain XEP-0045 room) and for every 1:1 chat. `closed`: Whether the user closed the chat (`chatlist close`): the row stays -- a contact is still a contact, a room's bookmark still there -- but a front end leaves it out of its conversations until a new message or `chatlist reopen` clears it. `draft`: NOTIFY.md §3: the draft other devices published, and its stamp. `idle_since`: A 1:1 contact's XEP-0319 idle time across their resources (`presence idle`), 0 for none and always for a room; tacky re-emits the row when it moves. `invited`: A group chat we are not in (no `autojoin`) that holds an invite still `pending`: usually why an unjoined room is listed at all. `kind`: What kind of conversation the row is: `muc` for a XEP-0045 room, `mix` (since 1.3.0) for a XEP-0369 channel's chat (module `mix`; jid `channel?join`, groupchat true, its rows as a room's), `secret` (since 1.1.0) for an OTR v3 secret chat (module `otr`), `mtproto` (since 1.1.3) for an MTProto secret chat (module `mtproto`, jid \<peer\>@\<gateway\>/e2e-\<id\>, the same shape otherwise: peer, its own history, mute and pin, this device's alone; `mtproto_state`, `mtproto_owner`, `mtproto_ttl`), and `chat` for anyone else. A secret chat is a row of its own beside the contact's `chat` row, which it never changes: its `jid` is the peer's full JID, its `peer` the contact's bare JID (whose name, avatar and presence it shows), its own last message, unread count, mute, pin and closed state; it exists on this device only (never synced, its pin and mute stay here) and goes away (\<Remove\>) with `otr forget` or `otr decline`. `last_activity`: The stamp of `last_message`; for a chat whose every message this device cannot read (Message.unreadable), the newest of those, so the chat is listed with no preview; 0 for a chat with no history. `last_message`: The chat's newest message this device can read, whole, in the shape `message/history` returns; absent when the chat has no such history. `marked_unread`: Since 1.2.4. The user marked the chat unread (`chatlist mark_unread`): a host draws an unread badge or dot though `unread` may be 0, which stays the real count. Taken away when the chat is read on this device (`message mark_own_read`, `chats view`), when our read point moves past the moment of the mark (a message of ours, a read on another device of ours after it), and by `mark_unread` with `on` false. Synced across the account's devices as the pins are (urn:tacky:chatunread:0); a secret chat's mark stays on this device. `matrix`: Since 1.2.0. On a Matrix chat (a 1:1 or a room on a gateway with urn:tacky:matrix-e2e:0): whether it is encrypted and its trust in a word; absent on any other row. `mtproto_capable`: Since 1.1.3. A 1:1 contact who is a gateway's user and whose caps or gateway carry urn:tacky:mtproto-e2e:0: a front end offers "Start secret chat" (`mtproto start`). `mtproto_device`: Since 1.2.0. A kind `mtproto` row of a direct chat: the resource of the peer's device the chat lives on; empty for a gateway's chat. `mtproto_direct`: Since 1.2.0. A kind `mtproto` row: a direct chat between two XMPP devices (urn:tacky:mtproto-direct:0, experimental: a "Telegram-style secret chat"), not one relayed by a gateway. `mtproto_direct_capable`: Since 1.2.0. A 1:1 contact who is no gateway's user, in the roster with a subscription, with a device online whose caps carry urn:tacky:mtproto-direct:0: a front end offers "Start Telegram-style secret chat (experimental)" (`mtproto start`, `mtproto devices` when there are several). `mtproto_owner`: Since 1.1.3. A kind `mtproto` row: the resource of the device that owns the chat (this one). `mtproto_state`: Since 1.1.3. A kind `mtproto` row: where the chat stands. `mtproto_ttl`: Since 1.1.3. A kind `mtproto` row: the self-destruct timer in seconds, 0 for none. `mtproto_verified`: Since 1.2.0. A kind `mtproto` row: the user marked the key compared with the peer (`mtproto verify`); a new chat is unverified. `name`: The room's bookmark name, else (since 1.2.1) the name the room's disco#info identity gives, kept across restarts (a bookmark `accept_invite` or `bookmarks join` wrote names none); for a MUC PM the nick when nothing else names it; for a person the roster name, else the nick they publish (XEP-0172 over PEP), else the nick their own latest 1:1 message or subscribe carried (XEP-0172 §4.2/§4.3; never a room's, a PM's or a relayed one, never for a JID the roster names). "" when none says. `name_source`: Since 1.1.3, for a person's row: what `name` comes from, `roster` (the user's own name for the contact), `pep` (the nick the person publishes) or `carried` (the nick a stranger's own message or subscribe carried, which nobody vouched for: show the address beside it); '' for a room's, a PM's or no name. A carried nick arrives with control and invisible format characters (bidi overrides, zero-width) taken out. `nick`: A room's: our own nick there, from its bookmark. A MUC PM's (`pm`): the occupant's nick in `room`. `otr_capable`: Since 1.2.0. A 1:1 contact with a device online whose caps carry urn:tacky:otr:0 (docs/protocol/otr-0.md): it announces OTR v3 secret chats, which `otr start` with the bare JID then asks of that device; false while otr_enabled is 0. Said again when a caps answer changes it. `otr_fingerprint_changed`: Since 1.2.0. A `kind secret` row's otr \<State\> `fingerprint_changed`: the peer's key changed and the chat holds its sends until the user has seen it; absent on other rows. `otr_state`: A `kind secret` row's OTR session state (`otr state`); absent on other rows. Since 1.1.0-beta1. `otr_tagged`: Since 1.2.0. A 1:1 contact whose message once carried OTR's whitespace tag offering version 3 (any OTR client may add one to a plaintext message): it speaks OTR though no caps say so. Remembered in the account's store from the first such message (while otr_enabled is on, from a contact, never a room's), and kept. `otr_trust`: A `kind secret` row's trust in the peer's fingerprint, the lock a host draws: `untrusted`, `smp` or `manual`; absent on other rows. Since 1.1.0-beta1. `peer`: A `kind secret` row's contact, the bare JID its name, avatar and presence are the ones of; absent on other rows. Since 1.1.0-beta1. `pinned`: The chat's 1-based place among the chats pinned to the top of the list, 0 for the rest (`chatlist pin` / `unpin` / `move`). The order is synced across the account's devices, and a place may skip a number while a chat pinned on another device has no row on this one yet. `pm`: Whether the row is a XEP-0045 private message with a room's occupant: its `jid` is `room@muc/nick`, the only chat JID with a resource, and `room`, `nick` and `room_name` say whose and where. `presence`: CHATLIST.md §4: a 1:1 contact's best show (`available`, `chat`, `away`, `xa`, `dnd`), `""` offline and always for a room -- the dot on the row's avatar; tacky re-emits the row when it moves. `resource`: A `kind secret` row's device: the resource of the peer's full JID the chat is bound to; absent on other rows. Since 1.1.0-beta1. `room`: A MUC PM's (`pm`): the room's chat JID (`room@muc?join`), the chat to open for the room itself; absent on other rows. `room_error`: Rooms only: the stanza error condition the join failed with (`registration-required`, `forbidden`, `conflict`, `not-authorized`, `service-unavailable`, `item-not-found`, `remote-server-not-found`, `remote-server-timeout` when the room never answered, `jid-malformed`, `gone`, ...), for a host that words the reason itself; "" unless room_state is `error` (since 1.0.1). `room_name`: A MUC PM's (`pm`): the room's bookmark name, else (since 1.2.1) the name its disco#info identity gives, `""` for a room with neither (a front end falls back to the room's address); absent on other rows. `room_reason`: Rooms only: room_error in English words, "" unless room_state is `error`. `room_state`: Rooms only: `joined`, `joining`, `idle`, `disconnected` or `error`, and when it is `error`, room_reason and room_error say why. A refusal in a room we are in (a nick change the room turned down) leaves it `joined`. `source`: Which list the chat is in: `roster` (a contact), `bookmarks` (a room), `mix` (since 1.3.0: a XEP-0369 channel the account is in, `mix list`; leave it with `mix leave`), or `free` -- history with someone in neither, who has no roster item to rename or remove and is offered "Add to contacts" instead (`ChatRowMenu.qml`). `space`: The JID of the XEP-0503 space the room belongs to (SERVICE/NODE, as spaces list names it), from the room's disco#info (a urn:xmpp:spaces:0 form's parent, or muc#roomconfig_pubsub in a room that advertises urn:xmpp:spaces:0) once it has answered, kept across restarts; the room's claim, checked against the space's items since 1.3.0 (space_verified); absent for a room in none and for a 1:1 chat. Since 1.2.0 (reserved at 0.9.9-alpha6). `space_verified`: Since 1.3.0, beside space: true once the space's items were seen to list the room (XEP-0503 §5.5: the kept space, or its items asked of our own server's pubsub service once a session when the room's disco#info answers; a space on another service is never asked, the claim naming any JID the room owner chose), false while unchecked, when the space does not list it or is another service's and not kept, space then being the room's word alone. `status`: Since 1.1.7. A 1:1 contact's one status (module `status`: their XEP-0107 mood's text, else the presence \<status/\> of the device they used last that has one), the emoji and the text as one line; "" for none and always for a room. tacky re-emits the row when it moves (status \<Changed\>). `subscription`: The roster item's, carried whole: `none`, `to`, `from`, `both`.

`Message`: One row of a chat's history (messagestore.tcl); fields the table leaves untyped arrive as strings. Since 1.2.0 a row is named by its `id`: opaque, unique within the account, given when the row is stored and the same for as long as it lives. Its `timestamp` is when it was said and the chat's order, but not its identity: the store moves it a microsecond to keep two rows of a chat apart, a send of ours moves to the server's stamp when it is confirmed, and an archive copy settles onto the row it duplicates. Every method that names a message takes `-id` (the older `-timestamp` is deprecated and goes in 1.3), and every event that names one carries its `id`, so a host keys its rows by `id` and never has to follow a stamp. `actions`: Since 1.1.7 (XEP-0439 Quick Responses): the actions the message offers, in the order sent (a bot keyboard's rows one after another), for buttons under it; any message's, not only the newest one's, may be pressed (`message select_action`). The fallback lines naming them (XEP-0428 for urn:xmpp:tmp:quick-response) are not in the body. A correction from the sender replaces them, one with none takes them away; one changing only these keeps no revision and leaves the row unmarked as edited. Absent when none, on a tombstone, and in a room's chat. `caption_id`: Since 1.2.0. Beside `caption_ts`: the id (Message.id) of the caption's own row, what `message edit -id` and `message retract -id` take to change or remove the caption. `caption_ts`: Since 1.1.5. On a media row that has a caption attached (XEP-0367 \<attach-to/\> with the XEP-0428 whole-body fallback for urn:xmpp:sfs:0, anotherim-desktop's and tacky's caption form): the stamp of the caption's own row, which is hidden from history, the chat list and unread counts and whose current text is this row's `content.caption` (and `body`). `message edit` or `message retract` of that row (`caption_id`), or `message set_caption` of this row, changes or removes the caption; reactions to the caption's id are folded into this row's. Absent when no caption is attached. `content`: Absent on a retracted row, which is a tombstone with no payload. `encryption`: How the row is protected: `omemo` (OMEMO, either version: `omemo_profiles` says which), `otr` (since 1.1.0: a row of an OTR v3 secret chat, ChatEntry kind `secret`, kept on this device only: never archived, synced, backed up, searched or previewed in a notification), `mtproto` (since 1.1.3: a row of an MTProto secret chat, ChatEntry kind `mtproto`, kept the same way; its origin_id is the MTProto random_id), empty for cleartext, or `unreadable:<namespace>` for a message encrypted with a method tacky cannot read (XEP-0380; e.g. `unreadable:urn:xmpp:openpgp:0`), whose body is then tacky's notice naming the method, not the sender's fallback text. Since 1.2.0 also `matrix`: a Megolm row of a Matrix chat (sender_fp the sending device's Ed25519 key). `error`: What tacky said about a failed send, in words: the upload's reason ("file exceeds server limit (N \> M)", an HTTP status), the server's error text, the encryption's; on a failed row only, absent when nothing said. Kept on the row since 1.1 (before, never set). `expires_at`: When the row's time ends and it is deleted. Since 1.1.3, on a row of an MTProto secret chat (encryption `mtproto`) whose self-destruct timer (`ttl`) runs: it starts when the message is read (ours by the peer, the peer's when we display it); at its end the row is retracted (`message <Retracted>`), what it said kept as its history (`has_history`, `message revisions`), and the peer's app deletes its copy. Since 1.1.9, on a row sent or received under a XEP-0466 timer (module `ephemeral`): ours from when it was sent, a received one from when it was displayed (absent until then; the row comes again as `<Edited>` when its countdown starts). At its end, while the installation setting `preserve_history` is on (the default), the row is retracted (`message <Retracted>`), what it said kept as its history (`has_history`, `message revisions`), and it keeps `ttl` and this field, by which a host words it as disappeared rather than retracted; while the setting is off it is deleted (`message <Expired>`). Under a timer another party set below 60 seconds our own rows' end is 60 seconds after the send (`ttl` the timer they went with). Absent otherwise. `fail_reason`: On a `failed` row, why: `encrypt` (it could not be encrypted), `delivery` (the server or the peer's side bounced it, or it predates the archive's floor), `blocked` (we block the addressee), since 1.0.0-beta8 `upload` (its upload failed, or a restart cut it off; `retry_upload` runs it again and clears it), since 1.0.0-rc5 `too-large` (over the stanza size the server takes in one element, XEP-0478's max-bytes or 256 KiB; nothing was written and no retry sends it: shorten it and send again), since 1.1.0 `otr` (a secret chat's message its session could not carry: not encrypted, or secret chats turned off) and `otr_fingerprint_changed` (the secret chat's peer fingerprint changed and the user has not seen it yet, otr \<State\> `fingerprint_changed`), since 1.1.3 `mtproto` (an MTProto secret chat's message that could not go: the chat not ready, or the gateway refused it; a retry sends the same message again), since 1.2.0 `payment-required` (a service refused it until paid, XEP-0518: a payment \<InvoiceRequired\> came with it and `payment pay` sends it again), since 1.2.0 a stream error's condition (`invalid-from`, `policy-violation`, ...: the server ended the stream over it, so it is not sent again; sm \<Refused\>), and a direct transfer's own reasons (`cancelled`, `expired`, ...: `declined` when the contact declined our direct file, which `retry_upload` offers to them again since 1.2.14, never uploads); '' otherwise. `fault`: Since 1.2.14. `read` on a row tacky could not read in full: a bug in tacky, logged, the row kept as stored, so the version that fixes it reads it in full. `filed` on the row an archived message (a catch-up's) left in its place when tacky could not file it: a bug in tacky, logged, the archive's copy kept in the row; it has no text of its own. Either gives only plain fields (its ids, chat, sender, stamps, state, `is_outgoing`, `edited`, `retracted`); nothing derived from them (the reply's quote, reactions, the thread's root, `styled`, mentions). Its `content` is `text`: the body as stored when the row is a plain text message, else tacky's English line "This message could not be displayed." (never a file's URL, which may hold its key); a tombstone stays one, with no content. Draw it in its place in the chat, marked as not shown in full; a host that words its own UI keys on this field and draws its own words for the English line, which is only the fallback for a host that knows no `fault`. A storage error (a locked, full or failing file) is never a fault: the call that met it fails, and a catch-up page that met it is read again at the next connect. Absent otherwise. `forward_author`: A XEP-0297 forward, as `messagestore` flattens its header: who wrote the original (the name the sender gave, else its JID; since 1.1.5 a name alone, from a XEP-0172 \<nick/\> on an inner message with no from: a gateway network's hidden author or a channel's signature), and when -- in seconds, unlike every other stamp here. `forward_chat`: On a forward of ours, the chat the original is kept in on this device, for a view to go back to it; absent on a forward received. `forward_from`: The original author's bare JID on its own; '' when the forward named only a name. `forward_timestamp`: On a forward of ours, the original's stamp in `forward_chat`. `from_jid`: The sender as stored: bare in a 1:1, `room/nick` in a group chat. `has_history`: Since 1.0.0-rc1. True on an edited or retracted row whose earlier forms were kept: `message revisions` lists them. Since 1.1.3 they are kept while the installation setting `preserve_history` is on (the default), so it is true on an edited or retracted row patched while it was on; absent otherwise, and on every row once the setting is turned off, which deletes what was kept. `id`: Since 1.2.0. The row's own id, what every method naming a message takes as `-id`: opaque (do not parse it), unique within the account's store, never changed while the row lives, though `timestamp` may move. A store from before it gives every row one at its first open. Absent on a row of `schedule list`, which is no row of the chat yet. `link_metadata`: Since 1.1.6 (XEP-0511 Link Metadata): previews of the links in the body as the sender attached them, at most 4, in the order sent; on our own row the one we attached. Absent when none, on a tombstone and while the setting `link_previews` is `never`. Kept as the message first came: a correction leaves them. Not to be confused with `links`. `me`: Since 1.0.0-beta2. XEP-0245: true when the shown text (a text row's body, a media row's caption) begins with `/me ` -- the space included, so `/me` alone or `/me` and a newline is plain text -- in a 1:1 chat, a room PM or a groupchat; a correction is judged by its new body. The row is a third-person action: the host draws the sender's name (the nick in a room) in the place of `/me`, then the text after `/me `, which is what `styled` is parsed from on such a row; the body keeps the command as sent. Absent otherwise. `message send` sends a body beginning `/me ` as it is. `me_text`: Since 1.0.0-beta2. On a chat list entry's `last_message` that is a `me` row only: the line a preview shows, `* <name> <rest>`, the name the author module gives the sender (as notify \<Notify\>'s body reads); since 1.2.17 a 1:1 peer it names by the bare JID (no roster name, no nick) by the JID's local part, our own row as before. `mentions`: XEP-0372 and (since 1.0.5) XEP-0513 mentions, their offsets indexing the body as stored (a reply's quote already gone), ordered by where they start, at most 64 (a message with more than 64 explicit mentions has none of them read); absent when there are none. `mentions_me`: Since 1.0.5. Whether the row names this user, as tacky decided when it arrived: a room message mentioning us by reference, explicit mention (our occupant id where the room vouches, our JID, the room or a role we hold when a moderator, admin or owner sends it; never one marked noping) or our nick in the text, or a relayed invite there. 0 on our own rows, on 1:1 rows, on tombstones and on an unreadable run. What unread_mentions counts. `moderated_by`: Since 1.2.6. On a room message a moderator retracted (XEP-0425), the moderator as the room named them (usually room@service/nick), as \<Retracted\> -moderated_by told; kept on the tombstone, so it is there after a reload and for a moderation that came through the archive (MAM catch-up or history). Absent on every other row, a sender's own retraction included, when the room named no moderator, and on a tombstone stored before 1.2.6. `newtimestamp`: Set when the server echoed a pending send under a new stamp. Deprecated since 1.2.0, still sent in 1.3, to be removed in 1.4: the row's `id` does not change. `occupant_id`: XEP-0421 occupant id, the stable key a nick change does not move. `omemo_left_out`: Since 1.1.19. A room message of ours encrypted with OMEMO: the bare JIDs of the members it was not encrypted to, since none of their devices could be (OmemoUnreachableMember says why, as \<MembersUnreachable\> -sent 1 told), while every other member got it. Recorded when its stanza is built and again when a retry builds it anew (then `message <Status>` carries it). Absent when it left out no one, for every other row, and for a row stored before 1.1.19. `omemo_profiles`: Since 1.0.0-beta2. The OMEMO versions of an `omemo` row, best first: `v2` (OMEMO 2) or `legacy` (OMEMO 0.3). A message received has the one that decrypted it; one of ours the ones it went out in -- one, or both when the chat's devices are mixed (the double envelope) -- recorded when its stanza is built and again when a retry or a finished upload builds it anew (then `message <Status>` carries it), and a correction's on the message it corrected. Empty or absent when unknown: a row stored before it was recorded, one still waiting for keys, a placeholder for a message that did not open, or a row of no OMEMO. `reply_body`: The XEP-0461 target, as tacky resolved it from its own row: one line of the quoted body and who wrote it (`""` for a reply to ourselves). `reply_id`: What `message goto_reply` needs to find the target again. `reply_kind`: Set when the XEP-0461 target is a file, which `reply_body` then never quotes by its URL: `sticker`, since 1.1.5 `album` (two attachments or more that are all pictures or clips), or the first attachment's `voice`, `video_note`, `image`, `video`, `audio` or `file`; `reply_body` is its caption, else a `file`'s or an `audio`'s name, else absent. Absent for a target of words, a retracted one, or one not stored here. Documented since 1.1.0-rc3. `reply_to_id`: Since 1.2.0. The id (Message.id) of the message this one answers (XEP-0461), when it is stored here; with `reply_to_ts`, its stamp. `reply_to_ts`: The stamp of the message this one answers (XEP-0461); `reply_to_id` is its id. `responses`: Since 1.1.7 (XEP-0439 Quick Responses): the replies the message suggests, in the order sent. XEP-0439 has a client offer them for the chat's most recent received message with text only, which is the host's to pick; choosing one sends its value with `message send`. The fallback lines naming them are not in the body. Replaced by the sender's corrections as `actions` are. Absent when none, on a tombstone, and in a room's chat. `retract_reason`: Since 1.2.6. The reason a room's moderator gave for retracting the message (XEP-0425), as \<Retracted\> -reason told, kept beside `moderated_by`. Absent when none was given, on every row that is no moderated tombstone, and on one stored before 1.2.6. `schedule_id`: Since 1.1.4, on a row of `schedule list` only: the scheduler's id for it, "" while it has not been taken. `scheduled_at`: Since 1.1.4, on a row of `schedule list` only: when the scheduler is to send it, in microseconds since the epoch. `sender_fp`: On an `omemo` row received (or one our other device sent), the fingerprint of the sending device's identity key, lowercase hex, as trust_list's `fingerprint` names it; empty on our own sends from this device, on a placeholder and on a row of no OMEMO. On an `otr` row (since 1.1.0) the peer's OTR fingerprint, 40 upper-case hex: the one it came from, or on our own the one it was encrypted to; `untrusted_sender` does not read it. On a `matrix` row the sending device's Ed25519 key, or since 1.3.0 `backup` on a row opened with a session restored from the account's key backup, which names no device (anyone holding the backup's public key can write one; such a row is served `untrusted_sender`). Documented since 1.0.0-beta4 (it was always sent). Join it with trust_list for the device's id and trust; `untrusted_sender` is that join made for the host. `server_id`: The XEP-0359 ids as stored: what a reply, or a thread (THREADS.md §2), names a row by. `server_status`: Not in the typed table, so a string: `sent`, `delivered`, ... On a row of `schedule list` (since 1.1.4): `uploading` (its files going up), `pending` (on its way to the scheduler), `scheduled`, or `failed` with its `error`. `silent`: Since 1.1.4. 1 on a message sent or received quietly (urn:tacky:silent:0, or XEP-0334's proposed \<no-notify/\>; docs/protocol/silent-0.md): draw a small bell-off mark by its time; its alert was quiet. Absent when it was not. `spans`: Since 1.1.5. urn:tacky:spans:0 (docs/protocol/spans-0.md): hidden links and spoilers over the shown text, offsets in code points of `body` as stored (the fallback ` (url)` after a link already gone from it); absent when there are none. `sticker`: Since 1.0.6. The row is a XEP-0449 sticker: a \<sticker xmlns='urn:xmpp:stickers:0'/\> came (or went, stickers send) beside the XEP-0447 share that is its attachment. Draw the attachment inline as the sticker, not as a file to download; the body (content caption) is its text, an emoji most often, for a reader without the image. 0 on every other row and on a tombstone. `sticker_pack`: Since 1.0.6. On a sticker row only: the pack id its \<sticker/\> named (an item of the sender's urn:xmpp:stickers:0 node, xmpp:\<sender\>?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=\<id\> to import it), '' when it named none. Absent on every other row. `sticker_pack_uri`: Since 1.0.8. On a sticker row only: the import URI of the sticker's pack, what stickers fetch_pack and import_pack take: xmpp:\<JID\>?pubsub;action=retrieve;node=\<NODE\>;item=\<ID\>, from the \<sticker/\>'s pack, its jid (else the sender's bare JID: the contact's in a 1:1, in a room the real JID the room shows for the sender, else none) and its node (else urn:xmpp:stickers:0), the id percent-encoded (+ as %2B). Our own sticker's names our own node. '' when the sticker named no pack or there is no JID to ask (a room that hides real JIDs, and the sender gave none). Absent on every other row. `styled`: XEP-0393 message styling, parsed once by tacky (`styling.tcl`): present only when the shown text has a directive character and the sender did not send the `<unstyled/>` hint. `thread`: XEP-0201: the thread this row is in, `""` (or absent) on the chat's timeline, and the thread that one branched from. A row whose thread has no root here (`thread_root_ts` absent) is on the timeline as well. `thread_root_id`: Since 1.2.0. Beside `thread_root_ts`: the id (Message.id) of the message the thread was opened from. `thread_root_ts`: Since 1.0.0-beta7. On a row in a thread: the stamp of the message the thread was opened from, the one of this chat whose stanza-id, origin-id or own id the thread id is. Absent when the chat holds no such message -- a thread another client started under an id of its own, as Cheogram does for every reply it sends in a room -- and such a row is then on the chat's timeline too (`message history -thread ""` pages it there, and `message <Tail>` names its scope `""`), since there is no row on the timeline to open its thread from. `timestamp`: Microseconds: when it was said, and the chat's order. Not the row's identity (`id` is): the stamp may move while the row lives (a confirmed send of ours takes the server's, the store bumps a row a microsecond off a stamp taken). Until 1.2.0-rc4 also the row's key, as the deprecated `-timestamp` of the methods still is. `transferred_from`: Since 1.3.0. On a row another device of the account handed over (historytransfer, docs/protocol/history-transfer-0.md), that device's OMEMO device id. This device did not decrypt it: its `sender_fp` is empty and it never says `untrusted_sender`, so show it as handed over, not with the per-message trust mark of a row read here. Absent on every other row (and on a row a backup restored). `ttl`: Since 1.1.3, on a row of an MTProto secret chat: the message's self-destruct timer in seconds, absent when it has none; `expires_at` says when it ends once it runs. Since 1.1.9 also on a row sent or received under a XEP-0466 timer (module `ephemeral`): the timer in seconds it came or went with. `unreadable`: Since 1.0.0-beta2. OMEMO messages this device cannot read. `not_for_us` (the sender's device did not encrypt for this one: sent before this device was added, or by a client that does not trust it yet) or `crypto` (keyed for this device but it would not decrypt; tacky repairs the session on its own) on a placeholder row, and since 1.0.0-alpha12 `unknown_sender` (a group chat's or a room private message's whose sender the room did not name, so there was no session to read it with): one such message that arrived live, while online, shown as itself, its body tacky's notice. `run` on the chat's run row for one day (content type `unreadable`): every other such message of that day -- what a catch-up, a backfilled page, a room's history or the offline queue brought, and a live one that follows a placeholder or the run from the same sender -- counted there rather than stored. Neither kind is ever a chat list entry's `last_message`, counted as unread or notified; absent on every other row. Since 1.2.0 also `matrix_key`: a Matrix placeholder waiting for its room key, decrypted in place (\<Edited\>) when the key comes; its body says why when the key was withheld. Since 1.2.0 also `sealed`: an OMEMO message a catch-up's first page (the archive's newest) could not open out of order, kept as it came and decrypted in place (\<Edited\>) when the catch-up's walk reaches it in order, or settled as one of the reasons above when a complete walk ends without opening it; a run that ends short (a drop, an archive error) leaves it sealed until a later complete one. `untrusted_sender`: Since 1.0.0-beta4. True on an `omemo` row whose sending device (the one holding `sender_fp` as its key) is one the user does not trust now: `untrusted`, `compromised` (a message under the key pinned before the change; one under the key it now claims is never read), or `undecided` while blind trust does not decide for its JID (off, or a device of that JID verified) -- a device a send would not be encrypted to. Such messages are decrypted and stored like any other (as Conversations does); draw them marked, e.g. "not trusted" by the sender. Read when the row is served, so a trust decision made since counts: after omemo \<TrustList\> or \<TrustChanged\> a host reloading its rows gets the current value. On a `matrix` row: true when its sending device is blocked, or unverified on a user whose master key is verified, and since 1.3.0 on one with sender_fp `backup` (opened with a session restored from the key backup: its sender is vouched for by nothing; Element's "authenticity cannot be guaranteed"). Absent otherwise, and on a row whose key no device holds any more (forgotten, or replaced by accept_identity). The sender is looked up by its prepared bare JID (since 1.2.0), so a message from the contact's JID in another spelling meets the contact's own rows and is flagged like theirs, never read as an unknown device's.

`QuickAction`: One XEP-0439 action a message offers (Message.actions, since 1.1.7): a button that answers the sender, such as a bot's inline keyboard over a gateway; pressed with `message select_action`. `id`: The action's id as the sender gave it, what select_action names. `label`: What the button shows: the sender's label, cleaned of control characters and cut to 64 characters, else the id.

`MessageContent`: What a row carries besides the text: a call record, a room invite, a group-call invite, search matches, attachments. Switch on `type` and tolerate kinds you do not know. `accuracy`: `location` only (XEP-0080, since 1.0.0-beta8): horizontal accuracy in metres, absent when not known. `active`: `call_invite`: whether we are in that call right now. `actor`: `service` only (since 1.1.5): who did it, as its sender named it; '' when it did not say. `address`: `location` only (since 1.1.5): the place's address, its XEP-0080 street, locality, postal code and country joined, else its text; '' for none. `attachments`: `media` only. `attrs`: `service` only (since 1.1.5): the kind's own attributes as sent: `period` (seconds, `ttl`), `emoji` (`theme`), `text` (`custom`, `gift`). `body`: `text`, which since 1.0.0-rc5 may be '' (a message sent with an empty \<body/\>, or edited to one, is kept: hosts render it as an empty message); since 1.0.0-beta8 `location` (its geo: URI); on `unreadable` an English line saying how many messages cannot be read; since 1.0.0-beta4 on `omemo_session` an English line saying which device the OMEMO 0.3 session is with; and on `invite` and `call_invite` the text that reads as the invitation for anything not drawing it (for `call_invite` the sender's body, or one tacky wrote for a bodyless invite; for `invite` since 1.2.6 always tacky's own words, "\<inviter\> invites you to the room \<room\>" or "Invitation to the room \<room\>", never the body it came with: a server writes the room's password into the body of an invite it relays, and the password stays out of the body, previews and notifications). Since 1.1.5 also `contact` and `poll` (the fallback text a client without them shows) and `service` (an English line tacky words from kind and attrs, else the sender's body). `caption`: `media` only. `count`: Since 1.0.0-beta2. `unreadable` only: how many OMEMO messages of the day this device could not read, `not_for_us` plus `crypto` plus `unknown_sender`. `crypto`: Since 1.0.0-beta2. `unreadable` only: how many of `count` were keyed for this device and would not decrypt. `device`: Since 1.0.0-beta4. `omemo_session` only: the device id. `direction`: `call`: `in` or `out`. Since 1.0.0-beta4 `omemo_session`: always `in` since 1.1.1 (told at the device's first message to us in the session), kept for compatibility; before 1.1.1 also `out` when this device started the session from the device's OMEMO 0.3 bundle for a message to the chat, told at that send. `duration_ms`: `call` only: milliseconds connected, 0 unless `state` is `ended`. `first_ts`: Since 1.0.0-beta2. `unreadable` only: the stamp of the oldest message counted; the newest is `last_ts`, which is also the row's own timestamp (the run moves there as newer ones join it, told as `message <Removed>` and `<New>`). `heading`: `location` only (since 1.1.5): a live location's heading in degrees from north, 0..359, absent when not told. `id`: `call_invite`: the XEP-0482 invite id the answers to it name. `inviter`: `invite` and `call_invite`: who invites, as a bare JID; `""` when unknown (a relayed invite that does not say, a room occupant whose real JID the room hides; since 1.2.0 also a relayed invite naming its inviter by occupant JID, which before read as the room's own bare JID). For a relayed (XEP-0045) invite it is only the room's word. `jid`: Since 1.3.0 `muc_membership`: the person's real bare JID where the room says it, '' where it does not. `contact` only (since 1.1.5): the shared contact's bare JID, '' when the card names only phones. Since 1.0.0-beta4 `omemo_session`: the bare JID the device belongs to (the peer, or in a room the member). `kind`: Since 1.3.0 `muc_membership`: `joined`, `left`, `removed`, `banned` or `renamed`. `service` only (since 1.1.5, urn:tacky:service:0, docs/protocol/service-0.md): what happened: `pin` (the row's reply_to_ts is the pinned message), `ttl`, `screenshot`, `joined`, `theme`, `gift`, `photo-suggested`, `custom`, or another a newer gateway sends, which a host shows as `body`. `last_ts`: Since 1.0.0-beta2. `unreadable` only: the stamp of the newest message counted. `lat`: `location` only (XEP-0080, since 1.0.0-beta8): latitude in decimal degrees, WGS84. `live`: `call_invite`: whether anyone is in the call, as its room last said (a hosted call's room is gone once empty). Only the chat's newest call invite is asked about, older ones read `false`; absent while the room has not answered, and the row comes again as `message <Edited>` once it has. `live_stopped`: `location` only (since 1.1.5): a live location that its sender stopped; absent while it runs, on a still one, and on one that ran out without a stop: past `live_until` a host shows it ended (docs/protocol/live-location-0.md §4). `live_until`: `location` only (since 1.1.5): on a live location (urn:tacky:live-location:0, docs/protocol/live-location-0.md), when it ends; its moves arrive as `message <Edited>` of the row, whose `edited_ts` says when it was last updated, without adding to its history. Absent on a still one. `lon`: `location` only (XEP-0080, since 1.0.0-beta8): longitude in decimal degrees, WGS84. `matches`: Only on a search hit. `name`: `contact` only: the name the sender gave the contact, '' for none. Since 1.1.5 `location` too: the place's name (XEP-0080 \<description/\>, a venue's title), '' for none. `new_nick`: Since 1.3.0. `muc_membership` of kind `renamed` only: the new nick. `nick`: Since 1.3.0. `muc_membership` only: the person's nick in the room (the old one for `renamed`), '' when the room named only a JID. `not_for_us`: Since 1.0.0-beta2. `unreadable` only: how many of `count` were not encrypted for this device. `own`: `ephemeral_timer` only (since 1.1.9): true when the timer was changed by us, from this device or another of ours. `poll`: `poll` only (since 1.1.5; since 1.2.0 the Fluux protocol, urn:fluux:poll:0): the poll as it stands, its reactions tallied and the creator's results folded in; on a \<poll-closed/\> message (`closes`) the closed poll it reports. `profile`: Since 1.0.0-beta4. `omemo_session` only: the OMEMO version of the session, `legacy` (OMEMO 0.3, the only one told today). `reason`: `call`: the backend's reason text, often empty. `invite`: the inviter's reason, often empty. `room`: `invite`: the room invited to (a bare JID; its chat is `room?join`). `call_invite`: the call's room, what `groupcall` methods take as `jid`; `""` (since 1.3.0) for an invite to a direct Jingle session, which carries `sid` instead. `sid`: `call`: the Jingle sid. `call_invite` (since 1.3.0): set only on an invite to a direct Jingle session (XEP-0482 \<jingle sid/\>, no room), the sid of the 1:1 call it rings as (calls \<Incoming\>), what `calls accept` and `calls reject` take. `state`: `call`: how it ended. `invite`: `pending`, `joined` (the room is bookmarked with autojoin, through this invite or not) or `declined`. `call_invite`: `pending`, `joined` (we went into the call, here or by this invite; since 1.2.1 our own invite only while this device is in the call: another device's reads `elsewhere`, one sent while not in it `pending`), `declined` (we turned it down, here or on another device of ours), `missed` (the inviter took it back before anyone answered), `elsewhere` (another device of ours answered it) or `ended` (the call was over when we tried to join). A change arrives as `message <Edited>` with the whole row. `tel`: `contact` only (since 1.1.5): the card's phone numbers as given, at most 8, possibly none. `text`: `location` only (XEP-0080, since 1.0.0-beta8): a description of the place, '' for none. `type`: `text`; `media`; `call` for a one-to-one call that ended (see {@link messageCall}); `invite` for an invitation to a group chat (XEP-0045 mediated or XEP-0249 direct; `room`, `inviter`, `reason`, `state`, `body`), answered with `muc accept_invite` / `muc decline_invite`; `call_invite` for an invitation to a group call (XEP-0482 with XEP-0272 Muji; `room`, `id`, `inviter`, `video`, `state`, `active`, `live`, `body`), answered with `groupcall join` / `groupcall decline`. A `call_invite` is never a `call`: `call` stays the record of a finished one-to-one call. Since 1.0.0-beta8, `location` for a shared place (XEP-0080 in the message, or a body that is only a geo: URI; lat, lon, accuracy, text, and the geo: URI as `body`), sent by `send_location`. Since 1.1.5: `poll` (urn:tacky:poll:0 until 1.2.0, ProcessOne's urn:fluux:poll:0 since, a poll or a poll's close; poll, body), `contact` (urn:tacky:contact:0; jid, name, tel, body) and `service` (urn:tacky:service:0, a gateway's service message such as a pin; kind, actor, attrs, body: never unread or notified, kept in history); and `location` gains name, address, uri and the live fields. Since 1.0.0-beta2, `unreadable` for a chat's run row of one day (Message.unreadable `run`; `count`, `not_for_us`, `crypto`, `unknown_sender`, `first_ts`, `last_ts`, and a `body` in English for a host that draws no notice of its own). Since 1.0.0-beta4, `omemo_session`, a notice tacky writes into the chat (Message `from_jid` empty, never unread, notified, the chat's preview or backed up; `jid`, `device`, `profile`, `direction`, `body`): a device of the chat's recipients wrote a message to us in an OMEMO 0.3 session started where there was none (by its key exchange, or by our send from its 0.3 bundle), while the chat's mode is `auto` -- a device writing OMEMO 0.3 where OMEMO 2 was possible (one that could speak OMEMO 2 now writing 0.3, or a new 0.3-only device), worth showing so a downgrade is noticed. Once per session start, not per message, and since 1.1.1 once per chat and sender per connection: only a sender's first such device to write a message in the chat after a connect is told, at its first message in the session (which may come on a later connection than the one the session started on) (before 1.1.1 every device a send reached in 0.3 was told at the send, direction `out`); never for a key transport or a call's seal, and a room's private message is told in its room/nick chat; never under the modes `legacy` and `modern`, for an OMEMO 2 session, or for our own devices. Since 1.1.3, in an MTProto secret chat: `mtproto_ttl` (`seconds`, the self-destruct timer set, 0 for off, as a string; `by`, who set it: `me` or `peer`) and `mtproto_screenshot` (`by`: the peer's app took a screenshot of the chat), notices tacky writes into the chat. Since 1.1.9, `ephemeral_timer` (module `ephemeral`): a chat's XEP-0466 timer set or turned off, a notice tacky writes into the chat at the stamp of the message that changed it (`seconds`, as a string, "0" for off; `by`, as `ephemeral <TimerChanged>` names who; `own` true when we did; and an English `body`). Since 1.3.0, `muc_membership` (module `muc`): in a members-only room that is no gateway's (urn:tacky:room:1: a broadcast channel, a Telegram group, whose network tells these itself), a change in who belongs, a notice tacky writes into the room's chat as the room tells it, live or through MUC/Sub (`kind`: `joined`, given an affiliation; `left`, the affiliation taken away (status 321, or the room's notice naming none); `removed`, kicked (307); `banned` (301, or outcast); `renamed` (303, `new_nick`); `nick`, `jid`, and an English `body` such as "Anna joined"). Never for the presences of a join or a rejoin, for anyone merely coming or going, or for ourselves; a change told twice (a presence and the room's notice, a MUC/Sub event again after a reconnect) is filed once, across restarts. Never unread, notified, the chat's preview or backed up. A host shows an unknown type as its fallback body. `unknown_sender`: Since 1.0.0-alpha12. `unreadable` only: how many of `count` came from senders the room did not name (a group chat's or a room private message's, read with no session since the room did not say who wrote it). A run stored by an older tacky reads 0. `uri`: `location` only (since 1.1.5): a page about the place (XEP-0080 \<uri/\>, http or https only), '' for none. `video`: `call`; and `call_invite`: whether the inviter started it as a video call.

`Attachment`: One file a message carries. `date`: The file's date as its share states it (XEP-0446 or XEP-0234 \<date/\>), unix seconds; 0 when unknown. An outgoing file's is its modification time. `desc`: The file's description as its share states it (XEP-0446 \<desc/\>), '' for none. `duration`: A note's length, in milliseconds. `encrypted`: Whether the file is on disk as ciphertext: by default every OMEMO (XEP-0454 aesgcm://, since 1.2.5 XEP-0448 aescbc://) download and direct JET file is kept so, under its own key, and decrypted in memory only when `file read` (or export, plain_copy) asks for it; `localpath` is then ''. With the installation setting `keep_attachments_decrypted` at 1 they are decrypted once when they land and are plaintext with their path, and turning it on or off decrypts or seals the files already on disk. A plain download is plaintext with its path either way. `hash`: What `message media` adds to a row's attachments (MEDIA.md §4, `file describe`): the file's hash, where the backend has a plaintext copy on disk, whether it holds the file as ciphertext instead, and whether it is on disk at all. Thumbnails are the host's own, decoded from the bytes `file read` hands it. `height`: The original's height in pixels (XEP-0446 \<height/\>), 0 when unknown. `kind`: `voice` or `video_note` for a recorded note, since 1.1.3 `animation` for a GIF of an MTProto secret chat (the network's animated document, drawn looping and silent), since 1.1.15 also for a video or GIF share whose XEP-0446 \<file/\> carries urn:tacky:animation:0 (a Telegram GIF through a gateway), '' for any other file. `name_unauthenticated`: Since 1.1.0-rc1. On a direct file received under JET: its name came in the session-initiate's \<file/\>, which crosses the server in clear and nothing authenticates, while the row is shown as encrypted. `mime` is then the name's own mapping, never the offered type. A host shows the name as the sender's unconfirmed word and previews or opens the file by its bytes, not by its name. `p2p`: JINGLE-FT.md §3.9: the file went, or is going, straight to the contact's device. `p2p_from`: Since 1.1.0-beta1. The full JID that offered a direct file, as its announcement's XEP-0447 \<jinglepub/\> source names it (on the sender's own row, ours). `p2p_sid`: The Jingle session behind a direct file, and how it ended: `received`, `declined`, `cancelled`, `failed`, `expired`, or '' in flight or for a file elsewhere. `p2p_to`: On the sender's row: the full JID the file went to. `sfs_id`: The XEP-0447 \<file-sharing/\> id: what a later \<sources/\> for the file names ('' for a share that had none). `thumb`: A `data:` URI for the XEP-0264 thumbnail the message carried, or `''`: a XEP-0231 `cid:` one resolved, or (since 1.1.5) an inline `data:image/png|jpeg|webp;base64` one of at most 16 KiB, as anotherim-desktop sends. `thumb_width`: The thumbnail's size, as XEP-0264 defines those attributes. `unreadable`: Since 1.2.5. A XEP-0448 share whose encrypted source Tacky cannot open: `cipher` (a cipher this build does not read) or `source` (its key, iv or source is not of a usable shape, or no https source is named). `url` is then '': the share's OOB or body url, the ciphertext's, is never offered in its place. Draw it from name, size and mime as a file that cannot be downloaded. Absent otherwise; a \<sources/\> attached later that can be opened fills `url` and drops it. `url`: Where the file can be had. Since 1.2.5 a XEP-0448 aes-256-cbc-pkcs7 share (Kaidan's) is an `aescbc://` url of Tacky's own, the https source with hex(iv) \|\| hex(key) in its fragment as `aesgcm://` has them: the key is in the url, so a host treats it as it treats an `aesgcm://` one (never logs the fragment, never sends it in clear) and has `file download` fetch and open it. '' on a share announced before its source (XEP-0447 with no \<sources/\>: anotherim-desktop's album announcement, our own while it uploads): draw it as a waiting tile from name, size, mime and thumb; the url arrives later as `message <Edited>` of the row (a \<sources/\> attached to it), and autofetch then fetches it as any other. `verified`: Whether the file's bytes on disk were checked: true when a hash its sender gave, in a function Tacky computes, matched them (a share's XEP-0300 hash for an HTTP or SFS download, a direct offer's or \<checksum/\>'s for a Jingle file), when an OMEMO (aesgcm) or JET file's GCM tag held, or for our own file; false when the file is not on disk, or was kept with nothing to check it by (an HTTP or SFS share with no hash, or only hashes in functions Tacky lacks; a direct file whose sender gave no hash in a function Tacky computes). A file that fails a check is never kept. On the attachments `message media` returns (the `file describe` fact), and on a direct file's row once it is received; absent elsewhere. `width`: The original's width in pixels as its share states it (XEP-0446 \<width/\>), 0 when unknown -- not the thumbnail's.

`TextRange`: A matched range in a body.

`Poll`: A poll in a chat (module `polls`; since 1.2.0 the Fluux protocol, urn:fluux:poll:0, docs/protocol/poll-fluux-0.md, which replaced urn:tacky:poll:0 of 1.1.5): MessageContent.poll of a row of type `poll`. The votes are the reactors' XEP-0444 reactions on the poll, each option counted for its emoji (one, the last in option order, per voter on a single-answer poll). A \<poll-closed/\> message is a row of type `poll` too, with `closes` set and the creator's tallies as its options. `allow_multiple`: Since 1.2.0. Whether a vote may choose more than one option (allow-multiple). `closed`: Whether its creator closed it (a \<poll-closed/\> that passed the checks, or the creator's answer saying so); a closed poll takes no votes. `closes`: Since 1.2.0. On a \<poll-closed/\> message only: the id of the poll it closes (the poll's message id as its sender gave it). `deadline`: Since 1.2.0. When voting ends, as its creator said; `polls vote` refuses a vote past it. Absent when none. `description`: Since 1.2.0. The creator's longer words on the poll, absent when none. `hide_results`: Since 1.2.0. Whether the creator asked for the counts to stay hidden from a reader until it has voted (`my_choices` not empty); the host hides them, tacky does not. `id`: The id reactions name the poll by: its room's stanza-id in a room, its message's own id in a 1:1 chat; what `polls vote`, `polls close` and `polls results` take. "" on a \<poll-closed/\> message, and in a room until the poll's reflection. `my_choices`: Our own current choices (option indexes), from our reactions; empty when we have not voted. `options`: Since 1.2.0 objects (strings before): the options in order, each with its emoji, label and count; a vote names them by index from 0. `question`: The poll's title. `results`: Whether the counts are the creator's word (its \<poll-closed/\> tallies, or its \<poll-results/\> answer while no reaction came after it) rather than tacky's tally of the reactions. `total`: How many voted: the voters tallied (each once), or with the creator's counts their sum on a single-answer poll. `verified`: Since 1.2.0. On a \<poll-closed/\> message only: whether it was checked against its poll (the same author, title and emojis, poll-fluux-0.md §5.6). False while the poll is not stored (shown on trust); one that fails the check is no poll but the text of its body. `votes`: Each voter's current choices (option indexes) from its reactions, keyed by its occupant id in a room and bare JID in a 1:1 chat.

`PollOption`: Since 1.2.0. One option of a Poll. `count`: How many chose it: the creator's count where Poll.results, else the reactions'. `emoji`: The emoji a vote for it reacts with (1️⃣ to 9️⃣ by default). `label`: The option's words. `voters`: Who chose it, as the chat names them (a nick in a room, a bare JID in a 1:1), or as the creator's tally listed them.

`LinkMetadata`: A preview of one link in a message body, as XEP-0511 Link Metadata carries it (reserved at 0.9.9-alpha6, carried since 1.1.6): Message.link_metadata and the answer of `linkmeta preview`. Whether previews are sent or shown is the setting `link_previews`. A received one is what its sender attached, nothing fetched: its url is a link in the body, its texts cut (title 300, description 1000, site 100 characters) and cleared of control and bidi-override characters, its image only a `data:` URI of a PNG, JPEG, GIF or WebP its bytes confirm, 64 KiB at most decoded; one with nothing but its url is not kept. `description`: The page's summary (og:description), '' when it has none. `image`: The preview image: a `data:` URI (`data:image/...;base64,...`) of the thumbnail the sender attached, or '' for none. Tacky never fetches a URL the sender named. One of ours is the page's og:image when it is at most 32 KiB (Tacky draws no thumbnails), else ''. `site`: The site's name (og:site_name), '' when it has none. `title`: The page's title (og:title), '' when it has none. `url`: The link as it appears in the body.

`Mention`: A mention in a message's body: who is named, and where. A XEP-0372 reference gives begin, end and uri; since 1.0.5 a XEP-0513 explicit mention (urn:xmpp:mentions:0) is read and sent as well, and sets kind with jid, occupant_id or role. A reference and an explicit mention of the same person over the same span are one Mention. `message send` sends a person (kind `user` or unset) as a reference and, where it knows who that is, a \<mention/\> by occupant id or bare JID beside it; a group (`everyone`, `role`) as a \<mention/\> alone. `active`: Since 1.0.5. Read only: the sender marked the mention \<active/\>, alert only if the person is active now. tacky counts it as any mention (mentions_me); what active means is the host's to judge. Absent otherwise; `message send` does not send it. `begin`: Where the mention starts in the body, in code points from 0. 0 with `end` 0 when it marks no span: a group, or an explicit mention whose sender gave no offsets. `end`: Where it ends, in code points, exclusive. `jid`: Since 1.0.5 (XEP-0513): the bare JID of the person named, where it is known: a contact, or a room member in a room that shows real JIDs and does not vouch for occupant ids. On `message send` the caller's own, else worked out (see `uri`). `kind`: Since 1.0.5 (XEP-0513): `user` names one person (jid or occupant_id), `everyone` the whole room (#channel), `role` everyone holding `role`. Unset on a reference that came (or went) without an explicit mention, which means `user`. `noping`: Since 1.0.5. Read only: the sender marked the mention \<noping/\>, asking that the person not be alerted; such a mention never sets mentions_me (nor does our nick in the text beside one that names us). Absent otherwise; `message send` does not send it. `occupant_id`: Since 1.0.5 (XEP-0513, XEP-0421): the room occupant named, by the stable id a nick change does not move. It names us only in a room that vouches for occupant ids (MucRoomInfo.occupant_id). On `message send` the caller's own, else the occupant id of whoever is in the room under the uri's nick, where the room vouches for ids. `role`: Since 1.0.5 (XEP-0513): for kind `role`, the room role named: `moderator`, `participant` or `visitor` (#moderators, #participants, #visitors). Affiliation, hat, space and server groups are not read. `uri`: Who is mentioned, as an xmpp: URI: a contact's bare JID, or a room occupant's room@service/nick; for a group, the room's xmpp:room@service. On an explicit mention received it is the occupant the occupant id or JID names where that occupant is in the room, else the JID; "" when neither is known (an occupant id of someone not in the room). `message send` takes it required for a person, optional for a group. The uri is xmpp: and the JID as it is, a nick's spaces, '#', '%' and letters unencoded; since 1.2.0 a reference goes out percent-encoded as RFC 5122 says and one received is decoded (an undecodable one taken as it is; one decoding to a '?', which a JID here cannot hold, is left out).

`MentionKind`: Who a XEP-0513 explicit mention names (since 1.0.5): one person, everyone in the room, or everyone holding a room role.

`Reaction`: Who reacted with one emoji, and whether we did.

`QuickResponse`: One XEP-0439 response a message offers (Message.responses, since 1.1.7): a canned reply, such as a bot's reply keyboard over a gateway. Choosing one is an ordinary `message send` of its value; it limits nothing the user may type. `label`: What the choice shows: the sender's label, cleaned of control characters and cut to 64 characters, else the value. `value`: The text to send as the reply's body, exactly as given.

`Span`: A hidden link or a spoiler over a message's text (urn:tacky:spans:0, since 1.1.5). `begin`: Where it starts in the body, in code points from 0. `end`: Where it ends, in code points, exclusive. `href`: `link` only: the http(s), mailto, tel, geo or xmpp URI the text stands for; draw the text as a link and show this URI before opening it. `kind`: `link` (the text is a link to `href`) or `spoiler` (draw it hidden until tapped); a host draws an unknown kind as plain text.

`StyledBlock`: A block of styled text (XEP-0393).

`StyledRun`: A run of styled text (XEP-0393).

`MatrixChatEntry`: A Matrix chat's row facts (ChatEntry.matrix). `encrypted`: Whether the room has m.room.encryption. `trust`: The members' devices in one word.

`MatrixChatTrust`: A Matrix chat's trust in one word: `verified` (every device of every member verified), `unverified` (none verified), `mixed`, or `none` (not encrypted).

`MtprotoChatState`: Where an MTProto secret chat stands: `requested` (we asked; the peer's app has not accepted), `offered` (the peer's app asked: `mtproto accept` or `decline` is wanted), `ready`, `ended` (discarded by either side: no key, the history kept unless deleted) or `elsewhere` (another device of the account owns it: listed by `mtproto chats`, no row here).

`OtrState`: Where a secret chat's OTR v3 session stands: `pending` (the peer asked, `otr accept` or `decline` is wanted), `plaintext` (the chat is known, no session: nothing can be sent until `otr start`; also after a restart, as sessions live in memory only), `awaiting` (the key exchange is under way), `encrypted`, or `finished` (ended by either side: the keys are gone, `otr start` begins again).

`OtrTrust`: The trust of a secret chat's peer fingerprint, kept per fingerprint, the lock's three states: `untrusted` (unverified: a new fingerprint, or `otr verify -value 0`), `smp` (an SMP run succeeded: both knew the secret) or `manual` (the user compared the fingerprint, `otr verify -value 1`). SMP is the stronger: an SMP success writes smp, also over manual; a manual verification writes manual only over untrusted and leaves smp as it is.

Events:

    chatlist <Changed> {acc: jid}
    chatlist <Item> {acc: jid, item?: ChatEntry, jid?: jid}
    chatlist <Remove> {acc: jid, jid?: jid}

- `<Changed>`: The chat list should be read again.
- `<Item>`: One chat row changed.
- `<Remove>`: A chat row went away.

## chats

Per-chat mute policy, pinned messages and drafts, synced to our other devices (NOTIFY.md §2-§3) through private PEP nodes whose items are XEP-0477 (Pubsub Targeted Encryption) items sealed to our own devices under urn:tacky:sealed:1. Without an OMEMO identity drafts stay on this device and the mute list and pins go out in clear. Also which chats the host has on screen and how far down (show, hide, view, looking): memory-only, so the host hides its chats when the app goes to the background or the screen locks.

    chats draft {acc: jid, jid: jid, text: string}              -> string
    chats drafts {acc: jid}                                     -> {string: Draft}
    chats hide {acc: jid, jid: jid}                             -> string
    chats latest {acc: jid}                                     -> [string]
    chats looking {acc: jid, jid: jid}                          -> bool
    chats mute {acc: jid, jid: jid, mentions?: bool, until?: int|string} -> string
    chats pin_message {acc: jid, jid: jid, id?: string}         -> [PinnedMessage]
    chats pin_shared {acc: jid, id: string, jid: jid}           -> [SharedPin]
    chats pinned_messages {acc: jid, jid: jid}                  -> [PinnedMessage]
    chats shared_pins {acc: jid, jid: jid}                      -> [SharedPin]
    chats show {acc: jid, jid: jid}                             -> string
    chats unmute {acc: jid, jid: jid}                           -> string
    chats unpin_message {acc: jid, jid: jid, id?: string}       -> [PinnedMessage]
    chats unpin_shared {acc: jid, id: string, jid: jid}         -> [SharedPin]
    chats view {acc: jid, jid: jid, id?: string}                -> string

    Draft = {ts?: int, ...}
    PinnedMessage = {at: timestamp_s, id: string, timestamp: timestamp_us, message_id?: string, ...}
    SharedPin = {at: timestamp_s, by: string, id: string, message_id: string, own: bool,
                 timestamp: timestamp_us, ...}

- `draft`: Save a chat's draft and publish it sealed to our own devices whose OMEMO identity we trust (never in clear) and signed by this device's OMEMO identity; a draft from another device is applied only when its signature verifies under an own device we trust, so the server cannot plant one, and a plaintext item of an older client is ignored. Without an OMEMO identity it stays on this device. An empty text retracts it.
- `drafts`: Every chat's synced draft, as jid to {text ts}.
- `hide`: The chat is off screen: its messages alert again and a view it held while the app was inactive is dropped.
- `latest`: Chat JIDs, most recent message first.
- `looking`: Whether the user is looking at the chat: it is shown (chats show) and the app is active (conn set_active, active until the host says otherwise).
- `mute`: Mute a chat until -until (`never`, or seconds from now), synced to our other devices. A room muted this way is quiet, mentions included (notify get: muted 1, mentions 0; ChatEntry.notify `none`), unless -mentions 1 keeps its mentions alerting for the time (muted 1, mentions 1; ChatEntry.notify `mentions`); ChatEntry.muted_until says until when either way. Since 1.0.5 a room's mute with an end lapses back to the level the room had when it was muted -- every message, mentions only, or silenced -- and not to its default (an older device that ignores this lapses it to the default); a permanent one stays until `unmute`, which puts the room on its default, mentions only.
- `pin_message`: Pin a message of the chat for this account, on every device of ours, and answer the chat's pins in the order they were pinned.
- `pin_shared`: Pin a message for everyone in the chat: a message to the chat carrying \<pin xmlns='urn:tacky:pin:0' action='pin'/\> (with a fallback body "pinned a message" for other clients), and answer the chat's shared pins, oldest first. `chats <SharedPins>` follows. Refused (error, nothing sent) where we may not pin for everyone: in a 1:1 chat without a mutual subscription (`both`), in a room without the role moderator or the affiliation admin or owner, in a room's private chat, an OTR, MTProto or encrypted Matrix chat; for a message the chat has no id for yet (our own room message before its echo); an error while the stream is down, and under OMEMO while the chat's keys are being fetched (try again). An error bounce of the marker puts the pin state back. In an OMEMO chat the marker goes as the chat's messages do: inside the OMEMO 2 envelope, beside a 0.3 ciphertext (the message id alone in the clear).
- `pinned_messages`: The chat's pinned messages, in the order they were pinned.
- `shared_pins`: The chat's messages pinned for everyone, oldest pin first.
- `show`: The chat is on screen. Membership, not a count: show a chat once however many windows show it. While shown and the app active (conn set_active) the chat is looked at: chats view reads it and notify never alerts for it. Memory-only, and only the host knows when the user cannot see the screen: hide every shown chat when the app goes to the background or the screen locks, else what arrives meanwhile is read by the next view and never alerts.
- `unmute`: Unmute a chat: a 1:1 chat alerts on every message again, a room goes back to its default, muted with mentions through, whatever it was before the mute (a room that should alert on all of its traffic is set with `notify set -muted 0`; a timed mute that lapses by itself goes back to the room's level before it, since 1.0.5).
- `unpin_message`: Unpin a message of the chat and answer the pins left.
- `unpin_shared`: Unpin a message pinned for everyone (whoever pinned it), as pin_shared pins it (action='unpin'), and answer the shared pins left. The message itself is untouched. Refused as pin_shared is.
- `view`: The newest message on screen in a shown chat. While the chat is looked at it reads up to there: message mark_own_read, and mark_displayed (a 1:1's XEP-0333 marker, a room's XEP-0490 read point), forward only, so a message at or behind the watermark changes nothing and the marker goes out once. Call it on every scroll and arrival. A view while the app is inactive is held and read when conn set_active says active again; a view of a chat not shown is dropped. Messages below the fold stay unread, so chatlist's unread counts them until the user scrolls to them. To read a chat that is not shown, call message mark_own_read and mark_displayed directly.

`Draft`: A synced draft.

`PinnedMessage`: One pinned message of a chat (chats pin_message / pinned_messages): pinned for this account on every device of ours, synced through the private PEP node urn:tacky:pins:0 as a XEP-0477 item sealed to our own devices (in clear from a device without an OMEMO identity). Reserved at 0.9.9-alpha6; nothing returns it yet. `at`: When it was pinned. `id`: The message's id as pinned: its server stanza-id, else its origin-id, else our send id. `message_id`: Since 1.2.0. The stored message's own id (Message.id) on this device, '' while the message is not stored here. `timestamp`: The stored message's timestamp on this device, 0 while the message is not stored here.

`SharedPin`: Since 1.2.3. One message pinned for everyone in a chat (chats pin_shared / shared_pins), not the account's own pins (PinnedMessage): set by a message to the chat carrying urn:tacky:pin:0 (docs/protocol/pin-0.md), which everyone in it with a client that reads it sees. In a 1:1 chat either party pins while their subscription is mutual, in a room a moderator, admin or owner. `at`: When it was pinned (the marker's stamp). `by`: Who pinned it: the contact's (or our) bare JID in a 1:1 chat, the occupant's nick (ours for our own) in a room. `id`: The message's id as the chat references it: the room's stanza-id, else its origin-id, else the sender's id. `message_id`: The stored message's own id (Message.id) on this device, '' while the message is not stored here. `own`: Pinned by this account (on any of its devices). `timestamp`: The stored message's timestamp on this device, 0 while the message is not stored here.

Events:

    chats <Draft> {acc: jid, jid?: jid, text?: string, ts?: string}
    chats <PinnedMessages> {acc: jid, jid?: jid, pins?: [PinnedMessage]}
    chats <SharedPins> {acc: jid, jid?: jid, pins?: [SharedPin]}
    chats <Updated> {acc: jid, jid?: jid}

- `<Draft>`: A chat's draft arrived from another of our devices, sealed to this one and signed by that one.
- `<PinnedMessages>`: The chat's pinned messages changed, here or on another of our devices.
- `<SharedPins>`: The chat's shared pins changed: our pin_shared or unpin_shared, or a marker from someone allowed to set it, live or from history (the newest marker per message decides; one from someone not allowed is dropped).
- `<Updated>`: A chat's mute policy changed.

## tags

The chat list's tags (like folders): named sets of display filters a host shows its conversations under, one for every account at once. Three built-in tags are fixed (`all`: no filter; `unread`: unread chats; `groupchats`: rooms); custom tags are made, edited and removed here, and the active tag is the one in front on this device. The custom list belongs to the installation and is synced to the user's other devices through every account's private PEP node urn:tacky:tags:0, sealed to the account's own devices and signed as drafts are (pte_seal), so the server can neither read nor plant one; a newer list from any account wins. Without an OMEMO identity the list stays on this device.

    tags active {}                                              -> string
    tags list {}                                                -> [Tag]
    tags match {id: string, acc?: jid}                          -> [TagMatch]
    tags order {ids: [string]}                                  -> [Tag]
    tags remove {id: string}                                    -> string
    tags select {id: string}                                    -> string
    tags set {filter: dict, name: string, id?: string}          -> Tag

    Tag = {builtin: bool, filter: TagFilter, id: string, name: string, ...}
    TagFilter = {accounts?: [jid], bot?: bool, channel?: bool, chat_accounts?: {string: [jid]},
                 chats?: [jid], exclude?: [jid], exclude_accounts?: {string: [jid]},
                 groups?: [string], jid?: string, kind?: string, muted?: bool, unread?: bool, ...}
    TagMatch = {acc: jid, jid: jid, ...}

- `active`: The active tag's id (`all` until one is chosen). This device's choice, kept in the installation's settings, not synced.
- `list`: Every tag in the order a host draws them: the three built-in ones first, then the custom ones as made or as `order` put them.
- `match`: The chats one tag shows, over every account's chat list (`chatlist get`) or one account's: the rows whose fields satisfy every filter the tag has. A host that holds the rows applies the same rule itself; this is the reference and what a host without the rows asks. Fails on an id that is no tag.
- `order`: Put the custom tags in a new order: the ids given first, in that order, every custom tag left out after them as it was; the built-ins stay first. Synced as any change and told as `<Changed>` when the order moved. Refused for a built-in or an id that is no custom tag.
- `remove`: Remove a custom tag; the active tag falls back to `all` when it was this one. Refused for a built-in.
- `select`: Make a tag the active one on this device; `<Changed>` says so. Fails on an id that is no tag.
- `set`: Make a custom tag (no id) or change one (its id): its name and its filters, whole. A built-in id is refused, as is an empty name, a `kind` other than `chat` or `muc`, a non-boolean `unread` or `muted`, and a filter key this version does not know.

`Tag`: One tag of the chat list (`tags list`): a named set of display filters a host narrows its list of conversations by, like folders. The three built-in ones (`all`, `unread`, `groupchats`) are fixed and never editable; custom ones are the user's, kept for the installation and synced to the account's other devices through every account's private PEP node urn:tacky:tags:0, sealed and signed as drafts are (pte_seal). `builtin`: A fixed tag: `tags set` and `tags remove` refuse it. `filter`: What a chat must satisfy to be shown under the tag; every key present must hold, an empty filter matches everything. `id`: Stable: a built-in's fixed word, or the token `tags set` made for a custom one. `name`: What the host draws on the tab; a built-in's is English and the host translates it by id.

`TagFilter`: The display filters a tag is made of, each optional. `exclude` (on the accounts `exclude_accounts` gives a chat, when it names it), `accounts`, `unread` and `muted` hold for every chat (a chosen one too); a chat in `chats` is then shown (only on the accounts `chat_accounts` gives it, when it names the chat); any other is shown when the selectors `groups`, `jid`, `kind`, `bot` and `channel` all hold (AND), and, with no selector, only when `chats` is empty (a tag of chosen chats alone is those chats; an empty filter matches everything). A host applies them to its chat rows (ChatEntry) as `tags match` does; a key this version does not know is kept as it came from another device and ignored here, so a newer client's filters survive a round trip. `accounts`: Only chats of these accounts (bare JIDs); absent or empty for any account. `bot`: A selector like `kind`: only chats whose row's `bot` is true (true) or false (false); absent for both. With kind `chat`, true is a Bots folder and false a People one. Since 1.2.0; an older version keeps the key and ignores it. `channel`: A selector like `kind`: only chats whose row's `channel` is true (true) or false (false); absent for both. With kind `muc`, true is a Channels folder and false a Groups one. Since 1.2.0; an older version keeps the key and ignores it. `chat_accounts`: The accounts a chat of `chats` was picked on: chat bare JID (as in `chats`) to account bare JIDs; a chat named here is shown only on those accounts' rows, a chat not named on every account's. Every key must be in `chats` (`tags set` refuses one that is not); an empty list is no entry. Synced as `<chat acc='...'/>`; a version before 1.3.0 ignores it (the chat on every account) and drops it when it saves the tag again. Since 1.3.0. `chats`: Chats always shown, whatever the selectors say: bare JIDs, lowercased, a room without its `?join`. A tag with chats and no selector shows these alone. Since 1.2.0; an older version keeps the key and ignores it. `exclude`: Chats never shown, a chosen one or one the selectors pick: bare JIDs, lowercased, a room without its `?join`. Since 1.2.0; an older version keeps the key and ignores it. `exclude_accounts`: The same as `chat_accounts` for `exclude`: an excluded chat named here is left out only on those accounts' rows. Every key must be in `exclude`. Synced as `<exclude acc='...'/>`; a version before 1.3.0 ignores it (the chat left out on every account) and drops it when it saves the tag again. Since 1.3.0. `groups`: Only chats whose roster item is in at least one of these roster groups. `jid`: A glob the chat's bare JID must match, case-insensitively: `*@example.com`, `*@conference.*`, `alice@*`. Only `*` (any run) and `?` (any one character) are wildcards; every other character, `[`, `]` and `\` among them, stands for itself. `kind`: `chat` for private chats (a contact or a room PM), `muc` for group chats; absent for both. `muted`: Only muted chats (true) or only chats that are not muted (false); absent for both. `unread`: Only chats with unread messages or marked unread (`ChatEntry.marked_unread`, since 1.2.14) (true), or only chats with neither (false); absent for both.

`TagMatch`: One chat `tags match` found: which account's, and its chat JID as the chat list keys it (a room with `?join`).

Events:

    tags <Changed> {active: string, tags: [Tag]}

- `<Changed>`: The tags or the active one changed, here or on another device: the whole list and the active id, so a host redraws its tabs from the event alone.

## roster

The roster (RFC 6121) and XEP-0379 pre-authenticated invitations.

    roster accept_invite {acc: jid, uri: string, name?: string, nick?: string} -> string
    roster add {acc: jid, jid: jid, groups?: [string], name?: string, nick?: string, status?: string}
    roster approve {acc: jid, jid: jid}
    roster deny {acc: jid, jid: jid}
    roster get {acc: jid}                                       -> [RosterItem]
    roster invite {acc: jid, reusable?: bool, ttl?: int}        -> string
    roster invites {acc: jid}                                   -> [Invite]
    roster item {acc: jid, jid: jid, groups?: [string], name?: string}
    roster last_activity {acc: jid, jid: jid}                   -> LastActivity
    roster preapprove {acc: jid, jid: jid}                      -> string
    roster remove {acc: jid, jid: jid}
    roster request {acc: jid}                                   -> string
    roster revoke_invite {acc: jid, token: string}              -> string
    roster subscribe {acc: jid, jid: jid, nick?: string, preauth?: string, status?: string}
    roster subscription {acc: jid, jid: jid}                    -> string
    roster unsubscribe {acc: jid, jid: jid}

    RosterItem = {approved: bool, groups: [string], jid: jid, ask?: string, last_seen?: timestamp_s,
                  name?: string, subscription?: string, ...}
    Invite = {expires: timestamp_s, reusable: bool, token: string, ...}
    LastActivity = {seconds: int, status: string}

- `accept_invite`: Accept a XEP-0379 invitation URI and answer the inviter's bare JID: the inviter is added and asked for their presence with the token, and their own request back is approved on arrival, which \<Subscribe\> reports with preauth set. Fails on a URI that is not an xmpp: roster query naming an account, or whose percent-encoding does not decode (RFC 3986, strictly: + is +).
- `add`: Add a contact and ask for their presence in one step.
- `approve`: Approve a contact's subscription request.
- `deny`: Deny a contact's subscription request, or revoke the one we granted them so they stop receiving our presence (RFC 6121 3.2); it also cancels a pre-approval.
- `get`: The roster from the store. Since 1.3.0 a XEP-0369 channel the server keeps in the roster (XEP-0405) is left out: `mix list` has it.
- `invite`: Make a XEP-0379 invitation URI.
- `invites`: The open invitations.
- `item`: Add or update a roster item.
- `last_activity`: Ask a JID how long ago it was last online (XEP-0012 jabber:iq:last), implemented since 1.1.5: a contact's bare JID (its server answers, or a gateway for its users), a full JID (that client's idle time) or a server. Errors with the entity's refusal in words.
- `preapprove`: Approve a contact's subscription before they ask (RFC 6121 3.4), so the server answers their subscribe without a question; the item then reads approved. Fails, sending nothing, when the server did not advertise urn:xmpp:features:pre-approval. `deny` cancels it.
- `remove`: Remove a roster item.
- `request`: Fetch the roster from the server.
- `revoke_invite`: Revoke an invitation.
- `subscribe`: Ask for a contact's presence.
- `subscription`: A JID's subscription state: none, to, from, both or empty.
- `unsubscribe`: Stop receiving a contact's presence, or withdraw our own request for it while it is unanswered (RFC 6121 3.3).

`RosterItem`: One roster row. `last_seen`: When the contact was last online as its server says (a XEP-0012 Last Activity answer to roster last_activity, a value that exists while the contact is offline); not the live presence's idle time (XEP-0319, presence idle_since). Absent when unknown. Reserved at 0.9.9-alpha6: never set yet.

`Invite`: An open roster invitation. `expires`: When the token stops being accepted, 0 for never. `reusable`: Whether it survives being used. `token`: The token, what revoke_invite takes.

`LastActivity`: A XEP-0012 Last Activity answer (roster last_activity, since 1.1.5). `seconds`: How many seconds ago the entity was last online (a bare JID), has been idle (a full JID) or up (a server); 0 when one of a contact's resources is online now. `status`: The status text of its last unavailable presence, empty when none.

Events:

    roster <Changed> {acc: jid, action?: string, jid?: jid}
    roster <Subscribe> {acc: jid, jid?: jid, nick?: string, preauth?: bool, reason?: string,
                        status?: string, type?: string}

- `<Changed>`: The roster changed.
- `<Subscribe>`: A subscription request or answer.

## blocking

XEP-0191 blocking: the server-side block list. Support is read off the server's disco#info that caps asks for. A message the server refuses because we block its addressee (urn:xmpp:blocking:errors) fails with fail_reason blocked. Since 1.2.0 an archived message from a JID the list covers (bare, full or domain) is not stored by a catch-up or a first walk: the server keeps a blocked JID's messages from us live (XEP-0191 3.6), but its archive may hold some from before the block.

    blocking block {acc: jid, jid: [jid]}                       -> string
    blocking list {acc: jid}                                    -> [string]
    blocking report {acc: jid, jid: jid, reason: ReportReason, ids?: [string], report_origin?: bool,
                     text?: string, third_party?: bool}   -> string
    blocking supported {acc: jid}                               -> bool
    blocking unblock {acc: jid, jid?: [jid]}                    -> string
    blocking unblock_all {acc: jid}                             -> string

    ReportReason = "spam" | "abuse"

- `block`: Block a JID at the server. Since 1.1.9 the same request also goes to the domain of each JID named when that domain's disco#info has an identity of category gateway and lists urn:xmpp:blocking (a gateway is never told of a block by the account's server): taken from `search services` when the search module found it on the account's domain, else from this session's answer, else asked once (the iq's own timeout), the copy following the answer. Not for the account's own domain or a bare domain. The answer is the account's server's alone; a gateway's refusal is logged and said as blocking \<GatewayError\>.
- `list`: The JIDs on the server's block list.
- `report`: Report a JID to the server as spam or abuse, and block it (XEP-0377 Spam Reporting 0.4.1: a \<report xmlns='urn:xmpp:reporting:1'/\> in the XEP-0191 block item). Implemented since 1.1.9 (reserved at 1.0.0-beta2). Answers `reported` when the \<report/\> went with the block (the server's disco#info names urn:xmpp:reporting:1, XEP-0377 §2), `blocked` when the server does not read reports and the JID was blocked alone; both once the server took the block (blocking \<Changed\> follows with the list). A refused block is the error (-onerror), as for `block`. Nothing is advertised: XEP-0377 is a server feature. Since 1.1.9 the same \<block/\>, its \<report/\> in the item, ids passed through as given, also goes to the domain of each JID named when that domain's disco#info has an identity of category gateway and lists urn:xmpp:reporting:1 (a gateway is never told of a block by the account's server): taken from `search services` when the search module found it on the account's domain, else from this session's answer, else asked once (the iq's own timeout), the copy following the answer. Not for the account's own domain or a bare domain. The answer is the account's server's alone; a gateway's refusal is logged and said as blocking \<GatewayError\>.
- `supported`: Whether the server supports XEP-0191. The reply is a bool on the wire; older backends sent 1 or "1".
- `unblock`: Unblock a JID; an empty -jid unblocks everyone. Since 1.1.9 the same request also goes to the domain of each JID named when that domain's disco#info has an identity of category gateway and lists urn:xmpp:blocking (a gateway is never told of a block by the account's server): taken from `search services` when the search module found it on the account's domain, else from this session's answer, else asked once (the iq's own timeout), the copy following the answer. Not for the account's own domain or a bare domain. The answer is the account's server's alone; a gateway's refusal is logged and said as blocking \<GatewayError\>. unblock_all sends no copy.
- `unblock_all`: Unblock everyone.

`ReportReason`: Why a JID is reported (XEP-0377 Spam Reporting; reserved at 0.9.9-alpha6).

Events:

    blocking <Changed> {acc: jid, list?: [string]}
    blocking <GatewayError> {acc: jid, error: string, gateway: jid, jids: [string], op: string}

- `<Changed>`: The block list changed.
- `<GatewayError>`: Since 1.1.9: a gateway refused the copy of a block, unblock or report sent to it (see blocking block). The account's server's answer is unaffected; the refusal is logged too.

## presence

Presence: ours, and what we know of our contacts'.

    presence get {acc: jid, jid: jid}                           -> Presence
    presence idle {acc: jid, jid: jid}                          -> timestamp_us
    presence is_online {acc: jid, jid: jid}                     -> bool
    presence own {acc: jid}                                     -> PresenceOwnReply
    presence resources {acc: jid, jid: jid}                     -> {string: Presence}
    presence set {acc: jid, show: string, follow_mood?: bool, priority?: int, status?: string} -> string
    presence set_idle {acc: jid, since: timestamp_us}           -> string

    Presence = {idle_since: int, priority: int, client?: PresenceClient, show?: string,
                status?: string, ...}
    PresenceClient = {features?: [string], os?: string, os_version?: string, software?: string,
                      software_version?: string, ...}
    PresenceOwnReply = {explicit_status?: string, follow_mood?: bool, idle_since?: timestamp_us,
                        priority?: int, status?: string, ...}

- `get`: A JID's best resource's presence, or the offline shape.
- `idle`: A contact's XEP-0319 idle time across their resources (XEP-0256's from an older client): the newest any resource reports, 0 while an available resource reports none or nothing is online.
- `is_online`: Whether any resource of a JID is available.
- `own`: Our own presence: show, the status sent, priority, idle time, whether the status follows our mood, and the explicit status kept for when it does not.
- `resources`: Every resource of a JID with its presence.
- `set`: Set our own presence.
- `set_idle`: Set our own XEP-0319 idle time, sent with our presence from now on. Not kept across restarts: a host sets it again when it knows the user is idle.

`Presence`: A resource's presence.

`PresenceClient`: A reply or event object; fields not listed arrive as strings. `os`: Since 1.3.0. The os field of the XEP-0232 form the resolved caps carry; absent without one. `os_version`: Since 1.3.0. Its os_version field; absent without one. `software`: Since 1.3.0. Its software field; absent without one. `software_version`: Since 1.3.0. Its software_version field; absent without one.

`PresenceOwnReply`: A reply or event object; fields not listed arrive as strings. `explicit_status`: Since 1.0.0-beta8. The explicit status text, sent when the status does not follow the mood. `follow_mood`: Since 1.0.0-beta8. Whether the status follows our mood. `idle_since`: Our XEP-0319 idle time, 0 when not idle. `status`: The status our presence carries: the mood's text while it follows the mood, else the explicit one.

Events:

    presence <Changed> {acc: jid, action?: string, idle_since?: timestamp_us, jid?: jid,
                        show?: string, status?: string}
    presence <Own> {acc: jid, follow_mood?: bool, idle_since?: timestamp_us, priority?: int,
                    show?: string, status?: string}

- `<Changed>`: A contact's presence changed.
- `<Own>`: Our own presence changed, or the status following our mood moved.

## caps

XEP-0115 capabilities and the server's disco#info, plus XEP-0092 software versions and XEP-0202 entity time. This client answers disco#info, disco#items, urn:xmpp:ping (XEP-0199), jabber:iq:version (XEP-0092: its name and version, never the OS; the installation setting `software_version_private`, 1 (private) unless set to 0, refuses the query with service-unavailable, and at 0 only roster contacts and the account's own resources are answered) and urn:xmpp:time (XEP-0202: the device's zone offset and UTC time, told to roster contacts and the account's own resources and refused service-unavailable to anyone else, strangers, room occupants and servers alike). Since 1.2.0, with the installation setting `software_info_public` at 1, its disco#info also carries a XEP-0232 software information form (XEP-0128 extended information: the software and its version, never the OS), which the caps ver hashes.

    caps server_features {acc: jid}                             -> [string]
    caps server_identities {acc: jid}                           -> [dict]
    caps software_version {acc: jid, to?: jid}                  -> CapsSoftwareVersionReply
    caps time {acc: jid, to?: jid}                              -> CapsTimeReply

    CapsSoftwareVersionReply = {name: string, os: string, version: string, source?: string, ...}
    CapsTimeReply = {offset_ms: int, tzo: string, utc: string, ...}

- `server_features`: The features our server announced in disco#info.
- `server_identities`: The identities our server announced in disco#info.
- `software_version`: An entity's software. Since 1.3.0 a full JID whose presence named caps that resolved with a XEP-0232 software information form is answered from that form, nothing asked (XEP-0092 is deprecated in its favour); otherwise the entity is asked its XEP-0092 software version. A refusal, or an answer without a version, is an error reply with the entity's text (it used to be a reply with error set).
- `time`: Ask an entity, or our server when `to` is left out, its XEP-0202 time: its zone offset and UTC time as it said them, and its clock's offset from ours. A refusal, or an answer without a well-formed time, is an error reply with the entity's text.

`CapsSoftwareVersionReply`: An entity's software: its XEP-0232 software information form, or its XEP-0092 software version. `name`: The software's name. `os`: The operating system, empty when the entity did not say (from a XEP-0232 form its os and os_version). `source`: Since 1.3.0. Where the answer came from: softwareinfo (the XEP-0232 form of the resource's resolved caps, nothing asked) or version (a XEP-0092 query). `version`: The software's version.

`CapsTimeReply`: An entity's XEP-0202 time, and how far its clock is from ours. `offset_ms`: The entity's clock less ours, in milliseconds, ours read at the round trip's midpoint: positive when the entity is ahead. `tzo`: The entity's offset from UTC as it said it (XEP-0082's TZD: Z or ±hh:mm). `utc`: The entity's time in UTC as it said it (XEP-0082 DateTime).

Events:

    caps <ServerFeatures> {acc: jid, features?: string, identities?: string}

- `<ServerFeatures>`: Our server's features and identities are known.

## message

Messages: history and paging, sending, edits, reactions, retractions, receipts, read markers, search, threads and uploads.

    message cancel {acc: jid, tag: string}
    message chat_state {acc: jid, chat: jid, state: string}     -> string
    message clear_history {acc: jid, chat?: jid}                -> string
    message clear_reactions {acc: jid, chat: jid, id?: string}  -> string
    message delete {acc: jid, chat: jid, ids: [string]}         -> string
    message edit {acc: jid, body: string, chat: jid, id?: string} -> string
    message forward {acc: jid, chat: jid, to: jid, id?: string} -> timestamp_us
    message goto {acc: jid, chat: jid, date: timestamp_us, limit?: int, source?: string,
                  tag?: string, thread?: string}   -> GotoResult
    message goto_reply {acc: jid, chat: jid, reply_id: string, limit?: int, reply_to?: jid,
                        tag?: string, thread?: string}   -> GotoResult
    message history {acc: jid, chat: jid, after?: timestamp_us, before?: timestamp_us, limit?: int,
                     tag?: string, thread?: string}   -> [Message]
    message mark_displayed {acc: jid, chat: jid, id?: string}   -> string
    message mark_own_read {acc: jid, chat: jid, id?: string}    -> string
    message media {acc: jid, chat: jid, kind: string, before?: timestamp_us, limit?: int} -> [Message]
    message media_counts {acc: jid, chat: jid}                  -> {string: int}
    message moderate {acc: jid, chat: jid, id?: string, reason?: string} -> string
    message own_read {acc: jid, chat: jid}                      -> MessageOwnReadReply
    message p2p_target {acc: jid, chat: jid, size?: int}        -> string
    message pending_uploads {acc: jid}                          -> [PendingUpload]
    message pull {acc: jid, event: string, jid: jid}            -> string
    message raw_xml {acc: jid, chat: jid, id?: string}          -> string
    message react {acc: jid, chat: jid, emoji: string, id?: string} -> string
    message readers {acc: jid, chat: jid, id?: string}          -> [MessageReader]
    message resend {acc: jid, chat: jid, id?: string, plaintext?: bool}
    message retract {acc: jid, chat: jid, id?: string}          -> string
    message retry {acc: jid, chat: jid, id?: string}
    message retry_upload {acc: jid, chat: jid, id?: string}     -> string
    message revisions {acc: jid, chat: jid, id?: string}        -> [MessageRevision]
    message search {acc: jid, query: string, before?: timestamp_us, before_chat_jid?: jid,
                    before_id?: string, chat?: jid, field?: string, limit?: int, source?: string,
                    tag?: string}   -> SearchPage
    message select_action {acc: jid, chat: jid, id: string, message_id?: string} -> string
    message send {acc: jid, body: string, chat: jid, at?: timestamp_us, link_preview?: bool,
                  mentions?: [Mention], reply_to_id?: string, reply_to_ts?: timestamp_us,
                  silent?: bool, thread?: string, thread_parent?: string}   -> timestamp_us
    message send_album {acc: jid, chat: jid, files: [AlbumFile], at?: timestamp_us,
                        caption?: string, mentions?: [Mention], reply_to_id?: string,
                        reply_to_ts?: timestamp_us, silent?: bool, thread?: string,
                        thread_parent?: string}   -> timestamp_us
    message send_contact {acc: jid, jid: jid, contact_jid?: jid, name?: string, silent?: bool,
                          tel?: [string]}   -> timestamp_us
    message send_direct {acc: jid, chat: jid, id?: string}      -> string
    message send_file {acc: jid, chat: jid, at?: timestamp_us, caption?: string, desc?: string,
                       duration?: int, hash?: string, height?: int, kind?: string,
                       mentions?: [Mention], mime?: string, name?: string, path?: string,
                       reply_to_id?: string, reply_to_ts?: timestamp_us, silent?: bool,
                       size?: int|string, thread?: string, thread_parent?: string, thumb?: string,
                       thumb-height?: int, thumb-width?: int, url?: string, width?: int}   -> timestamp_us
    message send_location {acc: jid, jid: jid, lat: double, lon: double, accuracy?: double,
                           address?: string, name?: string, silent?: bool, text?: string}   -> timestamp_us
    message set_caption {acc: jid, caption: string, chat: jid, id?: string, mentions?: [Mention]} -> string
    message thread_id {acc: jid, chat: jid, id?: string}        -> MessageThreadAnchor
    message threads {acc: jid, chat: jid}                       -> [ThreadRow]
    message upload_slot {acc: jid, chat: jid, name: string, size: int, at?: timestamp_us,
                         mime?: string, own?: bool}   -> UploadSlot
    message uploaded {acc: jid, chat: jid, url: string, id?: string} -> string

    GotoResult = {anchor: timestamp_us, bounded_after: bool, bounded_before: bool,
                  messages: [Message], ...}
    MessageOwnReadReply = {timestamp?: timestamp_us, unread?: int, ...}
    PendingUpload = {chat: jid, path: string, server_status: string, timestamp: timestamp_us}
    MessageReader = {nick: string, reader: string, real_jid: string, timestamp: timestamp_us}
    MessageRevision = {attachments: [dict], body: string, encryption: string, kind: string,
                       timestamp: timestamp_us}
    SearchPage = {complete: bool, last: timestamp_us, messages: [Message], last_chat_jid?: string,
                  last_id?: string, ...}
    AlbumFile = {duration?: int, hash?: string, height?: int, kind?: string, mime?: string,
                 name?: string, path?: string, size?: int|string, thumb?: string,
                 thumb-height?: int, thumb-width?: int, url?: string, width?: int, ...}
    MessageThreadAnchor = {parent: string, thread: string}
    ThreadRow = {count: int, first_ts: timestamp_us, last_ts: timestamp_us, parent: string,
                 root_ts: timestamp_us, thread: string, root?: Message, ...}
    UploadSlot = {encrypt: bool, get_url: string, headers: [string], max_file_size: int,
                  put_url: string, ...}

- `cancel`: Cancel the queries (history, goto, search) started under -tag: each one still in flight answers at once with the error `cancelled`, and what the archive brings for it later is stored but answers nothing more.
- `chat_state`: Send a XEP-0085 chat state: in a 1:1 or a PM once the peer has shown it takes them (XEP-0085 §5.1), or in a room we are in.
- `clear_history`: Clear a chat's local history, or every chat's: its rows leave every read, search and preview and the read watermark goes. With the installation setting `preserve_history` on (the default since 1.1.3) nothing is deleted: the rows move to the store's archive with their revisions and reactions kept. Off, they are deleted with their revisions and reactions, and turning the setting off deletes what was archived. Local only, nothing is retracted, and the next catch-up may bring back what the server still holds. Answers the count of rows that left the chat; message \<Cleared\>.
- `clear_reactions`: Drop all our reactions to a message.
- `delete`: Delete messages from this device's history: one or any number of rows of a chat, each with the caption folded into it. They leave every read, search, media list and preview, and the chat's preview and unread count are the rows left's (chatlist \<Item\>). The read watermark stays where it is, even when a deleted row was the one it stood at: it is a point in time, so the rows below it stay read and none above it turns unread. A send of ours still on its way (uploading, pending, held, going direct) is stopped: its upload or transfer is cancelled and nothing of it is sent. With the installation setting `preserve_history` on (the default) nothing is lost: the rows move to the store's archive as `clear_history` moves them, their revisions, reactions and downloaded files kept. Off, they are deleted with their revisions, reactions and downloaded files. Unlike `clear_history`'s rows they do not come back: the ids they went by are kept, and the copy a catch-up, a page of history, a carbon or a room's reflection brings again is dropped (in a one-to-one chat the sender's copy from another resource too, when its text is the deleted one's: a fresh session replays a send from a new resource), as is a late correction, reaction or poll vote naming one (a message with neither a stanza-id nor an origin-id, a bridge's, can return). The kept ids travel in the portable backup. Local only: nothing is retracted and the server's archive keeps them; the never-delete rule is the wire's, and this is the user's own store. Answers the count of rows that went; message \<Deleted\>.
- `edit`: Correct our own message (XEP-0308). Since 1.2.9 a correction that cannot go is an error, never a quiet nothing: no message there (errorcode TACKY_MESSAGE EDIT NO_MESSAGE), another's (NOT_OURS), none of its ids to name it by (NO_ID), or no encryption for it (ENCRYPTION). One refused after it went (an error naming the correction's id, from the peer's server, a gateway or the room) puts the row back as it was before it, told as \<Edited\> and \<EditRefused\>, unless a newer correction of ours replaced it since; the refused form stays in its revisions with the one put back after it. Our other devices got the correction already (a carbon, our archive) and keep it: nothing undoes that.
- `forward`: Forward a message to another chat. Answers the forwarded row's timestamp in the target chat (the key its \<New\> carries), as send does; since 1.2.1, before which the answer meant nothing.
- `goto`: A window of history around a date, local or from the archive.
- `goto_reply`: A window of history around the message a reply points at.
- `history`: A page of a chat's history, before or after a stamp. A page drawn while a catch-up covers the chat (between message \<CatchupStarted\> and \<CatchupDone\> for it, or for the account with an empty `jid`) may span stretches the walk has yet to fill: read the open chat again at that \<CatchupDone\>, as after a gateway's fill.
- `mark_displayed`: Mark a message read: a XEP-0333 displayed marker to a peer that asked and can see our presence (unless send_chat_markers is "0"), and our read point to our other devices (XEP-0490) whatever that setting says.
- `mark_own_read`: Move our read watermark in a chat, synced to our other devices.
- `media`: A chat's messages with media of one kind, newest first. A sticker (a Message with sticker 1) is not listed, though its media is image (since 1.1.2).
- `media_counts`: How many rows of each media kind a chat has, over the rows media lists: stickers are not counted (since 1.1.2).
- `moderate`: Retract a room message as a moderator (XEP-0425), in the protocol the room advertises (urn:xmpp:message-moderate:1, else the legacy :0), naming it by the room's stanza-id; answers once the room accepts the request, and fails when the room refuses it, when no message has that id, when the room's disco#info shows neither protocol, or when the message is our own and the room's echo has not given it a stanza-id yet. The room's broadcast tombstones the message (\<Retracted\> with moderated_by and reason).
- `own_read`: Our read watermark in a chat and what is unread past it.
- `p2p_target`: Whether a file of this size would go direct to the chat's device, and to which JID ('' for an upload). Since 1.1.0-beta1 a direct transfer is on again: a one-to-one chat with a contact (a roster subscription either way; never a room, an occupant, oneself or a stranger) whose device advertises XEP-0234 and a transport both speak, in an OMEMO chat only a device that also takes JET (the file then never crosses in the clear). Since 1.1.0-rc3 only where chosen: setting file_transfer_p2p "1" turns it on; unset or anything else answers '' unless the server is known to take no upload of the file (no XEP-0363 service, or one whose limit it is over), and an upload that fails so goes direct after all. Between 2026-09-28 and 1.1.0 every chat answered ''.
- `pending_uploads`: Every row of ours whose file is still only on this device -- `uploading`, or `failed` and waiting for retry_upload -- with the local path it is sent from, oldest first. For a host that keeps a copy of each file it sends and bounds those copies by a size: these are the ones it must keep, since without the file there is nothing to retry from. A row whose attachment names no path (a url the host uploaded itself, a direct transfer's) is left out. Since 1.1.4 a scheduled message's files too (schedule list's rows, keyed the same way), while they upload (`uploading`) and after their upload failed (`failed`, uploaded again by schedule send_now or edit), until they are up.
- `pull`: Re-emit a chat's \<Tail\> for a listener that attaches late.
- `raw_xml`: The stored XML of a message, for the XML view; empty for a retracted message, whose stanza is not kept. Since 1.2.5 an own message sent under OMEMO is stored as its wire stanza opened: the body and what the OMEMO 2 envelope sealed (a file's XEP-0447 share with its XEP-0448 source included) in place of the \<encrypted/\> elements, everything beside the ciphertext as it went, without the fallback body; as an incoming OMEMO message is stored. Since 1.2.6 a group chat invite's stored stanza hides the room's password: the mediated invite's \<password/\>, a XEP-0249 invite's password attribute and the password's words in the body read \[hidden\], the rest as it came; a store from before is redacted once at the client's start.
- `react`: Toggle one emoji in our reactions to a message (XEP-0444). Since 1.2.0, when the peer, or the room, answers the send with an error (XEP-0444 3.3, a not-acceptable from a chat that restricts reactions), our reactions on the message go back to what they were before it, told as `message <Reactions>`; a newer reaction of ours made since stays.
- `readers`: Who read a room: each occupant whose XEP-0333 displayed marker we hold, with how far it reads (a marker covers every message up to the one it names, so a reader of a later message read this one too). With `id`, only those who read that message: its count of readers. Newest read first. A reader is one person however many devices or nicks: the room's XEP-0421 occupant id where the room vouches for ids, else the real JID it shows, else the nick held live. Our own markers are not readers. A 1:1 chat or a room PM answers an empty list: its one reader is the row's `remote_status` `read`. Rooms get markers only from clients that send them (Conversations in members-only rooms, for one); libtacky itself sends a room no markers and marks no room message markable.
- `resend`: Send a failed message again.
- `retract`: Retract our own message (XEP-0424), in a 1:1, a private message or a room; in a room it names the room's stanza-id, and another occupant's message is moderation's (moderate). Here the row reads as retracted; with `preserve_history` on (the default since 1.1.3) it keeps what it said as its revisions (`message revisions`), off it keeps nothing and its downloaded files are deleted. Since 1.2.9 a retraction that cannot go is an error, never a quiet nothing: no message there (errorcode TACKY_MESSAGE RETRACT NO_MESSAGE), another's (NOT_OURS: in a room that is moderation's), or none of its ids to name it by (NO_ID).
- `retry`: The retry button: resend with the row's stamp and encryption.
- `retry_upload`: Upload a failed attachment again from its local file. Since 1.2.14 a file the contact declined (fail_reason `declined`) is never uploaded: it is offered to a device of theirs directly again (a new XEP-0234 session; the row `uploading` until they accept, and `failed` with `declined` again if they decline, the offer fails or a restart cuts it off, the words beside it as `error`); refused (an error, the row left declined) when no device of theirs can take it now.
- `revisions`: The earlier forms of a message, oldest first: what it said before each correction and before its retraction (`Message.has_history`). Kept while the installation setting `preserve_history` is on (the default since 1.1.3): a retracted message reads as retracted and its text and files stay here. Empty for a message never patched, one patched while the setting was off, and every message once it is turned off.
- `search`: Search messages, locally or in the archive, a page at a time. A remote search the archive refuses, or cannot run (no full-text field), is an error reply saying so (it used to be a page with error, and unsupported, set); `both` answers from the store instead.
- `select_action`: Press one of the XEP-0439 actions a received message offers (Message.actions): a chat message to the chat's JID carrying \<action-selected id/\> and no body, sent in the clear and stored nowhere (it is not a message of the chat); the sender answers with a message, or by correcting the one with the buttons. Errors, sending nothing, for a room's chat, a message not stored, our own, a tombstone, an id the message does not offer, or (since 1.1.9) a message that came encrypted (its `encryption` not empty): its id would go to both servers in the clear, as no OMEMO 0.3 envelope carries a bodiless element; answer it with an ordinary message instead.
- `send`: Send a message: stored first, then sent, confirmed on the echo or ack. Answers the stored row's timestamp, the key its \<New\> carries, so a host can match the bubble it drew while waiting (it was a notify, answering nothing). Since 1.1.0-beta1 a secret chat's jid (ChatEntry kind `secret`) sends through its OTR session (module `otr`): refused with errorcode {OTR NOT_ENCRYPTED} and the row stored failed (fail_reason `otr`) unless it is encrypted; `edit` and `retract` go the same way, and what OTR cannot carry is refused with {OTR REFUSED secret}. Since 1.1.3 an MTProto secret chat's jid (ChatEntry kind `mtproto`) sends through the module `mtproto`: the row is stored first and failed (fail_reason `mtproto`, errorcode {MTPROTO NOT_READY}) unless the chat is ready and this device's; an edit and what MTProto secret chats do not carry are refused {MTPROTO REFUSED \<what\>}.
- `send_album`: Send several files as one album. Since 1.1.5, in the clear, anotherim-desktop's form (XEP-0447 with XEP-0367): every file is uploaded first (progress under the row's id), then one announcement carries a \<file-sharing/\> per file with its metadata and a SHA-256 and no source, then one message per file attaches its source (body url and OOB, so a client without XEP-0447 shows N files; recorded as aliases of the row, so retracting the album retracts them too), then the caption as its own message attached to the announcement (Message.caption_ts); in a room the sources and caption wait for the announcement's reflection and name its stanza-id. One row holds every attachment. A room that does not advertise urn:xmpp:sid:0 and urn:xmpp:mam:2, or a url file with no hash, sends the files one by one instead. Into an encrypted chat each file goes as a send_file of its own and the caption as one encrypted message attached to the last, sent once every file's message is out (or has failed), so it comes after all of them although each file uploads on its own (since 1.2.10; before, it followed the last file's message only, and an earlier file whose upload ended later went after it). A failed upload fails the row, and `retry_upload` goes on from the first file still without a url. The one-message form sent before 1.1.5 (the caption and urls as the body) is still read. The reply is the row's timestamp_us since 1.1.5 (a string before).
- `send_contact`: Share a contact card in a chat (urn:tacky:contact:0, docs/protocol/contact-0.md, since 1.1.5): a \<contact/\> with the contact's JID, name and phones, inside the OMEMO envelope in an encrypted chat, and a body for a client without it ("👤 Name", the phones, the xmpp: URI) marked as its fallback. Stored with content type `contact`. Answers the stored row's timestamp, as `send` does.
- `send_direct`: Send a file of ours whose upload failed straight to the contact's device instead (JINGLE-FT.md): the host's answer to a failed `<Status>` that carried `direct` 1, for instance after asking the user. The same row goes on: `uploading`, the transfer's `file <Update>`s, then the announcement as any direct file's; a direct send that fails too leaves the row failed with the upload's words. An error for a row that is no failed file of ours with its file on this device, an album, or a chat where no device can take the file now (a room, a gateway's user, a stranger, a contact with no device online that takes XEP-0234, in an OMEMO chat XEP-0391 too). Nothing waits for the contact to come online.
- `send_file`: Send a file: upload it, then send the message that carries it, and since 1.1.5 the caption after it. Answers the stored row's timestamp, the key its \<New\> carries (it used to answer "").
- `send_location`: Share a location in a chat (XEP-0080 User Location): a \<geoloc/\> in the message (inside the OMEMO envelope in an encrypted chat) with a geo: URI (RFC 5870, `u=` the accuracy) as the body other clients show, stored with content type `location`. Answers the stored row's timestamp, as `send` does. A received message with a \<geoloc/\>, or whose body is only a geo: URI, is stored as `location` too. Since 1.1.5 it carries the XEP-0428 fallback for the geoloc namespace over the whole body, reads a venue's name, address and page, and a live location (urn:tacky:live-location:0) whose moves are corrections of it; sending a live location is not offered.
- `set_caption`: Since 1.1.5. Set, change or remove the caption of one of our own media rows (a file or an album): with no caption attached it sends a new caption message attached to the row (XEP-0367), with one it corrects that message (XEP-0308), and an empty caption retracts it (XEP-0424; kept as history under preserve_history). The row comes again as `message <Edited>`. Answers the caption row's stamp, "" once removed.
- `thread_id`: The thread a client opens from a message: the id that names it and the thread the message is itself in.
- `threads`: A chat's XEP-0201 threads, newest activity first.
- `upload_slot`: An upload slot, and whether to encrypt into it, for a host that PUTs the bytes itself. Since 1.2.11 a chat with no encryption of its own (no OMEMO) whose JID is behind a gateway the account is registered with gets a slot of that JID when it lists XEP-0363 (as `file upload`'s `peer` says), with `encrypt` 0 whatever `file_never_plain` says; a gateway that gives no slot leaves it to the account's own service, unless it refused the file as too large (the error leg, `file exceeds gateway limit`). A scheduled file's (`at`) never goes to the gateway. Since 1.2.14 a gateway's slot whose PUT host is neither the gateway's (its domain, below it, or the domain above it) nor the account's server's is not handed over: the account's own service instead. That is a check of names only, the gateway's DNS saying where they lead; the host's PUT into a gateway's slot should be held to the public internet unless its host is the account's server's.
- `uploaded`: A host that PUT the bytes itself after \<UploadNeeded\> finishes the row with the URL. A secret chat's row (OTR, MTProto) is its module's own upload and is refused with errorcode {OTR REFUSED secret} or {MTPROTO REFUSED file} (since 1.1.3): nothing of it is sent in clear.

Internal, the modules' own plumbing rather than an API: `call_history`, `insert_p2p_offer`, `log_call`, `mark_p2p_received`, `mark_p2p_state`, `max_timestamp`.

`GotoResult`: A window of history around a target.

`MessageOwnReadReply`: A reply or event object; fields not listed arrive as strings.

`PendingUpload`: A row of ours whose file has not reached the server (message pending_uploads): the local file it is, or will be, uploaded from. `chat`: The chat's JID. `path`: The file on the host running Tacky, as send_file was handed it; retry_upload sends from it. `server_status`: `uploading` (the upload is in flight) or `failed` (waiting for retry_upload). `timestamp`: The row's stamp, its key within the chat.

`MessageReader`: Since 1.1.14. One reader of a room (`message readers`, `message <Readers>`). `nick`: The nick they marked under, for display. `reader`: Who it is, stable across nick changes: `occ:<id>` (the room's XEP-0421 occupant id), `jid:<bare>` (the real JID the room showed) or `nick:<nick>` (neither known). `real_jid`: Their real bare JID where the room shows it, else empty. `timestamp`: The stamp of the newest message they read; every message at or before it is read by them.

`MessageRevision`: Since 1.0.0-rc1. One kept form of a message (`message revisions`): what it said before a correction, each correction, and its retraction. `attachments`: The form's files as the row named them ({url name mime size}); empty for text, a correction and a retraction. Since 1.1.3, while `preserve_history` is on, a retracted message's downloaded copy stays on the device as well; off, it is deleted with the retraction, and turning the setting off deletes those kept. `body`: The text, as `Message.body` holds it; empty for a retraction. `encryption`: How the form came, as `Message.encryption`. `kind`: `original` (the message as first stored), `edit` (a XEP-0308 correction; also the first form kept when a correction made before the setting was on had replaced the original) or `retract` (XEP-0424/0425). `timestamp`: When the form was made: the message's stamp for `original`, the patch's otherwise; the list's order.

`SearchPage`: One page of `message search`. `last`: The store's cursor for the next page, 0 when there is none.

`AlbumFile`: One file of an album (`message send_album`): what `message send_file` takes, without the dashes. `duration`: A note's length in milliseconds. `hash`: Since 1.1.5. The file's SHA-256 (XEP-0300), base64, for a file given by its url: the album's announcement carries a hash for every file (anotherim-desktop shows no album otherwise), and a file with a path is hashed by tacky. When a url file has none and tacky cannot read its bytes, the album goes as separate files (send_file each) with the caption attached to the last, after every file's message. `height`: The original's height in pixels (XEP-0446). `kind`: `voice` or `video_note` for a recorded note. `mime`: The MIME type. `name`: The file name shown. `path`: The file on the host running Tacky; uploaded by Tacky. `size`: The size in bytes; empty when unknown. `thumb`: A `data:` URI of the XEP-0264 thumbnail the host made from the file. `thumb-height`: The thumbnail's height in pixels. `thumb-width`: The thumbnail's width in pixels. `url`: An already uploaded file's URL, in place of path. `width`: The original's width in pixels (XEP-0446).

`MessageThreadAnchor`: What message thread_id answers: the thread a message opens and the thread it sits in. `parent`: The XEP-0201 thread the message is itself in, or "". `thread`: The id a reply in a thread opened from this message carries (a room's stanza-id, else the origin-id, else our own id), or "" while the message has none and so cannot anchor a thread.

`ThreadRow`: One XEP-0201 thread of a chat.

`UploadSlot`: An HTTP upload slot and whether to encrypt into it. `headers`: Flat `name, value, name, value`: the backend's `list` type is strings. `max_file_size`: The server's advertised cap, or 0 when it advertised none.

Events:

    message <Blocked> {acc: jid, from?: string, reason?: string}
    message <CatchupDone> {acc: jid, count?: int, jid?: jid, reason?: string}
    message <CatchupStarted> {acc: jid, jid?: jid}
    message <ChatState> {acc: jid, jid?: jid, nick?: string, state?: string}
    message <Cleared> {acc: jid, jid?: jid}
    message <Confirmed> {acc: jid, id?: string, jid?: jid, newtimestamp?: int,
                         server_status?: string, timestamp?: int}
    message <Deleted> {acc: jid, ids: [string], jid: jid}
    message <EditRefused> {acc: jid, jid: jid, timestamp: timestamp_us, condition?: string,
                           error?: string, id?: string}
    message <Edited> {acc: jid, jid?: jid, message?: Message}
    message <Expired> {acc: jid, id?: string, jid?: jid, message_id?: string,
                       timestamp?: timestamp_us}
    message <Mentioned> {acc: jid, body?: string, id?: string, jid?: jid, nick?: string,
                         timestamp?: timestamp_us}
    message <New> {acc: jid, chat?: jid, jid?: jid, message?: Message}
    message <OwnRead> {acc: jid, id?: string, jid?: jid, timestamp?: int}
    message <Reactions> {acc: jid, id?: string, jid?: jid, reactions?: {string: Reaction},
                         timestamp?: int}
    message <Readers> {acc: jid, id?: string, jid?: jid, nick?: string, reader?: string,
                       real_jid?: string, timestamp?: timestamp_us}
    message <Removed> {acc: jid, jid: jid, timestamp: timestamp_us, id?: string}
    message <Retracted> {acc: jid, id?: string, jid?: jid, moderated_by?: string, reason?: string,
                         timestamp?: int}
    message <Status> {acc: jid, direct?: string, encryption?: string, error?: string,
                      fail_reason?: string, id?: string, jid?: jid, omemo_left_out?: [jid],
                      omemo_profiles?: [string], remote_status?: string, server_status?: string,
                      timestamp?: int}
    message <Tail> {acc: jid, id?: string, jid?: jid, thread?: string, timestamp?: int}
    message <UploadNeeded> {acc: jid, chat?: jid, id?: string, jid?: jid, path?: string,
                            timestamp?: int}

- `<Blocked>`: A message from a blocked sender was dropped.
- `<CatchupDone>`: A chat's catch-up finished. `reason` is `no-archive` (since 1.2.0) when the account, or the room, keeps no archive: its disco#info lists none, or the archive was refused as a service the server does not have (service-unavailable or feature-not-implemented, not of type wait); nothing was asked or bracketed, and the account's holes are taken back. With `jid` empty, the account's archive walk; since 1.1.9 also a call-tier client's (storage `call`), whose walk seals what it fetched for the main tier instead of filing it, `count` the messages it sealed, and the unlock tells each chat its sealed archive pages filed into with one of these.
- `<CatchupStarted>`: A chat's catch-up started. With `jid` empty, the account's archive walk, a call-tier client's too since 1.1.9 (see `CatchupDone`).
- `<ChatState>`: A contact's, a private message partner's or a room occupant's chat state (XEP-0085).
- `<Cleared>`: A chat's history was cleared.
- `<Confirmed>`: A pending send was confirmed; its stamp may have moved.
- `<Deleted>`: Since 1.2.0. Rows were deleted from this device's history (`message delete`), one event per call: a view drops each row of `ids`. Not told for a retraction (\<Retracted\>) or a cleared chat (\<Cleared\>).
- `<EditRefused>`: Since 1.2.9. A correction of ours (`message edit`) came back refused, and the row is back to what it said before it (told as \<Edited\> first). A host says so: the edit was not sent.
- `<Edited>`: A message was corrected.
- `<Expired>`: A message's XEP-0466 time is up (Message.expires_at; module `ephemeral`, since 1.1.9) while the installation setting `preserve_history` is off: its row is deleted from the store with its edits, reactions, votes and downloaded files. Handle it as `<Removed>` of `timestamp`: no row is left to draw. With the setting on (the default; after 1.1.9) no row is deleted: the end is told as `<Retracted>` instead and the row stays, retracted, with its `ttl` and `expires_at`.
- `<Mentioned>`: Someone mentioned us in a room we were not in: a XEP-0452 notification the room forwarded (it does so for an affiliated user who opted in by registering a nick, where its owner turned muc#roomconfig_forwardmentions on). The message itself comes with the room's history; this is what to show or jump to. Emitted since 1.2.0 (reserved at 0.9.9-alpha6), only from a room the account knows (joined, bookmarked or followed) and not while we are in it; a live XEP-0513 mention in a room we are in is the message's mentions_me, not this.
- `<New>`: A new message was stored.
- `<OwnRead>`: Our read watermark moved.
- `<Reactions>`: A message's reactions changed.
- `<Readers>`: Since 1.1.14. One reader of a room read further (a newer XEP-0333 displayed marker from them): their read point is now the message at `timestamp`. During a catch-up told once when it settles. The rows of ours it covered get `<Status>` with `remote_status` `read`.
- `<Removed>`: A row left the chat's history without a tombstone: the day's unreadable run (Message.unreadable `run`) moved to the stamp of a newer message that joined it, which comes next as `<New>`, or a placeholder row folded into that run, or (since 1.2.0) a Matrix placeholder whose late key showed a reaction or another event, no message. A view drops the row at `timestamp`. An MTProto secret chat's message deleted by the peer (DeleteMessages), by `message retract` or by its self-destruct timer is never told so: it is retracted (`<Retracted>`), what it said kept as its history.
- `<Retracted>`: A message was retracted. The row stays, reading as retracted (the host's "Message retracted"); with `preserve_history` on (the default since 1.1.3) what it said is kept as its revisions (`message revisions`, `Message.has_history`); off, nothing of it is. No message is ever removed by a retraction.
- `<Status>`: A message's send or receipt state changed.
- `<Tail>`: A chat's newest stamp.
- `<UploadNeeded>`: The host should upload a file itself (browser).

## muc

XEP-0045 group chats: join, leave, moderation, configuration and occupants.

    muc accept_invite {acc: jid, chat: jid, id?: string}        -> string
    muc affiliation {acc: jid, affiliation: string, jid: jid, target: jid, nick?: string,
                     reason?: string}   -> string
    muc answer_voice_request {acc: jid, allow: bool, jid: jid, nick: string, requester?: jid}
    muc assign_hat {acc: jid, jid: jid, uri: string, user: jid} -> string
    muc assigned_hats {acc: jid, jid: jid}                      -> [Hat]
    muc cancel_config {acc: jid, jid: jid}                      -> string
    muc create_hat {acc: jid, jid: jid, title: string, uri: string, hue?: double} -> string
    muc create_instant {acc: jid, jid: jid}                     -> string
    muc create_invite_link {acc: jid, jid: jid, expires?: int, reusable?: bool} -> string
    muc decline {acc: jid, jid: jid, to: jid, reason?: string}
    muc decline_invite {acc: jid, chat: jid, id?: string, reason?: string} -> string
    muc destroy_hat {acc: jid, jid: jid, uri: string}           -> string
    muc destroy_room {acc: jid, jid: jid, altRoom?: jid, password?: string, reason?: string} -> string
    muc direct_invite {acc: jid, jid: jid, to: jid, continue?: bool, password?: string,
                       reason?: string, thread?: string}
    muc discover_rooms {acc: jid, jid: jid}                     -> [dict]
    muc get_config {acc: jid, jid: jid}                         -> DataForm
    muc get_list {acc: jid, jid: jid, what: string}             -> [dict]
    muc get_registration {acc: jid, jid: jid}                   -> DataForm
    muc get_subject {acc: jid, jid: jid}                        -> string
    muc has_voice {acc: jid, jid: jid}                          -> bool
    muc hats {acc: jid, jid: jid}                               -> [Hat]
    muc invite {acc: jid, jid: jid, to: jid, reason?: string}
    muc invite_links {acc: jid, jid: jid}                       -> [MucInviteLink]
    muc is_joined {acc: jid, jid: jid}                          -> bool
    muc join {acc: jid, jid: jid, nick: string, history?: MucHistory, password?: string} -> MucJoined
    muc join_by_link {acc: jid, uri: string, nick?: string}     -> string
    muc kick {acc: jid, jid: jid, nick: string, reason?: string} -> string
    muc leave {acc: jid, jid: jid, status?: string}
    muc members {acc: jid, jid: jid}                            -> [MucMember]
    muc my_affiliation {acc: jid, jid: jid}                     -> string
    muc my_nick {acc: jid, jid: jid}                            -> string
    muc my_occupant_id {acc: jid, jid: jid}                     -> string
    muc my_role {acc: jid, jid: jid}                            -> string
    muc nick {acc: jid, jid: jid, nick: string}
    muc occupant {acc: jid, jid: jid, nick: string}             -> Occupant
    muc occupants {acc: jid, jid: jid}                          -> [Occupant]
    muc people {acc: jid, jid: jid}                             -> MucPeople
    muc person {acc: jid, jid: jid, occupant: jid, occupant_id?: string} -> MucPerson
    muc pm {acc: jid, body: string, jid: jid}
    muc request_voice {acc: jid, jid: jid}
    muc reserved_nick {acc: jid, jid: jid}                      -> string
    muc revoke_invite_link {acc: jid, jid: jid, token: string}  -> string
    muc role {acc: jid, jid: jid, nick: string, role: string, reason?: string} -> string
    muc room_info {acc: jid, jid: jid}                          -> MucRoomInfo
    muc rooms {acc: jid}                                        -> [string]
    muc say {acc: jid, body: string, jid: jid}
    muc search {acc: jid, jid: jid, text: string}               -> [MucFound]
    muc set_avatar {acc: jid, jid: jid, data?: base64, type?: string} -> string
    muc set_config {acc: jid, form: dict, jid: jid}             -> string
    muc set_registration {acc: jid, form: dict, jid: jid}       -> string
    muc status {acc: jid, jid: jid, show?: string, status?: string}
    muc subject {acc: jid, body: string, jid: jid}
    muc unassign_hat {acc: jid, jid: jid, uri: string, user: jid} -> string

    Hat = {title: string, uri: string, hue?: double, jid?: jid}
    MucInviteLink = {token: string, uri: string, creator?: string, expires_in?: int, uses_left?: int}
    MucHistory = {maxchars?: int, maxstanzas?: int, seconds?: int, since?: string}
    MucJoined = {jid: jid, nick: string}
    MucMember = {affiliation: string, jid: jid, nick?: string}
    Occupant = {caps: OccupantCaps, nick: string, affiliation?: string, hats?: [Hat], jid?: jid,
                occupant_id?: string, role?: string, show?: string, status?: string, ...}
    OccupantCaps = {ban: bool, grant_membership: bool, grant_voice: bool, kick: bool,
                    make_moderator: bool, revoke_membership: bool, revoke_voice: bool, ...}
    MucPeople = {groups: {string: int}, list: string, me: MucRoomCaps, people: [MucPerson]}
    MucRoomCaps = {destroy: bool, request_voice: bool}
    MucPerson = {affiliation: string, caps: OccupantCaps, group: string, jid: jid, key: string,
                 nick: string, occupant: jid, present: bool, role: string, self: bool,
                 keys?: OmemoMemberKeys, occupant_id?: string, show?: string, status?: string, ...}
    OmemoMemberKeys = {attention: bool, compromised: int, jid: jid, keys: int, reason: string,
                       trusted: int, undecided: int, untrusted: int}
    MucRoomInfo = {archived: bool, features: [string], fetched: bool, jid: jid, members_only: bool,
                   moderated: bool, moderation: bool, non_anonymous: bool, occupant_id: bool,
                   password_protected: bool, persistent: bool, public: bool, avatar_hash?: string,
                   contacts?: [jid], description?: string, form?: DataForm, lang?: string,
                   name?: string, occupants?: int}
    MucFound = {affiliation: string, jid: string, nick: string}

- `accept_invite`: Accept the group chat invite stored as a message (content type `invite`), named by its chat and id: the room is bookmarked with autojoin and the password the invite carried, so it is joined. The password is kept with the stored invite and is not in its content (`message` rows); the muc `<Invite>` event of the same invitation carries it, for a host that joins by hand. Accepting one declined earlier takes the decline back. Every invite to the room then reads `joined` and comes again as `message <Edited>`. Since 1.2.1 a join the room refuses for good (not a wait-type or passing condition) takes the bookmark back to what it was, none when accepting made it, and the invites read `pending` again. Does nothing for a row that is not an invite.
- `affiliation`: Set an occupant's affiliation in a room. Answers "" once the room has taken it (it used to answer the room's result stanza); a refusal is an error reply with the reason.
- `answer_voice_request`: Answer a \<VoiceRequest\> as a moderator (XEP-0045 §8.6): the request form goes back to the room with muc#request_allow, and on an approval the room gives the requester voice (their \<Presence\> then shows role participant).
- `assign_hat`: Put a XEP-0317 hat on someone in a room (its `assign` command), one hat at a time. Since 1.2.0. Runs the room's urn:xmpp:hats:commands:assign command with hats#jid and hats#uri; answers the room's note, "" when it gives none. ejabberd 26.09 lets the room's owners and admins.
- `assigned_hats`: Who wears which XEP-0317 hat in a room (its `list-assigned` command): one Hat per JID and hat, `jid` set. Since 1.2.0. Runs the room's urn:xmpp:hats:commands:list-assigned command; a refusal reaches the error in words.
- `cancel_config`: Cancel a room configuration in progress. Answers "" once the room has taken it (it used to answer the room's result stanza); a refusal is an error reply with the reason.
- `create_hat`: Make a XEP-0317 hat in a room, or change the title or hue of the one with that URI (its `create` command); the room's admins and owners may. Since 1.2.0. Runs the room's urn:xmpp:hats:commands:create command with hats#uri, hats#title and hats#hue; answers the room's note, "" when it gives none.
- `create_instant`: Create an instant room with the default configuration. Answers "" once the room has taken it (it used to answer the room's result stanza); a refusal is an error reply with the reason.
- `create_invite_link`: Make a XEP-0488 token invite to a room: the room (urn:xmpp:muc-token-invite:0) hands out a token that admits whoever presents it as the join's password, making them a member, and the answer is the xmpp: URI carrying it (xmpp:room@service?join;password=TOKEN), which any client can join by. Since 1.2.0. Sends \<request xmlns='urn:xmpp:muc-token-invite:0'/\> (counter 1 unless reusable, delay from expires); refused without a round trip by a room whose disco#info answered without the feature, and a refusal (forbidden: the room keeps links to its admins, or muc#roomconfig_allowinvites is off) reaches the error in words. Neither Prosody 13 nor ejabberd 26.09 hands tokens out yet.
- `decline`: Decline a room invitation.
- `decline_invite`: Turn down the group chat invite stored as a message, named by its chat and id. A relayed (XEP-0045) invite sends its inviter a decline through the room, addressed to the inviter as the room named it (since 1.2.0 an occupant JID is kept whole: before, its bare JID, the room's own, had the decline go to the room and reach nobody); a direct (XEP-0249) one has no decline to send and is only marked. The row reads `declined` (`message <Edited>`), unless that leaves a room's `room?join` chat holding nothing but declined invites -- a room never joined -- which is dropped whole (`chatlist <Remove>`). Does nothing for a row that is not an invite.
- `destroy_hat`: Remove a XEP-0317 hat from a room, and so from everyone who wore it (its `destroy` command). Since 1.2.0. Runs the room's urn:xmpp:hats:commands:destroy command with hats#uri; answers the room's note, "" when it gives none.
- `destroy_room`: Destroy a room we own. Answers "" once the room has taken it (it used to answer the room's result stanza); a refusal is an error reply with the reason. Since 1.2.2 a destroy the room took leaves the room (muc \<Destroyed\>, told once whether or not we were in it) and clears the autojoin of its bookmark, which is kept, so no sign-in creates the room again.
- `direct_invite`: Invite someone to a room directly (XEP-0249), not through the room: the invitee's client gets the room's JID and joins itself. The room grants nothing, so a members-only room also needs the invitee made a member (`affiliation`) or a mediated `invite`. Since 1.2.8 it carries a body for a client that knows no XEP-0249 ("\<account\> invites you to the room \<room\>", the reason after it in brackets, never the password), marked the XEP-0428 fallback for the invitation, so the archive and an offline store keep it and the invitee's client files it in the inviter's chat.
- `discover_rooms`: The rooms a MUC service lists.
- `get_config`: The room's owner configuration form.
- `get_list`: One of a room's affiliation or role lists, each item {jid nick role affiliation reason?}.
- `get_registration`: The room's registration form.
- `get_subject`: The room's subject.
- `has_voice`: Whether we have voice in the room.
- `hats`: The XEP-0317 hats a room has (its `list` command): the named roles beyond MUC's own it can put on an occupant. Since 1.2.0. Runs the room's urn:xmpp:hats:commands:list command (XEP-0050, executed and, where the room answers with a form, submitted); a refusal (the room has no hats, or keeps the list to its admins) reaches the error in words.
- `invite`: Invite a contact to a room (XEP-0045 7.8.2, mediated: a message to the room, which relays it). A refusal is \<InviteFailed\> (since 1.1.3). Into a members-only room the room itself adds the invitee as a member when an owner or admin invites (ejabberd, Prosody); a host that wants the grant regardless sets `affiliation` member first.
- `invite_links`: The XEP-0488 token invites to a room that the account may revoke (its own; a moderator's may be everyone's), each with what is left of its limits. Since 1.2.0. Sends \<tokens/\> and reads the room's listing.
- `is_joined`: Whether we are joined to the room.
- `join`: Join a room. Answers once the room has taken us in (its presence for us, status 110), or fails with the room's refusal as text, or when the room does not answer within 60 seconds (then an unavailable presence goes out and \<Error\> reports remote-server-timeout). Without `history`, a room whose archive was read here is asked for no history while it says it keeps an archive (urn:xmpp:mam:2 in its disco#info, this connection's or the last kept), the catch-up reading the absence from the archive; one that says it keeps none, or never said, is asked for the time since its newest stored message and five minutes more (since 1.2.0; before, every room read from its archive was joined with no history, and one that stopped archiving lost each absence). Before the presence the room is asked for our reserved nick (XEP-0045 7.12, disco#info node x-roomuser-item, once a session); a join whose nick the room refuses (conflict, or not-acceptable from a room that locks nicks down) goes once more under that reserved nick when the room named another, and answers with the nick it entered under (since 1.2.0). A join still unanswered when the stream is bound afresh (-autoreconnect, no resume) is written again on the new stream, so the room's answer comes to this session and not the dead one (since 1.2.0). The 60 seconds are a live stream's: a join asked while the link is down, or still unanswered when it goes, waits for the link as long as a request does (iq -offline-timeout), and with no limit while the host has suspended the session, and the room has its 60 seconds again on the stream that follows; the machine's sleep is not counted (since 1.2.2; before, a room joined while the link was down was given up as remote-server-timeout when the link came back after the minute). A roster contact's JID is refused before anything is written unless a bookmark names it, and a join whose disco#info answers with a user account (an account or PEP identity and no conference one) is given up, its presence taken back: either fails with "This is a contact, not a group chat" and \<Error\> not-acceptable, and the JID stays a contact for the session, its messages in its own chat (since 1.2.10; before, a join on a contact by mistake made it a room until a restart).
- `join_by_link`: Join the room a XEP-0488 token invite URI names (xmpp:room@service?join;password=TOKEN), presenting its token as the join's password. Answers the room's bare JID once the room has taken us in, as join does. Since 1.2.0. A join with the URI's password, so it works in any room the token is a password of; a room's \<expired-token/\> fails it with "The invite link has expired".
- `kick`: Kick an occupant (role none). Answers "" once the room has taken it (it used to answer the room's result stanza); a refusal is an error reply with the reason.
- `leave`: Leave a room.
- `members`: Everyone with an affiliation to the room: its owner, admin and member lists, asked together, one entry per JID. A list the room will not show us is left out; only when it refuses all three is it an error.
- `my_affiliation`: Our affiliation in the room.
- `my_nick`: Our nickname in the room.
- `my_occupant_id`: Our XEP-0421 occupant id in the room.
- `my_role`: Our role in the room.
- `nick`: Change our nickname in a room.
- `occupant`: One occupant of a room, by nick.
- `occupants`: The occupants of a room.
- `people`: Who to show for a room: everyone in it, then every member (owner, admin, member) who is not, already ordered and grouped. An occupant is matched to a member by the real JID its presence carries. The members are those a members-only, non-anonymous room lists once we are in (the same list as omemo room_status's member_list); elsewhere only those present are listed. A room we are not in answers `list` none and no people. \<PeopleChanged\> says when to read it again.
- `person`: One of a room's people (as `people` lists them, caps, module fields and all): who sent a message, named by the row's from_jid as `occupant` and its occupant_id. They are the occupant under that nick while their occupant id (where both have one) still agrees; else whoever is in the room under that occupant id, or under the real JID the room once vouched it for, under whatever nick they have now; else someone absent (`present` false, group `absent`), with the real JID the room ever vouched that id for and the nick they wrote under -- unlike the absent of `people`, whose `nick` is "". So a sender who left, or whose nick someone else has since taken, still comes back as themselves where the room vouches for occupant ids, and as just a nick where it does not. A room we are not in (or not in yet), or a hidden one, has nobody present, so its senders all come back absent, known by what is on file.
- `pm`: Send a private message to an occupant.
- `request_voice`: Ask the moderators for voice.
- `reserved_nick`: Our reserved nickname in a room, if any.
- `revoke_invite_link`: Withdraw a XEP-0488 token invite, so it admits no one more. Since 1.2.0. Sends \<revoke/\> with the token; an unknown one answers "No such invite link".
- `role`: Set an occupant's role in a room. Answers "" once the room has taken it (it used to answer the room's result stanza); a refusal is an error reply with the reason.
- `room_info`: What the room says it is and does, from its disco#info; `fetched` is false until it has answered (and for a room we are not in).
- `rooms`: The rooms we are joined to.
- `say`: Send a message to a room.
- `search`: The room's members found by name through XEP-0055 at the room's JID, for a room with members who have no presence (a gateway's group), so a mention picker can name someone not among the occupants. The room's search form is asked first and the text goes into its search field (`search`, else `nick`, else the first text field); a room that offers no search, or no text field, is an error. Rows in the room's order; a row with neither nick nor jid is left out.
- `set_avatar`: Set the room's avatar as its owner (XEP-0486: the PHOTO of the room's vCard), or remove it with no data. The rest of the room's vCard is kept. Answers "" once the room has stored it; the room then tells its occupants (a status 104 and a presence with the new hash), and our own copy is read back, so avatar \<Update\> follows.
- `set_config`: Submit the room's configuration form. Answers "" once the room has taken it (it used to answer the room's result stanza); a refusal is an error reply with the reason.
- `set_registration`: Submit the room's registration form. Answers "" once the room has taken it (it used to answer the room's result stanza); a refusal is an error reply with the reason.
- `status`: Send our presence to one room.
- `subject`: Set the room's subject.
- `unassign_hat`: Take a XEP-0317 hat off someone in a room (its `unassign` command). Since 1.2.0. Runs the room's urn:xmpp:hats:commands:unassign command with hats#jid and hats#uri; answers the room's note, "" when it gives none.

`Hat`: A XEP-0317 hat: a named role beyond MUC's own (a meeting's host, a class's teacher) that a room puts on occupants, shown as a badge. Read from occupants' presence since 1.2.0 (Occupant.hats) and listed by muc hats and assigned_hats. `hue`: Its colour as a XEP-0392 hue angle, 0 to 360; absent when the room gives none. `jid`: Who wears it, in muc assigned_hats only. `title`: What it is called. `uri`: What names the hat in its room.

`MucInviteLink`: One XEP-0488 token invite to a room (muc invite_links), since 1.2.0. `creator`: Who made it, as the room says; absent when it does not. `expires_in`: Seconds it is still accepted for (its `delay`); absent when it has no time limit. `token`: The token, what revoke_invite_link takes. `uri`: The xmpp: URI carrying it (xmpp:room@service?join;password=TOKEN). `uses_left`: How many more people it admits (its `counter`); absent when it has no count.

`MucHistory`: How much of a room's history to ask for on joining (XEP-0045 §7.2.13); every field is optional, and the room applies all that are given. `maxchars`: At most this many characters of history, counting the XML of each message; 0 asks for none. `maxstanzas`: At most this many messages. `seconds`: Only the messages of the last this many seconds. `since`: Only the messages since this XEP-0082 date and time, e.g. 2026-09-30T12:00:00Z.

`MucJoined`: A room we are now in. `jid`: The room's bare JID. `nick`: Our nick there, which the room may have changed from the one asked for.

`MucMember`: Someone with an affiliation to a room. `affiliation`: owner, admin or member. `jid`: Their bare JID. `nick`: The nick reserved for them, "" for none.

`Occupant`: One room occupant. `hats`: The XEP-0317 hats the occupant wears, as their presence says, only where the room advertises urn:xmpp:hats:0 (anywhere else a \<hats/\> is the occupant's own word and is dropped); absent when they wear none. Since 1.2.0 (reserved at 1.1.6). `occupant_id`: Their XEP-0421 occupant id, stable across nick changes; "" unless the room vouches for occupant ids (MucRoomInfo.occupant_id). `show`: `""` (available), `chat`, `away`, `xa`, `dnd`. `status`: Their own presence text.

`OccupantCaps`: What we may do to an occupant.

`MucPeople`: Who to show for a room, in the order to show them (muc people). `groups`: How many people each group has, groups with none left out. `list`: The member list's state, as OmemoRoomStatus.member_list: the absent are known only where it is `complete` or `partial`; `none` for a room we are not in or whose readers are not known (not members-only and non-anonymous). `me`: What we may do about the room itself. `people`: Everyone in the room, by group (moderator, participant, visitor, other) and by nick within it, then every member who is not, by JID.

`MucRoomCaps`: What we may do about a room itself (MucPeople.me), as OccupantCaps is about one occupant. `destroy`: We own the room: destroy_room. `request_voice`: We are a visitor: request_voice.

`MucPerson`: Someone to show for a room (muc people, muc person): an occupant, as `occupants` gives one, or someone not in the room -- a member, or (muc person) a sender who left. Modules may add fields; OMEMO adds `keys`. `affiliation`: owner, admin, member, none (or "" where the room said none). `caps`: What we may do to them, as for an occupant; all false for ourselves and the absent. `group`: `moderator`, `participant`, `visitor`, `other` (no role yet) or `absent` (a member not in the room). `jid`: Their bare real JID, "" where the room shows none. `key`: The same for one person across reads: their bare real JID, or `nick:<nick>` where the room shows none (or another of their nicks has it already; for an absent sender of muc person, the nick they wrote under). `keys`: Their OMEMO keys as room_status counts them, for a member of a room that can use OMEMO; {} for anyone else, ourselves included. `nick`: Their nick; "" for the absent of `people`, the nick they wrote under for an absent sender of `person`. `occupant`: room/nick, "" for the absent. `occupant_id`: As Occupant.occupant_id; "" for the absent. `present`: Whether they are in the room. `role`: moderator, participant, visitor, or none (the absent). `self`: Whether this is us. `show`: As Occupant.show; "" for the absent. `status`: As Occupant.status; "" for the absent.

`OmemoMemberKeys`: One member's keys as a room message sees them (OmemoRoomStatus.members, MucPerson.keys): the keys of the devices still on their device list, counted by trust, and whether they need the user's attention. `attention`: A send leaves them out, or a key of theirs changed: the last one left them out (`reason`), none of their devices would be encrypted to (no key known, all distrusted, or undecided ones that blind trust does not cover), an undecided key would not be encrypted to (blind trust off, or beside a verified one), or a key is compromised. `compromised`: How many of the keys are compromised. `jid`: The member's bare JID. `keys`: How many keys: devices on their list whose key is known. `reason`: Why the last send left them out (OmemoUnreachableMember.reason), or, when it reached no other member, why they stopped it; "" when it did not. `trusted`: How many of the keys are trusted. `undecided`: How many of the keys are undecided. `untrusted`: How many of the keys are untrusted.

`MucRoomInfo`: What a room says it is and does: its disco#info (XEP-0045 §6.4), read into flags, with its muc#roominfo form. Asked on joining and again when the room reports a configuration change. Whether a room can carry OMEMO is members_only and non_anonymous, with `members` for who is in it. `archived`: urn:xmpp:mam:2: the room keeps its own archive. `avatar_hash`: muc#roominfo_avatarhash (XEP-0486): the SHA-1 of the room's avatar, "" for none or when unsaid. `contacts`: muc#roominfo_contactjid: who to contact about the room. `description`: muc#roominfo_description. `features`: Every feature the room advertises, sorted. `fetched`: Whether the room has answered; until it has, every flag is false and every list empty. `form`: The whole muc#roominfo form, when the room sent one. `jid`: The room's bare JID. `lang`: muc#roominfo_lang: the room's language. `members_only`: muc_membersonly: only members may enter. `moderated`: muc_moderated: only occupants with voice may speak. `moderation`: urn:xmpp:message-moderate:1 or :0 (XEP-0425): a moderator may retract messages (`message moderate`). `name`: The room's name, from its conference identity. `non_anonymous`: muc_nonanonymous: every occupant sees every occupant's real JID. `occupant_id`: urn:xmpp:occupant-id:0 (XEP-0421): the room stamps each occupant's stable id, and only then are occupant ids taken at all (Occupant.occupant_id, a message's author). `occupants`: muc#roominfo_occupants: how many are in the room, when it says; null when not. `password_protected`: muc_passwordprotected: entering takes a password. `persistent`: muc_persistent: the room outlives its last occupant. `public`: muc_public: the service lists the room.

`MucFound`: Since 1.2.0: a room member found by muc search. `affiliation`: The row's affiliation field (owner, admin, member, none), "" when the room gave none. `jid`: The row's JID made bare, "" when the room gave none. `nick`: The row's nick field: the name to mention them by in the room, "" when the room gave none.

Events:

    muc <AffiliationChanged> {acc: jid, affiliation?: string, jid?: jid, target?: jid}
    muc <Banned> {acc: jid, actor?: string, jid?: jid, nick?: string, reason?: string}
    muc <ConfigChanged> {acc: jid, codes?: [int], jid?: jid}
    muc <Decline> {acc: jid, from?: jid, jid?: jid, reason?: string}
    muc <Destroyed> {acc: jid, altRoom?: jid, jid?: jid, reason?: string}
    muc <Error> {acc: jid, error?: string, jid?: jid, stanza?: string}
    muc <Gone> {acc: jid, error: string, jid: jid}
    muc <Invite> {acc: jid, continue?: string, from?: jid, jid?: jid, password?: string,
                  reason?: string, request?: bool}
    muc <InviteFailed> {acc: jid, error: string, jid: jid, text: string, to: jid}
    muc <Joined> {acc: jid, jid?: jid, nick?: string}
    muc <Joining> {acc: jid, jid?: jid}
    muc <Kicked> {acc: jid, actor?: string, jid?: jid, nick?: string, reason?: string}
    muc <Left> {acc: jid, codes?: [int], failed?: bool, involuntary?: bool, jid?: jid, nick?: string}
    muc <NickChanged> {acc: jid, jid?: jid, newNick?: string, oldNick?: string, self?: bool}
    muc <PeopleChanged> {acc: jid, jid?: jid}
    muc <Presence> {acc: jid, jid?: jid, nick?: string, occupant?: Occupant}
    muc <RoomCreated> {acc: jid, jid?: jid}
    muc <RoomInfo> {acc: jid, info?: MucRoomInfo, jid?: jid}
    muc <Subject> {acc: jid, jid?: jid, nick?: string, subject?: string}
    muc <Unavailable> {acc: jid, codes?: [int], jid?: jid, nick?: string, occupant?: Occupant,
                       reason?: string}
    muc <VoiceRequest> {acc: jid, form?: DataForm, from?: jid, jid?: jid, nick?: string}

- `<AffiliationChanged>`: An affiliation changed, as the room said in a message rather than a presence: ours while we were out of it (status 101), or, in a room we are in, someone's who is not in it (the room's notice from its bare JID). An occupant's own change comes as its \<Presence\>.
- `<Banned>`: Someone was banned.
- `<ConfigChanged>`: The room's configuration changed.
- `<Decline>`: An invitation was declined.
- `<Destroyed>`: The room was destroyed (XEP-0045 10.9), and we are out of it; a room destroyed with an alternate venue (a gateway's group that moved, as a Telegram group upgraded to a supergroup) names it in altRoom. The room is not rejoined; the alternate is joined by its own bookmark or by the host. Since 1.2.2 the room's bookmark has its autojoin cleared (the bookmark itself is kept, for the host to remove or keep), so no later sign-in joins the room and so creates it again; and our own `destroy_room` tells it once on the room's answer as well, for a room we were not in or one that sent no \<destroy/\> presence. Since 1.2.7 it is followed by bookmarks \<RoomState\> with the room no longer `joined`, and the chat list's row told again (ChatEntry.room_state); the library drops the room's state as it does on \<Left\>, which a destroy does not send.
- `<Error>`: A room error.
- `<Gone>`: A room the library would have joined by itself (a bookmark's autojoin: at sign-in, after a fresh stream or a removal, or turned on by another device) was not joined: its disco#info answered item-not-found or gone, and a join presence would have created it again, empty and with the server's defaults (a destroyed room whose bookmark was left behind). The join is answered as failed and \<Error\> follows with the same condition; the bookmark is left as it is, for the host to show the room as gone and offer to remove it. A join the host asks for (`muc join`, `bookmarks force_join`, `bookmarks item` turning autojoin on) still creates a room that is not there.
- `<Invite>`: An invitation to a room: mediated (XEP-0045, relayed by a room we know or one the stranger rule admits) or direct (XEP-0249, from a contact). Since 1.0.0-beta2 the invite is also stored as a message (content type `invite`): in the inviter's chat for a direct one, in `room?join` for a relayed one, where it counts as a mention. Answer the stored message with `muc accept_invite` / `muc decline_invite`; this event stays for hosts that act on it directly (`muc join` / `muc decline`).
- `<InviteFailed>`: The room refused a mediated invitation of ours (`invite`): its error message, matched by the invitation's id. A room lets owners and admins invite, and others only where its configuration allows (ejabberd: not-allowed, "Invitations are not allowed in this conference"). Nothing comes for an invitation the room relayed, which is the usual case.
- `<Joined>`: We joined a room.
- `<Joining>`: We are joining a room.
- `<Kicked>`: Someone was kicked.
- `<Left>`: We left a room. Since 1.2.8 also a join that ended without \<Joined\> after the room had told some of its occupants (\<Presence\>): `failed` true, so a host that keeps a roster from the events drops them; bookmarks does not rejoin on it.
- `<NickChanged>`: A nick changed.
- `<PeopleChanged>`: What `people` answers for the room changed (someone came, left, changed nick, role or affiliation, a member's keys or the member list moved): read it again. Once per burst, so a join is one event.
- `<Presence>`: An occupant's presence.
- `<RoomCreated>`: We created a room.
- `<RoomInfo>`: The room described itself (on joining, and after it reported a configuration change): room_info's answer, now.
- `<Subject>`: The subject changed.
- `<Unavailable>`: An occupant left.
- `<VoiceRequest>`: Someone asks for voice.

## mucsub

ejabberd's MUC/Sub (urn:xmpp:mucsub:0, https://docs.ejabberd.im/developer/xmpp-clients-bots/extensions/muc-sub/): a user subscribes to a room and is sent its messages without joining it (no presence), so the room's messages reach the user's own archive and push, which is what always-on groups need on ejabberd. The subscriptions are kept in the account's store and reconciled with the server's list after each connect's domain walk; a room's events are believed only from a room in that list, and its messages are filed as the room's as if joined.

    mucsub subscribe {acc: jid, jid: jid, nick: string, events?: [string], password?: string} -> string
    mucsub subscribe_user {acc: jid, jid: jid, nick: string, user_jid: jid} -> string
    mucsub subscribed {acc: jid, jid: jid}                      -> bool
    mucsub subscribers {acc: jid, jid: jid}                     -> [MucSubscriber]
    mucsub subscriptions {acc: jid}                             -> [MucSubscription]
    mucsub supported {acc: jid, jid: jid}                       -> bool
    mucsub unsubscribe {acc: jid, jid: jid}                     -> string
    mucsub unsubscribe_user {acc: jid, jid: jid, user_jid: jid} -> string

    MucSubscriber = {events: [string], jid: jid, nick: string}
    MucSubscription = {events: [string], jid: jid, nick: string}

- `subscribe`: Subscribe to a room: its events are sent to the account without a join. Answers once the room has accepted; \<Subscribed\> says which events it took.
- `subscribe_user`: A room admin's form: subscribe another user to the room, to the default events.
- `subscribed`: Whether the room is among the account's stored subscriptions.
- `subscribers`: A room's subscribers, which its admins may read.
- `subscriptions`: The account's subscriptions, after asking every MUC/Sub conference service of the account's domain; their answer replaces the stored rows on those services (a room on another domain's service stays as stored). With no such service known yet, the stored rows.
- `supported`: Whether the room, or a conference service, advertises urn:xmpp:mucsub:0 in its disco#info: a service from the domain walk and a room muc has asked are answered from what they said, anything else is asked.
- `unsubscribe`: Unsubscribe from a room.
- `unsubscribe_user`: A room admin's form: unsubscribe another user from the room.

Internal, the modules' own plumbing rather than an API: `nick`, `rooms`.

`MucSubscriber`: One subscriber of a room (MUC/Sub). `events`: The event nodes, by their last part: presence, messages, affiliations, subscribers, config, subject, system. `jid`: The subscriber's bare JID; since 1.2.1 "" in a room that names its subscribers by nick alone (a semi-anonymous room, to a non-moderator). `nick`: The nick of the subscription.

`MucSubscription`: One of the account's MUC/Sub subscriptions. `events`: The event nodes, by their last part: presence, messages, affiliations, subscribers, config, subject, system. `jid`: The room's bare JID. `nick`: The nick of the subscription.

Events:

    mucsub <Changed> {acc: jid, jid: jid}
    mucsub <Subscribed> {acc: jid, events: [string], jid: jid, nick: string}
    mucsub <SubscriberChanged> {acc: jid, jid: jid, nick: string, subscribed: bool, user_jid: jid}
    mucsub <Unsubscribed> {acc: jid, jid: jid, reason: string}

- `<Changed>`: A stored subscription was added, replaced (the reconcile with the server's list) or dropped, whatever the cause; one event for a listener that only re-reads the room (chatlist).
- `<Subscribed>`: The account is subscribed to a room: by `subscribe`, or found on the server's list (another device subscribed).
- `<SubscriberChanged>`: Someone subscribed to or unsubscribed from a room we follow on its subscribers node.
- `<Unsubscribed>`: The account is no longer subscribed to a room.

## mam

XEP-0313 message archive queries and the archive's capabilities; XEP-0441 archiving preferences (`prefs`, `set_prefs`, implemented since 1.1.9).

    mam discover_fields {acc: jid, to?: jid}                    -> string
    mam form_fields {acc: jid, to?: jid}                        -> [string]
    mam fulltext_supported {acc: jid, chat?: jid}               -> bool
    mam metadata {acc: jid, to?: jid}                           -> MamMetadataReply
    mam prefs {acc: jid}                                        -> MamPrefs
    mam query {acc: jid, after?: string, before?: string, end?: string, field-var?: string,
               fulltext?: string, max?: int, start?: string, to?: jid, with?: string}   -> MamQueryReply
    mam set_prefs {acc: jid, default: MamDefault, always?: [jid], never?: [jid]} -> MamPrefs

    MamMetadataReply = {end_timestamp?: int, start_timestamp?: int, ...}
    MamPrefs = {always: [jid], default: MamDefault, never: [jid]}
    MamDefault = "always" | "never" | "roster"
    MamQueryReply = {complete?: bool, count?: string, messages?: [string], ...}

- `discover_fields`: Discover the archive's search form fields.
- `form_fields`: The archive's search form fields. A refusal is an error reply with the server's text, or else its condition (it used to answer an empty list).
- `fulltext_supported`: Whether a chat's archive offers full-text search. A refused form request is an error reply with the server's text, or else its condition, and is not remembered (it used to answer false).
- `metadata`: The archive's first and last stamps (XEP-0313 metadata); an empty archive answers every field empty. A refusal is an error reply with the server's text, or else its condition (it used to be a reply with error set).
- `prefs`: The account's archiving preferences, asked of its archive (XEP-0441: an IQ get of \<prefs xmlns='urn:xmpp:mam:2'/\>); a server that does not let them be configured answers feature-not-implemented. Implemented since 1.1.9.
- `query`: Query the archive directly.
- `set_prefs`: Set the account's archiving preferences (XEP-0441: an IQ set of \<prefs/\>, the lists replaced whole; implemented since 1.1.9); answers what the archive then holds (its echo, else what was set when its result is empty), or the server's error text. A JID in both lists, or a full JID, is refused before anything is sent. For an archive-off privacy switch: default `never`, the lists passed back as `prefs` answered them; with `never` the server archives nothing new, so other devices and a new sign-in no longer catch up on what they missed.

`MamMetadataReply`: A reply or event object; fields not listed arrive as strings.

`MamPrefs`: The account's archiving preferences, as its archive answers them (XEP-0441 \<prefs xmlns='urn:xmpp:mam:2'/\>; `mam prefs`, `mam set_prefs`, since 1.1.9). `always`: Bare JIDs whose messages are always archived. `default`: What is archived for a JID neither list names. `never`: Bare JIDs whose messages are never archived.

`MamDefault`: Which messages the account's archive keeps when neither of its lists names the JID (XEP-0441 MAM Preferences, since 1.1.9): `always`, `never`, or `roster` (only those with a roster contact).

`MamQueryReply`: A reply or event object; fields not listed arrive as strings. `count`: The archive's RSM \<count/\> for the query (XEP-0059 §2.6), '' when it gave none; since 1.2.1.

Events:

    mam <QueryEnd> {acc: jid, id?: string}

- `<QueryEnd>`: An archive query finished.

## notify

Per-chat notification policy as the notification layer reads it.

    notify get {acc: jid, chat: jid}                            -> NotifyGetReply
    notify set {acc: jid, chat: jid, muted: string, until?: string} -> string

    NotifyGetReply = {mentions?: bool, muted?: bool, ...}

Which message alerts, first that speaks wins: a policy set for the chat (notify set, chats mute/unmute, synced by chatsync); for a room, its bookmark's XEP-0492 setting for this client's identity (always, on-mention, never: never silences mentions too); the default of the chat's kind (a room muted with mentions on, a 1:1 chat unmuted).

- `get`: A chat's notification policy: muted and mentions.
- `set`: Set a chat's notification policy.

`NotifyGetReply`: A reply or event object; fields not listed arrive as strings.

Events:

    notify <MissedCall> {acc: jid, jid: jid, reason: string, sid: string, timestamp: timestamp_us,
                         video: bool, nick?: string}
    notify <Notify> {acc: jid, body?: string, id?: string, jid?: jid, mention?: bool,
                     message_id?: string, nick?: string, server_id?: string, silent?: bool,
                     timestamp?: int, unread?: int}
    notify <Sealed> {acc: jid, chat: jid, encrypted: bool, kind: string, silent: bool,
                     timestamp: timestamp_us, id?: string, nick?: string, server_id?: string}
    notify <SealedRead> {acc: jid, chat: jid, timestamp: timestamp_us}
    notify <Settings> {acc: jid, jid?: jid, mentions?: bool, muted?: bool, until?: string}

- `<MissedCall>`: A call nobody here answered: the caller gave up, it rang out, or it was turned away because another call was up. By the chat's mute like a message (`notify get`), at once, with no read state to cancel it; a call declined here or taken by another device of ours is not missed.
- `<Notify>`: Something the user should be notified of. Never for a chat being looked at (chats looking): not when the message arrives, not when its held alert fires, not for a catch-up.
- `<Sealed>`: A message came while the main tier was closed (storage `call`), and the call tier kept it sealed for the main tier without reading it: who wrote, never what. Emitted for a message with a body or an encrypted payload from someone else (a 1:1, a room's private message, a room's message); never for our own sends' copies, receipts, markers, chat states or pubsub events. Names, mutes, mention rules and the roster live in the shut main tier, so they are the host's to apply from what it keeps itself: it is emitted for strangers too, whatever `messages_from_strangers` says (the full client applies that rule at the replay), so a host that tells the user should check the sender against its own copy of the roster; the message reaches the history, with its own notifications as a full client decides them, once the main tier opens again.
- `<SealedRead>`: While the main tier is closed (storage `call`), the call tier saw that the person read or wrote a chat on another device of theirs: a copy of our own send to it (a XEP-0280 sent carbon with a body, an encrypted payload or a XEP-0333 \<displayed/\> marker), or our XEP-0490 read position for it, live or found moved when the node is fetched at a fresh session (against the last fetch, or at the first one against what the full client read of the node as the main tier closed, the items it did not apply included, so a read its stream never heard is told too; a point for a chat the node had none for counts as moved). The read watermark and the message it names are in the shut main tier, so this moves nothing here (the replay at the next unlock does, with `message <OwnRead>`); it tells a host that told of the chat's sealed messages (`<Sealed>`) to withdraw that notice now, as `message <OwnRead>` would. Never for a receipt, a chat state, a room's echo of our own message or anyone else's stanza.
- `<Settings>`: A chat's notification policy changed.

## omemo

OMEMO encryption: per-chat switch, devices, trust and fingerprints.

    omemo accept_identity {acc: jid, device: int, jid: jid, fingerprint?: string} -> string
    omemo account_jid {acc: jid}                                -> string
    omemo apply_trust_uri {acc: jid, uri: string}               -> [int]
    omemo auto_trust {acc: jid}                                 -> bool
    omemo blind_trust {acc: jid}                                -> bool
    omemo chat_state {acc: jid, jid: jid}                       -> OmemoChatState
    omemo device_id {acc: jid}                                  -> int
    omemo device_label {acc: jid, device: int, jid: jid}        -> string
    omemo device_list {acc: jid, jid: jid}                      -> [int]
    omemo find_key {acc: jid, fingerprint: string}              -> [OmemoTrust]
    omemo forget_inactive {acc: jid, jid: jid}                  -> int
    omemo is_enabled {acc: jid, jid: jid}                       -> bool
    omemo mode {acc: jid, jid: jid}                             -> OmemoMode
    omemo own_devices {acc: jid}                                -> [OmemoOwnDevice]
    omemo own_fingerprint {acc: jid}                            -> string
    omemo prepare_chat {acc: jid, jid: jid}                     -> string
    omemo pull {acc: jid, event: string, jid?: jid}             -> string
    omemo reset_sessions {acc: jid, jid: jid}                   -> int
    omemo room_status {acc: jid, jid: jid}                      -> OmemoRoomStatus
    omemo set_auto_trust {acc: jid, enabled: bool}              -> string
    omemo set_blind_trust {acc: jid, value: bool}               -> bool
    omemo set_device_label {acc: jid, label?: string}           -> string
    omemo set_enabled {acc: jid, jid: jid, value: bool}         -> bool
    omemo set_mode {acc: jid, jid: jid, mode: OmemoMode}        -> string
    omemo trust {acc: jid, device: int, jid: jid, state: string, blind?: bool} -> string
    omemo trust_list {acc: jid, jid: jid}                       -> [OmemoTrust]
    omemo trust_uri {acc: jid, jid?: jid}                       -> string
    omemo wipe_own_device {acc: jid, device: int, profile?: string} -> OmemoWipe
    omemo wipe_own_devices {acc: jid, include_self?: bool, profile?: string} -> OmemoWipe

    OmemoChatState = {enabled: bool, explicit: bool, jid: jid, legacy_jids: [jid],
                      peer_supports: string, profiles: [string], reason: string}
    OmemoTrust = {active: bool, device: int, downgrade?: bool, fingerprint?: string,
                  first_seen?: timestamp_s, jid?: jid, label?: string, last_active?: timestamp_s,
                  new_fingerprint?: string, pending?: string, profiles?: [string], trust?: string,
                  verified?: bool, ...}
    OmemoMode = "legacy" | "modern" | "auto"
    OmemoOwnDevice = {bundles: [string], device: int, fingerprint: string, label: string,
                      last_active: timestamp_s, lists: [string], this: bool, trust: string}
    OmemoRoomStatus = {attention: int, eligible: bool, enabled: bool, jid: jid, member_list: string,
                       members: [OmemoMemberKeys], offered: bool, profile: string,
                       reasons: [string], unreachable: [OmemoUnreachableMember],
                       unreachable_sent: bool}
    OmemoUnreachableMember = {jid: jid, reason: string}
    OmemoWipe = {device: int, ok: bool, renewed: bool, results: [OmemoWipeRow]}
    OmemoWipeRow = {bundle: string, device: int, list: string, profile: string, this: bool}

- `accept_identity`: Accept a device's new identity key: forget the old key and session and start over, undecided (untrusted if the user had refused the device). Since 1.0.0-beta4 the acceptance goes to the account's other devices (pte_seal), which accept the same key when they see the device claim it.
- `account_jid`: The bare JID this OMEMO store belongs to.
- `apply_trust_uri`: Apply a scanned XEP-0434 Trust Message URI, once the user confirmed it (XEP-0434 §8.1.1: a trust decision from a URI is the user's): each key it trusts becomes verified, each it distrusts untrusted, for the JID it names; with auto_trust on, the decisions then go out as XEP-0450 trust messages. Answers the device ids whose trust changed. Reserved in the API at 1.1.6, implemented since 1.2.0: a key no device of the JID holds yet is kept and applied when that device first comes; each trust is `trust`'s, so with auto_trust on it goes out as a trust message. Errors: {OMEMO NOT_READY}, {OMEMO BAD_URI} for a URI that is not a Trust Message URI, names no JID or carries keys of another encryption than urn:xmpp:omemo:2.
- `auto_trust`: Whether automatic trust management is on for the account: XEP-0450 Automatic Trust Management over XEP-0434 Trust Messages, where a device the user authenticates by hand has the decision sent (OMEMO-encrypted, urn:xmpp:tm:1 with urn:xmpp:atm:1) to the user's other devices and to the device's owner, and trust messages from authenticated senders are applied to the trust store. Reserved in the API at 0.9.9-alpha6, implemented since 1.2.0 (0 unless set_auto_trust turned it on). Keys are OMEMO 2's: a device known under OMEMO 0.3 alone takes no part, by design (a 0.3 message carries no SCE envelope). A trust message from a device the user has not authenticated is kept and acted on once it is; one from a contact's device counts for that contact's own keys alone; one naming a key no device holds yet is applied when that device first comes. Since 1.3.0 a trust message the archive kept is read by the catch-up with the same rules, each stanza once. Since 1.3.0 urn:xmpp:tm:1 and urn:xmpp:atm:1 are advertised in the account's disco#info (its caps ver) while it is on. Until 2026-10-07 the module `autotrust`'s `enabled`.
- `blind_trust`: Whether Blind Trust Before Verification is on.
- `chat_state`: Whether a chat (or a room, by its bare JID) is encrypted, whether that is the user's choice, and why: is_enabled with its reason. With no choice of the user's a 1:1 chat follows the peer: on when it announces an OMEMO device (or has had one on record here) and while its lists are still to come, off when it announces none.
- `device_id`: Our own OMEMO device id, or 0 while the account has no OMEMO identity yet (0 is never a device id: XEP-0384's are 1 to 2^31-1). An identity kept in the account's store answers from the start. A new account (or a backup import, which makes a new device) makes its identity only once both of our own device lists have answered, so that its device id is on neither; that can be after message \<CatchupDone\>, and omemo \<IdentityReady\> says when it is there.
- `device_label`: The label of one device: a peer device's from its OMEMO 2 device list, verified against the identity key pinned for it ("" when it has none, the signature fails or no key is known yet); this device's own, the one set_device_label keeps (the client's name when none was set).
- `device_list`: A peer's devices as known this connection.
- `find_key`: Every device on record, of any JID, whose identity key is this fingerprint, as trust_list rows (usually one; none for a key no device holds, or before the account has an identity). What a host joins a row's `sender_fp` with where the chat's own trust_list cannot hold the key: a room's private message (its chat is room/nick, but the message was read with the occupant's real JID's sessions and its key is that JID's), or a room message from someone no longer among its members. The row's `jid` is the trust_list (and the `trust` call) to follow; it is not told as an event, so a host asks again when a list it follows does not hold the key.
- `forget_inactive`: Delete the keys, sessions and trust rows of every device of a JID that no device list names any more ("Clear inactive devices"); answers how many. Nothing is sent to the server, and this device is never one.
- `is_enabled`: Whether OMEMO is on for a chat: the user's choice when they made one (set_enabled), else on when the peer announces an OMEMO device (or has had one on record here) or its lists are still to come, and off when every list is known and empty (a contact without OMEMO, a gateway's transport JID), so a message to it goes out in the clear instead of failing. For a room's bare JID: whether the room is eligible (members-only and non-anonymous, see OmemoRoomStatus) and not switched off. chat_state says why.
- `mode`: The chat's OMEMO mode, auto until set_mode chose another: legacy, modern or auto (OmemoMode). A room's is kept under its bare JID.
- `own_devices`: Every identity our account has published, read from the server now: each device id on our OMEMO 0.3 or OMEMO 2 device list or with a bundle under either, and this device. Fails when a device list or bundle node cannot be read (anything but its absence).
- `own_fingerprint`: Our own identity key fingerprint, hex; empty while the account has no OMEMO identity yet (see device_id and \<IdentityReady\>).
- `prepare_chat`: Warm a peer's device lists and bundles so the first encrypt is a cache hit.
- `pull`: Re-emit an OMEMO event (\<TrustList\>, \<Enabled\>, \<ChatState\>, \<BlindTrust\>, \<RoomStatus\>, \<NewDevice\>) for a late listener; `jid` is the chat's, or the room's for \<RoomStatus\>. \<NewDevice\> is re-emitted for every device still waiting for the user (undecided and not taken by blind trust), of `jid` alone when it is given, of every JID (our own account's included) when it is not. Since 1.2.0, a pull while the session's read of the account's trust list (urn:tacky:omemo-trust:0) is still out -- at a start, from the account's `connected` -- is answered once that read is in, or after 20 seconds at most, so a device our other device decided about while this one was away is not told; one while no session is up or coming up, or once the read is in, is answered at once.
- `reset_sessions`: Re-key every device of a peer and answer how many.
- `room_status`: What OMEMO can do in a room: whether it can be used and why not, whether it is on, who a message is encrypted to, the version the last one went under and who stopped the last one that failed. An error for a JID that is no room JID.
- `set_auto_trust`: Turn automatic trust management (see auto_trust) on or off for the account (kept in its store). Reserved in the API at 0.9.9-alpha6, implemented since 1.2.0; turning it on acts on the trust messages kept from devices authenticated meanwhile. Until 2026-10-07 the module `autotrust`'s `set_enabled`.
- `set_blind_trust`: Turn Blind Trust Before Verification on or off.
- `set_device_label`: Name this device in the device list; empty goes back to the client's name. Kept in the account's settings and published on our OMEMO 2 device list, signed with this device's identity key (only that list carries labels), once the list has been read this connection.
- `set_enabled`: Turn OMEMO on or off for a chat, or for a room by its bare JID: the user's choice, kept, and always above the default. Switched on for a peer with no device, a send fails closed rather than going out in the clear. Turning it on for a room that is not eligible is an error naming the reasons (OmemoRoomStatus.reasons), and changes nothing; turning it off is always taken. Since 1.0.0-beta4 the choice goes to the account's other devices (pte_seal), and one made there arrives as \<Enabled\> and \<ChatState\>.
- `set_mode`: Choose the chat's OMEMO mode (OmemoMode): auto ("Prefer OMEMO 2": both versions, each device under the newest it speaks; the default), modern ("Require OMEMO 2": OMEMO 2 with XEP-0420 only; devices on the legacy list alone are not reached) or legacy ("OMEMO 0.3 only", for debugging). Whether the chat is encrypted at all is set_enabled ("No encryption" is set_enabled 0). Kept in the account's settings per chat, a room under its bare JID; another mode is refused ({OMEMO BAD_ARGS}). It decides what is sent, never what is read. Since 1.0.0-beta4 the mode goes to the account's other devices (pte_seal), and one set there arrives as \<ChatState\>.
- `trust`: Set a device's trust: undecided, trusted or untrusted. trusted alone is the user's own verification (OmemoTrust's verified); with blind 1, the device is trusted without being verified (blind trust for that one device, the new-device prompt's "Blind trust"), and does not end blind trust for that JID's other devices as a verified one does. untrusted is the prompt's "Decline". A device listed whose key is not in yet cannot be trusted, blind or not ({OMEMO TRUST_NO_KEY}): the key would be one the user was never shown; untrusted is kept for it (OmemoTrust's pending) and becomes its trust when the key comes, and undecided takes that back. Since 1.0.0-beta4 the decision (not a blind one) goes to the account's other devices bound to the device's key (pte_seal), and applies there to that key alone; one made there arrives as \<TrustChanged\> and \<TrustList\>. Since 1.2.5 a blind trust of a device that was verified (Verified moved to the prompt's "Accepted") goes too, as the verification taken back: on the other devices a device they trust stays trusted but is no longer verified (OmemoTrust's verified false, \<TrustList\>), one they do not trust becomes undecided, never trusted; and a decision equal to the one last synced goes again when the device's trust moved since, so Verified, Accepted, Verified reaches the other devices at every step.
- `trust_list`: Every device of a peer with its trust and fingerprints. For a room's bare JID, every device of every member (OmemoRoomStatus.members; our own devices are our account's list), each row's `jid` naming its member; trust is set per device with `trust` and the member's JID, as in a 1:1 chat.
- `trust_uri`: A XEP-0434 Trust Message URI (xmpp:JID?trust-message;encryption=urn:xmpp:omemo:2;trust=HEX;...;distrust=HEX;...) naming the OMEMO 2 keys of jid the account trusts and distrusts, for the host to show as a QR code: XEP-0450's initial authentication, scanned by the user's other device or by the contact. Reserved in the API at 1.1.6, implemented since 1.2.0: the keys are the OMEMO 2 identities of the JID's devices the user verified (trust; for the account's own, this device's first) and refused (distrust). Errors: {OMEMO NOT_READY}, {OMEMO NO_DEVICES} when no OMEMO 2 key of the JID is authenticated or distrusted here.
- `wipe_own_device`: Wipe one of our published identities: take the device off our device list and delete its bundle, under one OMEMO version or both. Nothing is wiped on its own; this is the user's call (own_devices shows what there is). Read from the server first, so the reply comes once it has answered; refused, with nothing changed, while another wipe runs, before the identity exists, or for a device none of our lists names and with no bundle under the versions given. Wiping this device (under either version, both of which it speaks) is a reinstall: its identity is replaced by a fresh one under a new device id, published at once on both lists, the old id taken off both (`renewed`, \<IdentityReady\>). Another client still running under a wiped id puts itself back when it next connects.
- `wipe_own_devices`: Wipe every identity our account has published under one OMEMO version or both (the default): each device on our lists or with a bundle is taken off them and its bundle deleted, as wipe_own_device does one. This device is kept unless `include_self`, when it is renewed as wipe_own_device says.

`OmemoChatState`: Whether a chat is encrypted with OMEMO and why (omemo chat_state, \<ChatState\>): what is_enabled answers, whether it is the user's choice, what the peer (or the room) allows, and which OMEMO versions its recipients speak. `enabled`: What is_enabled answers: a message to the chat goes out encrypted. `explicit`: The user switched it (set_enabled); their choice always wins over the default and persists. `jid`: The chat's bare JID, or the room's. `legacy_jids`: Since 1.0.0-beta2. The recipients (the peer, or members of a room) with a usable device that speaks OMEMO 0.3 alone (on a 0.3 device list and not on their OMEMO 2 one), sorted; whatever the mode, so under `modern` these are the ones not reached. Empty when there are none. `peer_supports`: `yes`: the peer announces an OMEMO device, or has had one on record here (once seen with OMEMO a peer keeps the default on, so a withheld list cannot turn the chat to plaintext); `no`: every device list we speak is known and empty (no node, a server without PEP, a gateway's transport JID); `unknown`: a list is still to come (prepare_chat fetches them). For a room: `yes` when it is eligible (members-only, non-anonymous), `unknown` while it has not said, `no` otherwise. `profiles`: Since 1.0.0-beta2. The OMEMO versions a message to the chat would be written in now, best first: `v2` (OMEMO 2), `legacy` (OMEMO 0.3), both (a chat whose recipients' devices are mixed gets the double envelope), or none while no device of theirs can be written to (lists still to come, none trusted, a chat without OMEMO). From the recipients' devices alone -- the peer's, or every member's of a room; our own other devices are not counted -- each usable for a send (trusted, or undecided under blind trust) under the best version its lists name that the chat's `mode` allows. Whether the chat is encrypted at all is `enabled`. `reason`: Why, as one word: `explicit` (on, switched on by the user), `default` (on by default: the peer has OMEMO, or its lists are still to come and a send waits for them), `off_by_user`, `peer_unsupported` (off by default: the peer announces no OMEMO device), `room_not_eligible` (a room that is not members-only and non-anonymous, or that a gateway serves), `unavailable` (this build has no OMEMO).

`OmemoTrust`: One device of a peer with its trust. Identity, pin and trust are the device's, one each whichever OMEMO version it speaks: a device on both is verified once. `active`: Listed in one of the peer's device lists as fetched on this connection (a list is read when a message goes to or comes from the peer, or its list event arrives); false for a device on no list read yet since the connection began, whatever an earlier one said. `device`: The device id. `downgrade`: The device is proven to speak `v2` (a bundle that verified or a message that decrypted under it, kept for good) and is on a legacy list, but its OMEMO 2 device list, as fetched, no longer names it (or names it with no bundle to be had and no session): tacky does not fall back to OMEMO 0.3 for it under the modes that allow OMEMO 2 (auto, modern), so nothing reaches it until its OMEMO 2 keys are back, and a send to a chat it alone would read fails with {TACKY_OMEMO_TERMINAL DOWNGRADE}. A server withholding them is the attack this refuses; show it as a warning. Mode legacy, the user's own choice, writes it in 0.3. `fingerprint`: The identity key's fingerprint, lowercase hex; empty while no key has been seen. `first_seen`: Since 1.1.5. When this device first took note of the device: for our own other devices, the first time our device lists were read here with its key known (what PruneIdleOwn counts from); else its first message that decrypted here; 0 while not known (no key seen yet). With `last_active` 0, what tells one of our devices never heard from in weeks from one listed yesterday. `jid`: The bare JID the device belongs to: the peer asked about, or for a room's list (trust_list with a room's JID) the member it is a device of. `label`: The device's own name for itself (its OMEMO 2 device list's label), when its labelsig verifies under the device's pinned identity key; empty otherwise. For this device, the label set_device_label keeps. `last_active`: When the device was last heard from: the time of its latest message that decrypted on this device (the server's or the archive's stamp when there is one we can vouch for, else when it arrived), to within an hour; 0 when none has. What a host shows as "last used". Our own other devices that go 30 days with none, and were seen no later than that, are taken off our device lists. `new_fingerprint`: The fingerprint of the key the device now claims when its identity key changed: a `compromised` device, or a `trusted` or `untrusted` one, which keeps its trust while the change waits for the user (what accept_identity would accept); empty otherwise. `pending`: Since 1.0.0-rc7: `untrusted` when the user refused the device before its key was in (trust), kept for it and made its trust when its key first arrives, by a bundle or a message; `trust` still reads `undecided` meanwhile. Empty otherwise. `profiles`: The OMEMO versions the device speaks, newest first: `v2` (urn:xmpp:omemo:2) and `legacy` (eu.siacs.conversations.axolotl, OMEMO 0.3). From its device lists this connection and, kept for good, from a bundle that verified or a message that decrypted under that version. A message goes to each device under the newest version it speaks that the chat's mode allows (one key per device), so a chat with a `v2`-only device and a `legacy`-only one carries both elements. Identity, pin and trust are one whichever versions it speaks. `trust`: `undecided`, `trusted`, `untrusted`, or `compromised` (its identity key changed while it was undecided; only accept_identity clears it). `verified`: `trusted` because the user trusted this very key themselves (the trust picker, setting all, a scanned code), not by blind trust; false when the key changed since.

`OmemoMode`: Which OMEMO profiles a chat speaks (omemo mode, set_mode): auto (the default) both, each device under the newest it speaks, OMEMO 2 over OMEMO 0.3, with the double envelope when a chat's devices are mixed; legacy OMEMO 0.3 alone, every device on a legacy list (one on the OMEMO 2 list alone is not reached); modern OMEMO 2 with XEP-0420 alone (a device on the legacy list alone is not reached, and a peer or member with nothing else makes the send fail). What is read is never limited by it. A host offers the four choices as: "Prefer OMEMO 2" = set_enabled 1 with `auto` (the default); "Require OMEMO 2" = set_enabled 1 with `modern`; "OMEMO 0.3 only" = set_enabled 1 with `legacy` (for debugging); "No encryption" = set_enabled 0 (the mode is kept for when it is switched on again). Under `auto` a sender's first device to write its first message to the chat in a new OMEMO 0.3 session is told in its history, once per chat and sender per connection (MessageContent `omemo_session`).

`OmemoOwnDevice`: One identity our account has published (omemo own_devices): a device id on one of our device lists, or with a bundle on the server, under either OMEMO version. `bundles`: The versions it has a bundle (its public keys) published under, `legacy` and/or `v2`. `device`: The device id. `fingerprint`: Its identity key's fingerprint, lowercase hex, as trust_list shows it: this device's own, else the key of its OMEMO 0.3 bundle, else the key on record for it; empty when none is known (a device with an OMEMO 2 bundle alone and never met). `label`: The name the OMEMO 2 list gives it, as published and unverified; empty when it has none. `last_active`: When the device was last heard from on this device: the time of its latest message that decrypted here (trust_list's `last_active`), to within an hour; 0 when none has, and for this device. `lists`: Our device lists that name it, `legacy` and/or `v2`; empty for a bundle no list names any more. `this`: It is this device. Listed whatever the server holds of it. `trust`: This device's trust in it, as trust_list has it (`undecided`, `trusted`, `untrusted`, `compromised`); empty for this device and for one never met.

`OmemoRoomStatus`: What OMEMO can do in one room, and what it did last (omemo room_status, \<RoomStatus\>). A room can use OMEMO when it is members-only and non-anonymous (XEP-0384 §5.7): only then does the room tell us every reader's real JID. A message to it is encrypted to every device of every member and to our own devices, under one profile every member lists a device under, `v2` first; a member none of whose devices can be encrypted to is left out of it and the others get it (since 1.1.19; before, such a member stopped the send, as Conversations does), the row naming them (Message `omemo_left_out`); only a send that reaches no member but us fails. `attention`: How many of `members` need attention (OmemoMemberKeys.attention). `eligible`: Whether the room can use OMEMO: `reasons` is empty. `enabled`: Whether messages to the room are encrypted: eligible, and not switched off (is_enabled with the room's JID answers the same). On by default, as a 1:1 chat is. `jid`: The room's bare JID. `member_list`: What the member list is made of: `complete` (the room's owner, admin and member lists, asked at the join, kept current by its presences and affiliation changes), `partial` (one or two of those lists refused: the members in them are missing unless seen in the room), `presence` (all refused: only the members seen in the room are known, and a member who never came in is not encrypted to), `pending` (being asked), `none` (not asked: not joined this connection, or not eligible). `members`: Each member a message is encrypted to besides our own devices -- every owner, admin and member -- with their keys counted: those needing attention first, then by JID. Only the room's word makes someone a member; an occupant with no affiliation is never one. Until 1.0.0-beta2 this was the members' bare JIDs (list\<jid\>); each JID is now the entry's `jid`. `offered`: Whether there is a switch to show: the room can use OMEMO, or it is on and can be switched off. `profile`: The OMEMO version the last message went out under, `v2` or `legacy`; empty before one has. `reasons`: Why the room cannot use OMEMO, empty when it can: `unknown` (the room has not said what it is: never joined, or its disco#info unanswered), `not_members_only` (anyone may join, so the readers are not known), `anonymous` (the room does not give its occupants' real JIDs), `gateway` (a gateway serves it, its service's disco naming a gateway identity: the gateway could not read an encrypted message, so OMEMO is impossible there and cannot be switched on), `mix` (since 1.3.0: a XEP-0369 channel, where OMEMO is not offered). From the room's disco#info this connection, else from what it said last time, so a message written to a private room before the join is encrypted and waits for the join. `unreachable`: The members the last send left out, or who stopped it when it reached no other member (as \<MembersUnreachable\> told); empty once a message has gone out to every member. `unreachable_sent`: Since 1.2.0. Whether the send `unreachable` names went to every other member (true: they alone did not get it, as \<MembersUnreachable\> -sent true told and the row's `omemo_left_out` says) or was not sent (false: they stopped it, the row failed with reason `encrypt`); false when `unreachable` is empty.

`OmemoUnreachableMember`: A member of a room a message could not be encrypted to, and why: left out of it, or, when no other member was reached, one who stopped it. `jid`: The member's bare JID. `reason`: `no_devices` (no OMEMO device on either device list), `no_common_profile` (its devices speak only OMEMO 0.3 while another member's speak only OMEMO 2, so no one version reaches the room), `no_usable_device` (its devices are untrusted, compromised, undecided with blind trust off or beside a verified one, or their keys could not be fetched: trust one, or fix what trust_list shows), `downgrade` (its devices are proven to speak OMEMO 2 and the room would have to go out under 0.3 because some member's OMEMO 2 keys are missing -- its own or another's -- while no member speaks only 0.3; such a device is not sent 0.3 in place of the OMEMO 2 keys a server may be withholding. Where a member speaks only 0.3 the room goes out under 0.3 to every member's devices, those proven to speak OMEMO 2 included, and this reason does not arise).

`OmemoWipe`: What a wipe of our own identities did (omemo wipe_own_device, wipe_own_devices). `device`: This device's id after the wipe: a new one when `renewed`. `ok`: Every change went through: no row has an error. `renewed`: This device was wiped under a version it speaks, so its identity was replaced by a fresh one, published under a new device id (\<IdentityReady\> tells it too). Its sessions went with the old identity; what is known of contacts' keys and trust stays. `results`: One row per device and version wiped, by device id.

`OmemoWipeRow`: What a wipe did to one of our devices under one OMEMO version. `list` and `bundle` are each `removed`, `absent` (nothing there to remove: not on the list, no bundle, or the server had none) or the error condition the server answered (`forbidden`, ...), when that change did not happen. `bundle`: Its bundle: the legacy node of the device deleted, or its item on the OMEMO 2 bundles node retracted (the node deleted when nothing else is on it). `device`: The device id. `list`: Our device list under that version, republished without the device and every other entry and label as they were (its node deleted when nothing is left on it). `profile`: `legacy` or `v2`. `this`: It was this device.

Events:

    omemo <BlindTrust> {acc: jid, value?: bool}
    omemo <ChatState> {acc: jid, jid?: jid, state?: OmemoChatState}
    omemo <DecryptFailed> {acc: jid, device?: int, jid?: jid, reason?: string, room?: jid,
                           text?: string}
    omemo <Enabled> {acc: jid, jid?: jid, value?: bool}
    omemo <FingerprintChanged> {acc: jid, device?: int, fingerprint?: string, jid?: jid}
    omemo <IdentityReady> {acc: jid, device?: int, fingerprint?: string}
    omemo <LinkVerified> {acc: jid, device?: int, fingerprint?: string, role?: string}
    omemo <LinkVerifyFailed> {acc: jid, device?: int, reason?: string, role?: string}
    omemo <MembersUnreachable> {acc: jid, jid?: jid, members?: [OmemoUnreachableMember], sent?: bool}
    omemo <NewDevice> {acc: jid, device: int, fingerprint: string, jid: jid, own: bool,
                       profiles: [string]}
    omemo <RoomStatus> {acc: jid, jid?: jid, status?: OmemoRoomStatus}
    omemo <TrustChanged> {acc: jid, device?: int, jid?: jid, state?: string}
    omemo <TrustList> {acc: jid, jid?: jid, trustList?: [OmemoTrust]}
    omemo <TrustSynced> {acc: jid, device_ids: [int], jid: jid}

- `<BlindTrust>`: Blind trust was switched.
- `<ChatState>`: What chat_state answers for a chat changed: the user switched it, a peer's device list changed the default (it arrived, or was found empty), or the versions a send would use (`profiles`, `legacy_jids`) moved -- a device list, a trust decision, a room's member, the chat's mode. Pullable.
- `<DecryptFailed>`: A message could not be decrypted, or was refused; the chat gets a row with `text` as its body in its place. Told for live messages; for an archived one (the catch-up) only an `sce` refusal is told (since 1.2.9), its other failures being the row alone.
- `<Enabled>`: OMEMO was switched for a chat, or its default changed with the peer's device list (see chat_state); for a room, also when it became eligible or stopped being so (`value` is then what is_enabled answers).
- `<FingerprintChanged>`: A device's identity key changed.
- `<IdentityReady>`: A new OMEMO identity was made for the account: device_id and own_fingerprint answer it from now on. Sent once, when a new account (or one restored from a backup, which makes a new device) has read both of our own device lists; an identity kept in the store is there from the start and sends none.
- `<LinkVerified>`: Another device of this account was verified automatically through a device link (a QR code from account link_device, signed in with by add_from_uri): the code carried the showing device's key and a one-time secret, and the scanning device proved its key with that secret, so the user need not compare fingerprints. Followed by \<TrustChanged\> and \<TrustList\> as any verification. A host may say "Verified automatically through the QR link".
- `<LinkVerifyFailed>`: A device link's OMEMO verification failed: the key our server serves for the other device is not the one the link vouched for (`reason` key_mismatch). Nothing was verified; the device is left as it was, for the user to check by hand.
- `<MembersUnreachable>`: A message to a room left out these members, none of whose devices it could be encrypted to. Since 1.1.19 it went to every other member (`sent` true) and its row names them (Message `omemo_left_out`); only when no member but us could be reached was it not sent (`sent` false: the row is failed with reason `encrypt`, and can be resent once they are reachable, or in the clear with OMEMO switched off for the room). Before 1.1.19 every such send failed.
- `<NewDevice>`: A device appeared that waits for the user's word: a contact's new device, or a new device of our own account, whose identity key has come in (a bundle that verified, or a key exchange from a listed device), whose trust is `undecided`, and which blind trust does not take on its own (blind trust is off, or a device of that JID is verified, so the device is not encrypted to until the user decides). Sent once per device, when its key first comes in (or when a device list first names a device whose key came before the list), never for a list fetched again; `pull` with event NewDevice tells every device still waiting, for a host that was not there to ask (at a start, once the account's trust list is read: see `pull`). A device whose key comes in after our other device's decision about it is decided at once and not told. The host asks the user: trust (trust with state trusted: verified), trust blind (state trusted with blind 1) or decline (state untrusted). Pullable.
- `<RoomStatus>`: What room_status answers for a room changed: eligibility, the switch, the members, their keys' trust (a trust change, a device list, blind trust switched), the version used, who stopped a send. Pullable.
- `<TrustChanged>`: A device's trust changed.
- `<TrustList>`: A peer's device list; with a room's JID, the list of all its members' devices (trust_list with the room's JID), sent whenever a member's changes.
- `<TrustSynced>`: Trust messages from an authenticated sender changed the trust of devices of one JID (automatic trust management, see auto_trust); trust_list has the new state. Reserved in the API at 0.9.9-alpha6, emitted since 1.2.0, after the \<TrustChanged\> of each device. Until 2026-10-07 the module `autotrust`'s.

## avatar

XEP-0084 avatars: our own (publish, disable) and the cache of everyone else's.

    avatar cancel {acc: jid, tag: string}
    avatar data {acc: jid, hash: string}                        -> base64
    avatar disable {acc: jid, tag?: string}                     -> string
    avatar inject {acc: jid, jid: jid, data?: base64, height?: int, type?: string, width?: int} -> string
    avatar invisible {acc: jid, jid: jid}
    avatar metadata {acc: jid, jid: jid}                        -> AvatarMeta
    avatar publish {acc: jid, data: base64, height?: int, png?: base64, tag?: string, type?: string,
                    width?: int}   -> string
    avatar refresh {acc: jid, jid: jid}                         -> string
    avatar visible {acc: jid, jid: jid}

    AvatarMeta = {bytes: int, hash: string, height: int, width: int, type?: string, ...}

- `cancel`: Stop tracking avatar work tagged -tag.
- `data`: The avatar image bytes stored under a hash.
- `disable`: Stop showing our avatar: publish an empty metadata node.
- `inject`: Seed the avatar cache for a JID without a server round trip.
- `invisible`: The host no longer shows this JID; stop keeping its avatar fresh.
- `metadata`: The stored avatar metadata for a JID.
- `publish`: Publish our avatar from image bytes (XEP-0084, and the vCard mirror where needed). Since 1.2.1 each image, the PNG and the other rendition, may have at most 72 KiB (73,728 bytes), which keeps its stanza under 100 KiB as modern XMPP asks: a larger one is refused before anything is sent (errorcode {TACKY AVATAR TOO_LARGE}, a warning logged); scaling or compressing to fit is the host's. Since 1.0.0-beta2 a type other than image/png without png is refused (XEP-0084); the data items are published first, the PNG first, then one metadata item whose id is the PNG's SHA-1 with an info per rendition.
- `refresh`: Fetch a JID's avatar again, past the hash cache.
- `visible`: The host shows this JID; keep its avatar fresh and emit \<Update\> when it changes.

`AvatarMeta`: Stored avatar metadata. `hash`: The avatar's SHA-1 (its XEP-0084 id), the key `data` takes. Before 1.0.0-rc6 the schema named it `id`; the reply has always said `hash`.

Events:

    avatar <Progress> {acc?: jid, message?: string}
    avatar <Update> {acc: jid, hash?: string, jid?: jid}

- `<Progress>`: Progress of our own avatar publish.
- `<Update>`: A JID's avatar changed.

## nick

XEP-0172 nicknames: ours and the cache of everyone else's.

    nick fetch {acc: jid, jid: jid}                             -> string
    nick get {acc: jid, jid: jid}                               -> string
    nick publish {acc: jid, nick: string}                       -> string
    nick set {acc: jid, nick: string, bookmarks?: bool}         -> string

- `fetch`: Fetch a JID's nick from its PEP node.
- `get`: The cached nick of a JID.
- `publish`: Publish our nick over PEP. Answers "" once the server has stored the PEP nick (it used to answer the server's result stanza); a refusal is an error reply with the server's text.
- `set`: Set our nick in PEP, vcard-temp and the bookmarks. Answers "" once the server has stored the PEP nick (it used to answer the server's result stanza); a refusal is an error reply with the server's text.

Events:

    nick <Changed> {acc: jid, jid?: jid}

- `<Changed>`: A nick changed: one a contact publishes, ours, or the one a person's own 1:1 message or subscribe carried (only while no published nick outranks it; `nick get` reads the published one alone). The chat list re-emits the person's row as `chatlist <Item>` with its new `name`.

## vcard

Profiles: XEP-0292 vCard4 over PEP and XEP-0054 vcard-temp as one profile; our name and photo in vcard-temp; other people's cards.

    vcard clear_name {acc: jid}                                 -> string
    vcard clear_photo {acc: jid}                                -> string
    vcard fetch {acc: jid, jid: jid}                            -> VcardCard
    vcard get {acc: jid, cached?: bool, jid?: jid}              -> VcardProfile
    vcard nick {acc: jid}                                       -> string
    vcard set {acc: jid, access?: string, bday?: string, country?: string, desc?: string,
               email?: [string], family?: string, fn?: string, given?: string, impp?: [string],
               locality?: string, nickname?: string, org?: string, orgunit?: string,
               postcode?: string, pronouns?: string, region?: string, role?: string,
               street?: string, tel?: [string], title?: string, tz?: string, url?: string,
               urls?: [string]}   -> VcardProfile
    vcard set_fields {acc: jid, bday?: string, desc?: string, email?: [string], org?: string,
                      orgunit?: string, role?: string, tel?: [string], title?: string, url?: string}   -> VcardCard
    vcard set_name {acc: jid, family?: string, fn?: string, given?: string, nickname?: string} -> dict
    vcard set_nick {acc: jid, nick: string}                     -> string
    vcard set_visibility {acc: jid, level: string}              -> string
    vcard visibility {acc: jid}                                 -> string

    VcardCard = {bday?: string, desc?: string, email?: [string], family?: string, fn?: string,
                 given?: string, nickname?: string, org?: string, orgunit?: string, role?: string,
                 tel?: [string], title?: string, url?: string, ...}
    VcardProfile = {access?: string, bday?: string, country?: string, desc?: string,
                    email?: [string], family?: string, fetched?: bool, fn?: string, given?: string,
                    impp?: [string], jid?: jid, locality?: string, nickname?: string, org?: string,
                    orgunit?: string, postcode?: string, pronouns?: string, region?: string,
                    role?: string, source?: string, street?: string, tel?: [string], title?: string,
                    tz?: string, updated?: int, url?: string, urls?: [string], ...}

- `clear_name`: Clear the name fields of our vCard.
- `clear_photo`: Clear the photo of our vCard.
- `fetch`: Fetch a JID's vCard from the server and answer its common fields. Before 1.0.0-beta2 the reply was an undescribed dict of the four name fields; it is now VcardCard (email and tel are lists). Since 1.1.7 `set` and `get` -jid speak both vCard4 and vcard-temp; this method stays vcard-temp's.
- `get`: A profile: with no jid our own as held (no request); with a jid its vCard4 item (PEP) and its vcard-temp asked afresh, stored and merged. Since 1.1.7 it takes jid and cached and answers VcardProfile, a superset of the fields it answered before (VcardGetReply), so a call with acc alone reads as it did. A card the server will not give (item-not-found, forbidden, service-unavailable...) is no card; a failure such as a timeout keeps what was stored.
- `nick`: The cached NICKNAME of our vCard.
- `set`: Replace the given fields of our profile and publish it: the vCard4 item to PEP at the chosen access, then vcard-temp as its mirror (whole when public; FN, N and NICKNAME only when contacts), unless the server converts vcard-temp itself (XEP-0398). Every field not given, and every element not mapped, is kept. Reads both cards first when they are not held this session, so nothing on the server is lost. A server with no PEP takes only a public profile (vcard-temp alone); contacts there is an error. Text is at most 1024 characters (desc 8192), a list at most 20 entries.
- `set_fields`: Replace some of our vCard's common fields and publish it; every field not given, and every element not read here, is kept. Fetches the vCard first when it is not cached, so nothing on the server is lost; a refusal comes back as the error. Since 1.1.7 `set` and `get` -jid speak both vCard4 and vcard-temp; this method stays vcard-temp's, and carries its change into our vCard4 item when there is one.
- `set_name`: Set the name fields of our vCard. Since 1.1.7 `set` and `get` -jid speak both vCard4 and vcard-temp; this method stays vcard-temp's, and carries its change into our vCard4 item when there is one.
- `set_nick`: Set NICKNAME and republish our vCard. Since 1.1.7 `set` and `get` -jid speak both vCard4 and vcard-temp; this method stays vcard-temp's, and carries its change into our vCard4 item when there is one.
- `set_visibility`: Choose who sees our profile, modern XMPP's three-way choice over XEP-0222 access models: `contacts` (everything for contacts only), `basic` (the picture and the nickname public, the rest for contacts) or `public` (everything public). The avatar's nodes (urn:xmpp:avatar:data and :metadata) and the nick's (XEP-0172) are configured to access_model open (basic, public) or presence (contacts), each that exists (one not there yet is skipped; from now on every avatar and nick publish carries the model), then the vCard4 item is published again at public or contacts with its vcard-temp mirror (`set` with `access`). Kept per account. "" once every node and the vCard took it. A server with no PEP keeps only the choice and the vcard-temp (where contacts fails as `set` does). Before a level is chosen, avatar and nick publishes carry no access model (the server's default, presence on Prosody and ejabberd).
- `visibility`: Who sees our profile: contacts, basic or public (see `set_visibility`). Never chosen, it is the vCard4 item's access read off the node: public, else contacts.

Internal, the modules' own plumbing rather than an API: `set_photo`.

`VcardCard`: The common fields of a vCard (XEP-0054); every field is empty when the card lacks it. A gateway's contact may fill desc (the bio), tel, bday, nickname (@username) and url. `bday`: BDAY, as the card has it (XEP-0054 asks for ISO 8601). `desc`: DESC, free text about the person. `email`: Every EMAIL's USERID, in order. `family`: N/FAMILY. `fn`: FN, the formatted name. `given`: N/GIVEN. `nickname`: NICKNAME. `org`: ORG/ORGNAME. `orgunit`: ORG/ORGUNIT. `role`: ROLE. `tel`: Every TEL's NUMBER, in order. `title`: TITLE. `url`: URL.

`VcardProfile`: A person's profile: their XEP-0292 vCard4 item and XEP-0054 vcard-temp merged (the vCard4 item wins whole when there is one, vcard-temp filling only the name fields it lacks). Every field is present, "" or \[\] when no card has it. docs/modules/vcard.md maps each field to both formats. `access`: Our own profile only: who may read the vCard4 item, contacts (access_model presence or narrower) or public (open); "" when not known yet. Always "" for another JID. `bday`: The birthday, as written: YYYY-MM-DD or --MM-DD for a date (bday, BDAY). `country`: The country (adr/country, ADR/CTRY). `desc`: Free text about the person (note, DESC); may hold newlines. `email`: The email addresses, in order (email, EMAIL/USERID). `family`: The family name (n/surname, N/FAMILY). `fetched`: With a JID: 1 when the server answered this request (0: the stored profile, from -cached 1 or because both requests failed). Our own with no JID: 0 until our vcard-temp has been read this session. `fn`: The formatted name (vCard4 fn, vcard-temp FN). `given`: The given name (n/given, N/GIVEN). `impp`: The instant messaging addresses as URIs, xmpp:... among them (impp; vcard-temp's JABBERID holds the first xmpp: one). `jid`: Whose profile it is. `locality`: The city or locality (adr/locality, ADR/LOCALITY). `nickname`: The nickname (nickname, NICKNAME). `org`: The organisation (org's first text, ORG/ORGNAME). `orgunit`: The organisational unit (org's further texts, ORG/ORGUNIT). `postcode`: The postal code (adr/code, ADR/PCODE). `pronouns`: The pronouns (RFC 9554 pronouns; vCard4 only, vcard-temp has none). `region`: The region or state (adr/region, ADR/REGION). `role`: The role (role, ROLE). `source`: vcard4 when a vCard4 item was found, vcardtemp when only vcard-temp, "" when neither card exists. `street`: The street address (adr/street, ADR/STREET). `tel`: The telephone numbers, in order (tel as a tel: URI or text, TEL/NUMBER). `title`: The job title (title, TITLE). `tz`: The time zone: an IANA name such as Europe/Berlin, or an offset +hh:mm (tz, TZ). `updated`: When the stored cards were last written, Unix milliseconds; 0 for never. `url`: The first of urls (the one URL before 1.1.7). `urls`: The web addresses, in order (url, URL).

Events:

    vcard <Changed> {acc: jid, jid: jid}
    vcard <Update> {acc: jid}

- `<Changed>`: A profile we hold changed: a vCard4 event from a contact or our own account, a get that found it different, our own set, or a contact's vcard-temp asked again after its XEP-0153 photo hash moved. vcard get -jid J -cached 1 reads it.
- `<Update>`: A vCard changed.

### Profiles: vCard4 and vcard-temp

A profile is one shape over two cards. XEP-0292 puts a vCard4 (RFC 6350
in its RFC 6351 XML form) on the person's PEP node `urn:xmpp:vcard4`.
XEP-0054 vcard-temp is the older card at the bare JID. `vcard get -jid`
asks for both at once (the vCard4 node with `max_items` 1) and stores
them. It answers them merged:

- When the person has a vCard4 item, that item is their profile, written
  by them, and every field comes from it. vcard-temp fills only the name
  fields (fn, given, family, nickname) that the item leaves empty.
  A vcard-temp copy is often older, and one written under "contacts" holds
  only the name.
- When there is no vCard4 item, vcard-temp is the profile.
- `source` says which card the profile came from: `vcard4`, `vcardtemp`, or
  `""` when there is neither.

An error saying a card is not there or not ours to read (item-not-found,
forbidden, service-unavailable, ...) counts as "no card". Any other
failure, such as a timeout, keeps what was stored. When both requests
fail, the stored profile comes back with `fetched` 0. `-cached 1` answers
from the store and sends nothing.

`vcard <Changed> -jid` fires when a held profile changes. That happens on
a vCard4 event (we advertise `urn:xmpp:vcard4+notify`, and events are taken
only from contacts and from our own account), when a `get` finds something
different, on our own `set`, and when a contact's XEP-0153 photo hash
moves: a vcard-temp we already hold is then asked for again.

Fields:

| field | vCard4 | vcard-temp |
|---|---|---|
| fn | `fn/text` | `FN` |
| given | `n/given` | `N/GIVEN` |
| family | `n/surname` | `N/FAMILY` |
| nickname | `nickname/text` (the first) | `NICKNAME` |
| email (list) | `email/text`, each (a `mailto:` URI read too) | `EMAIL/USERID`, each |
| tel (list) | `tel/uri` (`tel:` stripped) or `tel/text`, each | `TEL/NUMBER`, each |
| urls (list) | `url/uri`, each | `URL`, each |
| impp (list) | `impp/uri`, each | `JABBERID`, as `xmpp:` (only the first `xmpp:` one is written) |
| org | `org/text`, the first | `ORG/ORGNAME` |
| orgunit | `org/text`, the rest | `ORG/ORGUNIT` |
| title | `title/text` | `TITLE` |
| role | `role/text` | `ROLE` |
| bday | `bday/date` (else text) | `BDAY` |
| desc | `note/text` | `DESC` |
| tz | `tz/text` (IANA name), `tz/utc-offset` or `tz/uri` | `TZ` |
| pronouns | `pronouns/text` (RFC 9554) | none |
| street, locality, region, postcode, country | `adr/street`, `locality`, `region`, `code`, `country` of the first `adr` | `ADR/STREET`, `LOCALITY`, `REGION`, `PCODE`, `CTRY` of the first `ADR` |

`url` is the first of `urls`, kept for hosts written before 1.1.7. A
peer's text has its control and bidi-override characters removed. Fields
are cut at 1024 characters (desc at 8192) and lists at 20 entries. Neither
card's photo or other binary property is stored here, since the avatar
module keeps pictures.

Writing (`vcard set`) replaces only the fields given. Every other element
of either card is kept as it was: PHOTO, gender, lang, key, a second
address, anyone's extension. An email, tel, url or impp whose value stays
keeps its element whole, parameters and all. New elements are written in
these shapes:

- tel as a `tel:` URI when it is a plain number, else as text;
- bday as `<date>`;
- tz as `<text>`, or `<utc-offset>` for `+hh:mm`;
- n with all five components.

The order:

1. Both cards are read when they are not held this session. An unreadable
   vCard4 item, anything but item-not-found, stops the write.
2. The vCard4 item `current` is published with `pubsub#access_model`
   `presence` (access `contacts`, the default) or `open` (`public`). With
   no `access` given, the last choice is kept. That choice is read off
   the node configuration at sign-in, so a choice made in Gajim is
   honoured: open reads as public, anything narrower as contacts.
3. vcard-temp is written as the item's mirror. vcard-temp is anyone's to
   read on most servers, so under `contacts` it keeps FN, N and NICKNAME
   only, and every other element this module writes is removed from it,
   whether it was given or not. Under `public` it carries every mapped
   field. A server that advertises `urn:xmpp:pep-vcard-conversion:0`
   (XEP-0398) gets no vcard-temp write: the feature is taken to mean the
   server builds vcard-temp from the PEP nodes, as Prosody's
   mod_vcard_legacy does for the whole profile. XEP-0398 itself covers
   only the avatar, and ejabberd, which advertises it, converts only the
   avatar: there vcard-temp keeps what it held before (the interop runs
   of 2026-11-07).
4. A server with no PEP can hold only a public profile, written to
   vcard-temp alone. Asking for `contacts` there is an error.

The older vcard-temp methods (`set_name`, `set_nick`, `set_fields`) still
write vcard-temp. They also carry their change into our vCard4 item when
there is one, so the card others read first never keeps the old name.
An item that already holds the change is not published again: a server
that turns vcard-temp into the vCard4 item itself (Prosody's
mod_vcard_legacy) announces the converted item before it answers the
write, and libtacky does not echo it back. Our vCard4 publishes go out one
at a time, each built from the card as held when it leaves, so a publish
retried after its node was configured never lands after a newer one.

Clients, as of October 2026:

- Gajim reads and writes vCard4 (public switch: open or presence).
- Movim reads and writes vCard4 (presence) and reads vcard-temp's fields.
- Conversations, Dino and Monal use vcard-temp for avatars only and show
  no profile fields.

Avatars stay on XEP-0084 with the XEP-0153/0398 mirror and are never
touched by a profile edit.

## file

Attachments on disk: downloads, reads, exports, and the direct (Jingle) file offers of JINGLE-FT.md.

    file accept {acc: jid, id: int}                             -> string
    file cancel {acc: jid, id?: int, path?: string, url?: string}
    file decline {acc: jid, id: int}                            -> string
    file describe {acc: jid, path: string, url: string}         -> FileDescribeReply
    file download {acc: jid, url: string, auto?: bool, from?: jid, path?: string} -> string
    file export {acc: jid, to: string, path?: string, url?: string} -> string
    file get_thumbnail {acc: jid, path?: string, url?: string}  -> FileThumbnail
    file keep {acc: jid, url: string}                           -> string
    file plain_copy {acc: jid, path?: string, url?: string}     -> string
    file read {acc: jid, length?: int, offset?: int, path?: string, url?: string} -> base64
    file request_direct {acc: jid, chat: jid, id?: string}      -> int
    file set_thumbnail {acc: jid, data: base64, height?: int, mime?: string, path?: string,
                        url?: string, width?: int}
    file slot {acc: jid, mime: string, name: string, personal: bool, size: int} -> string
    file transfer_done {body?: string, error?: string, id?: string, retry_after?: int,
                        status?: string, url?: string}
    file transfer_progress {id?: string, received?: string, total?: int}
    file uncache {acc: jid, path?: string, url?: string}
    file upload {acc: jid, encrypt: bool, id: string, path: string, personal: bool, name?: string,
                 peer?: jid}   -> string

    FileDescribeReply = {downloaded?: bool, encrypted?: bool, hash?: string, localpath?: string,
                         verified?: bool, ...}
    FileThumbnail = {data?: base64, height?: int, mime?: string, width?: int}

- `accept`: Accept a direct file offer (XEP-0234; file \<Update\> state `offered`). Since 1.2.13 every incoming direct offer waits for this or `decline`, whoever sent it and whatever `attachment_autofetch` and `attachment_autofetch_max` say: the transport an accept stands up (a data channel's ICE, SOCKS5 candidates) tells the sender this device's addresses and dials the sender's side, so it is the user's tap. Before, a mutual contact's offer under the size cap was accepted by itself. An HTTP file's auto-download is unchanged. Under `ice_relay_only` the accept goes over relays only (see that setting).
- `cancel`: Stop a download or a direct transfer.
- `decline`: Decline a direct file offer.
- `describe`: What is on disk for a source, without transferring anything.
- `download`: Fetch a source to disk and answer the local path: "" for a file kept encrypted at rest (read it with `read`) and for an automatic download the policy held back. An automatic download of a Matrix file (mxc://) is made only for a Matrix chat's sender (since 1.2.0): the account's Matrix gateway fetches it, and an mxc:// in any other chat would have it fetch from a homeserver the sender chose. A failed download is an error reply with the reason, a cancelled one the error `cancelled` (both used to answer "").
- `export`: Write a source's plaintext to a path the user chose.
- `get_thumbnail`: The thumbnail a host kept for a source with `set_thumbnail`, from the account's store; `data` is empty when none is kept. Reading one marks it used, so the cap drops it last.
- `keep`: Copy one of our transient URLs into the personal storage and answer the new URL. The storage service's answer is taken only as an https URL on a host within its domain, the upload service's or the account's, else the call fails (since 1.2.10; docs/protocol/storage-0.md).
- `plain_copy`: A plaintext scratch copy of a source, for an external application.
- `read`: Plaintext bytes of a source on disk, from -offset for -length.
- `request_direct`: Ask the device that offered a message's file directly for it again (XEP-0234 §5, senders=responder), once the transfer of that offer ended without the file (declined, cancelled, failed or expired). The rest of the file is asked for when its start was kept from the failed transfer (XEP-0234 §6 ranges), and the whole file is verified against the hashes it was offered with. Its progress and end are `file <Update>` events like an offer's, with -message the row's timestamp. Refused with an error when the row is not a direct offer still without its file, when its offer named no hash this build computes or was under JET (neither is remembered), when a transfer of it is in progress, and when the offering device is not online or offers no transport we can use. The device serves only a file it sent to this same account, still at its path and with the same bytes, and ends the session with \<file-not-available/\> otherwise (the transfer then fails `cancelled`).
- `set_thumbnail`: Keep a thumbnail the host drew from a source, so that rendering the chat again (this run or the next) needs neither the original's decode nor its download. Kept in the account's store, encrypted at rest with it, at most 256 KiB each and 64 MiB per account, the least recently used dropped first; `uncache` drops it with the file. Replaces one kept before.
- `slot`: An upload slot for a caller that does the PUT itself. A refused slot is an error whose text says why: `slot refused: CONDITION` with the service's stanza error condition (`unknown` when it names none), and for XEP-0363's \<file-too-large/\> `slot refused: file-too-large max-file-size=N` when the service states its limit; `slot refused: not an https URL` for a slot that is not https; `file is empty` for a size of 0, before anything is asked. `message upload_slot` answers the same texts.
- `transfer_done`: The host finished a `file <Transfer>` (the host transfer backend). Tcl: the transfer object's `done` method (the backend drops the `transfer_`). No -acc: the backend routes it to its transfer object (`_routeToClient`).
- `transfer_progress`: Progress of a `file <Transfer>` the host is moving (the host transfer backend). Tcl: the transfer object's `progress` method (the backend drops the `transfer_`). No -acc: the backend routes it to its transfer object (`_routeToClient`).
- `uncache`: Drop a downloaded source and everything cached for it, its kept thumbnail included.
- `upload`: Upload a file through an HTTP upload slot and answer the GET URL; empty on failure.

Internal, the modules' own plumbing rather than an API: `p2p_land`, `p2p_open`, `services`.

`FileDescribeReply`: A reply or event object; fields not listed arrive as strings. `encrypted`: Whether the file is on disk as ciphertext: by default every OMEMO (XEP-0454 aesgcm://) download and direct JET file is kept so, under its own key, and decrypted in memory only when `file read` (or export, plain_copy) asks for it; `localpath` is then ''. With the installation setting `keep_attachments_decrypted` at 1 they are decrypted once when they land and are plaintext with their path, and turning it on or off decrypts or seals the files already on disk. A plain download is plaintext with its path either way. `verified`: Whether the bytes on disk were checked when they were kept, as `Attachment.verified` defines it; false when nothing is on disk.

`FileThumbnail`: A thumbnail kept with `file set_thumbnail`. `data`: The image's bytes; empty when none is kept. `height`: The original's height in pixels, as the host gave it; 0 when not given. `mime`: The image's type; empty when none is kept. `width`: The original's width in pixels, as the host gave it; 0 when not given.

Events:

    file <Sweep> {acc: jid, done: int, mode: string, total: int}
    file <Transfer> {acc: jid, body?: string, ca_file?: string, headers?: {string: string},
                     id?: string, max_bytes?: int, method?: string, path?: string, timeout_ms?: int,
                     type?: string, url?: string}
    file <TransferCancel> {acc: jid, id?: string}
    file <Update> {acc: jid, direction?: string, encrypted?: bool, error?: string, id?: int,
                   loaded?: int, localpath?: string, message?: int, message_id?: string,
                   peer?: string, state?: string, total?: int, transport?: string, url?: string,
                   verified?: bool}

- `<Sweep>`: Where the walk that brings an account's cached OMEMO files in line with `keep_attachments_decrypted` stands: `unseal` decrypts in place every file kept as ciphertext (the setting turned to 1), `seal` encrypts again every one kept plaintext (turned to 0, or the first start back in the default mode). Told after every step of a few files, the last time with `done` equal to `total`. A walk a restart cut short walks again at the account's next start (an unseal walk while key rows are left, a seal walk until it has been through every file), so a host shows it as progress, not as something to resume itself.
- `<Transfer>`: The host backend: move these bytes. Under -transfer memory (the browser worker, since 1.0.1) only exchanges answered in memory come: path is empty and the host answers the response's text as transfer_done's body.
- `<TransferCancel>`: The host backend: stop this transfer.
- `<Update>`: A download, upload or direct transfer progressed or finished.

## transfer

The backend's HTTP transfer object; hosts answer its `file <Transfer>` through `file transfer_progress/transfer_done`.

Internal, the modules' own plumbing rather than an API: `done`, `progress`, `request`.

## http

The HTTP a host asks Tacky to make -- uploads, downloads and plain requests -- over tacky/https and rustls, with the account's or the installation's certificate answers and Tacky's redirect rules (TRANSFER.md §8, §10). Every host but the browser tab: its worker has no sockets, and the page keeps its own fetch.

    http cancel {id: string}
    http download {id: string, url: string, acc?: jid, auto?: bool, from?: jid,
                   headers?: {string: string}, max_bytes?: int, path?: string, sticker?: bool,
                   timeout_ms?: int}   -> HttpDownloadReply
    http request {method: string, url: string, acc?: jid, body?: string, headers?: {string: string},
                  id?: string, timeout_ms?: int, type?: string}   -> HttpRequestReply
    http upload {id: string, url: string, acc?: jid, data?: base64, headers?: {string: string},
                 method?: string, path?: string, timeout_ms?: int, type?: string}   -> HttpUploadReply

    HttpDownloadReply = {data: base64, path: string, size: int, status: int, url: string, ...}
    HttpRequestReply = {body: string, status: int, url?: string, ...}
    HttpUploadReply = {body: string, status: int, url: string, ...}

- `cancel`: Stop the upload, download or request with this id: its request answers with the error `cancelled`.
- `download`: Fetch a URL to a file or into the answer, with progress (`http <Progress>`), a size cap and cancel, and answer {status size url path data}. A status outside 2xx keeps nothing: the answer says the status and `size` is 0. Since 1.2.14 a 429 or 503 is asked again, twice at most, after the answer's Retry-After (1 to 60 s) or a few seconds doubling when it names none, and the last answer is the host's; `http cancel` while it waits ends it `cancelled`. Anything that did not complete is an error frame with the reason (`too large`, `cancelled`, `stalled`, `timeout`, `redirect refused: URL`, `autofetch refused: ...`, `hash mismatch`, a TLS or network error), and nothing is left at `path`.
- `request`: Make one HTTP request with a text body and answer {status body url}: any completed exchange, any status. The answer's body is text, a mebibyte at most. Anything that did not complete (no route, TLS, the deadline, a cancel) is an error frame with the reason. Redirects are followed ten deep, never from https to http.
- `upload`: Send a file or bytes with PUT or POST, with progress (`http <Progress>`), and answer {status body url}: any completed exchange, any status. A redirect is followed only within the URL's origin. Anything that did not complete is an error frame with the reason (`cancelled`, `stalled`, `timeout`, `redirect refused: URL`, a TLS or network error).

`HttpDownloadReply`: The answer to `http download`. `data`: The body, when no `path` was named and the status is 2xx; else empty. `path`: Where the body was written: the `path` asked for, when the status is 2xx; else empty. `size`: The body's size in bytes; 0 for a status outside 2xx. `status`: The HTTP status. `url`: The URL that answered: the request's, or the last redirect's.

`HttpRequestReply`: The answer to `http request`. `body`: The response body as text, a mebibyte at most. `status`: The HTTP status. `url`: The URL that answered: the request's, or the last redirect's.

`HttpUploadReply`: The answer to `http upload`. `body`: The response body as text (a POST's answer); often empty. `status`: The HTTP status: XEP-0363 wants 200 or 201. `url`: The URL that answered.

Events:

    http <Progress> {id: string, loaded: int, total: int}

- `<Progress>`: Bytes moved by an `http upload` or `http download`, a few times a second at most and once at the end.

## calls

One-to-one Jingle audio and video calls (and, since 1.2.0, the same calls with a Matrix user through a gateway, signalled as Matrix VoIP events: the sid is the Matrix call_id), and the page-side media bridge the browser uses.

    calls accept {acc: jid, sid: string}                        -> string
    calls audio_level {acc: jid, sid: string, local?: double, remote?: double} -> string
    calls conference_info {acc: jid, sid: string}               -> ConferenceInfo
    calls data_low {acc: jid, sid: string}                      -> string
    calls data_message {acc: jid, b64: base64, sid: string}     -> string
    calls data_state {acc: jid, sid: string, state: string}     -> string
    calls frame_state {acc: jid, participant: string, sid: string, state: string, track: string} -> string
    calls hangup {acc: jid, sid: string, reason?: string}       -> string
    calls hide {acc: jid, chat: jid, id?: string}               -> string
    calls history {acc: jid, before?: timestamp_us, limit?: int} -> [Message]
    calls list {acc: jid}                                       -> [CallRow]
    calls local_candidate {acc: jid, candidate: string, mid: string, sid: string} -> string
    calls local_description {acc: jid, sdp: string, sid: string, type: string} -> string
    calls media_failed {acc: jid, reason: string, sid: string}  -> string
    calls media_state {acc: jid, sid: string, state: string}    -> string
    calls media_track {acc: jid, kind: string, sid: string, track: string, mid?: string} -> string
    calls reject {acc: jid, sid: string, reason?: string}       -> string
    calls set_devices {acc: jid, sid: string, input?: string, output?: string} -> string
    calls set_hold {acc: jid, on: bool, sid: string}            -> string
    calls set_mute {acc: jid, on: bool, sid: string, media?: string} -> string
    calls set_screen_share {acc: jid, enabled: bool, sid: string} -> string
    calls set_video {acc: jid, on: bool, sid: string, source?: string} -> string
    calls start {acc: jid, to: jid, video?: bool}               -> string
    calls status {acc: jid}                                     -> CallsStatus

    ConferenceInfo = {focus: bool, users: [ConferenceUser], entity?: string, subject?: string,
                      user_count?: int, version?: int, ...}
    ConferenceUser = {endpoints: [ConferenceEndpoint], entity: string, display?: string, ...}
    ConferenceEndpoint = {entity: string, display?: string, media?: [ConferenceMedia],
                          status?: string, ...}
    ConferenceMedia = {id: string, display?: string, status?: string, type?: string, ...}
    CallRow = {audio_muted: bool, held: bool, peer_audio_muted: bool, peer_held: bool,
               peer_ringing: bool, peer_video_muted: bool, video_local: bool, video_muted: bool,
               video_remote: bool, category?: ContentCategory, encryption?: string, group?: jid,
               omemo_trust?: string, peer?: string, sas?: [int], sas_emoji?: [string],
               sas_names?: [string], sid?: string, state?: string, ...}
    ContentCategory = "camera" | "screen"
    CallsStatus = {backends: {string: string}, media: MediaStatus, screen?: bool}
    MediaStatus = {backend: string, fallback: bool, reason: string, requested: string}
    IceServer = {credential: string, urls: string, username: string, ...}

- `accept`: Answer an incoming call.
- `audio_level`: The page's peer connection's audio levels now (the remote media backend; since 1.3.0, optional): tacky::media keeps them for its audioLevel, which a group call's speaking indicator (groupcall \<AudioLevels\>) asks. Four a second at most is plenty. A report for no pc is dropped.
- `conference_info`: The conference information a call's mixer last sent (XEP-0298 Coin over RFC 4575, since 1.2.0): whether the peer said it mixes the call, and who is on it through the peer and what each sends, merged by version from the documents the peer sent. Empty `users` when the peer sent none. The users' URIs are the mixer's words, not verified. An error for an unknown call.
- `data_low`: The page's data channel drained below its low-water mark (the remote media backend).
- `data_message`: A data channel message the page received, base64.
- `data_state`: The page's data channel opened, closed or failed.
- `frame_state`: A frame cryptor's state changed on the page (the remote media backend's frame E2EE): reaches the pc's owner as frameCryptorState. A report for no pc is dropped.
- `hangup`: End a call, ours or in progress.
- `hide`: Hide a call row from the chat's history.
- `history`: The account's logged calls, newest first, as message rows.
- `list`: Every call in flight.
- `local_candidate`: A local ICE candidate from the page's peer connection (the remote media backend).
- `local_description`: The page's local SDP description (the remote media backend). Mid-call, once the session stands, a new offer is a renegotiation (since 1.2.0): an m-section the session lacks goes to the peer in a content-add, one it rejects (port 0) in a content-remove, and the answer comes back as MediaRemote (type answer), the new m-sections rejected when the peer did not take them; an answer after a MediaRemote offer becomes a content-accept or content-reject. \<Renegotiated\> reports each.
- `media_failed`: The page could not set up the media for a call.
- `media_state`: The page's peer connection state (RTCPeerConnectionState).
- `media_track`: A track the page's peer connection receives (the remote media backend; since 1.3.0): an SFU subscriber's (\<MediaOpen\> -sfu subscriber), each one, reaches the pc's owner as its track event; a MatrixRTC call's participant then shows that track id as their stream. A one-to-one call's page need not report its peer's. A report for no pc is dropped.
- `reject`: Decline an incoming call.
- `set_devices`: Move a live call to another microphone or speaker.
- `set_hold`: Put a call on hold or take it off (XEP-0167 session-info \<hold/\>, \<unhold/\>): held, we neither send nor listen, and the peer is told. Needs the Jingle session to exist (after the session-initiate); an error before that or for a call that is not live. The host and remote backends leave muting their own tracks to the host.
- `set_mute`: Stop or resume sending audio, video or both on a call (XEP-0167 session-info \<mute/\>, \<unmute/\>, naming the contents of that medium, or unnamed for both), and tell the peer. The mic goes to zero gain and the camera stops where the backend owns them. Needs the Jingle session to exist; an error before that, for a call that is not live, or for a medium the call does not carry.
- `set_screen_share`: Share the screen on a live video call instead of the camera, or go back to the camera (XEP-0507, since 1.2.0): the call's video contents are marked with their category (slides for the screen, speaker for the camera) in a description-info, so the peer lays the video out as a screen; \<ScreenShare\> reports it. The pixels are switched apart from it: set_video source screen on an in-process backend that captures a screen (`calls status` screen), or the host's own capture into its track (a host or remote backend). An error on a call with no video or no session yet.
- `set_video`: Turn the local camera on or off on a live call; off is set_mute's video half, so the peer is told \<mute/\> for the video content once the session exists. On an audio call whose media backend is in-process and renegotiates (webrtc, since 1.2.0), on adds a video content: the camera is added and offered in a Jingle content-add, and \<Renegotiated\> says how it ended (rejected, the call goes on as audio). The page (remote backend) adds video by its own offer instead (local_description).
- `start`: Call a contact and answer the new call's session id.
- `status`: What calls run on: the media status and every media backend in the build.

Internal, the modules' own plumbing rather than an API: `apply_preferred_camera`, `apply_preferred_device`, `apply_volume`.

`ConferenceInfo`: A call's conference as its mixer describes it (XEP-0298 Coin over RFC 4575 conference-info). Since 1.2.0 (reserved at 1.1.6). `entity`: The conference's URI as the mixer names it. `focus`: Whether the peer said it mixes the call (\<conference-info xmlns='urn:xmpp:coin:1' isfocus='true'/\>). `subject`: The conference's subject, '' when none. `user_count`: How many users the mixer says are on the call, which may be more than it lists. `users`: The users listed. `version`: The version of the last document merged.

`ConferenceUser`: A user on a mixed call (RFC 4575 \<user/\>). Since 1.2.0 (reserved at 1.1.6). `display`: The name the mixer gives, '' when none. `endpoints`: The user's devices on the call. `entity`: The user's URI as the mixer wrote it (xmpp:, sip:, ...); not verified.

`ConferenceEndpoint`: A device of a user on a mixed call (RFC 4575 \<endpoint/\>). Since 1.2.0 (reserved at 1.1.6). `display`: Its name, '' when none. `entity`: The device's URI. `media`: What it sends. `status`: connected, disconnected, on-hold, muted-via-focus, pending, alerting, dialing-in, dialing-out or disconnecting (RFC 4575 §5.6.3).

`ConferenceMedia`: A stream an endpoint sends on a mixed call (RFC 4575 \<media/\>). Since 1.2.0 (reserved at 1.1.6). `display`: Its label for people, '' when none. `id`: The media's id within its endpoint. `status`: sendrecv, sendonly, recvonly or inactive, '' when not said. `type`: audio, video, text or message.

`CallRow`: A call in flight. `audio_muted`: We muted our audio (set_mute). `category`: Since 1.2.0. What the peer's video shows (XEP-0507): `camera`, or `screen` while it shares its screen (its video's category slides); absent on a call without video. `encryption`: `none`, or `omemo` once the peer's DTLS fingerprint was opened with OMEMO. `group`: For one leg of a group call (see `groupcall`) the call's room; `""` for a one-to-one call. A leg never rings: it has no \<Outgoing\> or \<Incoming\>, and its \<Active\>, \<Ended\>, \<Failed\>, \<Warning\>, \<VideoTrack\>, \<VideoPreview\> and \<VideoEnded\> are the group call's, by the sid `groupcall <PeerJoined>` gave. Leave legs out of one-to-one call screens. `held`: We put the call on hold (set_hold). `omemo_trust`: The sealing device's trust (`undecided|trusted|...`) when `encryption` is `omemo`. `peer`: Bare, as the events report it. `peer_audio_muted`: The peer muted its audio (\<PeerState\>). `peer_held`: The peer has us on hold (\<PeerState\>). `peer_video_muted`: The peer muted its video (\<PeerState\>). `sas`: The short authentication string once both DTLS fingerprints are known (calls.tcl, "The SAS"): seven indices into the SAS emoji, and the emoji and names they stand for, in order. On a call to a gateway's user, once the gateway sent its network's emoji (calls.tcl, "A gateway's SAS", since 1.1.15): no indices, those emoji (Telegram's four), and empty names. `state`: `proposed|ringing|proceeded|new|connecting|active`; nothing terminal is ever listed. `video_muted`: We muted our video (set_mute, set_video off).

`ContentCategory`: What a call's video shows (XEP-0507 Jingle Content Category): `camera` or `screen`. Since 1.2.0 (reserved at 0.9.9-alpha6).

`CallsStatus`: What calls run on (calls status). `backends`: media backends: name -\> open, available or loadable. `screen`: Since 1.2.0: calls share a screen here (set_video source screen): the in-process webrtc backend on desktop Linux, through xdg-desktop-portal and PipeWire. 0 on the page's backend (it shares its own), Android, Windows and macOS.

`MediaStatus`: Which media backend runs (media status). `backend`: The backend open, "" when none opened: the one asked for would not open at startup, the client started all the same, and calls are unavailable (`reason` says why; calls start and accept, groupcall start and join answer an error). `fallback`: Always 0: one native backend per build, and a backend that will not open leaves media unavailable, never a switch to another (webrtc and datachannel were each other's fallback until 2026-10-05). Kept so a host that reads it still finds it. `reason`: Why the backend would not initialise, "" when it did. `requested`: The backend -media-backend named: webrtc, datachannel, host, remote or auto (whichever of webrtc and datachannel this build carries; `backend` says which opened). The old names (its first name, another-rtc and rtc) are reported as datachannel, which they are read as.

`IceServer`: A STUN/TURN server.

Events:

    calls <Active> {acc: jid, sid?: string, since?: timestamp_us}
    calls <ConferenceInfo> {acc: jid, info: ConferenceInfo, sid: string}
    calls <Encryption> {acc: jid, device?: int, encryption?: string, fingerprint?: string,
                        sid?: string, trust?: string}
    calls <Ended> {acc: jid, duration_ms?: int, video?: bool}
    calls <Failed> {acc: jid, duration_ms?: int, reason?: string, video?: bool}
    calls <Incoming> {acc: jid, from?: jid, sid?: string, video?: bool}
    calls <MediaAddScreen> {acc: jid, sid: string}              dynamic
    calls <MediaAddVideo> {acc: jid, sid: string}               dynamic
    calls <MediaData> {acc: jid, b64?: string}                  dynamic
    calls <MediaFrameCryptor> {acc: jid, direction: string, enabled: bool, mid: string,
                               participant: string, ring: string, sid: string, track: string,
                               room?: jid}   dynamic
    calls <MediaFrameKey> {acc: jid, index: int, key: string, participant: string, ring: string} dynamic
    calls <MediaFrameKeyIndex> {acc: jid, index: int, participant: string, ring: string} dynamic
    calls <MediaFrameRatchet> {acc: jid, index: int, participant: string, ring: string} dynamic
    calls <MediaFrameTransform> {acc: jid, ctx: string, fn: string, sid: string} dynamic
    calls <MediaKeyRingClose> {acc: jid, ring: string}          dynamic
    calls <MediaKeyRingOpen> {acc: jid, ring: string, failure_tolerance?: int,
                              key_derivation?: string, key_ring_size?: int, ratchet_salt?: string,
                              ratchet_window?: int}   dynamic
    calls <MediaOpen> {acc: jid, data?: bool, ice_servers?: [IceServer], participant?: jid,
                       relay_only?: bool, room?: jid, sfu?: string, video?: bool}   dynamic
    calls <MediaPreviewClose> {acc: jid, preview: string, participant?: string, room?: jid} dynamic
    calls <MediaPreviewOpen> {acc: jid, preview: string, participant?: string, room?: jid} dynamic
    calls <MediaRemoveScreen> {acc: jid, sid: string}           dynamic
    calls <MediaSifTrailer> {acc: jid, ring: string, trailer: string} dynamic
    calls <Outgoing> {acc: jid, sid?: string, to?: jid, video?: bool}
    calls <PeerState> {acc: jid, audio_muted: bool, held: bool, sid: string, video_muted: bool}
    calls <Renegotiated> {acc: jid, sid: string, video_local: bool, video_remote: bool,
                          reason?: string, rejected?: bool}
    calls <Ringing> {acc: jid, sid?: string}
    calls <ScreenShare> {acc: jid, enabled: bool, jid: jid, sid: string}
    calls <Security> {acc: jid, device?: int, dtls_local?: string, dtls_remote?: string,
                      encryption?: string, fingerprint?: string, sas?: [int], sas_emoji?: [string],
                      sas_names?: [string], sid?: string, trust?: string}
    calls <VideoEnded> {acc: jid, mid?: string, sid?: string}
    calls <VideoPreview> {acc: jid, direction?: string, sid?: string}
    calls <VideoTrack> {acc: jid, direction?: string, mid?: string, sid?: string}
    calls <Warning> {acc: jid, reason?: string, sid?: string}

- `<Active>`: A call connected: its media path is up. Again after an ICE restart, with the same `since`.
- `<ConferenceInfo>`: The peer of a call announced itself a mixer or not (its session-initiate, session-accept or a session-info), or sent new conference information (XEP-0298); the whole merged state.
- `<Encryption>`: A call's encryption was established.
- `<Ended>`: A call ended.
- `<Failed>`: A call failed. Since 1.2.4 also when the media backend refuses the peer's session-accept (the call's first answer, before media connected): `reason` is `session-accept rejected: ` and the backend's words, and the peer gets a session-terminate `<failed-application/>` with the same text; before, that was a \<Warning\> and the call rang on.
- `<Incoming>`: A call is ringing here. One call at a time: a propose while any call is up (a group call's legs included) never rings; it is rejected with `busy` and reaches the host as `<Ended>` with outcome `missed`. Since 1.3.0 also an XEP-0482 invite to a direct Jingle session (\<invite\>\<jingle sid/\>\</invite\>, its row a `call_invite` with `sid` and no room), arriving live in a 1:1 chat: `accept` answers it with XEP-0482's \<accept/\> (no \<proceed/\>) and takes the session-initiate with that sid from the JID the invite names (else its sender), `reject` with \<reject/\>, and the inviter's \<retract/\> ends it missed; one arriving while a call is up is stored and does not ring.
- `<MediaAddScreen>`: Share a screen on an SFU publisher that is up (the remote media backend; since 1.3.0): ask the user for one (getDisplayMedia), add it as one more send-only video track whose msid track id is `screen` (the cid the call's server was told), then report the new offer with local_description. A MatrixRTC call's groupcall set_screen_share.
- `<MediaAddVideo>`: Add the camera to an SFU publisher opened without video (the remote media backend; since 1.3.0): send-only, then report the new offer with local_description. The camera turned on mid-call in a MatrixRTC call joined without it.
- `<MediaData>`: Data channel bytes for the page (the remote media backend).
- `<MediaFrameCryptor>`: Run a pc's sender (send) or a receiver (recv) through the key ring as a participant's frames, or stop (enabled false: frames pass unchanged). Said of a pc before its \<MediaOpen\> it follows that event. The page reports each state change with frame_state.
- `<MediaFrameKey>`: Key material for a participant at an index (the remote media backend's frame E2EE): 32 bytes, base64. The current index for that participant does not change (\<MediaFrameKeyIndex\> does).
- `<MediaFrameKeyIndex>`: The index a participant's frames are encrypted under from now on (ours: what we send with once every peer has the key).
- `<MediaFrameRatchet>`: Ratchet a participant's key at an index once (HKDF over the material with the same salt).
- `<MediaFrameTransform>`: Pass every frame of a pc through the library's own frame transform (the remote media backend with -frame-e2ee transform): a function and its context in the library's wasm module, tacky-media's frame transform ABI 1.6; fn 0 takes it off.
- `<MediaKeyRingClose>`: Forget a key ring's keys; its cryptors stop.
- `<MediaKeyRingOpen>`: The page should open a key ring for LiveKit's frame E2EE (the remote media backend with -frame-e2ee cryptor): a per-participant key provider, not shared-key, each key imported raw as HKDF material, with these parameters and no magic bytes. Every key and cryptor event names the ring; \<MediaKeyRingClose\> ends it.
- `<MediaOpen>`: The page should open its peer connection (the remote media backend).
- `<MediaPreviewClose>`: The page should stop showing the self-view it opened under `preview` and let go of the camera once no preview or call holds it (the remote media backend, tacky::media closePreview). Nothing is answered.
- `<MediaPreviewOpen>`: The page should show the camera as a self-view under `preview`, with no peer connection (a group call's own tile, which outlives every leg), until \<MediaPreviewClose\> with that name (the remote media backend, tacky::media openPreview). It is the one camera every call's sender also uses (a clone of its track each), so a call ending does not stop it; the page picks the camera. Nothing is answered: the page renders the self-view and shows a camera that will not open itself. An open for a name already open is not sent again.
- `<MediaRemoveScreen>`: Stop the screen \<MediaAddScreen\> shared and take its track off the pc, then report the new offer with local_description (the remote media backend; since 1.3.0).
- `<MediaSifTrailer>`: The SFU's trailer for frames it injects in the clear: such a frame is passed, never decrypted.
- `<Outgoing>`: Our call is out.
- `<PeerState>`: The peer put the call on hold or took it off, or muted or unmuted its audio or video (XEP-0167 session-info; \<active/\> clears all three). Carries the whole state after the change.
- `<Renegotiated>`: A renegotiation of a running one-to-one call is over (XEP-0166 content-add, content-accept, content-reject, content-remove): ours after a mid-call local_description offer, or the peer's after the answer to its MediaRemote offer. Says whether the call now has a video content we send on and one the peer sends on.
- `<Ringing>`: The peer's device is ringing.
- `<ScreenShare>`: A side of a call started or stopped sharing its screen (XEP-0507 content category): ours after set_screen_share, the peer's from its session-initiate, session-accept or description-info.
- `<Security>`: A call's security: fingerprints and the SAS words.
- `<VideoEnded>`: A video track ended.
- `<VideoPreview>`: The local preview started.
- `<VideoTrack>`: A video track started.
- `<Warning>`: Something about a call the user should know.

### Adding and removing video in a running call

A 1:1 call can gain or lose a video content (a camera or a shared
screen) after it started, on a media backend with the `renegotiate`
capability: `remote` and `webrtc` (not `datachannel`). On `remote` it is
the host's own renegotiation of its peer connection:

- To add video, the host adds a video track, makes a new offer and sets
  it, then reports it with `local_description -type offer`. Tacky sends a
  Jingle content-add for the new m-section. The peer's content-accept
  comes back as `<MediaRemote> -type answer`. A content-reject, an error
  reply or 30 s of silence also comes back as an answer, with that
  m-section rejected (port 0). The audio is not touched.
- When the peer adds video, the host gets `<MediaRemote> -type offer` and
  answers it as it answered the first offer. A kept m-section becomes a
  content-accept. One the host stopped before answering becomes a
  content-reject.
- An offer with an m-section rejected is a content-remove. The peer's
  content-remove comes as an offer with that m-section rejected.
- Camera off needs no renegotiation: `set_mute -media video` keeps the
  content and tells the peer it is muted.

`<Renegotiated>` ends each exchange with `video_local` and `video_remote`.
It carries `rejected` when the host's own offer was not taken. Only one
renegotiation runs at a time, so offer only once the call is `<Active>`
and the previous one has ended. If the two sides add video at the same
moment, both are rejected; try again. `set_screen_share` needs a video
content, so call it after video was added. A group call's leg and a Matrix
call do not renegotiate.

On `webrtc` Tacky holds the peer connection, so the host only asks.
`set_video -on 1` on an audio call adds the camera: Tacky adds the video
track, sends the content-add and applies the answer, and `<VideoPreview>`,
`<VideoTrack>` and `<Renegotiated>` follow as for a video call. When the
peer adds video, Tacky accepts it with our camera off and tells the peer
it is muted; `set_video -on 1` turns the camera on. When video ends by
a content-reject or a content-remove, the camera is released, and
`<VideoEnded>` arrives once the call has no video left. On a backend
that cannot renegotiate, `set_video` on an audio call answers with
`<Renegotiated> -rejected 1` and the call continues.

On `webrtc` on desktop Linux, Tacky can also send a screen instead of the
camera: `set_video -on 1 -source screen` asks the desktop portal, where the
user picks a screen or a window, and sends it on the same video content
(an audio call gets one, as for the camera). `-source camera` goes back;
`-on 0 -source camera` goes back with the camera off, so the screen is
let go (the portal session ends) rather than kept muted.
`calls status` says `screen 1` where this works. Mark the content with
`set_screen_share` as for any shared screen. If the user cancels the
picker or stops sharing from the system, our video is muted and the host
gets `<ScreenShare>` for itself with `enabled 0` and a `<Warning>`. Turning
the camera on again opens the camera. Android, Windows and macOS have no
screen source yet, and the `remote` backend's host shares its own.

### Frame encryption on the app's or the page's WebRTC

Since 1.3.0 a call through an SFU encrypts every media frame with keys
Tacky manages, in LiveKit's frame format. With the `host` or `remote`
backend the frames are in the host's own WebRTC, so the host says what it
can do with `-media-frame-e2ee` when it creates Tacky:

- `cryptor`: its stack has a LiveKit-compatible frame cryptor
  (LiveKit's `LiveKitWebRTC` on iOS, livekit-client's e2ee worker in a
  browser). Tacky sends it the keys and tells it which track belongs to
  whom; the host reports each cryptor's state back.
- `transform`: its stack hands each encoded frame to a function Tacky
  gives it, and the keys stay inside Tacky.

A host that names neither cannot join an encrypted SFU call; Tacky warns
instead of sending clear frames. The verbs and events are in the handbook
(`media <HostCommand>`, `calls <MediaFrameKey>` and the rest).

An SFU call runs two peer connections, one that only sends and one that
only receives. Tacky names the leg when it asks for each (`sfu publisher`
or `sfu subscriber`), and the host can say what its connections handle
with `-media-sfu-caps`: `multiReceive` (many incoming tracks on one
connection), `recvonlyOffer` (the server's offers of receive-only lines)
and `sendonly`.

The page reports each track its receiving connection gets with
`calls media_track`; the track id it gives is what that participant's
tile shows (their `stream` in `groupcall <State>`). Turning the camera on
in a call joined without it adds a video line to the sending connection:
the page is asked with `calls <MediaAddVideo>` and answers with a new
offer. The iOS app's backend does not renegotiate, so there the camera
stays off and Tacky warns.

### Who speaks, who is muted

Since 1.3.0 a group call says who speaks with `groupcall <AudioLevels>`,
at most four times a second, and each participant's row in
`groupcall <State>` says whether their microphone and camera are muted.
A Matrix call takes both from its server. A Muji call takes the mute from
each leg's Jingle and the levels from the media: the webrtc backend
measures them, the app and the page may report them (`media host_event`
`audioLevel`, `calls audio_level`), and datachannel does not.

## groupcall

Group calls (XEP-0272 Muji, XEP-0482 call invites): a call is a MUC room -- a room of its own for a call started here (hosted), or a group chat for one started in it (in-room) -- and every participant holds one Jingle session (a `calls` leg) with every other: a mesh. This module decides who calls whom and when; the media of each leg is the calls module's. Since 1.2.1, in a chat whose OMEMO is on, our XEP-0482 invites and answers (start's and invite's \<invite/\>, join's accept, decline's reject, leave's left or retract) go inside an OMEMO 2 envelope (XEP-0420), nothing of them beside the ciphertext, never in the clear: to the chat's devices on an OMEMO 2 list and ours, a device on the OMEMO 0.3 list alone (Dino's today) left out, since 0.3 seals a body's text and nothing else. A chat with no OMEMO 2 device to reach gets nothing: `start` and `invite` refuse it (errorcode {TACKY GROUPCALL ENCRYPTED}), an answer is withheld with a \<Warning\>. A contact with no OMEMO at all, where the chat's default turned it off, and a chat whose OMEMO is off get them in the clear as before. An enveloped invite or answer is read as a clear one is, and clear ones are still read. Since 1.3.0 a call in a Matrix chat (a chat through a gateway whose disco#info carries urn:tacky:matrix-rtc:0, docs/protocol/matrix-rtc-0.md) is a MatrixRTC call, Element Call's and Element X's: the room's membership events, a LiveKit SFU (the call's focus) and frames encrypted end to end with keys sent over Olm; every verb here works on it with the chat's bare JID as `jid` (start, join, leave, decline, set_video, status, participants, list, in_call, get, and since 1.3.0 set_screen_share for it alone; invite is refused, a Matrix call has none), and its events carry `kind` `matrixrtc` and the `focus`. Work in progress: it needs the native tacky::matrixrtc and a media backend with frame access (media ABI 1.6); without them `start` and `join` refuse.

    groupcall decline {acc: jid, chat: jid, id?: string}        -> string
    groupcall get {acc: jid, chat?: jid, jid?: jid}             -> [GroupcallState]
    groupcall in_call {acc: jid, jid: jid}                      -> bool
    groupcall invite {acc: jid, jid: jid, to: jid}              -> string
    groupcall join {acc: jid, chat?: jid, id?: string, jid?: jid, message_id?: string, video?: bool} -> string
    groupcall leave {acc: jid, jid: jid}                        -> string
    groupcall list {acc: jid}                                   -> [GroupcallCall]
    groupcall participants {acc: jid, jid: jid}                 -> [GroupcallParticipant]
    groupcall set_screen_share {acc: jid, enabled: bool, jid: jid} -> string
    groupcall set_video {acc: jid, jid: jid, on: bool}          -> string
    groupcall start {acc: jid, chat: jid, video?: bool}         -> string
    groupcall status {acc: jid, jid: jid}                       -> GroupcallStatus

    GroupcallState = {camera: bool, chat: jid, count: int, hosted: bool, jid: jid,
                      participants: [GroupcallStateParticipant], phase: string,
                      preview: GroupcallPreview, reason: string, since: timestamp_us, video: bool,
                      warning: string, declined?: [jid], focus?: GroupcallFocus, kind?: string,
                      screen?: bool, ...}
    GroupcallFocus = {type: string, url: string, server_name?: string, ...}
    GroupcallStateParticipant = {jid: jid, joined: bool, leg: string, nick: string, reason: string,
                                 stream: string, video: bool, warning: string, audio_muted?: bool,
                                 device?: int, encrypted?: bool, encryption?: string,
                                 fingerprint?: string, sas?: [int], sas_emoji?: [string],
                                 sas_names?: [string], screen?: string, trust?: string,
                                 video_muted?: bool, ...}
    GroupcallPreview = {id?: string, name?: string, ...}
    GroupcallCall = {count: int, hosted: bool, jid: jid, mode: string, video: bool, chat?: jid,
                     focus?: GroupcallFocus, kind?: string, preview?: GroupcallPreview, ...}
    GroupcallParticipant = {audio: bool, nick: string, preparing: bool, state: string, video: bool,
                            jid?: jid, sid?: string, ...}
    GroupcallStatus = {active: bool, count: int, joined: bool, mode: string, kind?: string, ...}
    GroupcallLevel = {jid: jid, level: double, nick: string, ...}

- `decline`: Turn down a stored call invite: the chat hears an XEP-0482 reject, the row reads `declined`. Does nothing for a row that is not a pending call invite. Since 1.2.1 the reject goes inside an OMEMO 2 envelope in a chat whose OMEMO is on; where nothing can read it sealed it is withheld, the row declined all the same and a groupcall \<Warning\> saying so. Since 1.3.0 a MatrixRTC ring's row sends MSC4310's decline (`org.matrix.msc4310.rtc.decline`, an m.reference to the ring) to the Matrix room instead of a reject, which stops the caller ringing and, in a DM, ends its call.
- `get`: The \<State\> of every call with something to show, as it stands: what a host re-seeds from after a restart or a reattach. A room with nothing to show (no call, or one we never saw) is left out.
- `in_call`: Whether we are in (or joining) the room's call.
- `invite`: Invite someone to a call (XEP-0482, a message to their bare JID; a courtesy, not a ring). For a hosted call they are first made a member of its room, which only works while we may (we started it). Since 1.2.1, when OMEMO is on for the chat with them the invite goes inside an OMEMO 2 envelope to their OMEMO 2 devices alone; with none it is refused (errorcode {TACKY GROUPCALL ENCRYPTED}), never sent in the clear.
- `join`: Join a group call: one held in a group chat we are in (`jid` the room), a hosted call's room (`jid`, entered hidden under a random nick of this device's), or the call a stored `call_invite` message points at (`chat` and `message_id`, which also settle that row and answer the inviter's chat with an XEP-0482 accept). We announce \<preparing/\>, then the payload types the room agrees on, and set up one session with every participant: \<Joined\>, \<PeerJoined\> per participant. A failure is \<Left\> with the reason (not on the guest list, the call has ended, not connected, ...). An error when neither `jid` nor a call invite at `chat`/`timestamp` names a call, and (since 1.1.9) when `chat` is given and the room is on no service that chat's calls could use (as `start` judges: our own domain or a subdomain, a contact's domain or a subdomain for a 1:1 chat, the group chat's own service): the invite's sender chose it, and joining would send our presence and microphone there. Joining a call we are in or entering does nothing. Since 1.2.1 the accept goes inside an OMEMO 2 envelope in a chat whose OMEMO is on; where nothing can read it sealed it is withheld with a \<Warning\>, and the join goes on.
- `leave`: Leave a call: our room presence loses its \<muji/\> first (XEP-0272 §4), then every leg is hung up; a hosted call's room is left and its chat told (XEP-0482 left, or retract for a call we started that nobody came to). \<Left\> reason `left`. Leaving while still entering stops there. Since 1.2.1 the left or retract goes inside an OMEMO 2 envelope in a chat whose OMEMO is on, or is withheld with a \<Warning\> where nothing can read it sealed.
- `list`: Every call we are in (past preparing).
- `participants`: Every occupant announcing the room's call, with our leg to each.
- `set_screen_share`: Share our screen in a MatrixRTC call, or stop (since 1.3.0): one more video track on our publisher, announced to the call's server as LiveKit's TrackSource SCREEN_SHARE so the others lay it out as a screen, its frames encrypted as the camera's; \<ScreenShare\> tells it. The pixels are the media backend's: the page captures the screen itself (calls \<MediaAddScreen\>, \<MediaRemoveScreen\>); the webrtc backend shares the screen the user picks on the publisher's one video sender, so only in a call joined without the camera (and the camera cannot be added after); the host app's media does not renegotiate and is refused. An error outside a call we are in, on a backend that cannot, and on a Muji call (its legs share the screen with calls set_screen_share); a build without MatrixRTC answers a Matrix chat's {TACKY NOT_BUILT matrixrtc}.
- `set_video`: Turn our camera off or on in every leg of the call (the peers hear a \<mute/\>). Video is set up at join; this does not add it to a call joined without.
- `start`: Start a group call from a chat: a room of its own is made for it (members-only, real JIDs shown, not persistent, not public; on the chat's own MUC service, else ours), everyone in the chat is admitted as a member, an XEP-0482 invite is posted to the chat, and we join it as `join` does: \<Started\>, then \<Joined\>. The request fails at once when offline (the reply is the error `not connected`) or without a media backend; \<StartFailed\> is for what fails after the reply, such as no room anywhere to hold the call. If the chat's newest call invite points at a room that is still there (asked with disco#info), that call is joined instead, with no \<Started\>. Since 1.2.1, in a chat whose OMEMO is on the invite goes inside an OMEMO 2 envelope to the chat's OMEMO 2 devices; a chat with none (a contact whose devices speak OMEMO 0.3 alone) is refused with errorcode {TACKY GROUPCALL ENCRYPTED} and words a host can show (`the contact's client cannot receive an encrypted call invite, ...`), nothing made or sent.
- `status`: The room's call: whether anyone is in it, whether we are, and how many.

Internal, the modules' own plumbing rather than an API: `apply_preferred_camera`.

`GroupcallState`: A room's group call in one snapshot, as \<State\> and `get` give it: the room-level numbers, ours and every participant's leg. `camera`: Our camera is on: `video` at the join, then as set_video turns it. `chat`: The chat the call belongs to (see GroupcallCall.chat); `""` when none. `count`: Occupants announcing the call (not merely preparing), us included. `declined`: Since 1.3.0, a MatrixRTC call in a room that we started: the members who declined our ring (MSC4310), their JIDs at the gateway; the call goes on. Absent for a Muji call. `focus`: Since 1.3.0, a MatrixRTC call's: the server the call runs on, once chosen. `hosted`: The call has a room of its own (see GroupcallCall.hosted). `jid`: The call's room: the id every groupcall method and event uses. `kind`: Since 1.3.0. `matrixrtc` for a Matrix chat's call (MatrixRTC); absent for a Muji call. `participants`: Every occupant announcing the call or preparing to, us left out; empty when ended. `phase`: `idle`: a call in a group chat of ours that we are not in (the banner's); `joining`: we are entering its room or preparing; `live`: we have announced ourselves; `ended`: we are out, or never got in, sent once. `preview`: Our self-view for the whole call (see GroupcallCall.preview); empty when none. `reason`: With `ended`, why, as \<Left\> says it; `""` for our own leave. `screen`: Since 1.3.0, a MatrixRTC call's: we share our screen (set_screen_share). `since`: When we announced ourselves, 0 before. `video`: We joined with video. `warning`: The call's last \<Warning\>, `""` when none.

`GroupcallFocus`: Since 1.3.0. The server a MatrixRTC call runs on, as the call's members name it: a LiveKit SFU behind an lk-jwt-service (generation A) or a MatrixRTC transport (generation B). `server_name`: Generation B: the Matrix server that owns the transport. `type`: `livekit` (generation A: `url` the SFU the JWT service named, its own URL before that) or `m.livekit` (generation B). `url`: The SFU's (or the JWT service's) URL.

`GroupcallStateParticipant`: One occupant in a GroupcallState. `audio_muted`: Since 1.3.0. They muted their microphone: XEP-0167 \<mute/\> on our leg with them (a Muji call), their microphone track muted at the call's server (a MatrixRTC call); false otherwise. `device`: Since 1.0.7. With `omemo`, the OMEMO device that sealed their fingerprint (calls \<Security\> device); null with `none`. `encrypted`: Since 1.3.0, a MatrixRTC call's: a frame key of theirs came over Olm, so their media can be decrypted. `encryption`: Since 1.0.7. The leg's verdict, as its calls \<Encryption\> and \<Security\> say it: `omemo` once their DTLS fingerprint came sealed with OMEMO and was opened (both of us announced a device in the call's presence), `failed` when the leg failed closed on its seal (a sealed fingerprint that would not open, or one sealed or plain against what was announced; with `leg` failed, and not dialled again; since 1.2.0 not for a seal only our own broken OMEMO session could not read, which heals: that leg is dialled again), else `none`. Absent until the leg's \<Security\> (or \<Encryption\>) came, and with no leg. `fingerprint`: Since 1.0.7. With `omemo`, that device's identity fingerprint, for the badge (calls \<Security\> fingerprint); `""` with `none`. `jid`: Their real bare JID; `""` in a room that hides it. `joined`: They have announced the call (past \<preparing/\>). `leg`: Our leg with them: `expected` (none yet, or we are not in the call), `connecting`, `active`, `ended` (it ended while they stay in the call) or `failed` (it failed, or the room hides their address). `nick`: Their nick in the call's room. `reason`: With `ended` or `failed`, why; `""` otherwise. `sas`: Since 1.0.7. The leg's short authentication string once both DTLS fingerprints are known: seven indices into the SAS emoji, as calls \<Security\> gives them, sealed or not. Absent before. `sas_emoji`: Since 1.0.7. The SAS as emoji (calls \<Security\> sas_emoji). `sas_names`: Since 1.0.7. The SAS emoji's names (calls \<Security\> sas_names). `screen`: Since 1.3.0, a MatrixRTC call's: their shared screen's incoming video, as `stream` names the camera's (a frame stream's name, or the page's track id); `""` while they share none or before it plays. `stream`: Their incoming video: a frame stream's name, or on the host backend the track's id, or (since 1.3.0, a MatrixRTC call) on the page the track id it reported with calls media_track; `""` without. `trust`: Since 1.0.7. With `omemo`, that device's trust (calls \<Security\> trust); `""` with `none`. `video`: They announced a video content. `video_muted`: Since 1.3.0. They turned their camera off, as audio_muted says it of the microphone. `warning`: The leg's last calls \<Warning\>, cleared when its media comes up again.

`GroupcallPreview`: The whole call's self-view: a video channel, as `calls <VideoPreview>` names one; empty when there is none. `id`: A host-rendered channel's id (the host backend: the preview's name, as `media <HostCommand> openPreview` gave it). `name`: A frame stream's name (a backend writing rtc-mv streams).

`GroupcallCall`: A group call we are in. `chat`: The chat the call belongs to: the chat a hosted call was started from or invited in (bare, no `?join`), or the room itself for a call held in a group chat; `""` when unknown. `count`: Participants announcing the call, us included. `focus`: Since 1.3.0, a MatrixRTC call's: the server the call runs on, once chosen. `hosted`: The call has a room of its own (made for it, hidden from the chat list), rather than being held in a group chat. `jid`: The call's room: the id every groupcall method and event uses. `kind`: Since 1.3.0. `matrixrtc` for a Matrix chat's call (MatrixRTC); absent for a Muji call. `mode`: `mesh`. Since 1.3.0 `sfu` for a MatrixRTC call. `preview`: Our self-view for the whole call, empty until it is up or without the backend's `preview` capability (then each leg's `calls <VideoPreview>` is the self-view). `video`: We joined with video.

`GroupcallParticipant`: One occupant announcing the call in its room presence (XEP-0272 \<muji/\>). `audio`: They announced an audio content. `jid`: Their real full JID as the room shows it; `""` in a room that hides it, and then no session can be made with them. `nick`: Their nick in the call's room. `preparing`: They are still preparing (\<preparing/\>), not yet announced. `sid`: The calls sid of our leg with them; `""` when there is none (yet). `state`: `none` (we are not in the call), `expected` (no leg yet, or it ended), the leg's `calls` state (`proceeded`, `new`, `connecting`, `active`), or `ended`. `video`: They announced a video content.

`GroupcallStatus`: A room's group call as we see it, in it or not. `active`: Someone is in the call (count \> 0). `count`: Occupants announcing the call (not merely preparing), us included. `joined`: We are in it and have announced ourselves (past preparing). `kind`: Since 1.3.0. `matrixrtc` for a Matrix chat's call (MatrixRTC); absent for a Muji call. `mode`: How the media flows: `mesh` (one session per pair of participants) for a Muji call; since 1.3.0 `sfu` (every participant to the call's server) for a MatrixRTC call.

`GroupcallLevel`: Since 1.3.0. One participant's audio level in groupcall \<AudioLevels\>. `jid`: Their real bare JID as the call's rows have it; `""` in a room that hides it. `level`: 0 (silence) to 1 (full scale), linear as WebRTC's audioLevel. `nick`: Their nick, as in GroupcallStateParticipant.

Events:

    groupcall <AudioLevels> {acc: jid, jid: jid, levels: [GroupcallLevel], self: double,
                             kind?: string}
    groupcall <Changed> {acc: jid, active: bool, count: int, jid: jid, joined: bool, chat?: jid,
                         kind?: string}
    groupcall <Invited> {acc: jid, chat: jid, from: jid, jid: jid, timestamp: timestamp_us,
                         video: bool, id?: string, kind?: string}
    groupcall <Joined> {acc: jid, jid: jid, chat?: jid, focus?: GroupcallFocus, kind?: string}
    groupcall <Left> {acc: jid, jid: jid, reason: string, chat?: jid, kind?: string}
    groupcall <PeerJoined> {acc: jid, jid: jid, nick: string, peer: jid, sid: string, video: bool,
                            kind?: string}
    groupcall <PeerLeft> {acc: jid, jid: jid, nick: string, peer: jid, reason: string, sid: string,
                          kind?: string}
    groupcall <ScreenShare> {acc: jid, enabled: bool, jid: jid, nick: string, peer: jid, self: bool,
                             sid: string, kind?: string}
    groupcall <StartFailed> {acc: jid, chat: jid, reason: string, kind?: string}
    groupcall <Started> {acc: jid, chat: jid, jid: jid, focus?: GroupcallFocus, kind?: string}
    groupcall <State> {acc: jid, camera: bool, chat: jid, count: int, hosted: bool, jid: jid,
                       participants: [GroupcallStateParticipant], phase: string,
                       preview: GroupcallPreview, reason: string, since: timestamp_us, video: bool,
                       warning: string, declined?: [jid], focus?: GroupcallFocus, kind?: string,
                       screen?: bool}
    groupcall <VideoPreview> {acc: jid, jid: jid, chat?: jid, id?: string, name?: string}
    groupcall <Warning> {acc: jid, jid: jid, reason: string, code?: string, kind?: string}

- `<AudioLevels>`: Who speaks, for a speaking indicator (since 1.3.0): while we are in the call, at most four a second and only when a level changed (at two decimals). A Muji call asks each leg's media (tacky::media audioLevel: the webrtc backend measures it, the host app and the page report it if they do, datachannel does not), a MatrixRTC call says what its server's speaker updates say. Nothing is said while nothing is known.
- `<Changed>`: A room's call changed: someone came, went or finished preparing. Room-level, for every room we are in, in the call or not: what a "call in progress, join" banner watches.
- `<Invited>`: Someone else's call invite just arrived, live (never for our own, for room history or for the archive): the moment to ring. The `call_invite` message stored at `chat`/`timestamp` is the lasting record; answer it with `join` or `decline`.
- `<Joined>`: We are in the call: our presence announces it, and legs to everyone already in are on their way.
- `<Left>`: We are out of the call, or never got in: also after a join that failed, so a host showing "joining" always hears the end.
- `<PeerJoined>`: A leg to a participant exists: the sid every per-leg `calls` event of theirs carries.
- `<PeerLeft>`: A participant's leg is gone.
- `<ScreenShare>`: Someone in a MatrixRTC call started or stopped sharing a screen (since 1.3.0): ours after set_screen_share, a participant's as the call's server says their screen-share track came, went or was muted. Their screen's stream is GroupcallStateParticipant.screen once it plays.
- `<StartFailed>`: `start` could not make a room for the call; nothing was joined.
- `<Started>`: A call `start` made is up: its room exists and we are entering it.
- `<State>`: A room's call in one snapshot (GroupcallState), for a host that draws from one rather than from the events it is made of: at most once per room per event-loop turn, and only when it changed. `ended` goes out once, ahead of \<Left\>; a last `idle` with count 0 and no participants means nothing is left to show for the room.
- `<VideoPreview>`: Our self-view for the whole call is up (a backend with the `preview` capability): it runs while we are alone in the call and outlives every leg. Without the capability each leg's `calls <VideoPreview>` is the self-view.
- `<Warning>`: Something about the call the user should know; the call goes on.

## media

The media backend calls run on (webrtc, datachannel, host or remote, one per process; tacky_type's -media-backend also takes auto) and the host backend's event channel.

    media backend {}                                            -> string
    media backends {}                                           -> {string: string}
    media capabilities {}                                       -> {string: bool}
    media host_event {pc: string, type: string}                 -> string
    media list {}                                               -> [string]
    media status {}                                             -> MediaStatus

- `backend`: The media backend's name.
- `backends`: Every media backend compiled into this build and how far along it is: open, available (registered) or loadable (in the build, registered once its library is loaded).
- `capabilities`: What the media backend can do, flag to bool.
- `host_event`: An event from the host's own media stack (the host backend). Since 1.3.0 also frameCryptorState (track, participant, state) for a frame cryptor, and audioLevel (local, remote: 0 to 1 linear, -1 unknown), optional, a pc's audio levels for a group call's speaking indicator.
- `list`: The media backends this build offers.
- `status`: The media backend open, the one asked for (auto, when the build picked it) and why it would not open; fallback is always 0. A backend that would not open at startup does not stop the client: backend is "", reason says why, and calls are unavailable.

Events:

    media <HostCommand> {enabled?: bool, failureTolerance?: int, iceServers?: [string], index?: int,
                         inputVolume?: double, keyRingSize?: int, on?: bool, outputVolume?: double,
                         ratchetWindowSize?: int, relayOnly?: bool, sfu?: string, sharedKey?: bool,
                         volume?: double}

- `<HostCommand>`: A command for the host's media stack (the host backend). Since 1.3.0 also frame E2EE (setFrameTransform, openKeyRing, setFrameKey, setFrameKeyIndex, ratchetFrameKey, setSifTrailer, closeKeyRing, setFrameCryptor; tacky/media/media_host.tcl), with host_event frameCryptorState answering.

## audio

Audio devices and volumes for calls, process-wide; every account's live calls follow a change.

    audio engine {}                                             -> MediaEngine
    audio enumerate_devices {}                                  -> AudioEnumerateDevicesReply
    audio get_preferred_device {kind: string}                   -> string
    audio get_volume {kind: string}                             -> double
    audio set_preferred_device {id: string, kind: string}       -> string
    audio set_volume {kind: string, volume: double}             -> string

    MediaEngine = "native" | "remote"
    AudioEnumerateDevicesReply = {capture?: [AudioDevice], playback?: [AudioDevice], ...}
    AudioDevice = {default: bool, id?: string, name?: string, ...}

- `engine`: Which side holds the peer connection: `remote` for the browser, `native` otherwise.
- `enumerate_devices`: The capture and playback devices the media backend sees.
- `get_preferred_device`: The preferred capture or playback device id, empty for the default.
- `get_volume`: The volume of capture or playback, 1.0 when never set.
- `set_preferred_device`: Persist the preferred device and move every live call to it; emits \<PreferredDevice\>.
- `set_volume`: Persist a volume and apply it to every live call; emits \<Volume\>.

`MediaEngine`: Which side holds the peer connection (`audio engine`).

`AudioEnumerateDevicesReply`: A reply or event object; fields not listed arrive as strings.

`AudioDevice`: An audio device.

Events:

    audio <PreferredDevice> {id?: string, kind?: string}
    audio <Volume> {kind?: string, volume?: double}

- `<PreferredDevice>`: The preferred audio device changed.
- `<Volume>`: A volume changed.

## video

Cameras for video calls, process-wide.

    video enumerate_cameras {}                                  -> [CameraDevice]
    video get_preferred_camera {}                               -> string
    video set_preferred_camera {id: string}                     -> string

    CameraDevice = {facing?: int, id?: string, name?: string, ...}

- `enumerate_cameras`: The cameras the media backend sees.
- `get_preferred_camera`: The preferred camera id, empty for the backend's pick.
- `set_preferred_camera`: Persist the preferred camera and move every live video call to it.

`CameraDevice`: A camera the media backend sees.

Events:

    video <PreferredCamera> {id?: string}

- `<PreferredCamera>`: The preferred camera changed.

## push

XEP-0357 push targets this device wants registered with the account's server.

    push decrypt_envelope {acc: jid, envelope: base64}          -> PushEnvelope
    push disable {acc: jid, node?: string, serviceJid?: jid}    -> string
    push enable {acc: jid, node: string, options?: dict, serviceJid?: jid} -> string
    push remove_target {acc: jid, node: string, serviceJid?: jid}
    push set_public_target {acc: jid, module: string, node: string, serviceJid: jid, tag?: string} -> string
    push set_target {acc: jid, node: string, muteLists?: bool, options?: dict, serviceJid?: jid} -> string
    push support {acc: jid}                                     -> PushSupport
    push supported {acc: jid}                                   -> string

    PushEnvelope = {account: jid, kind: string, v: int, archive_id?: string, chat?: string,
                    count?: int, id?: string, media?: [string], name?: string, nick?: string, ...}
    PushSupport = {standard: string, tacky: [PushService]}
    PushService = {features: [string], jid: jid}

- `decrypt_envelope`: Open one apushEncrypted push envelope with this account's key and answer the summary in it. An envelope that does not open (not ours, forged, malformed) or whose summary is no JSON object with a kind is an error. Until 2026-10-07 the envelope was fpush's (label anotherim-fpush-encrypted-v1) and the reply its XML element (kind form\|call\|other, ns, attrs, fields, xml).
- `disable`: Send a XEP-0357 disable now.
- `enable`: Send a XEP-0357 enable now. Before 1.0.0-beta2 -node was optional and an enable without it went out node-less, which XEP-0357 does not allow.
- `remove_target`: Withdraw a declared push target.
- `set_public_target`: Declare a push target at a public App Server (apushd's public path, push.another.im) for an account whose own server has XEP-0357 but no App Server of ours. Runs the App Server's ad-hoc command urn:tacky:push:register:0 (push-module, node, tag) and takes the `secret` it answers, then declares the target as set_target does: persisted, enabled now and with every other target on each fresh session. Its enable's publish-options are pushModule, secret and apushTag (left out without a tag) and nothing else: never the mute lists, apushEncryptionPublicKey, apushCalls, apushRead or any other field, since the account's server forwards the form to the App Server (XEP-0357 §5). Answers "" once declared. An error when the account's server answered without urn:xmpp:push:0, when the command is refused (its text, the condition in parentheses, e.g. resource-constraint) or answers no secret; a refused command while the same target (service, node, module, tag) is declared keeps that one and its stored secret and answers "". Declaring it again runs the command again; an unchanged secret sends no second enable that session. `remove_target` withdraws it; `set_target` on the same service and node replaces it, and it replaces one.
- `set_target`: Declare a push target this device wants registered, persistently. Answers "" once the target is persisted (a tackymethod since 0.18.0-alpha1; before, a request sent with a token was answered only on an error).
- `support`: Push on the account: standard XEP-0357 on the account apart from our own App Servers on its server. A server with ejabberd's mod_push or Prosody's mod_cloud_notify and no App Server of ours answers standard `supported` and tacky \[\]: `set_public_target` is the way to push there.
- `supported`: Whether the server supports XEP-0357.

Internal, the modules' own plumbing rather than an API: `encryption_public_key_base64`, `targets`.

`PushEnvelope`: The summary sealed in an apush envelope (`push decrypt_envelope`), as anotherim-server's mod_apush writes it. `account`: The account the push is for. `archive_id`: A message: its archive id (XEP-0359 stanza-id), when it has one. `chat`: A message or a call: the chat, a bare JID, or room@service/nick for a room's private message. `count`: A message: how many from this chat the user was told of since they last wrote or read there. `id`: A message: its id; a call: the XEP-0353 session id. `kind`: `message`, `call` or `wake` (the server's keepalive, nothing to show). `media`: A call: `audio`, `video`. `name`: The user's roster name for the contact, else the sender's nick (XEP-0172); a room's name in the user's bookmarks. `nick`: A room's message: the occupant's nick. `v`: The summary's version, 2.

`PushSupport`: Since 1.2.17. Push on the account (`push support`): standard XEP-0357 apart from our own App Servers. `standard`: urn:xmpp:push:0 on the account's bare JID, as `push supported` answers: `supported`, `unsupported`, or `unknown` until the server answered this session. `tacky`: The services the account's server lists (search's sweep, `search services`) whose features name urn:tacky:push:\*; \[\] when none or the sweep has not answered yet.

`PushService`: Since 1.2.17. A push App Server of ours on the account's server (`push support`). `features`: Its disco#info features under urn:tacky:push: (urn:tacky:push:webpush:0, urn:tacky:push:fcm:0, ...), those alone. `jid`: The service's JID.

## log

The log file and levels, so a host writes into the same log as the backend.

    log get_file {}                                             -> string
    log get_level {obj?: string}                                -> string
    log get_native_level {source: string}                       -> string
    log read {bytes?: int, lines?: int}                         -> LogTail
    log set_enabled {enabled: bool}                             -> string
    log set_file {path: string}                                 -> string
    log set_level {level: string, obj?: string}                 -> string
    log set_native_level {level: string, source?: string}       -> string
    log write {text: string, acc?: jid, level?: string, obj?: string} -> string

    LogTail = {path: string, text: string, truncated: bool}

- `get_file`: The log file's path.
- `get_level`: The Tcl log level.
- `get_native_level`: The log level of a native source (the Rust floor).
- `read`: The end of the log file, for a host to show: its last `lines` lines (2000 by default, at most 100000) taken from at most its last `bytes` bytes (2 MiB by default and at most), oldest first, the previous file that rotation keeps beside it (`<path>.1`) read in front when the current one holds less. When no log file is being written, the one `set_enabled` writes is read if it is there, so a log switched off can still be seen. The text is the file's as written (records redacted when they were logged), as UTF-8 with a line cut by the byte bound left out.
- `set_enabled`: Turn the log file on or off.
- `set_file`: Point the log at another file.
- `set_level`: Set the Tcl log level.
- `set_native_level`: Set the log level of the native layers.
- `write`: Write a line into the log from the host.

`LogTail`: The end of the log file (log read). `path`: The file read; empty when there is no log file, and then `text` is empty too. `text`: The last lines, oldest first, joined by newlines, with no trailing one. `truncated`: Older lines were left out, by the line or byte bound.

## error

Errors nobody asked for: a method that failed with no -onerror, and background errors.

Events:

    error <Background> {errorinfo?: string, message?: string}
    error <MethodError> {acc?: jid, errorinfo?: string, message?: string, method?: string,
                         module?: string}

- `<Background>`: A background error.
- `<MethodError>`: A method failed and the request had no -onerror: an error of the call itself, or a refusal that came later (a server's error answer) of a call made with a -command.

## activity

Since 1.1.0-beta1. XEP-0108 User Activity over PEP: ours, account-wide, and our contacts'. With no mood to show, our presence status follows our activity unless an explicit status is set (presence set -follow_mood).

    activity clear {acc: jid}                                   -> string
    activity get {acc: jid, jid: jid}                           -> Activity
    activity list {acc: jid}                                    -> [Activity]
    activity set {acc: jid, activity: ActivityValue, expires?: timestamp_us,
                  specific?: ActivitySpecific, text?: string}   -> string

    Activity = {activity: string, expires: timestamp_us, jid: jid, received: timestamp_us,
                specific: string, text: string}
    ActivitySpecific = "at_the_spa" | "brushing_teeth" | "buying_groceries" | "cleaning" | "coding" | "commuting" | "cooking" | "cycling" | "dancing" | "day_off" | "doing_maintenance" | "doing_the_dishes" | "doing_the_laundry" | "driving" | "fishing" | "gaming" | "gardening" | "getting_a_haircut" | "going_out" | "hanging_out" | "having_a_beer" | "having_a_snack" | "having_breakfast" | "having_coffee" | "having_dinner" | "having_lunch" | "having_tea" | "hiding" | "hiking" | "in_a_car" | "in_a_meeting" | "in_real_life" | "jogging" | "on_a_bus" | "on_a_plane" | "on_a_train" | "on_a_trip" | "on_the_phone" | "on_vacation" | "on_video_phone" | "other" | "partying" | "playing_sports" | "praying" | "reading" | "rehearsing" | "running" | "running_an_errand" | "scheduled_holiday" | "shaving" | "shopping" | "skiing" | "sleeping" | "smoking" | "socializing" | "studying" | "sunbathing" | "swimming" | "taking_a_bath" | "taking_a_shower" | "thinking" | "walking" | "walking_the_dog" | "watching_a_movie" | "watching_tv" | "working_out" | "writing"
    ActivityValue = "doing_chores" | "drinking" | "eating" | "exercising" | "grooming" | "having_appointment" | "inactive" | "relaxing" | "talking" | "traveling" | "working"

- `clear`: End our activity: publish an empty \<activity/\> (XEP-0108). Answers "" once the server has it.
- `get`: The last activity a JID published, ours included, kept across restarts; activity "" for none.
- `list`: Every activity kept: ours and our contacts', ordered by JID.
- `set`: Publish what we are doing to the node http://jabber.org/protocol/activity (seen by whoever sees our presence): a general category, optionally a specific activity listed under it (or `other`), and a text. With no mood, our presence status follows it unless an explicit one is set. Answers "" once the server has it; a refusal is an error with the server's text. To end the activity use `clear`.

`Activity`: Since 1.1.0-beta1. The last XEP-0108 activity a JID published, ours included (activity get, list, \<Changed\>); one past its expiry is none. `activity`: An ActivityValue, or "" for none (none published, cleared or expired). `expires`: Since 1.1.0-beta1: when the activity ends by itself (urn:tacky:pep-expiry:0, libtacky's own extension), 0 for no end. An activity past it reads as none. `jid`: The publisher's bare JID. `received`: When this device learnt it; 0 for none. `specific`: An ActivitySpecific under `activity`, '' for none; a specific activity of another namespace is not read. `text`: The activity's free text, '' for none; at most 1024 characters.

`ActivitySpecific`: A XEP-0108 (version 1.3) specific activity; each belongs under one or two categories (doing_chores: buying_groceries, cleaning, cooking, doing_maintenance, doing_the_dishes, doing_the_laundry, gardening, running_an_errand, walking_the_dog; drinking: having_a_beer, having_coffee, having_tea; eating: having_a_snack, having_breakfast, having_dinner, having_lunch; exercising: cycling, dancing, hiking, jogging, playing_sports, running, skiing, swimming, working_out; grooming: at_the_spa, brushing_teeth, getting_a_haircut, shaving, taking_a_bath, taking_a_shower; having_appointment: (none); inactive: day_off, hanging_out, hiding, on_vacation, praying, scheduled_holiday, sleeping, thinking; relaxing: fishing, gaming, going_out, partying, reading, rehearsing, shopping, smoking, socializing, sunbathing, watching_tv, watching_a_movie; talking: in_real_life, on_the_phone, on_video_phone; traveling: commuting, cycling, driving, in_a_car, on_a_bus, on_a_plane, on_a_train, on_a_trip, walking; working: coding, in_a_meeting, studying, writing), and `other` under any.

`ActivityValue`: A XEP-0108 (version 1.3) general activity category.

Events:

    activity <Changed> {acc: jid, activity?: string, expires?: timestamp_us, jid?: jid,
                        received?: timestamp_us, specific?: string, text?: string}

- `<Changed>`: A JID's activity changed: a contact's, ours from this device or another of ours, or one reached its expiry (activity ""). Said once per change.

## adhoc

XEP-0050 ad-hoc commands on any entity: list them and run one, stage by stage.

    adhoc execute {acc: jid, jid: jid, node: string, action?: string, form?: dict,
                   sessionid?: string, values?: dict}   -> AdhocStage
    adhoc list {acc: jid, jid: jid}                             -> [dict]

    AdhocStage = {actions?: [string], form?: DataForm, media?: {string: AdhocStageMedia},
                  notes?: [dict], ...}
    AdhocStageMedia = {data?: string, type?: string, ...}

- `execute`: Run one stage of an ad-hoc command and answer the next stage (form, notes, actions, and default: the action execute stands for, next when the service names none). With form, the filled form is checked first: a required field left empty, a bad boolean or several values for a single-valued field is an error and nothing is sent.
- `list`: The ad-hoc commands an entity offers, each with the jid to run it at. A command the entity reports under another entity's JID is left out (XEP-0050 §5, since 1.2.1).

`AdhocStage`: One stage of an ad-hoc command.

`AdhocStageMedia`: A reply or event object; fields not listed arrive as strings.

## author

The display names of a chat's authors, as the store resolves them.

    author get {acc: jid, chat: jid}                            -> dict

- `get`: Every author of a chat as from_jid to display name.

Events:

    author <Changed> {acc: jid, authors?: dict, chat?: jid, from?: jid, name?: string}

- `<Changed>`: An author's display name in a chat changed, or a new author appeared: an occupant coming in, a message stored from someone the chat had no name for (a room's absent member, live or from the archive). What one turn stores is told once per chat; a fresh session (not a resumed one) builds each chat `get` was asked for again and tells what is new or renamed.

## bookmarks

XEP-0402 bookmarks (XEP-0048 in private XML storage where the server has no PEP bookmarks): the rooms we keep, autojoin, nicknames and notification settings.

    bookmarks autojoin {acc: jid, jid: jid}                     -> bool
    bookmarks compat {acc: jid}                                 -> string
    bookmarks default_nick {acc: jid, nick?: string}            -> string
    bookmarks force_join {acc: jid, jid: jid}                   -> string
    bookmarks get {acc: jid}                                    -> [Bookmark]
    bookmarks get_notification {acc: jid, jid: jid, category?: string, type?: string} -> string
    bookmarks item {acc: jid, jid: jid, autojoin?: bool, name?: string, nick?: string,
                    password?: string}   -> string
    bookmarks leave {acc: jid, jid: jid}
    bookmarks nick {acc: jid, jid: jid, nick: string}
    bookmarks pin {acc: jid, jid: jid, pinned: bool}            -> string
    bookmarks remove {acc: jid, jid: jid, leave?: bool}         -> string
    bookmarks request {acc: jid}                                -> string
    bookmarks set_nick_all {acc: jid, nick: string}             -> string
    bookmarks set_notification {acc: jid, jid: jid, value: string, category?: string, type?: string} -> string
    bookmarks storage {acc: jid}                                -> string

    Bookmark = {autojoin: bool, jid: jid, name?: string, nick?: string, notification?: string,
                password?: string, pinned?: bool, room_error?: string, room_reason?: string,
                room_state?: string, ...}

- `autojoin`: Whether a bookmarked room is set to autojoin.
- `compat`: Whether the server keeps these bookmarks in step with XEP-0048's (urn:xmpp:bookmarks:1#compat on the account). `unknown` until the account's disco#info has answered this session, then `supported` or `unsupported`.
- `default_nick`: The default nickname for new bookmarks; with -nick, set it.
- `force_join`: Join a bookmarked room again with its stored nick and password, leaving autojoin as it is.
- `get`: Every bookmark from the store, with its room state.
- `get_notification`: A room's XEP-0492 notification setting as a client of one disco identity applies it: always, on-mention, never or unspecified. Before 1.0.0-beta2 category and type defaulted to the room's identity, conference/text, which is not what XEP-0492's selectors name.
- `item`: Add or update a bookmark; options left out keep their stored value. Since 1.2.1 one write of a room is on the wire at a time: an item or a remove of a room whose earlier write the server has not answered waits for that answer and goes then, with the room as it is by that time, and a write still waiting is superseded by a newer one of the same room, its caller answered "" (the newer write is what the room comes to). A publish still recovering a refused publish-options (MongooseIM's four round trips) stops at the step on the wire when another write of the room is asked, and answers "" too.
- `leave`: Leave a room and turn its autojoin off.
- `nick`: Change our nickname in a room and in its bookmark.
- `pin`: Pin or unpin a room in its XEP-0402 bookmark (XEP-0469 Bookmark Pinning: \<pinned xmlns='urn:xmpp:bookmarks-pinning:0'/\> added to or removed from its extensions, every other extension kept) and republish it, so it is pinned on every device of the account; Bookmark.pinned carries it. Fails on a room with no bookmark (none is made for a pin). A pin already as asked sends nothing. Reserved in the API at 0.9.9-alpha6; until 1.1.3 every call answered the error "not implemented: bookmarks pin (XEP-0469; reserved in the API at 0.9.9-alpha6)" and sent nothing. The chat list's own pin (chatlist pin) is not touched.
- `remove`: Remove a bookmark, leaving the room first unless -leave 0. The local row goes at once; the retract waits for a write of the room still on the wire and cuts a publish chain short (see `item`, since 1.2.1), so the publish cannot put the item back. An item of the room asked before the retract went supersedes it, and this call answers "". A retract the server answers item-not-found is the removal done and answers "" too (since 1.2.1).
- `request`: Fetch the bookmarks from the server again.
- `set_nick_all`: Change the nickname on every bookmark, and in the joined rooms.
- `set_notification`: Set a room's XEP-0492 notification setting, for every client or for one disco identity, and republish the bookmark. Before 1.0.0-beta2 a set with no category wrote a conference/text-scoped setting, which no conforming client applies; it now writes the unscoped one, and a conference/text setting already stored is read as the unscoped one (below a real one) and replaced by the next unscoped set, so a room muted before stays muted. Other clients' settings and \<advanced/\> are kept. Since 1.2.4 a scoped set (category given, value not `unspecified`) on a bookmark with no attribute-free setting (a conference/text one counts as it) also writes the attribute-free one with the same value, XEP-0492 §3's fallback for every other client; and an unscoped set that replaces a conference/text setting carries that setting's \<advanced/\> over when the replaced attribute-free one had none.
- `storage`: Where the account's bookmarks are kept: `pep` (XEP-0402) or `legacy` (XEP-0048 in XEP-0049 private XML storage, for a server without PEP bookmarks). `unknown` until the account's server has answered its disco#info once; then chosen again at every connect (XEP-0402's #compat or #compat-pep, XEP-0411's conversion, or PEP with publish-options is `pep`, anything less `legacy`) and kept across restarts. The rows, events and methods are the same in both.

`Bookmark`: One bookmark. `notification`: The room's XEP-0492 notification setting as this client applies it, what `bookmarks get_notification` answers with no category: `always`, `on-mention`, `never` or `unspecified` (since 1.1.3). `password`: The room's password as the bookmark stores it (XEP-0402 \<password/\>), "" for none; `bookmarks item -password` sets it. Documented since 1.1.0-rc3 (`bookmarks get` always returned it). `pinned`: Whether the room is pinned in its XEP-0402 bookmark (XEP-0469 Bookmark Pinning, a \<pinned xmlns='urn:xmpp:bookmarks-pinning:0'/\> in its extensions, set with bookmarks pin), so on every device of the account and in any other client that reads XEP-0469 (since 1.1.3; reserved at 0.9.9-alpha6). The chat list's pins and their order (ChatEntry.pinned, chatlist pin, urn:tacky:chatpins:0) are separate: neither changes the other. `room_error`: The stanza error condition the last join failed with (`registration-required`, `not-authorized`, ...), as ChatEntry.room_error and bookmarks \<RoomState\> -error; "" unless room_state is `error`. Documented since 1.1.0-rc3 (`bookmarks get` always returned it). `room_reason`: Why the last join failed, in words, as bookmarks \<RoomState\> -reason; "" unless room_state is `error`. Documented since 1.1.0-rc3 (`bookmarks get` always returned it). `room_state`: The room's join state on this account, as bookmarks \<RoomState\> -state tells it: `joined`, `joining`, `error`, `disconnected` (joined this session and dropped out) or `idle` (not joined). Documented since 1.1.0-rc3 (`bookmarks get` always returned it).

Events:

    bookmarks <Changed> {acc: jid, action?: string, jid?: jid}
    bookmarks <RoomState> {acc: jid, error?: string, jid?: jid, reason?: string, state?: string}

- `<Changed>`: A bookmark was added, updated or removed.
- `<RoomState>`: A bookmarked room's join state changed. Since 1.2.7 a destroyed room (muc \<Destroyed\>) is told here too, no longer `joined` (`idle`, or `disconnected` while its bookmark's autojoin is still on), and the chat list's row (chatlist \<Item\>, ChatEntry.room_state) with it; before, the row kept reading `joined` until the next session.

## captcha

XEP-0158 CAPTCHA challenges that arrive in a message (a room on a join, a server holding a stanza): the host is told, draws the form and answers. A proof of work (the form's SHA-256 field) from our server, or from a room while our join to it is in flight, is solved and answered by the library with no \<Challenge\> (since 1.1.16; a room we are already in or have only bookmarked is the host's since 1.1.17, and leaving or the join ending stops the solve); the host hears one only when there is something to answer or the proof could not be given. A challenge is kept in memory for 15 minutes, at most 16 at once, and belongs to the stream it came on.

    captcha answer {acc: jid, id: string, values: dict}         -> string
    captcha cancel {acc: jid, id: string}

- `answer`: Answer a challenge: its form, filled with the values (the hidden fields ride along), goes to the challenger as an IQ set. The reply is empty when the challenger accepts; a refusal (not-acceptable: a wrong answer) is an error with its text, and the challenge is spent either way. A required field left empty is an error, nothing is sent, and the challenge stays.
- `cancel`: Forget a challenge without answering it; nothing is sent, and the challenger's own timeout ends it there.

Events:

    captcha <Challenge> {about: string, acc: jid, form: DataForm, from: jid, id: string,
                         known: bool, media: {string: AdhocStageMedia}, text: string}

- `<Challenge>`: Someone asks us to solve a CAPTCHA. Only a message whose form is FORM_TYPE urn:xmpp:captcha and whose challenge field repeats the message's id is one; a carbon is not. A proof of work from our own server (a stanza from our server's bare domain or our own bare JID; a user whose name begins with our domain is nobody's server) or from a room we are joining is not told (the library answers it) unless its label or prefix is refused, it is not found within 90 seconds or the challenger refuses the answer (since 1.1.16).

## chatmail

Delta Chat (chatmail) through the mail gateway of the account's domain (urn:tacky:mail:0, docs/protocol/mail-0.md). The account's bare JID is its mail address; a Delta Chat contact bob@example.org is the JID bob\\40example.org@\<gateway\> (XEP-0106), a group the room \<group id\>@\<gateway\>; their chats are ordinary chats and rooms whose `message send`, `send_file`, `edit`, `retract`, `react`, `retry` and `mark_displayed` go through this module: the chatmail MIME (chatmail spec 0.37, RFC 9788 header protection), encrypted with OpenPGP to every recipient's Autocrypt key and our own and signed with the account's key (`ox`), or in the clear to a contact whose key is not known yet (never in a group). The account's profile picture goes inside the next encrypted mail to each contact after it changes (Chat-User-Avatar, at most 64 KiB). A mail whose ciphertext is over 64 KiB goes up to the account's upload service and travels by url both ways. Received mail is decrypted and stored as any message (Message.encryption `openpgp`): replies, files, stickers, voice, places, reactions, edits, retractions (kept, never deleted), receipts and timers with their XEPs' semantics; a row's lock is verified only for a contact verified by SecureJoin. The gateway is a courier and reads no encrypted mail. With the installation setting `mail_enabled` 0 urn:tacky:mail:0 is not advertised and mail is stored as the gateway's notice.

    chatmail add_member {acc: jid, jid: jid, room: jid}         -> string
    chatmail contact {acc: jid, jid: jid}                       -> ChatmailContact
    chatmail create_group {acc: jid, name: string, members?: [jid]} -> jid
    chatmail invite {acc: jid, room?: jid}                      -> ChatmailInvite
    chatmail join {acc: jid, code: string}                      -> jid
    chatmail prefs {acc: jid, classic?: string, mdn?: bool, strangers?: bool} -> ChatmailPrefs
    chatmail remove_member {acc: jid, jid: jid, room: jid}      -> string
    chatmail rename_group {acc: jid, name: string, room: jid}   -> string
    chatmail set_group_avatar {acc: jid, room: jid, path?: string} -> string
    chatmail status {acc: jid}                                  -> ChatmailStatus

    ChatmailContact = {addr: string, fpr: string, prefer: string, recommendation: string,
                       source: string, verified: bool}
    ChatmailInvite = {code: string, expires: int, fpr: string, link: string}
    ChatmailPrefs = {classic: string, mdn: bool, strangers: bool}
    ChatmailStatus = {built: bool, enabled: bool, fpr: string, gateway: string,
                      key_state: OxKeyState}
    OxKeyState = "none" | "ready" | "unpublished" | "elsewhere"

- `add_member`: A member added to a group: the Chat-Group-Member-Added mail to every member.
- `contact`: What this device knows of a Delta Chat contact's key (Autocrypt).
- `create_group`: A new Delta Chat group: a room of the gateway with a new group id, its name and members told to the gateway, the first mail adding every member. Answers the room's JID.
- `invite`: A SecureJoin invite (securejoin.delta.chat) for the account, or for a group's room: the OPENPGP4FPR: code and its https://i.delta.chat/ link, both for a QR code. The INVITENUMBER is announced to the gateway; the invite lives seven days. A Delta Chat app or another libtacky client that scans it gets verified with this account both ways (chatmail \<SecureJoin\>). Errorcode {CHATMAIL NO_KEY} before `ox ensure`.
- `join`: Join with a scanned or pasted SecureJoin code (either scheme): the handshake starts with the inviter (or the group's inviter) and goes on by itself; answers the contact's or room's JID. Errorcode {CHATMAIL SECUREJOIN BAD_CODE} for what is no invite, {CHATMAIL REFUSED v3} for an invite with no INVITENUMBER, {CHATMAIL NO_GATEWAY}, {CHATMAIL NO_KEY}.
- `prefs`: The gateway's settings for the account, set when given, then read back.
- `remove_member`: A member removed from a group: the Chat-Group-Member-Removed mail to every member, the removed one included.
- `rename_group`: A group's new name: the Chat-Group-Name-Changed mail to every member, the room's name told to the gateway.
- `set_group_avatar`: A group's picture: the Chat-Group-Avatar mail with the image to every member, the room's avatar told to the gateway; without -path the picture is removed (Chat-Group-Avatar: 0).
- `status`: Whether Delta Chat is on and built, the gateway found, the account's key.

`ChatmailContact`: A Delta Chat contact's key (`chatmail contact`). `addr`: The mail address. `fpr`: The key mail to them is encrypted to, "" for none. `prefer`: The contact's Autocrypt prefer-encrypt: mutual or nopreference. `recommendation`: Autocrypt Level 1's: disable, discourage, available or encrypt. `source`: Where the key came from: verified, autocrypt, gossip, or "". `verified`: Verified by SecureJoin.

`ChatmailInvite`: A SecureJoin invite (`chatmail invite`). `code`: OPENPGP4FPR:\<fingerprint\>#a=…&i=…&s=… `expires`: Unix seconds. `fpr`: The account's fingerprint. `link`: The same as https://i.delta.chat/#…

`ChatmailPrefs`: The gateway's settings for the account (`chatmail prefs`). `classic`: none, contacts or all. `mdn`: The gateway sends receipts for cleartext mail. `strangers`: Strangers' contact requests come in.

`ChatmailStatus`: Delta Chat on this account (`chatmail status`). `built`: OpenPGP is in this build. `enabled`: mail_enabled is not 0. `fpr`: The account's key, "" for none. `gateway`: The gateway's domain, "" while none is known. `key_state`: As `ox status` says.

`OxKeyState`: The account's OpenPGP key as a device sees it.

Events:

    chatmail <NoKey> {acc: jid, jid: jid}
    chatmail <SecureJoin> {acc: jid, group: string, jid: jid, role: string, step: string}
    chatmail <Verified> {acc: jid, fpr: string, jid: jid}

- `<NoKey>`: A message went in the clear to a contact who prefers encryption and whose key is not known yet.
- `<SecureJoin>`: A SecureJoin step happened (one line each for the host): request, auth-required, request-with-auth, done, failed.
- `<Verified>`: A contact's key is verified (SecureJoin).

### Delta Chat

A server that runs the Delta Chat gateway (deltagram) makes every account a
Delta Chat address: `ann@another.im` is reachable from any Delta Chat app.
The gateway is only the post office. The device does the rest: it holds the
account's OpenPGP key, writes and reads the mail, and encrypts it.

- The key: `ox ensure` makes it once and publishes the public half; other
  devices of the account get it when the user has verified them, or with
  the code from `ox backup` (`ox restore`). Show the code once.
- Contacts are JIDs of the gateway (`bob\40example.org@delta.another.im`),
  groups its rooms. Write to them as to anyone: `message send`, files,
  replies, edits, reactions and retractions all work.
- Invite and Join: `chatmail invite` gives a code and a link to show as a
  QR code; `chatmail join` takes one scanned or pasted. Both sides end up
  verified (`<Verified>`), which is the lock on their messages.
- `chatmail prefs` sets what the gateway lets in: classic mail (none,
  contacts, all), strangers' first messages, read receipts.

The first message to a new contact goes in the clear, as Delta Chat's do;
after that everything is encrypted. A group message is never sent in the
clear.

## chatsync

The PEP store behind `chats`; `chats` is the face hosts call.

Internal, the modules' own plumbing rather than an API: `draft`, `drafts`, `mute`, `pin_message`, `pinned_messages`, `unmute`, `unpin_message`.

## clients

XEP-0494 Client Access Management: the clients that signed in to the account or hold a grant to it, and revoking one. Asked in urn:xmpp:cam:0, and again in Prosody's xmpp:prosody.im/protocol/manage-clients when the server has no such service. Prosody's mod_client_management advertises no disco feature; anotherim-server's mod_client_access lists urn:xmpp:cam:0 in the account's disco#info and adds urn:tacky:client-access:0 children (sessions, push, last address, docs/protocol/client-access-0.md).

    clients list {acc: jid}                                     -> [Client]
    clients revoke {acc: jid, id: string}                       -> string
    clients supported {acc: jid}                                -> bool

    Client = {auth: [string], connected: bool, id: string, type: string, device?: string,
              first_seen?: string, last_ip?: string, last_seen?: string, permission?: string,
              push?: [string], sessions?: [ClientSession], software?: string, uri?: string, ...}
    ClientSession = {conn?: string, ip?: string, resource?: string, since?: string, state?: string,
                     ...}

- `list`: The account's clients, as the server lists them. An error answer, or a server that speaks neither namespace, is the error.
- `revoke`: Revoke a client's access: end its sessions and drop its grant and FAST tokens. "" on success. A client that signed in with the password cannot be revoked (\<password-reset-required/\>): the error says so, and that only a password change (`account change_password`) removes it.
- `supported`: Whether the server manages clients: urn:xmpp:cam:0 in the account's or its server's disco#info, else a `list` request (urn:xmpp:cam:0, then Prosody's namespace) answered with a list. Never an error: a failed probe, signed out included, is false.

`Client`: One client of the account as the server lists it (XEP-0494 `clients list`). `auth`: How it signs in, the local names of the \<auth/\> children: `password`, `grant` (an authorization grant, e.g. OAuth; Prosody's `bearer-token`) and `fast` (FAST tokens). `connected`: Whether it is connected now. `device`: The user agent's device name; "" when absent. `first_seen`: ISO 8601 as the server sent it; "" when absent. `id`: The id `clients revoke` takes. `last_ip`: Since 1.1.8. The address the client's last session came from, for a client not connected (urn:tacky:client-access:0 \<last-address/\>, sent only by a server that keeps addresses); "" when absent. `last_seen`: ISO 8601 as the server sent it; "" when absent. `permission`: `unrestricted|normal|restricted`; "" when the server sent none (Prosody sends none). `push`: Since 1.1.8. The JIDs of the push services the client registered with (urn:tacky:client-access:0 \<push/\>, one per registration); \[\] when absent. `sessions`: Since 1.1.8. Its live and hibernated sessions (urn:tacky:client-access:0 \<session/\>); \[\] when absent or not sent (a server other than anotherim-server's mod_client_access). This device's is the one whose resource is the bound JID's (`conn bound_jid`). `software`: The user agent's software name; "" when absent. `type`: `session` (signed in) or `access` (holds a grant only). `uri`: The user agent's software URI; "" when absent.

`ClientSession`: Since 1.1.8. One live or hibernated session of a client (`Client.sessions`, urn:tacky:client-access:0 \<session/\>). `conn`: The server's connection type (ejabberd: `c2s`, `c2s_tls`, `websocket`, ...); "" when not known. `ip`: The address it connected from (an IPv4-mapped IPv6 one as IPv4); "" when absent. `resource`: Its bound resource. `since`: ISO 8601: when its stream started, kept across XEP-0198 resumption; "" when absent. `state`: `online`, or `hibernated` (the connection lost, waiting for XEP-0198 resumption).

## color

XEP-0392 consistent colours for names and JIDs; pure, needs no account.

    color batch {jids?: [string], lightness?: double, nicks?: [string], saturation?: double,
                 texts?: [string]}   -> {string: string}
    color of {text: string, lightness?: double, saturation?: double} -> ColorOfReply

    ColorOfReply = {angle?: double, rgb?: [int], ...}

- `batch`: Colours for many texts, JIDs and nicks at once, keyed by the text as given.
- `of`: The XEP-0392 colour of one text: its hue angle and RGB.

`ColorOfReply`: A reply or event object; fields not listed arrive as strings.

## debugtap

A debug tap on the XML stream, for the stanza console.

    debugtap off {tap: int}
    debugtap on {acc?: jid, token?: string}                     -> int
    debugtap write {stanza: string, tap: int}

    Node = {tag: string, attrs?: {string: string}, body?: string, children?: [Node], ns?: string,
            tail?: string}

- `off`: Close a debug tap.
- `on`: Open a debug tap on the XML stream and answer its id; stanzas arrive as \<Stanza\>.
- `write`: Send a raw stanza through a tap, for the XML console. The XML text is read as the stream reads it, in the jabber:client namespace, so an \<iq/\> needs no xmlns; text that is not exactly one element is refused, with nothing sent (until now only a parsed node went out, and XML text from a JSON host was refused).

`Node`: An XML element as the backend holds a stanza (tacky/xmpp/node.tcl): no prefixes, the namespace apart from the attributes. Sent to the backend, every field but tag may be left out. `attrs`: Its attributes, name to value. `body`: The text before the first child. `children`: The child elements, in order. `ns`: Its namespace; "" for the stream's own (a stanza's). `tag`: The element's local name. `tail`: The text after this element, inside its parent.

Events:

    debugtap <Stanza> {dir?: string, stanza?: Node, tap?: int}

- `<Stanza>`: A stanza through a debug tap.

## disco

XEP-0030 service discovery on any entity: info and items.

    disco info {acc: jid, jid: jid, node?: string}              -> DiscoInfo
    disco items {acc: jid, jid: jid, node?: string}             -> [DiscoItem]

    DiscoInfo = {features: [string], forms: [DataForm], identities: [dict], ...}
    DiscoItem = {jid: jid, name: string, node: string, ...}

- `info`: An entity's disco#info: identities and features. Tcl: the `describe` method (snit keeps `info` for itself).
- `items`: An entity's disco#items. A paged answer (XEP-0059) is followed to its end, up to 50 pages, and the reply is every item; a listing that breaks off answers what came and emits disco \<Truncated\>.

Internal, the modules' own plumbing rather than an API: `describe`.

`DiscoInfo`: An entity's disco#info. `features`: The feature vars, sorted. `forms`: The XEP-0128 extended information: each data form of the answer, FORM_TYPE among its fields, in the entity's order. `identities`: Each identity as {category, type, name, lang} in the entity's order; lang is its xml:lang, empty when it has none.

`DiscoItem`: One disco#items entry.

Events:

    disco <Empty> {acc: jid, condition?: string, jid?: jid, node?: string}
    disco <Truncated> {acc: jid, count: string, jid: jid, node: string, reason: string,
                       received: int}

- `<Empty>`: A disco query came back empty or failed.
- `<Truncated>`: A paged disco#items listing (XEP-0059) broke off before its end: `disco items` answered with the items that came, and this says they are not all of them.

## ephemeral

XEP-0466 Ephemeral Messages (since 1.1.9; reserved at 0.9.9-alpha6): a disappearing-messages timer per chat, a contact's or a room's. While it runs every message we send there carries \<ephemeral xmlns='urn:xmpp:ephemeral:0' timer='N'/\> in the clear (beside any OMEMO), and every message stored under a timer ends once its time is up: ours N seconds after it was sent, a received one N seconds after it was displayed (our read point passing it, `message mark_own_read` here or a read on another device of ours; from its own stamp when it came already read, and from its stamp for a gateway's contact, XEP-0100, whose network deletes from the send). The end obeys the installation setting `preserve_history` (after 1.1.9; in 1.1.9 ephemeral won over it): on (the default) no message is deleted by a timer, the row is retracted as a retraction is, what it said kept as its history, its `ttl` and `expires_at` left on it so a host words it as disappeared, told as `message <Retracted>`, and a copy whose end passed before it came is stored and retracted so, and a cleared chat's ephemeral rows are archived with the rest; off, the end deletes the row, its edits, reactions, votes and downloaded files, told as `message <Expired>`, and a copy whose end passed is not stored. Each of our devices does the same, nothing is sent. The timer is the value of the newest message of the chat that named one (the bodiless negotiation `set_timer` sends, a message whose body is only the change's XEP-0428 fallback for urn:xmpp:ephemeral:0, which is not stored, or any message carrying the element; one without it changes nothing; a bounce of our negotiation puts the timer back), so it follows the peer and our other devices through carbons and the archive. A room's timer is a room setting: only a negotiation (bodiless, or the fallback alone) counts there, and only from the room's own JID, our own devices, or an occupant who moderates it (role moderator, or affiliation owner or admin; a negotiation from history only where the room vouches for XEP-0421 occupant ids); anyone else's leaves the room's timer as it was (their message still expires by its own timer). A room PM (room@service/nick) has a timer of its own. A timer anyone sets is the chat's as named and our sends carry it (XEP-0466 section 3.3: honour the received timer and include it in following messages; the XEP has no minimum), so a peer's short timer is never answered with another; under a timer another party set below 60 seconds our own rows count down 60 seconds here (after 1.1.9; in 1.1.9 the chat's timer was raised to 60). A bodiless negotiation from a stranger (no subscription either way, no registered gateway, no chat with us yet) is ignored, so it makes no chat. A change is a notice row (content type `ephemeral_timer`) and `<TimerChanged>`. We advertise urn:xmpp:ephemeral:0.

    ephemeral get_timer {acc: jid, jid: jid}                    -> int
    ephemeral set_timer {acc: jid, jid: jid, seconds: int}      -> string

- `get_timer`: The chat's disappearing-messages timer, in seconds; 0 when off. Implemented since 1.1.9.
- `set_timer`: Set the chat's disappearing-messages timer, for both sides (implemented since 1.1.9): sends the XEP-0466 implicit negotiation (a message with \<ephemeral timer='N'/\>, an origin-id, XEP-0334 \<store/\> and no body; timer='0' for off) to the contact (type chat) or the room (groupchat), sets the timer here at once, and when it changed writes the notice and emits `<TimerChanged>`. Messages sent from then on carry the timer. Answers the negotiation message's id.

Events:

    ephemeral <TimerChanged> {acc: jid, by?: string, jid?: jid, seconds?: int}

- `<TimerChanged>`: A chat's disappearing-messages timer changed (since 1.1.9 emitted): set by us here (set_timer), by our other device, by the peer, or in a room by the room or a moderator of it, as the newest message naming a timer said.

## extdisco

XEP-0215 external services (STUN/TURN) from our server.

    extdisco fetch {acc: jid}                                   -> string

- `fetch`: Ask our server for its XEP-0215 external services.

## gateway

On an account, XEP-0100 gateways: `gateway resolve`, what an address means on this domain; the gateway's own address translation (jabber:iq:gateway): `gateway prompt` and `gateway translate`; and registering with a gateway or any other service (XEP-0077 jabber:iq:register, XEP-0100 4.1 and 4.3): `gateway registration`, `gateway register` and `gateway unregister`.

    gateway prompt {acc: jid, jid: jid}                         -> GatewayPrompt
    gateway register {acc: jid, form: dict, jid: jid, values?: dict} -> GatewayRegistration
    gateway registration {acc: jid, jid: jid}                   -> GatewayRegistration
    gateway resolve {acc: jid, address: string}                 -> GatewayResolution
    gateway translate {acc: jid, address: string, jid: jid}     -> jid
    gateway unregister {acc: jid, jid: jid}                     -> string

    GatewayPrompt = {desc: string, prompt: string, ...}
    GatewayRegistration = {registered: bool, error?: string, form?: DataForm, instructions?: string,
                           media?: {string: AdhocStageMedia}, url?: string, ...}
    GatewayResolution = {error: string, gateway: string, jid: jid, kind: string, label: string,
                         ok: bool, ...}

- `prompt`: Ask a gateway what it wants typed to name one of its users (jabber:iq:gateway get). Tcl: the search module's `gateway_prompt`. A gateway that does not translate is an error.
- `register`: Register with a service (XEP-0077 jabber:iq:register set): the form `registration` answered, filled from `values`, sent back as it came (a data form, or the legacy elements). Answers `registered` true on a result; then, when the service is a gateway, it is added to the roster with its presence asked for, and its own subscription request is approved ahead (XEP-0100 4.1 steps 10 and 11). A service whose registration takes more than one round answers an error carrying the next form in its query, as XEP-0077 3.3 has it: that is `registered` false with the next `form`, `media`, `instructions` and the error's text as `error`, to be filled and registered again. Any other error is an error reply with the service's words. Tcl: the search module's `gateway_register`. A form whose required fields are left empty is refused before anything is sent.
- `registration`: Ask a service what registering with it takes (XEP-0077 jabber:iq:register get): its form, a data form or its legacy fields made into one, or that the account is registered already (\<registered/\>, XEP-0100 4.2). Tcl: the search module's `gateway_registration`. A service that answers an error does not register.
- `resolve`: What a typed address means on the account's domain: which gateway, and the JID to chat with. Tcl: the `resolve` method (snit keeps `resolve` for itself): the account's `search resolve`.
- `translate`: Have a gateway turn what the user typed into the JID to chat with (jabber:iq:gateway set), answered as a bare, normalised JID. An answer outside the gateway's own domain (or below it) is refused as an error. Tcl: the search module's `gateway_translate`.
- `unregister`: Cancel the account's registration with a service (XEP-0077 3.2, \<remove/\>). Answers "" on the service's result; then, when the service is a gateway, the gateway and every roster item at its domain (its users) are removed from the roster (XEP-0100 4.3 step 6). A refusal is an error reply with the service's words. Tcl: the search module's `gateway_unregister`.

`GatewayPrompt`: What a gateway asks for to name one of its users (XEP-0100 jabber:iq:gateway). `desc`: The gateway's explanation, empty when it gave none. `prompt`: The name of what to type ("Phone number"), empty when it gave none.

`GatewayRegistration`: What a service says of registering with it (XEP-0077), as `gateway registration` and `gateway register` answer. `error`: `register` only: the text of the error that carried the next form. `form`: What to fill in; absent when the service asks nothing (registered, or an answer without fields). `legacy` is set on one made from XEP-0077 3.1 fields. `instructions`: The service's \<instructions/\>, or its form's. `media`: XEP-0231 images the form's fields name (a QR code), keyed by field var, base64, each checked against its cid; since 1.1.3 only raster types (image/png, image/jpeg, image/gif, image/webp). `registered`: The account is registered: the service's \<registered/\>, or a result to `register`. `url`: An XEP-0066 address the service sends the user to, to register on the web; since 1.1.3 only an http(s) one, else absent.

`GatewayResolution`: What `gateway resolve` answers about a typed address.

## geoloc

XEP-0080 User Location over PEP, shared only with an allowed list (the node's whitelist), and our contacts' locations.

    geoloc allowed {acc: jid}                                   -> [jid]
    geoloc fetch {acc: jid, jid: jid}                           -> Location
    geoloc get {acc: jid, jid: jid}                             -> Location
    geoloc list {acc: jid}                                      -> [Location]
    geoloc publish {acc: jid, lat: double, lon: double, accuracy?: double, country?: string,
                    locality?: string, text?: string, timestamp?: timestamp_us}   -> string
    geoloc set_allowed {acc: jid, jids: [jid]}                  -> string
    geoloc stop {acc: jid}                                      -> string

    Location = {active: bool, jid: jid, accuracy?: double, country?: string, lat?: double,
                locality?: string, lon?: double, received?: timestamp_us, text?: string,
                timestamp?: timestamp_us}

- `allowed`: Who may read our location, as `set_allowed` last set it here.
- `fetch`: Ask a contact's location node for its location now; the answer is kept and announced as a pushed one is. When the read is allowed, our bare JID is subscribed to the node, so the next change arrives on a server that tells a whitelist's readers by subscription alone (ejabberd 26.09; Prosody 13 notifies them through +notify too). A read refused means no location may be seen there now, and the one kept is forgotten (`active` false). A host calls it when it shows a contact's location (a profile, a map): on ejabberd nothing arrives live from a contact before it.
- `get`: The last location a JID published that we may read, ours included, kept across restarts; `active` false for none.
- `list`: Every location kept: ours and our contacts', ordered by JID.
- `publish`: Publish where we are to the node http://jabber.org/protocol/geoloc, readable only by the JIDs of the allowed list (`set_allowed`): the node is kept at access model whitelist through publish-options, and the list's JIDs are made its members before the item goes out (a member no longer listed is taken off by deleting the node and publishing afresh). Refused, with nothing published, when the server has no PEP, does not advertise publish-options, cannot make the node a whitelist (precondition-not-met and a refused reconfiguration), cannot read or set the node's affiliations, or there is no stream. Answers "" once the server has it. An empty allowed list publishes to no one but our own devices.
- `set_allowed`: Set who may read our location: the bare JIDs are made the node's members. A member no longer listed is taken off by deleting the node and publishing the location afresh to the list (ejabberd 26.09 keeps delivering to a reader's own subscription after its affiliation is set to none or outcast), so its readers see it stop and the others get it again. Kept in the account's settings and applied at once on a live stream (answered once the server has it), otherwise at the next sign-in and before any publish. Someone added is sent the location we share now.
- `stop`: Stop sharing: publish an empty \<geoloc/\> (XEP-0080), under the same whitelist. Refused as `publish` is. Answers "" once the server has it.

`Location`: The last XEP-0080 location a JID published that we may read, ours included (geoloc get, list, \<Changed\>). `accuracy`: Horizontal accuracy in metres; absent when not given. `active`: Whether a location is published; false (with the other fields empty) for none, or one stopped. `country`: The country, '' for none. `jid`: The publisher's bare JID. `lat`: Latitude in decimal degrees, WGS84; absent when not active. `locality`: The town or city, '' for none. `lon`: Longitude in decimal degrees, WGS84; absent when not active. `received`: When this device learnt it; 0 when not active. `text`: The publisher's description of the place, '' for none. `timestamp`: When the publisher says it was there (its own clock, unchecked); 0 when it did not say.

Events:

    geoloc <Changed> {acc: jid, accuracy?: double, active?: bool, country?: string, jid?: jid,
                      lat?: double, locality?: string, lon?: double, received?: timestamp_us,
                      text?: string, timestamp?: timestamp_us}

- `<Changed>`: A JID's location changed, or stopped (`active` false): a contact's, or ours from this device or another of ours.

## historytransfer

Since 1.3.0. The account's end-to-end encrypted history handed from one of its devices to another (urn:tacky:history-transfer:0, docs/protocol/history-transfer-0.md). A device that signed in later cannot read what was encrypted before it had a key; a device of ours that read it can hand it over. The device that wants the history calls `request` for another device of the account (`devices` lists the ones online that speak this); that device says \<Requested\>, this one \<Accepted\>, both with the same seven emoji when nothing sits between the two devices and each holds the other's real OMEMO key (the code comes from a key exchange of this transfer alone, so it is new each time). The user compares them and each host calls `confirm`, or `cancel`. A confirmation is the transfer's own check and nothing more: it leaves OMEMO trust as it was (the other device is not marked verified, and the account's other devices keep their blind trust). The asked device then writes the OMEMO messages it read (an allow-list: never cleartext, a secret chat's (OTR, MTProto), Matrix's or any other kind) into gzipped parts sealed with AES-256-GCM under a key of the transfer, uploads them (XEP-0363) and sends the key and the URLs in a ticket sealed to the asking device's seal key alone and signed by its own OMEMO identity (urn:tacky:sealed:1). The asking device fetches the parts and keeps every message it does not have, in place of the runs of unreadable messages that counted them, marked as handed over (Message.transferred_from, its sender_fp cleared); what was handed over counts as read. One request at a time is answered; a request nobody confirms ends after five minutes. A host should ask for the store's own unlock (PIN, passphrase, the platform's prompt) before it calls `confirm` on the device that was asked: whoever holds that device unlocked could otherwise hand the history to a device of their own.

    historytransfer cancel {acc: jid, id: string}               -> string
    historytransfer confirm {acc: jid, id: string}              -> string
    historytransfer devices {acc: jid}                          -> [HistoryTransferDevice]
    historytransfer part_failed {acc: jid, id: string, index: int, reason?: string} -> string
    historytransfer part_fetched {acc: jid, data: base64, id: string, index: int} -> string
    historytransfer part_uploaded {acc: jid, id: string, index: int} -> string
    historytransfer request {acc: jid, jid: jid}                -> string

    HistoryTransferDevice = {device: int, form: string, jid: jid, label: string, name: string,
                             resource: string}

- `cancel`: End a transfer on either device, at any stage; the other device is told. \<Failed\> with reason `cancelled` follows on both. ""; an id that names no transfer is ignored.
- `confirm`: The user compared the code and says yes, on the device that asked (after \<Accepted\>) or the one that was asked (after \<Requested\>). OMEMO trust is left as it was (the other device is not marked verified). On the asked device the export starts; on the asking one the ticket is opened once it is there. "". An error when there is nothing to confirm. A key that changed since the code was shown ends the transfer (\<Failed\> `key_changed`).
- `devices`: The account's other devices that are online and speak urn:tacky:history-transfer:0 (their caps), each asked which OMEMO device it is so the list carries the name it gave itself; a device that does not answer in five seconds is listed without.
- `part_failed`: The host could not move a part it was handed by \<Upload\> or \<Download\>; the transfer ends (`upload` or `download`).
- `part_fetched`: The host fetched the part \<Download\> named: its bytes.
- `part_uploaded`: The host PUT the part \<Upload\> handed it, and the service answered 2xx.
- `request`: Ask another device of the account for the encrypted history it holds. Answers the transfer's id; \<Accepted\> or \<Failed\> follows. An error with no OMEMO identity here, while another transfer this device asked for is under way, or for a JID that is not another device of the account.

`HistoryTransferDevice`: Since 1.3.0. Another device of the account that can hand its history over (`historytransfer devices`). `device`: Its OMEMO device id, as it answered; 0 when it did not answer. `form`: Its client identity's type from its caps (pc, phone, web, ...), "" when not known. `jid`: Its full JID. `label`: The name that device gave itself (its OMEMO 2 label, as `omemo device_label`), "" when it has none or did not answer. `name`: Its client's name from its caps, "" when not known.

Events:

    historytransfer <Accepted> {acc: jid, device?: int, fingerprint?: string, id?: string,
                                jid?: jid, label?: string, own_fingerprint?: string, sas?: [int],
                                sas_emoji?: [string], sas_names?: [string], verified?: bool}
    historytransfer <Done> {acc: jid, chats?: [string], count?: int, id?: string, role?: string,
                            skipped?: int}
    historytransfer <Download> {acc: jid, id?: string, index?: int, max_bytes?: int, url?: string}
    historytransfer <Failed> {acc: jid, id?: string, reason?: string, role?: string}
    historytransfer <Progress> {acc: jid, done?: int, id?: string, phase?: string, role?: string,
                                total?: int}
    historytransfer <Requested> {acc: jid, device?: int, fingerprint?: string, id?: string,
                                 jid?: jid, label?: string, own_fingerprint?: string, sas?: [int],
                                 sas_emoji?: [string], sas_names?: [string], verified?: bool}
    historytransfer <Upload> {acc: jid, data?: base64, headers?: {string: string}, id?: string,
                              index?: int, url?: string}

- `<Accepted>`: On the device that asked: the other device took the request and is asking its user (the key exchange is done: the other device has \<Requested\>). Show the code, ask the user whether the other screen shows the same, then `confirm` or `cancel`.
- `<Done>`: The transfer ended well. On the device that asked, after the last message is stored: reload the chat list and the open chat. On the device that was asked, once the other device took the ticket.
- `<Download>`: Only where the backend moves no files (the browser worker, `-transfer memory` or `none`): fetch this part with the host's own HTTP and answer `part_fetched` with its bytes, or `part_failed`.
- `<Failed>`: The transfer ended without one.
- `<Progress>`: How far a confirmed transfer is.
- `<Requested>`: On the device that was asked: another device of the account wants the encrypted history. Show which device, the code, and ask the user whether the other screen shows the same; ask for the store's unlock; then `confirm` or `cancel`.
- `<Upload>`: Only where the backend moves no files (the browser worker): PUT these bytes to the XEP-0363 slot named, with its headers and the content type application/octet-stream, and answer `part_uploaded`, or `part_failed`.

## ibb

XEP-0047 in-band bytestreams, the fallback transport of a direct file.

Internal, the modules' own plumbing rather than an API: `accept`, `close`, `forget`, `handler`, `open`, `refuse`, `send`.

## iq

The account's IQ tracker; the modules' plumbing, not an API.

Internal, the modules' own plumbing rather than an API: `request`, `respond`.

## jinglefile

XEP-0234 file transfer sessions behind `file accept/decline/cancel`, over the XEP-0343 data channel, XEP-0260 SOCKS5 bytestreams (direct candidates and the server's XEP-0065 proxy) and XEP-0261 IBB; with the account's SOCKS5 proxy and transport order (`proxies`, `set_proxy`, `proxy`, `set_transports`, `transports`), reserved at 0.9.9-alpha6 and live since 1.1.0.

    jinglefile proxies {acc: jid}                               -> [Socks5Proxy]
    jinglefile proxy {acc: jid}                                 -> string
    jinglefile set_proxy {acc: jid, jid: jid}                   -> string
    jinglefile set_transports {acc: jid, transports: [string]}  -> string
    jinglefile transports {acc: jid}                            -> [string]

    Socks5Proxy = {host: string, jid: jid, port: int}

- `proxies`: The XEP-0065 SOCKS5 bytestream proxies (streamhosts) the account's server lists in its disco items (identity proxy/bytestreams), asked of each for its host and port: the relays a XEP-0260 transfer offers beside its direct candidates. Kept for the stream; \[\] when the server lists none or the build has no sockets. Live since 1.1.0.
- `proxy`: The proxy the account's SOCKS5 candidates name: the one `set_proxy` picked when the server lists it, else the first `proxies` finds, '' when the server lists none. Live since 1.1.0.
- `set_proxy`: Pick the proxy the account's SOCKS5 candidates name (kept in its store); '' goes back to the first one `proxies` finds. A JID that is not one is refused. Live since 1.1.0.
- `set_transports`: Order the transports the account's direct transfers try (kept in its store): an offer names the first both ends support, and one that fails is replaced (transport-replace) by the next. A name left out is not used; an empty list goes back to the default order, datachannel socks5 ibb. A name this build does not speak (ice-udp among them) or one named twice is refused. Live since 1.1.0.
- `transports`: The account's transport order for direct transfers, as `set_transports` takes it (datachannel socks5 ibb when it has set none). Live since 1.1.0.

Internal, the modules' own plumbing rather than an API: `accept`, `cancel`, `decline`, `send`.

`Socks5Proxy`: A XEP-0065 SOCKS5 bytestream proxy (streamhost) on the account's server (jinglefile proxies). Reserved at 0.9.9-alpha6; returned since 1.1.0. `host`: The host its streamhost answer names. `jid`: The proxy's JID, what set_proxy takes. `port`: The port its streamhost answer names.

## library

Since 1.3.0. What this library is: its version and the end-to-end encryption protocols the build carries. Each protocol is a build option (libtacky's protocols.mk: WITH_OMEMO, WITH_OLM, WITH_OTR, WITH_MTPROTO, WITH_MATRIXRTC, all on by default); one left out is not in the library at all. Its module stays in the schema, and every method of it (omemo, otr, mtproto, and matrix for olm) answers an error with errorcode {TACKY NOT_BUILT \<protocol\>} and a message naming it; nothing of it is advertised, published or subscribed to, its settings are ignored, and what arrives of it is handled as by a client without it (a foreign-encryption notice, an OTR message as text). The C ABI's tacky_protocols() (embed/tacky.h) answers the same set as bits. Pure, needs no account.

    library version {}                                          -> LibraryVersion

    LibraryVersion = {known: [string], protocols: [string], version: string}

- `version`: The library's version and the end-to-end encryption protocols built in.

`LibraryVersion`: What `library version` answers (since 1.3.0). `known`: Every protocol this version of the library may carry; the ones not in `protocols` were left out of this build. `protocols`: The end-to-end encryption protocols this build carries, in the order of `known`: omemo (OMEMO 0.3 and 2), olm (Matrix's Olm and Megolm through a gateway), otr (OTR version 3 secret chats), mtproto (MTProto 2.0 secret chats), matrixrtc (MatrixRTC calls' frame encryption, not built before its crate is in the tree). A later library may name more. `version`: The release, as XEP-0092 answers it (::tacky::version when the host set one).

## linkmeta

XEP-0511 Link Metadata (0.1.1), since 1.1.6: link previews as the sender attaches them (an \<rdf:Description/\> of OpenGraph properties beside the body; under OMEMO 2 inside the envelope, and never beside a ciphertext: the legacy OMEMO profile carries none), under the setting `link_previews`, shown as Message.link_metadata. Ours are made by this device and no other: with `link_previews` `always`, `message send` fetches the body's first https link (or takes what `preview` fetched in the last 10 minutes) over the public-only path (https, public addresses only, a redirect's too; never through or around a proxy: an account with a proxy, Tor or I2P makes none, nor does a disabled account), its HTML up to 1 MiB within 4 s and its og:image up to 32 KiB within 2 s, and waits 5 s at most before the message goes without it. A receiver never fetches anything for a preview. The XEP defines no disco feature, and none is advertised.

    linkmeta preview {acc: jid, url: string}                    -> LinkMetadata

- `preview`: The preview Tacky attaches to a link we send (its title, description, site and a data: thumbnail), for a composer to show before the message goes; a `message send` of a body whose first https link it is, within 10 minutes, attaches this one without fetching again. Fetching the page reveals interest in it as opening it would (XEP-0511 7), so the host asks only while `link_previews` is `always`. Errors: "linkmeta preview: link_previews is not always", "... a preview is made of an https link only", "... offline", "... the account goes through a proxy", and, once fetched, "linkmeta preview: \<why\>" for a page that failed or has nothing to show (no title, description or small image), which is remembered as the preview is.

## matrix

Since 1.2.0. Matrix end-to-end encryption (Olm and Megolm, cross-signing, SAS emoji verification) for the chats with Matrix users and rooms through a gateway whose disco#info carries urn:tacky:matrix-e2e:0 and the identity gateway/matrix (docs/protocol/matrix-e2e-0.md). One Matrix device per installation, registered with the gateway at the first connect; every private key (the Olm account and sessions, the Megolm sessions, the cross-signing seeds) stays on the device, in the account's store; the gateway holds the public keys and relays ciphertext. A Matrix chat is an ordinary chat: `message send`, `edit` and `retract` go through Megolm when its room is encrypted (a new DM is created encrypted unless the installation setting `matrix_encrypt_dms` is 0), replies and edits name Matrix event ids, a redaction from either side retracts the row and keeps what it said as a revision (never a delete). Its rows carry Message.encryption `matrix` and sender_fp the sending device's Ed25519 key; a message whose room key has not come is a placeholder (Message.unreadable `matrix_key`) decrypted in place (message \<Edited\>) when it comes, or asked of our own verified devices (`request_keys`). Our own devices are cross-signed with one master key whose seeds are synced sealed among them (the OMEMO device link verifies them). Files go as Matrix's EncryptedFile (`send_file` and `send_album` on an encrypted Matrix chat: the file AES-256-CTR encrypted on the device, the ciphertext uploaded to the account's own store under an mxc the gateway mints, the key inside the Megolm event; a received file is a share whose `mxc://` url `file download` fetches through the gateway, checks against its SHA-256 and decrypts into the attachments store). Since 1.2.0 `react` and `clear_reactions` go as Matrix reactions (one m.reaction inside Megolm per emoji, taken back by redaction). Since 1.3.0 `send_location` goes as an m.location (geo_uri and MSC3488's location) and an m.location received is a location row, and `stickers send` as an m.sticker (its picture an EncryptedFile, as a file's) and an m.sticker received is a sticker row with no pack. Since 1.3.0 `forward` into an encrypted Matrix chat (from any chat but an OTR or MTProto one) sends what was said as it is, as Element forwards (an m.text of its words, a file as a media event of its own, encrypted and uploaded anew), the forward header on our row only; a forward out of an encrypted Matrix chat into another chat is refused with errorcode {MATRIX REFUSED forward}, never sent in clear. Since 1.3.0 the account's Megolm sessions are kept in the gateway's server-side key backup (m.megolm_backup.v1.curve25519-aes-sha2, `backup_status` and the other `backup_*` methods; on by default, its key sealed to the account's verified devices and shown as a recovery key only on request). With the installation setting `matrix_e2e_enabled` at 0 nothing is advertised or registered and the gateway is refused; unset is 1 since 1.3.0 (0 in 1.2), and an account whose server has no Matrix gateway registers nothing and advertises nothing of Matrix until one is found among its server's items or, only when the server lists none, its roster transports; the gateway registered with is pinned to the account (a server listing another later changes nothing). The module is inert in a build without tacky::olm.

    matrix backup_disable {acc: jid}                            -> string
    matrix backup_enable {acc: jid}                             -> string
    matrix backup_recovery_key {acc: jid}                       -> string
    matrix backup_restore {acc: jid, recovery_key?: string}     -> string
    matrix backup_status {acc: jid}                             -> MatrixBackupStatus
    matrix devices {acc: jid, mxid: string}                     -> [MatrixDevice]
    matrix members {acc: jid, jid: jid}                         -> [MatrixMember]
    matrix own_keys {acc: jid}                                  -> MatrixOwnKeys
    matrix pull {acc: jid, event: string, jid?: jid}            -> string
    matrix request_keys {acc: jid, jid: jid}                    -> string
    matrix reset_cross_signing {acc: jid}                       -> string
    matrix sas_accept {acc: jid, txn: string}                   -> string
    matrix sas_cancel {acc: jid, txn: string}                   -> string
    matrix sas_match {acc: jid, txn: string}                    -> string
    matrix sas_mismatch {acc: jid, txn: string}                 -> string
    matrix set_encrypted {acc: jid, jid: jid}                   -> string
    matrix state {acc: jid, jid: jid}                           -> MatrixChatState
    matrix trust {acc: jid, device: string, mxid: string, trust: MatrixTrust}
    matrix verify_user {acc: jid, mxid: string, device?: string} -> MatrixSas

    MatrixBackupStatus = {backed_up: int, enabled: bool, error: string, key_held: bool,
                          state: MatrixBackupState, total: int, version: string}
    MatrixBackupState = "off" | "unavailable" | "waiting" | "ready" | "uploading" | "restoring"
    MatrixDevice = {curve25519: string, device_id: string, ed25519: string,
                    first_seen: timestamp_ms, last_used: timestamp_ms, mxid: string, name: string,
                    signed_by_ssk: bool, trust: MatrixTrust}
    MatrixTrust = "verified" | "unverified" | "blocked"
    MatrixMember = {devices: [MatrixDevice], mxid: string, name: string, verified: bool}
    MatrixOwnKeys = {cross_signing_ready: bool, curve25519: string, device_id: string,
                     ed25519: string, master_key: string, mxid: string}
    MatrixChatState = {algorithm: string, attention: int, direct: bool, encrypted: bool, jid: jid,
                       members: [MatrixMember], own_device: string, own_verified: bool,
                       room_id: string}
    MatrixSas = {decimal: [int], device: string, emoji: [SasEmoji], mxid: string, reason: string,
                 stage: MatrixSasStage, txn: string}
    SasEmoji = {emoji: string, name: string}
    MatrixSasStage = "requested" | "ready" | "started" | "keys" | "mac" | "done" | "cancelled"

- `backup_disable`: Turn the account's Matrix key backup off: the version is deleted on the gateway, this device forgets the backup's key and the word "off" is sealed to the account's verified devices in its place, so none of them makes another until `backup_enable`. matrix \<BackupChanged\>. Errorcode {MATRIX OFF} with Matrix E2EE off, {MATRIX NOT_READY} before this device is registered with the gateway.
- `backup_enable`: Turn the account's Matrix key backup on (it is on by default; this undoes `backup_disable`, or replaces a backup whose key no device of the account holds): the backup whose key this device holds is resumed, else a new one is made (a fresh key, its version on the gateway signed by the account's master key, the key sealed to the account's verified devices) and every Megolm session this device holds goes up, then each new one as it comes. matrix \<BackupChanged\>. Errorcode {MATRIX OFF} with Matrix E2EE off, {MATRIX NOT_READY} before this device is registered with the gateway.
- `backup_recovery_key`: The backup's recovery key, for the user to write down: the spec's base58 form in twelve groups of four characters (`EsTc LW2K ...`). It opens the account's backup on a device that has no other (`backup_restore -recovery_key`); show it only when the user asks. Errorcode {MATRIX NO_KEY} when this device holds no key of the backup.
- `backup_restore`: Fetch every session of the rooms this device knows from the account's key backup (done by itself once per backup version; placeholders are also asked of the backup one by one): each is checked against its session id and taken as a forwarded room key, its placeholders decrypted in place (message \<Edited\>). With `recovery_key`, the key the user typed: checked against the backup's public key, then kept and sealed to the account's verified devices. matrix \<BackupChanged\> with `restored` when done, or with `error`. Errorcode {MATRIX ARG} for a recovery key with a character wrong or missing, {MATRIX NO_KEY} without one when this device holds none, {MATRIX NOT_READY} when the backup is not ready here (`backup_status` says why), {MATRIX OFFLINE} when not connected.
- `backup_status`: The account's Matrix key backup on this device.
- `devices`: A Matrix user's devices.
- `members`: The chat's members and their devices.
- `own_keys`: This device's Matrix identity.
- `pull`: Re-emit an event.
- `request_keys`: Send m.room_key_request again for every pending session of the chat (to our own verified devices; the placeholders decrypt in place when one answers). Errorcode {MATRIX NO_CHAT} for a chat that is no Matrix chat.
- `reset_cross_signing`: New master, self-signing and user-signing keys, re-signed, re-uploaded, re-sealed.
- `sas_accept`: Accept an incoming verification request.
- `sas_cancel`: Cancel a verification (m.user).
- `sas_match`: The user says the emoji match.
- `sas_mismatch`: The user says the emoji differ: cancelled m.mismatched_sas.
- `set_encrypted`: Turn on encryption in the chat (m.room.encryption); a new DM is created encrypted. Errorcode {MATRIX FORBIDDEN} when our power level is below the room's.
- `state`: A Matrix chat's encryption.
- `trust`: Set a device's trust by hand: `verified` after comparing its Ed25519 key, `blocked` to withhold room keys from it (the sessions it had rotate), `unverified` to accept a changed key.
- `verify_user`: Start an emoji verification: to-device to one device, or in-room in the DM when -device is absent. The rest is told as matrix \<Sas\>. Errorcode {MATRIX NO_CHAT} when -device is absent and there is no DM with them.

`MatrixBackupStatus`: Since 1.3.0. The account's Matrix key backup on this device (`matrix backup_status`; matrix \<BackupChanged\> carries the same fields). `backed_up`: This device's Megolm sessions on the backup's current version. `enabled`: The backup is on for the account (the default while Matrix E2EE is on). `error`: The last failure in words, for the user; "" for none. `key_held`: This device holds the backup's private key (`backup_recovery_key` answers). `state`: Where it stands. `total`: The Megolm sessions this device holds. `version`: The backup's version on the gateway, "" for none known.

`MatrixBackupState`: Since 1.3.0. Where the account's Matrix key backup stands on this device: `off` (turned off by `backup_disable` on a device of the account, or Matrix E2EE off), `unavailable` (the gateway has no key backup), `waiting` (not asked yet this session, the device not cross-signed yet, or a backup whose key this device does not hold: the sealed key from a verified device of the account, or `backup_restore -recovery_key`, opens it), `ready`, `uploading` (sessions being put up), `restoring` (sessions being fetched).

`MatrixDevice`: One Matrix device (`matrix devices`). `curve25519`: Its Curve25519 key, unpadded base64. `device_id`: The Matrix device id. `ed25519`: Its Ed25519 key, unpadded base64 (Message.sender_fp of its messages). `first_seen`: When this device first saw it. `last_used`: When a message last came from or went to it, 0 for never. `mxid`: The owner. `name`: Its display name, "" for none. `signed_by_ssk`: Its keys carry its owner's self-signing signature (cross-signed). `trust`: How it is trusted.

`MatrixTrust`: How a Matrix device is trusted here: `verified` (by emoji, by hand, or through a verified master key), `unverified` (keys shared to it and its messages read: Element's grey shield) or `blocked` (withheld m.blacklisted; its messages marked untrusted_sender; also a device whose key changed under its id, until the user decides).

`MatrixMember`: A member of a Matrix chat and their devices (`matrix members`). `devices`: Their devices. `mxid`: The member's Matrix id. `name`: Their display name, "" for none. `verified`: Their master key is verified here.

`MatrixOwnKeys`: This device's Matrix identity (`matrix own_keys`). `cross_signing_ready`: The account's cross-signing keys are here and this device is signed. `curve25519`: Its Curve25519 key. `device_id`: This device's id. `ed25519`: Its Ed25519 key. `master_key`: The master key, "" before cross-signing. `mxid`: The account's Matrix id.

`MatrixChatState`: A Matrix chat's encryption (`matrix state`). `algorithm`: The room's algorithm, m.megolm.v1.aes-sha2; "" when not encrypted. `attention`: Devices waiting for the user: a changed key, a new device of a verified user. `direct`: A DM. `encrypted`: Whether the room has m.room.encryption. `jid`: The chat. `members`: The members and their devices. `own_device`: This device's Matrix device id. `own_verified`: This device is cross-signed by the account's self-signing key. `room_id`: The Matrix room id, "" before the room exists (a DM not yet created).

`MatrixSas`: An emoji verification (`matrix verify_user`; matrix \<Sas\> carries the same). `decimal`: The three numbers from stage `keys` on; empty before. `device`: Their device, "" until known (an in-room request). `emoji`: The seven emoji from stage `keys` on; empty before. `mxid`: The other user. `reason`: Why it was cancelled (the m.key.verification.cancel code), "" otherwise. `stage`: Where it stands. `txn`: The transaction id.

`SasEmoji`: One emoji of a short authentication string and its English name (the Matrix SAS table, sas.tcl SAS_EMOJI). `emoji`: The emoji. `name`: Its name in the spec's table.

`MatrixSasStage`: Where an emoji verification stands.

Events:

    matrix <BackupChanged> {acc: jid, backed_up: int, enabled: bool, error: string, key_held: bool,
                            restored: int, state: MatrixBackupState, total: int, version: string}
    matrix <DecryptFailed> {acc: jid, jid: jid, reason: string, text: string}
    matrix <KeyChanged> {acc: jid, device: string, mxid: string}
    matrix <Members> {acc: jid, jid: jid}
    matrix <NewDevice> {acc: jid, device: string, mxid: string}
    matrix <OwnKeysReady> {acc: jid}
    matrix <Sas> {acc: jid, decimal: [int], device: string, emoji: [SasEmoji], mxid: string,
                  reason: string, stage: MatrixSasStage, txn: string}
    matrix <State> {acc: jid, attention: int, encrypted: bool, jid: jid}

- `<BackupChanged>`: The account's Matrix key backup changed on this device: its state, its counts, a failure, or a restore done (`restored` the sessions it took).
- `<DecryptFailed>`: A Matrix message could not be read.
- `<KeyChanged>`: A device's Ed25519 key changed under its id: it is blocked until the user decides. Since 1.2.12 also with `device` "" when the master key of a user the user had verified changed: the user is no longer verified (nor any device of theirs that was so through it).
- `<Members>`: A chat's members or their devices changed: ask `matrix members` again.
- `<NewDevice>`: A device seen for the first time on a verified user.
- `<OwnKeysReady>`: This device's Matrix keys are registered and cross-signed.
- `<Sas>`: An emoji verification moved.
- `<State>`: A Matrix chat's encryption changed.

## meetings

XEP-0483 HTTP Online Meetings, since 1.2.0 (reserved at 1.1.6): a meeting on a web service (Jitsi, Galene, ...) requested from the account's server, and XEP-0482 invitations to it with the XEP-0066 and body fallbacks. Joining a meeting is the host's: it opens the URL. An invitation from someone else arriving live is \<Invited\> (its row is stored as before, the body fallback); answers to ours are \<Answered\>, a withdrawn one \<Retracted\>; a call invite to a Muji room stays groupcall's. We advertise urn:xmpp:http:online-meetings:invite:0. Since 1.2.1, in a chat whose OMEMO is on, invite, accept, reject, leave and retract refuse (error code MEETINGS ENCRYPTED) rather than put the meeting's URL, its bearer secret, in the clear. Since 1.3.0 services and providers walk the server's disco#items (the first 50) for the providers that offer meetings beside the server itself, and create asks the provider of its type. Since 1.3.0 the invitations (the newest 256) are kept in the account's store and outlive a restart, and in a chat whose OMEMO is on every meeting message goes sealed inside an OMEMO 2 envelope as groupcall's call invites do (XEP-0384's fallback body beside an invitation's ciphertext), refused with MEETINGS ENCRYPTED only where no device of the chat can read an envelope (OMEMO 0.3 alone); an answer to an invitation that came in the clear goes in the clear. Missing: a peer's caps are not asked before inviting it.

    meetings accept {acc: jid, id: string, jid: jid}            -> string
    meetings create {acc: jid, type: string, desc?: string, id?: string, to?: jid} -> Meeting
    meetings invite {acc: jid, jid: jid, type: string, url: string, desc?: string} -> string
    meetings leave {acc: jid, id: string, jid: jid}             -> string
    meetings providers {acc: jid}                               -> [MeetingProvider]
    meetings reject {acc: jid, id: string, jid: jid}            -> string
    meetings retract {acc: jid, id: string, jid: jid}           -> string
    meetings services {acc: jid}                                -> [string]

    Meeting = {type: string, url: string, desc?: string, initiate_url?: string, ...}
    MeetingProvider = {jid: jid, types: [string], ...}

- `accept`: Accept an invitation (\<accept id/\> with its \<external/\> and \<meeting/\>); the host then opens the meeting's URL.
- `create`: Ask a provider to set up an online meeting of a type it offers (an IQ get of \<query xmlns='urn:xmpp:http:online-meetings:0' type id\>\<desc/\>\</query\>): -to, else (since 1.3.0) the provider the last services or providers walk found for the type, else the server. Answers the Meeting; open its initiate_url first when it has one. A refusal (an unknown type, a name in use, a quota) reaches -onerror with the server's text, a quota's retry time after it.
- `invite`: Invite a contact or a room to a meeting: an XEP-0482 \<invite/\> with \<external uri/\> and \<meeting/\>, and a body and OOB link for clients without it. Answers the invitation's message id. The URL must be https or a web+ protocol handler. Since 1.2.1 refused (MEETINGS ENCRYPTED) in a chat whose OMEMO is on; since 1.3.0 sent there inside an OMEMO 2 envelope, refused only where no device of the chat can read one.
- `leave`: Tell the inviter the account left the meeting (\<left id/\>).
- `providers`: Since 1.3.0: who offers to create meetings, with their types: the server (asked of its disco#info) and the items of its disco#items, the first 50 without a node, each asked of its disco#info (urn:xmpp:http:online-meetings:initiate:0 and one urn:xmpp:http:online-meetings#\<type\> each). The server first, then the items in the order it lists them; empty when none offers any. A refusal of the server's disco#info reaches -onerror; an item that refuses is left out.
- `reject`: Decline an invitation (\<reject id/\>).
- `retract`: Withdraw an invitation the account sent (\<retract id/\>).
- `services`: The meeting service types the account's server offers to create meetings with, asked of its disco#info (urn:xmpp:http:online-meetings:initiate:0 and one urn:xmpp:http:online-meetings#\<type\> each); since 1.3.0 with the types of the providers its disco#items lists (as providers walks them), each once, the server's first; empty when none offers any.

`Meeting`: An HTTP online meeting (XEP-0483): its service type and the URLs to join and to create it. Since 1.2.0 (reserved at 1.1.6). `desc`: Its description, '' when none. `initiate_url`: What the requester opens first to create and configure it (\<initiate\>\<url/\>), '' when the server created it already. `type`: The meeting service's type (jitsi, galene, ...). `url`: What invitees open to join (the invitation's \<external uri/\>).

`MeetingProvider`: Since 1.3.0: an entity that creates XEP-0483 meetings, the account's server or an item of its disco#items, and the meeting types it offers. `jid`: The provider, what create's -to takes. `types`: The meeting types it offers (jitsi, galene, ...), in its order.

Events:

    meetings <Answered> {acc: jid, answer: string, id: string, jid: jid}
    meetings <Invited> {acc: jid, id: string, jid: jid, meeting: Meeting}
    meetings <Retracted> {acc: jid, id: string, jid: jid}

- `<Answered>`: The one an invitation of the account's went to answered it: accepted, rejected or left the meeting. In a room, any occupant's answer.
- `<Invited>`: Someone invited the account to an online meeting; told only for an invitation arriving live (not one the server held or the archive brought back).
- `<Retracted>`: An invitation to the account was withdrawn by its sender.

## microblog

XEP-0277 Microblogging over XMPP (Deferred, 0.6.5) as the microblog profile of XEP-0472 Pubsub Social Feed (0.2.1), with XEP-0470 Pubsub Attachments (0.2.0) for reactions and "noticed". A feed is any pubsub node holding Atom entries: a person's urn:xmpp:microblog:0 PEP node (their microblog, read by contacts through urn:xmpp:microblog:0+notify, which is advertised, and by anyone else through a subscription), or a node on a pubsub service (a community's feed, create_feed). Every method takes -jid and -node for the feed, the account's own microblog when left out. A post links a comments node of its own, urn:xmpp:microblog:0:comments/\<id\> on pubsub.\<domain\>, open to anyone's comments, and an attachments node urn:xmpp:pubsub-attachments:1/\<the post's xmpp: URI\> on the feed's service; the account follows both for its own posts and the comments of the posts it comments on. Comments and attachments are read from the services; since 1.3.0 the account's store keeps the posts of the feeds it reads as its own (its microblog, a contact's, one it follows), at most 512 a feed, the oldest dropped, filled from the notifications and from posts reads, and answers posts and posts_page from them while the account is not connected (before, nothing was stored). Reserved at 0.9.9-alpha6; implemented since 1.2.0 (urn:xmpp:microblog:0+notify and urn:xmpp:pubsub-social-feed:1 advertised).

    microblog attachments {acc: jid, id?: string, item?: string, jid?: jid, node?: string} -> [MicroblogAttachment]
    microblog comment {acc: jid, content: string, id: string, jid: jid, node?: string} -> string
    microblog comments {acc: jid, id: string, jid: jid, before?: string, max?: int, node?: string} -> [MicroblogPost]
    microblog create_feed {acc: jid, title: string, access?: string, description?: string,
                           jid?: jid, node?: string, publish?: string}   -> string
    microblog feed {acc: jid, jid?: jid, node?: string}         -> MicroblogFeed
    microblog feeds {acc: jid, jid?: jid}                       -> [MicroblogFeed]
    microblog posts {acc: jid, after?: string, before?: string, jid?: jid, max?: int, node?: string} -> [MicroblogPost]
    microblog posts_page {acc: jid, after?: string, before?: string, jid?: jid, max?: int,
                          node?: string}   -> MicroblogPage
    microblog publish {acc: jid, title: string, access?: string, categories?: [string],
                       comments?: bool, content?: string, enclosures?: [string], geoloc?: [double],
                       id?: string, jid?: jid, links?: [string], node?: string, reply_to?: string,
                       via?: string, xhtml?: string}   -> string
    microblog react {acc: jid, id?: string, item?: string, jid?: jid, node?: string, noticed?: bool,
                     reactions?: [string]}   -> string
    microblog retract {acc: jid, id: string, jid?: jid, node?: string} -> string
    microblog retract_comment {acc: jid, comment: string, id: string, jid: jid, node?: string} -> string
    microblog subscribe {acc: jid, jid: jid, node?: string}     -> string
    microblog unsubscribe {acc: jid, jid: jid, node?: string}   -> string

    MicroblogAttachment = {jid: jid, noticed: bool, noticed_at: timestamp_s, reactions: [string],
                           verified: bool, ...}
    MicroblogPost = {atom_id: string, author: string, author_jid: jid, content: string, id: string,
                     jid: jid, node: string, published: timestamp_s, publisher: string,
                     title: string, updated: timestamp_s, uri: string, verified: bool,
                     categories?: [string], comments?: string, enclosures?: [string], lat?: double,
                     links?: [string], lon?: double, reply_to?: string, via?: string,
                     xhtml?: string, ...}
    MicroblogFeed = {access_model: string, description: string, jid: jid, node: string,
                     owners: [string], publish_model: string, social: bool, title: string,
                     type: string, atom_id?: string, author?: string, author_jid?: jid,
                     updated?: timestamp_s, ...}
    MicroblogPage = {count: string, first: string, last: string, posts: [MicroblogPost], ...}

- `attachments`: Every JID's XEP-0470 attachments on a post, read from its attachments node; an item whose id is no bare JID, or that the service stamps with another publisher, is left out, and since 1.2.10 so is an unstamped one from a service that does not check ids itself (its disco#info is asked once a session). A post with no attachments node has none.
- `comment`: Comment on a post: an Atom entry naming the account as its author and answering the post (\<thr:in-reply-to/\>), published on the comments node the post links. The account then follows that node. Answers the comment's item id.
- `comments`: The comments on a post, oldest first, read from the comments node its \<link rel='replies'/\> names.
- `create_feed`: Make a community's feed: a node on a pubsub service with XEP-0472's base profile (pubsub#type urn:xmpp:pubsub-social-feed:1, persist_items, max_items max, notify_retract, send_last_published_item never) and itemreply publisher, so each item names who published it. Since 1.3.0 deliver_payloads false (the profile's SHOULD): each notification names the item alone and is fetched before \<Post\> (before, the service's default, true). A service that will not take the form is asked again without max_items max, then without deliver_payloads. Answers the node's name. Members and publishers are then pubsub set_affiliations' business.
- `feed`: A feed's metadata (XEP-0060 §5.4's pubsub#meta-data, XEP-0472 §5): its title, description, pubsub#type, access and publish models and owners. Since 1.3.0 also its XEP-0277 §5 metadata item (id 0, an Atom \<feed/\>): its id, author and updated, and its title where the node has no pubsub#title; a node without one answers the meta-data alone.
- `feeds`: The social feeds of a pubsub service (XEP-0472 §3): its nodes (disco#items, at most 64, comments and attachments nodes left out) whose pubsub#type is a social feed's (urn:xmpp:pubsub-social-feed:1, its gallery and stories profiles, urn:xmpp:microblog:0), each with its metadata, by title.
- `posts`: The posts of a feed, newest first: a person's microblog (the account's own when -jid is left out) or any other feed. A feed that does not exist has none. Since 1.3.0 a feed of the account's own, a contact's or one it follows is kept in the store as it is read (each post new to it or changed also told as \<Post\>), and while the account is not connected posts answers from the store, paging it by before and after, asking nothing.
- `posts_page`: A page of a feed's posts as posts answers them, newest first, with XEP-0059's \<set/\> echoed: always asked as an RSM page (\<max/\>, and \<after/\> or \<before/\> when given), so first, last and count say where the page stands in the service's order; a host asks the next with after = last, the one before with before = first, until a page comes back empty. A feed that does not exist has none (all ''). While the account is not connected it answers from the store: first and last the page's ids, count the posts kept. A service that does not page a node's items (no \<set/\> in its answer: Prosody 13) has answered all it holds: the page is all of it, max notwithstanding, first and last ''.
- `publish`: Publish a post on a feed as an Atom entry (XEP-0472 §4.2): the account's own microblog by default, whose node is made or kept at -access with persist_items and max_items max through publish-options (configured and published again where the node differs). Unless -comments 0, a comments node urn:xmpp:microblog:0:comments/\<id\> is made on pubsub.\<domain\> (access and publish model open) and linked from the entry (\<link rel='replies' title='comments'/\>); a service that will not make it leaves the post without one. After it is published an attachments node is made for it on the feed's service (XEP-0470 §5.1; a service that makes its own refuses, which is fine), and the account follows both. Given -id it replaces that post, keeping its \<published/\> and its comments node (an edit). Answers the item id. Since 1.3.0 the account's first new post on its own microblog also writes the node's XEP-0277 §5 metadata item (id 0, a \<feed/\> titled "\<localpart\>'s microblog", the account its author) when the node lacks one, once (kept in the store). Since 1.3.0 a post without enclosures to any feed but the account's own microblog first reads the feed node's disco#info (kept for the session), and one whose pubsub#type is XEP-0472's gallery profile (urn:xmpp:pubsub-social-feed:gallery:1) is refused in words: every item there carries a picture.
- `react`: Set the account's XEP-0470 attachments on a post: its reactions (emoji, each once, at most 32) and whether it has noticed the post (a "like"). The account's one item on the post's attachments node (its id the account's bare JID) is read, what is given replaced, and every attachment this library does not know kept, then published again; with nothing left it is retracted. An item whose publisher made no attachments node takes none: that is the error (the node is never made by the one attaching, XEP-0470 §4.1). Since 1.3.0 any item, through item.
- `retract`: Retract a post (notify='true', so subscribers drop it) and delete its comments node and attachments node.
- `retract_comment`: Retract one of the account's own comments from a post's comments node.
- `subscribe`: Follow a feed explicitly (XEP-0060 §6.1): a person who is not a contact (a contact's microblog arrives already, through urn:xmpp:microblog:0+notify) or a community's feed. Its posts come as \<Post\> and \<Retracted\>. Answers the subscription's state: subscribed or pending.
- `unsubscribe`: Stop following a feed subscribe followed. Since 1.3.0 the feed's kept posts go with it (not a contact's microblog, which +notify keeps bringing).

`MicroblogAttachment`: One JID's XEP-0470 attachments on a post (since 1.2.0). `jid`: Whose: the item's id, a bare JID. `noticed`: Whether they noticed the post (XEP-0470 §6, a "like"). `noticed_at`: When, 0 when not given. `reactions`: Their reactions, each once. `verified`: Whether the item is known to be that JID's: the service stamped it with that JID as its publisher, or says it checks ids itself (urn:xmpp:pubsub-attachments:1 in its disco#info, XEP-0470 §4.4-4.5). Since 1.2.10 always true: an item that is neither is left out (before, it was listed as the publisher's word), and our attachments nodes ask the service to stamp items (pubsub#itemreply publisher).

`MicroblogPost`: A post or comment on a XEP-0472 feed (XEP-0277's being the microblog profile): an Atom entry (RFC 4287) published as a pubsub item, a post on its feed's node, a comment on the post's comments node. Since 1.2.0 returned by posts and comments and carried by \<Post\> and \<Comment\>. `atom_id`: The Atom \<id/\>, as the publisher wrote it (a tag: URI or the xmpp: one). `author`: The Atom \<author\>\<name/\>, '' when none. `author_jid`: The author from the Atom \<author\>\<uri/\> (xmpp:), '' when none; for a comment, who wrote it, which the node's owner may not be. `categories`: The Atom \<category term/\> values. `comments`: The comments node's xmpp: URI (\<link rel='replies' title='comments'/\>), '' when comments are not open or (since 1.2.1) the link is no xmpp: item URI. `content`: The Atom \<content/\> as plain text, '' when none. Content of type='html' is the HTML source as text, the publisher's, scripts included: a host shows it as text or through a sanitiser of its own (said since 1.2.1). For type='xhtml' it is the markup's text (since 1.3.0 the content's markup is in xhtml). `enclosures`: Since 1.2.0. The media URLs (\<link rel='enclosure'/\>). `id`: The pubsub item id, what retract, comments and comment take. `jid`: The feed's service: the bare JID of the person whose PEP node it is, a pubsub service, or for a comment the comments node's service. `lat`: Since 1.3.0. The entry's XEP-0080 \<geoloc/\> latitude (XEP-0277 §6), decimal degrees; absent when it has none, or none in range. `links`: The other links' URIs (rel alternate and related), in the entry's order. `lon`: Since 1.3.0. The entry's \<geoloc/\> longitude; absent with lat. `node`: Since 1.2.0. The feed's node (or the comments node). `published`: The Atom \<published/\>. `publisher`: Since 1.2.0. Who published the item, as the service stamps it (XEP-0060 §7.1.2.2), '' when the service names none. `reply_to`: The entry it answers (\<thr:in-reply-to href/\>, RFC 4685), as an xmpp: URI; '' when none or (since 1.2.1) when it names no xmpp: item URI. `title`: The Atom \<title/\> as plain text: a post's text when it has no content (the XEP's short-post form). `updated`: The Atom \<updated/\>, later than published once the post was edited. `uri`: The entry's own xmpp: URI (xmpp:\<jid\>?;node=\<node\>;item=\<id\>), what publish's reply_to takes. `verified`: Since 1.2.0. Whether author_jid is confirmed: the service stamps the item with that bare JID as publisher, or names none and author_jid is the service itself (a person's PEP node). A repost names its original author unverified; anything else unverified is only the publisher's word. `via`: For a repost, the original's URI (\<link rel='via'/\>); '' when none. `xhtml`: The content as XHTML (type='xhtml'), else the title's, as a \<div xmlns='http://www.w3.org/1999/xhtml'/\>; '' when the entry has only text. Since 1.3.0 sanitised: only XEP-0071's recommended elements (a, blockquote, br, cite, em, img, li, ol, p, span, strong, ul), with href (http, https, xmpp, mailto), src (http, https) and alt alone; script, style and foreign-namespace elements go whole, others are unwrapped to their text; at most 1000 elements, 32 deep, 32768 characters of text. Before 1.3.0 it was the title's markup as it came.

`MicroblogFeed`: A XEP-0472 feed's metadata (since 1.2.0). `access_model`: pubsub#access_model, '' when not told. `atom_id`: Since 1.3.0, `feed` only: the Atom \<id/\> of the node's metadata item (XEP-0277 §5), '' when none. `author`: Since 1.3.0, `feed` only: the metadata item's \<author\>\<name/\>, '' when none. `author_jid`: Since 1.3.0, `feed` only: the metadata item's author (\<author\>\<uri/\>, xmpp:), '' when none or no bare JID. `description`: pubsub#description, '' when none. `jid`: The service. `node`: The node. `owners`: pubsub#owner, the owners' JIDs as the service lists them. `publish_model`: pubsub#publish_model, '' when not told. `social`: Whether pubsub#type is a social feed's, or the node is urn:xmpp:microblog:0. `title`: pubsub#title, '' when none; since 1.3.0 on `feed` the metadata item's \<title/\> when the node has no pubsub#title. `type`: pubsub#type, '' when none. `updated`: Since 1.3.0, `feed` only: the metadata item's \<updated/\>, 0 when none.

`MicroblogPage`: A page of a feed's posts with the service's XEP-0059 \<set/\> (since 1.3.0, microblog posts_page). `count`: The RSM \<count/\>, the node's items in all; '' when not given. `first`: The RSM \<first/\>, the first item id of the page in the service's order; '' when the service did not page. `last`: The RSM \<last/\>, what after takes for the next page; '' when the service did not page. `posts`: The page's posts, newest first.

Events:

    microblog <Attachments> {acc: jid, attachment: MicroblogAttachment, id: string, jid: jid,
                             node: string}
    microblog <Comment> {acc: jid, comment: MicroblogPost, id: string, jid: jid, node: string}
    microblog <CommentRetracted> {acc: jid, comment: string, id: string, jid: jid, node: string}
    microblog <Post> {acc: jid, jid: jid, node: string, post: MicroblogPost}
    microblog <Retracted> {acc: jid, id: string, jid: jid, node: string}

- `<Attachments>`: A JID's XEP-0470 attachments on one of the account's own posts changed (the account follows its posts' attachments nodes); a retracted item is an attachment with nothing noticed and no reactions.
- `<Comment>`: A comment arrived on a post whose comments node the account follows: its own posts', and those it commented on.
- `<CommentRetracted>`: A comment was retracted from a post whose comments node the account follows.
- `<Post>`: A post was published or edited on a feed the account reads: a contact's microblog (+notify), one it follows (subscribe), or its own (here or on another device). A notification without its payload is fetched first. Since 1.3.0 told once per post and version: a notification of an item the store holds unchanged (a last item sent again, a fetch of what a notification brought) is not told again; a posts read tells the posts new to the store.
- `<Retracted>`: A post was retracted from a feed the account reads. Since 1.3.0 the post leaves the store too.

### Feeds, posts, comments and reactions

A feed is a pubsub node holding Atom entries (XEP-0472). Two kinds matter:

- A person's microblog: the `urn:xmpp:microblog:0` node on their own PEP
  service (XEP-0277). Contacts get its posts unasked, because we advertise
  `urn:xmpp:microblog:0+notify`. Anyone else is followed with `subscribe`.
- A community's feed: a node on a pubsub service, usually
  `pubsub.<domain>`. `create_feed` makes one, `feeds` lists a service's,
  `feed` reads one's title and models, `subscribe` follows it.

Every call takes `-jid` (the service) and `-node`. Left out, they name the
account's own microblog.

`publish` posts a title, an optional longer content, links, enclosures
(media URLs, from an upload), tags, a reply (`-reply_to`, the answered
post's `uri`) or a repost (`-via`). A new post gets two nodes:

- its comments node, `urn:xmpp:microblog:0:comments/<id>` on
  `pubsub.<domain>`, open to anyone's comments;
- its attachments node (XEP-0470), on the feed's service, for reactions
  and "noticed".

The account follows both, so `<Comment>` and `<Attachments>` arrive for
its own posts. `publish -id` edits a post and keeps its date and comments.
`retract` removes the post and deletes both nodes.

`comment` posts on a post's comments node and follows it. `react` sets the
account's reactions and noticed on a post and keeps attachments it does
not know. `attachments` lists everyone's.

Nothing is stored: `posts` and `comments` read the services, and the
events tell what changes. A post's `verified` says whether its author is
the publisher the service stamped. Treat an unverified author as a claim.

#### A community on a pubsub service

A community is an open node on `pubsub.<domain>`. The server must:

- let users create nodes (ejabberd: `access_createnode`, `all` by default;
  Prosody: `add_permissions = { ["prosody:registered"] = { "pubsub:create-node" } }`
  on the pubsub component);
- take `pubsub#itemreply` `publisher`, so items name who posted (both do);
- allow enough items (Prosody: `pubsub_max_items`, 256 by default;
  ejabberd: `max_items_node`, 1000);
- run a pubsub service at all. Prosody needs `Component "pubsub.<domain>" "pubsub"`.

Members and publishers are then the owner's to set with
`pubsub set_affiliations`. Comments on posts need the same service:
`pubsub.<the poster's domain>` with node creation open.

## mix

The MIX family of channels (XEP-0369 MIX-CORE, XEP-0403 MIX-PRESENCE, XEP-0405 MIX-PAM, XEP-0406 MIX-ADMIN, XEP-0407 MIX-MISC; XEP-0404 MIX-ANON and XEP-0408 MIX-MUC interop as far as a service offers them): group chats as channels of pubsub nodes, joined through the account's own server and kept in its roster. Reserved since 1.1.6, implemented since 1.3.0. A channel's chat is `channel?join`, the shape of a room's: its rows come from the channel's messages (sender `channel/nick`, the participant id as `occupant_id`, the channel's message id as `server_id`), `message send` to it writes to the channel, its history is the channel's MAM archive, and the chat list names its kind `mix`. The roster's channels (marked by the server when the roster get carries \<annotate/\>, which it does once the account's server names urn:xmpp:mix:pam:2) are no contacts: `roster get` leaves them out. OMEMO is not offered in a channel. urn:xmpp:mix:core:1 and urn:xmpp:mix:pam:2 are advertised.

    mix access {acc: jid, channel: jid, list: string}           -> [string]
    mix config {acc: jid, channel: jid}                         -> DataForm
    mix create {acc: jid, service: jid, channel?: string}       -> jid
    mix destroy {acc: jid, channel: jid}                        -> string
    mix info {acc: jid, channel: jid}                           -> MixChannel
    mix invite {acc: jid, channel: jid, invitee: jid}           -> string
    mix join {acc: jid, channel: jid, nick?: string, presence?: bool} -> MixChannel
    mix leave {acc: jid, channel: jid}                          -> string
    mix list {acc: jid}                                         -> [MixChannel]
    mix messages {acc: jid, channel: jid, before?: string, max?: int} -> [Message]
    mix participants {acc: jid, channel: jid}                   -> [MixParticipant]
    mix register_nick {acc: jid, nick: string, service: jid}    -> string
    mix retract {acc: jid, channel: jid, id: string}            -> string
    mix set_access {acc: jid, channel: jid, jid: string, list: string, add?: bool} -> string
    mix set_config {acc: jid, channel: jid, form: dict}         -> string
    mix set_nick {acc: jid, channel: jid, nick: string}         -> string

    MixChannel = {jid: jid, contact?: [jid], description?: string, name?: string, nick?: string,
                  nodes?: [string], participant_id?: string, ...}
    MixParticipant = {id: string, available?: bool, jid?: jid, nick?: string, ...}

- `access`: The JIDs (users or whole domains) on a channel's allowed or banned node. XEP-0406's allowed or banned node read with a pubsub items get; a service that keeps neither (ejabberd 26.09) refuses it, and the refusal is the error.
- `config`: A channel's configuration form (XEP-0406 config node), for its owners and administrators. A service that keeps no config node (ejabberd 26.09) refuses it, and the refusal is the error.
- `create`: Create a channel on a MIX service, the account its owner (XEP-0369 \<create/\>). Answers the new channel's bare JID; without -channel the service names an ad-hoc one. The service's refusal (not allowed, a name taken) is the error, in its words.
- `destroy`: Destroy a channel the account owns (XEP-0369 \<destroy/\> to its service). Sent to the channel's service; only its owner may (the service's refusal is the error).
- `info`: A channel's information node (name, description, contacts) and, for a channel of ours, our nick and participant id. A channel of ours whose service keeps no information node (ejabberd 26.09: service-unavailable) is answered with what the account knows of it (our nick, participant id and nodes; name and description ''). What the node says is kept and names the channel's chat-list row.
- `invite`: Invite a user to a channel: the channel is asked for an invitation (XEP-0407 \<invite/\>) and it is sent to the invitee in a message. The channel is asked with an iq get of \<invite/\>; the invitation it gives goes to the invitee as a message of ours in their chat (stored as any send, body xmpp:\<channel\>?join), the \<invitation/\> inside any encryption. ejabberd 26.09 offers no XEP-0407 and refuses it.
- `join`: Join a channel through the account's own server (XEP-0405 \<client-join/\>), subscribing to its messages, participants and information nodes and, with -presence, its presence node (XEP-0403); the server adds it to the roster. Answers the channel as joined, with our participant id. Needs a server that offers XEP-0405: with an account disco#info that names no urn:xmpp:mix:pam:2 the call fails at once. Answers the channel with the nodes the channel took (ejabberd 26.09 takes messages and participants only). The join then reads the channel's archive (its chat's catch-up), its information and participants, and, where it took the presence node, sends our presence to it and every change of ours after.
- `leave`: Leave a channel through the account's own server (XEP-0405 \<client-leave/\>), which takes it off the roster. The channel goes from `mix list` and the chat list; its chat's history stays.
- `list`: The MIX channels the account is a participant of, as its server's roster marks them (XEP-0405 roster annotation, each with our participant id). Kept in the account's store, so a versioned roster get that changes nothing keeps them.
- `messages`: A channel's history from its MAM archive, a page back from -before (the newest when left out). A MAM query to the channel (XEP-0369 §6.2), -max at most 250; the page's messages are stored as rows of `channel?join` and answered as that chat's rows, oldest first. The channel's refusal is the error.
- `participants`: A channel's participants node: each participant's stable id, nick and real JID (absent in a channel that hides JIDs, XEP-0404), with presence where the channel shares it (XEP-0403). A pubsub items get of the participants node; `available` is 1 for a participant a relayed presence (XEP-0403) says is online. A participants event from the channel is told as \<ParticipantsChanged\>.
- `register_nick`: Register a nick with a MIX service for every channel on it (XEP-0407 \<register/\>, where the service advertises urn:xmpp:mix:misc:0#nick-register); a nick taken is refused. The service's refusal (a nick taken: conflict) is the error. ejabberd 26.09 offers no XEP-0407.
- `retract`: Retract one of our messages in a channel (XEP-0407 \<retract/\>). A groupchat message to the channel carrying \<retract id xmlns=urn:xmpp:mix:misc:0/\>. The channel's copy of a retraction, from the participant who wrote the message, turns the row into a retracted one ("Message retracted": the row and its history are kept); one from anyone else changes nothing. An archived \<retracted/\> tombstone does the same. A channel that does not do XEP-0407 relays the retraction as it is (ejabberd 26.09), and the rule above still holds.
- `set_access`: Put a JID on, or take it off, a channel's allowed or banned node. XEP-0406: a pubsub publish (or retract) of an item whose id is the JID; the service's refusal is the error.
- `set_config`: Submit a channel's configuration form (published to its config node). XEP-0406: the form published, type submit, to the config node; the service's refusal is the error.
- `set_nick`: Set our nick in a channel (XEP-0369 \<setnick/\>); "" asks the channel to assign one. Answers the nick the channel took. The channel's answer names the nick it took; our sends then carry it.

Internal, the modules' own plumbing rather than an API: `describe`, `destroy_channel`.

`MixChannel`: A XEP-0369 MIX channel: its information node and, for one the account is in, our place in it. `contact`: The JIDs its information node names as contacts. `description`: Its description, '' when none. `jid`: The channel's bare JID. `name`: Its name, '' when none. `nick`: Our nick in it, '' when none. `nodes`: The nodes we are subscribed to (urn:xmpp:mix:nodes:\*). `participant_id`: Our stable participant id in it (the roster's annotation, the join's answer), '' for a channel we are not in.

`MixParticipant`: One participant of a XEP-0369 MIX channel (an item of its participants node). `available`: Whether a client of theirs is online in the channel (XEP-0403), where the channel shares presence. `id`: The stable participant id (the item's id). `jid`: Their real bare JID, absent in a channel that hides it (XEP-0404). `nick`: Their nick, '' when none.

Events:

    mix <Changed> {acc: jid}
    mix <Invited> {acc: jid, channel: jid, inviter: jid, token: string, text?: string}
    mix <ParticipantsChanged> {acc: jid, channel: jid}
    mix <PresenceChanged> {acc: jid, available: bool, channel: jid, participant: string,
                           jid?: string, nick?: string, resource?: string, show?: string,
                           status?: string}

- `<Changed>`: The account's channels changed (joined, left, one's information or our nick in it, the roster's marks); mix list has the new state.
- `<Invited>`: A contact sent the account an invitation to a channel (XEP-0407 \<invitation/\>). Told for an \<invitation/\> (urn:xmpp:mix:misc:0) in a message from anyone the stranger rule lets through, decrypted or not; the message itself is a row of the inviter's chat. Never for one of our own.
- `<ParticipantsChanged>`: A channel's participants node changed; mix participants has the new list.
- `<PresenceChanged>`: A participant's presence in a channel changed (XEP-0403). Only for a channel the account is in, from a participant's proxy JID (\<id\>#\<channel\>), carrying the presence \<mix/\> of urn:xmpp:mix:presence:0. ejabberd 26.09 relays no presence.

## mood

XEP-0107 User Mood over PEP: ours, account-wide, and our contacts'. Our presence status follows our mood unless an explicit status is set (presence set -follow_mood).

    mood clear {acc: jid}                                       -> string
    mood get {acc: jid, jid: jid}                               -> Mood
    mood list {acc: jid}                                        -> [Mood]
    mood set {acc: jid, expires?: timestamp_us, mood?: MoodValue, specific?: string,
              specific_ns?: string, text?: string}   -> string

    Mood = {expires: timestamp_us, jid: jid, mood: string, received: timestamp_us, specific: string,
            specific_ns: string, text: string}
    MoodValue = "afraid" | "amazed" | "amorous" | "angry" | "annoyed" | "anxious" | "aroused" | "ashamed" | "bored" | "brave" | "calm" | "cautious" | "cold" | "confident" | "confused" | "contemplative" | "contented" | "cranky" | "crazy" | "creative" | "curious" | "dejected" | "depressed" | "disappointed" | "disgusted" | "dismayed" | "distracted" | "embarrassed" | "envious" | "excited" | "flirtatious" | "frustrated" | "grateful" | "grieving" | "grumpy" | "guilty" | "happy" | "hopeful" | "hot" | "humbled" | "humiliated" | "hungry" | "hurt" | "impressed" | "in_awe" | "in_love" | "indignant" | "interested" | "intoxicated" | "invincible" | "jealous" | "lonely" | "lost" | "lucky" | "mean" | "moody" | "nervous" | "neutral" | "offended" | "outraged" | "playful" | "proud" | "relaxed" | "relieved" | "remorseful" | "restless" | "sad" | "sarcastic" | "satisfied" | "serious" | "shocked" | "shy" | "sick" | "sleepy" | "spontaneous" | "stressed" | "strong" | "surprised" | "thankful" | "thirsty" | "tired" | "undefined" | "weak" | "worried"

- `clear`: Take our mood back: publish an empty \<mood/\> (XEP-0107). A status following the mood empties too. Answers "" once the server has it.
- `get`: The last mood a JID published, ours included, kept across restarts; mood "" for none.
- `list`: Every mood kept: ours and our contacts', ordered by JID.
- `set`: Publish our mood to the node http://jabber.org/protocol/mood (seen by whoever sees our presence). A text without a mood goes out as `undefined` with it. Our own presence status follows it unless an explicit one is set. Answers "" once the server has it; a refusal is an error with the server's text. One of mood and text is needed; to take the mood back use `clear`.

`Mood`: The last XEP-0107 mood a JID published, ours included (mood get, list, \<Changed\>); a mood past its expiry is none. `expires`: Since 1.1.0-beta1: when the mood ends by itself (urn:tacky:pep-expiry:0, libtacky's own extension), 0 for no end. A mood past it reads as none. `jid`: The publisher's bare JID. `mood`: A MoodValue, or "" for no mood (none published, or cleared). A value outside the XEP's list arrives as `undefined`. `received`: When this device learnt it; 0 for no mood. `specific`: Since 1.1.0-beta1: a more specific mood, the local name of the namespaced child of the value element (XEP-0107's extension, e.g. `ecstatic`), '' for none. `specific_ns`: Since 1.1.0-beta1: the namespace of `specific`, '' for none. `text`: The mood's free text, '' for none; at most 1024 characters.

`MoodValue`: A XEP-0107 (version 1.2) mood value. `undefined` is the XEP's value for a mood its list does not name, which a text alone goes out as.

Events:

    mood <Changed> {acc: jid, expires?: timestamp_us, jid?: jid, mood?: string,
                    received?: timestamp_us, specific?: string, specific_ns?: string, text?: string}

- `<Changed>`: A JID's mood changed: a contact's, ours from this device or from another of our devices, or one reached its expiry (mood ""). Said once per change (our publish and the server's echo of it are one).

## mtproto

MTProto secret chats (MTProto 2.0 end-to-end, Telegram's own protocol) with a contact who is a gateway's user, relayed by that gateway over urn:tacky:mtproto-e2e:0 (docs/protocol/mtproto-e2e-0.md). The key is agreed and kept on this device only (the account's encrypted store): the gateway and both servers carry the Diffie-Hellman halves and ciphertext, never a key or a text. One device owns a chat, as on Telegram: the one that started it or whose accept won; another device of the account learns of it as `elsewhere` (`mtproto chats`) and may end it, nothing more. A chat is a chat of its own in the chat list (ChatEntry kind `mtproto`) beside the contact's ordinary chat: its jid is \<peer\>@\<gateway\>/e2e-\<chat id\>, a resource of the contact, `peer` the contact. Text, replies, files (photos, videos, voice notes, documents), stickers and GIFs go through `message send`, `send_file` and `stickers send` with that jid; `message retract` deletes a message at the peer (Telegram's DeleteMessages) and retracts it here, its content kept as its history, as everywhere: nothing of a chat is deleted on this device (a timer's end and the peer's deletions retract the rows too; a clearing of the history by either side archives them as `message clear_history` does), `mark_displayed` tells the peer it was read and starts the self-destruct timers, `chat_state` composing is typing; an edit, a reaction, a forward, an album and a location are refused with errorcode {MTPROTO REFUSED \<what\>}, never sent in clear. Incoming files are fetched only when opened (`file download` of the row's `mtproto:` url: the gateway is asked for the ciphertext, the device decrypts it). Its rows (Message.encryption `mtproto`) are never archived, synced, backed up, searched or shown in a notification's text (`Secret message`). The comparison of keys is the user's: `mtproto fingerprint` gives Telegram's picture (a 12x12 grid of key_hash), hex and five emoji, which the peer's Telegram app shows too. With the installation setting `mtproto_enabled` at 0 the feature is not advertised and `start` and `accept` are refused {MTPROTO REFUSED disabled}. Since 1.2.0, experimental, the same chats run directly between two XMPP devices with no gateway (urn:tacky:mtproto-direct:0, docs/protocol/mtproto-direct-0.md: a "Telegram-style secret chat"): `start` on an ordinary contact, the chat jid \<contact\>/mtproto-\<n\> (local, never on the wire), ChatEntry `mtproto_direct`; every stanza an iq between the two devices' full JIDs (nothing archived, carbon-copied, stored offline or pushed), the DH group fixed (Telegram's prime, g 3), messages waiting on the sender while the peer's device is offline; files, stickers and GIFs as the ciphertext on the sender's own upload service, its url beside the seal, fetched by the peer when opened. `verify` records the user's comparison of the key, in both modes. The browser build has no module.

    mtproto accept {acc: jid, chat: jid}                        -> jid
    mtproto chats {acc: jid}                                    -> [MtprotoChatInfo]
    mtproto clear_history {acc: jid, chat: jid}                 -> string
    mtproto decline {acc: jid, chat: jid}                       -> string
    mtproto devices {acc: jid, jid: jid}                        -> [MtprotoDevice]
    mtproto end {acc: jid, chat: jid}                           -> string
    mtproto fingerprint {acc: jid, chat: jid}                   -> MtprotoKey
    mtproto forget {acc: jid, chat: jid}                        -> string
    mtproto pull {acc: jid, chat: jid, event: string}           -> string
    mtproto set_ttl {acc: jid, chat: jid, seconds: int}         -> int
    mtproto start {acc: jid, jid: jid}                          -> jid
    mtproto state {acc: jid, chat: jid}                         -> MtprotoState
    mtproto verify {acc: jid, chat: jid, verified: bool}        -> bool

    MtprotoChatInfo = {chat: jid, direct: bool, mine: bool, owner: string, peer: jid,
                       state: MtprotoChatState}
    MtprotoDevice = {client: string, jid: jid, resource: string, show: string}
    MtprotoKey = {emoji: [string], hex: string, identicon: base64, key_hash: base64}
    MtprotoState = {created: timestamp_s, device: string, direct: bool, emoji: [string],
                    hex: string, key_hash: base64, layer: int, owner: string, peer_layer: int,
                    reason: string, rekeyed_at: timestamp_s, role: string, state: MtprotoChatState,
                    ttl: int, verified: bool}

- `accept`: Accept a pending offer (mtproto \<Request\>, state `offered`): the gateway's DH parameters fetched and checked, the creator's g_a checked, our half sent. Answers the chat's jid once the gateway took it; the chat goes `ready` (mtproto \<State\>). A direct chat's offer (since 1.2.0) is answered to the creator's device, which must be online. Errorcode {MTPROTO NO_REQUEST} when no offer is pending; {MTPROTO BUSY} while an accept of the same offer is in flight (since 1.1.3); {MTPROTO REFUSED disabled}. A refusal of the gateway answers its text: another device of the account accepted first (the chat becomes `elsewhere`), or the offer is gone.
- `chats`: This device's secret chats and, from the gateways' lists, the ones another device of the account owns.
- `clear_history`: Clear the chat's history (Telegram's FlushHistory): the peer's app deletes its copy, and the rows here leave the chat for the message archive as `message clear_history` moves any chat's (message \<Cleared\>), none deleted. Errorcode {MTPROTO NOT_READY} unless the chat is ready.
- `decline`: Decline a pending offer: the chat is discarded on Telegram and its row goes (chatlist \<Remove\>). Errorcode {MTPROTO NO_REQUEST} when no offer is pending.
- `devices`: The contact's online devices whose caps carry the direct mode (urn:tacky:mtproto-direct:0), best first: the choice `start` needs when there are several.
- `end`: End the chat (Telegram's discard without deleting history): the peer is told, the key is forgotten here and the row stays, state `ended`, with its history. A chat another device owns (`elsewhere`) may be ended from any device of the account. Replies `ended`.
- `fingerprint`: The chat's key as Telegram shows it for comparison with the peer's app: the original key's hash (the picture, the hex and the emoji stay those of the first key for the chat's life, whatever re-keying follows). Errorcode {MTPROTO NO_KEY} before the key is agreed.
- `forget`: End the chat asking both sides to delete its history: the peer's app deletes its copy, the rows here leave the chat for the message archive as `message clear_history` moves them (message \<Cleared\>), none deleted (while `preserve_history` is off they are deleted instead, and since 1.1.3 the chat's downloaded files and file keys with them, as on `clear_history`, the peer's flush and a retraction), and the key and counters are forgotten; the chat stays, state `ended`. A pending offer is declined and its row goes.
- `pull`: Re-emit a secret chat's mtproto \<State\>.
- `set_ttl`: Set the chat's self-destruct timer (Telegram's SetMessageTTL): every message sent from now on is deleted by the peer's app and retracted here that many seconds after it was read (Message.ttl, then Message.expires_at while it runs; its content kept as its history); 0 turns it off. A notice row (content `mtproto_ttl`) records it here and at the peer. Telegram's apps offer 0, 5, 10, 30, 60, 3600, 86400 and 604800. Errorcode {MTPROTO NOT_READY} unless the chat is ready.
- `start`: Start a secret chat. With a contact who is a gateway's user (ChatEntry.mtproto_capable): the gateway's DH parameters fetched and checked, our half sent as a request. With an ordinary contact (since 1.2.0, experimental; ChatEntry.mtproto_direct_capable): a direct chat with one of its devices (urn:tacky:mtproto-direct:0), our half sent to that device. Answers the chat's jid once the gateway or the device took the request; the chat is `requested` until the peer accepts it, then `ready` (mtproto \<State\>). Errorcode {MTPROTO REFUSED unsupported} when the contact can have none (no gateway's user, no contact, or no device with the direct mode), {MTPROTO REFUSED disabled} under mtproto_enabled 0; for a direct chat {MTPROTO REFUSED choose_device} when a bare JID has several capable devices online and {MTPROTO REFUSED offline} when none is online. A gateway that does not relay secret chats, refuses the request or sends parameters that fail the checks, or a device that refuses or does not answer, answers its text.
- `state`: Where a secret chat stands. Errorcode {MTPROTO NO_CHAT} for a chat neither this device nor the gateways' lists know.
- `verify`: Mark the chat's key verified (or not): the user compared its picture, hex or emoji (`mtproto fingerprint`) with the peer. Kept with the chat on this device; a new chat is unverified and sending is allowed while it is. Emits mtproto \<State\>. Replies the new value. Errorcode {MTPROTO NO_CHAT} for no chat of this device; {MTPROTO NO_KEY} to verify a chat with no key yet.

Internal, the modules' own plumbing rather than an API: `rekey`.

`MtprotoChatInfo`: One MTProto secret chat of the account (`mtproto chats`). `chat`: The chat's JID. `direct`: Since 1.2.0. A direct chat between two XMPP devices. `mine`: Whether this device holds it. `owner`: The owning device's resource. `peer`: The contact's bare JID. `state`: `elsewhere` for one another device owns.

`MtprotoDevice`: A contact's online device that speaks the direct mode (`mtproto devices`), best first. `client`: The software's name from its caps, empty when unknown. `jid`: The device's full JID, for `mtproto start -jid`. `resource`: Its resource. `show`: Its presence show: chat, available, away, xa or dnd.

`MtprotoKey`: A secret chat's key as Telegram's apps show it for comparison (`mtproto fingerprint`): all from the original key's 36-byte hash, which re-keying never changes. `emoji`: Five emoji from Telegram for Android's emojiSecret table. `hex`: The first 32 bytes as hex: four lines of eight bytes, a space after every four. `identicon`: The 36 bytes the picture is drawn from: a 12x12 grid, 2 bits a cell read LSB first ((byte\[bit/8\] \>\> (bit%8)) & 3), colours by value #ffffff, #d5e6f3, #2d5775, #2f99c9. `key_hash`: The 36-byte hash.

`MtprotoState`: An MTProto secret chat's state (`mtproto state`). mtproto \<State\> carries part of it: chat, state, reason, owner, key_hash, emoji, ttl, layer, verified and direct. `created`: When this device started or took the chat; 0 for one owned elsewhere. `device`: Since 1.2.0. A direct chat's peer device, its full JID; empty for a gateway's chat. `direct`: Since 1.2.0. A direct chat between two XMPP devices (urn:tacky:mtproto-direct:0), not a gateway's. `emoji`: The original key's five emoji (Telegram's emojiSecret table); empty before the key. `hex`: The original key's hash, its first 32 bytes as hex in four lines of eight, two groups of four, as Telegram's apps show it; empty before the key. `key_hash`: The original key's 36-byte hash (SHA-1 then SHA-256 of the key, cut); empty before the key. `layer`: The end-to-end layer written to the peer (the smaller of ours, 144, and the peer's); 0 before the key. `owner`: The resource of the device that owns the chat. `peer_layer`: The layer the peer announced (46 until it says). `reason`: Why it ended (mtproto \<State\>'s reason); empty otherwise. `rekeyed_at`: When a re-key last completed here, 0 for never. `role`: `creator` (we asked) or `recipient`; empty for one owned elsewhere. `state`: Where the chat stands. `ttl`: The self-destruct timer, seconds; 0 for none. `verified`: Since 1.2.0. The user marked the key compared with the peer (`mtproto verify`).

Events:

    mtproto <Error> {acc: jid, chat: jid, text: string}
    mtproto <Nudge> {acc: jid, chat: jid}
    mtproto <Request> {acc: jid, chat: jid, date: timestamp_s, device: string, direct: bool,
                       name: string, peer: jid}
    mtproto <Screenshot> {acc: jid, chat: jid, ids: [string]}
    mtproto <State> {acc: jid, chat: jid, direct: bool, emoji: [string], key_hash: base64,
                     layer: int, owner: string, reason: string, state: MtprotoChatState, ttl: int,
                     verified: bool}
    mtproto <Typing> {acc: jid, chat: jid}

- `<Error>`: Something went wrong in a secret chat: the key exchange failed, a message could not be fetched, or the chat was aborted (a sequence gap not filled, a layer below 73).
- `<Nudge>`: The gateway says a message waits in a secret chat for its owner device (the offline nudge: an ordinary message with a body for other clients, which is not stored as a row here). Show "New message in your secret chat" for the chat, with no preview.
- `<Request>`: The contact's Telegram app asked for a secret chat: a row of kind `mtproto`, state `offered`, is in the chat list until `mtproto accept` or `decline`. Offers are bounded: three per contact and 32 in all, the oldest dropped here. Since 1.2.0 also a contact's device asking for a direct chat (`-direct` 1, `-device` its full JID).
- `<Screenshot>`: The peer's app took a screenshot of the chat (a notice row, content `mtproto_screenshot`, is stored too).
- `<State>`: A secret chat's state changed (also on `start`, `accept`, `set_ttl` and a re-key); pullable with `mtproto pull`. mtproto state carries the same fields.
- `<Typing>`: The peer is typing in the chat (Telegram's setEncryptedTyping, relayed by the gateway; it lasts a few seconds unless repeated).

## omemolink

Since 1.0.0-beta7. The OMEMO verification a device link carries, for one account (omemolink.tcl). account link_device puts this device's OMEMO device id, its identity key's fingerprint and a one-time secret of 32 random bytes in the link (`omemo`, `ofp`, `osec`); the secret is kept in the account's store for a day (at most eight at a time). The device made from the link (add_from_uri) verifies the showing device once our server serves that device id with exactly that key, then publishes on the account's private PEP node urn:tacky:omemo-link:0, as item id its own device id, `<claim xmlns='urn:tacky:omemo-link:0' device='B' fp='FB' for='A' mac='M'/>`, M the base64 of HMAC-SHA-256(secret, "urn:tacky:omemo-link:0" NUL account NUL A NUL B NUL FB). The showing device verifies B when the MAC is one of its secrets' (constant-time; the secret is then spent and the claim retracted) and the key it pinned for B is FB. A wrong MAC, a replayed or expired one and a claim for another device verify nothing; a key that differs from the one vouched for is \<LinkVerifyFailed\>. A verification here is the user's own (it ends blind trust for our other devices and goes to them through pte_seal). What it changes is told as omemo \<LinkVerified\>, \<TrustChanged\> and \<TrustList\>. No methods: `account` and `omemo` are the face hosts call.

## otr

OTR v3 secret chats (the Off-the-Record Messaging Protocol version 3 with the Socialist Millionaires' Protocol, carried as XEP-0364 says). A secret chat is a chat of its own in the chat list (ChatEntry.kind `secret`) beside the contact's ordinary chat, which it never touches: its `jid` is the peer's FULL JID, so it is bound to one device of theirs and to this device of ours. Off the record on the wire: every stanza of it goes `type='chat'` to that full JID with the XEP-0334 \<no-copy/\>, \<no-store/\> and \<no-permanent-store/\> hints, the XEP-0280 \<private/\> and (since 1.2.0) urn:tacky:push-hint:0's \<no-push kind='otr'/\>, never OMEMO-wrapped, so neither the server's archive nor a carbon to our other devices keeps it and no push tells of it; no receipt, marker, chat state or XEP-0490 read point is sent for it. Off the record here: its rows (Message.encryption `otr`) live in this device's encrypted store only, never in a backup, the chat sync, the archive catch-up, the search index or a notification's text (`notify <Notify>` says `Secret message`), and `otr forget` ends the session and deletes the chat with its history. Text goes through `message send`, `edit` and `retract` with the secret chat's jid (a correction's or retraction's target rides inside OTR, a TLV of libtacky's own, never beside the body); what OTR cannot carry (files, albums, locations, reactions, stickers, forwards in or out) is refused with errorcode {OTR REFUSED secret}, never sent in clear. The protocol is Tcl (tacky/otr), every key and secret is tacky-crypto's behind handles. Only version 3 is spoken. Trust is per fingerprint (OtrTrust): `untrusted`, `smp` (an SMP run succeeded) or `manual` (the user compared fingerprints), smp ranking over manual. With the installation setting `otr_enabled` at 0 the module offers nothing and an OTR message is the foreign-encryption notice as before: turning it to 0 ends every live secret chat session (TLV 1 to an encrypted peer, otr \<State\> `finished` by us), and while it is 0 a send (its row failed, fail_reason `otr`), correction, retraction, SMP and `otr accept` are refused with errorcode {OTR REFUSED disabled}; at 1 (unset is 1) a contact's OTR query or key exchange opens a pending secret chat the user accepts (`otr accept`) or declines (`otr decline`), never started on its own; a stranger's (no roster subscription and no chat history) and a room occupant's are dropped. Since 1.2.0 the account announces urn:tacky:otr:0 (docs/protocol/otr-0.md) in its disco#info and caps while otr_enabled is on, and ChatEntry.otr_capable and otr_tagged say whether a contact announced OTR (caps) or showed it (a v3 whitespace tag).

    otr accept {acc: jid, jid: jid}                             -> string
    otr decline {acc: jid, jid: jid}                            -> string
    otr end {acc: jid, jid: jid}                                -> string
    otr fingerprint {acc: jid, jid?: jid}                       -> string
    otr forget {acc: jid, jid: jid}                             -> string
    otr pull {acc: jid, event: string, jid: jid}                -> string
    otr resources {acc: jid, jid: jid}                          -> [string]
    otr smp_abort {acc: jid, jid: jid}                          -> string
    otr smp_respond {acc: jid, jid: jid, secret: string}        -> string
    otr smp_start {acc: jid, jid: jid, secret: string, question?: string} -> string
    otr start {acc: jid, jid: jid}                              -> string
    otr state {acc: jid, jid: jid}                              -> OtrStateReply
    otr verify {acc: jid, fingerprint: string, jid: jid, value: bool} -> OtrTrust

    OtrStateReply = {by: string, emoji: string, fingerprint: string, fingerprint_changed: bool,
                     smp: OtrSmpState, smp_question: string, ssid: string, ssid_bold: string,
                     state: OtrState, trust: OtrTrust}
    OtrSmpState = "none" | "asked" | "running"
    OtrSmpPhase = "asked" | "progress" | "succeeded" | "failed" | "aborted"

The module was a stub at 1.0.0 and was rewritten for 1.1.0-beta1: its smp_answer method, the \<Ended\>, \<SmpRequest\> and \<SmpResult\> events and the OtrSmpResult type of the stub are gone, verify takes a fingerprint since, and the `since` of what the stub had reads 1.1.0-beta1. A binding generated from the 1.0.0 schema breaks here and nowhere else.

- `accept`: Accept a pending secret chat (otr \<Request\>): the key exchange the peer offered is answered. Errorcode {OTR NO_REQUEST} when no request from that jid is pending.
- `decline`: Decline a pending secret chat: nothing goes to the peer, and the offer it held is dropped. A first request goes with its entry (a \<Remove\> for its chat-list row); a request on a secret chat the user once started or accepted leaves that chat as it was (otr \<State\>), with its history. Errorcode {OTR NO_REQUEST} when no request from that jid is pending.
- `end`: End the secret chat: OTR's disconnect (TLV 1) to the peer when encrypted; the session's keys are forgotten and the entry stays, state `finished`, with its history, until `otr start` again or `otr forget`. Replies `finished`.
- `fingerprint`: An OTR fingerprint, 40 upper-case hex digits in five groups of eight as every OTR client shows them: our own for the account (made on first use: a DSA-1024 key per account and device, kept in the account's encrypted store), or with -jid the peer's as last seen in that secret chat (empty while none).
- `forget`: End and forget: `otr end`, then the secret chat's entry goes and its history is cleared as `message clear_history` clears it: archived while `preserve_history` is on (the default since 1.1.3), deleted while it is off (message \<Cleared\>, chatlist \<Remove\>). The fingerprint's trust is kept: it is the peer's, not the chat's.
- `pull`: Re-emit a secret chat's otr \<State\>.
- `resources`: The full JIDs of a contact online now, most available first, for a "start a secret chat with..." picker.
- `smp_abort`: Abort an SMP verification under way (TLV 6 to the peer); otr \<Smp\> says `aborted`.
- `smp_respond`: Answer the peer's SMP verification (otr \<Smp\> phase `asked`) with the secret. Errorcode {OTR NO_SMP} when no question is waiting.
- `smp_start`: Start an SMP verification (the Socialist Millionaires' Protocol) with a shared secret and an optional question; otr \<Smp\> reports `progress`, then `succeeded` (the fingerprint's trust becomes `smp`), `failed` or `aborted`. One run under way already is aborted first. Errorcode {OTR NOT_ENCRYPTED} unless the session is encrypted.
- `start`: Start a secret chat: its chat-list entry (kind `secret`, state `awaiting`) and the ?OTRv3? query to the device. Replies with the secret chat's jid, the full JID. Since 1.2.9 the key exchange `start` or `accept` began is given 60 seconds: unanswered (secret chats off on that device, a request nobody accepted) the session goes and otr \<Error\> says `no answer from the device`, then \<State\> `plaintext`; a bounce of the query from the server (the device gone) ends it at once with `the device could not be reached`. An answer that comes later is a request (otr \<Request\>). Until a message is said, the entry's last_activity is when it was started, accepted or asked for (0 before 1.2.9). Refused (errorcode {OTR REFUSED \<why\>}): `disabled` (setting otr_enabled 0), `muc` (a room, an occupant, a channel), `stranger` (no roster subscription and no chat history), `self` (our own account), `offline` (a bare JID with no online resource). On an entry that exists (finished, plaintext or pending) it starts again.
- `state`: A secret chat's session state, the peer's fingerprint and its trust.
- `verify`: Mark the peer's fingerprint the user compared verified by that comparison (1: trust `manual` over `untrusted`, while `smp`, the stronger, stays `smp`) or back to `untrusted` from either (0). The fingerprint compared is named and must be the current one, so a key exchange between reading it and confirming never marks another key. Replies with the trust now; otr \<State\> follows. Errorcode {OTR NO_FINGERPRINT} before any key exchange completed; {OTR FINGERPRINT_MISMATCH} when `fingerprint` is not the peer's current one (nothing is marked).

`OtrStateReply`: A secret chat's state (`otr state`; otr \<State\> carries the same fields). `by`: On `finished`: `peer` or `us`; empty otherwise. `emoji`: The peer's fingerprint as the seven SAS emoji the calls use, space-separated; empty while none is known. `fingerprint`: The peer's fingerprint, 40 hex in five groups of eight; empty while none is known. `fingerprint_changed`: Since 1.1.0-rc1. True when a key exchange in this chat brought another fingerprint than the one it had, or (since 1.1.5, after a restart or at another resource) one not trusted while another of the JID is SMP- or manually trusted: the chat holds every send (Message.fail_reason `otr_fingerprint_changed`), correction and retraction until the user has seen the new one, by `otr verify` with it (either value) or an SMP success. Show it, e.g. "Romeo's key changed". `smp`: Since 1.2.0. Where an SMP verification stands while encrypted: `none`, `asked` (the peer asked: `otr smp_respond` is wanted, its question in `smp_question`) or `running` (ours, or our answer, under way); `none` otherwise. What \<Smp\> told, for a host that missed it. `smp_question`: Since 1.2.0. On smp `asked`: the peer's question, empty for none; empty otherwise. `ssid`: The session id, 16 hex, while encrypted; empty otherwise. `ssid_bold`: Which half of the ssid an OTR client shows bold, `first` or `second`; empty with no ssid. `state`: Where the session stands. `trust`: The trust of the peer's fingerprint: `untrusted` while none is known.

`OtrSmpState`: Since 1.2.0. Where SMP stands in a secret chat, as `otr state` and otr \<State\> give it: `none` (nothing under way), `asked` (the peer started one and waits for `otr smp_respond`) or `running` (one we started, or answered, waits for the peer's next step).

`OtrSmpPhase`: Where an SMP verification of a secret chat stands (otr \<Smp\>): `asked` (the peer started one: `otr smp_respond` is wanted), `progress` (a step went out or came in), `succeeded` (both knew the secret; the fingerprint's trust becomes `smp`), `failed` (the secrets differed) or `aborted` (either side gave up, or a step was out of order or did not verify).

Events:

    otr <Error> {acc: jid, jid: jid, text: string}
    otr <Request> {acc: jid, jid: jid, name: string}
    otr <Smp> {acc: jid, jid: jid, phase: OtrSmpPhase, question: string}
    otr <State> {acc: jid, by: string, emoji: string, fingerprint: string,
                 fingerprint_changed: bool, jid: jid, smp: OtrSmpState, smp_question: string,
                 ssid: string, ssid_bold: string, state: OtrState, trust: OtrTrust}

- `<Error>`: An OTR error in a secret chat: the peer's error message, a message that could not be read (the peer is told), or a refusal of the protocol; since 1.2.9 also libtacky's own `no answer from the device` (a key exchange unanswered for 60 seconds) and `the device could not be reached` (the server bounced it), each followed by \<State\> `plaintext`.
- `<Request>`: A contact's device asked for a secret chat (an OTR query, a whitespace tag or a key exchange, whole or in fragments): a pending entry (kind `secret`, otr_state `pending`) is in the chat list and nothing is answered until `otr accept`; `otr decline` drops it. A secret chat with no session (ended by either side, or after a restart) asked again is a request too, never answered on its own; one that is offered nothing stays as it was. Requests are bounded: at most three per contact and 32 in all are pending, the oldest dropped for a new one, and one left unanswered for ten minutes is dropped as `decline` drops it.
- `<Smp>`: An SMP verification moved.
- `<State>`: A secret chat's session state or its fingerprint's trust changed (also on `otr start`, `accept`, `end` and `verify`), a key exchange brought another fingerprint (`fingerprint_changed`), or an SMP verification moved (since 1.2.0, beside \<Smp\>: `smp`, `smp_question`); pullable with `otr pull`.

## ox

The account's OpenPGP key (XEP-0373 OpenPGP for XMPP, sections 4 and 5): made on this device at first need (tacky::crypto::openpgp: Ed25519 with a Cv25519 subkey, as Delta Chat makes them), its public half in PEP for anyone to read (urn:xmpp:openpgp:0:public-keys and the per-fingerprint node, access model open), the secret half in the account's store, carried to the user's verified devices on the sealed synced list urn:tacky:openpgp-secret:0 and backed up under a 24-character code on the XEP-0373 secret-key node. One key per account: a device never makes a second while PEP lists one it has no secret for. The Delta Chat gateway (chatmail, docs/protocol/mail-0.md) reads the public key from PEP for every mail's Autocrypt header. Without OpenPGP in the build (WITH_OPENPGP) the module is inert.

    ox backup {acc: jid}                                        -> OxBackup
    ox ensure {acc: jid}                                        -> string
    ox restore {acc: jid, code: string}                         -> string
    ox status {acc: jid}                                        -> OxStatus

    OxBackup = {code: string, fpr: string}
    OxStatus = {backup: bool, built: bool, fpr: string, state: OxKeyState}

- `backup`: A new backup code (24 characters in six groups of four, XEP-0373 5.4) and the secret key under it on the whitelist node urn:xmpp:openpgp:0:secret-key. The code is answered once and kept nowhere: the host shows it to the user. Errorcode {OX NO_KEY} when this device has no key.
- `ensure`: The key made and published when the account has none: answers its fingerprint once PEP holds it. Refused when PEP lists a key this device has no secret for (restore it with the backup code or verify a device that has it), when the publish fails, or without OpenPGP in the build.
- `restore`: The backup node read and opened with the code, the key checked against the fingerprint PEP lists and taken: answers the fingerprint. Refused when there is no backup, the code does not open it, or it is not the key PEP lists.
- `status`: The account's key as this device sees it.

`OxBackup`: A key backup (`ox backup`). `code`: The backup code, shown once. `fpr`: The key's fingerprint.

`OxStatus`: The account's OpenPGP key (`ox status`). `backup`: A backup was made from this device. `built`: OpenPGP is in this build. `fpr`: The fingerprint, "" for none. `state`: none: no key anywhere; ready: here and published; unpublished: here, PEP not yet in step; elsewhere: PEP lists a key this device has no secret for.

Events:

    ox <State> {acc: jid, fpr: string, state: OxKeyState}

- `<State>`: The account's key changed here: made, published, restored, taken from a verified device, or PEP seen to list another device's key.

### The OpenPGP key

`ox` keeps the account's one OpenPGP key (XEP-0373). It is made on first
need, its public half is in the account's PEP for anyone to read, and the
secret half stays on the user's devices:

- `ox status` says whether the key is here, published, or only on another
  device.
- `ox ensure` makes and publishes it when the account has none. It never
  makes a second key: if another device has one, verify that device or use
  the backup code.
- `ox backup` answers a 24-character code and stores the key on the server
  encrypted with it. Show the code once; the library keeps no copy.
- `ox restore -code` brings the key to a new device.

## payment

XEP-0518 Payment Required (Experimental, urn:xmpp:payment:0), as the payer, since 1.2.0 (reserved at 0.9.9-alpha6): a service that charges for something -- a room's entry fee, a bot's per-message charge, a server's anti-spam deposit or registration cost -- refuses a message, presence or IQ of ours with an invoice; it is held under its session and told as \<InvoiceRequired\> (a refused message's row fails with fail_reason `payment-required`); the user pays out of band through one of its options (Tacky never opens or parses a payment URI), and `pay` retries the refused stanza carrying the proof. Nothing is paid or retried unasked. We advertise urn:xmpp:payment:0. Since 1.3.0 the held invoices are kept in the account's store (at most 64; lapsed ones dropped), so a restart lists them and `pay` takes them; a refused IQ's caller waits for the paid retry's answer; and a XEP-0158 CAPTCHA form with the payment field is an invoice of kind captcha that `pay` answers.

    payment dismiss {acc: jid, session: string}                 -> string
    payment get_invoice {acc: jid, jid: jid, service: string, target?: jid} -> Invoice
    payment invoices {acc: jid}                                 -> [Invoice]
    payment pay {acc: jid, session: string, proof?: string, proof_type?: string} -> string

    Invoice = {expires: timestamp_s, from: jid, kind: string, options: [PaymentOption],
               purpose: string, session: string, target: jid, challenge?: string,
               description?: string, ...}
    PaymentOption = {label: string, proof: string, qr: string, uri: string, ...}

- `dismiss`: Drop a held invoice unpaid (or a paid one still waiting); the stanza it refused is not retried.
- `get_invoice`: Ask an entity for an invoice before anything is refused (\<get-invoice service target/\>, an IQ get to an entity advertising urn:xmpp:payment:0#invoice-request); the answer is held as the others are, and `pay` on it puts the payment on the next stanza sent to the target. Since 1.2.1 the entity's disco#info is asked first, and one that does not advertise the feature is an error ('the entity takes no invoice requests') with nothing sent; an entity that refuses the request answers an error, passed on with its text.
- `invoices`: The invoices held for the account, unpaid and not expired: each refused stanza waiting for `pay` or `dismiss`, each `get_invoice` answer and, since 1.3.0, each CAPTCHA challenge offering a payment. Since 1.3.0 kept in the account's store (at most 64, the oldest going first; a lapsed one dropped): a restart lists them again, and a refused message's invoice goes once its row is no longer failed payment-required (sent again by hand, deleted). A CAPTCHA's lives with its challenge, on its stream alone.
- `pay`: Retry the stanza the invoice refused, carrying \<payment session\>\<proof type\>...\</proof\>\</payment\>, once the user has paid through one of its options: a message row of ours goes again under its id (back to pending, as `message resend`), a room join is made again, since 1.3.0 an IQ is asked again under its id and its answer (result or error) goes to the request's caller, which waited since the refusal (after a restart, with nobody waiting, a result is \<Receipt\>), and a CAPTCHA (kind captcha) is answered with the session in the form's payment field and the \<payment/\> beside the form (an error when the challenge is gone); anything else is written again as it went; for an invoice `get_invoice` answered, the next stanza to its target carries the payment. A `dismiss`, or an invoice lapsing, answers a waiting IQ caller with the refusal. A retry answered payment-pending is \<PaymentPending\> and goes again by itself after its retry-after; one refused again is \<InvoiceRequired\> again with the reason; a \<Receipt\> ends it. An unknown session, or one past its expiry, is an error.

`Invoice`: A XEP-0518 invoice held for the account (payment invoices, get_invoice). Since 1.2.0 (reserved at 0.9.9-alpha6). `challenge`: Since 1.3.0, for kind captcha: the XEP-0158 challenge's id (captcha \<Challenge\> -id) whose form offers the payment; '' otherwise. `description`: The invoice's longer description, '' when none. `expires`: When it lapses, 0 when it names no expiry. `from`: The entity that issued it. `kind`: The refused stanza's kind (message, presence or iq), since 1.3.0 captcha for a CAPTCHA form's payment field (XEP-0518 section 7), '' for a get_invoice answer. `options`: The ways to pay, in the invoice's order. `purpose`: What it is for, as the service words it; '' when none. `session`: The service's session id, what pay and dismiss take. `target`: The JID the refused stanza went to, or get_invoice's target.

`PaymentOption`: One way to pay a XEP-0518 invoice (its \<option/\>). Since 1.2.0 (reserved at 0.9.9-alpha6). `label`: Its display name, '' when none. `proof`: The proof type the service expects back, what pay's proof_type takes; '' when none. `qr`: A QR payload to show in place of the URI, '' when the URI is it. `uri`: The payment URI (the option's text), opened by the host.

Events:

    payment <InvoiceRequired> {acc: jid, kind: string, options: [PaymentOption], session: string,
                               target: jid, challenge?: string, expires?: timestamp_s,
                               purpose?: string, reason?: string, retry_after?: int}
    payment <PaymentPending> {acc: jid, session: string, retry_after?: int}
    payment <Receipt> {acc: jid, session: string, reference?: string, settled?: timestamp_s}

- `<InvoiceRequired>`: A service refused one of the account's stanzas with \<payment-required/\> and an invoice (or refused a paid retry again, with the reason); it is held under the session for `pay` or `dismiss`. Show its options: each URI as a link or a QR code (its qr when it has one) and as text.
- `<PaymentPending>`: A paid stanza was answered payment-pending (an error of type wait): the payment is still settling, and the stanza goes again by itself after retry_after seconds (5 at least).
- `<Receipt>`: The service that issued a paid invoice sent its \<receipt/\>: the payment settled and the invoice is no longer held. Since 1.3.0 also a paid IQ retry or CAPTCHA answer the service took (a result) with no caller waiting for it: reference '' and settled 0.

## polls

Polls in a chat, since 1.2.0 the Fluux protocol (urn:fluux:poll:0, ProcessOne's, docs/protocol/poll-fluux-0.md), which replaced libtacky's urn:tacky:poll:0 of 1.1.5 (reserved at 0.9.9-alpha6). A poll is a message with content type `poll` (MessageContent.poll) and a fallback body listing its options with their emojis; a vote is the voter's XEP-0444 reactions on it, tallied per voter (a room's by occupant id, refused without one); its creator closes it with a \<poll-closed/\> message carrying the tally, which is a row of its own and closes the poll once checked against it; the creator's client answers \<poll-results/\> queries. Rooms are the protocol's scope; a 1:1 chat carries the same elements (an extension: Fluux Messenger shows polls in rooms only). Each change is announced as \<Updated\> and the row's `message <Edited>`. The disco feature urn:fluux:poll:0 is advertised.

    polls close {acc: jid, id: string, jid: jid}                -> string
    polls results {acc: jid, id: string, jid: jid}              -> Poll
    polls send {acc: jid, jid: jid, options: [string], question: string, allow_multiple?: bool,
                deadline?: timestamp_us, description?: string, emojis?: [string],
                hide_results?: bool, silent?: bool}   -> timestamp_us
    polls vote {acc: jid, choices: [int], id: string, jid: jid} -> string

- `close`: Close a poll of ours (since 1.2.0 the Fluux protocol): a \<poll-closed/\> message naming it, with the tally as it stands and a fallback body; it takes no more votes.
- `results`: Ask the poll's creator for its tally (a \<poll-results/\> IQ to the creator's real JID, which the room must show); the answer counts while no reaction comes after it, and closes the poll when the creator says it is closed. Answers the Poll as it then stands; for a poll of ours, at once. Refused in a 1:1 chat.
- `send`: Send a poll (since 1.2.0 the Fluux protocol): 2 to 20 options of at most 100 characters, a question of at most 300, a description of at most 1024; each option has its emoji, 1️⃣ to 9️⃣ by default (so at most 9 options without -emojis). Answers the stored row's timestamp; the poll's id (Poll.id) is in its content once known (in a room, after its reflection).
- `vote`: Vote in a poll, replacing our earlier vote (since 1.2.0 the Fluux protocol): our XEP-0444 reactions on it become the chosen options' emojis beside our other reactions, which stay. Refused for a closed poll, one past its deadline, choices out of range or more than one where the poll takes one.

Events:

    polls <Updated> {acc: jid, id?: string, jid?: jid, poll?: Poll, timestamp?: timestamp_us}

- `<Updated>`: A poll changed (since 1.2.0 the Fluux protocol): a reaction that changes its tally, its close, the creator's answer, or a \<poll-closed/\> message's check.

## pte_seal

Since v1.0.0-alpha5, as urn:libtacky:sealed:1 (urn:tacky:sealed:1 since v1.0.0-alpha7; this module of its own since 1.0.0-beta9, the seal chatsync's before). Our own XEP-0477 (PTE) mechanism, urn:tacky:sealed:1, for one account (pte_seal.tcl): the seal every private node of the account is encrypted under, and the account's synced lists. An item is a content key sealed to each own device's seal key (published, signed by the device's OMEMO identity, on urn:tacky:drafts-keys:0) and the whole signed by the publishing device's OMEMO identity, bound to the node, the item id and its stamp; it is read only when published by this account, signed by a device of ours OMEMO would encrypt to, and opened with this device's key, so the server can neither read an item nor plant one. A device of ours that publishes its key later (or becomes one OMEMO encrypts to) has every item already on the account's nodes sealed again to it, with the stamp it had, by a device of ours that can read it. A device without an OMEMO identity seals nothing. The synced lists are one item, `current`, the whole list each time, stamped with the list's own time: read when the session is ready and on every PEP event, a newer one replacing the list here whole (merged per device for the trust decisions) without being published back, an older or equal one ignored, and the list here published when the node holds nothing, something older or nothing readable. The lists: the chat list's pinned chats (urn:tacky:chatpins:0, `chatlist pin`; closed chats are not synced, pins made before the sync go up when the node is empty and give way to a list already there); the installation's custom tags (urn:tacky:tags:0, `tags`), on every account's node; the per-chat OMEMO choice (urn:tacky:omemo-chats:0, `<chats xmlns='urn:tacky:omemo-chats:0'><chat jid='J' enabled='0|1' mode='auto|modern|legacy'/>...</chats>`, `enabled` absent when the user never switched the chat; omemo set_enabled and set_mode, told as \<Enabled\>, \<ChatState\> and a room's \<RoomStatus\>); and the user's OMEMO trust decisions (urn:tacky:omemo-trust:0, `<decisions xmlns='urn:tacky:omemo-trust:0'><device jid='J' id='D' fp='F' state='S' ts='T'/>...</decisions>`, each bound to the fingerprint of the key it was about: `trusted` after checking it, `untrusted`, `undecided`, or a new key `accepted`; one applies here only to the same key, once this device has itself pinned it or, for `accepted`, seen it claimed; a synced `trusted` counts as verified here; blind trust is never synced as trust, though since 1.2.5 a verified key moved to blind trust goes as `undecided` with `blind='1'`, which leaves a device trusted elsewhere trusted but no longer verified; told as \<TrustChanged\> and \<TrustList\>). The lists are read only when signed by this device or one of ours the user verified (one blind trust alone would encrypt to may be the server's; the pinned chats and tags since 1.1.0-beta1, the two OMEMO lists from the start), so the server cannot switch encryption off, replay an old choice or decide a key. Before 1.0.0-beta9 each list had a module of its own (chatpinsync, tagsync, autofetchsync, omemochatsync, omemotrustsync) and the seal was chatsync's; the nodes and their items are unchanged. The auto-download hosts list (urn:tacky:autofetch:0, the `autofetch` module) is gone since 1.1.5: its node is neither read nor written, an item left there is ignored. No methods: `chatlist`, `tags` and `omemo` are the faces hosts call.

## pubsub

XEP-0060 Publish-Subscribe, the generic client: subscriptions, nodes, items and affiliations on any pubsub service or PEP service (since 1.2.0). libtacky's own PEP data (avatars, bookmarks, OMEMO, stickers, ...) is its modules' business; this module is for what a host follows or keeps itself, a community's feed on pubsub.\<domain\> say, whose notifications come as \<Notification\>.

    pubsub affiliations {acc: jid, node: string, jid?: jid}     -> [PubsubAffiliation]
    pubsub configuration {acc: jid, node: string, jid?: jid}    -> DataForm
    pubsub create {acc: jid, config?: {string: string}, jid?: jid, node?: string} -> string
    pubsub delete {acc: jid, node: string, jid?: jid}           -> string
    pubsub items {acc: jid, node: string, after?: string, before?: string, ids?: [string],
                  jid?: jid, max?: int}   -> PubsubItems
    pubsub publish {acc: jid, node: string, payload: string, id?: string, jid?: jid,
                    options?: {string: string}}   -> string
    pubsub purge {acc: jid, node: string, jid?: jid}            -> string
    pubsub retract {acc: jid, id: string, node: string, jid?: jid, notify?: bool} -> string
    pubsub set_affiliations {acc: jid, affiliations: {string: string}, node: string, jid?: jid} -> string
    pubsub set_configuration {acc: jid, node: string, values: {string: string}, jid?: jid} -> string
    pubsub subscribe {acc: jid, node: string, jid?: jid}        -> PubsubSubscription
    pubsub subscriptions {acc: jid, jid?: jid, node?: string}   -> [PubsubSubscription]
    pubsub unsubscribe {acc: jid, node: string, jid?: jid, subid?: string} -> string

    PubsubAffiliation = {affiliation: string, jid: jid, ...}
    PubsubItems = {count: string, first: string, items: [PubsubItem], last: string, ...}
    PubsubItem = {id: string, payload: string, publisher: string, ...}
    PubsubSubscription = {jid: jid, node: string, state: string, subid: string, ...}

- `affiliations`: A node's affiliations (XEP-0060 §8.9), for its owner.
- `configuration`: A node's configuration form (XEP-0060 §8.2), for its owner.
- `create`: Create a node (XEP-0060 §8.1), with a configuration when given (§8.1.3, the pubsub#node_config form, each field's value one string). Without -node the service makes an instant node and names it. Answers the node's name.
- `delete`: Delete a node the account owns (XEP-0060 §8.4); its subscribers are told. Forgets the account's own subscription to it.
- `items`: Read a node's items (XEP-0060 §6.5): the newest -max with -max alone (max_items), a page with -before or -after (XEP-0059 RSM, where the service pages), or the items named by -ids.
- `publish`: Publish an item (XEP-0060 §7.1), with publish-options when given (§7.1.5). On the account's own PEP service a node whose configuration differs is configured to the options and the item published again, as libtacky's own PEP data is. Answers the item's id, the service's when it chose one.
- `purge`: Remove every item of a node the account owns (XEP-0060 §8.5).
- `retract`: Retract an item (XEP-0060 §7.2), telling the subscribers unless -notify is false.
- `set_affiliations`: Change affiliations of a node the account owns (XEP-0060 §8.9.2): owner, publisher, publish-only, member, none or outcast per JID.
- `set_configuration`: Change a node's configuration (XEP-0060 §8.2.4): its form is read, the values filled in and the form sent back; a field the form lacks is sent as given.
- `subscribe`: Subscribe the account's bare JID to a node (XEP-0060 §6.1). The subscription is kept by the service and remembered here, so the node's notifications reach the host as \<Notification\> (or the module whose kind of node it is). Answers the subscription as the service states it: subscribed, pending (the owner must approve) or unconfigured.
- `subscriptions`: The account's subscriptions on a service (XEP-0060 §5.6), or to one node of it. What the service lists replaces what is remembered here for that service.
- `unsubscribe`: Cancel the account's subscription to a node (XEP-0060 §6.2). A service answering that there is none (not-subscribed, item-not-found) counts as done.

`PubsubAffiliation`: A JID's affiliation with a node (XEP-0060 §4.1). `affiliation`: owner, publisher, publish-only, member, none or outcast. `jid`: Whose.

`PubsubItems`: A page of a node's items (XEP-0060 §6.5, XEP-0059). `count`: The RSM \<count/\>, '' when not given. `first`: The RSM \<first/\>, '' when the service did not page. `items`: The items, in the service's order. `last`: The RSM \<last/\>, '' when the service did not page.

`PubsubItem`: A pubsub item (XEP-0060). `id`: The item id. `payload`: The payload as XML text, '' when none came. `publisher`: The publisher's JID as the service stamps it (§7.1.2.2), '' when it names none.

`PubsubSubscription`: A subscription of the account's (XEP-0060 §6.1, §5.6). `jid`: The service. `node`: The node. `state`: subscribed, pending, unconfigured or none. `subid`: The subscription id, '' when the service gave none.

Events:

    pubsub <Notification> {acc: jid, items: [PubsubItem], jid: jid, kind: string, node: string,
                           retracted: [string]}

- `<Notification>`: A notification (XEP-0060 §7.1.2, §8.2.3, §8.4, §8.5) for a node the account subscribed to through `pubsub subscribe` (or found listed by `subscriptions`) and that no module of libtacky reads itself. Notifications from any other sender, or for a node never subscribed, are not passed on.

## schedule

Scheduled messages (urn:tacky:schedule:0, docs/protocol/schedule-0.md): a message written now and sent later by a scheduler, the chat's own domain when its disco#info lists the feature (a gateway to a network with scheduling of its own, which holds the message there) or else the account's server. message send, send_file, send_album and stickers send take `at` to schedule; this module lists, changes, cancels and sends them early. Every device of the account sees the same list: a device lists every scheduler it knows on each \<Ready\>, and again for a chat on each \<changed/\> headline its scheduler sends (taken only from that chat's scheduler). At the release the scheduler sends the message as the user (the server from the user's bare JID, into the archive and every resource's carbons); the copy is matched to the row by its origin-id before anything is decrypted, and the row, with the plaintext this device holds, moves into the history (message \<New\>). A row the scheduler no longer lists whose time is past waits, hidden, up to 30 days for that copy. Rooms: only while we are a MUC/Sub subscriber (the server's release comes from our bare JID).

    schedule cancel {acc: jid, chat: jid, timestamp: timestamp_us} -> string
    schedule edit {acc: jid, chat: jid, timestamp: timestamp_us, at?: timestamp_us, body?: string} -> string
    schedule list {acc: jid, chat?: jid}                        -> [Message]
    schedule send_now {acc: jid, chat: jid, timestamp: timestamp_us} -> string
    schedule supported {acc: jid, chat: jid}                    -> ScheduleSupport

    ScheduleSupport = {max_at: timestamp_us, reason: string, supported: bool}

- `cancel`: Cancel a scheduled message: the scheduler deletes it (one it no longer has counts as deleted) and it goes from the list; it is never sent. The scheduler's refusal is the error.
- `edit`: Change a scheduled message's text, its time, or both. A new text is for a message with no file, location or sticker (else the error): encrypted afresh as a send is, its mentions dropped, its reply kept. The scheduler's refusal is the error ({SCHEDULE TOO_FAR} past its horizon). A failed one goes back to scheduled; one never taken by the scheduler is submitted again.
- `list`: The scheduled messages kept here, by their time: Messages with `scheduled_at`, `schedule_id` and `server_status` (`uploading`, `pending`, `scheduled` or `failed` with `error`), `is_outgoing` 1. Without `chat`, every chat's. Answers what is stored; the module lists from the schedulers on every \<Ready\> and on each \<changed/\> headline, and says \<Changed\> when a chat's list changed.
- `send_now`: Send a scheduled message now: the scheduler releases it (a failed one is the retry; one never taken is submitted to go at once). It leaves the list and reaches the history when its copy comes back, as at its time.
- `supported`: Whether messages to the chat can be scheduled, asking the chat's domain and the account's server (XEP-0030) what this session has not asked yet. `reason` when not: `secret` (an OTR or MTProto secret chat), `pm` (a room's private message), `not_subscribed` (a room we are not a MUC/Sub subscriber of: offer it greyed, saying so), `unsupported` (no scheduler), `offline` (signed out, and the chat's scheduler not known yet: ask again once online). `max_at` is the latest time the scheduler takes (now plus its max-horizon); a time picker stops there.

`ScheduleSupport`: Whether a chat's messages can be scheduled (schedule supported). `max_at`: The latest time the scheduler takes, microseconds since the epoch; 0 when not supported. `reason`: "" when supported; else `secret`, `pm`, `not_subscribed`, `unsupported`, `offline`, or since 1.2.12 `matrix` (an encrypted Matrix chat: its Megolm events are made at the send). `supported`: Whether `at` may be given for the chat.

Events:

    schedule <Changed> {acc: jid, chat: jid, count: int}

- `<Changed>`: A chat's scheduled messages changed (one added, changed, failed, cancelled, sent; here or on another device, or by the scheduler): read schedule list for it again.

## search

XEP-0055 directory search, and the services the domain's disco walk found.

    search form {acc: jid, service: jid}                        -> DataForm
    search listing {acc: jid, service: jid, code?: string, name?: string, phone?: string} -> dict
    search services {acc: jid, refresh?: bool}                  -> [Service]
    search submit {acc: jid, service: jid, values: dict, form?: dict} -> SearchSubmitReply
    search unlist {acc: jid, service: jid}                      -> dict

    Service = {features?: [string], identities?: [dict], ...}
    SearchSubmitReply = {reported?: [[string]], rows?: [SearchRow], ...}
    SearchRow = {fields?: {string: string}, values?: {string: [string]}, ...}

- `form`: A directory service's search form.
- `listing`: List the account in a people directory (a service whose disco#info has the feature urn:tacky:directory:0): what others may find it by. A field left out or empty is not listed, and the listing replaces the last. A personal code another account holds is refused (conflict), and so is a change to a field the directory's registry set; the error is the service's text.
- `services`: The services the domain's disco walk found.
- `submit`: Submit a search form and answer the result rows. A form marked legacy goes as the legacy \<first/\> \<last/\> \<nick/\> \<email/\> elements, not a data form.
- `unlist`: Remove the account's listing from a people directory (urn:tacky:directory:0). Nothing listed is no error; an entry the directory's registry made is refused.

Internal, the modules' own plumbing rather than an API: `gateway_prompt`, `gateway_register`, `gateway_registration`, `gateway_translate`, `gateway_unregister`, `resolve`.

`Service`: A service the domain's disco walk found.

`SearchSubmitReply`: A reply or event object; fields not listed arrive as strings.

`SearchRow`: One directory search result. `fields`: Each field's value; a multi-valued field's values one per line. `values`: Each field's values as a list, every one of them.

Events:

    search <Services> {acc: jid, services?: [Service]}

- `<Services>`: The domain's services were found.

## signal

Signal chats through a gateway, end to end on the device (urn:tacky:signal-e2e:0, docs/protocol/signal-e2e-0.md): the gateway is a key-less courier that holds a linked device's Signal service credentials and relays envelopes; the device holds the account's identity keys, its pre-keys and every session and will run the Signal Protocol itself (X3DH and the Double Ratchet). WIP since 1.2.0: the design and these API stubs exist, the session layer is to come; every method is not implemented and every method answers "not implemented: signal \<method\> (urn:tacky:signal-e2e:0; reserved in the API at 1.2.0)", nothing is sent and urn:tacky:signal-e2e:0 is not advertised.

    signal devices {acc: jid, jid: jid}                         -> [SignalDevice]
    signal fingerprint {acc: jid, jid: jid}                     -> SignalSafetyNumber
    signal link {acc: jid, gateway: jid}                        -> string
    signal status {acc: jid}                                    -> SignalStatus
    signal unlink {acc: jid}                                    -> string
    signal verify {acc: jid, jid: jid, verified: bool}          -> string

    SignalDevice = {device_id: int, session: bool, registration_id?: int, ...}
    SignalSafetyNumber = {identity: string, safety_number: string, verified: bool, ...}
    SignalStatus = {linked: bool, state: string, aci?: string, device_id?: int, gateway?: jid, ...}

- `devices`: The Signal devices of a peer this device knows, each with whether a session exists. Reserved in the API at 1.2.0 and not implemented: every call answers the error "not implemented: signal devices (urn:tacky:signal-e2e:0; reserved in the API at 1.2.0)" and sends nothing.
- `fingerprint`: The safety number of a peer: the 60 digits both sides compare (libsignal's displayable fingerprint over both identity keys and service ids), and the peer's identity key. Reserved in the API at 1.2.0 and not implemented: every call answers the error "not implemented: signal fingerprint (urn:tacky:signal-e2e:0; reserved in the API at 1.2.0)" and sends nothing.
- `link`: Link this device to the user's Signal account as a new linked device through the gateway G: answers the sgnl://linkdevice URI (the provisioning address and our ephemeral key) for the user's phone to scan as a QR code; signal \<State\> follows as the phone provisions us. Reserved in the API at 1.2.0 and not implemented: every call answers the error "not implemented: signal link (urn:tacky:signal-e2e:0; reserved in the API at 1.2.0)" and sends nothing.
- `status`: Where the account's Signal link stands: linked or not, through which gateway, as which Signal account and device. Reserved in the API at 1.2.0 and not implemented: every call answers the error "not implemented: signal status (urn:tacky:signal-e2e:0; reserved in the API at 1.2.0)" and sends nothing.
- `unlink`: Unlink this device: the gateway removes the linked device from the Signal account; the keys and sessions here are wiped, the rows kept. Reserved in the API at 1.2.0 and not implemented: every call answers the error "not implemented: signal unlink (urn:tacky:signal-e2e:0; reserved in the API at 1.2.0)" and sends nothing.
- `verify`: Record the user's comparison of a peer's safety number (verified, or not any more). Reserved in the API at 1.2.0 and not implemented: every call answers the error "not implemented: signal verify (urn:tacky:signal-e2e:0; reserved in the API at 1.2.0)" and sends nothing.

`SignalDevice`: One Signal device of a peer (signal devices). Reserved at 1.2.0; nothing returns it yet. `device_id`: Its Signal device id (1 the primary). `registration_id`: Its registration id, 0 while unknown. `session`: True when this device has a session with it.

`SignalSafetyNumber`: A peer's safety number (signal fingerprint). Reserved at 1.2.0; nothing returns it yet. `identity`: The peer's identity key, 33 bytes in hex (05 first). `safety_number`: 60 digits, shown as twelve groups of five; the same on both ends. `verified`: The user compared it (signal verify).

`SignalStatus`: A Signal link's state (signal status). Reserved at 1.2.0; nothing returns it yet. `aci`: The account's Signal service id (ACI, a UUID), '' when not linked. `device_id`: This device's Signal device id (2 and up for a linked device), 0 when not linked. `gateway`: The gateway's JID, '' when none. `linked`: True once the phone provisioned this device and the gateway registered it. `state`: `unlinked`, `linking`, `linked` or `lost`, as signal \<State\> says.

Events:

    signal <IdentityChanged> {acc: jid, jid: jid}               reserved, not emitted yet
    signal <State> {acc: jid, state: string}                    reserved, not emitted yet

- `<IdentityChanged>`: A peer's identity key changed (a reinstall, or someone else): sends to them wait until the user has seen the new safety number (signal verify). Reserved in the API at 1.2.0 and not implemented: nothing emits it yet; a host may subscribe to it now.
- `<State>`: The account's Signal link changed: `unlinked`, `linking` (the URI shown, the phone not yet answered), `linked`, or `lost` (the gateway or Signal's service removed the device). Reserved in the API at 1.2.0 and not implemented: nothing emits it yet; a host may subscribe to it now.

## sm

XEP-0198 stream management acknowledgements, for the modules.

Events:

    sm <Ack> {stanzas?: string}
    sm <Refused> {condition?: string, error?: string, stanzas?: string, too_large?: string}

- `<Ack>`: The server acknowledged stanzas (for the modules).
- `<Refused>`: A stanza queued while no stream was ready that the next stream refused when it flushed, dropped unsent and never to be acknowledged (for the modules): message fails its row with fail_reason `too-large` when it is over that server's XEP-0478 limit. Since 1.2.0 also a stanza the server ended a stream over (a stream error naming what a stanza said: `invalid-from`, `policy-violation`, `not-well-formed`, ...; RFC 6120 4.9.3): the one written last before the error, or one still unacknowledged across two such errors, is taken off stream management's queue and not written again on the next stream; message fails its row with the condition as fail_reason. Not a `policy-violation` whose text names unacknowledged stanzas (ejabberd's "Too many unacked stanzas", its max_ack_queue): that is about the server's queue to us, not about anything we wrote, so nothing is refused and the whole queue is replayed.

## spaces

XEP-0503 Server-side Spaces, since 1.2.0 (reserved at 0.9.9-alpha6): named groups of rooms kept as pubsub nodes (pubsub#type urn:xmpp:spaces:0) on the account's server's pubsub service (pubsub.\<domain\>), as communities. A space's JID is SERVICE/NODE, the service's JID with the node as its resource; the methods take the node's xmpp: URI (xmpp:service?;node=NODE) too. Since 1.3.0 the account's spaces are kept up to date by their nodes' notifications, other services' spaces are browsed, and a room's claimed space is checked against the space's items (ChatEntry.space_verified). A refusal is the service's, in words; nothing is advertised.

    spaces add_room {acc: jid, jid: jid, room: jid, name?: string} -> string
    spaces browse {acc: jid, jid: jid}                          -> [Space]
    spaces create {acc: jid, name: string, private?: bool}      -> string
    spaces delete {acc: jid, jid: jid}                          -> string
    spaces join {acc: jid, jid: jid}                            -> string
    spaces leave {acc: jid, jid: jid}                           -> string
    spaces list {acc: jid}                                      -> [Space]
    spaces remove_room {acc: jid, jid: jid, room: jid}          -> string

    Space = {jid: jid, name: string, rooms: [jid], avatar?: string, banner?: string, state?: string,
             subnodes?: [string], ...}

- `add_room`: Put a room in a space the account may publish to (a XEP-0402 conference item on the space's node). Since 1.2.0. Publishes the room as a XEP-0402 \<conference/\> item whose id is the room's JID; answers "". The service lets its publishers (the owner) only.
- `browse`: The spaces on a pubsub service, any service's (another server's too). Asks the service's disco#info, then its disco#items with a XEP-0462 filter (included-types urn:xmpp:spaces:0) where it advertises urn:xmpp:pubsub-filter:0, plain otherwise; then each node's disco#info (a node whose pubsub#type is not urn:xmpp:spaces:0 is left out) and items, at most 200 nodes. state is ours for a space the account belongs to on its own server, else empty. Nothing is kept.
- `create`: Create a space on the account's server, the account its owner. Answers the space's JID. Since 1.2.0. Creates node space-\<random\> with pubsub#type urn:xmpp:spaces:0, persistent items, retract notifications, publish model publishers, access model open (authorize when private) and pubsub#title the name, then subscribes the account to it.
- `delete`: Delete a space the account owns: its node goes, its rooms are left as they are. Since 1.2.0. The owner's \<delete/\> of the node; answers "".
- `join`: Join a space. Since 1.2.0. Subscribes the account's bare JID to the space's node and answers the subscription's state: subscribed, or pending in a private space until its owner lets us in.
- `leave`: Leave a space; its rooms are left as they are. Since 1.2.0. Unsubscribes the account's bare JID; answers "".
- `list`: The spaces the account belongs to. Since 1.2.0. Asks the service for the account's subscriptions and affiliations (XEP-0060), then each node's disco#info (a node whose pubsub#type is not urn:xmpp:spaces:0 is left out) and items; at most 200. Since 1.3.0 the answer is kept for the session and moved on by the nodes' notifications and the account's own changes, and later calls answer from it with nothing sent; a disconnect makes the next call ask again.
- `remove_room`: Take a room out of a space (its item retracted); the room itself is untouched. Since 1.2.0. Retracts the room's item, notifying the subscribers; answers "".

`Space`: A XEP-0503 server-side space: a named group of rooms, a pubsub node on a pubsub service (the account's server's for spaces list, any for spaces browse); spaces list answers them since 1.2.0. `avatar`: The https URL of the space's avatar image (its XEP-0084 metadata item's url), empty when it has none. `banner`: Since 1.3.0: the https URL of the space's banner image (its urn:xmpp:spaces:banner:metadata:0 item's XEP-0084 url), empty when it has none. `jid`: The space's JID, SERVICE/NODE (the pubsub service's JID with the node as its resource), what join, leave and the rest take. `name`: The space's name. `rooms`: The bare JIDs of the rooms in it, in the space's order. `state`: Since 1.2.0: how the account belongs to it: subscribed, pending (a private space's owner has not let us in yet), or owner, publisher or member (an affiliation without a subscription). `subnodes`: Since 1.3.0: the other pubsub nodes the space lists (its XEP-0330 subscription items), each as its xmpp: URI (xmpp:service?;node=NODE), in the space's order; a sub-node that is a space is joined by it.

Events:

    spaces <Changed> {acc: jid}

- `<Changed>`: The account's spaces, or the rooms in one, changed; spaces list has the new state. Since 1.2.0: emitted after each change the account makes through the methods (create, join, leave, delete, add_room, remove_room); since 1.3.0 also on each notification of a space node the account subscribed to (an item published or retracted, the node purged, deleted or configured), which list then answers from.

## status

One status per person, readable by every XMPP client: set as our XEP-0107 mood (\<undefined/\> with the text) that every device of ours mirrors into its presence \<status/\> (Gajim, Conversations, Monal, Movim and converse.js read only that), and read as a contact's mood, else activity, else the presence status of the device they used last that has one.

    status clear {acc: jid}                                     -> string
    status get {acc: jid, jid: jid}                             -> Status
    status set {acc: jid, emoji?: string, expires?: timestamp_us, text?: string} -> string

    Status = {emoji: string, expires: timestamp_us, jid: jid, source: string, text: string}

- `clear`: Take our status back: an empty \<mood/\> (mood clear), and every device's presence status empties with it. This device's presence status follows the mood again. Answers "" once the server has it.
- `get`: The one status to show for a JID, ours included: their mood's text (else its value in words), else their activity's, else (a contact) the presence \<status/\> of the first of their online devices that has one by last use (not idle first, then the most recently used, then chat, available, away, xa, dnd), else (us) this device's explicit presence status; all '' for none.
- `set`: Set our one status: published as our XEP-0107 mood \<undefined/\> with \<text\>EMOJI TEXT\</text\>, which every device of ours mirrors into its presence \<status/\>; this device's presence status follows the mood again if an explicit one had stopped it. Answers "" once the server has it; a refusal is an error with the server's text. One of emoji and text is needed; to take the status back use `clear`.

`Status`: The one status to show for a JID (status get, \<Changed\>): their mood or activity (PEP), else a device's presence status, else none. `emoji`: A leading emoji token of the status, '' for none. `expires`: When a PEP status ends by itself (urn:tacky:pep-expiry:0), 0 for no end and for a presence status. `jid`: Whose status (a bare JID). `source`: `pep` (their XEP-0107 mood, else their XEP-0108 activity: one per account, the same on every device), `presence` (a device's \<status/\>: for a contact the first of their online devices that has one, in the order of last use; for us this device's explicit status), or '' for no status. `text`: The status text past the emoji, '' for none.

Events:

    status <Changed> {acc: jid, emoji?: string, expires?: timestamp_us, jid?: jid, source?: string,
                      text?: string}

- `<Changed>`: The one status of a JID moved: their mood, activity or a device's presence status, ours included. Said once per change; all '' when they have none now.

## stickers

XEP-0449 Stickers (0.2.0) over XEP-0447 Stateless File Sharing: the account's sticker packs, kept in its store and on its own PEP node urn:xmpp:stickers:0 so its other devices have them (read at every sign-in and followed by its events; since 1.2.0 through an explicit subscription to that node, see Disco), imported from another's node or an https document, made from images at https URLs or files on the host (add, create_pack), and sent as a message whose XEP-0447 share has a \<sticker/\> beside it. Disco: urn:xmpp:stickers:0; since 1.2.0 no longer its +notify, which had every contact's packs pushed at every sign-in (84 KB on one account) though none was read. The account's own devices still follow each other live: each session subscribes to the account's own node after \<Ready\> (on a server that refuses PEP subscriptions another device's change comes at the next sign-in). A contact's pack is fetched on demand, when fetch_pack asks for it; contacts' nodes are never subscribed to. A received sticker is a Message with `sticker` 1 and, since 1.0.8, `sticker_pack_uri`, which fetch_pack previews and import_pack takes. Public packs (since 1.0.8) are a catalogue: the items of node urn:xmpp:stickers:0 on the server's pubsub service (pubsub.\<domain\>, access_model open), which catalogue lists; an admin publishes one with `tackyd stickers publish -acc JID -password PASSWORD -dir DIR -name NAME [-summary TEXT] [-jid pubsub.<domain>]`, which uploads DIR's images through that account's upload service, makes the node when it is not there and prints the pack's URI. Reserved at 0.9.9-alpha6; implemented since 1.0.6.

    stickers add {acc: jid, name?: string, pack_id?: string, path?: string, url?: string} -> string
    stickers add_files {acc: jid, paths: [string], pack_id?: string} -> StickerAdded
    stickers catalogue {acc: jid, after?: string, jid?: jid, pages?: int, refresh?: bool} -> [StickerPack]
    stickers create_pack {acc: jid, files: [StickerFile], name: string, summary?: string} -> string
    stickers fetch_pack {acc: jid, uri: string}                 -> StickerPack
    stickers import_pack {acc: jid, uri: string}                -> string
    stickers packs {acc: jid}                                   -> [StickerPack]
    stickers remove {acc: jid, pack_id: string, sticker_id: string} -> StickerRemoved
    stickers remove_pack {acc: jid, id: string}                 -> string
    stickers send {acc: jid, jid: jid, pack_id: string, sticker_id: string, at?: timestamp_us,
                   silent?: bool}   -> timestamp_us

    StickerAdded = {ids: [string], pack_id: string}
    StickerPack = {id: string, name: string, stickers: [Sticker], hash?: string, held?: bool,
                   restricted?: bool, summary?: string, uri?: string, ...}
    Sticker = {hash: string, id: string, mime: string, height?: int, name?: string, size?: int,
               suggest?: [string], url?: string, width?: int, ...}
    StickerFile = {path: string, name?: string, ...}
    StickerRemoved = {pack_id: string}

- `add`: Add one image at an https: URL (plain http only to this machine) to one of the account's packs as a sticker: fetched (4 MiB at most), its sha-256 taken, its media type and size in pixels read off its first bytes (PNG, WebP, GIF and JPEG; AVIF by its type alone; anything else is the error), and added as the pack's last item with the URL as its source. The pack is pack_id's, else the account's own "My stickers", made when it has none. A pack that changes has a new hash and so a new id: it keeps its place, the new item is published to the account's own node and the old one retracted, and \<PacksChanged\> follows. The same file already in the pack changes nothing. Answers the sticker's id (Sticker.id); add_files answers the pack's new id too. Refused on a transfer backend that writes no files (`memory`, `none`): a memory answer is text, not the image.
- `add_files`: Add several image files on the host to one of the account's packs, in one republish: every file read and checked as add's path is (a file that is not an image, empty or past 4 MiB is the error before anything is uploaded), uploaded in turn by XEP-0363, its \<desc/\> the file's name without the extension, and added in the given order as the pack's last items, the same image twice (or one already in the pack) once. The pack is pack_id's, else the account's own "My stickers", made when it has none; a pack that changes has a new id, published and the old item retracted as add does, and \<PacksChanged\> follows. Answers every file's sticker id and the pack's id after the add, so the host need not find the pack again. A failed upload is the error and the pack is left as it was. name is refused: each sticker is named by its file.
- `catalogue`: The public sticker packs: the items of node urn:xmpp:stickers:0 on a pubsub service, by default pubsub.\<the account's domain\>, each read as import_pack reads a pack (one that does not read, or that is served under an item id its hash does not make, is left out), with `uri` its item's URI there and `held` whether the account holds it. A service or node that is not there (item-not-found, service-unavailable, remote-server-not-found, feature-not-implemented) is the empty list; any other refusal is the error. Since 1.1.5 the node must be the server's: where its XEP-0060 meta-data names owners (ejabberd's does), each must be the service's domain, a component under it or an admin address the domain lists (XEP-0157 admin-addresses), and its publish_model must not be open, else the list is empty (a node a local user made first is theirs, not the server's). Nothing is cached: every call reads the node.
- `create_pack`: Make a new sticker pack of image files on the host: each file read and checked as add reads one (a file that is not an image, empty or past 4 MiB is the error before anything is uploaded; the same image twice is one sticker), uploaded in turn by XEP-0363 as message send_file uploads, its \<desc/\> its name or else the file's name without the extension; the pack hashed (XEP-0449 §4.3.2, sha-256), kept, published to the account's own node as import_pack publishes, and \<PacksChanged\> follows. Answers the pack's id (StickerPack.id). A failed upload is the error and nothing is kept. Since 1.1.2 \<CreateProgress\> tells how many files are uploaded, once before the first and after each.
- `fetch_pack`: Preview a sticker pack: the pack at a URI import_pack takes (an xmpp: pubsub item URI such as a Message's sticker_pack_uri, or an https: document), fetched, read and checked as import_pack does, but neither kept nor published, and no sticker file fetched. `uri` is the URI asked, `held` whether the account holds a pack of that id. Errors as import_pack's. Since 1.2.0 a pack read is kept for the session: the same URI asked again is answered from it, until the next sign-in or an event of that JID's sticker node.
- `import_pack`: Import a sticker pack: from its XEP-0449 URI, xmpp:JID?pubsub;action=retrieve;node=NODE;item=ID (the item fetched from that JID's node), or from an https: URL whose document is the \<pack xmlns='urn:xmpp:stickers:0'/\> or an \<item/\> holding one (plain http only to this machine). The pack keeps the hash its publisher declares and the id that hash's first 24 characters make: a pack with no \<hash/\>, one served under an item id that is not that, or one with an item with no \<desc/\> or no hash is the error and nothing is kept. tacky's own computation of the hash (XEP-0449 §4.3.2) is checked beside it and, where it differs, only logged. Kept in the store (in place when it is there already), published to the account's own node under the same item id unless it says \<restricted/\> or (since 1.2.14) comes from a gateway the account is registered with (an xmpp: URI whose JID's domain is a roster item at subscription to or both: its stickers are links the gateway made for this account, which others must not download through; kept as restricted, its `uri` empty; another device of the account imports it from the gateway itself; one an earlier version published, its stickers on that gateway's host, is retracted from the account's node at the next sign-in and kept as restricted), and \<PacksChanged\> follows. Answers the pack's id once it is kept; the publish follows it. Reserved at 0.9.9-alpha6 (answering "not implemented"); implemented since 1.0.6. A pack document is read up to 1 MiB, a pack of more than 512 stickers is refused.
- `packs`: The sticker packs the account holds, in the order they came (a pack changed by add keeps its place); `held` true and, since 1.0.8, `uri` their item on the account's own node. Reserved at 0.9.9-alpha6 (answering "not implemented"); implemented since 1.0.6.
- `remove`: Take one sticker out of one of the account's packs (not a restricted one), on every device: the pack without its item has a new hash and so a new id; it keeps its place, the new item is published to the account's own node and the old one retracted once the server has it (as add does), and \<PacksChanged\> follows. Answers the pack's new id. A pack or sticker the account does not hold is the error, and so is the pack's last sticker: a pack has at least one, and remove_pack removes it.
- `remove_pack`: Remove a sticker pack from the account, on every device: forgotten here (\<PacksChanged\>) and retracted from the account's own node, which tells its other devices. Answers "" once the server has retracted it (an item already gone counts); a refusal is the error, the pack gone here all the same. An id the account does not hold is the error. Reserved at 0.9.9-alpha6 (answering "not implemented"); implemented since 1.0.6.
- `send`: Send a sticker to a chat or room: a message with \<sticker xmlns='urn:xmpp:stickers:0' pack='PACK_ID'/\> (in a room with jid='\<our bare JID\>' too, since 1.0.8: the room's occupants cannot tell whose node the pack is on) and a XEP-0447 \<file-sharing/\> built from the pack's item (XEP-0446 media type, desc, size, dimensions and hashes; its https source as \<url-data/\>). It goes the way `message send` does: stored first as a row with `sticker` 1 and the sticker as its attachment, sent, retried and confirmed as any message; in an OMEMO chat the \<sticker/\> and the share ride inside the OMEMO 2 envelope with the body (a device reading OMEMO 0.3 alone gets the body). Since 1.1.3 the body is the fallback a client without stickers draws as a picture, marked as one by XEP-0428 (\<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:sfs:0'/\> and for='urn:xmpp:stickers:0', whole body): in the clear the sticker's https URL with a XEP-0066 \<x xmlns='jabber:x:oob'\> naming it (its \<desc/\> the sticker's name), as Conversations, Monal, Gajim and Dino draw an image; in an OMEMO chat the aesgcm:// URL of a copy encrypted and uploaded (XEP-0454) for this send, the way those clients send their own pictures, with no OOB (the row is sent once that upload answers; the body is the sticker's name when no copy could be fetched or uploaded). Before, the body was the sticker's name, which such clients showed as text. The stored row's body stays the sticker's name, and a received sticker whose body is such a fallback is stored with its share's \<desc/\> as its body. Answers the stored row's timestamp, as `message send` does. A pack or sticker the account does not hold, or a sticker with no source, is the error. Reserved at 0.9.9-alpha6 (answering "not implemented", and documented to answer the message's id); implemented since 1.0.6, answering the row's timestamp as message send does.

`StickerAdded`: What stickers add_files did (since 1.1.2): every file's sticker id and the pack's id after the add, a new one when the pack changed. `ids`: Each file's sticker id (Sticker.id), in the files' order (one already in the pack included). `pack_id`: The pack's id now (StickerPack.id): the new id when the add changed it, else the one it had.

`StickerPack`: A XEP-0449 sticker pack the account holds (stickers packs): one item of its own PEP node urn:xmpp:stickers:0, or a restricted one kept here only. Returned since 1.0.6 (reserved at 0.9.9-alpha6). `hash`: Since 1.0.6. The pack's hash in base64 as its publisher declares it (XEP-0449 §4.3.2); `id` is its first 24 characters. `held`: Since 1.0.8. The account holds the pack (stickers packs lists it): always true from packs, and from catalogue and fetch_pack whether a pack of this id is held (since 1.1.5 one that verifies: a pack whose \<hash/\> tacky does not confirm is kept but never published and makes no pack of its id held). `id`: The pack's id: the pubsub item id it is published under (the first 144 bits of its hash in base64), what remove_pack, add and send take. A pack that changes (stickers add) has a new one. `name`: The pack's name (its \<name/\> with no xml:lang, else its first). `restricted`: Since 1.0.6. The pack says \<restricted/\>: not to be used or imported by others. Kept here but never published to the account's node, and add does not change it. `stickers`: Its stickers, in the pack's order. `summary`: A line describing it, empty when the pack has none. `uri`: Since 1.0.8. The pack's import URI as this client knows it (xmpp:JID?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=ID): from packs its item on the account's own node ('' for a restricted pack, which is never published there), from catalogue its item on the catalogue's service, from fetch_pack the URI it was asked for.

`Sticker`: One sticker of a XEP-0449 pack: an image file named by its XEP-0300 hash, with the XEP-0447 source it is fetched from. Returned since 1.0.6 (reserved at 0.9.9-alpha6). `hash`: The file's XEP-0300 hash as `algo:base64` (`sha-256:...`): the sha-256 where the pack states one, else its first. `height`: Since 1.0.6. Its height in pixels as the pack states it (XEP-0446 \<dimensions/\> or \<height/\>), 0 when it does not. `id`: The sticker's id within its pack, what stickers send takes: the base64 of the file's hash (`hash` without its `algo:`). `mime`: The file's media type (`image/webp`, `image/png`, ...), '' when the pack states none. `name`: Its text, the pack item's \<desc/\> (often an emoji): the sticker row's body, and the \<desc/\> of the share and of the OOB a sticker goes out with (since 1.1.3 a client without stickers is shown the picture: stickers send). `size`: Since 1.0.6. The file's size in bytes as the pack states it, 0 when it does not. `suggest`: Since 1.0.6. The pack item's \<suggest/\> texts: words a host may offer the sticker for (`+1` for a thumbs-up). Empty for none. `url`: Since 1.0.6. The https URL the file is fetched from (the pack item's first \<url-data/\>), '' for one with none, which cannot be sent. Fetch it as any attachment (`file download`). `width`: Since 1.0.6. Its width in pixels as the pack states it, 0 when it does not.

`StickerFile`: One image of a new pack (stickers create_pack). `name`: The sticker's text, its \<desc/\> (an emoji, say); by default the file's name without its extension. `path`: The image file on the host running Tacky (PNG, WebP, GIF, JPEG or AVIF, 4 MiB at most); uploaded by Tacky.

`StickerRemoved`: What stickers remove did (since 1.1.2). `pack_id`: The pack's new id (StickerPack.id).

Events:

    stickers <CreateProgress> {acc: jid, done: int, name: string, total: int}
    stickers <PacksChanged> {acc: jid}

- `<CreateProgress>`: How far a create_pack has got, so a host can show "Uploading n of m": once when its files have been read and checked (done 0), then after each file is uploaded (done 1 to total); the answer follows the last. A failed upload is create_pack's error and no further event comes.
- `<PacksChanged>`: The account's sticker packs changed: one imported, added to, removed, or taken from or dropped by its own node (another device's change); stickers packs has the new list. Since 1.2.0 another device's change comes through the session's explicit subscription to the account's own node (no +notify any more): live as before, or at the next sign-in on a server that refuses PEP subscriptions. Reserved at 0.9.9-alpha6 (never emitted); emitted since 1.0.6.

## stories

XEP-0501 Pubsub Stories (0.2.0) over XEP-0472 Pubsub Social Feed: short-lived media posts on the account's own PEP node urn:xmpp:pubsub-social-feed:stories:0, each an Atom entry with one enclosure uploaded with XEP-0363, received from contacts through the node's +notify (advertised) and kept until they expire. Reserved at 0.9.9-alpha6; implemented since 1.2.0. The account's own stories are retracted by libtacky when they expire (their expiry kept, so a restart retracts what expired meanwhile); viewed state is the account's since 1.3.0 (this device's before): a sealed list of ours, urn:tacky:stories-viewed:0 (docs/protocol/stories-viewed-0.md), kept in step with its other devices.

    stories delete {acc: jid, id: string}                       -> string
    stories list {acc: jid, jid?: jid}                          -> [Story]
    stories mark_viewed {acc: jid, id: string, jid: jid}        -> string
    stories publish {acc: jid, path: string, caption?: string, expires?: int} -> string

    Story = {expires: timestamp_s, id: string, jid: jid, mime: string, published: timestamp_s,
             url: string, viewed: bool, caption?: string, ...}

- `delete`: Retract one of the account's own stories before it expires (notify, so contacts drop it).
- `list`: The stories not yet expired, newest first: one person's, read from their node, or, when -jid is left out, every contact's kept here (from notifications and earlier reads) and the account's own, read from its node.
- `mark_viewed`: Mark a story viewed (Story.viewed). Since 1.3.0 for the account: the view is kept until the story expires and published, sealed, to the account's other devices (urn:tacky:stories-viewed:0, joined by union there; a device without an OMEMO identity keeps it to itself); before, this device's only.
- `publish`: Upload a file (XEP-0363) and publish it as a story on the account's stories node (publish-options: access model presence, persist_items, max_items max, and since 1.3.0 XEP-0501 §4.1.1's pubsub#type urn:xmpp:pubsub-social-feed:stories:0 and pubsub#item_expire from expires; a service refusing those two is asked again without them). It is retracted when it expires. The node's item_expire is the latest publish's. Answers the story's id.

`Story`: A XEP-0501 story: an Atom entry (XEP-0472) on a stories PEP node, with one media enclosure. Returned by stories list and carried by \<Published\> since 1.2.0. `caption`: The caption, empty when none. `expires`: When it expires: for the account's own, when publish's -expires said; else its publication plus the publisher's node's pubsub#item_expire as the node's disco#info meta-data says (since 1.3.0, asked once a session per person, at most a week), a day when it says none. `id`: The pubsub item id, what delete and mark_viewed take. `jid`: Whose story it is (the bare JID of the node's owner). `mime`: The media's type. `published`: When it was published. `url`: The media's URL (the enclosure's href). `viewed`: Whether it was marked viewed (mark_viewed): since 1.3.0 on any device of the account whose viewed list reached this one (no event tells that; list answers it), before on this device.

Events:

    stories <Published> {acc: jid, jid: jid, story: Story}
    stories <Retracted> {acc: jid, id: string, jid: jid}

- `<Published>`: A story was published, by a contact (through +notify) or a person followed, or by the account on another device; kept until it expires.
- `<Retracted>`: A story was retracted by its publisher, or (since 1.3.0) one kept here expired: at its Story.expires, or at the first \<Ready\> after it when the account was away (before 1.3.0 an expiry went untold). A host drops it. The account's own expire by their retraction, told by its notification.

## tune

XEP-0118 User Tune over PEP: what we and our contacts are listening to. Nothing is published unless the host calls `set` (from its player); receiving is on unless the account setting `tune_notify` is 0.

    tune clear {acc: jid}                                       -> string
    tune get {acc: jid, jid: jid}                               -> Tune
    tune list {acc: jid}                                        -> [Tune]
    tune set {acc: jid, artist?: string, length?: int, rating?: int, source?: string,
              title?: string, track?: string, uri?: string}   -> string

    Tune = {active: bool, artist: string, jid: jid, length: int, rating: int,
            received: timestamp_us, source: string, title: string, track: string, uri: string}

- `clear`: The music stopped: publish an empty \<tune/\> (XEP-0118), rate-limited with `set`. Answers "" once the server has it.
- `get`: The last tune a JID published, ours included, kept across restarts; active false for none.
- `list`: Every tune kept: ours and our contacts', ordered by JID.
- `set`: Publish what we are listening to on the node http://jabber.org/protocol/tune (seen by whoever sees our presence). Rate-limited (XEP-0118 §4): at most one publish every 10 s; a call inside the window waits for its end and a later `set` or `clear` replaces it, the last one winning, and each call is answered ("", or the refusal) when the publish that carries it or replaced it is answered. At least one field is needed; each text is at most 1024 characters. The XEP's composer, date, genre, language, lyricist and performer are not sent or read.

`Tune`: The last XEP-0118 tune a JID published, ours included (tune get, list, \<Changed\>). `active`: Whether a tune is published; false, with the other fields empty, for none or an empty \<tune/\>. `artist`: The artist or performer, '' for none. `jid`: The publisher's bare JID. `length`: The duration in seconds (0..65535), 0 when not given. `rating`: The user's rating, 1 (lowest) to 10 (highest), 0 when not given. `received`: When this device learnt it; 0 for none. `source`: The album or other collection, '' for none. `title`: The title, '' for none. `track`: The track number or other identifier in the source, '' for none. `uri`: A URI about the track or artist, '' for none.

Events:

    tune <Changed> {acc: jid, active?: bool, artist?: string, jid?: jid, length?: int, rating?: int,
                    received?: timestamp_us, source?: string, title?: string, track?: string,
                    uri?: string}

- `<Changed>`: A JID's tune changed: a contact's (unless `tune_notify` is 0), or ours from this device or another of ours. Said once per change.

## webxdc

XEP-0491 WebXDC apps in a chat, since 1.2.0 (reserved at 0.9.9-alpha6, a skeleton in 1.1.6). An app is a .xdc file share whose message carries a \<thread/\>: that thread is the instance's app_id. A received app is an ordinary Message whose `media` names `webxdc` (beside `file`) and whose `thread` is the app_id. Its state updates are XEP-0491 messages of the thread (\<x xmlns='urn:xmpp:webxdc:0'/\>: document, summary, the XEP-0335 JSON payload, the info as the body), never chat rows: each is filed in the webxdc_update table, numbered per instance in arrival order, deduplicated on its message id and sender, and told as \<Update\>; `message clear_history` clears them with the chat. Realtime data (XEP-0491 section 8) is told live as \<Realtime\> and never stored. Since 1.3.0, in a chat (or a room) whose OMEMO is on, updates and realtime data go inside an OMEMO 2 envelope (XEP-0420) to its :2 devices and ours, nothing of the app beside the ciphertext, and are read back after decryption; a chat none of whose devices reads OMEMO 2 (0.3 alone) refuses them (error code WEBXDC ENCRYPTED) rather than go in the clear, as they are refused (with that module's error) in an OTR or MTProto secret chat or an encrypted Matrix chat. Missing: the host renders and sandboxes the app.

    webxdc send_app {acc: jid, jid: jid, path: string}          -> string
    webxdc send_realtime {acc: jid, app_id: string, data: base64, jid: jid} -> string
    webxdc send_update {acc: jid, app_id: string, jid: jid, document?: string, info?: string,
                        payload?: string, summary?: string}   -> string
    webxdc updates {acc: jid, app_id: string, jid: jid, since?: int} -> [WebxdcUpdate]

    WebxdcUpdate = {app_id: string, document: string, info: string, is_own: bool, payload: string,
                    sender: string, serial: int, summary: string, timestamp: timestamp_us, ...}

- `send_app`: Send a WebXDC app (.xdc) to a chat, starting an instance: the file goes as `message send_file` sends one (its row, upload and events), its media type application/webxdc+zip, under a fresh \<thread/\>, the instance's app_id. Answers the app_id (a UUID, the widget message's \<thread/\>) once the file's row is stored; the upload goes on as a file's does. Since 1.2.0 (reserved at 0.9.9-alpha6).
- `send_realtime`: Send ephemeral realtime data of an app instance to the peers online now (a WebXDC realtime channel, XEP-0491 section 8): a headline message (a groupchat one in a room) of the instance's thread with \<no-store/\> and the data in base64, never archived or stored. Answers the message's id. Since 1.3.0 in a chat whose OMEMO is on the thread and the data go inside an OMEMO 2 envelope (\<no-store/\> beside it); dropped when the chat's keys are still being fetched (realtime data is worth nothing late). Refused (WEBXDC ENCRYPTED) in an OMEMO chat none of whose devices reads OMEMO 2, and with the module's own error in an OTR or MTProto secret chat or an encrypted Matrix chat.
- `send_update`: Send a state update of an app instance to the chat: a message of the instance's thread carrying \<x xmlns='urn:xmpp:webxdc:0'/\> with the payload in XEP-0335 \<json/\>, the document and summary, and the info as its body. It is filed as ours at once (\<Update\>). Answers the message's id. Since 1.3.0 in a chat (or room) whose OMEMO is on it goes inside an OMEMO 2 envelope to the chat's :2 devices and ours, bodiless, its origin-id and \<store/\> beside the ciphertext; one sent while the chat's keys are being fetched waits for them (about 10 s) and is then dropped, never sent in the clear. Refused (WEBXDC ENCRYPTED) in an OMEMO chat none of whose devices reads OMEMO 2 (devices on 0.3 alone, or the chat set to 0.3 alone), and with the module's own error in an OTR or MTProto secret chat or an encrypted Matrix chat: nothing is sent in the clear there.
- `updates`: An app instance's state updates, ours and the peers', in serial order.

`WebxdcUpdate`: One state update of a XEP-0491 WebXDC app instance (module `webxdc`, since 1.2.0), as the webxdc_update table keeps it. `app_id`: The app instance: the \<thread/\> of the message that sent the .xdc. `document`: Since 1.2.0. The document's title, '' when none. `info`: Since 1.2.0. The update's info (its message's body), '' when none. `is_own`: Since 1.2.0. Whether it is ours. `payload`: The update's payload as the app wrote it: JSON text, handed to the app unparsed; '' when it carried none. `sender`: Who sent it: a contact's bare JID in a 1:1 chat; in a room the sender's occupant id (XEP-0421), else room/nick; ours our bare JID. `serial`: Its number within the instance, from 1 in arrival order (local, not the sender's). `summary`: Since 1.2.0. The summary, '' when none. `timestamp`: Since 1.2.0. When it was filed: the message's stamp.

Events:

    webxdc <Realtime> {acc: jid, app_id: string, data: base64, from: string, jid: jid}
    webxdc <Update> {acc: jid, app_id: string, jid: jid, serial: int}

- `<Realtime>`: Realtime data of an app instance arrived live from a peer online now; it is not stored, and neither an archived or offline copy nor our own is told.
- `<Update>`: A state update of an app instance was filed: a peer's arrived (live, a carbon or the archive's copy) or ours was sent; fetch it with `webxdc updates -since`.

# Guides

## Accounts and sign-in

### Startup

1. Ask `storage status`.
2. If `locked`, show the lock screen and wait for `storage unlock` to
   succeed.
3. Run `account list {enabled: 1}`. Open the main window if it returns
   accounts, the setup screen if not.

Enabled accounts connect by themselves. There is no connect call.

### Sign-in

1. Listen for `conn <State>`, `conn <AuthError>` and `conn <ConnError>`.
2. Send `account add` with the JID and password, then `account enable`.
3. When `<State>` is `connected`, the account is good.
4. On `<AuthError>`, show the message and send `account remove`.

`<ConnError>` is a network problem; the session retries by itself.

If the server's certificate is not trusted, `account <CertificateUntrusted>`
asks what to do. Answer with `account trust_certificate`,
`account ignore_certificate_errors`, or nothing to stay offline.

### Sign-up

1. `register connect -domain` opens a session; give it the host, port
   and tls the account will use, if any.
2. `register form` returns the server's form.
3. `register submit` sends it filled in.
4. On success, `account add` and `account enable` as above.

`register cancel` abandons it.

### A second device

1. On the signed-in device, `account link_device` returns an
   `xmpp:...?login` URI. Show it as a QR code.
2. On the new device, `account add_from_uri` with that URI.

No password is typed. If the link later stops working, `conn <AuthError>`
has `relink` set to 1; link the device again.

### Going offline

- `account disable` disconnects and keeps the account.
- `conn suspend` and `conn resume` are for an app going to the background.
- `conn set_online` tells the sessions whether there is a network.

# Tcl reference

The Tcl packages a program requires directly (a bot, a gateway, a component), generated from each package's file headers by `make handbook`; `make check-api` fails when a public command is missing from its header. Out of scope: the client (`tacky::xmpp::client`), whose API is the wire reference above.

## tacky::xmpp (tacky/xmpp)

### xmpp.tcl

tacky::xmpp: the XMPP primitives the rest of the Tcl tree is written over, with no client and no XML in them (the package `xmpp` until 2026-10-07).

```
  jid.tcl     the `jid` command: JIDs (RFC 7622), parsed, validated and
              prepared for comparison
  node.tcl    the stanza node dict {tag ns body tail attrs children} and
              the `j` builder that makes one
  xsearch.tcl `xsearch`: search and filter over node dicts
  forms.tcl   `::tacky::forms::*`: XEP-0004 data forms over node dicts
  bob.tcl     `::tacky::bob::*`: XEP-0231 bits of binary, the cid, its check,
              the <data/> node and a store of what an entity serves
  fail.tcl    `::tacky::xmpp::fail`: the failure rule of an iq handler,
              which the client's and the component's routers both answer
              as that stanza error, and `::tacky::xmpp::stanza_error`
  caps2.tcl   `::tacky::caps2::*`: XEP-0390 Entity Capabilities 2.0, the hash
              input, hash sets, <c/> and hash nodes (a skeleton since 1.1.6;
              nothing calls it)
  tm.tcl      `::tacky::tm::*`: XEP-0434 trust messages and their URI (a
              skeleton since 1.1.6; nothing calls it)
  atm.tcl     `::tacky::atm::*`: XEP-0450 automatic trust management over
              them (a skeleton since 1.1.6; nothing calls it)
  invite.tcl  `::tacky::invite::*`: XEP-0401 account invitation commands (a
              skeleton since 1.1.6; nothing calls it)
```

Until 2026-10-07 jid.tcl and node.tcl were the packages `jid` and `xmppnode`; the commands are the same. xsearch.tcl and forms.tcl (named form.tcl then) sat among backend's client modules until the same date, although they are pure protocol helpers with no client and no backend in them; moved here so a component host can use them without backend.

### jid.tcl

Part of the xmpp package (xmpp.tcl): the `jid` command.

JIDs (RFC 7622). Tcl 9 has no Unicode normalisation or property tables: where the core extension is loaded (tacky::core, every build that has a session) its text commands (tacky::core::text::normalize and ::precis, since 1.3.0) give NFC and the PRECIS check; without it both are skipped and a JID is prepared and checked as far as Tcl alone can, as before.

```
  parsing     [local@]domain[/resource][?query], the ?query being Tacky's
              own addressing (room@muc?join), never a JID's. A localpart
              may hold a `?` (RFC 7622 forbids only space and " & ' / :
              < > @ there), so `myserver.org?x@evil.com` is the user
              `myserver.org?x` at evil.com, and a ?query is read only
              after a domain -- what it is for. Until 1.2.0 the localpart
              class refused `?` and that address parsed as the bare
              domain myserver.org with a query `x@evil.com`: a remote
              user with a `?` in their name passed as our own server or
              a gateway wherever a module compared `jid bare` with a
              domain (the review of 2026-11-07, H1). Nothing of ours
              puts a query on the wire, so a stanza whose from or to
              carries one is refused where stanzas come in
              (client.tcl ingressAddresses, component.tcl).
  valid       parses, each part at most 1023 bytes of UTF-8 (3.2-3.4), no
              control character and no noncharacter (RFC 8264 9.14)
              anywhere, no space or " & ' / : < > @ in a localpart
              (3.3.1), no space in a domain, and a domain's xn-- labels
              decode as Punycode. The receive gate: no PRECIS check,
              since the servers prepare with stringprep (nodeprep,
              resourceprep), which lets through what PRECIS refuses (a
              middle dot, a lone katakana middle dot, a tatweel, a
              Hangul filler, a code point newer than the tables), and
              an occupant or contact named so is not to vanish.
  why         why a string is not a JID WE may write, "" when it is one:
              what `valid` checks and, with the core's tables (since
              1.3.0), each prepared part holding only code points PRECIS
              FreeformClass allows (RFC 8264 9: no unassigned, default-
              ignorable or control code point, no unjoined Hangul jamo,
              RFC 5892's exceptions and contextual rules), and a
              localpart no compatibility form (HasCompat: its NFKC is
              itself). A localpart's symbols and punctuation, which
              IdentifierClass also refuses, are let through: the servers
              (nodeprep) register such names. For what a user types (an
              account's JID: valid-account; our nick in a room).
  norm        the PRECIS-like preparation JIDs are compared by:
                localpart  UsernameCaseMapped: fullwidth forms to their
                           ASCII (width mapping), Unicode lower case,
                           then NFC
                domain     the IDNA mapping this can do: width mapping,
                           the ideographic full stops to '.', a final dot
                           dropped, lower case, NFC; an xn-- A-label is
                           kept as written (the key 0.9.9-alpha1 stored
                           rows under)
                resource   OpaqueString: non-ASCII spaces to U+0020, NFC,
                           and otherwise as it is (case counts)
              NFC needs the core's tables: without them a JID written
              precomposed and the same one decomposed stay two JIDs.
              Servers prepare with stringprep (nodeprep, resourceprep:
              NFKC), so what they send is already NFC; until 1.3.0 a
              decomposed JID a user typed or imported named a JID of its
              own here.
```

Everything that compares JIDs goes through the preparation: matches-bare, forMe and fromMe compare prepared forms (`compared` gives the form, for a key), not `string equal -nocase`, and beyond norm they read an A-label as the U-label it spells, so user@xn--mnchen-3ya.de and user@münchen.de are one JID to them (RFC 7622 3.2). norm itself does not decode: it names the stored rows, and decoding there re-keyed every IDN contact an older build had stored.

```
  jid explode JID VAR           fill array VAR: username domain resource query
  jid assemble VAR              -> the JID array VAR spells
  jid bare JID                  -> local@domain (no resource, no query)
  jid username|domain|resource|query JID   -> that part, "" when absent
  jid noquery JID               -> JID without its ?query
  jid norm JID                  -> the prepared form rows are keyed by
  jid compared JID              -> the form comparisons use (A-labels decoded)
  jid matches-bare A B          -> 1 when the bare JIDs are one
  jid forMe TO MYJID            -> 1 when a stanza to TO is ours ("" counts)
  jid fromMe FROM MYJID         -> 1 when FROM is "" or our own bare JID
  jid valid JID                 -> 1 when it parses and every part is allowed
                                   (the receive gate: no PRECIS check)
  jid why JID                   -> why it is not a JID we may write (PRECIS
                                   too), "" when it is one
  jid valid-account JID         -> 1 when it is a bare local@host a user may sign in as
```

### node.tcl

Part of the xmpp package (xmpp.tcl): the node dict and `j`.

The node dict and the builder that makes one. Nothing here reads or writes XML.

It used to: this file was `xmpprw` ("read/write"), an expat reader over tdom and a serialiser to go with it, written when Tcl owned the socket and the stream. It does not: since Phase 2 Rust owns the socket, TLS and the XML stream (ROBOTS.md 7.3; SASL and the state machine too, until 2026-10-07, when the session came back to Tcl over the stream core), so a stanza reaches Tcl as a node and leaves as a node -- the session's `send` takes the dict (tacky/xmpp/session over tacky::core::stream) and Rust does the writing.

The last two callers that still held text were the XML a stanza \*carries\* rather than the stanza itself: an OMEMO SCE envelope out of a decrypted payload, and a bookmark's \<extensions/\> blob kept verbatim for another client. The envelope goes through `tacky::core::xml::parse` / `tacky::core::xml::write` now (the package tacky::core, ext/core), over the same minidom the wire uses; the bookmark keeps the node it arrived as, because a row is a Tcl value already. With those gone the reader, the serialiser, `xesc`, `xname` and the tdom dependency went too.

A node is a dict: {tag message body {} tail {} children {} ns {} attrs {id 12}}. `ns` is separate from the attributes, and nothing carries a prefix: prefixes belong to the serialiser, and the serialiser is Rust's.

```
  j $tag ?key val ...? ?script?   Build a node dict (nestable DSL)
    Keys: -ns $uri                  set the namespace
          -body $text               set the text content
          -attr $val                set an attribute
          @attr $val                same, for names shadowed by the above
    The trailing script adds children by calling j again.
  j #as-is $node                  Insert a pre-built node dict as a child
```

Example:

```
  set stanza [j iq -type set -to draugr.de {
      j query -ns urn:xmpp:mam:2 {
          j x -ns jabber:x:data -type submit {
              j field -var FORM_TYPE -type hidden {
                  j value -body urn:xmpp:mam:2
              }
          }
      }
  }]
```

Querying a node is `xsearch` (tacky/xmpp/xsearch.tcl), which is a search over these dicts and stays in Tcl.

### xsearch.tcl

xsearch - search and filter over node dicts.

A node is what tacky/xmpp's `j` builds and what the stream core hands over for every stanza; there is no XML here and no text to parse -- this is dict navigation with a path syntax, which is why it stays in Tcl while the XML does not.

Until 2026-10-07 this sat among backend's client modules (lib/backend/modules/xsearch.tcl), although it is a pure protocol helper with no client and no backend in it; moved here, sourced by xmpp.tcl after node.tcl, so a host with no backend (a component) can use it too. The command and its name are unchanged.

Work with nodes as dicts: {tag name body text tail text children {list} ns {} attrs {key val ...}}

The commands, global as the tree has always called them:

```
  xsearch NODE ?FILTER ..? ?-gather FIELDS? ?-get FIELDS? ?-script VAR BODY?
      -> the nodes the filters keep, in order; with -gather the FIELDS of
         each, with -get those of the first ({} when none), with -script
         BODY run once per node with VAR set to it and nothing returned
      FILTER: a child tag, * (every child), N (the Nth child), @attr (has
      the attribute), @attr VALUE (has it with that value), or -body, -ns,
      -tag or -tail VALUE; FIELDS: one of body tag ns tail @attr node, or
      a list of them
  applyFilter NODES FILTER            -> the nodes one tag, *, N or @attr step keeps
  filterByAttr NODES ATTR             -> the NODES that carry ATTR
  filterByAttrValue NODES ATTR VALUE  -> the NODES whose ATTR is VALUE
  filterByField NODES FIELD VALUE     -> the NODES whose FIELD (body ns tag tail) is VALUE
  extractFields NODE FIELDS           -> FIELDS' values, a list (one field: its value)
  extractSingleField NODE FIELD       -> one field's value, {} when absent
  xsearch_general NODE ?FILTER ..? ?-gather FIELDS? ?-get FIELDS? ?-script VAR BODY?
      -> what xsearch answers, by the general walk alone: xsearch answers
         the shapes nearly every call has (-get FIELD, TAG, TAG -ns NS)
         itself and hands every other call to this
```

### forms.tcl

Until 2026-10-07 this was lib/backend/modules/form.tcl, among backend's client modules, although it is a pure protocol helper with no client and no backend in it; moved here as forms.tcl, sourced by xmpp.tcl after node.tcl and xsearch.tcl, so a host with no backend (a component) can use it too. The namespace and its commands are unchanged.

XEP-0004 data forms as plain dicts. A form has a type (form/submit/cancel/result), optional title and instructions (every \<instructions\> of the form, one per line), a fields list, and for a result form the table it reports (XEP-0004 3.4): `reported`, the columns as {var type label} dicts, and `items`, one row per \<item\>, each a list of {var value} dicts (value a list, like a field's). Each field is a dict of var, type, label, required, desc (the \<desc\> body, "" when absent) and value (always a list of strings, so single and multi-value fields read the same), plus optional options and media. The media dict is a reference (XEP-0221): {cid type} for XEP-0231 bits of binary, whose byte payload lives with whoever owns the form, not in here; and/or {uri uri_type uris} for an https rendering the host may fetch (plain http: is passed over); width and height when the element gave them.

A field's var is its key, and what an answer is sent under. A fixed field may have none (XEP-0004 3.2) and gets a synthetic \_fixedN key, never sent as a submission (serialize drops every fixed field) and never written as a `var` attribute (offer writes the field, not the synthetic key); any other field without one is kept for display with var "" and is never written by either (nothing could answer to it). Boolean values read and go up as 1 or 0, whatever spelling (true/false) came.

```
  ::tacky::forms::parse NODE          -> form dict, from an <x jabber:x:data> node
  ::tacky::forms::serialize FORM      -> a bare submit <x> node (the answer a
                                         client sends; fixed fields dropped)
  ::tacky::forms::offer FORM          -> an <x> node as the form's owner offers
                                         it (a component's ad-hoc stage), media too
  ::tacky::forms::apply FORM VALUES   -> FORM filled from {var value ..}, type submit
  ::tacky::forms::validate FORM       -> one line per problem, "" when none
  ::tacky::forms::restore OLD NEW     -> NEW with OLD's values in its empty fields
  ::tacky::forms::mediaMap FORM       -> {cid var ..} of the fields with media
  ::tacky::forms::fromRegister QUERY  -> the <x> of a jabber:iq:register query
                                         (XEP-0077): its data form, else its
                                         legacy fields made into one
  ::tacky::forms::toRegister FORM     -> the <query jabber:iq:register> that
                                         answers a filled FORM: the data form
                                         when it has a FORM_TYPE, else the
                                         legacy field elements
```

Commands: `applyFilter`, `extractFields`, `extractSingleField`, `filterByAttr`, `filterByAttrValue`, `filterByField`, `j`, `jid`, `tacky::forms::apply`, `tacky::forms::fromRegister`, `tacky::forms::mediaMap`, `tacky::forms::offer`, `tacky::forms::parse`, `tacky::forms::restore`, `tacky::forms::serialize`, `tacky::forms::toRegister`, `tacky::forms::validate`, `xsearch`, `xsearch_general`

## tacky::xmpp::sce (tacky/xmpp)

tacky::xmpp::sce: XEP-0420 Stanza Content Encryption, the envelope OMEMO 2 (XEP-0384 \>= 0.8, its "SCE Profile") encrypts, as node dicts and bytes. No client and no crypto beyond the padding's randomness: the caller encrypts what `serialize` gives and hands what it decrypted to `unwrap`.

```
  ::tacky::xmpp::sce::wrap NODES -to JID -from JID ?-time 0|1|ms? ?-at US? ?-rpad 0|1?
      -> the node <envelope xmlns='urn:xmpp:sce:1'><content>NODES</content>
         <rpad>..</rpad><time stamp=..../><to jid=../><from jid=../></envelope>.
         -to is the bare JID the stanza goes to (the contact for 1:1, the
         room for groupchat), -from our own bare JID; a resource is
         dropped. -time 1 (default) adds <time stamp='YYYY-MM-DDThh:mm:ssZ'/>,
         now in UTC; -time ms the same with milliseconds (..:ss.mmmZ, as
         XEP-0082 allows), for what a receiver orders by its time (a
         XEP-0450 trust message); -at the time to write instead of now, in
         epoch microseconds; -rpad 1 (default) adds <rpad> with 0 to 200 random
         characters of the base64 alphabet. Every node must be
         namespace-qualified (a body as jabber:client) and not one the
         envelope may not carry (below): otherwise an error, never a
         silent strip on the sending side.
  ::tacky::xmpp::sce::serialize NODE  -> the node as UTF-8 bytes (a byte
         array): tacky::core::xml::write, which writes xmlns wherever an
         element's namespace differs from its parent's, so every content
         child carries its own.
  ::tacky::xmpp::sce::parse BYTES     -> the node. BYTES must be valid
         UTF-8 and at most 1 MiB (the stream's stanza bound); the XML goes
         through tacky::core::xml::parse, the stream reader's bounded
         parser (no DTD, so no entities beyond the five predefined and
         character references; no comments; one root; depth 100).
  ::tacky::xmpp::sce::unwrap ENVELOPE -from JID -to JID ?-groupchat 0|1?
                                      ?-allowed NSLIST? ?-stamp SECS? ?-skew SECS?
      ENVELOPE is the decrypted bytes or an already parsed node. -> a dict
         content  the content's children that may be read (below)
         time     the <time> stamp as epoch seconds, "" when there is none
         time_us  the same in microseconds, its fraction kept, "" for none
         time_exact 1 when the stamp had a fraction, 0 when whole seconds
         from     the from affix's bare JID, prepared (`jid norm`)
         to       the to affix's bare JID, prepared; "" when there is none
         rpad_ok  1 (an envelope without <rpad> is refused)
         dropped  {ns}tag of each content child that was discarded
      -from is the sender's bare JID: the stanza's for 1:1, the occupant's
         real JID as the room gives it for groupchat (XEP-0384 needs a
         non-anonymous room). -to is the bare JID the stanza was addressed
         to: ours for 1:1, the contact for a sent carbon, the room for
         groupchat. -allowed keeps only content children of those
         namespaces. With -stamp (the stanza's send time: its delay, or
         when it arrived) a <time> more than -skew seconds (default 3600)
         after it, or more than -behind seconds before it (default -skew;
         a negative -behind sets no bound that way), is refused: XEP-0420
         has a receiver check the stamp against the stanza's time.
```

Affixes (XEP-0384's SCE Profile: rpad MUST, time MAY, from SHOULD, to MUST in a group chat). wrap writes all four, as QXmpp (Kaidan) does. unwrap refuses an envelope without \<rpad\> or \<from\>, a \<from\> other than -from, a \<to\> other than -to, a missing \<to\> with -groupchat 1 (a group message turned into a private one, or the other way round), a \<time\> that is not a XEP-0082 DateTime, and any affix or \<content\> given twice (xs:all: once each; two \<from\>s could tell two readers two senders). A missing \<to\> in 1:1 is accepted, since XEP-0384 does not require one there. A longer \<rpad\> than ours is never refused (XEP-0420). Affixes of other namespaces or names are protocol extensions and are ignored. JIDs compare in their prepared form (`jid compared`), bare.

Content children that are discarded on receipt (XEP-0420 "Server-processed Elements" and "Business Rules"): XEP-0334 hints (urn:xmpp:hints), XEP-0359 \<stanza-id/\> (urn:xmpp:sid:0), XEP-0033 addresses (http://jabber.org/protocol/address), XEP-0380 \<encryption/\> (urn:xmpp:eme:0), and anything not namespace-qualified, which after parsing reads as the envelope's own urn:xmpp:sce:1 -- a nested \<envelope\> among them. -allowed {} (the default) filters nothing beyond these.

Errors raise with -errorcode {TACKY_SCE REASON}, REASON one of TOO_LARGE, NOT_UTF8, MALFORMED (not XML), NOT_ENVELOPE, NO_CONTENT, DUPLICATE, NO_RPAD, NO_FROM, FROM_MISMATCH, NO_TO, TO_MISMATCH, BAD_TIME, TIME_SKEW, BAD_JID (wrap's or unwrap's own -to/-from), NO_NAMESPACE and FORBIDDEN (wrap's NODES), USAGE.

A package of its own beside tacky::xmpp (whose files read and write no XML), indexed by tacky/xmpp/pkgIndex.tcl; omemo.tcl requires it for OMEMO 2's payload.

Commands: `tacky::xmpp::sce::parse`, `tacky::xmpp::sce::serialize`, `tacky::xmpp::sce::unwrap`, `tacky::xmpp::sce::wrap`

## tacky::xmpp::otr (tacky/xmpp)

tacky::xmpp::otr: Off-the-Record Messaging, protocol version 3, with the Socialist Millionaires' Protocol -- the protocol only, in Tcl, over tacky::otr's objects, which hold every key and secret (the private exponents, the session keys, the commitment's r, SMP's exponents and the hashed secret: the crate tacky-otr, tacky-crypto's src/otr until 1.3). No XMPP, no I/O, no clock but the heartbeat's, no persistence: a caller feeds received bodies in and sends the bodies it gets back. The client's module (modules/otr.tcl) puts them in \<message/\> stanzas as XEP-0364 says. Section names in quotes are the OTR v3 specification's ("Off-the-Record Messaging Protocol version 3").

```
  ::tacky::xmpp::otr::new -key DSAHANDLE ?-tag N? ?-max N? ?-accept 0|1?
      -> a session (otrsN). -key is a tacky::otr::dsa_* handle, the
         caller's: the session uses it and never frees it. -tag our instance
         tag (0x100 or more; 0, the default, draws one). -max the longest
         body handed back (0: never fragment; else at least 64). -accept 0
         holds an offer (a query, a v3 whitespace tag, a D-H Commit) without
         answering it: `receive` reports it (offer 1) and `accept` answers
         it later; 1 (the default) answers at once, as libotr's
         OTRL_POLICY_ALLOW_V3 with WHITESPACE_START_AKE does.
  ::tacky::xmpp::otr::close S         every handle the session made is freed
                                       and wiped
  ::tacky::xmpp::otr::query S         -> "?OTRv3?", the query a user's "start"
                                       sends (a stale AKE is forgotten)
  ::tacky::xmpp::otr::start S         -> bodies: a D-H Commit, to begin the AKE
                                       without a query
  ::tacky::xmpp::otr::accept S        -> bodies: the held offer answered (a
                                       D-H Key for a held commit, else a D-H
                                       Commit); from then on offers are answered
  ::tacky::xmpp::otr::receive S BODY ?NOW?
      -> a dict, BODY anything that arrived (NOW the clock in seconds, for
         the heartbeat; default [clock seconds]):
         status   none (consumed: an AKE step, a heartbeat, a TLV-only
                  message, a dropped one), plaintext (`text` is for the
                  user), error (`text` says what: the peer's error
                  message, or ours, already in `send`), fragment (more are
                  expected)
         text     the plaintext, UTF-8 decoded (invalid sequences replaced)
         encrypted 1 when `text` came out of a Data Message
         send     the bodies to transmit, in order
         state    plaintext | encrypted | finished, after this body
         changed  1 when the state or the session's keys changed (a new AKE)
         ended    1 when the peer ended the session (TLV 1)
         offer    1 when an offer arrived that -accept 0 held
         smp      {} or a dict {event asked|progress|succeeded|failed|aborted
                  question Q}: asked wants `smp_respond`
         tlvs     the Data Message's TLVs, a list of {type value}
  ::tacky::xmpp::otr::send S TEXT ?TLVS?  -> bodies: one Data Message (or
         its fragments) with TEXT (UTF-8 encoded) and TLVS ({type value}
         pairs); an error unless encrypted -- this engine never puts a
         secret chat's text on the wire in clear
  ::tacky::xmpp::otr::heartbeat S     -> bodies: an empty Data Message
  ::tacky::xmpp::otr::disconnect S    -> bodies: TLV 1 when encrypted; the
         keys are forgotten and the state is plaintext
  ::tacky::xmpp::otr::smp_start S SECRET ?QUESTION? -> bodies: SMP message 1
         (TLV 2, or 7 with the question); a run under way is aborted first
  ::tacky::xmpp::otr::smp_respond S SECRET -> bodies: message 2, answering
         an `asked`; an error when nothing was asked
  ::tacky::xmpp::otr::smp_abort S     -> bodies: TLV 6
  ::tacky::xmpp::otr::state S         -> plaintext | encrypted | finished
  ::tacky::xmpp::otr::describe S      -> dict: state, auth (none |
         awaiting_dhkey | awaiting_revealsig | awaiting_sig), tag, their_tag,
         fingerprint (the peer's, 40 upper-case hex; "" before an AKE),
         ssid (16 hex; "" before), ssid_bold (first | second | ""), smp
         (expect1..expect4 | asked), smp_question (the peer's question
         while asked, "" otherwise), held (1 while an offer is held)
  ::tacky::xmpp::otr::hex BYTES       -> upper-case hex, a fingerprint's form
  ::tacky::xmpp::otr::is_otr BODY     -> 1 for a body the protocol owns: an
         encoded message, a fragment, a query, an error message
  ::tacky::xmpp::otr::whitespace_tag BODY -> {} or {offers3 0|1 text T}:
         a tagged plaintext's offer and the text with the tag taken out
```

Policy, fixed: only version 3. A query or tag that offers 2 without 3 gets no answer, an encoded message of another version is dropped, and no version-2 D-H Commit is answered ("?OTRv3?" is the only query sent). An error message is reported, never answered with a query. The instance tags ("Instance Tags"): a message whose receiver tag is neither 0 nor ours, or whose sender tag is below 0x100, is dropped; receiver 0 only for a D-H Commit. Fragments ("Fragmentation") are always reassembled, within 256 KiB and 4096 pieces; a non-fragment forgets what was gathered. MPIs of the AKE and the Data Messages must be in the minimum-length encoding. Old MAC keys are revealed in the next Data Message ("Revealing MAC Keys"). A heartbeat (an empty Data Message, IGNORE_UNREADABLE) goes out when a message arrives and nothing was sent for 60 seconds, as libotr does, so the keys rotate. TLV 8 (the extra symmetric key) is ignored.

Errors raise with -errorcode {OTR STATE ...} (not allowed now), {OTR ARG ...}; `receive` never raises on what the peer sent.

Commands: `tacky::xmpp::otr::accept`, `tacky::xmpp::otr::close`, `tacky::xmpp::otr::describe`, `tacky::xmpp::otr::disconnect`, `tacky::xmpp::otr::heartbeat`, `tacky::xmpp::otr::hex`, `tacky::xmpp::otr::is_otr`, `tacky::xmpp::otr::new`, `tacky::xmpp::otr::query`, `tacky::xmpp::otr::receive`, `tacky::xmpp::otr::send`, `tacky::xmpp::otr::smp_abort`, `tacky::xmpp::otr::smp_respond`, `tacky::xmpp::otr::smp_start`, `tacky::xmpp::otr::start`, `tacky::xmpp::otr::state`, `tacky::xmpp::otr::whitespace_tag`

## tacky::xmpp::mtproto (tacky/xmpp)

tacky::xmpp::mtproto: the end-to-end protocol of Telegram's secret chats (MTProto 2.0, core.telegram.org/api/end-to-end), the protocol only, in Tcl, over tacky::mtproto's commands (tacky-mtproto: the Diffie-Hellman checks and agreement, the key fingerprint, seal and open). No XMPP, no I/O, no clock but the NOW a caller passes, no persistence of its own: one chat's state is a dict the caller stores and hands back to every call, since a chat outlives the process. The client's module (modules/mtproto.tcl) relays the sealed `data` to the entity that serves the contact. Section names in quotes are Telegram's documentation's ("Sequence numbers", "Perfect Forward Secrecy").

```
  ::tacky::xmpp::mtproto::create -role creator|recipient -p P -g G
          ?-random R? ?-peer_value GA?
      -> a state dict, `state` requested (creator) or offered (recipient).
         P the 256-byte prime and G the generator of the DH config
         (checked: a safe prime, G's condition), R its 256 bytes of server
         entropy (none: zeros). Our exponent is drawn now: `g_a` in the
         state is OUR public value for either role (the creator's g_a, the
         recipient's g_b), `a` our exponent until the key exists.
         -peer_value, for a recipient, the offer's g_a, checked now.
  ::tacky::xmpp::mtproto::accept STATE G_A ?NOW?
      -> {state bodies}: the recipient's key from the creator's G_A; the
         caller answers with the state's `g_a` and `fp`; bodies holds the
         NotifyLayer service message. A refused G_A raises {MTPROTO DH}.
  ::tacky::xmpp::mtproto::established STATE G_B FP ?NOW?
      -> {state bodies}: the creator's key from the peer's G_B, its
         fingerprint checked against FP ({MTPROTO FINGERPRINT} when it
         differs, {MTPROTO DH} for a refused G_B); bodies the NotifyLayer.
  ::tacky::xmpp::mtproto::send STATE MSG
      -> {state data random_id seq_out}: MSG a decryptedMessage or
         decryptedMessageService dict (tl::encode's form) sealed under the
         current key. A missing random_id is drawn; a decryptedMessage
         without ttl gets the chat's, raised to a media's duration + 1.
         The constructors follow the layer written (below).
  ::tacky::xmpp::mtproto::receive STATE DATA ?NOW?
      -> {state items}, DATA what the peer sent (fingerprint, msg_key,
         ciphertext). Each item is a dict:
           kind      message | service | held | dropped | abort | send
           random_id the message's (message, service, dropped duplicate)
           seq_in    its out_seq_no
           msg       the decryptedMessage or decryptedMessageService dict,
                     older layers' shapes read as the current ones
           internal  1 for a service message the engine consumed (Resend,
                     NotifyLayer, the re-keying actions, Noop)
           send      the bodies to transmit now, in order (Resend
                     requests, AcceptKey, CommitKey, AbortKey, Noop,
                     NotifyLayer, a re-key's RequestKey, a resend's copies)
           reason    dropped: state key crypto parse unknown duplicate
                     random_bytes (a message that did not parse, or an
                     envelope with fewer than 15 random bytes, still
                     uses its seq number: parse, random_bytes)
                     ended; abort: seq gap resend dh fingerprint
         An abort leaves the state `ended`; the caller discards the chat.
  ::tacky::xmpp::mtproto::tick STATE NOW
      -> {state items}: the gap timer (120 s, then abort), our layer's
         rise (NotifyLayer), re-keying when due (items of kind send,
         reason layer | rekey)
  ::tacky::xmpp::mtproto::resend STATE START END
      -> {state datas}: our stored messages START..END (out_seq_no
         values) sealed again under the current key, as bodies;
         {MTPROTO RESEND} when one is no longer held
  ::tacky::xmpp::mtproto::set_ttl STATE SECONDS -> {state data random_id seq_out}
  ::tacky::xmpp::mtproto::delete STATE RANDOM_IDS -> {state data random_id seq_out}
  ::tacky::xmpp::mtproto::flush STATE -> {state data random_id seq_out}
      service messages: SetMessageTTL (also the chat's ttl from now),
      DeleteMessages, FlushHistory
  ::tacky::xmpp::mtproto::rekey STATE -> {state data random_id seq_out}
      a RequestKey now ({MTPROTO STATE} while an exchange is in flight)
  ::tacky::xmpp::mtproto::restore STATE
      -> the state as a stored blob gave it back, checked: one of this
         version (`v`, 1) with every key `create` makes is answered as it
         is (one with no `v` but every key is version 1's); anything else
         (not a dict, a key missing, a later version) fails closed: every
         key of a fresh state, the secrets empty, `state` ended and
         `reason` state, so `receive` drops what comes (never raises)
  ::tacky::xmpp::mtproto::describe STATE
      -> dict: state role layer (the layer written) peer_layer key_hash fp
         exchange use_in use_out seq_in seq_out ttl key_created reason
  ::tacky::xmpp::mtproto::key_hash KEY -> 36 bytes: SHA-1(KEY)[0..16] ||
         SHA-256(KEY)[0..20], the original key's, kept for the chat's life
  ::tacky::xmpp::mtproto::emoji KEY_HASH -> the five emoji of the key
  ::tacky::xmpp::mtproto::hex KEY_HASH -> the first 32 bytes as hex, four
         lines of eight, two groups of four
  ::tacky::xmpp::mtproto::tl::encode DICT -> TL bytes
  ::tacky::xmpp::mtproto::tl::decode BYTES -> a dict {_ NAME field value
         ...}; `flags` is kept as read; a `true` flag is 1 when set and
         absent when not; long as a signed decimal, bytes raw, string
         decoded from UTF-8, Vector a list. An unknown constructor where
         nothing follows it decodes as {_ unknown id N raw BYTES} (at the
         top, or a new media type ending a message); elsewhere, or past a
         bound (nesting 8, vectors 1024, strings 1 MiB), {MTPROTO PARSE}.
  ::tacky::xmpp::mtproto::tl::decodeLayer BYTES -> a decryptedMessageLayer
         as decode reads it, except that a `message` that does not decode
         (or leaves bytes over) is {_ unknown id N raw BYTES why parse}:
         the envelope's seq numbers are read whatever its message says.
         {MTPROTO PARSE} only for the envelope itself.
```

A body (each element of bodies, datas and an item's send) is a dict {data DATA random_id ID seq_out N service 0\|1}: `data` goes to the peer as Telegram's sendEncrypted\* data, through sendEncryptedService when `service` is 1.

The rules, from Telegram's documentation and Telegram for Android's SecretChatHelper where the documentation is silent:

```
  - x is 0 for the creator's messages and 8 for the other party's.
  - Layers: we announce 144 (NotifyLayer, at establishment and when ours
    rises); the peer's is 46 until it says; the layer written is
    min(ours, max(46, peer's)) and below 73 the layer-46 shapes are sent
    (decryptedMessage46, a document's int size, the old video attribute).
    A NotifyLayer only ever raises the peer's layer (as TDLib's and
    Telegram for Android's do), never aborts: Telegram for iOS and macOS
    (TelegramCore, ManagedSecretChatOutgoingOperations.swift) announce 46
    as their first message after accepting and 144 only once they have
    read ours, so refusing a low announcement killed every chat with them
    at its first message (2026-10-27). Below 46 the floor holds.
  - Sequence numbers: the creator sends out_seq_no 1, 3, 5 and in_seq_no
    0, 2, 4; the other 0, 2, 4 and 1, 3, 5. A wrong parity, an in_seq_no
    that falls or passes what we sent, aborts (`seq`). A message past the
    one expected is held (64 at most) and each hole asked for with one
    Resend; a 65th held message, or a hole open for 120 s, aborts (`gap`).
    A message that decrypts but does not parse uses its seq number and is
    dropped (`parse`), as is an envelope with under 15 random bytes. Below the expected:
    a duplicate, dropped, as is a repeated random_id (1024 remembered).
    The last 128 sent envelopes are kept for the peer's Resend; a range
    no longer kept aborts (`resend`).
  - Re-keying: when no exchange is in flight and 100 messages were sealed
    or 120 opened under the key, or it is a week old and sealed at least
    one; the larger exchange_id wins two crossing requests (equal: both
    dropped); a refused g_a or g_b, or a fingerprint that is not the
    key's, is answered with AbortKey, and the second failure in a row
    aborts (`dh`, `fingerprint`); the requester switches after sending
    CommitKey (Telegram for Android waits for the first message under the
    new key; either way the accepter can open what follows);
    the accepter on CommitKey (then Noop) or on the first message under
    the new key. The old key opens late messages until one under the new
    key arrived and no hole is open.
```

Errors raise with -errorcode {MTPROTO STATE ...} (not allowed now), {MTPROTO ARG ...}, {MTPROTO DH}, {MTPROTO FINGERPRINT}, {MTPROTO RESEND}, {MTPROTO PARSE} (tl::decode); `receive` never raises on what the peer sent.

The emoji table is Telegram for Android's EmojiData.emojiSecret (DrKLO/Telegram, TMessagesProj/src/main/java/org/telegram/messenger/EmojiData.java, "licensed under GNU GPL v. 2 or later", Copyright Nikolai Kudashov, 2013-2018), copied verbatim: its order and length are part of the function, so the five emoji match what the peer's app shows.

Commands: `tacky::xmpp::mtproto::accept`, `tacky::xmpp::mtproto::create`, `tacky::xmpp::mtproto::delete`, `tacky::xmpp::mtproto::describe`, `tacky::xmpp::mtproto::emoji`, `tacky::xmpp::mtproto::established`, `tacky::xmpp::mtproto::flush`, `tacky::xmpp::mtproto::hex`, `tacky::xmpp::mtproto::key_hash`, `tacky::xmpp::mtproto::receive`, `tacky::xmpp::mtproto::rekey`, `tacky::xmpp::mtproto::resend`, `tacky::xmpp::mtproto::restore`, `tacky::xmpp::mtproto::send`, `tacky::xmpp::mtproto::set_ttl`, `tacky::xmpp::mtproto::tick`, `tacky::xmpp::mtproto::tl::decode`, `tacky::xmpp::mtproto::tl::decodeLayer`, `tacky::xmpp::mtproto::tl::encode`

## tacky::xmpp::matrix (tacky/xmpp)

tacky::xmpp::matrix: the device side of Matrix's end-to-end encryption (spec.matrix.org v1.19, the client-server API's "End-to-End Encryption" module), the protocol only, in Tcl, over the Olm, Megolm, SAS and Ed25519 commands of the package tacky::olm (vodozemac, ext/olm) and tacky::crypto's digest. No XMPP, no I/O, no clock but the NOW a caller passes, no persistence of its own: what lasts is the caller's (the chat module, modules/matrix.tcl, keeps the Olm account, the sessions and the trust in the account's store) and a SAS verification is a dict handed back to every call. The twin of tacky::xmpp::mtproto.

JSON. Matrix signs canonical JSON (the spec's appendix: keys sorted by code point, no insignificant whitespace, integers only, UTF-8 with only the required escapes), so a value must keep its JSON type through a parse and a write. This package reads and writes JSON itself, as typed values: a pair {TAG VALUE}, TAG one of o (an object: a dict of key -\> typed value, in the order read), a (an array: a list of typed values), s (a string), n (a number, its text), b (true or false), z (null).

```
  ::tacky::xmpp::matrix::jparse TEXT -> a typed value, or {MATRIX PARSE why}
         for anything that is not one JSON value (nesting past 64 levels,
         a text past 1 MiB, a raw control character in a string, a lone
         surrogate escape read as U+FFFD as most parsers do)
  ::tacky::xmpp::matrix::jtext T     -> canonical JSON text; a number with
         a fraction or exponent, or past 2^53 - 1, is {MATRIX JSON number}
  ::tacky::xmpp::matrix::jget T ?KEY ...?  -> the typed value at that path
         of object keys, "" when absent
  ::tacky::xmpp::matrix::jval T ?KEY ...?  -> the text of the scalar there
         (a string's, a number's, true/false), "" when absent or no scalar
  ::tacky::xmpp::matrix::jhas T KEY ...    -> 1 when the path exists
  ::tacky::xmpp::matrix::jput T KEY ... V  -> T with V at the path, objects
         made on the way
  ::tacky::xmpp::matrix::jdel T KEY ...    -> T without the path
  ::tacky::xmpp::matrix::jobj ?KEY T ...?  ::tacky::xmpp::matrix::jarr ?T ...?
  ::tacky::xmpp::matrix::jstr S   ::tacky::xmpp::matrix::jint N
  ::tacky::xmpp::matrix::jbool B  -> typed values made
  ::tacky::xmpp::matrix::jkind T  -> object array string number bool null,
         "" for no typed value
  ::tacky::xmpp::matrix::jkeys T  -> an object's keys ({} for no object)
  ::tacky::xmpp::matrix::jlist T  -> an array's typed elements ({} else)
  ::tacky::xmpp::matrix::jplain T -> plain Tcl: an object a dict, an array
         a list, a scalar its text, null ""
```

Signing (signatures over the canonical text of the object without its `signatures` and `unsigned`):

```
  ::tacky::xmpp::matrix::canonical T -> those bytes (UTF-8)
  ::tacky::xmpp::matrix::sign_json ACC USER DEVICE T -> T with
         signatures.USER.ed25519:DEVICE added, signed by the Olm account ACC
  ::tacky::xmpp::matrix::verify_json T USER KEYID ED25519 -> 1 when
         signatures.USER.KEYID verifies under the base64 key ED25519, else 0
```

Device keys:

```
  ::tacky::xmpp::matrix::device_keys ACC USER DEVICE -> the DeviceKeys
         object (both algorithms, both keys), self-signed
  ::tacky::xmpp::matrix::check_device_keys T USER DEVICE
         -> {curve25519 B64 ed25519 B64}, or {MATRIX KEYS why}: user_id or
         device_id not the ones expected, a key missing or malformed, the
         self-signature not verifying
  ::tacky::xmpp::matrix::one_time_keys_json ACC USER DEVICE -> the object
         {"signed_curve25519:ID": KeyObject ...} of the account's
         unpublished one-time keys, each signed
  ::tacky::xmpp::matrix::fallback_key_json ACC USER DEVICE -> the same for
         the unpublished fallback key (with `fallback: true`), {o {}} when
         none
  ::tacky::xmpp::matrix::check_key_object T USER DEVICE ED25519 -> the
         one-time or fallback key a claim answered, its signature checked
         under the device's key, or {MATRIX KEYS why}
```

Cross-signing (three Ed25519 keys of the user, each kept as its 32-byte seed, base64 in the dict):

```
  ::tacky::xmpp::matrix::xsign_new -> {master SEED self SEED user SEED}
  ::tacky::xmpp::matrix::xsign_keys XS -> {master B64 self B64 user B64},
         the public keys
  ::tacky::xmpp::matrix::xsign_public XS USER -> {master T self T user T}:
         the CrossSigningKey objects, self-signing and user-signing signed by
         the master key
  ::tacky::xmpp::matrix::sign_device_keys XS USER T -> the DeviceKeys T
         signed by the self-signing key as well
  ::tacky::xmpp::matrix::sign_master XS USER THEIR_MASTER -> their master
         key signed by our user-signing key (kept locally, never federated)
  ::tacky::xmpp::matrix::check_csk T USER USAGE -> the key's public key, or
         {MATRIX KEYS why} (user_id, usage, the one key)
  ::tacky::xmpp::matrix::check_chain MASTER SELF DEVICE_KEYS USER
         -> {verified_by ssk master B64 self B64} when the device keys are
         signed by the self-signing key and that by the master key, else {}
```

Olm (to-device, m.olm.v1.curve25519-aes-sha2):

```
  ::tacky::xmpp::matrix::olm_wrap SENDER OUR_ED TO THEIR_ED TYPE CONTENT
         -> the plaintext's JSON text: {type, content, sender, recipient,
         recipient_keys {ed25519}, keys {ed25519}}; CONTENT typed
  ::tacky::xmpp::matrix::olm_check PLAIN EVENT_SENDER THEIR_ED OUR_MXID OUR_ED
         -> the plaintext as a typed object once the spec's checks hold, or
         {MATRIX OLM_CHECK which}, which one of parse sender keys recipient
         recipient_keys type
  ::tacky::xmpp::matrix::olm_event OUR_CURVE THEIR_CURVE TYPE BODY -> the
         m.room.encrypted content of one Olm message
  ::tacky::xmpp::matrix::olm_body CONTENT OUR_CURVE -> {sender_key K type 0|1
         body B} of an m.room.encrypted to-device content, or {MATRIX OLM why}
```

Megolm (room events, m.megolm.v1.aes-sha2):

```
  ::tacky::xmpp::matrix::megolm_wrap ROOM TYPE CONTENT -> plaintext JSON text
  ::tacky::xmpp::matrix::megolm_check PLAIN ROOM -> the typed plaintext, or
         {MATRIX MEGOLM_CHECK parse|room|type}
  ::tacky::xmpp::matrix::megolm_event OUR_CURVE DEVICE SESSION CT -> content
  ::tacky::xmpp::matrix::megolm_body CONTENT -> {session_id S ciphertext C
         sender_key K device_id D}, or {MATRIX MEGOLM why}
  ::tacky::xmpp::matrix::room_key ROOM SESSION KEY -> m.room_key content
  ::tacky::xmpp::matrix::forwarded_room_key ROOM SESSION EXPORTED SENDER_KEY
         SENDER_ED ?CHAIN? -> m.forwarded_room_key content
  ::tacky::xmpp::matrix::room_key_request ACTION REQUEST_ID DEVICE ?ROOM
         SESSION SENDER_KEY? -> m.room_key_request content
  ::tacky::xmpp::matrix::withheld ROOM SESSION SENDER_KEY CODE ?REASON?
         -> m.room_key.withheld content
  ::tacky::xmpp::matrix::needs_rotation STATE NOW PERIOD_MS PERIOD_MSGS
         -> why an outbound session is due for rotation (age, count,
         members) or "": STATE a dict {created MS count N members_changed 0|1}
```

Media (an EncryptedFile, the spec's "Sending encrypted attachments": AES-256-CTR under a 32-byte key and a 16-byte IV whose low 64 bits are zero, the SHA-256 of the ciphertext beside it; and the m.image, m.video, m.audio and m.file contents):

```
  ::tacky::xmpp::matrix::encrypt_file BYTES -> {ciphertext BYTES file T}, T
         the EncryptedFile without its url (a fresh key, k base64url
         unpadded; iv 8 random bytes and 8 zero ones; hashes.sha256; v2):
         the caller uploads the ciphertext and sets url on T
  ::tacky::xmpp::matrix::encrypted_file MXC KEY IV SHA256 -> T, the
         EncryptedFile of those raw bytes as encrypt_file writes it, with
         url MXC unless MXC is "": what media_parse gives, made whole again
  ::tacky::xmpp::matrix::decrypt_file T BYTES -> the plaintext; the hash is
         checked first, in constant time: {MATRIX FILE_HASH} when it does
         not match; {MATRIX FILE_KEY} for hashes.sha256 missing, v not
         v2, alg not A256CTR, kty not oct, k not 32 bytes (base64 of
         either alphabet, padded or not), iv not 16 bytes
  ::tacky::xmpp::matrix::media_url MXC ?T? -> the attachment URL a row
         carries: MXC for plain media, else
         MXC#<hex iv (32)><hex key (64)><hex sha256 (64)>, lower case;
         {MATRIX MEDIA mxc} for no mxc://<server-name>/<media-id>,
         {MATRIX FILE_KEY} as decrypt_file has it
  ::tacky::xmpp::matrix::media_parse URL -> {mxc MXC key BYTES iv BYTES
         sha256 BYTES} (the three "" for plain media), or "" for what is no
         such URL (no mxc, a fragment not 160 hex digits)
  ::tacky::xmpp::matrix::media_content KIND NAME MIME SIZE W H DURATION SRC
         ?THUMB? ?CAPTION? -> the content: msgtype m.image, m.video or
         m.audio for that KIND, for KIND file by MIME's type (image/,
         video/, audio/), else m.file; body and filename NAME, or with a
         CAPTION (spec v1.10, MSC2530) body the caption and filename NAME;
         url when SRC is an mxc, file when SRC is an EncryptedFile T with
         its url; info {mimetype size, w h duration (ms) when above 0};
         THUMB a dict {src MXC|T w h mime size} ("" for none) ->
         info.thumbnail_url or thumbnail_file and thumbnail_info.
         {MATRIX MEDIA src} for a SRC that is neither
  ::tacky::xmpp::matrix::media_of CONTENT -> {kind name mime size width
         height duration url thumb_url caption} of an m.image, m.video,
         m.audio or m.file content with url or a well-formed file (url and
         thumb_url as media_url gives them, thumb_url "" without one; name
         filename, else body; caption the body when a filename is there
         and the body is another text, else ""; the numbers "" when
         absent), "" for any other content
  ::tacky::xmpp::matrix::sticker_content NAME MIME SIZE W H SRC -> an
         m.sticker event's content: body NAME, info {mimetype size w h},
         url (an mxc SRC) or file (an EncryptedFile T); {MATRIX MEDIA src}
  ::tacky::xmpp::matrix::sticker_of CONTENT -> media_of's dict (kind
         image, caption "") of an m.sticker content, "" when it has no
         well-formed url or file
  ::tacky::xmpp::matrix::location_content GEO BODY ?DESCRIPTION? -> an
         m.location content: body BODY, geo_uri GEO (an RFC 5870 geo: URI)
         and MSC3488's org.matrix.msc3488.location {uri, description}
  ::tacky::xmpp::matrix::location_of CONTENT -> {lat lon accuracy
         description} of an m.location content (MSC3488's uri first, else
         geo_uri; WGS84 only, accuracy the u= metres or ""), "" for one
         with no valid point
```

SAS verification (m.sas.v1, both roles, to-device or in a room):

```
  ::tacky::xmpp::matrix::sas new ROLE TRANSPORT TXN US THEM NOW -> a state:
         ROLE requester|responder, TRANSPORT to_device|room, US and THEM
         dicts {user U device D}, THEM's device "" while unknown (a room
         request), TXN the transaction id (to-device) or the request's
         event id (room; set as the state's `txn` once known), NOW ms
  Every step answers {state S out OUT}: OUT the events to send, in order,
  each {TYPE CONTENT}, CONTENT typed with the transaction_id (to-device) or
  the m.relates_to m.reference (room) in it:
  ::tacky::xmpp::matrix::sas request S     our request (requester)
  ::tacky::xmpp::matrix::sas ready S       our ready (responder)
  ::tacky::xmpp::matrix::sas start S       our start (either side, after ready)
  ::tacky::xmpp::matrix::sas accept S THEIR_START   we accept their start
  ::tacky::xmpp::matrix::sas key S THEIR_KEY        their ephemeral key in;
         after it both keys are known: the state's `emoji` (seven indices
         into the 64-emoji table) and `decimal` (three numbers)
  ::tacky::xmpp::matrix::sas mac S OURKEYS THEIRKEYS   the user says the
         emoji match: our .mac over OURKEYS {keyid b64 ...}; THEIRKEYS the
         keys we hold for the peer, which their .mac is checked against
  ::tacky::xmpp::matrix::sas check_mac S THEIRS     their .mac content
         checked: the state's `verified` the key ids it proved, or a cancel
         m.key_mismatch
  ::tacky::xmpp::matrix::sas cancel S CODE ?REASON?
  ::tacky::xmpp::matrix::sas receive S TYPE CONTENT NOW   one event of the
         peer's, any of them, driving the steps above; a step out of order
         cancels m.unexpected_message
  ::tacky::xmpp::matrix::sas tick S NOW    ten minutes after `new`, unless
         done: a cancel m.timeout
  ::tacky::xmpp::matrix::sas describe S -> {stage emoji decimal verified code
         reason by}; stage new requested ready started keys mac done cancelled
  ::tacky::xmpp::matrix::sas free S       the SAS handle let go
```

Ids:

```
  ::tacky::xmpp::matrix::device_id -> ten upper-case letters
  ::tacky::xmpp::matrix::txn_id -> a random transaction id
  ::tacky::xmpp::matrix::b64 BYTES -> unpadded base64
  ::tacky::xmpp::matrix::unb64 TEXT -> bytes, padded or not, or {MATRIX PARSE base64}
```

Errors raise with -errorcode {MATRIX \<WHAT\> ...}; nothing a peer sends is run through eval.

Commands: `tacky::xmpp::matrix::b64`, `tacky::xmpp::matrix::canonical`, `tacky::xmpp::matrix::check_chain`, `tacky::xmpp::matrix::check_csk`, `tacky::xmpp::matrix::check_device_keys`, `tacky::xmpp::matrix::check_key_object`, `tacky::xmpp::matrix::decrypt_file`, `tacky::xmpp::matrix::device_id`, `tacky::xmpp::matrix::device_keys`, `tacky::xmpp::matrix::encrypt_file`, `tacky::xmpp::matrix::encrypted_file`, `tacky::xmpp::matrix::fallback_key_json`, `tacky::xmpp::matrix::forwarded_room_key`, `tacky::xmpp::matrix::jarr`, `tacky::xmpp::matrix::jbool`, `tacky::xmpp::matrix::jdel`, `tacky::xmpp::matrix::jget`, `tacky::xmpp::matrix::jhas`, `tacky::xmpp::matrix::jint`, `tacky::xmpp::matrix::jkeys`, `tacky::xmpp::matrix::jkind`, `tacky::xmpp::matrix::jlist`, `tacky::xmpp::matrix::jobj`, `tacky::xmpp::matrix::jparse`, `tacky::xmpp::matrix::jplain`, `tacky::xmpp::matrix::jput`, `tacky::xmpp::matrix::jstr`, `tacky::xmpp::matrix::jtext`, `tacky::xmpp::matrix::jval`, `tacky::xmpp::matrix::location_content`, `tacky::xmpp::matrix::location_of`, `tacky::xmpp::matrix::media_content`, `tacky::xmpp::matrix::media_of`, `tacky::xmpp::matrix::media_parse`, `tacky::xmpp::matrix::media_url`, `tacky::xmpp::matrix::megolm_body`, `tacky::xmpp::matrix::megolm_check`, `tacky::xmpp::matrix::megolm_event`, `tacky::xmpp::matrix::megolm_wrap`, `tacky::xmpp::matrix::needs_rotation`, `tacky::xmpp::matrix::olm_body`, `tacky::xmpp::matrix::olm_check`, `tacky::xmpp::matrix::olm_event`, `tacky::xmpp::matrix::olm_wrap`, `tacky::xmpp::matrix::one_time_keys_json`, `tacky::xmpp::matrix::room_key`, `tacky::xmpp::matrix::room_key_request`, `tacky::xmpp::matrix::sas`, `tacky::xmpp::matrix::sas::accept`, `tacky::xmpp::matrix::sas::cancel`, `tacky::xmpp::matrix::sas::check_mac`, `tacky::xmpp::matrix::sas::describe`, `tacky::xmpp::matrix::sas::free`, `tacky::xmpp::matrix::sas::key`, `tacky::xmpp::matrix::sas::mac`, `tacky::xmpp::matrix::sas::new`, `tacky::xmpp::matrix::sas::ready`, `tacky::xmpp::matrix::sas::receive`, `tacky::xmpp::matrix::sas::request`, `tacky::xmpp::matrix::sas::start`, `tacky::xmpp::matrix::sas::tick`, `tacky::xmpp::matrix::sign_device_keys`, `tacky::xmpp::matrix::sign_json`, `tacky::xmpp::matrix::sign_master`, `tacky::xmpp::matrix::sticker_content`, `tacky::xmpp::matrix::sticker_of`, `tacky::xmpp::matrix::txn_id`, `tacky::xmpp::matrix::unb64`, `tacky::xmpp::matrix::verify_json`, `tacky::xmpp::matrix::withheld`, `tacky::xmpp::matrix::xsign_keys`, `tacky::xmpp::matrix::xsign_new`, `tacky::xmpp::matrix::xsign_public`

## tacky::xmpp::session (tacky/xmpp/session)

connection.tcl's `conn` and `bareconn` talk to `::tacky::xmpp::session` alone, and
keep doing so. The commands and the event dicts are those the Rust session
answered to, field for field (connection.tcl's header of the seam, and
tests/client/mock_session.tcl); the namespace was `::tacky::session` until
2026-10-07, and only its name changed:

    tacky::xmpp::session::open -command CB            -> handle (tackysessionN)
    tacky::xmpp::session::configure H ?-option value ...?
    tacky::xmpp::session::connect H | close H | destroy H
    tacky::xmpp::session::send H NODE | withdraw H ID ?TO? -> N | handled H N | durable H | durable_all
    tacky::xmpp::session::suspend H | network_changed H       -> 0|1
    tacky::xmpp::session::active H 0|1 | online H 0|1          (online -> 0|1)
    tacky::xmpp::session::console H 0|1 -> backlog | console_ring H COUNT ?BYTES?
    tacky::xmpp::session::console_backlog H -> list of {dir xml bytes ts}
    tacky::xmpp::session::status H -> dict state connected ready sm_enabled encrypted
                                     resumable csi unacked pending durable_h attempt
                                     retry_in_ms last_error last_heard_ms slept link {..}
    tacky::xmpp::session::fast_token_stored H TOKEN
    tacky::xmpp::session::finishing SCRIPT

`destroy` lets a polite close already under way finish first (the core's
`tacky::core::stream finish`: what was queued and the footer written, the
server's footer read, so the server has read ours, waited for until shortly
before the bound, and the TLS close_notify written), blocking
`CLOSE_WAIT_MS` (1000) at most, then cuts; a stream nobody closed is cut at
once. Inside `finishing SCRIPT` every destroy shares one such deadline, so a
host quitting with several accounts closes them all and then destroys them
within `CLOSE_WAIT_MS` in all (tacky_type's destructor does). The bound sits
under the embed API's own (tacky_destroy's TACKY_REAP_MS, 2 s; tackyd's stop,
15 s), which the stores' close must fit in too.

    CB is called as {*}CB H EVENT, EVENT one of
      {type state state S}
      {type ready jid J resumed 0|1 features {..} inline {..} rejoins {NODE ..}}
      {type features features {..}}   the server's own, after Ready
      {type stanza h N node NODE}
      {type acked stanzas {NODE ..} ops {..}}
      {type refused node NODE op OP too_large 0|1 text T condition C}
      {type conn_error reason R condition C retry_in_ms N}
      {type disconnected reason R condition C}
      {type auth_error reason R condition C relink 0|1}
      {type log level L text T}
      {type fast_token token T mechanism M expiry E}
      {type fast_token_rejected condition C token T}
      {type fast_token_used count N token T}
      {type oauth_discovery url U scope S}
      {type oauth_token_rejected condition C}
      {type certificate_untrusted host H reason R sha256 S subject S issuer I
            not_before N not_after N detail D}
      {type console dir in|out xml X bytes N ts T}

`close` (a host's sign-out, `account disable`) and a resume the server
refuses drop the resume id, never the unacknowledged queue: what the server
may not have had -- a message above all -- goes out again on the next fresh
session, as a message is never dropped. Not all of it: not the presence the
old session broadcast, nor a request the old stream had answered, nor a
room's join on a client stream: the joins are held and handed up as the
ready event's `rejoins` (oldest first; a leave queued after a join to the
same room takes it back and is replayed), for the room module to judge
(muc.tcl OnFreshStream), since the fresh session joins its rooms itself
and a second join has the room replay its history once more (sm.tcl
FreshReplay). A room's message (groupchat, to the room) goes up there too,
after the joins, for the room module to write once the session is an
occupant again: a server may bind the fresh session a new resource, and a
room refuses a message from a non-occupant. Nor a request the host
withdrew (`withdraw H ID ?TO?`: its iq timeout answered the caller, so the
server is not to get it later), which comes off the pending and the
unacknowledged queue alike.

The `-option`s of `configure` are the ones the Rust session's settings took
(ext/core/tackycore.c's SettingsCmd until 2026-10-07), with the same names,
defaults and words for what is wrong; the session reads them from its own dict
now. tests/tcl/test_session.tcl is the contract suite: green on the Rust session
before, green on this one after. `-core` is accepted and ignored by `open`, and
`core_open` and `core_close` are no-op stubs in connection.tcl, for one release.
Two words are the Tcl session's own: `-mode component` needs `-port` (no
fallback to 5222), and `-ping-to DOMAIN` (default "": the keepalive's ping
goes to `-domain`) names where the XEP-0199 ping goes; a component stream,
whose `-domain` is its own, is pinged only when it is set, the ping carries
`from` = `-domain`, and only an answer from DOMAIN counts. `-sm 0` (default
1) asks for no XEP-0198 even when the server offers it: no `<enable/>` and
no `<resume/>`, on either path. `-iap` (XEP-0509 Initial Authentication
Pipelining, iap.tcl) and `-happy-eyeballs` (XEP-0495, eyeballs.tcl) are
booleans, 0 by default: `-happy-eyeballs 1` has the core race each SRV
priority's targets, and `-iap 1` sends a redial's SASL2 `<authenticate/>`
with the stream open where an earlier stream advertised a config version
(both since 1.2.0).

Commands: `tacky::xmpp::session::active`, `tacky::xmpp::session::close`, `tacky::xmpp::session::configure`, `tacky::xmpp::session::connect`, `tacky::xmpp::session::console`, `tacky::xmpp::session::console_backlog`, `tacky::xmpp::session::console_ring`, `tacky::xmpp::session::destroy`, `tacky::xmpp::session::durable`, `tacky::xmpp::session::durable_all`, `tacky::xmpp::session::fast_token_stored`, `tacky::xmpp::session::finishing`, `tacky::xmpp::session::handled`, `tacky::xmpp::session::network_changed`, `tacky::xmpp::session::online`, `tacky::xmpp::session::open`, `tacky::xmpp::session::send`, `tacky::xmpp::session::status`, `tacky::xmpp::session::suspend`, `tacky::xmpp::session::withdraw`

## tacky::xmpp::component (tacky/xmpp/component)

### component.tcl

component.tcl - `tacky::xmpp::component`, an XEP-0114 component host over one `tacky::xmpp::session` (README.md beside this file is the contract).

The session does the dial, the SHA-1 handshake, the namespace swap, reconnects and the keepalive (-mode component, -ping-to the server). This file is what a component adds: the handle and its events, `send` with the default `from` and the no-spoofing rule, the iq router (requests and their answers matched by id, then checked against the entity asked, with timeouts, handlers by type and payload namespace, service-unavailable for the rest, the error rule for handlers that fail or throw), the addressing check on every inbound request, the refusals that stop the redials (a wrong secret; a conflict after three redials of its own), and the timers of every file of the package, so that destroy leaves none of the handle behind (a stream that is up is closed politely, its session kept for the close's grace).

Each handle has an entity (entity.tcl): the object the shared XEP modules of tacky/xmpp/modules/ take as `-client`, so a module file serves a client and a component alike. The parts beside this file (disco.tcl, bob.tcl, adhoc.tcl, whichever exist) load the modules they wire into the entity from their `New H` and give the ensemble its subcommand from their `Cmd H ..` (README.md: Calls across files). An iq handler, the host's or a module's, fails by the one rule of tacky/xmpp/fail.tcl.

Events and request callbacks are queued and delivered from the event loop, never from inside the call that caused them, as the session's are.

### README: Public commands

    tacky::xmpp::component new -domain D -secret S -host HOST -command CB
        ?-port 5347? ?-server SERVER? ?-name "Human name"? ?-reconnect 1?
        ?-connect-timeout MS? ?-backoff {MS ..}? ?-ping-interval MS?
        ?-ack-timeout MS? ?-request-timeout 30000? ?-session-timeout 600000?
        ?-max-sessions 1000? ?-max-sessions-per-jid 10? ?-defer-timeout 30000?
            -> H (tackycomponentN)
    tacky::xmpp::component connect H      dial; nothing while connecting or connected
    tacky::xmpp::component close H        polite close, no reconnect; `disconnected` follows
    tacky::xmpp::component destroy H      polite close if up, cancel every timer, forget H
    tacky::xmpp::component status H       -> dict state connected ready domain server attempt
                                       retry_in_ms last_error link pending requests sessions
    tacky::xmpp::component send H NODE    a message, presence or iq
    tacky::xmpp::component request H NODE -command CB ?-timeout MS?    -> the id
    tacky::xmpp::component reply H REQUEST ?PAYLOAD?
    tacky::xmpp::component error H REQUEST CONDITION ?-type T? ?-text T? ?-app NODE?
    tacky::xmpp::component handle H iq get|set NS CMD | unhandle H iq get|set NS
    tacky::xmpp::component handle H message CMD | handle H presence CMD
    tacky::xmpp::component unhandle H message | unhandle H presence
    tacky::xmpp::component fail CONDITION ?-type T? ?-text TEXT? ?-app NODE?
    tacky::xmpp::component disco H ...    (disco.tcl, when loaded)
    tacky::xmpp::component adhoc H ...    (adhoc.tcl, when loaded)

- `new` checks its options and creates the session with `-mode component
  -domain D -password S -host HOST -port PORT -username {} -resource {}
  -autoreconnect R -ping-to SERVER` and the timing options passed through;
  a word the session refuses (`-port`, `-backoff`, `-ping-interval` ...) is
  its error, in its words. Required: `-domain` (a bare domain), `-secret`,
  `-host`, `-command`. `-server` is the server's domain, by default `-domain`
  with its leftmost label removed (component.example.local ->
  example.local); a `-domain` with no dot needs `-server` ("-server is
  required when -domain has no parent").
- `connect` reads the session's own state, not the last `state` event:
  a `close` and a `connect` in one call stack dial again. A connect also
  cancels a conflict's redial (Events) and starts its count over.
- `close` emits `disconnected` and then `state disconnected` at once (not
  when the session's queued event arrives), and a second close emits
  nothing.
- `destroy` of a component whose stream is up (state `connected`) closes
  it politely, the footer written, and keeps the session for the
  session's grace for that close (`tacky::xmpp::session`'s DYING_MS, 3 s)
  before destroying it; H is gone at once and nothing of H is left in
  `after info`, the session's own timers and component.tcl's `Reap` of it
  being the only ones until the grace is over. Any other destroy drops
  the session at once.
- `send`: NODE is a node dict (`j message ...`, no `-ns` needed). It must
  carry a `to` (a stanza with none is refused: Prosody answers it with
  bad-request and ejabberd ends the stream with improper-addressing). A
  missing `from` becomes D; a `from` of D or `local@D`, with or without a
  resource, is kept; any other `from` is an error (a component may not
  spoof). Queued while not ready, like the session's send.
- `request`: NODE is an iq get or set with a `to`; its id is minted (16
  random bytes, hex) when it has none. CB is called once as `{*}CB DICT`:
  `{ok 1 node N}` for a result; `{ok 0 condition C type T text TXT node N}`
  for an error stanza; `{ok 0 condition timeout type wait text "no answer in
  MS ms" node ""}` after `-timeout` (default `-request-timeout`);
  `{ok 0 condition disconnected type cancel text REASON node ""}` when the
  stream ends, or the host closes, with it pending (`destroy` drops pending
  callbacks unanswered: the handle is gone). An answer
  counts only when its id and its `from` match: `from` must be the entity
  asked (prepared JIDs compared), except that a request to the server (its
  `to` the server domain) may be answered with no `from` or the server's.
- `reply`: an iq result for REQUEST (an inbound iq get/set node): to := its
  from, from := its to, the same id; PAYLOAD a child node or "".
- `error`: an iq error for REQUEST (RFC 6120 8.3), `<error type=T>` with the
  condition in `urn:ietf:params:xml:ns:xmpp-stanzas`, the optional `<text/>`
  and the application condition node `-app`. The default type is the RFC's
  for the condition (component.tcl's `Conditions`); a condition outside RFC
  6120 8.3.3 is a Tcl error.
- `handle H iq TYPE NS CMD`: the handler for iq TYPE whose payload (the one
  child element) is in NS; called as `{*}CMD H REQUEST`. It answers with
  `reply`, `error` or `fail`, now or later. One handler per (TYPE, NS); a
  second `handle` replaces it. `handle H message CMD` and `presence CMD`:
  `{*}CMD H NODE`; without one the stanza comes as an event.

### README: Events

    {type state state connecting|connected|waiting|disconnected}
    {type ready domain D}
    {type message node N}                 when no message handler is registered
    {type presence node N}                when no presence handler is registered
    {type error reason R condition C retry_in_ms N fatal 0|1}
    {type disconnected reason R condition C}
    {type log level error|warn|info|debug text T}

Events are queued and delivered from the event loop, never from inside the
call that caused them, so a callback may call any command of the package.
An error in CB goes to `interp bgerror`, and delivery goes on.

A transport failure is `error` with `fatal 0` and the session's
`retry_in_ms` while `-reconnect` is 1 (the default; a component is a
daemon), then `state waiting`; with `-reconnect 0` it is `disconnected`.

`fatal 1` means the module stopped retrying on its own, because the server
refused the component: a `<stream:error/>` of not-authorized or
host-unknown while the stream was not ready (the handshake), improper-
addressing before the first ready, or a fourth conflict in a row. The
module then closes the session (no redial) and emits `error ... fatal 1`
once, then `disconnected` with the same reason and condition, then `state
disconnected`. `connect` starts over.

`conflict` (a stream error, which the session reports as `auth_error` and
does not redial) is often the server still holding this component's own
old stream: a daemon restarted before the server noticed the dead one. So
under `-reconnect 1` the module redials it itself, under `-backoff` (its
first wait for the first conflict, the next for the next), three times in
a row: each is `error ... fatal 0` with `retry_in_ms`, then `state
waiting`. A ready stream starts the count over; the fourth conflict in a
row is fatal. Under `-reconnect 0` a conflict is fatal at once.

### README: Service discovery

    tacky::xmpp::component disco H identity CATEGORY TYPE ?-name N? ?-lang L? ?-node NODE?
    tacky::xmpp::component disco H feature VAR ?VAR ..? ?-node NODE?
    tacky::xmpp::component disco H form FORMDICT ?-node NODE?     XEP-0128
    tacky::xmpp::component disco H items LIST|CMD ?-node NODE?
    tacky::xmpp::component disco H entity CMD
    tacky::xmpp::component disco H forget ?-node NODE?

- disco#info answers a node's identities sorted by category, type, lang and
  name (`-lang` is written as `xml:lang`, as caps.tcl writes its own),
  its features sorted and unique, and each form through
  `::tacky::forms::offer` as a result form. A node nobody registered is
  item-not-found; disco#items on the root with nothing registered is an
  empty list.
- `form`: FORMDICT is offered (as a result) once at registration, and one
  `::tacky::forms::offer` cannot write is refused there as an ARG error
  ("form: FORMDICT cannot be offered: ..."), so a bad form never turns
  the node's (or the root's) disco#info into internal-server-error.
- **The root** (D with no node) always lists the features
  `http://jabber.org/protocol/disco#info` and `disco#items`, and while no
  identity is registered there it carries `category component type
  generic`, named by new's `-name` (no name attribute without one). Any
  identity registered on the root replaces that default. Other nodes and
  the entity callback's answers get neither.
- `items`: LIST is `{{jid J ?name N? ?node X?} ..}`: empty, or every element
  a dict whose keys are among jid, name and node, with a non-empty jid.
  Anything else is CMD, a command prefix called `{*}CMD H FROM NODE -> LIST`
  (FROM the prepared bare JID), which may `fail`. The shape test is a
  security rule: a LIST misread as a prefix would be run with the
  requester's data as arguments.
- `entity`: a disco request to anything but D itself (user@D, D/res) goes to
  `{*}CMD H info|items TO NODE FROM`; for info it returns a dict
  `{identities {..} features {..} forms {..}}` in which any key may be left
  out (empty), and an identity's name and lang too; for items a LIST. It may
  `fail`. Without an entity callback those requests are item-not-found.
- The disco module is loaded when the handle is made (disco.tcl's New;
  `disco::EnsureRoutes` only makes sure of it): every entity answers
  disco#info, so a component whose host registers nothing
  answers with the default identity and the two disco features.

### README: Ad-hoc commands

    tacky::xmpp::component adhoc H command NODE -name NAME -command CMD
        ?-allow CMD? ?-at CMD? ?-features {VAR ..}?
    tacky::xmpp::component adhoc H forget NODE
    tacky::xmpp::component adhoc H items FROM TO                          -> LIST
    tacky::xmpp::component adhoc H resume TICKET STAGE                    -> 1|0
    tacky::xmpp::component adhoc H fail TICKET CONDITION ?-type T? ?-text T? ?-app NODE?  -> 1|0

CMD is called once per stage, `{*}CMD H REQ -> STAGE`:

    REQ   {node N sessionid S action execute|next|prev|complete|cancel
           from JID to JID first 0|1 form FORMDICT|"" values {var {v ..} ..}
           state X ticket T}
    STAGE {status executing|completed|canceled|deferred actions {next prev complete ..}
           default ACTION form FORMDICT|"" notes {{type info|warn|error text T} ..}
           data {CID ..} state X}

- **Where a command lives.** Without `-at`, a command lives at D alone (D
  with or without a resource). With `-at`, `{*}AT H FROM NODE TO -> 0|1`
  (FROM and TO prepared bare JIDs, TO the address the request went to)
  decides each address, D included: a gateway offers commands on the
  entities it serves (a room `room@D`: leave, invite link, mute) and keeps
  them off D. A request to an address the command does not live at is
  `item-not-found`, as for an unknown node, before `-allow` is asked; an
  `-at` that throws or answers no boolean denies, logged at warn. REQ's
  `to` is the request's `to` as it came (the timeout's REQ included), and a
  session is bound to its address as to its requester: continued at
  another address it is `bad-request` with `<bad-sessionid/>`. The
  commands node at D lists the commands living at D; another address's
  commands node reaches the entity callback (disco), which answers it with
  `adhoc H items FROM TO`: `{{jid TO name N node X} ..}`, the commands
  living at TO that FROM's `-allow` admits, `jid` TO as given.
- A `<command/>` iq set with no sessionid is a fresh run (`first 1`), gated
  by the command's own registration and `-allow` (`{*}CMD H FROM NODE ->
  0|1`, FROM the prepared bare JID, default allows everyone; a denial
  answers `forbidden`). With a sessionid it must name a live session of the
  same requester on the same node. One of that requester's on that node
  that has ended (completed, canceled or timed out; remembered for
  `-session-timeout` ms, at most `-max-sessions` of them) is `not-allowed`
  with `<session-expired/>`; anything else is `bad-request` with
  `<bad-sessionid/>` (XEP-0050 4.6). An unknown node is `item-not-found`.
  `action` (default `execute`) outside the five XEP-0050 actions is
  `bad-request` with `<malformed-action/>` (not understood); a first
  request with anything but `execute` or `cancel`, or a continuation with
  an action the last stage did not list, is `bad-request` with
  `<bad-action/>` (not accepted now). Within a session `execute` is the
  last stage's default action (XEP-0050 3.4: `<actions execute=DEFAULT/>`
  names it), and CMD hears that action. An `-allow` that throws or answers
  no boolean denies, logged at warn, and the commands list still shows the
  others.
- `cancel` always reaches CMD, whatever the last stage allowed (even a
  fresh one with no session yet: REQ's `first 1`, `sessionid ""`); the
  reply's status is forced to `canceled` regardless of what CMD returns,
  without any form or data STAGE carries (STAGE's notes go out; no canceled reply,
  a resumed one included, carries a form), and the session, if any, is
  gone after.
- `state` is opaque to the module, kept per session and handed back with
  the next REQ exactly as the previous STAGE set it (`""` on a fresh
  `execute`). A STAGE's `actions` while `executing`, if given, is drawn
  from `{next prev complete}` (never `execute`, never `cancel`: both are
  implicit; `execute` among the actions, or as the default of real
  actions, is refused as a STAGE the wire cannot carry, below); left empty or out entirely, it is XEP-0050 3.4's single-stage
  command, `{execute}` with default `execute` for what the module checks
  the next action against, and no `<actions/>` element goes on the wire at
  all (the client half's own default, read back the same way). A session
  open past `-session-timeout` ms of silence calls CMD with `action
  cancel` and `timeout 1` in REQ so it can clean up, and sends nothing; a
  fresh `execute` past `-max-sessions` live sessions in all, or past
  `-max-sessions-per-jid` live sessions of the same requester (its
  prepared bare JID, any resource), is `resource-constraint`; a fresh run
  deferred and not answered yet counts as a session for both (`status`'s
  `sessions` still counts live sessions only).
- The reply is `<command xmlns='http://jabber.org/protocol/commands'
  node=N sessionid=S status=..>` with `<actions execute=DEFAULT>` (only
  when STAGE named real actions), one `<note type=..>` per STAGE note, and
  STAGE's form through `::tacky::forms::offer` (never `serialize`, the
  client's submit writer), then one XEP-0231 `<data xmlns='urn:xmpp:bob'/>`
  per cid of STAGE's `data`, in order: blobs the host put with
  `tacky::xmpp::component bob H put TYPE BYTES ?-max-age S?` (which returns
  the cid), so the bytes a form field's XEP-0221 media names travel with
  it. A cid the bob part does not serve is the host's bug (a Tcl error,
  internal-server-error), checked before any session opens or moves. The session id is 16 random bytes, hex
  (`tacky::crypto::random`), minted once per session (a fresh run) and
  kept for every stage of it.
  Validating a submitted form against `forms::validate` is CMD's own
  choice, not the module's: a command may accept a partial form on `prev`.
  A STAGE the wire cannot carry (an unknown status or action, `execute`
  among the actions or as their default, a default it does not list, a note type outside info/warn/error, a form that is not a
  form dict: one with `fields`, or a result built by hand with only
  `reported` and `items`) is the host's bug: a Tcl error, so internal-server-error under
  the error rule, the reason only in a `log error` event. REQ's `from` is
  the requester's JID as it came (the full JID), the timeout's REQ included;
  only `-allow` and the session binding use the prepared bare JID.
- **Deferred stages.** A CMD that cannot answer at once (it waits on
  another process, a network call) returns `{status deferred}` and answers
  later with `adhoc H resume TICKET STAGE`, TICKET being REQ's `ticket` (32
  hex characters, minted per request; a `cancel` REQ has none and cannot be
  deferred). Until then the request is open: nothing is sent.
  - `resume` does what returning STAGE would have done (the session opened,
    moved on or closed, its timer restarted, the reply sent) and returns 1;
    it returns 0, sending nothing, for a ticket that is unknown, already
    answered, cancelled or timed out. A STAGE the wire cannot carry, or one
    deferred again, answers the request internal-server-error and is a Tcl
    error, as from CMD.
  - `fail TICKET CONDITION ..` answers the request with that iq error, as
    `fail` from CMD would have, and returns 1 (0 as for resume). A condition
    outside RFC 6120 8.3.3 is a Tcl error that leaves the ticket open.
  - A ticket not answered within `-defer-timeout` ms (default 30000, under
    common client iq timeouts) is answered remote-server-timeout (type
    wait) and logged at warn.
  - While a continuing session has a ticket open it is busy: its
    `-session-timeout` is suspended; any action but `cancel` on it is
    bad-request and CMD is not called; `cancel` reaches CMD as always,
    after the open request is answered `canceled`. A session whose ticket
    is failed or timed out stays at its last stage, and a fresh run's
    makes no session.
  - `destroy` drops open tickets unanswered, like pending requests.
  - A deferred stage meets every rule above: a resumed STAGE is checked as
    one CMD returns (`execute` among its actions refused), a session a
    resumed STAGE ends (completed, canceled) or that a busy `cancel` ends
    is remembered for `<session-expired/>`, a timed-out ticket leaves its
    session to its own `-session-timeout` (and that to session-expired),
    and open fresh tickets count against `-max-sessions` and
    `-max-sessions-per-jid`.
- Disco: the commands node (`http://jabber.org/protocol/commands`) gets
  identity `automation`/`command-list`, its own feature, and `disco#items`
  with one entry per command the requester's `-allow` admits (`jid` the
  component's domain, `name` and `node` as registered); the component's
  root gets the commands feature; each command's own node gets identity
  `automation`/`command-node` and features (its own `-features` plus the
  commands namespace and `jabber:x:data`) -- all added the first time a
  command (or, for the commands node and the root, the first command of
  any) is registered, through the disco module (above), and removed the
  same way once `forget` leaves none.
  Registering a command again under its node replaces its `-features`.

Commands: `tacky::xmpp::component`

## tacky::xmpp::directory (tacky/xmpp/directory)

directory.tcl - `tacky::xmpp::directory`, the people directory: an XEP-0114 component (tacky::xmpp::component) that finds a person's address by name, phone number or personal code, over a SQLite file of its own in which people list themselves (opt-in) and an admin imports a registry. README.md beside this file says what goes over the wire, what is kept and how to run it; `tackyd directory` runs it (tacky/programs/directory.tcl).

The store (store.tcl):

```
  tacky::xmpp::directory::open PATH ?-country-code CC?          -> S
      open (or make) the file; CC, digits, is the country code a number
      written without one is taken to be in
  tacky::xmpp::directory::close S
  tacky::xmpp::directory::phone TEXT ?CC?                       -> +DIGITS
      a phone number as it is kept and matched; an error when it is none
  tacky::xmpp::directory::search S {name N phone P code C}      -> {{jid J name N} ..}
      at most 30 rows; every criterion given must hold; none given answers none
  tacky::xmpp::directory::entry S JID                           -> dict | ""
      {jid name phone code provisioned phone_provisioned listed_at}
  tacky::xmpp::directory::listing S JID {name N phone P code C}
          ?-self-phone 1? ?-self-code 1?
      JID lists itself (replacing what it listed before); a phone or code
      the registry gave another JID is a conflict, and with 0 a person
      lists no phone (code) but the registry's; a refusal is the iq
      failure rule's error (fail.tcl): bad-request, conflict or
      not-allowed
  tacky::xmpp::directory::unlist S JID
  tacky::xmpp::directory::import S CHANNEL                      -> {imported N}
      the registry's CSV (jid,name,phone,code), provisioned, all or nothing
```

The service (service.tcl), on a handle of tacky::xmpp::component:

```
  tacky::xmpp::directory::serve H S ?-rate 30? ?-domain-rate 90?
          ?-global-rate 300? ?-local-only 1? ?-min-name 2?
          ?-self-phone 1? ?-self-code 1? ?-name People?
      disco (directory/user), jabber:iq:search, the listing iq
      (urn:tacky:directory:0) and the ad-hoc commands list and unlist;
      searches a minute per searcher, per searcher's domain and in all (0:
      unbounded), only the server's own users searching, the fewest
      letters of a name's longest word, and whether people list their
      own phone and code (listing's options)
  tacky::xmpp::directory::unserve H
  tacky::xmpp::directory::status H   -> {searches N limited N listings N unlistings N}
```

The program (`tackyd directory ...`):

```
  tacky::xmpp::directory::main ARGV  -> exit status (run serves until killed)
```

Commands: `tacky::xmpp::directory::close`, `tacky::xmpp::directory::entry`, `tacky::xmpp::directory::import`, `tacky::xmpp::directory::listing`, `tacky::xmpp::directory::main`, `tacky::xmpp::directory::open`, `tacky::xmpp::directory::phone`, `tacky::xmpp::directory::search`, `tacky::xmpp::directory::serve`, `tacky::xmpp::directory::status`, `tacky::xmpp::directory::unlist`, `tacky::xmpp::directory::unserve`

## tacky::http (tacky/http)

### http.tcl

http.tcl - the package `tacky::http`: HTTP/1.1 in Tcl, spoken over a socket `tacky::core::net::socket::connect` dials and, for an https URL, over the channel a TLS library wraps around it (the handle's `-tls`, by default `tacky::core::net::tls::import`, rustls). The client of the builtin transfer backend (tacky/xmpp/modules/transfer.tcl) and of any Tcl program. This file is the package: its public commands, the handle API's four and the errors; the other files of tacky/http/ hold one concern each (README.md has the map). It is not a general HTTP client: one request per connection, `Connection: close`, no keep-alive, no compression, no proxies, no cookies, HTTP/1.1 only; GET, PUT and POST.

The handle API:

```
  tacky::http::open ?-command CMD? ?-tls CMD?          -> HANDLE
      A handle: a command to hear its transfers' events and the TLS plug
      its https dials use. -command is required (the usage error says
      so); -tls defaults to tacky::core::net::tls::import. An unknown
      option is ARG.
  tacky::http::start HANDLE SPEC                       -> ""
      Starts one transfer. SPEC is a dict: id method url ?path type body
      headers timeout_ms max_bytes ca_file tls_overrides
      redirect_allowed proxy? (spec.tcl documents each key and every
      refusal).
      Nothing is delivered from inside this call, not even the refusal of
      a URL: the work begins on the event loop. A spec that is wrong in
      shape is refused here, with ARG or a plain Tcl error; an id still
      running on the handle is ARG.
  tacky::http::cancel HANDLE ID                        -> ""
      Ends transfer ID at once with error `cancelled`, delivered as any
      other done; an unknown or finished ID is nothing.
  tacky::http::close HANDLE                            -> ""
      Cuts every transfer of the handle and forgets it: nothing more is
      delivered for it, queued events included.
  tacky::http::bulk                                    -> N
      How many transfers of every handle are moving a file's bytes now
      (a file body going up, a body coming down into a file): what the
      XMPP sessions ask before they judge a probe's silence.
```

HANDLE is a name (https1, https2, ...), never reused. An unknown or closed handle is BAD_HANDLE for start, cancel and close.

Events reach CMD as `{*}CMD HANDLE EVENTS`, from the event loop, EVENTS a list of dicts, oldest first:

```
  {type progress id ID received N total N}
      a few a second at most (PROGRESS_MS), and always at the end; total
      is 0 while unknown. An upload's progress counts the request body,
      a download's the response body.
  {type done id ID status N error TEXT body TEXT url URL ?certificate C? ?retry_after S?}
      exactly once per started transfer, last. A completed exchange has
      `status` its HTTP code (any code: the caller judges it) and `error`
      empty; anything else has `status` 0 and `error` the reason
      (`cancelled`, `timeout`, `too large`, or the words of the step that
      failed). `body` is the answer of a memory transfer, as UTF-8 text;
      `url` the URL that answered (the spec's, or the last redirect's),
      empty on an error. `certificate` rides only on the done of a
      transfer whose certificate the TLS refused: the refused leaf's
      report as tacky::core::net::tls::status gives it (host reason sha256
      subject issuer not_before not_after detail). `retry_after` rides
      on a 429 or 503 whose Retry-After says when to ask again: whole
      seconds from now (an HTTP-date counted down), a day at most.
```

An error in CMD is the event loop's background error; delivery goes on.

The one-call verbs (verbs.tcl), over one process-wide handle opened on first use:

```
  tacky::http::get URL ?-path FILE? ?OPTIONS? -command CB                -> ID
  tacky::http::post URL (-body TEXT | -path FILE) ?-type MIME? ?OPTIONS? -command CB -> ID
  tacky::http::put URL (-body TEXT | -path FILE) ?-type MIME? ?OPTIONS? -command CB  -> ID
  tacky::http::cancel ID

  OPTIONS: -headers {NAME VALUE ..} -timeout-ms MS -max-bytes N
           -ca-file PEM -tls-overrides LIST -proxy P -progress CB
```

CB is called once as `{*}CB DONE`, DONE the done dict above (a download to a file with `path` added); -progress as `{*}CB {received N total N}`. IDs are https-1, https-2, ...

The TLS plug. For an https URL the dialled socket is handed to the handle's -tls command as `{*}CMD CHAN -servername HOST ?-cafile PEM? ?-pin SHA256? ?-ignore-until EPOCH? ?-ignore-sha256 SHA256?` (from the tls_overrides entry of the host being dialled), which answers the channel to speak HTTP/1.1 over from then on: CHAN itself, with TLS stacked in place, as tacky::core::net::tls::import does, or a new channel. A channel tacky::core::net::tls knows has its handshake driven here, so a refusal is reported with its reason and its certificate; any other plug's channel is taken as ready and does its handshake inside the first reads and writes. A plug that raises ends the transfer with "https: MESSAGE". Over a tacky::core::net::tls channel whose certificate passed only by the user's exception (`-ignore-sha256` until `-ignore-until`, the one leaf the user was shown, unverified; a pin does not count), a request that would send a credential (an Authorization, Proxy-Authorization or Cookie header, or a text body carrying an OAuth secret) ends with "the server's certificate is accepted only by an exception; no credential is sent over it" before any of it goes out, as the XMPP session keeps to channel-bound mechanisms on such a stream (connect.tcl).

Plain http goes only to this machine (127.0.0.0/8, ::1, localhost): any other host, by the spec's URL or a redirect's, ends the transfer with "plain http only to this machine: URL", never dialled (url.tcl).

Loading. `package require tacky::http` loads no C: the C extension `tacky::core` (the socket and the default TLS) is required at the first dial, so a build without sockets (the browser worker) loads the package and fails every transfer cleanly, as a done error, never a hang.

Errors raise with -errorcode {TACKY tacky::http \<code\> \<NAME\>}: ARG (1) for a refused spec or option, BAD_HANDLE (-1) for an unknown handle. A spec that is not a dict, a count that is not an integer and headers that are not a dict are plain Tcl errors. Wrong argument counts are {TCL WRONGARGS}.

History: this library is the rewrite (2026-10-08) of the engine tacky/core/net/http.tcl (`tacky::core::net::http::*`, and before that day's renames tacky::core::net::https, tacky::net::https, tacky::https, tacky::https::request and lib/http's tacky::http), with its behaviour pinned by tests/client/test_https.tcl. Its errorcode was {TACKY tacky::core::net::http \<code\> \<NAME\>} until then.

### README: Concurrency

One handle runs any number of transfers at once, each on its own socket and
its own TLS channel, and nothing serialises them. Every step of a transfer
is a callback of the event loop (the dial's answer, a `fileevent`, an
`fcopy -command`, an `after`) that does a bounded piece of work and
returns; nothing in the library blocks, waits or spins:

- A step moves at most `CHUNK` bytes, 64 KiB: one read of the socket, one
  write of a text body, one `fcopy -size` of a file body or of a body going
  to a file. A turn of the event loop costs each busy transfer that much
  work and the TLS records for it, whatever the number of transfers.
- Sockets are non-blocking; the only blocking channels are the body and
  sink files on the local disk.
- The library never calls `vwait`, `update` or a bare `after MS`.
- Two costs are paid at once rather than in chunks: a text body is
  converted to UTF-8 when the transfer begins (send large bodies as files),
  and a memory answer, a mebibyte at most, is converted when it ends.
- The first TLS channel of a process loads the platform's root certificates
  inside `tacky::core::net::tls::import`, once.

`bulk` answers how many transfers are moving a file's bytes at the moment.
The XMPP sessions of the same process ask it before they give up a stream
whose probe went unanswered: a probe sent while an upload fills a phone's
uplink waits behind the upload's bytes, and the grace of an idle link
(a second) dropped the stream again and again for as long as it ran.

What a host or a caller must not do: block the event loop. The handle's
command, a verb's callbacks, a `redirect_allowed` rule and the TLS plug all
run inside the loop that drives every transfer of every handle; they must
return promptly and must never `vwait` or `update`, or every transfer waits
with them. tests/http/test_http_parallel.tcl holds the library to this:
several downloads and uploads of a few MiB at once, plain and TLS, under a
heartbeat that fails the suite when the loop is ever kept for 50 ms.

Commands: `tacky::http::bulk`, `tacky::http::cancel`, `tacky::http::close`, `tacky::http::get`, `tacky::http::open`, `tacky::http::post`, `tacky::http::put`, `tacky::http::start`

## tacky::core::storage (tacky/core)

storage.tcl - the package `tacky::core::storage`, Tacky's local store: `tacky_store` over the sqlite3 Tcl package. It was `tacky::storage` (tacky/storage/) until 2026-10-07, and the file tackystorage.tcl before that.

One SQLite (SQLCipher) file per store, opened, keyed and checked here; the modules hold a `tacky_store` and call typed methods, or run their own SQL through `$store db` (messagestore, backup). A write is a list of ops -- Tcl dicts built by the `::tacky::core::storage::op_*` procs -- applied in one transaction by `submit`; the sqlite3 package commits before returning, so durability is the connection's business (`$conn durable`, LOCALSTORE.md §4), not this file's.

Layering:

```
  sqlite3               the Tcl package over the SQLCipher amalgamation
                        (ext/sqlite3)
  tacky::core::storage  this file: the schema, one method per read, one arm
                        per op; no JSON, no base64
  backend modules       business logic, no storage vocabulary
```

The ops, each -\> one op dict for `$store submit`:

```
  ::tacky::core::storage::op_app_put MODULE KEY VALUE        app-wide state, VALUE bytes
  ::tacky::core::storage::op_app_delete MODULE KEY
  ::tacky::core::storage::op_module_put ACCOUNT MODULE KEY VALUE    an account's, bytes
  ::tacky::core::storage::op_module_put_text ACCOUNT MODULE KEY TEXT  the same, as UTF-8
  ::tacky::core::storage::op_module_delete ACCOUNT MODULE KEY
  ::tacky::core::storage::op_otr_key_put ACCOUNT KEY CREATED   the account's OTR
      key on this device (otr_key: the private format, a timestamp)
  ::tacky::core::storage::op_otr_fingerprint_put ACCOUNT PEER FP TRUST FIRST LAST
      one peer fingerprint's row (otr_fingerprint), replaced whole
  ::tacky::core::storage::op_mtproto_chat_put ACCOUNT CHAT FIELDS
      an MTProto secret chat's row (mtproto_chat), replaced whole; FIELDS a
      dict of chat_id peer access_hash role owner state created state_blob
  ::tacky::core::storage::op_mtproto_chat_delete ACCOUNT CHAT
      the chat's row and its files' rows
  ::tacky::core::storage::op_mtproto_file_put ACCOUNT FIELDS
      one file reference of a secret chat (mtproto_file), replaced whole
  ::tacky::core::storage::op_mtproto_files_delete ACCOUNT CHAT
      every file reference of a secret chat (its keys and IVs)
  ::tacky::core::storage::op_account_settings ACCOUNT ?-resource R? ?-password P?
      ?-host H? ?-port N? ?-tls T? ?-enabled B? ?-fast_token T? ?-oauth_token T? ..
                                                 only the fields given change
  ::tacky::core::storage::op_account_remove ACCOUNT
  ::tacky::core::storage::op_roster_put ACCOUNT BARE ?-name N? ?-subscription S?
      ?-ask A? ?-groups LIST? ?-approved B?
  ::tacky::core::storage::op_roster_remove ACCOUNT BARE
  ::tacky::core::storage::op_roster_clear ACCOUNT
  ::tacky::core::storage::op_roster_version ACCOUNT VERSION
  ::tacky::core::storage::op_pep_put ACCOUNT PUBLISHER NODE ITEM PAYLOAD ?AT_MS?
  ::tacky::core::storage::op_pep_remove ACCOUNT PUBLISHER NODE ITEM
  ::tacky::core::storage::op_pep_clear ACCOUNT PUBLISHER NODE
```

Bytes cross as Tcl byte arrays and are bound as BLOBs by name (`@value`), so a value that has grown a string representation on the way still lands as the bytes it is; the tables are STRICT and would refuse text in a BLOB column otherwise.

Errors carry -errorcode {TACKY tacky::core::storage \<code\> \<NAME\>} ({TACKY tacky::storage ...} and before that {ATCL tackystorage ...} until 2026-10-07), the shape the C extension this replaces used, so `[lindex $::errorCode 3] eq "WRONG_KEY"` in the callers keeps working.

```
  ::tacky::core::storage::new_message_id DB   a fresh chat_message.id, made
                                              with DB's randomness
  ::tacky::core::storage::prepare_jids DB     every JID of DB's rows in its
                                              prepared form (MigrateJids),
                                              whether or not it was done
  ::tacky::core::storage::fail NAME MESSAGE   raise with that errorcode, NAME
                                              one of ARG OPEN WRONG_KEY CORRUPT
                                              SCHEMA BACKEND NOT_FOUND
                                              DUPLICATE_ACCOUNT CLOSED
```

Commands: `tacky::core::storage::fail`, `tacky::core::storage::new_message_id`, `tacky::core::storage::op_account_remove`, `tacky::core::storage::op_account_settings`, `tacky::core::storage::op_app_delete`, `tacky::core::storage::op_app_put`, `tacky::core::storage::op_module_delete`, `tacky::core::storage::op_module_put`, `tacky::core::storage::op_module_put_text`, `tacky::core::storage::op_mtproto_chat_delete`, `tacky::core::storage::op_mtproto_chat_put`, `tacky::core::storage::op_mtproto_file_put`, `tacky::core::storage::op_mtproto_files_delete`, `tacky::core::storage::op_otr_fingerprint_put`, `tacky::core::storage::op_otr_key_put`, `tacky::core::storage::op_pep_clear`, `tacky::core::storage::op_pep_put`, `tacky::core::storage::op_pep_remove`, `tacky::core::storage::op_roster_clear`, `tacky::core::storage::op_roster_put`, `tacky::core::storage::op_roster_remove`, `tacky::core::storage::op_roster_version`, `tacky::core::storage::prepare_jids`

## tacky::core::keyring (tacky/core)

keyring.tcl - the package `tacky::core::keyring`, the typed Tcl layer over the keyring's native commands, which the core extension `tacky::core` carries (ext/core/keyring.c; docs/LOCALSTORE.md §3): the \<store\>.keys file, Argon2id, XChaCha20-Poly1305 and random bytes, as procedures with dicts in and out and byte arrays for bytes. The native side has one command per call of the typed C ABI (tacky_keyring\_\*, ::tacky::core::keyring::native::\<method\>); this layer checks the arguments in its own words and gives the results their shape. Until 2026-10-08 the native side was one call, `call METHOD JSON -> JSON`, and this file built and parsed the JSON.

```
  ::tacky::core::keyring::exists PATH                     -> 0|1
  ::tacky::core::keyring::new PATH SECRET                 -> dek (32 bytes); the file is written
  ::tacky::core::keyring::info PATH                       -> {slots {..} hardware {..} autolock N pending_rekey 0|1}
  ::tacky::core::keyring::unwrap PATH SECRET              -> {dek DEK autolock_verified 0|1}, or WRONG_SECRET
  ::tacky::core::keyring::set_slot PATH SECRET DEK
  ::tacky::core::keyring::clear_slot PATH SLOT ?DEK?      (refuses the last slot)
  ::tacky::core::keyring::set_autolock PATH SECONDS ?DEK?
  ::tacky::core::keyring::set_pending_rekey PATH BOOL
  ::tacky::core::keyring::delete PATH
  ::tacky::core::keyring::argon2id TEXT SALT M T P        -> 32 bytes (M in KiB; SALT >= 8 bytes)
  ::tacky::core::keyring::seal KEY NONCE AAD PLAIN        -> bytes (key 32, nonce 24)
  ::tacky::core::keyring::open KEY NONCE AAD SEALED       -> bytes, or TAMPERED
  ::tacky::core::keyring::random N                        -> N bytes
```

A SECRET is a dict {kind passphrase\|pin\|device\|pin_device secret TEXT device BYTES}: `secret` is the text of the passphrase or pin kinds, `device` the 32 bytes a device kind mixes in (a `device` secret has no text). SLOT is passphrase, pin or device (`pin_device` is the pin slot with a device key, as the crate spells it).

The autolock policy (tacky-keyring's module docs). `unwrap` answers `autolock_verified`: 1 when the delay in effect is the one last set with the key, 0 when it was edited in the file, set while locked, changed by a slot deleted from the file, or carried over from a format 1 keyring. A DEK given to `set_autolock` vouches for the delay it sets, and one given to `clear_slot` keeps a vouched delay vouched for when removing the pin slot changes it; without one, either reads as unvouched at the next unlock. Until 2026-10-08 `unwrap` answered the DEK alone, and neither took a DEK (audit of 2026-10-08, S1).

Every argument named as bytes above is a Tcl byte array. Text -- a path, a secret's passphrase or pin, argon2id's TEXT -- is a Tcl string and crosses as UTF-8, the way the crate derives from it.

Errors are the extension's: -errorcode {TACKY tacky::core::keyring::native \<code\> \<NAME\>}, NAME one of ARG IO WRONG_SECRET TAMPERED PANIC OTHER, so a caller does

```
    if {[lindex $::errorCode 3] eq "WRONG_SECRET"} ...
```

The argument checks done here raise ARG the same way.

Package `tacky::core::keyring`: this file, its commands ::tacky::core::keyring::\*, indexed by tacky/core/pkgIndex.tcl. It requires `tacky::core`, the extension that registers the native commands (in a checkout \_build/ext/core/, inside the archive its static Init). Until 2026-10-07 this was the package `tacky::keyring` (tacky/keyring/) over its own extension `tacky::keyring::native` (ext/keyring, tackykeyring.so), and before that the layer's commands were ::tackykeyring::\* beside the extension's own, which was the package `tackykeyring` with the errorcode {ATCL tackykeyring ...}.

Commands: `tacky::core::keyring::argon2id`, `tacky::core::keyring::clear_slot`, `tacky::core::keyring::delete`, `tacky::core::keyring::exists`, `tacky::core::keyring::info`, `tacky::core::keyring::new`, `tacky::core::keyring::open`, `tacky::core::keyring::random`, `tacky::core::keyring::seal`, `tacky::core::keyring::set_autolock`, `tacky::core::keyring::set_pending_rekey`, `tacky::core::keyring::set_slot`, `tacky::core::keyring::unwrap`

## tacky::core::build (tacky/core)

build.tcl - the package `tacky::core::build`: what this build of libtacky carries, as the modules ask it and `library version` answers it (since 1.3.0). The end-to-end encryption protocols are build options (protocols.mk's WITH_OMEMO, WITH_OLM, WITH_OTR, WITH_MTPROTO and WITH_MATRIXRTC): one left out has no crate and no binding in the build, and the modules over it answer as a client without it would.

```
  ::tacky::core::build::known           -> {omemo olm otr mtproto matrixrtc}, every
                                           protocol a build may carry, in this order
  ::tacky::core::build::protocols       -> the ones this build carries, in that order
  ::tacky::core::build::has PROTOCOL    -> 0|1
  ::tacky::core::build::binding PROTOCOL -> its binding's package (tacky::omemo, ...)
  ::tacky::core::build::refuse WHAT PROTOCOL
                                        raises "WHAT: this build has no <name> ..."
                                        with errorcode {TACKY NOT_BUILT PROTOCOL}
```

libtacky.a says which (embed/tacky.c sets ::tacky::core::build::compiled from what it was compiled with, before anything loads). A Tcl program over the shared extensions in \_build/ext/ (the suites, tclsh) has no such word: there a protocol is built when its binding loads, which a build without it leaves out of \_build/ext/ (deps.mk prune-off-exts).

Commands: `tacky::core::build::binding`, `tacky::core::build::has`, `tacky::core::build::known`, `tacky::core::build::protocols`, `tacky::core::build::refuse`

## tacky::media (tacky/media)

The backend-neutral media API: the one boundary tacky_calls, tacky_audio and tacky_video talk to. Two in-process backends, one per build, both tacky-media's under the one binding ext/media (tacky/media/media_native.tcl): `webrtc` (libtackymedia_webrtc.so over libwebrtc, wherever libwebrtc is bundled) or `datachannel` (libtackymedia, libdatachannel + rtc-ma + rtc-mv, for a build without it). `host` (media owned by the embedding app) and `remote` (the browser page's) plug in the same way. The media library's C ABI, tacky-media/include/tacky_media.h, is this file's contract in C.

Shape is RTCPeerConnection's: peer connections, tracks, local/remote descriptions, candidates, state. Every command is asynchronous - none returns a value the caller needs. The caller names the peer connections it creates and the tracks it adds; the backend names the tracks the peer adds. Only strings and dicts cross the boundary, so the same conversation carries over JSON, JNI, JS and Objective-C.

Events for a pc go to the -command it was created with, one dict each. Every dict carries `pc` and `type`:

```
  localDescription  sdp <s> sdpType offer|answer
  iceCandidate      candidate <c> mid <m>
  gatheringState    state new|inprogress|complete
  connectionState   state new|connecting|connected|disconnected|failed|closed
  track             track <handle> kind audio|video mid <m>
  videoChannel      track <h> direction incoming|preview mid <m> channel <desc>
  deviceFallback    kind capture|playback|camera id <requested> reason <t>
  deviceLost        kind capture|playback|camera id <open> reason <t>
  error             op <command> reason <text> fatal 0|1
```

An event may be delivered before the command that caused it returns, so re-check your own state after every call. `error` with fatal 1 means the pc is unusable; fatal 0 is advisory and the call goes on.

A video channel descriptor is opaque to the caller and always carries a `kind`: {kind stream name \<n\>} for a backend writing an rtc-mv frame stream, {kind host id \<i\>} for one rendering in the embedding app. Open takes -frame-dir, the directory frame streams listen in.

Device ids are opaque strings from enumerate\*, and a stored preference outlives the backend that produced it. A backend asked for an id it does not know opens its default instead and reports `deviceFallback`; it never fails a call over a stale preference. An audio side no device can serve is an advisory `error op attachAudio kind capture|playback fatal 0`; the pc stays usable and setAudioDevice for that kind opens it. A device that stops by itself mid-call (a headset unplugged) is `deviceLost`, its id "" for the default; the side stays attached and silent until setAudioDevice for that kind brings it back. A camera unplugged mid-call is `deviceLost` of kind camera (datachannel); the sender stays attached, sending nothing, until setVideoDevice opens one.

Capabilities (`tacky::media capabilities` -\> flag -\> 0\|1) let callers skip what a backend cannot do:

```
  audioDevices  enumerate and select capture / playback devices
  audioVolume   per-kind gain
  cameras       enumerate cameras
  videoDevice   select and hot-swap the camera
  videoChannel  video arrives as a channel descriptor
  autoAnswer    setRemoteDescription(offer) also generates the answer, so
                the callee must not call setLocalDescription itself
  sdpSanitize   local SDP needs extmap / transport-cc stripped before it
                goes on the wire
  trickleIce    candidates arrive one at a time as iceCandidate events
  sharedCapture one microphone and one camera can feed several peer
                connections at once (a mesh group call). webrtc opens one
                camera for the process, held while any sender or preview
                uses it, and declares 1, as do the page and the app, which
                own their devices; datachannel shares one capture of each
                camera among every pc's sender since 1.2.0 (rtc-mv's
                camshare) and declares 1 too; a backend that leaves it 0
                sends a group call's camera to one leg
  preview       openPreview works: the camera shows as a self-view with
                no pc (a group call's, which outlives every leg), on the
                one camera every pc's sender shares (so it comes with
                sharedCapture)
  audioCalls    the backend can carry an audio call: a sendrecv audio
                track to and from the peer
  videoCalls    and a video one
  iceRestart    a pc that is up takes new ICE credentials: either side may
                set a new offer, and the caller applies the peer's answer
                to it (webrtc); without it (datachannel: libjuice has no
                ICE restart) the caller does not try
  restartIce    a caller may start a restart itself: setLocalDescription
                -type offer -ice-restart 1 sets an offer under new ICE
                credentials (the host app's restartIce(), opened with
                -ice-restart 1); without it a call only follows the peer's
  renegotiate   a pc that is up renegotiates (since 1.2.0): it may
                report a new local offer mid-call (a video content added
                or stopped: the page's own, or a video track added and
                setLocalDescription -type offer asked on webrtc), takes a
                remote offer that adds or rejects an m-section and answers
                it, and takes a remote answer with an m-section rejected
                (port 0), letting that m-section's camera and stream go;
                what a call's content-add, content-accept, content-reject
                and content-remove need (calls.tcl, "Renegotiation").
                remote and webrtc declare it. Without it a peer's
                content-add is rejected
  screenCapture the video device id `screen` is a screen the user picks
                (since 1.2.0): attachVideoSender -device-id screen
                and setVideoDevice -id screen share it on the same sender,
                a camera's id goes back; its end by itself (the picker
                cancelled, the share stopped from the system) is
                deviceLost kind camera id screen. webrtc on desktop Linux
                declares it (xdg-desktop-portal and PipeWire, loaded when
                first asked for: a system without them answers an error
                event then)
  dataBackpressure  incoming data-channel messages wait in the backend
                and the peer is held back by flow control, so nothing is
                lost however slowly the caller takes them (datachannel);
                without it (webrtc) the backend queues up to 16 MiB not
                yet delivered and closes the channel past that, so the
                caller takes them at the pace of the wire, as the event
                loop does
  multiReceive  every remote track of a pc is a `track` event (an SFU's
                subscriber pc carries many), and attachVideoReceiver
                takes each video one, a stream each (webrtc)
  recvonlyOffer a remote offer's line the peer only sends on gets no
                track of ours and is answered recvonly, without an error;
                audio lines renegotiate as video ones do (webrtc)
  sendonly      addTrack -direction sendonly|recvonly is the line's (webrtc)
                The host app and the page declare these three as they
                announce them (opened with -sfu-caps naming them, since
                1.3.0); unsaid, 0
  frameTransform  every encoded frame of a pc passes through a transform
                the caller sets (setFrameTransform, since 1.3.0): a C
                function and its context, tacky-media's frame transform
                ABI 1.6, called before packetisation and after reassembly.
                The host app and the page declare it when their stack
                lets them call it per frame (opened with -frame-e2ee
                naming transform)
  frameCryptor  the backend's own stack encrypts and decrypts frames in
                LiveKit's frame E2EE format (since 1.3.0: the host app's
                RTCFrameCryptor, the page's e2ee worker), keyed by the
                caller: openKeyRing, setFrameKey, setFrameCryptor below.
                Host and page only (-frame-e2ee naming cryptor). A caller
                with both uses frameTransform, which keeps the keys in
                the library
```

Commands:

```
  tacky::media register <name> <cmdprefix>   ;# a backend offers itself
  tacky::media loader <name> <probe> <load>  ;# a backend compiled in but not
                                             ;# registered until loaded (webrtc)
  tacky::media available                     -> list of registered names
  tacky::media backends                      -> dict name -> open|available|loadable:
                                             ;# every backend compiled into this build
  tacky::media open <name> ?-opt val ...?    ;# throws if it will not start
  tacky::media init -backend <b> ?-requested <r>? ?-options {name {-opt v ...} ...}?
                                             ;# open b (loading it first when
                                             ;# it is a loader's); -> the name
                                             ;# opened. r is what the embedder
                                             ;# named (auto), for `status`
  tacky::media unavailable <requested> <reason>
                                             ;# no backend: close the open one
                                             ;# and record why for `status`
                                             ;# (backend "", the reason), what
                                             ;# a backend that will not open
                                             ;# at startup leaves
  tacky::media status                        -> dict backend requested fallback reason
  tacky::media backend                       -> open backend's name, "" if none
  tacky::media capabilities                  -> dict of flag -> 0|1
  tacky::media capability <flag>             -> 0|1
  tacky::media codecs                        -> {audio {...} video {...}}
  tacky::media payloadTypes                  -> {audio {PT ...} video {PT ...}}
    ;# what the backend sends, each PT a dict {id <n> name <codec>
    ;# clockrate <hz> ?channels <n>?} (channels for audio only), in order
    ;# of preference; what a Muji conference is announced with (XEP-0272:
    ;# the room agrees on one map, the intersection of everyone's). A kind
    ;# the backend cannot send has an empty list. Every backend answers.
  tacky::media close                         ;# drop everything
  tacky::media redact <text>                 -> text with ICE passwords and ufrags
                                             ;# and TURN/STUN credentials as ***

  tacky::media createPeer <pc> -command <cb> ?-ice-servers <list>? ?-relay-only 0|1?
                          ?-opt v ...?
    ;# -relay-only 1 (ice_relay_only): the ICE transport policy relay, only
    ;# TURN-relayed candidates gathered and used, on every backend (native:
    ;# tacky_media_peer_config.relay_only, tacky-media ABI 1.5: relay_only;
    ;# host: createPeer's relayOnly; remote: <MediaOpen>'s relay_only)
    ;# further options reach the backend as they are, for what its
    ;# events need beyond the API (see media_remote.tcl); one ignores
    ;# what it does not know. -sfu publisher|subscriber (since 1.3.0)
    ;# names an SFU call's leg for the host and the page (createPeer's
    ;# `sfu`, <MediaOpen>'s -sfu); the native backends ignore it
  tacky::media closePeer  <pc>
  tacky::media addTrack   <pc> <track> -kind audio|video ?-direction <d>?
  tacky::media removeTrack <pc> <track>
    ;# since 1.3.0: take our track off a pc that is up and renegotiate
    ;# (the pc reports its new offer), what an SFU call's shared screen
    ;# needs to stop. Only the page takes it, for the track `screen` of
    ;# an SFU publisher (<MediaRemoveScreen>); the native backends (one
    ;# video sender per pc, kept for the pc's life) and the host app (no
    ;# renegotiation) throw
  tacky::media setLocalDescription  <pc> ?-sdp <s>? ?-type offer|answer?
  tacky::media setRemoteDescription <pc> -sdp <s> -type offer|answer
  tacky::media addRemoteCandidate   <pc> -candidate <c> ?-mid <m>?

  tacky::media attachAudio <pc> <track> ?-input <id>? ?-output <id>?
                                        ?-input-volume <v>? ?-output-volume <v>?
  tacky::media setAudioDevice <pc> -kind capture|playback -id <id>
  tacky::media setAudioVolume <pc> -kind capture|playback -volume <v>
  tacky::media attachVideoSender   <pc> <track> ?-device-id <id>?
  tacky::media attachVideoReceiver <pc> <track>
  tacky::media setVideoEnabled <pc> -on 0|1
  tacky::media setVideoDevice  <pc> -id <id>

  tacky::media audioLevel <pc>  -> dict local <L> remote <L>
    ;# since 1.3.0, the audio level now, 0 (silence) to 1 (full scale),
    ;# linear as WebRTC's audioLevel: of our capture as the pc sends it,
    ;# and the loudest audio it receives; -1 when unknown. The native
    ;# backends measure it when asked (webrtc's stats; datachannel
    ;# answers -1); the host app and the page may report it as the pc
    ;# event audioLevel {local L remote L} (media host_event, calls
    ;# audio_level), as often as they like (four a second is plenty),
    ;# which is kept here and answered, never passed to the pc's caller

  tacky::media setCodecPreference <pc> -kind audio|video -codecs <names>
    ;# those codecs first in the pc's next offer or answer; an empty list
    ;# is the backend's order again. A backend that cannot choose
    ;# (datachannel, one codec per kind) throws; the host's and the
    ;# page's choose their own and ignore it

  tacky::media enumerateAudioDevices -command <cb>  ;# {capture {...} playback {...}}
  tacky::media enumerateCameras      -command <cb>  ;# list of {name id facing}
```

The self-view with no pc, for a group call's own tile. Only a backend declaring `preview` takes openPreview; the others throw.

```
  tacky::media openPreview  <name> -command <cb> ?-device-id <id>? ?-opt v ...?
    ;# further options reach the backend as they are, as createPeer's do
    ;# (media_remote.tcl needs -emit, and takes -room / -participant)
  tacky::media closePreview <name>                 ;# twice is harmless
```

\<name\> shares the pc namespace (it must not be a live pc's) and its events go to \<cb\> in the pc events' shape, with `pc` the preview's name:

```
  videoChannel  track "" direction preview mid "" channel <desc>
                ;# once, from a backend declaring videoChannel; the
                ;# descriptor a sender's preview carries too, since the
                ;# camera is one
  deviceFallback kind camera id <requested> reason <t>
  error          op openPreview reason <text> fatal 1   ;# no camera opened
```

The camera stays open while the preview or any pc's sender holds it.

The data channel (tacky-media/include/tacky_media.h). A pc created with `-data 1` carries one data channel and no media: the initiator opens it before its offer, the responder learns of it from the event. Only a backend declaring the `dataChannel` capability accepts `-data 1`; the others throw at createPeer.

```
  tacky::media createPeer <pc> -command <cb> ?-ice-servers L? -data 1
  tacky::media openDataChannel <pc> ?-label file?  ;# initiator only
  tacky::media sendData <pc> <bytes>               ;# one message, in order
  tacky::media closeData <pc>                      ;# closePeer closes it too
```

events:

```
  dataChannel  state open|closed   ;# open: sendData may be called
  dataMessage  bytes <binary>      ;# one message, as sent
  dataLow                          ;# the send buffer fell below the low mark
                                   ;# (64 KiB), and once right after open
```

Pacing is the caller's: at most DATA_WINDOW bytes handed to sendData and not yet followed by a dataLow; the chunk is DATA_CHUNK.

Frame E2EE (since 1.3.0). Only a backend declaring the capability takes these; the others throw. With frameTransform:

```
  tacky::media setFrameTransform <pc> -fn <addr> -ctx <addr>
    ;# every frame of the pc through fn(ctx, ...), as decimal addresses
    ;# in this process (as the native library that owns it hands them to
    ;# Tcl); -fn 0 takes it off, and once that returns fn is not called
    ;# again
```

With frameCryptor, a key ring (one per call; \<ring\> shares no namespace with pcs) holds each participant's keys, and each track's cryptor names its ring and participant:

```
  tacky::media openKeyRing <ring> ?-ratchet-window 8? ?-failure-tolerance 10?
                                  ?-key-ring-size 256? ?-opt v ...?
    ;# LiveKit's KeyProvider, salt "LKFrameEncryptionKey", per-participant
    ;# keys; further options reach the backend (the page's needs -emit)
  tacky::media setFrameKey      <ring> -participant <id> -index <n> -key <bytes>
    ;# the 32 bytes of key material for that index (HKDF input)
  tacky::media setFrameKeyIndex <ring> -participant <id> -index <n>
    ;# the index that participant's frames are encrypted with: ours once
    ;# every peer has the key, a peer's as its key arrives
  tacky::media ratchetFrameKey  <ring> -participant <id> -index <n>
  tacky::media setSifTrailer    <ring> -trailer <bytes>
    ;# the SFU's marker for frames it injects in the clear (passed, never
    ;# decrypted)
  tacky::media closeKeyRing     <ring>   ;# the keys go; twice is harmless
  tacky::media setFrameCryptor  <pc> <track> -ring <ring> -participant <id>
                                -direction send|recv ?-mid <m>? ?-enabled 0|1?
    ;# our track's sender (send) or the peer's track's receiver (recv)
    ;# encrypts or decrypts with that participant's keys; -enabled 0
    ;# passes its frames unchanged
```

event, to the pc's -command:

```
  frameCryptorState track <t> participant <id> state <s>
    ;# s: new ok encryptionFailed decryptionFailed missingKey keyRatcheted
    ;# internalError (LiveKit's FrameCryptionState), on each change
```

Backends implement the same verbs, capitalised, behind their command prefix (Open, CreatePeer, AddTrack, ...) and push events with ::tacky::media::emit.

Commands: `tacky::media`, `tacky::media::addRemoteCandidate`, `tacky::media::addTrack`, `tacky::media::attachAudio`, `tacky::media::attachVideoReceiver`, `tacky::media::attachVideoSender`, `tacky::media::audioLevel`, `tacky::media::available`, `tacky::media::backend`, `tacky::media::backends`, `tacky::media::capabilities`, `tacky::media::capability`, `tacky::media::close`, `tacky::media::closeData`, `tacky::media::closeKeyRing`, `tacky::media::closePeer`, `tacky::media::closePreview`, `tacky::media::codecs`, `tacky::media::createPeer`, `tacky::media::emit`, `tacky::media::enumerateAudioDevices`, `tacky::media::enumerateCameras`, `tacky::media::init`, `tacky::media::loader`, `tacky::media::open`, `tacky::media::openDataChannel`, `tacky::media::openKeyRing`, `tacky::media::openPreview`, `tacky::media::payloadTypes`, `tacky::media::ratchetFrameKey`, `tacky::media::redact`, `tacky::media::register`, `tacky::media::removeTrack`, `tacky::media::sendData`, `tacky::media::setAudioDevice`, `tacky::media::setAudioVolume`, `tacky::media::setCodecPreference`, `tacky::media::setFrameCryptor`, `tacky::media::setFrameKey`, `tacky::media::setFrameKeyIndex`, `tacky::media::setFrameTransform`, `tacky::media::setLocalDescription`, `tacky::media::setRemoteDescription`, `tacky::media::setSifTrailer`, `tacky::media::setVideoDevice`, `tacky::media::setVideoEnabled`, `tacky::media::status`, `tacky::media::unavailable`

## tacky::media::native (tacky/media)

The native media backends: tacky::media over tacky::media::rtc (ext/media), libtacky's one binding of the media library's C ABI (tacky-media/include/tacky_media.h). The header is the contract of media.tcl in C, so each verb below is one command of the binding with the caller's options as they came, and the binding's events are already in the shape ::tacky::media::emit takes. What a backend does -- the m-lines, the device fallback, the data channel's pacing, the teardown order -- is the implementation's, in C or C++, and its own suites prove it.

Two backends, the same verbs over the same binding, one per build:

```
  datachannel  libtackymedia (libdatachannel, rtc-ma, rtc-mv), the
               implementation the binding is linked against; registered
               here
  webrtc       libtackymedia_webrtc (libwebrtc), opened by path: Open's
               -lib, which backend's loader passes (its -webrtc-lib, or the
               library beside the executable); registered by that loader
               (RegisterWebrtc) once it has found the library, since only
               it knows where to look
```

Until 2026-10-07 the another-rtc backend was assembled here in Tcl over three bindings of the engines and of libdatachannel (media_another_rtc.tcl over another_rtc::{rtc,audio,video}), and webrtc was a Tcl extension of its own; both are C now, behind the one header.

```
  ::tacky::media::native::set-log-level SOURCE LEVEL ?COMMAND?
      jlog's native log sources: SOURCE's lines at LEVEL (none fatal error
      warning info debug verbose) or worse go to {*}COMMAND LINE; none, or
      no COMMAND, stops them. The one sink runs at the most verbose level
      any source asks for.
```

Commands: `tacky::media::native::set-log-level`

## tacky::media::host (tacky/media)

tacky::media with the media half in the embedding app. Tacky keeps Jingle, call state and the SDP; the app drives its own peer connection - a browser's RTCPeerConnection, WebRTC.xcframework, Android's org.webrtc - on platforms where the WebRTC stack belongs to the host and cannot be linked in.

Every command becomes one event for the app (backend sends it as `media <HostCommand>`, with `op` naming the verb); every answer comes back through `event` below (backend exposes it as `media host_event`). Nothing waits: commands are fire and forget, answers arrive whenever the app gets to them, and one for a pc that has gone is dropped.

Handles: tacky names the pcs and the tracks it adds, and its own track handles double as their mids; the app names the tracks the peer adds and reports each with a `track` event.

The app owns its devices - a browser has its own picker and its own volume - so this backend declares none and never asks. It does declare `videoChannel`, in the host form: the descriptor is the app's own track id.

The self-view with no pc (tacky::media openPreview / closePreview, the `preview` capability) is two more commands, whose `pc` is the preview's name rather than a peer connection's:

```
  {op openPreview  pc NAME deviceId ID ?room ROOM participant JID?}
    -> show the camera under NAME, held for as long as the preview is
       open: the one camera every pc's sender also uses (a clone of its
       track per sender), so a pc closing does not stop it and it does
       not freeze. deviceId is "" for the app's own choice. The channel
       is NAME, {kind host id NAME}, and tacky reports it at once.
       room and participant come only when the caller named them (a
       group call names its room), as createPeer's do.
    <- nothing on success; if no camera opens, host_event
       {pc NAME type error op openPreview reason TEXT fatal 1}; if the
       device asked for will not open and the default does,
       {pc NAME type deviceFallback kind camera id ID reason TEXT}
  {op closePreview pc NAME}
    -> stop showing it and let go of the camera (it goes off once no
       preview or sender holds it). A name not open is ignored.
```

`close` ends every preview along with every pc.

Frame E2EE (since 1.3.0), for an app opened with -frame-e2ee naming the modes its stack has, `transform`, `cryptor` or both (tacky::media's frameTransform and frameCryptor):

```
  {op setFrameTransform pc PC fn ADDR ctx ADDR}
    -> pass every encoded frame of PC's senders (before packetisation)
       and receivers (after reassembly, before the decoder) through the C
       function at fn, tacky-media's frame transform ABI 1.6
       (tacky_media.h: int fn(void *ctx, int direction, const char
       *track, tacky_media_frame *f)), on the media thread. ADDR is a
       decimal string; fn "0" takes it off. The function returns 0 (use
       out), 1 (pass in unchanged) or <0 (drop the frame)
  {op openKeyRing ring R keyDerivation HKDF ratchetSalt LKFrameEncryptionKey
       ratchetWindowSize N failureTolerance N keyRingSize N sharedKey 0}
    -> a LiveKit key provider under R with those parameters (the salt as
       UTF-8 bytes, 128-bit AES keys, no magic bytes); R is a call's, not
       a pc's. HKDF and keyRingSize matter: LiveKit's native defaults
       (PBKDF2, 16) do not decrypt a peer's frames
  {op setFrameKey ring R participant ID index N key B64}
    -> the 32 bytes of key material for ID at N (setKey:withIndex:
       forParticipant:)
  {op setFrameKeyIndex ring R participant ID index N}
    -> ID's frames are encrypted under N: every sender cryptor of ID
       takes N as its keyIndex
  {op ratchetFrameKey ring R participant ID index N}
  {op setSifTrailer ring R trailer B64}
  {op closeKeyRing ring R}
    -> forget R's keys; its cryptors stop
  {op setFrameCryptor pc PC track T mid M direction send|recv ring R
       participant ID enabled 0|1}
    -> a frame cryptor on PC's sender of our track T (send) or receiver
       of the peer's track T (recv), keyed by ID in R; enabled 0 passes
       frames through. A second one for the same track replaces it
    <- {pc PC type frameCryptorState track T participant ID state S}
       on each state change, S one of new ok encryptionFailed
       decryptionFailed missingKey keyRatcheted internalError
```

Audio levels (since 1.3.0, optional): an app that measures them reports a pc's now and then, four a second at most being plenty, as

```
  {pc PC type audioLevel local L remote L}
    L 0 (silence) to 1 (full scale), linear as WebRTC's audioLevel (the
    media-source's for local, the loudest inbound audio's for remote), -1
    unknown; kept by tacky::media for its audioLevel (a group call's
    speaking indicator), never passed to the pc's caller

  ::tacky::media::host::event EV
      one answer from the app, a dict with `pc`, `type` and that type's
      keys, delivered to the pc's caller as it stands; no pc or type throws,
      an unknown type or a missing key is a non-fatal `error` on the pc
```

Commands: `tacky::media::host::event`

## tacky::media::remote (tacky/media)

tacky::media with the peer connection on the other end of the JSON pipe: a browser page and its RTCPeerConnection. This is the seam anotherim-js speaks (its worker starts tacky with `-media remote`), kept as it was when the media layer arrived: four events out on the `calls` module, four reports back in through `calls` tackymethods, and the two strings libdatachannel would have taken -- an SDP and a "candidate:" line -- so jinglesdp stays the only Jingle\<-\>SDP code and nothing is converted twice.

```
  calls <MediaOpen>      -sid $sid -role offer|answer -video 0|1
                         -ice_servers {{urls u username n credential c} ...}
                         ?-sfu publisher|subscriber?
    -> role offer:  build a pc, add the local media, make an offer and
                    report it with `calls local_description`
    -> role answer: build a pc, add the local media, wait for <MediaRemote>
    -> -sfu (since 1.3.0): the pc is one leg of an SFU call. publisher:
       add the local media send-only and nothing comes back; subscriber:
       add no local media and receive every track the server's offers
       bring (a recvonly line each, renegotiated as they come)
  calls <MediaRemote>    -sid $sid -sdp $sdp -type offer|answer
    -> apply it; for an offer, make the answer and report it. Mid-call
       (since 1.2.0) an offer is the peer adding or removing a
       video content and an answer the peer's reply to the page's own
       new offer (calls.tcl, "Renegotiation"); the page renegotiates by
       reporting a new offer with `calls local_description`
  calls <MediaCandidate> -sid $sid -mid $mid -candidate "candidate:..."
  calls <MediaClose>     -sid $sid
  calls <MediaAddVideo>  -sid $sid   (since 1.3.0)
    -> an SFU publisher opened without video: add the camera send-only
       and report the new offer with `calls local_description` (the
       camera turned on mid-call)
  calls <MediaAddScreen> -sid $sid   (since 1.3.0)
    -> an SFU publisher: share a screen the user picks (getDisplayMedia)
       as one more send-only video track, its msid track id `screen`,
       and report the new offer (a MatrixRTC call's screen share)
  calls <MediaRemoveScreen> -sid $sid   (since 1.3.0)
    -> stop that track and take it off the pc, then report the new offer

  calls local_description -sid $sid -sdp $sdp -type offer|answer
  calls local_candidate  -sid $sid -candidate "candidate:..." -mid $mid
  calls media_state      -sid $sid -state $s   ;# RTCPeerConnectionState
  calls media_failed     -sid $sid -reason $text
  calls media_track      -sid $sid -track $id -kind audio|video -mid $mid
                         (since 1.3.0) a track the pc receives: an SFU
                         subscriber's, each one (the page's track id
                         is what the participant's tile shows)
  calls audio_level      -sid $sid -local $l -remote $l
                         (since 1.3.0, optional) the pc's audio levels
                         now, 0 to 1 linear, -1 unknown (tacky::media
                         audioLevel), four a second at most
```

The data channel (media.tcl's, over the page): a pc created with `-data 1` is a file transfer's. Its \<MediaOpen\> carries `-data 1` (and no -video); for `role offer` the page creates the channel (label `file`, protocol `xmpp-jingle`) before its offer, for `role answer` it takes the one that arrives. The bytes cross base64:

```
  calls <MediaData>      -sid $sid -b64 $chunk   ;# sendData
  calls <MediaDataClose> -sid $sid               ;# closeData

  calls data_state       -sid $sid -state open|closed
  calls data_message     -sid $sid -b64 $chunk
  calls data_low         -sid $sid               ;# bufferedAmountLow, and once after open
```

The self-view with no pc (tacky::media openPreview / closePreview, the `preview` capability: a group call's own tile, which outlives every leg). openPreview here needs `-emit`, as createPeer does, and takes `-room` and `-participant`; the preview's name stands where a pc's sid would:

```
  calls <MediaPreviewOpen>  -preview $name ?-room ROOM -participant FULLJID?
    -> show the camera under $name until <MediaPreviewClose>, on the one
       camera every pc's sender uses (a clone of its track each), so a pc
       closing does not stop it; the page's own choice of camera
  calls <MediaPreviewClose> -preview $name ?-room ROOM -participant FULLJID?
    -> stop showing it and let go of the camera once nothing holds it
```

Nothing comes back: the page renders the self-view itself (videoChannel 0, so tacky gets no videoChannel for it) and shows a camera that will not open itself, as it does for a call's. `close` closes every preview.

Frame E2EE (since 1.3.0), for a page opened with -frame-e2ee naming what it has: `cryptor` (LiveKit's frame E2EE in its own worker, livekit-client's e2ee worker or another in that format) and `transform` (the library's own cryptor in its wasm module, since 1.3.0: the page's transform calls tacky_wasm_frame_transform with the fn and ctx below for every frame). A key ring is a call's; it is opened with `-emit` (as a preview is) and every event about it carries `-ring`:

```
  calls <MediaKeyRingOpen>  -ring R -key_derivation HKDF
                            -ratchet_salt LKFrameEncryptionKey
                            -ratchet_window N -failure_tolerance N -key_ring_size N
    -> a per-participant key provider (not shared-key) with those
       parameters, each key imported raw as HKDF material
  calls <MediaFrameKey>      -ring R -participant ID -index N -key B64
  calls <MediaFrameKeyIndex> -ring R -participant ID -index N
    -> ID's frames are encrypted under N (the worker's setKey with that
       index for ID: the current index follows)
  calls <MediaFrameRatchet>  -ring R -participant ID -index N
  calls <MediaSifTrailer>    -ring R -trailer B64
  calls <MediaKeyRingClose>  -ring R
  calls <MediaFrameCryptor>  -sid S -track T -mid M -direction send|recv
                             -ring R -participant ID -enabled 0|1
    -> the pc's sender (send: our audio or video, T our track) or the
       receiver of the m-line M (recv) runs through the worker as ID's
  calls <MediaFrameTransform> -sid S -fn ADDR -ctx ADDR
    -> (transform) every frame of the pc through the library's own
       frame transform, fn and ctx addresses in its wasm module

  calls frame_state -sid S -track T -participant ID -state STATE
    <- a cryptor's state changed (LiveKit's FrameCryptionState, camelCase:
       new ok encryptionFailed decryptionFailed missingKey keyRatcheted
       internalError); the pc is found by its sid here (frame_report)
```

The `host` backend (media_host.tcl) is the general form of the same idea, with a richer verb set; this one exists because the browser client already works on these eight messages. The difference in shape is that a page answers an offer by itself -- `autoAnswer` -- and owns its devices, mute and camera outright, so this backend declares none of that and never asks.

A pc here is one call. createPeer carries, beyond the ICE servers, what these events need and the API does not: `-sid` (the call the page knows the pc by), `-emit` (the client's `emit calls`, so the event carries the account) and `-video` (whether local video was asked for; a track added with -kind video says the same), and `-relay-only 1` (ice_relay_only: \<MediaOpen\> then carries `-relay_only 1`, for the page's pc to take iceTransportPolicy 'relay'). For a pc created with `-room` and `-participant`, every one of the four events for that pc then carries `-room ROOM -participant FULLJID` after the `-sid`, so the page files the pc under the room's call view and knows whose tile it is; a 1:1 call's events carry neither. The reports come back by sid alone, which is unique across calls and pairs.

```
  ::tacky::media::remote::event H TYPE ?KEY VALUE ..?
      one report from the page for the pc H: localDescription sdp S sdpType
      T, iceCandidate candidate C mid M, connectionState state S, track
      track T kind K mid M, or error reason R (fatal); a pc not held is
      dropped
  ::tacky::media::remote::frame_report SID TRACK PARTICIPANT STATE
      a cryptor's state from the page, for the pc created with -sid SID;
      one for no such pc is dropped, an unknown state throws
  ::tacky::media::remote::ice_server_dict URL
      -> {urls URL username U credential C}, an RTCIceServer from a
         stun:/turn: URL with its userinfo moved out; {} for another scheme
  ::tacky::media::remote::url_decode TEXT   -> TEXT with each %XX as a UTF-8 byte
```

Commands: `tacky::media::remote::event`, `tacky::media::remote::frame_report`, `tacky::media::remote::ice_server_dict`, `tacky::media::remote::url_decode`

## tacky::media::e2ee (tacky/media)

Frame E2EE for one call over whatever the media backend offers, in LiveKit's frame format (HKDF salt "LKFrameEncryptionKey", per-participant key rings, the IV and key-index trailer), since 1.3.0. The caller owns the key policy -- which key, when, to whom -- and tells this layer what it decided; this layer puts the keys where the frames are:

```
  transform  the backend passes every frame through a C function
             (tacky::media's frameTransform: the native backends, a host
             app or page that can call it). The library's own cryptor
             does the work, keys never leave the process. The caller
             hands that cryptor in as -cryptor, a command prefix taking
               set_key P I KEY | use_key P I | ratchet P I | sif TRAILER |
               bind PC TRACK P send|recv | unbind PC TRACK | transform
               (-> {fn ctx}, decimal addresses) | close
  cryptor    the backend's own stack has a cryptor in that format
             (tacky::media's frameCryptor: a host app's RTCFrameCryptor,
             the page's e2ee worker) and takes the keys over the media
             API's key ring verbs
```

A backend with both runs transform (when a -cryptor was given); one with neither cannot carry an encrypted call: open answers "" and opens nothing, and the caller warns and refuses (or runs the call in the clear where its protocol allows).

```
  ::tacky::media::e2ee::mode ?-cryptor PREFIX?
      -> transform, cryptor or "": what open would run on the open backend
  ::tacky::media::e2ee::open S -self ID ?-cryptor PREFIX? ?-on-state CMD?
                              ?-ratchet-window N? ?-failure-tolerance N?
                              ?-key-ring-size N? ?-opt v ...?
      -> the mode, "" for none. S names the call. -self is our own
         participant id (our senders' frames are keyed under it).
         -on-state is called as CMD S PARTICIPANT STATE when a
         participant's frames go bad (decryptionFailed, missingKey) or
         come back (ok): the caller's policy asks for the key again. The
         other options reach openKeyRing (the page's needs -emit)
  ::tacky::media::e2ee::bind S PC TRACK -direction send|recv ?-participant ID? ?-mid M?
      -> PC's sender of our TRACK (send, ID ours: -self by default) or the receiver of
         the peer's TRACK (recv) runs through S's keys as ID's frames
  ::tacky::media::e2ee::unbind S PC TRACK
      -> that track's frames pass unchanged (a track going away)
  ::tacky::media::e2ee::set_key S PARTICIPANT INDEX KEY   ;# 32 bytes
  ::tacky::media::e2ee::use_key S PARTICIPANT INDEX
      -> PARTICIPANT's frames are encrypted under INDEX from now on
  ::tacky::media::e2ee::ratchet S PARTICIPANT INDEX
  ::tacky::media::e2ee::sif S TRAILER
  ::tacky::media::e2ee::frame_state S EV
      -> a pc event the caller got (type frameCryptorState); filed per
         participant, and -on-state told of a change for the worse or back
  ::tacky::media::e2ee::status S
      -> participant -> its last state (ok once a frame decrypted)
  ::tacky::media::e2ee::close S        ;# keys gone, cryptors off; twice is harmless
  ::tacky::media::e2ee::sessions       -> the calls open
```

Commands: `tacky::media::e2ee::bind`, `tacky::media::e2ee::close`, `tacky::media::e2ee::frame_state`, `tacky::media::e2ee::mode`, `tacky::media::e2ee::open`, `tacky::media::e2ee::ratchet`, `tacky::media::e2ee::sessions`, `tacky::media::e2ee::set_key`, `tacky::media::e2ee::sif`, `tacky::media::e2ee::status`, `tacky::media::e2ee::unbind`, `tacky::media::e2ee::use_key`

## tacky::core::wire (tacky/core)

wire.tcl - the package `tacky::core::wire`: the JSON wire protocol every host of the backend speaks: the schema conversion (jsonify), the emit sink behind `tacky`, the request dispatcher, the argv and secret handling, and a bgerror that reaches jlog. One proc, ::tacky::core::wire::boot, brings the backend up behind a host's sink; the hosts are libtacky.a (embed/tacky.c, and the daemon dist/tackyd-json built on it) and the browser worker (the entry platforms/wasm.mk stages), and only the sink differs between them.

Named tackyd / tackyd-json (two packages, after the daemon) until 2026-09-29, then `tackywire`, then `tacky::wire` (tacky/wire/) until 2026-10-07, when it joined core's Tcl in tacky/core/ beside the generated method table methods.tcl.

```
  ::tacky::core::wire::boot SINK ?ARG ..?     bring the backend up behind SINK, a
                                              command prefix taking one JSON message;
                                              ARGs the host's argv (tacky_type's
                                              options, -debug-*, the secret files)
  ::tacky::core::wire::dispatch JSON          one request frame
                                              ["module","method",{args},token]; the
                                              answer goes to SINK
  ::tacky::core::wire::install_emit SINK      the `tacky` command (an ensemble over
                                              ::tacky::core::wire::out) that client events
                                              and replies leave by
  tacky emit MODULE EVENT ?-key value ..?   one event or callback result to SINK
```

The pieces of the frame handling, public for the suites and the hosts' entries:

```
  ::tacky::core::wire::split_argv ARGV        -> {debugFlags backendArgs}, -x and --x alike
  ::tacky::core::wire::fill_secrets ARGS      -> ARGS without the *-file options, whose
                                              secrets (and the environment's) are read in
  ::tacky::core::wire::refusal MODULE METHOD ARGS   -> why the frame is refused, or ""
  ::tacky::core::wire::callback_key KEY       -> 1 when KEY names a command prefix
  ::tacky::core::wire::token_json TOKEN       -> TOKEN as JSON (a number stays one)
  ::tacky::core::wire::strip_dashes DICT      -> DICT with its keys' leading dashes off
  ::tacky::core::wire::add_dashes DICT        -> DICT with -keys, an `event` as <Name>
  ::tacky::core::wire::wire_event NAME        -> NAME without <>
  ::tacky::core::wire::tcl_event NAME         -> <NAME>
  ::tacky::core::wire::unnull FRAME           -> FRAME with null arguments dropped, other
                                              nulls (the parser's null_mark) the word null
  ::tacky::core::wire::scrub_surrogates TEXT  -> TEXT with lone surrogates as U+FFFD
  ::tacky::core::wire::finite VALUE           -> VALUE as a finite double, or ""
  ::tacky::core::wire::jsonify to_json|convert|decode_args ..   the converter (below)
```

Commands: `tacky`, `tacky::core::wire::add_dashes`, `tacky::core::wire::boot`, `tacky::core::wire::callback_key`, `tacky::core::wire::dispatch`, `tacky::core::wire::fill_secrets`, `tacky::core::wire::finite`, `tacky::core::wire::install_emit`, `tacky::core::wire::out::emit`, `tacky::core::wire::refusal`, `tacky::core::wire::scrub_surrogates`, `tacky::core::wire::split_argv`, `tacky::core::wire::strip_dashes`, `tacky::core::wire::tcl_event`, `tacky::core::wire::token_json`, `tacky::core::wire::unnull`, `tacky::core::wire::wire_event`

## tacky::driver (tests/driver)

driver.tcl - the package `tacky::driver`: backend driven in-process from a Tcl program: the global `tacky` object every backend module emits through, and the event routing and callback tokens a caller's -command and listen go through. The test suites and the reference Tk client (examples/tacky-tk) use it; a real host speaks the JSON contract (tacky/core/wire.tcl) instead.

```
  tacky_base   Pub/sub event bus + callback token plumbing. A subclass
               provides _send and a constructor.
  tacky_driver   backend in this interpreter.
```

The package was `tackydriver` (this file tackydriver.tcl) until 2026-10-07. Named libtacky, after the repository, before that, with a front end for backend in a Tcl thread beside this one; that went with the Thread package.

Event flow:

```
  Backend fires:  tacky emit $module $event ...
  GUI side:       emit → dispatch → matching _listeners entries
```

Callback flow:

```
  GUI calls:      tacky $module $method -command $cmd -tag $tag
  unknown:        stores $cmd in Callbacks(token), replaces -command with
                    {tacky emit callback <Result> -token $token -result}
  _send:          delivers rewritten command to backend
  Backend:        executes method, on success calls the rewritten -command
                    → tacky emit callback <Result> -token N -result $data
  GUI emit:       sees module "callback", calls _callback
  _callback:      looks up token in Callbacks, removes entry, invokes
                  the original command with the result.  One-shot: no
                  dead listener accumulation.
```

Cancellation:

```
  tacky unlisten $tag  →  removes _listeners entries,
                           then purges Callbacks entries tagged $tag.

  tacky_init ?OPTION VALUE ..?        ::tacky, a tacky_driver over a new backend
                                      (tacky_type's options), and backend's
                                      background-error reporter
  tacky MODULE METHOD ?-opt v ..? ?-command CMD? ?-tag TAG?
                                      a backend call; CMD gets the result once
  tacky listen ?-tag TAG? MODULE <Event> ?-field VALUE ..? CMD   -> TAG
  tacky observe ?-tag TAG? MODULE <Event> ?-field VALUE ..? CMD  -> TAG
                                      listen, then the module's current value
                                      as a first event (its `pull`)
  tacky unlisten TAG                  drop TAG's listeners and pending callbacks
  tacky listening TAG                 -> 1 while TAG has either
  tacky emit MODULE <Event> ?-key value ..?   what backend's modules emit through
  tacky log LEVEL ARGS | tacky log METHOD ?-opt v?   jlog, by level or method
```

Commands: `tacky_init`

## tacky::core (ext/core)

### core.c

core.c - the `tackycore` Tcl 9 extension, the binding of tacky-core, which provides the one package `tacky::core`: the stream core through the commands here (::tacky::core::stream), and more of the crate's C ABIs from the same Init -- ::tacky::core::xml (xml.c, the XML fragments), ::tacky::core::json (json.c, JSON read through the crate's parser and written by quoting), ::tacky::core::keyring::native (keyring.c, the keyring's one call and the profile lock), ::tacky::core::net::socket (net.c, a TCP connect handed over as a Tcl socket; not in the browser build), ::tacky::core::net::ws (ws.c, a WebSocket client; in the browser build the page's) and ::tacky::core::net::tls (tls.c, the TLS channel; ::tacky::core::tls until 2026-10-07). view.c converts the element view and the reports for all of them. Until 2026-10-07 these were the packages `tackycore`, `tackyxml` and `tackytls`, with the commands ::tacky::stream, ::tacky::xml and ::tacky::tls and the errorcode word ATCL; the keyring was the extension `tacky::keyring::native` (tackykeyring.so) until the core/net regrouping that day.

```
  tacky::core::stream new -command PREFIX                 -> handle
  tacky::core::stream connect HANDLE CONFIG
  tacky::core::stream open HANDLE ATTRS                   header; restart
  tacky::core::stream send HANDLE NODE                    -> wire bytes
  tacky::core::stream limit HANDLE BYTES                  XEP-0478 max-bytes; 0 none
  tacky::core::stream close HANDLE ?polite?
  tacky::core::stream binding HANDLE exporter|tls12-exporter|end-point -> bytes
  tacky::core::stream info HANDLE                         -> link dict
  tacky::core::stream stats HANDLE                        -> counters dict
  tacky::core::stream finish HANDLE MS                    -> 1 done, 0 at the bound
  tacky::core::stream destroy HANDLE
  tacky::core::stream now                                 -> monotonic ms
```

One handle is one connection of the stream core (tacky_core.h): CONFIG is tacky_stream_config_t as a dict (domain, endpoint srv\|tcp\|websocket, host, port, url, direct_tls, tls required\|prefer\|none, ca_pem, overrides as a list of {host sha256 ignore_until ignore_sha256} dicts, discover_websocket, happy_eyeballs, step_timeout_ms), ATTRS the header's attribute dict, NODE the {tag ns attrs children body tail} dict, which crosses as the element view (view.c), never as text. Events are delivered as

```
  {*}PREFIX HANDLE KIND DATA
```

KIND one of open (DATA the link dict), header and element (a node), footer (a node or ""), cert (the report dict), log {level L text T}, trace {dir in\|out text T}, closed {reason R text T}; DATA is built from the core's view in the delivery pass, and the view is released at once (an element may carry a token). A poll that fails (a panic caught below) is a background error with the core's message and then the stream's closed {reason io text "poll failed: ..."}; the handle is polled no more. Events arrive between callbacks, never inside one: a callback that runs `vwait` or `update` gets no further event of its own stream until it returns (the delivery pass it runs in is that stream's), though other handles' events and the loop's timers do run. Errors raise {TACKY tacky::core \<code\> \<NAME\>} with the header's codes and names: ARG, STATE, CLOSED, LENGTH, UNAVAILABLE, PANIC, OTHER, and BAD_HANDLE. Every build has them, the browser's too: its core is the stream core over the page's WebSocket (TACKY_WITHOUT_TLS leaves out only the TLS commands, tls.c, and \_\_EMSCRIPTEN\_\_ the net commands, net.c).

Delivery. The stream's wake (which runs on the stream's I/O thread) marks the handle as having events and alerts the interpreter's thread (Tcl_ThreadAlert), through a mutex-guarded id table, so a handle destroyed while a wakeup is in flight is simply not found. Each handle is an event source of that thread: its check proc turns the mark into a Tcl_Event, and the event proc drains tacky_stream_poll there, calling the prefix for each event, a batch of 16 at a time. A batch that stops short marks the handle again instead of queueing the next event itself: the next batch is queued by the check proc, which Tcl runs only once the queue is empty, after the notifier's poll -- so the timer handlers that came due and the file events that came in meanwhile are queued ahead of it and served between two batches. An event that queued its successor at the tail starved them for as long as events kept coming (Tcl_DoOneEvent services a queued event before it asks any event source), which held an `after` timer -- backend's durable fallback, a browser host's store sync -- and an in-process peer's socket until the whole flood was in. Idle callbacks still wait for the backlog: an event is pending whenever the stream has one.

Until 2026-10-07 the same delivery carried the frames of `tacky::core`, the Rust session's commands, which went with that session.

Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ext/common.h, rule 1).

### json.c

json.c - the JSON commands of the `tacky::core` package (the tackycore extension): tacky-core's parser (tacky_json\_\*, tacky_core.h) and the writer, which is only quoting and so is done here.

```
  tacky::core::json::parse ?-null VALUE? TEXT  -> value  exactly one JSON value
  tacky::core::json::string S          -> text   S as a JSON string
  tacky::core::json::object ?KEY JSON ...?  -> text   {"KEY":JSON,...}
  tacky::core::json::array ?JSON ...?  -> text   [JSON,...]
```

parse gives what tcllib's json::json2dict gave, which it replaces: an object is a dict (a repeated key keeps its first place and its last value), an array a list, a string its text, a number its text (an integer as written; any other number the shortest text of the same double, so 1.50 is 1.5), true, false and null the words themselves; a lone surrogate escape (JSON.stringify's, for a string cut inside a pair) reads as U+FFFD. Nesting past 128 levels and a number too large for a double are refused, as anything that is not one JSON value with whitespace around it. TEXT is a string, or a byte array with no string form (an HTTP body or a file read as bytes), taken as UTF-8 as tacky::core::xml::parse takes one; until 2026-10-08 such a byte array was read through its string form, each byte one character (Latin-1), and non-ASCII text came out mangled. With -null, every JSON null reads as VALUE instead of the word, so a caller that must tell null from the string "null" (the wire's dispatch, where null means "not given") passes a VALUE no JSON string can give: a lone surrogate, since one in a string's escape reads as U+FFFD and the text itself must be UTF-8. Without it null is the word, as json2dict had it.

The writers replace tcllib's json::write with `indented` and `aligned` off: string quotes S, escaping the quote, the backslash and the controls (\\b \\f \\n \\r \\t, the rest as \\u00XX), U+0000 and a lone surrogate as \\uXXXX, everything else as it is; object and array join values that are JSON already, with no space anywhere. A number, true, false or null is written as its own text.

Errors raise with -errorcode {TACKY tacky::core \<code\> \<NAME\>}: ARG (1) for text that is not JSON, PANIC (4), OTHER for a code this file does not know, as tacky::core::xml does.

### net.c

net.c - the socket commands of the `tacky::core` package (the tackycore extension): a TCP connect done by tacky-core's net subsystem (tacky_net_socket\_\*, src/ffi/net/socket.rs) and handed to Tcl as an ordinary socket. ::tacky::core::net has two children: socket (this file) and tls (tls.c, the TLS channel stacked on such a socket). HTTP is the Tcl library tacky::http (tacky/http/), which dials with socket::connect and wraps the socket with tls::import for https.

```
  tacky::core::net::socket::connect HOST PORT ?-timeout MS? ?-proxy P? ?-remote BOOL? ?-public BOOL? -command CB  -> TOKEN
  tacky::core::net::socket::cancel TOKEN                       (no-op when done)
```

`connect` starts resolving HOST (a name or a literal IPv4 or IPv6 address, with or without brackets) and connecting to PORT (1 to 65535) by the stream core's own resolve and RFC 8305 staggered attempts, and answers a token at once. -timeout bounds the resolve and the connect together, in milliseconds (30000 when not given; 0 is the same default). -proxy P, a dict {host H port N ?username U? ?password W?} ("" none), puts a SOCKS5 proxy in front: H is dialled and asked for HOST, which it resolves itself and which is never looked up here, the login RFC 1929's; nothing falls back to a direct connect, and the peer reported is the proxy's. -remote 1 is for an address a peer names: of the addresses HOST resolves to, this device's own (the loopback or the unspecified address, however spelt, IPv4-mapped included) are never connected to, and a HOST with no other address fails as kind resolve (tacky_net_socket_new_remote). It takes no -proxy: through a proxy the proxy resolves, and what it reaches is its own host's. -public 1 is for a fetch nobody asked for (an automatic sticker download): of the addresses HOST resolves to, only those of the public internet are connected to -- never this device's, a private (10/8, 172.16/12, 192.168/16), shared (100.64/10), link-local, unique-local, multicast or reserved one, IPv4-mapped or NAT64 included -- and a HOST with none fails as kind resolve (tacky_net_socket_new_public). It takes no -proxy and no -remote. CB is a command prefix, called exactly once, from the event loop and never inside `connect`:

```
  {*}CB TOKEN {ok 1 channel CHAN peer IP port N}
  {*}CB TOKEN {ok 0 kind resolve|refused|timeout|io|cancelled error TEXT}
```

CHAN is a Tcl TCP client channel (Tcl_MakeTcpClientChannel) over the socket the library connected, registered in the interpreter and left at Tcl's defaults, blocking among them (the library hands the socket over non-blocking; it is made blocking here so the channel and its descriptor agree): the caller configures it and may stack TLS with `tacky::core::net::tls::import CHAN -servername HOST`. IP and N are the address and port reached. An error in CB is a background error.

`cancel` ends a connect still running: its CB is called with kind cancelled (from the event loop, as always), and a socket the library had already connected is closed by it. A token whose CB has run, or that never was, is nothing to cancel. Deleting the interpreter cancels every connect it started, and their CBs are not called.

Errors (argument errors only; a connect's own failure is its CB's): {TACKY tacky::core::net::socket \<code\> \<NAME\>}, ARG for a bad host, port, -timeout, -proxy, -remote, -public or -command, IO when the library cannot start the connect (no thread), and STATE, PANIC or OTHER (a code this file does not know) from a cancel the library refuses.

Delivery is core.c's: the library's wake (on the connect's thread) marks the connect and alerts the interpreter's thread through a mutex-guarded id table, so a connect finished or freed meanwhile is simply not found; each connect is an event source of its thread whose check proc queues the one Tcl_Event that polls it and calls CB. A poll that fails (a panic caught below) ends the connect as kind io, "poll failed: ...".

There are no sockets in the browser build: under \_\_EMSCRIPTEN\_\_ this file is empty, platforms/wasm.mk does not compile it, and core.c does not register the commands.

### tls.c

tls.c - the TLS commands of the `tacky::core` package (the tackycore extension), under its net part: TLS as a stacked channel, over tacky-core's sans-io rustls object (tacky_net_tls\_\*, src/ffi/net/tls.rs; tacky_tls\_\* until 2026-10-07). The https of the HTTP library tacky::http (tacky/http/), which wraps the socket tacky::core::net::socket::connect hands it (net.c) through its -tls plug: the XMPP connection's own roots and anchors, from Tcl.

```
  tacky::core::net::tls::import CHAN -servername HOST ?-cafile PATH? ?-pin SHA256?
                          ?-ignore-until SECONDS? ?-ignore-sha256 SHA256?
                          ?-close-wait-ms MS? ?-handshake-wait-ms MS? -> CHAN
  tacky::core::net::tls::socket ?-cafile PATH? ?-servername HOST? ?-proxy P?
                     ?-pin SHA256? ?-ignore-until SECONDS? ?-ignore-sha256 SHA256?
                     ?-close-wait-ms MS? ?-handshake-wait-ms MS?
                     ?socket options...? HOST PORT                -> CHAN
  tacky::core::net::tls::handshake CHAN   -> 1 done, 0 in progress; raises on failure
  tacky::core::net::tls::status CHAN      -> dict {handshake done|pending protocol
                                  cipher alpn server_name peer_closed error
                                  exception pinned certificate}
```

-pin, -ignore-until and -ignore-sha256 are the certificates the user accepted for HOST although they do not verify (CERTPIN; tacky_net_tls_new_trusting): the SHA-256 of the one leaf pinned, and/or the moment until which the one leaf -ignore-sha256 names is accepted (an -ignore-until without it accepts nothing). They are consulted only after the normal verification refused, and the handshake signature is checked as always. `exception` and `pinned` in the status say which of them let the certificate through, as the stream's link does under the same names (booleans, 0 before the handshake): with `exception` and not `pinned` the certificate may be anyone's, and tacky::http sends no credential over it. `certificate` in the status is "" or, after a refusal, the refused leaf's report: a dict {host reason sha256 subject issuer not_before not_after detail}. Both cross as structs, no JSON: the pin and the exception as one tacky_trust_override_t, the status as the tacky_net_tls_info_t tacky_net_tls_info fills, its certificate read by view.c (tacky_core.h declares the three; JSON until 2026-10-07).

`socket` is `::socket` (options passed through, -async included) and then `import -servername HOST`: what `http::register https 443 tacky::core::net::tls::socket` calls. `-server` is refused: this is a client. `-proxy P` (the dict net::socket::connect takes, "" none) dials through that SOCKS5 proxy instead, by tacky-core's own connect: the proxy is asked for HOST, which is never looked up here, and nothing falls back to a direct connect. Such a dial blocks until it is made (30 s at most; -async is accepted and changes nothing), and takes no other socket option. A host whose account goes through a proxy registers `http::register https 443 [list tacky::core::net::tls::socket -proxy $P]`: without it the HTTPS request would reach the server, and its name the resolver, directly. `-close-wait-ms` is how long a close waits for the channel below to take the ciphertext still held here (CLOSE_FLUSH_MS, 3 s, when not given; 0 to 600000): a test sets it short so the bound, not the clock, is what it checks. `-handshake-wait-ms` is the same for a handshake driven on a blocking stack (HANDSHAKE_WAIT_MS, 30 s, when not given; 1 to 600000): see Blocking below.

The channel. A transform in the manner of `zlib push` and tcltls: the layer below is any byte channel, normally a TCP socket. The input proc reads ciphertext below with Tcl_ReadRaw, feeds it and answers plaintext; the output proc hands plaintext to rustls and writes what it produced below with Tcl_WriteRaw. The handshake is driven by I/O: a first read or write, `tacky::core::net::tls::handshake`, or (with an interest registered) the readable events below. Non-blocking mode works: EAGAIN is EAGAIN, and ciphertext the socket would not take waits here, watched for writable.

Blocking. A stack left blocking (as net::socket::connect hands its channel out) never blocks the event loop on the handshake: a readable event below reads what is there with the channel below made non-blocking for the step (its driver's own mode, restored after), or, where that mode cannot be set, reads it once. A handshake a blocking read, write or `handshake` drives waits for the server, with the channel below non-blocking and a poll on its descriptor (short sleeps for a channel with none), at most -handshake-wait-ms per call; a server still silent then fails it as a TLS error ("the handshake did not finish within ..."). A channel below whose mode cannot be set is read blocking there, as before.

Re-entry. A channel below that is Tcl script (a reflected channel, a `chan push` transform) runs that script inside this layer's raw read or write. I/O on the TLS channel from there is refused (EINVAL), not spun on; a close from there frees the layer only once the outer call is done (Tcl_Preserve), and that call then ends with EBADF.

Events. The watch proc forwards the interest from above, plus writable while ciphertext waits and readable while the handshake does; the handler proc (the events below) flushes, advances a handshake, and passes up only what is true above: readable when there is or may be plaintext (or an error or the end to report), writable when a write would be taken. Plaintext rustls already holds raises no event below, so a zero-length timer announces it, as zlib's transform does for its buffered output. An event from below that arrives while this layer is inside its own raw read or write (a TCP socket notifies from there when an async connect ends) is not passed up then: the script's handlers would run nested in that call, and a close among them would free the layer under it. It is recorded and handled by the same timer, from the event loop. The timer belongs to the thread that armed it, so a channel moved to another thread (thread::transfer) takes it along (TlsThreadAction).

Errors. A TLS failure (a certificate that does not verify, a bad record, an alert, a truncated stream) is a channel error whose message names the reason and whose -errorcode is {TACKY tacky::core::net::tls 2 TLS}: `read`, `gets`, `puts` and `flush` raise it, and the http package reports it as the transfer's error. The commands raise with -errorcode {TACKY tacky::core::net::tls \<code\> \<NAME\>}: ARG, TLS, PANIC, UNAVAILABLE, IO (the channel below failed, errno's message), BAD_CHANNEL (not a TLS channel).

Close. A full close queues close_notify and writes it below behind any ciphertext still held here, waiting for the socket at most CLOSE_FLUSH_MS (a non-blocking write is done once rustls has its plaintext, so a close right after one must still send it), then the whole stack closes. The bound holds on a blocking stack too: the channel below is made non-blocking for that wait (its driver's own mode, restored after), so a peer that stopped reading cannot hold a blocking write past it. A channel still open at exit is closed the same way, each with its bound, as Tcl itself flushes a channel at exit in blocking mode. Half-closes are refused (EINVAL), as `zlib push` refuses them.

Its own extension until 2026-10-07, then the package `tackytls` beside `tackycore` from the same Init, with the commands ::tacky::tls::\* and the errorcode {ATCL tackytls ...}, until the rename later that day; now part of the one package `tacky::core` Tackycore_Init provides (core.c). The commands were `tacky::core::tls::*`, with the errorcode {TACKY tacky::core ...}, until 2026-10-07, when TLS moved under net.

### ws.c

ws.c - the WebSocket commands of the `tacky::core` package (the tackycore extension), over tacky-core's client (tacky_net_ws\_\*, src/ffi/net/ws.rs): a generic RFC 6455 client for a host's own protocol, event-driven like net::socket. ::tacky::core::net's third child, beside socket (net.c) and tls (tls.c).

```
  tacky::core::net::ws::connect URL ?-headers DICT? ?-protocols LIST?
       ?-timeout MS? ?-proxy P? ?-cafile PATH? ?-overrides LIST?
       -command CB ?-event CB?                                   -> H
  $H send -text STRING | -binary BYTES
  $H ping ?BYTES?
  $H close ?CODE? ?REASON?
  $H destroy
```

`connect` answers at once with H, a command in ::tacky::core::net::ws, and dials URL (ws:// or wss://, no user or password in it) in the background: natively by the stream core's resolve and dial (through the SOCKS5 proxy P, the -proxy dict of net::socket::connect, when one is named: it is asked for the URL's host and resolves it), TLS by the stream core's rustls and trust -- the platform's roots, -cafile's PEM anchors beside them, and -overrides, the user's pins and exceptions as the stream's config takes them (a list of {host H ?sha256 HEX? ?ignore_until SECONDS? ?ignore_sha256 HEX?}) -- then the HTTP Upgrade with -headers (a dict of extra request headers; not the ones the client writes itself) and -protocols (the subprotocols offered, in order). -timeout bounds all of it, in milliseconds (30000 when not given; 0 is the same). No compression is offered. In the browser build the page's own WebSocket does it, and -headers, -proxy, -cafile, -overrides and `ping` are refused (UNAVAILABLE): a page sets no header and sends no ping, and the browser proxies and checks certificates itself.

CB is called once, from the event loop and never inside `connect`:

```
  {*}CB H {ok 1 protocol P peer IP port N tls 0|1 exception 0|1 pinned 0|1}
  {*}CB H {ok 0 kind resolve|refused|timeout|tls|handshake|io|cancelled error TEXT}
```

P is the subprotocol the server chose ("" none); IP and N the address reached (the proxy's through one; "" in the browser); `exception` and `pinned` say the certificate passed only by the user's exception (so possibly anyone's) or by a pin, as the stream's link does. After ok 0, H is gone. After ok 1 the connection's events go to the -event prefix (CB when there is none):

```
  {*}EV H {type text data STRING}
  {*}EV H {type binary data BYTES}
  {*}EV H {type pong data BYTES}
  {*}EV H {type error error TEXT}            what ended it, when a failure
  {*}EV H {type close code C reason R clean 0|1}
```

`close` is always the last, and H is gone once it is delivered: the server's code and reason, 1005 for a close frame without a code, 1006 for a connection that ended without one (the server dropped it, the socket failed), 1009 for a message past 1 MiB, 1002 for a server that broke the protocol; `clean` 1 when both close frames were exchanged. `send` takes a message of at most 1 MiB once ok 1 came (STATE before, and after a close or the end; FULL while 8 MiB wait to be written); `ping` a payload of at most 125 bytes, its pong an event; `close` starts the close handshake with CODE (1000 when not given; 1000 or 3000 to 4999) and REASON (at most 123 bytes), its `close` event within 5 s. `destroy` (or `rename H {}`) ends the connection at once, with no close frame and no further callback. Deleting the interpreter destroys every connection it made. An error in a callback is a background error.

Errors raise {TACKY tacky::core::net::ws \<code\> \<NAME\>} with the codes of tacky_ffi.h: ARG, STATE, IO, PANIC, UNAVAILABLE, FULL, OTHER.

Delivery is net.c's and the stream's: the library's wake (on the connection's thread, or the page's callback) marks the connection and alerts the interpreter's thread through a mutex-guarded id table; each connection is an event source whose check proc queues one Tcl_Event, which delivers at most 16 events and leaves the rest to the next check, so timers and file events are served between batches. A callback that destroys H ends the batch.

### xml.c

xml.c - the XML commands of the `tacky::core` package (the tackycore extension): the fragments of tacky-core (tacky_xml\_\*, tacky_core.h).

```
  tacky::core::xml::parse TEXT     -> node   XML a stanza carries (an OMEMO SCE
                                       envelope, a bookmark's extension
                                       blob, a decrypted push payload),
                                       parsed under the stream reader's
                                       bounds
  tacky::core::xml::write NODE     -> text   the other way
```

and, since 1.3.0, the text preparation of tacky-core (tacky_text\_\*, tacky_ffi.h), for names Tcl 9 cannot prepare without Unicode tables:

```
  tacky::core::text::normalize nfc|nfkc STRING     -> STRING in that form
  tacky::core::text::precis identifier|freeform STRING
                                   -> "" when every code point is valid
                                      in that PRECIS class (RFC 8264),
                                      else why the first one is not
                                      ("U+2603 is a symbol"); the string
                                      is checked as given
```

TEXT is a string; or a byte array with no string form (what `encoding convertto`, a decryption or a binary read hands over), which is taken as UTF-8, the bytes going to the parser as they are. Until 2026-10-07 such a byte array was read through its string form, each byte one character (Latin-1), and non-ASCII text came out mangled; a byte array that also has a string form is still read as that string.

A node is the {tag ns attrs children body tail} dict tacky/xmpp's node.tcl defines; it crosses as the element view, read and built by view.c, with no text between (until 2026-10-07 it crossed as JSON, through ../common/atcl_json.h). Until 2026-09-29 these two commands were half of the `axs` extension, whose other half became tacky::https (tackyhttp until 2026-10-07; the same day as this split, Tcl in tacky/https).

Errors raise with -errorcode {TACKY tacky::core \<code\> \<NAME\>}: ARG (1) for XML or a node the core refuses, PANIC (4), OTHER for a code this file does not know -- the codes these calls had before 2026-10-07, kept for the scripts that match them. A node that is not one (no tag, attrs not a dict, children not a list, deeper or larger than view.h's guards) is Tcl's error, as it always was.

Its own extension until 2026-10-07, then the package `tackyxml` beside `tackycore` from the same Init, with the commands ::tacky::xml::\* and the errorcode {ATCL tackyxml ...}, until the rename later that day; now part of the one package `tacky::core` Tackycore_Init provides (core.c).

### keyring.c

keyring.c - the keyring part of the core extension (ext/core, the package `tacky::core`): the binding of the keyring half of tacky-core (docs/LOCALSTORE.md §3), the \<store\>.keys file, Argon2id, XChaCha20-Poly1305 and random bytes, one Tcl command per call of the typed C ABI (tacky_keyring\_\*, tacky-core/src/ffi/keyring.rs).

Its own extension until 2026-10-07: the package `tackykeyring` with its commands in ::tackykeyring, then `tacky::keyring::native` (tackykeyring.so, Tackykeyring_Init) until the core/net regrouping later that day folded it into tackycore.so. Until 2026-10-08 the keyring half was one command, `call METHOD JSON -> JSON`, over tacky_keyring_call; the ABI is typed now (the user: "keyring C ABI -- plain C structs needed"), and so is this. It provides no package of its own; Tackycore_Init (core.c) creates its commands, all in namespace ::tacky::core::keyring::native:

```
  exists PATH                         -> 0|1
  new PATH SECRET ?PENDING_REKEY?     -> DEK (32 bytes)
  info PATH                           -> {slots {..} hardware {..} autolock N pending_rekey 0|1}
  unwrap PATH SECRET                  -> {dek DEK autolock_verified 0|1}
  set_slot PATH SECRET DEK
  clear_slot PATH SLOT ?DEK?
  set_autolock PATH SECONDS ?DEK?
  set_pending_rekey PATH BOOL
  delete PATH
  argon2id TEXT SALT M T P            -> 32 bytes
  seal KEY NONCE AAD PLAIN            -> bytes
  open KEY NONCE AAD SEALED           -> bytes
  random N                            -> N bytes
  params                              -> {m_kib N t N p N}
  lock_profile DIR ?LABEL?            -> handle
  unlock_profile HANDLE
```

A SECRET is a dict {kind passphrase\|pin\|device\|pin_device secret TEXT device BYTES}; SLOT is passphrase, pin or device; bytes are byte arrays and text (a path, a passphrase, argon2id's TEXT) is a Tcl string, handed to the library as UTF-8. The typed layer tacky::core::keyring (tacky/core/keyring.tcl) checks its arguments in its own words first. Errors from the Rust side surface as Tcl errors with -errorcode {TACKY tacky::core::keyring::native \<code\> \<NAME\>}, NAME the TACKY_KEYRING_E\_\* constant without its prefix -- ARG, IO, WRONG_SECRET, TAMPERED, PANIC, and OTHER for a code this file does not know -- so scripts can do

```
    if {[lindex $::errorCode 3] eq "WRONG_SECRET"} ...
```

the way every another-\* extension reports (ext/common.h); this file's own argument checks raise ARG the same way.

Secrets this file copies (a passphrase converted to UTF-8, the DEK and keys the library writes into its arrays, a buffer the library hands out) are zeroed before they are freed or go out of scope. What it cannot reach are the Tcl values the secrets came in or go out as.

The other two are not over the FFI at all: they are the profile lock ext/tackystorage/tackystorage.c held until the storage crate went (2026-09-29, LOCALSTORE.md), carried here verbatim because a kernel advisory lock cannot be taken from Tcl. A tacky profile directory holds one accounts.db, the per-account stores and the attachments, and it is built for a single writer -- most sharply because the XMPP resource lives in it (see the comment on LockProfileCmd). The lock states that invariant where every host reaches it, rather than leaving it to each host to remember.

Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ROBOTS.md §7.1).

Commands: `tacky::core::json::array`, `tacky::core::json::object`, `tacky::core::json::parse`, `tacky::core::json::string`, `tacky::core::net::socket::cancel`, `tacky::core::net::socket::connect`, `tacky::core::net::tls::handshake`, `tacky::core::net::tls::import`, `tacky::core::net::tls::socket`, `tacky::core::net::tls::status`, `tacky::core::net::ws::connect`, `tacky::core::stream::binding`, `tacky::core::stream::close`, `tacky::core::stream::connect`, `tacky::core::stream::destroy`, `tacky::core::stream::finish`, `tacky::core::stream::info`, `tacky::core::stream::limit`, `tacky::core::stream::new`, `tacky::core::stream::now`, `tacky::core::stream::open`, `tacky::core::stream::send`, `tacky::core::stream::stats`, `tacky::core::text::normalize`, `tacky::core::text::precis`, `tacky::core::xml::parse`, `tacky::core::xml::write`

## tacky::crypto (ext/crypto)

crypto.c - the Tcl 9 binding of tacky-crypto (tacky-crypto, include/tacky_crypto.h): bytes-in, bytes-out crypto calls as the package `tacky::crypto`, the calls tackycrypto.c had over LibreSSL's libcrypto, word for word; until 2026-10-07 the package `tackycrypto`, its commands ::tackycrypto::\* and its errorcode {ATCL tackycrypto ...}.

```
  tacky::crypto::generate_keypair            -> {privKeyBytes pubKeyBytes}
      A fresh X25519 keypair, 32 raw bytes each. The private half is the
      raw scalar (clamped at use, not here), so a key stored by an earlier
      implementation of the same call loads unchanged.
  tacky::crypto::box_seal LABEL PUB PLAIN     -> envelopeBytes
  tacky::crypto::box_open LABEL PRIV ENVELOPE -> plaintextBytes
      An envelope sealed to an X25519 public key:

        version(1) || ephemeral X25519 public key(32) || nonce(12)
          || AES-256-GCM tag(16) || ciphertext

      (the tag before the ciphertext). Key agreement X25519, refused when
      the shared secret is all zero; KDF HKDF-SHA256 with a salt of 32
      zero bytes and 32 bytes out; AEAD AES-256-GCM with LABEL (1 to 255
      bytes) as the AAD, so one purpose's envelope never opens as
      another's (a push summary's is "apush-v2"). The HKDF info is what
      the version byte says:

        version 2  LABEL || ephemeral public key || recipient public key
        version 1  LABEL alone

      box_seal writes version 2 since 2026-10-07 (review of tacky-crypto,
      S1): with both public keys in the key derivation, an envelope is
      the one encoding of its contents, as HPKE's key schedule makes it.
      Version 1 bound neither, and X25519 maps several encodings of the
      ephemeral key to one shared secret (bit 255 is ignored, u and u + p
      are the same point, and P + T for a point T of low order agrees as
      P does), so one version 1 envelope had a handful of twins that
      opened to the same plaintext. box_open still reads version 1:
      the push server seals it, and drafts' wrapped keys sealed before
      the change sit in the account's PEP nodes. It refuses an ephemeral
      key that is not the canonical encoding of a u below p, in either
      version, which removes the first two kinds of twin from version 1;
      only version 2 removes the third. box_seal draws a fresh ephemeral
      key and nonce.
  tacky::crypto::aead_seal KEY IV AAD PLAIN   -> ciphertext || tag(16)
  tacky::crypto::aead_open KEY IV AAD SEALED  -> plaintextBytes
      AES-GCM, AES-128 or AES-256 by KEY's length (16 or 32 bytes), under
      a 12-byte IV or the 16-byte one older OMEMO clients and XEP-0454
      files carry; the tag after the ciphertext; AAD may be empty.
      aead_seal takes the IV it is given: never using one twice under a
      key is the caller's duty (GCM under a repeated IV gives the key's
      authentication away), so a caller draws a fresh one with `random`
      for each seal, or a fresh key.
  tacky::crypto::aead_seal_file KEY IV IN OUT  -> ""
  tacky::crypto::aead_open_file KEY IV IN ?OUT? -> ""
      The same AES-GCM over files, a piece at a time and never the file
      in memory (an attachment of hundreds of megabytes): seal writes
      IN's ciphertext and the tag after it to OUT; open reads IN as
      ciphertext || tag, writes the plaintext to OUT (none with no OUT:
      the tag only checked) and fails with "authentication failed" when
      the tag does not verify -- OUT then holds plaintext that is not to
      be trusted, which the caller removes (it writes to a .part). No AAD.
      The IV is the caller's to keep fresh, as for aead_seal.
  tacky::crypto::aes_ctr KEY IV BYTES        -> BYTES
      AES-CTR, AES-128 or AES-256 by KEY's length (16 or 32 bytes), the
      16-byte IV the initial counter block (a big-endian 128-bit counter,
      as Matrix's EncryptedFile and SP 800-38A have it), any length in and
      the same length out: the one call encrypts and decrypts. No
      integrity: the caller checks a hash or a MAC over the ciphertext,
      and never counts twice through one key and IV.
  tacky::crypto::aes_cbc_encrypt KEY IV PLAIN  -> ciphertext
  tacky::crypto::aes_cbc_decrypt KEY IV CIPHER -> plaintext
      AES-CBC with PKCS #7 padding (XEP-0448's aes-256-cbc-pkcs7),
      AES-128 or AES-256 by KEY's length, a 16-byte IV. A ciphertext that
      is no whole number of blocks or whose padding fails is a CRYPTO
      error. No integrity: the caller checks a hash of the plaintext.
  tacky::crypto::random N                     -> N random bytes (1 to 65536)
  tacky::crypto::hashcash_solve PREFIX SUFFIX ?START? ?MAX? -> counter
      XEP-0158's SHA-256 hashcash (mod_register_pow): the first counter
      from START (0) within MAX tries (1000000) whose lowercase hex
      SHA-256 of <PREFIX><counter> (the counter in decimal) ends with
      SUFFIX (1 to 64 hex digits). Out of tries is an error with the name
      NOTFOUND, so a caller can go on from START+MAX and keep its event
      loop turning between slices.
  tacky::crypto::digest ALGO BYTES            -> digestBytes
  tacky::crypto::digest_file ALGO PATH        -> digestBytes
      The same over a file's bytes, read in 64 KiB pieces, so a large
      file is never held in memory whole.
      A hash function by its text name: XEP-0300's sha-256, sha-512,
      sha3-256, sha3-512, blake2b-256 and blake2b-512 (its MUST and
      SHOULD functions; BLAKE2b since 1.3.0), and sha-1, which
      SCRAM-SHA-1's StoredKey and the XEP-0114 handshake need.
      Another name is an ARG error, so a caller can ask `digest` itself
      which names this build knows.
  tacky::crypto::hmac ALGO KEY BYTES          -> tagBytes
      HMAC (RFC 2104) under a KEY of any length, ALGO one of digest's
      names (sha-1 among them).
  tacky::crypto::pbkdf2 ALGO PASSWORD SALT ROUNDS LENGTH -> keyBytes
      PBKDF2-HMAC (RFC 8018), ALGO as for hmac, ROUNDS 1 to 4294967295,
      LENGTH 1 to 65536 bytes out. PASSWORD and SALT are bytes: a caller
      encodes a password (to UTF-8, after SASLprep for SCRAM) first.
  tacky::crypto::x25519 SECRET PUBLIC         -> sharedBytes
      The X25519 shared secret (RFC 7748) of a 32-byte secret (a
      generate_keypair private half) and another side's 32-byte public
      key, 32 bytes; an all-zero result (a low-order public key) is the
      CRYPTO error "key agreement failed", never a key. For a key
      agreement of the caller's own (the history transfer's code, since
      1.3.0); box_seal and box_open do theirs inside.
  tacky::crypto::hkdf SALT IKM INFO LENGTH    -> keyBytes
      HKDF-SHA256 (RFC 5869) of IKM under SALT (empty: the RFC's 32 zero
      bytes) and INFO, LENGTH 1 to 8160 bytes out (255 * 32). Since 1.3.0.
  tacky::crypto::equal A B                    -> 1 or 0
      Whether two byte strings are equal, in time that depends on their
      lengths alone: for comparing a MAC or a server signature.
```

No state and no JSON: the Tcl byte array is the whole marshalling layer. Errors raise with -errorcode {TACKY tacky::crypto \<code\> \<NAME\>}, NAME one of ARG (1), CRYPTO (2) and NOTFOUND (3). An AEAD failure never says which check failed. INTERNAL (4) was the OTR and MTProto commands' until 1.3, when they left for the packages tacky::otr (ext/otr) and tacky::mtproto (ext/mtproto) with their crates, tacky-otr and tacky-mtproto.

Its errorcode is part of what push.tcl reports. Built with -DUSE_TCL_STUBS against the Tcl 9 stub library and libtacky_crypto.a (deps.mk); an embedder that links it statically compiles it without the define and registers Tackycrypto_Init.

Commands: `tacky::crypto::aead_open`, `tacky::crypto::aead_open_file`, `tacky::crypto::aead_seal`, `tacky::crypto::aead_seal_file`, `tacky::crypto::aes_cbc_decrypt`, `tacky::crypto::aes_cbc_encrypt`, `tacky::crypto::aes_ctr`, `tacky::crypto::box_open`, `tacky::crypto::box_seal`, `tacky::crypto::digest`, `tacky::crypto::digest_file`, `tacky::crypto::equal`, `tacky::crypto::generate_keypair`, `tacky::crypto::hashcash_solve`, `tacky::crypto::hkdf`, `tacky::crypto::hmac`, `tacky::crypto::pbkdf2`, `tacky::crypto::random`, `tacky::crypto::x25519`

## tacky::otr (ext/otr)

otr.c - the Tcl 9 binding of tacky-otr (tacky-otr, include/tacky_otr.h), the package `tacky::otr`: OTR version 3's cryptography, the protocol's every key and secret behind a handle, public bytes in and out; the protocol itself is the Tcl package tacky::xmpp::otr. Until 1.3 these were the commands ::tacky::crypto::otr::\* of the package tacky::crypto (ext/crypto), the same commands under the same names but the namespace, when OTR was tacky-crypto's module.

```
  tacky::otr::dsa_generate | dsa_import PRIV   -> otrdsaN
  tacky::otr::dsa_export H                     -> the private format
      (BYTE 1, MPIs p q g y x: to store, sealed in the account's store)
  tacky::otr::dsa_public H                     -> PUBKEY
  tacky::otr::dsa_fingerprint H                -> 20 bytes
  tacky::otr::dsa_sign H MAC32                 -> r || s (40 bytes)
  tacky::otr::dsa_verify PUBKEY MAC32 SIG      -> 1 or 0 (0 too for
      a key no OTR client makes)
  tacky::otr::fingerprint PUBKEY               -> 20 bytes
  tacky::otr::dh_new                           -> otrdhN
  tacky::otr::dh_public H                      -> MPI(g^x)
  tacky::otr::dh_commit H                      -> {AES_r(MPI(g^x)) SHA256(MPI(g^x))}
  tacky::otr::dh_reveal H                      -> r
  tacky::otr::dh_agree H MPI                   -> ssid (8 bytes)
  tacky::otr::dh_mac H m1|m2|m1p|m2p DATA      -> HMAC-SHA256 (32)
  tacky::otr::dh_verify H m1|m2|m1p|m2p DATA MAC -> 1 or 0
  tacky::otr::dh_crypt H c|cp DATA             -> AES128-CTR, zero IV
  tacky::otr::open_commit R ENC HASH           -> their MPI(g^x), or CRYPTO
      when ENC under R does not hash to HASH
  tacky::otr::dh_forget H                      (r and the AKE keys go)
  tacky::otr::dh_check MPI                     -> 1 for a legal D-H key
  tacky::otr::keys_new DH MPI                  -> otrkeysN
  tacky::otr::keys_encrypt|keys_decrypt K CTR8 DATA -> bytes
  tacky::otr::keys_mac K DATA                  -> HMAC-SHA1 (20)
  tacky::otr::keys_verify K DATA MAC           -> 1 or 0
  tacky::otr::keys_reveal K                    -> the receiving MAC key
  tacky::otr::smp_new                          -> otrsmpN
  tacky::otr::smp_step1|smp_step2b S OURFP THEIRFP SSID SECRET -> payload
  tacky::otr::smp_step2a S PAYLOAD
  tacky::otr::smp_step3 S PAYLOAD              -> payload
  tacky::otr::smp_step4 S PAYLOAD              -> {payload match}
  tacky::otr::smp_step5 S PAYLOAD              -> match
  tacky::otr::dsa_free|dh_free|keys_free|smp_free H
```

A handle is this interpreter's; a key, proof or step the object refuses is a CRYPTO error, a wrong length an ARG one, an unknown handle BAD_HANDLE.

Errors raise with -errorcode {TACKY tacky::otr \<code\> \<NAME\>}, NAME one of ARG (1), CRYPTO (2) and INTERNAL (4), the codes tacky::crypto used. INTERNAL is no verdict on the input: tacky-otr caught a panic of its own or was handed a NULL (a bug on this side, never the peer's forgery).

Built with -DUSE_TCL_STUBS against the Tcl 9 stub library and libtacky_otr.a (deps.mk); an embedder that links it statically compiles it without the define and registers Tackyotr_Init.

Commands: `tacky::otr::dh_agree`, `tacky::otr::dh_check`, `tacky::otr::dh_commit`, `tacky::otr::dh_crypt`, `tacky::otr::dh_forget`, `tacky::otr::dh_free`, `tacky::otr::dh_mac`, `tacky::otr::dh_new`, `tacky::otr::dh_public`, `tacky::otr::dh_reveal`, `tacky::otr::dh_verify`, `tacky::otr::dsa_export`, `tacky::otr::dsa_fingerprint`, `tacky::otr::dsa_free`, `tacky::otr::dsa_generate`, `tacky::otr::dsa_import`, `tacky::otr::dsa_public`, `tacky::otr::dsa_sign`, `tacky::otr::dsa_verify`, `tacky::otr::fingerprint`, `tacky::otr::keys_decrypt`, `tacky::otr::keys_encrypt`, `tacky::otr::keys_free`, `tacky::otr::keys_mac`, `tacky::otr::keys_new`, `tacky::otr::keys_reveal`, `tacky::otr::keys_verify`, `tacky::otr::open_commit`, `tacky::otr::smp_free`, `tacky::otr::smp_new`, `tacky::otr::smp_step1`, `tacky::otr::smp_step2a`, `tacky::otr::smp_step2b`, `tacky::otr::smp_step3`, `tacky::otr::smp_step4`, `tacky::otr::smp_step5`

## tacky::mtproto (ext/mtproto)

mtproto.c - the Tcl 9 binding of tacky-mtproto (tacky-mtproto, include/tacky_mtproto.h), the package `tacky::mtproto`: MTProto 2.0's end-to-end encryption, Telegram's secret chats, bytes in and bytes out; the protocol itself is the Tcl package tacky::xmpp::mtproto. Until 1.3 these were the commands ::tacky::crypto::mtproto::\* of the package tacky::crypto (ext/crypto), the same commands under the same names but the namespace, when MTProto was tacky-crypto's module.

p, a, every D-H value and the key are 256 bytes big-endian; X is 0 for what the chat's creator sends, 8 for the other side's (the SENDER's for open); fingerprints are decimal integers.

```
  tacky::mtproto::dh_check P G ?PEER?      -> 1, or CRYPTO "p is not a
      safe prime" | "g N is not one of 2 to 7" | "g 5 needs p mod 5 in {1,4}"
      (each g's condition so) | "peer value out of range"
  tacky::mtproto::dh_keypair P G RANDOM    -> {A GA}, A = 256 OS bytes
      XOR RANDOM (messages.dhConfig's), GA = g^A mod p; P and G as dh_check
  tacky::mtproto::dh_agree P A PEER        -> KEY, PEER^A mod p
  tacky::mtproto::key_fingerprint KEY      -> int64, the last 8 bytes
      of SHA-1(KEY) little-endian
  tacky::mtproto::seal KEY X TL            -> MSGKEY(16) || CT
  tacky::mtproto::open KEY X MSGKEY CT     -> TL, or CRYPTO "message
      key mismatch", one text for every failure
  tacky::mtproto::ige_new KEY IV encrypt|decrypt -> igeN (AES-256-IGE,
      IV 32 bytes c_0 || p_0)
  tacky::mtproto::ige_update H BYTES       -> BYTES (whole blocks, the
      chain continuing across calls)
  tacky::mtproto::ige_free H
  tacky::mtproto::file_fingerprint KEY IV  -> int32, md5(KEY || IV)
      bytes 0..4 XOR 4..8 little-endian
```

No state but the IGE handles (igeN, this interpreter's) and no JSON. Errors raise with -errorcode {TACKY tacky::mtproto \<code\> \<NAME\>}, NAME one of ARG (1), CRYPTO (2) and INTERNAL (4), the codes tacky::crypto used. INTERNAL is no verdict on the input: tacky-mtproto caught a panic of its own or was handed a NULL (a bug on this side, never the peer's forgery).

Built with -DUSE_TCL_STUBS against the Tcl 9 stub library and libtacky_mtproto.a (deps.mk); an embedder that links it statically compiles it without the define and registers Tackymtproto_Init.

Commands: `tacky::mtproto::dh_agree`, `tacky::mtproto::dh_check`, `tacky::mtproto::dh_keypair`, `tacky::mtproto::file_fingerprint`, `tacky::mtproto::ige_free`, `tacky::mtproto::ige_new`, `tacky::mtproto::ige_update`, `tacky::mtproto::key_fingerprint`, `tacky::mtproto::open`, `tacky::mtproto::seal`

## tacky::omemo (ext/omemo)

omemo.c - the `tackyomemo` Tcl 9 extension, the package `tacky::omemo`: the OMEMO ratchet of tacky-omemo through its C ABI (tacky_omemo.h), one command per function. Until 2026-10-07 the package `tackyomemo`, its commands ::tacky::ratchet and its errorcode {ATCL tackyomemo ...}.

PROFILE is `legacy` (OMEMO 0.3, the default wherever ?-profile? is optional) or `v2` (OMEMO 2).

```
  tacky::omemo::ratchet store new | from_bytes BYTES               -> STORE
  tacky::omemo::ratchet store to_bytes | refill_prekeys |
                       rotate_signed_prekey | forget_previous_signed_prekey |
                       free  STORE
  tacky::omemo::ratchet store identity | bundle  STORE ?-profile PROFILE?
  tacky::omemo::ratchet store sign STORE BYTES ?-profile PROFILE?   -> SIG
  tacky::omemo::ratchet fingerprint KEY ?-profile PROFILE?          -> 64 hex digits
  tacky::omemo::ratchet verify KEY BYTES SIG ?-profile PROFILE?     -> 1|0
  tacky::omemo::ratchet identity_convert KEY -from PROFILE -to PROFILE -> KEY
  tacky::omemo::ratchet session initiate STORE -identity KEY
                       -signed_prekey {id N key KEY signature SIG}
                       ?-prekey {id N key KEY}? ?-profile PROFILE? -> SESSION
  tacky::omemo::ratchet session restart SESSION STORE -identity KEY
                       -signed_prekey {id N key KEY signature SIG}
                       ?-prekey {id N key KEY}?                  -> ""
  tacky::omemo::ratchet session accept STORE BYTES ?-profile PROFILE?
                       -> {session SESSION key_material BYTES used_prekey N}
  tacky::omemo::ratchet session profile SESSION              -> PROFILE
  tacky::omemo::ratchet session encrypt_key SESSION STORE MATERIAL
                       -> {bytes BYTES prekey 0|1}
  tacky::omemo::ratchet session decrypt_key SESSION STORE BYTES PREKEY
                       -> {key_material BYTES used_prekey N}
  tacky::omemo::ratchet session lookahead SESSION BYTES PREKEY
                       -> {derive N fits 0|1 step 0|1 fresh 0|1}
  tacky::omemo::ratchet session prekey_lookahead BYTES ?-profile PROFILE?
                       -> the same, for a key exchange with no session
  tacky::omemo::ratchet session wants_heartbeat | restart_pending |
                       remote_identity | to_bytes |
                       free  SESSION;  from_bytes BYTES      -> SESSION
  tacky::omemo::ratchet session prekey_identity BYTES ?-profile PROFILE? -> KEY
  tacky::omemo::ratchet payload seal PLAINTEXT -> {iv IV ciphertext BYTES key_material BYTES}
  tacky::omemo::ratchet payload seal PLAINTEXT -profile v2 -> {ciphertext BYTES key_material BYTES}
  tacky::omemo::ratchet payload open MATERIAL IV CIPHERTEXT ?-profile PROFILE? -> PLAINTEXT
```

The contract, what each returns and when to persist what, is README.md here and the header; everything OMEMO means beyond the ratchet is tacky/xmpp/modules/omemo.tcl. This file converts: byte arrays to pointers and lengths, dicts to the header's fixed-size arguments, handles to the ABI's opaque pointers, and results back.

Results of a length only the ABI knows are fetched twice: first with no room, which reports the size and changes nothing (the header promises it, even of a decrypt that would advance a session), then into a byte array of that size. The ratchet's steps (accept, encrypt_key, decrypt_key) are asked into STEP_ROOM bytes of stack first, which their results fit, so a step runs once and the pair is only their fallback.

Errors raise with -errorcode {TACKY tacky::omemo \<code\> \<NAME\>}, the ABI's status and its TACKY_OMEMO_E\_\* name without the prefix (RANDOM, ENCODING, CRYPTO, STATE, NULL, LENGTH, IDENTITY, GAP, PREKEY, INTERNAL; OTHER for a code this file does not know), and BAD_HANDLE for a handle this interpreter does not have.

Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ext/common.h, rule 1).

Commands: `tacky::omemo::ratchet::fingerprint`, `tacky::omemo::ratchet::identity_convert`, `tacky::omemo::ratchet::payload::open`, `tacky::omemo::ratchet::payload::seal`, `tacky::omemo::ratchet::session::accept`, `tacky::omemo::ratchet::session::decrypt_key`, `tacky::omemo::ratchet::session::encrypt_key`, `tacky::omemo::ratchet::session::free`, `tacky::omemo::ratchet::session::from_bytes`, `tacky::omemo::ratchet::session::initiate`, `tacky::omemo::ratchet::session::lookahead`, `tacky::omemo::ratchet::session::prekey_identity`, `tacky::omemo::ratchet::session::prekey_lookahead`, `tacky::omemo::ratchet::session::profile`, `tacky::omemo::ratchet::session::remote_identity`, `tacky::omemo::ratchet::session::restart`, `tacky::omemo::ratchet::session::restart_pending`, `tacky::omemo::ratchet::session::to_bytes`, `tacky::omemo::ratchet::session::wants_heartbeat`, `tacky::omemo::ratchet::store::bundle`, `tacky::omemo::ratchet::store::forget_previous_signed_prekey`, `tacky::omemo::ratchet::store::free`, `tacky::omemo::ratchet::store::from_bytes`, `tacky::omemo::ratchet::store::identity`, `tacky::omemo::ratchet::store::new`, `tacky::omemo::ratchet::store::refill_prekeys`, `tacky::omemo::ratchet::store::rotate_signed_prekey`, `tacky::omemo::ratchet::store::sign`, `tacky::omemo::ratchet::store::to_bytes`, `tacky::omemo::ratchet::verify`

## tacky::media::rtc (ext/media)

media.c - Tcl 9 extension: libtacky's one native media binding, over the media library's C ABI (tacky-media/include/tacky_media.h), as the package `tacky::media::rtc` (view.c is `tacky::media::view`); until 2026-10-07 the packages were `tackymedia::rtc` and `tackymedia::view` and the errorcodes {ATCL tackymedia::rtc ...}.

The header is the C form of the tacky::media contract (tacky/media/media.tcl), so this file only converts: Tcl values to C strings, enums and byte buffers on the way in, and every tacky_media_event to one Tcl callback in the contract's event shape on the way out. What the peers, tracks, devices and data channels do is the implementation's; tacky/media/media_native.tcl registers the backend over these commands.

Any implementation of the header can sit behind it: the libtackymedia this extension is linked against (libdatachannel + rtc-ma + rtc-mv), or a library named with `open -lib PATH`, loaded with dlopen and reached through the same table of function pointers (Api below) -- libtackymedia_webrtc.so, the implementation over libwebrtc. Built with -DTACKYMEDIA_NO_LINKED (a MEDIA_BACKEND=webrtc build, which has no libtackymedia) it links none, and every open names its library; ::tacky::media::rtc::linked says which build this is (1 or 0).

```
  tacky::media::rtc::open -command CMD ?-lib PATH? ?-frame-dir DIR?
                          ?-sanitize-sdp BOOL?                    -> handle
  tacky::media::rtc::close H
  tacky::media::rtc::status H          -> {abi name peers frameDir}
  tacky::media::rtc::capabilities H    -> {flag 0|1 ...}, every flag of
                                          the ABI minor spoken
  tacky::media::rtc::codecs H          -> {audio {opus} video {vp8}}
  tacky::media::rtc::payload-types H   -> {audio {{id name clockrate channels}}
                                           video {{id name clockrate}}}
  tacky::media::rtc::enumerate-audio-devices H
                                       -> {capture {{name id default}} playback {...}}
  tacky::media::rtc::enumerate-cameras H -> {{name id facing} ...}
  tacky::media::rtc::log-level LEVEL ?CMD?

  tacky::media::rtc::create-peer H PC ?-ice-servers L? ?-data B? ?-role R?
                                 ?-disable-video B? ?-bind-address A?
  tacky::media::rtc::close-peer H PC
  tacky::media::rtc::add-track H PC TRACK ?-kind K? ?-direction D?
  tacky::media::rtc::set-local-description H PC ?-sdp S? ?-type T?
  tacky::media::rtc::set-remote-description H PC -sdp S -type T
  tacky::media::rtc::add-remote-candidate H PC -candidate C ?-mid M?
  tacky::media::rtc::open-data-channel H PC ?-label L?
  tacky::media::rtc::send-data H PC BYTES
  tacky::media::rtc::buffered-amount H PC -> bytes
  tacky::media::rtc::close-data H PC
  tacky::media::rtc::attach-audio H PC TRACK ?-input ID? ?-output ID?
                                  ?-input-volume V? ?-output-volume V?
  tacky::media::rtc::set-audio-device H PC -kind capture|playback -id ID
  tacky::media::rtc::set-audio-volume H PC -kind capture|playback -volume V
  tacky::media::rtc::attach-video-sender H PC TRACK ?-device-id ID?
  tacky::media::rtc::attach-video-receiver H PC TRACK
  tacky::media::rtc::set-video-enabled H PC -on B
  tacky::media::rtc::set-video-device H PC -id ID
  tacky::media::rtc::open-preview H NAME ?-device-id ID?
  tacky::media::rtc::close-preview H NAME
  tacky::media::rtc::set-frame-transform H PC FN CTX
                                  (ABI 1.6) FN and CTX two addresses as
                                  integers, a frame transform's function
                                  and context, handed over by another
                                  native library's binding; FN 0 clears
  tacky::media::rtc::set-codec-preference H PC -kind K -codecs L  (ABI 1.6)
  tacky::media::rtc::stats H PC        -> dict of tacky_media_stats
  tacky::media::rtc::test-camera H     -> dict open opens users preview
  tacky::media::rtc::test-screen H     -> dict open users
  tacky::media::rtc::test-streams H PC -> dict preview incoming
```

The last three are the test hooks libtackymedia_webrtc exports beside the header (its src/test_hooks.h: the shared camera's and screen's state, a pc's frame counts), looked up by name when a library is opened by path and refused as UNSUPPORTED when it has none; the linked implementation has none.

The options are the contract's own, so the adapter passes what it is given.

Events go to `{*}CMD PC TYPE ?KEY VALUE ...?`, the keys media.tcl documents (sdp sdpType, candidate mid, state, track kind mid, track direction mid channel, kind id reason, op reason fatal ?kind? ?sdpType?, state label, bytes, nothing, kind id reason), so the adapter hands them to ::tacky::media::emit as they are. They are delivered on the thread that opened the backend, from its event loop: tacky_media_poll_fd is watched with Tcl_CreateFileHandler and each readable drains the queue with tacky_media_poll(b, 0), which never blocks -- so tacky_media_wakeup, for a poll that waits, has nothing to wake. An implementation without a descriptor is polled from a timer instead, and so is every one on Windows, where Tcl has no file handlers (tacky-media's poll_fd is -1 there anyway); a library by path is opened with LoadLibraryW there (the dlfcn shim below).

A refusal (a negative TACKY_MEDIA_E\_\*) is a Tcl error with -errorcode {TACKY tacky::media::rtc \<code\> \<NAME\>}, NAME the code without its prefix (INVALID, CLOSED, UNSUPPORTED, NOMEM, EXISTS, STATE, VERSION, FAILURE), or LOAD for a library that would not load. What goes wrong after a call was accepted is an `error` event, as the header says.

Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ext/common.h, rule 1).

Commands: `tacky::media::rtc::add-remote-candidate`, `tacky::media::rtc::add-track`, `tacky::media::rtc::attach-audio`, `tacky::media::rtc::attach-video-receiver`, `tacky::media::rtc::attach-video-sender`, `tacky::media::rtc::buffered-amount`, `tacky::media::rtc::capabilities`, `tacky::media::rtc::close`, `tacky::media::rtc::close-data`, `tacky::media::rtc::close-peer`, `tacky::media::rtc::close-preview`, `tacky::media::rtc::codecs`, `tacky::media::rtc::create-peer`, `tacky::media::rtc::enumerate-audio-devices`, `tacky::media::rtc::enumerate-cameras`, `tacky::media::rtc::log-level`, `tacky::media::rtc::open`, `tacky::media::rtc::open-data-channel`, `tacky::media::rtc::open-preview`, `tacky::media::rtc::payload-types`, `tacky::media::rtc::send-data`, `tacky::media::rtc::set-audio-device`, `tacky::media::rtc::set-audio-volume`, `tacky::media::rtc::set-codec-preference`, `tacky::media::rtc::set-frame-transform`, `tacky::media::rtc::set-local-description`, `tacky::media::rtc::set-remote-description`, `tacky::media::rtc::set-video-device`, `tacky::media::rtc::set-video-enabled`, `tacky::media::rtc::stats`, `tacky::media::rtc::status`, `tacky::media::rtc::test-camera`, `tacky::media::rtc::test-screen`, `tacky::media::rtc::test-streams`

## tacky::media::view (ext/media)

view.c - Tcl 9 extension tacky::media::view: blit a video frame stream into a Tk photo image.

```
  tacky::media::view::open NAME PHOTO   -> handle
  tacky::media::view::close HANDLE
```

NAME is a videoChannel event's `channel` name ({kind stream name NAME}): the stream an implementation of tacky_media.h writes in its frame directory, in rtc-mv's wire format (rtc-mv/include/rtcmv.h), which every implementation writes. Reading it takes rtc-mv's reader alone (rtcmv_stream_connect and the rtcmv_frame_reader\_\* functions out of librtcmv.a), not the binding: the viewer works on any stream whoever wrote it. A package apart from tacky::media::rtc so that one stays Tk-free for the hosts without a GUI (tackyd-json, the embedded library); only a Tk client loads this. It was another_rtc::view, ext/another_rtc/video, until the bindings over the engines gave way to tacky::media::rtc.

The stream is a Tcl channel with a readable handler: whenever bytes arrive they go through the frame reader, and the newest completed frame is converted I420 -\> RGBA (the same BT.601 integer math as quack_qml's VideoSurface) and handed straight to Tk_PhotoPutBlock. No timer, no GPU surface (would need something like Togl).

Errors raise with -errorcode {TACKY tacky::media::view \<code\> \<NAME\>}, the codes tacky_media.h gives the same refusals (mirrored below: this file needs only rtcmv.h): INVALID (-1) for a handle that is not a view of this interp, FAILURE (-8) for a stream that will not open. Until 2026-10-07 they were {TACKYMEDIA invalid-handle} and {TACKYMEDIA failure}.

Commands: `tacky::media::view::close`, `tacky::media::view::open`

## sqlite3 (ext/sqlite3)

The stock SQLite Tcl package, built over SQLCipher (the store's encryption): its commands are SQLite's, documented at https://sqlite.org/tclsqlite.html.

# Supported features

## Supported features

Status, per specification:

- 🔴 **TODO**: not implemented yet (at most stubbed or referenced).
- 🟡 **WIP**: implemented but not finished (parts of the spec missing, known bugs) or not fully covered by tests.
- 🔵 **MOSTLY**: implemented and its tests pass, but not verified by hand against real servers and clients.
- 🟢 **DONE**: verified and stabilised. Only a maintainer sets this, by hand.
- ⛔ **NOT SUPPORTED**: deliberately not implemented, and not planned.

The statuses come from a code-and-test audit on 2026-10-01, revised on 2026-10-02 and, with the coverage push, on 2026-10-05. OMEMO speaks OMEMO 0.3 and OMEMO 2 (`urn:xmpp:omemo:2`, with XEP-0420), both ways, under one identity per device (2026-10-10).

The rows named `urn:tacky:*` are libtacky's own extensions. Each one, and those with no row of their own (the mute list, the seal keys, the people directory and more), is specified in a file under `docs/protocol/`, indexed in `docs/protocol/README.md`.

| Spec | Description | Status |
|---|---|---|
| RFC 1928 | **SOCKS5 proxy, Tor and I2P.** An account's `proxy` (`socks5://[user:pass@]host:port`, RFC 1929's login), `tor` (at the proxy or 127.0.0.1:9050, a random login per account so each gets circuits of its own) or `i2p` (I2P's SOCKS proxy, at the proxy or 127.0.0.1:4447, no login made up; an .i2p server resolves there) carries every connection it makes: the XMPP link (no SRV or host-meta lookup around it: the host named, or the domain on 5222; WebSocket too) and every HTTP transfer of the account, redirects included. Hosts are named to the proxy, never resolved here; nothing falls back to a direct connection. Calls and group calls are refused and a direct transfer rides SOCKS5 through the server's XEP-0065 proxy, reached through the account's proxy, or IBB, since ICE would go around the proxy (no listener and no direct SOCKS5 candidate either); a route set ends the calls, data-channel transfers and SOCKS5 transfers set up without it under way. Not in the browser build, whose WebSocket is the page's. | 🔵 MOSTLY |
| RFC 4616 | **PLAIN SASL.** Offered only over TLS, and only when no SCRAM mechanism is available (via the `sasl` crate). | 🔵 MOSTLY |
| RFC 5122 | **XMPP URIs.** One strict `xmpp:` parser (authority, path, query, fragment; RFC 3986 percent-decoding, `+` kept, non-UTF-8 refused) and builder, used for roster invitations and device-link logins and, since 1.2.0, every query type of XEP-0147's registry (`account parse_uri`). The `roster`, `register` and `login` query types are acted on; the others are read for the host to act on. | 🔵 MOSTLY |
| RFC 5929 | **tls-server-end-point binding.** Computed from the server certificate with its own signature hash (SHA-256 for MD5/SHA-1, and for Ed25519/Ed448, which name none and which RFC 5929 leaves undefined: the choice other XMPP implementations make), none for a signature algorithm it does not know, on the native transports (tacky-core `certtrust.rs`). Used for SCRAM-*-PLUS when the server's XEP-0440 list names `tls-server-end-point` and not `tls-exporter` (ejabberd names the end point alone), and by HT-SHA-256-ENDP FAST tokens. | 🔵 MOSTLY |
| RFC 6120 | **XMPP Core.** Sans-io stream: mandatory STARTTLS, SASL, resource binding, stream errors (the redial backs off across the same one after each bind), bound-JID check, stream header and bind-reply checks, `<see-other-host/>` redirects; unhandled IQs answered service-unavailable. An XML console per account (`account xml_console`, `<XmlConsole>` events) shows the whole stream with SASL/FAST secrets, the resume id and passwords redacted, never stored or logged, and the session reports what it negotiated (`account server_info`'s connection block, `conn status`'s link). | 🔵 MOSTLY |
| RFC 6121 | **IM and Presence.** Roster fetch, versioning (when advertised, and on any Bind 2 session, whose get goes before the server's own post-auth features) and pushes (from no `from`, our own bare JID or our server's bare domain); subscriptions and pre-approval; per-resource presence. | 🔵 MOSTLY |
| RFC 7395 | **WebSocket.** Native and browser transport, `xmpp` subprotocol, `<open/>`/`<close/>` framing with the `<open/>` checked, `see-other-uri` redirects (wss:// never downgraded); SCRAM there says gs2 `n` when not offered -PLUS, the TLS being the HTTP server's and not the XMPP server's to bind (ejabberd refuses `y` over wss://). | 🔵 MOSTLY |
| RFC 7590 | **TLS.** rustls, TLS 1.2/1.3, WebPKI against the XMPP domain plus user pins; no plaintext fallback. | 🔵 MOSTLY |
| RFC 7622 | **Address format.** JIDs split, length- and character-checked and prepared in Tcl: width mapping and case folding (an `xn--` A-label kept as written, so 0.9.9-alpha1's stored JIDs are found, and compared as the U-label it spells), and since 1.3.0 NFC and the PRECIS check (RFC 8264 section 8 with RFC 5892's exceptions and contextual rules) from tacky-core's ICU4X tables (`tacky::core::text::normalize`, `::precis`): a part with an unassigned, default-ignorable or control code point, an unjoined Hangul jamo or a joiner out of its context is no JID we write (`jid why`: an account's JID, our nick in a room), nor a localpart with a compatibility form (henryⅣ), while the receive gate (`jid valid`) refuses only what stringprep refuses too (a noncharacter, a control character, the separators), so an occupant or contact a stringprep server named with a middle dot, a tatweel or a Hangul filler is kept; a decomposed JID is the precomposed one everywhere (test_jid.tcl, test_muc.tcl, the crate's text tests). Missing: a received JID is not held to PRECIS (the servers prepare with stringprep); a host method's JID argument is checked as a received one, since it is mostly an address the host was told; a localpart's symbols and punctuation are let through (IdentifierClass refuses them; the servers' nodeprep registers them), the directionality rule (RFC 5893) and IDNA 2008's own domain rules are not applied, ZWNJ's joining-type context is not read, and a build without the core extension prepares without NFC or PRECIS. | 🔵 MOSTLY |
| RFC 7677 | **SCRAM-SHA-256(-PLUS).** Preferred mechanism (RFC 5802 core via the `sasl` crate), then SCRAM-SHA-1(-PLUS); the GS2 downgrade flag `y` (RFC 5802 §6) on a TCP stream that could bind and was offered no -PLUS, `n` on a WebSocket stream or one with nothing to bind. The server's iteration count is answered from 1 to 1 000 000; since 1.2.11, on a stream whose certificate only the user's exception accepts, fewer than 4096 ends the sign-in before any proof is sent. | 🔵 MOSTLY |
| RFC 9266 | **tls-exporter binding.** Channel binding for SCRAM-PLUS and FAST over direct TLS, STARTTLS and native wss://, on TLS 1.3 only; a FAST `-EXPR` token issued earlier is still presented over TLS 1.2 with that connection's exporter, and nothing new is bound to it. Not available in the browser build. | 🔵 MOSTLY |
| XEP-0004 | **Data Forms.** Parse, fill, validate and serialize forms, including reported/items tables, options, media, var-less fields and cancel forms. | 🔵 MOSTLY |
| XEP-0012 | **Last Activity.** Asked since 1.1.5: `roster last_activity -jid` sends `jabber:iq:last` to a contact's bare JID (its server, or a gateway for its users), a full JID or a server and answers {seconds status}, a refusal in words. Not answered for us (our idle time is in presence, XEP-0319), and the contact row's `last_seen` is not filled from it. | 🔵 MOSTLY |
| XEP-0030 | **Service Discovery.** disco#info/#items queries (identities with xml:lang, extension forms kept); answers disco#info and disco#items for itself. `account server_info` gathers the server's identities, features and forms, the upload limit, push and our own caps into a 26-line checklist like Conversations' server info. | 🔵 MOSTLY |
| XEP-0045 | **Multi-User Chat.** Join, occupants, nick changes, subject, PMs, invites (a room we know vouches for its own; a contact's mediated invitation to an unknown room becomes a request for the user once the room's disco#info answers as a conference, else it is blocked; since 1.2.6 one naming the inviter by the room's own occupant JID, as a semi-anonymous room relays it, becomes such a request too, and is dropped untold when the room does not answer as one; such invitations kept in the archive while we were away are asked of the room the same way and become the same request, and more from a room whose request is pending merge into it; kept as messages with a pending/joined/declined state and answered with `muc accept_invite` / `decline_invite`), owner/admin forms with refusals reported, voice requests and approval, kick/ban, destroy, room disco info, affiliation notices. A relayed invite's decline goes to the inviter as the room named it, an occupant JID whole (since 1.2.0; 7.8.2 lets a room name the inviter so). Before a join the room is asked for our reserved nick (7.12, `x-roomuser-item`, once a session, beside its disco#info, so the join waits for neither; since 1.2.6 not the rooms of a service one of whose existing rooms refused the node, as ejabberd's do), and a join refused its nick (conflict, or not-acceptable from a room locking nicks down) enters once more under the reserved one (since 1.2.0). A decline or a voice request is believed only from the bare JID of a room we are in or keep; anything else is reported as Blocked. A room's XEP-0158 challenge on a join holds it; its proof of work is solved without the host. | 🔵 MOSTLY |
| XEP-0047 | **In-Band Bytestreams.** IQ open/data/close, seq check with wrap, block-size cap, sender bound, either side may close. The optional message-stanza form is refused. | 🔵 MOSTLY |
| XEP-0048 | **Bookmarks.** The fallback bookmark store for a server without PEP bookmarks (neither XEP-0402's `#compat` nor PEP with publish-options on the account; a XEP-0402 or XEP-0411-converting server never sees it): `<storage xmlns='storage:bookmarks'/>` in XEP-0049 private storage, fetched on connect and written back whole on every change, with jid, name, autojoin, nick and password; `<url/>` elements, other clients' elements and a conference's foreign children (kept as the row's extensions) written back unchanged; the same rows, events and autojoin as XEP-0402, `bookmarks storage` saying which is in use, chosen again at every connect. A deprecated XEP; private storage pushes nothing, so another device's change is seen at the next connect, and a rewrite replaces one made since our fetch. | 🔵 MOSTLY |
| XEP-0049 | **Private XML Storage.** `jabber:iq:private` get and set, used only for the XEP-0048 bookmarks fallback (internal, no API of its own). A deprecated XEP, superseded by XEP-0223's private PEP nodes wherever the server has them. | 🔵 MOSTLY |
| XEP-0050 | **Ad-Hoc Commands.** Client side: list and run multi-stage commands with forms (validated before submit), notes and errors. | 🔵 MOSTLY |
| XEP-0054 | **vcard-temp.** Fetches and edits own vCard (name, nick, photo), keeping other fields; reads others' names. Since 1.1.7 also one half of the profile (`vcard get`/`set`, docs/modules/vcard.md): every mapped field read from anyone's vcard-temp and merged under XEP-0292's item, and written as the mirror of our vCard4 item (whole when public, FN, N and NICKNAME alone when contacts only), skipped where the server converts (XEP-0398). A failed fetch of our own vCard (anything but item-not-found) publishes nothing. | 🔵 MOSTLY |
| XEP-0055 | **Jabber Search.** Directory discovery and search, by data form or legacy fields, plus a server-side directory component and the people directory (tacky/xmpp/directory, `tackyd directory`): search by name, phone number or personal code over an opt-in listing (urn:tacky:directory:0) and an imported registry. Since 1.2.0 `muc search` asks a room itself (a gateway's group) for its members by name, for a mention picker reaching members without presence. | 🔵 MOSTLY |
| XEP-0059 | **Result Set Management.** A generic RSM helper; paging (max/before/after) for MAM queries, and disco#items listings followed page by page. | 🔵 MOSTLY |
| XEP-0060 | **Publish-Subscribe.** Client: publish with options (private nodes reconfigured on precondition-not-met), retract, fetch, and items/purge/delete/configuration events routed per node. Since 1.2.0 the generic client, on any service (the schema's `pubsub` module): subscribe, unsubscribe and subscriptions, create (instant nodes, create-and-configure), delete, purge, items (max_items, XEP-0059 pages, by id), publish with publish-options (our own PEP service with the configure-and-retry recovery), retract with or without notify, the configuration form read and set, and affiliations read and set; the subscriptions made are kept in the store, and a notification for a node no module reads is passed on as `pubsub <Notification>` only from a service and node the account subscribed to. Tested on ejabberd 26.09 mod_pubsub and Prosody 13's pubsub component (test_pubsub_generic.tcl). Missing: subscription options (§6.3), the owner's subscription management and pending-subscription approvals (§8.7, §8.8), collection nodes. | 🔵 MOSTLY |
| XEP-0065 | **SOCKS5 Bytestreams.** What the Jingle SOCKS5 transport (XEP-0260) stands on, since 1.1.0-beta1: the account's server's streamhost proxies (disco items with the identity proxy/bytestreams, each asked its streamhost; `jinglefile proxies`, `set_proxy`, `proxy`), activation of a stream at one, the DST.ADDR SHA1(SID + requester + target), a SOCKS5 client (through the account's proxy when it has one) and a listener of our own for the direct candidates (on the address of the route to the server, only while a session wants it; the setting `file_transfer_ports` "LOW-HIGH" picks its port; no authentication, CONNECT with the hash, anything else refused). XEP-0065 on its own (an SI stream, `http://jabber.org/protocol/bytestreams` advertised) is not spoken. Tested against ejabberd's mod_proxy65 on the rig. | 🔵 MOSTLY |
| XEP-0066 | **Out of Band Data.** `jabber:x:oob` sent with shares and read on receipt (https/aesgcm only); never sent in the clear beside an OMEMO ciphertext. Automatic downloads (`file download -auto`, `http download -auto`) follow one never/own-server/foreign/contacts policy; since 1.2.2 a room's occupant is no contact (a room's pictures and stickers are not fetched by themselves), a service of our own server (the sticker catalogue's pubsub service) is one, the older `everyone` is `contacts` (rewritten in the store), and the permissive `anyone` is documented as not for users; since 1.2.5 `contacts` means mutual contacts (subscription both), for stickers too. | 🔵 MOSTLY |
| XEP-0068 | **Field Standardization for Data Forms.** `FORM_TYPE` kept and checked in forms, caps, MAM, push, registration, CAPTCHA and upload limits. | 🔵 MOSTLY |
| XEP-0077 | **In-Band Registration.** Registration (form or legacy) with answers matched to requests, password change (retried once through the server's changepassword form), account removal (a `<remove/>` with no `to`, answered by the result from the server, the bare JID or the session's own full JID as ejabberd sends it, or by the server ending the stream as 3.2 says; the account then disabled, never redialled); registering with a service such as a gateway (`gateway registration`, `register`, `unregister`: the form or legacy fields, `<registered/>`, `<remove/>`, a next form carried in an error as 3.3 has it). | 🔵 MOSTLY |
| XEP-0080 | **User Location.** Version 1.9. Over PEP (`geoloc`): publish (lat, lon, accuracy, text, locality, country, timestamp) and stop (an empty `<geoloc/>`), only to an allowed list: every publish carries publish-options access_model=whitelist (a node under another model is reconfigured first, never published bare) and the list's JIDs are made the node's members (`set_allowed`) before the item goes out, a member no longer listed taken off by deleting the node and publishing afresh (ejabberd 26.09 keeps delivering to a reader's own subscription after an affiliation of none or outcast); refused when the server lacks PEP, does not advertise publish-options, cannot make the node a whitelist, or cannot read and set affiliations. Contacts' and our own other devices' locations received (+notify on Prosody; on ejabberd 26.09, which tells a whitelist's readers only by subscription, after `geoloc fetch`, which reads the node and subscribes), kept per JID across restarts, `<Changed>`. In a message: `message send_location` sends a `<geoloc/>` with a geo: URI body, and a received `<geoloc/>` or a body that is only a geo: URI is stored with content type `location`. Since 1.1.5 a share carries the XEP-0428 whole-body fallback for the geoloc namespace and `send_location -name -address` a venue (<description/>, <text/>, the body "Name, Address" over the geo: URI); a received venue's description, street, locality, postal code, country and http(s) uri are read (content name, address, uri), and a live location (urn:tacky:live-location:0) is moved by its sender's corrections with no revision kept. Missing: alt, speed and the other fields; sending a live location. | 🔵 MOSTLY |
| XEP-0082 | **Date and Time Profiles.** DateTime parsing and formatting with fractions and offsets. | 🔵 MOSTLY |
| XEP-0084 | **User Avatar.** Publish and receive PEP avatars; the PNG picked among renditions, https url renditions fetched (four at once per account, the rest queued; one that gives no image followed by the data node's item under its id, since 1.2.11); SHA-1 verified, cached per hash, fetched once per (jid, hash) however often the metadata is told (Prosody notifies twice), 1 MiB cap. | 🔵 MOSTLY |
| XEP-0085 | **Chat State Notifications.** Typing states in 1:1 chats, room PMs and rooms, `<active/>` on sent bodies, §5.1 support negotiation. | 🔵 MOSTLY |
| XEP-0092 | **Software Version.** Queries a peer's version, and the server's for `account server_info` (bounded at 5 s). Private by default (`software_version_private`): queries are refused with service-unavailable; set to 0, name and version go only to roster contacts and our own resources. The OS is never sent. | 🔵 MOSTLY |
| XEP-0100 | **Gateway Interaction.** Gateway discovery, `jabber:iq:gateway` prompt and translate; registering and unregistering through `jabber:iq:register` (`gateway registration`, `register`, `unregister`), the gateway then added to the roster with its subscribe approved ahead (4.1), and on unregistering it and its users removed from the roster (4.3); a completed ad-hoc `register` takes the same roster steps. With `messages_from_strangers` at 0, a user of a gateway the account is subscribed to (the gateway's bare domain JID in the roster at to or both) is not a stranger, roster item or not, as mod_block_strangers's `allow_transports`; whatever that setting, such a user's `subscribe` is approved without asking the host and asked back unless we have or asked for its presence, so it ends at both (`roster <Subscribe>` says `preauth` 1), a JID the account blocks never so. A gateway contact whose JID answers XEP-0313 is read as an archive of its own (see XEP-0313). | 🔵 MOSTLY |
| XEP-0103 | **URL Address Information.** `<url-data/>` as a file-sharing source. | 🔵 MOSTLY |
| XEP-0107 | **User Mood.** Version 1.2.2. Publish (one of the XEP's values, or `undefined` for a text alone, with an optional text and an optional more specific mood, the XEP's namespaced child of the value: `-specific`/`-specific_ns`) and clear (an empty `<mood/>`) our mood over PEP at the default access model (presence); contacts' and our own other devices' moods received (+notify), kept per JID across restarts, `<Changed>`; a malformed specific mood left out, a text cut at 1024 characters. An optional expiry (`-expires`, `urn:tacky:pep-expiry:0` below). Our presence `<status/>` follows our mood (its text, or its value in words) whichever device set it, unless an explicit status is set (`presence set -follow_mood`); with no mood, the activity's (XEP-0108). Since 1.1.7 the `status` module makes it one status per person for every client: `status set -emoji -text` publishes `<undefined/>` with the text "EMOJI TEXT" (so Gajim, Conversations, Monal, Movim and converse.js, which read only presence `<status/>`, see it on every device of ours), and `status get` / `<Changed>` and the chat list's `status` read a contact's mood, else activity, else the presence status of the device they used last that has one. | 🔵 MOSTLY |
| XEP-0108 | **User Activity.** Version 1.3. `activity set` (a general category, a specific activity the XEP lists under it or `other`, a text, an optional expiry as the mood's) and `clear` (an empty `<activity/>`) over PEP at the default access model (presence); contacts' and our other devices' activities received (+notify), kept per JID across restarts, `<Changed>`; an unknown category ignored, a specific activity not under its category left out. Our presence `<status/>` follows the activity (its text, else the specific or general activity in words) when it follows the mood and there is no mood to show; an explicit status wins. Missing: specific activities of another namespace (the XEP's extension) are neither sent nor read, and `<text/>` carries no xml:lang. | 🔵 MOSTLY |
| XEP-0114 | **Jabber Component Protocol.** Component handshake; the directory role runs as a component: that is the older personal-code lookup of tacky/xmpp/modules/directory.tcl (`tacky_directory`, a connection in component mode), not the people directory of tacky/xmpp/directory, which runs over tacky::xmpp::component (XEP-0055's row). | 🔵 MOSTLY |
| XEP-0115 | **Entity Capabilities.** Publishes a SHA-1 caps hash; verifies peers' hashes before caching (identities sorted field by field, forms included, ill-formed FORM_TYPE refused). | 🔵 MOSTLY |
| XEP-0118 | **User Tune.** Version 1.3.0. `tune set` (artist, length, rating, source, title, track, uri) and `clear` (an empty `<tune/>`) over PEP at the default access model (presence), published only when the host calls them (it feeds its player's track), rate-limited to one publish every 10 s, the last call winning (§4); contacts' and our other devices' tunes received (+notify), kept per JID across restarts, `<Changed>`; a bad length or rating read as none, a text cut at 1024 characters. The account setting `tune_notify` 0 takes `tune+notify` out of our caps and forgets the contacts' tunes. Missing: composer, date, genre, language, lyricist and performer (version 1.3's additions). | 🔵 MOSTLY |
| XEP-0128 | **Service Discovery Extensions.** Extended forms are read for caps hashes and handed to the host with disco#info answers (`disco info`'s `forms`). Our own disco#info carries them too (since 1.2.0): any entity's module or host registers one per FORM_TYPE on itself or a node (`disco form`, `disco remove form`), offered as a result form with its hidden FORM_TYPE after the identities and features, and the client publishes the XEP-0232 software information form under `software_info_public`; the caps ver hashes what is published (test_caps.tcl, test_disco_shared.tcl). | 🔵 MOSTLY |
| XEP-0147 | **XMPP URI Query Components.** `account parse_uri` reads every query type of the registry, strictly (RFC 5122's parser): `?roster;preauth=` invites and `?register`, acted on (`roster accept_invite`, `register`), the device-link login URI, and since 1.2.0 `message`, `join`, `invite`, `subscribe`, `unsubscribe`, `remove`, `vcard`, `command`, `disco`, `pubsub`, `recvfile`, `sendfile`, `unregister` and XEP-0434's `trust-message`, each with its address (bare where the type names an entity) and its registered keys in `params` (unknown keys dropped as §2 says; a control character outside a body, a value over 4096 characters or an invitee that is no address refused), for the host to act on with the user (`omemo apply_trust_uri` takes the trust-message link itself); a type outside the registry is refused. Tested in test_link.tcl. | 🔵 MOSTLY |
| XEP-0153 | **vCard-Based Avatars.** Photo hashes from contacts' and rooms' presence fetch the vCard, once per hash a connection; own presence always carries `x:update`, with the photo hash once known, re-sent when it changes. An update with no `<photo/>` keeps the avatar; only an empty one clears it. Deviation, deliberate: the photo hash kept from the last session goes out in the first presence of a connection, before our own vCard is fetched again (§4.2 says a client MUST NOT advertise it before then); it spares a phone's cold start a second presence once the fetch confirms it, and a changed hash is re-sent when the fetch tells (since 1.2.0, interop C12). | 🔵 MOSTLY |
| XEP-0156 | **Alternative Connection Methods.** The WebSocket endpoint is read from the domain's host-meta (wss:// only, verified HTTPS, no redirects), native and browser: the XRD at `/.well-known/host-meta`, and since 1.2.0 the JSON one at `/.well-known/host-meta.json` when the XML one is not there or names no wss:// endpoint (one deadline for both; not after a refused certificate, a timeout or a document over the bound); the browser waits 5 s for them, then takes `wss://<domain>/xmpp-websocket`, and a named endpoint that fails before opening gives way to that URL and back. Open issue: the browser runner itself is untested (only its URL choice is). | 🔵 MOSTLY |
| XEP-0158 | **CAPTCHA Forms.** Registration CAPTCHA images and SHA-256 proof-of-work solving, the proof of work answered by default when a form offers both (`register connect -challenge`, `set_challenge`, `<Form>`'s `challenges`); challenges arriving in a message (room join, held stanza) handed to the host and answered, a room's challenge holding its join until answered or expired; a proof of work in such a challenge from our server or a room we are joining solved and answered by the library (a room's only when its `from` field names that room, of at most 6 hex digits and for 60 s), the host told only when there is a CAPTCHA to answer; feature advertised. | 🔵 MOSTLY |
| XEP-0163 | **Personal Eventing Protocol.** `+notify` interest via caps, own-account-only nodes, full-JID events dropped; our server's PEP support checked before publishing. | 🔵 MOSTLY |
| XEP-0166 | **Jingle.** 1:1 sessions bound to the peer, errors in `urn:xmpp:jingle:errors:1`, initiator/responder checked; an action from a sender that is not the session's peer, or with an unknown sid, is unknown-session before any ack; every §7.2 action answered as the XEP has it, an unknown one bad-request. Calls tie-break crossing initiates and refuse transport-replace; since 1.2.0 they take and send content-add, content-accept, content-reject and content-remove for video in a running call on a backend that renegotiates (`remote`), and refuse content-add elsewhere (tests/client/test_calls_video.tcl). File transfers reject content-add, answer content-modify with the senders as they are, end on content-remove, refuse description-info and security-info unsupported-info and stray answers out-of-order; since 1.2.0 a session-info with a payload a transfer does not know is unsupported-info (an empty one, a ping, acked) and a responder's transport-replace crossing the initiator's own is refused tie-break (`<conflict/>`), the initiator's staying in charge. Interop with other clients' Jingle is exercised through XEP-0167 and XEP-0234 (see those rows; tests/interop/calls.md). | 🔵 MOSTLY |
| XEP-0167 | **Jingle RTP Sessions.** Audio/video descriptions to and from SDP (ptime, maxptime, bandwidth included), codecs filtered to the backend; session-info hold, mute, active and ringing applied on receipt (a `<mute/>` without `creator`, as Movim sends it, taken), hold and mute sent (`<unhold/>` and `<unmute/>` for coming back, which the XEP gives the same meaning as `<active/>`); `<ringing/>` is not sent, by design: a call is answered at the XEP-0353 proceed, so its session-initiate arrives already answered. A side with no microphone or speaker leaves the call up with a `<Warning>` naming it, and a device picked mid-call opens that side; on the datachannel backend rtc-ma is built without miniaudio's null backend, so a device that cannot open fails instead of playing silence. Since 1.2.0 a medium can be added to a call under way, as Dino and Conversations do it with `content-add`, on the `remote` backend (the host renegotiates; `<Renegotiated>`). Since 1.2.4 a peer that does not multiplex RTCP (Kaidan 0.16, no `<rtcp-mux/>`) gets RTCP on its own ICE component on the webrtc backend, and a first answer the backend refuses ends the call with `<failed-application/>` rather than ringing on. Missing: the same on the native backends (datachannel cannot renegotiate); not run live against another client (tests/interop/calls.md). | 🟡 WIP |
| XEP-0172 | **User Nickname.** Publishes, clears and receives nicks through PEP (newest item only), and reads the nick in subscription requests and in 1:1 messages (§4.2, §4.3): the newest one a person's own bare JID sent names their chat row and their messages while the roster has no name and they publish no nick; never a room's, a PM's or a relayed one, and never for a JID the roster names. | 🔵 MOSTLY |
| XEP-0176 | **Jingle ICE-UDP.** Candidates with credentials on every trickled transport-info, early candidates buffered, the peer's ICE restart followed (only when both ufrag and pwd are new; candidates under its known ufrag without a pwd applied). Not signalled: TCP candidates, our own restarts. | 🔵 MOSTLY |
| XEP-0184 | **Delivery Receipts.** Requested on 1:1 sends and answered (only to those who see our presence), together with the XEP-0333 `received` in one stanza and without a `store` hint; receipts found in MAM applied too. A bounce from the peer's side (type=error) fails the send even after our server's ack, and only then is a status sent. | 🔵 MOSTLY |
| XEP-0191 | **Blocking Command.** Support read from the server's disco#info, blocklist fetch, block/unblock, strictly validated pushes (from no `from`, our own bare JID or our server's bare domain; a user whose name begins with our domain is nobody's server), `<blocked/>` bounces reported. Since 1.1.9 a block, unblock or report of a JID at a gateway (a domain whose disco#info has a gateway identity and lists urn:xmpp:blocking, or urn:xmpp:reporting:1 for a report) is also sent to that gateway, which the account's server never tells; its refusal is blocking <GatewayError>. | 🔵 MOSTLY |
| XEP-0198 | **Stream Management.** Enable/resume (also inline in SASL2), durable-gated acks, replay of unacked stanzas (stanzas only: a console's other elements are neither counted nor replayed; after a stream error over a stanza the one written last is not replayed and its row fails with the condition, the rest are replayed once), a send window (5,000 stanzas, 32 KiB) that holds sends back until the acks come; a held resume id is always offered, so the server's `<failed h/>` trims the replay. A fresh session replays neither the old session's broadcast presence nor a request the old stream answered, and hands its room joins to the room module instead of writing them (the ready event's `rejoins`, judged against the rooms as they were left: a room left meanwhile is not joined again); a request the client gave up on (its timeout) is withdrawn from the queues and replayed by no session. | 🔵 MOSTLY |
| XEP-0199 | **XMPP Ping.** Answers pings and advertises the feature; pings the server as keepalive when there is no stream management; pings rooms for MUC self-ping. | 🔵 MOSTLY |
| XEP-0201 | **Message Threads.** `<thread parent/>` sent, parsed, stored and paged; per-chat thread lists. | 🔵 MOSTLY |
| XEP-0202 | **Entity Time.** Answers with the device's zone offset (±hh:mm) and UTC time (no fractions) and advertises the feature; told to roster contacts and our own resources only, like a told software version, and refused with service-unavailable to strangers, room occupants and servers. `caps time` asks a peer or the server its time and how far its clock is from ours (`offset_ms`, read at the round trip's midpoint). | 🔵 MOSTLY |
| XEP-0203 | **Delayed Delivery.** A stamp is trusted by how the stanza arrived, not by its sender-written `from`: our server's only in the offline flush after login and in the queue resent on a resumed stream (never earlier than that session's start), a room's only in its join history; never later than now. Since 1.3.0 both windows (each open until a live message, or 15 s without inbound traffic, 10 minutes at most) also refuse a stamp naming our server or account from more than a minute before the previous stream was last heard alive (the moment the drop stores, on the server's clock by its XEP-0202 offset; five minutes with no offset learnt): such a stamp is a peer's and the arrival time is used (test_message.tcl). Missing: inside a window a peer can still stamp its message with our server's name anywhere between that moment and now, which no rule here can tell from the flush's. | 🔵 MOSTLY |
| XEP-0215 | **External Service Discovery.** STUN/TURN servers fetched for calls; credentials requested for restricted services, cached until they expire. | 🔵 MOSTLY |
| XEP-0221 | **Data Forms Media Element.** Inline `cid:` media (checked against its cid), size hints and http(s) renderings handed to the host. | 🔵 MOSTLY |
| XEP-0222 | **Persistent Storage of Public Data via PubSub.** Since 1.2.1 the profile visibility of modern XMPP (`vcard set_visibility`, `vcard visibility`): contacts (everything at access_model presence), basic (the avatar's nodes and the nick's at open, the vCard4 item at presence) or public (all open); the nodes that exist are reconfigured, later avatar and nick publishes carry the model, the vCard4 item is published again with its vcard-temp mirror. | 🔵 MOSTLY |
| XEP-0223 | **Private PEP storage.** Bookmarks, the mute list (`urn:tacky:mute:0`), pinned messages (`urn:tacky:pins:0`), drafts (`urn:tacky:drafts:0`), the chat list's tags (`urn:tacky:tags:0`), the chat list's pinned chats (`urn:tacky:chatpins:0`), the chats marked unread (`urn:tacky:chatunread:0`, since 1.2.4), the per-chat OMEMO choice (`urn:tacky:omemo-chats:0`), the OMEMO trust decisions (`urn:tacky:omemo-trust:0`), a device link's OMEMO claim (`urn:tacky:omemo-link:0`) and read markers stored with whitelist and persistent options, a max_items that fits the node (1 for a whole-list item, max for one item per chat or device) and send_last_published_item never; never written without publish-options. The mute list, pins, drafts, tags, pinned chats, OMEMO choices and trust decisions go out as XEP-0477 items sealed to the account's own devices (`urn:tacky:sealed:1`). | 🔵 MOSTLY |
| XEP-0227 | **Portable Import/Export.** Export and import of the whole installation, plain or sealed with Argon2id and XChaCha20. Our vcard-temp is the `<vCard xmlns='vcard-temp'/>` child of `<user/>` (§4.7), read back on import (a photo or other binary property left out, as the store keeps it); each exported PEP node is configured at the access model it has (bookmarks whitelist, the vCard4 item open or presence as the profile's access says, the rest presence). | 🔵 MOSTLY |
| XEP-0231 | **Bits of Binary.** `<data/>` taken only when its bytes hash to its cid, for thumbnails, CAPTCHA and command images; our cids served and missing ones fetched over IQ and cached for max-age. | 🔵 MOSTLY |
| XEP-0232 | **Software Information.** Since 1.2.0 the client's disco#info carries the `urn:xmpp:dataforms:softwareinfo` form (XEP-0128), with `software` (the client's name) and `software_version` (the library's), never the OS, when the installation setting `software_info_public` is 1 (0 by default: unlike XEP-0092's answer, which goes to contacts at most, disco#info is anyone's to ask); turned on or off at once, the caps ver following (test_caps.tcl). Since 1.3.0 a peer's form in a verified caps answer is kept with its caps (`software`, `software_version`, `os`, `os_version` in the presence's `client`, 256 characters each at most), and `caps software_version` of a resource that has one answers from it (`source` softwareinfo) without asking XEP-0092, which it asks otherwise (`source` version). Missing: a peer that publishes no caps, or a room occupant (whose presence is the MUC module's), is still asked XEP-0092; the form's `icon` (XEP-0221 media) and `ip_version` are not read. | 🔵 MOSTLY |
| XEP-0234 | **Jingle File Transfer.** Push offers over a data channel, SOCKS5 bytestreams or IBB, each failing over to the next, on again since 1.1.0-beta1 and the user's choice since 1.1.0-rc3 (with `file_transfer_p2p` "1" `message send_file` goes direct in a one-to-one chat with a contact whose device speaks XEP-0234 and a transport we share; never a room, an occupant, oneself or a stranger; an OMEMO chat only under JET; any failure uploads instead; without the setting, or with "0", a file uploads, and goes direct only where the server takes no upload of it, "0" offering no SOCKS5 candidate of ours; since 1.2.9 a failed upload of any kind goes direct where it can while `file_direct_fallback` is on, the default, and with it off the row fails saying whether `message send_direct` can send it, never in a room or to a gateway's user); the session-initiate makes the receiver's row and the announcement (XEP-0447 with a XEP-0358 source) lands on it; the hash verified before a file is kept, a file with no hash we can compute kept marked unverified; a plain offer in a chat that writes OMEMO never fetched unasked; at most 8 incoming sessions per account and 32 in all, one more refused `resource-constraint`; a file can be requested again (served only to the full JID it went to) and an interrupted receive resumes with `<range/>` (`file request_direct` asks for the rest); `file <Update>`'s `transport` says which transport carried it (p2p, socks5 or ibb); the transports are the data channel, SOCKS5 (XEP-0260) and IBB, in the account's order (`jinglefile set_transports` and `transports`, since 1.1.0-beta1). Encrypted end to end in an OMEMO chat by JET (XEP-0391, XEP-0396 or our JET-OMEMO 2), and on a data channel the DTLS fingerprints sealed with OMEMO to a device advertising it (`urn:tacky:jingle:dtls-omemo:0`). No `<checksum/>` session-info follows the last byte (the offer's `<hash/>` already carries it; a receiver that verified on it may have ended the session, since 1.2.5). After the receiver's `<received/>` the sending side is done and keeps the session for the receiver's terminate, which it acknowledges (XEP-0166 6.7), ending it with its own `<success/>` 5 s later when none comes (since 1.2.0). XEP-0096 SI file transfer, which this replaces, is obsolete and not planned. | 🔵 MOSTLY |
| XEP-0237 | **Roster Versioning.** The roster get carries the stored `ver` (`""` on the first fetch) where the server advertised `urn:xmpp:features:rosterver`, and on any Bind 2 session, whose get goes before the server's own post-auth features; an empty result keeps the stored roster, a full one replaces it with its `ver` in one transaction, each push is applied and its `ver` stored after it. Per account, wiped with the roster and the account; `roster <Changed> -action clear` follows either answer. Not sent to a server that does not version. | 🔵 MOSTLY |
| XEP-0245 | **The /me Command.** A body beginning `/me ` (the space included) is marked `Message.me` in 1:1 chats, PMs and rooms, a correction judged by its new body; styling is parsed from the text after the command; notifications and the chat list's last line read `* <name> <rest>`; `message send` sends the command as typed. | 🔵 MOSTLY |
| XEP-0249 | **Direct MUC Invitations.** Sent and received, feature advertised, malformed invitations dropped. | 🔵 MOSTLY |
| XEP-0260 | **Jingle SOCKS5 Bytestreams Transport.** Since 1.1.0-beta1 the `socks5` transport of a direct file (`urn:xmpp:jingle:transports:s5b:1`), after the data channel and before IBB in the default order (`jinglefile set_transports`/`transports`): a direct candidate on our listener (unless the account goes through a proxy or `file_transfer_p2p` is "0") and the server's proxy, in the offer, accept, transport-replace or transport-accept; the peer's candidates tried best first (eight at most; none on an unspecified, multicast or broadcast address, none on the loopback unless our route to the server is, only proxy ones through an account's proxy), candidate-used/candidate-error, the higher priority nominated with a tie to the initiator's, a nominated proxy activated by its offerer (activated/proxy-error), then the bytes; under JET the ciphertext. A data channel that fails moves to it by transport-replace, and SOCKS5 that comes to nothing (both errors, a proxy error, a broken stream) moves to IBB, else the sender uploads. TCP only (mode udp is unsupported-transports). `file <Update>`'s `transport` says `socks5`. | 🔵 MOSTLY |
| XEP-0261 | **Jingle IBB Transport.** IBB for file transfer, including transport-replace after ICE failure or a SOCKS5 transport that came to nothing and, from the responder, in place of a data channel the account's proxy took away between the offer and its accept; the responder's block-size is honoured. | 🔵 MOSTLY |
| XEP-0264 | **Thumbnails.** Inline `cid:` thumbnails (≤ 160 px, 64 KiB) in SIMS and SFS shares; Jingle offers name theirs by cid, fetched over BoB. Since 1.2.5 an upload's SFS share (in the clear, and inside the OMEMO 2 envelope) names the same picture a second time as a `data:` URI when it is at most 16 KiB, which Dino and Kaidan draw; a peer's `data:` thumbnail (≤ 16 KiB) is read before any download. | 🔵 MOSTLY |
| XEP-0272 | **Multiparty Jingle (Muji).** Group calls as a mesh of Jingle sessions to the participants' real JIDs, in a group chat (Movim-style) or in a hidden members-only room of the call's own (Dino-style): `<preparing/>`, the room's payload types intersected by codec, the joiner calling those in, our show and status kept on the Muji presence; an initiate that overtakes its sender's presence is held until it arrives, participants who announced at once are connected after a wait, crossing initiates settled by the lower sid, a leg that drops while both stay in dialled again; a call invite followed or asked about only when its room is on a service the chat could have used and has a hosted call's shape; semi-anonymous rooms warned about; a self-view for the whole call on backends with a shared camera; the whole call also as one snapshot (`groupcall <State>` and `get`: phase, every participant's leg, reason, warning, video stream, encryption verdict and SAS) for a host that draws from one; a leg's DTLS fingerprints sealed with OMEMO, as in a one-to-one call, where both ends announced their OMEMO device in the Muji presence (our own extension: Dino and Movim announce none and get plaintext). Since 1.2.0 the camera reaches every leg on the datachannel backend too (rtc-mv shares one capture among the senders; it reached the first leg only, a V4L2 device taking one streaming owner), and the wire was checked against Dino's and Movim's sources (Dino's presence and `<muji room/>` shapes in unit tests; tests/interop/calls.md). A hosted call's participants are its room's admins (Dino's choice too), so that any of them can let a late arrival in after the starter left; the price is that an admin may ban a member. Missing: a live call against Dino, Movim or Conversations (tests/interop/calls.md says how); video added mid-call by a Dino participant's `content-add` is rejected (XEP-0167's row). | 🟡 WIP |
| XEP-0277 | **Microblogging over XMPP.** Deferred (0.6.5), as XEP-0472's microblog profile, since 1.2.0 (the schema's `microblog` module; skeleton since 1.1.6): posts as Atom entries on the account's `urn:xmpp:microblog:0` PEP node, published with publish-options (access model, persist_items, max_items max) and edited in place keeping their `<published/>` and comments node, retracted with notify and their comments and attachments nodes deleted; `urn:xmpp:microblog:0+notify` advertised, a contact's or a followed person's posts told as `<Post>`/`<Retracted>` (a payload-less notification fetched); replies by `<thr:in-reply-to/>`, reposts by `<link rel='via'/>`, media as enclosures; each post's comments node `urn:xmpp:microblog:0:comments/<id>` made on pubsub.<domain> open to everyone's comments and followed, `comment`, `comments`, `retract_comment`, `<Comment>`/`<CommentRetracted>`; the author confirmed against the publisher the service stamps (`verified`). Tested against ejabberd 26.09 and Prosody 13 (test_microblog.tcl in both suites); the wire format is the XEP's, not tried against Movim or another client. Since 1.3.0 the microblog's §5 metadata item (id 0, a `<feed/>`) is written after the account's first new post when the node lacks one, and `feed` reads it. Since 1.3.0 a post's place: `-geoloc {lat lon}` writes §6's XEP-0080 `<geoloc/>`, read back as MicroblogPost lat/lon. Since 1.3.0 `-xhtml` publishes §2.3.1's rich content (`<content type='xhtml'>`), and a post's xhtml is sanitised to XEP-0071's recommended profile, bounded. Since 1.3.0 `posts -after` pages forwards, and `posts_page` answers a page with the service's XEP-0059 `<set/>` (first, last, count). Since 1.3.0 a local store of posts: the feeds the account reads as its own (its microblog, a contact's, one followed) kept in the store's PEP item table, at most 512 a feed, filled from notifications and `posts` reads, `<Post>` told once per post and version, `posts`/`posts_page` answered from it while not connected. Missing: comments and attachments are not kept (read from the services each time); Prosody 13 does not page a node's items by RSM, so there `posts_page` answers the whole node at once. | 🔵 MOSTLY |
| XEP-0280 | **Message Carbons.** Enabled per session (or through Bind 2); only own-bare-JID wrappers unwrapped, OMEMO carbons included. `<private/>` on every stanza of an OTR secret chat, which is bound to one device each side; an OTR body in a carbon is dropped. | 🔵 MOSTLY |
| XEP-0292 | **vCard4 Over XMPP.** Since 1.1.7 (version 0.12.2): the profile on PEP node `urn:xmpp:vcard4`, item `current`, `urn:xmpp:vcard4+notify` advertised. `vcard get -jid` asks the item (`max_items` 1) and the vcard-temp at once and merges them (vCard4 wins whole, vcard-temp filling missing names), storing both; `vcard set` publishes at access_model presence (contacts, default) or open (public), read back off the node configuration, then mirrors into vcard-temp; the older vcard-temp writers carry their change into the item, but never echo back an item that already holds it (a server's own XEP-0398-style conversion, Prosody's mod_vcard_legacy), and our publishes go out one at a time so a retried one never lands after a newer one; `vcard <Changed>` on events, refreshes and photo-hash moves. Fields: fn, n, nickname, email, tel (tel: URI or text), url, impp, org, title, role, bday, note, tz (text or utc-offset), pronouns (RFC 9554), adr; every other element round-trips untouched. Reads Gajim's and Movim's shapes. Not done: the contacts' vCards of §4 (`urn:xmpp:contacts`), gender, photo (avatars stay XEP-0084). | 🔵 MOSTLY |
| XEP-0293 | **RTP Feedback.** `rtcp-fb` and `trr-int` mapped between SDP and Jingle. | 🔵 MOSTLY |
| XEP-0294 | **RTP Header Extensions.** `extmap` mapped to `rtp-hdrext` both ways: id, direction (as `senders`), parameters, session-level `extmap-allow-mixed`; out-of-range ids refused. | 🔵 MOSTLY |
| XEP-0297 | **Stanza Forwarding.** Forwarded wrappers for carbons and MAM; user-visible forwards, whose delay, author and peer are read like a sent forward's. Since 1.1.5 a forward of ours names the original's id on the inner message (and in a room its stanza-id), and a received inner message with no from but a XEP-0172 <nick/> shows that name as its author. Since 1.2.0 the inner message says `xmlns='jabber:client'` (§3.2). | 🔵 MOSTLY |
| XEP-0298 | **Coin.** Deferred (0.2). Conference information in Jingle: a mixer's `<conference-info isfocus/>` and the RFC 4575 documents saying who is on the call and what each sends (modules/coin.tcl, bounded). Since 1.2.0 (a skeleton in 1.1.6), as a participant: the peer's focus element in its session-initiate, session-accept or a session-info, and its conference-info IQs (with or without a `<jingle sid/>`) taken only from the call's peer, merged by version (full replaces, partial updates users and endpoints by entity, deleted removes), `calls conference_info` and `<ConferenceInfo>`; `urn:xmpp:coin:1` is advertised. Tested on the XEP's example (test_calls_coin.tcl). Since 1.3.0 a user whose entity is not an `xmpp:`, `sip:`, `sips:` or `tel:` URI (an `xmpp:` one read by the RFC 5122 reader to a valid JID) is dropped from the document with a log line, never handed to the host. Missing: we never mix or send documents ourselves (our group calls are XEP-0272 Muji); whose a user's URI is (the mixer's word) is not verified; untested against Dino's group calls. | 🟡 WIP |
| XEP-0300 | **Hash Functions.** sha-256, sha-512, sha3-256, sha3-512 and, since 1.3.0, blake2b-256 and blake2b-512 (tacky-crypto, RustCrypto's `blake2`) computed and advertised; every received hash in a function we compute is checked before a file is kept, a file with none kept marked unverified; expected hashes are kept per sender, so one sender's bogus hash cannot block another's file. Missing: builds without tackycrypto compute sha-256 alone; outgoing hashes are always sha-256 alone (a second function would be a second pass over every file). | 🔵 MOSTLY |
| XEP-0308 | **Last Message Correction.** Own corrections; peers' accepted by bare JID or occupant-id, in a room that vouches for none by the nick of an occupant present since the message came, live only (XEP-0308 §5, since 1.2.0); corrections arriving before their target held and applied, chains followed; a one-to-one message is found by its id attribute too where that differs from its origin-id (since 1.2.0); every earlier form kept while `preserve_history` is on, the default (`message revisions`, `Message.has_history`); feature advertised. | 🔵 MOSTLY |
| XEP-0313 | **Message Archive Management.** Account and room archives, RSM paging, catch-up, hole tracking, form discovery; results naming no open query dropped. A complete page that clears a hole answers the local rows the hole hid. A 1:1 contact whose caps name `urn:xmpp:mam:2` (a gateway's user) is an archive too: paging back past the start of ours continues there, opening the chat fills forwards from it (the first time, back from its newest, at most 200 messages or down to the oldest stored row, recovering what a client dropped between stored rows), deduplicated by message id and sender. | 🔵 MOSTLY |
| XEP-0317 | **Hats.** Since 1.2.0 (version 0.3.1; a skeleton since 1.1.6): an occupant's `<hats xmlns='urn:xmpp:hats:0'/>` is read from their presence into `Occupant.hats` (uri, title, hue; at most 32) wherever the room advertises urn:xmpp:hats:0, and dropped anywhere else, where it is the occupant's own word; `muc hats`, `assigned_hats`, `create_hat`, `destroy_hat`, `assign_hat` and `unassign_hat` run the room's `urn:xmpp:hats:commands:*` ad-hoc commands (executed, then the room's form sent back filled under its session; the URI goes into ejabberd's `hat` selection), a refusal or an error note reaching the caller in words. Tested against ejabberd 26.09 on the rig (make, list, assign, see on presence, list-assigned, unassign, destroy; a member refused). Prosody 13 puts hats in presence but runs no XEP-0317 commands (its community modules set them by the host's own commands). Not done, both optional in the specification: `hats#hash` does not cache the room's list, and no `xml:lang` alternative is chosen between. | 🔵 MOSTLY |
| XEP-0319 | **Last User Interaction.** Reads contacts' idle time and sends our own in presence; `urn:xmpp:idle:1` advertised. | 🔵 MOSTLY |
| XEP-0320 | **DTLS-SRTP in Jingle.** Fingerprint and setup role, optional OMEMO sealing (one-to-one calls, group-call legs whose ends both announced a device, and data-channel file transfers with a device advertising `urn:tacky:jingle:dtls-omemo:0`), SAS per call and per leg. | 🔵 MOSTLY |
| XEP-0333 | **Chat Markers.** markable/received/displayed in 1:1 chats, sent only to those who see our presence; archived markers applied on catch-up; own devices' markers move the read point. `received` stays (decided for 1.2.0, the interop runs of 2026-11-07): version 1.0.0 dropped it for XEP-0184's receipt, but we send it only in answer to a `<markable/>`, in the one stanza that carries the receipt when one was asked, so a 1.0.0 receiver (slixmpp in those runs, on all three servers) reads the receipt and ignores the element, while a peer written to the 0.x versions, which asks by `<markable/>` alone, still hears its message arrived; a `received` marker coming in counts as delivered either way. In rooms (since 1.1.14) each occupant's newest `displayed` marker is kept as who read how far (`message readers`, `<Readers>`); we send rooms none ourselves. | 🔵 MOSTLY |
| XEP-0334 | **Message Processing Hints.** `no-store` on chat states, `store` on retractions, reactions, `displayed` markers, JMI and every OMEMO message carrying a payload; `no-copy`, `no-store` and `no-permanent-store` on every stanza of an OTR secret chat (with urn:tacky:push-hint:0's `<no-push kind='otr'/>`, so no push service hears of it either); received hints never drop local history. | 🔵 MOSTLY |
| XEP-0338 | **Jingle Grouping.** Every SDP group mapped to and from Jingle `<group/>`, limited to the session's contents. | 🔵 MOSTLY |
| XEP-0339 | **Source-Specific Media.** `ssrc` and `ssrc-group` mapped to and from `<source/>`, 32-bit ssrcs only. | 🔵 MOSTLY |
| XEP-0343 | **WebRTC Data Channels in Jingle.** Data-channel transport, used for file transfer; its DTLS fingerprints sealed with OMEMO both ways with a device advertising `urn:tacky:jingle:dtls-omemo:0` (below). | 🔵 MOSTLY |
| XEP-0352 | **Client State Indication.** `<active/>`/`<inactive/>` when offered, re-sent after resume. | 🔵 MOSTLY |
| XEP-0353 | **Jingle Message Initiation.** propose/ringing/proceed/reject/retract/finish; `<accept/>` or another of our devices answering stops the ring; retract after proceed, §3.6 tie-breaking, stale offline proposes not rung. (the age read only from a stamp the message module trusts: our server's inside the offline or resume window, never the caller's own) | 🔵 MOSTLY |
| XEP-0357 | **Push Notifications.** Enable (node required)/disable with publish-options, targets re-registered each session; encrypted push envelopes opened for the host. apush registrations (anotherim-server's mod_apush, the apushd App Server) carry the user's own mute lists (`apushMuted`, `apushMentionsOnly`, never a bookmark's XEP-0492 setting), re-sent when they change, unless the host declines them for a target (`set_target muteLists false`, kept with the target) and filters mutes on the device; the sealed summary names the chat as the user's roster or bookmarks do. Since 1.2.0 `account disable` (the per-account offline mode, which replaced the installation `offline` setting) disables the account's targets on the server while its stream is up, 2 s at most, before it closes; the first session after `enable` enables them again. Since 1.2.17 `push support` tells the account's standard XEP-0357 apart from App Servers of ours on its server, and `push set_public_target` registers with a public App Server (apushd's public path, push.another.im) for an account whose own server is someone else's (ejabberd's mod_push, Prosody's mod_cloud_notify): its ad-hoc command urn:tacky:push:register:0 hands out the XEP-0357 §5 `secret`, and that target's enable carries pushModule, the secret and apushTag alone, never the mute lists or another apush field. | 🔵 MOSTLY |
| XEP-0358 | **Publishing Available Jingle Sessions.** `<jinglepub/>` as XEP-0447's Jingle source: a direct file's announcement names its session (`from` the initiating full JID, `id` the sid, a XEP-0234 `<description/>`); under the legacy OMEMO profile the bare element stands beside the ciphertext, naming nothing but the session. Read: a share's source from its own author only, merged onto the row the session made only from the device that offered it. Missing: `<start/>` is neither sent nor served: a direct file is served again only to the full JID it went to (XEP-0234's row, "Asking again"), and serving it to the recipient's other devices on their `<start/>` is a policy decision left open, not a protocol gap. | 🟡 WIP |
| XEP-0359 | **Stanza IDs.** `origin-id` on everything we send; `stanza-id` trusted only when `by` is our account or the room and that archive advertises `urn:xmpp:sid:0` or MAM. A 1:1 message we sent, confirmed by the stream management ack, gets its archive id when the archive's copy of it comes back, so replies, retractions and markers naming that id find it. Since 1.2.0, of two by our account the last is taken (a server may keep a sender's forged one ahead of its own), a live 1:1 message naming another stored message's id is stored without it, and the archive's result id wins over the one a row took from its live copy. | 🔵 MOSTLY |
| XEP-0363 | **HTTP File Upload.** https-only slots, PUT header allow-list, max-file-size read from the upload form only; empty files refused, since 1.2.0 by `file slot` and `message upload_slot` too. Since 1.2.11 a file for a user or a room behind a gateway the account is registered with (roster to/both, the domain's disco identity category gateway) goes to the gateway's own upload service when the peer's bare JID advertises XEP-0363 (never asked of the gateway's domain; the account's own service probe passes over any gateway identity), in the clear over TLS since the gateway is the recipient's side (it hands the file straight on to its network), and the account's own service otherwise or when the gateway gives no slot; never in an OMEMO chat or for a scheduled file. Since 1.2.14 that fallback reads the own service's limit before it encrypts anything, a PUT to the gateway that stalls falls back while one cancelled does not, a gateway slot is PUT public-only unless its host is the server's, and one whose host is neither the gateway's (its domain or the one above) nor the server's is not handed to a host's own PUT, `message upload_slot -own 1` gives a host its own fallback, and a contact's new caps ver drops the kept disco answer the choice rests on. | 🔵 MOSTLY |
| XEP-0364 | **OTR.** OTR v3 secret chats with SMP (since 1.1.0-beta1): the protocol in Tcl (`tacky::xmpp::otr`), every key and secret in tacky-otr (`tacky::otr`) behind handles (DSA-1024 with RFC 6979 nonces, the 1536-bit MODP group, SMP, all constant time). `otr start` (a full JID, or a bare one for its best resource), `accept`, `decline`, `end`, `forget` (end and wipe), `state`, `fingerprint`, `verify`, `smp_start`, `smp_respond`, `smp_abort`, `resources`, `pull`; events `<Request>`, `<State>`, `<Smp>`, `<Error>`. A secret chat is a chat of its own (`ChatEntry.kind` `secret`, keyed by the peer's full JID) beside the ordinary one; an OTR query, whitespace tag or D-H Commit from a contact is a pending request the user accepts, never started on its own; a stranger's is dropped. Every stanza `type=chat` to the full JID with the no-copy, no-store and no-permanent-store hints, `<private/>`, the XEP-0380 hint and `<no-push kind='otr'/>` (push-hint-0.md); never OMEMO-wrapped; no receipts, markers, chat states or XEP-0490 read point. Checked on the wire and in the server's archive on both sides against ejabberd and Prosody (tests/integration/test_otr.tcl). `otr state` and `<State>` say where SMP stands (`smp`, `smp_question`) for a host that missed `<Smp>`; the chat-list row carries `otr_state`, `otr_trust` and `otr_fingerprint_changed`. Text, corrections and retractions go through `message send`/`edit`/`retract`; a message's own id and the id a correction or retraction is for ride inside OTR as TLVs of libtacky's own (0x7400 id, 0x7401 correction, 0x7402 retraction; OTR clients skip types they do not know), and a `<replace/>` or `<retract/>` beside an OTR body is neither sent nor heeded; files, reactions and forwards are refused. History on this device only: out of backups, the chat sync, the archive catch-up, the search index and notification text ("Secret message"). Trust per fingerprint: untrusted, smp, manual (smp over manual). Only version 3 is spoken. Interop (`make test-otr-interop`): libotr 4.1.1 and python3-otr 2.1 both ways (AKE, data, re-keys, fragments, SMP with and without a question, failure, abort, ending); python-potr (v2 only) refused both ways. Setting `otr_enabled` 0: an OTR message is the foreign-encryption notice as before. OTR is a build option since 1.3.0 (`WITH_OTR`). | 🔵 MOSTLY |
| XEP-0367 | **Message Attaching.** Since 1.1.5 in anotherim-desktop's two uses. Captions: `send_file -caption`, `set_caption` and an album's caption go as a message of their own with <attach-to/> and the whole-body sfs fallback, after the file's message (in a room after its reflection, naming its stanza-id; under OMEMO inside the envelope and beside a legacy one); a received caption from the file's author (same occupant id in a room, the nick where the room vouches for none; same encryption and device) is folded into the media row (`caption_ts`, hidden from history, counts and the chat list; its edits, retraction, reactions and replies land on the media row), one before its file folded when the file comes. Late sources (XEP-0447 §4.2): an album's per-file source messages, sent and read, one before its share waiting in message_patch. | 🔵 MOSTLY |
| XEP-0368 | **SRV for Direct TLS.** `_xmpps-client` and `_xmpp-client` merged, direct TLS with ALPN, fallback. | 🔵 MOSTLY |
| XEP-0369 | **MIX-CORE.** Version 0.14.6 (Experimental). Group chat as channels of pubsub nodes (participants, information, messages) on a MIX service. Since 1.3.0 (a skeleton since 1.1.6): a channel's chat is `channel?join`, the shape of a room's, kind `mix` in the chat list; a groupchat from a channel of ours with its `<mix/>` is a row from `channel/nick`, the participant id as its occupant id (the channel's word; any the sender put in dropped), the channel's message id as its stanza-id (any other by the channel dropped), and a `<mix/>` from a JID that is no channel of ours is dropped; `message send` to the chat writes a groupchat to the channel, and its copy from our participant id confirms the row (its `<submission-id/>` names which send; a message is ours by our participant id alone, never by a submission id or nick, and only the channel's own `<mix/>` is read: core:0 where both are present, as ejabberd 26.09 stamps, or the namespace the channel was seen to stamp alone; two in that namespace drop the message); a channel's refusal fails it. The history is the channel's MAM archive (§6.2): read at the join and each sign-in as a room's catch-up, and by `mix messages`. `mix create`, `destroy`, `participants` (and participants events, `<ParticipantsChanged>`), `info` (the information node, kept for the row's name; a service without one answered with what the account knows) and `set_nick`; OMEMO is refused in a channel. `urn:xmpp:mix:core:1` is advertised. Tested in test_mix.tcl and on ejabberd 26.09's mod_mix (integration/test_mix.tcl: create, join, a message each way with the reflection, participants, history, nick, leave, destroy; the rig runs mod_mix with its create crash fixed, and the module reads 26.09's core:0 `<mix/>` on relayed messages and its core:1-named `<client-join/>` answer). Missing: ejabberd keeps no information node, so `info` from a real one is tested in the unit suite only; no channel search or disco of a service's channels; `update-subscription` not offered; untested against another client. | 🟡 WIP |
| XEP-0372 | **References.** Used as the SIMS wrapper; `type='mention'` sent and read (code-point ranges, kept past reply quotes), beside XEP-0513's explicit mentions; nick mentions match punctuated nicks; feature advertised. | 🔵 MOSTLY |
| XEP-0373 | **OpenPGP for XMPP (the key only).** Since 1.3.0, module `ox`: the account's one OpenPGP key (`tacky::crypto::openpgp`, Ed25519 with a Cv25519 subkey) made at first need (`ox ensure`), kept in the account's store, its public half published to PEP (`urn:xmpp:openpgp:0:public-keys` and the per-fingerprint node, access model open; re-published when PEP lacks it), never a second key while PEP lists one this device has no secret for; carried to the user's verified devices on the sealed synced list `urn:tacky:openpgp-secret:0`; backed up under a 24-character code on the 5 secret-key node (`ox backup`, `ox restore`). Used by the Delta Chat gateway's mail (urn:tacky:mail:0). Missing: XEP-0374 signed and encrypted messages between XMPP users (`ox peer_key` reads a contact's key, nothing sends with it yet). Tried against a scripted server only, on the OpenPGP stand-in until tacky-crypto's binding lands. | 🔵 MOSTLY |
| XEP-0377 | **Spam Reporting.** Version 0.4.1. Since 1.1.9 `blocking report -jid -reason spam|abuse ?-text? ?-ids? ?-report_origin? ?-third_party?` blocks the JID (XEP-0191) with a `<report xmlns='urn:xmpp:reporting:1'/>` in the block item: the reason, the user's text (2000 characters at most), a `<stanza-id/>` per reported message (XEP-0359 server ids, at most 64, `by` the reported bare JID as the XEP's example has it) and the processing opt-ins `<report-origin/>` and `<third-party/>` only when the user gives them; the report rides along only when the server's disco#info names urn:xmpp:reporting:1, else the JID is blocked alone, and the answer (`reported` or `blocked`) says which. blocking.tcl's `reporting::` procs build and read it, tested on the XEP's examples. Nothing is advertised (a server feature). Not done: reading reports (a server's job). | 🔵 MOSTLY |
| XEP-0379 | **Pre-Authenticated Subscription.** CSPRNG invite tokens with expiry, strict `xmpp:` URI decoding, auto-approve (on arrival) and reciprocate. | 🔵 MOSTLY |
| XEP-0380 | **Explicit Message Encryption.** A message encrypted with something this client cannot read (OpenPGP, OTR, an unknown method) is stored as a notice naming it (since 1.2.9 once, a name the peer gives with its controls and invisible format characters taken out and cut at 64 characters; interop#29 B7-6); the hint is never trusted for the lock state. Every OMEMO message with a payload carries the hint naming the profile sent (OMEMO 2's whenever a :2 element is there, else 0.3's); an empty OMEMO 2 message (a heartbeat, a heal) names OMEMO 2 too. Since 1.2.4 the stored record of a message we sent (raw_xml, a host's "View XML") names the profile its wire stanza went out in, not 0.3's always (interop#9 M27). Every OTR secret chat stanza names OTR (`urn:xmpp:otr:0`). An encrypted Delta Chat mail (urn:tacky:mail:0) names OpenPGP (`urn:xmpp:openpgp:0`); its row's lock is the decrypted state, never the hint. | 🔵 MOSTLY |
| XEP-0384 | **OMEMO.** OMEMO 0.3 (`eu.siacs.conversations.axolotl`) and OMEMO 2 (`urn:xmpp:omemo:2`, XEP-0384 0.9.1: signed device labels, the SCE profile's <rpad/>, <to/> and <from/>, random device ids, an empty list read as one) side by side, under one identity per device (one pin, one fingerprint, one trust whichever versions a device speaks): both device lists (the :2 one with this device's signed label, `set_device_label`; peers' labels shown once their signature checks) and both bundles published and read; each device written under the newest version it speaks, and a chat whose devices are mixed -- an OMEMO 2-only member and an 0.3-only one in a room -- gets both elements in one stanza, 0.3 first; a :2 payload is a XEP-0420 envelope whose <from/>/<to/> are checked; the per-chat `omemo mode` (auto, legacy, modern), a device of a chat writing to us in a new OMEMO 0.3 session under auto told in its history at its first message (content `omemo_session`; once per chat and sender per connection); which versions each row is in (Message `omemo_profiles`: the one that decrypted it, or the ones ours went out in) and which a send to a chat would use now, with who still speaks 0.3 alone (`chat_state`'s `profiles` and `legacy_jids`); downgrade protection (a device proven to speak OMEMO 2 whose :2 keys are withheld is not written in 0.3; trust_list's `downgrade`). 1:1 chats, members-only non-anonymous rooms (a member no device of whom can be encrypted to is left out and named, `<MembersUnreachable>` and Message `omemo_left_out`, while the others get it; failing closed only when no other member can be reached), room PMs, carbons and MAM; every message with a payload carries the spec's fallback body, an EME hint and `<store/>`; a 1:1 chat with no choice of the user's is encrypted when the peer announces OMEMO (or ever did here, so a server cannot downgrade it) and plaintext when every list is known empty, an explicit choice always winning (`omemo chat_state`, `<ChatState>`); BTBV/manual trust (under blind trust, with no device of the peer verified, a device that comes back under a new key is taken, as Conversations does; otherwise the change waits for `accept_identity`; a device whose key is not in yet cannot be trusted, and a refusal of it is kept, shown as trust_list's `pending` and applied when the key comes; a message from a device not trusted is read under its pinned key and its row flagged, Message `untrusted_sender`; a room message or room PM, whose sender only the room names, never pins, swaps or compromises a key: a device with no key yet is read once its own bundle is in), devices' last seen, healing, heartbeats (an account catch-up holds them to its end: one per device, not one per page), pre-key refill, own devices pruned when their bundle is gone or after 30 idle days (time offline not counted); an own device that leaves our key exchange unanswered 7 days, unheard from, gets no keys until it is heard from. A new device publishes its bundle before listing itself; a peer's device list failing with a transient error and a bundle not there yet are asked for again (not for 10 minutes once two rounds of failures from two of its JIDs say the peer's domain is unreachable; never our own domain, and any answer from the domain clears it); a message arriving before this device has an identity becomes a placeholder. `omemo own_devices` lists the identities our account has published under either version, and `wipe_own_device` / `wipe_own_devices` remove them from the server. Our own device list failing with a transient error is asked for again and never republished with this device alone; a device-list event carrying no list is read back from the server, and one is taken only from our account, a contact, a member of a room of ours or a JID whose list we asked for, naming at most 128 devices; a reply to a fetch from before a reconnect (a refused resume included) is ignored; a bounced (type=error) message is never decrypted. A call's sealed fingerprint and XEP-0396 key transports stay OMEMO 0.3; JET-OMEMO 2's secret and a file transfer's sealed DTLS fingerprint go under OMEMO 2 to a device that reads it (`encrypt_content`, `decrypt_content`). OMEMO 2's envelope <time/> is checked against the stanza's time (XEP-0420, since 1.2.0). OMEMO 2 is tested against the binding's contract and a stand-in in the unit suites, and against another implementation, python-omemo (Twomemo and Oldmemo under slixmpp-omemo: the omemo-bot's v2, legacy and dual bots, as Kaidan, Gajim and Conversations speak), on ejabberd 26.09 and Prosody 13: 1:1 both ways under each mode, the modes' downgrade rules, a room with OMEMO 2-only and 0.3-only members, a second device's carbons (test_omemo2_interop.tcl, beside test_omemo.tcl, test_omemo_peers.tcl and test_omemo_link.tcl). OMEMO is a build option since 1.3.0 (`WITH_OMEMO`). | 🔵 MOSTLY |
| XEP-0385 | **SIMS.** Media metadata, thumbnail and sources beside OOB; preferred on receipt; the advertised hash checked on download. Voice and video notes are told by a `<length/>`, sent only for them. Under OMEMO 0.3, which has no envelope, an uploaded file goes as its aesgcm:// body alone, so a 0.3 reader shows a file with no name (since 1.2.8; before, its SIMS went beside the ciphertext by default). The installation setting `legacy_file_metadata` at `1` (since 1.2.1; unset is `0` since 1.2.8) puts the SIMS (the name, the size, the media type and a note's length; never the thumbnail, the hash or the source) beside the ciphertext, in the clear to the peer's server and in both archives, so a 0.3 reader shows the file by name and a voice note as one. Our own server sees the name, the size and the type in the upload slot request either way. | 🔵 MOSTLY |
| XEP-0386 | **Bind 2.** Inline bind with `<tag/>`, SM and carbons enabled inline; with no restart after SASL2, the pre-auth features that are not negotiation's (roster versioning, pre-approval) stay the session's, and the server's own after the bind are read as they come (conn <Features> again); roster versioning kept on such a session. | 🔵 MOSTLY |
| XEP-0388 | **SASL2.** authenticate/challenge/success with user-agent and inline features; RFC 6120 fallback. | 🔵 MOSTLY |
| XEP-0390 | **Entity Capabilities 2.0.** Spoken beside XEP-0115 since 1.2.0 (the caps module's `-caps2`, on; `tacky::caps2` the hash): `urn:xmpp:caps` advertised, our presence (and a room presence that carries caps) has a `<c xmlns='urn:xmpp:caps'/>` with the sha-256 and sha3-256 Capability Hash Set of our own disco#info answer, rebuilt when it changes, and its `urn:xmpp:caps#ALGO.HASH` nodes are answered; a peer's set is read before its XEP-0115 ver (sha-256 first, then sha3-256, sha-512, sha3-512, BLAKE2b; sha-1 and a value that is no base64 ignored), asked at its hash node under the same query limits, verified against §4.1's input (the spec's two examples hash to their published values) and cached in the caps table as `ALGO.HASH`, so the presence's `client` and `client_form` come from it; `account server_info`'s `our_caps.hashes` shows our set. A build without tacky::crypto speaks XEP-0115 alone. Tested in test_caps.tcl and on ejabberd 26.09 and Prosody 13 between two accounts (integration/test_caps2.tcl: each resolves the other by its sha-256 hash, the hash node answered through the server). Not done: §6.1's server optimisations (`urn:xmpp:caps:optimize`, `:gratuitous`) and a server's caps 2.0; neither Prosody 13 nor ejabberd 26.09 offers them. | 🔵 MOSTLY |
| XEP-0391 | **Jingle Encrypted Transports.** AES-256-GCM and AES-128-GCM (both cipher identifiers advertised) for Jingle file transfer, sent direct only to a device advertising JET and a JET envelope we share (else uploaded): our JET-OMEMO 2 (`urn:tacky:jingle:jet-omemo:2`, below) when the chat writes OMEMO 2, with AES-256-GCM when the device advertises it, else XEP-0396 under OMEMO 0.3 with AES-128-GCM; a misnamed `<security/>`, a type and an OMEMO element of different profiles, XEP-0396 under another cipher, a key from an untrusted device or a bad GCM tag refused; a file from a device not trusted now (not usable: undecided without blind trust, or beside a verified one) flagged as its messages are (Message `untrusted_sender`) and never fetched unasked; an offer's name, which crosses in clear, marked (Attachment `name_unauthenticated`) and its media type not taken; at most 256 MiB (the file is sealed and checked in memory), a larger one uploaded and a larger offer refused. | 🔵 MOSTLY |
| XEP-0392 | **Consistent Color Generation.** SHA-1 angle and HSLuv; the spec's test vectors pass. | 🔵 MOSTLY |
| XEP-0393 | **Message Styling.** Bodies parsed into styled blocks and spans; unstyled hint; size and depth limits. Characters XML 1.0 forbids are dropped from a body on send and edit instead of failing the send. | 🔵 MOSTLY |
| XEP-0394 | **Message Markup.** Read since 1.1.5 (anotherim-desktop's Ctrl+B/I, its attributes plain or namespaced): strong, emphasis, deleted and code spans become bold, italic, strike and mono in `styled`, over the XEP-0393 parse where its blocks are plain lines; bcode and bquote become blocks where no XEP-0393 directive is in the way. Not sent: XEP-0393 stays what libtacky writes. | 🔵 MOSTLY |
| XEP-0396 | **JET-OMEMO.** The JET key sent in an OMEMO 0.3 key-transport message, AES-128-GCM only (sent as `urn:xmpp:ciphers:aes-128-gcm-nopadding`, the spelling of the XEP's example that Dino and Conversations write and accept; taken with or without the `:0`, since 1.2.5), to a device advertising JET and JET-OMEMO when the chat writes OMEMO 0.3 (an OMEMO 2 chat with a device advertising `urn:tacky:jingle:jet-omemo:2` uses that instead); in a chat that writes OMEMO 2, never to a device on the peer's OMEMO 2 list or proven to speak it, whatever it advertises (the key leaves it out; a peer with no other device gets an upload); refusal paths tested. | 🔵 MOSTLY |
| XEP-0398 | **Avatar to vCard Conversion.** Detects server conversion; otherwise mirrors the PEP avatar into the vCard. | 🔵 MOSTLY |
| XEP-0401 | **Ad-hoc Account Invitation Generation.** Since 1.2.0 (a skeleton since 1.1.6): `register invite` runs the account's server's `urn:xmpp:invite#invite` command and answers the XEP-0445 `xmpp:inviter@server?roster;preauth=...;ibr=y` link it hands out; `register create_account` runs `#create-account`, sends the server's form back filled (`username`, `roster-subscription`) under its session and answers the `?register;preauth=` link; the invitation form is read with `FORM_TYPE urn:xmpp:invite#invitation` or none (Prosody's), its uri only when it is an `xmpp:` one, and a refusal or an error note is told in words (`tacky::invite`, tacky/xmpp/invite.tcl). Tested on the rigs: both invitations on ejabberd 26.09 (mod_invites), the contact invitation on Prosody 13 (mod_invites_adhoc), which keeps create-account to its admins (the refusal tested). Nothing is advertised; reading an invitation is XEP-0445's. The reply is the URI alone; the `expire` and `landing-url` the server adds are not passed on. | 🔵 MOSTLY |
| XEP-0402 | **PEP Native Bookmarks.** Private publish-options, notifying retract, autojoin (toggles and retractions join or leave), purge/delete handled, foreign extensions kept; a write the server has not answered (a disconnect in the middle of a MongooseIM four-step publish, a restart) is kept, sent again on the next stream, and never dropped by its fetch; one write of a room is on the wire at a time (since 1.2.1): a remove or a newer publish waits for the room's write under way and cuts a publish chain short, so an older write cannot land after a newer one; an autojoin (at sign-in, after a fresh stream or a removal, or turned on by another device) asks the room's disco#info first and does not join, and so does not create, a room that answers item-not-found or gone, telling muc `<Gone>` instead, and a destroyed room (ours or another owner's) has its bookmark's autojoin cleared, the bookmark kept (since 1.2.2). | 🔵 MOSTLY |
| XEP-0403 | **MIX-PRESENCE.** Version 0.3.2 (Deferred). A channel's presence node and the presence it relays from each participant's proxy JID. Since 1.3.0: `mix join -presence 1` (the default) asks for the presence node; where the channel takes it our presence goes to the channel at the join, each sign-in and each change of ours; a relayed presence from a participant's proxy JID with the presence `<mix/>`, for a channel of ours, is `mix <PresenceChanged>` and marks the participant `available` in `mix participants`; presence node events read the same way. Tested in the unit suite. Missing: ejabberd 26.09 has no presence node (a join asking for it is answered without it), so nothing of it is tested against a server; the presence node is not read at the join. | 🟡 WIP |
| XEP-0404 | **MIX-ANON.** Version 0.3.1 (Deferred). Channels that hide participants' JIDs: the jidmap node and a participant's visibility preference form. Skeleton since 1.1.6: the jidmap parser, the `<user-preference/>` builder and parser and the anon join (`mix/anon.tcl`). Since 1.3.0 a participant without a JID (a JID-hidden channel's) is listed by nick and id alone, and a message names its sender by nick and participant id, never a JID. Missing: no API of its own (no jidmap read, no preference form), nothing sent; ejabberd 26.09 offers no MIX-ANON, so nothing could be tried. | 🔴 TODO |
| XEP-0405 | **MIX-PAM.** Version 0.5.3 (Experimental). Joining and leaving a channel through the account's own server, which keeps it in the roster and marks it when a roster get asks with `<annotate/>`. Since 1.3.0: `mix join` (a `<client-join/>` to our bare JID, subscribing messages, participants, information and with -presence the presence node; answered with our participant id, nick and the nodes taken) and `mix leave` (`<client-leave/>`; the chat's history stays); refused at once when the account's disco#info names no `urn:xmpp:mix:pam:2`. Once it does, the roster get carries `<annotate/>` (the roster asked again whole once per store, when the server is first seen a PAM one; later sign-ins' gets carry it with their roster version), a marked item is a channel (`mix list`, kept in the store; an annotated answer without the mark, or a pushed remove, takes it off), and `roster get` leaves channels out; `mix <Changed>` tells each change. `urn:xmpp:mix:pam:2` is advertised. Tested in test_mix.tcl and on ejabberd 26.09's mod_mix_pam. Missing: the `#archive` feature (the channel's messages in the account's own archive) is not used: history comes from the channel's archive. | 🔵 MOSTLY |
| XEP-0406 | **MIX-ADMIN.** Version 0.3.1 (Deferred). A channel's configuration form and its allowed and banned lists, as pubsub nodes. Since 1.3.0: `mix config` (the config node's form), `set_config` (the form published, type submit), `access` (the allowed or banned node's JIDs) and `set_access` (an item published or retracted), the service's refusal the error. Tested in the unit suite. Missing: ejabberd 26.09's mod_mix keeps no config, allowed or banned node and refuses all four (integration/test_mix.tcl checks the refusal), so none is tested against a server; owner and administrator roles are not read. | 🟡 WIP |
| XEP-0407 | **MIX-MISC.** Version 0.1.2 (Deferred). Nick registration with a service, message retraction and invitations. Since 1.3.0: `mix register_nick` (`<register/>` to the service), `mix retract` (a `<retract/>` message to the channel); the channel's copy of a retraction from the message's own participant, or an archived `<retracted/>` tombstone, makes the row retracted ("Message retracted", row and history kept), one from anyone else changes nothing; `mix invite` (the channel's `<invite/>` asked, the invitation sent to the invitee in a message of ours), and an inbound `<invitation/>` is `mix <Invited>` and a row of the inviter's chat. Tested in the unit suite; the retraction on ejabberd 26.09 too, which relays it as a message. Missing: ejabberd refuses `<invite/>` and `<register/>`, so those are untested against a server; an invitation is not presented at a join, and no `<invitation-ack/>` is sent. | 🟡 WIP |
| XEP-0408 | **MIX-MUC Interoperation.** Version 0.2.0 (Deferred). A MIX service and a MUC service mirroring each other's channels and rooms, named in each one's disco#info form. Skeleton since 1.1.6: the parser of the `muc-mirror` and `mix-mirror` forms (`mix/muc.tcl`). Missing: no API of its own, a mirrored room is an ordinary MUC room; ejabberd 26.09 names no mirror, so nothing could be tried (1.3.0). | 🔴 TODO |
| XEP-0410 | **MUC Self-Ping.** Pings joined rooms after stream resumption and idle rooms during a session; answers read as the XEP says (`item-not-found` still joined unless the room's disco#info says it is gone, which is reported Left and autojoin rejoins; transient errors retried, stale answers ignored). | 🔵 MOSTLY |
| XEP-0420 | **Stanza Content Encryption.** The envelope OMEMO 2 encrypts (`tacky::xmpp::sce`): content, `<rpad/>`, `<time/>`, `<to/>` (the peer, or the room) and `<from/>` written on every :2 message; on the way in a <from/> other than the sender, a <to/> other than us (or the room; a room message without one) is refused (`<DecryptFailed>` `sce`), and so, since 1.2.0, is a <time/> more than a day after the stanza's time (now for a live stanza) or more than 30 days before a stamp the server vouches for (an archive's, offline storage's), the check §4.2 asks of a receiver; since 1.2.9 such a refusal in the archive catch-up is told as `<DecryptFailed>` `sce` beside its placeholder row, as a live one is (interop#29 B7-4); the server's elements inside an envelope are dropped, an envelope in the clear is never read, and an encrypted message's outer elements are only the server's: its `<active/>`, receipt `<request/>` and `<markable/>` ride inside the :2 envelope since 1.2.1, beside the ciphertext only for a 0.3 reader (interop#1 S2). A retraction in a chat on OMEMO 2 is sealed since 1.2.4: its <retract/>, fallback body and <fallback/> inside a :2 envelope with no body beside it, a bare <retract/> beside the ciphertext for the server's archive, which deletes the original by it (ejabberd's mod_mam), and the whole retraction in the clear as before for a chat whose peer side has a 0.3-only device (since 1.2.8 a 0.3-only device of our own account does not count: it is left out of the envelope and applies the bare <retract/>, which reaches it by carbon; interop#25 S14); one whose keys are not there yet is held as a message is and goes sealed once they come, or as the bare <retract/> alone (no fallback text) after 30 s or when it can never be sealed (interop#9 S14). Since 1.2.4 the account setting `retract_hint` (on unless `0`) says whether the bare <retract/> stands beside a sealed retraction. Receipts, chat markers and reactions in a 1:1 chat on OMEMO 2 are sealed the same way only when our server and the peer's both name urn:tacky:push:sealed-signals:0 in their disco#info (a push service that does not counts an OMEMO payload as a message: anotherim-server's mod_apush and ejabberd's mod_push did, and mod_apush reset a chat's count by our clear <displayed/>); otherwise, and in rooms, they and standalone chat states go in the clear (interop#9 S15). Used by OMEMO 2, its XEP-0477 items and JET-OMEMO 2's secret (whose <time/> must be within five minutes), and tested against python-omemo's OMEMO 2 (slixmpp-omemo, the omemo-bot) on both rigs (test_omemo2_interop.tcl). | 🔵 MOSTLY |
| XEP-0421 | **Occupant IDs.** Used for own-message detection, reactions, corrections and retractions; trusted only where the room's disco#info advertises it. | 🔵 MOSTLY |
| XEP-0424 | **Message Retraction.** Retract own 1:1, PM and room messages (rooms by stanza-id), honour peers' (in rooms by occupant-id, in one that vouches for none by a present occupant's live nick, since 1.2.0); early retractions held until their target arrives; a one-to-one message found by its id attribute where that differs from its origin-id (§5.2, since 1.2.0); one its sender may not make is dropped, its fallback body never a row (§6.1, since 1.2.0); a stored row reads as retracted and, with the setting `preserve_history` on (the default since 1.1.3), keeps what it said (and its files) as its revisions (`message revisions`) while `clear_history` archives rows rather than deleting them; off, nothing is kept and turning it off deletes what was; feature advertised. | 🔵 MOSTLY |
| XEP-0425 | **Message Moderation.** Moderators retract by stanza-id, in the current and legacy protocols; only the room's retractions are honoured, with moderator and reason, kept on the tombstone (since 1.2.6: Message.moderated_by, retract_reason, live or from the archive). | 🔵 MOSTLY |
| XEP-0426 | **Character Counting.** Fallback offsets counted in Unicode code points. | 🔵 MOSTLY |
| XEP-0428 | **Fallback Indication.** Fallback marking and stripping for replies, shares, forwards, retractions, and since 1.1.5 captions, locations, contact cards, polls, service messages and hidden links (urn:tacky:spans:0, a range stripped and spans moved past it); overlapping spans merged, malformed ones skipped; feature advertised. | 🔵 MOSTLY |
| XEP-0431 | **Full Text Search in MAM.** Search the remote archive, the local store, or both; support read from the MAM form or the archive's disco#info. | 🔵 MOSTLY |
| XEP-0434 | **Trust Messages.** Since 1.2.0 (`tacky::tm`, tacky/xmpp/tm.tcl; the omemo module's ATM section): `<trust-message xmlns='urn:xmpp:tm:1'/>` read from and written into OMEMO 2 SCE envelopes (keys the 32-byte OMEMO 2 identities, a malformed one refused, and since 1.2.9 a message with more than one refused whole, none applied, as §4 allows exactly one; interop#29 B7-10), XEP-0450 the usage that carries them; the Trust Message URI both ways as `omemo trust_uri` (the keys of a JID we verified and refused, ours with this device's first, for a QR code) and `omemo apply_trust_uri` (the user's scan applied as their own decisions, a key no device holds yet kept until it comes). Tested against omemo_test_peer devices (test_omemo_atm.tcl) and the spec's examples (test_stubs_conn.tcl). Since 1.3.0 `urn:xmpp:tm:1` is advertised while the account's auto trust is on (test_caps.tcl). A device known under OMEMO 0.3 alone takes no part, by design: the keys are OMEMO 2 identities and a 0.3 message carries no SCE envelope (the XEP has no 0.3 profile). Missing: any usage but ATM's, a run against another client (interop with another implementation untested). | 🟡 WIP |
| XEP-0439 | **Quick Responses.** Version 0.1.0, since 1.1.7, in a one-to-one chat (a contact's or a room occupant's): a received message's `<action/>`s and `<response/>`s become `Message.actions` and `Message.responses` in the order sent (ids and values kept exactly, one with a control or bidi-override character left out; labels cleaned, cut to 64 characters; 64 of each at most), kept in the store, the button lines their XEP-0428 fallback marks left out of the body; a correction from the sender replaces them, one with none takes them away, and one changing only them keeps no revision and leaves the row unedited; `message select_action` presses an action of any stored message (a chat message with `<action-selected/>` and no body, in the clear, stored nowhere; refused for a message that came encrypted, whose action id would otherwise leave in the clear); a response is chosen with an ordinary `message send` of its value, the host offering them for the chat's most recent received message only. Not done: a room's chat keeps none, and we send none. `urn:xmpp:tmp:quick-response` advertised. | 🔵 MOSTLY |
| XEP-0440 | **SASL Channel-Binding Type Capability.** The server's `<sasl-channel-binding/>` types decide which -PLUS mechanism is used, the exporter first (rule 7); -PLUS under a list naming no type this stream has is refused, also when it names `tls-server-end-point` and the certificate gives no end point (rule 6). Over SASL2, -PLUS with no types named (rule 4) or types with no -PLUS (rule 5) is refused before anything is sent. | 🔵 MOSTLY |
| XEP-0441 | **MAM Preferences.** Version 0.2.0, since 1.1.9 (a skeleton in 1.1.6). `mam prefs` asks the account's archive for its rules (an IQ get of `<prefs xmlns='urn:xmpp:mam:2'/>`) and `mam set_prefs` replaces them (default always, never or roster, the always and never lists whole; bare JIDs only, none in both), each answering the MamPrefs the archive holds (its echo, else what was set when its result is empty), or the server's error text; nothing is kept here. The hosts' "keep history on the server" switch is default never and back. Tested in test_mamprefs.tcl and on the Prosody, ejabberd and MongooseIM rigs (integration/test_ephemeral.tcl sets and reads the rules back; skipped on Openfire). Missing: nothing known on the client's side; the XEP is Experimental. | 🔵 MOSTLY |
| XEP-0444 | **Message Reactions.** Full reaction set sent; each reaction one emoji (every fully-qualified Unicode 17 sequence accepted); per-sender last-writer-wins storage; rooms keyed by occupant-id (a live reaction in a room that vouches for none by its present occupant's nick, since 1.2.0); a one-to-one message found by its id attribute where that differs from its origin-id (since 1.2.0); an error answering our reaction, from the peer or from a room, puts our set back as it was (§3.3, since 1.2.0). | 🔵 MOSTLY |
| XEP-0445 | **Pre-Authenticated In-Band Registration.** `xmpp:[user@]domain?register;preauth=TOKEN` invitations read strictly (`account parse_uri` says what a link does, the `ibr=y` roster form included); `register connect -preauth`, or the token `account add_from_uri` holds for the domain, sends `<preauth xmlns='urn:xmpp:pars:0'/>` before asking for the form where the server offers the `urn:xmpp:ibr-token:0` stream feature (a refused token is the server's error; without the feature the form is asked for without it), and the user name the link names is filled in. Generating invitations is XEP-0401's, reserved. | 🔵 MOSTLY |
| XEP-0446 | **File Metadata.** media-type, name, size, date, desc, width, height, duration, hashes, thumbnail, written and read. | 🔵 MOSTLY |
| XEP-0447 | **Stateless File Sharing.** `<file-sharing/>` with url-data or encrypted sources, or a Jingle source (XEP-0358 `<jinglepub/>`) for a file sent directly, inside the OMEMO 2 envelope in an encrypted chat (a legacy OMEMO peer gets the fallback text only), its fallback body saying the file was offered directly; sources attached later by the share's author are read (only a share with no `<sources/>` waits for them; one whose sources we cannot fetch leaves the SIMS, OOB or aesgcm url beside it in charge); advertised hashes checked on download; feature advertised. Since 1.1.5 a plaintext album goes in anotherim-desktop's form: an announcement of sourceless shares, each with a sha-256 and a small inline data: thumbnail, then a source message per file (body url and OOB) and the caption (XEP-0367); in a room after the announcement's reflection; a room without sid and mam, a url file without a hash, or OMEMO send the files one by one. Received announcements become pending tiles (url '') filled by their sources, a bounded data: thumbnail read; our one-message album form is still read. | 🔵 MOSTLY |
| XEP-0448 | **Encrypted File Sharing.** aes-256-gcm sources are read in shares, and since 1.2.0 aes-128-gcm ones (a 16-byte key, a 12-byte iv); and since 1.2.5 aes-256-cbc-pkcs7 ones (Kaidan's: a 32-byte key, a 16-byte iv, or the first 16 bytes of the 32-byte one Kaidan 0.16 sends), opened as an `aescbc://` url of our own and kept only when an advertised hash of the plaintext matches (CBC has no tag); a file whose hash or GCM tag fails is refused, and only an https source is taken. They are sent (aes-256-gcm, the share's <size/> and sha-256 <hash/> with them, as §3 requires) only inside an OMEMO 2 envelope, to the devices that speak it; an 0.3 device in the same chat gets the `aesgcm://` body. The `<encrypted/>`'s own <hash/> (of the ciphertext) is not checked: the GCM tag covers those bytes. A share whose source cannot be opened (another cipher, a key or iv of the wrong size) is an attachment marked `unreadable`, never the ciphertext's OOB or body url (since 1.2.5). Sending is aes-256-gcm only; a forwarded aes-256-cbc share goes out as the cbc source it came as. Tested against a Kaidan-shaped fixture (test_file.tcl), not yet over a rig with Kaidan itself. | 🔵 MOSTLY |
| XEP-0449 | **Stickers.** Version 0.2.0. Packs kept in the store and on the account's own PEP node `urn:xmpp:stickers:0` (published with open access, read at every sign-in as the account's list and followed live by an explicit subscription to it; since 1.2.0 `+notify` is no longer advertised, so a contact's packs are not pushed at every sign-in but fetched on demand): `stickers import_pack` from a pubsub item URI or an https document, the declared pack hash kept as its identity and the item id checked against it, tacky's own §4.3.2 hash computed beside it: a pack it does not confirm is logged, kept here alone, never published and makes no pack of its id `held`, a restricted pack kept but not published; `stickers add` makes or grows the account's own pack from an image at an https URL (sha-256, WebP/PNG/GIF/JPEG media type and size read), republished under its new id and the old one retracted; `remove_pack`, `packs`, `<PacksChanged>`; `add -path` and `create_pack` make packs of files on the host, uploaded by XEP-0363. `stickers send` sends the XEP's message (`<sticker pack/>` beside a XEP-0447 share, in a room with `jid` our bare JID), inside the OMEMO 2 envelope in an encrypted chat, its body the picture for a client without stickers (XEP-0428 fallback for the share and the sticker: the https URL with a XEP-0066 OOB in the clear, the aesgcm:// URL of a copy uploaded encrypted for the send under OMEMO, as Conversations sends a picture); a received one is a row with `sticker`, `sticker_pack` and `sticker_pack_uri` (its `jid`/`node` attributes read, else the sender's or the room's real JID), which `fetch_pack` previews without keeping (since 1.2.0 the pack read is kept for the session). Public packs are a catalogue: node `urn:xmpp:stickers:0` on `pubsub.<domain>`, listed by `stickers catalogue` only when the node is the server's (owners named in its meta-data are the domain, a component under it or a XEP-0157 admin address, and anyone-may-publish is refused) and filled by an admin with `tackyd stickers publish -acc JID -password P -dir DIR -name NAME [-summary TEXT] [-jid pubsub.<domain>]`, which uploads the directory's images, makes the node (open, publishers only) and prints the pack's URI; `catalogue -jid` may name a gateway serving the node itself (the user's sets there), read page by page since 1.2.11 when the service pages its items (XEP-0059); since 1.2.14 the host may page it itself (`pages`, `after`), a failed later page of a whole walk is asked once more, and a pack imported from a registered gateway is kept as restricted, never published (its stickers are the gateway's links for this account), and one an earlier version published is retracted from the account's node at sign-in. Partial: a sticker from a suggestion is sent with its name, not the `<suggest/>` text; files are not made locally available or re-uploaded on import; packs are imported only from https or XMPP, never another scheme. Since 1.1.5 a host fetches a sticker's picture by itself with `http download -auto 1 -sticker 1`, judged by the installation setting `attachment_autofetch_stickers` (`contacts` by default since 1.2.2, before `everyone`; `never`; `anyone`, which lets strangers make the device fetch: not for users) rather than the media policy: https only, 512 KiB at most, dialled to the public internet only (no proxy, no address of this device or of a private, shared, link-local or unique-local network, a redirect's neither), and refused as `hash mismatch` when the body does not hash to what the sender's share advertised. | 🔵 MOSTLY |
| XEP-0450 | **Automatic Trust Management.** Since 1.2.0, per account and off by default (`omemo set_auto_trust`, `auto_trust`; `tacky::atm` the message, the omemo module the rest): a device the user verifies by hand (`omemo trust` trusted, not blind, or a scanned Trust Message URI) has trust messages sent, sealed under OMEMO 2 with a store hint and no body: a contact's key to our own devices and our own authenticated keys to the contact; one of our devices verified gets every key we verified and refused, and since 1.2.9 each contact with a device we verified gets its key (§4.2.1.1, Example 3; interop#29 B7-12); a refusal goes to our own devices. Trust messages read: from a device whose key is authenticated (verified by the user or by a trust message) applied (trusted and verified, or untrusted; compromised and this device untouched), from one of ours for any JID, from a contact's for its own keys alone; from a device not yet authenticated kept (32 at most) and applied once it is; a key no device holds yet kept (256 at most) and applied when its device comes; `<TrustSynced>` with the devices changed, beside `<TrustChanged>` and `<TrustList>`; with auto trust off none is sent or acted on (a bodiless one still never reaches the chat). The `pte_seal` trust sync between our own devices goes on beside it. Tested against omemo_test_peer devices (test_omemo_atm.tcl). A send is keyed for the recipient's and our own authenticated devices alone (XEP-0450 §4). Since 1.3.0 `urn:xmpp:atm:1` (and `urn:xmpp:tm:1`) is advertised while auto trust is on (test_caps.tcl), and a trust message the archive kept (sent while we were away, by our own devices or a contact's) is read by the catch-up with the same rules as a live one, each stanza once (live, carbon or archived; test_omemo_atm.tcl). OMEMO 0.3-only devices take no part, by design (XEP-0434's keys are OMEMO 2 identities; a 0.3 message carries no SCE envelope). Missing: interop with another ATM client untested. | 🟡 WIP |
| XEP-0452 | **MUC Mention Notifications.** Since 1.2.0 (version 0.2.2; a skeleton since 1.1.6): a room's `<mentions xmlns='urn:xmpp:mmn:0'/>` (the forwarded message checked to be a groupchat one of that room's occupants, from the room's bare JID) is told as `message <Mentioned>` with the room, the message's id (the room's stanza-id, else its own), the sender's nick, the text (1024 characters at most) and the room's stamp (never later than now); only from a room we know (joined or joining, bookmarked, followed by MUC/Sub), not while we are in it (Prosody's module forwards regardless), not for a hidden room, a repeat told once; anything else is a stranger's message. Opting in is `muc set_registration`, the room's switch `muc#roomconfig_forwardmentions` in `muc set_config`. Tested on Prosody 13 with mod_muc_mention_notifications (a member out of the room told of a mention by bare JID; the rig sets muc_mmn_notify_unaffiliated_users, the module's membership check reading a store 13's MUC no longer keeps); ejabberd 26.09 has no such module. Nothing is stored (the message comes with the room's history) and nothing advertised; a live mention is XEP-0513's `mentions_me`. Missing: nothing known on the client's side; untested on ejabberd, which has no such module. | 🔵 MOSTLY |
| XEP-0453 | **DOAP usage in XMPP.** A machine-readable description of a project and the XEPs it supports, which xmpp.org's software list reads. Dino publishes one. libtacky's is schema/tacky.doap, generated from this table (`make doap`, `python3 tools/doap.py`; `--check` says whether it is current): the project block of xmpp.org's template, the release the README names, and one SupportedXep for every XEP row with its status (MOSTLY and DONE complete, WIP partial, TODO planned), its version and its title; since 1.2.0 every XEP has a version, the one its row names ("XEP-0384 0.9.1") or else the one xmpp.org listed when the table was last checked against it (tools/xep-versions.tsv, `--refresh` from xeplist.xml; `--check` fails on a row with none). Listing it on xmpp.org's software list is a pull request to xmpp.org's repository, not the library's to make. | 🔵 MOSTLY |
| XEP-0454 | **OMEMO Media Sharing.** `aesgcm://` encrypted upload and download (12- and 16-byte IVs), an `aesgcm://` link made only of an https url (an upload slot's, and since 1.2.0 a kept file's new one: §4's "non HTTPS URLs MUST not be converted"), the GCM tag checked when a download lands, files kept encrypted at rest unless `keep_attachments_decrypted` is set; since 1.2.9 (`file_never_plain`, on unless "0") every upload is encrypted so in a chat without OMEMO too, rooms included, the aesgcm:// url going in the clear with no thumbnail or hash beside it. The only encrypted-file path in this release. No log keeps an `aesgcm://` URL's key, at any level: one redaction (`tacky::redact`, tacky/xmpp/client/redact.tcl) blanks the fragment, of the URL in any case of its scheme, JSON-escaped (`aesgcm:\/\/`) or percent-encoded (`aesgcm%3A%2F%2F`, `%23`), in every record before any sink sees it (the `-debug-file` / `log set_file` file, stderr, `log read`, an embedder's `-logproc`), in the verbose stanza in/out dumps, in the debug tap's stanzas and in error traces; every stanza dump blanks a XEP-0448 source's `<key/>` and `<iv/>`; a dump of a decrypted OMEMO message shows its tags and routing only, never its body or content. Error traces, the backend's and the Tcl front end's own (tests/driver), blank a message's `-body` and `-desc`, the passwords and tokens and the URL's key wherever they are quoted, the error's own message included (values under four characters only where named). Tested end to end at verbose level over the real connection: an OMEMO file and text received, sent and downloaded, beside a file sent in the clear and a host's log line naming a URL (test_omemo_client.tcl). Not covered: a received message's decrypted text quoted inside an error message that names it under no argument (the trace redaction knows a text only by the argument or key that carries it). A fragment must be a 12- or 16-byte IV and a 32-byte key in hex (or, the form a XEP-0448 aes-128-gcm source takes, a 12-byte IV and a 16-byte key). Tested by test_file.tcl, test_omemo_client.tcl and test_media_redact.tcl, and over the rigs by test_stickers.tcl's encrypted sticker. Debug logs and the XML console also blank a form field whose var names a password, passphrase or secret (e.g. `muc#roomconfig_roomsecret`), whatever its declared type; boolean fields are kept. | 🔵 MOSTLY |
| XEP-0455 | **Service Outage Status.** The server's `urn:xmpp:sos:0` disco#info form: its `external-status-addresses` are kept in the account's store on every session (replaced when they change, dropped when the form goes) for the time it cannot be reached. A connect that fails with a transport error (never an auth refusal) fetches the status document once per failure burst and at most once every 5 minutes, over the library's HTTPS as the account, https addresses only, each in turn; the JSON is read tolerantly (planned, beginning, expected_end, the message in the user's `language`, else `default`, `en` or any; an empty object is the outage over) and announced as `account <ServiceOutage>`, the last one and the addresses answered by `account outage_status` (serverinfo.tcl). Missing: a status fetch while connected (the in-band signalling the XEP dropped in 0.3.0 is not wanted). | 🔵 MOSTLY |
| XEP-0461 | **Message Replies.** Replies with quoted fallback (in OMEMO chats too), code-point stripping, author-checked targets; a one-to-one message found by its id attribute where that differs from its origin-id (since 1.2.1). | 🔵 MOSTLY |
| XEP-0463 | **MUC Affiliations Versioning.** Since 1.2.0 (version 0.2.0; a skeleton since 1.1.6): a room whose disco#info names `urn:xmpp:muc:affiliations:1` is remembered in the account's store (module state `muc_mav`: the version and the list), and each later join of it carries `<mav/>` in its muc `<x/>`, a bootstrap or `since` the version kept; the room's answer before our presence (a full list or the changes, mucaffver.tcl) is laid over the kept list and not shown, the 110 self-presence's version confirms it, each later change stamped `since`/`until` (an occupant's presence or the room's message, a repeat applied once) moves it on, and anything that does not follow (another `since`, a change naming no JID, a version we did not reach, the feature gone) forgets the list so the next join asks for all of it. While confirmed, `muc members` (OMEMO's readers among its callers) answers from it with nothing sent. Since 1.3.0 a room followed through MUC/Sub without joining is remembered from its disco#info too, and the version kept from an earlier join moves on with each change MUC/Sub relays stamped since it (a change since another version forgets the list), so the next join asks for less; XEP-0463 0.2.0 asks only in a join's presence, so a room never joined gets its first list at its first join. Tested with the in-process peer only (test_muc_mav.tcl): no rig server versions affiliations (neither Prosody 13 nor ejabberd 26.09). Missing: a rig against a server that does; a followed room's list is not confirmed (no self-presence), so `muc members` still asks it. | 🟡 WIP |
| XEP-0466 | **Ephemeral Messages.** Version 0.1.0, since 1.1.9 (reserved at 0.9.9-alpha6, a skeleton in 1.1.6). A timer per chat, a contact's or a room's: `ephemeral set_timer` sends the implicit negotiation (a bodiless message with `<ephemeral timer/>`, an origin-id and `<store/>`; timer 0 for off), and the newest message of the chat naming a timer, the peer's or our other device's (carbons, the archive), decides it; one without the element changes nothing. In a room, where the XEP says nothing of who may set it, the timer is a room setting: only a negotiation from the room, a moderator (role moderator, affiliation owner or admin) or our own devices counts; a room PM keeps its own timer. A timer is the chat's as named, however short, and our sends carry it (section 3.3; the XEP has no minimum); under one another party set below 60 s our own rows count down 60 s here. A stranger's bodiless negotiation (no subscription, no chat yet) is ignored. While it runs our sends carry it, in the clear beside any OMEMO (OMEMO 0.3 has no envelope for it). Our rows count down from the send, received ones from when our read point passes them (here or on another device), a gateway's contact's from their stamps as its network does (XEP-0100 gateway); and the end obeys `preserve_history`: on (the default) the row is retracted, what it said kept as its history and its `ttl`/`expires_at` left for the host to word it as disappeared (`message <Retracted>`); off, it is deleted with its edits, reactions, votes and files (`message <Expired>`) and a copy whose time ended before it was stored is not stored. A timer inside an OMEMO 2 envelope (section 5) is read on every path, the envelope's winning. A body that is only the change's XEP-0428 fallback (`<fallback for='urn:xmpp:ephemeral:0'/>`, a gateway's words) is a negotiation too, and a bounce of ours puts the timer back. A change is a notice (`ephemeral_timer`) and `ephemeral <TimerChanged>`; `urn:xmpp:ephemeral:0` is advertised. The opt-out `<i-want-out/>`, which the XEP leaves without a namespace, is neither sent nor read. (MTProto secret chats keep their own `expires_at`.) | 🔵 MOSTLY |
| XEP-0469 | **Bookmark Pinning.** `bookmarks pin` adds or removes `<pinned xmlns='urn:xmpp:bookmarks-pinning:0'/>` in a room's XEP-0402 bookmark extensions (every other extension kept; a room with no bookmark refused, never given one; a pin already as asked sends nothing), and `Bookmark.pinned` reads it, another device's or client's change included. The chat list's own pins and their order, rooms and 1:1 chats alike, stay in `urn:tacky:chatpins:0`; the library does not tie the two together, a host mirrors one into the other. | 🔵 MOSTLY |
| XEP-0470 | **Pubsub Attachments.** Experimental (0.2.0), since 1.2.0, for the microblog's posts (any feed's item): `microblog react` reads the account's own item (its id the bare JID) on the post's attachments node `urn:xmpp:pubsub-attachments:1/<item URI>`, sets `<reactions/>` (each once, at most 32) and `<noticed/>` with their timestamps, keeps every attachment it does not know, and publishes it again, or retracts it when nothing is left; `microblog attachments` lists each JID's, dropping an item whose id is no bare JID or that the service stamps with another publisher (`verified` when stamped); the account makes the attachments node for its own posts (publish model open, as a non-compliant service needs; the post's access model, on a community's feed the feed's from its disco#info meta-data, since 1.2.1; not again on an edit) and follows it, `<Attachments>` on a change. Tested against ejabberd 26.09 and Prosody 13 (their PEP services take the node). Since 1.3.0 `react` and `attachments` take `-item`, any item of any node (a comment, a gallery's picture), its attachments node the item URI's. Missing: the summary node of a fully-compliant service (none of the rigs is one); the account makes attachments nodes for its own posts only (not for its comments or other items), so another item takes attachments only where its publisher or the service made the node. | 🟡 WIP |
| XEP-0472 | **Pubsub Social Feed.** Experimental (0.2.1), since 1.2.0: `urn:xmpp:pubsub-social-feed:1` advertised; every `microblog` call takes any feed (-jid service, -node), the PEP microblog being XEP-0277's profile; `create_feed` makes a community's feed on a pubsub service with the base profile (pubsub#type, notify_retract, max_items max with a retry without, persist_items, send_last_published_item never, deliver_payloads false since 1.3.0) and itemreply publisher (also on a post's comments node since 1.2.1, with a retry without); `feeds` lists a service's social feeds (disco#items and each node's pubsub#meta-data, comments and attachments nodes left out), `feed` reads one's metadata; posts, comments and the followed feed's notifications as for XEP-0277. Tested against ejabberd 26.09 and Prosody 13 (a feed made, found, followed and posted to). Rich content (`-xhtml`, sanitised on read) as for XEP-0277 since 1.3.0. A text-only post to a gallery feed (pubsub#type `urn:xmpp:pubsub-social-feed:gallery:1`, read from the node's disco#info) is refused before it goes, since 1.3.0. Missing: `create_feed` makes the base profile only (no gallery or stories node of a community), and the feed's notifications are fetched one notification at a time (at most 32 items each). | 🔵 MOSTLY |
| XEP-0474 | **SASL SCRAM Downgrade Protection.** The server-first's hash of the offered mechanisms and channel-binding types is checked; a mismatch ends the authentication. | 🔵 MOSTLY |
| XEP-0477 | **Pubsub Targeted Encryption.** `urn:xmpp:pte:0` advertised; the `<encrypted by type/>` wrapper (pte.tcl) with `by` checked against the publisher. Two mechanisms: our own `urn:tacky:sealed:1` (below) for the account's state nodes -- mute list, pins, drafts, tags, pinned chats -- which every device reads again at each connect, and OMEMO 2 (`urn:xmpp:omemo:2`, omemo.tcl `encrypt_item`/`decrypt_item`, reached internally through `pubsub encryptItem`/`openItem`), an item whose XEP-0420 envelope holds the payload, encrypted to the target's OMEMO 2 devices and ours (never under 0.3) and opened once per device. Missing: no public method; not verified against another PTE client. | 🔵 MOSTLY |
| XEP-0478 | **Stream Limits Advertisement.** Client side: the `<max-bytes/>` of the server's `<limits/>` is read from every set of stream features (the post-authentication set over the pre-authentication one, a resumed stream's again) and no stanza longer than it is written; without one, 256 KiB is assumed (Prosody's default c2s stanza limit and the `max_stanza_size` of ejabberd's shipped configuration). A stanza over the limit is refused locally, nothing sent: `send` raises the error to its caller, and a request of ours is answered `policy-violation` with the reason, rather than the server ending the stream. A result of ours over the limit (a disco#info answer grown past a small `<max-bytes/>`) is replaced by an error `modify` `policy-violation` whose text names its size, so the requester is answered rather than left to time out; any other stanza over it is refused as above, the refusal naming the element by tag, type and id. A XEP-0114 component stream is not limited. Not read: `idle-seconds`. Not verified against a server that advertises limits. | 🔵 MOSTLY |
| XEP-0480 | **SASL Upgrade Tasks.** UPGR-SCRAM-SHA-256 and UPGR-SCRAM-SHA-1 requested on password logins and answered (iterations capped); tasks not asked for are refused. | 🔵 MOSTLY |
| XEP-0482 | **Call Invites.** Group call invites (with a Muji room) sent to the chat a call was started from or to a contact, stored as messages (content `call_invite`) with a state (pending, joined, declined, missed, elsewhere, ended) and the call's liveness; accept, reject, retract and left patch the row (a retract only from the inviter); someone else's live invite rings (`groupcall <Invited>`), history and the archive never do. Checked against Dino's source (2026-11-02): its `<invite video multi>` with `<muji room/>`, its answers, and the `urn:xmpp:call-message:1` copy it adds beside each (not needed: the call-invites element is always there) match ours. Since 1.2.1, in a chat whose OMEMO is on, ours go inside an OMEMO 2 envelope (XEP-0420), nothing of them in the clear, to the chat's OMEMO 2 devices alone (a device on the 0.3 list alone, Dino's, is left out); a chat with none refuses `start` and `invite` (`TACKY GROUPCALL ENCRYPTED`) and withholds an answer with a `<Warning>`; enveloped ones are read as clear ones are (test_groupcall_omemo.tcl). Since 1.3.0 an invite to a direct Jingle session (`<invite><jingle sid jid?/></invite>`) is a `call_invite` row with its `sid` and no room, and, arriving live in a 1:1 chat, rings as a XEP-0353 propose does (`calls <Incoming>`, the stranger rule, one call at a time); `calls accept` answers `<accept id><jingle sid jid?/></accept>` the way the invite came and takes the session-initiate with that sid from the JID it names (else its sender), `calls reject` answers `<reject/>`, the inviter's `<retract/>` ends the ring missed, and the row reads joined, declined or missed (test_calls_invite.tcl). Missing: we send no invite to a direct Jingle session ourselves (one-to-one calls go out as XEP-0353 proposes; a `<jingle/>` invite of ours would need the peer's `<accept/>` read as a proceed, and Dino, the one client with call invites, sends and reads none: its code for them is commented out); not run live against another client (tests/interop/calls.md). Since 1.2.4 a sealed invite carries XEP-0384's fallback body beside the ciphertext, so a push service that wakes only for an OMEMO message with a body (anotherim-server's mod_apush once it tells sealed signals apart) rings the peer's phone; the sealed answers stay bodiless. Since 1.2.6 an answer goes the way its invite came: accept, reject and left to an invite that arrived in the clear go in the clear (a peer on OMEMO 0.3 alone, Dino, gets them), an answer to a sealed invite stays sealed. | 🟡 WIP |
| XEP-0483 | **HTTP Online Meetings.** A meeting on a web service (Jitsi, Galene) asked of the server and shared by XEP-0482 invitations; a cheap fallback for group calls on servers without Muji peers. Since 1.2.0 (a skeleton in 1.1.6): `meetings services` reads the server's disco#info for its meeting types, `create` sends the XEP's IQ get (type, id, desc) and answers the Meeting (the join URL and the initiate URL, only https or web+ ones; a refusal's text and a quota's retry time to -onerror); `invite` sends the `<invite/>` with `<external/>` and `<meeting/>` and the OOB and body fallbacks, `accept` (with the meeting), `reject`, `leave` and `retract` their answers; a received invitation (live, undelayed) is `<Invited>` and its row the body fallback (the OOB link no longer a file), answers to ours from their addressee `<Answered>`, the inviter's retract `<Retracted>`; a Muji call invite stays groupcall's. Since 1.2.1, in a chat whose OMEMO is on every meeting message was refused (`MEETINGS ENCRYPTED`) rather than put the URL, the meeting's bearer secret (section 8), in the clear; since 1.3.0 it goes inside an OMEMO 2 envelope exactly as groupcall's 0482 invites do (groupcall Post: XEP-0384's fallback body beside an invitation's ciphertext, answers bodiless), refused only in a chat whose devices are on OMEMO 0.3 alone, an enveloped one read as a clear one is, and an answer to an invitation that came in the clear goes in the clear (test_meetings_omemo.tcl). `:invite:0` is advertised. Tested on the XEP's examples (test_meetings.tcl). Since 1.3.0 `services` and the new `providers` also walk the server's disco#items (the first 50 items without a node, each asked its disco#info) for providers offering meetings, `providers` answering each with its types, and `create` asks the provider of its type (or `-to`). Since 1.3.0 the invitations, sent and received (the newest 256), are kept in the account's store, so an answer or a retract after a restart is still told and an accept still carries the meeting. Missing: a peer's caps are not asked before inviting it; joining is the host's (it opens the URL); a sealed message whose keys never come is withheld with a log line only (no event). | 🟡 WIP |
| XEP-0484 | **FAST.** HT-SHA-256-EXPR/ENDP/NONE token request (-EXPR first, -ENDP on TLS 1.2) and login, server proof checked, password fallback; rotated tokens kept for reconnects and presented past their stored expiry for the server to judge; count and invalidate sent (an invalidate on a disabled account held until it is enabled). Not done: TLS 0-RTT (optional). | 🔵 MOSTLY |
| XEP-0486 | **MUC Avatars.** Room vCard avatar fetched on join and refetched when the room announces a new hash (presence or status 104); owners set or remove it. | 🔵 MOSTLY |
| XEP-0488 | **MUC Token Invite.** Join-by-link, since 1.2.0 (version 0.1.0; a skeleton since 1.1.6): `muc create_invite_link` asks the room for a token (`counter` 1 unless reusable, `delay` from `expires`) and answers `xmpp:room?join;password=TOKEN`; `invite_links` reads the room's `<tokens/>` (uses left, time left, creator); `revoke_invite_link` takes a token or its URI; `join_by_link` joins with the token as the password (the account's default nick unless named) and tells an `<expired-token/>` refusal as an expired link; a room whose disco#info lacks `urn:xmpp:muc-token-invite:0` is not asked, and a refusal (also written as a result carrying `<error/>`, as the specification's examples do) is told in words. Tested with the in-process peer only: neither Prosody 13 (no community module either) nor ejabberd 26.09 hands tokens out. Missing: a rig against a server that does; nothing is advertised (a client needs nothing to join by link). | 🟡 WIP |
| XEP-0490 | **Message Displayed Sync.** Per-chat read point on the account's private PEP node: the newest message of the other side read, by its stanza-id (our account's for a chat or a room's private chat, the room's in a room), published only where publish-options is supported, never behind the read point and never twice; items from our other devices and other clients (Conversations' node options, Gajim's and Dino's private-chat items, slixmpp's without `by`) applied forward-only, and one naming a message not here yet applied when it arrives. No server-assist. Tested on ejabberd and Prosody between two devices and a client publishing as Conversations does; not tried by hand against the real clients. | 🔵 MOSTLY |
| XEP-0491 | **WebXDC.** Experimental (0.1.4). Since 1.2.0 (a skeleton in 1.1.6): `webxdc send_app` sends a .xdc as a file share (`message send_file`, media type `application/webxdc+zip`) under a fresh `<thread/>`, the instance's app_id; a received app (SIMS, bare or in its reference, XEP-0447, or an OOB `.xdc`) is a row whose `media` names `webxdc` beside `file` and whose `thread` is the app_id. State updates (`<x xmlns='urn:xmpp:webxdc:0'/>`: document, summary, the XEP-0335 JSON payload, the info as the body) are sent by `send_update` and read on every path (live, carbons, the archive, rooms, after decryption), never a chat row: filed per instance in arrival order in webxdc_update (deduplicated on the id and sender, at most 128 KiB of payload and 20000 updates an instance), `webxdc updates -since` and `<Update>`; realtime data (section 8) sent by `send_realtime` as a no-store headline (groupchat in a room) and told live only as `<Realtime>`. The sender is the contact's bare JID, in a room its occupant id. Tested on the XEP's examples (test_webxdc.tcl). Since 1.3.0, in a chat or room whose OMEMO is on, both go inside an OMEMO 2 envelope to its :2 devices and ours (nothing of the app beside the ciphertext, an update bodiless with `<store/>`, realtime data with `<no-store/>`) and are read back after decryption (test_webxdc_omemo.tcl, test_omemo_muc.tcl, through real OMEMO 2 sessions); a chat none of whose devices reads OMEMO 2 refuses both (`WEBXDC ENCRYPTED`) rather than go in the clear, and an OTR or MTProto secret chat or an encrypted Matrix chat with that module's error. Missing: the host renders and sandboxes the app; an update sent while the chat's keys are still being fetched is dropped after about 10 s, filed as ours though nobody got it; a sealed update this device cannot open is an unreadable placeholder row like any message. | 🔵 MOSTLY |
| XEP-0492 | **Chat Notification Settings.** Stored in bookmark extensions, scoped to this client's identity, `<advanced/>` and foreign children kept; 0.9.9-alpha1's `conference/text`-scoped setting read as unscoped (its `<advanced/>` kept by the unscoped write that replaces it, since 1.2.4); since 1.2.4 a scoped write with no attribute-free setting beside it adds one with the same value (§3's fallback). `Bookmark.notification` gives the level this client applies with every bookmark, so a host can follow another client's change from `bookmarks <Changed>`. Room alerts, `notify get` and the chat list follow our own mute policy, then this setting, then the default. | 🔵 MOSTLY |
| XEP-0493 | **OAuth Client Login.** OAUTHBEARER (RFC 7628) under SASL2 and RFC 6120 SASL, a FAST token requested inline so later sign-ins need no OAuth; the discovery dial (empty token, the server's RFC 8414 metadata URL), dynamic client registration (RFC 7591, a native client with `client_secret_post`, a web one for an https redirect such as the browser tab's own page, the secret kept in the account's store), the authorization-code grant with PKCE S256 (`account oauth_begin` answers the URL to open, `oauth_finish` trades the code; `offline_access` asked for when the metadata lists it, so a refresh token is issued), one refresh per sign-in on a refused token; a device is linked (`link_device`) from an OAuth account as from a password one. ejabberd's `X-OAUTH2` is presented when OAUTHBEARER is absent, and `oauth_begin` on ejabberd answers its own page (`/oauth/authorization_token`, the implicit grant, scope `sasl_auth`, the JID fixed), found at the host's `authorization_endpoint` or derived; `oauth_finish -url` takes the URL the browser came back to in either flow. Metadata read from a well-known URL must name the issuer that URL is of (RFC 8414 §3.3), the authorization and token endpoints must be https (or http to this machine), and a server listing code challenge methods must list S256. Receiving the redirect is the host's; in the browser build the page makes these HTTP exchanges for the worker (`-transfer memory`), so the servers must allow its origin (CORS). | 🔵 MOSTLY |
| XEP-0494 | **Client Access Management.** `clients list` (id, type, connected, first/last seen, auth, permission, user agent) and `clients revoke`; `<password-reset-required/>` explained. Asked again in Prosody's pre-XEP namespace when the server has no `urn:xmpp:cam:0`. `clients supported` (since 1.1.8): `urn:xmpp:cam:0` in the account's disco#info (anotherim-server's mod_client_access), else a list answered in either namespace. Since 1.1.8 the rows also carry `sessions` (resource, address, online or hibernated, since), `push` (the push services) and `last_ip` from anotherim-server's `urn:tacky:client-access:0` children (docs/protocol/client-access-0.md), empty from other servers. | 🔵 MOSTLY |
| XEP-0495 | **Happy Eyeballs.** Since 1.2.0, on by default since 1.3.0: the installation setting `happy_eyeballs` turns it off at "0" (unset or anything else is on; before 1.3.0 it was on only at "1"; the session's `-happy-eyeballs`, 1 by default since 1.3.0, the core's `happy_eyeballs`): an SRV dial takes the records one priority group at a time, resolves every target of the group at once, races their addresses as RFC 8305 says (IPv6 first, the families alternating, each family in the SRV order, 250 ms between attempts or none after a failure, IPv4 held 50 ms for AAAA answers still out) and secures the first to connect; the next priority only once the whole group failed, and a winner whose TLS fails leaves the group's other targets to be walked one by one. Off, each target is dialled in turn, its own addresses raced (since 1.0). A named host or a proxy dials as before: a proxied account never races nor resolves anything itself, it dials the proxy once (tacky-core's stream_socks5). The setting is read at every `account enable` and handed to the clients already built when it changes, so it counts from an account's next connect (test_conn_settings.tcl, through the setting). Tested with a scripted SRV set and a loopback port whose SYNs are dropped (tacky-core's cov_stream and cov_transport). Since 1.3.0 an attempt that loses the race, or a race given up, is cut and its socket closed at once (Unix; on Windows it still lasts until its own bound). Missing: a run on a real dual-stack network (the rigs dial a named host on loopback, so they exercise the default-on setting's path, not the race); the cut on Windows. | 🔵 MOSTLY |
| XEP-0501 | **Pubsub Stories.** Experimental (0.2.0), with XEP-0472, since 1.2.0 (skeleton since 1.1.6): `stories publish` uploads the file (XEP-0363) and publishes an Atom entry with its one enclosure and the caption on our `urn:xmpp:pubsub-social-feed:stories:0` PEP node (publish-options: access model presence, persist_items, max_items max), then retracts it when it expires (`-expires`, a day by default; the expiry kept in the store, so a restart retracts what expired meanwhile), `delete` before then; the node's namespace and its `+notify` advertised, a contact's or a followed person's stories told as `<Published>` (an entry with none or several enclosures, or already expired, left out) and kept in the store until they expire (at most 512), `<Retracted>` on a retract and, since 1.3.0, when a kept one expires (at its expiry, or at the next `<Ready>` after a restart); `list` reads one person's node or answers the kept ones and our own; `mark_viewed`, since 1.3.0 synced to the account's other devices through the sealed list `urn:tacky:stories-viewed:0` (joined by union, each view until its story expires). Tested against ejabberd 26.09 and Prosody 13 with their upload services (test_stories.tcl). Since 1.3.0 the node's `pubsub#type` (`urn:xmpp:pubsub-social-feed:stories:0`) and `pubsub#item_expire` (from `-expires`) go with the publish-options (asked again without them where refused), and a reader takes a person's item_expire from their node's disco#info meta-data (a day when it names none). Missing: a view arriving from another device is not told as an event (`list` answers it); neither rig lists `pubsub#item_expire` in a node's meta-data (Prosody 13's PEP has no such field), so against them a reader takes a day; the viewed sync is unit-tested only (no rig runs two devices of one account with OMEMO here). | 🔵 MOSTLY |
| XEP-0503 | **Server-side Spaces.** Since 1.2.0 (version 0.3.0; reserved at 0.9.9-alpha6, a skeleton since 1.1.6): spaces are pubsub nodes (`pubsub#type urn:xmpp:spaces:0`) on the account's server's service (pubsub.<domain>), a space's JID `SERVICE/NODE` (or its `xmpp:service?;node=` URI): `spaces list` reads the account's subscriptions and affiliations, each node's disco#info (non-spaces left out) and items (rooms in order, the avatar's https URL, the membership state); `create` makes a node with the §3 configuration (open, or authorize when private) titled with the name and subscribes to it; `join` (subscribed or pending), `leave`, `delete`, `add_room` (a XEP-0402 `<conference/>` item under the room's JID) and `remove_room` (retracted with notify); `<Changed>` after each; refusals in words; a room whose disco#info names its space (a `urn:xmpp:spaces:0` form's `parent`, or `muc#roomconfig_pubsub` in a room with the `urn:xmpp:spaces:0` feature) carries it as `ChatEntry.space`, kept in the store. Since 1.3.0: what a session's first `list` read is kept and moved on by the space nodes' notifications (items published and retracted, purge, delete, configuration; from the node's service alone, through pubsub's subscription bookkeeping) and by the account's own changes, each told as `<Changed>`, and later lists answer from it with nothing sent (asked again after a disconnect); a room's claimed space is checked against the space's items (§5.5: the kept space, or its items asked of our own server's pubsub service once a session, at most 200 spaces; a claim of another service's space is never asked and stays unverified unless that space is kept) as `ChatEntry.space_verified`; `browse` lists any pubsub service's spaces (XEP-0462's filter where the service advertises `urn:xmpp:pubsub-filter:0`, else every node's disco#info, at most 200); the Space type carries `banner` and `subnodes` (XEP-0330, as xmpp: URIs). Tested against an in-process service (test_spaces.tcl) and on ejabberd 26.09's mod_pubsub (create, add a room, join and see it, leave, remove, delete; a subscriber refused publishing; a member told of a new room by the notification, browse finding the space). Missing: §5.5 checked only in-process (no rig room names a space), and a room in another server's space shows unverified; XEP-0462 checked only in-process (no rig service has it); a followed (MUC/Sub) room's disco#info does not yet learn its space. The Prosody rig's mod_pubsub runs the refusal case alone (a delete breaks its subscriptions index). | 🟡 WIP |
| XEP-0507 | **Jingle Content Category.** Experimental (0.1.0). Screen sharing: the XEP's `<category name/>` (slides, speaker, sl, main, alt, RFC 4796's SDP `a=content:`) mapped to the API's ContentCategory, a screen `slides` and the camera `speaker` (modules/jinglecategory.tcl). Since 1.2.0 (a skeleton in 1.1.6): `calls set_screen_share` marks the call's video contents slides or speaker in a description-info (the XEP defines no exchange of its own; a video without a category is the camera) and tells `<ScreenShare>`; the peer's categories, in its session-initiate, session-accept or a description-info carrying only categories, are `CallRow.category` and `<ScreenShare>` for the peer; anything else in a description-info stays unsupported-info. Tested in test_calls_category.tcl. Since 1.3.0 a video's categories are RFC 4796's `a=content:` line in the SDP the backend is given, and an SDP's `a=content:` (a Matrix peer's offer or answer) is read back as the video's categories, so it lands in `CallRow.category` (jinglesdp.tcl). Missing: the pixels are the host's to switch (the native backends capture no screen); a second video content for camera and screen side by side is negotiated only on the `remote` backend (since 1.2.0, content-add); renegotiating a category into the backend's session mid-call (the native backends cannot renegotiate; a description-info changes the row, not the SDP). | 🟡 WIP |
| XEP-0509 | **Initial Authentication Pipelining.** Since 1.2.0, behind the installation setting `iap` "1" (the session's `-iap`, off by default; tacky/xmpp/session/iap.tcl): the pre-authentication features of an encrypted client stream that carry a `<config-version/>` (scheme `opaque` or none) and a SASL2 offer are kept in the session, and its next dial writes the SASL2 `<authenticate/>` (a FAST token, SCRAM or PLAIN as the kept offer allows, Bind 2 and a resume with it) right behind the stream header with the version in it, before the server's header and features; those are read as they come, the new version kept, and a `<config-version-mismatch/>` authenticates again on the same stream from the features just read (a FAST token with the next count), any other failure being an ordinary one. Never on a cleartext, component, bare or OAuth-discovery stream. The setting reaches the session as `happy_eyeballs` does: read at every `account enable`, handed to built clients when it changes (test_conn_settings.tcl). Tested against a scripted server (test_session_iap.tcl). Since 1.3.0 what is kept outlives the process: each change is the session's `iap_kept` event, stored in the account's row of the store (module state `account` `iap`; the version, its scheme, the pre-authentication features and the server they came from, no credential: a FAST token stays where it was) and handed back as the session's `-iap-kept` at every `account enable`, so a new process's first dial pipelines; a `<config-version-mismatch/>` before the features clears it, features with a new version replace it, and one learned from another domain or endpoint, or that does not read, is dropped and cleared (test_session_iap.tcl, test_conn_settings.tcl). Missing: no rig server advertises a config version (neither Prosody 13 nor ejabberd 26.09), so it is untested on the wire, and off by default for that reason. | 🟡 WIP |
| XEP-0511 | **Link Metadata.** Version 0.1.1, since 1.1.6 (module `linkmeta`, setting `link_previews`: never, sender (the default), always). Sending, under `always`: the body's first https link is fetched by the sender alone over the public-only path (no private address, a redirect's neither, no proxy: a proxied account and a disabled one make none), HTML 1 MiB / 4 s, og:image only when it is at most 32 KiB, carried as a data: URI; the `<rdf:Description/>` rides inside the OMEMO 2 envelope (none under the legacy profile, never beside a ciphertext); a send waits 5 s at most and goes without it; `linkmeta preview` gives a composer the same preview, cached 10 minutes. Receiving: what the sender attached, never fetched, as `Message.link_metadata` (about a link in the body, texts cut and cleaned, a data: image its bytes confirm, 64 KiB, 4 per message). Not done: thumbnails of larger images (Tacky draws none), og:video, alt text and languages are not shown, a correction keeps the first previews, Conversations' OGP form untested, backups leave them out. The XEP defines no disco feature. | 🔵 MOSTLY |
| XEP-0513 | **Explicit Mentions.** `<mention xmlns='urn:xmpp:mentions:0'/>` sent beside each XEP-0372 mention reference (by occupant id in a room that vouches for them, else by bare JID; an occupant's real JID only in a non-anonymous room) and read into `Mention` (`kind` user, everyone or role, with `jid`, `occupant_id`, `role`, `noping`, `active`), offsets kept past reply quotes, a reference and a mention of one person over one span kept as one; `#channel` and the role groups sent and read; a mention of our occupant id (vouched for), our JID, or of the room or a role we hold from a moderator, admin or owner (XEP-0513 §3.6), sets `mentions_me`, `<noping/>` never does; more than 64 are ignored. Partial: affiliation, hat, space and server groups are not read, `#associations` is not advertised, and `noping`/`active` are read but never sent. `message <Mentioned>` is XEP-0452's, for a room we are not in (since 1.2.0). | 🔵 MOSTLY |
| XEP-0514 | **Emoji Markup.** Not wanted: libtacky shows Unicode emoji only. A received message's markup is not read, its body text is shown; nothing is sent and `urn:xmpp:markup:emoji:0` is not advertised. (The skeleton of 1.1.6 and an implementation made for 1.1.9 were taken out before 1.1.9, 2026-10-27.) | ⛔ NOT SUPPORTED |
| XEP-0515 | **TLS Channel-Binding Downgrade Protection.** Version 0.1.1, client side. The SCRAM server-first's `t=` (the TLS version the server's end of the connection runs, four lowercase hex digits) is compared with this stream's own (0304 for TLS 1.3, 0303 for TLS 1.2), on RFC 6120 SASL and SASL2, beside XEP-0474's `h=`; a different, malformed or unexpected value (a stream in the clear) ends the authentication before any proof goes out, naming XEP-0515 and both versions. A server sending no `t=` is answered as before. No server ships it yet (ejabberd 26.09 and Prosody 13 with `mod_sasl_ssdp` send only `h=`), so it is tested against the in-process peer only, over the real stream core's TLS 1.3 and 1.2 too. | 🔵 MOSTLY |
| XEP-0518 | **Payment Required.** Version 0.1.0, Experimental. As the payer, since 1.2.0 (a skeleton in 1.1.6): a service's refusal of a message, presence or IQ we sent (matched by id, a presence by its to; an error naming nothing of ours is ignored) with `<payment-required/>` and an `<invoice/>` is held under its session and told as `payment <InvoiceRequired>` (options, QR payloads, expiry, purpose, reason), a refused message's row failing `payment-required`; `pay` retries the refused stanza with `<payment session><proof type/></payment>` (a message row through `message resend` under its id, a room join made again, anything else written again), `get_invoice` asks for one ahead and `pay` on it puts the payment on the next message or presence to the target; payment-pending is `<PaymentPending>` and retried after retry-after; a second refusal is `<InvoiceRequired>` again with its reason; a `<receipt/>` from the issuer is `<Receipt>`; `invoices`, `dismiss`. Nothing is paid or retried unasked. `urn:xmpp:payment:0` is advertised. Since 1.3.0 the held invoices are kept in the account's store (at most 64, lapsed ones dropped, a refused message's going once its row is no longer failed `payment-required`), so a restart lists them, `pay` takes them and a pending retry is armed again; a refused IQ the host asked for has its caller wait and the paid retry's answer is its, no longer than the request's own timeout (then, at `dismiss`, a lapse, `iq failAll` or the end, it hears the refusal; the invoice stays for `pay`), while an IQ the library sent itself (disco, MAM paging) hears the refusal at once as in 1.2; with nobody waiting the paid retry's result is `<Receipt>`; a XEP-0158 CAPTCHA form with the `urn:xmpp:payment:0` field and an invoice beside it is `<InvoiceRequired>` kind `captcha` with the challenge's id, which `pay` answers with the session in that field. Tested on the XEP's examples (test_payment.tcl). Missing: invoices are not kept per language (xml:lang); a non-payment error to a paid IQ retry nobody waits on (after a restart) or to a paid CAPTCHA answer reaches the log alone; the host draws the options and the payment itself is made out of band. | 🔵 MOSTLY |
| urn:tacky:sealed:1 | **Sealed state items, a XEP-0477 mechanism of ours.** `<encrypted xmlns='urn:xmpp:pte:0' by type='urn:tacky:sealed:1'><sealed ts usec>`: the item's payload under AES-256-GCM, the content key sealed (X25519) to each own device's long-lived drafts key in `urn:tacky:drafts-keys:0` that OMEMO trusts, the whole signed by the publishing device's OMEMO identity and bound to the node and item id (chatsync.tcl's header), so the server reads nothing and can plant or move nothing; read again by every device at each connect, which an OMEMO ratchet cannot be; when a device of ours publishes its key later (or becomes trusted), a device that can read the items seals them again to it under their own stamps, so it gets the drafts, pins and lists already there, and until it can read the mute list and pins it publishes none of its own over them. A device without an OMEMO identity keeps drafts, tags and pinned chats to itself and publishes the mute list and pins in clear; a mute list or pins in clear is read only while no sealed one has been read or written here (since 1.1.0-beta1). Legacy reads: a sealed `urn:tacky:drafts:1` `<draft/>` on the drafts node is still opened, but no tagged release ever wrote that name (the writers of 0.9.9-alpha3 to 1.0.0-alpha4 used older prefixes, which are in its associated data and signature, so their envelopes do not open under it), so in practice it finds nothing (`docs/protocol/drafts-1.md`); a tags list in that envelope is not read since 1.0.0-beta9 (cda00c53); mute lists and pins under the older prefixes are not read. Devices older than 1.0.0-alpha5 do not read the sealed items (their mutes and pins show defaults until they upgrade). Missing: not verified against a second device by hand. Specification: `docs/protocol/sealed-1.md` and `docs/protocol/drafts-keys-0.md`. | 🔵 MOSTLY |
| urn:tacky:drafts:0 | **Synced drafts, no XEP.** A chat's unsent text follows the account across its devices: one item per chat in the private PEP node `urn:tacky:drafts:0` (chatsync.tcl; `chats set_draft`/`draft`), sealed under `urn:tacky:sealed:1`; newest stamp wins; a clear-text draft is never read. Missing: not verified against a second device by hand. Specification: `docs/protocol/drafts-0.md`. | 🔵 MOSTLY |
| urn:tacky:tags:0 | **Chat list tags, no XEP.** Folders as sets of display filters over every account's chat list at once (`tags list`, `set`, `remove`, `select`, `active`, `match`, `<Changed>`): three fixed built-ins (all, unread, groupchats) and custom tags filtering by account, JID glob, roster groups, kind, mute and unread, and whether a contact is a bot or a room a broadcast channel (`bot`, `channel`, since 1.2.0: People, Bots, Groups and Channels), with chosen chats always in and excluded chats always out (since 1.2.0), each optionally on the accounts it was picked on (`chat_accounts`, `exclude_accounts`, since 1.3.0), in the user's order (`tags order`, since 1.2.0), each a `TagFilter` the hosts apply to their rows as `tags match` does; the custom list is the installation's and goes to every account's private node `urn:tacky:tags:0` sealed under `urn:tacky:sealed:1` as a draft is (pte_seal.tcl) and read only when signed by this device or another of ours the user verified (since 1.1.0-beta1), newest stamp winning; the active tag is this device's. Specification: `docs/protocol/tags-0.md`. | 🔵 MOSTLY |
| urn:tacky:chatpins:0 | **The chat list's pinned chats, no XEP.** `chatlist pin`, `unpin` and `move` (since 1.2.3, a pinned chat to another place) and the rows' `pinned` place: the pin order is the account's, kept in its settings with a microsecond stamp and published to the private node `urn:tacky:chatpins:0` (one item, `current`, `<chats><chat jid/>...</chats>` in pin order) sealed under `urn:tacky:sealed:1` as a draft is (pte_seal.tcl) and read only when signed by this device or another of ours the user verified (since 1.1.0-beta1), newest stamp winning and a newer list replacing the pins whole; a chat the list names that has no row on a device yet keeps its place; pins made before the sync go up on the first connect to an empty node and give way to a list already there; without an OMEMO identity the pins stay on the device. Closed chats are not synced. Missing: not verified against a second device by hand. Specification: `docs/protocol/chatpins-0.md`. | 🔵 MOSTLY |
| urn:tacky:chatunread:0 | **Chats marked unread, no XEP.** `chatlist mark_unread` (since 1.2.4) and the rows' `marked_unread`: a flag beside the real `unread` count, taken away when the chat is read here (`message mark_own_read`, `chats view`, the read point moved or not), when our read point moves past the moment of the mark (a message of ours, another device's XEP-0490 read point or displayed marker at a newer message), and by `mark_unread` off; a new message from the contact leaves it. The marks are the account's, kept in its settings with a microsecond stamp and published to the private node `urn:tacky:chatunread:0` (one item, `current`, `<chats><chat jid ts/>...</chats>`) sealed under `urn:tacky:sealed:1` as the pins are (pte_seal.tcl), read only when signed by this device or another of ours the user verified, a newer list replacing the marks whole; a secret chat's mark stays on the device. Missing: no XEP (XEP-0490 moves a read point forward only), so other clients neither see nor clear a mark except through a XEP-0490 read point at a newer message; not verified against a second device by hand. Specification: `docs/protocol/chatunread-0.md`. | 🔵 MOSTLY |
| urn:tacky:omemo-chats:0 | **The per-chat OMEMO choice, no XEP.** `omemo set_enabled` and `set_mode` for the chats with an explicit choice, as one list (`<chats><chat jid enabled mode/>...</chats>`) on the private node `urn:tacky:omemo-chats:0` sealed under `urn:tacky:sealed:1` as a draft is (pte_seal.tcl): read only sealed and signed by this device or another of ours the user verified (not one blind trust alone takes: the server can add such a device to our list) and only when newer than the list here (no replay of an old "off"), a newer list replacing the choices whole and told as `<Enabled>`, `<ChatState>` and `<RoomStatus>`; without an OMEMO identity the choices stay on the device. Missing: not verified against a second device by hand. Specification: `docs/protocol/omemo-chats-0.md`. | 🔵 MOSTLY |
| urn:tacky:omemo-trust:0 | **OMEMO trust decisions, no XEP.** What the user decided about a device (`omemo trust` without `-blind`: trusted, untrusted, undecided; `accept_identity`: a new key accepted; since 1.2.5 a verified key moved to blind trust, as `undecided` with `blind='1'`, which leaves the key trusted but no longer verified on the other devices), each bound to the key's fingerprint and stamped, on the private node `urn:tacky:omemo-trust:0` sealed under `urn:tacky:sealed:1` as a draft is (pte_seal.tcl): read only sealed, signed by this device or another of ours the user verified (not one blind trust alone takes: the server can add such a device to our list) and newer than the last list; merged per device, the newest stamp winning; applied on another device only to the same key and only once that device has pinned it (or seen it claimed, for an accepted key) itself, waiting until then; a synced verification ends blind trust for the contact. Missing: not verified against a second device by hand. Specification: `docs/protocol/omemo-trust-0.md`. | 🔵 MOSTLY |
| urn:tacky:omemo-link:0 | **OMEMO verification through a device link, no XEP.** `account link_device` puts this device's OMEMO device id, fingerprint and a one-time secret in the QR link (`omemo`, `ofp`, `osec`); the device made from it (`add_from_uri`) verifies the showing device when our server serves exactly that key, and publishes its own id and key under an HMAC-SHA-256 of the secret on the private node `urn:tacky:omemo-link:0`; the showing device verifies it when the MAC is one of its secrets' (spent at once, kept a day) and the key matches (omemolink.tcl). Told as `omemo <LinkVerified>` on both, `<LinkVerifyFailed>` for a key that differs. Missing: not tried on two phones by hand. Specification: `docs/protocol/omemo-link-0.md`. | 🔵 MOSTLY |
| urn:tacky:history-transfer:0 | **Encrypted history handed to another device of the account, no XEP.** `historytransfer request` asks another device of ours for the OMEMO messages it read; both devices show the same seven emoji from a committed per-transfer X25519 exchange (indices, emoji and names, as calls show theirs), and after `confirm` on both (which leaves OMEMO trust alone) the asked device uploads gzipped, AES-256-GCM sealed parts (XEP-0363) under a key bound to that exchange and to a ticket sealed to the asking device's seal key and signed by its identity; the asking device keeps what it lacks in place of its runs of unreadable messages, marked `transferred_from` with no `sender_fp`, and its read mark moves up to the newest kept message but stops below a message it received itself and has not read. Rows by an allow-list (OMEMO, and MLS in a build that carries it; never a secret chat); a device that keeps asking is backed off; integration/test_history_transfer.tcl hands three messages between two libtacky clients of one account on the ejabberd rig (historytransfer.tcl). Missing: not tried between two real devices with a person at each; in the browser worker the page moves the parts (`<Upload>`, `<Download>`), not tried against an upload service in a browser (CORS); reactions, receipts and unencrypted messages are not handed over; the handed-over mark is not in backups. Specification: `docs/protocol/history-transfer-0.md`. | 🔵 MOSTLY |
| urn:tacky:jingle:jet-omemo:2 | **JET-OMEMO 2, a XEP-0391 envelope of ours.** XEP-0396 needs an OMEMO 0.3 key-transport message, which OMEMO 2 has not (its payload-less message is the empty one, and its header no `<iv/>`): the transport secret (key and IV) goes as `<secret xmlns='urn:tacky:jingle:jet-omemo:2' sid name cipher>` in the XEP-0420 envelope of a full OMEMO 2 message, bound to the Jingle session, the content and the cipher, the envelope's `<from/>`/`<to/>` checked; `<security type='urn:tacky:jingle:jet-omemo:2'>`; advertised only when the omemo module speaks OMEMO 2 with XEP-0420; used when the chat writes OMEMO 2 and the device advertises it, AES-256-GCM when it advertises that cipher. Written up as a proposal for the XSF: docs/proposals/jet-omemo-2.md. Missing: no other implementation. Specification: `docs/protocol/jingle-jet-omemo-2.md`. | 🔵 MOSTLY |
| urn:tacky:jingle:dtls-omemo:0 | **Sealed DTLS fingerprints for direct file transfers, no XEP.** A data-channel session's DTLS fingerprints sealed with OMEMO as a one-to-one call's are (the `http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification` element), with the device advertising this feature: whatever the chat's OMEMO switch and under JET too; OMEMO 2 to a device advertising JET-OMEMO 2 in a chat that writes it, else OMEMO 0.3; a sealed fingerprint from anyone opened and answered sealed; a seal that will not open, one from a device the user declined, a plain fingerprint (or one both plain and sealed) from a device advertising the feature end the session security-error, and a send goes by upload. Not advertised by Conversations or older libtacky, which get plain fingerprints. Specification: `docs/protocol/jingle-dtls-omemo-0.md`. | 🔵 MOSTLY |
| urn:tacky:pep-expiry:0 | **A status that ends by itself, no XEP.** `<expires xmlns='urn:tacky:pep-expiry:0' at='DateTime'/>` inside a XEP-0107 `<mood/>` or XEP-0108 `<activity/>` (`mood set -expires`, `activity set -expires`): our readers take a status past its `at` as none (one arriving expired is none, one kept reads as none after it, and `<Changed>` says so at that moment, also after a restart); the publishing device clears its node at the expiry when online, else at its next sign-in, and only when the item there is still the one it published. Other clients ignore the element and see a normal status until the next publish. Specification: `docs/protocol/pep-expiry-0.md`. | 🔵 MOSTLY |
| urn:tacky:mail:0 | **Delta Chat through the domain's mail gateway, no XEP.** Since 1.3.0, module `chatmail` (docs/protocol/mail-0.md): the account's bare JID is its Delta Chat address, contacts are `addr\40domain@<gateway>` and groups the gateway's rooms, ordinary chats. The device is the Delta Chat client: the chatmail MIME both ways (chatmail spec 0.37, `tacky::xmpp::chatmail`, a bounded MIME reader and writer of its own), RFC 9788 header protection, OpenPGP with the account's key (`ox`) to every recipient and itself, signed; Autocrypt Level 1 peer state from the headers and gossip; received mail stored as any message (`encryption` `openpgp`, the signer as `sender_fp`, verified only after SecureJoin) with replies, files (kept at rest as OMEMO files), stickers, voice, places, reactions, edits, retractions (kept), MDNs, contact cards and timers in their XEPs' semantics; first contact and classic contacts in the clear, groups never; SecureJoin both roles (`chatmail invite`, `join`, `<SecureJoin>`, `<Verified>`), groups (`create_group`, `add_member`, `remove_member`, `rename_group`, `set_group_avatar`, the member rules, the `<members/>`, `<name/>`, `<avatar/>` hints), the profile picture once per change (Chat-User-Avatar), stickers from `stickers send`, ciphertexts over 64 KiB by the upload service's url both ways (size-bounded; a mail that cannot be fetched stays its notice), the gateway's `prefs`. Setting `mail_enabled` 0: not advertised. Missing: Ephemeral-Timer sent from here, SecureJoin v3 codes without an INVITENUMBER, an Autocrypt Setup Message for a Delta Chat app, a group created elsewhere is joined only through the server's room invite. Tried against a scripted gateway pair only, on the OpenPGP stand-in until tacky-crypto's binding lands. | 🔵 MOSTLY |
| urn:tacky:mtproto-e2e:0 | **Telegram secret chats over a gateway, no XEP.** Telegram-style MTProto 2.0 end-to-end chats over a gateway (since 1.1.3, `urn:tacky:mtproto-e2e:0`, docs/protocol/mtproto-e2e-0.md): the key agreed and kept on the owning device only, the gateway relaying DH halves and ciphertext by iq (nothing archived or carbon-copied). The protocol in Tcl (`tacky::xmpp::mtproto`: TL layer 144, peers from layer 46, sequence numbers with resend, re-keying, TTL), the cryptography in tacky-mtproto (`tacky::mtproto`: DH checks, AES-IGE, the KDF). `mtproto start`, `accept`, `decline`, `end`, `forget`, `clear_history`, `set_ttl`, `state`, `fingerprint` (Telegram's picture, hex and emoji), `chats`, `pull`; events `<Request>`, `<State>`, `<Error>`, `<Typing>`, `<Nudge>`, `<Screenshot>`. A chat is a row of its own (`ChatEntry.kind` `mtproto`, jid `<peer>@D/e2e-<id>`); text, replies, files, stickers and GIFs through `message send`/`send_file`/`stickers send`, deletion both ways, reads and typing; edits, reactions, forwards and locations refused. Incoming files fetched only when opened. History on this device only: out of backups, the chat sync, the search index and notification text. Setting `mtproto_enabled` 0: not advertised. Not in the browser build. MTProto is a build option since 1.3.0 (`WITH_MTPROTO`). | 🔵 MOSTLY |
| urn:tacky:mtproto-direct:0 | **Telegram-style secret chats between two XMPP devices, EXPERIMENTAL, no XEP.** Since 1.2.0 (`urn:tacky:mtproto-direct:0`, docs/protocol/mtproto-direct-0.md): the same MTProto 2.0 engine and rows as the gateway's secret chats, run directly between two contacts' devices, for testing the engine end to end and as an alternative to OTR. `mtproto start` on an ordinary contact (a full JID, or a bare JID with one capable device; `mtproto devices` lists them), the request accepted or declined by the user; every stanza an iq between the two full JIDs (never archived, carbon-copied, stored offline or pushed); the DH group fixed (Telegram's prime, g 3), re-keying (PFS) after 100 messages or a week and Resend as Telegram does; messages wait on the sender while the peer's device is offline. Verification by Telegram's key picture, hex and emoji (`mtproto fingerprint`), recorded with `mtproto verify` (both modes). A row of its own (`ChatEntry.kind` `mtproto`, `mtproto_direct`, jid `<contact>/mtproto-<n>`), out of backups, sync, search and notification text. Files, stickers and GIFs as in the gateway mode, AES-256-IGE ciphertext on the sender's own XEP-0363 service, its url, size and key fingerprint beside the seal, fetched only when opened and checked against the sealed key. Checked on ejabberd and Prosody (tests/integration/test_mtproto_direct.tcl). Missing: offline delivery (both devices must be online, as with OTR). MTProto is a build option since 1.3.0 (`WITH_MTPROTO`). | 🔵 MOSTLY |
| urn:tacky:signal-e2e:0 | **Signal chats through a gateway, end to end on the device, no XEP.** Since 1.2.0 (docs/protocol/signal-e2e-0.md; the user, 2026-11-02: "Add Signal E2E", then "keep signal e2e but make it wip and add only stubs"): as Matrix's and Telegram's layers, the gateway a key-less courier holding a linked device's Signal service credentials, the device the account's identity keys, pre-keys and sessions. Done: the design (linking, uploads, bundles, sends, envelopes, sealed sender, safety numbers) and the API stubs, the module `signal` (status, link, unlink, devices, fingerprint, verify; <State>, <IdentityChanged>), whose methods answer "not implemented" and which advertises nothing (tests/client/test_signal.tcl). Missing: the session layer (X3DH and the Double Ratchet over tacky::omemo's ratchet, the Content protobuf, padding, safety numbers, the XML), then PQXDH and SPQR, sealed sender's seal, the provisioning envelope, a ratchet store that takes the account's identity, the module (storage, rows, retries), groups, attachments, profiles, and a gateway. | 🟡 WIP |
| urn:tacky:silent:0 | **Silent messages, no XEP.** `<silent xmlns='urn:tacky:silent:0'/>` beside the payload, outside any encryption (since 1.1.4, docs/protocol/silent-0.md): `message send`, `send_file`, `send_album`, `send_location` and `stickers send` take `-silent`; the row keeps it (`Message.silent`) and a retry sends it again; a received marker, or XEP-0334's proposed `<no-notify/>`, makes the row silent and its `notify <Notify>` (and `<Sealed>`) say `silent`, for the host to post it with no sound or banner. A mention stays a mention, a muted chat stays muted. Telegram secret chats map it to their own flag both ways, OTR secret chats carry it beside the body. | 🔵 MOSTLY |
| urn:tacky:animation:0 | **Animations, no XEP.** `<animation xmlns='urn:tacky:animation:0'/>` in a share's XEP-0446 `<file/>` (since 1.1.15, docs/protocol/animation-0.md): a video or GIF share carrying it is read as an attachment of kind `animation` (as a Telegram secret chat's GIF since 1.1.3), which the hosts draw playing, muted and looping; it wins over an `inline` disposition, and on any other media type it is ignored. Written by tackygram for Telegram's GIFs (silent MP4s); libtacky writes none. | 🔵 MOSTLY |
| urn:tacky:schedule:0 | **Scheduled messages, no XEP.** A message sent later by a scheduler (since 1.1.4, docs/protocol/schedule-0.md): the chat's domain when it is a gateway the account is registered with (roster to/both, disco identity gateway) that advertises the feature, else the account's server; no other domain is ever asked, and a listed OMEMO payload is read with no side effect. `message send`, `send_file`, `send_album` and `stickers send` take `-at`: built and encrypted as a send, files uploaded first, then submitted instead of written; `schedule supported`, `list`, `edit`, `cancel`, `send_now`, `<Changed>`. Every device lists on `<Ready>` and on the scheduler's `<changed/>` headlines; the released copy (a carbon, the archive) is matched by origin-id before decryption and the held row, plaintext and all, moves into the history. Rooms only while MUC/Sub subscribed. | 🔵 MOSTLY |
| urn:tacky:matrix-e2e:0 | **Matrix end-to-end encryption through a gateway, no XEP.** Olm and Megolm for chats with Matrix users and rooms through a gateway that speaks it (since 1.2.0, `urn:tacky:matrix-e2e:0`, docs/protocol/matrix-e2e-0.md), with the installation setting `matrix_e2e_enabled` (unset is on since 1.3.0, off in 1.2; an account whose server has no Matrix gateway registers and advertises nothing until one is found among its server's items or, only when the server lists none, its roster transports; the gateway registered with is pinned to the account): one Matrix device per installation registered with the gateway at the first connect (device keys, one-time keys topped up to 50 and a fallback key), every private key on the device, the gateway storing public keys and relaying ciphertext and to-device envelopes. The protocol in Tcl (`tacky::xmpp::matrix`: typed JSON and canonical JSON, signing, the Olm and Megolm payload checks), the crypto in tacky-olm (`tacky::olm`, vodozemac 0.11). A Matrix chat is an ordinary chat (archived, carbon-copied, synced, searched): `message send`, `edit` and `retract` go through Megolm in an encrypted room (a new DM is created encrypted, `matrix_encrypt_dms`), replies by `m.in_reply_to`, edits as `m.replace`, a redaction retracts with the history kept, sessions rotated by the room's period and on a member leaving, keys shared with every device of the room's members (unverified ones too, as Element does), a message whose key has not come is a placeholder (`unreadable` `matrix_key`) decrypted in place when it comes, keys asked of our own verified devices (`request_keys`) and answered for them. `matrix state`, `set_encrypted`, `members`, `devices`, `trust`, `pull`; events `<State>`, `<Members>`, `<KeyChanged>`, `<DecryptFailed>`, `<NewDevice>`; `ChatEntry.matrix`; settings `matrix_e2e_enabled`, `matrix_encrypt_dms`. Inert without `tacky::olm` (a build without Olm; the browser build has it since 1.3.0). Reactions (since 1.2.0) are one `m.reaction` (`m.annotation`) per emoji inside Megolm both ways, taken back by redacting that event, and stored as XEP-0444 sets; since 1.3.0 taken back from any of our devices (the gateway's `<sent/>` reaches every device of the account, else `<event-id/>` is asked), and one to our own message is matched on a device that only saw its carbon. Locations (since 1.3.0) are `m.location` (geo_uri and MSC3488's location) both ways, a XEP-0080 location row here. Stickers (since 1.3.0) are `m.sticker` both ways, the picture an EncryptedFile as a file's, a XEP-0449 sticker row here with no pack on receipt. Forwards into an encrypted room (since 1.3.0) are what was said as it is, as Element forwards (an m.text, a file a media event of its own uploaded anew), the forward header on our row only. Missing: a forward out of an encrypted Matrix chat into another chat (refused `{MATRIX REFUSED forward}`); a take-back on one of our devices is not seen by the others unless the gateway hands them our redaction; a run against anotherim-server's mod_matrix_gw fork with a real homeserver and Element (the user's); key backup is its own row (below, work in progress). Tried against a fake gateway only (unit suites and test_matrix_gateway.tcl on ejabberd 26.09 and Prosody 13). Olm is a build option since 1.3.0 (`WITH_OLM`). | 🔵 MOSTLY |
| urn:tacky:matrix-rtc:0 | **MatrixRTC calls through a gateway, no XEP.** Since 1.3.0 (work in progress), `urn:tacky:matrix-rtc:0` (docs/protocol/matrix-rtc-0.md): a call in a Matrix chat (a DM or a room) is Element Call's and Element X's MatrixRTC, held as a group call to the host (`groupcall` verbs on the chat's JID, events with `kind` `matrixrtc` and the call's `focus`). `tacky/xmpp/modules/matrixrtc.tcl` reads both membership generations (state `call.member`, sticky `rtc.member` with its slot), checks each event's owner, picks the focus (the oldest member's, else the gateway's `<transports/>`, https and public unless `matrix_rtc_private_focus`), writes our membership with a delayed leave restarted every 5 s (the gateway's dead man's switch), gets the LiveKit token (OpenID and lk-jwt-service's `/sfu/get`, or the gateway's MSC4195 `<livekit-token/>`), rings with an MSC4075 notification and rings on one (the chat's call-invite row), and sends and takes the frame keys over Olm only (`io.element.call.encryption_keys`, never stored). The LiveKit signalling, the frame cryptor and the key policy are the native `tacky::matrixrtc`, the SFU's socket `tacky::core::net::ws`, the frames tacky-media's transform hook (ABI 1.6) on the webrtc backend or, on the host app and the page (`-media-frame-e2ee`), their own LiveKit-format cryptor fed our keys (`tacky::media::e2ee`). The cryptor was run end to end through the webrtc backend's hook (tests/client/test_matrixrtc_frames.tcl); the module only against stand-ins of the native parts and a fake gateway (tests/client/test_matrixrtc.tcl), never against a gateway, a LiveKit SFU or Element. A decline is MSC4310's both ways (ours sent, the callee's ending our DM call or marking a room's member). A legacy and a MatrixRTC call crossing in one DM: the first rings, the second is turned away (busy, or declined) with a `<Warning>` `call-crossed`, and our unanswered legacy call gives way to the peer's MatrixRTC call. Screen sharing is LiveKit's second video track (TrackSource SCREEN_SHARE, `groupcall set_screen_share`, `<ScreenShare>`, a participant's `screen` stream), the pixels the page's (`calls <MediaAddScreen>`) or, on webrtc, the screen device on the publisher's one video sender in a call joined without the camera; run only against the stand-ins. Missing: screen sharing beside the camera on the native backends (tacky-media has one video sender per pc) and from the host app (its pcs do not renegotiate), the datachannel backend's frame hook, the apps' and the page's cryptor (their briefs), a run against a gateway, a LiveKit SFU and Element. MatrixRTC is a build option (`WITH_MATRIXRTC`, on with Olm); a build without it refuses the Matrix chat's `groupcall` verbs with `{TACKY NOT_BUILT matrixrtc}` and advertises no `urn:tacky:matrix-rtc:0`. | 🟡 WIP |
| urn:tacky:matrix-e2e:0 verification | **Matrix device verification and cross-signing, no XEP.** Since 1.2.0, with `matrix_e2e_enabled` (on by default since 1.3.0): our devices cross-signed under one master key (master, self-signing and user-signing keys from three Ed25519 seeds) whose seeds reach the account's other devices sealed (`urn:tacky:matrix-secrets:0`) with the users we verified (`urn:tacky:matrix-verified:0`, `-signer verified`), so a device linked by the OMEMO device link trusts what the others trust; SAS emoji and decimal verification (`m.sas.v1`, both roles, in a room or by to-device, the libolm vectors checked) with `verify_user`, `sas_accept`, `sas_match`, `sas_mismatch`, `sas_cancel` and `<Sas>`; `own_keys`, `reset_cross_signing`, `<OwnKeysReady>`; a verified user's devices signed by their self-signing key are trusted; a device whose Ed25519 key changed under its id is blocked (`<KeyChanged>`). Missing: QR verification, verification of our own new device by SAS (it is the sealed seeds instead). Tried against a fake peer only. | 🔵 MOSTLY |
| urn:tacky:matrix-e2e:0 files | **Files in encrypted Matrix chats, no XEP.** Since 1.2.0, with `matrix_e2e_enabled` (on by default since 1.3.0): `message send_file` and `send_album` in an encrypted Matrix chat send Matrix's EncryptedFile (AES-256-CTR on the device through `tacky::crypto::aes_ctr`, the ciphertext uploaded to the account's own XEP-0363 service, an mxc minted for it by the gateway with `<media-id/>`) as `m.image`, `m.file`, `m.audio` or `m.video` inside Megolm, with the host's thumbnail as `thumbnail_file`; an album is each file its own event, a caption Matrix's own since 1.3.0 (MSC2530: the file event's `body` beside its `filename`, an album's on its last file) and read so (a `body` beside a `filename` that differs is the row's caption); a received media event is an XEP-0447 share whose url is the mxc with its key, iv and hash in the fragment (redacted from logs), fetched through the gateway's re-hosted copy (`<media-fetch/>`, so the autofetch gates of the account's own upload service apply), the SHA-256 checked before decrypting, and kept at rest as the attachment mode says (sealed under a key row by default, plaintext with `keep_attachments_decrypted`, switched both ways by the sweep); media in the clear in a plain room is the gateway's own mapping. Missing: `set_caption` on a Matrix file is refused, and a caption's mentions are not sent. Tried against a fake gateway only, on both rigs. | 🔵 MOSTLY |
| urn:tacky:matrix-e2e:0#calls | **1:1 calls with a Matrix user, no XEP.** Since 1.2.0, with `matrix_e2e_enabled` (on by default since 1.3.0) (`tacky/xmpp/modules/matrixcall.tcl`): the call module's call (the same `calls` methods, states and events) with the Matrix VoIP events (`m.call.invite`, `candidates`, `answer`, `select_answer`, `negotiate`, `reject`, `hangup`, `sdp_stream_metadata_changed`, version 1) as its signalling in place of XEP-0353 and the Jingle iqs, inside Megolm or plain as the DM is, through a gateway advertising `urn:tacky:matrix-e2e:0#calls` (ChatEntry `callable`); the media WebRTC between the two clients over each side's relays; glare settled by the lesser call id, answered elsewhere ends the ring, hold and mute by stream metadata, ICE restarts by negotiate. Missing: a call with real media (the suites and the rig use the mock media backend), renegotiation beyond an ICE restart, DTMF, transfer, screen-sharing streams; calls in rooms are MatrixRTC's (below). | 🟡 WIP |
| Matrix key backup | **Server-side key backup (`m.megolm_backup.v1.curve25519-aes-sha2`).** Since 1.3.0 (work in progress; `tacky/xmpp/modules/matrixbackup.tcl`, docs/protocol/matrix-e2e-0.md "Key backup"): through the gateway's `<backup/>` iqs, which proxy the homeserver's `/room_keys`, every inbound Megolm session the device holds is exported at its first index, encrypted to the backup's Curve25519 key (`tacky::olm backup`, vodozemac's PkEncryption, held against libolm's vectors) and put up in batches of at most 40000 bytes, then each new one; a device holding the key restores the sessions of the rooms it knows once per version and asks the backup for each placeholder's session, each checked against its session id and taken as a forwarded room key bound to no device: its rows read sender_fp `backup` and `untrusted_sender` (the data is not authenticated), it never replaces a session that came over Olm or from a verified device, and any such key replaces it later. On by default with Matrix E2EE: the first cross-signed device that finds none makes it (auth_data signed by the master key) and seals its key into the matrix-secrets item for the account's verified devices, a new device that receives it restores by itself; the spec's recovery key on request (`backup_recovery_key`) and typed (`backup_restore -recovery_key`); `backup_disable` deletes the version and seals "off". `matrix backup_status`, `backup_enable`, `backup_disable`, `<BackupChanged>`. A gateway without it answers feature-not-implemented: no backup. Missing: tried against a fake gateway only (tests/client/test_matrix_backup.tcl, integration/test_matrix_key_backup.tcl on both rigs), never against anotherim-server's gateway (its half is not written) or a homeserver with Element; authenticated backups (MSC4048) and a passphrase-derived key are not followed; a room the device has never heard of is restored only when a placeholder of it asks; the backup's trust is the held key alone (its auth_data signatures are not checked on read); a row opened from the backup names no sending device (sender_fp `backup`) and stays so after the sender's own key comes. | 🟡 WIP |
| MatrixRTC | **Element Call / MatrixRTC (MSC4143, group calls over LiveKit).** Not in 1.2 (the user, 2026-11-02: "everything we will need for Matrix except MatrixRTC"); since 1.3.0 through a gateway, the row `urn:tacky:matrix-rtc:0` above, a build option (`WITH_MATRIXRTC`, needs `WITH_OLM`). | 🟡 WIP |
| urn:tacky:pins:0 | **Pinned messages, no XEP.** `chats pin_message`, `unpin_message`, `pinned_messages` and `<PinnedMessages>`: a chat's pins kept in the account's private PEP node urn:tacky:pins:0 (with +notify, so every device sees a pin at once), one item for every chat naming the pinned messages by their ids, sealed under `urn:tacky:sealed:1` (in clear from a device without an OMEMO identity), a sealed list applied only when newer than the one here and one in clear only while none was (since 1.1.0-beta1, as the mute list); implemented by the web client's backend line (bac2add). Missing: not verified against a second device by hand. Specification: `docs/protocol/pins-0.md`. | 🔵 MOSTLY |
| urn:tacky:pin:0 | **Shared pins (pin for everyone), no XEP.** `chats pin_shared`, `unpin_shared`, `shared_pins` and `<SharedPins>` (since 1.2.3): a message to the chat carrying `<pin xmlns='urn:tacky:pin:0' id action='pin|unpin'/>` with a XEP-0428 fallback body, naming the message as replies and reactions do (the room's stanza-id, else the origin-id); inside the OMEMO 2 envelope, beside a 0.3 ciphertext; never a row. Accepted from our own devices, a 1:1 contact with a mutual subscription, a room's moderator, admin or owner live, and from history only an admin or owner now, by the occupant id the room vouches for (a room without XEP-0421 has live pins only); a room's message found by its stanza-id alone; at most 50 pins and 200 kept unpins per chat; the newest marker per message decides; anyone who may pin may unpin. Missing: not verified against another client or a second device by hand; no room-carried variant (a server module). Specification: `docs/protocol/pin-0.md`. | 🔵 MOSTLY |
| urn:tacky:storage:0 | **Personal file storage, no XEP.** A disco feature the server's storage component advertises beside XEP-0363, marking it the account's personal storage (quota-bound, never expiring) apart from the transient upload service on the same domain: `file services` names both, `-personal 1` uploads there (the chat with oneself does), and `file keep` copies a transient file into it with the service's XEP-0050 `keep` command. Client side only; the service is the server's. Specification: `docs/protocol/storage-0.md`. | 🔵 MOSTLY |
| urn:tacky:pie:0 | **Client data in a portable backup, no XEP.** What a XEP-0227 document cannot hold of a client -- per-row facets of the message store, read markers, notification settings, reactions, module state, sticker packs, installation settings -- in `urn:tacky:pie:0` where XEP-0227 allows extensions, so a reader that ignores it still gets a whole account; nothing of the device (OMEMO identity, sessions, tokens, push registrations) is exported. A file format, not on the wire; see the XEP-0227 row. Specification: `docs/protocol/pie-0.md`. | 🔵 MOSTLY |
| urn:tacky:p2p:0 | **Direct-file announcement marker, legacy.** `<p2p/>` beside a XEP-0447 share with no sources named the Jingle session a direct file came from; written until 1.0.8, only read since 1.1.0-beta1 (XEP-0358's `<jinglepub/>` replaced it, see that row), so an older build's announcement still lands on its session's row. Specification: `docs/protocol/p2p-0.md`. | 🔵 MOSTLY |
| urn:fluux:poll:0 | **ProcessOne polls (Fluux Messenger's proto-XEP), since 1.2.0 in place of urn:tacky:poll:0.** docs/protocol/poll-fluux-0.md: `polls send` (2-20 options, numbered or own emojis, description, allow_multiple, hide_results, deadline; the fallback body in Fluux's shape, XEP-0428, <store/>), `vote` (our XEP-0444 reaction set on the poll, other reactions kept), `close` (<poll-closed/> with the tally and voters, a row of its own), `results` (the <poll-results/> IQ to the creator's real JID) and <Updated>, content `poll`; the tally of §7 over the reactions (occupant id in a room, bare JID in a 1:1; on a single-answer poll a voter counts once, for its last option); a received <poll-closed/> checked by §5.6 (author by occupant id, else nick; title; emojis; the poll's encryption) before it closes the poll, shown on trust when the poll is not stored, which the room's archive is asked for by the {urn:xmpp:mam:2}ids field (§5.7), and checked when it comes; <poll-results/> answered to the room's occupants for our polls and asked of a late poll's creator; 1:1 chats as an extension. Feature advertised. Proven on the ejabberd 26.09 and Prosody 13 rigs (integration/test_polls.tcl: votes as reactions from two accounts, the close, a late joiner reading poll, votes and close from the archive, the results IQ to the creator) and in a 1:1 chat (test_album.tcl). Not tried against a running Fluux Messenger yet; anonymous polls and quizzes have no form in the protocol. | 🔵 MOSTLY |
| urn:tacky:contact:0 | **Contact cards, no XEP.** Since 1.1.5 (docs/protocol/contact-0.md): `message send_contact` (a JID and/or up to 8 phones, a name), its fallback body "👤 Name", the phones and the xmpp: URI; content `contact` {jid name tel}; nothing added without the user. Feature advertised. | 🔵 MOSTLY |
| urn:tacky:service:0 | **Service messages, no XEP.** Since 1.1.5, read (docs/protocol/service-0.md): a network's action (pin, ttl, screenshot, joined, theme, gift, photo-suggested, custom) from the chat's own JID only is a notice row (content `service` {kind actor attrs body}), never unread or notified; kind call is a call record. | 🔵 MOSTLY |
| urn:tacky:spans:0 | **Hidden links and spoilers, no XEP.** Since 1.1.5, read (docs/protocol/spans-0.md): `Message.spans` {kind link|spoiler begin end href}, the link's " (url)" fallback range stripped, schemes http(s), mailto, tel, geo, xmpp only. Not sent. | 🔵 MOSTLY |
| urn:tacky:live-location:0 | **Live locations, no XEP.** Since 1.1.5, read (docs/protocol/live-location-0.md): <live until heading stopped/> beside a XEP-0080 share; its sender's corrections move and stop it with no revision kept (content live_until, heading, live_stopped). Not sent. | 🔵 MOSTLY |
| urn:tacky:push-hint:0 | **Push hint, no XEP.** Since 1.1.5 (docs/protocol/push-hint-0.md): <no-push kind/> beside any encryption on an album's source messages and an encrypted caption that names nobody and answers nothing (before 1.2.0 also on urn:tacky:poll:0 votes and closes), for anotherim-server's mod_apush. | 🔵 MOSTLY |
| urn:tacky:client-access:0 | **A client's sessions, push and address, no XEP.** Since 1.1.8, read (docs/protocol/client-access-0.md): anotherim-server's mod_client_access adds `<session resource ip state since conn/>`, `<push service/>` and `<last-address ip/>` to each XEP-0494 `<client/>`; `clients list` rows carry them as `sessions`, `push` and `last_ip`, so a host can show addresses and hibernated sessions and mark this device by its bound resource. Not tried against the server by hand yet. | 🔵 MOSTLY |
| urn:xmpp:mucsub:0 | **ejabberd MUC/Sub** (no XEP). A room's traffic without being in it: subscribe, unsubscribe, subscriptions, subscribers, subscribe_user/unsubscribe_user, supported and subscribed; the room's messages, subject, presence, config and affiliation events unwrapped and handed to the message and MUC modules, so a subscribed room's messages, reactions, corrections and retractions land in the room chat as a joined room's do, a send to it goes out unjoined, the user-archive catch-up files the room's copy once under the room's stanza-id, the chat list shows the room from the subscription on, a kick or ban or the room's destruction ends the subscription at the room too, and the stored list is reconciled with the server's on connect. Missing: not verified against other MUC/Sub clients; Prosody has no MUC/Sub. | 🔵 MOSTLY |

# Building and testing

## Building

Everything builds in libtacky's container image. The machine needs git and
podman or docker.

    git clone --recurse-submodules ssh://git@dev.another.im:3022/another-im/libtacky.git
    cd libtacky
    make                    # dist/libtacky.a and dist/tackyd-json
    make test               # every suite that needs no server
    make all test REQUIRE=1 # the release gate

`make help` lists every goal. `docker/run.sh bash` opens a shell in the
toolchain.

Rust: the image pins Rust 1.99.1 (rustup, `docker/linux.Dockerfile` and
`docker/windows.Dockerfile`) for everything, the wasm build included, which
links against emsdk's emscripten 6.0.13 (pinned by tag and commit in
`docker/linux.Dockerfile`). The crates are edition 2024 and claim
`rust-version = "1.91"`, which the libraries and their tests build on
(the same floor anotherim-js declares).
Debian's own emscripten (3.1.69) links only a Rust up to 1.85.1 for the
wasm build, so a host that builds the wasm floor wants emsdk.

What `make` builds:

- the Rust crates, the Tcl extensions and one media backend
- `dist/libtacky.a`, the archive a host links
- `dist/tackyd-json`, the JSON daemon

The media backend is chosen with `MEDIA_BACKEND`:

| value | what |
|---|---|
| `webrtc` (default) | `dist/libtackymedia_webrtc.so`, over a prebuilt libwebrtc |
| `datachannel` | libtackymedia, over libdatachannel |
| `none` | no media |

Each end-to-end encryption protocol can be left out (since 1.3.0); all
are on by default:

| variable | protocol |
|---|---|
| `WITH_OMEMO=0` | OMEMO |
| `WITH_OLM=0` | Matrix encryption (Olm, Megolm) |
| `WITH_OTR=0` | OTR secret chats |
| `WITH_MTPROTO=0` | Telegram-style secret chats (MTProto) |
| `WITH_MATRIXRTC=0` | MatrixRTC calls (needs Olm; not built yet) |

A protocol left out is not in the library at all: its methods answer an
error, nothing of it goes on the wire, and what arrives of it reads as it
would in a client without it. `make config` prints what a build carries;
`make all` prints the same first. The library says it too: `library
version` on the wire, `tacky_protocols()` in `tacky.h`.

Other platforms:

| goal | output |
|---|---|
| `make docker-windows` | `dist/libtacky-win.a`, `dist/libtackymedia_webrtc-win.dll` |
| `make wasm` | `dist/wasm/` |
| `make -f platforms/android.mk libtacky-android` | the Android arm64 archive |
| `make -f platforms/ios.mk libtacky-ios` | `dist/ios/AnotherTacky.xcframework` (needs a Mac) |
| `make webrtc-android` | the webrtc backend for Android |
| `make webrtc-macos` | the webrtc backend for macOS (needs a Mac) |
| `make release` | the release archives and `SHA256SUMS` |

An Apple host (macOS or iOS) links the archive with zlib and the
CoreFoundation and SystemConfiguration frameworks (since 1.2.11: the SRV
lookup reads the resolver configuration from SystemConfiguration). The iOS
package's `Package.swift` names them; a macOS host adds
`-lz -framework CoreFoundation -framework SystemConfiguration` itself.

## Testing

    make test                                  # everything that needs no server
    tclsh9.0 tests/run.tcl                     # the Tcl suites
    tclsh9.0 tests/run.tcl -v test_roster      # one suite, verbose
    make test-tacky-prosody                    # against a real Prosody
    make test-tacky-ejabberd                   # against a real ejabberd
    make test-tacky-mongooseim                 # against a real MongooseIM
    make test-tacky-openfire                   # against a real Openfire

The Tcl suites need no server; in-process peers stand in for it.

Coverage:

    make coverage-all      # writes _build/cov/REPORT.md
    make stats             # updates the README's tables

# Debugging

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

# Hacking

## Layout

| directory | what |
|---|---|
| `tacky-*/` | the libraries: Rust crates, the OMEMO ratchet, media |
| `ext/` | their Tcl bindings |
| `tacky/` | the Tcl packages; `tacky/xmpp/modules/` is most of the client, `tacky/xmpp/session/` the XMPP session |
| `embed/` | the C API a host links |
| `schema/` | the wire contract |
| `docs/` | this handbook's prose |

## Adding a method

1. Add it to `schema/tacky.schema.json`, with types and a doc string.
2. Run `make gen-api`.
3. Implement it in the module.
4. Run `make check-api`.

Naming: methods `snake_case`, events `<PascalCase>`, types `PascalCase`.

A host can generate typed bindings from the schema:

    python3 tools/api/api.py gen --ts api.ts --swift TackyWire.swift

## Adding a XEP

- a module `tacky/xmpp/modules/<name>.tcl`
- its methods and events in the schema
- a suite `tests/client/test_<name>.tcl`: the normal case, a spoofed sender,
  the errors

## Generated files

Never edit these by hand; `make docs` rewrites them all.

- `tacky/core/methods.tcl`
- `tacky-core/include/tacky_ffi.h`
- the README's tables
- `schema/tacky.doap`
- the handbook, `HANDBOOK.md` (`make handbook`), committed so the README
  can link it. Its Tcl reference part comes from the file headers of the
  `tacky::*` packages: a public command goes in its file's header, or
  `make check-api` fails

## The crate repositories

`tacky-core`, `tacky-crypto`, `tacky-keyring`, `tacky-omemo`, `tacky-otr`,
`tacky-mtproto` and `tacky-media` are also published as repositories of their own. They are
mirrors made from this one, not places to commit: change a crate here, and
the next publish carries the change over.

    make subtree-dry-run    # split each crate, print what would be pushed
    make subtree-push       # split and push each one as its repository's main

Both run on the host, from a clean tree (`tools/subtree.sh`).
