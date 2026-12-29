# tacky::backend account list ?-command $cmd?
# tacky::backend account exists -acc $jid ?-command $cmd?
# tacky::backend account add -acc $jid ?-password ...? ?-domain ...? ?-username ...?
#                            ?-websocket_url ...? ?-host ...? ?-port ...?
#                            ?-tls starttls|direct? ?-proxy socks5://...? ?-tor 0|1?
#                            ?-i2p 0|1? ?-sasl2 0|1|""? ?-confirm_downgrade 0|1?
#   creates account if new; updates fields if it already exists
# tacky::backend account add -acc $jid -token $t -token-mechanism $m -user-agent-id $ua
#                            ?-websocket-url ...?
#   the linked-device form: no password, a FAST token instead (see below);
#   on an existing account the token replaces the row's with its mechanism
#   and user-agent id, its expiry and count start over, and a pending
#   invalidate_fast_token request goes with the old token
# tacky::backend account add -acc $domain -anonymous 1 -nick $nick
#                            ?-websocket_url ...? ?-host ...? ?-port ...?
#                            ?-tls starttls|direct? ?-proxy socks5://...? ?-tor 0|1?
#                            ?-i2p 0|1?
#   the anonymous form (since 1.3.0-rc1): a guest's account on the
#   server's domain, kept in memory only (see Anonymous accounts below)
# tacky::backend account add -acc $jid -oauth_token $t ?-oauth_refresh_token $r?
#                            ?-oauth_token_endpoint $u? ?-oauth_client_id $c?
#                            ?-oauth_client_secret $s?
#   the OAuth form (XEP-0493): no password, an access token the host
#   obtained itself instead (see OAuth below)
# tacky::backend account add_from_uri -uri xmpp:...?login;token=..;ua=..;mech=..;ws=..;omemo=..;ofp=..;osec=..
#   the same, from the URI a QR code carries; returns the JID. For an
#   account already here it links the device again: the token, its
#   mechanism and the user-agent id replace the row's (see add)
# tacky::backend account add_from_uri -uri xmpp:[user@]domain?register;preauth=TOKEN
#   an XEP-0445 invitation: no account is made (the user registers it),
#   the token is held for the domain, for the next `register connect` to
#   it, with the user name the link names; returns that JID, or the domain
# tacky::backend account parse_uri -uri $uri
#   what an xmpp: link does, before the host acts on it:
#   {action login|register|roster jid J domain D username U preauth T
#    ibr 0|1 name N} (see LinkUri below)
# tacky::backend account link_device -acc $jid ?-device-name N? ?-timeout MS?
#                            -command $cb ?-onerror $ecb?
#   asks the server for a token a second device can sign in with; the
#   result is {jid token ua mech ws uri omemo_device omemo_fingerprint},
#   `uri` being what to show as a QR code; with an OMEMO identity here the
#   link also carries this device's id and key and a one-time secret, and
#   the two devices end up verified for each other (link.tcl), the
#   id and key answered as omemo_device and omemo_fingerprint (0 and "" when
#   not). Errors: no password or OAuth token held, sign-in refused, the
#   server offers no FAST (XEP-0484) token for HT-SHA-256-NONE, timeout.
# tacky::backend account check_password -acc $jid -password P -command $cb ?-onerror $ecb?
#   whether the server takes P, asked on a stream of its own; stores
#   nothing: {valid 0|1 condition C reason T}, an error when it could not
#   be found out (since 1.5.0; CheckDone)
# tacky::backend account oauth_begin -acc $jid ?-client_name N? ?-client_uri U?
#                            ?-redirect_uri R? ?-client_id C? ?-authorization_endpoint URL?
#                            -command $cb ?-onerror $ecb?
#                            ?-proxy socks5://...? ?-tor 0|1? ?-i2p 0|1? ?-websocket_url wss://...?
#   learns the account's authorization server and answers {url state flow
#   redirect_uri oauth_pending}: the URL for the host to open in a browser,
#   the sign-in for a host restarted before the browser comes back to carry
#   (secret: it holds the PKCE verifier; since 1.2.16), `flow` code
#   (XEP-0493: OAUTHBEARER, RFC 8414, PKCE) or implicit (ejabberd's own
#   page and X-OAUTH2). Errors: the server offers neither OAUTHBEARER nor
#   X-OAUTH2, its metadata or authorization page cannot be found, client
#   registration refused.
# tacky::backend account oauth_finish -acc $jid -url U -command $cb ?-onerror $ecb?
# tacky::backend account oauth_finish -acc $jid -code C -state S -command $cb ?-onerror $ecb?
#                            (either form ?-oauth_pending P?: the sign-in oauth_begin answered,
#                            for a process that did not begin it; since 1.2.16)
#   takes what the redirect brought back -- the whole URL the browser came
#   back to, or its code and state -- exchanges a code for the account's
#   tokens or takes the access token ejabberd's page issued, stores them
#   (making the account when there is none) and signs in; answers the bare
#   JID. Errors: no sign-in under way, the state does not match, the
#   authorization server answered an error, the token endpoint refused.
# tacky::backend account user_agent_id -acc $jid
#   this device's XEP-0388 id for the account, made on first use and kept
# tacky::backend account store_fast_token -acc $jid -token $t -mechanism $m ?-expiry $e?
# tacky::backend account clear_fast_token -acc $jid ?-token $t?
# tacky::backend account fast_token_used -acc $jid -token $t -count $n
#   what the connection does with a `fast_token` / `fast_token_rejected` /
#   `fast_token_used` event
# tacky::backend account invalidate_fast_token -acc $jid
#   the next sign-in invalidates the FAST token and asks for another; an
#   enabled account reconnects for it. Answers 0 when there is no token.
# tacky::backend account remove -acc $jid
#   error: account doesn't exist
# tacky::backend account inspect_conversations_backup -path $file
#   what a Conversations backup (.ceb) says before its password:
#   {version app jid created exists omemo_device} (conversations-import.tcl;
#   omemo_device, since 1.4.1, the device id of the OMEMO identity the
#   account has here, 0 for none)
# tacky::backend account import_conversations_backup -path $file -password $pw
#                            ?-omemo keep|replace? ?-replace_omemo 0|1? ?-enable 0|1?
#   the account, its history and its OMEMO device out of a Conversations
#   backup (conversations-import.tcl); an OMEMO identity of another device here is
#   kept and the import refused ({TACKY CEB OMEMO_CONFLICT}) unless
#   -omemo replace (or -replace_omemo 1, its older name) replaces it or,
#   since 1.4.1, -omemo keep imports the messages and chats alone and
#   leaves every OMEMO row here as it is. Answers {acc created app
#   messages duplicates chats skipped omemo device sessions devices}
#   (omemo imported, replaced, kept, left_out or none);
#   <ConversationsImported>. With
#   -command (the wire's) it runs as a job that yields to the event loop
#   between slices of rows and answers -command when it is over,
#   <ConversationsImportProgress> {acc path phase done total} meanwhile;
#   one at a time ({TACKY CEB BUSY})
# tacky::backend account get -acc $jid ?-field $name? ?-command $cmd?
#   error: account doesn't exist, invalid field
# tacky::backend account set -acc $jid ?-password ...? ?-domain ...? ?-username ...?
#                            ?-websocket_url ...? ?-host ...? ?-port ...?
#                            ?-tls starttls|direct? ?-proxy socks5://...? ?-tor 0|1?
#                            ?-i2p 0|1? ?-sasl2 0|1|""? ?-confirm_downgrade 0|1?
#   error: account doesn't exist, invalid field, invalid port, invalid tls,
#   invalid proxy, invalid tor, invalid i2p (also a row left with tor and
#   i2p both set), invalid sasl2, and {TACKY ACCOUNT DOWNGRADE} for
#   `-sasl2 0` on an account that signed in over SASL2 without
#   -confirm_downgrade 1 (see `sasl2` below)
# tacky::backend account reset_sasl_pin -acc $jid
#   forgets what the account signed in with before (its pin, see `sasl2`
#   below): the next sign-in records it afresh. Since 1.3.8
# tacky::backend account enable -acc $jid
# tacky::backend account disable -acc $jid
# tacky::backend account disconnect -acc $jid
# tacky::backend account connect -acc $jid
# tacky::backend account disconnected -acc $jid -> 0|1
#   since 1.3.0-rc1: `disconnect` closes the account's stream now and
#   holds every dial (the client's own retries, resume, network_changed,
#   set_online, the backend's connect) as `disable` does, but for this
#   process alone: nothing is written, so the next start connects it again,
#   and `connect` connects it at once. `connect` refuses a disabled account
#   ({TACKY ACCOUNT DISABLED}): `enable` is for that. Events
#   account <Disconnected> -acc and <Connected> -acc say each; `get`'s
#   `disconnected` and `disconnected` say which accounts are held so.
# tacky::backend account certificates -acc $jid
# tacky::backend account trust_certificate -acc $jid -host $h -sha256 $fp
# tacky::backend account ignore_certificate_errors -acc $jid -host $h
# tacky::backend account untrust_certificate -acc $jid -host $h
#   the certificates the user accepted although they do not verify (below)
# tacky::backend account outage_status -acc $jid
#   XEP-0455: the server's status addresses and the last status fetched
#   from one of them (serverinfo.tcl)
#
# The account list is storage-owned: `tacky-storage` maps bare JID to id
# and holds resource/enabled/password as real columns. `username` and `domain`
# are not stored -- they are functions of the JID, and a second copy
# would be a way for them to disagree with it. They are still accepted
# and returned.
#
# `websocket_url` is an RFC 7395 endpoint (wss://host/xmpp-websocket) the
# connection dials instead of the domain's TCP port; "" means TCP. The browser
# client can only connect this way. Stored as a nullable column and handed to
# the connection as `-url` when the account is enabled.
#
# `host`, `port` and `tls` name a TCP endpoint by hand (schema v8), for a
# server whose XMPP host is not its domain: `host` is dialled in place of
# the domain (the certificate is still checked against the domain), `port`
# defaults to 5222, or 5223 when `tls` is `direct` (XEP-0368, TLS from the
# first byte) rather than `starttls` (RFC 6120, also what "" means). All
# three empty, the session looks the domain's SRV records up and falls back
# to the domain itself on 5222. Precedence, as `endpointOptions` applies it:
# `websocket_url` when set, else host/port/tls, else the lookup. A host
# named here also wins over backend's process-wide `-connect-host`.
#
# `proxy`, `tor` and `i2p` route every connection the account makes
# (proxy.tcl): `proxy` is "socks5://[user:pass@]host:port" or "" to dial
# directly, `tor` 1 goes through Tor, at `proxy` or, when that is "", at
# 127.0.0.1:9050, on circuits of the account's own, and `i2p` 1 through
# I2P's SOCKS proxy, at `proxy` or at 127.0.0.1:4447, with no login made
# up (an .i2p or .b32.i2p server is resolved there). An account goes
# through Tor or through I2P, never both: the row a write would leave with
# both set is refused. Through any of them, the
# XMPP link names the server to the proxy and looks nothing up itself (no
# SRV, no host-meta: the host named here or the domain on 5222), every HTTP
# transfer of the account (uploads, downloads, avatars, previews) goes the
# same way, and nothing falls back to a direct connection. Calls, a direct
# file transfer and group calls are refused while either is set: their ICE
# sends UDP, which a SOCKS5 CONNECT cannot carry, so the media would go
# around the proxy (calls.tcl Blocked). A change restarts an enabled
# account's connection, so nothing keeps running on the old route.
#
# `sasl2` (since 1.3.7) is the sign-in protocol, the host's "modern
# sign-in" switch, and the pin (since 1.3.8) is what keeps it. NULL, the
# default and what every row stored before 1.3.8 reads as, signs in over
# XEP-0388 SASL2 when offered and RFC 6120 SASL otherwise (the session's
# -sasl2 auto), held to the account's pin: after each sign-in the row's
# `sasl_pin` records the strongest the account reached -- SASL2 used, the
# mechanism class (PLAIN < SCRAM < SCRAM-*-PLUS), the channel binding the
# offer named, XEP-0474's h= -- and an offer below it (SASL2 gone, a weaker
# mechanism, the exporter gone, no h=) ends the sign-in before anything is
# sent, conn <AuthError> -code DOWNGRADE_REFUSED. That holds whatever
# credential is held (a password, an OAuth token, a FAST token). The first
# sign-in records on trust (a new account, and every account at its first
# sign-in after 1.3.8), so a server without SASL2 keeps working (it is
# recorded as such). A server never lowers a pin; the host does, with
# `reset_sasl_pin`, by changing the account's endpoint (websocket_url,
# host, port, tls) or by `set -sasl2 0`. 1 requires SASL2 (-sasl2
# require): a server offering none is refused before any credential is
# sent, conn <AuthError> -code SASL2_REQUIRED; the pin holds as under NULL.
# 0 signs in over RFC 6120 SASL only (-sasl2 off), for a server that cannot
# pass SASL2's rules (ejabberd with LDAP auth offers PLAIN alone yet names
# its channel-binding types), at the cost of FAST, Bind 2 and the inline
# resume; on an account whose pin says SASL2 was used it takes
# -confirm_downgrade 1 (else {TACKY ACCOUNT DOWNGRADE}) and forgets the
# pin, which RFC 6120 SASL then records afresh. Over a WebSocket the
# account names (`websocket_url`, the browser build) 1 takes SASL2 when
# offered and RFC 6120 SASL otherwise: ejabberd offers no SASL2 there, and
# that TLS binds to nothing (sasl.tcl's header); a TCP account moved to a
# WebSocket by the resolver's host-meta fallback is held to an explicit 1,
# and to its pin as far as that transport can (the mechanism floor capped
# at SCRAM; no SASL2, -PLUS or binding asked; nothing recorded). A connection column: a change reaches an enabled account's next
# dial, at once when it is offline. `link_device` is refused under 0 (its
# token is SASL2's). An anonymous account takes no `sasl2` and no pin (its
# session signs in as it always did).
#
# Device linking (XEP-0388 SASL2 + XEP-0484 FAST). A second device signs in
# without ever seeing the password: the signed-in device opens a short-lived
# extra session (`link_device`) under a user-agent id made for the new device
# and asks the server for a token bound to that id under HT-SHA-256-NONE --
# the only mechanism a device that negotiates its own TLS connection can
# present -- then shows token, id and mechanism as an xmpp: URI. The new
# device stores them (`add -token ...` / `add_from_uri`) and connects; the
# server rotates the token on every login, and the connection stores each
# new one (`store_fast_token`). `user_agent_id` is per device: a backup
# restored elsewhere loses it and gets a new one on first use, because two
# devices under one id keep invalidating each other's tokens.
#
# OAuth (XEP-0493). An account can sign in with an OAuth 2.0 access token
# instead of a password: `oauth_token`, presented by OAUTHBEARER after the
# FAST token and before any password, with `oauth_refresh_token`, the
# `oauth_token_endpoint` that renews it and the `oauth_client_id` (with
# its `oauth_client_secret`, when registration issued one) both were
# issued to. A host that has a token of its own (ejabberd's implicit grant)
# stores it with `add -oauth_token`. Otherwise `oauth_begin` dials the
# domain once only to learn its authorization server (OAUTHBEARER with an
# empty token, RFC 7628 §3.2.2), reads its RFC 8414 metadata, registers
# this client there (RFC 7591: native, the code flow, its secret sent in
# the form, client_secret_post -- Prosody's mod_http_oauth2 takes a client
# without a secret only for the implicit grant) unless it has a client id
# for it, and answers the authorization URL with a PKCE S256
# challenge (RFC 7636) and a random state; the host opens it in a browser
# and brings the code and the state the redirect carried to `oauth_finish`,
# which checks the state, trades the code and the verifier for the tokens
# and signs in. The defaults suit a native client of Prosody's
# mod_http_oauth2, which wants an https client_uri and, for a native
# client, a loopback http, private-scheme or out-of-band redirect: client
# "libtacky" (or backend's -client-name) at libtacky's home page (or backend's
# -client-uri), redirect
# urn:ietf:wg:oauth:2.0:oob, scope the server's suggestion or `xmpp`, and
# `offline_access` beside it when the metadata's scopes_supported lists it
# (Prosody issues a refresh token only under it). An https redirect (the
# browser tab's page, its own origin) registers a web client instead, which
# mod_http_oauth2 takes only with the redirect on the client_uri's host:
# such a host names its origin as -client_uri.
# ejabberd (26.09) has none of XEP-0493, RFC 8414 or RFC 7591, and no code
# grant: its tokens sign in by its own X-OAUTH2 (scope sasl_auth), issued by
# the implicit grant on its page /oauth/authorization_token, which redirects
# with access_token, token_type, expires_in, scope and state in the QUERY
# string. A discovery dial that finds X-OAUTH2 and no OAUTHBEARER answers
# so (sasl.tcl PickFailed); the page is then the host's
# -authorization_endpoint, or the first of the account's WebSocket origin,
# https://<domain> and https://<domain>:5443 (ejabberd's own HTTPS port)
# whose /oauth/authorization_token answers ejabberd's password form, and
# oauth_begin answers that page's URL with response_type token, the
# client_id (-client_id, else the client's name), the redirect, scope
# sasl_auth, a random state and jid=<the account's JID>, so the page shows
# the JID fixed and asks for the password only. The host brings the URL
# the browser came back to (`oauth_finish -url`); the token is stored as
# the account's oauth_token (no refresh token, no endpoint: ejabberd issues
# neither) and the account signs in by X-OAUTH2, a FAST token following.
# Receiving the redirect is the host's job. On a SASL2 server the first
# OAuth sign-in is also issued a FAST token, which later sign-ins use. A
# refused token is renewed once with the refresh token, and forgotten
# when there is none or the renewal fails.

