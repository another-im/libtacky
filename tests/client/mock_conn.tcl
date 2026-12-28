package provide tacky::mockconn 0.1
package require tacky::core::type

tacky::type mock_conn {
    variable written
    variable connected
    variable closed
    variable mockState disconnected
    variable mockLastError ""
    # How many times the client said everything it was handed is on disk
    # (the real conn's `durable`).
    variable durables 0
    # The stanzas fed so far, counted as the real conn reports them handled
    # (as -onstanza returns), and that count at each durable.
    variable fed 0
    variable durableMarks {}
    # The ids of our own disco#info already answered (AnswerOwnInfo).
    variable ownAnswered -array {}

    # Connection options (stored, not used)
    option -host -default ""
    # The stream header's xml:lang (client.tcl connect sets it).
    option -lang -default ""
    # The TCP endpoint as the real conn takes it: "" for port and connect-host
    # is "not named", and with -url "" too the session looks the domain up.
    option -connect-host -default ""
    option -tls-ca -default ""
    option -port -default ""
    option -tls -default starttls
    # The account's WebSocket endpoint, as the real conn takes it; "" is TCP.
    option -url -default ""
    option -username -default ""
    option -password -default ""
    # SASL ANONYMOUS (an anonymous account's conn, since 1.3.0-rc1).
    option -anonymous -default 0
    option -sasl2 -default auto
    option -sasl-pin -default ""
    option -onsaslpin -default ""
    option -resource -default ""
    # The device credentials the real conn takes (connection.tcl's header).
    option -user-agent-id -default ""
    option -device-name -default ""
    option -fast-token -default ""
    option -fast-token-mechanism -default ""
    option -fast-token-count -default ""
    option -fast-token-expiry -default ""
    option -fast-token-invalidate -default 0
    option -fast-request-mechanism -default ""
    option -onfasttoken -default ""
    option -onfasttokenrejected -default ""
    option -onfasttokenused -default ""
    option -oauth-token -default ""
    option -oauth-discover -default 0
    option -onoauthdiscovery -default ""
    option -onoauthtokenrejected -default ""
    # CERTPIN: the certificates the user accepted, and who hears of a refusal.
    option -tls-overrides -default {}
    option -proxy -default ""
    # XEP-0495 and XEP-0509, as the real conn takes them from the
    # installation settings (backend connSettings).
    option -happy-eyeballs -default 1
    option -iap-kept -default ""
    option -oniapkept -default ""
    option -iap -default 0
    option -oncertificate -default ""
    # As the real conn takes them; stored, not used (a password change's
    # own stream, client.tcl PasswordStream, sets -sm).
    option -sm -default 1
    option -allow-plain -default 0
    option -software -default ""
    option -bind-tag -default ""
    option -autoreconnect -default 0
    option -connect-timeout -default 20000
    # The liveness knobs and the interruption callback (session/liveness.tcl),
    # as conn takes them; the mock only holds them.
    option -ack-timeout -default 60000
    option -probe-grace -default 1000
    option -resume-timeout -default 5000
    option -ping-interval -default 90000
    option -oninterrupted -default ""
    option -onclosed -default ""
    option -onsuspended -default ""
    # Accepted and ignored, as the real conn's (since 2026-10-07).
    option -core -default ""

    # Event callback
    option -emit -default ""
    option -onacked -default ""
    option -onrefused -default ""

    # Callbacks
    option -onready -default ""
    option -onbound -default ""
    option -onautherror -default ""
    option -onresourceconflict -default ""
    option -onreplaced -default ""
    option -ondisconnect -default ""
    option -onstanza -default ""
    option -ondebugstanza -default ""
    # The XML console's callback, as the real conn's: {*}$cmd in|out xml bytes
    option -onconsole -default ""

    # Read-only state
    option -bound-jid -default ""

    constructor {args} {
        $self configurelist $args
        set written {}
        set connected 0
        set closed 0
    }

    # -- Real interface (as called by client) --

    method state {args} {
        return $mockState
    }

    # Dials, counted for the suites that ask whether a change dialled again.
    variable connects 0
    # The -proxy each dial went with, in order.
    variable connectRoutes {}
    method connect {} {
        set connected 1
        incr connects
        lappend connectRoutes $options(-proxy)
    }
    method get_connects {} { return $connects }
    method get_connect_routes {} { return $connectRoutes }

    # How much had been written when close came, "" before it did
    variable closedAt ""

    method close {} {
        set closed 1
        set closedAt [llength $written]
        if {$options(-onclosed) ne ""} { {*}$options(-onclosed) }
    }

    # The session's status, as the real conn's (connection.tcl): only what a
    # module reads of it. sm_enabled is the test's to set (set_sm).
    variable smEnabled 0
    # The current connection's `link` (the session's link dict), the test's
    # to set (set_link); {} as the real one has before a connect.
    variable mockLink {}
    # When the link was last heard (wall ms) and whether the process slept
    # since (liveness.tcl heard_wall, slept), the test's to set (set_heard);
    # absent, as a conn from before they were said, until it does.
    variable mockHeard {}
    method status {args} {
        set st [dict create state $mockState sm_enabled $smEnabled unacked 0 pending 0 \
            connected [dict get $mockTrust connected] \
            encrypted [dict get $mockTrust encrypted] cert_exception [dict get $mockTrust cert_exception]]
        if {[dict size $mockLink]} { dict set st link $mockLink }
        if {[dict size $mockHeard]} { set st [dict merge $st $mockHeard] }
        return $st
    }
    method set_sm {on} { set smEnabled $on }
    method set_link {link} { set mockLink $link }
    # What `status` says of the link's protection (client.tcl change_password).
    # connected: whether there is a connection at all (the session's `connected`).
    variable mockTrust {connected 1 encrypted 1 cert_exception 0}
    method set_trust {encrypted exception {linked 1}} {
        set mockTrust [dict create connected $linked encrypted $encrypted cert_exception $exception]
    }
    method set_heard {ms slept} { set mockHeard [dict create last_heard_ms $ms slept $slept] }

    # As the real conn: when the stream became ready, 0 when it is not.
    variable readyAt 0
    method connected_since {} {
        if {$mockState ne "connected"} { return 0 }
        return $readyAt
    }

    # As the real conn: when the session was bound, kept by a resume.
    variable boundAt 0
    method session_since {} {
        if {$mockState ne "connected"} { return 0 }
        return $boundAt
    }

    # The XML console, as the real conn's (connection.tcl `console`): the
    # session's redaction and truncation are console.tcl's and are not
    # mimicked; the mock writes each stanza out with the stream's own writer
    # and reports its UTF-8 size. `console_line` hands over a line as the
    # session would.
    #
    # The backlog as the session keeps it (`console_backlog N`): the last N
    # lines, console on or off, 2 MiB of text at most, handed back by
    # `console 1` oldest first as {dir xml bytes ts} dicts and kept.
    variable consoleOn 0
    variable backlogN 0
    variable backlog {}
    method console {on} {
        set consoleOn [expr {!!$on}]
        if {!$consoleOn} { return {} }
        return $backlog
    }
    method get_console {} { return $consoleOn }
    method console_backlog {n} {
        if {![string is entier -strict $n] || $n < 0} {
            error "console_backlog: expected a count, got \"$n\""
        }
        set backlogN $n
        $self Trim
        return $n
    }
    method get_console_backlog {} { return $backlogN }
    method Trim {} {
        if {$backlogN == 0} { set backlog {}; return }
        set backlog [lrange $backlog end-[expr {$backlogN - 1}] end]
        set held 0
        foreach l $backlog { incr held [string length [dict get $l xml]] }
        while {$held > 2097152 && [llength $backlog]} {
            incr held -[string length [dict get [lindex $backlog 0] xml]]
            set backlog [lrange $backlog 1 end]
        }
    }
    method Console {dir stanza} {
        if {!$consoleOn && !$backlogN} return
        set xml [::tacky::core::xml::write $stanza]
        $self console_line $dir $xml [string length [encoding convertto utf-8 $xml]]
    }
    method console_line {dir xml bytes} {
        if {$backlogN} {
            lappend backlog [dict create dir $dir xml $xml bytes $bytes ts [clock milliseconds]]
            $self Trim
        }
        if {!$consoleOn || $options(-onconsole) eq ""} return
        {*}$options(-onconsole) $dir $xml $bytes
    }

    # The requests the client gave up on (the real conn's `withdraw`), as
    # {id to} in order; the mock has no queue to take them off. None was
    # written, but for the ids `went` names: to a stream that ended before
    # the server's ack.
    variable withdrawn {}
    variable wentIds {}
    method went {ids} { set wentIds $ids }
    method withdraw {id {to ""}} {
        lappend withdrawn [list $id $to]
        if {$id in $wentIds} {list 0 1} else {list 1 0}
    }
    method get_withdrawn {} { return $withdrawn }

    method durable {args} { incr durables; lappend durableMarks $fed }
    method get_durables {} { return $durables }
    method get_durable_marks {} { return $durableMarks }

    method write {stanza} {
        $self CheckSize $stanza
        $self Console out $stanza
        lappend written $stanza
    }

    method writeImmediate {stanza} {
        $self CheckSize $stanza
        $self Console out $stanza
        lappend written $stanza
    }

    # The real conn's XEP-0478 refusal (session.tcl send): past set_max_bytes
    # (none by default) a write raises {TACKY tacky::core 1 ARG TOO_LARGE}
    # and records nothing.
    variable maxBytes ""

    method set_max_bytes {n} {
        set maxBytes $n
    }

    method CheckSize {stanza} {
        if {$maxBytes eq ""} return
        set n [string length [encoding convertto utf-8 [::tacky::core::xml::write $stanza]]]
        if {$n > $maxBytes} {
            return -code error -errorcode {TACKY tacky::core 1 ARG TOO_LARGE} \
                "send: the element is $n bytes written, over the $maxBytes this stream's server accepts in one element"
        }
    }

    # The phone's lifecycle, as the real conn answers it: 1 when there was a
    # connection to act on, 0 otherwise. Recorded for the test to read back.
    variable suspended 0
    variable resumes 0
    variable netchanged 0
    variable active 1

    method suspend {args} {
        if {!$connected || $suspended} { return 0 }
        set suspended 1
        set mockState suspended
        if {$options(-onsuspended) ne ""} { {*}$options(-onsuspended) }
        return 1
    }

    method resume {args} {
        if {!$suspended} { return 0 }
        set suspended 0
        incr resumes
        set mockState connecting
        return 1
    }

    method network_changed {args} {
        if {!$connected || $suspended} { return 0 }
        incr netchanged
        return 1
    }

    method set_active {on} {
        set active [expr {!!$on}]
    }

    variable online 1
    # As the real one: 1 when the session did something with the word (a
    # live or waiting connection), 0 when it only remembered it.
    method set_online {on} {
        set online [expr {!!$on}]
        return [expr {$connected && !$suspended}]
    }

    # The server's post-auth stream features; a test sets them (roster
    # versioning, pre-approval) before it asks.
    variable mockFeatures {}
    method features {args} { return $mockFeatures }
    method set_features {list} { set mockFeatures $list }
    method csi_supported {args} { return 0 }
    # What Bind 2 enabled inline; a test sets it before firing ready.
    variable mockInline {}
    method inline {args} { return $mockInline }
    method set_inline {list} { set mockInline $list }
    # The old session's room joins the fresh session held back (the real
    # conn's TakeRejoins); a test sets them before firing ready.
    variable mockRejoins {}
    method set_rejoins {nodes} { set mockRejoins $nodes }
    method TakeRejoins {} {
        set r $mockRejoins
        set mockRejoins {}
        return $r
    }

    # Mirrors tacky_connection pull. `tacky observe` calls it, so a widget that
    # observes conn cannot be built against the mock without this.
    method pull {args} {
        if {$options(-emit) eq ""} return
        array set opts $args
        switch -- $opts(-event) {
            <State> {
                {*}$options(-emit) conn <State> -state $mockState
            }
            <ConnError> {
                if {$mockLastError ne ""} {
                    {*}$options(-emit) conn <ConnError> -message $mockLastError
                }
            }
            default {
                return -code error \
                    "conn pull: event $opts(-event) is not pullable"
            }
        }
    }

    # -- Test helpers --

    method feed {stanza} {
        $self Console in $stanza
        try {
            if {$options(-onstanza) ne ""} {
                {*}$options(-onstanza) $stanza
            }
        } finally {
            incr fed
        }
    }

    method fire_state {s} {
        set mockState $s
        # Real conn drops the last error once it reaches connected.
        if {$s eq "connected"} { set mockLastError "" }
        if {$options(-emit) ne ""} {
            {*}$options(-emit) conn <State> -state $s
        }
    }

    method fire_connerror {msg} {
        set mockLastError $msg
        if {$options(-emit) ne ""} {
            {*}$options(-emit) conn <ConnError> -message $msg
        }
    }

    # A fresh bind, as the real conn reports it before ready. The client
    # sends its initial presence at the fresh ready (fire_ready 0), after
    # the <Ready> subscribers, not here (client.tcl InitialPresence).
    method fire_bound {} {
        if {$options(-onbound) ne ""} {
            {*}$options(-onbound)
        }
    }

    # A stream that became ready with no module told (no -onready): what
    # a module that missed its <Ready> sees through connected_since.
    method mark_ready_unheard {} {
        set readyAt [clock milliseconds]
        set mockState connected
    }

    method fire_ready {resumed} {
        set readyAt [clock milliseconds]
        if {!$resumed || !$boundAt} { set boundAt [expr {max($readyAt, $boundAt + 1)}] }
        $self fire_state connected
        if {$options(-onready) ne ""} {
            {*}$options(-onready) $resumed
        }
        if {$::mockconn::OwnPep ne ""} { $self AnswerOwnInfo $::mockconn::OwnPep }
    }

    # Our own server answering the disco#info of our bare JID asked at the
    # ready just fired: a PEP service with $features (tacky_env -own-pep).
    # pubsub publishPrivate waits for this answer to say publish-options.
    method AnswerOwnInfo {features} {
        if {$options(-bound-jid) ne ""} {
            set own [jid bare $options(-bound-jid)]
        } else {
            set own $options(-username)@$options(-host)
        }
        foreach st $written {
            if {[dict get $st tag] ne "iq" || [xsearch $st -get @type] ne "get"
                    || [xsearch $st -get @to] ne $own
                    || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
            set id [xsearch $st -get @id]
            if {[info exists ownAnswered($id)]} continue
            set ownAnswered($id) 1
            $self feed [j iq -type result -id $id -from $own {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category account -type registered
                    j identity -category pubsub -type pep
                    foreach f $features { j feature -var $f }
                }
            }]
        }
    }

    # The session issued or refused a FAST token, as the real conn reports
    # them: the token is kept for the next connect and the callback told.
    method fire_fast_token {token mechanism {expiry ""}} {
        set options(-fast-token) $token
        set options(-fast-token-mechanism) $mechanism
        if {$options(-onfasttoken) ne ""} {
            {*}$options(-onfasttoken) $token $mechanism $expiry
        }
    }
    # The session refused the server's certificate: `report` as the real
    # conn hands it on (host reason sha256 subject issuer not_before
    # not_after detail).
    method fire_certificate_untrusted {report} {
        if {$options(-oncertificate) ne ""} {
            {*}$options(-oncertificate) $report
        }
    }

    # The real conn forgets only the token that died, and hands it on.
    method fire_fast_token_rejected {{condition not-authorized} {token ""}} {
        if {$token eq ""} { set token $options(-fast-token) }
        if {$token eq $options(-fast-token)} {
            set options(-fast-token) ""
            set options(-fast-token-mechanism) ""
        }
        if {$options(-onfasttokenrejected) ne ""} {
            {*}$options(-onfasttokenrejected) $condition $token
        }
    }

    # The server refused the OAuth token: the real conn forgets it and
    # hands the condition on.
    method fire_oauth_token_rejected {{condition not-authorized}} {
        set options(-oauth-token) ""
        if {$options(-onoauthtokenrejected) ne ""} {
            {*}$options(-onoauthtokenrejected) $condition
        }
    }

    method fire_fast_token_used {count} {
        set options(-fast-token-count) $count
        set options(-fast-token-invalidate) 0
        if {$options(-onfasttokenused) ne ""} {
            {*}$options(-onfasttokenused) $options(-fast-token) $count
        }
    }

    # relink 1: the account's only credential, its FAST token, was refused
    # as dead and kept (the real conn's auth_error).
    method fire_autherror {msg {relink 0}} {
        if {$options(-emit) ne ""} {
            {*}$options(-emit) conn <AuthError> -message $msg -relink $relink
        }
        if {$options(-onautherror) ne ""} {
            {*}$options(-onautherror) $msg
        }
    }

    # The session retrying a transport failure by itself, as conn reports
    # it: the error, then the callback the modules settle on.
    method fire_interrupted {msg} {
        set mockLastError $msg
        if {$options(-emit) ne ""} {
            {*}$options(-emit) conn <ConnError> -message $msg
        }
        if {$options(-oninterrupted) ne ""} {
            {*}$options(-oninterrupted) $msg
        }
    }

    # The server acknowledged these stanzas (the real conn's -onacked: the
    # modules', never the host's).
    method fire_acked {stanzas} {
        if {$options(-onacked) ne ""} {
            {*}$options(-onacked) $stanzas
        }
    }

    method fire_disconnect {msg} {
        if {$options(-emit) ne ""} {
            {*}$options(-emit) conn <Disconnected> -message $msg
        }
        if {$options(-ondisconnect) ne ""} {
            {*}$options(-ondisconnect) $msg
        }
    }

    method get_written {} {
        return $written
    }

    method get_closed {} {
        return $closed
    }

    # The stanzas written before close, the rest after
    method get_written_before_close {} {
        if {$closedAt eq ""} { return $written }
        return [lrange $written 0 $closedAt-1]
    }

    method get_suspended {} { return $suspended }
    method get_resumed {} { return $resumes }
    method get_netchanged {} { return $netchanged }
    method get_active {} { return $active }
    method get_online {} { return $online }

    method clear {} {
        set written {}
        set withdrawn {}
    }
}

