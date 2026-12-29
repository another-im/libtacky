# Tests for tacky_mam result routing
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set mam_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

test mam-result-foreign-sender-dropped {results from senders other than the queried archive are ignored} \
    {*}$mam_common \
    -body {
        c configure -jid user@test.example.com/res
        set got ""
        c mam query -with peer@example.com \
            -command {apply {{r} { set ::got $r }}}
        set req [lindex [c.conn get_written] end]
        set queryId [xsearch $req query -ns urn:xmpp:mam:2 -get @queryid]
        # Forged result from an unrelated sender: must not be stored
        c.conn feed [j message -from evil@evil.example {
            j result -ns urn:xmpp:mam:2 -queryid $queryId -id fake1 {
                j forwarded -ns urn:xmpp:forward:0
            }
        }]
        # Legit result from our own archive
        c.conn feed [j message -from user@test.example.com {
            j result -ns urn:xmpp:mam:2 -queryid $queryId -id real1 {
                j forwarded -ns urn:xmpp:forward:0
            }
        }]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
        set ids {}
        foreach node [dict get $got messages] {
            lappend ids [xsearch $node -get @id]
        }
        set ids
    } -result {real1}

proc mam_reconnect {resumed} {
    c.conn fire_disconnect "network gone"
    c.conn configure -bound-jid user@test.example.com/res
    c.conn fire_ready $resumed
}

# Start a query answering into ::got, and return the IQ it wrote.
proc mam_query_out {} {
    c configure -jid user@test.example.com/res
    set ::got NEVER
    c mam query -with peer@example.com \
        -command {apply {{r} { set ::got $r }}}
    return [lindex [c.conn get_written] end]
}

proc mam_feed_result {req id} {
    set qid [xsearch $req query -ns urn:xmpp:mam:2 -get @queryid]
    c.conn feed [j message -from user@test.example.com {
        j result -ns urn:xmpp:mam:2 -queryid $qid -id $id {
            j forwarded -ns urn:xmpp:forward:0
        }
    }]
}

proc mam_feed_fin {req} {
    c.conn feed [j iq -type result -id [xsearch $req -get @id] {
        j fin -ns urn:xmpp:mam:2 -complete true
    }]
}

proc mam_result_ids {r} {
    set ids {}
    foreach node [dict get $r messages] {
        lappend ids [xsearch $node -get @id]
    }
    return $ids
}

test mam-query-survives-a-resumed-reconnect {a query outstanding across a resumption still gets its answer} \
    {*}$mam_common \
    -body {
        # Stream management replays the query, so the archive answers the id
        # we already sent - dropping our side of it loses a good reply.
        set req [mam_query_out]
        mam_reconnect 1
        mam_feed_result $req real1
        mam_feed_fin $req
        mam_result_ids $::got
    } -result {real1}

test mam-results-banked-before-a-drop-survive-it {a resumed query assembles both halves} \
    {*}$mam_common \
    -body {
        set req [mam_query_out]
        mam_feed_result $req before1
        mam_reconnect 1
        mam_feed_result $req after1
        mam_feed_fin $req
        mam_result_ids $::got
    } -result {before1 after1}

test mam-disconnect-alone-does-not-settle-the-query {a drop is not an answer} \
    {*}$mam_common \
    -body {
        mam_query_out
        c.conn fire_disconnect "network gone"
        set ::got
    } -result NEVER

