# session.tcl - `::tacky::xmpp::session`, one XMPP account across connections.
#
# This is the seam connection.tcl's conn and bareconn talk to (see the
# README beside this file for the commands and the event dicts, and
# connection.tcl's header for what each means to a host). The
# session is Tcl, over one tacky::core::stream per connection, and this file is
# its spine: the handle and its state, the commands, the pending queue, the
# moment a stream becomes Ready, the end of a connection split into a
# transport failure and an authentication one, `status`, and the delivery
# of events.
#
# Events are queued and delivered from the event loop, never from inside
# the call that caused them, as the Rust session's were: a host's callback
# may call back into the session (a stanza handler that sends, a state
# handler that reads `status`) without finding it half way through an
# element. The order of the queue is the order the hosts rely on: a
# conn_error before the `waiting` it explains, the credential events and
# the acks already queued before the `disconnected` of a close, and
# nothing else of a connection the host has closed.
#
# Every file of the directory keeps its state in one dict per handle,
# ::tacky::xmpp::session::State($S), through Get and Set; the procs other files
# call on this one (Emit, Send, Queue, End, Ready) live in
# ::tacky::xmpp::session::session.

package require tacky::core

namespace eval ::tacky::xmpp::session {
    variable N 0
    variable State
    array set State {}
    # What the session does with a configure option it has no value for:
    # the defaults the Rust session's settings had.
    # -iap (XEP-0509, pipelining.tcl) and -happy-eyeballs (XEP-0495, eyeballs.tcl)
    # are booleans; -iap is off by default, -happy-eyeballs on.
    # -anonymous 1
    # signs in with SASL ANONYMOUS (RFC 4505) and nothing else, no
    # username, the server naming the JID (sasl.tcl, Ready).
    # -sasl2 auto|require|off (since 1.3.7): which SASL a client session
    # signs in with -- auto XEP-0388 SASL2 when offered, else RFC 6120 SASL;
    # require SASL2 or nothing, refused before a credential goes out when
    # it is not offered; off RFC 6120 SASL even when SASL2 is offered
    # (sasl.tcl's header). An anonymous or OAuth-discovery dial is auto
    # whatever it says, and require is auto on a WebSocket stream the
    # account names (-url) or the browser's.
    # -sasl-pin dict (since 1.3.8): what the account signed in with before,
    # {sasl2 0|1 mechanism plain|scram|plus cb tls-exporter|tls-server-end-point
    # ssdp 0|1 ?nofast 1?}, "" for nothing yet; an offer below it ends the sign-in with
    # the condition downgrade, and a sign-in that reached more emits
    # `sasl_pin` with the union (sasl.tcl's header).
    # -check-only 1 (since 1.5.0) signs in with the password and stops there:
    # at the server's <success/>, its proof checked, `authenticated` is
    # emitted and the stream closed, before anything is bound (sasl.tcl).
    # -addresses {{HOST PORT} ..} (since 1.5.0) stands in for -host and
    # -port: several addresses of one server (a cluster's nodes), tried in
    # order (NextAddress).
    variable Defaults {
        -domain "" -host "" -port "" -addresses {} -tls starttls -url ""
        -username "" -password "" -resource "" -mode client
        -autoreconnect 0 -connect-timeout 20000
        -backoff {1000 2000 3000 5000 10000 15000 30000}
        -ack-timeout 60000 -probe-grace 1000 -resume-timeout 5000
        -ping-interval 90000 -ping-to "" -allow-plain 0 -tls-ca-pem "" -tls-overrides {}
        -proxy ""
        -user-agent-id "" -device-name "" -software "" -bind-tag ""
        -fast-token "" -fast-token-mechanism "" -fast-token-count ""
        -fast-token-expiry "" -fast-token-invalidate 0 -fast-request-mechanism ""
        -oauth-token "" -oauth-discover 0 -sm 1
        -iap 0 -iap-kept "" -happy-eyeballs 1 -lang "" -anonymous 0
        -sasl2 auto -sasl-pin "" -check-only 0
    }
    variable BACKLOG_BYTES [expr {2 * 1024 * 1024}]
    # Flush sends while the stream holds less than this not yet on the wire
    # (its stats' queued_out), and looks again FLUSH_RECHECK_MS later: a
    # backlog of thousands of stanzas replayed at Ready on a slow link
    # would otherwise reach the core's 8 MiB outbox cap, which ends the
    # stream as one the server is not reading.
    variable FLUSH_LOW_WATER [expr {1024 * 1024}]
    variable FLUSH_RECHECK_MS 50
    # How long `destroy` lets a polite close already under way finish (what
    # was queued and the footer written, the server's footer read, the TLS
    # close_notify written: the core's `finish`) before it cuts the stream: a close cut short leaves the
    # server a dropped connection, which it keeps as a session to resume
    # (XEP-0198; 300 s under ejabberd), delivering to nobody and showing the
    # account online meanwhile. A host may set it; 0 cuts at once. Under
    # the embed API's own bound (tacky_destroy's
    # TACKY_REAP_MS, 2 s), which the stores' close must fit in as well.
    variable CLOSE_WAIT_MS 1000
    # The stream errors that refuse the stream itself, whatever address it
    # was opened at (NextAddress).
    variable REFUSALS {not-authorized host-unknown conflict improper-addressing}
    # When set (the core's monotonic ms, `tacky::core::stream now`), the one
    # deadline every `destroy` until it is cleared shares, so a host
    # quitting with several accounts waits CLOSE_WAIT_MS in all, not once
    # each (tacky_type's destructor, `finishing`).
    variable FinishBy ""
}

namespace eval ::tacky::xmpp::session::session {
    namespace path ::tacky::xmpp::session
}

# -- state ---------------------------------------------------------------------

proc ::tacky::xmpp::session::Get {S key {default ""}} {
    variable State
    if {[dict exists $State($S) $key]} { return [dict get $State($S) $key] }
    return $default
}

proc ::tacky::xmpp::session::Set {S key value} {
    variable State
    dict set State($S) $key $value
}

# One key of a file's dict: `Dget $S sm id`, `Dset $S sm id $v`.
proc ::tacky::xmpp::session::Dget {S key sub {default ""}} {
    variable State
    if {[dict exists $State($S) $key $sub]} { return [dict get $State($S) $key $sub] }
    return $default
}

proc ::tacky::xmpp::session::Dset {S key sub value} {
    variable State
    dict set State($S) $key $sub $value
}

proc ::tacky::xmpp::session::Exists {S} {
    variable State
    return [info exists State($S)]
}

# The handle, or the error the core gave for one it did not know.
proc ::tacky::xmpp::session::Check {S} {
    variable State
    if {![info exists State($S)]} {
        return -code error -level 2 -errorcode {TACKY tacky::core -1 BAD_HANDLE} "no such session: $S"
    }
}

proc ::tacky::xmpp::session::Arg {msg} {
    return -code error -level 2 -errorcode {TACKY tacky::core 1 ARG} $msg
}

# -- the commands ----------------------------------------------------------------

