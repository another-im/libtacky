# XEP-0047 In-Band Bytestreams, the IQ form only: the transport XEP-0234 makes
# mandatory (XEP-0261), and the floor a Jingle file transfer falls to when ICE
# fails (JINGLE-FT.md 0.3, 3.4). Slow by design -- one 4 KiB block per IQ
# round trip, base64 on the wire -- and never chosen when anything else works.
#
# Two sides, two tables. A stream this client opens (`open`) lives in Out
# until `close` or a refusal; one a peer opens lives in In, but only if the
# caller registered a handler for its sid first (`handler`), which is how the
# Jingle side says "this sid was negotiated, let it through": an <open/> for a
# sid nobody expects is answered not-acceptable and never seen in Tcl. The
# handler is told `open` and answers with `accept` or `refuse`; then `data`
# per block, `close`, or `error` (a wrong seq, a disconnect).
#
#   $client ibb open    -to FULL -sid S ?-block-size 4096? -command {cb ok|err ?reason?} \
#       ?-events {cb EVENT -sid S}?
#       ;# -events hears `close` when the peer closes the stream we are
#       ;# sending on (XEP-0047 2.3 lets either side close it); the stream
#       ;# is gone then, and a `send` on it is an error
#   $client ibb send    -sid S -bytes B ?-command {cb ok|err ?reason?}?
#       ;# one block; at most one in flight per stream (the IQ result is the
#       ;# ack), a second before the first is answered is an error
#   $client ibb close   -sid S ?-command {cb ok|err}?
#   $client ibb handler -sid S ?-peer FULL? -command {cb EVENT -sid S ?-key value ...?}
#       ;# -peer: only FULL may open the stream (anyone else is not-acceptable);
#       ;# a second handler for a sid already held is an error, not a takeover
#       ;# events: open  -from FULL -block-size N   (answer with accept|refuse)
#       ;#         data  -bytes B -seq N
#       ;#         close
#       ;#         error -reason R                    (the stream is gone)
#   $client ibb accept  -sid S
#   $client ibb refuse  -sid S
#   $client ibb forget  -sid S     ;# drop a handler that never saw an open
#
# Sequence numbers start at 0 and wrap at 65535 (XEP-0047 2.2). A block out
# of order ends the stream on both sides: unexpected-request and a <close/>
# to the sender, `error` to the handler. An error to a block we sent closes
# our stream the same way (XEP-0047 2.2: the sender MUST close it). A
# disconnect fails every stream with `disconnected`.
# The <message/> form of the XEP is not spoken; an <open stanza='message'/>
# is refused.

