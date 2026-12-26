# What of an archive's page bounds the span the page proves, result by
# result: one that is dropped, or is no row, was archived all the same, and
# the sweep and the walk go by it. And a room's walk that stops short with no
# peek above it.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::testhelpers::mock

set acc user@test.example.com
set ap_common [tacky_env -mock conn -account $acc]

proc ap_result {id hour msg} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp 2024-01-01T$hour:00:00Z
            j #as-is $msg
        }
    }
}

# A page of $msg at nine and at eleven, a message of alice at ten between:
# {the page's floor and top, as hours; the chats with rows; peers' rows}.
proc ap_page {msg} {
    lassign [$::_client message CatchupPage [dict create complete 1 messages [list \
        [ap_result a1 09 $msg] \
        [ap_result a2 10 [j message -type chat -from alice@example.com/pc -to $::acc -id m2 { j body -body hello }]] \
        [ap_result a3 11 $msg]]] ""] counts floor mins top peers
    set hours [lmap us [list $floor $top] {
        scan [clock format [expr {($us + 500000) / 1000000}] -gmt 1 -format %H] %d
    }]
    list $hours $counts $peers
}

proc ap_event {room} {
    j message -from $room -to $::acc {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mucsub:nodes:messages {
                j item -id e1 { j message -ns jabber:client -type groupchat -from $room/bob { j body -body hi } }
            }
        }
    }
}

foreach {name what want setup msg} {
    blocked "of a JID the account blocks" {9 11} {
        set [$::_client blocking info vars BlockedList] {eve@example.org}
    } {j message -type chat -from eve@example.org/pc -to $::acc -id e1 { j body -body spam }}
    unlisted "an event of a room our subscriptions do not list yet" {9 11} {}
        {ap_event other@muc.example.com}
    to-device "a to-device message, taken by its owner" {9 11} {
        mock_rename ::tacky_matrix TakesArchived TakesArchived.real
        mock_proc ::tacky_matrix TakesArchived {node} { return 1 }
    } {j message -from alice@example.com/pc -to $::acc { j body -body key; j to-device -ns urn:x }}
    mention "a mention's copy, taken by its owner" {9 11} {
        mock_rename ::tacky_mux ArchivedMention ArchivedMention.real
        mock_proc ::tacky_mux ArchivedMention {args} { return 1 }
    } {j message -from room@rooms.example.com -to $::acc { j body -body hey; j mentions -ns urn:x }}
    stranger "of a stranger, dropped" {9 11} {
        tacky setting set -key messages_from_strangers -value 0
        $::_client roster OnPush [j iq -type set -id p1 { j query -ns jabber:iq:roster { j item -jid alice@example.com -subscription both } }]
    } {j message -type chat -from eve@example.org/pc -to $::acc -id e1 { j body -body spam }}
    nothing-to-show "a stanza with nothing to show" {9 11} {}
        {j message -type chat -from bob@example.com/pc -to $::acc -id e1 { j store -ns urn:xmpp:hints }}
    no-address "with no address: it bounds nothing" {10 10} {}
        {j message -type chat -from @@ -to $::acc -id e1 { j body -body x }}
    invite "an invite the stranger rule drops: it bounds nothing" {10 10} {
        tacky setting set -key messages_from_strangers -value 0
        $::_client roster OnPush [j iq -type set -id p1 { j query -ns jabber:iq:roster { j item -jid alice@example.com -subscription both } }]
        mock_rename ::tacky_muc ArchivedInvite ArchivedInvite.real
        mock_proc ::tacky_muc ArchivedInvite {args} { return 0 }
    } {j message -from far@muc.example.org -to $::acc {
        j x -ns http://jabber.org/protocol/muc#user { j invite -from eve@example.org/pc }
    }}
} {
    test archive-page-bounds-$name "a result $what: the page's span, its rows" \
        {*}$ap_common -body "
            $setup
            try { ap_page \[$msg\] } finally {
                foreach {t m} {::tacky_matrix TakesArchived ::tacky_mux ArchivedMention ::tacky_muc ArchivedInvite} {
                    if {\"\$m.real\" in \[info class methods \$t -private\]} {
                        mock_rename \$t \$m {}
                        mock_rename \$t \$m.real \$m
                    }
                }
            }
        " -result [list $want {alice@example.com 1} 1]
}

test archive-page-in-a-room-is-the-room-s \
    {a page asked of a room is filed in the room's chat whatever its stanzas say, and is routed by none of them} \
    {*}$ap_common -body {
        lassign [$::_client message CatchupPage [dict create complete 1 messages [list \
            [ap_result r1 09 [j message -type groupchat -from room@muc.example.com/bob -id g1 { j body -body one }]] \
            [ap_result r2 10 [j message -type groupchat -from room@muc.example.com/eve -id g2 { j body -body two }]]]] \
            room@muc.example.com?join] counts - mins - peers
        list $counts [dict keys $mins] $peers
    } -result {{room@muc.example.com?join 2} room@muc.example.com?join 2}