test mam-query-answers-an-error-after-a-fresh-reconnect {a session that did not resume settles the query} \
    {*}$mam_common \
    -body {
        # A fresh session cannot answer the old query id; iq re-arms its clock
        # on connect and eventually feeds this on its own behalf.
        set req [mam_query_out]
        mam_reconnect 0
        c.conn feed [j iq -type error -id [xsearch $req -get @id] {
            j error -type wait {
                j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        list [dict get $::got error] [dict get $::got error_condition]
    } -result {1 remote-server-timeout}

test mam-result-muc-archive-matched {MUC query results must come from the room} \
    {*}$mam_common \
    -body {
        c configure -jid user@test.example.com/res
        set got ""
        c mam query -to room@muc.example.com \
            -command {apply {{r} { set ::got $r }}}
        set req [lindex [c.conn get_written] end]
        set queryId [xsearch $req query -ns urn:xmpp:mam:2 -get @queryid]
        # Own-server result for a room query: not the queried archive
        c.conn feed [j message -from user@test.example.com {
            j result -ns urn:xmpp:mam:2 -queryid $queryId -id fake1 {
                j forwarded -ns urn:xmpp:forward:0
            }
        }]
        c.conn feed [j message -from room@muc.example.com {
            j result -ns urn:xmpp:mam:2 -queryid $queryId -id real1 {
                j forwarded -ns urn:xmpp:forward:0
            }
        }]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] \
            -from room@muc.example.com {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
        set ids {}
        foreach node [dict get $got messages] {
            lappend ids [xsearch $node -get @id]
        }
        set ids
    } -result {real1}

# Two MUC archives, one query id: a room answering an id minted for another
# room gets its page dropped, and must not be filed under the room we asked.
test mam-result-other-room-dropped-not-misfiled {a room's results never land in another room's query} \
    {*}$mam_common \
    -body {
        c configure -jid user@test.example.com/res
        set ::got NEVER
        c mam query -to wanted@muc.example.com \
            -command {apply {{r} { set ::got $r }}}
        set req [lindex [c.conn get_written] end]
        set queryId [xsearch $req query -ns urn:xmpp:mam:2 -get @queryid]
        c.conn feed [j message -from other@muc.elsewhere.example {
            j result -ns urn:xmpp:mam:2 -queryid $queryId -id stray1 {
                j forwarded -ns urn:xmpp:forward:0
            }
        }]
        c.conn feed [j message -from wanted@muc.example.com {
            j result -ns urn:xmpp:mam:2 -queryid $queryId -id real1 {
                j forwarded -ns urn:xmpp:forward:0
            }
        }]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] \
            -from wanted@muc.example.com {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
        mam_result_ids $::got
    } -result {real1}

# XEP-0313 §8.2: the room's archive answers from the room's bare JID. An
# occupant (room/nick) who learned an open query id must not slip a page in.
test mam-result-from-an-occupant-of-the-queried-room-is-dropped \
    {a room archive's results come from the room's bare JID alone: one from room/nick, an occupant, is dropped} \
    {*}$mam_common \
    -body {
        c configure -jid user@test.example.com/res
        set ::got NEVER
        c mam query -to room@muc.example.com \
            -command {apply {{r} { set ::got $r }}}
        set req [lindex [c.conn get_written] end]
        set queryId [xsearch $req query -ns urn:xmpp:mam:2 -get @queryid]
        c.conn feed [j message -from room@muc.example.com/mallory -type chat {
            j result -ns urn:xmpp:mam:2 -queryid $queryId -id forged1 {
                j forwarded -ns urn:xmpp:forward:0
            }
        }]
        c.conn feed [j message -from room@muc.example.com {
            j result -ns urn:xmpp:mam:2 -queryid $queryId -id real1 {
                j forwarded -ns urn:xmpp:forward:0
            }
        }]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] \
            -from room@muc.example.com {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
        mam_result_ids $::got
    } -result {real1}

test mam-result-for-an-unknown-query-is-dropped \
    {a <result/> naming no query we have open is dropped, not handed to the message chain} \
    {*}$mam_common \
    -body {
        c configure -jid user@test.example.com/res
        # A peer's forgery: a result wrapper with a body of its own, for a
        # query id nobody asked. Handed down the chain it would be stored
        # as a 1:1 message from the peer.
        c.conn feed [j message -from evil@example.com/x -type chat -id e1 {
            j body -body "stray"
            j result -ns urn:xmpp:mam:2 -queryid mam-nobody-1 -id fake1 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from evil@example.com/x -type chat { j body -body inner }
                }
            }
        }]
        c message messagestore count evil@example.com
    } -result {0}

test mam-fin-complete-1-counts-as-complete {complete='1' is xs:boolean true} \
    {*}$mam_common \
    -body {
        set req [mam_query_out]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete 1
        }]
        dict get $::got complete
    } -result {1}

test mam-query-answers-the-rsm-count {M11: the reply carries the <fin/>'s RSM <count/>, '' when the archive gives none} \
    {*}$mam_common \
    -body {
        set req [mam_query_out]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] {
            j fin -ns urn:xmpp:mam:2 {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -index 0 -body a1
                    j last -body a9
                    j count -body 42
                }
            }
        }]
        set one [dict get $::got count]
        set req [mam_query_out]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
        list $one [dict get $::got count]
    } -result {42 {}}

set mam_two_sessions [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-cleanup {catch {c2 destroy}}]

