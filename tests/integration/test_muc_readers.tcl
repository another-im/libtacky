# A room's read markers end to end (since 1.2.20, message.tcl
# RoomDisplayed): romeo and juliet in one room, romeo's message asks for
# markers (<markable/>), juliet reads it (message mark_displayed), and her
# client sends the room one groupchat <displayed/> naming the room's
# stanza-id. Romeo's row turns `read` (message <Status>) and his message's
# readers list juliet (message readers). Needs a room that gives
# stanza-ids (MAM on: the ejabberd rig's default room options, Prosody's
# muc_mam). Since 1.2.22 the room is made private (members-only,
# non-anonymous): only such a room gets our markers by default; the
# rig's instant room is not, and gets none until juliet's
# room_markers_public is "1".
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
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

    proc setup {{private 1} {archive 1}} {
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
            {message <CatchupDone> -acc romeo@example.local -jid ""}
            {message <CatchupDone> -acc juliet@example.local -jid ""}
        } 30000
        awaitEvent muc <Joined> -acc $ROMEO -jid $ROOM {
            [tacky client $ROMEO] muc join -jid $ROOM -nick romeo
        }
        set done [namespace current]::_unlock[incr [namespace current]::Seq]
        set $done 0
        [tacky client $ROMEO] muc create_instant -jid $ROOM \
            -command [list apply {{dv args} { set $dv 1 }} $done]
        wait_var $done $TIMEOUT
        set c [tacky client $ROMEO]
        if {$private} {
            set form [wait_call $c muc get_config -jid $ROOM]
            set form [::tacky::forms::apply $form \
                {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone}]
            wait_call $c muc set_config -jid $ROOM -form $form
            wait_call $c muc affiliation -jid $ROOM -target $JULIET -affiliation member
        }
        if {!$archive} {
            # The room's archive off (ejabberd's `mam` field, Prosody's
            # muc#roomconfig_enablearchiving): it gives no stanza-id.
            set form [wait_call $c muc get_config -jid $ROOM]
            set vars [lmap f [dict get $form fields] { dict get $f var }]
            set off ""
            foreach v {mam muc#roomconfig_enablearchiving} {
                if {$v in $vars} { set off $v; break }
            }
            if {$off eq ""} { error "the room's form has no archive field" }
            wait_call $c muc set_config -jid $ROOM -form [::tacky::forms::apply $form [list $off 0]]
        }
        awaitEvent muc <Joined> -acc $JULIET -jid $ROOM {
            [tacky client $JULIET] muc join -jid $ROOM -nick juliet
        }
        # Plain text: a private room is OMEMO's by default, and the case is
        # about the markers, not the envelope they would ride in.
        foreach acc [list $ROMEO $JULIET] {
            [tacky client $acc] omemo set_enabled -jid $CHAT -value 0
        }
        # Both know what the room is before anyone reads.
        foreach acc [list $ROMEO $JULIET] {
            set deadline [expr {[clock milliseconds] + $TIMEOUT}]
            while {![dict get [[tacky client $acc] muc room_info -jid $ROOM] fetched]} {
                if {[clock milliseconds] > $deadline} { error "$acc: no disco#info of $ROOM" }
                after 100 { set ::test::muc_readers_int::tick 1 }
                vwait ::test::muc_readers_int::tick
            }
        }
    }

    # Romeo's message $body, as juliet's row with the room's stanza-id
    # ($sid 0: a room keeping no archive, which gives none).
    proc deliver {body {sid 1}} {
        variable ROMEO
        variable JULIET
        variable CHAT
        awaitEvent message <New> -acc $JULIET -jid $CHAT {
            [tacky client $ROMEO] message send -chat $CHAT -body $body
        }
        set deadline [expr {[clock milliseconds] + 10000}]
        while {[set row [rowOfBody $JULIET $body]] eq ""
                || ($sid && [dict get $row server_id] eq "")} {
            if {[clock milliseconds] > $deadline} { error "juliet has no archived row" }
            after 100 { set ::test::muc_readers_int::tick 1 }
            vwait ::test::muc_readers_int::tick
        }
        return $row
    }

    proc cleanup {} { catch {tacky destroy} }

    set common {
        -constraints withServer
        -setup { ::test::muc_readers_int::setup }
        -cleanup { ::test::muc_readers_int::cleanup }
    }

    test muc-readers-int-reading-a-room-marks-the-sender-read \
        {in a private room juliet reads romeo's message: his row turns read and its readers list juliet} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            set row [deliver "read me"]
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

    test muc-readers-int-public-room-gets-none-until-the-setting \
        {in a room that is not private juliet's read sends nothing; with room_markers_public 1 it reaches romeo} \
        -constraints withServer \
        -setup { ::test::muc_readers_int::setup 0 } \
        -cleanup {
            catch {tacky setting set -key room_markers_public -value 0}
            ::test::muc_readers_int::cleanup
        } -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            set row [deliver "public room"]
            set got [namespace current]::_pub[incr [namespace current]::Seq]
            set $got 0
            set tag [tacky listen message <Readers> -acc $ROMEO -jid $CHAT \
                [list apply {{v args} { set $v 1 }} $got]]
            [tacky client $JULIET] message mark_displayed -chat $CHAT \
                -id [row_id_of [tacky client $JULIET] $CHAT [dict get $row timestamp]]
            after 3000 { set ::test::muc_readers_int::tick 1 }
            vwait ::test::muc_readers_int::tick
            tacky unlisten $tag
            set before [set $got]
            tacky setting set -key room_markers_public -value 1
            awaitEvent message <Readers> -acc $ROMEO -jid $CHAT {
                [tacky client $JULIET] message mark_displayed -chat $CHAT \
                    -id [row_id_of [tacky client $JULIET] $CHAT [dict get $row timestamp]]
            }
            set mine [rowOfBody $ROMEO "public room"]
            list $before [lmap r [[tacky client $ROMEO] message readers -chat $CHAT \
                -id [row_id_of [tacky client $ROMEO] $CHAT [dict get $mine timestamp]]] { dict get $r nick }]
        } -result {0 juliet}

    # notMongoose: MongooseIM 6.10.0 archives every room (mod_mam_muc) and
    # its configuration form has no field to turn a room's archive off, so
    # no room there goes without stanza-ids. notOpenfire: its form has
    # none either, and a room with muc#roomconfig_enablelogging 0 still
    # stamps one on every message (rig, rc11 lane T3: the read and the
    # readers right, the row's server_id set).
    test muc-readers-int-a-room-without-archive-marks-by-the-message-id \
        {in a private room keeping no archive (no stanza-ids) juliet's read names romeo's message by its origin-id: his row turns read and its readers list juliet (since 1.3.0)} \
        -constraints {withServer notMongoose notOpenfire} \
        -setup { ::test::muc_readers_int::setup 1 0 } \
        -cleanup { ::test::muc_readers_int::cleanup } -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            set row [deliver "no archive" 0]
            set ev [awaitEvent message <Readers> -acc $ROMEO -jid $CHAT {
                [tacky client $JULIET] message mark_displayed -chat $CHAT \
                    -id [row_id $JULIET $CHAT [dict get $row timestamp]]
            }]
            set mine [rowOfBody $ROMEO "no archive"]
            set readers [[tacky client $ROMEO] message readers -chat $CHAT \
                -id [row_id $ROMEO $CHAT [dict get $mine timestamp]]]
            list [dict get $row server_id] \
                [dict get [[tacky client $ROMEO] message messagestore rowAt $CHAT \
                    [dict get $mine timestamp]] remote_status] \
                [lmap r $readers { dict get $r nick }]
        } -result {{} read juliet}

    # What messages/message/roomlost.tcl must not take for a refused line: the
    # room showed it while its archive was off.
    proc archiving {on} {
        variable ROMEO
        variable ROOM
        set c [tacky client $ROMEO]
        set form [wait_call $c muc get_config -jid $ROOM]
        foreach f [dict get $form fields] {
            if {[dict get $f var] in {mam muc#roomconfig_enablearchiving}} { set var [dict get $f var] }
        }
        wait_call $c muc set_config -jid $ROOM -form [::tacky::forms::apply $form [list $var $on]]
    }
    proc out {dir xml args} {
        variable Out
        if {$dir eq "out" && [regexp {<body[^>]*>(shown [a-z]+)<} $xml -> body]} { dict incr Out $body }
    }
    proc sent {body} {
        variable ROMEO
        variable CHAT
        variable tick
        [tacky client $ROMEO] message send -chat $CHAT -body $body
        after 2000 { set ::test::muc_readers_int::tick 1 }
        vwait ::test::muc_readers_int::tick
        rowOfBody $ROMEO $body
    }
    test muc-readers-int-a-line-shown-while-the-archive-was-off-does-not-go-again \
        {a line of romeo's the room reflected without a stanza-id, its archive off for a while, is not sent again on his next new stream, though the archive has his other lines and not that one (since 1.5-rc7)} \
        -constraints {withServer notMongoose notOpenfire} \
        -setup {
            ::test::muc_readers_int::setup
            set ::test::muc_readers_int::Out {}
            set was $::tacky_message_roomlost::WaitMs
            set ::tacky_message_roomlost::WaitMs 1500
        } \
        -cleanup {
            set ::tacky_message_roomlost::WaitMs $was
            ::test::muc_readers_int::cleanup
        } -body {
            variable ROMEO
            variable CHAT
            variable Out
            set c [tacky client $ROMEO]
            $c conn configure -onconsole [namespace current]::out
            $c conn console 1
            set ids [list [expr {[dict get [sent "shown first"] server_id] ne ""}]]
            archiving 0
            lappend ids [dict get [sent "shown off"] server_id]
            archiving 1
            lappend ids [expr {[dict get [sent "shown last"] server_id] ne ""}]
            tacky account disable -acc $ROMEO
            after 1000 { set ::test::muc_readers_int::tick 1 }
            vwait ::test::muc_readers_int::tick
            awaitEvent message <CatchupDone> -acc $ROMEO -jid $CHAT {
                tacky account enable -acc $ROMEO
                set c [tacky client $ROMEO]
                $c conn configure -onconsole [namespace current]::out
                $c conn console 1
                awaitEvent message <CatchupDone> -acc $ROMEO -jid "" {}
                catch { $c muc join -jid $::test::muc_readers_int::ROOM -nick romeo }
            }
            after 8000 { set ::test::muc_readers_int::tick 1 }
            vwait ::test::muc_readers_int::tick
            list $ids $Out [dict get [rowOfBody $ROMEO "shown off"] server_status]
        } -result {{1 {} 1} {{shown first} 1 {shown off} 1 {shown last} 1} {}}
}