# Anonymous accounts (since 1.3.0-rc1). `add
# -acc DOMAIN -anonymous 1 -nick N` makes an account that signs in to DOMAIN
# with SASL ANONYMOUS (RFC 4505): no password, no token, the JID the server
# assigns at each fresh bind (account <Ready> says it; conn <Bound> too) --
# ejabberd names it with 16 or more digits on its own domain, or as its
# anonymous_username says. The stream header names no `from`; the sign-in
# is SASL2 with an inline Bind 2 where the SASL2 offer lists ANONYMOUS
# (ejabberd with anotherim-server's patch, upstream after
# 26.09), else RFC 6120 SASL and the bind (ejabberd 26.09 offers SASL2 only
# to a stream naming a user); never FAST (sasl.tcl). The server may well let
# a guest publish to its PEP for the session (ejabberd purges it at logout);
# the client publishes nothing but OMEMO's device list and bundle: a host's call that would (push set_target,
# vcard set_nick, avatar publish, nick publish) is refused with errorcode
# {TACKY ANONYMOUS} (tacky_client RefuseAnonymous), and pubsub refuses any
# other publish to its PEP.
# The account's key stays DOMAIN -- every event's -acc, what every method
# takes -- whatever JID the server picks, so one DOMAIN has one anonymous
# account at a time; a second add updates its nick and endpoint. Nothing of
# it touches a disk: its row lives in this object (Anon), never in
# accounts.db, its client's store is a temporary file under a random key
# deleted with the client (as the call tier's), and `remove` (the guest's
# logout) forgets it all; a process that ends forgets it too. Its client
# publishes an OMEMO device for the session alone (its device list and
# bundle, since the OM round of 2026-11-28: a MUX channel is always
# encrypted) and encrypts nothing but a MUX channel's messages, reads no roster and no
# bookmarks, walks no archive of the account and registers no push; the
# nick is every room join's (muc join, mux join) when the host names
# none, and every join of a MUX room (native, voice, or a channel joined
# as a MUC room) carries MUX's <guest/> (mux-0.md 8.1): the session says
# it is a guest; `account get` and account <Ready> say `guest` 1 for it.
# A dropped connection cannot be resumed (the resume signs in first, as a
# new user): the session asks for XEP-0198 acks without resumption
# (sm.tcl EnableNode), so the server ends the old session with its link,
# and the guest signs in afresh, account <Ready> telling the new JID; it
# joins its rooms again (streams.tcl GuestRejoin), a MUX room with the token
# it first joined with (mux.tcl GuestJoins, memory only).
# A server that asks for a proof of work first (<pow/> in the features,
# guests.md G2a) has it solved by the session (sasl.tcl), conn
# <PowProgress> telling the host, POW_REQUIRED / POW_REJECTED its refusals.
# A server that offers no ANONYMOUS refuses it at the first connect:
# conn <AuthError> with -code NO_ANONYMOUS, for the host to say that guests
# cannot join on that server. Only the endpoint columns (websocket_url,
# host, port, tls, proxy, tor, i2p) and nick may be set on one; a password,
# a token or an OAuth token is refused.

# Certificates that do not verify (CERTPIN). When a connection's
# certificate is refused -- unknown issuer or self-signed, expired or not yet
# valid, a name it does not carry -- the connect fails as it always did and
# `account <CertificateUntrusted>` says so, with what a user needs to decide:
# the host (the name the certificate was checked against: the XMPP domain,
# or an HTTPS transfer's host), the reason, the leaf's SHA-256 (AB:CD:...),
# subject, issuer and validity, and `changed` when a pin for that host, or
# an exception there that has not ended, held another certificate (the case
# to warn loudly about: it is what an attacker in the middle looks like).
# The user has two answers:
#
#   trust_certificate           pin that exact certificate for that host,
#                               until removed; only it is accepted, whatever
#                               the verification said of it
#   ignore_certificate_errors   for CERT_IGNORE_SECONDS (seven days), accept
#                               the certificate the last report for that host
#                               showed; another one there is refused and
#                               reported with `changed`, and after the week
#                               the next connect fails and reports again
#
# An exception names its certificate because one for any certificate on the
# host would accept an attacker's in the middle as readily as the user's,
# without a word, and the connection would go on to authenticate. One
# stored without that name has ended (certificates.tcl decode).
#
# Either way the TLS handshake's signature is still checked (the stream
# core's certtrust.rs), so a pin cannot be satisfied by a copied certificate. Both
# live in the account's encrypted store (module state `certificate`, one key
# per host), go to the session with every connect (-tls-overrides) and to
# the account's HTTPS transfers (httptransfer.tcl) -- a pin since 1.3.8 only to
# the one of them whose refusal it answered (certificates.tcl `pin_use`; one
# taken before, or with nothing to tell, to both) -- and trusting or ignoring
# reconnects an enabled account. `untrust_certificate` forgets both for the
# host. A report is emitted once per host, fingerprint and reason until the
# user answers or the account is enabled again: the session's own retries
# would otherwise ask every few seconds. One seen before is emitted again
# when another certificate was shown for the host since, so the last shown
# is always the one ignore_certificate_errors binds to. The browser build cannot honour
# any of this -- the page's TLS is the browser's -- and says so in its UI.
#
# The same answers are kept, the same way (certificates.tcl), in two other
# places: the installation's list for the requests of no account (`setting
# trust_certificate` and the rest, setting.tcl), and an in-band
# registration's, which these methods reach when -acc names a domain a
# registration is dialling and no account (register.tcl): the event then
# carries -registration 1 and the session's -token, the answer is held for
# the domain and redialled with, and the account `add` makes there starts
# with it.

package require tacky::core
package require sha256

