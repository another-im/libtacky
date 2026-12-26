# component.tcl - `tacky::xmpp::component`, an XEP-0114 component host over one
# `tacky::xmpp::session` (README.md beside this file is the contract).
#
# The session does the dial, the SHA-1 handshake, the namespace swap,
# reconnects and the keepalive (-mode component, -ping-to the server). This
# file is what a component adds: the handle and its events, `send` with the
# default `from` and the no-spoofing rule, the iq router (requests and their
# answers matched by id, then checked against the entity asked, with
# timeouts, handlers by type and payload
# namespace, service-unavailable for the rest, the error rule for handlers
# that fail or throw), the addressing check on every inbound request, the
# refusals that stop the redials (a wrong secret; a conflict after three
# redials of its own), and the timers of every file of the package, so that
# destroy leaves none of the handle behind (a stream that is up is closed
# politely, its session kept for the close's grace).
#
# Each handle has an entity (entity.tcl): the object the shared XEP modules
# under tacky/xmpp/ take as `-client`, so a module file serves a client
# and a component alike. The parts beside this file (component-disco.tcl,
# component-bob.tcl, component-adhoc.tcl, upload.tcl, whichever exist) load the modules they wire into the entity from
# their `New H` and give the ensemble its subcommand from their `Cmd H ..`
# (README.md: Calls across files). An iq handler, the host's or a module's,
# fails by the one rule of tacky/xmpp/base/fail.tcl.
#
# Events and request callbacks are queued and delivered from the event loop,
# never from inside the call that caused them, as the session's are.
#
# A handle made with -standby 1 is one instance of several for one domain
# (README.md: Standby and warming up): it says `standby` until the host
# connects it, which the host does on winning the lease (lease.tcl, its own
# package), and goes back to standby when closed, never dialling on its
# own. While a handle is warming (`warming H 1`, or -warming 1 at new) the
# requests its handlers are not marked to answer then get a wait-typed
# resource-constraint, presences are dropped or refused the same way, and
# messages are held up to -warming-hold, delivered once `warming H 0`.

package require tacky::xmpp::session
package require tacky::xmpp
package require tacky::crypto

namespace eval ::tacky::xmpp::component {
    variable N 0
    variable State
    array set State {}
    variable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas
    # The stream errors that refuse the component while its stream is not
    # ready (the handshake): no redial fixes them.
    variable FATAL {not-authorized host-unknown}
    # `conflict` may be the server still holding this component's own old
    # stream (a daemon restarted before the server noticed): retried under
    # -backoff this many times in a row before it is fatal.
    variable CONFLICT_RETRIES 3
    # Sessions whose handle was destroyed while their stream was open: each
    # is closed politely and destroyed once the session's grace for that
    # close is over. S -> the after id.
    variable Retired
    array set Retired {}
    # Options new takes for itself, with their defaults; the session's
    # timing options are passed through as they are.
    variable Defaults {
        -domain "" -secret "" -host "" -port 5347 -command "" -server "" -name ""
        -reconnect 1 -request-timeout 30000 -session-timeout 600000 -max-sessions 1000
        -max-sessions-per-jid 10 -defer-timeout 30000 -standby 0 -warming 0
        -warming-presence drop -warming-hold 0
        -warming-text "The service is starting; try again shortly." -answer-policy ""
        -addressing deliver
    }
    variable PASSED {-connect-timeout -backoff -ping-interval -ack-timeout}
}

namespace eval ::tacky::xmpp::component::api {
    namespace path ::tacky::xmpp::component
}

# -- state -----------------------------------------------------------------------

proc ::tacky::xmpp::component::Get {H key {default ""}} {
    variable State
    if {[dict exists $State($H) $key]} { return [dict get $State($H) $key] }
    return $default
}

proc ::tacky::xmpp::component::Set {H key value} {
    variable State
    dict set State($H) $key $value
}

proc ::tacky::xmpp::component::Dget {H key sub {default ""}} {
    variable State
    if {[dict exists $State($H) $key $sub]} { return [dict get $State($H) $key $sub] }
    return $default
}

proc ::tacky::xmpp::component::Dset {H key sub value} {
    variable State
    dict set State($H) $key $sub $value
}

proc ::tacky::xmpp::component::Dunset {H key sub} {
    variable State
    if {[dict exists $State($H) $key $sub]} { dict unset State($H) $key $sub }
}

proc ::tacky::xmpp::component::Exists {H} {
    variable State
    return [info exists State($H)]
}

proc ::tacky::xmpp::component::Check {H} {
    variable State
    if {![info exists State($H)]} {
        return -code error -level 2 -errorcode {TACKY COMPONENT HANDLE} "no such component: $H"
    }
}

proc ::tacky::xmpp::component::Arg {msg} {
    return -code error -level 2 -errorcode {TACKY COMPONENT ARG} $msg
}

# -- the public commands -----------------------------------------------------------

