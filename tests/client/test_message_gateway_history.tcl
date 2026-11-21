# A 1:1 chat's history from the contact's own archive (gwhistory.tcl): a
# gateway's user whose JID answers XEP-0313 is paged back past what our own
# archive holds, and filled forwards when the chat is opened; its copies of
# messages we hold already are deduplicated by id and sender, and its result
# ids never become stanza-ids of ours.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set gw_common [tacky_env -mock conn -account $acc -capture-emit 1]

set peer 111@gw.example.org

# The gateway in the roster (its users are no strangers) and the contact
# online from /tg with caps naming $features.
proc gw_online {{features {urn:xmpp:mam:2 urn:xmpp:mam:2#extended}}} {
    $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
    set query [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name Gateway
        foreach f $features { j feature -var $f }
    }]
    set ver [$::_client caps HashDiscoQuery $query]
    $::_client conn feed [j presence -from $::peer/tg {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://gw.test -ver $ver
    }]
    set asked [lindex [$::_client conn get_written] end]
    if {[llength [xsearch $asked query -ns http://jabber.org/protocol/disco#info]]} {
        $::_client conn feed [j iq -type result -from $::peer/tg -id [xsearch $asked -get @id] {
            j #as-is $query
        }]
    }
}

# A chat whose first fill (backwards from the archive's newest) is done:
# what follows fills forwards.
proc gw_filled {} { $::_client message gwhistory Put $::peer filled 1 }

proc gw_store {msgs} { $::_client message messagestore store $msgs }

proc gw_row {ts args} {
    dict merge [dict create timestamp $ts chat_jid $::peer from_jid $::peer \
        body "row $ts" server_id "" own_id "" origin_id "" raw_xml ""] $args
}

proc gw_history {args} {
    set ::_hist none
    set ::_herr ""
    $::_client message history -chat $::peer {*}$args \
        -command [list apply {{r} { set ::_hist $r }}] \
        -onerror [list apply {{e} { set ::_herr $e }}]
}

proc gw_bodies {rows} { lmap r $rows { dict get $r content body } }

# The MAM queries written so far to $to ("" = our own archive).
proc gw_iqs {to} {
    lmap s [$::_client conn get_written] {
        if {[xsearch $s query -ns urn:xmpp:mam:2] eq ""} continue
        if {[xsearch $s -get @to] ne $to} continue
        set s
    }
}

proc gw_field {iq var} {
    foreach f [xsearch [lindex [xsearch $iq query -ns urn:xmpp:mam:2] 0] x field] {
        if {[xsearch $f -get @var] eq $var} { return [xsearch $f value -get body] }
    }
    return ""
}

proc gw_rsm {iq which} {
    set n [xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm $which]
    if {$n eq ""} { return none }
    xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm $which -get body
}

# Answer $iq: each spec {id I mid M body B stamp S ?own 1?} a result (own:
# from our bare JID to the contact), then the fin.
proc gw_answer {iq specs {complete true}} {
    set to [xsearch $iq -get @to]
    set archive [expr {$to eq "" ? $::acc : $to}]
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    set ids {}
    foreach spec $specs {
        set own [dict getdef $spec own 0]
        set attrs [expr {$own ? [list -from $::acc -to $::peer] : [list -from $::peer -to $::acc]}]
        # A spec may put other addresses on the message (from, to).
        if {[dict exists $spec from]} { set attrs [list -from [dict get $spec from] -to [dict getdef $spec to $::acc]] }
        lappend ids [dict get $spec id]
        $::_client mam onResultMessage [j message -from $archive {
            j result -ns urn:xmpp:mam:2 -id [dict get $spec id] -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [dict get $spec stamp]
                    j message -type chat {*}$attrs -id [dict get $spec mid] {
                        j body -body [dict get $spec body]
                    }
                }
            }
        }]
    }
    set fin [list -type result -id [dict get $iq attrs id]]
    if {$to ne ""} { lappend fin -from $to }
    $::_client iq feed [j iq {*}$fin {
        j fin -ns urn:xmpp:mam:2 -complete $complete {
            j set -ns http://jabber.org/protocol/rsm {
                if {[llength $ids]} {
                    j first -body [lindex $ids 0]
                    j last -body [lindex $ids end]
                }
            }
        }
    }]
}

