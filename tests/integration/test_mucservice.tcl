# tacky::xmpp::mucservice (tacky/xmpp/services/mucservice) against a real server:
# the rig's component (server_component, as test_component.tcl takes it)
# serves a room from the memory backend, and the library's own MUC client
# -- two rig accounts through the server -- uses it as any MUC client would:
# reads its disco#info, joins with `muc join`, talks, catches up from the
# room's archive on a join with no replay, sees the owner's moderation of a
# line, and changes the subject. The conformance check is the client's: it
# reads what a XEP-0045 room sends and nothing of this service's own.
#
# One component serves the whole suite (connected on the first test,
# destroyed at the end), as in test_component.tcl; each test gets a room of
# its own in the backend.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component
package require tacky::xmpp::mucservice
package require tacky::xmpp::mucservice::mem

namespace eval ::test::mucservice_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A romeo@example.local
    variable B juliet@example.local
    variable C ""
    variable M ""
    variable ROOM ""
    variable Seq 0
    variable Ready 0

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    proc onEvent {h ev} {
        variable Ready
        if {[dict get $ev type] eq "ready"} { set [namespace current]::Ready 1 }
    }

    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set spec [lrange $args 0 end-1]
        set var [namespace current]::_ev[incr [namespace current]::Seq]
        set $var ""
        set tag [tacky listen {*}$spec [list apply {{var argsL} { set $var $argsL }} $var]]
        try {
            uplevel 1 $script
            wait_var $var $TIMEOUT
        } on error {msg} {
            error "no [lrange $spec 0 1] within $TIMEOUT ms ($spec): $msg"
        } finally {
            tacky unlisten $tag
        }
        return [set $var]
    }

    proc call {args} {
        variable TIMEOUT
        set v [namespace current]::_call[incr [namespace current]::Seq]
        set $v ""
        {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v $TIMEOUT
        lassign [set $v] how what
        if {$how eq "error"} { error $what }
        return $what
    }

    proc componentUp {} {
        variable C
        variable M
        variable TIMEOUT
        if {$C ne "" && [dict get [tacky::xmpp::component status $C] ready]} return
        if {$C eq ""} {
            set c [server_component]
            set C [tacky::xmpp::component new -domain [dict get $c domain] \
                -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
                -name "Tacky test rooms" -backoff {500} -command [namespace current]::onEvent]
            set M [tacky::xmpp::mucservice::mem new]
            tacky::xmpp::mucservice serve $C [tacky::xmpp::mucservice::mem backend $M] \
                -name "Tacky test rooms" -occupant-key mucservice-int
        }
        set [namespace current]::Ready 0
        tacky::xmpp::component connect $C
        wait_var [namespace current]::Ready $TIMEOUT
    }

    proc account {acc} {
        variable HOST
        set user [lindex [split $acc @] 0]
        tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        tacky account enable -acc $acc
    }

    proc setup {} {
        variable A
        variable B
        variable M
        variable ROOM
        variable TIMEOUT
        componentUp
        set ROOM svc[clock milliseconds]@$::test::server::COMPONENT_DOMAIN
        tacky::xmpp::mucservice::mem room $M $ROOM {name "Service room" description "Served by mucservice"}
        tacky::xmpp::mucservice::mem member $M $ROOM $A owner
        server_tacky
        account $A
        account $B
        wait_events [list \
            [list message <CatchupDone> -acc $A -jid ""] \
            [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
        foreach {acc peer} [list $A $B $B $A] {
            [tacky client $acc] omemo set_enabled -jid $peer -value 0
        }
    }

    proc cleanup {} {
        catch {server_tacky_destroy}
    }

    proc joinRoom {acc nick args} {
        variable ROOM
        set ev [awaitEvent muc <Joined> -acc $acc -jid $ROOM {
            [tacky client $acc] muc join -jid $ROOM -nick $nick {*}$args
        }]
        [tacky client $acc] omemo set_enabled -jid $ROOM?join -value 0
        return $ev
    }

    proc rows {acc chat} {
        dict get [[tacky client $acc] message messagestore get latest $chat 200] messages
    }

    proc rowById {acc chat id} {
        foreach m [rows $acc $chat] {
            if {[dict get $m id] eq $id} { return $m }
        }
        error "$acc has no row $id in $chat"
    }

    proc bodies {acc chat} {
        lmap m [rows $acc $chat] { ::test::helpers::msgText $m }
    }

    proc sendWait {from to chat body} {
        set heard [awaitEvent message <New> -acc $to -jid $chat {
            set sent [awaitEvent message <Confirmed> -acc $from -jid $chat {
                tacky message send -acc $from -chat $chat -body $body
            }]
        }]
        list [dict get $sent -id] [dict get $heard -message id]
    }

    set common {
        -constraints withServer
        -setup { ::test::mucservice_int::setup }
        -cleanup { ::test::mucservice_int::cleanup }
    }

    test mucservice-int-the-room-answers-disco-as-a-muc-room \
        {a rig user's disco#info of the served room, through the server, is a conference/text room named by its roomname, with the MUC, occupant-id, MAM and moderation features} \
        {*}$common \
        -body {
            variable A
            variable ROOM
            set info [call [tacky client $A] disco info -jid $ROOM]
            set ids [lmap i [dict get $info identities] {
                list [dict get $i category] [dict get $i type] [dict get $i name]
            }]
            set f [dict get $info features]
            list $ids [lmap x {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:mam:2
                    urn:xmpp:message-moderate:1 muc_semianonymous muc_open} { expr {$x in $f} }]
        } -result {{{conference text {Service room}}} {1 1 1 1 1 1}}

    test mucservice-int-two-clients-join-and-talk \
        {the owner and a second user join with muc join and see each other; a line one sends reaches the other and is confirmed by the room's reflection} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            joinRoom $A romeo
            joinRoom $B juliet
            lassign [sendWait $B $A $ROOM?join "hello from juliet"] bid aid
            set m [rowById $A $ROOM?join $aid]
            list [::test::helpers::msgText $m] [expr {"hello from juliet" in [bodies $B $ROOM?join]}] \
                [lsort [lmap o [tacky::xmpp::mucservice occupants $::test::mucservice_int::C $ROOM] { dict get $o nick }]]
        } -result {{hello from juliet} 1 {juliet romeo}}

    test mucservice-int-a-join-catches-up-from-the-rooms-archive \
        {a user joining with no join replay (maxstanzas 0) has the room's earlier lines from its MAM archive} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            joinRoom $A romeo
            awaitEvent message <Confirmed> -acc $A -jid $ROOM?join {
                tacky message send -acc $A -chat $ROOM?join -body "archived line"
            }
            awaitEvent message <CatchupDone> -acc $B -jid $ROOM?join {
                [tacky client $B] muc join -jid $ROOM -nick juliet -history {maxstanzas 0}
            }
            expr {"archived line" in [bodies $B $ROOM?join]}
        } -result 1

    test mucservice-int-the-owner-moderates-a-line \
        {the owner (a moderator) moderates the other's line with a reason: both clients get the room's XEP-0425 retraction naming the reason, and the backend's archive holds a tombstone} \
        {*}$common \
        -body {
            variable A
            variable B
            variable M
            variable ROOM
            variable TIMEOUT
            joinRoom $A romeo
            joinRoom $B juliet
            lassign [sendWait $B $A $ROOM?join "moderate me"] bid aid
            set seen [expect_events [list [list message <Retracted> -acc $B -jid $ROOM?join]]]
            set ev [awaitEvent message <Retracted> -acc $A -jid $ROOM?join {
                tacky message moderate -acc $A -chat $ROOM?join -id $aid -reason "off topic"
            }]
            wait_expected $seen $TIMEOUT
            list [expr {[dict get $ev -id] eq $aid}] [dict get $ev -reason] \
                [lmap a [tacky::xmpp::mucservice::mem archive $M $ROOM] { dict get $a kind }]
        } -result {1 {off topic} {tombstone moderation}}

    test mucservice-int-a-participant-cannot-moderate \
        {the second user, a participant, asks to moderate the owner's line: the room refuses and the line stands} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            joinRoom $A romeo
            joinRoom $B juliet
            lassign [sendWait $A $B $ROOM?join "not yours"] aid bid
            set refused [catch {call tacky message moderate -acc $B -chat $ROOM?join -id $bid -reason x}]
            settle 500
            list $refused [dict get [rowById $A $ROOM?join $aid] retracted]
        } -result {1 0}

    test mucservice-int-the-owner-sets-the-subject \
        {the owner's subject reaches the other occupant} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            joinRoom $A romeo
            joinRoom $B juliet
            variable TIMEOUT
            # The empty subject that ends juliet's join (XEP-0045 7.2.15) may
            # still be under way: the first <Subject> need not be ours.
            tacky muc subject -acc $A -jid $ROOM -body "Served subject"
            set deadline [expr {[clock milliseconds] + $TIMEOUT}]
            while {[set ev [[tacky client $B] muc get_subject -jid $ROOM]] ne "Served subject"
                    && [clock milliseconds] < $deadline} { settle 50 }
            set ev
        } -result "Served subject"

    # As after a restart of the server whose service comes back later than it:
    # both users on fresh sessions, the component away for 100 s.
    test mucservice-int-the-service-away-after-a-restart \
        {the service is away for 100 s after both users came back on new sessions; a line written in between stays pending, and once the service is back the other member has it exactly once, its row sent} \
        {*}$common \
        -body {
            variable A
            variable B
            variable C
            variable M
            variable ROOM
            variable TIMEOUT
            tacky::xmpp::mucservice::mem member $M $ROOM $B member
            foreach {acc nick} [list $A romeo $B juliet] {
                awaitEvent muc <Joined> -acc $acc -jid $ROOM {
                    tacky bookmarks item -acc $acc -jid $ROOM -autojoin 1 -nick $nick
                }
                [tacky client $acc] omemo set_enabled -jid $ROOM?join -value 0
            }
            sendWait $A $B $ROOM?join "before"
            tacky::xmpp::component close $C
            foreach acc [list $A $B] { tacky account disable -acc $acc }
            settle 1000
            set back [expect_events [list [list message <CatchupDone> -acc $A -jid ""] \
                [list message <CatchupDone> -acc $B -jid ""]]]
            foreach acc [list $A $B] { tacky account enable -acc $acc }
            wait_expected $back $TIMEOUT
            settle 40000
            tacky message send -acc $A -chat $ROOM?join -body "in the gap"
            settle 60000
            set row [lindex [rows $A $ROOM?join] end]
            set held [list [::test::helpers::msgText $row] [dict get $row server_status] \
                [expr {"in the gap" in [bodies $B $ROOM?join]}]]
            componentUp
            set deadline [expr {[clock milliseconds] + 120000}]
            while {"in the gap" ni [bodies $B $ROOM?join] && [clock milliseconds] < $deadline} { settle 250 }
            settle 5000
            set took [llength [lsearch -all [lmap a [tacky::xmpp::mucservice::mem archive $M $ROOM] {
                string match "*in the gap*" $a }] 1]]
            list $held $took [llength [lsearch -all -exact [bodies $B $ROOM?join] "in the gap"]] \
                [llength [lsearch -all -exact [bodies $A $ROOM?join] "in the gap"]] \
                [dict get [lindex [rows $A $ROOM?join] end] server_status]
        } -result {{{in the gap} pending 0} 1 1 1 {}}

    cleanupTests
    catch {tacky::xmpp::component destroy $C}
}
namespace delete ::test::mucservice_int
