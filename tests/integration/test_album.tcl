# Albums, captions and a poll against a real server (the ejabberd rig, whose
# XEP-0363 service has https slots on the loopback): an album in
# anotherim-desktop's form -- announcement, a source message per file, the
# caption attached -- read as one row with both files and the caption on
# the other side; send_file -caption likewise; a poll voted on and closed.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::album_int {

    variable HOST "example.local"
    variable TIMEOUT 20000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    ::tcltest::testConstraint httpsUpload [info exists ::env(XMPP_UPLOAD_PORT)]

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable HOST
        server_tacky
        tacky setting set -key tls_ca_file -value [server_tls_ca]
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        foreach a [list $ROMEO $JULIET] { tacky account enable -acc $a }
        wait_events [list \
            [list conn <State> -acc $ROMEO -state connected] \
            [list conn <State> -acc $JULIET -state connected] \
            [list message <CatchupDone> -acc $ROMEO] \
            [list message <CatchupDone> -acc $JULIET]]
        # In the clear: the album's form is the plaintext one.
        [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
        [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    # The newest row of $chat in $acc's store.
    proc latest {acc chat} {
        lindex [dict get [[tacky client $acc] message messagestore get latest $chat] messages] end
    }

    # Wait until [cond] (a script in this namespace) is true.
    proc until {cond} {
        variable TIMEOUT
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while {![namespace eval [namespace current] [list expr $cond]]} {
            if {[clock milliseconds] > $deadline} { error "timed out waiting for: $cond" }
            after 100 [list set [namespace current]::tick 1]
            vwait [namespace current]::tick
        }
    }
    variable tick 0

    proc files {n} {
        set dir [file join [::tcltest::temporaryDirectory] album-int-[pid]]
        file delete -force $dir
        file mkdir $dir
        set out {}
        for {set i 1} {$i <= $n} {incr i} {
            set p [file join $dir f$i.jpg]
            set f [open $p wb]
            puts -nonewline $f "picture $i [string repeat x [expr {100 * $i}]]"
            close $f
            lappend out $p
        }
        return $out
    }

    set common {
        -constraints {withServer httpsUpload}
        -setup { ::test::album_int::setup }
        -cleanup { ::test::album_int::cleanup }
    }

    test album-int-desktop-form-reaches-the-peer-as-one-album \
        {romeo's album of two files with a caption reaches juliet as one row: both files, their urls from the source messages, the caption folded} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            lassign [files 2] a b
            # Juliet's catch-up brings whatever the rig's earlier suites
            # left between the two in the archive (test_schedule's three
            # messages when it ran first): only the rows after the send count.
            set before [latest $JULIET $ROMEO]
            set mark [expr {$before eq "" ? 0 : [dict get $before timestamp]}]
            tacky message send_album -acc $ROMEO -chat $JULIET \
                -files [list [dict create path $a] [dict create path $b]] -caption "our trip"
            until {[set r [latest $::test::album_int::JULIET $::test::album_int::ROMEO]] ne ""
                && [dict exists $r content attachments]
                && [llength [lsearch -all -inline -not [lmap x [dict get $r content attachments] {
                    dict get $x url }] ""]] == 2
                && [dict get $r content caption] eq "our trip"}
            set r [latest $JULIET $ROMEO]
            set rows [lmap m [dict get [[tacky client $JULIET] message messagestore get latest $ROMEO] messages] {
                if {[dict get $m timestamp] <= $mark} continue
                set m
            }]
            list [llength $rows] [llength [dict get $r content attachments]] \
                [dict get $r content caption] [expr {[dict get $r caption_ts] > 0}] \
                [dict get [latest $ROMEO $JULIET] content caption]
        } -result {1 2 {our trip} 1 {our trip}}

    test album-int-file-with-caption \
        {send_file -caption: one row on both sides, the caption under the file} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            lassign [files 1] a
            tacky message send_file -acc $ROMEO -chat $JULIET -path $a -caption "look"
            until {[set r [latest $::test::album_int::JULIET $::test::album_int::ROMEO]] ne ""
                && [dict exists $r content caption] && [dict get $r content caption] eq "look"}
            # The archive brings the suite's earlier messages too: what counts
            # is that the caption is no text row of its own.
            set texts [lmap m [dict get [[tacky client $JULIET] message messagestore get latest $ROMEO] messages] {
                if {[dict get $m content type] ne "text" || [dict get $m content body] ne "look"} continue
                set m
            }]
            list [llength $texts] [llength [dict get [latest $JULIET $ROMEO] content attachments]]
        } -result {0 1}

    test album-int-poll-vote-and-close \
        {romeo's poll reaches juliet; her vote reaches romeo's count; his close reaches her} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            tacky polls send -acc $ROMEO -jid $JULIET -question Lunch? -options {Pizza Ramen}
            until {[set r [latest $::test::album_int::JULIET $::test::album_int::ROMEO]] ne ""
                && [dict get $r content type] eq "poll"}
            set pid [dict get [latest $JULIET $ROMEO] content poll id]
            tacky polls vote -acc $JULIET -jid $ROMEO -id $pid -choices {1}
            until {[dict get [latest $::test::album_int::ROMEO $::test::album_int::JULIET] content poll counts] eq {0 1}}
            tacky polls close -acc $ROMEO -jid $JULIET -id [dict get [latest $ROMEO $JULIET] content poll id]
            until {[dict get [latest $::test::album_int::JULIET $::test::album_int::ROMEO] content poll closed]}
            set p [dict get [latest $JULIET $ROMEO] content poll]
            list [dict get $p closed] [dict get $p counts] [dict get $p my_choices]
        } -result {1 {0 1} 1}

    # A room both join, the first creating it (an instant room).
    variable ROOM albumroom@conference.example.local
    proc joinRoom {acc nick {unlock 0}} {
        variable ROOM
        variable TIMEOUT
        set var [namespace current]::joined[incr [namespace current]::n]
        set $var 0
        set tag [tacky listen muc <Joined> -acc $acc -jid $ROOM [list apply {{v args} { set $v 1 }} $var]]
        [tacky client $acc] muc join -jid $ROOM -nick $nick
        wait_var $var $TIMEOUT
        tacky unlisten $tag
        if {$unlock} {
            set done [namespace current]::unlock[incr [namespace current]::n]
            set $done 0
            [tacky client $acc] muc create_instant -jid $ROOM -command [list apply {{v args} { set $v 1 }} $done]
            wait_var $done $TIMEOUT
        }
    }
    variable n 0

    test album-int-room-desktop-form \
        {in a room with stanza-ids and an archive, romeo's album with a caption goes in the desktop's form (sources and caption after the reflection, naming its stanza-id) and is one row with both urls and the caption on both sides} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            joinRoom $ROMEO romeo 1
            joinRoom $JULIET juliet
            set chat $ROOM?join
            set info [[tacky client $ROMEO] muc room_info -jid $ROOM]
            set feats [dict get $info features]
            lassign [files 2] a b
            tacky message send_album -acc $ROMEO -chat $chat \
                -files [list [dict create path $a] [dict create path $b]] -caption "room trip"
            foreach acc [list $JULIET $ROMEO] {
                if {[catch {until [string map [list ACC $acc CHAT $chat] {[set r [latest ACC CHAT]] ne ""
                    && [dict exists $r content attachments]
                    && [llength [lsearch -all -inline -not [lmap x [dict get $r content attachments] {
                        dict get $x url }] ""]] == 2
                    && [dict get $r content caption] eq "room trip"}]} err]} {
                    set diag [list FAIL $acc feats $feats]
                    foreach who [list $ROMEO $JULIET] {
                        foreach r [[tacky client $who] message messagestore rows $chat] {
                            lappend diag [list $who [dict get $r timestamp] body=[string range [dict get $r body] 0 40] \
                                sid=[dict get $r server_id] own=[dict get $r own_id] occ=[dict get $r occupant_id] \
                                from=[dict get $r from_jid] att=[dict get $r attached_ts] at=[dict get $r attach_to] \
                                st=[dict get $r server_status] attach=[dict get $r attach] \
                                urls=[lmap x [dict get $r attachments] {dict getdef $x url ""}]]
                        }
                        lappend diag patches=[[tacky client $who] message messagestore pendingPatchCount $chat]
                    }
                    return $diag
                }
            }
            set rows [lmap acc [list $JULIET $ROMEO] {
                llength [dict get [[tacky client $acc] message messagestore get latest $chat] messages]
            }]
            list [expr {"urn:xmpp:sid:0" in $feats || "urn:xmpp:mam:2" in $feats}] $rows \
                [dict get [latest $JULIET $chat] content caption]
        } -result {1 {1 1} {room trip}}
}

namespace delete ::test::album_int