proc gw_fail {iq condition} {
    set fin [list -type error -id [dict get $iq attrs id]]
    set to [xsearch $iq -get @to]
    if {$to ne ""} { lappend fin -from $to }
    $::_client iq feed [j iq {*}$fin {
        j error -type cancel { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

proc gw_state {} {
    [$::_client store] module_get_text [$::_client account_id] gwhistory $::peer
}

proc gw_rows {} { llength [dict get [$::_client message messagestore get latest $::peer 200] messages] }

proc gw_events {name} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne "message" || [lindex $e 1] ne $name} continue
        lrange $e 2 end
    }
}

# 2024-01-01T10:00:00Z and on, in microseconds.
set T0 [expr {[clock scan 2024-01-01T10:00:00Z -format {%Y-%m-%dT%H:%M:%SZ} -gmt 1] * 1000000}]
proc gw_stamp {min} { clock format [expr {$::T0 / 1000000 + $min * 60}] -format {%Y-%m-%dT%H:%M:%SZ} -gmt 1 }
proc gw_ts {min} { expr {$::T0 + $min * 60 * 1000000} }

test gwhistory-back-continues-into-the-contacts-archive \
    {past our archive's start the page comes from the contact's: end under the cursor first, then before its oldest id, until complete} \
    {*}$gw_common -body {
        gw_online
        gw_store [list [gw_row [gw_ts 10] server_id s10 origin_id tg-111-10]]
        gw_history -before [gw_ts 10]
        # Our archive first: nothing older.
        gw_answer [lindex [gw_iqs ""] end] {}
        set first [lindex [gw_iqs $peer] end]
        set q1 [list [gw_field $first end] [gw_rsm $first before]]
        gw_answer $first [list \
            [dict create id 7 mid tg-111-7 body seven stamp [gw_stamp 7]] \
            [dict create id 8 mid tg-111-8 body eight stamp [gw_stamp 8]]] false
        set page1 [gw_bodies $::_hist]
        set sids [lmap r $::_hist { dict get $r server_id }]
        set own1 [llength [gw_iqs ""]]
        # The next page goes straight to the contact's archive.
        gw_history -before [gw_ts 7]
        set second [lindex [gw_iqs $peer] end]
        set q2 [gw_rsm $second before]
        gw_answer $second [list [dict create id 5 mid tg-111-5 body five stamp [gw_stamp 5]]]
        set page2 [gw_bodies $::_hist]
        # Complete: no more queries, an empty page.
        set n [llength [gw_iqs $peer]]
        gw_history -before [gw_ts 5]
        list $q1 $page1 $sids $own1 [llength [gw_iqs ""]] $q2 $page2 $::_hist \
            [expr {[llength [gw_iqs $peer]] - $n}] [dict get [gw_state] back_done] \
            [dict get [gw_state] oldest_id]
    } -result {{2024-01-01T10:09:59.999999Z {}} {seven eight} {{} {}} 1 1 7 five {} 0 1 5}

test gwhistory-back-pages-on-through-duplicates \
    {a page of the contact's archive holding only what is stored already is paged through, not answered empty} \
    {*}$gw_common -body {
        gw_online
        gw_store [list [gw_row [gw_ts 10] server_id s10 origin_id tg-111-10]]
        gw_history -before [gw_ts 10]
        gw_answer [lindex [gw_iqs ""] end] {}
        # Same second as the stored row: the end bound takes it in again.
        gw_answer [lindex [gw_iqs $peer] end] \
            [list [dict create id 10 mid tg-111-10 body x stamp [gw_stamp 10]]] false
        set again [lindex [gw_iqs $peer] end]
        set cursor [gw_rsm $again before]
        gw_answer $again [list [dict create id 9 mid tg-111-9 body nine stamp [gw_stamp 9]]] false
        list $cursor [gw_bodies $::_hist] [gw_rows]
    } -result {10 nine 2}

test gwhistory-dedup-against-own-archive-copies \
    {the contact's copies of messages held from our archive or sent here are not stored twice; only the new one is} \
    {*}$gw_common -body {
        gw_online
        gw_filled
        gw_store [list \
            [gw_row [gw_ts 5] server_id s5 origin_id tg-111-5 body "theirs, ours"] \
            [gw_row [gw_ts 6] server_id s6 own_id my-6 from_jid $acc body "mine, ours"]]
        gw_history
        set fill [lindex [gw_iqs $peer] end]
        set start [gw_field $fill start]
        gw_answer $fill [list \
            [dict create id 5 mid tg-111-5 body "theirs, gw" stamp [gw_stamp 5]] \
            [dict create id 6 mid my-6 body "mine, gw" stamp [gw_stamp 6] own 1] \
            [dict create id 7 mid tg-111-7 body new stamp [gw_stamp 7]]]
        set rows [dict get [$::_client message messagestore get latest $peer 50] messages]
        list $start [lmap r $rows { dict get $r content body }] \
            [lmap r $rows { dict get $r server_id }] [dict get [gw_state] newest_id]
    } -result {2024-01-01T10:05:59Z {{theirs, ours} {mine, ours} new} {s5 s6 {}} 7}

test gwhistory-fill-on-open-brackets-and-runs-once \
    {opening a chat fills forwards in a CatchupStarted/CatchupDone bracket counting what it stored; once a connection, then after the newest id} \
    {*}$gw_common -body {
        gw_online
        gw_filled
        gw_store [list [gw_row [gw_ts 10] server_id s10 origin_id tg-111-10]]
        gw_history
        set fill [lindex [gw_iqs $peer] end]
        set q1 [list [gw_field $fill start] [gw_rsm $fill after]]
        gw_answer $fill [list \
            [dict create id 10 mid tg-111-10 body x stamp [gw_stamp 10]] \
            [dict create id 11 mid tg-111-11 body eleven stamp [gw_stamp 11]] \
            [dict create id 12 mid tg-111-12 body twelve stamp [gw_stamp 12]]]
        set n [llength [gw_iqs $peer]]
        gw_history
        set again [expr {[llength [gw_iqs $peer]] - $n}]
        $::_client message gwhistory reset
        gw_history
        set next [lindex [gw_iqs $peer] end]
        list $q1 [gw_rows] [gw_events <CatchupStarted>] [gw_events <CatchupDone>] \
            $again [gw_field $next start] [gw_rsm $next after]
    } -result [list {2024-01-01T10:09:59Z none} 3 [lrepeat 2 [list -acc $acc -jid $peer]] \
        [list [list -acc $acc -jid $peer -count 2]] 0 2024-01-01T10:11:59Z 12]

# One clock (message.tcl LiveStamp's header): a stored row's stamp is on our
# clock, the contact archive's bound on the server's; with ours two minutes
# fast the fill starts two minutes earlier by the archive's reading, and does
# not skip what came in those two minutes.
test gwhistory-fill-start-is-on-the-servers-clock \
    {with the device's clock two minutes fast, the forward fill's start bound is the newest stored row's stamp moved onto the server's clock} \
    {*}$gw_common -body {
        gw_online
        $::_client message OnServerTime [dict create offset_ms -120000]
        gw_filled
        gw_store [list [gw_row [gw_ts 10] server_id s10 origin_id tg-111-10]]
        gw_history
        gw_field [lindex [gw_iqs $peer] end] start
    } -result 2024-01-01T10:07:59Z

test gwhistory-fill-pages-are-bounded \
    {a fill reads at most four pages, then settles; the next one resumes after the last id} \
    {*}$gw_common -body {
        gw_online
        gw_filled
        gw_store [list [gw_row [gw_ts 1] server_id s1 origin_id tg-111-1]]
        gw_history
        for {set p 0} {$p < 4} {incr p} {
            set id [expr {100 + $p}]
            gw_answer [lindex [gw_iqs $peer] end] \
                [list [dict create id $id mid tg-111-$id body b$id stamp [gw_stamp [expr {2 + $p}]]]] false
        }
        list [llength [gw_iqs $peer]] [gw_events <CatchupDone>] [dict get [gw_state] newest_id]
    } -result [list 4 [list [list -acc $acc -jid $peer -count 4]] 103]

test gwhistory-contact-without-mam-is-untouched \
    {a contact whose caps name no MAM is never queried and keeps no state} \
    {*}$gw_common -body {
        gw_online {urn:xmpp:receipts}
        gw_store [list [gw_row [gw_ts 10] server_id s10]]
        gw_history
        gw_history -before [gw_ts 10]
        gw_answer [lindex [gw_iqs ""] end] {}
        list $::_hist [llength [gw_iqs $peer]] [gw_state]
    } -result {{} 0 {}}

test gwhistory-contact-not-of-a-gateway-is-untouched \
    {a contact advertising MAM who is no subscribed transport's user is never asked: its archive does not write our history} \
    {*}$gw_common -body {
        gw_online
        # The contact on its own roster item, the gateway gone.
        $::_client roster StoreItem [j item -jid gw.example.org -subscription none]
        $::_client roster StoreItem [j item -jid $peer -subscription both]
        gw_store [list [gw_row [gw_ts 10] server_id s10]]
        gw_history
        gw_history -before [gw_ts 10]
        gw_answer [lindex [gw_iqs ""] end] {}
        list $::_hist [llength [gw_iqs $peer]] [gw_state]
    } -result {{} 0 {}}

test gwhistory-a-room-on-a-gateway-is-untouched \
    {a bookmarked room's bare JID on a subscribed transport (an IRC gateway's channel) is no contact: its archive is never asked for a 1:1 chat with it (the user, 2026-11-18)} \
    {*}$gw_common -body {
        gw_online
        $::_client bookmarks Put [dict create jid $::peer name "" \
            autojoin 0 nick me password "" extensions ""]
        gw_store [list [gw_row [gw_ts 10] server_id s10]]
        gw_history
        gw_history -before [gw_ts 10]
        gw_answer [lindex [gw_iqs ""] end] {}
        list $::_hist [llength [gw_iqs $peer]] [gw_state]
    } -result {{} 0 {}}

