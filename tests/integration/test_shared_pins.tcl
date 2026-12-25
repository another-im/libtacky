# Shared pins, "pin for everyone" (https://ns.another.im/pin/0, chats.tcl), against a
# real server: spina and spinb are mutual contacts, spinc a stranger to
# spina; all three are in a room spina owns, spinb and spinc participants.
# A 1:1 pin reaches the peer in the clear and under OMEMO and the peer
# unpins it; a stranger's marker is dropped and our own pin to the stranger
# refused; in the room the owner's pin reaches both participants, a
# participant's is refused here and dropped there when sent by hand, and an
# occupant who was out reads the owner's pin from the room's history.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::sharedpins_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable A spina@example.local
    variable B spinb@example.local
    variable C spinc@example.local
    variable ROOM ""
    variable Seq 0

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

    proc join {acc nick} {
        variable ROOM
        variable TIMEOUT
        set var [namespace current]::_j[incr [namespace current]::Seq]
        set $var ""
        set tag [tacky listen muc <Joined> -acc $acc -jid $ROOM [list apply {{v a} { set $v 1 }} $var]]
        try {
            [c $acc] muc join -jid $ROOM -nick $nick
            wait_var $var $TIMEOUT
        } finally {
            tacky unlisten $tag
        }
    }

    proc setup {} {
        variable HOST
        variable A
        variable B
        variable C
        variable ROOM
        server_tacky
        foreach acc [list $A $B $C] {
            set user [jid username $acc]
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
            tacky account enable -acc $acc
        }
        wait_events [lmap acc [list $A $B $C] { list message <CatchupDone> -acc $acc -jid "" }] 30000
        server_befriend $A $B
        foreach acc [list $A $B $C] {
            foreach peer [list $A $B $C] {
                if {$peer ne $acc} { [c $acc] omemo set_enabled -jid $peer -value 0 }
            }
        }
        set ROOM "spin-[clock microseconds]@conference.$HOST"
        join $A owner
        lassign [call [c $A] muc create_instant -jid $ROOM] ok err
        if {$ok ne "ok"} { error "the room was not unlocked: $err" }
        foreach acc [list $A $B $C] { [c $acc] omemo set_enabled -jid $ROOM -value 0 }
        join $B bee
        join $C sea
        waitUntil {[[c $B] roster subscription -jid $A] eq "both"
            && [[c $A] roster subscription -jid $B] eq "both"}
    }

    proc cleanup {} {
        server_tacky_destroy
    }

    # The row of $body in $chat at $acc, "" while none.
    proc row {acc chat body} {
        foreach m [dict get [[c $acc] message messagestore get latest $chat] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }
    proc pins {acc chat} {
        lmap p [tacky chats shared_pins -acc $acc -jid $chat] { list [dict get $p by] [dict get $p own] }
    }
    # Whether $acc knows an active OMEMO device of $peer.
    proc hasDevice {acc peer} {
        foreach d [[c $acc] omemo trust_list -jid $peer] {
            if {[dict getdef $d active 0]} { return 1 }
        }
        return 0
    }
    proc rows {acc chat} {
        llength [dict get [[c $acc] message messagestore get latest $chat] messages]
    }
    # A message of $from to $to, stored at both; its id at $from.
    proc said {from to chat toChat body} {
        variable TIMEOUT
        tacky message send -acc $from -chat $chat -body $body
        waitUntil {[row $to $toChat $body] ne ""} [expr {2 * $TIMEOUT}]
        waitUntil {[set r [row $from $chat $body]] ne ""
            && ([string match *?join $chat] ? [dict get $r server_id] ne "" : 1)}
        dict get [row $from $chat $body] id
    }

    set common {
        -constraints withServer
        -setup { ::test::sharedpins_int::setup }
        -cleanup { ::test::sharedpins_int::cleanup }
    }

    test sharedpins-int-1to1-pin-and-unpin-by-the-peer \
        {spina's pin of spinb's message reaches spinb (by spina), no marker becomes a row, and spinb's unpin clears it at both} \
        {*}$common -body {
            variable A
            variable B
            set id [said $B $A $A $B "pin me [clock microseconds]"]
            set atA [dict get [lindex [dict get [[c $A] message messagestore get latest $B] messages] end] id]
            # Each side against its own count: since 1.2.22 a contact
            # request and its answer are rows of the chat (roster Notice),
            # and the two sides need not hold the same ones.
            set n [rows $A $B]
            set nb [rows $B $A]
            set mine [tacky chats pin_shared -acc $A -jid $B -id $atA]
            waitUntil {[llength [pins $B $A]] == 1}
            set got [list [lmap p $mine { dict get $p own }] [pins $B $A]]
            set bid [dict get [lindex [dict get [[c $B] message messagestore get latest $A] messages] end] id]
            tacky chats unpin_shared -acc $B -jid $A -id $bid
            waitUntil {[llength [pins $A $B]] == 0}
            lappend got [pins $B $A] [expr {[rows $A $B] == $n}] [expr {[rows $B $A] == $nb}]
        } -result {1 {{spina@example.local 0}} {} 1 1}

    test sharedpins-int-1to1-under-omemo \
        {with OMEMO on both ways spina's pin reaches spinb, opened from the envelope} \
        {*}$common -body {
            variable A
            variable B
            variable TIMEOUT
            [c $A] omemo set_enabled -jid $B -value 1
            [c $B] omemo set_enabled -jid $A -value 1
            # Each knows a device of the other first: the fresh accounts'
            # device lists may not be published when the setup ends
            # (MongooseIM), and a send to a peer whose list is still empty
            # fails at once ("no devices on ... device lists").
            waitUntil {[hasDevice $B $A] && [hasDevice $A $B]} [expr {3 * $TIMEOUT}]
            set body "sealed pin me [clock microseconds]"
            tacky message send -acc $B -chat $A -body $body
            waitUntil {[row $A $B $body] ne ""} [expr {3 * $TIMEOUT}]
            set n [rows $B $A]
            set r [row $A $B $body]
            # The first OMEMO send may wait for keys: try again as the error says.
            set deadline [expr {[clock milliseconds] + 3 * $TIMEOUT}]
            while {[catch {tacky chats pin_shared -acc $A -jid $B -id [dict get $r id]} err]} {
                if {![string match "*not ready*" $err] || [clock milliseconds] > $deadline} { error $err }
                settle 500
            }
            waitUntil {[llength [pins $B $A]] == 1} [expr {2 * $TIMEOUT}]
            list [dict get $r encryption] [pins $B $A] [expr {[rows $B $A] == $n}]
        } -result {omemo {{spina@example.local 0}} 1}

    test sharedpins-int-1to1-stranger-refused-and-dropped \
        {spina's pin to spinc (no mutual subscription) is refused, and a marker spinc writes by hand is dropped at spina, no row} \
        {*}$common -body {
            variable A
            variable C
            set refused [catch {tacky chats pin_shared -acc $A -jid $C -id whatever} err]
            [c $C] write [j message -to $A -type chat -id hand-1 {
                j origin-id -ns urn:xmpp:sid:0 -id hand-1
                j pin -ns https://ns.another.im/pin/0 -id some-message -action pin
                j body -body "pinned a message"
                j store -ns urn:xmpp:hints
            }]
            # A message after it, so the marker had its turn when this lands
            # (a stranger's message may be held as a request: then a wait).
            set after "after [clock microseconds]"
            tacky message send -acc $C -chat $A -body $after
            catch {waitUntil {[row $A $C $after] ne ""} 8000}
            list $refused [string match "not allowed:*" $err] [pins $A $C] \
                [expr {[row $A $C "pinned a message"] eq ""}] [expr {[rows $A $C] <= 1}]
        } -result {1 1 {} 1 1}

    test sharedpins-int-room-owner-pins-participants-may-not \
        {in the room the owner's pin reaches both participants by nick; a participant's pin_shared is refused, and its marker written by hand is dropped at the others} \
        {*}$common -body {
            variable A
            variable B
            variable C
            variable ROOM
            set chat $ROOM?join
            set body "room pin me [clock microseconds]"
            tacky message send -acc $B -chat $chat -body $body
            waitUntil {[set r [row $A $chat $body]] ne "" && [dict get $r server_id] ne ""}
            waitUntil {[row $C $chat $body] ne ""}
            set r [row $A $chat $body]
            set n [rows $B $chat]
            tacky chats pin_shared -acc $A -jid $chat -id [dict get $r id]
            waitUntil {[llength [pins $B $chat]] == 1 && [llength [pins $C $chat]] == 1}
            set got [list [pins $A $chat] [pins $B $chat] [pins $C $chat]]
            set rc [row $C $chat $body]
            lappend got [catch {tacky chats unpin_shared -acc $C -jid $chat -id [dict get $rc id]} err] \
                [string match "not allowed:*" $err]
            [c $C] write [j message -to $ROOM -type groupchat -id hand-2 {
                j origin-id -ns urn:xmpp:sid:0 -id hand-2
                j pin -ns https://ns.another.im/pin/0 -id [dict get $r server_id] -action unpin
                j body -body "unpinned a message"
            }]
            set after "after [clock microseconds]"
            tacky message send -acc $C -chat $chat -body $after
            waitUntil {[row $A $chat $after] ne "" && [row $B $chat $after] ne ""}
            lappend got [llength [pins $A $chat]] [llength [pins $B $chat]] [expr {[rows $B $chat] == $n + 1}]
        } -result {{{owner 1}} {{owner 0}} {{owner 0}} 1 1 1 1 1}

    # From history a pin counts only by the occupant id the room vouches
    # for (XEP-0421): a room that stamps none (MongooseIM 6.10.0) has live
    # pins only, so there the rejoined occupant gets no pin from history and
    # then the owner's next pin live.
    # notOpenfire: Openfire 5.1.2 archives only messages with a <body/>
    # (its monitoring plugin's ArchiveInterceptor), a room's too, so the
    # bodiless pin marker is not in the room's history.
    test sharedpins-int-room-history-from-the-owner \
        {an occupant out of the room when the owner pinned reads the pin from the room's history on rejoining where the room vouches for occupant ids, and only the next live pin where it does not} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable A
            variable B
            variable C
            variable ROOM
            set chat $ROOM?join
            set body "history pin me [clock microseconds]"
            tacky message send -acc $B -chat $chat -body $body
            waitUntil {[set r [row $A $chat $body]] ne "" && [dict get $r server_id] ne ""}
            waitUntil {[row $C $chat $body] ne ""}
            [c $C] muc leave -jid $ROOM
            waitUntil {![[c $C] muc is_joined -jid $ROOM]}
            set id [dict get [row $A $chat $body] id]
            tacky chats pin_shared -acc $A -jid $chat -id $id
            waitUntil {[llength [pins $B $chat]] == 1}
            join $C sea
            if {[[c $C] muc TrustsOccupantId $ROOM]} {
                waitUntil {[llength [pins $C $chat]] == 1} 15000
                return [list pinned [pins $C $chat]]
            }
            # The join's replay and the room's archive are in by the time a
            # message sent after the rejoin lands.
            set after "after [clock microseconds]"
            tacky message send -acc $B -chat $chat -body $after
            waitUntil {[row $C $chat $after] ne ""}
            settle 2000
            set none [pins $C $chat]
            tacky chats unpin_shared -acc $A -jid $chat -id $id
            tacky chats pin_shared -acc $A -jid $chat -id $id
            waitUntil {[llength [pins $C $chat]] == 1} 15000
            if {$none ne ""} { return [list "history counted in a room without occupant ids" $none] }
            list pinned [pins $C $chat]
        } -result {pinned {{owner 0}}}

    # Since 1.3.0 the marker has no body (pin-0.md section 3): the peer's
    # store gets no row for it, and a device that was away reads it from
    # the archive. The account's own pins (https://ns.another.im/pins/0, PEP) are
    # private: nothing of them reaches the peer.
    # notOpenfire: Openfire 5.1.2 archives only messages with a
    # <body/> (its monitoring plugin's ArchiveInterceptor) and its
    # rig's offline store is off (with_openfire.sh), so the bodiless
    # pin marker never reaches a session that was away.
    test sharedpins-int-1to1-two-kinds-and-a-reconnect \
        {spina pins two of spinb's messages for both and two for herself: spinb, signed out meanwhile, reads the two shared from the archive on signing in again, none of spina's own, no row for any marker, and the markers have no body} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable A
            variable B
            variable TIMEOUT
            set ids {}
            foreach k {1 2 3 4} {
                said $B $A $A $B [set body "two kinds $k [clock microseconds]"]
                lappend ids [dict get [row $A $B $body] id]
            }
            lassign $ids s1 o2 s3 o4
            set n [rows $B $A]
            tacky account disable -acc $B
            settle 1500
            # spina's wire (the XML console), for the markers' shape.
            set ::test::sharedpins_int::out {}
            tacky account xml_console -acc $A -enabled 1
            set ctag [tacky listen account <XmlConsole> -acc $A {apply {{ev} {
                set x [dict get $ev -xml]
                if {[dict get $ev -dir] eq "out" && [string match {<message*} [string trimleft $x]]
                        && [string match {*https://ns.another.im/pin/0*} $x]} {
                    lappend ::test::sharedpins_int::out $x
                }
            }}}]
            try {
                tacky chats pin_shared -acc $A -jid $B -id $s1
                tacky chats pin_shared -acc $A -jid $B -id $s3
                waitUntil {[llength $::test::sharedpins_int::out] >= 2}
                settle 500
            } finally {
                tacky unlisten $ctag
                tacky account xml_console -acc $A -enabled 0
            }
            set shape [lmap x $::test::sharedpins_int::out {
                list [regexp {<body[ />]} $x] [string match *urn:xmpp:fallback:0* $x] \
                    [string match *urn:xmpp:hints* $x]
            }]
            set atA [llength [tacky chats shared_pins -acc $A -jid $B]]
            tacky account enable -acc $B
            wait_events [list [list message <CatchupDone> -acc $B -jid ""]] [expr {3 * $TIMEOUT}]
            waitUntil {[llength [pins $B $A]] == 2} [expr {2 * $TIMEOUT}]
            settle 1500
            list $shape $atA [pins $B $A] [expr {[rows $B $A] == $n}]
        } -result {{{0 0 1} {0 0 1}} 2 {{spina@example.local 0} {spina@example.local 0}} 1}
}

cleanupTests
