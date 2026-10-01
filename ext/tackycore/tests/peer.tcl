# The Tcl XMPP peer and node helpers of the tackycore suite (test_tackycore.tcl
# beside it), which dials this peer through the core. Needs tdom and tcllib's
# sha256; sourced, it defines node/child/attr/same_node and the peer::
# namespace, nothing else.
package require tdom
package require sha256
# -- node helpers -------------------------------------------------------------
# The node shape, spelled by hand: {tag ns attrs children body tail}.
proc node {tag args} {
    set n [dict create tag $tag ns "" attrs {} body "" tail "" children {}]
    foreach {k v} $args { dict set n $k $v }
    return $n
}
proc child {n tag} {
    foreach c [dict get $n children] { if {[dict get $c tag] eq $tag} { return $c } }
    return ""
}
proc attr {n name} {
    set a [dict get $n attrs]
    if {[dict exists $a $name]} { return [dict get $a $name] }
    return ""
}
# Structural equality: dict key order differs between what the peer builds and
# what the extensions deliver, and neither is wrong.
proc same_node {a b} {
    foreach k {tag ns body tail} { if {[dict get $a $k] ne [dict get $b $k]} { return 0 } }
    set aa [dict get $a attrs]; set ba [dict get $b attrs]
    if {[lsort [dict keys $aa]] ne [lsort [dict keys $ba]]} { return 0 }
    foreach k [dict keys $aa] { if {[dict get $aa $k] ne [dict get $ba $k]} { return 0 } }
    set ac [dict get $a children]; set bc [dict get $b children]
    if {[llength $ac] != [llength $bc]} { return 0 }
    foreach x $ac y $bc { if {![same_node $x $y]} { return 0 } }
    return 1
}

# -- the peer ---------------------------------------------------------------
# One loopback listener, one connection at a time, the server side of exactly
# what the client negotiates: header, SCRAM-SHA-256 verified for real (one
# PBKDF2 iteration, which the client accepts), bind, XEP-0198 enable/resume,
# <r/>/<a/>, then stanzas both ways. No TLS (never offered), no PLAIN.
#
#   peer::start ?-username me -password secret -domain example.test
#               -offer-sm 1 -answer-r 1 -features XML?     -> port
#   peer::send XML | peer::ack H | peer::request-ack | peer::drop ?lost? | peer::close
#   peer::wait TYPE ?timeoutMs? -> the next recorded event of TYPE (glob) or ""
#   peer::forget | peer::events | peer::stop
# Events: connected | authenticated | {ready RESUMED} | {stanza NODE}
#         | {ack H} | {ack-requested H} | closed
namespace eval peer {
    variable opt
    variable listener ""
    variable chan ""
    variable parser ""
    variable depth 0
    variable stack {}
    variable phase start
    variable action ""
    variable handled 0
    variable sid ""
    variable smon 0
    variable nextsid 0
    variable sessions
    variable events {}
    variable cursor 0
    variable tick 0
    variable scram
    set NS_SASL urn:ietf:params:xml:ns:xmpp-sasl
    set NS_SM   urn:xmpp:sm:3
    set NS_BIND urn:ietf:params:xml:ns:xmpp-bind
    set NS_STREAM http://etherx.jabber.org/streams
}

proc peer::start {args} {
    variable opt; variable listener; variable sessions; variable events; variable cursor; variable nextsid
    array unset opt
    array set opt {-username me -password secret -domain example.test -offer-sm 1 -answer-r 1 -features {}}
    array set opt $args
    Teardown
    array unset sessions; array set sessions {}
    set events {}; set cursor 0; set nextsid 0
    if {$listener eq ""} {
        set listener [socket -server ::peer::Accept -myaddr 127.0.0.1 0]
    }
    return [lindex [fconfigure $listener -sockname] 2]
}
proc peer::stop {} {
    variable listener
    Teardown
    catch {close $listener}
    set listener ""
}
proc peer::events {} { variable events; return $events }
proc peer::forget {} { variable events; variable cursor; set cursor [llength $events] }
proc peer::Record {ev} { variable events; variable tick; lappend events $ev; set tick 1 }
proc peer::wait {kind {timeout 5000}} {
    variable events; variable cursor; variable tick
    set end [expr {[clock milliseconds] + $timeout}]
    while 1 {
        set rest [lrange $events $cursor end]
        set idx [lsearch -glob -index 0 $rest $kind]
        if {$idx >= 0} { set cursor [expr {$cursor + $idx + 1}]; return [lindex $rest $idx] }
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} { return "" }
        set tid [after [expr {min($left, 50)}] {set ::peer::tick 0}]
        vwait ::peer::tick
        after cancel $tid
    }
}

