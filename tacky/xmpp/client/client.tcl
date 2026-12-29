tacky::type tacky_client {
    # Install order matters: a module's constructor may register with one
    # installed before it (pubsub handlers, caps features), never after.
    # pubsub and caps therefore come first; message needs both (XEP-0490,
    # XEP-0085), nick and the rest one or the other. pte_seal next: the
    # modules that sync a list (chatlist, omemo, file) declare it there, and
    # its <Ready> read of the seal keys goes out before their lists' reads.
    set mods {
        pubsub caps pte_seal bob message mam roster bookmarks presence avatar muc vcard
        nick mood activity status tune geoloc chats chatlist author extdisco calls groupcall omemo file ibb jinglefile notify sync chatsync privacy shared cleanup omemolink history verify blocking clients push
        search adhoc disco captcha serverinfo mucsub mux
        ephemeral polls webxdc mtprotoapps
        stickers spaces otr mtproto matrix matrixgateway matrixrtc muxvoice ox microblog
        linkmeta meetings chatmail
    }
    variable _modules $mods
    # Every module a client may have, the full tier's list: what `lacks`
    # tells a module this client was built without from a word that is no
    # module at all.
    typevariable ALL_MODULES $mods
    foreach mod $mods {
        component $mod -public $mod
    }

    # The modules a client has only when the build carries their protocol and
    # the account turned them on (since 1.5.0): module -> {protocol setting
    # ?NEEDED ...?}, the setting an account's own (`setting set -acc`), off
    # unless "1"; the modules it needs are there with it, whatever theirs say.
    # One that is off is not made at all: none of its packages loaded,
    # nothing advertised, asked or published. Turned on it is made at once,
    # turned off it goes (SwitchOptional).
    typevariable OPTIONAL {
        ox       {openpgp openpgp_enabled}
        chatmail {chatmail chatmail_enabled ox}
    }

    # The call tier's modules (the two-tier store: storage's
    # state `call`, accounts.db open and every <jid>.aps shut, tacky_type's
    # `client`): a client built so signs in from the account row and keeps
    # a throwaway store, for a call answered on a lock screen or in a tray
    # with nobody there to open the messages. Installed in `mods`' order, so
    # the rule above holds for them. Each is here because the call cannot be
    # had without it, found by building a call-tier client over mock_conn
    # (tests/client/test_calls_tier.tcl) and taking modules away until it
    # broke:
    #   caps      our XEP-0115 node, which the initial presence carries
    #             (presencemod ownStanza asks `caps cNode`) and calls'
    #             constructor adds its Jingle, JMI and DTLS features to
    #   presence  the initial presence itself (OnBound): RFC 6121
    #             §8.5.2.1.1 delivers a message to the bare JID, which is
    #             where a JMI <propose/> goes, only to an available resource
    #             with a non-negative priority, so a session that never said
    #             it is available is never rung
    #   extdisco  the STUN/TURN services (XEP-0215) a call's pc is built with
    #   calls     the call
    #   disco     the disco#info answer caps hashes into its ver (caps
    #             BuildQueryNode reads `disco query`) and a peer asks of the
    #             ver before it calls: without it the bind's presence could
    #             not be built at all, and no peer would see a Jingle feature
    # pubsub, which the full tier installs first, is not: none of these five
    # registers a node handler on it, and without it a call went through all
    # the same. The first list tried, {pubsub caps presence extdisco calls},
    # had it and lacked disco, and its bind failed for the want of disco.
    # Nothing that reads or writes the account's history, roster, OMEMO or
    # files is here: it all lives in <jid>.aps, which is shut. What a call
    # does without it is calls.tcl's ("The call tier"), and what the client
    # does with the stanzas none of these take is OnStanza's and
    # MessageChain's.
    #   mam       not for the call: the archive walk of a fresh session
    #             (CallInboxWalk), whose pages are sealed for the main tier
    #             as the live messages are (lockedinbox.tcl); it keeps no
    #             state but its queries in flight
    #   push      not for the call: the device's push targets enabled again
    #             on every fresh session (XEP-0357; the server keeps a
    #             registration with the session that made it), the
    #             messages locked or not, from the copy push.tcl keeps in
    #             accounts.db (its "The two-tier store")
    typevariable CALL_MODULES {caps presence extdisco calls push disco mam}
    # The walk's page: smaller than message.tcl's forward pages, as each
    # is one sealed row, opened whole at the replay.
    typevariable CALL_WALK_PAGE 100
    # How long a sealed page of the walk waits for the XEP-0490 node's
    # answer (CallReadPointsAsk) before it is told without it.
    typevariable CALL_POINTS_WAIT_MS 5000
    # Pages of one walk at most; the next session goes on from the cursor.
    typevariable CALL_WALK_PAGES 50
    # A walk from a stamp alone (a cursor with no archive id) starts this
    # far before it, as message.tcl's does from its anchor.
    typevariable CALL_WALK_MARGIN_US [expr {5 * 60 * 1000000}]
    # A time no archived message has (CallWalkAhead).
    typevariable CALL_WALK_NEVER 2100-01-01T00:00:00Z

    # `disco info` is the wire name; snit reserves `info` on every
    # instance, so the module's method is describe, as tacky/xmpp/client/installation.tcl does for
    # `storage info`.
    delegate method {disco info} to disco as Describe
    # The same for `mux destroy` (snit's `destroy` too; mux.tcl's
    # DestroyRoom).
    delegate method {mux destroy} to mux as DestroyRoom
    # `gateway resolve` is the search module's: it knows the gateways the
    # domain's disco walk found (search.tcl). `gateway` is no module of the
    # client.
    delegate method {gateway resolve} to search as Resolve
    delegate method {gateway prompt} to search as GatewayPrompt
    delegate method {gateway translate} to search as GatewayTranslate
    delegate method {gateway registration} to search as GatewayRegistration
    delegate method {gateway register} to search as GatewayRegister
    delegate method {gateway unregister} to search as GatewayUnregister
    # A gateway contact's web apps (mtproto/1, "Web apps") are the wire
    # module mtproto's, kept in webapps.tcl: they need nothing of the
    # secret chats, so they are there where the mtproto component is not
    # (the browser worker, a build without MTProto; tacky_type
    # _routeToClient lets them by).
    delegate method {mtproto webapp_list} to mtprotoapps as WebappList
    delegate method {mtproto webapp_open} to mtprotoapps as WebappOpen
    delegate method {mtproto webapp_keep} to mtprotoapps as WebappKeep
    delegate method {mtproto webapp_send_data} to mtprotoapps as WebappSendData

    component conn -public conn
    component iq -public iq
    component bus -public bus
    # What the core asks of the modules it does not name (ask.tcl).
    component ask -public ask

    # Per-account settings - the backend-level store is shared by all accounts
    component setting -public setting

    # The account's store (tacky/core/storage.tcl). Modules
    # commit their state here as module_state rows; omemo is the first, the
    # rest follow in Phase 3. `-store` hands in an open tacky_store (tests, or
    # a shared one); otherwise one is opened at -store-path, ephemeral when
    # that is empty. Reached as `$client store` (the object itself, not a
    # delegated subcommand, so modules can hold it).
    component store

    # Connection options (delegated to conn)
    delegate option -host to conn
    delegate option -connect-host to conn
    delegate option -port to conn
    delegate option -tls to conn
    delegate option -url to conn
    delegate option -username to conn
    delegate option -password to conn
    delegate option -resource to conn
    delegate option -tls-ca to conn
    # The certificates the user accepted for this account (CERTPIN,
    # account.tcl's certificate methods).
    delegate option -tls-overrides to conn
    delegate option -proxy to conn
    delegate option -allow-plain to conn
    # XEP-0495 and XEP-0509, from the installation settings happy_eyeballs
    # and iap (backend connSettings).
    delegate option -happy-eyeballs to conn
    delegate option -iap to conn
    # XEP-0509's kept config version, from the account's store (account.tcl
    # IapKept) at each enable.
    delegate option -iap-kept to conn
    # Accepted and ignored (connection.tcl's -core).
    delegate option -core to conn
    # XEP-0388 / XEP-0484 (connection.tcl's header): the device's id and
    # name, and the FAST token it signs in with instead of the password.
    delegate option -user-agent-id to conn
    # Which SASL to sign in with (connection.tcl's header): the account's
    # `sasl2` at each enable (account.tcl SignInOptions).
    delegate option -sasl2 to conn
    # What the account signed in with before (connection.tcl's header): the
    # account's row at each enable (account.tcl SignInOptions), grown by
    # OnSaslPin.
    delegate option -sasl-pin to conn
    delegate option -device-name to conn
    delegate option -software to conn
    delegate option -bind-tag to conn
    # What this client calls itself (backend's -client-name, e.g. "Example
    # (Qt)") and what kind of device it runs on (-client-form: pc, phone,
    # tablet or web). The caps module advertises them as the disco#info
    # identity; "" keeps the defaults (Tacky, pc).
    option -client-name -default ""
    option -client-form -default ""
    delegate option -fast-token to conn
    delegate option -fast-token-mechanism to conn
    delegate option -fast-token-count to conn
    delegate option -fast-token-expiry to conn
    delegate option -fast-token-invalidate to conn
    # XEP-0493: the OAuth access token it signs in with when it has no FAST
    # token (account.tcl's OAuth).
    delegate option -oauth-token to conn

    # Tacky singleton for account persistence
    option -owner -default ::tacky::backend

    # Full JID assigned by the server after binding
    option -jid -default ""

    # An anonymous account (account.tcl's): the session
    # signs in with SASL ANONYMOUS, the server names the JID, and -jid is
    # the domain until it does. -account is then the key the host named the
    # account by (the domain), every event's -acc and what the account
    # object is asked about, while -jid follows each bind. The installation
    # gives every client its account's key; "" (a client made without a
    # row) is the bare JID. -nick is the nick every room
    # join takes when the host names none (bookmarks default_nick).
    delegate option -anonymous to conn
    option -account -default "" -readonly yes
    option -nick -default ""

    # The store's raw key: the DEK tacky_storage unwrapped for the per-account
    # files (accounts.db's own on a store that was never split, the main
    # tier's on one that was); "" for a plaintext or transient store. A
    # call-tier client's is a random key of its own, for a store that is a
    # temporary file (tacky_type `client`).
    option -rawkey -default "" -readonly yes
    option -store -default "" -readonly yes
    option -store-path -default "" -readonly yes
    # 1 when the file at -store-path is this client's alone and goes with it:
    # the call tier's (tacky_type `client`), a temporary file keyed with
    # bytes nobody keeps. tacky_store deletes the file of a store it opened
    # with no path, but takes no key for one (tacky/core/storage.tcl), so
    # the call tier names a file of its own and the destructor deletes it,
    # its write-ahead log and journal with it, once the store is closed.
    option -store-throwaway -default 0 -readonly yes
    # accounts.db, the call tier's store (tacky_storage `store`), "" where
    # the backend has none to hand (a test's bare client). Where the call
    # tier keeps what it cannot read, sealed (lockedinbox.tcl): a call-tier
    # client writes there, a full one makes the account's inbox key, writes
    # its public half there and files what the call tier kept
    # (CallInboxReplay).
    option -call-store -default "" -readonly yes

    # Which modules the client is built with: `full`, every one of `mods`,
    # or `call`, CALL_MODULES alone over a throwaway store (see there).
    # Fixed for the client's life: a call-tier client becomes a full one by
    # being destroyed and built again (tacky_type PromoteClients).
    option -tier -default full -readonly yes -validatemethod ValidateTier

    method ValidateTier {opt value} {
        if {$value ni {full call}} {
            error "-tier must be full or call, got \"$value\""
        }
    }

    # This account's id inside the store; assigned by the store on first use.
    variable AccountId ""

    # The ack contract: the session defers the <a/>
    # for every inbound stanza until this client says what it was handed is
    # on disk. The sqlite3 package commits every statement outside an
    # explicit transaction before it returns (and the `$db transaction`
    # blocks of messagestore.tcl and backup.tcl commit before theirs), so
    # "handled by the modules" is "on disk" as soon as OnStanza returns:
    # what a module defers to an idle callback is never a write of what the
    # stanza said -- chats.tcl's <Updated> emits and omemo.tcl's bundle and
    # device-list republishes are events and outbound publishes, and a
    # republish lost to a crash is made at the next connect, which fetches
    # our own bundle and lists and publishes what differs. connection.tcl reports a stanza `handled` as its -onstanza
    # returns, before the next one is delivered, so `$conn durable` at any
    # point between two stanzas -- including at the top of OnStanza for the
    # next one -- releases exactly the stanzas already handled.
    #
    # When it is said. Once per batch, from an idle callback the batch's
    # first stanza arms (DurableAfter): the core's delivery (core.c)
    # hands the frames over from Tcl events, so the callback runs once the
    # backlog is drained -- one durable for a burst, not one per stanza.
    # That alone does not hold under a flood: while frames keep arriving the
    # event queue is never empty and the idle callback never runs, so every
    # <r/> of the server is answered with the h of before the flood, and
    # past its unacked limit (ejabberd's max_ack_queue, 5000) the server
    # closes the stream, the client resumes or reconnects, the stanzas come
    # again, and it loops. So it is also said
    #   - synchronously, at the top of OnStanza, once DURABLE_EVERY stanzas
    #     have been handled since the last durable (DurableCount), which
    #     holds whatever the deliverer's batching or the loop do; and
    #   - from a timer, DURABLE_MS after the first stanza not yet covered
    #     (DurableTimer): a timer event, unlike an idle callback, is served
    #     between the deliverer's batches (core.c), so a trickle the
    #     count does not reach is not held behind a busy queue either.
    # Each of the three cancels the other two: a durable covers everything
    # handled before it. The pending callbacks are cancelled by the
    # destructor.
    #
    # A host whose commit is not the durable point owns the receipt instead:
    # the browser worker's store is copied to IndexedDB on a timer, so it
    # sets ::tacky::durable_by_host to 1 before Tacky starts and calls
    # tacky::xmpp::session::durable_all itself after a sync that succeeded; this
    # client then says nothing, or the ack would go out before the copy.
    variable DurableAfter ""
    variable DurableTimer ""
    variable DurableCount 0
    # A burst's commit failed on this stream (Durable, write): its stanzas
    # were rolled back, and the session's count of what it handled still
    # includes them, so no <a/> goes out again on this stream -- the next
    # one would ack them too, and the server would drop them. The
    # stream's resume offers the count made durable before
    # of a new connection; a stream kept across a tier switch (HandOver)
    # carries it to the next client, since nothing rewinds the session's
    # count on a kept stream and the next client's first Durable would ack
    # the rolled-back stanzas.
    variable AckHeld 0
    # 1 while CallInboxReplay hands the call tier's kept stanzas to
    # HandleStanza (replaying): none of them is live.
    variable Replaying 0
    # 1 while the one being handled is a message the server did not mark as
    # held (no <delay/> of its own): live when the call tier took it.
    variable ReplayingLive 0
    typevariable DURABLE_EVERY 50
    typevariable DURABLE_MS 200

    # The XEP-0280 carbon kind (sent/received) of the message the handler
    # chain is on, "" when it came to us directly. The chain is synchronous
    # (OMEMO decrypts and re-injects within it), so the whole of one
    # stanza's handling sees it: a carbon is a copy of what another of our
    # devices got or sent, which is the one to answer it (IsCarbon).
    variable CarbonKind ""

    # What the call tier is left by this full client (CallKeepSoon), as it
    # stands at every moment and not only at a lock: an app on a phone is
    # killed far oftener than its main tier is closed. What changed since it
    # was written, `filed` and `hints`; the timer that writes it; when it was
    # written last; and the chats whose first message of ours was seen.
    # Once in CALL_KEEP_MS at most, the first change at once.
    typevariable CALL_KEEP_MS 5000
    variable CallKeepWhat {}
    variable CallKeepTimer ""
    variable CallKeepLast ""
    variable CallKeepOwn {}
    # 1 while the account's archive is walked, whose end writes it all; and 1
    # once this client saw such an end: before it the roster, the rooms and
    # our device are half known, and what the last lock wrote is better.
    variable CallKeepWalks 0
    variable CallKeepKnown 0
    # The rooms' lines the host was told of here, {chat server_id id} ->
    # whether as a mention, the newest TOLD_MAX of them.
    variable CallKeepRooms {}

    # What the call tier dropped (MessageChain): every message calls did not
    # take, and of those the ones with no <body/>, which a server's archive
    # need not keep. Said once, when the client goes (the destructor).
    variable CallTierDropped 0
    variable CallTierDroppedBare 0
    # What the call tier sealed into the account's inbox instead (MessageChain,
    # CallInboxKeep), said when the client goes; and the stanza as it came off
    # the stream, a carbon in its wrapper, while the chain is on it: what is
    # sealed, so that its replay goes through OnStanza whole.
    variable CallTierSealed 0
    variable ChainOriginal ""
    # The call tier's archive walk (CallInboxWalk): its run, bumped by each
    # fresh session so a page of an earlier one is dropped, and what it
    # sealed so far.
    variable WalkRun 0
    variable WalkSealed 0
    # 1 while it runs, and 1 once one stopped before the archive's end:
    # whom we wrote to from another device may not be known (CallersSure).
    variable CallWalking 0
    variable CallWalkShort 0
    # 1 once this client asked for the roster itself and has the answer
    # (CallRosterAsk): from then on pushes keep it.
    variable CallRosterTold 0
    # The arguments of each <CatchupDone> kept back while a call the walk or
    # the stream brought is not decided yet (CallInboxWalkDone, CallsDecided).
    variable CallWalkDones {}
    # The call tier's word of a chat read on another device across a fresh
    # session (CallReadPoints): the XEP-0490 read point it last knew per
    # item (callinbox read_points' key -> stanza-id).
    variable CallReadPoints {}
    # Waiting for the node's answer on this session, the timer that ends the
    # wait, and the walk's page held until then (CallPointsIn).
    variable CallPointsWait 0
    variable CallPointsTimer ""
    variable CallWalkHeld {}
    # 1 once CallReadPoints holds every point the node had (an answered
    # fetch, or the full client's knowledge handed down at the lock,
    # CallReadPointsSeed): an item missing from it then is a chat first
    # read on another device since.
    variable CallReadPointsWhole 0
    # What was told live while the node's answer is waited for: chat ->
    # {archive-id time ...} (CallReadAt).
    variable CallToldLive {}
    # What the full client left its call tier of the shut main tier and
    # what the call tier told since (lockedinbox.tcl hints and told), read
    # once from accounts.db (CallKept: "-" until then) and written back with
    # the messages that change them.
    variable CallHints -
    variable CallTold {}
    # The ids a host may name a given message by (CallShown) -> its key in
    # CallTold's `given`; and the keys this process gave, so that it gives
    # none twice. Past twice what that record holds, cut to as many.
    variable CallGivenIds {}
    variable CallGivenKeys {}
    # What an earlier process gave and its host never confirmed, given again
    # (CallAgain): 1 once a whole reading was made; the reading's run, the
    # span it asks for, what it found, the walk's <CatchupDone> that waits
    # for it; and how many this process gave again.
    variable CallAgainDone 0
    variable CallAgainRun 0
    variable CallAgainEnd ""
    variable CallAgainFound {}
    variable CallAgainHeld ""
    variable CallAgainCount 0
    # At most so many are given again by a process, each chat's newest first,
    # and so many pages read for it before that <CatchupDone>, which a host
    # woken by a push waits for; a next session reads on.
    typevariable CALL_AGAIN_MAX 50
    typevariable CALL_AGAIN_PAGES 3

    # The timers of `after` (the entity interface): n -> after id.
    variable Timers -array {}
    variable TimerSeq 0

    # Storage roots for modules that write files (see appdirs)
    option -data-dir -default "" -readonly yes
    option -cache-dir -default "" -readonly yes

    # 0 while the account is disabled: the client stays, to read from, but
    # touches no network -- it does not dial, writes nothing, and a request
    # is refused at once (iq -refuse) instead of waiting the offline deadline
    # out for a session that is not coming. Read from the row when backend
    # builds the client; account enable and disable set it.
    option -enabled -default 1 -configuremethod SetEnabled

    method SetEnabled {opt value} {
        set options($opt) [expr {[string is true -strict $value] ? 1 : 0}]
        if {$iq ne ""} {
            $iq configure -refuse [expr {$options($opt) ? "" : "account disabled"}]
        }
        # An account enabled again is a client with a life ahead: the next
        # disable's shutdown must run in full (the flag it set is cleared),
        # and a disable still waiting on the server's push answers is called
        # off (DisableClose). An account the server removed and the user
        # enables again is theirs to dial (registered anew, say).
        if {$options($opt)} {
            set Closed 0
            set Disabling 0
            set Removed 0
        }
    }

    # A disabled account does not dial. A client that adopted its
    # predecessor's stream (-adopt) takes it over instead, once.
    method connect {} {
        if {!$options(-enabled) || $Removed} return
        if {$KeepStream} {
            set KeepStream 0
            $self TakeOver
            return
        }
        catch {$conn configure -lang [$self Language]}
        $conn connect
    }

    # The user's language as a BCP 47 tag: the installation's `language`
    # setting, else the locale the environment names; "" when neither says
    # or what they say is no tag. The stream header's xml:lang (conn -lang)
    # and serverinfo's choice among an operator's texts.
    method Language {} {
        set lang ""
        catch {set lang [$options(-owner) setting get -key language]}
        if {$lang eq ""} {
            foreach var {LC_ALL LC_MESSAGES LANG} {
                if {[info exists ::env($var)] && $::env($var) ne ""} {
                    set lang $::env($var)
                    break
                }
            }
            set lang [lindex [split $lang .@] 0]
            if {$lang in {C POSIX}} { set lang "" }
        }
        set lang [string map {_ -} $lang]
        if {![regexp {^[A-Za-z]{1,8}(-[A-Za-z0-9]{1,8})*$} $lang]} { return "" }
        return $lang
    }

    # -- the stream across a tier switch ---------------------------------------
    #
    # A tier switch (tacky_type DemoteClients at `storage close_main`,
    # Promote at the unlock) replaces the account's client, not its
    # stream: closing it would end the server's XEP-0198 state too and
    # have the new client bind afresh -- on a phone two fresh binds per
    # lock and unlock, the server's whole presence flood each time, an
    # unlock cancelling a resume already under way. Nothing of the stream is the
    # tier's: the keys and the store are the client's, the socket, the SM
    # counters and queue, the bound resource and a dial in flight are the
    # conn's and its session's, and the conn knows its client only through
    # the callbacks below. So the old client hands its conn over (HandOver)
    # and the new one adopts it (-adopt, Adopt) and, at its `connect`, takes
    # the stream as it finds it (TakeOver).
    #
    # What a new client's modules lack is the session's start, which the
    # server does not repeat: they get a <Ready> as on a fresh session (they
    # are fresh), but the stream is not bound again, carbons are not enabled
    # again and no initial presence goes out (AdoptedReady). What the server
    # said only at the initial presence comes from the presence ledger
    # instead: every contact's last available presence the stream brought,
    # replayed through the client's own handling, and, from the call tier,
    # the subscription requests it does not answer (RFC 6121 §3.1.3: the
    # server hands those over again only at an initial presence). Our caps
    # (XEP-0115) go out again only when they differ from those on the wire:
    # a stream that started in the call tier, promoted.

    # The conn callbacks a client sets (the constructor's list).
    typevariable CONN_CALLBACKS {-emit -onbound -onready -onautherror
        -onresourceconflict -onreplaced -ondisconnect -oninterrupted -onclosed
        -onsuspended -onfasttoken -onfasttokenrejected -onfasttokenused
        -onoauthtokenrejected -oncertificate -onstanza -oniapkept -onsaslpin}
    # At most this many presences in the ledger; the oldest go first.
    typevariable LEDGER_MAX 5000
    # The ledger: full JID -> its last available presence, as it came in.
    variable Ledger {}
    # The subscription requests the call tier did not answer: bare JID ->
    # the stanza.
    variable LedgerSubs {}
    # Our caps elements on the wire: the <c/>s of the last available
    # broadcast presence this stream carried (InitialPresence, write), and
    # that presence as it was written.
    variable WireCaps ""
    variable WirePresence ""
    # 1 from an adoption until the first `connect` (TakeOver).
    variable KeepStream 0
    # 1 while the adopted stream is not ready yet: its next ready, a
    # resume, is the modules' first (AdoptedReady).
    variable ModulesFresh 0
    # 1 while the <Ready> said is an adopted stream's (AdoptedReady): the
    # server's pushes of the session start went to the call tier
    # (readyAdopted, pubsub.tcl's recheck of kept items skips it).
    variable ReadyAdopted 0
    # The handover's stanzas the conn delivered between the two clients.
    variable AdoptHeld {}
    # Set once this client's conn was handed over (HandOver).
    variable Handed 0
    # 1 when the adopted stream bound afresh between the two clients.
    variable AdoptFresh 0
    # The iq id count the stream's previous client reached, for this
    # client's iq module (the constructor seeds it after Adopt): the two
    # clients' requests share one stream, so they share one id space, or an
    # answer to the old client's request still on its way would be taken
    # by a request of this one made under the same id.
    variable AdoptIqCounter ""
    # The caps vers the stream's previous clients said (caps.tcl said): a
    # question for one of them still on its way is answered here.
    variable AdoptSaid {}

    # How many messages the call tier this stream comes from had to drop.
    variable AdoptDropped 0

    # The constructor's half of an adoption: HANDOVER is what HandOver
    # returned; the conn's callbacks are pointed here.
    method Adopt {handover callbacks} {
        set conn [dict get $handover conn]
        $conn configure {*}$callbacks -onconsole ""
        set Ledger [dict get $handover ledger]
        set LedgerSubs [dict get $handover subs]
        set WireCaps [dict get $handover wirecaps]
        set WirePresence [dict get $handover wirepresence]
        set AdoptIqCounter [dict getdef $handover iqcounter ""]
        set AdoptSaid [dict getdef $handover said {}]
        set AdoptDropped [dict getdef $handover dropped 0]
        if {[dict getdef $handover ackheld 0]} { $self HoldAcks }
        set held ::tacky_client::Held($conn)
        if {[info exists $held]} {
            set AdoptHeld [set $held]
            unset $held
        }
        if {[info exists ::tacky_client::HeldFresh($conn)]} {
            unset ::tacky_client::HeldFresh($conn)
            set AdoptFresh 1
        }
        set KeepStream 1
        jlog inform "the stream is kept across the tier switch ([$conn state])" -obj $self
    }

    # The stream given up for the account's next client: "" when there is
    # none to give (no connection, a disabled account), else the handover
    # dict -adopt takes. Called by tacky_type with the burst committed and
    # acked (Durable); the client is destroyed next, and from here it is
    # off the network: its conn is no longer its own (the destructor
    # neither closes nor destroys it) and it writes nothing. A full client
    # leaves its rooms first, as a closed stream would leave them: the
    # call tier keeps no rooms, and the account's next full client joins
    # its autojoin rooms again through its bookmarks. The iq id count goes
    # with the stream (iqcounter): the next client's requests are numbered
    # above this one's, so an answer to a request of ours still on its way
    # (a catch-up page, a roster get) finds no request of the next client
    # under its id and is dropped, not handed to that client's handler. So
    # does the ack hold (ackheld): a burst whose commit failed here left
    # the session's handled count above what is on disk, and only a new
    # connection rewinds it, so the next client acks nothing on this
    # stream either and the server sends the rolled-back stanzas again on
    # the stream after it.
    method HandOver {} {
        if {$Handed || $conn eq "" || !$options(-enabled)} { return "" }
        if {[$conn state] eq "disconnected"} { return "" }
        $self CallsLeftUndecided
        # The receipts still waiting, which the call tier sends none of.
        if {$message ne ""} { catch {$message tickwait flush} }
        if {[$self has muc]} {
            foreach {room as} [$muc Occupancies] {
                catch {$conn write [j presence -to $room/$as -type unavailable]}
            }
        }
        # Anything the conn delivers before the next client has it is held
        # for it (Adopt): the client after this one is built at once, but
        # nothing here promises the event loop does not run in between.
        set c $conn
        set ::tacky_client::Held($c) {}
        set off {}
        foreach opt $CONN_CALLBACKS { lappend off $opt "" }
        $c configure {*}$off -onconsole "" \
            -onstanza [list ::tacky_client::HoldStanza $c] \
            -onready [list ::tacky_client::HoldReady $c]
        set Handed 1
        # Every request of ours still out is answered now, while the
        # stream is still ours to take them off (WithdrawRequest): one
        # waiting offline would otherwise go out under the next client,
        # which has no handler for its answer, and one unacknowledged be
        # replayed for nothing. A handler that asks again is refused.
        $iq configure -refuse "account handed over"
        if {[$self has disco]} { catch {$self disco handOwed} }
        catch {$iq failAll "account handed over"}
        set conn ""
        set options(-enabled) 0
        set said {}
        if {[$self has caps]} { set said [$caps said] }
        return [dict create conn $c ledger $Ledger subs $LedgerSubs wirecaps $WireCaps \
            wirepresence $WirePresence iqcounter [$iq counter] ackheld $AckHeld \
            said $said dropped [expr {$CallTierDropped + ($AdoptLooked ? 0 : $AdoptDropped)}]]
    }

    # Held, and not yet handled: the conn's count for it waits until the
    # adopter has put it through OnStanza (TakeOver), so a Durable the
    # adopter makes meanwhile does not cover what it has not stored.
    proc HoldStanza {c stanza} {
        lappend ::tacky_client::Held($c) $stanza
        return defer
    }

    # A ready in between: a fresh one is marked, as the next client must
    # then run a fresh session's start (TakeOver).
    proc HoldReady {c resumed} {
        if {!$resumed} { set ::tacky_client::HeldFresh($c) 1 }
    }

    # The adopted stream as it is found: ready, the modules start on it
    # now; on its way (a dial, a resume, a wait, held offline, suspended),
    # it goes on as it was and its ready is theirs; gone, a dial.
    method TakeOver {} {
        set held $AdoptHeld
        set AdoptHeld {}
        set kept [expr {[$conn state] eq "connected" && !$AdoptFresh}]
        switch -- [$conn state] {
            connected {
                if {$AdoptFresh} {
                    set AdoptFresh 0
                    $self OnReady 0
                } else {
                    $self AdoptedReady
                }
            }
            disconnected {
                $conn connect
            }
            default {
                set ModulesFresh 1
            }
        }
        foreach stanza $held {
            if {[catch {$self OnStanza $stanza} err]} {
                jlog error "a stanza held across the tier switch failed: $err" -obj $self
            }
        }
        # Their count goes to the session they came on: on a stream that is
        # still up, as handled now; a stream gone since starts its count
        # afresh, and the server sends what was never acked again.
        if {$kept} {
            catch {$conn ReleaseDeferred}
        } else {
            catch {$conn ReleaseDeferred -drop 1}
        }
    }

    # The modules' first ready on an adopted stream (see above). AckHeld is
    # the stream's, not this client's: it stays as the handover said until
    # a new connection's ready (OnReady), whose Connected rewound the count.
    method readyAdopted {} { return $ReadyAdopted }

    # The server's session this client is on, by when it was bound (conn
    # session_since), 0 while there is none. What a full client noted under
    # it in the account's own store -- which a lock shuts, so nothing stays
    # in memory -- holds for the full client after the lock too.
    method sessionSince {} {
        if {[catch {$conn session_since} since] || ![string is entier -strict $since]} { return 0 }
        return $since
    }

    # Whether the call tier before this client had to drop a message, or one
    # before it whose full client never got to look for it.
    method adoptDropped {} { return $AdoptDropped }
    # This client's account run looks for it (accountwalk.tcl catchUp).
    variable AdoptLooked 0
    method adoptLooked {} { set AdoptLooked 1 }

    method AdoptedReady {} {
        set ModulesFresh 0
        set ReadyAdopted 1
        set options(-jid) [$self BoundJid]
        $self AnonymousReady
        catch {$options(-owner) account OAuthSignedIn [$self AccountKey]}
        $iq live 1
        $self SessionNotesTake
        $bus publish <Ready>
        set replay [concat [dict values $LedgerSubs] [dict values $Ledger]]
        foreach stanza $replay {
            if {[catch {$self HandleStanza $stanza} err]} {
                jlog error "a presence of the kept stream failed: $err" -obj $self
            }
        }
        if {$options(-tier) eq "full" && [catch {
            set own [$presence ownStanza]
            if {[CapsOf $own] ne $WireCaps} { $self WritePresence $own }
        } err]} {
            jlog warn "our caps were not said on the kept stream: $err" -obj $self
        }
        jlog inform "the kept stream is this client's: [llength $replay] presence(s) replayed" -obj $self
        $self CallInboxReplay
        $self CallInboxJudge
    }

    # What the modules learnt of others on this session (their sessionNotes
    # TEXT), written into the account's own store as the main tier closes and
    # read by the next full client on the same session (sessionTake TEXT),
    # which would ask it all again: module_state session_notes, a row
    # {SESSION TEXT} a module. The store is shut with the lock, so nothing of
    # it stays in memory. Good for one unlock, and only where the call tier
    # sealed every message it was handed: an event it dropped may have said
    # otherwise.
    typevariable SESSION_NOTES {disco avatar mux}
    method SessionNotesLeave {} {
        set since [$self sessionSince]
        if {$options(-tier) ne "full" || $options(-store-throwaway) || !$since} return
        if {[catch {$message roomwalks Settle} err]} {
            jlog warn "where the rooms were read to was not kept: $err" -obj $self
        }
        foreach mod $SESSION_NOTES {
            if {![$self has $mod]} continue
            if {[catch {
                set text [$self $mod sessionNotes]
                if {$text ne ""} { tacky::kept::put $self session_notes $mod [list $since $text] }
            } err]} {
                jlog warn "$mod: what this session learnt was not kept: $err" -obj $self
            }
        }
    }
    method SessionNotesTake {} {
        if {$options(-tier) ne "full" || $options(-store-throwaway)} return
        foreach {mod row} [tacky::kept::rows $self session_notes] {
            tacky::kept::drop $self session_notes $mod
            if {$AdoptDropped || ![$self has $mod] || [lindex $row 0] ne [$self sessionSince]} continue
            if {[catch { $self $mod sessionTake [lindex $row 1] } err]} {
                jlog warn "$mod: what this session learnt was not read: $err" -obj $self
            }
        }
    }

    # Our caps elements on the stream (WireCaps): caps.tcl's resend says
    # nothing when they are its own already.
    method wireCaps {} { return $WireCaps }

    # Whether this stream carried our available broadcast presence: the
    # contacts we share it with have it (the server broadcast it), and a
    # presence of ours directed to one of them says nothing it did not.
    method presenceSaid {} { expr {$WirePresence ne ""} }

    # The caps elements of the presences held of $bare (Ledger), in the order
    # of their addresses: what it says it can do.
    method heldCaps {bare} {
        set bare [jid norm $bare]
        set out {}
        foreach k [lsort [dict keys $Ledger]] {
            if {[jid norm [jid bare $k]] eq $bare} { lappend out $k [CapsOf [dict get $Ledger $k]] }
        }
        return $out
    }

    # Our own available broadcast presence, written now; its caps are the
    # wire's from here.
    method WritePresence {stanza} {
        $conn writeImmediate $stanza
        $self OwnOnWire [::tacky::core::xml::write $stanza] $stanza
    }

    method OwnOnWire {xml stanza} {
        set WirePresence $xml
        set WireCaps [CapsOf $stanza]
        if {[$self has caps]} { $caps onWire }
    }

    # The XEP-0115 / XEP-0390 caps elements of a presence, as the wire has
    # them.
    proc CapsOf {stanza} {
        set out {}
        foreach child [dict get $stanza children] {
            if {[dict get $child tag] eq "c"} { lappend out $child }
        }
        return $out
    }

    # The ledger's note of an inbound presence (see above). A room's own
    # (its avatar, XEP-0486) and its occupants' are not kept: rooms are joined
    # by each full client, and the ledger is in memory while the device is
    # locked.
    method LedgerNote {stanza} {
        set from [dict getdef [dict get $stanza attrs] from ""]
        if {$from eq ""} return
        set type [dict getdef [dict get $stanza attrs] type ""]
        if {[xsearch $stanza x -ns http://jabber.org/protocol/muc#user -get node] ne ""} return
        switch -- $type {
            "" - available {
                if {[jid resource $from] eq "" && [$self IsOurRoom $from]} return
                dict unset Ledger $from
                dict set Ledger $from $stanza
                if {[dict size $Ledger] > $LEDGER_MAX} {
                    # The oldest key alone: [dict keys] listed them all,
                    # per presence once the ledger is full.
                    dict for {oldest -} $Ledger break
                    dict unset Ledger $oldest
                }
            }
            unavailable - error {
                if {[jid resource $from] eq ""} {
                    set bare [jid norm $from]
                    foreach k [dict keys $Ledger] {
                        if {[jid norm [jid bare $k]] eq $bare} { dict unset Ledger $k }
                    }
                } else {
                    dict unset Ledger $from
                }
            }
            subscribe {
                if {$options(-tier) eq "call"} {
                    dict set LedgerSubs [jid norm [jid bare $from]] $stanza
                }
            }
            unsubscribe {
                dict unset LedgerSubs [jid norm [jid bare $from]]
            }
        }
    }

    # Whether JID is a room of ours: one we are in or, in the call tier, one
    # its hints have.
    method IsOurRoom {jid} {
        if {$options(-tier) ne "call"} {
            return [expr {[$self has muc] && [$muc IsKnown $jid]}]
        }
        $self CallKept
        expr {[::tacky::callinbox::room_hint $CallHints $jid] ne ""}
    }

    # The account is being disabled (account disable): what it has going
    # ends as a shutdown ends it -- <Closing> -reason R first, so calls
    # hang up and transfers fail while the link is up, then the stream
    # closes politely, the client goes off the network and every request
    # still out is answered with R -- and nothing dials until the account
    # is enabled again.
    #
    # Before any of that, while the stream is up, every push target the
    # account declared is disabled on the server (tacky_push Unregister),
    # so the server stops waking the device through its push service for
    # an account nothing here answers for; the targets stay declared, and
    # the first fresh session after `account enable` enables them again
    # with the rest (push FlushAllTargets at <Ready>). The wait is bounded
    # (DISABLE_PUSH_MS): a server that does not answer does not keep the
    # stream open. Enabled again meanwhile (SetEnabled), the stream stays
    # and the targets are enabled again at once. This is the offline
    # mode, per account.
    typevariable DISABLE_PUSH_MS 2000
    # The run of the disable under way, 0 when none (or when an enable
    # called it off).
    variable Disabling 0
    variable DisableSeq 0

    method disable {reason} {
        if {$Closed || $Disabling} return
        set run [incr DisableSeq]
        set Disabling $run
        if {!$Removed && [$self has push] && ![catch {
            $self push Unregister $DISABLE_PUSH_MS [mymethod DisableClose $run $reason]
        }]} {
            return
        }
        $self DisableClose $run $reason
    }

    method DisableClose {run reason} {
        if {$Disabling != $run} {
            # Enabled again before the server answered: the stream stays
            # and the targets go back on -- unless a later disable is under
            # way meanwhile, whose own answer closes the stream: enabled now
            # they would stay on at the server for an account nothing answers
            # for.
            if {$Disabling == 0} { catch {$self push FlushAllTargets} }
            return
        }
        set Disabling 0
        $self shutdown $reason
    }

    # -- the entity interface ---------------------------------------------------
    # What a module shared with tacky::xmpp::component may call on its
    # -client (tacky/xmpp/services/component/entity.tcl's header has the list): this
    # object is the client's entity, the component's entity the other kind.
    # write, iq, bus, emit and cget -jid are above and below; these four are
    # the rest. The bus carries <Ready>, <Disconnect>, <Closing> -reason R
    # (shutdown), <Message> STANZA and <Presence> STANZA (OnStanza) and
    # MODULE:EVENT for every emit.

    method kind {} { return client }

    # A timer the client owns: SCRIPT runs once at global level after MS ms
    # on the process's clock (tacky::clock), an error in it logged, unless
    # cancelled; destroy cancels every one left.
    method after {ms script} {
        set n [incr TimerSeq]
        set Timers($n) [tacky::clock after $ms [mymethod FireTimer $n $script]]
        return clientafter$n
    }

    method cancel {token} {
        if {![regexp {^clientafter([0-9]+)$} $token -> n]} return
        if {![info exists Timers($n)]} return
        tacky::clock after cancel $Timers($n)
        unset Timers($n)
    }

    method FireTimer {n script} {
        unset -nocomplain Timers($n)
        if {[catch {uplevel #0 $script} err]} {
            jlog error "a timer of the client failed: $err" -obj $self
        }
    }

    # LEVEL debug, info, warn or error, through jlog.
    method log {level text} {
        switch -- $level {
            debug - info - error {}
            warn { set level warning }
            default {
                return -code error "log: level must be debug, info, warn or error, not \"$level\""
            }
        }
        jlog log $level $text -obj $self
    }

    # A bus event of the client's own whose subscribers' errors are logged:
    # what a shared module does with a stanza never stops the chain, nor
    # what one does on <Closing> the shutdown.
    method PublishStanza {event args} {
        if {[catch {$bus publish $event {*}$args} err]} {
            jlog error "a subscriber of $event failed: $err" -obj $self
        }
    }

    # What the server acknowledged (conn -onacked) and what was dropped
    # unsent (-onrefused), for the modules on the bus (sm <Ack>, <Refused>:
    # message, iq, this client); the host never hears them.
    method OnAcked {stanzas} {
        $bus publish sm:<Ack> -stanzas $stanzas
    }

    method OnRefused {stanza tooLarge error condition} {
        $bus publish sm:<Refused> -stanzas [list $stanza] -too_large $tooLarge \
            -error $error -condition $condition
    }

    constructor args {
        # A conn handed over by the account's previous client (HandOver,
        # tacky_type's tier switch): its stream is kept, not dialled again.
        set adopt ""
        if {[dict exists $args -adopt]} {
            set adopt [dict get $args -adopt]
            dict unset args -adopt
        }
        set callbacks [list \
            -emit [mymethod emit] \
            -onacked [mymethod OnAcked] \
            -onrefused [mymethod OnRefused] \
            -onbound [mymethod OnBound] \
            -onready [mymethod OnReady] \
            -onautherror [mymethod OnAuthError] \
            -onresourceconflict [mymethod OnResourceConflict] \
            -onreplaced [mymethod OnReplaced] \
            -ondisconnect [mymethod OnDisconnect] \
            -oninterrupted [mymethod OnInterrupted] \
            -onclosed [mymethod OnClosed] \
            -onsuspended [mymethod OnSuspended] \
            -onfasttoken [mymethod OnFastToken] \
            -onfasttokenrejected [mymethod OnFastTokenRejected] \
            -onfasttokenused [mymethod OnFastTokenUsed] \
            -oniapkept [mymethod OnIapKept] \
            -onsaslpin [mymethod OnSaslPin] \
            -onoauthtokenrejected [mymethod OnOAuthTokenRejected] \
            -oncertificate [mymethod OnCertificateUntrusted] \
            -onstanza [mymethod OnStanza]]
        # Install conn first so delegated options (-host, -port, etc.) have a target
        if {$adopt ne ""} {
            $self Adopt $adopt $callbacks
        } else {
            install conn using conn $self.conn -autoreconnect 1 {*}$callbacks
        }

        $self configurelist $args
        if {[$conn cget -anonymous]} {
            set options(-jid) [NormJid [$conn cget -host]]
        } else {
            set options(-jid) [NormJid "[$conn cget -username]@[$conn cget -host]"]
        }

        if {$options(-store) ne ""} {
            set store $options(-store)
        } else {
            # An existing store opened at a newer schema may first build
            # indexes, a full read of its messages each: storage
            # <Upgrading> tells the host while they build (since
            # 1.3.0-rc1) and <Upgraded> once the store is open, or failed
            # to open.
            set UpgradeStep ""
            try {
                install store using tacky_store $self.store \
                    -path $options(-store-path) -rawkey $options(-rawkey) \
                    -onupgrade [mymethod OnStoreUpgrade]
            } finally {
                if {$UpgradeStep ne ""} {
                    set acc [jid bare $options(-jid)]
                    catch {tacky emit storage <Upgraded> -acc $acc -step $UpgradeStep}
                    set UpgradeStep ""
                }
            }
        }

        install setting using tacky_setting $self.setting \
            -store $store -account [$self account_id] -owner $self \
            -onchange [mymethod AccountSettingChanged]

        # Create IQ handler
        install iq using iq $self.iq -send-command [mymethod write] \
            -own-jid-command [mymethod cget -jid] \
            -withdraw-command [mymethod WithdrawRequest]
        if {$AdoptIqCounter ne ""} { $iq seed $AdoptIqCounter }
        $self SetEnabled -enabled $options(-enabled)

        # Create internal pub/sub bus
        # A subscriber's failure is logged and the rest still run (bus.tcl).
        install bus using tacky_client_bus $self.bus -onerror [list apply {{event msg opts} {
            jlog error "a subscriber of $event failed: $msg\n[dict get $opts -errorinfo]"
        }}]
        install ask using tacky_client_ask $self.ask -client $self
        # The server's acks, for the removal's footer rule (unregister).
        $bus subscribe $self sm:<Ack> [mymethod OnSmAck]
        # A request of ours a stream refused when it flushed its queue is
        # answered as refused now, not by its timeout (iq refused).
        $bus subscribe $self sm:<Refused> [mymethod OnSmRefused]

        # Create modules
        $self InitModules
        if {[$self has caps]} { $caps keepSaid $AdoptSaid }

        # Once per store: what earlier builds left of rooms' invites
        # (message.tcl TidyInvites). A failure leaves it for
        # the next start.
        if {"message" in $_modules && !$options(-store-throwaway)} {
            if {[catch {$message TidyInvites} err]} {
                jlog warn "invites not tidied: $err" -obj $self
            }
            if {[catch {$message TidyAcceptedInvites} err]} {
                jlog warn "accepted invites not marked: $err" -obj $self
            }
        }

        # The account's call inbox key (lockedinbox.tcl), made by a full
        # client over the account's own store: its private half there, its
        # public half in accounts.db for the call tier to seal to. A failure
        # costs only the sealing (the call tier drops the message) and is said.
        if {$options(-tier) eq "full" && $options(-call-store) ne ""
                && !$options(-store-throwaway)} {
            if {[catch {::tacky::callinbox::ensure_key $self $options(-call-store)} err]} {
                jlog warn "call inbox: no key made, the call tier will not keep messages: $err" -obj $self
            }
        }
    }

    method InitModules {} {
        if {$options(-tier) eq "call"} {
            set _modules [lmap mod $_modules {
                if {$mod ni $CALL_MODULES} continue
                set mod
            }]
        }
        # MTProto secret chats keep their key and counters in the store
        # for weeks: the browser worker (-transfer memory), whose store a
        # reload loses, gets no module (encryption/mtproto/mtproto.tcl).
        if {![catch {$options(-owner) cget -transfer} transfer] && $transfer eq "memory"} {
            set _modules [lsearch -all -inline -not -exact $_modules mtproto]
        }
        # A build without MTProto (protocols.mk WITH_MTPROTO) gets
        # none either: nothing advertised, the gateway's relaying answered
        # as by a client that has never heard of it, and the host's methods
        # refused {TACKY NOT_BUILT mtproto} (installation.tcl _routeToClient).
        if {![::tacky::core::build::has mtproto]} {
            set _modules [lsearch -all -inline -not -exact $_modules mtproto]
        }
        # Nor a build without MatrixRTC (WITH_MATRIXRTC) its
        # module: no https://ns.another.im/matrix-rtc/0 in caps, a gateway's call state
        # left to the chat, and groupcall's verbs on a Matrix chat refused
        # {TACKY NOT_BUILT matrixrtc} (matrixgateway.tcl AskGroupWay).
        if {![::tacky::core::build::has matrixrtc]} {
            set _modules [lsearch -all -inline -not -exact $_modules matrixrtc]
        }
        dict for {mod how} $OPTIONAL {
            if {![$self OptionalOn $mod]} {
                set _modules [lsearch -all -inline -not -exact $_modules $mod]
            }
        }
        foreach mod $_modules {
            if {![dict exists $OPTIONAL $mod]} {
                install $mod using tacky_$mod $self.$mod -client $self
            } elseif {[catch {install $mod using tacky_$mod $self.$mod -client $self} err]} {
                # An option of the account's never keeps it from signing in.
                jlog error "$mod: not turned on: $err"
                set _modules [lsearch -all -inline -not -exact $_modules $mod]
                set $mod ""
            }
        }
        # The call tier asks for XEP-0490 events as the full tier's message
        # module does (message.tcl): a read position our other device
        # publishes is a PEP event the server sends only to a resource whose
        # caps carry the +notify, and it is the one word of a room read
        # there (a 1:1 read also comes as the <displayed/> marker's carbon;
        # a room's echo says nothing). Without it a locked phone kept a
        # room's notice growing ("237 new messages") while the desktop had
        # read the room; CallInboxKeep turns the event into notify
        # <SealedRead> (lockedinbox.tcl read_by_us).
        if {$options(-tier) eq "call"} {
            $self caps addFeature urn:xmpp:mds:displayed:0+notify
            # And for XEP-0402's: a room bookmarked on another device is ours
            # from then on (lockedinbox.tcl bookmarked).
            $self caps addFeature urn:xmpp:bookmarks:1+notify
            $bus subscribe $self <Ready> [mymethod CallReadPointsAsk]
            $bus subscribe $self calls:<Missed> [mymethod CallMissed]
            # The kept stream's full client asked for the roster, so its
            # pushes come here (CallRosterPush).
            $iq handler set jabber:iq:roster [mymethod CallRosterPush]
        } elseif {$options(-tier) eq "full" && $options(-call-store) ne "" && !$options(-store-throwaway)} {
            $bus subscribe $self message:<New> [mymethod CallKeepNew]
            $bus subscribe $self notify:<Notify> [mymethod CallKeepTold]
            $bus subscribe $self message:<CatchupStarted> [mymethod CallKeepWalking 1]
            $bus subscribe $self message:<CatchupDone> [mymethod CallKeepWalked]
            foreach event {<Disconnect> <Interrupted>} { $bus subscribe $self $event [mymethod CallKeepWalking 0 -jid ""] }
            foreach event {roster:<Changed> bookmarks:<Changed> mucsub:<Changed> muc:<Joined> muc:<Left>
                    omemo:<IdentityReady> chatmail:<Verified>} {
                $bus subscribe $self $event [mymethod CallKeepSoon hints]
            }
            $bus subscribe $self muc:<NickChanged> [mymethod CallKeepNick]
            $bus subscribe $self setting:<Changed> [mymethod CallKeepSetting]
        }
    }

    # Which module keeps the chat JID as a private chat of its own -- `otr`
    # (an OTR v3 secret chat, keyed by the peer's full JID) or `mtproto` (an
    # MTProto secret chat, <peer>+e2e-<id>@D) -- or "" for an ordinary
    # chat. Every place that would read a JID with a resource as a room's
    # PM, or would sync, back up, index or preview a chat, asks this.
    method privateChat {jid} {
        if {![catch {$otr isSecretChat $jid} s] && $s} { return otr }
        if {$mtproto ne "" && ![catch {$mtproto Claims $jid} s] && $s} { return mtproto }
        return ""
    }

    # Whether an optional module (OPTIONAL) is to be there.
    method OptionalOn {mod} {
        lassign [dict get $OPTIONAL $mod] protocol key
        if {![::tacky::core::build::has $protocol]} { return 0 }
        if {![catch {$setting get -key $key} v] && $v eq "1"} { return 1 }
        dict for {other how} $OPTIONAL {
            if {$mod in [lrange $how 2 end] && [$self OptionalOn $other]} { return 1 }
        }
        return 0
    }
    # Made or taken down as its setting now says, and our presence said
    # again with the caps that gives.
    method SwitchOptional {mod} {
        if {$options(-tier) ne "full"} return
        set on [$self OptionalOn $mod]
        if {$on == ($mod in $_modules)} return
        if {$on} {
            lappend _modules $mod
            if {[catch {install $mod using tacky_$mod $self.$mod -client $self} err opts]} {
                set _modules [lsearch -all -inline -not -exact $_modules $mod]
                return -options $opts $err
            }
        } else {
            set _modules [lsearch -all -inline -not -exact $_modules $mod]
            [set $mod] destroy
            set $mod ""
            # What it wants to know of when it is back (deltachat.tcl Off).
            if {[info commands ::tacky::xmpp::client::${mod}::Off] ne ""} {
                catch {::tacky::xmpp::client::${mod}::Off $self}
            }
            # What it published goes with it (openpgp.tcl Leave).
            if {[info commands ::tacky::xmpp::client::${mod}::Leave] ne "" && ![catch {$self conn state} st]
                    && $st eq "connected"} {
                catch {::tacky::xmpp::client::${mod}::Leave $self}
            }
        }
        if {![catch {$self conn state} st] && $st eq "connected"} { catch {$self presence SendOwn} }
    }

    # One of this account's settings was written: the privacy choices
    # follow it into the sync store (privacy.tcl), once that module is
    # built (a module built before it, presence adopting the call tier's
    # copy, writes settings from its constructor).
    method AccountSettingChanged {key value} {
        dict for {mod how} $OPTIONAL {
            if {[lindex $how 1] ne $key} continue
            set needs [lrange $how 2 end]
            foreach m [if {[$self OptionalOn $mod]} {list {*}$needs $mod} else {list $mod {*}$needs}] {
                $self SwitchOptional $m
            }
            # Kept or there already for another's sake: what it says of
            # itself follows its own setting (openpgp.tcl Advertise).
            if {$mod in $_modules && "Advertise" in [info object methods [set $mod] -all -private]
                    && [[set $mod] Advertise] && ![catch {$self conn state} st] && $st eq "connected"} {
                catch {$self presence SendOwn}
            }
        }
        if {[$self has privacy] && $privacy ne ""} { $privacy OnSetting $key $value }
    }

    # Whether this client is built with module MOD (`message`, `omemo`, ...):
    # the tier's list, so a module asking from its constructor learns of one
    # installed after it as well (calls asks for omemo, which comes later).
    # What a module shared by both tiers asks before it reaches into another.
    method has {mod} {
        expr {$mod in $_modules}
    }

    # The module a host's request for WORD (a wire module: `chats`,
    # `avatar`, `gateway` for search's verbs) would need and this client was
    # built without -- a call-tier client has only CALL_MODULES, a browser
    # worker's no mtproto -- or "" when it has it, or WORD is no module of
    # the list (conn, iq, setting, a method of the client itself). Without
    # this asking, snit's "delegates method ... to undefined component"
    # was the answer (tacky_type _routeToClient).
    method lacks {word} {
        set mod [expr {$word eq "gateway" ? "search" : $word}]
        if {$mod in $ALL_MODULES && $mod ni $_modules} { return $mod }
        return ""
    }

    # The account's setting that turns an optional module on (OPTIONAL), ""
    # for a module that always is there.
    method optional {mod} {
        if {![dict exists $OPTIONAL $mod]} { return "" }
        lindex [dict get $OPTIONAL $mod] 1
    }

    # full or call (-tier).
    method tier {} { return $options(-tier) }

    method store {} { return $store }

    # Our own bare JID, normalised; read per call (an anonymous account's
    # -jid changes at bind, BoundJid).
    method bare {} { jid norm [jid bare $options(-jid)] }

    # The installation setting `profile_styles` (the host's "Show profile
    # styles"): 1 unless it is `0`. At 0 the decorative PEP of everyone but
    # us -- avatars (XEP-0084 and XEP-0153 vCards), mood, activity, tune
    # and the shared items (profile style, cover) -- is neither subscribed
    # to (no +notify in our caps), asked, kept nor told; ours is as ever.
    # Each module reads it as it is built.
    method profileStyles {} {
        expr {[tacky_setting_get $self profile_styles 1] ne "0"}
    }

    # The setting changed (tacky_type SettingChanged): each of those
    # modules adds or takes out its +notify, and turned off drops what it
    # kept of others (each told as its usual change with nothing); then our
    # presence goes once, so the server learns the new caps.
    method ProfileStylesChanged {} {
        set on [$self profileStyles]
        foreach mod {avatar mood activity tune shared} {
            if {![$self has $mod]} continue
            if {[catch {$self $mod ProfileStyles $on} err]} {
                jlog warn "profile_styles: $mod: $err" -obj $self
            }
        }
        if {![catch {$self conn state} st] && $st eq "connected"} {
            catch {$self presence SendOwn}
        }
    }

    # The storage account id for this client's bare JID, created on first use.
    # The store owns the mapping; nothing in Tcl invents an id.
    method account_id {} {
        if {$AccountId eq ""} {
            set AccountId [$store account_id [jid bare $options(-jid)]]
        }
        return $AccountId
    }

    method disconnect {} {
        if {$conn eq ""} return
        # What was handled is stored first, so the close's last <a/> counts
        # it: a server keeps or tells again what is left out. Not from
        # within a stanza's handling, which that would count half done.
        if {$DurableAfter ne "" && !$InStanza} { catch {$self Durable} }
        $conn close
    }

    # Set once shutdown has run: the client is on its way out, or off until
    # the account is enabled again (SetEnabled clears it).
    variable Closed 0
    # 1 while shutdown runs: what is written then is the teardown's.
    variable ShuttingDown 0

    # End everything the account has going, for good: the client is about
    # to be destroyed (account disable, remove; the destructor runs it too).
    # In order:
    #  - <Closing> -reason R on the bus while every module and the link are
    #    still up: calls hang up and tell their peers (calls.tcl), group
    #    calls leave their rooms (groupcall.tcl), transfers abort failed
    #    (file.tcl), each cancelling its timers;
    #  - the stream closes, with no resumption to come (<Disconnect>);
    #  - every request still pending is answered with R, those its handlers
    #    issue meanwhile included (iq failAll).
    # Idempotent. A host learns of it from what called it (account
    # <Disabled>, <Removed>), not from each module.
    method shutdown {reason} {
        if {$Closed} return
        set Closed 1
        set ShuttingDown 1
        $self CallsLeftUndecided
        $self PublishStanza <Closing> -reason $reason
        $self disconnect
        # Off the network from here (-enabled, `write`): what the handlers
        # answered below would write is not held for a next session.
        $self configure -enabled 0
        if {[$self has disco]} { catch {$self disco handOwed} }
        $iq failAll $reason
        set ShuttingDown 0
    }

    # The phone's lifecycle, forwarded to the connection (see connection.tcl's
    # header).
    method suspend {args} {
        # No timer runs while the phone sleeps.
        if {$message ne ""} { catch {$message tickwait flush} }
        return [$conn suspend]
    }
    method resume {args} {
        if {!$options(-enabled)} { return 0 }
        return [$conn resume]
    }
    method network_changed {args} {
        return [$conn network_changed]
    }
    # Whether the user is looking at the app: XEP-0352 for the session, and
    # the gate of `chats looking` (chats.tcl). Active until the host says
    # otherwise, as the backend's remembered word is; becoming active is
    # published as <Active> so chats can apply the views it held.
    variable Active 1
    method set_active {on} {
        if {![string is boolean -strict $on]} { $conn set_active $on }
        $conn set_active [expr {$on || [dict size $Holds] > 0}]
        set was $Active
        set Active [expr {!!$on}]
        if {$Active && !$was} { $bus publish <Active> }
    }
    # While a call is up the session says active (XEP-0352) whatever the
    # host said: a server's CSI queue holds back the stanzas a call lives
    # on (ejabberd's mod_client_state takes a MUX voice channel's occupancy
    # events for PEP and keeps only the newest per node, so a participant
    # who joined while we were inactive was never seen and never got our
    # frame key). KEY names the holder; the host's word is said again once
    # the last holder lets go. `active` stays the host's word (the chats'
    # looking gate).
    variable Holds {}
    method HoldActive {key on} {
        set before [dict size $Holds]
        if {$on} { dict set Holds $key 1 } elseif {[dict exists $Holds $key]} { dict unset Holds $key }
        set now [dict size $Holds]
        if {$Active || ($before > 0) == ($now > 0)} return
        catch {$conn set_active [expr {$now > 0}]}
    }
    method active {} { return $Active }
    # The backend's remembered word for a client whose session has it
    # already (an adopted stream): the client's gate alone.
    method NoteActive {on} { set Active [expr {!!$on}] }
    method set_online {on} {
        return [$conn set_online $on]
    }

    # A stanza written while the account is disabled goes nowhere: the
    # session's outbox would hold it for the next connect, stale by then
    # (a presence from a disabled account's teardown, a request's handler
    # answering failAll). A message is the user's own (since 1.5.0): written
    # while the account is off by their word it waits in the outbox as one
    # written while the link is down does, and message.tcl counts on that
    # (MarkWired). Dropped, its row stayed pending until the process ended,
    # and a correction or a reaction, which have no row, never went.
    method write {stanza} {
        if {!$options(-enabled) && ($Removed || $ShuttingDown || ![HeldWhileOff $stanza])} return
        # What we say ourselves is on disk before it leaves, a burst's
        # writes with it: the pending row a retry is judged by, and an
        # OMEMO send's ratchet step, which a crash must not roll back under
        # a message the peer already has (the same key twice). A receipt, a
        # marker or a chat state stays in the burst.
        # A commit that failed sends nothing: the row and the ratchet step
        # it was to keep are rolled back, and the peer must not hold a
        # message this store does not. The caller
        # hears the error; nothing more is acked on this stream (AckHeld).
        set content [CarriesContent $stanza]
        # The last line of an MTProto secret chat's rule 1: nothing goes to
        # its JID as a <message> (the module speaks iqs to the gateway only),
        # whatever path built it. One with content is
        # refused; a receipt, marker or chat state is dropped.
        if {[dict get $stanza tag] eq "message" && [$self ToMtprotoChat $stanza]} {
            if {$content} {
                return -code error -errorcode {MTPROTO REFUSED clear} \
                    "nothing is sent in clear to an MTProto secret chat"
            }
            jlog debug "write: a <message> to an MTProto secret chat dropped"
            return
        }
        # Nor in the clear to a chat a module carries, or carried and is off
        # (message.tcl "Carriers"), whatever path built it.
        if {$message ne "" && [set mod [$self CarrierRefuses $stanza]] ne ""} {
            return -code error -errorcode [list MESSAGE CARRIER_REFUSED $mod] \
                "nothing is sent in the clear to a chat of $mod"
        }
        # Nor to a contact whose chat is set to OpenPGP (openpgp.tcl).
        if {$message ne "" && [dict get $stanza tag] eq "message" && [$message OpenpgpRefuses $stanza]} {
            return -code error -errorcode {MESSAGE OPENPGP_REFUSED} \
                "nothing is sent in the clear in a chat set to OpenPGP"
        }
        # Our available broadcast presence: one the stream carries already
        # (the server keeps it and its contacts have it) is not said again
        # -- a client that adopted its stream learning our vCard photo's
        # hash, which its predecessor had said -- and what goes is the
        # wire's from here.
        set own [expr {[dict get $stanza tag] eq "presence"
                && [dict getdef [dict get $stanza attrs] to ""] eq ""
                && [dict getdef [dict get $stanza attrs] type ""] in {"" available}}]
        if {$own} {
            set xml [::tacky::core::xml::write $stanza]
            if {$xml eq $WirePresence} {
                jlog debug "our presence as the stream has it already, not sent again" -obj $self
                return
            }
        }
        if {$content} { $self Settle write }
        $conn write $stanza
        # The id an OpenPGP message of ours goes under (openpgp.tcl Wrote).
        if {[dict get $stanza tag] eq "message" && [$self has ox]} { $self ox Wrote $stanza }
        # A message of ours to a room comes back from it (muc.tcl
        # NoteOwnGroupchat: one that sends nothing back may not have us).
        if {$content && [dict get $stanza tag] eq "message"
                && [dict getdef [dict get $stanza attrs] type ""] eq "groupchat"} {
            catch {$self muc NoteOwnGroupchat [dict getdef [dict get $stanza attrs] to ""]}
        }
        if {$own} {
            $self OwnOnWire $xml $stanza
        }
    }

    method ToMtprotoChat {stanza} {
        if {$mtproto eq ""} { return 0 }
        set to [dict getdef [dict get $stanza attrs] to ""]
        # Version 0's <peer>@D/e2e-<n> too (mtproto.tcl Claims).
        if {![string match *+e2e-*@* $to] && ![string match */e2e-* $to]
                && ![string match */mtproto-* $to]} { return 0 }
        expr {[$self privateChat $to] eq "mtproto"}
    }

    # What a <message/> of ours may carry to a carried chat without its
    # carrier: signals that say nothing of what is written there.
    typevariable BARE_SIGNALS {
        http://jabber.org/protocol/chatstates urn:xmpp:receipts urn:xmpp:chat-markers:0
        urn:xmpp:hints urn:xmpp:sid:0
    }

    # The module whose chat the <message/> STANZA goes to, saying more than
    # that, and that did not make it; "" for none. A chat sealed once is its
    # module's while that is off too.
    method CarrierRefuses {stanza} {
        if {[dict get $stanza tag] ne "message" || [xsearch $stanza -get @type] eq "error"} { return "" }
        set to [dict getdef [dict get $stanza attrs] to ""]
        if {$to eq ""} { return "" }
        set mod ""
        foreach m [$message carriers] { if {[$self $m Routes $to]} { set mod $m; break } }
        if {$mod ne ""} {
            if {[$self $mod Passes $stanza]} { return "" }
        } else {
            set mod [$message CarriedBy [jid bare $to]]
            if {$mod eq ""} { return "" }
        }
        foreach child [dict get $stanza children] {
            if {[dict getdef $child ns ""] ni $BARE_SIGNALS} { return $mod }
        }
        return ""
    }

    # Commit the burst now (a held transaction, DurableSoon), for what must
    # be on disk before it is said: a message of ours (write), a secret
    # chat's answer to its gateway (mtproto.tcl). Nothing when no burst is
    # held. A commit that failed rolled the burst back: nothing more is
    # acked on this stream (AckHeld) and this raises {TACKY store COMMIT}.
    # (What a commit that did well ends, BurstFrom and the starts kept in it,
    # is Durable's to forget, which comes after either.)
    method Settle {{who settle}} {
        if {![$store holding]} return
        if {[catch {$store settle} err]} {
            jlog error "$who: the burst's commit failed, not sent: $err"
            $self BurstLost
            return -code error -errorcode {TACKY store COMMIT} \
                "the store could not save the message: $err"
        }
    }

    # A burst's commit failed and its writes were rolled back: nothing more
    # is acked on this stream (AckHeld), and a module that keeps in memory
    # what it wrote in the burst (OMEMO's ratchet sessions, an MTProto
    # secret chat's counters) reads the store again on <RolledBack>, else
    # the redelivery meets a ratchet already past it.
    # A burst's commit failed. The stream goes on, and what is stored next
    # lies above what was lost: killed then, or not resumed, the next walk
    # of an archive would start above it, and nobody ask for it again. So
    # where the walks have to start is kept (message LostStarts): at once
    # where the store writes again already, else with the first burst that is
    # committed, in the same commit as its rows.
    method BurstLost {} {
        # What was read of the store inside the burst went with it.
        if {[dict size $LostInside]} {
            set LostStarts $LostBefore
            set LostFrom [dict merge $LostFrom $LostInside]
            set LostInside {}
        }
        $self RolledBack
        $self NoteLost [dict keys $BurstFrom]
    }
    # What came from FROMS (CameFrom) was not stored.
    method NoteLost {froms} {
        foreach from $froms { dict set LostFrom $from 1 }
        if {$LostAt eq ""} { set LostAt $BurstAt }
        set LostKept 0
        $self KeepLost
    }
    method KeepLost {} {
        if {[catch {
            if {[dict size $LostFrom]} {
                if {[$store holding]} {
                    if {![dict size $LostInside]} { set LostBefore $LostStarts }
                    set LostInside [dict merge $LostInside $LostFrom]
                }
                # The first loss is the lowest.
                if {[catch {$message LostStarts [dict keys $LostFrom] $LostAt $LostLate} starts opts]} {
                    set LostLate 1
                    return -options $opts $starts
                }
                set LostStarts [dict merge $starts $LostStarts]
                set LostFrom {}
            }
            $message KeepLostStarts $LostStarts
        } err]} {
            jlog warn "where the next walks start is not kept yet: $err" -obj $self
            return
        }
        set LostKept 1
        if {![$store holding]} { $self LostOver }
    }
    # It is on disk.
    method LostOver {} {
        set LostStarts {}
        set LostInside {}
        set LostLate 0
        set LostAt ""
        set LostKept 0
    }
    # {from ?stamp?} of $stanza: who sent it, and for a line of a room's history
    # when the room had it, which is before it came here.
    proc CameFrom {stanza} {
        set from [dict getdef $stanza attrs from ""]
        if {[dict getdef $stanza attrs type ""] ne "groupchat"} { return [list $from] }
        foreach c [dict getdef $stanza children {}] {
            if {[dict getdef $c tag ""] eq "delay" && [dict getdef $c attrs from ""] eq [jid bare $from]} {
                return [list $from [dict getdef $c attrs stamp ""]]
            }
        }
        list $from
    }

    # The senders of the burst's stanzas (CameFrom), and when it began, us.
    variable BurstFrom {}
    variable BurstAt 0
    # Of the stanzas lost: their senders, until it is read where the walks
    # start; those starts, until they are on disk (LostKept 1: written in the
    # burst that is open); when the first was lost; and of what was read
    # inside the open burst, the senders, and the starts as before it.
    variable LostFrom {}
    variable LostStarts {}
    variable LostKept 0
    variable LostAt ""
    # The store could not be read at the loss: what is its newest row now may
    # have come after (message LostStarts).
    variable LostLate 0
    variable LostInside {}
    variable LostBefore {}

    method RolledBack {} {
        $self HoldAcks
        $self ReadAgain
    }
    method ReadAgain {} {
        if {[catch {$bus publish <RolledBack>} err]} {
            jlog error "<RolledBack>: $err"
        }
    }

    # Nothing more is acked on this stream (AckHeld). Nothing else ends it: the
    # server would keep what comes from now on until the link drops or its
    # queue is full, and what is missing here would be missing till then. So
    # the stream is left and resumed once, after a wait in which a busy file is
    # free again, and the server delivers from the last ack. Held again soon,
    # the wait is twice the last, HELD_MAX_MS at most: a disk that stays full
    # is no reason to dial all day.
    method HoldAcks {} {
        set AckHeld 1
        if {$HeldTimer ne "" || ([info exists ::tacky::durable_by_host] && $::tacky::durable_by_host)} return
        set calm [expr {[tacky::clock milliseconds] - $HeldAt > 3 * $HELD_MAX_MS}]
        set HeldWait [expr {$calm ? $HELD_MS : min($HELD_MAX_MS, 2 * $HeldWait)}]
        set HeldTimer [$self after $HeldWait [mymethod HeldOver]]
    }
    method HeldOver {} {
        set HeldTimer ""
        # (Not connected: the next stream begins from the last ack anyway.)
        if {!$AckHeld || [$conn state] ne "connected"} return
        set HeldAt [tacky::clock milliseconds]
        jlog inform "the stream is resumed, for the server to deliver again what the store failed" -obj $self
        if {[$self suspend]} { $self resume }
    }
    method AcksFree {} {
        set AckHeld 0
        if {$HeldTimer ne ""} { $self cancel $HeldTimer; set HeldTimer "" }
    }
    typevariable HELD_MS 10000
    typevariable HELD_MAX_MS 600000
    variable HeldTimer ""
    variable HeldWait 0
    variable HeldAt 0

    # Whether a burst's commit failed on this stream (AckHeld).
    method ackHeld {} { return $AckHeld }

    # A request the iq module gave up on (its timeout answered the caller,
    # failAll): off the stream's queues, so one made while the link was
    # down is not written when it returns, nor replayed on the next session
    # (iq.tcl -withdraw-command, conn withdraw). Nothing without a conn.
    method WithdrawRequest {id to} {
        if {$conn eq ""} return
        if {[catch {$conn withdraw $id $to} err]} {
            jlog debug "a request given up on was not withdrawn: $err" -obj $self
        }
    }

    # Whether STANZA, written while the account is off, waits for the next
    # connect (write).
    proc HeldWhileOff {stanza} {
        if {[dict get $stanza tag] ne "message"} { return 0 }
        # A chat state alone says what was so then, and so does a call's
        # signalling: a <propose/> held here would ring hours later.
        foreach child [dict get $stanza children] {
            if {[dict get $child ns] ni {http://jabber.org/protocol/chatstates urn:xmpp:hints urn:xmpp:sid:0
                    urn:xmpp:jingle-message:0 urn:xmpp:call-invites:0}} { return 1 }
        }
        return 0
    }

    # A message with a body or a payload of an encryption (OMEMO's, JET's
    # key transport, whatever a XEP-0380 hint names): one whose writes must
    # precede it.
    proc CarriesContent {stanza} {
        if {[dict get $stanza tag] ne "message"} { return 0 }
        foreach child [dict get $stanza children] {
            if {[dict get $child tag] in {body encrypted encryption}} { return 1 }
        }
        return 0
    }

    # The events that name a message row by its chat and its stamp, each
    # with the options they are in and the one the row's id (Message.id)
    # goes in: {stamp id chat}. emit adds the id, read off the row the stamp
    # names now, so no emitter looks it up; one whose row has gone, or is
    # no longer at the stamp the event names, passes the id itself.
    typevariable RowEvents {
        message/<Status>        {-timestamp -id -jid}
        message/<Confirmed>     {-newtimestamp -id -jid}
        message/<Reactions>     {-timestamp -id -jid}
        message/<Retracted>     {-timestamp -id -jid}
        message/<EditRefused>   {-timestamp -id -jid}
        message/<Removed>       {-timestamp -id -jid}
        message/<Expired>       {-timestamp -message_id -jid}
        message/<OwnRead>       {-timestamp -id -jid}
        message/<Readers>       {-timestamp -id -jid}
        message/<Tail>          {-timestamp -id -jid}
        message/<UploadNeeded>  {-timestamp -id -jid}
        polls/<Updated>         {-timestamp -id -jid}
        groupcall/<Invited>     {-timestamp -id -chat}
        notify/<Notify>         {-timestamp -message_id -jid}
    }

    # The step of the store's upgrade under way while the constructor opens
    # it (OnStoreUpgrade), for its <Upgraded>.
    variable UpgradeStep ""

    # tacky_store -onupgrade: storage <Upgrading> for each step before the
    # last; the constructor tells <Upgraded> once the store is open.
    method OnStoreUpgrade {step done total} {
        set UpgradeStep $step
        if {$done < $total} {
            # Straight to the host: the bus `emit` publishes on is not
            # there yet while the constructor opens the store.
            set acc [jid bare $options(-jid)]
            tacky emit storage <Upgrading> -acc $acc -step $step -done $done -total $total
        }
    }

    method emit {module event args} {
        if {[dict exists $RowEvents $module/$event]} {
            lassign [dict get $RowEvents $module/$event] tsOpt idOpt chatOpt
            if {![dict exists $args $idOpt] && [dict exists $args $tsOpt] && [dict exists $args $chatOpt]
                    && [$self has message]
                    && ![catch {$self message messagestore idAt [dict get $args $chatOpt] \
                        [dict get $args $tsOpt]} id] && $id ne ""} {
                lappend args $idOpt $id
            }
        }
        $bus publish ${module}:${event} {*}$args
        # The account's key is every event's -acc, a module's own -acc (its
        # bare JID, mux's) set aside: for an anonymous account
        # the two differ, and the host knows it by its key alone.
        if {![catch {dict exists $args -acc} has] && $has} { set args [dict remove $args -acc] }
        tacky emit $module $event -acc [$self AccountKey] {*}$args
    }

    # The key of the account this client is: what every event's -acc says
    # and what the account object is asked about, an HTTP request's -acc
    # included (httptransfer.tcl): the key its row has (-account), whatever
    # JID the server binds, as it picks one for an anonymous account at each.
    method AccountKey {} {
        if {$options(-account) ne ""} { return $options(-account) }
        return [jid bare $options(-jid)]
    }

    # An anonymous account's session is up: account <Ready> tells the host
    # the JID the server assigned (a fresh bind may assign another) and the
    # nick. Nothing for any other account.
    method AnonymousReady {} {
        if {![$self anonymous]} return
        $self emit account <Ready> -jid [jid bare $options(-jid)] -full $options(-jid) \
            -nick $options(-nick) -guest 1
    }

    # What a MUX join (native, voice, or a channel joined as a MUC room)
    # carries for an anonymous account: <guest/> in MUX's namespace, the
    # session saying it is a guest (mux-0.md 8.1); "" for any other.
    method GuestMark {} {
        if {![$self anonymous]} { return "" }
        return [j guest -ns https://ns.another.im/mux/0]
    }

    # Refuse WHAT for an anonymous account: nothing of a guest is
    # published or registered at the server, by the sign-in or by a host's
    # call (errorcode {TACKY ANONYMOUS}). Nothing for
    # any other account.
    method RefuseAnonymous {what} {
        if {![$self anonymous]} return
        return -code error -level 2 -errorcode {TACKY ANONYMOUS} \
            "an anonymous account does not $what"
    }

    # 1 for an anonymous account: a guest's session, nothing of it kept.
    method anonymous {} {
        if {$conn eq "" || [catch {$conn cget -anonymous} a]} { return 0 }
        return [expr {!!$a}]
    }

    # The JID the server bound, as `jid norm` writes it: the account's key
    # (account.tcl, the store, every event's -acc) is the normalised bare
    # JID, and a server may answer in any case, so the one account keeps one
    # spelling before and after the bind.
    method BoundJid {} {
        NormJid [$conn cget -bound-jid]
    }

    proc NormJid {j} {
        if {$j eq "" || [catch {jid norm $j} n]} { return $j }
        return $n
    }

    method OnBound {} {
        set options(-jid) [$self BoundJid]
    }

    # The initial presence: our stored show, status and priority with the
    # caps node (presence.tcl ownStanza). Not on a resume: the server
    # kept the one this session sent. Written once the <Ready> subscribers
    # have run, so the account's catch-up query (message.tcl DoCatchup, a
    # new account's first walk included) is on the wire before it: Prosody
    # (mod_mam, without send_legacy_offline_messages_to_mam_clients) hands
    # a session its offline store at the initial presence only when the
    # session has not asked the archive yet: written at the bind, every
    # missed message would come live ahead of the walk that was to bring
    # it. Written at once all the same, in the same turn as the <Ready>:
    # the session is reachable at its bare JID only from this presence
    # on, and a call proposed to it before (XEP-0353, to the bare JID)
    # goes to the archive or the offline store and never rings
    # (tests/integration/test_calls.tcl). The call tier, whose walk follows
    # the presence, asks the archive ahead of it for nothing (CallWalkAhead).
    method InitialPresence {} {
        $self WritePresence [$presence ownStanza]
    }

    method OnReady {resumed} {
        if {$resumed && $ModulesFresh} {
            # An adopted stream that was on its way: its resume is the
            # modules' first ready (TakeOver). A new connection: the
            # session rewound its count to what was durable, so a hold on
            # the acks from the stream before it is over.
            $self AcksFree
            $self AdoptedReady
            return
        }
        if {!$resumed} {
            set PwNeeded 0
            # A fresh session: the server says everything again, the
            # ledger starts over.
            set ModulesFresh 0
            set ReadyAdopted 0
            set Ledger {}
            set LedgerSubs {}
            set WireCaps ""
            set WirePresence ""
        }
        set options(-jid) [$self BoundJid]
        $self AnonymousReady
        $self AcksFree
        # XEP-0493: signed in, so a later refusal of the OAuth token may be
        # renewed again (account.tcl OAuthTokenRejected). A backend without
        # the account module (a test's) has nothing to tell.
        catch {$options(-owner) account OAuthSignedIn [$self AccountKey]}
        $iq live 1
        if {!$resumed} {
            # XEP-0280: ask the server to carbon-copy messages sent and
            # received by our other resources. Stream resumption preserves
            # carbons state, so only enable on a fresh session -- and not
            # when Bind 2 (XEP-0386) already enabled them inside the
            # authentication, which the ready event's inline list says.
            if {"urn:xmpp:carbons:2" ni [$conn inline]} {
                $iq request -type set \
                    -payload [j enable -ns urn:xmpp:carbons:2]
            }
            # A new session: what entities said to the last one is asked
            # again (disco ask), before any module asks.
            if {[$self has disco]} { $disco ForgetAnswers }
            # A new device's first questions go before all others: until it
            # is on our OMEMO lists nobody can write to it, and an answer
            # behind the archive's first page waits for the page.
            if {[$self has omemo] && [catch {$omemo AskAhead} err]} {
                jlog error "OMEMO: our lists were not asked for ahead: $err"
            }
            # What the <Ready> subscribers ask goes out after the initial
            # presence, but for the must-haves the presence is to follow
            # (the roster, carbons, the blocklist and the archive's
            # catch-up, see InitialPresence): else a fresh bind has ~35 IQs on
            # the wire ahead of it, whose answers the server sends before the
            # contacts' presences.
            $iq defer {jabber:iq:roster urn:xmpp:carbons:2 urn:xmpp:mam:2 urn:xmpp:blocking}
            try {
                $bus publish <Ready>
                $self CallWalkAhead
                $self InitialPresence
            } finally {
                $iq release
            }
        } else {
            # XEP-0410: a resumed stream may have dropped MUC membership
            # server-side while we were away. Modules that care (muc.tcl)
            # verify with a self-ping instead of redoing fresh-session
            # bootstrap work SM already preserved.
            $bus publish <Resumed>
        }
        # What the call tier kept while the main tier was shut, filed now:
        # after <Ready>, whose archive walk has taken its anchor from the
        # store as it was, so a gap from before the call tier is still
        # walked; before anything the new stream brings, which is newer.
        $self CallInboxReplay
        $self CallInboxJudge
        if {!$resumed} { $self CallInboxWalk }
    }

    method OnDisconnect {msg} {
        $self UnregisterEnded $msg
        $iq live 0
        $bus publish <Disconnect>
    }

    # The session lost its link and is bringing it back by itself
    # (session/liveness.tcl): under -autoreconnect 1 <Disconnect> never fires, so
    # this is what a module with a query in flight hears. The IQ clock moves
    # to its offline deadline -- a request SM replays on the resume must
    # not time out meanwhile -- and the modules settle what cannot wait
    # (message.tcl's catch-up brackets).
    method OnInterrupted {msg} {
        $self UnregisterEnded $msg
        $iq live 0
        $bus publish <Interrupted>
    }

    # `conn close`: no stream and none coming. The modules hear it as the
    # drop it is (message.tcl settles its catch-up and its wire marks), and
    # a request still pending goes onto the offline deadline, which answers
    # it if the account is not connected again in time.
    method OnClosed {} {
        $iq live 0
        $bus publish <Disconnect>
    }

    # `conn suspend`: the server holds the session for a resume. No IQ clock
    # runs meanwhile -- a frozen process thawing hours later would otherwise
    # time out, at once, requests whose answers the resume is delivering.
    method OnSuspended {} {
        $iq live held
    }

    method OnAuthError {msg} {
        $self UnregisterEnded $msg
    }

    # XEP-0484: the server issued this device a FAST token, or rotated the
    # one it signed in with. The account row is what the next process
    # reads, so it goes there; once this has returned (the commit is
    # synchronous) conn tells the session, whose redials present the new
    # token from then on. An error here leaves them on the old one.
    method OnFastToken {token mechanism expiry} {
        $options(-owner) account store_fast_token -acc [$self AccountKey] \
            -token $token -mechanism $mechanism -expiry $expiry
    }

    # The token is dead: the server refused it (it expired there, was
    # invalidated, or was issued to a different user-agent id) or it was
    # invalidated on purpose, and a password or an OAuth token stands
    # behind it: the session has already signed in with that and a new
    # token follows. Only that token is forgotten: a newer one stored since
    # stays. A token that is the account's only credential never comes
    # here: the session keeps it, and conn <AuthError> -relink 1 is the
    # user's cue to link the device again (account add_from_uri).
    method OnFastTokenRejected {condition token} {
        $options(-owner) account clear_fast_token -acc [$self AccountKey] -token $token
    }

    # The token went out with this count (XEP-0484): stored beside it, so
    # the next process's first presentation counts on from it.
    method OnFastTokenUsed {token count} {
        $options(-owner) account fast_token_used -acc [$self AccountKey] \
            -token $token -count $count
    }

    # XEP-0509: the config version and offer the session keeps changed (""
    # once dropped): stored for the next process (account.tcl StoreIapKept).
    method OnIapKept {kept} {
        $options(-owner) account StoreIapKept [$self AccountKey] $kept
    }

    # The sign-in reached more than the account's pin: stored in its row
    # (account.tcl StoreSaslPin), never lowered there.
    method OnSaslPin {pin} {
        $options(-owner) account StoreSaslPin [$self AccountKey] $pin
    }

    # XEP-0493: the server refused the OAuth access token. The account
    # object renews it with the refresh token when it holds one, and
    # forgets it otherwise.
    method OnOAuthTokenRejected {condition} {
        $options(-owner) account OAuthTokenRejected [$self AccountKey] $condition
    }

    # The session refused the server's certificate (CERTPIN): the account
    # object decides whether the user is asked again, and asks.
    method OnCertificateUntrusted {report} {
        $options(-owner) account CertificateRejected [$self AccountKey] xmpp $report
    }

    # Server rejected the bind with <conflict/> (our resource is already in
    # use): mint a fresh one, persist it, and reconnect with it.
    method OnResourceConflict {} {
        # A <conflict/> while the removal is out is the server ending the
        # stream of an account it has just forgotten (unregister).
        if {[llength $Unregistering]} {
            $self Unregistered
            return
        }
        if {$Removed} return
        set acc [$self AccountKey]
        set new [$options(-owner) account reroll_resource -acc $acc]
        $conn configure -resource $new
        if {!$options(-enabled)} return
        $conn connect
    }

    # The server ended our stream for another that bound the same resource
    # (a second device with this -client-name, or a restored backup): a new
    # resource, persisted, for the redial the session makes by itself under
    # its backoff, so the two stop replacing each other.
    method OnReplaced {} {
        if {[llength $Unregistering] || $Removed} return
        set acc [$self AccountKey]
        set new [$options(-owner) account reroll_resource -acc $acc]
        $conn configure -resource $new
    }

    # XEP-0077 password change. A server that answers with a form (3.3) is
    # sent it filled, once: the username, -old_password (the stored password
    # when it is not given) and the new one (tacky_register FillPasswordForm).
    #
    # A server may take a change only on a stream that signed in with the
    # password: ejabberd (mod_register) answers not-allowed ("Account must be
    # authenticated with current password") on a session signed in with a
    # FAST token (XEP-0484), and on one resumed from such, since a resume
    # keeps the first sign-in's mechanism -- after any reconnect (#59). Then,
    # when the current password is known (-old_password, else the stored
    # one), the change goes once more over a short stream of its own that
    # signs in with it (PasswordStream): no FAST, no stream management, no
    # presence, closed at the answer. The account's own stream is not
    # touched. A current password the server turns down there is told as
    # such.
    #
    # With none known (a device linked by a token, never given one) that
    # refusal is told under the errorcode {TACKY ACCOUNT PASSWORD_NEEDED}, for
    # a host to ask for it and call again with -old_password; so is a form
    # wanting one. Which server refuses is known by its refusal alone:
    # ejabberd, anotherim-server's Prosody and Openfire do and announce it
    # nowhere, a stock Prosody changes the password. So the first call on a
    # session is sent, and from its refusal on (PwNeeded) every further one
    # without -old_password fails before anything is. A <remove/> none of
    # them refuses for the token.
    typevariable PW_NEEDED {TACKY ACCOUNT PASSWORD_NEEDED}
    typevariable PW_NEEDED_TEXT "The server wants the current password to change it"
    variable PwNeeded 0

    method NeedPassword {onerror} {
        set PwNeeded 1
        if {$onerror ne ""} { ::tacky::xmpp::refusal::coded $PW_NEEDED {*}$onerror $PW_NEEDED_TEXT }
    }

    method change_password {args} {
        array set opts {-command "" -onerror "" -old_password ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $self account change_password $opts(-command) $opts(-onerror)]
        set why [::tacky_register::PasswordRefusal [$conn status]]
        if {$why ne ""} {
            error "The password is not changed: $why"
        }
        if {$PwNeeded && $opts(-old_password) eq "" && [$conn cget -password] eq ""} {
            return -code error -errorcode $PW_NEEDED $PW_NEEDED_TEXT
        }

        set payload [j query -ns jabber:iq:register {
            j username -body [$conn cget -username]
            j password -body $opts(-password)
        }]
        $iq request -type set -to [$conn cget -host] \
            -payload $payload \
            -command [mymethod OnPasswordChanged $opts(-password) \
                          $opts(-old_password) $opts(-command) $opts(-onerror) 0]
    }

    # The new password is stored whether or not the caller wanted a reply.
    method OnPasswordChanged {newPassword oldPassword command onerror formSent stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set form [expr {$formSent ? "" : [::tacky_register::PasswordForm $stanza]}]
            if {$form ne ""} {
                if {$oldPassword eq ""} { set oldPassword [$conn cget -password] }
                if {[catch {
                    ::tacky_register::FillPasswordForm $form [$conn cget -username] \
                        $oldPassword $newPassword
                } filled]} {
                    if {$filled eq $PW_NEEDED_TEXT} {
                        $self NeedPassword $onerror
                        return
                    }
                    if {$onerror ne ""} { {*}$onerror $filled }
                    return
                }
                set x [::tacky::forms::serialize $filled]
                $iq request -type set -to [$conn cget -host] \
                    -payload [j query -ns jabber:iq:register { j #as-is $x }] \
                    -command [mymethod OnPasswordChanged $newPassword $oldPassword \
                                  $command $onerror 1]
                return
            }
            # Not on this stream (#59): over one that signs in with the
            # current password, once.
            if {!$formSent && [dict get [stanza_error $stanza] condition] eq "not-allowed"} {
                if {$oldPassword eq ""} { set oldPassword [$conn cget -password] }
                if {$oldPassword ne ""} {
                    $self PasswordStream $newPassword $oldPassword $command $onerror
                } else {
                    $self NeedPassword $onerror
                }
                return
            }
            if {$onerror ne ""} {
                {*}$onerror [PasswordErrorText $stanza]
            }
            return
        }
        $self PasswordChanged $newPassword $command
    }

    # The words of a refused change: the server's text, else its condition.
    proc PasswordErrorText {stanza} {
        set errText [xsearch $stanza error text -get body]
        if {$errText eq ""} {
            set errChild [xsearch $stanza error 0 -get node]
            if {$errChild ne ""} {
                set errText [dict get $errChild tag]
            } else {
                set errText "Password change failed"
            }
        }
        return $errText
    }

    method PasswordChanged {newPassword command} {
        $conn configure -password $newPassword
        set acc [$self AccountKey]
        $options(-owner) account set -acc $acc -password $newPassword
        if {$command ne ""} {
            {*}$command ""
        }
    }

    # The stream a password change goes over when the account's own cannot
    # carry it (change_password): the account's endpoint, TLS trust and
    # proxy, its sign-in protocol and pin (-sasl2, -sasl-pin: the old
    # password is held to what the account's own stream is), signed in with $oldPassword under a resource of its own, no
    # FAST token (none presented, none asked for: no user-agent id), no
    # stream management, no reconnect. Given up after PwStreamMs.
    variable PwStream ""
    variable PwTimer ""
    typevariable PwStreamMs 30000

    method PasswordStream {newPassword oldPassword command onerror} {
        $self PasswordStreamEnd
        set opts {}
        foreach o {-host -port -tls -connect-host -url -tls-ca -tls-overrides -proxy -lang -sasl2 -sasl-pin} {
            lappend opts $o [$conn cget $o]
        }
        set done [list $newPassword $oldPassword $command $onerror]
        set PwStream [conn $self.pwconn {*}$opts \
            -username [$conn cget -username] -password $oldPassword \
            -resource tacky-password-[format %08x [expr {int(rand() * 0xffffffff)}]] \
            -autoreconnect 0 \
            -onready [mymethod PwReady $done] \
            -onautherror [mymethod PwFailed $done auth] \
            -ondisconnect [mymethod PwFailed $done transport] \
            -oncertificate [mymethod PwFailed $done certificate] \
            -onstanza [mymethod PwStanza $done]]
        catch {$PwStream configure -sm 0}
        set PwTimer [tacky::clock after $PwStreamMs [mymethod PwFailed $done timeout]]
        $PwStream connect
    }

    method PwReady {done args} {
        if {$PwStream eq ""} return
        lassign $done newPassword
        set why [::tacky_register::PasswordRefusal [$PwStream status]]
        if {$why ne ""} {
            $self PwFailed $done refused "The password is not changed: $why"
            return
        }
        $PwStream write [j iq -type set -id tacky-pw-1 -to [$conn cget -host] {
            j query -ns jabber:iq:register {
                j username -body [$conn cget -username]
                j password -body $newPassword
            }
        }]
    }

    method PwStanza {done stanza} {
        if {$PwStream eq "" || [dict get $stanza tag] ne "iq"
                || [xsearch $stanza -get @id] ne "tacky-pw-1"
                || [xsearch $stanza -get @type] ni {result error}} return
        lassign $done newPassword oldPassword command onerror
        $self PasswordStreamEnd
        if {[xsearch $stanza -get @type] eq "result"} {
            $self PasswordChanged $newPassword $command
            return
        }
        if {$onerror ne ""} { {*}$onerror [PasswordErrorText $stanza] }
    }

    method PwFailed {done why args} {
        if {$PwStream eq ""} return
        lassign $done newPassword oldPassword command onerror
        $self PasswordStreamEnd
        set text [switch -- $why {
            auth { string cat "The current password is not correct" }
            certificate { string cat "The password is not changed: the server's certificate is not trusted" }
            timeout { string cat "The password is not changed: the server did not answer" }
            refused { lindex $args 0 }
            default { string cat "The password is not changed: the server could not be reached" }
        }]
        if {$onerror ne ""} { {*}$onerror $text }
    }

    method PasswordStreamEnd {} {
        if {$PwTimer ne ""} { tacky::clock after cancel $PwTimer; set PwTimer "" }
        if {$PwStream eq ""} return
        set c $PwStream
        set PwStream ""
        catch {$c configure -onready "" -onautherror "" -ondisconnect "" -oncertificate "" \
            -onstanza "" -onclosed ""}
        catch {$c close}
        tacky::clock after idle [list catch [list $c destroy]]
    }

    # XEP-0077 §3.2 account removal: the server forgets the account. Only
    # the server side and the account disabled -- the caller takes the
    # local account away afterwards (`account remove`), so a refusal leaves
    # everything as it was and a success touches nothing local but the
    # enabled flag.
    #
    # The <remove/> goes with no `to` (3.2: none for the entity's own
    # server). Two answers mean success: the result (ejabberd sends it from
    # this session's full JID, which iq.tcl takes as the server's), or the
    # server ending the stream while the removal is out, as 3.2 says it
    # SHOULD and as ejabberd does with <conflict/> "User removed" -- read
    # as a resource conflict that would mint a resource and redial into
    # not-authorized for ever. Either way the account is disabled first
    # (it has nothing left to sign in to; the row and its data are the
    # caller's to remove) and then the callers hear success. A second call
    # while one is out waits for the same answer.
    #
    # The footer alone (RFC 6120's </stream:stream>, RFC 7395's <close/>)
    # counts only once the server has acknowledged the <remove/> (the
    # XEP-0198 <a/>, or the ping that stands in for it on a stream without
    # stream management: UnregisterId, UnregisterAcked): a server or proxy
    # closing politely for its own reasons in the round trip is otherwise
    # read as the removal, and the host wipes the local data of an account
    # the server still has. A footer the
    # ack has not preceded is no answer: the request waits, and the next
    # dial's SASL not-authorized (the account gone) answers it.
    variable Unregistering {}
    variable UnregisterId ""
    variable UnregisterAcked 0
    variable Removed 0

    method unregister {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $self account unregister $opts(-command) $opts(-onerror)]
        set first [expr {![llength $Unregistering]}]
        lappend Unregistering [list $opts(-command) $opts(-onerror)]
        if {!$first} return
        set UnregisterAcked 0
        set UnregisterId [$iq request -type set \
            -payload [j query -ns jabber:iq:register { j remove }] \
            -command [mymethod OnUnregistered]]
    }

    # The server acknowledged stanzas (sm <Ack>): the <remove/> among them
    # makes the footer that may follow the removal's answer (ServerEnded).
    # Only a stanza over the stream's limit is final: one the server ended
    # the stream over (system-shutdown, connection-timeout, reset ...) may
    # have been applied, and is left to its timeout, which a caller retries.
    method OnSmRefused {args} {
        if {![string is true -strict [dict getdef $args -too_large 0]]} return
        foreach st [dict getdef $args -stanzas {}] {
            if {[dict get $st tag] ne "iq"} continue
            $iq refused $st [dict getdef $args -error ""]
        }
    }

    method OnSmAck {args} {
        if {$UnregisterId eq "" || $UnregisterAcked} return
        foreach st [dict getdef $args -stanzas {}] {
            if {[dict get $st tag] eq "iq" && [dict getdef $st attrs id ""] eq $UnregisterId} {
                set UnregisterAcked 1
                return
            }
        }
    }

    method OnUnregistered {stanza} {
        # Answered already: the stream ended first, or a disable answered
        # the request after it.
        if {![llength $Unregistering]} return
        if {[xsearch $stanza -get @type] ne "result"} {
            set errText [xsearch $stanza error text -get body]
            if {$errText eq ""} {
                set errChild [xsearch $stanza error 0 -get node]
                set errText [if {$errChild ne ""} {dict get $errChild tag} else {string cat "Account removal failed"}]
            }
            set callers $Unregistering
            set Unregistering {}
            set UnregisterId ""
            foreach c $callers {
                set onerror [lindex $c 1]
                if {$onerror ne ""} { {*}$onerror $errText }
            }
            return
        }
        $self Unregistered
    }

    # The server has forgotten the account: no dial from here on, the
    # account disabled (no push targets to take down on a server that
    # dropped them with it), then every caller told.
    method Unregistered {} {
        set callers $Unregistering
        set Unregistering {}
        set UnregisterId ""
        set Removed 1
        set acc [$self AccountKey]
        jlog inform "the server removed the account (XEP-0077); disabling it" -obj $self
        if {[catch {$options(-owner) account disable -acc $acc} err]} {
            jlog warn "the removed account was not disabled: $err" -obj $self
            catch {$self shutdown "account removed"}
        }
        foreach c $callers {
            set command [lindex $c 0]
            if {$command ne ""} { {*}$command "" }
        }
    }

    # Whether a connection's end, by its reason (stream.tcl's words), is
    # how a server ends the stream of an account it has just removed: the
    # footer alone once the server has acknowledged the <remove/>
    # (UnregisterAcked; a footer before that is a proxy's or a restart's,
    # the server had nothing of ours yet), <conflict/> (ejabberd, "User
    # removed") or <not-authorized/> (Prosody, "Account deleted"), and the
    # SASL not-authorized of the dial after a footer, when the account is
    # gone. While a removal is out that is its answer. Any other stream
    # error (a restart's system-shutdown, a timeout, a reset,
    # see-other-host) says nothing of the account, and taking it for one
    # would disable and wipe an account the server still has: the request
    # waits, as it does over a link that dropped.
    method ServerEnded {msg} {
        if {$msg eq "stream closed by the server"} { return $UnregisterAcked }
        if {$msg eq "authentication failed: not-authorized"} { return 1 }
        if {![regexp {^stream error: ([^:[:space:]]+)} $msg -> condition]} { return 0 }
        expr {$condition in {conflict not-authorized}}
    }

    method UnregisterEnded {msg} {
        if {[llength $Unregistering] && [$self ServerEnded $msg]} {
            $self Unregistered
        }
    }

    # RFC 6121 §8.1.1.2: an inbound stanza with no 'to' is addressed
    # to our bare JID. Fill it in at ingress so downstream consumers
    # can read @to without special-casing the empty case.
    method ensureTo {stanza} {
        if {![dict exists $stanza attrs to]
            || [dict get $stanza attrs to] eq ""} {
            dict set stanza attrs to [jid bare $options(-jid)]
        }
        return $stanza
    }

    # RFC 6120 §8.1.1.1, the mirror of ensureTo: an inbound stanza with
    # no 'from' comes from our own account.
    method ensureFrom {stanza} {
        if {![dict exists $stanza attrs from]
            || [dict get $stanza attrs from] eq ""} {
            dict set stanza attrs from [jid bare $options(-jid)]
        }
        return $stanza
    }

    # Fill in the addresses a stanza may omit, then refuse one we cannot
    # read as a JID: consumers compare from/to as JIDs, and the jid
    # package throws rather than returning a sentinel. Returns "" for a
    # refusal. fillFrom is 0 for iq, whose response routing reads an
    # absent from as "our own server answering".
    method ingressAddresses {stanza {fillFrom 1}} {
        if {![dict exists $stanza tag]} { return "" }
        # ensureTo and ensureFrom, inline: every stanza in, and three times
        # every archived result (CatchupPage, ParseResultNode), passes here,
        # and a stanza that has both addresses (nearly every one) is
        # neither copied nor re-read.
        set to [if {[dict exists $stanza attrs to]} {dict get $stanza attrs to}]
        set from [if {[dict exists $stanza attrs from]} {dict get $stanza attrs from}]
        if {$to eq ""} {
            set to [jid bare $options(-jid)]
            dict set stanza attrs to $to
        }
        if {$fillFrom && $from eq ""} {
            set from [jid bare $options(-jid)]
            dict set stanza attrs from $from
        }
        if {$from ne "" && ![jid valid $from]} { return "" }
        if {$to ne "" && ![jid valid $to]} { return "" }
        # A ?query is Tacky's own addressing (room@muc?join), never a wire
        # address: no server routes one, and nothing of ours sends one. A
        # stanza carrying one is as unroutable as one that does not parse
        # (`myserver.org?x@evil.com` must never pass as our server).
        if {($from ne "" && [jid query $from] ne "") || [jid query $to] ne ""} { return "" }
        return $stanza
    }

    # XEP-0280 carbon unwrap. Returns the forwarded inner <message> if
    # $stanza is a <sent> or <received> carbon from our own bare JID;
    # empty string otherwise (not a carbon, or a forged one from a
    # foreign JID we must ignore per §11).
    method UnwrapCarbon {stanza {kindVar ""}} {
        if {$kindVar ne ""} { upvar 1 $kindVar kindOut }
        set ns urn:xmpp:carbons:2
        foreach kind {sent received} {
            set wrap [xsearch $stanza $kind -ns $ns -get node]
            if {$wrap eq ""} continue
            set from [xsearch $stanza -get @from]
            if {![jid fromMe $from $options(-jid)]} return
            set fwd [xsearch $wrap forwarded \
                -ns urn:xmpp:forward:0 -get node]
            if {$fwd eq ""} return
            set inner [xsearch $fwd message -get node]
            if {$inner eq ""} return
            # The wrapper's own <delay/> is the server's word on when it
            # queued the carbon: the replay of a resumed stream stamps the
            # wrapper (XEP-0198 §6, ejabberd's "Resent"), never the copy
            # inside. It goes with the copy, ahead of any delay the copy
            # carries, and the message module's stamps judge it as it
            # does the delay on a plain stanza, by who wrote it and when it
            # came. Without this a carbon replayed at a wake would be stamped at
            # the wake, minutes after the send it copies, and sorted under what
            # the peer wrote in between.
            set delays [xsearch $stanza delay -ns urn:xmpp:delay]
            if {[llength $delays]} {
                dict set inner children [concat $delays [dict get $inner children]]
            }
            # An inner message we cannot address is as unusable as a
            # forged envelope: same empty return.
            set kindOut $kind
            return [$self ingressAddresses $inner]
        }
        return
    }

    # 1 while a stanza of the stream is handled (disconnect).
    variable InStanza 0
    method OnStanza {stanza} {
        $self DurableSoon
        set InStanza 1
        if {[dict get $stanza tag] ne "presence"} { dict set BurstFrom [CameFrom $stanza] 1 }
        set AfterIt {}
        catch {$store mark}
        try {
            $self HandleStanza $stanza
        } on error {err opts} {
            # (The error goes on, to be seen, as any other's.)
            if {![info exists ::tacky::durable_by_host] || !$::tacky::durable_by_host} {
                if {[::tacky_messagestore::StorageError $err $opts]} { $self StoreFailed $stanza $err $opts }
            }
            return -options $opts $err
        } finally {
            set InStanza 0
            catch {$store unmark}
            set cmds $AfterIt
            set AfterIt {}
            foreach cmd $cmds {
                if {[catch {uplevel #0 $cmd} e]} { jlog error "after a stanza: $e" -obj $self }
            }
        }
    }

    # CMD once the stanza being handled is, at once outside of one: a message of
    # ours that answers it, whose write settles the burst (write). Said in the
    # middle, it would commit half of the stanza, the step of its key without
    # its row, and a store that failed after that could take nothing back.
    # Not run for a stanza that comes again (StoreFailed).
    variable AfterIt {}
    method afterStanza {cmd} {
        if {$InStanza} { lappend AfterIt $cmd } else { uplevel #0 $cmd }
        return
    }

    # CMD as one stanza is handled, though it came before (a message held in
    # the store and read now): what it writes is one commit, the burst's that
    # is open or its own, and the answers it leaves (afterStanza) go after it.
    # When the store fails it, all it wrote is taken back, the modules read
    # the store again (<RolledBack>), and the error is the caller's.
    method asOne {cmd} {
        set own [expr {![$store holding]}]
        if {[catch {
            if {$own} { $store hold }
            $store mark
        } err opts]} {
            # Nothing is begun, and an outer stanza's mark is not ours to go
            # back to.
            if {$own} { catch {$store settle} }
            $self ReadAgain
            return -options $opts $err
        }
        set was $InStanza
        set before $AfterIt
        set InStanza 1
        set AfterIt {}
        set failed 0
        try {
            uplevel #0 $cmd
        } on error {err opts} {
            set failed [::tacky_messagestore::StorageError $err $opts]
            if {$failed} { $store back }
            return -options $opts $err
        } finally {
            $store unmark
            set InStanza $was
            set after $AfterIt
            set AfterIt $before
            if {$own && [catch {$store settle} said] && !$failed} {
                set failed 1
                set commit $said
            }
            if {$failed} {
                $self ReadAgain
            } elseif {$was} {
                lappend AfterIt {*}$after
            } else {
                foreach c $after {
                    if {[catch {uplevel #0 $c} e]} { jlog error "after a stanza: $e" -obj $self }
                }
            }
        }
        if {[info exists commit]} { return -code error -errorcode {TACKY store COMMIT} $commit }
        return
    }

    # What the server sent before and the client kept, filed now ($cmd) as the
    # stanza it came in would be. Where the store fails it for the moment, the
    # stream is held and begun again as for a stanza (HoldAcks), and what was
    # under way with it: nobody else would hear of it.
    method asKept {cmd} {
        if {![catch { $self asOne $cmd } err opts]} return
        if {[::tacky_messagestore::StorageError $err $opts] && [::tacky_messagestore::StoragePasses $err $opts]} {
            jlog error "the store failed a page kept, nothing more acked on this stream: $err" -obj $self
            $self HoldAcks
            return
        }
        return -options $opts $err
    }

    # The store failed while STANZA was handled (OnStanza), $err its words. An
    # ack would have the server drop a stanza that is stored nowhere, so for a
    # failure that passes (a locked file, a full disk) it goes as with a commit
    # that failed: nothing more is acked on this stream (AckHeld), and the
    # server delivers it again on the next. Its own writes are taken back
    # first, the ratchet step of its key among them, or the second delivery
    # would not open; the burst's others stay, and what came before is acked.
    # A walk of a stream that is not resumed starts below it
    # (NoteLost).
    # The same stanza failing again, or a failure that does not pass (a
    # corrupt file, a constraint), holds nothing: it would hold every later
    # ack for ever. What it wrote is taken back as well: with its key's step
    # kept, the stanza in the row it leaves could never be opened. It leaves a
    # fault row where a person would have seen something (message UnsavedRow),
    # and is let go.
    # All of it stands on connection.tcl counting a stanza as handled once its
    # handler has returned: the Durable here acks up to the one before.
    # (An iq's answer delivered again finds its callback gone.)
    method StoreFailed {stanza err opts} {
        set key [UnsavedKey $stanza]
        set passes [::tacky_messagestore::StoragePasses $err $opts]
        set back [expr {![catch {$store back} b] && $b}]
        # (An answer to a key exchange that was taken back is none.)
        set AfterIt {}
        if {!$passes || [dict exists $Unsaved $key]} {
            if {$back} { $self ReadAgain }
            if {![catch {$message UnsavedRow [$self AsHandled $stanza]} why whyOpts]} {
                jlog error "the store failed a stanza[if {$passes} {string cat " twice"}], let go: $err" -obj $self
                return
            }
            if {![::tacky_messagestore::StoragePasses $why $whyOpts]} {
                jlog error "the store failed a stanza, let go without a row: $err; $why" -obj $self
                return
            }
        }
        jlog error "the store failed a stanza, nothing more acked on this stream: $err" -obj $self
        dict set Unsaved $key 1
        if {[dict size $Unsaved] > 200} { set Unsaved [dict create {*}[lrange $Unsaved end-399 end]] }
        $self NoteLost [list [CameFrom $stanza]]
        if {!$AckHeld} { $self Durable }
        # (A commit that failed said it already.)
        if {!$AckHeld || $back} { $self RolledBack }
    }
    # The stanzas that failed so once (UnsavedKey -> 1), the newest 200.
    variable Unsaved {}

    # What is the same of STANZA when it is delivered again: all but the stamp
    # the server adds.
    proc UnsavedKey {stanza} {
        dict set stanza children [lmap c [dict getdef $stanza children {}] {
            if {[dict getdef $c ns ""] eq "urn:xmpp:delay"} continue
            set c
        }]
        list [dict getdef $stanza attrs id ""] [string length $stanza] [zlib crc32 [encoding convertto utf-8 $stanza]]
    }

    # STANZA as the message chain has it: a carbon's inner message, "" for
    # what is no message.
    method AsHandled {stanza} {
        if {[dict get $stanza tag] ne "message"} { return "" }
        set stanza [$self ingressAddresses $stanza 1]
        if {$stanza eq ""} { return "" }
        set inner [$self UnwrapCarbon $stanza]
        if {$inner ne ""} { return $inner }
        return $stanza
    }

    # OnStanza's handling of one stanza, without its part in the ack
    # contract: what CallInboxReplay feeds a sealed row through, which the
    # session never counted.
    method HandleStanza {stanza} {
        set tag [dict get $stanza tag]
        if {$tag in {message iq presence}} {
            set addressed [$self ingressAddresses $stanza \
                [expr {$tag ne "iq"}]]
            if {$addressed eq ""} {
                jlog warn "drop: unroutable address" -stanza $stanza
                return
            }
            set stanza $addressed
        }
        # What fails on an error presence or message (a join refused) says
        # its condition as what fails on an iq's answer does (fail.tcl
        # refusal).
        if {$tag in {message presence} && [dict getdef $stanza attrs type ""] eq "error"} {
            ::tacky::xmpp::refusal::during $stanza $self HandleAddressed $stanza
        } else {
            $self HandleAddressed $stanza
        }
    }

    method HandleAddressed {stanza} {
        switch -- [dict get $stanza tag] {
            iq       { $iq feed $stanza }
            message  {
                # One over the size this device reads is a notice of itself
                # from here on (msglimit.tcl).
                set stanza [$self WithinSize $stanza]
                # Replace carbon wrappers with their inner forwarded
                # message so the rest of the chain sees one shape.
                set kind ""
                set ChainOriginal $stanza
                set unwrapped [$self UnwrapCarbon $stanza kind]
                if {$unwrapped ne ""} { set stanza $unwrapped }
                set CarbonKind $kind
                try {
                    # The entity's <Message>: every message as it came in
                    # (a carbon unwrapped, IsCarbon saying which), before
                    # the client's own chain.
                    $self PublishStanza <Message> $stanza
                    $self MessageChain $stanza
                } finally {
                    set CarbonKind ""
                    set ChainOriginal ""
                }
            }
            presence {
                $self LedgerNote $stanza
                $self PublishStanza <Presence> $stanza
                # The call tier tracks nobody's presence: a call goes to the
                # bare JID and needs no peer's resource or caps, what the
                # tracking is for (the roster's dots, the chat's devices) is
                # behind the gate the host keeps shut, and caps would ask
                # every contact's ver into a cache that dies with the client.
                # A subscription request is no loss either: the server hands
                # a pending one over again at every initial presence until
                # it is answered (RFC 6121 §3.1.3).
                if {$options(-tier) eq "call"} return
                $caps OnPresence $stanza
                set type_ [xsearch $stanza -get @type]
                if {$type_ in {subscribe subscribed unsubscribe unsubscribed}} {
                    $roster OnSubscription $stanza
                } else {
                    $muc OnPresence $stanza
                    $presence OnPresence $stanza
                }
            }
        }
    }

    # A received <message/> as the setting message_max_kib lets it be read.
    # The setting is read again only once some setting was written.
    variable MaxKib {-1 256}
    method WithinSize {stanza} {
        lassign $MaxKib epoch kib
        if {$epoch != $::tacky_setting::Epoch} {
            set kib [tacky_setting_get $self message_max_kib 256]
            if {![string is integer -strict $kib]} { set kib 256 }
            set MaxKib [list $::tacky_setting::Epoch $kib]
        }
        set taken [::tacky::xmpp::msglimit::take $stanza $kib]
        if {$taken ne $stanza} { jlog inform "a message over the size read here ($kib KiB): kept as a notice" }
        return $taken
    }

    # Whether the message being handled is a XEP-0280 carbon ("" when not,
    # else sent or received).
    method IsCarbon {} { return $CarbonKind }

    method MessageChain {stanza} {
        # Handler chain — first claimer wins:
        #   mam:     MAM result stanzas → message.tcl backfill path
        #   captcha: XEP-0158 challenges → captcha <Challenge>
        #   muc:     groupchat → store under room@muc?join
        #            MUC PM    → store under room@muc/nick
        #            invites, declines, voice requests, config changes
        #   mucsub:  ejabberd MUC/Sub events from a subscribed room
        #   pubsub:  XEP-0060 event stanzas → per-node handler
        #   calls:   XEP-0353 JMI propose/proceed/reject/retract
        #   otr:     an OTR body (secret chats, otr.tcl) → its session
        #   mtproto: an MTProto secret chat's nudge (mtproto.tcl) → <Nudge>
        #   matrixrtc: a Matrix gateway's call <state/> (matrixrtc.tcl),
        #            before muc
        #   muxvoice: a MUX voice channel's <moved/> (muxvoice.tcl)
        #   matrix:  a Matrix gateway's <event/> (matrix.tcl) → opened and
        #            handed to message; its <sent/>
        #   the carriers (message.tcl "Carriers"): a chat's own format →
        #            opened and handed to message
        #   ox:      XEP-0374 <openpgp> → opened and handed to message
        #   omemo:   XEP-0384 <encrypted> → decrypts and re-injects
        #            a synthesised plaintext <message> back into
        #            the chain (claims the encrypted original).
        #   message: DM        → store under user@domain
        #
        # The call tier has calls alone, and mam for its own archive walk's
        # results (CallInboxWalk): JMI is all it reads. A message
        # for anything else -- a chat message, a carbon of one, the offline
        # flush, a receipt, a marker, a pubsub event, a room's invite to its
        # call (XEP-0482) -- is sealed into the account's call inbox in
        # accounts.db as it came off the stream (CallInboxKeep,
        # lockedinbox.tcl) and committed before it is acked; the account's
        # next full client opens and files it (CallInboxReplay). Nothing is
        # read here: the key that opens a row is in the shut <jid>.aps.
        #
        # Where it cannot be sealed -- no inbox key yet (no full client of
        # the account has run since the inbox came), the inbox past its
        # caps, no accounts.db handed in -- it is acked and dropped, for the
        # archive to bring back after the promotion:
        # what the server's archive does not keep is then lost for good (on
        # a server without MAM everything, on one that archives only bodies
        # the receipts and markers for what we sent). XEP-0198's <a h=/>
        # counts every stanza in order, so one cannot be left unacked
        # without holding back every one after it, the call's own
        # signalling too. Counted, and said when the client goes.
        if {$options(-tier) eq "call"} {
            # The walk's own results (CallInboxWalk), gathered for its page.
            if {[$mam onResultMessage $stanza]} return
            if {[$calls OnMessage $stanza]} return
            set why [$self CallInboxKeep $stanza]
            if {$why eq ""} return
            incr CallTierDropped
            if {[xsearch $stanza body -get node] eq ""} {
                incr CallTierDroppedBare
            }
            jlog debug "call tier: message dropped ($why), the archive keeps it" \
                -obj $self
            return
        }
        if {[$mam onResultMessage $stanza]} return

        # Before muc: a room's XEP-0158 challenge on a join is no groupchat.
        if {[$captcha OnMessage $stanza]} return
        # A Matrix gateway's call state (matrixrtc.tcl): a room's comes as
        # a groupchat message with no body, which muc would take.
        if {$matrixrtc ne "" && [$matrixrtc OnMessage $stanza]} return
        # A MUX voice channel's <moved/> (muxvoice.tcl), a headline from
        # the channel of our call.
        if {$muxvoice ne "" && [$muxvoice OnMessage $stanza]} return
        if {[$muc OnMessage $stanza]} return
        # A room's MUC/Sub event is a pubsub#event too, on a node pubsub has no
        # handler for (mucsub.tcl).
        if {[$mucsub OnMessage $stanza]} return
        if {[$pubsub OnMessage $stanza]} return
        # A Matrix gateway's room event or <sent/> (matrix.tcl): opened and
        # handed to message, before OMEMO, whose EME notice it would be, and
        # before calls, since a Matrix call's signalling is an event the
        # matrix module opens and hands to the call module itself
        # (matrixcall.tcl), never JMI on the stream.
        if {$matrix ne "" && [$matrix OnMessage $stanza]} return
        # What a module carries its own way (message.tcl "Carriers"),
        # likewise and before OMEMO, whose EME notice it would be.
        foreach mod [$message carriers] {
            if {[$self $mod OnMessage $stanza]} return
        }
        # A XEP-0374 message (openpgp.tcl), opened likewise and before OMEMO,
        # whose EME notice it would be.
        if {$ox ne "" && [$ox OnMessage $stanza]} return
        if {[$calls OnMessage $stanza]} return
        # Before omemo, whose foreign-encryption notice an OTR body is when
        # secret chats are off (otr.tcl claims nothing then).
        if {[$otr OnMessage $stanza]} return
        # An MTProto secret chat's offline nudge (mtproto.tcl): an event,
        # never a text row.
        if {$mtproto ne "" && [$mtproto OnMessage $stanza]} return
        if {[$omemo OnMessage $stanza]} return

        $message OnMessage $stanza
    }

    # The message the chain is on, in the call tier, sealed into the
    # account's inbox (lockedinbox.tcl): "" when it was, or when the write
    # failed -- then nothing more is acked on this stream (AckHeld) and the
    # server hands it over again -- else why it could not be (nokey, full,
    # strangers, nostore, noaccount), for MessageChain to drop it. A message
    # a person would be told of is told as notify <Sealed>: who, never what;
    # one a full inbox does not take too, the archive brings it.
    method CallInboxKeep {stanza} {
        set cs $options(-call-store)
        if {$cs eq ""} { return nostore }
        $self CallKept
        set who [::tacky::callinbox::outsider $stanza $options(-jid) $CarbonKind $CallHints]
        set refused [::tacky::callinbox::refuses $cs [$self AccountKey] $who]
        if {$refused ni {"" full strangers}} {
            # Not kept, but read for whom it shows we know, whose call then
            # rings.
            $self CallHintsLearn $stanza
            return $refused
        }
        set original [expr {$ChainOriginal ne "" ? $ChainOriginal : $stanza}]
        set at [tacky::clock microseconds]
        set before [list $CallHints $CallTold]
        if {$CarbonKind eq "sent"} {
            set CallHints [::tacky::callinbox::admit $CallHints \
                [::tacky::callinbox::wrote_to $stanza $options(-jid)]]
        }
        set CallHints [::tacky::callinbox::admit_rooms $CallHints \
            [::tacky::callinbox::bookmarked $stanza $options(-jid) $CarbonKind]]
        set notice [$self CallNotice $stanza $CarbonKind $at]
        if {$notice ne ""} {
            if {$CallPointsWait} {
                dict lappend CallToldLive [dict get $notice -chat] [dict get $notice -server_id] $at
            }
            $self emit notify <Sealed> {*}$notice
        }
        set read [::tacky::callinbox::read_by_us $stanza $options(-jid) $CarbonKind]
        $self CallChatsRead $read
        dict for {key point} [::tacky::callinbox::event_read_points $stanza $options(-jid) $CarbonKind] {
            if {[dict get $point sid] ne ""} { $self CallReadPointKnown $key [dict get $point sid] }
        }
        if {$refused ne ""} {
            $self CallHintsWrite $before
            foreach chat $read { $self emit notify <SealedRead> -chat $chat -timestamp $at }
            return $refused
        }
        if {[catch {::tacky::callinbox::seal $cs [$self AccountKey] $original $at \
                [$self CallKeptOps $before] [if {$who ne ""} {list $who {1 ""}}]} why]} {
            set CallHints [lindex $before 0]
            jlog error "call tier: a message was not kept, nothing more acked on this stream: $why" \
                -obj $self
            $self HoldAcks
            return ""
        }
        if {$why ne ""} {
            set CallHints [lindex $before 0]
            return $why
        }
        incr CallTierSealed
        # The person read or wrote a chat on another device of theirs (our
        # own send's carbon, a <displayed/> marker's, a XEP-0490 read
        # position): a host withdraws what it told of that chat.
        foreach chat $read {
            $self emit notify <SealedRead> -chat $chat -timestamp $at
        }
        if {$CallHints ne [lindex $before 0]} { $calls Rejudge }
        return ""
    }

    # What STANZA, a message the inbox does not take, says of whom the
    # account knows (one another device of ours wrote to, a room it
    # bookmarked), into the hints, written now.
    method CallHintsLearn {stanza} {
        $self CallKept
        set before [list $CallHints $CallTold]
        if {$CarbonKind eq "sent"} {
            set CallHints [::tacky::callinbox::admit $CallHints \
                [::tacky::callinbox::wrote_to $stanza $options(-jid)]]
        }
        set CallHints [::tacky::callinbox::admit_rooms $CallHints \
            [::tacky::callinbox::bookmarked $stanza $options(-jid) $CarbonKind]]
        $self CallHintsWrite $before
    }

    # What changed of the hints since BEFORE (CallKeptOps) written by itself,
    # with the ops EXTRA. Not written, it still holds for this client.
    method CallHintsWrite {before {extra {}}} {
        set ops [concat [$self CallKeptOps $before] $extra]
        if {![llength $ops]} return
        if {[catch {$options(-call-store) commit $ops} err]} {
            jlog warn "call tier: whom the account knows was not kept: $err" -obj $self
        }
        $calls Rejudge
    }

    # CallHints and CallTold read from accounts.db, once.
    method CallKept {} {
        if {$CallHints ne "-"} return
        set CallHints {}
        set CallTold [dict create floor "" keys {}]
        if {$options(-call-store) eq ""} return
        catch {set CallHints [::tacky::callinbox::hints $options(-call-store) [$self AccountKey]]}
        catch {set CallTold [::tacky::callinbox::told $options(-call-store) [$self AccountKey]]}
    }

    # The chats READ were read elsewhere: the next message of each that this
    # device cannot read alerts again (CallNotice), and what was given of it
    # is not given again: all of it, or, with SEEN {key at}, the part up to
    # the message of key KEY (`given_read`) and those from before AT.
    method CallChatsRead {read {seen ""}} {
        set salt [dict getdef $CallHints salt ""]
        foreach chat $read {
            set CallTold [::tacky::callinbox::unreadable_mark $CallTold $salt $chat 0]
            set CallTold [::tacky::callinbox::given_read $CallTold \
                [::tacky::callinbox::given_chat $salt [regsub {\?join$} $chat {}]] {*}$seen]
        }
    }

    # The ops that write what changed of the two since BEFORE, a list of
    # them, for the commit that seals the message that changed them: a call
    # tier killed after it (Android's push job) leaves the next one knowing
    # whom we wrote to and what was told. The host is told first, so a kill
    # before the commit leaves the message neither kept nor recorded, to
    # come and be told again: twice, never not at all.
    method CallKeptOps {before} {
        lassign $before hints told
        set cs $options(-call-store)
        set ops {}
        if {$CallHints ne $hints} {
            lappend ops [::tacky::callinbox::hints_op $cs [$self AccountKey] $CallHints]
        }
        if {$CallTold ne $told} {
            lappend ops [::tacky::callinbox::told_op $cs [$self AccountKey] $CallTold]
        }
        lsearch -all -inline -not -exact $ops ""
    }

    # The arguments of notify <Sealed> for STANZA (CARBON its kind), "" where
    # the call tier tells nothing of it: by the full client's hints
    # (callinbox tell), and where it was told already (callinbox told), but
    # for a message told before without its mention. AT is its time in
    # microseconds. WALKID is, for an archive walk's result, its archive id,
    # which such a message does not carry itself; one told live with no
    # archive id is known by its own.
    method CallNotice {stanza carbon at {walkId ""}} {
        set n [::tacky::callinbox::tell $stanza $options(-jid) $carbon $CallHints]
        if {$n eq ""} { return "" }
        set unreadable [dict getdef $n unreadable ""]
        if {$unreadable ne "" && $walkId ne ""} { return "" }
        if {[dict get $n server_id] eq "" && $walkId ne "" && [dict get $n kind] ne "groupchat"} {
            dict set n server_id $walkId
        }
        set salt [dict getdef $CallHints salt ""]
        set chat [dict get $n chat]
        if {[dict get $n kind] eq "pm"} { append chat /[dict get $n nick] }
        set key [::tacky::callinbox::told_key $salt $chat [dict get $n server_id] [dict get $n id]]
        # The host showed it from a push that gave the sender's id alone, before
        # it came here (CallShown): this one message, and no later one by it.
        set said [::tacky::callinbox::told_key $salt [regsub {\?join$} $chat {}] "" [dict get $n id]]
        if {$unreadable eq "" && [dict exists $CallTold said $said]} {
            set CallTold [::tacky::callinbox::said_met $CallTold $said \
                [::tacky::callinbox::told_key $salt [regsub {\?join$} $chat {}] [dict get $n server_id] ""]]
            return ""
        }
        if {$walkId ne ""} {
            set floor [dict get $CallTold floor]
            if {$floor ne "" && $at < $floor} { return "" }
            set own [::tacky::callinbox::told_key $salt $chat "" [dict get $n id]]
            if {$own ne "" && [dict exists $CallTold keys $own]
                    && ![dict exists $CallTold keys $key]} {
                set CallTold [::tacky::callinbox::told_archived $CallTold $own $key]
            }
            set rang [::tacky::callinbox::told_key $salt [regsub {\?join$} $chat {}] "" [dict get $n id]]
            if {[dict exists $CallTold rung $rang]} {
                set CallTold [::tacky::callinbox::rung_add $CallTold \
                    [::tacky::callinbox::told_key $salt [regsub {\?join$} $chat {}] [dict get $n server_id] ""] \
                    [dict get $CallTold rung $rang]]
            }
            if {[dict exists $CallTold given $rang]} {
                lassign [dict get $CallTold given $rang] ck gat gm
                dict unset CallTold given $rang
                set archived [::tacky::callinbox::told_key $salt [regsub {\?join$} $chat {}] [dict get $n server_id] ""]
                set CallTold [::tacky::callinbox::given_add $CallTold $archived $ck $gat $gm]
                if {[dict exists $CallGivenKeys $rang]} {
                    # (given by this process, and named by the same ids still)
                    dict unset CallGivenKeys $rang
                    dict set CallGivenKeys $archived 1
                    set CallGivenIds [dict map {name k} $CallGivenIds { if {$k eq $rang} { set k $archived }; set k }]
                }
            }
        }
        # Live, only an archive id says it is the same message: the sender
        # chose the other, and may use it twice. Not so an encrypted one's:
        # it is random in every client that encrypts, and one with no
        # archive id comes again on a resumed stream that never heard our
        # ack (a server with no archive, a process killed before it).
        if {([dict get $n server_id] ne "" || ([dict get $n encrypted] && $key ne ""))
                && [dict exists $CallTold keys $key]
                && ([dict get $CallTold keys $key] || ![dict get $n mention])} { return "" }
        set CallTold [::tacky::callinbox::told_add $CallTold $key [dict get $n mention]]
        if {$unreadable eq ""} {
            # (an invitation is told as one to us)
            set rk [::tacky::callinbox::told_key $salt [regsub {\?join$} $chat {}] [dict get $n server_id] [dict get $n id]]
            set asMention [expr {[dict get $n mention] || [dict get $n kind] eq "invite"}]
            if {[$self HostConfirms]} {
                set sent $at
                if {$walkId eq ""} { set sent [$self CallSentAt $stanza $at] }
                $self CallGive $salt $n $rk $sent $asMention
            } else {
                set CallTold [::tacky::callinbox::rung_add $CallTold $rk $asMention]
                if {[dict get $n server_id] eq ""} { set CallTold [::tacky::callinbox::sent_add $CallTold $rk] }
            }
        }
        # One alert a chat until it is read; the rest are for the count.
        if {$unreadable ne ""} {
            set quiet [::tacky::callinbox::unreadable_told $CallTold $salt $chat]
            set CallTold [::tacky::callinbox::unreadable_mark $CallTold $salt $chat 1]
        }
        list {*}[SealedArgs $n $at] \
            {*}[if {$unreadable ne ""} {list -unreadable $unreadable -quiet $quiet}]
    }

    # notify <Sealed>'s arguments for the notice N (callinbox tell) of AT.
    proc SealedArgs {n at} {
        list -chat [dict get $n chat] -nick [dict get $n nick] \
            -name [dict get $n name] -kind [dict get $n kind] -encrypted [dict get $n encrypted] -timestamp $at \
            -silent [dict get $n silent] -id [dict get $n id] -server_id [dict get $n server_id] \
            -mention [dict get $n mention] \
            {*}[dict getdef $n file {}]
    }

    # Whether the host says what it showed (tacky_type `notify confirms`).
    method HostConfirms {} {
        expr {![catch {$options(-owner) confirms} on] && $on}
    }

    # The time of a live STANZA that came AT: the server's own stamp where it
    # held the message (its offline store, a queue resumed late), as its
    # archive has it.
    method CallSentAt {stanza at} {
        set domain [string tolower [jid domain $options(-jid)]]
        set out $at
        foreach delay [xsearch $stanza delay -ns urn:xmpp:delay] {
            if {[string tolower [xsearch $delay -get @from]] ne $domain} continue
            set sent [ParseTimestamp [xsearch $delay -get @stamp]]
            if {$sent eq ""} continue
            catch {set sent [$calls FromServerClock $sent]}
            set out [expr {min($out, $sent)}]
        }
        return $out
    }

    # The keys the message of the archive id SID and the id ID in CHATKEY (a
    # bare JID, a room's private chat by the occupant) may be `given` under.
    method CallGivenNames {chatkey sid id} {
        set salt [dict getdef $CallHints salt ""]
        lsearch -all -inline -not -exact [list \
            [::tacky::callinbox::told_key $salt $chatkey $sid ""] \
            [::tacky::callinbox::told_key $salt $chatkey "" $id]] ""
    }

    # The notice N, of key RK, is with a host that has yet to say what it
    # made of it: kept so, under each name the host may give it.
    method CallGive {salt n rk at mention} {
        set bare [regsub {\?join$} [dict get $n chat] {}]
        set CallTold [::tacky::callinbox::given_add $CallTold $rk \
            [::tacky::callinbox::given_chat $salt $bare] $at $mention]
        dict set CallGivenKeys $rk 1
        foreach chat [list $bare {*}[if {[dict get $n kind] eq "pm"} {list $bare/[dict get $n nick]}]] {
            foreach id [list [dict get $n server_id] [dict get $n id]] {
                if {$id ne ""} { dict set CallGivenIds [list $chat $id] $rk }
            }
        }
        set max $::tacky::callinbox::TOLD_MAX
        if {[dict size $CallGivenKeys] > 2 * $max} {
            set CallGivenKeys [lrange $CallGivenKeys end-[expr {2 * $max - 1}] end]
            set CallGivenIds [dict filter $CallGivenIds script {name k} { dict exists $CallGivenKeys $k }]
        }
    }

    # `notify told` while the main tier is shut: the host says how it SHOWED
    # the messages IDS of CHAT, given it by <Sealed> or known to it from a
    # push. How many were not known as told.
    method CallShown {chat ids shown} {
        $self CallKept
        set before [list $CallHints $CallTold]
        set salt [dict getdef $CallHints salt ""]
        if {![catch {jid norm [regsub {\?join$} $chat {}]} norm]} { set chat $norm }
        set new 0
        foreach id $ids {
            if {$id eq "" || [string length $id] > 1024} continue
            set keys [list [::tacky::callinbox::told_key $salt $chat $id ""] \
                [::tacky::callinbox::told_key $salt $chat "" $id]]
            set key ""
            foreach k [list [dict getdef $CallGivenIds [list $chat $id] ""] {*}$keys] {
                if {[dict exists $CallTold given $k]} { set key $k; break }
            }
            # (its words shown after all, where only the name was)
            if {$key eq "" && $shown eq "words"} {
                foreach k $keys {
                    if {![dict exists $CallTold named $k]} continue
                    set CallTold [::tacky::callinbox::given_shown $CallTold $k [dict get $CallTold named $k] words]
                }
            }
            if {$key ne ""} {
                incr new
                set CallTold [::tacky::callinbox::given_shown $CallTold $key \
                    [lindex [dict get $CallTold given $key] 2] $shown]
                if {$key eq [lindex $keys 1]} { set CallTold [::tacky::callinbox::sent_add $CallTold $key] }
                continue
            }
            set known 0
            foreach k $keys { if {[dict exists $CallTold keys $k]} { set known 1 } }
            if {$known || $shown eq "nothing"} continue
            # Shown from a push, and not come here yet: it is not told then.
            incr new
            foreach k $keys {
                set CallTold [::tacky::callinbox::told_add $CallTold $k 1]
                set CallTold [::tacky::callinbox::given_shown $CallTold $k 1 $shown]
            }
            set CallTold [::tacky::callinbox::said_add $CallTold [lindex $keys 1]]
            set CallTold [::tacky::callinbox::sent_add $CallTold [lindex $keys 1]]
        }
        $self CallHintsWrite $before
        return $new
    }

    # What an earlier process gave its host, which never said it showed it,
    # is given again after the walk and before DONE, the walk's
    # <CatchupDone>, is told: read from the archive once more, nothing
    # sealed. Answers whether it is under way (CallAgainOver tells DONE then).
    method CallAgain {done} {
        if {$CallAgainDone || ![$self HostConfirms]} { return 0 }
        $self CallKept
        lassign [$self CallAgainSpan] from to
        if {$from eq ""} { return 0 }
        set CallAgainFound {}
        set CallAgainHeld $done
        catch {set from [$calls ToServerClock $from]; set to [$calls ToServerClock $to]}
        set CallAgainEnd [FormatTimestampISO [expr {$to + $CALL_WALK_MARGIN_US}]]
        $self CallAgainPage [incr CallAgainRun] \
            [list -start [FormatTimestampISO [expr {max(0, $from - $CALL_WALK_MARGIN_US)}]]] 1
        return 1
    }

    # The times of the oldest and the newest `given` of an earlier process,
    # "" for none.
    method CallAgainSpan {} {
        set ats {}
        dict for {key v} [::tacky::callinbox::given_live $CallTold] {
            if {![dict exists $CallGivenKeys $key]} { lappend ats [lindex $v 1] }
        }
        set ats [lsort -integer $ats]
        list [lindex $ats 0] [lindex $ats end]
    }

    method CallAgainPage {run where page} {
        $mam query -max $CALL_WALK_PAGE {*}$where -end $CallAgainEnd \
            -command [mymethod OnCallAgain $run $page]
    }

    method OnCallAgain {run page result} {
        if {$run != $CallAgainRun} return
        # Cut short: the next session's walk tries again.
        if {[dict exists $result error]} { $self CallAgainOver; return }
        set own [jid norm [jid bare $options(-jid)]]
        set past ""
        foreach r [dict get $result messages] {
            set fwd [lindex [xsearch $r forwarded -ns urn:xmpp:forward:0] 0]
            set msg [lindex [xsearch $fwd message] 0]
            if {$msg eq ""} continue
            set at [ParseTimestamp [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp]]
            if {$at ne ""} { set past $at }
            set sid [xsearch $r -get @id]
            $self CallAgainRead $own $msg $sid
            if {[catch {::tacky::callinbox::tell $msg $options(-jid) "" $CallHints} n] || $n eq ""} continue
            if {[dict get $n server_id] eq "" && [dict get $n kind] ne "groupchat"} {
                dict set n server_id $sid
            }
            set chat [regsub {\?join$} [dict get $n chat] {}]
            if {[dict get $n kind] eq "pm"} { append chat /[dict get $n nick] }
            foreach key [$self CallGivenNames $chat [dict get $n server_id] [dict get $n id]] {
                if {[dict exists $CallGivenKeys $key] || ![dict exists $CallTold given $key]} continue
                dict set CallAgainFound $key [list [dict get $CallTold given $key] $n]
                break
            }
        }
        set last [dict getdef $result last ""]
        set whole [expr {[dict get $result complete] || $last eq "" || ![llength [dict get $result messages]]}]
        if {!$whole && $page < $CALL_AGAIN_PAGES} {
            $self CallAgainPage $run [list -after $last] [expr {$page + 1}]
            return
        }
        # What was read past and is not there cannot be given again: the
        # unlock tells of it.
        if {$whole} {
            set CallAgainDone 1
        } elseif {$past ne ""} {
            catch {set past [$calls FromServerClock $past]}
            set past [expr {$past - $CALL_WALK_MARGIN_US}]
        }
        if {$whole || $past ne ""} {
            dict for {key v} [dict getdef $CallTold given {}] {
                if {[dict exists $CallGivenKeys $key] || [dict exists $CallAgainFound $key]} continue
                if {$whole || [lindex $v 1] < $past} {
                    set CallTold [::tacky::callinbox::given_drop $CallTold $key]
                }
            }
        }
        $self CallAgainOver
    }

    # A read point known here that names MSG, of the archive id SID: its chat
    # was read up to it, on another device, and no further.
    method CallAgainRead {own msg sid} {
        set peer [xsearch $msg -get @from]
        if {$peer eq "" || ![jid valid $peer] || [jid norm [jid bare $peer]] eq $own} {
            set peer [xsearch $msg -get @to]
        }
        if {$sid eq "" || $peer eq "" || ![jid valid $peer]} return
        set chat [jid norm [jid bare $peer]]
        foreach key [list $chat [jid norm $peer]] {
            if {[dict getdef $CallReadPoints $key ""] ne $sid} continue
            set ck [::tacky::callinbox::given_chat [dict getdef $CallHints salt ""] $chat]
            dict for {k v} $CallAgainFound {
                if {[lindex $v 0 0] ne $ck} continue
                dict unset CallAgainFound $k
                set CallTold [::tacky::callinbox::given_drop $CallTold $k]
            }
            # (the message itself: the next in the page's order)
            foreach k [$self CallGivenNames $key $sid [xsearch $msg -get @id]] {
                set CallTold [::tacky::callinbox::given_drop $CallTold $k]
            }
            return
        }
    }

    # Those found, each chat's newest before any chat's second, up to
    # CALL_AGAIN_MAX a process, are given in their order; the last says how
    # many more there are, which wait for the unlock.
    method CallAgainOver {} {
        incr CallAgainRun
        # {how many of its chat are newer, its place in the archive's order,
        # key, given, notice}
        set rounds {}
        set nth [dict create]
        set i [dict size $CallAgainFound]
        foreach {v key} [lreverse $CallAgainFound] {
            set ck [lindex $v 0 0]
            lappend rounds [list [dict getdef $nth $ck 0] [incr i -1] $key {*}$v]
            dict incr nth $ck
        }
        set CallAgainFound {}
        set rounds [lsort -integer -index 0 $rounds]
        set left [expr {max(0, $CALL_AGAIN_MAX - $CallAgainCount)}]
        set over [lrange $rounds $left end]
        foreach row $over { set CallTold [::tacky::callinbox::given_drop $CallTold [lindex $row 2]] }
        set rounds [lsort -integer -index 1 [lrange $rounds 0 $left-1]]
        incr CallAgainCount [llength $rounds]
        set salt [dict getdef $CallHints salt ""]
        set i 0
        foreach row $rounds {
            lassign $row - - key given n
            lassign $given _ at mention
            $self CallGive $salt $n $key $at $mention
            $self emit notify <Sealed> {*}[SealedArgs $n $at] -again 1 \
                {*}[if {[incr i] == [llength $rounds] && [llength $over]} {list -more [llength $over]}]
        }
        set ops [$self CallKeptOps [list $CallHints ""]]
        if {[llength $ops] && [catch {$options(-call-store) commit $ops} err]} {
            jlog warn "call tier: what was given again was not kept: $err" -obj $self
        }
        set done $CallAgainHeld
        set CallAgainHeld ""
        if {$done ne ""} { $self CallWalkTold $done }
    }

    # A call nobody here answered (calls.tcl NoteMissed), told as notify
    # <MissedCall>, once over the processes and by the open client no more
    # (notify.tcl OnMissedCall). The names and the mutes are in the shut tier:
    # -nick is "", and both are the host's. The record is written after the
    # host was told, as for a message, and at once.
    method CallMissed {args} {
        set opts [dict merge {-sid "" -from "" -video 0 -reason "" -timestamp ""} $args]
        set chat [jid norm [dict get $opts -from]]
        $self CallKept
        set key [::tacky::callinbox::told_call [dict getdef $CallHints salt ""] $chat [dict get $opts -sid]]
        if {[dict exists $CallTold keys $key] || [dict exists $CallTold rung $key]} return
        $self emit notify <MissedCall> -jid $chat -timestamp [dict get $opts -timestamp] -nick "" \
            -sid [dict get $opts -sid] -reason [dict get $opts -reason] -video [dict get $opts -video]
        set before [list $CallHints $CallTold]
        set CallTold [::tacky::callinbox::rung_add [::tacky::callinbox::told_add $CallTold $key 1] $key 1]
        if {[catch {
            set ops [$self CallKeptOps $before]
            if {[llength $ops]} { $options(-call-store) commit $ops }
        } err]} {
            jlog warn "call tier: a missed call may be told again, that it was told is not kept: $err" -obj $self
        }
    }

    # What an archive page the walk seals tells (CallInboxWalk), in its
    # order, as a list of notify event and arguments: <Sealed> for each
    # message a person would be told of, with its ids (its archive id the
    # server_id) and its archive stamp on our clock, the stamp the unlock's
    # <Notify> names it by; <SealedRead> for a chat read or written on
    # another device, once, where the page shows how far, and nothing of
    # that chat's messages up to there: a message of ours, one our
    # <displayed/> marker names, or the one the chat's XEP-0490 read point
    # names (CallReadPoints). The rest of the chat came after and is told.
    # A read point on a later page withdraws what the earlier one told.
    method CallPageNotices {results} {
        set own [jid norm [jid bare $options(-jid)]]
        # The page as {archive-id message at own chatkey chat}: the key the
        # occupant's JID for a room's private message, as a read point's
        # item names it, else the bare JID.
        set page {}
        set wrote {}
        foreach r $results {
            set fwd [lindex [xsearch $r forwarded -ns urn:xmpp:forward:0] 0]
            set msg [lindex [xsearch $fwd message] 0]
            if {$msg eq ""} continue
            set at [ParseTimestamp [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp]]
            if {$at eq ""} { set at [tacky::clock microseconds] }
            catch {set at [$calls FromServerClock $at]}
            set from [xsearch $msg -get @from]
            set mine [expr {$from ne "" && [jid valid $from] && [jid norm [jid bare $from]] eq $own}]
            set peer [if {$mine} {xsearch $msg -get @to} else {string cat $from}]
            if {$peer eq "" || ![jid valid $peer]} continue
            set chat [jid norm [jid bare $peer]]
            set key $chat
            if {[jid resource $peer] ne ""
                    && [xsearch $msg x -ns http://jabber.org/protocol/muc#user -get node] ne ""} {
                set key [jid norm $peer]
            }
            if {$mine} { lappend wrote {*}[::tacky::callinbox::wrote_to $msg $options(-jid)] }
            lappend page [list [xsearch $r -get @id] $msg $at $mine $key $chat]
        }
        # As the full tier files a page (message.tcl OwnRecipients).
        set CallHints [::tacky::callinbox::admit $CallHints $wrote]
        # chatkey -> the page's index it is read up to, -1 for before it.
        set upto [dict create]
        set i -1
        foreach entry $page {
            incr i
            lassign $entry id msg at mine key chat
            set to ""
            if {$mine && [llength [::tacky::callinbox::read_by_us $msg $options(-jid) sent]]} {
                set to $i
                set named [xsearch $msg displayed -ns urn:xmpp:chat-markers:0 -get @id]
                if {$named ne "" && ![llength [::tacky::callinbox::wrote_to $msg $options(-jid)]]} {
                    set to [PageIndex [lrange $page 0 $i] $key $named]
                }
            }
            if {$id ne "" && [dict getdef $CallReadPoints $key ""] eq $id} { set to $i }
            if {$to ne "" && $to > [dict getdef $upto $key -2]} { dict set upto $key $to }
        }
        set out {}
        if {![llength $page]} { return $out }
        dict for {key to} $upto {
            # By its key what this page has of it, by its time what came before.
            $self CallChatsRead [list [jid norm [jid bare $key]]] [list "" [lindex $page 0 2]]
            foreach entry [lrange $page 0 $to] {
                lassign $entry id msg - mine at_key
                if {$mine || $at_key ne $key} continue
                foreach k [$self CallGivenNames $key $id [xsearch $msg -get @id]] {
                    set CallTold [::tacky::callinbox::given_drop $CallTold $k]
                }
            }
        }
        dict for {key to} $upto {
            if {$to >= 0} continue
            lappend out [list <SealedRead> -chat [jid norm [jid bare $key]] \
                -timestamp [lindex $page 0 2]]
        }
        set i -1
        foreach entry $page {
            incr i
            lassign $entry id msg at mine key chat
            set to [dict getdef $upto $key -1]
            # One read elsewhere is judged too, untold: it is known then,
            # and its own id with it.
            if {!$mine} {
                if {[catch {$self CallNotice $msg "" $at $id} n]} {
                    jlog error "call tier: an archived message was not told: $n" -obj $self
                    set n ""
                }
                if {$n ne "" && $i > $to} {
                    lappend out [list <Sealed> {*}$n]
                } elseif {$n ne ""} {
                    foreach k [$self CallGivenNames $key $id [xsearch $msg -get @id]] {
                        set CallTold [::tacky::callinbox::given_drop $CallTold $k]
                    }
                }
            }
            if {$i == $to} { lappend out [list <SealedRead> -chat $chat -timestamp $at] }
        }
        return $out
    }

    # The index in PAGE (CallPageNotices) of KEY's message NAMED by its
    # archive, origin or own id, -1 for none there.
    proc PageIndex {page key named} {
        for {set i [expr {[llength $page] - 1}]} {$i >= 0} {incr i -1} {
            lassign [lindex $page $i] id msg at mine k
            if {$k ne $key || $mine} continue
            if {$named in [list $id [xsearch $msg -get @id] \
                    [xsearch $msg origin-id -ns urn:xmpp:sid:0 -get @id]]} { return $i }
        }
        return -1
    }

    # A roster push on a stream the full client asked the roster on: whom it
    # admits is a stranger no more (a contact added on another device), kept
    # in the hints; a removal is the full tier's, which a stale hint only
    # has told of a message too many. Answered as roster.tcl answers one.
    method CallRosterPush {stanza} {
        if {![jid fromMe [xsearch $stanza -get @from] $options(-jid)]} {
            $iq respond -for $stanza -type error \
                -payload [::tacky::xmpp::fail::error_node service-unavailable]
            return
        }
        $iq respond -for $stanza
        $self CallRosterRead $stanza
    }

    # The items of a roster push or of the roster itself, into the hints.
    method CallRosterRead {stanza} {
        set known {}
        set gateways {}
        set domains {}
        xsearch $stanza query item -script item {
            set jid [xsearch $item -get @jid]
            if {![jid valid $jid]} continue
            set field [AdmittedBy [jid norm $jid] [xsearch $item -get @subscription] \
                [xsearch $item -get @ask]]
            if {$field ne ""} { lappend $field [jid norm $jid] }
            if {[string first @ $jid] < 0 && [xsearch $item -get @subscription] ne "remove"} {
                lappend domains [jid norm $jid]
            }
        }
        $self CallKept
        set before [list $CallHints $CallTold]
        set CallHints [::tacky::callinbox::admit $CallHints $known $gateways $domains]
        $self CallHintsWrite $before
    }

    # Whether the hints alone would have a call from FROM turned away
    # (callinbox stranger_caller; callers.tcl NeedsRoster).
    method CallStranger {from} {
        $self CallKept
        ::tacky::callinbox::stranger_caller $CallHints $from $options(-jid)
    }

    # Whether FROM is a user of a gateway the hints name as ours
    # (calls/tier.tcl ownGateway).
    method CallOwnGateway {from} {
        $self CallKept
        set domain [jid norm [jid domain $from]]
        expr {[::tacky::callinbox::hint_key [dict getdef $CallHints salt ""] $domain]
            in [dict getdef $CallHints gateways {}]}
    }

    # Whether the hints say that a call from FROM is not the stream's to
    # bring (callinbox sealed_caller; calls.tcl EncryptedPeer).
    method CallSealed {from} {
        $self CallKept
        ::tacky::callinbox::sealed_caller $CallHints $from
    }

    # Whether the hints are up to date with the account's other devices: a
    # contact added while no client of ours was on a stream is in the
    # server's roster alone, and one written to since in the archive. A
    # caller they do not name is turned away all the same (callers.tcl
    # judge), but where this says 0 the call leaves its trace
    # (CallUnsure).
    method CallersSure {} {
        expr {$CallRosterTold && !$CallWalking && !$CallWalkShort
            && [::tacky::callinbox::refuses $options(-call-store) [$self AccountKey]] eq ""}
    }

    # A call turned away while the hints may lack its caller, kept for the
    # unlock to show as missed (lockedinbox.tcl keep_call), and taken back.
    method CallUnsure {bare sid video at} {
        if {[catch {::tacky::callinbox::keep_call $options(-call-store) [$self AccountKey] \
                [dict getdef $CallHints salt ""] $bare $sid $video $at} kept] || !$kept} {
            jlog warn "call tier: a call turned away is not kept for the unlock: $kept" -obj $self
        }
    }
    method CallUnsureDrop {sid} {
        $self CallKept
        if {$options(-call-store) eq ""} return
        if {[catch {::tacky::callinbox::drop_call $options(-call-store) [$self AccountKey] \
                [dict getdef $CallHints salt ""] $sid} err]} {
            jlog warn "call tier: a call answered after all is still kept as missed: $err" -obj $self
        }
    }

    # Asked by the call module when the first call comes from someone the
    # hints do not name (callers.tcl Defer), so a wake for a message, or a
    # contact's call, fetches no roster. The answer is read as pushes are,
    # which the server sends this stream from now on.
    method CallRosterAsk {} {
        $iq request -type get -payload [j query -ns jabber:iq:roster] \
            -command [mymethod OnCallRoster]
    }

    method OnCallRoster {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            jlog inform "call tier: no roster, a caller is judged by what the lock left" -obj $self
            $calls ReleaseDeferred
            return
        }
        $self CallRosterRead $stanza
        set CallRosterTold 1
        if {!$CallWalking} { $calls ReleaseDeferred }
    }

    # The hints' field a roster item puts JID in: `known`, `gateways`, or ""
    # for neither (message.tcl IsStranger, roster.tcl transportUser).
    proc AdmittedBy {jid subscription ask} {
        if {[string first @ $jid] < 0} {
            return [expr {$subscription in {to both} ? "gateways" : ""}]
        }
        expr {$subscription in {to from both} || $ask eq "subscribe" ? "known" : ""}
    }

    # The hints a full client leaves its call tier as they change and as the
    # main tier closes (lockedinbox.tcl hints; CallKeepSoon, tacky_type
    # DemoteClients): the stranger rule's
    # setting and who passes it, this device's OMEMO id, our nick and
    # occupant id in each room, and muc_legacy_mentions; and the messages it
    # filed since the walk's cursor, as told (lockedinbox.tcl told). What could
    # not be read opens the door it guards, never shuts it: a roster never
    # filed (the lock right after a new account's sign-in) or a failing read
    # would make a stranger of every contact. So on purpose, unlike the rule
    # itself (lockedinbox.tcl stranger says why); the doors alone are shut
    # when they cannot be read (StrangerDoor).
    # Written with the cursor NEXT (CallCursorNext) in one commit; raises
    # where that fails.
    method CallInboxHints {{next {}}} {
        set cs $options(-call-store)
        if {$options(-tier) ne "full" || $cs eq "" || $options(-store-throwaway)} return
        set jid [$self AccountKey]
        # The doors as the message module has them: one that cannot be read
        # is what it was, else shut.
        set strangers [$message StrangerDoor messages_from_strangers]
        set ring [$message StrangerDoor calls_from_strangers]
        set known {}
        set gateways {}
        set anyroom 0
        if {[catch {
            if {![$roster filed]} { error "no roster filed yet" }
            foreach item [[$self store] roster_items [$self account_id]] {
                set b [dict get $item jid]
                set field [AdmittedBy $b [dict get $item subscription] [dict getdef $item ask ""]]
                if {$field ne ""} { lappend $field $b }
            }
            foreach c [$message messagestore ownChats] {
                if {[string first ? $c] < 0} { lappend known $c }
            }
            if {[$self has chatmail]} { lappend known {*}[$self chatmail Familiar] }
        } err]} {
            jlog inform "call inbox: whom the stranger rule admits is not known, the call tier tells of everyone: $err" -obj $self
            set strangers 1
            set ring 1
        }
        set device 0
        catch {set device [$omemo device_id]}
        # Every room the full tier takes for ours (message.tcl IsKnownRoom).
        set rooms [dict create]
        if {![$self bookmarks filed]} { set anyroom 1 }
        if {[catch {
            foreach bm [$self bookmarks Rows] {
                dict set rooms [jid norm [dict get $bm jid]] [dict get $bm nick]
            }
            foreach r [$muc SubscribedRooms] { dict set rooms [jid norm $r] "" }
            # ($as, for `nick` is this client's own module)
            dict for {room as} [$muc Occupancies] {
                if {[$muc IsHidden $room]} { dict unset rooms $room; continue }
                dict set rooms $room $as
            }
            dict for {room as} $rooms {
                if {$as eq ""} { catch {set as [$muc my_nick -jid $room]} }
                set o ""
                catch {set o [$message MyOccupantIdFor $room]}
                dict set rooms $room [dict create nick $as occupant_id $o]
            }
        } err]} {
            jlog warn "call inbox: the rooms were not read for the call tier's hints: $err" -obj $self
            set anyroom 1
        }
        # The bare domains that are ours to hear (message.tcl KnownDomain,
        # issue #141); where the full tier could not say yet, or the rooms
        # were not read, any may be.
        set domains -
        if {[catch {
            if {!$anyroom && [$message DomainsTold]} { set domains [$message KnownDomains] }
        } err]} {
            jlog warn "call inbox: the known domains were not read for the call tier's hints: $err" -obj $self
        }
        set legacy 0
        catch {set legacy [$message LegacyMentions]}
        # What the call tier learnt itself; unreadable, only that is lost.
        # Its rows not filed yet are taken to be there where none can say.
        set old {}
        set unfiled 1
        catch {set old [::tacky::callinbox::hints $cs $jid]}
        catch {set unfiled [expr {[::tacky::callinbox::count $cs $jid] > 0}]}
        set salt ""
        catch {set salt [dict get $old salt]}
        try {
            # The domains whose users' calls a driver signals inside its own
            # encryption (calls.tcl SealedDomains).
            set sealed -
            catch {set sealed [$calls SealedDomains]}
            set hints [::tacky::callinbox::make_hints $strangers $known $gateways $device $rooms $legacy \
                $salt $anyroom $domains $ring $sealed]
            if {[catch {::tacky::callinbox::carry_hints $hints $old $unfiled} carried]} {
                jlog warn "call inbox: the call tier's own hints were not read: $carried" -obj $self
            } else {
                set hints $carried
            }
            if {[catch {$self CallFiledAsTold $jid [dict get $hints salt] $unfiled $next} told]} {
                jlog warn "call inbox: what was filed was not read for the call tier, its walk may tell it again: $told" -obj $self
                set told [dict create floor "" keys {}]
            }
            set ops {}
            if {[llength $next]} { lappend ops [::tacky::callinbox::cursor_op $cs $jid {*}$next] }
            if {$hints ne $old} { lappend ops [::tacky::callinbox::hints_op $cs $jid $hints] }
            if {$told ne [::tacky::callinbox::told $cs $jid]} { lappend ops [::tacky::callinbox::told_op $cs $jid $told] }
            set ops [lsearch -all -inline -not -exact $ops ""]
            if {[llength $ops]} { $cs commit $ops }
        } on error {err opts} {
            jlog warn "call inbox: the call tier's hints were not written: $err" -obj $self
            return -options $opts $err
        }
    }

    # The told record (lockedinbox.tcl) a full client starts its call tier
    # with: the 1:1 messages from others filed since the archive cursor less
    # the margin a walk from its stamp starts at, so that no walk tells what
    # this client already had. The keys kept go on under them, and with
    # UNFILED the whole of the call tier's own record. Where there are more than fit, the floor is the oldest
    # that did; only a client whose walk read the archive through may say so
    # of what it does not list. NEXT is the cursor written with it.
    method CallFiledAsTold {jid salt unfiled {next {}}} {
        set cs $options(-call-store)
        set told [dict create floor "" keys {}]
        set was [::tacky::callinbox::told $cs $jid]
        if {$unfiled} {
            set told $was
        } else {
            # The lines of rooms an earlier process rang for are in no other
            # place; what is told again below is the newest, TOLD_MAX in all.
            dict set told keys [dict getdef $was keys {}]
        }
        foreach part {rung named said sent_at} {
            if {[dict exists $was $part]} { dict set told $part [dict get $was $part] }
        }
        # (what the host never confirmed is this client's to tell)
        dict unset told given
        lassign [if {[llength $next]} { string cat $next } else { ::tacky::callinbox::cursor $cs $jid }] _ since
        if {$since eq ""} { return $told }
        set points [lindex [$message readPointsKnown] 1]
        set max $::tacky::callinbox::TOLD_MAX
        set rows [$message messagestore receivedSince \
            [expr {$since - $CALL_WALK_MARGIN_US}] $max]
        # (and is not to read it again from below its newest row)
        if {[llength $rows] >= 4 * $max && [$message walkComplete] && !$AckHeld} {
            lassign [$message CatchupAnchor] - - stamp newest
            if {$stamp ne "" && [lindex [lsort -integer [dict values $newest]] end] <= $stamp} {
                dict set told floor [lindex $rows 1]
            }
        }
        foreach {chat ts sid id} $rows {
            set told [::tacky::callinbox::told_add $told \
                [::tacky::callinbox::told_key $salt $chat $sid $id] 0]
        }
        foreach {chat sid} [$message messagestore callsSince [expr {$since - $CALL_WALK_MARGIN_US}] $max] {
            set told [::tacky::callinbox::told_add $told [::tacky::callinbox::told_call $salt $chat $sid] 1]
        }
        # The rooms' lines the host was told of (CallKeepTold).
        dict for {line mention} $CallKeepRooms {
            set told [::tacky::callinbox::told_add $told [::tacky::callinbox::told_key $salt {*}$line] $mention]
        }
        dict for {key sid} $points {
            set told [::tacky::callinbox::read_mark $told [::tacky::callinbox::told_key $salt $key $sid ""]]
        }
        return $told
    }

    # The read points the account's full client knew as the main tier
    # closed (message readPointsKnown, tacky_type DemoteClients): what the
    # host's notices from before the lock were told against. Compared with
    # the node at this client's first fetch, a chat read on another device
    # while the full client heard nothing of it (its stream down and bound
    # afresh, the event lost with the old session) is told as read; with
    # nothing known, the first fetch would only learn it as the point it
    # starts from, and the host's "30 new messages" from before the lock
    # would stay.
    method CallReadPointsSeed {points} {
        set CallReadPoints $points
        set CallReadPointsWhole 1
    }

    # A fresh session hears no XEP-0490 event published while there was
    # none: a chat read on another device in that gap stayed told on a
    # locked host until the unlock. So at each <Ready> of the call tier the
    # node is asked whole, as the full tier asks it (message.tcl OnReady),
    # and notify <SealedRead> told for each chat whose read point is known
    # to have moved: another than the one this client last knew (or the
    # full client before it, CallReadPointsSeed), a point for a chat the
    # node had none for when it was last read whole, or, where it knew
    # nothing yet, a message it told of. A point it cannot place
    # (nothing known yet, a message it never told of) says nothing either
    # way: what it told stays, and the unlock's full tier reads the node
    # again.
    # A page of the walk waits for the answer (CallPointsIn): told before
    # it, a chat read on another device while this one slept came up as new.
    method CallReadPointsAsk {args} {
        set CallPointsWait 1
        set CallToldLive {}
        if {$CallPointsTimer ne ""} { $self cancel $CallPointsTimer }
        set CallPointsTimer [$self after $CALL_POINTS_WAIT_MS [mymethod CallPointsIn]]
        $iq request -type get \
            -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:mds:displayed:0
            }] -command [mymethod OnCallReadPoints]
    }

    # The node's answer is in, refused or not coming: the walk's page held
    # for it goes on.
    method CallPointsIn {} {
        if {$CallPointsTimer ne ""} { $self cancel $CallPointsTimer }
        set CallPointsTimer ""
        set CallPointsWait 0
        set held $CallWalkHeld
        set CallWalkHeld {}
        if {[llength $held]} { $self CallWalkPageIn {*}$held }
    }

    method OnCallReadPoints {stanza} {
        try {
            $self CallReadPointsRead $stanza
        } finally {
            $self CallPointsIn
        }
    }

    method CallReadPointsRead {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} return
        $self CallKept
        set salt [dict getdef $CallHints salt ""]
        set items [xsearch $stanza pubsub -ns http://jabber.org/protocol/pubsub items item]
        set read {}
        set ats {}
        set points {}
        set known {}
        set before [list $CallHints $CallTold]
        dict for {key point} [::tacky::callinbox::read_points $items $options(-jid)] {
            set sid [dict get $point sid]
            if {$sid eq ""} continue
            set chat [dict get $point chat]
            if {[dict exists $CallReadPoints $key]} {
                set moved [expr {[dict get $CallReadPoints $key] ne $sid}]
            } else {
                set moved [expr {$CallReadPointsWhole || [::tacky::callinbox::read_news $CallTold \
                    [::tacky::callinbox::told_key $salt $key $sid ""]]}]
            }
            lappend known $key $sid
            if {$moved && $chat ni $read} {
                lappend read $chat
                lappend ats [$self CallReadAt $chat $sid]
                dict set points $chat [::tacky::callinbox::told_key $salt $key $sid ""]
            }
        }
        foreach {key sid} $known { $self CallReadPointKnown $key $sid }
        set CallReadPointsWhole 1
        set CallToldLive {}
        dict for {chat keys} $points { $self CallChatsRead [list $chat] [list $keys ""] }
        set ops [$self CallKeptOps $before]
        if {[llength $ops] && [catch {$options(-call-store) commit $ops} err]} {
            jlog warn "call tier: what was read elsewhere was not kept: $err" -obj $self
        }
        foreach chat $read at $ats {
            $self emit notify <SealedRead> -chat $chat -timestamp $at
        }
    }

    # The read point KEY's item holds, SID, is known to this client and, in
    # what was told, to the next one of a process that knows nothing.
    method CallReadPointKnown {key sid} {
        dict set CallReadPoints $key $sid
        set CallTold [::tacky::callinbox::read_mark $CallTold [::tacky::callinbox::told_key \
            [dict getdef $CallHints salt ""] $key $sid ""]]
    }

    # The time a read point of CHAT naming SID, found at a session's fetch,
    # is told with: now, but where messages of the chat were told since the
    # session began (CallToldLive), the time of the one it names, or before
    # the first of them. A host keeps a notice newer than the event.
    method CallReadAt {chat sid} {
        set live [dict getdef $CallToldLive $chat {}]
        if {![llength $live]} { return [tacky::clock microseconds] }
        foreach {id at} $live { if {$id eq $sid} { return $at } }
        expr {[lindex $live 1] - 1}
    }

    # -- the call tier's archive walk (lockedinbox.tcl) -------------------
    #
    # A call-tier client's fresh session walks the account archive forward
    # from the cursor in accounts.db and seals each page whole, the cursor
    # moved on in the same commit, so what the server archived while no
    # client took it live (a process frozen or killed behind the lock
    # screen, a push the only word of it) is in the inbox by the unlock.
    # Told as message <CatchupStarted> and <CatchupDone> for the account
    # (-jid ""), with -count the results sealed: a host that runs the call
    # tier for a push alone (the Android push job) stops it once done.
    # Nothing without a cursor (no full client of the account has written
    # one) or without an inbox key; a page the archive refuses ends the walk
    # there, for the next session. Past the inbox's caps the pages are read
    # and told and none is kept: the cursor stays, `walked` moves.
    method CallInboxWalk {} {
        set cs $options(-call-store)
        if {$options(-tier) ne "call" || $cs eq ""} return
        # A reading for the last session's end that never came back: what it
        # found is given, and its end told by nobody. A host a push woke stops
        # at that word, and this session's walk tells its own.
        if {$CallAgainHeld ne ""} {
            set CallAgainHeld ""
            $self CallAgainOver
        }
        # A new session: no push came between it and the last.
        set CallRosterTold 0
        set CallWalking 0
        set CallWalkShort 0
        set from [$self CallWalkFrom]
        if {![llength $from]} return
        lassign $from after ts
        set run [incr WalkRun]
        set WalkSealed 0
        set CallWalking 1
        $self emit message <CatchupStarted> -jid ""
        $self CallInboxWalkPage $run $after $ts 1
    }

    # Where this session's walk starts, {id stamp}, {} where there is none
    # to be: the tier, the key or the cursor is missing.
    method CallWalkFrom {} {
        set cs $options(-call-store)
        if {$options(-tier) ne "call" || $cs eq ""} { return {} }
        set jid [$self AccountKey]
        if {[catch {::tacky::callinbox::can_seal $cs $jid} ok] || !$ok} { return {} }
        set from [::tacky::callinbox::cursor $cs $jid]
        if {[lindex $from 0] eq "" && [lindex $from 1] eq ""} { return {} }
        if {[::tacky::callinbox::refuses $cs $jid] eq "full"} {
            set told [::tacky::callinbox::cursor $cs $jid walked]
            if {[lindex $told 1] ne "" && [lindex $told 1] > [lindex $from 1]} { return $told }
        }
        return $from
    }

    # Ahead of the initial presence, where a walk is to follow it: a query
    # of the archive nothing matches. Prosody keeps its offline store back
    # from a session that has asked the archive (InitialPresence); without
    # it the store came whole at every locked start, messages the open app
    # had long filed among them, each told again. The walk itself stays
    # behind the presence, so that what the server takes in before the
    # presence is in the walk and what comes after it is live. No walk, no
    # query: the offline store is then the only one to bring them.
    method CallWalkAhead {} {
        if {[catch {
            if {[llength [$self CallWalkFrom]]} {
                $mam query -max 1 -start $CALL_WALK_NEVER -command [list apply {{result} {}}]
            }
        } err]} {
            jlog warn "call tier: the archive was not asked ahead of the presence: $err" -obj $self
        }
    }

    method CallInboxWalkPage {run after ts page} {
        set q [list -max $CALL_WALK_PAGE]
        if {$after ne ""} {
            lappend q -after $after
        } else {
            # The cursor's stamp is on our clock (message.tcl "One clock"),
            # the bound on the server's.
            set sts $ts
            catch {set sts [$calls ToServerClock $ts]}
            lappend q -start [FormatTimestampISO [expr {max(0, $sts - $CALL_WALK_MARGIN_US)}]]
        }
        $mam query {*}$q -command [mymethod OnCallInboxWalk $run $after $ts $page]
    }

    method OnCallInboxWalk {run after ts page result} {
        if {$run != $WalkRun} return
        set cs $options(-call-store)
        set jid [$self AccountKey]
        if {[dict exists $result error]} {
            set cond [dict getdef $result error_condition ""]
            # An id the archive no longer knows: from its stamp then.
            if {$cond eq "item-not-found" && $after ne "" && $ts ne ""} {
                $self CallInboxWalkPage $run "" $ts $page
                return
            }
            $self CallInboxWalkDone $run "archive refused: $cond"
            return
        }
        set results [dict get $result messages]
        set last [dict getdef $result last ""]
        # A call that came while no client of ours was on the stream, read
        # before the page is sealed (calls ObserveArchive): ended there, it
        # ends here; still ringing, it rings.
        set more [expr {![dict get $result complete] && $last ne "" && [llength $results]
            && $page < $CALL_WALK_PAGES}]
        if {[catch {$calls ObserveArchive $results $more} err]} {
            jlog warn "call tier: the archive page's calls not read: $err" -obj $self
        }
        if {$CallPointsWait} {
            set CallWalkHeld [list $run $after $ts $page $result]
            return
        }
        $self CallWalkPageIn $run $after $ts $page $result
    }

    # A page of the walk sealed and told, and the next one asked for.
    method CallWalkPageIn {run after ts page result} {
        if {$run != $WalkRun} return
        set cs $options(-call-store)
        set jid [$self AccountKey]
        set results [dict get $result messages]
        set last [dict getdef $result last ""]
        set more [expr {![dict get $result complete] && $last ne "" && $page < $CALL_WALK_PAGES}]
        if {[llength $results]} {
            # The newest result's id and stamp: where the next walk starts.
            set node [lindex $results end]
            set id [xsearch $node -get @id]
            if {$id eq ""} { set id $last }
            set fwd [lindex [xsearch $node forwarded -ns urn:xmpp:forward:0] 0]
            set stamp [ParseTimestamp [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp]]
            # On our clock, as the full tier writes the cursor (CallCursorNext:
            # a row's stamp) and newer_cursor compares the two.
            catch {set stamp [$calls FromServerClock $stamp]}
            if {$stamp eq ""} { set stamp $ts }
            set ops [lsearch -all -inline -not -exact \
                [list [::tacky::callinbox::cursor_op $cs $jid $id $stamp]] ""]
            # Who, never what, as the live stream's are told (M8 of the push
            # review of 2026-12-22: a count alone left the unlock's replay
            # nothing to match an earlier notice against).
            $self CallKept
            set before [list $CallHints $CallTold]
            set why [::tacky::callinbox::refuses $cs $jid]
            if {$why ni {"" full}} {
                # Not kept, but whom we wrote to is read off it.
                foreach r $results {
                    set msg [lindex [xsearch $r forwarded -ns urn:xmpp:forward:0 message] 0]
                    if {$msg eq "" || ![jid fromMe [xsearch $msg -get @from] $options(-jid)]} continue
                    set CallHints [::tacky::callinbox::admit $CallHints \
                        [::tacky::callinbox::wrote_to $msg $options(-jid)]]
                }
                $self CallHintsWrite $before
                $self CallInboxWalkDone $run $why
                return
            }
            foreach n [$self CallPageNotices $results] { $self emit notify {*}$n }
            if {$why eq "full"} {
                $self CallHintsWrite $before \
                    [list [::tacky::callinbox::cursor_op $cs $jid $id $stamp walked]]
                if {!$more} {
                    $self CallInboxWalkDone $run $why
                    return
                }
                $self CallInboxWalkPage $run $id $stamp [expr {$page + 1}]
                return
            }
            lassign [::tacky::callinbox::within_share $cs $jid $results $options(-jid) $CallHints] kept from
            if {[catch {
                set ops [concat $ops [$self CallKeptOps $before]]
                if {[llength $kept]} {
                    ::tacky::callinbox::seal $cs $jid [::tacky::callinbox::page_stanza $kept] \
                        [tacky::clock microseconds] $ops $from
                } elseif {[llength $ops]} {
                    $cs commit $ops
                    string cat ""
                }
            } why]} {
                set CallHints [lindex $before 0]
                jlog error "call tier: an archive page was not kept: $why" -obj $self
                $self CallInboxWalkDone $run "not kept"
                return
            }
            if {$why ne ""} {
                set CallHints [lindex $before 0]
                $self CallInboxWalkDone $run $why
                return
            }
            incr WalkSealed [llength $kept]
            if {$CallHints ne [lindex $before 0]} { $calls Rejudge }
            set after $id
            set ts $stamp
        }
        if {[dict get $result complete] || $last eq "" || ![llength $results]} {
            $self CallInboxWalkDone $run ""
            return
        }
        if {$page >= $CALL_WALK_PAGES} {
            $self CallInboxWalkDone $run "page cap"
            return
        }
        $self CallInboxWalkPage $run $after $ts [expr {$page + 1}]
    }

    method CallInboxWalkDone {run reason} {
        if {$run != $WalkRun} return
        incr WalkRun
        set CallWalking 0
        # A server with no archive has nothing more to say.
        set CallWalkShort [expr {$reason ni {"" "archive refused: service-unavailable"
            "archive refused: feature-not-implemented"}}]
        $calls WalkOver [expr {!$CallWalkShort}]
        if {$CallRosterTold} { $calls ReleaseDeferred }
        set done [list -jid "" -count $WalkSealed]
        if {$reason ne ""} {
            jlog warn "call tier: the archive walk stopped ($reason) after $WalkSealed message(s); the next session goes on" -obj $self
            lappend done -reason $reason
        } elseif {$WalkSealed} {
            jlog inform "call tier: $WalkSealed archived message(s) kept sealed" -obj $self
        }
        # (a call waits for the walk alone, not for this)
        if {$reason ne "" || ![$self CallAgain $done]} { $self CallWalkTold $done }
    }

    # The walk's <CatchupDone>, DONE. A host woken by a push alone may stop
    # once this is told, and with it the ring of a caller who still waits for
    # the roster (callers.tcl Defer): told after the call then.
    method CallWalkTold {done} {
        lappend CallWalkDones $done
        if {![$calls undecided]} { $self CallsDecided }
    }

    # No call waits any more (calls.tcl ReleaseDeferred, at most
    # ROSTER_WAIT_MS after the first one did): the walks' ends kept back
    # for them are told.
    method CallsDecided {} {
        set dones $CallWalkDones
        set CallWalkDones {}
        foreach done $dones { $self emit message <CatchupDone> {*}$done }
    }

    # This client is going: a call still waiting is not rung by it, nor its
    # caller answered. The propose is in the archive, for the next client's
    # walk. Before the requests are failed, the roster's among them, whose
    # failure rings what waits.
    method CallsLeftUndecided {} {
        if {$options(-tier) ne "call"} return
        catch {$calls DropDeferred}
        $self CallsDecided
    }

    # The call tier's cursor written from this full client: the newest
    # 1:1 message its store holds (message.tcl CatchupAnchor), when its
    # last account walk ended complete and none runs since (message.tcl
    # walkComplete), so everything up to it is here.
    method CallInboxCursor {} {
        if {[catch {
            set next [$self CallCursorNext]
            if {[llength $next]} {
                $options(-call-store) commit [list [::tacky::callinbox::cursor_op \
                    $options(-call-store) [$self AccountKey] {*}$next]]
            }
        } err]} {
            jlog warn "call inbox: the archive cursor was not written: $err" -obj $self
        }
    }

    # The one to write, {id stamp}, {} for none. Not where a message the server
    # gave us is in no row: rolled back with its burst or not stored (AckHeld;
    # the server gives it again on the next stream), or held while its
    # sender's device list is read (omemo holdsUnlisted): it will have a row in
    # seconds, or wait in the store for the next stream when this one ends.
    method CallCursorNext {} {
        set cs $options(-call-store)
        if {$options(-tier) ne "full" || $cs eq "" || $options(-store-throwaway)} return
        if {$AckHeld || ![$message walkComplete] || [$omemo holdsUnlisted]} return
        lassign [$message CatchupAnchor] _ sid ts
        # (a stamp and no id: a run by the stamp is still to be made)
        if {$sid eq "" && $ts ne ""} return
        if {[::tacky::callinbox::newer_cursor $cs [$self AccountKey] $sid $ts]} { return [list $sid $ts] }
    }

    # A walk of the account's archive ended, read through or not (message.tcl
    # SettleCatchup; not one the link cut): what it filed and what the
    # sign-in taught is written once committed. From the first on the hints
    # are known.
    method CallInboxWalked {} {
        if {$options(-tier) ne "full" || $options(-call-store) eq "" || $options(-store-throwaway)} return
        set CallKeepWalks 0
        set CallKeepKnown 1
        $self CallKeepSoon hints
        $self CallKeepSoon filed
    }

    # All the call tier starts from, as the main tier closes, in one commit
    # (tacky_type DemoteClients). The cursor alone where the rest fails.
    method CallInboxLeave {} {
        $self SessionNotesLeave
        set next {}
        catch {set next [$self CallCursorNext]}
        if {[catch {$self CallInboxHints $next}]} { $self CallInboxCursor }
    }

    # The call tier's cursor, its record of what was told and its hints,
    # written by this full client as they change (CallInboxCursor,
    # CallInboxTold, CallInboxHints): killed, it closes no main tier, and
    # the next locked process would tell again what it had filed and told,
    # and know nobody met since the last lock. WHAT is `filed` or `hints`.
    method CallKeepSoon {what args} {
        dict set CallKeepWhat $what 1
        if {$CallKeepTimer ne ""} return
        # At once is after the commit of what is at hand (Durable's idle).
        set wait idle
        if {$CallKeepLast ne ""} {
            set left [expr {$CallKeepLast + $CALL_KEEP_MS - [tacky::clock milliseconds]}]
            if {$left > 0} { set wait [expr {min($CALL_KEEP_MS, $left)}] }
        }
        set CallKeepTimer [$self after $wait [mymethod CallKeepNow]]
    }

    # A 1:1 message of another's is what the locked tier would tell again; a
    # room's line, where it rang (CallKeepTold).
    method CallKeepNew {args} {
        set chat [dict getdef $args -jid ""]
        if {[string match {*\?join} $chat]} return
        if {[dict getdef [dict getdef $args -message {}] own_id ""] eq ""} {
            $self CallKeepSoon filed
        } elseif {![dict exists $CallKeepOwn $chat]} {
            # Whoever we wrote to is no stranger (the hints' `known`).
            dict set CallKeepOwn $chat 1
            $self CallKeepSoon hints
        }
    }

    # A room's line that rang: one the account's archive may keep too, as a
    # followed room's event.
    method CallKeepTold {args} {
        set chat [dict getdef $args -jid ""]
        if {![string match {*\?join} $chat] || [dict getdef $args -edited 0]} return
        set line [list [string range $chat 0 end-5] [dict getdef $args -server_id ""] [dict getdef $args -id ""]]
        dict set CallKeepRooms $line [string is true -strict [dict getdef $args -mention 0]]
        set max $::tacky::callinbox::TOLD_MAX
        if {[dict size $CallKeepRooms] > $max} { set CallKeepRooms [lrange $CallKeepRooms end-[expr {2 * $max - 1}] end] }
        $self CallKeepSoon filed
    }

    method CallKeepWalking {on args} {
        if {[dict getdef $args -jid ""] eq ""} { set CallKeepWalks $on }
    }

    # The end of the account's walk, one the link cut too (CallInboxWalked
    # has the others); or a chat's, of what was filed outside of one (the
    # locked tier's own rows, at the unlock).
    method CallKeepWalked {args} {
        if {[dict getdef $args -jid ""] eq ""} {
            set CallKeepWalks 0
        }
        if {!$CallKeepWalks} { $self CallKeepSoon filed }
    }

    method CallKeepNick {args} {
        if {[string is true -strict [dict getdef $args -self 0]]} { $self CallKeepSoon hints }
    }

    method CallKeepSetting {args} {
        if {[dict getdef $args -key ""] in {messages_from_strangers calls_from_strangers muc_legacy_mentions}} {
            $self CallKeepSoon hints
        }
    }

    method CallKeepNow {} {
        set CallKeepTimer ""
        # Never of a row whose own commit is still to come.
        if {[$store holding]} {
            set CallKeepTimer [$self after $DURABLE_MS [mymethod CallKeepNow]]
            return
        }
        set what $CallKeepWhat
        # Hints wait for the first walk's end, whose event asks again.
        if {!$CallKeepKnown} { dict unset what hints }
        set CallKeepWhat [dict remove $CallKeepWhat {*}[dict keys $what]]
        set CallKeepLast [tacky::clock milliseconds]
        if {![dict size $what]} return
        # All in one commit: a cursor without the record of what was told
        # beside it would have the walk tell its margin again.
        if {[catch {
            set next [$self CallCursorNext]
            if {[dict exists $what hints]} {
                $self CallInboxHints $next
            } else {
                $self CallInboxTold $next
            }
        } err]} {
            jlog warn "call inbox: what the call tier starts from was not written, it is tried again: $err" -obj $self
            foreach w [dict keys $what] { $self CallKeepSoon $w }
        }
    }

    # CallInboxHints' other part alone: the record of what was told, with the
    # cursor NEXT (CallCursorNext) in its commit. Raises.
    method CallInboxTold {{next {}}} {
        set cs $options(-call-store)
        set jid [$self AccountKey]
        set salt [dict getdef [::tacky::callinbox::hints $cs $jid] salt ""]
        set ops {}
        if {[llength $next]} { lappend ops [::tacky::callinbox::cursor_op $cs $jid {*}$next] }
        if {$salt ne ""} {
            set told [$self CallFiledAsTold $jid $salt [expr {[::tacky::callinbox::count $cs $jid] > 0}] $next]
            if {$told ne [::tacky::callinbox::told $cs $jid]} {
                lappend ops [::tacky::callinbox::told_op $cs $jid $told]
            }
        }
        # (no hints yet, whose salt its keys are made with: the cursor alone)
        set ops [lsearch -all -inline -not -exact $ops ""]
        if {[llength $ops]} { $cs commit $ops }
    }

    # What the locked tier gave a host that never confirmed it is this open
    # client's to tell of: out of the record, so that no later locked process
    # gives it again.
    method CallGivenOver {} {
        set cs $options(-call-store)
        if {[catch {
            set jid [$self AccountKey]
            set told [::tacky::callinbox::told $cs $jid]
            if {[dict exists $told given]} {
                dict unset told given
                $cs commit [list [::tacky::callinbox::told_op $cs $jid $told]]
            }
        } err]} {
            jlog warn "call inbox: what was given stays in the record, it may be given again: $err" -obj $self
        }
    }

    # The rows the call tier sealed for this account, opened and filed
    # through HandleStanza in the order they came (lockedinbox.tcl), by a full
    # client over the account's own store. One burst a batch: the batch's
    # writes and the high-water mark of the rows done (callinbox/done)
    # commit together, then the rows go from accounts.db; a row at or below
    # the mark, left by a run that died between the two, is only deleted. A
    # row that does not open (its key lost with a store restored from
    # elsewhere) is logged and deleted: nothing here could ever read it, and
    # the archive may still hold the message.
    method CallInboxReplay {} {
        set cs $options(-call-store)
        if {$options(-tier) ne "full" || $cs eq "" || $options(-store-throwaway)} return
        $self CallGivenOver
        if {[catch {::tacky::callinbox::count $cs [$self AccountKey]} n] || $n == 0} return
        set acc [$self account_id]
        set done [$store module_get_text $acc callinbox done]
        set domain [jid domain $options(-jid)]
        set filed 0
        set unread 0
        set pageCounts [dict create]
        set pages 0
        while 1 {
            set rows [::tacky::callinbox::rows $cs [$self AccountKey] 200]
            if {![llength $rows]} break
            set keys {}
            $store hold
            foreach {key env} $rows {
                lappend keys $key
                if {$done ne "" && [string compare $key $done] <= 0} continue
                if {[catch {::tacky::callinbox::open_row $self $env} row]} {
                    jlog error "call inbox: a row did not open and goes: $row" -obj $self
                    incr unread
                    continue
                }
                lassign $row at stanza
                set Replaying 1
                if {[::tacky::callinbox::is_page $stanza]} {
                    # A page of the archive the call tier walked: filed as
                    # the full walk files one, its chats told at the end.
                    incr pages
                    if {[catch {
                        dict for {chat n} [$message ReplaySealedPage \
                                [::tacky::callinbox::page_results $stanza]] {
                            dict incr pageCounts $chat $n
                        }
                    } err]} {
                        jlog error "call inbox: a kept archive page failed: $err" -obj $self
                    }
                } else {
                    # The arrival is on our clock; the stamp written for
                    # it is on the server's, which the offline window
                    # reads back onto ours (message.tcl FromServerClock).
                    set ReplayingLive [expr {![::tacky::callinbox::server_held $stanza $options(-jid)]}]
                    set stanza [::tacky::callinbox::stamped $stanza \
                        [$message ToServerClock $at] $domain [jid bare $options(-jid)]]
                    if {[catch {$self HandleStanza $stanza} err]} {
                        jlog error "call inbox: a kept message failed: $err" -obj $self
                    }
                }
                set Replaying 0
                set ReplayingLive 0
                # A commit inside the batch (a message of ours it made, an
                # OMEMO heartbeat: write settles the burst) failed and rolled
                # the rows filed so far back: the batch stops here, with no
                # done mark and no row removed, for the next connect.
                if {$AckHeld} {
                    jlog error "call inbox: a commit inside the batch failed, kept for the next connect" -obj $self
                    return
                }
                incr filed
            }
            set done [lindex $keys end]
            if {[catch {
                $store submit [list [::tacky::core::storage::op_module_put_text $acc callinbox done $done]]
                $store settle
            } err]} {
                jlog error "call inbox: the batch's commit failed, kept for the next connect: $err" -obj $self
                $self BurstLost
                return
            }
            ::tacky::callinbox::remove $cs [$self AccountKey] $keys
        }
        # The archive pages' new rows told per chat, as a walk tells them
        # (notify alerts on them, a front end reconciles its open chat).
        dict for {chat n} $pageCounts {
            if {$n > 0} { $self emit message <CatchupDone> -jid $chat -count $n }
        }
        # What OMEMO holds back while an archive query runs (a pre-key
        # republish, heals, heartbeats) waits for a query's end: the pages
        # filed here were one.
        if {$pages} { $bus publish mam:<QueryEnd> -id callinbox }
        jlog inform "call inbox: $filed row(s) the call tier kept filed, $unread unreadable" -obj $self
    }

    # The calls the call tier turned away with a doubt (lockedinbox.tcl
    # keep_call), judged again by the full tier's own rule (message
    # CallStrangerBlocked) once what it kept is filed, and gone from
    # accounts.db: a missed call in the history for a caller it admits,
    # nothing for a stranger, as on an unlocked device. A caller it knows
    # is told as soon as it does; one it does not waits until this session's
    # roster and archive are read (CallJudge), or the next session's: until
    # then nothing is said. One the history or the archive's pages
    # answer for already gets no second row, and the archive's walk rings
    # or logs none of them again (calls NoteSettled). One that may still be
    # ringing is left until its ring is over (unless ALL): this client's own
    # walk may ring it, by its own rule.
    method CallInboxCalls {{all 0}} {
        set cs $options(-call-store)
        if {$options(-tier) ne "full" || $cs eq "" || $options(-store-throwaway)} return
        if {[catch {::tacky::callinbox::calls $cs [$self AccountKey]} rows] || ![llength $rows]} return
        set keys {}
        set later 0
        foreach {key env} $rows {
            if {[catch {::tacky::callinbox::open_row $self $env} row]} { set row {0 {}} }
            lassign $row at call
            set left [expr {[$calls RingMs] - ([tacky::clock microseconds] - $at) / 1000}]
            if {$left > 0 && !$all} {
                set later [expr {max($later, min($left, [$calls RingMs]))}]
                continue
            }
            if {[catch {
                set bare [xsearch $call -get @jid]
                set sid [xsearch $call -get @sid]
                set done [expr {[$message CallLogged $bare $sid] || [$calls Observes $sid]}]
                set stranger [expr {!$done && [$message CallStrangerBlocked $bare \
                    [j message -type chat -from $bare]]}]
                if {!$done && !$stranger} {
                    $message LogCall $bare [dict create state missed direction in duration_ms 0 \
                        video [xsearch $call -get @video] sid $sid reason stranger] $at
                }
                set wait [expr {$stranger && !($CallJudgeRoster && $CallJudgeWalk)}]
                if {!$wait} { $calls NoteSettled $sid }
            } err]} {
                set wait 0
                jlog warn "call inbox: a call the call tier turned away was not logged: $err" -obj $self
            }
            if {!$wait} { lappend keys $key }
        }
        ::tacky::callinbox::remove $cs [$self AccountKey] $keys
        if {$CallJudgeTimer ne ""} { $self cancel $CallJudgeTimer; set CallJudgeTimer "" }
        if {$later} { set CallJudgeTimer [$self after [expr {$later + 100}] [mymethod CallInboxCalls]] }
    }

    # A session of this full client begins: its roster and its archive walk
    # are still to come, and CallInboxCalls looks again as each is in. A
    # server with no archive has said all it can.
    variable CallJudgeRoster 0
    variable CallJudgeWalk 0
    variable CallJudgeHears 0
    variable CallJudgeTimer ""
    method CallInboxJudge {} {
        set CallJudgeRoster 0
        set CallJudgeWalk 0
        if {$options(-tier) ne "full" || $options(-call-store) eq ""} return
        if {!$CallJudgeHears} {
            set CallJudgeHears 1
            $bus subscribe $self roster:<Changed> [mymethod CallJudge roster]
            $bus subscribe $self message:<CatchupDone> [mymethod CallJudge walk]
        }
        $self CallInboxCalls
    }
    method CallJudge {what args} {
        if {$what eq "roster"} {
            if {[dict getdef $args -action ""] ne "clear"} return
            set CallJudgeRoster 1
        } else {
            if {[dict getdef $args -jid ""] ne ""
                    || (![$message walkComplete] && [dict getdef $args -reason ""] ne "no-archive")} return
            set CallJudgeWalk 1
        }
        $self CallInboxCalls
    }

    # Called at the top of OnStanza, before the stanza is handled: see
    # DurableAfter. Every stanza counted in DurableCount was handled and
    # reported before this one was delivered.
    # Whether the stanza being handled is one the call tier kept, replayed
    # (CallInboxReplay): it says nothing of whether the offline flush is
    # over, so it never closes the offline window (message/stamps.tcl live).
    method replaying {} { return $Replaying }
    # Whether it is one that came live there (message CountsUnreadable).
    method replayingLive {} { return $ReplayingLive }

    method DurableSoon {} {
        if {[info exists ::tacky::durable_by_host] && $::tacky::durable_by_host} return
        if {$DurableCount >= $DURABLE_EVERY} { $self Durable }
        incr DurableCount
        # The burst's writes share one commit, made before the durable that
        # acks them (tacky_store hold).
        if {![$store holding]} { set BurstAt [tacky::clock microseconds] }
        $store hold
        if {([dict size $LostStarts] || [dict size $LostFrom]) && !$LostKept} { $self KeepLost }
        if {$DurableAfter eq ""} {
            set DurableAfter [tacky::clock after idle [mymethod Durable]]
        }
        if {$DurableTimer eq ""} {
            set DurableTimer [tacky::clock after $DURABLE_MS [mymethod Durable]]
        }
    }

    method Durable {} {
        if {$DurableAfter ne ""} { tacky::clock after cancel $DurableAfter; set DurableAfter "" }
        if {$DurableTimer ne ""} { tacky::clock after cancel $DurableTimer; set DurableTimer "" }
        set DurableCount 0
        # Every module's writes are committed (see DurableAfter) once the
        # burst's one commit is made; a commit that failed rolled them back,
        # and nothing is acked: the server keeps them for the next stream.
        # What a module gathered over the burst to do once (chatsync's
        # drafts, the last of each chat) is done first, inside it.
        # (Said whether a hold is still open or not: a send of ours may have
        # settled the burst already, with the drafts still waiting.)
        if {[catch {$bus publish <Settling>} err]} {
            jlog error "durable: <Settling>: $err"
        }
        if {[catch {$store settle} err]} {
            jlog error "durable: the burst's commit failed, nothing acked on this stream: $err"
            $self BurstLost
            return
        }
        set BurstFrom {}
        if {$LostKept} { $self LostOver }
        if {$AckHeld} return
        if {[catch {$conn durable} err]} {
            jlog warn "durable: $err"
        }
    }

    destructor {
        if {$CallTierDropped} {
            catch {jlog inform "call tier: $CallTierDropped message(s) dropped,\
                $CallTierDroppedBare without a body (receipts, markers: the\
                server's archive may not keep them)" -obj $self}
        }
        if {$CallTierSealed} {
            catch {jlog inform "call tier: $CallTierSealed message(s) kept sealed\
                for the main tier" -obj $self}
        }
        catch {$self PasswordStreamEnd}
        if {$DurableAfter ne ""} { tacky::clock after cancel $DurableAfter; set DurableAfter "" }
        if {$DurableTimer ne ""} { tacky::clock after cancel $DurableTimer; set DurableTimer "" }
        # What the account had going ends while its modules and link are
        # still here to end it, and any request still out is answered
        # before its modules go (a client closed with the backend; account
        # disable and remove have said why already, and this finds nothing
        # left).
        catch {$self shutdown "account closed"}
        catch {$iq failAll "account closed"}
        foreach mod $_modules {
            catch {$self.$mod destroy}
        }
        # The entity's timers, after the modules that may have cancelled
        # theirs in their destructors.
        foreach n [array names Timers] { tacky::clock after cancel $Timers($n) }
        array unset Timers
        catch {$ask destroy}
        catch {$bus destroy}
        catch {$conn destroy}
        catch {$iq destroy}
        catch {$setting destroy}
        # Only close the store if we opened it
        if {[info commands $self.store] ne ""} {
            catch {$self.store destroy}
        }
        if {$options(-store-throwaway) && $options(-store-path) ne ""} {
            set path $options(-store-path)
            catch {file delete -force -- $path $path-wal $path-shm $path-journal}
        }
    }
}
