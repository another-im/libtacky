# Rooms we mean to be in and are not (since 1.5.0): what is written to one
# meanwhile is never lost without a word and never goes twice.
#
# The room is played by a small service of its own (::ro): it takes a
# groupchat as a real one does -- from an occupant, reflected; from a member
# outside where it is a MUX room, relayed and archived with nothing back to
# the sender; from anyone else, or with the service away, an error -- and
# keeps what it took in `took`, which is what the other members read. Each
# test asks that.

package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::ro {
    variable ROOM room@muc.example.com
    variable CHAT room@muc.example.com?join
    variable ME user@test.example.com
    variable S urn:ietf:params:xml:ns:xmpp-stanzas
}

set ro_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]
# The clock stands, moved by `tacky::clock advance`; no wait is spread.
set ro_setup "[dict get $ro_common -setup]; ro::reset"
set ro_cleanup "ro::done; [dict get $ro_common -cleanup]"
set ro_env [list -setup $ro_setup -cleanup $ro_cleanup]

# svc: up, away, or {refuse CONDITION TYPE TEXT} for the join alone.
# archive: whether the room keeps one. member: a MUX room that takes a
# member's line from outside. echo: whether the room's reflections reach us.
proc ro::reset {} {
    variable st
    array unset st
    array set st {svc up archive 1 member 0 echo 1 in 0 at 0 took {} joins 0 sid 0 old {} mux 0 sealed 0
        mute {} muteFrom {} subject 1 stamps {} history {} gone remote-server-not-found pings 0 never 0 refusals 0 pinged "" every 0 last 0 slot "" full 0 refusal {not-acceptable modify "You are not in this room: join it first."}}
    set ::ro::oldMono $::tacky_muc::MonoCmd
    set ::tacky_muc::MonoCmd {tacky::clock milliseconds}
    set ::ro::oldSpread $::tacky_bookmarks::JoinSpread
    set ::tacky_bookmarks::JoinSpread 0
    tacky::clock freeze
    set ::_client c
    set ::acc $::ro::ME
}
proc ro::done {} {
    set ::tacky_muc::MonoCmd $::ro::oldMono
    set ::tacky_bookmarks::JoinSpread $::ro::oldSpread
}

