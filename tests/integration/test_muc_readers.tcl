# A room's read markers end to end (since 1.2.20, message.tcl
# RoomDisplayed): romeo and juliet in one room, romeo's message asks for
# markers (<markable/>), juliet reads it (message mark_displayed), and her
# client sends the room one groupchat <displayed/> naming the room's
# stanza-id. Romeo's row turns `read` (message <Status>) and his message's
# readers list juliet (message readers). Needs a room that gives
# stanza-ids (MAM on: the ejabberd rig's default room options, Prosody's
# muc_mam).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_readers_int {

    variable HOST "example.local"
    variable TIMEOUT 15000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable ROOM ""
    variable CHAT ""
    variable Seq 0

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

    proc rowOfBody {acc body} {
        variable CHAT
        foreach m [dict get [[tacky client $acc] message messagestore get latest $CHAT] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable ROOM
        variable CHAT
        variable TIMEOUT
        set ROOM "mrd-[clock microseconds]@conference.example.local"
        set CHAT $ROOM?join
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local}
            {message <CatchupDone> -acc juliet@example.local}
        } 30000
        awaitEvent muc <Joined> -acc $ROMEO -jid $ROOM {
            [tacky client $ROMEO] muc join -jid $ROOM -nick romeo
        }
        set done [namespace current]::_unlock[incr [namespace current]::Seq]
        set $done 0
        [tacky client $ROMEO] muc create_instant -jid $ROOM \
            -command [list apply {{dv args} { set $dv 1 }} $done]
        wait_var $done $TIMEOUT
        awaitEvent muc <Joined> -acc $JULIET -jid $ROOM {
            [tacky client $JULIET] muc join -jid $ROOM -nick juliet
        }
    }

    proc cleanup {} { catch {tacky destroy} }

    set common {
        -constraints withServer
        -setup { ::test::muc_readers_int::setup }
        -cleanup { ::test::muc_readers_int::cleanup }
    }

    test muc-readers-int-reading-a-room-marks-the-sender-read \
        {juliet reads romeo's room message: his row turns read and its readers list juliet} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            awaitEvent message <New> -acc $JULIET -jid $CHAT {
                [tacky client $ROMEO] message send -chat $CHAT -body "read me"
            }
            # Her row has the room's stanza-id once the live copy is stored.
            set deadline [expr {[clock milliseconds] + 10000}]
            while {[set row [rowOfBody $JULIET "read me"]] eq ""
                    || [dict get $row server_id] eq ""} {
                if {[clock milliseconds] > $deadline} { error "juliet has no archived row" }
                after 100 { set ::test::muc_readers_int::tick 1 }
                vwait ::test::muc_readers_int::tick
            }
            awaitEvent message <Readers> -acc $ROMEO -jid $CHAT {
                [tacky client $JULIET] message mark_displayed -chat $CHAT \
                    -id [row_id $JULIET $CHAT [dict get $row timestamp]]
            }
            set mine [rowOfBody $ROMEO "read me"]
            set readers [[tacky client $ROMEO] message readers -chat $CHAT \
                -id [row_id $ROMEO $CHAT [dict get $mine timestamp]]]
            list [dict get [[tacky client $ROMEO] message messagestore rowAt $CHAT \
                    [dict get $mine timestamp]] remote_status] \
                [lmap r $readers { dict get $r nick }]
        } -result {read juliet}
}
