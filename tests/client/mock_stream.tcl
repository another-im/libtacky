# mock_stream.tcl - a stand-in for `tacky::core::stream` (the stream core's
# binding in ext/core), so the Tcl session in tacky/xmpp/session/ is
# tested without a socket: the test plays the server by delivering the
# events the core would (open, header, element, footer, cert, log, closed)
# and reads what the session wrote. The commands and the event shapes are
# those tacky/xmpp/session/README.md gives for the binding.
#
#   mockstream::install / mockstream::uninstall
#       put the mock in place of ::tacky::core::stream (the real one, when loaded,
#       is renamed aside and comes back on uninstall)
#   mockstream::clock virtual|real
#       virtual (the default): the process's clock (tacky::clock) is frozen
#       and `tacky::core::stream now` and the wall clock the session reads
#       are read from it, so the test moves both, and every timer of the
#       library, with mockstream::advance; real: `now` is milliseconds since
#       install and tacky::clock is thawed
#   mockstream::advance MS
#       move the virtual clock (tacky::clock advance: the library's timers
#       due on the way run) and let every session look at its deadlines, as
#       a timer firing would, at each one on the way
#   mockstream::jump MS
#       move the virtual clock by MS and run nothing (tacky::clock shift)
#   mockstream::wall MS
#       move only the session's wall clock, by MS (a process that slept)
#   mockstream::last                 the most recently made handle
#   mockstream::handles              every live handle
#   mockstream::config H             the dict `connect` was given
#   mockstream::calls H              the commands called on it, in order
#   mockstream::headers H            the ATTRS of every `open`, in order
#   mockstream::sent H               the nodes sent and not yet taken; take
#                                    clears them
#   mockstream::take H               the same, and forget them
#   mockstream::wire H               what reached the wire since the last call
#                                    (a write is queued by the call and goes
#                                    out once the event loop turns), as
#                                    XML text: a header as <stream:stream ...>
#                                    (or <open/>), each element as
#                                    tacky::core::xml::write has it, a close as
#                                    </stream:stream>; forgets them
#   mockstream::binding H TYPE BYTES what `binding` answers (else UNAVAILABLE)
#   mockstream::limit H              what `limit` set last ("" never; 0 none):
#                                    a `send` longer written is ARG, as the
#                                    core refuses it
#   mockstream::onsend H CMD         {*}CMD H NODE after every element sent: a
#                                    scripted server answering as it goes
#   mockstream::bytes H              the core read bytes now and has not
#                                    delivered them (stats' last_read_ms)
#   mockstream::outbox H ?BYTES?    stats' queued_out: BYTES sets it (a link
#                                    that drained, or not) and from then on
#                                    every element sent adds its length, as
#                                    the core's outbox does on a link that
#                                    does not drain by itself; alone, what
#                                    it is now (0 until set)
#   mockstream::closing H auto|manual  auto (the default): `close` is
#                                    answered with `closed` from the event
#                                    loop, as the core does after its grace
#   mockstream::stalled H ?0|1?      1: the server reads nothing more, so a
#                                    polite close never finishes and
#                                    `finish` answers 0 (its bound hit,
#                                    the virtual clock moved by it);
#                                    alone, what it is
#   mockstream::finishes             the MS of every `finish` called since
#                                    the last look, in order; forgets them
#
# The server's side, each delivered at once through the handle's -command
# (the binding delivers from the event loop; the session takes either):
#   mockstream::opened H ?LINK?      `open`: the connection is up. LINK is
#                                    merged over a STARTTLS-on-5222 link
#                                    under TLS 1.3
#   mockstream::header H ?ATTRS?     the server's header: from example.test,
#                                    version 1.0, id s1, xmlns jabber:client
#                                    unless ATTRS says otherwise
#   mockstream::element H XML|NODE   one element; text is parsed with
#                                    tacky::core::xml::parse (the stream's default
#                                    namespace is jabber:client, so a stanza
#                                    written without xmlns gets it)
#   mockstream::features H XML       <stream:features>XML</stream:features>
#   mockstream::footer H ?NODE?      the server closed its stream
#   mockstream::cert H REPORT        a certificate was refused
#   mockstream::log H LEVEL TEXT
#   mockstream::closed H ?REASON? ?TEXT?   the end (eof by default)
package provide tacky::mockstream 0.1
package require tacky::core
package require tacky::core::clock

