# A session (tacky::xmpp::session, tacky/xmpp/session over the tackycore
# extension's tacky::core::stream) under tclsh9.0,
# against the in-process transcript peer in tests/client/fakepeer.tcl. Real
# SCRAM, real sockets on loopback, no network and nothing external. What the
# old session extension's commands were tested for here until 2026-09-29, through the
# commands conn calls now. Run from anywhere:
#   tclsh9.0 another-tacky/tests/tcl/test_session.tcl
set root [file normalize [file join [file dirname [info script]] .. ..]]
lappend auto_path [file join $root tacky] [file join $root tests client] \
                  {*}[glob -nocomplain -type d [file join $root _build/ext *]]
package require tacky::xmpp::client
package require tacky::xmpp
package require tacky::fakepeer
# jwrite below: this file writes wire XML at the peer, not at the client.
package require tacky::xmlpeer

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}

# -- event capture ------------------------------------------------------------

set ::events {}
set ::cursor 0
set ::tick 0
proc on_event {handle ev} {
    lappend ::events [list $handle $ev]
    set ::tick 1
}
# The next event of a type for a handle, skipping others; "" on timeout.
proc wait_event {handle type {timeout 5000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while 1 {
        for {set i $::cursor} {$i < [llength $::events]} {incr i} {
            lassign [lindex $::events $i] h ev
            if {$h eq $handle && [string match $type [dict get $ev type]]} {
                set ::cursor [expr {$i + 1}]
                return $ev
            }
        }
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} { return "" }
        set tid [after [expr {min($left, 50)}] {set ::tick 0}]
        vwait ::tick
        after cancel $tid
    }
}
proc reset_events {} { set ::events {}; set ::cursor 0 }

proc msg {id body} {
    j message -to you@example.test -type chat -id $id { j body -body $body }
}

# -- a full session ----------------------------------------------------------

fakepeer create ::peer
set h [tacky::xmpp::session::open -command on_event]
check "handle looks like tackysessionN" {[regexp {^tackysession\d+$} $h]}
set st [tacky::xmpp::session::status $h]
check "status before connect" {![dict get $st connected] && ![dict get $st resumable]}

check "connect before configure is the core's error" {[catch {tacky::xmpp::session::connect $h}] && [lindex $::errorCode 3] eq "ERROR"}
tacky::xmpp::session::configure $h -domain example.test -host 127.0.0.1 -port [peer port] -allow-plain 1 \
    -username me -password secret -resource desk
tacky::xmpp::session::connect $h
set ready [wait_event $h ready]
check "ready arrives" {$ready ne ""}
check "ready carries the bound jid" {[dict get $ready jid] eq "me@example.test/desk"}
check "ready is not a resume" {[dict get $ready resumed] == 0}
check "peer authenticated us for real" {[peer wait authenticated] ne ""}
set states {}
foreach e $::events { set ev [lindex $e 1]; if {[dict get $ev type] eq "state"} { lappend states [dict get $ev state] } }
check "state events walk the whole machine" {$states eq {connecting authenticating binding connected}}
if {$states ne {connecting authenticating binding connected}} { puts "   states seen: $states" }
set st [tacky::xmpp::session::status $h]
check "status after ready" {[dict get $st connected] && [dict get $st ready] && [dict get $st sm_enabled] && [dict get $st state] eq "connected"}

# Outbound: the peer sees the stanza; its <a/> frees it as an acked event.
tacky::xmpp::session::send $h [msg m1 hello]
set got [peer wait stanza]
check "peer receives our message" {$got ne "" && [xsearch [lindex $got 1] -get @id] eq "m1"}
check "and its body" {[xsearch [lindex $got 1] body -get body] eq "hello"}
check "children inherit the client namespace on the wire" {[xsearch [lindex $got 1] body -get ns] eq "jabber:client"}
set acked [wait_event $h acked]
check "acked event names the stanza" {$acked ne "" && [xsearch [lindex [dict get $acked stanzas] 0] -get @id] eq "m1"}
check "nothing left unacked" {[dict get [tacky::xmpp::session::status $h] unacked] == 0}