proc ro::err {tag to id cond {type cancel} {text ""}} {
    variable S
    c.conn feed [j $tag -type error -from $to -id $id {
        if {$tag eq "presence"} { j x -ns http://jabber.org/protocol/muc }
        j error -type $type {
            j $cond -ns $S
            if {$text ne ""} { j text -ns $S -body $text }
        }
    }]
}

proc ro::iq {s to id} {
    variable st; variable ROOM
    if {$st(svc) eq "away"} { return [err iq $to $id $st(gone)] }
    if {[xsearch $s query -ns http://jabber.org/protocol/disco#info] ne ""} {
        if {[xsearch $s query -get @node] ne ""} { return [err iq $to $id item-not-found] }
        c.conn feed [j iq -type result -from $to -id $id {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                j feature -var http://jabber.org/protocol/muc
                if {$to eq $ROOM} {
                    j feature -var urn:xmpp:sid:0
                    j feature -var muc_public
                    if {$st(archive)} { j feature -var urn:xmpp:mam:2 }
                    if {$st(mux)} {
                        j feature -var https://ns.another.im/mux/0
                        j x -ns jabber:x:data -type result {
                            j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/mux/0#channel }
                            j field -var room { j value -body $ROOM }
                            j field -var kind { j value -body text }
                            j field -var encryption { j value -body none }
                        }
                    }
                }
            }
        }]
        return
    }
    if {[xsearch $s query -ns urn:xmpp:mam:2] ne ""} {
        if {!$st(archive)} { return [err iq $to $id feature-not-implemented] }
        # SLOW: the archive's answer is kept back until asked for again.
        if {[info exists st(slow)] && $st(slow)} { lappend st(held) [list $s $to $id]; return }
        tacky_mam_answer $s [lmap m [archive] {
            lassign $m sid from oid body at
            j result -ns urn:xmpp:mam:2 -id $sid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [FormatTimestampISO $at]
                    j message -type groupchat -from $from -id $oid {
                        if {[info exists st(kids,$sid)]} { foreach n $st(kids,$sid) { j #as-is $n } } else { j body -body $body }
                    }
                }
            }
        }]
        return
    }
    if {[xsearch $s ping] ne ""} {
        incr st(pings)
        # PINGED: what a room says to it though it has us.
        if {$st(pinged) ne ""} { return [err iq $to $id $st(pinged)] }
        if {$st(in)} { c.conn feed [j iq -type result -from $to -id $id]; return }
        return [err iq $to $id not-acceptable]
    }
    err iq $to $id service-unavailable
}

# {stanza-id from own-id body stamp} of what the room holds, oldest first.
proc ro::archive {} { variable st; return $st(took) }

proc ro::take {from oid body} {
    variable st
    incr st(sid)
    lappend st(took) [list sid$st(sid) $from $oid $body [tacky::clock microseconds]]
    return sid$st(sid)
}

proc ro::reflect {sid from oid body {at ""}} {
    variable ROOM
    c.conn feed [j message -type groupchat -from $from -id $oid {
        j body -body $body
        j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $ROOM
        if {$at ne ""} { j delay -ns urn:xmpp:delay -stamp [FormatTimestampISO $at] -from $ROOM }
    }]
}

proc ro::presence {s to id} {
    variable st; variable ROOM; variable ME
    if {[xsearch $s -get @type] eq "unavailable"} { set st(in) 0; return }
    if {[xsearch $s x -ns http://jabber.org/protocol/muc] eq ""} return
    incr st(joins)
    if {$st(svc) eq "away"} { return [err presence $to $id $st(gone)] }
    if {[lindex $st(svc) 0] eq "refuse"} { return [err presence $to $id {*}[lrange $st(svc) 1 end]] }
    if {[lindex $st(svc) 0] eq "silent"} return
    set st(in) 1
    c.conn feed [j presence -from $to -id $id {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member -jid $ME/res
            j status -code 110
        }
    }]
    foreach m $st(history) { reflect {*}$m }
    if {$st(subject)} { c.conn feed [j message -type groupchat -from $ROOM { j subject -body "" }] }
}

proc ro::message {s to id} {
    variable st; variable ROOM
    if {[xsearch $s -get @type] ni {groupchat chat}} return
    if {$st(svc) eq "away"} { return [err message $to $id $st(gone)] }
    # No voice: {CONDITION TYPE TEXT}, from the room or, for a PM, muteFrom.
    if {$st(mute) eq "drop"} return
    if {$st(mute) ne ""} { return [err message [if {$st(muteFrom) ne ""} {set st(muteFrom)} else {set ROOM}] $id {*}$st(mute)] }
    if {$st(sealed) && [xsearch $s body] ne ""} {
        return [err message $ROOM $id not-acceptable modify "This channel is end-to-end encrypted"]
    }
    if {(!$st(in) && !$st(member)) || $st(never)} {
        incr st(refusals)
        # tacky::xmpp::mucservice's type and words (MUX and gateways are built
        # on it); ejabberd's refusal is of type modify too.
        return [err message $to $id {*}$st(refusal)]
    }
    if {[xsearch $s -get @type] eq "groupchat" && ![slowTakes $s $to $id]} return
    if {[xsearch $s -get @type] ne "groupchat"} { lappend st(took) [list pm $to $id [xsearch $s body -get body] 0]; return }
    set what [xsearch $s body -get body]
    foreach k {replace retract reactions} { if {[xsearch $s $k] ne ""} { append what " ($k)" } }
    set sid [take $ROOM/me $id $what]
    if {[string match "* (*)" $what]} { set st(kids,$sid) [dict get $s children] }
    if {$st(in) && $st(echo) && [xsearch $s body] ne "" && [xsearch $s retract] eq ""} {
        c.conn feed [dict replace [j message -type groupchat -from $ROOM/me -id $id {
            foreach n [dict get $s children] { if {[dict get $n tag] ne "origin-id"} { j #as-is $n } }
            j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $ROOM
        }]]
    }
}

# ejabberd's min_message_interval, st(every) ms (mod_muc_room normal_state):
# a message too soon after the last is kept until its time, one at a time,
# and each further one is refused meanwhile. st(full): every one is.
proc ro::slowTakes {s to id} {
    variable st; variable ROOM
    set now [tacky::clock milliseconds]
    if {$st(full) || $st(slot) ne ""} {
        incr st(refusals)
        err message $ROOM $id resource-constraint wait "Traffic rate limit is exceeded"
        return 0
    }
    if {!$st(every) || $now >= $st(last) + $st(every)} { set st(last) $now; return 1 }
    set st(slot) [list $s $to $id]
    tacky::clock after [expr {$st(last) + $st(every) - $now}] ro::slotDue
    return 0
}
proc ro::slotDue {} {
    variable st
    set slot $st(slot)
    set st(slot) ""
    set st(last) 0
    if {$st(in) && $slot ne ""} { message {*}$slot }
}

# Everything written since is answered, until nothing more is.
proc ro::run {} {
    variable st; variable ROOM; variable ME
    for {set n 0} {$n < 30} {incr n} {
        update
        set w [c.conn get_written]
        if {$st(at) >= [llength $w]} return
        set new [lrange $w $st(at) end]
        set st(at) [llength $w]
        foreach s $new {
            set to [xsearch $s -get @to]
            set id [xsearch $s -get @id]
            set tag [dict get $s tag]
            if {$tag eq "iq" && $to in [list "" $ME] && [xsearch $s query -ns urn:xmpp:mam:2] ne ""} {
                tacky_mam_answer $s {}
                continue
            }
            if {$to eq "" || [jid domain $to] ne "muc.example.com"} continue
            if {$tag in {iq presence message}} { $tag $s $to $id }
        }
    }
    error "ro::run: no end"
}

proc ro::up {{resumed 0}} {
    c.conn configure -bound-jid user@test.example.com/res
    c.conn fire_ready $resumed
    run
}
# A session that starts with no room of the last one: its bookmarks fetched.
proc ro::signIn {} {
    up
    c bookmarks AutojoinAll
    run
}
# A server restart: the stream gone, a fresh one up, the service $svc.
proc ro::restart {svc} {
    variable st
    c.conn fire_interrupted "connection reset by peer"
    set st(in) 0
    set st(svc) $svc
    up
}
# The stream dropped and up again, the service still away, the bookmarks
# fetched on the new one as on any.
proc ro::drop {} {
    restart away
    c bookmarks AutojoinAll
    run
}
proc ro::pass {ms} {
    # In steps, so each timer's join is answered before the next is due.
    while {$ms > 0} {
        tacky::clock advance [expr {min($ms, 1000)}]
        run
        incr ms -1000
    }
}
proc ro::enter {{autojoin 1}} {
    variable ROOM
    up
    c bookmarks item -jid $ROOM -autojoin $autojoin -nick me
    if {!$autojoin} { c muc join -jid $ROOM -nick me }
    run
}
proc ro::say {body} {
    variable CHAT
    c message send -chat $CHAT -body $body
    run
    tacky::clock advance 1
    run
}
proc ro::took {} { variable st; lmap m $st(took) { lindex $m 3 } }
proc ro::rows {{chat ""}} {
    variable CHAT
    if {$chat eq ""} { set chat $CHAT }
    lmap r [c message messagestore rows $chat] {
        if {[dict get $r own_id] eq "" || [dict get $r kind] ne "message"} continue
        list [dict get $r body] [dict get $r server_status] [dict get $r fail_reason]
    }
}
proc ro::rowId {body} {
    variable CHAT
    foreach r [c message messagestore rows $CHAT] { if {[dict get $r body] eq $body} { return [dict get $r id] } }
}
proc ro::ack {} {
    # The server acks all it was sent.
    {*}[c.conn cget -onacked] [c.conn get_written]
    update
}

proc ro::muxRoom {member} {
    variable ROOM; variable st
    set st(mux) 1
    set st(member) $member
    c mux KeepChannel $ROOM [dict create room $ROOM kind text requires https://ns.another.im/mux/clear/0] none
    if {$member} { c mux SetMember $ROOM member }
}

test room-out-the-service-away-for-100-seconds \
    {the service is away for 100 s after a server restart; three lines written meanwhile stay pending, and leave once, in order, when the room has us} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        ro::say one
        ro::pass 20000
        ro::say two
        ro::pass 60000
        ro::say three
        set before [ro::rows]
        set ::ro::st(svc) up
        ro::pass 60000
        list $before [ro::took] [ro::rows]
    } -result {{{one pending {}} {two pending {}} {three pending {}}} {one two three} {{one {} {}} {two {} {}} {three {} {}}}}

test room-out-refused-as-from-outside-waits-for-the-join \
    {a line the server took and the room refused not-acceptable while we are out (its join refused, the next waiting; no nick in the bookmark) is pending again, is not made sent by the server's later ack of the refused copy, and goes once at the join} \
    {*}$ro_env -body {
        ro::enter
        c.conn set_sm 1
        ro::restart away
        # A line written as by an earlier client: at once, from outside.
        set oid out1
        set ::ro::st(svc) {refuse service-unavailable wait}
        c message messagestore store [list [dict create timestamp [tacky::clock microseconds] chat_jid $::ro::CHAT \
            from_jid $::ro::ROOM/me body lost server_id "" own_id $oid raw_xml "" server_status pending]]
        c message MarkWired $oid
        ro::err message $::ro::ROOM $oid not-acceptable
        set refused [ro::rows]
        c message OnSmAck -stanzas [list [j message -id $oid -type groupchat -to $::ro::ROOM]]
        set acked [ro::rows]
        set ::ro::st(svc) up
        ro::pass 60000
        list $refused $acked [ro::took] [ro::rows]
    } -result {{{lost pending {}}} {{lost pending {}}} lost {{lost {} {}}}}

test room-out-acked-then-refused \
    {a line the server acked and the room then refused as from outside is pending again, told so, and goes once we are in} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        c message messagestore store [list [dict create timestamp [tacky::clock microseconds] chat_jid $::ro::CHAT \
            from_jid $::ro::ROOM/me body lost server_id "" own_id out2 raw_xml "" server_status ""]]
        set ::got {}
        tacky listen message <Status> {apply {{ev} { lappend ::got [dict get $ev -server_status] }}}
        ro::err message $::ro::ROOM out2 not-acceptable
        set told $::got
        set ::ro::st(svc) up
        ro::pass 60000
        list $told [ro::took] [ro::rows]
    } -result {pending lost {{lost {} {}}}}

test room-out-a-line-the-room-showed-is-not-sent-again \
    {a second copy (a resumed stream's) refused after the room showed the first changes nothing: the row stays sent, nothing goes again} \
    {*}$ro_env -body {
        ro::enter
        ro::say shown
        set oid [lindex [ro::archive] end 2]
        ro::restart away
        ro::err message $::ro::ROOM $oid not-acceptable
        set ::ro::st(svc) up
        ro::pass 60000
        list [ro::took] [ro::rows]
    } -result {shown {{shown {} {}}}}

test room-out-taken-but-the-echo-lost-fresh-stream \
    {a line the room took, its echo and the server's ack lost with the stream: the fresh session's held copy waits for the room's catch-up, whose archive has it, and never goes again} \
    {*}$ro_env -body {
        ro::enter
        c.conn set_sm 1
        c message RefreshSmHolds
        set ::ro::st(echo) 0
        ro::say taken
        set node [lindex [lmap s [c.conn get_written] { if {[dict get $s tag] ne "message"} continue; set s }] end]
        set ::ro::st(echo) 1
        c.conn set_rejoins [list $node]
        ro::restart up
        ro::pass 40000
        list [ro::took] [ro::rows]
    } -result {taken {{taken {} {}}}}

test room-out-taken-but-the-echo-lost-refused-replay \
    {the same line's second copy refused while we are out: the row waits, the archive settles it at the join, one copy in the room} \
    {*}$ro_env -body {
        ro::enter
        set ::ro::st(echo) 0
        ro::say taken
        set oid [lindex [ro::archive] end 2]
        set ::ro::st(echo) 1
        ro::restart away
        ro::err message $::ro::ROOM $oid not-acceptable
        set ::ro::st(svc) up
        ro::pass 60000
        list [ro::took] [ro::rows]
    } -result {taken {{taken {} {}}}}

test room-out-resumed-stream-second-copy-refused \
    {a stream resumed after the room took a line and lost us: the copy the session sends again is refused, and the first is found by the catch-up at the join; one copy in the room} \
    {*}$ro_env -body {
        ro::enter
        c.conn set_sm 1
        c message RefreshSmHolds
        set ::ro::st(echo) 0
        ro::say taken
        set oid [lindex [ro::archive] end 2]
        set ::ro::st(echo) 1
        c.conn fire_interrupted "connection reset by peer"
        set ::ro::st(in) 0
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 1
        ro::err message $::ro::ROOM $oid not-acceptable
        ro::run
        ro::pass 60000
        list [ro::took] [lindex [ro::rows] 0 0]
    } -result {taken taken}

test room-out-no-archive-the-history-shows-it \
    {a room without an archive that took a line whose echo was lost: the history of the rejoin has it, and nothing goes again} \
    {*}$ro_env -body {
        set ::ro::st(archive) 0
        ro::enter
        set ::ro::st(echo) 0
        ro::say taken
        lassign [lindex [ro::archive] end] sid from oid body at
        set ::ro::st(history) [list [list h0 $::ro::ROOM/a a0 before [expr {$at - 60000000}]] [list $sid $from $oid $body $at]]
        ro::restart up
        ro::pass 20000
        list [ro::took] [ro::rows]
    } -result {taken {{taken {} {}}}}

test room-out-no-archive-the-history-does-not-have-it \
    {a room without an archive whose history reaches back past a line of ours and does not have it never took it: it goes once} \
    {*}$ro_env -body {
        set ::ro::st(archive) 0
        ro::enter
        set ::ro::st(echo) 0
        ro::say dropped
        set at [lindex [ro::archive] end 4]
        set ::ro::st(took) {}
        set ::ro::st(echo) 1
        set ::ro::st(history) [list [list h0 $::ro::ROOM/a a0 before [expr {$at - 60000000}]]]
        ro::restart up
        ro::pass 20000
        list [ro::took] [ro::rows]
    } -result {dropped {{dropped {} {}}}}

test room-out-no-archive-nothing-says \
    {a room without an archive and without history, and a line that may have got in: failed `delivery` with words, never sent again by itself; one that never left goes} \
    {*}$ro_env -body {
        set ::ro::st(archive) 0
        set ::ro::st(subject) 0
        ro::enter
        set ::ro::st(echo) 0
        ro::say unsure
        set ::ro::st(echo) 1
        ro::restart away
        ro::say never-left
        set ::ro::st(svc) up
        ro::pass 60000
        list [ro::took] [ro::rows]
    } -result {{unsure never-left} {{unsure failed delivery} {never-left {} {}}}}

test room-out-a-room-that-refuses-for-good \
    {lines that wait for a room that then bans us fail not-in-room with its words at once; the user may write again and hears the same} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        ro::say one
        set ::ro::st(svc) {refuse forbidden auth "You have been banned"}
        set ::got {}
        tacky listen message <Status> {apply {{ev} { lappend ::got [dict get $ev -server_status] [dict getdef $ev -error ""] }}}
        ro::pass 20000
        list [ro::rows] $::got [ro::took]
    } -result {{{one failed not-in-room}} {failed {You have been banned}} {}}

test room-out-members-only-and-gone \
    {members only and a room that no longer exists end the wait too} \
    {*}$ro_env -body {
        set r {}
        ro::enter
        foreach refusal {{refuse registration-required auth "Members only"} {refuse gone cancel "Moved"}} {
            ro::restart away
            ro::say [lindex $refusal 1]
            set ::ro::st(svc) $refusal
            ro::pass 40000
        }
        ro::rows
    } -result {{registration-required failed not-in-room} {gone failed not-in-room}}

test room-out-the-wait-has-a-bound \
    {a service that stays away: a line fails after 30 minutes with the reason, one written later still waits its own 30, and a resend waits again and goes once the room is back} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        ro::say one
        ro::pass 600000
        ro::say two
        ro::pass 1190000
        set early [ro::rows]
        ro::pass 20000
        set due [ro::rows]
        set text [dict get [lindex [c message messagestore rows $::ro::CHAT] end-1] fail_text]
        c message resend -chat $::ro::CHAT -id [ro::rowId one]
        ro::run
        set ::ro::st(svc) up
        ro::pass 5000
        c message send -chat $::ro::CHAT -body three
        ro::pass 20000
        list $early $due $text [ro::took]
    } -result {{{one pending {}} {two pending {}}} {{one failed not-in-room} {two pending {}}} {Not in the room for 30 minutes: Room server unreachable} {one two three}}

test room-out-the-service-back-late \
    {the service back after 25 minutes, the next autojoin due long after: before the line fails at its bound the room is asked once, takes us, and the line goes} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        ro::say late
        ro::pass 1500000
        set ::ro::st(svc) up
        ro::pass 200000
        set waits [ro::rows]
        ro::pass 130000
        list $waits [ro::took] [ro::rows]
    } -result {{{late pending {}}} late {{late {} {}}}}

test room-out-asked-once-before-the-bound \
    {the service still away at the bound: one join more than the timers make, refused, and the lines fail with the reason; a service that does not answer that join has a connect's time for it; nothing asks again after} \
    {*}$ro_env -body {
        set r {}
        foreach svc {away silent} {
            ro::reset
            ro::enter
            ro::restart away
            ro::say $svc
            ro::say $svc-two
            ro::pass 1500000
            set ::ro::st(svc) $svc
            set joins $::ro::st(joins)
            ro::pass 310000
            lappend r [expr {$::ro::st(joins) - $joins}] [lrange [lmap m [ro::rows] { lindex $m 1 }] end-1 end]
            ro::pass 160000
            lappend r [lrange [lmap m [ro::rows] { lindex $m 2 }] end-1 end]
            set joins $::ro::st(joins)
            ro::pass 600000
            lappend r [expr {$::ro::st(joins) - $joins}] [ro::took]
            c muc leave -jid $::ro::ROOM
        }
        set r
    } -result {1 {failed failed} {not-in-room not-in-room} 0 {} 1 {pending pending} {not-in-room not-in-room} 0 {}}

test room-out-left-is-not-asked-at-the-bound \
    {a room the user left while a line waited: the line has failed, and no join goes out at its bound} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        ro::say one
        ro::pass 1500000
        c muc leave -jid $::ro::ROOM
        ro::run
        set joins $::ro::st(joins)
        set ::ro::st(svc) up
        ro::pass 900000
        list [ro::rows] [expr {$::ro::st(joins) - $joins}] [ro::took]
    } -result {{{one failed not-in-room}} 0 {}}