tacky::type tacky_account {
    option -store -default ""
    option -owner -default ""
    option -data-dir -default ""
    # backend's -client-name: the resource every account of this installation
    # binds with ("Example (Qt)"); "" keeps the tacky.<hex> kind.
    option -client-name -default ""
    # backend's -client-uri: the home page an OAuth consent page shows.
    option -client-uri -default ""
    # libtacky's own home page: the OAuth client_uri of a host that named
    # none (mod_http_oauth2 wants an https one).
    typevariable LibtackyHome https://dev.another.im/another-im/libtacky

    # -username and -domain are accepted and ignored (derived from the JID);
    # the rest are stored.
    variable valid_columns {username domain password resource enabled websocket_url
                            host port tls proxy tor i2p sasl2
                            user_agent_id fast_token fast_token_mechanism fast_token_expiry
                            fast_token_count
                            oauth_token oauth_refresh_token oauth_token_endpoint oauth_client_id
                            oauth_client_secret}
    variable derived_columns {username domain}
    # The columns a built client dials with: `set` hands them on (see set).
    variable connection_columns {password websocket_url host port tls proxy tor i2p sasl2}
    # Added by the transport when a request carries a token, not fields.
    variable transport_opts {-command -onerror -tag}
    # Words of a write, not columns: `set -sasl2 0`'s confirmation.
    variable control_opts {-confirm_downgrade}
    # The endpoint columns: a change forgets the pin (the header's `sasl2`).
    variable endpoint_columns {websocket_url host port tls}
    # The linked-device add form spells its fields as the URI does; these are
    # the columns they land in.
    variable field_aliases {-token -fast_token -token-mechanism -fast_token_mechanism
                            -user-agent-id -user_agent_id -websocket-url -websocket_url}
    # Numbering for the link sessions, which outlive the call that made them.
    variable LinkSeq 0
    # The anonymous accounts (the header's), by key: their rows, in memory
    # only: the columns a stored row has, and nick, anonymous 1 and certs
    # ({host record ...} the user answered for this session).
    variable Anon -array {}
    # What may be given or set on an anonymous account.
    variable anon_columns {websocket_url host port tls proxy tor i2p nick enabled}
    # How long ignore_certificate_errors lasts (see the header).
    typevariable CERT_IGNORE_SECONDS [expr {7 * 86400}]
    # Per account: {source host sha256 reason} of the last report emitted,
    # so the session's retries do not ask again (see the header).
    variable LastCert -array {}
    # Reports remembered per account. An HTTPS transfer reaches whatever host
    # a peer's url names, so each distinct failing host and fingerprint would
    # otherwise add one for the life of the process; 64 is far past the
    # hosts one account dials in earnest (its
    # server, its upload and proxy services), and the oldest forgotten is at
    # worst asked about once more.
    typevariable LAST_CERT_MAX 64
    # Per account: {host sha256 ...} of the certificates the reports emitted
    # showed, the newest per host, at most LAST_CERT_MAX hosts: what
    # ignore_certificate_errors binds its exception to (certificates.tcl shown).
    # Kept across enables and answers: the user answers the last one shown.
    variable CertShown -array {}
    # The accounts `disconnect` took off the network for this process
    # (1.3.0-rc1): enabled in the row, held off here until `connect`,
    # `enable` or the next start.
    variable Disconnected -array {}
    # A Conversations import is running (import_conversations_backup), and
    # the count its jobs' coroutines are named by.
    variable CebBusy 0
    variable CebSeq 0

    constructor args {
        $self configurelist $args
    }

    # The timers of a sign-in or a device link still under way would fire
    # into a module that is gone (the OAuth one after OAUTH_TIMEOUT, as a
    # bgerror naming the dead instance): cancel them with the module.
    destructor {
        foreach jid [array names OAuth] { catch {$self OAuthDrop $jid} }
        foreach link [array names Links] {
            foreach t [dict getdef $Links($link) timers {}] { catch {tacky::clock after cancel $t} }
        }
        foreach check [array names Checks] { catch {$self CheckEnd $check} }
    }

    # Storage id for a JID, or "" when the account does not exist. Never
    # creates: `exists` must not bring an account into being by asking.
    # Rows are keyed by the bare JID as `jid norm` writes it (RFC 7622: the
    # localpart and the domain without case), so the bound JID, the host's
    # spelling and a link's all find the one row.
    method Id {jid} {
        if {$jid ne "" && ![catch {jid norm $jid} n]} { set jid $n }
        $options(-store) account_find $jid
    }

    method Row {jid} {
        set id [$self Id $jid]
        if {$id eq ""} {
            set key [AnonKey $jid]
            if {[info exists Anon($key)]} { return $Anon($key) }
            return ""
        }
        return [$options(-store) account_get $id]
    }

    method Require {jid} {
        set row [$self Row $jid]
        if {$row eq ""} { error "Account doesn't exist: $jid" }
        return $row
    }

    tackymethod exists {args} {
        set jid [dict get $args -acc]
        expr {[$self Id $jid] ne "" || [$self IsAnonymous $jid]}
    }

    # ---- a Conversations backup (conversations-import.tcl) ----------------------------

    # What a Conversations backup (.ceb) says of itself before its password:
    # {version app jid created exists}, `exists` whether the account is
    # here already.
    tackymethod inspect_conversations_backup {args} {
        set info [::tacky_ceb inspect [dict get $args -path]]
        set jid [dict get $info jid]
        set exists [$self exists -acc $jid]
        dict set info exists $exists
        # The identity here, for a host to offer keep or replace before the
        # password (what the backup holds is known only after it).
        set device 0
        if {$exists && ![$self IsAnonymous $jid]
                && [$options(-owner) storage state] in {plaintext unlocked}} {
            set here [::tacky_ceb omemo_here [$options(-owner) client $jid]]
            if {$here ne ""} { set device [dict get $here device] }
        }
        dict set info omemo_device $device
        return $info
    }

    # A Conversations backup read into an account: the account made when it
    # is not here (with the backup's password, which is the account's), its
    # chats' messages added to whatever the account holds (a row here
    # already, by its ids, is not added twice), and the backup's OMEMO
    # device -- the same device id and identity, its pre-keys, sessions and
    # the trust of the peers' keys -- made this account's. An account here
    # that has an OMEMO identity of its own keeps it, and the import is
    # refused ({TACKY CEB OMEMO_CONFLICT}), unless -omemo replace (or
    # -replace_omemo 1) says to replace it, or -omemo keep says to take the
    # messages and chats alone: then nothing of the backup's OMEMO (device,
    # pre-keys, sessions, the peers' keys and trust) is written and every
    # OMEMO row here stays as it was. One that has the backup's identity
    # already keeps its own state of it. The account is taken off the network while its store is
    # written (disable) and, with -enable 1 (the default), enabled after:
    # the first connect publishes the device's bundle and list. The backup
    # is read and checked whole before anything here changes.
    #
    # A plain method with its own delivery, as link_device: with -command
    # (the wire always gives one) the import runs as a job in a coroutine
    # (CebJob), yielding to the event loop between slices of rows
    # (conversations-import.tcl Tick), so the connections and the host's other
    # requests go on; <ConversationsImportProgress> tells where it is and
    # -command gets the summary when it is over. One at a time: a second
    # is refused while one runs. Without -command or -onerror (a caller in
    # Tcl) it runs in one call and answers the summary, the progress told
    # all the same.
    method import_conversations_backup {args} {
        array set o {-command "" -onerror "" -replace_omemo "" -omemo "" -enable 1}
        array set o $args
        foreach k {-path -password} {
            if {![info exists o($k)]} { error "$k is required" }
        }
        set o(-omemo) [CebOmemoChoice $o(-omemo) $o(-replace_omemo)]
        if {$CebBusy} {
            return -code error -errorcode {TACKY CEB BUSY} "a Conversations import is already running"
        }
        if {[$options(-owner) storage state] ni {plaintext unlocked}} {
            error "storage is locked"
        }
        set CebBusy 1
        if {$o(-command) eq "" && $o(-onerror) eq ""} {
            ::tacky_ceb::Begin [list $self CebProgress $o(-path)]
            try {
                return [$self CebImport [array get o]]
            } finally {
                ::tacky_ceb::End
                set CebBusy 0
            }
        }
        coroutine ${selfns}::ceb[incr CebSeq] $self CebJob [array get o]
        return
    }

    # The import as a job: its answer to -command, or its refusal to
    # -onerror (else as error <MethodError>, as tacky_call would).
    method CebJob {o} {
        ::tacky_ceb::Begin [list $self CebProgress [dict get $o -path]]
        set failed [catch {$self CebImport $o} r opts]
        ::tacky_ceb::End
        set CebBusy 0
        if {!$failed} {
            if {[dict get $o -command] ne ""} { {*}[dict get $o -command] $r }
            return
        }
        jlog warn "the Conversations import failed: $r"
        if {[dict get $o -onerror] ne ""} {
            {*}[dict get $o -onerror] $r
        } else {
            $options(-owner) emit error <MethodError> -module account \
                -method import_conversations_backup -message $r -errorinfo $r
        }
    }

    # What -omemo and its older -replace_omemo say together: keep, replace,
    # or "" (nothing said: a conflict is refused). Both given and not the
    # same is an error, as is a value neither knows.
    proc CebOmemoChoice {omemo replace} {
        if {$omemo ni {"" keep replace}} {
            error "-omemo must be keep or replace, not \"$omemo\""
        }
        if {$replace eq ""} { return $omemo }
        if {![string is boolean -strict $replace]} {
            error "-replace_omemo must be 0 or 1, not \"$replace\""
        }
        set alias [expr {$replace ? "replace" : ""}]
        if {$omemo ne "" && $alias ne "" && $omemo ne $alias} {
            error "-omemo $omemo and -replace_omemo 1 contradict each other"
        }
        if {$omemo eq "replace" && $alias eq ""} {
            error "-omemo replace and -replace_omemo 0 contradict each other"
        }
        expr {$omemo ne "" ? $omemo : $alias}
    }

    method CebProgress {path acc phase done total} {
        $options(-owner) emit account <ConversationsImportProgress> -acc $acc -path $path \
            -phase $phase -done $done -total $total
    }

    method CebImport {o} {
        set path [dict get $o -path]
        set password [dict get $o -password]
        set choice [dict get $o -omemo]
        set enable [string is true -strict [dict get $o -enable]]
        set plan [::tacky_ceb read $path $password]
        set jid [dict get $plan jid]
        ::tacky_ceb::Phase accounts 1
        set exists [$self exists -acc $jid]
        if {$exists && [$self IsAnonymous $jid]} {
            error "$jid is a guest account here"
        }
        set omemo [dict get $plan omemo]
        set mode [expr {$omemo eq "" ? "skip" : "replace"}]
        # -omemo keep: the backup's OMEMO is left out whatever is here.
        if {$mode eq "replace" && $choice eq "keep"} { set mode keep }
        set here ""
        set wasEnabled 0
        if {$exists} {
            set client [$options(-owner) client $jid]
            set here [::tacky_ceb omemo_here $client]
            if {$here ne "" && $mode eq "replace"} {
                if {[dict get $here device] == [dict get $omemo device]
                        && [dict get $here public] eq [dict get $omemo public]} {
                    set mode keep
                } elseif {$choice ne "replace"} {
                    return -code error -errorcode {TACKY CEB OMEMO_CONFLICT} \
                        "$jid has an OMEMO identity here (device [dict get $here device]) that is not\
                        the backup's (device [dict get $omemo device]); importing would replace it"
                } else {
                    set mode replaced
                }
            }
            set wasEnabled [dict get [$self Row $jid] enabled]
            if {$wasEnabled} { $self disable -acc $jid }
        } else {
            set fields [list -password $password]
            if {[dict get $plan host] ne ""} {
                lappend fields -host [dict get $plan host]
                if {[dict get $plan port] ne ""} { lappend fields -port [dict get $plan port] }
                if {[dict get $plan tls] ne ""} { lappend fields -tls [dict get $plan tls] }
            }
            $self add -acc $jid {*}$fields
        }
        ::tacky_ceb::Tick 1
        try {
            set client [$options(-owner) client $jid]
            set summary [::tacky_ceb apply $client $plan \
                -omemo [expr {$mode eq "replaced" ? "replace" : $mode}]]
        } on error {msg eo} {
            # What was written stays (the OMEMO rows whole or not at all,
            # the messages so far: a second import adds the rest); the
            # account goes back on the network as it was.
            if {$wasEnabled && [$self exists -acc $jid]} { catch {$self enable -acc $jid} }
            return -options $eo $msg
        }
        ::tacky_ceb::Phase finishing 1
        # Since 1.4.1: replaced (another identity here gave way to the
        # backup's), left_out (keep asked where the account has none: the
        # backup's was not taken and there is none here).
        if {$mode eq "replaced"} {
            dict set summary omemo replaced
        } elseif {$mode eq "keep" && $here eq ""} {
            dict set summary omemo left_out
        }
        dict set summary acc $jid
        dict set summary created [expr {!$exists}]
        dict set summary app [dict get $plan app]
        if {$enable} {
            $self enable -acc $jid
        } elseif {!$exists} {
            $self disable -acc $jid
        }
        ::tacky_ceb::Tick 1
        $options(-owner) emit account <ConversationsImported> -acc $jid \
            -messages [dict get $summary messages] -chats [dict get $summary chats] \
            -omemo [dict get $summary omemo] -device [dict get $summary device]
        return $summary
    }

    # The key an anonymous account is kept under: the domain as `jid norm`
    # writes it.
    proc AnonKey {jid} {
        if {$jid ne "" && ![catch {jid norm $jid} n]} { return $n }
        return $jid
    }

    # 1 when JID is an anonymous account's key (the header's).
    method IsAnonymous {jid} {
        info exists Anon([AnonKey $jid])
    }

    tackymethod list {args} {
        set out {}
        foreach row [$options(-store) account_list] {
            if {[dict exists $args -enabled] &&
                [dict get $row enabled] != [dict get $args -enabled]} continue
            lappend out [dict get $row jid]
        }
        foreach key [lsort [array names Anon]] {
            if {[dict exists $args -enabled] &&
                [dict get $Anon($key) enabled] != [dict get $args -enabled]} continue
            lappend out $key
        }
        return $out
    }

    method add {args} {
        set jid [dict get $args -acc]
        if {[dict exists $args -anonymous]} {
            set anon [dict get $args -anonymous]
            if {![string is boolean -strict $anon]} { error "Invalid anonymous: $anon (0 or 1)" }
            set args [dict remove $args -anonymous]
            if {$anon} { return [$self AddAnonymous $jid $args] }
        }
        if {[dict exists $args -nick]} {
            error "-nick is an anonymous account's (-anonymous 1)"
        }
        if {![jid valid-account $jid]} {
            error "Invalid JID: $jid"
        }
        set jid [jid norm $jid]
        # The linked-device form spells its fields as the URI does.
        set fields {}
        dict for {k v} [dict remove $args -acc] {
            if {[dict exists $field_aliases $k]} { set k [dict get $field_aliases $k] }
            lappend fields $k $v
        }
        if {[dict exists $fields -fast_token]} {
            # A token is bound to the user-agent id it was issued for and to
            # its mechanism; without either it cannot be presented, so an
            # account that would never sign in is refused before the row is
            # made.
            foreach need {-fast_token_mechanism -user_agent_id} {
                if {![dict exists $fields $need] || [dict get $fields $need] eq ""} {
                    error "-token needs -token-mechanism and -user-agent-id: the token is bound to both"
                }
            }
        }
        $self ValidateFields $fields [$self Row $jid]
        set exists [$self exists -acc $jid]

        if {$exists && [dict exists $fields -fast_token]} {
            # The device linked again: a new token, from a new link, under
            # the id it was issued for. Whatever the row knew of the token
            # it replaces -- its expiry, its count, an invalidation asked
            # for it -- goes with it.
            foreach k {-fast_token_expiry -fast_token_count} {
                if {![dict exists $fields $k]} { dict set fields $k "" }
            }
            set id [$self Id $jid]
            if {[$options(-store) module_get_text $id account fast_token_invalidate] ne ""} {
                $options(-store) commit [list [::tacky::core::storage::op_module_delete \
                    $id account fast_token_invalidate]]
            }
        }

        if {!$exists} {
            # Creates the row and returns its id.
            $options(-store) account_id $jid
            # What the user answered about the server's certificate while
            # registering this account (CERTPIN, register.tcl).
            $self AdoptHeld $jid
        }

        # A row made is announced, even when what follows fails (an enable
        # whose connect throws): the account is there, and a retry would
        # find it and announce nothing.
        try {
            if {[dict size $fields] > 0} {
                $self set -acc $jid {*}$fields
            }
        } finally {
            if {!$exists} {
                $options(-owner) emit account <Added> -acc $jid
            }
        }
    }

    # The anonymous form (the header's): KEY a domain, FIELDS the rest of the
    # add. A row in memory, made or updated, and <Added> for one made.
    method AddAnonymous {jid fields} {
        if {[catch {jid norm $jid} key] || [jid username $key] ne "" || [jid resource $key] ne ""
                || ![jid valid $key]} {
            error "Invalid domain: $jid (an anonymous account is added under its server's domain)"
        }
        if {[$self Id $key] ne ""} { error "Invalid domain: $jid is an account" }
        $self ValidateAnonymous $fields
        set made [expr {![info exists Anon($key)]}]
        if {$made} {
            if {![dict exists $fields -nick] || [string trim [dict get $fields -nick]] eq ""} {
                error "-nick is required: an anonymous account joins its rooms under it"
            }
            set row [dict create jid $key enabled 0 anonymous 1 nick "" certs {} \
                resource [GenResource] user_agent_id [GenUserAgentId]]
            foreach c $valid_columns {
                if {![dict exists $row $c]} { dict set row $c "" }
            }
            dict unset row username
            dict unset row domain
            set Anon($key) $row
        }
        try {
            if {[dict size $fields] > 0} {
                $self SetAnonymous $key $fields
            }
        } finally {
            if {$made} {
                $options(-owner) emit account <Added> -acc $key
            }
        }
    }

    # The fields of an anonymous account's add or set, refused before
    # anything changes: what is no endpoint column or nick (a password, a
    # token: an anonymous session has no credential), and the endpoint
    # columns by the rules every row's are held to.
    method ValidateAnonymous {fields} {
        set endpoint {}
        dict for {key value} $fields {
            if {$key eq "-acc" || $key in $transport_opts} continue
            set field [string range $key 1 end]
            if {$field ni $anon_columns} {
                error "Invalid field: $field (an anonymous account takes no credential)"
            }
            if {$field eq "nick"} {
                if {[string trim $value] eq ""} { error "Invalid nick: an anonymous account needs one" }
                continue
            }
            if {$field ne "enabled"} { lappend endpoint $key $value }
        }
        $self ValidateFields $endpoint
    }

    # `set` on an anonymous account: the row in memory, the live client told
    # (PushConnectionColumns, as for a stored row), an enable last.
    method SetAnonymous {key fields} {
        $self ValidateAnonymous $fields
        set changes {}
        set enable ""
        dict for {k value} $fields {
            if {$k eq "-acc" || $k in $transport_opts} continue
            set field [string range $k 1 end]
            switch -- $field {
                enabled { set enable [expr {$value ? 1 : 0}] }
                nick {
                    set nick [string trim $value]
                    dict set Anon($key) nick $nick
                    set client [$self live_client -acc $key]
                    if {$client ne ""} { $client configure -nick $nick }
                }
                default { lappend changes -$field $value }
            }
        }
        if {$enable eq 0} { $self disable -acc $key }
        if {[llength $changes]} {
            set before [$self Route $Anon($key)]
            foreach {k value} $changes { dict set Anon($key) [string range $k 1 end] $value }
            $self PushConnectionColumns $key $changes $before [expr {$enable ne 1}]
        }
        if {$enable eq 1} { $self enable -acc $key }
    }

    # The linked-device form, from the URI the other device showed. Returns
    # the JID, so the caller can enable it.
    #
    # For an account this device has already, it links the device again
    # (what a refused token's conn <AuthError> -relink 1 asks the user
    # for): the link's token, mechanism and user-agent id replace the row's
    # (add), and an enabled account reconnects with them. The link's
    # endpoint is taken only for a row that holds no password and no OAuth
    # token: one that does would keep that credential beside an endpoint a
    # link named, and a server there that offers no FAST, only PLAIN, is
    # handed the password.
    #
    # An XEP-0445 invitation (xmpp:[user@]domain?register;preauth=TOKEN)
    # makes no account -- there is none until the user registers it, and
    # its password is theirs to choose -- but keeps the token for the
    # domain: the next `register connect` to it presents the token
    # (register.tcl HoldPreauth) and fills the user name in. Answers the
    # JID the link names, or its domain when it names none.
    tackymethod add_from_uri {args} {
        set uri [dict get $args -uri]
        if {![catch {::tacky::XmppUri $uri} u] && [dict get $u action] eq "register"} {
            set link [LinkUri $uri]
            if {[dict get $link preauth] eq ""} {
                error "the registration link carries no invitation token (preauth)"
            }
            $options(-owner) register HoldPreauth [dict get $link domain] \
                [dict get $link preauth] [dict get $link username]
            return [if {[dict get $link jid] ne ""} {dict get $link jid} else {dict get $link domain}]
        }
        set parsed [LoginUri parse $uri]
        set jid [dict get $parsed jid]
        set row [$self Row $jid]
        set fields [list -acc $jid \
            -token [dict get $parsed token] \
            -token-mechanism [dict get $parsed mech] \
            -user-agent-id [dict get $parsed ua]]
        if {[dict get $parsed ws] ne "" && ($row eq ""
                || ([dict get $row password] eq "" && [dict get $row oauth_token] eq ""))} {
            lappend fields -websocket-url [dict get $parsed ws]
        }
        $self add {*}$fields
        # The OMEMO verification the link carries (link.tcl), held by
        # the account's client until its identity and the other device's
        # key are in.
        if {[dict get $parsed omemo] ne ""} {
            [$options(-owner) client $jid] omemolink expect [dict get $parsed omemo] \
                [dict get $parsed ofp] [Base64UrlDecode [dict get $parsed osec]]
        }
        if {$row ne ""} {
            jlog inform "the device is linked again: a new FAST token replaces the one held" -acc $jid
            if {[dict get $row enabled]} { $self enable -acc $jid }
        }
        return $jid
    }

    # What an xmpp: link does, so the host knows which flow to start:
    # LinkUri's dict. Errors on a URI that is none of the three.
    tackymethod parse_uri {args} {
        return [LinkUri [dict get $args -uri]]
    }

    tackymethod get {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]

        if {[dict exists $args -field]} {
            set field [dict get $args -field]
            if {$field eq "guest"} { set field anonymous }
            if {$field ni $valid_columns && $field ni {anonymous nick}} {
                error "Invalid field: $field"
            }
            return [$self Field $row $field]
        }

        set result {}
        dict set result jid $jid
        foreach field $valid_columns {
            dict set result $field [$self Field $row $field]
        }
        # Whether the account is anonymous, and its nick.
        dict set result anonymous [$self Field $row anonymous]
        dict set result guest [$self Field $row anonymous]
        dict set result nick [$self Field $row nick]
        dict set result disconnected [info exists Disconnected($jid)]
        # What the account signed in with before (the header's `sasl2`):
        # whether SASL2 was used, and the weakest mechanism class a sign-in
        # may take.
        set pin [$self PinOf $row]
        dict set result sasl2_used [expr {$pin ne "" && [dict get $pin sasl2]}]
        dict set result sasl_floor [expr {$pin eq "" ? "" : [dict get $pin mechanism]}]
        return $result
    }

    method Field {row field} {
        switch -- $field {
            username { return [jid username [dict get $row jid]] }
            domain   { return [jid domain [dict get $row jid]] }
            enabled  { return [expr {[dict get $row enabled] ? 1 : 0}] }
            anonymous { return [expr {[dict exists $row anonymous] ? 1 : 0}] }
            nick     { return [dict getdef $row nick ""] }
            sasl2 {
                # NULL (auto, held to the pin) and 1 both read as on.
                if {[dict exists $row anonymous]} { return "" }
                set v [dict getdef $row sasl2 ""]
                return [expr {$v eq "" || $v ? 1 : 0}]
            }
            default  { return [dict get $row $field] }
        }
    }

    # The fields of a `set` (or an `add`), refused before anything is
    # written: an unknown column, and the endpoint columns checked at the one
    # door they come in by -- the storage stores what it is given, and a
    # port of "abc" would otherwise surface as a failed connect with nothing
    # to say why. `add` asks before it makes the row, so a refusal leaves no
    # half-made account. ROW is the account's
    # row as it stands, "" for none: what the fields leave of it is checked
    # too, so a `set -i2p 1` on a row with tor 1 is refused.
    method ValidateFields {fields {row {}}} {
        dict for {key value} $fields {
            if {$key eq "-acc" || $key in $transport_opts} continue
            if {$key eq "-confirm_downgrade"} {
                if {![string is boolean -strict $value]} { error "Invalid confirm_downgrade: $value (0 or 1)" }
                continue
            }
            set field [string range $key 1 end]
            if {$field ni $valid_columns} {
                error "Invalid field: $field"
            }
            if {$field eq "port" && $value ne "" &&
                    (![string is integer -strict $value] || $value < 1 || $value > 65535)} {
                error "Invalid port: $value"
            }
            if {$field eq "tls" && $value ni {"" starttls direct}} {
                error "Invalid tls: $value (starttls or direct)"
            }
            if {$field eq "proxy"} {
                ::tacky::xmpp::proxy::parse $value
            }
            if {$field in {tor i2p sasl2} && $value ne "" && ![string is boolean -strict $value]} {
                error "Invalid $field: $value (0 or 1)"
            }
        }
        # Tor and I2P are two routes, not one: the row the write leaves --
        # ROW's columns under the fields' -- goes through one at most.
        set on {}
        foreach field {tor i2p} {
            if {[dict exists $fields -$field]} {
                set v [dict get $fields -$field]
            } elseif {[dict exists $row $field]} {
                set v [dict get $row $field]
            } else {
                set v ""
            }
            if {$v ne "" && $v} { lappend on $field }
        }
        if {[llength $on] == 2} {
            error "Invalid i2p: an account goes through Tor or through I2P, not both"
        }
        if {[$self SaslDowngrade $fields $row]
                && !([dict exists $fields -confirm_downgrade] && [dict get $fields -confirm_downgrade])} {
            return -code error -errorcode {TACKY ACCOUNT DOWNGRADE} \
                "Invalid sasl2: this account has signed in over SASL2 (XEP-0388); turning it off (RFC 6120 SASL, where PLAIN under TLS is taken) needs -confirm_downgrade 1"
        }
    }

    # Whether FIELDS turn sasl2 off on ROW, an account whose pin says it
    # signed in over SASL2.
    method SaslDowngrade {fields row} {
        if {![dict exists $fields -sasl2]} { return 0 }
        set v [dict get $fields -sasl2]
        if {$v eq "" || $v} { return 0 }
        set pin [$self PinOf $row]
        return [expr {$pin ne "" && [dict exists $pin sasl2] && [dict get $pin sasl2]}]
    }

    method set {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]
        if {[$self IsAnonymous $jid]} {
            $self SetAnonymous [AnonKey $jid] [dict remove $args -acc]
            return
        }
        if {[dict exists $args -nick]} {
            error "-nick is an anonymous account's (-anonymous 1)"
        }
        set id [$self Id $jid]
        $self ValidateFields $args $row
        if {[dict exists $args -resource]} {
            set name [$self CheckResource $jid [dict get $args -resource]]
            set args [dict remove $args -resource]
            # An enable in the same write dials with it.
            $self SetResource $jid $name
        }

        set changes {}
        set enable ""
        dict for {key value} $args {
            if {$key eq "-acc" || $key in $transport_opts || $key in $control_opts} continue
            set field [string range $key 1 end]
            # username/domain are derived from the JID. Accepting them keeps
            # the caller's contract; storing them would let them drift.
            if {$field in $derived_columns} continue
            if {$field eq "enabled"} {
                # enable/disable do more than write a column -- they connect and
                # disconnect -- so they stay the only way through.
                set enable [expr {$value ? 1 : 0}]
            } else {
                lappend changes -$field $value
            }
        }
        # A disable goes first, so nothing restarts on the way down; an
        # enable last, so its connect dials with every column of the write
        # in place -- an `add -tor 1 -enabled 1` that dialled before the
        # route was stored went out directly, then again through Tor.
        # The pin goes with `sasl2 0` confirmed (SaslDowngrade) and with an
        # endpoint that changed: what another endpoint or RFC 6120 SASL
        # offers is recorded afresh.
        set forget [$self SaslDowngrade $args $row]
        foreach f $endpoint_columns {
            if {[dict exists $args -$f] && [dict get $args -$f] ne [dict get $row $f]} { set forget 1 }
        }
        if {$forget && [dict get $row sasl_pin] ne ""} {
            lappend changes -sasl_pin ""
            jlog inform "the account's sign-in pin is forgotten: the next sign-in records it afresh" -acc $jid
        }
        if {$enable eq 0} { $self disable -acc $jid }
        if {[llength $changes]} {
            set before [$self Route [$self Require $jid]]
            $options(-store) commit \
                [list [::tacky::core::storage::op_account_settings $id {*}$changes]]
            $self PushConnectionColumns $jid $changes $before [expr {$enable ne 1}]
        }
        if {$enable eq 1} { $self enable -acc $jid }
    }

    # A connection column set while the account's client is built reaches
    # the client now, not at the next `enable`: the client reads its -url,
    # -connect-host, -port, -tls, -password and -proxy at construction
    # (backend's client) and at enable, so a URL or password changed from
    # the account screen would otherwise dial the old one until a restart.
    # An enabled account that is offline -- disconnected, or waiting out a
    # retry on the endpoint that just failed -- dials again on the new one
    # at once; an online one keeps its session and uses them next time; a
    # disabled one carries them for its enable. A
    # route that moved ($before is the route before the write) restarts an
    # enabled account's connection whatever its state, so nothing stays up
    # on the old route -- a link opened directly is not left up once Tor is
    # asked for -- and it is the one connect, however many columns the
    # write touched. With CONNECT 0 none is made here: an enable in the
    # same write follows and makes it.
    method PushConnectionColumns {jid changes before {connect 1}} {
        set touched 0
        foreach {key _} $changes {
            if {[string range $key 1 end] in $connection_columns} { set touched 1 }
        }
        if {!$touched} return
        set row [$self Require $jid]
        set after [$self Route $row]
        set moved [expr {$after ne $before}]
        set client [$self live_client -acc $jid]
        if {$client ne ""} {
            $client configure -password [dict get $row password] \
                {*}[$self endpointOptions $row] {*}[$self SignInOptions $row]
        }
        if {$moved} { $self RouteChanged $jid $row $client $before $after }
        if {$client ne "" && $connect && [dict get $row enabled] && ![info exists Disconnected($jid)] &&
                ($moved || [$client conn state] in {disconnected waiting})} {
            $client connect
        }
    }

    # The route an account's row says its connections take: "", or the
    # proxy dict connection.tcl's -proxy and the transfers take. A row
    # without the columns (register.tcl's would-be account) dials directly.
    method Route {row} {
        set url [dict getdef $row proxy ""]
        set tor [expr {[dict exists $row tor] && [dict get $row tor] ne "" && [dict get $row tor]}]
        set i2p [expr {[dict exists $row i2p] && [dict get $row i2p] ne "" && [dict get $row i2p]}]
        set key [dict getdef $row jid ""]
        if {$url eq "" && !$tor && !$i2p} { return "" }
        return [::tacky::xmpp::proxy::route $url $tor $key $i2p]
    }

    # The route's kind, for a device link: tor, i2p, proxy, or "" for none.
    proc WayOf {row} {
        foreach k {tor i2p} {
            if {[string is true -strict [dict getdef $row $k 0]]} { return $k }
        }
        return [if {[dict getdef $row proxy ""] ne ""} {string cat proxy}]
    }

    # The account's route, for httptransfer.tcl (TlsOverrides' neighbour): ""
    # for an account not here.
    method ProxyRoute {jid} {
        set row [$self Row $jid]
        if {$row eq ""} { return "" }
        return [$self Route $row]
    }

    # A route that moved (PushConnectionColumns, which has configured the
    # client and restarts the connection): said in the log, and, on a
    # client already built (CLIENT, "" for none), the data channel's disco
    # feature follows it (jinglefile.tcl) and a route that a call
    # cannot take ends the calls and group calls under way, and the file
    # transfers on a data channel (switching.tcl EndDataChannels), whose
    # media would otherwise go on around the proxy (calls.tcl Blocked).
    method RouteChanged {jid row client before after} {
        set url [dict get $row proxy]
        if {$url eq ""} {
            set url [expr {[dict exists $row i2p] && [dict get $row i2p] ne "" && [dict get $row i2p]
                ? $::tacky::xmpp::proxy::I2P_DEFAULT : $::tacky::xmpp::proxy::TOR_DEFAULT}]
        }
        jlog inform "the account's connections now go [expr {$after eq "" ? "directly" : "through [::tacky::xmpp::proxy::endpoint $url]"}]" -acc $jid
        if {$client eq ""} return
        if {[catch {$client jinglefile AdvertiseDataChannel} err]} {
            jlog warn "the data channel's feature after the route change: $err" -acc $jid
        }
        if {$before eq "" && $after ne ""} {
            set reason "the account's connections now go through a proxy"
            if {[catch {$client groupcall LeaveAll $reason} err]} {
                jlog warn "leaving the group calls for the proxy: $err" -acc $jid
            }
            if {[catch {$client calls EndAll} err]} {
                jlog warn "ending the calls for the proxy: $err" -acc $jid
            }
            if {[$client has jinglefile]
                    && [catch {$client jinglefile EndDataChannels $reason} err]} {
                jlog warn "ending the data-channel transfers for the proxy: $err" -acc $jid
            }
        }
    }

    # The connection options that say where an account's row dials, for
    # backend's client, `enable` and `link_device` alike, so the three cannot
    # disagree: `-url` for the WebSocket endpoint, which conn prefers when
    # set; else `-connect-host`/`-port`/`-tls` from the row, the host and the
    # port falling back to backend's process-wide `-connect-host` and
    # `-connect-port` (the test rigs' dial
    # override) so a row that names none keeps that behaviour -- and so
    # clearing a host the row once had puts it back. With every one of them
    # empty, conn hands the session nothing to dial and the session looks
    # the domain up (SRV, then the domain on 5222).
    method endpointOptions {row} {
        set host [dict get $row host]
        if {$host eq ""} { set host [$options(-owner) cget -connect-host] }
        set port [dict get $row port]
        if {$port eq ""} { set port [$options(-owner) cget -connect-port] }
        set tls [dict get $row tls]
        if {$tls eq ""} { set tls starttls }
        list -url [dict get $row websocket_url] \
            -connect-host $host -port $port -tls $tls -proxy [$self Route $row]
    }

    # The session's -sasl2 and -sasl-pin for a row (the header's `sasl2`):
    # auto for NULL, require for 1, off for 0, and the row's pin. A row
    # without the columns (an anonymous one) is auto with no pin, which its
    # session does not read.
    method SignInOptions {row} {
        set v [dict getdef $row sasl2 ""]
        set which [expr {$v eq "" ? "auto" : ($v ? "require" : "off")}]
        list -sasl2 $which -sasl-pin [$self PinOf $row]
    }

    # The row's pin as the session takes it, "" for none (or one that does
    # not read, logged: the next sign-in records it afresh).
    method PinOf {row} {
        set text [dict getdef $row sasl_pin ""]
        if {$text eq ""} { return "" }
        if {[catch {::tacky::xmpp::session::sasl::PinNorm $text} pin]} {
            jlog warn "the account's stored sign-in pin does not read; it is recorded afresh" -acc [dict getdef $row jid ""]
            return ""
        }
        return $pin
    }

    # The account's session reached more than its pin said (client.tcl
    # OnSaslPin): the union of the two stored, never less than the row's.
    method StoreSaslPin {jid pin} {
        set id [$self Id $jid]
        if {$id eq ""} return
        set row [$options(-store) account_get $id]
        set old [$self PinOf $row]
        set new [::tacky::xmpp::session::sasl::PinMerge $old $pin]
        if {$old ne "" && $new eq $old} return
        $options(-store) commit [list [::tacky::core::storage::op_account_settings $id -sasl_pin $new]]
        set client [$self live_client -acc $jid]
        if {$client ne ""} { catch {$client configure -sasl-pin $new} }
    }

    # Since 1.3.8: the host's word that what the account signed in with
    # before is forgotten (the header's `sasl2`).
    method reset_sasl_pin {args} {
        set jid [dict get $args -acc]
        $self Require $jid
        if {[$self IsAnonymous $jid]} return
        set id [$self Id $jid]
        $options(-store) commit [list [::tacky::core::storage::op_account_settings $id -sasl_pin ""]]
        jlog inform "the account's sign-in pin is forgotten by the host: the next sign-in records it afresh" -acc $jid
        set client [$self live_client -acc $jid]
        if {$client ne ""} { catch {$client configure -sasl-pin ""} }
        return
    }

    # The resource the user chose for the account (`set -resource`, since
    # 1.5-rc3), "" for none: kept as text beside the row, so a version that
    # does not know it opens the store and goes back to its own.
    method ChosenResource {jid} {
        if {[$self IsAnonymous $jid]} { return "" }
        if {[catch {$options(-store) module_get_text [$self Id $jid] account resource} name]} { return "" }
        return $name
    }

    # `set -resource`: NAME checked, kept and asked for from the next sign-in
    # on; "" goes back to the installation's own. The session that is up
    # keeps the one it has. Bind 2 lets the server make the resource from a
    # tag, so there NAME is the tag and the server adds an end of its own.
    typevariable RESOURCE_MAX 256
    method CheckResource {jid name} {
        if {$name eq ""} { return "" }
        if {[string length [encoding convertto utf-8 $name]] > $RESOURCE_MAX
                || ![jid valid "[jid bare $jid]/$name"]} {
            return -code error -errorcode {TACKY ACCOUNT RESOURCE} \
                "Invalid resource: 1 to $RESOURCE_MAX bytes a JID may carry after its slash"
        }
        return [jid resource [jid norm "[jid bare $jid]/$name"]]
    }
    method SetResource {jid name} {
        set id [$self Id $jid]
        if {$name eq [$self ChosenResource $jid]} return
        if {$name eq ""} {
            set op [::tacky::core::storage::op_module_delete $id account resource]
            set res [$self ResourceFor ""]
        } else {
            set op [::tacky::core::storage::op_module_put_text $id account resource $name]
            set res $name
        }
        $options(-store) commit [list $op [::tacky::core::storage::op_account_settings $id -resource $res]]
        set client [$self live_client -acc $jid]
        if {$client ne ""} { $client configure -resource $res -bind-tag $name }
    }

    # Stable per-account resource: the user's own where there is one
    # (ChosenResource). With a -client-name it is that name and a random
    # number ("Example (Qt) 482913", since 1.5): with the name alone every
    # device of an account asked for the same one, and where Bind 2 does not
    # make it unlike, each threw the one before off its stream. One stored
    # as the name alone stays; one from before the name, or from another
    # host's build, is replaced once. Without a name it is
    # tacky.<hex>, generated and persisted on first use. Either kind is
    # reused across reconnects; see reroll_resource for conflicts.
    tackymethod resource {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]
        set res [dict get $row resource]
        # An anonymous account's is its own random one, kept in memory.
        if {[$self IsAnonymous $jid]} { return $res }
        set want [$self ResourceFor $res [$self ChosenResource $jid]]
        if {$want ne $res} {
            set res $want
            $options(-store) commit [list \
                [::tacky::core::storage::op_account_settings [$self Id $jid] -resource $res]]
        }
        return $res
    }

    # A resource the server refused as taken (a bind's <conflict/>), or one
    # another stream took (a stream <conflict/>, client.tcl OnReplaced): with a client
    # name, the number after it counted on ("Example (Qt) 482914"; of the
    # name alone "Example (Qt) 2", then 3), so two desktops of one user
    # stay apart and readable; without one, a fresh
    # tacky.<hex>. Persisted, as the first one was.
    tackymethod reroll_resource {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]
        set res [$self NextResource [dict get $row resource] [$self ChosenResource $jid]]
        if {[$self IsAnonymous $jid]} {
            set res [GenResource]
            dict set Anon([AnonKey $jid]) resource $res
            return $res
        }
        $options(-store) commit [list \
            [::tacky::core::storage::op_account_settings [$self Id $jid] -resource $res]]
        return $res
    }

    # The resource this installation wants, given the stored one and the
    # user's own, CHOSEN.
    method ResourceFor {stored {chosen ""}} {
        set name [if {$chosen ne ""} {string cat $chosen} else {string cat $options(-client-name)}]
        if {$name eq ""} {
            if {$stored ne ""} { return $stored }
            return [GenResource]
        }
        if {$stored eq $name || [IsNumbered $name $stored]} { return $stored }
        if {$chosen ne ""} { return $name }
        return "$name [expr {200000 + int(rand()*800000)}]"
    }

    method NextResource {stored {chosen ""}} {
        set name [if {$chosen ne ""} {string cat $chosen} else {string cat $options(-client-name)}]
        if {$name eq ""} { return [GenResource] }
        if {[IsNumbered $name $stored]} {
            set n [string range $stored [expr {[string length $name] + 1}] end]
            return "$name [expr {$n + 1}]"
        }
        return "$name 2"
    }

    # "<name> <n>" with n >= 2: a rerolled resource of this client name.
    proc IsNumbered {name stored} {
        set len [string length $name]
        if {[string range $stored 0 [expr {$len - 1}]] ne $name} { return 0 }
        return [regexp {^ [2-9][0-9]*$} [string range $stored $len end]]
    }

    proc GenResource {} {
        return "tacky.[format %08x [expr {int(rand()*0x100000000)}]]"
    }

    # This device's XEP-0388 user-agent id for the account: made on first use
    # and kept, as the resource is. Never copied to another device -- FAST
    # tokens are issued per id -- which is why a restored backup arrives
    # without one.
    tackymethod user_agent_id {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]
        set ua [dict get $row user_agent_id]
        if {$ua eq ""} {
            set ua [GenUserAgentId]
            $options(-store) commit [list \
                [::tacky::core::storage::op_account_settings [$self Id $jid] -user_agent_id $ua]]
        }
        return $ua
    }

    # RFC 9562 version 4: sixteen random bytes with the version and variant
    # bits set. tackycrypto's CSPRNG (::tacky::omemo::random) when it is
    # there; the id is an identifier the server sees in the clear, not a
    # secret, so rand() does without it.
    proc GenUserAgentId {} {
        if {[llength [info commands ::tacky::omemo::random]]} {
            set bytes [tacky::omemo::random 16]
        } else {
            set bytes ""
            for {set i 0} {$i < 16} {incr i} {
                append bytes [binary format c [expr {int(rand() * 256)}]]
            }
        }
        binary scan $bytes H* hex
        set hex [string replace $hex 12 12 4]
        set variant [string index 89ab [expr {"0x[string index $hex 16]" & 3}]]
        set hex [string replace $hex 16 16 $variant]
        return [join [list [string range $hex 0 7] [string range $hex 8 11] \
            [string range $hex 12 15] [string range $hex 16 19] \
            [string range $hex 20 31]] -]
    }

    # The connection got a token (issued on a password login, or rotated on
    # a token login): it replaces whatever the row held, its count starting
    # over, and from now on the account can sign in without its password.
    tackymethod store_fast_token {args} {
        set jid [dict get $args -acc]
        $self Require $jid
        set expiry ""
        if {[dict exists $args -expiry]} { set expiry [dict get $args -expiry] }
        $options(-store) commit [list \
            [::tacky::core::storage::op_account_settings [$self Id $jid] \
                -fast_token [dict get $args -token] \
                -fast_token_mechanism [dict get $args -mechanism] \
                -fast_token_expiry $expiry -fast_token_count 0]]
        return ""
    }

    # The token is dead: it is forgotten with its mechanism, its expiry and
    # its count. With -token, only when that is the token the row holds: a
    # refusal that arrives after a newer token was stored must not take the
    # newer one with it. The user-agent id stays -- it is the device's, and
    # the next token the server issues (after a password login) is bound to
    # it again.
    tackymethod clear_fast_token {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]
        if {[dict exists $args -token] && [dict get $args -token] ne ""
                && [dict get $args -token] ne [dict get $row fast_token]} {
            return ""
        }
        $options(-store) commit [list \
            [::tacky::core::storage::op_account_settings [$self Id $jid] \
                -fast_token "" -fast_token_mechanism "" -fast_token_expiry "" \
                -fast_token_count ""]]
        return ""
    }

    # The connection presented the token with this count (XEP-0484): kept
    # beside it, so the next process counts on from it. For the token the
    # row holds only, and never backwards.
    tackymethod fast_token_used {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]
        set count [dict get $args -count]
        if {![string is entier -strict $count] || $count < 0} {
            error "-count must be a count: $count"
        }
        if {[dict get $args -token] ne [dict get $row fast_token]} { return "" }
        # Presented, with invalidate='true' when that was asked for: the
        # request is done.
        if {[$self InvalidatePending $jid]} {
            $options(-store) commit [list [::tacky::core::storage::op_module_delete \
                [$self Id $jid] account fast_token_invalidate]]
        }
        set held [dict get $row fast_token_count]
        if {$held ne "" && $held >= $count} { return "" }
        $options(-store) commit [list \
            [::tacky::core::storage::op_account_settings [$self Id $jid] -fast_token_count $count]]
        return ""
    }

    # The next sign-in with the account's FAST token asks the server to
    # invalidate it and issue a replacement (XEP-0484), for a token the user
    # thinks leaked -- a QR code photographed, a device lost with a copy of
    # it. An enabled account reconnects to do it now. Answers whether there
    # was a token to invalidate.
    #
    # The request is kept beside the account, naming the token it is for,
    # so it outlives the process and reaches whichever client signs in
    # next; a dormant account stays dormant (no client is built for it,
    # see live_client), and its enable carries the request.
    tackymethod invalidate_fast_token {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]
        if {[dict get $row fast_token] eq ""} { return 0 }
        $options(-store) commit [list [::tacky::core::storage::op_module_put_text \
            [$self Id $jid] account fast_token_invalidate [dict get $row fast_token]]]
        set client [$self live_client -acc $jid]
        if {$client ne ""} { $client configure -fast-token-invalidate 1 }
        jlog inform "the FAST token is to be invalidated at the next sign-in" -acc $jid
        if {[dict get $row enabled]} { $self enable -acc $jid }
        return 1
    }

    # Whether the account's stored FAST token is to be presented with
    # invalidate='true' (invalidate_fast_token): 1 while the request names
    # the token the row holds.
    method InvalidatePending {jid} {
        set row [$self Row $jid]
        if {$row eq "" || [dict get $row fast_token] eq ""} { return 0 }
        set want [$options(-store) module_get_text [$self Id $jid] account fast_token_invalidate]
        expr {$want eq [dict get $row fast_token]}
    }

    # Ask the server for a token a second device can sign in with, and
    # answer -command with {jid token ua mech ws way uri}. A plain method with
    # its own delivery, since the answer comes from a session's events, not
    # from the body: a synchronous error still reaches -onerror through
    # tacky_call, and an asynchronous one goes the way tackymethod's would.
    #
    # The session is a second one beside the account's own, with the
    # password or the OAuth token, a resource of its own and a FRESH user-agent id -- the new
    # device's from now on, since the token is bound to it -- and it asks
    # for HT-SHA-256-NONE: a device that negotiates its own TLS connection
    # cannot present a binding this one computed. It is closed as soon as
    # the token has arrived, or when it is clear none will: a ready with no
    # token close behind it means the server offers no FAST, or none for
    # that mechanism, and the failure says so.
    method link_device {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]
        array set opts {-command "" -onerror "" -timeout 30000 -device-name "new device"}
        array set opts $args
        if {[dict get $row password] eq "" && [dict get $row oauth_token] eq ""} {
            error "Account holds no password or OAuth token: linking a device needs one"
        }
        # The token is SASL2's (XEP-0484): an account signing in over RFC
        # 6120 SASL has nothing to ask it with.
        if {[lindex [$self SignInOptions $row] 1] eq "off"} {
            error "Account signs in over RFC 6120 SASL (sasl2 0): linking a device needs SASL2"
        }
        set ua [GenUserAgentId]
        set ws [dict get $row websocket_url]
        set link ${selfns}::link[incr LinkSeq]
        set st [dict create jid $jid ua $ua ws $ws way [WayOf $row] \
            command $opts(-command) onerror $opts(-onerror) timers {}]
        conn $link \
            -host [jid domain $jid] -username [jid username $jid] \
            -password [dict get $row password] \
            -oauth-token [dict get $row oauth_token] \
            -resource "link.[format %08x [expr {int(rand()*0x100000000)}]]" \
            -user-agent-id $ua \
            -fast-request-mechanism HT-SHA-256-NONE \
            -tls-overrides [$self TlsOverrides $jid] \
            -autoreconnect 0 \
            {*}[$self ExtraConnOptions] \
            {*}[$self endpointOptions $row] {*}[$self SignInOptions $row] \
            -device-name $opts(-device-name) \
            -onfasttoken [mymethod LinkToken $link] \
            -onready [mymethod LinkReady $link $opts(-timeout)] \
            -onautherror [mymethod LinkFail $link "sign-in refused: "] \
            -ondisconnect [mymethod LinkFail $link ""]
        dict lappend st timers [tacky::clock after $opts(-timeout) \
            [mymethod LinkFail $link "" "timed out waiting for the server's token"]]
        set Links($link) $st
        $link connect
        return ""
    }

    variable Links -array {}

    # backend's connection options for a session of our own beside the
    # account's (link_device, oauth_begin): the client's name and form are
    # tacky_client's, which conn does not take. The device name in it is
    # the installation's; a link session names the new device after it.
    method ExtraConnOptions {} {
        dict remove [$options(-owner) connOptions] -client-name -client-form
    }

    method LinkToken {link token mechanism expiry} {
        if {![info exists Links($link)]} return
        set st $Links($link)
        set result [dict create jid [dict get $st jid] token $token \
            ua [dict get $st ua] mech $mechanism ws [dict get $st ws] way [dict get $st way] \
            omemo_device 0 omemo_fingerprint ""]
        # The OMEMO verification the link carries (link.tcl): this
        # device's id and key, and a one-time secret, when it has an
        # identity; a link without them verifies nothing.
        set client [$self live_client -acc [dict get $st jid]]
        set offer ""
        if {$client ne "" && [catch {$client omemolink offer} offer]} {
            jlog warn "link_device: no OMEMO verification in the link: $offer"
            set offer ""
        }
        if {$offer ne ""} {
            dict set result omemo_device [dict get $offer device]
            dict set result omemo_fingerprint [dict get $offer fingerprint]
        }
        set fields $result
        if {$offer ne ""} {
            dict set fields omemo [dict get $offer device]
            dict set fields ofp [dict get $offer fingerprint]
            dict set fields osec [Base64Url [dict get $offer secret]]
        }
        dict set result uri [LoginUri build $fields]
        $self LinkFinish $link
        if {[dict get $st command] ne ""} {
            {*}[dict get $st command] $result
        }
    }

    # Ready without a token: the token, when there is one, is queued right
    # behind the ready from the same <success/>, so a short wait tells them
    # apart from a server that will never send one. The session is up, so
    # the overall deadline gives way to this one.
    method LinkReady {link timeout resumed} {
        if {![info exists Links($link)]} return
        foreach t [dict get $Links($link) timers] { tacky::clock after cancel $t }
        set grace [expr {min(1500, $timeout)}]
        dict set Links($link) timers [list [tacky::clock after $grace [mymethod LinkFail $link "" \
            "the server offers no FAST token for HT-SHA-256-NONE (XEP-0484); the device cannot be linked this way"]]]
    }

    method LinkFail {link prefix msg} {
        if {![info exists Links($link)]} return
        set st $Links($link)
        $self LinkFinish $link
        set msg "$prefix$msg"
        if {[dict get $st onerror] ne ""} {
            {*}[dict get $st onerror] $msg
        } elseif {[dict get $st command] ne ""} {
            tacky emit error <MethodError> -module account -method link_device \
                -message $msg -errorinfo $msg -acc [dict get $st jid]
        } else {
            jlog error "link_device: $msg"
        }
    }

    # Close the link session politely and let it go once its callbacks have
    # unwound: this runs inside one of them. Whatever the session reports
    # after this finds no entry and is ignored.
    method LinkFinish {link} {
        foreach t [dict get $Links($link) timers] { tacky::clock after cancel $t }
        unset Links($link)
        catch {$link close}
        tacky::clock after idle [list catch [list $link destroy]]
    }

    # ---- a password tried before it is kept (since 1.5.0) ----------------

    # Whether the server takes -password for the account, answered through
    # -command: {valid 1 condition "" reason ""}, or {valid 0 condition C
    # reason T} when the server refused it (REFUSALS), T its own words, else
    # C. Anything that leaves the question open -- no network, a certificate
    # refused, the server busy (temporary-auth-failure), an offer the
    # account's rules turn down -- is an error, -onerror, never a no.
    #
    # Asked over a short stream of its own beside the account's, as
    # link_device's and change_password's: the row's endpoint and proxy, the
    # certificates the user accepted and the sign-in rules (`sasl2`, the
    # pin). The session's -check-only makes it one sign-in that ends at the
    # server's answer: nothing bound, no FAST token, no device id, no
    # reconnect. A password SASLprep changes is tried unprepared too once
    # refused, as any sign-in tries it (sasl.tcl RawRetry). Nothing is stored, a grown pin or a refused certificate
    # included, and the password goes nowhere else.
    variable Checks -array {}
    variable CheckSeq 0
    typevariable CHECK_TIMEOUT 30000
    typevariable REFUSALS {not-authorized credentials-expired account-disabled}

    method check_password {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]
        array set opts {-command "" -onerror ""}
        array set opts $args
        if {[$self IsAnonymous $jid]} { error "An anonymous account has no password" }
        if {$opts(-password) eq ""} { error "The password to check is empty" }
        set check ${selfns}::check[incr CheckSeq]
        set jid [jid norm $jid]
        conn $check \
            -host [jid domain $jid] -username [jid username $jid] \
            -password $opts(-password) -check-only 1 \
            -tls-overrides [$self TlsOverrides $jid] \
            {*}[$self ExtraConnOptions] \
            {*}[$self endpointOptions $row] {*}[$self SignInOptions $row] \
            -autoreconnect 0 -iap 0 -sm 0 \
            -onauthenticated [mymethod CheckDone $check yes] \
            -onautherror [mymethod CheckDone $check refused] \
            -oncertificate [mymethod CheckDone $check certificate] \
            -ondisconnect [mymethod CheckDone $check transport]
        set Checks($check) [dict create jid $jid command $opts(-command) onerror $opts(-onerror) \
            timer [tacky::clock after $CHECK_TIMEOUT [mymethod CheckDone $check transport \
                "the server did not answer in time"]]]
        if {[catch {$check connect} err]} { $self CheckDone $check transport $err }
        return ""
    }

    method CheckDone {check how {msg ""}} {
        if {![info exists Checks($check)]} return
        set st $Checks($check)
        set failure [$check auth_failure]
        $self CheckEnd $check
        set condition [dict get $failure condition]
        set text [dict get $failure text]
        set answer ""
        switch -- $how {
            yes { set answer [dict create valid 1 condition "" reason ""] }
            certificate { set msg "the server's certificate is not trusted" }
            refused {
                if {$condition in $REFUSALS} {
                    set answer [dict create valid 0 condition $condition \
                        reason [if {$text ne ""} {string cat $text} else {string cat $condition}]]
                } elseif {$text ne ""} {
                    append msg " ($text)"
                }
            }
        }
        if {$answer ne ""} {
            if {[dict get $st command] ne ""} { {*}[dict get $st command] $answer }
            return
        }
        set msg "The password could not be checked: $msg"
        if {[dict get $st onerror] ne ""} {
            {*}[dict get $st onerror] $msg
        } elseif {[dict get $st command] ne ""} {
            tacky emit error <MethodError> -module account -method check_password \
                -message $msg -errorinfo $msg -acc [dict get $st jid]
        }
    }

    # As LinkFinish: this runs inside one of the stream's callbacks.
    method CheckEnd {check} {
        tacky::clock after cancel [dict get $Checks($check) timer]
        unset Checks($check)
        catch {$check close}
        tacky::clock after idle [list catch [list $check destroy]]
    }

    # ---- OAuth sign-in (the header's OAuth, XEP-0493) --------------------

    # Where the sign-in under way for each account stands: {seq conn timer
    # command onerror client_name client_uri redirect_uri scope
    # authorization_endpoint token_endpoint} while oauth_begin works, then
    # {seq verifier state token_endpoint client_id client_secret
    # redirect_uri} until
    # oauth_finish. One per account; a newer oauth_begin replaces it, and a
    # step of the older one that answers late finds another seq and stops.
    variable OAuth -array {}
    # The client ids and secrets dynamic registration (RFC 7591) issued, per
    # {registration_endpoint redirect_uri client_name client_uri}: the same
    # client is not registered again for every sign-in.
    variable ClientIds -array {}
    # Per account, the access token a refresh last issued: refused in its
    # turn before the account came up, it is not renewed again
    # (OAuthTokenRejected, OAuthSignedIn).
    variable Renewed -array {}
    typevariable OAUTH_TIMEOUT 30000

    # Learn the account's authorization server and answer -command with
    # {url state}: the URL the host opens in a browser, and the state the
    # redirect brings back with the code. A plain method with its own
    # delivery, as link_device.
    method oauth_begin {args} {
        set jid [dict get $args -acc]
        if {![jid valid-account $jid]} { error "Invalid JID: $jid" }
        set name $options(-client-name)
        if {$name eq ""} { set name libtacky }
        set uri $options(-client-uri)
        if {$uri eq ""} { set uri $LibtackyHome }
        array set o [list -command "" -onerror "" -client_name $name \
            -client_uri $uri -redirect_uri urn:ietf:wg:oauth:2.0:oob \
            -client_id "" -authorization_endpoint "" -proxy "" -tor "" -i2p "" -websocket_url ""]
        array set o $args
        if {$o(-authorization_endpoint) ne ""} {
            set why [tacky_http_url_refusal $o(-authorization_endpoint)]
            if {$why ne ""} { error "oauth_begin: the authorization_endpoint is refused: $why" }
        }
        # What no authorization server takes is refused now, not after a
        # dial and a metadata read (20 s of silence when the server is not
        # reachable) ending in a
        # refused registration.
        set why [OAuthUrisProblem $o(-client_uri) $o(-redirect_uri)]
        if {$why ne ""} { error "oauth_begin: $why" }
        $self OAuthDrop $jid
        set d ${selfns}::oauth[incr LinkSeq]
        set row [$self Row $jid]
        # The route of an account not made yet (since 1.3.8): the -proxy,
        # -tor and -i2p `add` would take, carried through the sign-in -- the
        # discovery dial, every HTTPS request of it, and the row oauth_finish
        # makes -- so that nothing of it goes around the proxy the user
        # asked for; and the -websocket_url `add` would take (since 1.5.0),
        # dialled and stored the same way. An account's own row outranks them.
        set via [$self OAuthVia $jid $row [array get o]]
        if {$row ne ""} {
            set endpoint [$self endpointOptions $row]
        } else {
            set endpoint [list -url [dict get $via websocket_url] \
                -connect-host [$options(-owner) cget -connect-host] \
                -port [$options(-owner) cget -connect-port] -proxy [dict get $via route]]
        }
        set OAuth($jid) [dict create seq $d conn $d timer "" \
            command $o(-command) onerror $o(-onerror) client_name $o(-client_name) \
            client_uri $o(-client_uri) redirect_uri $o(-redirect_uri) \
            client_id $o(-client_id) authorization_endpoint $o(-authorization_endpoint) \
            {*}$via]
        conn $d \
            -host [jid domain $jid] -username [jid username $jid] \
            -oauth-discover 1 -autoreconnect 0 \
            -tls-overrides [$self TlsOverrides $jid] \
            {*}[$self ExtraConnOptions] {*}$endpoint \
            -onoauthdiscovery [mymethod OAuthDiscovered $jid $d] \
            -onautherror [mymethod OAuthFail $jid $d \
                "the server offers no OAuth sign-in (XEP-0493 OAUTHBEARER, or ejabberd's X-OAUTH2): "] \
            -ondisconnect [mymethod OAuthFail $jid $d ""] \
            -onready [mymethod OAuthReadyWithoutToken $jid $d]
        dict set OAuth($jid) timer [tacky::clock after $OAUTH_TIMEOUT \
            [mymethod OAuthFail $jid $d "" "timed out waiting for the server"]]
        $d connect
        return ""
    }

    # Exchange the code the redirect brought back for the account's tokens
    # (RFC 6749 §4.1.3, with the PKCE verifier), store them on its row --
    # made now when there is none, with no password -- and sign in when the
    # account is new or enabled. Answers -command with the bare JID.
    method oauth_finish {args} {
        set jid [dict get $args -acc]
        array set o {-command "" -onerror "" -code "" -state "" -url "" -oauth_pending ""}
        array set o $args
        if {$o(-oauth_pending) ne ""} {
            # The sign-in the host carried across a reload (a page that went
            # to the authorization server in its own window): it stands in
            # for the one this process never had, or replaces the one it has.
            set p [OAuthPendingDecode $jid $o(-oauth_pending)]
            set p [dict merge $p [$self OAuthVia $jid [$self Row $jid] \
                [list -proxy [dict get $p proxy] -tor [dict get $p tor] -i2p [dict get $p i2p] \
                    -websocket_url [dict get $p websocket_url]]]]
            $self OAuthDrop $jid
            set OAuth($jid) $p
        }
        if {![info exists OAuth($jid)] || ![dict exists $OAuth($jid) state]} {
            error "No OAuth sign-in is under way for $jid: oauth_begin first"
        }
        set p $OAuth($jid)
        set got {}
        if {$o(-url) ne ""} {
            set got [RedirectParams $o(-url)]
            # RFC 6749 §4.1.2.1, §4.2.2.1: the user refused, or the server
            # did (ejabberd: badpass, invalid_scope). The sign-in is over.
            if {[dict exists $got error]} {
                if {[dict getdef $got state ""] eq [dict get $p state]} { unset OAuth($jid) }
                set why [dict get $got error]
                if {[dict exists $got error_description]} {
                    append why ": [dict get $got error_description]"
                }
                error "The authorization server refused the sign-in: $why"
            }
        } else {
            if {$o(-code) ne ""} { dict set got code $o(-code) }
            if {$o(-state) ne ""} { dict set got state $o(-state) }
        }
        set flow [dict getdef $p flow code]
        set what [expr {$flow eq "implicit" ? "access_token" : "code"}]
        foreach k [list $what state] {
            if {[dict getdef $got $k ""] eq ""} { error "oauth_finish needs the $k the redirect carried" }
        }
        # RFC 6749 §10.12: a code (or token) that is not the answer to our
        # request is an attacker's, and must not sign this device in.
        if {[dict get $got state] ne [dict get $p state]} {
            error "The state does not match the OAuth sign-in under way"
        }
        if {$flow eq "implicit"} {
            # RFC 6749 §7.1: a bearer token only; and one that X-OAUTH2 takes
            # (ejabberd checks the scope sasl_auth).
            if {[string tolower [dict getdef $got token_type bearer]] ne "bearer"} {
                error "The authorization server issued a [dict get $got token_type] token, not a bearer one"
            }
            if {[dict exists $got scope] && "sasl_auth" ni [split [dict get $got scope] " "]} {
                error "The token's scope ([dict get $got scope]) does not include sasl_auth, which signing in needs"
            }
            unset OAuth($jid)
            $self OAuthGranted $jid [dict merge [dict create token_endpoint "" client_id "" client_secret ""] \
                    [dict filter $p key proxy tor i2p websocket_url route]] \
                $o(-command) $o(-onerror) [dict create access_token [dict get $got access_token]]
            return ""
        }
        unset OAuth($jid)
        $self TokenRequest $jid [dict get $p token_endpoint] [ClientAuth [list \
            grant_type authorization_code code [dict get $got code] \
            redirect_uri [dict get $p redirect_uri] client_id [dict get $p client_id] \
            code_verifier [dict get $p verifier]] [dict get $p client_secret]] \
            [mymethod OAuthGranted $jid $p $o(-command) $o(-onerror)] \
            [mymethod OAuthAnswerError $o(-command) $o(-onerror) oauth_finish $jid] \
            [dict getdef $p route ""]
        return ""
    }

    method OAuthGranted {jid p command onerror tokens} {
        if {[catch {
            set row [$self Row $jid]
            # A new account dials as the sign-in did (OAuthVia).
            set route {}
            if {$row eq ""} {
                foreach k {proxy tor i2p websocket_url} {
                    if {[dict getdef $p $k ""] ne ""} { lappend route -$k [dict get $p $k] }
                }
            }
            $self add -acc $jid -oauth_token [dict get $tokens access_token] \
                -oauth_refresh_token [dict getdef $tokens refresh_token ""] \
                -oauth_token_endpoint [dict get $p token_endpoint] \
                -oauth_client_id [dict get $p client_id] \
                -oauth_client_secret [dict get $p client_secret] {*}$route
            jlog inform "signed in by OAuth" -acc $jid
            if {$row eq "" || [dict get $row enabled]} { $self enable -acc $jid }
        } err]} {
            $self OAuthAnswerError $command $onerror oauth_finish $jid $err
            return
        }
        if {$command ne ""} { {*}$command $jid }
    }

    # Whether $d is still the step under way for the account.
    method OAuthAt {jid d} {
        expr {[info exists OAuth($jid)] && [dict get $OAuth($jid) seq] eq $d}
    }

    # The discovery dial is over: close it once its callback has unwound.
    method OAuthEndDial {jid} {
        set st $OAuth($jid)
        catch {tacky::clock after cancel [dict get $st timer]}
        set c [dict getdef $st conn ""]
        dict set OAuth($jid) conn ""
        if {$c ne ""} {
            catch {$c close}
            tacky::clock after idle [list catch [list $c destroy]]
        }
    }

    # Forget whatever sign-in the account had under way.
    method OAuthDrop {jid} {
        if {![info exists OAuth($jid)]} return
        if {[dict exists $OAuth($jid) conn]} { $self OAuthEndDial $jid }
        unset OAuth($jid)
    }

    method OAuthFail {jid d prefix msg} {
        if {![$self OAuthAt $jid $d]} return
        set st $OAuth($jid)
        $self OAuthDrop $jid
        $self OAuthAnswerError [dict get $st command] [dict get $st onerror] \
            oauth_begin $jid "$prefix$msg"
    }

    # A failure of an asynchronous step, delivered as link_device's are.
    method OAuthAnswerError {command onerror method jid msg} {
        if {$onerror ne ""} {
            {*}$onerror $msg
        } elseif {$command ne ""} {
            tacky emit error <MethodError> -module account -method $method \
                -message $msg -errorinfo $msg -acc $jid
        } else {
            jlog error "$method: $msg"
        }
    }

    # The server named its authorization server's RFC 8414 metadata.
    # A server that signs the discovery dial in -- an empty bearer token
    # accepted as a credential -- is not one to hand an account to: the
    # dial is closed and the sign-in fails rather than go on as a session.
    method OAuthReadyWithoutToken {jid d resumed} {
        $self OAuthFail $jid $d "" "the server signed the discovery dial in with an empty token; refusing to go on"
    }

    method OAuthDiscovered {jid d url scope} {
        if {![$self OAuthAt $jid $d]} return
        $self OAuthEndDial $jid
        if {$url eq ""} {
            # ejabberd: X-OAUTH2 and no OAUTHBEARER (the header's ejabberd).
            $self OAuthEjabberd $jid $d
            return
        }
        dict set OAuth($jid) scope $scope
        if {[catch {
            $options(-owner) http SignIn -method GET -url $url {*}[$self HttpAcc $jid] \
                -headers {Accept application/json} \
                -command [mymethod OAuthMetadata $jid $d $url] \
                -onerror [mymethod OAuthFail $jid $d "the authorization server's metadata could not be read: "]
        } err]} {
            $self OAuthFail $jid $d "the authorization server's metadata could not be read: " $err
        }
    }

    method OAuthMetadata {jid d url r} {
        if {![$self OAuthAt $jid $d]} return
        if {[catch {OAuthJson "the authorization server's metadata" $r} m]} {
            $self OAuthFail $jid $d "" $m
            return
        }
        # Checked under catch: a value of an odd shape (a string that is
        # not a Tcl list) must fail the sign-in, not throw past it with the
        # timer already cancelled and leave the host waiting.
        if {[catch {$self OAuthCheckMetadata $jid $m $url} why]} {
            $self OAuthFail $jid $d "" $why
            return
        }
        set st $OAuth($jid)
        set reg [dict getdef $m registration_endpoint ""]
        set key [list $reg [dict get $st redirect_uri] [dict get $st client_name] [dict get $st client_uri]]
        if {$reg eq ""} {
            # No dynamic registration: only a client id this account was
            # issued before, at the same token endpoint, will do.
            set row [$self Row $jid]
            if {$row eq "" || [dict get $row oauth_client_id] eq ""
                    || [dict get $row oauth_token_endpoint] ne [dict get $st token_endpoint]} {
                $self OAuthFail $jid $d "" "the authorization server registers no clients (RFC 7591) and none is known for it"
                return
            }
            $self OAuthAuthorize $jid $d [dict get $row oauth_client_id] \
                [dict get $row oauth_client_secret]
        } elseif {[info exists ClientIds($key)]} {
            $self OAuthAuthorize $jid $d {*}$ClientIds($key)
        } else {
            # RFC 7591 §2: a native client of the code flow, its secret (if
            # the server issues one) sent in the token request's form; a web
            # one when the redirect is https (the browser tab's page), which
            # mod_http_oauth2 takes only on the client_uri's host.
            set app [expr {[string match -nocase https://* [dict get $st redirect_uri]] ? "web" : "native"}]
            set body [::tacky::core::json::object \
                client_name [::tacky::core::json::string [dict get $st client_name]] \
                client_uri [::tacky::core::json::string [dict get $st client_uri]] \
                redirect_uris [::tacky::core::json::array [::tacky::core::json::string [dict get $st redirect_uri]]] \
                grant_types [::tacky::core::json::array [::tacky::core::json::string authorization_code] \
                    [::tacky::core::json::string refresh_token]] \
                response_types [::tacky::core::json::array [::tacky::core::json::string code]] \
                token_endpoint_auth_method [::tacky::core::json::string client_secret_post] \
                application_type [::tacky::core::json::string $app]]
            if {[catch {
                $options(-owner) http SignIn -method POST -url $reg {*}[$self HttpAcc $jid] \
                    -type application/json -body $body -headers {Accept application/json} \
                    -command [mymethod OAuthRegistered $jid $d $key] \
                    -onerror [mymethod OAuthFail $jid $d "client registration failed: "]
            } err]} {
                $self OAuthFail $jid $d "client registration failed: " $err
            }
        }
    }

    # What the metadata must say for the sign-in to go on; the endpoints are
    # kept. The authorization endpoint goes to the host's browser, not
    # through Tacky's HTTP, so the rule the HTTP holds (https, or http to
    # this machine) is applied to it here -- and to the others now, not
    # at oauth_finish after the user has signed in for nothing. Metadata
    # read from a well-known URL must name the issuer that URL is of (RFC
    # 8414 §3.3): one served for another issuer is not this one's.
    method OAuthCheckMetadata {jid m url} {
        foreach k {authorization_endpoint token_endpoint} {
            if {[dict getdef $m $k ""] eq ""} {
                error "the authorization server's metadata names no $k"
            }
        }
        foreach k {authorization_endpoint token_endpoint registration_endpoint} {
            if {[dict getdef $m $k ""] eq ""} continue
            set why [tacky_http_url_refusal [dict get $m $k]]
            if {$why ne ""} {
                error "the authorization server's $k is refused: $why"
            }
        }
        set issuer [OAuthIssuer $url]
        if {$issuer ne ""} {
            if {[dict getdef $m issuer ""] eq ""} {
                error "the authorization server's metadata names no issuer"
            }
            if {[string trimright [dict get $m issuer] /] ne [string trimright $issuer /]} {
                error "the authorization server's metadata names another issuer: [dict get $m issuer], not $issuer"
            }
        }
        # RFC 8414 §2: the methods it lists are all it takes; absent, it
        # does not say, and the challenge goes out anyway.
        if {[dict exists $m code_challenge_methods_supported]
                && "S256" ni [dict get $m code_challenge_methods_supported]} {
            error "the authorization server does not take PKCE S256 (RFC 7636)"
        }
        foreach k {authorization_endpoint token_endpoint} {
            dict set OAuth($jid) $k [dict get $m $k]
        }
        # A refresh token is issued only under offline_access on some
        # servers (Prosody): asked for when the server lists it.
        dict set OAuth($jid) offline [expr {"offline_access" in [dict getdef $m scopes_supported {}]}]
    }

    method OAuthRegistered {jid d key r} {
        if {![$self OAuthAt $jid $d]} return
        if {[catch {OAuthJson "client registration" $r} m]} {
            $self OAuthFail $jid $d "" $m
            return
        }
        if {[dict getdef $m client_id ""] eq ""} {
            $self OAuthFail $jid $d "" "client registration answered no client_id"
            return
        }
        set ClientIds($key) [list [dict get $m client_id] [dict getdef $m client_secret ""]]
        $self OAuthAuthorize $jid $d {*}$ClientIds($key)
    }

    # The authorization request (RFC 6749 §4.1.1) with its PKCE challenge
    # (RFC 7636 §4: S256 of a verifier of 32 random bytes) and a random
    # state; what oauth_finish needs is kept, and the URL answered.
    method OAuthAuthorize {jid d clientId clientSecret} {
        set st $OAuth($jid)
        if {[catch {
            set verifier [Base64Url [OAuthRandom 32]]
            set state [Base64Url [OAuthRandom 16]]
        } err]} {
            $self OAuthFail $jid $d "" $err
            return
        }
        set challenge [Base64Url [::sha2::sha256 -bin $verifier]]
        set scope [dict get $st scope]
        if {$scope eq ""} { set scope xmpp }
        if {[dict get $st offline] && "offline_access" ni [split $scope]} {
            append scope " offline_access"
        }
        set query {}
        foreach {k v} [list response_type code client_id $clientId \
                redirect_uri [dict get $st redirect_uri] scope $scope state $state \
                code_challenge $challenge code_challenge_method S256] {
            lappend query [::tacky::UriEncode $k]=[::tacky::UriEncode $v]
        }
        set url [dict get $st authorization_endpoint]
        append url [expr {[string first ? $url] >= 0 ? "&" : "?"}] [join $query &]
        set OAuth($jid) [dict create seq $d flow code verifier $verifier state $state \
            token_endpoint [dict get $st token_endpoint] client_id $clientId \
            client_secret $clientSecret redirect_uri [dict get $st redirect_uri] \
            {*}[dict filter $st key proxy tor i2p websocket_url route]]
        if {[dict get $st command] ne ""} {
            {*}[dict get $st command] [dict create url $url state $state flow code \
                redirect_uri [dict get $st redirect_uri] \
                oauth_pending [OAuthPendingEncode $jid $OAuth($jid)]]
        }
    }

    # ---- ejabberd's page (the header's ejabberd) ----------------------

    # Where ejabberd's authorization page may be, in the order tried: the
    # host's -authorization_endpoint alone when it named one, else the
    # account's WebSocket origin (ejabberd serves /oauth beside it on the
    # same listener), https://<domain> (a reverse proxy on 443) and
    # https://<domain>:5443 (ejabberd's own HTTPS port in its shipped
    # configuration), each with /oauth/authorization_token.
    method OAuthPageCandidates {jid} {
        set given [dict get $OAuth($jid) authorization_endpoint]
        if {$given ne ""} { return [list $given] }
        set out {}
        set row [$self Row $jid]
        set ws [dict get [if {$row ne ""} {set row} else {set OAuth($jid)}] websocket_url]
        if {[regexp {^(wss?)://([^/?#]+)} $ws -> scheme hostport]} {
            lappend out [expr {$scheme eq "wss" ? "https" : "http"}]://$hostport/oauth/authorization_token
        }
        set domain [jid domain $jid]
        lappend out https://$domain/oauth/authorization_token https://$domain:5443/oauth/authorization_token
        set seen {}
        lmap u $out { if {$u in $seen} continue; lappend seen $u; set u }
    }

    method OAuthEjabberd {jid d} {
        dict set OAuth($jid) candidates [$self OAuthPageCandidates $jid]
        dict set OAuth($jid) tried {}
        $self OAuthProbePage $jid $d
    }

    # GET the next candidate: ejabberd's page is an HTML form asking for a
    # password. The first that answers it is the page; none, and the sign-in
    # fails naming what was tried.
    method OAuthProbePage {jid d} {
        if {![$self OAuthAt $jid $d]} return
        set left [dict get $OAuth($jid) candidates]
        if {![llength $left]} {
            set tried [dict get $OAuth($jid) tried]
            $self OAuthFail $jid $d "" "the server signs in by ejabberd's X-OAUTH2, but its authorization page was not found ([join $tried {; }]); give oauth_begin -authorization_endpoint"
            return
        }
        set url [lindex $left 0]
        dict set OAuth($jid) candidates [lrange $left 1 end]
        if {[catch {
            $options(-owner) http SignIn -method GET -url $url {*}[$self HttpAcc $jid] \
                -headers {Accept text/html} \
                -command [mymethod OAuthPageAnswer $jid $d $url] \
                -onerror [mymethod OAuthPageMissed $jid $d $url]
        } err]} {
            $self OAuthPageMissed $jid $d $url $err
        }
    }

    method OAuthPageMissed {jid d url why} {
        if {![$self OAuthAt $jid $d]} return
        dict lappend OAuth($jid) tried "$url: $why"
        $self OAuthProbePage $jid $d
    }

    method OAuthPageAnswer {jid d url r} {
        if {![$self OAuthAt $jid $d]} return
        set status [dict get $r status]
        if {$status != 200 || ![regexp {name=["']password["']} [dict get $r body]]} {
            $self OAuthPageMissed $jid $d $url "HTTP $status[expr {$status == 200 ? ", no password form" : ""}]"
            return
        }
        $self OAuthImplicit $jid $d $url
    }

    # The implicit grant's request (RFC 6749 §4.2.1) on ejabberd's page,
    # with jid= (ejabberd's own parameter: the JID shown fixed) and a
    # random state; answered to the host as oauth_begin's {url state flow
    # redirect_uri}.
    method OAuthImplicit {jid d endpoint} {
        set st $OAuth($jid)
        if {[catch {set state [Base64Url [OAuthRandom 16]]} err]} {
            $self OAuthFail $jid $d "" $err
            return
        }
        set client [dict get $st client_id]
        if {$client eq ""} { set client [dict get $st client_name] }
        set query {}
        foreach {k v} [list response_type token client_id $client \
                redirect_uri [dict get $st redirect_uri] scope sasl_auth state $state \
                jid [jid bare $jid]] {
            lappend query [::tacky::UriEncode $k]=[::tacky::UriEncode $v]
        }
        set url $endpoint
        append url [expr {[string first ? $url] >= 0 ? "&" : "?"}] [join $query &]
        set OAuth($jid) [dict create seq $d flow implicit state $state \
            redirect_uri [dict get $st redirect_uri] {*}[dict filter $st key proxy tor i2p websocket_url route]]
        jlog inform "OAuth: ejabberd's authorization page is $endpoint" -acc $jid
        if {[dict get $st command] ne ""} {
            {*}[dict get $st command] [dict create url $url state $state flow implicit \
                redirect_uri [dict get $st redirect_uri] \
                oauth_pending [OAuthPendingEncode $jid $OAuth($jid)]]
        }
    }

    # The parameters a redirect URL carries, from its query and its
    # fragment (RFC 6749 §4.1.2 puts a code in the query, §4.2.2 a token in
    # the fragment; ejabberd puts its token in the query), decoded; the
    # fragment's win.
    proc RedirectParams {url} {
        set out [dict create]
        set frag ""
        set hash [string first # $url]
        if {$hash >= 0} {
            set frag [string range $url $hash+1 end]
            set url [string range $url 0 $hash-1]
        }
        set q [string first ? $url]
        set query [if {$q >= 0} {string range $url $q+1 end}]
        foreach part [list $query $frag] {
            foreach pair [split $part &] {
                if {$pair eq ""} continue
                set eq [string first = $pair]
                if {$eq < 0} { set k $pair; set v "" } else {
                    set k [string range $pair 0 $eq-1]
                    set v [string range $pair $eq+1 end]
                }
                set k [::tacky::UriDecode [string map {+ " "} $k]]
                set v [::tacky::UriDecode [string map {+ " "} $v]]
                dict set out $k $v
            }
        }
        return $out
    }

    # An exchange of a sign-in of the account's is made as its own (its
    # certificate answers and its route apply), also while it is disabled
    # (-signin: the user asked for it, on the way to enabling); one for an
    # account not made yet, as the installation's.
    method HttpAcc {jid} {
        if {[$self Id $jid] ne ""} { return [list -acc $jid -signin 1] }
        # An OAuth sign-in of an account not made yet goes the route it
        # was begun with (OAuthVia).
        if {[info exists OAuth($jid)] && [dict getdef $OAuth($jid) route ""] ne ""} {
            return [list -route [dict get $OAuth($jid) route]]
        }
        return {}
    }

    # oauth_begin's -proxy, -tor, -i2p and -websocket_url (ARGS, an `array
    # get`) for $jid, checked as `add` checks them: {proxy P tor T i2p I
    # websocket_url W route R}, R the route they make ("" for none), all ""
    # for an account that has a ROW, whose own the sign-in takes.
    method OAuthVia {jid row argv} {
        set via [dict create proxy "" tor "" i2p "" websocket_url "" route ""]
        if {$row ne ""} { return $via }
        set fields {}
        foreach k {proxy tor i2p websocket_url} {
            set v [dict getdef $argv -$k ""]
            dict set via $k $v
            if {$v ne ""} { lappend fields -$k $v }
        }
        if {![llength $fields]} { return $via }
        $self ValidateFields $fields
        dict set via route [$self Route [dict create jid [jid bare $jid] \
            proxy [dict get $via proxy] tor [dict get $via tor] i2p [dict get $via i2p]]]
        return $via
    }

    # POST a form to a token endpoint (RFC 6749 §3.2) as the account's
    # HTTPS, and hand -command the answer's fields, or -onerror the reason.
    # RENEW 1 is the session's own renewal, no sign-in the user asked for.
    method TokenRequest {jid endpoint form command onerror {route ""} {renew 0}} {
        set body [join [lmap {k v} $form {
            string cat [::tacky::UriEncode $k] = [::tacky::UriEncode $v]
        }] &]
        set via [if {$renew} {list -acc $jid} else {$self HttpAcc $jid}]
        if {![llength $via] && $route ne ""} { set via [list -route $route] }
        if {[catch {
            $options(-owner) http SignIn -method POST -url $endpoint {*}$via \
                -type application/x-www-form-urlencoded -body $body -secret_body 1 \
                -headers {Accept application/json} \
                -command [mymethod TokenAnswer $command $onerror] -onerror $onerror
        } err]} {
            {*}$onerror $err
        }
    }

    method TokenAnswer {command onerror r} {
        if {[catch {OAuthJson "the token request" $r} m]} {
            {*}$onerror $m
        } elseif {[dict getdef $m access_token ""] eq ""} {
            {*}$onerror "the token endpoint answered no access_token"
        } elseif {[string tolower [dict getdef $m token_type bearer]] ne "bearer"} {
            # RFC 6749 §7.1: a token of another type (DPoP, MAC) is not one
            # to present as a bearer token.
            {*}$onerror "the token endpoint issued a [dict get $m token_type] token, not a bearer one"
        } else {
            {*}$command $m
        }
    }

    # The connection's OAuth token was refused (client.tcl). With a refresh
    # token it is renewed (RFC 6749 §6) and an enabled account dials again
    # with the new one -- once per sign-in: a token a refresh just issued,
    # refused before the account came up with it, is not renewed again
    # (OAuthSignedIn forgets the guard at ready, so a token that expires
    # later is renewed in its turn). Otherwise the dead token is forgotten
    # and the row kept; the auth error the session ends with is the user's
    # cue to sign in again.
    method OAuthTokenRejected {jid condition} {
        set row [$self Row $jid]
        if {$row eq ""} return
        set token [dict get $row oauth_token]
        if {[dict get $row oauth_refresh_token] eq "" || [dict get $row oauth_token_endpoint] eq ""
                || ([info exists Renewed($jid)] && $Renewed($jid) eq $token)} {
            jlog warn "the OAuth token was refused ($condition) and is forgotten" -acc $jid
            $self set -acc $jid -oauth_token ""
            return
        }
        jlog inform "the OAuth token was refused ($condition); renewing it" -acc $jid
        $self TokenRequest $jid [dict get $row oauth_token_endpoint] [ClientAuth [list \
            grant_type refresh_token refresh_token [dict get $row oauth_refresh_token] \
            client_id [dict get $row oauth_client_id]] [dict get $row oauth_client_secret]] \
            [mymethod OAuthRenewed $jid] [mymethod OAuthRenewFailed $jid] "" 1
    }

    # The account came up (client.tcl's ready): the token it holds now is
    # one a later refusal may renew.
    method OAuthSignedIn {jid} {
        unset -nocomplain Renewed($jid)
    }

    method OAuthRenewed {jid tokens} {
        set row [$self Row $jid]
        if {$row eq ""} return
        set fields [list -oauth_token [dict get $tokens access_token]]
        if {[dict exists $tokens refresh_token]} {
            lappend fields -oauth_refresh_token [dict get $tokens refresh_token]
        }
        $self set -acc $jid {*}$fields
        set Renewed($jid) [dict get $tokens access_token]
        jlog inform "the OAuth token was renewed" -acc $jid
        # A session the password already signed in is left up: the new
        # token is for its next dial.
        set client [$self live_client -acc $jid]
        if {$client ne "" && [$client conn state] eq "connected"} {
            $client configure -oauth-token [dict get $tokens access_token]
        } elseif {[dict get $row enabled]} {
            $self enable -acc $jid
        }
    }

    method OAuthRenewFailed {jid msg} {
        jlog warn "the OAuth token could not be renewed: $msg" -acc $jid
        if {[$self Row $jid] ne ""} { $self set -acc $jid -oauth_token "" }
    }

    # An OAuth endpoint's JSON answer as a dict, or an error naming what
    # the server said: its RFC 6749 §5.2 error and description when it
    # gave them, else the status.
    proc OAuthJson {what r} {
        set status [dict get $r status]
        if {[catch {::tacky::core::json::parse [dict get $r body]} m] || [catch {dict size $m}]} {
            set m {}
        }
        if {$status < 200 || $status >= 300} {
            set why "HTTP $status"
            if {[dict exists $m error]} { set why [dict get $m error] }
            if {[dict exists $m error_description]} { append why ": [dict get $m error_description]" }
            error "$what was refused: $why"
        }
        if {![dict size $m]} { error "$what answered no JSON object" }
        return $m
    }

    # A token request's form with the client's secret (client_secret_post,
    # RFC 6749 §2.3.1) when it has one; a public client sends none.
    proc ClientAuth {form secret} {
        if {$secret ne ""} { lappend form client_secret $secret }
        return $form
    }

    # Secret randomness: tackycrypto's CSPRNG (::tacky::omemo::random), and nothing weaker.
    proc OAuthRandom {n} {
        if {![llength [info commands ::tacky::omemo::random]]} {
            error "no secure random source (tackycrypto is not loaded)"
        }
        tacky::omemo::random $n
    }

    # RFC 4648 §5, unpadded (RFC 7636 §4.1, §4.2).
    proc Base64Url {bytes} {
        string map {+ - / _ = ""} [binary encode base64 $bytes]
    }

    # Base64Url's inverse; an error for what is not unpadded base64url.
    proc Base64UrlDecode {text} {
        if {![regexp {^[A-Za-z0-9_-]*$} $text] || [string length $text] % 4 == 1} {
            error "not base64url"
        }
        set b64 [string map {- + _ /} $text]
        append b64 [string repeat = [expr {(4 - [string length $b64] % 4) % 4}]]
        binary decode base64 -strict $b64
    }

    # The sign-in under way, as the host may carry it across a reload of
    # its own (oauth_begin's oauth_pending, oauth_finish -oauth_pending):
    # "tp1." and the base64url of a JSON object naming the account, the
    # flow, the state and, in the code flow, the PKCE verifier, the token
    # endpoint, the client id and secret and the redirect. Not sealed: it
    # is the host's to keep as it keeps a password, and secret like one
    # (redact.tcl hides oauth_pending); what it names is checked again
    # when it comes back (OAuthPendingDecode).
    proc OAuthPendingEncode {jid p} {
        set kv [list acc [jid bare $jid]]
        foreach k {flow state verifier token_endpoint client_id client_secret redirect_uri
                proxy tor i2p websocket_url} {
            if {[dict exists $p $k] && ($k ni {proxy tor i2p websocket_url} || [dict get $p $k] ne "")} {
                lappend kv $k [dict get $p $k]
            }
        }
        set fields {}
        foreach {k v} $kv { lappend fields $k [::tacky::core::json::string $v] }
        return tp1.[Base64Url [encoding convertto utf-8 [::tacky::core::json::object {*}$fields]]]
    }

    # OAuthPendingEncode's inverse, for the account it was made for: a dict
    # as OAuth($jid) holds it, or an error naming what is wrong (never the
    # values: they are secrets).
    proc OAuthPendingDecode {jid text} {
        if {![string match tp1.* $text]
                || [catch {encoding convertfrom utf-8 [Base64UrlDecode [string range $text 4 end]]} raw]
                || [catch {::tacky::core::json::parse $raw} m] || [catch {dict size $m}]} {
            error "oauth_pending is not one oauth_begin answered"
        }
        if {[jid bare [dict getdef $m acc ""]] ne [jid bare $jid]} {
            error "oauth_pending is another account's sign-in"
        }
        set flow [dict getdef $m flow ""]
        set need [dict create implicit {state redirect_uri} \
            code {state verifier token_endpoint client_id redirect_uri}]
        if {![dict exists $need $flow]} { error "oauth_pending names no flow" }
        set p [dict create seq "" flow $flow]
        foreach k [dict get $need $flow] {
            if {[dict getdef $m $k ""] eq ""} { error "oauth_pending names no $k" }
            dict set p $k [dict get $m $k]
        }
        # The route and the WebSocket it was begun with (oauth_begin's -proxy,
        # -tor, -i2p, -websocket_url), checked again by the caller (OAuthVia).
        foreach k {proxy tor i2p websocket_url} { dict set p $k [dict getdef $m $k ""] }
        if {$flow eq "code"} {
            dict set p client_secret [dict getdef $m client_secret ""]
            set why [tacky_http_url_refusal [dict get $p token_endpoint]]
            if {$why ne ""} { error "oauth_pending's token_endpoint is refused: $why" }
        }
        return $p
    }

    # Why a sign-in's client_uri or redirect_uri cannot be registered, ""
    # when they can: the client's home page is an https URL (Prosody's
    # mod_http_oauth2 wants one, RFC 7591 §2 a URL), and a native client's
    # redirect (RFC 8252 §7) is the out-of-band urn, plain http to this
    # machine (a loopback address, any port), https, or a private-use
    # scheme (`com.example.app:/cb`) -- never plain http elsewhere, which
    # would send the code over the network in clear.
    proc OAuthUrisProblem {clientUri redirectUri} {
        if {![regexp {^https://[^\s/?#@]+(?:[/?#]\S*)?$} $clientUri]} {
            return "client_uri is not an https URL: $clientUri"
        }
        if {$redirectUri eq "urn:ietf:wg:oauth:2.0:oob"
                || [regexp {^http://(?:127\.0\.0\.1|\[::1\]|localhost)(?::[0-9]{1,5})?(?:[/?#]\S*)?$} $redirectUri]
                || [regexp {^https://[^\s/?#@]+(?:[/?#]\S*)?$} $redirectUri]} {
            return ""
        }
        if {[regexp {^([A-Za-z][A-Za-z0-9+.-]*):\S+$} $redirectUri -> scheme]
                && [string tolower $scheme] ni {http https javascript data file vbscript}} {
            return ""
        }
        return "redirect_uri is not the out-of-band urn, a loopback http URL, https or a private scheme: $redirectUri"
    }

    # The issuer a metadata URL is of: RFC 8414 §3.1's well-known path put
    # between the origin and the issuer's path, or OpenID's appended to the
    # issuer. "" for a URL of neither shape: nothing to hold it to.
    proc OAuthIssuer {url} {
        if {[regexp {^([^:/?#]+://[^/?#]*)/\.well-known/oauth-authorization-server(/[^?#]*)?$} $url -> origin path]} {
            return $origin$path
        }
        if {[regexp {^([^:/?#]+://[^?#]*?)/\.well-known/openid-configuration$} $url -> issuer]} {
            return $issuer
        }
        return ""
    }

    # The device-link URI, one shape both ways:
    #
    #   xmpp:<jid>?login;token=<t>;ua=<ua>;mech=<mech>[;ws=<url>]
    #       [;omemo=<device id>;ofp=<fingerprint>;osec=<secret>]
    #
    # An XEP-0147 URI with this application's own `login` query type
    # (mirrored by the browser client's protocol/xmpp-uri.ts, which parses
    # it too). Values are percent-encoded on the way out -- a token is
    # base64 and carries + / = -- and decoded on the way in. `build` takes
    # a dict {jid token ua mech ?ws? ?omemo ofp osec?}; `parse` returns one,
    # with ws "" when absent, and errors on anything that is not such a link.
    # way (since 1.5.0) is how the showing device reaches the server: tor, i2p
    # or proxy, "" for directly. Its address and login are not in the link:
    # they are that device's, and the new one asks its user.
    # omemo, ofp and osec are the OMEMO verification the link carries
    # (link.tcl): the showing device's id, its identity key's
    # fingerprint (lowercase hex) and a one-time secret of 32 bytes
    # (base64url, unpadded); all three or none, "" for a link without them.
    proc LoginUri {op value} {
        switch -- $op {
            build {
                set uri "xmpp:[::tacky::UriEncode [dict get $value jid]]?login"
                foreach {key field} {token token ua ua mech mech ws ws way way omemo omemo ofp ofp osec osec} {
                    if {![dict exists $value $field] || [dict get $value $field] eq ""} continue
                    append uri ";$key=[::tacky::UriEncode [dict get $value $field]]"
                }
                return $uri
            }
            parse {
                # The one RFC 5122 reader (roster.tcl ::tacky::XmppUri): a
                # fragment, the xmpp://authority/ form (the account to act
                # from, which a first run has none of) and strict decoding.
                set u [::tacky::XmppUri $value]
                set action [dict get $u action]
                if {$action ne "login"} {
                    error "not a device sign-in link (query type is \"$action\", not login)"
                }
                if {[catch {::tacky::LinkJid [dict get $u jid] 1} address] || ![jid valid-account $address]} {
                    error "the link names no account"
                }
                set out [dict create jid $address token "" ua "" mech "" ws "" way "" \
                    omemo "" ofp "" osec ""]
                dict for {k v} [dict get $u params] {
                    if {$k in {token ua mech ws way omemo ofp osec}} { dict set out $k $v }
                }
                set given [lmap k {omemo ofp osec} { expr {[dict get $out $k] ne ""} }]
                if {"1" in $given} {
                    if {"0" in $given} {
                        error "the link's OMEMO verification is incomplete (omemo, ofp and osec go together)"
                    }
                    set dev [dict get $out omemo]
                    set fp [string tolower [dict get $out ofp]]
                    if {![string is entier -strict $dev] || $dev <= 0 || $dev > 0x7fffffff
                            || ![regexp {^[0-9a-f]{64,}$} $fp]
                            || [catch {Base64UrlDecode [dict get $out osec]} secret]
                            || [string length $secret] != 32} {
                        error "the link's OMEMO verification is malformed"
                    }
                    dict set out omemo [expr {$dev + 0}]
                    dict set out ofp $fp
                }
                if {![regexp {^[a-z0-9]{0,16}$} [dict get $out way]]} {
                    error "the link's way is malformed"
                }
                foreach k {token ua mech} {
                    if {[dict get $out $k] eq ""} {
                        error "the link is missing its $k"
                    }
                }
                # The token goes to whatever the link names: never in clear.
                if {[dict get $out ws] ne ""
                        && ![string match -nocase wss://?* [dict get $out ws]]} {
                    error "the link's websocket is not wss://"
                }
                return $out
            }
            default { error "LoginUri: build or parse, not $op" }
        }
    }

    # The links a host is handed (a QR code, a pasted URI), read one way:
    #
    #   xmpp:<jid>?login;token=..;ua=..;mech=..   a device link (LoginUri):
    #       action login, jid the account; add_from_uri adds it
    #   xmpp:[user@]domain?register[;preauth=T]   XEP-0445 (and XEP-0147's
    #       register query): action register, domain the server to register
    #       at, username and jid when the link names the account, preauth
    #       the invitation token ("" for a plain registration link)
    #   xmpp:user@domain?roster[;preauth=T][;ibr=y][;name=N]   XEP-0379:
    #       action roster, jid the inviter (roster accept_invite), ibr 1
    #       when the token also registers an account at their domain
    #       (XEP-0445 3.2)
    #   xmpp:JID?ACTION[;key=value]*   the other query types of XEP-0147's
    #       registry (since 1.2.0; QueryKeys): action the type, jid the
    #       path's JID (a room for join, a service for command, disco,
    #       pubsub), params its registered keys as given (others dropped,
    #       as XEP-0147 §2 says to), for the host to act on with the user;
    #       trust-message (XEP-0434) keeps its encryption here, and its keys
    #       are omemo apply_trust_uri's to read from the link itself
    #
    # -> {action jid domain username preauth ibr name way params}, every key
    # present; params {} for login, register and roster, way "" but for login.
    # A login link's token is not repeated: add_from_uri reads it. Errors
    # on any other query type, on a link naming no server or account, and
    # on a token that is empty, longer than 1024 characters or carries a
    # space or control character (no server issues one; such a link was
    # mangled on the way).
    # XEP-0147's registry (version 1.3 and the XEP-0434 entry): each query
    # type parse_uri reads beyond login, register and roster, and the keys
    # it keeps.
    typevariable QueryKeys {
        command       {action node}
        disco         {node request type}
        invite        {jid password}
        join          {password}
        message       {body from id subject thread type}
        pubsub        {action node}
        recvfile      {mime-type name sid size}
        remove        {}
        sendfile      {}
        subscribe     {}
        trust-message {encryption}
        unregister    {}
        unsubscribe   {}
        vcard         {}
    }

    proc LinkUri {uri} {
        set u [::tacky::XmppUri $uri]
        set action [dict get $u action]
        set params [dict get $u params]
        set out [dict create action $action jid "" domain "" username "" \
            preauth "" ibr 0 name "" way "" params {}]
        switch -- $action {
            login {
                set p [LoginUri parse $uri]
                dict set out jid [dict get $p jid]
                dict set out domain [jid domain [dict get $p jid]]
                dict set out username [jid username [dict get $p jid]]
                dict set out way [dict get $p way]
                return $out
            }
            register {
                set raw [dict get $u jid]
                if {[string first @ $raw] >= 0} {
                    if {![jid valid-account $raw]} { error "the link names no account" }
                    set address [jid norm [jid bare $raw]]
                    dict set out jid $address
                    dict set out username [jid username $address]
                    dict set out domain [jid domain $address]
                } else {
                    if {[catch {::tacky::LinkJid $raw} address]
                            || ![regexp {^[[:alnum:]-]+(\.[[:alnum:]-]+)*$} $address]} {
                        error "the link names no server"
                    }
                    dict set out domain $address
                }
            }
            roster {
                set p [::tacky_roster::ParseInviteUri $uri]
                dict set out jid [dict get $p jid]
                dict set out domain [jid domain [dict get $p jid]]
                dict set out username [jid username [dict get $p jid]]
                dict set out name [dict get $p name]
                set ibr [string tolower [dict getdef $params ibr ""]]
                dict set out ibr [expr {$ibr in {y yes 1 true}}]
            }
            default {
                if {![dict exists $QueryKeys $action]} {
                    error "not a link libtacky reads (query type is \"$action\": login, register, roster or one of XEP-0147's registry)"
                }
                set bare [expr {$action in {join invite subscribe unsubscribe remove vcard trust-message}}]
                # A room is held to what an invitation's is: its name may be one
                # its server took and PRECIS refuses (a middle dot).
                if {[catch {if {$action in {join invite}} {
                    ::tacky::InvitedRoom [dict get $u jid]
                } else {
                    ::tacky::LinkJid [dict get $u jid] $bare
                }} address]} {
                    error "the link names no address"
                }
                dict set out jid $address
                dict set out domain [jid domain $address]
                dict set out username [jid username $address]
                set kept {}
                foreach k [dict get $QueryKeys $action] {
                    if {![dict exists $params $k]} continue
                    set v [dict get $params $k]
                    # A body may hold line breaks; nothing else a control
                    # character, and nothing past what a link carries.
                    set bad [expr {$k eq "body" ? {[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]} : {[\x00-\x1f\x7f]}}]
                    if {[string length $v] > 4096 || [regexp $bad $v]} {
                        error "the link's $k is malformed"
                    }
                    dict set kept $k $v
                }
                if {$action eq "invite" && [dict exists $kept jid]} {
                    if {[catch {::tacky::LinkJid [dict get $kept jid] 1} who]} {
                        error "the link's invitee is no address"
                    }
                    dict set kept jid $who
                }
                if {$action eq "message" && [dict exists $kept from]} {
                    if {[catch {::tacky::LinkJid [dict get $kept from]} who]} {
                        error "the link's sender is no address"
                    }
                    dict set kept from $who
                }
                dict set out params $kept
                return $out
            }
        }
        if {[dict exists $params preauth]} {
            set token [dict get $params preauth]
            if {[string length $token] > 1024 || ![regexp {^[[:graph:]]+$} $token]} {
                error "the link's invitation token is malformed"
            }
            dict set out preauth $token
        } elseif {[dict get $out ibr]} {
            error "the link offers registration without an invitation token"
        }
        return $out
    }

    method remove {args} {
        set jid [dict get $args -acc]
        $self Require $jid
        set id [$self Id $jid]
        # A sign-in under way would make the account again at oauth_finish.
        $self OAuthDrop $jid
        foreach check [array names Checks] {
            if {[info exists Checks($check)] && [dict get $Checks($check) jid] eq [jid norm $jid]} {
                $self CheckDone $check transport "the account was removed"
            }
        }
        $options(-owner) ForgetLockedWords $jid
        unset -nocomplain Renewed($jid) LastCert($jid) CertShown($jid) Disconnected($jid)

        $options(-owner) emit account <Removed> -acc $jid

        set client [$self live_client -acc $jid]
        if {$client ne ""} {
            # Before the teardown, in order (tacky_client shutdown): what
            # the account has going ends while the link is up -- its calls
            # hang up, its transfers fail -- then the stream closes, the
            # client goes off the network (-enabled 0, so nothing the
            # handlers write waits in an outbox), then every request still
            # out (a host's token among them) is answered once, by its error.
            # First of all, while the stream is up, every push target the
            # account declared is disabled on the server (push DisableNow,
            # M5 of the push review of 2026-12-22): without it the server
            # kept pushing to a device that can no longer open what comes.
            # Best effort: the disables go ahead of the stream's close on
            # the same stream, unanswered; offline, nothing goes.
            catch {$client push DisableNow}
            catch {$client shutdown "account removed"}
            # An anonymous account's downloaded files go with it, those no
            # other account holds (atrest.tcl ForgetDownloads, review GR M2):
            # read from its store, which goes with the client next.
            if {$id eq ""} {
                if {[catch {$client file ForgetDownloads} err]} {
                    jlog warn "the guest's downloaded files were not all deleted: $err" -acc $jid
                }
            }
            catch {$client destroy}
        }

        # An anonymous account had no row of its own: its client's
        # temporary store went with the client, its files above.
        if {$id eq ""} {
            unset -nocomplain Anon([AnonKey $jid])
            return
        }

        # Cascades: everything keyed by this account id goes with it.
        $options(-store) commit [list [::tacky::core::storage::op_account_remove $id]]

        # The account's own files go too: its store (history, OMEMO keys,
        # roster, settings -- the client above has closed it) with
        # every sidecar SQLite may leave, the upstream <jid>.db an old
        # install may still hold.
        # Attachments are hash-keyed and shared across accounts, so they stay.
        # A store whose rename failed at this start (storage MoveStore)
        # goes under the name it kept.
        if {$options(-data-dir) ne ""} {
            set bases [list [file join $options(-data-dir) $jid.aps] \
                            [file join $options(-data-dir) $jid.db]]
            if {![catch {$options(-owner) storage AccountStorePath $jid} at] && $at ne ""} {
                lappend bases $at
            }
            foreach base [lsort -unique $bases] {
                file delete -- $base $base-wal $base-shm $base-journal
            }
        }
    }

    method enable {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]
        # Enabled is connected: a `disconnect` of this process is over.
        if {[info exists Disconnected($jid)]} {
            unset Disconnected($jid)
            $options(-owner) emit account <Connected> -acc $jid
        }
        set client [$options(-owner) client $jid]

        # An anonymous account: no credential to hand on, nothing stored.
        if {[$self IsAnonymous $jid]} {
            set key [AnonKey $jid]
            $client configure -enabled 1 -password "" {*}[$self endpointOptions $row] \
                -nick [dict get $row nick] \
                -tls-ca [$options(-owner) tlsCaFiles] \
                {*}[$options(-owner) connSettings] \
                -tls-overrides [$self TlsOverrides $jid]
            array unset LastCert $key
            $client connect
            if {![dict get $row enabled]} {
                dict set Anon($key) enabled 1
                $options(-owner) emit account <Enabled> -acc $key
            }
            return
        }

        # Always propagate the latest credentials and endpoint from storage
        # to client/conn: a URL or host set after the client was built must
        # reach the next connect, not the one after a restart. The FAST token
        # counts as a credential; the user-agent id is made here on first use.
        $client configure -enabled 1 -password [dict get $row password] \
            {*}[$self endpointOptions $row] {*}[$self SignInOptions $row] \
            -user-agent-id [$self user_agent_id -acc $jid] \
            -fast-token [dict get $row fast_token] \
            -fast-token-mechanism [dict get $row fast_token_mechanism] \
            -fast-token-count [dict get $row fast_token_count] \
            -fast-token-expiry [dict get $row fast_token_expiry] \
            -fast-token-invalidate [$self InvalidatePending $jid] \
            -oauth-token [dict get $row oauth_token] \
            -tls-ca [$options(-owner) tlsCaFiles] \
            {*}[$options(-owner) connSettings] \
            -iap-kept [$self IapKept $jid] \
            -tls-overrides [$self TlsOverrides $jid]

        # A refused certificate is worth one question per connect the user
        # asked for, not one per retry.
        array unset LastCert $jid
        $client connect

        if {![dict get $row enabled]} {
            $options(-store) commit [list \
                [::tacky::core::storage::op_account_settings [$self Id $jid] -enabled 1]]
            $options(-owner) emit account <Enabled> -acc $jid
        }
    }

    # XEP-0509: the config version and pre-authentication features the
    # account's session kept, as its `iap_kept` told them (module state
    # `account` `iap`, the kept dict's text), so a new process's first dial
    # pipelines. "" when none is kept or the store cannot say. It holds no
    # credential (pipelining.tcl).
    method IapKept {jid} {
        if {[$self IsAnonymous $jid]} { return "" }
        if {[catch {$options(-store) module_get_text [$self Id $jid] account iap} kept]} { return "" }
        return $kept
    }

    method StoreIapKept {jid kept} {
        set id [$self Id $jid]
        if {$id eq ""} return
        if {$kept eq ""} {
            set op [::tacky::core::storage::op_module_delete $id account iap]
        } else {
            set op [::tacky::core::storage::op_module_put_text $id account iap $kept]
        }
        $options(-store) commit [list $op]
    }

    # Server-side password change (XEP-0077), delegates to client.
    # tacky account change_password -acc $jid -password $new ?-old_password $old? ?-command $cb? ?-onerror $ecb?
    method change_password {args} {
        set jid [dict get $args -acc]
        set client [$options(-owner) client $jid]
        $client change_password {*}[dict remove $args -acc]
    }

    # The account's server as a "server info" screen shows it, and the XML
    # console; both are the client's serverinfo module (serverinfo.tcl).
    # tacky account server_info -acc $jid -command $cb ?-onerror $ecb?
    # Answers through -command (by hand: the answer may wait for the
    # server); without one, at once with what is known.
    method server_info {args} {
        set client [$options(-owner) client [dict get $args -acc]]
        set command ""
        if {[dict exists $args -command]} { set command [dict get $args -command] }
        return [$client serverinfo fetch $command]
    }

    # tacky account xml_console -acc $jid -enabled 0|1
    #     -> {enabled 0|1 backlog {{dir D xml X bytes N ts MS} ...}}
    # (the backlog: what the session kept before, per the
    # xml_console_backlog setting; empty when turning it off)
    tackymethod xml_console {args} {
        set client [$options(-owner) client [dict get $args -acc]]
        return [$client serverinfo console [dict get $args -enabled]]
    }

    # XEP-0455: the status addresses the server listed and the last status
    # fetched from one of them (serverinfo.tcl's header).
    # tacky account outage_status -acc $jid -> OutageStatus
    tackymethod outage_status {args} {
        set jid [dict get $args -acc]
        $self Require $jid
        return [[$options(-owner) client $jid] serverinfo outage]
    }

    # XEP-0077 removal of the account at the server, delegated to the
    # client, which disables the account once the server has forgotten it.
    # The row stays until the caller says `remove`.
    # tacky account unregister -acc $jid ?-command $cb? ?-onerror $ecb?
    method unregister {args} {
        set jid [dict get $args -acc]
        set client [$options(-owner) client $jid]
        $client unregister {*}[dict remove $args -acc]
    }

    # The account off the network for this process alone (since
    # 1.3.0-rc1): what `disable` does to the stream -- push targets
    # disabled on the server first, calls ended, the stream closed, every
    # dial held -- with nothing written, so the next start connects it
    # again. A disabled account is off already: nothing to do.
    tackymethod disconnect {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]
        if {![dict get $row enabled] || [info exists Disconnected($jid)]} { return "" }
        set Disconnected($jid) 1
        $options(-owner) emit account <Disconnected> -acc $jid
        set client [$self live_client -acc $jid]
        if {$client ne ""} { catch {$client disable "account disconnected"} }
        return ""
    }

    # A disconnected (or merely offline) enabled account connects now.
    # A disabled one is refused: it is `enable`'s.
    tackymethod connect {args} {
        set jid [dict get $args -acc]
        set row [$self Require $jid]
        if {![dict get $row enabled]} {
            return -code error -errorcode {TACKY ACCOUNT DISABLED} \
                "account connect: $jid is disabled; enable it first"
        }
        $self enable -acc $jid
        return ""
    }

    # Whether `disconnect` holds the account off in this process.
    tackymethod disconnected {args} {
        return [info exists Disconnected([dict get $args -acc])]
    }

    method disable {args} {
        set jid [dict get $args -acc]
        unset -nocomplain Disconnected($jid)
        $options(-owner) emit account <Disabled> -acc $jid
        set client [$self live_client -acc $jid]
        if {$client ne ""} {
            # The account's push targets are disabled on the server first,
            # while the stream can still say so (2 s at most), then calls,
            # group calls and transfers end while the link is up, then it
            # closes, the client goes off the network (client.tcl -enabled:
            # nothing the teardown writes is held for the next session, and
            # a request made meanwhile is refused at once), then every
            # request still out is answered: no session comes to answer them
            # until the account is enabled (tacky_client disable).
            catch {$client disable "account disabled"}
        }
        if {[$self IsAnonymous $jid]} {
            dict set Anon([AnonKey $jid]) enabled 0
            return
        }
        $options(-store) commit [list \
            [::tacky::core::storage::op_account_settings [$self Id $jid] -enabled 0]]
    }

    # ---- certificates that do not verify (the header's CERTPIN) ----------
    #
    # The records and their shapes are certificates.tcl's (::tacky_cert), shared
    # with the installation's list (setting.tcl) and a registration's
    # (register.tcl). A JID with no account behind it that an in-band
    # registration is dialling (its domain: the certificate comes before the
    # form that names the user) is answered for that registration: the
    # answer is held there, the registration dials again with it, and the
    # account `add` makes for it on that domain starts with it (TakeHeld).

    # {host record ...} of the account.
    method CertRecords {jid} {
        set id [$self Id $jid]
        if {$id eq ""} {
            set key [AnonKey $jid]
            if {[info exists Anon($key)]} { return [dict get $Anon($key) certs] }
            return {}
        }
        set out {}
        foreach {host raw} [$options(-store) module_prefix $id certificate] {
            dict set out $host [::tacky_cert::decode $raw]
        }
        return $out
    }

    method PutCert {jid host rec} {
        if {[$self IsAnonymous $jid]} {
            dict set Anon([AnonKey $jid]) certs $host $rec
            return
        }
        $options(-store) commit [list [::tacky::core::storage::op_module_put_text \
            [$self Id $jid] certificate $host $rec]]
    }

    # What the session (`use` xmpp) and the HTTPS transfers (https) are
    # given (::tacky_cert::overrides): a pin taken for the other use left out.
    method TlsOverrides {jid {use xmpp}} {
        return [::tacky_cert::overrides [$self CertRecords $jid] $use]
    }

    # Whether a certificate method for $jid is a registration's: no account
    # has it, and a registration is dialling it (register.tcl Registering).
    method ForRegistration {jid} {
        if {[$self Id $jid] ne ""} { return 0 }
        if {[catch {$options(-owner) register Registering $jid} yes]} { return 0 }
        return $yes
    }

    # The pins and exceptions of the account (or of the registration for
    # that JID), one dict per host: host, sha256 ("" when none),
    # trusted_at, ignore_until and ignored_at (seconds since the epoch, 0
    # when none), and expired (the exception has ended).
    tackymethod certificates {args} {
        set jid [dict get $args -acc]
        if {[$self ForRegistration $jid]} {
            return [::tacky_cert::listing [$options(-owner) register HeldRecords $jid]]
        }
        $self Require $jid
        return [::tacky_cert::listing [$self CertRecords $jid]]
    }

    # Pin the certificate a <CertificateUntrusted> named: that one leaf is
    # accepted on the host from now on (an exception held there for that
    # use ends with it: the pin is the narrower answer), for the use the
    # refusal came from, a pin held for the other use staying as it is (-source, else the source of the refusals emitted for that host
    # and leaf; both when they do not tell; a registration's is xmpp).
    # Reconnects an enabled account, or dials the registration again.
    tackymethod trust_certificate {args} {
        set jid [dict get $args -acc]
        set reg [$self ForRegistration $jid]
        if {!$reg} { $self Require $jid }
        set host [::tacky_cert::host {*}$args]
        set fp [::tacky_cert::fingerprint {*}$args]
        set source [dict getdef $args -source ""]
        if {$reg} {
            set held [$options(-owner) register HeldRecords $jid]
            set use [::tacky_cert::use {} $host $fp [expr {$source eq "" ? "xmpp" : $source}]]
        } else {
            set held [$self CertRecords $jid]
            set keys {}
            if {[info exists LastCert($jid)]} { set keys $LastCert($jid) }
            set use [::tacky_cert::use $keys $host $fp $source]
        }
        set rec [::tacky_cert::pinned $fp $use [dict getdef $held $host {}]]
        if {$reg} {
            $options(-owner) register Hold $jid $host $rec
        } else {
            $self PutCert $jid $host $rec
            jlog inform "certificate $fp pinned for $host[expr {$use eq "" ? "" : " ($use)"}]" -acc $jid
            $self CertAnswered $jid
        }
        return [dict create host $host sha256 $fp pin_use $use]
    }

    # Accept, for seven days, the certificate the last <CertificateUntrusted>
    # for the host showed (and no other); a pin held there stays, so a
    # changed certificate is flagged again once the week is over. Answers
    # the end, seconds since the epoch. Reconnects an enabled account, or
    # dials the registration again.
    tackymethod ignore_certificate_errors {args} {
        set jid [dict get $args -acc]
        set reg [$self ForRegistration $jid]
        if {!$reg} { $self Require $jid }
        set host [::tacky_cert::host {*}$args]
        if {$reg} {
            set fp [::tacky_cert::shown [$options(-owner) register ShownRecords $jid] $host {*}$args]
            set rec [::tacky_cert::ignored [$options(-owner) register HeldRecords $jid] $host $fp xmpp]
            $options(-owner) register Hold $jid $host $rec
        } else {
            set seen {}
            if {[info exists CertShown($jid)]} { set seen $CertShown($jid) }
            set fp [::tacky_cert::shown $seen $host {*}$args]
            set keys {}
            if {[info exists LastCert($jid)]} { set keys $LastCert($jid) }
            set rec [::tacky_cert::ignored [$self CertRecords $jid] $host $fp \
                [::tacky_cert::use $keys $host $fp]]
            $self PutCert $jid $host $rec
            jlog inform "certificate $fp accepted for $host until [clock format [dict get $rec ignore_until] -gmt 1]" -acc $jid
            $self CertAnswered $jid
        }
        return [dict get $rec ignore_until]
    }

    # Forget the pin and the exception for the host: the next connect judges
    # its certificate as any other -- a reconnect of the live client too,
    # whose conn is handed the shorter list at once (it dials with what it
    # holds, and without this kept accepting the certificate on every
    # automatic reconnect until the account was enabled again). No
    # reconnect of its own.
    tackymethod untrust_certificate {args} {
        set jid [dict get $args -acc]
        set reg [$self ForRegistration $jid]
        if {!$reg} { $self Require $jid }
        set host [::tacky_cert::host {*}$args]
        if {$reg} {
            $options(-owner) register Unhold $jid $host
            return ""
        }
        if {[$self IsAnonymous $jid]} {
            set key [AnonKey $jid]
            dict set Anon($key) certs [dict remove [dict get $Anon($key) certs] $host]
        } else {
            $options(-store) commit [list [::tacky::core::storage::op_module_delete \
                [$self Id $jid] certificate $host]]
        }
        array unset LastCert $jid
        if {[info exists CertShown($jid)]} { dict unset CertShown($jid) $host }
        set client [$self live_client -acc $jid]
        if {$client ne ""} {
            $client configure -tls-overrides [$self TlsOverrides $jid]
        }
        return ""
    }

    # The user answered: ask again next time, and let an enabled account
    # dial with the answer (enable reconfigures the session and connects).
    method CertAnswered {jid} {
        array unset LastCert $jid
        set row [$self Row $jid]
        if {$row ne "" && [dict get $row enabled]} {
            $self enable -acc $jid
        }
    }

    # A connection of the account (`source` xmpp or https) refused a
    # certificate; `report` is the verifier's (host reason sha256 subject
    # issuer not_before not_after detail). Emits <CertificateUntrusted>
    # unless the same one was just reported and is still the last shown for
    # its host (certificates.tcl showing).
    method CertificateRejected {jid source report} {
        set key [::tacky_cert::key $source $report]
        set seen {}
        if {[info exists CertShown($jid)]} { set seen $CertShown($jid) }
        set last {}
        if {[info exists LastCert($jid)]} { set last $LastCert($jid) }
        if {$key in $last && [::tacky_cert::showing $seen $report]} return
        set LastCert($jid) [list {*}[lsearch -all -inline -exact -not $last $key] $key]
        if {[llength $LastCert($jid)] > $LAST_CERT_MAX} {
            set LastCert($jid) [lrange $LastCert($jid) end-[expr {$LAST_CERT_MAX - 1}] end]
        }
        set CertShown($jid) [::tacky_cert::remember $seen $report $LAST_CERT_MAX]
        $options(-owner) emit account <CertificateUntrusted> -acc $jid \
            {*}[::tacky_cert::judge [$self CertRecords $jid] $source $report -acc $jid]
    }

    # A new account starts with what the user answered while registering it
    # (register.tcl TakeHeld): the records held for its domain are copied
    # into its store, once.
    method AdoptHeld {jid} {
        if {[catch {$options(-owner) register TakeHeld $jid} held]} return
        dict for {host rec} $held {
            $self PutCert $jid $host $rec
            jlog inform "certificate answer for $host carried over from the registration" -acc $jid
        }
    }

    # The client object backend already built for an account, or "" when it has
    # none. Unlike `tacky::backend client`, this never constructs one: a dormant account
    # must stay dormant.
    method live_client {args} {
        set jid [dict get $args -acc]
        if {$jid ne "" && ![catch {jid norm $jid} n]} { set jid $n }
        set client $options(-owner).client($jid)
        if {[info commands $client] eq ""} { return "" }
        return $client
    }
}