namespace eval mockstream {
    variable Installed 0
    variable N 0
    variable Last ""
    # handle -> dict: command config calls out opened closed binding onsend
    # closing headers
    variable H
    array set H {}
    variable Virtual 1
    # The virtual clock: `now` is tacky::clock's milliseconds less Epoch, so
    # it starts at 1000 and the wall clock at Epoch + 1000.
    variable Epoch 1700000000000
    variable Base 0
    # How far the wall clock the session reads is ahead of the real one.
    variable WallOffset 0
    variable Subs {new connect open send limit close binding info stats finish destroy now}
    variable NS_STREAM http://etherx.jabber.org/streams
    # Text written on handles destroyed before a test read it.
    variable Orphans ""
    # The MS of every `finish`, for mockstream::finishes.
    variable Finishes {}
}

proc mockstream::install {} {
    namespace eval ::tacky::xmpp::session::liveness {}
    variable Installed
    variable Base
    variable Last
    variable WallOffset
    if {$Installed} return
    if {[info commands ::tacky::core::stream] ne ""} {
        rename ::tacky::core::stream ::tacky::stream__real
    }
    proc ::tacky::core::stream {sub args} { tailcall ::mockstream::Cmd $sub {*}$args }
    set Base [::clock milliseconds]
    variable Virtual
    if {$Virtual} { Freeze }
    set Last ""
    set WallOffset 0
    # The session reads the wall clock through this command, so a test can
    # make a process look as if it slept.
    set ::tacky::xmpp::session::liveness::WallCmd ::mockstream::Wall
    # No jitter on the backoff (liveness.tcl Draw): the suites read its
    # entries as configured; a test of the jitter sets its own.
    set ::tacky::xmpp::session::liveness::DrawCmd ::mockstream::Draw
    # No ping 5 s after a bind (liveness.tcl ROUTE_ASK) in the suites that
    # count what goes out over minutes; its own tests turn it on.
    set ::tacky::xmpp::session::liveness::ROUTE_ASK 0
    set Installed 1
}

proc mockstream::Draw {max} { return 0 }

proc mockstream::uninstall {} {
    variable Installed
    variable H
    if {!$Installed} return
    rename ::tacky::core::stream {}
    if {[info commands ::tacky::stream__real] ne ""} {
        rename ::tacky::stream__real ::tacky::core::stream
    }
    set ::tacky::xmpp::session::liveness::WallCmd {tacky::clock milliseconds}
    set ::tacky::xmpp::session::liveness::DrawCmd {}
    set ::tacky::xmpp::session::liveness::ROUTE_ASK 5000
    # Real time again: no mock, no virtual clock (a timer still waiting is
    # handed to the real loop).
    tacky::clock thaw
    array unset H
    set Installed 0
}

proc mockstream::clock {mode} {
    variable Virtual
    set Virtual [expr {$mode eq "virtual"}]
    if {$Virtual} { Freeze } else { tacky::clock thaw }
}

# The process's clock frozen, at the virtual clock's start unless it is
# frozen already (a suite's tests run on one clock, as they always did).
proc mockstream::Freeze {} {
    variable Epoch
    if {![tacky::clock frozen]} { tacky::clock freeze [expr {($Epoch + 1000) * 1000}] }
}

proc mockstream::Now {} {
    variable Virtual
    variable Epoch
    variable Base
    if {$Virtual} { return [expr {[tacky::clock milliseconds] - $Epoch}] }
    return [expr {[::clock milliseconds] - $Base}]
}

proc mockstream::Wall {} {
    variable WallOffset
    variable Virtual
    if {$Virtual} { return [expr {[tacky::clock milliseconds] + $WallOffset}] }
    return [expr {[::clock milliseconds] + $WallOffset}]
}

proc mockstream::advance {ms} {
    set end [expr {[Now] + $ms}]
    set live ::tacky::xmpp::session::liveness
    if {[info commands ${live}::TickAll] eq ""} {
        tacky::clock advance $ms
        return
    }
    # One long step would read as a process that slept.
    for {set n 0} {[Now] < $end && $n < 100000} {incr n} {
        set next $end
        foreach S [array names ::tacky::xmpp::session::State] {
            if {[catch {${live}::Soonest $S} at] || $at eq ""} continue
            if {$at < $next} { set next $at }
        }
        tacky::clock advance [expr {max($next, [Now] + 1) - [Now]}]
        if {[Now] < $end} { ${live}::TickAll }
    }
    if {[Now] < $end} { tacky::clock advance [expr {$end - [Now]}] }
    ${live}::TickAll
}