proc ::tacky::xmpp::component::api::New {args} {
    variable ::tacky::xmpp::component::N
    variable ::tacky::xmpp::component::Defaults
    variable ::tacky::xmpp::component::PASSED
    if {[llength $args] % 2} {
        Arg "wrong # args: should be \"tacky::xmpp::component new -domain D -secret S -host HOST -command CB ?-option value ...?\""
    }
    set o $Defaults
    set passed {}
    foreach {k v} $args {
        if {$k in $PASSED} {
            lappend passed $k $v
        } elseif {[dict exists $Defaults $k]} {
            dict set o $k $v
        } else {
            Arg "unknown option $k"
        }
    }
    foreach k {-domain -secret -host -command} {
        if {[dict get $o $k] eq ""} { Arg "$k is required" }
    }
    set domain [dict get $o -domain]
    if {![IsDomain $domain]} {
        Arg "-domain must be a domain (no local part, resource or query): \"$domain\""
    }
    set server [dict get $o -server]
    if {$server eq ""} {
        set dot [string first . $domain]
        if {$dot < 0} { Arg "-server is required when -domain has no parent" }
        set server [string range $domain [expr {$dot + 1}] end]
    }
    if {![IsDomain $server]} {
        Arg "-server must be a domain: \"$server\""
    }
    set reconnect [dict get $o -reconnect]
    if {![string is boolean -strict $reconnect]} { Arg "-reconnect: expected boolean value but got \"$reconnect\"" }
    set reconnect [expr {$reconnect ? 1 : 0}]
    foreach k {-standby -warming} {
        set v [dict get $o $k]
        if {![string is boolean -strict $v]} { Arg "$k: expected boolean value but got \"$v\"" }
        dict set o $k [expr {$v ? 1 : 0}]
    }
    if {[dict get $o -warming-presence] ni {drop refuse}} {
        Arg "-warming-presence must be drop or refuse, not \"[dict get $o -warming-presence]\""
    }
    if {[dict get $o -addressing] ni {deliver mark drop}} {
        Arg "-addressing must be deliver, mark or drop, not \"[dict get $o -addressing]\""
    }
    set hold [dict get $o -warming-hold]
    if {![string is entier -strict $hold] || $hold < 0} { Arg "-warming-hold: expected a non-negative integer but got \"$hold\"" }
    foreach k {-request-timeout -session-timeout -max-sessions -max-sessions-per-jid -defer-timeout} {
        set v [dict get $o $k]
        if {![string is entier -strict $v]} { Arg "$k: expected integer but got \"$v\"" }
        if {$v < 1} { Arg "$k must be >= 1" }
    }
    set backoff [dict get $::tacky::xmpp::session::Defaults -backoff]
    if {[dict exists $passed -backoff]} { set backoff [dict get $passed -backoff] }
    if {[catch {llength [dict get $o -answer-policy]}]} { Arg "-answer-policy must be a command prefix" }
    set addresses [Addresses [dict get $o -host] [dict get $o -port]]
    lassign [lindex $addresses 0] host port
    if {[llength $addresses] > 1} { lappend passed -addresses $addresses }
    set S [tacky::xmpp::session::open -command [list ::tacky::xmpp::component::OnSession tackycomponent[expr {$N + 1}]]]
    if {[catch {
        tacky::xmpp::session::configure $S -mode component -domain $domain \
            -password [dict get $o -secret] -host $host -port $port \
            -username {} -resource {} -autoreconnect $reconnect -ping-to $server {*}$passed
    } err opts]} {
        tacky::xmpp::session::destroy $S
        return -options [dict replace $opts -level 1] $err
    }
    set H tackycomponent[incr N]
    set ::tacky::xmpp::component::State($H) [dict create \
        cmd [dict get $o -command] session $S domain $domain server $server \
        opts [dict create name [dict get $o -name] reconnect $reconnect \
            request_timeout [dict get $o -request-timeout] \
            session_timeout [dict get $o -session-timeout] \
            max_sessions [dict get $o -max-sessions] \
            max_sessions_per_jid [dict get $o -max-sessions-per-jid] \
            defer_timeout [dict get $o -defer-timeout] backoff $backoff \
            standby [dict get $o -standby] warming_presence [dict get $o -warming-presence] \
            warming_hold $hold warming_text [dict get $o -warming-text] \
            answer_policy [dict get $o -answer-policy] addressing [dict get $o -addressing]] \
        warming [dict get $o -warming] pass {} held {} replay "" wflags {} \
        state [expr {[dict get $o -standby] ? "standby" : "disconnected"}] ready 0 ever_ready 0 fatal 0 conflicts 0 redial "" redial_at "" \
        pending {} routes {} handlers {} timers {} tseq 0 \
        events {} deliver "" current {} entity ""]
    # The entity, then each part's modules on it, in the parts' order (a
    # part's modules may use an earlier part's). A part that fails takes the
    # handle with it: the host gets the error and no half-made component.
    if {[catch {
        Set $H entity \
            [::tacky::xmpp::component::entity::Entity ::tacky::xmpp::component::entity::$H \
                -handle $H -jid $domain]
        foreach part $::tacky::xmpp::component::Parts {
            if {[info commands ::tacky::xmpp::component::${part}::New] ne ""} {
                ::tacky::xmpp::component::${part}::New $H
            }
        }
        # Every entity answers disco#info (XEP-0030), so the responder's routes
        # are there from the start, before any disco call of the host's.
        if {[info commands ::tacky::xmpp::component::disco::EnsureRoutes] ne ""} {
            ::tacky::xmpp::component::disco::EnsureRoutes $H
        }
    } err opts]} {
        catch {Destroy $H}
        return -options [dict replace $opts -level 1] $err
    }
    return $H
}

# The {HOST PORT} pairs of -host, a list of HOST, HOST:PORT or [V6]:PORT;
# PORT is -port where the address names none. An IPv6 literal without
# brackets is all host.
proc ::tacky::xmpp::component::api::Addresses {hosts port} {
    if {[catch {llength $hosts}]} { Arg "-host: expected a list of HOST or HOST:PORT" }
    set out {}
    foreach a $hosts {
        set host $a
        set p $port
        if {[regexp {^\[([^]]+)\](:.*)?$} $a -> host named] || [regexp {^([^:]*)(:[^:]*)$} $a -> host named]} {
            if {$named ne ""} {
                set p [string range $named 1 end]
                if {![string is digit -strict $p]} { Arg "-host: \"$a\" has no usable port" }
            }
        } else {
            set host $a
        }
        if {$host eq ""} { Arg "-host: an address is empty" }
        lappend out [list $host $p]
    }
    return $out
}

# The session's own state, not the module's: a close in the same call stack
# has already ended the session, though its `state` event is still queued.
proc ::tacky::xmpp::component::api::Connect {H} {
    Check $H
    set st [tacky::xmpp::session::status [Get $H session]]
    if {[dict get $st state] in {connecting authenticating binding connected}} return
    CancelRedial $H
    Set $H fatal 0
    Set $H ever_ready 0
    Set $H conflicts 0
    tacky::xmpp::session::connect [Get $H session]
    return
}

# The module says disconnected here and now, not when the session's queued
# `state` event arrives: a connect right after must see it, and a second
# close says nothing.
proc ::tacky::xmpp::component::api::Close {H} {
    Check $H
    set was [Get $H state]
    set wasReady [Get $H ready]
    CancelRedial $H
    tacky::xmpp::session::close [Get $H session]
    Set $H ready 0
    FailPending $H "closed by the host"
    if {$wasReady} { Publish $H <Disconnect> }
    DropHeld $H "closed by the host"
    set rest [expr {[Opt $H standby] ? "standby" : "disconnected"}]
    if {$was ni [list disconnected $rest]} {
        Emit $H [dict create type disconnected reason "closed by the host" condition ""]
    }
    if {$was ne $rest} {
        Set $H state $rest
        Emit $H [dict create type state state $rest]
    }
    return
}