proc ::tacky::xmpp::session::open {args} {
    variable N
    variable State
    if {[llength $args] % 2} {
        Arg "wrong # args: should be \"tacky::xmpp::session::open -command prefix ?-core handle?\""
    }
    set command ""
    foreach {k v} $args {
        switch -- $k {
            -command { set command $v }
            -core    {}
            default  { Arg "expected -command or -core" }
        }
    }
    if {$command eq ""} { Arg "-command is required" }
    set S tackysession[incr N]
    set State($S) [dict create \
        cmd $command config {} stream "" generation 0 link {} phase "" \
        features {} provisional 0 carried {} jid "" sm {} fast {} liveness {} console {} \
        inline {} auth {} mode client encrypted 0 \
        state disconnected events {} evhead 0 deliver "" \
        pending {} opseq 0 attempt 0 last_error "" \
        conn 0 opened 0 ready 0 resumed 0 framed 0 flush_at "" \
        dialled "" redirect "" redirects 0 excepted_origin 0 pinned_origin 0 relink 0 bound_jid "" dying {} bury {} \
        max_bytes "" held_max "" early {}]
    sm::Init $S
    liveness::Init $S
    console::Init $S
    csi::Init $S
    return $S
}

proc ::tacky::xmpp::session::configure {S args} {
    variable Defaults
    Check $S
    set cfg [Settings {*}$args]
    if {[info commands ::tacky::xmpp::session::fast::Configure] ne ""} {
        set cfg [fast::Configure $S $cfg]
    }
    Set $S config $cfg
    Set $S mode [dict get $cfg -mode]
    Set $S address_at 0
    Set $S round 0
    iap::Configure $S $cfg
    return
}

# The options checked as the Rust session's settings were, in their words,
# and the dict the session reads: every option present, defaults filled.
proc ::tacky::xmpp::session::Settings {args} {
    variable Defaults
    if {[llength $args] % 2} {
        Arg "wrong # args: should be \"configure H -domain D ?-option value ...?\""
    }
    set cfg $Defaults
    set named {}
    foreach {opt val} $args {
        if {![dict exists $Defaults $opt]} { Arg "unknown option $opt" }
        lappend named $opt
        switch -- $opt {
            -port {
                # "" means not given, same as the default: component mode
                # says so below, where -mode is known too.
                if {$val ne ""} {
                    if {![string is entier -strict $val]} { Arg "expected integer but got \"$val\"" }
                    if {$val < 1 || $val > 65535} { Arg "-port out of range" }
                }
            }
            -addresses {
                if {[catch {llength $val}]} { Arg "-addresses takes a list of {HOST PORT}" }
                foreach a $val {
                    if {[catch {llength $a} n] || $n != 2 || [lindex $a 0] eq ""} {
                        Arg "-addresses takes a list of {HOST PORT}"
                    }
                    set p [lindex $a 1]
                    if {![string is entier -strict $p] || $p < 1 || $p > 65535} {
                        Arg "-addresses: port out of range: \"$p\""
                    }
                }
            }
            -autoreconnect - -allow-plain - -fast-token-invalidate - -oauth-discover - -sm -
            -iap - -happy-eyeballs - -anonymous - -check-only {
                if {![string is boolean -strict $val]} { Arg "expected boolean value but got \"$val\"" }
                set val [expr {$val ? 1 : 0}]
            }
            -connect-timeout - -ack-timeout - -probe-grace - -resume-timeout - -ping-interval {
                if {![string is entier -strict $val]} { Arg "expected integer but got \"$val\"" }
                if {$val < 0} { Arg "$opt must be >= 0" }
            }
            -fast-token-count {
                if {$val ne ""} {
                    if {![string is entier -strict $val]} { Arg "expected integer but got \"$val\"" }
                    if {$val < 0 || $val > 4294967295} {
                        Arg "-fast-token-count must be a count from 0 to 4294967295"
                    }
                }
            }
            -tls {
                if {$val ni {starttls direct}} { Arg "-tls must be starttls or direct" }
            }
            -sasl2 {
                if {$val ni {auto require off}} { Arg "-sasl2 must be auto, require or off" }
            }
            -sasl-pin {
                if {[catch {dict size $val}] || [llength [dict keys $val]] != [llength [lsort -unique [dict keys $val]]]
                        || [llength [lsearch -all -inline -not -regexp [dict keys $val] {^(sasl2|mechanism|cb|ssdp|nofast)$}]]} {
                    Arg "-sasl-pin must be a dict of sasl2, mechanism, cb, ssdp and nofast"
                }
                if {[dict exists $val mechanism] && [dict get $val mechanism] ni {"" plain scram plus}} {
                    Arg "-sasl-pin: mechanism must be plain, scram, plus or \"\""
                }
                if {[dict exists $val cb] && [dict get $val cb] ni {"" tls-exporter tls-server-end-point}} {
                    Arg "-sasl-pin: cb must be tls-exporter, tls-server-end-point or \"\""
                }
                foreach k {sasl2 ssdp nofast} {
                    if {[dict exists $val $k] && ![string is boolean -strict [dict get $val $k]]} {
                        Arg "-sasl-pin: $k must be 0 or 1"
                    }
                }
            }
            -lang {
                # A BCP 47 tag (RFC 5646's shape, loosely), or "" for none.
                if {$val ne "" && ![regexp {^[A-Za-z]{1,8}(-[A-Za-z0-9]{1,8})*$} $val]} {
                    Arg "-lang must be a language tag such as en or pt-BR"
                }
            }
            -mode {
                if {$val ni {client bare component}} { Arg "-mode must be client, bare or component" }
            }
            -backoff {
                if {[catch {llength $val}]} { Arg "-backoff takes non-negative milliseconds" }
                foreach ms $val {
                    if {![string is entier -strict $ms] || $ms < 0} {
                        Arg "-backoff takes non-negative milliseconds"
                    }
                }
                # An empty schedule keeps the default one, as the core did.
                if {![llength $val]} { set val [dict get $Defaults -backoff] }
            }
            -tls-overrides {
                foreach o $val {
                    if {[catch {dict size $o}] || ![dict exists $o host] || [dict get $o host] eq ""} {
                        Arg "-tls-overrides: an entry names no host"
                    }
                    foreach k {sha256 ignore_sha256} {
                        if {[dict exists $o $k] && [dict get $o $k] ne ""} {
                            set hex [string map {: "" " " ""} [dict get $o $k]]
                            if {[string length $hex] != 64 || ![string is xdigit -strict $hex]} {
                                Arg "-tls-overrides: \"[dict get $o $k]\" is not a SHA-256 fingerprint"
                            }
                        }
                    }
                    if {[dict exists $o ignore_until] && [dict get $o ignore_until] ne ""} {
                        set u [dict get $o ignore_until]
                        if {![string is entier -strict $u] || $u < 0} {
                            Arg "-tls-overrides: ignore_until must be >= 0"
                        }
                    }
                }
            }
        }
        dict set cfg $opt $val
    }
    if {[dict get $cfg -domain] eq ""} { Arg "-domain is required" }
    # A component is never the client's c2s fallback (XEP-0114 names no
    # well-known port, and a component speaking to a server's c2s listener
    # on 5222 would not be answered as one): no silent default here, unlike
    # the client's 5222 below. A WebSocket URL names its own endpoint, so
    # it alone excuses a component from naming a port.
    if {[dict get $cfg -mode] eq "component" && [dict get $cfg -url] eq "" \
            && [dict get $cfg -port] eq "" && ![llength [dict get $cfg -addresses]]} {
        Arg "-port is required in component mode"
    }
    # Where the dial goes: a WebSocket URL outranks a host, a host is TCP
    # (STARTTLS or direct, on 5222 unless named), nothing named is the
    # domain's SRV records. -port alone names nothing, as in the core.
    # -addresses are TCP too, `endpoint` the one in use of `endpoints`.
    if {[dict get $cfg -url] ne ""} {
        set ep [dict create kind websocket url [dict get $cfg -url]]
    } elseif {[llength [dict get $cfg -addresses]]} {
        set kind [expr {[dict get $cfg -tls] eq "direct" ? "directtls" : "starttls"}]
        set eps [lmap a [dict get $cfg -addresses] {
            dict create kind $kind host [lindex $a 0] port [lindex $a 1]
        }]
        dict set cfg endpoints $eps
        set ep [lindex $eps 0]
    } elseif {"-host" in $named && [dict get $cfg -host] ne ""} {
        set port [dict get $cfg -port]
        if {$port eq ""} { set port 5222 }
        set ep [dict create kind [expr {[dict get $cfg -tls] eq "direct" ? "directtls" : "starttls"}] \
            host [dict get $cfg -host] port $port]
    } else {
        set ep [dict create kind srv]
    }
    dict set cfg endpoint $ep
    return $cfg
}

