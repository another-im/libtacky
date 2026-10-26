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
            tacky message send_album -acc $ROMEO -chat $JULIET \
                -files [list [dict create path $a] [dict create path $b]] -caption "our trip"
            until {[set r [latest $::test::album_int::JULIET $::test::album_int::ROMEO]] ne ""
                && [dict exists $r content attachments]
                && [llength [lsearch -all -inline -not [lmap x [dict get $r content attachments] {
                    dict get $x url }] ""]] == 2
                && [dict get $r content caption] eq "our trip"}
            set r [latest $JULIET $ROMEO]
            set rows [dict get [[tacky client $JULIET] message messagestore get latest $ROMEO] messages]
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
}

namespace delete ::test::album_int