# A second session of one account - the next run, or another tacky on the
# same persisted resource - starts its own counter, and the server addresses
# both by the same full JID. A bare sequence number would mean a different
# archive in each.
test mam-query-ids-do-not-collide-across-sessions {a second session mints its own query ids} \
    {*}$mam_two_sessions \
    -body {
        c configure -jid user@test.example.com/res
        tacky_client c2 -host test.example.com -port 5222 \
            -username user -password pass -resource res
        c2 configure -jid user@test.example.com/res
        set ids {}
        foreach cl {c c2} {
            for {set i 1} {$i <= 3} {incr i} {
                $cl mam query -to room$i@muc.example.com \
                    -command {apply {{r} {}}}
                lappend ids [xsearch [lindex [$cl.conn get_written] end] \
                                 query -ns urn:xmpp:mam:2 -get @queryid]
            }
        }
        list [llength $ids] [llength [lsort -unique $ids]]
    } -result {6 6}

# Audit S22: an archive that streams results past what was asked for is not
# buffered without bound; past -max plus RESULT_MARGIN (10) the rest are dropped.
test mam-results-are-capped-past-max {a page holds at most -max plus the margin, however many results the archive sends} \
    {*}$mam_common \
    -body {
        c configure -jid user@test.example.com/res
        set ::got NEVER
        c mam query -with peer@example.com -max 2 \
            -command {apply {{r} { set ::got $r }}}
        set req [lindex [c.conn get_written] end]
        for {set i 1} {$i <= 40} {incr i} { mam_feed_result $req r$i }
        mam_feed_fin $req
        set ids [mam_result_ids $::got]
        list [llength $ids] [lindex $ids 0] [lindex $ids end]
    } -result {12 r1 r12}

# XEP-0313 §4.1: a query by id is the extended query; the archive that takes
# it lists urn:xmpp:mam:2#extended, and the field is `ids` (Example 11).
proc mam_ids_query {to features} {
    c configure -jid user@test.example.com/res
    set ::got NEVER
    c.conn clear
    c mam query {*}[expr {$to eq "" ? {} : [list -to $to]}] -ids {m1 m2} -max 2 \
        -command {apply {{r} { set ::got $r }}}
    set ask [lindex [c.conn get_written] end]
    set disco [xsearch $ask query -ns http://jabber.org/protocol/disco#info]
    set asked [expr {$disco ne "" ? [xsearch $ask -get @to] : ""}]
    c.conn feed [j iq -type result -id [xsearch $ask -get @id] \
        -from [xsearch $ask -get @to] {
        j query -ns http://jabber.org/protocol/disco#info {
            foreach f $features { j feature -var $f }
        }
    }]
    set req [lindex [c.conn get_written] end]
    set vars [lmap f [xsearch $req query -ns urn:xmpp:mam:2 x -ns jabber:x:data field] {
        xsearch $f -get @var
    }]
    list $asked $vars
}