proc ::tacky::xmpp::session::connect {S} {
    Check $S
    if {[Get $S config] eq ""} {
        return -code error -errorcode {TACKY tacky::core 1 ERROR} "connect: the session is not configured"
    }
    # The host's own dial: whatever made the session give up by itself
    # (passing SASL refusals in a row, sasl.tcl Refused; replaced streams,
    # liveness.tcl Ended) is counted from nothing again.
    Set $S auth_transient 0
    sasl::RawUnborne $S
    liveness::HostDial $S
    session::Dial $S
    liveness::Settle $S
    return
}

proc ::tacky::xmpp::session::close {S} {
    Check $S
    session::Close $S
    liveness::Settle $S
    return
}

proc ::tacky::xmpp::session::suspend {S} {
    Check $S
    set did [session::Suspend $S]
    liveness::Settle $S
    return $did
}

proc ::tacky::xmpp::session::network_changed {S} {
    Check $S
    set did [liveness::NetworkChanged $S]
    liveness::Settle $S
    return $did
}

proc ::tacky::xmpp::session::active {S on} {
    Check $S
    if {![string is boolean -strict $on]} { Arg "expected boolean value but got \"$on\"" }
    liveness::Active $S [expr {$on ? 1 : 0}]
    liveness::Settle $S
    return
}

proc ::tacky::xmpp::session::online {S on} {
    Check $S
    if {![string is boolean -strict $on]} { Arg "expected boolean value but got \"$on\"" }
    set did [liveness::Online $S [expr {$on ? 1 : 0}]]
    liveness::Settle $S
    return $did
}

proc ::tacky::xmpp::session::send {S node {queue 1}} {
    Check $S
    if {[catch {dict size $node}] || ![dict exists $node tag] || [dict get $node tag] eq ""} {
        Arg "node has no tag"
    }
    foreach k {ns attrs body tail children} {
        if {![dict exists $node $k]} { dict set node $k {} }
    }
    # QUEUE 0: for the stream there is now, or for none.
    if {!$queue && ![Get $S ready]} { return 0 }
    # A node the stream would refuse is refused here, at the call, as the
    # core refused it: sent at once, the stream's own check answers; queued,
    # the writer checks it now.
    if {![session::Now $S]} {
        set probe $node
        if {[dict get $probe ns] eq ""} { dict set probe ns jabber:client }
        if {[catch {tacky::core::xml::write $probe} err]} {
            return -code error -errorcode {TACKY tacky::core 1 ARG} $err
        }
        # And the server's limit the last features set (XEP-0478,
        # stream.tcl's Limits; the fallback before any), which the stream
        # would refuse it by once this call had returned; the probe is the
        # stream's own text. A component's stream has no such limit.
        set over [session::OverLimit $S $err 1]
        if {$over ne ""} {
            return -code error -errorcode {TACKY tacky::core 1 ARG TOO_LARGE} \
                [session::TooLarge $node $over]
        }
    }
    if {[catch {session::Queue $S $node "" [expr {!$queue}]} err opts]} {
        # The stream's own refusal of one over the server's limit is told
        # apart (TOO_LARGE) from a node it could not write at all: a
        # caller that keeps the stanza for a retry would be refused again
        # on every stream.
        set code {TACKY tacky::core 1 ARG}
        if {![catch {tacky::core::xml::write $node} text]} {
            set over [session::OverLimit $S $text]
            if {$over ne ""} {
                lappend code TOO_LARGE
                set err [session::TooLarge $node $over]
            }
        }
        return -code error -errorcode $code $err
    }
    liveness::Settle $S
    if {!$queue} { return $err }
    return
}

# {length limit} when TEXT, an element written, is over the server's
# XEP-0478 limit (the last features set's, stream.tcl's Limits; the
# fallback before any), "" when it is not or the session is a component's,
# whose stream is never limited. HELD: a stanza held while no stream is
# ready, checked against the limit of the last stream that became Ready
# (`held_max`), never one a stream advertised before authentication and
# did not get past: a man in the middle on an excepted certificate could
# otherwise have every held stanza refused with max-bytes 1 (audit
# 2026-12-07 B4).
proc ::tacky::xmpp::session::session::OverLimit {S text {held 0}} {
    if {[Get $S mode] eq "component"} { return "" }
    set max [Get $S [expr {$held ? "held_max" : "max_bytes"}]]
    if {$max eq ""} { set max $::tacky::xmpp::session::stream::FALLBACK_MAX_BYTES }
    set len [string length [encoding convertto utf-8 $text]]
    if {$len > $max} { return [list $len $max] }
    return ""
}

# The refusal's words for NODE over the limit, OVER as OverLimit answers:
# the element named by its tag, type and id, so a refusal that reaches
# no caller but a background error still says which stanza it was.
proc ::tacky::xmpp::session::session::TooLarge {node over} {
    set name <[dict get $node tag]
    foreach a {type id} {
        if {[dict exists $node attrs $a]} {
            append name " $a='[dict get $node attrs $a]'"
        }
    }
    append name />
    return "send: the $name element is [lindex $over 0] bytes written, over the [lindex $over 1] this stream's server accepts in one element"
}

proc ::tacky::xmpp::session::handled {S n} {
    Check $S
    if {![string is entier -strict $n] || $n < 0} {
        Arg "handled: expected a count, got \"$n\""
    }
    if {$n > 4294967295} {
        Arg "handled: h (a count) must be from 0 to 4294967295, got $n"
    }
    sm::Handled $S $n
    return
}

# A request the host gave up on -- its iq timeout answered the caller, or
# the module that made it is gone -- is taken out of the queues: the iq get
# or set with $id addressed to $to ("" for the server) comes off the
# pending queue, where it waited for a stream, and off stream management's
# unacknowledged queue, so neither a resume nor a fresh session writes it
# (else a MUC self-ping made every few minutes offline would go out,
# one per room per tick, ahead of the user's sends when the link
# returned, and an account removal or password change the user was
# told had failed be carried out later). One the server has already
# acknowledged is its to act on; its answer finds no handler. How many
# were taken out, as {UNWRITTEN WRITTEN} (one number before 1.5.0): those no
# stream was given, and those one was and the server has not acknowledged,
# which may have arrived all the same. A message is taken out the same way (since 1.5.0), by the
# host that will write it again another way: one queued in the clear in a
# chat set to encryption meanwhile.
proc ::tacky::xmpp::session::withdraw {S id {to ""}} {
    Check $S
    if {$id eq ""} { Arg "withdraw: an id is required" }
    return [session::Withdraw $S $id $to]
}