proc mockstream::jump {ms} {
    tacky::clock shift $ms
}

proc mockstream::wall {ms} {
    variable WallOffset
    incr WallOffset $ms
}

proc mockstream::Fail {code msg} {
    set n [dict get {ARG -1 STATE -2 CLOSED -3 UNAVAILABLE -5 BAD_HANDLE -1} $code]
    return -code error -level 2 -errorcode [list TACKY tacky::core $n $code] $msg
}

proc mockstream::Cmd {sub args} {
    variable H
    variable N
    variable Last
    variable Subs
    if {$sub ni $Subs} {
        Fail ARG "unknown or ambiguous subcommand \"$sub\": must be [join $Subs {, }]"
    }
    switch -- $sub {
        new {
            if {[llength $args] != 2 || [lindex $args 0] ne "-command"} {
                Fail ARG "wrong # args: should be \"tacky::core::stream new -command prefix\""
            }
            set h tackystream[incr N]
            set H($h) [dict create command [lindex $args 1] config {} calls new \
                out {} queue {} flush "" opened 0 closed 0 binding {} onsend {} closing auto \
                headers {} link {} limit {} outq 0 counting 0 stalled 0]
            set Last $h
            return $h
        }
        now { return [Now] }
    }
    set h [lindex $args 0]
    if {![info exists H($h)]} { Fail BAD_HANDLE "no such stream: $h" }
    dict lappend H($h) calls $sub
    switch -- $sub {
        connect {
            if {[dict get $H($h) config] ne ""} { Fail STATE "connect: already connected" }
            set cfg [lindex $args 1]
            if {![dict exists $cfg domain] || [dict get $cfg domain] eq ""} {
                Fail ARG "connect: no domain"
            }
            dict set H($h) config $cfg
            return
        }
        open {
            if {[dict get $H($h) link] eq ""} { Fail STATE "open: the stream is not connected" }
            if {[dict get $H($h) closed]} { Fail CLOSED "open: the connection has ended" }
            set attrs [lindex $args 1]
            dict set H($h) opened 1
            dict lappend H($h) headers $attrs
            Queue $h [list open $attrs]
            return
        }
        send {
            if {[dict get $H($h) closed]} { Fail CLOSED "send: the connection has ended" }
            if {![dict get $H($h) opened]} { Fail STATE "send: the stream is not open" }
            set node [lindex $args 1]
            if {![dict exists $node tag] || [dict get $node tag] eq ""} {
                Fail ARG "node has no tag"
            }
            if {[catch {Xml $node} xml]} { Fail ARG $xml }
            set len [string length [encoding convertto utf-8 $xml]]
            set max [dict get $H($h) limit]
            if {$max ne "" && $max > 0 && $len > $max} {
                Fail ARG "send: the element is $len bytes written, over the $max this stream's server accepts in one element"
            }
            Queue $h [list send $node]
            if {[dict get $H($h) counting]} { dict incr H($h) outq $len }
            set cmd [dict get $H($h) onsend]
            if {$cmd ne ""} { {*}$cmd $h $node }
            return [string length [encoding convertto utf-8 $xml]]
        }
        limit {
            set n [lindex $args 1]
            if {[llength $args] != 2 || ![string is entier -strict $n] || $n < 0} {
                Fail ARG "limit: bytes must be a count, 0 for none"
            }
            dict set H($h) limit $n
            return
        }
        close {
            # As tacky_stream_close: before connect STATE, after the end
            # CLOSED. Polite on an open connection, what is queued goes out
            # and the footer behind it; else the connection is cut and what
            # was queued and not written is lost.
            set polite [expr {[llength $args] > 1 ? [lindex $args 1] : 1}]
            if {[dict get $H($h) config] eq ""} { Fail STATE "close: not connected" }
            if {[dict get $H($h) closed]} { Fail CLOSED "close: the connection has ended" }
            if {$polite && [dict get $H($h) link] ne ""} {
                Queue $h [list close [dict get $H($h) opened]]
            } else {
                dict set H($h) queue {}
            }
            dict set H($h) closed 1
            if {[dict get $H($h) closing] eq "auto"} {
                after 0 [list ::mockstream::Deliver $h closed [dict create reason eof text "closed by the host"]]
            }
            return
        }
        binding {
            set type [lindex $args 1]
            if {$type ni {exporter tls12-exporter end-point}} {
                Fail ARG "binding: expected exporter, tls12-exporter or end-point"
            }
            if {![dict exists $H($h) binding $type]} {
                Fail UNAVAILABLE "binding: $type is not available on this connection"
            }
            return [dict get $H($h) binding $type]
        }
        info {
            if {[dict get $H($h) link] eq ""} { Fail STATE "info: not connected" }
            return [dict get $H($h) link]
        }
        stats {
            set lr [expr {[dict exists $H($h) last_read] ? [dict get $H($h) last_read] : 0}]
            return [dict create bytes_in 0 bytes_out 0 last_read_ms $lr queued_out [dict get $H($h) outq]]
        }
        finish {
            # As tacky_stream_finish: a polite close under way finishes --
            # what was queued and the footer go out now, not on the next
            # turn of the loop -- unless the server reads nothing
            # (stalled), when the bound passes and 0 says so. Nothing to
            # finish is 1 at once.
            variable Finishes
            set ms [lindex $args 1]
            if {![string is entier -strict $ms] || $ms < 0} {
                Fail ARG "finish: ms must be a count of milliseconds"
            }
            lappend Finishes $ms
            set closing 0
            foreach item [dict get $H($h) queue] {
                if {[lindex $item 0] eq "close"} { set closing 1 }
            }
            if {!$closing} { return 1 }
            if {[dict get $H($h) stalled]} {
                # The bound passes as it would have, blocked.
                variable Virtual
                if {$Virtual} { tacky::clock shift $ms }
                return 0
            }
            set f [dict get $H($h) flush]
            if {$f ne ""} { after cancel $f }
            Flush $h
            return 1
        }
        destroy {
            # What reached the wire and nobody read yet stays readable;
            # what was queued and never written is lost, as on a real cut.
            variable Orphans
            append Orphans [wire $h]
            set f [dict get $H($h) flush]
            if {$f ne ""} { after cancel $f }
            unset H($h)
            return
        }
    }
}