proc ::tacky::xmpp::component::api::Destroy {H} {
    variable ::tacky::xmpp::component::State
    Check $H
    # The parts' own state first (the last part first), then the entity: its
    # modules, the last loaded first, and its timers; then the handle.
    foreach f [lreverse $::tacky::xmpp::component::Parts] {
        if {[info commands ::tacky::xmpp::component::${f}::Destroy] ne ""} {
            catch {::tacky::xmpp::component::${f}::Destroy $H}
        }
    }
    set E [Get $H entity]
    if {$E ne ""} {
        catch {$E destroy}
        Set $H entity ""
    }
    # A stream that is up ends politely, its footer written; the session
    # is kept for the session's own grace for that close, then destroyed.
    set S [Get $H session]
    if {![catch {tacky::xmpp::session::status $S} st] && [dict get $st state] eq "connected"} {
        catch {tacky::xmpp::session::close $S}
        Retire $S
    } else {
        catch {tacky::xmpp::session::destroy $S}
    }
    dict for {tid t} [Get $H timers] { tacky::clock after cancel [lindex $t 0] }
    set d [Get $H deliver]
    if {$d ne ""} { tacky::clock after cancel $d }
    unset State($H)
    return
}

proc ::tacky::xmpp::component::api::Status {H} {
    Check $H
    set st [tacky::xmpp::session::status [Get $H session]]
    set sessions 0
    if {[info commands ::tacky::xmpp::component::adhoc::Count] ne ""} {
        catch {set sessions [::tacky::xmpp::component::adhoc::Count $H]}
    }
    return [dict create \
        state [Get $H state] \
        connected [dict get $st connected] \
        ready [Get $H ready] \
        domain [Get $H domain] \
        server [Get $H server] \
        attempt [dict get $st attempt] \
        retry_in_ms [RetryIn $H [dict get $st retry_in_ms]] \
        last_error [dict get $st last_error] \
        link [dict get $st link] \
        address [dict get $st address] \
        pending [dict get $st pending] \
        requests [dict size [Get $H pending]] \
        sessions $sessions \
        standby [Opt $H standby] \
        warming [Get $H warming] \
        held [llength [Get $H held]]]
}

proc ::tacky::xmpp::component::api::Send {H node args} {
    Check $H
    set queue 1
    foreach {k v} $args {
        if {$k ne "-queue"} { Arg "unknown option $k" }
        if {![string is boolean -strict $v]} { Arg "-queue: expected boolean value but got \"$v\"" }
        set queue [expr {$v ? 1 : 0}]
    }
    if {!$queue} { return [::tacky::xmpp::component::Send $H $node 0] }
    ::tacky::xmpp::component::Send $H $node
    return
}

proc ::tacky::xmpp::component::api::Request {H node args} {
    Check $H
    if {[llength $args] % 2} { Arg "wrong # args: should be \"request H NODE -command CB ?-timeout MS?\"" }
    set cb ""
    set ms [Opt $H request_timeout]
    foreach {k v} $args {
        switch -- $k {
            -command { set cb $v }
            -timeout {
                if {![string is entier -strict $v] || $v < 1} { Arg "-timeout: expected a positive integer but got \"$v\"" }
                set ms $v
            }
            default { Arg "unknown option $k" }
        }
    }
    if {$cb eq ""} { Arg "-command is required" }
    CheckNode $node
    if {[dict get $node tag] ne "iq"} { Arg "request: NODE must be an iq" }
    set type [Attr $node type]
    if {$type ni {get set}} { Arg "request: an iq of type get or set, not \"$type\"" }
    set to [Attr $node to]
    if {$to eq ""} { Arg "a stanza without `to` is refused (the servers answer it with an error)" }
    if {![jid valid $to] || [catch {jid compared $to} want]} { Arg "request: `to` is not a JID: \"$to\"" }
    set id [Attr $node id]
    if {$id eq ""} {
        set id [binary encode hex [tacky::crypto::random 16]]
        dict set node attrs id $id
    }
    if {[dict exists [Get $H pending] $id]} { Arg "request: id \"$id\" is already pending" }
    tailcall ::tacky::xmpp::component::Request $H $node $cb $ms
}

proc ::tacky::xmpp::component::api::Reply {H request {payload ""}} {
    Check $H
    ::tacky::xmpp::component::Reply $H $request $payload
    return
}

proc ::tacky::xmpp::component::api::Error {H request condition args} {
    Check $H
    ::tacky::xmpp::component::Error $H $request $condition {*}$args
    return
}

proc ::tacky::xmpp::component::api::Handle {H kind args} {
    Check $H
    switch -- $kind {
        iq {
            set n [llength $args]
            if {$n != 3 && ($n != 5 || [lindex $args 3] ne "-while-warming")} {
                Arg "wrong # args: should be \"handle H iq get|set NS CMD ?-while-warming 1?\""
            }
            set ww 0
            if {$n == 5} {
                set ww [lindex $args 4]
                if {![string is boolean -strict $ww]} { Arg "-while-warming: expected boolean value but got \"$ww\"" }
                set ww [expr {$ww ? 1 : 0}]
            }
            Route $H iq {*}[lrange $args 0 2]
            WhileWarming $H [lindex $args 0] [lindex $args 1] $ww
        }
        message - presence {
            if {[llength $args] != 1} { Arg "wrong # args: should be \"handle H $kind CMD\"" }
            set cmd [lindex $args 0]
            if {$cmd eq ""} {
                Dunset $H handlers $kind
            } else {
                Dset $H handlers $kind $cmd
            }
        }
        default { Arg "handle: expected iq, message or presence, got \"$kind\"" }
    }
    return
}