# Everything this session handed to the host and the host reported handled
# is on disk: the acks held for it go out (ROBOTS.md's "The store").
proc ::tacky::xmpp::session::durable {S} {
    Check $S
    sm::Durable $S
    liveness::Settle $S
    return
}

# The same for every open session: the call a host that owns the receipt
# makes (the browser worker after a sync to IndexedDB).
proc ::tacky::xmpp::session::durable_all {} {
    variable State
    foreach S [array names State] {
        sm::Durable $S
        liveness::Settle $S
    }
    return
}

proc ::tacky::xmpp::session::console {S on} {
    Check $S
    if {![string is boolean -strict $on]} { Arg "expected boolean value but got \"$on\"" }
    return [console::On $S [expr {$on ? 1 : 0}]]
}

proc ::tacky::xmpp::session::console_ring {S count {bytes ""}} {
    variable BACKLOG_BYTES
    Check $S
    if {![string is entier -strict $count] || $count < 0} {
        Arg "console_ring: expected a count, got \"$count\""
    }
    if {$bytes eq ""} {
        set bytes $BACKLOG_BYTES
    } elseif {![string is entier -strict $bytes] || $bytes < 0} {
        Arg "console_ring: expected a byte count, got \"$bytes\""
    }
    console::Ring $S $count $bytes
    return
}

proc ::tacky::xmpp::session::console_backlog {S} {
    Check $S
    return [console::Backlog $S]
}

proc ::tacky::xmpp::session::status {S} {
    Check $S
    return [session::Status $S]
}

proc ::tacky::xmpp::session::fast_token_stored {S token} {
    Check $S
    if {[info commands ::tacky::xmpp::session::fast::Stored] ne ""} {
        fast::Stored $S $token
    }
    return
}

proc ::tacky::xmpp::session::destroy {S} {
    variable State
    Check $S
    sasl::PowCancel $S
    session::Abandon $S
    # A polite close under way finishes first, within the bound; the live
    # stream Abandon just gave up was not closing and is cut at once.
    set by [FinishDeadline]
    foreach h [Get $S dying] {
        catch {tacky::core::stream finish $h [expr {max(0, $by - [tacky::core::stream now])}]}
        catch {tacky::core::stream destroy $h}
    }
    dict for {h id} [Get $S bury] { tacky::clock after cancel $id }
    liveness::Cancel $S
    set d [Get $S deliver]
    if {$d ne ""} { tacky::clock after cancel $d }
    unset State($S)
    return
}

# The deadline `destroy` gives the closes under way: CLOSE_WAIT_MS from
# now, or the shared one `finishing` set when that is sooner.
proc ::tacky::xmpp::session::FinishDeadline {} {
    variable CLOSE_WAIT_MS
    variable FinishBy
    set by [expr {[tacky::core::stream now] + $CLOSE_WAIT_MS}]
    if {$FinishBy ne "" && $FinishBy < $by} { set by $FinishBy }
    return $by
}

# finishing SCRIPT: run SCRIPT (at the caller's level) with one deadline,
# CLOSE_WAIT_MS from now, for every session it destroys: a host quitting
# with several accounts closes them all first and destroys them inside,
# waiting CLOSE_WAIT_MS at most in all. Nested calls keep the outer one's.
proc ::tacky::xmpp::session::finishing {script} {
    variable CLOSE_WAIT_MS
    variable FinishBy
    if {$FinishBy ne ""} { return [uplevel 1 $script] }
    set FinishBy [expr {[tacky::core::stream now] + $CLOSE_WAIT_MS}]
    try {
        return [uplevel 1 $script]
    } finally {
        set FinishBy ""
    }
}

# -- events ----------------------------------------------------------------------

# Queue one event for the host; delivery runs from the event loop.
proc ::tacky::xmpp::session::session::Emit {S ev} {
    variable ::tacky::xmpp::session::State
    dict lappend State($S) events $ev
    if {[dict get $State($S) deliver] eq ""} {
        dict set State($S) deliver [tacky::clock after 0 [list ::tacky::xmpp::session::session::Deliver $S]]
    }
}

proc ::tacky::xmpp::session::session::Log {S level text} {
    Emit $S [dict create type log level $level text $text]
}

proc ::tacky::xmpp::session::session::Deliver {S} {
    variable ::tacky::xmpp::session::State
    if {![info exists State($S)]} return
    dict set State($S) deliver ""
    while {[info exists State($S)]} {
        set i [dict get $State($S) evhead]
        set events [dict get $State($S) events]
        if {$i >= [llength $events]} {
            dict set State($S) events {}
            dict set State($S) evhead 0
            return
        }
        dict set State($S) evhead [expr {$i + 1}]
        set ev [lindex $events $i]
        set cmd [dict get $State($S) cmd]
        # As tackycore's delivery did: an error in the host's script is
        # reported through bgerror, and delivery goes on.
        if {[catch {{*}$cmd $S $ev} msg opts]} {
            tacky::clock after 0 [list return -options $opts $msg]
        }
    }
}

# What a close keeps of the events not yet delivered: what changes the
# host's own records -- a FAST token issued, used or refused, an OAuth token
# refused, an ack, a config version kept or dropped (XEP-0509), the sign-in
# pin grown (sasl.tcl) -- and nothing else.
proc ::tacky::xmpp::session::session::KeepRecords {S} {
    variable ::tacky::xmpp::session::State
    set i [dict get $State($S) evhead]
    set kept {}
    foreach ev [lrange [dict get $State($S) events] $i end] {
        if {[dict get $ev type] in {fast_token fast_token_used fast_token_rejected oauth_token_rejected acked iap_kept sasl_pin}} {
            lappend kept $ev
        }
    }
    dict set State($S) events $kept
    dict set State($S) evhead 0
}

# The host's word for the session's state, said once per change.
proc ::tacky::xmpp::session::session::SetState {S state} {
    if {[Get $S state] eq $state} return
    Set $S state $state
    Emit $S [dict create type state state $state]
}

# -- the dial and its ends ---------------------------------------------------------

