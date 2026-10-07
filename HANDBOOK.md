# The libtacky handbook

Generated from `schema/tacky.schema.json` and `docs/` by `make gen-api`. Do not edit.

libtacky is a headless XMPP client: a host drives it with requests and gets back replies and events. Schema version 1: 58 modules, 478 methods, 153 events, 132 types.

## Contents

- [Using the backend](#using-the-backend)
  - [Ways to run it](#ways-to-run-it)
  - [Storage layout](#storage-layout)
  - [Requests, replies, events](#requests-replies-events)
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
  - [adhoc](#adhoc)
  - [author](#author)
  - [bookmarks](#bookmarks)
  - [captcha](#captcha)
  - [chatsync](#chatsync)
  - [clients](#clients)
  - [color](#color)
  - [debugtap](#debugtap)
  - [disco](#disco)
  - [ephemeral](#ephemeral)
  - [extdisco](#extdisco)
  - [gateway](#gateway)
  - [ibb](#ibb)
  - [iq](#iq)
  - [jinglefile](#jinglefile)
  - [microblog](#microblog)
  - [otr](#otr)
  - [payment](#payment)
  - [polls](#polls)
  - [search](#search)
  - [sm](#sm)
  - [spaces](#spaces)
  - [stickers](#stickers)
  - [stories](#stories)
  - [tagsync](#tagsync)
  - [webxdc](#webxdc)
- [Guides](#guides)
  - [Accounts and sign-in](#accounts-and-sign-in)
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

    package require tackydriver
    tacky_init {*}$backendArgs
    tacky listen  ?-tag T? module <Event> ?-field value ...? command
    tacky observe ?-tag T? module <Event> ?-field value ...? command
    tacky unlisten T
    tacky module method ?-arg value ...? ?-command cb? ?-onerror ecb?

`observe` is `listen` plus the current value at once. This is for tests and
development; it skips the schema's checks.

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

# Reference

How to read the signatures:

- `account list` is a method; `account <Added>` is an event.
- `-> type` marks a request and its reply. A notify has no arrow and never replies.
- `arg?` is optional.
- `[T]` is a list, `{string: T}` a map, `A|B` either.
- `jid` is a bare JID unless the doc says full. `base64` is bytes.
- A named type is spelled out under the first module that uses it.

## storage

The encrypted store: lock screen, unlock, encryption on and off, PIN and device keys, backups.

    storage cancel_pending {}                                   -> string
    storage clear_device_key {}                                 -> string
    storage clear_pin {}                                        -> string
    storage decrypt {}                                          -> string
    storage destroy {}                                          -> string
    storage encrypt {deviceKey?: base64, passphrase?: string, pin?: string} -> string
    storage export {path: string, format?: BackupFormat, passphrase?: string, passwords?: bool} -> BackupSummary
    storage import {passphrase: string, path: string, pin?: string} -> BackupSummary
    storage info {}                                             -> StorageInfoReply
    storage inspect_backup {path: string}                       -> BackupInfo
    storage lock {}                                             -> string
    storage request_decrypt {}                                  -> string
    storage request_encrypt {}                                  -> string
    storage set_autolock {seconds: int}                         -> string
    storage set_device_key {key: base64}                        -> string
    storage set_pin {pin: string, deviceKey?: base64}           -> string
    storage status {}                                           -> StorageStatus
    storage touch {}                                            -> string
    storage unlock {deviceKey?: base64, key?: base64, passphrase?: string, pin?: string} -> string

    BackupFormat = "sealed" | "plain"
    BackupSummary = {accounts: [string], bytes: int, entries?: [BackupEntry], ...}
    BackupEntry = {size?: int, ...}
    StorageInfoReply = {autolock?: int, hardware?: [string], slots?: [string], ...}
    BackupInfo = {created: int, entries: int, version: int, encrypted?: bool, format?: string, ...}
    StorageStatus = "locked" | "plaintext" | "unlocked" | "pending-encrypt" | "pending-decrypt"

- `cancel_pending`: Drop a pending migration and boot as the store is.
- `clear_device_key`: Remove the device key slot.
- `clear_pin`: Remove the PIN slot.
- `decrypt`: Answer a pending decrypt: write the store back out as plaintext.
- `destroy`: Destroy the whole store and every key that opened it. Tcl: the `destroy_store` method (snit keeps `destroy` for itself).
- `encrypt`: Turn encryption on with a passphrase or a PIN as the first slot.
- `export`: Write the install to a XEP-0227 backup file.
- `import`: Restore a backup onto a fresh install.
- `info`: What the lock screen needs before unlock: slots, autolock, hardware. Tcl: the `lock_info` method (snit keeps `info` for itself).
- `inspect_backup`: What a backup file says about itself, before its passphrase.
- `lock`: Lock the store: disconnect everything and drop the key.
- `request_decrypt`: Ask for decryption at the next start.
- `request_encrypt`: Ask for encryption at the next start.
- `set_autolock`: Set the inactivity lock delay in seconds; 0 is never.
- `set_device_key`: Add or replace the device key slot.
- `set_pin`: Add or replace the PIN slot.
- `status`: The store's state word: locked, plaintext, unlocked, pending-encrypt or pending-decrypt. A bare string, not an object: there is no tackywire schema entry, so it crosses as a JSON string.
- `touch`: User activity that caused no request: restart the inactivity timer.
- `unlock`: Unlock with one of a passphrase, a PIN or a device key.

Internal, the modules' own plumbing rather than an API: `destroy_store`, `lock_info`.

`BackupFormat`: Which file `storage export` writes.

`BackupSummary`: A backup written or restored. `accounts`: The account JIDs it carries. `bytes`: The size of the file.

`BackupEntry`: One store inside a backup.

`StorageInfoReply`: A reply or event object; fields not listed arrive as strings.

`BackupInfo`: What a backup file says about itself.

`StorageStatus`: The store's state word, a bare string (`storage status`).

Events:

    storage <Destroyed> {}
    storage <Exported> {accounts?: [string], bytes?: int, entries?: int, format?: string,
                        path?: string}
    storage <Imported> {accounts?: [string]}
    storage <Locked> {reason?: string}
    storage <MigrateProgress> {done?: int, total?: int}         reserved, not emitted yet
    storage <Unlocked> {}

- `<Destroyed>`: The store was destroyed.
- `<Exported>`: A backup was written.
- `<Imported>`: A backup was restored.
- `<Locked>`: The store locked.
- `<MigrateProgress>`: Progress of a store migration. Both clients listen for it (StorageController.cpp, state/storage.ts) and the web mock sends it; no Tacky module emits it today.
- `<Unlocked>`: The store unlocked.

## account

The account list: add, change, enable and remove accounts, and link a second device (account.tcl).

    account add {acc: jid, domain?: string, fast_token?: string, host?: string,
                 oauth_client_id?: string, oauth_client_secret?: string,
                 oauth_refresh_token?: string, oauth_token?: string, oauth_token_endpoint?: string,
                 password?: string, port?: int|string, tls?: string, token?: string,
                 token-mechanism?: string, user-agent-id?: string, username?: string,
                 websocket-url?: string, websocket_url?: string}
    account add_from_uri {uri: string}                          -> string
    account certificates {acc: jid}                             -> [CertificateTrust]
    account change_password {acc: jid, password: string, old_password?: string} -> string
    account disable {acc: jid}
    account enable {acc: jid}
    account exists {acc: jid}                                   -> bool
    account get {acc: jid, field?: string}                      -> AccountInfo
    account ignore_certificate_errors {acc: jid, host: string}  -> timestamp_s
    account invalidate_fast_token {acc: jid}                    -> bool
    account link_device {acc: jid, device?: int, device-name?: string, timeout?: int} -> DeviceLink
    account list {enabled?: int}                                -> [string]
    account oauth_begin {acc: jid, client_name?: string, client_uri?: string, redirect_uri?: string} -> OAuthBegin
    account oauth_finish {acc: jid, code: string, state: string} -> string
    account outage_status {acc: jid}                            -> OutageStatus
    account parse_uri {uri: string}                             -> XmppLink
    account remove {acc: jid}
    account server_info {acc: jid}                              -> ServerInfo
    account set {acc: jid, domain?: string, host?: string, password?: string, port?: int|string,
                 tls?: string, username?: string, websocket_url?: string}
    account trust_certificate {acc: jid, host: string, sha256: string} -> CertificatePin
    account unregister {acc: jid}                               -> string
    account untrust_certificate {acc: jid, host: string}        -> string
    account user_agent_id {acc: jid}                            -> string
    account xml_console {acc: jid, enabled: bool}               -> XmlConsoleState

    CertificateTrust = {expired: bool, host: string, ignore_until: timestamp_s,
                        ignored_at: timestamp_s, sha256: string, trusted_at: timestamp_s}
    AccountInfo = {enabled: bool, acc?: string, fast_token_count?: int, host?: string, jid?: jid,
                   oauth_client_id?: string, oauth_client_secret?: string,
                   oauth_refresh_token?: string, oauth_token?: string,
                   oauth_token_endpoint?: string, password?: string, port?: int, resource?: string,
                   tls?: string, websocket_url?: string, ...}
    DeviceLink = {jid: jid, mech: string, token: string, ua: string, uri: string, ws: string}
    OAuthBegin = {state: string, url: string}
    OutageStatus = {active: bool, addresses: [string], beginning: timestamp_s, error: string,
                    expected_end: timestamp_s, fetched_at: timestamp_s, message: string,
                    messages: {string: string}, planned: bool, url: string}
    XmppLink = {action: string, domain: string, ibr: bool, jid: string, name: string,
                preauth: string, username: string}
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
               ver: string}
    ServerPush = {supported: bool, targets: int}
    ServerSoftware = {name: string, os: string, version: string}
    XepSupport = {name: string, supported: bool, xep: string, detail?: string}
    CertificatePin = {host: string, sha256: string}
    XmlConsoleState = {backlog: [XmlConsoleLine], enabled: bool}
    XmlConsoleLine = {bytes: int, dir: string, ts: timestamp_ms, xml: string}

- `add`: Create the account, or update its fields when it exists; with -token, the linked-device form, and with -oauth_token the OAuth form (no password either way). A notify: a bad password comes back as `conn <AuthError>`, not as a reply.
- `add_from_uri`: Add the account a device-link `xmpp:...?login` URI names, and answer its bare JID. For an account already on this device it links the device again (what `conn <AuthError>` with `relink` 1 asks for): the link's token, mechanism and user-agent id replace the account's, the old token's expiry, count and any invalidation asked for it are forgotten, the link's websocket endpoint is taken only when the account holds no password and no OAuth token, and an enabled account reconnects. Given an XEP-0445 invitation (`xmpp:[user@]domain?register;preauth=TOKEN`, since 1.0.0-beta2) it makes no account: the token is held for the domain, presented by the next `register connect` to it (with the user name the link names filled into the form) until a registration there succeeds, and the answer is the JID the link names, or the domain. `account parse_uri` says which a link is.
- `certificates`: The certificates the user accepted for the account although they do not verify: one entry per host, its pin and/or its exception.
- `change_password`: Change the account's password at the server (XEP-0077). A server that answers with its password-change form (3.3) is sent it filled, once, with the username, the current password and the new one; a form asking for anything else is an error naming it.
- `disable`: Disconnect the account and keep it disabled.
- `enable`: Enable the account and connect it.
- `exists`: Whether an account with this JID is configured.
- `get`: The account's stored fields, or one of them with -field.
- `ignore_certificate_errors`: Accept any certificate on the host that fails verification for seven days, answering the end (seconds since the epoch); an enabled account reconnects. A pin held for the host stays, so a changed certificate is flagged again once the week is over. After the end the next connect fails and `<CertificateUntrusted>` comes again with exception_ended. The browser build cannot honour it.
- `invalidate_fast_token`: Have the next sign-in with the account's FAST token ask the server to invalidate it and issue a replacement (XEP-0484), for a token the user thinks leaked; an enabled account reconnects to do it at once. Answers whether there was a token. The replacement arrives as it does on any sign-in and is stored in place of the old token; a server that invalidates without issuing one leaves the account without a token, and a device with no password then has to be linked again.
- `link_device`: Ask the server for a token a second device can sign in with (XEP-0484), answered as {jid token ua mech ws uri}. Signs in with the password or the OAuth token the account holds.
- `list`: The bare JIDs of the configured accounts, or only the enabled ones. Send -enabled as the number 1, not JSON true: the filter compares an INTEGER column, and true reads as 0.
- `oauth_begin`: Start an OAuth sign-in (XEP-0493): learn the account's authorization server from its XMPP server (OAUTHBEARER discovery, RFC 8414 metadata), register this client there when needed (RFC 7591), and answer the authorization URL for the host to open in a browser, with a PKCE S256 challenge (RFC 7636) and a random state. The host brings the code and state the redirect carries to oauth_finish; one sign-in per account at a time, a new one replacing it. The account need not exist yet. Errors: the server offers no OAUTHBEARER, the metadata cannot be read or lacks an endpoint, client registration refused, timeout.
- `oauth_finish`: Finish the OAuth sign-in oauth_begin started: check the state, exchange the code (with the PKCE verifier) for the account's tokens, store them (creating the account, with no password, when there is none) and sign in when the account is new or enabled. Answers the bare JID. Errors: no sign-in under way, the state does not match, the token endpoint refused the code.
- `outage_status`: XEP-0455 Service Outage Status: the status addresses the account's server lists in its disco#info (a urn:xmpp:sos:0 form's external-status-addresses, recorded on every fresh session, replaced when they change and dropped when the form goes) and the last status fetched from one of them. A fetch is made when a connect fails with a transport error (never an auth refusal) and addresses are known: once per failure burst and at most once every 5 minutes, over the library's HTTPS as the account, https addresses only, each in turn until one answers. Before any fetch the status fields are false, 0 or empty.
- `parse_uri`: What an xmpp: link does, read without acting on it: a device sign-in link (`?login`), a registration link (`?register`, an XEP-0445 invitation when it carries `preauth`) or a XEP-0379 contact invitation (`?roster`, with `ibr=y` when its token also registers an account). Fails on another query type, a link naming no server or account, percent-encoding that does not decode, or a token that is empty, longer than 1024 characters or holds a space or control character.
- `remove`: Remove the account and its local data.
- `server_info`: What the account's server is and does, for a "server info" screen like Conversations': the connection as negotiated (transport, TLS, SASL, SM), the server's software (XEP-0092, asked with a 5 s bound and left out when it does not say), its disco#info with the XEP-0128 forms, a checklist of the XEPs a client cares about, each read from what the session already learned (stream features, the server's and the account's disco#info, the domain's services) and never guessed, HTTP upload, push, and the caps this client advertises. Answers within about 5 s whatever the server does; what is not known yet is false or empty.
- `set`: Change stored fields of an existing account without enabling or creating anything.
- `trust_certificate`: Pin the exact certificate a `<CertificateUntrusted>` named for its host, until removed; an exception held there ends, and an enabled account reconnects. Only that certificate is accepted on the host, whatever the verification said of it (issuer, expiry, name); the TLS handshake's signature is still checked. The browser build cannot honour it: the page's TLS is the browser's.
- `unregister`: Remove the account at the server (XEP-0077).
- `untrust_certificate`: Forget the pin and the exception for the host: its next certificate is judged as any other. No reconnect.
- `user_agent_id`: This device's XEP-0388 user-agent id for the account, made once and kept.
- `xml_console`: Turn the account's XML console on or off. While on, every top-level element written to or read from the account's stream (headers, SASL, stream management, every stanza) is an `account <XmlConsole>`, credentials redacted. Per account, in memory only, off at start and after a restart, never persisted and never written to the log. A host counts the traffic by summing the events' bytes. With the installation setting `xml_console_backlog` at N \> 0 the session also keeps the last N elements (and 2 MiB of their text at most) while the console is off, and turning it on answers them as `backlog`, so a console opened after something went wrong shows what led to it.

Internal, the modules' own plumbing rather than an API: `clear_fast_token`, `fast_token_used`, `live_client`, `reroll_resource`, `resource`, `store_fast_token`.

`CertificateTrust`: One host's entry in `account certificates` or `setting certificates`: the pin and/or the exception the user accepted. `expired`: The exception has ended. `ignore_until`: The end of the exception, 0 when there is none. `ignored_at`: When the exception was taken, 0 when there is none. `sha256`: The pinned leaf's SHA-256 (AB:CD:...), empty when none is pinned. `trusted_at`: When it was pinned, 0 when not.

`AccountInfo`: An account row. `fast_token_count`: How many times the account's XEP-0484 FAST token has been presented (its last `count`); null when no token is held or it was never presented. `host`: A TCP endpoint named by hand (schema v8), for a server whose XMPP host is not its domain: the host dialled in place of the domain ("" for none), its port (a number; null or absent for the default, 5222 or 5223 under direct TLS) and `tls`, `starttls` or `direct`, "" meaning STARTTLS. The URL above outranks them; with all of them unset the backend looks the domain up (SRV) and falls back to the domain. `oauth_client_id`: The OAuth client id the account's tokens were issued to (XEP-0493; RFC 7591 registration or the host's); "" for none. `oauth_client_secret`: The secret registration issued with oauth_client_id, sent with every token request (client_secret_post); "" for a public client. `oauth_refresh_token`: The OAuth refresh token that renews oauth_token when the server refuses it (RFC 6749 §6); "" for none. `oauth_token`: The OAuth 2.0 access token the account signs in with by OAUTHBEARER (XEP-0493), after a FAST token and before the password; "" for none. Forgotten when refused and not renewed. `oauth_token_endpoint`: The RFC 6749 token endpoint that renews the OAuth token; "" for none. `websocket_url`: The RFC 7395 WebSocket endpoint the backend dials instead of any TCP one; "" means none.

`DeviceLink`: What `account link_device` answers: the URI to show as a QR code and its parts.

`OAuthBegin`: What `account oauth_begin` answers: the authorization URL to open in a browser and the state its redirect must bring back.

`OutageStatus`: What `account outage_status` answers (XEP-0455). `active`: The last status describes an outage. `addresses`: The status addresses the server listed, in its order; empty when it lists none. `beginning`: When it began or begins, 0 when unknown. `error`: Why the last fetch of this session read nothing (refused, not https, an HTTP status, not a JSON object); empty when it succeeded or none was made. `expected_end`: When it is expected to end, 0 when unknown. `fetched_at`: When it was read, 0 before any. `message`: The text in the user's language, chosen as `<ServiceOutage>` chooses it. `messages`: Every text of the document by its key (`default` or a BCP 47 tag). `planned`: It was planned. `url`: Where the last status was read from, empty before any.

`XmppLink`: What `account parse_uri` answers: what an xmpp: link does, so the host knows which flow to start (since 1.0.0-beta2). `action`: `login`: a device sign-in link, for `account add_from_uri`; `register`: an in-band registration link (XEP-0445 when `preauth` is set, an invitation that opens a closed registration), for `register connect` at `domain` (or `account add_from_uri`, which holds the token for it); `roster`: a XEP-0379 contact invitation, for `roster accept_invite`. `domain`: The server the link is about: the account's, the one to register at, the inviter's. `ibr`: A `roster` invitation whose token also registers an account at the inviter's server (XEP-0445 3.2, `ibr=y`): someone without an account registers there with it first. `jid`: The account the link names (bare); "" for a registration link that names only its server. `name`: A `roster` invitation's display name for the inviter; "" otherwise. `preauth`: The invitation token (XEP-0379, XEP-0445); "" when the link carries none. A login link's token is not repeated here. `username`: The local part of `jid`: for a registration link, the account the invitation is for, filled into the form's username.

`ServerInfo`: What `account server_info` answers: the account's server as this session knows it. `connection`: The connection as negotiated; all empty while disconnected. `domain`: The account's domain. `features`: The server's disco#info features, sorted. `forms`: The XEP-0128 extended information of the server's disco#info, e.g. the XEP-0157 contact addresses (FORM_TYPE http://jabber.org/network/serverinfo). `http_upload`: XEP-0363 HTTP File Upload. `identities`: The server's disco#info identities, in its order. `our_caps`: What this client advertises (XEP-0115). `push`: XEP-0357 Push Notifications. `server_software`: The server's XEP-0092 answer; absent when it did not answer within 5 s, refused, or there is no connection. `xeps`: The checklist, in a fixed order.

`ServerConnection`: The account's current connection, as the session negotiated it (lib/taco/session over the stream core). A field nobody could know is "", 0 or false, never invented: a browser's WebSocket hides its TLS, so tls_version and cipher are "" there. `bind2`: XEP-0386 Bind 2 was used. `channel_binding`: The channel binding authentication used: `tls-exporter`, `tls-server-end-point`, `tls-unique`, or "" for none. `cipher`: The negotiated cipher suite as rustls names it, e.g. `TLS13_AES_256_GCM_SHA384`; "" when unknown. `connected_since`: When this stream became ready; 0 while disconnected. `csi`: The server offered XEP-0352 Client State Indication on this stream. `direct_tls`: TLS from the first byte (XEP-0368 direct TLS, or wss://) rather than STARTTLS. `endpoint_source`: How the endpoint was found: `srv` (looked up: the domain's RFC 6120 / XEP-0368 SRV records, or the domain on 5222 when it has none), `host-meta` (XEP-0156, the WebSocket the domain names), `manual` (named in the account), "" when unknown. `fast`: XEP-0484 FAST: the server offered it, or a token was used. `host`: The host dialled: the SRV target, the manual host, or the WebSocket URL's host. `port`: The port dialled; 0 when unknown. `sasl2`: XEP-0388 SASL2 was used. `sasl_mechanism`: The SASL mechanism that authenticated the stream, e.g. `SCRAM-SHA-256-PLUS` or a FAST `HT-SHA-256-EXPR`. `sm`: XEP-0198 on this stream: `resumed` (a held session was resumed), `enabled`, or `off`. `tls_version`: `TLSv1.3`, `TLSv1.2`, or "". `transport`: `tcp` (RFC 6120: STARTTLS or direct TLS) or `websocket` (RFC 7395); "" while disconnected.

`ServerForm`: One XEP-0128 extended-information form of a disco#info. `fields`: Every other field: its var, and its values in order. `form_type`: Its FORM_TYPE.

`ServerUpload`: The account's XEP-0363 upload service. `max_file_size`: Its limit in bytes; null when it states none. `service`: Its JID, "" when the domain lists none (or the walk has not finished).

`ServerIdentity`: A disco#info identity. `category`: The identity's category (server, client, pubsub, ...). `name`: Its name, "" when it has none. `type`: Its type (im, pc, pep, ...).

`OwnCaps`: The XEP-0115 entity capabilities this client advertises in its presence. `features`: Our disco#info features, sorted. `hash`: The hash function, `sha-1`. `identities`: Our disco#info identities. `node`: The caps node. `ver`: The verification string.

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
    register connect {host: string, port?: int, preauth?: string, token?: string, url?: string}
    register form {token?: string}                              -> DataForm
    register invite {acc: jid}                                  -> string
    register media {var: string, token?: string}                -> base64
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
- `connect`: Open a registration session with a server; events follow under -token.
- `form`: The server's registration form for a session.
- `invite`: Ask the account's server for an account invitation (XEP-0401, its urn:xmpp:invite#invite ad-hoc command) and answer the xmpp: URI it hands back (xmpp:server?register;preauth=...), with which someone registers an account on that server and is added to the inviter's roster. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: register invite (XEP-0401; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `media`: A media element of the registration form (a CAPTCHA image), by field.
- `submit`: Submit the registration form.

Internal, the modules' own plumbing rather than an API: `session`.

`DataForm`: A XEP-0004 data form as form.tcl encodes it. `instructions`: Every \<instructions\> of the form, one per line. `items`: The table's rows: each a list of {var, values}. `legacy`: Set on a form made from a service's legacy fields (XEP-0055 without data forms); passed back as it came, it is answered the same way. `reported`: A result table's columns (XEP-0004 §3.4), when the form has one. `type`: `form` (questions), `result` (an answer, read-only), `submit`, `cancel`; absent reads as `form`.

`FormField`: One field of a data form. `type`: XEP-0004 field type: `fixed`, `boolean`, `text-multi`, `list-single`, `list-multi`, `text-private`, `jid-single`, ... `value`: A single-valued field's answer; `fixed` puts its prose here. `var`: The field's name, which the answer is keyed by.

`DataFormFieldMedia`: A form field's XEP-0221 media: the XEP-0231 blob it names inline (its bytes arrive with the form: `adhoc` stage media, `register media`, a `captcha <Challenge>`'s media), and/or the https renderings the host may fetch (a XEP-0158 CAPTCHA offers either). `cid`: The first cid: rendering's content id, whose bytes came inline and matched it; absent when the form names none. `height`: The rendering's height in pixels (the \<media\> height), when the form gives one. `type`: The MIME type of the cid rendering, else of the first https one. `uri`: The first https: rendering the form offers, which Tacky never fetches by itself; the host may, with `http download`, under the account's HTTP rules. A plain http: one is never passed on. `uri_type`: That https: rendering's MIME type. `uris`: Every https: rendering as {type, uri}, in the element's order. `width`: The rendering's width in pixels (the \<media\> width), when the form gives one.

`DataFormFieldOptions`: A reply or event object; fields not listed arrive as strings.

`DataFormItems`: A reply or event object; fields not listed arrive as strings.

## conn

The connection: the host's lifecycle words (suspend, resume, network, activity) fanned out over the accounts, and one account's session state.

    conn network_changed {acc?: jid}
    conn pull {acc: jid, event: string}
    conn resume {acc?: jid}
    conn set_active {active: bool, acc?: jid}
    conn set_online {online: bool, acc?: jid}
    conn suspend {acc?: jid}

    ConnState = "disconnected" | "connecting" | "authenticating" | "binding" | "connected" | "waiting" | "suspended" | "offline"

- `network_changed`: The host's network changed: a waiting session dials now, a connected one is probed. Without -acc the taco fans it out over the enabled accounts and replies nothing (a count no -command hears); with -acc it reaches that account's session.
- `pull`: Re-emit the session's current state as the event named, for a host that attaches late.
- `resume`: Come back from `suspend`: resume the held session, or bind afresh. Fanned out without -acc, like network_changed.
- `set_active`: XEP-0352: whether the user is looking; remembered for accounts built later. The fan-out form (no -acc) is what every host sends; it is remembered for accounts built later.
- `set_online`: Whether the host has a network (LIVENESS.md §9); remembered for accounts built later. As set_active: fanned out without -acc and remembered.
- `suspend`: The host is about to freeze: drop every socket without a footer and wait to be resumed. Fanned out without -acc, like network_changed.

Internal, the modules' own plumbing rather than an API: `csi_supported`, `durable`, `features`, `inline`, `state`, `status`.

`ConnState`: A session's state, as `conn <State>` reports it (connection.tcl).

Events:

    conn <AuthError> {acc: jid, message?: string, relink?: bool}
    conn <ConnError> {acc: jid, message?: string}
    conn <Disconnected> {acc: jid, message?: string}
    conn <Features> {acc: jid, features?: string}
    conn <State> {acc: jid, state: ConnState, attempt?: int, retry_in?: int}

- `<AuthError>`: Sign-in was refused.
- `<ConnError>`: A connection failure the session retries by itself.
- `<Disconnected>`: The session ended for good.
- `<Features>`: The server's post-auth features, on every ready.
- `<State>`: The session's state changed; `waiting` carries retry_in and attempt.

## setting

Installation-wide settings, a key/value store the host reads and writes, and the installation's answers about certificates that do not verify for the requests of no account (CERTPIN). Keys are free-form. `xml_console_backlog` (a count; unset or 0 is none, at most 100000): each account's session keeps the last that many elements of its stream in memory, rendered and redacted as the XML console's and 2 MiB of text at most, whether the console is on or not, for `account xml_console` to answer as its `backlog`; applied to every account at once when set, never stored beyond the setting itself and never logged; 0 drops what was kept. Reserved at 0.9.9-alpha6 and read by nothing yet: `link_previews` (`never`, `sender` or `always`; unset is `never`) -- whether XEP-0511 link previews are attached to links we send (`sender`, `always`) and shown on rows received (`always`), Message.link_metadata.

    setting certificates {}                                     -> [CertificateTrust]
    setting get {key: string, acc?: jid}                        -> string
    setting ignore_certificate_errors {host: string}            -> timestamp_s
    setting list {}                                             -> [string]
    setting pull {key: string, event?: string}                  -> string
    setting set {key: string, value: string, acc?: jid}
    setting trust_certificate {host: string, sha256: string}    -> CertificatePin
    setting untrust_certificate {host: string}                  -> string

- `certificates`: The certificates the user accepted although they do not verify for the requests of no account (`http request`: the SSO broker; the directory lookup): one entry per host, its pin and/or its exception. The installation's list, kept beside tls_ca_file and not a setting (`setting list` does not show it). An account's connection and transfers use the account's list instead (`account certificates`).
- `get`: A setting's value, empty when unset.
- `ignore_certificate_errors`: Accept any certificate on the host that fails verification for seven days in the requests of no account, answering the end (seconds since the epoch). A pin held for the host stays. Nothing is retried: the host repeats the request it made.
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
    chatlist pin {acc: jid, jid: jid}                           -> string
    chatlist reopen {acc: jid, jid: jid}                        -> string
    chatlist unpin {acc: jid, jid: jid}                         -> string

    ChatEntry = {approved: bool, autojoin: bool, groupchat: bool, groups: [string], jid: jid,
                 last_activity: timestamp_us, unread: int, unread_mentions: int, acc?: string,
                 ask?: string, callable?: bool, closed?: bool, draft?: string, draft_ts?: string,
                 encrypted_possible?: bool, idle_since?: timestamp_us, invited?: bool,
                 kind?: string, last_message?: Message, muted_until?: string, name?: string,
                 notify?: string, otr_state?: OtrState, otr_trust?: OtrTrust, pinned?: int,
                 presence?: string, room_reason?: string, room_state?: string, source?: string,
                 space?: jid, subscription?: string, ...}
    Message = {edited: bool, edited_ts: timestamp_us, is_outgoing: bool, reply_to_ts: timestamp_us,
               retracted: bool, timestamp: timestamp_us, content?: MessageContent,
               encryption?: string, error?: string, expires_at?: timestamp_us, fail_reason?: string,
               forward_author?: string, forward_chat?: jid, forward_date?: int, forward_from?: jid,
               forward_timestamp?: timestamp_us, from_jid?: jid, jid?: jid,
               link_metadata?: [LinkMetadata], links?: [string], me?: bool, me_text?: string,
               media?: string, mentions?: [Mention], newtimestamp?: timestamp_us, nick?: string,
               occupant_id?: string, origin_id?: string, own_id?: string,
               reactions?: {string: Reaction}, remote_status?: string, reply_author_jid?: jid,
               reply_body?: string, reply_id?: string, reply_to?: jid, server_id?: string,
               server_status?: string, styled?: [StyledBlock], thread?: string,
               thread_parent?: string, ...}
    MessageContent = {type: string, accuracy?: double, active?: bool, attachments?: [Attachment],
                      body?: string, caption?: string, direction?: string, duration_ms?: int,
                      id?: string, inviter?: jid, jid?: jid, lat?: double, live?: bool,
                      lon?: double, matches?: [TextRange], name?: string, poll?: Poll,
                      reason?: string, room?: jid, sid?: string, state?: string, text?: string,
                      video?: bool, ...}
    Attachment = {mime: string, name: string, path: string, size: int, thumb: string,
                  thumb_height: int, thumb_width: int, type: string, url: string, date?: int,
                  desc?: string, downloaded?: bool, duration?: int, encrypted?: bool, hash?: string,
                  height?: int, kind?: string, localpath?: string, p2p?: bool, p2p_sid?: string,
                  p2p_state?: string, p2p_to?: string, sfs_id?: string, verified?: bool,
                  width?: int, ...}
    TextRange = {length: int, offset: int, ...}
    Poll = {closed: bool, id: string, multiple: bool, options: [string], question: string,
            votes: {string: [int]}, ...}
    LinkMetadata = {url: string, description?: string, image?: string, site?: string,
                    title?: string, ...}
    Mention = {begin: int, end: int, uri: string, jid?: jid, kind?: MentionKind,
               occupant_id?: string, role?: string, ...}
    MentionKind = "user" | "everyone" | "role"
    Reaction = {mine?: bool, reactors?: [string], ...}
    StyledBlock = {kind: string, blocks?: [StyledBlock], depth?: int, fence?: bool, lang?: string,
                   runs?: [StyledRun], text?: string, ...}
    StyledRun = {marker: bool, styles: [string], text: string, ...}
    OtrState = "plaintext" | "awaiting" | "encrypted" | "finished"
    OtrTrust = "untrusted" | "smp" | "manual"

- `close`: Close a chat: it leaves the list of conversations while its history, its roster item or bookmark, its pin and its mute are kept, and its row is re-emitted with `closed` set. A new message in it, ours or theirs, or `reopen` brings it back. Kept per account on this device (setting chatlist_closed), not synced. Fails on a chat the list has no row for.
- `get`: Every chat row, with its last message and unread counts.
- `pin`: Pin a chat to the foot of the pinned run.
- `reopen`: Bring a closed chat back into the list of conversations, as when the user opens it again; its row is re-emitted. A chat that was not closed is left alone.
- `unpin`: Unpin a chat.

`ChatEntry`: One chat list row. `ask`: `subscribe` while our own request is unanswered. `callable`: Whether the peer can take a call right now: an online resource of a 1:1 contact advertises the Jingle call features (`taco_caps`). `closed`: Whether the user closed the chat (`chatlist close`): the row stays -- a contact is still a contact, a room's bookmark still there -- but a front end leaves it out of its conversations until a new message or `chatlist reopen` clears it. `draft`: NOTIFY.md §3: the draft other devices published, and its stamp. `idle_since`: A 1:1 contact's XEP-0319 idle time across their resources (`presence idle`), 0 for none and always for a room; tacky re-emits the row when it moves. `invited`: A group chat we are not in (no `autojoin`) that holds an invite still `pending`: usually why an unjoined room is listed at all. `kind`: What kind of conversation the row is: `muc` for a XEP-0045 room, `chat` for anyone else. Reserved at 0.9.9-alpha6, never set yet: `secret` for an OTR v3 secret chat (module `otr`), a row of its own beside the contact's `chat` row, its `jid` the peer's full JID. `last_message`: The chat's newest message, whole, in the shape `message/history` returns; absent when the chat has no history. `otr_state`: A `kind secret` row's OTR session state (`otr state`); absent on other rows. Reserved at 0.9.9-alpha6 (module `otr`, OTR v3 secret chats; the implementation is on branch otr-v3-secret-chats): never set yet. `otr_trust`: A `kind secret` row's trust in the peer's fingerprint, the lock a host draws: `untrusted`, `smp` or `manual`; absent on other rows. Reserved at 0.9.9-alpha6 (module `otr`, OTR v3 secret chats; the implementation is on branch otr-v3-secret-chats): never set yet. `pinned`: The chat's 1-based place among the chats pinned to the top of the list, 0 for the rest (`chatlist pin` / `unpin`). `presence`: CHATLIST.md §4: a 1:1 contact's best show (`available`, `chat`, `away`, `xa`, `dnd`), `""` offline and always for a room -- the dot on the row's avatar; tacky re-emits the row when it moves. `room_state`: Rooms only: `joined`, `joining`, `idle`, `disconnected` or `error`, and when it is `error`, the server's words for why. `source`: Which list the chat is in: `roster` (a contact), `bookmarks` (a room), or `free` -- history with someone in neither, who has no roster item to rename or remove and is offered "Add to contacts" instead (`ChatRowMenu.qml`). `space`: The JID of the XEP-0503 space the room belongs to (spaces list), absent for a room in none and for a 1:1 chat. Reserved at 0.9.9-alpha6: never set yet. `subscription`: The roster item's, carried whole: `none`, `to`, `from`, `both`.

`Message`: One row of a chat's history (messagestore.tcl); fields the table leaves untyped arrive as strings. `content`: Absent on a retracted row, which is a tombstone with no payload. `encryption`: How the row is protected: `omemo` (OMEMO, either version), `otr` (reserved at 0.9.9-alpha6, never set yet: a row of an OTR v3 secret chat, kept on this device only), empty for cleartext, or `unreadable:<namespace>` for a message encrypted with a method tacky cannot read (XEP-0380; e.g. `unreadable:urn:xmpp:openpgp:0`), whose body is then tacky's notice naming the method, not the sender's fallback text. `error`: What tacky said about a failed send, in words for the user; absent when it said nothing. `expires_at`: Reserved (XEP-0466 ephemeral messages, module `ephemeral`): when the row disappears, here and on the peer's side; unset today. At that time it is deleted and announced as `message <Expired>`. `forward_author`: A XEP-0297 forward, as `messagestore` flattens its header: who wrote the original, and when -- in seconds, unlike every other stamp here. `forward_chat`: On a forward of ours, the chat the original is kept in on this device, for a view to go back to it; absent on a forward received. `forward_from`: The original author's bare JID on its own. `forward_timestamp`: On a forward of ours, the original's stamp in `forward_chat`. `from_jid`: The sender as stored: bare in a 1:1, `room/nick` in a group chat. `link_metadata`: Reserved (XEP-0511 link metadata): previews of the links in the body, as the sender attached them, shown or not by the setting `link_previews`; unset today. Not to be confused with `links`. `me`: Since 1.0.0-beta2. XEP-0245: true when the shown text (a text row's body, a media row's caption) begins with `/me ` -- the space included, so `/me` alone or `/me` and a newline is plain text -- in a 1:1 chat, a room PM or a groupchat; a correction is judged by its new body. The row is a third-person action: the host draws the sender's name (the nick in a room) in the place of `/me`, then the text after `/me `, which is what `styled` is parsed from on such a row; the body keeps the command as sent. Absent otherwise. `message send` sends a body beginning `/me ` as it is. `me_text`: Since 1.0.0-beta2. On a chat list entry's `last_message` that is a `me` row only: the line a preview shows, `* <name> <rest>`, the name the author module gives the sender (as notify \<Notify\>'s body reads). `mentions`: XEP-0372 mentions, their offsets indexing the body as stored (a reply's quote already gone); absent when there are none. XEP-0513 explicit mentions will be listed here as well, with the reserved Mention fields set. `newtimestamp`: Set when the server echoed a pending send under a new stamp. `occupant_id`: XEP-0421 occupant id, the stable key a nick change does not move. `reply_body`: The XEP-0461 target, as tacky resolved it from its own row: one line of the quoted body and who wrote it (`""` for a reply to ourselves). `reply_id`: What `message goto_reply` needs to find the target again. `server_id`: The XEP-0359 ids as stored: what a reply, or a thread (THREADS.md §2), names a row by. `server_status`: Not in the typed table, so a string: `sent`, `delivered`, ... `styled`: XEP-0393 message styling, parsed once by tacky (`styling.tcl`): present only when the shown text has a directive character and the sender did not send the `<unstyled/>` hint. `thread`: XEP-0201: the thread this row is in, `""` (or absent) on the chat's timeline, and the thread that one branched from. `timestamp`: Microseconds, and also the row's key within a chat.

`MessageContent`: What a row carries besides the text: a call record, a room invite, a group-call invite, search matches, attachments. Switch on `type` and tolerate kinds you do not know. `accuracy`: `location` only (reserved, XEP-0080): horizontal accuracy in metres, absent when not known. `active`: `call_invite`: whether we are in that call right now. `attachments`: `media` only. `body`: `text`; and on `invite` and `call_invite` the text that reads as the invitation for anything not drawing it (the sender's body, or one tacky wrote for a bodyless invite). `caption`: `media` only. `direction`: `call` only. `duration_ms`: `call` only: milliseconds connected, 0 unless `state` is `ended`. `id`: `call_invite`: the XEP-0482 invite id the answers to it name. `inviter`: `invite` and `call_invite`: who invites, as a bare JID; `""` when unknown (a relayed invite that does not say, a room occupant whose real JID the room hides). For a relayed (XEP-0045) invite it is only the room's word. `jid`: `contact` only (reserved): the shared contact's bare JID. `lat`: `location` only (reserved, XEP-0080): latitude in decimal degrees, WGS84. `live`: `call_invite`: whether anyone is in the call, as its room last said (a hosted call's room is gone once empty). Only the chat's newest call invite is asked about, older ones read `false`; absent while the room has not answered, and the row comes again as `message <Edited>` once it has. `lon`: `location` only (reserved, XEP-0080): longitude in decimal degrees, WGS84. `matches`: Only on a search hit. `name`: `contact` only (reserved): the name the sender gave the contact, '' for none. `poll`: `poll` only (reserved): the poll as it stands, votes folded in. `reason`: `call`: the backend's reason text, often empty. `invite`: the inviter's reason, often empty. `room`: `invite`: the room invited to (a bare JID; its chat is `room?join`). `call_invite`: the call's room, what `groupcall` methods take as `jid`. `sid`: `call` only: the Jingle sid. `state`: `call`: how it ended. `invite`: `pending`, `joined` (the room is bookmarked with autojoin, through this invite or not) or `declined`. `call_invite`: `pending`, `joined` (we went into the call, here or by this invite), `declined` (we turned it down, here or on another device of ours), `missed` (the inviter took it back before anyone answered), `elsewhere` (another device of ours answered it) or `ended` (the call was over when we tried to join). A change arrives as `message <Edited>` with the whole row. `text`: `location` only (reserved, XEP-0080): a description of the place, '' for none. `type`: `text`; `media`; `call` for a one-to-one call that ended (see {@link messageCall}); `invite` for an invitation to a group chat (XEP-0045 mediated or XEP-0249 direct; `room`, `inviter`, `reason`, `state`, `body`), answered with `muc accept_invite` / `muc decline_invite`; `call_invite` for an invitation to a group call (XEP-0482 with XEP-0272 Muji; `room`, `id`, `inviter`, `video`, `state`, `active`, `live`, `body`), answered with `groupcall join` / `groupcall decline`. A `call_invite` is never a `call`: `call` stays the record of a finished one-to-one call. Reserved at 0.9.9-alpha6, sent and stored by nothing yet: `location` (XEP-0080; lat, lon, accuracy, text), `poll` (urn:libtacky:poll:0; poll) and `contact` (urn:libtacky:contact:0; jid, name). A host shows an unknown type as its fallback body. `video`: `call`; and `call_invite`: whether the inviter started it as a video call.

`Attachment`: One file a message carries. `date`: The file's date as its share states it (XEP-0446 or XEP-0234 \<date/\>), unix seconds; 0 when unknown. An outgoing file's is its modification time. `desc`: The file's description as its share states it (XEP-0446 \<desc/\>), '' for none. `duration`: A note's length, in milliseconds. `encrypted`: Whether the file is on disk as ciphertext: by default every OMEMO (XEP-0454 aesgcm://) download and direct JET file is kept so, under its own key, and decrypted in memory only when `file read` (or export, plain_copy) asks for it; `localpath` is then ''. With the installation setting `keep_attachments_decrypted` at 1 they are decrypted once when they land and are plaintext with their path, and turning it on or off decrypts or seals the files already on disk. A plain download is plaintext with its path either way. `hash`: What `message media` adds to a row's attachments (MEDIA.md §4, `file describe`): the file's hash, where the backend has a plaintext copy on disk, whether it holds the file as ciphertext instead, and whether it is on disk at all. Thumbnails are the host's own, decoded from the bytes `file read` hands it. `height`: The original's height in pixels (XEP-0446 \<height/\>), 0 when unknown. `kind`: `voice` or `video_note` for a recorded note, '' for any other file. `p2p`: JINGLE-FT.md §3.9: the file went, or is going, straight to the contact's device. `p2p_sid`: The Jingle session behind a direct file, and how it ended: `received`, `declined`, `cancelled`, `failed`, `expired`, or '' in flight or for a file elsewhere. `p2p_to`: On the sender's row: the full JID the file went to. `sfs_id`: The XEP-0447 \<file-sharing/\> id: what a later \<sources/\> for the file names ('' for a share that had none). `thumb`: A `data:` URI for the XEP-0264 thumbnail the message carried, or `''`. `thumb_width`: The thumbnail's size, as XEP-0264 defines those attributes. `verified`: Whether the file's bytes on disk were checked: true when a hash its sender gave, in a function Tacky computes, matched them (a share's XEP-0300 hash for an HTTP or SFS download, a direct offer's or \<checksum/\>'s for a Jingle file), when an OMEMO (aesgcm) or JET file's GCM tag held, or for our own file; false when the file is not on disk, or was kept with nothing to check it by (an HTTP or SFS share with no hash, or only hashes in functions Tacky lacks; a direct file whose sender gave no hash in a function Tacky computes). A file that fails a check is never kept. On the attachments `message media` returns (the `file describe` fact), and on a direct file's row once it is received; absent elsewhere. `width`: The original's width in pixels as its share states it (XEP-0446 \<width/\>), 0 when unknown -- not the thumbnail's.

`TextRange`: A matched range in a body.

`Poll`: A poll in a chat (reserved at 0.9.9-alpha6; module `polls`). No XEP covers polls: Tacky will carry them in its own namespace, urn:libtacky:poll:0, with a plain-text fallback body. `closed`: Whether its author closed it; a closed poll takes no votes. `id`: The poll message's id, which votes and the close name. `multiple`: Whether a vote may choose more than one option. `options`: The answers offered, in order; a vote names them by index from 0. `votes`: Each voter's current choices (option indexes), keyed by the voter's bare JID in a 1:1 chat and occupant id in a room; a voter who withdrew is absent.

`LinkMetadata`: A preview of one link in a message body, as XEP-0511 Link Metadata carries it (reserved at 0.9.9-alpha6; no row carries one yet). Whether previews are sent or shown is the setting `link_previews`. `description`: The page's summary (og:description), '' when it has none. `image`: The preview image: a `data:` URI of the thumbnail the sender attached, or '' for none. Tacky never fetches a URL the sender named. `site`: The site's name (og:site_name), '' when it has none. `title`: The page's title (og:title), '' when it has none. `url`: The link as it appears in the body.

`Mention`: A mention in a message's body: who is named, and where. Today a XEP-0372 reference (begin, end, uri); kind, jid, occupant_id and role are reserved at 0.9.9-alpha6 for XEP-0513 explicit mentions and XEP-0452 MUC mention notifications, left unset on a row and accepted and ignored by `message send`. `begin`: Where the mention starts in the body, in code points from 0. `end`: Where it ends, in code points, exclusive. `jid`: Reserved (XEP-0513): the bare JID of the person named, where it is known (a contact, or a room member in a non-anonymous room). `kind`: Reserved (XEP-0513): `user` names one person (jid, occupant_id), `everyone` the whole room, `role` everyone holding `role`; unset today, which means `user`. `occupant_id`: Reserved (XEP-0513, XEP-0421): the room occupant named, by the stable id a nick change does not move. `role`: Reserved (XEP-0513): for kind `role`, the room role named (`moderator`, `participant`, `visitor`). `uri`: Who is mentioned, as an xmpp: URI: a contact's bare JID, or a room occupant's room@service/nick.

`MentionKind`: Who a XEP-0513 explicit mention names (reserved at 0.9.9-alpha6): one person, everyone in the room, or everyone holding a room role.

`Reaction`: Who reacted with one emoji, and whether we did.

`StyledBlock`: A block of styled text (XEP-0393).

`StyledRun`: A run of styled text (XEP-0393).

`OtrState`: Where a secret chat's OTR v3 session stands: `plaintext` (the chat is known, no session: nothing can be sent until `otr start`), `awaiting` (the AKE is under way), `encrypted`, or `finished` (ended by either side). Reserved at 0.9.9-alpha6; nothing returns it yet.

`OtrTrust`: The trust of a secret chat's peer fingerprint, kept per fingerprint, the lock's three states: `untrusted` (unverified: a new fingerprint, or `otr verify -value 0`), `smp` (an SMP run succeeded: both knew the secret) or `manual` (the user compared the fingerprint, `otr verify -value 1`), so SMP and manual verification stay distinct. SMP is the stronger: an SMP success writes smp, also over manual; a manual verification writes manual only over untrusted and leaves smp as it is. Reserved at 0.9.9-alpha6; nothing returns it yet.

Events:

    chatlist <Changed> {acc: jid}
    chatlist <Item> {acc: jid, item?: ChatEntry, jid?: jid}
    chatlist <Remove> {acc: jid, jid?: jid}

- `<Changed>`: The chat list should be read again.
- `<Item>`: One chat row changed.
- `<Remove>`: A chat row went away.

## chats

Per-chat mute policy, pinned messages and drafts, synced to our other devices (NOTIFY.md §2-§3) through private PEP nodes whose items are XEP-0477 (Pubsub Targeted Encryption) items sealed to our own devices under urn:libtacky:sealed:1. Without an OMEMO identity drafts stay on this device and the mute list and pins go out in clear.

    chats draft {acc: jid, jid: jid, text: string}              -> string
    chats drafts {acc: jid}                                     -> {string: Draft}
    chats latest {acc: jid}                                     -> [string]
    chats mute {acc: jid, jid: jid, until?: int|string}         -> string
    chats pin_message {acc: jid, jid: jid, timestamp: timestamp_us} -> [PinnedMessage]
    chats pinned_messages {acc: jid, jid: jid}                  -> [PinnedMessage]
    chats unmute {acc: jid, jid: jid}                           -> string
    chats unpin_message {acc: jid, jid: jid, timestamp: timestamp_us} -> [PinnedMessage]

    Draft = {ts?: int, ...}
    PinnedMessage = {at: timestamp_s, id: string, timestamp: timestamp_us, ...}

- `draft`: Save a chat's draft and publish it sealed to our own devices whose OMEMO identity we trust (never in clear) and signed by this device's OMEMO identity; a draft from another device is applied only when its signature verifies under an own device we trust, so the server cannot plant one, and a plaintext item of an older client is ignored. Without an OMEMO identity it stays on this device. An empty text retracts it.
- `drafts`: Every chat's synced draft, as jid to {text ts}.
- `latest`: Chat JIDs, most recent message first.
- `mute`: Mute a chat until -until (`never`, or seconds from now), synced to our other devices.
- `pin_message`: Pin a message of the chat for this account, on every device of ours, and answer the chat's pins in the order they were pinned.
- `pinned_messages`: The chat's pinned messages, in the order they were pinned.
- `unmute`: Unmute a chat.
- `unpin_message`: Unpin a message of the chat and answer the pins left.

`Draft`: A synced draft.

`PinnedMessage`: One pinned message of a chat (chats pin_message / pinned_messages): pinned for this account on every device of ours, synced through the private PEP node urn:libtacky:pins:0 as a XEP-0477 item sealed to our own devices (in clear from a device without an OMEMO identity). Reserved at 0.9.9-alpha6; nothing returns it yet. `at`: When it was pinned. `id`: The message's id as pinned: its server stanza-id, else its origin-id, else our send id. `timestamp`: The stored message's timestamp on this device, 0 while the message is not stored here.

Events:

    chats <Draft> {acc: jid, jid?: jid, text?: string, ts?: string}
    chats <PinnedMessages> {acc: jid, jid?: jid, pins?: [PinnedMessage]}
    chats <Updated> {acc: jid, jid?: jid}

- `<Draft>`: A chat's draft arrived from another of our devices, sealed to this one and signed by that one.
- `<PinnedMessages>`: The chat's pinned messages changed, here or on another of our devices.
- `<Updated>`: A chat's mute policy changed.

## tags

The chat list's tags (Telegram's folders): named sets of display filters a host shows its conversations under, one for every account at once. Three built-in tags are fixed (`all`: no filter; `unread`: unread chats; `groupchats`: rooms); custom tags are made, edited and removed here, and the active tag is the one in front on this device. The custom list belongs to the installation and is synced to the user's other devices through every account's private PEP node urn:libtacky:tags:0, sealed to the account's own devices and signed as drafts are (tagsync.tcl, chatsync.tcl), so the server can neither read nor plant one; a newer list from any account wins. Without an OMEMO identity the list stays on this device.

    tags active {}                                              -> string
    tags list {}                                                -> [Tag]
    tags match {id: string, acc?: jid}                          -> [TagMatch]
    tags remove {id: string}                                    -> string
    tags select {id: string}                                    -> string
    tags set {filter: dict, name: string, id?: string}          -> Tag

    Tag = {builtin: bool, filter: TagFilter, id: string, name: string, ...}
    TagFilter = {accounts?: [jid], groups?: [string], jid?: string, kind?: string, muted?: bool,
                 unread?: bool, ...}
    TagMatch = {acc: jid, jid: jid, ...}

- `active`: The active tag's id (`all` until one is chosen). This device's choice, kept in the installation's settings, not synced.
- `list`: Every tag in the order a host draws them: the three built-in ones first, then the custom ones as made.
- `match`: The chats one tag shows, over every account's chat list (`chatlist get`) or one account's: the rows whose fields satisfy every filter the tag has. A host that holds the rows applies the same rule itself; this is the reference and what a host without the rows asks. Fails on an id that is no tag.
- `remove`: Remove a custom tag; the active tag falls back to `all` when it was this one. Refused for a built-in.
- `select`: Make a tag the active one on this device; `<Changed>` says so. Fails on an id that is no tag.
- `set`: Make a custom tag (no id) or change one (its id): its name and its filters, whole. A built-in id is refused, as is an empty name, a `kind` other than `chat` or `muc`, a non-boolean `unread` or `muted`, and a filter key this version does not know.

`Tag`: One tag of the chat list (`tags list`): a named set of display filters a host narrows its list of conversations by, Telegram's folders. The three built-in ones (`all`, `unread`, `groupchats`) are fixed and never editable; custom ones are the user's, kept for the installation and synced to the account's other devices through every account's private PEP node urn:libtacky:tags:0, sealed and signed as drafts are (tagsync.tcl). `builtin`: A fixed tag: `tags set` and `tags remove` refuse it. `filter`: What a chat must satisfy to be shown under the tag; every key present must hold, an empty filter matches everything. `id`: Stable: a built-in's fixed word, or the token `tags set` made for a custom one. `name`: What the host draws on the tab; a built-in's is English and the host translates it by id.

`TagFilter`: The display filters a tag is made of, each optional and all of them required to hold (AND). A host applies them to its chat rows (ChatEntry) as `tags match` does; a key this version does not know is kept as it came from another device and ignored here, so a newer client's filters survive a round trip. `accounts`: Only chats of these accounts (bare JIDs); absent or empty for any account. `groups`: Only chats whose roster item is in at least one of these roster groups. `jid`: A glob the chat's bare JID must match, case-insensitively: `*@example.com`, `*@conference.*`, `alice@*`. Only `*` (any run) and `?` (any one character) are wildcards; every other character, `[`, `]` and `\` among them, stands for itself. `kind`: `chat` for private chats (a contact or a room PM), `muc` for group chats; absent for both. `muted`: Only muted chats (true) or only chats that are not muted (false); absent for both. `unread`: Only chats with unread messages (true) or only chats with none (false); absent for both.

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

- `accept_invite`: Accept a XEP-0379 invitation URI and answer the inviter's bare JID: the inviter is added and asked for their presence with the token, and their own request back is approved ahead (pre-approval where the server offers it, else on arrival, which \<Subscribe\> reports with preauth set). Fails on a URI that is not an xmpp: roster query naming an account, or whose percent-encoding does not decode (RFC 3986, strictly: + is +).
- `add`: Add a contact and ask for their presence in one step.
- `approve`: Approve a contact's subscription request.
- `deny`: Deny a contact's subscription request, or revoke the one we granted them so they stop receiving our presence (RFC 6121 3.2); it also cancels a pre-approval.
- `get`: The roster from the store.
- `invite`: Make a XEP-0379 invitation URI.
- `invites`: The open invitations.
- `item`: Add or update a roster item.
- `last_activity`: Ask a contact how long ago it was last online (XEP-0012 Last Activity, jabber:iq:last to its bare JID); RosterItem.last_seen is filled from the answer. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: roster last_activity (XEP-0012; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `preapprove`: Approve a contact's subscription before they ask (RFC 6121 3.4), so the server answers their subscribe without a question; the item then reads approved. Fails, sending nothing, when the server did not advertise urn:xmpp:features:pre-approval. `deny` cancels it.
- `remove`: Remove a roster item.
- `request`: Fetch the roster from the server.
- `revoke_invite`: Revoke an invitation.
- `subscribe`: Ask for a contact's presence.
- `subscription`: A JID's subscription state: none, to, from, both or empty.
- `unsubscribe`: Stop receiving a contact's presence, or withdraw our own request for it while it is unanswered (RFC 6121 3.3).

`RosterItem`: One roster row. `last_seen`: When the contact was last online as its server says (a XEP-0012 Last Activity answer to roster last_activity, a value that exists while the contact is offline); not the live presence's idle time (XEP-0319, presence idle_since). Absent when unknown. Reserved at 0.9.9-alpha6: never set yet.

`Invite`: An open roster invitation. `expires`: When the token stops being accepted, 0 for never. `reusable`: Whether it survives being used. `token`: The token, what revoke_invite takes.

`LastActivity`: A XEP-0012 Last Activity answer (roster last_activity). Reserved at 0.9.9-alpha6; nothing returns it yet. `seconds`: How many seconds ago the contact was last online (0 when one of its resources is online now). `status`: The status text of its last unavailable presence, empty when none.

Events:

    roster <Changed> {acc: jid, action?: string, jid?: jid}
    roster <Subscribe> {acc: jid, jid?: jid, nick?: string, preauth?: bool, status?: string,
                        type?: string}

- `<Changed>`: The roster changed.
- `<Subscribe>`: A subscription request or answer.

## blocking

XEP-0191 blocking: the server-side block list. Support is read off the server's disco#info that caps asks for. A message the server refuses because we block its addressee (urn:xmpp:blocking:errors) fails with fail_reason blocked.

    blocking block {acc: jid, jid: [jid]}                       -> string
    blocking list {acc: jid}                                    -> [string]
    blocking report {acc: jid, jid: jid, reason: ReportReason, ids?: [string], text?: string} -> string
    blocking supported {acc: jid}                               -> bool
    blocking unblock {acc: jid, jid?: [jid]}                    -> string
    blocking unblock_all {acc: jid}                             -> string

    ReportReason = "spam" | "abuse"

- `block`: Block a JID at the server.
- `list`: The JIDs on the server's block list.
- `report`: Report a JID to the server as spam or abuse, and block it (XEP-0377 Spam Reporting: a \<report/\> in the XEP-0191 block item, urn:xmpp:reporting:1). Reserved at 0.9.9-alpha6: until it is implemented every call fails with the error "not implemented: blocking report (XEP-0377; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing. Without XEP-0377 at the server it will block without the report.
- `supported`: Whether the server supports XEP-0191. The reply is a bool on the wire; older backends sent 1 or "1".
- `unblock`: Unblock a JID; an empty -jid unblocks everyone.
- `unblock_all`: Unblock everyone.

`ReportReason`: Why a JID is reported (XEP-0377 Spam Reporting; reserved at 0.9.9-alpha6).

Events:

    blocking <Changed> {acc: jid, list?: [string]}

- `<Changed>`: The block list changed.

## presence

Presence: ours, and what we know of our contacts'.

    presence get {acc: jid, jid: jid}                           -> Presence
    presence idle {acc: jid, jid: jid}                          -> timestamp_us
    presence is_online {acc: jid, jid: jid}                     -> bool
    presence own {acc: jid}                                     -> PresenceOwnReply
    presence resources {acc: jid, jid: jid}                     -> {string: Presence}
    presence set {acc: jid, show: string, priority?: int, status?: string} -> string
    presence set_idle {acc: jid, since: timestamp_us}           -> string

    Presence = {idle_since: int, priority: int, client?: PresenceClient, show?: string,
                status?: string, ...}
    PresenceClient = {features?: [string], ...}
    PresenceOwnReply = {idle_since?: timestamp_us, priority?: int, ...}

- `get`: A JID's best resource's presence, or the offline shape.
- `idle`: A contact's XEP-0319 idle time across their resources (XEP-0256's from an older client): the newest any resource reports, 0 while an available resource reports none or nothing is online.
- `is_online`: Whether any resource of a JID is available.
- `own`: Our own presence: show, status, priority and idle time.
- `resources`: Every resource of a JID with its presence.
- `set`: Set our own presence.
- `set_idle`: Set our own XEP-0319 idle time, sent with our presence from now on. Not kept across restarts: a host sets it again when it knows the user is idle.

`Presence`: A resource's presence.

`PresenceClient`: A reply or event object; fields not listed arrive as strings.

`PresenceOwnReply`: A reply or event object; fields not listed arrive as strings. `idle_since`: Our XEP-0319 idle time, 0 when not idle.

Events:

    presence <Changed> {acc: jid, action?: string, idle_since?: timestamp_us, jid?: jid,
                        show?: string, status?: string}
    presence <Own> {acc: jid, idle_since?: timestamp_us, priority?: int, show?: string,
                    status?: string}

- `<Changed>`: A contact's presence changed.
- `<Own>`: Our own presence changed.

## caps

XEP-0115 capabilities and the server's disco#info, plus XEP-0092 software versions and XEP-0202 entity time. This client answers disco#info, disco#items, urn:xmpp:ping (XEP-0199), jabber:iq:version (XEP-0092: its name and version, never the OS; the installation setting `software_version_private`, 1 (private) unless set to 0, refuses the query with service-unavailable, and at 0 only roster contacts and the account's own resources are answered) and urn:xmpp:time (XEP-0202: the device's zone offset and UTC time, told to roster contacts and the account's own resources and refused service-unavailable to anyone else, strangers, room occupants and servers alike).

    caps server_features {acc: jid}                             -> [string]
    caps server_identities {acc: jid}                           -> [dict]
    caps software_version {acc: jid, to?: jid}                  -> CapsSoftwareVersionReply
    caps time {acc: jid, to?: jid}                              -> CapsTimeReply

    CapsSoftwareVersionReply = {name: string, os: string, version: string, ...}
    CapsTimeReply = {offset_ms: int, tzo: string, utc: string, ...}

- `server_features`: The features our server announced in disco#info.
- `server_identities`: The identities our server announced in disco#info.
- `software_version`: Ask an entity its XEP-0092 software version. A refusal, or an answer without a version, is an error reply with the entity's text (it used to be a reply with error set).
- `time`: Ask an entity, or our server when `to` is left out, its XEP-0202 time: its zone offset and UTC time as it said them, and its clock's offset from ours. A refusal, or an answer without a well-formed time, is an error reply with the entity's text.

`CapsSoftwareVersionReply`: An entity's XEP-0092 software version. `name`: The software's name. `os`: The operating system, empty when the entity did not say. `version`: The software's version.

`CapsTimeReply`: An entity's XEP-0202 time, and how far its clock is from ours. `offset_ms`: The entity's clock less ours, in milliseconds, ours read at the round trip's midpoint: positive when the entity is ahead. `tzo`: The entity's offset from UTC as it said it (XEP-0082's TZD: Z or ±hh:mm). `utc`: The entity's time in UTC as it said it (XEP-0082 DateTime).

Events:

    caps <ServerFeatures> {acc: jid, features?: string, identities?: string}

- `<ServerFeatures>`: Our server's features and identities are known.

## message

Messages: history and paging, sending, edits, reactions, retractions, receipts, read markers, search, threads and uploads.

    message cancel {acc: jid, tag: string}
    message chat_state {acc: jid, chat: jid, state: string}     -> string
    message clear_history {acc: jid, chat?: jid}                -> string
    message clear_reactions {acc: jid, chat: jid, timestamp: timestamp_us} -> string
    message edit {acc: jid, body: string, chat: jid, timestamp: timestamp_us} -> string
    message forward {acc: jid, chat: jid, timestamp: timestamp_us, to: jid} -> string
    message goto {acc: jid, chat: jid, date: timestamp_us, limit?: int, source?: string,
                  tag?: string, thread?: string}   -> GotoResult
    message goto_reply {acc: jid, chat: jid, reply_id: string, limit?: int, reply_to?: jid,
                        tag?: string, thread?: string}   -> GotoResult
    message history {acc: jid, chat: jid, after?: timestamp_us, before?: timestamp_us, limit?: int,
                     tag?: string, thread?: string}   -> [Message]
    message mark_displayed {acc: jid, chat: jid, timestamp: timestamp_us} -> string
    message mark_own_read {acc: jid, chat: jid, timestamp: timestamp_us} -> string
    message media {acc: jid, chat: jid, kind: string, before?: timestamp_us, limit?: int} -> [Message]
    message media_counts {acc: jid, chat: jid}                  -> {string: int}
    message moderate {acc: jid, chat: jid, timestamp: timestamp_us, reason?: string} -> string
    message own_read {acc: jid, chat: jid}                      -> MessageOwnReadReply
    message p2p_target {acc: jid, chat: jid, size?: int}        -> string
    message pending_uploads {acc: jid}                          -> [PendingUpload]
    message pull {acc: jid, event: string, jid: jid}            -> string
    message raw_xml {acc: jid, chat: jid, timestamp: timestamp_us} -> string
    message react {acc: jid, chat: jid, emoji: string, timestamp: timestamp_us} -> string
    message resend {acc: jid, chat: jid, timestamp: timestamp_us, plaintext?: bool}
    message retract {acc: jid, chat: jid, timestamp: timestamp_us} -> string
    message retry {acc: jid, chat: jid, timestamp: timestamp_us, id?: string}
    message retry_upload {acc: jid, chat: jid, timestamp: timestamp_us} -> string
    message search {acc: jid, query: string, before?: timestamp_us, before_chat_jid?: jid,
                    before_id?: string, chat?: jid, field?: string, limit?: int, source?: string,
                    tag?: string}   -> SearchPage
    message send {acc: jid, body: string, chat: jid, mentions?: [Mention],
                  reply_to_ts?: timestamp_us, thread?: string, thread_parent?: string}
    message send_album {acc: jid, chat: jid, files: [AlbumFile], caption?: string, thread?: string,
                        thread_parent?: string}   -> string
    message send_contact {acc: jid, contact_jid: jid, jid: jid, name?: string} -> string
    message send_file {acc: jid, chat: jid, desc?: string, duration?: int, height?: int,
                       kind?: string, mime?: string, name?: string, path?: string,
                       size?: int|string, thread?: string, thread_parent?: string, thumb?: string,
                       thumb-height?: int, thumb-width?: int, url?: string, width?: int}   -> string
    message send_location {acc: jid, jid: jid, lat: double, lon: double, accuracy?: double,
                           text?: string}   -> string
    message thread_id {acc: jid, chat: jid, timestamp: timestamp_us} -> MessageThreadAnchor
    message threads {acc: jid, chat: jid}                       -> [ThreadRow]
    message upload_slot {acc: jid, chat: jid, name: string, size: int, mime?: string} -> UploadSlot
    message uploaded {acc: jid, chat: jid, timestamp: timestamp_us, url: string} -> string

    GotoResult = {anchor: timestamp_us, bounded_after: bool, bounded_before: bool,
                  messages: [Message], ...}
    MessageOwnReadReply = {timestamp?: timestamp_us, unread?: int, ...}
    PendingUpload = {chat: jid, path: string, server_status: string, timestamp: timestamp_us}
    SearchPage = {complete: bool, last: timestamp_us, messages: [Message], error?: bool,
                  last_chat_jid?: string, last_id?: string, unsupported?: bool, ...}
    AlbumFile = {duration?: int, height?: int, kind?: string, mime?: string, name?: string,
                 path?: string, size?: int|string, thumb?: string, thumb-height?: int,
                 thumb-width?: int, url?: string, width?: int, ...}
    MessageThreadAnchor = {parent: string, thread: string}
    ThreadRow = {count: int, first_ts: timestamp_us, last_ts: timestamp_us, parent: string,
                 root_ts: timestamp_us, thread: string, root?: Message, ...}
    UploadSlot = {encrypt: bool, get_url: string, headers: [string], max_file_size: int,
                  put_url: string, ...}

- `cancel`: Cancel a query (history, search) started under -tag.
- `chat_state`: Send a XEP-0085 chat state: in a 1:1 or a PM once the peer has shown it takes them (XEP-0085 §5.1), or in a room we are in.
- `clear_history`: Delete a chat's local history, or every chat's.
- `clear_reactions`: Drop all our reactions to a message.
- `edit`: Correct our own message (XEP-0308).
- `forward`: Forward a message to another chat.
- `goto`: A window of history around a date, local or from the archive.
- `goto_reply`: A window of history around the message a reply points at.
- `history`: A page of a chat's history, before or after a stamp.
- `mark_displayed`: Mark a message read: a XEP-0333 displayed marker to a peer that asked and can see our presence (unless send_chat_markers is "0"), and our read point to our other devices (XEP-0490) whatever that setting says.
- `mark_own_read`: Move our read watermark in a chat, synced to our other devices.
- `media`: A chat's messages with media of one kind, newest first.
- `media_counts`: How many rows of each media kind a chat has.
- `moderate`: Retract a room message as a moderator (XEP-0425), in the protocol the room advertises (urn:xmpp:message-moderate:1, else the legacy :0); fails when the room's disco#info shows neither. The room's broadcast tombstones the message (\<Retracted\> with moderated_by and reason).
- `own_read`: Our read watermark in a chat and what is unread past it.
- `p2p_target`: Whether a file of this size would go direct to the chat's device, and to which JID.
- `pending_uploads`: Every row of ours whose file is still only on this device -- `uploading`, or `failed` and waiting for retry_upload -- with the local path it is sent from, oldest first. For a host that keeps a copy of each file it sends and bounds those copies by a size: these are the ones it must keep, since without the file there is nothing to retry from. A row whose attachment names no path (a url the host uploaded itself, a direct transfer's) is left out.
- `pull`: Re-emit a chat's \<Tail\> for a listener that attaches late.
- `raw_xml`: The stored XML of a message, for the XML view; empty for a retracted message, whose stanza is not kept.
- `react`: Toggle one emoji in our reactions to a message (XEP-0444).
- `resend`: Send a failed message again.
- `retract`: Retract our own message (XEP-0424), in a 1:1, a private message or a room; in a room it names the room's stanza-id, and another occupant's message is moderation's (moderate).
- `retry`: The retry button: resend with the row's stamp and encryption.
- `retry_upload`: Upload a failed attachment again from its local file.
- `search`: Search messages, locally or in the archive, a page at a time.
- `send`: Send a message: stored first, then sent, confirmed on the echo or ack.
- `send_album`: Send several files as one message (an album, as anotherim-desktop sends them): one row holding every attachment and one stanza with a XEP-0447 file-sharing per file, the caption as its body. Files with a path are uploaded here one after another under the row's id; files with a url are already up. Into an encrypted chat each file goes as a send_file of its own and the caption as a message after them. A failed upload fails the row, and `retry_upload` goes on from the first file still without a url.
- `send_contact`: Share a contact card in a chat: the contact's JID and a name, stored with content type `contact`. No XEP covers it; Tacky will use urn:libtacky:contact:0, with the contact's xmpp: URI as the body a client without it shows. Reserved at 0.9.9-alpha6: until it is implemented every call fails with the error "not implemented: message send_contact (urn:libtacky:contact:0; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing. It will answer the new row's id.
- `send_file`: Send a file: upload it, then send the message that carries it.
- `send_location`: Share a location in a chat (XEP-0080 User Location): a \<geoloc/\> in the message with a geo: URI as the body, stored with content type `location`. Reserved at 0.9.9-alpha6: until it is implemented every call fails with the error "not implemented: message send_location (XEP-0080; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing. It will answer the new row's id, as the message then goes the way `message send` does.
- `thread_id`: The thread a client opens from a message: the id that names it and the thread the message is itself in.
- `threads`: A chat's XEP-0201 threads, newest activity first.
- `upload_slot`: An upload slot, and whether to encrypt into it, for a host that PUTs the bytes itself.
- `uploaded`: A host that PUT the bytes itself after \<UploadNeeded\> finishes the row with the URL.

Internal, the modules' own plumbing rather than an API: `call_history`, `insert_p2p_offer`, `log_call`, `mark_p2p_received`, `mark_p2p_state`, `max_timestamp`.

`GotoResult`: A window of history around a target.

`MessageOwnReadReply`: A reply or event object; fields not listed arrive as strings.

`PendingUpload`: A row of ours whose file has not reached the server (message pending_uploads): the local file it is, or will be, uploaded from. `chat`: The chat's JID. `path`: The file on the host running Tacky, as send_file was handed it; retry_upload sends from it. `server_status`: `uploading` (the upload is in flight) or `failed` (waiting for retry_upload). `timestamp`: The row's stamp, its key within the chat.

`SearchPage`: One page of `message search`. `last`: The store's cursor for the next page, 0 when there is none.

`AlbumFile`: One file of an album (`message send_album`): what `message send_file` takes, without the dashes. `duration`: A note's length in milliseconds. `height`: The original's height in pixels (XEP-0446). `kind`: `voice` or `video_note` for a recorded note. `mime`: The MIME type. `name`: The file name shown. `path`: The file on the host running Tacky; uploaded by Tacky. `size`: The size in bytes; empty when unknown. `thumb`: A `data:` URI of the XEP-0264 thumbnail the host made from the file. `thumb-height`: The thumbnail's height in pixels. `thumb-width`: The thumbnail's width in pixels. `url`: An already uploaded file's URL, in place of path. `width`: The original's width in pixels (XEP-0446).

`MessageThreadAnchor`: What message thread_id answers: the thread a message opens and the thread it sits in. `parent`: The XEP-0201 thread the message is itself in, or "". `thread`: The id a reply in a thread opened from this message carries (a room's stanza-id, else the origin-id, else our own id), or "" while the message has none and so cannot anchor a thread.

`ThreadRow`: One XEP-0201 thread of a chat.

`UploadSlot`: An HTTP upload slot and whether to encrypt into it. `headers`: Flat `name, value, name, value`: the backend's `list` type is strings. `max_file_size`: The server's advertised cap, or 0 when it advertised none.

Events:

    message <Blocked> {acc: jid, from?: string, reason?: string}
    message <CatchupDone> {acc: jid, count?: int, jid?: jid, reason?: string}
    message <CatchupStarted> {acc: jid, jid?: jid}
    message <ChatState> {acc: jid, jid?: jid, nick?: string, state?: string}
    message <Cleared> {acc: jid, jid?: jid}
    message <Confirmed> {acc: jid, jid?: jid, newtimestamp?: int, server_status?: string,
                         timestamp?: int}
    message <Edited> {acc: jid, jid?: jid, message?: Message}
    message <Expired> {acc: jid, id?: string, jid?: jid}        reserved, not emitted yet
    message <Mentioned> {acc: jid, id?: string, jid?: jid}      reserved, not emitted yet
    message <New> {acc: jid, chat?: jid, jid?: jid, message?: Message}
    message <OwnRead> {acc: jid, jid?: jid, timestamp?: int}
    message <Reactions> {acc: jid, jid?: jid, reactions?: {string: Reaction}, timestamp?: int}
    message <Retracted> {acc: jid, jid?: jid, moderated_by?: string, reason?: string,
                         timestamp?: int}
    message <Status> {acc: jid, encryption?: string, fail_reason?: string, jid?: jid,
                      remote_status?: string, server_status?: string, timestamp?: int}
    message <Tail> {acc: jid, jid?: jid, thread?: string, timestamp?: int}
    message <UploadNeeded> {acc: jid, chat?: jid, jid?: jid, path?: string, timestamp?: int}

- `<Blocked>`: A message from a blocked sender was dropped.
- `<CatchupDone>`: A chat's catch-up finished.
- `<CatchupStarted>`: A chat's catch-up started.
- `<ChatState>`: A contact's, a private message partner's or a room occupant's chat state (XEP-0085).
- `<Cleared>`: A chat's history was cleared.
- `<Confirmed>`: A pending send was confirmed; its stamp may have moved.
- `<Edited>`: A message was corrected.
- `<Expired>`: A message's XEP-0466 expiry passed (Message.expires_at): the row is deleted, here and in the archive Tacky keeps. Reserved at 0.9.9-alpha6: nothing emits it yet.
- `<Mentioned>`: Someone mentioned us in a room (XEP-0513 explicit mention, or a XEP-0452 notification the room sent while we were not joined): the message to jump to. Reserved at 0.9.9-alpha6: nothing emits it yet.
- `<New>`: A new message was stored.
- `<OwnRead>`: Our read watermark moved.
- `<Reactions>`: A message's reactions changed.
- `<Retracted>`: A message was retracted.
- `<Status>`: A message's send or receipt state changed.
- `<Tail>`: A chat's newest stamp.
- `<UploadNeeded>`: The host should upload a file itself (browser).

## muc

XEP-0045 group chats: join, leave, moderation, configuration and occupants.

    muc accept_invite {acc: jid, chat: jid, timestamp: timestamp_us} -> string
    muc affiliation {acc: jid, affiliation: string, jid: jid, target: jid, nick?: string,
                     reason?: string}   -> string
    muc answer_voice_request {acc: jid, allow: bool, jid: jid, nick: string, requester?: jid}
    muc cancel_config {acc: jid, jid: jid}                      -> string
    muc create_instant {acc: jid, jid: jid}                     -> string
    muc create_invite_link {acc: jid, jid: jid, expires?: int, reusable?: bool} -> string
    muc decline {acc: jid, jid: jid, to: jid, reason?: string}
    muc decline_invite {acc: jid, chat: jid, timestamp: timestamp_us, reason?: string} -> string
    muc destroy_room {acc: jid, jid: jid, altRoom?: jid, password?: string, reason?: string} -> string
    muc direct_invite {acc: jid, jid: jid, to: jid, continue?: bool, password?: string,
                       reason?: string, thread?: string}
    muc discover_rooms {acc: jid, jid: jid}                     -> [dict]
    muc get_config {acc: jid, jid: jid}                         -> DataForm
    muc get_list {acc: jid, jid: jid, what: string}             -> [dict]
    muc get_registration {acc: jid, jid: jid}                   -> DataForm
    muc get_subject {acc: jid, jid: jid}                        -> string
    muc has_voice {acc: jid, jid: jid}                          -> bool
    muc invite {acc: jid, jid: jid, to: jid, reason?: string}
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
    muc pm {acc: jid, body: string, jid: jid}
    muc request_voice {acc: jid, jid: jid}
    muc reserved_nick {acc: jid, jid: jid}                      -> string
    muc revoke_invite_link {acc: jid, jid: jid, token: string}  -> string
    muc role {acc: jid, jid: jid, nick: string, role: string, reason?: string} -> string
    muc room_info {acc: jid, jid: jid}                          -> MucRoomInfo
    muc rooms {acc: jid}                                        -> [string]
    muc say {acc: jid, body: string, jid: jid}
    muc set_avatar {acc: jid, jid: jid, data?: base64, type?: string} -> string
    muc set_config {acc: jid, form: dict, jid: jid}             -> string
    muc set_registration {acc: jid, form: dict, jid: jid}       -> string
    muc status {acc: jid, jid: jid, show?: string, status?: string}
    muc subject {acc: jid, body: string, jid: jid}

    MucHistory = {maxchars?: int, maxstanzas?: int, seconds?: int, since?: string}
    MucJoined = {jid: jid, nick: string}
    MucMember = {affiliation: string, jid: jid, nick?: string}
    Occupant = {caps: OccupantCaps, nick: string, affiliation?: string, jid?: jid,
                occupant_id?: string, role?: string, show?: string, status?: string, ...}
    OccupantCaps = {ban: bool, grant_membership: bool, grant_voice: bool, kick: bool,
                    make_moderator: bool, revoke_membership: bool, revoke_voice: bool, ...}
    MucRoomInfo = {archived: bool, features: [string], fetched: bool, jid: jid, members_only: bool,
                   moderated: bool, moderation: bool, non_anonymous: bool, occupant_id: bool,
                   password_protected: bool, persistent: bool, public: bool, avatar_hash?: string,
                   contacts?: [jid], description?: string, form?: DataForm, lang?: string,
                   name?: string, occupants?: int}

- `accept_invite`: Accept the group chat invite stored as a message (content type `invite`), named by its chat and timestamp: the room is bookmarked with autojoin and the password the invite carried (which never reaches the host), so it is joined. Accepting one declined earlier takes the decline back. Every invite to the room then reads `joined` and comes again as `message <Edited>`. Does nothing for a row that is not an invite.
- `affiliation`: Set an occupant's affiliation in a room.
- `answer_voice_request`: Answer a \<VoiceRequest\> as a moderator (XEP-0045 §8.6): the request form goes back to the room with muc#request_allow, and on an approval the room gives the requester voice (their \<Presence\> then shows role participant).
- `cancel_config`: Cancel a room configuration in progress.
- `create_instant`: Create an instant room with the default configuration.
- `create_invite_link`: Make a XEP-0488 token invite to a room: the room hands out a token that admits whoever presents it, and the answer is the xmpp: URI carrying it (xmpp:room@service?join;token=...). Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: muc create_invite_link (XEP-0488; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `decline`: Decline a room invitation.
- `decline_invite`: Turn down the group chat invite stored as a message, named by its chat and timestamp. A relayed (XEP-0045) invite sends its inviter a decline through the room; a direct (XEP-0249) one has no decline to send and is only marked. The row reads `declined` (`message <Edited>`), unless that leaves a room's `room?join` chat holding nothing but declined invites -- a room never joined -- which is dropped whole (`chatlist <Remove>`). Does nothing for a row that is not an invite.
- `destroy_room`: Destroy a room we own.
- `direct_invite`: Invite someone to a room directly (XEP-0249), not through the room: the invitee's client gets the room's JID and joins itself. The room grants nothing, so a members-only room also needs the invitee made a member (`affiliation`) or a mediated `invite`.
- `discover_rooms`: The rooms a MUC service lists.
- `get_config`: The room's owner configuration form.
- `get_list`: One of a room's affiliation or role lists, each item {jid nick role affiliation reason?}.
- `get_registration`: The room's registration form.
- `get_subject`: The room's subject.
- `has_voice`: Whether we have voice in the room.
- `invite`: Invite a contact to a room.
- `is_joined`: Whether we are joined to the room.
- `join`: Join a room. Answers once the room has taken us in (its presence for us, status 110), or fails with the room's refusal as text, or when the room does not answer within 60 seconds (then an unavailable presence goes out and \<Error\> reports remote-server-timeout).
- `join_by_link`: Join the room a XEP-0488 token invite URI names, presenting its token. Answers the room's bare JID once the room has taken us in, as join does. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: muc join_by_link (XEP-0488; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `kick`: Kick an occupant (role none).
- `leave`: Leave a room.
- `members`: Everyone with an affiliation to the room: its owner, admin and member lists, asked together, one entry per JID. A list the room will not show us is left out; only when it refuses all three is it an error.
- `my_affiliation`: Our affiliation in the room.
- `my_nick`: Our nickname in the room.
- `my_occupant_id`: Our XEP-0421 occupant id in the room.
- `my_role`: Our role in the room.
- `nick`: Change our nickname in a room.
- `occupant`: One occupant of a room, by nick.
- `occupants`: The occupants of a room.
- `pm`: Send a private message to an occupant.
- `request_voice`: Ask the moderators for voice.
- `reserved_nick`: Our reserved nickname in a room, if any.
- `revoke_invite_link`: Withdraw a XEP-0488 token invite, so it admits no one more. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: muc revoke_invite_link (XEP-0488; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `role`: Set an occupant's role in a room.
- `room_info`: What the room says it is and does, from its disco#info; `fetched` is false until it has answered (and for a room we are not in).
- `rooms`: The rooms we are joined to.
- `say`: Send a message to a room.
- `set_avatar`: Set the room's avatar as its owner (XEP-0486: the PHOTO of the room's vCard), or remove it with no data. The rest of the room's vCard is kept. Answers "" once the room has stored it; the room then tells its occupants (a status 104 and a presence with the new hash), and our own copy is read back, so avatar \<Update\> follows.
- `set_config`: Submit the room's configuration form.
- `set_registration`: Submit the room's registration form.
- `status`: Send our presence to one room.
- `subject`: Set the room's subject.

`MucHistory`: How much of a room's history to ask for on joining (XEP-0045 §7.2.13); every field is optional, and the room applies all that are given. `maxchars`: At most this many characters of history, counting the XML of each message; 0 asks for none. `maxstanzas`: At most this many messages. `seconds`: Only the messages of the last this many seconds. `since`: Only the messages since this XEP-0082 date and time, e.g. 2026-09-30T12:00:00Z.

`MucJoined`: A room we are now in. `jid`: The room's bare JID. `nick`: Our nick there, which the room may have changed from the one asked for.

`MucMember`: Someone with an affiliation to a room. `affiliation`: owner, admin or member. `jid`: Their bare JID. `nick`: The nick reserved for them, "" for none.

`Occupant`: One room occupant. `occupant_id`: Their XEP-0421 occupant id, stable across nick changes; "" unless the room vouches for occupant ids (MucRoomInfo.occupant_id). `show`: `""` (available), `chat`, `away`, `xa`, `dnd`. `status`: Their own presence text.

`OccupantCaps`: What we may do to an occupant.

`MucRoomInfo`: What a room says it is and does: its disco#info (XEP-0045 §6.4), read into flags, with its muc#roominfo form. Asked on joining and again when the room reports a configuration change. Whether a room can carry OMEMO is members_only and non_anonymous, with `members` for who is in it. `archived`: urn:xmpp:mam:2: the room keeps its own archive. `avatar_hash`: muc#roominfo_avatarhash (XEP-0486): the SHA-1 of the room's avatar, "" for none or when unsaid. `contacts`: muc#roominfo_contactjid: who to contact about the room. `description`: muc#roominfo_description. `features`: Every feature the room advertises, sorted. `fetched`: Whether the room has answered; until it has, every flag is false and every list empty. `form`: The whole muc#roominfo form, when the room sent one. `jid`: The room's bare JID. `lang`: muc#roominfo_lang: the room's language. `members_only`: muc_membersonly: only members may enter. `moderated`: muc_moderated: only occupants with voice may speak. `moderation`: urn:xmpp:message-moderate:1 or :0 (XEP-0425): a moderator may retract messages (`message moderate`). `name`: The room's name, from its conference identity. `non_anonymous`: muc_nonanonymous: every occupant sees every occupant's real JID. `occupant_id`: urn:xmpp:occupant-id:0 (XEP-0421): the room stamps each occupant's stable id, and only then are occupant ids taken at all (Occupant.occupant_id, a message's author). `occupants`: muc#roominfo_occupants: how many are in the room, when it says; null when not. `password_protected`: muc_passwordprotected: entering takes a password. `persistent`: muc_persistent: the room outlives its last occupant. `public`: muc_public: the service lists the room.

Events:

    muc <AffiliationChanged> {acc: jid, affiliation?: string, jid?: jid, target?: jid}
    muc <Banned> {acc: jid, actor?: string, jid?: jid, nick?: string, reason?: string}
    muc <ConfigChanged> {acc: jid, codes?: [int], jid?: jid}
    muc <Decline> {acc: jid, from?: jid, jid?: jid, reason?: string}
    muc <Destroyed> {acc: jid, altRoom?: jid, jid?: jid, reason?: string}
    muc <Error> {acc: jid, error?: string, jid?: jid, stanza?: string}
    muc <Invite> {acc: jid, continue?: string, from?: jid, jid?: jid, password?: string,
                  reason?: string, request?: bool}
    muc <Joined> {acc: jid, jid?: jid, nick?: string}
    muc <Joining> {acc: jid, jid?: jid}
    muc <Kicked> {acc: jid, actor?: string, jid?: jid, nick?: string, reason?: string}
    muc <Left> {acc: jid, codes?: [int], involuntary?: bool, jid?: jid, nick?: string}
    muc <NickChanged> {acc: jid, jid?: jid, newNick?: string, oldNick?: string, self?: bool}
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
- `<Destroyed>`: The room was destroyed.
- `<Error>`: A room error.
- `<Invite>`: An invitation to a room: mediated (XEP-0045, relayed by a room we know or one the stranger rule admits) or direct (XEP-0249, from a contact). Since 1.0.0-beta2 the invite is also stored as a message (content type `invite`): in the inviter's chat for a direct one, in `room?join` for a relayed one, where it counts as a mention. Answer the stored message with `muc accept_invite` / `muc decline_invite`; this event stays for hosts that act on it directly (`muc join` / `muc decline`).
- `<Joined>`: We joined a room.
- `<Joining>`: We are joining a room.
- `<Kicked>`: Someone was kicked.
- `<Left>`: We left a room.
- `<NickChanged>`: A nick changed.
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

`MucSubscriber`: One subscriber of a room (MUC/Sub). `events`: The event nodes, by their last part: presence, messages, affiliations, subscribers, config, subject, system. `jid`: The subscriber's bare JID. `nick`: The nick of the subscription.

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

XEP-0313 message archive queries and the archive's capabilities.

    mam discover_fields {acc: jid, to?: jid}                    -> string
    mam form_fields {acc: jid, to?: jid}                        -> [string]
    mam fulltext_supported {acc: jid, chat?: jid}               -> bool
    mam metadata {acc: jid, to?: jid}                           -> MamMetadataReply
    mam query {acc: jid, after?: string, before?: string, end?: string, field-var?: string,
               fulltext?: string, max?: int, start?: string, to?: jid, with?: string}   -> MamQueryReply

    MamMetadataReply = {end_timestamp?: int, error?: bool, start_timestamp?: int, ...}
    MamQueryReply = {complete?: bool, messages?: [string], ...}

- `discover_fields`: Discover the archive's search form fields.
- `form_fields`: The archive's search form fields.
- `fulltext_supported`: Whether a chat's archive offers full-text search.
- `metadata`: The archive's first and last stamps (XEP-0313 metadata).
- `query`: Query the archive directly.

`MamMetadataReply`: A reply or event object; fields not listed arrive as strings.

`MamQueryReply`: A reply or event object; fields not listed arrive as strings.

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

    notify <Notify> {acc: jid, body?: string, jid?: jid, mention?: bool, nick?: string,
                     timestamp?: int, unread?: int}
    notify <Settings> {acc: jid, jid?: jid, mentions?: bool, muted?: bool, until?: string}

- `<Notify>`: Something the user should be notified of.
- `<Settings>`: A chat's notification policy changed.

## omemo

OMEMO encryption: per-chat switch, devices, trust and fingerprints.

    omemo accept_identity {acc: jid, device: int, jid: jid, fingerprint?: string} -> string
    omemo account_jid {acc: jid}                                -> string
    omemo auto_trust {acc: jid}                                 -> bool
    omemo blind_trust {acc: jid}                                -> bool
    omemo chat_state {acc: jid, jid: jid}                       -> OmemoChatState
    omemo device_id {acc: jid}                                  -> int
    omemo device_label {acc: jid, device: int, jid: jid}        -> string
    omemo device_list {acc: jid, jid: jid}                      -> [int]
    omemo forget_inactive {acc: jid, jid: jid}                  -> int
    omemo is_enabled {acc: jid, jid: jid}                       -> bool
    omemo mode {acc: jid, jid: jid}                             -> OmemoMode
    omemo own_devices {acc: jid}                                -> [OmemoOwnDevice]
    omemo own_fingerprint {acc: jid}                            -> string
    omemo prepare_chat {acc: jid, jid: jid}                     -> string
    omemo pull {acc: jid, event: string, jid: jid}              -> string
    omemo reset_sessions {acc: jid, jid: jid}                   -> int
    omemo room_status {acc: jid, jid: jid}                      -> OmemoRoomStatus
    omemo set_auto_trust {acc: jid, enabled: bool}              -> string
    omemo set_blind_trust {acc: jid, value: bool}               -> bool
    omemo set_device_label {acc: jid, label?: string}           -> string
    omemo set_enabled {acc: jid, jid: jid, value: bool}         -> bool
    omemo set_mode {acc: jid, jid: jid, mode: OmemoMode}        -> string
    omemo trust {acc: jid, device: int, jid: jid, state: string} -> string
    omemo trust_list {acc: jid, jid: jid}                       -> [OmemoTrust]
    omemo wipe_own_device {acc: jid, device: int, profile?: string} -> OmemoWipe
    omemo wipe_own_devices {acc: jid, include_self?: bool, profile?: string} -> OmemoWipe

    OmemoChatState = {enabled: bool, explicit: bool, jid: jid, peer_supports: string, reason: string}
    OmemoMode = "legacy" | "modern" | "auto"
    OmemoOwnDevice = {bundles: [string], device: int, fingerprint: string, label: string,
                      last_active: timestamp_s, lists: [string], this: bool, trust: string}
    OmemoRoomStatus = {eligible: bool, enabled: bool, jid: jid, member_list: string, members: [jid],
                       profile: string, reasons: [string], unreachable: [OmemoUnreachableMember]}
    OmemoUnreachableMember = {jid: jid, reason: string}
    OmemoTrust = {active: bool, device: int, downgrade?: bool, fingerprint?: string, jid?: jid,
                  label?: string, last_active?: timestamp_s, new_fingerprint?: string,
                  profiles?: [string], trust?: string, verified?: bool, ...}
    OmemoWipe = {device: int, ok: bool, renewed: bool, results: [OmemoWipeRow]}
    OmemoWipeRow = {bundle: string, device: int, list: string, profile: string, this: bool}

- `accept_identity`: Accept a device's new identity key: forget the old key and session and start over, undecided (untrusted if the user had refused the device).
- `account_jid`: The bare JID this OMEMO store belongs to.
- `auto_trust`: Whether automatic trust management is on for the account: XEP-0450 Automatic Trust Management over XEP-0434 Trust Messages, where a device the user authenticates by hand has the decision sent (OMEMO-encrypted, urn:xmpp:tm:1 with urn:xmpp:atm:1) to the user's other devices and to the device's owner, and trust messages from authenticated senders are applied to the trust store. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: omemo auto_trust (XEP-0450; reserved in the API at 0.9.9-alpha6)" and sends nothing; no disco feature is advertised and manual trust is unchanged. Until 2026-10-07 the module `autotrust`'s `enabled`.
- `blind_trust`: Whether Blind Trust Before Verification is on.
- `chat_state`: Whether a chat (or a room, by its bare JID) is encrypted, whether that is the user's choice, and why: is_enabled with its reason. With no choice of the user's a 1:1 chat follows the peer: on when it announces an OMEMO device (or has had one on record here) and while its lists are still to come, off when it announces none.
- `device_id`: Our own OMEMO device id, or 0 while the account has no OMEMO identity yet (0 is never a device id: XEP-0384's are 1 to 2^31-1). An identity kept in the account's store answers from the start. A new account (or a backup import, which makes a new device) makes its identity only once both of our own device lists have answered, so that its device id is on neither; that can be after message \<CatchupDone\>, and omemo \<IdentityReady\> says when it is there.
- `device_label`: The label of one device: a peer device's verified against the identity key pinned for it ("" when it has none, the signature fails or no key is known yet); this device's own, the one set_device_label keeps (the client's name when none was set), whether or not OMEMO 2 is on.
- `device_list`: A peer's devices as known this connection.
- `forget_inactive`: Delete the keys, sessions and trust rows of every device of a JID that no device list names any more ("Clear inactive devices"); answers how many. Nothing is sent to the server, and this device is never one.
- `is_enabled`: Whether OMEMO is on for a chat: the user's choice when they made one (set_enabled), else on when the peer announces an OMEMO device (or has had one on record here) or its lists are still to come, and off when every list is known and empty (a contact without OMEMO, a gateway's transport JID), so a message to it goes out in the clear instead of failing. For a room's bare JID: whether the room is eligible (members-only and non-anonymous, see OmemoRoomStatus) and not switched off. chat_state says why.
- `mode`: The chat's OMEMO mode: legacy, modern or auto (see set_mode). Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: omemo mode (XEP-0384; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing. What it will do: pick, per chat, which OMEMO profiles are spoken -- legacy (OMEMO 0.3, eu.siacs.conversations.axolotl, for devices that have nothing else), modern (OMEMO 2, urn:xmpp:omemo:2 with XEP-0420 stanza content encryption, so reactions, markers and replies are encrypted too; a 0.3-only device is refused) or auto (the double envelope: sealed for both profiles as the peer's devices demand, the default). OmemoTrust.profiles and downgrade already say per device what is spoken.
- `own_devices`: Every identity our account has published, read from the server now: each device id on our OMEMO 0.3 or OMEMO 2 device list or with a bundle under either, and this device. Both versions whether or not OMEMO 2 is switched off (it is for now), so that what 0.9.9-alpha1 published can be seen and wiped. Fails when a device list or bundle node cannot be read (anything but its absence).
- `own_fingerprint`: Our own identity key fingerprint, hex; empty while the account has no OMEMO identity yet (see device_id and \<IdentityReady\>).
- `prepare_chat`: Warm a peer's device lists and bundles so the first encrypt is a cache hit.
- `pull`: Re-emit an OMEMO event (\<TrustList\>, \<Enabled\>, \<ChatState\>, \<BlindTrust\>, \<RoomStatus\>) for a late listener; `jid` is the chat's, or the room's for \<RoomStatus\>.
- `reset_sessions`: Re-key every device of a peer and answer how many.
- `room_status`: What OMEMO can do in a room: whether it can be used and why not, whether it is on, who a message is encrypted to, the version the last one went under and who stopped the last one that failed. An error for a JID that is no room JID.
- `set_auto_trust`: Turn automatic trust management (see auto_trust) on or off for the account (kept in its store). Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: omemo set_auto_trust (XEP-0450; reserved in the API at 0.9.9-alpha6)" and sends nothing. Until 2026-10-07 the module `autotrust`'s `set_enabled`.
- `set_blind_trust`: Turn Blind Trust Before Verification on or off.
- `set_device_label`: Name this device in the device list; empty goes back to the client's name. Only the OMEMO 2 list carries labels, so while OMEMO 2 is switched off (as it is for now) the label is kept in the account's settings and published nowhere.
- `set_enabled`: Turn OMEMO on or off for a chat, or for a room by its bare JID: the user's choice, kept, and always above the default. Switched on for a peer with no device, a send fails closed rather than going out in the clear. Turning it on for a room that is not eligible is an error naming the reasons (OmemoRoomStatus.reasons), and changes nothing; turning it off is always taken.
- `set_mode`: Choose the chat's OMEMO mode: legacy (OMEMO 0.3 only), modern (OMEMO 2 with XEP-0420, 0.3-only devices refused) or auto (both, as the peer's devices demand). Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: omemo set_mode (XEP-0384; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing. What it will do: pick, per chat, which OMEMO profiles are spoken -- legacy (OMEMO 0.3, eu.siacs.conversations.axolotl, for devices that have nothing else), modern (OMEMO 2, urn:xmpp:omemo:2 with XEP-0420 stanza content encryption, so reactions, markers and replies are encrypted too; a 0.3-only device is refused) or auto (the double envelope: sealed for both profiles as the peer's devices demand, the default). OmemoTrust.profiles and downgrade already say per device what is spoken.
- `trust`: Set a device's trust: undecided, trusted or untrusted.
- `trust_list`: Every device of a peer with its trust and fingerprints. For a room's bare JID, every device of every member (OmemoRoomStatus.members; our own devices are our account's list), each row's `jid` naming its member; trust is set per device with `trust` and the member's JID, as in a 1:1 chat.
- `wipe_own_device`: Wipe one of our published identities: take the device off our device list and delete its bundle, under one OMEMO version or both, OMEMO 2 included while it is switched off. Nothing is wiped on its own; this is the user's call (own_devices shows what there is). Read from the server first, so the reply comes once it has answered; refused, with nothing changed, while another wipe runs, before the identity exists, or for a device none of our lists names and with no bundle under the versions given. Wiping this device under OMEMO 0.3, the version it speaks, is a reinstall: its identity is replaced by a fresh one under a new device id, published at once (`renewed`, \<IdentityReady\>). Another client still running under a wiped id puts itself back when it next connects.
- `wipe_own_devices`: Wipe every identity our account has published under one OMEMO version or both (the default): each device on our lists or with a bundle is taken off them and its bundle deleted, as wipe_own_device does one. This device is kept under the version it speaks unless `include_self`, when it is renewed as wipe_own_device says; its OMEMO 2 publication, a version it does not speak while OMEMO 2 is switched off, goes like any other.

`OmemoChatState`: Whether a chat is encrypted with OMEMO and why (omemo chat_state, \<ChatState\>): what is_enabled answers, whether it is the user's choice, and what the peer (or the room) allows. `enabled`: What is_enabled answers: a message to the chat goes out encrypted. `explicit`: The user switched it (set_enabled); their choice always wins over the default and persists. `jid`: The chat's bare JID, or the room's. `peer_supports`: `yes`: the peer announces an OMEMO device, or has had one on record here (once seen with OMEMO a peer keeps the default on, so a withheld list cannot turn the chat to plaintext); `no`: every device list we speak is known and empty (no node, a server without PEP, a gateway's transport JID); `unknown`: a list is still to come (prepare_chat fetches them). For a room: `yes` when it is eligible (members-only, non-anonymous), `unknown` while it has not said, `no` otherwise. `reason`: Why, as one word: `explicit` (on, switched on by the user), `default` (on by default: the peer has OMEMO, or its lists are still to come and a send waits for them), `off_by_user`, `peer_unsupported` (off by default: the peer announces no OMEMO device), `room_not_eligible`, `unavailable` (this build has no OMEMO).

`OmemoMode`: Which OMEMO profiles a chat speaks (omemo set_mode; reserved at 0.9.9-alpha6): legacy is OMEMO 0.3 alone, modern OMEMO 2 with XEP-0420 alone, auto both as the peer's devices demand.

`OmemoOwnDevice`: One identity our account has published (omemo own_devices): a device id on one of our device lists, or with a bundle on the server, under either OMEMO version -- OMEMO 2's too, which tacky neither reads nor writes while it is switched off (as it is for now) but which 0.9.9-alpha1 published and wipe_own_device can remove. `bundles`: The versions it has a bundle (its public keys) published under, `legacy` and/or `v2`. `device`: The device id. `fingerprint`: Its identity key's fingerprint, lowercase hex, as trust_list shows it: this device's own, else the key of its OMEMO 0.3 bundle, else the key on record for it; empty when none is known (a device with an OMEMO 2 bundle alone and never met). `label`: The name the OMEMO 2 list gives it, as published and unverified; empty when it has none. `last_active`: When the device was last heard from on this device: the time of its latest message that decrypted here (trust_list's `last_active`), to within an hour; 0 when none has, and for this device. `lists`: Our device lists that name it, `legacy` and/or `v2`; empty for a bundle no list names any more. `this`: It is this device. Listed whatever the server holds of it. `trust`: This device's trust in it, as trust_list has it (`undecided`, `trusted`, `untrusted`, `compromised`); empty for this device and for one never met.

`OmemoRoomStatus`: What OMEMO can do in one room, and what it did last (omemo room_status, \<RoomStatus\>). A room can use OMEMO when it is members-only and non-anonymous (XEP-0384 §5.7): only then does the room tell us every reader's real JID. A message to it is encrypted to every device of every member and to our own devices, under one profile every member lists a device under, `v2` first; a member none of whose devices can be encrypted to stops the send (it fails closed, as Conversations does) rather than being left out of it. `eligible`: Whether the room can use OMEMO: `reasons` is empty. `enabled`: Whether messages to the room are encrypted: eligible, and not switched off (is_enabled with the room's JID answers the same). On by default, as a 1:1 chat is. `jid`: The room's bare JID. `member_list`: What the member list is made of: `complete` (the room's owner, admin and member lists, asked at the join, kept current by its presences and affiliation changes), `partial` (one or two of those lists refused: the members in them are missing unless seen in the room), `presence` (all refused: only the members seen in the room are known, and a member who never came in is not encrypted to), `pending` (being asked), `none` (not asked: not joined this connection, or not eligible). `members`: The bare JIDs a message is encrypted to besides our own devices: every owner, admin and member, sorted. Only the room's word makes someone a member; an occupant with no affiliation is never one. `profile`: The OMEMO version the last message went out under, `v2` or `legacy`; empty before one has. `reasons`: Why the room cannot use OMEMO, empty when it can: `unknown` (the room has not said what it is: never joined, or its disco#info unanswered), `not_members_only` (anyone may join, so the readers are not known), `anonymous` (the room does not give its occupants' real JIDs). From the room's disco#info this connection, else from what it said last time, so a message written to a private room before the join is encrypted and waits for the join. `unreachable`: The members who stopped the last send that failed closed (as \<MembersUnreachable\> told), empty once a message has gone out.

`OmemoUnreachableMember`: A member of a room a message could not be encrypted to, and why. `jid`: The member's bare JID. `reason`: `no_devices` (no OMEMO device on either device list), `no_common_profile` (its devices speak only OMEMO 0.3 while another member's speak only OMEMO 2, so no one version reaches the room), `no_usable_device` (its devices are untrusted, compromised, undecided with blind trust off or beside a verified one, or their keys could not be fetched: trust one, or fix what trust_list shows), `downgrade` (its devices are proven to speak OMEMO 2 and the room would have to go out under 0.3 because some member's OMEMO 2 keys are missing -- its own or another's -- while no member speaks only 0.3; such a device is not sent 0.3 in place of the OMEMO 2 keys a server may be withholding. Where a member speaks only 0.3 the room goes out under 0.3 to every member's devices, those proven to speak OMEMO 2 included, and this reason does not arise).

`OmemoTrust`: One device of a peer with its trust. Identity, pin and trust are the device's, one each whichever OMEMO version it speaks: a device on both is verified once. `active`: Listed in one of the peer's device lists as last fetched. `device`: The device id. `downgrade`: The device is proven to speak `v2` but its OMEMO 2 device list, as fetched, no longer names it (or names it with no bundle to be had and no session): tacky does not fall back to OMEMO 0.3 for it, so nothing reaches it until its OMEMO 2 keys are back. A server withholding them is the attack this refuses; show it as a warning. Always false while OMEMO 2 is switched off (as it is for now: tacky speaks OMEMO 0.3 alone), when such a device is written in 0.3 like any other. `fingerprint`: The identity key's fingerprint, lowercase hex; empty while no key has been seen. `jid`: The bare JID the device belongs to: the peer asked about, or for a room's list (trust_list with a room's JID) the member it is a device of. `label`: The device's own name for itself (an OMEMO 2 device list's label), when its signature verified; empty otherwise, and always empty while OMEMO 2 is switched off (as it is for now), since no OMEMO 2 list is read. `last_active`: When the device was last heard from: the time of its latest message that decrypted on this device (the server's or the archive's stamp when there is one we can vouch for, else when it arrived), to within an hour; 0 when none has. What a host shows as "last used". Our own other devices that go 90 days with none, and were seen no later than that, are taken off our device lists. `new_fingerprint`: The fingerprint of the key the device now claims when its identity key changed: a `compromised` device, or a `trusted` or `untrusted` one, which keeps its trust while the change waits for the user (what accept_identity would accept); empty otherwise. `profiles`: The OMEMO versions the device speaks, newest first: `v2` (urn:xmpp:omemo:2) and `legacy` (eu.siacs.conversations.axolotl, OMEMO 0.3). From its device lists this connection and, kept for good, from a bundle that verified or a message that decrypted under that version. A message goes out under `v2` when any device of the chat speaks it, so a device that speaks only `legacy` does not read such a chat. While OMEMO 2 is switched off (as it is for now: tacky speaks OMEMO 0.3 alone, both ways) this is `legacy` alone or empty, whatever the device was once proven to speak. `trust`: `undecided`, `trusted`, `untrusted`, or `compromised` (its identity key changed while it was undecided; only accept_identity clears it). `verified`: `trusted` because the user trusted this very key themselves (the trust picker, setting all, a scanned code), not by blind trust; false when the key changed since.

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
    omemo <MembersUnreachable> {acc: jid, jid?: jid, members?: [OmemoUnreachableMember]}
    omemo <RoomStatus> {acc: jid, jid?: jid, status?: OmemoRoomStatus}
    omemo <TrustChanged> {acc: jid, device?: int, jid?: jid, state?: string}
    omemo <TrustList> {acc: jid, jid?: jid, trustList?: [OmemoTrust]}
    omemo <TrustSynced> {acc: jid, device_ids: [int], jid: jid} reserved, not emitted yet

- `<BlindTrust>`: Blind trust was switched.
- `<ChatState>`: What chat_state answers for a chat changed: the user switched it, or a peer's device list changed the default (it arrived, or was found empty). Pullable.
- `<DecryptFailed>`: A message could not be decrypted, or was refused; the chat gets a row with `text` as its body in its place.
- `<Enabled>`: OMEMO was switched for a chat, or its default changed with the peer's device list (see chat_state); for a room, also when it became eligible or stopped being so (`value` is then what is_enabled answers).
- `<FingerprintChanged>`: A device's identity key changed.
- `<IdentityReady>`: A new OMEMO identity was made for the account: device_id and own_fingerprint answer it from now on. Sent once, when a new account (or one restored from a backup, which makes a new device) has read both of our own device lists; an identity kept in the store is there from the start and sends none.
- `<MembersUnreachable>`: A message to a room was not sent: these members have no device it could be encrypted to (the send fails closed; the row is failed with reason `encrypt`, and can be resent once they are reachable, or in the clear with OMEMO switched off for the room).
- `<RoomStatus>`: What room_status answers for a room changed: eligibility, the switch, the members, the version used, who stopped a send. Pullable.
- `<TrustChanged>`: A device's trust changed.
- `<TrustList>`: A peer's device list; with a room's JID, the list of all its members' devices (trust_list with the room's JID), sent whenever a member's changes.
- `<TrustSynced>`: Trust messages from an authenticated sender changed the trust of devices of one JID (automatic trust management, see auto_trust); trust_list has the new state. Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now. Until 2026-10-07 the module `autotrust`'s.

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

    AvatarMeta = {bytes: int, height: int, width: int, id?: string, type?: string, ...}

- `cancel`: Stop tracking avatar work tagged -tag.
- `data`: The avatar image bytes stored under a hash.
- `disable`: Stop showing our avatar: publish an empty metadata node.
- `inject`: Seed the avatar cache for a JID without a server round trip.
- `invisible`: The host no longer shows this JID; stop keeping its avatar fresh.
- `metadata`: The stored avatar metadata for a JID.
- `publish`: Publish our avatar from image bytes (XEP-0084, and the vCard mirror where needed). Since 1.0.0-beta2 a type other than image/png without png is refused (XEP-0084); the data items are published first, the PNG first, then one metadata item whose id is the PNG's SHA-1 with an info per rendition.
- `refresh`: Fetch a JID's avatar again, past the hash cache.
- `visible`: The host shows this JID; keep its avatar fresh and emit \<Update\> when it changes.

`AvatarMeta`: Stored avatar metadata.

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
- `publish`: Publish our nick over PEP.
- `set`: Set our nick in PEP, vcard-temp and the bookmarks.

Events:

    nick <Changed> {acc: jid, jid?: jid}

- `<Changed>`: A nick changed.

## vcard

vCard-temp: our name and photo, and other people's cards.

    vcard clear_name {acc: jid}                                 -> string
    vcard clear_photo {acc: jid}                                -> string
    vcard fetch {acc: jid, jid: jid}                            -> VcardCard
    vcard get {acc: jid}                                        -> VcardGetReply
    vcard nick {acc: jid}                                       -> string
    vcard set_fields {acc: jid, bday?: string, desc?: string, email?: [string], org?: string,
                      orgunit?: string, role?: string, tel?: [string], title?: string, url?: string}   -> VcardCard
    vcard set_name {acc: jid, family?: string, fn?: string, given?: string, nickname?: string} -> dict
    vcard set_nick {acc: jid, nick: string}                     -> string

    VcardCard = {bday?: string, desc?: string, email?: [string], family?: string, fn?: string,
                 given?: string, nickname?: string, org?: string, orgunit?: string, role?: string,
                 tel?: [string], title?: string, url?: string, ...}
    VcardGetReply = {bday?: string, desc?: string, email?: [string], family?: string,
                     fetched?: bool, fn?: string, given?: string, nickname?: string, org?: string,
                     orgunit?: string, role?: string, tel?: [string], title?: string, url?: string,
                     ...}

- `clear_name`: Clear the name fields of our vCard.
- `clear_photo`: Clear the photo of our vCard.
- `fetch`: Fetch a JID's vCard from the server and answer its common fields. Before 1.0.0-beta2 the reply was an undescribed dict of the four name fields; it is now VcardCard (email and tel are lists).
- `get`: Our own vCard's common fields: the name, email, tel, url, org, title, role, bday, desc.
- `nick`: The cached NICKNAME of our vCard.
- `set_fields`: Replace some of our vCard's common fields and publish it; every field not given, and every element not read here, is kept. Fetches the vCard first when it is not cached, so nothing on the server is lost; a refusal comes back as the error.
- `set_name`: Set the name fields of our vCard.
- `set_nick`: Set NICKNAME and republish our vCard.

Internal, the modules' own plumbing rather than an API: `set_photo`.

`VcardCard`: The common fields of a vCard (XEP-0054); every field is empty when the card lacks it. `bday`: BDAY, as the card has it (XEP-0054 asks for ISO 8601). `desc`: DESC, free text about the person. `email`: Every EMAIL's USERID, in order. `family`: N/FAMILY. `fn`: FN, the formatted name. `given`: N/GIVEN. `nickname`: NICKNAME. `org`: ORG/ORGNAME. `orgunit`: ORG/ORGUNIT. `role`: ROLE. `tel`: Every TEL's NUMBER, in order. `title`: TITLE. `url`: URL.

`VcardGetReply`: Our own vCard's common fields, as cached. `bday`: BDAY, as the card has it (XEP-0054 asks for ISO 8601). `desc`: DESC, free text about the person. `email`: Every EMAIL's USERID, in order. `family`: N/FAMILY. `fetched`: 0 until the server has answered this session. `fn`: FN, the formatted name. `given`: N/GIVEN. `nickname`: NICKNAME. `org`: ORG/ORGNAME. `orgunit`: ORG/ORGUNIT. `role`: ROLE. `tel`: Every TEL's NUMBER, in order. `title`: TITLE. `url`: URL.

Events:

    vcard <Update> {acc: jid}

- `<Update>`: A vCard changed.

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
    file request_direct {acc: jid, chat: jid, timestamp: timestamp_us} -> int
    file set_thumbnail {acc: jid, data: base64, height?: int, mime?: string, path?: string,
                        url?: string, width?: int}
    file slot {acc: jid, mime: string, name: string, personal: bool, size: int} -> string
    file transfer_done {body?: string, error?: string, id?: string, status?: string, url?: string}
    file transfer_progress {id?: string, received?: string, total?: int}
    file uncache {acc: jid, path?: string, url?: string}
    file upload {acc: jid, encrypt: bool, id: string, path: string, personal: bool} -> string

    FileDescribeReply = {downloaded?: bool, encrypted?: bool, hash?: string, localpath?: string,
                         verified?: bool, ...}
    FileThumbnail = {data?: base64, height?: int, mime?: string, width?: int}

- `accept`: Accept a direct file offer (JINGLE-FT.md §3.3).
- `cancel`: Stop a download or a direct transfer.
- `decline`: Decline a direct file offer.
- `describe`: What is on disk for a source, without transferring anything.
- `download`: Fetch a source to disk and answer the local path; empty on failure.
- `export`: Write a source's plaintext to a path the user chose.
- `get_thumbnail`: The thumbnail a host kept for a source with `set_thumbnail`, from the account's store; `data` is empty when none is kept. Reading one marks it used, so the cap drops it last.
- `keep`: Copy one of our transient URLs into the personal storage and answer the new URL.
- `plain_copy`: A plaintext scratch copy of a source, for an external application.
- `read`: Plaintext bytes of a source on disk, from -offset for -length.
- `request_direct`: Ask the device that offered a message's file directly for it again (XEP-0234 §5, senders=responder), once the transfer of that offer ended without the file (declined, cancelled, failed or expired). The rest of the file is asked for when its start was kept from the failed transfer (XEP-0234 §6 ranges), and the whole file is verified against the hashes it was offered with. Its progress and end are `file <Update>` events like an offer's, with -message the row's timestamp. Refused with an error when the row is not a direct offer still without its file, when its offer named no hash this build computes or was under JET (neither is remembered), when a transfer of it is in progress, and when the offering device is not online or offers no transport we can use. The device serves only a file it sent to this same account, still at its path and with the same bytes, and ends the session with \<file-not-available/\> otherwise (the transfer then fails `cancelled`).
- `set_thumbnail`: Keep a thumbnail the host drew from a source, so that rendering the chat again (this run or the next) needs neither the original's decode nor its download. Kept in the account's store, encrypted at rest with it, at most 256 KiB each and 64 MiB per account, the least recently used dropped first; `uncache` drops it with the file. Replaces one kept before.
- `slot`: An upload slot for a caller that does the PUT itself. A refused slot is an error whose text says why: `slot refused: CONDITION` with the service's stanza error condition (`unknown` when it names none), and for XEP-0363's \<file-too-large/\> `slot refused: file-too-large max-file-size=N` when the service states its limit; `slot refused: not an https URL` for a slot that is not https. `message upload_slot` answers the same texts.
- `transfer_done`: The host finished a `file <Transfer>` (the host transfer backend). Tcl: the transfer object's `done` method (the taco drops the `transfer_`). No -acc: the taco routes it to its transfer object (`_routeToClient`).
- `transfer_progress`: Progress of a `file <Transfer>` the host is moving (the host transfer backend). Tcl: the transfer object's `progress` method (the taco drops the `transfer_`). No -acc: the taco routes it to its transfer object (`_routeToClient`).
- `uncache`: Drop a downloaded source and everything cached for it, its kept thumbnail included.
- `upload`: Upload a file through an HTTP upload slot and answer the GET URL; empty on failure.

Internal, the modules' own plumbing rather than an API: `p2p_land`, `p2p_open`, `services`.

`FileDescribeReply`: A reply or event object; fields not listed arrive as strings. `encrypted`: Whether the file is on disk as ciphertext: by default every OMEMO (XEP-0454 aesgcm://) download and direct JET file is kept so, under its own key, and decrypted in memory only when `file read` (or export, plain_copy) asks for it; `localpath` is then ''. With the installation setting `keep_attachments_decrypted` at 1 they are decrypted once when they land and are plaintext with their path, and turning it on or off decrypts or seals the files already on disk. A plain download is plaintext with its path either way. `verified`: Whether the bytes on disk were checked when they were kept, as `Attachment.verified` defines it; false when nothing is on disk.

`FileThumbnail`: A thumbnail kept with `file set_thumbnail`. `data`: The image's bytes; empty when none is kept. `height`: The original's height in pixels, as the host gave it; 0 when not given. `mime`: The image's type; empty when none is kept. `width`: The original's width in pixels, as the host gave it; 0 when not given.

Events:

    file <Transfer> {acc: jid, headers?: {string: string}, max_bytes?: int, timeout_ms?: int}
    file <TransferCancel> {acc: jid, id?: string}
    file <Update> {acc: jid, direction?: string, encrypted?: bool, error?: string, id?: int,
                   loaded?: int, localpath?: string, message?: int, peer?: string, state?: string,
                   total?: int, transport?: string, url?: string, verified?: bool}

- `<Transfer>`: The host backend: move these bytes.
- `<TransferCancel>`: The host backend: stop this transfer.
- `<Update>`: A download, upload or direct transfer progressed or finished.

## transfer

The taco's HTTP transfer object; hosts answer its `file <Transfer>` through `file transfer_progress/transfer_done`.

Internal, the modules' own plumbing rather than an API: `done`, `progress`, `request`.

## http

The HTTP a host asks Tacky to make -- uploads, downloads and plain requests -- over lib/tackyhttp and rustls, with the account's or the installation's certificate answers and Tacky's redirect rules (TRANSFER.md §8, §10). Every host but the browser tab: its worker has no sockets, and the page keeps its own fetch.

    http cancel {id: string}
    http download {id: string, url: string, acc?: jid, auto?: bool, from?: jid,
                   headers?: {string: string}, max_bytes?: int, path?: string, timeout_ms?: int}   -> HttpDownloadReply
    http request {method: string, url: string, acc?: jid, body?: string, headers?: {string: string},
                  id?: string, timeout_ms?: int, type?: string}   -> HttpRequestReply
    http upload {id: string, url: string, acc?: jid, data?: base64, headers?: {string: string},
                 method?: string, path?: string, timeout_ms?: int, type?: string}   -> HttpUploadReply

    HttpDownloadReply = {data: base64, path: string, size: int, status: int, url: string, ...}
    HttpRequestReply = {body: string, status: int, url?: string, ...}
    HttpUploadReply = {body: string, status: int, url: string, ...}

- `cancel`: Stop the upload, download or request with this id: its request answers with the error `cancelled`.
- `download`: Fetch a URL to a file or into the answer, with progress (`http <Progress>`), a size cap and cancel, and answer {status size url path data}. A status outside 2xx keeps nothing: the answer says the status and `size` is 0. Anything that did not complete is an error frame with the reason (`too large`, `cancelled`, `stalled`, `timeout`, `redirect refused: URL`, `autofetch refused: ...`, a TLS or network error), and nothing is left at `path`.
- `request`: Make one HTTP request with a text body and answer {status body url}: any completed exchange, any status. The answer's body is text, a mebibyte at most. Anything that did not complete (no route, TLS, the deadline, a cancel) is an error frame with the reason. Redirects are followed ten deep, never from https to http.
- `upload`: Send a file or bytes with PUT or POST, with progress (`http <Progress>`), and answer {status body url}: any completed exchange, any status. A redirect is followed only within the URL's origin. Anything that did not complete is an error frame with the reason (`cancelled`, `stalled`, `timeout`, `redirect refused: URL`, a TLS or network error).

`HttpDownloadReply`: The answer to `http download`. `data`: The body, when no `path` was named and the status is 2xx; else empty. `path`: Where the body was written: the `path` asked for, when the status is 2xx; else empty. `size`: The body's size in bytes; 0 for a status outside 2xx. `status`: The HTTP status. `url`: The URL that answered: the request's, or the last redirect's.

`HttpRequestReply`: The answer to `http request`. `body`: The response body as text, a mebibyte at most. `status`: The HTTP status. `url`: The URL that answered: the request's, or the last redirect's.

`HttpUploadReply`: The answer to `http upload`. `body`: The response body as text (a POST's answer); often empty. `status`: The HTTP status: XEP-0363 wants 200 or 201. `url`: The URL that answered.

Events:

    http <Progress> {id: string, loaded: int, total: int}

- `<Progress>`: Bytes moved by an `http upload` or `http download`, a few times a second at most and once at the end.

## calls

One-to-one Jingle audio and video calls, and the page-side media bridge the browser uses.

    calls accept {acc: jid, sid: string}                        -> string
    calls data_low {acc: jid, sid: string}                      -> string
    calls data_message {acc: jid, b64: base64, sid: string}     -> string
    calls data_state {acc: jid, sid: string, state: string}     -> string
    calls hangup {acc: jid, sid: string, reason?: string}       -> string
    calls hide {acc: jid, chat: jid, timestamp: timestamp_us}   -> string
    calls history {acc: jid, before?: timestamp_us, limit?: int} -> [Message]
    calls list {acc: jid}                                       -> [CallRow]
    calls local_candidate {acc: jid, candidate: string, mid: string, sid: string} -> string
    calls local_description {acc: jid, sdp: string, sid: string, type: string} -> string
    calls media_failed {acc: jid, reason: string, sid: string}  -> string
    calls media_state {acc: jid, sid: string, state: string}    -> string
    calls reject {acc: jid, sid: string, reason?: string}       -> string
    calls set_devices {acc: jid, sid: string, input?: string, output?: string} -> string
    calls set_hold {acc: jid, on: bool, sid: string}            -> string
    calls set_mute {acc: jid, on: bool, sid: string, media?: string} -> string
    calls set_screen_share {acc: jid, enabled: bool, sid: string} -> string
    calls set_video {acc: jid, on: bool, sid: string}           -> string
    calls start {acc: jid, to: jid, video?: bool}               -> string
    calls status {acc: jid}                                     -> CallsStatus

    CallRow = {audio_muted: bool, held: bool, peer_audio_muted: bool, peer_held: bool,
               peer_ringing: bool, peer_video_muted: bool, video_local: bool, video_muted: bool,
               video_remote: bool, category?: ContentCategory, encryption?: string, group?: jid,
               omemo_trust?: string, peer?: string, sas?: [int], sas_emoji?: [string],
               sas_names?: [string], sid?: string, state?: string, ...}
    ContentCategory = "camera" | "screen"
    CallsStatus = {backends: {string: string}, media: MediaStatus}
    MediaStatus = {backend: string, fallback: bool, reason: string, requested: string}
    IceServer = {credential: string, urls: string, username: string, ...}

- `accept`: Answer an incoming call.
- `data_low`: The page's data channel drained below its low-water mark (the remote media backend).
- `data_message`: A data channel message the page received, base64.
- `data_state`: The page's data channel opened, closed or failed.
- `hangup`: End a call, ours or in progress.
- `hide`: Hide a call row from the chat's history.
- `history`: The account's logged calls, newest first, as message rows.
- `list`: Every call in flight.
- `local_candidate`: A local ICE candidate from the page's peer connection (the remote media backend).
- `local_description`: The page's local SDP description (the remote media backend).
- `media_failed`: The page could not set up the media for a call.
- `media_state`: The page's peer connection state (RTCPeerConnectionState).
- `reject`: Decline an incoming call.
- `set_devices`: Move a live call to another microphone or speaker.
- `set_hold`: Put a call on hold or take it off (XEP-0167 session-info \<hold/\>, \<unhold/\>): held, we neither send nor listen, and the peer is told. Needs the Jingle session to exist (after the session-initiate); an error before that or for a call that is not live. The host and remote backends leave muting their own tracks to the host.
- `set_mute`: Stop or resume sending audio, video or both on a call (XEP-0167 session-info \<mute/\>, \<unmute/\>, naming the contents of that medium, or unnamed for both), and tell the peer. The mic goes to zero gain and the camera stops where the backend owns them. Needs the Jingle session to exist; an error before that, for a call that is not live, or for a medium the call does not carry.
- `set_screen_share`: Share the screen on a live video call instead of the camera, or go back to the camera: the video content is marked with its XEP-0507 category (screen or camera) so the peer lays it out as a screen; \<ScreenShare\> reports either side's change. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: calls set_screen_share (XEP-0507; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `set_video`: Turn the local camera on or off on a live video call; off is set_mute's video half, so the peer is told \<mute/\> for the video content once the session exists.
- `start`: Call a contact and answer the new call's session id.
- `status`: What calls run on: the media status and every media backend in the build.

Internal, the modules' own plumbing rather than an API: `apply_preferred_camera`, `apply_preferred_device`, `apply_volume`.

`CallRow`: A call in flight. `audio_muted`: We muted our audio (set_mute). `category`: What the peer's video shows (XEP-0507): `camera`, or `screen` while it shares its screen; absent on a call without video. Reserved at 0.9.9-alpha6: never set yet. `encryption`: `none`, or `omemo` once the peer's DTLS fingerprint was opened with OMEMO. `group`: For one leg of a group call (see `groupcall`) the call's room; `""` for a one-to-one call. A leg never rings: it has no \<Outgoing\> or \<Incoming\>, and its \<Active\>, \<Ended\>, \<Failed\>, \<Warning\>, \<VideoTrack\>, \<VideoPreview\> and \<VideoEnded\> are the group call's, by the sid `groupcall <PeerJoined>` gave. Leave legs out of one-to-one call screens. `held`: We put the call on hold (set_hold). `omemo_trust`: The sealing device's trust (`undecided|trusted|...`) when `encryption` is `omemo`. `peer`: Bare, as the events report it. `peer_audio_muted`: The peer muted its audio (\<PeerState\>). `peer_held`: The peer has us on hold (\<PeerState\>). `peer_video_muted`: The peer muted its video (\<PeerState\>). `sas`: The short authentication string once both DTLS fingerprints are known (calls.tcl, "The SAS"): seven indices into the SAS emoji, and the emoji and names they stand for, in order. `state`: `proposed|ringing|proceeded|new|connecting|active`; nothing terminal is ever listed. `video_muted`: We muted our video (set_mute, set_video off).

`ContentCategory`: What a call's video shows (XEP-0507 Jingle Content Category): `camera` or `screen`. Reserved at 0.9.9-alpha6; nothing sets it yet.

`CallsStatus`: What calls run on (calls status). `backends`: media backends: name -\> open, available or loadable.

`MediaStatus`: Which media backend runs (media status). `backend`: The backend open, "" when none opened. `fallback`: Always 0: one native backend per build, and a backend that will not open is an error, never a switch to another (webrtc and datachannel were each other's fallback until 2026-10-05). Kept so a host that reads it still finds it. `reason`: Why the backend would not initialise, "" when it did. `requested`: The backend -media-backend named: webrtc, datachannel, host, remote or auto (whichever of webrtc and datachannel this build carries; `backend` says which opened). The old names (its first name, another-rtc and rtc) are reported as datachannel, which they are read as.

`IceServer`: A STUN/TURN server.

Events:

    calls <Active> {acc: jid, sid?: string}
    calls <Encryption> {acc: jid, device?: int, encryption?: string, fingerprint?: string,
                        sid?: string, trust?: string}
    calls <Ended> {acc: jid, duration_ms?: int, video?: bool}
    calls <Failed> {acc: jid, duration_ms?: int, reason?: string, video?: bool}
    calls <Incoming> {acc: jid, from?: jid, sid?: string, video?: bool}
    calls <MediaData> {acc: jid, b64?: string}                  dynamic
    calls <MediaOpen> {acc: jid, data?: bool, ice_servers?: [IceServer], participant?: jid,
                       room?: jid, video?: bool}   dynamic
    calls <MediaPreviewClose> {acc: jid, preview: string, participant?: string, room?: jid} dynamic
    calls <MediaPreviewOpen> {acc: jid, preview: string, participant?: string, room?: jid} dynamic
    calls <Outgoing> {acc: jid, sid?: string, to?: jid}
    calls <PeerState> {acc: jid, audio_muted: bool, held: bool, sid: string, video_muted: bool}
    calls <Ringing> {acc: jid, sid?: string}
    calls <ScreenShare> {acc: jid, enabled: bool, jid: jid, sid: string} reserved, not emitted yet
    calls <Security> {acc: jid, device?: int, dtls_local?: string, dtls_remote?: string,
                      encryption?: string, fingerprint?: string, sas?: [int], sas_emoji?: [string],
                      sas_names?: [string], sid?: string, trust?: string}
    calls <VideoEnded> {acc: jid, mid?: string, sid?: string}
    calls <VideoPreview> {acc: jid, direction?: string, sid?: string}
    calls <VideoTrack> {acc: jid, direction?: string, mid?: string, sid?: string}
    calls <Warning> {acc: jid, reason?: string, sid?: string}

- `<Active>`: A call connected.
- `<Encryption>`: A call's encryption was established.
- `<Ended>`: A call ended.
- `<Failed>`: A call failed.
- `<Incoming>`: A call is ringing here.
- `<MediaData>`: Data channel bytes for the page (the remote media backend).
- `<MediaOpen>`: The page should open its peer connection (the remote media backend).
- `<MediaPreviewClose>`: The page should stop showing the self-view it opened under `preview` and let go of the camera once no preview or call holds it (the remote media backend, tacky::media closePreview). Nothing is answered.
- `<MediaPreviewOpen>`: The page should show the camera as a self-view under `preview`, with no peer connection (a group call's own tile, which outlives every leg), until \<MediaPreviewClose\> with that name (the remote media backend, tacky::media openPreview). It is the one camera every call's sender also uses (a clone of its track each), so a call ending does not stop it; the page picks the camera. Nothing is answered: the page renders the self-view and shows a camera that will not open itself. An open for a name already open is not sent again.
- `<Outgoing>`: Our call is out.
- `<PeerState>`: The peer put the call on hold or took it off, or muted or unmuted its audio or video (XEP-0167 session-info; \<active/\> clears all three). Carries the whole state after the change.
- `<Ringing>`: The peer's device is ringing.
- `<ScreenShare>`: A side of a call started or stopped sharing its screen (XEP-0507 content category screen or camera). Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.
- `<Security>`: A call's security: fingerprints and the SAS words.
- `<VideoEnded>`: A video track ended.
- `<VideoPreview>`: The local preview started.
- `<VideoTrack>`: A video track started.
- `<Warning>`: Something about a call the user should know.

## groupcall

Group calls (XEP-0272 Muji, XEP-0482 call invites): a call is a MUC room -- a room of its own for a call started here (hosted), or a group chat for one started in it (in-room) -- and every participant holds one Jingle session (a `calls` leg) with every other: a mesh. This module decides who calls whom and when; the media of each leg is the calls module's.

    groupcall decline {acc: jid, chat: jid, timestamp: timestamp_us} -> string
    groupcall in_call {acc: jid, jid: jid}                      -> bool
    groupcall invite {acc: jid, jid: jid, to: jid}              -> string
    groupcall join {acc: jid, chat?: jid, id?: string, jid?: jid, timestamp?: timestamp_us,
                    video?: bool}   -> string
    groupcall leave {acc: jid, jid: jid}                        -> string
    groupcall list {acc: jid}                                   -> [GroupcallCall]
    groupcall participants {acc: jid, jid: jid}                 -> [GroupcallParticipant]
    groupcall set_video {acc: jid, jid: jid, on: bool}          -> string
    groupcall start {acc: jid, chat: jid, video?: bool}         -> string
    groupcall status {acc: jid, jid: jid}                       -> GroupcallStatus

    GroupcallCall = {count: int, hosted: bool, jid: jid, mode: string, video: bool, chat?: jid,
                     preview?: GroupcallPreview, ...}
    GroupcallPreview = {id?: string, name?: string, ...}
    GroupcallParticipant = {audio: bool, nick: string, preparing: bool, state: string, video: bool,
                            jid?: jid, sid?: string, ...}
    GroupcallStatus = {active: bool, count: int, joined: bool, mode: string, ...}

- `decline`: Turn down a stored call invite: the chat hears an XEP-0482 reject, the row reads `declined`. Does nothing for a row that is not a pending call invite.
- `in_call`: Whether we are in (or joining) the room's call.
- `invite`: Invite someone to a call (XEP-0482, a message to their bare JID; a courtesy, not a ring). For a hosted call they are first made a member of its room, which only works while we may (we started it).
- `join`: Join a group call: one held in a group chat we are in (`jid` the room), a hosted call's room (`jid`, entered hidden under a random nick of this device's), or the call a stored `call_invite` message points at (`chat` and `timestamp`, which also settle that row and answer the inviter's chat with an XEP-0482 accept). We announce \<preparing/\>, then the payload types the room agrees on, and set up one session with every participant: \<Joined\>, \<PeerJoined\> per participant. A failure is \<Left\> with the reason (not on the guest list, the call has ended, not connected, ...). An error when neither `jid` nor a call invite at `chat`/`timestamp` names a call. Joining a call we are in or entering does nothing.
- `leave`: Leave a call: our room presence loses its \<muji/\> first (XEP-0272 §4), then every leg is hung up; a hosted call's room is left and its chat told (XEP-0482 left, or retract for a call we started that nobody came to). \<Left\> reason `left`. Leaving while still entering stops there.
- `list`: Every call we are in (past preparing).
- `participants`: Every occupant announcing the room's call, with our leg to each.
- `set_video`: Turn our camera off or on in every leg of the call (the peers hear a \<mute/\>). Video is set up at join; this does not add it to a call joined without.
- `start`: Start a group call from a chat: a room of its own is made for it (members-only, real JIDs shown, not persistent, not public; on the chat's own MUC service, else ours), everyone in the chat is admitted as a member, an XEP-0482 invite is posted to the chat, and we join it as `join` does: \<Started\>, then \<Joined\>. \<StartFailed\> when no room could be made, or when offline. If the chat's newest call invite points at a room that is still there (asked with disco#info), that call is joined instead, with no \<Started\>.
- `status`: The room's call: whether anyone is in it, whether we are, and how many.

Internal, the modules' own plumbing rather than an API: `apply_preferred_camera`.

`GroupcallCall`: A group call we are in. `chat`: The chat the call belongs to: the chat a hosted call was started from or invited in (bare, no `?join`), or the room itself for a call held in a group chat; `""` when unknown. `count`: Participants announcing the call, us included. `hosted`: The call has a room of its own (made for it, hidden from the chat list), rather than being held in a group chat. `jid`: The call's room: the id every groupcall method and event uses. `mode`: `mesh`. `preview`: Our self-view for the whole call, empty until it is up or without the backend's `preview` capability (then each leg's `calls <VideoPreview>` is the self-view). `video`: We joined with video.

`GroupcallPreview`: The whole call's self-view: a video channel, as `calls <VideoPreview>` names one; empty when there is none. `id`: A host-rendered channel's id (the host backend: the preview's name, as `media <HostCommand> openPreview` gave it). `name`: A frame stream's name (a backend writing rtc-mv streams).

`GroupcallParticipant`: One occupant announcing the call in its room presence (XEP-0272 \<muji/\>). `audio`: They announced an audio content. `jid`: Their real full JID as the room shows it; `""` in a room that hides it, and then no session can be made with them. `nick`: Their nick in the call's room. `preparing`: They are still preparing (\<preparing/\>), not yet announced. `sid`: The calls sid of our leg with them; `""` when there is none (yet). `state`: `none` (we are not in the call), `expected` (no leg yet, or it ended), the leg's `calls` state (`proceeded`, `new`, `connecting`, `active`), or `ended`. `video`: They announced a video content.

`GroupcallStatus`: A room's group call as we see it, in it or not. `active`: Someone is in the call (count \> 0). `count`: Occupants announcing the call (not merely preparing), us included. `joined`: We are in it and have announced ourselves (past preparing). `mode`: How the media flows: `mesh` (one session per pair of participants), the only mode.

Events:

    groupcall <Changed> {acc: jid, active: bool, count: int, jid: jid, joined: bool, chat?: jid}
    groupcall <Invited> {acc: jid, chat: jid, from: jid, jid: jid, timestamp: timestamp_us,
                         video: bool}
    groupcall <Joined> {acc: jid, jid: jid, chat?: jid}
    groupcall <Left> {acc: jid, jid: jid, reason: string, chat?: jid}
    groupcall <PeerJoined> {acc: jid, jid: jid, nick: string, peer: jid, sid: string, video: bool}
    groupcall <PeerLeft> {acc: jid, jid: jid, nick: string, peer: jid, reason: string, sid: string}
    groupcall <StartFailed> {acc: jid, chat: jid, reason: string}
    groupcall <Started> {acc: jid, chat: jid, jid: jid}
    groupcall <VideoPreview> {acc: jid, jid: jid, chat?: jid, id?: string, name?: string}
    groupcall <Warning> {acc: jid, jid: jid, reason: string}

- `<Changed>`: A room's call changed: someone came, went or finished preparing. Room-level, for every room we are in, in the call or not: what a "call in progress, join" banner watches.
- `<Invited>`: Someone else's call invite just arrived, live (never for our own, for room history or for the archive): the moment to ring. The `call_invite` message stored at `chat`/`timestamp` is the lasting record; answer it with `join` or `decline`.
- `<Joined>`: We are in the call: our presence announces it, and legs to everyone already in are on their way.
- `<Left>`: We are out of the call, or never got in: also after a join that failed, so a host showing "joining" always hears the end.
- `<PeerJoined>`: A leg to a participant exists: the sid every per-leg `calls` event of theirs carries.
- `<PeerLeft>`: A participant's leg is gone.
- `<StartFailed>`: `start` could not make a room for the call; nothing was joined.
- `<Started>`: A call `start` made is up: its room exists and we are entering it.
- `<VideoPreview>`: Our self-view for the whole call is up (a backend with the `preview` capability): it runs while we are alone in the call and outlives every leg. Without the capability each leg's `calls <VideoPreview>` is the self-view.
- `<Warning>`: Something about the call the user should know; the call goes on.

## media

The media backend calls run on (webrtc, datachannel, host or remote, one per process; taco_type's -media-backend also takes auto) and the host backend's event channel.

    media backend {}                                            -> string
    media backends {}                                           -> {string: string}
    media capabilities {}                                       -> {string: bool}
    media host_event {pc: string, type: string}                 -> string
    media list {}                                               -> [string]
    media status {}                                             -> MediaStatus

- `backend`: The media backend's name.
- `backends`: Every media backend compiled into this build and how far along it is: open, available (registered) or loadable (in the build, registered once its library is loaded).
- `capabilities`: What the media backend can do, flag to bool.
- `host_event`: An event from the host's own media stack (the host backend).
- `list`: The media backends this build offers.
- `status`: The media backend open, the one asked for (auto, when the build picked it) and why it would not open; fallback is always 0.

Events:

    media <HostCommand> {iceServers?: [string], inputVolume?: double, on?: bool,
                         outputVolume?: double, volume?: double}

- `<HostCommand>`: A command for the host's media stack (the host backend).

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
    push set_target {acc: jid, node: string, options?: dict, serviceJid?: jid} -> string
    push supported {acc: jid}                                   -> string

    PushEnvelope = {account: jid, kind: string, v: int, archive_id?: string, chat?: string,
                    count?: int, id?: string, media?: [string], name?: string, nick?: string, ...}

- `decrypt_envelope`: Open one apushEncrypted push envelope with this account's key and answer the summary in it. An envelope that does not open (not ours, forged, malformed) or whose summary is no JSON object with a kind is an error. Until 2026-10-07 the envelope was fpush's (label anotherim-fpush-encrypted-v1) and the reply its XML element (kind form\|call\|other, ns, attrs, fields, xml).
- `disable`: Send a XEP-0357 disable now.
- `enable`: Send a XEP-0357 enable now. Before 1.0.0-beta2 -node was optional and an enable without it went out node-less, which XEP-0357 does not allow.
- `remove_target`: Withdraw a declared push target.
- `set_target`: Declare a push target this device wants registered, persistently. Answers "" once the target is persisted (a tackymethod since 0.18.0-alpha1; before, a request sent with a token was answered only on an error).
- `supported`: Whether the server supports XEP-0357.

Internal, the modules' own plumbing rather than an API: `encryption_public_key_base64`, `targets`.

`PushEnvelope`: The summary sealed in an apush envelope (`push decrypt_envelope`), as anotherim-server's mod_apush writes it. `account`: The account the push is for. `archive_id`: A message: its archive id (XEP-0359 stanza-id), when it has one. `chat`: A message or a call: the chat, a bare JID, or room@service/nick for a room's private message. `count`: A message: how many from this chat the user was told of since they last wrote or read there. `id`: A message: its id; a call: the XEP-0353 session id. `kind`: `message`, `call` or `wake` (the server's keepalive, nothing to show). `media`: A call: `audio`, `video`. `name`: The user's roster name for the contact, else the sender's nick (XEP-0172); a room's name in the user's bookmarks. `nick`: A room's message: the occupant's nick. `v`: The summary's version, 2.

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
- `<MethodError>`: A method failed and the request had no -onerror.

## adhoc

XEP-0050 ad-hoc commands on any entity: list them and run one, stage by stage.

    adhoc execute {acc: jid, jid: jid, node: string, action?: string, form?: dict,
                   sessionid?: string, values?: dict}   -> AdhocStage
    adhoc list {acc: jid, jid: jid}                             -> [dict]

    AdhocStage = {actions?: [string], form?: DataForm, media?: {string: AdhocStageMedia},
                  notes?: [dict], ...}
    AdhocStageMedia = {data?: string, type?: string, ...}

- `execute`: Run one stage of an ad-hoc command and answer the next stage (form, notes, actions, and default: the action execute stands for, next when the service names none). With form, the filled form is checked first: a required field left empty, a bad boolean or several values for a single-valued field is an error and nothing is sent.
- `list`: The ad-hoc commands an entity offers.

`AdhocStage`: One stage of an ad-hoc command.

`AdhocStageMedia`: A reply or event object; fields not listed arrive as strings.

## author

The display names of a chat's authors, as the store resolves them.

    author get {acc: jid, chat: jid}                            -> dict

- `get`: Every author of a chat as from_jid to display name.

Events:

    author <Changed> {acc: jid, chat?: jid, from?: jid, name?: string}

- `<Changed>`: An author's display name in a chat changed.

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

    Bookmark = {autojoin: bool, jid: jid, name?: string, nick?: string, pinned?: bool, ...}

- `autojoin`: Whether a bookmarked room is set to autojoin.
- `compat`: Whether the server keeps these bookmarks in step with XEP-0048's (urn:xmpp:bookmarks:1#compat on the account). `unknown` until the account's disco#info has answered this session, then `supported` or `unsupported`.
- `default_nick`: The default nickname for new bookmarks; with -nick, set it.
- `force_join`: Join a bookmarked room again with its stored nick and password, leaving autojoin as it is.
- `get`: Every bookmark from the store, with its room state.
- `get_notification`: A room's XEP-0492 notification setting as a client of one disco identity applies it: always, on-mention, never or unspecified. Before 1.0.0-beta2 category and type defaulted to the room's identity, conference/text, which is not what XEP-0492's selectors name.
- `item`: Add or update a bookmark; options left out keep their stored value.
- `leave`: Leave a room and turn its autojoin off.
- `nick`: Change our nickname in a room and in its bookmark.
- `pin`: Pin or unpin a room in its XEP-0402 bookmark (XEP-0469 Bookmark Pinning), so it is pinned on every device of the account; Bookmark.pinned carries it. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: bookmarks pin (XEP-0469; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `remove`: Remove a bookmark, leaving the room first unless -leave 0.
- `request`: Fetch the bookmarks from the server again.
- `set_nick_all`: Change the nickname on every bookmark, and in the joined rooms.
- `set_notification`: Set a room's XEP-0492 notification setting, for every client or for one disco identity, and republish the bookmark. Before 1.0.0-beta2 a set with no category wrote a conference/text-scoped setting, which no conforming client applies; it now writes the unscoped one, and a conference/text setting already stored is read as the unscoped one (below a real one) and replaced by the next unscoped set, so a room muted before stays muted. Other clients' settings and \<advanced/\> are kept.
- `storage`: Where the account's bookmarks are kept: `pep` (XEP-0402) or `legacy` (XEP-0048 in XEP-0049 private XML storage, for a server without PEP bookmarks). `unknown` until the account's server has answered its disco#info once; then chosen again at every connect (XEP-0402's #compat or #compat-pep, XEP-0411's conversion, or PEP with publish-options is `pep`, anything less `legacy`) and kept across restarts. The rows, events and methods are the same in both.

`Bookmark`: One bookmark. `pinned`: Whether the room is pinned in its XEP-0402 bookmark (XEP-0469 Bookmark Pinning, set with bookmarks pin), so on every device of the account. Reserved at 0.9.9-alpha6: never set yet; the chat list's own pin (ChatEntry.pinned, chatlist pin) is this device's alone.

Events:

    bookmarks <Changed> {acc: jid, action?: string, jid?: jid}
    bookmarks <RoomState> {acc: jid, jid?: jid, reason?: string, state?: string}

- `<Changed>`: A bookmark was added, updated or removed.
- `<RoomState>`: A bookmarked room's join state changed.

## captcha

XEP-0158 CAPTCHA challenges that arrive in a message (a room on a join, a server holding a stanza): the host is told, draws the form and answers. A challenge is kept in memory for 15 minutes, at most 16 at once, and belongs to the stream it came on.

    captcha answer {acc: jid, id: string, values: dict}         -> string
    captcha cancel {acc: jid, id: string}

- `answer`: Answer a challenge: its form, filled with the values (the hidden fields ride along), goes to the challenger as an IQ set. The reply is empty when the challenger accepts; a refusal (not-acceptable: a wrong answer) is an error with its text, and the challenge is spent either way. A required field left empty is an error, nothing is sent, and the challenge stays.
- `cancel`: Forget a challenge without answering it; nothing is sent, and the challenger's own timeout ends it there.

Events:

    captcha <Challenge> {about: string, acc: jid, form: DataForm, from: jid, id: string,
                         known: bool, media: {string: AdhocStageMedia}, text: string}

- `<Challenge>`: Someone asks us to solve a CAPTCHA. Only a message whose form is FORM_TYPE urn:xmpp:captcha and whose challenge field repeats the message's id is one; a carbon is not.

## chatsync

The PEP store behind `chats`; `chats` is the face hosts call.

Internal, the modules' own plumbing rather than an API: `draft`, `drafts`, `mute`, `pin_message`, `pinned_messages`, `unmute`, `unpin_message`.

## clients

XEP-0494 Client Access Management: the clients that signed in to the account or hold a grant to it, and revoking one. Asked in urn:xmpp:cam:0, and again in Prosody's xmpp:prosody.im/protocol/manage-clients when the server has no such service; neither advertises a disco feature.

    clients list {acc: jid}                                     -> [Client]
    clients revoke {acc: jid, id: string}                       -> string

    Client = {auth: [string], connected: bool, id: string, type: string, device?: string,
              first_seen?: string, last_seen?: string, permission?: string, software?: string,
              uri?: string, ...}

- `list`: The account's clients, as the server lists them. An error answer, or a server that speaks neither namespace, is the error.
- `revoke`: Revoke a client's access: end its sessions and drop its grant and FAST tokens. "" on success. A client that signed in with the password cannot be revoked (\<password-reset-required/\>): the error says so, and that only a password change (`account change_password`) removes it.

`Client`: One client of the account as the server lists it (XEP-0494 `clients list`). `auth`: How it signs in, the local names of the \<auth/\> children: `password`, `grant` (an authorization grant, e.g. OAuth; Prosody's `bearer-token`) and `fast` (FAST tokens). `connected`: Whether it is connected now. `device`: The user agent's device name; "" when absent. `first_seen`: ISO 8601 as the server sent it; "" when absent. `id`: The id `clients revoke` takes. `last_seen`: ISO 8601 as the server sent it; "" when absent. `permission`: `unrestricted|normal|restricted`; "" when the server sent none (Prosody sends none). `software`: The user agent's software name; "" when absent. `type`: `session` (signed in) or `access` (holds a grant only). `uri`: The user agent's software URI; "" when absent.

## color

XEP-0392 consistent colours for names and JIDs; pure, needs no account.

    color batch {jids?: [jid], lightness?: double, nicks?: [string], saturation?: double,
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

- `off`: Close a debug tap.
- `on`: Open a debug tap on the XML stream and answer its id; stanzas arrive as \<Stanza\>.
- `write`: Send a raw stanza through a tap, for the XML console.

Events:

    debugtap <Stanza> {dir?: string, stanza?: string, tap?: int}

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

XEP-0466 Ephemeral Messages, reserved at 0.9.9-alpha6 and not implemented: every method fails with "not implemented: ... (XEP-0466; reserved in the API at 0.9.9-alpha6)", sends nothing and advertises no disco feature. It will keep a disappearing-messages timer per chat, agreed with the peer or set by the room; a message sent while it runs carries its expiry (Message.expires_at), and an expired row is deleted and announced as `message <Expired>`.

    ephemeral get_timer {acc: jid, jid: jid}                    -> int
    ephemeral set_timer {acc: jid, jid: jid, seconds: int}      -> string

- `get_timer`: The chat's disappearing-messages timer, in seconds; 0 when off. Reserved at 0.9.9-alpha6: until it is implemented every call fails with the error "not implemented: ephemeral get_timer (XEP-0466; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.
- `set_timer`: Set the chat's disappearing-messages timer, for both sides. Reserved at 0.9.9-alpha6: until it is implemented every call fails with the error "not implemented: ephemeral set_timer (XEP-0466; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.

Events:

    ephemeral <TimerChanged> {acc: jid, by?: string, jid?: jid, seconds?: int} reserved, not emitted yet

- `<TimerChanged>`: A chat's disappearing-messages timer changed, set by us, the peer or the room. Reserved at 0.9.9-alpha6: nothing emits it yet.

## extdisco

XEP-0215 external services (STUN/TURN) from our server.

    extdisco fetch {acc: jid}                                   -> string

- `fetch`: Ask our server for its XEP-0215 external services.

## gateway

On an account, XEP-0100 gateways: `gateway resolve`, what an address means on this domain, and the gateway's own address translation (jabber:iq:gateway): `gateway prompt` and `gateway translate`.

    gateway prompt {acc: jid, jid: jid}                         -> GatewayPrompt
    gateway resolve {acc: jid, address: string}                 -> GatewayResolution
    gateway translate {acc: jid, address: string, jid: jid}     -> jid

    GatewayPrompt = {desc: string, prompt: string, ...}
    GatewayResolution = {error: string, gateway: string, jid: jid, kind: string, label: string,
                         ok: bool, ...}

- `prompt`: Ask a gateway what it wants typed to name one of its users (jabber:iq:gateway get). Tcl: the search module's `gateway_prompt`. A gateway that does not translate is an error.
- `resolve`: What a typed address means on the account's domain: which gateway, and the JID to chat with. Tcl: the `resolve` method (snit keeps `resolve` for itself): the account's `search resolve`.
- `translate`: Have a gateway turn what the user typed into the JID to chat with (jabber:iq:gateway set), answered as a bare, normalised JID. An answer outside the gateway's own domain (or below it) is refused as an error. Tcl: the search module's `gateway_translate`.

`GatewayPrompt`: What a gateway asks for to name one of its users (XEP-0100 jabber:iq:gateway). `desc`: The gateway's explanation, empty when it gave none. `prompt`: The name of what to type ("Phone number"), empty when it gave none.

`GatewayResolution`: What `gateway resolve` answers about a typed address.

## ibb

XEP-0047 in-band bytestreams, the fallback transport of a direct file.

Internal, the modules' own plumbing rather than an API: `accept`, `close`, `forget`, `handler`, `open`, `refuse`, `send`.

## iq

The account's IQ tracker; the modules' plumbing, not an API.

Internal, the modules' own plumbing rather than an API: `request`, `respond`.

## jinglefile

XEP-0234 file transfer sessions behind `file accept/decline/cancel`; with the reserved XEP-0065/XEP-0260 SOCKS5 proxy and transport-order methods (`proxies`, `set_proxy`, `proxy`, `set_transports`, `transports`), which answer "not implemented: jinglefile \<method\> (XEP-0065 or XEP-0260; reserved in the API at 0.9.9-alpha6)", send nothing and advertise no bytestreams or s5b feature.

    jinglefile proxies {acc: jid}                               -> [Socks5Proxy]
    jinglefile proxy {acc: jid}                                 -> string
    jinglefile set_proxy {acc: jid, jid: jid}                   -> string
    jinglefile set_transports {acc: jid, transports: [string]}  -> string
    jinglefile transports {acc: jid}                            -> [string]

    Socks5Proxy = {host: string, jid: jid, port: int}

- `proxies`: The XEP-0065 SOCKS5 bytestream proxies (streamhosts) the account's server lists in its disco items, asked of each for its host and port: the relays a XEP-0260 transfer uses when no direct or data-channel transport connects. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: jinglefile proxies (XEP-0065; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `proxy`: The proxy the account's SOCKS5 candidates name: the one `set_proxy` picked, else the first `proxies` finds, '' when the server lists none. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: jinglefile proxy (XEP-0065; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `set_proxy`: Pick the proxy the account's SOCKS5 candidates name (kept in its store); '' goes back to the first one `proxies` finds. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: jinglefile set_proxy (XEP-0065; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `set_transports`: Order the transports the account's direct transfers try (kept in its store): an offer names the first the peer supports, and one that fails is replaced (transport-replace) by the next. A name left out is not used; an empty list goes back to the default order. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: jinglefile set_transports (XEP-0260; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `transports`: The account's transport order for direct transfers, as `set_transports` takes it. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: jinglefile transports (XEP-0260; reserved in the API at 0.9.9-alpha6)" and sends nothing.

Internal, the modules' own plumbing rather than an API: `accept`, `cancel`, `decline`, `send`.

`Socks5Proxy`: A XEP-0065 SOCKS5 bytestream proxy (streamhost) on the account's server (jinglefile proxies). Reserved at 0.9.9-alpha6; nothing returns it yet. `host`: The host its streamhost answer names. `jid`: The proxy's JID, what set_proxy takes. `port`: The port its streamhost answer names.

## microblog

XEP-0277 Microblogging over XMPP (Deferred, version 0.6.5): posts as Atom entries on the account's urn:xmpp:microblog:0 PEP node, read by contacts through urn:xmpp:microblog:0+notify and by others through a subscription, each with a comments node urn:xmpp:microblog:0:comments/\<id\> linked from the entry. Reserved in the API at 0.9.9-alpha6, not implemented: every method answers "not implemented: microblog \<method\> (XEP-0277; reserved in the API at 0.9.9-alpha6)", nothing is sent and no disco feature (no urn:xmpp:microblog:0+notify) is advertised.

    microblog comment {acc: jid, content: string, id: string, jid: jid} -> string
    microblog comments {acc: jid, id: string, jid: jid, before?: string, max?: int} -> [MicroblogPost]
    microblog posts {acc: jid, before?: string, jid?: jid, max?: int} -> [MicroblogPost]
    microblog publish {acc: jid, title: string, access?: string, categories?: [string],
                       comments?: bool, content?: string, id?: string, links?: [string],
                       reply_to?: string, via?: string}   -> string
    microblog retract {acc: jid, id: string}                    -> string
    microblog subscribe {acc: jid, jid: jid}                    -> string
    microblog unsubscribe {acc: jid, jid: jid}                  -> string

    MicroblogPost = {atom_id: string, author: string, author_jid: jid, content: string, id: string,
                     jid: jid, published: timestamp_s, title: string, updated: timestamp_s,
                     uri: string, categories?: [string], comments?: string, links?: [string],
                     reply_to?: string, via?: string, xhtml?: string, ...}

- `comment`: Publish a comment, an Atom entry naming the account as its author, on a post's comments node. Answers the comment's item id. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: microblog comment (XEP-0277; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `comments`: The comments on a post, oldest first, read from the comments node its \<link rel='replies'/\> names. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: microblog comments (XEP-0277; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `posts`: The posts on a microblog node, newest first: a contact's, or the account's own when -jid is left out. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: microblog posts (XEP-0277; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `publish`: Publish a post on the account's urn:xmpp:microblog:0 PEP node as an Atom entry, with a comments node (urn:xmpp:microblog:0:comments/\<id\>) linked from it unless -comments 0. Given -id it replaces that post (an edit: the same item, a later \<updated/\>). Answers the item id. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: microblog publish (XEP-0277; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `retract`: Retract one of the account's posts (with notify_retract, so subscribers drop it) and delete its comments node. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: microblog retract (XEP-0277; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `subscribe`: Follow the microblog of an entity that is not a contact (a contact's arrives already, through urn:xmpp:microblog:0+notify): an explicit XEP-0060 subscription to its node, kept on the server. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: microblog subscribe (XEP-0277; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `unsubscribe`: Stop following a microblog subscribe followed. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: microblog unsubscribe (XEP-0277; reserved in the API at 0.9.9-alpha6)" and sends nothing.

`MicroblogPost`: A XEP-0277 microblog post or comment: an Atom entry (RFC 4287) published as a pubsub item, a post on its author's urn:xmpp:microblog:0 PEP node, a comment on the post's comments node. Reserved at 0.9.9-alpha6; nothing returns it yet. `atom_id`: The Atom \<id/\>, as the publisher wrote it (a tag: URI or the xmpp: one). `author`: The Atom \<author\>\<name/\>, '' when none. `author_jid`: The author from the Atom \<author\>\<uri/\> (xmpp:), '' when none; for a comment, who wrote it, which the node's owner may not be. `categories`: The Atom \<category term/\> values. `comments`: The comments node's xmpp: URI (\<link rel='replies' title='comments'/\>), '' when comments are not open. `content`: The Atom \<content/\> as plain text, '' when none. `id`: The pubsub item id, what retract, comments and comment take. `jid`: The node's owner: the bare JID of the post's author, or for a comment the comments node's service. `links`: The other links' URIs (rel alternate, related and enclosure), in the entry's order. `published`: The Atom \<published/\>. `reply_to`: The entry it answers (\<thr:in-reply-to href/\>, RFC 4685), as an xmpp: URI; '' when none. `title`: The Atom \<title/\> as plain text: a post's text when it has no content (the XEP's short-post form). `updated`: The Atom \<updated/\>, later than published once the post was edited. `uri`: The entry's own xmpp: URI (xmpp:\<jid\>?;node=\<node\>;item=\<id\>), what publish's reply_to takes. `via`: For a repost, the original's URI (\<link rel='via'/\>); '' when none. `xhtml`: The title or content as XHTML (type='xhtml'), '' when the entry has only text.

Events:

    microblog <Comment> {acc: jid, comment: MicroblogPost, id: string, jid: jid} reserved, not emitted yet
    microblog <Post> {acc: jid, jid: jid, post: MicroblogPost}  reserved, not emitted yet
    microblog <Retracted> {acc: jid, id: string, jid: jid}      reserved, not emitted yet

- `<Comment>`: A comment arrived on a post whose comments node the account follows (its own posts' always). Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.
- `<Post>`: A post was published or edited, by a contact or a followed entity (a PEP notification) or by the account (here or on another device). Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.
- `<Retracted>`: A post was retracted by its author. Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.

## otr

OTR v3 secret chats (XEP-0364, OTR version 3 with SMP): a secret chat is a chat of its own in the chat list (ChatEntry.kind `secret`), bound to the peer's full JID, beside the ordinary 1:1; every stanza of it carries the XEP-0334 no-copy, no-store and no-permanent-store hints and the carbons \<private/\>, so neither the server's archive nor a carbon keeps it, and its history is kept on this device only (Message.encryption `otr`). Its lock has three states (OtrTrust): untrusted, verified by SMP (`smp`) and verified manually by fingerprint (`manual`), smp ranking over manual. Reserved in the API at 0.9.9-alpha6, not implemented: every method answers "not implemented: otr \<method\> (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)", nothing is sent or stored, no event is emitted and no disco feature is advertised; an OTR message that arrives is the foreign-encryption notice. The working implementation (otr.tcl over the tclotr extension), removed from develop by de90b3d, is on branch otr-v3-secret-chats.

    otr end {acc: jid, jid: jid}                                -> string
    otr fingerprint {acc: jid}                                  -> string
    otr forget {acc: jid, jid: jid}                             -> string
    otr pull {acc: jid, event: string, jid: jid}                -> string
    otr resources {acc: jid, jid: jid}                          -> [string]
    otr smp_abort {acc: jid, jid: jid}                          -> string
    otr smp_answer {acc: jid, jid: jid, secret: string}         -> string
    otr smp_start {acc: jid, jid: jid, secret: string, question?: string} -> string
    otr start {acc: jid, jid: jid}                              -> string
    otr state {acc: jid, jid: jid}                              -> OtrStateReply
    otr verify {acc: jid, jid: jid, value: bool}                -> OtrTrust

    OtrStateReply = {emoji: string, fingerprint: string, ssid: string, ssid_bold: string,
                     state: OtrState, trust: OtrTrust}
    OtrSmpResult = "succeeded" | "failed" | "aborted"

- `end`: End the secret chat (OTR TLV 1 to the peer); the entry stays, finished, until `otr start` again. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: otr end (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.
- `fingerprint`: Our own OTR fingerprint for the account, 40 hex in five groups of eight. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: otr fingerprint (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.
- `forget`: Forget a secret chat: its session, its chat-list entry and its history on this device. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: otr forget (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.
- `pull`: Re-emit a secret chat's \<State\>. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: otr pull (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.
- `resources`: The full JIDs of a contact that are online now, for a "start a secret chat with..." picker. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: otr resources (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.
- `smp_abort`: Abort an SMP verification under way; \<SmpResult\> says `aborted`. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: otr smp_abort (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.
- `smp_answer`: Answer the peer's SMP question (otr \<SmpRequest\>) with the shared secret. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: otr smp_answer (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.
- `smp_start`: Start an SMP verification of the peer with a shared secret and an optional question; a success raises the fingerprint's trust to `smp`. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: otr smp_start (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.
- `start`: Start a secret chat with one of the peer's resources: a chat-list entry of `kind secret` for the full JID, and the ?OTRv3? query. Replies with the full JID. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: otr start (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing. A room, a channel or a bare JID will be refused.
- `state`: A secret chat's session state, the peer's fingerprint and its trust. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: otr state (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.
- `verify`: Mark the peer's current fingerprint verified by the user's own comparison (1: trust `manual` over `untrusted`, while `smp`, the stronger, stays `smp`) or back to `untrusted` from either (0). Replies with the trust now. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: otr verify (OTR v3 secret chats; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.

`OtrStateReply`: A secret chat's state (`otr state`, and the args of otr \<State\>). Reserved at 0.9.9-alpha6; nothing returns it yet. `emoji`: The peer's fingerprint as the seven SAS emoji the calls use, space-separated; empty while no fingerprint is known. `fingerprint`: The peer's fingerprint, 40 hex in five groups of eight; empty while none is known. `ssid`: The session id, 16 hex, while encrypted or finished; empty otherwise. `ssid_bold`: Which half of the ssid an OTR client shows bold, `first` or `second`; empty with no ssid. `state`: Where the session stands. `trust`: The trust of the peer's fingerprint: `untrusted` while none is known.

`OtrSmpResult`: How an SMP run of a secret chat ended (otr \<SmpResult\>): `succeeded` (both knew the secret; the fingerprint's trust becomes `smp`), `failed` (the secrets differed) or `aborted` (either side gave up). Reserved at 0.9.9-alpha6; nothing emits it yet.

Events:

    otr <Ended> {acc: jid, by: string, jid: jid}                reserved, not emitted yet
    otr <Error> {acc: jid, jid: jid, text: string}              reserved, not emitted yet
    otr <SmpRequest> {acc: jid, jid: jid, question: string}     reserved, not emitted yet
    otr <SmpResult> {acc: jid, jid: jid, result: OtrSmpResult}  reserved, not emitted yet
    otr <State> {acc: jid, emoji: string, fingerprint: string, jid: jid, state: OtrState,
                 trust: OtrTrust}   reserved, not emitted yet

- `<Ended>`: A secret chat ended; its entry stays, finished. Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.
- `<Error>`: An OTR error in a secret chat (an error message from the peer, a message that could not be decrypted). Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.
- `<SmpRequest>`: The peer started an SMP verification; `otr smp_answer` is wanted. Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.
- `<SmpResult>`: An SMP verification finished. Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.
- `<State>`: A secret chat's session state or its fingerprint's trust changed (also on `otr start`, `end`, `verify` and an SMP success); pullable with `otr pull`. Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.

## payment

XEP-0518 Payment Required (Experimental, urn:xmpp:payment:0): a service that charges for something -- a room's entry fee, a bot's per-message charge, a server's anti-spam deposit or registration cost -- refuses the stanza with an invoice; the user pays out of band through one of its options, and the stanza is retried carrying the proof. Reserved in the API at 0.9.9-alpha6, not implemented: every method answers "not implemented: payment \<method\> (XEP-0518; reserved in the API at 0.9.9-alpha6)", nothing is sent or held and no disco feature (urn:xmpp:payment:0, #invoice-request, #receipt) is advertised.

    payment dismiss {acc: jid, session: string}                 -> string
    payment get_invoice {acc: jid, jid: jid, service: string, target?: jid} -> Invoice
    payment invoices {acc: jid}                                 -> [Invoice]
    payment pay {acc: jid, session: string, proof?: string, proof_type?: string} -> string

    Invoice = {expires: timestamp_s, from: jid, kind: string, options: [PaymentOption],
               purpose: string, session: string, target: jid, description?: string, ...}
    PaymentOption = {label: string, proof: string, qr: string, uri: string, ...}

- `dismiss`: Drop a held invoice unpaid; the stanza it refused is not retried. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: payment dismiss (XEP-0518; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `get_invoice`: Ask an entity for an invoice before anything is refused (\<get-invoice service target/\>, an IQ get to an entity advertising urn:xmpp:payment:0#invoice-request); the answer is held as the others are. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: payment get_invoice (XEP-0518; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `invoices`: The invoices held for the account, still unpaid: each refused stanza waiting for `pay` or `dismiss`, and each `get_invoice` answer. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: payment invoices (XEP-0518; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `pay`: Retry the stanza the invoice refused, carrying \<payment session\>\<proof type\>...\</proof\>\</payment\> once the user has paid through one of its options; the invoice is held until the service grants it (a \<Receipt\> may follow) or answers payment-pending (\<PaymentPending\>). Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: payment pay (XEP-0518; reserved in the API at 0.9.9-alpha6)" and sends nothing.

`Invoice`: A XEP-0518 invoice held for the account (payment invoices, get_invoice). Reserved at 0.9.9-alpha6; nothing returns it yet. `description`: The invoice's longer description, '' when none. `expires`: When it lapses, 0 when it names no expiry. `from`: The entity that issued it. `kind`: The refused stanza's kind (message, presence or iq), '' for a get_invoice answer. `options`: The ways to pay, in the invoice's order. `purpose`: What it is for, as the service words it; '' when none. `session`: The service's session id, what pay and dismiss take. `target`: The JID the refused stanza went to, or get_invoice's target.

`PaymentOption`: One way to pay a XEP-0518 invoice (its \<option/\>). Reserved at 0.9.9-alpha6; nothing returns it yet. `label`: Its display name, '' when none. `proof`: The proof type the service expects back, what pay's proof_type takes; '' when none. `qr`: A QR payload to show in place of the URI, '' when the URI is it. `uri`: The payment URI (the option's text), opened by the host.

Events:

    payment <InvoiceRequired> {acc: jid, kind: string, options: [PaymentOption], session: string,
                               target: jid, expires?: timestamp_s, purpose?: string,
                               reason?: string, retry_after?: int}   reserved, not emitted yet
    payment <PaymentPending> {acc: jid, session: string, retry_after?: int} reserved, not emitted yet
    payment <Receipt> {acc: jid, session: string, reference?: string, settled?: timestamp_s} reserved, not emitted yet

- `<InvoiceRequired>`: A service refused one of the account's stanzas with \<payment-required/\> and an invoice; the stanza is held under the session for `pay`. Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.
- `<PaymentPending>`: A paid stanza was answered payment-pending (an error of type wait): the payment is still settling, and the stanza is retried after retry_after. Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.
- `<Receipt>`: A service confirmed a payment (\<receipt/\>); the invoice is no longer held. Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.

## polls

Polls in a chat, reserved at 0.9.9-alpha6 and not implemented: every method fails with "not implemented: ... (urn:libtacky:poll:0; reserved in the API at 0.9.9-alpha6)", sends nothing and advertises no disco feature. No XEP covers polls; Tacky will carry them in its own namespace, urn:libtacky:poll:0, a plain-text body being the fallback. A poll is a message with content type `poll` (MessageContent.poll); votes and the close are messages naming its id, folded into it like reactions, and each change is announced as \<Updated\>.

    polls close {acc: jid, id: string, jid: jid}                -> string
    polls send {acc: jid, jid: jid, multiple: bool, options: [string], question: string} -> string
    polls vote {acc: jid, choices: [int], id: string, jid: jid} -> string

- `close`: Close a poll of ours: it takes no more votes. Reserved at 0.9.9-alpha6: until it is implemented every call fails with the error "not implemented: polls close (urn:libtacky:poll:0; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.
- `send`: Send a poll. Reserved at 0.9.9-alpha6: until it is implemented every call fails with the error "not implemented: polls send (urn:libtacky:poll:0; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing. It will answer the poll message's id (Poll.id).
- `vote`: Vote in a poll, replacing our earlier vote. Reserved at 0.9.9-alpha6: until it is implemented every call fails with the error "not implemented: polls vote (urn:libtacky:poll:0; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.

Events:

    polls <Updated> {acc: jid, jid?: jid, poll?: Poll}          reserved, not emitted yet

- `<Updated>`: A poll changed: a vote, a withdrawal or its close. Reserved at 0.9.9-alpha6: nothing emits it yet.

## search

XEP-0055 directory search, and the services the domain's disco walk found.

    search form {acc: jid, service: jid}                        -> DataForm
    search services {acc: jid, refresh?: bool}                  -> [Service]
    search submit {acc: jid, service: jid, values: dict, form?: dict} -> SearchSubmitReply

    Service = {features?: [string], identities?: [dict], ...}
    SearchSubmitReply = {reported?: [[string]], rows?: [SearchRow], ...}
    SearchRow = {fields?: {string: string}, values?: {string: [string]}, ...}

- `form`: A directory service's search form.
- `services`: The services the domain's disco walk found.
- `submit`: Submit a search form and answer the result rows. A form marked legacy goes as the legacy \<first/\> \<last/\> \<nick/\> \<email/\> elements, not a data form.

Internal, the modules' own plumbing rather than an API: `gateway_prompt`, `gateway_translate`, `resolve`.

`Service`: A service the domain's disco walk found.

`SearchSubmitReply`: A reply or event object; fields not listed arrive as strings.

`SearchRow`: One directory search result. `fields`: Each field's value; a multi-valued field's values one per line. `values`: Each field's values as a list, every one of them.

Events:

    search <Services> {acc: jid, services?: [Service]}

- `<Services>`: The domain's services were found.

## sm

XEP-0198 stream management acknowledgements, for the modules.

Events:

    sm <Ack> {stanzas?: string}

- `<Ack>`: The server acknowledged stanzas (for the modules).

## spaces

XEP-0503 Server-side Spaces: named groups of rooms kept on the account's server, as communities; a room in one names it in its chat-list row (ChatEntry.space). Reserved in the API at 0.9.9-alpha6, not implemented: every method answers "not implemented: spaces \<method\> (XEP-0503; reserved in the API at 0.9.9-alpha6)", nothing is sent and no disco feature is advertised.

    spaces create {acc: jid, name: string}                      -> string
    spaces join {acc: jid, jid: jid}                            -> string
    spaces leave {acc: jid, jid: jid}                           -> string
    spaces list {acc: jid}                                      -> [Space]

    Space = {jid: jid, name: string, rooms: [jid], avatar?: string, ...}

- `create`: Create a space on the account's server, the account its owner. Answers the space's JID. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: spaces create (XEP-0503; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `join`: Join a space. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: spaces join (XEP-0503; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `leave`: Leave a space; its rooms are left as they are. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: spaces leave (XEP-0503; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `list`: The spaces the account belongs to. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: spaces list (XEP-0503; reserved in the API at 0.9.9-alpha6)" and sends nothing.

`Space`: A XEP-0503 server-side space: a named group of rooms on the account's server. Reserved at 0.9.9-alpha6; nothing returns it yet. `avatar`: The URL of the space's avatar image, empty when it has none. `jid`: The space's JID (its pubsub service and node), what join and leave take. `name`: The space's name. `rooms`: The bare JIDs of the rooms in it, in the space's order.

Events:

    spaces <Changed> {acc: jid}                                 reserved, not emitted yet

- `<Changed>`: The account's spaces, or the rooms in one, changed; spaces list has the new state. Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.

## stickers

XEP-0449 Stickers over XEP-0447 Stateless File Sharing (XEP-0448 for encrypted files): sticker packs imported into the account, kept in its store and published to its own PEP node so its other devices have them, and sent as a file-sharing message naming the pack and the sticker. Reserved in the API at 0.9.9-alpha6, not implemented: every method answers "not implemented: stickers \<method\> (XEP-0449; reserved in the API at 0.9.9-alpha6)", nothing is sent and no disco feature is advertised.

    stickers import_pack {acc: jid, uri: string}                -> string
    stickers packs {acc: jid}                                   -> [StickerPack]
    stickers remove_pack {acc: jid, id: string}                 -> string
    stickers send {acc: jid, jid: jid, pack_id: string, sticker_id: string} -> string

    StickerPack = {id: string, name: string, stickers: [Sticker], summary?: string, ...}
    Sticker = {hash: string, id: string, mime: string, name?: string, ...}

custom_emoji (reserved): XEP-0514 Emoji Markup will use these packs for custom emoji -- a shortcode in a body (Sticker.name) marked up with the sticker's hash, shown inline by a client that has the pack and as the shortcode by one that does not; the message content will carry the markup when it is written. No method or field exists for it yet.

- `import_pack`: Import a sticker pack from its XEP-0449 URI (an xmpp: pubsub item, or an https: URL of the pack): fetch it, keep its stickers and publish it to the account's own pack node. Answers the pack's id. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: stickers import_pack (XEP-0449; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `packs`: The sticker packs the account holds, in the order they were imported. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: stickers packs (XEP-0449; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `remove_pack`: Remove a sticker pack from the account, on every device. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: stickers remove_pack (XEP-0449; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `send`: Send a sticker to a chat or room: a message with the sticker's XEP-0447 file sharing element and its name as the fallback body. Answers the message's id. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: stickers send (XEP-0449; reserved in the API at 0.9.9-alpha6)" and sends nothing.

`StickerPack`: A XEP-0449 sticker pack the account holds (stickers packs). Reserved at 0.9.9-alpha6; nothing returns it yet. `id`: The pack's id: the pubsub item id it is published under, what remove_pack and send take. `name`: The pack's name. `stickers`: Its stickers, in the pack's order. `summary`: A line describing it, empty when the pack has none.

`Sticker`: One sticker of a XEP-0449 pack: a XEP-0447 file source named by its hash. Reserved at 0.9.9-alpha6; nothing returns it yet. `hash`: The file's XEP-0300 hash as `algo:base64` (`sha-256:...`), the key the file is fetched and cached by. `id`: The sticker's id within its pack, what stickers send takes. `mime`: The file's media type (`image/webp`, `image/png`, ...). `name`: Its name or shortcode, the text a client without the pack shows (and the XEP-0514 custom emoji shortcode).

Events:

    stickers <PacksChanged> {acc: jid}                          reserved, not emitted yet

- `<PacksChanged>`: The account's sticker packs changed (imported or removed here or on another device); stickers packs has the new list. Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.

## stories

XEP-0501 Pubsub Stories over XEP-0472 Pubsub Social Feed: short-lived media posts on the account's own PEP stories node, uploaded with XEP-0363, received from contacts with +notify, and retracted when they expire. Reserved in the API at 0.9.9-alpha6, not implemented: every method answers "not implemented: stories \<method\> (XEP-0501; reserved in the API at 0.9.9-alpha6)", nothing is sent and no disco feature (no +notify) is advertised.

    stories delete {acc: jid, id: string}                       -> string
    stories list {acc: jid, jid?: jid}                          -> [Story]
    stories mark_viewed {acc: jid, id: string, jid: jid}        -> string
    stories publish {acc: jid, path: string, caption?: string, expires?: int} -> string

    Story = {expires: timestamp_s, id: string, jid: jid, mime: string, published: timestamp_s,
             url: string, viewed: bool, caption?: string, ...}

- `delete`: Retract one of the account's own stories before it expires. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: stories delete (XEP-0501; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `list`: The stories not yet expired: one contact's, or every contact's and the account's own when -jid is left out, newest first. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: stories list (XEP-0501; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `mark_viewed`: Mark a story viewed, on every device of the account. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: stories mark_viewed (XEP-0501; reserved in the API at 0.9.9-alpha6)" and sends nothing.
- `publish`: Upload a file and publish it as a story. Answers the story's id. Reserved in the API at 0.9.9-alpha6 and not implemented: every call answers the error "not implemented: stories publish (XEP-0501; reserved in the API at 0.9.9-alpha6)" and sends nothing.

`Story`: A XEP-0501 story: an Atom entry (XEP-0472) on a stories PEP node, with one media enclosure. Reserved at 0.9.9-alpha6; nothing returns it yet. `caption`: The caption, empty when none. `expires`: When it is retracted; a story is shown only before then. `id`: The pubsub item id, what delete and mark_viewed take. `jid`: Whose story it is (the bare JID of the node's owner). `mime`: The media's type. `published`: When it was published. `url`: The media's URL (the enclosure's href). `viewed`: Whether this account has viewed it (mark_viewed), on any of its devices.

Events:

    stories <Published> {acc: jid, jid: jid, story: Story}      reserved, not emitted yet

- `<Published>`: A story was published, by a contact or by the account (here or on another device). Reserved in the API at 0.9.9-alpha6 and not implemented: nothing emits it yet; a host may subscribe to it now.

## tagsync

The PEP sync behind `tags` for one account (tagsync.tcl): reads the account's urn:libtacky:tags:0 node when the session is ready, applies a newer sealed list from it, and publishes the installation's list, sealed and signed through chatsync's envelope (a XEP-0477 item under urn:libtacky:sealed:1), whenever it changes here. No methods: `tags` is the face hosts call.

## webxdc

XEP-0491 WebXDC apps in a chat, reserved at 0.9.9-alpha6 and not implemented: every method fails with "not implemented: ... (XEP-0491; reserved in the API at 0.9.9-alpha6)", sends nothing and advertises no disco feature. Its storage is already there: the tables webxdc_update (an instance's state updates, numbered per instance in arrival order, with sender, payload, info, document and summary) and webxdc_instance (document, summary and max_serial, what a launcher shows), which `message clear_history` already clears with the chat. An app is a .xdc file share whose message id is the instance's app_id; its state updates are XEP-0491 messages naming it, handed to the host's sandbox in serial order.

    webxdc send_app {acc: jid, jid: jid, path: string}          -> string
    webxdc send_update {acc: jid, app_id: string, jid: jid, payload: string} -> string
    webxdc updates {acc: jid, app_id: string, jid: jid, since?: int} -> [WebxdcUpdate]

    WebxdcUpdate = {app_id: string, payload: string, sender: string, serial: int, ...}

- `send_app`: Send a WebXDC app (.xdc) to a chat, starting an instance. Reserved at 0.9.9-alpha6: until it is implemented every call fails with the error "not implemented: webxdc send_app (XEP-0491; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing. It will answer the app message's id, the instance's app_id.
- `send_update`: Send a state update of an app instance to the chat. Reserved at 0.9.9-alpha6: until it is implemented every call fails with the error "not implemented: webxdc send_update (XEP-0491; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.
- `updates`: An app instance's state updates, in serial order. Reserved at 0.9.9-alpha6: until it is implemented every call fails with the error "not implemented: webxdc updates (XEP-0491; reserved in the API at 0.9.9-alpha6)", sends nothing and changes nothing.

`WebxdcUpdate`: One state update of a XEP-0491 WebXDC app instance (reserved at 0.9.9-alpha6; module `webxdc`), as the webxdc_update table already keeps it. `app_id`: The app instance: the id of the message that sent the .xdc. `payload`: The update's payload as the app wrote it: JSON text, handed to the app unparsed. `sender`: Who sent it: a bare JID in a 1:1 chat, room/nick in a room. `serial`: Its number within the instance, from 1 in arrival order (local, not the sender's).

Events:

    webxdc <Update> {acc: jid, app_id?: string, jid?: jid, serial?: int} reserved, not emitted yet

- `<Update>`: A state update of an app instance arrived (or ours was stored); fetch it with `webxdc updates`. Reserved at 0.9.9-alpha6: nothing emits it yet.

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

1. `register connect` opens a session.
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

## Testing

    make test                                  # everything that needs no server
    tclsh9.0 tests/run.tcl                     # the Tcl suites
    tclsh9.0 tests/run.tcl -v test_roster      # one suite, verbose
    make test-tacky-prosody                    # against a real Prosody
    make test-tacky-ejabberd                   # against a real ejabberd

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
| `native/` | the libraries: Rust crates, the OMEMO ratchet, media |
| `ext/` | their Tcl bindings |
| `lib/` | the Tcl packages; `lib/taco/modules/` is most of the client, `lib/taco/session/` the XMPP session |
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

- a module `lib/taco/modules/<name>.tcl`
- its methods and events in the schema
- a suite `tests/taco/test_<name>.tcl`: the normal case, a spoofed sender,
  the errors

## Generated files

Never edit these by hand; `make docs` rewrites them all.

- `HANDBOOK.md`
- `lib/tackywire/methods.tcl`
- `native/tacky-core/include/tacky_ffi.h`
- the README's tables
- `schema/tacky.doap`