# Swapping the mock into place is a rename dance with an easy failure mode: a
# half-done swap leaves the real conn shadowed and every later test in the file
# builds against the wrong type. Keeping the pair here — the same shape as
# mockrtc::install/uninstall — gives the six call sites one thing to call.
#
# Idempotent on purpose. The unqualified `rename conn _real_conn` this replaces
# errored outright when a test-local swap nested inside tacky_env's ("command
# already exists"); a second install is now a no-op.
#
# Names are fully qualified because tcltest may run a setup body inside the
# test's own namespace, where `rename mock_conn conn` would install the mock as
# a namespace-local command and leave the real conn in place at global scope.
namespace eval mockconn {
    variable Installed 0
    # The features a fresh ready's own disco#info is answered with at once
    # (mock_conn AnswerOwnInfo); "" leaves it unanswered (tacky_env -own-pep).
    variable OwnPep ""
}

proc mockconn::install {} {
    variable Installed
    if {$Installed} return
    rename ::conn ::conn__real
    rename ::mock_conn ::conn
    set Installed 1
}

proc mockconn::uninstall {} {
    variable Installed
    if {!$Installed} return
    rename ::conn ::mock_conn
    rename ::conn__real ::conn
    set Installed 0
}

# A fake of the mucsub module (ejabberd's MUC/Sub), for the suites that test
# what message, muc and chatlist do with a subscription: tacky_muc asks the
# module through one door (its Mucsub method), and while the fake is on that
# door answers from mockmucsub::State instead of the client's module:
#   rooms   room bare JID -> the nick we subscribed with
#   gone    the OnRoomGone calls, as {room reason} in order
# mockmucsub::install turns it on with no subscription (after the backend
# package is loaded: it redefines a tacky_muc method), uninstall off; the
# door then goes to the client's own module, as it does unfaked.
namespace eval mockmucsub {
    variable Active 0
    variable Defined 0
    variable State {}
}