# Dial with the stored config, abandoning any connection attached and any
# reconnect scheduled. A redirect followed takes the place of the configured
# endpoint once; a dial of the configured one starts the count over.
proc ::tacky::xmpp::session::session::Dial {S} {
    set cfg [Get $S config]
    if {$cfg eq ""} return
    Abandon $S
    # A fresh connection from the dial on, not from the core's OPEN: a dial
    # that dies before it opens must not read the last one's resume flags.
    sm::Reset $S
    set mode [dict get $cfg -mode]
    set resuming [expr {$mode eq "client" && [sm::Resumable $S]}]
    set ep [Get $S redirect]
    Set $S at_location 0
    if {$ep eq ""} {
        Set $S redirects 0
        Set $S excepted_origin 0
        Set $S pinned_origin 0
        set ep [dict get $cfg endpoint]
        # A resume goes first where the server's <enabled location/> said
        # the session is held (sm.tcl Where); a dial there that ends before
        # Ready is followed at once by one to the endpoint above (End). Not
        # when the account names where to go (a host, an .onion, a fixed
        # IP) or a proxy: the user's route outranks the server's word.
        if {$resuming && [sm::Location $S] ne "" && [dict get $ep kind] eq "srv"
                && [dict get $cfg -proxy] eq ""} {
            set ep [sm::Location $S]
            Set $S at_location 1
        }
    }
    Set $S redirect ""
    Set $S dialled $ep
    # Each dial's stream sets its own limit from its own features.
    Set $S max_bytes ""
    Set $S conn 1
    Set $S opened 0
    Set $S ready 0
    Set $S flush_at ""
    Set $S resumed 0
    Set $S relink 0
    Set $S phase ""
    Set $S features {}
    Set $S provisional 0
    Set $S carried {}
    Set $S inline {}
    Set $S early {}
    Set $S auth {}
    Set $S link {}
    Set $S encrypted 0
    Set $S framed [expr {[dict get $ep kind] eq "websocket"}]
    liveness::Dialling $S $resuming
    set attempt [Get $S attempt]
    set line "dialling [dict get $cfg -domain] ([EndpointText $ep])"
    if {$attempt > 0} { append line ", reconnect attempt $attempt" }
    append line "; connect timeout [dict get $cfg -connect-timeout]ms"
    if {$resuming} { append line ", a resume id is held" }
    if {[Get $S at_location 0]} { append line ", at the location the server named for resuming" }
    # The state first: a host reads the queue in order, and the line
    # describes the state it follows.
    SetState $S connecting
    Log $S info $line
    stream::Dial $S
}

proc ::tacky::xmpp::session::session::EndpointText {ep} {
    switch -- [dict get $ep kind] {
        starttls  { return "starttls [dict get $ep host]:[dict get $ep port]" }
        directtls { return "direct-tls [dict get $ep host]:[dict get $ep port]" }
        websocket { return "websocket [dict get $ep url]" }
        default   { return srv }
    }
}

# Cut the attached connection off without ceremony; nothing it says
# afterwards lands (the generation moves on).
proc ::tacky::xmpp::session::session::Abandon {S} {
    if {![Get $S conn]} return
    stream::Drop $S 0
    Set $S conn 0
    Set $S ready 0
    Set $S flush_at ""
    Set $S opened 0
    # The connection's own books go with it, as the Rust session's Conn and
    # Stream did: an abandoned stream's <r/> schedule or resume flags must
    # not reach the next dial.
    sm::Reset $S
    liveness::ClearConn $S
}

# The connection is over. `kind` is transport or auth; what follows is
# liveness's to decide (a redial, offline, or the end), and the host hears
# it in that order: an auth_error then `disconnected`; a conn_error then
# `waiting` (or `connecting` for a redial at once); a disconnected then
# `disconnected`; or, with no network, `offline` alone.
proc ::tacky::xmpp::session::session::End {S kind reason {condition ""} {relink ""}} {
    if {![Exists $S] || ![Get $S conn]} return
    set wasReady [Get $S ready]
    # A proof of work still being solved for this stream is of no use now.
    sasl::PowCancel $S
    # A raw SCRAM retry this dial did not carry to Ready is no verdict on
    # the account.
    if {![Get $S ready]} { sasl::RawUnborne $S }
    if {$relink eq ""} { set relink [Get $S relink] }
    if {[Get $S at_location 0] && ![Get $S ready] && $kind eq "transport"} {
        # The <enabled location/> did not take the resume: forgotten, and the
        # usual endpoint dialled at once, the id still held.
        Set $S at_location 0
        sm::ForgetLocation $S
        liveness::P $S redial_now 1
        Log $S info "the resume at the server's <enabled/> location failed ($reason): dialling the usual endpoint"
    }
    sm::Ended $S [Get $S ready]
    # Polite after a stream error of ours (a count too high), which must
    # reach the server, the footer behind it, before the socket goes; and
    # after the server's own footer, which ours answers (RFC 6120 4.4).
    stream::Drop $S [expr {[Get $S polite_end 0] && [Get $S opened]}]
    Set $S polite_end 0
    Set $S conn 0
    Set $S ready 0
    Set $S flush_at ""
    Set $S opened 0
    Set $S last_error $reason
    # The server's words in the <failure/> that ended this connection, if one
    # did: this end's alone, retried or not.
    set authText [Get $S auth_text ""]
    Set $S auth_text ""
    set what [expr {$kind eq "auth" ? "authentication" : "transport"}]
    set ended "connection ended ($what): $reason"
    # The server's stream error condition when that is what ended it.
    set serr [Get $S serr ""]
    Set $S serr ""
    set next [liveness::Ended $S $kind $serr [NextAddress $S $kind $serr $wasReady]]
    Set $S last_serr $serr
    # Replaced by a stream that bound our resource: the host is
    # asked for another one before anything about the end, so whatever dial
    # follows -- the redial below, or the host's own -- binds it.
    if {[liveness::TakeReroll $S]} {
        Emit $S [dict create type resource_replaced reason $reason]
    }
    switch -- [lindex $next 0] {
        auth {
            # Given up after being replaced again and again: the host can
            # say "signed in elsewhere" rather than a refused sign-in.
            set replaced 0
            if {[llength $next] > 1} {
                append reason "; " [lindex $next 1]
                Set $S last_error $reason
                set replaced [expr {$serr eq "conflict"}]
            }
            set ev [dict create type auth_error reason $reason condition $condition \
                relink [expr {$relink ? 1 : 0}] replaced $replaced]
            if {$authText ne ""} { dict set ev text $authText }
            Emit $S $ev
            SetState $S disconnected
            Log $S debug $ended
        }
        offline {
            SetState $S offline
            Log $S debug $ended
            Log $S info "no network: waiting for the host, a dial of our own in [lindex $next 1]ms"
        }
        redial {
            lassign $next - delay atonce attempt
            Emit $S [dict create type conn_error reason $reason condition $condition retry_in_ms $delay]
            SetState $S [expr {$atonce ? "connecting" : "waiting"}]
            Log $S debug $ended
            Log $S info [expr {$atonce ? "reconnect attempt $attempt now"
                                       : "reconnect attempt $attempt in ${delay}ms"}]
        }
        default {
            Emit $S [dict create type disconnected reason $reason condition $condition]
            SetState $S disconnected
            Log $S debug $ended
        }
    }
    # The deadline that redials (at once, or after the backoff) is armed
    # from the loop, out of whatever element or timer ended the connection.
    liveness::Later $S
}

# Of several addresses (-addresses), the one the next dial goes to once a
# connection has ended: the next in the list, round and round, the choice
# kept in the config's `endpoint`. 1 when it is to be dialled at once: the
# dial that ended was not Ready and the round (each address once) is not
# over. A stream that was Ready starts a new round, after the usual wait: a
# server that takes and drops every stream is not dialled in a tight loop.
# A server that answered and refused (REFUSALS) is no address that is down:
# the same one stays, for the host to hear the refusal and decide.
proc ::tacky::xmpp::session::session::NextAddress {S kind serr wasReady} {
    variable ::tacky::xmpp::session::REFUSALS
    set cfg [Get $S config]
    set eps [dict getdef $cfg endpoints {}]
    set n [llength $eps]
    if {$n < 2 || $kind eq "auth" || $serr in $REFUSALS} { return 0 }
    set tried [expr {$wasReady ? 0 : [Get $S round 0] + 1}]
    set at [expr {([Get $S address_at 0] + 1) % $n}]
    Set $S address_at $at
    dict set cfg endpoint [lindex $eps $at]
    Set $S config $cfg
    Set $S round [expr {$tried >= $n ? 0 : $tried}]
    return [expr {$tried > 0 && $tried < $n}]
}

