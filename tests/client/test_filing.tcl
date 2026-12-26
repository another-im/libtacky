# One message, four ways it can come: live, on a catch-up's page, on a page paged
# back into, and in a search's answer. What each does with it: what the host is
# told, whether it alerts, the rows it leaves. message.tcl switches over
# Classify's verdict in three places (DispatchLive, CatchupPage, IngestMamBatch,
# which searches ingest goes through too); this is their table, held cell by cell.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
namespace eval ::fil {
    variable BOB bob@example.com
    variable STAMP 2024-03-01T12:00:00Z
    variable Said {}
}
set common [tacky_env -mock conn -account $acc -extra-setup {
    [$::_client cget -owner] setting set -key notify_delay_ms -value 0
    $::_client roster StoreItem [j item -jid $::fil::BOB -subscription both]
    set ::fil::Said {}
    foreach ev {<New> <Edited> <Removed> <Confirmed>} {
        tacky listen message $ev [list apply {{name ev} { lappend ::fil::Said $name }} $ev]
    }
    tacky listen notify <Notify> {apply {{ev} { lappend ::fil::Said ALERT }}}
    # What opens OMEMO is a stand-in: a payload names a reason, or `plain`.
    mock_rename ::tacky_omemo decryptForwarded decryptForwarded.real
    mock_proc ::tacky_omemo decryptForwarded {node {ts ""} {skip 0}} {
        set enc [lindex [xsearch $node encrypted] 0]
        if {$enc eq ""} { return $node }
        set reason [xsearch $enc payload -get body]
        if {$reason eq "plain"} { return [$self SynthesisePlain $node "readable" "" legacy] }
        $self SynthesisePlain $node [dict get $::xmpp::client::omemo::DECRYPT_FAILED $reason] "" legacy {} $reason
    }
    # The session a directly sent file came over, for its announcement.
    mock_rename ::tacky_jinglefile RowForSid RowForSid.real
    mock_proc ::tacky_jinglefile RowForSid {sid} {
        if {$sid eq "S1"} { list $::fil::BOB $::fil::At $::fil::BOB/phone }
    }
} -extra-cleanup {
    foreach {t m} {::tacky_omemo decryptForwarded ::tacky_jinglefile RowForSid} {
        mock_rename $t $m {}
        mock_rename $t $m.real $m
    }
}]

proc ::fil::store {row} {
    variable BOB; variable STAMP
    set at [expr {[clock scan $STAMP -format %Y-%m-%dT%H:%M:%SZ -gmt 1] * 1000000}]
    $::_client message messagestore store [list [dict merge [dict create timestamp $at chat_jid $BOB \
        from_jid $BOB from_resource phone body "" server_id "" own_id "" origin_id "" raw_xml "" server_status ""] $row]]
    set ::fil::At $at
}
# MSG, as the server's archive has it under SID, by WAY.
proc ::fil::comes {way sid msg} {
    variable BOB; variable STAMP; variable Said
    set m $::_client
    set res [j result -ns urn:xmpp:mam:2 -id $sid {
        j forwarded -ns urn:xmpp:forward:0 { j delay -ns urn:xmpp:delay -stamp $STAMP; j #as-is $msg }
    }]
    set page [dict create messages [list $res] complete 1 first $sid last $sid]
    set Said {}
    switch $way {
        live {
            dict lappend msg children [j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::acc]
            $m message ingestLive $BOB $msg [expr {[jid bare [xsearch $msg -get @from]] eq $::acc}]
        }
        page { set began [llength [$m message messagestore rows $BOB]]
            $m message CatchupPage $page "" }
        back {
            lassign [$m message IngestMamBatch $BOB $page] - rows
            if {[llength $rows]} { $m message messagestore store $rows }
        }
        search { $m message searches ingest $BOB $page }
    }
    update
    return [lsort $Said]
}
# The chat's rows, holes among them: {words unreadable server-id attachments
# when}, `when` the seconds past STAMP, `now` for one stamped here.
proc ::fil::rows {} {
    variable BOB; variable STAMP
    set at [clock scan $STAMP -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    lmap r [$::_client message messagestore rows $BOB] {
        list [string range [dict get $r body] 0 24] [dict get $r unreadable] [dict get $r server_id] \
            [llength [dict get $r attachments]] \
            [expr {[set s [expr {[dict get $r timestamp] / 1000000 - $at}]] > 86400 ? "now" : $s}]
    }
}
proc ::fil::sealed {how} {
    j message -from $::fil::BOB/phone -to $::acc -type chat -id e1 {
        j encrypted -ns eu.siacs.conversations.axolotl { j header -sid 7; j payload -body $how }
        j body -body "OMEMO"
    }
}

# ARM: what stands before it, and the message.
proc ::fil::arm {arm} {
    variable BOB
    switch $arm {
        words { j message -from $BOB/phone -to $::acc -type chat -id w1 { j body -body hello } }
        pending {
            store {own_id o1 origin_id o1 body mine from_jid user@test.example.com from_resource res server_status pending}
            j message -from $::acc/res -to $BOB -type chat -id o1 { j body -body mine; j origin-id -ns urn:xmpp:sid:0 -id o1 }
        }
        acked {
            store {own_id o1 origin_id o1 body mine from_jid user@test.example.com from_resource res}
            j message -from $::acc/res -to $BOB -type chat -id o1 { j body -body mine; j origin-id -ns urn:xmpp:sid:0 -id o1 }
        }
        moved {
            # Stamped at a wake, ten minutes after the server's stamp.
            store {timestamp 1709295000000000 server_id A1 body hello}
            set [$::_client.message walkstarts info vars SuspectFromUs] 1709294990000000
            set [$::_client.message walkstarts info vars SuspectUntilUs] 1709295010000000
            j message -from $BOB/phone -to $::acc -type chat -id w1 { j body -body hello }
        }
        unreadable { sealed crypto }
        counted {
            comes page A1 [sealed crypto]
            sealed crypto
        }
        opened {
            store {server_id A1 unreadable sealed body waits}
            sealed plain
        }
        announced {
            store {attachments {{url p2p:S1 name pic.png mime image/png size 20000 type image p2p 1 p2p_sid S1 path ""}}}
            j message -from $BOB/phone -to $::acc -type chat -id a1 {
                j origin-id -ns urn:xmpp:sid:0 -id a1
                j body -body [p2p_fallback_body pic.png]
                j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
                    j file -ns urn:xmpp:file:metadata:0 { j media-type -body image/png; j name -body pic.png; j size -body 20000 }
                    j sources { j jinglepub -ns urn:xmpp:jinglepub:1 -from $BOB/phone -id S1 {
                        j description -ns urn:xmpp:jingle:apps:file-transfer:5 } }
                }
                j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }
            }
        }
    }
}