# The command prefix `handle` was given for this, or the package registered:
# "" for none. Called as the router calls it, {*}CMD H NODE.
proc ::tacky::xmpp::component::api::Handler {H kind args} {
    Check $H
    switch -- $kind {
        iq {
            if {[llength $args] != 2} { Arg "wrong # args: should be \"handler H iq get|set NS\"" }
            return [Dget $H routes [list iq {*}$args]]
        }
        message - presence {
            if {[llength $args]} { Arg "wrong # args: should be \"handler H $kind\"" }
            return [Dget $H handlers $kind]
        }
        default { Arg "handler: expected iq, message or presence, got \"$kind\"" }
    }
}

proc ::tacky::xmpp::component::api::Unhandle {H kind args} {
    Check $H
    switch -- $kind {
        iq {
            if {[llength $args] != 2} { Arg "wrong # args: should be \"unhandle H iq get|set NS\"" }
            Unroute $H iq {*}$args
            WhileWarming $H {*}$args 0
        }
        message - presence {
            if {[llength $args]} { Arg "wrong # args: should be \"unhandle H $kind\"" }
            Dunset $H handlers $kind
        }
        default { Arg "unhandle: expected iq, message or presence, got \"$kind\"" }
    }
    return
}

# While warming the requests no handler takes then are answered wait,
# presences dropped or refused, messages held (README: Warming up).
proc ::tacky::xmpp::component::api::Warming {H args} {
    Check $H
    if {![llength $args]} { return [Get $H warming] }
    set on [lindex $args 0]
    if {![string is boolean -strict $on]} { Arg "warming: expected boolean value but got \"$on\"" }
    set on [expr {$on ? 1 : 0}]
    set rest [lrange $args 1 end]
    if {[llength $rest] % 2} { Arg "wrong # args: should be \"warming H ?BOOL? ?-pass {NS ..}?\"" }
    foreach {k v} $rest {
        switch -- $k {
            -pass {
                if {[catch {llength $v}]} { Arg "-pass: expected a list of namespaces" }
                Set $H pass $v
            }
            default { Arg "unknown option $k" }
        }
    }
    set was [Get $H warming]
    Set $H warming $on
    if {$was && !$on && [llength [Get $H held]] && [Get $H replay] eq ""} {
        Set $H replay [After $H 0 [list ::tacky::xmpp::component::Replay $H]]
    }
    return $on
}

proc ::tacky::xmpp::component::api::Fail {condition args} {
    tailcall ::tacky::xmpp::component::Fail $condition {*}$args
}

# `tacky::xmpp::component PART H ..`: the part's Cmd.
proc ::tacky::xmpp::component::api::Part {part H args} {
    Check $H
    tailcall ::tacky::xmpp::component::${part}::Cmd $H {*}$args
}

# -- the cross-file calls (README: Calls across files) ------------------------------

proc ::tacky::xmpp::component::Domain {H} { return [Get $H domain] }
proc ::tacky::xmpp::component::Server {H} { return [Get $H server] }
proc ::tacky::xmpp::component::Opt {H key} { return [dict get [Get $H opts] $key] }

# The prepared bare JID, "" for nothing or something that is not a JID.
proc ::tacky::xmpp::component::Bare {j} {
    if {$j eq "" || ![jid valid $j]} { return "" }
    if {[catch {jid compared [jid bare $j]} bare]} { return "" }
    return $bare
}

proc ::tacky::xmpp::component::Log {H level text} {
    Emit $H [dict create type log level $level text $text]
}

# The handle's entity (entity.tcl): the `-client` of its modules.
proc ::tacky::xmpp::component::Entity {H} { return [Get $H entity] }

# The module NAME of tacky/xmpp/ on the handle's entity, made with
# -client the entity and OPTS the first time (a part's New calls this);
# returns the module's command.
proc ::tacky::xmpp::component::LoadModule {H name args} {
    tailcall [Get $H entity] load $name {*}$args
}

# A bus event of the entity's (<Ready>, <Disconnect>, <Message>, <Presence>).
proc ::tacky::xmpp::component::Publish {H event args} {
    set E [Get $H entity]
    if {$E ne ""} { $E Publish $event {*}$args }
}

# Send the iq get or set NODE, which has its `to` and `id`, and call {*}CB
# RESULT with its answer (README: request); MS 0 waits for ever.
proc ::tacky::xmpp::component::Request {H node cb ms} {
    set id [Attr $node id]
    set want [jid compared [Attr $node to]]
    Send $H $node
    set server [expr {$want eq [jid compared [Get $H server]]}]
    set timer ""
    if {$ms > 0} {
        set timer [After $H $ms [list ::tacky::xmpp::component::Timeout $H $id $ms]]
    }
    Dset $H pending $id [dict create to $want server $server cmd $cb timer $timer]
    return $id
}

proc ::tacky::xmpp::component::Route {H kind type ns cmd} {
    if {$kind ne "iq"} { Arg "handle: only iq is routed by namespace" }
    if {$type ni {get set}} { Arg "handle: iq type must be get or set, got \"$type\"" }
    if {$ns eq ""} { Arg "handle: a namespace is required" }
    if {[catch {llength $cmd} n] || $n == 0} { Arg "handle: a command prefix is required" }
    Dset $H routes [list iq $type $ns] $cmd
}

proc ::tacky::xmpp::component::Unroute {H kind type ns} {
    Dunset $H routes [list $kind $type $ns]
}

# Whether the handler of iq TYPE NS answers while the handle warms up.
proc ::tacky::xmpp::component::WhileWarming {H type ns on} {
    if {$on} {
        Dset $H wflags [list $type $ns] 1
    } else {
        Dunset $H wflags [list $type $ns]
    }
}

# -- warming up ----------------------------------------------------------------------

# The messages held while warming, delivered in order once it is over (one
# that arrives warming again stays held).
proc ::tacky::xmpp::component::Replay {H} {
    Set $H replay ""
    while {[Exists $H] && ![Get $H warming]} {
        set q [Get $H held]
        if {![llength $q]} return
        Set $H held [lrange $q 1 end]
        Inbound $H [lindex $q 0]
    }
}

proc ::tacky::xmpp::component::DropHeld {H why} {
    set n [llength [Get $H held]]
    if {!$n} return
    Set $H held {}
    Log $H info "$n message(s) held while warming up dropped: $why"
}