test gwhistory-only-messages-between-the-contact-and-us-are-filed \
    {the contact's archive speaks for this chat alone: a result from or to a third JID is dropped, ours to the contact and theirs to us are kept} \
    {*}$gw_common -body {
        gw_online
        gw_store [list [gw_row [gw_ts 10] server_id s10 origin_id tg-111-10]]
        gw_history -before [gw_ts 10]
        gw_answer [lindex [gw_iqs ""] end] {}
        gw_answer [lindex [gw_iqs $peer] end] [list \
            [dict create id 3 mid tg-111-3 body forged stamp [gw_stamp 3] from mallory@evil.example to $acc] \
            [dict create id 4 mid tg-111-4 body elsewhere stamp [gw_stamp 4] from $peer to bob@other.example] \
            [dict create id 5 mid tg-111-5 body ours stamp [gw_stamp 5] own 1] \
            [dict create id 6 mid tg-111-6 body theirs stamp [gw_stamp 6]]]
        gw_bodies [dict get [$::_client message messagestore get latest $peer 50] messages]
    } -result {ours theirs {row 1704103800000000}}

test gwhistory-stranger-is-untouched \
    {a contact the stranger rule drops is not asked, whatever its caps say} \
    {*}$gw_common -body {
        gw_online
        tacky setting set -key messages_from_strangers -value 0
        $::_client roster StoreItem [j item -jid gw.example.org -subscription from]
        gw_store [list [gw_row [gw_ts 10] server_id s10]]
        gw_history
        gw_history -before [gw_ts 10]
        gw_answer [lindex [gw_iqs ""] end] {}
        list $::_hist [llength [gw_iqs $peer]]
    } -result {{} 0}