proc peer::Accept {c addr port} {
    variable chan; variable phase; variable handled; variable sid; variable smon
    if {$chan ne ""} { Teardown }
    set chan $c
    set phase start; set handled 0; set sid ""; set smon 0
    fconfigure $c -blocking 0 -buffering none -encoding utf-8 -translation lf
    NewParser
    fileevent $c readable ::peer::Read
    Record connected
}
proc peer::NewParser {} {
    variable parser; variable depth; variable stack
    if {$parser ne ""} { catch {$parser free} }
    set parser [expat -namespace -final 0 \
        -elementstartcommand ::peer::Start \
        -elementendcommand ::peer::End \
        -characterdatacommand ::peer::Text]
    set depth 0; set stack {}
}
proc peer::Teardown {} {
    variable chan; variable parser
    if {$chan ne ""} { catch {close $chan}; set chan "" }
    if {$parser ne ""} { catch {$parser free}; set parser "" }
}
proc peer::Write {xml} { variable chan; if {$chan ne ""} { catch {puts -nonewline $chan $xml} } }
proc peer::SaveSession {{lost 0}} {
    variable sid; variable handled; variable sessions
    if {$sid ne ""} { set sessions($sid) [expr {($handled - $lost) & 0xFFFFFFFF}] }
}
proc peer::Read {} {
    variable chan; variable parser; variable action
    if {[catch {read $chan} data] || ($data eq "" && [eof $chan])} {
        # EOF without a footer: keep the session for resumption, as a server does.
        SaveSession; Teardown; Record closed
        return
    }
    if {$data eq ""} return
    set action ""
    if {[catch {$parser parse $data} err]} {
        SaveSession; Teardown; Record closed
        return
    }
    switch -- $action {
        restart { NewParser }
        footer  { Write "</stream:stream>"; Teardown; Record closed }
    }
}

# Names come as "namespace:local"; the namespace may itself hold colons.
proc peer::Split {name} {
    set i [string last : $name]
    if {$i < 0} { return [list "" $name] }
    return [list [string range $name 0 [expr {$i - 1}]] [string range $name [expr {$i + 1}] end]]
}
proc peer::Start {name attrs} {
    variable depth; variable stack; variable phase; variable opt
    variable NS_SASL; variable NS_SM; variable NS_BIND; variable NS_STREAM
    incr depth
    lassign [Split $name] ns tag
    if {$depth == 1} {
        set header "<?xml version='1.0'?><stream:stream from='$opt(-domain)' id='peer' version='1.0' xmlns='jabber:client' xmlns:stream='$NS_STREAM'>"
        switch -- $phase {
            start {
                Write "$header<stream:features>$opt(-features)<mechanisms xmlns='$NS_SASL'><mechanism>SCRAM-SHA-256</mechanism></mechanisms></stream:features>"
                set phase preauth
            }
            authdone {
                set sm [expr {$opt(-offer-sm) ? "<sm xmlns='$NS_SM'/>" : ""}]
                Write "$header<stream:features><bind xmlns='$NS_BIND'/>$sm</stream:features>"
                set phase postauth
            }
        }
        return
    }
    set ad [dict create]
    foreach {k v} $attrs {
        lassign [Split $k] ans aname
        if {$ans eq ""} { dict set ad $aname $v } else { dict set ad [list $ans $aname] $v }
    }
    lappend stack [dict create tag $tag ns $ns attrs $ad body "" tail "" children {}]
}
proc peer::Text {txt} {
    variable stack
    if {![llength $stack]} return
    set top [lindex $stack end]
    set kids [dict get $top children]
    if {[llength $kids]} {
        set last [lindex $kids end]
        dict append last tail $txt
        lset kids end $last
        dict set top children $kids
    } else {
        dict append top body $txt
    }
    lset stack end $top
}
proc peer::End {name} {
    variable depth; variable stack; variable action
    incr depth -1
    if {$depth == 0} { set action footer; return }
    set n [lindex $stack end]
    set stack [lrange $stack 0 end-1]
    if {[llength $stack]} {
        set top [lindex $stack end]
        dict lappend top children $n
        lset stack end $top
    } else {
        Stanza $n
    }
}

