# libtacky

An XMPP client library. The protocol, the local store, end-to-end
encryption, calls and file transfer live here, behind one JSON wire API
(`schema/tacky.schema.json`). Clients are *hosts* of that API; none of them
speaks XMPP itself.

- **anotherim-js**: the browser client (libtacky compiled to wasm in a Web
  Worker) and the Tauri desktop and Android shells (linking `libtacky.a`).
- **anotherim-swift**: iOS and macOS, through `AnotherTacky.xcframework`.
- **tackyd-json** (`make tackyd-json`, `embed/tackyd.c`): the library as a
  daemon speaking the wire on stdin/stdout, for a host that would rather
  spawn a process than link; `examples/tackyd-json/test.tcl` is its smoke test.
- **tackyd** (`make tackyd`, `embed/tackyd_main.c`): the same interpreter
  running a program written in Tcl on the `tacky::` packages instead of the
  wire: a script named on its command line, or the `main.tcl` of a zip
  appended to a copy of it, which is how such a program ships as one
  executable with no Tcl on the machine (`zipfs mkzip` by tackyd, then
  `cat dist/tackyd PROGRAM.zip > PROGRAM`).
- **examples/tacky-tk**: a reference Tk client, driving taco in process
  through `tests/driver` rather than over the wire.

Version 1.0.0, alpha: the API is frozen (`v0.9.9-alpha6` froze it) but not yet stable, and
breaking changes may still be made before 1.0.0 proper. Licence GPL-3.0 (`LICENSE`); the clients are MPL-2.0.

## Architecture