# A stanza that came while warming: 1 when it was dealt with here.
proc ::tacky::xmpp::component::Warm {H node} {
    if {![Get $H warming]} { return 0 }
    switch -- [dict get $node tag] {
        message {
            set held [Get $H held]
            if {[llength $held] >= [Opt $H warming_hold]} {
                if {[Opt $H warming_hold] > 0} {
                    Log $H warn "a message from \"[Attr $node from]\" while warming up was dropped: [llength $held] held already"
                }
                return 1
            }
            unset held
            # appended in place: a copy of what is held per message held
            # was O(n^2) up to -warming-hold
            dict lappend ::tacky::xmpp::component::State($H) held $node
            return 1
        }
        presence {
            if {[Opt $H warming_presence] eq "refuse" && [Attr $node type] eq ""
                    && [Attr $node from] ne "" && [Ours $H [Attr $node to]]} {
                WaitPresence $H $node
            }
            return 1
        }
    }
    return 0
}

# The presence error, type wait, that answers an available presence while
# warming: a MUC join's error (XEP-0045 7.2.6's shape), which a client
# takes as passing and tries again.
proc ::tacky::xmpp::component::WaitPresence {H node} {
    variable ::tacky::xmpp::component::NS_STANZAS
    set kids [list [dict create tag resource-constraint ns $NS_STANZAS attrs {} body {} tail {} children {}]]
    set text [Opt $H warming_text]
    if {$text ne ""} {
        lappend kids [dict create tag text ns $NS_STANZAS attrs {} body $text tail {} children {}]
    }
    set attrs [dict create type error from [Attr $node to] to [Attr $node from]]
    if {[Attr $node id] ne ""} { dict set attrs id [Attr $node id] }
    set x [dict create tag x ns http://jabber.org/protocol/muc attrs {} body {} tail {} children {}]
    set err [dict create tag error ns {} attrs [dict create type wait] body {} tail {} children $kids]
    Send $H [dict create tag presence ns {} attrs $attrs body {} tail {} children [list $x $err]]
}

# One timer, owned by the handle: destroy cancels whatever is left.
proc ::tacky::xmpp::component::After {H ms cmd} {
    set n [dict get [dict incr ::tacky::xmpp::component::State($H) tseq] tseq]
    set tid $H.t$n
    set aid [tacky::clock after $ms [list ::tacky::xmpp::component::Fire $H $tid]]
    Dset $H timers $tid [list $aid $cmd]
    return $tid
}

proc ::tacky::xmpp::component::Cancel {H tid} {
    if {![Exists $H]} return
    set t [Dget $H timers $tid]
    if {$t eq ""} return
    tacky::clock after cancel [lindex $t 0]
    Dunset $H timers $tid
}

proc ::tacky::xmpp::component::Fire {H tid} {
    if {![Exists $H]} return
    set t [Dget $H timers $tid]
    if {$t eq ""} return
    Dunset $H timers $tid
    if {[catch {{*}[lindex $t 1]} msg]} {
        if {[Exists $H]} { Log $H error "a timer of the component failed: $msg" }
    }
}

# -- the conflict's redial, and the retired sessions -------------------------------

proc ::tacky::xmpp::component::CancelRedial {H} {
    set r [Get $H redial]
    if {$r ne ""} { Cancel $H $r }
    Set $H redial ""
    Set $H redial_at ""
}

proc ::tacky::xmpp::component::Redial {H} {
    Set $H redial ""
    Set $H redial_at ""
    if {[Get $H fatal]} return
    tacky::xmpp::session::connect [Get $H session]
}

# status's retry_in_ms: the conflict's redial when one waits, else the
# session's.
proc ::tacky::xmpp::component::RetryIn {H session} {
    set at [Get $H redial_at]
    if {$at eq ""} { return $session }
    return [expr {max(0, $at - [tacky::clock milliseconds])}]
}

proc ::tacky::xmpp::component::Retire {S} {
    variable ::tacky::xmpp::component::Retired
    set grace 3000
    if {[info exists ::tacky::xmpp::session::stream::DYING_MS]} {
        set grace $::tacky::xmpp::session::stream::DYING_MS
    }
    set Retired($S) [tacky::clock after $grace [list ::tacky::xmpp::component::Reap $S]]
}

proc ::tacky::xmpp::component::Reap {S} {
    variable ::tacky::xmpp::component::Retired
    unset -nocomplain Retired($S)
    catch {tacky::xmpp::session::destroy $S}
}

# -- events ------------------------------------------------------------------------

proc ::tacky::xmpp::component::Emit {H ev} {
    Queue $H [list ev $ev]
}

# A request's callback, delivered in order with the events.
proc ::tacky::xmpp::component::Call {H cmd result} {
    Queue $H [list call $cmd $result]
}

proc ::tacky::xmpp::component::Queue {H item} {
    dict lappend ::tacky::xmpp::component::State($H) events $item
    if {[Get $H deliver] eq ""} {
        Set $H deliver [tacky::clock after 0 [list ::tacky::xmpp::component::Deliver $H]]
    }
}

# The queue is read through a cursor (ehead), not popped: a pop
# (`lrange $q 1 end`) held the queue's storage while the item was
# delivered, so every event a handler queued meanwhile copied all the rest
# of it, O(n^2) over a burst. The read part goes once it is half the
# queue. A delivery nested in a handler (one that enters the event loop)
# carries on from the same cursor, in order.
proc ::tacky::xmpp::component::Deliver {H} {
    if {![Exists $H]} return
    Set $H deliver ""
    while {[Exists $H]} {
        set i [Get $H ehead 0]
        if {$i >= [llength [Get $H events]]} {
            Set $H events {}
            Set $H ehead 0
            return
        }
        set item [lindex [Get $H events] $i]
        incr i
        if {$i >= 64 && 2 * $i >= [llength [Get $H events]]} {
            Set $H events [lrange [Get $H events] $i end]
            set i 0
        }
        Set $H ehead $i
        lassign $item kind a b
        if {$kind eq "ev"} {
            set code [catch {{*}[Get $H cmd] $H $a} msg opts]
        } else {
            set code [catch {{*}$a $b} msg opts]
        }
        if {$code == 1} { Bgerror $msg $opts }
    }
}

proc ::tacky::xmpp::component::Bgerror {msg opts} {
    catch {{*}[interp bgerror {}] $msg $opts}
}

# -- the session's events ------------------------------------------------------------

proc ::tacky::xmpp::component::OnSession {H S ev} {
    if {![Exists $H] || [Get $H session] ne $S} return
    switch -- [dict get $ev type] {
        state {
            set word [dict get $ev state]
            switch -- $word {
                connecting - authenticating - binding { set word connecting }
                connected {}
                waiting - offline { set word waiting }
                default {
                    # A conflict's redial waits under -backoff (Ended); a
                    # standby handle at rest is standby, unless refused.
                    if {[Get $H redial] ne ""} {
                        set word waiting
                    } elseif {[Opt $H standby] && ![Get $H fatal]} {
                        set word standby
                    } else {
                        set word disconnected
                    }
                }
            }
            if {$word ne [Get $H state]} {
                Set $H state $word
                Emit $H [dict create type state state $word]
            }
        }
        ready {
            Set $H ready 1
            Set $H ever_ready 1
            Set $H fatal 0
            Set $H conflicts 0
            Emit $H [dict create type ready domain [Get $H domain]]
            Publish $H <Ready>
        }
        stanza { Inbound $H [dict get $ev node] }
        conn_error - disconnected - auth_error { Ended $H $ev }
        log {
            set level [dict get $ev level]
            switch -- $level {
                error - info - debug {}
                warn - warning { set level warn }
                default { set level debug }
            }
            Emit $H [dict create type log level $level text [dict get $ev text]]
        }
    }
}

# The stream ended: a refusal of the component stops here, a conflict is
# redialled here under -backoff (the session stops at one) a few times in a
# row first, anything else is the session's to retry (or not, under
# -reconnect 0).
proc ::tacky::xmpp::component::Ended {H ev} {
    variable ::tacky::xmpp::component::FATAL
    variable ::tacky::xmpp::component::CONFLICT_RETRIES
    set kind [dict get $ev type]
    set reason [dict get $ev reason]
    set cond [dict get $ev condition]
    set wasReady [Get $H ready]
    Set $H ready 0
    if {$wasReady} { Publish $H <Disconnect> }
    if {[Get $H fatal]} return
    set conflict [expr {$kind eq "auth_error" || $cond eq "conflict"}]
    if {$conflict && [Opt $H reconnect] && [Get $H conflicts] < $CONFLICT_RETRIES} {
        set n [dict get [dict incr ::tacky::xmpp::component::State($H) conflicts] conflicts]
        set backoff [Opt $H backoff]
        set delay [lindex $backoff [expr {min($n, [llength $backoff]) - 1}]]
        if {$delay eq ""} { set delay 5000 }
        FailPending $H $reason
        CancelRedial $H
        Set $H redial [After $H $delay [list ::tacky::xmpp::component::Redial $H]]
        Set $H redial_at [expr {[tacky::clock milliseconds] + $delay}]
        Emit $H [dict create type error reason $reason condition $cond retry_in_ms $delay fatal 0]
        return
    }
    set fatal [expr {$conflict
        || (!$wasReady && $cond in $FATAL)
        || ($cond eq "improper-addressing" && ![Get $H ever_ready])}]
    FailPending $H $reason
    if {$fatal} {
        Set $H fatal 1
        catch {tacky::xmpp::session::close [Get $H session]}
        Emit $H [dict create type error reason $reason condition $cond retry_in_ms "" fatal 1]
        Emit $H [dict create type disconnected reason $reason condition $cond]
        # The close drops the session's queued `state` events: say it here.
        if {[Get $H state] ne "disconnected"} {
            Set $H state disconnected
            Emit $H [dict create type state state disconnected]
        }
        return
    }
    if {$kind eq "conn_error"} {
        Emit $H [dict create type error reason $reason condition $cond \
            retry_in_ms [dict get $ev retry_in_ms] fatal 0]
    } else {
        Emit $H [dict create type disconnected reason $reason condition $cond]
    }
}

# Every request waiting for an answer is answered `disconnected`.
proc ::tacky::xmpp::component::FailPending {H reason} {
    set pending [Get $H pending]
    Set $H pending {}
    dict for {id p} $pending {
        Cancel $H [dict get $p timer]
        Call $H [dict get $p cmd] [dict create ok 0 condition disconnected type cancel \
            text $reason node ""]
    }
}

proc ::tacky::xmpp::component::Timeout {H id ms} {
    set p [Dget $H pending $id]
    if {$p eq ""} return
    Dunset $H pending $id
    Call $H [dict get $p cmd] [dict create ok 0 condition timeout type wait \
        text "no answer in $ms ms" node ""]
}

# -- inbound -------------------------------------------------------------------------

proc ::tacky::xmpp::component::Attr {node name} {
    if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
    return ""
}

proc ::tacky::xmpp::component::Inbound {H node} {
    set tag [dict get $node tag]
    switch -- $tag {
        iq {
            set type [Attr $node type]
            switch -- $type {
                get - set { Incoming $H $node $type }
                result - error { Answer $H $node $type }
                default {
                    Log $H debug "an iq with type \"$type\" from \"[Attr $node from]\" was dropped"
                }
            }
        }
        message - presence {
            if {[Opt $H addressing] ne "deliver" && ![Addressed $H [Attr $node to]]} {
                if {[Opt $H addressing] eq "drop"} {
                    Log $H debug "a $tag from \"[Attr $node from]\" to \"[Attr $node to]\" is not\
                        addressed to [Get $H domain]: dropped"
                    return
                }
                dict set node misaddressed 1
            }
            if {[Warm $H $node]} return
            set cmd [Dget $H handlers $tag]
            if {$cmd eq ""} {
                Publish $H [expr {$tag eq "message" ? "<Message>" : "<Presence>"}] $node
                if {![Exists $H]} return
                Emit $H [dict create type $tag node $node]
                return
            }
            if {[catch {{*}$cmd $H $node} msg]} {
                if {[Exists $H]} { Log $H error "the $tag handler failed: $msg" }
            }
        }
        default {
            Log $H debug "a <$tag/> from the server was dropped"
        }
    }
}

# Whether TO is D, or local@D, with or without a resource.
proc ::tacky::xmpp::component::Addressed {H to} {
    if {$to eq "" || ![jid valid $to] || [jid query $to] ne ""} { return 0 }
    if {[catch {jid compared [jid domain $to]} dom]} { return 0 }
    return [expr {$dom eq [jid compared [Get $H domain]]}]
}

# An iq get or set: the addressing check, then the handler table.
proc ::tacky::xmpp::component::Incoming {H node type} {
    set to [Attr $node to]
    set from [Attr $node from]
    if {![Addressed $H $to]} {
        Log $H warn "an iq $type from \"$from\" to \"$to\" is not addressed to\
            [Get $H domain]: answered bad-request"
        Error $H $node bad-request
        return
    }
    set kids [dict get $node children]
    if {[llength $kids] != 1} {
        Error $H $node bad-request
        return
    }
    set ns [dict get [lindex $kids 0] ns]
    set cmd [Dget $H routes [list iq $type $ns]]
    if {$cmd eq ""} {
        Error $H $node service-unavailable
        return
    }
    if {[Get $H warming] && ![Dget $H wflags [list $type $ns] 0] && $ns ni [Get $H pass]} {
        Error $H $node resource-constraint -type wait -text [Opt $H warming_text]
        return
    }
    set saved [Get $H current]
    Set $H current [dict create key [list $from [Attr $node id]] answered 0]
    set code [catch {{*}$cmd $H $node} msg opts]
    if {![Exists $H]} return
    set answered [Dget $H current answered 0]
    Set $H current $saved
    if {$code != 1} return
    set ec [dict get $opts -errorcode]
    # The rule of tacky/xmpp/base/fail.tcl; TACKY COMPONENT FAIL is its name
    # before 2026-10-07, still read.
    if {[lrange $ec 0 2] in {{TACKY XMPP FAIL} {TACKY COMPONENT FAIL}}} {
        if {$answered} return
        lassign [lrange $ec 3 end] cond etype text app uri
        if {$cond ni {gone redirect}} { set uri "" }
        if {[catch {Error $H $node $cond -type $etype -text $text -app $app -uri $uri} err]} {
            Log $H error "the handler for iq $type $ns failed with an unusable condition: $err"
            Error $H $node internal-server-error
        }
        return
    }
    Log $H error "the handler for iq $type $ns failed: $msg"
    if {!$answered} { Error $H $node internal-server-error }
}

# An iq result or error: the answer to a pending request, if it is from the
# entity asked.
proc ::tacky::xmpp::component::Answer {H node type} {
    set id [Attr $node id]
    set from [Attr $node from]
    set p [Dget $H pending $id]
    if {$id eq "" || $p eq ""} {
        Log $H debug "an iq $type from \"$from\" answers nothing pending (id \"$id\"): dropped"
        return
    }
    set got ""
    if {$from ne "" && ([catch {jid compared $from} got] || ![jid valid $from])} {
        set got "\0"
    }
    set ok [expr {$from ne "" && $got eq [dict get $p to]}]
    if {!$ok && [dict get $p server]} {
        set ok [expr {$from eq "" || $got eq [jid compared [Get $H server]]}]
    }
    if {!$ok} {
        Log $H debug "an iq $type with id \"$id\" from \"$from\" is not from the entity asked: ignored"
        return
    }
    Dunset $H pending $id
    Cancel $H [dict get $p timer]
    if {$type eq "result"} {
        Call $H [dict get $p cmd] [dict create ok 1 node $node]
        return
    }
    lassign [ErrorOf $node] cond etype text
    Call $H [dict get $p cmd] [dict create ok 0 condition $cond type $etype text $text node $node]
}

# The condition, type and text of an iq error.
proc ::tacky::xmpp::component::ErrorOf {node} {
    variable ::tacky::xmpp::component::NS_STANZAS
    set cond undefined-condition
    set type ""
    set text ""
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "error"} continue
        set type [Attr $c type]
        set found 0
        foreach k [dict get $c children] {
            if {[dict get $k ns] ne $NS_STANZAS} continue
            if {[dict get $k tag] eq "text"} {
                set text [dict get $k body]
            } elseif {!$found} {
                set cond [dict get $k tag]
                set found 1
            }
        }
        break
    }
    return [list $cond $type $text]
}

