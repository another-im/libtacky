# MUX channels are OMEMO channels (the OM round, 2026-11-28; the MUX
# service's feat/om-omemo-channels): a room made by mux create, two members
# (romeo the owner, juliet who joined), each channel's chat encrypted to
# every member's devices through the room OMEMO path (member lists from
# muc#admin, the affiliation notices), the lobby in the clear.
#
#   mux-omemo-1  a channel is an OMEMO room with no switch; a message
#                under OMEMO 2 reaches the other member decrypted
#   mux-omemo-2  the same under OMEMO 0.3 (the sender's mode legacy)
#   mux-omemo-3  a member offline gets the message from the archive,
#                decrypted (MAM catch-up)
#   mux-omemo-4  a member who left the room is dropped from the targets:
#                the next message is not encrypted to her and never reaches her
#   mux-omemo-5  the lobby stays in the clear
#   mux-omemo-6  a declared guest (an account joining with <guest/>) joins
#                a channel, reads and writes encrypted, is encrypted to
#                without anyone's say (blind trust off), leaves and is
#                dropped from the targets
#   mux-omemo-6b an anonymous login's join of an OMEMO channel is refused at
#                once, not-acceptable, the service's words reaching the host
#                (mux-0 8.1: an OMEMO channel's MUC face is not for it)
#   mux-omemo-7  over s2s (the peer rig: remy@remote.local): a remote member
#                reads and writes the channel encrypted
#
# Needs a MUX component of the OM branch on the rig's component port:
# MUX_E2E=1 and XMPP_COMPONENT_DOMAIN served by mux (tests/servers/with_mux.sh,
# MUX_SRC naming a mux checkout to run from source). Skipped otherwise;
# mux-omemo-7 also needs the peer rig (E2E_REMOTE_PORT, tests/servers/mux_s2s.sh).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mux_omemo_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable R romeo@example.local
    variable J juliet@example.local
    variable ANON [expr {[info exists ::env(XMPP_ANON_DOMAIN)] ? $::env(XMPP_ANON_DOMAIN) : ""}]
    variable REMOTE [expr {[info exists ::env(E2E_REMOTE_DOMAIN)] ? $::env(E2E_REMOTE_DOMAIN) : "remote.local"}]
    variable Seq 0

    testConstraint muxRig [expr {[info exists ::env(MUX_E2E)] && $::env(MUX_E2E) eq "1"
        && [info exists ::env(XMPP_COMPONENT_DOMAIN)]}]
    testConstraint anonRig [expr {$ANON ne ""}]
    testConstraint s2sRig [expr {[info exists ::env(E2E_REMOTE_PORT)] && $::env(E2E_REMOTE_PORT) ne ""}]

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 150
        }
        error "never true within ${ms} ms: $script"
    }

    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::Seq]
        set $var ""
        {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }

    proc c {acc} { tacky client $acc }

    proc account {acc {password ""} {extra {}}} {
        variable TIMEOUT
        set u [jid username $acc]
        if {$password eq ""} { set password ${u}pass }
        tacky account add -acc $acc -password $password -domain [jid domain $acc] -username $u {*}$extra
        tacky account enable -acc $acc
        catch {[c $acc] conn console_backlog 400}
        wait_events [list [list message <CatchupDone> -acc $acc -jid ""]] $TIMEOUT
        waitUntil {[tacky omemo device_id -acc $acc] ne ""}
    }

    proc bringUp {} {
        variable R
        variable J
        server_tacky
        account $R
        account $J
    }

    # A fresh room of romeo's, open to join, juliet joined natively; both in
    # the lobby and the first other text channel as the app joins them
    # (bookmarks with autojoin). {room channel}.
    proc roomWithChannel {args} {
        variable R
        variable J
        set svc $::env(XMPP_COMPONENT_DOMAIN)
        set r [call [c $R] mux create -service $svc -name "OM [incr ::test::mux_omemo_int::Seq] [clock milliseconds]" \
            -template team -join_model open {*}$args]
        if {[lindex $r 0] ne "ok"} { error "create: $r" }
        set made [lindex $r 1]
        set room [dict get $made room]
        set chan ""
        foreach ch [dict get $made channels] {
            if {[dict get $ch jid] ne $room && [dict get $ch kind] eq "text"} { set chan [dict get $ch jid]; break }
        }
        if {$chan eq ""} { error "no text channel in [dict get $made channels]" }
        set j [call [c $J] mux join -room $room -nick juliet]
        if {[lindex $j 0] ne "ok"} { error "juliet's join: $j" }
        foreach acc [list $R $J] {
            foreach x [list $room $chan] {
                tacky bookmarks item -acc $acc -jid $x -autojoin 1
            }
        }
        foreach acc [list $R $J] {
            foreach x [list $room $chan] { waitUntil {[joined $acc $x]} }
        }
        # The fresh accounts' OMEMO bundles are on their PEP a moment after
        # their device ids (a send in between leaves the member out).
        settle 2000
        return [list $room $chan]
    }

    proc joined {acc jid} {
        expr {![catch {tacky muc is_joined -acc $acc -jid $jid} j] && $j}
    }

    proc status {acc chan} { tacky omemo room_status -acc $acc -jid $chan }

    # Whether ACC's room status for CHAN lists every JID of WHO as a member,
    # the list complete (their bundles come with the first send's plan).
    proc readyFor {acc chan who} {
        set st [status $acc $chan]
        if {[dict get $st member_list] ne "complete"} { return 0 }
        set have [lmap m [dict get $st members] { dict get $m jid }]
        foreach w $who { if {$w ni $have} { return 0 } }
        return 1
    }

    # Wait for readyFor, saying the status when it never comes.
    proc waitReady {acc chan who {ms 30000}} {
        if {[catch {waitUntil "\[[list readyFor $acc $chan $who]\]" $ms} err]} {
            set st [status $acc $chan]
            error "$err; $acc's status of $chan: [dict filter $st key member_list reasons channel] members\
                [lmap m [dict get $st members] { dict filter $m key jid keys guest }]"
        }
    }

    # ACC's stored rows of CHAN whose body is BODY.
    proc rowsWith {acc chan body} {
        lmap r [[c $acc] message messagestore rows $chan?join] {
            if {[dict get $r body] ne $body} continue
            set r
        }
    }

    # Wait for ACC's row of BODY in CHAN, saying what rows it has when it never comes.
    proc waitRow {acc chan body {ms 30000}} {
        if {[catch {waitUntil "\[llength \[[list rowsWith $acc $chan $body]\]\] == 1" $ms} err]} {
            set rows [lmap r [[c $acc] message messagestore rows $chan?join] {
                list [dict get $r body] [dict get $r encryption] [dict get $r unreadable] [dict get $r from_jid] [dict get $r notice]
            }]
            error "$err; $acc's rows of $chan: $rows"
        }
    }

    # The emojis on ACC's row of BODY in CHAN.
    proc reactionsAt {acc chan body} {
        dict keys [[c $acc] message messagestore reactionsForMessage $chan?join \
            [dict get [lindex [rowsWith $acc $chan $body] 0] timestamp]]
    }

    proc say {acc chan body} {
        tacky message send -acc $acc -chat $chan?join -body $body
    }

    # The groupchat stanza ACC last wrote to CHAN (its console ring).
    proc lastSent {acc chan} {
        set out ""
        catch {
            foreach f [[c $acc] conn console 1] {
                if {[dict get $f dir] ne "out"} continue
                set x [dict get $f xml]
                if {[string match "<message*type='groupchat'*" $x] && [string match "*to='$chan'*" $x]} { set out $x }
            }
        }
        return $out
    }

    # Every OMEMO device id a message's <encrypted/> holds a key for.
    proc keyedDevices {xml} {
        lsort -unique [regexp -all -inline -- {rid=['"]([0-9]+)['"]} $xml]
    }

    test mux-omemo-1 {a MUX channel is an OMEMO room with no switch; a message under OMEMO 2 reaches the other member decrypted, the switch off refused} -constraints muxRig -setup {
        bringUp
    } -body {
        variable R; variable J
        lassign [roomWithChannel] room chan
        waitUntil {[readyFor $R $chan [list $J]] && [readyFor $J $chan [list $R]]}
        set st [status $R $chan]
        set refused [catch {tacky omemo set_enabled -acc $R -jid $chan -value 0}]
        say $R $chan "sealed one"
        waitRow $J $chan "sealed one"
        set row [lindex [rowsWith $J $chan "sealed one"] 0]
        list [dict get $st channel] [dict get $st enabled] [dict get $st offered] $refused \
            [dict get $row encryption] [tacky omemo is_enabled -acc $J -jid $chan]
    } -cleanup {
        server_tacky_destroy
    } -result {1 1 0 1 omemo 1}

    test mux-omemo-1-reaction {a reaction in a channel on OMEMO 2 goes sealed, the emoji not in what is written, is put on the message at the other member, and is taken back} -constraints muxRig -setup {
        bringUp
    } -body {
        variable R; variable J
        lassign [roomWithChannel] room chan
        waitUntil {[readyFor $R $chan [list $J]] && [readyFor $J $chan [list $R]]}
        say $R $chan "react to this"
        waitRow $J $chan "react to this"
        set out {}
        foreach want {1 0} {
            set ts [dict get [lindex [rowsWith $J $chan "react to this"] 0] timestamp]
            tacky message react -acc $J -chat $chan?join -id [row_id_of [c $J] $chan?join $ts] -emoji 👍
            waitUntil "\[reactionsAt $R $chan {react to this}\] eq {[expr {$want ? "👍" : ""}]}"
            set xml [lastSent $J $chan]
            lappend out [regexp {urn:xmpp:omemo:2} $xml] [regexp {reaction|👍|<body} $xml]
        }
        set out
    } -cleanup {
        server_tacky_destroy
    } -result {1 0 1 0}

    test mux-omemo-2 {the same channel under OMEMO 0.3: the sender's mode legacy, the member decrypts it} -constraints muxRig -setup {
        bringUp
    } -body {
        variable R; variable J
        lassign [roomWithChannel] room chan
        waitReady $R $chan [list $J]
        tacky omemo set_mode -acc $R -jid $chan -mode legacy
        # Juliet's 0.3 bundle is fetched by the first legacy send's plan.
        settle 3000
        say $R $chan "legacy one"
        waitRow $J $chan "legacy one"
        set x [lastSent $R $chan]
        list [dict get [lindex [rowsWith $J $chan "legacy one"] 0] encryption] \
            [string match *eu.siacs.conversations.axolotl* $x] [string match *urn:xmpp:omemo:2* $x]
    } -cleanup {
        server_tacky_destroy
    } -result {omemo 1 0}

    test mux-omemo-3 {a member offline when the message is written gets it from the channel's archive at her next sign-in, decrypted} -constraints muxRig -setup {
        bringUp
    } -body {
        variable R; variable J; variable TIMEOUT
        lassign [roomWithChannel] room chan
        waitReady $R $chan [list $J]
        tacky account disable -acc $J
        settle 1500
        say $R $chan "while away"
        waitRow $R $chan "while away" 20000
        if {[catch {waitUntil {[dict get [lindex [rowsWith $R $chan "while away"] 0] server_id] ne ""} 20000}]} {
            error "not sent: [lindex [rowsWith $R $chan "while away"] 0]"
        }
        tacky account enable -acc $J
        wait_events [list [list message <CatchupDone> -acc $J -jid ""]] $TIMEOUT
        waitRow $J $chan "while away" 40000
        dict get [lindex [rowsWith $J $chan "while away"] 0] encryption
    } -cleanup {
        server_tacky_destroy
    } -result omemo

    test mux-omemo-4 {a member who left the room is dropped from the channel's targets: the next message keys none of her devices and never reaches her} -constraints muxRig -setup {
        bringUp
    } -body {
        variable R; variable J
        lassign [roomWithChannel] room chan
        waitReady $R $chan [list $J]
        set jdev [tacky omemo device_id -acc $J]
        say $R $chan "before"
        waitRow $J $chan "before"
        set before [expr {$jdev in [keyedDevices [lastSent $R $chan]]}]
        call [c $J] mux leave -room $room
        waitUntil {$J ni [lmap m [dict get [status $R $chan] members] { dict get $m jid }]} 20000
        say $R $chan "after"
        waitRow $R $chan after 20000
        if {[catch {waitUntil {[dict get [lindex [rowsWith $R $chan after] 0] server_id] ne ""} 20000}]} {
            error "not sent: [lindex [rowsWith $R $chan after] 0]"
        }
        settle 3000
        list $before [expr {$jdev in [keyedDevices [lastSent $R $chan]]}] [llength [rowsWith $J $chan "after"]]
    } -cleanup {
        server_tacky_destroy
    } -result {1 0 0}

    test mux-omemo-5 {the lobby stays in the clear: semi-anonymous, no OMEMO, a message there is plain} -constraints muxRig -setup {
        bringUp
    } -body {
        variable R; variable J
        lassign [roomWithChannel] room chan
        say $R $room "plain lobby"
        waitUntil {[llength [rowsWith $J $room "plain lobby"]] == 1}
        list [tacky omemo is_enabled -acc $R -jid $room] [dict get [status $R $room] channel] \
            [dict get [lindex [rowsWith $J $room "plain lobby"] 0] encryption] \
            [string match "*<body>plain lobby</body>*" [lastSent $R $room]]
    } -cleanup {
        server_tacky_destroy
    } -result {0 0 {} 1}

    # A declared guest: an account that joins with <guest/> (mux-0 8.1).
    # libtacky declares it for an anonymous login only (client GuestMark),
    # so the case's account declares it by a GuestMark of its own. Under
    # mux-0 6.1 it is shown the members' JIDs in an OMEMO channel, as its
    # OMEMO needs, and the members encrypt to it.
    test mux-omemo-6 {a declared guest joins a channel: encrypted to without anyone's say (blind trust off, marked a guest), reads and writes encrypted, leaves and is dropped from the targets} -constraints {muxRig} -setup {
        bringUp
    } -body {
        variable R; variable J; variable HOST; variable TIMEOUT
        set G omemoa@$HOST
        lassign [roomWithChannel -guests 1] room chan
        tacky omemo set_blind_trust -acc $R -value 0
        account $G
        oo::objdefine [c $G] method GuestMark -export {} { return [j guest -ns https://ns.another.im/mux/0] }
        set g [call [c $G] mux join -room $room -nick visitor]
        if {[lindex $g 0] ne "ok"} { error "guest join: $g" }
        tacky muc join -acc $G -jid $chan -nick visitor
        waitUntil {[joined $G $chan]}
        waitReady $R $chan [list $J $G] 40000
        waitReady $G $chan [list $R $J] 40000
        set mk [lsearch -inline -index 1 [lmap m [dict get [status $R $chan] members] { list [dict get $m guest] [dict get $m jid] }] $G]
        say $R $chan "hello visitor"
        waitRow $G $chan "hello visitor"
        say $G $chan "hello from the guest"
        waitRow $R $chan "hello from the guest"
        set gdev [tacky omemo device_id -acc $G]
        set rows [list [dict get [lindex [rowsWith $G $chan "hello visitor"] 0] encryption] \
            [dict get [lindex [rowsWith $R $chan "hello from the guest"] 0] encryption] \
            [expr {$gdev in [keyedDevices [lastSent $R $chan]]}]]
        tacky account remove -acc $G
        waitUntil {$G ni [lmap m [dict get [status $R $chan] members] { dict get $m jid }]} 30000
        say $R $chan "after the guest"
        settle 2000
        list $mk {*}$rows [expr {$gdev in [keyedDevices [lastSent $R $chan]]}]
    } -cleanup {
        catch {tacky account remove -acc $G}
        server_tacky_destroy
    } -result {{1 *} omemo omemo 1 0} -match glob

    # An anonymous login has no OMEMO identity a member could trust and is
    # shown no JID: the service refuses its MUC join of an OMEMO channel
    # (not-acceptable, cancel, "join it with an account"). The join ends
    # at the refusal, its words reaching the host, and nothing is joined.
    test mux-omemo-6b {an anonymous login's join of an OMEMO channel is refused at once, not-acceptable, with the service's words} -constraints {muxRig anonRig} -setup {
        bringUp
    } -body {
        variable ANON; variable TIMEOUT
        lassign [roomWithChannel -guests 1] room chan
        set v [namespace current]::_ready
        set $v ""
        set t [tacky listen account <Ready> -acc $ANON [list apply {{v ev} { set $v $ev }} $v]]
        tacky account add -acc $ANON -anonymous 1 -nick Visitor
        tacky account enable -acc $ANON
        wait_var $v $TIMEOUT
        tacky unlisten $t
        set g [call [c $ANON] mux join -room $room]
        if {[lindex $g 0] ne "ok"} { error "guest join: $g" }
        set ev [namespace current]::_muced
        set $ev ""
        set t [tacky listen muc <Error> -acc $ANON -jid $chan [list apply {{v e} { set $v [dict get $e -error] }} $ev]]
        set t0 [clock milliseconds]
        set r [call [c $ANON] muc join -jid $chan]
        set took [expr {[clock milliseconds] - $t0}]
        if {[set $ev] eq ""} { wait_var $ev $TIMEOUT }
        tacky unlisten $t
        list [lindex $r 0] [string match "*join it with an account*" [lindex $r 1]] \
            [set $ev] [expr {$took < 10000}] [joined $ANON $chan]
    } -cleanup {
        catch {tacky account remove -acc $ANON}
        server_tacky_destroy
    } -result {error 1 not-acceptable 1 0}

    test mux-omemo-7 {over s2s: a member of another server joins the channel, reads and writes it encrypted} -constraints {muxRig s2sRig} -setup {
        bringUp
    } -body {
        variable R; variable J; variable REMOTE; variable TIMEOUT
        set remy remy@$REMOTE
        # The peer rig's own CA, trusted beside the first rig's.
        tacky setting set -key tls_ca_file -value $::env(E2E_REMOTE_CA)
        tacky account add -acc $remy -password remypass -domain $REMOTE -username remy \
            -host 127.0.0.1 -port $::env(E2E_REMOTE_PORT)
        tacky account enable -acc $remy
        wait_events [list [list message <CatchupDone> -acc $remy -jid ""]] $TIMEOUT
        waitUntil {[tacky omemo device_id -acc $remy] ne ""}
        lassign [roomWithChannel] room chan
        set j [call [c $remy] mux join -room $room -nick remy]
        if {[lindex $j 0] ne "ok"} { error "remy's join: $j" }
        foreach x [list $room $chan] { tacky bookmarks item -acc $remy -jid $x -autojoin 1 }
        waitUntil {[joined $remy $chan]}
        waitUntil {[readyFor $R $chan [list $J $remy]] && [readyFor $remy $chan [list $R]]} 40000
        say $R $chan "over s2s"
        waitRow $remy $chan "over s2s"
        say $remy $chan "back over s2s"
        waitRow $R $chan "back over s2s"
        list [dict get [lindex [rowsWith $remy $chan "over s2s"] 0] encryption] \
            [dict get [lindex [rowsWith $R $chan "back over s2s"] 0] encryption]
    } -cleanup {
        server_tacky_destroy
    } -result {omemo omemo}
}

namespace delete ::test::mux_omemo_int
cleanupTests
