# A MUX room or channel the user made or joined never reaches the host as a
# contact request (lane SR, 2026-11-27: after creating a MUX channel the
# app showed a subscription request from the room's JID, again and again,
# and its Allow opened the lobby). The room is made and joined the way
# anotherim-js does it (test_mux_create), a channel is made in it, the
# account signs in again, and no roster <Subscribe> nor any subscription
# presence from the MUX service reaches the account.
#
# Needs a MUX component on the rig's component port: MUX_E2E=1 and
# XMPP_COMPONENT_DOMAIN served by mux (tests/servers/with_mux.sh).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mux_subreq_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ME romeo@example.local
    variable B juliet@example.local
    variable Seq 0
    variable Asked {}

    testConstraint muxRig [expr {[info exists ::env(MUX_E2E)] && $::env(MUX_E2E) eq "1"
        && [info exists ::env(XMPP_COMPONENT_DOMAIN)]}]

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc mux {acc args} {
        variable TIMEOUT
        set v [namespace current]::_m[incr [namespace current]::Seq]
        set $v ""
        [c $acc] mux {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v $TIMEOUT
        lassign [set $v] how r
        if {$how ne "ok"} { error "mux [lindex $args 0]: $r" }
        return $r
    }

    proc c {acc} { tacky client $acc }

    proc OnSubscribe {who args} {
        variable Asked
        lappend Asked [list $who {*}$args]
    }

    proc row {jid} {
        variable ME
        foreach e [tacky chatlist get -acc $ME] {
            if {[string tolower [regsub {\?join$} [dict get $e jid] {}]] eq [string tolower $jid]} { return $e }
        }
        return ""
    }

    proc rowField {jid key} {
        set e [row $jid]
        if {$e eq "" || ![dict exists $e $key]} { return "" }
        dict get $e $key
    }

    # Every subscription presence the account's console saw, either way.
    proc subWire {{acc ""}} {
        variable ME
        if {$acc eq ""} { set acc $ME }
        set out {}
        catch {
            foreach f [[c $acc] conn console 1] {
                set x [dict get $f xml]
                if {[regexp {<presence[^>]*type=['\"](subscribe|subscribed|unsubscribe|unsubscribed)['\"]} $x]} {
                    lappend out "[dict get $f dir] [string range $x 0 600]"
                }
            }
        }
        return $out
    }

    proc muxWire {} {
        variable ME
        set out {}
        catch {
            foreach f [[c $ME] conn console 1] {
                set x [dict get $f xml]
                if {[string match *<presence* $x] && [string match *mux.example.local* $x]} {
                    lappend out "[dict get $f dir] [string range $x 0 400]"
                }
            }
        }
        return [join $out \n]
    }

    proc bringUp {} {
        variable HOST
        variable ME
        variable B
        variable TIMEOUT
        server_tacky
        foreach acc [list $ME $B] {
            set u [jid username $acc]
            tacky account add -acc $acc -password ${u}pass -domain $HOST -username $u
            tacky listen roster <Subscribe> -acc $acc [list [namespace current]::OnSubscribe $acc]
            tacky account enable -acc $acc
        }
        foreach acc [list $ME $B] { catch {[c $acc] conn console_backlog 2000} }
        wait_events [lmap acc [list $ME $B] { list message <CatchupDone> -acc $acc -jid "" }] $TIMEOUT
    }

    test mux-subreq-1 {a MUX room made and joined as the app does, a channel made in it, signed in again: no contact request from the service} -constraints muxRig -setup {
        variable Asked {}
        bringUp
    } -body {
        variable ME
        variable TIMEOUT
        variable Asked
        set svc $::env(XMPP_COMPONENT_DOMAIN)
        set made [mux $ME create -service $svc -name "Loves you" -template team -join_model invite]
        set room [dict get $made room]
        tacky bookmarks item -acc $ME -jid $room -autojoin 1
        waitUntil {[rowField $room room_state] eq "joined"}
        foreach ch [dict get $made channels] {
            set j [dict get $ch jid]
            if {$j eq $room || [dict get $ch kind] ne "text"} continue
            tacky bookmarks item -acc $ME -jid $j -autojoin 1
        }
        # The room page's New channel (state/mux.ts createChannel), joined at once.
        set ch [dict get [lindex [dict get [mux $ME create_channel -room $room -slug news -name News -kind text] channels] 0] jid]
        tacky bookmarks item -acc $ME -jid $ch -autojoin 1
        waitUntil {[rowField $ch room_state] eq "joined"}
        # A member by an invite link, as the app joins one.
        variable B
        set inv [mux $ME invite -room $room]
        mux $B join -room $room -token [dict get $inv token] -nick jul
        tacky bookmarks item -acc $B -jid $room -autojoin 1
        tacky bookmarks item -acc $B -jid $ch -autojoin 1
        settle 3000
        # Signed in again: the server would repeat any pending request now.
        tacky account disable -acc $ME
        settle 500
        tacky account enable -acc $ME
        catch {[c $ME] conn console_backlog 2000}
        wait_events [list [list message <CatchupDone> -acc $ME -jid ""]] $TIMEOUT
        waitUntil {[rowField $ch room_state] eq "joined"}
        settle 3000
        set fromMux [lsearch -all -inline -glob $Asked *mux.example.local*]
        if {[llength $Asked] || [llength [subWire]] || [llength [subWire $B]]} {
            error "asked: $Asked\nwire: [join [subWire] \n]\nB wire: [join [subWire $B] \n]\nmux presences:\n[muxWire]"
        }
        # The console did see the room's presences: the checks above saw the wire.
        list [llength $fromMux] [llength [subWire]] [llength [subWire $B]] [expr {[muxWire] ne ""}]
    } -cleanup {
        server_tacky_destroy
    } -result {0 0 0 1}
}

namespace delete ::test::mux_subreq_int
cleanupTests