# -- outbound ------------------------------------------------------------------------

proc ::tacky::xmpp::component::IsDomain {d} {
    if {$d eq "" || ![jid valid $d]} { return 0 }
    jid explode $d e
    return [expr {$e(username) eq "" && $e(resource) eq "" && $e(query) eq ""}]
}

proc ::tacky::xmpp::component::CheckNode {node} {
    if {[catch {dict size $node}] || ![dict exists $node tag]} {
        Arg "NODE is not a node dict"
    }
    if {[dict get $node tag] ni {message presence iq}} {
        Arg "NODE must be a message, presence or iq, not <[dict get $node tag]/>"
    }
}

# Whether FROM is one this component may send as: D or local@D, with or
# without a resource.
proc ::tacky::xmpp::component::Ours {H from} {
    return [Addressed $H $from]
}

# With QUEUE 0: 1 when the stanza went to a ready stream, else 0 and it is
# gone (README: Public commands).
proc ::tacky::xmpp::component::Send {H node {queue 1}} {
    CheckNode $node
    foreach k {ns attrs body tail children} {
        if {![dict exists $node $k]} { dict set node $k {} }
    }
    if {[Attr $node to] eq ""} {
        Arg "a stanza without `to` is refused (the servers answer it with an error)"
    }
    set from [Attr $node from]
    if {$from eq ""} {
        dict set node attrs from [Get $H domain]
    } elseif {![Ours $H $from]} {
        Arg "a component sends as [Get $H domain] or a JID at it, not as \"$from\""
    }
    if {!$queue} { return [tacky::xmpp::session::send [Get $H session] $node 0] }
    tacky::xmpp::session::send [Get $H session] $node
}

