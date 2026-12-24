# The auto-download gate's sender half in a real server's room (since
# 1.3.0-beta6; the user, 2026-11-22: "in MUCs, even from my contacts I
# don't receive images automatically, and that's a bug"): a file romeo
# sends to a room juliet owns is admitted for her automatic download once
# they are mutual contacts -- by the real JID the room shows her as its
# moderator, and by the occupant id after he left where the room vouches
# for ids -- and refused while he is a stranger, unless she trusts him.
# The fetch itself is test_file.tcl's: the rig's upload service is on the
# loopback, which an automatic fetch never dials (the host half). And a
# sender juliet trusts on one device is trusted on her second one once the
# two verified each other (the sync store's verified tier, since 1.4.0).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::senders_int {

    variable HOST "example.local"
    variable TIMEOUT 20000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable ROOM sendersroom@conference.example.local
    variable n 0

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable HOST
        server_tacky
        tacky setting set -key tls_ca_file -value [server_tls_ca]
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        foreach a [list $ROMEO $JULIET] { tacky account enable -acc $a }
        wait_events [list \
            [list conn <State> -acc $ROMEO -state connected] \
            [list conn <State> -acc $JULIET -state connected] \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]]
        # Strangers to start with: an earlier suite on the same rig may
        # have left them mutual contacts (the 1.3.0-beta6 gate's
        # stranger=1 on both servers).
        server_unfriend $ROMEO $JULIET
        # ... and romeo none of juliet's trusted senders (a run cut short
        # between the body's trust and untrust leaves him in her list).
        catch {tacky file untrust_sender -acc $JULIET -jid $ROMEO}
    }

    proc cleanup {} {
        variable B
        if {$B ne ""} { catch {$B destroy} }
        set B ""
        catch {tacky destroy}
    }

    variable B ""

    proc settle {ms} {
        variable n
        set v [namespace current]::settled[incr n]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    # Juliet's second device: another libtacky client of her account beside
    # the `tacky` one, with a store of its own, its identity up.
    proc twin {} {
        variable B
        variable HOST
        set B [tacky_client [namespace current]::julietb -username juliet \
            -password julietpass -host $HOST -resource b[clock microseconds] -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $B connect
        waitUntil {[jid resource [$B cget -jid]] ne "" && [$B conn isReady]}
        waitUntil {[$B omemo device_id] != 0}
        return $B
    }

    # Join the room as $nick; the first one creates it (an instant room)
    # and owns it, a moderator who sees every real JID.
    proc joinRoom {acc nick {create 0}} {
        variable ROOM
        variable TIMEOUT
        variable n
        set var [namespace current]::joined[incr n]
        set $var 0
        set tag [tacky listen muc <Joined> -acc $acc -jid $ROOM [list apply {{v args} { set $v 1 }} $var]]
        [tacky client $acc] muc join -jid $ROOM -nick $nick
        wait_var $var $TIMEOUT
        tacky unlisten $tag
        if {$create} {
            set done [namespace current]::created[incr n]
            set $done 0
            [tacky client $acc] muc create_instant -jid $ROOM -command [list apply {{v args} { set $v 1 }} $done]
            wait_var $done $TIMEOUT
        }
    }

    # Romeo's file announcement in the room (body and OOB, as any client
    # sends one); juliet's row of it.
    proc sendFile {url} {
        variable ROMEO
        variable JULIET
        variable ROOM
        variable TIMEOUT
        set var [namespace current]::arrived
        set $var ""
        set tag [tacky listen message <New> -acc $JULIET -jid $ROOM?join [list apply {{var ev} {
            set m [dict get $ev -message]
            if {[llength [dict getdef $m content attachments {}]]} { set $var $m }
        }} $var]]
        [tacky client $ROMEO] write [j message -to $ROOM -type groupchat -id f[clock microseconds] {
            j body -body $url
            j x -ns jabber:x:oob { j url -body $url }
        }]
        wait_var $var $TIMEOUT
        tacky unlisten $tag
        return [set $var]
    }

    proc admitted {row} {
        variable JULIET
        tacky file sender_admitted -acc $JULIET -from [dict get $row from_jid] \
            -occupant_id [dict get $row occupant_id]
    }

    set common {
        -constraints withServer
        -setup { ::test::senders_int::setup }
        -cleanup { ::test::senders_int::cleanup }
    }

    test senders-int-room-file-from-a-contact-is-admitted \
        {romeo's file in juliet's room: refused while a stranger, admitted once mutual contacts (the real JID the room shows its moderator), by the occupant id after he left where the room vouches for ids; a trusted stranger's admitted too} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            joinRoom $JULIET juliet 1
            joinRoom $ROMEO romeo
            set row [sendFile https://upload.example.local/a/pic.png]
            set out [list stranger=[admitted $row]]
            tacky file trust_sender -acc $JULIET -jid $ROMEO
            lappend out trusted=[admitted $row]
            tacky file untrust_sender -acc $JULIET -jid $ROMEO
            lappend out untrusted=[admitted $row]
            server_befriend $ROMEO $JULIET
            # Mutual once juliet's client has the roster push of it.
            server_await_both $ROMEO $JULIET
            lappend out contact=[admitted $row]
            set occ [dict get $row occupant_id]
            tacky muc leave -acc $ROMEO -jid $ROOM
            set deadline [expr {[clock milliseconds] + 5000}]
            while {[[tacky client $JULIET] muc occupant -jid $ROOM -nick romeo] ne ""
                    && [clock milliseconds] < $deadline} {
                after 50 [list set ::test::senders_int::tick 1]
                vwait ::test::senders_int::tick
            }
            # Gone: by the id the room vouched for (learnt), never the nick alone.
            lappend out gone=[expr {$occ eq "" ? 1 : [admitted $row]}] \
                nickAlone=[tacky file sender_admitted -acc $JULIET -from $ROOM/romeo]
        } -result {stranger=0 trusted=1 untrusted=0 contact=1 gone=1 nickAlone=0}

    test senders-int-a-sender-trusted-on-one-device-is-trusted-on-the-other \
        {two devices of juliet's that verified each other: a sender trusted on the one is trusted on the other through the sync store's verified tier, and untrusted there once untrusted} \
        {*}$common -body {
            variable JULIET
            set A [tacky client $JULIET]
            set B [twin]
            set devA [$A omemo device_id]
            set devB [$B omemo device_id]
            waitUntil {![catch {$A omemo SetTrust -jid $JULIET -device $devB -state trusted}]}
            waitUntil {![catch {$B omemo SetTrust -jid $JULIET -device $devA -state trusted}]}
            settle 2000
            set who friend[clock microseconds]@example.local
            $A file trust_sender -jid $who
            waitUntil {$who in [lmap e [$B file trusted_senders] { dict get $e jid }]}
            set out [list trusted=[$B file sender_admitted -from $who/phone]]
            $A file untrust_sender -jid $who
            waitUntil {$who ni [lmap e [$B file trusted_senders] { dict get $e jid }]}
            lappend out untrusted=[$B file sender_admitted -from $who/phone]
        } -result {trusted=1 untrusted=0}
}

cleanupTests