# Close politely and stop retrying: the footer, the resume id dropped, the
# queues kept for the next fresh session, and one `disconnected` with
# nothing after it but the records the host must still hear.
proc ::tacky::xmpp::session::session::Close {S} {
    if {[Get $S conn]} {
        if {[Get $S ready]} { sm::Final $S }
        stream::Drop $S [Get $S opened]
        Set $S conn 0
        Set $S ready 0
        Set $S flush_at ""
        Set $S opened 0
    }
    sm::Drop $S
    liveness::Stop $S
    KeepRecords $S
    SetState $S disconnected
}

# Drop the socket without a footer and stop retrying, so the server keeps
# the XEP-0198 session for the next connect to resume. Whether there was
# anything to suspend.
proc ::tacky::xmpp::session::session::Suspend {S} {
    if {[Get $S state] in {disconnected suspended}} { return 0 }
    Abandon $S
    liveness::Stop $S
    SetState $S suspended
    Log $S debug "suspended: the socket is dropped, the server keeps the session"
    return 1
}

# -- sending -----------------------------------------------------------------------

# Write one element now, outside stream management's count: negotiation,
# nonzas. The bytes it took on the wire, 0 when there is no stream to take
# it.
proc ::tacky::xmpp::session::session::Send {S node} {
    set h [Get $S stream]
    if {$h eq "" || ![Get $S opened]} { return 0 }
    if {[catch {tacky::core::stream send $h $node} bytes opts]} {
        Log $S debug "write refused: $bytes"
        return 0
    }
    liveness::P $S last_sent [liveness::Now]
    console::Record $S out $node $bytes
    return $bytes
}

# Whether a stanza queued now goes out at once: paced as Flush is, so a
# burst of the host's own on a slow link cannot reach the core's cap either,
# and inside stream management's window, as Flush keeps to it: a send on a
# full window waits for the server's <a/> (sm.tcl's header).
proc ::tacky::xmpp::session::session::Now {S} {
    return [expr {[Get $S ready] && ![llength [Get $S pending]]
        && [Queued $S] < $::tacky::xmpp::session::FLUSH_LOW_WATER
        && [sm::Room $S] > 0}]
}

# A stanza of the host's: out at once on a ready stream with nothing
# queued before it and room in the outbox, counted and kept for its ack;
# else held in order, for Flush's next look or the next Ready. With ONCE 1 it
# is this stream's alone: one still held when the stream ends is dropped at
# the next Ready. 1, or 0 when the stream had died under it.
proc ::tacky::xmpp::session::session::Queue {S node {op ""} {once 0}} {
    if {$op eq ""} {
        set op [dict get [dict incr ::tacky::xmpp::session::State($S) opseq] opseq]
    }
    if {[Now $S]} {
        return [Write $S $node $op]
    }
    dict lappend ::tacky::xmpp::session::State($S) pending [list $node $op {*}[if {$once} {string cat 1}]]
    if {[Get $S ready] && [Get $S flush_at] eq "" && [sm::Room $S] > 0} {
        Set $S flush_at [expr {[liveness::Now] + $::tacky::xmpp::session::FLUSH_RECHECK_MS}]
    }
    return 1
}

# One stanza onto the stream and into stream management's books. A stream
# that has just died under it still counts it sent: the end that follows
# keeps it for the replay. Counted before the console sees it: once the
# core has taken the stanza the server counts it, so nothing after the
# send may keep it out of the count (a console line that could not be
# rendered did: the stanza was on the wire, uncounted, and the server's
# next <a/> was one above ours, <handled-count-too-high/>).
proc ::tacky::xmpp::session::session::Write {S node op} {
    set h [Get $S stream]
    set bytes 0
    set written 1
    if {[catch {tacky::core::stream send $h $node} bytes opts]} {
        set code [lindex [dict get $opts -errorcode] end]
        if {$code eq "ARG"} {
            return -options $opts $bytes
        }
        set bytes 0
        set written 0
    }
    sm::Sent $S $node $op $bytes
    if {$written} {
        liveness::P $S last_sent [liveness::Now]
        console::Record $S out $node $bytes
    }
    return $written
}

# The request $id to $to (withdraw), off the pending queue and off stream
# management's unacknowledged one; how many came off, {unwritten written}.
# A replay waits in the pending queue too (sm.tcl top_op).
proc ::tacky::xmpp::session::session::Withdraw {S id to} {
    set new 0
    set written 0
    set keep {}
    set top [sm::G $S top_op]
    foreach e [Get $S pending] {
        if {![sm::IsRequest [lindex $e 0] $id $to]} {
            lappend keep $e
        } elseif {[lindex $e 1] > $top} {
            incr new
        } else {
            incr written
        }
    }
    if {$new + $written} { Set $S pending $keep }
    incr written [sm::Withdraw $S $id $to]
    return [list $new $written]
}

# Send what the pending queue holds, oldest first, as far as stream
# management's window lets; the rest follows as the server's acks free room.
# Paced: while the stream holds FLUSH_LOW_WATER bytes not yet on the wire
# the rest stays pending, and liveness's Settle calls Flush again at
# `flush_at` (FLUSH_RECHECK_MS on), or sooner on any event; the host's
# sends meanwhile queue behind it, as they do behind a full window.
proc ::tacky::xmpp::session::session::Flush {S} {
    variable ::tacky::xmpp::session::FLUSH_LOW_WATER
    variable ::tacky::xmpp::session::FLUSH_RECHECK_MS
    Set $S flush_at ""
    if {![Get $S ready]} return
    set pending [Get $S pending]
    if {![llength $pending]} return
    # The window is looked at before each stanza: its bytes move with what
    # each one took.
    set n [llength $pending]
    Set $S pending {}
    for {set i 0} {$i < $n} {incr i} {
        if {![Get $S ready]} {
            # The stream went: the rest goes back in front of what was
            # queued since.
            Set $S pending [concat [lrange $pending $i end] [Get $S pending]]
            return
        }
        if {[sm::Room $S] <= 0} {
            # The window is full: the rest waits for the server's <a/>.
            Set $S pending [concat [lrange $pending $i end] [Get $S pending]]
            return
        }
        if {[Queued $S] >= $FLUSH_LOW_WATER} {
            Set $S pending [concat [lrange $pending $i [expr {$n - 1}]] [Get $S pending]]
            Set $S flush_at [expr {[liveness::Now] + $FLUSH_RECHECK_MS}]
            return
        }
        if {[catch {Write $S {*}[lrange [lindex $pending $i] 0 1]} err]} {
            # Checked when it was queued, against the limit in force then;
            # one this stream refuses anyway (its server's XEP-0478 limit
            # smaller than the last one, or than the fallback before any)
            # is dropped rather than stopping the queue, and its op told
            # with a `refused` event, TOO_LARGE as the queue-time check
            # says it, so the message it carried does not stay pending with no
            # ack ever coming.
            Refused $S {*}[lrange [lindex $pending $i] 0 1] $err
        }
    }
}