test mam-query-by-ids-sends-the-ids-field-where-the-archive-lists-extended \
    {a query by id asks the archive's disco#info first and, where it lists urn:xmpp:mam:2#extended, sends the field `ids` with the ids as values} \
    {*}$mam_common \
    -body {
        lassign [mam_ids_query room@muc.example.com {urn:xmpp:mam:2 urn:xmpp:mam:2#extended}] asked vars
        set req [lindex [c.conn get_written] end]
        set values [xsearch $req query -ns urn:xmpp:mam:2 x -ns jabber:x:data field value -gather body]
        list $asked $vars $values [xsearch $req -get @to]
    } -result {room@muc.example.com {FORM_TYPE ids} {urn:xmpp:mam:2 m1 m2} room@muc.example.com}

test mam-query-by-ids-of-our-own-archive-asks-our-bare-jid \
    {a query by id of our own archive asks our bare JID's disco#info for urn:xmpp:mam:2#extended} \
    {*}$mam_common \
    -body {
        mam_ids_query "" {urn:xmpp:mam:2 urn:xmpp:mam:2#extended}
    } -result {user@test.example.com {FORM_TYPE ids}}

test mam-query-by-ids-fails-where-the-archive-lacks-extended \
    {a query by id to an archive without urn:xmpp:mam:2#extended sends nothing and fails feature-not-implemented} \
    {*}$mam_common \
    -body {
        lassign [mam_ids_query room@muc.example.com {urn:xmpp:mam:2}] asked vars
        list $asked $vars [dict get $::got error] [dict get $::got error_condition] \
            [dict get $::got messages]
    } -result {room@muc.example.com {} 1 feature-not-implemented {}}

# A page of an archive that orders one millisecond's messages as it likes
# (Openfire: `id > after ORDER BY time LIMIT max`): $rows is {id stamp ...}
# in the page's order. Answers {first last complete} as the caller has it.
proc mam_page {rows complete args} {
    c configure -jid user@test.example.com/res
    set ::got NEVER
    c mam query -to room@muc.example.com {*}$args -command {apply {{r} { set ::got $r }}}
    set req [lindex [c.conn get_written] end]
    set qid [xsearch $req query -ns urn:xmpp:mam:2 -get @queryid]
    foreach {id stamp} $rows {
        c.conn feed [j message -from room@muc.example.com {
            j result -ns urn:xmpp:mam:2 -queryid $qid -id $id {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2026-12-24T06:09:$stamp
                }
            }
        }]
    }
    c.conn feed [j iq -type result -from room@muc.example.com -id [xsearch $req -get @id] {
        j fin -ns urn:xmpp:mam:2 -complete $complete {
            j set -ns http://jabber.org/protocol/rsm {
                j first -body [lindex $rows 0]
                j last -body [lindex $rows end-1]
            }
        }
    }]
    list [dict get $::got first] [dict get $::got last] [dict get $::got complete]
}

test mam-page-of-milliseconds-goes-on-from-inside \
    {an archive that stamps milliseconds is paged on from a message a second from the page's edge, not from the edge, whose millisecond may hold one left out: `last` forwards, `first` backwards} \
    {*}$mam_common -body {
        set rows {1 01.000Z 2 02.500Z 3 03.500Z 4 05.100Z 6 05.101Z}
        list [mam_page $rows false -max 5] [mam_page $rows false -max 5 -before ""]
    } -result {{1 3 0} {2 6 0}}

# A host's own query (backend hands the module its -acc) over such an archive,
# paged as 1.4 let it: each page goes on after the `last` it was told.
test mam-query-of-a-host-has-the-archives-own-edges \
    {`mam query` answers the page as the archive sent it, first, last, complete and order, where it stamps milliseconds too: a host paging with after=last reads each message once, in as many pages as 1.4 took} \
    {*}$mam_common -body {
        set archive {1 01.000Z 2 02.500Z 3 03.500Z 4 05.100Z 5 05.100Z}
        set after ""
        set pages {}
        while {[llength $pages] < 9} {
            set left [lrange $archive [expr {$after eq "" ? 0 : 2 * $after}] end]
            set rows [lrange $left 0 3]
            lassign [mam_page $rows [expr {[llength $left] <= 4}] -acc user@test.example.com -max 2 \
                {*}[if {$after ne ""} {list -after $after}]] first last complete
            lappend pages $first-$last
            if {$complete} break
            set after $last
        }
        list $pages [mam_page {1 05.001Z 2 05.001Z 3 05.001Z} false -acc user@test.example.com -max 3] \
            [mam_page {2 05.001Z 1 05.001Z 3 07.001Z} true -acc user@test.example.com -max 3 -before ""] \
            [lmap m [dict get $::got messages] { xsearch $m -get @id }]
    } -result {{1-2 3-4 5-5} {1 3 0} {2 3 1} {2 1 3}}

test mam-page-of-a-burst-goes-on-from-its-middle \
    {of a page written within one second the middle is gone on from, or the nearest of another millisecond} \
    {*}$mam_common -body {
        list [mam_page {1 05.001Z 2 05.001Z 3 05.004Z 4 05.007Z 6 05.007Z} false -max 5] \
            [mam_page {1 05.001Z 2 05.009Z 3 05.012Z 4 05.012Z 6 05.012Z} false -max 6]
    } -result {{1 3 0} {1 2 0}}

test mam-page-of-one-millisecond-is-asked-again-longer \
    {a full page more than half of which one millisecond stamps is asked again twice as long, and the caller hears the longer one alone} \
    {*}$mam_common -body {
        c.conn clear
        set first [catch {mam_page {1 05.003Z 2 05.003Z 4 05.003Z} false -max 3} err]
        set req [lindex [c.conn get_written] end]
        set qid [xsearch $req query -ns urn:xmpp:mam:2 -get @queryid]
        set max [xsearch $req query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm max -get body]
        foreach {id stamp} {1 05.003Z 2 05.003Z 3 05.003Z 4 05.003Z 5 05.900Z} {
            c.conn feed [j message -from room@muc.example.com {
                j result -ns urn:xmpp:mam:2 -queryid $qid -id $id {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp 2026-12-24T06:09:$stamp
                    }
                }
            }]
        }
        c.conn feed [j iq -type result -from room@muc.example.com -id [xsearch $req -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm { j first -body 1; j last -body 5 }
            }
        }]
        list $first $max [dict get $::got complete] [llength [dict get $::got messages]]
    } -result {1 6 1 5}