# The text of one element as it would go out: the stream's default
# namespace for a root that names none.
proc mockstream::Xml {node} {
    if {![dict exists $node ns] || [dict get $node ns] eq ""} {
        dict set node ns jabber:client
    }
    foreach k {attrs body tail children} {
        if {![dict exists $node $k]} { dict set node $k {} }
    }
    return [tacky::core::xml::write $node]
}

# Writes are the I/O thread's: queued by the call and on the wire once the
# event loop has turned (Flush), so a cut right behind a send loses it as
# the real connection would.
proc mockstream::Queue {h item} {
    variable H
    dict lappend H($h) queue $item
    if {[dict get $H($h) flush] eq ""} {
        dict set H($h) flush [after 0 [list ::mockstream::Flush $h]]
    }
}

proc mockstream::Flush {h} {
    variable H
    if {![info exists H($h)]} return
    dict set H($h) flush ""
    dict set H($h) out [concat [dict get $H($h) out] [dict get $H($h) queue]]
    dict set H($h) queue {}
}

proc mockstream::Deliver {h kind data} {
    variable H
    if {![info exists H($h)]} return
    {*}[dict get $H($h) command] $h $kind $data
}

proc mockstream::last {} { variable Last; return $Last }
proc mockstream::limit {h} { variable H; return [dict get $H($h) limit] }
proc mockstream::handles {} { variable H; return [lsort -dictionary [array names H]] }
proc mockstream::config {h} { variable H; return [dict get $H($h) config] }
proc mockstream::calls {h} { variable H; return [dict get $H($h) calls] }
proc mockstream::headers {h} { variable H; return [dict get $H($h) headers] }
proc mockstream::exists {h} { variable H; return [info exists H($h)] }
proc mockstream::binding {h type bytes} { variable H; dict set H($h) binding $type $bytes }
# The core read bytes now (stats' last_read_ms) that it has not delivered.
proc mockstream::bytes {h} { variable H; dict set H($h) last_read [Now] }
proc mockstream::onsend {h cmd} { variable H; dict set H($h) onsend $cmd }
proc mockstream::closing {h how} { variable H; dict set H($h) closing $how }
proc mockstream::stalled {h args} {
    variable H
    if {[llength $args]} { dict set H($h) stalled [lindex $args 0] }
    return [dict get $H($h) stalled]
}
proc mockstream::finishes {} {
    variable Finishes
    set l $Finishes
    set Finishes {}
    return $l
}
proc mockstream::outbox {h args} {
    variable H
    if {[llength $args]} {
        dict set H($h) outq [lindex $args 0]
        dict set H($h) counting 1
    }
    return [dict get $H($h) outq]
}