# What each cell leaves: {what the host heard} {the rows}. Where the ways differ:
#   words      only a live one is told and alerted for; a page's are told by the
#              chat's catch-up, a page's back and a search's by their answer. A
#              search's is an island, a hole on both sides.
#   acked      a live 1:1 copy gives no row the archive's id; the catch-up's
#              tells the host of it, the other two only keep it.
#   moved      only a catch-up moves a row stamped at a wake (the alert here is
#              its first: notify tells a row once).
#   unreadable a live one has a row of its own, any other is counted in its day's.
#   announced  a direct file's announcement goes onto its session's row, by
#              whatever way it comes.
foreach {arm live page back search} {
    words
        {{<New> ALERT} {{hello {} A1 0 now}}}
        {{} {{hello {} A1 0 0}}}
        {{} {{hello {} A1 0 0}}}
        {{} {{{} {} {} 0 -1} {hello {} A1 0 0} {{} {} {} 0 0}}}
    pending
        {<Confirmed> {{mine {} A1 0 now}}}
        {<Confirmed> {{mine {} A1 0 0}}}
        {<Confirmed> {{mine {} A1 0 0}}}
        {<Confirmed> {{mine {} A1 0 0}}}
    acked
        {{} {{mine {} {} 0 0}}}
        {<Confirmed> {{mine {} A1 0 0}}}
        {{} {{mine {} A1 0 0}}}
        {{} {{mine {} A1 0 0}}}
    moved
        {{} {{hello {} A1 0 600}}}
        {{<New> <Removed> ALERT} {{hello {} A1 0 0}}}
        {{} {{hello {} A1 0 600}}}
        {{} {{hello {} A1 0 600}}}
    unreadable
        {{<New> ALERT} {{{[OMEMO] Could not decrypt} crypto A1 0 now}}}
        {<New> {{{} run {} 0 0}}}
        {<New> {{{} run {} 0 0}}}
        {<New> {{{} run {} 0 0}}}
    counted
        {{} {{{} run {} 0 0}}}
        {{} {{{} run {} 0 0}}}
        {{} {{{} run {} 0 0}}}
        {{} {{{} run {} 0 0}}}
    opened
        {<Edited> {{readable {} A1 0 0}}}
        {<Edited> {{readable {} A1 0 0}}}
        {<Edited> {{readable {} A1 0 0}}}
        {<Edited> {{readable {} A1 0 0}}}
    announced
        {<Edited> {{{} {} A1 1 0}}}
        {<Edited> {{{} {} A1 1 0}}}
        {<Edited> {{{} {} A1 1 0}}}
        {<Edited> {{{} {} A1 1 0}}}
} {
    foreach way {live page back search} {
        test filing-$arm-$way "$arm, by $way" {*}$common -body [list apply {{arm way} {
            set msg [::fil::arm $arm]
            set said [::fil::comes $way A1 $msg]
            list $said [::fil::rows]
        }} $arm $way] -result [set $way]
    }
}

cleanupTests