proc ::tacky::xmpp::component::CheckRequest {request} {
    if {[catch {dict size $request}] || ![dict exists $request tag]
        || [dict get $request tag] ne "iq" || [Attr $request type] ni {get set}} {
        Arg "REQUEST must be an inbound iq get or set"
    }
}

# Where an answer to REQUEST goes and whom it is from: back to its sender
# (the server, when it named none), from the address it was sent to (D,
# when that is not ours).
proc ::tacky::xmpp::component::AnswerAttrs {H request type} {
    set to [Attr $request from]
    if {$to eq ""} { set to [Get $H server] }
    set from [Attr $request to]
    if {![Ours $H $from]} { set from [Get $H domain] }
    return [dict create type $type id [Attr $request id] to $to from $from]
}

proc ::tacky::xmpp::component::Answered {H request} {
    set cur [Get $H current]
    if {$cur ne "" && [dict get $cur key] eq [list [Attr $request from] [Attr $request id]]} {
        Dset $H current answered 1
    }
}

proc ::tacky::xmpp::component::Reply {H request {payload ""}} {
    Respond $H $request result $payload
}

# The answer of TYPE (result or error) to REQUEST with PAYLOAD, a node or
# "" (for an error, the <error/> node; "" is undefined-condition).
proc ::tacky::xmpp::component::Respond {H request type payload} {
    CheckRequest $request
    if {$type eq "error" && $payload eq ""} {
        set payload [::tacky::xmpp::fail::error_node undefined-condition]
    }
    set kids {}
    if {$payload ne ""} {
        if {[catch {dict size $payload}] || ![dict exists $payload tag]} {
            Arg "reply: PAYLOAD must be a node dict or \"\""
        }
        foreach k {ns attrs body tail children} {
            if {![dict exists $payload $k]} { dict set payload $k {} }
        }
        set kids [list $payload]
    }
    set node [dict create tag iq ns {} body {} tail {} \
        attrs [AnswerAttrs $H $request $type] children $kids]
    Answered $H $request
    Send $H $node
}

