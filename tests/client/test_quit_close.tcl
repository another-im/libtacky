# A host's quit and its accounts' streams (2026-10-21): tacky_type's
# destructor closes every account's stream politely first and then destroys
# the clients inside one shared bound (session.tcl's `finishing`,
# CLOSE_WAIT_MS), so each close finishes -- the teardown's last stanzas and
# the footer reach the server, which then ends the session instead of
# keeping it for a resumption -- and a server that reads nothing more holds
# the quit CLOSE_WAIT_MS at most in all, not once per account. Over
# mock_stream.tcl, whose `finish` flushes a closing handle's queue at once
# and, on a stalled handle, lets its bound pass on the virtual clock.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::sessionrig

namespace eval ::test::quitclose {
    variable ACCS {romeo@example.test juliet@example.test}

    # The rig's scripted server, answering as the account on $h.
    proc serveAs {jid h node} {
        set ::rig::Server(jid) $jid/desk
        ::rig::Serve $h $node
    }

    proc up {} {
        variable ACCS
        mockstream::install
        mockstream::clock virtual
        mockstream::orphans
        mockstream::finishes
        array set ::rig::Server {sid sid-1 resume resumed resume_h "" failed_h ""
            enabled 1 auto 1}
        set ::rig::Server(post) "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/><sm xmlns='urn:xmpp:sm:3'/>"
        tacky_fixture_create [lindex [dict get [tacky_modes] direct] 0] -transfer builtin
        set hs {}
        foreach jid $ACCS {
            set before [mockstream::handles]
            # The scripted server offers RFC 6120 SASL alone (below).
            tacky account add -acc $jid -password secret -domain example.test \
                -username [lindex [split $jid @] 0] -sasl2 0
            tacky account enable -acc $jid
            set h [lindex [lmap x [mockstream::handles] { if {$x in $before} continue; set x }] 0]
            mockstream::onsend $h [list ::test::quitclose::serveAs $jid]
            mockstream::opened $h
            mockstream::header $h
            mockstream::features $h "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><mechanism>PLAIN</mechanism></mechanisms>"
            lappend hs $h
        }
        set deadline [expr {[clock milliseconds] + 5000}]
        while {[clock milliseconds] < $deadline} {
            set ready 1
            foreach jid $ACCS {
                if {![[tacky client $jid] conn isReady]} { set ready 0 }
            }
            if {$ready} break
            update
            after 5
        }
        foreach h $hs { mockstream::wire $h }
        return $hs
    }

    proc down {} {
        catch {tacky destroy}
        mockstream::uninstall
    }

    test quit-close-every-footer-reaches-the-server {tacky destroy right after the accounts were up: each account's stream ends with its footer, written though no turn of the loop came between the close and the destroy} \
        -setup { set hs [::test::quitclose::up] } -cleanup { ::test::quitclose::down } -body {
            set ready [lmap jid $ACCS { [tacky client $jid] conn isReady }]
            mockstream::finishes
            tacky destroy
            set w [mockstream::orphans]
            list $ready [regexp -all {</stream:stream>} $w] \
                [llength [mockstream::finishes]] [lmap h $hs { mockstream::exists $h }]
        } -result {{1 1} 2 2 {0 0}}

    test quit-close-one-bound-in-all {with a server that reads nothing more, the quit waits CLOSE_WAIT_MS in all: the first account's finish takes the whole bound, the second's what is left, nothing} \
        -setup { set hs [::test::quitclose::up] } -cleanup { ::test::quitclose::down } -body {
            foreach h $hs { mockstream::stalled $h 1 }
            mockstream::finishes
            set t0 [tacky::core::stream now]
            tacky destroy
            set f [mockstream::finishes]
            list [llength $f] [lindex $f 0] [lindex $f 1] \
                [expr {[tacky::core::stream now] - $t0 <= $::tacky::xmpp::session::CLOSE_WAIT_MS}]
        } -result [list 2 $::tacky::xmpp::session::CLOSE_WAIT_MS 0 1]

    test quit-close-account-remove-disables-push-ahead-of-the-footer {account remove: the disable of a declared push target is on the wire before the stream's footer, though the requests still unanswered are withdrawn after it} \
        -setup { set hs [::test::quitclose::up] } -cleanup { ::test::quitclose::down } -body {
            set jid [lindex $ACCS 0]
            set h [lindex $hs 0]
            tacky push set_target -acc $jid -serviceJid push.example.org -node tok-1
            mockstream::wire $h
            mockstream::orphans
            tacky account remove -acc $jid
            for {set i 0} {$i < 20} {incr i} { update; after 5 }
            set w [expr {[mockstream::exists $h] ? [mockstream::wire $h] : ""}][mockstream::orphans]
            set at [string first <disable $w]
            list [expr {$at >= 0}] [expr {$at < [string first </stream:stream> $w]}]
        } -result {1 1}
}