<!-- stats:architecture -->
| component | language | what it is | code | tests | coverage |
|---|---|---|---:|---:|---|
| `tacky/https` | Tcl | HTTP/1.1 over libtacky's TLS channel | 820 | 1,205 | -- |
| `tacky/media` | Tcl | the `tacky::media` contract calls run on, and its backends: the native adapter over `ext/media` (`webrtc` or `datachannel`, one per build), `host` and `remote` | 990 | 1,769 | -- |
| `tacky/storage`, `ext/sqlite3` | Tcl, C | the store: SQLCipher through the `sqlite3` package | 864 | 1,005 | -- |
| `tacky/wire` | Tcl | the wire: dispatch through the schema's allow-list, replies, events | 707 | 756 | -- |
| `tacky/xmpp`, `tests/driver` | Tcl | JIDs (RFC 7622) and the stanza node, and taco driven in process for the test suites and the Tk example | 832 | 327 | -- |
| `tacky/xmpp/client` | Tcl 9 | the client: accounts, roster, messages, MUC, OMEMO, calls, files; one module per area | 37,110 | 66,741 | Tcl 99.8 % procs |
| `tacky/xmpp/component` | Tcl | the XEP-0114 component host: a handle over one `tacky::xmpp::session`, the iq router and addressing rule, and the XEP-0030 and XEP-0050 responders, with no client loaded | 1,587 | 1,852 | -- |
| `tacky/xmpp/session` | Tcl 9 | the XMPP session over the stream core: SASL2, Bind 2, FAST, SCRAM, stream management, CSI, liveness and reconnects, the XML console | 3,482 | 4,341 | -- |
| `ext/core`, `ext/keyring`, `ext/omemo` | C, Tcl | the Tcl bindings of tacky-core (the stream, the XML fragments, the TLS channel), tacky-keyring and tacky-omemo, and the header and fault shim they share | 2,868 | 2,041 | Tcl 100.0 % procs · C 99.8 % lines |
| `ext/crypto`, `tacky-crypto` | C, Rust | the crypto the store and the `tacky::crypto` package run on: SHA-1/2/3, HMAC, HKDF, PBKDF2, AES (CBC, CTR, GCM) and X25519 over the RustCrypto crates with a C ABI, and the Tcl binding (the push envelope, boxes, AEAD, hashcash, digests, HMAC, PBKDF2); the SQLCipher provider (`sqlcipher/sqlcipher_tacky.c`) counts here too, by path | 1,244 | 1,353 | -- |
| `ext/media` | C, Tcl | the native media backends' Tcl 9 binding: `tacky::media::rtc` over tacky-media's C ABI (`tacky_media.h`, either implementation, linked or loaded by path), and the Tk viewer of a frame stream `tacky::media::view` | 1,446 | 586 | -- |
| `embed/` | C, Tcl | `tacky.h`: the three functions a host links against, the daemon `tackyd.c` that hosts them on stdin/stdout, the image builder `tclimage.tcl`, and the browser host's event notifier (`tclemnotify.c`, compiled into the wasm binary) | 554 | 817 | C 100.0 % lines |
| `tacky-core` | Rust | the stream core: SRV and host-meta, TCP, STARTTLS, direct TLS and WebSocket over rustls, the certificate verdicts, the bounded XML stream; sans-io TLS and the C ABI | 7,944 | 4,355 | -- |
| `tacky-keyring` | Rust | the key vault: Argon2id, XChaCha20-Poly1305 | 595 | 576 | -- |
| `tacky-media/include`, `src` | C | libtackymedia: the media library's C API (`tacky_media.h`) over libdatachannel, rtc-ma and rtc-mv; its tests hold both implementations to the header | 2,481 | 2,834 | -- |
| `tacky-media/rtc-ma` | C | the audio engine: miniaudio devices, Opus, the jitter buffer, RTP | 2,255 | 2,654 | -- |
| `tacky-media/rtc-mv` | C | the video engine: V4L2 and test cameras, VP8 over libvpx, RTP, frame streams | 3,253 | 3,758 | -- |
| `tacky-media/webrtc` | C++, C | libtackymedia_webrtc: the same C API over libwebrtc, with its frame stream writer | 3,907 | 271 | -- |
| `tacky-omemo` | Rust | the OMEMO ratchet: X3DH, the Double Ratchet, XEdDSA, the wire framing and payload cipher of OMEMO 0.3, with a C ABI | 1,285 | 1,579 | -- |
| everything else | Tcl, Python, sh, make, CMake | examples/, tools/, the test runner and server scripts, the build files (tacky-media's among them); not in the total | 7,829 | 1,615 | -- |
| **total** (without *everything else*) | Tcl 46,602 · C/C++ 16,887 · Rust 9,936 | | **74,224** | **98,820** | Tcl 99.7 % procs · Rust 99.4 % lines · C 99.8 % lines |

*code*: lines of code, without blank lines, comments and generated files; the total counts the components alone, by language in its second column, and leaves the *everything else* row out. *tests*: the lines of test code that exercise the component (tools/stats.py's `COMPONENTS` and `TEST_RULES` say which go where). The total and the summary count the library alone, its Tcl, C, C++ and Rust and their tests; the *everything else* row is shown but not counted. *coverage*: Tcl the procedures of tacky/ some suite called, Rust and C the lines run, from the `make coverage-all` run on 2026-10-07 at commit `fc66bd3a`.
<!-- /stats:architecture -->

The handbook of the API a host speaks (how to run the backend, every
module's signatures, the guides) is generated, not tracked: `make handbook`
writes it to `dist/HANDBOOK.md`. The architecture in brief and the rules for
AI agents working here: [ROBOTS.md](ROBOTS.md). The handbook's prose is
under `docs/`.

## Supported features

Status, per specification:

- 🔴 **TODO**: not implemented yet (at most stubbed or referenced).
- 🟡 **WIP**: implemented but not finished (parts of the spec missing, known bugs) or not fully covered by tests.
- 🔵 **MOSTLY**: implemented and its tests pass, but not verified by hand against real servers and clients.
- 🟢 **DONE**: verified and stabilised. Only a maintainer sets this, by hand.

The statuses come from a code-and-test audit on 2026-10-01, revised on 2026-10-02 and, with the coverage push, on 2026-10-05. OMEMO 2 (`urn:xmpp:omemo:2`) is not spoken in this release: the ratchet (`tacky-omemo`) has the OMEMO 0.3 profile alone and `tacky/xmpp/client/modules/omemo.tcl` keeps OMEMO 2's place in its records only, so OMEMO is 0.3 alone, both ways, and the rows below say so.

| Spec | Description | Status |
|---|---|---|
| RFC 4616 | **PLAIN SASL.** Offered only over TLS, and only when no SCRAM mechanism is available (via the `sasl` crate). | 🔵 MOSTLY |
| RFC 5122 | **XMPP URIs.** One strict `xmpp:` parser (authority, path, query, fragment; RFC 3986 percent-decoding, `+` kept, non-UTF-8 refused) and builder, used for roster invitations and device-link logins. Only the `roster` and `login` query types are acted on. | 🔵 MOSTLY |
| RFC 5929 | **tls-server-end-point binding.** Computed from the server certificate with its own signature hash (SHA-256 for MD5/SHA-1) on the native transports; used by HT-SHA-256-ENDP FAST tokens. Not used for SCRAM (the `sasl` crate cannot bind it). | 🔵 MOSTLY |
| RFC 6120 | **XMPP Core.** Sans-io stream: mandatory STARTTLS, SASL, resource binding, stream errors, bound-JID check, stream header and bind-reply checks, `<see-other-host/>` redirects; unhandled IQs answered service-unavailable. An XML console per account (`account xml_console`, `<XmlConsole>` events) shows the whole stream with SASL/FAST secrets, the resume id and passwords redacted, never stored or logged, and the session reports what it negotiated (`account server_info`'s connection block, `conn status`'s link). | 🔵 MOSTLY |
| RFC 6121 | **IM and Presence.** Roster fetch, versioning (when advertised after authentication, and on a Bind 2 session, which sees no post-auth features) and pushes (own account only); subscriptions and pre-approval; per-resource presence. | 🔵 MOSTLY |
| RFC 7395 | **WebSocket.** Native and browser transport, `xmpp` subprotocol, `<open/>`/`<close/>` framing with the `<open/>` checked, `see-other-uri` redirects (wss:// never downgraded). | 🔵 MOSTLY |
| RFC 7590 | **TLS.** rustls, TLS 1.2/1.3, WebPKI against the XMPP domain plus user pins; no plaintext fallback. | 🔵 MOSTLY |
| RFC 7622 | **Address format.** JIDs split, length- and character-checked and case-folded in Tcl (width mapping; an `xn--` A-label kept as written, so 0.9.9-alpha1's stored JIDs are found, and compared as the U-label it spells), the `jid` crate in Rust. Missing: NFC and the PRECIS disallowed-code-point checks in Tcl, so Tcl and Rust can disagree on compatibility forms. | 🟡 WIP |
| RFC 7677 | **SCRAM-SHA-256(-PLUS).** Preferred mechanism (RFC 5802 core via the `sasl` crate), then SCRAM-SHA-1(-PLUS); GS2 downgrade flag. | 🔵 MOSTLY |
| RFC 9266 | **tls-exporter binding.** Channel binding for SCRAM-PLUS and FAST over direct TLS, STARTTLS and native wss://, on TLS 1.3 only; a FAST `-EXPR` token issued earlier is still presented over TLS 1.2 with that connection's exporter, and nothing new is bound to it. Not available in the browser build. | 🔵 MOSTLY |
| XEP-0004 | **Data Forms.** Parse, fill, validate and serialize forms, including reported/items tables, options, media, var-less fields and cancel forms. | 🔵 MOSTLY |
| XEP-0012 | **Last Activity.** `roster last_activity` and the contact's `last_seen` (the server's value, not the presence's XEP-0319 idle time): reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0030 | **Service Discovery.** disco#info/#items queries (identities with xml:lang, extension forms kept); answers disco#info and disco#items for itself. `account server_info` gathers the server's identities, features and forms, the upload limit, push and our own caps into a 26-line checklist like Conversations' server info. | 🔵 MOSTLY |
| XEP-0045 | **Multi-User Chat.** Join, occupants, nick changes, subject, PMs, invites (a room we know vouches for its own; a contact's mediated invitation to an unknown room becomes a request for the user once the room's disco#info answers as a conference, else it is blocked; kept as messages with a pending/joined/declined state and answered with `muc accept_invite` / `decline_invite`), owner/admin forms with refusals reported, voice requests and approval, kick/ban, destroy, room disco info, affiliation notices. A decline or a voice request is believed only from the bare JID of a room we are in or keep; anything else is reported as Blocked. | 🔵 MOSTLY |
| XEP-0047 | **In-Band Bytestreams.** IQ open/data/close, seq check with wrap, block-size cap, sender bound, either side may close. The optional message-stanza form is refused. | 🔵 MOSTLY |
| XEP-0048 | **Bookmarks.** The fallback bookmark store for a server without PEP bookmarks (neither XEP-0402's `#compat` nor PEP with publish-options on the account; a XEP-0402 or XEP-0411-converting server never sees it): `<storage xmlns='storage:bookmarks'/>` in XEP-0049 private storage, fetched on connect and written back whole on every change, with jid, name, autojoin, nick and password; `<url/>` elements, other clients' elements and a conference's foreign children (kept as the row's extensions) written back unchanged; the same rows, events and autojoin as XEP-0402, `bookmarks storage` saying which is in use, chosen again at every connect. A deprecated XEP; private storage pushes nothing, so another device's change is seen at the next connect, and a rewrite replaces one made since our fetch. | 🔵 MOSTLY |
| XEP-0049 | **Private XML Storage.** `jabber:iq:private` get and set, used only for the XEP-0048 bookmarks fallback (internal, no API of its own). A deprecated XEP, superseded by XEP-0223's private PEP nodes wherever the server has them. | 🔵 MOSTLY |
| XEP-0050 | **Ad-Hoc Commands.** Client side: list and run multi-stage commands with forms (validated before submit), notes and errors. | 🔵 MOSTLY |
| XEP-0054 | **vcard-temp.** Fetches and edits own vCard (name, nick, photo), keeping other fields; reads others' names. A failed fetch of our own vCard (anything but item-not-found) publishes nothing. | 🔵 MOSTLY |
| XEP-0055 | **Jabber Search.** Directory discovery and search, by data form or legacy fields, plus a server-side directory component. | 🔵 MOSTLY |
| XEP-0059 | **Result Set Management.** A generic RSM helper; paging (max/before/after) for MAM queries, and disco#items listings followed page by page. | 🔵 MOSTLY |
| XEP-0060 | **Publish-Subscribe.** Client subset: publish with options (private nodes reconfigured on precondition-not-met), retract, fetch, and items/purge/delete/configuration events routed per node. Missing: generic subscribe/unsubscribe/subscriptions, node creation, deletion and purge requests. | 🟡 WIP |
| XEP-0065 | **SOCKS5 Bytestreams.** The streamhost proxies of the account's server for the proxy-assisted path of a direct transfer: `jinglefile proxies` (the `Socks5Proxy` rows discovered in its disco items), `set_proxy` and `proxy`: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). Wanted for direct transfers that fail ICE, before IBB's slow floor; nothing advertises `http://jabber.org/protocol/bytestreams`. | 🔴 TODO |
| XEP-0066 | **Out of Band Data.** `jabber:x:oob` sent with shares and read on receipt (https/aesgcm only); never sent in the clear beside an OMEMO ciphertext. Automatic downloads (`file download -auto`, `http download -auto`) follow one never/own-server/foreign/contacts policy, a room's sender judged by the real JID the room gave. | 🔵 MOSTLY |
| XEP-0068 | **Field Standardization for Data Forms.** `FORM_TYPE` kept and checked in forms, caps, MAM, push, registration, CAPTCHA and upload limits. | 🔵 MOSTLY |
| XEP-0077 | **In-Band Registration.** Registration (form or legacy) with answers matched to requests, password change (retried once through the server's changepassword form), account removal. | 🔵 MOSTLY |
| XEP-0080 | **User Location.** `message send_location` and the `location` content type (pins; live location as repeated geoloc): reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0082 | **Date and Time Profiles.** DateTime parsing and formatting with fractions and offsets. | 🔵 MOSTLY |
| XEP-0084 | **User Avatar.** Publish and receive PEP avatars; the PNG picked among renditions, https url renditions fetched; SHA-1 verified, cached per hash, 1 MiB cap. | 🔵 MOSTLY |
| XEP-0085 | **Chat State Notifications.** Typing states in 1:1 chats, room PMs and rooms, `<active/>` on sent bodies, §5.1 support negotiation. | 🔵 MOSTLY |
| XEP-0092 | **Software Version.** Queries a peer's version, and the server's for `account server_info` (bounded at 5 s). Private by default (`software_version_private`): queries are refused with service-unavailable; set to 0, name and version go only to roster contacts and our own resources. The OS is never sent. | 🔵 MOSTLY |
| XEP-0100 | **Gateway Interaction.** Gateway discovery, `jabber:iq:gateway` prompt and translate; a completed ad-hoc `register` adds the gateway to the roster. Missing: registering with and unregistering from a gateway through `jabber:iq:register`, and removing its contacts on unregistering. | 🟡 WIP |
| XEP-0103 | **URL Address Information.** `<url-data/>` as a file-sharing source. | 🔵 MOSTLY |
| XEP-0114 | **Jabber Component Protocol.** Component handshake; the directory role runs as a component. | 🔵 MOSTLY |
| XEP-0115 | **Entity Capabilities.** Publishes a SHA-1 caps hash; verifies peers' hashes before caching (identities sorted field by field, forms included, ill-formed FORM_TYPE refused). | 🔵 MOSTLY |
| XEP-0128 | **Service Discovery Extensions.** Extended forms are read for caps hashes and handed to the host with disco#info answers. Missing: publishing forms in our own disco#info. | 🟡 WIP |
| XEP-0147 | **XMPP URI Query Components.** `?roster;preauth=` invites and the device-link login URI, parsed strictly; other query types are refused. Missing: the other actions (message, join, subscribe…). | 🟡 WIP |
| XEP-0153 | **vCard-Based Avatars.** Photo hashes from contacts' and rooms' presence fetch the vCard; own presence always carries `x:update`, with the photo hash once known, re-sent when it changes. An update with no `<photo/>` keeps the avatar; only an empty one clears it. | 🔵 MOSTLY |
| XEP-0156 | **Alternative Connection Methods.** The WebSocket endpoint is read from the domain's XRD host-meta (wss:// only, verified HTTPS, no redirects), native and browser; the browser waits 5 s for it, then takes `wss://<domain>/xmpp-websocket`, and a named endpoint that fails before opening gives way to that URL and back. Missing: the JSON host-meta. Open issue: the browser runner itself is untested (only its URL choice is). | 🟡 WIP |
| XEP-0158 | **CAPTCHA Forms.** Registration CAPTCHA images and SHA-256 proof-of-work solving; challenges arriving in a message (room join, held stanza) handed to the host and answered, a room's challenge holding its join until answered or expired; feature advertised. | 🔵 MOSTLY |
| XEP-0163 | **Personal Eventing Protocol.** `+notify` interest via caps, own-account-only nodes, full-JID events dropped; our server's PEP support checked before publishing. | 🔵 MOSTLY |
| XEP-0166 | **Jingle.** 1:1 sessions bound to the peer, errors in `urn:xmpp:jingle:errors:1`, initiator/responder checked; calls tie-break crossing initiates and refuse content-add and transport-replace. Open issues: file transfers still ack content-\*, description-info, security-info and unknown actions blindly, and have no tie-breaking. On a live call an action from a sender that is not the session's peer, or with an unknown sid, is unknown-session before any ack. | 🟡 WIP |
| XEP-0167 | **Jingle RTP Sessions.** Audio/video descriptions to and from SDP (ptime, maxptime, bandwidth included), codecs filtered to the backend; session-info hold, mute, active and ringing applied on receipt, hold and mute sent. Missing: sending `<ringing/>` and `<active/>` (a call is answered at the JMI proceed). A side with no microphone or speaker leaves the call up with a `<Warning>` naming it, and a device picked mid-call opens that side; on the datachannel backend rtc-ma is built without miniaudio's null backend, so a device that cannot open fails instead of playing silence. | 🟡 WIP |
| XEP-0172 | **User Nickname.** Publishes, clears and receives nicks through PEP (newest item only), and reads the nick in subscription requests. | 🔵 MOSTLY |
| XEP-0176 | **Jingle ICE-UDP.** Candidates with credentials on every trickled transport-info, early candidates buffered, the peer's ICE restart followed (only when both ufrag and pwd are new; candidates under its known ufrag without a pwd applied). Not signalled: TCP candidates, our own restarts. | 🔵 MOSTLY |
| XEP-0184 | **Delivery Receipts.** Requested on 1:1 sends and answered (only to those who see our presence); receipts found in MAM applied too. A bounce from the peer's side (type=error) fails the send even after our server's ack, and only then is a status sent. | 🔵 MOSTLY |
| XEP-0191 | **Blocking Command.** Support read from the server's disco#info, blocklist fetch, block/unblock, strictly validated pushes from own account only, `<blocked/>` bounces reported. | 🔵 MOSTLY |
| XEP-0198 | **Stream Management.** Enable/resume (also inline in SASL2), durable-gated acks, replay of unacked stanzas; a held resume id is always offered, so the server's `<failed h/>` trims the replay. | 🔵 MOSTLY |
| XEP-0199 | **XMPP Ping.** Answers pings and advertises the feature; pings the server as keepalive when there is no stream management; pings rooms for MUC self-ping. | 🔵 MOSTLY |
| XEP-0201 | **Message Threads.** `<thread parent/>` sent, parsed, stored and paged; per-chat thread lists. | 🔵 MOSTLY |
| XEP-0202 | **Entity Time.** Answers with the device's zone offset (±hh:mm) and UTC time (no fractions) and advertises the feature; told to roster contacts and our own resources only, like a told software version, and refused with service-unavailable to strangers, room occupants and servers. `caps time` asks a peer or the server its time and how far its clock is from ours (`offset_ms`, read at the round trip's midpoint). | 🔵 MOSTLY |
| XEP-0203 | **Delayed Delivery.** A stamp is trusted by how the stanza arrived, not by its sender-written `from`: our server's only in the offline flush after login and in the queue resent on a resumed stream (never earlier than that session's start), a room's only in its join history; never later than now. Open issue: within the offline window (at most 15 s after login) or the resume window a peer can still backdate a message with a stamp naming our server. | 🟡 WIP |
| XEP-0215 | **External Service Discovery.** STUN/TURN servers fetched for calls; credentials requested for restricted services, cached until they expire. | 🔵 MOSTLY |
| XEP-0221 | **Data Forms Media Element.** Inline `cid:` media (checked against its cid), size hints and http(s) renderings handed to the host. | 🔵 MOSTLY |
| XEP-0223 | **Private PEP storage.** Bookmarks, the mute list (`urn:libtacky:mute:0`), pinned messages (`urn:libtacky:pins:0`), drafts (`urn:libtacky:drafts:0`), the chat list's tags (`urn:libtacky:tags:0`) and read markers stored with whitelist and persistent options; never written without publish-options. The mute list, pins, drafts and tags go out as XEP-0477 items sealed to the account's own devices (`urn:libtacky:sealed:1`). | 🔵 MOSTLY |
| XEP-0227 | **Portable Import/Export.** Export and import of the whole installation, plain or sealed with Argon2id and XChaCha20. | 🔵 MOSTLY |
| XEP-0231 | **Bits of Binary.** `<data/>` taken only when its bytes hash to its cid, for thumbnails, CAPTCHA and command images; our cids served and missing ones fetched over IQ and cached for max-age. | 🔵 MOSTLY |
| XEP-0234 | **Jingle File Transfer.** Push offers over a data channel with IBB fallback; the hash verified before a file is kept, a file with no hash we can compute kept marked unverified; a file can be requested again (served only to the full JID it went to) and an interrupted receive resumes with `<range/>` (`file request_direct` asks for the rest); `file <Update>`'s `transport` says which transport carried it (p2p or ibb). Reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"): the account's transport order, `jinglefile set_transports` and `transports` (a list over datachannel, ice-udp, socks5 and ibb), with the SOCKS5 transport of XEP-0260. XEP-0096 SI file transfer, which this replaces, is obsolete and not planned. | 🔵 MOSTLY |
| XEP-0237 | **Roster Versioning.** The roster get carries the stored `ver` (`""` on the first fetch) where the server advertised `urn:xmpp:features:rosterver` after authentication, and on a Bind 2 session, which sees no post-auth features; an empty result keeps the stored roster, a full one replaces it with its `ver` in one transaction, each push is applied and its `ver` stored after it. Per account, wiped with the roster and the account; `roster <Changed> -action clear` follows either answer. Not sent to a server that does not version. | 🔵 MOSTLY |
| XEP-0245 | **The /me Command.** A body beginning `/me ` (the space included) is marked `Message.me` in 1:1 chats, PMs and rooms, a correction judged by its new body; styling is parsed from the text after the command; notifications and the chat list's last line read `* <name> <rest>`; `message send` sends the command as typed. | 🔵 MOSTLY |
| XEP-0249 | **Direct MUC Invitations.** Sent and received, feature advertised, malformed invitations dropped. | 🔵 MOSTLY |
| XEP-0260 | **Jingle SOCKS5 Bytestreams Transport.** The s5b transport (direct and proxy candidates over XEP-0065, `socks5` in `jinglefile set_transports`' order and in `file <Update>`'s `transport`): reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). Wanted for direct transfers that fail ICE: a proxy relays where the data channel never connects, and a transport-replace to it comes before IBB. Nothing advertises `urn:xmpp:jingle:transports:s5b:1`. | 🔴 TODO |
| XEP-0261 | **Jingle IBB Transport.** IBB for file transfer, including transport-replace after ICE failure; the responder's block-size is honoured. | 🔵 MOSTLY |
| XEP-0264 | **Thumbnails.** Inline `cid:` thumbnails (≤ 160 px, 64 KiB) in SIMS and SFS shares; Jingle offers name theirs by cid, fetched over BoB. | 🔵 MOSTLY |
| XEP-0272 | **Multiparty Jingle (Muji).** Group calls as a mesh of Jingle sessions to the participants' real JIDs, in a group chat (Movim-style) or in a hidden members-only room of the call's own (Dino-style): `<preparing/>`, the room's payload types intersected by codec, the joiner calling those in, our show and status kept on the Muji presence; an initiate that overtakes its sender's presence is held until it arrives, participants who announced at once are connected after a wait, crossing initiates settled by the lower sid, a leg that drops while both stay in dialled again; a call invite followed or asked about only when its room is on a service the chat could have used and has a hosted call's shape; semi-anonymous rooms warned about; a self-view for the whole call on backends with a shared camera. Missing: not verified against Dino, Movim or Conversations; no OMEMO-sealed DTLS on legs (no JMI to announce a device); on datachannel the camera reaches one participant; admitted members cannot admit others once the starter has left. | 🟡 WIP |
| XEP-0277 | **Microblogging over XMPP.** Deferred. Posts as Atom entries on the account's `urn:xmpp:microblog:0` PEP node, read by contacts through `+notify` and by others through a subscription, each with a comments node of its own (`urn:xmpp:microblog:0:comments/<id>`); replies by `<thr:in-reply-to/>`, reposts by `<link rel='via'/>`. `microblog publish`, `retract`, `posts`, `comments`, `comment`, `subscribe`, `unsubscribe`, the events `<Post>`, `<Retracted>` and `<Comment>` and the type MicroblogPost: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"); no `urn:xmpp:microblog:0+notify` is advertised. | 🔴 TODO |
| XEP-0280 | **Message Carbons.** Enabled per session (or through Bind 2); only own-bare-JID wrappers unwrapped, OMEMO carbons included. | 🔵 MOSTLY |
| XEP-0293 | **RTP Feedback.** `rtcp-fb` and `trr-int` mapped between SDP and Jingle. | 🔵 MOSTLY |
| XEP-0294 | **RTP Header Extensions.** `extmap` mapped to `rtp-hdrext` both ways: id, direction (as `senders`), parameters, session-level `extmap-allow-mixed`; out-of-range ids refused. | 🔵 MOSTLY |
| XEP-0297 | **Stanza Forwarding.** Forwarded wrappers for carbons and MAM; user-visible forwards, whose delay, author and peer are read like a sent forward's. | 🔵 MOSTLY |
| XEP-0298 | **Coin.** Conference information in Jingle: who is in a call and what each sends. Dino has it in part, for its group calls. Wanted only to interoperate with those; libtacky's group calls are XEP-0272 Muji. | 🔴 TODO |
| XEP-0300 | **Hash Functions.** sha-256, sha-512, sha3-256 and sha3-512 computed and advertised; every received hash in a function we compute is checked before a file is kept, a file with none kept marked unverified; expected hashes are kept per sender, so one sender's bogus hash cannot block another's file. Missing: BLAKE2b; builds without tackycrypto compute sha-256 alone; outgoing hashes are always sha-256. | 🟡 WIP |
| XEP-0308 | **Last Message Correction.** Own corrections; peers' accepted by bare JID or occupant-id; corrections arriving before their target held and applied, chains followed; feature advertised. | 🔵 MOSTLY |
| XEP-0313 | **Message Archive Management.** Account and room archives, RSM paging, catch-up, hole tracking, form discovery; results naming no open query dropped. A complete page that clears a hole answers the local rows the hole hid. | 🔵 MOSTLY |
| XEP-0317 | **Hats.** Named roles beyond MUC's own (a room's "teacher" or "staff"), shown as badges beside occupants. Conversations has it in part. Wanted for those badges; low priority. | 🔴 TODO |
| XEP-0319 | **Last User Interaction.** Reads contacts' idle time and sends our own in presence; `urn:xmpp:idle:1` advertised. | 🔵 MOSTLY |
| XEP-0320 | **DTLS-SRTP in Jingle.** Fingerprint and setup role, optional OMEMO sealing, SAS. | 🔵 MOSTLY |
| XEP-0333 | **Chat Markers.** markable/received/displayed in 1:1 chats, sent only to those who see our presence; archived markers applied on catch-up; own devices' markers move the read point. | 🔵 MOSTLY |
| XEP-0334 | **Message Processing Hints.** `no-store` on chat states, `store` on retractions, reactions, receipts, markers, JMI and every OMEMO message carrying a payload; received hints never drop local history. | 🔵 MOSTLY |
| XEP-0338 | **Jingle Grouping.** Every SDP group mapped to and from Jingle `<group/>`, limited to the session's contents. | 🔵 MOSTLY |
| XEP-0339 | **Source-Specific Media.** `ssrc` and `ssrc-group` mapped to and from `<source/>`, 32-bit ssrcs only. | 🔵 MOSTLY |
| XEP-0343 | **WebRTC Data Channels in Jingle.** Data-channel transport, used for file transfer. | 🔵 MOSTLY |
| XEP-0352 | **Client State Indication.** `<active/>`/`<inactive/>` when offered, re-sent after resume. | 🔵 MOSTLY |
| XEP-0353 | **Jingle Message Initiation.** propose/ringing/proceed/reject/retract/finish; `<accept/>` or another of our devices answering stops the ring; retract after proceed, §3.6 tie-breaking, stale offline proposes not rung. (the age read only from a stamp the message module trusts: our server's inside the offline or resume window, never the caller's own) | 🔵 MOSTLY |
| XEP-0357 | **Push Notifications.** Enable (node required)/disable with publish-options, targets re-registered each session; encrypted push envelopes opened for the host. apush registrations (anotherim-server's mod_apush, the apushd App Server) carry the user's own mute lists (`apushMuted`, `apushMentionsOnly`, never a bookmark's XEP-0492 setting), re-sent when they change; the sealed summary names the chat as the user's roster or bookmarks do. | 🔵 MOSTLY |
| XEP-0359 | **Stanza IDs.** `origin-id` on everything we send; `stanza-id` trusted only when `by` is our account or the room and that archive advertises `urn:xmpp:sid:0` or MAM. | 🔵 MOSTLY |
| XEP-0363 | **HTTP File Upload.** https-only slots, PUT header allow-list, max-file-size read from the upload form only; empty files refused. | 🔵 MOSTLY |
| XEP-0364 | **OTR.** OTR v3 secret chats with SMP: `otr start`, `end`, `forget`, `state`, `fingerprint`, `verify`, `smp_start`, `smp_answer`, `smp_abort`, `resources`, `pull`, the events `<State>`, `<SmpRequest>`, `<SmpResult>`, `<Ended>`, `<Error>`, the types OtrTrust, OtrState, OtrStateReply and OtrSmpResult, `ChatEntry.kind` `secret` with `otr_state`/`otr_trust` and `Message.encryption` `otr`: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). A secret chat will be a chat of its own bound to the peer's full JID, its lock in three states (unverified; verified by SMP; verified manually by fingerprint), with no server history and no carbons (no-store, no-permanent-store and no-copy hints and `<private/>`), its history kept on the device only. The working implementation lives on branch `otr-v3-secret-chats`. | 🔴 TODO |
| XEP-0367 | **Message Attaching.** `<attach-to/>` naming an earlier message, as Dino has it in part. Read for XEP-0447's late sources only (`ParseLateSources` in message.tcl: the author checked as for a correction, an encrypted share's sources taken only from inside the same encryption). Missing: sending (`SendLateSources` exists but the host cannot call it) and attaching anything else. | 🟡 WIP |
| XEP-0368 | **SRV for Direct TLS.** `_xmpps-client` and `_xmpp-client` merged, direct TLS with ALPN, fallback. | 🔵 MOSTLY |
| XEP-0372 | **References.** Used as the SIMS wrapper; `type='mention'` sent and read (code-point ranges, kept past reply quotes); nick mentions match punctuated nicks; feature advertised. | 🔵 MOSTLY |
| XEP-0377 | **Spam Reporting.** `blocking report` with a reason (spam, abuse), text and stanza ids: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0379 | **Pre-Authenticated Subscription.** CSPRNG invite tokens with expiry, strict `xmpp:` URI decoding, auto-approve and reciprocate (by pre-approval when offered). | 🔵 MOSTLY |
| XEP-0380 | **Explicit Message Encryption.** A message encrypted with something this client cannot read (OpenPGP, OTR, an unknown method) is stored as a notice naming it; the hint is never trusted for the lock state. Every OMEMO message with a payload carries the hint naming the profile sent (0.3, the only one this release sends). | 🔵 MOSTLY |
| XEP-0384 | **OMEMO.** OMEMO 0.3 (`eu.siacs.conversations.axolotl`) in 1:1 chats, members-only non-anonymous rooms (failing closed when a member cannot be reached), room PMs, carbons and MAM; every message with a payload carries the spec's fallback body, an EME hint and `<store/>`; a 1:1 chat with no choice of the user's is encrypted when the peer announces OMEMO (or ever did here, so a server cannot downgrade it) and plaintext when every list is known empty, an explicit choice always winning (`omemo chat_state`, `<ChatState>`); BTBV/manual trust, devices' last seen, healing, heartbeats, pre-key refill, own devices pruned when their bundle is gone or after 90 idle days (time offline not counted). A new device publishes its bundle before listing itself; a peer's device list failing with a transient error and a bundle not there yet are asked for again; a message arriving before this device has an identity becomes a placeholder. OMEMO 2, the protocol the current XEP-0384 defines, is not implemented: its code over libomemo-c went with that library when OMEMO moved to the Rust ratchet (`tacky-omemo`, 2026-10-07), the records keep a profile per session and per device for it, and a `:2` message reads as one not keyed for this device. An install from before that move comes up with a new OMEMO identity and device id, since the old library's records are not migrated. A profile from 0.9.9-alpha1 is to be wiped on upgrade; `omemo own_devices` lists the identities our account has published under either version, and `wipe_own_device` / `wipe_own_devices` remove them from the server, OMEMO 2's included. Our own device list failing with a transient error is asked for again and never republished with this device alone; a device-list event carrying no list is read back from the server; a reply to a fetch from before a reconnect (a refused resume included) is ignored; a bounced (type=error) message is never decrypted. | 🟡 WIP |
| XEP-0385 | **SIMS.** Media metadata, thumbnail and sources beside OOB; preferred on receipt; the advertised hash checked on download. Voice and video notes are told by a `<length/>`, sent only for them. | 🔵 MOSTLY |
| XEP-0386 | **Bind 2.** Inline bind with `<tag/>`, SM and carbons enabled inline; roster versioning kept on such a session. | 🔵 MOSTLY |
| XEP-0388 | **SASL2.** authenticate/challenge/success with user-agent and inline features; RFC 6120 fallback. | 🔵 MOSTLY |
| XEP-0390 | **Entity Capabilities 2.0.** Caps with several hash functions and no SHA-1. Conversations has it; Monal does not mean to. Low priority: servers still key on XEP-0115, which libtacky has. | 🔴 TODO |
| XEP-0391 | **Jingle Encrypted Transports.** AES-128-GCM for Jingle file transfer, sent direct only to a device advertising JET and JET-OMEMO (else uploaded); a misnamed `<security/>`, a key from an untrusted device or a bad GCM tag refused. | 🔵 MOSTLY |
| XEP-0392 | **Consistent Color Generation.** SHA-1 angle and HSLuv; the spec's test vectors pass. | 🔵 MOSTLY |
| XEP-0393 | **Message Styling.** Bodies parsed into styled blocks and spans; unstyled hint; size and depth limits. Characters XML 1.0 forbids are dropped from a body on send and edit instead of failing the send. | 🔵 MOSTLY |
| XEP-0394 | **Message Markup.** Styling as structured spans beside the body instead of XEP-0393's characters in it. Dino has it in part. Wanted at most on receipt, for Dino's messages; XEP-0393 stays what libtacky sends. | 🔴 TODO |
| XEP-0396 | **JET-OMEMO.** The JET key sent in an OMEMO 0.3 key-transport message, only to a device advertising JET and JET-OMEMO; refusal paths tested. | 🔵 MOSTLY |
| XEP-0398 | **Avatar to vCard Conversion.** Detects server conversion; otherwise mirrors the PEP avatar into the vCard. | 🔵 MOSTLY |
| XEP-0401 | **Ad-hoc Account Invitation Generation.** `register invite` answering the server-made invite link for a new user: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0402 | **PEP Native Bookmarks.** Private publish-options, notifying retract, autojoin (toggles and retractions join or leave), purge/delete handled, foreign extensions kept. | 🔵 MOSTLY |
| XEP-0410 | **MUC Self-Ping.** Pings joined rooms after stream resumption and idle rooms during a session; answers read as the XEP says (`item-not-found` still joined unless the room's disco#info says it is gone, which is reported Left and autojoin rejoins; transient errors retried, stale answers ignored). | 🔵 MOSTLY |
| XEP-0420 | **Stanza Content Encryption.** The SCE envelope of OMEMO 2 (content, padding, `<time/>`, `<to/>`, `<from/>`). Implemented over libomemo-c until 2026-10-07 and gone with its OMEMO 2 profile when OMEMO moved to the Rust ratchet; nothing sends or reads an envelope, and an envelope met in a message is only recognised as encrypted content. Wanted with OMEMO 2. | 🔴 TODO |
| XEP-0421 | **Occupant IDs.** Used for own-message detection, reactions, corrections and retractions; trusted only where the room's disco#info advertises it. | 🔵 MOSTLY |
| XEP-0424 | **Message Retraction.** Retract own 1:1, PM and room messages (rooms by stanza-id), honour peers' (in rooms by occupant-id); early retractions held until their target arrives; stored rows become tombstones; feature advertised. | 🔵 MOSTLY |
| XEP-0425 | **Message Moderation.** Moderators retract by stanza-id, in the current and legacy protocols; only the room's retractions are honoured, with moderator and reason. | 🔵 MOSTLY |
| XEP-0426 | **Character Counting.** Fallback offsets counted in Unicode code points. | 🔵 MOSTLY |
| XEP-0428 | **Fallback Indication.** Fallback marking and stripping for replies, shares, forwards and retractions; overlapping spans merged, malformed ones skipped; feature advertised. | 🔵 MOSTLY |
| XEP-0431 | **Full Text Search in MAM.** Search the remote archive, the local store, or both; support read from the MAM form or the archive's disco#info. | 🔵 MOSTLY |
| XEP-0440 | **SASL Channel-Binding Type Capability.** The server's `<sasl-channel-binding/>` types decide which -PLUS mechanism is used; a list naming only types this stream lacks gets unbound SCRAM (gs2 `n`) when it names `tls-server-end-point`, and is refused otherwise (rule 6). | 🔵 MOSTLY |
| XEP-0441 | **MAM Preferences.** Not started; wanted for the archive-off privacy switch. | 🔴 TODO |
| XEP-0444 | **Message Reactions.** Full reaction set sent; each reaction one emoji (every fully-qualified Unicode 17 sequence accepted); per-sender last-writer-wins storage; rooms keyed by occupant-id. | 🔵 MOSTLY |
| XEP-0445 | **Pre-Authenticated In-Band Registration.** `xmpp:[user@]domain?register;preauth=TOKEN` invitations read strictly (`account parse_uri` says what a link does, the `ibr=y` roster form included); `register connect -preauth`, or the token `account add_from_uri` holds for the domain, sends `<preauth xmlns='urn:xmpp:pars:0'/>` before asking for the form where the server offers the `urn:xmpp:ibr-token:0` stream feature (a refused token is the server's error; without the feature the form is asked for without it), and the user name the link names is filled in. Generating invitations is XEP-0401's, reserved. | 🔵 MOSTLY |
| XEP-0446 | **File Metadata.** media-type, name, size, date, desc, width, height, duration, hashes, thumbnail, written and read. | 🔵 MOSTLY |
| XEP-0447 | **Stateless File Sharing.** `<file-sharing/>` with url-data or encrypted sources; sources attached later by the share's author are read (only a share with no `<sources/>` waits for them; one whose sources we cannot fetch leaves the SIMS, OOB or aesgcm url beside it in charge); advertised hashes checked on download; feature advertised. Missing: sending late sources (the code exists but the host cannot call it). | 🟡 WIP |
| XEP-0448 | **Encrypted File Sharing.** aes-256-gcm sources are read in shares, and a file whose hash or GCM tag fails is refused. They are sent only inside an OMEMO 2 envelope, which this release does not speak: encrypted files go out as an OMEMO 0.3 `aesgcm://` body. | 🟡 WIP |
| XEP-0449 | **Stickers.** `stickers packs`, `import_pack`, `remove_pack`, `send` and `<PacksChanged>`: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). A received sticker shows as the plain XEP-0447 file share it is. | 🔴 TODO |
| XEP-0450 | **Automatic Trust Management.** With XEP-0434 Trust Messages: OMEMO trust synced between our own devices, the chain of trust a linked device inherits. `omemo set_auto_trust`, `auto_trust` and `<TrustSynced>` (the module `autotrust` until 2026-10-07): reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0452 | **MUC Mention Notifications.** Mentions pushed to members not joined; `message <Mentioned>`: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented") (see XEP-0513). | 🔴 TODO |
| XEP-0453 | **DOAP usage in XMPP.** A machine-readable description of a project and the XEPs it supports, which xmpp.org's software list reads. Dino publishes one. libtacky's is schema/tacky.doap, generated from this table (`python3 tools/doap.py > schema/tacky.doap`, `make doap`; `--check` says whether it is current). Missing: listing it on xmpp.org. | 🟡 WIP |
| XEP-0454 | **OMEMO Media Sharing.** `aesgcm://` encrypted upload and download (12- and 16-byte IVs), the GCM tag checked when a download lands, files kept encrypted at rest unless `keep_attachments_decrypted` is set. The only encrypted-file path in this release. No log keeps an `aesgcm://` URL's key, at any level: one redaction (`tacky::redact`, tacky/xmpp/client/redact.tcl) blanks the fragment, of the URL in any case of its scheme, JSON-escaped (`aesgcm:\/\/`) or percent-encoded (`aesgcm%3A%2F%2F`, `%23`), in every record before any sink sees it (the `-debug-file` / `log set_file` file, stderr, `log read`, an embedder's `-logproc`), in the verbose stanza in/out dumps, in the debug tap's stanzas and in error traces; every stanza dump blanks a XEP-0448 source's `<key/>` and `<iv/>`; a dump of a decrypted OMEMO message shows its tags and routing only, never its body or content. Error traces, the backend's and the Tcl front end's own (tests/driver), blank a message's `-body` and `-desc`, the passwords and tokens and the URL's key wherever they are quoted, the error's own message included (values under four characters only where named). Tested end to end at verbose level over the real connection: an OMEMO file and text received, sent and downloaded, beside a file sent in the clear and a host's log line naming a URL (test_omemo_client.tcl). Not covered: a received message's decrypted text quoted inside an error message that names it under no argument (the trace redaction knows a text only by the argument or key that carries it). A fragment must be a 12- or 16-byte IV and a 32-byte key in hex. Debug logs and the XML console also blank a form field whose var names a password, passphrase or secret (e.g. `muc#roomconfig_roomsecret`), whatever its declared type; boolean fields are kept. | 🟡 WIP |
| XEP-0455 | **Service Outage Status.** The server's `urn:xmpp:sos:0` disco#info form: its `external-status-addresses` are kept in the account's store on every session (replaced when they change, dropped when the form goes) for the time it cannot be reached. A connect that fails with a transport error (never an auth refusal) fetches the status document once per failure burst and at most once every 5 minutes, over the library's HTTPS as the account, https addresses only, each in turn; the JSON is read tolerantly (planned, beginning, expected_end, the message in the user's `language`, else `default`, `en` or any; an empty object is the outage over) and announced as `account <ServiceOutage>`, the last one and the addresses answered by `account outage_status` (serverinfo.tcl). Missing: a status fetch while connected (the in-band signalling the XEP dropped in 0.3.0 is not wanted). | 🔵 MOSTLY |
| XEP-0461 | **Message Replies.** Replies with quoted fallback (in OMEMO chats too), code-point stripping, author-checked targets. | 🔵 MOSTLY |
| XEP-0463 | **MUC Affiliations Versioning.** A room's member list fetched again only when it changed. Dino has it. Wanted: it saves refetching the member lists of big rooms (OMEMO rooms, and MUC/Sub rooms followed without joining). | 🔴 TODO |
| XEP-0466 | **Ephemeral Messages.** Disappearing messages: `ephemeral set_timer`/`get_timer`, `<TimerChanged>`, `message <Expired>` and `Message.expires_at`: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0469 | **Bookmark Pinning.** `bookmarks pin` and `Bookmark.pinned`, the pin synced across our devices (the chat list's own pin stays local): reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0474 | **SASL SCRAM Downgrade Protection.** The server-first's hash of the offered mechanisms and channel-binding types is checked; a mismatch ends the authentication. | 🔵 MOSTLY |
| XEP-0477 | **Pubsub Targeted Encryption.** `urn:xmpp:pte:0` advertised; the `<encrypted by type/>` wrapper (pte.tcl) with `by` checked against the publisher. Two mechanisms: our own `urn:libtacky:sealed:1` (below) for the account's state nodes -- mute list, pins, drafts, tags -- which every device reads again at each connect, and OMEMO 2 (`urn:xmpp:omemo:2`, omemo.tcl `encrypt_item`/`decrypt_item`, reached internally through `pubsub encryptItem`/`openItem`), whose wrapper is checked and whose content is refused while OMEMO 2 is not spoken. Missing: the OMEMO 2 mechanism, with OMEMO 2 itself; no public method; not verified against another PTE client. | 🔵 MOSTLY |
| XEP-0478 | **Stream Limits Advertisement.** Not started; wanted so a large OMEMO bundle or file message is sized to the server's limit before it bounces. | 🔴 TODO |
| XEP-0480 | **SASL Upgrade Tasks.** UPGR-SCRAM-SHA-256 and UPGR-SCRAM-SHA-1 requested on password logins and answered (iterations capped); tasks not asked for are refused. | 🔵 MOSTLY |
| XEP-0482 | **Call Invites.** Group call invites (with a Muji room) sent to the chat a call was started from or to a contact, stored as messages (content `call_invite`) with a state (pending, joined, declined, missed, elsewhere, ended) and the call's liveness; accept, reject, retract and left patch the row (a retract only from the inviter); someone else's live invite rings (`groupcall <Invited>`), history and the archive never do. Missing: invites to a direct Jingle session (one-to-one calls use XEP-0353); not verified against other clients. | 🟡 WIP |
| XEP-0483 | **HTTP Online Meetings.** Not started; a cheap fallback for group calls on servers without Muji peers. | 🔴 TODO |
| XEP-0484 | **FAST.** HT-SHA-256-EXPR/ENDP/NONE token request (-EXPR first, -ENDP on TLS 1.2) and login, server proof checked, password fallback; rotated tokens kept for reconnects and presented past their stored expiry for the server to judge; count and invalidate sent (an invalidate on a disabled account held until it is enabled). Not done: TLS 0-RTT (optional). | 🔵 MOSTLY |
| XEP-0486 | **MUC Avatars.** Room vCard avatar fetched on join and refetched when the room announces a new hash (presence or status 104); owners set or remove it. | 🔵 MOSTLY |
| XEP-0488 | **MUC Token Invite.** Join-by-link: `muc create_invite_link`, `revoke_invite_link`, `join_by_link`: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0490 | **Message Displayed Sync.** Per-chat read point published to PEP (only where publish-options is supported) and applied forward-only. | 🔵 MOSTLY |
| XEP-0491 | **WebXDC.** `webxdc send_app`, `send_update`, `updates` and `<Update>` over the store's webxdc tables: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"); no protocol code yet. | 🔴 TODO |
| XEP-0492 | **Chat Notification Settings.** Stored in bookmark extensions, scoped to this client's identity, `<advanced/>` and foreign children kept; 0.9.9-alpha1's `conference/text`-scoped setting read as unscoped. Room alerts, `notify get` and the chat list follow our own mute policy, then this setting, then the default. | 🔵 MOSTLY |
| XEP-0493 | **OAuth Client Login.** OAUTHBEARER (RFC 7628) under SASL2 and RFC 6120 SASL, a FAST token requested inline so later sign-ins need no OAuth; the discovery dial (empty token, the server's RFC 8414 metadata URL), dynamic client registration (RFC 7591, a native client with `client_secret_post`, the secret kept in the account's store), the authorization-code grant with PKCE S256 (`account oauth_begin` answers the URL to open, `oauth_finish` trades the code; `offline_access` asked for when the metadata lists it, so a refresh token is issued), one refresh per sign-in on a refused token; a device is linked (`link_device`) from an OAuth account as from a password one. ejabberd's `X-OAUTH2` is presented when OAUTHBEARER is absent. Receiving the redirect is the host's. Not done: the metadata's `issuer` check. | 🔵 MOSTLY |
| XEP-0494 | **Client Access Management.** `clients list` (id, type, connected, first/last seen, auth, permission, user agent) and `clients revoke`; `<password-reset-required/>` explained. Asked again in Prosody's pre-XEP namespace when the server has no `urn:xmpp:cam:0`. | 🔵 MOSTLY |
| XEP-0495 | **Happy Eyeballs.** Not started; dual-stack dialing is the resolver's order today. | 🔴 TODO |
| XEP-0501 | **Pubsub Stories.** With XEP-0472: `stories publish`, `delete`, `list`, `mark_viewed`, `<Published>` and the Story type: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0503 | **Server-side Spaces.** `spaces list`, `create`, `join`, `leave`, `<Changed>` and `ChatEntry.space`: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0507 | **Jingle Content Category.** Screen sharing: `calls set_screen_share`, `<ScreenShare>` and `CallRow.category` (camera or screen): reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0509 | **Initial Authentication Pipelining.** Not started; SASL2 sent with the stream open, paired with FAST, for a faster mobile reconnect. | 🔴 TODO |
| XEP-0511 | **Link Metadata.** Link previews: `Message.link_metadata` and the `link_previews` setting (never, sender, always): reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0513 | **Explicit Mentions.** `Mention.kind` (user, everyone, role) with `jid`, `occupant_id` and `role` beside the XEP-0372 reference, and `message <Mentioned>`: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0514 | **Emoji Markup.** Custom emoji over XEP-0447; noted under the stickers module: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| XEP-0515 | **TLS Channel-Binding Downgrade Protection.** Not started; a few lines beside XEP-0474 in the SCRAM path. | 🔴 TODO |
| XEP-0518 | **Payment Required.** Experimental. A service that charges -- a room's entry fee, a bot's per-message charge, an anti-spam deposit, a registration cost -- refuses a stanza with an invoice of payment options; the user pays out of band and the stanza is retried with the proof. `payment invoices`, `get_invoice`, `pay`, `dismiss`, the events `<InvoiceRequired>`, `<PaymentPending>` and `<Receipt>`, the types Invoice, PaymentOption and Receipt: reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"); no `urn:xmpp:payment:0` feature is advertised. | 🔴 TODO |
| urn:libtacky:sealed:1 | **Sealed state items, a XEP-0477 mechanism of ours.** `<encrypted xmlns='urn:xmpp:pte:0' by type='urn:libtacky:sealed:1'><sealed ts usec>`: the item's payload under AES-256-GCM, the content key sealed (X25519) to each own device's long-lived drafts key in `urn:libtacky:drafts-keys:0` that OMEMO trusts, the whole signed by the publishing device's OMEMO identity and bound to the node and item id (chatsync.tcl's header), so the server reads nothing and can plant or move nothing; read again by every device at each connect, which an OMEMO ratchet cannot be. A device without an OMEMO identity keeps drafts and tags to itself and publishes the mute list and pins in clear. Read for one release: `urn:libtacky:drafts:1` sealed drafts and tags and clear mute lists and pins of 0.9.9-alpha3/alpha4; those devices do not read the new items (their mutes and pins show defaults until they upgrade). Missing: not verified against a second device by hand. | 🔵 MOSTLY |
| urn:libtacky:drafts:0 | **Synced drafts, no XEP.** A chat's unsent text follows the account across its devices: one item per chat in the private PEP node `urn:libtacky:drafts:0` (chatsync.tcl; `chats set_draft`/`draft`), sealed under `urn:libtacky:sealed:1`; newest stamp wins; a clear-text draft is never read. Missing: not verified against a second device by hand. | 🔵 MOSTLY |
| urn:libtacky:tags:0 | **Chat list tags, no XEP.** Telegram's folders as sets of display filters over every account's chat list at once (`tags list`, `set`, `remove`, `select`, `active`, `match`, `<Changed>`): three fixed built-ins (all, unread, groupchats) and custom tags filtering by account, JID glob, roster groups, kind and mute, each a `TagFilter` the hosts apply to their rows as `tags match` does; the custom list is the installation's and goes to every account's private node `urn:libtacky:tags:0` sealed under `urn:libtacky:sealed:1` as a draft is (tagsync.tcl), newest stamp winning; the active tag is this device's. | 🔵 MOSTLY |
| urn:libtacky:pins:0 | **Pinned messages, no XEP.** `chats pin_message`, `unpin_message`, `pinned_messages` and `<PinnedMessages>`: a chat's pins kept in the account's private PEP node urn:libtacky:pins:0 (with +notify, so every device sees a pin at once), one item for every chat naming the pinned messages by their ids, sealed under `urn:libtacky:sealed:1` (in clear from a device without an OMEMO identity); implemented by the web client's backend line (bac2add). Missing: not verified against a second device by hand. | 🔵 MOSTLY |
| urn:libtacky:poll:0 | **Reserved, no XEP.** Polls (`polls send`, `vote`, `close`, `<Updated>`, the `poll` content type, urn:libtacky:poll:0) and contact cards (`message send_contact`, the `contact` content type): reserved in the API at 0.9.9-alpha6 (the methods exist and answer "not implemented"). | 🔴 TODO |
| urn:xmpp:mucsub:0 | **ejabberd MUC/Sub** (no XEP). A room's traffic without being in it: subscribe, unsubscribe, subscriptions, subscribers, subscribe_user/unsubscribe_user, supported and subscribed; the room's messages, subject, presence, config and affiliation events unwrapped and handed to the message and MUC modules, so a subscribed room's messages, reactions, corrections and retractions land in the room chat as a joined room's do, a send to it goes out unjoined, the user-archive catch-up files the room's copy once under the room's stanza-id, the chat list shows the room from the subscription on, a kick or ban or the room's destruction ends the subscription at the room too, and the stored list is reconciled with the server's on connect. Missing: not verified against other MUC/Sub clients; Prosody has no MUC/Sub. | 🔵 MOSTLY |

## Status and tests

Alpha (0.9.9): breaking changes may still be made. Every layer is tested against in-process peers (a fake server with
real SCRAM, TLS and WebSocket on loopback). The integration suites
(`tests/integration`, 144 tests) run the client against a real server in
a container, with an OMEMO 0.3 echo bot beside it, on the build's media
backend (webrtc, the default; the call suites ran on it). On 2026-10-07, on
the tree tagged v1.0.0-alpha5, the two rigs running side by side on their own
ports:

| server | passed | failed | skipped |
|---|---:|---:|---:|
| Prosody 13 | 134 | 0 | 10 (marked `notProsody`: MUC/Sub; `separateBind`: a loss during a separate bind, which neither rig server does) |
| ejabberd 26.09 | 130 | 0 | 14 (marked `notEjabberd`: OAuth, XEP-0494, a shared-nick case; `separateBind`) |

Since alpha6 the suites were corrected where they, not the library, were
wrong: the two Prosody interrupt cases expected a separate resource bind
where Prosody 13 in the rig binds inline in SASL2 (Bind 2) as ejabberd does;
the OMEMO-bot burst case builds its chain with one echo first; the avatar
case waits for Romeo's own removal; the group-call setup sets the
datachannel hint only where that adapter is loaded. The rig itself reads the
bot's readiness from a log the bot writes, not from podman's journald, which
dropped the line under a flood twice. The group-call suites (test_groupcall,
test_groupcall_video: 39 tests) pass on both servers on the webrtc backend
(ejabberd 38 with `groupcall-int-shared-nick` skipped as `notEjabberd`,
since ejabberd relays every session's presence under a shared nick and there
is nothing to report).
Nothing has yet been verified by hand against public servers or other
clients, which is why no row above is DONE.

<!-- stats:summary -->
74,224 lines of code and 98,820 lines of tests (the table under Architecture), 5,170 of them the integration suites run against a real server; 5,992 test cases defined (below). Coverage: Tcl 99.7 % procs · Rust 99.4 % lines · C 99.8 % lines (the `make coverage-all` run on 2026-10-07 at commit `fc66bd3a`).
<!-- /stats:summary -->

The figures here and under Architecture are generated by `tools/stats.py`
(`make docs`); the coverage ones come from the last `make coverage-all`,
whose full report is `_build/cov/REPORT.md`. The test cases the tree
defines, per suite family:

<!-- stats:tests -->
| suite family | files | cases |
|---|---:|---:|
| Tacky unit suites (tests/client, tests/tcl) | 160 | 4634 |
| Tacky integration suites (tests/integration, need a server) | 22 | 148 |
| Rust: tacky-core | 38 | 257 |
| Rust: tacky-keyring | 4 | 32 |
| Rust: tacky-crypto | 8 | 54 |
| Rust: tacky-omemo | 11 | 77 |
| Tcl extensions (ext/*) | 15 | 746 |
| C: tacky-media: libtackymedia, rtc-ma, rtc-mv (ctest programs) | 41 | 41 |
| C++: tacky-media: webrtc (ctest programs) | 3 | 3 |
| **total** | **302** | **5992** |
<!-- /stats:tests -->

## How to use it

Everything builds and tests in libtacky's container image; the machine needs
only git and docker or podman.

```sh
git clone --recurse-submodules ssh://git@dev.another.im:3022/another-im/libtacky.git
cd libtacky
make all test                     # in the image: docker/run.sh docker/in-image.sh all test
make all test REQUIRE=1           # the gate
```

Calls run on one native media backend per build, never both, both of them
`tacky-media`'s implementations of one C ABI, `tacky_media.h`, under
one Tcl binding of it, `ext/media`: `MEDIA_BACKEND` is `webrtc` (the
default: `libtackymedia_webrtc.so` over a pinned prebuilt libwebrtc, beside
the archive and opened by path; what Android, iOS and Windows always use),
`datachannel` (another-rtc until 2026-10-07 and fartc before, names
`MEDIA_BACKEND` and `-media-backend` still read as datachannel for one release; libtackymedia, libdatachannel
with Opus and VP8 in process, for a build without libwebrtc: `make all test
MEDIA_BACKEND=datachannel`, with the submodule
`tacky-media/third_party/libdatachannel` checked out) or `none` (the
host's or the page's stack only). deps.mk has the details; a host names it
at run time with `-media-backend webrtc|datachannel|host|remote|auto`.

Every `make` target runs in the image: on the host, `make <goals>` starts
`docker/run.sh docker/in-image.sh <goals>` with the command line's variables
(the Windows slice's `win-*` goals: the windows image). A make already in a
container, a client's build image included, or under another make runs its
recipes where it is. Not wrapped again, since each already is container
launches with all its work inside: `docker-windows` and the integration runs
that start their server (`test-tacky-prosody`, `test-tacky-ejabberd`,
`test-integration`; the suites run in the image through
`tests/servers/in_image.sh`). Really on the host: `help`, the iOS and macOS
slices (Xcode only runs on a Mac) and the android ones (a client's android image builds
them). `HOST=1` runs a target on the host anyway.

| target | what it does |
|---|---|
| `make`, `make dist` | build everything; `dist/libtacky.a` |
| `make tackyd-json` | `dist/tackyd-json`, the daemon: `libtacky.a` behind length-prefixed JSON on stdin/stdout |
| `make tackyd` | `dist/tackyd`, `libtacky.a`'s interpreter running a script or an appended program (`make test-tackyd`) |
| `make floor` | every extension a machine's own Tcl can load (`_build/ext/`), the Rust crates, OMEMO, the one media backend |
| `make media`, `make webrtc`, `make tacky-media` | the native media backend `MEDIA_BACKEND` names, from `tacky-media`, with the binding `ext/media` in `_build/ext/media/`: `webrtc` (default; `dist/libtackymedia_webrtc.so`) or `datachannel` (libtackymedia beside the binding); `none` for a build without one |
| `make test` | every suite that needs no server (`floor-test`: Rust, the extensions, Tacky's own 4,000-odd Tcl tests, `test-build`, `check-api`) |
| `make test-tacky-prosody`, `make test-tacky-ejabberd` | the integration suites against a server the target starts in a container, with the OMEMO bot; `make test-integration` against one already running |
| `make coverage-all` | the whole-tree coverage run (`_build/cov/REPORT.md`; `make stats` then writes the README's numbers) |
| `make host-web` | what anotherim-js builds against (`libtacky.a`, the wasm backend, `api.ts`) |
| `make host-swift` | on a Mac: `AnotherTacky.xcframework` and `TackyWire.swift` |
| `make docker-windows` | from the host: `dist/libtacky-win.a` (MinGW-w64) and `dist/libtackymedia_webrtc-win.dll` in the Windows image (`docker/windows.Dockerfile`) |
| `make webrtc-android`, `make webrtc-macos` | the webrtc library for Android arm64 (with libwebrtc's `webrtc.jar`) and for macOS, into `dist/`: in an image with the NDK, on a Mac |
| `make gen-api`, `make check-api` | regenerate / check everything generated from the schema |
| `make docs` | `dist/HANDBOOK.md` (the handbook: how to run the backend, every module's signatures, the guides), the README's generated sections and the Rust API docs (rustdoc, not committed) |
| `make help` | every target, and where each one runs |

A host links `embed/tacky.h`:

```c
tacky *tacky_create(const char *const *backend_args, tacky_emit_fn emit, void *ud);
void   tacky_send(tacky *t, const char *json, size_t len);   /* ["module","method",{args},token] */
void   tacky_destroy(tacky *t);                              /* replies and events arrive at emit */
```

The clients nest libtacky as `tacky/`, or use a sibling checkout:
`libtacky/`, `anotherim-js/` and `anotherim-swift/` side by side.
