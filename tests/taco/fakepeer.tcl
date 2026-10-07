# fakepeer.tcl - an in-process XMPP peer for driving the `tackycore` connection
# extension and the `conn` type above it, with no network and nothing external.
#
# The Tcl twin of native/tacky-xmpp/src/fakepeer.rs: it listens on a
# loopback port and plays the server side of exactly what the client
# negotiates -- stream headers, SCRAM-SHA-256 verified for real (tcllib
# sha256, one PBKDF2 iteration, which the client accepts), resource binding,
# XEP-0198 enable / resume / <r/> / <a/> -- then hands stanzas both ways to the
# test. One connection at a time. No TLS (it never offers <starttls/>) and no
# PLAIN (the client refuses PLAIN in the clear).
#
#   fakepeer create ::peer ?-username me? ?-password secret? ?-domain example.test?
#                          ?-offer-sm 1? ?-answer-r 1? ?-refuse-enable 0?
#                          ?-refuse-resume 0? ?-features {XML...}?
#                          ?-post-features {XML...}?
#   $peer port                       the loopback port to dial
#   $peer send TYPE ?-attr val ...? ?script?
#                                    build a message, presence or iq with the
#                                    `j` DSL (the script runs in the caller's
#                                    frame, as with `j` itself) and send it;
#                                    returns the node
#   $peer send-xml XML               write to the client verbatim, for wire-level
#                                    cases `j` cannot spell (tail text, entities)
#   $peer ack H                      send <a h='H'/>
#   $peer request-ack                send <r/>
#   $peer drop ?lost?                cut the TCP connection, keeping SM state so
#                                    the client can resume; the count of client
#                                    stanzas handled is lowered by `lost` first
#   $peer close                      </stream:stream> and close
#   $peer wait TYPE ?timeoutMs?      the next recorded event of TYPE (glob), or ""
#   $peer forget                     skip everything recorded so far, so the next
#                                    wait only sees what happens from now on
#   $peer events                     everything recorded so far
#   $peer send-stanza XML            write a stanza verbatim, counted toward
#                                    the server's outbound h like `send`
#   $peer sid                        the current SM session id ("" before
#                                    <enabled/>); $peer sent-count and
#                                    $peer handled-count read the two counters
#   $peer drop-after-write ?lost?    cut the connection right after the next
#                                    byte goes out (a mid-stanza loss)
#
# The server side of XEP-0198 that the suites did not need until the chaos
# harness (chaospeer.tcl), all opt-in:
#   -replay 1                keep every stanza sent under SM until the client's
#                            <a h='N'/> covers it, and on <resume h='H'/> send
#                            the ones past H again (§6). Records {resume H PREVID}
#                            and {replayed N}.
#   -resume-h-command cmd    {*}$cmd resumed|failed HONEST -> the h to write on
#                            <resumed/> or <failed/>, or "" to leave it off
#                            (a server that lies, or one that says nothing)
#   -on-stanza cmd           {*}$cmd NODE HANDLED after every client stanza the
#                            active stream counted (a peer that answers iqs, or
#                            drops the socket on the Nth stanza)
#   -on-write cmd            {*}$cmd XML -> the bytes actually written, "" for
#                            none (a peer that holds, truncates or corrupts)
#   -refuse-dials N          close the next N accepted connections before a
#                            byte is exchanged; each is recorded as
#                            {refused MS} with the clock
#
# Recorded events, each a list starting with its type:
#   connected | authenticated | {ready RESUMED} | {stanza NODE} | {ack H SID}
#   | {ack-requested H} | closed | {resume H PREVID} | {replayed N}
#   | {refused MS}
package provide tacky::fakepeer 0.1
package require snit
package require sha256
package require xmpp
# The XML a server has to speak. It was lib/xmpprw's (now lib/xmpp's node.tcl, and
# without it) until the client side
# stopped handling XML at all; the peer is not the client (xmlpeer.tcl).
package require tacky::xmlpeer
# xsearch is a plain proc of taco's, not a package; a test that drives the core
# without taco (tests/tcl/test_session.tcl) still needs it.
if {[info commands xsearch] eq ""} {
    source [file join [file dirname [info script]] .. .. lib taco modules xsearch.tcl]
}