proc ::tacky::xmpp::component::ErrorArgs {condition args} {
    # RFC 6120 8.3.3's conditions and their types (fail.tcl).
    variable ::tacky::xmpp::fail::Conditions
    variable ::tacky::xmpp::fail::Types
    if {![dict exists $Conditions $condition]} {
        Arg "\"$condition\" is not a stanza error condition (RFC 6120 8.3.3)"
    }
    if {[llength $args] % 2} { Arg "wrong # args: should be \"CONDITION ?-type T? ?-text T? ?-app NODE? ?-uri U?\"" }
    set type ""
    set text ""
    set app ""
    set uri ""
    foreach {k v} $args {
        switch -- $k {
            -type { set type $v }
            -text { set text $v }
            -app  { set app $v }
            -uri  { set uri $v }
            default { Arg "unknown option $k" }
        }
    }
    if {$type eq ""} { set type [dict get $Conditions $condition] }
    if {$type ni $Types} { Arg "-type must be one of [join $Types {, }], not \"$type\"" }
    if {$app ne "" && ([catch {dict size $app}] || ![dict exists $app tag])} {
        Arg "-app must be a node dict"
    }
    if {$uri ne "" && $condition ni {gone redirect}} { Arg "-uri is for gone and redirect, not $condition" }
    if {[catch {::tacky::xmpp::fail::Address $uri} uri]} { Arg $uri }
    return [list $type $text $app $uri]
}

proc ::tacky::xmpp::component::Error {H request condition args} {
    variable ::tacky::xmpp::component::NS_STANZAS
    CheckRequest $request
    lassign [ErrorArgs $condition {*}$args] type text app uri
    set kids [list [dict create tag $condition ns $NS_STANZAS attrs {} body $uri tail {} children {}]]
    if {$text ne ""} {
        lappend kids [dict create tag text ns $NS_STANZAS attrs {} body $text tail {} children {}]
    }
    if {$app ne ""} {
        foreach k {ns attrs body tail children} {
            if {![dict exists $app $k]} { dict set app $k {} }
        }
        lappend kids $app
    }
    set err [dict create tag error ns {} attrs [dict create type $type] body {} tail {} children $kids]
    set node [dict create tag iq ns {} body {} tail {} \
        attrs [AnswerAttrs $H $request error] children [list $err]]
    Answered $H $request
    Send $H $node
}

# Raised from a handler: the dispatcher answers with this iq error. The code
# is ::tacky::xmpp::fail's (tacky/xmpp/base/fail.tcl), the arguments checked here
# so that a bad one stays a TACKY COMPONENT ARG.
proc ::tacky::xmpp::component::Fail {condition args} {
    lassign [ErrorArgs $condition {*}$args] type text app uri
    return -code error -errorcode [list TACKY XMPP FAIL $condition $type $text $app {*}[if {$uri ne ""} {list $uri}]] \
        "refused: $condition[expr {$text eq "" ? "" : " ($text)"}]"
}

# -- the ensemble, and the responders ---------------------------------------------------

# The entity, then the parts that exist, in the order their New runs: a
# part's modules may use an earlier part's (adhoc announces through disco and
# writes bob's data).
namespace eval ::tacky::xmpp::component {
    variable Parts {}
}
apply {{dir} {
    uplevel #0 [list source [file join $dir entity.tcl]]
    foreach {f file} {disco component-disco bob component-bob adhoc component-adhoc upload upload} {
        set path [file join $dir $file.tcl]
        if {[file exists $path]} {
            uplevel #0 [list source $path]
            lappend ::tacky::xmpp::component::Parts $f
        }
    }
}} [file dirname [file normalize [info script]]]

apply {{} {
    set map {
        new ::tacky::xmpp::component::api::New
        connect ::tacky::xmpp::component::api::Connect
        close ::tacky::xmpp::component::api::Close
        destroy ::tacky::xmpp::component::api::Destroy
        status ::tacky::xmpp::component::api::Status
        send ::tacky::xmpp::component::api::Send
        request ::tacky::xmpp::component::api::Request
        reply ::tacky::xmpp::component::api::Reply
        error ::tacky::xmpp::component::api::Error
        handle ::tacky::xmpp::component::api::Handle
        unhandle ::tacky::xmpp::component::api::Unhandle
        handler ::tacky::xmpp::component::api::Handler
        fail ::tacky::xmpp::component::api::Fail
        warming ::tacky::xmpp::component::api::Warming
    }
    foreach part $::tacky::xmpp::component::Parts {
        if {[info commands ::tacky::xmpp::component::${part}::Cmd] ne ""} {
            dict set map $part [list ::tacky::xmpp::component::api::Part $part]
        }
    }
    namespace eval ::tacky::xmpp::component [list namespace ensemble create \
        -command ::tacky::xmpp::component -map $map]
}}

package provide tacky::xmpp::component 0.1