test mam-page-puts-the-messages-of-a-millisecond-in-order \
    {the messages one millisecond's stamp ties come to the caller in the order of their numbers, the cursor taken from that order} \
    {*}$mam_common -body {
        list [mam_page {1 01.001Z 12 05.002Z 9 05.002Z 10 05.002Z 13 05.013Z} false -max 6] \
            [lmap m [dict get $::got messages] { xsearch $m -get @id }]
    } -result {{1 10 0} {1 9 10 12 13}}

test mam-full-page-of-milliseconds-is-not-complete \
    {a full page an archive of milliseconds calls complete is gone on from once more, as `complete` counts only the ids after its last; one with room to spare is complete} \
    {*}$mam_common -body {
        list [mam_page {1 01.000Z 2 03.003Z 4 05.003Z} true -max 3] \
            [mam_page {1 01.000Z 2 03.003Z 4 05.003Z} true -max 4]
    } -result {{1 2 0} {1 2 1}}

test mam-page-of-any-other-archive-is-as-it-came \
    {pages stamped in microseconds or whole seconds, of one message, or found by a search keep their edges} \
    {*}$mam_common -body {
        list [mam_page {1 01.000001Z 2 03.003000Z 4 05.003002Z} true -max 3] \
            [mam_page {1 01Z 2 03Z 4 05Z} true -max 3] \
            [mam_page {4 05.003Z} true -max 1] \
            [mam_page {1 01.000Z 2 03.003Z 4 05.003Z} true -max 3 -fulltext x -field-var withtext]
    } -result {{1 4 1} {1 4 1} {4 4 1} {1 4 1}}

# The RSM cursor of the last query sent, as {before|after ID}.
proc mam_cursor {} {
    set rsm [lindex [xsearch [lindex [c.conn get_written] end] query -ns urn:xmpp:mam:2 \
        set -ns http://jabber.org/protocol/rsm] 0]
    foreach dir {before after} {
        if {[set id [xsearch $rsm $dir -get body]] ne ""} { return [list $dir $id] }
    }
}

test mam-an-archive-whose-ids-are-its-stamps-is-asked-from-one-beyond \
    {of an archive whose id is the microsecond of the message (ejabberd) the next page is asked from the microsecond beyond its cursor, either way, so a second message of that microsecond is brought; the message beside a named one, and a host's own query, are asked by the id itself; so is an archive whose ids are only numbers} \
    {*}$mam_common -body {
        set us [ParseTimestamp 2026-12-24T06:09:05.000123Z]
        mam_page [list 7 01.000001Z 1234567890123456 05.000123Z] false -max 2
        c mam query -to room@muc.example.com -max 5 -before 1234567890123456
        set other [mam_cursor]
        c configure -jid user@test.example.com/res
        c mam query -with a@example.com -max 5 -before $us
        set unknown [mam_cursor]
        mam_page [list $us 05.000123Z] false -max 2
        c mam query -to room@muc.example.com -max 5 -before $us
        set older [mam_cursor]
        c mam query -to room@muc.example.com -max 5 -after $us
        set newer [mam_cursor]
        c mam query -to room@muc.example.com -max 1 -before $us
        set beside [mam_cursor]
        c mam query -acc user@test.example.com -to room@muc.example.com -max 5 -before $us
        list $other [expr {$unknown eq [list before $us]}] \
            [expr {[lindex $older 1] - $us}] [expr {[lindex $newer 1] - $us}] \
            [expr {[lindex $beside 1] - $us}] [expr {[lindex [mam_cursor] 1] - $us}]
    } -result {{before 1234567890123456} 1 1 -1 0 0}

test mam-an-archive-that-refuses-such-a-cursor-is-asked-by-the-id \
    {an archive that answers item-not-found to the cursor beyond is asked the page again by the id it gave, and so from then on; its caller hears the second answer alone} \
    {*}$mam_common -body {
        set us [ParseTimestamp 2026-12-24T06:09:05.000123Z]
        mam_page [list $us 05.000123Z] false -max 2
        set ::got {}
        c mam query -to room@muc.example.com -max 5 -before $us -command {apply {{r} { lappend ::got [dict getdef $r error 0] }}}
        set req [lindex [c.conn get_written] end]
        set moved [expr {[lindex [mam_cursor] 1] - $us}]
        c.conn feed [j iq -type error -from room@muc.example.com -id [xsearch $req -get @id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set again [expr {[lindex [mam_cursor] 1] - $us}]
        set early $::got
        c.conn feed [j iq -type result -from room@muc.example.com -id [xsearch [lindex [c.conn get_written] end] -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
        c mam query -to room@muc.example.com -max 5 -before $us
        list $moved $again $early $::got [expr {[lindex [mam_cursor] 1] - $us}]
    } -result {1 0 {} 0 0}

cleanupTests