test gwhistory-forbidden-falls-back-quietly-and-turns-off \
    {a refused archive answers what is stored, no error, and is not asked again for a while} \
    {*}$gw_common -body {
        gw_online
        gw_store [list [gw_row [gw_ts 10] server_id s10]]
        gw_history -before [gw_ts 10]
        gw_answer [lindex [gw_iqs ""] end] {}
        gw_fail [lindex [gw_iqs $peer] end] forbidden
        set first [list $::_hist $::_herr]
        set n [llength [gw_iqs $peer]]
        gw_history -before [gw_ts 10]
        gw_answer [lindex [gw_iqs ""] end] {}
        list $first $::_hist [expr {[llength [gw_iqs $peer]] - $n}] \
            [expr {[dict get [gw_state] off_until] > [clock seconds]}]
    } -result {{{} {}} {} 0 1}

test gwhistory-feature-not-implemented-in-fill-settles \
    {a fill refused feature-not-implemented settles its bracket with nothing and turns the chat off} \
    {*}$gw_common -body {
        gw_online
        gw_store [list [gw_row [gw_ts 10] server_id s10]]
        gw_history
        gw_fail [lindex [gw_iqs $peer] end] feature-not-implemented
        $::_client message gwhistory reset
        set n [llength [gw_iqs $peer]]
        gw_history
        list [gw_events <CatchupDone>] [expr {[llength [gw_iqs $peer]] - $n}]
    } -result [list [list [list -acc $acc -jid $peer -count 0]] 0]

