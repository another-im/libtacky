# The active chats' peek (chatpeek.tcl StartChatPeeks, libtacky#82): a new
# account's first walk stops at its page cap, every archived item counting,
# so a busy chat with its markers took the whole of it and a contact whose
# newest message lay below got no row. Each chat known by other means (the
# roster, our other devices' read points) that holds no row is asked for
# its own newest page: after the first walk's first page, and once after a
# catch-up for a store from before the peeks.
package require tcltest
namespace import ::tcltest::*

# Writes a value the schema's bounds would refuse (`setting set` checks
# them since the settings table): the readers' own leniency for a value a
# store holds from before, or one written by hand, is what is tested.
proc ::unchecked {script} {
    set saved $::tacky::core::wire::settings
    set ::tacky::core::wire::settings {}
    try { uplevel 1 $script } finally { set ::tacky::core::wire::settings $saved }
}
package require tacky::testhelpers

set acc user@test.example.com
set cp_common [tacky_env -mock conn -account $acc]

# The fixtures switch the peeks off (helpers.tcl); these cases run them,
# with no wait for the roster and the read points unless a case asks.
proc cp_on {{waitMs 0}} {
    set ::tacky_message::ChatPeekChatsMax 500
    set ::tacky_message::ChatPeekWaitMs $waitMs
    set ::tacky_message::ChatPeekBudgetMs 20000
}

proc cp_ready {} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
}

proc cp_contact {jid {sub both}} {
    $::_client roster StoreItem [j item -jid $jid -subscription $sub]
}

proc cp_stamp {{ago 60}} {
    clock format [expr {[tacky::clock seconds] - $ago}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC
}

# Every MAM query written, in order.
proc cp_queries {} {
    lmap st [$::_client conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] eq ""} continue
        set st
    }
}

proc cp_field {iq var} {
    set qnode [lindex [xsearch $iq query -ns urn:xmpp:mam:2] 0]
    foreach f [xsearch $qnode x field] {
        if {[xsearch $f -get @var] eq $var} { return [xsearch $f value -get body] }
    }
    return ""
}

proc cp_rsm {iq which} {
    xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm $which -get body
}

# The contacts asked so far, in order (a query per page: a contact asked
# twice is listed twice).
proc cp_asked {} {
    lmap iq [cp_queries] {
        set with [cp_field $iq with]
        if {$with eq ""} continue
        set with
    }
}

# The peek queries not answered yet.
proc cp_open {} {
    lmap iq [cp_queries] {
        if {[cp_field $iq with] eq "" || [tacky_mam_answered $iq]} continue
        set iq
    }
}

# The account-wide queries not answered yet (the walk's).
proc cp_walk_open {} {
    lmap iq [cp_queries] {
        if {[cp_field $iq with] ne "" || [tacky_mam_answered $iq]} continue
        set iq
    }
}

# The open peek query for $jid.
proc cp_iq {jid} {
    foreach iq [cp_open] {
        if {[cp_field $iq with] eq $jid} { return $iq }
    }
    error "no open peek for $jid (open: [lmap iq [cp_open] {cp_field $iq with}])"
}

proc cp_msg {id from body ago args} {
    mam_result id $id from $from to $::acc body $body stamp [cp_stamp $ago] {*}$args
}

proc mam_result {args} {
    set defaults {id sid1 queryid "" from alice@example.com to "" body hello stamp 2024-01-01T00:00:00Z}
    set o [dict merge $defaults $args]
    set attrs [list -from [dict get $o from] -type chat]
    if {[dict get $o to] ne ""} { lappend attrs -to [dict get $o to] }
    j result -ns urn:xmpp:mam:2 -id [dict get $o id] -queryid [dict get $o queryid] {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [dict get $o stamp]
            j message {*}$attrs {
                if {[dict get $o body] ne ""} { j body -body [dict get $o body] }
            }
        }
    }
}

# An archived displayed marker (XEP-0333) from $from, kept with <store/>.
proc cp_marker {id from ago} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [cp_stamp $ago]
            j message -from $from -to $::acc -type chat {
                j displayed -ns urn:xmpp:chat-markers:0 -id m-$id
                j store -ns urn:xmpp:hints
            }
        }
    }
}

