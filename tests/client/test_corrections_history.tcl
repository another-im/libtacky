# XEP-0308 corrections read from history (issue #102): a message and its
# corrections that come from an archive -- the room's catch-up walk, a page
# paged back into, a thread's page, the account's archive in a 1:1 -- are
# one row with the last correction's words, marked edited, whatever order
# the pages bring them in, and whether the correction names the message by
# its id or by its origin-id. A correction is never a row of its own: one
# whose message is not stored yet waits for it.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set room room@muc.example.com
set roomChat room@muc.example.com?join

set ch_common [tacky_env -mock conn -account $acc]

# A room's message from $nick (occupant $occ): its stanza-id $sid, @id $id
# and, when given, -origin, -replace and -thread.
proc ch_room_msg {nick occ sid id body args} {
    array set o {-origin "" -replace "" -thread ""}
    array set o $args
    set attrs [list -type groupchat -from $::room/$nick]
    if {$id ne ""} { lappend attrs -id $id }
    j message {*}$attrs {
        j body -body $body
        if {$o(-replace) ne ""} { j replace -ns urn:xmpp:message-correct:0 -id $o(-replace) }
        if {$o(-thread) ne ""} { j thread -body $o(-thread) }
        if {$o(-origin) ne ""} { j origin-id -ns urn:xmpp:sid:0 -id $o(-origin) }
        j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::room
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
    }
}

proc ch_result {id stamp node} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j #as-is $node
        }
    }
}

# The room's disco#info, answered with what a room of ejabberd's says
# (XEP-0421 occupant ids, so it vouches for them), when $answer.
proc ch_room_info {answer} {
    if {!$answer} return
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::room
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    if {![info exists q]} { error "no disco#info asked of the room" }
    $::_client iq feed [j iq -type result -from $::room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            foreach f {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0
                urn:xmpp:sid:0 urn:xmpp:mam:2 urn:xmpp:message-moderate:1} {
                j feature -var $f
            }
        }
    }]
    update
}

# Up, in the room as `me` (occupant occ-me); its disco#info answered
# before the self-presence when $infoFirst, else after it, when the room's
# archive has been asked already.
proc ch_join {{infoFirst 1}} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
    $::_client muc join -jid $::room -nick me
    if {$infoFirst} { ch_room_info 1 }
    $::_client conn feed [j presence -from $::room/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
    }]
    update
}

# The latest MAM query to the room not answered yet, "" for none.
proc ch_room_query {} {
    set iq [tacky_room_query $::room]
    if {$iq eq "" || [tacky_mam_answered $iq]} { return "" }
    return $iq
}

# The room's rows, oldest first, as {body edited}.
proc ch_rows {{chat ""}} {
    if {$chat eq ""} { set chat $::roomChat }
    set rows [dict get [$::_client message messagestore get latest $chat] messages]
    lmap r $rows { list [dict get $r content body] [dict get $r edited] }
}

# The original (гриб's, at 01:34) and three corrections (01:35), all
# naming the original by $how: `id` (its @id, no origin-id, as some clients
# send it), `origin` (its origin-id, which differs from its @id), `both`
# (Conversations and Monocles: @id and origin-id the same).
proc ch_four {how {thread ""}} {
    set t [if {$thread ne ""} {list -thread $thread}]
    switch -- $how {
        id     { set oargs {}; set mid m-1; set target m-1 }
        origin { set oargs {-origin o-1}; set mid m-1; set target o-1 }
        both   { set oargs {-origin m-1}; set mid m-1; set target m-1 }
    }
    list \
        [ch_result r1 2026-12-20T01:34:10Z [ch_room_msg grib occ-g s1 $mid "helo >world" {*}$oargs {*}$t]] \
        [ch_result r2 2026-12-20T01:35:01Z [ch_room_msg grib occ-g s2 m-2 "hello >world" -origin [expr {$how eq "id" ? "" : "m-2"}] -replace $target {*}$t]] \
        [ch_result r3 2026-12-20T01:35:20Z [ch_room_msg grib occ-g s3 m-3 "hello world>" -origin [expr {$how eq "id" ? "" : "m-3"}] -replace $target {*}$t]] \
        [ch_result r4 2026-12-20T01:35:40Z [ch_room_msg grib occ-g s4 m-4 "hello world" -origin [expr {$how eq "id" ? "" : "m-4"}] -replace $target {*}$t]]
}

# -- The room's catch-up walk: one page, in the archive's order ------------