# Inbound: the stanza arrives as a node dict tagged with its h. Raw XML here
# on purpose: tail text and an entity are wire-level cases `j` cannot spell.
peer send-xml "<message xmlns='jabber:client' from='you@example.test/p' type='chat' id='in1' xml:lang='en'><body>hi &amp; bye</body>tail<x xmlns='urn:x'/></message>"
set ev [wait_event $h stanza]
check "stanza event arrives" {$ev ne ""}
check "with h 1" {[dict get $ev h] == 1}
set node [dict get $ev node]
check "node has the xmpp node shape" {[lsort [dict keys $node]] eq {attrs body children ns tag tail}}
check "node tag and ns" {[dict get $node tag] eq "message" && [dict get $node ns] eq "jabber:client"}
check "attrs are a dict" {[dict get $node attrs id] eq "in1" && [dict get $node attrs type] eq "chat"}
check "xml:lang is keyed the expat way" {[dict get $node attrs {http://www.w3.org/XML/1998/namespace lang}] eq "en"}
check "xsearch works on it" {[xsearch $node body -get body] eq "hi & bye"}
check "tail text lands on the child" {[dict get [lindex [dict get $node children] 0] tail] eq "tail"}
check "foreign ns child keeps its ns" {[xsearch $node x -ns urn:x -get node] ne ""}

# The typed sends: each kind arrives as its own stanza and counts toward h.
set sent [peer send presence -from you@example.test/p { j show -body away }]
check "send returns the node" {[dict get $sent tag] eq "presence"}
set ev [wait_event $h stanza]
check "presence arrives with h 2" {$ev ne "" && [dict get $ev h] == 2 && [xsearch [dict get $ev node] show -get body] eq "away"}
set want ping1
peer send iq -type get -id $want -from example.test { j ping -ns urn:xmpp:ping }
set ev [wait_event $h stanza]
check "iq arrives, script ran in the caller's frame" {$ev ne "" && [dict get $ev h] == 3 && [xsearch [dict get $ev node] -get @id] eq "ping1"}
check "send refuses a kind XMPP does not have" {[catch {peer send stream} e] && [string match {send: expected*} $e]}

# An <r/> before we have handled it is answered with what *is* durable, and
# again once we report the stanza handled AND durable: handled alone moves
# nothing (ROBOTS.md's "The store"), the host's durable releases what it handled.
peer request-ack
set a0 [peer wait ack]
check "unhandled stanza is not acked" {$a0 ne "" && [lindex $a0 1] == 0}
tacky::xmpp::session::handled $h 1
peer request-ack
set a1h [peer wait ack]
check "handled alone still acks nothing" {$a1h ne "" && [lindex $a1h 1] == 0}
tacky::xmpp::session::durable $h
set a1 [peer wait ack]
check "handled and durable acks one" {$a1 ne "" && [lindex $a1 1] == 1}
tacky::xmpp::session::handled $h 3
tacky::xmpp::session::durable $h
set a3 [peer wait ack]
check "the third handled and durable acks up to three" {$a3 ne "" && [lindex $a3 1] == 3}
check "durable_h follows" {[dict get [tacky::xmpp::session::status $h] durable_h] == 3}

# A namespaced attribute goes out the way it came in, whether keyed the expat
# way (a {ns name} list) or the way modules write it through `j` (-xml:lang).
set out [j message -to you@example.test -id m2 {j body -body Hallo}]
dict set out attrs {http://www.w3.org/XML/1998/namespace lang} de
tacky::xmpp::session::send $h $out
set got [peer wait stanza]
check "outbound list-keyed xml:lang survives" {$got ne "" && [dict get [lindex $got 1] attrs {http://www.w3.org/XML/1998/namespace lang}] eq "de"}
tacky::xmpp::session::send $h [j message -to you@example.test -id m3 -xml:lang fr {j body -body Salut}]
set got [peer wait stanza]
check "outbound -xml:lang survives" {$got ne "" && [dict get [lindex $got 1] attrs {http://www.w3.org/XML/1998/namespace lang}] eq "fr"}

# Bad input is an error, not a crash.
check "send refuses a node without a tag" {[catch {tacky::xmpp::session::send $h {ns x}} e] && $e eq "node has no tag"}
check "unknown handle is BAD_HANDLE" {[catch {tacky::xmpp::session::status tackysession999}] && [lindex $::errorCode 3] eq "BAD_HANDLE"}
check "configure refuses a bad port" {[catch {tacky::xmpp::session::configure $h -domain d -port 70000}] && [lindex $::errorCode 3] eq "ARG"}
check "configure refuses a bad backoff" {[catch {tacky::xmpp::session::configure $h -domain d -backoff {1 x}}]}
check "handled refuses a negative h" {[catch {tacky::xmpp::session::handled $h -1}] && [lindex $::errorCode 3] eq "ARG"}
check "handled wants an integer" {[catch {tacky::xmpp::session::handled $h x}] && [lindex $::errorCode 3] eq "ARG"}
check "handled refuses h above 32 bits, in the core's words" {[catch {tacky::xmpp::session::handled $h 4294967296} e] && [string match {*h (a count)*} $e]}

# Polite close: the peer sees our footer; one state event, then silence. An
# ack the server sent before the close and the host had not drained yet is
# kept ahead of it (the session keeps the credential and ack events through
# a close), so m3's may or may not come first, by the race with its <a/>.
reset_events
tacky::xmpp::session::close $h
check "peer sees the close" {[peer wait closed] ne ""}
after 300 {set ::tick 0}; vwait ::tick
set others {}
foreach e $::events { if {[dict get [lindex $e 1] type] ne "acked"} { lappend others $e } }
check "close delivers exactly one disconnected state" {[llength $others] == 1 && [dict get [lindex $others 0 1] type] eq "state" && [dict get [lindex $others 0 1] state] eq "disconnected" && [lindex $::events end] eq [lindex $others 0]}
set st [tacky::xmpp::session::status $h]
check "closed status" {![dict get $st connected] && ![dict get $st resumable] && [dict get $st state] eq "disconnected"}
tacky::xmpp::session::destroy $h
check "destroyed handle is gone" {[catch {tacky::xmpp::session::status $h}] && [lindex $::errorCode 3] eq "BAD_HANDLE"}
peer destroy

# -- durable-gated acks -------------------------------------------------------

fakepeer create ::peer
set h [tacky::xmpp::session::open -command on_event]
tacky::xmpp::session::configure $h -domain example.test -host 127.0.0.1 -port [peer port] -allow-plain 1 -username me -password secret
tacky::xmpp::session::connect $h
check "ready" {[wait_event $h ready] ne ""}
peer send message -from you@example.test/p { j body -body a }
check "stanza with h 1" {[dict get [wait_event $h stanza] h] == 1}
peer request-ack
check "not acked before handled" {[lindex [peer wait ack] 1] == 0}
tacky::xmpp::session::handled $h 1
# Handled is not durable: the host says when its store has the stanza
# (ROBOTS.md's "The store"), and only then does the count move.
peer request-ack
check "handled alone does not ack" {[lindex [peer wait ack] 1] == 0}
tacky::xmpp::session::durable $h
peer request-ack
check "acked once the host says durable" {[lindex [peer wait ack] 1] == 1}
tacky::xmpp::session::destroy $h
peer destroy

# -- drop and resume with replay ---------------------------------------------

fakepeer create ::peer -answer-r 0
set h [tacky::xmpp::session::open -command on_event]
tacky::xmpp::session::configure $h -domain example.test -host 127.0.0.1 -port [peer port] -allow-plain 1 -username me -password secret -resource desk
tacky::xmpp::session::connect $h
wait_event $h ready
foreach id {r1 r2 r3} { tacky::xmpp::session::send $h [msg $id $id] }
foreach id {r1 r2 r3} { check "peer got $id" {[xsearch [lindex [peer wait stanza] 1] -get @id] eq $id} }
check "three unacked" {[dict get [tacky::xmpp::session::status $h] unacked] == 3}
peer drop 2
set d [wait_event $h disconnected]
check "drop without autoreconnect is final" {$d ne "" && [dict get $d reason] ne ""}
check "then the state is disconnected" {[dict get [wait_event $h state] state] eq "disconnected"}
set st [tacky::xmpp::session::status $h]
check "resumable with the queue intact" {[dict get $st resumable] && [dict get $st unacked] == 3 && ![dict get $st connected]}
check "last_error is kept" {[dict get $st last_error] ne ""}
tacky::xmpp::session::send $h [msg r4 r4]
check "a send while disconnected waits" {[dict get [tacky::xmpp::session::status $h] pending] == 1}
tacky::xmpp::session::connect $h
set acked [wait_event $h acked]
check "resume acks r1" {$acked ne "" && [llength [dict get $acked stanzas]] == 1 && [xsearch [lindex [dict get $acked stanzas] 0] -get @id] eq "r1"}
set ready [wait_event $h ready]
check "resumed" {$ready ne "" && [dict get $ready resumed] == 1}
check "resumed ready repeats the bound jid" {[dict get $ready jid] eq "me@example.test/desk"}
check "r2 replayed" {[xsearch [lindex [peer wait stanza] 1] -get @id] eq "r2"}
check "r3 replayed" {[xsearch [lindex [peer wait stanza] 1] -get @id] eq "r3"}
check "then the pending r4" {[xsearch [lindex [peer wait stanza] 1] -get @id] eq "r4"}
check "ready clears last_error" {[dict get [tacky::xmpp::session::status $h] last_error] eq ""}
peer ack 4
set acked [wait_event $h acked]
check "explicit ack settles all three" {$acked ne "" && [llength [dict get $acked stanzas]] == 3}
tacky::xmpp::session::destroy $h
peer destroy

# -- autoreconnect: the runner waits, backs off and resumes by itself --------

fakepeer create ::peer
set h [tacky::xmpp::session::open -command on_event]
tacky::xmpp::session::configure $h -domain example.test -host 127.0.0.1 -port [peer port] -allow-plain 1 -username me -password secret \
    -autoreconnect 1 -backoff {100 200}
tacky::xmpp::session::connect $h
wait_event $h ready
peer drop
set e [wait_event $h conn_error]
check "a retried failure is a conn_error" {$e ne "" && [dict get $e reason] ne ""}
check "followed by waiting" {[dict get [wait_event $h state] state] eq "waiting"}
check "attempt counts" {[dict get [tacky::xmpp::session::status $h] attempt] == 1}
set ready [wait_event $h ready]
check "and it resumes on its own" {$ready ne "" && [dict get $ready resumed] == 1}
check "attempt resets" {[dict get [tacky::xmpp::session::status $h] attempt] == 0}
# close while waiting cancels the schedule
peer drop
wait_event $h conn_error
check "waiting again" {[dict get [wait_event $h state] state] eq "waiting"}
peer forget
tacky::xmpp::session::close $h
check "peer saw nothing reconnect" {[peer wait connected 600] eq ""}
check "closed while waiting is disconnected" {[dict get [tacky::xmpp::session::status $h] state] eq "disconnected"}
tacky::xmpp::session::destroy $h
peer destroy

# -- failures ------------------------------------------------------------------

fakepeer create ::peer
set h [tacky::xmpp::session::open -command on_event]
tacky::xmpp::session::configure $h -domain example.test -host 127.0.0.1 -port [peer port] -allow-plain 1 -username me -password wrong -autoreconnect 1
tacky::xmpp::session::connect $h
set d [wait_event $h auth_error]
check "wrong password is an auth_error even with autoreconnect" {$d ne "" && [string match *not-authorized* [dict get $d reason]]}
peer forget
check "and is not retried" {[dict get [wait_event $h state] state] eq "disconnected" && [peer wait connected 400] eq ""}
tacky::xmpp::session::destroy $h
peer destroy

set h [tacky::xmpp::session::open -command on_event]
set l [socket -server {} -myaddr 127.0.0.1 0]; set deadport [lindex [fconfigure $l -sockname] 2]; close $l
tacky::xmpp::session::configure $h -domain example.test -host 127.0.0.1 -port $deadport -username me -password x
tacky::xmpp::session::connect $h
set d [wait_event $h disconnected]
check "refused connection is a disconnect" {$d ne "" && [dict get $d reason] ne ""}
tacky::xmpp::session::destroy $h

# The connect watchdog: a listener that accepts and never speaks.
set silent [socket -server {apply {{chan a p} { lappend ::held $chan }}} -myaddr 127.0.0.1 0]
set h [tacky::xmpp::session::open -command on_event]
tacky::xmpp::session::configure $h -domain example.test -host 127.0.0.1 -port [lindex [fconfigure $silent -sockname] 2] \
    -username me -password x -connect-timeout 300
tacky::xmpp::session::connect $h
set d [wait_event $h disconnected 3000]
check "the watchdog gives up on a silent peer" {$d ne "" && [string match *timed*out* [dict get $d reason]]}
tacky::xmpp::session::destroy $h
close $silent

# -- a stanza full of base64 survives the trip (an OMEMO bundle) -------------
# Every child's text and namespace has to come through Rust → JSON → node
# unchanged, or a fetched bundle is refused as malformed. The pretty variant
# puts whitespace in tails and after the base64, as a server may.
#
# The two mappers below are a legacy-only copy of what `omemo.tcl` owns
# (`bundleToNode` / `bundleFromNode`). They live here because what is under
# test is the transport, not the module:
# the assertion is that the dict recovered on the far side is the one the
# ratchet exported, byte for byte.

# Only where OMEMO is built (protocols.mk WITH_OMEMO): without the ratchet there
# is no bundle to carry.
if {[catch {package require tacky::omemo 0.2}]} {
    puts "skip the bundle's trip: no tacky::omemo in this build (WITH_OMEMO=0)"
} else {

    # A device's bundle as OMEMO 0.3 publishes it: the ratchet's raw keys with
    # their 0x05.
    proc bundle_of {store} {
        set b [tacky::omemo::ratchet store bundle $store]
        set spk [dict get $b signed_prekey]
        dict create profile legacy identity_key \x05[tacky::omemo::ratchet store identity $store] \
            signed_pre_key \x05[dict get $spk key] signed_pre_key_id [dict get $spk id] \
            signature [dict get $spk signature] \
            prekeys [lmap k [dict get $b prekeys] { dict create id [dict get $k id] key \x05[dict get $k key] }]
    }

    proc bundle_node {b} {
        j bundle -ns eu.siacs.conversations.axolotl {
            j signedPreKeyPublic -signedPreKeyId [dict get $b signed_pre_key_id] \
                -body [binary encode base64 [dict get $b signed_pre_key]]
            j signedPreKeySignature -body [binary encode base64 [dict get $b signature]]
            j identityKey -body [binary encode base64 [dict get $b identity_key]]
            j prekeys {
                foreach k [dict get $b prekeys] {
                    j preKeyPublic -preKeyId [dict get $k id] \
                        -body [binary encode base64 [dict get $k key]]
                }
            }
        }
    }

    proc bundle_dict {node} {
        set pks {}
        xsearch $node prekeys preKeyPublic -script pk {
            lappend pks [dict create id [xsearch $pk -get @preKeyId] \
                key [binary decode base64 -strict [regsub -all {[ \t\r\n]} [dict get $pk body] ""]]]
        }
        set spk [lindex [xsearch $node signedPreKeyPublic] 0]
        set b64 {apply {{s} {binary decode base64 -strict [regsub -all {[ \t\r\n]} $s ""]}}}
        return [dict create profile legacy \
            identity_key      [{*}$b64 [xsearch $node identityKey -get body]] \
            signed_pre_key    [{*}$b64 [dict get $spk body]] \
            signed_pre_key_id [xsearch $spk -get @signedPreKeyId] \
            signature         [{*}$b64 [xsearch $node signedPreKeySignature -get body]] \
            prekeys           $pks]
    }

    fakepeer create ::peer
    set h [tacky::xmpp::session::open -command on_event]
    tacky::xmpp::session::configure $h -domain example.test -host 127.0.0.1 -port [peer port] -allow-plain 1 \
        -username me -password secret
    tacky::xmpp::session::connect $h
    wait_event $h ready
    set A [tacky::omemo::ratchet store new]
    set B [tacky::omemo::ratchet store new]
    set bdev 4242
    set bundle [bundle_of $B]
    set bnodeLocal [bundle_node $bundle]
    foreach {label payload} [list compact [jwrite $bnodeLocal] pretty [jwrite -pretty $bnodeLocal]] {
        peer send-xml "<iq xmlns='jabber:client' type='result' id='b-$label'\
            from='you@example.test' to='me@example.test/desk'>\
            <pubsub xmlns='http://jabber.org/protocol/pubsub'>\
            <items node='eu.siacs.conversations.axolotl.bundles:$bdev'>\
            <item id='current'>$payload</item></items></pubsub></iq>"
        set ev [wait_event $h stanza]
        set bnode [lindex [xsearch [dict get $ev node] pubsub items item bundle] 0]
        check "$label bundle arrives as a node" {$bnode ne "" && [dict get $bnode ns] eq "eu.siacs.conversations.axolotl"}
        check "$label bundle keeps its pre-keys" {[llength [xsearch $bnode prekeys preKeyPublic]] == 100}
        check "$label bundle survives the trip byte for byte" {[bundle_dict $bnode] eq $bundle}
        set got [bundle_dict $bnode]
        set pk [lindex [dict get $got prekeys] 0]
        set raw {apply {{k} {string range $k 1 end}}}
        check "$label bundle starts a session after the round trip" {![catch {
            tacky::omemo::ratchet session free [tacky::omemo::ratchet session initiate $A \
                -identity [{*}$raw [dict get $got identity_key]] \
                -signed_prekey [dict create id [dict get $got signed_pre_key_id] \
                    key [{*}$raw [dict get $got signed_pre_key]] signature [dict get $got signature]] \
                -prekey [dict create id [dict get $pk id] key [{*}$raw [dict get $pk key]]]]
        } err]}
    }
    tacky::omemo::ratchet store free $A; tacky::omemo::ratchet store free $B
    tacky::xmpp::session::destroy $h
    peer destroy
}

# -- bare mode (in-band registration's shape) ---------------------------------

fakepeer create ::peer -features "<register xmlns='http://jabber.org/features/iq-register'/>"
set h [tacky::xmpp::session::open -command on_event]
tacky::xmpp::session::configure $h -domain example.test -host 127.0.0.1 -port [peer port] -allow-plain 1 -mode bare
tacky::xmpp::session::connect $h
set ready [wait_event $h ready]
check "bare ready has no jid" {$ready ne "" && [dict get $ready jid] eq ""}
set ev [wait_event $h stanza]
check "features handed over" {$ev ne "" && [dict get [dict get $ev node] tag] eq "features"}
check "with the register feature" {[xsearch [dict get $ev node] register -get node] ne ""}
tacky::xmpp::session::send $h [j iq -type get -id reg1 { j query -ns jabber:iq:register }]
set got [peer wait stanza]
check "bare iq reaches the peer" {$got ne "" && [xsearch [lindex $got 1] -get @id] eq "reg1"}
peer send iq -type result -id reg1 { j query -ns jabber:iq:register { j username } }
set ev [wait_event $h stanza]
check "bare reply arrives" {$ev ne "" && [xsearch [dict get $ev node] -get @id] eq "reg1"}
check "and carries the query" {[xsearch [dict get $ev node] query username -get node] ne ""}
check "peer never authenticated" {[peer wait authenticated 200] eq ""}
tacky::xmpp::session::destroy $h
peer destroy

# -- suspend, resume, network change, XEP-0352 -------------------------------
#
# What a phone's app delegate needs: drop the socket without a footer so the
# server hibernates the session, come back to it, react to a network change,
# and tell the server whether the user is looking.

fakepeer create ::peer -answer-r 0 -post-features {<csi xmlns='urn:xmpp:csi:0'/>}
set h [tacky::xmpp::session::open -command on_event]
tacky::xmpp::session::configure $h -domain example.test -host 127.0.0.1 -port [peer port] -allow-plain 1 \
    -username me -password secret -resource desk -autoreconnect 1 -backoff {100}
tacky::xmpp::session::connect $h
set ready [wait_event $h ready]
check "ready lists the server's features" {$ready ne "" && "urn:xmpp:csi:0" in [dict get $ready features] && "urn:xmpp:sm:3" in [dict get $ready features]}
check "status knows the server offers csi" {[dict get [tacky::xmpp::session::status $h] csi]}
tacky::xmpp::session::active $h 0
set got [peer wait stanza]
check "inactive reaches the wire" {$got ne "" && [dict get [lindex $got 1] tag] eq "inactive" && [dict get [lindex $got 1] ns] eq "urn:xmpp:csi:0"}
tacky::xmpp::session::send $h [msg s1 s1]
check "a stanza still goes out" {[xsearch [lindex [peer wait stanza] 1] -get @id] eq "s1"}
check "one unacked: the nonza was not counted" {[dict get [tacky::xmpp::session::status $h] unacked] == 1}
reset_events
check "suspend says it did" {[tacky::xmpp::session::suspend $h]}
check "peer sees the socket go" {[peer wait closed] ne ""}
check "suspended state arrives" {[dict get [wait_event $h state] state] eq "suspended"}
set st [tacky::xmpp::session::status $h]
check "suspended keeps the session and the queue" {[dict get $st resumable] && [dict get $st unacked] == 1 && ![dict get $st connected] && [dict get $st state] eq "suspended"}
check "a second suspend has nothing to do" {![tacky::xmpp::session::suspend $h]}
check "network_changed while suspended does nothing" {![tacky::xmpp::session::network_changed $h]}
check "no reconnect while suspended" {[peer wait connected 400] eq ""}
tacky::xmpp::session::connect $h
set ready [wait_event $h ready]
check "connect after suspend resumes" {$ready ne "" && [dict get $ready resumed] == 1}
check "the resumed stream is told inactive again" {[dict get [lindex [peer wait stanza] 1] tag] eq "inactive"}
tacky::xmpp::session::active $h 1
check "active reaches the wire" {[dict get [lindex [peer wait stanza] 1] tag] eq "active"}
peer configure -answer-r 1
peer forget
check "network_changed probes a live stream" {[tacky::xmpp::session::network_changed $h]}
check "the probe is an <r/>" {[peer wait ack-requested] ne ""}
after 300 {set ::tick 0}; vwait ::tick
check "an answered probe changes nothing" {[dict get [tacky::xmpp::session::status $h] state] eq "connected"}
tacky::xmpp::session::configure $h -domain example.test -host 127.0.0.1 -port [peer port] -allow-plain 1 \
    -username me -password secret -resource desk -autoreconnect 1 -backoff {30000}
peer drop
check "a drop is retried" {[dict get [wait_event $h state] state] eq "waiting"}
check "network_changed while waiting says it did" {[tacky::xmpp::session::network_changed $h]}
set ready [wait_event $h ready]
check "and the wait is cut short by a resume" {$ready ne "" && [dict get $ready resumed] == 1}
check "active refuses a non-boolean" {[catch {tacky::xmpp::session::active $h maybe}]}
tacky::xmpp::session::close $h
peer wait closed
tacky::xmpp::session::destroy $h
peer destroy

# -- interpreter teardown closes live handles -------------------------------

fakepeer create ::peer
set child [interp create]
$child eval [list lappend auto_path {*}$::auto_path]
$child eval {package require tacky::xmpp::client}
set ch [$child eval {tacky::xmpp::session::open -command {apply {{h ev} {}}}}]
$child eval [list tacky::xmpp::session::configure $ch -domain example.test -host 127.0.0.1 -port [peer port] -allow-plain 1 -username me -password secret]
$child eval [list tacky::xmpp::session::connect $ch]
check "child interp connected" {[peer wait authenticated] ne ""}
interp delete $child
check "deleting the interp drops the connection" {[peer wait closed] ne ""}
peer destroy

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all passed"