# The first walk: its first page, $n rows of the busy chat; then, unless
# that page was the whole window, a page of nothing that ends the walk
# short of the window's start, and the idle moment the peeks start at.
proc cp_first_page {{n 3} {complete false}} {
    set iq [lindex [cp_queries] 0]
    set rows {}
    for {set i $n} {$i >= 1} {incr i -1} {
        lappend rows [cp_msg busy-$i busy@gw.example.com/x "busy $i" [expr {$i * 10}]]
    }
    tacky_mam_answer $iq $rows $complete
    if {!$complete} { tacky_mam_answer [lindex [cp_walk_open] 0] {} false }
    update
}

proc cp_rows {jid} {
    lmap m [dict get [$::_client message messagestore get newest $jid 50] messages] {
        dict getdef [dict getdef $m content {}] body [dict getdef $m body ""]
    }
}

# {holes above}: how many holes the chat holds, and the one above its
# newest row ("" for none): a peeked chat has one, under its rows.
proc cp_holes {jid} {
    list [llength [$::_client message messagestore hole list $jid]] \
        [$::_client message messagestore hole above $jid]
}

proc mam_iq_has_before {iq} {
    expr {[xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm before] ne ""}
}

proc cp_status {} { $::_client message ChatPeekStatus }

# Our other devices' read points, as the node's answer.
proc cp_mds {items} {
    set id ""
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq "urn:xmpp:mds:displayed:0"} { set id [xsearch $st -get @id] }
    }
    $::_client iq feed [j iq -type result -id $id -from $::acc {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:mds:displayed:0 {
                foreach {chat sid} $items {
                    set by [expr {[string match *@conference.* $chat] ? $chat : $::acc}]
                    j item -id $chat {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $by
                        }
                    }
                }
            }
        }
    }]
    update
}

# ---- the first walk ----------------------------------------------------------

test chatpeek-first-walk-asks-each-contact-with-no-row \
    {once the first walk has ended each roster contact it brought no row for is asked for its newest page, from the walk's start bound; none is asked while the walk runs} \
    {*}$cp_common -body {
        cp_on
        cp_contact busy@gw.example.com
        cp_contact bob@example.com
        cp_contact carol@example.com none
        cp_ready
        set walk [lindex [cp_queries] 0]
        tacky_mam_answer $walk [list [cp_msg busy-1 busy@gw.example.com/x "busy 1" 10]] false
        update
        set during [cp_asked]
        tacky_mam_answer [lindex [cp_walk_open] 0] {} false
        update
        set asked [cp_asked]
        set shapes [lmap iq [cp_open] {
            list [expr {abs([ParseTimestamp [cp_field $iq start]] - [ParseTimestamp [cp_field $walk start]]) < 60000000}] \
                [xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm max -get body] \
                [mam_iq_has_before $iq]
        }]
        set held [llength [cp_queries]]
        tacky_mam_answer [cp_iq bob@example.com] [list \
            [cp_msg b1 bob@example.com/phone "from bob" 86400]] true
        set mid [cp_status]
        tacky_mam_answer [cp_iq carol@example.com] {} true
        list $during $asked $shapes $held [cp_rows bob@example.com] [cp_holes bob@example.com] \
            [dict get $mid state] [cp_status]
    } -result [list {} {bob@example.com carol@example.com} {{1 10 1} {1 10 1}} 4 {{from bob}} {1 {}} \
        running {state done chats 2 queries 2 stored 1}]