# A pending stanza the stream refused at Flush: dropped, and the host told
# {type refused node NODE op OP too_large 0|1 text T condition ""}, too_large and the
# text as `send` would have answered the same node at the call.
proc ::tacky::xmpp::session::session::Refused {S node op err} {
    set probe $node
    if {[dict get $probe ns] eq ""} { dict set probe ns jabber:client }
    set tooLarge 0
    set text $err
    if {![catch {tacky::core::xml::write $probe} written]} {
        set over [OverLimit $S $written]
        if {$over ne ""} {
            set tooLarge 1
            set text [TooLarge $node $over]
        }
    }
    Log $S warning "a stanza the stream refused was dropped: $text"
    Emit $S [dict create type refused node $node op $op too_large $tooLarge text $text \
        condition ""]
    # An answer (an IQ result) held under a larger limit than this
    # stream's goes as the error XEP-0478 names in its place, as the iq
    # module's `respond` answers one refused at the call: dropped alone, its
    # module's `respond` answers one refused at the call: dropped alone,
    # its requester would wait for it until its own timeout.
    set attrs [dict get $node attrs]
    if {$tooLarge && [dict get $node tag] eq "iq" && [dict getdef $attrs type ""] eq "result"} {
        set ea [dict create type error id [dict getdef $attrs id ""]]
        if {[dict exists $attrs to]} { dict set ea to [dict get $attrs to] }
        set stanzas urn:ietf:params:xml:ns:xmpp-stanzas
        set answer [dict create tag iq ns [dict get $node ns] attrs $ea body "" tail "" children [list \
            [dict create tag error ns "" attrs {type modify} body "" tail "" children [list \
                [dict create tag policy-violation ns $stanzas attrs {} body "" tail "" children {}] \
                [dict create tag text ns $stanzas attrs {} body "Not sent: $text" tail "" children {}]]]]]
        set seq [dict get [dict incr ::tacky::xmpp::session::State($S) opseq] opseq]
        if {[catch {Write $S $answer $seq} err]} {
            Log $S warning "the error in place of a refused answer was not sent either: $err"
        }
    }
}

# The server ended a ready stream with a stream error over a stanza of
# ours: what sm.tcl takes off the queue for it is dropped, each told with
# a `refused` event carrying the condition, as Refused tells one the
# stream would not take.
proc ::tacky::xmpp::session::session::Offending {S condition reason} {
    # <invalid-from/> names its offender by what it says: a client's stanza
    # whose 'from' is not its own account (RFC 6120 4.9.3.9). A component
    # writes for any JID of its domain and is left to the order heuristic.
    set sure {}
    set own [Get $S bound_jid]
    if {$own eq ""} { set own [Get $S jid] }
    set own [string tolower [lindex [split $own /] 0]]
    if {$condition eq "invalid-from" && $own ne ""
            && [dict get [Get $S config] -mode] eq "client"} {
        set sure [list ::tacky::xmpp::session::session::ForeignFrom $own]
    }
    foreach e [sm::StreamError $S $sure] {
        lassign $e node op
        Log $S warning "a stanza the server ended the stream over is not sent again: $reason"
        Emit $S [dict create type refused node $node op $op too_large 0 text $reason \
            condition $condition]
    }
}

# 1 when the stanza names a 'from' outside the account $own (a bare JID,
# lower case): one a server ends the stream over with <invalid-from/>.
proc ::tacky::xmpp::session::session::ForeignFrom {own node} {
    set from [dict getdef [dict get $node attrs] from ""]
    if {$from eq ""} { return 0 }
    return [expr {[string tolower [lindex [split $from /] 0]] ne $own}]
}

# Bytes the stream holds not yet on the wire; 0 when it cannot say.
proc ::tacky::xmpp::session::session::Queued {S} {
    set h [Get $S stream]
    if {$h eq "" || [catch {tacky::core::stream stats $h} st] || ![dict exists $st queued_out]} { return 0 }
    return [dict get $st queued_out]
}

# -- ready ---------------------------------------------------------------------------

# $s as a nodeprep server compares it (RFC 3454 B.2, then NFKC): Tcl's
# `string tolower` is the simple mapping, which leaves ß and final sigma
# as they are and makes İ a bare i, where the servers' full case folding
# writes ss, σ and i + U+0307. So an account typed straße that the server
# binds as strasse is the same account; the bound JID is the server's
# word and is what the session goes on with. The full-folding pairs Tcl
# lacks are the ones a localpart can meet (B.2's multi-character and
# final-sigma rows, the Latin ligatures); NFKC needs the core's tables.
namespace eval ::tacky::xmpp::session::session {
    variable FOLD [list \
        \u00DF ss \u1E9E ss \u03C2 \u03C3 \u0130 i\u0307 \u0149 \u02BCn \u01F0 j\u030C \
        \uFB00 ff \uFB01 fi \uFB02 fl \uFB03 ffi \uFB04 ffl \uFB05 st \uFB06 st]
}
proc ::tacky::xmpp::session::session::Folded {s} {
    if {[string is ascii $s]} { return [string tolower $s] }
    variable FOLD
    set s [string tolower [string map $FOLD $s]]
    if {[info commands ::tacky::core::text::normalize] ne ""
            && ![catch {::tacky::core::text::normalize nfkc $s} n]} {
        set s $n
    }
    return $s
}

# The stream is bound (or resumed): the JID checked, stream management's
# books settled against what the server says it had, the replay and the
# queue sent, the CSI word said, and the host told.
proc ::tacky::xmpp::session::session::Ready {S resumed} {
    if {![Get $S conn] || [Get $S ready]} return
    set cfg [Get $S config]
    set mode [dict get $cfg -mode]
    set jid [Get $S jid]
    # A fresh bind must be for the account asked for: a server that hands
    # back someone else's JID is not one to keep talking to.
    # An anonymous session (-anonymous 1, RFC 4505) asked for no name: the
    # server picks the localpart, and only the domain is ours to check.
    if {$mode eq "client" && !$resumed} {
        set got [Folded [lindex [split $jid /] 0]]
        if {[dict get $cfg -anonymous]} {
            set want [Folded [dict get $cfg -domain]]
            set at [string first @ $got]
            set ok [expr {$at > 0 && [string range $got [expr {$at + 1}] end] eq $want}]
        } else {
            set want [Folded "[dict get $cfg -username]@[dict get $cfg -domain]"]
            set ok [expr {$got eq $want}]
        }
        if {$jid eq "" || !$ok} {
            End $S auth "Server bound an unexpected JID"
            return
        }
    }
    # The limit a held stanza is checked against from now on: a stream
    # that got this far.
    Set $S held_max [Get $S max_bytes]
    if {[catch {sm::Settle $S $resumed} acked]} {
        # A count above what was ever sent: sm.tcl wrote the stream error
        # and dropped the id; the connection ends on it.
        End $S transport $acked undefined-condition
        return
    }
    Set $S ready 1
    Set $S resumed $resumed
    Set $S phase ready
    Set $S last_error ""
    Set $S auth_transient 0
    # The raw SCRAM retry, if this dial made one, was the account's way in.
    Set $S scram_raw_trial 0
    if {[Get $S ws_unbound ""] ne ""} { Set $S ws_unbound 1 }
    liveness::Ready $S
    if {$jid ne "" && !$resumed} { Set $S bound_jid $jid }
    if {[llength $acked]} { sm::EmitAcked $S $acked }
    # What was held for the last stream alone (send with QUEUE 0) went with it.
    Set $S pending [lmap e [Get $S pending] { if {[llength $e] > 2} continue; set e }]
    # The unacknowledged stanzas first, then what the host queued while the
    # stream was not ready, all counted afresh.
    set replay [sm::TakeUnacked $S]
    set answered [sm::TakeAnswered $S]
    set rejoins {}
    if {!$resumed} {
        lassign [sm::FreshReplay $replay $answered [expr {$mode eq "client"}]] replay rejoins
        if {$mode eq "client"} {
            lassign [sm::HoldRoomPms [Get $S pending]] pending pms
            Set $S pending $pending
            set rejoins [concat $rejoins $pms]
        }
    }
    if {[llength $replay]} { Set $S pending [concat $replay [Get $S pending]] }
    Flush $S
    if {![Get $S ready]} return
    sm::AfterReplay $S
    csi::AfterReady $S $resumed
    set effective [if {$resumed} {Get $S bound_jid} else {string cat $jid}]
    if {$mode eq "component"} { set effective [dict get $cfg -domain] }
    set features [Features $S]
    SetState $S connected
    Emit $S [dict create type ready jid $effective resumed [expr {$resumed ? 1 : 0}] \
        features $features inline [Get $S inline] \
        rejoins [lmap e $rejoins { lindex $e 0 }]]
    stream::DeliverEarly $S
    set shown [if {$effective eq ""} {string cat "(no jid)"} else {string cat $effective}]
    Log $S info "ready as $shown ([expr {$resumed ? "resumed" : "fresh bind"}]); sm\
        [expr {[sm::Enabled $S] ? "on" : "off"}], encrypted\
        [expr {[Get $S encrypted] ? "yes" : "no"}], features: [join $features " "]"
}