test archive-room-walk-short-with-no-peek-leaves-a-hole-above-the-newest \
    {the room's peek failed and its walk fails too: what follows its newest row is unknown, and marked so} \
    {*}$ap_common -body {
        $::_client message messagestore store [list [dict create timestamp 1700000000000000 \
            chat_jid room@muc.example.com?join from_jid room@muc.example.com/alice body old \
            server_id r1 own_id "" raw_xml ""]]
        $::_client conn configure -bound-jid $::acc/res
        $::_client conn fire_ready 0
        $::_client muc join -jid room@muc.example.com -nick me
        $::_client conn feed [j presence -from room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation member -role participant
                j status -code 110
            }
        }]
        # Every archive query fails, as long as there are any.
        set asked {}
        for {set i 0} {$i < 20} {incr i} {
            set open ""
            foreach st [$::_client conn get_written] {
                if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && ![tacky_mam_answered $st]} { set open $st; break }
            }
            if {$open eq ""} break
            if {[xsearch $open -get @to] eq "room@muc.example.com"} {
                lappend asked [expr {[llength [xsearch $open query set before]] ? "peek" : "walk"}]
            }
            tacky_mam_fail $open remote-server-timeout cancel
        }
        list $asked [$::_client message messagestore hole list room@muc.example.com?join]
    } -result {{peek walk} 1700000000000001}

# `message fetch` of alice's message $id from an archive that takes no `ids`
# field and holds $ids, numbers in order, as ejabberd's are: {what the host
# hears, the pages asked for, the ids stored}.
proc ap_fetch {ids id} {
    $::_client conn configure -bound-jid $::acc/res
    set ::_fetched {}
    tacky message fetch -acc $::acc -jid alice@example.com -id $id \
        -command {apply {{r} { lappend ::_fetched $r }}}
    set asked {}
    for {set seen 0} {$seen < [llength [set written [$::_client conn get_written]]] && $seen < 50} {incr seen} {
        set iq [lindex $written $seen]
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""} {
            $::_client iq feed [j iq -type result -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] {
                j query -ns http://jabber.org/protocol/disco#info { j feature -var urn:xmpp:mam:2 }
            }]
        }
        if {[xsearch $iq query -ns urn:xmpp:mam:2] eq ""} continue
        foreach which {after before} {
            set node [xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm $which]
            if {$node eq ""} continue
            set at [xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm $which -get body]
            lappend asked $which $at
            set found [if {$which eq "after"} {
                lindex [lmap i $ids { if {$i <= $at} continue; set i }] 0
            } else {
                lindex [lmap i $ids { if {$at ne "" && $i >= $at} continue; set i }] end
            }]
        }
        tacky_mam_answer $iq [if {$found ne ""} {
            list [ap_result $found [format %02d $found] \
                [j message -type chat -from alice@example.com/pc -to $::acc -id m$found { j body -body "no. $found" }]]
        }] false
    }
    list $::_fetched $asked [lmap row [dict get [$::_client message messagestore get newest alice@example.com 50] messages] {
        dict get $row server_id
    }]
}

foreach {name what ids want} {
    between "one with another after it: asked for as the page before that one" {1 2 3} {1 {after 2 before 3} 2}
    last "the archive's last: nothing follows it, so the last page is asked for" {1 2} {1 {after 2 before {}} 2}
    gone "one the archive holds no more: its neighbour is not taken for it" {1 3} {0 {after 2 before 3} {}}
    empty "an archive with nothing: 0, once" {} {0 {after 2 before {}} {}}
} {
    test archive-page-fetch-without-the-ids-field-$name \
        "a message by its id, of an archive that takes no ids: $what" \
        {*}$ap_common -body [list ap_fetch $ids 2] -result $want
}

foreach {name what features} {
    by-id "takes ids and refuses the query" {urn:xmpp:mam:2 urn:xmpp:mam:2#extended}
    page "takes no ids and refuses the page after it" {urn:xmpp:mam:2}
} {
    test archive-page-fetch-refused-$name \
        "a message by its id, of an archive that $what: the host hears 0, once" \
        {*}$ap_common -body [string map [list @FEATURES@ $features] {
            $::_client conn configure -bound-jid $::acc/res
            set ::_fetched {}
            tacky message fetch -acc $::acc -jid alice@example.com -id 2 \
                -command {apply {{r} { lappend ::_fetched $r }}}
            set iq [lindex [$::_client conn get_written] end]
            $::_client iq feed [j iq -type result -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] {
                j query -ns http://jabber.org/protocol/disco#info { foreach f {@FEATURES@} { j feature -var $f } }
            }]
            tacky_mam_fail [tacky_mam_last] item-not-found cancel
            set ::_fetched
        }] -result 0
}