test chatpeek-busy-chat-takes-the-walk-and-the-quiet-contact-still-has-its-row \
    {libtacky#82: one busy chat fills every page of the first walk to its cap; a quiet contact whose newest message is days older has a row} \
    {*}$cp_common -body {
        cp_on
        cp_contact busy@gw.example.com
        cp_contact quiet@example.com
        cp_ready
        set cap $::tacky_message::MaxCatchupPages
        for {set n 1} {$n <= $cap} {incr n} {
            set iq [lindex [cp_walk_open] 0]
            tacky_mam_answer $iq [list \
                [cp_msg busy-p$n busy@gw.example.com/x "busy page $n" [expr {100 + $n * 10}]]] false
        }
        update
        tacky_mam_answer [cp_iq quiet@example.com] [list \
            [cp_msg q1 quiet@example.com/phone "five days ago" [expr {5 * 86400}]]] true
        list [cp_rows quiet@example.com] [llength [cp_queries]] \
            [expr {[llength [cp_rows busy@gw.example.com]] == $cap}] \
            [cp_holes quiet@example.com]
    } -result [list {{five days ago}} [expr {$::tacky_message::MaxCatchupPages + 1}] 1 {1 {}}]

test chatpeek-a-page-of-markers-is-followed-by-one-wider-page \
    {a peeked page that brought markers alone asks one wider page before it; a second such page ends the chat's peek} \
    {*}$cp_common -body {
        cp_on
        cp_contact bob@example.com
        cp_contact dave@example.com
        cp_ready
        cp_first_page
        tacky_mam_answer [cp_iq bob@example.com] [list \
            [cp_marker k1 bob@example.com/phone 500] [cp_marker k2 bob@example.com/phone 400]] false
        set wide [cp_iq bob@example.com]
        set shape [list [cp_rsm $wide before] \
            [xsearch $wide query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm max -get body] \
            [expr {[cp_field $wide start] ne ""}]]
        tacky_mam_answer $wide [list \
            [cp_msg b0 bob@example.com/phone "under the markers" 900] \
            [cp_marker k0 bob@example.com/phone 800]] false
        tacky_mam_answer [cp_iq dave@example.com] [list [cp_marker d1 dave@example.com/phone 500]] false
        tacky_mam_answer [cp_iq dave@example.com] [list [cp_marker d0 dave@example.com/phone 900]] false
        list $shape [cp_rows bob@example.com] [cp_rows dave@example.com] \
            [lsearch -all -inline [cp_asked] dave@example.com] [dict get [cp_status] state]
    } -result {{k1 50 1} {{under the markers}} {} {dave@example.com dave@example.com} done}

test chatpeek-whole-window-in-the-first-page-asks-nobody \
    {a first walk whose first page is the whole window has every chat of it: no contact is asked, and the peeks are done for the store} \
    {*}$cp_common -body {
        cp_on
        cp_contact bob@example.com
        cp_ready
        cp_first_page 3 true
        update
        list [cp_asked] [dict get [cp_status] state]
    } -result {{} done}

test chatpeek-four-at-a-time \
    {four peeks are out at once; each answer lets the next go} \
    {*}$cp_common -body {
        cp_on
        foreach n {a b c d e f} { cp_contact $n@example.com }
        cp_ready
        cp_first_page
        set first [llength [cp_open]]
        tacky_mam_answer [lindex [cp_open] 0] {} true
        set second [list [llength [cp_open]] [llength [cp_asked]]]
        while {[llength [cp_open]]} { tacky_mam_answer [lindex [cp_open] 0] {} true }
        list $first $second [llength [cp_asked]] [dict get [cp_status] state]
    } -result {4 {4 5} 6 done}

test chatpeek-a-pass-over-its-time-lets-the-rest-go \
    {a pass that has taken longer than ChatPeekBudgetMs asks no further chat and ends as one that went through: a slow archive is not kept at it} \
    {*}$cp_common -body {
        cp_on
        set ::tacky_message::ChatPeekBudgetMs 50
        foreach n {a b c d e f g h} { cp_contact $n@example.com }
        cp_ready
        cp_first_page
        after 120 {set ::cp_slow 1}
        vwait ::cp_slow
        while {[llength [cp_open]]} { tacky_mam_answer [lindex [cp_open] 0] {} true }
        list [llength [cp_asked]] [dict get [cp_status] state]
    } -result {4 done}

test chatpeek-chats-max-bounds-a-pass \
    {a pass asks ChatPeekChatsMax chats at most} \
    {*}$cp_common -body {
        cp_on
        set ::tacky_message::ChatPeekChatsMax 2
        foreach n {a b c d} { cp_contact $n@example.com }
        cp_ready
        cp_first_page
        while {[llength [cp_open]]} { tacky_mam_answer [lindex [cp_open] 0] {} true }
        llength [cp_asked]
    } -result 2

# ---- who is asked ----------------------------------------------------------

test chatpeek-read-points-name-chats-outside-the-roster \
    {a chat our other devices' read points name is asked though it is no contact; a room, our own JID, a server and a chat with rows are not} \
    {*}$cp_common -body {
        cp_on
        cp_contact gw.example.com
        cp_contact $::acc
        cp_ready
        cp_mds [list stranger@example.org s-old busy@gw.example.com s-b room@conference.example.com s-r]
        cp_first_page
        lsort [cp_asked]
    } -result {stranger@example.org}

test chatpeek-waits-for-the-roster-and-the-read-points \
    {a pass begins once this stream's roster fetch and read points have answered} \
    {*}$cp_common -body {
        cp_on 60000
        cp_ready
        cp_first_page
        set before [list [cp_asked] [dict get [cp_status] state]]
        cp_mds {late@example.org s1}
        set mdsOnly [cp_asked]
        cp_contact bob@example.com
        $::_client emit roster <Changed> -action clear
        update
        list $before $mdsOnly [lsort [cp_asked]]
    } -result {{{} waiting} {} {bob@example.com late@example.org}}

test chatpeek-the-wait-ends-on-its-own \
    {without the roster's answer the pass begins after ChatPeekWaitMs with the stored roster} \
    {*}$cp_common -body {
        cp_on 40
        cp_contact bob@example.com
        cp_ready
        cp_first_page
        set before [cp_asked]
        after 120 {set ::cp_waited 1}
        vwait ::cp_waited
        list $before [cp_asked]
    } -result {{} bob@example.com}

# ---- read points -------------------------------------------------------------

test chatpeek-unread-counts-from-the-read-point \
    {a peeked chat is unread above the message our other devices' item names; with no item, above our newest message; with neither, every message of the contact's counts} \
    {*}$cp_common -body {
        cp_on
        foreach n {bob carol dave} { cp_contact $n@example.com }
        cp_ready
        cp_mds {bob@example.com b2}
        cp_first_page
        tacky_mam_answer [cp_iq bob@example.com] [list \
            [cp_msg b1 bob@example.com/phone one 500] [cp_msg b2 bob@example.com/phone two 400] \
            [cp_msg b3 bob@example.com/phone three 300] [cp_msg b4 bob@example.com/phone four 200]] true
        tacky_mam_answer [cp_iq carol@example.com] [list \
            [cp_msg c1 carol@example.com/phone one 500] \
            [mam_result id c2 from $::acc/other to carol@example.com body "my answer" stamp [cp_stamp 400]] \
            [cp_msg c3 carol@example.com/phone three 300]] true
        tacky_mam_answer [cp_iq dave@example.com] [list \
            [cp_msg d1 dave@example.com/phone one 500] [cp_msg d2 dave@example.com/phone two 400]] true
        lmap n {bob carol dave} { $::_client message messagestore unreadCount $n@example.com }
    } -result {2 1 2}

# ---- a store from before the peeks, and a pass cut short ------------------------

test chatpeek-old-store-is-peeked-once-after-its-catch-up \
    {a store with messages: after its catch-up each contact with no row is asked once; a cleared chat and one with rows are not; the next connect asks nobody} \
    {*}$cp_common -body {
        cp_on
        $::_client message messagestore store [list \
            [dict create timestamp [expr {[clock microseconds] - 3600000000}] chat_jid alice@example.com \
                from_jid alice@example.com/phone body anchor server_id s1 own_id "" raw_xml ""]]
        $::_client message messagestore store [list \
            [dict create timestamp [expr {[clock microseconds] - 7200000000}] chat_jid gone@example.com \
                from_jid gone@example.com/phone body bye server_id g1 own_id "" raw_xml ""]]
        $::_client message messagestore clearChat gone@example.com
        foreach n {alice gone bob} { cp_contact $n@example.com }
        cp_ready
        tacky_mam_until_quiet tacky_mam_last {apply {{iq} { tacky_mam_answer $iq {} true }}}
        update
        set asked [cp_asked]
        foreach iq [cp_open] { tacky_mam_answer $iq {} true }
        set state [dict get [cp_status] state]
        $::_client conn fire_interrupted "connection reset"
        cp_ready
        tacky_mam_until_quiet tacky_mam_last {apply {{iq} { tacky_mam_answer $iq {} true }}}
        update
        list $asked $state [cp_asked]
    } -result {bob@example.com done bob@example.com}

test chatpeek-a-pass-cut-by-a-drop-runs-again \
    {a drop in the middle of a pass leaves it undone: the next connect's catch-up asks the chats still without a row} \
    {*}$cp_common -body {
        cp_on
        foreach n {bob carol} { cp_contact $n@example.com }
        cp_ready
        cp_first_page
        tacky_mam_answer [cp_iq bob@example.com] [list [cp_msg b1 bob@example.com/phone hi 500]] true
        $::_client conn fire_interrupted "connection reset"
        set cut [dict get [cp_status] state]
        set n [llength [cp_asked]]
        cp_ready
        while {1} {
            update
            set open [lmap iq [cp_queries] { if {[tacky_mam_answered $iq]} continue; set iq }]
            if {![llength $open]} break
            tacky_mam_answer [lindex $open 0] {} true
        }
        list $cut [lrange [cp_asked] $n end] [dict get [cp_status] state]
    } -result {idle carol@example.com done}

test chatpeek-a-timeout-leaves-the-pass-to-run-again \
    {a peek that times out ends the pass undone, the chats behind it not asked; a refusal is that chat's answer and the pass goes on to done} \
    {*}$cp_common -body {
        cp_on
        foreach n {a b c d e f} { cp_contact $n@example.com }
        cp_ready
        cp_first_page
        tacky_mam_fail [lindex [cp_open] 0] remote-server-timeout wait
        foreach iq [cp_open] { tacky_mam_answer $iq {} true }
        set timedOut [list [llength [cp_asked]] [dict get [cp_status] state]]
        # The next connect's catch-up settles, and the pass runs again.
        $::_client conn fire_interrupted "connection reset"
        cp_ready
        set refused 0
        while {1} {
            update
            set open [lmap iq [cp_queries] { if {[tacky_mam_answered $iq]} continue; set iq }]
            if {![llength $open]} break
            set iq [lindex $open 0]
            if {!$refused && [cp_field $iq with] ne ""} {
                set refused 1
                tacky_mam_fail $iq jid-malformed modify
            } else {
                tacky_mam_answer $iq {} true
            }
        }
        list $timedOut $refused [dict get [cp_status] state]
    } -result {{4 idle} 1 done}

# ---- the chats another device of ours told (history/0) ----------------------

test chatpeek-known-chats-of-another-device-are-asked \
    {the chats another device of ours told (devicehistory.tcl, <chats all='true'/>) that lie inside the window and hold no row are asked like the roster's, strangers to the roster and the read points among them; an older one, a room and one with rows are not; such a pass alone does not mark the store done} \
    {*}$cp_common -body {
        cp_on
        cp_ready
        $::_client message messagestore store [list \
            [dict create timestamp [expr {[clock microseconds] - 60000000}] chat_jid alice@example.com \
                from_jid alice@example.com/phone body here server_id s1 own_id "" raw_xml ""]]
        set now [clock microseconds]
        $::_client message KnownChats [list \
            stranger@example.org [expr {$now - 86400000000}] \
            old@example.org [expr {$now - 40 * 86400000000}] \
            alice@example.com [expr {$now - 60000000}] \
            room@conference.example.com?join $now]
        set asked [cp_asked]
        tacky_mam_answer [cp_iq stranger@example.org] [list \
            [cp_msg x1 stranger@example.org/phone "you do not know me" 86400]] true
        list $asked [cp_rows stranger@example.org] [dict get [cp_status] state]
    } -result {stranger@example.org {{you do not know me}} idle}

test chatpeek-known-chats-join-the-pass-in-flight \
    {told while the store's own pass runs, the other device's chats are asked in it, and the pass ends done} \
    {*}$cp_common -body {
        cp_on
        cp_contact bob@example.com
        cp_ready
        cp_first_page
        $::_client message KnownChats [list stranger@example.org [expr {[clock microseconds] - 86400000000}]]
        set asked [cp_asked]
        while {[llength [cp_open]]} { tacky_mam_answer [lindex [cp_open] 0] {} true }
        list $asked [dict get [cp_status] state] [dict get [cp_status] chats]
    } -result {{bob@example.com stranger@example.org} done 2}

# ---- the window --------------------------------------------------------------

test chatpeek-first-sync-days-sets-the-window \
    {the installation setting first_sync_days moves the first walk's and the peeks' start bound; a value that is no day count is 30} \
    {*}$cp_common -body {
        cp_on
        set out {}
        foreach days {7 0 x} {
            unchecked {tacky setting set -key first_sync_days -value $days}
            lappend out [expr {[$::_client message FirstSyncWindowUs] / 86400000000}]
        }
        tacky setting set -key first_sync_days -value 7
        cp_contact bob@example.com
        cp_ready
        cp_first_page
        set want [expr {[clock microseconds] - 7 * 86400 * 1000000}]
        foreach iq [list [lindex [cp_queries] 0] [cp_iq bob@example.com]] {
            lappend out [expr {abs([ParseTimestamp [cp_field $iq start]] - $want) < 60 * 1000000}]
        }
        set out
    } -result {7 30 30 1 1}

cleanupTests