proc mockstream::sent {h} {
    variable H
    set nodes {}
    foreach item [concat [dict get $H($h) out] [dict get $H($h) queue]] {
        if {[lindex $item 0] eq "send"} { lappend nodes [lindex $item 1] }
    }
    return $nodes
}

proc mockstream::take {h} {
    variable H
    set nodes [sent $h]
    dict set H($h) out {}
    dict set H($h) queue {}
    return $nodes
}

# What destroyed handles had written and nobody read; forgets it.
proc mockstream::orphans {} {
    variable Orphans
    set t $Orphans
    set Orphans ""
    return $t
}

proc mockstream::wire {h} {
    variable H
    if {![info exists H($h)]} { return "" }
    set text ""
    foreach item [dict get $H($h) out] {
        lassign $item what data
        switch -- $what {
            open {
                set ws [expr {[dict get $H($h) config] ne "" && [dict exists $H($h) config endpoint]
                              && [dict get $H($h) config endpoint] eq "websocket"}]
                set a ""
                dict for {k v} $data {
                    if {$k eq "xmlns"} continue
                    if {[llength $k] == 2} { set k xml:[lindex $k 1] }
                    append a " $k='$v'"
                }
                if {$ws} {
                    append text "<open xmlns='urn:ietf:params:xml:ns:xmpp-framing'$a/>"
                } else {
                    set ns jabber:client
                    if {[dict exists $data xmlns]} { set ns [dict get $data xmlns] }
                    append text "<stream:stream xmlns='$ns' xmlns:stream='http://etherx.jabber.org/streams'$a>"
                }
            }
            send  { append text [Xml $data] }
            close { if {$data} { append text "</stream:stream>" } }
        }
    }
    dict set H($h) out {}
    return $text
}

# -- the server's side --------------------------------------------------------

proc mockstream::opened {h {link {}}} {
    variable H
    set l [dict create transport tcp host 127.0.0.1 port 5222 endpoint_source manual \
        tls_version TLSv1.3 cipher TLS13_AES_128_GCM_SHA256 direct_tls 0 encrypted 1 \
        exception 0 pinned 0 opened 0 \
        certificate [dict create host example.test reason "" detail "" subject CN=example.test \
            issuer CN=test sha256 "" not_before 0 not_after 0]]
    set l [dict merge $l $link]
    dict set H($h) link $l
    if {[dict exists $l opened] && [dict get $l opened]} { dict set H($h) opened 1 }
    Deliver $h open $l
}

proc mockstream::header {h {attrs {}}} {
    variable NS_STREAM
    variable H
    set ws [expr {[dict exists $H($h) config endpoint] && [dict get $H($h) config endpoint] eq "websocket"}]
    set a [dict merge [dict create from example.test id s1 version 1.0 xmlns jabber:client] $attrs]
    if {$ws} {
        set node [dict create tag open ns urn:ietf:params:xml:ns:xmpp-framing attrs $a body {} tail {} children {}]
    } else {
        set node [dict create tag stream ns $NS_STREAM attrs $a body {} tail {} children {}]
    }
    if {[dict exists $attrs tag]} {
        # A test that wants a header that is no stream at all.
        set node [dict merge $node $attrs]
        dict unset node attrs from
    }
    Deliver $h header $node
}

# Parse text the way the stream would read it: `stream:` bound to the
# streams namespace and jabber:client the default.
proc mockstream::Parse {xml} {
    variable NS_STREAM
    set wrapped "<w xmlns='jabber:client' xmlns:stream='$NS_STREAM'>$xml</w>"
    set w [tacky::core::xml::parse $wrapped]
    set kids [dict get $w children]
    if {[llength $kids] != 1} { error "mockstream: expected one element in $xml" }
    set node [lindex $kids 0]
    dict set node tail ""
    return $node
}

proc mockstream::element {h what} {
    if {[string index [string trimleft $what] 0] eq "<"} {
        set what [Parse $what]
    }
    Deliver $h element $what
}

proc mockstream::features {h xml} {
    element $h "<stream:features>$xml</stream:features>"
}

proc mockstream::footer {h {node ""}} { Deliver $h footer $node }
proc mockstream::cert {h report} { Deliver $h cert $report }
proc mockstream::log {h level text} { Deliver $h log [dict create level $level text $text] }

proc mockstream::closed {h {reason eof} {text "the server closed the connection"}} {
    variable H
    if {[info exists H($h)]} { dict set H($h) closed 1 }
    Deliver $h closed [dict create reason $reason text $text]
}
