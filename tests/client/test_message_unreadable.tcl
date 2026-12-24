# Unit tests for the OMEMO messages this device cannot read (message.tcl,
# "OMEMO messages this device cannot read"; messagestore absorbUnreadable):
# one run row per chat per day instead of a placeholder each, a live one
# shown as itself, and neither ever a preview, unread or notified.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com

set unr_common [tacky_env -mock conn -account $acc -extra-setup {
    [$::_client cget -owner] setting set -key notify_delay_ms -value 0
    set ::_events {}
    foreach ev {<New> <Edited> <Removed>} {
        tacky listen message $ev [list apply {{name ev} {
            set m [dict getdef $ev -message ""]
            lappend ::_events [list $name [dict get $ev -jid] \
                [expr {$m eq "" ? [dict get $ev -timestamp] : [dict get $m timestamp]}] \
                [expr {$m eq "" ? "" : [dict getdef $m unreadable ""]}]]
        }} $ev]
    }
    set ::_alerts {}
    tacky listen notify <Notify> {apply {{ev} { lappend ::_alerts [dict get $ev -jid] }}}
    set ::_notes {}
    tacky listen notify <Notify> {apply {{ev} { lappend ::_notes [dict remove $ev -acc] }}}
    # decryptForwarded stands in for the ratchet: an <encrypted/> whose
    # payload names a reason comes back as omemo.tcl marks it, and each
    # call is counted (the side effects a real one has: heals, heartbeats).
    set ::_decrypts 0
    set ::_skips {}
    mock_rename ::tacky_omemo decryptForwarded decryptForwarded.real
    mock_proc ::tacky_omemo decryptForwarded {msgNode {ts ""} {skip 0}} {
        set enc [lindex [xsearch $msgNode encrypted] 0]
        if {$enc eq ""} { return $msgNode }
        incr ::_decrypts
        lappend ::_skips $skip
        set reason [xsearch $enc payload -get body]
        if {$reason eq "plain"} {
            return [$self SynthesisePlain $msgNode "readable" "" legacy]
        }
        return [$self SynthesisePlain $msgNode \
            [dict get $::xmpp::client::omemo::DECRYPT_FAILED $reason] "" legacy {} $reason]
    }
} -extra-cleanup {
    mock_rename ::tacky_omemo decryptForwarded {}
    mock_rename ::tacky_omemo decryptForwarded.real decryptForwarded
}]

# An archived OMEMO message from $from: $reason is not_for_us, crypto, or
# plain (one the stand-in reads).
# Two "seconds ago" offsets, the first older, that fall on one local day
# whatever the hour: an unreadable run is a chat's day (messagestore
# absorbUnreadable, the process's own time zone), and two hours ago and one
# hour ago are yesterday and today in the first two hours after midnight.
proc unr_same_day_ago {} {
    set now [clock seconds]
    set into [expr {$now - [clock scan [clock format $now -format %Y-%m-%d] -format %Y-%m-%d]}]
    if {$into >= 7200 + 60} { return {7200 3600} }
    # Early in the day: late yesterday, both of them.
    return [list [expr {$into + 3600}] [expr {$into + 1800}]]
}

proc unr_archived {id stamp reason {from alice@example.com/phone}} {
    mam_result_with $id $stamp [j message -type chat -from $from -to $::acc -id o-$id {
        j encrypted -ns eu.siacs.conversations.axolotl {
            j header -sid 4242 { j key -rid 1 -body AAAA }
            j payload -body $reason
        }
        j body -body "I sent you an OMEMO encrypted message"
    }]
}

proc mam_result_with {id stamp msgNode} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j #as-is $msgNode
        }
    }
}

