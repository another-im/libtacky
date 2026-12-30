# Unit tests for tacky_message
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

set msg_common [tacky_env -mock conn -account $acc]

# Helper: build a message dict
proc msg_msg {args} {
    set defaults {
        timestamp 1000000 chat_jid alice@example.com
        from_jid alice@example.com/phone body hello
        server_id "" own_id "" raw_xml ""
    }
    return [dict merge $defaults $args]
}

# Helper: store messages directly via the message module's messagestore
proc msg_store {msgs} {
    $::_client message messagestore store $msgs
}

# Helper: unwrap {messages bounded} from get
proc msg_store_latest {jid args} {
    dict get [$::_client message messagestore get latest $jid {*}$args] messages
}

# Helper: the last stored row whose columns equal every pair in $match (a dict
# of column -> value), as a plain column dict ({} if none).
proc msg_row {match} {
    set found {}
    foreach row [$::_client message messagestore rows] {
        set ok 1
        dict for {col val} $match {
            if {[dict get $row $col] ne $val} { set ok 0; break }
        }
        if {$ok} { set found $row }
    }
    return $found
}

# Helper: call history and collect result via -command
proc msg_history {args} {
    set ::_msg_hist_result {}
    tacky message history -acc $::acc {*}$args \
        -command [list apply {{result} { set ::_msg_hist_result $result }}]
    set ::_msg_hist_result
}

# Helper: build a MAM <result> node wrapping a message
# body "" is a bodyless message (a receipt, say); empty_body 1 an empty <body/>.
proc mam_result {args} {
    set defaults {id sid1 queryid "" from alice@example.com to "" body hello stamp 2024-01-01T00:00:00Z origin_id "" type "" empty_body 0}
    set opts [dict merge $defaults $args]
    set oid [dict get $opts origin_id]
    set qid [dict get $opts queryid]
    set rid [dict get $opts id]
    set toJid [dict get $opts to]
    set msgType [dict get $opts type]
    set msgAttrs [list -from [dict get $opts from]]
    if {$toJid ne ""} {
        lappend msgAttrs -to $toJid
    }
    if {$msgType ne ""} {
        lappend msgAttrs -type $msgType
    }
    if {$oid ne ""} {
        lappend msgAttrs -id $oid
    }
    j result -ns urn:xmpp:mam:2 -id $rid -queryid $qid {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [dict get $opts stamp]
            j message {*}$msgAttrs {
                if {[dict get $opts body] ne "" || [dict get $opts empty_body]} {
                    j body -body [dict get $opts body]
                }
            }
        }
    }
}

# A MAM <result/> carrying a ready-made <message/> node.
proc mam_result_with {id stamp msgNode} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j #as-is $msgNode
        }
    }
}

# Helper: a catch-up run, on the wire, whose forward walk brings the rows of
# $mamResult (helpers.tcl tacky_catchup_run).
proc msg_catchup {mamResult} { tacky_catchup_run $mamResult }

# Helper: how many rows the store holds, the anchor's aside.
proc msg_rows_beside_anchor {} {
    llength [lmap r [$::_client message messagestore rows] {
        if {[dict get $r chat_jid] eq "anchor@example.com"} continue
        set r
    }]
}

# Helper: the latest query of the account's own archive (no `to`).
proc msg_last_account_query {} { tacky_account_query }

# Helper: where the next connect's run starts, {PEEK_START WALK_AFTER}: the
# link drops; the next session's peek starts AnchorMarginUs before its
# anchor (the frontier a walk left, or the store's newest row once a
# complete walk has cleared it), finds nothing new, and the walk's <after/>
# is the id it walks on from. The walk is left unanswered.
proc msg_next_walk_after {} {
    $::_client conn fire_interrupted "connection reset"
    msg_ready
    set iq [msg_last_account_query]
    set start ""
    if {[mam_iq_has_rsm $iq before]} {
        set start [mam_iq_field $iq start]
        msg_mam_finish $iq {} false
        set iq [msg_last_account_query]
    }
    list $start [mam_iq_rsm $iq after]
}

# Helper: extract the MAM queryid from the last written IQ
proc mam_queryid {} {
    set written [$::_client conn get_written]
    set iqStanza [lindex $written end]
    xsearch $iqStanza query -ns urn:xmpp:mam:2 -get @queryid
}

# Helper: trigger OnReady (sets bound-jid, fires ready)
proc msg_ready {} {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
}

# Helper: find the MAM IQ among written stanzas (multiple modules write IQs on ready)
proc mam_catchup_iq {} {
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""} {
            return $stanza
        }
    }
    return ""
}

# Helper: the MAM query IQ addressed to $toJid. Room archives are queried
# with the room as `to`, so several queries can be outstanding at once and
# picking by position isn't safe.
proc mam_iq_to {toJid} {
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""
            && [xsearch $stanza -get @to] eq $toJid} {
            return $stanza
        }
    }
    return ""
}

# Helper: simulate a room join - send it, then feed back the self-presence
# that makes muc emit <Joined>.
proc msg_muc_join {room nick} {
    $::_client muc join -jid $room -nick $nick
    $::_client conn feed [j presence -from $room/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

# The room just joined says what it is: the first line to a room not seen
# before waits for that (muc LineGate).
proc msg_muc_there {room} {
    set q ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $room
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $st query -get @node] eq ""} { set q $st }
    }
    $::_client conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            j feature -var http://jabber.org/protocol/muc
            j feature -var urn:xmpp:mam:2
        }
    }]
}

# Helper: complete a catchup by feeding MAM results + fin IQ
proc msg_catchup_finish {results {complete true}} {
    msg_mam_finish [mam_catchup_iq] $results $complete
}

# Helper: how many MAM queries have gone out.
proc msg_mam_query_count {} {
    set n 0
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""} { incr n }
    }
    return $n
}

# Helper: the most recently written MAM query IQ - the continuation a paging
# run just asked for, where mam_catchup_iq keeps returning the first one.
proc msg_last_mam_iq {} {
    tacky_mam_last
}

# Helper: answer the catchup query, then end the run by giving its
# continuation an empty page. The archive has nothing more to hand over but
# never claims the start, which is how a run stops short of it.
proc msg_catchup_finish_short {results} {
    msg_catchup_finish $results false
    msg_mam_finish [msg_last_mam_iq] {} false
}

# Helper: answer a MAM query IQ with a stanza error of $condition.
proc msg_mam_fail {iqStanza condition} {
    tacky_mam_fail $iqStanza $condition cancel
}

# Helper: end the account run under way short of now -- its latest page
# errors, and so does the one retry; the peek's error before them starts
# the walk, so each error is answered until no query follows it.
proc msg_catchup_stop_short {} {
    tacky_mam_until_quiet msg_last_mam_iq {apply {{iq} { tacky_mam_fail $iq remote-server-timeout cancel }}}
}

# Helper: answer the peek (the newest page a run with an anchor asks for
# first, the latest query right after the ready) with nothing, short of
# the archive's start: the walk from the anchor follows.
proc msg_peek_empty {} {
    msg_mam_finish [msg_last_mam_iq] {} false
}

# Helper: the RSM cursor of a MAM query IQ (`after` or `before`), "" if none.
proc mam_iq_rsm {iq which} {
    xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm $which -get body
}

# Helper: whether a MAM query IQ carries an RSM element at all of $which.
proc mam_iq_has_rsm {iq which} {
    expr {[xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm $which] ne ""}
}

# Helper: a data-form field's value in a MAM query IQ, "" if absent.
proc mam_iq_field {iq var} {
    set qnode [lindex [xsearch $iq query -ns urn:xmpp:mam:2] 0]
    foreach f [xsearch $qnode x field] {
        if {[xsearch $f -get @var] eq $var} {
            return [xsearch $f value -get body]
        }
    }
    return ""
}

# Helper: trigger OnReady for a resumed stream (client publishes <Resumed>).
proc msg_ready_resumed {} {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 1
}

# Helper: how many message stanzas have been written, ignoring the IQ traffic
# a catchup run generates on its own.
proc msg_written_messages {} {
    set n 0
    foreach stanza [$::_client conn get_written] {
        if {[dict get $stanza tag] eq "message"} { incr n }
    }
    return $n
}

# Helper: feed MAM results + fin for one specific query IQ. A room query is
# addressed to the room, so both its results and its fin must come back from
# the room - mam drops mismatched results, and iq keys responses on from+id.
proc msg_mam_finish {iqStanza results {complete true}} {
    tacky_mam_answer $iqStanza $results $complete
}

# Helper: number of MAM query IQs written so far (the fill loop issues one
# per page, so this counts how many archive pages were requested).
proc mam_iq_count {} {
    set n 0
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""} { incr n }
    }
    return $n
}

# Helper: respond to the most recently written MAM query IQ. `specs` is a
# list of dicts, each passed to `mam_result` (with the live queryid filled
# in) to build a <result>; then a <fin> closes the page. RSM first/last
# default to the edge result ids; override via -first/-last for a page with
# no results (so the fill loop still has a cursor to advance from).
proc msg_mam_respond {specs args} {
    set opts [dict merge {-complete true -first "" -last ""} $args]
    set iqStanza ""
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""} { set iqStanza $stanza }
    }
    set iqId [dict get $iqStanza attrs id]
    set qid [xsearch $iqStanza query -ns urn:xmpp:mam:2 -get @queryid]
    set ids {}
    foreach spec $specs {
        set rn [mam_result {*}[dict merge $spec [list queryid $qid]]]
        lappend ids [xsearch $rn -get @id]
        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is $rn
        }]
    }
    set first [dict get $opts -first]
    set last [dict get $opts -last]
    if {$first eq "" && [llength $ids] > 0} {
        set first [lindex $ids 0]
        set last [lindex $ids end]
    }
    $::_client iq feed [j iq -type result -id $iqId {
        j fin -ns urn:xmpp:mam:2 -complete [dict get $opts -complete] {
            j set -ns http://jabber.org/protocol/rsm {
                if {$first ne ""} {
                    j first -body $first
                    j last -body $last
                }
            }
        }
    }]
}

# Helper: prime MAM fulltext field cache (avoids form_fields discovery IQ in search tests)
proc msg_prime_search {{chatJid alice@example.com}} {
    if {[regexp {(.*)\?join$} $chatJid -> mucjid]} {
        $::_client mam discover_fields -to $mucjid
    } else {
        $::_client mam discover_fields
    }
    set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
    $::_client iq feed [j iq -type result -id $iqId {
        j query -ns urn:xmpp:mam:2 {
            j x -ns jabber:x:data -type form {
                j field -var FORM_TYPE -type hidden {
                    j value -body urn:xmpp:mam:2
                }
                j field -var with
                j field -var start
                j field -var end
                j field -var withtext
            }
        }
    }]
}

# Helper: prime the field cache with an archive that advertises no fulltext
# field - the common case, since few servers implement one.
proc msg_prime_search_unsupported {} {
    $::_client mam discover_fields
    set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
    $::_client iq feed [j iq -type result -id $iqId {
        j query -ns urn:xmpp:mam:2 {
            j x -ns jabber:x:data -type form {
                j field -var FORM_TYPE -type hidden {
                    j value -body urn:xmpp:mam:2
                }
                j field -var with
                j field -var start
                j field -var end
            }
        }
    }]
    # No field named: the archive's disco#info is asked (XEP-0431), and it
    # advertises nothing of the kind.
    set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
    $::_client iq feed [j iq -type result -id $iqId {
        j query -ns http://jabber.org/protocol/disco#info { j feature -var urn:xmpp:mam:2 }
    }]
}

# Helper: how many MAM query IQs have been written
proc mam_query_count {} {
    set n 0
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2 -get @queryid] ne ""} {
            incr n
        }
    }
    return $n
}

# Helper: call goto and collect result via -command
proc msg_goto {args} {
    set ::_msg_goto_result {}
    tacky message goto -acc $::acc {*}$args \
        -command [list apply {{result} { set ::_msg_goto_result $result }}]
    set ::_msg_goto_result
}

# Helper: call search and collect result via -command
proc msg_search {args} {
    set ::_msg_search_result {}
    tacky message search -acc $::acc {*}$args \
        -command [list apply {{result} { set ::_msg_search_result $result }}]
    set ::_msg_search_result
}

# =============================================================================
# ParseResultNode
# =============================================================================

test message-parseresultnode-basic {ParseResultNode extracts all fields} \
    {*}$msg_common \
    -body {
        set rn [mam_result id sid42 from juliet@capulet.li/phone \
                    body "hello romeo" stamp 2024-06-15T12:30:00Z origin_id oid99]
        set msg [dict get [$::_client message ParseResultNode $rn juliet@capulet.li] msg]
        list [dict get $msg server_id] \
             [dict get $msg from_jid] \
             [dict get $msg body] \
             [dict get $msg own_id] \
             [dict get $msg chat_jid] \
             [expr {[dict get $msg timestamp] > 0}]
    } -result {sid42 juliet@capulet.li {hello romeo} {} juliet@capulet.li 1}

test message-parseresultnode-keeps-muc-resource {ParseResultNode keeps resource on MUC chats (resource is the nick)} \
    {*}$msg_common \
    -body {
        set rn [mam_result id sid7 from room@muc.example.com/alice \
                    body "hi all" stamp 2024-06-15T12:30:00Z]
        set msg [dict get [$::_client message ParseResultNode $rn room@muc.example.com?join] msg]
        dict get $msg from_jid
    } -result {room@muc.example.com/alice}

test message-parseresultnode-keeps-muc-pm-resource {ParseResultNode keeps resource on MUC PM chats} \
    {*}$msg_common \
    -body {
        set rn [mam_result id sid8 from room@muc.example.com/alice \
                    body "psst" stamp 2024-06-15T12:30:00Z]
        set msg [dict get [$::_client message ParseResultNode $rn room@muc.example.com/alice] msg]
        dict get $msg from_jid
    } -result {room@muc.example.com/alice}

test message-parseresultnode-1to1-captures-from-resource {1:1 from_resource captures the sending client tag} \
    {*}$msg_common \
    -body {
        set rn [mam_result id sid9 from juliet@capulet.li/phone \
                    body "hi" stamp 2024-06-15T12:30:00Z]
        set msg [dict get [$::_client message ParseResultNode $rn juliet@capulet.li] msg]
        dict get $msg from_resource
    } -result {phone}

test message-parseresultnode-muc-empty-from-resource {MUC from_resource is empty (nick already lives in from_jid)} \
    {*}$msg_common \
    -body {
        set rn [mam_result id sid10 from room@muc.example.com/alice \
                    body "hi" stamp 2024-06-15T12:30:00Z]
        set msg [dict get [$::_client message ParseResultNode $rn room@muc.example.com?join] msg]
        dict get $msg from_resource
    } -result {}

# =============================================================================
# Live message receiving
# =============================================================================

test message-live-fields {stored live message has correct fields} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -id orig7 -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id srv42 -by user@test.example.com
        }]
        set msg [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $msg chat_jid] \
             [dict get $msg from_jid] \
             [dict get $msg content body] \
             [dict get $msg server_id] \
             [dict get $msg own_id] \
             [expr {[dict get $msg timestamp] > 0}] \
             [expr {[dict get $msg raw_xml] ne ""}]
    } -result {alice@example.com alice@example.com hi srv42 {} 1 1}

# A stamp a minute old, as the server writes one on a queued stanza.
proc msg_recent_stamp {{ago 60}} {
    clock format [expr {[tacky::clock seconds] - $ago}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC
}

# The device's record of when it was last active on the account, as the
# next fresh session reads it for the offline floor (message/activity).
proc msg_stored_activity {} {
    [$::_client store] module_get_text [$::_client account_id] message activity
}

test message-live-delayed-uses-stamp {an offline message the server stamped right after we came online keeps the server's stamp} \
    {*}$msg_common \
    -body {
        # The device's first session: the floor is 30 days back, and an
        # hour-old stamp of the flush is well inside it.
        msg_ready
        set stamp [msg_recent_stamp 3600]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "offline msg"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
        }]
        set msg [lindex [msg_store_latest alice@example.com] 0]
        expr {[dict get $msg timestamp] == [ParseTimestamp $stamp]}
    } -result {1}

test message-live-unparseable-stamp-uses-arrival \
    {a delay stamp we cannot parse falls back to arrival time} \
    {*}$msg_common \
    -body {
        set before [clock microseconds]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "bad stamp"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp 9999999999999-13-45T99:99:99Z
        }]
        set msg [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $msg content body] \
             [expr {[dict get $msg timestamp] >= $before}]
    } -result {{bad stamp} 1}

test message-live-stamp-in-other-digits-uses-arrival \
    {a delay stamp written in Arabic-Indic or fullwidth digits (Unicode digits, not XEP-0082's 0-9) is no stamp: the message is stored at its arrival, nothing throws} \
    {*}$msg_common \
    -body {
        set before [clock microseconds]
        set out {}
        foreach {n stamp} [list 1 "\u0662\u0660\u0662\u0664-01-01T10:00:00Z" \
                2 "2024-01-01T10:00:00.\u0661\u0662Z" \
                3 "\uff12\uff10\uff12\uff14-01-01T10:00:00+01:00"] {
            $::_client conn feed [j message -type chat -from alice@example.com/phone -id d$n {
                j body -body "stamp $n"
                j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
            }]
        }
        foreach msg [lsort -command {apply {{a b} {string compare [dict get $a content body] [dict get $b content body]}}} \
                [msg_store_latest alice@example.com]] {
            lappend out [dict get $msg content body] [expr {[dict get $msg timestamp] >= $before}]
        }
        lappend out [ParseTimestamp "\u0662\u0660\u0662\u0664-01-01T10:00:00Z"]
    } -result {{stamp 1} 1 {stamp 2} 1 {stamp 3} 1 {}}

test message-live-sender-stamp-in-the-future-uses-arrival \
    {a stamp of 2099 the sender wrote itself is not the row time, so it cannot pin the chat} \
    {*}$msg_common \
    -body {
        set before [clock microseconds]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "from the future"
            j delay -ns urn:xmpp:delay -from alice@example.com/phone -stamp 2099-01-01T00:00:00Z
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "no from"
            j delay -ns urn:xmpp:delay -stamp 2099-01-01T00:00:00Z
        }]
        set after [clock microseconds]
        lmap m [msg_store_latest alice@example.com] {
            list [dict get $m content body] \
                [expr {[dict get $m timestamp] >= $before && [dict get $m timestamp] <= $after}]
        }
    } -result {{{from the future} 1} {{no from} 1}}

test message-live-sender-stamp-in-1970-uses-arrival \
    {a stamp of 1970 from a stranger's own delay does not bury the message} \
    {*}$msg_common \
    -body {
        set before [clock microseconds]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "old"
            j delay -ns urn:xmpp:delay -from example.com -stamp 1970-01-02T00:00:00Z
        }]
        set msg [lindex [msg_store_latest alice@example.com] 0]
        expr {[dict get $msg timestamp] >= $before}
    } -result {1}

test message-live-server-stamp-in-the-future-is-clamped-to-now \
    {even our own server's stamp is never later than the arrival} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "skewed"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp 2099-01-01T00:00:00Z
        }]
        set after [clock microseconds]
        set msg [lindex [msg_store_latest alice@example.com] 0]
        expr {[dict get $msg timestamp] <= $after}
    } -result {1}

test message-live-room-stamp-honoured-occupant-stamp-not \
    {a room's history stamp is the row time, a stamp an occupant wrote is not} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com me
        set before [clock microseconds]
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j body -body "history"
            j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp 2024-01-01T10:00:00Z
        }]
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/bob {
            j body -body "forged"
            j delay -ns urn:xmpp:delay -from bob@example.com -stamp 2024-01-01T11:00:00Z
        }]
        set rows [msg_store_latest room@muc.example.com?join]
        lmap m $rows {
            list [dict get $m content body] \
                [expr {[dict get $m timestamp] == [ParseTimestamp 2024-01-01T10:00:00Z]
                       ? "stamp" : ([dict get $m timestamp] >= $before ? "arrival" : "?")}]
        }
    } -result {{history stamp} {forged arrival}}

test message-live-forged-server-delay-outside-the-offline-window-uses-arrival \
    {a 1:1 peer writing our server's domain in its own <delay/> does not backdate its message} \
    {*}$msg_common \
    -body {
        # No fresh session, so no offline flush: the stamp is the peer's.
        set before [clock microseconds]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "backdated"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp 1970-01-02T00:00:00Z
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}
    } -result {1}

test message-live-forged-server-delay-after-the-offline-flush-uses-arrival \
    {once a live message has arrived the offline flush is over, and a server-looking stamp after it is the peer's} \
    {*}$msg_common \
    -body {
        msg_ready
        $::_client conn feed [j message -type chat -id live1 -from bob@example.com/pc {
            j body -body "live"
        }]
        set before [clock microseconds]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "backdated"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp 1970-01-02T00:00:00Z
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}
    } -result {1}

test message-live-offline-window-closes-by-itself \
    {the offline window ends on its timer, after which a server-looking stamp is the peer's} \
    {*}$msg_common \
    -body {
        tacky::clock freeze
        msg_ready
        tacky::clock advance $::tacky_message::OfflineWindowMs
        set before [tacky::clock microseconds]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "late"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp]
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}
    } -result {1}

test message-live-forged-server-delay-inside-the-offline-window-is-floored \
    {a forged server delay inside the offline window is floored at the previous session's last activity} \
    {*}$msg_common \
    -body {
        # A session with traffic, a drop, a fresh session: the flush that
        # follows holds nothing from before the drop. Two hours ago is
        # inside the 15 s window and well before that, so the stamp is the
        # peer's, and the row is new at its arrival.
        msg_ready
        $::_client conn feed [j message -type chat -id l0 -from bob@example.com/pc { j body -body live }]
        $::_client conn fire_disconnect gone
        msg_ready
        set before [clock microseconds]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "backdated"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp 7200]
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}
    } -result {1}

test message-live-offline-flush-stamp-after-the-floor-is-kept \
    {a genuine offline flush stamp after the floor is kept} \
    {*}$msg_common \
    -body {
        # The same reconnect; a stamp a minute old is after the previous
        # session's last activity (less the clock skew allowed), so it is
        # the flush's and the row time.
        msg_ready
        $::_client conn feed [j message -type chat -id l0 -from bob@example.com/pc { j body -body live }]
        $::_client conn fire_disconnect gone
        msg_ready
        set stamp [msg_recent_stamp]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "stored while we were away"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] == [ParseTimestamp $stamp]}
    } -result {1}

test message-live-offline-floor-is-stored-across-sessions \
    {the floor is stored across sessions} \
    {*}$msg_common \
    -body {
        # A previous run left its last activity in the store a day ago (the
        # row a run writes, not anything this client remembers); the fresh
        # session reads it back as its floor, refuses a stamp from two days
        # ago and keeps one from an hour ago. The drop then writes the
        # floor the next session will read.
        set dayAgo [expr {[clock microseconds] - 86400 * 1000000}]
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$::_client account_id] message activity $dayAgo]]
        msg_ready
        set before [clock microseconds]
        $::_client conn feed [j message -type chat -id f1 -from alice@example.com/phone {
            j body -body "backdated"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp [expr {2 * 86400}]]
        }]
        # The refused stamp made that message live, which ended the window;
        # the genuine one is tried on a session of its own.
        set forged [expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}]
        $::_client conn fire_disconnect gone
        set stored [msg_stored_activity]
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$::_client account_id] message activity $dayAgo]]
        msg_ready
        set stamp [msg_recent_stamp 3600]
        $::_client conn feed [j message -type chat -id f2 -from alice@example.com/phone {
            j body -body "stored while we were away"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
        }]
        set genuine [expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] == [ParseTimestamp $stamp]}]
        list $forged $genuine [expr {$stored >= $before}]
    } -result {1 1 1}

# The backdating bound of the offline and resume windows (HeardFloorUs,
# since 1.3.0): what the server held for us came after the previous stream
# was last heard (module_state message/link_heard, which the drop stores),
# so a stamp naming our server from more than BackdateMarginUs before it,
# once moved onto our clock by the server offset, is a peer's. A fresh session over a stored moment
# $heardAgo seconds back and a server offset (or none), and one flushed
# message stamped $stampAgo seconds back: 1 when its stamp is the row time.
proc msg_heard_floor_case {heardAgo offsetUs stampAgo} {
    set ops [list [::tacky::core::storage::op_module_put_text [$::_client account_id] \
        message link_heard [expr {[clock microseconds] - $heardAgo * 1000000}]]]
    if {$offsetUs ne ""} {
        lappend ops [::tacky::core::storage::op_module_put_text [$::_client account_id] \
            message server_offset $offsetUs]
    }
    [$::_client store] commit $ops
    msg_ready
    set stamp [msg_recent_stamp $stampAgo]
    $::_client conn feed [j message -type chat -id hf1 -from alice@example.com/phone {
        j body -body "flushed"
        j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
    }]
    # The row time is the stamp moved onto our clock by the offset ("One
    # clock", since 1.2.23): the server's stamp less the server's lead.
    set off [expr {$offsetUs eq "" ? 0 : $offsetUs}]
    expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] == [ParseTimestamp $stamp] - $off}
}

test message-live-offline-stamp-before-the-link-was-last-heard-is-the-peers \
    {in the offline window a server-looking stamp from more than a minute before the previous stream was last heard is a peer's backdating, though the activity floor (a first session: 30 days) would let it through} \
    {*}$msg_common \
    -body { msg_heard_floor_case 600 0 720 } -result 0

test message-live-offline-stamp-after-the-link-was-last-heard-is-kept \
    {a flushed stamp after the previous stream was last heard (less the minute) is the row time} \
    {*}$msg_common \
    -body { msg_heard_floor_case 600 0 630 } -result 1

test message-live-offline-heard-floor-weighs-the-stamp-on-our-clock \
    {the stamp is moved onto our clock by the server offset before the bound weighs it: a server five minutes behind, a stamp twelve minutes back on its clock is seven minutes back on ours, within the bound, and the row time is that} \
    {*}$msg_common \
    -body { msg_heard_floor_case 600 -300000000 720 } -result 1

test message-live-offline-heard-floor-with-no-offset-takes-the-skew \
    {with no server offset learnt the bound is the five minutes' skew instead of the minute: a stamp four minutes before the moment is kept} \
    {*}$msg_common \
    -body { msg_heard_floor_case 600 "" 840 } -result 1

test message-live-offline-heard-floor-with-no-offset-still-bounds \
    {with no server offset learnt a stamp six minutes before the moment is still a peer's} \
    {*}$msg_common \
    -body { msg_heard_floor_case 600 "" 960 } -result 0

test message-live-resumed-stamp-before-the-link-was-last-heard-is-the-peers \
    {in the resume window a stamp from more than a minute before the dropped stream was last heard is a peer's, though the drop's own floor (less five minutes' skew) would keep it; one after is the queue's} \
    {*}$msg_common \
    -body {
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$::_client account_id] message server_offset 0]]
        msg_ready
        $::_client conn set_heard [expr {[clock milliseconds] - 180000}] 0
        $::_client conn fire_disconnect gone
        msg_ready_resumed
        set queued [msg_recent_stamp 120]
        $::_client conn feed [j message -type chat -id hr1 -from bob@example.com/phone {
            j body -body "queued"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $queued -body Resent
        }]
        set before [clock microseconds]
        $::_client conn feed [j message -type chat -id hr2 -from alice@example.com/phone {
            j body -body "said to be queued"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp 270] -body Resent
        }]
        list [expr {[dict get [lindex [msg_store_latest bob@example.com] 0] timestamp] == [ParseTimestamp $queued]}] \
            [expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}]
    } -result {1 1}

# A PEP notification (a contact's node, its last item sent at our
# presence; here one of a node no module reads, which pubsub.tcl passes
# on) is not the contact writing: it leaves the offline window open,
# and the flush behind it keeps its stamps. Openfire sends them untyped,
# ahead of its offline store (2026-12-09, test_catchup_e2e.tcl on
# Openfire: the flush filed at its arrival, above what the archive dated
# before it).
test message-live-offline-window-outlasts-a-pep-notification \
    {a contact's PEP notification with no type, ahead of the offline flush, leaves the window open: the flushed message is filed at its server stamp} \
    {*}$msg_common \
    -body {
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$::_client account_id] message server_offset 0]]
        msg_ready
        $::_client conn feed [j message -from alice@example.com -id pep1 {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:example:unhandled:0 {
                    j item -id current { j x -ns urn:example:unhandled:0 }
                }
            }
        }]
        set stamp [msg_recent_stamp 30]
        $::_client conn feed [j message -type chat -id pf1 -from alice@example.com/phone {
            j body -body "stored while we were away"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] end] timestamp] == [ParseTimestamp $stamp]}
    } -result 1

# A stamp written to the second (Prosody's mod_smacks and mod_offline)
# stands for its whole second: what the server queued while the link was
# silent goes after what this device had read in that second, not above it
# (message/stamps.tcl withinSecond; 2026-12-09, test_catchup_e2e.tcl on Prosody).
test message-live-resumed-whole-second-stamp-goes-after-what-was-read \
    {a resumed stream's message stamped to the second, the very second a message was read live before the drop, is filed after that message and is the chat's newest} \
    {*}$msg_common \
    -body {
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$::_client account_id] message server_offset 0]]
        msg_ready
        $::_client conn feed [j message -type chat -id ws1 -from bob@example.com/phone {
            j body -body "read before the drop"
        }]
        set read [dict get [lindex [msg_store_latest bob@example.com] 0] timestamp]
        $::_client conn set_heard [clock milliseconds] 0
        $::_client conn fire_disconnect gone
        msg_ready_resumed
        set second [clock format [expr {$read / 1000000}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
        $::_client conn feed [j message -type chat -id ws2 -from bob@example.com/phone {
            j body -body "queued while silent"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $second -body Resent
        }]
        set newest [lindex [msg_store_latest bob@example.com] end]
        set ts [dict get $newest timestamp]
        list [dict get $newest content body] [expr {$ts > $read}] [expr {$ts / 1000000 == $read / 1000000}]
    } -result {{queued while silent} 1 1}

# The `start` a MAM query's form asks from, "" for none.
proc msg_mam_start {iq} {
    foreach f [xsearch $iq query -ns urn:xmpp:mam:2 x -ns jabber:x:data field] {
        if {[xsearch $f -get @var] eq "start"} { return [xsearch $f value -get body] }
    }
    return ""
}

# The RSM `after` a MAM query continues from, "" for none.
proc msg_mam_after {iq} {
    xsearch $iq query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm after -get body
}

test message-live-drop-after-a-sleep-floors-at-the-link-last-heard \
    {a drop the link noticed at a wake writes the floor where the link was last heard, not the wake; the flush the next session brings keeps its stamps} \
    {*}$msg_common \
    -body {
        # The user, 2026-10-13: "while catch-up - the dates of messages,
        # they all current". The phone slept for two hours; the link died
        # under it and the drop was noticed at the wake.
        msg_ready
        set heardMs [expr {[clock milliseconds] - 2 * 3600 * 1000}]
        $::_client conn set_heard $heardMs 1
        $::_client conn fire_disconnect gone
        set stored [msg_stored_activity]
        # The new stream proved itself; the server's flush follows, stamped
        # an hour ago -- before the wake, after the link was last heard.
        $::_client conn set_heard [clock milliseconds] 0
        msg_ready
        set stamp [msg_recent_stamp 3600]
        $::_client conn feed [j message -type chat -id f3 -from alice@example.com/phone {
            j body -body "stored while the phone slept"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
        }]
        set row [lindex [msg_store_latest alice@example.com] 0]
        list [expr {$stored == $heardMs * 1000}] \
            [expr {[dict get $row timestamp] == [ParseTimestamp $stamp]}]
    } -result {1 1}

test message-live-drop-with-no-sleep-floors-now \
    {a drop on a link that did not sleep writes the floor now, as before} \
    {*}$msg_common \
    -body {
        msg_ready
        set before [clock microseconds]
        $::_client conn set_heard [expr {[clock milliseconds] - 2 * 3600 * 1000}] 0
        $::_client conn fire_disconnect gone
        expr {[msg_stored_activity] >= $before}
    } -result 1

test message-live-resumed-after-a-sleep-keeps-the-queue-stamps \
    {the queue a stream resumed after a sleep resends is floored at the link's last moment, not the wake} \
    {*}$msg_common \
    -body {
        # The session began three days ago; the phone slept since.
        tacky::clock freeze [expr {[clock microseconds] - 3 * 86400 * 1000000}]
        msg_ready
        tacky::clock shift [expr {3 * 86400 * 1000}]
        set heardMs [expr {[tacky::clock milliseconds] - 2 * 3600 * 1000}]
        $::_client conn set_heard $heardMs 1
        $::_client conn fire_disconnect gone
        $::_client conn set_heard [tacky::clock milliseconds] 0
        msg_ready_resumed
        set stamp [msg_recent_stamp 3600]
        $::_client conn feed [j message -type chat -id q11 -from bob@example.com/phone {
            j body -body "queued while the phone slept"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
        }]
        # Older than the link's last moment less the skew: not the queue's.
        $::_client conn feed [j message -type chat -id q12 -from alice@example.com/phone {
            j body -body "three hours old, said to be queued"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp [expr {3 * 3600}]]
        }]
        set before [tacky::clock microseconds]
        list [expr {[dict get [lindex [msg_store_latest bob@example.com] 0] timestamp] == [ParseTimestamp $stamp]}] \
            [expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before - 1000000}]
    } -result {1 1}

test message-live-rows-read-at-a-wake-move-to-the-archive-stamp \
    {a message read from the kernel's buffer at a wake is stored at the wake; the next walk starts before the sleep and the archive's copy moves the row to its stamp, Removed and New told} \
    {*}$msg_common \
    -body {
        msg_ready
        # An archived row from yesterday: the anchor the next walk would
        # otherwise continue after (a server stamp inside the flush window).
        $::_client conn feed [j message -type chat -id a1 -from alice@example.com/phone {
            j body -body "yesterday"
            j stanza-id -ns urn:xmpp:sid:0 -id arch1 -by $acc
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp 86400]
        }]
        # The buffer, read at the wake: no stamp, so the wake's time.
        set wake [clock microseconds]
        $::_client conn feed [j message -type chat -id w1 -from alice@example.com/phone {
            j body -body "written while the phone slept"
            j stanza-id -ns urn:xmpp:sid:0 -id arch2 -by $acc
        }]
        set stored [dict get [msg_row {server_id arch2}] timestamp]
        set heardMs [expr {[clock milliseconds] - 2 * 3600 * 1000}]
        $::_client conn set_heard $heardMs 1
        $::_client conn fire_disconnect gone
        $::_client conn set_heard [clock milliseconds] 0
        $::_client conn clear
        set ::_moves {}
        tacky listen -tag moves message <Removed> {apply {{ev} { lappend ::_moves removed [dict get $ev -timestamp] }}}
        tacky listen -tag news message <New> {apply {{ev} {
            lappend ::_moves new [dict get [dict get $ev -message] timestamp]
        }}}
        msg_ready
        msg_peek_empty
        # The walk starts from before the link's last moment: after the
        # stored row below it (yesterday's), not after the newest row's id
        # (which is the row read at the wake), nor from a stamp of our
        # clock's, which a server behind ours filters short (RVL-TCL M1).
        set iq [msg_last_mam_iq]
        set startsBefore [expr {[msg_mam_after $iq] eq "arch1"}]
        set noAfter [expr {[msg_mam_start $iq] eq ""}]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        set stamp [msg_recent_stamp 5400]
        msg_mam_finish $iq [list \
            [mam_result id arch2 queryid $qid from alice@example.com to $acc \
                body "written while the phone slept" stamp $stamp]] true
        tacky unlisten moves
        tacky unlisten news
        set row [msg_row {server_id arch2}]
        list $startsBefore $noAfter [expr {$stored >= $wake}] \
            [expr {[dict get $row timestamp] == [ParseTimestamp $stamp]}] \
            [expr {$::_moves eq [list removed $stored new [ParseTimestamp $stamp]]}] \
            [$::_client message messagestore count "" message]
    } -result {1 1 1 1 1 2}

test message-live-the-flush-copy-moves-a-row-read-at-a-wake \
    {the server's own copy of a message read at a wake, held for us and stamped by it, moves the row to that stamp on the live path too} \
    {*}$msg_common \
    -body {
        msg_ready
        set wake [clock microseconds]
        $::_client conn feed [j message -type chat -id w2 -from alice@example.com/phone {
            j body -body "written while the phone slept"
            j stanza-id -ns urn:xmpp:sid:0 -id arch3 -by $acc
        }]
        set stored [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        $::_client conn set_heard [expr {[clock milliseconds] - 2 * 3600 * 1000}] 1
        $::_client conn fire_disconnect gone
        $::_client conn set_heard [clock milliseconds] 0
        msg_ready
        set stamp [msg_recent_stamp 3600]
        $::_client conn feed [j message -type chat -id w2 -from alice@example.com/phone {
            j body -body "written while the phone slept"
            j stanza-id -ns urn:xmpp:sid:0 -id arch3 -by $acc
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
        }]
        set row [lindex [msg_store_latest alice@example.com] 0]
        list [expr {$stored >= $wake}] [expr {[dict get $row timestamp] == [ParseTimestamp $stamp]}] \
            [llength [$::_client message messagestore rows]]
    } -result {1 1 1}

test message-live-backdated-by-its-sender-leaves-no-hole \
    {a live message our other device backdates with a <delay/> from our bare JID is filed at its stamp with no hole above it, so the chat's newest page still shows it; one our server held (a <delay/> from our domain) still gets its hole (interop #29 B7-9)} \
    {*}$msg_common \
    -body {
        msg_ready
        $::_client conn feed [j message -type chat -id b1 -from user@test.example.com/other \
                -to user@test.example.com/res {
            j body -body "backdated"
            j stanza-id -ns urn:xmpp:sid:0 -id bd1 -by $acc
            j delay -ns urn:xmpp:delay -from user@test.example.com -stamp [msg_recent_stamp 10800]
        }]
        $::_client conn feed [j message -type chat -id b2 -from user@test.example.com/other \
                -to user@test.example.com/res {
            j body -body "now"
            j stanza-id -ns urn:xmpp:sid:0 -id bd2 -by $acc
        }]
        $::_client conn feed [j message -type chat -id b3 -from alice@example.com/phone {
            j body -body "held"
            j stanza-id -ns urn:xmpp:sid:0 -id bd3 -by $acc
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp 60]
        }]
        list [lmap m [msg_history -chat user@test.example.com -limit 300] {dict get $m content body}] \
            [llength [$::_client message messagestore hole list user@test.example.com]] \
            [llength [$::_client message messagestore hole list alice@example.com]]
    } -result {{backdated now} 0 1}

test message-live-resumed-queue-keeps-our-account-stamp \
    {a peer's message the server queued while the link was down and resent on resume keeps the stamp Prosody writes with our bare JID} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_ready_resumed
        set stamp [msg_recent_stamp]
        $::_client conn feed [j message -type chat -id q1 -from alice@example.com/phone {
            j body -body "sent while we were away"
            j delay -ns urn:xmpp:delay -from user@test.example.com -stamp $stamp
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] == [ParseTimestamp $stamp]}
    } -result {1}

test message-live-resumed-queue-keeps-our-domain-stamp \
    {a peer's message resent on resume with the stamp ejabberd writes with our domain keeps it, long after the fresh session's offline flush} \
    {*}$msg_common \
    -body {
        msg_ready
        $::_client conn feed [j message -type chat -id l1 -from bob@example.com/pc { j body -body live }]
        msg_ready_resumed
        set stamp [msg_recent_stamp]
        $::_client conn feed [j message -type chat -id q2 -from alice@example.com/phone {
            j body -body "queued"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] == [ParseTimestamp $stamp]}
    } -result {1}

test message-live-resumed-stamp-before-the-session-uses-arrival \
    {a resent stamp from before the resumed session began is no queued stanza's, and the row gets the arrival time} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_ready_resumed
        set before [clock microseconds]
        $::_client conn feed [j message -type chat -id q3 -from alice@example.com/phone {
            j body -body "backdated"
            j delay -ns urn:xmpp:delay -from user@test.example.com -stamp 1970-01-02T00:00:00Z
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}
    } -result {1}

test message-live-resumed-sent-carbon-keeps-the-wrapper-stamp \
    {a send of ours from another device, queued while the link was down and resent on resume, is stamped by the delay ejabberd puts on the carbon wrapper, not by its arrival} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_ready_resumed
        set stamp [msg_recent_stamp]
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id c1 -from user@test.example.com/pc -to alice@example.com/phone {
                        j body -body "sent from the desktop"
                    }
                }
            }
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp -body Resent
        }]
        set row [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $row is_outgoing] [expr {[dict get $row timestamp] == [ParseTimestamp $stamp]}]
    } -result {1 1}

test message-live-resumed-received-carbon-keeps-the-wrapper-stamp \
    {a peer's message another device of ours received while this link was down, resent on resume as a carbon, keeps the wrapper's stamp} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_ready_resumed
        set stamp [msg_recent_stamp]
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j received -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id c2 -from alice@example.com/phone -to user@test.example.com/pc {
                        j body -body "read on the desktop first"
                    }
                }
            }
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp -body Resent
        }]
        set row [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $row is_outgoing] [expr {[dict get $row timestamp] == [ParseTimestamp $stamp]}]
    } -result {0 1}

test message-live-carbon-inner-server-looking-stamp-is-still-the-peers \
    {a server-looking delay inside the forwarded copy of a received carbon, with none on the wrapper and no window open, is the peer's own and the row gets the arrival time} \
    {*}$msg_common \
    -body {
        msg_ready
        $::_client conn feed [j message -type chat -id l0 -from bob@example.com/pc { j body -body live }]
        set before [clock microseconds]
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j received -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id c3 -from alice@example.com/phone -to user@test.example.com/pc {
                        j body -body "backdated by the peer"
                        j delay -ns urn:xmpp:delay -from test.example.com -stamp 1970-01-02T00:00:00Z
                    }
                }
            }
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}
    } -result {1}

# Audit N11: the resumed queue's stamps are bounded by the drop the resume
# ends, not only by when the session began, which after days of resumes is
# days ago.
test message-live-resumed-stamp-long-before-the-drop-uses-arrival \
    {a resent stamp after a session's start but well before the drop the resume ends gets the arrival time} \
    {*}$msg_common \
    -body {
        # The session began three days ago and has been resumed since.
        tacky::clock freeze [expr {[clock microseconds] - 3 * 86400 * 1000000}]
        msg_ready
        tacky::clock shift [expr {3 * 86400 * 1000}]
        $::_client conn fire_disconnect gone
        msg_ready_resumed
        set before [tacky::clock microseconds]
        $::_client conn feed [j message -type chat -id q10 -from bob@example.com/phone {
            j body -body "queued while we were away"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp 30]
        }]
        $::_client conn feed [j message -type chat -id q9 -from alice@example.com/phone {
            j body -body "two days old, said to be queued"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp [expr {2 * 86400}]]
        }]
        list [expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}] \
            [expr {[dict get [lindex [msg_store_latest bob@example.com] 0] timestamp] < $before}]
    } -result {1 1}

test message-live-resume-window-ends-with-the-first-live-message \
    {once a message with no server stamp arrives after a resume the queue is over, and a server-looking stamp after it is the peer's} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_ready_resumed
        $::_client conn feed [j message -type chat -id l2 -from bob@example.com/pc { j body -body live }]
        set before [clock microseconds]
        $::_client conn feed [j message -type chat -id q4 -from alice@example.com/phone {
            j body -body "late"
            j delay -ns urn:xmpp:delay -from user@test.example.com -stamp [msg_recent_stamp]
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}
    } -result {1}

# The replay a resumed stream brings can put thousands of presences ahead of
# the queued messages, and working through them takes longer than
# OfflineWindowMs: the windows end on quiet, not on how long they have been
# open. Helpers, on a frozen clock (tacky::clock): a presence as the replay
# resends it, and a replay of such presences one each STEP ms for MS ms,
# the clock moving on between them.
proc msg_replayed_presence {n} {
    $::_client conn feed [j presence -from contact$n@telegram.example.com/tg {
        j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp 30] -body Resent
    }]
}
proc msg_replay_for {ms {step 1000}} {
    for {set t 0} {$t < $ms} {incr t $step} {
        msg_replayed_presence [expr {$t / $step}]
        tacky::clock advance $step
    }
}

test message-live-resumed-queue-behind-a-long-replay-keeps-its-stamps \
    {messages resent on resume behind more than OfflineWindowMs of replayed presences keep their stamps, and a stamp from before the drop is still the peer's} \
    {*}$msg_common \
    -body {
        tacky::clock freeze
        msg_ready
        $::_client conn fire_disconnect gone
        msg_ready_resumed
        msg_replay_for 20000
        set stamp [msg_recent_stamp 30]
        $::_client conn feed [j message -type chat -id q11 -from bob@example.com/phone {
            j body -body "queued behind the presences"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp -body Resent
        }]
        set before [tacky::clock microseconds]
        $::_client conn feed [j message -type chat -id q12 -from alice@example.com/phone {
            j body -body "two days old, said to be queued"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp [expr {2 * 86400}]]
        }]
        list [expr {[dict get [lindex [msg_store_latest bob@example.com] 0] timestamp] == [ParseTimestamp $stamp]}] \
            [expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}]
    } -result {1 1}

test message-live-resume-window-after-a-long-replay-ends-with-the-first-live-message \
    {a resume window held open by a long replay still ends with the first message that has no server stamp} \
    {*}$msg_common \
    -body {
        tacky::clock freeze
        msg_ready
        $::_client conn fire_disconnect gone
        msg_ready_resumed
        msg_replay_for 20000
        $::_client conn feed [j message -type chat -id l3 -from bob@example.com/pc { j body -body live }]
        set before [tacky::clock microseconds]
        $::_client conn feed [j message -type chat -id q13 -from alice@example.com/phone {
            j body -body "late"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp 30]
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}
    } -result {1}

test message-live-offline-flush-behind-a-long-presence-burst-keeps-its-stamps \
    {the offline flush behind more than OfflineWindowMs of presences after login keeps its stamps} \
    {*}$msg_common \
    -body {
        tacky::clock freeze
        msg_ready
        for {set i 0} {$i < 20} {incr i} {
            $::_client conn feed [j presence -from contact$i@telegram.example.com/tg]
            tacky::clock advance 1000
        }
        set stamp [msg_recent_stamp 3600]
        $::_client conn feed [j message -type chat -id f3 -from alice@example.com/phone {
            j body -body "stored while we were away"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp -body "Offline Storage"
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] == [ParseTimestamp $stamp]}
    } -result {1}

test message-live-resume-window-ends-after-OfflineWindowMs-of-quiet \
    {the resume window ends once nothing has come in for OfflineWindowMs} \
    {*}$msg_common \
    -body {
        tacky::clock freeze
        msg_ready
        msg_ready_resumed
        msg_replayed_presence 0
        tacky::clock advance $::tacky_message::OfflineWindowMs
        set before [tacky::clock microseconds]
        $::_client conn feed [j message -type chat -id q14 -from alice@example.com/phone {
            j body -body "late"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp 30]
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}
    } -result {1}

test message-live-resume-window-ends-at-its-cap-however-busy-the-stream \
    {a stream that never goes quiet still ends the resume window after OfflineWindowCapMs} \
    {*}$msg_common \
    -body {
        tacky::clock freeze
        msg_ready
        msg_ready_resumed
        msg_replay_for [expr {$::tacky_message::OfflineWindowCapMs + 1000}] 10000
        set before [tacky::clock microseconds]
        $::_client conn feed [j message -type chat -id q15 -from alice@example.com/phone {
            j body -body "late"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_recent_stamp 30]
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}
    } -result {1}

test message-live-forged-own-account-delay-uses-arrival \
    {a peer writing our own bare JID in its <delay/> does not backdate its message} \
    {*}$msg_common \
    -body {
        msg_ready
        set before [clock microseconds]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "as if from us"
            j delay -ns urn:xmpp:delay -from user@test.example.com -stamp 1970-01-02T00:00:00Z
        }]
        expr {[dict get [lindex [msg_store_latest alice@example.com] 0] timestamp] >= $before}
    } -result {1}

test message-live-forged-room-delay-after-the-subject-uses-arrival \
    {a room stamp on a groupchat after the room's subject ended its history is an occupant's forgery} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com me
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j subject -body "topic"
        }]
        set before [clock microseconds]
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/mallory {
            j body -body "backdated"
            j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp 1970-01-02T00:00:00Z
        }]
        expr {[dict get [lindex [msg_store_latest room@muc.example.com?join] 0] timestamp] >= $before}
    } -result {1}

test message-live-forged-room-delay-after-a-live-groupchat-uses-arrival \
    {a groupchat the room did not stamp ends the history, even with no subject} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com me
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j body -body "live"
        }]
        set before [clock microseconds]
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/mallory {
            j body -body "backdated"
            j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp 1970-01-02T00:00:00Z
        }]
        set rows [msg_store_latest room@muc.example.com?join]
        expr {[dict get [lindex $rows end] timestamp] >= $before}
    } -result {1}

test message-live-room-delay-on-a-pm-uses-arrival \
    {a private message is no part of the room's history: a room stamp on it is the occupant's} \
    {*}$msg_common \
    -body {
        tacky::clock freeze
        msg_ready
        tacky::clock advance $::tacky_message::OfflineWindowMs
        msg_muc_join room@muc.example.com me
        set before [tacky::clock microseconds]
        $::_client conn feed [j message -type chat -from room@muc.example.com/mallory {
            j body -body "pm"
            j x -ns http://jabber.org/protocol/muc#user
            j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp 1970-01-02T00:00:00Z
        }]
        expr {[dict get [lindex [msg_store_latest room@muc.example.com/mallory] 0] timestamp] >= $before}
    } -result {1}

test message-live-no-body-ignored {message without body is not stored} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j active -ns http://jabber.org/protocol/chatstates
        }]
        llength [msg_store_latest alice@example.com]
    } -result {0}

test message-live-pubsub-not-stored {PubSub messages are dispatched, not stored} \
    {*}$msg_common \
    -body {
        set got 0
        $::_client pubsub handler urn:xmpp:avatar:metadata \
            [list apply {{stanza} { set ::got 1 }}]
        $::_client conn feed [j message -from alice@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:avatar:metadata
            }
        }]
        list $got [llength [msg_store_latest alice@example.com]]
    } -result {1 0}

test message-live-server-id-not-timestamp {server_id in DB is the stanza-id, not the timestamp} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id srv42 -by user@test.example.com
            j delay -ns urn:xmpp:delay -from test.example.com -stamp 2024-06-15T12:00:00Z
        }]
        set r [msg_row {chat_jid alice@example.com kind message}]
        set sid [dict get $r server_id]
        set ts  [dict get $r timestamp]
        set xml [dict get $r raw_xml]
        list [expr {$sid eq "srv42"}] \
             [expr {$sid ne $ts}] \
             [string match {*<message*} $xml]
    } -result {1 1 1}

# Our account's disco#info answer, advertising $features.
proc msg_own_features {features} {
    $::_client message OnOwnFeatures [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info {
            foreach f $features { j feature -var $f }
        }
    }]
}

test message-live-stanza-id-of-an-account-without-sid-ignored \
    {a stanza-id by our account is not taken when our account advertises neither urn:xmpp:sid:0 nor MAM} \
    {*}$msg_common \
    -body {
        msg_own_features {http://jabber.org/protocol/disco#info}
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id forged -by user@test.example.com
        }]
        dict get [lindex [msg_store_latest alice@example.com] 0] server_id
    } -result {}

test message-live-stanza-id-of-an-account-with-sid-kept \
    {a stanza-id by our account is its archive's when the account advertises urn:xmpp:sid:0} \
    {*}$msg_common \
    -body {
        msg_own_features {urn:xmpp:sid:0}
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by user@test.example.com
        }]
        dict get [lindex [msg_store_latest alice@example.com] 0] server_id
    } -result {srv1}

test message-live-stanza-id-taken-on-trust-is-taken-back \
    {an id taken while the account's features were unknown leaves its row when they turn out to lack sid} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id forged -by user@test.example.com
        }]
        set before [dict get [lindex [msg_store_latest alice@example.com] 0] server_id]
        msg_own_features {http://jabber.org/protocol/disco#info}
        list $before [dict get [lindex [msg_store_latest alice@example.com] 0] server_id]
    } -result {forged {}}

# Ids taken on trust, $n of them and at most $bound kept one by one, each a
# message of alice's; msg_sids is what her chat's rows hold now.
proc msg_trusted {from to} {
    for {set n $from} {$n <= $to} {incr n} {
        $::_client conn feed [j message -type chat -id m$n -from alice@example.com/phone {
            j body -body "hi $n"
            j stanza-id -ns urn:xmpp:sid:0 -id sid$n -by user@test.example.com
        }]
    }
}
proc msg_sids {} {
    set out {}
    foreach r [$::_client message messagestore rows alice@example.com] {
        if {[dict get $r server_id] ne ""} { lappend out [dict get $r server_id] }
    }
    lsort -dictionary $out
}

test message-live-stanza-ids-taken-on-trust-are-all-taken-back \
    {1,500 ids before the account's features are known are all taken, and none is left when the features turn out to lack sid and an archive; what stood before keeps its own} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body before server_id old timestamp 1000]]
        msg_trusted 1 1500
        set out [llength [msg_sids]]
        msg_own_features {http://jabber.org/protocol/disco#info}
        list $out [msg_sids]
    } -result {1501 old}

test message-live-stanza-ids-taken-on-trust-stay-with-a-yes \
    {the same ids when the features have sid: all stay, and nothing is remembered of them} \
    {*}$msg_common \
    -body {
        set ::tacky_message::MaxProvisionalSids 2
        try {
            msg_trusted 1 5
            msg_own_features {urn:xmpp:sid:0}
            msg_own_features {http://jabber.org/protocol/disco#info}
            msg_sids
        } finally { set ::tacky_message::MaxProvisionalSids 1000 }
    } -result {sid1 sid2 sid3 sid4 sid5}

test message-live-stanza-ids-on-trust-outlive-a-drop \
    {the stream goes before the features came: what it left is on trust still, and taken back when the next stream's answer is no} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body before server_id old timestamp 1000]]
        msg_trusted 1 2
        $::_client conn fire_disconnect gone
        set out [list [msg_sids]]
        msg_own_features {http://jabber.org/protocol/disco#info}
        lappend out [msg_sids]
    } -result {{old sid1 sid2} old}

test message-live-stanza-ids-on-trust-outlive-a-restart \
    {the same over a restart, where no list is left: by the store's word on when they began; a delayed message among them too, and the last row before them gone meanwhile} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body before server_id old timestamp 1000]]
        msg_store [list [msg_msg chat_jid bob@example.com body last server_id gone timestamp 2000]]
        msg_trusted 1 2
        $::_client conn feed [j message -type chat -id late -from alice@example.com/phone {
            j body -body late
            j stanza-id -ns urn:xmpp:sid:0 -id sid3 -by user@test.example.com
            j delay -ns urn:xmpp:delay -from user@test.example.com -stamp 2024-01-01T10:00:00Z
        }]
        $::_client conn fire_disconnect gone
        [[$::_client store] db] eval {DELETE FROM chat_message WHERE server_id='gone'}
        # What a restart leaves.
        foreach v {ProvisionalSids TrustSince} { set [lindex [$::_client message stanzaids info vars $v] 0] {} }
        set out [list [msg_sids]]
        msg_own_features {http://jabber.org/protocol/disco#info}
        lappend out [msg_sids]
    } -result {{old sid1 sid2 sid3} old}

test message-live-stanza-ids-on-trust-under-a-rowid-given-again \
    {the last row before them is gone and its place in the table taken by the first of them: by its stamp it is one of theirs} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body before server_id old timestamp 1000]]
        msg_store [list [msg_msg chat_jid bob@example.com body last server_id gone timestamp 2000]]
        set mark [$::_client message messagestore endMark]
        [[$::_client store] db] eval {DELETE FROM chat_message WHERE server_id='gone'}
        msg_trusted 1 2
        set again [[[$::_client store] db] onecolumn {SELECT rowid FROM chat_message WHERE server_id='sid1'}]
        $::_client message messagestore demoteSince $mark ""
        list [expr {$again == [lindex $mark 0]}] [msg_sids]
    } -result {1 old}

test message-room-stanza-ids-on-trust-are-the-room-s-own-matter \
    {our account's no takes back nothing of a room's, the room's own no does; another room's stay} \
    {*}$msg_common \
    -body {
        foreach room {a b} {
            msg_store [list [msg_msg chat_jid $room@muc.example.com?join from_jid $room@muc.example.com/x \
                body one server_id old$room timestamp 1000]]
        }
        foreach room {a b} {
            $::_client message ingestLive $room@muc.example.com?join [j message -type groupchat -id r$room -from $room@muc.example.com/x {
                j body -body hi
                j stanza-id -ns urn:xmpp:sid:0 -id sid$room -by $room@muc.example.com
            }]
        }
        set sids {{} { lmap room {a b} { lmap r [$::_client message messagestore rows $room@muc.example.com?join] { dict get $r server_id } } }}
        msg_own_features {http://jabber.org/protocol/disco#info}
        set out [list [apply $sids]]
        $::_client message OnMucRoomInfo -jid a@muc.example.com -info {fetched 1 features {http://jabber.org/protocol/muc}}
        lappend out [apply $sids]
    } -result {{{olda sida} {oldb sidb}} {{olda {}} {oldb sidb}}}

test message-live-stanza-id-kept-when-the-disco-answer-says-nothing \
    {a disco#info result with no <query/> is no answer: the ids taken on trust stay} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by user@test.example.com
        }]
        $::_client message OnOwnFeatures [j iq -type result]
        dict get [lindex [msg_store_latest alice@example.com] 0] server_id
    } -result {srv1}

test message-own-features-asked-once-when-first-needed \
    {our account's disco#info is asked once a session, the answer the modules asking at <Ready> got serving this module when a stanza-id first needs it} \
    {*}$msg_common \
    -body {
        msg_ready
        set own {apply {{} {
            set n 0
            foreach st [$::_client conn get_written] {
                if {[llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]]
                        && [xsearch $st -get @to] eq "user@test.example.com"} { incr n }
            }
            return $n
        }}}
        set atReady [{*}$own]
        foreach id {m1 m2} {
            $::_client conn feed [j message -type chat -id $id -from alice@example.com/phone {
                j body -body "hi $id"
                j stanza-id -ns urn:xmpp:sid:0 -id s$id -by user@test.example.com
            }]
        }
        # Other modules ask it at <Ready> for their own reasons (pubsub.tcl,
        # push.tcl), one question between them (disco ask), whose answer
        # this module takes when the first id needs it rather than asking
        # again (up to 1.2.0-beta2 it added one).
        foreach st [$::_client conn get_written] {
            if {[llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]]
                    && [xsearch $st -get @to] eq "user@test.example.com"} {
                $::_client conn feed [j iq -type result -id [xsearch $st -get @id] \
                    -from user@test.example.com -to user@test.example.com/res {
                    j query -ns http://jabber.org/protocol/disco#info {
                        j feature -var urn:xmpp:sid:0
                    }
                }]
            }
        }
        foreach id {m3 m4} {
            $::_client conn feed [j message -type chat -id $id -from alice@example.com/phone {
                j body -body "hi $id"
                j stanza-id -ns urn:xmpp:sid:0 -id s$id -by user@test.example.com
            }]
        }
        list $atReady [expr {[{*}$own] - $atReady}]
    } -result {1 0}

test message-live-room-stanza-id-needs-the-rooms-sid \
    {a room's stanza-id is kept when its disco#info advertises urn:xmpp:sid:0, and dropped (and taken back) when it does not} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com me
        msg_muc_join room2@muc.example.com me
        foreach room {room@muc.example.com room2@muc.example.com} id {r1 r2} {
            $::_client conn feed [j message -type groupchat -from $room/alice {
                j body -body hi
                j stanza-id -ns urn:xmpp:sid:0 -id $id -by $room
            }]
        }
        set asked {}
        foreach st [$::_client conn get_written] {
            if {[llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]]
                    && [xsearch $st query -get @node] eq ""
                    && [string match room* [xsearch $st -get @to]]} {
                lappend asked [xsearch $st -get @to]
                set feats [expr {[xsearch $st -get @to] eq "room@muc.example.com" ? "urn:xmpp:sid:0" : "http://jabber.org/protocol/muc"}]
                $::_client iq feed [j iq -type result -id [xsearch $st -get @id] -from [xsearch $st -get @to] {
                    j query -ns http://jabber.org/protocol/disco#info { j feature -var $feats }
                }]
            }
        }
        $::_client conn feed [j message -type groupchat -from room2@muc.example.com/alice {
            j body -body again
            j stanza-id -ns urn:xmpp:sid:0 -id r3 -by room2@muc.example.com
        }]
        list [lsort $asked] \
            [dict get [lindex [msg_store_latest room@muc.example.com?join] 0] server_id] \
            [lmap m [msg_store_latest room2@muc.example.com?join] { dict get $m server_id }]
    } -result {{room2@muc.example.com room@muc.example.com} r1 {{} {}}}

test message-live-foreign-stanza-id-ignored \
    {a <stanza-id> stamped by anyone but our archive is not the server_id} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id forged -by alice@example.com
        }]
        dict get [lindex [msg_store_latest alice@example.com] 0] server_id
    } -result {}

test message-live-stanza-id-picks-archive-owner \
    {the archive owner's <stanza-id> wins over one injected ahead of it} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id forged -by alice@example.com
            j stanza-id -ns urn:xmpp:sid:0 -id genuine -by user@test.example.com
        }]
        dict get [lindex [msg_store_latest alice@example.com] 0] server_id
    } -result {genuine}

# XEP-0359 §3: one stanza-id per `by`. Prosody strips a sender's element
# by the sender but delivers one by the recipient next to its own, which
# it appends: the last is the archive's.
test message-live-two-own-stanza-ids-take-the-last \
    {of two stanza-ids by our account the last is the server_id} \
    {*}$msg_common \
    -body {
        msg_own_features {urn:xmpp:sid:0}
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id forged-me -by user@test.example.com
            j stanza-id -ns urn:xmpp:sid:0 -id genuine -by user@test.example.com
        }]
        dict get [lindex [msg_store_latest alice@example.com] 0] server_id
    } -result {genuine}

# A peer that names a stored message's archive id (a forged element its
# server kept) does not get its message dropped as that message's copy, and
# the stored row keeps its id.
test message-live-forged-stanza-id-of-another-message \
    {a live message naming a stored row's stanza-id is stored as new, without it, and the row is untouched} \
    {*}$msg_common \
    -body {
        msg_own_features {urn:xmpp:sid:0}
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body first
            j stanza-id -ns urn:xmpp:sid:0 -id s1 -by user@test.example.com
        }]
        $::_client conn feed [j message -type chat -id m2 -from alice@example.com/phone {
            j body -body second
            j stanza-id -ns urn:xmpp:sid:0 -id s1 -by user@test.example.com
        }]
        lsort [lmap m [msg_store_latest alice@example.com] {
            list [dict get $m content body] [dict get $m server_id]
        }]
    } -result {{first s1} {second {}}}

# A message that reuses an id another message from the same sender had --
# a counter-based client after a restart, a bot numbering its posts from 1
# again -- is a message of its own when its archive id and its words both
# differ (messagestore IsDuplicate), live or archived, and the stored one
# keeps its archive id (adoptArchiveId). Until 1.2.14 it was dropped as a
# copy, and an archived one moved the earlier row onto its own archive id
# (the MAM fuzzer's r_repeated_messages). The same words under another
# archive id stay one message: a live copy's stanza-id the sender forged
# gives way to the archive's.
proc msg_reused_id_result {id stamp msgId body} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -from alice@example.com/phone -to $::acc -type chat -id $msgId {
                j body -body $body
            }
        }
    }
}
test message-a-reused-id-with-other-words-is-a-message \
    {live and archived messages from one sender reusing @id 1 with other words and archive ids are rows of their own, the first keeps its id; a forged live stanza-id still gives way to the archive's} \
    {*}$msg_common \
    -body {
        msg_own_features {urn:xmpp:sid:0}
        foreach {sid body} {s1 "deploy started" s2 "deploy finished"} {
            $::_client conn feed [j message -type chat -id 1 -from alice@example.com/phone {
                j body -body $body
                j stanza-id -ns urn:xmpp:sid:0 -id $sid -by user@test.example.com
            }]
        }
        $::_client conn feed [j message -type chat -id x -from alice@example.com/phone {
            j body -body "same words"
            j stanza-id -ns urn:xmpp:sid:0 -id forged -by user@test.example.com
        }]
        msg_catchup [dict create complete 1 messages [list \
            [msg_reused_id_result s3 [msg_recent_stamp 30] 1 "counter restarted"] \
            [msg_reused_id_result a9 [msg_recent_stamp 20] x "same words"]]]
        lsort -index 0 [lmap m [msg_store_latest alice@example.com] {
            list [dict get $m content body] [dict get $m server_id]
        }]
    } -result {{{counter restarted} s3} {{deploy finished} s2} {{deploy started} s1} {{same words} a9}}

test message-encrypted-copy-under-another-archive-id-is-a-duplicate \
    {an archive copy of an encrypted row, same sender and origin-id, another stanza-id and other words (its key spent live: a placeholder) is the row, not a second one; a cleartext one with other words stays a message of its own} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 100 server_id live1 origin_id o1 \
            encryption omemo body "the secret"]]
        msg_store [list [msg_msg timestamp 200 server_id arch1 origin_id o1 \
            encryption omemo body "I sent you an OMEMO encrypted message"]]
        msg_store [list [msg_msg timestamp 300 server_id live2 origin_id o2 body "plain one"]]
        msg_store [list [msg_msg timestamp 400 server_id arch2 origin_id o2 body "plain two"]]
        lmap m [msg_store_latest alice@example.com] { dict get $m content body }
    } -result {{the secret} {plain one} {plain two}}

test message-live-same-stanza-id-same-message-is-a-duplicate \
    {the same message twice live, one stanza-id, is one row} \
    {*}$msg_common \
    -body {
        msg_own_features {urn:xmpp:sid:0}
        foreach _ {1 2} {
            $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
                j body -body first
                j stanza-id -ns urn:xmpp:sid:0 -id s1 -by user@test.example.com
            }]
        }
        llength [msg_store_latest alice@example.com]
    } -result 1

# The archive's result id is its own word: a row that took a forged id from
# its live copy takes the archive's when the copy comes by MAM.
test message-mam-archive-id-replaces-a-live-forged-one \
    {the archive copy's result id replaces the stanza-id the live copy carried, one row} \
    {*}$msg_common \
    -body {
        msg_own_features {urn:xmpp:sid:0}
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id forged-me -by user@test.example.com
        }]
        msg_catchup [dict create complete 1 messages [list \
            [mam_result id real-1 from alice@example.com/phone origin_id m1 body hi \
                stamp [FormatTimestampISO [tacky::clock microseconds]]]]]
        lmap m [msg_store_latest alice@example.com] { dict get $m server_id }
    } -result {real-1}

# The other way round: a row holding, from its live copy, the archive id of
# a message it is not; the archive's copy of that message is stored and
# takes its id, not dropped as the row's duplicate.
test message-mam-copy-not-dropped-for-a-forged-holder \
    {an archive copy whose id a row of another message holds is stored, the id moving to it} \
    {*}$msg_common \
    -body {
        msg_own_features {urn:xmpp:sid:0}
        $::_client conn feed [j message -type chat -id m9 -from alice@example.com/phone {
            j body -body forger
            j stanza-id -ns urn:xmpp:sid:0 -id real-1 -by user@test.example.com
        }]
        msg_catchup [dict create complete 1 messages [list \
            [mam_result id real-1 from alice@example.com/phone origin_id m1 body genuine \
                stamp 2024-01-01T00:00:00Z]]]
        lsort [lmap m [msg_store_latest alice@example.com] {
            list [dict get $m content body] [dict get $m server_id]
        }]
    } -result {{forger {}} {genuine real-1}}

# A message the server archived twice: MongooseIM re-routes what a closing
# session never had acked, and the re-routed copy is archived again under
# a new id, the first id's <stanza-id/> still inside it (the integration
# case catchup-rooms-drop-while-walking, 2026-11-07: "direct 30" twice).
# The copy whose inner stanza-id by our account names a stored row of the
# same author with the same body (or the same origin-id) is that row.
proc msg_rearchived {id inner body stamp {from alice@example.com/phone} {oid ""}} {
    set attrs [list -type chat -from $from -to $::acc]
    if {$oid ne ""} { lappend attrs -id $oid }
    mam_result_with $id $stamp [j message {*}$attrs {
        j body -body $body
        if {$inner ne ""} { j stanza-id -ns urn:xmpp:sid:0 -by $::acc -id $inner }
    }]
}

test message-mam-rearchived-copy-is-the-original \
    {an archive copy carrying the stanza-id of a stored row of the same message is that row} \
    {*}$msg_common \
    -body {
        msg_catchup [dict create complete 1 messages [list \
            [msg_rearchived A1 "" "direct 30" 2024-01-01T00:00:00.100000Z] \
            [msg_rearchived Q1 A1 "direct 30" 2024-01-01T00:00:00.107000Z]]]
        lmap m [msg_store_latest alice@example.com] {
            list [dict get $m content body] [dict get $m server_id]
        }
    } -result {{{direct 30} A1}}

test message-mam-rearchived-copy-before-the-original \
    {the re-archived copy stored first: the original's copy is its duplicate} \
    {*}$msg_common \
    -body {
        msg_catchup [dict create complete 1 messages [list \
            [msg_rearchived Q1 A1 "direct 30" 2024-01-01T00:00:00.107000Z]]]
        msg_catchup [dict create complete 1 messages [list \
            [msg_rearchived A1 "" "direct 30" 2024-01-01T00:00:00.100000Z]]]
        lmap m [msg_store_latest alice@example.com] {
            list [dict get $m content body] [dict get $m server_id]
        }
    } -result {{{direct 30} Q1}}

test message-mam-inner-stanza-id-of-another-message-is-no-copy \
    {an inner stanza-id naming a row of another body, or another author, is no duplicate} \
    {*}$msg_common \
    -body {
        msg_catchup [dict create complete 1 messages [list \
            [msg_rearchived A1 "" first 2024-01-01T00:00:00.100000Z] \
            [msg_rearchived Q1 A1 second 2024-01-01T00:00:00.107000Z] \
            [msg_rearchived Q2 A1 first 2024-01-01T00:00:00.200000Z mallory@example.com/x]]]
        msg_catchup [dict create complete 1 messages [list \
            [msg_rearchived B1 "" third 2024-01-01T00:00:01.100000Z alice@example.com/phone o-b1] \
            [msg_rearchived Q3 B1 third 2024-01-01T00:00:01.107000Z alice@example.com/phone o-other]]]
        list [lmap m [msg_store_latest alice@example.com] {
            list [dict get $m content body] [dict get $m server_id]
        }] [llength [msg_store_latest mallory@example.com]]
    } -result {{{first A1} {second Q1} {third B1} {third Q3}} 1}

test message-mam-server-id-not-timestamp {MAM result server_id in DB is archive ID, not timestamp} \
    {*}$msg_common \
    -body {
        set result {}
        tacky message history -acc $acc -chat alice@example.com -limit 5 \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]

        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id archive-uuid-42 queryid $qid \
                from alice@example.com/phone body "mam msg" \
                stamp 2024-06-15T12:00:00Z]
        }]

        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body archive-uuid-42
                    j last -body archive-uuid-42
                }
            }
        }]

        set r [msg_row {chat_jid alice@example.com kind message}]
        set sid [dict get $r server_id]
        set ts  [dict get $r timestamp]
        set xml [dict get $r raw_xml]
        list [expr {$sid eq "archive-uuid-42"}] \
             [expr {$sid ne $ts}] \
             [string match {*<message*} $xml]
    } -result {1 1 1}

test message-live-emits-event {incoming message emits message <New>} \
    {*}$msg_common \
    -body {
        set ::_got {}
        tacky listen message <New> {apply {{ev} {
            set ::_got $ev
        }}}
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "event test"
        }]
        list [dict get $_got -jid] \
             [dict get $_got -message from_jid] \
             [dict get $_got -message content body]
    } -result {alice@example.com alice@example.com {event test}}

test message-live-dup-no-event {duplicate message does not emit <New>} \
    {*}$msg_common \
    -body {
        set ::_count 0
        tacky listen message <New> {apply {{ev} {
            incr ::_count
        }}}
        set stanza [j message -type chat -from alice@example.com/phone \
            -id dup-test {
            j body -body "dup test"
            j stanza-id -ns urn:xmpp:sid:0 -id sid-dup1
        }]
        $::_client conn feed $stanza
        $::_client conn feed $stanza
        set ::_count
    } -result {1}

# =============================================================================
# Send (outgoing -> pending -> confirmed)
# =============================================================================

test message-send-stored-as-pending {sent message stored with empty server_id and pending status} \
    {*}$msg_common \
    -body {
        # Plaintext-path test — OMEMO defaults on, so disable it here.
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "outgoing"
        set msg [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $msg server_id] \
             [dict get $msg server_status] \
             [expr {[dict get $msg own_id] ne ""}]
    } -result {{} pending 1}

test message-send-answers-the-row-timestamp {a send answers the stored row's timestamp, the key its <New> carries} \
    {*}$msg_common \
    -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        set ::sent NEVER
        tacky message send -acc $acc -chat alice@example.com -body "outgoing" \
            -command [list apply {{ts} { set ::sent $ts }}]
        set msg [lindex [msg_store_latest alice@example.com] 0]
        list [string is entier -strict $::sent] [expr {$::sent == [dict get $msg timestamp]}]
    } -result {1 1}

test message-send-refusal-answers-onerror {a send refused before anything is stored answers -onerror, not a timestamp} \
    {*}$msg_common \
    -body {
        set ::sent {}
        tacky message send -acc $acc -chat alice@example.com -body "hi" \
            -mentions {{begin 0 end 9 uri xmpp:bob@example.com}} \
            -command [list apply {{ts} { lappend ::sent ok $ts }}] \
            -onerror [list apply {{e} { lappend ::sent err }}]
        list $::sent [llength [msg_store_latest alice@example.com]]
    } -result {err 0}

# The message row dict carries `encryption` (intent) and `fail_reason`
# (why a send failed) so the GUI can tell "couldn't encrypt" from a
# delivery failure and render the right resend affordance. fail_reason
# is distinct from encryption — outcome vs intent.
test message-row-exposes-encryption-and-failreason \
    {get row dicts include the encryption stamp and fail_reason} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg chat_jid alice@example.com body clear own_id o1 \
                encryption "" fail_reason ""] \
            [msg_msg chat_jid alice@example.com body secret own_id o2 \
                encryption omemo server_status failed fail_reason encrypt]]
        set rows [msg_store_latest alice@example.com]
        set r0 [lindex $rows 0]
        set r1 [lindex $rows 1]
        list \
            [dict get $r0 encryption] [dict get $r0 fail_reason] \
            [dict get $r1 encryption] [dict get $r1 fail_reason]
    } -result {{} {} omemo encrypt}

# Incoming encryption stamp comes from the decrypt path's `decrypted` key,
# not the EME marker. A peer can put an EME marker on a cleartext body, so
# reading it would show the lock on an unencrypted message.
test message-incoming-decrypted-stamps-encryption \
    {ParseMessage stamps encryption='omemo' only for decrypted nodes} \
    {*}$msg_common \
    -body {
        set decryptedNode [j message -from alice@example.com/x -type chat {
            j body -body "secret"
            j encryption -ns urn:xmpp:eme:0 \
                -namespace eu.siacs.conversations.axolotl -name OMEMO
        }]
        dict set decryptedNode decrypted 1
        # Same stanza off the wire: EME marker, but never decrypted.
        set spoofedNode [j message -from alice@example.com/x -type chat {
            j body -body "not really encrypted"
            j encryption -ns urn:xmpp:eme:0 \
                -namespace eu.siacs.conversations.axolotl -name OMEMO
        }]
        set plainNode [j message -from alice@example.com/x -type chat {
            j body -body "hi there"
        }]
        set m1 [$::_client message ParseMessage $decryptedNode \
            -chat_jid alice@example.com -timestamp 1000 -server_id ""]
        set m2 [$::_client message ParseMessage $spoofedNode \
            -chat_jid alice@example.com -timestamp 1001 -server_id ""]
        set m3 [$::_client message ParseMessage $plainNode \
            -chat_jid alice@example.com -timestamp 1002 -server_id ""]
        list decrypted [dict get $m1 encryption] \
            spoofed [dict get $m2 encryption] \
            plain [dict get $m3 encryption]
    } -result {decrypted omemo spoofed {} plain {}}

# raw_xml stores the readable form, never ciphertext: for OMEMO that's
# the real body + EME marker (the wire stanza, with <encrypted>, is
# separate); for plaintext just the body.
test message-readable-form-not-ciphertext \
    {readable mode yields body (+EME for omemo), never <encrypted>} \
    {*}$msg_common \
    -body {
        set om [$::_client message BuildMessageStanza readable bob@example.com \
            "secret text" o1 chat bob@example.com omemo]
        set pl [$::_client message BuildMessageStanza readable bob@example.com \
            "hi there" o2 chat bob@example.com ""]
        list \
            om_body [xsearch $om body -get body] \
            om_eme [xsearch $om encryption -ns urn:xmpp:eme:0 -get @namespace] \
            om_noct [llength [xsearch $om encrypted]] \
            pl_body [xsearch $pl body -get body] \
            pl_noeme [llength [xsearch $pl encryption]]
    } -result {om_body {secret text} om_eme eu.siacs.conversations.axolotl om_noct 0 pl_body {hi there} pl_noeme 0}

# Self-echo dedup: our own message coming back (self-chat, carbon, MAM)
# carries the @id we set on send, so ExtractEnvelopeIds derives own_id
# from it (for stanzas from our own bare JID) and messagestore dedups
# against the sent row instead of showing a duplicate. Keyed on @id, not
# <origin-id>.
test message-extractenvelopeids-ownid-from-id-when-from-self \
    {ExtractEnvelopeIds sets own_id from @id for our own stanzas, '' for peers} \
    {*}$msg_common -body {
        set mine [j message -from $acc/phone -to bob@example.com -type chat \
                -id uuid-mine { j body -body "from my phone" }]
        set peer [j message -from bob@example.com/x -to $acc -type chat \
                -id peer-id { j body -body "from bob" }]
        lassign [$::_client message ExtractEnvelopeIds $mine bob@example.com] \
            _s1 own1 _o1
        lassign [$::_client message ExtractEnvelopeIds $peer bob@example.com] \
            _s2 own2 _o2
        list mine $own1 peer $own2
    } -result {mine uuid-mine peer {}}

test message-self-echo-dedups-not-duplicate \
    {an echo of our own message (same @id) confirms the sent row, no new row} \
    {*}$msg_common -body {
        # The row we stored on send (pending, on the wire).
        msg_store [list [msg_msg chat_jid bob@example.com body "hello" \
            from_jid $acc own_id uuid-7 server_status pending \
           ]]
        # The echo comes back from our own jid (carbon / MAM) with same @id
        # and a server stanza-id; ExtractEnvelopeIds derives own_id from @id,
        # which ParseMessage carries through.
        set echo [j message -from $acc/phone -to bob@example.com -type chat \
                -id uuid-7 {
            j body -body "hello"
            j stanza-id -ns urn:xmpp:sid:0 -id srv-99 -by user@test.example.com
        }]
        lassign [$::_client message ExtractEnvelopeIds $echo bob@example.com] \
            sid ownId originId
        set m [$::_client message ParseMessage $echo \
            -chat_jid bob@example.com -timestamp 2000 \
            -server_id $sid -own_id $ownId -origin_id $originId]
        set res [$::_client message messagestore store [list $m]]
        set rows [msg_store_latest bob@example.com]
        list nrows [llength $rows] \
            inserted [llength [dict get $res inserted]] \
            confirmed [llength [dict get $res confirmed]] \
            status [dict get [lindex $rows 0] server_status]
    } -result {nrows 1 inserted 0 confirmed 1 status {}}

# resend: user-driven retry. Default honors the row's stamped
# encryption; -plaintext downgrades (the only path that may).

test message-resend-plaintext-downgrades \
    {resend -plaintext rewrites the stamp to '' and sends cleartext} \
    {*}$msg_common \
    -body {
        # Synthetic stuck OMEMO message: stamped omemo, never wire-built.
        msg_store [list [msg_msg chat_jid alice@example.com body "secret" \
            from_jid $acc own_id oid-pt server_status pending \
            encryption omemo]]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        set before [llength [$::_client conn get_written]]
        tacky message resend -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com $ts] -plaintext 1
        set last [lindex [$::_client conn get_written] end]
        set enc [dict get [msg_row [list timestamp $ts]] encryption]
        list enc $enc \
            has_body [expr {[llength [xsearch $last body]] > 0}] \
            has_enc [expr {[llength [xsearch $last encrypted]] > 0}] \
            wrote [expr {[llength [$::_client conn get_written]] > $before}]
    } -result {enc {} has_body 1 has_enc 0 wrote 1}

test message-resend-plaintext-never-tells-a-file-s-key \
    {resend -plaintext of an encrypted file, a forwarded one too: refused with why, the row encrypted as it was, nothing written; a file that went up in the clear goes} \
    {*}$msg_common \
    -body {
        set key [string repeat ab 44]
        set out {}
        foreach {oid more} [list \
            oid-f1 [list body "aesgcm://up.example.com/a/x#$key" attachments [list [dict create url "aesgcm://up.example.com/a/x#$key" name x.jpg mime image/jpeg size 10]]] \
            oid-f2 [list body "see this" forward [dict create name Carol from carol@example.com date 1000000 orig_id x1 orig_sid s1 orig_by {} src_chat carol@example.com src_ts 1000000] \
                attachments [list [dict create url "aesgcm://up.example.com/a/y#$key" name y.jpg mime image/jpeg size 10]]] \
            oid-f3 [list body "https://up.example.com/a/z.jpg" attachments [list [dict create url "https://up.example.com/a/z.jpg" name z.jpg mime image/jpeg size 10]]]] {
            msg_store [list [msg_msg chat_jid alice@example.com from_jid $acc own_id $oid \
                server_status failed encryption omemo {*}$more]]
            set ts [dict get [$::_client message messagestore rowByOwnId alice@example.com $oid] timestamp]
            set before [llength [$::_client conn get_written]]
            set ::_st {}
            set tag [tacky listen message <Status> {apply {{ev} { lappend ::_st [dict getdef $ev -error ""] }}}]
            tacky message resend -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -plaintext 1
            tacky unlisten $tag
            set r [$::_client message messagestore rowByOwnId alice@example.com $oid]
            set new [lrange [$::_client conn get_written] $before end]
            lappend out [list [dict get $r encryption] [dict get $r server_status] [lindex $::_st 0] \
                [llength $new] [string match *$key* $new]]
        }
        set out
    } -result {{omemo failed {an encrypted file is not sent without encryption} 0 0} {omemo failed {an encrypted file is not sent without encryption} 0 0} {{} pending {} 1 0}}

test message-resend-plaintext-status-carries-stamp \
    {the downgrade rides the <Status>, so the row loses its padlock} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "secret" \
            from_jid $acc own_id oid-ps server_status pending \
            encryption omemo]]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        set ::_st {}
        set tag [tacky listen message <Status> {apply {{ev} {
            lappend ::_st [expr {[dict exists $ev -encryption]
                ? [list enc [dict get $ev -encryption]] : "no-enc"}]
        }}}]
        tacky message resend -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com $ts] -plaintext 1
        tacky unlisten $tag
        set ::_st
    } -result {{enc {}}}

test message-resend-honors-stamp \
    {plain resend re-attempts OMEMO (no silent downgrade)} -constraints omemoBuilt \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "secret" \
            from_jid $acc own_id oid-st server_status pending \
            encryption omemo]]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        set before [llength [$::_client conn get_written]]
        tacky message resend -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com $ts]
        set r [msg_row [list timestamp $ts]]
        # Store is uninitialised here (no OnReady), so encrypt is
        # NOT_READY: the row stays pending, NOT downgraded to plaintext
        # (encryption still 'omemo', nothing written to the wire).
        list status [dict get $r server_status] enc [dict get $r encryption] \
            wrote [expr {[llength [$::_client conn get_written]] > $before}]
    } -result {status pending enc omemo wrote 0}

# Fail-closed against a dropped stamp: if the in-flight retry dict loses
# its `encryption` field (e.g. crossing a thread/process bridge) the
# stored row is still authoritative. A row stamped omemo must stay omemo
# and fail closed (NOT_READY here, store uninit) rather than going out in
# cleartext - the downgrade we observed in the wild.
test message-retrysend-missing-stamp-no-downgrade \
    {RetrySend reads the omemo stamp from the DB when the dict drops it} -constraints omemoBuilt \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "secret" \
            from_jid $acc own_id oid-drop server_status pending \
            encryption omemo]]
        set before [llength [$::_client conn get_written]]
        # Dict deliberately omits `encryption` - the bridge-drop case.
        $::_client message RetrySend [dict create \
            chat_jid alice@example.com body "secret" own_id oid-drop]
        set r [msg_row {own_id oid-drop}]
        list status [dict get $r server_status] enc [dict get $r encryption] \
            wrote [expr {[llength [$::_client conn get_written]] > $before}]
    } -result {status pending enc omemo wrote 0}

# OnOmemoSelfReady must retry only sends that aren't currently in flight -
# never one SM is still holding, which would duplicate it.
test message-omemo-selfready-skips-on-wire \
    {OnOmemoSelfReady leaves in-flight rows alone (no double-send)} \
    {*}$msg_common \
    -body {
        # Plaintext row already written and awaiting ack.
        msg_store [list [msg_msg chat_jid alice@example.com body clear \
            from_jid $acc own_id o-clear server_status pending \
            encryption ""]]
        $::_client message MarkWired o-clear
        # OMEMO row that never reached the wire (encrypt NOT_READY).
        msg_store [list [msg_msg chat_jid bob@example.com body secret \
            from_jid $acc own_id o-omemo server_status pending \
            encryption omemo]]
        set before [llength [$::_client conn get_written]]
        $::_client message OnOmemoSelfReady
        # In-flight plaintext row not re-sent; the omemo row retries but
        # NOT_READYs (store uninit), so the wire count is unchanged.
        expr {[llength [$::_client conn get_written]] - $before}
    } -result {0}

# The omemo scopes feed the warm retry ticks, so they must exclude rows SM
# is still holding - re-sending one would duplicate it. (The sibling test
# above can't prove this: its in-flight row is plaintext, so the scope's
# encryption filter excludes it regardless.)
test message-pendingsends-omemo-scope-excludes-in-flight \
    {parked-omemo skips an OMEMO row that is in flight} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body wired \
            from_jid $acc own_id o-wired server_status pending \
            encryption omemo timestamp 1000000]]
        msg_store [list [msg_msg chat_jid alice@example.com body parked \
            from_jid $acc own_id o-parked server_status pending \
            encryption omemo timestamp 2000000]]
        $::_client message MarkWired o-wired
        lmap m [$::_client message PendingSends parked-omemo] {
            dict get $m own_id
        }
    } -result {o-parked}

# An OMEMO send that left the device (a stanza was built: omemo_profiles
# set) and is pending after a restart is RetryPending's to judge by the
# archive, never the keys' events': a session ready (or our own lists
# settling) on the new connection used to send it again before the
# catch-up had found the server's copy, and the peer read it twice
# (integration test_flaky_send.tcl flaky-omemo-restart-while-out; the audit
# of 2026-11-02, F3-6).
test message-omemo-ready-leaves-a-sent-row-to-the-archive \
    {the keys' events retry only OMEMO sends that never left; one that left waits for RetryPending} -constraints omemoBuilt \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid bob@example.com body sent \
            from_jid $acc own_id o-left server_status pending \
            encryption omemo omemo_profiles v2 timestamp 1000000]]
        msg_store [list [msg_msg chat_jid bob@example.com body parked \
            from_jid $acc own_id o-parked server_status pending \
            encryption omemo timestamp 2000000]]
        set ::_retried {}
        set tr [list apply {{argv op} { lappend ::_retried [dict get [lindex $argv end] own_id] }}]
        mock_trace add ::tacky_message RetrySend enter $tr
        try {
            $::_client message OnOmemoSessionReady -jid bob@example.com
            $::_client message OnOmemoSelfReady
        } finally {
            mock_trace remove ::tacky_message RetrySend enter $tr
        }
        list [lsort -unique $::_retried] \
            [lmap m [$::_client message PendingSends parked-omemo] { dict get $m own_id }] \
            [lmap m [$::_client message PendingSends all] { dict get $m own_id }]
    } -result {o-parked o-parked {o-left o-parked}}

# Once RetryPending has judged such a row (the archive did not have it) and
# its retry waits for keys, the keys' events take it as before.
test message-omemo-ready-retries-a-sent-row-the-archive-judged \
    {after RetryPending sent it on, a left OMEMO row parked for keys is the keys' events' again} -constraints omemoBuilt \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid bob@example.com body sent \
            from_jid $acc own_id o-left server_status pending \
            encryption omemo omemo_profiles v2 timestamp 1000000]]
        $::_client message RetryPending
        list [lmap m [$::_client message PendingSends peer-omemo bob@example.com] { dict get $m own_id }] \
            [dict get [msg_row {own_id o-left}] server_status]
    } -result {o-left pending}

# encrypt() holds a send until every announced device is warm, so a peer
# with several devices coming online produces several NOT_READY retries in
# a row. None of them may fail the message: warming ends on its own (omemo's
# per-device fetch deadline), and a row that never gets out is failed by
# the connects that find it still parked (ParkedTooLong), not by a counter
# of these ticks.
test message-omemo-warming-ticks-keep-row-pending \
    {repeated NOT_READY retries during warming do not fail the message} -constraints omemoBuilt \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid bob@example.com body secret \
            from_jid $acc own_id o-warm server_status pending \
            encryption omemo]]
        # Store is uninitialised here, so every retry NOT_READYs.
        for {set i 0} {$i < 20} {incr i} {
            $::_client message OnOmemoSessionReady -jid bob@example.com
        }
        set r [msg_row {own_id o-warm}]
        list status [dict get $r server_status] reason [dict get $r fail_reason]
    } -result {status pending reason {}}

# A re-delivered own message with no displayable body (OMEMO keytransport
# or a dropped EKEYGONE/EUSER duplicate) must still confirm a pending send
# from its envelope - otherwise the send stays pending and gets re-sent.
test message-catchup-displayless-confirms-send \
    {displayless own re-delivery in catchup confirms the pending send} \
    {*}$msg_common \
    -body {
        # Pending OMEMO send, already on the wire, awaiting confirmation.
        msg_store [list [msg_msg chat_jid alice@example.com body "secret" \
            from_jid $acc own_id oid-conf server_status pending \
            encryption omemo]]
        # Our own message comes back via catchup but carries no body.
        set rn [mam_result id arch-1 from $acc to alice@example.com \
            origin_id oid-conf body ""]
        msg_catchup [dict create messages [list $rn] complete 1]
        # Confirmed in place (no duplicate inserted, original body intact).
        set rows [msg_store_latest alice@example.com]
        list nrows [llength $rows] \
            status [dict get [lindex $rows 0] server_status] \
            body [dict get [lindex $rows 0] content body]
    } -result {nrows 1 status {} body secret}

# A row of a chat stored between the page's floor and the chat's own rows on
# the page, which the page did not bring, was stamped at arrival on our clock:
# with the archive's stamp it would be on the page. Where it sits in the
# archive is unknown, and so is what follows it: its bracket stays.
test message-catchup-floor-spares-a-bracket-beside-a-row-it-skipped \
    {a connect's peek page keeps the bracket above a row inside its span it did not bring} \
    {*}$msg_common \
    -body {
        # alice's newest sits above the page floor, bob's below it.
        msg_store [list [msg_msg chat_jid alice@example.com \
            timestamp 1704067230000000 server_id sa1 body old-alice]]
        msg_store [list [msg_msg chat_jid bob@example.com \
            from_jid bob@example.com/phone \
            timestamp 1704067100000000 server_id sb1 body old-bob]]
        # The account's anchor, carol's, newer than both.
        msg_store [list [msg_msg chat_jid carol@example.com \
            from_jid carol@example.com/pc \
            timestamp 1704067240000000 server_id sc1 body anchor]]
        # A connect whose run stops short of now: each chat is bracketed.
        msg_ready
        msg_catchup_stop_short
        set bracketed [list [llength [$::_client message messagestore hole list alice@example.com]] \
            [llength [$::_client message messagestore hole list bob@example.com]]]
        # The next connect: its peek page's floor is bob's 00:00:00
        # message, and the page lacks alice's newest: nothing in it dedups.
        $::_client conn fire_interrupted "connection reset"
        msg_ready
        set peek [msg_last_account_query]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [list \
            [mam_result id sb2 queryid $qid from bob@example.com \
                stamp 2024-01-01T00:00:00Z body new-bob] \
            [mam_result id sa2 queryid $qid from alice@example.com \
                stamp 2024-01-01T00:01:00Z body new-alice]] false
        list $bracketed alice [llength [$::_client message messagestore hole list \
                alice@example.com]] \
             bob [llength [$::_client message messagestore hole list \
                bob@example.com]]
    } -result {{1 1} alice 1 bob 1}

# A room-relayed invite as the account archive holds it: from the room's bare
# JID, with the person who asked inside <invite>.
proc mam_invite_result {id {kind invite} {qid ""}} {
    j result -ns urn:xmpp:mam:2 -id $id -queryid $qid {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp 2024-01-01T00:00:00Z
            j message -from room@muc.example.com -to $::acc {
                j x -ns http://jabber.org/protocol/muc#user {
                    j $kind -from alice@example.com/phone
                }
                j x -ns jabber:x:conference -jid room@muc.example.com
                j body -body "alice invites you to the room room@muc.example.com"
            }
        }
    }
}

# The user, 2026-11-27 (0.9.0-beta12): after a restart her phone notified
# "ann@another.im invites you to the room ..." in the chat of each person
# she had invited: our own XEP-0249 invitation, sent with no id before
# 1.3.0-rc7, came back in the account archive's catch-up and was filed as
# one to us. Ours it is: outgoing, our words, no pending invitation.
test message-catchup-own-direct-invite-is-ours \
    {catch-up files our own direct invitation (from a device of ours, no id) as outgoing, never as one to us} \
    {*}$msg_common \
    -body {
        msg_catchup [dict create complete 1 messages [list [j result -ns urn:xmpp:mam:2 -id own-inv {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2024-01-01T00:00:00Z
                j message -from $::acc/desk -to bob@example.com {
                    j x -ns jabber:x:conference -jid room.chan@mux.example.com -password tok
                    j body -body "$::acc invites you to the room room.chan@mux.example.com"
                    j fallback -ns urn:xmpp:fallback:0 -for jabber:x:conference
                }
            }
        }]]]
        set m [lindex [msg_store_latest bob@example.com] end]
        list [dict get $m is_outgoing] [dict get $m content body] \
            [llength [msg_store_latest room.chan@mux.example.com?join]]
    } -result {1 {Invitation to the room room.chan@mux.example.com} 0}

# Filed by its sender, a relayed invite in the archive became a 1:1 chat
# with the room, beside the room's real `?join` chat.
test message-catchup-invite-to-room \
    {catch-up files a relayed invite in the room's ?join chat, read as the room's} \
    {*}$msg_common \
    -body {
        msg_catchup [dict create messages [list [mam_invite_result arch-inv]] \
            complete 1]
        set m [lindex [msg_store_latest room@muc.example.com?join] end]
        list [dict get $m content type] [dict get $m content inviter] \
             [llength [msg_store_latest room@muc.example.com]] \
             [llength [msg_store_latest alice@example.com]]
    } -result {invite alice@example.com 0 0}

test message-invite-live-then-catchup {an invite seen live and in catch-up is one row} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -from room@muc.example.com -to $acc {
            j stanza-id -ns urn:xmpp:sid:0 -by $::acc -id arch-inv
            j x -ns http://jabber.org/protocol/muc#user {
                j invite -from alice@example.com/phone
            }
            j body -body "alice invites you to the room room@muc.example.com"
        }]
        msg_catchup [dict create messages [list [mam_invite_result arch-inv]] \
            complete 1]
        llength [msg_store_latest room@muc.example.com?join]
    } -result 1

# Live, muc takes a relayed invite only from a room we know or the stranger
# rule admits; the archive's copy meets the same rule (review MEDIUM-6).
test message-catchup-invite-meets-the-stranger-rule \
    {catch-up drops a relayed invite from a room live would have refused, and keeps one from a room we know} \
    {*}$msg_common \
    -body {
        tacky setting set -key messages_from_strangers -value 0
        try {
            msg_catchup [dict create messages [list [mam_invite_result arch-a]] complete 1]
            set stranger [llength [msg_store_latest room@muc.example.com?join]]
            $::_client bookmarks Put [dict create jid room@muc.example.com name "" \
                autojoin 0 nick me password "" extensions ""]
            msg_catchup [dict create messages [list [mam_invite_result arch-b]] complete 1]
            list $stranger [llength [msg_store_latest room@muc.example.com?join]]
        } finally { tacky setting set -key messages_from_strangers -value 1 }
    } -result {0 1}

# Interop vm/batch-2 (libtacky issue 28): a host that opened the room's bare
# JID as a 1:1 chat paged our archive `with` the room, which holds the
# relayed invite; filed under the chat asked for, it made a "contact" chat
# with the room holding the server's invite text. The account catch-up
# files it under room?join; a 1:1 page never does.
test message-history-one-to-one-with-a-room-skips-its-invite \
    {a 1:1 history page asked of the room's bare JID never stores the room's relayed invite} \
    {*}$msg_common \
    -body {
        msg_history -chat room@muc.example.com -limit 5
        set iq [msg_last_mam_iq]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list [mam_invite_result arch-h invite $qid]] true
        list [expr {[string first room@muc.example.com $iq] >= 0}] \
             [llength [msg_store_latest room@muc.example.com]] \
             [$::_client message messagestore count room@muc.example.com message]
    } -result {1 0 0}

# libtacky issue #71: Saved messages showed another 1:1 chat's messages,
# the peer's and our replies to them, with the archive's stamps, our own
# single-ticked and that chat's calls missing -- the shape of a page of the
# account's archive filed under the chat it was asked for. A 1:1 page
# (`with` the chat's JID) speaks for that chat alone: a result between us
# and anyone else is never filed under it, whatever the archive answered.
# Every server on the rigs (ejabberd, Prosody, Openfire, MongooseIM)
# filters `with` by the peer; libtacky took their word for it, so one that
# matches `with` against both ends of a message -- and every message of an
# account's archive has the account at one end -- filled the chat with
# oneself with the whole archive.
test message-history-self-chat-keeps-another-chat-out \
    {a page of the chat with oneself files our notes and nothing between us and someone else, which stays out of every chat} \
    {*}$msg_common \
    -body {
        set me $::acc
        msg_history -chat $me -limit 10
        set iq [msg_last_mam_iq]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id s1 queryid $qid from $me/res to $me type chat body "a note" \
                stamp 2024-01-01T00:00:01Z origin_id n1] \
            [mam_result id s2 queryid $qid from alice@example.com/phone to $me type chat \
                body "from alice" stamp 2024-01-01T00:00:02Z origin_id a1] \
            [mam_result id s3 queryid $qid from $me/res to alice@example.com type chat \
                body "to alice" stamp 2024-01-01T00:00:03Z origin_id r1]] true
        list [lmap m [msg_store_latest $me] {dict get $m content body}] \
            [llength [msg_store_latest alice@example.com]]
    } -result {{{a note}} 0}

# The same for a peer's chat: a note to ourselves, or a message with a
# third party, on its page stays out of it. Our own message the archive
# keeps with no `to` (Prosody's copy of a note to ourselves has none) is
# the chat's as the archive filed it.
test message-history-peer-chat-keeps-other-chats-out \
    {a page of a 1:1 chat files that chat's messages both ways and not a note to ourselves or a third party's message} \
    {*}$msg_common \
    -body {
        set me $::acc
        msg_history -chat alice@example.com -limit 10
        set iq [msg_last_mam_iq]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id p1 queryid $qid from alice@example.com/phone to $me type chat \
                body "from alice" stamp 2024-01-01T00:00:01Z origin_id a1] \
            [mam_result id p2 queryid $qid from $me/res type chat \
                body "to alice, no to" stamp 2024-01-01T00:00:02Z origin_id r0] \
            [mam_result id p3 queryid $qid from $me/res to alice@example.com type chat \
                body "to alice" stamp 2024-01-01T00:00:03Z origin_id r1] \
            [mam_result id p4 queryid $qid from $me/res to $me type chat body "a note" \
                stamp 2024-01-01T00:00:04Z origin_id n1] \
            [mam_result id p5 queryid $qid from bob@example.com/pc to $me type chat \
                body "from bob" stamp 2024-01-01T00:00:05Z origin_id b1]] true
        lsort [lmap m [msg_store_latest alice@example.com] {dict get $m content body}]
    } -result {{from alice} {to alice} {to alice, no to}}

# A room's archive speaks for that room alone (audit S1): a chat message it
# claims is from a contact, or a groupchat from another room, is dropped
# before anything files or opens it -- never filed in the room's chat, never
# handed to omemo decryptForwarded, where it would be read under the
# contact's identity or the other room's occupant-ids.
test message-room-archive-holds-only-the-room \
    {a room's catch-up drops a result not from the room or its occupants, unopened, and keeps the room's own} \
    {*}$msg_common \
    -body {
        set ::_opened {}
        set probe {apply {{cmd op} {lappend ::_opened [lindex $cmd 5]}}}
        mock_trace add ::tacky_omemo decryptForwarded enter $probe
        try {
            set page [dict create complete 1 messages [list \
                [mam_result id r1 from alice@example.com/phone type chat body "from alice"] \
                [mam_result id r2 from other@muc.example.com/eve type groupchat body "from another room"] \
                [mam_result id r3 from room@muc.example.com/bob type groupchat body "the room's own"]]]
            tacky_room_page room@muc.example.com [dict get $page messages]
        } finally {
            mock_trace remove ::tacky_omemo decryptForwarded enter $probe
        }
        list [lmap m [msg_store_latest room@muc.example.com?join] {dict get $m content body}] \
            [llength [msg_store_latest alice@example.com]] \
            [lsort -unique [lmap n $::_opened {xsearch $n -get @from}]]
    } -result {{{the room's own}} 0 room@muc.example.com/bob}

# The first join of a room brings its newest page: what was written before
# we came is history. It counted wholly as unread, and an old line that names
# us rang (the app's known problem of 1.5.0-beta1, a Telegram forum's General).
foreach {what points unread} {
    "no read point is known" {} 0
    "another device's read point names the room" {r1} 2
} {
    test message-room-first-join-page-is-history-$unread \
        "a first join's page: $what" \
        {*}$msg_common \
        -body {
            $::_client conn configure -bound-jid $::acc/res
            $::_client conn fire_ready 0
            set items [lmap p $points { j item -id room@muc.example.com {
                j displayed -ns urn:xmpp:mds:displayed:0 { j stanza-id -ns urn:xmpp:sid:0 -id $p -by room@muc.example.com }
            } }]
            $::_client message mds OnItems 1 [j iq -type result -from $::acc { j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:mds:displayed:0 { foreach i $items { j #as-is $i } }
            } }]
            tacky_room_page room@muc.example.com [lmap i {1 2 3} {
                mam_result id r$i from room@muc.example.com/bob type groupchat body "old $i" stamp 2024-01-01T00:00:0${i}Z
            }]
            $::_client message messagestore unreadCount room@muc.example.com?join
        } -result $unread
}

# Only a first join's: a room we were in already, with nothing stored of it,
# keeps what came while we were away as unread (review of 1.5, F1). $before
# is what this device knew; the lines come behind it, dated after it.
proc first_join_points {} {
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub -ns http://jabber.org/protocol/pubsub items -get @node] eq "urn:xmpp:mds:displayed:0"} {
            set id [xsearch $st -get @id]
        }
    }
    $::_client iq feed [j iq -type result -id $id -from $::acc { j pubsub -ns http://jabber.org/protocol/pubsub {
        j items -node urn:xmpp:mds:displayed:0 { }
    } }]
}
proc first_join_lines {stamp args} {
    lmap i $args { mam_result id r$i from room@muc.example.com/bob type groupchat body "line $i" stamp $stamp }
}
proc first_join_unread {} { $::_client message messagestore unreadCount room@muc.example.com?join }
proc first_join_kept {key} { [$::_client store] module_get_text [$::_client account_id] message $key }
proc first_join_keep {key text} {
    [$::_client store] commit [list [::tacky::core::storage::op_module_put_text [$::_client account_id] message $key $text]]
}

test message-room-joined-empty-keeps-what-it-missed-unread \
    {a room joined before with nothing in it: what was written while we were away is unread} \
    {*}$msg_common -body {
        tacky_room_page room@muc.example.com {}
        $::_client conn fire_disconnect gone
        $::_client conn fire_ready 0
        first_join_points
        tacky_room_page room@muc.example.com [first_join_lines [msg_recent_stamp 1] 1 2 3]
        list [first_join_unread] [dict get [$::_client message messagestore ownRead room@muc.example.com?join] read_ts]
    } -result {3 0}

test message-room-first-page-cut-off-reads-history-alone \
    {a first join whose page a drop took: at the next, the lines from before the join are read, those since unread} \
    {*}$msg_common -body {
        $::_client conn configure -bound-jid $::acc/res
        $::_client conn fire_ready 0
        $::_client muc join -jid room@muc.example.com -nick me
        $::_client conn feed [j presence -from room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
        update
        # as if it had been an hour ago
        lassign [first_join_kept room_came/room@muc.example.com?join] at page
        first_join_keep room_came/room@muc.example.com?join [list [expr {$at - 3600000000}] $page]
        $::_client conn fire_disconnect gone
        $::_client conn clear
        $::_client conn fire_ready 0
        first_join_points
        tacky_room_page room@muc.example.com [list {*}[first_join_lines 2024-01-01T00:00:01Z 1 2] \
            {*}[first_join_lines [msg_recent_stamp 60] 3 4 5]]
        first_join_unread
    } -result 3

test message-room-known-to-an-older-store-keeps-its-page-unread \
    {a store that never kept when we came into its rooms: the page of one it has a bookmark or a subscription of is unread} \
    {*}$msg_common -body {
        set id [$::_client account_id]
        [$::_client store] commit [list \
            [::tacky::core::storage::op_pep_put $id [$::_client bare] urn:xmpp:bookmarks:1 room@muc.example.com \
                [encoding convertto utf-8 {jid room@muc.example.com autojoin 1}]] \
            [::tacky::core::storage::op_module_put_text $id mucsub other@muc.example.com {nick me events messages}]]
        $::_client conn configure -bound-jid $::acc/res
        $::_client conn fire_ready 0
        first_join_points
        tacky_room_page room@muc.example.com [first_join_lines 2024-01-01T00:00:01Z 1 2 3]
        list [first_join_unread] [lmap r {room other new} { first_join_kept room_came/$r@muc.example.com?join }]
    } -result {3 {{0 1} {0 1} {}}}

# The same by the rule of any room for a gateway's: a forum's General (the
# lobby of a MUX room the gateway serves) joined earlier and empty, or for the
# first time. Two lines wait, the second a mention of us.
proc first_join_general {results} {
    set room forum@tg.example.com
    $::_client muc join -jid $room -nick me
    foreach st [$::_client conn get_written] {
        if {[xsearch $st -get @to] eq $room && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} { set q $st }
    }
    $::_client conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name General
            foreach f {http://jabber.org/protocol/muc https://ns.another.im/mux/0 urn:xmpp:mam:2 urn:xmpp:sid:0 urn:xmpp:occupant-id:0} { j feature -var $f }
            foreach {type fields} [list https://ns.another.im/room/1 {kind forum} \
                    https://ns.another.im/mux/0#channel [list kind lobby room $room]] {
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body $type }
                    foreach {var value} $fields { j field -var $var { j value -body $value } }
                }
            }
        }
    }]
    $::_client conn feed [j presence -from $room/me {
        j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member; j status -code 110 }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
    }]
    update
    tacky_mam_answer [tacky_room_query $room] $results true
}
proc first_join_general_lines {stamp} {
    list [mam_result id g1 from forum@tg.example.com/bob type groupchat body "a line" stamp $stamp] \
        [mam_result_with g2 $stamp [j message -type groupchat -from forum@tg.example.com/bob {
            j body -body "me: look"
            j reference -ns urn:xmpp:reference:0 -type mention -begin 0 -end 2 -uri xmpp:forum@tg.example.com/me
        }]]
}
foreach {what earlier unread told} {
    "joined earlier and empty" 1 2 {{{me: look} 1}}
    "joined for the first time" 0 0 {}
} {
    test message-room-gateway-general-$unread-unread \
        "a gateway's forum's General $what: $unread of the two lines on its page are unread, and the mention is told as one or not at all" \
        {*}$msg_common -body {
            [$::_client cget -owner] setting set -key notify_floor -value 0
            set ::told {}
            tacky listen notify <Notify> {apply {{ev} { lappend ::told [list [dict get $ev -body] [dict get $ev -mention]] }}}
            $::_client conn configure -bound-jid $::acc/res
            $::_client conn fire_ready 0
            if {$earlier} {
                first_join_general {}
                $::_client conn fire_disconnect gone
                $::_client conn clear
                $::_client conn fire_ready 0
            }
            first_join_points
            first_join_general [first_join_general_lines [msg_recent_stamp 1]]
            list [$::_client message messagestore unreadCount forum@tg.example.com?join] $::told
        } -result [list $unread $told]
}

# A line of ours, written by another device, is no end of the history a first
# join brings: what others wrote after it is from before we came as well.
foreach answered {1 0} {
    test message-room-first-join-past-our-own-line-$answered \
        "a first join whose page has a line of ours and then two of others: nothing of it is unread, the read points' answer in before the page ($answered) or after it" \
        {*}$msg_common -body {
            $::_client conn configure -bound-jid $::acc/res
            $::_client conn fire_ready 0
            if {$answered} { first_join_points }
            set own [mam_result_with g0 [msg_recent_stamp 9] [j message -type groupchat -from forum@tg.example.com/me -id mine-0 {
                j body -body "my line"
                j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            }]]
            first_join_general [list $own {*}[first_join_general_lines [msg_recent_stamp 8]]]
            if {!$answered} { first_join_points }
            list [expr {[$::_client message messagestore newestOwnTs forum@tg.example.com?join] ne ""}] \
                [$::_client message messagestore unreadCount forum@tg.example.com?join]
        } -result {1 0}
}

# A MUC/Sub copy of the room's in our own archive says that the account was in
# the room before this device joined it: one of since the device's first
# session makes what followed news, one of before it is history as the rest.
foreach {what copy unread} {
    "from before this device's first session" 2024-01-01T00:00:05Z 0
    "from since this device's first session" "" 3
} {
    test message-room-first-join-with-a-subscribers-copy-$unread \
        "a first join of a room our archive has a copy of, $what" \
        {*}$msg_common -body {
            first_join_keep first_up [expr {[clock microseconds] - 86400000000}]
            $::_client conn configure -bound-jid $::acc/res
            $::_client conn fire_ready 0
            first_join_points
            if {$copy eq ""} { set copy [msg_recent_stamp 120] }
            set at [ParseTimestamp $copy]
            $::_client message messagestore store [list [dict create timestamp $at chat_jid room@muc.example.com?join \
                from_jid room@muc.example.com from_resource bob body copied server_id c1 own_id "" origin_id "" raw_xml ""]]
            $::_client message PinRoomStart room@muc.example.com?join $at
            tacky_room_page room@muc.example.com [list \
                [mam_result id c1 from room@muc.example.com/bob type groupchat body copied stamp $copy] \
                {*}[first_join_lines [expr {$unread ? [msg_recent_stamp 60] : "2024-01-01T00:00:09Z"}] 1 2]]
            first_join_unread
        } -result $unread
}

# Audit S12, the archive's side: a room's archived correction from the nick
# we now hold, with no occupant-id, is whoever held the nick then -- not us --
# so it may not correct our message; with no occupant-id to tie it to an
# author it is dropped, not stored as a message of its own.
test message-room-archive-our-nick-is-not-us \
    {a room's archived correction from our nick, naming no send of ours, does not edit our message} \
    {*}$msg_common \
    -body {
        msg_muc_join room@muc.example.com me
        msg_store [list [msg_msg chat_jid room@muc.example.com?join timestamp 5000000 \
            from_jid room@muc.example.com/me body original own_id mine-1 server_id s-mine]]
        set fix [j message -type groupchat -from room@muc.example.com/me -id eve-fix {
            j body -body forged
            j replace -ns urn:xmpp:message-correct:0 -id mine-1
        }]
        tacky_room_page room@muc.example.com \
            [list [mam_result_with s-eve 2024-01-01T00:00:00Z $fix]]
        lmap m [msg_store_latest room@muc.example.com?join] {
            list [dict get $m content body] [dict get $m own_id]
        }
    } -result {{original mine-1}}

test message-catchup-decline-dropped {catch-up drops a relayed decline} \
    {*}$msg_common \
    -body {
        msg_catchup [dict create messages \
            [list [mam_invite_result arch-dec decline]] complete 1]
        msg_rows_beside_anchor
    } -result 0

# notify alerts off <CatchupDone>, so a run that emitted per page would alert
# on page one and alert again on page two for the same chat.
test message-catchup-pages-settle-once \
    {a paged run reports each chat once, carrying every page's count} \
    {*}$msg_common \
    -body {
        set ::_done {}
        tacky listen -tag catchupdone message <CatchupDone> \
            {apply {{ev} {
                if {[dict get $ev -jid] ne ""} {
                    lappend ::_done [dict get $ev -jid] [dict get $ev -count]
                }
            }}}
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id p1 queryid $qid from alice@example.com to $acc \
                body one stamp 2024-01-01T00:01:00Z]] false
        # The continuation resumes from the page's oldest id.
        set cont [msg_last_mam_iq]
        set cursor [xsearch $cont query -ns urn:xmpp:mam:2 \
            set -ns http://jabber.org/protocol/rsm before -get body]
        set qid2 [xsearch $cont query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $cont [list \
            [mam_result id p2 queryid $qid2 from alice@example.com to $acc \
                body two stamp 2024-01-01T00:00:00Z]] true
        tacky unlisten catchupdone
        list cursor $cursor done $::_done
    } -result {cursor p1 done {alice@example.com 2}}

# =============================================================================
# Stranded sends: settle pending rows against the archive after catchup
#
# A send that reached the wire but never got an SM ack survives a restart as
# `pending`, with nothing in memory marking it in flight. The reconnect
# catchup confirms whatever the server really archived; RetryPending then
# judges the rest by the span catchup
# covered. Inside that span the archive would have shown the message and
# didn't, so the server never got it -> re-send. Older than the span the
# archive can't say either way -> fail, and let the user decide.
# =============================================================================

# 2024-01-01T00:00:00Z, the floor the fixtures below establish.
set ::floor_2024 1704067200000000
# Between that floor and now.
set ::inside_2025 1735689600000000

test message-catchup-resends-row-inside-archive-span \
    {a pending row newer than the archive floor is re-sent} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "stranded" \
            from_jid $acc own_id oid-inside server_status pending \
            encryption "" timestamp $::inside_2025]]
        set before [msg_written_messages]
        # Archive floor is 2024; the row sits above it and was not echoed.
        msg_catchup [dict create complete 0 messages [list \
            [mam_result id arch-a from bob@example.com to $acc \
                body "other" stamp 2024-01-01T00:00:00Z]]]
        set r [msg_row {own_id oid-inside}]
        list status [dict get $r server_status] reason [dict get $r fail_reason] \
            wrote [expr {[msg_written_messages] > $before}]
    } -result {status pending reason {} wrote 1}

test message-catchup-fails-row-predating-archive \
    {a pending row older than the archive floor is marked delivery-failed} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "ancient" \
            from_jid $acc own_id oid-old server_status pending \
            encryption "" timestamp 1000000]]
        set before [msg_written_messages]
        msg_catchup [dict create complete 0 messages [list \
            [mam_result id arch-b from bob@example.com to $acc \
                body "other" stamp 2024-01-01T00:00:00Z]]]
        set r [msg_row {own_id oid-old}]
        list status [dict get $r server_status] reason [dict get $r fail_reason] \
            wrote [expr {[msg_written_messages] > $before}]
    } -result {status failed reason delivery wrote 0}

# complete=1 means the page IS the whole archive, so nothing falls outside
# the evidence and age can never be the reason to give up.
test message-catchup-complete-archive-never-fails \
    {with a complete archive even an ancient row is re-sent, not failed} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "ancient" \
            from_jid $acc own_id oid-comp server_status pending \
            encryption "" timestamp 1000000]]
        msg_catchup [dict create complete 1 messages [list \
            [mam_result id arch-c from bob@example.com to $acc \
                body "other" stamp 2024-01-01T00:00:00Z]]]
        set r [msg_row {own_id oid-comp}]
        list status [dict get $r server_status] reason [dict get $r fail_reason]
    } -result {status pending reason {}}

# A failed MAM query is no evidence at all - it must not be read as proof
# that anything went undelivered.
test message-catchup-error-retries-without-failing \
    {a MAM error retries pending rows and fails none} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "ancient" \
            from_jid $acc own_id oid-err server_status pending \
            encryption "" timestamp 1000000]]
        set before [msg_written_messages]
        msg_catchup [dict create error timeout]
        set r [msg_row {own_id oid-err}]
        list status [dict get $r server_status] reason [dict get $r fail_reason] \
            wrote [expr {[msg_written_messages] > $before}]
    } -result {status pending reason {} wrote 1}

# The floor must come from EVERY archived item, not just the citizens the
# storing loop keeps. A displayless (drop-verdict) node that predates the
# citizens still proves the page reached that far back, so a row between
# the two is inside the evidence and must be re-sent rather than failed.
test message-catchup-floor-spans-displayless-nodes \
    {a displayless archive node still lowers the floor} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "mid" \
            from_jid $acc own_id oid-mid server_status pending \
            encryption "" timestamp 1500000000000000]]
        msg_catchup [dict create complete 0 messages [list \
            [mam_result id arch-d from bob@example.com to $acc \
                body "" stamp 2017-01-01T00:00:00Z] \
            [mam_result id arch-e from bob@example.com to $acc \
                body "later" stamp 2024-01-01T00:00:00Z]]]
        set r [msg_row {own_id oid-mid}]
        list status [dict get $r server_status] reason [dict get $r fail_reason]
    } -result {status pending reason {}}

# Catchup runs while the connection is live, so a message sent during the
# round-trip is in flight and owned by SM's replay queue - not ours to
# re-send or judge. Note it predates the archive floor, so without the
# in-flight check it would be judged undelivered, not merely re-sent.
test message-catchup-skips-send-made-during-catchup \
    {a row in flight on this stream is left alone} \
    {*}$msg_common \
    -body {
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_store [list [msg_msg chat_jid alice@example.com body "live" \
            from_jid $acc own_id oid-live server_status pending \
            encryption "" timestamp 1000000]]
        # Written to the current stream, awaiting its ack.
        $::_client message MarkWired oid-live
        set before [msg_written_messages]
        msg_catchup_finish_short [list \
            [mam_result id arch-f queryid $qid from bob@example.com to $acc \
                body "other" stamp 2024-01-01T00:00:00Z]]
        set r [msg_row {own_id oid-live}]
        list status [dict get $r server_status] reason [dict get $r fail_reason] \
            wrote [expr {[msg_written_messages] > $before}]
    } -result {status pending reason {} wrote 0}

# Confirmation has to win over both other outcomes: the row is settled
# before RetryPending ever looks at it, even though it predates the floor.
test message-catchup-confirmed-row-not-resent-or-failed \
    {a row the archive confirms is neither re-sent nor failed} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "landed" \
            from_jid $acc own_id oid-conf2 server_status pending \
            encryption "" timestamp 1000000]]
        set before [msg_written_messages]
        msg_catchup [dict create complete 0 messages [list \
            [mam_result id arch-g from $acc to alice@example.com \
                origin_id oid-conf2 body "landed" stamp 2024-06-01T00:00:00Z] \
            [mam_result id arch-h from bob@example.com to $acc \
                body "other" stamp 2024-01-01T00:00:00Z]]]
        set r [msg_row {own_id oid-conf2}]
        list status [dict get $r server_status] reason [dict get $r fail_reason] \
            wrote [expr {[msg_written_messages] > $before}]
    } -result {status {} reason {} wrote 0}

# The account archive holds no room traffic, so the floor can say nothing
# about a MUC send: it keeps waiting for the join instead.
test message-catchup-muc-row-defers-not-failed \
    {an old MUC row defers to the room join rather than being failed} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid room@conf.example.com?join \
            body "to room" from_jid $acc own_id oid-muc \
            server_status pending encryption "" timestamp 1000000]]
        msg_catchup [dict create complete 0 messages [list \
            [mam_result id arch-i from bob@example.com to $acc \
                body "other" stamp 2024-01-01T00:00:00Z]]]
        set r [msg_row {own_id oid-muc}]
        list status [dict get $r server_status] reason [dict get $r fail_reason]
    } -result {status pending reason {}}

# Helper: the first MAM query to $toJid that is a room's walk (no <before/>,
# which only its peek and a first join's page carry); "" if none went.
proc msg_room_walk_iq {toJid} {
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""
            && [xsearch $stanza -get @to] eq $toJid && ![mam_iq_has_rsm $stanza before]} {
            return $stanza
        }
    }
    return ""
}

# Helper: answer the latest <before/> page asked of $room (its peek) with
# $results, the archive not reaching its start unless $complete.
proc msg_room_peek {room results {complete false}} {
    set peek ""
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""
            && [xsearch $stanza -get @to] eq $room && [mam_iq_has_rsm $stanza before]} {
            set peek $stanza
        }
    }
    if {$peek eq ""} { error "no peek asked of $room" }
    set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
    msg_mam_finish $peek [lmap r $results { dict set r attrs queryid $qid; set r }] $complete
}

# A send written to the last run's stream and never acked is still pending
# after a restart, and the peer's answer to it, archived after it, is the
# newest row: the anchor. A walk from after the anchor never sees the
# send's archive copy, and RetryPending sent it a second time
# (test_omemo.tcl omemo-int-persistence). The walk starts before the
# oldest pending send instead.

# 2024-06-01T12:00:00Z: our pending send; the answer a minute later.
set ::pending_sent 1717243200000000

# A pending send of ours to alice from the last run, and alice's archived
# answer after it.
proc msg_pending_then_answer {oid} {
    $::_client omemo set_enabled -jid alice@example.com -value 0
    msg_store [list [msg_msg chat_jid alice@example.com body "question" \
        from_jid $::acc own_id $oid server_status pending encryption "" \
        timestamp $::pending_sent]]
    msg_store [list [msg_msg chat_jid alice@example.com body "answer" \
        from_jid alice@example.com/phone server_id s-answer \
        timestamp [expr {$::pending_sent + 60000000}]]]
}

# Answer a forward walk's first query as an archive holding $results in
# order would: from an `after` cursor, only what follows that id; from a
# start bound, what is stamped at or after it.
proc msg_archive_answer {iq results} {
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    set after [mam_iq_rsm $iq after]
    set start [mam_iq_field $iq start]
    set out {}
    set past [expr {$after eq ""}]
    foreach r $results {
        set id [xsearch $r -get @id]
        set stamp [xsearch $r forwarded -ns urn:xmpp:forward:0 delay -ns urn:xmpp:delay -get @stamp]
        if {$start ne "" && [ParseTimestamp $stamp] < [ParseTimestamp $start]} continue
        if {$past} {
            dict set r attrs queryid $qid
            lappend out $r
        }
        if {$id eq $after} { set past 1 }
    }
    msg_mam_finish $iq $out
}

test message-catchup-walks-from-before-a-send-pending-at-close \
    {a send pending at close whose archive copy predates the newest 1:1 id is confirmed by the walk and not sent again} \
    {*}$msg_common \
    -body {
        msg_pending_then_answer oid-close
        msg_ready
        msg_peek_empty
        set iq [msg_last_mam_iq]
        set before [msg_written_messages]
        msg_archive_answer $iq [list \
            [mam_result id s-question from $acc/res to alice@example.com \
                origin_id oid-close body "question" stamp 2024-06-01T12:00:02Z] \
            [mam_result id s-answer from alice@example.com/phone to $acc \
                body "answer" stamp 2024-06-01T12:01:00Z]]
        set r [msg_row {own_id oid-close}]
        list start [mam_iq_field $iq start] after [mam_iq_has_rsm $iq after] \
            status [dict get $r server_status] sid [dict get $r server_id] \
            resent [expr {[msg_written_messages] - $before}] \
            rows [$::_client message messagestore count alice@example.com message]
    } -result {start 2024-06-01T09:30:00Z after 0 status {} sid s-question resent 0 rows 2}

# With no stored row below the pending send to continue after, the walk
# starts from a stamp: on the server's clock, as last learnt (XEP-0202):
# an hour behind moves the bound back an hour, ahead leaves it; never
# learnt, it widens by ServerSkewWidenUs (2 h) -- as above (RVL-TCL M1).
# The offset is the one an earlier session kept: this stream's own answer
# is not in when the walk asks.
proc msg_walk_start_with_kept_offset {offUs} {
    msg_pending_then_answer oid-clock
    tacky_kept_server_offset $offUs
    msg_ready
    msg_peek_empty
    mam_iq_field [msg_last_mam_iq] start
}

test message-catchup-start-bound-is-on-the-server-clock \
    {a walk from a pending send's stamp with nothing stored below it is bounded on the server's clock as learnt, an hour behind moving it back; the server's time is asked once} \
    {*}$msg_common \
    -body {
        set start [msg_walk_start_with_kept_offset -3600000000]
        set times [llength [lmap st [$::_client conn get_written] {
            if {[xsearch $st time -ns urn:xmpp:time] eq ""} continue; set st }]]
        list $start $times
    } -result {2024-06-01T10:30:00Z 1}

test message-catchup-start-bound-ahead-is-left \
    {a walk from a pending send's stamp with nothing stored below it, our server's clock an hour ahead, starts from the stamp itself: the bound only widens} \
    {*}$msg_common \
    -body {
        msg_walk_start_with_kept_offset 3600000000
    } -result 2024-06-01T11:30:00Z

test message-catchup-resends-a-send-pending-at-close-the-archive-lacks-once \
    {a send pending at close that never reached the archive is sent once more, under the same id} \
    {*}$msg_common \
    -body {
        msg_pending_then_answer oid-lost
        msg_ready
        msg_peek_empty
        msg_archive_answer [msg_last_mam_iq] [list \
            [mam_result id s-answer from alice@example.com/phone to $acc \
                body "answer" stamp 2024-06-01T12:01:00Z]]
        set sent {}
        foreach st [$::_client conn get_written] {
            if {[dict get $st tag] eq "message" && [xsearch $st body -get body] eq "question"} {
                lappend sent [list [xsearch $st -get @id] \
                    [xsearch $st origin-id -ns urn:xmpp:sid:0 -get @id]]
            }
        }
        list sent $sent status [dict get [msg_row {own_id oid-lost}] server_status]
    } -result {sent {{oid-lost oid-lost}} status pending}

# A stamp with microseconds, XEP-0082's fraction, for $us on the clock the
# stamp is written on.
proc msg_stamp_us {us} {
    set secs [expr {$us / 1000000}]
    set frac [format %06d [expr {$us % 1000000}]]
    return "[clock format $secs -format %Y-%m-%dT%H:%M:%S -gmt 1].${frac}Z"
}

# One clock (message/stamps.tcl): a stamp our server or the archive wrote is
# the server's clock, a row's time ours, and the offset XEP-0202 measured
# (serverclock.tcl) moves one onto the other. The user's iPhone of 2026-11-18,
# two minutes fast: a sticker that came out of the catch-up sorted two
# minutes under the four messages that had come live before it
# (anotherim-swift #68).
test message-trusted-stamps-are-moved-onto-our-clock \
    {with the device's clock two minutes fast, a message our server stamped in the offline flush and one the archive stamped, both 130 s ago by our reading, are filed ten seconds ago on our clock} \
    {*}$msg_common \
    -body {
        # Learnt by an earlier session: this one's run files by it.
        tacky_kept_server_offset -120000000
        msg_ready
        set now [clock microseconds]
        set stamp [msg_stamp_us [expr {$now - 130000000}]]
        $::_client conn feed [j message -from alice@example.com/phone -to $acc/res -type chat {
            j body -body "held for us"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
        }]
        set live [dict get [msg_row {body "held for us"}] timestamp]
        msg_catchup [dict create complete 1 messages [list \
            [mam_result id s-skew from alice@example.com body "archived" stamp $stamp]]]
        set archived [dict get [msg_row {body archived}] timestamp]
        list [expr {abs($live - ($now - 10000000)) < 2000000}] \
            [expr {abs($archived - ($now - 10000000)) < 2000000}]
    } -result {1 1}

test message-catch-up-rows-sort-after-the-live-rows-they-followed \
    {with the device's clock two minutes fast, a sticker the archive stamped just after four messages that came live sorts after them, not two minutes under them} \
    {*}$msg_common \
    -body {
        tacky_kept_server_offset -120000000
        foreach n {1 2 3 4} {
            $::_client conn feed [j message -from alice@example.com/phone -to $acc/res -type chat -id live$n {
                j body -body "live $n"
            }]
        }
        # Archived now by the server's clock, 120 s behind ours; the rows
        # above came in just before.
        set at [clock microseconds]
        after 20 {set ::msg_skew_waited 1}
        vwait ::msg_skew_waited
        msg_catchup [dict create complete 1 messages [list \
            [mam_result id s-sticker from alice@example.com body "sticker" \
                stamp [msg_stamp_us [expr {$at - 120000000}]]]]]
        lmap m [msg_store_latest alice@example.com] { dict get $m content body }
    } -result {{live 1} {live 2} {live 3} {live 4} sticker}

# The offset a verdict on a moment takes (VerdictOffset: this stream's
# answer, applied to the rows or still waiting for the stream's run to
# end), in whole seconds: the measurement is off by the suite's round trip
# of a few milliseconds. "" for none.
proc msg_offset_s {{which VerdictOffset}} {
    set us [$::_client message $which]
    if {$us eq ""} { return "" }
    expr {round($us / 1e6)}
}

test message-server-offset-ignores-the-noise-of-its-measurement \
    {an offset within the deadband of none is none, and a new measurement within it of the one in hand keeps that one: rows filed across the answer stay in order} \
    {*}$msg_common \
    -body {
        set out {}
        foreach offMs {-300 -120000 -119200 -60000} {
            msg_ready
            tacky_server_time $offMs
            lappend out [msg_offset_s]
        }
        set out
    } -result {0 -120 -120 -60}

# interop#88 bug 5: an offset within the deadband of none, kept from an
# earlier build, was held against every later measurement (settled to 0,
# within the deadband of it) and never let go.
test message-server-clock-set-back-in-between-proves-nothing {an answer read before it was asked, by our own clock, is not taken: no offset of its own, and none in place of the one in hand} -body {
    list [::tacky_serverclock::settle_offset -900000000 "" -900000000] \
        [::tacky_serverclock::settle_offset -900000000 60000000 -900000000]
} -result {{} {}}

test message-server-offset-held-within-the-deadband-gives-way \
    {a kept offset of 180 ms (within the deadband of none) gives way to this session's measurement of -74 ms: the offset is none, and so is the one stored; a kept one past the deadband still holds against noise} \
    {*}$msg_common \
    -body {
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$::_client account_id] message server_offset 180000]]
        set held [$::_client message ServerOffset]
        msg_ready
        tacky_server_time -74
        set now [$::_client message VerdictOffset]
        set kept [[$::_client store] module_get_text [$::_client account_id] message server_offset]
        list $held $now $kept \
            [::tacky_serverclock::settle_offset -74000 180000] \
            [::tacky_serverclock::settle_offset 30200000 30000000] \
            [::tacky_serverclock::settle_offset -74000 -4999999] \
            [::tacky_serverclock::settle_offset 2000000 ""]
    } -result {180000 0 0 0 30000000 0 0}

# An answer that took long says no more than a range: it was written anywhere
# between the question and its reading (2026-12-25, on Openfire: written at
# once, read 13.7 s later behind the offline store's flood; its middle made
# 6.4 s of skew between two clocks that agreed, and what was filed after it
# stood that much late). $offMs is the server's clock less ours as it is, and
# $agoMs how long before the reading the answer was written, of a round trip
# of 13.7 s.
proc msg_slow_server_time {offMs agoMs} {
    tacky::clock advance 13700
    tacky_server_time [expr {$offMs - $agoMs}]
}
# A line alice wrote at $atUs by the server's clock, $offMs from ours,
# held for us and handed over now.
proc msg_held_line {body atUs offMs} {
    $::_client conn feed [j message -from alice@example.com/phone -to $::acc/res -type chat {
        j body -body $body
        j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_stamp_us [expr {$atUs + $offMs * 1000}]]
    }]
}
test message-server-offset-a-slow-answer-makes-no-skew \
    {the server's clock is ours and its answer takes 13.7 s, written at once, in the middle or at the end: no offset, and lines handed over before and after it stand at their own times, in order} \
    {*}$msg_common \
    -body {
        tacky::clock freeze
        try {
            set out {}
            foreach ago {13700 6850 0} {
                msg_ready
                set at [expr {[tacky::clock microseconds] - 3000000}]
                msg_held_line "one $ago" $at 0
                msg_slow_server_time 0 $ago
                msg_held_line "two $ago" [expr {$at + 1000000}] 0
                lappend out [$::_client message VerdictOffset] \
                    [expr {[dict get [msg_row [list body "two $ago"]] timestamp] - [dict get [msg_row [list body "one $ago"]] timestamp]}]
            }
            set out
        } finally { tacky::clock thaw }
    } -result {0 1000000 0 1000000 0 1000000}
foreach {ago edge} {0 -286 10700 -297} {
    test message-server-offset-a-slow-answer-moves-to-the-nearest-edge-$ago \
        {the server's clock five minutes behind and a slow answer: the offset is the edge of what it proves nearest to none; a quick answer puts it right, 13.7 s off or 3 s (within the deadband); it stays while a slow answer allows it} \
        {*}$msg_common \
        -body [string map [list @AGO@ $ago] {
            tacky::clock freeze
            try {
                set out {}
                msg_ready
                msg_slow_server_time -300000 @AGO@
                lappend out [msg_offset_s]
                msg_ready
                tacky_server_time -300000
                lappend out [msg_offset_s]
                msg_ready
                msg_slow_server_time -300000 @AGO@
                lappend out [msg_offset_s]
            } finally { tacky::clock thaw }
        }] -result [list $edge -300 -300]
}
test message-server-offset-a-wrong-one-kept-gives-way-to-a-quick-answer \
    {an offset of -6.4 s a former build made of a slow answer and kept: this session's quick answer lets it go, and the lines after it stand at the server's times} \
    {*}$msg_common \
    -body {
        tacky_kept_server_offset -6434000
        msg_ready
        set held [$::_client message ServerOffset]
        tacky_server_time 0
        # In force once the stream's run is over.
        msg_catchup [dict create complete 1 messages {}]
        set at [expr {[tacky::clock microseconds] - 3000000}]
        msg_held_line after $at 0
        list $held [$::_client message ServerOffset] \
            [expr {abs([dict get [msg_row {body after}] timestamp] - $at) < 1000}] \
            [[$::_client store] module_get_text [$::_client account_id] message server_offset]
    } -result {-6434000 0 1 0}

test message-server-offset-measured-during-a-run-waits-for-its-end \
    {an answer that moves the offset while the account's archive run is out is held, the run's pages filed by the offset they began with, and goes in when the run ends} \
    {*}$msg_common \
    -body {
        msg_ready
        tacky_server_time -120000
        set during [list [$::_client message ServerOffset] [$::_client message ServerOffsetFresh] \
            [msg_offset_s] [$::_client message ServerOffsetAnswered]]
        set at [clock microseconds]
        msg_catchup [dict create complete 1 messages [list \
            [mam_result id s-run from alice@example.com body "in the run" \
                stamp [msg_stamp_us $at]]]]
        set ts [dict get [msg_row {body "in the run"}] timestamp]
        list $during [expr {abs($ts - $at) < 2000000}] \
            [msg_offset_s ServerOffset] [$::_client message ServerOffsetFresh]
    } -result {{{} 0 -120 1} 1 -120 1}

test message-server-offset-past-the-bound-is-not-believed \
    {an answer thirteen hours from our clock (a server writing its local time as UTC) is not believed, measured or kept} \
    {*}$msg_common \
    -body {
        msg_ready
        tacky_server_time [expr {13 * 3600 * 1000}]
        set measured [list [$::_client message ServerOffset] [$::_client message ServerOffsetFresh]]
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$::_client account_id] message server_offset [expr {13 * 3600 * 1000000}]]]
        msg_ready
        list $measured [$::_client message ServerOffset]
    } -result {{{} 0} {}}

test message-server-time-is-asked-at-every-fresh-stream \
    {a fresh <Ready> asks our server its XEP-0202 time at once, with no archive walk from a stamp to ask for it, and once} \
    {*}$msg_common \
    -body {
        msg_ready
        lmap st [$::_client conn get_written] {
            if {[xsearch $st time -ns urn:xmpp:time] eq ""} continue
            list [xsearch $st -get @type] [expr {[xsearch $st -get @to] eq [jid domain $::acc]}]
        }
    } -result {{get 1}}

test message-catchup-walks-from-the-anchor-id-with-only-a-newer-pending-send \
    {a send pending since well after the anchor leaves the walk on the anchor's id} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "answer" \
            from_jid alice@example.com/phone server_id s-answer timestamp $::pending_sent]]
        msg_store [list [msg_msg chat_jid alice@example.com body "later" \
            from_jid $::acc own_id oid-later server_status pending encryption "" \
            timestamp [expr {$::pending_sent + 7200000000}]]]
        msg_ready
        msg_peek_empty
        set iq [msg_last_mam_iq]
        list [mam_iq_rsm $iq after] [mam_iq_field $iq start]
    } -result {s-answer {}}

# An OMEMO send parked for keys never left the device, so the archive holds
# no copy of it to confirm: walking from before it read the whole archive
# since it at every connect (a week, 36 MB, at a wake; the user,
# 2026-10-18). The walk stays on the anchor's id.
proc msg_parked {oid chat ts} {
    msg_store [list [msg_msg chat_jid $chat body "parked" from_jid $::acc \
        own_id $oid server_status pending encryption omemo timestamp $ts]]
}

test message-catchup-walks-from-the-anchor-id-past-a-send-that-never-left \
    {an OMEMO send parked for keys a week before the anchor does not move the walk's start} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "answer" \
            from_jid alice@example.com/phone server_id s-answer timestamp $::pending_sent]]
        msg_parked oid-parked bob@example.com [expr {$::pending_sent - 7 * 86400000000}]
        msg_ready
        msg_peek_empty
        set iq [msg_last_mam_iq]
        list [mam_iq_rsm $iq after] [mam_iq_field $iq start]
    } -result {s-answer {}}

test message-catchup-parked-send-not-failed-by-archive-floor \
    {a parked send older than an incomplete walk's floor is tried again, not failed as undelivered} -constraints omemoBuilt \
    {*}$msg_common \
    -body {
        msg_parked oid-parked bob@example.com 1000000
        $::_client message RetryPending [expr {$::pending_sent}] 0
        set r [msg_row {own_id oid-parked}]
        list [dict get $r server_status] [dict get $r fail_reason]
    } -result {pending {}}

test message-parked-send-fails-after-three-connects \
    {a send still parked for keys at the third connect fails as encrypt} -constraints omemoBuilt \
    {*}$msg_common \
    -body {
        msg_parked oid-parked bob@example.com 1000000
        set seen {}
        for {set i 0} {$i < 3} {incr i} {
            $::_client message RetryPending "" 1
            set r [msg_row {own_id oid-parked}]
            lappend seen [dict get $r server_status]/[dict get $r fail_reason]
        }
        set seen
    } -result {pending/ pending/ failed/encrypt}

test message-parked-send-young-stays-pending \
    {a send parked for keys less than ten minutes ago is not failed however many connects find it} -constraints omemoBuilt \
    {*}$msg_common \
    -body {
        msg_parked oid-young bob@example.com [clock microseconds]
        for {set i 0} {$i < 5} {incr i} { $::_client message RetryPending "" 1 }
        dict get [msg_row {own_id oid-young}] server_status
    } -result {pending}

test message-parked-send-retry-starts-the-count-again \
    {the user's retry of a parked send gives it three more connects} -constraints omemoBuilt \
    {*}$msg_common \
    -body {
        msg_parked oid-parked bob@example.com 1000000
        $::_client message RetryPending "" 1
        $::_client message RetryPending "" 1
        $::_client message retry -chat bob@example.com -id [row_id_of $::_client bob@example.com 1000000]
        $::_client message RetryPending "" 1
        $::_client message RetryPending "" 1
        dict get [msg_row {own_id oid-parked}] server_status
    } -result {pending}

test message-omemo-switched-off-fails-parked-sends \
    {switching OMEMO off for a chat fails its sends parked for keys, and only those} \
    {*}$msg_common \
    -body {
        msg_parked oid-bob bob@example.com 1000000
        msg_parked oid-wired bob@example.com 2000000
        $::_client message MarkWired oid-wired
        msg_parked oid-carol carol@example.com 3000000
        msg_store [list [msg_msg chat_jid bob@example.com body "clear" from_jid $::acc \
            own_id oid-clear server_status pending encryption "" timestamp 4000000]]
        $::_client omemo set_enabled -jid bob@example.com -value 0
        lmap oid {oid-bob oid-wired oid-carol oid-clear} {
            set r [msg_row [list own_id $oid]]
            string cat [dict get $r server_status] / [dict get $r fail_reason]
        }
    } -result {failed/encrypt pending/ pending/ pending/}

test message-omemo-switched-off-fails-a-rooms-parked-sends \
    {switching OMEMO off for a room fails the room's sends parked for keys} \
    {*}$msg_common \
    -body {
        msg_parked oid-room room@conf.example.com?join 1000000
        $::_client omemo set_enabled -jid room@conf.example.com?join -value 0
        set r [msg_row {own_id oid-room}]
        list [dict get $r server_status] [dict get $r fail_reason]
    } -result {failed encrypt}

# How many message stanzas carrying $body went to $to.
proc msg_sent_to {to body} {
    set n 0
    foreach s [$::_client conn get_written] {
        if {[dict get $s tag] eq "message" && [xsearch $s -get @to] eq $to
            && [xsearch $s body -get body] eq $body} { incr n }
    }
    return $n
}

# The room equivalent: the room's own walk starts before the send pending
# at close, and the retry waits for that walk to settle.

proc msg_room_pending_then_newer {oid} {
    $::_client omemo set_enabled -jid room@conf.example.com -value 0
    msg_store [list [msg_msg chat_jid room@conf.example.com?join body "to room" \
        from_jid $::acc own_id $oid server_status pending encryption "" \
        timestamp $::pending_sent]]
    msg_store [list [msg_msg chat_jid room@conf.example.com?join body "newer" \
        from_jid room@conf.example.com/bob server_id r-newer \
        timestamp [expr {$::pending_sent + 60000000}]]]
}

test message-room-walk-confirms-a-send-pending-at-close \
    {a room send pending at close whose copy predates the room's newest id is confirmed by the room's walk and not sent again} \
    {*}$msg_common \
    -body {
        msg_room_pending_then_newer oid-room
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@conf.example.com me
        msg_room_peek room@conf.example.com [list \
            [mam_result id r-peek from room@conf.example.com/bob type groupchat \
                body "newest" stamp 2024-06-01T12:05:00Z]]
        set iq [msg_room_walk_iq room@conf.example.com]
        set early [msg_sent_to room@conf.example.com "to room"]
        msg_archive_answer $iq [list \
            [mam_result id r-mine from room@conf.example.com/me type groupchat \
                origin_id oid-room body "to room" stamp 2024-06-01T12:00:02Z] \
            [mam_result id r-newer from room@conf.example.com/bob type groupchat \
                body "newer" stamp 2024-06-01T12:01:00Z]]
        list start [mam_iq_field $iq start] after [mam_iq_has_rsm $iq after] \
            early $early sent [msg_sent_to room@conf.example.com "to room"] \
            status [dict get [msg_row {own_id oid-room}] server_status]
    } -result {start 2024-06-01T09:30:00Z after 0 early 0 sent 0 status {}}

# A room line the server acked, whose refusal by the room (its rate) came
# with the app dead: the row says sent, the archive has none
# (message/roomlost.tcl). The rows are of a minute ago; ROWS: {id body ?key
# value ...?}. $page: the archive's answer, "" for none; {ID ...} ours in it.
proc msg_room_lost {rows page {complete true} {error 0}} {
    set room room@conf.example.com
    set at [expr {[clock microseconds] - 60000000}]
    set was $::tacky_message_roomlost::WaitMs
    set ::tacky_message_roomlost::WaitMs 20
    try {
        $::_client omemo set_enabled -jid $room -value 0
        foreach r $rows {
            msg_store [list [msg_msg chat_jid $room?join body [lindex $r 1] from_jid $room/me \
                own_id [lindex $r 0] server_status "" encryption "" timestamp [incr at 1000] {*}[lrange $r 2 end]]]
        }
        msg_ready
        msg_catchup_finish {}
        msg_muc_join $room me
        msg_muc_there $room
        msg_room_peek $room {} true
        set before [llength [$::_client conn get_written]]
        set ::_tick 0; after 80 {set ::_tick 1}; vwait ::_tick
        set q ""
        foreach st [lrange [$::_client conn get_written] $before end] {
            if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [xsearch $st -get @to] eq $room} { set q $st }
        }
        if {$q eq ""} { return unasked }
        if {$error} {
            $::_client conn feed [j iq -type error -from $room -id [xsearch $q -get @id] {
                j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        } else {
            set qid [xsearch $q query -ns urn:xmpp:mam:2 -get @queryid]
            msg_mam_finish $q [lmap id $page {
                mam_result queryid $qid id r-$id from $room/me type groupchat origin_id $id body "line $id" \
                    stamp [clock format [clock seconds] -gmt 1 -format %Y-%m-%dT%H:%M:%SZ]
            }] $complete
        }
        set ::_tick 0; after 60 {set ::_tick 1}; vwait ::_tick
        lmap r $rows { list [lindex $r 0] [msg_sent_to $room [lindex $r 1]] [dict get [msg_row [list own_id [lindex $r 0]]] server_status] }
    } finally {
        set ::tacky_message_roomlost::WaitMs $was
    }
}

test message-room-line-acked-and-refused-while-dead-goes-again \
    {of three lines of ours acked before the restart and never shown, the one the room's archive does not have, though it has the others, is sent once more; those it has are not} \
    {*}$msg_common -body {
        msg_room_lost {{l1 one} {l2 two} {l3 three}} {l1 l3}
    } -result {{l1 0 {}} {l2 1 pending} {l3 0 {}}}

test message-room-line-not-surely-missing-stays-sent \
    {no line goes again on an archive not read to its end, one that has no line of ours under our own id, or one that answers with an error} \
    {*}$msg_common -body {
        msg_room_lost {{l1 one} {l2 two}} {l1} false
    } -result {{l1 0 {}} {l2 0 {}}}

test message-room-line-in-a-room-with-ids-of-its-own-stays-sent \
    {an archive with none of our ids says nothing of a line of ours} \
    {*}$msg_common -body {
        msg_room_lost {{l1 one} {l2 two}} {other}
    } -result {{l1 0 {}} {l2 0 {}}}

test message-room-line-with-the-archive-failing-stays-sent \
    {an error of the room's archive says nothing of a line of ours} \
    {*}$msg_common -body {
        msg_room_lost {{l1 one} {l2 two}} {} true 1
    } -result {{l1 0 {}} {l2 0 {}}}

test message-room-line-shown-failed-retracted-or-old-is-not-looked-for \
    {the archive is not asked for a line the room has shown (its server id), one that failed, one taken back or one of days ago} \
    {*}$msg_common -body {
        msg_room_lost [list {l1 one server_id s1} {l2 two server_status failed} {l3 three retracted 1} \
            [list l4 four timestamp [expr {[clock microseconds] - 3 * 86400 * 1000000}]]] {}
    } -result unasked

# A room whose archive did not take a line (off for a while, or a write that
# failed) reflects it without a stanza-id: everyone has seen it. Two lines
# of ours, the first shown with an id, the second as $echo says; then a new
# stream, and the room's archive has the first alone: how often the second
# and the first went.
proc msg_room_shown_without_id {echo} {
    set room room@conf.example.com
    set was $::tacky_message_roomlost::WaitMs
    set ::tacky_message_roomlost::WaitMs 20
    try {
        $::_client omemo set_enabled -jid $room -value 0
        msg_ready
        msg_catchup_finish {}
        msg_muc_join $room me
        msg_muc_there $room
        msg_room_peek $room {} true
        foreach b {one two} {
            tacky message send -acc $::acc -chat $room?join -body $b
            update
            set id($b) [dict get [msg_row [list body $b]] own_id]
            $::_client message ConfirmOwnIds $id($b)
            if {$b eq "two" && !$echo} continue
            $::_client conn feed [j message -type groupchat -from $room/me -id $id($b) {
                j body -body $b
                j origin-id -ns urn:xmpp:sid:0 -id $id($b)
                if {$b eq "one"} { j stanza-id -ns urn:xmpp:sid:0 -by $room -id r-one }
            }]
            update
        }
        msg_ready
        msg_catchup_finish {}
        msg_muc_join $room me
        msg_muc_there $room
        set ::_tick 0; after 80 {set ::_tick 1}; vwait ::_tick
        set n 0
        while {[incr n] < 6} {
            foreach st [$::_client conn get_written] {
                if {[xsearch $st query -ns urn:xmpp:mam:2] eq "" || [xsearch $st -get @to] ne $room || [tacky_mam_answered $st]} continue
                msg_mam_finish $st [list [mam_result id r-one from $room/me type groupchat origin_id $id(one) body one \
                    stamp [clock format [clock seconds] -gmt 1 -format %Y-%m-%dT%H:%M:%SZ]]] true
            }
            set ::_tick 0; after 40 {set ::_tick 1}; vwait ::_tick
        }
        list two [msg_sent_to $room two] one [msg_sent_to $room one] status [dict get [msg_row {body two}] server_status]
    } finally {
        set ::tacky_message_roomlost::WaitMs $was
    }
}

test message-room-line-shown-without-a-stanza-id-does-not-go-again \
    {a line of ours the room reflected without a stanza-id, and whose archive has our other line and not this one, is not sent again on the next new stream} \
    {*}$msg_common -body { msg_room_shown_without_id 1 } -result {two 1 one 1 status {}}

test message-room-line-acked-and-never-shown-goes-again-on-a-new-stream \
    {the same line acked by the server and never shown is sent again} \
    {*}$msg_common -body { msg_room_shown_without_id 0 } -result {two 2 one 1 status pending}

# Where a line sent again after a restart stands (ROBOTS.md, "A line sent
# again"): in a room where the room has it, for everyone; in a 1:1 chat where
# its writer put it, until and unless the archive's copy confirms it.
test message-room-line-sent-again-stands-where-the-room-has-it \
    {the line that went again after the restart stands, once the room shows it, after the one written later, as in the room's archive} \
    {*}$msg_common -body {
        msg_room_lost {{l1 one} {l2 two} {l3 three}} {l1 l3}
        $::_client conn feed [j message -type groupchat -id l2 -from room@conf.example.com/me {
            j body -body two
            j origin-id -ns urn:xmpp:sid:0 -id l2
            j stanza-id -ns urn:xmpp:sid:0 -id r-l2 -by room@conf.example.com
        }]
        lmap m [msg_store_latest room@conf.example.com?join] { dict get $m content body }
    } -result {one three two}

test message-one-to-one-line-sent-again-keeps-its-writers-place \
    {the server's ack of a line sent again after the restart leaves it above the answer written later, and so does the archive's copy, stamped when it went} \
    {*}$msg_common -body {
        msg_pending_then_answer oid-1
        msg_ready
        msg_catchup_finish {}
        msg_mam_finish [msg_last_mam_iq] {}
        set sent [msg_sent_to alice@example.com question]
        $::_client message ConfirmOwnIds oid-1
        msg_catchup [dict create complete 1 messages [list [mam_result id s-again from $::acc/res to alice@example.com \
            origin_id oid-1 body question stamp 2024-06-01T12:10:00Z]]]
        list $sent [lmap m [msg_store_latest alice@example.com] { list [dict get $m content body] [dict get $m server_status] }]
    } -result {1 {{question {}} {answer {}}}}

# A line that came live stands at its arrival, a moment after the archive's
# stamp of it: what only the archive brings of that moment stood above it.
test message-room-walk-keeps-the-archives-order-beside-live-lines \
    {the lines pending at close and another's, archived within the arrival lag of three shown live, stand after them, in the archive's order; one past them keeps its stamp} \
    {*}$msg_common -body {
        set room room@conf.example.com
        $::_client omemo set_enabled -jid $room -value 0
        set us $::pending_sent
        foreach {id body ms} {o1 one 300 o2 two 350 o3 three 400} {
            msg_store [list [msg_msg chat_jid $room?join body $body from_jid $room/me own_id $id server_id r-$id \
                server_status "" encryption "" timestamp [expr {$us + $ms * 1000}]]]
        }
        foreach {id body ms} {o4 four 200 o5 five 210} {
            msg_store [list [msg_msg chat_jid $room?join body $body from_jid $::acc own_id $id \
                server_status pending encryption "" timestamp [expr {$us + $ms * 1000}]]]
        }
        msg_ready
        msg_catchup_finish {}
        msg_muc_join $room me
        msg_room_peek $room [list [mam_result id r-peek from $room/bob type groupchat body newest stamp 2024-06-01T12:05:00Z]]
        msg_archive_answer [msg_room_walk_iq $room] [concat [lmap {id body} {o1 one o2 two o3 three o4 four} {
            mam_result id r-$id from $room/me type groupchat origin_id $id body $body stamp 2024-06-01T12:00:00Z
        }] [list [mam_result id r-bob from $room/bob type groupchat body bobs stamp 2024-06-01T12:00:00Z] \
            [mam_result id r-o5 from $room/me type groupchat origin_id o5 body five stamp 2024-06-01T12:00:00Z] \
            [mam_result id r-next from $room/bob type groupchat body next stamp 2024-06-01T12:00:01Z]]]
        lmap m [msg_store_latest $room?join] { list [dict get $m content body] [expr {[dict get $m timestamp] - $us}] }
    } -result {{one 300000} {two 350000} {three 400000} {four 400001} {bobs 400002} {five 400003} {next 1000000} {newest 300000000}}

# An archive stamping milliseconds (Openfire's) gives a burst one stamp, and the
# edge of a page falls inside it: the row below the peek's was kept for the next
# line at the stamp the archive gave it, not at the one it was stored at.
test message-room-walk-puts-a-burst-below-the-peeks-line-of-its-stamp \
    {lines of one millisecond, the last of them on the newest page and the others on the walk's, stand in the archive's order} \
    {*}$msg_common -body {
        set room room@conf.example.com
        set at {type groupchat stamp 2024-06-01T12:00:00.500Z}
        msg_store [list [msg_msg chat_jid $room?join from_jid $room/bob server_id r0 body zero timestamp 1717243140000000]]
        msg_ready
        msg_catchup_finish {}
        msg_muc_join $room me
        msg_room_peek $room [list [mam_result id r4 from $room/bob body four {*}$at] [mam_result id r5 from $room/bob body five {*}$at]]
        msg_mam_finish [msg_room_walk_iq $room] [lmap {id body} {r1 one r2 two r3 three} { mam_result id $id from $room/bob body $body {*}$at }]
        lmap m [msg_store_latest $room?join] { dict get $m content body }
    } -result {zero one two three four five}

test message-first-walk-puts-a-burst-below-the-later-pages-line-of-its-stamp \
    {the first walk reads the newest page first: the lines of one millisecond on the page before it stand below that page's, in the archive's order} \
    {*}$msg_common -body {
        set at [list from alice@example.com/phone to $::acc stamp [regsub {Z$} [msg_recent_stamp 300] .500Z]]
        msg_ready
        msg_mam_finish [msg_last_mam_iq] [list [mam_result id s4 body four {*}$at] [mam_result id s5 body five {*}$at]] false
        msg_mam_finish [msg_last_mam_iq] [lmap {id body} {s1 one s2 two s3 three} { mam_result id $id body $body {*}$at }] true
        lmap m [msg_store_latest alice@example.com] { dict get $m content body }
    } -result {one two three four five}

# PA1 #12 of the r14 audit: an origin-id is its sender's to choose.
test message-room-walk-leaves-a-pending-send-another-occupants-copy-names \
    {another occupant's archived message carrying the origin-id of a send of ours pending at close does not confirm it: the row stays pending, keeps no stanza-id of theirs, and theirs is a row of its own} \
    {*}$msg_common \
    -body {
        msg_room_pending_then_newer oid-room-x
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@conf.example.com me
        msg_room_peek room@conf.example.com [list \
            [mam_result id r-peek from room@conf.example.com/bob type groupchat \
                body "newest" stamp 2024-06-01T12:05:00Z]]
        set iq [msg_room_walk_iq room@conf.example.com]
        msg_archive_answer $iq [list \
            [mam_result id r-theirs from room@conf.example.com/mallory type groupchat \
                origin_id oid-room-x body "to room" stamp 2024-06-01T12:00:02Z] \
            [mam_result id r-newer from room@conf.example.com/bob type groupchat \
                body "newer" stamp 2024-06-01T12:01:00Z]]
        set mine [msg_row {own_id oid-room-x}]
        set theirs [msg_row {server_id r-theirs}]
        list [dict get $mine server_status] [dict get $mine server_id] \
            [dict get $theirs own_id] [dict get $theirs from_jid]
    } -result {pending {} {} room@conf.example.com/mallory}

# RV26 L18: a copy under the nick the send went out under is ours, though we
# hold another nick now and the room vouches for no ids.
test message-room-walk-confirms-a-pending-send-under-the-nick-it-went-with \
    {a room send pending at close, sent as "old", is confirmed by its archived copy from room/old once we are "me" there, and not sent again} \
    {*}$msg_common \
    -body {
        $::_client omemo set_enabled -jid room@conf.example.com -value 0
        msg_store [list [msg_msg chat_jid room@conf.example.com?join body "to room" \
            from_jid room@conf.example.com/old own_id oid-old server_status pending encryption "" \
            timestamp $::pending_sent]]
        msg_store [list [msg_msg chat_jid room@conf.example.com?join body "newer" \
            from_jid room@conf.example.com/bob server_id r-newer \
            timestamp [expr {$::pending_sent + 60000000}]]]
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@conf.example.com me
        msg_room_peek room@conf.example.com [list \
            [mam_result id r-peek from room@conf.example.com/bob type groupchat \
                body "newest" stamp 2024-06-01T12:05:00Z]]
        set iq [msg_room_walk_iq room@conf.example.com]
        msg_archive_answer $iq [list \
            [mam_result id r-old from room@conf.example.com/old type groupchat \
                origin_id oid-old body "to room" stamp 2024-06-01T12:00:02Z] \
            [mam_result id r-newer from room@conf.example.com/bob type groupchat \
                body "newer" stamp 2024-06-01T12:01:00Z]]
        set mine [msg_row {own_id oid-old}]
        list [dict get $mine server_status] [dict get $mine server_id] \
            [msg_sent_to room@conf.example.com "to room"]
    } -result {{} r-old 0}

test message-room-walk-from-a-pending-send-with-the-server-clock-behind \
    {a room's peek whose rows the server stamped an hour behind our clock, below a pending send's walk start, still leaves the walk to read from that start: the two clocks say nothing of order} \
    {*}$msg_common \
    -body {
        msg_room_pending_then_newer oid-room-behind
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@conf.example.com me
        msg_room_peek room@conf.example.com [list \
            [mam_result id r-peek from room@conf.example.com/bob type groupchat \
                body "newest" stamp 2024-06-01T11:05:00Z]]
        set iq [msg_room_walk_iq room@conf.example.com]
        list [expr {$iq ne ""}] [mam_iq_field $iq start] \
            [llength [$::_client message messagestore hole list room@conf.example.com?join]]
    } -result {1 2024-06-01T09:30:00Z 1}

# RVL-TCL M1: a walk from a pending send's stamp (our clock) bounded by
# `start` lost what a server further behind than the margin had stamped
# below the bound: the walk came back complete and its settle swept the
# holes. With a stored row at or below the stamp the walk continues after
# that row's id instead, so the archive's order decides, not its clock.
test message-catchup-walks-after-a-stored-row-below-a-pending-send \
    {a send pending at close with a stored row an hour or more below it: the walk continues after that row's id, and a message the server stamped an hour behind, under the old start bound, is stored} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid bob@example.com body "older" \
            from_jid bob@example.com/phone server_id s-older \
            timestamp [expr {$::pending_sent - 7200000000}]]]
        msg_pending_then_answer oid-behind
        msg_ready
        msg_peek_empty
        set iq [msg_last_mam_iq]
        # The server's clock an hour behind ours: our send at 12:00 is
        # stamped 11:00, bob's message after it 11:10 -- below the 11:30
        # a start bound would have asked from.
        msg_archive_answer $iq [list \
            [mam_result id s-older from bob@example.com/phone to $acc \
                body "older" stamp 2024-06-01T09:00:00Z] \
            [mam_result id s-question from $acc/res to alice@example.com \
                origin_id oid-behind body "question" stamp 2024-06-01T11:00:02Z] \
            [mam_result id s-gap from bob@example.com/phone to $acc \
                body "in the gap" stamp 2024-06-01T11:10:00Z] \
            [mam_result id s-answer from alice@example.com/phone to $acc \
                body "answer" stamp 2024-06-01T12:01:00Z]]
        list after [mam_iq_rsm $iq after] start [mam_iq_field $iq start] \
            gap [expr {[msg_row {server_id s-gap}] ne ""}] \
            status [dict get [msg_row {own_id oid-behind}] server_status]
    } -result {after s-older start {} gap 1 status {}}

test message-room-walk-after-a-stored-row-below-a-pending-send \
    {a room send pending at close with a stored room row below it: the room's peek bounded from that row finds no id of it and the walk continues after it, not from our clock's stamp} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid room@conf.example.com?join body "older" \
            from_jid room@conf.example.com/bob server_id r-older \
            timestamp [expr {$::pending_sent - 7200000000}]]]
        msg_room_pending_then_newer oid-room-row
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@conf.example.com me
        set peek ""
        foreach st [$::_client conn get_written] {
            if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [mam_iq_has_rsm $st before]
                    && [xsearch $st -get @to] eq "room@conf.example.com"} { set peek $st }
        }
        msg_room_peek room@conf.example.com [list \
            [mam_result id r-peek from room@conf.example.com/bob type groupchat \
                body "newest" stamp 2024-06-01T11:05:00Z]]
        set iq [msg_room_walk_iq room@conf.example.com]
        list peekStart [mam_iq_field $peek start] \
            after [mam_iq_rsm $iq after] start [mam_iq_field $iq start]
    } -result {peekStart 2024-06-01T09:55:00Z after r-older start {}}

test message-room-walk-reads-no-row-by-own-id-without-a-pending-send \
    {a room's walk with no send of ours pending in the room reads no row by its results' ids, and one with a send pending does} \
    {*}$msg_common \
    -body {
        set ::_byOwn 0
        set probe {apply {{cmd op} { incr ::_byOwn }}}
        mock_trace add ::tacky_messagestore rowByOwnId enter $probe
        try {
            msg_ready
            msg_catchup_finish {}
            msg_muc_join quiet@conf.example.com me
            msg_archive_answer [mam_iq_to quiet@conf.example.com] [list \
                [mam_result id q1 from quiet@conf.example.com/bob type groupchat \
                    origin_id o-q1 body "one" stamp 2024-06-01T12:01:00Z]]
            set quiet $::_byOwn
            msg_room_pending_then_newer oid-room-probe
            msg_muc_join room@conf.example.com me
            msg_archive_answer [mam_iq_to room@conf.example.com] [list \
                [mam_result id r-x from room@conf.example.com/me type groupchat \
                    origin_id o-x body "two" stamp 2024-06-01T12:01:30Z]]
        } finally {
            mock_trace remove ::tacky_messagestore rowByOwnId enter $probe
        }
        list $quiet [expr {$::_byOwn > 0}] [llength [msg_store_latest quiet@conf.example.com?join]]
    } -result {0 1 1}

test message-room-walk-resends-a-send-pending-at-close-the-room-lacks-once \
    {a room send pending at close that the room never got goes out once its walk settles} \
    {*}$msg_common \
    -body {
        msg_room_pending_then_newer oid-room-lost
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@conf.example.com me
        msg_muc_there room@conf.example.com
        msg_room_peek room@conf.example.com [list \
            [mam_result id r-newer from room@conf.example.com/bob type groupchat \
                body "newer" stamp 2024-06-01T12:01:00Z]]
        set early [msg_sent_to room@conf.example.com "to room"]
        msg_archive_answer [msg_room_walk_iq room@conf.example.com] [list \
            [mam_result id r-newer from room@conf.example.com/bob type groupchat \
                body "newer" stamp 2024-06-01T12:01:00Z]]
        list early $early sent [msg_sent_to room@conf.example.com "to room"]
    } -result {early 0 sent 1}

# In-flight is per-connection state held in memory, so a row left pending
# by a previous run can never look in flight - there is nothing to reset.
test message-previous-run-row-not-in-flight \
    {a pending row from a previous run is not treated as in flight} \
    {*}$msg_common \
    -body {
        # Freshly constructed module, as at process start.
        msg_store [list [msg_msg chat_jid alice@example.com body "p" \
            from_jid $acc own_id oid-prev server_status pending \
            timestamp 1000000]]
        $::_client message IsWired oid-prev
    } -result 0

# ...and a row written to an earlier stream without SM stops being in
# flight when a fresh <Ready> arrives, so it becomes retryable again:
# nothing kept it. This is the stranding regression: it used to stay
# marked and be skipped forever.
test message-fresh-ready-releases-previous-stream \
    {a row written to an earlier stream without SM is released by the next fresh Ready} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "s" \
            from_jid $acc own_id oid-strand server_status pending \
            timestamp 1000000]]
        msg_ready
        $::_client message MarkWired oid-strand
        set duringStream [$::_client message IsWired oid-strand]
        msg_ready
        list during $duringStream after [$::_client message IsWired oid-strand]
    } -result {during 1 after 0}

# A row the session holds under SM stays in flight across a fresh <Ready>:
# the session replays its unacknowledged queue onto the new stream itself
# (a refused resume), so RetryPending must not send
# it a second time. It leaves when an ack covers it.
test message-fresh-ready-keeps-sm-held \
    {a row SM holds is not resent by the catch-up after a fresh Ready, and an ack releases it} \
    {*}$msg_common \
    -body {
        $::_client conn set_sm 1
        msg_ready
        msg_store [list [msg_msg chat_jid alice@example.com body "h" \
            from_jid $acc own_id oid-held server_status pending \
            timestamp 1000000]]
        $::_client message MarkWired oid-held
        msg_ready
        set kept [$::_client message IsWired oid-held]
        $::_client message RetryPending "" 1
        set resent [msg_written_messages]
        $::_client message OnSmAck -stanzas [list [::tacky::core::xml::parse \
            "<message xmlns='jabber:client' id='oid-held' to='alice@example.com'/>"]]
        list kept $kept resent $resent after [$::_client message IsWired oid-held]
    } -result {kept 1 resent 0 after 0}

# Queued while there was no stream: the session drains it onto the next one,
# so a fresh <Ready> onto a stream with SM keeps it in flight.
test message-fresh-ready-keeps-queued-before-stream \
    {a row sent before any stream is held across the first fresh Ready with SM} \
    {*}$msg_common \
    -body {
        $::_client conn set_sm 1
        $::_client message MarkWired oid-queued
        msg_ready
        $::_client message IsWired oid-queued
    } -result 1

# =============================================================================
# Envelope-first dedup: messagestore reconcile
# =============================================================================

# A pending send echoed back by the archive is confirmed on its envelope
# alone: flipped to received, server_id captured, timestamp relocated to
# the server value - no decrypt, no duplicate row.
test message-reconcile-confirms-pending \
    {reconcile flips a pending send by own_id, captures server_id, relocates ts} \
    {*}$msg_common -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "hi" \
            from_jid $acc own_id oid-r1 server_status pending \
            encryption omemo timestamp 1000000]]
        set v [$::_client message messagestore reconcile \
            alice@example.com srv-r1 oid-r1 oid-r1 5000000]
        set rows [msg_store_latest alice@example.com]
        list verdict [dict get $v verdict] \
            nrows [llength $rows] \
            status [dict get [lindex $rows 0] server_status] \
            sid [dict get [lindex $rows 0] server_id] \
            ts [dict get [lindex $rows 0] timestamp]
    } -result {verdict confirmed nrows 1 status {} sid srv-r1 ts 5000000}

# A match against a row we already hold (not pending) is a duplicate: drop
# it, never decrypt.
test message-reconcile-duplicate-on-citizen \
    {reconcile reports duplicate for a non-pending row} \
    {*}$msg_common -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "hi" \
            from_jid bob@example.com/x server_id srv-r2 server_status ""]]
        dict get [$::_client message messagestore reconcile \
            alice@example.com srv-r2 "" "" 5000000] verdict
    } -result {duplicate}

test message-reconcile-new-when-no-match \
    {reconcile reports new when no id matches} \
    {*}$msg_common -body {
        dict get [$::_client message messagestore reconcile \
            alice@example.com srv-missing "" "" 5000000] verdict
    } -result {new}

# An id-less stanza always falls through to new; store's content-based
# dedup is the backstop for those (IRC-bridge messages etc.).
test message-reconcile-new-when-idless \
    {reconcile reports new for an id-less stanza} \
    {*}$msg_common -body {
        dict get [$::_client message messagestore reconcile \
            alice@example.com "" "" "" 5000000] verdict
    } -result {new}

# The archive's id of a 1:1 send the SM ack confirmed. The ack carries no
# id, so until the archive's copy comes back the row has none; the copy
# gives it one, and nothing else of the row changes.

# Helper: a 1:1 send to alice, confirmed by the SM ack; answers its row.
proc msg_acked_send {body} {
    $::_client omemo set_enabled -jid alice@example.com -value 0
    tacky message send -acc $::acc -chat alice@example.com -body $body
    set oid [dict get [msg_row [list chat_jid alice@example.com body $body]] own_id]
    $::_client message OnSmAck -stanzas [list [::tacky::core::xml::parse \
        "<message xmlns='jabber:client' id='$oid' to='alice@example.com'/>"]]
    msg_row [list own_id $oid]
}

test message-archive-copy-gives-an-acked-send-its-stanza-id \
    {the archive's copy of a 1:1 send the SM ack confirmed stores its stanza-id on the row and leaves the stamp} \
    {*}$msg_common -body {
        set before [msg_acked_send "mine"]
        set oid [dict get $before own_id]
        msg_catchup [dict create complete 1 messages [list [mam_result id arch-own \
            from $acc/res to alice@example.com origin_id $oid body "mine" \
            stamp 2024-01-01T00:00:00Z]]]
        set after [msg_row [list own_id $oid]]
        list sid [dict get $before server_id] [dict get $after server_id] \
            status [dict get $before server_status] [dict get $after server_status] \
            same_ts [expr {[dict get $before timestamp] == [dict get $after timestamp]}] \
            rows [$::_client message messagestore count alice@example.com message]
    } -result {sid {} arch-own status {} {} same_ts 1 rows 1}

test message-archive-copy-stanza-id-names-our-row-to-replies-and-the-catch-up \
    {a peer's reply naming the archive's id of our acked send quotes our row, and the next catch-up continues after that id} \
    {*}$msg_common -body {
        set ours [msg_acked_send "question"]
        set oid [dict get $ours own_id]
        msg_catchup [dict create complete 1 messages [list [mam_result id arch-q \
            from $acc/res to alice@example.com origin_id $oid body "question" \
            stamp 2024-01-01T00:00:00Z]]]
        $::_client conn feed [j message -type chat -from alice@example.com/phone \
                -to $acc/res -id r-1 {
            j body -body "answer"
            j reply -ns urn:xmpp:reply:0 -id arch-q -to $acc/res
        }]
        set reply {}
        foreach m [msg_store_latest alice@example.com] {
            if {[dict get $m content body] eq "answer"} { set reply $m }
        }
        list quotes_ours [expr {[dict getdef $reply reply_to_ts ""] == [dict get $ours timestamp]}] \
            resolves [expr {[dict getdef [$::_client message messagestore rowByTarget \
                alice@example.com arch-q] own_id ""] eq $oid}] \
            anchor [lrange [$::_client message CatchupAnchor] 0 1]
    } -result {quotes_ours 1 resolves 1 anchor {alice@example.com arch-q}}

test message-archive-copy-from-a-peer-with-our-id-stores-nothing-on-our-row \
    {a peer's archived message carrying the id of our acked send is the peer's, and gives our row no stanza-id} \
    {*}$msg_common -body {
        set ours [msg_acked_send "mine"]
        set oid [dict get $ours own_id]
        msg_catchup [dict create complete 1 messages [list [mam_result id arch-forged \
            from alice@example.com/phone to $acc origin_id $oid body "forged" \
            stamp 2024-01-01T00:00:00Z]]]
        list ours [dict get [msg_row [list own_id $oid]] server_id] \
            rows [$::_client message messagestore count alice@example.com message]
    } -result {ours {} rows 2}

test message-reconcile-archived-own-keeps-a-stanza-id-already-held \
    {the archive's copy of a send of ours that already has a stanza-id leaves it, and a pending-free row of a peer is never matched by our own id} \
    {*}$msg_common -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "a" from_jid $acc \
            own_id oid-held server_id srv-held timestamp 1000000] \
            [msg_msg chat_jid alice@example.com body "b" from_jid alice@example.com/x \
            origin_id oid-peer timestamp 2000000]]
        set v1 [$::_client message messagestore reconcile alice@example.com \
            srv-other oid-held oid-held 5000000 "" 1]
        set v2 [$::_client message messagestore reconcile alice@example.com \
            srv-peer oid-peer oid-peer 5000000 "" 1]
        list [dict get $v1 verdict] [dict get [msg_row {own_id oid-held}] server_id] \
            [dict get $v2 verdict] [dict get [msg_row {origin_id oid-peer}] server_id]
    } -result {duplicate srv-held new {}}

test message-room-copy-of-an-acked-send-keeps-the-row-as-it-was \
    {our account archive's copy of a groupchat send of ours stores nothing on the room's row} \
    {*}$msg_common -body {
        msg_store [list [msg_msg chat_jid room@muc.example.com?join body "hi all" \
            from_jid room@muc.example.com/me own_id oid-room origin_id oid-room \
            timestamp 1000000]]
        set node [j result -ns urn:xmpp:mam:2 -id acct-1 {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2024-01-01T00:00:00Z
                j message -type groupchat -from $acc/res -to room@muc.example.com -id oid-room {
                    j body -body "hi all"
                    j stanza-id -ns urn:xmpp:sid:0 -id room-1 -by room@muc.example.com
                }
            }
        }]
        set r [$::_client message ParseResultNode $node room@muc.example.com?join 1]
        list [dict get $r verdict] [dict get [msg_row {own_id oid-room}] server_id]
    } -result {duplicate {}}

# A duplicate own re-delivery in catchup is dropped on its envelope without
# being re-decrypted (the case that used to produce EKEYGONE noise): the
# row stays put, no second copy.
test message-catchup-duplicate-own-no-redecrypt \
    {a re-delivered own message already received is dropped, not re-stored} \
    {*}$msg_common -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "secret" \
            from_jid $acc own_id oid-dup server_id arch-9 \
            server_status "" encryption omemo]]
        set rn [mam_result id arch-9 from $acc to alice@example.com \
            origin_id oid-dup body ""]
        msg_catchup [dict create messages [list $rn] complete 1]
        set rows [msg_store_latest alice@example.com]
        list nrows [llength $rows] \
            body [dict get [lindex $rows 0] content body]
    } -result {nrows 1 body secret}

# =============================================================================
# Displayless classification (ParseMessage returns "" for control stanzas)
# =============================================================================

test message-classify-receipt {a receipt is recognised and parses to nothing} \
    {*}$msg_common -body {
        set n [j message -from bob@example.com/x -type chat {
            j received -ns urn:xmpp:receipts -id abc
        }]
        list [ClassifyMessage $n ""] \
            [$::_client message ParseMessage $n \
                -chat_jid bob@example.com -timestamp 1000 -server_id ""]
    } -result {receipt {}}

test message-classify-marker {a chat marker is recognised and parses to nothing} \
    {*}$msg_common -body {
        set n [j message -from bob@example.com/x -type chat {
            j displayed -ns urn:xmpp:chat-markers:0 -id abc
        }]
        list [ClassifyMessage $n ""] \
            [$::_client message ParseMessage $n \
                -chat_jid bob@example.com -timestamp 1000 -server_id ""]
    } -result {marker {}}

test message-classify-chatstate {a chat state is recognised and parses to nothing} \
    {*}$msg_common -body {
        set n [j message -from bob@example.com/x -type chat {
            j composing -ns http://jabber.org/protocol/chatstates
        }]
        list [ClassifyMessage $n ""] \
            [$::_client message ParseMessage $n \
                -chat_jid bob@example.com -timestamp 1000 -server_id ""]
    } -result {chatstate {}}

test message-classify-body-is-message {a body is a normal stored message} \
    {*}$msg_common -body {
        set n [j message -from bob@example.com/x -type chat { j body -body "hi" }]
        list [ClassifyMessage $n "hi"] \
            [dict get [$::_client message ParseMessage $n \
                -chat_jid bob@example.com -timestamp 1000 -server_id ""] body]
    } -result {message hi}

# An empty <body/> is still a message: the sender sent one, and the
# recipient learns it came. Alongside a control element it is that control.

# The bodies stored in $jid's chat, oldest first.
proc msg_empty_bodies {jid} {
    lmap r [$::_client message messagestore rows $jid] { dict get $r body }
}

test message-empty-body-live-is-stored {a live 1:1 message with an empty <body/> is stored with body ""} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id e1 -from alice@example.com/phone {
            j body
            j stanza-id -ns urn:xmpp:sid:0 -id srvE1 -by user@test.example.com
        }]
        set rows [msg_store_latest alice@example.com]
        list [llength $rows] [dict get [lindex $rows 0] content body]
    } -result {1 {}}

test message-empty-body-beside-control-is-control \
    {an empty <body/> beside a receipt, a marker or a chat state stays a control stanza: no row} \
    {*}$msg_common -body {
        set out {}
        foreach child {
            {j received -ns urn:xmpp:receipts -id abc}
            {j displayed -ns urn:xmpp:chat-markers:0 -id abc}
            {j composing -ns http://jabber.org/protocol/chatstates}
        } {
            set n [j message -type chat -from alice@example.com/phone \
                "j body; $child"]
            lappend out [ClassifyMessage $n ""]
            $::_client conn feed $n
        }
        lappend out [llength [msg_empty_bodies alice@example.com]]
    } -result {receipt marker chatstate 0}

test message-empty-body-room-is-stored {a groupchat message with an empty <body/> is stored} \
    {*}$msg_common -body {
        msg_muc_join room@muc.example.com bob
        $::_client conn feed [j message -type groupchat -id g1 \
            -from room@muc.example.com/alice { j body }]
        msg_empty_bodies room@muc.example.com?join
    } -result {{}}

test message-empty-body-room-own-notice-is-not {the room's own stanza with an empty <body/> and nothing else is no message} \
    {*}$msg_common -body {
        msg_muc_join room@muc.example.com bob
        $::_client conn feed [j message -type groupchat -id g2 \
            -from room@muc.example.com { j body }]
        llength [msg_empty_bodies room@muc.example.com?join]
    } -result 0

test message-empty-body-pm-is-stored {an occupant's private message with an empty <body/> is stored} \
    {*}$msg_common -body {
        msg_muc_join room@muc.example.com bob
        $::_client conn feed [j message -type chat -id p1 \
            -from room@muc.example.com/alice { j body }]
        msg_empty_bodies room@muc.example.com/alice
    } -result {{}}

test message-empty-body-mam-is-stored {an archived message with an empty <body/> is stored} \
    {*}$msg_common -body {
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id srvEM queryid $qid body "" empty_body 1 \
                from alice@example.com/phone to user@test.example.com \
                stamp 2024-01-01T10:00:00Z]]
        list [llength [lsearch -all -inline -index 0 \
                [lmap r [$::_client message messagestore rows] {list [dict get $r server_id]}] srvEM]] \
            [msg_empty_bodies alice@example.com]
    } -result {1 {{}}}

test message-reply-fallback-whole-body-keeps-it \
    {a reply whose fallback span covers its whole body is stored with that body, not dropped} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id rw1 -from alice@example.com/phone {
            j body -body "> hi\nwhat?"
            j stanza-id -ns urn:xmpp:sid:0 -id srvRW1 -by user@test.example.com
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id TGT
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 {
                j body -start 0 -end 10
            }
        }]
        dict get [msg_row {server_id srvRW1}] body
    } -result "> hi\nwhat?"

test message-edit-fallback-whole-body-keeps-it \
    {a correction whose reply fallback covers its whole body applies that body} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id ew1 {
            j origin-id -ns urn:xmpp:sid:0 -id ew1
            j body -body "first"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id ew2 {
            j replace -ns urn:xmpp:message-correct:0 -id ew1
            j body -body "> hi\nsecond"
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id TGT
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 {
                j body -start 0 -end 11
            }
        }]
        set rows [msg_store_latest alice@example.com]
        list [llength $rows] [dict get [lindex $rows 0] content body] \
            [dict get [lindex $rows 0] edited]
    } -result [list 1 "> hi\nsecond" 1]

# Two corrections of one message whose archive stamps tie (whole seconds,
# as Prosody writes them: a bot streaming its answer as corrections, a
# quick double fix): the later in the archive's order is the text, on one
# page or across a forward walk's pages (message.tcl EditTieWins). Until
# 1.2.14 a tie never won and the first fix stayed (the MAM fuzzer's
# r_corrections_before_original).
proc msg_edit_result {id stamp body {rep ""} {mid ""}} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -type chat -from alice@example.com/phone -to $::acc -id $mid {
                j body -body $body
                if {$rep ne ""} { j replace -ns urn:xmpp:message-correct:0 -id $rep }
            }
        }
    }
}
foreach {how ::_split} {on-one-page 0 across-pages 1} {
    test message-edit-ties-go-to-the-later-$how \
        "two corrections stamped in the same second, $how: the later one is the text" \
        {*}$msg_common -body {
            set pages [list [list [msg_edit_result s1 2024-01-01T00:00:00Z orig "" o1]] \
                [list [msg_edit_result s2 2024-01-01T00:01:00Z fix1 o1 c1]] \
                [list [msg_edit_result s3 2024-01-01T00:01:00Z final o1 c2]]]
            if {!$::_split} { set pages [list [concat {*}$pages]] }
            tacky_catchup_walk $pages
            lmap m [msg_store_latest alice@example.com] { dict get $m content body }
        } -result final
}

test message-edit-to-empty-body {a correction to an empty <body/> empties the message, not a row of its own} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id ee1 {
            j origin-id -ns urn:xmpp:sid:0 -id ee1
            j body -body "first"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id ee2 {
            j replace -ns urn:xmpp:message-correct:0 -id ee1
            j body
        }]
        set rows [msg_store_latest alice@example.com]
        list [llength $rows] [dict get [lindex $rows 0] content body] \
            [dict get [lindex $rows 0] edited]
    } -result {1 {} 1}

test message-oob-empty-body-is-attachment \
    {an OOB share with an empty <body/> is stored as the attachment} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id oe1 -from alice@example.com/phone {
            j body
            j x -ns jabber:x:oob { j url -body https://example.com/a.png }
        }]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m content type] [dict get $m content caption] \
            [llength [dict get $m content attachments]]
    } -result {media {} 1}

# XEP-0428 for XEP-0066 (PA1 #3 of r14): Fluux sends a captioned file as
# body "caption\nurl" with the url's range marked as the OOB's fallback.
test message-oob-fallback-leaves-the-caption-without-the-url \
    {a body whose url range is marked as the OOB's XEP-0428 fallback keeps only the caption, a fallback naming no range leaves no caption, and the mark means nothing without an OOB attachment} \
    {*}$msg_common -body {
        set url https://up.example/IMG.jpg
        $::_client conn feed [j message -type chat -id of1 -from alice@example.com/phone {
            j body -body "look\n$url"
            j x -ns jabber:x:oob { j url -body $url }
            j fallback -ns urn:xmpp:fallback:0 -for jabber:x:oob { j body -start 5 -end 31 }
        }]
        $::_client conn feed [j message -type chat -id of2 -from alice@example.com/phone {
            j body -body "$url"
            j x -ns jabber:x:oob { j url -body $url }
            j fallback -ns urn:xmpp:fallback:0 -for jabber:x:oob { j body }
        }]
        $::_client conn feed [j message -type chat -id of3 -from alice@example.com/phone {
            j body -body "see $url"
            j fallback -ns urn:xmpp:fallback:0 -for jabber:x:oob { j body -start 4 -end 30 }
        }]
        lmap m [msg_store_latest alice@example.com] {
            set c [dict get $m content]
            list [dict get $c type] [expr {[dict exists $c caption] ? [dict get $c caption] : [dict get $c body]}]
        }
    } -result [list {media look} {media {}} [list text "see https://up.example/IMG.jpg"]]

# Until the fix of RV26 L21 any range marked for the OOB went, whatever it
# covered: caption words every other client shows.
test message-oob-fallback-hides-only-the-url \
    {an OOB fallback range hides the body only where its text, trimmed, is the OOB's url: one over the caption's words, a range off by the url's last letters, and a fallback with no child over a captioned body hide nothing} \
    {*}$msg_common -body {
        set url https://up.example/IMG.jpg
        $::_client conn feed [j message -type chat -id og1 -from alice@example.com/phone {
            j body -body "look\n$url"
            j x -ns jabber:x:oob { j url -body $url }
            j fallback -ns urn:xmpp:fallback:0 -for jabber:x:oob { j body -start 0 -end 4 }
        }]
        $::_client conn feed [j message -type chat -id og2 -from alice@example.com/phone {
            j body -body "look\n$url"
            j x -ns jabber:x:oob { j url -body $url }
            j fallback -ns urn:xmpp:fallback:0 -for jabber:x:oob { j body -start 5 -end 28 }
        }]
        $::_client conn feed [j message -type chat -id og3 -from alice@example.com/phone {
            j body -body "look\n$url"
            j x -ns jabber:x:oob { j url -body $url }
            j fallback -ns urn:xmpp:fallback:0 -for jabber:x:oob
        }]
        $::_client conn feed [j message -type chat -id og4 -from alice@example.com/phone {
            j body -body "look\n $url "
            j x -ns jabber:x:oob { j url -body $url }
            j fallback -ns urn:xmpp:fallback:0 -for jabber:x:oob { j body -start 5 }
        }]
        lmap m [msg_store_latest alice@example.com] {
            set c [dict get $m content]
            expr {[dict exists $c caption] ? [dict get $c caption] : [dict get $c body]}
        }
    } -result [list "look\nhttps://up.example/IMG.jpg" "look\nhttps://up.example/IMG.jpg" "look\nhttps://up.example/IMG.jpg" look]

test message-oob-send-marks-the-url-body-as-its-fallback \
    {a file sent in the clear marks its url body as the fallback of the OOB as of the XEP-0447 share (XEP-0428), and reads back with no caption} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send_file -acc $acc -chat alice@example.com -url https://x.example/a.png \
            -name a.png -size 1 -mime image/png
        set st [lindex [$::_client conn get_written] end]
        set m [$::_client message ParseMessage [dict replace $st attrs \
                [dict replace [dict get $st attrs] from alice@example.com/phone]] \
            -chat_jid alice@example.com -timestamp 5000000 -server_id ""]
        list [lsort [lmap f [xsearch $st fallback -ns urn:xmpp:fallback:0] {
                list [xsearch $f -get @for] [llength [xsearch $f body]] [xsearch $f body -get @start]}]] \
            [xsearch $st body -get body] [dict get $m body]
    } -result {{{jabber:x:oob 1 {}} {urn:xmpp:sfs:0 1 {}}} https://x.example/a.png {}}

# Incoming read receipts / chat markers advance remote_status (XEP-0184/0333).
test message-marker-received-marks-delivered \
    {a XEP-0184 receipt from the peer advances the sent message to delivered} \
    {*}$msg_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j received -ns urn:xmpp:receipts -id $oid
        }]
        dict get [lindex [msg_store_latest alice@example.com] 0] remote_status
    } -result delivered

test message-marker-displayed-marks-read \
    {a XEP-0333 displayed marker advances the sent message to read} \
    {*}$msg_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j displayed -ns urn:xmpp:chat-markers:0 -id $oid
        }]
        dict get [lindex [msg_store_latest alice@example.com] 0] remote_status
    } -result read

test message-marker-displayed-covers-the-burst \
    {a displayed marker on the newest send marks the whole burst read} \
    {*}$msg_common -body {
        foreach body {one two three} {
            tacky message send -acc $acc -chat alice@example.com -body $body
        }
        set oid [dict get [lindex [msg_store_latest alice@example.com] end] own_id]
        set ::_st {}
        set tag [tacky listen message <Status> {apply {{ev} {
            lappend ::_st [dict get $ev -remote_status]
        }}}]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j displayed -ns urn:xmpp:chat-markers:0 -id $oid
        }]
        tacky unlisten $tag
        list [lmap m [msg_store_latest alice@example.com] {
            dict get $m remote_status
        }] $::_st
    } -result {{read read read} {read read read}}

test message-marker-displayed-then-received-no-regress \
    {a receipt arriving after a displayed marker does not downgrade read} \
    {*}$msg_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j displayed -ns urn:xmpp:chat-markers:0 -id $oid
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j received -ns urn:xmpp:receipts -id $oid
        }]
        dict get [lindex [msg_store_latest alice@example.com] 0] remote_status
    } -result read

test message-marker-wrong-peer-ignored \
    {a marker from a different peer leaves the sent message untouched} \
    {*}$msg_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        $::_client conn feed [j message -type chat -from carol@example.com/x {
            j displayed -ns urn:xmpp:chat-markers:0 -id $oid
        }]
        dict get [lindex [msg_store_latest alice@example.com] 0] remote_status
    } -result none

test message-marker-not-stored-as-message \
    {a marker stanza is consumed, not stored as its own message row} \
    {*}$msg_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j received -ns urn:xmpp:receipts -id $oid
        }]
        llength [msg_store_latest alice@example.com]
    } -result 1

# A peer marks the newest message it holds by the id its stanza came with,
# which for a message we corrected is the correction's (our engine before
# the fix of mark_displayed, and other clients).
test message-marker-naming-our-correction-marks-the-message \
    {a receipt and then a displayed marker naming the id of our correction move the message it corrected, and the displayed one every earlier send of ours, not a later one} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        foreach body {one two three} {
            tacky message send -acc $acc -chat alice@example.com -body $body
        }
        set ts [dict get [lindex [msg_store_latest alice@example.com] 1] timestamp]
        tacky message edit -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com $ts] -body "two, corrected"
        set cid [xsearch [lindex [$::_client conn get_written] end] -get @id]
        set out {}
        foreach marker {received displayed} ns {urn:xmpp:receipts urn:xmpp:chat-markers:0} {
            $::_client conn feed [j message -type chat -from alice@example.com/phone {
                j $marker -ns $ns -id $cid
            }]
            lappend out [lmap m [msg_store_latest alice@example.com] { dict get $m remote_status }]
        }
        set out
    } -result {{none delivered none} {read read none}}

# Our own read watermark: our reads, not the peer's (that is remote_status).
proc msg_own_read {jid} {
    dict get [$::_client message messagestore ownRead $jid] read_ts
}

# A `displayed` marker we sent from another device, as the server carbons it.
proc msg_own_marker_carbon {chat targetId} {
    $::_client conn feed [j message -type chat -from $::acc {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -type chat -from $::acc/other -to $chat {
                    j displayed -ns urn:xmpp:chat-markers:0 -id $targetId
                }
            }
        }
    }]
}

test message-own-marker-advances-watermark \
    {a displayed marker from another of our devices marks the chat read here} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id m1 \
            -from alice@example.com/phone { j body -body hi }]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        msg_own_marker_carbon alice@example.com m1
        expr {[msg_own_read alice@example.com] == $ts}
    } -result 1

test message-own-marker-emits-ownread \
    {the watermark move is announced once, and not again for a replay} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id m1 \
            -from alice@example.com/phone { j body -body hi }]
        set ::evs {}
        tacky listen message <OwnRead> \
            {apply {{ev} { lappend ::evs [dict get $ev -jid] }}}
        msg_own_marker_carbon alice@example.com m1
        msg_own_marker_carbon alice@example.com m1
        set ::evs
    } -result {alice@example.com}

test message-own-marker-unknown-id-noop \
    {a marker naming a message we don't have leaves the watermark alone} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id m1 \
            -from alice@example.com/phone { j body -body hi }]
        msg_own_marker_carbon alice@example.com nosuch
        msg_own_read alice@example.com
    } -result 0

test message-peer-marker-leaves-watermark \
    {the peer reading our message is not us reading theirs} \
    {*}$msg_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        set before [msg_own_read alice@example.com]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j displayed -ns urn:xmpp:chat-markers:0 -id $oid
        }]
        list [dict get [lindex [msg_store_latest alice@example.com] 0] remote_status] \
            [expr {[msg_own_read alice@example.com] == $before}]
    } -result {read 1}

# What we answered from another device is not unread here, though XEP-0490 §5.1
# would leave it to that device's item: it comes later, or never. Nothing is
# published for it.
test message-own-carbon-reads-what-is-above-it \
    {a message we sent from another device (a sent carbon) moves the read point to it here, and publishes and marks nothing} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id m1 \
            -from alice@example.com/phone { j body -body hi }]
        set ::evs {}
        tacky listen message <OwnRead> {apply {{ev} { lappend ::evs [dict get $ev -jid] }}}
        $::_client conn feed [j message -type chat -from $::acc {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id m2 -from $::acc/other \
                        -to alice@example.com { j body -body "from my phone" }
                }
            }
        }]
        $::_client conn feed [j message -type chat -id m3 -from alice@example.com/phone { j body -body more }]
        list [$::_client message messagestore unreadCount alice@example.com] \
            [expr {[msg_own_read alice@example.com] == [dict get [msg_row {body "from my phone"}] timestamp]}] $::evs \
            [lsearch -regexp [$::_client conn get_written] {urn:xmpp:mds:displayed:0|urn:xmpp:chat-markers:0}]
    } -result {1 1 alice@example.com -1}

test message-own-room-echo-from-another-device-reads-what-is-above-it \
    {a room's copy of a message another device of ours sent (our nick, no send of ours pending) reads the room's messages above it} \
    {*}$msg_common -body {
        msg_muc_join room@conf.example.com me
        $::_client conn feed [j message -type groupchat -id r1 -from room@conf.example.com/bob {
            j body -body "hi all"
            j stanza-id -ns urn:xmpp:sid:0 -id s-r1 -by room@conf.example.com
        }]
        $::_client conn feed [j message -type groupchat -id r2 -from room@conf.example.com/me {
            j body -body "from my phone"
            j stanza-id -ns urn:xmpp:sid:0 -id s-r2 -by room@conf.example.com
        }]
        list [llength [msg_store_latest room@conf.example.com?join]] \
            [$::_client message messagestore unreadCount room@conf.example.com?join] \
            [expr {[msg_own_read room@conf.example.com?join] == [dict get [msg_row {body "from my phone"}] timestamp]}]
    } -result {2 0 1}

test message-send-marks-read \
    {writing in a chat clears what was unread above} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id m1 \
            -from alice@example.com/phone { j body -body hi }]
        tacky message send -acc $acc -chat alice@example.com -body "reply"
        $::_client message messagestore unreadCount alice@example.com
    } -result 0

# PA1 #16 of the r14 audit: XEP-0359 §2.1, §3; XEP-0424 §5.2.
test message-send-ids-are-random-uuids-not-the-send-time \
    {a send's id and origin-id are one random UUID (version 4), not the row's timestamp, and two sends get two} \
    {*}$msg_common -body {
        msg_ready
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn clear
        set ts1 [tacky message send -acc $acc -chat alice@example.com -body "one"]
        tacky message send -acc $acc -chat alice@example.com -body "two"
        set out {}
        foreach st [$::_client conn get_written] {
            if {[dict get $st tag] ne "message" || [xsearch $st body] eq ""} continue
            set id [xsearch $st -get @id]
            lappend out [regexp {^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$} $id] \
                [expr {[xsearch $st origin-id -ns urn:xmpp:sid:0 -get @id] eq $id}]
            lappend ids $id
        }
        set row [msg_row [list timestamp $ts1]]
        list $out [expr {[lindex $ids 0] ne [lindex $ids 1]}] \
            [expr {[dict get $row own_id] eq [lindex $ids 0] && [dict get $row own_id] ne $ts1}]
    } -result {{1 1 1 1} 1 1}

test message-send-then-receive-earlier-ts {incoming with earlier timestamp inserts before sent} \
    {*}$msg_common \
    -body {
        msg_ready
        tacky message send -acc $acc -chat alice@example.com -body "outgoing"
        set sentTs [dict get \
            [lindex [msg_store_latest alice@example.com] 0] timestamp]
        # Incoming message with delay stamp placing it 1 second before our send
        set earlyTs [expr {$sentTs - 1000000}]
        set earlyStamp [FormatTimestampISO $earlyTs]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "earlier"
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $earlyStamp
        }]
        # Both messages should be in DB
        set all [msg_store_latest alice@example.com]
        # Chronological order: earlier first, then our sent
        list [llength $all] \
             [dict get [lindex $all 0] content body] \
             [dict get [lindex $all 1] content body]
    } -result {2 earlier outgoing}

test message-get-latest-real-plus-pending {get latest returns real + pending interleaved} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 server_id s1 body a] \
            [msg_msg timestamp 200 server_id s2 body b]]
        tacky message send -acc $acc -chat alice@example.com -body "sent"
        set all [msg_store_latest alice@example.com]
        list [llength $all] \
             [dict get [lindex $all 0] content body] \
             [dict get [lindex $all 1] content body] \
             [dict get [lindex $all 2] content body]
    } -result {3 a b sent}

test message-self-echo-confirms {1:1 self-echo confirms pending, emits Confirmed not New} \
    {*}$msg_common \
    -body {
        # Plaintext-path test — OMEMO defaults on, so disable it here.
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "echo me"
        set msgs [msg_store_latest alice@example.com]
        set oid [dict get [lindex $msgs 0] own_id]

        set patches {}
        set received {}
        tacky listen -tag selfecho message <Confirmed> -jid alice@example.com \
            {apply {{ev} { lappend ::patches $ev }}}
        tacky listen -tag selfecho message <New> -jid alice@example.com \
            {apply {{ev} { lappend ::received $ev }}}

        # Server reflects the message back: from=self, to=contact, same @id
        $::_client conn feed [j message -type chat \
            -from user@test.example.com/res \
            -to alice@example.com \
            -id $oid {
            j body -body "echo me"
            j stanza-id -ns urn:xmpp:sid:0 -id srv-echo1 -by user@test.example.com
        }]

        tacky unlisten selfecho

        # DB should have exactly one row, now confirmed
        set dbRows [$::_client message messagestore count alice@example.com message]
        set status [dict get [msg_row {chat_jid alice@example.com kind message}] server_status]
        list $dbRows $status [llength $patches] [llength $received] \
             [dict get [lindex $patches 0] -server_status]
    } -result {1 {} 1 0 {}}

# A room's reflection of a send of ours confirms it with the room's
# stanza-id: the host names a reply's or a thread's root by it.
test message-room-reflection-confirmed-carries-server-id \
    {a room's reflection of our pending send is told as <Confirmed> with the room's stanza-id in server_id} \
    {*}$msg_common \
    -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        msg_muc_join room1@muc.example.com me
        $::_client omemo set_enabled -jid room1@muc.example.com -value 0
        $::_client conn clear
        tacky message send -acc $acc -chat room1@muc.example.com?join -body "to the room"
        set sent [lindex [lmap w [$::_client conn get_written] {
            if {[dict get $w tag] ne "message"} continue
            set w
        }] end]
        set oid [xsearch $sent -get @id]
        set ::patches {}
        tacky listen -tag roomecho message <Confirmed> \
            {apply {{ev} { lappend ::patches $ev }}}
        $::_client conn feed [j message -type groupchat -id $oid -from room1@muc.example.com/me {
            j body -body "to the room"
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            j stanza-id -ns urn:xmpp:sid:0 -by room1@muc.example.com -id SID-R
        }]
        tacky unlisten roomecho
        set row [msg_row {chat_jid room1@muc.example.com?join kind message}]
        list [llength $::patches] [dict get [lindex $::patches 0] -server_id] \
            [expr {[dict get [lindex $::patches 0] -id] eq [dict get $row id]}] \
            [dict get $row server_id]
    } -result {1 SID-R 1 SID-R}

# SM's ack confirms the row first, with no stanza-id to tell; the room's
# reflection after it brings one, filled into the row, and tells it in a
# second <Confirmed> naming the same row (the app's rooms gate, 2026-11-28:
# its own room rows never learned their stanza-id, which threads are named
# by).
test message-room-ack-then-reflection-tells-server-id \
    {SM acking our room send before its reflection: <Confirmed> without server_id at the ack, then <Confirmed> again for the same row with the room's stanza-id when the reflection fills it in} \
    {*}$msg_common \
    -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        msg_muc_join room1@muc.example.com me
        $::_client omemo set_enabled -jid room1@muc.example.com -value 0
        $::_client conn clear
        tacky message send -acc $acc -chat room1@muc.example.com?join -body "acked first"
        set sent [lindex [lmap w [$::_client conn get_written] {
            if {[dict get $w tag] ne "message"} continue
            set w
        }] end]
        set oid [xsearch $sent -get @id]
        set ::patches {}
        tacky listen -tag roomecho message <Confirmed> \
            {apply {{ev} { lappend ::patches $ev }}}
        $::_client message OnSmAck -stanzas [list $sent]
        set atAck [llength $::patches]
        $::_client conn feed [j message -type groupchat -id $oid -from room1@muc.example.com/me {
            j body -body "acked first"
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            j stanza-id -ns urn:xmpp:sid:0 -by room1@muc.example.com -id SID-A
        }]
        # The same reflection again (a rejoin's history) tells nothing more.
        $::_client conn feed [j message -type groupchat -id $oid -from room1@muc.example.com/me {
            j body -body "acked first"
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            j stanza-id -ns urn:xmpp:sid:0 -by room1@muc.example.com -id SID-A
        }]
        tacky unlisten roomecho
        set row [msg_row {chat_jid room1@muc.example.com?join kind message}]
        lassign $::patches ack fill
        list $atAck [llength $::patches] [dict get $ack -server_id] [dict get $fill -server_id] \
            [expr {[dict get $ack -id] eq [dict get $row id] && [dict get $fill -id] eq [dict get $row id]}] \
            [dict get $row server_id]
    } -result {1 2 {} SID-A 1 SID-A}

# =============================================================================
# History: local-first (no MAM)
# =============================================================================

test message-history-local-satisfies {local result satisfying limit returns without MAM} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 server_id s1 body a] \
            [msg_msg timestamp 200 server_id s2 body b] \
            [msg_msg timestamp 300 server_id s3 body c]]
        set result [msg_history -chat alice@example.com -limit 2]
        list [llength $result] \
             [dict get [lindex $result 0] content body] \
             [dict get [lindex $result 1] content body]
    } -result {2 b c}

test message-history-local-before {local -before returns correct slice} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 server_id s1 body a] \
            [msg_msg timestamp 200 server_id s2 body b] \
            [msg_msg timestamp 300 server_id s3 body c]]
        set result [msg_history -chat alice@example.com -before 300 -limit 2]
        list [llength $result] \
             [dict get [lindex $result 0] content body] \
             [dict get [lindex $result 1] content body]
    } -result {2 a b}

test message-history-local-no-hole-no-mam {local data with no hole returns without MAM} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 server_id s1 body a] \
            [msg_msg timestamp 200 server_id s2 body b]]
        set written1 [$::_client conn get_written]
        set result [msg_history -chat alice@example.com -limit 50]
        set written2 [$::_client conn get_written]
        list [llength $result] \
             [dict get [lindex $result 0] content body] \
             [dict get [lindex $result 1] content body] \
             [expr {[llength $written1] == [llength $written2]}]
    } -result {2 a b 1}

test message-history-after-at-latest-no-mam {-after at latest message returns empty without MAM} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 server_id s1 body a] \
            [msg_msg timestamp 200 server_id s2 body b]]
        set written1 [$::_client conn get_written]
        set result [msg_history -chat alice@example.com -after 200 -limit 50]
        set written2 [$::_client conn get_written]
        list [llength $result] \
             [expr {[llength $written1] == [llength $written2]}]
    } -result {0 1}

test message-history-preserves-join {history preserves ?join suffix in chatJid} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 chat_jid room@muc.example.com?join server_id s1 body hi]]
        set result [msg_history -chat room@muc.example.com?join -limit 1]
        list [llength $result] [dict get [lindex $result 0] content body]
    } -result {1 hi}

test message-reply-author-muc {reply_author_jid keeps the room nick for MUC replies} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg \
            timestamp 100 chat_jid room@muc.example.com?join \
            from_jid room@muc.example.com/alice body hi \
            reply_id abc reply_to room@muc.example.com/bob]]
        set m [lindex [msg_history -chat room@muc.example.com?join -limit 1] 0]
        dict get $m reply_author_jid
    } -result {room@muc.example.com/bob}

test message-reply-author-nickless-room-row {since 1.3.0-rc7 (interop #57, run 112837): a reply quoting a room row stored with no nick (a MUX channel of ours sent before the session's native join said our nick) names us by our bare JID; another's such row is named by the reply's to= when that has the nick} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 chat_jid sec@mux.example.com?join from_jid sec@mux.example.com/ \
                own_id o1 server_id s1 body kiwi] \
            [msg_msg timestamp 110 chat_jid sec@mux.example.com?join from_jid sec@mux.example.com/ \
                server_id s2 body pear] \
            [msg_msg timestamp 200 chat_jid sec@mux.example.com?join from_jid sec@mux.example.com/ai3b \
                server_id s3 body fig reply_id s1 reply_to sec@mux.example.com/vm-aim] \
            [msg_msg timestamp 210 chat_jid sec@mux.example.com?join from_jid sec@mux.example.com/ai3b \
                server_id s4 body plum reply_id s2 reply_to sec@mux.example.com/bob]]
        set page [msg_history -chat sec@mux.example.com?join -limit 4]
        lmap m [lrange $page 2 end] { list [dict get $m reply_author_jid] [dict get $m reply_body] }
    } -result {{user@test.example.com kiwi} {sec@mux.example.com/bob pear}}

test message-reply-author-direct {reply_author_jid is bare for 1:1 replies} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg \
            timestamp 100 chat_jid alice@example.com body hi \
            reply_id abc reply_to alice@example.com/phone]]
        set m [lindex [msg_history -chat alice@example.com -limit 1] 0]
        dict get $m reply_author_jid
    } -result {alice@example.com}

test message-reply-without-to-quoting-an-unknown-message-reads {a 1:1 reply with no to= (XEP-0461 makes it a SHOULD) quoting a message this store lacks reads with no author, and the page it is on reads whole} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com server_id s1 body before] \
            [msg_msg timestamp 200 chat_jid alice@example.com server_id s2 body hi \
                reply_id not-in-this-store reply_to ""]]
        set page [msg_history -chat alice@example.com -limit 10]
        list [llength $page] [dict get [lindex $page 1] reply_author_jid] \
             [dict get [lindex $page 0] content body]
    } -result {2 {} before}

test message-reply-to-that-is-no-jid-reads {a reply whose to= is not a JID (the peer's attribute, stored as sent) reads with no author instead of failing the page} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 100 chat_jid alice@example.com server_id s1 body hi \
            reply_id not-in-this-store reply_to "not a jid@@/"]]
        set m [lindex [msg_history -chat alice@example.com -limit 1] 0]
        list [dict get $m content body] [dict get $m reply_author_jid]
    } -result {hi {}}

# =============================================================================
# History: MAM fallback
# =============================================================================

test message-history-before-empty-queries-mam {-before with empty local still queries MAM} \
    {*}$msg_common \
    -body {
        # Store one message as the cursor anchor
        msg_store [list [msg_msg timestamp 500 server_id s1 body anchor]]
        set written1 [$::_client conn get_written]
        # -before 500: no local data before the cursor -> should trigger MAM
        tacky message history -acc $acc -chat alice@example.com \
            -before 500 -limit 50 \
            -command [list apply {{r} {}}]
        set written2 [$::_client conn get_written]
        expr {[llength $written2] > [llength $written1]}
    } -result {1}

test message-history-mam-results-parsed-and-stored {MAM results are correctly parsed, stored, and retrievable} \
    {*}$msg_common \
    -body {
        set result {}
        tacky message history -acc $acc -chat alice@example.com -limit 5 \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]

        # Feed two MAM result messages with full fields
        foreach {sid from body stamp oid} {
            mam1 alice@example.com/phone  "first msg"  2024-01-01T10:00:00Z  orig1
            mam2 alice@example.com/laptop "second msg" 2024-01-01T11:00:00Z  orig2
        } {
            set rn [mam_result id $sid queryid $qid from $from body $body \
                        stamp $stamp origin_id $oid]
            $::_client mam onResultMessage [j message -from user@test.example.com {
                j #as-is $rn
            }]
        }

        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body mam1
                    j last -body mam2
                }
            }
        }]

        # Verify callback result has correct fields
        set m1 [lindex $result 0]
        set m2 [lindex $result 1]
        list [llength $result] \
             [dict get $m1 content body] [dict get $m1 from_jid] \
             [dict get $m1 server_id] [dict get $m1 own_id] \
             [dict get $m1 chat_jid] \
             [expr {[dict get $m1 timestamp] > 0}] \
             [expr {[dict get $m1 raw_xml] ne ""}] \
             [dict get $m2 content body] [dict get $m2 server_id]
    } -result {2 {first msg} alice@example.com mam1 {} alice@example.com 1 1 {second msg} mam2}

# An archive stamping milliseconds (Openfire's) gives a burst one stamp; a
# page paged back into that ends inside it holds the burst's older rows,
# whose stamp the newer rows stored first already have. They read under
# those, in the page's order (unreadspans.tcl olderThanStored), not bumped
# above them.
test message-history-older-page-at-a-stored-stamp-reads-under-it \
    {rows of a page paged back into that share a stored row's stamp read below it, in the page's order} \
    {*}$msg_common \
    -body {
        # 2024-01-01T10:00:00.500Z
        set t 1704103200500000
        msg_store [list [msg_msg timestamp $t server_id n1 body "newer one"] \
                       [msg_msg timestamp [expr {$t + 1}] server_id n2 body "newer two"]]
        tacky message history -acc $acc -chat alice@example.com -before $t -limit 5 \
            -command [list apply {{r} {}}]
        msg_mam_respond [lmap {sid body} {o1 "older one" o2 "older two" o3 "older three"} {
            dict create id $sid from alice@example.com/phone body $body \
                stamp 2024-01-01T10:00:00.500Z
        }]
        set rows [msg_store_latest alice@example.com 10]
        list [lmap m $rows { dict get $m content body }] \
            [expr {[dict get [lindex $rows 2] timestamp] < $t}]
    } -result {{{older one} {older two} {older three} {newer one} {newer two}} 1}

# The other end of the same gap: a row of the walk's, stored below the
# page's cursor, is older than the page, and the page's rows at its stamp
# read above it.
test message-history-older-page-at-an-older-stored-stamp-reads-above-it \
    {rows of a page paged back into that share the stamp of a stored row below the page's cursor read after it} \
    {*}$msg_common \
    -body {
        # 2024-01-01T10:00:00.500Z, and the cursor's row 5 ms later
        set t 1704103200500000
        set c [expr {$t + 5000}]
        msg_store [list [msg_msg timestamp $t server_id w1 body "walk one"] \
                       [msg_msg timestamp $c server_id c1 body "cursor"]]
        # The gap between them, as a cut walk leaves it.
        $::_client message messagestore hole add alice@example.com older $c
        tacky message history -acc $acc -chat alice@example.com -before $c -limit 5 \
            -command [list apply {{r} {}}]
        msg_mam_respond [lmap {sid body} {p1 "page one" p2 "page two"} {
            dict create id $sid from alice@example.com/phone body $body \
                stamp 2024-01-01T10:00:00.500Z
        }]
        lmap m [msg_store_latest alice@example.com 10] { dict get $m content body }
    } -result {{walk one} {page one} {page two} cursor}

# A newer row the page brings again (stored before by the peek, below the
# cursor's row): the page's own order says the new row is older.
test message-history-older-page-row-under-a-later-row-of-the-page \
    {a row of a page paged back into that shares the stamp of a stored row coming later in the same page reads below it} \
    {*}$msg_common \
    -body {
        set t 1704103200500000
        set c [expr {$t + 5000}]
        msg_store [list [msg_msg timestamp $t server_id n1 body "peek one"] \
                       [msg_msg timestamp $c server_id c1 body "cursor"]]
        $::_client message messagestore hole add alice@example.com older $c
        tacky message history -acc $acc -chat alice@example.com -before $c -limit 5 \
            -command [list apply {{r} {}}]
        msg_mam_respond [lmap {sid body} {o1 "page one" n1 "peek one"} {
            dict create id $sid from alice@example.com/phone body $body \
                stamp 2024-01-01T10:00:00.500Z
        }]
        lmap m [msg_store_latest alice@example.com 10] { dict get $m content body }
    } -result {{page one} {peek one} cursor}

# A chat's first open fills from the archive; the page it stores holds the
# chat's newest row, so a host tracking the tail from <Tail> learns it here
# (the reference Tk client's scroll-to-newest waits on it).
test message-history-mam-page-emits-tail {an archive page stored by history re-emits message <Tail> with the newest stamp} \
    {*}$msg_common \
    -body {
        set ::_tail ""
        tacky listen -tag mamtail message <Tail> -jid alice@example.com \
            {apply {{ev} { set ::_tail [dict get $ev -timestamp] }}}
        tacky message history -acc $acc -chat alice@example.com -limit 5 \
            -command [list apply {{r} {}}]
        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]
        foreach {sid stamp} {mt1 2024-01-01T10:00:00Z mt2 2024-01-01T11:00:00Z} {
            set rn [mam_result id $sid queryid $qid from alice@example.com/phone \
                        body "row $sid" stamp $stamp origin_id o-$sid]
            $::_client mam onResultMessage [j message -from user@test.example.com {
                j #as-is $rn
            }]
        }
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body mt1
                    j last -body mt2
                }
            }
        }]
        tacky unlisten mamtail
        expr {$::_tail ne ""
            && $::_tail == [$::_client message max_timestamp -chat alice@example.com]}
    } -result 1

test message-history-mam-before-timestamp {-before with no local citizen pages by time: -end plus an empty RSM before, no -start} \
    {*}$msg_common \
    -body {
        set ts [ParseTimestamp 2024-06-15T12:00:00Z]
        tacky message history -acc $acc -chat alice@example.com \
            -before $ts -limit 10 \
            -command [list apply {{r} { set ::result $r }}]
        set iqStanza [lindex [$::_client conn get_written] end]
        set qnode [lindex [xsearch $iqStanza query -ns urn:xmpp:mam:2] 0]
        # No citizen to anchor an RSM cursor on: a fully cursorless query
        # would answer with the archive's newest page and read as "no more
        # history", so pages.tcl (ask) pages by time instead -- -end at the cursor
        # plus RSM's empty <before/> ("last page at or before that time").
        set hasEnd [expr {[xsearch $qnode x field @var end] ne ""}]
        set hasStart [expr {[xsearch $qnode x field @var start] ne ""}]
        set hasBefore [expr {[xsearch $qnode set before] ne ""}]
        list $hasEnd $hasStart $hasBefore
    } -result {1 0 1}

test message-history-mam-after-timestamp {-after with no at-or-before citizen pages by time: -start at the cursor, no RSM after} \
    {*}$msg_common \
    -body {
        set ts [ParseTimestamp 2024-06-15T12:00:00Z]
        # Store a message newer than the cursor so MAM fires (latestTs > after)
        msg_store [list [msg_msg timestamp [expr {$ts + 1000000}] \
            chat_jid alice@example.com server_id s-later body later]]
        # Place a hole between cursor and latest so get after is bounded
        $::_client message messagestore hole add alice@example.com newer $ts
        tacky message history -acc $acc -chat alice@example.com \
            -after $ts -limit 10 \
            -command [list apply {{r} { set ::result $r }}]
        set iqStanza [lindex [$::_client conn get_written] end]
        set qnode [lindex [xsearch $iqStanza query -ns urn:xmpp:mam:2] 0]
        # The only citizen is newer than the cursor, so none anchors -after;
        # the symmetric time bound is -start at the cursor, and no RSM after.
        set hasStart [expr {[xsearch $qnode x field @var start] ne ""}]
        set hasEnd [expr {[xsearch $qnode x field @var end] ne ""}]
        set hasAfter [expr {[xsearch $qnode set after] ne ""}]
        list $hasStart $hasEnd $hasAfter
    } -result {1 0 0}

test message-history-top-hole-fetched-once-at-a-time {opening a chat twice with a hole above its newest row asks the archive once; the answer lets the next open ask again} \
    {*}$msg_common \
    -body {
        set ts [ParseTimestamp 2024-06-15T12:00:00Z]
        msg_store [list [msg_msg timestamp $ts chat_jid alice@example.com \
            server_id s-top body top]]
        $::_client message messagestore hole add alice@example.com newer $ts
        set n0 [msg_mam_query_count]
        msg_history -chat alice@example.com -limit 10
        msg_history -chat alice@example.com -limit 10
        set iq [msg_last_mam_iq]
        set first [list [expr {[msg_mam_query_count] - $n0}] \
            [mam_iq_rsm $iq after]]
        # A short page that does not reach the end leaves the hole.
        msg_mam_finish $iq {} false
        msg_history -chat alice@example.com -limit 10
        list {*}$first [expr {[msg_mam_query_count] - $n0}]
    } -result {1 s-top 2}

test message-history-top-hole-left-to-a-running-catchup {opening a chat while the account's catch-up runs asks the archive nothing for the hole above its newest row: the walk reads it in order} \
    {*}$msg_common \
    -body {
        set ts [ParseTimestamp 2024-06-15T12:00:00Z]
        msg_store [list [msg_msg timestamp $ts chat_jid alice@example.com \
            server_id s-top body top]]
        $::_client message messagestore hole add alice@example.com newer $ts
        $::_client message CatchupStart ""
        set n0 [msg_mam_query_count]
        set shown [llength [msg_history -chat alice@example.com -limit 10]]
        list $shown [expr {[msg_mam_query_count] - $n0}]
    } -result {1 0}

test message-history-mam-default-cursor {default (no timestamp) uses cursor-based -before} \
    {*}$msg_common \
    -body {
        # Pre-store a message so there's a cursor server_id
        msg_store [list [msg_msg timestamp 100 chat_jid bob@example.com \
            server_id srv99 body old]]
        # Use a different chat that has no local data -> triggers cursor-less MAM
        tacky message history -acc $acc -chat carol@example.com -limit 10 \
            -command [list apply {{r} { set ::result $r }}]
        set iqStanza [lindex [$::_client conn get_written] end]
        set qnode [lindex [xsearch $iqStanza query -ns urn:xmpp:mam:2] 0]
        # Should NOT have start or end fields
        set hasStart [expr {[xsearch $qnode x field @var start] ne ""}]
        set hasEnd [expr {[xsearch $qnode x field @var end] ne ""}]
        list $hasStart $hasEnd
    } -result {0 0}

# =============================================================================
# History: poisoned-cursor recovery (demote on item-not-found + retry)
# =============================================================================

test message-history-nearest-citizen-skips-noncitizen \
    {cursor selection skips a non-citizen boundary row and anchors on the nearest citizen} \
    {*}$msg_common \
    -body {
        set tsN [ParseTimestamp 2024-03-01T10:00:00Z]
        set tsC [ParseTimestamp 2024-03-01T11:00:00Z]
        # Boundary row is a non-citizen (no server_id); a citizen sits just newer.
        msg_store [list \
            [msg_msg timestamp $tsN server_id "" body n] \
            [msg_msg timestamp $tsC server_id Cgood body c]]
        tacky message history -acc $acc -chat alice@example.com \
            -before $tsN -limit 50 \
            -command [list apply {{r} {}}]
        set q1 [lindex [xsearch [lindex [$::_client conn get_written] end] \
            query -ns urn:xmpp:mam:2] 0]
        xsearch $q1 set before -get body
    } -result {Cgood}

test message-history-demote-retry-recovers-older \
    {item-not-found on a poisoned cursor demotes it and retries from the next citizen} \
    {*}$msg_common \
    -body {
        set tsP [ParseTimestamp 2024-03-01T10:00:00Z]
        set tsQ [ParseTimestamp 2024-03-01T11:00:00Z]
        # Two citizens at/after the boundary; the nearer one carries a poisoned
        # server_id (a live stanza-id the server never archived).
        msg_store [list \
            [msg_msg timestamp $tsP server_id Pbad body p] \
            [msg_msg timestamp $tsQ server_id Qgood body q]]

        set ::result {}
        tacky message history -acc $acc -chat alice@example.com \
            -before $tsP -limit 50 \
            -command [list apply {{r} { set ::result $r }}]

        # First page must carry the nearest citizen, Pbad.
        set iq1 [lindex [$::_client conn get_written] end]
        set firstCursor [xsearch [lindex [xsearch $iq1 query -ns urn:xmpp:mam:2] 0] \
            set before -get body]

        # Server rejects it: not present in the archive.
        $::_client iq feed [j iq -type error -id [dict get $iq1 attrs id] {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]

        # Retry must reselect the next citizen, Qgood.
        set iq2 [lindex [$::_client conn get_written] end]
        set retryCursor [xsearch [lindex [xsearch $iq2 query -ns urn:xmpp:mam:2] 0] \
            set before -get body]

        # That page succeeds with an older archived message.
        msg_mam_respond {{id arcA from alice@example.com body {older one} stamp 2024-01-01T09:00:00Z}} -complete true

        set pSid [dict get [msg_row {chat_jid alice@example.com body p}] server_id]

        list $firstCursor $retryCursor $pSid [llength $::result] \
            [dict get [lindex $::result 0] content body]
    } -result {Pbad Qgood {} 1 {older one}}

test message-history-transient-error-no-demote \
    {a transient MAM error does not demote the cursor or retry} \
    {*}$msg_common \
    -body {
        set tsP [ParseTimestamp 2024-03-01T10:00:00Z]
        msg_store [list [msg_msg timestamp $tsP server_id Pbad body p]]
        set ::result none
        tacky message history -acc $acc -chat alice@example.com \
            -before $tsP -limit 50 \
            -command [list apply {{r} { set ::result $r }}]
        set queriesBefore [mam_iq_count]
        set iq1id [dict get [lindex [$::_client conn get_written] end] attrs id]
        $::_client iq feed [j iq -type error -id $iq1id {
            j error -type wait {
                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set queriesAfter [mam_iq_count]
        set pSid [dict get [msg_row {chat_jid alice@example.com body p}] server_id]
        list $queriesBefore $queriesAfter $pSid [llength $::result]
    } -result {1 1 Pbad 0}

# Answer the archive query just written with an IQ error.
proc msg_history_fails {} {
    set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
    $::_client iq feed [j iq -type error -id $iqId {
        j error -type wait {
            j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }]
}

test message-history-archive-error-with-nothing-local-is-reported \
    {an unreachable archive and an empty page is a failure, not "no more history"} \
    {*}$msg_common \
    -body {
        set tsP [ParseTimestamp 2024-03-01T10:00:00Z]
        msg_store [list [msg_msg timestamp $tsP server_id Pbad body p]]
        set ::result none
        set ::failure none
        tacky message history -acc $acc -chat alice@example.com \
            -before $tsP -limit 50 \
            -command [list apply {{r} { set ::result $r }}] \
            -onerror [list apply {{m} { set ::failure $m }}]
        msg_history_fails
        list $::result $::failure
    } -result {none {This server keeps no message archive}}

test message-history-archive-error-without-onerror-falls-back-to-local \
    {a caller with no -onerror still gets the empty page it always did} \
    {*}$msg_common \
    -body {
        set tsP [ParseTimestamp 2024-03-01T10:00:00Z]
        msg_store [list [msg_msg timestamp $tsP server_id Pbad body p]]
        set ::result none
        tacky message history -acc $acc -chat alice@example.com \
            -before $tsP -limit 50 \
            -command [list apply {{r} { set ::result $r }}]
        msg_history_fails
        llength $::result
    } -result 0

test message-history-archive-error-still-answers-a-partial-page \
    {rows to show make it an ordinary short page, not a failure} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 300 server_id s3 body c] \
            [msg_msg timestamp 500 server_id s5 body e]]
        $::_client message messagestore hole add alice@example.com newer 100
        set ::result none
        set ::failure none
        tacky message history -acc $acc -chat alice@example.com \
            -before 500 -limit 50 \
            -command [list apply {{r} { set ::result $r }}] \
            -onerror [list apply {{m} { set ::failure $m }}]
        msg_history_fails
        list [llength $::result] $::failure
    } -result {1 none}

test message-history-no-archive-takes-the-bounding-hole-away \
    {paging back to a hole on a server that keeps no archive: the hole goes, and the rows stored beyond it are the page rather than the end of the chat} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 server_id s1 body a] \
            [msg_msg timestamp 500 server_id s5 body e]]
        $::_client message messagestore hole add alice@example.com newer 100
        set ::result none
        set ::failure none
        tacky message history -acc $acc -chat alice@example.com \
            -before 500 -limit 50 \
            -command [list apply {{r} { set ::result $r }}] \
            -onerror [list apply {{m} { set ::failure $m }}]
        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        $::_client iq feed [j iq -type error -id $iqId {
            j error -type cancel { j feature-not-implemented -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list [lmap m $::result {dict get $m content body}] $::failure \
            [llength [$::_client message messagestore hole list alice@example.com]]
    } -result {a none 0}

test message-goto-remote-error-with-nothing-local-is-reported \
    {a jump that reached neither the archive nor the store failed} \
    {*}$msg_common \
    -body {
        set ::result none
        set ::failure none
        tacky message goto -acc $acc -chat alice@example.com \
            -date 500 -source remote -limit 50 \
            -command [list apply {{r} { set ::result $r }}] \
            -onerror [list apply {{m} { set ::failure $m }}]
        msg_history_fails
        list $::result $::failure
    } -result {none {This server keeps no message archive}}

# =============================================================================
# History: empty-body filtering + internal fill loop
# =============================================================================

test message-history-mam-drops-empty-body {empty-body MAM stanzas (receipts/markers) are parsed but never stored} \
    {*}$msg_common \
    -body {
        set result {}
        tacky message history -acc $acc -chat alice@example.com -limit 50 \
            -command [list apply {{r} { set ::result $r }}]
        msg_mam_respond {
            {id m1 from alice@example.com body "" stamp 2024-01-01T09:00:00Z}
            {id m2 from alice@example.com body "real" stamp 2024-01-01T09:01:00Z}
        } -complete true
        list [llength $result] \
             [dict get [lindex $result 0] content body] \
             [llength [msg_store_latest alice@example.com]]
    } -result {1 real 1}

test message-history-mam-fill-loop-stops-on-progress {a page with any displayable message responds immediately} \
    {*}$msg_common \
    -body {
        set result {}
        tacky message history -acc $acc -chat alice@example.com -limit 3 \
            -command [list apply {{r} { set ::result $r }}]
        set pagesBefore [mam_iq_count]
        # 3 stanzas, 1 displayable, archive not exhausted: one message is
        # progress enough; scroll-back paging fetches the rest later
        msg_mam_respond {
            {id e1 from alice@example.com body "" stamp 2024-01-01T09:00:00Z}
            {id r1 from alice@example.com body "one" stamp 2024-01-01T09:01:00Z}
            {id e2 from alice@example.com body "" stamp 2024-01-01T09:02:00Z}
        } -complete false
        list [lmap m $result { dict get $m content body }] \
            [expr {[mam_iq_count] == $pagesBefore}]
    } -result {one 1}

test message-history-mam-fill-loop-stops-on-complete {fill loop stops at archive end even with a short page} \
    {*}$msg_common \
    -body {
        set result {}
        tacky message history -acc $acc -chat alice@example.com -limit 5 \
            -command [list apply {{r} { set ::result $r }}]
        set pagesBefore [mam_iq_count]
        msg_mam_respond {
            {id r1 from alice@example.com body "only" stamp 2024-01-01T09:00:00Z}
        } -complete true
        list [llength $result] [expr {[mam_iq_count] == $pagesBefore}]
    } -result {1 1}

test message-history-mam-fill-loop-pages-through-empty {a wholly empty-body page is paged through, not surfaced as a stall} \
    {*}$msg_common \
    -body {
        set result {}
        tacky message history -acc $acc -chat alice@example.com -limit 2 \
            -command [list apply {{r} { set ::result $r }}]
        # page 1: entirely receipts/markers, more behind them
        msg_mam_respond {
            {id e1 from alice@example.com body "" stamp 2024-01-01T09:00:00Z}
            {id e2 from alice@example.com body "" stamp 2024-01-01T09:01:00Z}
        } -complete false
        # page 2: the real messages
        msg_mam_respond {
            {id r1 from alice@example.com body "x" stamp 2024-01-01T08:00:00Z}
            {id r2 from alice@example.com body "y" stamp 2024-01-01T08:30:00Z}
        } -complete true
        lmap m $result { dict get $m content body }
    } -result {x y}

test message-history-fill-loop-stops-at-page-cap \
    {an unbroken run of displayless pages stops rather than walking the archive} \
    {*}$msg_common \
    -body {
        set ::result pending
        tacky message history -acc $acc -chat alice@example.com -limit 2 \
            -command [list apply {{r} { set ::result $r }}]
        # Every page is receipts and the archive always claims more behind
        # them, so nothing but the cap ends this.
        for {set i 0} {$i < 25} {incr i} {
            msg_mam_respond [list [list id e$i from bob@example.com body "" \
                stamp 2024-01-01T09:00:00Z]] -complete false
        }
        list queries [msg_mam_query_count] answered [expr {$::result ne "pending"}]
    } -result {queries 20 answered 1}

# =============================================================================
# History: hole-aware
# =============================================================================

test message-history-hole-triggers-mam-on-pagination {cursor-based pagination across a hole triggers MAM fill} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 server_id s1 body a] \
            [msg_msg timestamp 500 server_id s5 body e]]
        $::_client message messagestore hole add alice@example.com newer 100
        # -before 500: local returns empty (hole sits between 100
        # and 500, truncating). bounded=true with cursor -> MAM fires.
        set written1 [$::_client conn get_written]
        tacky message history -acc $acc -chat alice@example.com \
            -before 500 -limit 50 \
            -command [list apply {{r} {}}]
        set written2 [$::_client conn get_written]
        expr {[llength $written2] > [llength $written1]}
    } -result {1}

test message-history-hole-initial-no-mam {bounded result on initial load (no cursor) does not trigger MAM} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 server_id s1 body a]]
        $::_client message messagestore hole add alice@example.com newer 100
        msg_store [list \
            [msg_msg timestamp 500 server_id s5 body e]]
        # get latest returns [e], bounded=true. Initial load (no
        # cursor): we show what we have without firing MAM. User
        # triggers fill by scrolling into the hole.
        set written1 [$::_client conn get_written]
        tacky message history -acc $acc -chat alice@example.com -limit 50 \
            -command [list apply {{r} {}}]
        set written2 [$::_client conn get_written]
        expr {[llength $written2] == [llength $written1]}
    } -result {1}

test message-history-mam-sweeps-bounding-hole {MAM response with overlap sweeps prior hole} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 server_id s1 body anchor]]
        $::_client message messagestore hole add alice@example.com newer 100
        set sentBefore [llength [$::_client message messagestore hole list alice@example.com]]
        # Trigger -before pagination past the hole (should hit MAM)
        tacky message history -acc $acc -chat alice@example.com \
            -before 100 -limit 50 \
            -command [list apply {{r} {}}]
        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]
        # MAM returns older history (no overlap with current cache,
        # complete=false -> places a new hole at the far older edge)
        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id mam1 queryid $qid \
                from alice@example.com/phone body older \
                stamp 2024-01-01T10:00:00Z]
        }]
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete false {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body mam1
                    j last -body mam1
                }
            }
        }]
        set sentAfter [llength [$::_client message messagestore hole list alice@example.com]]
        # Sweep removed the cursor-side hole; placement added a new
        # one at the far older edge. Net: still 1.
        list $sentBefore $sentAfter
    } -result {1 1}

test message-history-mam-complete-removes-bounding-hole {MAM complete=true on a bounded fetch clears the bounding hole} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 server_id s1 body anchor]]
        $::_client message messagestore hole add alice@example.com older 100
        # -before 100: local empty + bounded (hole older than cursor)
        # -> MAM fires. Server says "complete=true" -> archive exhausted
        # in the older direction. The bounding hole must clear.
        tacky message history -acc $acc -chat alice@example.com \
            -before 100 -limit 50 \
            -command [list apply {{r} {}}]
        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm
            }
        }]
        llength [$::_client message messagestore hole list \
            alice@example.com]
    } -result {0}

test message-history-complete-page-returns-the-rows-behind-the-hole-it-clears \
    {an empty complete page answers the local rows the cleared hole hid, as the archive no longer has them} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 100 server_id s1 body old]]
        $::_client message messagestore hole add alice@example.com newer 100
        msg_store [list [msg_msg timestamp 500 server_id s5 body new]]
        # A reset archive knows s5 but nothing before it.
        set ::_got ""
        tacky message history -acc $acc -chat alice@example.com \
            -before 500 -limit 50 \
            -command [list apply {{r} {set ::_got $r}}]
        msg_mam_respond {} -complete true
        list [lmap m $::_got {dict get $m content body}] \
            [llength [$::_client message messagestore hole list alice@example.com]]
    } -result {old 0}

# =============================================================================
# History: cancel
# =============================================================================

test message-history-cancel-suppresses-callback {cancel tag prevents fetch callback} \
    {*}$msg_common \
    -body {
        set ::result UNTOUCHED
        tacky message history -acc $acc -chat bob@example.com -limit 50 \
            -tag mytag \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]

        # Cancel before MAM response arrives
        tacky message cancel -acc $acc -tag mytag

        # Feed a MAM result + fin
        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid1 queryid $qid from bob@example.com \
                          body "hello" stamp 2024-01-01T10:00:00Z]
        }]
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body sid1
                    j last -body sid1
                }
            }
        }]

        # Callback should NOT have fired
        set ::result
    } -result UNTOUCHED

test message-history-cancel-still-stores {cancel suppresses callback but stores messages} \
    {*}$msg_common \
    -body {
        tacky message history -acc $acc -chat bob@example.com -limit 50 \
            -tag mytag \
            -command [list apply {{r} {}}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]

        tacky message cancel -acc $acc -tag mytag

        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid1 queryid $qid from bob@example.com \
                          body "stored msg" stamp 2024-01-01T10:00:00Z]
        }]
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body sid1
                    j last -body sid1
                }
            }
        }]

        # Messages should still be in local store
        set local [msg_store_latest bob@example.com]
        list [llength $local] [dict get [lindex $local 0] content body]
    } -result {1 {stored msg}}

# A cancelled call still owes its caller one answer: the error `cancelled`,
# at once, and nothing when the archive answers later.
proc msg_feed_fin {iqId qid {body x} {sid sid1}} {
    $::_client mam onResultMessage [j message -from user@test.example.com {
        j #as-is [mam_result id $sid queryid $qid from bob@example.com \
                      body $body stamp 2024-01-01T10:00:00Z]
    }]
    $::_client iq feed [j iq -type result -id $iqId {
        j fin -ns urn:xmpp:mam:2 -complete true {
            j set -ns http://jabber.org/protocol/rsm {
                j first -body $sid
                j last -body $sid
            }
        }
    }]
}

test message-history-cancel-answers-cancelled {a cancelled history call answers -onerror cancelled once, at once} \
    {*}$msg_common \
    -body {
        set ::replies {}
        tacky message history -acc $acc -chat bob@example.com -limit 50 -tag mytag \
            -command [list apply {{r} { lappend ::replies ok }}] \
            -onerror [list apply {{e} { lappend ::replies [list err $e] }}]
        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]
        tacky message cancel -acc $acc -tag mytag
        set atCancel $::replies
        msg_feed_fin $iqId $qid
        list $atCancel $::replies
    } -result {{{err cancelled}} {{err cancelled}}}

test message-history-cancel-then-same-tag {a call cancelled and replaced under its tag answers only its cancel; the new one answers itself} \
    {*}$msg_common \
    -body {
        set ::replies {}
        tacky message history -acc $acc -chat bob@example.com -limit 50 -tag t \
            -command [list apply {{r} { lappend ::replies [list a ok] }}] \
            -onerror [list apply {{e} { lappend ::replies [list a $e] }}]
        set iqA [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qA [mam_queryid]
        tacky message cancel -acc $acc -tag t
        tacky message history -acc $acc -chat bob@example.com -limit 50 -tag t \
            -command [list apply {{r} { lappend ::replies [list b ok] }}] \
            -onerror [list apply {{e} { lappend ::replies [list b $e] }}]
        set iqB [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qB [mam_queryid]
        msg_feed_fin $iqA $qA first sidA
        msg_feed_fin $iqB $qB second sidB
        set ::replies
    } -result {{a cancelled} {b ok}}

test message-goto-cancel-answers-cancelled {a cancelled remote goto answers -onerror cancelled once} \
    {*}$msg_common \
    -body {
        set ::replies {}
        tacky message goto -acc $acc -chat alice@example.com \
            -date [ParseTimestamp 2024-06-15T12:00:00Z] -source remote -limit 50 -tag g \
            -command [list apply {{r} { lappend ::replies ok }}] \
            -onerror [list apply {{e} { lappend ::replies [list err $e] }}]
        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]
        tacky message cancel -acc $acc -tag g
        msg_feed_fin $iqId $qid
        set ::replies
    } -result {{err cancelled}}

test message-search-cancel-answers-cancelled {a cancelled remote search answers -onerror cancelled once} \
    {*}$msg_common \
    -body {
        msg_prime_search
        set ::replies {}
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "test" -tag s \
            -command [list apply {{r} { lappend ::replies ok }}] \
            -onerror [list apply {{e} { lappend ::replies [list err $e] }}]
        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]
        tacky message cancel -acc $acc -tag s
        msg_feed_fin $iqId $qid
        set ::replies
    } -result {{err cancelled}}

test message-history-no-tag-unaffected-by-cancel {cancel with unknown tag is harmless} \
    {*}$msg_common \
    -body {
        tacky message cancel -acc $acc -tag nonexistent
        set result [msg_history -chat bob@example.com -limit 50]
        # Should proceed normally (triggers MAM since no local)
        set written [$::_client conn get_written]
        expr {[llength $written] > 0}
    } -result 1

# =============================================================================
# Goto
# =============================================================================

test message-goto-local {goto -source local returns getAround result with anchor} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 body a] \
            [msg_msg timestamp 200 body b] \
            [msg_msg timestamp 300 body c] \
            [msg_msg timestamp 400 body d] \
            [msg_msg timestamp 500 body e]]
        set written1 [$::_client conn get_written]
        set result [msg_goto -chat alice@example.com -date 300 -source local -limit 4]
        set written2 [$::_client conn get_written]
        set msgs [dict get $result messages]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 2] content body] \
             [dict get [lindex $msgs end] content body] \
             [dict get $result anchor] \
             [expr {[llength $written1] == [llength $written2]}]
    } -result {5 a c e 300 1}

test message-goto-remote {goto -source remote fetches MAM then returns getAround} \
    {*}$msg_common \
    -body {
        set result {}
        tacky message goto -acc $acc -chat alice@example.com \
            -date [ParseTimestamp 2024-06-15T12:00:00Z] \
            -source remote -limit 50 \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]

        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid1 queryid $qid \
                from alice@example.com/phone body "remote msg" \
                stamp 2024-06-15T12:00:00Z]
        }]
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body sid1
                    j last -body sid1
                }
            }
        }]

        set msgs [dict get $result messages]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [expr {[dict get $result anchor] ne ""}]
    } -result {1 {remote msg} 1}

test message-goto-remote-error-falls-back {goto -source remote falls back to local on MAM error} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 100 body local-only]]
        set result {}
        tacky message goto -acc $acc -chat alice@example.com \
            -date 100 -source remote -limit 50 \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        $::_client iq feed [j iq -type error -id $iqId {
            j error -type cancel { j feature-not-implemented }
        }]

        set msgs [dict get $result messages]
        list [llength $msgs] [dict get [lindex $msgs 0] content body]
    } -result {1 local-only}

# goto -source remote fetches an island: nothing older than -start was
# queried, and a short page leaves archive above it. Both edges get a hole.

test message-goto-remote-wraps-page-with-holes {a short goto page gets holes on both edges} \
    {*}$msg_common \
    -body {
        tacky message goto -acc $acc -chat alice@example.com \
            -date [ParseTimestamp 2024-06-15T12:00:00Z] \
            -source remote -limit 50 \
            -command [list apply {{r} {}}]
        msg_mam_respond {
            {id sid1 body first stamp 2024-06-15T12:00:00Z}
            {id sid2 body second stamp 2024-06-15T12:05:00Z}
        } -complete false

        set holes [$::_client message messagestore hole list alice@example.com]
        set minTs [ParseTimestamp 2024-06-15T12:00:00Z]
        set maxTs [ParseTimestamp 2024-06-15T12:05:00Z]
        list [llength $holes] \
             [expr {[lindex $holes 0] < $minTs}] \
             [expr {[lindex $holes 1] > $maxTs}]
    } -result {2 1 1}

test message-goto-remote-complete-leaves-newer-edge-open {a goto page reaching the archive end gets no newer hole} \
    {*}$msg_common \
    -body {
        tacky message goto -acc $acc -chat alice@example.com \
            -date [ParseTimestamp 2024-06-15T12:00:00Z] \
            -source remote -limit 50 \
            -command [list apply {{r} {}}]
        msg_mam_respond {
            {id sid1 body first stamp 2024-06-15T12:00:00Z}
            {id sid2 body second stamp 2024-06-15T12:05:00Z}
        } -complete true

        set holes [$::_client message messagestore hole list alice@example.com]
        list [llength $holes] \
             [expr {[lindex $holes 0] < [ParseTimestamp 2024-06-15T12:00:00Z]}]
    } -result {1 1}

test message-goto-remote-sweeps-hole-inside-page {jumping to a search hit sweeps the wrap hole the search left inside the fetched run} \
    {*}$msg_common \
    -body {
        msg_prime_search
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 -command [list apply {{r} {}}]
        msg_mam_respond {
            {id sid1 body "needle in haystack" stamp 2024-06-15T12:00:00Z}
        } -complete true

        # The jump refetches the hit plus its neighbour, proving that span
        # contiguous and the wrap hole between them false.
        set result {}
        tacky message goto -acc $acc -chat alice@example.com \
            -date [ParseTimestamp 2024-06-15T12:00:00Z] \
            -source remote -limit 50 \
            -command [list apply {{r} { set ::result $r }}]
        msg_mam_respond {
            {id sid1 body "needle in haystack" stamp 2024-06-15T12:00:00Z}
            {id sid2 body after stamp 2024-06-15T12:05:00Z}
        } -complete false

        set holes [$::_client message messagestore hole list alice@example.com]
        list [llength [dict get $result messages]] \
             [llength $holes] \
             [expr {[lindex $holes 0] < [ParseTimestamp 2024-06-15T12:00:00Z]}] \
             [expr {[lindex $holes 1] > [ParseTimestamp 2024-06-15T12:05:00Z]}]
    } -result {2 2 1 1}

# =============================================================================
# Catchup
# =============================================================================

test message-catchup-on-ready {OnReady sends global MAM query with before and no with} \
    {*}$msg_common \
    -body {
        msg_ready
        set iq [mam_catchup_iq]
        set qnode [lindex [xsearch $iq query -ns urn:xmpp:mam:2] 0]
        set hasWith [expr {[xsearch $qnode x field @var with] ne ""}]
        set hasBefore [expr {[xsearch $iq query set before] ne ""}]
        list [expr {!$hasWith}] $hasBefore
    } -result {1 1}

test message-catchup-routes-incoming {catchup stores incoming message under sender's bare JID} \
    {*}$msg_common \
    -body {
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id s1 queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body "hi there" stamp 2024-01-01T10:00:00Z]]
        set msgs [msg_store_latest alice@example.com]
        list [llength $msgs] [dict get [lindex $msgs 0] content body]
    } -result {1 {hi there}}

test message-catchup-routes-outgoing {catchup stores outgoing message under recipient's bare JID} \
    {*}$msg_common \
    -body {
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id s1 queryid $qid \
                from user@test.example.com/res to bob@example.com \
                body "hey bob" stamp 2024-01-01T10:00:00Z]]
        set msgs [msg_store_latest bob@example.com]
        list [llength $msgs] [dict get [lindex $msgs 0] content body]
    } -result {1 {hey bob}}

test message-catchup-emits-done {catchup emits CatchupDone with correct count} \
    {*}$msg_common \
    -body {
        set ::_done {}
        tacky listen message <CatchupDone> {apply {{ev} { set ::_done $ev }}}
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id s1 queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body msg1 stamp 2024-01-01T10:00:00Z] \
            [mam_result id s2 queryid $qid \
                from bob@example.com/laptop to user@test.example.com \
                body msg2 stamp 2024-01-01T11:00:00Z]]
        dict get $_done -count
    } -result {2}

# An errored page is asked for once more, then the run
# settles with what it has; the next connect walks again from the same
# anchor.
test message-catchup-mam-error {a MAM error is retried once, then CatchupDone carries count 0} \
    {*}$msg_common \
    -body {
        set ::_done {}
        tacky listen message <CatchupDone> {apply {{ev} { set ::_done $ev }}}
        msg_ready
        msg_mam_fail [mam_catchup_iq] internal-server-error
        set retried [msg_mam_query_count]
        set doneAfterOne [expr {$::_done ne ""}]
        msg_mam_fail [msg_last_mam_iq] internal-server-error
        list $retried $doneAfterOne [dict get $_done -count] [msg_mam_query_count]
    } -result {2 0 0 2}

# RVL-TCL M2/M11: a server with no archive answered every catch-up with
# an error, and each connect left a `newer` hole above every chat; after
# the next live row the chat's view stopped at the hole, and paging back
# failed with the archive's error. A query refused as a service the
# server does not have ends the run with no hole, takes back the holes
# earlier runs left, and the next connect asks nothing.
test message-catchup-no-archive-places-no-hole {a catch-up refused service-unavailable is not retried, places no hole, takes the old ones back and tells no-archive; the next connect asks the archive nothing} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] \
            chat_jid alice@example.com server_id s_old body anchor]]
        $::_client message messagestore hole add alice@example.com newer \
            [ParseTimestamp 2024-01-01T09:00:00Z]
        set ::_done {}
        tacky listen message <CatchupDone> {apply {{ev} {
            if {[dict get $ev -jid] eq ""} { set ::_done $ev }
        }}}
        msg_ready
        msg_mam_fail [msg_last_mam_iq] service-unavailable
        set asked [msg_mam_query_count]
        set holes [llength [$::_client message messagestore hole list alice@example.com]]
        set reason [dict getdef $::_done -reason ""]
        msg_ready
        list $asked $holes $reason [msg_mam_query_count]
    } -result {1 0 no-archive 1}

test message-catchup-transient-error-still-places-holes {a catch-up error of type wait (or any other condition) is retried and then leaves the reconnect hole, as before} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] \
            chat_jid alice@example.com server_id s_old body anchor]]
        msg_ready
        msg_peek_empty
        foreach k {1 2} {
            set iq [msg_last_mam_iq]
            $::_client iq feed [j iq -type error -id [dict get $iq attrs id] {
                j error -type wait { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
        list [msg_mam_query_count] \
            [llength [$::_client message messagestore hole list alice@example.com]]
    } -result {3 1}

test message-catchup-skips-empty-body {catchup skips messages without body} \
    {*}$msg_common \
    -body {
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id s1 queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body "" stamp 2024-01-01T10:00:00Z]]
        llength [msg_store_latest alice@example.com]
    } -result {0}

test message-catchup-dedup-with-live {catchup deduplicates against live messages} \
    {*}$msg_common \
    -body {
        msg_ready
        # Live message arrives with server_id
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "live msg"
            j stanza-id -ns urn:xmpp:sid:0 -id s1 -by user@test.example.com
        }]
        # Catchup returns same message
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id s1 queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body "live msg" stamp 2024-01-01T10:00:00Z]]
        llength [msg_store_latest alice@example.com]
    } -result {1}

test message-catchup-dedup-no-ids {catchup deduplicates messages without server/origin IDs (IRC bridges)} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp [ParseTimestamp 2024-01-01T10:00:00Z] \
                chat_jid alice@example.com from_jid alice@example.com \
                body "bridge msg" server_id "" own_id ""] \
            [msg_msg timestamp [ParseTimestamp 2024-01-01T11:00:00Z] \
                chat_jid alice@example.com from_jid alice@example.com \
                body "bridge msg 2" server_id "" own_id ""]]
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id "" queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body "bridge msg" stamp 2024-01-01T10:00:00Z] \
            [mam_result id "" queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body "bridge msg 2" stamp 2024-01-01T11:00:00Z]]
        $::_client message messagestore count alice@example.com message
    } -result {2}

test message-catchup-emits-no-new {catchup stores without announcing arrivals} \
    {*}$msg_common \
    -body {
        set ::_count 0
        tacky listen message <New> {apply {{ev} { incr ::_count }}}
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id s1 queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body msg1 stamp 2024-01-01T10:00:00Z] \
            [mam_result id s2 queryid $qid \
                from bob@example.com/phone to user@test.example.com \
                body msg2 stamp 2024-01-01T11:00:00Z] \
            [mam_result id s3 queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body msg3 stamp 2024-01-01T12:00:00Z]]
        list $::_count \
             [llength [msg_store_latest alice@example.com]] \
             [llength [msg_store_latest bob@example.com]]
    } -result {0 2 1}

test message-catchup-done-per-chat {CatchupDone fires per chat that gained messages, then account-wide} \
    {*}$msg_common \
    -body {
        set ::_events {}
        tacky listen message <CatchupDone> {apply {{ev} {
            lappend ::_events [dict get $ev -jid]:[dict get $ev -count]
        }}}
        # The first chat already holds s1, so that entry dedups and only
        # its second message counts; the other chat is wholly new.
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T10:00:00Z] \
            chat_jid alice@example.com server_id s1 body msg1]]
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id s1 queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body msg1 stamp 2024-01-01T10:00:00Z] \
            [mam_result id s2 queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body msg2 stamp 2024-01-01T11:00:00Z] \
            [mam_result id s3 queryid $qid \
                from bob@example.com/phone to user@test.example.com \
                body msg3 stamp 2024-01-01T12:00:00Z]]
        set ::_events
    } -result {alice@example.com:1 bob@example.com:1 :2}

test message-catchup-done-skips-untouched-chat {a chat whose page entries all dedup emits no CatchupDone} \
    {*}$msg_common \
    -body {
        set ::_jids {}
        tacky listen message <CatchupDone> {apply {{ev} {
            lappend ::_jids [dict get $ev -jid]
        }}}
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T10:00:00Z] \
            chat_jid alice@example.com server_id s1 body msg1]]
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id s1 queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body msg1 stamp 2024-01-01T10:00:00Z]]
        set ::_jids
    } -result {{}}

test message-catchup-brackets-account-sync {the account sync opens with CatchupStarted and closes with CatchupDone} \
    {*}$msg_common \
    -body {
        set ::_events {}
        foreach ev {<CatchupStarted> <CatchupDone>} {
            tacky listen message $ev [list apply {{name ev} {
                lappend ::_events $name:[dict get $ev -jid]
            }} $ev]
        }
        msg_ready
        set opened $::_events
        msg_catchup_finish {}
        list $opened $::_events
    } -result {<CatchupStarted>: {<CatchupStarted>: <CatchupDone>:}}

test message-catchup-disconnect-closes-bracket {a disconnect settles a sync whose results never arrive} \
    {*}$msg_common \
    -body {
        set ::_events {}
        tacky listen message <CatchupDone> {apply {{ev} {
            lappend ::_events [dict get $ev -jid]:[dict get $ev -count]
        }}}
        msg_ready
        set before $::_events
        # The query outlives the drop, but it cannot answer until the session
        # is back - too long to leave the sync showing as running.
        $::_client conn fire_disconnect "network gone"
        list $before $::_events
    } -result {{} :0}

# Audit S23: a run cut short after its first page stored rows still tells
# each such chat its <CatchupDone> (what notify alerts on); the next run
# starts past those rows and would never tell them.
test message-catchup-cut-short-still-tells-its-chats {a drop after a page that stored rows emits that chat's CatchupDone before the account's} \
    {*}$msg_common \
    -body {
        set ::_events {}
        tacky listen message <CatchupDone> {apply {{ev} {
            lappend ::_events [dict get $ev -jid]:[dict get $ev -count]
        }}}
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id s1 queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body msg1 stamp 2024-01-01T10:00:00Z]] false
        set more [expr {[msg_last_mam_iq] ne [mam_catchup_iq]}]
        $::_client conn fire_disconnect "network gone"
        list $more $::_events
    } -result {1 {alice@example.com:1 :0}}

test message-catchup-settles-once-across-a-drop {the query answering later does not re-close a settled bracket} \
    {*}$msg_common \
    -body {
        set ::_events {}
        tacky listen message <CatchupDone> {apply {{ev} {
            lappend ::_events [dict get $ev -jid]:[dict get $ev -count]
        }}}
        msg_ready
        $::_client conn fire_disconnect "network gone"
        set afterDrop $::_events
        # mam kept the callback, so the sync's own query still lands.
        msg_catchup_finish {}
        list $afterDrop $::_events
    } -result {:0 :0}

test message-muc-catchup-start-carries-room {a room sync opens under the room's jid, not the account's} \
    {*}$msg_common \
    -body {
        set ::_jids {}
        tacky listen message <CatchupStarted> {apply {{ev} {
            lappend ::_jids [dict get $ev -jid]
        }}}
        msg_ready
        msg_catchup_finish {}
        set ::_jids {}
        msg_muc_join room@muc.example.com me
        set ::_jids
    } -result {room@muc.example.com?join}

test message-catchup-still-moves-chatlist {a stored catchup message still updates chat ordering} \
    {*}$msg_common \
    -body {
        set ::_updated {}
        tacky listen chats <Updated> {apply {{ev} {
            lappend ::_updated [dict get $ev -jid]
        }}}
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [mam_result id s1 queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body msg1 stamp 2024-01-01T10:00:00Z]]
        # chats debounces its emits on `after idle`.
        update idletasks
        set ::_updated
    } -result {alice@example.com}

test message-catchup-still-patches {a reaction in a catchup page still patches in place} \
    {*}$msg_common \
    -body {
        set ::_reactions 0
        tacky listen message <Reactions> {apply {{ev} { incr ::_reactions }}}
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T10:00:00Z] \
            chat_jid alice@example.com server_id s1 body target]]
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list \
            [j result -ns urn:xmpp:mam:2 -id r1 -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2024-01-01T11:00:00Z
                    j message -from alice@example.com/phone \
                            -to user@test.example.com {
                        j reactions -ns urn:xmpp:reactions:0 -id s1 {
                            j reaction -body 👍
                        }
                    }
                }
            }]]
        set ::_reactions
    } -result {1}

# Mention detection (feeds the notification policy; rooms only).
proc msg_mention_at {jid ts} {
    return [$::_client message messagestore mentionAt $jid $ts]
}

proc msg_room_says {nick body} {
    $::_client conn feed [j message -type groupchat \
        -from room@muc.example.com/$nick { j body -body $body }]
    set res [$::_client message messagestore get latest room@muc.example.com?join]
    set ts [dict get [lindex [dict get $res messages] end] timestamp]
    return [msg_mention_at room@muc.example.com?join $ts]
}

# Our nick in the text counts only with muc_legacy_mentions on (libtacky#55,
# the user's ruling of 2026-11-28).
proc msg_legacy_mentions {script} {
    tacky setting set -key muc_legacy_mentions -value 1
    try {
        uplevel 1 $script
    } finally {
        tacky setting set -key muc_legacy_mentions -value ""
    }
}

test message-mention-nick-match {our nick in a room message's text is no mention by default; with muc_legacy_mentions on it is, however it stands (libtacky#55)} \
    {*}$msg_common \
    -body {
        msg_muc_join room@muc.example.com bob
        set off [list [msg_room_says alice "bob: ping"] [msg_room_says alice "hi @BOB"] [msg_room_says alice "hi BOB"]]
        msg_legacy_mentions {
            set on [list [msg_room_says alice "bob: pong"] [msg_room_says alice "bye @BOB"] [msg_room_says alice "bye BOB"]]
        }
        list $off $on
    } -result {{0 0 0} {1 1 1}}

test message-mention-word-boundary {a longer word containing the nick is not a mention} \
    {*}$msg_common \
    -body {
        msg_muc_join room@muc.example.com bob
        msg_legacy_mentions { msg_room_says alice "bobby was here" }
    } -result {0}

test message-mention-nick-is-literal {regex characters in a nick match literally} \
    {*}$msg_common \
    -body {
        msg_muc_join room@muc.example.com a.b
        msg_legacy_mentions { list [msg_room_says alice "axb: hello"] [msg_room_says alice "a.b: hello"] }
    } -result {0 1}

test message-mention-own-message-never {our own room message never mentions us} \
    {*}$msg_common \
    -body {
        msg_muc_join room@muc.example.com bob
        msg_room_says bob "bob: talking to myself"
    } -result {0}

test message-mention-direct-chat-never {a 1:1 message is never a mention} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -id d1 \
            -from alice@example.com/phone { j body -body "user hello" }]
        set res [$::_client message messagestore get latest alice@example.com]
        set ts [dict get [lindex [dict get $res messages] end] timestamp]
        msg_mention_at alice@example.com $ts
    } -result {0}

test message-mention-set-on-mam-path {the flag is stamped on the MAM path too (muc_legacy_mentions on)} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com bob
        set iq [mam_iq_to room@muc.example.com]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_legacy_mentions {
            msg_mam_finish $iq [list \
                [mam_result id r9 queryid $qid \
                    from room@muc.example.com/alice type groupchat \
                    body "bob: from the archive" stamp 2024-01-01T10:00:00Z]]
        }
        set res [$::_client message messagestore get latest room@muc.example.com?join]
        set ts [dict get [lindex [dict get $res messages] end] timestamp]
        msg_mention_at room@muc.example.com?join $ts
    } -result {1}

test message-muc-catchup-on-join {joining a room queries its own archive} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com me
        set iq [mam_iq_to room@muc.example.com]
        set qnode [lindex [xsearch $iq query -ns urn:xmpp:mam:2] 0]
        set hasWith [expr {[xsearch $qnode x field @var with] ne ""}]
        list [expr {$iq ne ""}] [expr {!$hasWith}] \
             [expr {[xsearch $iq query set before] ne ""}]
    } -result {1 1 1}

test message-muc-catchup-stores-under-join-jid {room catchup stores under the ?join chat JID} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com me
        set iq [mam_iq_to room@muc.example.com]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id r1 queryid $qid \
                from room@muc.example.com/alice type groupchat \
                body "room msg" stamp 2024-01-01T10:00:00Z]]
        list [llength [msg_store_latest room@muc.example.com?join]] \
             [llength [msg_store_latest room@muc.example.com]] \
             [dict get [lindex [msg_store_latest room@muc.example.com?join] 0] \
                content body]
    } -result {1 0 {room msg}}

test message-muc-catchup-done-carries-room {room catchup settles with the room's jid} \
    {*}$msg_common \
    -body {
        set ::_events {}
        tacky listen message <CatchupDone> {apply {{ev} {
            lappend ::_events [dict get $ev -jid]:[dict get $ev -count]
        }}}
        msg_ready
        msg_catchup_finish {}
        set ::_events {}
        msg_muc_join room@muc.example.com me
        set iq [mam_iq_to room@muc.example.com]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id r1 queryid $qid \
                from room@muc.example.com/alice type groupchat \
                body "room msg" stamp 2024-01-01T10:00:00Z]]
        set ::_events
    } -result {room@muc.example.com?join:1}

test message-muc-catchup-incomplete-places-hole {an incomplete room catchup leaves an older-edge hole} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com me
        set iq [mam_iq_to room@muc.example.com]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id r1 queryid $qid \
                from room@muc.example.com/alice type groupchat \
                body "room msg" stamp 2024-01-01T10:00:00Z]] false
        llength [$::_client message messagestore hole list \
            room@muc.example.com?join]
    } -result {1}

test message-muc-catchup-dedups-join-replay {a replayed message already stored is not duplicated} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com me
        # The room replays a message before the catchup page lands.
        $::_client conn feed [j message -type groupchat \
            -from room@muc.example.com/alice {
            j body -body "room msg"
            j stanza-id -ns urn:xmpp:sid:0 -id r1 -by room@muc.example.com
            j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp 2024-01-01T10:00:00Z
        }]
        set iq [mam_iq_to room@muc.example.com]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id r1 queryid $qid \
                from room@muc.example.com/alice type groupchat \
                body "room msg" stamp 2024-01-01T10:00:00Z]]
        llength [msg_store_latest room@muc.example.com?join]
    } -result {1}

# A forward walk that stopped short leaves a bracket right after the anchor;
# the next walk proves the archive contiguous from the anchor up, so its
# page sweeps the bracket even though the anchor itself is not on the page.
# The join of a room whose archive has been read here asks the room for no
# history: the catch-up reads what the absence missed from the archive by
# id, and the history the room replays by default (20 messages, the same at
# every join, 50 KB each in the user's room of 139 OMEMO devices) was those
# bytes again (join.tcl ArchiveRead; the user, 2026-11-06).
proc msg_join_presence {room} {
    set found ""
    foreach stanza [$::_client conn get_written] {
        if {[dict get $stanza tag] eq "presence" && [string match $room/* [xsearch $stanza -get @to]]} {
            set found $stanza
        }
    }
    return $found
}

test message-muc-join-asks-no-history-once-the-archive-was-read {a room with a stored row under the room's id, or known to archive (urn:xmpp:mam:2 kept from its disco#info), is joined with <history maxstanzas='0'/>; a room with neither is joined with the room's default; a -history the host gives stands} \
    {*}$msg_common -body {
        set room r1@muc.example.com
        msg_store [list [msg_msg chat_jid $room?join from_jid $room/alice server_id c1 body old \
            timestamp [ParseTimestamp 2024-01-01T10:00:00Z]]]
        $::_client muc KeepFeatures $room {urn:xmpp:mam:2}
        $::_client muc join -jid $room -nick me
        set read [xsearch [msg_join_presence $room] x -ns http://jabber.org/protocol/muc history -get @maxstanzas]
        $::_client muc join -jid r2@muc.example.com -nick me
        set unread [llength [xsearch [msg_join_presence r2@muc.example.com] x -ns http://jabber.org/protocol/muc history]]
        $::_client muc join -jid r3@muc.example.com -nick me -history {maxstanzas 7}
        set given [xsearch [msg_join_presence r3@muc.example.com] x -ns http://jabber.org/protocol/muc history -get @maxstanzas]
        # A row of the room without the room's id (a live row of a room
        # that stamps none) is no archive read.
        msg_store [list [msg_msg chat_jid r4@muc.example.com?join from_jid r4@muc.example.com/alice body live \
            timestamp [ParseTimestamp 2024-01-01T10:00:00Z]]]
        $::_client muc join -jid r4@muc.example.com -nick me
        set plain [llength [xsearch [msg_join_presence r4@muc.example.com] x -ns http://jabber.org/protocol/muc history]]
        # Nothing stored, but the room said it archives (its disco#info,
        # kept from a past connection): no history either; a room kept
        # with other features only keeps the default.
        $::_client muc KeepFeatures r5@muc.example.com {urn:xmpp:mam:2 muc_open}
        $::_client muc join -jid r5@muc.example.com -nick me
        set archived [xsearch [msg_join_presence r5@muc.example.com] x -ns http://jabber.org/protocol/muc history -get @maxstanzas]
        $::_client muc KeepFeatures r6@muc.example.com {muc_membersonly}
        $::_client muc join -jid r6@muc.example.com -nick me
        set other [llength [xsearch [msg_join_presence r6@muc.example.com] x -ns http://jabber.org/protocol/muc history]]
        list $read $unread $given $plain $archived $other
    } -result {0 0 7 0 0 0}

# RVL-TCL M3: a room read from its archive was joined with no history for
# ever, whether or not it still kept the archive: an owner turning
# archiving off, or a room that never said, lost every absence. Only a
# room that says it keeps one (now, or when it last answered) is joined
# with none; the others ask for the span since their newest stored row.
test message-muc-join-without-the-room-archive-asks-the-absence {a room read from its archive that says it keeps none, or never said, is joined with <history seconds/> covering the time since its newest stored row; one that says it keeps one with maxstanzas 0} \
    {*}$msg_common -body {
        set newest [expr {[clock microseconds] - 3600 * 1000000}]
        foreach room {r5@muc.example.com r6@muc.example.com r7@muc.example.com} {
            msg_store [list [msg_msg chat_jid $room?join from_jid $room/alice server_id c-$room \
                body old timestamp $newest]]
        }
        # r5 said it keeps none (archiving turned off); r6 never said; r7
        # said it keeps one.
        $::_client muc KeepFeatures r5@muc.example.com {muc_membersonly}
        $::_client muc KeepFeatures r7@muc.example.com {urn:xmpp:mam:2}
        set out {}
        foreach room {r5@muc.example.com r6@muc.example.com r7@muc.example.com} {
            $::_client muc join -jid $room -nick me
            set h [xsearch [msg_join_presence $room] x -ns http://jabber.org/protocol/muc history -get node]
            set secs [xsearch $h -get @seconds]
            lappend out [expr {$secs ne "" && $secs >= 3600 && $secs <= 3600 + 300 + 5}] \
                [xsearch $h -get @maxstanzas]
        }
        set out
    } -result {1 {} 1 {} 0 0}

test message-catchup-overlap-clears-reconnect-hole {the next forward walk sweeps the reconnect hole} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] \
                chat_jid alice@example.com server_id s_old body anchor]]
        msg_ready
        msg_catchup_stop_short
        set sentBefore [llength [$::_client message messagestore hole list \
            alice@example.com]]
        msg_ready
        # The peek reaches below the anchor (PeekStart): its row is on the
        # page, and the page closes the gap.
        set qid [xsearch [msg_last_mam_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish [msg_last_mam_iq] [list \
            [mam_result id s_old queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body anchor stamp 2024-01-01T09:00:00Z] \
            [mam_result id s_new queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body "new live" stamp 2024-01-01T11:00:00Z]]
        set sentAfter [llength [$::_client message messagestore hole list \
            alice@example.com]]
        list $sentBefore $sentAfter
    } -result {1 0}

test message-catchup-incomplete-places-hole {catchup with complete=false places older-edge hole for new chats} \
    {*}$msg_common \
    -body {
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish_short [list \
            [mam_result id s1 queryid $qid \
                from alice@example.com/phone to user@test.example.com \
                body msg1 stamp 2024-01-01T10:00:00Z]]
        # alice@example.com had no pre-existing citizens, so catchup
        # adds an older-edge hole below the catchup message.
        llength [$::_client message messagestore hole list alice@example.com]
    } -result {1}

# =============================================================================
# Reconnect holes (placed when a forward walk stops short)
# =============================================================================

test message-reconnect-places-holes {a forward walk that stops short places a newer-hole after each chat's newest citizen} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com \
                server_id s1 body alice-old]]
        msg_store [list \
            [msg_msg timestamp 200 chat_jid bob@example.com \
                server_id b1 body bob-old]]
        msg_ready
        set before [list [llength [$::_client message messagestore hole list \
                  alice@example.com]] \
             [llength [$::_client message messagestore hole list \
                  bob@example.com]]]
        msg_catchup_stop_short
        list {*}$before [llength [$::_client message messagestore hole list \
                  alice@example.com]] \
             [llength [$::_client message messagestore hole list \
                  bob@example.com]]
    } -result {0 0 1 1}

# The anchor chat's bracket goes once a walk from the anchor completes, even
# with nothing new on the page to sweep it; another chat's stays for its
# own page to prove (the walk said nothing about what is older than the
# anchor).
test message-reconnect-complete-walk-clears-the-anchor-bracket {a complete forward walk clears the bracket after the anchor} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com \
                server_id s1 body alice-old]]
        msg_store [list \
            [msg_msg timestamp 200 chat_jid bob@example.com \
                server_id b1 body bob-old]]
        msg_ready
        msg_catchup_stop_short
        msg_ready
        # The peek, empty and complete, holds no anchor id: the walk from
        # the id follows, and its complete page clears the bracket.
        msg_mam_finish [msg_last_mam_iq] {} true
        msg_mam_finish [msg_last_mam_iq] {} true
        list [llength [$::_client message messagestore hole list \
                  alice@example.com]] \
             [llength [$::_client message messagestore hole list \
                  bob@example.com]]
    } -result {1 0}

test message-reconnect-no-hole-without-citizens {chats without citizens get no hole} \
    {*}$msg_common \
    -body {
        # Pending outgoing exists but no real citizens
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com \
                own_id oid1 body pending server_status pending]]
        msg_ready
        llength [$::_client message messagestore hole list alice@example.com]
    } -result {0}

test message-reconnect-idempotent {repeated walks that stop short don't pile up holes} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com \
                server_id s1 body anchor]]
        foreach _ {1 2 3} {
            msg_ready
            msg_catchup_stop_short
        }
        llength [$::_client message messagestore hole list \
            alice@example.com]
    } -result {1}

# =============================================================================
# The link stays honest
# =============================================================================

test message-catchup-on-resumed {a resumed stream runs the catch-up too} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com server_id s1 body anchor]]
        msg_ready_resumed
        msg_peek_empty
        set iq [msg_last_mam_iq]
        list [expr {$iq ne ""}] [mam_iq_rsm $iq after]
    } -result {1 s1}

test message-catchup-forward-from-the-newest-id {with a message in the store the walk asks -after the newest 1:1 server id, no -before} \
    {*}$msg_common \
    -body {
        # In time order: the store keeps a batch's stamps monotonic.
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com server_id s1 body older] \
            [msg_msg timestamp 200 chat_jid alice@example.com server_id s2 body newer] \
            [msg_msg timestamp 300 chat_jid bob@example.com from_jid bob@example.com/laptop \
                server_id b2 body newest]]
        # A room's newer message is not the account archive's anchor.
        msg_store [list \
            [msg_msg timestamp 900 chat_jid room@muc.example.com?join \
                from_jid room@muc.example.com/x server_id r9 body room]]
        msg_ready
        msg_peek_empty
        set iq [msg_last_mam_iq]
        list [mam_iq_rsm $iq after] [mam_iq_has_rsm $iq before] [mam_iq_field $iq start]
    } -result {b2 0 {}}

# A server of several processes can archive Bob's message before Alice's
# and deliver Alice's first; a drop between the two left Bob's before the
# anchor in the archive. The peek brings it when the absence fits its page;
# past that the walk goes on after the newest stored row ReorderMarginUs or
# more below the anchor, not after the anchor itself (StartWalk). Until 1.2.14 Bob's message was never read (the MAM
# fuzzer's r_out_of_order_then_drop_busy).
test message-catchup-walk-reads-again-from-below-the-anchor \
    {with a stored row an hour below the newest, the walk after a peek that did not reach the anchor goes on after that row and stores what was archived before the anchor} \
    {*}$msg_common \
    -body {
        set t [ParseTimestamp 2024-01-01T10:00:00Z]
        msg_store [list \
            [msg_msg timestamp [expr {$t - 3600000000}] chat_jid alice@example.com server_id r0 body earlier] \
            [msg_msg timestamp $t chat_jid alice@example.com server_id b0 body delivered]]
        msg_ready
        msg_peek_empty
        set walk [msg_last_mam_iq]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [list \
            [mam_result id a0 queryid $qid from bob@example.com/laptop to $::acc \
                body archived-first stamp 2024-01-01T09:59:59Z]] true
        list [mam_iq_rsm $walk after] [llength [msg_store_latest bob@example.com]]
    } -result {r0 1}

# The re-read below the anchor is needed only when the link dropped within
# ReorderMarginUs of the anchor's arrival: a stream heard alive longer after
# it had the late message delivered on it (reorderSettled). The moment is
# the one the drop stored (noteLinkHeard, module_state message/link_heard);
# a server behind ours has the anchor's stamp moved on by the offset, and
# with no offset learnt, or no moment stored, the margin stays.
proc msg_reorder_case {heardAfterUs offsetUs} {
    set t [ParseTimestamp 2024-01-01T10:00:00Z]
    msg_store [list \
        [msg_msg timestamp [expr {$t - 3600000000}] chat_jid alice@example.com server_id r0 body earlier] \
        [msg_msg timestamp $t chat_jid alice@example.com server_id b0 body delivered]]
    set ops {}
    if {$heardAfterUs ne ""} {
        lappend ops [::tacky::core::storage::op_module_put_text [$::_client account_id] \
            message link_heard [expr {$t + $heardAfterUs}]]
    }
    if {$offsetUs ne ""} {
        lappend ops [::tacky::core::storage::op_module_put_text [$::_client account_id] \
            message server_offset $offsetUs]
    }
    if {[llength $ops]} { [$::_client store] commit $ops }
    msg_ready
    msg_peek_empty
    mam_iq_rsm [msg_last_mam_iq] after
}

test message-catchup-reorder-skipped-after-a-long-heard-stream \
    {the link heard a minute after the anchor came: the walk goes on after the anchor, nothing re-read} \
    {*}$msg_common \
    -body { msg_reorder_case 60000000 0 } -result b0

test message-catchup-reorder-kept-after-a-short-heard-stream \
    {the link heard two seconds after the anchor came: the walk goes on after the row below it} \
    {*}$msg_common \
    -body { msg_reorder_case 2000000 0 } -result r0

test message-catchup-reorder-kept-with-no-stored-heard \
    {no moment stored (a first connect, a restart of an older install): the walk goes on after the row below the anchor} \
    {*}$msg_common \
    -body { msg_reorder_case "" 0 } -result r0

test message-catchup-reorder-kept-with-the-server-behind \
    {a server two minutes behind: the anchor's stamp may be its, the minute heard is within the margin} \
    {*}$msg_common \
    -body { msg_reorder_case 60000000 -120000000 } -result r0

test message-catchup-reorder-kept-with-no-offset \
    {no server offset learnt: the margin stays} \
    {*}$msg_common \
    -body { msg_reorder_case 60000000 "" } -result r0

test message-drop-stores-the-link-heard \
    {a drop stores when the link was last heard, and a connection that says nothing of it stores nothing} \
    {*}$msg_common \
    -body {
        msg_ready
        $::_client conn fire_disconnect gone
        set none [catch {[$::_client store] module_get_text [$::_client account_id] message link_heard} v0]
        set none [expr {$none || $v0 eq ""}]
        msg_ready
        set heardMs [expr {[clock milliseconds] - 30000}]
        $::_client conn set_heard $heardMs 0
        $::_client conn fire_disconnect gone
        set v [[$::_client store] module_get_text [$::_client account_id] message link_heard]
        list $none [expr {$v == $heardMs * 1000}]
    } -result {1 1}

test message-catchup-forward-pages-to-complete-with-no-cap {the forward walk pages -after the last id until complete, past the first walk's page cap} \
    {*}$msg_common \
    -body {
        set ::_done {}
        tacky listen -tag catchupdone message <CatchupDone> \
            {apply {{ev} { if {[dict get $ev -jid] eq ""} { set ::_done [dict get $ev -count] } }}}
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        msg_peek_empty
        set cursors {}
        set pages [expr {$::tacky_message::MaxCatchupPages + 5}]
        for {set n 1} {$n <= $pages} {incr n} {
            set iq [msg_last_mam_iq]
            lappend cursors [mam_iq_rsm $iq after]
            set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
            set stamp [clock format [expr {1704100000 + $n * 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            msg_mam_finish $iq [list \
                [mam_result id s$n queryid $qid from alice@example.com/phone \
                    to user@test.example.com body "page $n" stamp $stamp]] \
                [expr {$n == $pages ? "true" : "false"}]
        }
        tacky unlisten catchupdone
        list [lindex $cursors 0] [lindex $cursors 1] [lindex $cursors end] \
            [msg_mam_query_count] $::_done \
            [llength [msg_store_latest alice@example.com 100]]
    } -result [list s0 s1 s[expr {$::tacky_message::MaxCatchupPages + 4}] \
        [expr {$::tacky_message::MaxCatchupPages + 6}] [expr {$::tacky_message::MaxCatchupPages + 5}] \
        [expr {$::tacky_message::MaxCatchupPages + 6}]]

# The anchor trimmed, all before it went with it: the archive starts after
# it, and the walk reads from there. The anchor's stamp would do only were it
# the server's; a live row's is ours, and a server an hour behind would have
# the walk start an hour past what it missed.
test message-catchup-unknown-anchor-falls-back-to-start {item-not-found for the anchor id asks from the archive's start, oldest first} \
    {*}$msg_common \
    -body {
        set ts [ParseTimestamp 2024-01-01T09:00:00Z]
        msg_store [list \
            [msg_msg timestamp $ts chat_jid alice@example.com server_id gone body anchor]]
        msg_ready
        msg_peek_empty
        msg_mam_fail [msg_last_mam_iq] item-not-found
        set iq [msg_last_mam_iq]
        set start [mam_iq_field $iq start]
        # Paging continues -after the page's last id, under the same start.
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id n1 queryid $qid from alice@example.com/phone \
                to user@test.example.com body one stamp 2024-01-01T09:30:00Z]] false
        set next [msg_last_mam_iq]
        list $start [mam_iq_has_rsm $iq after] [mam_iq_has_rsm $iq before] \
            [mam_iq_rsm $next after] [mam_iq_field $next start]
    } -result {{} 0 0 n1 {}}

test message-catchup-interrupted-clears-the-guard {an interruption settles the run so the next connect walks again} \
    {*}$msg_common \
    -body {
        set ::_done {}
        tacky listen -tag catchupdone message <CatchupDone> \
            {apply {{ev} { if {[dict get $ev -jid] eq ""} { lappend ::_done [dict get $ev -count] } }}}
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com server_id s1 body anchor]]
        msg_ready
        set one [msg_mam_query_count]
        $::_client conn fire_interrupted "no answer from the server within 1000ms of a probe"
        set settled $::_done
        # The stream resumed: a second walk goes out at once.
        msg_ready_resumed
        tacky unlisten catchupdone
        list $one $settled [msg_mam_query_count]
    } -result {1 0 2}

test message-catchup-ready-settles-a-stale-guard {a fresh ready settles a bracket its dead stream left open} \
    {*}$msg_common \
    -body {
        set ::_done {}
        tacky listen -tag catchupdone message <CatchupDone> \
            {apply {{ev} { if {[dict get $ev -jid] eq ""} { lappend ::_done [dict get $ev -count] } }}}
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com server_id s1 body anchor]]
        msg_ready
        # No <Interrupted>, no answer: an older extension, or a host that
        # missed it. The next ready must not be blocked by it.
        msg_ready
        tacky unlisten catchupdone
        list $::_done [msg_mam_query_count]
    } -result {0 2}

test message-first-walk-window {an empty store walks the last 30 days newest-first, up to the page cap, with older holes} \
    {*}$msg_common \
    -body {
        set ::_done {}
        tacky listen -tag catchupdone message <CatchupDone> \
            {apply {{ev} { if {[dict get $ev -jid] eq ""} { set ::_done [dict get $ev -count] } }}}
        msg_ready
        set iq [mam_catchup_iq]
        set start [ParseTimestamp [mam_iq_field $iq start]]
        set want [expr {[clock microseconds] - 30 * 86400 * 1000000}]
        set window [expr {abs($start - $want) < 60 * 1000000}]
        set cap $::tacky_message::MaxCatchupPages
        for {set n 1} {$n <= $cap} {incr n} {
            set iq [msg_last_mam_iq]
            set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
            set stamp [clock format [expr {1704100000 - $n * 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            msg_mam_finish $iq [list \
                [mam_result id p$n queryid $qid from alice@example.com/phone \
                    to user@test.example.com body "page $n" stamp $stamp]] false
        }
        tacky unlisten catchupdone
        list $window [mam_iq_has_rsm [mam_catchup_iq] before] [mam_iq_has_rsm [mam_catchup_iq] after] \
            [msg_mam_query_count] $::_done \
            [llength [$::_client message messagestore hole list alice@example.com]]
    } -result [list 1 1 0 $::tacky_message::MaxCatchupPages $::tacky_message::MaxCatchupPages 1]

# A new account's first walk: an archived OMEMO message this device cannot
# read comes back from omemo decryptForwarded marked omemo_unreadable, and is
# an unreadable verdict, counted in its day's run (test_message_unreadable);
# the first walk alone asks for skipUnreadable, which queues no repair. A
# page paged back once the walk has settled asks for none.
test message-first-walk-alone-skips-unreadable-omemo \
    {the first walk's page asks omemo for skipUnreadable and counts what it cannot read in a run; a history page once the walk has settled asks for none} \
    {*}$msg_common -body {
        set ::_asked {}
        mock_rename ::tacky_omemo decryptForwarded decryptForwarded.real
        mock_proc ::tacky_omemo decryptForwarded {msgNode {ts ""} {skip 0}} {
            if {[xsearch $msgNode encrypted] eq ""} { return $msgNode }
            lappend ::_asked $skip
            set node [j message -from alice@example.com/phone -type chat { j body -body "placeholder" }]
            if {$skip} { dict set node omemo_unreadable not_for_us }
            return $node
        }
        proc ::_fw_enc {id stamp qid} {
            set rn [mam_result_with $id $stamp [j message -from alice@example.com/phone -to $::acc -type chat -id o-$id {
                j encrypted -ns eu.siacs.conversations.axolotl { j payload -body AAAA }
            }]]
            dict set rn attrs queryid $qid
            return $rn
        }
        try {
            msg_ready
            set iq [msg_last_mam_iq]
            set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
            msg_mam_finish $iq [list [::_fw_enc w1 [msg_recent_stamp 300] $qid]] true
            update
            set during [lsort -unique $::_asked]
            set runs [llength [lmap m [msg_store_latest alice@example.com 10] {
                if {[dict getdef $m unreadable ""] ne "run"} continue; set m }]]
            # The walk has settled: a page paged back is not the walk's.
            set ::_asked {}
            set oldest [ParseTimestamp 2024-01-01T12:00:00Z]
            $::_client message messagestore store [list [dict create timestamp $oldest \
                chat_jid alice@example.com from_jid alice@example.com body newer server_id s9]]
            $::_client message messagestore hole add alice@example.com older $oldest
            tacky message history -acc $::acc -chat alice@example.com -before $oldest -limit 50 \
                -command [list apply {{r} {}}]
            set iq [msg_last_mam_iq]
            set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
            msg_mam_finish $iq [list [::_fw_enc p1 2024-01-01T10:00:00Z $qid]] true
            update
        } finally {
            rename ::_fw_enc {}
            mock_rename ::tacky_omemo decryptForwarded {}
            mock_rename ::tacky_omemo decryptForwarded.real decryptForwarded
        }
        list $during $runs $::_asked
    } -result {1 1 0}

# What the message module keeps for the next session under $key
# (module_state message/$key of the account's store), "" for nothing:
# what a restart would find.
proc msg_kept {key} {
    if {[catch {[$::_client store] module_get_text [$::_client account_id] message $key} v]} {
        return ""
    }
    return $v
}

# A first walk a drop cuts short walks on from where it got to once the
# next connect's own run has settled (accountwalk.tcl FirstWalkCursor,
# ContinueFirstWalk). Until 1.2.14 that run anchored at the newest row the
# first walk had stored and walked forward only: what was older than its
# last page, and every contact who wrote only there, was never asked for
# (the MAM fuzzer's r_first_sync_interrupted).
test message-first-walk-cut-short-walks-on-from-its-cursor \
    {a first walk dropped after its first page asks the page before it once the next connect's walk has settled, then forgets its cursor} \
    {*}$msg_common -body {
        msg_ready
        set first [msg_last_mam_iq]
        set start [mam_iq_field $first start]
        set qid [xsearch $first query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $first [list \
            [mam_result id s3 queryid $qid from alice@example.com/phone to $::acc body three stamp [msg_recent_stamp 300]] \
            [mam_result id s4 queryid $qid from alice@example.com/phone to $::acc body four stamp [msg_recent_stamp 200]]] false
        set cursor [msg_kept first_walk]
        $::_client conn fire_interrupted "connection reset"
        msg_ready
        # The next connect's own run: its peek, then the walk from the anchor.
        msg_peek_empty
        msg_mam_finish [msg_last_mam_iq] {} true
        update
        set cont [msg_last_mam_iq]
        set qid [xsearch $cont query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $cont [list \
            [mam_result id s1 queryid $qid from bob@example.com/laptop to $::acc body one stamp [msg_recent_stamp 900]]] true
        update
        list [expr {$cursor eq [list s3 $start 1]}] [mam_iq_rsm $cont before] \
            [expr {[mam_iq_field $cont start] eq $start}] \
            [llength [msg_store_latest bob@example.com 10]] \
            [msg_kept first_walk] [msg_mam_query_count]
    } -result {1 s3 1 1 {} 5}

# The first walk asks at the ready and holds its first page for the
# bookmarks (2026-10-27: until then the query itself waited, with the
# initial presence held behind it, and a call proposed meanwhile never
# rang; accountwalk.tcl FirstWalk).
test message-first-walk-asks-at-once-and-holds-its-first-page-for-the-bookmarks {the first walk's query goes at the ready; its first page is processed once the bookmarks answer} \
    {*}$msg_common \
    -body {
        set ::tacky_message::FirstWalkWaitMs 3000
        try {
            msg_ready
            set atReady [msg_mam_query_count]
            msg_mam_respond [list [list id w1 from alice@example.com/phone body hello]]
            set beforeBookmarks [llength [msg_store_latest alice@example.com]]
            $::_client emit bookmarks <Changed> -action clear
            set afterBookmarks [llength [msg_store_latest alice@example.com]]
            # A second connect in the same session does not wait again:
            # the store has its position now, and the walk goes forward.
            msg_ready_resumed
            list $atReady $beforeBookmarks $afterBookmarks [msg_mam_query_count]
        } finally {
            set ::tacky_message::FirstWalkWaitMs 0
        }
    } -result {1 0 1 2}

test message-first-walk-waits-three-seconds-at-most {without a bookmarks result the first page is processed on its own} \
    {*}$msg_common \
    -body {
        set ::tacky_message::FirstWalkWaitMs 50
        try {
            msg_ready
            msg_mam_respond [list [list id w1 from alice@example.com/phone body hello]]
            set atOnce [llength [msg_store_latest alice@example.com]]
            set ::_tick 0
            after 150 {set ::_tick 1}
            vwait ::_tick
            list [msg_mam_query_count] $atOnce [llength [msg_store_latest alice@example.com]]
        } finally {
            set ::tacky_message::FirstWalkWaitMs 0
        }
    } -result {1 0 1}

test message-first-walk-page-answers-after-the-wait {a first page answering after the wait is processed as it comes} \
    {*}$msg_common \
    -body {
        set ::tacky_message::FirstWalkWaitMs 50
        try {
            msg_ready
            set ::_tick 0
            after 150 {set ::_tick 1}
            vwait ::_tick
            msg_mam_respond [list [list id w1 from alice@example.com/phone body hello]]
            list [msg_mam_query_count] [llength [msg_store_latest alice@example.com]]
        } finally {
            set ::tacky_message::FirstWalkWaitMs 0
        }
    } -result {1 1}

test message-first-walk-interrupted-while-waiting {an interruption during the wait drops the held page; the next connect asks again} \
    {*}$msg_common \
    -body {
        set ::tacky_message::FirstWalkWaitMs 50
        try {
            msg_ready
            msg_mam_respond [list [list id w1 from alice@example.com/phone body hello]]
            $::_client conn fire_interrupted "connection closed by the server"
            set ::_tick 0
            after 150 {set ::_tick 1}
            vwait ::_tick
            list [msg_mam_query_count] [llength [msg_store_latest alice@example.com]]
        } finally {
            set ::tacky_message::FirstWalkWaitMs 0
        }
    } -result {1 0}

# The bookmarks fetch of a new account answers item-not-found (no node
# yet): the first walk starts on that answer, not 3 s later (2026-10-26:
# it waited for a <Changed> such an account never sees).
test message-first-walk-starts-when-the-bookmarks-fetch-finds-none {an item-not-found to the bookmarks fetch releases the first page at once} \
    {*}$msg_common \
    -body {
        set ::tacky_message::FirstWalkWaitMs 3000
        try {
            msg_ready
            set atReady [msg_mam_query_count]
            msg_mam_respond [list [list id w1 from alice@example.com/phone body hello]]
            set held [llength [msg_store_latest alice@example.com]]
            # The fetch, as the module makes it once the account's disco#info
            # says the list is in PEP (bookmarks.tcl OnOwnInfo).
            $::_client bookmarks request
            set fetch ""
            foreach st [$::_client conn get_written] {
                if {[xsearch $st pubsub items -get @node] eq "urn:xmpp:bookmarks:1"} { set fetch $st }
            }
            $::_client conn feed [j iq -type error -id [xsearch $fetch -get @id] \
                -from user@test.example.com -to user@test.example.com/res {
                j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            list [expr {$fetch ne ""}] $atReady $held [llength [msg_store_latest alice@example.com]]
        } finally {
            set ::tacky_message::FirstWalkWaitMs 0
        }
    } -result {1 1 0 1}

# Prosody hands a session its offline store at the initial presence unless
# the session has asked the archive first: on a fresh session the account's
# catch-up query is on the wire before the presence, so the missed messages
# come by the walk (2026-10-26: the presence went at the bind, and on
# Prosody the whole backlog came live ahead of the walk, which then stored
# none of it).
# The archive queries and the broadcast presence written so far, in order.
proc msg_written_kinds {} {
    set order {}
    foreach st [$::_client conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] ne ""} {
            lappend order mam
        } elseif {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq ""} {
            lappend order presence
        }
    }
    return $order
}

test message-fresh-ready-asks-the-archive-before-the-initial-presence {the catch-up query precedes the initial presence on a fresh session} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 100 server_id s1]]
        $::_client conn clear
        msg_ready
        set order {}
        foreach st [$::_client conn get_written] {
            if {[xsearch $st query -ns urn:xmpp:mam:2] ne ""} {
                lappend order mam
            } elseif {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq ""} {
                lappend order presence
            }
        }
        set order
    } -result {mam presence}

# A session is reachable at its bare JID from its initial presence on, so
# the presence goes in the same turn as the <Ready>, right behind the
# query: a call proposed to the bare JID before it (XEP-0353) goes to the
# archive or the offline store and never rings. From 2026-10-26 to
# 2026-10-27 a first walk waiting for the bookmarks held the presence for
# its query, and tests/integration/test_calls.tcl's callee missed every
# call on both rigs.
test message-fresh-account-asks-the-archive-at-the-ready-ahead-of-its-presence \
    {an account with no archive position, whose first page waits for the bookmarks, writes its query and then its initial presence at the ready, nothing held} \
    {*}$msg_common \
    -body {
        set ::tacky_message::FirstWalkWaitMs 5000
        try {
            $::_client conn clear
            msg_ready
            set kinds [msg_written_kinds]
            # The bookmarks' answer releases the page (OnBookmarksFetched);
            # nothing more is written for it.
            $::_client message OnBookmarksFetched
            list $kinds [msg_written_kinds]
        } finally {
            set ::tacky_message::FirstWalkWaitMs 0
        }
    } -result {{mam presence} {mam presence}}

test message-muc-catchup-forward-from-the-room-id {a rejoined room walks forward from its newest archived id} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 chat_jid room@muc.example.com?join \
                from_jid room@muc.example.com/alice server_id r1 body old]]
        msg_ready
        msg_muc_join room@muc.example.com me
        msg_room_peek room@muc.example.com [list \
            [mam_result id r3 from room@muc.example.com/alice \
                type groupchat body three stamp 2024-01-01T10:01:00Z]]
        msg_catchup_finish {}
        set iq [msg_room_walk_iq room@muc.example.com]
        set first [list [mam_iq_rsm $iq after] [mam_iq_has_rsm $iq before]]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id r2 queryid $qid from room@muc.example.com/alice \
                type groupchat body two stamp 2024-01-01T10:00:00Z]] false
        set next [msg_last_mam_iq]
        set qid2 [xsearch $next query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $next [list \
            [mam_result id r3 queryid $qid2 from room@muc.example.com/alice \
                type groupchat body three stamp 2024-01-01T10:01:00Z]] true
        list {*}$first [xsearch $next -get @to] [mam_iq_rsm $next after] \
            [llength [msg_store_latest room@muc.example.com?join]] \
            [llength [$::_client message messagestore hole list room@muc.example.com?join]]
    } -result {r1 0 room@muc.example.com r2 3 0}

test message-muc-catchup-unknown-id-gets-the-page {a room id the archive does not know falls back to the newest page when no peek got it} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 chat_jid room@muc.example.com?join \
                from_jid room@muc.example.com/alice server_id gone body old]]
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@muc.example.com me
        msg_mam_fail [mam_iq_to room@muc.example.com] internal-server-error
        msg_mam_fail [msg_room_walk_iq room@muc.example.com] item-not-found
        set next [msg_last_mam_iq]
        list [xsearch $next -get @to] [mam_iq_has_rsm $next before] [mam_iq_has_rsm $next after]
    } -result {room@muc.example.com 1 0}

test message-muc-catchup-room-without-archive-places-no-hole {a room whose archive is refused as a service it does not have walks no further and places no hole} \
    {*}$msg_common \
    -body {
        tacky_runs_listen
        msg_store [list \
            [msg_msg timestamp 100 chat_jid room@muc.example.com?join \
                from_jid room@muc.example.com/alice server_id old1 body old]]
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@muc.example.com me
        set asked [msg_mam_query_count]
        msg_mam_fail [mam_iq_to room@muc.example.com] feature-not-implemented
        list [expr {[msg_mam_query_count] - $asked}] \
            [tacky_run_open room@muc.example.com?join] \
            [llength [$::_client message messagestore hole list room@muc.example.com?join]]
    } -result {0 0 0}

test message-muc-catchup-unknown-id-after-a-peek-starts-from-the-archive-start {a room id the archive does not know, after the room's peek, is walked from the archive's start rather than the newest page asked again} \
    {*}$msg_common \
    -body {
        tacky_runs_listen
        msg_store [list \
            [msg_msg timestamp 100 chat_jid room@muc.example.com?join \
                from_jid room@muc.example.com/alice server_id gone body old]]
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@muc.example.com me
        msg_room_peek room@muc.example.com [list \
            [mam_result id p1 from room@muc.example.com/alice \
                type groupchat body new stamp 2024-01-01T10:00:00Z]]
        set asked [msg_mam_query_count]
        msg_mam_fail [msg_room_walk_iq room@muc.example.com] item-not-found
        set again [msg_last_mam_iq]
        list [expr {[msg_mam_query_count] - $asked}] \
            [tacky_run_open room@muc.example.com?join] \
            [llength [$::_client message messagestore hole list room@muc.example.com?join]] \
            [mam_iq_has_rsm $again before] [mam_iq_has_rsm $again after] [expr {[mam_iq_field $again start] ne ""}]
    } -result {1 1 1 0 0 0}

# The room's newest page (its peek at the join, an empty <before/>) is the
# archive's tail: nothing newer was archived when it answered. So the `newer` hole an involuntary
# leave put after the room's newest message is no gap when the page holds
# only that message -- what followed it came in live, not yet archived.
test message-muc-catchup-tail-page-clears-the-leave-hole \
    {a room's newest page holding only the known message still sweeps the hole a kick left above it} \
    {*}$msg_common \
    -body {
        set ts [expr {[clock scan 2024-01-01T10:00:00Z -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC] * 1000000}]
        msg_store [list \
            [msg_msg timestamp $ts chat_jid room@muc.example.com?join \
                from_jid room@muc.example.com/alice server_id gone body old]]
        msg_ready
        $::_client emit muc <Left> -jid room@muc.example.com -involuntary 1
        set before [llength [$::_client message messagestore hole list room@muc.example.com?join]]
        msg_muc_join room@muc.example.com me
        msg_room_peek room@muc.example.com [list \
            [mam_result id gone from room@muc.example.com/alice \
                type groupchat body old stamp 2024-01-01T10:00:00Z]] true
        list $before [llength [msg_store_latest room@muc.example.com?join]] \
            [llength [$::_client message messagestore hole list room@muc.example.com?join]]
    } -result {1 1 0}

# A kick (a room's restart, 332) while the room's walk is in flight, then
# the rejoin: the walk goes on to the room's newest, and the hole the kick
# left above the rows stored so far goes with it (message.tcl OnMucLeft).
# Until 1.2.14 it stayed: the page shown ended three rows down, though the
# walk had stored all 400 below (the MAM fuzzer's r_muc_kicked_mid_catchup).
test message-muc-catchup-a-kick-mid-walk-leaves-no-hole \
    {a kick and a rejoin while the room's walk runs: the walk reads to the room's newest and no hole is left} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 chat_jid room@muc.example.com?join \
                from_jid room@muc.example.com/alice server_id r1 body old]]
        msg_ready
        msg_muc_join room@muc.example.com me
        msg_room_peek room@muc.example.com [list \
            [mam_result id r4 from room@muc.example.com/alice \
                type groupchat body four stamp 2024-01-01T10:03:00Z]]
        msg_catchup_finish {}
        set iq [msg_room_walk_iq room@muc.example.com]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id r2 queryid $qid from room@muc.example.com/alice \
                type groupchat body two stamp 2024-01-01T10:00:00Z]] false
        set next [msg_last_mam_iq]
        $::_client emit muc <Left> -jid room@muc.example.com -involuntary 1
        msg_muc_join room@muc.example.com me
        set qid2 [xsearch $next query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $next [list \
            [mam_result id r3 queryid $qid2 from room@muc.example.com/alice \
                type groupchat body three stamp 2024-01-01T10:01:00Z] \
            [mam_result id r4 queryid $qid2 from room@muc.example.com/alice \
                type groupchat body four stamp 2024-01-01T10:03:00Z]] true
        list [llength [msg_store_latest room@muc.example.com?join]] \
            [llength [$::_client message messagestore hole list room@muc.example.com?join]]
    } -result {4 0}

# =============================================================================
# Search
# =============================================================================

test message-search-sends-mam-fulltext {search sends MAM query with fulltext field} \
    {*}$msg_common \
    -body {
        msg_prime_search
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "hello world" -limit 10 \
            -command [list apply {{r} {}}]
        set iqStanza [lindex [$::_client conn get_written] end]
        set qnode [lindex [xsearch $iqStanza query -ns urn:xmpp:mam:2] 0]
        set ftVal [xsearch $qnode x field @var withtext value -get body]
        set beforeVal [xsearch $qnode set before -get body]
        list [expr {$ftVal eq "hello world"}] \
             [expr {$beforeVal eq ""}]
    } -result {1 1}

test message-search-results-parsed-and-stored {search results parsed and stored in DB} \
    {*}$msg_common \
    -body {
        msg_prime_search
        set result {}
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "test" -limit 10 \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]

        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid1 queryid $qid \
                from alice@example.com/phone body "found it" \
                stamp 2024-01-01T10:00:00Z]
        }]
        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid2 queryid $qid \
                from alice@example.com/phone body "found another" \
                stamp 2024-06-15T12:00:00Z]
        }]

        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete false {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body sid1
                    j last -body sid2
                }
            }
        }]

        set msgs [dict get $result messages]
        set dbCount [$::_client message messagestore count alice@example.com message]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] content body] \
             [dict get [lindex $msgs 0] server_id] \
             [dict get [lindex $msgs 1] content body] \
             [dict get $result complete] \
             [dict get $result last_id] \
             [dict get $result last] \
             $dbCount
    } -result {2 {found it} sid1 {found another} 0 sid2 {} 2}

test message-search-remote-hits-carry-match-ranges {an archive hit is annotated like a local one} \
    {*}$msg_common \
    -body {
        msg_prime_search
        set result {}
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]
        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid1 queryid $qid \
                from alice@example.com/phone body "a needle here" \
                stamp 2024-01-01T10:00:00Z]
        }]
        # The archive matched this one on a stem or synonym we can't point
        # at; it reports no range rather than a guess.
        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid2 queryid $qid \
                from alice@example.com/phone body "a pin here" \
                stamp 2024-06-15T12:00:00Z]
        }]
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body sid1
                    j last -body sid2
                }
            }
        }]
        lmap m [dict get $result messages] {dict get $m content matches}
    } -result {{2 6} {}}

test message-search-skips-empty-body {search skips results with empty body} \
    {*}$msg_common \
    -body {
        msg_prime_search
        set result {}
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "test" \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]

        # Feed one result with empty body and one with content
        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid1 queryid $qid \
                from alice@example.com/phone body "" \
                stamp 2024-01-01T10:00:00Z]
        }]
        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid2 queryid $qid \
                from alice@example.com/phone body "has content" \
                stamp 2024-01-01T11:00:00Z]
        }]

        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body sid1
                    j last -body sid2
                }
            }
        }]

        set msgs [dict get $result messages]
        list [llength $msgs] [dict get [lindex $msgs 0] content body]
    } -result {1 {has content}}

test message-search-pagination-before {search with -before_id sends RSM before element} \
    {*}$msg_common \
    -body {
        msg_prime_search
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "test" -before_id "page-cursor-id" -limit 10 \
            -command [list apply {{r} {}}]
        set iqStanza [lindex [$::_client conn get_written] end]
        set qnode [lindex [xsearch $iqStanza query -ns urn:xmpp:mam:2] 0]
        set beforeVal [xsearch $qnode set before -get body]
        expr {$beforeVal eq "page-cursor-id"}
    } -result {1}

test message-search-cancel-suppresses-callback {cancel tag prevents search callback} \
    {*}$msg_common \
    -body {
        msg_prime_search
        set ::result UNTOUCHED
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "test" -tag searchtag \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]

        tacky message cancel -acc $acc -tag searchtag

        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid1 queryid $qid \
                from alice@example.com/phone body "found" \
                stamp 2024-01-01T10:00:00Z]
        }]
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body sid1
                    j last -body sid1
                }
            }
        }]

        set ::result
    } -result UNTOUCHED

test message-search-error-fails-the-request {a remote search the archive refuses fails with the reason, -command never hearing an error-shaped page} \
    {*}$msg_common \
    -body {
        msg_prime_search
        set ::result NEVER
        set ::err NEVER
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "test" \
            -command [list apply {{r} { set ::result $r }}] \
            -onerror [list apply {{e} { set ::err $e }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        $::_client iq feed [j iq -type error -id $iqId {
            j error -type cancel { j feature-not-implemented -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]

        list $::result $::err
    } -result {NEVER {This server keeps no message archive}}

# Search: hole wrapping
#
# A remote search hit is an island — we know nothing about the messages
# surrounding it in archive time. The search wraps each newly-inserted hit
# with older+newer holes so future pagination across the hit falls
# through to MAM.

test message-search-wraps-inserted-hit-with-holes {a new search hit gets older and newer holes} \
    {*}$msg_common \
    -body {
        msg_prime_search
        set result {}
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]

        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid1 queryid $qid \
                from alice@example.com/phone body "needle in haystack" \
                stamp 2024-01-01T10:00:00Z]
        }]
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body sid1
                    j last -body sid1
                }
            }
        }]

        set hitTs [dict get [lindex [dict get $result messages] 0] timestamp]
        set sents [$::_client message messagestore hole list alice@example.com]
        # Two holes straddling the hit (BumpTs places them +-1us).
        list [llength $sents] \
             [expr {[lindex $sents 0] < $hitTs}] \
             [expr {[lindex $sents 1] > $hitTs}]
    } -result {2 1 1}

test message-search-dedup-hit-adds-no-holes {a search hit that dedups against a citizen adds no holes} \
    {*}$msg_common \
    -body {
        # Pre-seed an existing citizen with server_id="sid1" so the
        # search result will dedup against it.
        msg_store [list [msg_msg timestamp 1000000 server_id sid1 \
            body "needle in haystack"]]

        msg_prime_search
        set result {}
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]

        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid1 queryid $qid \
                from alice@example.com/phone body "needle in haystack" \
                stamp 2024-01-01T10:00:00Z]
        }]
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body sid1
                    j last -body sid1
                }
            }
        }]

        # Dedup path adds no holes and reports the cached row (at its
        # stored timestamp) as the hit.
        set msgs [dict get $result messages]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] timestamp] \
             [llength [$::_client message messagestore hole list \
                          alice@example.com]]
    } -result {1 1000000 0}

test message-search-hit-confirming-own-send-is-reported {a hit matching a pending send confirms it and reports the row} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 1000000 body "needle in haystack" \
            from_jid $acc own_id uuid-s1 server_status pending]]

        msg_prime_search
        set result {}
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 \
            -command [list apply {{r} { set ::result $r }}]
        msg_mam_respond {
            {id sid1 from user@test.example.com/phone to alice@example.com
             origin_id uuid-s1 body "needle in haystack"
             stamp 2024-01-01T10:00:00Z}
        }

        set msgs [dict get $result messages]
        list [llength $msgs] \
             [dict get [lindex $msgs 0] server_status] \
             [dict get [lindex $msgs 0] server_id]
    } -result {1 {} sid1}

test message-search-repeat-does-not-pile-holes {repeating the same search does not pile up holes} \
    {*}$msg_common \
    -body {
        msg_prime_search

        # Run the same search twice; second run dedups (same server_id),
        # so hole count must not change.
        for {set i 0} {$i < 2} {incr i} {
            tacky message search -source remote -acc $acc -chat alice@example.com \
                -query "needle" -limit 10 \
                -command [list apply {{r} {}}]
            set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
            set qid [mam_queryid]
            $::_client mam onResultMessage [j message -from user@test.example.com {
                j #as-is [mam_result id sid1 queryid $qid \
                    from alice@example.com/phone body "needle in haystack" \
                    stamp 2024-01-01T10:00:00Z]
            }]
            $::_client iq feed [j iq -type result -id $iqId {
                j fin -ns urn:xmpp:mam:2 -complete true {
                    j set -ns http://jabber.org/protocol/rsm {
                        j first -body sid1
                        j last -body sid1
                    }
                }
            }]
        }
        llength [$::_client message messagestore hole list alice@example.com]
    } -result 2

test message-search-multiple-hits-share-middle-hole {two hits with no citizens between them share the in-between hole} \
    {*}$msg_common \
    -body {
        msg_prime_search
        set result {}
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]

        # Two hits, far apart in archive time.
        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid1 queryid $qid \
                from alice@example.com/phone body "needle one" \
                stamp 2024-01-01T10:00:00Z]
        }]
        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid2 queryid $qid \
                from alice@example.com/phone body "needle two" \
                stamp 2024-06-15T12:00:00Z]
        }]
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete false {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body sid1
                    j last -body sid2
                }
            }
        }]

        # Three gaps total: (-inf, hit1), (hit1, hit2), (hit2, +inf) —
        # each holds one hole. The "newer than hit1" hole
        # placed by hit1's wrap is in the same gap as the "older than
        # hit2" hole hit2 would otherwise add, so hit2's older-add
        # is a no-op (at-most-one-per-gap invariant).
        set sents [$::_client message messagestore hole list alice@example.com]
        set msgs [dict get $result messages]
        set ts1 [dict get [lindex $msgs 0] timestamp]
        set ts2 [dict get [lindex $msgs 1] timestamp]
        list [llength $sents] \
             [expr {[lindex $sents 0] < $ts1}] \
             [expr {[lindex $sents 1] > $ts1 && [lindex $sents 1] < $ts2}] \
             [expr {[lindex $sents 2] > $ts2}]
    } -result {3 1 1 1}

# Search: source local (synchronous LIKE over the local store)

test message-search-local-basic {source local returns matching message dicts newest-first with complete/last} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 body {find me}] \
            [msg_msg timestamp 200 body {find me too}] \
            [msg_msg timestamp 300 body other]]
        set r [msg_search -chat alice@example.com -query {find me} -source local]
        list [lmap m [dict get $r messages] {dict get $m timestamp}] \
             [dict get [lindex [dict get $r messages] 0] content body] \
             [dict get $r complete] \
             [dict get $r last]
    } -result {{200 100} {find me too} 1 100}

test message-search-local-complete-flag {source local marks complete false and reports last when the limit is hit} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 body x1] \
            [msg_msg timestamp 200 body x2] \
            [msg_msg timestamp 300 body x3]]
        set r [msg_search -chat alice@example.com -query x -source local -limit 2]
        list [lmap m [dict get $r messages] {dict get $m timestamp}] \
             [dict get $r complete] \
             [dict get $r last]
    } -result {{300 200} 0 200}

test message-search-local-before {source local -before pages to older matches} \
    {*}$msg_common \
    -body {
        msg_store [list \
            [msg_msg timestamp 100 body x1] \
            [msg_msg timestamp 200 body x2] \
            [msg_msg timestamp 300 body x3]]
        set r [msg_search -chat alice@example.com -query x -source local -before 300]
        lmap m [dict get $r messages] {dict get $m timestamp}
    } -result {200 100}

# Search: where the hit matched

proc msg_search_matches {args} {
    lmap m [dict get [msg_search {*}$args] messages] {
        dict get $m content matches
    }
}

test message-search-reports-every-match-range {a hit says where it matched, once per occurrence} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 100 body {the cat sat on the cat mat}]]
        msg_search_matches -chat alice@example.com -query cat -source local
    } -result {{4 3 19 3}}

test message-search-ranges-index-the-display-body {offsets index the body as rendered, styling delimiters gone} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 100 body {say *needle* now}]]
        set m [lindex [dict get [msg_search -chat alice@example.com \
            -query needle -source local] messages] 0]
        set body [dict get $m content body]
        lassign [dict get $m content matches] offset length
        string range $body $offset [expr {$offset + $length - 1}]
    } -result {needle}

test message-search-ranges-index-a-caption {a media hit's offsets index its caption, not its raw body} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 100 body {look, a cat http://ex/a.png} \
            attachments {{url http://ex/a.png type image name a.png size "" mime ""}}]]
        set m [lindex [dict get [msg_search -chat alice@example.com \
            -query cat -source local] messages] 0]
        set caption [dict get $m content caption]
        lassign [dict get $m content matches] offset length
        string range $caption $offset [expr {$offset + $length - 1}]
    } -result {cat}

test message-search-match-outside-the-rendered-text-reports-no-range {a hit on text that isn't drawn reports no range rather than a wrong one} \
    {*}$msg_common \
    -body {
        # The body is the attachment URL, so the caption is empty: the row
        # matches, but there is nothing on screen to point at.
        msg_store [list [msg_msg timestamp 100 body http://ex/a.png \
            attachments {{url http://ex/a.png type image name a.png size "" mime ""}}]]
        msg_search_matches -chat alice@example.com -query a.png -source local
    } -result {{}}

test message-search-folds-case-like-the-store {a lowercase query marks an uppercase hit} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 100 body {The Needle}]]
        msg_search_matches -chat alice@example.com -query needle -source local
    } -result {{4 6}}

test message-search-ranges-fold-every-script {folding follows the tokenizer past ASCII} \
    -body {
        list [search_match_ranges "Привет мир" привет] \
             [search_match_ranges "привет мир" ПРИВЕТ]
    } -result {{0 6} {0 6}}

test message-search-ranges-mark-the-typed-prefix {a prefix hit marks what was typed, not the whole word} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 100 body {нужный человек}]]
        msg_search_matches -chat alice@example.com -query нужн -source local
    } -result {{0 4}}

test message-search-ranges-start-at-a-word {the same letters inside a word are not marked} \
    -body {
        # Only the second is a word the store could have matched.
        search_match_ranges "aneedle needle" needle
    } -result {8 6}

test message-search-ranges-cover-each-query-word {every word of the query is marked, in body order} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 100 body {the haystack and the needle}]]
        msg_search_matches -chat alice@example.com -query {needle haystack} -source local
    } -result {{4 8 21 6}}

test message-search-diacritic-hit-reports-no-range {the tokenizer strips diacritics and the scanner can't follow} \
    {*}$msg_common \
    -body {
        # A real hit, but nothing in the text reads "grun" to mark.
        msg_store [list [msg_msg timestamp 100 body {STRASSE GRÜN}]]
        set r [msg_search -chat alice@example.com -query grun -source local]
        list [llength [dict get $r messages]] \
             [dict get [lindex [dict get $r messages] 0] content matches]
    } -result {1 {}}

# Search: an archive that cannot run the search
#
# Dropping the term and querying anyway would return the tail of the archive
# as if every message matched, and store+hole each row on the way out.

test message-search-asks-by-the-field-it-is-given {-field names the archive's search field, one that advertises none included; for both and remote} \
    {*}$msg_common \
    -body {
        msg_prime_search_unsupported
        lmap source {remote both} {
            tacky message search -source $source -acc $acc -chat alice@example.com \
                -query needle -field {{urn:example}words} -command list
            set iq [lindex [$::_client conn get_written] end]
            lmap field [xsearch $iq query -ns urn:xmpp:mam:2 x -ns jabber:x:data field] {
                if {[xsearch $field value -get body] ne "needle"} continue
                xsearch $field -get @var
            }
        }
    } -result {{{{urn:example}words}} {{{urn:example}words}}}

test message-search-remote-unsupported-sends-no-query {an archive advertising no fulltext field is never queried with the term dropped, and the search fails saying so} \
    {*}$msg_common \
    -body {
        msg_prime_search_unsupported
        set ::result NEVER
        set ::err NEVER
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 \
            -command [list apply {{r} { set ::result $r }}] \
            -onerror [list apply {{e} { set ::err $e }}]
        list [mam_query_count] $::result $::err
    } -result {0 NEVER {This server cannot search its archive}}

test message-search-remote-unsupported-leaves-cache-alone {a search the archive cannot run stores nothing and holes nothing} \
    {*}$msg_common \
    -body {
        msg_prime_search_unsupported
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 -command [list apply {{r} {}}]
        list [llength [$::_client message messagestore hole list alice@example.com]] \
             [llength [msg_store_latest alice@example.com]]
    } -result {0 0}

test message-search-remote-cancelled-hears-no-error \
    {a remote search cancelled by its tag hears nothing when the archive then answers with an error} \
    {*}$msg_common \
    -body {
        msg_prime_search
        set ::result NEVER
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 -tag s1 \
            -command [list apply {{r} { set ::result $r }}]
        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        tacky message cancel -acc $acc -tag s1
        $::_client iq feed [j iq -type error -id $iqId {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set ::result
    } -result {NEVER}

# Search: source both (remote fills the store, the store answers)

test message-search-both-answers-from-store {both ingests the remote page, then answers from the store} \
    {*}$msg_common \
    -body {
        msg_prime_search
        msg_store [list [msg_msg timestamp 100 body {a local needle}]]
        set ::result {}
        tacky message search -source both -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        set qid [mam_queryid]
        $::_client mam onResultMessage [j message -from user@test.example.com {
            j #as-is [mam_result id sid1 queryid $qid \
                from alice@example.com/phone body "a remote needle" \
                stamp 2024-01-01T10:00:00Z]
        }]
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body sid1
                    j last -body sid1
                }
            }
        }]

        # Both the pre-existing local row and the freshly stored remote hit,
        # newest first, and `last` is a timestamp rather than an RSM id.
        list [lmap m [dict get $::result messages] {dict get $m content body}] \
             [dict get $::result last]
    } -result {{{a remote needle} {a local needle}} 100}

test message-search-both-degrades-to-local-when-unsupported {both answers from the store when the archive cannot search} \
    {*}$msg_common \
    -body {
        msg_prime_search_unsupported
        msg_store [list [msg_msg timestamp 100 body {a local needle}]]
        set ::result {}
        tacky message search -source both -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 \
            -command [list apply {{r} { set ::result $r }}]
        list [mam_query_count] \
             [lmap m [dict get $::result messages] {dict get $m content body}] \
             [dict exists $::result error]
    } -result {0 {{a local needle}} 0}

test message-search-both-before-pages-locally {a -before cursor walks the fetched result set without re-querying the archive} \
    {*}$msg_common \
    -body {
        msg_prime_search
        msg_store [list \
            [msg_msg timestamp 100 body {needle one}] \
            [msg_msg timestamp 200 body {needle two}]]
        set ::result {}
        tacky message search -source both -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 -before 200 \
            -command [list apply {{r} { set ::result $r }}]
        list [mam_query_count] \
             [lmap m [dict get $::result messages] {dict get $m timestamp}]
    } -result {0 100}

test message-search-both-cancel-suppresses-callback {cancelling during the remote leg drops the callback} \
    {*}$msg_common \
    -body {
        msg_prime_search
        msg_store [list [msg_msg timestamp 100 body {a local needle}]]
        set ::result UNTOUCHED
        tacky message search -source both -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 -tag searchtag \
            -command [list apply {{r} { set ::result $r }}]

        set iqId [dict get [lindex [$::_client conn get_written] end] attrs id]
        tacky message cancel -acc $acc -tag searchtag
        $::_client iq feed [j iq -type result -id $iqId {
            j fin -ns urn:xmpp:mam:2 -complete true {}
        }]

        set ::result
    } -result UNTOUCHED

# Search and history with no network (conn state offline): the store
# answers at once, the archive is not asked and nothing waits for a session.

test message-search-both-offline-answers-from-store {with no network, both answers from the store at once and asks no archive} \
    {*}$msg_common \
    -body {
        msg_prime_search
        msg_store [list [msg_msg timestamp 100 body {a local needle}]]
        $::_client conn fire_state offline
        set ::result {}
        tacky message search -source both -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 \
            -command [list apply {{r} { set ::result $r }}]
        list [mam_query_count] \
             [lmap m [dict get $::result messages] {dict get $m content body}]
    } -result {0 {{a local needle}}}

test message-search-remote-offline-fails-at-once {with no network, a remote search fails at once, saying so} \
    {*}$msg_common \
    -body {
        msg_prime_search
        $::_client conn fire_state offline
        set ::result NEVER
        tacky message search -source remote -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 \
            -command [list apply {{r} { set ::result $r }}] \
            -onerror [list apply {{e} { set ::result [list error $e] }}]
        list [mam_query_count] $::result
    } -result {0 {error {the account is not connected}}}

test message-search-both-online-again-asks-the-archive {back online, both asks the archive again} \
    {*}$msg_common \
    -body {
        msg_prime_search
        $::_client conn fire_state offline
        $::_client conn fire_state connected
        tacky message search -source both -acc $acc -chat alice@example.com \
            -query "needle" -limit 10 -command [list apply {{r} {}}]
        mam_query_count
    } -result {1}

test message-history-offline-empty-page-fails-at-once {with no network, a page only the archive could fill fails at once and asks nothing} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 500 server_id s1 body anchor]]
        $::_client conn fire_state offline
        set ::result NEVER
        tacky message history -acc $acc -chat alice@example.com \
            -before 500 -limit 50 \
            -command [list apply {{r} { set ::result [list page $r] }}] \
            -onerror [list apply {{e} { set ::result [list error $e] }}]
        list [mam_query_count] $::result
    } -result {0 {error {the account is not connected}}}

test message-history-offline-short-page-from-the-store {with no network, a page above a hole answers the stored rows at once} \
    {*}$msg_common \
    -body {
        set t 1704103200500000
        set m [expr {$t + 2000}]
        set c [expr {$t + 5000}]
        msg_store [list [msg_msg timestamp $t server_id w1 body "walk one"] \
                       [msg_msg timestamp $m server_id m1 body "above the hole"] \
                       [msg_msg timestamp $c server_id c1 body "cursor"]]
        $::_client message messagestore hole add alice@example.com older $m
        $::_client conn fire_state offline
        set ::result NEVER
        tacky message history -acc $acc -chat alice@example.com -before $c -limit 5 \
            -command [list apply {{r} { set ::result $r }}] \
            -onerror [list apply {{e} { set ::result [list error $e] }}]
        if {[lindex $::result 0] in {error NEVER}} { return $::result }
        list [mam_query_count] [lmap m $::result { dict get $m content body }]
    } -result {0 {{above the hole}}}

# XEP-0461 replies: ingest parsing + goto_reply

test message-live-reply-fields {reply target id + author parsed into stored fields} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -id origA -from alice@example.com/phone {
            j body -body "my reply"
            j stanza-id -ns urn:xmpp:sid:0 -id srvA -by user@test.example.com
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id TARGET99
        }]
        set msg [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $msg reply_id] [dict get $msg reply_to]
    } -result {TARGET99 alice@example.com}

test message-reply-fallback-codepoints {fallback offsets count Unicode codepoints, not bytes} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -id rf3 -from alice@example.com/phone {
            j body -body "> café\nreply"
            j stanza-id -ns urn:xmpp:sid:0 -id srvRF3 -by user@test.example.com
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id TGT
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 {
                j body -start 0 -end 7
            }
        }]
        dict get [msg_row {server_id srvRF3}] body
    } -result {reply}

test message-reply-fallback-for-mismatch {a fallback for a different feature is left in the body} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -id rf2 -from alice@example.com/phone {
            j body -body "> hi\nactual reply"
            j stanza-id -ns urn:xmpp:sid:0 -id srvRF2 -by user@test.example.com
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id TGT
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:other:0 {
                j body -start 0 -end 5
            }
        }]
        dict get [msg_row {server_id srvRF2}] body
    } -result "> hi\nactual reply"

test message-live-origin-id-captured {origin-id element is captured and resolvable} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -id atA -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id srvX -by user@test.example.com
            j origin-id -ns urn:xmpp:sid:0 -id ORIG-A
        }]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        expr {[$::_client message messagestore resolveReply \
                   alice@example.com ORIG-A alice@example.com] == $ts}
    } -result {1}

test message-live-origin-id-fallback {origin_id falls back to @id when no origin-id element} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -id ATID -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id srvB -by user@test.example.com
        }]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        expr {[$::_client message messagestore resolveReply \
                   alice@example.com ATID alice@example.com] == $ts}
    } -result {1}

test message-live-nonreply-empty {non-reply message has empty reply fields} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body plain
        }]
        set msg [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $msg reply_id] [dict get $msg reply_to]
    } -result {{} {}}

test message-gotoreply-local {goto_reply resolves a reply target locally and returns it as the anchor} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -id t1 -from alice@example.com/phone {
            j body -body "the original"
            j stanza-id -ns urn:xmpp:sid:0 -id SRV-TGT -by user@test.example.com
        }]
        $::_client conn feed [j message -type chat -id r1 -from alice@example.com/phone {
            j body -body "the reply"
            j stanza-id -ns urn:xmpp:sid:0 -id SRV-RPL -by user@test.example.com
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id SRV-TGT
        }]
        set ::_gr {}
        tacky message goto_reply -acc $acc -chat alice@example.com \
            -reply_id SRV-TGT -reply_to alice@example.com -source local \
            -command [list apply {{r} {set ::_gr $r}}]
        set bodies {}
        foreach m [dict get $::_gr messages] { lappend bodies [dict get $m content body] }
        list [expr {[dict get $::_gr anchor] ne ""}] \
             [expr {"the original" in $bodies}]
    } -result {1 1}

test message-send-reply-stanza {1:1 reply cites origin-id, quotes the full multi-line body, stores a clean reply} \
    {*}$msg_common \
    -body {
        # Plaintext-path test — OMEMO defaults on, so disable it here.
        $::_client omemo set_enabled -jid alice@example.com -value 0
        set orig "line one\nline two is long enough to clearly exceed the eighty-character display preview cap"
        $::_client conn feed [j message -type chat -id tOrig -from alice@example.com/phone {
            j body -body $orig
            j stanza-id -ns urn:xmpp:sid:0 -id SRV1 -by user@test.example.com
            j origin-id -ns urn:xmpp:sid:0 -id ORIG1
        }]
        set tgtTs [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message send -acc $acc -chat alice@example.com \
            -body "my answer" -reply_ts $tgtTs
        set stanza [lindex [$::_client conn get_written] end]
        set fb [lindex [xsearch $stanza fallback -ns urn:xmpp:fallback:0] 0]
        set fbEnd [xsearch [lindex [xsearch $fb body] 0] -get @end]
        set wireBody [xsearch $stanza body -get body]
        set stored [lindex [msg_store_latest alice@example.com] end]
        set quote "> line one\n> line two is long enough to clearly exceed the eighty-character display preview cap\n"
        list [xsearch $stanza reply -ns urn:xmpp:reply:0 -get @id] \
             [xsearch $stanza reply -ns urn:xmpp:reply:0 -get @to] \
             [expr {$wireBody eq "${quote}my answer"}] \
             [expr {$fbEnd == [string length $quote]}] \
             [dict get $stored content body] \
             [dict get $stored reply_id]
    } -result {ORIG1 alice@example.com 1 1 {my answer} ORIG1}

test message-send-reply-own-pending {replying to our own pending message cites its origin/own id (no server_id yet)} \
    {*}$msg_common \
    -body {
        # Plaintext-path test — OMEMO defaults on, so disable it here.
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "mine"
        set own [lindex [msg_store_latest alice@example.com] end]
        set ownTs [dict get $own timestamp]
        set ownOid [dict get $own own_id]
        tacky message send -acc $acc -chat alice@example.com \
            -body "follow up" -reply_ts $ownTs
        set stanza [lindex [$::_client conn get_written] end]
        set reply [lindex [msg_store_latest alice@example.com] end]
        list [dict get $own server_id] \
             [expr {[xsearch $stanza reply -ns urn:xmpp:reply:0 -get @id] eq $ownOid}] \
             [expr {[dict get $reply reply_id] eq $ownOid}]
    } -result {{} 1 1}

test message-maxts-ignores-hole \
    {max_timestamp reflects the newest message, not a tail hole} \
    {*}$msg_common \
    -body {
        set room room@muc.example.com?join
        set ts [clock microseconds]
        msg_store [list [msg_msg chat_jid $room timestamp $ts \
            from_jid $room/someone server_id sid-1]]
        # A 'newer' hole marks an unfetched tail gap one usec past the
        # newest message; it must not be mistaken for the newest message.
        $::_client message messagestore hole add $room newer $ts
        expr {[$::_client message max_timestamp -chat $room] == $ts}
    } -result 1

test message-maxts-after-confirm-move \
    {max_timestamp tracks a pending row whose timestamp moves on confirmation} \
    {*}$msg_common \
    -body {
        set room room@muc.example.com?join
        set oid [clock microseconds]
        msg_store [list [msg_msg chat_jid $room timestamp $oid \
            from_jid $room/someone own_id $oid server_status pending]]
        # Room echoes it back with a later stamp; the pending row's timestamp
        # is moved in place via UPDATE (which the insert trigger misses).
        set echoTs [expr {$oid + 5000}]
        msg_store [list [msg_msg chat_jid $room timestamp $echoTs \
            from_jid $room/someone own_id $oid server_id sid-echo]]
        expr {[$::_client message max_timestamp -chat $room] == $echoTs}
    } -result 1

# The GUI tracks the conversation tail from the pushed message <Tail> event
# instead of polling max_timestamp (which only resolves inline in the direct
# transport). A live insert must push the current newest timestamp.
test message-tail-emitted-on-live \
    {a live message emits message <Tail> carrying the newest timestamp} \
    {*}$msg_common \
    -body {
        set ::_tail ""
        tacky listen message <Tail> -jid alice@example.com \
            {apply {{ev} { set ::_tail [dict get $ev -timestamp] }}}
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "hi"
        }]
        expr {$::_tail ne ""
            && $::_tail == [$::_client message max_timestamp -chat alice@example.com]}
    } -result 1

# The confirmation rekey (echo stamp replaces the local send stamp) can move
# the tail, so HandleConfirmation must re-push <Tail> with the corrected max.
test message-tail-repushed-on-confirm-move \
    {a self-echo that moves the pending row's timestamp re-emits message <Tail>} \
    {*}$msg_common \
    -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "echo me"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        set ::_tail ""
        tacky listen -tag tailmove message <Tail> -jid alice@example.com \
            {apply {{ev} { set ::_tail [dict get $ev -timestamp] }}}
        $::_client conn feed [j message -type chat \
            -from user@test.example.com/res -to alice@example.com -id $oid {
            j body -body "echo me"
            j stanza-id -ns urn:xmpp:sid:0 -id srv-echo-tail -by user@test.example.com
        }]
        tacky unlisten tailmove
        expr {$::_tail ne ""
            && $::_tail == [$::_client message max_timestamp -chat alice@example.com]}
    } -result 1

# XEP-0184/0333 marker sending.

# A roster contact with the given subscription: one that sees our presence
# (`from`, `both`) is the one a receipt or a marker may go to.
proc msg_contact {jid {sub both}} {
    $::_client roster StoreItem [j item -jid $jid -subscription $sub]
}

# Id of the first written marker <element> in namespace $ns, or "".
proc msg_written_marker {element ns} {
    foreach s [$::_client conn get_written] {
        set id [xsearch $s $element -ns $ns -get @id]
        if {$id ne ""} { return $id }
    }
    return ""
}

# Count of written <message> stanzas bearing <element xmlns=ns>.
proc msg_written_marker_count {element ns} {
    set n 0
    foreach s [$::_client conn get_written] {
        if {[llength [xsearch $s $element -ns $ns]] > 0} { incr n }
    }
    return $n
}

# PA1 #6 of the r14 audit: a reply (a notification's Reply sends with
# `message send`) reads the message it answers, as mark_displayed would.
test message-send-past-a-received-message-sends-its-displayed-marker \
    {a send that moves the read point past a contact's markable message sends the XEP-0333 displayed for it, once} \
    {*}$msg_common -body {
        msg_contact alice@example.com
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
            j markable -ns urn:xmpp:chat-markers:0
        }]
        $::_client conn clear
        tacky message send -acc $acc -chat alice@example.com -body "reply"
        set first [msg_written_marker displayed urn:xmpp:chat-markers:0]
        $::_client conn clear
        tacky message send -acc $acc -chat alice@example.com -body "and more"
        list $first [msg_written_marker_count displayed urn:xmpp:chat-markers:0]
    } -result {m1 0}

test message-send-with-nothing-received-above-sends-no-marker \
    {a send whose read point move passes no message of the contact's sends no displayed marker} \
    {*}$msg_common -body {
        msg_contact alice@example.com
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
            j markable -ns urn:xmpp:chat-markers:0
        }]
        tacky message mark_own_read -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]]
        tacky message mark_displayed -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]]
        $::_client conn clear
        tacky message send -acc $acc -chat alice@example.com -body "reply"
        msg_written_marker_count displayed urn:xmpp:chat-markers:0
    } -result 0

test message-send-past-a-received-message-publishes-the-read-point \
    {a send that moves the read point past a received message with a stanza-id publishes it as our XEP-0490 read point} \
    {*}$msg_common -body {
        tacky_own_pep_known $::_client
        msg_contact alice@example.com
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id sid-m1 -by $::acc
        }]
        $::_client conn clear
        tacky message send -acc $acc -chat alice@example.com -body "reply"
        set out {}
        foreach st [$::_client conn get_written] {
            set item [xsearch $st pubsub -ns http://jabber.org/protocol/pubsub \
                publish @node urn:xmpp:mds:displayed:0 item]
            if {$item ne ""} {
                lappend out [xsearch [lindex $item 0] -get @id] \
                    [xsearch [lindex $item 0] displayed stanza-id -get @id]
            }
        }
        set out
    } -result {alice@example.com sid-m1}

test message-view-of-our-own-newest-marks-the-contacts-message-above-it \
    {reading a chat up to our own newest message (one another device sent) marks the newest received markable message above it} \
    {*}$msg_common -body {
        msg_contact alice@example.com
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
            j markable -ns urn:xmpp:chat-markers:0
        }]
        $::_client conn feed [j message -type chat -from $::acc {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id m2 -from $::acc/other \
                        -to alice@example.com { j body -body "from my phone" }
                }
            }
        }]
        set ts [dict get [lindex [msg_store_latest alice@example.com] end] timestamp]
        $::_client conn clear
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]
        list [msg_written_marker displayed urn:xmpp:chat-markers:0] \
            [$::_client message messagestore unreadCount alice@example.com]
    } -result {m1 0}

test message-autoreceipt-request \
    {incoming <request> triggers a XEP-0184 received echoing the message id} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_contact alice@example.com
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
            j request -ns urn:xmpp:receipts
        }]
        msg_written_marker received urn:xmpp:receipts
    } -result m1

test message-autoreceipt-markable \
    {incoming <markable> triggers a XEP-0333 received echoing the message id} \
    {*}$msg_common \
    -body {
        msg_contact alice@example.com
        $::_client conn feed [j message -type chat -id m2 -from alice@example.com/phone {
            j body -body hi
            j markable -ns urn:xmpp:chat-markers:0
        }]
        msg_written_marker received urn:xmpp:chat-markers:0
    } -result m2

test message-receipt-beside-a-body-keeps-the-body \
    {a live message whose body travels with a receipt or a displayed marker is stored, the marker taken too (the review's B-L1)} \
    {*}$msg_common \
    -body {
        msg_contact alice@example.com
        $::_client conn feed [j message -type chat -id m9 -from alice@example.com/phone {
            j body -body "piggybacked"
            j received -ns urn:xmpp:receipts -id earlier
        }]
        $::_client conn feed [j message -type chat -id m10 -from alice@example.com/phone {
            j body -body "read and replied"
            j displayed -ns urn:xmpp:chat-markers:0 -id earlier
        }]
        $::_client conn feed [j message -type chat -id m11 -from alice@example.com/phone {
            j received -ns urn:xmpp:receipts -id earlier
        }]
        lmap m [dict get [$::_client message messagestore get latest alice@example.com] messages] {
            dict get $m content body
        }
    } -result {piggybacked {read and replied}}

test message-read-points-known-include-the-items-skipped \
    {what the full client hands the call tier as the node's read points holds the items it skipped (a stanza-id by a third party), so the call tier does not read them as new at each lock (the review's B-L5)} \
    {*}$msg_common \
    -body {
        set before [$::_client message readPointsKnown]
        $::_client conn configure -bound-jid $::acc/res
        $::_client conn fire_ready 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq "urn:xmpp:mds:displayed:0"} { set id [xsearch $st -get @id] }
        }
        $::_client iq feed [j iq -type result -id $id -from $::acc {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:mds:displayed:0 {
                    j item -id carol@example.com {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -id s9 -by mallory@example.com
                        }
                    }
                }
            }
        }]
        list $before [$::_client message readPointsKnown]
    } -result {{0 {}} {1 {carol@example.com s9}}}

test message-autoreceipt-none \
    {a plain message triggers no receipt} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -id m3 -from alice@example.com/phone {
            j body -body hi
        }]
        list [msg_written_marker_count received urn:xmpp:receipts] \
             [msg_written_marker_count received urn:xmpp:chat-markers:0]
    } -result {0 0}

test message-autoreceipt-not-for-a-received-carbon \
    {the carbon of a message another of our devices got asks for nothing from this one} \
    {*}$msg_common \
    -body {
        msg_contact alice@example.com
        $::_client conn feed [j message -type chat -from $::acc {
            j received -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id m5 -from alice@example.com/phone -to $::acc/other {
                        j body -body hi
                        j request -ns urn:xmpp:receipts
                        j markable -ns urn:xmpp:chat-markers:0
                    }
                }
            }
        }]
        # The row is stored all the same; the next direct message is answered.
        $::_client conn feed [j message -type chat -id m6 -from alice@example.com/phone {
            j body -body again
            j request -ns urn:xmpp:receipts
        }]
        list [llength [msg_store_latest alice@example.com]] \
             [msg_written_marker_count received urn:xmpp:receipts] \
             [msg_written_marker_count received urn:xmpp:chat-markers:0]
    } -result {2 1 0}

test message-autoreceipt-disabled \
    {send_chat_markers=0 suppresses the auto receipt} \
    {*}$msg_common \
    -body {
        msg_contact alice@example.com
        [$::_client cget -owner] setting set -key send_chat_markers -value 0
        $::_client conn feed [j message -type chat -id m4 -from alice@example.com/phone {
            j body -body hi
            j request -ns urn:xmpp:receipts
        }]
        msg_written_marker_count received urn:xmpp:receipts
    } -result 0

test message-autoreceipt-not-to-who-cannot-see-our-presence \
    {no receipt or received marker goes to a stranger or to a contact with no subscription to our presence (XEP-0184 §8)} \
    {*}$msg_common \
    -body {
        msg_contact bob@example.com to
        foreach from {alice@example.com/phone bob@example.com/pc} id {s1 s2} {
            $::_client conn feed [j message -type chat -id $id -from $from {
                j body -body hi
                j request -ns urn:xmpp:receipts
                j markable -ns urn:xmpp:chat-markers:0
            }]
        }
        list [msg_written_marker_count received urn:xmpp:receipts] \
             [msg_written_marker_count received urn:xmpp:chat-markers:0]
    } -result {0 0}

# The muc#user <x/> a room puts on a private message is anybody's to send.
test message-muc-user-x-of-an-account-makes-no-private-chat-and-no-receipt \
    {a muc#user <x/> on an account's message brings no receipt to who cannot see our presence, and opens no second chat with a contact or with somebody we wrote to; an occupant of a room we are in gets the receipt under the private chat} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@muc.example.com me
        msg_contact bob@example.com to
        msg_store [list [msg_msg chat_jid carol@example.com from_jid user@test.example.com/res own_id o1 body "hi carol"]]
        set out {}
        # (the muc module takes an occupant's type=chat; a normal one comes here)
        foreach {from id type} {bob@example.com/pc b1 chat carol@example.com/pc c1 chat dave@example.com/pc d1 chat
                room@muc.example.com/eve e1 normal} {
            $::_client conn feed [j message -type $type -id $id -from $from {
                j body -body hi
                j request -ns urn:xmpp:receipts
                j x -ns http://jabber.org/protocol/muc#user
            }]
            lappend out [llength [msg_store_latest $from]]
        }
        foreach st [$::_client conn get_written] {
            if {[llength [xsearch $st received -ns urn:xmpp:receipts]]} { lappend out [xsearch $st -get @to] }
        }
        set out
    } -result {0 0 1 1 room@muc.example.com/eve}

test message-autoreceipt-goes-to-the-full-jid-without-a-store-hint \
    {the receipt is addressed to the device that asked, and does not ask the archive to keep it} \
    {*}$msg_common \
    -body {
        msg_contact alice@example.com from
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
            j body -body hi
            j request -ns urn:xmpp:receipts
        }]
        set r {}
        foreach st [$::_client conn get_written] {
            if {[llength [xsearch $st received -ns urn:xmpp:receipts]]} { set r $st }
        }
        list [xsearch $r -get @to] [llength [xsearch $r store -ns urn:xmpp:hints]]
    } -result {alice@example.com/phone 0}

test message-autoreceipt-and-received-marker-go-out-as-one-stanza \
    {a message asking both a receipt and markers is answered by one stanza carrying the XEP-0184 and the XEP-0333 <received/>, with no store hint} \
    {*}$msg_common \
    -body {
        msg_contact alice@example.com from
        $::_client conn feed [j message -type chat -id m7 -from alice@example.com/phone {
            j body -body hi
            j request -ns urn:xmpp:receipts
            j markable -ns urn:xmpp:chat-markers:0
        }]
        set out {}
        foreach st [$::_client conn get_written] {
            if {[dict get $st tag] ne "message"} continue
            if {![llength [xsearch $st received]]} continue
            lappend out [list [xsearch $st received -ns urn:xmpp:receipts -get @id] \
                [xsearch $st received -ns urn:xmpp:chat-markers:0 -get @id] \
                [llength [xsearch $st store -ns urn:xmpp:hints]]]
        }
        set out
    } -result {{m7 m7 0}}

# The raw_xml of an incoming message that asked for markers.
set msg_markable_xml {<message xmlns='jabber:client' from='alice@example.com/phone' type='chat'><body>hi</body><markable xmlns='urn:xmpp:chat-markers:0'/></message>}

test message-markdisplayed-sends \
    {mark_displayed sends a displayed marker referencing the stored origin id} \
    {*}$msg_common \
    -body {
        msg_contact alice@example.com
        msg_store [list [msg_msg timestamp 5000000 origin_id oid9 raw_xml $::msg_markable_xml]]
        tacky message mark_displayed -acc $acc \
            -chat alice@example.com -id [row_id $acc alice@example.com 5000000]
        msg_written_marker displayed urn:xmpp:chat-markers:0
    } -result oid9

test message-markdisplayed-live-markable-message \
    {a live message with <markable/> is marked displayed, one without is not} \
    {*}$msg_common \
    -body {
        msg_contact alice@example.com
        $::_client conn feed [j message -type chat -id lm1 -from alice@example.com/phone {
            j origin-id -ns urn:xmpp:sid:0 -id lm1
            j body -body one
            j markable -ns urn:xmpp:chat-markers:0
        }]
        $::_client conn feed [j message -type chat -id lm2 -from alice@example.com/phone {
            j origin-id -ns urn:xmpp:sid:0 -id lm2
            j body -body two
        }]
        set out {}
        foreach m [msg_store_latest alice@example.com] {
            $::_client conn clear
            tacky message mark_displayed -acc $acc -chat alice@example.com \
                -id [row_id $acc alice@example.com [dict get $m timestamp]]
            lappend out [msg_written_marker displayed urn:xmpp:chat-markers:0]
        }
        set out
    } -result {lm1 {}}

test message-markdisplayed-names-the-message-id-not-a-different-origin-id \
    {a displayed marker names the message's own id attribute, which XEP-0333 marks by, even when its origin-id differs} \
    {*}$msg_common \
    -body {
        msg_contact alice@example.com
        $::_client conn feed [j message -type chat -id stanza7 -from alice@example.com/phone {
            j origin-id -ns urn:xmpp:sid:0 -id origin7
            j body -body hi
            j markable -ns urn:xmpp:chat-markers:0
        }]
        $::_client conn clear
        tacky message mark_displayed -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]]
        set m {}
        foreach st [$::_client conn get_written] {
            if {[llength [xsearch $st displayed -ns urn:xmpp:chat-markers:0]]} { set m $st }
        }
        list [xsearch $m displayed -ns urn:xmpp:chat-markers:0 -get @id] \
             [llength [xsearch $m store -ns urn:xmpp:hints]]
    } -result {stanza7 1}

test message-markdisplayed-names-a-corrected-message-by-its-own-id \
    {a displayed marker for a corrected message names the id attribute the message came with, which its sender knows wherever it is, not the correction's} \
    {*}$msg_common \
    -body {
        msg_contact alice@example.com
        $::_client conn feed [j message -type chat -id stanza8 -from alice@example.com/phone {
            j origin-id -ns urn:xmpp:sid:0 -id origin8
            j body -body helo
            j markable -ns urn:xmpp:chat-markers:0
        }]
        $::_client conn feed [j message -type chat -id fix8 -from alice@example.com/phone {
            j origin-id -ns urn:xmpp:sid:0 -id fix8
            j replace -ns urn:xmpp:message-correct:0 -id origin8
            j body -body hello
            j markable -ns urn:xmpp:chat-markers:0
        }]
        $::_client conn feed [j message -type chat -id plain9 -from alice@example.com/phone {
            j origin-id -ns urn:xmpp:sid:0 -id plain9
            j body -body hi
            j markable -ns urn:xmpp:chat-markers:0
        }]
        $::_client conn feed [j message -type chat -id fix9 -from alice@example.com/phone {
            j origin-id -ns urn:xmpp:sid:0 -id fix9
            j replace -ns urn:xmpp:message-correct:0 -id plain9
            j body -body {hi there}
            j markable -ns urn:xmpp:chat-markers:0
        }]
        set out {}
        foreach m [msg_store_latest alice@example.com] {
            $::_client conn clear
            tacky message mark_displayed -acc $acc -chat alice@example.com \
                -id [row_id $acc alice@example.com [dict get $m timestamp]]
            lappend out [dict get $m content body] [msg_written_marker displayed urn:xmpp:chat-markers:0]
        }
        set out
    } -result {hello stanza8 {hi there} plain9}

test message-markdisplayed-not-to-who-cannot-see-our-presence \
    {no displayed marker goes to a party without a subscription to our presence} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 5000000 origin_id oid9 raw_xml $::msg_markable_xml]]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5000000]
        msg_written_marker_count displayed urn:xmpp:chat-markers:0
    } -result 0

# libtacky #53: a gateway's user (tackygram's Telegram contact, pushed into
# the roster at none) gets our markers once its domain, a registered
# gateway, says it is one; a stranger elsewhere still gets none.

# Answer every disco#info written so far: a domain in $gateways names an
# identity of category gateway, any other a plain server.
proc msg_answer_disco {gateways} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] ne "iq"
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info -get tag] eq ""} continue
        set to [xsearch $st -get @to]
        set cat [expr {$to in $gateways ? "gateway" : "server"}]
        set typ [expr {$to in $gateways ? "telegram" : "im"}]
        $::_client conn feed [j iq -type result -id [xsearch $st -get @id] -from $to {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category $cat -type $typ
            }
        }]
        incr n
    }
    update idletasks
    return $n
}

set msg_gw_markable_xml {<message xmlns='jabber:client' from='111@tg.example.org/tg' type='chat'><body>hi</body><markable xmlns='urn:xmpp:chat-markers:0'/></message>}

test message-markdisplayed-to-a-gateways-user \
    {a markable message from a registered gateway's user at subscription none is marked displayed once the gateway's domain says it is one (libtacky #53)} \
    {*}$msg_common \
    -body {
        msg_contact tg.example.org both
        msg_contact 111@tg.example.org none
        msg_store [list [msg_msg chat_jid 111@tg.example.org from_jid 111@tg.example.org/tg \
            timestamp 5000000 origin_id tg9 raw_xml $::msg_gw_markable_xml]]
        tacky message mark_displayed -acc $acc -chat 111@tg.example.org \
            -id [row_id $acc 111@tg.example.org 5000000]
        set before [msg_written_marker displayed urn:xmpp:chat-markers:0]
        msg_answer_disco tg.example.org
        set r {}
        foreach st [$::_client conn get_written] {
            if {[llength [xsearch $st displayed -ns urn:xmpp:chat-markers:0]]} { set r $st }
        }
        list $before [xsearch $r -get @to] [xsearch $r displayed -ns urn:xmpp:chat-markers:0 -get @id]
    } -result {{} 111@tg.example.org tg9}

test message-autoreceipt-to-a-gateways-user \
    {a live message from a registered gateway's user at none that asks for a receipt and markers is answered once the domain says it is a gateway (libtacky #53)} \
    {*}$msg_common \
    -body {
        msg_contact tg.example.org both
        $::_client conn feed [j message -type chat -id g1 -from 111@tg.example.org/tg {
            j body -body hi
            j request -ns urn:xmpp:receipts
            j markable -ns urn:xmpp:chat-markers:0
        }]
        msg_answer_disco tg.example.org
        list [msg_written_marker received urn:xmpp:receipts] \
             [msg_written_marker received urn:xmpp:chat-markers:0]
    } -result {g1 g1}

test message-markdisplayed-not-to-a-stranger-of-a-plain-server \
    {no displayed marker goes to a user at a registered domain that is no gateway, nor to one whose domain is not registered at all, which is not even asked} \
    {*}$msg_common \
    -body {
        msg_contact plain.example.org both
        foreach jid {111@plain.example.org 222@else.example.org} ts {5000000 5100000} {
            msg_store [list [msg_msg chat_jid $jid from_jid $jid/x timestamp $ts \
                origin_id m$ts raw_xml $::msg_gw_markable_xml]]
            tacky message mark_displayed -acc $acc -chat $jid -id [row_id $acc $jid $ts]
        }
        set asked [lmap st [$::_client conn get_written] {
            if {[xsearch $st query -ns http://jabber.org/protocol/disco#info -get tag] eq ""} continue
            xsearch $st -get @to
        }]
        msg_answer_disco {}
        list $asked [msg_written_marker_count displayed urn:xmpp:chat-markers:0]
    } -result {plain.example.org 0}

test message-markdisplayed-gateway-user-markers-off \
    {send_chat_markers=0 stops the marker to a gateway's user too} \
    {*}$msg_common \
    -body {
        [$::_client cget -owner] setting set -key send_chat_markers -value 0
        msg_contact tg.example.org both
        msg_store [list [msg_msg chat_jid 111@tg.example.org from_jid 111@tg.example.org/tg \
            timestamp 5000000 origin_id tg9 raw_xml $::msg_gw_markable_xml]]
        tacky message mark_displayed -acc $acc -chat 111@tg.example.org \
            -id [row_id $acc 111@tg.example.org 5000000]
        $::_client conn feed [j message -type chat -id g2 -from 111@tg.example.org/tg {
            j body -body hi
            j request -ns urn:xmpp:receipts
            j markable -ns urn:xmpp:chat-markers:0
        }]
        msg_answer_disco tg.example.org
        list [msg_written_marker_count displayed urn:xmpp:chat-markers:0] \
             [msg_written_marker_count received urn:xmpp:receipts]
    } -result {0 0}

test message-mam-displayed-marks-our-message-read \
    {a displayed marker the archive holds from the peer moves our message to read, and is no row} \
    {*}$msg_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        msg_catchup [dict create complete 1 first "" last "" messages [list \
            [mam_result_with s9 2024-01-01T10:00:00Z [j message -from alice@example.com/phone -to $::acc -type chat -id d1 {
                j displayed -ns urn:xmpp:chat-markers:0 -id $oid
            }]]]]
        set rows [msg_store_latest alice@example.com]
        list [llength $rows] [dict get [lindex $rows 0] remote_status]
    } -result {1 read}

test message-mam-markers-told-once-when-the-sync-settles {the archive's markers move the store at once, and each row is told once, at its last state, when the sync settles} \
    {*}$msg_common -body {
        foreach body {one two} {
            tacky message send -acc $acc -chat alice@example.com -body $body
        }
        set rows [msg_store_latest alice@example.com]
        set oid1 [dict get [lindex $rows 0] own_id]
        set oid2 [dict get [lindex $rows end] own_id]
        set ::_ev {}
        tacky listen -tag held message <Status> {apply {{ev} {
            if {[dict exists $ev -remote_status]} { lappend ::_ev [dict get $ev -remote_status] }
        }}}
        tacky listen -tag held message <CatchupDone> {apply {{ev} {
            if {[dict get $ev -jid] eq ""} { lappend ::_ev done }
        }}}
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        set page [list \
            [mam_result_with s8 2024-01-01T10:00:00Z [j message -from alice@example.com/phone -to $::acc -type chat -id r1 {
                j received -ns urn:xmpp:receipts -id $oid1
            }]] \
            [mam_result_with s9 2024-01-01T10:01:00Z [j message -from alice@example.com/phone -to $::acc -type chat -id d1 {
                j displayed -ns urn:xmpp:chat-markers:0 -id $oid2
            }]]]
        msg_catchup_finish [lmap r $page {
            dict set r attrs queryid $qid
            set r
        }] false
        set stored [lmap r [msg_store_latest alice@example.com] { dict get $r remote_status }]
        set before $::_ev
        msg_mam_finish [msg_last_mam_iq] {} true
        tacky unlisten held
        list $stored $before $::_ev
    } -result {{read read} {} {read read done}}

test message-mam-markers-of-a-sync-are-told-readers-rows-read-point \
    {what the archive's markers moved is told when the sync settles, before <CatchupDone>: who read, once at the furthest, the rows, then our own read point} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone { j body -body hi }]
        set theirs [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        foreach body {one two} {
            tacky message send -acc $acc -chat bob@example.com -body $body
        }
        lassign [lmap r [msg_store_latest bob@example.com] { list [dict get $r own_id] [dict get $r timestamp] }] one two
        set ::_ev {}
        foreach ev {<Readers> <Status> <OwnRead> <CatchupDone>} {
            tacky listen -tag held message $ev [list apply {{name ev} {
                lappend ::_ev [list $name [dict get $ev -jid] [dict getdef $ev -timestamp ""]]
            }} $ev]
        }
        msg_ready
        set qid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [lmap r [list \
            [mam_result_with s7 2024-01-01T10:00:00Z [j message -from $::acc/other -to alice@example.com -type chat -id d1 {
                j displayed -ns urn:xmpp:chat-markers:0 -id m1
            }]] \
            [mam_result_with s8 2024-01-01T10:01:00Z [j message -from bob@example.com/phone -to $::acc -type chat -id d2 {
                j displayed -ns urn:xmpp:chat-markers:0 -id [lindex $one 0]
            }]] \
            [mam_result_with s9 2024-01-01T10:02:00Z [j message -from bob@example.com/phone -to $::acc -type chat -id d3 {
                j displayed -ns urn:xmpp:chat-markers:0 -id [lindex $two 0]
            }]]] {
            dict set r attrs queryid $qid
            set r
        }] false
        set before $::_ev
        msg_mam_finish [msg_last_mam_iq] {} true
        tacky unlisten held
        set names [dict create $theirs theirs [lindex $one 1] one [lindex $two 1] two "" ""]
        list $before [lmap e $::_ev { lreplace $e 2 2 [dict get $names [lindex $e 2]] }]
    } -result {{} {{<Readers> bob@example.com two} {<Status> bob@example.com one} {<Status> bob@example.com two} {<OwnRead> alice@example.com theirs} {<CatchupDone> {} {}}}}

test message-an-own-marker-outside-a-sync-moves-our-read-point-at-once \
    {a displayed marker of another device of ours, opened while no sync runs, moves our read point and tells it then, once} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone { j body -body hi }]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        set ::_ev {}
        tacky listen -tag own message <OwnRead> {apply {{ev} { lappend ::_ev [dict get $ev -timestamp] }}}
        foreach _ {1 2} {
            $::_client message ApplyMarkerVerdict alice@example.com \
                [dict create verdict marker timestamp $ts tier read target_id m1 own 1] 1
        }
        tacky unlisten own
        list [expr {[msg_own_read alice@example.com] == $ts}] [expr {$::_ev eq [list $ts]}]
    } -result {1 1}

test message-mam-receipt-marks-our-message-delivered \
    {a receipt the archive holds from the peer moves our message to delivered} \
    {*}$msg_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        msg_catchup [dict create complete 1 first "" last "" messages [list \
            [mam_result_with s9 2024-01-01T10:00:00Z [j message -from alice@example.com/phone -to $::acc -type chat -id d1 {
                j received -ns urn:xmpp:receipts -id $oid
            }]]]]
        dict get [lindex [msg_store_latest alice@example.com] 0] remote_status
    } -result {delivered}

test message-mam-own-displayed-moves-our-read-point \
    {a displayed marker another device of ours sent, found in the archive, moves our read point} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone { j body -body hi }]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        msg_catchup [dict create complete 1 first "" last "" messages [list \
            [mam_result_with s9 2024-01-01T10:00:00Z [j message -from $::acc/other -to alice@example.com -type chat -id d1 {
                j displayed -ns urn:xmpp:chat-markers:0 -id m1
            }]]]]
        expr {[msg_own_read alice@example.com] == $ts}
    } -result 1

test message-markdisplayed-not-for-an-unmarkable-message \
    {a message that carried no <markable/> gets no displayed marker (XEP-0333)} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 5000000 origin_id oid8 \
            raw_xml {<message xmlns='jabber:client' from='alice@example.com/phone' type='chat'><body>hi</body></message>}]]
        tacky message mark_displayed -acc $acc \
            -chat alice@example.com -id [row_id $acc alice@example.com 5000000]
        msg_written_marker_count displayed urn:xmpp:chat-markers:0
    } -result 0

test message-markdisplayed-own-row-sends-no-marker \
    {mark_displayed on our own message sends no displayed marker (a marker is the recipient's, XEP-0333), also in the chat with oneself} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 5100000 origin_id own9 own_id own9 \
            from_jid user@test.example.com]]
        tacky message mark_displayed -acc $acc \
            -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        msg_store [list [msg_msg chat_jid user@test.example.com timestamp 5200000 \
            origin_id own10 own_id own10 from_jid user@test.example.com]]
        tacky message mark_displayed -acc $acc \
            -chat user@test.example.com -id [row_id $acc user@test.example.com 5200000]
        msg_written_marker_count displayed urn:xmpp:chat-markers:0
    } -result 0

test message-markdisplayed-muc-noop \
    {mark_displayed is a no-op for MUC chats} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 6000000 chat_jid room@conf.example.com?join \
            from_jid room@conf.example.com/bob server_id rs6]]
        tacky message mark_displayed -acc $acc \
            -chat room@conf.example.com?join -id [row_id $acc room@conf.example.com?join 6000000]
        msg_written_marker_count displayed urn:xmpp:chat-markers:0
    } -result 0

test message-markdisplayed-disabled \
    {send_chat_markers=0 suppresses the displayed marker} \
    {*}$msg_common \
    -body {
        [$::_client cget -owner] setting set -key send_chat_markers -value 0
        msg_store [list [msg_msg timestamp 7000000 origin_id oid7]]
        tacky message mark_displayed -acc $acc \
            -chat alice@example.com -id [row_id $acc alice@example.com 7000000]
        msg_written_marker_count displayed urn:xmpp:chat-markers:0
    } -result 0

test message-outgoing-requests-markers \
    {1:1 outgoing message asks for delivery and read markers} \
    {*}$msg_common \
    -body {
        set s [$::_client message BuildMessageStanza wire \
            alice@example.com body oid1 chat alice@example.com ""]
        list [llength [xsearch $s request -ns urn:xmpp:receipts]] \
             [llength [xsearch $s markable -ns urn:xmpp:chat-markers:0]]
    } -result {1 1}

test message-outgoing-groupchat-no-markers \
    {groupchat outgoing asks for read markers but no receipt (since 1.2.20)} \
    {*}$msg_common \
    -body {
        set s [$::_client message BuildMessageStanza wire \
            room@conf.example.com body oid2 groupchat room@conf.example.com ""]
        list [llength [xsearch $s request -ns urn:xmpp:receipts]] \
             [llength [xsearch $s markable -ns urn:xmpp:chat-markers:0]]
    } -result {0 1}

# PA1 #14 of the r14 audit: a room's private chat is one device, a full JID,
# asked for receipts and markers only where its caps say it takes them.
test message-outgoing-private-chat-asks-only-what-the-occupants-caps-list \
    {a message to a room occupant asks for a receipt and markers only as the occupant's resolved caps list them, and for both while its caps are unknown} \
    {*}$msg_common \
    -body {
        set ver markers-only-ver
        $::_client caps Store $ver [dict create node x identities \
            [list [dict create name X category client type pc]] \
            features "urn:xmpp:chat-markers:0 http://jabber.org/protocol/muc"]
        msg_muc_join room@conf.example.com me
        $::_client conn feed [j presence -from room@conf.example.com/bob {
            j c -ns http://jabber.org/protocol/caps -hash sha-1 -node x -ver $ver
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
            }
        }]
        $::_client conn feed [j presence -from room@conf.example.com/carol {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
            }
        }]
        set out {}
        foreach nick {bob carol nobody} {
            set s [$::_client message BuildMessageStanza wire \
                room@conf.example.com/$nick body oid-$nick chat room@conf.example.com/$nick ""]
            lappend out $nick [llength [xsearch $s request -ns urn:xmpp:receipts]] \
                [llength [xsearch $s markable -ns urn:xmpp:chat-markers:0]]
        }
        set out
    } -result {bob 0 1 carol 1 1 nobody 1 1}

# =============================================================================
# Reactions (XEP-0444)
# =============================================================================

test message-classify-reaction {a reactions stanza is recognised as a reaction control kind} \
    {*}$msg_common -body {
        set n [j message -from bob@example.com/x -type chat {
            j reactions -ns urn:xmpp:reactions:0 -id abc { j reaction -body 👍 }
        }]
        ClassifyMessage $n ""
    } -result reaction

test message-reaction-incoming-1to1 {a peer reaction aggregates onto the target message} \
    {*}$msg_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j reactions -ns urn:xmpp:reactions:0 -id $oid { j reaction -body 👍 }
        }]
        dict get [lindex [msg_store_latest alice@example.com] 0] reactions
    } -result {👍 {reactors alice@example.com mine 0 unsealed alice@example.com}}

test message-react-sends-reactions {react writes a <reactions> carrying the emoji and a store hint} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message react -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -emoji 👍
        set stanza [lindex [$::_client conn get_written] end]
        list [xsearch $stanza reactions -ns urn:xmpp:reactions:0 reaction -get body] \
             [llength [xsearch $stanza store -ns urn:xmpp:hints]]
    } -result {👍 1}

test message-react-own-shows-mine {our own reaction is marked mine on the message} \
    {*}$msg_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message react -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -emoji 👍
        dict get [lindex [msg_store_latest alice@example.com] 0] reactions
    } -result {👍 {reactors user@test.example.com mine 1}}

test message-react-toggle-off-retracts {toggling the same emoji twice sends an empty reactions set} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message react -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -emoji 👍
        tacky message react -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -emoji 👍
        set stanza [lindex [$::_client conn get_written] end]
        list [llength [xsearch $stanza reactions -ns urn:xmpp:reactions:0 reaction]] \
             [dict exists [lindex [msg_store_latest alice@example.com] 0] reactions]
    } -result {0 0}

test message-reaction-from-mam {a reaction arriving via MAM catchup aggregates onto the target} \
    {*}$msg_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        set rn [j result -ns urn:xmpp:mam:2 -id arch-r {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2024-01-02T00:00:00Z
                j message -type chat -from alice@example.com/phone -to $acc {
                    j reactions -ns urn:xmpp:reactions:0 -id $oid {
                        j reaction -body 👍
                    }
                }
            }
        }]
        msg_catchup [dict create messages [list $rn] complete 1]
        dict get [lindex [msg_store_latest alice@example.com] 0] reactions
    } -result {👍 {reactors alice@example.com mine 0 unsealed alice@example.com}}

test message-reaction-mam-parsed-has-timestamp \
    {a reaction in a scroll-back MAM page carries a timestamp so hole-sweep can span it} \
    {*}$msg_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        set rn [j result -ns urn:xmpp:mam:2 -id arch-r {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2024-01-02T00:00:00Z
                j message -type chat -from alice@example.com/phone -to $acc {
                    j reactions -ns urn:xmpp:reactions:0 -id $oid {
                        j reaction -body 👍
                    }
                }
            }
        }]
        lassign [$::_client message IngestMamBatch alice@example.com \
            [dict create messages [list $rn]]] parsed toStore
        # unreadspans.tcl sweepRange / farEdge lmap `dict get $m timestamp`
        # over parsed; a reaction disp lacking the key would throw here.
        list [llength [lmap m $parsed {dict get $m timestamp}]] [llength $toStore]
    } -result {1 0}

# Our clock ahead of the server's: what we do here is stamped later than
# what the archive says another device of ours did after it.

proc msg_at {jid ts} {
    lindex [$::_client message messagestore get ids $jid [list $ts]] 0
}

proc msg_stamp_ago {secs} {
    clock format [expr {[clock seconds] - $secs}] \
        -format %Y-%m-%dT%H:%M:%SZ -gmt 1
}

# An archived message from alice, so the chat has a server stamp to go by.
proc msg_archived_hello {id ago} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [msg_stamp_ago $ago]
            j message -type chat -from alice@example.com/phone \
                    -to user@test.example.com -id $id {
                j body -body hello
            }
        }
    }
}

test message-reaction-removed-elsewhere-despite-skew \
    {a reaction removal from another device beats our own, though our clock stamped ours later} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set own [lindex [msg_store_latest alice@example.com] end]
        set oid [dict get $own own_id]
        msg_catchup [dict create messages [list [msg_archived_hello a1 600]] \
            complete 1]
        tacky message react -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com [dict get $own timestamp]] -emoji 👍
        set rn [j result -ns urn:xmpp:mam:2 -id a2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [msg_stamp_ago 300]
                j message -type chat -from user@test.example.com/other \
                        -to alice@example.com {
                    j reactions -ns urn:xmpp:reactions:0 -id $oid
                }
            }
        }]
        msg_catchup [dict create messages [list $rn] complete 1]
        dict exists [msg_at alice@example.com [dict get $own timestamp]] \
            reactions
    } -result {0}

test message-edit-elsewhere-despite-skew \
    {a correction from another device beats our own, though our clock stamped ours later} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set own [lindex [msg_store_latest alice@example.com] end]
        set oid [dict get $own own_id]
        msg_catchup [dict create messages [list [msg_archived_hello a1 600]] \
            complete 1]
        tacky message edit -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com [dict get $own timestamp]] -body "hi here"
        set rn [j result -ns urn:xmpp:mam:2 -id a2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [msg_stamp_ago 300]
                j message -type chat -from user@test.example.com/other \
                        -to alice@example.com -id c2 {
                    j replace -ns urn:xmpp:message-correct:0 -id $oid
                    j body -body "hi from the phone"
                }
            }
        }]
        msg_catchup [dict create messages [list $rn] complete 1]
        dict get [msg_at alice@example.com [dict get $own timestamp]] \
            content body
    } -result {hi from the phone}

test message-edit-older-archived-loses-to-ours \
    {an archived correction stamped before the chat's newest server stamp at our edit does not undo ours} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set own [lindex [msg_store_latest alice@example.com] end]
        set oid [dict get $own own_id]
        msg_catchup [dict create messages [list [msg_archived_hello a1 300]] \
            complete 1]
        tacky message edit -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com [dict get $own timestamp]] -body "hi here"
        set rn [j result -ns urn:xmpp:mam:2 -id a2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [msg_stamp_ago 600]
                j message -type chat -from user@test.example.com/other \
                        -to alice@example.com -id c2 {
                    j replace -ns urn:xmpp:message-correct:0 -id $oid
                    j body -body "hi from long ago"
                }
            }
        }]
        msg_catchup [dict create messages [list $rn] complete 1]
        dict get [msg_at alice@example.com [dict get $own timestamp]] \
            content body
    } -result {hi here}

# --- Edits (XEP-0308) / retractions (XEP-0424), 1:1 ------------------------

test message-edit-incoming-1to1 {a peer correction swaps the body and marks edited} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j body -body "helo"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m2 {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "hello world"
        }]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m content body] [dict get $m edited] \
             [llength [msg_store_latest alice@example.com]]
    } -result {{hello world} 1 1}

test message-edit-1to1-from-a-jid-in-another-case \
    {a server that hands on the sender's JID in another case than before: the peer's correction and its retraction are still its own} \
    {*}$msg_common -body {
        foreach {id body} {m1 helo m3 oops} {
            $::_client conn feed [j message -type chat -from alice@example.com/phone -id $id { j body -body $body }]
        }
        $::_client conn feed [j message -type chat -from Alice@Example.com/phone -id m2 {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "hello world"
        }]
        $::_client conn feed [j message -type chat -from Alice@Example.com/phone -id m4 {
            j retract -ns urn:xmpp:message-retract:1 -id m3
        }]
        lmap m [msg_store_latest alice@example.com] {
            list [dict getdef [dict getdef $m content {}] body {}] [dict getdef $m edited 0] [dict getdef $m retracted 0]
        }
    } -result {{{hello world} 1 0} {{} 0 1}}

test message-omemo-sender-is-untrusted-when-its-trust-cannot-be-read \
    {the omemo module failing the question whether a row's sender is trusted: untrusted, as for the other encryptions; a client without the module says nothing} \
    {*}$msg_common -body {
        set out [list [$::_client message SenderUntrusted alice@example.com abcd]]
        mock_rename ::tacky_omemo_devices senderUntrusted senderUntrusted.real
        mock_proc ::tacky_omemo_devices senderUntrusted {jid fp} { error "store is locked" }
        lappend out [$::_client message SenderUntrusted alice@example.com abcd] [$::_client has omemo]
    } -cleanup {
        mock_rename ::tacky_omemo_devices senderUntrusted {}
        mock_rename ::tacky_omemo_devices senderUntrusted.real senderUntrusted
        eval [dict get $msg_common -cleanup]
    } -result {0 1 1}

# Feed an incoming message the decrypt path's way: `decrypted` and `sender_fp`
# ride the node dict, not the XML.
proc msg_feed_decrypted {id body fp {replaceId ""}} {
    set node [j message -type chat -from alice@example.com/phone -id $id {
        j origin-id -ns urn:xmpp:sid:0 -id $id
        j body -body $body
        if {$replaceId ne ""} {
            j replace -ns urn:xmpp:message-correct:0 -id $replaceId
        }
    }]
    dict set node decrypted 1
    dict set node sender_fp $fp
    $::_client conn feed $node
}

# A correction inherits the target row's padlock, so an unencrypted one must
# not rewrite an encrypted message: authorship alone is server-asserted.
test message-edit-cleartext-cannot-rewrite-omemo \
    {a cleartext correction of an OMEMO message is not applied in place} \
    {*}$msg_common -body {
        msg_feed_decrypted m1 "secret" "aabb ccdd"
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m2 {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "attacker text"
        }]
        set rows [msg_store_latest alice@example.com]
        set m [lindex $rows 0]
        list [dict get $m content body] [dict get $m encryption] \
             [dict get $m edited] [llength $rows]
    } -result {secret omemo 0 2}

test message-edit-cleartext-cannot-rewrite-mls \
    {a cleartext correction of an MLS message whose row names no sender_fp is not applied in place} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 { j body -body "sealed words" }]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        [[$::_client message messagestore cget -store] db] eval {
            UPDATE chat_message SET encryption='mls', sender_fp='' WHERE chat_jid='alice@example.com' AND timestamp=$ts
        }
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m2 {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "attacker text"
        }]
        set rows [msg_store_latest alice@example.com]
        set m [lindex $rows 0]
        list [dict get $m content body] [dict get $m encryption] [dict get $m edited] [llength $rows]
    } -result {{sealed words} mls 0 2}

test message-edit-other-identity-cannot-rewrite-omemo \
    {an encrypted correction from a different sender identity is not applied} \
    {*}$msg_common -body {
        msg_feed_decrypted m1 "secret" "aabb ccdd"
        msg_feed_decrypted m2 "attacker text" "eeff 0011" m1
        set rows [msg_store_latest alice@example.com]
        set m [lindex $rows 0]
        list [dict get $m content body] [dict get $m edited] [llength $rows]
    } -result {secret 0 2}

test message-edit-same-identity-rewrites-omemo \
    {an encrypted correction from the same sender identity swaps the body} \
    {*}$msg_common -body {
        msg_feed_decrypted m1 "helo" "aabb ccdd"
        msg_feed_decrypted m2 "hello world" "aabb ccdd" m1
        set rows [msg_store_latest alice@example.com]
        set m [lindex $rows 0]
        list [dict get $m content body] [dict get $m encryption] \
             [dict get $m edited] [llength $rows]
    } -result {{hello world} omemo 1 1}

test message-edit-own-1to1 {editing our own message swaps its body and marks edited} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "helo"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "hello"
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m content body] [dict get $m edited]
    } -result {hello 1}

test message-edit-sends-replace {edit puts <replace> referencing the original id on the wire} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "helo"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "hello"
        set stanza [lindex [$::_client conn get_written] end]
        list [expr {[xsearch $stanza replace -ns urn:xmpp:message-correct:0 -get @id] eq $oid}] \
             [xsearch $stanza body -get body]
    } -result {1 hello}

test message-send-and-edit-drop-what-xml-cannot-carry \
    {a body with characters XML 1.0 forbids goes out and is kept without them, tab and newlines kept} \
    {*}$msg_common -body {
        $::_client conn configure -bound-jid user@example.com/res
        $::_client conn fire_ready 0
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn clear
        tacky message send -acc $acc -chat alice@example.com -body "a\x1bb\x00c\x0bd\ufffe\tx\ny"
        update
        set sent [lindex [$::_client conn get_written] end]
        set m [lindex [msg_store_latest alice@example.com] 0]
        tacky message edit -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com [dict get $m timestamp]] -body "e\x01f"
        set edit [lindex [$::_client conn get_written] end]
        list [xsearch $sent body -get body] [xsearch $edit body -get body] \
            [dict get [lindex [msg_store_latest alice@example.com] 0] content body]
    } -result [list "abcd\tx\ny" ef ef]

test message-edit-preserves-reaction-target \
    {a reaction still resolves onto a message after it is edited} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j body -body "hi"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "hi there"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j reactions -ns urn:xmpp:reactions:0 -id m1 { j reaction -body 👍 }
        }]
        dict get [lindex [msg_store_latest alice@example.com] 0] reactions
    } -result {👍 {reactors alice@example.com mine 0}}

test message-edit-before-its-target-waits-for-it \
    {a correction the archive hands over before the message it corrects is kept, not stored, and applied when the message lands} \
    {*}$msg_common -body {
        # A backward walk: the newer page (the correction) comes first.
        msg_catchup [dict create complete 0 first "" last "" messages [list \
            [mam_result_with s2 2024-01-01T10:05:00Z [j message -from alice@example.com/phone -type chat -id m2 {
                j replace -ns urn:xmpp:message-correct:0 -id m1
                j body -body "hello world"
            }]]]]
        set before [list [$::_client message messagestore count alice@example.com message] \
            [$::_client message messagestore pendingPatchCount alice@example.com]]
        msg_catchup [dict create complete 1 first "" last "" messages [list \
            [mam_result_with s1 2024-01-01T10:00:00Z [j message -from alice@example.com/phone -type chat -id m1 {
                j body -body "helo"
            }]]]]
        set rows [msg_store_latest alice@example.com]
        list $before [llength $rows] [dict get [lindex $rows 0] content body] \
            [dict get [lindex $rows 0] edited] [$::_client message messagestore pendingPatchCount alice@example.com]
    } -result {{0 1} 1 {hello world} 1 0}

test message-stored-row-skips-the-patch-lookup-when-none-waits \
    {a row stored in a chat where no patch waits is not read back nor looked up by its ids, and one in a chat where one waits still is} \
    {*}$msg_common -body {
        set ::_taken {}
        set probe {apply {{cmd op} { lappend ::_taken [lindex $cmd 4] }}}
        mock_trace add ::tacky_messagestore takePendingPatches enter $probe
        try {
            msg_catchup [dict create complete 1 first "" last "" messages [list \
                [mam_result_with s1 2024-01-01T10:00:00Z [j message -from alice@example.com/phone -type chat -id m1 {
                    j body -body "hello"
                }]]]]
            set quiet [llength $::_taken]
            $::_client message messagestore addPendingPatch bob@example.com b1 edit 1 {new_body x}
            msg_catchup [dict create complete 1 first "" last "" messages [list \
                [mam_result_with s2 2024-01-01T10:01:00Z [j message -from bob@example.com/phone -type chat -id b2 {
                    j body -body "hi"
                }]]]]
        } finally {
            mock_trace remove ::tacky_messagestore takePendingPatches enter $probe
        }
        list $quiet [llength $::_taken] [$::_client message messagestore count alice@example.com message] \
            [$::_client message messagestore pendingPatchCount bob@example.com]
    } -result {0 1 1 1}

test message-retract-before-its-target-tombstones-it \
    {a retraction that arrives before its target tombstones the target when it lands} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id r1 {
            j retract -ns urn:xmpp:message-retract:1 -id m1
            j body -body "This message was retracted."
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
        }]
        set before [$::_client message messagestore count alice@example.com message]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j body -body "secret"
        }]
        set rows [msg_store_latest alice@example.com]
        list $before [llength $rows] [dict get [lindex $rows 0] retracted]
    } -result {0 1 1}

test message-pending-patches-are-capped-per-room-occupant \
    {retractions of unknown ids from one occupant keep only its newest 100, and another occupant's still waits} \
    {*}$msg_common -body {
        msg_muc_join room@muc.example.com me
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice -id ra {
            j retract -ns urn:xmpp:message-retract:1 -id alices
        }]
        for {set i 0} {$i < 120} {incr i} {
            $::_client conn feed [j message -type groupchat -from room@muc.example.com/mallory -id r$i {
                j retract -ns urn:xmpp:message-retract:1 -id nothing$i
            }]
        }
        list [$::_client message messagestore pendingPatchCount room@muc.example.com?join] \
            [llength [$::_client message messagestore takePendingPatches room@muc.example.com?join alices]]
    } -result {101 1}

# A room that vouches for occupant-ids (XEP-0421): joined as `me`, the
# disco#info answered with the feature.
proc msg_trusting_room {room} {
    $::_client muc join -jid $room -nick me
    foreach st [$::_client conn get_written] {
        if {[xsearch $st -get @to] eq $room
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    $::_client conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            j feature -var http://jabber.org/protocol/muc
            j feature -var urn:xmpp:occupant-id:0
        }
    }]
    $::_client conn feed [j presence -from $room/me {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

# A room share of $url from $nick under occupant-id $occ, advertising the
# sha-256 of $bytes.
proc msg_room_share {room nick occ url bytes} {
    j message -type groupchat -from $room/$nick -id [incr ::msg_share_n] {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        j body -body "a file"
        j file-sharing -ns urn:xmpp:sfs:0 -disposition attachment {
            j file -ns urn:xmpp:file:metadata:0 {
                j media-type -body application/octet-stream
                j name -body f.bin
                j size -body 9
                j hash -ns urn:xmpp:hashes:2 -algo sha-256 \
                    -body [binary encode base64 [hash_digest sha-256 $bytes]]
            }
            j sources { j url-data -ns http://jabber.org/protocol/url-data -target $url }
        }
    }
}

test message-room-share-hashes-are-kept-for-the-occupant-not-the-nick \
    {in a room that vouches for occupant-ids a share's hashes are recorded for the sharer's occupant-id, so another occupant later under the same nick neither inherits nor adds to them} \
    {*}$msg_common -body {
        msg_trusting_room room@muc.example.com
        set url https://up.example.com/f.bin
        $::_client conn feed [msg_room_share room@muc.example.com bob occ-a $url "the bytes"]
        $::_client conn feed [msg_room_share room@muc.example.com bob occ-b $url "other bytes"]
        set recs [$::_client file HashRecords $url]
        list [lsort [dict keys $recs]] \
             [llength [dict get $recs occupant-id:occ-a@room@muc.example.com]] \
             [$::_client message hashAuthor room@muc.example.com/me] \
             [HashAuthorKey room@muc.example.com?join room@muc.example.com/bob ""] \
             [HashAuthorKey alice@example.com alice@example.com/phone occ-x]
    } -result {{occupant-id:occ-a@room@muc.example.com occupant-id:occ-b@room@muc.example.com} 1 occupant-id:occ-me@room@muc.example.com room@muc.example.com/bob alice@example.com}

test message-room-share-hashes-judge-a-download-from-the-nicks-holder \
    {a download from room/nick is judged by the hashes of the occupant holding the nick now, and an occupant-id key is no JID to choke on} \
    {*}$msg_common -body {
        msg_trusting_room room@muc.example.com
        set url https://up.example.com/f.bin
        $::_client conn feed [msg_room_share room@muc.example.com bob occ-a $url "the bytes"]
        $::_client conn feed [msg_room_share room@muc.example.com bob occ-b $url "other bytes"]
        $::_client conn feed [j presence -from room@muc.example.com/bob {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-b
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
            }
        }]
        set recs [$::_client file HashRecords $url]
        list [expr {[$::_client file ExpectedHashes $url room@muc.example.com/bob]
                    eq [dict get $recs occupant-id:occ-b@room@muc.example.com]}] \
             [$::_client file ExpectedHashes $url occupant-id:occ-zz@room@muc.example.com]
    } -result {1 {}}

test message-edit-pending-from-another-identity-is-dropped \
    {a waiting correction is checked against the message when it lands: another sender identity rewrites nothing} \
    {*}$msg_common -body {
        msg_feed_decrypted m2 "attacker text" "eeff 0011" m1
        msg_feed_decrypted m1 "secret" "aabb ccdd"
        set rows [msg_store_latest alice@example.com]
        list [llength $rows] [dict get [lindex $rows 0] content body] [dict get [lindex $rows 0] edited] \
            [$::_client message messagestore pendingPatchCount alice@example.com]
    } -result {1 secret 0 0}

test message-edit-pending-retraction-from-another-sender-is-dropped \
    {a waiting retraction from someone other than the author (here our own other device) does not tombstone the message} \
    {*}$msg_common -body {
        msg_catchup [dict create complete 0 first "" last "" messages [list \
            [mam_result_with s2 2024-01-01T10:05:00Z [j message -from user@test.example.com/other -to alice@example.com -type chat -id r1 {
                j retract -ns urn:xmpp:message-retract:1 -id m1
            }]]]]
        msg_catchup [dict create complete 1 first "" last "" messages [list \
            [mam_result_with s1 2024-01-01T10:00:00Z [j message -from alice@example.com/phone -type chat -id m1 {
                j body -body "keep"
            }]]]]
        dict get [lindex [msg_store_latest alice@example.com] 0] retracted
    } -result {0}

test message-edit-chain-reaches-the-original \
    {a correction naming an earlier correction rewrites the original message} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j body -body "helo"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m2 {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "hello"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m3 {
            j replace -ns urn:xmpp:message-correct:0 -id m2
            j body -body "hello world"
        }]
        set rows [msg_store_latest alice@example.com]
        list [llength $rows] [dict get [lindex $rows 0] content body]
    } -result {1 {hello world}}

test message-edit-chain-waits-for-the-correction-it-names \
    {a correction of a correction that arrives before either applies once the chain is complete} \
    {*}$msg_common -body {
        foreach {id stamp names body} {
            m3 2024-01-01T10:10:00Z m2 third
            m2 2024-01-01T10:05:00Z m1 second
            m1 2024-01-01T10:00:00Z "" first
        } {
            set node [j message -from alice@example.com/phone -type chat -id $id {
                if {$names ne ""} { j replace -ns urn:xmpp:message-correct:0 -id $names }
                j body -body $body
            }]
            msg_catchup [dict create complete 0 first "" last "" messages [list \
                [mam_result_with s$id $stamp $node]]]
        }
        set rows [msg_store_latest alice@example.com]
        list [llength $rows] [dict get [lindex $rows 0] content body]
    } -result {1 third}

test message-own-edit-chain-reaches-the-original \
    {our correction of our own correction rewrites the message we first sent} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "a"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "b"
        set e1 [xsearch [lindex [$::_client conn get_written] end] -get @id]
        # Another device of ours corrects the correction (a sent carbon).
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -from user@test.example.com/other -to alice@example.com -id e2 {
                        j replace -ns urn:xmpp:message-correct:0 -id $e1
                        j body -body "c"
                    }
                }
            }
        }]
        set rows [msg_store_latest alice@example.com]
        list [llength $rows] [dict get [lindex $rows 0] content body]
    } -result {1 c}

test message-retract-incoming-1to1 {a peer self-retraction tombstones the message} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j body -body "secret"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j retract -ns urn:xmpp:message-retract:1 -id m1
        }]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m retracted] [llength [msg_store_latest alice@example.com]]
    } -result {1 1}

test message-retract-refused-is-no-message \
    {a retraction its sender may not make (a peer naming our message, our other device naming the peer's) is dropped, its fallback body never a row (XEP-0424 6.1, interop 2026-11-07)} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "mine"
        set own [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id p1 {
            j origin-id -ns urn:xmpp:sid:0 -id p1
            j body -body "theirs"
        }]
        set ::new 0
        tacky listen message <New> {apply {{ev} { incr ::new }}}
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id h1 {
            j retract -ns urn:xmpp:message-retract:1 -id $own
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
            j body -body "fallback hijack"
        }]
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -from user@test.example.com/other -to alice@example.com -id h2 {
                        j retract -ns urn:xmpp:message-retract:1 -id p1
                        j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
                        j body -body "fallback own hijack"
                    }
                }
            }
        }]
        set rows [msg_store_latest alice@example.com]
        list [llength $rows] $::new [lmap m $rows {dict get $m retracted}] \
            [lsort [lmap m $rows {dict get $m content body}]]
    } -result {2 0 {0 0} {mine theirs}}

test message-own-device-correction-of-a-peer-message-is-dropped \
    {a correction from our own other device naming the peer's message is dropped: no outgoing row, no <New>, the peer's row unchanged; a peer's refused correction of ours stays a message of its own (XEP-0308, interop #34 M25)} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "mine"
        set own [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id p1 {
            j origin-id -ns urn:xmpp:sid:0 -id p1
            j body -body "theirs"
        }]
        set ::new 0
        tacky listen message <New> {apply {{ev} { incr ::new }}}
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -from user@test.example.com/other -to alice@example.com -id c2 {
                        j replace -ns urn:xmpp:message-correct:0 -id p1
                        j body -body "own rewrite"
                    }
                }
            }
        }]
        set dropped [list $::new [llength [msg_store_latest alice@example.com]]]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id c1 {
            j replace -ns urn:xmpp:message-correct:0 -id $own
            j body -body "peer rewrite"
        }]
        set rows [msg_store_latest alice@example.com]
        list {*}$dropped $::new [lsort [lmap m $rows {dict get $m content body}]] \
            [lmap m $rows {dict get $m edited}]
    } -result {0 2 1 {mine {peer rewrite} theirs} {0 0 0}}

test message-react-refused-reverts \
    {an error answering our reaction puts our reactions on the message back as they were, with <Reactions> (XEP-0444 3.3, interop 2026-11-07)} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message react -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -emoji 👍
        # The server has the first one: it is what a refusal of the next goes back to.
        {*}[$::_client conn cget -onacked] [lrange [$::_client conn get_written] end end]
        tacky message react -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -emoji 💯
        set rid [xsearch [lindex [$::_client conn get_written] end] -get @id]
        set before [dict keys [dict get [lindex [msg_store_latest alice@example.com] 0] reactions]]
        set ::rx {}
        tacky listen message <Reactions> {apply {{ev} { lappend ::rx [dict get $ev -timestamp] }}}
        $::_client conn feed [j message -type error -from alice@example.com/phone -id $rid {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list $before [dict keys [dict get $m reactions]] [expr {$::rx eq [list $ts]}] \
            [dict get $m server_status]
    } -result {{👍 💯} 👍 1 pending}

test message-react-refused-after-a-newer-one-keeps-it \
    {an error answering an older reaction send leaves a newer set of ours alone} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message react -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -emoji 👍
        set rid [xsearch [lindex [$::_client conn get_written] end] -get @id]
        after 2
        tacky message react -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -emoji 💯
        $::_client conn feed [j message -type error -from alice@example.com/phone -id $rid {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        dict keys [dict get [lindex [msg_store_latest alice@example.com] 0] reactions]
    } -result {👍 💯}
# A one-to-one message whose id attribute differs from its <origin-id/>
# (slixmpp's): XEP-0424 5.2 has a retraction name the id attribute, and a
# correction or a reaction may as well; the row keeps it (wire_id) and is
# found by it, live and when the patch comes before its message (interop
# 2026-11-07, XEP-0424 on all three servers, failure 1).
test message-patches-name-the-id-attribute \
    {a retraction, a correction and a reaction naming a 1:1 message's id attribute, not its origin-id, land on it} \
    {*}$msg_common -body {
        foreach n {1 2 3} {
            $::_client conn feed [j message -type chat -from alice@example.com/phone -id in-$n {
                j origin-id -ns urn:xmpp:sid:0 -id in-o-$n
                j body -body "text $n"
            }]
        }
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id c1 {
            j replace -ns urn:xmpp:message-correct:0 -id in-1
            j body -body "text 1 fixed"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id r2 {
            j retract -ns urn:xmpp:message-retract:1 -id in-2
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
            j body -body "retracted"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id x3 {
            j reactions -ns urn:xmpp:reactions:0 -id in-3 { j reaction -body 👍 }
        }]
        set rows [lmap m [msg_store_latest alice@example.com] {
            list [dict get $m origin_id] [dict getdef [dict getdef $m content {}] body ""] [dict get $m edited] \
                [dict get $m retracted] [dict keys [dict getdef $m reactions {}]]
        }]
        list [llength $rows] {*}[lsort $rows]
    } -result {3 {in-o-1 {text 1 fixed} 1 0 {}} {in-o-2 {} 0 1 {}} {in-o-3 {text 3} 0 0 👍}}

test message-patches-before-their-message-by-the-id-attribute \
    {a correction, retraction and reaction naming the id attribute that arrive before the message are applied when it comes} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id c1 {
            j replace -ns urn:xmpp:message-correct:0 -id in-1
            j body -body "text 1 fixed"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id r2 {
            j retract -ns urn:xmpp:message-retract:1 -id in-2
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id x3 {
            j reactions -ns urn:xmpp:reactions:0 -id in-3 { j reaction -body 👍 }
        }]
        foreach n {1 2 3} {
            $::_client conn feed [j message -type chat -from alice@example.com/phone -id in-$n {
                j origin-id -ns urn:xmpp:sid:0 -id in-o-$n
                j body -body "text $n"
            }]
        }
        lsort [lmap m [msg_store_latest alice@example.com] {
            list [dict get $m origin_id] [dict getdef [dict getdef $m content {}] body ""] [dict get $m edited] \
                [dict get $m retracted] [dict keys [dict getdef $m reactions {}]]
        }]
    } -result {{in-o-1 {text 1 fixed} 1 0 {}} {in-o-2 {} 0 1 {}} {in-o-3 {text 3} 0 0 👍}}

test message-patch-by-the-id-attribute-keeps-the-author-rule \
    {our other device naming the peer's message by its id attribute may not retract or correct it} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id in-1 {
            j origin-id -ns urn:xmpp:sid:0 -id in-o-1
            j body -body "theirs"
        }]
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -from user@test.example.com/other -to alice@example.com -id h2 {
                        j retract -ns urn:xmpp:message-retract:1 -id in-1
                    }
                }
            }
        }]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m content body] [dict get $m retracted]
    } -result {theirs 0}

# Archive tombstones (PA1 #5 of r14): an archive keeps a retracted or
# moderated message as a tombstone under its archive id (Prosody, the
# planned ejabberd patch). The row with that id reads retracted; with no
# such row the tombstone is stored as one.
proc msg_mam_ingest {chat results} {
    lassign [$::_client message IngestMamBatch $chat [dict create messages $results]] parsed toStore
    if {[llength $toStore]} { $::_client message messagestore store $toStore }
}

test message-archive-tombstone-retracts-the-one-to-one-row-with-its-id \
    {a XEP-0424 tombstone in our archive retracts the 1:1 row holding its archive id; one from another author naming that id does not retract the row, which loses the id to the tombstone's own (RV26 L20)} \
    {*}$msg_common -body {
        msg_mam_ingest alice@example.com [list \
            [mam_result id a1 from alice@example.com/phone body "first" stamp 2024-01-01T00:00:00Z] \
            [mam_result id a2 from alice@example.com/phone body "second" stamp 2024-01-01T00:01:00Z]]
        msg_mam_ingest alice@example.com [list \
            [mam_result_with a1 2024-01-01T00:00:00Z [j message -type chat -from alice@example.com/phone -to $acc {
                j retracted -ns urn:xmpp:message-retract:1 -stamp 2024-01-02T00:00:00Z
            }]] \
            [mam_result_with a2 2024-01-01T00:01:00Z [j message -type chat -from $acc/res -to alice@example.com {
                j retracted -ns urn:xmpp:message-retract:1 -stamp 2024-01-02T00:00:00Z
            }]]]
        lmap m [msg_store_latest alice@example.com] {
            list [dict get $m server_id] [dict get $m retracted] [dict getdef $m moderated_by ""]
        }
    } -result {{a1 1 {}} {{} 0 {}} {a2 1 {}}}

test message-archive-tombstone-leaves-a-row-read-under-omemo-2 \
    {a XEP-0424 tombstone in our archive does not retract a 1:1 row read under OMEMO 2, which goes only for its author's sealed retraction (the archive keeps that one too); a row read under 0.3 with that tombstone reads retracted} \
    {*}$msg_common -body {
        msg_store [list \
            [msg_msg timestamp 1704067200000000 from_jid alice@example.com/phone server_id v2a body "sealed" \
                encryption omemo omemo_profiles v2] \
            [msg_msg timestamp 1704067260000000 from_jid alice@example.com/phone server_id l3a body "old" \
                encryption omemo omemo_profiles legacy]]
        msg_mam_ingest alice@example.com [list \
            [mam_result_with v2a 2024-01-01T00:00:00Z [j message -type chat -from alice@example.com/phone -to $acc {
                j retracted -ns urn:xmpp:message-retract:1 -stamp 2024-01-02T00:00:00Z
            }]] \
            [mam_result_with l3a 2024-01-01T00:01:00Z [j message -type chat -from alice@example.com/phone -to $acc {
                j retracted -ns urn:xmpp:message-retract:1 -stamp 2024-01-02T00:00:00Z
            }]]]
        lmap m [msg_store_latest alice@example.com] { list [dict get $m server_id] [dict get $m retracted] }
    } -result {{v2a 0} {l3a 1}}

test message-a-row-read-under-omemo-2-stays-one-through-a-correction \
    {a correction of a row read under OMEMO 2 that came under 0.3 leaves the row an OMEMO 2 one: a clear retraction still does not reach it} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1704067200000000 from_jid alice@example.com/phone \
            origin_id c-1 body "sealed" encryption omemo omemo_profiles v2]]
        $::_client message messagestore applyEditAt alice@example.com 1704067200000000 "sealed!" "" \
            1704067300000000 [dict create encryption omemo sender_fp "" omemo_profiles legacy]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -to $acc/res -id r-c {
            j retract -ns urn:xmpp:message-retract:1 -id c-1
        }]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m omemo_profiles] [dict get $m retracted]
    } -result {{v2 legacy} 0}

# Until the fix of RV26 L19 the tombstone of our own 1:1 message whose
# row never got the archive's id was filed as a row of its own, which the
# store dropped as a duplicate of ours by own_id: the message stood.
test message-archive-tombstone-of-our-row-without-its-archive-id-retracts-it \
    {a XEP-0424 tombstone in our archive for a message of ours whose row has no archive id retracts that row, found by our id; one naming a row of ours that holds another archive id does not} \
    {*}$msg_common -body {
        msg_store [list \
            [msg_msg timestamp 1704067100000000 from_jid $acc own_id o-1 origin_id o-1 body "mine"] \
            [msg_msg timestamp 1704067150000000 from_jid $acc own_id o-2 origin_id o-2 server_id k2 body "kept"]]
        msg_mam_ingest alice@example.com [list \
            [mam_result_with t1 2024-01-01T00:00:00Z [j message -type chat -from $acc/res -to alice@example.com -id o-1 {
                j origin-id -ns urn:xmpp:sid:0 -id o-1
                j retracted -ns urn:xmpp:message-retract:1 -stamp 2024-01-02T00:00:00Z
            }]] \
            [mam_result_with t2 2024-01-01T00:01:00Z [j message -type chat -from $acc/res -to alice@example.com -id o-2 {
                j origin-id -ns urn:xmpp:sid:0 -id o-2
                j retracted -ns urn:xmpp:message-retract:1 -stamp 2024-01-02T00:00:00Z
            }]]]
        lmap m [msg_store_latest alice@example.com] {
            list [dict get $m own_id] [dict get $m retracted]
        }
    } -result {{o-1 1} {o-2 0}}

# Until the fix of RV26 L20 a tombstone whose archive id a 1:1 row of
# another author held (taken from a live copy that named it) was dropped as
# that row's duplicate, before the id was taken off it as any other archive
# copy takes it: the row kept the id and the tombstone was lost.
test message-archive-tombstone-takes-its-id-off-anothers-row-first \
    {a tombstone of ours in our archive whose id a row of alice's holds: the id leaves her row, which stands, and our message is retracted} \
    {*}$msg_common -body {
        msg_store [list \
            [msg_msg timestamp 1704067100000000 from_jid alice@example.com server_id f1 origin_id x-1 body "hers"] \
            [msg_msg timestamp 1704067150000000 from_jid $acc own_id o-3 origin_id o-3 body "mine"]]
        msg_mam_ingest alice@example.com [list \
            [mam_result_with f1 2024-01-01T00:00:00Z [j message -type chat -from $acc/res -to alice@example.com -id o-3 {
                j origin-id -ns urn:xmpp:sid:0 -id o-3
                j retracted -ns urn:xmpp:message-retract:1 -stamp 2024-01-02T00:00:00Z
            }]]]
        lmap m [msg_store_latest alice@example.com] {
            list [dict get $m origin_id] [dict get $m server_id] [dict get $m retracted]
        }
    } -result {{x-1 {} 0} {o-3 {} 1}}

# The moderator and the reason are the room's word (RV26 M10): its
# archived moderation broadcast, from the bare room JID, names them; the
# tombstone in the message's place keeps the author's room/nick as its from,
# which an occupant can write too, so it leaves the row retracted and no more.
test message-archive-tombstone-of-a-room-retracts-and-the-rooms-broadcast-names-the-moderator \
    {a room archive's XEP-0425 tombstone, and the legacy moderate:0 one, retract the row with their archive id and name nobody; the room's archived broadcast after them names who moderated and why; one whose message is not stored is stored as a tombstone at its place} \
    {*}$msg_common -body {
        set room room@muc.example.com?join
        msg_mam_ingest $room [list \
            [mam_result_with r1 2024-01-01T00:00:00Z [j message -type groupchat -from room@muc.example.com/alice {
                j body -body "spam one" }]] \
            [mam_result_with r2 2024-01-01T00:01:00Z [j message -type groupchat -from room@muc.example.com/alice {
                j body -body "spam two" }]]]
        msg_mam_ingest $room [list \
            [mam_result_with r1 2024-01-01T00:00:00Z [j message -type groupchat -from room@muc.example.com/alice {
                j retracted -ns urn:xmpp:message-retract:1 -stamp 2024-01-02T00:00:00Z {
                    j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/mod
                    j reason -body "spam"
                }
            }]] \
            [mam_result_with r2 2024-01-01T00:01:00Z [j message -type groupchat -from room@muc.example.com/alice {
                j moderated -ns urn:xmpp:message-moderate:0 -by room@muc.example.com/mod {
                    j retracted -ns urn:xmpp:message-retract:0 -stamp 2024-01-02T00:00:00Z
                    j reason -body "old form"
                }
            }]] \
            [mam_result_with r3 2024-01-01T00:02:00Z [j message -type groupchat -from room@muc.example.com/bob {
                j retracted -ns urn:xmpp:message-retract:1 -stamp 2024-01-02T00:00:00Z {
                    j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/mod
                }
            }]]]
        set rows [lmap m [$::_client message messagestore rows $room] {
            if {[dict get $m kind] ne "message"} continue
            list [dict get $m server_id] [dict get $m from_jid] [dict get $m retracted] \
                [dict get $m moderated_by] [dict get $m retract_reason]
        }]
        # The room's broadcasts, as Prosody archives them (muc-message-is-historic).
        msg_mam_ingest $room [list \
            [mam_result_with r4 2024-01-02T00:00:00Z [j message -type groupchat -from room@muc.example.com -id b1 {
                j retract -ns urn:xmpp:message-retract:1 -id r1 {
                    j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/mod
                    j reason -body "spam"
                }
            }]] \
            [mam_result_with r5 2024-01-02T00:00:01Z [j message -type groupchat -from room@muc.example.com -id b2 {
                j apply-to -ns urn:xmpp:fasten:0 -id r2 {
                    j moderated -ns urn:xmpp:message-moderate:0 -by room@muc.example.com/mod {
                        j retract -ns urn:xmpp:message-retract:0
                        j reason -body "old form"
                    }
                }
            }]]]
        list $rows [lmap m [$::_client message messagestore rows $room] {
            if {[dict get $m kind] ne "message"} continue
            list [dict get $m server_id] [dict get $m moderated_by] [dict get $m retract_reason]
        }]
    } -result {{{r1 room@muc.example.com/alice 1 {} {}} {r2 room@muc.example.com/alice 1 {} {}} {r3 room@muc.example.com/bob 1 {} {}}} {{r1 room@muc.example.com/mod spam} {r2 room@muc.example.com/mod {old form}} {r3 {} {}}}}

# Prosody's mod_muc_moderation's live broadcast: both forms in one message,
# the moderator named in the legacy one alone; the top-level occupant-id is
# the moderated author's. $from, $by and $legacyId as a test varies them.
proc msg_prosody_moderation {id {from room@muc.example.com} {by room@muc.example.com/mod} {legacyId ""}} {
    if {$legacyId eq ""} { set legacyId $id }
    $::_client message ingestLive room@muc.example.com?join [j message -type groupchat -from $from -id mod-$id {
        j apply-to -ns urn:xmpp:fasten:0 -id $legacyId {
            j moderated -ns urn:xmpp:message-moderate:0 -by $by {
                j retract -ns urn:xmpp:message-retract:0
                j reason -body "spam"
            }
        }
        j retract -ns urn:xmpp:message-retract:1 -id $id {
            j moderated -ns urn:xmpp:message-moderate:1
            j reason -body "spam"
        }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id author-occ
    }]
}

test message-prosody-moderation-names-the-moderator \
    {a room's broadcast with both forms of a moderation (Prosody's mod_muc_moderation) names the moderator the legacy half gives, never the author whose occupant-id it carries; not a JID of another room, the room itself, the moderator of another message, nor anyone at an occupant's word} \
    {*}$msg_common -body {
        set room room@muc.example.com?join
        msg_mam_ingest $room [lmap id {p1 p2 p3 p4 p5} {
            mam_result_with $id 2024-01-01T00:0[string index $id 1]:00Z [j message -type groupchat -from room@muc.example.com/alice {
                j body -body "spam $id"
                j occupant-id -ns urn:xmpp:occupant-id:0 -id author-occ
            }]
        }]
        msg_prosody_moderation p1
        msg_prosody_moderation p2 room@muc.example.com other@muc.example.com/mod
        msg_prosody_moderation p3 room@muc.example.com room@muc.example.com
        msg_prosody_moderation p4 room@muc.example.com room@muc.example.com/mod p1
        msg_prosody_moderation p5 room@muc.example.com/eve
        lmap m [$::_client message messagestore rows $room] {
            if {[dict get $m kind] ne "message"} continue
            list [dict get $m server_id] [dict get $m retracted] [dict get $m moderated_by] [dict get $m retract_reason]
        }
    } -result {{p1 1 room@muc.example.com/mod spam} {p2 1 {} spam} {p3 1 {} spam} {p4 1 {} spam} {p5 0 {} {}}}

# What Prosody 13.0.9 with mod_muc_moderation sent, as it came off the wire:
# the live broadcast, and the two results its archive has of the one
# moderation, the tombstone in the message's place and the broadcast under an
# id of its own.
set PROSODY_LIVE {<message from='cap0318@conference.combos.test' id='WAqgumUij-LYw14RzrUfXc_A' type='groupchat' to='bob@combos.test/test~FsveduIi5aqA'><apply-to xmlns='urn:xmpp:fasten:0' id='01a2a826-248a-79a2-be59-ebc69cd17224'><moderated by='cap0318@conference.combos.test/owner' xmlns='urn:xmpp:message-moderate:0'><occupant-id xmlns='urn:xmpp:occupant-id:0' id='uXWqXc5JJ0U6Lk6igaCwWwfAZf99Epmy1nQCV+E66D0='/><retract xmlns='urn:xmpp:message-retract:0'/><reason>off topic</reason></moderated></apply-to><occupant-id id='t9oatG/86ZEbYD1Idk3lJKkNbOW78Qsd6JIVENW0Tug=' xmlns='urn:xmpp:occupant-id:0'/><retract xmlns='urn:xmpp:message-retract:1' id='01a2a826-248a-79a2-be59-ebc69cd17224'><moderated xmlns='urn:xmpp:message-moderate:1'><occupant-id xmlns='urn:xmpp:occupant-id:0' id='uXWqXc5JJ0U6Lk6igaCwWwfAZf99Epmy1nQCV+E66D0='/></moderated><reason>off topic</reason></retract><stanza-id id='01a2a826-2c6b-74fb-8762-06686e971b9c' by='cap0318@conference.combos.test' xmlns='urn:xmpp:sid:0'/></message>}
set PROSODY_TOMBSTONE {<message from='cap0318@conference.combos.test' to='ann@combos.test/test~2WkU+dj0UD7M'><result queryid='q1' id='01a2a826-248a-79a2-be59-ebc69cd17224' xmlns='urn:xmpp:mam:2'><forwarded xmlns='urn:xmpp:forward:0'><delay stamp='2026-12-24T13:03:21Z' xmlns='urn:xmpp:delay'/><message from='cap0318@conference.combos.test/other' id='bad-1' type='groupchat' xmlns='jabber:client'><moderated by='cap0318@conference.combos.test/owner' xmlns='urn:xmpp:message-moderate:0'><retracted xmlns='urn:xmpp:message-retract:0' stamp='2026-12-24T13:03:23Z'/><reason>off topic</reason><occupant-id xmlns='urn:xmpp:occupant-id:0' id='uXWqXc5JJ0U6Lk6igaCwWwfAZf99Epmy1nQCV+E66D0='/></moderated><occupant-id xmlns='urn:xmpp:occupant-id:0' id='t9oatG/86ZEbYD1Idk3lJKkNbOW78Qsd6JIVENW0Tug='/></message></forwarded></result></message>}
set PROSODY_BROADCAST {<message from='cap0318@conference.combos.test' to='ann@combos.test/test~2WkU+dj0UD7M'><result queryid='q1' id='01a2a826-2c6b-74fb-8762-06686e971b9c' xmlns='urn:xmpp:mam:2'><forwarded xmlns='urn:xmpp:forward:0'><delay stamp='2026-12-24T13:03:23Z' xmlns='urn:xmpp:delay'/><message from='cap0318@conference.combos.test' id='WAqgumUij-LYw14RzrUfXc_A' type='groupchat' xmlns='jabber:client'><apply-to xmlns='urn:xmpp:fasten:0' id='01a2a826-248a-79a2-be59-ebc69cd17224'><moderated by='cap0318@conference.combos.test/owner' xmlns='urn:xmpp:message-moderate:0'><occupant-id xmlns='urn:xmpp:occupant-id:0' id='uXWqXc5JJ0U6Lk6igaCwWwfAZf99Epmy1nQCV+E66D0='/><retract xmlns='urn:xmpp:message-retract:0'/><reason>off topic</reason></moderated></apply-to><occupant-id xmlns='urn:xmpp:occupant-id:0' id='t9oatG/86ZEbYD1Idk3lJKkNbOW78Qsd6JIVENW0Tug='/><retract xmlns='urn:xmpp:message-retract:1' id='01a2a826-248a-79a2-be59-ebc69cd17224'><moderated xmlns='urn:xmpp:message-moderate:1'><occupant-id xmlns='urn:xmpp:occupant-id:0' id='uXWqXc5JJ0U6Lk6igaCwWwfAZf99Epmy1nQCV+E66D0='/></moderated><reason>off topic</reason></retract></message></forwarded></result></message>}

# The moderated message as it came live, before the moderation.
set PROSODY_MESSAGE {<message from='cap0318@conference.combos.test/other' id='bad-1' type='groupchat'><body>buy now</body><occupant-id xmlns='urn:xmpp:occupant-id:0' id='t9oatG/86ZEbYD1Idk3lJKkNbOW78Qsd6JIVENW0Tug='/><stanza-id xmlns='urn:xmpp:sid:0' id='01a2a826-248a-79a2-be59-ebc69cd17224' by='cap0318@conference.combos.test'/></message>}

# A stanza off the wire, read as the stream reads it: its namespace is the
# stream's.
proc prosody_stanza {xml} {
    ::tacky::core::xml::parse [regsub {^<message } $xml {<message xmlns='jabber:client' }]
}

# HOW: what the store holds and in what order the stanzas come; TOLD what the
# host hears besides rows: a retraction once, and once more when the
# broadcast names the moderator of a row the tombstone had retracted.
foreach {how told} {live {alert retracted} archive {alert retracted retracted} empty retracted reversed retracted} {
    test message-prosody-moderation-as-it-comes-$how \
        {a moderation from Prosody, its stanzas as captured (live, then in a history page; in a page to a store that has the message; to an empty one; the broadcast's result ahead of the tombstone's), the page read twice: one retracted row that names the moderator and the reason, the broadcast no row, nothing told again for what is known, no alert} \
        {*}$msg_common -body {
            set room cap0318@conference.combos.test?join
            [$::_client cget -owner] setting set -key notify_delay_ms -value 0
            [$::_client cget -owner] setting set -key notify_floor -value 1
            $::_client notify set -chat $room -muted 0
            set ::_prosody {}
            tacky listen notify <Notify> {apply {{ev} { lappend ::_prosody alert }}}
            tacky listen message <Retracted> {apply {{ev} { lappend ::_prosody retracted }}}
            set feed {xml { $::_client message ingestLive cap0318@conference.combos.test?join [prosody_stanza $xml] }}
            set page {args {
                msg_mam_ingest cap0318@conference.combos.test?join [lmap xml $args { lindex [xsearch [prosody_stanza $xml] result] 0 }]
                $::_client bus publish message:<CatchupDone> -jid cap0318@conference.combos.test?join -count 0
            }}
            if {$how in {live archive}} { apply $feed $PROSODY_MESSAGE }
            if {$how eq "live"} { apply $feed $PROSODY_LIVE }
            if {$how eq "reversed"} { apply $page $PROSODY_BROADCAST; apply $page $PROSODY_TOMBSTONE }
            apply $page $PROSODY_TOMBSTONE $PROSODY_BROADCAST
            apply $page $PROSODY_TOMBSTONE $PROSODY_BROADCAST
            update
            list [lmap m [$::_client message messagestore rows $room] {
                if {[dict get $m kind] ne "message"} continue
                list [string range [dict get $m server_id] end-3 end] [dict get $m retracted] \
                    [jid resource [dict get $m moderated_by]] [dict get $m retract_reason]
            }] $::_prosody
        } -result [list {{7224 1 owner {off topic}}} $told]
}

test message-archive-copy-of-an-occupants-message-names-no-moderator \
    {an occupant's archived message carrying a XEP-0425 tombstone of its own makes no moderator: with a body it is the message it says, without one a retracted row naming nobody} \
    {*}$msg_common -body {
        set room room@muc.example.com?join
        msg_mam_ingest $room [list \
            [mam_result_with m1 2024-01-01T00:00:00Z [j message -type groupchat -from room@muc.example.com/eve {
                j body -body "hello all"
                j retracted -ns urn:xmpp:message-retract:1 -stamp 2024-01-02T00:00:00Z {
                    j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/owner
                    j reason -body "eve is right"
                }
            }]] \
            [mam_result_with m2 2024-01-01T00:01:00Z [j message -type groupchat -from room@muc.example.com/eve {
                j moderated -ns urn:xmpp:message-moderate:0 -by room@muc.example.com/owner {
                    j retracted -ns urn:xmpp:message-retract:0 -stamp 2024-01-02T00:00:00Z
                    j reason -body "said the owner"
                }
            }]]]
        lmap m [$::_client message messagestore rows $room] {
            if {[dict get $m kind] ne "message"} continue
            list [dict get $m server_id] [dict get $m retracted] [dict get $m body] \
                [dict get $m moderated_by] [dict get $m retract_reason]
        }
    } -result {{m1 0 {hello all} {} {}} {m2 1 {} {} {}}}

# A XEP-0461 reply naming such a message by its id attribute finds it too,
# live and when the reply is stored before its target (the quote is read
# when the row is, messagestore resolveReply).
proc msg_reply_quote {chat originId} {
    foreach m [msg_store_latest $chat] {
        if {[dict get $m origin_id] ne $originId} continue
        set tts [dict getdef $m reply_to_ts ""]
        set target ""
        foreach t [msg_store_latest $chat] {
            if {$tts ne "" && [dict get $t timestamp] == $tts} { set target [dict get $t origin_id] }
        }
        return [list $target [dict getdef $m reply_body ""]]
    }
}

test message-reply-names-the-id-attribute \
    {a 1:1 reply naming the id attribute of a message whose origin-id differs quotes that message} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id in-1 {
            j origin-id -ns urn:xmpp:sid:0 -id in-o-1
            j body -body "the question"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id in-2 {
            j origin-id -ns urn:xmpp:sid:0 -id in-o-2
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id in-1
            j body -body "the answer"
        }]
        msg_reply_quote alice@example.com in-o-2
    } -result {in-o-1 {the question}}

test message-reply-before-its-target-by-the-id-attribute \
    {a 1:1 reply stored before the message it names by its id attribute quotes it once the message lands} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id in-2 {
            j origin-id -ns urn:xmpp:sid:0 -id in-o-2
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id in-1
            j body -body "the answer"
        }]
        set before [msg_reply_quote alice@example.com in-o-2]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id in-1 {
            j origin-id -ns urn:xmpp:sid:0 -id in-o-1
            j body -body "the question"
        }]
        list $before [msg_reply_quote alice@example.com in-o-2]
    } -result {{{} {}} {in-o-1 {the question}}}

# A retraction from someone who did not write the message it names is
# refused, and its body -- the XEP-0428 fallback for clients without
# XEP-0424 -- is no message of the sender's either: nothing is stored
# (2026-11-07, test_retraction.tcl on a real server showed the fallback
# text as a row of the peer's).
test message-retract-refused-stores-no-fallback \
    {a peer's retraction of our message leaves it and stores no row with the fallback text} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "ours"
        set own [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id r1 {
            j retract -ns urn:xmpp:message-retract:1 -id $own
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
            j body -body "This person attempted to retract a previous message, but it's unsupported by your client."
        }]
        set rows [msg_store_latest alice@example.com]
        list [llength $rows] [dict get [lindex $rows 0] content body] [dict get [lindex $rows 0] retracted]
    } -result {1 ours 0}

test message-legacy-moderation-in-a-one-to-one-is-no-message \
    {a XEP-0425 :0 moderation (<apply-to/> with <moderated/>) from a contact in a 1:1 chat, where nobody moderates, is dropped, its body never a row, and the message it names stays (interop C20)} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id p1 {
            j origin-id -ns urn:xmpp:sid:0 -id p1
            j body -body "theirs"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id f0 {
            j apply-to -ns urn:xmpp:fasten:0 -id p1 {
                j moderated -ns urn:xmpp:message-moderate:0 -by room@muc.example.com/mod {
                    j retract -ns urn:xmpp:message-retract:0
                    j reason -body "forged"
                }
            }
            j body -body "forged fallback 1:1 0"
        }]
        set rows [msg_store_latest alice@example.com]
        list [llength $rows] [dict get [lindex $rows 0] content body] [dict get [lindex $rows 0] retracted]
    } -result {1 theirs 0}

test message-retract-wipes-what-raw_xml-returns \
    {once a peer retracts its message, neither the row nor message raw_xml hands back its text} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j body -body "secret"
        }]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j retract -ns urn:xmpp:message-retract:1 -id m1
        }]
        list [tacky message raw_xml -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]] \
            [dict get [$::_client message messagestore rowAt alice@example.com $ts] body]
    } -result {{} {}}

test message-retract-own-1to1 {retract tombstones our message and sends <retract>} \
    {*}$msg_common -body {
        # In the clear: under OMEMO with no keys it is held (WriteRetraction).
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "oops"
        set oid [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message retract -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]
        set stanza [lindex [$::_client conn get_written] end]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [expr {[xsearch $stanza retract -ns urn:xmpp:message-retract:1 -get @id] eq $oid}] \
             [dict get $m retracted]
    } -result {1 1}

test message-retract-own-carries-the-store-hint \
    {our retraction asks the archive to keep it (XEP-0334 <store/>), with its XEP-0428 fallback body} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "oops"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message retract -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]
        set st [lindex [$::_client conn get_written] end]
        list [llength [xsearch $st store -ns urn:xmpp:hints]] \
            [xsearch $st fallback -ns urn:xmpp:fallback:0 -get @for] \
            [expr {[xsearch $st body -get body] ne ""}]
    } -result {1 urn:xmpp:message-retract:1 1}

test message-sfs-share-without-a-file-element \
    {a peer's XEP-0447 share with sources but no <file/> is taken by its url, not a background error (found by tackygram's end-to-end test)} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id s1 {
            j body -body "https://files.example/a.bin"
            j file-sharing -ns urn:xmpp:sfs:0 {
                j sources { j url-data -ns http://jabber.org/protocol/url-data -target https://files.example/a.bin }
            }
        }]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m content type] [dict get [lindex [dict get $m content attachments] 0] url]
    } -result {media https://files.example/a.bin}

# --- Kept history (message revisions) --------------------------------------
# `preserve_history` is the master switch (since 1.1.3 on by default, unset
# is on): on, every correction and retraction keeps what the message said and
# clear_history archives; `0`, nothing is kept and turning it off purges.

# A peer message m1 "helo", corrected to "hello", then retracted.
proc msg_edit_then_retract {} {
    $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
        j origin-id -ns urn:xmpp:sid:0 -id m1
        j body -body "helo"
    }]
    $::_client conn feed [j message -type chat -from alice@example.com/phone -id m2 {
        j replace -ns urn:xmpp:message-correct:0 -id m1
        j body -body "hello"
    }]
    $::_client conn feed [j message -type chat -from alice@example.com/phone -id m3 {
        j retract -ns urn:xmpp:message-retract:1 -id m1
    }]
    dict get [lindex [msg_store_latest alice@example.com] 0] timestamp
}

test message-revisions-kept-always \
    {with no setting the original, each correction and the retraction are kept, oldest first} \
    {*}$msg_common -body {
        set ts [msg_edit_then_retract]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m retracted] [dict getdef $m content ""] [dict get $m has_history] \
            [lmap r [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]] {
                list [dict get $r kind] [dict get $r body]
            }]
    } -result {1 {} 1 {{original helo} {edit hello} {retract {}}}}

test message-revisions-own-edit \
    {our own correction keeps the text it replaced, and the row says it has a history} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "helo"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "hello"
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m content body] [dict get $m has_history] \
            [lmap r [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]] {
                list [dict get $r kind] [dict get $r body]
            }]
    } -result {hello 1 {{original helo} {edit hello}}}

test message-revisions-every-correction-in-order \
    {each correction is kept in the order it was applied, the row holding the last} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j delay -ns urn:xmpp:delay -stamp [msg_stamp_ago 300]
            j body -body "a"
        }]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        foreach {id body ago} {m3 c 60 m2 b 120} {
            $::_client conn feed [j message -type chat -from alice@example.com/phone -id $id {
                j replace -ns urn:xmpp:message-correct:0 -id m1
                j delay -ns urn:xmpp:delay -stamp [msg_stamp_ago $ago]
                j body -body $body
            }]
        }
        list [dict get [lindex [msg_store_latest alice@example.com] 0] content body] \
            [lmap r [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]] {
                dict get $r body
            }]
    } -result {b {a c b}}

# A correction can come twice: the server replays it to the peer when our
# stream dies before its <a/> and the resume does not come in time (the fresh
# session sends everything unacknowledged again), and our own comes back to
# us from our archive after a reconnect, or as a carbon. It was applied
# again each time, a second "edit" with the same words in the message's
# history (2026-11-02, a send on a bad link: test_flaky_send.tcl).
test message-revisions-a-correction-twice-is-one-edit \
    {the same correction delivered twice, the second copy with a stanza-id and stamp of its own, keeps one edit} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j delay -ns urn:xmpp:delay -stamp [msg_stamp_ago 300]
            j body -body "helo"
        }]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        foreach {sid ago} {s2a 200 s2b 100} {
            $::_client conn feed [j message -type chat -from alice@example.com/phone -id m2 {
                j origin-id -ns urn:xmpp:sid:0 -id m2
                j stanza-id -ns urn:xmpp:sid:0 -by user@test.example.com -id $sid
                j replace -ns urn:xmpp:message-correct:0 -id m1
                j delay -ns urn:xmpp:delay -stamp [msg_stamp_ago $ago]
                j body -body "hello"
            }]
        }
        list [dict get [lindex [msg_store_latest alice@example.com] 0] content body] \
            [lmap r [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]] {
                list [dict get $r kind] [dict get $r body]
            }]
    } -result {hello {{original helo} {edit hello}}}

test message-revisions-own-correction-echoed-is-one-edit \
    {our own correction coming back (a carbon of it, as our archive brings it after a reconnect) keeps the one edit it made here} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "helo"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        set target [dict get [lindex [msg_store_latest alice@example.com] 0] own_id]
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "hello"
        set corr [lindex [$::_client conn get_written] end]
        set cid [xsearch $corr -get @id]
        $::_client conn feed [j message -type chat -from $::acc {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id $cid -from $::acc/other -to alice@example.com {
                        j origin-id -ns urn:xmpp:sid:0 -id $cid
                        j replace -ns urn:xmpp:message-correct:0 -id $target
                        j body -body "hello"
                    }
                }
            }
        }]
        list [dict get [lindex [msg_store_latest alice@example.com] 0] content body] \
            [lmap r [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]] {
                list [dict get $r kind] [dict get $r body]
            }]
    } -result {hello {{original helo} {edit hello}}}

test message-history-on-by-default \
    {with preserve_history unset the switch reads on, and so does any value but 0} \
    {*}$msg_common -body {
        set ms [list $::_client message messagestore]
        set out [{*}$ms preserving]
        foreach v {1 0 yes} {
            unchecked {tacky setting set -key preserve_history -value $v}
            lappend out [{*}$ms preserving]
        }
        set out
    } -result {1 1 0 1}

test message-history-off-overwrites-and-wipes \
    {preserve_history 0: a correction overwrites, a retraction leaves the tombstone alone, nothing is kept} \
    {*}$msg_common -body {
        tacky setting set -key preserve_history -value 0
        set ts [msg_edit_then_retract]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m retracted] [dict getdef $m content ""] [dict exists $m has_history] \
            [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]]
    } -result {1 {} 0 {}}

test message-history-off-edit-keeps-nothing \
    {preserve_history 0: our own correction replaces the text and keeps no form} \
    {*}$msg_common -body {
        tacky setting set -key preserve_history -value 0
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "helo"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "hello"
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict getdef [dict getdef $m content {}] body ""] [dict exists $m has_history] \
            [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]]
    } -result {hello 0 {}}

test message-history-turned-off-purges \
    {turning preserve_history off deletes every kept form and archived row; the row no longer has a history} \
    {*}$msg_common -body {
        set ts [msg_edit_then_retract]
        msg_store [list [msg_msg timestamp 7100000 chat_jid bob@example.com from_jid bob@example.com body gone]]
        tacky message clear_history -acc $acc -chat bob@example.com
        set before [list [llength [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]]] \
            [llength [$::_client message messagestore archived]]]
        tacky setting set -key preserve_history -value 0
        set m [lindex [msg_store_latest alice@example.com] 0]
        list $before [dict exists $m has_history] \
            [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]] \
            [$::_client message messagestore archived]
    } -result {{3 1} 0 {} {}}

test message-history-turned-off-purges-every-account \
    {turning preserve_history off purges the kept history of every loaded account's store} \
    {*}$msg_common -body {
        set ts [msg_edit_then_retract]
        tacky account add -acc bob@test.example.com
        set c2 [tacky client bob@test.example.com]
        set ms2 [list $c2 message messagestore]
        {*}$ms2 store [list [msg_msg timestamp 8100000 body one]]
        {*}$ms2 applyEditAt alice@example.com 8100000 two "" 8200000 {encryption "" sender_fp ""}
        {*}$ms2 store [list [msg_msg timestamp 8300000 chat_jid bob@example.com from_jid bob@example.com]]
        {*}$ms2 clearChat bob@example.com
        set before [list [llength [{*}$ms2 revisions alice@example.com 8100000]] [llength [{*}$ms2 archived]]]
        tacky setting set -key preserve_history -value 0
        list $before [llength [{*}$ms2 revisions alice@example.com 8100000]] [llength [{*}$ms2 archived]] \
            [llength [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]]]
    } -result {{2 1} 0 0 0}

test message-history-swept-as-a-client-starts \
    {a client started while preserve_history is off (turned off with no client there to purge) sweeps its account's kept history once every module is in} \
    {*}[tacky_env -mock conn -account $acc -extra-cleanup {catch {::_ph2 destroy}}] -body {
        set ts [msg_edit_then_retract]
        tacky message clear_history -acc $acc -chat alice@example.com
        # Off, written straight to the store so no client purges.
        [tacky storage store] commit [list \
            [::tacky::core::storage::op_app_put setting preserve_history 0]]
        set ms [list $::_client message messagestore]
        set before [list [llength [{*}$ms revisions alice@example.com $ts]] [llength [{*}$ms archived]]]
        tacky_client ::_ph2 -store [$::_client store] \
            -host test.example.com -port 5222 -username user -password pass -resource res \
            -data-dir [$::_client cget -data-dir] -cache-dir [$::_client cget -cache-dir] \
            -owner [$::_client cget -owner]
        set built [list [llength [{*}$ms revisions alice@example.com $ts]] [llength [{*}$ms archived]]]
        update idletasks
        list $before $built [llength [{*}$ms revisions alice@example.com $ts]] [llength [{*}$ms archived]]
    } -result {{3 1} {3 1} 0 0}

test message-history-on-off-on \
    {kept while on, purged when turned off, and kept again from the moment it is back on} \
    {*}$msg_common -body {
        set ts [msg_edit_then_retract]
        set a [llength [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]]]
        tacky setting set -key preserve_history -value 0
        set b [llength [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]]]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id n1 {
            j origin-id -ns urn:xmpp:sid:0 -id n1
            j body -body "one"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id n2 {
            j replace -ns urn:xmpp:message-correct:0 -id n1
            j body -body "two"
        }]
        tacky setting set -key preserve_history -value 1
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id n3 {
            j replace -ns urn:xmpp:message-correct:0 -id n1
            j body -body "three"
        }]
        set ts2 [dict get [lindex [msg_store_latest alice@example.com] end] timestamp]
        list $a $b [lmap r [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts2]] {
            list [dict get $r kind] [dict get $r body]
        }] [llength [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]]]
    } -result {3 0 {{edit two} {edit three}} 0}

test message-revisions-survive-a-new-store-object \
    {a messagestore built over the account's store sweeps nothing itself: the sweep is the message module's} \
    {*}$msg_common -body {
        set ts [msg_edit_then_retract]
        set other [tacky_messagestore %AUTO% -store [$::_client message messagestore cget -store] \
            -account [$::_client message messagestore cget -account] -client $::_client]
        set n [llength [$other revisions alice@example.com $ts]]
        $other destroy
        set n
    } -result {3}

test message-clearhistory-off-deletes \
    {preserve_history 0: clear_history deletes the chat's rows and their revisions, archiving nothing} \
    {*}$msg_common -body {
        set ts [msg_edit_then_retract]
        tacky setting set -key preserve_history -value 0
        msg_store [list [msg_msg timestamp 7100000 body more]]
        set n [tacky message clear_history -acc $acc -chat alice@example.com]
        list $n [$::_client message messagestore count alice@example.com] \
            [$::_client message messagestore archived] \
            [$::_client message messagestore revisions alice@example.com $ts]
    } -result {2 0 {} {}}

test message-revisions-stay-through-clear-history \
    {clearing a chat's history archives its rows and keeps their kept forms} \
    {*}$msg_common -body {
        set ts [msg_edit_then_retract]
        tacky message clear_history -acc $acc -chat alice@example.com
        list [$::_client message messagestore count alice@example.com] \
            [lmap r [$::_client message messagestore archived alice@example.com] {
                list [expr {[dict get $r timestamp] == $ts}] [dict get $r retracted]
            }] \
            [llength [$::_client message messagestore revisions alice@example.com $ts]]
    } -result {0 {{1 1}} 3}

test message-revisions-own-retract \
    {our own retraction keeps what we said, and the row stays as retracted} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "oops"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message retract -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [llength [msg_store_latest alice@example.com]] [dict get $m retracted] [dict get $m has_history] \
            [lmap r [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]] {
                list [dict get $r kind] [dict get $r body]
            }]
    } -result {1 1 1 {{original oops} {retract {}}}}

test message-revisions-pending-retraction \
    {a retraction that came before its message keeps the message's text once it lands} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id r1 {
            j retract -ns urn:xmpp:message-retract:1 -id m1
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j body -body "secret"
        }]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m retracted] \
            [lmap r [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com [dict get $m timestamp]]] {
                list [dict get $r kind] [dict get $r body]
            }]
    } -result {1 {{original secret} {retract {}}}}

test message-incoming-no-store-hints-are-the-servers \
    {a message the sender marked no-store or no-permanent-store is kept in local history: the hints are for the servers on its path} \
    {*}$msg_common -body {
        foreach {id hint} {n1 no-store n2 no-permanent-store} {
            $::_client conn feed [j message -type chat -id $id -from alice@example.com/phone {
                j body -body "kept $hint"
                j $hint -ns urn:xmpp:hints
            }]
        }
        lmap m [msg_store_latest alice@example.com] { dict get $m content body }
    } -result {{kept no-store} {kept no-permanent-store}}

test message-incoming-otr-whitespace-tag-is-cut \
    {M14: OTR's whitespace tag ending a plaintext body (base and version tags) is not kept in the row; a body where the spaces and tabs are no tag is kept as it came} \
    {*}$msg_common -body {
        set base " \t  \t\t\t\t \t \t \t  "
        set tagged "hello$base  \t\t  \t\t  \t\t  \t "
        set loose "a$base and more"
        foreach {id b} [list w1 $tagged w2 $loose] {
            $::_client conn feed [j message -type chat -id $id -from alice@example.com/phone {
                j body -body $b
            }]
        }
        lmap m [msg_store_latest alice@example.com] { expr {[dict get $m content body] eq "hello" ? "hello" : [string length [dict get $m content body]]} }
    } -result [list hello [string length "a \t  \t\t\t\t \t \t \t   and more"]]

test message-edit-and-retract-refuse-a-peer-row \
    {edit and retract of a message the peer wrote send nothing and leave the row as it was; the retract says why} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id p1 {
            j origin-id -ns urn:xmpp:sid:0 -id p1
            j body -body "theirs"
        }]
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        $::_client conn clear
        set ee [catch {tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "rewritten"} eerr eopts]
        set e [catch {tacky message retract -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]} err]
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [msg_written_messages] [dict get $m content body] [dict get $m edited] [dict get $m retracted] $e $err \
            $ee $eerr [dict get $eopts -errorcode]
    } -result {0 theirs 0 0 1 {Not our message: only its author retracts it} 1 {Not our message: only its author edits it} {TACKY_MESSAGE EDIT NOT_OURS}}

test message-edit-of-no-message-says-so \
    {an edit naming an id no message has is an error and sends nothing} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "helo"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        $::_client conn clear
        set e [catch {$::_client message edit -chat alice@example.com -id no-such-row -body x} err opts]
        list $e $err [msg_written_messages]
    } -result {1 {no message no-such-row in alice@example.com} 0}

# A correction refused after it went (an error naming the correction's id:
# the peer's server, a gateway that cannot apply it) puts our row back as it
# was before it, told as <Edited> and <EditRefused>; it stays in the
# revisions with the form put back after it (preserve_history).
proc msg_refuse_edit {cid {from alice@example.com} {text ""}} {
    $::_client conn feed [j message -type error -id $cid -from $from {
        j error -type cancel {
            j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            if {$text ne ""} { j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text }
        }
    }]
}

test message-edit-refused-rolls-back \
    {a bounce of our correction puts the old text back, with <Edited> and <EditRefused>, keeps the refused form in the history, fails nothing} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "helo"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "hello"
        set cid [xsearch [lindex [$::_client conn get_written] end] -get @id]
        set ::ev {}
        tacky listen message <Edited> {apply {{ev} { lappend ::ev Edited [dict get [dict get $ev -message] content body] }}}
        tacky listen message <EditRefused> {apply {{ev} {
            lappend ::ev EditRefused [expr {[dict get $ev -timestamp] == $::_ts}] \
                [expr {[dict get $ev -id] ne ""}] [dict get $ev -condition] [dict get $ev -error]
        }}}
        set ::_ts $ts
        msg_refuse_edit $cid alice@example.com "No such message"
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m content body] [dict get $m edited] [dict get $m server_status] $::ev \
            [lmap r [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]] {
                list [dict get $r kind] [dict get $r body]
            }]
    } -result {helo 0 pending {Edited helo EditRefused 1 1 item-not-found {No such message}} {{original helo} {edit hello} {edit helo}}}

test message-edit-refused-after-a-newer-one-keeps-it \
    {a bounce of an older correction leaves a newer correction of ours alone} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "a"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "b"
        set cid [xsearch [lindex [$::_client conn get_written] end] -get @id]
        after 2
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "c"
        set ::ev 0
        tacky listen message <EditRefused> {apply {{ev} { incr ::ev }}}
        msg_refuse_edit $cid
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m content body] [dict get $m edited] $::ev
    } -result {c 1 0}

test message-edit-refused-twice-edited-goes-back-to-the-first-edit \
    {a bounce of the second correction puts back the first one, still marked edited} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "a"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "b"
        # The server has the first one.
        {*}[$::_client conn cget -onacked] [lrange [$::_client conn get_written] end end]
        after 2
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "c"
        set cid [xsearch [lindex [$::_client conn get_written] end] -get @id]
        msg_refuse_edit $cid
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m content body] [dict get $m edited]
    } -result {b 1}

test message-edit-refused-by-another-chat-or-unnamed-changes-nothing \
    {an error from another JID with the correction's id, or one naming no correction, rolls nothing back} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "helo"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "hello"
        set cid [xsearch [lindex [$::_client conn get_written] end] -get @id]
        msg_refuse_edit $cid mallory@example.com
        msg_refuse_edit not-$cid
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m content body] [dict get $m edited]
    } -result {hello 1}

test message-edit-refused-history-off-keeps-nothing \
    {with preserve_history off a refused correction puts the text back and keeps no revision} \
    {*}$msg_common -body {
        tacky setting set -key preserve_history -value 0
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "helo"
        set ts [dict get [lindex [msg_store_latest alice@example.com] 0] timestamp]
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts] -body "hello"
        set cid [xsearch [lindex [$::_client conn get_written] end] -get @id]
        msg_refuse_edit $cid
        set m [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $m content body] [dict get $m edited] \
            [llength [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]]]
    } -result {helo 0 0}

# Helper: store an incoming room message and return its timestamp. Enters via
# ingestLive, the same door the MUC module uses for groupchat.
proc msg_feed_room {{id srv1}} {
    $::_client message ingestLive room@conf.example.com?join \
        [j message -type groupchat -from room@conf.example.com/bob {
            j body -body "spam"
            j stanza-id -ns urn:xmpp:sid:0 -id $id -by room@conf.example.com
        }]
    dict get [lindex [msg_store_latest room@conf.example.com?join] 0] timestamp
}

# Helper: reply to the last written IQ with an error condition.
proc msg_fail_last_iq {condition} {
    set req [lindex [$::_client conn get_written] end]
    $::_client iq feed [j iq -type error -id [xsearch $req -get @id] \
        -from room@conf.example.com {
        j error -type auth {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }]
}

test message-moderate-sends-request {moderate asks the room to retract by stanza-id} \
    {*}$msg_common -body {
        set ts [msg_feed_room srv1]
        tacky message moderate -acc $acc -chat room@conf.example.com?join \
            -id [row_id $acc room@conf.example.com?join $ts] -reason spam
        set req [lindex [$::_client conn get_written] end]
        list [xsearch $req moderate -ns urn:xmpp:message-moderate:1 -get @id] \
             [xsearch $req moderate reason -get body]
    } -result {srv1 spam}

test message-moderate-error-maps-condition \
    {a rejected moderation request reports friendly text} \
    {*}$msg_common -body {
        set ts [msg_feed_room srv1]
        set got ""
        tacky message moderate -acc $acc -chat room@conf.example.com?join \
            -id [row_id $acc room@conf.example.com?join $ts] -onerror [list apply {{msg} { set ::got $msg }}]
        msg_fail_last_iq forbidden
        set got
    } -result {You do not have permission to delete messages in this room}

test message-moderate-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a rejected moderation is an error <MethodError> naming the method and the account, never silence} \
    {*}$msg_common -body {
        set ts [msg_feed_room srv1]
        set ::got NONE
        set me [method_errors {
            tacky message moderate -acc $acc -chat room@conf.example.com?join \
                -id [row_id $acc room@conf.example.com?join $ts] -command [list apply {{r} { set ::got $r }}]
            msg_fail_last_iq forbidden
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] [dict get $e -message]
    } -result [list NONE 1 message moderate $acc {You do not have permission to delete messages in this room}]

test message-moderate-error-unknown-condition {an unmapped condition still reports} \
    {*}$msg_common -body {
        set ts [msg_feed_room srv1]
        set got ""
        tacky message moderate -acc $acc -chat room@conf.example.com?join \
            -id [row_id $acc room@conf.example.com?join $ts] -onerror [list apply {{msg} { set ::got $msg }}]
        msg_fail_last_iq service-unavailable
        set got
    } -result {The message could not be deleted}

test message-moderate-rejection-leaves-message-intact \
    {a rejected moderation request does not tombstone the message} \
    {*}$msg_common -body {
        set ts [msg_feed_room srv1]
        tacky message moderate -acc $acc -chat room@conf.example.com?join \
            -id [row_id $acc room@conf.example.com?join $ts] -onerror [list apply {{msg} {}}]
        msg_fail_last_iq forbidden
        dict get [lindex [msg_store_latest room@conf.example.com?join] 0] retracted
    } -result {0}

test message-moderate-success-is-silent {a successful moderation request does not report an error} \
    {*}$msg_common -body {
        set ts [msg_feed_room srv1]
        set got none
        tacky message moderate -acc $acc -chat room@conf.example.com?join \
            -id [row_id $acc room@conf.example.com?join $ts] -onerror [list apply {{msg} { set ::got $msg }}]
        set req [lindex [$::_client conn get_written] end]
        $::_client iq feed [j iq -type result -id [xsearch $req -get @id] \
            -from room@conf.example.com]
        set got
    } -result {none}

# Helper: run `message moderate` the way the wire does (tacky_call on the
# backend, a token's -command and -onerror), recording every reply in
# ::replies.
proc msg_moderate_call {args} {
    set ::replies {}
    tacky_call [tacky_backend] message moderate -acc $::acc {*}$args \
        -command [list apply {{r} { lappend ::replies [list result $r] }}] \
        -onerror [list apply {{r} { lappend ::replies [list error $r] }}]
}

test message-moderate-answers-once-when-the-room-accepts \
    {moderate answers its caller once, with success, only when the room's IQ result arrives} \
    {*}$msg_common -body {
        set ts [msg_feed_room srv1]
        msg_moderate_call -chat room@conf.example.com?join -id [row_id $::acc room@conf.example.com?join $ts]
        set before $::replies
        set req [lindex [$::_client conn get_written] end]
        $::_client iq feed [j iq -type result -id [xsearch $req -get @id] \
            -from room@conf.example.com]
        list $before $::replies
    } -result {{} {{result {}}}}

test message-moderate-answers-once-when-the-room-refuses \
    {a moderation the room rejects answers its caller once, with the error} \
    {*}$msg_common -body {
        set ts [msg_feed_room srv1]
        msg_moderate_call -chat room@conf.example.com?join -id [row_id $::acc room@conf.example.com?join $ts]
        msg_fail_last_iq forbidden
        set ::replies
    } -result {{error {You do not have permission to delete messages in this room}}}

test message-moderate-of-no-message-is-one-error \
    {moderating an id no message has answers one error and asks the room nothing} \
    {*}$msg_common -body {
        msg_feed_room srv1
        $::_client conn clear
        msg_moderate_call -chat room@conf.example.com?join -id no-such-row
        list [llength $::replies] [lindex $::replies 0 0] \
            [llength [$::_client conn get_written]]
    } -result {1 error 0}

# Search

# Helper: call search and collect the result via -command
proc msg_search {args} {
    set ::_msg_search_result {}
    tacky message search -acc $::acc {*}$args \
        -command [list apply {{result} { set ::_msg_search_result $result }}]
    set ::_msg_search_result
}

test message-search-unscoped-covers-every-chat {omitting -chat searches the whole account} \
    {*}$msg_common -body {
        msg_store [list [msg_msg chat_jid alice@example.com timestamp 100 body needle]]
        msg_store [list [msg_msg chat_jid bob@example.com timestamp 200 body needle]]
        lmap m [dict get [msg_search -query needle] messages] {
            dict get $m chat_jid
        }
    } -result {bob@example.com alice@example.com}

test message-search-unscoped-cursor-carries-the-chat {an account-wide cursor names the chat it stopped in} \
    {*}$msg_common -body {
        msg_store [list [msg_msg chat_jid bob@example.com timestamp 200 body needle]]
        set r [msg_search -query needle]
        list [dict get $r last] [dict get $r last_chat_jid]
    } -result {200 bob@example.com}

test message-search-scoped-cursor-stays-a-timestamp {naming a chat leaves the chat half of the cursor empty} \
    {*}$msg_common -body {
        msg_store [list [msg_msg chat_jid bob@example.com timestamp 200 body needle]]
        set r [msg_search -chat bob@example.com -query needle]
        list [dict get $r last] [dict get $r last_chat_jid] [dict get $r last_id]
    } -result {200 {} {}}

test message-search-unscoped-pages-without-dropping-a-tie {feeding both cursor halves back resumes mid-tie} \
    {*}$msg_common -body {
        msg_store [list [msg_msg chat_jid alice@example.com timestamp 200 body needle]]
        msg_store [list [msg_msg chat_jid bob@example.com timestamp 200 body needle]]
        set first [msg_search -query needle -limit 1]
        set rest [msg_search -query needle \
            -before [dict get $first last] \
            -before_chat_jid [dict get $first last_chat_jid]]
        list [lmap m [dict get $first messages] {dict get $m chat_jid}] \
             [lmap m [dict get $rest messages] {dict get $m chat_jid}]
    } -result {bob@example.com alice@example.com}

test message-search-unscoped-refuses-a-remote-source {MAM queries one archive, so an unscoped remote search is an error} \
    {*}$msg_common -body {
        set got none
        tacky message search -acc $acc -query needle -source both \
            -command [list apply {{r} {}}] \
            -onerror [list apply {{msg} { set ::got $msg }}]
        set got
    } -result {search: -source "both" needs a -chat}

# Search: cursors that belong to another search shape

# Helper: run a search expected to be refused, returning the error message
proc msg_search_refused {args} {
    set ::_msg_search_error none
    tacky message search -acc $::acc -query needle {*}$args \
        -command [list apply {{r} {}}] \
        -onerror [list apply {{msg} { set ::_msg_search_error $msg }}]
    set ::_msg_search_error
}

test message-search-refuses-an-archive-cursor-locally {an RSM id can't page the store, where it would match every row} \
    {*}$msg_common -body {
        msg_search_refused -chat alice@example.com -source local \
            -before_id archive-uuid-42
    } -result {search: -before_id needs -source "remote"}

test message-search-refuses-a-store-cursor-remotely {a timestamp can't page the archive} \
    {*}$msg_common -body {
        msg_search_refused -chat alice@example.com -source remote -before 200
    } -result {search: -source "remote" pages with -before_id}

test message-search-refuses-a-non-timestamp-before {anything but a timestamp is refused} \
    {*}$msg_common -body {
        msg_search_refused -chat alice@example.com -before archive-uuid-42
    } -result {search: -before is a timestamp, got "archive-uuid-42"}

test message-search-refuses-a-chat-half-when-scoped {the tie-break half belongs to an account-wide search} \
    {*}$msg_common -body {
        msg_search_refused -chat alice@example.com -before 200 \
            -before_chat_jid alice@example.com
    } -result {search: -before_chat_jid belongs to a search with no -chat}

test message-search-refuses-half-an-account-wide-cursor {an account-wide cursor is both halves or neither} \
    {*}$msg_common -body {
        msg_search_refused -before 200
    } -result {search: an account-wide cursor is -before and -before_chat_jid together}

# -- Error stanzas are never content ------------------------------------------
#
# A type=error stanza reports a failed delivery and echoes the original back.
# Classify must refuse all of it, and above the reaction/edit branches: those
# patch a message already stored, so an echoed payload reaching them rewrites
# someone else's message instead of adding one.

test message-error-verdict-drop {an error stanza's echoed body is not stored} \
    {*}$msg_common \
    -body {
        set node [j message -type error -from alice@example.com/phone {
            j body -body "echoed back"
        }]
        dict get [$::_client message Classify \
            alice@example.com $node 1000 {{} {} {}}] verdict
    } -result drop

test message-error-reactions-drop {an error echoing <reactions> patches nothing} \
    {*}$msg_common \
    -body {
        set node [j message -type error -from alice@example.com/phone {
            j reactions -ns urn:xmpp:reactions:0 -id target-1 {
                j reaction -body "ok"
            }
        }]
        dict get [$::_client message Classify \
            alice@example.com $node 1000 {{} {} {}}] verdict
    } -result drop

test message-error-replace-drop {an error echoing <replace> edits nothing} \
    {*}$msg_common \
    -body {
        set node [j message -type error -from alice@example.com/phone {
            j replace -ns urn:xmpp:message-correct:0 -id target-1
            j body -body "edited"
        }]
        dict get [$::_client message Classify \
            alice@example.com $node 1000 {{} {} {}}] verdict
    } -result drop

test message-error-mam-wrapped-drop {an error nested in a MAM result is not content} \
    {*}$msg_common \
    -body {
        set rn [mam_result id sid9 from room@muc.example.com/alice type error \
                    body "echoed back" stamp 2024-06-15T12:30:00Z]
        dict get [$::_client message ParseResultNode \
            $rn room@muc.example.com?join] verdict
    } -result drop

test message-carbon-reply-resolves \
    {a reply carbon-copied from another device resolves reply_body/reply_to_ts against its target} \
    {*}$msg_common \
    -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn feed [j message -type chat -from $::acc {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id 1788479977524793 \
                        -from "$::acc/Example Desktop.10d63b5f" \
                        -to alice@example.com {
                        j body -body "original text"
                    }
                }
            }
        }]
        $::_client conn feed [j message -type chat -from $::acc {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id 79a0c2cb-7f2d-4d8f-b34f-f6c02baa37b3 \
                        -from "$::acc/Example Desktop.10d63b5f" \
                        -to alice@example.com {
                        j reply -ns urn:xmpp:reply:0 \
                            -to "$::acc/Example Desktop.10d63b5f" \
                            -id 1788479977524793
                        j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 {
                            j body -start 0 -end 16
                        }
                        j body -body "> original text\nreply text"
                    }
                }
            }
        }]
        set reply [lindex [msg_store_latest alice@example.com] 1]
        list [dict get $reply reply_id] \
            [dict get $reply reply_body] \
            [expr {[dict get $reply reply_to_ts] ne ""}]
    } -result {1788479977524793 {original text} 1}

# A build with no ratchet cannot clear an OMEMO row's parking: warming needs
# the extension it does not have, so `pending` means "for ever, in silence".
# Failed instead -- and not downgraded, which is the other half of the rule
# that message-retrysend-missing-stamp-no-downgrade pins: a row stamped omemo
# never goes out in clear, whatever the reason it cannot be encrypted.
test message-retrysend-omemo-without-extension \
    {a stored-encrypted row fails rather than parking for ever or going in clear} \
    {*}$msg_common \
    -body {
        # Inside the body, not -setup: $msg_common brings its own -setup and
        # the later one would replace it, leaving no client to test against.
        rename ::xmpp::client::omemo::extension_present ::xmpp::client::omemo::extension_present.real
        proc ::xmpp::client::omemo::extension_present {} { return 0 }
        try {
            msg_store [list [msg_msg chat_jid alice@example.com body "secret" \
                from_jid $acc own_id oid-noext server_status pending \
                encryption omemo]]
            set before [llength [$::_client conn get_written]]
            $::_client message RetrySend [dict create \
                chat_jid alice@example.com body "secret" own_id oid-noext \
                encryption omemo]
            set r [msg_row {own_id oid-noext}]
            list status [dict get $r server_status] why [dict get $r fail_reason] \
                enc [dict get $r encryption] \
                wrote [expr {[llength [$::_client conn get_written]] > $before}]
        } finally {
            rename ::xmpp::client::omemo::extension_present {}
            rename ::xmpp::client::omemo::extension_present.real ::xmpp::client::omemo::extension_present
        }
    } -result {status failed why encrypt enc omemo wrote 0}

# =============================================================================
# A bounced message: the error stanza the server echoes marks our row failed
# with its condition, which is how the stranger rule shows.
# =============================================================================

test message-bounce-marks-failed-with-condition \
    {an error echo of our message flips the row to failed with the stanza's condition and keeps its text} \
    {*}$msg_common \
    -body {
        set ::st {}
        tacky listen message <Status> {apply {{ev} { lappend ::st [dict get $ev -server_status] [dict get $ev -fail_reason] [dict getdef $ev -error -] }}}
        # A bound, ready session, or the send waits for one instead of going out.
        $::_client conn configure -bound-jid user@example.com/res
        $::_client conn fire_ready 0
        # In clear: an OMEMO chat parks the send until the peer's keys arrive.
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn clear
        $::_client message send -chat alice@example.com -body "tere"
        update
        set id ""
        foreach st [$::_client conn get_written] {
            if {[dict exists $st tag] && [dict get $st tag] eq "message"} { set id [xsearch $st -get @id] }
        }
        $::_client conn feed [j message -type error -id $id -from alice@example.com -to user@example.com/res {
            j body -body "tere"
            j error -type cancel {
                j policy-violation -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Messages from strangers are rejected"
            }
        }]
        update idletasks
        set row [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] end]
        # The server's own words are kept with the condition (since 1.1).
        list [expr {$id ne ""}] [dict get $row server_status] [dict get $row fail_reason] \
            [dict getdef $row error -] [lrange $::st end-2 end]
    } -result {1 failed policy-violation {Messages from strangers are rejected} {failed policy-violation {Messages from strangers are rejected}}}

test message-bounce-after-the-server-ack-still-fails-the-send \
    {a bounce from the peer's side fails a message our server already acked, and stores nothing of its own} \
    {*}$msg_common \
    -body {
        set ::st {}
        tacky listen message <Status> {apply {{ev} { lappend ::st [dict get $ev -server_status] [dict get $ev -fail_reason] }}}
        msg_store [list [msg_msg chat_jid alice@example.com body "hi" \
            from_jid $acc own_id oid-b server_status "" timestamp [clock microseconds]]]
        $::_client conn feed [j message -type error \
                -from alice@example.com -to $acc -id oid-b {
            j body -body "hi"
            j error -type cancel {
                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        set r [msg_row {own_id oid-b}]
        list [dict get $r server_status] [dict get $r fail_reason] \
            [$::_client message messagestore count alice@example.com] $::st
    } -result {failed service-unavailable 1 {failed service-unavailable}}

test message-late-bounce-of-an-old-acked-send-changes-nothing \
    {a bounce naming a message of ours acked long ago leaves the row delivered and tells no status} \
    {*}$msg_common \
    -body {
        set ::st {}
        tacky listen message <Status> {apply {{ev} { lappend ::st [dict get $ev -server_status] }}}
        msg_store [list [msg_msg chat_jid alice@example.com body "hi" \
            from_jid $acc own_id oid-old server_status "" \
            timestamp [expr {[clock microseconds] - 3600 * 1000000}]]]
        $::_client conn feed [j message -type error \
                -from alice@example.com -to $acc -id oid-old {
            j error -type cancel {
                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        list [dict get [msg_row {own_id oid-old}] server_status] $::st
    } -result {{} {}}

# PA1 #13 of the r14 audit: a bounce from our own JID is a bounce too.
test message-bounce-from-our-own-jid-fails-a-note-to-self \
    {an error echo from our own bare JID fails the note to self it names, with its condition} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid $acc body "note" \
            from_jid $acc own_id oid-self server_status pending timestamp [clock microseconds]]]
        $::_client conn feed [j message -type error -from $acc -to $acc/res -id oid-self {
            j body -body "note"
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        set r [msg_row {own_id oid-self}]
        list [dict get $r server_status] [dict get $r fail_reason] \
            [$::_client message messagestore count $acc]
    } -result {failed not-acceptable 1}

test message-bounce-with-no-from-fails-the-one-send-of-ours-under-its-id \
    {an error with no from (our server's) fails the pending send of ours with that id in whatever chat it is; an id of no send of ours fails nothing} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "hi" \
            from_jid $acc own_id oid-nf server_status pending timestamp [clock microseconds]]]
        msg_store [list [msg_msg chat_jid bob@example.com body "yo" \
            from_jid $acc own_id oid-other server_status pending timestamp [expr {[clock microseconds] + 1}]]]
        foreach id {oid-nf oid-unknown} {
            $::_client conn feed [j message -type error -to $acc/res -id $id {
                j error -type cancel {
                    j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                }
            }]
        }
        update idletasks
        list [dict get [msg_row {own_id oid-nf}] server_status] \
            [dict get [msg_row {own_id oid-other}] server_status] \
            [$::_client message messagestore count alice@example.com message] \
            [$::_client message messagestore count $acc message]
    } -result {failed pending 1 0}

# libtacky #20: a bounce of a message the peer still got. The receipt or
# marker that names the row clears its failure; a read walk passes a row
# that never left; a bounce after the peer's receipt fails nothing.
proc bounce_oid {oid} {
    $::_client conn feed [j message -type error -from alice@example.com -to $::acc -id $oid {
        j error -type wait {
            j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }]
    update idletasks
}

test message-a-receipt-after-a-bounce-clears-the-failure \
    {a receipt naming a bounced row of ours clears its failure back to acked and tells it in the <Status>} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "hi" \
            from_jid $acc own_id oid-rb server_status "" timestamp [clock microseconds]]]
        bounce_oid oid-rb
        set failed [dict get [msg_row {own_id oid-rb}] server_status]
        set ::st {}
        tacky listen message <Status> {apply {{ev} {
            lappend ::st [dict getdef $ev -server_status -] [dict getdef $ev -fail_reason -] \
                [dict get $ev -remote_status]
        }}}
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j received -ns urn:xmpp:receipts -id oid-rb
        }]
        set r [msg_row {own_id oid-rb}]
        list $failed [dict get $r server_status] [dict get $r fail_reason] \
            [dict get $r remote_status] $::st
    } -result {failed {} {} delivered {{} {} delivered}}

test message-a-read-marker-after-a-bounce-clears-the-named-row-only \
    {a displayed marker naming a bounced row clears it and marks it read; an earlier row that failed to encrypt stays failed and unread} \
    {*}$msg_common \
    -body {
        set now [clock microseconds]
        msg_store [list [msg_msg chat_jid alice@example.com body "never left" \
                from_jid $acc own_id oid-enc server_status failed fail_reason encrypt \
                timestamp [expr {$now - 2000}]] \
            [msg_msg chat_jid alice@example.com body "bounced" \
                from_jid $acc own_id oid-rm server_status "" timestamp $now]]
        bounce_oid oid-rm
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j displayed -ns urn:xmpp:chat-markers:0 -id oid-rm
        }]
        set e [msg_row {own_id oid-enc}]
        set r [msg_row {own_id oid-rm}]
        list [dict get $r server_status] [dict get $r remote_status] \
            [dict get $e server_status] [dict get $e fail_reason] [dict get $e remote_status]
    } -result {{} read failed encrypt none}

test message-a-bounce-after-the-peers-receipt-fails-nothing \
    {a bounce naming a row the peer already confirmed leaves it as it was and tells no status} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "hi" \
            from_jid $acc own_id oid-rf server_status "" timestamp [clock microseconds]]]
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j received -ns urn:xmpp:receipts -id oid-rf
        }]
        set ::st {}
        tacky listen message <Status> {apply {{ev} { lappend ::st [dict getdef $ev -server_status -] }}}
        bounce_oid oid-rf
        set r [msg_row {own_id oid-rf}]
        list [dict get $r server_status] [dict get $r remote_status] $::st
    } -result {{} delivered {}}

test message-bounce-of-a-message-not-ours-changes-nothing \
    {an error naming the id of a message we received tells no status and leaves the row} \
    {*}$msg_common \
    -body {
        set ::st {}
        tacky listen message <Status> {apply {{ev} { lappend ::st [dict get $ev -server_status] }}}
        msg_store [list [msg_msg chat_jid alice@example.com body "theirs" \
            origin_id their-id timestamp 2100000]]
        $::_client conn feed [j message -type error \
                -from alice@example.com -to $acc -id their-id {
            j error -type cancel {
                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        list [dict get [msg_row {origin_id their-id}] server_status] $::st
    } -result {{} {}}


# =============================================================================
# Chat states (XEP-0085)
# =============================================================================

set msg_emit_common [tacky_env -mock conn -account $acc -capture-emit 1]

# An event's args without the row's id (Message.id, random), for a result
# that spells the rest out.
proc msg_without_id {ev} { dict remove $ev -id }

proc msg_emitted {module event} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq $module && [lindex $e 1] eq $event} {
            lappend out [dict remove [lrange $e 2 end] -acc]
        }
    }
    return $out
}

# The peer says its client takes chat states (XEP-0085 §5.1).
proc msg_peer_states {jid} {
    $::_client conn feed [j message -type chat -from $jid/phone {
        j active -ns http://jabber.org/protocol/chatstates
    }]
}

test message-chatstate-out {chat_state sends a bodyless typing notice with a no-store hint} \
    {*}$msg_common \
    -body {
        msg_contact alice@example.com
        msg_peer_states alice@example.com
        tacky message chat_state -acc $acc -chat alice@example.com -state composing
        set s [lindex [$::_client conn get_written] end]
        list [xsearch $s -get @type] [xsearch $s -get @to] \
            [llength [xsearch $s composing -ns http://jabber.org/protocol/chatstates]] \
            [llength [xsearch $s no-store -ns urn:xmpp:hints]] [llength [xsearch $s body]]
    } -result {chat alice@example.com 1 1 0}

test message-chatstate-out-only-to-who-sees-our-presence \
    {a typing notice says we are online and at the chat, so like a receipt it goes only to a party that sees our presence: not to a stranger or a contact of subscription to or none, though they said they take chat states} \
    {*}$msg_common \
    -body {
        set out {}
        foreach {jid sub} {stranger@example.com "" idol@example.com to pending@example.com none fan@example.com from} {
            if {$sub ne ""} { msg_contact $jid $sub }
            msg_peer_states $jid
            $::_client conn clear
            tacky message chat_state -acc $acc -chat $jid -state composing
            lappend out [llength [$::_client conn get_written]]
        }
        set out
    } -result {0 0 0 1}

test message-chatstate-receipt-and-marker-carry-an-origin-id \
    {a chat state (1:1 and to a room) and a receipt sent in the clear each carry an origin-id equal to the stanza's id (XEP-0359), as a marker does by the same writer} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_contact alice@example.com
        msg_peer_states alice@example.com
        $::_client conn clear
        tacky message chat_state -acc $acc -chat alice@example.com -state composing
        $::_client conn feed [j message -type chat -id r1 -from alice@example.com/phone {
            j body -body "receipt please"
            j request -ns urn:xmpp:receipts
            j markable -ns urn:xmpp:chat-markers:0
        }]
        msg_muc_join room@muc.example.com me
        tacky message chat_state -acc $acc -chat room@muc.example.com?join -state composing
        set out {}
        foreach st [$::_client conn get_written] {
            if {[xsearch $st body] ne "" || [xsearch $st -get tag] ne "message"} continue
            if {[xsearch $st * -ns http://jabber.org/protocol/chatstates] eq ""
                    && [xsearch $st received] eq ""} continue
            lappend out [expr {[xsearch $st origin-id -ns urn:xmpp:sid:0 -get @id] eq [xsearch $st -get @id]
                && [xsearch $st -get @id] ne ""}]
        }
        set out
    } -result {1 1 1}

test message-chatstate-out-rejects-garbage {chat_state wants one of the five states} \
    {*}$msg_common \
    -body {
        catch {tacky message chat_state -acc $acc -chat alice@example.com -state typing} err
        set err
    } -result {chat_state: unknown state "typing"}

test message-chatstate-out-waits-for-the-peer \
    {no standalone chat state goes to a peer not known to take them, nor to one that answered without them (XEP-0085 §5.1)} \
    {*}$msg_common \
    -body {
        tacky message chat_state -acc $acc -chat alice@example.com -state composing
        set unknown [llength [$::_client conn get_written]]
        msg_peer_states alice@example.com
        $::_client conn feed [j message -type chat -id b1 -from alice@example.com/phone {
            j body -body "my client has no chat states now"
        }]
        $::_client conn clear
        tacky message chat_state -acc $acc -chat alice@example.com -state composing
        list $unknown [llength [$::_client conn get_written]]
    } -result {0 0}

test message-chatstate-out-active-on-a-body-until-the-peer-says-no \
    {a message carries <active/> while support is unknown or known, and not once the peer answered without chat states} \
    {*}$msg_common \
    -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        set first [llength [xsearch [lindex [$::_client conn get_written] end] active \
            -ns http://jabber.org/protocol/chatstates]]
        $::_client conn feed [j message -type chat -id b1 -from alice@example.com/phone {
            j body -body "hello"
        }]
        tacky message send -acc $acc -chat alice@example.com -body "again"
        set second [llength [xsearch [lindex [$::_client conn get_written] end] active \
            -ns http://jabber.org/protocol/chatstates]]
        list $first $second
    } -result {1 0}

test message-chatstate-out-to-a-joined-room \
    {chat_state in a room we are in goes to the room as groupchat, with the no-store hint} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com me
        tacky message chat_state -acc $acc -chat room@muc.example.com?join -state composing
        set s [lindex [$::_client conn get_written] end]
        list [xsearch $s -get @type] [xsearch $s -get @to] \
            [llength [xsearch $s composing -ns http://jabber.org/protocol/chatstates]] \
            [llength [xsearch $s no-store -ns urn:xmpp:hints]]
    } -result {groupchat room@muc.example.com 1 1}

test message-chatstate-in-from-a-room-occupant \
    {an occupant's composing is told with the room chat and its nick; our own echo is not} \
    {*}$msg_emit_common \
    -body {
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@muc.example.com me
        msg_mam_finish [mam_iq_to room@muc.example.com] {}
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j composing -ns http://jabber.org/protocol/chatstates
        }]
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/me {
            j paused -ns http://jabber.org/protocol/chatstates
        }]
        list [msg_emitted message <ChatState>] \
            [$::_client message messagestore count room@muc.example.com?join message]
    } -result {{{-jid room@muc.example.com?join -state composing -nick alice}} 0}

test message-chatstate-gone-not-to-rooms-and-ignored-from-occupants \
    {<gone/> is for one-to-one chats (XEP-0085 §5.5): chat_state gone says nothing to a room we are in, and an occupant's <gone/> is not told} \
    {*}$msg_emit_common \
    -body {
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@muc.example.com me
        msg_mam_finish [mam_iq_to room@muc.example.com] {}
        $::_client conn clear
        tacky message chat_state -acc $acc -chat room@muc.example.com?join -state gone
        set sent [llength [$::_client conn get_written]]
        $::_client conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j gone -ns http://jabber.org/protocol/chatstates
        }]
        list $sent [msg_emitted message <ChatState>]
    } -result {0 {}}

test message-chatstate-out-not-in-rooms {chat_state says nothing to a room we are not in} \
    {*}$msg_common \
    -body {
        set before [llength [$::_client conn get_written]]
        tacky message chat_state -acc $acc -chat room@conf.example.com?join -state composing
        expr {[llength [$::_client conn get_written]] - $before}
    } -result 0

test message-chatstate-out-setting {send_chat_states=0 suppresses it} \
    {*}$msg_common \
    -body {
        [$::_client cget -owner] setting set -key send_chat_states -value 0
        set before [llength [$::_client conn get_written]]
        tacky message chat_state -acc $acc -chat alice@example.com -state composing
        expr {[llength [$::_client conn get_written]] - $before}
    } -result 0

test message-chatstate-in-is-told-not-stored {a peer's composing is an event, and no row} \
    {*}$msg_emit_common \
    -body {
        $::_client conn feed [j message -from alice@example.com/phone -type chat {
            j composing -ns http://jabber.org/protocol/chatstates
        }]
        list [msg_emitted message <ChatState>] [$::_client message messagestore count alice@example.com]
    } -result {{{-jid alice@example.com -state composing}} 0}

# Typing is now or never: a state the server held offline or a room
# replays on join (both with <delay/>), or one that lands while a sync runs,
# is not told (the user: "We need to ignore typing events and chat markers
# during sync too").
test message-chatstate-in-delayed-not-told {a chat state that comes with <delay/> is not told} \
    {*}$msg_emit_common \
    -body {
        $::_client conn feed [j message -from alice@example.com/phone -type chat {
            j composing -ns http://jabber.org/protocol/chatstates
            j delay -ns urn:xmpp:delay -stamp 2024-01-01T00:00:00Z
        }]
        msg_emitted message <ChatState>
    } -result {}

test message-chatstate-in-not-told-during-sync {a chat state is not told while the account's catch-up runs, and is again once it settles} \
    {*}$msg_emit_common \
    -body {
        msg_ready
        $::_client conn feed [j message -from alice@example.com/phone -type chat {
            j composing -ns http://jabber.org/protocol/chatstates
        }]
        set during [msg_emitted message <ChatState>]
        msg_catchup_finish {}
        $::_client conn feed [j message -from alice@example.com/phone -type chat {
            j paused -ns http://jabber.org/protocol/chatstates
        }]
        list $during [msg_emitted message <ChatState>]
    } -result {{} {{-jid alice@example.com -state paused}}}

test message-chatstate-in-beside-a-body {an active state beside a body is told, and the body stored} \
    {*}$msg_emit_common \
    -body {
        $::_client conn feed [j message -from alice@example.com/phone -type chat -id x1 {
            j body -body hello
            j active -ns http://jabber.org/protocol/chatstates
        }]
        list [msg_emitted message <ChatState>] [$::_client message messagestore count alice@example.com message]
    } -result {{{-jid alice@example.com -state active}} 1}

# =============================================================================
# Displayed synchronisation (XEP-0490)
# =============================================================================

test message-mds-published-with-displayed {mark_displayed also publishes the read point to PEP, keyed by the chat and the stanza-id} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 origin_id oid1 server_id sid1]]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        set pubs {}
        foreach s [$::_client conn get_written] {
            if {[xsearch $s pubsub publish -get @node] eq "urn:xmpp:mds:displayed:0"} { lappend pubs $s }
        }
        set p [lindex $pubs 0]
        list [llength $pubs] [xsearch $p pubsub publish item -get @id] \
            [xsearch $p pubsub publish item displayed -ns urn:xmpp:mds:displayed:0 stanza-id -get @id] \
            [xsearch $p pubsub publish item displayed -ns urn:xmpp:mds:displayed:0 stanza-id -get @by] \
            [llength [xsearch $p pubsub publish-options x field]]
    } -result {1 alice@example.com sid1 user@test.example.com 5}

# The MDS publish IQs written so far.
proc mds_publishes {} {
    set pubs {}
    foreach s [$::_client conn get_written] {
        if {[xsearch $s pubsub publish -get @node] eq "urn:xmpp:mds:displayed:0"} { lappend pubs $s }
    }
    return $pubs
}

# The XEP-0199 pings written since the last clear: whom they go to.
proc mds_pings {} {
    set out {}
    foreach s [$::_client conn get_written] {
        if {[llength [xsearch $s ping -ns urn:xmpp:ping]]} { lappend out [xsearch $s -get @to] }
    }
    lsort $out
}

proc mds_answer {p type} {
    $::_client conn feed [j iq -type $type -from $::acc -id [xsearch $p -get @id] {
        if {$type eq "error"} { j error -type cancel { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
    }]
}

test message-mds-a-published-read-pings-our-other-devices {ejabberd and Openfire hold the event of a read point back from an inactive device, and let it out before an iq: once the server took what we read, each other device of ours online is pinged, once for two chats read in one moment, not this one and not another client's; one that has not answered gets no second ping until it does, then one for all read meanwhile; after a refusal, or with no other device online, nobody is} \
    {*}$msg_common \
    -body {
        set old $::tacky_mds::HELD_WAIT_MS
        set ::tacky_mds::HELD_WAIT_MS 20
        $::_client conn configure -bound-jid $acc/res
        $::_client configure -jid $acc/res
        tacky_own_pep_known $::_client
        msg_store [lmap n {1 2 3 4} {
            msg_msg timestamp ${n}100000 origin_id oid$n server_id sid$n
        }]
        msg_store [list [msg_msg chat_jid bob@example.com from_jid bob@example.com timestamp 5100000 origin_id bid1 server_id bsid1]]
        msg_store [list [msg_msg chat_jid bob@example.com from_jid bob@example.com timestamp 6100000 origin_id bid2 server_id bsid2]]
        set read {{chat ts type} {
            $::_client conn clear
            tacky message mark_displayed -acc $::acc -chat $chat -id [row_id $::acc $chat $ts]
            foreach p [mds_publishes] { mds_answer $p $type }
        }}
        set wait {{} { after 60 {set ::mds_waited 1}; vwait ::mds_waited; mds_pings }}
        apply $read alice@example.com 1100000 result
        set alone [apply $wait]
        # The devices online and what their caps say, as presence answers it.
        oo::objdefine $::_client.presence method resources {args} {
            set ours {features {urn:xmpp:mds:displayed:0+notify https://ns.another.im/verify/0}}
            dict create res [dict create client $ours] phone [dict create client $ours] \
                web [dict create client $ours] new {client {}} \
                conv {client {features urn:xmpp:mds:displayed:0+notify}}
        }
        apply $read alice@example.com 2100000 error
        set refused [apply $wait]
        apply $read alice@example.com 3100000 result
        set early [mds_pings]
        tacky message mark_displayed -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com 5100000]
        mds_answer [lindex [mds_publishes] end] result
        set both [apply $wait]
        foreach s [$::_client conn get_written] {
            if {[xsearch $s -get @to] eq "$acc/phone"} { set ping $s }
        }
        apply $read alice@example.com 4100000 result
        set asleep [apply $wait]
        $::_client conn clear
        $::_client conn feed [j iq -type result -from $acc/phone -id [xsearch $ping -get @id]]
        set awake [apply $wait]
        # The phone's ping is unanswered again; its link lost, it is back
        # under the same resource, and web is not.
        $::_client conn feed [j presence -from $acc/phone -type unavailable]
        $::_client conn feed [j presence -from $acc/phone]
        $::_client conn feed [j presence -from alice@example.com/web]
        apply $read bob@example.com 6100000 result
        set back [apply $wait]
        set ::tacky_mds::HELD_WAIT_MS $old
        list $alone $refused $early $both $asleep $awake $back
    } -result {{} {} {} {user@test.example.com/phone user@test.example.com/web} {} user@test.example.com/phone user@test.example.com/phone}

# Quiet while syncing: nothing an archived row would make this client say
# goes out before the sync settles. What the host does is the user's and
# goes at once, its reads included.

# The displayed markers and MDS publishes written so far, as {markers publishes}.
proc msg_displayed_out {} {
    list [msg_written_marker_count displayed urn:xmpp:chat-markers:0] [llength [mds_publishes]]
}

# Two markable messages from alice, the newer the walk's anchor.
proc msg_two_markable {} {
    msg_contact alice@example.com
    msg_store [list \
        [msg_msg timestamp 5000000 origin_id oid1 server_id sid1 raw_xml $::msg_markable_xml] \
        [msg_msg timestamp 5100000 origin_id oid2 server_id sid2 raw_xml $::msg_markable_xml]]
}

test message-quiet-a-read-during-a-sync-goes-at-once \
    {mark_displayed while the account's catch-up runs is the user reading: its marker and its XEP-0490 publish go at once, a second read of the same point publishes nothing again} \
    {*}$msg_common \
    -body {
        msg_two_markable
        msg_ready
        $::_client conn AnswerOwnInfo http://jabber.org/protocol/pubsub#publish-options
        # The node's answer in (a publish waits for it: mds.tcl publishAt).
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq "urn:xmpp:mds:displayed:0"} {
                $::_client conn feed [j iq -type result -id [xsearch $st -get @id] {
                    j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:mds:displayed:0 }
                }]
            }
        }
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        set first [msg_displayed_out]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        set again [msg_displayed_out]
        msg_catchup_finish {}
        list $first $again [msg_displayed_out]
    } -result {{1 1} {2 1} {2 1}}

# The XEP-0231 data asks written to $to so far.
proc msg_bob_asks {to} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $to
                && [xsearch $st data -ns urn:xmpp:bob -get @cid] ne ""} { incr n }
    }
    return $n
}

# The walk's first page, not complete: a share from alice's online phone
# whose thumbnail only its cid names.
proc msg_walk_brings_share {} {
    $::_client conn feed [j presence -from alice@example.com/phone]
    set cid [::tacky::bob::cid "a picture"]
    set r [mam_result_with sid3 2024-01-02T00:00:00Z \
        [j message -from alice@example.com/phone -to user@test.example.com -type chat -id m3 {
            j body -body https://dl.example/GET/pic.png
            j file-sharing -ns urn:xmpp:sfs:0 -disposition inline -id f3 {
                j file -ns urn:xmpp:file:metadata:0 {
                    j media-type -body image/png
                    j name -body pic.png
                    j thumbnail -ns urn:xmpp:thumbs:1 -uri cid:$cid -media-type image/webp
                }
                j sources {
                    j url-data -ns http://jabber.org/protocol/url-data -target https://dl.example/GET/pic.png
                }
            }
        }]]
    dict set r attrs queryid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
    msg_catchup_finish [list $r] false
}

test message-quiet-archived-thumbnail-asked-at-the-settle \
    {a share the walk brings whose thumbnail only its cid names is not asked of its online sender while the walk runs; once it settles it is, once} \
    {*}$msg_common \
    -body {
        msg_two_markable
        msg_ready
        msg_walk_brings_share
        set during [msg_bob_asks alice@example.com/phone]
        msg_mam_finish [msg_last_mam_iq] {}
        list [expr {[msg_row {server_id sid3}] ne ""}] $during [msg_bob_asks alice@example.com/phone]
    } -result {1 0 1}

test message-quiet-archived-thumbnail-held-across-a-drop \
    {a thumbnail held when the link drops mid-walk is asked neither at the drop nor at the next stream's start, but once that stream's walk settles, if its sender is online then} \
    {*}$msg_common \
    -body {
        msg_two_markable
        msg_ready
        msg_walk_brings_share
        $::_client conn fire_disconnect gone
        set atDrop [msg_bob_asks alice@example.com/phone]
        msg_ready
        $::_client conn feed [j presence -from alice@example.com/phone]
        set atReady [msg_bob_asks alice@example.com/phone]
        # The peek (no anchor id on its empty page), then the walk.
        msg_mam_finish [msg_last_mam_iq] {}
        msg_mam_finish [msg_last_mam_iq] {}
        list $atDrop $atReady [msg_bob_asks alice@example.com/phone]
    } -result {0 0 1}

test message-quiet-no-receipt-for-an-archived-row \
    {a message the walk brings that asked for a receipt and markers gets no `received`: only a live one does} \
    {*}$msg_common \
    -body {
        msg_two_markable
        msg_ready
        set r [mam_result_with sid3 2024-01-02T00:00:00Z \
            [j message -from alice@example.com/phone -to user@test.example.com -type chat -id m3 {
                j body -body "asked"
                j request -ns urn:xmpp:receipts
                j markable -ns urn:xmpp:chat-markers:0
            }]]
        dict set r attrs queryid [xsearch [mam_catchup_iq] query -ns urn:xmpp:mam:2 -get @queryid]
        msg_catchup_finish [list $r]
        list [msg_written_marker_count received urn:xmpp:receipts] \
            [msg_written_marker_count received urn:xmpp:chat-markers:0] \
            [expr {[msg_row {server_id sid3}] ne ""}]
    } -result {0 0 1}

test message-mds-published-when-markers-are-off \
    {send_chat_markers=0 stops the marker to the peer, not the read point our own devices sync} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_contact alice@example.com
        [$::_client cget -owner] setting set -key send_chat_markers -value 0
        msg_store [list [msg_msg timestamp 5100000 origin_id oid1 server_id sid1 raw_xml $::msg_markable_xml]]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        list [llength [mds_publishes]] [msg_written_marker_count displayed urn:xmpp:chat-markers:0]
    } -result {1 0}

test message-mds-precondition-not-met-configures-the-node-and-publishes-again \
    {a node configured otherwise is configured to the XEP-0490 options (our fields alone, the form refused as MongooseIM may) and the item published again; refused again after that, as MongooseIM does, it goes out without options} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 origin_id oid1 server_id sid1]]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        set refuse {apply {{iq} {
            $::_client iq feed [j iq -type error -id [xsearch $iq -get @id] {
                j error -type cancel {
                    j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
                }
            }]
        }}}
        {*}$refuse [lindex [mds_publishes] 0]
        set get [lindex [$::_client conn get_written] end]
        $::_client iq feed [j iq -type error -id [xsearch $get -get @id] {
            j error -type cancel { j undefined-condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set conf [lindex [$::_client conn get_written] end]
        set node [xsearch $conf pubsub -ns http://jabber.org/protocol/pubsub#owner configure -get @node]
        set access [xsearch $conf pubsub -ns http://jabber.org/protocol/pubsub#owner configure x \
            field @var pubsub#access_model value -get body]
        $::_client iq feed [j iq -type result -id [xsearch $conf -get @id]]
        set n [llength [mds_publishes]]
        set again [lindex [mds_publishes] end]
        $::_client conn clear
        {*}$refuse $again
        set bare [lindex [mds_publishes] end]
        list [xsearch $get -get @type] $node $access $n [llength [$::_client conn get_written]] \
            [llength [xsearch $bare pubsub publish-options]]
    } -result {get urn:xmpp:mds:displayed:0 whitelist 2 1 0}

test message-mds-not-published-where-pep-has-no-publish-options \
    {a PEP service known not to take publish-options gets no read point, since its default node is public to contacts} \
    {*}$msg_common \
    -body {
        $::_client message OnOwnFeatures [j iq -type result {
            j query -ns http://jabber.org/protocol/disco#info {
                j feature -var http://jabber.org/protocol/pubsub#publish
                j feature -var urn:xmpp:mam:2
            }
        }]
        msg_store [list [msg_msg timestamp 5100000 origin_id oid1 server_id sid1]]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        llength [mds_publishes]
    } -result {0}

test message-mds-not-published-without-a-stanza-id {a message the server never archived has no id to publish} \
    {*}$msg_common \
    -body {
        msg_contact alice@example.com
        msg_store [list [msg_msg timestamp 5200000 origin_id oid2 server_id "" raw_xml $::msg_markable_xml]]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5200000]
        set n 0
        foreach s [$::_client conn get_written] {
            if {[xsearch $s pubsub publish -get @node] eq "urn:xmpp:mds:displayed:0"} { incr n }
        }
        list [msg_written_marker displayed urn:xmpp:chat-markers:0] $n
    } -result {oid2 0}

test message-mds-a-marker-alone-pings-our-other-devices-too {a read with no stanza-id to publish goes to our devices as the marker's carbon alone, which Openfire holds back from an inactive one: they are pinged after the marker; with markers off nothing went out, and nobody is; so too when an older line has an id the node holds} \
    {*}$msg_common \
    -body {
        set old $::tacky_mds::HELD_WAIT_MS
        set ::tacky_mds::HELD_WAIT_MS 20
        $::_client conn configure -bound-jid $acc/res
        $::_client configure -jid $acc/res
        tacky_own_pep_known $::_client
        msg_contact alice@example.com
        oo::objdefine $::_client.presence method resources {args} {
            dict create phone {client {features https://ns.another.im/verify/0}}
        }
        msg_store [lmap n {1 2 3 4} {
            msg_msg timestamp ${n}200000 origin_id oid$n server_id [expr {$n == 3 ? "sid3" : ""}] raw_xml [string map [list oid2 oid$n] $::msg_markable_xml]
        }]
        set out {}
        foreach {n on} {1 0 2 1 3 1 4 1} {
            tacky setting set -acc $acc -key send_chat_markers -value $on
            $::_client conn clear
            tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com ${n}200000]
            foreach p [mds_publishes] { mds_answer $p result }
            after 80 {set ::mds_waited 1}; vwait ::mds_waited
            lappend out [msg_written_marker_count displayed urn:xmpp:chat-markers:0] [mds_pings]
            foreach s [$::_client conn get_written] {
                if {![llength [xsearch $s ping -ns urn:xmpp:ping]]} continue
                $::_client conn feed [j iq -type result -from $acc/phone -id [xsearch $s -get @id]]
            }
        }
        set ::tacky_mds::HELD_WAIT_MS $old
        set out
    } -result {0 {} 1 user@test.example.com/phone 1 user@test.example.com/phone 1 user@test.example.com/phone}

# XEP-0490 1.1.0: outgoing messages SHOULD NOT mark the chat as displayed.
# Read up to our own reply, the read point is the peer's message above it.

# The stanza-id the MDS publishes written so far name, in order.
proc mds_published_ids {} {
    lmap p [mds_publishes] {
        xsearch $p pubsub publish item displayed -ns urn:xmpp:mds:displayed:0 stanza-id -get @id
    }
}

test message-mds-read-up-to-our-reply-publishes-the-peers-message \
    {mark_displayed at our own reply publishes the stanza-id of the peer's message before it} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 origin_id oid1 server_id sid1] \
            [msg_msg timestamp 5200000 from_jid $acc/res own_id own2 origin_id own2 body reply]]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5200000]
        mds_published_ids
    } -result {sid1}

test message-mds-our-reply-with-a-stanza-id-is-not-the-read-point \
    {our own reply that the archive gave a stanza-id is still not published as displayed; the peer's message before it is} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 origin_id oid1 server_id sid1] \
            [msg_msg timestamp 5200000 from_jid $acc/res own_id own2 origin_id own2 \
                server_id sid-own body reply]]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5200000]
        mds_published_ids
    } -result {sid1}

test message-mds-room-read-up-to-our-message-publishes-the-occupants \
    {mark_displayed in a room at our own message publishes the room's stanza-id of the occupant's message before it} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg chat_jid room@muc.example.com?join from_jid room@muc.example.com/alice \
                timestamp 5100000 origin_id oid1 server_id room-sid1] \
            [msg_msg chat_jid room@muc.example.com?join from_jid room@muc.example.com/me \
                timestamp 5200000 own_id own2 origin_id own2 server_id room-own]]
        tacky message mark_displayed -acc $acc -chat room@muc.example.com?join -id [row_id $acc room@muc.example.com?join 5200000]
        mds_published_ids
    } -result {room-sid1}

test message-mds-nothing-published-when-only-our-messages-have-ids \
    {with no message of the other side carrying a stanza-id, mark_displayed publishes nothing} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 5100000 origin_id oid1 server_id ""] \
            [msg_msg timestamp 5200000 from_jid $acc/res own_id own2 origin_id own2 \
                server_id sid-own body reply]]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5200000]
        llength [mds_publishes]
    } -result {0}

test message-mds-event-advances-own-read {a sibling device's displayed item moves our read point to that message} \
    {*}$msg_emit_common \
    -body {
        msg_store [list [msg_msg timestamp 5300000 server_id sid3] [msg_msg timestamp 5400000 server_id sid4]]
        $::_client conn feed [j message -from $acc {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:mds:displayed:0 {
                    j item -id alice@example.com {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -by $acc -id sid3
                        }
                    }
                }
            }
        }]
        list [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] \
            [lmap e [msg_emitted message <OwnRead>] { msg_without_id $e }]
    } -result {5300000 {{-jid alice@example.com -timestamp 5300000}}}

test message-mds-event-from-a-stranger-is-dropped {only our own PEP service may move our read point} \
    {*}$msg_emit_common \
    -body {
        msg_store [list [msg_msg timestamp 5500000 server_id sid5]]
        $::_client conn feed [j message -from mallory@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:mds:displayed:0 {
                    j item -id alice@example.com {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -by $acc -id sid5
                        }
                    }
                }
            }
        }]
        dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp
    } -result 0

test message-mds-fetched-on-ready {a fresh session asks the node and applies what it holds} \
    {*}$msg_emit_common \
    -body {
        msg_store [list [msg_msg timestamp 5600000 server_id sid6]]
        $::_client conn configure -bound-jid $acc/res
        $::_client conn fire_ready 0
        set fetch ""
        foreach s [$::_client conn get_written] {
            if {[xsearch $s pubsub items -get @node] eq "urn:xmpp:mds:displayed:0"} { set fetch $s }
        }
        $::_client conn feed [j iq -type result -id [xsearch $fetch -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:mds:displayed:0 {
                    j item -id alice@example.com {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -by $acc -id sid6
                        }
                    }
                }
            }
        }]
        list [expr {$fetch ne ""}] [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp]
    } -result {1 5600000}

proc msg_mds_fetches {} {
    set out {}
    foreach s [$::_client conn get_written] {
        if {[xsearch $s -get @type] eq "get"
                && [xsearch $s pubsub items -get @node] eq "urn:xmpp:mds:displayed:0"} { lappend out $s }
    }
    return $out
}

test message-mds-a-ping-of-ours-has-an-inactive-device-read-the-node {pinged by another device of the account while inactive, this one reads the read points' node, once for pings that come close together and once more after the last; not while active, nor for a ping from the server, a contact or itself, nor with nothing unread here} \
    {*}$msg_emit_common \
    -body {
        set old $::tacky_mds::REREAD_MS
        set ::tacky_mds::REREAD_MS 100
        msg_store [list [msg_msg timestamp 5700000 server_id sid7]]
        $::_client conn configure -bound-jid $acc/res
        $::_client configure -jid $acc/res
        $::_client conn fire_ready 0
        $::_client conn feed [j iq -type result -id [xsearch [lindex [msg_mds_fetches] 0] -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:mds:displayed:0 }
        }]
        set pings {{ms args} {
            $::_client conn clear
            foreach from $args { $::_client conn feed [j iq -type get -from $from -id p[incr ::mds_pn] { j ping -ns urn:xmpp:ping }] }
            after $ms {set ::mds_waited 1}; vwait ::mds_waited
            llength [msg_mds_fetches]
        }}
        set out [apply $pings 30 $acc/desk]
        $::_client set_active 0
        lappend out [apply $pings 30 test.example.com $acc alice@example.com/x $acc/res] \
            [apply $pings 30 $acc/desk] [apply $pings 30 $acc/desk $acc/desk] [apply $pings 120]
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5700000]
        lappend out [apply $pings 200 $acc/desk]
        set ::tacky_mds::REREAD_MS $old
        unset -nocomplain ::mds_pn
        set out
    } -result {0 0 1 0 1 0}

test message-mds-a-chat-read-live-elsewhere-costs-few-reads-of-the-node {while our other device reads a chat line by line, a ping each, the inactive one, with another chat unread, reads the node at the first ping, then ever more seldom, and once more when they have ended} \
    {*}$msg_emit_common \
    -body {
        set old [list $::tacky_mds::REREAD_MS $::tacky_mds::REREAD_MAX_MS]
        lassign {40 400} ::tacky_mds::REREAD_MS ::tacky_mds::REREAD_MAX_MS
        msg_store [list [msg_msg timestamp 5700000 server_id sid7]]
        $::_client conn configure -bound-jid $acc/res
        $::_client configure -jid $acc/res
        $::_client conn fire_ready 0
        $::_client conn feed [j iq -type result -id [xsearch [lindex [msg_mds_fetches] 0] -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:mds:displayed:0 }
        }]
        $::_client set_active 0
        $::_client conn clear
        for {set n 1} {$n <= 60} {incr n} {
            $::_client conn feed [j iq -type get -from $acc/desk -id p$n { j ping -ns urn:xmpp:ping }]
            after 20 {set ::mds_waited 1}; vwait ::mds_waited
            if {$n == 1} { set first [llength [msg_mds_fetches]] }
        }
        set during [llength [msg_mds_fetches]]
        # The last ping of all, and a read after it.
        $::_client conn clear
        $::_client conn feed [j iq -type get -from $acc/desk -id last { j ping -ns urn:xmpp:ping }]
        after 700 {set ::mds_waited 1}; vwait ::mds_waited
        set after [llength [msg_mds_fetches]]
        lassign $old ::tacky_mds::REREAD_MS ::tacky_mds::REREAD_MAX_MS
        list $first [expr {$during >= 2 && $during <= 7 ? "few" : $during}] $after
    } -result {1 few 1}

test message-mds-a-ping-after-a-quiet-while-is-read-at-once {a ping that comes REREAD_OVER_MS after the last has the node read at once again, whatever the wait had grown to} \
    {*}$msg_emit_common \
    -body {
        set old [list $::tacky_mds::REREAD_MS $::tacky_mds::REREAD_OVER_MS]
        lassign {5000 150} ::tacky_mds::REREAD_MS ::tacky_mds::REREAD_OVER_MS
        msg_store [list [msg_msg timestamp 5700000 server_id sid7]]
        $::_client conn configure -bound-jid $acc/res
        $::_client configure -jid $acc/res
        $::_client conn fire_ready 0
        $::_client conn feed [j iq -type result -id [xsearch [lindex [msg_mds_fetches] 0] -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:mds:displayed:0 }
        }]
        $::_client set_active 0
        set out {}
        # Read; held for the wait; and read, past the quiet.
        foreach {n before} {1 0 2 0 3 250} {
            after $before {set ::mds_waited 1}; vwait ::mds_waited
            $::_client conn clear
            $::_client conn feed [j iq -type get -from $acc/desk -id p$n { j ping -ns urn:xmpp:ping }]
            after 40 {set ::mds_waited 1}; vwait ::mds_waited
            lappend out [llength [msg_mds_fetches]]
        }
        lassign $old ::tacky_mds::REREAD_MS ::tacky_mds::REREAD_OVER_MS
        set out
    } -result {1 0 1}

# ejabberd's mod_client_state keeps one PEP event per sender and node while
# a session is inactive, so the items our other devices published for
# several chats meanwhile reach us as the last one alone (2026-12-12).
test message-mds-fetched-again-when-active {becoming active (XEP-0352) asks the node again, and an item the server's CSI queue thinned out moves the read point; not while the stream's own fetch is out} \
    {*}$msg_emit_common \
    -body {
        msg_store [list [msg_msg timestamp 5700000 server_id sid7]]
        msg_store [list [msg_msg chat_jid bob@example.com from_jid bob@example.com/phone timestamp 5800000 server_id sid8]]
        $::_client conn configure -bound-jid $acc/res
        $::_client conn fire_ready 0
        # The stream's own fetch is still out: going active asks nothing more.
        $::_client set_active 0
        $::_client set_active 1
        set first [llength [msg_mds_fetches]]
        $::_client conn feed [j iq -type result -id [xsearch [lindex [msg_mds_fetches] 0] -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:mds:displayed:0 }
        }]
        $::_client set_active 0
        $::_client set_active 1
        set fetches [msg_mds_fetches]
        $::_client conn feed [j iq -type result -id [xsearch [lindex $fetches end] -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:mds:displayed:0 {
                    j item -id alice@example.com {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -by $acc -id sid7
                        }
                    }
                    j item -id bob@example.com {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -by $acc -id sid8
                        }
                    }
                }
            }
        }]
        list $first [llength $fetches] \
            [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] \
            [dict get [tacky message own_read -acc $acc -chat bob@example.com] timestamp]
    } -result {1 2 5700000 5800000}


test message-catchup-own-row-reads-what-is-above-it {a message of ours in the archive, from whatever device, moves the read point: what came before it is read, what came after it is not, told once} \
    {*}$msg_emit_common \
    -body {
        msg_catchup [dict create complete 1 messages [list \
            [mam_result id ca1 from alice@example.com to $acc stamp 2024-01-01T00:00:00Z body one] \
            [mam_result id co1 from $acc to alice@example.com stamp 2024-01-01T00:00:10Z body mine origin_id m-co1] \
            [mam_result id ca2 from alice@example.com to $acc stamp 2024-01-01T00:00:20Z body two]]]
        list [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] \
            [$::_client message messagestore unreadCount alice@example.com] \
            [lmap e [msg_emitted message <OwnRead>] { msg_without_id $e }]
    } -result {1704067210000000 1 {{-jid alice@example.com -timestamp 1704067210000000}}}

test message-catchup-own-row-never-moves-the-read-point-back {paging back through old history of ours leaves a later read point where it is} \
    {*}$msg_emit_common \
    -body {
        msg_store [list [msg_msg timestamp 1704067300000000 server_id sx1]]
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1704067300000000]
        msg_catchup [dict create complete 1 messages [list \
            [mam_result id co2 from $acc to alice@example.com stamp 2024-01-01T00:00:10Z body old-mine]]]
        dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp
    } -result 1704067300000000

# A chat with no read point and no XEP-0490 item would show its whole
# history unread after a fresh install (RV26 M11): the newest message of
# ours in the catch-up seeds the read point once the node's answer is in.
proc msg_mds_ready {} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
    foreach s [$::_client conn get_written] {
        if {[xsearch $s pubsub items -get @node] eq "urn:xmpp:mds:displayed:0"} { set fetch $s }
    }
    xsearch $fetch -get @id
}
proc msg_mds_page {} {
    msg_catchup [dict create complete 1 messages [list \
        [mam_result id ca1 from alice@example.com to $::acc stamp 2024-01-01T00:00:00Z body one] \
        [mam_result id co1 from $::acc to alice@example.com stamp 2024-01-01T00:00:10Z body mine origin_id m-co1] \
        [mam_result id ca2 from alice@example.com to $::acc stamp 2024-01-01T00:00:20Z body two]]]
}

# A publish the node did not need is no harm to our other devices (they
# take a read point forward only), but the server takes any publish as a
# read made now and withdraws the account's notices of the chat on its
# other devices (mod_apush's read push): the owner's report of 2026-12-14,
# a laptop republishing a read point that left two messages unread, and
# the phone's notice of them gone.
proc msg_mds_items {args} {
    j pubsub -ns http://jabber.org/protocol/pubsub {
        j items -node urn:xmpp:mds:displayed:0 {
            foreach {chat sid} $args {
                j item -id $chat {
                    j displayed -ns urn:xmpp:mds:displayed:0 {
                        j stanza-id -ns urn:xmpp:sid:0 -by $::acc -id $sid
                    }
                }
            }
        }
    }
}

# The gate's case (test_two_devices.tcl): the carbon of our answer is here
# before the walk, and the node's item still names what that device read before.
test message-catchup-leaves-nothing-unread-older-than-our-carbon \
    {the walk brings three lines older than the line our other device sent, whose carbon came first, and the node's item is older than all: none is unread} \
    {*}$msg_emit_common \
    -body {
        msg_store [list [msg_msg timestamp 1704067100000000 server_id sx0]]
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1704067100000000]
        set id [msg_mds_ready]
        $::_client conn feed [j iq -type result -id $id { j #as-is [msg_mds_items alice@example.com sx0] }]
        $::_client conn feed [j message -type chat -from $acc {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id m-co1 -from $acc/other -to alice@example.com { j body -body mine }
                }
            }
        }]
        msg_catchup [dict create complete 1 messages [lmap n {1 2 3} {
            mam_result id ca$n from alice@example.com to $acc stamp 2024-01-01T00:00:0${n}Z body "line $n"
        }]]
        list [llength [msg_store_latest alice@example.com]] [$::_client message messagestore unreadCount alice@example.com]
    } -result {5 0}

test message-mds-a-read-before-the-node-is-known-waits-for-it {a fresh stream's read is published once the node's answer is in, and only where it moves the node: the point the node holds already goes nowhere} \
    {*}$msg_emit_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 server_id sid1] [msg_msg timestamp 5200000 server_id sid2]]
        set id [msg_mds_ready]
        $::_client conn AnswerOwnInfo http://jabber.org/protocol/pubsub#publish-options
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        set during [llength [mds_publishes]]
        $::_client conn feed [j iq -type result -id $id { j #as-is [msg_mds_items alice@example.com sid1] }]
        set same [llength [mds_publishes]]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5200000]
        set p [lindex [mds_publishes] end]
        list $during $same [llength [mds_publishes]] \
            [xsearch $p pubsub publish item displayed -ns urn:xmpp:mds:displayed:0 stanza-id -get @id]
    } -result {0 0 1 sid2}

test message-mds-a-read-before-an-empty-node-answers-is-published-then \
    {the node holds nothing for the chat: the read held for its answer goes once it is in} \
    {*}$msg_emit_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 server_id sid1]]
        set id [msg_mds_ready]
        $::_client conn AnswerOwnInfo http://jabber.org/protocol/pubsub#publish-options
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        set during [llength [mds_publishes]]
        $::_client conn feed [j iq -type result -id $id {
            j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:mds:displayed:0 }
        }]
        list $during [llength [mds_publishes]]
    } -result {0 1}

test message-mds-never-published-at-or-behind-a-resolved-item {the node's item names a message here that is newer than the one read: nothing is published} \
    {*}$msg_emit_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 server_id sid1] [msg_msg timestamp 5200000 server_id sid2]]
        set id [msg_mds_ready]
        $::_client conn AnswerOwnInfo http://jabber.org/protocol/pubsub#publish-options
        $::_client conn feed [j iq -type result -id $id { j #as-is [msg_mds_items alice@example.com sid2] }]
        # The read point the node's item moved here is sid2's; a mark of
        # the older message publishes nothing.
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        llength [mds_publishes]
    } -result 0

test message-mds-a-read-while-the-stream-is-down-waits-for-the-next {a read made with the stream down is not queued for the next one: it is weighed once the node is known again, and goes only if it still moves it} \
    {*}$msg_emit_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 server_id sid1] [msg_msg timestamp 5200000 server_id sid2]]
        set id [msg_mds_ready]
        $::_client conn AnswerOwnInfo http://jabber.org/protocol/pubsub#publish-options
        $::_client conn feed [j iq -type result -id $id { j #as-is [msg_mds_items alice@example.com sid1] }]
        $::_client conn fire_disconnect gone
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5200000]
        set down [llength [mds_publishes]]
        # Meanwhile another device read as far (its item, in the next stream's fetch).
        set id2 [msg_mds_ready]
        $::_client conn AnswerOwnInfo http://jabber.org/protocol/pubsub#publish-options
        set before [llength [mds_publishes]]
        $::_client conn feed [j iq -type result -id $id2 { j #as-is [msg_mds_items alice@example.com sid2] }]
        list $down $before [llength [mds_publishes]]
    } -result {0 0 0}

test message-mds-a-read-while-the-stream-is-down-goes-at-the-resume {a resumed stream publishes the read made while it was down, once} \
    {*}$msg_emit_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 server_id sid1] [msg_msg timestamp 5200000 server_id sid2]]
        set id [msg_mds_ready]
        $::_client conn AnswerOwnInfo http://jabber.org/protocol/pubsub#publish-options
        $::_client conn feed [j iq -type result -id $id { j #as-is [msg_mds_items alice@example.com sid1] }]
        $::_client conn fire_disconnect gone
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5200000]
        set down [llength [mds_publishes]]
        # At the resume itself: what the server's disco#info said before the
        # drop holds on the resumed stream (pubsub OnResumed; through
        # 1.4.0-rc3 the publish waited a minute for an answer never asked
        # for and was refused). Our disco#info answered again sends nothing
        # twice.
        msg_ready_resumed
        set resumed [llength [mds_publishes]]
        $::_client pubsub SetOwn supported {http://jabber.org/protocol/pubsub#publish-options}
        set p [lindex [mds_publishes] end]
        list $down $resumed [llength [mds_publishes]] \
            [xsearch $p pubsub publish item displayed -ns urn:xmpp:mds:displayed:0 stanza-id -get @id]
    } -result {0 1 1 sid2}

# #115: a stream whose fetch of the node never answered held every read
# back without a word, until the app was restarted. The fetch is watched:
# asked again, and after the last ask the reads go out all the same.
test message-mds-a-fetch-never-answered-is-asked-again-and-the-read-goes \
    {no answer to the node's fetch in FETCH_WAIT_MS: it is asked again, and the read held for it goes once that answer is in} \
    {*}$msg_emit_common \
    -body {
        tacky::clock freeze
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 server_id sid1]]
        msg_mds_ready
        $::_client conn AnswerOwnInfo http://jabber.org/protocol/pubsub#publish-options
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        set during [llength [mds_publishes]]
        tacky::clock advance $::tacky_mds::FETCH_WAIT_MS
        set fetches [msg_mds_fetches]
        $::_client conn feed [j iq -type result -id [xsearch [lindex $fetches end] -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:mds:displayed:0 }
        }]
        list $during [llength $fetches] [llength [mds_publishes]] [$::_client message ReadPointsPending]
    } -result {0 2 1 0}

test message-mds-a-fetch-never-answered-at-all-lets-the-read-go \
    {no answer to any of the stream's FETCH_TRIES asks: the read held for the node goes against what is known here, and notify's catch-up alerts are no longer held} \
    {*}$msg_emit_common \
    -body {
        tacky::clock freeze
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 server_id sid1]]
        msg_mds_ready
        $::_client conn AnswerOwnInfo http://jabber.org/protocol/pubsub#publish-options
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        for {set i 0} {$i < $::tacky_mds::FETCH_TRIES} {incr i} {
            tacky::clock advance $::tacky_mds::FETCH_WAIT_MS
        }
        list [llength [msg_mds_fetches]] [llength [mds_publishes]] [$::_client message ReadPointsPending]
    } -result {3 1 0}

test message-mds-an-answer-to-an-earlier-ask-of-the-stream-counts \
    {the stream's first fetch answers after a second was made: its items apply and the held read is weighed against them} \
    {*}$msg_emit_common \
    -body {
        tacky::clock freeze
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 server_id sid1]]
        set id [msg_mds_ready]
        $::_client conn AnswerOwnInfo http://jabber.org/protocol/pubsub#publish-options
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        tacky::clock advance $::tacky_mds::FETCH_WAIT_MS
        $::_client conn feed [j iq -type result -id $id { j #as-is [msg_mds_items alice@example.com sid1] }]
        list [llength [msg_mds_fetches]] [llength [mds_publishes]] [$::_client message ReadPointsPending]
    } -result {2 0 0}

test message-mds-a-stream-up-whose-ready-went-unheard-publishes \
    {marked down by an interruption, a stream the conn reports ready since (its ready never reached the module) publishes the read at once} \
    {*}$msg_emit_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 server_id sid1]]
        set id [msg_mds_ready]
        $::_client conn AnswerOwnInfo http://jabber.org/protocol/pubsub#publish-options
        $::_client conn feed [j iq -type result -id $id {
            j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:mds:displayed:0 }
        }]
        $::_client conn fire_state waiting
        $::_client conn fire_interrupted gone
        after 2
        $::_client conn mark_ready_unheard
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        llength [mds_publishes]
    } -result 1

# #104: Openfire stamps no stanza-id on a live 1:1 message; its archive
# has one (numeric). A sibling that read the message from the archive
# names that id, which the row this device stored live never had.
proc msg_of_stamp {} { clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1 }

# Connected, walked, the node's fetch answered empty, our own features
# $features; a live message from alice ($id its @id, "" for none) stored
# with no stanza-id; then a sibling's item naming archive id 6855. Answers
# the row's stamp.
proc msg_mds_openfire_live {features id} {
    msg_contact alice@example.com
    msg_catchup [dict create complete 1 messages {}]
    $::_client conn AnswerOwnInfo $features
    $::_client conn feed [j iq -type result -id [xsearch [lindex [msg_mds_fetches] end] -get @id] {
        j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:mds:displayed:0 }
    }]
    set attrs [list -type chat -from alice@example.com/phone -to $::acc/res]
    if {$id ne ""} { lappend attrs -id $id }
    $::_client conn feed [j message {*}$attrs { j body -body "see you at eight" }]
    set ts [dict get [lindex [msg_store_latest alice@example.com] end] timestamp]
    $::_client conn clear
    $::_client conn feed [j message -from $::acc {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mds:displayed:0 {
                j item -id alice@example.com {
                    j displayed -ns urn:xmpp:mds:displayed:0 {
                        j stanza-id -ns urn:xmpp:sid:0 -by $::acc -id 6855
                    }
                }
            }
        }
    }]
    $::_client conn AnswerOwnInfo $features
    return $ts
}

proc msg_of_result {id {origin oid9}} {
    mam_result id $id from alice@example.com/phone to $::acc origin_id $origin \
        body "see you at eight" stamp [msg_of_stamp]
}

test message-mds-an-archive-id-no-row-holds-is-asked-by-ids \
    {an item naming a stanza-id no row holds, once the walk is done: the archive is asked for that id (the ids field, where it lists extended), the live row with the copy's origin-id takes it and the read point moves to it} \
    {*}$msg_emit_common \
    -body {
        set ts [msg_mds_openfire_live {http://jabber.org/protocol/pubsub#publish-options urn:xmpp:mam:2 urn:xmpp:mam:2#extended} oid9]
        set before [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp]
        set q [tacky_mam_last]
        set ids [xsearch $q query -ns urn:xmpp:mam:2 x -ns jabber:x:data field @var ids value -gather body]
        tacky_mam_answer $q [list [msg_of_result 6855]]
        list [expr {$before == $ts}] $ids \
            [expr {[dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] == $ts}] \
            [expr {[$::_client message messagestore serverIdTs alice@example.com 6855] == $ts}]
    } -result {0 6855 1 1}

test message-mds-an-archive-id-no-row-holds-is-asked-by-rsm-without-extended \
    {an archive without extended: the message before the id is asked (a page of one), then the one after that, and its row takes the id} \
    {*}$msg_emit_common \
    -body {
        set ts [msg_mds_openfire_live {http://jabber.org/protocol/pubsub#publish-options urn:xmpp:mam:2 urn:xmpp:sid:0} oid9]
        set q1 [tacky_mam_last]
        set before [xsearch $q1 query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm before -get body]
        tacky_mam_answer $q1 [list [msg_of_result 6854 oid8]] false
        set q2 [tacky_mam_last]
        set after [xsearch $q2 query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm after -get body]
        tacky_mam_answer $q2 [list [msg_of_result 6855]] false
        list $before $after \
            [expr {[dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] == $ts}]
    } -result {6855 6854 1}

test message-mds-an-archive-id-matches-a-row-with-no-ids-by-its-words \
    {a live message with no id at all: the archive's copy names its row by sender, words and a stamp near the row's} \
    {*}$msg_emit_common \
    -body {
        set ts [msg_mds_openfire_live {http://jabber.org/protocol/pubsub#publish-options urn:xmpp:mam:2 urn:xmpp:mam:2#extended} ""]
        tacky_mam_answer [tacky_mam_last] [list [msg_of_result 6855 ""]]
        expr {[dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] == $ts}
    } -result 1

# An archive that answers as a server does: $rows, {id stamp node} in order,
# by the query's start, after, before and max.
proc msg_archive_serves {rows} {
    for {set n 0} {$n < 60} {incr n} {
        set iq [tacky_account_query]
        if {$iq eq "" || [tacky_mam_answered $iq]} return
        set q [lindex [xsearch $iq query -ns urn:xmpp:mam:2] 0]
        set rsm [lindex [xsearch $q set -ns http://jabber.org/protocol/rsm] 0]
        set start ""
        foreach f [xsearch $q x field] {
            if {[xsearch $f -get @var] eq "start"} { set start [ParseTimestamp [xsearch $f value -get body]] }
        }
        set after [xsearch $rsm after -get body]
        set before [xsearch $rsm before -get body]
        set max [xsearch $rsm max -get body]
        set ids [lmap r $rows { lindex $r 0 }]
        set lo [expr {$after eq "" ? 0 : [lsearch -exact $ids $after] + 1}]
        set hi [expr {$before eq "" ? [llength $rows] : [lsearch -exact $ids $before]}]
        set hits [lmap r [lrange $rows $lo $hi-1] {
            if {$start ne "" && [lindex $r 1] < $start} continue
            lindex $r 2
        }]
        set all [expr {[llength $hits] <= $max}]
        if {!$all} { set hits [if {[tacky_mam_rsm $iq before]} { lrange $hits end-[expr {$max - 1}] end } else { lrange $hits 0 $max-1 }] }
        tacky_mam_answer $iq $hits [expr {$all ? "true" : "false"}]
        update idletasks
    }
    error "the archive is asked without end"
}

foreach {what first second gap live newer} {
    one-id-each-live oid9 oid10 0 1 0             one-id-each oid9 oid10 0 0 0
    first-without-an-id-live {} oid10 0 1 0       first-without-an-id {} oid10 0 0 0
    second-without-an-id-live oid9 {} 0 1 0       second-without-an-id oid9 {} 0 0 0
    no-ids-live {} {} 60 1 0                      no-ids {} {} 60 0 0
    one-id-each-much-since oid9 oid10 0 0 1500    no-ids-much-since {} {} 60 0 1500
} {
    test message-mds-the-second-of-two-with-the-same-words-$what \
        "a sibling read the second of two messages with the same words before it is here: the first does not take its archive id, and both are here once after the next connect's catch-up ($what)" \
        {*}$msg_emit_common \
        -body {
            tacky::clock freeze
            set now [tacky::clock seconds]
            set rows {}
            set n 6854
            foreach {origin at} [list $first $now $second [expr {$now + $gap}]] {
                set iso [clock format $at -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                set attrs [list -type chat -from alice@example.com/phone -to $acc/res]
                if {$origin ne ""} { lappend attrs -id $origin }
                set stanza [j message {*}$attrs { j body -body "see you at eight" }]
                lappend rows [list $n [expr {$at * 1000000}] [j result -ns urn:xmpp:mam:2 -id $n {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp $iso
                        j #as-is $stanza
                    }
                }]]
                incr n
            }
            for {set k 0} {$k < $newer} {incr k} {
                set at [expr {$now + 100 + $k}]
                lappend rows [list b$k [expr {$at * 1000000}] [mam_result id b$k from bob@example.com/phone \
                    to $acc origin_id bo$k body "line $k" stamp [clock format $at -format %Y-%m-%dT%H:%M:%SZ -gmt 1]]]
            }
            msg_mds_openfire_live {http://jabber.org/protocol/pubsub#publish-options urn:xmpp:mam:2 urn:xmpp:mam:2#extended urn:xmpp:sid:0} $first
            tacky_mam_answer [tacky_mam_last] [list [lindex $rows 1 2]]
            set took [$::_client message messagestore serverIdTs alice@example.com 6855]
            if {$live} {
                tacky::clock advance [expr {$gap * 1000}]
                $::_client conn feed $stanza
            }
            $::_client conn fire_interrupted "connection reset"
            $::_client conn fire_ready 0
            msg_archive_serves $rows
            set n [llength [msg_store_latest alice@example.com]]
            list $took $n
        } -cleanup "tacky::clock thaw; [dict get $msg_emit_common -cleanup]" -result {{} 2}
}

test message-mds-an-archive-copy-of-another-chat-moves-nothing \
    {the archive's message of that id is from someone else: no row of the item's chat takes it, the read point stays} \
    {*}$msg_emit_common \
    -body {
        set ts [msg_mds_openfire_live {http://jabber.org/protocol/pubsub#publish-options urn:xmpp:mam:2 urn:xmpp:mam:2#extended} oid9]
        tacky_mam_answer [tacky_mam_last] [list [mam_result id 6855 from mallory@example.com/x \
            to $::acc origin_id oid9 body "see you at eight" stamp [msg_of_stamp]]]
        list [expr {[dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] == $ts}] \
            [$::_client message messagestore serverIdTs alice@example.com 6855]
    } -result {0 {}}

proc msg_mam_ids {iq} { xsearch $iq query -ns urn:xmpp:mam:2 x -ns jabber:x:data field @var ids value -gather body }

# The next stream: its walk ends with nothing new and the node names $sids,
# chat -> stanza-id. The archive has each as a receipt but for those in
# $gone. Answers the ids it was asked for.
proc msg_mds_next_stream {sids {gone {}}} {
    $::_client conn fire_interrupted "connection reset"
    $::_client conn clear
    $::_client conn fire_ready 0
    $::_client conn AnswerOwnInfo {http://jabber.org/protocol/pubsub#publish-options urn:xmpp:mam:2 urn:xmpp:mam:2#extended urn:xmpp:sid:0}
    $::_client conn feed [j iq -type result -id [xsearch [lindex [msg_mds_fetches] end] -get @id] {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:mds:displayed:0 {
                dict for {chat sid} $sids {
                    j item -id $chat {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -by $::acc -id $sid
                        }
                    }
                }
            }
        }
    }]
    while {[set q [tacky_account_query]] ne "" && ![tacky_mam_answered $q] && [msg_mam_ids $q] eq ""} {
        tacky_mam_answer $q {}
    }
    set asked {}
    foreach q [$::_client conn get_written] {
        set id [msg_mam_ids $q]
        if {$id eq ""} continue
        lappend asked $id
        tacky_mam_answer $q [if {$id ni $gone} { list [mam_result_with $id [msg_of_stamp] [j message -type chat -id r$id \
            -from [lindex [dict keys [dict filter $sids value $id]] 0]/phone -to $::acc { j received -ns urn:xmpp:receipts -id x }]] }]
    }
    return $asked
}

test message-mds-an-id-the-archive-has-and-no-row-is-asked-once \
    {40 read points naming receipts, one an id the archive lacks: a stream asks LOOKUP_MAX of them, the next one the others (the archive's nothing again, last), the one after that this alone; what was found is in the store for the next client; another point in a chat is asked} \
    {*}$msg_emit_common \
    -body {
        msg_contact alice@example.com
        msg_catchup [dict create complete 1 messages {}]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -to $acc/res -id oid1 {
            j body -body hi
            j stanza-id -ns urn:xmpp:sid:0 -id a1 -by $acc
        }]
        $::_client conn AnswerOwnInfo {http://jabber.org/protocol/pubsub#publish-options urn:xmpp:mam:2 urn:xmpp:mam:2#extended urn:xmpp:sid:0}
        set sids {}
        for {set i 10} {$i < 50} {incr i} { dict set sids c$i@example.com s$i }
        set first [msg_mds_next_stream $sids s10]
        set second [msg_mds_next_stream $sids s10]
        set third [msg_mds_next_stream $sids s10]
        dict set sids c11@example.com t11
        list [llength $first] $second $third [llength [tacky::kept::rows $::_client mds_missed]] \
            [dict getdef [tacky::kept::rows $::_client mds_missed] c11@example.com ""] [msg_mds_next_stream $sids s10]
    } -result {32 {s42 s43 s44 s45 s46 s47 s48 s49 s10} s10 80 {s11 here} {t11 s10}}

test message-mds-an-id-asked-once-resolves-with-the-row-that-lands-later \
    {the archive's message was no row here when it was asked about: the live copy lands after, without a stanza-id, and the next stream asks again, gives it the id and moves the read point to it} \
    {*}$msg_emit_common \
    -body {
        set features {http://jabber.org/protocol/pubsub#publish-options urn:xmpp:mam:2 urn:xmpp:mam:2#extended}
        msg_mds_openfire_live $features oid1
        tacky_mam_answer [tacky_mam_last] [list [msg_of_result 6855 oid9]]
        set kept [tacky::kept::rows $::_client mds_missed]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -to $acc/res -id oid9 {
            j body -body "see you at eight"
        }]
        set ts [dict get [lindex [msg_store_latest alice@example.com] end] timestamp]
        list $kept [msg_mds_next_stream {alice@example.com 6855}]
    } -result {{alice@example.com {6855 here}} 6855}

test message-catchup-page-gives-a-live-row-without-a-stanza-id-the-archives \
    {a row stored live with no stanza-id (Openfire's 1:1) takes the archive's id when a catch-up page brings its copy, and stays one row} \
    {*}$msg_emit_common \
    -body {
        msg_contact alice@example.com
        msg_ready
        $::_client conn feed [j message -type chat -from alice@example.com/phone -to $acc/res -id oid9 {
            j body -body "see you at eight"
        }]
        msg_catchup [dict create complete 1 messages [list [msg_of_result 6855]]]
        list [llength [msg_store_latest alice@example.com]] \
            [expr {[$::_client message messagestore serverIdTs alice@example.com 6855] ne ""}]
    } -result {1 1}

test message-catchup-own-row-reads-a-chat-the-node-has-no-item-for \
    {no XEP-0490 node at all and no read point: the newest message of ours in the catch-up is the read point, before the node's item-not-found is in and after it} \
    {*}$msg_emit_common \
    -body {
        set id [msg_mds_ready]
        msg_mds_page
        set before [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp]
        $::_client conn feed [j iq -type error -id $id {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list $before [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] \
            [$::_client message messagestore unreadCount alice@example.com]
    } -result {1704067210000000 1704067210000000 1}

test message-catchup-own-row-passes-an-older-item \
    {the node holds an item for the chat: the read point is the newer message of ours} \
    {*}$msg_emit_common \
    -body {
        set id [msg_mds_ready]
        $::_client conn feed [j iq -type result -id $id {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:mds:displayed:0 {
                    j item -id alice@example.com {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -by $acc -id ca1
                        }
                    }
                }
            }
        }]
        msg_mds_page
        list [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] \
            [$::_client message messagestore unreadCount alice@example.com]
    } -result {1704067210000000 1}

test message-catchup-own-row-passes-a-stored-read-point \
    {a chat with a read point of its own and no item in the node is read up to the archived message of ours} \
    {*}$msg_emit_common \
    -body {
        msg_store [list [msg_msg timestamp 1704067100000000 server_id sx0]]
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1704067100000000]
        set id [msg_mds_ready]
        $::_client conn feed [j iq -type result -id $id {
            j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:mds:displayed:0 }
        }]
        msg_mds_page
        list [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] \
            [$::_client message messagestore unreadCount alice@example.com]
    } -result {1704067210000000 1}

test message-mds-item-for-a-row-not-yet-held-waits-for-the-archive {a displayed item read at <Ready> names a message the catch-up has yet to land; the read point moves when the row arrives} \
    {*}$msg_emit_common \
    -body {
        $::_client conn feed [j message -from $acc {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:mds:displayed:0 {
                    j item -id alice@example.com {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -by $acc -id ca9
                        }
                    }
                }
            }
        }]
        set before [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp]
        msg_catchup [dict create complete 1 messages [list \
            [mam_result id ca8 from alice@example.com to $acc stamp 2024-01-01T00:00:00Z body eight] \
            [mam_result id ca9 from alice@example.com to $acc stamp 2024-01-01T00:00:20Z body nine] \
            [mam_result id ca10 from alice@example.com to $acc stamp 2024-01-01T00:00:30Z body ten]]]
        list $before [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] \
            [$::_client message messagestore unreadCount alice@example.com]
    } -result {0 1704067220000000 1}

# =============================================================================
# clear_history
# =============================================================================

test message-clearhistory-one-chat {clear_history empties one chat from view, its watermark too, archives its rows and leaves the others} \
    {*}$msg_emit_common \
    -body {
        # A batch is one chat's, so bob's row goes in on its own.
        msg_store [list [msg_msg timestamp 6100000 body a] [msg_msg timestamp 6200000 body b]]
        msg_store [list [msg_msg timestamp 6300000 chat_jid bob@example.com from_jid bob@example.com body c]]
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 6200000]
        set n [tacky message clear_history -acc $acc -chat alice@example.com]
        list $n [$::_client message messagestore count alice@example.com] \
            [$::_client message messagestore count bob@example.com] \
            [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] \
            [msg_emitted message <Cleared>] [llength [msg_emitted chatlist <Changed>]] \
            [lmap r [$::_client message messagestore archived alice@example.com] {
                list [dict get $r timestamp] [dict get $r body]
            }] [llength [$::_client message messagestore archived bob@example.com]]
    } -result {2 0 1 0 {{-jid alice@example.com}} 1 {{6100000 a} {6200000 b}} 0}

test message-retractions-emit-no-removed \
    {a peer's retraction and our own are told as <Retracted>, never <Removed>: the rows stay} \
    {*}$msg_emit_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j body -body "theirs"
        }]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m2 {
            j retract -ns urn:xmpp:message-retract:1 -id m1
        }]
        tacky message send -acc $acc -chat alice@example.com -body "mine"
        set ts [dict get [lindex [msg_store_latest alice@example.com] end] timestamp]
        tacky message retract -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]
        list [llength [msg_emitted message <Retracted>]] [msg_emitted message <Removed>] \
            [$::_client message messagestore count alice@example.com message]
    } -result {2 {} 2}

test message-clearhistory-everything {clear_history with no chat empties the account} \
    {*}$msg_emit_common \
    -body {
        msg_store [list [msg_msg timestamp 6400000 body a]]
        msg_store [list [msg_msg timestamp 6500000 chat_jid bob@example.com from_jid bob@example.com body c]]
        set n [tacky message clear_history -acc $acc]
        list $n [$::_client message messagestore count] [msg_emitted message <Cleared>] \
            [llength [$::_client message messagestore archived]]
    } -result {2 0 {{-jid {}}} 2}


# =============================================================================
# Forwarding (XEP-0297), outgoing
# =============================================================================
#
# A forward is a send: it goes through BuildMessageStanza, so the target
# chat's encryption decides the wire and receipts are asked for like any
# other message. What is checked here is what is on the wire, what the row
# says, and that the two agree with what the receiving side reads back.

# Helper: the row a forward left in $chat, as `get` hands it to a view.
proc fwd_row {chat} {
    lindex [msg_store_latest $chat] 0
}

# Helper: the last written stanza as the peer receives it -- stamped with our
# full address, which the server adds and an outgoing stanza does not carry.
proc fwd_as_received {} {
    set stanza [lindex [$::_client conn get_written] end]
    dict set stanza attrs from $::acc/res
    return $stanza
}

# Helper: how many <message/> stanzas were written (an upload also writes IQs).
proc fwd_messages_written {} {
    llength [lmap s [$::_client conn get_written] {
        if {[dict get $s tag] ne "message"} continue
        set s
    }]
}

test message-forward-text-plaintext-wire \
    {a text forward carries <forwarded/>, its <delay/>, the marker and a receipts request} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client roster StoreItem [j item -jid alice@example.com -name "Alice R" -subscription both]
        msg_store [list [msg_msg timestamp 1000000 body "hello there"]]
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1000000] -to bob@example.com
        set stanza [lindex [$::_client conn get_written] end]
        set fwd [lindex [xsearch $stanza forwarded -ns urn:xmpp:forward:0] 0]
        list [xsearch $stanza -get @to] [xsearch $stanza -get @type] \
             [string equal [xsearch $stanza body -get body] "\u21aa Forwarded from Alice R\n\nhello there"] \
             [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp] \
             [xsearch $fwd message -get @from] [xsearch $fwd message body -get body] \
             [xsearch $stanza fallback -ns urn:xmpp:fallback:0 -get @for] \
             [xsearch $stanza fallback -ns urn:xmpp:fallback:0 body -get @start] \
             [xsearch $stanza fallback -ns urn:xmpp:fallback:0 body -get @end] \
             [llength [xsearch $stanza request -ns urn:xmpp:receipts]] \
             [llength [xsearch $stanza markable -ns urn:xmpp:chat-markers:0]]
    } -result {bob@example.com chat 1 1970-01-01T00:00:01Z alice@example.com {hello there} urn:xmpp:forward:0 0 26 1 1}

test message-forward-answers-the-new-rows-stamp \
    {forward answers the forwarded row's timestamp in the target chat, as send does} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        msg_store [list [msg_msg timestamp 1000000 body "hello there"]]
        set ts [tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1000000] -to bob@example.com]
        set row [lindex [dict get [$::_client message messagestore get latest bob@example.com] messages] end]
        expr {[string is entier -strict $ts] && $ts == [dict get $row timestamp]}
    } -result 1

# XEP-0297 §3.2: the forwarded stanza keeps its namespace, said on it; the
# wrapper's would otherwise be its namespace, and a reader that goes by
# namespace (slixmpp, Conversations) finds no message there.
test message-forward-inner-message-is-jabber-client \
    {the forwarded <message/> carries xmlns='jabber:client' on the wire} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        msg_store [list [msg_msg timestamp 1000000 body "hello there"]]
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1000000] -to bob@example.com
        set stanza [lindex [$::_client conn get_written] end]
        set inner [lindex [xsearch $stanza forwarded -ns urn:xmpp:forward:0 message] 0]
        dict set stanza ns jabber:client
        set xml [tacky::core::xml::write $stanza]
        list [dict get $inner ns] \
             [regexp {<forwarded xmlns=.urn:xmpp:forward:0.><delay [^>]*/><message xmlns=.jabber:client.} $xml]
    } -result {jabber:client 1}

# Only the stand-in line is fallback (anotherim-desktop d571538's form): a
# reader that strips XEP-0428 ranges, as Dino does, keeps the words.
test message-forward-text-fallback-covers-only-the-line \
    {stripping the marked range leaves the original's words} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        msg_store [list [msg_msg timestamp 1000000 body "hello there"]]
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1000000] -to bob@example.com
        set stanza [lindex [$::_client conn get_written] end]
        reply::strip_fallback $stanza [xsearch $stanza body -get body] urn:xmpp:forward:0
    } -result {hello there}

test message-forward-row-keeps-the-source \
    {our forward's row says where the original is; a received one does not} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        msg_store [list [msg_msg timestamp 1000000 body "hello there"]]
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1000000] -to bob@example.com
        set row [fwd_row bob@example.com]
        set m [$::_client message ParseMessage [fwd_as_received] \
            -chat_jid $acc -timestamp 5000000 -server_id ""]
        list [dict get $row forward_chat] [dict get $row forward_timestamp] \
             [dict exists [dict get $m forward] src_chat]
    } -result {alice@example.com 1000000 0}

# Dino's forward of a file: the share on both messages, no words inside,
# and outside its stand-in line marked by range ahead of the url.
test message-forward-received-dino-file \
    {the stand-in line and the url go; the share stays, with the header} \
    {*}$msg_common -body {
        set url https://dl.example/GET/cat.jpg
        set prefix "\u21aa Forwarded from carol@example.com\n\n"
        set sfs {
            j file-sharing -ns urn:xmpp:sfs:0 -id f1 {
                j file -ns urn:xmpp:file:metadata:0 {
                    j name -body cat.jpg
                    j media-type -body image/jpeg
                    j size -body 2048
                }
                j sources { j url-data -ns http://jabber.org/protocol/url-data -target $url }
            }
        }
        set stanza [j message -from carol@example.com/dino -to $acc -type chat -id m1 {
            j body -body $prefix$url
            eval $sfs
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:forward:0 {
                j body -start 0 -end [string length $prefix]
            }
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2026-08-27T10:00:00Z -from carol@example.com
                j message -ns jabber:client -from carol@example.com -id orig { eval $sfs }
            }
        }]
        set m [$::_client message ParseMessage $stanza \
            -chat_jid carol@example.com -timestamp 5000000 -server_id ""]
        list [dict get $m body] [llength [dict get $m attachments]] \
             [dict get [lindex [dict get $m attachments] 0] url] \
             [dict get [dict get $m forward] from]
    } -result {{} 1 https://dl.example/GET/cat.jpg carol@example.com}

test message-forward-received-dino-text \
    {Dino's text forward reads as the words with the header} \
    {*}$msg_common -body {
        set prefix "\u21aa Forwarded from carol@example.com\n\n"
        set stanza [j message -from dave@example.com/dino -to $acc -type chat -id m2 {
            j body -body "${prefix}see you"
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:forward:0 {
                j body -start 0 -end [string length $prefix]
            }
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2026-08-27T10:00:00Z -from carol@example.com
                j message -ns jabber:client -from carol@example.com -id orig { j body -body "see you" }
            }
        }]
        set m [$::_client message ParseMessage $stanza \
            -chat_jid dave@example.com -timestamp 5000000 -server_id ""]
        list [dict get $m body] [dict get [dict get $m forward] from]
    } -result {{see you} carol@example.com}

test message-forward-text-plaintext-row \
    {the target row carries the header with the roster name, the author and the date} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client roster StoreItem [j item -jid alice@example.com -name "Alice R" -subscription both]
        msg_store [list [msg_msg timestamp 1000000 body "hello there"]]
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1000000] -to bob@example.com
        set row [fwd_row bob@example.com]
        list [dict get $row content body] [dict get $row forward_author] \
             [dict get $row forward_from] [dict get $row forward_date] \
             [dict get $row server_status] [dict get $row is_outgoing]
    } -result {{hello there} {Alice R} alice@example.com 1 pending 1}

test message-forward-name-falls-back-to-nothing \
    {a sender not in the roster leaves the name empty, so a view shows the address} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        msg_store [list [msg_msg timestamp 1000000 body "hi" \
            from_jid carol@example.com/pc chat_jid carol@example.com]]
        tacky message forward -acc $acc -chat carol@example.com -id [row_id $acc carol@example.com 1000000] -to bob@example.com
        set row [fwd_row bob@example.com]
        list [dict get $row forward_author] [dict get $row forward_from]
    } -result {carol@example.com carol@example.com}

test message-forward-room-row-names-the-nick \
    {a room message forwards under the participant's nick} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        msg_store [list [msg_msg timestamp 1000000 body "from the room" \
            chat_jid room@muc.example.com?join from_jid room@muc.example.com/alice]]
        $::_client conn clear
        tacky message forward -acc $acc -chat room@muc.example.com?join -id [row_id $acc room@muc.example.com?join 1000000] -to bob@example.com
        set row [fwd_row bob@example.com]
        set fwd [lindex [xsearch [lindex [$::_client conn get_written] end] \
            forwarded -ns urn:xmpp:forward:0] 0]
        list [dict get $row forward_author] [dict get $row forward_from] \
             [xsearch $fwd message -get @from] [xsearch $fwd message -get @type]
    } -result {alice room@muc.example.com/alice room@muc.example.com/alice groupchat}

# What we send is what we read: the same stanza through the receiving parser
# gives the header the row above has, so two of our clients agree on it.
test message-forward-round-trips \
    {the emitted stanza parses back to a forward with from and date} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        msg_store [list [msg_msg timestamp 1000000 body "hello there"]]
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1000000] -to bob@example.com
        set m [$::_client message ParseMessage [fwd_as_received] \
            -chat_jid $acc -timestamp 5000000 -server_id ""]
        set fw [dict get $m forward]
        list [dict get $m body] [dict get $fw from] [dict get $fw date]
    } -result {{hello there} alice@example.com 1}

test message-forward-media-wire \
    {a media forward carries the url as body, OOB, SIMS and XEP-0447 beside the wrapper} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set url https://dl.example/GET/note.ogg
        msg_store [list [msg_msg timestamp 2000000 body $url \
            attachments [list [dict create url $url path "" type file name note.ogg \
                size 1234 mime audio/ogg kind voice duration 3200]]]]
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        set stanza [lindex [$::_client conn get_written] end]
        set fwd [lindex [xsearch $stanza forwarded -ns urn:xmpp:forward:0] 0]
        list [xsearch $stanza body -get body] \
             [xsearch $stanza x -ns jabber:x:oob url -get body] \
             [xsearch $stanza reference -ns urn:xmpp:reference:0 \
                 media-sharing -ns urn:xmpp:sims:1 sources reference -get @uri] \
             [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0 sources url-data -get @target] \
             [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0 file name -get body] \
             [xsearch $fwd message -get @from] [xsearch $fwd message body -get body]
    } -result {https://dl.example/GET/note.ogg https://dl.example/GET/note.ogg https://dl.example/GET/note.ogg https://dl.example/GET/note.ogg note.ogg alice@example.com https://dl.example/GET/note.ogg}

test message-forward-media-row \
    {the target row is a media row with the kind, the duration and the header} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set url https://dl.example/GET/note.ogg
        msg_store [list [msg_msg timestamp 2000000 body $url \
            attachments [list [dict create url $url path /tmp/cached-note.ogg type file \
                name note.ogg size 1234 mime audio/ogg kind voice duration 3200]]]]
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        set row [fwd_row bob@example.com]
        set att [lindex [dict get $row content attachments] 0]
        list [dict get $row content type] [dict get $row content caption] \
             [dict get $att url] [dict get $att path] [dict get $att kind] \
             [dict get $att duration] [dict get $att name] \
             [dict get $row forward_from] [dict get $row forward_date]
    } -result {media {} https://dl.example/GET/note.ogg /tmp/cached-note.ogg voice 3200 note.ogg alice@example.com 2}

test message-forward-media-round-trips \
    {the emitted media forward parses back to an attachment with its header} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set url https://dl.example/GET/note.ogg
        msg_store [list [msg_msg timestamp 2000000 body $url \
            attachments [list [dict create url $url path "" type file name note.ogg \
                size 1234 mime audio/ogg kind voice duration 3200]]]]
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        set m [$::_client message ParseMessage [fwd_as_received] \
            -chat_jid $acc -timestamp 5000000 -server_id ""]
        set att [lindex [dict get $m attachments] 0]
        list [dict get $att url] [dict get $att name] [dict get $att size] \
             [dict get [dict get $m forward] from]
    } -result {https://dl.example/GET/note.ogg note.ogg 1234 alice@example.com}

test message-forward-received-stamp-with-fraction-and-offset \
    {a received forward's <delay/> is read as XEP-0082: fractional seconds and a zone offset are a date, not 0} \
    {*}$msg_common -body {
        lmap stamp {2024-01-01T12:00:00.250Z 2024-01-01T13:00:00+01:00 2024-01-01T12:00:00Z} {
            set node [j message -type chat -from bob@example.com/x {
                j body -body "Forwarded from alice:\nhi"
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
                    j message -from alice@example.com/phone -type chat { j body -body hi }
                }
                j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:forward:0
            }]
            set m [$::_client message ParseMessage $node -chat_jid bob@example.com \
                -timestamp 5000000 -server_id ""]
            expr {[dict get $m forward date] == [clock scan 2024-01-01T12:00:00Z -format %Y-%m-%dT%H:%M:%SZ -gmt 1]}
        }
    } -result {1 1 1}

test message-forward-received-room-author-keeps-the-nick \
    {a forwarded groupchat message names its author by room/nick and shows the nick; the chat it went to is the peer} \
    {*}$msg_common -body {
        set node [j message -type chat -from bob@example.com/x {
            j body -body "Forwarded from carol:\nhi"
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2024-01-01T12:00:00Z
                j message -from room@muc.example.com/carol -to room@muc.example.com -type groupchat {
                    j body -body hi
                }
            }
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:forward:0
        }]
        set m [$::_client message ParseMessage $node -chat_jid bob@example.com \
            -timestamp 5000000 -server_id ""]
        set fw [dict get $m forward]
        list [dict get $fw name] [dict get $fw from] [dict get $fw peer] [dict get $m body]
    } -result {carol room@muc.example.com/carol room@muc.example.com hi}

# A forward of a forward: the original's author, date and ids go on, as a
# Telegram chat forwards one -- not the name of whoever forwarded it last --
# under one <forwarded/>, since a reader shows one level.

# Helper: a forward dave sent us of carol's words, as ParseMessage stores
# it in dave's chat at $ts. $inner is the inner message's script.
proc fwd_received_from_dave {ts inner {who carol@example.com}} {
    set prefix "↪ Forwarded from $who\n\n"
    set node [j message -type chat -id d1 -from dave@example.com/pc -to $::acc {
        j body -body "${prefix}see you"
        j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:forward:0 {
            j body -start 0 -end [string length $prefix]
        }
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp 2026-08-27T10:00:00Z
            eval $inner
        }
    }]
    set m [$::_client message ParseMessage $node -chat_jid dave@example.com \
        -timestamp $ts -server_id ""]
    msg_store [list $m]
}

test message-received-forward-claims-no-roster-name \
    {a forward received names its author as the forwarder said (XEP-0297 §6: unverified): our roster's name for the claimed JID is not put on it, so a view shows the address or the forwarder's own nick} \
    {*}$msg_common -body {
        $::_client roster StoreItem [j item -jid carol@example.com -name "Carol C" -subscription both]
        fwd_received_from_dave 3000000 {
            j message -ns jabber:client -type chat -from carol@example.com/phone { j body -body "see you" }
        }
        set row [lindex [msg_store_latest dave@example.com] 0]
        list [dict get $row forward_author] [dict get $row forward_from]
    } -result {carol@example.com carol@example.com}

test message-forward-of-a-received-forward-keeps-the-original \
    {forwarding a forward we received names its original author, date and id on the wire, not the forwarder} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client roster StoreItem [j item -jid carol@example.com -name "Carol C" -subscription both]
        fwd_received_from_dave 3000000 {
            j message -ns jabber:client -type chat -from carol@example.com/phone -id orig1 {
                j body -body "see you"
            }
        }
        $::_client conn clear
        tacky message forward -acc $acc -chat dave@example.com -id [row_id $acc dave@example.com 3000000] -to bob@example.com
        set stanza [lindex [$::_client conn get_written] end]
        set fwd [lindex [xsearch $stanza forwarded -ns urn:xmpp:forward:0] 0]
        list [string equal [xsearch $stanza body -get body] "↪ Forwarded from Carol C\n\nsee you"] \
             [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp] \
             [xsearch $fwd message -get @from] [xsearch $fwd message -get @id] \
             [xsearch $fwd message body -get body] \
             [llength [xsearch $stanza forwarded -ns urn:xmpp:forward:0 message forwarded]]
    } -result {1 2026-08-27T10:00:00Z carol@example.com orig1 {see you} 0}

test message-forward-of-a-received-forward-row-and-reader \
    {our row and the reader's both say the original's author and date; our row goes back to the forward it was made from} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client roster StoreItem [j item -jid carol@example.com -name "Carol C" -subscription both]
        fwd_received_from_dave 3000000 {
            j message -ns jabber:client -type chat -from carol@example.com/phone { j body -body "see you" }
        }
        $::_client conn clear
        tacky message forward -acc $acc -chat dave@example.com -id [row_id $acc dave@example.com 3000000] -to bob@example.com
        set row [fwd_row bob@example.com]
        set m [$::_client message ParseMessage [fwd_as_received] \
            -chat_jid $acc -timestamp 5000000 -server_id ""]
        set date [clock scan 2026-08-27T10:00:00Z -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        list [dict get $row forward_author] [dict get $row forward_from] \
             [expr {[dict get $row forward_date] == $date}] \
             [dict get $row forward_chat] [dict get $row forward_timestamp] \
             [dict get $m body] [dict get $m forward from] [expr {[dict get $m forward date] == $date}]
    } -result {{Carol C} carol@example.com 1 dave@example.com 3000000 {see you} carol@example.com 1}

test message-forward-of-our-own-forward-keeps-the-original \
    {forwarding our own forward again names the first author and goes back to the original's chat} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client omemo set_enabled -jid erin@example.com -value 0
        $::_client roster StoreItem [j item -jid alice@example.com -name "Alice R" -subscription both]
        msg_store [list [msg_msg timestamp 1000000 body "hello there"]]
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1000000] -to bob@example.com
        set first [fwd_row bob@example.com]
        $::_client conn clear
        tacky message forward -acc $acc -chat bob@example.com \
            -id [row_id $acc bob@example.com [dict get $first timestamp]] -to erin@example.com
        set stanza [lindex [$::_client conn get_written] end]
        set fwd [lindex [xsearch $stanza forwarded -ns urn:xmpp:forward:0] 0]
        set row [fwd_row erin@example.com]
        list [xsearch $fwd message -get @from] [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp] \
             [string equal [xsearch $stanza body -get body] "↪ Forwarded from Alice R\n\nhello there"] \
             [dict get $row forward_author] [dict get $row forward_from] [dict get $row forward_date] \
             [dict get $row forward_chat] [dict get $row forward_timestamp]
    } -result {alice@example.com 1970-01-01T00:00:01Z 1 {Alice R} alice@example.com 1 alice@example.com 1000000}

test message-forward-of-a-forward-in-a-room \
    {a forward posted in a room forwards under the original's nick, not the poster's, with no stanza-id of the post} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        msg_store [list [msg_msg timestamp 1000000 body "from the room" \
            chat_jid room@muc.example.com?join from_jid room@muc.example.com/bob \
            server_id sid-post \
            forward [dict create name carol from room@muc.example.com/carol date 7 \
                peer room@muc.example.com id "" orig_id ""]]]
        $::_client conn clear
        tacky message forward -acc $acc -chat room@muc.example.com?join -id [row_id $acc room@muc.example.com?join 1000000] -to bob@example.com
        set row [fwd_row bob@example.com]
        set inner [lindex [xsearch [lindex [$::_client conn get_written] end] \
            forwarded -ns urn:xmpp:forward:0 message] 0]
        list [dict get $row forward_author] [dict get $row forward_from] [dict get $row forward_date] \
             [xsearch $inner -get @from] [xsearch $inner -get @type] \
             [llength [xsearch $inner stanza-id -ns urn:xmpp:sid:0]]
    } -result {carol room@muc.example.com/carol 7 room@muc.example.com/carol groupchat 0}

test message-forward-of-a-gateway-forward-with-a-name-alone \
    {a forward whose author has a name and no JID (a gateway's hidden author) goes on under that name} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        fwd_received_from_dave 3000000 {
            j message -ns jabber:client -type chat {
                j body -body "see you"
                j nick -ns http://jabber.org/protocol/nick -body "Hidden Person"
            }
        } "Hidden Person"
        $::_client conn clear
        tacky message forward -acc $acc -chat dave@example.com -id [row_id $acc dave@example.com 3000000] -to bob@example.com
        set stanza [lindex [$::_client conn get_written] end]
        set inner [lindex [xsearch $stanza forwarded -ns urn:xmpp:forward:0 message] 0]
        set row [fwd_row bob@example.com]
        set m [$::_client message ParseMessage [fwd_as_received] \
            -chat_jid $acc -timestamp 5000000 -server_id ""]
        list [xsearch $inner -get @from] [xsearch $inner nick -ns http://jabber.org/protocol/nick -get body] \
             [string equal [xsearch $stanza body -get body] "↪ Forwarded from Hidden Person\n\nsee you"] \
             [dict get $row forward_author] [dict get $row forward_from] \
             [dict get $m forward name] [dict get $m forward from]
    } -result {{} {Hidden Person} 1 {Hidden Person} {} {Hidden Person} {}}

test message-forward-of-a-forward-carbon-from-another-device \
    {the carbon of a forward of a forward sent from another device of ours stores the original's author, not ours} \
    {*}$msg_common -body {
        msg_ready
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id cf1 -from user@test.example.com/pc -to bob@example.com {
                        j body -body "↪ Forwarded from carol@example.com\n\nsee you"
                        j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:forward:0 {
                            j body -start 0 -end 36
                        }
                        j forwarded -ns urn:xmpp:forward:0 {
                            j delay -ns urn:xmpp:delay -stamp 2026-08-27T10:00:00Z
                            j message -ns jabber:client -type chat -from carol@example.com/phone {
                                j body -body "see you"
                            }
                        }
                    }
                }
            }
        }]
        set row [lindex [msg_store_latest bob@example.com] 0]
        list [dict get $row is_outgoing] [dict get $row content body] \
             [dict get $row forward_author] [dict get $row forward_from]
    } -result {1 {see you} carol@example.com carol@example.com}

# The store is uninitialised here (no OnReady), so a real encrypt is
# NOT_READY: the row parks pending under its omemo stamp and nothing reaches
# the wire -- the same parking a first send to the peer gets.
test message-forward-omemo-parks-pending \
    {a forward into an OMEMO chat that is not ready parks, and puts nothing on the wire} -constraints omemoBuilt \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        msg_store [list [msg_msg timestamp 3000000 body "secret original"]]
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 3000000] -to bob@example.com
        set row [fwd_row bob@example.com]
        list [llength [$::_client conn get_written]] [dict get $row server_status] \
             [dict get $row encryption] [dict get $row forward_from] [dict get $row content body]
    } -result {0 pending omemo alice@example.com {secret original}}

# The wire, with the ratchet stood in for: the original's text and author are
# handed to `encrypt` -- the text in the body, the <forwarded/> and its marker
# as envelope content -- and appear nowhere on the stanza outside it.
test message-forward-omemo-wire-keeps-the-original-inside \
    {an OMEMO forward puts the wrapper inside the envelope and nothing of the original in the clear} -constraints omemoBuilt \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        msg_store [list [msg_msg timestamp 3000000 body "secret original"]]
        set ::_enc_seen {}
        mock_rename ::tacky_omemo encrypt_message encrypt_message.real
        mock_proc ::tacky_omemo encrypt_message {chatJid plaintext {extra {}}} {
            set ::_enc_seen [list $plaintext $extra]
            return [list [j encrypted -ns [::xmpp::client::omemo::ns legacy] { j payload -body ZmFrZQ== }]]
        }
        try {
            $::_client conn clear
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 3000000] -to bob@example.com
            set stanza [lindex [$::_client conn get_written] end]
            set xml [::tacky::core::xml::write $stanza]
            lassign $::_enc_seen plain extra
            list [string first "secret original" $xml] [string first alice@example.com $xml] \
                 [llength [xsearch $stanza forwarded -ns urn:xmpp:forward:0]] \
                 [llength [xsearch $stanza encrypted]] \
                 [string equal $plain "\u21aa Forwarded from alice@example.com\n\nsecret original"] \
                 [lmap n $extra {dict get $n tag}] \
                 [xsearch [lindex $extra 0] message body -get body] \
                 [dict get [fwd_row bob@example.com] encryption]
        } finally {
            mock_rename ::tacky_omemo encrypt_message {}
            mock_rename ::tacky_omemo encrypt_message.real encrypt_message
        }
    } -result {-1 -1 0 1 1 {forwarded fallback active request markable} {secret original} omemo}

# A share that was uploaded in the clear, forwarded into an OMEMO chat: the
# url is reused, and the share is described inside the envelope with the url
# as its source -- no OOB beside the ciphertext, and under the legacy profile
# its metadata as a sourceless SIMS (never XEP-0447: see
# message-legacy-omemo-picture-has-no-file-sharing).
test message-forward-omemo-media-describes-the-share-inside \
    {a plaintext share into an OMEMO chat rides inside the envelope; beside the legacy ciphertext nothing of it: no OOB, no SIMS (legacy_file_metadata unset, since 1.2.8), no <file-sharing/>, no source} -constraints omemoBuilt \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        set url https://dl.example/GET/pic.png
        msg_store [list [msg_msg timestamp 2000000 body $url \
            attachments [list [dict create url $url path "" type image name pic.png \
                size 2048 mime image/png kind "" duration 0]]]]
        set ::_enc_seen {}
        mock_rename ::tacky_omemo encrypt_message encrypt_message.real
        mock_proc ::tacky_omemo encrypt_message {chatJid plaintext {extra {}}} {
            set ::_enc_seen [list $plaintext $extra]
            return [list [j encrypted -ns [::xmpp::client::omemo::ns legacy] { j payload -body ZmFrZQ== }]]
        }
        try {
            $::_client conn clear
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
            set stanza [lindex [$::_client conn get_written] end]
            lassign $::_enc_seen plain extra
            set sfs [lindex [lsearch -inline -index 1 [lmap n $extra {list $n [dict get $n tag]}] file-sharing] 0]
            list $plain [llength [xsearch $stanza x -ns jabber:x:oob]] \
                 [llength [xsearch $stanza reference -ns urn:xmpp:reference:0]] \
                 [llength [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0]] \
                 [llength [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0 sources]] \
                 [lmap n $extra {dict get $n tag}] \
                 [xsearch $sfs sources url-data -get @target] \
                 [dict get [lindex [dict get [fwd_row bob@example.com] content attachments] 0] url]
        } finally {
            mock_rename ::tacky_omemo encrypt_message {}
            mock_rename ::tacky_omemo encrypt_message.real encrypt_message
        }
    } -result {https://dl.example/GET/pic.png 0 0 0 0 {file-sharing forwarded fallback active request markable} https://dl.example/GET/pic.png https://dl.example/GET/pic.png}

# Encrypted media into a chat that is not encrypted: the aesgcm:// url holds
# the media key, so it is never reused there. With a local copy the bytes go
# up again in the clear, as a fresh send_file of them would.
set fwd_aesgcm "aesgcm://dl.example/GET/pic.png#[string repeat 0a 12][string repeat 1b 32]"

# Issue #131: XEP-0448 wants a hash with an encrypted file, and one received
# with sha-1 alone was forwarded with none. $hashes are {algo base64} pairs
# of alice's share; the result is each forward's <hash/>es, in the envelope.
proc fwd_hash_share {url hashes} {
    lassign [aesgcm_parse $url] https iv key
    $::_client conn feed [j message -from alice@example.com/phone -type chat -id h[incr ::msg_share_n] {
        j body -body $url
        j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
            j file -ns urn:xmpp:file:metadata:0 {
                j media-type -body image/png
                j name -body pic.png
                j size -body 13
                foreach h $hashes { j hash -ns urn:xmpp:hashes:2 -algo [lindex $h 0] -body [lindex $h 1] }
            }
            j sources {
                j encrypted -ns urn:xmpp:esfs:0 -cipher urn:xmpp:ciphers:aes-256-gcm-nopadding:0 {
                    j key -body [binary encode base64 $key]
                    j iv -body [binary encode base64 $iv]
                    j sources -ns urn:xmpp:sfs:0 {
                        j url-data -ns http://jabber.org/protocol/url-data -target $https
                    }
                }
            }
        }
    }]
    dict get [lindex [msg_store_latest alice@example.com] 0] id
}
proc fwd_hashes_told {} {
    set f [xsearch [lindex [lsearch -all -inline -index 1 $::_enc_seen file-sharing] 0 0] file -get node]
    lmap h [xsearch $f hash -ns urn:xmpp:hashes:2] { list [xsearch $h -get @algo] [xsearch $h -get body] }
}

test message-forward-encrypted-file-carries-a-hash \
    {an encrypted file received with sha-1 alone is forwarded into an OMEMO chat with that hash inside the envelope, with the SHA-256 of its plaintext once it is here, and with none that a download did not match; the row keeps it for a retry and the host is not shown it} -constraints omemoBuilt \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        $::_client roster StoreItem [j item -jid alice@example.com -subscription both]
        mock_rename ::tacky_omemo encrypt_message encrypt_message.real
        mock_proc ::tacky_omemo encrypt_message {chatJid plaintext {extra {}}} {
            set ::_enc_seen [lmap n $extra { list $n [dict get $n tag] }]
            return [list [j encrypted -ns [::xmpp::client::omemo::ns v2] { j payload -body ZmFrZQ== }]]
        }
        try {
            set key [string repeat \x1b 32]
            set iv [string repeat \x0a 12]
            set plain "plain picture"
            set sha1 [list sha-1 [binary encode base64 [string repeat x 20]]]
            set out {}
            set forward {{id} {
                $::_client conn clear
                tacky message forward -acc user@test.example.com -chat alice@example.com -id $id -to bob@example.com
                fwd_hashes_told
            }}
            set id [fwd_hash_share $fwd_aesgcm [list $sha1]]
            set told [apply $forward $id]
            set stanza [lindex [$::_client conn get_written] end]
            set row [fwd_row bob@example.com]
            lappend out [expr {$told eq [list $sha1]}] [llength [xsearch $stanza hash]] \
                [string first [lindex $sha1 1] [::tacky::core::xml::write $stanza]] \
                [dict exists [lindex [dict get $row content attachments] 0] hashes]
            set raw [lindex [dict get [$::_client message messagestore rowAt bob@example.com [dict get $row timestamp]] attachments] 0]
            lappend out [expr {[dict get $raw hashes] eq [list $sha1]}]
            $::_client file NoteHashVerdict $fwd_aesgcm [list $sha1] mismatch
            lappend out [apply $forward $id]
            set full [$::_client file AttachPath $fwd_aesgcm]
            file mkdir [file dirname $full]
            set f [open $full wb]
            puts -nonewline $f [::tacky::omemo::media_encrypt_with $key $iv $plain]
            close $f
            $::_client file StoreAttachKey [$::_client file UrlHash $fwd_aesgcm] $iv $key
            lappend out [expr {[apply $forward $id]
                eq [list [list sha-256 [binary encode base64 [hash_digest sha-256 $plain]]]]}]
        } finally {
            mock_rename ::tacky_omemo encrypt_message {}
            mock_rename ::tacky_omemo encrypt_message.real encrypt_message
        }
    } -result {1 0 -1 0 1 {} 1}

test message-own-upload-keeps-its-hash-for-a-forward \
    {a file of ours sent into an OMEMO chat keeps its SHA-256 on the row, so a forward after the host dropped its copy still tells it} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        set path /tmp/fwdown_[pid].bin
        set f [open $path wb]; puts -nonewline $f "own bytes"; close $f
        mock_rename ::tacky_file upload upload.real
        mock_proc ::tacky_file upload {args} { {*}[dict get $args -command] $::_own_url }
        set ::_own_url $fwd_aesgcm
        try {
            set ts [tacky message send_file -acc $acc -chat bob@example.com -path $path]
        } finally {
            mock_rename ::tacky_file upload {}
            mock_rename ::tacky_file upload.real upload
        }
        file delete $path
        set row [$::_client message messagestore rowAt bob@example.com $ts]
        set share [$::_client message shares withHash bob@example.com $row [lindex [dict get $row attachments] 0]]
        expr {[dict getdef $share sha256 ""] eq [binary encode base64 [hash_digest sha-256 "own bytes"]]}
    } -result 1

test message-forward-aesgcm-into-plaintext-reuploads \
    {encrypted media forwarded into a plaintext chat leaves an uploading row and no key on the wire} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set tmp /tmp/fwdtest_[pid].png
        set f [open $tmp w]; puts -nonewline $f "data"; close $f
        msg_store [list [msg_msg timestamp 2000000 body "" \
            attachments [list [dict create url $fwd_aesgcm path $tmp type image name pic.png \
                size 4 mime image/png kind "" duration 0]]]]
        $::_client conn clear
        # Upload stalls at discovery (mock server never replies) -> stays uploading.
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        set row [fwd_row bob@example.com]
        set att [lindex [dict get $row content attachments] 0]
        set res [list [fwd_messages_written] [dict get $row server_status] \
            [dict get $att url] [dict get $att path] [dict get $row forward_from]]
        file delete $tmp
        set res
    } -result [list 0 uploading "" /tmp/fwdtest_[pid].png alice@example.com]

test message-forward-aesgcm-reupload-completes \
    {the fresh cleartext url takes the key-bearing one's place on the wire and the row} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set tmp /tmp/fwdtest_[pid].png
        set f [open $tmp w]; puts -nonewline $f "data"; close $f
        msg_store [list [msg_msg timestamp 2000000 body "" \
            attachments [list [dict create url $fwd_aesgcm path $tmp type image name pic.png \
                size 4 mime image/png kind "" duration 0]]]]
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        set row [fwd_row bob@example.com]
        set att [lindex [dict get $row content attachments] 0]
        $::_client message OnForwardUploaded bob@example.com [dict get $row own_id] \
            [dict get $row timestamp] $att \
            [dict create name "" from alice@example.com date 2 peer "" id ""] "" \
            https://dl.example/GET/fresh.png
        set stanza [lindex [$::_client conn get_written] end]
        set xml [::tacky::core::xml::write $stanza]
        set row [fwd_row bob@example.com]
        set res [list [string first aesgcm $xml] [xsearch $stanza body -get body] \
            [xsearch $stanza x -ns jabber:x:oob url -get body] \
            [llength [xsearch $stanza forwarded -ns urn:xmpp:forward:0]] \
            [dict get $row server_status] \
            [dict get [lindex [dict get $row content attachments] 0] url]]
        file delete $tmp
        set res
    } -result {-1 https://dl.example/GET/fresh.png https://dl.example/GET/fresh.png 1 pending https://dl.example/GET/fresh.png}

# A page moves its files itself: it is asked, and `uploaded` ends the row.
proc fwd_needed {} {
    lmap e [lsearch -all -inline -index 0 $::fwd_page <UploadNeeded>] { lrange $e 1 end }
}
test message-forward-aesgcm-into-plaintext-by-a-host-that-uploads \
    {an encrypted file forwarded into a chat in the clear, on a host that moves files itself: <UploadNeeded> with the original's link; an encrypted upload is refused, a failed one asked for again by retry_upload; the clear link ends the forward and no key is on the wire} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        msg_store [list [msg_msg timestamp 2000000 body "" \
            attachments [list [dict create url $fwd_aesgcm path "" type image name pic.png \
                size 4 mime image/png kind "" duration 0]]]]
        set ::fwd_page {}
        tacky listen message <UploadNeeded> {apply {{ev} { lappend ::fwd_page [list <UploadNeeded> {*}$ev] }}}
        set ::tacky_message::HostUploadsForTest 0
        try {
            $::_client conn clear
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
            update
            set id [dict get [fwd_row bob@example.com] id]
            set out [list [dict get [lindex [fwd_needed] 0] -path] \
                [expr {[dict get [lindex [fwd_needed] 0] -source] eq $fwd_aesgcm}]]
            foreach url [list $fwd_aesgcm ""] {
                tacky message uploaded -acc $acc -chat bob@example.com -id $id -url $url
                update
                lappend out [dict get [fwd_row bob@example.com] server_status] [fwd_messages_written]
                tacky message retry_upload -acc $acc -chat bob@example.com -id $id
                update
            }
            lappend out [llength [fwd_needed]] [dict get [fwd_row bob@example.com] server_status]
            tacky message uploaded -acc $acc -chat bob@example.com -id $id -url https://dl.example/GET/fresh.png
            update
            set stanza [lindex [$::_client conn get_written] end]
            lappend out [string first aesgcm [::tacky::core::xml::write $stanza]] \
                [xsearch $stanza x -ns jabber:x:oob url -get body] \
                [llength [xsearch $stanza forwarded -ns urn:xmpp:forward:0]] \
                [dict get [fwd_row bob@example.com] server_status] [fwd_messages_written]
        } finally {
            set ::tacky_message::HostUploadsForTest ""
        }
    } -result {{} 1 failed 0 failed 0 3 uploading -1 https://dl.example/GET/fresh.png 1 pending 1}

test message-uploaded-tells-the-file-as-it-went-up \
    {a host changed the file before its upload: uploaded -size and -hash are what the message and the row tell; without them the row's size stands and no hash is told} \
    {*}$msg_common -body {
        set h1 [binary encode base64 [string repeat a 32]]
        set h2 [binary encode base64 [string repeat b 32]]
        set ::tacky_message::HostUploadsForTest 0
        try {
            set at 2000000
            lmap more [list {} [list -size 3 -hash $h2] {-size 3}] {
                set to to[incr at]@example.com
                $::_client omemo set_enabled -jid $to -value 0
                msg_store [list [msg_msg timestamp $at origin_id o$at own_id o$at body "" \
                    attachments [list [dict create url $fwd_aesgcm path "" type image name pic.png \
                        size 4 mime image/png kind "" duration 0 sha256 $h1]]]]
                tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $at] -to $to
                update
                tacky message uploaded -acc $acc -chat $to -id [dict get [fwd_row $to] id] \
                    -url https://dl.example/GET/$at.png {*}$more
                update
                set f [xsearch [lindex [$::_client conn get_written] end] file-sharing -ns urn:xmpp:sfs:0 file -get node]
                list [xsearch $f size -get body] [lsearch [list $h1 $h2] [xsearch $f hash -get body]] \
                    [dict get [lindex [dict get [fwd_row $to] content attachments] 0] size]
            }
        } finally {
            set ::tacky_message::HostUploadsForTest ""
        }
    } -result {{4 -1 4} {3 1 3} {3 -1 3}}

# Forwarding some files of a row (`forward -files`, since 1.3.0-rc1,
# anotherim-js #144 item 3): the 0-based places in Message.content.attachments
# a host ticked, in the row's order, one forward each as an album goes.
proc fwd_files_att {url {path ""}} {
    dict create url $url path $path type image name [file tail $url] \
        size 4 mime image/jpeg kind "" duration 0
}
proc fwd_files_album {args} {
    msg_store [list [msg_msg timestamp 2000000 origin_id A1 \
        body [dict getdef $args body https://dl.example/one.jpg] \
        attachments [lmap u {one two three} { fwd_files_att https://dl.example/$u.jpg }]]]
}
proc fwd_files_rows {chat} {
    lmap r [lsort -integer -index 0 [lmap r [msg_store_latest $chat] {
        list [dict get $r timestamp] $r }]] { lindex $r 1 }
}

test message-forward-files-sends-only-the-chosen \
    {forward -files {2 0} of a three-file row sends the first and third files only, in the row's order, the original's id on the first, no other file's url in the words} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        fwd_files_album
        $::_client conn clear
        set ts [tacky message forward -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com 2000000] -to bob@example.com -files {2 0}]
        set out [lmap s [$::_client conn get_written] {
            if {[dict get $s tag] ne "message"} continue
            list [xsearch $s x -ns jabber:x:oob url -get body] \
                [xsearch $s forwarded -ns urn:xmpp:forward:0 message -get @id] \
                [xsearch $s forwarded -ns urn:xmpp:forward:0 message body -get body]
        }]
        set rows [fwd_files_rows bob@example.com]
        list $out [lmap r $rows { list [dict get $r content caption] \
                [lmap a [dict get $r content attachments] { dict get $a url }] }] \
            [expr {$ts == [dict get [lindex $rows end] timestamp]}]
    } -result {{{https://dl.example/one.jpg A1 https://dl.example/one.jpg} {https://dl.example/three.jpg {} https://dl.example/three.jpg}} {{{} https://dl.example/one.jpg} {{} https://dl.example/three.jpg}} 1}

test message-forward-files-one-file-not-named-by-the-first \
    {forward -files {1} of a row whose body is its first file's url sends the second file alone, its words neither the first url nor anything else} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        fwd_files_album
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com 2000000] -to bob@example.com -files {1}
        set s [lindex [$::_client conn get_written] end]
        set r [fwd_row bob@example.com]
        list [fwd_messages_written] [xsearch $s body -get body] \
            [xsearch $s forwarded -ns urn:xmpp:forward:0 message body -get body] \
            [string first one.jpg [::tacky::core::xml::write $s]] \
            [dict get $r content caption] \
            [lmap a [dict get $r content attachments] { dict get $a url }]
    } -result {1 https://dl.example/two.jpg https://dl.example/two.jpg -1 {} https://dl.example/two.jpg}

test message-forward-files-without-the-first-names-no-original \
    {files of a room's album forwarded without its first (-files, or a first with no url yet) name neither the album's id nor its stanza-id, which are the first file's, on the wire and on the row; with the first they do} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set room room@muc.example.com?join
        foreach {ts first} {2000000 https://dl.example/one.jpg 3000000 {}} {
            msg_store [list [msg_msg timestamp $ts chat_jid $room \
                from_jid room@muc.example.com/alice origin_id A$ts server_id S$ts body "" \
                attachments [list [fwd_files_att $first] \
                    [fwd_files_att https://dl.example/two.jpg] [fwd_files_att https://dl.example/three.jpg]]]]
        }
        lmap {ts files} {2000000 {1} 2000000 {1 2} 2000000 {0 2} 3000000 all} {
            $::_client conn clear
            tacky message forward -acc $acc -chat $room -id [row_id $acc $room $ts] \
                -to bob@example.com {*}[if {$files ne "all"} { list -files $files }]
            set wire [lmap s [$::_client conn get_written] {
                if {[dict get $s tag] ne "message"} continue
                set m [xsearch $s forwarded -ns urn:xmpp:forward:0 message -get node]
                list [xsearch $m -get @id] [xsearch $m stanza-id -get @id]
            }]
            set row [lindex [$::_client message messagestore rows bob@example.com] end-[expr {[llength $wire] - 1}]]
            list $wire [dict get $row forward orig_id]
        }
    } -result {{{{{} {}}} {}} {{{{} {}} {{} {}}} {}} {{{A2000000 S2000000} {{} {}}} A2000000} {{{{} {}} {{} {}}} {}}}

test message-forward-files-caption-with-the-last-chosen \
    {a folded caption goes with the last chosen file, the first chosen without words} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        fwd_files_album
        msg_store [list [msg_msg timestamp 2000500 body "three views"]]
        $::_client message messagestore foldCaption alice@example.com 2000500 2000000
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com 2000000] -to bob@example.com -files {0 1}
        lmap r [fwd_files_rows bob@example.com] {
            list [dict get $r content caption] [lmap a [dict get $r content attachments] { dict get $a url }]
        }
    } -result {{{} https://dl.example/one.jpg} {{three views} https://dl.example/two.jpg}}

test message-forward-files-bad-places-send-nothing \
    {an empty -files, a place out of range, a negative or a word, or a chosen file with no url yet is an error and nothing is sent or stored} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        fwd_files_album
        msg_store [list [msg_msg timestamp 3000000 body "" \
            attachments [list [fwd_files_att https://dl.example/a.jpg] [fwd_files_att ""]]]]
        $::_client conn clear
        set out {}
        foreach {ts files} {2000000 {} 2000000 {3} 2000000 {-1} 2000000 {0 x} 3000000 {1}} {
            lappend out [catch {tacky message forward -acc $acc -chat alice@example.com \
                -id [row_id $acc alice@example.com $ts] -to bob@example.com -files $files}]
        }
        list $out [fwd_messages_written] [llength [msg_store_latest bob@example.com]]
    } -result {{1 1 1 1 1} 0 0}

test message-forward-files-aesgcm-into-plaintext-reuploads-the-chosen \
    {an OMEMO-sealed row's second file alone forwarded into a plaintext chat goes up again from its own copy, no key on the wire, the first file left} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set dir [file join [::tcltest::temporaryDirectory] fwdfiles-[pid]]
        file mkdir $dir
        set paths {}
        foreach n {1 2} {
            set p [file join $dir p$n.png]
            set f [open $p w]; puts -nonewline $f "data $n"; close $f
            lappend paths $p
        }
        set k "#[string repeat 0a 12][string repeat 1b 32]"
        msg_store [list [msg_msg timestamp 2000000 body "" encryption omemo \
            attachments [list [fwd_files_att aesgcm://dl.example/p1.png$k [lindex $paths 0]] \
                [fwd_files_att aesgcm://dl.example/p2.png$k [lindex $paths 1]]]]]
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com 2000000] -to bob@example.com -files {1}
        set rows [msg_store_latest bob@example.com]
        set att [lindex [dict get [lindex $rows 0] content attachments] 0]
        set res [list [llength $rows] [fwd_messages_written] [dict get [lindex $rows 0] server_status] \
            [dict get $att url] [expr {[dict get $att path] eq [lindex $paths 1]}]]
        file delete -force $dir
        set res
    } -result {1 0 uploading {} 1}

test message-forward-files-into-omemo-seals-the-chosen \
    {the second file alone into an OMEMO chat rides inside the envelope, its url reused; nothing of either file beside the ciphertext} -constraints omemoBuilt \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        fwd_files_album
        set ::_enc_seen {}
        mock_rename ::tacky_omemo encrypt_message encrypt_message.real
        mock_proc ::tacky_omemo encrypt_message {chatJid plaintext {extra {}}} {
            lappend ::_enc_seen [list $plaintext $extra]
            return [list [j encrypted -ns [::xmpp::client::omemo::ns legacy] { j payload -body ZmFrZQ== }]]
        }
        try {
            $::_client conn clear
            tacky message forward -acc $acc -chat alice@example.com \
                -id [row_id $acc alice@example.com 2000000] -to bob@example.com -files {1}
            set stanza [lindex [$::_client conn get_written] end]
            set xml [::tacky::core::xml::write $stanza]
            lassign [lindex $::_enc_seen 0] plain extra
            set sfs [lindex [lsearch -inline -index 1 [lmap n $extra {list $n [dict get $n tag]}] file-sharing] 0]
            set r [fwd_row bob@example.com]
            list [llength $::_enc_seen] $plain [string first dl.example $xml] \
                [xsearch $sfs sources url-data -get @target] [dict get $r encryption] \
                [lmap a [dict get $r content attachments] { dict get $a url }]
        } finally {
            mock_rename ::tacky_omemo encrypt_message {}
            mock_rename ::tacky_omemo encrypt_message.real encrypt_message
        }
    } -result {1 https://dl.example/two.jpg -1 https://dl.example/two.jpg omemo https://dl.example/two.jpg}

# Issue 13: several messages forwarded with a comment arrived out of order,
# the last forward first, then the comment, then the rest. Into an OMEMO
# chat the first sends park for keys (NOT_READY); the keys came in before
# the last of them, which went out at once, ahead of the parked ones. A
# chat's sends now leave in the order they were made: one made while an
# earlier one is held waits behind it.
proc fwd_order_stub {} {
    set ::_fwd_ready 0
    set ::_fwd_stuck ""
    set ::_fwd_sealed {}
    mock_rename ::tacky_omemo encrypt_message encrypt_message.real
    mock_proc ::tacky_omemo encrypt_message {chatJid plaintext {extra {}}} {
        set words [lindex [split $plaintext \n] end]
        if {!$::_fwd_ready || $words eq $::_fwd_stuck} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "keys being fetched"
        }
        lappend ::_fwd_sealed $words
        return [list [j encrypted -ns [::xmpp::client::omemo::ns legacy] { j payload -body ZmFrZQ== }]]
    }
}
proc fwd_order_unstub {} {
    mock_rename ::tacky_omemo encrypt_message {}
    mock_rename ::tacky_omemo encrypt_message.real encrypt_message
}

test message-forward-order-omemo-keys-arrive-midway \
    {forwards and a comment into an OMEMO chat leave in the order they were made when the keys come in between them} -constraints omemoBuilt \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        msg_store [list [msg_msg timestamp 3000000 body one] \
            [msg_msg timestamp 4000000 body two] \
            [msg_msg timestamp 5000000 body three]]
        fwd_order_stub
        try {
            $::_client conn clear
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 3000000] -to bob@example.com
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 4000000] -to bob@example.com
            # The keys are in: the last forward would have gone at once,
            # ahead of the two parked; it takes them with it, first.
            set ::_fwd_ready 1
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5000000] -to bob@example.com
            tacky message send -acc $acc -chat bob@example.com -body comment
            set early $::_fwd_sealed
            # The keys' own event finds nothing left to send.
            $::_client message OnOmemoSessionReady -jid bob@example.com
            set rows [lmap r [msg_store_latest bob@example.com] {dict get $r server_status}]
            list $early $::_fwd_sealed [fwd_messages_written] $rows
        } finally {
            fwd_order_unstub
        }
    } -result {{one two three comment} {one two three comment} 4 {pending pending pending pending}}

test message-forward-order-held-until-keys \
    {a send behind a forward still waiting for keys waits too, and both go in order when they come} -constraints omemoBuilt \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        msg_store [list [msg_msg timestamp 3000000 body one]]
        fwd_order_stub
        try {
            $::_client conn clear
            set ::_fwd_ready 1
            set ::_fwd_stuck one
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 3000000] -to bob@example.com
            tacky message send -acc $acc -chat bob@example.com -body comment
            set early [list $::_fwd_sealed [fwd_messages_written]]
            set ::_fwd_stuck ""
            $::_client message OnOmemoSessionReady -jid bob@example.com
            list $early $::_fwd_sealed [fwd_messages_written]
        } finally {
            fwd_order_unstub
        }
    } -result {{{} 0} {one comment} 2}

test message-forward-order-terminal-releases \
    {a held send that fails for good lets the ones behind it go, in order} -constraints omemoBuilt \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        msg_store [list [msg_msg timestamp 3000000 body one] \
            [msg_msg timestamp 4000000 body two]]
        fwd_order_stub
        try {
            $::_client conn clear
            set ::_fwd_ready 1
            set ::_fwd_stuck one
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 3000000] -to bob@example.com
            set first [dict get [fwd_row bob@example.com] own_id]
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 4000000] -to bob@example.com
            tacky message send -acc $acc -chat bob@example.com -body comment
            set early $::_fwd_sealed
            $::_client message MarkOutgoingFailed bob@example.com $first encrypt
            list $early $::_fwd_sealed [fwd_messages_written]
        } finally {
            fwd_order_unstub
        }
    } -result {{} {two comment} 2}

test message-forward-order-behind-reupload \
    {sends after a forward whose file goes up again wait for it, and leave after it in order} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set tmp /tmp/fwdorder_[pid].png
        set f [open $tmp w]; puts -nonewline $f "data"; close $f
        msg_store [list [msg_msg timestamp 2000000 body "" \
            attachments [list [dict create url $fwd_aesgcm path $tmp type image name pic.png \
                size 4 mime image/png kind "" duration 0]]] \
            [msg_msg timestamp 3000000 body two]]
        $::_client conn clear
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        set row [lindex [lmap r [msg_store_latest bob@example.com] {
            if {[dict get $r server_status] ne "uploading"} continue; set r}] 0]
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 3000000] -to bob@example.com
        tacky message send -acc $acc -chat bob@example.com -body comment
        set early [fwd_messages_written]
        set att [lindex [dict get $row content attachments] 0]
        $::_client message OnForwardUploaded bob@example.com [dict get $row own_id] \
            [dict get $row timestamp] $att \
            [dict create name "" from alice@example.com date 2 peer "" id ""] "" \
            https://dl.example/GET/fresh.png
        set bodies [lmap s [$::_client conn get_written] {
            if {[dict get $s tag] ne "message"} continue
            lindex [split [xsearch $s body -get body] \n] end
        }]
        file delete $tmp
        list $early $bodies
    } -result {0 {https://dl.example/GET/fresh.png two comment}}

# Issue 13 as it was reported: the app sends the comment first, then the
# forwards oldest first, into an OMEMO room; the keys come in before the
# last forward, which before 1.1.19 went at once, ahead of the three parked
# (the room saw the last forward, then the comment, then the rest). The
# room gets them in the order they were made.
test message-forward-order-room-comment-first \
    {a comment and three forwards into an OMEMO room leave in the order the app made them when the keys come in before the last} -constraints omemoBuilt \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 3000000 body one] \
            [msg_msg timestamp 4000000 body two] \
            [msg_msg timestamp 5000000 body three]]
        # The room is an OMEMO one (members-only, non-anonymous, not
        # switched off): what omemo's own room tests cover, taken as given.
        # It has said so here before: a room never heard takes nothing yet
        # (test_room_unheard.tcl).
        $::_client muc KeepFeatures room@conf.example.com {muc_membersonly muc_nonanonymous}
        mock_rename ::tacky_omemo IsEnabled IsEnabled.real
        mock_proc ::tacky_omemo IsEnabled {peerJid} {
            expr {[string match room@conf.example.com* $peerJid]
                || [$self IsEnabled.real $peerJid]}
        }
        fwd_order_stub
        try {
            $::_client conn clear
            tacky message send -acc $acc -chat room@conf.example.com?join -body comment
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 3000000] -to room@conf.example.com?join
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 4000000] -to room@conf.example.com?join
            set ::_fwd_ready 1
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5000000] -to room@conf.example.com?join
            set tos [lsort -unique [lmap s [$::_client conn get_written] {
                if {[dict get $s tag] ne "message"} continue
                dict get $s attrs to
            }]]
            list $::_fwd_sealed [fwd_messages_written] $tos
        } finally {
            fwd_order_unstub
            mock_rename ::tacky_omemo IsEnabled {}
            mock_rename ::tacky_omemo IsEnabled.real IsEnabled
        }
    } -result {{comment one two three} 4 room@conf.example.com}

# Audit S33: the file module saying there is no plaintext copy after all
# (the download gone from disk) fails the forward's row rather than leave it
# `uploading` for good.
test message-forward-aesgcm-copy-refused-fails-the-row \
    {a downloaded share whose plaintext copy the file module refuses leaves a failed row, not an uploading one} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        msg_store [list [msg_msg timestamp 2000000 body "" \
            attachments [list [dict create url $fwd_aesgcm path "" type image name pic.png \
                size 4 mime image/png kind "" duration 0]]]]
        mock_rename ::tacky_file describe describe.real
        mock_proc ::tacky_file describe {args} {
            return [dict create downloaded 1]
        }
        try {
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        } finally {
            mock_rename ::tacky_file describe {}
            mock_rename ::tacky_file describe.real describe
        }
        dict get [fwd_row bob@example.com] server_status
    } -result failed

# The file module stood in for: an upload that ends at once under a fresh
# cleartext url and says what it was handed; a download that ends at once;
# a plaintext copy at a path named by the cache's hash, as PlainPath has it.
proc fwd_stub_files {args} {
    array set o {-downloaded 1 -plain ""}
    array set o $args
    set ::_fwd_up {}
    set ::_fwd_down {}
    set ::_fwd_downloaded $o(-downloaded)
    set ::_fwd_plain $o(-plain)
    foreach m {upload download describe plain_copy} {
        mock_rename ::tacky_file $m $m.real
    }
    mock_proc ::tacky_file upload {args} {
        set path [dict get $args -path]
        lappend ::_fwd_up [list $path [file exists $path] [dict get $args -encrypt]]
        {*}[dict get $args -command] https://dl.example/GET/fresh/[file tail $path]
    }
    mock_proc ::tacky_file download {args} {
        lappend ::_fwd_down [dict get $args -url]
        set ::_fwd_downloaded 1
        {*}[dict get $args -command] ""
    }
    mock_proc ::tacky_file describe {args} {
        return [dict create downloaded $::_fwd_downloaded]
    }
    mock_proc ::tacky_file plain_copy {args} {
        if {!$::_fwd_downloaded || $::_fwd_plain eq ""} { error "file is not on disk" }
        return $::_fwd_plain
    }
}

proc fwd_unstub_files {} {
    foreach m {upload download describe plain_copy} {
        mock_rename ::tacky_file $m {}
        mock_rename ::tacky_file $m.real $m
    }
}

# A plaintext copy where the scratch keeps one: under the cache's hash.
proc fwd_plain_scratch {} {
    set dir /tmp/fwdscratch_[pid]
    file mkdir $dir
    set p [file join $dir 5f3a9c.png]
    set f [open $p wb]; puts -nonewline $f "plain picture"; close $f
    return $p
}

# The user's 2026-10-25 report: an OMEMO picture forwarded into an open
# room went out with the original's body -- the aesgcm:// url, key and all
# -- inside <forwarded/>, and the row kept it, so the room, its archive and
# our own view showed the key as text over the picture. A received XEP-0454
# share's row has that url as its body, as here.
test message-forward-omemo-file-into-plain-room-carries-no-key \
    {with file_never_plain 0, an OMEMO file forwarded into a plain room goes up again in the clear and nothing of its aesgcm:// url is on the wire or the row} \
    {*}$msg_common -body {
        msg_muc_join room@muc.example.com me
        $::_client omemo set_enabled -jid room@muc.example.com -value 0
        tacky setting set -key file_never_plain -value 0
        set plain [fwd_plain_scratch]
        msg_store [list [msg_msg timestamp 2000000 body $fwd_aesgcm encryption omemo \
            attachments [list [dict create url $fwd_aesgcm path "" type image name image-42.png \
                size 13 mime image/png kind "" duration 0]]]]
        fwd_stub_files -plain $plain
        try {
            $::_client conn clear
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] \
                -to room@muc.example.com?join
        } finally {
            fwd_unstub_files
        }
        set stanza [lindex [$::_client conn get_written] end]
        set xml [::tacky::core::xml::write $stanza]
        set fwd [lindex [xsearch $stanza forwarded -ns urn:xmpp:forward:0] 0]
        set row [fwd_row room@muc.example.com?join]
        set res [list [string first aesgcm $xml] [string first 1b1b1b $xml] \
            [xsearch $stanza body -get body] \
            [xsearch $stanza x -ns jabber:x:oob url -get body] \
            [xsearch $fwd message body -get body] \
            [dict get $row content caption] \
            [dict get [$::_client message messagestore rowAt room@muc.example.com?join [dict get $row timestamp]] body] \
            [string first aesgcm [dict get [$::_client message messagestore rowAt room@muc.example.com?join [dict get $row timestamp]] raw_xml]] \
            [dict get [lindex [dict get $row content attachments] 0] url] \
            [lmap u $::_fwd_up {file tail [lindex $u 0]}] [lindex $::_fwd_up 0 2] \
            [file exists [file join [file dirname $plain] forward-[dict get $row own_id]]] \
            [dict get $row forward_author]]
        file delete -force [file dirname $plain]
        tacky setting set -key file_never_plain -value ""
        set res
    } -result {-1 -1 https://dl.example/GET/fresh/image-42.png https://dl.example/GET/fresh/image-42.png https://dl.example/GET/fresh/image-42.png {} https://dl.example/GET/fresh/image-42.png -1 https://dl.example/GET/fresh/image-42.png image-42.png 0 0 someone}

# A picture that went up again for a forward is opened by its fresh url, so
# the view must be handed the row once the url is on it: the <New> the
# forward emits carries the share with no url yet, and a view that only got
# the status afterwards held a picture it could not open until it read the
# chat again from the store.
test message-forward-reupload-redraws-the-row-with-the-url \
    {an OMEMO picture forwarded into a plain room comes again as <Edited> with the fresh url, the row the store answers} \
    {*}$msg_common -body {
        msg_muc_join room@muc.example.com me
        $::_client omemo set_enabled -jid room@muc.example.com -value 0
        set plain [fwd_plain_scratch]
        msg_store [list [msg_msg timestamp 2000000 body $fwd_aesgcm encryption omemo \
            attachments [list [dict create url $fwd_aesgcm path "" type image name image-42.png \
                size 13 mime image/png kind "" duration 0]]]]
        fwd_stub_files -plain $plain
        set ::_fwd_seen {}
        set ::_fwd_edited {}
        tacky listen -tag fwdseen message <New> {apply {{ev} {
            set m [dict get $ev -message]
            lappend ::_fwd_seen new [dict get [lindex [dict get $m content attachments] 0] url]
        }}}
        tacky listen -tag fwdedit message <Edited> {apply {{ev} {
            set m [dict get $ev -message]
            lappend ::_fwd_seen edited [dict get [lindex [dict get $m content attachments] 0] url]
            set ::_fwd_edited $m
        }}}
        try {
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] \
                -to room@muc.example.com?join
        } finally {
            tacky unlisten fwdseen
            tacky unlisten fwdedit
            fwd_unstub_files
        }
        file delete -force [file dirname $plain]
        set row [fwd_row room@muc.example.com?join]
        list $::_fwd_seen \
            [expr {[dict getdef $::_fwd_edited content {}] eq [dict get $row content]}] \
            [dict getdef $::_fwd_edited forward_author ""]
    } -result {{new {} edited https://dl.example/GET/fresh/image-42.png} 1 someone}

test message-forward-reupload-keeps-the-caption \
    {a captioned OMEMO picture forwarded into a plain chat keeps its caption on the row once its fresh url is on it} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set plain [fwd_plain_scratch]
        msg_store [list [msg_msg timestamp 2000000 body "a cat on the roof" encryption omemo \
            attachments [list [dict create url $fwd_aesgcm path "" type image name cat.png \
                size 13 mime image/png kind "" duration 0]]]]
        fwd_stub_files -plain $plain
        set ::_fwd_caps {}
        tacky listen -tag fwdcap message <New> {apply {{ev} {
            lappend ::_fwd_caps [dict get $ev -message content caption]
        }}}
        tacky listen -tag fwdcap2 message <Edited> {apply {{ev} {
            lappend ::_fwd_caps [dict get $ev -message content caption]
        }}}
        try {
            $::_client conn clear
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        } finally {
            tacky unlisten fwdcap
            tacky unlisten fwdcap2
            fwd_unstub_files
        }
        file delete -force [file dirname $plain]
        set stanza [lindex [$::_client conn get_written] end]
        set fwd [lindex [xsearch $stanza forwarded -ns urn:xmpp:forward:0] 0]
        set row [fwd_row bob@example.com]
        list $::_fwd_caps [dict get $row content caption] \
            [dict get [lindex [dict get $row content attachments] 0] url] \
            [xsearch $fwd message body -get body]
    } -result {{{a cat on the roof} {a cat on the roof}} {a cat on the roof} https://dl.example/GET/fresh/cat.png {a cat on the roof}}

test message-forward-aesgcm-not-downloaded-fetches-first \
    {encrypted media not on this device yet is downloaded, opened and uploaded in the clear, rather than refused} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set plain [fwd_plain_scratch]
        msg_store [list [msg_msg timestamp 2000000 body $fwd_aesgcm \
            attachments [list [dict create url $fwd_aesgcm path "" type image name pic.png \
                size 4 mime image/png kind "" duration 0]]]]
        fwd_stub_files -downloaded 0 -plain $plain
        try {
            $::_client conn clear
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        } finally {
            fwd_unstub_files
        }
        set stanza [lindex [$::_client conn get_written] end]
        set row [fwd_row bob@example.com]
        set res [list [expr {$::_fwd_down eq [list $fwd_aesgcm]}] \
            [lmap u $::_fwd_up {file tail [lindex $u 0]}] [lindex $::_fwd_up 0 1] \
            [dict get $row server_status] [xsearch $stanza body -get body] \
            [string first aesgcm [::tacky::core::xml::write $stanza]]]
        file delete -force [file dirname $plain]
        set res
    } -result {1 pic.png 1 pending https://dl.example/GET/fresh/pic.png -1}

test message-forward-aesgcm-download-failed-fails-the-row \
    {a download that fails leaves the forward's row failed, with nothing on the wire} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        msg_store [list [msg_msg timestamp 2000000 body $fwd_aesgcm \
            attachments [list [dict create url $fwd_aesgcm path "" type image name pic.png \
                size 4 mime image/png kind "" duration 0]]]]
        fwd_stub_files -downloaded 0
        mock_proc ::tacky_file download {args} {
            {*}[dict get $args -onerror] "HTTP 404"
        }
        try {
            $::_client conn clear
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        } finally {
            fwd_unstub_files
        }
        list [dict get [fwd_row bob@example.com] server_status] [fwd_messages_written] [llength $::_fwd_up]
    } -result {failed 0 0}

# Into an OMEMO chat the aesgcm:// url is reused as it is: it rides inside
# the envelope, the key with it, and nothing goes up again.
test message-forward-aesgcm-into-omemo-reuses-the-url \
    {encrypted media forwarded into an OMEMO chat reuses its aesgcm:// url inside the envelope and uploads nothing} -constraints omemoBuilt \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        msg_store [list [msg_msg timestamp 2000000 body $fwd_aesgcm encryption omemo \
            attachments [list [dict create url $fwd_aesgcm path "" type image name pic.png \
                size 4 mime image/png kind "" duration 0]]]]
        set ::_enc_seen {}
        mock_rename ::tacky_omemo encrypt_message encrypt_message.real
        mock_proc ::tacky_omemo encrypt_message {chatJid plaintext {extra {}}} {
            set ::_enc_seen [list $plaintext $extra]
            return [list [j encrypted -ns [::xmpp::client::omemo::ns legacy] { j payload -body ZmFrZQ== }]]
        }
        fwd_stub_files
        try {
            $::_client conn clear
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        } finally {
            fwd_unstub_files
            mock_rename ::tacky_omemo encrypt_message {}
            mock_rename ::tacky_omemo encrypt_message.real encrypt_message
        }
        set stanza [lindex [$::_client conn get_written] end]
        set row [fwd_row bob@example.com]
        lassign $::_enc_seen plain extra
        list [expr {$plain eq $fwd_aesgcm}] [string first aesgcm [::tacky::core::xml::write $stanza]] \
            [llength $::_fwd_up] [dict get $row encryption] \
            [expr {[dict get [lindex [dict get $row content attachments] 0] url] eq $fwd_aesgcm}] \
            [dict get $row content caption]
    } -result {1 -1 0 omemo 1 {}}

# A sealed file whose caption came as an encrypted message of its own,
# folded into it (XEP-0367; anotherim-js #133): forwarded into an OMEMO chat
# the caption rides inside the envelope as the original's words.
test message-forward-omemo-file-folded-caption-goes-inside \
    {an OMEMO file with a folded OMEMO caption forwards into an OMEMO chat with the caption as the inner body, inside the envelope} -constraints omemoBuilt \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        msg_store [list [msg_msg timestamp 2000000 body $fwd_aesgcm encryption omemo origin_id F1 \
            attachments [list [dict create url $fwd_aesgcm path "" type image name pic.png \
                size 4 mime image/png kind "" duration 0]]] \
            [msg_msg timestamp 2100000 body "sealed words" encryption omemo \
                attach_to F1 attached_ts 2000000]]
        set ::_enc_seen {}
        mock_rename ::tacky_omemo encrypt_message encrypt_message.real
        mock_proc ::tacky_omemo encrypt_message {chatJid plaintext {extra {}}} {
            set ::_enc_seen [list $plaintext $extra]
            return [list [j encrypted -ns [::xmpp::client::omemo::ns legacy] { j payload -body ZmFrZQ== }]]
        }
        fwd_stub_files
        try {
            $::_client conn clear
            tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        } finally {
            fwd_unstub_files
            mock_rename ::tacky_omemo encrypt_message {}
            mock_rename ::tacky_omemo encrypt_message.real encrypt_message
        }
        set stanza [lindex [$::_client conn get_written] end]
        set row [fwd_row bob@example.com]
        lassign $::_enc_seen plain extra
        set fwd [lsearch -inline -index 1 [lmap n $extra {list $n [dict get $n tag]}] forwarded]
        list [string first "sealed words" [::tacky::core::xml::write $stanza]] \
            [xsearch [lindex $fwd 0] message body -get body] \
            [dict get $row content caption] [llength $::_fwd_up]
    } -result {-1 {sealed words} {sealed words} 0}

test message-forward-plain-body-drops-the-key \
    {ForwardPlainBody drops the share's aesgcm:// url and any other, keeps the words, and leaves a body without one alone} \
    {*}$msg_common -body {
        list [ForwardPlainBody $fwd_aesgcm $fwd_aesgcm] \
             [ForwardPlainBody "look $fwd_aesgcm" $fwd_aesgcm] \
             [ForwardPlainBody "see $fwd_aesgcm here" ""] \
             [ForwardPlainBody "  plain words  " https://dl.example/GET/pic.png] \
             [ForwardPlainBody https://dl.example/GET/pic.png https://dl.example/GET/pic.png]
    } -result {{} look {see  here} {  plain words  } https://dl.example/GET/pic.png}

# What such a forward from before the fix left: the room's archive and our
# own row hold the aesgcm:// url as the body beside a cleartext share. It
# shows as the file, never as words.
test message-forward-received-aesgcm-body-beside-share-is-no-caption \
    {a received forward whose inner body is an aesgcm:// url and whose share is a cleartext one has no caption} \
    {*}$msg_common -body {
        set fresh https://dl.example/GET/fresh/pic.png
        set node [j message -type chat -from bob@example.com/x {
            j body -body $fresh
            j x -ns jabber:x:oob { j url -body $fresh }
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2024-01-01T12:00:00Z
                j message -from alice@example.com -type chat { j body -body $fwd_aesgcm }
            }
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:forward:0
        }]
        set m [$::_client message ParseMessage $node -chat_jid bob@example.com \
            -timestamp 5000000 -server_id ""]
        list [attachment_caption [dict get $m body] [dict get $m attachments]] \
             [attachment_caption "words $fwd_aesgcm" [dict get $m attachments]] \
             [attachment_caption $fwd_aesgcm {}]
    } -result [list {} "words $fwd_aesgcm" $fwd_aesgcm]

# A parked forward leaves by RetrySend, which rebuilds the wrapper from the
# row: the header survives the retry, as the share does.
test message-forward-retry-rebuilds-the-wrapper \
    {RetrySend of a forward row carries <forwarded/> and the stand-in body again} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        msg_store [list [msg_msg timestamp 1000000 body "hello there"]]
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1000000] -to bob@example.com
        set row [fwd_row bob@example.com]
        $::_client conn clear
        # A later stream's retry: the row is no longer on the wire.
        $::_client message ClearWired [dict get $row own_id]
        $::_client message RetrySend [dict create chat_jid bob@example.com \
            body [dict get $row content body] own_id [dict get $row own_id] encryption ""]
        set stanza [lindex [$::_client conn get_written] end]
        set fwd [lindex [xsearch $stanza forwarded -ns urn:xmpp:forward:0] 0]
        list [string equal [xsearch $stanza body -get body] "\u21aa Forwarded from alice@example.com\n\nhello there"] \
             [xsearch $fwd message -get @from] [xsearch $fwd delay -ns urn:xmpp:delay -get @stamp]
    } -result {1 alice@example.com 1970-01-01T00:00:01Z}

test message-strip-fallback-several-namespaces \
    {reply::strip_fallback removes the spans of every named namespace in one pass} \
    {*}$msg_common \
    -body {
        set node [j message {
            j body -body "bob: > quoted\nreal text"
            j fallback -ns urn:xmpp:fallback:0 -for urn:example:prefix:0 { j body -start 0 -end 5 }
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j body -start 5 -end 14 }
        }]
        set body [xsearch $node body -get body]
        list [reply::strip_fallback $node $body] \
            [reply::strip_fallback $node $body urn:example:prefix:0] \
            [reply::strip_fallback $node $body {urn:example:prefix:0 urn:xmpp:reply:0}]
    } -result {{bob: real text} {> quoted
real text} {real text}}
# XEP-0201 threads: the <thread parent/> child is a row's
# thread and parent, a send carries it and replies to the thread's root, a
# page scopes on it, `threads` lists a chat's threads, `thread_id` names the
# thread a message would open.

test message-thread-live-fields {a <thread parent/> child lands in the row and on the wire dict} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id th1 -from alice@example.com/phone {
            j body -body "in a thread"
            j stanza-id -ns urn:xmpp:sid:0 -id srvTH1 -by user@test.example.com
            j thread -parent PARENT1 -body THREAD1
        }]
        set row [msg_row {server_id srvTH1}]
        set msg [lindex [msg_store_latest alice@example.com] 0]
        list [dict get $row thread] [dict get $row thread_parent] \
             [dict get $msg thread] [dict get $msg thread_parent] [dict get $msg content body]
    } -result {THREAD1 PARENT1 THREAD1 PARENT1 {in a thread}}

test message-thread-absent-is-empty {a message without <thread/> is on the timeline} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -id th0 -from alice@example.com/phone {
            j body -body plain
            j stanza-id -ns urn:xmpp:sid:0 -id srvTH0 -by user@test.example.com
        }]
        set row [msg_row {server_id srvTH0}]
        list [dict get $row thread] [dict get $row thread_parent]
    } -result {{} {}}

test message-thread-send-replies-to-root {send -thread carries <thread/>, replies to the root with the quote, stores the clean body} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        msg_store [list [msg_msg timestamp 1000000 body "the root" server_id srvROOT origin_id ORIG-ROOT]]
        $::_client conn clear
        tacky message send -acc $acc -chat alice@example.com -body "in thread" -thread ORIG-ROOT
        set s [lindex [$::_client conn get_written] end]
        set row [msg_row {thread ORIG-ROOT}]
        list [xsearch $s thread -get body] [xsearch $s thread -get @parent] \
             [xsearch $s reply -ns urn:xmpp:reply:0 -get @id] \
             [xsearch $s body -get body] \
             [dict get $row body] [dict get $row reply_id] [dict get $row thread_parent]
    } -result {ORIG-ROOT {} ORIG-ROOT {> the root
in thread} {in thread} ORIG-ROOT {}}

test message-thread-send-explicit-reply-wins {an explicit reply inside a thread replies to that message, not the root} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        msg_store [list [msg_msg timestamp 1000000 body "the root" server_id srvR2 origin_id ORIG-R2] \
                        [msg_msg timestamp 2000000 body "earlier in thread" server_id srvE2 origin_id ORIG-E2 thread ORIG-R2]]
        $::_client conn clear
        tacky message send -acc $acc -chat alice@example.com -body "answer" -thread ORIG-R2 -reply_ts 2000000
        set s [lindex [$::_client conn get_written] end]
        list [xsearch $s thread -get body] [xsearch $s reply -ns urn:xmpp:reply:0 -get @id]
    } -result {ORIG-R2 ORIG-E2}

test message-thread-send-unknown-root {a thread whose root is not stored carries the thread and its parent, and no reply} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn clear
        tacky message send -acc $acc -chat alice@example.com -body hello -thread 3d0f2b5e-uuid -thread_parent PARENT-X
        set s [lindex [$::_client conn get_written] end]
        set row [msg_row {thread 3d0f2b5e-uuid}]
        list [xsearch $s thread -get body] [xsearch $s thread -get @parent] \
             [llength [xsearch $s reply -ns urn:xmpp:reply:0]] [xsearch $s body -get body] \
             [dict get $row thread_parent]
    } -result {3d0f2b5e-uuid PARENT-X 0 hello PARENT-X}

test message-thread-parent-is-not-the-thread {M3: send, send_file and send_album refuse a thread_parent equal to the thread (RFC 6121 5.2.5); nothing is written or stored} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn clear
        set e1 [catch {tacky message send -acc $acc -chat alice@example.com -body hello -thread T1 -thread_parent T1} m1]
        set e2 [catch {tacky message send_file -acc $acc -chat alice@example.com -url https://x.example/a.png -name a.png -size 1 -mime image/png -thread T1 -thread_parent T1} m2]
        set e3 [catch {tacky message send_album -acc $acc -chat alice@example.com -files {{url https://x.example/a.png} {url https://x.example/b.png}} -thread T1 -thread_parent T1} m3]
        list $e1 $m1 $e2 $m2 $e3 $m3 [llength [$::_client conn get_written]] [msg_row {thread T1}]
    } -result {1 {thread_parent is the thread itself} 1 {thread_parent is the thread itself} 1 {thread_parent is the thread itself} 0 {}}

test message-thread-history-scopes {history -thread "" pages the timeline, -thread T one thread, none pages every row} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body root server_id s1 origin_id o1] \
                        [msg_msg timestamp 2000000 body t1 server_id s2 origin_id o2 thread o1] \
                        [msg_msg timestamp 3000000 body main server_id s3 origin_id o3] \
                        [msg_msg timestamp 4000000 body t2 server_id s4 origin_id o4 thread o1]]
        set bodies {{msgs} { lmap m $msgs { dict get $m content body } }}
        list [apply $bodies [msg_history -chat alice@example.com -limit 10]] \
             [apply $bodies [msg_history -chat alice@example.com -limit 10 -thread ""]] \
             [apply $bodies [msg_history -chat alice@example.com -limit 10 -thread o1]] \
             [apply $bodies [msg_history -chat alice@example.com -limit 10 -thread "" -before 3000000]]
    } -result {{root t1 main t2} {root main} {t1 t2} root}

test message-thread-rootless-rows-are-on-the-timeline \
    {a row in a thread whose id names no message of the chat is paged on the timeline as well as in its thread, and says it has no root} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body root server_id s1 origin_id o1] \
                        [msg_msg timestamp 2000000 body t1 server_id s2 origin_id o2 thread o1] \
                        [msg_msg timestamp 3000000 body cheogram server_id s3 origin_id o3 thread 8c1f-uuid] \
                        [msg_msg timestamp 4000000 body main server_id s4 origin_id o4]]
        set bodies {{msgs} { lmap m $msgs { dict get $m content body } }}
        set rows [msg_history -chat alice@example.com -limit 10]
        list [apply $bodies [msg_history -chat alice@example.com -limit 10 -thread ""]] \
             [apply $bodies [msg_history -chat alice@example.com -limit 10 -thread "" -before 4000000]] \
             [apply $bodies [msg_history -chat alice@example.com -limit 10 -thread 8c1f-uuid]] \
             [lmap m $rows { dict getdef $m thread_root_ts - }]
    } -result {{root cheogram main} {root cheogram} cheogram {- 1000000 - -}}

test message-tail-names-a-rootless-thread-the-timeline \
    {<Tail> for a newest message in a thread with no root here names the timeline} \
    {*}$msg_common -body {
        set ::_tails {}
        tacky listen message <Tail> -jid alice@example.com \
            {apply {{ev} { lappend ::_tails [dict get $ev -thread] }}}
        $::_client conn feed [j message -type chat -id tr1 -from alice@example.com/phone {
            j body -body "in a thread of its own"
            j stanza-id -ns urn:xmpp:sid:0 -id srvTR1 -by user@test.example.com
            j thread -body 8c1f-uuid
        }]
        set ::_tails
    } -result {{}}

test message-thread-first-open-pages-from-the-threads-oldest-id {a thread or a timeline with nothing stored asks the archive from its own oldest id, the newest page when it has none, not from the chat's oldest row in another scope} \
    {*}$msg_common -body {
        # A thread rooted here (its id is t1's stanza-id), so neither row is
        # the timeline's, as a rootless thread's would be.
        msg_store [list [msg_msg timestamp 1000000 body t1 server_id s1 origin_id o1 thread s1] \
                        [msg_msg timestamp 2000000 body t2 server_id s2 origin_id o2 thread s1]]
        set out {}
        foreach scope {U ""} {
            $::_client conn clear
            msg_history -chat alice@example.com -limit 10 -thread $scope
            set iq [lindex [$::_client conn get_written] end]
            lappend out [mam_iq_has_rsm $iq before] [mam_iq_rsm $iq before]
        }
        set out
    } -result {1 {} 1 {}}

test message-threads-lists-with-root {threads lists each thread, newest activity first, with its root row when stored} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body root server_id s1 origin_id o1] \
                        [msg_msg timestamp 2000000 body t1 server_id s2 origin_id o2 thread o1] \
                        [msg_msg timestamp 3000000 body other server_id s3 origin_id o3 thread 3d0f2b5e-uuid] \
                        [msg_msg timestamp 4000000 body t2 server_id s4 origin_id o4 thread o1 thread_parent x]]
        lmap t [tacky message threads -acc $acc -chat alice@example.com] {
            list [dict get $t thread] [dict get $t count] [dict get $t first_ts] [dict get $t last_ts] \
                 [dict get $t root_ts] [expr {[dict exists $t root] ? [dict get $t root content body] : "-"}]
        }
    } -result {{o1 2 2000000 4000000 1000000 root} {3d0f2b5e-uuid 1 3000000 3000000 0 -}}

test message-thread-id-picks-the-reply-id {thread_id names the root by the id a reply would, and says which thread it is in} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body a server_id s1 origin_id o1] \
                        [msg_msg timestamp 2000000 body b server_id s2 origin_id o2 thread o1]]
        msg_store [list [msg_msg timestamp 3000000 chat_jid room@muc.example.com?join \
                        from_jid room@muc.example.com/bob body c server_id room-s3 origin_id o3]]
        list [tacky message thread_id -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1000000]] \
             [tacky message thread_id -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000]] \
             [tacky message thread_id -acc $acc -chat room@muc.example.com?join -id [row_id $acc room@muc.example.com?join 3000000]] \
             [catch {tacky message thread_id -acc $acc -chat alice@example.com -id no-such-row}]
    } -result {{thread o1 parent {}} {thread o2 parent o1} {thread room-s3 parent {}} 1}

test message-thread-retry-keeps-thread {RetrySend rebuilds the <thread/> from the row} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        msg_store [list [msg_msg timestamp 1000000 body root server_id s1 origin_id o1]]
        tacky message send -acc $acc -chat alice@example.com -body "in thread" -thread o1
        set row [msg_row {thread o1}]
        $::_client conn clear
        # A later stream's retry: the row is no longer on the wire.
        $::_client message ClearWired [dict get $row own_id]
        $::_client message RetrySend [dict create chat_jid alice@example.com body "in thread" \
            own_id [dict get $row own_id] encryption "" reply_id o1 reply_to alice@example.com]
        set s [lindex [$::_client conn get_written] end]
        list [xsearch $s thread -get body] [xsearch $s reply -ns urn:xmpp:reply:0 -get @id]
    } -result {o1 o1}

test message-thread-edit-keeps-thread {a correction of a threaded message carries its <thread parent/> again} \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body typo -thread 3d0f2b5e-uuid -thread_parent P0
        set row [msg_row {thread 3d0f2b5e-uuid}]
        $::_client conn clear
        tacky message edit -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com [dict get $row timestamp]] -body fixed
        set s [lindex [$::_client conn get_written] end]
        list [string equal [xsearch $s replace -ns urn:xmpp:message-correct:0 -get @id] [dict get $row own_id]] \
             [xsearch $s thread -get body] [xsearch $s thread -get @parent] [xsearch $s body -get body]
    } -result {1 3d0f2b5e-uuid P0 fixed}

test message-tail-names-the-scope {<Tail> says which thread the newest message is in} \
    {*}$msg_common -body {
        set ::_tails {}
        tacky listen message <Tail> -jid alice@example.com \
            {apply {{ev} { lappend ::_tails [dict get $ev -thread] }}}
        $::_client conn feed [j message -type chat -id tl1 -from alice@example.com/phone {
            j body -body "on the timeline"
            j stanza-id -ns urn:xmpp:sid:0 -id srvTL1 -by user@test.example.com
        }]
        $::_client conn feed [j message -type chat -id tl2 -from alice@example.com/phone {
            j body -body "in a thread"
            j stanza-id -ns urn:xmpp:sid:0 -id srvTL2 -by user@test.example.com
            j thread -body srvTL1
        }]
        set ::_tails
    } -result {{} srvTL1}

test message-thread-goto-scopes {goto -thread anchors on the nearest row in scope} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body root server_id s1 origin_id o1] \
                        [msg_msg timestamp 2000000 body t1 server_id s2 origin_id o2 thread o1] \
                        [msg_msg timestamp 3000000 body main server_id s3 origin_id o3]]
        set ::_goto {}
        tacky message goto -acc $acc -chat alice@example.com -date 1900000 -source local -thread "" \
            -command [list apply {{r} { set ::_goto $r }}]
        list [dict get $::_goto anchor] [lmap m [dict get $::_goto messages] { dict get $m content body }]
    } -result {1000000 {root main}}

# Since 1.4.0: a threaded view's data. `threads -general 1` adds the
# messages in no thread as the row of thread ""; each row has its title,
# newest message, unread and recent counts; `history`/`goto -general 1`
# page the messages in no thread alone; `mark_own_read -thread` reads one
# thread, the chat's read point moving only as far as nothing is left
# unread behind it; message <Threads> tells a change.

test message-threads-general-titles-last {threads -general 1 lists the messages in no thread as thread "", each thread titled by its subject, else its root's words, else its oldest message's first line, with its newest row} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body "hello all" server_id s1] \
                        [msg_msg timestamp 2000000 body "> a quote\n  First   line of routes \nmore" server_id s2 thread R] \
                        [msg_msg timestamp 3000000 body "root words" server_id s3 origin_id o3] \
                        [msg_msg timestamp 4000000 body "reply" server_id s4 thread s3] \
                        [msg_msg timestamp 5000000 body "photo talk" server_id s5 thread P] \
                        [msg_msg timestamp 6000000 body "[string repeat x 100]" server_id s6 thread L]]
        $::_client conn feed [j message -type chat -id ph1 -from alice@example.com/phone {
            j body -body "Alice named the topic"
            j subject -body "Photos"
            j thread -body P
            j stanza-id -ns urn:xmpp:sid:0 -id s7 -by user@test.example.com
        }]
        set all [tacky message threads -acc $acc -chat alice@example.com -general 1]
        set plain [tacky message threads -acc $acc -chat alice@example.com]
        list [lmap t $all {
                list [dict get $t thread] [dict get $t title] [dict get $t count] \
                    [dict get $t last content body]
             }] \
             [string length [dict get [lindex $all 1] title]] [string index [dict get [lindex $all 1] title] end] \
             [lmap t $plain { dict get $t thread }]
    } -result [list [list {P Photos 2 {Alice named the topic}} \
        [list L [string repeat x 79]… 1 [string repeat x 100]] \
        {s3 {root words} 1 reply} {{} {} 2 {root words}} \
        [list R {First line of routes} 1 "> a quote\n  First   line of routes \nmore"]] \
        80 … {P L s3 R}]

test message-threads-light {threads -light 1 gives each thread's id, count, stamps and recent count alone, in the same order, with no root, newest row, title or unread count; with -general the messages in no thread too} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body "root words" server_id s1] \
                        [msg_msg timestamp 2000000 body "reply" server_id s2 thread s1] \
                        [msg_msg timestamp 3000000 body "again" server_id s3 thread s1] \
                        [msg_msg timestamp 4000000 body "other" server_id s4 thread P]]
        set full [tacky message threads -acc $acc -chat alice@example.com]
        set light [tacky message threads -acc $acc -chat alice@example.com -light 1]
        list [lmap t $light { list [dict get $t thread] [dict get $t count] [dict get $t last_ts] }] \
            [lmap t $light { list [dict exists $t root] [dict exists $t last] [dict get $t root_ts] [dict exists $t title] [dict exists $t unread] }] \
            [expr {[lmap t $light { dict get $t thread }] eq [lmap t $full { dict get $t thread }]}] \
            [lmap t $full { list [dict exists $t last] [dict get $t root_ts] }] \
            [lmap t [tacky message threads -acc $acc -chat alice@example.com -light 1 -general 1] { list [dict get $t thread] [dict get $t count] }]
    } -result {{{P 1 4000000} {s1 2 3000000}} {{0 0 0 0 0} {0 0 0 0 0}} 1 {{1 0} {1 1000000}} {{P 1} {s1 2} {{} 1}}}

test message-threads-newer-subject-wins {a thread's title is its newest subject: an older one read later (the archive's) does not take its place} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body "x" server_id s1 thread T]]
        list [$::_client message messagestore setThreadTitle alice@example.com T 3000000 "New"] \
             [$::_client message messagestore setThreadTitle alice@example.com T 2000000 "Old"] \
             [dict get [lindex [tacky message threads -acc $acc -chat alice@example.com] 0] title]
    } -result {1 0 New}

test message-threads-recent-counts-the-last-30-days {recent counts each thread's messages of the last 30 days} \
    {*}$msg_common -body {
        set now [tacky::clock microseconds]
        set day [expr {86400 * 1000000}]
        msg_store [list [msg_msg timestamp [expr {$now - 50 * $day}] body quiet server_id s4 thread Z] \
                        [msg_msg timestamp [expr {$now - 40 * $day}] body old server_id s1 thread Q] \
                        [msg_msg timestamp [expr {$now - 2 * $day}] body new server_id s2 thread Q] \
                        [msg_msg timestamp [expr {$now - 1 * $day}] body new2 server_id s3 thread Q]]
        lmap t [tacky message threads -acc $acc -chat alice@example.com] {
            list [dict get $t thread] [dict get $t count] [dict get $t recent]
        }
    } -result {{Q 3 2} {Z 1 0}}

test message-thread-history-general {history and goto -general 1 page the messages in no thread alone: neither a rooted thread's rows nor a rootless one's, which the timeline ("") takes} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body root server_id s1 origin_id o1] \
                        [msg_msg timestamp 2000000 body t1 server_id s2 origin_id o2 thread o1] \
                        [msg_msg timestamp 3000000 body cheogram server_id s3 origin_id o3 thread 8c1f-uuid] \
                        [msg_msg timestamp 4000000 body main server_id s4 origin_id o4]]
        set bodies {{msgs} { lmap m $msgs { dict get $m content body } }}
        set ::_goto {}
        tacky message goto -acc $acc -chat alice@example.com -date 2900000 -source local -general 1 \
            -command [list apply {{r} { set ::_goto $r }}]
        list [apply $bodies [msg_history -chat alice@example.com -limit 10 -general 1]] \
             [apply $bodies [msg_history -chat alice@example.com -limit 10 -general 1 -before 4000000]] \
             [apply $bodies [msg_history -chat alice@example.com -limit 10 -thread ""]] \
             [apply $bodies [dict get $::_goto messages]]
    } -result {{root main} root {root cheogram main} {root main}}

test message-threads-unread-per-thread {a thread read with mark_own_read -thread leaves the others unread; the chat's read point moves only as far as nothing is unread behind it; <Threads> tells each read} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body g1 server_id s1] \
                        [msg_msg timestamp 2000000 body a1 server_id s2 thread A] \
                        [msg_msg timestamp 3000000 body b1 server_id s3 thread B] \
                        [msg_msg timestamp 4000000 body a2 server_id s4 thread A]]
        set ::_thr 0
        tacky listen message <Threads> -jid alice@example.com {apply {{ev} { incr ::_thr }}}
        set state {{} {
            set u {}
            foreach t [tacky message threads -acc $::acc -chat alice@example.com -general 1] {
                lappend u [dict get $t thread] [dict get $t unread]
            }
            set r [tacky message own_read -acc $::acc -chat alice@example.com]
            list [lsort -stride 2 $u] [dict get $r timestamp] [dict get $r unread]
        }}
        set out [list [apply $state]]
        tacky message mark_own_read -acc $acc -chat alice@example.com -thread A \
            -id [row_id $acc alice@example.com 4000000]
        update
        lappend out [apply $state] $::_thr
        tacky message mark_own_read -acc $acc -chat alice@example.com -general 1 \
            -id [row_id $acc alice@example.com 1000000]
        update
        lappend out [apply $state]
        tacky message mark_own_read -acc $acc -chat alice@example.com -thread B \
            -id [row_id $acc alice@example.com 3000000]
        update
        lappend out [apply $state] $::_thr
    } -result {{{{} 1 A 2 B 1} 0 4} {{{} 1 A 0 B 1} 0 2} 1 {{{} 0 A 0 B 1} 2000000 1} {{{} 0 A 0 B 0} 4000000 0} 3}

test message-threads-a-read-marks-what-it-lets-the-chat-pass \
    {a thread read here tells the contact so as far as nothing older is unread in another thread: the newest message of theirs up to there is marked, though the newest row there is ours; short of that nobody is told} \
    {*}$msg_common -body {
        msg_contact alice@example.com
        msg_store [list \
            [msg_msg timestamp 1000000 body a1 origin_id oa1 thread A raw_xml $::msg_markable_xml] \
            [msg_msg timestamp 2000000 body mine origin_id own1 own_id own1 thread A from_jid user@test.example.com] \
            [msg_msg timestamp 3000000 body b1 origin_id ob1 thread B raw_xml $::msg_markable_xml] \
            [msg_msg timestamp 4000000 body a2 origin_id oa2 thread A raw_xml $::msg_markable_xml]]
        set out {}
        # A up to our own row; A to its end, over B's unread; then B.
        foreach {t ts} {A 2000000 A 4000000 B 3000000} {
            $::_client conn clear
            tacky message mark_own_read -acc $acc -chat alice@example.com -thread $t \
                -id [row_id $acc alice@example.com $ts]
            lappend out [list [msg_own_read alice@example.com] [msg_written_marker displayed urn:xmpp:chat-markers:0]]
        }
        set out
    } -result {{2000000 oa1} {2000000 {}} {4000000 oa2}}

test message-threads-told-once-for-a-read-that-moved \
    {a thread read past the unread of another is told as <Threads>, though the chat's own read point stands; read again it is not} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body b1 server_id s1 thread B] \
                        [msg_msg timestamp 2000000 body a1 server_id s2 thread A]]
        update
        set ::_thr 0
        tacky listen message <Threads> -jid alice@example.com {apply {{ev} { incr ::_thr }}}
        set out {}
        foreach _ {1 2} {
            tacky message mark_own_read -acc $acc -chat alice@example.com -thread A \
                -id [row_id $acc alice@example.com 2000000]
            update
            lappend out $::_thr
        }
        lappend out [msg_own_read alice@example.com]
    } -result {1 1 0}

test message-threads-a-thread-that-reads-as-a-number-is-read {a thread named 007 is marked read as 007, not as 7: its unread count goes to 0 as another's does} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body a server_id s1 thread 007] \
                        [msg_msg timestamp 2000000 body b server_id s2 thread 0x10]]
        foreach {t ts} {007 1000000 0x10 2000000} {
            tacky message mark_own_read -acc $acc -chat alice@example.com -thread $t \
                -id [row_id $acc alice@example.com $ts]
        }
        update
        lsort [lmap t [tacky message threads -acc $acc -chat alice@example.com] { list [dict get $t thread] [dict get $t unread] }]
    } -result {{007 0} {0x10 0}}

test message-threads-told-when-a-threaded-row-lands {a row stored in a thread is told as <Threads> once for the burst; one on the timeline is not} \
    {*}$msg_common -body {
        set ::_thr 0
        tacky listen message <Threads> -jid alice@example.com {apply {{ev} { incr ::_thr }}}
        msg_store [list [msg_msg timestamp 1000000 body plain server_id s1]]
        update
        set a $::_thr
        msg_store [list [msg_msg timestamp 2000000 body t1 server_id s2 thread T] \
                        [msg_msg timestamp 3000000 body t2 server_id s3 thread T]]
        msg_store [list [msg_msg timestamp 4000000 body t3 server_id s4 thread U]]
        update
        list $a $::_thr
    } -result {0 1}

# Issue #103: another device's XEP-0490 item (mds.tcl, through
# AdvanceOwnRead) moved what `threads` answers and nothing said so.
test message-threads-told-when-a-title-is-learnt {a thread's title learnt is told as <Threads>; one older than the title kept, and an empty one, are not} \
    {*}$msg_common \
    -body {
        set told {}
        set ::_thr 0
        tacky listen message <Threads> {apply {{ev} { incr ::_thr }}}
        foreach {ts title} {20 plans 10 {old plans} 30 "  " 40 {new plans}} {
            $::_client message LearnThreadTitle alice@example.com t1 $ts $title
            update idletasks
            lappend told $::_thr
        }
        set told
    } -result {1 1 1 2}

test message-threads-told-when-the-read-point-moves {the chat's read point moved with no thread read here (another device's read, twice in a burst) is told as <Threads> once, with the counts gone by then; a move that changes nothing, and a chat with no thread, tell none} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 body g1 server_id s1] \
                        [msg_msg timestamp 2000000 body a1 server_id s2 thread A] \
                        [msg_msg timestamp 3000000 body b1 server_id s3 thread B]]
        msg_store [list [msg_msg chat_jid bob@example.com timestamp 1000000 body h server_id b1]]
        update
        set ::_thr {}
        tacky listen message <Threads> {apply {{ev} { lappend ::_thr [dict get $ev -jid] }}}
        $::_client message AdvanceOwnRead alice@example.com 2000000
        $::_client message AdvanceOwnRead alice@example.com 3000000
        $::_client message AdvanceOwnRead bob@example.com 1000000
        update
        set out [list $::_thr [lmap t [tacky message threads -acc $acc -chat alice@example.com] { dict get $t unread }]]
        $::_client message AdvanceOwnRead alice@example.com 3000000
        update
        lappend out $::_thr
    } -result {alice@example.com {0 0} alice@example.com}

# ---- the legacy OMEMO profile and the share ------------------------------------
#
# The legacy profile has no envelope: `encrypt` takes the body text alone,
# so a share's metadata and a direct file's <p2p/> ride beside the
# ciphertext -- the metadata only (no thumbnail, no hash, no source: the
# source is the aesgcm:// body the ratchet covers) -- and the reader takes
# the body as the share's source. An uploaded share's metadata is XEP-0385
# SIMS, never XEP-0447: a reader of that XEP (Dino, 2026-09-28) takes any
# <file-sharing/> as the share and, finding no source, shows the body as
# text; SIMS the legacy readers ignore, and the aesgcm:// body is a file to
# them as it always was. A direct file, which has no url for anyone, keeps
# XEP-0447 beside its <p2p/>. Under :2 nothing of it stands outside.

proc msg_with_legacy_encrypt {profile script} {
    mock_rename ::tacky_omemo encrypt_message encrypt_message.real
    mock_proc ::tacky_omemo encrypt_message {chatJid plaintext {extra {}}} \
        [format {
            set ::_enc_seen [list $plaintext $extra]
            return [list [j encrypted -ns [::xmpp::client::omemo::ns %s] { j payload -body ZmFrZQ== }]]
        } $profile]
    try {
        uplevel 1 $script
    } finally {
        mock_rename ::tacky_omemo encrypt_message {}
        mock_rename ::tacky_omemo encrypt_message.real encrypt_message
    }
}

set legacy_note_url "aesgcm://dl.example/GET/note.ogg#[string repeat 0a 12][string repeat 1b 32]"
set legacy_thumb "data:image/webp;base64,UklGRiQAAABXRUJQVlA4"

test message-legacy-omemo-share-rides-outside {under the legacy profile with legacy_file_metadata 1 a voice note's share rides beside the ciphertext as SIMS: name, size and length, no thumbnail, no hash, no source, no <file-sharing/>, no fallback; the reader takes the aesgcm body as its source and the length makes it a note} \
    {*}$msg_common -body {
        set path [makeFile "not really ogg" note.ogg]
        set share [dict create url $legacy_note_url path $path type file name note.ogg \
            size 1234 mime audio/ogg kind voice duration 3200 thumb $legacy_thumb \
            thumb_width 16 thumb_height 16]
        [$::_client cget -owner] setting set -key legacy_file_metadata -value 1
        try {
            msg_with_legacy_encrypt legacy {
                set stanza [$::_client message BuildMessageStanza wire bob@example.com \
                    $legacy_note_url o1 chat bob@example.com omemo "" "" 0 "" "" $share]
            }
        } finally {
            [$::_client cget -owner] setting set -key legacy_file_metadata -value ""
        }
        set xml [::tacky::core::xml::write $stanza]
        set ms [lindex [xsearch $stanza reference -ns urn:xmpp:reference:0 media-sharing -ns urn:xmpp:sims:1] 0]
        set seen [$::_client omemo SynthesisePlain $stanza $legacy_note_url fp legacy]
        set att [lindex [ExtractAttachments $seen $legacy_note_url] 0]
        list [llength [xsearch $stanza encrypted]] [llength [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0]] \
             [llength [xsearch $stanza reference -ns urn:xmpp:reference:0]] \
             [xsearch $ms file media-type -get body] [xsearch $ms file name -get body] \
             [xsearch $ms file length -get body] [xsearch $ms file size -get body] \
             [llength [xsearch $ms file thumbnail]] [llength [xsearch $ms file hash]] \
             [llength [xsearch $ms sources]] [llength [xsearch $stanza data -ns urn:xmpp:bob]] \
             [llength [xsearch $stanza fallback -ns urn:xmpp:fallback:0]] \
             [llength [xsearch $stanza x -ns jabber:x:oob]] \
             [string first aesgcm $xml] [string first UklGR $xml] [string first 1b1b1b $xml] \
             [llength [ExtractAttachments $seen $legacy_note_url]] \
             [dict get $att url] [dict get $att kind] [dict get $att duration] [dict get $att name] \
             [dict get $att size]
    } -result [list 1 0 1 audio/ogg note.ogg 3200 1234 0 0 0 0 0 0 -1 -1 -1 \
        1 $legacy_note_url voice 3200 note.ogg 1234]

# interop#1 S3: the installation setting legacy_file_metadata. At "0", as
# unset (since 1.2.8), an uploaded share under the legacy profile goes with
# its aesgcm:// body alone, nothing of the file in the clear; at "1" its SIMS.
proc legacy_note_wire {value} {
    [$::_client cget -owner] setting set -key legacy_file_metadata -value $value
    try {
        set path [makeFile "not really ogg" note.ogg]
        set share [dict create url $::legacy_note_url path $path type file name note.ogg \
            size 1234 mime audio/ogg kind voice duration 3200 thumb $::legacy_thumb \
            thumb_width 16 thumb_height 16]
        msg_with_legacy_encrypt legacy {
            set stanza [$::_client message BuildMessageStanza wire bob@example.com \
                $::legacy_note_url o1 chat bob@example.com omemo "" "" 0 "" "" $share]
        }
    } finally {
        [$::_client cget -owner] setting set -key legacy_file_metadata -value ""
    }
    return $stanza
}

test message-legacy-omemo-share-metadata-off-leaves-nothing-of-the-file-outside {with legacy_file_metadata 0 a voice note under the legacy profile has no SIMS, no reference and no file-sharing beside the ciphertext: the name, the size, the type and the length are nowhere in the clear, and the reader still takes the aesgcm body as a file} \
    {*}$msg_common -body {
        set stanza [legacy_note_wire 0]
        set xml [::tacky::core::xml::write $stanza]
        set seen [$::_client omemo SynthesisePlain $stanza $legacy_note_url fp legacy]
        set atts [ExtractAttachments $seen $legacy_note_url]
        list [llength [xsearch $stanza encrypted]] \
             [llength [xsearch $stanza reference -ns urn:xmpp:reference:0]] \
             [llength [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0]] \
             [string first note.ogg $xml] [string first 1234 $xml] [string first audio/ogg $xml] \
             [string first 3200 $xml] \
             [llength $atts] [dict get [lindex $atts 0] url]
    } -result [list 1 0 0 -1 -1 -1 -1 1 $legacy_note_url]

test message-legacy-omemo-share-metadata-unset-leaves-nothing-of-the-file-outside {with legacy_file_metadata unset (since 1.2.8) a voice note under the legacy profile has no SIMS, no reference and no file-sharing beside the ciphertext, as at 0} \
    {*}$msg_common -body {
        set stanza [legacy_note_wire ""]
        set xml [::tacky::core::xml::write $stanza]
        list [llength [xsearch $stanza encrypted]] \
             [llength [xsearch $stanza reference -ns urn:xmpp:reference:0]] \
             [string first note.ogg $xml] [string first 1234 $xml] [string first audio/ogg $xml] \
             [string first 3200 $xml]
    } -result {1 0 -1 -1 -1 -1}

test message-legacy-omemo-share-metadata-on-rides-outside {with legacy_file_metadata 1 a voice note under the legacy profile carries its SIMS beside the ciphertext: name, size, type and length} \
    {*}$msg_common -body {
        set stanza [legacy_note_wire 1]
        set ms [lindex [xsearch $stanza reference -ns urn:xmpp:reference:0 media-sharing -ns urn:xmpp:sims:1] 0]
        list [xsearch $ms file name -get body] [xsearch $ms file size -get body] \
             [xsearch $ms file media-type -get body] [xsearch $ms file length -get body]
    } -result {note.ogg 1234 audio/ogg 3200}

set legacy_pic_url "aesgcm://dl.example/GET/pic.png#[string repeat 0a 12][string repeat 1b 32]"

test message-legacy-omemo-picture-has-no-file-sharing {under the legacy profile a picture's wire carries no <file-sharing/> at all (Dino takes any as the share and then finds no source): with legacy_file_metadata 1, SIMS with name, size and type, no length, and the reader gets a picture, not a note} \
    {*}$msg_common -body {
        set share [dict create url $legacy_pic_url path "" type image name pic.png \
            size 597667 mime image/png kind "" duration 0 thumb $legacy_thumb \
            thumb_width 16 thumb_height 16]
        [$::_client cget -owner] setting set -key legacy_file_metadata -value 1
        try {
            msg_with_legacy_encrypt legacy {
                set stanza [$::_client message BuildMessageStanza wire bob@example.com \
                    $legacy_pic_url o3 chat bob@example.com omemo "" "" 0 "" "" $share]
            }
        } finally {
            [$::_client cget -owner] setting set -key legacy_file_metadata -value ""
        }
        set ms [lindex [xsearch $stanza reference -ns urn:xmpp:reference:0 media-sharing -ns urn:xmpp:sims:1] 0]
        set seen [$::_client omemo SynthesisePlain $stanza $legacy_pic_url fp legacy]
        set att [lindex [ExtractAttachments $seen $legacy_pic_url] 0]
        list [llength [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0]] \
             [llength [xsearch $stanza fallback -ns urn:xmpp:fallback:0]] \
             [xsearch $ms file name -get body] [xsearch $ms file size -get body] \
             [llength [xsearch $ms file length]] [llength [xsearch $ms sources]] \
             [dict get $att url] [dict get $att type] [dict get $att kind] [dict get $att name]
    } -result [list 0 0 pic.png 597667 0 0 $legacy_pic_url image "" pic.png]

# The fallback body goes with every OMEMO message (the user, 2026-10-01), a
# correction and a file share among them, and the reader takes the decrypted
# text in its place: the url a share's attachment comes from, never the
# fallback text.
test message-omemo-correction-and-share-carry-the-fallback-body {an OMEMO correction and an OMEMO file share each go out with the fallback body and the marker, and the share read back has the decrypted url as its body and source} \
    {*}$msg_common -body {
        set share [dict create url $legacy_pic_url path "" type image name pic.png \
            size 597667 mime image/png kind "" duration 0]
        msg_with_legacy_encrypt legacy {
            set fix [$::_client message BuildMessageStanza wire bob@example.com \
                "fixed" o5 chat bob@example.com omemo "" "" 0 m1]
            set pic [$::_client message BuildMessageStanza wire bob@example.com \
                $legacy_pic_url o6 chat bob@example.com omemo "" "" 0 "" "" $share]
        }
        set seen [$::_client omemo SynthesisePlain $pic $legacy_pic_url fp legacy]
        set out {}
        foreach s [list $fix $pic] {
            lappend out [expr {[lmap b [xsearch $s body] {dict get $b body}] eq [list $::xmpp::client::omemo::FALLBACK_BODY]}] \
                [xsearch $s encryption -ns urn:xmpp:eme:0 -get @name]
        }
        list {*}$out [xsearch $fix replace -get @id] [lmap b [xsearch $seen body] {dict get $b body}] \
            [dict get [lindex [ExtractAttachments $seen $legacy_pic_url] 0] url]
    } -result [list 1 {} 1 {} m1 [list $legacy_pic_url] $legacy_pic_url]

test message-plain-sims-without-sources-is-not-an-attachment {a SIMS with no <sources/> on a plaintext message whose body is prose is no attachment; only an aesgcm or upload url body stands in for the missing source} \
    {*}$msg_common -body {
        set node [j message -type chat {
            j body -body "hello"
            j reference -ns urn:xmpp:reference:0 -type data {
                j media-sharing -ns urn:xmpp:sims:1 {
                    j file -ns urn:xmpp:jingle:apps:file-transfer:5 { j name -body x.png }
                }
            }
        }]
        llength [ExtractAttachments $node "hello"]
    } -result 0

set p2p_thumb "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR42mM4ISf3Hx9mGBkKAFNGgMEu7XQKAAAAAElFTkSuQmCC"

proc msg_p2p_share {} {
    dict create url p2p:abc/plan.pdf path "" type file name plan.pdf size 99 \
        mime application/pdf kind "" duration 0 p2p 1 p2p_sid ft-77 \
        p2p_to bob@example.com/phone p2p_from user@test.example.com/res \
        thumb $::p2p_thumb thumb_width 8 thumb_height 8
}

test message-legacy-omemo-p2p-announcement-is-body-only {under the legacy profile a direct file's announcement carries its text alone: nothing of the file beside the ciphertext but the bare XEP-0358 <jinglepub/>, which the reader keeps and which makes no attachment} \
    {*}$msg_common -body {
        msg_with_legacy_encrypt legacy {
            set stanza [$::_client message BuildMessageStanza wire bob@example.com \
                [p2p_fallback_body plan.pdf] o2 chat bob@example.com omemo "" "" 0 "" "" [msg_p2p_share]]
        }
        lassign $::_enc_seen plain
        set pub [xsearch $stanza jinglepub -ns urn:xmpp:jinglepub:1 -get node]
        set seen [$::_client omemo SynthesisePlain $stanza $plain fp legacy]
        set xml [::tacky::core::xml::write $stanza]
        list $plain [llength [xsearch $stanza file-sharing]] [llength [xsearch $stanza reference]] \
             [llength [xsearch $stanza fallback]] [llength [xsearch $stanza data]] \
             [llength [xsearch $stanza p2p]] [string first plan.pdf $xml] \
             [xsearch $pub -get @id] [xsearch $pub -get @from] \
             [llength [xsearch $pub description -ns urn:xmpp:jingle:apps:file-transfer:5]] \
             [lindex [jinglepub_of $seen] 0] [llength [ExtractAttachments $seen $plain]]
    } -result [list "📎 plan.pdf (file offered directly)" 0 0 0 0 0 -1 ft-77 user@test.example.com/res 1 ft-77 0]

test message-v2-omemo-p2p-announcement-stays-inside {under OMEMO 2 a direct file's share, its <jinglepub/> source and its thumbnail ride in the envelope, and nothing of them beside it} \
    {*}$msg_common -body {
        msg_with_legacy_encrypt v2 {
            set stanza [$::_client message BuildMessageStanza wire bob@example.com \
                [p2p_fallback_body plan.pdf] o4 chat bob@example.com omemo "" "" 0 "" "" [msg_p2p_share]]
        }
        lassign $::_enc_seen plain extra
        set fs [lindex $extra 0]
        set pub [xsearch $fs sources jinglepub -ns urn:xmpp:jinglepub:1 -get node]
        list [lmap n $extra {dict get $n tag}] \
             [llength [xsearch $stanza file-sharing]] [llength [xsearch $stanza jinglepub]] \
             [llength [xsearch $stanza data]] [xsearch $fs file name -get body] \
             [xsearch $pub -get @id] [xsearch $pub -get @from] \
             [string match cid:* [xsearch $fs file thumbnail -get @uri]]
    } -result {{file-sharing data fallback active request markable} 0 0 0 plan.pdf ft-77 user@test.example.com/res 1}

test message-plain-p2p-announcement-shape {in a plain chat a direct file's announcement is XEP-0447 with the <jinglepub/> source, the thumbnail's bytes, the fallback body: no OOB, no SIMS, no url} \
    {*}$msg_common -body {
        set stanza [$::_client message BuildMessageStanza wire bob@example.com \
            [p2p_fallback_body plan.pdf] o5 chat bob@example.com "" "" "" 0 "" "" [msg_p2p_share]]
        set fs [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0 -get node]
        set pub [xsearch $fs sources jinglepub -ns urn:xmpp:jinglepub:1 -get node]
        set att [lindex [ExtractAttachments [dict set stanza attrs from user@test.example.com/res] \
            [xsearch $stanza body -get body]] 0]
        list [llength [xsearch $fs sources *]] [xsearch $pub -get @id] [xsearch $pub -get @from] \
             [llength [xsearch $stanza data -ns urn:xmpp:bob]] \
             [xsearch $stanza fallback -ns urn:xmpp:fallback:0 -get @for] \
             [llength [xsearch $stanza x -ns jabber:x:oob]] [llength [xsearch $stanza reference]] \
             [string first p2p: [::tacky::core::xml::write $stanza]] \
             [dict get $att p2p] [dict get $att p2p_sid] [dict get $att p2p_from] [dict get $att url] \
             [string match data:image/png* [dict get $att thumb]]
    } -result {1 ft-77 user@test.example.com/res 1 urn:xmpp:sfs:0 0 0 -1 1 ft-77 user@test.example.com/res {} 1}

proc msg_p2p_offer_from {author pubFrom} {
    j message -type chat -from $author {
        j body -body [p2p_fallback_body x.pdf]
        j file-sharing -ns urn:xmpp:sfs:0 {
            j file -ns urn:xmpp:file:metadata:0 { j name -body x.pdf; j size -body 5 }
            j sources {
                j jinglepub -ns urn:xmpp:jinglepub:1 -from $pubFrom -id ft-9 {
                    j description -ns urn:xmpp:jingle:apps:file-transfer:5
                }
            }
        }
    }
}

test message-p2p-share-of-another-account-is-no-attachment {a share whose <jinglepub/> names another account's device makes no attachment (the body stays text); one naming another device of its author's does} \
    {*}$msg_common -body {
        list [llength [ExtractAttachments [msg_p2p_offer_from bob@example.com/phone mallory@evil.example/x] ""]] \
             [dict get [lindex [ExtractAttachments [msg_p2p_offer_from bob@example.com/phone bob@example.com/tablet] ""] 0] p2p_sid]
    } -result {0 ft-9}

test message-p2p-share-whose-jinglepub-from-is-no-jid-keeps-the-message {a share or a bare <jinglepub/> whose from is no JID is no direct file, and the message is read, not thrown away} \
    {*}$msg_common -body {
        set bad {@@@/evil.invalid@@}
        set bare [j message -type chat -from bob@example.com/phone {
            j body -body hi
            j jinglepub -ns urn:xmpp:jinglepub:1 -from $bad -id ft-9 {
                j description -ns urn:xmpp:jingle:apps:file-transfer:5
            }
        }]
        list [llength [ExtractAttachments [msg_p2p_offer_from bob@example.com/phone $bad] ""]] \
             [ParsedJinglepub $bare]
    } -result {0 {}}

test message-ids-that-read-as-numbers-are-kept-as-sent {a message id or an origin-id a number parser would take (70262E937439, 1E5, 0x10) is stored as it came, not as a number (interop C11)} \
    {*}$msg_common -body {
        $::_client conn feed [j message -type chat -from bob@example.com/phone -id 70262E937439 { j body -body one }]
        $::_client conn feed [j message -type chat -from bob@example.com/phone -id w2 {
            j body -body two
            j origin-id -ns urn:xmpp:sid:0 -id 1E5
        }]
        $::_client conn feed [j message -type chat -from bob@example.com/phone -id 0x10 { j body -body three }]
        lmap m [msg_store_latest bob@example.com] { dict get $m origin_id }
    } -result {70262E937439 1E5 0x10}

test message-v2-omemo-share-stays-inside {under :2 the share rides in the envelope with its XEP-0428 fallback (since 1.3.0): nothing of it beside the ciphertext} \
    {*}$msg_common -body {
        set share [dict create url $legacy_note_url path "" type file name note.ogg \
            size 1234 mime audio/ogg kind voice duration 3200 thumb "" thumb_width 0 thumb_height 0]
        msg_with_legacy_encrypt v2 {
            set stanza [$::_client message BuildMessageStanza wire bob@example.com \
                $legacy_note_url o3 chat bob@example.com omemo "" "" 0 "" "" $share]
        }
        lassign $::_enc_seen plain extra
        list [llength [xsearch $stanza file-sharing -ns urn:xmpp:sfs:0]] \
             [llength [xsearch $stanza fallback -ns urn:xmpp:fallback:0]] \
             [lmap n $extra {dict get $n tag}]
    } -result {0 0 {file-sharing fallback active request markable}}

# ---- the forward walk's end against a server that never says complete (M2) --

test message-catchup-forward-stops-on-a-repeating-last {a forward walk whose archive answers the same last id again settles short: <CatchupDone> says repeating-last and the reconnect bracket is placed} \
    {*}$msg_common -body {
        set ::_done {}
        tacky listen -tag catchupdone message <CatchupDone> \
            {apply {{ev} { if {[dict get $ev -jid] eq ""} {
                set ::_done [list [dict get $ev -count] [dict getdef $ev -reason none]] } }}}
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        msg_peek_empty
        foreach n {1 2} {
            set iq [msg_last_mam_iq]
            set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
            msg_mam_finish $iq [list \
                [mam_result id s1 queryid $qid from alice@example.com/phone \
                    to user@test.example.com body "page $n" stamp 2024-01-01T09:0${n}:00Z]] false
        }
        tacky unlisten catchupdone
        list [msg_mam_query_count] $::_done \
            [llength [$::_client message messagestore hole list alice@example.com]]
    } -result {3 {1 repeating-last} 1}

test message-catchup-forward-stops-at-the-page-cap {a forward walk whose archive hands a fresh last id per page and never says complete stops at MaxForwardPages: <CatchupDone> says page-cap} \
    {*}$msg_common -body {
        set ::_done {}
        tacky listen -tag catchupdone message <CatchupDone> \
            {apply {{ev} { if {[dict get $ev -jid] eq ""} {
                set ::_done [list [dict get $ev -count] [dict getdef $ev -reason none]] } }}}
        set ::tacky_message::MaxForwardPages 3
        try {
            msg_store [list \
                [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
            msg_ready
            msg_peek_empty
            for {set n 1} {$n <= 3} {incr n} {
                set iq [msg_last_mam_iq]
                set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
                msg_mam_finish $iq [list \
                    [mam_result id s$n queryid $qid from alice@example.com/phone \
                        to user@test.example.com body "page $n" stamp 2024-01-01T09:0${n}:00Z]] false
            }
            tacky unlisten catchupdone
            list [msg_mam_query_count] $::_done
        } finally {
            set ::tacky_message::MaxForwardPages 400
        }
    } -result {4 {3 page-cap}}

# =============================================================================
# The peek: the archive's newest page before the walk
# =============================================================================

# Helper: the peek's result nodes for $qid, one per {id from stamp body}.
proc msg_peek_rows {qid rows} {
    lmap row $rows {
        lassign $row id from stamp body
        mam_result id $id queryid $qid from $from/phone to user@test.example.com \
            body $body stamp $stamp
    }
}

# Helper: one <CatchupDone> listener collecting jid:count(:reason) into ::_events.
proc msg_listen_done {} {
    set ::_events {}
    tacky listen -tag peekdone message <CatchupDone> {apply {{ev} {
        set e [dict get $ev -jid]:[dict get $ev -count]
        if {[dict exists $ev -reason]} { append e :[dict get $ev -reason] }
        lappend ::_events $e
    }}}
}

test message-catchup-peek-draws-before-the-walk {with an anchor the run asks the newest page first, from five minutes before the anchor's stamp; its rows are stored and the chat told its <CatchupDone> before the walk's first query is answered, and the walk's copies of them are duplicates} \
    {*}$msg_common -body {
        msg_listen_done
        msg_store [list \
            [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set shape [list [mam_iq_has_rsm $peek before] [mam_iq_has_rsm $peek after] \
            [mam_iq_field $peek start] [xsearch $peek query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm max -get body]]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s1 alice@example.com 2024-01-01T11:01:00Z one}
            {s2 alice@example.com 2024-01-01T11:02:00Z two}}] false
        set drawn [lmap m [msg_store_latest alice@example.com 10] {dict get $m content body}]
        set told $::_events
        set walk [msg_last_mam_iq]
        set cursor [list [mam_iq_rsm $walk after] [mam_iq_has_rsm $walk before] \
            [xsearch $walk query -ns urn:xmpp:mam:2 set -ns http://jabber.org/protocol/rsm max -get body]]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [msg_peek_rows $qid {
            {s1 alice@example.com 2024-01-01T11:01:00Z one}
            {s2 alice@example.com 2024-01-01T11:02:00Z two}}] true
        tacky unlisten peekdone
        list $shape $drawn $told $cursor [msg_mam_query_count] $::_events \
            [lmap m [msg_store_latest alice@example.com 10] {dict get $m content body}]
    } -result {{1 0 2024-01-01T08:55:00Z 250} {one two} alice@example.com:2 {s0 0 250} 2 {alice@example.com:2 :2} {anchor one two}}

test message-catchup-peek-closes-the-gap {a peek page that holds the anchor's id ends the run: no walk query, the anchor's bracket cleared, the total told} \
    {*}$msg_common -body {
        msg_listen_done
        set ts [ParseTimestamp 2024-01-01T09:00:00Z]
        msg_store [list [msg_msg timestamp $ts chat_jid alice@example.com server_id s0 body anchor]]
        $::_client message messagestore hole add alice@example.com newer $ts
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s0 alice@example.com 2024-01-01T09:00:00Z anchor}
            {s1 bob@example.com 2024-01-01T11:01:00Z one}}] false
        tacky unlisten peekdone
        list [msg_mam_query_count] $::_events [$::_client message walkComplete] \
            [llength [$::_client message messagestore hole list alice@example.com]]
    } -result {1 {bob@example.com:1 :1} 1 0}

test message-catchup-peek-complete-archive-walks-without-the-anchor-id {a peek the archive calls complete but that lacks the anchor's id walks from the id all the same: under the page's start bound, our clock's, `complete` proves nothing below the bound (a server an hour behind answers an empty complete page to a bound past its now)} \
    {*}$msg_common -body {
        msg_listen_done
        msg_store [list [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        msg_mam_finish $peek {} true
        set walk [msg_last_mam_iq]
        msg_mam_finish $walk {} true
        tacky unlisten peekdone
        list [msg_mam_query_count] [mam_iq_field $peek start] [mam_iq_rsm $walk after] \
            [mam_iq_has_rsm $walk before] $::_events
    } -result {2 1970-01-01T00:00:00Z s0 0 :0}

test message-catchup-peek-bounded-below-the-anchor {the peek's page is asked from AnchorMarginUs before the anchor's stamp, so a short absence costs the rows it missed and the anchor's own, not the archive's newest PeekPageMax; the pages before it (a page that drew nothing) keep the bound} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-06-01T12:00:00Z] chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        # Our own marker alone: no peer's row drawn, so the page before is asked.
        msg_mam_finish $peek [list [mam_result id s2 queryid $qid from user@test.example.com/other \
            to alice@example.com stamp 2024-06-01T12:03:00Z]] false
        set peek2 [msg_last_mam_iq]
        list [mam_iq_field $peek start] [mam_iq_has_rsm $peek before] [mam_iq_rsm $peek max] \
            [mam_iq_field $peek2 start] [mam_iq_rsm $peek2 before]
    } -result {2024-06-01T11:55:00Z 1 250 2024-06-01T11:55:00Z s2}

test message-catchup-peek-with-a-pending-send-never-closes {with a send pending from before the anchor the walk from the start bound runs though the peek holds the anchor} \
    {*}$msg_common -body {
        set ts [ParseTimestamp 2024-01-01T09:00:00Z]
        msg_store [list \
            [msg_msg timestamp [expr {$ts - 60000000}] chat_jid alice@example.com own_id oid1 body mine server_status pending] \
            [msg_msg timestamp $ts chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s0 alice@example.com 2024-01-01T09:00:00Z anchor}}] true
        set walk [msg_last_mam_iq]
        list [msg_mam_query_count] [expr {[mam_iq_field $walk start] ne ""}] [mam_iq_has_rsm $walk after]
    } -result {2 1 0}

test message-catchup-peek-places-a-hole-and-the-walk-sweeps-it {below the peek's oldest row of a chat whose stored newest the page does not reach sits an older hole until the walk reads through to it} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s5 alice@example.com 2024-01-01T11:05:00Z five}}] false
        set holed [llength [$::_client message messagestore hole list alice@example.com]]
        set bounded [dict get [$::_client message messagestore get latest alice@example.com 10] bounded]
        set walk [msg_last_mam_iq]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [msg_peek_rows $qid {
            {s1 alice@example.com 2024-01-01T11:01:00Z one}
            {s5 alice@example.com 2024-01-01T11:05:00Z five}}] true
        list $holed $bounded [llength [$::_client message messagestore hole list alice@example.com]] \
            [lmap m [msg_store_latest alice@example.com 10] {dict get $m content body}]
    } -result {1 1 0 {anchor one five}}

test message-catchup-peek-reaching-a-chats-newest-places-no-hole {a chat the peek page's floor reaches down to gets no hole and its reconnect bracket is swept, though another chat's anchor is not on the page} \
    {*}$msg_common -body {
        set ats [ParseTimestamp 2024-01-01T09:00:00Z]
        msg_store [list [msg_msg timestamp $ats chat_jid alice@example.com server_id a0 body alice-old]]
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T10:00:00Z] chat_jid bob@example.com server_id b0 body bob-old]]
        $::_client message messagestore hole add alice@example.com newer $ats
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {a0 alice@example.com 2024-01-01T09:00:00Z alice-old}
            {a1 alice@example.com 2024-01-01T11:00:00Z alice-new}}] false
        list [msg_mam_query_count] [llength [$::_client message messagestore hole list alice@example.com]]
    } -result {2 0}

test message-history-under-a-catchup-shows-the-rows-below-the-peeks-hole {a chat opened while the account's run is in flight draws its stored rows at once, the peek's hole among them (the user, 2026-11-06: after an unlock the open chat showed "Loading" over its one newest row for the length of the catch-up); the walk fills the gap and the settled chat reads the same} \
    {*}$msg_common -body {
        msg_store [list \
            [msg_msg timestamp [ParseTimestamp 2024-01-01T08:00:00Z] chat_jid alice@example.com server_id s-old body old] \
            [msg_msg timestamp [ParseTimestamp 2024-01-01T08:30:00Z] chat_jid alice@example.com server_id s-older body older] \
            [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        # The page's floor (11:05) is above the chat's newest stored row
        # (09:00): an older hole goes under `five`.
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s5 alice@example.com 2024-01-01T11:05:00Z five}}] false
        set holed [llength [$::_client message messagestore hole list alice@example.com]]
        set n0 [msg_mam_query_count]
        set during [lmap m [msg_history -chat alice@example.com -limit 50] {dict get $m content body}]
        set asked [expr {[msg_mam_query_count] - $n0}]
        set walk [msg_last_mam_iq]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [msg_peek_rows $qid {
            {s1 alice@example.com 2024-01-01T11:01:00Z one}
            {s5 alice@example.com 2024-01-01T11:05:00Z five}}] true
        set after [lmap m [msg_history -chat alice@example.com -limit 50] {dict get $m content body}]
        list $holed $during $asked $after
    } -result {1 {old older anchor five} 0 {old older anchor one five}}

test message-history-under-a-catchup-keeps-the-page-to-its-limit {the rows below the peek's hole fill the page only up to its limit, newest first} \
    {*}$msg_common -body {
        set rows {}
        for {set i 0} {$i < 8} {incr i} {
            lappend rows [msg_msg timestamp [expr {[ParseTimestamp 2024-01-01T08:00:00Z] + $i * 60000000}] \
                chat_jid alice@example.com server_id s$i body r$i]
        }
        msg_store $rows
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s5x alice@example.com 2024-01-01T11:05:00Z five}}] false
        lmap m [msg_history -chat alice@example.com -limit 4] {dict get $m content body}
    } -result {r5 r6 r7 five}

test message-history-with-no-run-in-flight-stops-at-the-hole {with no catch-up covering the chat the newest page still ends at the hole below it, which the page back fills from the archive} \
    {*}$msg_common -body {
        msg_store [list \
            [msg_msg timestamp [ParseTimestamp 2024-01-01T08:00:00Z] chat_jid alice@example.com server_id s-old body old]]
        $::_client message messagestore hole add alice@example.com newer [ParseTimestamp 2024-01-01T08:00:00Z]
        msg_store [list \
            [msg_msg timestamp [ParseTimestamp 2024-01-01T11:00:00Z] chat_jid alice@example.com server_id s-new body new]]
        lmap m [msg_history -chat alice@example.com -limit 50] {dict get $m content body}
    } -result {new}

test message-catchup-drop-after-the-peek-walks-from-the-anchor-next {a drop between the peek and the walk's end tells the chats nothing twice, and the next connect's walk continues after the anchor, not after the peek's newest row} \
    {*}$msg_common -body {
        msg_listen_done
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s2 alice@example.com 2024-01-01T11:02:00Z two}}] false
        set anchor [lrange [$::_client message CatchupAnchor] 1 2]
        $::_client conn fire_interrupted "connection closed by the server"
        set afterDrop $::_events
        msg_ready_resumed
        msg_peek_empty
        set walk [msg_last_mam_iq]
        tacky unlisten peekdone
        list $anchor $afterDrop [mam_iq_rsm $walk after]
    } -result [list [list s0 [ParseTimestamp 2024-01-01T09:00:00Z]] {alice@example.com:1 :0} s0]

test message-catchup-resume-mid-walk-continues-after-the-last-page {a resume mid-walk walks on after the last page stored, the frontier moved past it, and clears the frontier once the walk completes} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s9 alice@example.com 2024-01-01T11:09:00Z nine}}] false
        set walk [msg_last_mam_iq]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [msg_peek_rows $qid {
            {s1 alice@example.com 2024-01-01T11:01:00Z one}}] false
        $::_client conn fire_interrupted "connection closed by the server"
        msg_ready_resumed
        msg_peek_empty
        set walk [msg_last_mam_iq]
        set resumedAfter [mam_iq_rsm $walk after]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [msg_peek_rows $qid {
            {s9 alice@example.com 2024-01-01T11:09:00Z nine}}] true
        list $resumedAfter [msg_next_walk_after] \
            [lmap m [msg_store_latest alice@example.com 10] {dict get $m content body}]
    } -result {s1 {2024-01-01T11:04:00Z s1} {anchor one nine}}

test message-catchup-peek-answered-after-a-drop-is-dropped {the peek of a run a drop settled stores nothing when it answers under the next run} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set old [msg_last_mam_iq]
        $::_client conn fire_interrupted "connection closed by the server"
        msg_ready_resumed
        set qid [xsearch $old query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $old [msg_peek_rows $qid {
            {s1 alice@example.com 2024-01-01T11:01:00Z late}}] false
        list [msg_mam_query_count] [llength [msg_store_latest alice@example.com 10]] \
            [expr {[msg_last_mam_iq] ne $old}]
    } -result {2 1 1}

test message-catchup-peek-error-starts-the-walk {a peek that errors is no evidence: the walk from the anchor goes at once, with its own retry} \
    {*}$msg_common -body {
        msg_listen_done
        msg_store [list [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        msg_mam_fail [msg_last_mam_iq] remote-server-timeout
        set walk [msg_last_mam_iq]
        set told $::_events
        msg_mam_fail $walk remote-server-timeout
        set retried [msg_mam_query_count]
        msg_mam_fail [msg_last_mam_iq] remote-server-timeout
        tacky unlisten peekdone
        list [mam_iq_rsm $walk after] $told $retried $::_events
    } -result {s0 {} 3 :0}

test message-catchup-walk-reaching-the-peek-is-complete {a walk the server would not end is complete once its pages reach the peek's floor: no reason, no bracket, the frontier cleared} \
    {*}$msg_common -body {
        msg_listen_done
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s5 alice@example.com 2024-01-01T11:05:00Z five}}] false
        foreach n {1 2} {
            set walk [msg_last_mam_iq]
            set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
            msg_mam_finish $walk [msg_peek_rows $qid {
                {s5 alice@example.com 2024-01-01T11:05:00Z five}}] false
        }
        tacky unlisten peekdone
        list [msg_mam_query_count] $::_events [$::_client message walkComplete] \
            [llength [$::_client message messagestore hole list alice@example.com]] \
            [msg_next_walk_after]
    } -result {3 {alice@example.com:1 :1} 1 0 {2024-01-01T11:00:00Z s0}}

test message-catchup-short-walk-brackets-no-peek-chat {a walk that stops short below the peek brackets the chats it reached and leaves the peek's chats to their own holes} \
    {*}$msg_common -body {
        msg_listen_done
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s5 alice@example.com 2024-01-01T11:05:00Z five}}] false
        foreach n {1 2} {
            set walk [msg_last_mam_iq]
            set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
            msg_mam_finish $walk [msg_peek_rows $qid {
                {b1 bob@example.com 2024-01-01T10:30:00Z bob}}] false
        }
        tacky unlisten peekdone
        list $::_events [$::_client message messagestore hole list alice@example.com] \
            [llength [$::_client message messagestore hole list bob@example.com]] \
            [msg_next_walk_after]
    } -result [list {alice@example.com:1 bob@example.com:1 :2:repeating-last} \
        [list [expr {[ParseTimestamp 2024-01-01T11:05:00Z] - 1}]] 1 {2024-01-01T10:25:00Z b1}]

# Helper: the peek's result nodes of our own device: a message of ours to
# $to with a body, or a bodyless one (a marker, a receipt) with none.
proc msg_peek_own_rows {qid rows} {
    lmap row $rows {
        lassign $row id to stamp body
        mam_result id $id queryid $qid from user@test.example.com/phone to $to \
            body $body stamp $stamp
    }
}

test message-catchup-peek-goes-on-past-our-own-rows {a peek page of our other device's markers and messages alone draws nothing, so the page before it is asked, and the peer's row on that one ends the peek: the hole below the first page's row gives way to one below the second's, and the walk follows} \
    {*}$msg_common -body {
        msg_listen_done
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_own_rows $qid {
            {o1 alice@example.com 2024-01-01T11:30:00Z mine}
            {o2 alice@example.com 2024-01-01T11:31:00Z {}}
            {o3 bob@example.com 2024-01-01T11:32:00Z {}}}] false
        set second [msg_last_mam_iq]
        set cursor [list [mam_iq_rsm $second before] [mam_iq_has_rsm $second after]]
        set holeAbove [$::_client message messagestore hole list alice@example.com]
        set qid [xsearch $second query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $second [msg_peek_rows $qid {
            {s5 alice@example.com 2024-01-01T11:05:00Z five}}] false
        set walk [msg_last_mam_iq]
        set holeBelow [$::_client message messagestore hole list alice@example.com]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [list {*}[msg_peek_rows $qid {
            {s5 alice@example.com 2024-01-01T11:05:00Z five}}] {*}[msg_peek_own_rows $qid {
            {o1 alice@example.com 2024-01-01T11:30:00Z mine}}]] true
        tacky unlisten peekdone
        list $cursor [mam_iq_rsm $walk after] [msg_mam_query_count] $::_events \
            [expr {[llength $holeAbove] == 1 && [lindex $holeAbove 0] > [ParseTimestamp 2024-01-01T11:05:00Z]}] \
            [expr {[llength $holeBelow] == 1 && [lindex $holeBelow 0] < [ParseTimestamp 2024-01-01T11:05:00Z]}] \
            [llength [$::_client message messagestore hole list alice@example.com]] \
            [lmap m [msg_store_latest alice@example.com 10] {dict get $m content body}]
    } -result {{o1 0} s0 3 {alice@example.com:1 alice@example.com:1 :2} 1 1 0 {anchor five mine}}

test message-catchup-peek-stops-at-the-page-bound {a peek that finds no peer's row in PeekPagesMax pages gives up and the walk starts} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set befores {}
        for {set n 1} {$n <= $::tacky_message::PeekPagesMax} {incr n} {
            set iq [msg_last_mam_iq]
            lappend befores [mam_iq_rsm $iq before]
            set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
            msg_mam_finish $iq [msg_peek_own_rows $qid [list [list o$n alice@example.com 2024-01-01T1${n}:00:00Z mine$n]]] false
        }
        set walk [msg_last_mam_iq]
        list $befores [mam_iq_has_rsm $walk before] [mam_iq_rsm $walk after] [msg_mam_query_count]
    } -result {{{} o1 o2} 0 s0 4}

test message-catchup-peek-stops-at-the-first-peer-row {a peek page with a peer's row among our own ends the peek at once} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [concat \
            [msg_peek_rows $qid {{s5 alice@example.com 2024-01-01T11:05:00Z five}}] \
            [msg_peek_own_rows $qid {{o1 alice@example.com 2024-01-01T11:30:00Z mine}}]] false
        set walk [msg_last_mam_iq]
        list [mam_iq_has_rsm $walk before] [mam_iq_rsm $walk after] [msg_mam_query_count]
    } -result {0 s0 2}

test message-catchup-peek-reaches-the-anchor-on-a-later-page {the peek's second page holding the anchor's id closes the gap: no walk, the total told} \
    {*}$msg_common -body {
        msg_listen_done
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_own_rows $qid {{o1 alice@example.com 2024-01-01T11:30:00Z mine}}] false
        set second [msg_last_mam_iq]
        set qid [xsearch $second query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $second [msg_peek_rows $qid {
            {s0 alice@example.com 2024-01-01T09:00:00Z anchor}
            {s1 bob@example.com 2024-01-01T10:00:00Z one}}] false
        tacky unlisten peekdone
        list [msg_mam_query_count] $::_events [$::_client message walkComplete] \
            [llength [$::_client message messagestore hole list alice@example.com]] \
            [msg_next_walk_after]
    } -result {2 {alice@example.com:1 bob@example.com:1 :2} 1 0 {2024-01-01T11:25:00Z s1}}

# =============================================================================
# The gap between the run's newest page and our initial presence (AskGap)
# =============================================================================

# Helper: the server reflects our initial presence to this session.
proc msg_presence_back {} {
    $::_client conn feed [j presence -from user@test.example.com/res -to user@test.example.com/res]
}

# Helper: the bodies alice's chat holds, oldest first.
proc msg_alice_bodies {} {
    lmap m [msg_store_latest alice@example.com 20] {dict get $m content body}
}

test message-catchup-gap-asked-once-our-presence-is-back {a peek that closes the gap is cut before the session is available at its bare JID: once the server reflects our initial presence the archive is asked after the page's last id, and a message it archived between the two (delivered neither live nor on the page) is stored inside the same run, its <CatchupDone> counting it} \
    {*}$msg_common -body {
        set ::tacky_message::GapCheck 1
        msg_listen_done
        set ts [ParseTimestamp 2024-01-01T09:00:00Z]
        msg_store [list [msg_msg timestamp $ts chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s0 alice@example.com 2024-01-01T09:00:00Z anchor}
            {s1 alice@example.com 2024-01-01T11:01:00Z one}}] true
        # Settled only once the gap is asked: nothing for the account yet.
        set before [list [msg_mam_query_count] $::_events]
        msg_presence_back
        set gap [msg_last_mam_iq]
        set cursor [list [mam_iq_rsm $gap after] [mam_iq_has_rsm $gap before]]
        set qid [xsearch $gap query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $gap [msg_peek_rows $qid {
            {s2 alice@example.com 2024-01-01T11:02:00Z two}}] true
        tacky unlisten peekdone
        list $before $cursor [msg_mam_query_count] $::_events [msg_alice_bodies] \
            [$::_client message walkComplete]
    } -result {{1 alice@example.com:1} {s1 0} 2 {alice@example.com:1 alice@example.com:1 :2} {anchor one two} 1}

test message-catchup-gap-asked-after-a-first-walk {a new account's first walk, its newest page cut before our presence is back, asks after that page's last id once it is} \
    {*}$msg_common -body {
        set ::tacky_message::GapCheck 1
        msg_listen_done
        msg_ready
        set first [msg_last_mam_iq]
        set qid [xsearch $first query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $first [msg_peek_rows $qid {
            {s1 alice@example.com 2024-01-01T11:01:00Z one}}] true
        set before [msg_mam_query_count]
        msg_presence_back
        set gap [msg_last_mam_iq]
        set cursor [mam_iq_rsm $gap after]
        set qid [xsearch $gap query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $gap [msg_peek_rows $qid {
            {s2 alice@example.com 2024-01-01T11:02:00Z two}}] true
        tacky unlisten peekdone
        list $before $cursor [msg_mam_query_count] [msg_alice_bodies] [lindex $::_events end]
    } -result {1 s1 2 {one two} :2}

test message-catchup-gap-of-rows-already-in-stores-nothing-twice {the gap query's answer holding what the run stored and what came live since is filed as duplicates: each row once, the count only what was new} \
    {*}$msg_common -body {
        set ::tacky_message::GapCheck 1
        msg_listen_done
        set ts [ParseTimestamp 2024-01-01T09:00:00Z]
        msg_store [list [msg_msg timestamp $ts chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s0 alice@example.com 2024-01-01T09:00:00Z anchor}
            {s1 alice@example.com 2024-01-01T11:01:00Z one}}] true
        msg_presence_back
        # A message that came live after the presence, with the server's id.
        $::_client conn feed [j message -type chat -from alice@example.com/phone \
                -to user@test.example.com -id live1 {
            j body -body two
            j stanza-id -ns urn:xmpp:sid:0 -by user@test.example.com -id s2
        }]
        set gap [msg_last_mam_iq]
        set qid [xsearch $gap query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $gap [msg_peek_rows $qid {
            {s1 alice@example.com 2024-01-01T11:01:00Z one}
            {s2 alice@example.com 2024-01-01T11:02:00Z two}}] true
        tacky unlisten peekdone
        list [msg_alice_bodies] [lindex $::_events end]
    } -result {{anchor one two} :1}

# The account's walk beside its peek: alice's anchor s0 (ten o'clock), the
# peek's page p1 at 10:05:05, then the walk's $pages, {{{id stamp} ..}
# complete} each, or `fails` for a page refused, its retry too. {cursors of
# the walk's queries} {alice's bodies down to the first hole} {holes} {where the next connect's walk
# goes on from}, the link heard a minute after p1.
proc msg_walk_beside_peek {pages} {
    msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T10:00:00Z] \
        chat_jid alice@example.com server_id s0 body anchor]]
    msg_ready
    msg_mam_finish [msg_last_mam_iq] [list \
        [mam_result id p1 from alice@example.com/x type chat body p1 stamp 2024-01-01T10:05:05Z]] false
    set asked {}
    foreach page $pages {
        set iq [msg_last_mam_iq]
        lappend asked [mam_iq_rsm $iq after]
        if {$page eq "fails"} { msg_catchup_stop_short; continue }
        lassign $page rows complete
        msg_mam_finish $iq [lmap r $rows {
            lassign $r id stamp
            mam_result id $id from alice@example.com/x type chat body $id stamp 2024-01-01T$stamp
        }] $complete
    }
    set out [list $asked [msg_alice_bodies] \
        [llength [$::_client message messagestore hole list alice@example.com]]]
    [$::_client store] commit [list \
        [::tacky::core::storage::op_module_put_text [$::_client account_id] message link_heard \
            [ParseTimestamp 2024-01-01T10:06:05Z]] \
        [::tacky::core::storage::op_module_put_text [$::_client account_id] message server_offset 0]]
    lappend out [lindex [msg_next_walk_after] 1]
}

foreach {name what pages want} {
    cut-in-the-peek-s-second
    {an archive of whole seconds, more messages in one than a page holds: the walk is refused, twice, between two of the second the peek's page begins in; the hole stands, and the next connect's walk goes on from there}
    {{{{w1 10:05:05Z}} false} fails}
    {{s0 w1} p1 1 w1}

    cut-behind-a-later-stamp
    {an archive that holds a message behind one stamped later: the walk's page has a stamp above the peek's and the rest is refused; what lies between is no less unread}
    {{{{w1 10:05:07Z}} false} fails}
    {{s0 w1} {p1 w1} 1 w1}

    edge-inside-a-second
    {the walk's page ends inside the second the peek's begins in and the next brings the rest: no hole is left and the next connect goes on from the newest}
    {{{{w1 10:05:05Z}} false} {{{w2 10:05:05Z} {p1 10:05:05Z}} true}}
    {{s0 w1} {anchor w1 w2 p1} 0 p1}

    cut-past-the-peek
    {the walk met the peek's message and is refused after it: the peek read from there to the end, so nothing is missing and nothing is walked twice}
    {{{{w1 10:05:05Z} {p1 10:05:05Z}} false} fails}
    {{s0 p1} {anchor w1 p1} 0 p1}
} {
    test message-catchup-walk-$name $what {*}$msg_common \
        -body [list msg_walk_beside_peek $pages] -result $want
}

test message-catchup-gap-refused-after-a-walk-is-walked-at-the-next-connect {the walk is complete and the gap before our presence is refused: what it holds is marked by a hole above the chat, and the next connect's walk goes on from the last message read} \
    {*}$msg_common -body {
        set ::tacky_message::GapCheck 1
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T10:00:00Z] \
            chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        msg_mam_finish [msg_last_mam_iq] [list \
            [mam_result id p1 from alice@example.com/x type chat body p1 stamp 2024-01-01T10:05:05Z]] false
        msg_mam_finish [msg_last_mam_iq] [list \
            [mam_result id w1 from alice@example.com/x type chat body w1 stamp 2024-01-01T10:04:00Z] \
            [mam_result id p1 from alice@example.com/x type chat body p1 stamp 2024-01-01T10:05:05Z]] true
        msg_presence_back
        set gap [msg_last_mam_iq]
        msg_mam_fail $gap remote-server-timeout
        set holes [$::_client message messagestore hole list alice@example.com]
        # A live message since is the store's newest row.
        $::_client conn feed [j message -type chat -from alice@example.com/x -to user@test.example.com -id l1 {
            j body -body live
            j stanza-id -ns urn:xmpp:sid:0 -by user@test.example.com -id l1
        }]
        set walk [$::_client message walkComplete]
        [$::_client store] commit [list \
            [::tacky::core::storage::op_module_put_text [$::_client account_id] message link_heard \
                [expr {[clock microseconds] + 60000000}]] \
            [::tacky::core::storage::op_module_put_text [$::_client account_id] message server_offset 0]]
        list [mam_iq_rsm $gap after] \
            [expr {[llength $holes] == 1 && [lindex $holes 0] > [ParseTimestamp 2024-01-01T10:05:05Z]}] \
            $walk [lindex [msg_next_walk_after] 1]
    } -result {p1 1 0 p1}

# The first walk ends at its cap on a page of bob's line and, a second later,
# alice's; the next stream's page holds both again.
test message-first-walk-cut-keeps-the-hole-of-a-chat-newer-than-the-floor {the first walk stops short on a page whose oldest line is another chat's; the page of the next connect, which holds that line too, leaves both chats their hole: what lies under the page is still unread} \
    {*}$msg_common -body {
        set saved $::tacky_message::MaxCatchupPages
        set ::tacky_message::MaxCatchupPages 1
        try {
            lassign [lmap ago {62 61 60} {
                clock format [expr {[clock seconds] - $ago}] -gmt 1 -format %Y-%m-%dT%H:%M:%SZ
            }] first second third
            set page [list \
                [mam_result id b1 from bob@example.com/x type chat body b1 stamp $first] \
                [mam_result id a1 from alice@example.com/x type chat body a1 stamp $second] \
                [mam_result id b2 from bob@example.com/x type chat body b2 stamp $third]]
            msg_ready
            msg_mam_finish [msg_last_mam_iq] $page false
            update
            set ms [list $::_client message messagestore]
            set out [lmap jid {alice@example.com bob@example.com} { {*}$ms unreadMore $jid }]
            $::_client conn fire_interrupted "connection reset"
            msg_ready
            msg_mam_finish [msg_last_mam_iq] $page true
            update
            lappend out {*}[lmap jid {alice@example.com bob@example.com} { {*}$ms unreadMore $jid }]
        } finally {
            set ::tacky_message::MaxCatchupPages $saved
        }
    } -result {1 1 1 1}

# ejabberd's archive: the id is the microsecond. t1 and t2 have one, and the
# page ends between them.
test message-two-of-one-archive-id-across-a-pages-edge-are-both-fetched {paging back in an archive whose ids are its stamps asks from the microsecond beyond the oldest line: the page brings that line again and the other of its id, and both stand in the chat once} \
    {*}$msg_common -body {
        set secs [expr {[clock seconds] - 60}]
        set at {{us} { clock format [expr {$us / 1000000}] -gmt 1 -format %Y-%m-%dT%H:%M:%S.[format %06d [expr {$us % 1000000}]]Z }}
        set line {{at id mid} { mam_result id $id origin_id $mid from alice@example.com/x type chat body $mid stamp [apply $at $id] }}
        set t [expr {$secs * 1000000 + 123}]
        msg_ready
        msg_mam_finish [msg_last_mam_iq] [list [apply $line $at $t t2] [apply $line $at [expr {$t + 5000000}] t3]] false
        update
        $::_client message history -chat alice@example.com -before $t -limit 10 -command list
        set q [msg_last_mam_iq]
        set asked [expr {[mam_iq_rsm $q before] - $t}]
        msg_mam_finish $q [list [apply $line $at [expr {$t - 5000000}] t0] [apply $line $at $t t1] [apply $line $at $t t2]] true
        update
        list $asked [lsort [lmap m [dict get [$::_client message messagestore get latest alice@example.com] messages] {
            dict get $m content body
        }]]
    } -result {1 {t0 t1 t2 t3}}

# An archive of whole seconds: m1, m2, m3 of alice in one second. The server
# hands m1 over from its offline store, the first walk ends at a page that
# holds m3 and one of five seconds later, m4. The queries after that are
# answered in turn: the ids of a page, `fails` for a refusal, `reconnect` for
# a drop and a new stream first. {what the chat holds down to the first hole}
# {{with before} of each query} {the seams left}.
proc msg_first_walk_cut_in_a_second {answers} {
    set saved $::tacky_message::MaxCatchupPages
    set ::tacky_message::MaxCatchupPages 1
    try {
        lassign [lmap ago {3600 3595} {
            clock format [expr {[clock seconds] - $ago}] -gmt 1 -format %Y-%m-%dT%H:%M:%SZ
        }] stamp later
        msg_ready
        $::_client conn feed [j message -type chat -from alice@example.com/x -to user@test.example.com -id m1 {
            j body -body m1
            j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp
            j stanza-id -ns urn:xmpp:sid:0 -by user@test.example.com -id m1
        }]
        msg_mam_finish [msg_last_mam_iq] [list \
            [mam_result id m3 from alice@example.com/x type chat body m3 stamp $stamp] \
            [mam_result id m4 from alice@example.com/x type chat body m4 stamp $later]] false
        set asked {}
        foreach answer $answers {
            update
            if {$answer eq "reconnect"} {
                $::_client conn fire_interrupted "connection reset"
                msg_ready
                # The account's own run: nothing new.
                tacky_mam_until_quiet msg_last_mam_iq {apply {{iq} {
                    if {[mam_iq_field $iq with] ne ""} { return -level 2 }
                    msg_mam_finish $iq {} true
                }}}
                continue
            }
            set iq [msg_last_mam_iq]
            lappend asked [list [mam_iq_field $iq with] [mam_iq_rsm $iq before]]
            if {$answer eq "fails"} { tacky_mam_fail $iq; continue }
            msg_mam_finish $iq [lmap id $answer {
                mam_result id $id from alice@example.com/x type chat body $id stamp $stamp
            }] true
        }
        update
        list [lsort [msg_alice_bodies]] $asked \
            [llength [[$::_client store] module_prefix [$::_client account_id] message_seam]]
    } finally {
        set ::tacky_message::MaxCatchupPages $saved
    }
}

test message-first-walk-cut-in-the-second-of-an-offline-copy {the first walk ends between two messages of one second, a third of which the offline store brought: no hole has its place among them, so what lies before the page's oldest is asked for by its archive id, and stored} \
    {*}$msg_common -body {
        msg_first_walk_cut_in_a_second {{m1 m2}}
    } -result {{m1 m2 m3 m4} {{alice@example.com m3}} 0}

test message-first-walk-cut-in-a-second-refused-is-asked-again {the same, that question refused: it is kept, and asked again after the next connect's run} \
    {*}$msg_common -body {
        msg_first_walk_cut_in_a_second {fails reconnect {m1 m2}}
    } -result {{m1 m2 m3 m4} {{alice@example.com m3} {alice@example.com m3}} 0}

# A walk's place in the archive is an id, never a stamp alone: whatever the
# store's newest rows are, the anchor is a row the archive named, or there is
# none and the run is a first walk.
foreach {name what rows want} {
    ours-not-confirmed {a send of ours the server never acked}
    {{chat_jid bob@example.com own_id o1 from_jid user@test.example.com server_status pending}}
    {alice@example.com s1 1000000}

    live-with-no-id {messages of a server that names no id on what it delivers}
    {{chat_jid bob@example.com} {chat_jid alice@example.com}}
    {alice@example.com s1 1000000}

    a-secret-chat {a secret chat's rows, which no archive holds}
    {{chat_jid bob@example.com/phone encryption otr}}
    {alice@example.com s1 1000000}

    dropped-by-the-archive {a row whose id the archive said it does not know}
    {{chat_jid bob@example.com server_id gone}}
    {alice@example.com s1 1000000}
} {
    test message-catchup-anchor-below-$name "the store's newest rows are $what: the walk goes on from the newest row the archive named" \
        {*}$msg_common -body [string map [list @ROWS@ [list $rows]] {
            msg_store [list [msg_msg timestamp 1000000 chat_jid alice@example.com server_id s1 body one]]
            set ts 2000000
            foreach row @ROWS@ { msg_store [list [msg_msg timestamp [incr ts 1000000] body x {*}$row]] }
            $::_client message messagestore demote bob@example.com gone
            lrange [$::_client message CatchupAnchor] 0 2
        }] -result $want
}

test message-catchup-no-row-the-archive-named-is-a-first-walk {a store of rows with no archive id at all, live ones and ours not confirmed: there is no anchor, and the run is a first walk, whose own place is kept} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1000000 chat_jid alice@example.com body one]]
        msg_store [list [msg_msg timestamp 2000000 chat_jid bob@example.com body two own_id o1 \
            from_jid user@test.example.com server_status pending]]
        set anchor [$::_client message CatchupAnchor]
        msg_ready
        list $anchor [tacky_is_first_walk [msg_last_mam_iq]] \
            [llength [$::_client message accountwalk FirstWalkCursor get]] [$::_client message accountwalk WalkFrontier get]
    } -result {{{} {} {} {} {}} 1 3 {}}

test message-catchup-cut-under-an-idless-newest-row-goes-on-from-the-anchor {the newest row has no archive id; the link is cut between the peek and the walk's end: the next connect's walk goes on after the last row the archive named} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T10:00:00Z] \
            chat_jid alice@example.com server_id s0 body anchor]]
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T10:05:05Z] \
            chat_jid alice@example.com body live]]
        msg_ready
        msg_mam_finish [msg_last_mam_iq] [list \
            [mam_result id p1 from alice@example.com/x type chat body p1 stamp 2024-01-01T10:05:05Z]] false
        set asked [mam_iq_rsm [msg_last_mam_iq] after]
        [$::_client store] commit [list \
            [::tacky::core::storage::op_module_put_text [$::_client account_id] message link_heard \
                [ParseTimestamp 2024-01-01T10:06:05Z]] \
            [::tacky::core::storage::op_module_put_text [$::_client account_id] message server_offset 0]]
        list $asked [lindex [msg_next_walk_after] 1]
    } -result {s0 s0}

# {chat -> its seams} as the store keeps them.
proc msg_seams {} { [$::_client store] module_prefix [$::_client account_id] message_seam }

# A connect whose archive has nothing new, its syncs over.
proc msg_settled {} {
    msg_ready
    tacky_mam_until_quiet msg_last_mam_iq {apply {{iq} { msg_mam_finish $iq {} true }}}
}

test message-seam-refused-for-good-ends-as-a-hole {what the archive refuses at every sync is not asked for ever: after ten refusals a hole stands in the nearest free place, and nothing is asked any more} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 100 chat_jid alice@example.com server_id s1 body one] \
            [msg_msg timestamp 101 chat_jid alice@example.com server_id s2 body two] \
            [msg_msg timestamp 102 chat_jid alice@example.com server_id s3 body three]]
        msg_settled
        $::_client message AddSeam alice@example.com older s2 101
        set asked 0
        for {set i 0} {$i < 15} {incr i} {
            $::_client message SeamsSoon ""
            update
            set iq [msg_last_mam_iq]
            if {[tacky_mam_answered $iq]} break
            incr asked
            tacky_mam_fail $iq forbidden auth
        }
        list $asked [msg_seams] [$::_client message messagestore hole list alice@example.com]
    } -result {10 {} 103}

test message-seam-of-an-id-the-archive-dropped-is-asked-by-its-stamp {the archive knows the seam's id no more: the span is asked by the stamp, once, and an archive with nothing there ends it} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1704103200000000 chat_jid alice@example.com server_id s2 body two]]
        msg_settled
        set n [msg_mam_query_count]
        $::_client message AddSeam alice@example.com older s2 1704103200000000
        update
        tacky_mam_fail [msg_last_mam_iq] item-not-found cancel
        set iq [msg_last_mam_iq]
        set out [list [mam_iq_rsm $iq before] [mam_iq_field $iq end]]
        msg_mam_finish $iq {} true
        $::_client message SeamsSoon ""
        update
        lappend out [expr {[msg_mam_query_count] - $n}] [msg_seams]
    } -result {{} 2024-01-01T10:00:01Z 2 {}}

test message-seam-of-a-chat-that-is-gone-is-forgotten {the chat was deleted, or cleared, before its seam was read: nothing is asked, nothing kept} \
    {*}$msg_common -body {
        msg_settled
        set n [msg_mam_query_count]
        $::_client message AddSeam gone@example.com older s2 1704103200000000
        update
        list [expr {[msg_mam_query_count] - $n}] [msg_seams]
    } -result {0 {}}

test message-seam-of-a-room-waits-for-us-to-be-in-it {a room we left is not asked, whatever syncs come; its seam is kept for the next join} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp 1704103200000000 chat_jid room@muc.example.com?join \
            from_jid room@muc.example.com/bob server_id r2 body two]]
        msg_settled
        set n [msg_mam_query_count]
        $::_client message AddSeam room@muc.example.com?join older r2 1704103200000000
        update
        $::_client message SeamsSoon ""
        update
        list [expr {[msg_mam_query_count] - $n}] [llength [msg_seams]]
    } -result {0 2}

test message-seams-are-read-a-few-at-a-time {twenty chats with a seam each: four queries are out at once, the next as one is answered, each chat asked once} \
    {*}$msg_common -body {
        set rows {}
        for {set i 0} {$i < 20} {incr i} {
            lappend rows [msg_msg timestamp 1704103200000000 chat_jid c$i@example.com server_id s$i body x]
        }
        foreach r $rows { msg_store [list $r] }
        msg_settled
        set n [msg_mam_query_count]
        for {set i 0} {$i < 20} {incr i} { $::_client message AddSeam c$i@example.com older s$i 1704103200000000 }
        update
        set out [expr {[msg_mam_query_count] - $n}]
        for {set k 0} {$k < 40} {incr k} {
            set open ""
            foreach st [$::_client conn get_written] {
                if {[xsearch $st query -ns urn:xmpp:mam:2] ne "" && [mam_iq_field $st with] ne ""
                        && ![tacky_mam_answered $st]} { set open $st; break }
            }
            if {$open eq ""} break
            msg_mam_finish $open {} true
        }
        list $out [expr {[msg_mam_query_count] - $n}] [msg_seams]
    } -result {4 20 {}}

test message-page-of-copies-of-idless-rows-leaves-its-hole {a room whose service names no archive id on what it delivers: a page paged back into holds copies of the join's history alone, and the archive goes on below it: the hole stands under them, and what is there is asked for} \
    {*}$msg_common -body {
        set room room@muc.example.com
        set stamp {sec { return 2024-01-01T10:00:[format %02d $sec]Z }}
        # From an earlier join.
        msg_store [list [msg_msg timestamp [ParseTimestamp [apply $stamp 0]] chat_jid $room?join \
            from_jid $room/bob wire_id m1 body b1]]
        msg_ready
        msg_muc_join $room me
        foreach {n sec} {4 40 5 50 6 59} {
            $::_client conn feed [j message -type groupchat -from $room/bob -to user@test.example.com/res -id m$n {
                j body -body b$n
                j delay -ns urn:xmpp:delay -from $room -stamp [apply $stamp $sec]
            }]
        }
        tacky_mam_until_quiet msg_last_mam_iq {apply {{iq} { tacky_mam_fail $iq }}}
        # Unread below the history's newest, and below its oldest.
        $::_client message messagestore hole add $room?join older [ParseTimestamp [apply $stamp 59]]
        set out {}
        foreach {before page} {59 {4 40 5 50 6 59} 40 {2 20 3 30}} {
            $::_client message history -chat $room?join -limit 3 -before [ParseTimestamp [apply $stamp $before]] \
                -command {set ::got}
            set iq [msg_last_mam_iq]
            if {[tacky_mam_answered $iq]} { lappend out nothing-asked; continue }
            msg_mam_finish $iq [lmap {n sec} $page {
                mam_result id r$n from $room/bob type groupchat origin_id m$n body b$n stamp [apply $stamp $sec]
            }] false
            lappend out [llength [$::_client message messagestore hole list $room?join]]
        }
        list $out [lsort [lmap r [$::_client message messagestore rows $room?join] {
            if {[dict get $r kind] eq "hole"} continue
            dict get $r body
        }]]
    } -result {{1 1} {b1 b2 b3 b4 b5 b6}}

test message-archive-copy-names-an-idless-room-row {a room's archive brings a line the room delivered live with no archive id: the one row stays, and takes the id, so a page back goes on from it} \
    {*}$msg_common -body {
        set room room@muc.example.com
        msg_ready
        msg_muc_join $room me
        $::_client conn feed [j message -type groupchat -from $room/bob -to user@test.example.com/res -id m1 {
            j body -body one
            j delay -ns urn:xmpp:delay -from $room -stamp 2024-01-01T10:00:00Z
        }]
        set before [lmap r [$::_client message messagestore rows $room?join] { dict get $r server_id }]
        msg_room_peek $room [list [mam_result id r1 from $room/bob type groupchat origin_id m1 body one \
            stamp 2024-01-01T10:00:00Z]] true
        list $before [lmap r [$::_client message messagestore rows $room?join] {
            list [dict get $r body] [dict get $r server_id] }]
    } -result {{{}} {{one r1}}}

test message-first-walk-short-of-a-chat-marks-both-sides-of-its-rows {a first walk that stopped short above a chat's rows, which came by the offline store with no archive id: what the archive holds after the newest of them and between them is marked, and a page back asks for it} \
    {*}$msg_common -body {
        set saved $::tacky_message::MaxCatchupPages
        set ::tacky_message::MaxCatchupPages 1
        try {
            set now [clock seconds]
            set at {ago { clock format [expr {$::now - $ago}] -gmt 1 -format %Y-%m-%dT%H:%M:%SZ }}
            set ::now $now
            msg_ready
            foreach {n ago} {1 7000 5 5000} {
                $::_client conn feed [j message -type chat -from alice@example.com/x -to user@test.example.com -id m$n {
                    j body -body m$n
                    j delay -ns urn:xmpp:delay -from test.example.com -stamp [apply $at $ago]
                }]
            }
            msg_mam_finish [msg_last_mam_iq] [list \
                [mam_result id b9 from bob@example.com/x type chat body b9 stamp [apply $at 1000]]] false
            update
            set rows [lmap r [$::_client message messagestore rows alice@example.com] {
                expr {[dict get $r kind] eq "hole" ? "H" : [dict get $r body]}
            }]
            $::_client message history -chat alice@example.com -limit 20 -command {set ::got}
            lappend rows top [mam_iq_field [msg_last_mam_iq] with] [expr {[mam_iq_field [msg_last_mam_iq] start] ne ""}]
        } finally {
            set ::tacky_message::MaxCatchupPages $saved
        }
    } -result {m1 H m5 H top alice@example.com 1}

# ---- an account that says mam:2 and not sid:0 (IdsUnsaid) --------------------

# bob's s0 of two hours ago, then alice's live line with an id no page of the
# archive gave; the account says $features before it, the stream heard well
# after it came, and the next session starts.
proc msg_unsaid_then_ready {features {mark {}}} {
    set now [clock microseconds]
    msg_store [list [msg_msg timestamp [expr {$now - 7200000000}] chat_jid bob@example.com \
        from_jid bob@example.com/pc server_id s0 body anchor]]
    msg_own_features $features
    if {[llength $mark]} { $::_client message accountwalk WalkFrontier set {*}$mark }
    $::_client conn feed [j message -type chat -id m1 -from alice@example.com/phone {
        j body -body hi
        j stanza-id -ns urn:xmpp:sid:0 -id 999999999 -by $::acc
    }]
    [$::_client store] commit [list \
        [::tacky::core::storage::op_module_put_text [$::_client account_id] \
            message link_heard [expr {$now + 600000000}]] \
        [::tacky::core::storage::op_module_put_text [$::_client account_id] \
            message server_offset 0]]
    msg_ready
}
proc msg_unsaid_peek {id} {
    msg_mam_finish [msg_last_mam_iq] [list [mam_result id $id from bob@example.com/pc type chat body $id \
        stamp [FormatTimestampISO [expr {[clock microseconds] + 3600000000}]]]] false
    msg_last_mam_iq
}

test message-catchup-first-goes-by-time-where-ids-are-not-vouched-for \
    {mam:2 without sid:0, a store of before: the walk asks from a little before the newest row's stamp and names no id; what it brings names the next run's place} \
    {*}$msg_common -body {
        msg_unsaid_then_ready {urn:xmpp:mam:2}
        set walk [msg_unsaid_peek s9]
        set first [list [mam_iq_has_rsm $walk after] [expr {[mam_iq_field $walk start] ne ""}]]
        msg_mam_finish $walk [list \
            [mam_result id s5 from bob@example.com/pc type chat body s5 stamp [FormatTimestampISO [clock microseconds]]] \
            [mam_result id s9 from bob@example.com/pc type chat body s9 \
                stamp [FormatTimestampISO [expr {[clock microseconds] + 3600000000}]]]] true
        # alice writes on.
        $::_client conn feed [j message -type chat -id m2 -from alice@example.com/phone {
            j body -body more
            j stanza-id -ns urn:xmpp:sid:0 -id 999999998 -by $::acc
        }]
        list {*}$first [lrange [$::_client message accountwalk WalkFrontier get] 1 1] [lindex [msg_next_walk_after] 1]
    } -result {0 1 s9 s9}

test message-catchup-goes-on-from-the-archive-s-own-pages \
    {mam:2 without sid:0: the walk at the next connect goes on after the last one the archive's own pages named} \
    {*}$msg_common -body {
        msg_unsaid_then_ready {urn:xmpp:mam:2} [list "" s0 [expr {[clock microseconds] - 7200000000}]]
        set walk [msg_unsaid_peek s9]
        mam_iq_rsm $walk after
    } -result s0

test message-catchup-by-time-cut-off-goes-by-the-same-time \
    {the run by the stamp is cut after its peek, whose rows are the newest then: the next one starts from the same stamp, not above what was not read} \
    {*}$msg_common -body {
        msg_unsaid_then_ready {urn:xmpp:mam:2}
        set walk [msg_unsaid_peek s9]
        set start [mam_iq_field $walk start]
        $::_client conn fire_interrupted "connection reset"
        msg_ready
        set walk [msg_unsaid_peek s10]
        list [expr {[mam_iq_field $walk start] eq $start}] [mam_iq_has_rsm $walk after]
    } -result {1 0}

test message-catchup-learns-that-ids-are-not-vouched-for \
    {the answer that the account does not vouch for its stanza-ids comes when a run has gone on from a row's: another is made at once, from a little before that row's stamp} \
    {*}$msg_common -body {
        msg_unsaid_then_ready {urn:xmpp:mam:2 urn:xmpp:sid:0}
        set walk [msg_unsaid_peek s9]
        set first [mam_iq_rsm $walk after]
        msg_own_features {urn:xmpp:mam:2}
        msg_mam_finish $walk {} true
        update
        set walk [msg_unsaid_peek s9]
        list $first [mam_iq_has_rsm $walk after] [expr {[mam_iq_field $walk start] ne ""}]
    } -result {999999999 0 1}

test message-catchup-keeps-no-place-where-ids-are-vouched-for \
    {mam:2 with sid:0: a run read through keeps nothing in the store, and the next goes on from the newest row's id} \
    {*}$msg_common -body {
        msg_unsaid_then_ready {urn:xmpp:mam:2 urn:xmpp:sid:0}
        msg_own_features {urn:xmpp:mam:2 urn:xmpp:sid:0}
        set walk [msg_unsaid_peek s9]
        msg_mam_finish $walk [list [mam_result id s9 from bob@example.com/pc type chat body s9 \
            stamp [FormatTimestampISO [expr {[clock microseconds] + 3600000000}]]]] true
        list [mam_iq_rsm $walk after] [$::_client message accountwalk WalkFrontier get] \
            [[$::_client store] module_get_text [$::_client account_id] message archive_ids] \
            [$::_client message accountwalk WalkFrom get]
    } -result {999999999 {} {} {}}

test message-room-walk-keeps-its-place-where-the-room-vouches-for-no-id \
    {a room that says mam:2 without sid:0: its walk goes on by the stamp the first time, then from the last id its own archive named} \
    {*}$msg_common -body {
        set room room@muc.example.com
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T10:00:00Z] chat_jid $room?join \
            from_jid $room/bob server_id 999999999 body old]]
        msg_ready
        msg_catchup_finish {}
        $::_client message OnMucRoomInfo -jid $room -info {fetched 1 archived 1 features urn:xmpp:mam:2}
        set out [list [dict get [$::_client message MucWalkStart $room?join] mode]]
        msg_muc_join $room me
        msg_room_peek $room [list [mam_result id r9 from $room/bob type groupchat body new \
            stamp 2024-01-01T10:10:00Z]] true
        lappend out [$::_client message RoomFrontier $room?join get]
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T10:20:00Z] chat_jid $room?join \
            from_jid $room/eve server_id 999999999 body unsaid]]
        lappend out [dict get [$::_client message MucWalkStart $room?join] value]
    } -result {start {mode after value r9 sweepFloor 1704103800000000} r9}

test message-room-walk-learns-that-its-ids-are-not-vouched-for \
    {the answer that a room does not vouch for its stanza-ids comes when its peek has gone out from a row's: the walk under way ends, and another goes from a little before that row's stamp} \
    {*}$msg_common -body {
        set room room@muc.example.com
        set old [ParseTimestamp 2024-01-01T10:00:00Z]
        msg_store [list [msg_msg timestamp $old chat_jid $room?join \
            from_jid $room/bob server_id 999999999 body old]]
        msg_ready
        msg_catchup_finish {}
        msg_muc_join $room me
        set out [list [dict get [$::_client message RoomFrontier $room?join get] value]]
        $::_client message OnMucRoomInfo -jid $room -info {fetched 1 archived 1 features urn:xmpp:mam:2}
        msg_room_peek $room [list [mam_result id r9 from $room/bob type groupchat body new \
            stamp 2024-01-01T10:10:00Z]] false
        set walk [msg_last_mam_iq]
        lappend out [mam_iq_rsm $walk after]
        msg_mam_finish $walk {} true
        update
        set place [$::_client message RoomFrontier $room?join get]
        lappend out [dict get $place mode] [expr {$old - [dict get $place sweepFloor]}]
        msg_room_peek $room [list [mam_result id r9 from $room/bob type groupchat body new \
            stamp 2024-01-01T10:10:00Z]] false
        set walk [msg_last_mam_iq]
        lappend out [mam_iq_has_rsm $walk after] [expr {[mam_iq_field $walk start] ne ""}]
        msg_mam_finish $walk [list [mam_result id r5 from $room/bob type groupchat body missed stamp 2024-01-01T10:05:00Z] \
            [mam_result id r9 from $room/bob type groupchat body new stamp 2024-01-01T10:10:00Z]] true
        update
        lappend out {*}[lmap r [$::_client message messagestore rows $room?join] { dict get $r body }] \
            [dict get [$::_client message RoomFrontier $room?join get] value] \
            [llength [$::_client message messagestore hole list $room?join]]
    } -result {999999999 999999999 start 300000000 0 1 old missed new r9 0}

test message-catchup-gap-not-asked-on-a-resumed-stream {a resumed stream's session stayed available at the server: its run settles on its own page, with no gap query} \
    {*}$msg_common -body {
        set ::tacky_message::GapCheck 1
        msg_listen_done
        set ts [ParseTimestamp 2024-01-01T09:00:00Z]
        msg_store [list [msg_msg timestamp $ts chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        msg_presence_back
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s0 alice@example.com 2024-01-01T09:00:00Z anchor}}] true
        msg_mam_finish [msg_last_mam_iq] {} true
        set n [msg_mam_query_count]
        set ::_events {}
        msg_ready_resumed
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s0 alice@example.com 2024-01-01T09:00:00Z anchor}
            {s1 alice@example.com 2024-01-01T11:01:00Z one}}] true
        tacky unlisten peekdone
        list [expr {[msg_mam_query_count] - $n}] $::_events
    } -result {1 {alice@example.com:1 :1}}

test message-catchup-gap-asked-without-a-reflection-after-the-wait {a server that never reflects our presence still gets the gap query, GapWaitMs after the run's page} \
    {*}$msg_common -body {
        set ::tacky_message::GapCheck 1
        set ::tacky_message::GapWaitMs 20
        try {
            set ts [ParseTimestamp 2024-01-01T09:00:00Z]
            msg_store [list [msg_msg timestamp $ts chat_jid alice@example.com server_id s0 body anchor]]
            msg_ready
            set peek [msg_last_mam_iq]
            set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
            msg_mam_finish $peek [msg_peek_rows $qid {
                {s0 alice@example.com 2024-01-01T09:00:00Z anchor}}] true
            set before [msg_mam_query_count]
            after 100 {set ::_gapwait 1}
            vwait ::_gapwait
            list $before [msg_mam_query_count] [mam_iq_rsm [msg_last_mam_iq] after]
        } finally {
            set ::tacky_message::GapWaitMs 5000
        }
    } -result {1 2 s0}

test message-muc-catchup-forward-stops-on-a-repeating-last {a room's forward walk whose archive answers the same last id again settles short with the reason and the bracket after the room's newest} \
    {*}$msg_common -body {
        set room room@muc.example.com
        set ::_done {}
        tacky listen -tag catchupdone message <CatchupDone> \
            {apply {{ev} { if {[dict get $ev -jid] eq "room@muc.example.com?join"} {
                set ::_done [list [dict get $ev -count] [dict getdef $ev -reason none]] } }}}
        msg_store [list \
            [msg_msg timestamp 100 chat_jid $room?join from_jid $room/alice server_id r1 body old]]
        msg_ready
        msg_catchup_finish {}
        msg_muc_join $room me
        msg_room_peek $room [list \
            [mam_result id r9 from $room/alice \
                type groupchat body newest stamp 2024-01-01T10:05:00Z]]
        set iq [msg_room_walk_iq $room]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id r2 queryid $qid from $room/alice \
                type groupchat body two stamp 2024-01-01T10:00:00Z]] false
        set next [msg_last_mam_iq]
        set qid2 [xsearch $next query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $next [list \
            [mam_result id r2 queryid $qid2 from $room/alice \
                type groupchat body two stamp 2024-01-01T10:00:00Z]] false
        tacky unlisten catchupdone
        # The span between the walk's reach and the peek stays bracketed by
        # the hole the peek left under it; nothing above the peek is.
        list [mam_iq_rsm $next after] [msg_mam_query_count] $::_done \
            [llength [$::_client message messagestore hole list $room?join]] \
            [expr {[lindex [$::_client message messagestore hole list $room?join] 0] < \
                [lindex [$::_client message messagestore newestArchived $room?join] 1]}]
    } -result {r2 4 {1 repeating-last} 1 1}

# ---- a forward walk's pace: big pages, the next asked ahead, one commit ------

# Helper: the MAM queries written to $toJid ("" for our own archive).
proc msg_mam_queries_to {toJid} {
    set n 0
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""
            && [xsearch $stanza -get @to] eq $toJid} { incr n }
    }
    return $n
}

test message-catchup-forward-asks-big-pages {the account's forward walk asks ForwardPageMax (250) a page; a new account's first walk still asks 50} \
    {*}$msg_common -body {
        msg_ready
        set first [mam_iq_rsm [mam_catchup_iq] max]
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        msg_peek_empty
        list $first [mam_iq_rsm [msg_last_mam_iq] max]
    } -result {50 250}

test message-walk-asks-less-where-a-page-takes-long \
    {a page is filed in one go with the stream unread: where a line took so long that the next page would stand over a second, it asks for fewer, ten at the least, and for a whole page again as soon as one went quickly; the first walk's cap counts the lines, not the pages} \
    {*}$msg_common -body {
        set var [$::_client message archivepage info vars LineUs]
        set out {}
        foreach us {0 4000 5000 20000 40000 900000 1000} {
            set $var $us
            lappend out [$::_client message WalkMax 250] [$::_client message WalkMax 50]
        }
        # A first walk whose archive gives a line's stamp in one second for
        # all: the edge comes again with the next page (mam PageEdge).
        set page {{n from first} { dict create complete 0 first $first messages [lmap i [lseq 0 count $n] { j result -id r[expr {$from + $i}] }] }}
        set worth {}
        foreach {n first asked} {50 r0 50 50 r25 50 10 r0 10 1 r0 50 50 "" 50} {
            lappend worth [::tacky_message_accountwalk::PageWorth [apply $page $n 0 $first] $asked]
        }
        lappend out $worth
        foreach {pages slack} {19 0 20 0 20 1 39 20 40 19 60 41} {
            lappend out [$::_client message CatchupIsLast [apply $page 50 0 r0] $pages $slack]
        }
        set out
    } -result {250 50 250 50 200 50 50 50 25 25 10 10 250 50 {1 0.5 0.2 1 1} 0 1 0 0 1 1}

foreach {name lines budget want} {slow 700 1 {600 60} slow-to-its-end 450 1 {450 45} quick 1100 1000000 {1000 20}} {
    test message-first-walk-goes-as-far-in-short-pages-$name \
        "a first walk of $lines lines (pages held to [expr {$budget == 1 ? 10 : 50}]): it ends at a thousand lines, at sixty pages or with the archive, and what it brought is there once" \
        {*}$msg_common -body [string map [list @N@ $lines @B@ $budget] {
            set saved $::tacky_message::PageBudgetUs
            set ::tacky_message::PageBudgetUs @B@
            if {@B@ == 1} { set [$::_client message archivepage info vars LineUs] 1 }
            try {
                set now [clock microseconds]
                set arch {}
                for {set i 0} {$i < @N@} {incr i} {
                    lappend arch r$i [expr {$now - (@N@ - $i) * 1000000}] \
                        [j message -type chat -from alice@example.com/p -to $::acc -id i$i { j body -body "line $i" }]
                }
                msg_ready
                set asked [tacky_mam_serve $arch 100]
            } finally { set ::tacky_message::PageBudgetUs $saved }
            set got [lmap r [$::_client message messagestore rows alice@example.com] { if {[dict get $r kind] ne "message"} continue; dict get $r body }]
            list [llength [lsort -unique $got]] [llength [lsearch -all -exact $asked ""]]
        }] -result $want
}

test message-catchup-forward-asks-the-next-page-before-storing-this-one {a forward page that is not the last asks for the next one before its own rows are stored, and the next page carries the run on} \
    {*}$msg_common -body {
        set ::_done {}
        tacky listen -tag catchupdone message <CatchupDone> \
            {apply {{ev} { if {[dict get $ev -jid] eq ""} { set ::_done [dict get $ev -count] } }}}
        set ::_asked {}
        $::_client bus subscribe ::_probe messagestore:<Inserted> \
            {apply {{args} { lappend ::_asked [msg_mam_query_count] }}}
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        set ::_asked {}
        msg_ready
        msg_peek_empty
        set iq [msg_last_mam_iq]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id s1 queryid $qid from alice@example.com/phone \
                to user@test.example.com body one stamp 2024-01-01T09:01:00Z]] false
        set next [msg_last_mam_iq]
        set qid [xsearch $next query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $next [list \
            [mam_result id s2 queryid $qid from alice@example.com/phone \
                to user@test.example.com body two stamp 2024-01-01T09:02:00Z]] true
        $::_client bus unsubscribe ::_probe
        tacky unlisten catchupdone
        list $::_asked [mam_iq_rsm $next after] [msg_mam_query_count] $::_done \
            [lmap m [msg_store_latest alice@example.com 10] {dict get $m content body}]
    } -result {{3 3} s1 3 2 {anchor one two}}

test message-catchup-forward-page-asked-ahead-after-a-drop-is-dropped {the page asked ahead and answered after an interruption settled its run stores nothing and asks no further} \
    {*}$msg_common -body {
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        msg_peek_empty
        set iq [msg_last_mam_iq]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id s1 queryid $qid from alice@example.com/phone \
                to user@test.example.com body one stamp 2024-01-01T09:01:00Z]] false
        set next [msg_last_mam_iq]
        $::_client conn fire_interrupted "no answer from the server within 1000ms of a probe"
        set qid [xsearch $next query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $next [list \
            [mam_result id s2 queryid $qid from alice@example.com/phone \
                to user@test.example.com body two stamp 2024-01-01T09:02:00Z]] false
        list [msg_mam_query_count] \
            [lmap m [msg_store_latest alice@example.com 10] {dict get $m content body}]
    } -result {3 {anchor one}}

test message-catchup-page-is-one-commit {a catch-up page of several rows in several chats is written in one commit, not one per row} \
    {*}$msg_common -body {
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        msg_peek_empty
        set iq [msg_last_mam_iq]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        set results {}
        foreach n {1 2 3 4 5 6} peer {alice bob carol alice bob carol} {
            lappend results [mam_result id s$n queryid $qid from $peer@example.com/phone \
                to user@test.example.com body "row $n" stamp 2024-01-01T09:0${n}:00Z]
        }
        set db [[$::_client store] db]
        set ::_commits 0
        $db commit_hook {apply {{} { incr ::_commits; return 0 }}}
        try {
            msg_mam_finish $iq $results false
        } finally {
            $db commit_hook {}
        }
        list $::_commits [llength [msg_store_latest bob@example.com 10]]
    } -result {1 2}

test message-muc-catchup-forward-asks-ahead-in-big-pages {a room's forward walk asks ForwardPageMax a page and the next page before storing this one, and counts both pages} \
    {*}$msg_common -body {
        set room room@muc.example.com
        set ::_done {}
        tacky listen -tag catchupdone message <CatchupDone> \
            {apply {{ev} { if {[dict get $ev -jid] eq "room@muc.example.com?join"} {
                set ::_done [dict get $ev -count] } }}}
        msg_store [list \
            [msg_msg timestamp 100 chat_jid $room?join from_jid $room/alice server_id r1 body old]]
        msg_ready
        msg_catchup_finish {}
        msg_muc_join $room me
        msg_room_peek $room [list \
            [mam_result id r9 from $room/alice \
                type groupchat body newest stamp 2024-01-01T10:05:00Z]]
        set ::_asked {}
        $::_client bus subscribe ::_probe messagestore:<Inserted> \
            {apply {{args} { lappend ::_asked [msg_mam_queries_to room@muc.example.com] }}}
        set iq [msg_room_walk_iq $room]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $iq [list \
            [mam_result id r2 queryid $qid from $room/alice \
                type groupchat body two stamp 2024-01-01T10:00:00Z]] false
        set next [msg_last_mam_iq]
        set qid2 [xsearch $next query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $next [list \
            [mam_result id r3 queryid $qid2 from $room/alice \
                type groupchat body three stamp 2024-01-01T10:01:00Z]] true
        $::_client bus unsubscribe ::_probe
        tacky unlisten catchupdone
        list [mam_iq_rsm $iq max] [mam_iq_rsm $next max] [mam_iq_rsm $next after] \
            $::_asked [msg_mam_queries_to $room] $::_done
    } -result {250 250 r2 {3 3} 3 2}

# ---- the rooms' walks: a peek at the join, the walk in line ------------------

# The stamp of minute $min past 2024-01-01T10:00:00Z.
proc msg_min_stamp {min} {
    clock format [expr {[clock scan 2024-01-01T10:00:00Z -format %Y-%m-%dT%H:%M:%SZ \
        -timezone :UTC] + $min * 60}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC
}

# A room whose store holds one message, id $sid at minute 0: a cursor its
# walk goes on from.
proc msg_room_with_cursor {room sid} {
    msg_store [list [msg_msg chat_jid $room?join from_jid $room/alice server_id $sid \
        body old timestamp [expr {[clock scan 2024-01-01T10:00:00Z \
            -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC] * 1000000}]]]
}

# Join $room and answer its peek with one message at minute $min, short of
# the room's stored id: a gap the room's walk is to fill.
proc msg_room_join_peeked {room min} {
    msg_muc_join $room me
    msg_room_peek $room [list [mam_result id p-$room from $room/bob type groupchat \
        body new stamp [msg_min_stamp $min]]]
}

# How many messages the store holds for $room: all of them, where a page
# (msg_store_latest) stops at a hole.
proc msg_room_held {room} {
    llength [lmap r [$::_client message messagestore rows $room?join] {
        if {[dict get $r kind] ne "message"} continue
        set r
    }]
}

# The rooms a walk query (no <before/>) went to, in order.
proc msg_room_walks {} {
    set out {}
    foreach stanza [$::_client conn get_written] {
        set to [xsearch $stanza -get @to]
        if {$to ne "" && [xsearch $stanza query -ns urn:xmpp:mam:2] ne ""
            && ![mam_iq_has_rsm $stanza before]} { lappend out [lindex [split $to @] 0] }
    }
    return $out
}

# Helper: how many MAM queries went to $room: its peeks ($before 1) or its
# walk's pages ($before 0).
proc msg_room_iq_count {room before} {
    set n 0
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""
            && [xsearch $stanza -get @to] eq $room
            && [mam_iq_has_rsm $stanza before] == $before} { incr n }
    }
    return $n
}

# The latest query of the account's own archive.
proc msg_last_account_iq {} {
    set found ""
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne "" && [xsearch $stanza -get @to] eq ""} {
            set found $stanza
        }
    }
    return $found
}

test message-room-walks-wait-for-the-account-and-go-two-at-a-time-newest-first \
    {five rooms with stored ids peek at their join; their walks wait for the account's walk, then go two at a time, the room with the newest message first} \
    {*}$msg_common -body {
        foreach n {1 2 3 4 5} { msg_room_with_cursor r$n@muc.example.com c$n }
        msg_store [list [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        foreach n {1 2 3 4 5} min {20 10 30 15 25} {
            msg_room_join_peeked r$n@muc.example.com $min
        }
        set during [msg_room_walks]
        msg_catchup_finish {}
        set afterPeek [msg_room_walks]
        msg_mam_finish [msg_last_account_iq] {}
        set first [msg_room_walks]
        msg_mam_finish [msg_room_walk_iq r3@muc.example.com] {}
        set second [msg_room_walks]
        msg_mam_finish [msg_room_walk_iq r5@muc.example.com] {}
        msg_mam_finish [msg_room_walk_iq r1@muc.example.com] {}
        set third [msg_room_walks]
        list $during $afterPeek $first $second $third [mam_iq_rsm [msg_room_walk_iq r2@muc.example.com] after]
    } -result {{} {} {r3 r5} {r3 r5 r1} {r3 r5 r1 r4 r2} c2}

test message-room-peek-draws-before-the-walk \
    {a room's peek is stored, told and closes the room's bracket before its walk, which opens one of its own and fills the gap} \
    {*}$msg_common -body {
        set room r1@muc.example.com
        set ::_ev {}
        tacky listen -tag o2s message <CatchupStarted> {apply {{ev} {
            if {[dict get $ev -jid] ne ""} { lappend ::_ev started } }}}
        tacky listen -tag o2d message <CatchupDone> {apply {{ev} {
            if {[dict get $ev -jid] ne ""} { lappend ::_ev done:[dict get $ev -count] } }}}
        tacky listen -tag o2t message <Tail> {apply {{ev} {
            if {[dict get $ev -jid] eq "r1@muc.example.com?join"} { lappend ::_ev tail } }}}
        msg_room_with_cursor $room c1
        msg_ready
        msg_catchup_finish {}
        msg_room_join_peeked $room 20
        set atPeek [list $::_ev [msg_room_held $room] \
            [llength [$::_client message messagestore hole list $room?join]]]
        set walk [msg_room_walk_iq $room]
        msg_archive_answer $walk [list \
            [mam_result id c1 from $room/alice type groupchat body old stamp [msg_min_stamp 0]] \
            [mam_result id w1 from $room/carol type groupchat body between stamp [msg_min_stamp 10]] \
            [mam_result id p-$room from $room/bob type groupchat body new stamp [msg_min_stamp 20]]]
        tacky unlisten o2s
        tacky unlisten o2d
        tacky unlisten o2t
        list $atPeek [mam_iq_rsm $walk after] $::_ev \
            [lmap m [msg_store_latest $room?join] {dict get $m content body}] \
            [llength [$::_client message messagestore hole list $room?join]]
    } -result {{{started tail done:1 started} 2 1} c1 {started tail done:1 started tail done:1} {old between new} 0}

test message-room-peek-reaching-the-stored-id-walks-no-further \
    {a room's peek that reaches back to its stored id closes the gap: one bracket, no walk, no hole} \
    {*}$msg_common -body {
        set room r1@muc.example.com
        set ::_ev {}
        tacky listen -tag o2s message <CatchupStarted> {apply {{ev} {
            if {[dict get $ev -jid] ne ""} { lappend ::_ev started } }}}
        tacky listen -tag o2d message <CatchupDone> {apply {{ev} {
            if {[dict get $ev -jid] ne ""} { lappend ::_ev done:[dict get $ev -count] } }}}
        msg_room_with_cursor $room c1
        msg_ready
        msg_catchup_finish {}
        msg_muc_join $room me
        msg_room_peek $room [list \
            [mam_result id c1 from $room/alice type groupchat body old stamp [msg_min_stamp 0]] \
            [mam_result id p1 from $room/bob type groupchat body new stamp [msg_min_stamp 20]]]
        tacky unlisten o2s
        tacky unlisten o2d
        list $::_ev [msg_room_walks] [llength [msg_store_latest $room?join]] \
            [llength [$::_client message messagestore hole list $room?join]]
    } -result {{started done:1} {} 2 0}

test message-room-walks-in-line-go-with-a-drop \
    {a drop empties the rooms' line: the walks in line never start, the next stream's walk starts none, and a walk the drop settled stores nothing} \
    {*}$msg_common -body {
        foreach n {1 2 3} { msg_room_with_cursor r$n@muc.example.com c$n }
        msg_ready
        foreach n {1 2 3} min {30 20 10} { msg_room_join_peeked r$n@muc.example.com $min }
        msg_catchup_finish {}
        set walking [msg_room_walks]
        set iq [msg_room_walk_iq r1@muc.example.com]
        $::_client conn fire_interrupted "connection closed by the server"
        msg_archive_answer $iq [list \
            [mam_result id w1 from r1@muc.example.com/carol type groupchat body late stamp [msg_min_stamp 5]]]
        set afterDrop [msg_room_walks]
        $::_client conn clear
        msg_ready
        msg_catchup_finish {}
        list $walking $afterDrop [msg_room_walks] [msg_room_held r1@muc.example.com]
    } -result {{r1 r2} {r1 r2} {} 2}

test message-room-left-in-line-is-not-walked \
    {a room left while its walk waits in line is not walked; the others are} \
    {*}$msg_common -body {
        foreach n {1 2 3} { msg_room_with_cursor r$n@muc.example.com c$n }
        msg_ready
        foreach n {1 2 3} min {30 20 10} { msg_room_join_peeked r$n@muc.example.com $min }
        $::_client emit muc <Left> -jid r2@muc.example.com
        msg_catchup_finish {}
        set first [msg_room_walks]
        msg_mam_finish [msg_room_walk_iq r1@muc.example.com] {}
        msg_mam_finish [msg_room_walk_iq r3@muc.example.com] {}
        list $first [msg_room_walks]
    } -result {{r1 r3} {r1 r3}}

test message-room-joined-while-the-line-runs-joins-it \
    {a room joined while two rooms walk peeks at once and walks when a slot frees} \
    {*}$msg_common -body {
        foreach n {1 2 3} { msg_room_with_cursor r$n@muc.example.com c$n }
        msg_ready
        msg_catchup_finish {}
        msg_room_join_peeked r1@muc.example.com 30
        msg_room_join_peeked r2@muc.example.com 20
        set before [msg_room_walks]
        msg_room_join_peeked r3@muc.example.com 10
        set queued [msg_room_walks]
        msg_mam_finish [msg_room_walk_iq r2@muc.example.com] {}
        list $before $queued [msg_room_walks]
    } -result {{r1 r2} {r1 r2} {r1 r2 r3}}

test message-room-walks-wait-for-the-peeks-out \
    {a room walk waits for every room peek still out, so the room with the newest message walks first though its peek is answered last (a join that waits for its disco#info peeks late, C34)} \
    {*}$msg_common -body {
        foreach n {1 2 3} { msg_room_with_cursor r$n@muc.example.com c$n }
        msg_ready
        foreach n {1 2 3} { msg_muc_join r$n@muc.example.com me }
        msg_catchup_finish {}
        msg_room_peek r1@muc.example.com [list [mam_result id p-r1 from r1@muc.example.com/bob \
            type groupchat body new stamp [msg_min_stamp 10]]]
        set oneOut [msg_room_walks]
        msg_room_peek r2@muc.example.com [list [mam_result id p-r2 from r2@muc.example.com/bob \
            type groupchat body new stamp [msg_min_stamp 30]]]
        msg_room_peek r3@muc.example.com [list [mam_result id p-r3 from r3@muc.example.com/bob \
            type groupchat body new stamp [msg_min_stamp 20]]]
        list $oneOut [msg_room_walks]
    } -result {{} {r2 r3}}

test message-room-walks-wait-for-a-resumed-account-walk \
    {a resumed stream walks the account again before the rooms in line: settling the old account run starts no room walk} \
    {*}$msg_common -body {
        msg_room_with_cursor r1@muc.example.com c1
        msg_store [list [msg_msg timestamp 100 chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        msg_room_join_peeked r1@muc.example.com 20
        msg_ready_resumed
        set resumed [msg_room_walks]
        msg_mam_finish [msg_last_account_iq] {}
        set afterPeek [msg_room_walks]
        msg_mam_finish [msg_last_account_iq] {}
        list $resumed $afterPeek [msg_room_walks]
    } -result {{} {} r1}

test message-room-send-pending-waits-for-the-walk-in-line \
    {a room send pending at close is not sent when the account's walk settles while the room waits in line, but once the room's walk has looked for it} \
    {*}$msg_common -body {
        msg_room_pending_then_newer oid-room-line
        msg_ready
        msg_muc_join room@conf.example.com me
        msg_muc_there room@conf.example.com
        msg_room_peek room@conf.example.com [list \
            [mam_result id r-peek from room@conf.example.com/bob type groupchat \
                body "newest" stamp 2024-06-01T12:05:00Z]]
        set atPeek [msg_sent_to room@conf.example.com "to room"]
        msg_catchup_finish {}
        set atAccount [msg_sent_to room@conf.example.com "to room"]
        msg_archive_answer [msg_room_walk_iq room@conf.example.com] [list \
            [mam_result id r-newer from room@conf.example.com/bob type groupchat \
                body "newer" stamp 2024-06-01T12:01:00Z]]
        list $atPeek $atAccount [msg_sent_to room@conf.example.com "to room"]
    } -result {0 0 1}

# ---- the first walk's wait (L1) ----------------------------------------------

# Since 2026-10-27 the query goes at each <Ready> (the first stream's is
# dead with it, as a forward walk's would be) and the wait re-arms for
# the page: one query per stream, and the first page processed once.
test message-first-walk-double-ready-walks-once {a second <Ready> inside the first walk's wait re-arms it: a query per stream, the first page taken once} \
    {*}$msg_common -body {
        set ::tacky_message::FirstWalkWaitMs 50
        try {
            msg_ready
            msg_ready
            set queries [msg_mam_query_count]
            msg_mam_respond [list [list id w1 from alice@example.com/phone body hello]]
            set ::_tick 0
            after 200 {set ::_tick 1}
            vwait ::_tick
            list $queries [msg_mam_query_count] [llength [msg_store_latest alice@example.com]]
        } finally {
            set ::tacky_message::FirstWalkWaitMs 0
        }
    } -result {2 2 1}

# =============================================================================
# MUC private messages the MUC module does not claim (review 2026-09-29 M11)
# =============================================================================

# Every chat JID a row is stored under, sorted and unique.
proc msg_chat_jids {} {
    lsort -unique [lmap row [$::_client message messagestore rows] {
        if {[dict get $row chat_jid] eq "anchor@example.com"} continue
        dict get $row chat_jid
    }]
}

# interop #52 (ejabberd, comment 3468): the room refuses our private
# message and ejabberd keeps the refused copy in our own archive anyway; the
# catch-up that brings that copy does not make the failed row sent.
test message-pm-refused-stays-failed-past-its-archive-copy \
    {a private message the room refused stays failed when the account archive's copy of it comes back} \
    {*}$msg_common \
    -body {
        set chat room@muc.example.com/bob
        $::_client message send -chat $chat -body "psst"
        set sent ""
        foreach w [$::_client conn get_written] {
            if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq $chat} { set sent $w }
        }
        set id [xsearch $sent -get @id]
        $::_client conn feed [j message -type error -from $chat -id $id {
            j x -ns http://jabber.org/protocol/muc#user
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set failed [dict get [lindex [$::_client message messagestore rows $chat] end] server_status]
        set copy [j message -type chat -from user@test.example.com/res -to $chat -id $id {
            j origin-id -ns urn:xmpp:sid:0 -id $id
            j x -ns http://jabber.org/protocol/muc#user
            j body -body "psst"
        }]
        msg_catchup [dict create complete 1 messages [list \
            [mam_result_with arch1 [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1] $copy]]]
        set rows [$::_client message messagestore rows $chat]
        list $failed [llength $rows] [dict get [lindex $rows end] server_status] \
            [dict get [lindex $rows end] fail_reason]
    } -result {failed 1 failed not-in-room}

# interop #52 (comment 3512): Retry on that row sets it going again; the
# refused attempt's archive copy, stamped before the Retry, is no word on
# the new attempt and leaves it pending. A copy from after it confirms it.
test message-retried-row-not-confirmed-by-the-refused-attempts-copy \
    {a failed row sent again stays pending past the archive copy of the attempt that failed, and a copy stamped after the retry confirms it} \
    {*}$msg_common \
    -body {
        set chat room@muc.example.com/bob
        $::_client message send -chat $chat -body "psst"
        set sent ""
        foreach w [$::_client conn get_written] {
            if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq $chat} { set sent $w }
        }
        set id [xsearch $sent -get @id]
        $::_client conn feed [j message -type error -from $chat -id $id {
            j x -ns http://jabber.org/protocol/muc#user
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set row [lindex [$::_client message messagestore rows $chat] end]
        set failed [dict get $row server_status]
        $::_client message resend -chat $chat -id [dict get $row id]
        set copy [j message -type chat -from user@test.example.com/res -to $chat -id $id {
            j origin-id -ns urn:xmpp:sid:0 -id $id
            j x -ns http://jabber.org/protocol/muc#user
            j body -body "psst"
        }]
        msg_catchup [dict create complete 1 messages [list \
            [mam_result_with arch1 [clock format [expr {[clock seconds] - 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1] $copy]]]
        set mid [dict get [lindex [$::_client message messagestore rows $chat] end] server_status]
        msg_catchup [dict create complete 1 messages [list \
            [mam_result_with arch2 [clock format [expr {[clock seconds] + 5}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1] $copy]]]
        set rows [$::_client message messagestore rows $chat]
        list $failed $mid [llength $rows] [dict get [lindex $rows end] server_status]
    } -result {failed pending 1 {}}

test message-pm-chat-state-goes-to-the-pm-chat \
    {an occupant's bodiless chat state is told for room/nick, not for a phantom room@muc chat} \
    {*}$msg_emit_common \
    -body {
        msg_ready
        msg_catchup_finish {}
        msg_muc_join room@muc.example.com me
        $::_client conn feed [j message -type chat -from room@muc.example.com/alice {
            j composing -ns http://jabber.org/protocol/chatstates
            j x -ns http://jabber.org/protocol/muc#user
        }]
        msg_emitted message <ChatState>
    } -result {{-jid room@muc.example.com/alice -state composing}}

test message-pm-type-normal-is-filed-under-room-nick \
    {a type=normal PM from a joined room's occupant is stored under room/nick} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com me
        $::_client conn feed [j message -type normal -from room@muc.example.com/alice {
            j body -body "psst"
        }]
        msg_chat_jids
    } -result {room@muc.example.com/alice}

test message-pm-sent-carbon-is-filed-under-room-nick \
    {the sent carbon of our own PM from another device goes to the room/nick chat} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -from $::acc {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -from $::acc/other -to room@muc.example.com/alice -id pm1 {
                        j body -body "hi alice"
                        j x -ns http://jabber.org/protocol/muc#user
                    }
                }
            }
        }]
        msg_chat_jids
    } -result {room@muc.example.com/alice}

test message-pm-received-carbon-for-a-room-joined-elsewhere \
    {the received carbon of a PM from a room joined only on another device goes to room/nick} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type chat -from $::acc {
            j received -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -from room@muc.example.com/alice -to $::acc/other -id pm2 {
                        j body -body "hi you"
                        j x -ns http://jabber.org/protocol/muc#user
                    }
                }
            }
        }]
        msg_chat_jids
    } -result {room@muc.example.com/alice}

test message-pm-in-the-account-archive-is-filed-under-room-nick \
    {a PM in the account archive goes to its room/nick chat, not to room@muc} \
    {*}$msg_common \
    -body {
        msg_catchup [dict create messages [list [j result -ns urn:xmpp:mam:2 -id a1 {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2024-01-01T10:00:00Z
                j message -type chat -from room@muc.example.com/alice -to $::acc {
                    j body -body "archived pm"
                    j x -ns http://jabber.org/protocol/muc#user
                }
            }
        }]] complete 1]
        msg_chat_jids
    } -result {room@muc.example.com/alice}

test message-full-jid-peer-without-muc-marks-stays-bare \
    {a 1:1 message from a full JID that is no room is still filed under the bare JID} \
    {*}$msg_common \
    -body {
        $::_client conn feed [j message -type normal -from alice@example.com/phone {
            j body -body "plain"
        }]
        msg_chat_jids
    } -result {alice@example.com}

# =============================================================================
# A catch-up run settled on a drop (review 2026-09-29 M14)
# =============================================================================

test message-catchup-settled-run-does-not-walk-beside-the-new-one \
    {the old run's page answering after a resume neither settles the new run nor tells its chats} \
    {*}$msg_common \
    -body {
        set ::_events {}
        tacky listen -tag m14 message <CatchupDone> {apply {{ev} {
            lappend ::_events [dict get $ev -jid]:[dict get $ev -count]
        }}}
        msg_store [list \
            [msg_msg timestamp 100 chat_jid alice@example.com server_id s1 body anchor]]
        msg_ready
        set old [msg_last_mam_iq]
        $::_client conn fire_interrupted "connection closed by the server"
        msg_ready_resumed
        set new [msg_last_mam_iq]
        # The first run's query was kept by mam and answers now.
        msg_mam_finish $old [list [mam_result id b1 from bob@example.com body late \
            queryid [xsearch $old query -ns urn:xmpp:mam:2 -get @queryid]]]
        set afterOld $::_events
        msg_mam_finish $new [list [mam_result id b1 from bob@example.com body late \
            queryid [xsearch $new query -ns urn:xmpp:mam:2 -get @queryid]]]
        msg_mam_finish [msg_last_mam_iq] {}
        tacky unlisten m14
        list [expr {$old ne $new}] $afterOld $::_events
    } -result {1 :0 {:0 bob@example.com:1 :1}}

test message-catchup-settled-room-run-does-not-close-the-rejoin \
    {a room page of the sync a drop settled does not close the sync the rejoin opened} \
    {*}$msg_common \
    -body {
        set ::_events {}
        tacky listen -tag m14r message <CatchupDone> {apply {{ev} {
            if {[dict get $ev -jid] ne ""} { lappend ::_events [dict get $ev -jid]:[dict get $ev -count] }
        }}}
        msg_ready
        msg_muc_join room@muc.example.com me
        set old [mam_iq_to room@muc.example.com]
        $::_client conn fire_interrupted "connection closed by the server"
        $::_client conn clear
        msg_ready
        msg_muc_join room@muc.example.com me
        set new [mam_iq_to room@muc.example.com]
        msg_mam_finish $old [list [mam_result id r1 from room@muc.example.com/alice \
            type groupchat body "old run" \
            queryid [xsearch $old query -ns urn:xmpp:mam:2 -get @queryid]]]
        set afterOld $::_events
        msg_mam_finish $new [list [mam_result id r1 from room@muc.example.com/alice \
            type groupchat body "old run" \
            queryid [xsearch $new query -ns urn:xmpp:mam:2 -get @queryid]]]
        tacky unlisten m14r
        list $afterOld $::_events
    } -result {room@muc.example.com?join:0 {room@muc.example.com?join:0 room@muc.example.com?join:1}}

# =============================================================================
# Pending room sends (review 2026-09-29 M13)
# =============================================================================

proc msg_pending_room_row {oid} {
    msg_store [list [msg_msg chat_jid room@conf.example.com?join \
        body "to room" from_jid $::acc own_id $oid \
        server_status pending encryption "" timestamp 1000000]]
}

test message-pending-room-send-goes-out-when-the-room-joined-first \
    {a room that joined before the catch-up settled gets its pending message when it settles} \
    {*}$msg_common \
    -body {
        $::_client omemo set_enabled -jid room@conf.example.com -value 0
        msg_pending_room_row oid-r1
        msg_ready
        msg_muc_join room@conf.example.com me
        msg_muc_there room@conf.example.com
        # The room's own walk settles first, its archive without the send.
        msg_mam_finish [mam_iq_to room@conf.example.com] {}
        set beforeSettle [msg_sent_to room@conf.example.com "to room"]
        msg_catchup_finish {}
        list $beforeSettle [msg_sent_to room@conf.example.com "to room"]
    } -result {0 1}

test message-pending-room-send-confirmed-meanwhile-is-not-resent \
    {a room message confirmed after the catch-up marked the room is not sent again on join} \
    {*}$msg_common \
    -body {
        $::_client omemo set_enabled -jid room@conf.example.com -value 0
        msg_pending_room_row oid-r2
        msg_ready
        msg_catchup_finish {}
        # The resumed stream's SM ack confirms it before the room joins.
        $::_client message messagestore confirmByOwnIds [list oid-r2]
        msg_muc_join room@conf.example.com me
        msg_sent_to room@conf.example.com "to room"
    } -result {0}

test message-pending-room-send-marked-twice-goes-out-once \
    {two retry runs before the join send the room's pending message once} \
    {*}$msg_common \
    -body {
        $::_client omemo set_enabled -jid room@conf.example.com -value 0
        msg_pending_room_row oid-r3
        $::_client message RetryPending
        $::_client message RetryPending
        msg_ready
        msg_muc_join room@conf.example.com me
        msg_muc_there room@conf.example.com
        msg_mam_finish [mam_iq_to room@conf.example.com] {}
        msg_sent_to room@conf.example.com "to room"
    } -result {1}

test message-retrysend-skips-a-row-no-longer-pending \
    {RetrySend of a row the server confirmed writes nothing} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid alice@example.com body "done" \
            from_jid $::acc own_id oid-c1 server_status pending timestamp 1000000]]
        $::_client message messagestore confirmByOwnIds [list oid-c1]
        $::_client conn clear
        $::_client message RetrySend [dict create chat_jid alice@example.com \
            body done own_id oid-c1 encryption ""]
        llength [$::_client conn get_written]
    } -result {0}

# =============================================================================
# A MUC PM is a 1:1 chat for ids and authorisation (review 2026-09-29 L26)
# =============================================================================

test message-pm-reference-id-is-the-origin-id \
    {a reply or reaction in a PM names the origin-id the partner saw, not our archive's id} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid room@muc.example.com/alice \
            from_jid room@muc.example.com/alice timestamp 2000000 \
            server_id our-archive-id origin_id alice-oid body hi]]
        list [$::_client message ReferenceId room@muc.example.com/alice 2000000] \
             [dict get [$::_client message thread_id -chat room@muc.example.com/alice -id [row_id_of $::_client room@muc.example.com/alice 2000000]] thread]
    } -result {alice-oid alice-oid}

test message-pm-room-reference-id-stays-the-stanza-id \
    {in the room's groupchat the reference is still the room's stanza-id} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid room@muc.example.com?join \
            from_jid room@muc.example.com/alice timestamp 2000000 \
            server_id room-sid origin_id alice-oid body hi]]
        $::_client message ReferenceId room@muc.example.com?join 2000000
    } -result {room-sid}

test message-pm-partner-retraction-is-honoured \
    {the PM partner's retraction of its own message tombstones it; one aimed at ours does not} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com me
        msg_store [list [msg_msg chat_jid room@muc.example.com/alice \
            from_jid $::acc own_id mine origin_id mine timestamp 1000000 body "ours"]]
        $::_client conn feed [j message -type chat -from room@muc.example.com/alice -id a1 {
            j origin-id -ns urn:xmpp:sid:0 -id a1
            j body -body "hers"
            j x -ns http://jabber.org/protocol/muc#user
        }]
        foreach target {a1 mine} {
            $::_client conn feed [j message -type chat -from room@muc.example.com/alice {
                j retract -ns urn:xmpp:message-retract:1 -id $target
                j x -ns http://jabber.org/protocol/muc#user
            }]
        }
        lmap m [msg_store_latest room@muc.example.com/alice] {
            list [expr {[dict get $m own_id] ne "" ? "ours" : "hers"}] [dict get $m retracted]
        }
    } -result {{ours 0} {hers 1}}

test message-pm-own-retraction-goes-out \
    {retract in a PM sends the <retract/> to the partner rather than doing nothing} \
    {*}$msg_common \
    -body {
        msg_ready
        msg_muc_join room@muc.example.com me
        $::_client omemo set_enabled -jid room@muc.example.com/alice -value 0
        tacky message send -acc $acc -chat room@muc.example.com/alice -body "oops"
        set ts [dict get [lindex [msg_store_latest room@muc.example.com/alice] 0] timestamp]
        $::_client conn clear
        tacky message retract -acc $acc -chat room@muc.example.com/alice -id [row_id $acc room@muc.example.com/alice $ts]
        set s [lindex [$::_client conn get_written] end]
        list [xsearch $s -get @to] [xsearch $s -get @type] \
             [expr {[xsearch $s retract -ns urn:xmpp:message-retract:1 -get @id] ne ""}]
    } -result {room@muc.example.com/alice chat 1}

# =============================================================================
# XEP-0490 for rooms (review 2026-09-29 L27)
# =============================================================================

proc msg_mds_event {itemId by sid} {
    $::_client conn feed [j message -from $::acc {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mds:displayed:0 {
                j item -id $itemId {
                    j displayed -ns urn:xmpp:mds:displayed:0 {
                        j stanza-id -ns urn:xmpp:sid:0 -by $by -id $sid
                    }
                }
            }
        }
    }]
}

test message-mds-room-read-point-is-published \
    {mark_displayed in a room publishes the room's item with the room's stanza-id and sends no marker} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg chat_jid room@muc.example.com?join from_jid room@muc.example.com/alice \
            timestamp 5100000 origin_id oid1 server_id room-sid1]]
        tacky message mark_displayed -acc $acc -chat room@muc.example.com?join -id [row_id $acc room@muc.example.com?join 5100000]
        set pubs {}
        foreach s [$::_client conn get_written] {
            if {[xsearch $s pubsub publish -get @node] eq "urn:xmpp:mds:displayed:0"} { lappend pubs $s }
        }
        set p [lindex $pubs 0]
        list [llength $pubs] [xsearch $p pubsub publish item -get @id] \
            [xsearch $p pubsub publish item displayed -ns urn:xmpp:mds:displayed:0 stanza-id -get @id] \
            [xsearch $p pubsub publish item displayed -ns urn:xmpp:mds:displayed:0 stanza-id -get @by] \
            [msg_written_marker displayed urn:xmpp:chat-markers:0]
    } -result {1 room@muc.example.com room-sid1 room@muc.example.com {}}

test message-mds-room-item-moves-the-room-read-point \
    {a sibling's item for a room, by the room, moves the read point of room?join} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid room@muc.example.com?join from_jid room@muc.example.com/alice \
            timestamp 5300000 server_id rs3] \
            [msg_msg chat_jid room@muc.example.com?join from_jid room@muc.example.com/alice \
            timestamp 5400000 server_id rs4]]
        msg_mds_event room@muc.example.com room@muc.example.com rs3
        dict get [tacky message own_read -acc $acc -chat room@muc.example.com?join] timestamp
    } -result {5300000}

test message-mds-item-by-a-third-party-resolves-nothing \
    {a stanza-id by neither our account nor the room is not ours to resolve} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 5300000 server_id sid3]]
        msg_mds_event alice@example.com mallory@example.com sid3
        dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp
    } -result {0}

# A room's private chat (XEP-0490 §4.1): the item is the occupant's full
# JID and the stanza-id our account's, as Gajim and Dino publish it.
test message-mds-pm-item-moves-the-pm-read-point \
    {a sibling's item for a room's private chat, named by the occupant's full JID and by our account, moves that chat's read point} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid room@muc.example.com/alice from_jid room@muc.example.com/alice \
            timestamp 5300000 server_id ps3] \
            [msg_msg chat_jid room@muc.example.com/alice from_jid room@muc.example.com/alice \
            timestamp 5400000 server_id ps4]]
        msg_mds_event room@muc.example.com/alice $acc ps3
        list [dict get [tacky message own_read -acc $acc -chat room@muc.example.com/alice] timestamp] \
            [dict get [tacky message own_read -acc $acc -chat room@muc.example.com] timestamp]
    } -result {5300000 0}

test message-mds-pm-read-point-is-published \
    {mark_displayed in a room's private chat publishes the occupant's full JID with our account's stanza-id} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg chat_jid room@muc.example.com/alice from_jid room@muc.example.com/alice \
            timestamp 5100000 origin_id oid1 server_id ps1]]
        tacky message mark_displayed -acc $acc -chat room@muc.example.com/alice -id [row_id $acc room@muc.example.com/alice 5100000]
        set p [lindex [mds_publishes] 0]
        list [xsearch $p pubsub publish item -get @id] \
            [xsearch $p pubsub publish item displayed -ns urn:xmpp:mds:displayed:0 stanza-id -get @id] \
            [xsearch $p pubsub publish item displayed -ns urn:xmpp:mds:displayed:0 stanza-id -get @by]
    } -result {room@muc.example.com/alice ps1 user@test.example.com}

test message-mds-item-naming-an-origin-id-resolves-nothing \
    {an item names a message by its stanza-id alone: one equal to another message's origin-id (an occupant's to choose) moves nothing} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid room@muc.example.com?join from_jid room@muc.example.com/alice \
            timestamp 5300000 server_id rs3] \
            [msg_msg chat_jid room@muc.example.com?join from_jid room@muc.example.com/mallory \
            timestamp 5900000 origin_id rs1 server_id rs9]]
        msg_mds_event room@muc.example.com room@muc.example.com rs1
        dict get [tacky message own_read -acc $acc -chat room@muc.example.com?join] timestamp
    } -result {0}

test message-mds-pending-item-resolves-on-a-live-message \
    {an item naming a message not here yet moves the read point when that message arrives live, archive walk or not} \
    {*}$msg_emit_common \
    -body {
        msg_mds_event alice@example.com $acc live1
        set before [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp]
        $::_client conn feed [j message -type chat -id l1 -from alice@example.com/phone {
            j body -body "read on the phone first"
            j stanza-id -ns urn:xmpp:sid:0 -id live1 -by $acc
        }]
        set stored [dict get [msg_row {server_id live1}] timestamp]
        list $before [expr {[dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] == $stored}] \
            [$::_client message messagestore unreadCount alice@example.com]
    } -result {0 1 0}

# slixmpp's xep_0490 publishes the stanza-id with no `by`.
proc msg_mds_event_no_by {itemId sid} {
    $::_client conn feed [j message -from $::acc {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mds:displayed:0 {
                j item -id $itemId {
                    j displayed -ns urn:xmpp:mds:displayed:0 {
                        j stanza-id -ns urn:xmpp:sid:0 -id $sid
                    }
                }
            }
        }
    }]
}

test message-mds-item-without-by-is-the-room-s-or-the-account-s \
    {an item with no `by` names the room's message for a room we hold, our account's otherwise} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg chat_jid room@muc.example.com?join from_jid room@muc.example.com/alice \
            timestamp 5300000 server_id rs3]]
        msg_store [list [msg_msg timestamp 5400000 server_id sid4]]
        msg_mds_event_no_by room@muc.example.com rs3
        msg_mds_event_no_by alice@example.com sid4
        list [dict get [tacky message own_read -acc $acc -chat room@muc.example.com?join] timestamp] \
            [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp]
    } -result {5300000 5400000}

test message-mds-older-item-leaves-a-newer-pending-one {an item naming a message here does not drop a pending item for a message not here yet: the pending one may be the newer, and moves the read point when its message lands (the audit of 2026-10-27 N10)} \
    {*}$msg_emit_common \
    -body {
        $::_client conn feed [j message -type chat -id l5 -from alice@example.com/phone {
            j body -body five
            j stanza-id -ns urn:xmpp:sid:0 -id live5 -by $acc
        }]
        msg_mds_event alice@example.com $acc live9
        msg_mds_event alice@example.com $acc live5
        set atFive [expr {[dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] == [dict get [msg_row {server_id live5}] timestamp]}]
        $::_client conn feed [j message -type chat -id l9 -from alice@example.com/phone {
            j body -body nine
            j stanza-id -ns urn:xmpp:sid:0 -id live9 -by $acc
        }]
        list $atFive [expr {[dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] == [dict get [msg_row {server_id live9}] timestamp]}] \
            [$::_client message messagestore unreadCount alice@example.com]
    } -result {1 1 0}

test message-mds-point-another-client-set-is-published-over {a read point we published is published again after another client of ours set an older one on the node, so the node does not keep the older point (the audit of 2026-10-27 N11)} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 origin_id oid1 server_id sid1]]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        set first [llength [mds_publishes]]
        msg_mds_event alice@example.com $acc sid0
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        list $first [llength [mds_publishes]]
    } -result {1 2}

test message-mds-same-item-not-published-twice \
    {a read point already published is not published again; a refused one is, at the next read} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 origin_id oid1 server_id sid1]]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        set first [llength [mds_publishes]]
        $::_client iq feed [j iq -type error -id [xsearch [lindex [mds_publishes] 0] -get @id] {
            j error -type cancel { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        list $first [llength [mds_publishes]]
    } -result {1 2}

test message-mds-never-published-behind-the-read-point \
    {mark_displayed of an older message still publishes the read point we hold, never one behind it} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 origin_id oid1 server_id sid1] \
            [msg_msg timestamp 5200000 origin_id oid2 server_id sid2]]
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5200000]
        tacky message mark_displayed -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        mds_published_ids
    } -result {sid2}

test message-mds-a-send-after-a-local-read-publishes-it \
    {a send after a mark_own_read with no mark_displayed (a host that reads that way) publishes the peer's message it passed, as a reply from a notification does (2026-12-08: the other devices stayed unread through a chat answered here)} \
    {*}$msg_common \
    -body {
        tacky_own_pep_known $::_client
        msg_store [list [msg_msg timestamp 5100000 origin_id oid1 server_id sid1]]
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 5100000]
        set before [llength [mds_publishes]]
        tacky message send -acc $acc -chat alice@example.com -body "a reply"
        list $before [mds_published_ids]
    } -result {0 sid1}

# ---- the outside of an OMEMO message ------------------------------------------
#
# XEP-0384's fallback body (the user, 2026-10-01: "OMEMO message should
# carry a fallback body") -- never the text --, a <store/> hint, one XEP-0380
# marker named OMEMO for the profile that goes out (OMEMO 2's when the :2
# element does, else 0.3's), and nothing the caller brings that is the
# encryption's or the server's.

proc msg_omemo_wire {profile {extra {}}} {
    msg_with_legacy_encrypt $profile {
        set s [$::_client message BuildMessageStanza wire bob@example.com \
            "the real text" o1 chat bob@example.com omemo "" "" 0 "" "" {} $extra]
    }
    return $s
}

test message-omemo-wire-has-the-fallback-body \
    {an OMEMO message goes out with XEP-0384's fallback text as its one <body/> under either profile, never the real text, while the readable record keeps the real text} \
    {*}$msg_common -body {
        set readable [$::_client message BuildMessageStanza readable bob@example.com \
            "the real text" o1 chat bob@example.com omemo]
        set out {}
        foreach p {v2 legacy} {
            set s [msg_omemo_wire $p]
            lappend out [lmap b [xsearch $s body] {dict get $b body}] \
                [string first "the real text" [::tacky::core::xml::write $s]]
        }
        list {*}$out [xsearch $readable body -get body]
    } -result [list [list $::xmpp::client::omemo::FALLBACK_BODY] -1 [list $::xmpp::client::omemo::FALLBACK_BODY] -1 {the real text}]

test message-omemo-fallback-text-is-xep-0384s \
    {the fallback body is the text XEP-0384 suggests} \
    -body { set ::xmpp::client::omemo::FALLBACK_BODY } \
    -result "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."

test message-omemo-wire-asks-to-be-stored \
    {an OMEMO message carries one <store xmlns='urn:xmpp:hints'/> under either profile, and a plaintext one none} \
    {*}$msg_common -body {
        set plain [$::_client message BuildMessageStanza wire bob@example.com \
            "hi" o2 chat bob@example.com ""]
        list [llength [xsearch [msg_omemo_wire v2] store -ns urn:xmpp:hints]] \
             [llength [xsearch [msg_omemo_wire legacy] store -ns urn:xmpp:hints]] \
             [llength [xsearch $plain store -ns urn:xmpp:hints]] \
             [llength [xsearch [msg_omemo_wire v2] no-store -ns urn:xmpp:hints]]
    } -result {1 1 0 0}

test message-omemo-eme-names-omemo-2 \
    {an OMEMO 2 message carries one XEP-0380 marker for urn:xmpp:omemo:2, with no name: XEP-0380 lists the namespace (interop C17)} \
    {*}$msg_common -body {
        set eme [xsearch [msg_omemo_wire v2] encryption -ns urn:xmpp:eme:0]
        list [llength $eme] [xsearch [lindex $eme 0] -get @namespace] \
             [xsearch [lindex $eme 0] -get @name]
    } -result {1 urn:xmpp:omemo:2 {}}

test message-omemo-legacy-has-its-eme \
    {a message sent under the legacy profile alone carries one XEP-0380 marker for OMEMO 0.3, with no name: XEP-0380 lists the namespace (interop C17)} \
    {*}$msg_common -body {
        set eme [xsearch [msg_omemo_wire legacy] encryption -ns urn:xmpp:eme:0]
        list [llength $eme] [xsearch [lindex $eme 0] -get @namespace] \
             [xsearch [lindex $eme 0] -get @name]
    } -result {1 eu.siacs.conversations.axolotl {}}

test message-extra-refuses-the-encryptions-own-elements \
    {BuildMessageStanza refuses extra nodes that are a ciphertext, an SCE envelope, an XEP-0380 marker or an XEP-0334 hint, in the clear and under OMEMO} \
    {*}$msg_common -body {
        set out {}
        foreach node [list \
                [j encrypted -ns urn:xmpp:omemo:2 { j payload -body AAAA }] \
                [j encrypted -ns eu.siacs.conversations.axolotl { j payload -body AAAA }] \
                [j envelope -ns urn:xmpp:sce:1 { j content }] \
                [j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2] \
                [j no-store -ns urn:xmpp:hints]] {
            set r1 [catch {msg_omemo_wire v2 [list $node]} e1 o1]
            set r2 [catch {$::_client message BuildMessageStanza wire bob@example.com \
                hi o3 chat bob@example.com "" "" "" 0 "" "" {} [list $node]} e2 o2]
            lappend out [list $r1 [dict getdef $o1 -errorcode ""] $r2 [dict getdef $o2 -errorcode ""]]
        }
        set out
    } -result [lrepeat 5 {1 {TACKY_MESSAGE BAD_EXTRA} 1 {TACKY_MESSAGE BAD_EXTRA}}]

test message-extra-keeps-what-a-forward-wraps \
    {an <encrypted/> or a hint inside a <forwarded/> wrapper is the original's, and passes} \
    {*}$msg_common -body {
        set fwd [j forwarded -ns urn:xmpp:forward:0 {
            j message -from carol@example.com -type chat {
                j encrypted -ns urn:xmpp:omemo:2 { j payload -body AAAA }
                j store -ns urn:xmpp:hints
                j body -body old
            }
        }]
        set s [$::_client message BuildMessageStanza wire bob@example.com \
            hi o4 chat bob@example.com "" "" "" 0 "" "" {} [list $fwd]]
        list [llength [xsearch $s forwarded message encrypted]] \
             [llength [xsearch $s encrypted]] [llength [xsearch $s store]]
    } -result {1 0 0}

# The double envelope (sealer.tcl encrypt_message; the user's ruling of
# 2026-10-01): `encrypt_message` hands back a 0.3 element and a :2 one, and
# the stanza carries both, legacy first, with the one :2 marker; the
# pointers ride inside the :2 envelope for its readers and beside the
# ciphertext for the 0.3 ones, as each profile's reader looks for them.
test message-omemo-double-envelope-on-the-wire \
    {a double envelope goes out as its 0.3 element then its :2 one, one :2 marker, and the <replace/> and <reply/> (a corrected reply's empty quote mark with them) both inside the envelope and beside the ciphertext} \
    {*}$msg_common -body {
        mock_rename ::tacky_omemo encrypt_message encrypt_message.real
        mock_proc ::tacky_omemo encrypt_message {chatJid plaintext {extra {}}} {
            set ::_enc_seen [list $plaintext $extra]
            return [list [j encrypted -ns [::xmpp::client::omemo::ns legacy] { j payload -body ZmFrZQ== }] \
                [j encrypted -ns [::xmpp::client::omemo::ns v2] { j payload -body ZmFrZQ== }]]
        }
        try {
            set s [$::_client message BuildMessageStanza wire bob@example.com \
                "fixed" o1 chat bob@example.com omemo r1 bob@example.com 0 m1]
        } finally {
            mock_rename ::tacky_omemo encrypt_message {}
            mock_rename ::tacky_omemo encrypt_message.real encrypt_message
        }
        set eme [xsearch $s encryption -ns urn:xmpp:eme:0]
        list [lmap e [xsearch $s encrypted] {dict get $e ns}] \
            [llength $eme] [xsearch [lindex $eme 0] -get @namespace] \
            [xsearch $s replace -get @id] [xsearch $s reply -get @id] \
            [lmap n [lindex $::_enc_seen 1] {dict get $n tag}] \
            [expr {[xsearch $s body -get body] eq $::xmpp::client::omemo::FALLBACK_BODY}]
    } -result {{eu.siacs.conversations.axolotl urn:xmpp:omemo:2} 1 urn:xmpp:omemo:2 m1 r1 {replace reply fallback active request markable} 1}

# An OMEMO wire never carries a cleartext XEP-0066 <x/>: the url is the
# encrypted body's (BuildMessageStanza's own contract for oobUrl), and a
# caller that passed one anyway would have put it beside the ciphertext.
test message-omemo-wire-drops-a-cleartext-oob-url \
    {an OMEMO wire form has no <x xmlns='jabber:x:oob'/> even when the caller passes an oobUrl, under either profile, while the plaintext wire keeps it} \
    {*}$msg_common -body {
        set url https://dl.example/GET/leak.png
        set out {}
        foreach p {legacy v2} {
            msg_with_legacy_encrypt $p {
                set s [$::_client message BuildMessageStanza wire bob@example.com \
                    $url o1 chat bob@example.com omemo "" "" 0 "" $url]
            }
            lappend out [llength [xsearch $s x -ns jabber:x:oob]] \
                [string first $url [::tacky::core::xml::write $s]]
        }
        set plain [$::_client message BuildMessageStanza wire bob@example.com \
            $url o2 chat bob@example.com "" "" "" 0 "" $url]
        lappend out [xsearch $plain x -ns jabber:x:oob url -get body]
    } -result {0 -1 0 -1 https://dl.example/GET/leak.png}

# Audit N10: what chats said of chat states is kept for a bounded number of
# chats, the least recently noted going first.
test message-chat-states-seen-is-bounded {past MaxChatStatesSeen chats the oldest noted is forgotten} \
    {*}$msg_common \
    -body {
        set old $::tacky_message::MaxChatStatesSeen
        set ::tacky_message::MaxChatStatesSeen 2
        try {
            foreach who {a b c} {
                $::_client conn feed [j message -type chat -from $who@example.com/x {
                    j composing -ns http://jabber.org/protocol/chatstates
                }]
            }
            lmap who {a b c} { $::_client message ChatStatesSupported $who@example.com }
        } finally { set ::tacky_message::MaxChatStatesSeen $old }
    } -result {{} 1 1}

test message-chat-states-seen-forgets-the-one-heard-from-longest-ago \
    {past MaxChatStatesSeen chats the one that goes is the one longest silent, not the first ever heard} \
    {*}$msg_common \
    -body {
        set old $::tacky_message::MaxChatStatesSeen
        set ::tacky_message::MaxChatStatesSeen 2
        try {
            foreach who {a b a c} {
                $::_client conn feed [j message -type chat -from $who@example.com/x {
                    j composing -ns http://jabber.org/protocol/chatstates
                }]
            }
            lmap who {a b c} { $::_client message ChatStatesSupported $who@example.com }
        } finally { set ::tacky_message::MaxChatStatesSeen $old }
    } -result {1 {} 1}

# Audit N12: a tag lives while its call is in flight, and goes when the call
# answers, so a host naming every call afresh does not grow the table.
test message-history-tag-goes-when-answered {tagged history calls answered from the store leave no tag behind} \
    {*}$msg_common \
    -body {
        msg_store [list [msg_msg timestamp 1000000 body a]]
        set ::_answers 0
        foreach t {t1 t2 t3} {
            tacky message history -acc $::acc -chat alice@example.com -limit 1 -tag $t \
                -command {apply {{r} { incr ::_answers }}}
        }
        set tags [dict keys [set [$::_client.message.pages info vars Tags]]]
        list $::_answers $tags
    } -result {3 {}}

# AUDIT 2026-10-25 #3: the retry of a parked OMEMO row whose peer turned out
# to have no OMEMO (omemo DefaultPlaintext, stood in for) goes in the clear
# only when it names no aesgcm:// url; a forwarded OMEMO file fails instead.
proc fwd_retry_downgraded {} {
    mock_rename ::tacky_omemo DefaultPlaintext DefaultPlaintext.real
    mock_proc ::tacky_omemo DefaultPlaintext {chatJid} { return 1 }
    # He was asked about once more already.
    mock_rename ::tacky_omemo AskBeforeClear AskBeforeClear.real
    mock_proc ::tacky_omemo AskBeforeClear {chatJid} { return 0 }
    try {
        set oid [dict get [fwd_row bob@example.com] own_id]
        set db [$::_client message messagestore rowByOwnId bob@example.com $oid]
        $::_client conn clear
        $::_client message RetrySend [dict create chat_jid bob@example.com \
            body [dict get $db body] own_id $oid encryption omemo]
    } finally {
        mock_rename ::tacky_omemo DefaultPlaintext {}
        mock_rename ::tacky_omemo DefaultPlaintext.real DefaultPlaintext
        mock_rename ::tacky_omemo AskBeforeClear {}
        mock_rename ::tacky_omemo AskBeforeClear.real AskBeforeClear
    }
    set row [fwd_row bob@example.com]
    list [lmap s [$::_client conn get_written] { ::tacky::core::xml::write $s }] \
        [dict get $row server_status] [dict get $row fail_reason]
}

test message-forward-omemo-file-parked-is-never-downgraded-into-the-clear \
    {a forwarded OMEMO file parked under its omemo stamp fails `encrypt` when the peer turns out to have no OMEMO; nothing with its aesgcm:// url is written} -constraints omemoBuilt \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        msg_store [list [msg_msg timestamp 2000000 body $fwd_aesgcm encryption omemo \
            attachments [list [dict create url $fwd_aesgcm path "" type image name image-42.png \
                size 13 mime image/png kind "" duration 0]]]]
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 2000000] -to bob@example.com
        lassign [fwd_retry_downgraded] written status reason
        list [llength $written] [string first aesgcm $written] $status $reason
    } -result {0 -1 failed encrypt}

test message-forward-plain-text-parked-is-downgraded-as-before \
    {the control: a parked forward of text whose peer has no OMEMO goes in the clear} -constraints omemoBuilt \
    {*}$msg_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 1
        msg_store [list [msg_msg timestamp 3000000 body "plain original"]]
        tacky message forward -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 3000000] -to bob@example.com
        lassign [fwd_retry_downgraded] written status reason
        list [llength $written] [expr {[string first "plain original" $written] >= 0}] $reason
    } -result {1 1 {}}

# =============================================================================
# The peek's commit, the frontier across drops, the brackets a complete
# walk takes back, a room's peek and its leave
# =============================================================================

# Helper: a room's archived OMEMO message as a MAM result, id $id for
# query $qid, stamped $stamp; the payload is whatever stand-in for the
# ratchet the test installed reads.
proc msg_room_omemo_result {room id qid stamp} {
    j result -ns urn:xmpp:mam:2 -id $id -queryid $qid {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -type groupchat -from $room/bob -id o-$id {
                j encrypted -ns eu.siacs.conversations.axolotl {
                    j header -sid 4242 { j key -rid 1 -body AAAA }
                    j payload -body later
                }
                j body -body "I sent you an OMEMO encrypted message"
            }
        }
    }
}

# Helper: stand in for the ratchet with $script as decryptForwarded's
# body (args: type selfns win self msgNode ts mode), run $body, put the
# real one back.
proc msg_with_ratchet_standin {script body} {
    mock_rename ::tacky_omemo decryptForwarded decryptForwarded.real
    mock_proc ::tacky_omemo decryptForwarded {msgNode {ts ""} {mode 0}} $script
    try {
        uplevel 1 $body
    } finally {
        mock_rename ::tacky_omemo decryptForwarded {}
        mock_rename ::tacky_omemo decryptForwarded.real decryptForwarded
    }
}

test message-catchup-peek-page-holes-and-frontier-are-one-commit \
    {the peek's page, the holes under it and the walk's frontier go to disk together: a client that dies between them (here: PlacePeekHoles raises after the page is filed) keeps neither the page nor a frontier past the anchor (the one written when the run began), and its next walk starts at the anchor, not at the page's newest row} \
    {*}$msg_common -body {
        mock_rename ::tacky_message_accountwalk PlacePeekHoles PlacePeekHoles.real
        mock_proc ::tacky_message_accountwalk PlacePeekHoles {args} { error "killed here" }
        try {
            msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] \
                chat_jid alice@example.com server_id s0 body anchor]]
            msg_ready
            set peek [msg_last_mam_iq]
            set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
            catch {msg_mam_finish $peek [msg_peek_rows $qid {
                {s9 alice@example.com 2024-01-01T11:09:00Z nine}}] false}
        } finally {
            mock_rename ::tacky_message_accountwalk PlacePeekHoles {}
            mock_rename ::tacky_message_accountwalk PlacePeekHoles.real PlacePeekHoles
        }
        set stored [llength [msg_store_latest alice@example.com 10]]
        $::_client conn fire_disconnect gone
        msg_ready
        msg_peek_empty
        list $stored [mam_iq_rsm [msg_last_mam_iq] after] \
            [llength [$::_client message messagestore hole list alice@example.com]]
    } -result {1 s0 0}

# Helper: run $body while a second connection to the account's file holds
# its write lock (a `storage export` beside the live connection), the
# store's busy_timeout cut to 20 ms; the lock goes when the hook
# msg_unlock is called, or at the end.
proc msg_with_write_lock {body} {
    set db [[$::_client message messagestore cget -store] db]
    set path [lindex [$db eval {PRAGMA database_list}] 2]
    sqlite3 ::msg_locker $path
    ::msg_locker eval {BEGIN IMMEDIATE}
    $db timeout 20
    try {
        uplevel 1 $body
    } finally {
        msg_unlock
        $db timeout 5000
    }
}
proc msg_unlock {} {
    if {[info commands ::msg_locker] ne ""} {
        catch {::msg_locker eval ROLLBACK}
        ::msg_locker close
    }
}

test message-catchup-busy-store-takes-the-page-back-and-walks-it-again \
    {a page whose first results meet SQLITE_BUSY (another connection holds the write lock, released while the page is filed) is not committed and is no fault: the frontier stays at the anchor, the next connect walks the page again and every message of it is stored (FL-REVIEW H1: they were faults and lost)} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] \
            chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s9 alice@example.com 2024-01-01T11:09:00Z nine}}] false
        set walk [msg_last_mam_iq]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        # The lock goes once the page's first result has met it.
        mock_rename ::tacky_messagestore store store.real
        mock_proc ::tacky_messagestore store {messages} {
            set err [catch {$self store.real $messages} r o]
            if {$err} { msg_unlock }
            return -options $o $r
        }
        try {
            msg_with_write_lock {
                set raised [catch {msg_mam_finish $walk [msg_peek_rows $qid {
                    {s1 alice@example.com 2024-01-01T11:01:00Z one}
                    {s2 alice@example.com 2024-01-01T11:02:00Z two}
                    {s3 alice@example.com 2024-01-01T11:03:00Z three}}] true} err]
            }
        } finally {
            mock_rename ::tacky_messagestore store {}
            mock_rename ::tacky_messagestore store.real store
        }
        set kept [lmap m [msg_store_latest alice@example.com 10] {dict get $m content body}]
        $::_client conn fire_disconnect gone
        msg_ready
        msg_peek_empty
        set walk [msg_last_mam_iq]
        set after [mam_iq_rsm $walk after]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [msg_peek_rows $qid {
            {s1 alice@example.com 2024-01-01T11:01:00Z one}
            {s2 alice@example.com 2024-01-01T11:02:00Z two}
            {s3 alice@example.com 2024-01-01T11:03:00Z three}
            {s9 alice@example.com 2024-01-01T11:09:00Z nine}}] true
        list $raised $err $kept $after \
            [lmap m [msg_store_latest alice@example.com 10] {dict get $m content body}]
    } -result {1 {database is locked} nine s0 {anchor one two three nine}}

test message-catchup-frontier-walk-takes-back-the-anchors-bracket \
    {a run anchored at the frontier (a drop mid-walk) that completes takes back the bracket an earlier run left after the anchor the peek started from, as a run anchored there would} \
    {*}$msg_common -body {
        tacky_runs_listen
        set t0 [ParseTimestamp 2024-01-01T09:00:00Z]
        msg_store [list [msg_msg timestamp $t0 chat_jid alice@example.com server_id s0 body anchor]]
        msg_store [list [msg_msg timestamp [expr {$t0 - 3600000000}] chat_jid bob@example.com \
            from_jid bob@example.com/pc server_id b0 body older]]
        # An earlier run that stopped short bracketed alice above her newest.
        $::_client message messagestore hole add alice@example.com newer $t0
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {{b5 bob@example.com 2024-01-01T11:05:00Z five}}] false
        set walk [msg_last_mam_iq]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [msg_peek_rows $qid {
            {b1 bob@example.com 2024-01-01T10:01:00Z one}
            {b2 bob@example.com 2024-01-01T10:02:00Z two}}] false
        $::_client conn fire_disconnect gone
        msg_ready
        set peek2 [msg_last_mam_iq]
        set qid [xsearch $peek2 query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek2 [msg_peek_rows $qid {{b5 bob@example.com 2024-01-01T11:05:00Z five}}] false
        set walk2 [msg_last_mam_iq]
        set cursor [mam_iq_rsm $walk2 after]
        set qid [xsearch $walk2 query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk2 [msg_peek_rows $qid {{b5 bob@example.com 2024-01-01T11:05:00Z five}}] true
        list $cursor [tacky_run_open ""] \
            [$::_client message messagestore hole list alice@example.com] \
            [$::_client message messagestore hole list bob@example.com] \
            [msg_next_walk_after]
    } -result {b2 0 {} {} {2024-01-01T11:00:00Z b2}}

test message-catchup-short-run-brackets-at-its-top \
    {a run that stops short brackets every chat above the run's top, not at the chat's own newest below it; the next complete walk, anchored at the top, takes every bracket back} \
    {*}$msg_common -body {
        set t0 [ParseTimestamp 2024-01-01T09:00:00Z]
        msg_store [list [msg_msg timestamp $t0 chat_jid alice@example.com server_id a0 body alice]]
        msg_store [list [msg_msg timestamp [expr {$t0 + 1000000}] chat_jid bob@example.com \
            from_jid bob@example.com/pc server_id b0 body bob]]
        msg_ready
        msg_peek_empty
        set walk [msg_last_mam_iq]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        # One page, both chats, bob's row the top; then the archive errors out.
        msg_mam_finish $walk [msg_peek_rows $qid {
            {a1 alice@example.com 2024-01-01T10:01:00Z one}
            {b1 bob@example.com 2024-01-01T10:02:00Z two}}] false
        msg_catchup_stop_short
        set top [ParseTimestamp 2024-01-01T10:02:00Z]
        set short [list [$::_client message messagestore hole list alice@example.com] \
            [$::_client message messagestore hole list bob@example.com]]
        $::_client conn fire_disconnect gone
        msg_ready
        msg_peek_empty
        # After a1, below the top's b1 (ReorderMarginUs): what the server
        # archived before b1 and had not delivered is read again.
        set cursor [mam_iq_rsm [msg_last_mam_iq] after]
        msg_mam_finish [msg_last_mam_iq] {} true
        list [expr {$short eq [list [list [expr {$top + 1}]] [list [expr {$top + 1}]]]}] $cursor \
            [llength [$::_client message messagestore hole list alice@example.com]] \
            [llength [$::_client message messagestore hole list bob@example.com]] \
            [msg_next_walk_after]
    } -result {1 a1 0 0 {2024-01-01T09:57:00Z a1}}

test message-catchup-stale-frontier-goes-with-a-walk-whose-peek-errored \
    {a frontier left by a drop mid-walk is cleared by the next complete walk even when that run's peek errored; the connect after it anchors at the newest citizen} \
    {*}$msg_common -body {
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] \
            chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {{s5 alice@example.com 2024-01-01T11:05:00Z five}}] false
        set walk [msg_last_mam_iq]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [msg_peek_rows $qid {
            {s1 alice@example.com 2024-01-01T10:01:00Z one}
            {s2 alice@example.com 2024-01-01T10:02:00Z two}}] false
        $::_client conn fire_disconnect gone
        msg_ready
        msg_mam_fail [msg_last_mam_iq] remote-server-timeout
        set walk2 [msg_last_mam_iq]
        set cursor2 [mam_iq_rsm $walk2 after]
        set qid [xsearch $walk2 query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk2 [msg_peek_rows $qid {
            {s3 alice@example.com 2024-01-01T10:03:00Z three}
            {s5 alice@example.com 2024-01-01T11:05:00Z five}}] true
        $::_client conn fire_disconnect gone
        msg_ready
        msg_peek_empty
        # The anchor is the newest citizen, s5; the walk after a peek that
        # did not reach it goes on from s3, the newest row ReorderMarginUs
        # below it (StartWalk).
        list $cursor2 [mam_iq_rsm [msg_last_mam_iq] after]
    } -result {s2 s3}

test message-catchup-refused-frontier-is-rewritten-at-the-start \
    {a frontier whose rows are gone is refused as the anchor and rewritten as the run's own, so a live row that later rises above it does not make the next run start after it} \
    {*}$msg_common -body {
        set t0 [ParseTimestamp 2024-01-01T09:00:00Z]
        msg_store [list [msg_msg timestamp $t0 chat_jid alice@example.com server_id s0 body anchor]]
        # A walk the link cuts after a page of bob's: the frontier is his
        # row. Then his chat is cleared: no row stands at the frontier.
        msg_ready
        msg_peek_empty
        set walk [msg_last_mam_iq]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [msg_peek_rows $qid {{gone bob@example.com 2024-01-01T10:00:00Z later}}] false
        $::_client conn fire_interrupted "connection reset"
        tacky message clear_history -acc $::acc -chat bob@example.com
        # The next connect walks from alice's row, the store's newest.
        msg_ready
        msg_peek_empty
        set first [mam_iq_rsm [msg_last_mam_iq] after]
        # A live row newer than all of it, and the link cut before that
        # walk ends: the connect after it still walks from alice's row.
        $::_client conn feed [j message -type chat -id l1 -from carol@example.com/pc {
            j stanza-id -ns urn:xmpp:sid:0 -id live1 -by $::acc
            j body -body "live"
        }]
        list $first [lindex [msg_next_walk_after] 1]
    } -result {s0 s0}

test message-catchup-refused-frontier-keeps-its-origin \
    {a refused frontier's origin (where the walks since the last complete one began proving the archive) is kept when it is rewritten, so the complete end still takes back the brackets those walks left (the review's L-RVL1)} \
    {*}$msg_common -body {
        set t0 [ParseTimestamp 2024-01-01T09:00:00Z]
        set from [expr {$t0 - 3600000000}]
        msg_store [list [msg_msg timestamp $t0 chat_jid alice@example.com server_id s0 body anchor]]
        # Left by an earlier session's refused walk.
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$::_client account_id] message walk_frontier \
            [list bob@example.com gone [expr {$t0 + 3600000000}] $from]]]
        msg_ready
        expr {[msg_kept walk_frontier] eq [list alice@example.com s0 $t0 $from]}
    } -result 1

test message-room-peek-answered-after-a-leave-settles \
    {the answer to a room's peek after the room was left settles the room's bracket with nothing, rather than raise and leave the room syncing until the next stream} \
    {*}$msg_common -body {
        tacky_runs_listen
        msg_room_with_cursor r1@muc.example.com c1
        msg_ready
        msg_catchup_finish {}
        msg_muc_join r1@muc.example.com me
        set peek [mam_iq_to r1@muc.example.com]
        $::_client muc SelfLeft r1@muc.example.com 0 {}
        set err [catch {msg_mam_finish $peek [list [mam_result id p1 from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]] false} msg]
        list $err [tacky_run_open r1@muc.example.com?join] [msg_room_walks]
    } -result {0 0 {}}

test message-room-peek-is-read-ahead-of-its-turn \
    {a room's peek (its newest page at the join, read before the room's walk brings the older rows) hands its OMEMO rows to the ratchet as the account's peek does, in mode peek} \
    {*}$msg_common -body {
        set ::_modes {}
        msg_with_ratchet_standin {
            if {[lindex [xsearch $msgNode encrypted] 0] ne ""} { lappend ::_modes $mode }
            return [$self SynthesisePlain $msgNode "opened" "" legacy]
        } {
            msg_room_with_cursor r1@muc.example.com c1
            msg_ready
            msg_catchup_finish {}
            msg_muc_join r1@muc.example.com me
            set peek [mam_iq_to r1@muc.example.com]
            set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
            msg_mam_finish $peek [list [msg_room_omemo_result r1@muc.example.com p1 $qid 2024-01-01T11:00:00Z]] false
        }
        set ::_modes
    } -result peek

test message-room-peek-seals-and-its-walk-opens-and-counts \
    {a room's peek keeps an OMEMO row the ratchet may not open out of order as a sealed placeholder and counts it for nothing; the room's walk opens it in order, in place, and the room's <CatchupDone> counts it then} \
    {*}$msg_common -body {
        msg_with_ratchet_standin {
            if {[lindex [xsearch $msgNode encrypted] 0] eq ""} { return $msgNode }
            if {$mode eq "peek"} { return [$self SynthesisePlain $msgNode "" "" legacy {} "1001 keys" 1] }
            return [$self SynthesisePlain $msgNode "opened text" "" legacy]
        } {
            msg_room_with_cursor r1@muc.example.com c1
            msg_ready
            msg_catchup_finish {}
            msg_muc_join r1@muc.example.com me
            msg_listen_done
            set peek [mam_iq_to r1@muc.example.com]
            set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
            msg_mam_finish $peek [list \
                [mam_result id p1 queryid $qid from r1@muc.example.com/bob type groupchat body plain stamp 2024-01-01T11:00:00Z] \
                [msg_room_omemo_result r1@muc.example.com p2 $qid 2024-01-01T11:01:00Z]] false
            set rows {}
            foreach m [msg_store_latest r1@muc.example.com?join 10] {
                lappend rows [list [dict getdef $m unreadable ""] [dict get $m content body]]
            }
            # Two rows: the room's `older` hole under the peek's rows bounds
            # the page the host reads.
            set peeked [list $::_events [lsort $rows] [llength [$::_client message messagestore sealedRows]]]
            set walk [msg_room_walk_iq r1@muc.example.com]
            set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
            msg_mam_finish $walk [list \
                [mam_result id p1 queryid $qid from r1@muc.example.com/bob type groupchat body plain stamp 2024-01-01T11:00:00Z] \
                [msg_room_omemo_result r1@muc.example.com p2 $qid 2024-01-01T11:01:00Z]] true
            tacky unlisten peekdone
        }
        set rows {}
        foreach m [msg_store_latest r1@muc.example.com?join 10] {
            lappend rows [list [dict getdef $m unreadable ""] [dict get $m content body]]
        }
        list $peeked $::_events [lsort $rows] [llength [$::_client message messagestore sealedRows]]
    } -result {{r1@muc.example.com?join:1 {{sealed {}} {{} plain}} 1} {r1@muc.example.com?join:1 r1@muc.example.com?join:1} {{{} old} {{} plain} {{} {opened text}}} 0}

# The room's walk frontier: a drop or a restart between a room's peek and
# its walk's end continues the walk where it got to, not above the peek.

# Helper: the room's frontier record as stored, "" for none.
proc msg_room_frontier {room} {
    $::_client message RoomFrontier $room?join get
}

# Helper: the most recent MAM query IQ to $room -- its peek ($before 1)
# or its walk ($before 0) -- where mam_iq_to and msg_room_walk_iq return
# the first, a join's earlier queries answered already.
proc msg_room_last_iq {room before} {
    set found ""
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""
            && [xsearch $stanza -get @to] eq $room
            && [mam_iq_has_rsm $stanza before] == $before} { set found $stanza }
    }
    return $found
}

# Helper: answer $room's most recent peek with $rows (mam_result nodes, the
# query id filled in), short of the archive's start.
proc msg_room_last_peek {room rows} {
    set iq [msg_room_last_iq $room 1]
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    msg_mam_finish $iq [lmap rn $rows {
        dict set rn attrs queryid $qid
        set rn
    }] false
}

test message-room-peek-answered-after-a-leave-and-a-rejoin-asks-again \
    {a room put out and joined again while its peek was in flight (the <Joined> found the bracket open and asked nothing) is peeked again when that answer settles the bracket, and walks from its stored cursor} \
    {*}$msg_common -body {
        msg_room_with_cursor r1@muc.example.com c1
        msg_ready
        msg_catchup_finish {}
        msg_muc_join r1@muc.example.com me
        set peek [mam_iq_to r1@muc.example.com]
        $::_client muc SelfLeft r1@muc.example.com 1 {}
        msg_muc_join r1@muc.example.com me
        set before [msg_room_iq_count r1@muc.example.com 1]
        msg_mam_finish $peek [list [mam_result id p1 from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]] false
        set after [msg_room_iq_count r1@muc.example.com 1]
        msg_room_last_peek r1@muc.example.com [list [mam_result id p1 from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        list $before $after [mam_iq_rsm [msg_room_last_iq r1@muc.example.com 0] after]
    } -result {1 2 c1}

test message-room-drop-mid-walk-resumes-from-the-frontier \
    {a room walk cut by a drop after one stored page continues after that page's last id at the next join, its peek's rows notwithstanding; the complete end clears the frontier and the peek's hole} \
    {*}$msg_common -body {
        msg_room_with_cursor r1@muc.example.com c1
        msg_ready
        msg_catchup_finish {}
        msg_muc_join r1@muc.example.com me
        msg_room_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set peeked [msg_room_frontier r1@muc.example.com]
        set walk [msg_room_walk_iq r1@muc.example.com]
        set cursor1 [mam_iq_rsm $walk after]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [list \
            [mam_result id w1 queryid $qid from r1@muc.example.com/bob type groupchat body one stamp 2024-01-01T10:10:00Z] \
            [mam_result id w2 queryid $qid from r1@muc.example.com/bob type groupchat body two stamp 2024-01-01T10:20:00Z]] false
        set moved [msg_room_frontier r1@muc.example.com]
        $::_client conn fire_disconnect gone
        msg_ready
        msg_mam_finish [msg_last_account_iq] {} true
        msg_muc_join r1@muc.example.com me
        msg_room_last_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set walk2 [msg_room_last_iq r1@muc.example.com 0]
        set cursor2 [mam_iq_rsm $walk2 after]
        set qid [xsearch $walk2 query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk2 [list \
            [mam_result id p-new queryid $qid from r1@muc.example.com/bob type groupchat body new stamp 2024-01-01T11:00:00Z]] true
        list $cursor1 [dict get $peeked value] [dict get $moved value] $cursor2 \
            [msg_room_frontier r1@muc.example.com] \
            [llength [$::_client message messagestore hole list r1@muc.example.com?join]] \
            [lsort [lmap m [msg_store_latest r1@muc.example.com?join 10] {dict get $m content body}]]
    } -result {c1 c1 w2 w2 {} 0 {new old one two}}

test message-room-lost-burst-is-walked-from-below-it \
    {the commit of a burst with a room's message fails, a later one is stored, and the stream is not resumed: the room's walk starts after the row below the burst, and its complete end forgets the start} \
    {*}$msg_common -body {
        msg_room_with_cursor r1@muc.example.com c1
        msg_ready
        msg_catchup_finish {}
        msg_muc_join r1@muc.example.com me
        msg_room_peek r1@muc.example.com {} 1
        set mark {{} {lindex [$::_client message LostStart r1@muc.example.com?join] 1}}
        set live {{id body} {
            $::_client conn feed [j message -type groupchat -from r1@muc.example.com/bob -to user@example.com -id o-$id {
                j body -body $body
                j stanza-id -ns urn:xmpp:sid:0 -id $id -by r1@muc.example.com
            }]
        }}
        update
        set db [[$::_client store] db]
        apply $live l1 lost
        set ::refused 1
        $db commit_hook {expr {[incr ::refused -1] >= 0}}
        update
        $db commit_hook {}
        apply $live l2 later
        update
        set out [list [apply $mark]]
        $::_client conn fire_disconnect gone
        msg_ready
        msg_mam_finish [msg_last_account_iq] {} true
        msg_muc_join r1@muc.example.com me
        msg_room_last_peek r1@muc.example.com [list [mam_result id l2 from r1@muc.example.com/bob \
            type groupchat body later stamp 2024-01-01T11:00:00Z]]
        set walk [msg_room_last_iq r1@muc.example.com 0]
        lappend out [mam_iq_rsm $walk after] [apply $mark]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [list \
            [mam_result id l1 queryid $qid from r1@muc.example.com/bob type groupchat body lost stamp 2024-01-01T10:59:00Z] \
            [mam_result id l2 queryid $qid from r1@muc.example.com/bob type groupchat body later stamp 2024-01-01T11:00:00Z]] true
        lappend out [apply $mark] [lsort [lmap m [msg_store_latest r1@muc.example.com?join 10] {dict get $m content body}]]
    } -result {c1 c1 c1 {} {later lost old}}

# $subject: the room ends its history with its subject, or sends none.
foreach {what subject result} {is-over-with-the-subject 1 {1 0 0 0} is-asked-once-more-without-one 0 {1 5 1 0 0 0}} {
test message-room-lost-burst-without-an-archive-$what \
    {a room that keeps no archive, some of whose messages the store failed to keep: a join asks the room's history from before them until it has been in whole, one join more where nothing says so, and then from the newest row again} \
    {*}$msg_common -body [string map [list @SUBJECT@ $subject] {
        set room r5@muc.example.com
        set now [clock microseconds]
        foreach {id ago} {c1 7200 c2 600} {
            msg_store [list [msg_msg chat_jid $room?join from_jid $room/alice server_id $id \
                body $id timestamp [expr {$now - $ago * 1000000}]]]
        }
        $::_client muc KeepFeatures $room {muc_membersonly}
        mock_rename ::tacky_muc RoomInfoOf RoomInfoOf.real
        mock_proc ::tacky_muc RoomInfoOf {room} { dict replace [$self RoomInfoOf.real $room] fetched 1 archived 0 }
        set was [expr {$now - 7200 * 1000000}]
        $::_client message KeepLostStarts [dict create $room?join [list $room?join c1 $was $was 7]]
        msg_ready
        msg_catchup_finish {}
        set out {}
        foreach - [expr {@SUBJECT@ ? {1 2} : {1 2 3}}] {
            $::_client conn clear
            msg_muc_join $room me
            if {@SUBJECT@} {
                $::_client conn feed [j message -type groupchat -from $room/alice { j subject -body hi }]
            }
            set secs [xsearch [msg_join_presence $room] x -ns http://jabber.org/protocol/muc history -get @seconds]
            lappend out [expr {$secs >= 7200}] [llength [$::_client message LostStart $room?join]]
            $::_client muc SelfLeft $room 1 {}
        }
        mock_rename ::tacky_muc RoomInfoOf {}
        mock_rename ::tacky_muc RoomInfoOf.real RoomInfoOf
        set out
    }] -result $result
}

test message-room-restart-between-the-peek-and-its-walk-walks-from-the-cursor \
    {a room whose walk waited in line when the link dropped (the account's run in flight) walks from the stored cursor at the next join, not from the peek's rows it stored} \
    {*}$msg_common -body {
        msg_room_with_cursor r1@muc.example.com c1
        msg_ready
        msg_muc_join r1@muc.example.com me
        msg_room_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set queued [msg_room_walks]
        $::_client conn fire_disconnect gone
        msg_ready
        msg_mam_finish [msg_last_account_iq] {} true
        msg_muc_join r1@muc.example.com me
        msg_room_last_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set walk [msg_room_last_iq r1@muc.example.com 0]
        list $queued [expr {$walk ne ""}] [mam_iq_rsm $walk after]
    } -result {{} 1 c1}

# A stream that drops and resumes keeps the rooms: nothing joins again, so
# no <Joined> asks a room's archive anew. A room whose peek or walk the drop
# cut is asked again at the <Resumed>, from its frontier (the report of
# 2026-12-09: a link that froze every 20-60 s for eight minutes after a
# fresh bind, each resume walking the account again and no room).

test message-room-peek-cut-by-a-drop-is-asked-again-at-the-resume \
    {a room whose peek was unanswered when the link dropped is peeked again once the stream resumes, and walks from its stored cursor} \
    {*}$msg_common -body {
        tacky_runs_listen
        msg_room_with_cursor r1@muc.example.com c1
        msg_ready
        msg_catchup_finish {}
        msg_muc_join r1@muc.example.com me
        set asked [msg_room_iq_count r1@muc.example.com 1]
        $::_client conn fire_interrupted "connection reset"
        set down [list [msg_room_iq_count r1@muc.example.com 1] [tacky_run_open r1@muc.example.com?join]]
        msg_ready_resumed
        msg_mam_finish [msg_last_account_iq] {} true
        set again [msg_room_iq_count r1@muc.example.com 1]
        msg_room_last_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set walk [msg_room_last_iq r1@muc.example.com 0]
        list $asked $down $again [expr {$walk ne ""}] [mam_iq_rsm $walk after]
    } -result {1 {1 0} 2 1 c1}

test message-room-walk-in-line-cut-by-a-drop-walks-after-the-resume \
    {a room whose walk waited in line behind the account's when the link dropped is peeked again at the resume and walks from the stored cursor, not from the peek's rows} \
    {*}$msg_common -body {
        msg_room_with_cursor r1@muc.example.com c1
        msg_ready
        msg_muc_join r1@muc.example.com me
        msg_room_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set queued [msg_room_walks]
        $::_client conn fire_interrupted "connection reset"
        msg_ready_resumed
        msg_mam_finish [msg_last_account_iq] {} true
        set peeks [msg_room_iq_count r1@muc.example.com 1]
        msg_room_last_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set walk [msg_room_last_iq r1@muc.example.com 0]
        list $queued $peeks [expr {$walk ne ""}] [mam_iq_rsm $walk after]
    } -result {{} 2 1 c1}

test message-room-walks-in-line-behind-two-cut-by-a-drop-walk-after-the-resume \
    {three rooms, two walking and one in line when the link drops: once the stream resumes the two walk again and, as each ends, the one in line walks} \
    {*}$msg_common -body {
        foreach n {1 2 3} { msg_room_with_cursor r$n@muc.example.com c$n }
        msg_ready
        foreach n {1 2 3} min {30 20 10} { msg_room_join_peeked r$n@muc.example.com $min }
        msg_catchup_finish {}
        set walking [msg_room_walks]
        $::_client conn fire_interrupted "connection reset"
        $::_client conn clear
        msg_ready_resumed
        msg_mam_finish [msg_last_account_iq] {} true
        foreach n {1 2 3} min {30 20 10} {
            msg_room_last_peek r$n@muc.example.com [list [mam_result id p-r$n@muc.example.com \
                from r$n@muc.example.com/bob type groupchat body new stamp [msg_min_stamp $min]]]
        }
        set again [msg_room_walks]
        foreach n {1 2} {
            set iq [msg_room_last_iq r$n@muc.example.com 0]
            if {$iq ne ""} { msg_mam_finish $iq {} true }
        }
        list $walking $again [msg_room_walks]
    } -result {{r1 r2} {r1 r2} {r1 r2 r3}}

test message-room-walk-cut-mid-way-by-a-drop-goes-on-after-the-resume \
    {a room walk cut by a drop after one stored page goes on after that page's last id once the stream resumes, and its complete end leaves no frontier and no hole} \
    {*}$msg_common -body {
        msg_room_with_cursor r1@muc.example.com c1
        msg_ready
        msg_catchup_finish {}
        msg_muc_join r1@muc.example.com me
        msg_room_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set walk [msg_room_walk_iq r1@muc.example.com]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [list \
            [mam_result id w1 queryid $qid from r1@muc.example.com/bob type groupchat body one stamp 2024-01-01T10:10:00Z] \
            [mam_result id w2 queryid $qid from r1@muc.example.com/bob type groupchat body two stamp 2024-01-01T10:20:00Z]] false
        $::_client conn fire_interrupted "connection reset"
        msg_ready_resumed
        msg_mam_finish [msg_last_account_iq] {} true
        msg_room_last_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set walk2 [msg_room_last_iq r1@muc.example.com 0]
        set cursor2 [mam_iq_rsm $walk2 after]
        set qid [xsearch $walk2 query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk2 [list \
            [mam_result id w3 queryid $qid from r1@muc.example.com/bob type groupchat body three stamp 2024-01-01T10:30:00Z] \
            [mam_result id p-new queryid $qid from r1@muc.example.com/bob type groupchat body new stamp 2024-01-01T11:00:00Z]] true
        list $cursor2 [msg_room_frontier r1@muc.example.com] \
            [llength [$::_client message messagestore hole list r1@muc.example.com?join]] \
            [lsort [lmap m [msg_store_latest r1@muc.example.com?join 10] {dict get $m content body}]]
    } -result {w2 {} 0 {new old one three two}}

test message-room-left-while-down-is-not-asked-at-the-resume \
    {a room whose sync a drop cut and which we are no longer in at the resume is not asked for its archive} \
    {*}$msg_common -body {
        msg_room_with_cursor r1@muc.example.com c1
        msg_ready
        msg_catchup_finish {}
        msg_muc_join r1@muc.example.com me
        $::_client conn fire_interrupted "connection reset"
        $::_client muc SelfLeft r1@muc.example.com 0 {}
        msg_ready_resumed
        msg_mam_finish [msg_last_account_iq] {} true
        msg_room_iq_count r1@muc.example.com 1
    } -result 1

test message-room-walk-frontier-unknown-to-the-archive-starts-from-the-archive-start \
    {item-not-found on the id a room's walk continues after falls back to the archive's start, as the account's walk does} \
    {*}$msg_common -body {
        tacky_runs_listen
        msg_room_with_cursor r1@muc.example.com c1
        msg_ready
        msg_catchup_finish {}
        msg_muc_join r1@muc.example.com me
        msg_room_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set walk [msg_room_walk_iq r1@muc.example.com]
        msg_mam_fail $walk item-not-found
        set again [msg_last_mam_iq]
        list [xsearch $again -get @to] [mam_iq_has_rsm $again after] \
            [expr {[mam_iq_field $again start] ne ""}] \
            [tacky_run_open r1@muc.example.com?join]
    } -result {r1@muc.example.com 0 0 1}

# A room's newest row moderated (XEP-0425) or retracted: the archive
# dropped it, and answers item-not-found to the walk after it. From the
# archive's start the walk read the whole room (8,780 rows, the user's
# team@, 2026-11-06); the row stored before it is one the archive still
# knows, and the walk reads on from there (ProbeIds); a row stamped within
# ProbeMarginUs of it is passed over, as one the archive may hold after it.
test message-room-walk-anchor-moderated-walks-after-the-row-before \
    {item-not-found on a room's newest stored id walks after the newest stored row half an hour or more below it, not from the archive's start} \
    {*}$msg_common -body {
        tacky_runs_listen
        set t0 [expr {[clock scan 2024-01-01T10:00:00Z -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC] * 1000000}]
        msg_store [list \
            [msg_msg chat_jid r1@muc.example.com?join from_jid r1@muc.example.com/alice \
                server_id c0 body older timestamp [expr {$t0 - 3600000000}]] \
            [msg_msg chat_jid r1@muc.example.com?join from_jid r1@muc.example.com/alice \
                server_id c-1 body near timestamp [expr {$t0 - 60000000}]] \
            [msg_msg chat_jid r1@muc.example.com?join from_jid r1@muc.example.com/alice \
                server_id c1 body moderated timestamp $t0]]
        msg_ready
        msg_catchup_finish {}
        msg_muc_join r1@muc.example.com me
        msg_room_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set walk [msg_room_walk_iq r1@muc.example.com]
        set first [mam_iq_rsm $walk after]
        msg_mam_fail $walk item-not-found
        set again [msg_last_mam_iq]
        set qid [xsearch $again query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $again [list [mam_result id p-new queryid $qid from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]] true
        list $first [xsearch $again -get @to] [mam_iq_rsm $again after] \
            [expr {[mam_iq_field $again start] ne ""}] \
            [tacky_run_open r1@muc.example.com?join] \
            [llength [$::_client message messagestore hole list r1@muc.example.com?join]]
    } -result {c1 r1@muc.example.com c0 0 0 0}

test message-room-walk-anchor-and-the-rows-before-unknown-starts-from-the-archive-start \
    {when the archive knows none of a room's stored ids, the walk tries each in turn, then reads from the archive's start} \
    {*}$msg_common -body {
        set t0 [expr {[clock scan 2024-01-01T10:00:00Z -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC] * 1000000}]
        msg_store [list \
            [msg_msg chat_jid r1@muc.example.com?join from_jid r1@muc.example.com/alice \
                server_id c0 body older timestamp [expr {$t0 - 3600000000}]] \
            [msg_msg chat_jid r1@muc.example.com?join from_jid r1@muc.example.com/alice \
                server_id c1 body newest timestamp $t0]]
        msg_ready
        msg_catchup_finish {}
        msg_muc_join r1@muc.example.com me
        msg_room_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set asked {}
        msg_mam_fail [msg_room_walk_iq r1@muc.example.com] item-not-found
        lappend asked [mam_iq_rsm [msg_last_mam_iq] after]
        msg_mam_fail [msg_last_mam_iq] item-not-found
        set again [msg_last_mam_iq]
        list $asked [mam_iq_has_rsm $again after] [expr {[mam_iq_field $again start] ne ""}]
    } -result {c0 0 0}

test message-catchup-anchor-gone-walks-after-the-stored-row-before \
    {item-not-found on the account's anchor walks after the chat's stored row before it, sweeping from that row} \
    {*}$msg_common -body {
        tacky_runs_listen
        set t1 [ParseTimestamp 2024-01-01T09:00:00Z]
        msg_store [list \
            [msg_msg timestamp [expr {$t1 - 3600000000}] chat_jid alice@example.com \
                server_id s0 body before] \
            [msg_msg timestamp $t1 chat_jid alice@example.com server_id gone body anchor]]
        msg_ready
        msg_peek_empty
        set walk [msg_last_mam_iq]
        set first [mam_iq_rsm $walk after]
        msg_mam_fail $walk item-not-found
        set again [msg_last_mam_iq]
        set qid [xsearch $again query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $again [list \
            [mam_result id n1 queryid $qid from alice@example.com/phone \
                to user@test.example.com body one stamp 2024-01-01T09:30:00Z]] true
        # The walk starts after s0, the newest row ReorderMarginUs below the
        # anchor (StartWalk); refused, the anchor is tried next.
        list $first [mam_iq_rsm $again after] [mam_iq_field $again start] \
            [tacky_run_open ""] \
            [expr {[msg_row {body one}] ne ""}]
    } -result {s0 gone {} 0 1}

# The probes are read before the peek stores anything: a server whose clock
# is behind ours stamps the peek's rows below the anchor's stamp, and a walk
# after one of them would skip the rows between the anchor and it.
test message-catchup-anchor-gone-skips-the-peeks-rows \
    {the stored ids the walk tries when the anchor is gone are the ones stored before the run, not the peek's rows stamped below the anchor} \
    {*}$msg_common -body {
        set t1 [ParseTimestamp 2024-01-01T09:00:00Z]
        msg_store [list \
            [msg_msg timestamp [expr {$t1 - 3600000000}] chat_jid alice@example.com \
                server_id s0 body before] \
            [msg_msg timestamp $t1 chat_jid alice@example.com server_id gone body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [list \
            [mam_result id p1 queryid $qid from alice@example.com/phone \
                to user@test.example.com body peeked stamp 2024-01-01T08:58:00Z]] false
        # After s0 (ReorderMarginUs below the anchor) refused, the anchor
        # (gone), then the probes: never the peek's p1.
        msg_mam_fail [msg_last_mam_iq] item-not-found
        set second [mam_iq_rsm [msg_last_mam_iq] after]
        msg_mam_fail [msg_last_mam_iq] item-not-found
        list $second [mam_iq_rsm [msg_last_mam_iq] after]
    } -result {gone s0}

test message-probe-ids-ten-then-a-widening-step-then-the-oldest \
    {the ids tried below a refused one: the ten newest one by one, then a minute, four, sixteen ... below, the chat's oldest last, twenty at most; a retracted row is never one} \
    {*}$msg_common -body {
        # A row a minute, 3000 minutes of them.
        set rows {}
        for {set i 1} {$i <= 3000} {incr i} {
            lappend rows [msg_msg chat_jid r@muc.example.com?join from_jid r@muc.example.com/a \
                server_id i$i body b$i timestamp [expr {$i * 60000000}]]
        }
        msg_store $rows
        $::_client message messagestore applyRetractAt r@muc.example.com?join [expr {2999 * 60000000}]
        set ids [lmap {sid ts} [$::_client message ProbeIds r@muc.example.com?join 3000500000000] {set sid}]
        list [llength $ids] [lrange $ids 0 9] [lrange $ids 10 end]
    } -result {17 {i3000 i2998 i2997 i2996 i2995 i2994 i2993 i2992 i2991 i2990} {i2988 i2983 i2966 i2901 i2644 i1619 i1}}

test message-room-left-forgets-the-walk-frontier \
    {a voluntary leave forgets the room's walk frontier, a kick keeps it for the rejoin} \
    {*}$msg_common -body {
        msg_room_with_cursor r1@muc.example.com c1
        msg_ready
        msg_muc_join r1@muc.example.com me
        msg_room_peek r1@muc.example.com [list [mam_result id p-new from r1@muc.example.com/bob \
            type groupchat body new stamp 2024-01-01T11:00:00Z]]
        set before [expr {[msg_room_frontier r1@muc.example.com] ne ""}]
        $::_client emit muc <Left> -jid r1@muc.example.com -involuntary 1
        set kicked [expr {[msg_room_frontier r1@muc.example.com] ne ""}]
        $::_client emit muc <Left> -jid r1@muc.example.com
        list $before $kicked [msg_room_frontier r1@muc.example.com]
    } -result {1 1 {}}

test message-catchup-walk-row-under-a-peek-row-at-the-same-stamp \
    {two archived rows at one microsecond, the newer stored first by the peek's page and the older brought by the walk: the older is stored below it and the chat reads in the archive's order} \
    {*}$msg_common -body {
        tacky_runs_listen
        msg_store [list [msg_msg timestamp [ParseTimestamp 2024-01-01T09:00:00Z] chat_jid alice@example.com server_id s0 body anchor]]
        msg_ready
        set peek [msg_last_mam_iq]
        set qid [xsearch $peek query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $peek [msg_peek_rows $qid {
            {s2 alice@example.com 2024-01-01T11:05:00Z newer}}] false
        set walk [msg_last_mam_iq]
        set qid [xsearch $walk query -ns urn:xmpp:mam:2 -get @queryid]
        msg_mam_finish $walk [msg_peek_rows $qid {
            {s1 alice@example.com 2024-01-01T11:05:00Z older}
            {s2 alice@example.com 2024-01-01T11:05:00Z newer}}] true
        set rows [msg_store_latest alice@example.com 10]
        set t [ParseTimestamp 2024-01-01T11:05:00Z]
        # The older row goes under the peek's row, a millisecond under it
        # with nothing stored nearer below (messagestore BelowRunUs: room
        # for others of the stamp, oldest first); the peek's `older` hole
        # right below the peek's row is no row (the walk's page then
        # sweeps it).
        list [lmap m $rows {dict get $m content body}] \
            [lmap m $rows {expr {[dict get $m timestamp] - $t}}] \
            [lmap m $rows {dict get $m server_id}] [tacky_run_open ""] \
            [$::_client message messagestore hole list alice@example.com]
    } -result {{anchor older newer} {-7500000000 -1000 0} {s0 s1 s2} 0 {}}

# ---- an MDS fetch refused ----------------------------------------------------

# The MDS node's fetch answered with an error other than the three "no
# node" ones (a PEP that refuses the node: forbidden, or a server fault)
# leaves the read point to the catch-up's own message, as a timeout does.
foreach {mcase mcond mtype} {
    forbidden forbidden auth
    internal-server-error internal-server-error cancel
    control-item-not-found item-not-found cancel
} {
    test message-an-errored-mds-fetch-still-seeds-the-read-point-$mcase \
        "($mcase) the node's fetch answered $mcond: the newest message of ours in the catch-up is the read point" \
        {*}$msg_emit_common \
        -body [string map [list @COND@ $mcond @TYPE@ $mtype] {
            set id [msg_mds_ready]
            msg_mds_page
            $::_client conn feed [j iq -type error -id $id {
                j error -type @TYPE@ { j @COND@ -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            list [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] \
                [$::_client message messagestore unreadCount alice@example.com]
        }] -result {1704067210000000 1}
}

test message-a-timed-out-mds-fetch-leaves-the-read-point-to-our-row \
    {the node's fetch not answered in time (the iq module's remote-server-timeout): the newest message of ours in the catch-up is the read point} \
    {*}$msg_emit_common \
    -body {
        set id [msg_mds_ready]
        msg_mds_page
        $::_client conn feed [j iq -type error -id $id {
            j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp] \
            [$::_client message messagestore unreadCount alice@example.com]
    } -result {1704067210000000 1}