foreach how {id origin both} {
    foreach infoFirst {1 0} {
        test corrections-history-room-walk-$how-info$infoFirst \
            "a room's catch-up page with a message and its three corrections (naming it by $how, the room's disco#info answered [expr {$infoFirst ? {before} : {after}}] the archive was asked) is one row with the last words, edited" \
            {*}$ch_common -body {
                ch_join $::infoFirst
                set page [ch_four $::how]
                set iq [ch_room_query]
                tacky_mam_answer $iq $page true
                ch_room_info [expr {!$::infoFirst}]
                tacky_mam_until_quiet ch_room_query {apply {{iq} { tacky_mam_answer $iq {} true }}}
                ch_rows
            } -result {{{hello world} 1}}
    }
}

# -- Pages walked backwards: the corrections before the message ------------

foreach how {id origin both} {
    test corrections-history-room-paged-back-$how \
        "a room's newest page holds the corrections (naming the message by $how) and the page paged back into holds the message: one row with the last words, edited" \
        {*}$ch_common -body {
            ch_join 1
            lassign [ch_four $::how] o c1 c2 c3
            # The newest page first, not reaching the archive's start.
            set iq [ch_room_query]
            tacky_mam_answer $iq [list $c2 $c3] false
            tacky_mam_until_quiet ch_room_query {apply {{iq} { tacky_mam_answer $iq {} true }}}
            set before [ch_rows]
            # The view pages back past them: the archive's older page.
            tacky message history -acc $::acc -chat $::roomChat -limit 10 \
                -before [lindex [lsort -integer [lmap r [dict get [$::_client message messagestore get latest $::roomChat] messages] {dict get $r timestamp}]] 0] \
                -command {apply {{r} { set ::ch_hist $r }}}
            update
            set iq [ch_room_query]
            if {$iq ne ""} { tacky_mam_answer $iq [list $o $c1] true }
            list $before [ch_rows]
        } -result {{} {{{hello world} 1}}}
}

# -- A thread's page -------------------------------------------------------

foreach how {id both} {
    test corrections-history-thread-$how \
        "a thread's reply and its three corrections (naming it by $how) read from the room's archive are one reply in the thread with the last words" \
        {*}$ch_common -body {
            ch_join 1
            lassign [ch_four $::how T1] o c1 c2 c3
            set iq [ch_room_query]
            tacky_mam_answer $iq [list $c1 $c2 $c3] false
            tacky_mam_until_quiet ch_room_query {apply {{iq} { tacky_mam_answer $iq {} true }}}
            set ::ch_hist ""
            tacky message history -acc $::acc -chat $::roomChat -thread T1 -limit 20 \
                -command {apply {{r} { set ::ch_hist $r }}}
            update
            set iq [ch_room_query]
            if {$iq ne ""} { tacky_mam_answer $iq [list $o] true }
            set ::ch_hist ""
            tacky message history -acc $::acc -chat $::roomChat -thread T1 -limit 20 \
                -command {apply {{r} { set ::ch_hist $r }}}
            update
            list [ch_rows] [lmap m $::ch_hist { dict get $m content body }]
        } -result {{{{hello world} 1}} {{hello world}}}
}


# -- A message read before the room vouched, its corrections after ---------

proc ch_live {node} { $::_client conn feed $node; update }

foreach how {id origin both} {
    test corrections-history-room-row-before-the-room-vouched-$how \
        "a room message read from the archive before the room's disco#info answered takes its author's corrections (naming it by $how) read after it: one row, never rows of their own" \
        {*}$ch_common -body {
            ch_join 0
            lassign [ch_four $::how] o c1 c2 c3
            set iq [ch_room_query]
            tacky_mam_answer $iq [list $o] true
            tacky_mam_until_quiet ch_room_query {apply {{iq} { tacky_mam_answer $iq {} true }}}
            ch_room_info 1
            # The corrections, as the room relays them now.
            foreach c [list $c1 $c2 $c3] {
                ch_live [lindex [xsearch $c forwarded -ns urn:xmpp:forward:0 message] 0]
            }
            ch_rows
        } -result {{{hello world} 1}}
}