# The namespaces the stream's features offer: the server's own
# <stream:features/>, or the Bind 2 inline list while that stands in, with
# CSI in it or not as the server's own said earlier in the session
# (csi.tcl's `server`; ejabberd lists it only there); and after a SASL2
# sign-in, which restarts nothing, what the features before it offered the
# session (bind.tcl's `carried`).
proc ::tacky::xmpp::session::session::Features {S} {
    set f [Get $S features]
    if {[Get $S provisional]} {
        set known [csi::Known $S]
        if {$known ne ""} {
            set ns $::tacky::xmpp::session::csi::NS
            set f [lsearch -all -inline -exact -not $f $ns]
            if {$known} { lappend f $ns }
        }
        set out $f
    } elseif {$f eq "" || [catch {dict get $f children} kids]} {
        set out {}
    } else {
        set out {}
        foreach c $kids { lappend out [dict get $c ns] }
    }
    if {[Get $S authenticated]} {
        foreach ns [Get $S carried] {
            if {$ns ni $out} { lappend out $ns }
        }
    }
    return $out
}

# -- status --------------------------------------------------------------------------

proc ::tacky::xmpp::session::session::Status {S} {
    set ready [Get $S ready]
    set waiting [expr {[Get $S state] eq "waiting"}]
    set retry ""
    if {$waiting} { set retry [liveness::RetryIn $S] }
    set ep [dict getdef [Get $S config] endpoint {}]
    set address {}
    if {[dict exists $ep host]} {
        set address [dict create host [dict get $ep host] port [dict get $ep port]]
    }
    return [dict create \
        state [Get $S state] \
        connected [Get $S conn] \
        ready $ready \
        sm_enabled [expr {$ready && [sm::Enabled $S]}] \
        encrypted [expr {[Get $S conn] && [Get $S encrypted]}] \
        cert_exception [expr {[Get $S conn] && [sasl::Exception $S]}] \
        resumable [sm::Resumable $S] \
        csi [expr {$ready && [csi::Offered $S]}] \
        unacked [sm::Unacked $S] \
        pending [llength [Get $S pending]] \
        durable_h [Dget $S sm durable_h 0] \
        attempt [Get $S attempt] \
        retry_in_ms $retry \
        last_error [Get $S last_error] \
        last_heard_ms [Dget $S liveness heard_wall 0] \
        slept [Dget $S liveness slept 0] \
        address $address \
        link [Link $S]]
}

# What the current connection is made of: the stream core's word on the
# transport once the connection is open, the endpoint dialled before, and
# the negotiation's own facts.
proc ::tacky::xmpp::session::session::Link {S} {
    set l [dict create transport "" host "" port 0 direct_tls 0 endpoint_source "" \
        tls_version "" cipher "" channel_binding "" sasl_mechanism "" sasl2 0 fast 0 \
        bind2 0 resumed 0]
    if {![Get $S conn]} { return $l }
    set link [Get $S link]
    if {$link ne ""} {
        foreach k {transport host port direct_tls endpoint_source tls_version cipher} {
            if {[dict exists $link $k]} { dict set l $k [dict get $link $k] }
        }
    } else {
        set ep [Get $S dialled]
        switch -- [expr {$ep eq "" ? "srv" : [dict get $ep kind]}] {
            starttls - directtls {
                dict set l host [dict get $ep host]
                dict set l port [dict get $ep port]
                dict set l direct_tls [expr {[dict get $ep kind] eq "directtls"}]
                dict set l endpoint_source manual
            }
            websocket {
                lassign [UrlHostPort [dict get $ep url]] host port secure
                dict set l host $host
                dict set l port $port
                dict set l direct_tls $secure
                dict set l endpoint_source manual
            }
        }
    }
    if {[Get $S opened] && [dict get $l transport] eq ""} {
        dict set l transport [expr {[Get $S framed] ? "websocket" : "tcp"}]
    }
    set auth [Get $S auth]
    foreach k {channel_binding sasl_mechanism sasl2 fast bind2} {
        if {[dict exists $auth $k]} { dict set l $k [dict get $auth $k] }
    }
    dict set l resumed [expr {[Get $S ready] && [Get $S resumed]}]
    return $l
}

# The host and port of a WebSocket URL and whether it is wss://; "" and 0
# for what it does not say.
proc ::tacky::xmpp::session::session::UrlHostPort {url} {
    set secure 0
    set rest $url
    if {[regexp {^([A-Za-z][A-Za-z0-9+.-]*)://(.*)$} $url -> scheme rest]} {
        set secure [string equal -nocase $scheme wss]
    }
    set authority [lindex [split $rest "/?#"] 0]
    set authority [lindex [split $authority @] end]
    set default [expr {$secure ? 443 : 80}]
    if {[string index $authority 0] eq "\["} {
        set close [string first "\]" $authority]
        if {$close < 0} { return [list [string range $authority 1 end] $default $secure] }
        set host [string range $authority 1 [expr {$close - 1}]]
        set after [string range $authority [expr {$close + 1}] end]
        set port $default
        if {[string index $after 0] eq ":" && [string is entier -strict [string range $after 1 end]]} {
            set port [string range $after 1 end]
        }
        return [list $host $port $secure]
    }
    set i [string last : $authority]
    if {$i >= 0} {
        set p [string range $authority [expr {$i + 1}] end]
        set host [string range $authority 0 [expr {$i - 1}]]
        if {![string is entier -strict $p]} { set p $default }
        return [list $host $p $secure]
    }
    return [list $authority $default $secure]
}