test room-out-the-bound-counts-over-short-streams \
    {the service away and the stream dropping every 10 minutes, or every 40 s: a line fails after 30 minutes all the same, or an hour, with the reason; one written later waits its own time} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        ro::say stuck
        set r {}
        for {set i 1} {$i <= 4} {incr i} {
            ro::pass 600000
            ro::restart away
            lappend r [lindex [ro::rows] 0 1]
            if {$i == 2} { ro::say later }
        }
        lappend r [ro::rows] [dict get [lindex [c message messagestore rows $::ro::CHAT] end-1] fail_text]
        ro::say short
        for {set i 0} {$i < 88} {incr i} { ro::pass 40000; ro::drop }
        lappend r [lindex [ro::rows] end 1]
        for {set i 0} {$i < 4} {incr i} { ro::pass 40000; ro::drop }
        lappend r [lindex [ro::rows] end 1] [ro::took]
    } -result {pending pending failed failed {{stuck failed not-in-room} {later pending {}}} {Not in the room for 30 minutes: Room server unreachable} pending failed {}}

test room-out-the-bound-counts-over-a-restart-of-the-client \
    {the time a line has waited is kept in the store: a new process fails it once the room has refused it, and sends it when the room takes us at that connect} \
    {*}$ro_env -body {
        set r {}
        foreach svc {away up} {
            ro::reset
            ro::enter
            ro::restart away
            ro::say $svc
            ro::pass 1200000
            c.conn fire_disconnect gone
            c message DropRoomWaits
            foreach v {RoomCopies RoomMarks RoomHas RoomSinces WiredNow PmWaiting Held} { set [c message info vars $v] {} }
            tacky::clock advance 1200000
            set ::ro::st(svc) $svc
            set ::ro::st(at) [llength [c.conn get_written]]
            ro::signIn
            lappend r [lindex [ro::rows] end 1]
            ro::pass 90000
            lappend r [lindex [ro::rows] end 1] [ro::took]
        }
        set r
    } -result {pending failed {} {} {} up}

test room-out-in-the-room-while-its-archive-is-read \
    {a line past its bound when the room takes us at the connect, the room's archive slow to answer: nothing fails while the room's catch-up runs, whatever time passes, and the line goes once at its end} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        ro::say late
        ro::pass 1200000
        c.conn fire_disconnect gone
        c message DropRoomWaits
        foreach v {RoomCopies RoomMarks RoomHas RoomSinces WiredNow PmWaiting Held} { set [c message info vars $v] {} }
        tacky::clock advance 1200000
        set ::ro::st(svc) up
        set ::ro::st(slow) 1
        set ::ro::st(held) {}
        set ::ro::st(at) [llength [c.conn get_written]]
        ro::signIn
        ro::pass 100000
        set r [list [lindex [ro::rows] end 1] [ro::took] [expr {[llength $::ro::st(held)] > 0}]]
        set ::ro::st(slow) 0
        foreach q $::ro::st(held) { ro::iq {*}$q }
        ro::run
        ro::pass 2000
        lappend r [lindex [ro::rows] end 1] [ro::took]
    } -result {pending {} 1 {} late}

test room-out-written-with-no-network \
    {a line written with no network, an hour in a tunnel, has not waited for the room yet: the service back late after the connect, it goes} \
    {*}$ro_env -body {
        ro::enter
        c.conn fire_interrupted "connection reset by peer"
        set ::ro::st(in) 0
        c message messagestore store [list [dict create timestamp [tacky::clock microseconds] chat_jid $::ro::CHAT \
            from_jid $::ro::ROOM/me body tunnel server_id "" own_id tun1 raw_xml "" server_status pending]]
        tacky::clock advance 3600000
        ro::restart away
        ro::pass 900000
        set r [lindex [ro::rows] 0 1]
        set ::ro::st(svc) up
        ro::pass 700000
        list $r [ro::took] [ro::rows]
    } -result {pending tunnel {{tunnel {} {}}}}

test room-out-deleted-while-it-waits \
    {a line the user deletes while it waits never goes, one edited goes as it reads now without a correction, one retracted does not go} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        foreach b {deleted edited retracted kept} { ro::say $b }
        c message delete -chat $::ro::CHAT -ids [list [ro::rowId deleted]]
        c message edit -chat $::ro::CHAT -id [ro::rowId edited] -body changed
        c message retract -chat $::ro::CHAT -id [ro::rowId retracted]
        ro::run
        set ::ro::st(svc) up
        ro::pass 60000
        ro::took
    } -result {changed kept}