snit::type fakepeer {
    option -username -default me
    option -password -default secret
    option -domain -default example.test
    option -offer-sm -default 1
    option -answer-r -default 1
    option -refuse-enable -default 0
    # Answer a <resume/> for a session it remembers with <failed h='N'/>, N
    # being how many client stanzas the old stream handled: a server whose
    # window expired but that still says where it got to (XEP-0198 §5).
    # The session is forgotten, so the client binds afresh.
    option -refuse-resume -default 0
    option -features -default {}
    # Extra feature XML offered *after* authentication, beside <bind/> and
    # <sm/>: where a server puts <csi xmlns='urn:xmpp:csi:0'/>. What the
    # client answers with (<inactive/>, say) is recorded as a stanza event
    # like anything else, and not counted toward h.
    option -post-features -default {}
    # Accept an XEP-0114 component whose <handshake> is SHA-1("peer" + this);
    # "" refuses components. The header it answers is the client one (the
    # component ignores features), as the Rust fake peer does.
    option -component-secret -default ""
    # The server side of XEP-0198 and the fault hooks; see the header.
    option -replay -default 0
    option -resume-h-command -default ""
    option -on-stanza -default ""
    option -on-write -default ""
    option -refuse-dials -default 0

    variable Listener ""
    variable Chan ""
    variable Phase start
    variable Events {}
    variable Cursor 0
    variable Tick 0
    variable Sessions      ;# sid -> {handled H sent S queue Q}, for resumption
    variable Sid ""
    variable Handled 0
    variable SmOn 0
    variable NextSid 1
    # Our own outbound count under SM, and with -replay the stanzas the
    # client has not acknowledged yet, as {n xml} oldest first.
    variable Sent 0
    variable OutQueue {}
    # -1, or the `lost` to drop with right after the next write.
    variable DropAfterWrite -1
    # The h in the last <a/> we sent: what the client may rightly consider
    # delivered.
    variable LastSentAck -1
    # SCRAM state
    variable ClientFirstBare ""
    variable ServerFirst ""
    variable Nonce ""
    variable Salt "fixed-salt-for-tests"

    constructor {args} {
        $self configurelist $args
        array set Sessions {}
        set Listener [socket -server [mymethod Accept] -myaddr 127.0.0.1 0]
    }

    destructor {
        catch {close $Listener}
        $self Teardown
    }

    method port {} {
        return [lindex [fconfigure $Listener -sockname] 2]
    }

    method events {} { return $Events }

    method forget {} { set Cursor [llength $Events] }

    method Record {ev} {
        lappend Events $ev
        set Tick 1
    }

    # The next event of a type, skipping others, within timeoutMs. Returns ""
    # when none arrives.
    method wait {kind {timeout 5000}} {
        set end [expr {[clock milliseconds] + $timeout}]
        while 1 {
            set rest [lrange $Events $Cursor end]
            set idx [lsearch -glob -index 0 $rest $kind]
            if {$idx >= 0} {
                set Cursor [expr {$Cursor + $idx + 1}]
                return [lindex $rest $idx]
            }
            set left [expr {$end - [clock milliseconds]}]
            if {$left <= 0} { return "" }
            set tid [after [expr {min($left, 50)}] [list set [myvar Tick] 0]]
            vwait [myvar Tick]
            after cancel $tid
        }
    }

    # -- connection lifecycle ------------------------------------------------

    method Accept {chan addr port} {
        if {$options(-refuse-dials) > 0} {
            incr options(-refuse-dials) -1
            catch {close $chan}
            $self Record [list refused [clock milliseconds]]
            return
        }
        if {$Chan ne ""} {
            # A second connection while the first is still open: a client
            # that reconnected before we noticed the old socket die. The
            # session is kept for it to resume (XEP-0198 §5 lets a resume
            # replace a connection the server still thinks is alive).
            $self SaveSession
            $self Teardown
            $self Record closed
        }
        set Chan $chan
        set Phase start
        set Sid ""
        set Handled 0
        set SmOn 0
        set Sent 0
        set OutQueue {}
        set DropAfterWrite -1
        set LastSentAck -1
        fconfigure $chan -blocking 0 -buffering none -encoding utf-8 -translation lf
        $self NewReader
        $self Record connected
    }

    method NewReader {} {
        ::jab::cancelRead $Chan
        ::jab::readChannel $Chan \
            -command [mymethod OnStanza] \
            -header-command [mymethod OnHeader] \
            -footer-command [mymethod OnFooter] \
            -error-command [mymethod OnError]
    }

    method Write {xml} {
        if {$Chan eq ""} return
        if {$options(-on-write) ne ""} {
            set xml [{*}$options(-on-write) $xml]
            if {$xml eq ""} return
        }
        catch {puts -nonewline $Chan $xml}
        if {$DropAfterWrite >= 0} {
            set lost $DropAfterWrite
            set DropAfterWrite -1
            catch {flush $Chan}
            $self drop $lost
        }
    }

    # Cut the connection right after the next write, keeping the session:
    # what a link that dies mid-stanza looks like from the client.
    method drop-after-write {{lost 0}} { set DropAfterWrite $lost }

    method sid {} { return $Sid }
    method sent-count {} { return $Sent }
    method handled-count {} { return $Handled }

    # A stanza going out on an SM stream counts toward our h, and with
    # -replay is kept until the client acknowledges it (XEP-0198 §6).
    #
    # With no connection a session the last drop saved is hibernated
    # (XEP-0198 §5): the stanza is counted and queued there, where a resume
    # finds it, rather than in the live counters the next Accept resets.
    method WriteStanza {xml} {
        if {$Chan eq "" && $Sid ne "" && [info exists Sessions($Sid)]} {
            set Sent [expr {([dict get $Sessions($Sid) sent] + 1) & 0xFFFFFFFF}]
            dict set Sessions($Sid) sent $Sent
            if {$options(-replay)} { dict lappend Sessions($Sid) queue [list $Sent $xml] }
            return
        }
        if {$SmOn} {
            set Sent [expr {($Sent + 1) & 0xFFFFFFFF}]
            if {$options(-replay)} { lappend OutQueue [list $Sent $xml] }
        }
        $self Write $xml
    }

    method send-stanza {xml} { $self WriteStanza $xml }

    method Header {} {
        return "<?xml version='1.0'?><stream:stream from='$options(-domain)' id='peer'\
            version='1.0' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>"
    }

    method Teardown {} {
        if {$Chan eq ""} return
        ::jab::cancelRead $Chan
        catch {close $Chan}
        set Chan ""
    }

    method SaveSession {{lost 0}} {
        if {$Sid ne ""} {
            set Sessions($Sid) [dict create \
                handled [expr {($Handled - $lost) & 0xFFFFFFFF}] \
                sent $Sent queue $OutQueue]
        }
    }

    # The three stanza kinds XMPP has, built the way the modules build them.
    method send {kind args} {
        if {$kind ni {message presence iq}} {
            error "send: expected message, presence or iq, got \"$kind\""
        }
        set node [uplevel 1 [list j $kind {*}$args]]
        $self WriteStanza [jwrite $node]
        return $node
    }

    method send-xml {xml} { $self Write $xml }

    method ack {h} {
        set LastSentAck $h
        $self Write "<a xmlns='urn:xmpp:sm:3' h='$h'/>"
    }

    method last-sent-ack {} { return $LastSentAck }

    method request-ack {} { $self Write "<r xmlns='urn:xmpp:sm:3'/>" }

    method drop {{lost 0}} {
        $self SaveSession $lost
        $self Teardown
        $self Record closed
    }

    method close {} {
        $self Write "</stream:stream>"
        $self Teardown
        $self Record closed
    }

    # -- inbound -------------------------------------------------------------

    method OnHeader {node} {
        switch -- $Phase {
            start {
                set feats $options(-features)
                append feats "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>\
                    <mechanism>SCRAM-SHA-256</mechanism></mechanisms>"
                $self Write "[$self Header]<stream:features>$feats</stream:features>"
                set Phase preauth
            }
            authdone {
                set sm ""
                if {$options(-offer-sm)} { set sm "<sm xmlns='urn:xmpp:sm:3'/>" }
                $self Write "[$self Header]<stream:features>\
                    <bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>$sm$options(-post-features)</stream:features>"
                set Phase postauth
            }
        }
    }

    method OnFooter {args} {
        # The client closed politely: answer in kind. The session is over.
        $self Write "</stream:stream>"
        $self Teardown
        $self Record closed
    }

    method OnError {msg} {
        # EOF or reset without a footer: keep the session for resumption, as
        # a server does.
        $self SaveSession
        $self Teardown
        $self Record closed
    }

    method OnStanza {node} {
        set tag [dict get $node tag]
        set ns [dict get $node ns]
        switch -- $Phase {
            preauth {
                if {$tag eq "auth" && $ns eq "urn:ietf:params:xml:ns:xmpp-sasl"} {
                    $self OnAuth $node
                    return
                }
                if {$tag eq "handshake"} {
                    package require sha1
                    set want [::sha1::sha1 -hex "peer$options(-component-secret)"]
                    if {$options(-component-secret) ne "" && [dict get $node body] eq $want} {
                        $self Write "<handshake/>"
                        set Phase active
                        $self Record authenticated
                        $self Record {ready 0}
                    } else {
                        $self Write "<stream:error><not-authorized\
                            xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error></stream:stream>"
                        $self Teardown
                        $self Record closed
                    }
                    return
                }
                # Bare mode: the client drives from here.
                $self CountAndRecord $node
            }
            scramfinal {
                if {$tag eq "response"} { $self OnResponse $node }
            }
            postauth {
                if {$tag eq "resume" && $ns eq "urn:xmpp:sm:3"} {
                    set previd [dict get $node attrs previd]
                    set clientH [expr {[dict exists $node attrs h] ? [dict get $node attrs h] : 0}]
                    $self Record [list resume $clientH $previd]
                    if {[info exists Sessions($previd)] && $options(-refuse-resume)} {
                        set h [dict get $Sessions($previd) handled]
                        unset Sessions($previd)
                        set hAttr [$self ResumeH failed $h]
                        $self Write "<failed xmlns='urn:xmpp:sm:3'$hAttr>\
                            <item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>"
                    } elseif {[info exists Sessions($previd)]} {
                        set saved $Sessions($previd)
                        unset Sessions($previd)
                        set Handled [dict get $saved handled]
                        set Sent [dict get $saved sent]
                        set OutQueue [dict get $saved queue]
                        set Sid $previd
                        set SmOn 1
                        set LastSentAck $Handled
                        $self Write "<resumed xmlns='urn:xmpp:sm:3' previd='$previd'[$self ResumeH resumed $Handled]/>"
                        set Phase active
                        $self Record {ready 1}
                        if {$options(-replay)} { $self Replay $clientH }
                    } else {
                        $self Write "<failed xmlns='urn:xmpp:sm:3'>\
                            <item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>"
                    }
                } elseif {$tag eq "iq"} {
                    set res [xsearch $node bind resource -get body]
                    if {$res eq ""} { set res peer-res }
                    set id [xsearch $node -get @id]
                    $self Write "<iq type='result' id='$id'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'>\
                        <jid>$options(-username)@$options(-domain)/$res</jid></bind></iq>"
                    if {$options(-offer-sm)} {
                        set Phase bound
                    } else {
                        set Phase active
                        $self Record {ready 0}
                    }
                }
            }
            bound - active {
                if {$ns eq "urn:xmpp:sm:3"} {
                    switch -- $tag {
                        enable {
                            if {$options(-refuse-enable)} {
                                $self Write "<failed xmlns='urn:xmpp:sm:3'/>"
                            } else {
                                set Sid sid-[incr NextSid]
                                set Handled 0
                                set SmOn 1
                                $self Write "<enabled xmlns='urn:xmpp:sm:3' id='$Sid' resume='true'/>"
                            }
                            set Phase active
                            $self Record {ready 0}
                        }
                        r {
                            if {$options(-answer-r)} {
                                $self ack $Handled
                            }
                            $self Record [list ack-requested $Handled]
                        }
                        a {
                            set h [dict get $node attrs h]
                            $self Prune $h
                            # The session id rides along (third element):
                            # which count an h belongs to, once a stream has
                            # been bound afresh and counts from zero again.
                            $self Record [list ack $h $Sid]
                        }
                    }
                    return
                }
                $self CountAndRecord $node
            }
        }
    }

    method CountAndRecord {node} {
        if {[dict get $node tag] in {message presence iq}} {
            set Handled [expr {($Handled + 1) & 0xFFFFFFFF}]
        }
        $self Record [list stanza $node]
        if {$options(-on-stanza) ne ""} {
            {*}$options(-on-stanza) $node $Handled
        }
    }

    # -- the server side of XEP-0198 §4.10 and §6 -----------------------------

    # The h attribute for <resumed/> or <failed/>: the truth, unless
    # -resume-h-command says otherwise.
    method ResumeH {kind honest} {
        set h $honest
        if {$options(-resume-h-command) ne ""} {
            set h [{*}$options(-resume-h-command) $kind $honest]
        }
        if {$h eq ""} { return "" }
        return " h='$h'"
    }

    # The client acknowledged everything up to h: let go of it. The queue is
    # in sequence order, so it is a prefix that goes.
    method Prune {h} {
        set i 0
        foreach entry $OutQueue {
            if {[expr {($h - [lindex $entry 0]) & 0xFFFFFFFF}] >= 0x80000000} break
            incr i
        }
        if {$i > 0} { set OutQueue [lrange $OutQueue $i end] }
    }

    # After <resumed/>: everything the client's own h did not cover goes out
    # again, in order, and stays queued until it is acknowledged.
    method Replay {clientH} {
        $self Prune $clientH
        set n 0
        foreach entry $OutQueue {
            $self Write [lindex $entry 1]
            incr n
        }
        # And ask where the client got to, as a server does after a replay
        # (§6): without it the client has no reason to answer until the next
        # stanza's <r/>.
        if {$n > 0} { $self request-ack }
        $self Record [list replayed $n]
    }

    # -- SCRAM-SHA-256, server side (RFC 5802 / 7677) -------------------------

    method OnAuth {node} {
        if {[dict get $node attrs mechanism] ne "SCRAM-SHA-256"} {
            $self Write "<failure xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><invalid-mechanism/></failure>"
            return
        }
        set first [encoding convertfrom utf-8 [binary decode base64 [dict get $node body]]]
        # gs2 header ends at the second comma: "n,," or "y,,".
        if {![regexp {^([ny],[^,]*,)(.*)$} $first -> gs2 bare]} {
            $self Failure
            return
        }
        set user ""; set cnonce ""
        foreach part [split $bare ,] {
            if {[string match n=* $part]} { set user [string range $part 2 end] }
            if {[string match r=* $part]} { set cnonce [string range $part 2 end] }
        }
        if {$user ne $options(-username) || $cnonce eq ""} {
            $self Failure
            return
        }
        set Nonce ${cnonce}peer-nonce-0123456789
        set ClientFirstBare $bare
        set ServerFirst "r=$Nonce,s=[binary encode base64 $Salt],i=1"
        $self Write "<challenge xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>[binary encode base64 $ServerFirst]</challenge>"
        set Phase scramfinal
    }

    method OnResponse {node} {
        set final [encoding convertfrom utf-8 [binary decode base64 [dict get $node body]]]
        set idx [string last ",p=" $final]
        if {$idx < 0} { $self Failure; return }
        set withoutProof [string range $final 0 [expr {$idx - 1}]]
        set proof [binary decode base64 [string range $final [expr {$idx + 3}] end]]
        set nonceOk 0
        foreach part [split $withoutProof ,] {
            if {[string match r=* $part]} { set nonceOk [expr {[string range $part 2 end] eq $Nonce}] }
        }
        if {!$nonceOk} { $self Failure; return }

        # PBKDF2 with one iteration is a single HMAC over salt || INT(1).
        set salted [::sha2::hmac -bin -key $options(-password) "$Salt\x00\x00\x00\x01"]
        set clientKey [::sha2::hmac -bin -key $salted "Client Key"]
        set storedKey [::sha2::sha256 -bin $clientKey]
        set authMessage "$ClientFirstBare,$ServerFirst,$withoutProof"
        set clientSig [::sha2::hmac -bin -key $storedKey $authMessage]
        binary scan $clientKey cu* a
        binary scan $clientSig cu* b
        set expected [binary format cu* [lmap x $a y $b {expr {$x ^ $y}}]]
        if {$expected ne $proof} { $self Failure; return }
        set serverKey [::sha2::hmac -bin -key $salted "Server Key"]
        set serverSig [::sha2::hmac -bin -key $serverKey $authMessage]
        $self Write "<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>[binary encode base64 "v=[binary encode base64 $serverSig]"]</success>"
        $self Record authenticated
        # The client restarts the stream: a fresh parser for a fresh document.
        set Phase authdone
        $self NewReader
    }

    method Failure {} {
        $self Write "<failure xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><not-authorized/></failure>"
        set Phase preauth
    }
}
