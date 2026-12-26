# A stanza over a reader cap must not loop the account (reader audit
# 2026-11-07, H1). A second account raw-sends the victim a ~700-byte message
# nested past MAX_DEPTH. Before the fix the victim's stream core refused it
# as CLOSED io with no stream error, the session redialled and resumed, the
# server replayed the unacked stanza, and the stream died again -- a lasting
# reconnect loop on every device of the account (and, past the resume
# window, at every login through offline storage and MAM). After the fix the
# core hands the host a flagged stub (a <refused xmlns='https://ns.another.im/refused/0'/>
# child), which the session counts for XEP-0198, acks and drops: the stream
# stays up and the next message arrives.
#
# The attacker is a raw socket, not a libtacky client: the libtacky writer
# holds itself to the same caps (view.rs), so no libtacky `send` can put an
# over-cap stanza on the wire -- only a foreign client (or a server wrapper,
# carbons/MAM, adding levels) does. The socket is plain TCP on ejabberd,
# whose rig offers SASL PLAIN in the clear, the configuration the report
# confirmed passes the poison, and STARTTLS first where the server wants it
# (Prosody). The reader's side is covered by the Rust unit tests too.

package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::streamcaps {
    variable HOST example.local
    variable VICTIM xmlcapa
    variable ATTACKER xmlcapb

    # The servers whose rigs let the raw stream in: with SASL PLAIN, in the
    # clear or under STARTTLS, or with SCRAM-SHA-1.
    ::tcltest::testConstraint rawStream \
        [expr {[info exists ::env(XMPP_SERVER)] && $::env(XMPP_SERVER) in {ejabberd prosody openfire}}]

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
        # A server that wants the link encrypted first (Prosody's rig): the
        # library's own TLS under the raw socket.
        if {![regexp {PLAIN} $rbuf] && [regexp {<starttls} $rbuf]} {
            set rbuf ""
            rawSend "<starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>"
            if {![rawWait {<proceed}]} { error "attacker: no STARTTLS: $rbuf" }
            fileevent $sock readable {}
            fconfigure $sock -blocking 1
            tacky::core::net::tls::import $sock -servername $HOST \
                {*}[if {[server_tls_ca] ne ""} {list -cafile [server_tls_ca]}]
            fconfigure $sock -translation binary -buffering none -blocking 0
            fileevent $sock readable [list ::test::streamcaps::onReadable]
            set rbuf ""
            rawSend "<?xml version='1.0'?><stream:stream to='$HOST' version='1.0' xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>"
            if {![rawWait {<(stream:)?features}]} { error "attacker: no stream features under TLS" }
        }
        # Our Openfire has SCRAM and no PLAIN.
        set plain [regexp {>PLAIN<} $rbuf]
        if {!$plain && ![regexp {>SCRAM-SHA-1<} $rbuf]} { error "attacker: server offers neither SASL PLAIN nor SCRAM-SHA-1: $rbuf" }
        set ns urn:ietf:params:xml:ns:xmpp-sasl
        set rbuf ""
        if {$plain} {
            rawSend "<auth xmlns='$ns' mechanism='PLAIN'>[binary encode base64 "\x00$ATTACKER\x00${ATTACKER}pass"]</auth>"
        } else {
            set scram ::tacky::xmpp::session::scram
            set first [${scram}::ClientFirst sha-1 $ATTACKER [${scram}::Nonce] n]
            rawSend "<auth xmlns='$ns' mechanism='SCRAM-SHA-1'>[binary encode base64 $first]</auth>"
            if {![rawWait {<challenge[^>]*>([^<]+)<}]} { error "attacker: no SCRAM challenge: $rbuf" }
            regexp {<challenge[^>]*>([^<]+)<} $rbuf -> challenge
            set rbuf ""
            lassign [${scram}::ClientFinal sha-1 ${ATTACKER}pass $first [binary decode base64 $challenge] ""] final
            rawSend "<response xmlns='$ns'>[binary encode base64 $final]</response>"
        }
        if {![rawWait {<success}]} { error "attacker: SASL failed: $rbuf" }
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
        return "<message to='$VICTIM@$HOST' id='$id' type='chat'><body>poison</body><x xmlns='https://ns.another.im/test/deep'>$open$close</x></message>"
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
    -constraints {withServer rawStream} -body {
        namespace eval ::test::streamcaps {
            dialVictim
            attackerConnect
            set before $readies
            # Past MAX_DEPTH (100): the victim's reader refuses the subtree.
            rawSend [poison poison1 110]
            # And past what the reader once would not skip (1024).
            rawSend [poison poison1b 1100]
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

# The same poison in the archive: sent while the victim is signed out, it
# comes back by the catch-up walk inside <result><forwarded/></result> (and
# by offline storage), where it ended the stream at every login before the
# fix. The walk (and its peek) read one row a page here, so that a page
# holds nothing but the stub: the walk must go on past it to the messages
# behind, and the next login must be as quiet.
namespace eval ::test::streamcaps {
    variable ME xmlcapa@example.local
    variable states {}

    proc onState {ev} {
        variable ME
        variable states
        if {[dict get $ev -acc] eq $ME} { lappend states [dict get $ev -state] }
    }
    proc connects {} {
        variable states
        llength [lsearch -all -exact $states connected]
    }

    # Sign the victim in and wait for its walk: {count queries}.
    proc comeBack {} {
        variable ME
        set ::test::streamcaps::pages 0
        set ::test::streamcaps::settled 0
        set ::test::streamcaps::count ""
        set q [tacky listen mam <QueryEnd> -acc $ME \
            {apply {{ev} { incr ::test::streamcaps::pages }}}]
        set d [tacky listen message <CatchupDone> -acc $ME -jid "" \
            {apply {{ev} {
                set ::test::streamcaps::count [dict get $ev -count]
                set ::test::streamcaps::settled 1
            }}}]
        tacky account enable -acc $ME
        try {
            wait_var ::test::streamcaps::settled 60000
        } finally {
            tacky unlisten $q
            tacky unlisten $d
        }
        list $::test::streamcaps::count $::test::streamcaps::pages
    }

    proc rawPing {id} {
        variable HOST
        rawSend "<iq type='get' id='$id' to='$HOST'><ping xmlns='urn:xmpp:ping'/></iq>"
        if {![rawWait "id=\['\"\]$id\['\"\]"]} { error "attacker: no answer to ping $id" }
    }

    proc stored {text} {
        variable ME; variable ATTACKER; variable HOST
        set bodies {}
        foreach m [dict get [[tacky client $ME] message messagestore get latest $ATTACKER@$HOST 100] messages] {
            lappend bodies [::test::helpers::msgText $m]
        }
        expr {$text in $bodies}
    }
}

test streamcaps-archive-walk-goes-past {an over-cap message in the archive comes back by the catch-up as a dropped stub: the walk goes on past it, the message behind it is stored, and no login loops} \
    -constraints {withServer rawStream} -setup {
        set ::test::streamcaps::savedPageMax $::tacky_message::ForwardPageMax
        set ::test::streamcaps::savedPeekMax $::tacky_message::PeekPageMax
        set ::tacky_message::ForwardPageMax 1
        set ::tacky_message::PeekPageMax 1
        server_tacky
        set ::test::streamcaps::states {}
        set ::test::streamcaps::stag [tacky listen conn <State> ::test::streamcaps::onState]
    } -cleanup {
        catch {tacky unlisten $::test::streamcaps::stag}
        catch {::test::streamcaps::cleanup}
        catch {server_tacky_destroy}
        set ::tacky_message::ForwardPageMax $::test::streamcaps::savedPageMax
        set ::tacky_message::PeekPageMax $::test::streamcaps::savedPeekMax
    } -body {
        namespace eval ::test::streamcaps {
            tacky account add -acc $ME -password ${VICTIM}pass -domain $HOST -username $VICTIM
            # Signed in, with a message of the attacker's stored live: the
            # anchor the next login's walk continues after.
            comeBack
            attackerConnect
            rawSend "<message to='$ME' id='anchor2' type='chat'><body>anchor2</body></message>"
            set end [expr {[clock milliseconds] + 10000}]
            while {![stored anchor2] && [clock milliseconds] < $end} {
                after 200 {set ::test::streamcaps::tick 1}
                vwait ::test::streamcaps::tick
            }
            if {![stored anchor2]} { error "the anchor was not stored" }
            tacky account disable -acc $ME
            # Right after the stored anchor: the poison, the message behind
            # it, and more after, so that the peek's one-row page does not
            # reach the anchor and the forward walk reads the archive from
            # it, a row a page.
            rawSend [poison poison2 110]
            rawSend [poison poison2b 1100]
            rawSend "<message to='$ME' id='after2' type='chat'><body>after2</body></message>"
            for {set i 0} {$i < 55} {incr i} {
                rawSend "<message to='$ME' id='fill$i' type='chat'><body>fill $i</body></message>"
            }
            rawPing flush2
            set before [connects]
            # Each walk page's row count, as OnCatchup is handed it: the
            # first page after the anchor is the poison alone, a stub the
            # session dropped, so it holds no row -- and the walk must ask
            # for the next one all the same.
            set ::test::streamcaps::walkRows {}
            set tr [list apply {{cmd op} {
                lappend ::test::streamcaps::walkRows [llength [dict get [lindex $cmd end] messages]]
            }}]
            mock_trace add ::tacky_message_accountwalk OnCatchup enter $tr
            try {
                lassign [comeBack] count pages
            } finally {
                mock_trace remove ::tacky_message_accountwalk OnCatchup enter $tr
            }
            set rows $::test::streamcaps::walkRows
            # Let a loop show itself, as in the live case.
            after 4000 {set ::test::streamcaps::waited 1}
            vwait ::test::streamcaps::waited
            set first [list reconnects [expr {[connects] - $before - 1}] \
                after2_stored [stored after2] poison_stored [stored poison] \
                stub_page_empty [expr {[lindex $rows 0] == 0}] walked_past [expr {[llength $rows] > 2}] \
                fill_stored [stored {fill 54}]]
            # The next login: the stub is behind the walk, nothing loops.
            tacky account disable -acc $ME
            set before [connects]
            comeBack
            after 3000 {set ::test::streamcaps::waited 1}
            vwait ::test::streamcaps::waited
            lappend first second_reconnects [expr {[connects] - $before - 1}]
            set first
        }
    } -result {reconnects 0 after2_stored 1 poison_stored 0 stub_page_empty 1 walked_past 1 fill_stored 1 second_reconnects 0}

cleanupTests