# A fresh stream: the room is joined again and its disco#info has not
# answered when its author's corrections come (live, or the join's
# history): until it answers the room vouches for no occupant id, and
# the corrections went by their nick's tenure, which began after the
# message, so each was refused and shown as a message of its own.
foreach {mode} {live delayed} {
    test corrections-history-room-fresh-stream-before-the-room-answers-$mode \
        "corrections ($mode) of a stored room message that come on a fresh stream before the room's disco#info answered wait for it and then edit the message: no rows of their own" \
        {*}$ch_common -body {
            ch_join 1
            lassign [ch_four both] o c1 c2 c3
            tacky_mam_answer [ch_room_query] [list $o] true
            tacky_mam_until_quiet ch_room_query {apply {{iq} { tacky_mam_answer $iq {} true }}}
            $::_client conn fire_interrupted "connection reset"
            $::_client conn fire_ready 0
            update
            catch {$::_client muc join -jid $::room -nick me}
            $::_client conn feed [j presence -from $::room/grib {
                j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
                j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-g
            }]
            $::_client conn feed [j presence -from $::room/me {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -role participant -affiliation member
                    j status -code 110
                }
                j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            }]
            update
            foreach c [list $c1 $c2 $c3] {
                set m [lindex [xsearch $c forwarded -ns urn:xmpp:forward:0 message] 0]
                if {$::mode eq "delayed"} {
                    dict lappend m children [j delay -ns urn:xmpp:delay -from $::room \
                        -stamp [xsearch $c forwarded -ns urn:xmpp:forward:0 delay -ns urn:xmpp:delay -get @stamp]]
                }
                ch_live $m
            }
            set waiting [llength [lmap r [$::_client message messagestore rows] {
                if {[dict get $r chat_jid] ne $::roomChat || [dict get $r kind] ne "message"} continue; set r }]]
            ch_room_info 1
            tacky_mam_until_quiet ch_room_query {apply {{iq} { tacky_mam_answer $iq {} true }}}
            set rows [lmap r [$::_client message messagestore rows] {
                if {[dict get $r chat_jid] ne $::roomChat || [dict get $r kind] ne "message"} continue
                list [dict get $r body] [expr {[dict get $r edited_ts] ne "" && [dict get $r edited_ts] != 0}]
            }]
            list $waiting $rows
        } -result {1 {{{hello world} 1}}}
}

# A correction its reader cannot tie to the message's author changes
# nothing in the message and is one of its own (since 1.5.0-beta2), its
# sender's next correction of the same message going onto that one.
test corrections-history-room-refused-correction-is-a-row-of-its-own \
    {live corrections refused as not its author's leave the message as it was and are one message of their sender's, with the last words} \
    {*}$ch_common -body {
        ch_join 1
        lassign [ch_four both] o c1 c2 c3
        tacky_mam_answer [ch_room_query] [list $o] true
        tacky_mam_until_quiet ch_room_query {apply {{iq} { tacky_mam_answer $iq {} true }}}
        # Another occupant naming grib's message.
        ch_live [ch_room_msg eve occ-e s9 e-1 "not yours" -origin e-1 -replace m-1]
        set first [ch_rows]
        ch_live [ch_room_msg eve occ-e s10 e-2 "not yours at all" -origin e-2 -replace m-1]
        list $first [ch_rows]
    } -result {{{{helo >world} 0} {{not yours} 0}} {{{helo >world} 0} {{not yours at all} 1}}}

# -- A 1:1 chat's catch-up, both orders -----------------------------------

proc ch_chat_msg {id body {replace ""}} {
    j message -type chat -from alice@example.com/phone -to $::acc -id $id {
        j body -body $body
        j origin-id -ns urn:xmpp:sid:0 -id $id
        if {$replace ne ""} { j replace -ns urn:xmpp:message-correct:0 -id $replace }
    }
}

foreach {order} {forward backward} {
    test corrections-history-chat-$order \
        "a 1:1 chat's message and its three corrections read from the account's archive, $order, are one row with the last words" \
        {*}$ch_common -body {
            set rs [list \
                [ch_result a1 2026-12-20T01:34:10Z [ch_chat_msg c-1 "helo"]] \
                [ch_result a2 2026-12-20T01:35:01Z [ch_chat_msg c-2 "hello" c-1]] \
                [ch_result a3 2026-12-20T01:35:20Z [ch_chat_msg c-3 "hello," c-1]] \
                [ch_result a4 2026-12-20T01:35:40Z [ch_chat_msg c-4 "hello, world" c-1]]]
            if {$::order eq "forward"} {
                tacky_catchup_walk [list [lrange $rs 0 1] [lrange $rs 2 3]]
            } else {
                foreach r [lreverse $rs] {
                    tacky_catchup_run [dict create messages [list $r] complete 0]
                }
            }
            ch_rows alice@example.com
        } -result {{{hello, world} 1}}
}

cleanupTests