test room-out-over-a-restart-of-the-client \
    {lines waiting when the client ends are sent, in order and once, by the next one, once it is in the room} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        ro::say one
        ro::say two
        c.conn fire_disconnect gone
        # The process's memory gone, the store kept.
        c message DropRoomWaits
        foreach v {RoomCopies RoomMarks RoomHas WiredNow PmWaiting Held} { set [c message info vars $v] {} }
        ro::signIn
        ro::say three
        set ::ro::st(svc) up
        ro::pass 60000
        list [ro::took] [ro::rows]
    } -result {{one two three} {{one {} {}} {two {} {}} {three {} {}}}}

test room-out-a-refusal-joins-at-once \
    {a refusal as from outside starts the join at once, though the next is minutes away; a second refusal right after a failed join has the next one 5 s later, not at once} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        ro::pass 200000
        set before $::ro::st(joins)
        foreach oid {x1 x2} {
            c message messagestore store [list [dict create timestamp [tacky::clock microseconds] chat_jid $::ro::CHAT \
                from_jid $::ro::ROOM/me body $oid server_id "" own_id $oid raw_xml "" server_status ""]]
            ro::err message $::ro::ROOM $oid not-acceptable
            ro::run
        }
        set asked [expr {$::ro::st(joins) - $before}]
        set ::ro::st(svc) up
        ro::pass 5000
        list $asked [ro::took] [ro::rows]
    } -result {1 {x1 x2} {{x1 {} {}} {x2 {} {}}}}

test room-out-writing-joins-at-once \
    {a service back long before the next join is due: writing into the room joins it at once, one join for a burst of lines, and the lines go; written right after a failed join, five seconds later} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        ro::pass 240000
        set ::ro::st(svc) up
        set n $::ro::st(joins)
        foreach b {one two three} { c message send -chat $::ro::CHAT -body $b }
        ro::run
        set r [list [expr {$::ro::st(joins) - $n}] [ro::took]]
        ro::restart away
        ro::pass 230000
        set ::ro::st(svc) up
        set n $::ro::st(joins)
        c message send -chat $::ro::CHAT -body four
        ro::run
        lappend r [expr {$::ro::st(joins) - $n}] [ro::took]
        ro::pass 5000
        lappend r [expr {$::ro::st(joins) - $n}] [ro::took]
    } -result {1 {one two three} 0 {one two three} 1 {one two three four}}

test room-out-the-joins-come-soon-at-first \
    {a service not found is asked again after 5, 15 and 30 s, then as before, each wait up to half as long again} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        set at {}
        set n $::ro::st(joins)
        for {set s 1} {$s <= 240} {incr s} {
            ro::pass 1000
            if {$::ro::st(joins) != $n} { lappend at $s; set n $::ro::st(joins) }
        }
        set ::tacky_bookmarks::JoinSpread 0.5
        set w {}
        for {set i 0} {$i < 200} {incr i} { lappend w [::tacky_bookmarks::Spread 10000] }
        set w [lsort -integer $w]
        list $at [expr {[lindex $w 0] >= 10000}] [expr {[lindex $w end] < 15000}] [expr {[llength [lsort -unique $w]] > 100}]
    } -result {{5 20 50 110 230} 1 1 1}

test room-out-the-service-restarts-under-a-living-stream \
    {the service forgets us while our stream lives: the line it refuses in a room we took ourselves to be in goes once after the rejoin} \
    {*}$ro_env -body {
        ro::enter
        set ::ro::st(in) 0
        ro::say hello
        ro::pass 20000
        list [ro::took] [ro::rows]
    } -result {hello {{hello {} {}}}}

foreach {ro_kind ro_mux} {gateway 0 mux 1} {
    test room-out-the-$ro_kind-service-crashes-under-a-living-stream \
        {a room service built on mucservice (a gateway's, a MUX one) crashes and is back while our stream lives, and refuses a line to a room we take ourselves to be in, not-acceptable of type modify: the line is held, never told failed, the room asked at once, and it goes once after the rejoin; a second time, and three lines in a burst with one ask, the same} \
        {*}$ro_env -body {
            set ::ro::told {}
            tacky listen message <Status> {apply {{ev} { lappend ::ro::told [dict get $ev -server_status] }}}
            if {$ro_mux} { ro::muxRoom 0 }
            ro::enter
            foreach line {first second} {
                set ::ro::st(in) 0
                ro::say $line
                # The second rejoin in a minute waits for its turn.
                ro::pass 61000
            }
            set ::ro::st(in) 0
            set pings $::ro::st(pings)
            foreach b {b1 b2 b3} { c message send -chat $::ro::CHAT -body $b }
            ro::run
            ro::pass 61000
            list [ro::took] [expr {$::ro::st(pings) - $pings}] [expr {"failed" in $::ro::told}] \
                [lsort -unique [lmap x [ro::rows] { lindex $x 1 }]]
        } -result {{first second b1 b2 b3} 1 0 {{}}}
}

foreach ro_cond {remote-server-not-found remote-server-timeout} {
    test room-out-under-a-living-stream-$ro_cond \
        {the server answers for a room's service that is gone (ejabberd remote-server-not-found, Prosody remote-server-timeout): we are out of the room with it, the line waits, and goes once when it is back} \
        {*}$ro_env -body {
            ro::enter
            set ::ro::st(in) 0
            set ::ro::st(svc) away
            set ::ro::st(gone) $ro_cond
            ro::say gap
            ro::pass 2000
            set r [lindex [ro::rows] end 1]
            set ::ro::st(svc) up
            ro::pass 10000
            list $r [ro::took] [ro::rows]
        } -result {pending gap {{gap {} {}}}}
}

test room-out-a-line-the-room-refuses-stays-failed \
    {in a room that has us, a line refused for itself fails with the room's words and is not sent again: at once where the refusal is plain (muted, moderated, an encrypted channel's), after the room's word that it has us where it may be our place's (a file too large)} \
    {*}$ro_env -body {
        ro::enter
        set held {}
        foreach {body cond type text} {muted forbidden auth "You may not write here"
                large not-acceptable modify "The file is too large for the gateway."
                clear not-acceptable modify "This channel is end-to-end encrypted"
                moderated policy-violation modify "Moderated"} {
            c message send -chat $::ro::CHAT -body $body
            set ::ro::st(at) [llength [c.conn get_written]]
            ro::err message $::ro::ROOM [xsearch [lindex [c.conn get_written] end] -get @id] $cond $type $text
            lappend held [lindex [ro::rows] end 1]
            ro::run
        }
        ro::pass 60000
        list $held [ro::rows] [ro::took] [c muc InRoomNow $::ro::ROOM] \
            [lmap x [c message messagestore rows $::ro::CHAT] { dict get $x fail_text }]
    } -result {{failed pending failed failed} {{muted failed forbidden} {large failed not-acceptable} {clear failed not-acceptable} {moderated failed policy-violation}} {} 1 {{You may not write here} {The file is too large for the gateway.} {This channel is end-to-end encrypted} Moderated}}

test room-out-a-line-refused-again-after-the-join \
    {a line refused as from outside, and refused again once we are in, fails then: one join, no loop} \
    {*}$ro_env -body {
        ro::enter
        set ::ro::st(in) 0
        set joins $::ro::st(joins)
        set ::ro::st(never) 1
        ro::say stubborn
        # The ping's truth: out the first time, in the second.
        ro::pass 200000
        list [ro::rows] [ro::took] [expr {$::ro::st(joins) - $joins}] $::ro::st(refusals)
    } -result {{{stubborn failed not-acceptable}} {} 1 2}

# A room that takes our join and refuses the line, however it answers the ping
# or names the refusal: no answer of it makes us join or send at its speed.
foreach {ro_name ro_pinged ro_refusal ro_failed} {
    ping-not-acceptable not-acceptable {not-acceptable modify "Not this"} not-acceptable
    ping-not-allowed not-allowed {not-acceptable modify "Not this"} not-acceptable
    ping-timeout remote-server-timeout {not-acceptable modify "Not this"} not-acceptable
    service-gone "" {remote-server-not-found cancel "Not this"} remote-server-not-found
} {
    test room-out-a-room-that-takes-the-join-and-not-the-line-$ro_name \
        {the room takes each join and refuses each line, and says so to our ping or that its service is gone: a line is held three times, a join each, a minute apart, and then fails with the room's words; ten lines at once buy no more joins than one; what is written over the next minutes has a join a minute at the most} \
        {*}$ro_env -body {
            ro::enter
            set ::ro::st(pinged) $ro_pinged
            set ::ro::st(refusal) $ro_refusal
            set ::ro::st(never) 1
            set joins $::ro::st(joins)
            ro::say one
            ro::pass 50000
            set r [list [expr {$::ro::st(joins) - $joins}] $::ro::st(refusals)]
            ro::pass 100000
            lappend r {*}[list [expr {$::ro::st(joins) - $joins}] $::ro::st(refusals) [ro::rows] \
                [dict get [lindex [c message messagestore rows $::ro::CHAT] end] fail_text]]
            ro::pass 600000
            set joins $::ro::st(joins)
            set ::ro::st(refusals) 0
            for {set i 0} {$i < 10} {incr i} { c message send -chat $::ro::CHAT -body l$i }
            ro::run
            ro::pass 150000
            lappend r [expr {$::ro::st(joins) - $joins}] $::ro::st(refusals) \
                [lsort -unique [lmap x [ro::rows] { lrange $x 1 2 }]]
            ro::pass 600000
            # A line every 10 s for ten minutes.
            set joins $::ro::st(joins)
            for {set i 0} {$i < 60} {incr i} { c message send -chat $::ro::CHAT -body m$i; ro::run; ro::pass 10000 }
            lappend r [expr {$::ro::st(joins) - $joins <= 11}]
            ro::pass 240000
            lappend r [lsort -unique [lmap x [ro::rows] { lrange $x 1 2 }]] [ro::took]
        } -result [list 1 2 3 4 [list [list one failed $ro_failed]] "Not this" 3 40 [list [list failed $ro_failed]] 1 \
            [list [list failed $ro_failed]] {}]
}