test gwhistory-transient-error-stays-on \
    {a busy archive (resource-constraint) answers what is stored and is asked again next time} \
    {*}$gw_common -body {
        gw_online
        gw_store [list [gw_row [gw_ts 10] server_id s10]]
        gw_history -before [gw_ts 10]
        gw_answer [lindex [gw_iqs ""] end] {}
        gw_fail [lindex [gw_iqs $peer] end] resource-constraint
        set n [llength [gw_iqs $peer]]
        gw_history -before [gw_ts 10]
        gw_answer [lindex [gw_iqs $peer] end] {}
        list $::_hist [expr {[llength [gw_iqs $peer]] - $n}] [dict exists [gw_state] off_until]
    } -result {{} 1 0}

test gwhistory-clear-history-forgets-the-state \
    {clearing a chat forgets its contact-archive cursors with its rows} \
    {*}$gw_common -body {
        gw_online
        gw_store [list [gw_row [gw_ts 10] server_id s10]]
        gw_history -before [gw_ts 10]
        gw_answer [lindex [gw_iqs ""] end] {}
        gw_answer [lindex [gw_iqs $peer] end] \
            [list [dict create id 3 mid tg-111-3 body three stamp [gw_stamp 3]]]
        set had [dict get [gw_state] oldest_id]
        $::_client message clear_history -chat $peer
        list $had [gw_state]
    } -result {3 {}}

test gwhistory-open-during-catchup-waits-for-it \
    {a chat opened while the account catch-up runs fills only once it settles, so our archive's copies land first} \
    {*}$gw_common -body {
        gw_online
        gw_filled
        gw_store [list [gw_row [gw_ts 10] server_id s10 origin_id tg-111-10]]
        $::_client conn configure -bound-jid $acc/res
        $::_client conn fire_ready 0
        # A fresh session forgets the last one's presences: the gateway's
        # comes again on it.
        gw_online
        gw_history
        set during [llength [gw_iqs $peer]]
        # The catch-up's own archive page brings the contact's next message;
        # the walk from the anchor's id (not on that page) ends empty.
        gw_answer [lindex [gw_iqs ""] end] \
            [list [dict create id s11 mid tg-111-11 body eleven stamp [gw_stamp 11]]]
        set between [llength [gw_iqs $peer]]
        gw_answer [lindex [gw_iqs ""] end] {}
        set fill [lindex [gw_iqs $peer] end]
        list $during $between [llength [gw_iqs $peer]] [gw_field $fill start]
    } -result {0 0 1 2024-01-01T10:10:59Z}

# The first fill of a chat reads back from the contact archive's newest.