# The archive's answer to the MAM query $iq: $results, then its <fin/>.
proc unr_mam_finish {iq results {complete true}} {
    set iqId [dict get $iq attrs id]
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    foreach rn $results {
        dict set rn attrs queryid $qid
        $::_client mam onResultMessage [j message -from $::acc { j #as-is $rn }]
    }
    set first [expr {[llength $results] ? [xsearch [lindex $results 0] -get @id] : ""}]
    set last [expr {[llength $results] ? [xsearch [lindex $results end] -get @id] : ""}]
    $::_client iq feed [j iq -type result -id $iqId {
        j fin -ns urn:xmpp:mam:2 -complete $complete {
            j set -ns http://jabber.org/protocol/rsm {
                if {$first ne ""} { j first -body $first; j last -body $last }
            }
        }
    }]
}

proc unr_last_mam_iq {} {
    set found ""
    foreach stanza [$::_client conn get_written] {
        if {[xsearch $stanza query -ns urn:xmpp:mam:2] ne ""} { set found $stanza }
    }
    return $found
}

# A catch-up run on the wire whose walk brings $results (helpers.tcl).
proc unr_catchup {results} {
    tacky_catchup_run [dict create messages $results complete 1]
}

# A live message omemo.tcl could not open, as it hands it on: the
# placeholder marked omemo_unreadable (SynthesisePlain).
proc unr_live {id reason {from alice@example.com/phone}} {
    set node [j message -type chat -from $from -to $::acc -id $id {
        j stanza-id -ns urn:xmpp:sid:0 -id s-$id -by $::acc
        j body -body [dict get $::xmpp::client::omemo::DECRYPT_FAILED $reason]
    }]
    dict set node decrypted 1
    dict set node sender_fp ""
    dict set node omemo_unreadable $reason
    $::_client conn feed $node
}

proc unr_live_plain {id body {from alice@example.com/phone}} {
    $::_client conn feed [j message -type chat -from $from -to $::acc -id $id {
        j stanza-id -ns urn:xmpp:sid:0 -id s-$id -by $::acc
        j body -body $body
    }]
}

proc unr_rows {jid} {
    dict get [$::_client message messagestore get latest $jid 100] messages
}

# {count not_for_us crypto} of each run row of $jid, oldest first.
proc unr_runs {jid} {
    set out {}
    foreach m [unr_rows $jid] {
        if {[dict getdef $m unreadable ""] ne "run"} continue
        set c [dict get $m content]
        lappend out [list [dict get $c count] [dict get $c not_for_us] [dict get $c crypto]]
    }
    return $out
}

proc unr_us {iso} { ParseTimestamp $iso }

# An archive stamp $ago seconds back, inside the first walk's 30 days (on
# the same day as the other one in a test, unless run just after midnight).
proc msg_iso {ago} {
    clock format [expr {[clock seconds] - $ago}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC
}

test message-unreadable-catchup-one-run-per-day \
    {a catch-up's unreadable messages of one day become one run row, counted by reason, beside what it reads} \
    {*}$unr_common -body {
        unr_catchup [list \
            [unr_archived a1 2024-01-01T10:00:00Z not_for_us] \
            [unr_archived a2 2024-01-01T10:01:00Z crypto] \
            [unr_archived a3 2024-01-01T10:02:00Z plain] \
            [unr_archived a4 2024-01-01T10:03:00Z not_for_us]]
        set rows [unr_rows alice@example.com]
        set run [lindex $rows end]
        set c [dict get $run content]
        list [llength $rows] [dict get [lindex $rows 0] content body] \
            [dict get $run unreadable] [dict get $c type] \
            [dict get $c count] [dict get $c not_for_us] [dict get $c crypto] \
            [expr {[dict get $c first_ts] == [unr_us 2024-01-01T10:00:00Z]}] \
            [expr {[dict get $c last_ts] == [unr_us 2024-01-01T10:03:00Z]}] \
            [expr {[dict get $run timestamp] == [dict get $c last_ts]}] \
            [dict get $run is_outgoing] [dict get $run from_jid] [dict get $c body]
    } -result {2 readable run unreadable 3 2 1 1 1 1 0 {} {3 encrypted messages cannot be read on this device}}

test message-unreadable-days-apart-two-runs \
    {unreadable messages of two days are two runs} \
    {*}$unr_common -body {
        unr_catchup [list \
            [unr_archived a1 2024-01-01T11:00:00Z not_for_us] \
            [unr_archived a2 2024-01-01T12:00:00Z not_for_us] \
            [unr_archived b1 2024-01-02T11:00:00Z crypto]]
        unr_runs alice@example.com
    } -result {{2 2 0} {1 0 1}}

test message-unreadable-rewalk-counts-nothing-twice \
    {the same archive page walked again counts nothing twice and opens nothing again} \
    {*}$unr_common -body {
        set page [list \
            [unr_archived a1 2024-01-01T10:00:00Z not_for_us] \
            [unr_archived a2 2024-01-01T10:01:00Z crypto]]
        unr_catchup $page
        set first $::_decrypts
        unr_catchup $page
        list $first $::_decrypts [unr_runs alice@example.com]
    } -result {2 2 {{2 1 1}}}

test message-unreadable-catchup-runs-are-told-once-a-page \
    {a catch-up page tells its run once: <New> when made, then <Edited>, never pinging the catch-up count} \
    {*}$unr_common -body {
        unr_catchup [list \
            [unr_archived a1 2024-01-01T10:00:00Z not_for_us] \
            [unr_archived a2 2024-01-01T10:01:00Z not_for_us]]
        set made $::_events
        set ::_events {}
        # An older one the same day: the run grows where it is.
        unr_catchup [list [unr_archived a0 2024-01-01T09:00:00Z crypto]]
        list [lmap e $made {lrange $e 0 1}] [lmap e $::_events {lindex $e 0}] $::_alerts
    } -result {{{<New> alice@example.com}} <Edited> {}}

test message-unreadable-run-moves-to-its-newest \
    {a newer unreadable message moves the run to its stamp: <Removed>, then <New>} \
    {*}$unr_common -body {
        unr_catchup [list [unr_archived a1 2024-01-01T10:00:00Z not_for_us]]
        set before [dict get [lindex [unr_rows alice@example.com] end] timestamp]
        set ::_events {}
        unr_catchup [list [unr_archived a2 2024-01-01T13:00:00Z not_for_us]]
        set after [dict get [lindex [unr_rows alice@example.com] end] timestamp]
        list [expr {$after == [unr_us 2024-01-01T13:00:00Z]}] \
            [lmap e $::_events {list [lindex $e 0] [expr {[lindex $e 2] == $before}]}] \
            [llength [unr_rows alice@example.com]]
    } -result {1 {{<Removed> 1} {<New> 0}} 1}

test message-unreadable-first-walk-records-the-run \
    {a new account's first walk counts what it cannot read in a run rather than dropping it, asking for no repair} \
    {*}$unr_common -body {
        $::_client conn configure -bound-jid $::acc/res
        $::_client conn fire_ready 0
        lassign [unr_same_day_ago] older newer
        unr_mam_finish [unr_last_mam_iq] [list \
            [unr_archived f1 [msg_iso $older] not_for_us] \
            [unr_archived f2 [msg_iso $newer] crypto]]
        list [lsort -unique $::_skips] [unr_runs alice@example.com]
    } -result {1 {{2 1 1}}}

test message-unreadable-backfill-joins-and-returns-the-run \
    {a page paged back counts what it cannot read in the run, and the history answer carries the run} \
    {*}$unr_common -body {
        $::_client message messagestore store [list [dict create timestamp [unr_us 2024-01-01T12:00:00Z] \
            chat_jid alice@example.com from_jid alice@example.com body newer server_id s9]]
        $::_client message messagestore hole add alice@example.com older [unr_us 2024-01-01T12:00:00Z]
        set ::_page {}
        tacky message history -acc $::acc -chat alice@example.com \
            -before [unr_us 2024-01-01T12:00:00Z] -limit 50 \
            -command [list apply {{r} { set ::_page $r }}]
        unr_mam_finish [unr_last_mam_iq] [list \
            [unr_archived p1 2024-01-01T10:00:00Z not_for_us] \
            [unr_archived p2 2024-01-01T10:30:00Z crypto] \
            [unr_archived p3 2024-01-01T11:00:00Z plain]]
        list [lmap m $::_page {expr {[dict getdef $m unreadable ""] eq "run"
                ? "run:[dict get $m content count]" : [dict get $m content body]}}] \
            [unr_runs alice@example.com]
    } -result {{run:2 readable} {{2 1 1}}}

# Where the rows under the empty chat JID came from (PR #70's store: an
# unreadable run and a hole with no chat): `message history` asked with no
# chat. The archive was asked with no `with`, so it answered with the
# account's whole archive, and the page was filed under "": the readable
# message, the unreadable one's run, and the hole at the page's far edge.
# Refused since 1.3.0-rc11; before, this test's page went in.
test message-unreadable-history-of-no-chat-files-nothing \
    {message history with an empty chat is refused, asks no archive and files no row under the empty chat JID (a run, a message or a hole)} \
    {*}$unr_common -body {
        set before [unr_last_mam_iq]
        set code [catch {$::_client message history -chat "" -limit 50 \
            -command [list apply {{r} {}}]} err opts]
        set iq [unr_last_mam_iq]
        set asked [expr {$iq ne "" && $iq ne $before}]
        if {$asked} {
            unr_mam_finish $iq [list \
                [unr_archived e1 2024-01-01T10:00:00Z not_for_us] \
                [unr_archived e2 2024-01-01T10:30:00Z plain]] false
        }
        set db [[$::_client store] db]
        set acct [$::_client account_id]
        list $code [dict getdef $opts -errorcode ""] $asked \
            [$db eval {SELECT kind || ':' || unreadable FROM chat_message
                WHERE account_id=$acct AND chat_jid='' ORDER BY timestamp}] \
            [$db eval {SELECT count(*) FROM chat_unreadable_msg
                WHERE account_id=$acct AND chat_jid=''}]
    } -result {1 {TACKY MESSAGE ARGS} 0 {} 0}

test message-unreadable-goto-remote-of-no-chat-is-refused \
    {message goto from the archive with an empty chat is refused and asks no archive} \
    {*}$unr_common -body {
        set before [unr_last_mam_iq]
        set code [catch {$::_client message goto -chat "" -date [unr_us 2024-01-01T10:00:00Z] \
            -source remote -command [list apply {{r} {}}]} err opts]
        list $code [dict getdef $opts -errorcode ""] [expr {[unr_last_mam_iq] ne $before}]
    } -result {1 {TACKY MESSAGE ARGS} 0}

test message-unreadable-no-run-without-a-chat \
    {messagestore counts no unreadable message in a run of no chat, and files no row there: absorbUnreadable and store refuse the empty chat JID, hole add places nothing} \
    {*}$unr_common -body {
        set ms [list $::_client message messagestore]
        set m [dict create timestamp [unr_us 2024-01-01T10:00:00Z] chat_jid "" \
            from_jid alice@example.com server_id x1 origin_id "" body hi]
        set a [catch {{*}$ms absorbUnreadable "" $m not_for_us} e1 o1]
        set b [catch {{*}$ms store [list $m]} e2 o2]
        {*}$ms hole add "" older [unr_us 2024-01-01T10:00:00Z]
        set db [[$::_client store] db]
        set acct [$::_client account_id]
        list $a [dict get $o1 -errorcode] $b [dict get $o2 -errorcode] \
            [$db eval {SELECT count(*) FROM chat_message WHERE account_id=$acct AND chat_jid=''}] \
            [$db eval {SELECT count(*) FROM chat_unreadable_msg WHERE account_id=$acct AND chat_jid=''}]
    } -result {1 {TACKY MESSAGESTORE NO_CHAT} 1 {TACKY MESSAGESTORE NO_CHAT} 0 0}

test message-unreadable-live-single-stays-a-placeholder \
    {one unreadable message arriving live is its placeholder row, the chat's preview, unread and notified} \
    {*}$unr_common -body {
        unr_live_plain m1 "hello"
        set ::_alerts {}
        unr_live m2 not_for_us
        set rows [unr_rows alice@example.com]
        set p [lindex $rows end]
        list [llength $rows] [dict get $p unreadable] [dict get $p from_jid] \
            [string match {*not encrypted for this device*} [dict get $p content body]] \
            [lmap e $::_events {list [lindex $e 0] [lindex $e 3]}] \
            [dict get [$::_client message messagestore lastMessage alice@example.com] unreadable] \
            [$::_client message messagestore unreadCount alice@example.com] $::_alerts
    } -result {2 not_for_us alice@example.com 1 {{<New> {}} {<New> not_for_us}} not_for_us 2 alice@example.com}

test message-unreadable-live-run-collapses \
    {a second live unreadable message from the same sender folds the placeholder and itself into the day's run} \
    {*}$unr_common -body {
        unr_live m1 not_for_us
        set placeholder [dict get [lindex [unr_rows alice@example.com] end] timestamp]
        set ::_events {}
        unr_live m2 crypto
        set folded $::_events
        set ::_events {}
        unr_live m3 not_for_us
        list [lmap e $folded {list [lindex $e 0] [lindex $e 3] [expr {[lindex $e 2] == $placeholder}]}] \
            [lmap e $::_events {lindex $e 0}] \
            [unr_runs alice@example.com] [llength [unr_rows alice@example.com]] \
            [$::_client message messagestore unreadCount alice@example.com] \
            [dict get [$::_client message messagestore lastMessage alice@example.com] unreadable] $::_alerts
    } -result {{{<Removed> {} 1} {<New> run 0}} {<Removed> <New>} {{3 2 1}} 1 3 run alice@example.com}

test message-unreadable-live-after-readable-is-a-placeholder \
    {a readable message in between: the next live unreadable one is a placeholder again} \
    {*}$unr_common -body {
        unr_live m1 not_for_us
        unr_live m2 not_for_us
        unr_live_plain m3 "readable now"
        unr_live m4 not_for_us
        list [lmap m [unr_rows alice@example.com] {
            expr {[dict getdef $m unreadable ""] eq "" ? "msg" : [dict get $m unreadable]}
        }] [unr_runs alice@example.com]
    } -result {{run msg not_for_us} {{2 2 0}}}

test message-unreadable-live-duplicate-counts-once \
    {the archive's copy of a live message already counted is not counted again} \
    {*}$unr_common -body {
        unr_live m1 not_for_us
        unr_live m2 not_for_us
        set before $::_decrypts
        unr_catchup [list [unr_archived s-m2 2024-01-01T10:00:00Z not_for_us]]
        list [unr_runs alice@example.com] [expr {$::_decrypts - $before}]
    } -result {{{2 2 0}} 0}

test message-unreadable-preview-and-unread-skip-runs \
    {the chat list previews the newest readable message, and a run is never unread} \
    {*}$unr_common -body {
        unr_catchup [list \
            [unr_archived a1 2024-01-01T10:00:00Z plain] \
            [unr_archived a2 2024-01-01T10:01:00Z not_for_us] \
            [unr_archived a3 2024-01-01T10:02:00Z not_for_us]]
        set tail [dict get [$::_client message messagestore lastMessages] alice@example.com]
        list [dict get $tail content body] \
            [$::_client message messagestore unreadCount alice@example.com] \
            [expr {[dict get [$::_client message messagestore activity] alice@example.com] == [unr_us 2024-01-01T10:00:00Z]}] \
            [expr {[$::_client message max_timestamp -chat alice@example.com] == [unr_us 2024-01-01T10:02:00Z]}]
    } -result {readable 1 1 1}

test message-unreadable-catchup-walks-on-past-a-run \
    {the next catch-up continues after the newest message a run counts, not back over it} \
    {*}$unr_common -body {
        unr_catchup [list \
            [unr_archived a1 2024-01-01T10:00:00Z plain] \
            [unr_archived a2 2024-01-01T10:01:00Z not_for_us]]
        lrange [$::_client message CatchupAnchor] 0 2
    } -result [list alice@example.com a2 [ParseTimestamp 2024-01-01T10:01:00Z]]

test message-unreadable-clear-forgets-the-counts \
    {clearing a chat forgets what its runs counted, so the archive's copies count afresh} \
    {*}$unr_common -body {
        set page [list [unr_archived a1 2024-01-01T10:00:00Z not_for_us]]
        unr_catchup $page
        $::_client message messagestore clearChat alice@example.com
        unr_catchup $page
        unr_runs alice@example.com
    } -result {{1 1 0}}

test message-unreadable-heals-still-run \
    {each new unreadable message is still opened, for OMEMO's side effects, before it is counted} \
    {*}$unr_common -body {
        unr_catchup [list \
            [unr_archived a1 2024-01-01T10:00:00Z crypto] \
            [unr_archived a2 2024-01-01T10:01:00Z crypto] \
            [unr_archived a3 2024-01-01T10:02:00Z not_for_us]]
        list $::_decrypts [unr_runs alice@example.com]
    } -result {3 {{3 1 2}}}

test message-unreadable-a-changed-key-is-a-warning-of-its-own \
    {a message refused because its sender's key changed says `key_changed`, live and from a catch-up: a row of its own, unread, the preview and alerted for with the same word, while the others beside it go into the day's run; an ordinary row stored with the same words before says nothing} \
    {*}$unr_common -body {
        set changed [dict get $::xmpp::client::omemo::DECRYPT_FAILED untrusted]
        set out {}
        # Live, in a chat already told of an unreadable one.
        foreach {id reason} {m1 crypto m2 untrusted m3 crypto} {
            set node [$::_client omemo SynthesisePlain [j message -type chat -from alice@example.com/phone -to $::acc -id $id {
                j stanza-id -ns urn:xmpp:sid:0 -id s-$id -by $::acc
            }] [dict get $::xmpp::client::omemo::DECRYPT_FAILED $reason] "" legacy {} $reason]
            $::_client conn feed $node
        }
        lappend out [lmap m [unr_rows alice@example.com] { dict getdef $m unreadable "" }] \
            [lmap n $::_notes { dict getdef $n -unreadable "" }] \
            [$::_client message messagestore unreadCount alice@example.com]
        # From the archive, while this device was away.
        set ::_notes {}
        [$::_client cget -owner] setting set -key notify_floor -value 1
        lassign [unr_same_day_ago] a b
        unr_catchup [list [unr_archived a1 [msg_iso $a] crypto bob@example.com/x] \
            [unr_archived a2 [msg_iso $b] untrusted bob@example.com/x]]
        # The read points never come in here: judged without them.
        $::_client notify ReleaseHeld
        set m [lindex [unr_rows bob@example.com] end]
        lappend out [dict getdef $m unreadable ""] [dict getdef $m fail_reason ""] [expr {[dict get $m content body] eq $changed}] \
            [unr_runs bob@example.com] [$::_client message messagestore unreadCount bob@example.com] \
            [dict getdef [$::_client message messagestore lastMessage bob@example.com] unreadable ""] \
            [lmap n $::_notes { dict getdef $n -unreadable "" }]
        # As an older version stored it.
        $::_client message messagestore store [list [dict create timestamp [tacky::clock microseconds] \
            chat_jid carol@example.com from_jid carol@example.com body $changed encryption omemo server_id c1]]
        lappend out [dict exists [$::_client message messagestore lastMessage carol@example.com] unreadable]
    } -result {{crypto key_changed crypto} {crypto key_changed} 3 key_changed {} 1 {{1 0 1}} 1 key_changed key_changed 0}

test message-unreadable-run-row-carries-no-ids \
    {a run row has no ids, body or sender; what it counts is kept by id beside it} \
    {*}$unr_common -body {
        unr_catchup [list [unr_archived a1 2024-01-01T10:00:00Z not_for_us]]
        set db [[$::_client message messagestore cget -store] db]
        list [$db eval {SELECT server_id, own_id, origin_id, body FROM chat_message WHERE unreadable = 'run'}] \
            [$db eval {SELECT server_id, reason FROM chat_unreadable_msg}]
    } -result {{{} {} {} {}} {a1 not_for_us}}

test message-unreadable-offline-queue-joins-the-run \
    {what the server kept while we were away is history: even one unreadable message of it joins the day's run} \
    {*}$unr_common -body {
        $::_client conn configure -bound-jid $::acc/res
        $::_client conn fire_ready 0
        set node [j message -type chat -from alice@example.com/phone -to $::acc -id q1 {
            j stanza-id -ns urn:xmpp:sid:0 -id s-q1 -by $::acc
            j body -body [dict get $::xmpp::client::omemo::DECRYPT_FAILED not_for_us]
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_iso 3600]
        }]
        dict set node decrypted 1
        dict set node omemo_unreadable not_for_us
        $::_client conn feed $node
        list [unr_runs alice@example.com] [llength [unr_rows alice@example.com]]
    } -result {{{1 1 0}} 1}

# {count not_for_us crypto unknown_sender} of each run row of $jid.
proc unr_runs4 {jid} {
    set out {}
    foreach m [unr_rows $jid] {
        if {[dict getdef $m unreadable ""] ne "run"} continue
        set c [dict get $m content]
        lappend out [list [dict get $c count] [dict get $c not_for_us] [dict get $c crypto] \
            [dict getdef $c unknown_sender ""]]
    }
    return $out
}

test message-unreadable-unknown-sender-joins-the-run \
    {a message from a sender the room did not name is counted in the day's run as unknown_sender, beside not_for_us and crypto} \
    {*}$unr_common -body {
        unr_catchup [list \
            [unr_archived a1 2024-01-01T10:00:00Z unknown_sender] \
            [unr_archived a2 2024-01-01T10:01:00Z not_for_us] \
            [unr_archived a3 2024-01-01T10:02:00Z unknown_sender]]
        set db [[$::_client message messagestore cget -store] db]
        list [unr_runs4 alice@example.com] [llength [unr_rows alice@example.com]] \
            [dict get [lindex [unr_rows alice@example.com] end] content body] \
            [$db eval {SELECT reason FROM chat_unreadable_msg ORDER BY timestamp}]
    } -result {{{3 1 0 2}} 1 {3 encrypted messages cannot be read on this device} {unknown_sender not_for_us unknown_sender}}

test message-unreadable-unknown-sender-live-single-is-a-placeholder \
    {one unknown_sender message arriving live is its placeholder row, Message.unreadable unknown_sender, never the preview or unread} \
    {*}$unr_common -body {
        unr_live_plain m1 "hello"
        set ::_alerts {}
        unr_live m2 unknown_sender
        set p [lindex [unr_rows alice@example.com] end]
        list [dict get $p unreadable] \
            [string match {*did not say who sent it*} [dict get $p content body]] \
            [dict get [$::_client message messagestore lastMessage alice@example.com] content body] \
            [$::_client message messagestore unreadCount alice@example.com] $::_alerts
    } -result {unknown_sender 1 hello 1 {}}

test message-unreadable-unknown-sender-live-run-collapses \
    {a second live unreadable message from the same sender folds an unknown_sender placeholder and itself into the day's run} \
    {*}$unr_common -body {
        unr_live m1 unknown_sender
        unr_live m2 unknown_sender
        unr_live m3 crypto
        list [unr_runs4 alice@example.com] [llength [unr_rows alice@example.com]]
    } -result {{{3 0 1 2}} 1}

test message-unreadable-old-run-reads-unknown-sender-zero \
    {a run stored before unknown_sender was counted reads it as 0} \
    {*}$unr_common -body {
        unr_catchup [list [unr_archived a1 2024-01-01T10:00:00Z not_for_us]]
        set db [[$::_client message messagestore cget -store] db]
        set old [dict create first_ts 1 last_ts 1 not_for_us 1 crypto 0 last_from alice@example.com]
        $db eval {UPDATE chat_message SET unreadable_run=$old WHERE unreadable='run'}
        unr_runs4 alice@example.com
    } -result {{1 1 0 0}}

# The chat list's row for $jid (`chatlist get`), or "" when it has none.
proc unr_row {jid} {
    foreach e [$::_client chatlist get] {
        if {[dict get $e jid] eq $jid} { return $e }
    }
    return ""
}

# jid -> last_activity of each chatlist <Item> told since the listener went on.
proc unr_listen_items {} {
    set ::_items {}
    tacky listen chatlist <Item> {apply {{ev} {
        dict set ::_items [dict get $ev -jid] [dict get $ev -item last_activity]
    }}}
}

test message-unreadable-only-chat-is-listed-after-catchup \
    {a chat whose every message is unreadable is in the chat list, a stranger's as a contact's, stamped by its newest message with no preview, and told as it lands (anotherim-js #26)} \
    {*}$unr_common -body {
        $::_client roster StoreItem [j item -jid carol@example.com -subscription both]
        unr_listen_items
        unr_catchup [list \
            [unr_archived a1 2024-01-01T10:00:00Z not_for_us] \
            [unr_archived a2 2024-01-01T10:01:00Z crypto] \
            [unr_archived c1 2024-01-01T11:00:00Z not_for_us carol@example.com/pc]]
        set alice [unr_row alice@example.com]
        set carol [unr_row carol@example.com]
        list [dict get $alice source] \
            [expr {[dict get $alice last_activity] == [unr_us 2024-01-01T10:01:00Z]}] \
            [dict exists $alice last_message] [dict get $alice unread] \
            [dict get $carol source] \
            [expr {[dict get $carol last_activity] == [unr_us 2024-01-01T11:00:00Z]}] \
            [dict exists $carol last_message] \
            [expr {[dict getdef $::_items alice@example.com 0] == [unr_us 2024-01-01T10:01:00Z]}] \
            [expr {[dict getdef $::_items carol@example.com 0] == [unr_us 2024-01-01T11:00:00Z]}]
    } -result {free 1 0 0 roster 1 0 1 1}

test message-unreadable-only-chat-is-listed-after-opening \
    {opening a contact's chat whose archive holds only unreadable messages puts it in the chat list (anotherim-js #26)} \
    {*}$unr_common -body {
        $::_client roster StoreItem [j item -jid alice@example.com -subscription both]
        set before [dict get [unr_row alice@example.com] last_activity]
        unr_listen_items
        tacky message history -acc $::acc -chat alice@example.com -limit 50 \
            -command [list apply {{r} { set ::_page $r }}]
        unr_mam_finish [unr_last_mam_iq] [list \
            [unr_archived p1 2024-01-01T10:00:00Z not_for_us] \
            [unr_archived p2 2024-01-01T10:30:00Z crypto]]
        update idletasks
        list $before \
            [expr {[dict get [unr_row alice@example.com] last_activity] == [unr_us 2024-01-01T10:30:00Z]}] \
            [expr {[dict getdef $::_items alice@example.com 0] == [unr_us 2024-01-01T10:30:00Z]}]
    } -result {0 1 1}

test message-unreadable-live-placeholder-only-chat-is-listed \
    {a chat whose one message is a live unreadable placeholder is listed, stamped and previewed by it} \
    {*}$unr_common -body {
        unr_live m1 not_for_us
        update idletasks
        set row [unr_row alice@example.com]
        list [expr {[dict get $row last_activity] > 0}] [dict get $row last_message unreadable]
    } -result {1 not_for_us}

# ---- the live ones count and alert, in 1:1 chats alone (anotherim-js #271) ----

# What the chat list and own_read say of $jid: {unread preview}, the
# preview `readable`, `-` for none, or the unreadable row's kind; the one
# entry's and the whole list's must agree.
proc unr_state {{jid alice@example.com}} {
    update
    set one [$::_client chatlist EntryFor $jid]
    set out {}
    foreach e [list $one [unr_row $jid]] {
        if {$e eq ""} { lappend out {0 -}; continue }
        lappend out [list [dict get $e unread] [expr {[dict exists $e last_message]
            ? [dict getdef [dict get $e last_message] unreadable readable] : "-"}]]
    }
    if {[lindex $out 0] ne [lindex $out 1]} { return [list differ {*}$out] }
    lindex $out 0
}
proc unr_read {{jid alice@example.com}} {
    set id [dict get [lindex [unr_rows $jid] end] id]
    tacky message mark_own_read -acc $::acc -chat $jid -id $id
    update
}
proc unr_told {} { lmap n $::_notes { list [dict get $n -unread] [dict getdef $n -unreadable ""] } }

test message-unreadable-live-ones-count-and-alert-once-a-chat \
    {live unreadable messages of a contact are each unread, the newest the preview, with one alert until the chat is read; the next one after that alerts again} \
    {*}$unr_common -body {
        unr_live m1 not_for_us
        set out [list [unr_state] [unr_told]]
        unr_live m2 crypto
        unr_live m3 not_for_us
        lappend out [unr_state] [unr_told]
        unr_read
        lappend out [unr_state]
        unr_live m4 crypto
        lappend out [unr_state] [unr_told]
        set n [lindex $::_notes end]
        lappend out [dict get $n -server_id] [expr {[dict get $n -timestamp]
            == [dict get [lindex [unr_rows alice@example.com] end] timestamp]}] \
            [expr {[dict get [$::_client message messagestore activity] alice@example.com]
                == [dict get $n -timestamp]}]
    } -result {{1 not_for_us} {{1 not_for_us}} {3 run} {{1 not_for_us}} {0 run} {1 run} {{1 not_for_us} {1 crypto}} s-m4 1 1}

test message-unreadable-many-at-once-alert-once \
    {a burst of live unreadable messages within the alert's delay is one alert, counting them all, stamped as the run they fold into; read within the delay, none} \
    {*}$unr_common -body {
        [$::_client cget -owner] setting set -key notify_delay_ms -value 30
        foreach i {1 2 3 4 5} { unr_live m$i not_for_us }
        after 80 {set ::_tick 1}; vwait ::_tick
        set out [list [unr_told] [expr {[dict get [lindex $::_notes 0] -timestamp]
            == [dict get [lindex [unr_rows alice@example.com] end] timestamp]}]]
        unr_read
        unr_live m6 not_for_us
        unr_read
        after 80 {set ::_tick 1}; vwait ::_tick
        lappend out [llength [unr_told]]
    } -result {{{5 not_for_us}} 1 1}

test message-unreadable-what-stays-silent \
    {an archive's, the server's held ones, a room's, a room's private message, another device of ours and a sender the room did not name neither count, preview nor alert} \
    {*}$unr_common -body {
        $::_client conn configure -bound-jid $::acc/res
        unr_catchup [list [unr_archived a1 [msg_iso 7200] not_for_us] [unr_archived a2 [msg_iso 7100] crypto]]
        set out [list [unr_state]]
        proc unr_mark {reason node} {
            dict set node decrypted 1
            dict set node omemo_unreadable $reason
            return $node
        }
        $::_client conn feed [unr_mark not_for_us [j message -type chat -from bob@example.com/x -to $::acc -id q1 {
            j body -body unreadable
            j delay -ns urn:xmpp:delay -from test.example.com -stamp [msg_iso 60]
        }]]
        lappend out [unr_state bob@example.com]
        foreach {chat reason own} {
            room@muc.example.com?join not_for_us 0
            room@muc.example.com/nick crypto 0
            carol@example.com unknown_sender 0
            dave@example.com not_for_us 1
        } {
            set from [regsub {\?join$} $chat /nick]
            if {$own} { set from $::acc/other }
            $::_client message ingestLive $chat [unr_mark $reason [j message -from $from -to $chat -id x-$chat {
                j body -body unreadable
            }]] $own
            lappend out [$::_client message messagestore unreadCount $chat] \
                [$::_client message messagestore lastMessage $chat]
        }
        rename unr_mark {}
        lappend out $::_notes
    } -result {{0 -} {0 -} 0 {} 0 {} 0 {} 0 {} {}}

test message-unreadable-a-run-counts-its-live-ones-alone \
    {a live message that joins a catch-up's run of three is the one unread, and a readable message after it is the preview again} \
    {*}$unr_common -body {
        unr_catchup [list {*}[lmap {i ago} {1 40 2 30 3 20} {
            unr_archived a$i [msg_iso $ago] not_for_us
        }]]
        set before [unr_state]
        unr_live m1 not_for_us
        unr_live m2 not_for_us
        set out [list $before [unr_state]]
        unr_live_plain m3 hello
        lappend out [unr_state]
    } -result {{0 -} {2 run} {3 readable}}

test message-unreadable-handed-over-later-counts-and-alerts-no-more \
    {messages another device of ours hands over (history/0) leave the count as they become readable and alert nobody, and one it did not have stays unread} \
    {*}$unr_common -body {
        foreach i {1 2 3} { unr_live m$i not_for_us }
        set out [list [unr_state]]
        set ::_notes {}
        set stamps [[[$::_client store] db] eval {SELECT timestamp FROM chat_unreadable_msg ORDER BY timestamp}]
        set handed [lmap i {1 3} {
            dict merge [::tacky_backup::EmptyRow] [dict create chat_jid alice@example.com \
                from_jid alice@example.com body "text $i" server_id s-m$i origin_id "" \
                timestamp [lindex $stamps $i-1] encryption omemo]
        }]
        set kept [$::_client message messagestore adoptAllTransferred $handed 777]
        $::_client message messagestore markTransferredRead alice@example.com [lindex $kept end]
        $::_client bus publish message:<CatchupDone> -jid alice@example.com -count 2
        lappend out [unr_state] $::_notes
    } -result {{3 run} {1 readable} {}}

test message-unreadable-read-on-another-device-is-read-here \
    {a XEP-0490 item naming an unreadable message this device folded into a run reads the chat up to it} \
    {*}$unr_common -body {
        foreach i {1 2 3} { unr_live m$i not_for_us }
        set at [$::_client message messagestore readPointTs alice@example.com s-m2]
        list [unr_state] \
            [expr {[$::_client message messagestore readPointTsMany {alice@example.com s-m2}] eq $at}] \
            [$::_client message AdvanceOwnRead alice@example.com $at] [unr_state]
    } -result {{3 run} 1 1 {1 run}}

test message-unreadable-muted-counts-and-is-silent \
    {in a muted chat it is unread and not alerted, and a chat being looked at is not alerted} \
    {*}$unr_common -body {
        tacky notify set -acc $::acc -chat alice@example.com -muted 1
        unr_live m1 not_for_us
        list [unr_state] $::_notes
    } -result {{1 not_for_us} {}}

test message-unreadable-live-after-its-archive-copy-counts \
    {a live message whose archive copy a walk's page brought first is unread and alerted once, and coming a third time changes nothing} \
    {*}$unr_common -body {
        [$::_client cget -owner] setting set -key notify_floor -value 1
        unr_catchup [list [unr_archived s-m1 [msg_iso 2] not_for_us] [unr_archived s-m0 [msg_iso 3] not_for_us]]
        set out [list [unr_state]]
        unr_live m1 not_for_us
        unr_live m1 not_for_us
        lappend out [unr_state] [unr_told] [unr_runs alice@example.com]
    } -result {{0 -} {1 run} {{1 not_for_us}} {{2 2 0}}}

test message-unreadable-a-deleted-run-is-unread-no-more \
    {deleting the day's run takes its live messages off the unread count, kept or not, and the archive read again brings neither the run nor the count back} \
    {*}$unr_common -body {
        set out {}
        foreach {keep chat} {1 alice@example.com 0 bob@example.com} {
            [$::_client cget -owner] setting set -key preserve_history -value $keep
            foreach i {1 2} { unr_live $chat$i not_for_us $chat/phone }
            set before [unr_state $chat]
            $::_client message messagestore deleteRows $chat \
                [list [dict get [lindex [unr_rows $chat] end] id]]
            set r [list $before [$::_client message messagestore unreadCount $chat] \
                [$::_client message messagestore liveUnreadables]]
            unr_catchup [lmap i {1 2} { unr_archived s-$chat$i [msg_iso 2] not_for_us $chat/phone }]
            lappend out [list {*}$r [unr_runs $chat] [$::_client message messagestore unreadCount $chat]]
        }
        set out
    } -result {{{2 run} 0 {} {} 0} {{2 run} 0 {} {} 0}}

test message-unreadable-archive-copies-of-live-ones-with-no-stanza-id \
    {live messages a server gave no stanza-id (Openfire) and a run counts are the archive's copies when those come: none is counted again, each takes its archive id, a read of the last one elsewhere reads the chat, and another message under the same origin-id is one more} \
    {*}$unr_common -body {
        foreach i {1 2} {
            set node [j message -type chat -from alice@example.com/phone -to $::acc -id o-a$i { j body -body unreadable }]
            dict set node decrypted 1
            dict set node omemo_unreadable not_for_us
            $::_client conn feed $node
        }
        set out [list [unr_state] [unr_runs alice@example.com]]
        set page [list [unr_archived a1 [msg_iso 2] not_for_us] [unr_archived a2 [msg_iso 1] not_for_us]]
        unr_catchup $page
        unr_catchup $page
        lappend out [unr_state] [unr_runs alice@example.com]
        $::_client message AdvanceOwnRead alice@example.com \
            [$::_client message messagestore readPointTs alice@example.com a2]
        lappend out [unr_state]
        set again [string map {a9 a1} [unr_archived a9 [msg_iso 1] not_for_us]]
        dict set again attrs id a9
        unr_catchup [list $again]
        lappend out [unr_runs alice@example.com]
    } -result {{2 run} {{2 2 0}} {2 run} {{2 2 0}} {0 run} {{3 3 0}}}