tacky::type tacky_ibb {
    typevariable NS http://jabber.org/protocol/ibb
    typevariable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas
    typevariable DEFAULT_BLOCK 4096
    # XEP-0047 4: a block-size above 65535 is refused with resource-constraint;
    # the base64 of one block has to fit an IQ a server will carry.
    typevariable MAX_BLOCK 65535

    option -client -readonly yes

    variable client
    variable Out   ;# sid -> dict: peer block seq inflight(0|1) events
    variable In    ;# sid -> dict: cmd peer block seq state(waiting|offered|open)

    constructor args {
        $self configurelist $args
        set client $options(-client)
        array set Out {}
        array set In {}
        $client iq handler set $NS [mymethod OnIq]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client caps addFeature $NS
    }

    destructor {
        catch {$client iq unhandler set $NS}
    }

    # =====================================================================
    # The sending side
    # =====================================================================

    method open {args} {
        array set opts [list -to "" -sid "" -block-size $DEFAULT_BLOCK -command "" -events ""]
        array set opts $args
        set sid $opts(-sid)
        set to $opts(-to)
        set block $opts(-block-size)
        if {$sid eq "" || $to eq ""} { error "ibb open: -to and -sid required" }
        if {![string is integer -strict $block] || $block < 1 || $block > $MAX_BLOCK} {
            error "ibb open: -block-size must be 1..$MAX_BLOCK"
        }
        if {[info exists Out($sid)]} { error "ibb open: stream $sid already open" }
        set Out($sid) [dict create peer $to block $block seq 0 inflight 0 \
            events $opts(-events)]
        $client iq request -type set -to $to \
            -payload [j open -ns $NS -block-size $block -sid $sid -stanza iq] \
            -command [mymethod OnOpened $sid $opts(-command)]
    }

    method OnOpened {sid cmd stanza} {
        if {![info exists Out($sid)]} return
        if {[xsearch $stanza -get @type] eq "error"} {
            unset Out($sid)
            $self Callback $cmd err [$self ErrorText $stanza]
            return
        }
        $self Callback $cmd ok
    }

    method send {args} {
        array set opts {-sid "" -bytes "" -command ""}
        array set opts $args
        set sid $opts(-sid)
        if {![info exists Out($sid)]} { error "ibb send: no open stream $sid" }
        set st $Out($sid)
        if {[dict get $st inflight]} { error "ibb send: a block of $sid is still in flight" }
        set bytes $opts(-bytes)
        if {[string length $bytes] > [dict get $st block]} {
            error "ibb send: block of [string length $bytes] bytes exceeds block-size [dict get $st block]"
        }
        set seq [dict get $st seq]
        dict set Out($sid) seq [expr {($seq + 1) % 65536}]
        dict set Out($sid) inflight 1
        $client iq request -type set -to [dict get $st peer] \
            -payload [j data -ns $NS -sid $sid -seq $seq \
                -body [binary encode base64 $bytes]] \
            -command [mymethod OnSent $sid $opts(-command)]
    }

    method OnSent {sid cmd stanza} {
        if {![info exists Out($sid)]} return
        dict set Out($sid) inflight 0
        if {[xsearch $stanza -get @type] eq "error"} {
            # XEP-0047 2.2: an error to a block ends the stream, and the
            # sender MUST close it.
            set peer [dict get $Out($sid) peer]
            unset Out($sid)
            $self SendClose $peer $sid
            $self Callback $cmd err [$self ErrorText $stanza]
            return
        }
        $self Callback $cmd ok
    }

    method close {args} {
        array set opts {-sid "" -command ""}
        array set opts $args
        set sid $opts(-sid)
        if {![info exists Out($sid)]} { error "ibb close: no open stream $sid" }
        set peer [dict get $Out($sid) peer]
        unset Out($sid)
        $self SendClose $peer $sid $opts(-command)
    }

    method SendClose {peer sid {cmd ""}} {
        $client iq request -type set -to $peer \
            -payload [j close -ns $NS -sid $sid] \
            -command [mymethod OnClosed $cmd]
    }

    method OnClosed {cmd stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            $self Callback $cmd err [$self ErrorText $stanza]
        } else {
            $self Callback $cmd ok
        }
    }

    # =====================================================================
    # The receiving side
    # =====================================================================

    method handler {args} {
        array set opts {-sid "" -peer "" -command ""}
        array set opts $args
        if {$opts(-sid) eq "" || $opts(-command) eq ""} {
            error "ibb handler: -sid and -command required"
        }
        # The sid is the peer's word: a second session naming a sid a live
        # one holds would otherwise take its stream over, bytes and all.
        if {[info exists In($opts(-sid))]} {
            error "ibb handler: stream $opts(-sid) is already expected"
        }
        set In($opts(-sid)) [dict create cmd $opts(-command) peer "" \
            expect $opts(-peer) block 0 seq 0 state waiting pending ""]
    }

    method forget {args} {
        array set opts {-sid ""}
        array set opts $args
        unset -nocomplain In($opts(-sid))
    }

    method accept {args} {
        array set opts {-sid ""}
        array set opts $args
        set sid $opts(-sid)
        if {![info exists In($sid)] || [dict get $In($sid) state] ne "offered"} {
            error "ibb accept: no offered stream $sid"
        }
        set st $In($sid)
        dict set In($sid) state open
        dict set In($sid) pending ""
        $self Ack [dict get $st pending]
    }

    method refuse {args} {
        array set opts {-sid ""}
        array set opts $args
        set sid $opts(-sid)
        if {![info exists In($sid)] || [dict get $In($sid) state] ne "offered"} {
            error "ibb refuse: no offered stream $sid"
        }
        set st $In($sid)
        unset In($sid)
        $self IqError [dict get $st pending] not-acceptable
    }

    method OnIq {stanza} {
        set from [xsearch $stanza -get @from]
        set node [xsearch $stanza 0 -get node]
        set sid [xsearch $node -get @sid]
        switch -- [dict get $node tag] {
            open  { $self OnOpen  $stanza $node $sid $from }
            data  { $self OnData  $stanza $node $sid $from }
            close { $self OnClose $stanza $node $sid $from }
            default { $self IqError $stanza bad-request }
        }
    }

    method OnOpen {stanza node sid from} {
        set block [xsearch $node -get @block-size]
        set form [xsearch $node -get @stanza]
        if {$sid eq "" || ![string is integer -strict $block] || $block < 1} {
            $self IqError $stanza bad-request
            return
        }
        if {$block > $MAX_BLOCK} {
            $self IqError $stanza resource-constraint
            return
        }
        # The message form is not spoken (the header).
        if {$form ne "" && $form ne "iq"} {
            $self IqError $stanza not-acceptable
            return
        }
        if {![info exists In($sid)] || [dict get $In($sid) state] ne "waiting"} {
            $self IqError $stanza not-acceptable
            return
        }
        # A handler that named its peer (the Jingle session's) takes the
        # stream from that peer only.
        set expect [dict get $In($sid) expect]
        if {$expect ne "" && [jid norm $from] ne [jid norm $expect]} {
            $self IqError $stanza not-acceptable
            return
        }
        dict set In($sid) peer $from
        dict set In($sid) block $block
        dict set In($sid) seq 0
        dict set In($sid) state offered
        dict set In($sid) pending $stanza
        $self Event $sid open -from $from -block-size $block
    }

    method OnData {stanza node sid from} {
        if {![info exists In($sid)] || [dict get $In($sid) state] ne "open"} {
            $self IqError $stanza item-not-found
            return
        }
        set st $In($sid)
        # Whoever opened the stream is the only one who may fill it.
        if {[jid norm $from] ne [jid norm [dict get $st peer]]} {
            $self IqError $stanza not-authorized
            return
        }
        set seq [xsearch $node -get @seq]
        if {![string is integer -strict $seq] || $seq != [dict get $st seq]} {
            unset In($sid)
            $self IqError $stanza unexpected-request
            $self SendClose [dict get $st peer] $sid
            $self EventTo $st $sid error -reason "block out of order (seq $seq, expected [dict get $st seq])"
            return
        }
        if {[catch {binary decode base64 -strict [xsearch $node -get body]} bytes]} {
            unset In($sid)
            $self IqError $stanza bad-request
            $self SendClose [dict get $st peer] $sid
            $self EventTo $st $sid error -reason "block is not base64"
            return
        }
        if {[string length $bytes] > [dict get $st block]} {
            unset In($sid)
            $self IqError $stanza bad-request
            $self SendClose [dict get $st peer] $sid
            $self EventTo $st $sid error -reason "block larger than the negotiated size"
            return
        }
        dict set In($sid) seq [expr {($seq + 1) % 65536}]
        $self Ack $stanza
        $self Event $sid data -bytes $bytes -seq $seq
    }

    method OnClose {stanza node sid from} {
        # A close of the stream we send on: the peer is done with it (a
        # receiver that has what it wants, or gives up). Only the peer we
        # opened it to may end it.
        if {[info exists Out($sid)]
                && (![info exists In($sid)] || [dict get $In($sid) state] ne "open")} {
            set st $Out($sid)
            if {[jid norm $from] ne [jid norm [dict get $st peer]]} {
                $self IqError $stanza not-authorized
                return
            }
            unset Out($sid)
            $self Ack $stanza
            $self EventTo [dict create cmd [dict get $st events]] $sid close
            return
        }
        if {![info exists In($sid)] || [dict get $In($sid) state] ne "open"} {
            $self IqError $stanza item-not-found
            return
        }
        set st $In($sid)
        if {[jid norm $from] ne [jid norm [dict get $st peer]]} {
            $self IqError $stanza not-authorized
            return
        }
        unset In($sid)
        $self Ack $stanza
        $self EventTo $st $sid close
    }

    # The stream is gone with the connection; the sides that were waiting
    # hear so once each.
    method OnDisconnect {args} {
        foreach sid [array names In] {
            set st $In($sid)
            unset In($sid)
            if {[dict get $st state] ne "waiting"} {
                $self EventTo $st $sid error -reason disconnected
            }
        }
        array unset Out
        array set Out {}
    }

    # =====================================================================
    # Helpers
    # =====================================================================

    method Event {sid event args} {
        if {![info exists In($sid)]} return
        $self EventTo $In($sid) $sid $event {*}$args
    }

    method EventTo {st sid event args} {
        set cmd [dict get $st cmd]
        if {$cmd eq ""} return
        if {[catch {{*}$cmd $event -sid $sid {*}$args} err]} {
            jlog warn "ibb handler for $sid failed on $event: $err"
        }
    }

    method Callback {cmd args} {
        if {$cmd eq ""} return
        if {[catch {{*}$cmd {*}$args} err]} {
            jlog warn "ibb callback failed: $err"
        }
    }

    method Ack {stanza} {
        lassign [xsearch $stanza -get {@from @id}] from id
        set ackArgs [list -type result -id $id]
        if {$from ne ""} { lappend ackArgs -to $from }
        $client write [j iq {*}$ackArgs]
    }

    method IqError {stanza condition} {
        set payload [j error -type cancel {
            j $condition -ns $NS_STANZAS
        }]
        $client iq respond -type error -for $stanza -payload $payload
    }

    # The condition of an error result, or "timeout"/"error" when none.
    method ErrorText {stanza} {
        set err [xsearch $stanza error -get node]
        if {$err eq ""} { return error }
        foreach c [dict get $err children] {
            if {[dict get $c ns] eq $NS_STANZAS} { return [dict get $c tag] }
        }
        return error
    }
}