proc mockmucsub::install {} {
    variable Active
    variable Defined
    variable State
    set State [dict create rooms {} gone {}]
    set Active 1
    if {$Defined} return
    tacky::type::method ::tacky_muc Mucsub {args} {
        if {!$::mockmucsub::Active} { return [$client mucsub {*}$args] }
        mockmucsub::Answer {*}$args
    }
    set Defined 1
}

proc mockmucsub::uninstall {} {
    variable Active
    set Active 0
}

# Subscribe to $room as $nick (or drop the subscription with nick "").
proc mockmucsub::subscribe {room {nick me}} {
    variable State
    if {$nick eq ""} {
        dict unset State rooms $room
    } else {
        dict set State rooms $room $nick
    }
}

# Answer the room's `subscribers` ask with $rows ({jid J nick N events E} ...),
# or with the error $error; 0 when it was never asked.
proc mockmucsub::answer_subscribers {room rows {error ""}} {
    variable State
    if {![dict exists $State asked $room]} { return 0 }
    set a [dict get $State asked $room]
    dict unset State asked $room
    if {$error ne ""} {
        {*}[dict get $a -onerror] $error
    } else {
        {*}[dict get $a -command] $rows
    }
    return 1
}

# The OnRoomGone calls so far.
proc mockmucsub::gone {} {
    variable State
    dict get $State gone
}

proc mockmucsub::Answer {verb args} {
    variable State
    set rooms [dict get $State rooms]
    switch -- $verb {
        subscribed {
            return [dict exists $rooms [jid norm [dict get $args -jid]]]
        }
        nick {
            set room [jid norm [dict get $args -jid]]
            return [expr {[dict exists $rooms $room] ? [dict get $rooms $room] : ""}]
        }
        rooms { return [dict keys $rooms] }
        OnRoomGone {
            dict lappend State gone $args
            return
        }
        subscribers {
            dict set State asked [jid norm [dict get $args -jid]] $args
            return
        }
    }
    error "mock mucsub: no method $verb"
}