test room-out-crashes-again-before-the-same-line \
    {the service crashes again each time before it takes the line, twice: the line goes once at the third rejoin} \
    {*}$ro_env -body {
        ro::enter
        set ::ro::st(in) 0
        rename ro::message ro::message.real
        set ::ro::crash 3
        proc ro::message {s to id} {
            if {[incr ::ro::crash -1] > 0} { set ::ro::st(in) 0 }
            ro::message.real $s $to $id
        }
        try {
            ro::say line
            ro::pass 200000
        } finally {
            rename ro::message ""
            rename ro::message.real ro::message
        }
        list [ro::took] [ro::rows]
    } -result {line {{line {} {}}}}

# -- the wish to be there ended ----------------------------------------------

# In the room, put out by its service's end (332), which then refuses the join
# until the retry: the line written meanwhile has a rejoin set for later.
proc ro::outWithTimers {} {
    enter
    pass 5000
    set ::ro::st(svc) {refuse service-unavailable wait}
    gone 332
    c message send -chat $::ro::CHAT -body x
    run
}
# The room puts us out, or answers our leave, with CODES.
proc ro::gone {args} {
    variable st; variable ROOM; variable ME
    set st(in) 0
    c.conn feed [j presence -type unavailable -from $ROOM/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role none -affiliation none -jid $ME/res
            foreach code [list 110 {*}$args] { j status -code $code }
        }
    }]
    run
}
# {in now, joins in the next ten minutes, a line that waited}
proc ro::staysOut {} {
    variable st
    set joins $st(joins)
    set in [c muc InRoomNow $::ro::ROOM]
    pass 600000
    list $in [expr {$st(joins) - $joins}] [lindex [rows] end]
}

foreach {ro_end ro_script} {
    kicked {ro::gone 307}
    banned {ro::gone 301}
    left {c muc leave -jid $::ro::ROOM; ro::run; ro::gone}
    left-by-the-bookmark {c bookmarks leave -jid $::ro::ROOM; ro::run; ro::gone}
    bookmark-removed {c bookmarks remove -jid $::ro::ROOM; ro::run; ro::gone}
    destroyed {
        set ::ro::st(in) 0
        c.conn feed [j presence -type unavailable -from $::ro::ROOM/me {
            j x -ns http://jabber.org/protocol/muc#user { j item -role none -affiliation none; j destroy; j status -code 110 }
        }]
    }
} {
    test room-out-no-way-back-by-itself-$ro_end \
        {a line written while the room was out had set a rejoin; the retry took us in before it, and then we are kicked, banned, leave, lose the bookmark, or the room is destroyed: nothing joins it again} \
        {*}$ro_env -body {
            ro::outWithTimers
            set ::ro::st(svc) up
            ro::pass 10000
            set r [c muc InRoomNow $::ro::ROOM]
            eval $ro_script
            lappend r {*}[ro::staysOut]
        } -result {1 0 0 {x {} {}}}
}

foreach {ro_end ro_script} {
    left {c muc leave -jid $::ro::ROOM}
    left-by-the-bookmark {c bookmarks leave -jid $::ro::ROOM}
    bookmark-removed {c bookmarks remove -jid $::ro::ROOM}
    autojoin-off {c bookmarks item -jid $::ro::ROOM -autojoin 0}
    another-device-removes-it {
        c bookmarks OnNotification [j message -from $::ro::ME {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 { j retract -id $::ro::ROOM }
            }
        }]
    }
} {
    test room-out-given-up-while-out-$ro_end \
        {out of the room, its joins waiting their turn and a line with them: the user leaves it, here or on another device: no join comes, and the line fails with a word} \
        {*}$ro_env -body {
            ro::outWithTimers
            # The write of the bookmark answered, so another device's is newer.
            foreach v {Busy Next} { set [c bookmarks info vars $v] {} }
            eval $ro_script
            set ::ro::st(svc) up
            ro::run
            ro::staysOut
        } -result {0 0 {x failed not-in-room}}
}

test room-out-the-account-off-with-a-rejoin-waiting \
    {account disconnect with a rejoin waiting: nothing is dialled for it, and at the next connect the bookmark joins the room as ever} \
    {*}$ro_env -body {
        ro::outWithTimers
        c shutdown "account disconnected"
        update
        set at [llength [c.conn get_written]]
        ro::pass 600000
        set quiet [expr {[llength [c.conn get_written]] == $at}]
        c configure -enabled 1
        set ::ro::st(svc) up
        ro::signIn
        ro::pass 5000
        list $quiet [c muc InRoomNow $::ro::ROOM] [ro::took]
    } -result {1 1 x}

test room-out-a-join-of-the-users-ends-the-exile \
    {left by the user, a room is joined by them again: a line refused as from outside waits and goes as ever} \
    {*}$ro_env -body {
        ro::enter
        c muc leave -jid $::ro::ROOM
        ro::run
        ro::gone
        c muc join -jid $::ro::ROOM -nick me
        ro::run
        ro::pass 61000
        set ::ro::st(in) 0
        ro::say back
        ro::pass 61000
        list [ro::took] [ro::rows]
    } -result {back {{back {} {}}}}

foreach ro_how {resumed fresh} {
    test room-out-the-stream-cut-while-the-room-is-asked-$ro_how \
        {the stream ends while a refused line waits for the room's answer to our ping, and comes back: the line is no line refused twice, and goes once} \
        {*}$ro_env -body {
            ro::enter
            set ::ro::st(in) 0
            c message send -chat $::ro::CHAT -body line
            ro::err message $::ro::ROOM [xsearch [lindex [c.conn get_written] end] -get @id] not-acceptable modify \
                "You are not in this room: join it first."
            c.conn fire_interrupted "cut"
            # The ping went with the stream, unanswered.
            set ::ro::st(at) [llength [c.conn get_written]]
            ro::up [expr {$ro_how eq "resumed"}]
            c bookmarks AutojoinAll
            ro::run
            ro::pass 90000
            list [ro::took] [ro::rows]
        } -result {line {{line {} {}}}}
}

test room-out-the-users-resend-is-held-again \
    {a line refused twice failed; the room as it should be again but without us, the user's resend is held once more and goes} \
    {*}$ro_env -body {
        ro::enter
        set ::ro::st(in) 0
        set ::ro::st(never) 1
        ro::say again
        ro::pass 120000
        set r [ro::rows]
        set ::ro::st(never) 0
        set ::ro::st(in) 0
        c message resend -chat $::ro::CHAT -id [ro::rowId again]
        ro::run
        ro::pass 61000
        list $r [ro::took] [ro::rows]
    } -result {{{again failed not-acceptable}} again {{again {} {}}}}

test room-out-a-line-refused-for-what-it-is \
    {an encrypted channel's refusal of a body in the clear (0.3.3: not-acceptable, type modify) fails the row with its words, in the room and out of it, and is never repeated} \
    {*}$ro_env -body {
        ro::enter
        set ::ro::st(sealed) 1
        ro::say inside
        ro::restart away
        c message messagestore store [list [dict create timestamp [tacky::clock microseconds] chat_jid $::ro::CHAT \
            from_jid $::ro::ROOM/me body outside server_id "" own_id s2 raw_xml "" server_status ""]]
        ro::err message $::ro::ROOM s2 not-acceptable modify "This channel is end-to-end encrypted"
        set ::ro::st(svc) up
        ro::pass 60000
        list [ro::rows] [ro::took]
    } -result {{{inside failed not-acceptable} {outside failed not-acceptable}} {}}

# -- rooms that take a line from outside -----------------------------------


test room-out-mux-member-posts-from-outside \
    {a MUX room we are a member of takes the line without us in it: it goes at once, nothing comes back, the server's ack settles it, the archive's copy adds no second row, and it never goes again} \
    {*}$ro_env -body {
        ro::enter
        ro::muxRoom 1
        ro::restart {refuse resource-constraint wait}
        ro::say outside
        set now [ro::took]
        ro::ack
        set acked [ro::rows]
        set ::ro::st(svc) up
        ro::pass 90000
        list $now $acked [ro::took] [ro::rows]
    } -result {outside {{outside {} {}}} outside {{outside {} {}}}}