test archive-page-refused-then-cancelled-answers-once \
    {a tagged page the archive refused has answered: a cancel of its tag afterwards tells the host nothing more} \
    {*}$ap_common -body {
        $::_client conn configure -bound-jid $::acc/res
        set ::_heard {}
        $::_client message history -chat alice@example.com -tag t \
            -command {apply {{rows} { lappend ::_heard rows }}} \
            -onerror {apply {{err} { lappend ::_heard $err }}}
        tacky_mam_fail [tacky_mam_last] forbidden cancel
        set refused [llength $::_heard]
        $::_client message cancel -tag t
        list $refused [llength $::_heard] [expr {"cancelled" in $::_heard}]
    } -result {1 1 0}

# A row of alice's stored at $hour under $id.
proc ap_store {id hour} {
    $::_client message messagestore store [list [dict create timestamp [ParseTimestamp 2024-01-01T$hour:00:00Z] \
        chat_jid alice@example.com from_jid alice@example.com/pc body $id server_id $id own_id "" raw_xml ""]]
}

proc ap_line {id} { j message -type chat -from alice@example.com/pc -to $::acc -id m-$id { j body -body $id } }

test archive-page-paged-back-ends-where-the-archive-s-page-did \
    {a page back over a hole, the archive having more: the host gets the archive's page and not the older row stored beyond it, and the next page back asks the archive from there} \
    {*}$ap_common -body {
        $::_client conn configure -bound-jid $::acc/res
        ap_store a1 01
        ap_store a5 05
        $::_client message messagestore hole add alice@example.com older [ParseTimestamp 2024-01-01T05:00:00Z]
        set ::_pages {}
        set heard {apply {{rows} { lappend ::_pages [lmap row $rows { dict get $row content body }] }}}
        $::_client message history -chat alice@example.com -before [ParseTimestamp 2024-01-01T05:00:00Z] -limit 2 -command $heard
        tacky_mam_answer [tacky_mam_last] [list [ap_result a4 04 [ap_line a4]]] false
        $::_client message history -chat alice@example.com -before [ParseTimestamp 2024-01-01T04:00:00Z] -limit 2 -command $heard
        set next [tacky_mam_last]
        list $::_pages [tacky_mam_answered $next] \
            [xsearch $next query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm before -get body]
    } -result {a4 0 a4}

foreach {name what coarse want} {
    by-the-edge "is asked from the row at the edge" 0 {before a2 after a2}
    of-milliseconds "that gives one millisecond's messages in any order is asked from one row further inside what is stored, so that none left out there is missed" 1 {before a3 after a1}
} {
    test archive-page-goes-on-$name "a page past what is stored, of an archive $what" \
        {*}$ap_common -body [string map [list @COARSE@ $coarse] {
            $::_client conn configure -bound-jid $::acc/res
            if {@COARSE@} { set [$::_client mam info vars Coarse]() 1 }
            foreach n {1 2 3} { ap_store a$n 0$n }
            set at [ParseTimestamp 2024-01-01T02:00:00Z]
            set out {}
            foreach {which side} {before older after newer} {
                $::_client message messagestore hole add alice@example.com $side $at
                $::_client message history -chat alice@example.com -$which $at -limit 4 -command list
                lappend out $which [xsearch [tacky_mam_last] query -ns urn:xmpp:mam:2 \
                    set -ns http://jabber.org/protocol/rsm $which -get body]
                $::_client message messagestore hole remove alice@example.com $side $at
            }
            set out
        }] -result $want
}

test archive-page-fetch-asks-no-service-that-is-not-to-know \
    {a message by its id in a secret chat, in a room we are neither in nor have bookmarked, or without a chat or an id: an error, and nothing is sent} \
    {*}$ap_common -body {
        $::_client conn configure -bound-jid $::acc/res
        mock_rename ::tacky_client privateChat privateChat.real
        mock_proc ::tacky_client privateChat {jid} { if {$jid eq "alice@example.com/pc"} { return otr } }
        set before [llength [$::_client conn get_written]]
        set out [try { lmap ask {
            {-jid alice@example.com/pc -id 2} {-jid room@muc.example.com?join -id 2} {-jid alice@example.com} {-id 2}
        } {
            catch {$::_client message fetch {*}$ask -command list} -> how
            lindex [dict getdef $how -errorcode {}] end
        } } finally {
            mock_rename ::tacky_client privateChat {}
            mock_rename ::tacky_client privateChat.real privateChat
        }]
        lappend out [expr {[llength [$::_client conn get_written]] - $before}]
    } -result {SECRET NOT_OURS ARGS ARGS 0}

cleanupTests