proc peer::Stanza {n} {
    variable phase; variable opt; variable handled; variable sid; variable smon; variable sessions; variable nextsid
    variable NS_SASL; variable NS_SM; variable NS_BIND
    set tag [dict get $n tag]; set ns [dict get $n ns]
    switch -- $phase {
        preauth {
            if {$tag eq "auth" && $ns eq $NS_SASL} { Auth $n; return }
            Count $n     ;# bare mode: the client drives from here
        }
        scramfinal {
            if {$tag eq "response" && $ns eq $NS_SASL} { Response $n }
        }
        postauth {
            if {$tag eq "resume" && $ns eq $NS_SM} {
                set previd [::attr $n previd]
                if {[info exists sessions($previd)]} {
                    set handled $sessions($previd); unset sessions($previd)
                    set sid $previd; set smon 1
                    Write "<resumed xmlns='$NS_SM' previd='$previd' h='$handled'/>"
                    set phase active
                    Record {ready 1}
                } else {
                    Write "<failed xmlns='$NS_SM'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>"
                }
            } elseif {$tag eq "iq"} {
                set res ""
                set bind [::child $n bind]
                if {$bind ne ""} { set r [::child $bind resource]; if {$r ne ""} { set res [dict get $r body] } }
                if {$res eq ""} { set res peer-res }
                Write "<iq type='result' id='[::attr $n id]'><bind xmlns='$NS_BIND'><jid>$opt(-username)@$opt(-domain)/$res</jid></bind></iq>"
                if {$opt(-offer-sm)} { set phase bound } else { set phase active; Record {ready 0} }
            }
        }
        bound - active {
            if {$ns eq $NS_SM} {
                switch -- $tag {
                    enable {
                        set sid sid-[incr nextsid]; set handled 0; set smon 1
                        Write "<enabled xmlns='$NS_SM' id='$sid' resume='true'/>"
                        set phase active
                        Record {ready 0}
                    }
                    r { if {$opt(-answer-r)} { Write "<a xmlns='$NS_SM' h='$handled'/>" }; Record [list ack-requested $handled] }
                    a { Record [list ack [::attr $n h]] }
                }
                return
            }
            Count $n
        }
    }
}
proc peer::Count {n} {
    variable handled
    if {[dict get $n tag] in {message presence iq}} { set handled [expr {($handled + 1) & 0xFFFFFFFF}] }
    Record [list stanza $n]
}

# SCRAM-SHA-256, server side (RFC 5802 / 7677), enough to verify one client.
proc peer::Auth {n} {
    variable scram; variable phase; variable opt; variable NS_SASL
    if {[::attr $n mechanism] ne "SCRAM-SHA-256"} {
        Write "<failure xmlns='$NS_SASL'><invalid-mechanism/></failure>"; return
    }
    set first [encoding convertfrom utf-8 [binary decode base64 [dict get $n body]]]
    if {![regexp {^([ny],[^,]*,)(.*)$} $first -> gs2 bare]} { Failure; return }
    set user ""; set cnonce ""
    foreach part [split $bare ,] {
        if {[string match n=* $part]} { set user [string range $part 2 end] }
        if {[string match r=* $part]} { set cnonce [string range $part 2 end] }
    }
    if {$user ne $opt(-username) || $cnonce eq ""} { Failure; return }
    set scram(nonce) ${cnonce}peer-nonce-0123456789
    set scram(salt) fixed-salt-for-tests
    set scram(cfb) $bare
    set scram(sf) "r=$scram(nonce),s=[binary encode base64 $scram(salt)],i=1"
    Write "<challenge xmlns='$NS_SASL'>[binary encode base64 $scram(sf)]</challenge>"
    set phase scramfinal
}
proc peer::Response {n} {
    variable scram; variable phase; variable opt; variable action; variable NS_SASL
    set final [encoding convertfrom utf-8 [binary decode base64 [dict get $n body]]]
    set idx [string last ",p=" $final]
    if {$idx < 0} { Failure; return }
    set without [string range $final 0 [expr {$idx - 1}]]
    set proof [binary decode base64 [string range $final [expr {$idx + 3}] end]]
    set nonceOk 0
    foreach part [split $without ,] {
        if {[string match r=* $part]} { set nonceOk [expr {[string range $part 2 end] eq $scram(nonce)}] }
    }
    if {!$nonceOk} { Failure; return }
    # PBKDF2 with one iteration is one HMAC over salt || INT(1).
    set salted    [::sha2::hmac -bin -key $opt(-password) "$scram(salt)\x00\x00\x00\x01"]
    set clientKey [::sha2::hmac -bin -key $salted "Client Key"]
    set storedKey [::sha2::sha256 -bin $clientKey]
    set authMsg   "$scram(cfb),$scram(sf),$without"
    set clientSig [::sha2::hmac -bin -key $storedKey $authMsg]
    binary scan $clientKey cu* a; binary scan $clientSig cu* b
    set expected [binary format cu* [lmap x $a y $b {expr {$x ^ $y}}]]
    if {$expected ne $proof} { Failure; return }
    set serverKey [::sha2::hmac -bin -key $salted "Server Key"]
    set serverSig [::sha2::hmac -bin -key $serverKey $authMsg]
    Write "<success xmlns='$NS_SASL'>[binary encode base64 "v=[binary encode base64 $serverSig]"]</success>"
    Record authenticated
    set phase authdone
    set action restart   ;# the client restarts the stream: fresh document, fresh parser
}
proc peer::Failure {} {
    variable phase; variable NS_SASL
    Write "<failure xmlns='$NS_SASL'><not-authorized/></failure>"
    set phase preauth
}

proc peer::send {xml} { Write $xml }
proc peer::ack {h} { variable NS_SM; Write "<a xmlns='$NS_SM' h='$h'/>" }
proc peer::request-ack {} { variable NS_SM; Write "<r xmlns='$NS_SM'/>" }
proc peer::drop {{lost 0}} { SaveSession $lost; Teardown; Record closed }
proc peer::close {} { Write "</stream:stream>"; Teardown; Record closed }