test room-out-mux-member-silence-without-an-ack \
    {the same line on a stream without XEP-0198, nothing said of it: it is not sent again on silence, the room's archive settles it after the join} \
    {*}$ro_env -body {
        ro::enter
        ro::muxRoom 1
        ro::restart {refuse resource-constraint wait}
        ro::say outside
        c.conn fire_interrupted "connection reset by peer"
        set ::ro::st(svc) up
        ro::signIn
        ro::pass 60000
        list [ro::took] [ro::rows]
    } -result {outside {{outside {} {}}}}

test room-out-mux-non-member-is-refused \
    {a MUX room refuses a stranger's line ("You are not in this room: join it first."): held for the join, and sent once in it} \
    {*}$ro_env -body {
        ro::enter
        ro::muxRoom 0
        ro::restart {refuse resource-constraint wait}
        set oid nm1
        c message messagestore store [list [dict create timestamp [tacky::clock microseconds] chat_jid $::ro::CHAT \
            from_jid $::ro::ROOM/me body stranger server_id "" own_id $oid raw_xml "" server_status ""]]
        ro::err message $::ro::ROOM $oid not-acceptable cancel "You are not in this room: join it first."
        ro::say typed
        set out [ro::took]
        set ::ro::st(svc) up
        ro::pass 60000
        list $out [ro::took] [ro::rows]
    } -result {{} {stranger typed} {{stranger {} {}} {typed {} {}}}}

test room-out-a-member-out-when-the-line-came-reads-it \
    {the other side: a line the room took while we were out of it is in our chat after the join, once} \
    {*}$ro_env -body {
        ro::enter
        ro::say mine
        ro::restart {refuse resource-constraint wait}
        ro::take $::ro::ROOM/other o1 "while you were out"
        set ::ro::st(svc) up
        ro::pass 60000
        lmap r [c message messagestore rows $::ro::CHAT] {
            if {[dict get $r kind] ne "message" || [dict get $r body] eq ""} continue
            dict get $r body
        }
    } -result {mine {while you were out}}

# -- what is no line --------------------------------------------------------

test room-out-reaction-edit-retraction-wait \
    {a reaction, a correction and a retraction of lines the room has, made while we are out, go once when we are in, after the line written before them} \
    {*}$ro_env -body {
        ro::enter
        foreach b {a b c} { ro::say $b }
        ro::restart away
        ro::say late
        c message react -chat $::ro::CHAT -id [ro::rowId a] -emoji "\U1F44D"
        c message edit -chat $::ro::CHAT -id [ro::rowId b] -body b2
        c message retract -chat $::ro::CHAT -id [ro::rowId c]
        ro::run
        set out [ro::took]
        set ::ro::st(svc) up
        ro::pass 60000
        set in [lrange [ro::took] 3 end]
        list $out [lsort $in] [expr {[lsearch $in late] < [lsearch $in "b2 (replace)"]}] \
            [c message messagestore ownReactions $::ro::CHAT sid1 me]
    } -result [list {a b c} {{ (reactions)} {This message was retracted. (retract)} {b2 (replace)} late} 1 "\U1F44D"]

test room-out-reaction-of-a-session-that-never-joined \
    {a reaction made before this process was ever in the room is shown at once and sent once, when we are in} \
    {*}$ro_env -body {
        ro::enter
        ro::say a
        c.conn fire_disconnect gone
        array unset [c.muc.stay info vars PastStay] *
        set ::ro::st(svc) away
        ro::signIn
        c message react -chat $::ro::CHAT -id [ro::rowId a] -emoji "\U1F44D"
        ro::run
        set shown [c message messagestore ownReactions $::ro::CHAT sid1 me]
        set ::ro::st(svc) up
        ro::pass 60000
        list $shown [ro::took] [c message messagestore ownReactions $::ro::CHAT sid1 me]
    } -result [list "\U1F44D" {a { (reactions)}} "\U1F44D"]

test room-out-reaction-and-edit-undone \
    {a room that bans us meanwhile: the reaction, the correction and the retraction that waited are undone, each told as <EditRefused>} \
    {*}$ro_env -body {
        ro::enter
        foreach b {a b c} { ro::say $b }
        ro::restart away
        set ::got {}
        tacky listen message <EditRefused> {apply {{ev} { lappend ::got [list [dict get $ev -change] [dict get $ev -error]] }}}
        c message react -chat $::ro::CHAT -id [ro::rowId a] -emoji "\U1F44D"
        c message edit -chat $::ro::CHAT -id [ro::rowId b] -body b2
        c message retract -chat $::ro::CHAT -id [ro::rowId c]
        ro::run
        set during [lmap r [ro::rows] { lindex $r 0 }]
        set ::ro::st(svc) {refuse forbidden auth "Banned"}
        ro::pass 20000
        set mine [c message messagestore ownReactions $::ro::CHAT sid1 [c message OwnReactionSenderId $::ro::CHAT]]
        list $during [lmap r [ro::rows] { lindex $r 0 }] $::got $mine [ro::took]
    } -result {{a b2 {}} {a b c} {{edit Banned} {retract Banned} {reaction Banned}} {} {a b c}}

# A retraction that went and was refused (finding 99): the others have the
# message still, so the row reads again as before and the host is told.
proc ro::retractRefused {chat body {from ""}} {
    variable st; variable ROOM
    set ::got {}
    tacky listen message <EditRefused> {apply {{ev} {
        lappend ::got [dict get $ev -change] [dict get $ev -condition] [dict get $ev -error] [expr {[dict get $ev -id] ne ""}]
    }}}
    set st(mute) {forbidden auth "Visitors may not write"}
    set st(muteFrom) $from
    set ::rid [lindex [lmap r [c message messagestore rows $chat] {
        if {[dict get $r body] ne $body} continue; dict get $r id }] 0]
    c message retract -chat $chat -id $::rid
}
foreach {name what mux inside} {
    room "in a room" 0 1
    channel "in a MUX channel" 1 1
    member-outside "in a MUX channel written to from outside" 1 0
} {
    test room-out-retraction-refused-$name \
        "a retraction $what, our voice gone: the row says again what it said, told once as <EditRefused> with the room's words; the same error again changes nothing; one made with our voice back goes" \
        {*}$ro_env -body [string map [list @MUX@ $mux @IN@ $inside] {
            if {@MUX@} { ro::muxRoom 1 }
            ro::enter
            ro::say said
            if {!@IN@} {
                set ::ro::st(in) 0
                c muc leave -jid $::ro::ROOM
                ro::run
            }
            ro::retractRefused $::ro::CHAT said
            set out [list [ro::rows]]
            ro::run
            lappend out [ro::rows] $::got
            set id [xsearch [lindex [lmap s [c.conn get_written] { if {[xsearch $s retract] eq ""} continue; set s }] end] -get @id]
            ro::err message $::ro::ROOM $id forbidden auth again
            lappend out [ro::rows] [llength $::got]
            set ::ro::st(mute) ""
            if {@IN@} {
                c message retract -chat $::ro::CHAT -id $::rid
                ro::run
                lappend out [ro::rows] [llength $::got]
            }
            set out
        }] -result [list {{{} {} {}}} {{said {} {}}} {retract forbidden {Visitors may not write} 1} {{said {} {}}} 4 \
            {*}[if {$inside} {list {{{} {} {}}} 4}]]
}