test gwhistory-first-fill-recovers-a-dropped-message \
    {the first fill pages back from the archive's newest and stores a message missing between two stored rows; the next fill is forwards, after the newest id} \
    {*}$gw_common -body {
        gw_online
        gw_store [list \
            [gw_row [gw_ts 5] server_id s5 origin_id tg-111-5] \
            [gw_row [gw_ts 9] server_id s9 origin_id tg-111-9]]
        gw_history
        set first [lindex [gw_iqs $peer] end]
        set q1 [list [gw_field $first start] [gw_rsm $first before] [gw_rsm $first max]]
        gw_answer $first [list \
            [dict create id 5 mid tg-111-5 body five stamp [gw_stamp 5]] \
            [dict create id 7 mid tg-111-7 body seven stamp [gw_stamp 7]] \
            [dict create id 9 mid tg-111-9 body nine stamp [gw_stamp 9]] \
            [dict create id 10 mid tg-111-10 body ten stamp [gw_stamp 10]]]
        set rows [dict get [$::_client message messagestore get latest $peer 50] messages]
        set st [gw_state]
        set state [lmap k {newest_id oldest_id back_done filled} { dict getdef $st $k "" }]
        $::_client message gwhistory reset
        gw_history
        set next [lindex [gw_iqs $peer] end]
        list $q1 [lmap r $rows { dict get $r content body }] \
            [lmap r $rows { dict get $r server_id }] $state \
            [gw_events <CatchupStarted>] [gw_events <CatchupDone>] \
            [llength [gw_iqs $peer]] [gw_field $next start] [gw_rsm $next after] [gw_rsm $next before]
    } -result [list {{} {} 50} {{row 1704103500000000} seven {row 1704103740000000} ten} {s5 {} s9 {}} \
        {10 5 1 1} [lrepeat 2 [list -acc $acc -jid $peer]] [list [list -acc $acc -jid $peer -count 2]] \
        2 2024-01-01T10:09:59Z 10 none]

test gwhistory-first-fill-stops-below-the-oldest-row \
    {the first fill pages back with before each page's first id and stops once a page reaches the oldest stored row} \
    {*}$gw_common -body {
        gw_online
        gw_store [list \
            [gw_row [gw_ts 1] server_id s1 origin_id tg-111-1] \
            [gw_row [gw_ts 30] server_id s30 origin_id tg-111-30]]
        gw_history
        gw_answer [lindex [gw_iqs $peer] end] [list \
            [dict create id 20 mid tg-111-20 body twenty stamp [gw_stamp 20]] \
            [dict create id 30 mid tg-111-30 body x stamp [gw_stamp 30]]] false
        set second [lindex [gw_iqs $peer] end]
        set q2 [gw_rsm $second before]
        gw_answer $second [list \
            [dict create id 1 mid tg-111-1 body x stamp [gw_stamp 1]] \
            [dict create id 2 mid tg-111-2 body two stamp [gw_stamp 2]]] false
        set st [gw_state]
        list $q2 [llength [gw_iqs $peer]] [gw_rows] \
            [lmap k {newest_id oldest_id back_done filled} { dict getdef $st $k "" }] \
            [gw_events <CatchupDone>]
    } -result [list 20 2 4 {30 1 {} 1} [list [list -acc $acc -jid $peer -count 2]]]

test gwhistory-first-fill-is-bounded \
    {the first fill reads at most four pages of 50 back, sets no oldest_id short of the stored rows, and the next fill is forwards} \
    {*}$gw_common -body {
        gw_online
        gw_store [list [gw_row [gw_ts 0] server_id s0 origin_id tg-111-0]]
        gw_history
        for {set p 0} {$p < 4} {incr p} {
            set id [expr {200 - 2 * $p}]
            set iq [lindex [gw_iqs $peer] end]
            lappend maxes [gw_rsm $iq max]
            gw_answer $iq [list \
                [dict create id [expr {$id - 1}] mid tg-111-[expr {$id - 1}] body b[expr {$id - 1}] stamp [gw_stamp [expr {$id - 1}]]] \
                [dict create id $id mid tg-111-$id body b$id stamp [gw_stamp $id]]] false
        }
        set st [gw_state]
        set n [llength [gw_iqs $peer]]
        $::_client message gwhistory reset
        gw_history
        set next [lindex [gw_iqs $peer] end]
        list $n $maxes [gw_rows] \
            [lmap k {newest_id oldest_id back_done filled} { dict getdef $st $k "" }] \
            [gw_events <CatchupDone>] [gw_rsm $next after]
    } -result [list 4 {50 50 50 50} 9 {200 {} {} 1} [list [list -acc $acc -jid $peer -count 8]] 200]

cleanupTests
