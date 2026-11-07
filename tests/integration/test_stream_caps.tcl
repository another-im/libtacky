# A stanza over a reader cap must not loop the account (reader audit
# 2026-11-07, H1). A second account raw-sends the victim a ~700-byte message
# nested past MAX_DEPTH. Before the fix the victim's stream core refused it
# as CLOSED io with no stream error, the session redialled and resumed, the
# server replayed the unacked stanza, and the stream died again -- a lasting
# reconnect loop on every device of the account (and, past the resume
# window, at every login through offline storage and MAM). After the fix the
# core hands the host a flagged stub (a <refused xmlns='urn:tacky:refused:0'/>
# child), which the session counts for XEP-0198, acks and drops: the stream
# stays up and the next message arrives.
#
# The attacker is a raw socket, not a libtacky client: the libtacky writer
# holds itself to the same caps (view.rs), so no libtacky `send` can put an
# over-cap stanza on the wire -- only a foreign client (or a server wrapper,
# carbons/MAM, adding levels) does. The socket is plain TCP: this runs on
# ejabberd, whose rig offers SASL PLAIN in the clear (starttls_required
# false), the configuration the report confirmed passes the poison. Prosody's
# rig requires c2s encryption by default, so the plain probe does not
# authenticate there and the suite skips it (notProsody); the reader change
# is server-agnostic and covered cross-server by the Rust unit tests.

package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::streamcaps {
    variable HOST example.local
    variable VICTIM xmlcapa
    variable ATTACKER xmlcapb

    # ejabberd only: the raw plain-TCP SASL PLAIN probe needs a server that
    # offers it in the clear.
    ::tcltest::testConstraint ejabberdOnly \
        [expr {[info exists ::env(XMPP_SERVER)] && $::env(XMPP_SERVER) eq "ejabberd"}]

    proc env {k} { expr {[info exists ::env($k)] ? $::env($k) : ""} }

    # ── the watched victim: an ordinary libtacky session ──────────────────
    variable readies 0
    variable got {}

    proc onReady {args} {
        variable readies
        incr readies
        set ::test::streamcaps::ready 1
    }
    proc onStanza {c stanza} {
        variable got
        if {[dict get $stanza tag] eq "message"} {
            set body [xsearch $stanza body -get body]
            if {$body ne ""} { lappend got [lindex $body 0] }
        }
        $c durable
    }

    proc dialVictim {} {
        variable HOST; variable VICTIM; variable readies; variable got
        set readies 0
        set got {}
        set ::test::streamcaps::ready 0
        conn victim {*}[server_args] -host $HOST -username $VICTIM -password ${VICTIM}pass \
            -resource dev -autoreconnect 1 -backoff {400 400 400} \
            -onready [list ::test::streamcaps::onReady] \
            -onstanza [list ::test::streamcaps::onStanza victim]
        victim connect
        wait_value ::test::streamcaps::ready 1 20000
        victim write [j presence]
        # onReady set ready too; normalise the count to "one ready so far".
        after 300 {set ::test::streamcaps::settle 1}
        vwait ::test::streamcaps::settle
    }

    # Wait until the victim has received a message whose body is $text.
    proc await_body {text {ms 8000}} {
        variable got
        set end [expr {[clock milliseconds] + $ms}]
        while {$text ni $got && [clock milliseconds] < $end} {
            after 200 {set ::test::streamcaps::tick 1}
            vwait ::test::streamcaps::tick
        }
        return [expr {$text in $got}]
    }

    # ── the raw attacker: plain TCP, SASL PLAIN, bind, one poison stanza ───
    variable sock ""
    variable rbuf ""

    proc onReadable {} {
        variable sock; variable rbuf
        if {[eof $sock]} { catch {close $sock}; set ::test::streamcaps::sclosed 1; return }
        append rbuf [read $sock]
        set ::test::streamcaps::spoke 1
    }
    proc rawWait {pattern {timeout 10000}} {
        variable rbuf
        set end [expr {[clock milliseconds] + $timeout}]
        while {![regexp $pattern $rbuf] && [clock milliseconds] < $end} {
            after 150 {set ::test::streamcaps::spoke 1}
            vwait ::test::streamcaps::spoke
        }
        return [regexp $pattern $rbuf]
    }
    proc rawSend {s} { variable sock; puts -nonewline $sock $s; flush $sock }

    proc attackerConnect {} {
        variable HOST; variable ATTACKER; variable sock; variable rbuf
        set rbuf ""
        set addr [server_address]
        set port $::test::server::PORT
        set sock [socket $addr $port]
        fconfigure $sock -translation binary -buffering none -blocking 0
        fileevent $sock readable [list ::test::streamcaps::onReadable]
        rawSend "<?xml version='1.0'?><stream:stream to='$HOST' version='1.0' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>"
        if {![rawWait {<(stream:)?features}]} { error "attacker: no stream features" }
        if {![regexp {PLAIN} $rbuf]} { error "attacker: server offers no SASL PLAIN in the clear" }
        set auth [binary encode base64 "\x00$ATTACKER\x00${ATTACKER}pass"]
        set rbuf ""
        rawSend "<auth xmlns='urn:ietf:params:xml:ns:xmpp-sasl' mechanism='PLAIN'>$auth</auth>"
        if {![rawWait {<success}]} { error "attacker: SASL PLAIN failed: $rbuf" }
        # New stream over the authenticated connection, then resource bind.
        set rbuf ""
        rawSend "<?xml version='1.0'?><stream:stream to='$HOST' version='1.0' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>"
        if {![rawWait {<(stream:)?features}]} { error "attacker: no features after auth" }
        set rbuf ""
        rawSend "<iq type='set' id='bind1'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><resource>atk</resource></bind></iq>"
        if {![rawWait {id=['\"]bind1['\"][^>]*type=['\"]result|type=['\"]result['\"][^>]*id=['\"]bind1}]} {
            error "attacker: resource bind failed: $rbuf"
        }
        rawSend "<presence/>"
    }

    # A ~700-byte <message> nested `depth` elements deep inside <x/>.
    proc poison {id depth} {
        variable VICTIM; variable HOST
        set open [string repeat "<a>" $depth]
        set close [string repeat "</a>" $depth]
        return "<message to='$VICTIM@$HOST' id='$id' type='chat'><body>poison</body><x xmlns='urn:tacky:test:deep'>$open$close</x></message>"
    }

    proc cleanup {} {
        variable sock
        catch {rawSend "</stream:stream>"}
        catch {close $sock}
        catch {victim close}
        catch {victim destroy}
    }
}

test streamcaps-depth-no-loop {an over-MAX_DEPTH message does not loop the victim's account; it is dropped and the stream stays up} \
    -constraints {withServer ejabberdOnly} -body {
        namespace eval ::test::streamcaps {
            dialVictim
            attackerConnect
            set before $readies
            # Past MAX_DEPTH (100): the victim's reader refuses the subtree.
            rawSend [poison poison1 110]
            # Give the loop time to manifest (redial + resume + replay).
            after 6000 {set ::test::streamcaps::waited 1}
            vwait ::test::streamcaps::waited
            set looped [expr {$readies > $before}]
            # After the fix the victim is still the same single session: a
            # fresh, ordinary message from the attacker reaches it.
            rawSend "<message to='$VICTIM@$HOST' id='after1' type='chat'><body>after</body></message>"
            set arrived [await_body after 8000]
            set out [list looped $looped readies_grew [expr {$readies - $before}] after_arrived $arrived]
            cleanup
            set out
        }
    } -result {looped 0 readies_grew 0 after_arrived 1}

cleanupTests