test room-out-retraction-shown-then-refused \
    {an error naming a retraction the room has shown already (a second copy of it, a resumed stream's) changes nothing} \
    {*}$ro_env -body {
        ro::enter
        ro::say said
        ro::retractRefused $::ro::CHAT said
        set s [lindex [c.conn get_written] end]
        set id [xsearch $s -get @id]
        # Not answered by the room of the rig: shown, then refused.
        set ::ro::st(at) [llength [c.conn get_written]]
        c.conn feed [dict replace [j message -type groupchat -from $::ro::ROOM/me -id $id {
            foreach n [dict get $s children] { j #as-is $n }
            j stanza-id -ns urn:xmpp:sid:0 -id sid9 -by $::ro::ROOM
        }]]
        ro::err message $::ro::ROOM $id forbidden auth late
        list [ro::rows] $::got
    } -result {{{{} {} {}}} {}}

test room-out-retraction-refused-while-not-in \
    {the refusal comes when the stream has dropped, was resumed or replaced, and we are not in the room: undone and told} \
    {*}$ro_env -body {
        ro::enter
        ro::say said
        ro::retractRefused $::ro::CHAT said
        set id [xsearch [lindex [c.conn get_written] end] -get @id]
        set ::ro::st(at) [llength [c.conn get_written]]
        ro::ack
        ro::restart away
        ro::err message $::ro::ROOM $id forbidden auth late
        list [ro::rows] $::got
    } -result {{{said {} {}}} {retract forbidden late 1}}

test room-out-retraction-refused-taken-back-by-a-moderator \
    {a moderator took the message back meanwhile: it stays so, and nothing is told} \
    {*}$ro_env -body {
        ro::enter
        ro::say said
        ro::retractRefused $::ro::CHAT said
        c message Retract $::ro::CHAT [dict get [lindex [c message messagestore rows $::ro::CHAT] end] timestamp] "" $::ro::ROOM/mod spam
        ro::run
        list [ro::rows] $::got
    } -result {{{{} {} {}}} {}}

foreach {name from} {the-room {} the-occupant room@muc.example.com/other} {
    foreach change {retract edit} {
        test room-out-pm-$change-refused-by-$name \
            "a private message's $change refused, the error from [string map {- { }} $name]: undone and told" \
            {*}$ro_env -body [string map [list @FROM@ [list $from] @CHANGE@ $change] {
                ro::enter
                set chat $::ro::ROOM/other
                c message send -chat $chat -body said
                ro::run
                ro::ack
                if {"@CHANGE@" eq "retract"} {
                    ro::retractRefused $chat said @FROM@
                } else {
                    set ::got {}
                    tacky listen message <EditRefused> {apply {{ev} {
                        lappend ::got [dict get $ev -change] [dict get $ev -condition] [dict get $ev -error] [expr {[dict get $ev -id] ne ""}]
                    }}}
                    set ::ro::st(mute) {forbidden auth "Visitors may not write"}
                    set ::ro::st(muteFrom) @FROM@
                    c message edit -chat $chat -id [dict get [lindex [c message messagestore rows $chat] end] id] -body other
                }
                ro::run
                list [ro::rows $chat] $::got
            }] -result [list {{said {} {}}} [list $change forbidden {Visitors may not write} 1]]
    }
}

# The changes the server has not got: the reactions ($reactions 1) or the rest.
proc ro::kept {reactions} {
    dict filter [set [c message changes info vars Kept]] script {id change} {
        expr {([dict get $change kind] eq "react") == $reactions}
    }
}
# The client started again: another process on the same store.
proc ro::newProcess {} {
    c.conn fire_disconnect gone
    variable st
    set st(in) 0
    c message DropRoomWaits
    foreach v {RoomCopies RoomMarks RoomHas WiredNow PmWaiting Held} {
        set [c message info vars $v] {}
    }
    foreach v {Kept Wired Keys Doubt Words Sent} {
        set [c message changes info vars $v] {}
    }
    set [c message roompace info vars Rooms] {}
    c message ReadHeldReactions
    c.conn clear
    set st(at) 0
}
proc ro::changes {} {
    c message react -chat $::ro::CHAT -id [rowId a] -emoji "\U1F44D"
    c message edit -chat $::ro::CHAT -id [rowId b] -body b2
    tacky::clock advance 1
    c message send -chat $::ro::CHAT -body between
    tacky::clock advance 1
    c message retract -chat $::ro::CHAT -id [rowId c]
}

test room-out-changes-made-off-line-over-a-restart-of-the-client \
    {a reaction, a correction and a retraction made with no connection, the app then ended: they leave once the next process is in the room and has read its archive, once, in the order made, the line between them in its place} \
    {*}$ro_env -body {
        ro::enter
        foreach b {a b c} { ro::say $b }
        c.conn fire_interrupted "connection reset by peer"
        ro::changes
        ro::newProcess
        ro::signIn
        ro::pass 60000
        set first [lrange [ro::took] 3 end]
        # Not acknowledged: the room's archive has them, and nothing goes again.
        ro::newProcess
        ro::signIn
        ro::pass 60000
        list $first [llength [ro::took]] [ro::kept 0] [ro::kept 1] \
            [lmap r [ro::rows] { lindex $r 0 }]
    } -result {{{ (reactions)} {b2 (replace)} between {This message was retracted. (retract)}} 7 {} {} {a b2 {} between}}

test room-out-changes-made-off-line-in-one-process \
    {the same with the process living on: the old session's copies are not written to a room that has not let us in, each change goes once} \
    {*}$ro_env -body {
        ro::enter
        foreach b {a b c} { ro::say $b }
        c.conn fire_interrupted "connection reset by peer"
        set ::ro::st(in) 0
        # What the session holds is in its queue, not on a stream.
        ro::changes
        set held [lmap s [lrange [c.conn get_written] $::ro::st(at) end] {
            if {[dict get $s tag] ne "message"} continue; set s }]
        set ::ro::st(at) [llength [c.conn get_written]]
        ro::up
        foreach s $held { c.muc ReplayPm $::ro::ROOM $s }
        c bookmarks AutojoinAll
        ro::run
        ro::pass 60000
        lrange [ro::took] 3 end
    } -result {{ (reactions)} {b2 (replace)} between {This message was retracted. (retract)}}

test room-out-changes-of-an-earlier-version-are-read \
    {what 1.5.0-rc1 kept of a room's corrections and retractions, stanzas under message_room_ops, goes once and leaves the store} \
    {*}$ro_env -body {
        ro::enter
        foreach b {a b} { ro::say $b }
        lassign [lmap r [c message messagestore rows $::ro::CHAT] { dict get $r own_id }] a b
        set ops {}
        foreach {id kid} [list old-1 [j replace -ns urn:xmpp:message-correct:0 -id $a] \
                old-2 [j retract -ns urn:xmpp:message-retract:1 -id $b]] {
            lappend ops [dict create id $id at [tacky::clock milliseconds] stanza \
                [j message -to $::ro::ROOM -type groupchat -id $id { j body -body a2; j #as-is $kid }]]
        }
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] message_room_ops [list $::ro::ROOM] $ops]]
        ro::newProcess
        ro::signIn
        ro::pass 60000
        list [lrange [ro::took] 2 end] [llength [[c store] module_prefix [c account_id] message_room_ops ""]]
    } -result {{{a2 (replace)} {This message was retracted. (retract)}} 0}

test room-out-private-message-waits \
    {a private message to an occupant of a room out for now waits for the join too, and goes once} \
    {*}$ro_env -body {
        ro::enter
        ro::restart away
        c message send -chat $::ro::ROOM/bob -body psst
        ro::pass 20000
        set out [ro::rows $::ro::ROOM/bob]
        set ::ro::st(svc) up
        ro::pass 60000
        list $out [ro::took]
    } -result {{{psst pending {}}} psst}

test room-out-left-by-the-user \
    {a room the user leaves fails what waited for it} \
    {*}$ro_env -body {
        ro::enter
        ro::restart silent
        ro::say one
        c muc leave -jid $::ro::ROOM
        ro::run
        ro::pass 120000
        list [ro::rows] [ro::took]
    } -result {{{one failed not-in-room}} {}}

# -- a room that takes one message at a time (an error of type wait) ----------

# LINES written in one go, nothing answered between them.
proc ro::burst {lines} {
    foreach b $lines {
        c message send -chat $::ro::CHAT -body $b
        tacky::clock advance 1
    }
    run
}
proc ro::slow {every} {
    c.conn set_sm 1
    enter
    set ::ro::st(every) $every
}

test room-rate-a-burst-goes-in-order-and-once \
    {ten lines at once into a room that takes one in 5 s: none fails, all go once and in order, and only those already on the way are refused} \
    {*}$ro_env -body {
        ro::slow 5000
        ro::burst {0 1 2 3 4 5 6 7 8 9}
        ro::ack
        set first $::ro::st(refusals)
        set states [lsort -unique [lmap r [ro::rows] { lrange $r 1 2 }]]
        ro::pass 60000
        list $first $states [ro::took] [expr {$::ro::st(refusals) - $first <= 2}] \
            [lsort -unique [lmap r [ro::rows] { lrange $r 1 2 }]]
    } -result {8 {{pending {}} {{} {}}} {0 1 2 3 4 5 6 7 8 9} 1 {{{} {}}}}

test room-rate-the-pace-is-kept-for-a-while \
    {lines written while others wait go behind them; a second burst within the minute costs no refusal; a line by itself goes at once} \
    {*}$ro_env -body {
        ro::slow 2000
        ro::burst {a b c d}
        ro::burst {e}
        ro::pass 20000
        set n $::ro::st(refusals)
        ro::burst {f g h i}
        ro::pass 20000
        set more [expr {$::ro::st(refusals) - $n}]
        set ::ro::st(every) 0
        ro::burst {alone}
        list [ro::took] $more
    } -result {{a b c d e f g h i alone} 0}

test room-rate-a-room-that-never-takes-it \
    {a room that says wait for ever: asked more and more rarely, the line fails after ten minutes with its reason and words, and the user's Retry sends it once} \
    {*}$ro_env -body {
        ro::slow 0
        set ::ro::st(full) 1
        ro::burst {a}
        ro::pass 500000
        set mid [ro::rows]
        ro::pass 200000
        set end [ro::rows]
        set asked $::ro::st(refusals)
        ro::pass 200000
        set same [expr {$asked == $::ro::st(refusals)}]
        set ::ro::st(full) 0
        c message retry -chat $::ro::CHAT -id [ro::rowId a]
        ro::pass 1000
        list $mid $end [expr {$asked < 20}] $same [ro::took] [ro::rows]
    } -result {{{a pending {}}} {{a failed resource-constraint}} 1 1 a {{a {} {}}}}

test room-rate-prosodys-condition \
    {policy-violation of type wait (Prosody's mod_muc_limits) is the same answer} \
    {*}$ro_env -body {
        ro::slow 0
        set ::ro::st(mute) {policy-violation wait "The room is currently overactive, please try again later"}
        ro::burst {a b}
        set out [ro::rows]
        set ::ro::st(mute) ""
        ro::pass 5000
        list $out [ro::took] [ro::rows]
    } -result {{{a pending {}} {b pending {}}} {a b} {{a {} {}} {b {} {}}}}

test room-rate-the-ack-of-a-refused-copy \
    {the server's ack of the copy the room refused does not make the line sent} \
    {*}$ro_env -body {
        ro::slow 0
        set ::ro::st(full) 1
        c message send -chat $::ro::CHAT -body a
        ro::run
        ro::ack
        set acked [ro::rows]
        set ::ro::st(full) 0
        ro::pass 3000
        list $acked [ro::took] [ro::rows]
    } -result {{{a pending {}}} a {{a {} {}}}}

foreach {ro_name ro_archive} {archive 1 no-archive 0} {
    test room-rate-over-a-restart-of-the-client-$ro_name \
        {the client ends while lines wait: the next one sends them once and in order} \
        {*}$ro_env -body {
            set ::ro::st(archive) $ro_archive
            ro::slow 5000
            ro::burst {a b c d e}
            ro::pass 5000
            set before [ro::took]
            set ::ro::st(slot) ""
            ro::newProcess
            ro::signIn
            ro::pass 60000
            list [lrange $before 0 1] [ro::took] [lsort -unique [lmap r [ro::rows] { lrange $r 1 2 }]]
        } -result {{a b} {a b c d e} {{{} {}}}}
}

test room-rate-the-timeline-of-the-writer \
    {the server's ack of a line comes before the room shows it, or after: the lines stand in the order the room has them} \
    {*}$ro_env -body {
        ro::slow 2000
        ro::burst {a b c}
        # b is with the room, acked; a was shown before its ack.
        ro::ack
        ro::pass 20000
        ro::ack
        list [ro::took] [lmap r [lsort -integer -index 1 [lmap r [c message messagestore rows $::ro::CHAT] {
            if {[dict get $r body] eq ""} continue
            list [dict get $r body] [dict get $r timestamp]
        }]] { lindex $r 0 }]
    } -result {{a b c} {a b c}}

test room-rate-over-a-fresh-stream \
    {the connection is lost while lines wait and one is with the room: each goes once} \
    {*}$ro_env -body {
        ro::slow 5000
        ro::burst {a b c d e}
        ro::pass 6000
        ro::restart up
        c bookmarks AutojoinAll
        ro::pass 60000
        list [lsort [ro::took]] [lsort -unique [lmap r [ro::rows] { lrange $r 1 2 }]]
    } -result {{a b c d e} {{{} {}}}}

test room-rate-a-resumed-streams-second-copy \
    {a line written twice, over a resume, one copy of it refused: the other may be in, so it goes no third time on this stream, and once after the next one's look at the archive} \
    {*}$ro_env -body {
        ro::slow 0
        set ::ro::st(mute) drop
        c message send -chat $::ro::CHAT -body a
        ro::run
        set oid [xsearch [lindex [c.conn get_written] end] -get @id]
        set ::ro::st(mute) ""
        c.conn fire_interrupted "connection reset by peer"
        ro::up 1
        ro::err message $::ro::ROOM $oid resource-constraint wait
        ro::pass 60000
        set still [list [ro::took] [ro::rows]]
        ro::restart up
        c bookmarks AutojoinAll
        # What the session holds goes to muc on a fresh stream.
        c.muc ReplayPm $::ro::ROOM [j message -to $::ro::ROOM -type groupchat -id $oid { j body -body a }]
        ro::pass 60000
        list $still [ro::took] [ro::rows]
    } -result {{{} {{a pending {}}}} a {{a {} {}}}}

foreach {ro_name ro_first} {ack-first 1 refusal-first 0} {
    test room-rate-a-resumed-streams-second-copy-the-first-refused-unheard-$ro_name \
        {a line refused as the link broke, written again over the resume, that copy refused too, the server's ack before that or after: the archive, which has another line of ours and not this one, is asked, and it goes once more on the same stream; one the archive has goes no more} \
        {*}$ro_env -body [string map [list @FIRST@ $ro_first] {
            ro::slow 0
            ro::say known
            ro::ack
            set ::ro::st(echo) 0
            ro::say taken
            set oids [list [lindex [ro::archive] end 2]]
            set ::ro::st(echo) 1
            set ::ro::st(mute) drop
            c message send -chat $::ro::CHAT -body lost
            ro::run
            lappend oids [xsearch [lindex [lmap s [c.conn get_written] { if {[dict get $s tag] ne "message"} continue; set s }] end] -get @id]
            set ::ro::st(mute) ""
            c.conn fire_interrupted "connection reset by peer"
            ro::up 1
            if {@FIRST@} { ro::ack }
            foreach oid $oids { ro::err message $::ro::ROOM $oid resource-constraint wait }
            if {!@FIRST@} { ro::ack }
            ro::run
            set soon [ro::took]
            ro::pass 60000
            ro::ack
            list $soon [ro::took] [lindex [ro::rows] end]
        }] -result {{known taken} {known taken lost} {lost {} {}}}
}

test room-rate-corrections-reactions-retractions \
    {a correction, a reaction and a retraction refused so go again: each once, none undone, the line written after them behind them} \
    {*}$ro_env -body {
        ro::slow 0
        foreach b {a b c} { ro::say $b }
        ro::ack
        set ::got {}
        tacky listen message <EditRefused> {apply {{ev} { lappend ::got $ev }}}
        set ::ro::st(every) 3000
        set ::ro::st(last) [tacky::clock milliseconds]
        c message send -chat $::ro::CHAT -body d
        c message edit -chat $::ro::CHAT -id [ro::rowId a] -body a2
        c message react -chat $::ro::CHAT -id [ro::rowId b] -emoji "\U1F44D"
        c message retract -chat $::ro::CHAT -id [ro::rowId c]
        ro::run
        ro::ack
        ro::burst {e}
        set n $::ro::st(refusals)
        ro::pass 60000
        ro::ack
        list [expr {$n > 0}] $::got [lrange [ro::took] 0 3] [lsort [lrange [ro::took] 4 end]] \
            [lmap r [ro::rows] { lindex $r 0 }] [ro::kept 0] [ro::kept 1]
    } -result {1 {} {a b c d} {{ (reactions)} {This message was retracted. (retract)} {a2 (replace)} e} {a2 b {} d e} {} {}}

test room-rate-a-correction-never-passes-its-line \
    {a correction of a line that waits goes with it, or after it} \
    {*}$ro_env -body {
        ro::slow 3000
        ro::burst {a b c}
        c message edit -chat $::ro::CHAT -id [ro::rowId c] -body c2
        ro::pass 30000
        list [ro::took] [ro::rows]
    } -result {{a b c2} {{a {} {}} {b {} {}} {c2 {} {}}}}

test room-rate-the-files-of-an-album \
    {the messages of an album's files refused so go again, each once} \
    {*}$ro_env -body {
        ro::slow 2000
        set ts [tacky::clock microseconds]
        c message messagestore store [list [dict create timestamp $ts chat_jid $::ro::CHAT \
            from_jid $::ro::ROOM/me body album server_id sidA own_id albumA origin_id albumA raw_xml "" \
            server_status "" encryption "" attachments [list \
                [dict create url https://up.example/1 name 1 mime image/png sfs_id f1] \
                [dict create url https://up.example/2 name 2 mime image/png sfs_id f2] \
                [dict create url https://up.example/3 name 3 mime image/png sfs_id f3] \
                [dict create url https://up.example/4 name 4 mime image/png sfs_id f4]]]]
        c message messagestore setAttach $::ro::CHAT $ts {state wait form album}
        c message SendAttachTail $::ro::CHAT $ts
        ro::run
        ro::ack
        set n $::ro::st(refusals)
        ro::pass 30000
        ro::ack
        list $n [lsort [lmap b [ro::took] { regexp -inline {https\S+} $b }]] \
            [dict get [dict get [c message messagestore rowAt $::ro::CHAT $ts] attach] src_pending]
    } -result {2 {https://up.example/1 https://up.example/2 https://up.example/3 https://up.example/4} {}}

test room-rate-nobody-else-says-so \
    {an occupant's word, another condition or another type is no such answer; nor is one for a line the room has shown, or a second one for the same copy} \
    {*}$ro_env -body {
        ro::slow 0
        ro::say shown
        set shown [xsearch [lindex [c.conn get_written] end] -get @id]
        ro::err message $::ro::ROOM $shown resource-constraint wait
        ro::pass 5000
        set ::ro::st(echo) 0
        ro::say a
        set a [xsearch [lindex [c.conn get_written] end] -get @id]
        ro::err message $::ro::ROOM/bob $a resource-constraint wait
        ro::pass 5000
        set one [list [ro::took] [ro::rows]]
        set ::ro::st(mute) {resource-constraint cancel no}
        ro::say b
        set ::ro::st(mute) {internal-server-error wait no}
        ro::say c
        # Prosody's mod_muc_limits: a line too long, not one too soon.
        set ::ro::st(mute) {policy-violation modify no}
        ro::say d
        ro::pass 5000
        list $one [ro::took] [lrange [ro::rows] 2 end]
    } -result {{{shown a} {{shown {} {}} {a pending {}}}} {shown a} {{b failed resource-constraint} {c failed internal-server-error} {d failed policy-violation}}}

cleanupTests
