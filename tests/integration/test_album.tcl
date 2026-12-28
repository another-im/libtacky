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
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]]
        # In the clear: the album's form is the plaintext one.
        [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
        [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
        # The wire both ways, for the timeout note of the first case
        # (album-int-desktop-form), which the whole set's runs of
        # 2026-11-02 failed 4 times in 5 as the first suite on a fresh rig
        # beside a second rig starting, and no run alone has since.
        foreach a [list $ROMEO $JULIET] { [tacky client $a] conn console_backlog 400 }
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    # The newest row of $chat in $acc's store.
    proc latest {acc chat} {
        lindex [dict get [[tacky client $acc] message messagestore get latest $chat] messages] end
    }

    # The newest of acc's rows in chat after mark (a timestamp) that is a
    # media row with that caption, or "".
    proc albumAfter {acc chat mark caption} {
        set found ""
        foreach m [dict get [[tacky client $acc] message messagestore get latest $chat] messages] {
            if {[dict get $m timestamp] <= $mark} continue
            if {[dict getdef $m content type ""] ne "media"} continue
            if {[dict get $m content caption] ne $caption} continue
            set found $m
        }
        return $found
    }

    # Wait until [cond] (a script in this namespace) is true.
    proc until {cond {timeout ""} {onTimeout ""}} {
        variable TIMEOUT
        if {$timeout eq ""} { set timeout $TIMEOUT }
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![namespace eval [namespace current] [list expr $cond]]} {
            if {[clock milliseconds] > $deadline} {
                if {$onTimeout ne ""} { catch {namespace eval [namespace current] $onTimeout} }
                error "timed out waiting for: $cond"
            }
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
            # left between the two in the archive, and it may land after
            # this point, so the mark is the clock, not Juliet's newest row:
            # only the rows after the send count.
            set mark [expr {[clock microseconds] - 200000}]
            # Two uploads and three messages: on the first suite of a fresh
            # rig, beside a second rig starting, 20 s were seen too short,
            # so this wait has 60 s.
            tacky message send_album -acc $ROMEO -chat $JULIET \
                -files [list [dict create path $a] [dict create path $b]] -caption "our trip"
            # The album is looked for among the rows after the mark, not
            # taken as Juliet's newest: the catch-up may still be filing the
            # earlier suites' rows around it.
            set ::test::album_int::mark $mark
            until {[set r [albumAfter $::test::album_int::JULIET $::test::album_int::ROMEO \
                        $::test::album_int::mark "our trip"]] ne ""
                && [llength [lsearch -all -inline -not [lmap x [dict get $r content attachments] {
                    dict get $x url }] ""]] == 2} 60000 {
                foreach m [dict get [[tacky client $::test::album_int::JULIET] message messagestore get latest $::test::album_int::ROMEO] messages] {
                    if {[dict get $m timestamp] <= $::test::album_int::mark} continue
                    puts stderr "album-int juliet row: ts=[dict get $m timestamp] type=[dict getdef $m content type -] caption=[dict getdef $m content caption -] body=[string range [dict getdef $m content body -] 0 120] encryption=[dict getdef $m encryption -] atts=[llength [dict getdef $m content attachments {}]]"
                }
                set mine [lindex [dict get [[tacky client $::test::album_int::ROMEO] message messagestore get latest $::test::album_int::JULIET] messages] end]
                puts stderr "album-int romeo newest: status=[dict getdef $mine server_status -] fail=[dict getdef $mine fail_reason -] type=[dict getdef $mine content type -] atts=[lmap x [dict getdef $mine content attachments {}] {expr {[dict get $x url] ne ""}}] attach=[dict getdef $mine attach -] mark=$::test::album_int::mark now=[clock microseconds]"
                # The album's stanzas as each side saw them: the announcement
                # (file-sharing), the sources and the caption (attach-to).
                foreach who [list $::test::album_int::ROMEO $::test::album_int::JULIET] {
                    foreach e [[tacky client $who] conn console 1] {
                        set xml [dict get $e xml]
                        if {![string match "*file-sharing*" $xml] && ![string match "*attach-to*" $xml]
                                && ![string match "*our trip*" $xml]} continue
                        puts stderr "album-int wire [string range $who 0 5] [dict get $e dir]: [string range $xml 0 400]"
                    }
                }
            }
            # (A call of the suite before that ended less than a minute ago
            # has its row at the end of the catch-up.)
            set rows [lmap m [dict get [[tacky client $JULIET] message messagestore get latest $ROMEO] messages] {
                if {[dict get $m timestamp] <= $mark || [dict getdef $m content type ""] eq "call"} continue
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
                if {[dict getdef $m content type ""] ne "text" || [dict get $m content body] ne "look"} continue
                set m
            }]
            list [llength $texts] [llength [dict get [latest $JULIET $ROMEO] content attachments]]
        } -result {0 1}

    # Forwarding a captioned file (anotherim-js #133): juliet forwards
    # romeo's captioned picture back to him, in the clear and under OMEMO,
    # and his album; romeo's forwarded rows carry the caption under the
    # file, an album as one row per file with the caption under the last.
    proc forwardAfter {acc chat mark} {
        lmap m [dict get [[tacky client $acc] message messagestore get latest $chat] messages] {
            if {[dict get $m timestamp] <= $mark || [dict getdef $m forward_from ""] eq ""} continue
            if {[dict getdef $m content type ""] ne "media"} continue
            if {[dict get [lindex [dict get $m content attachments] 0] url] eq ""} continue
            set m
        }
    }
    test album-int-forward-keeps-the-caption \
        {juliet forwards romeo's captioned picture back, in the clear and under OMEMO, and his album: his forwarded rows carry the caption, an album one row per file with the caption under the last} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            lassign [files 2] a b
            set out {}
            foreach omemo {0 1} {
                [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value $omemo
                [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value $omemo
                set ::test::album_int::mark [expr {[clock microseconds] - 200000}]
                tacky message send_file -acc $ROMEO -chat $JULIET -path $a -caption "fwd words $omemo"
                set ::test::album_int::cap "fwd words $omemo"
                until {[albumAfter $::test::album_int::JULIET $::test::album_int::ROMEO \
                    $::test::album_int::mark $::test::album_int::cap] ne ""} 60000
                set src [albumAfter $JULIET $ROMEO $::test::album_int::mark "fwd words $omemo"]
                set ::test::album_int::mark [clock microseconds]
                tacky message forward -acc $JULIET -chat $ROMEO \
                    -id [row_id_of [tacky client $JULIET] $ROMEO [dict get $src timestamp]] -to $ROMEO
                until {[llength [forwardAfter $::test::album_int::ROMEO $::test::album_int::JULIET \
                    $::test::album_int::mark]] > 0} 60000
                set r [lindex [forwardAfter $ROMEO $JULIET $::test::album_int::mark] 0]
                lappend out [list [dict get $r encryption] [dict get $r content caption] [dict get $r forward_from]]
            }
            [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
            [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
            set ::test::album_int::mark [expr {[clock microseconds] - 200000}]
            tacky message send_album -acc $ROMEO -chat $JULIET \
                -files [list [dict create path $a] [dict create path $b]] -caption "fwd album"
            until {[set r [albumAfter $::test::album_int::JULIET $::test::album_int::ROMEO \
                        $::test::album_int::mark "fwd album"]] ne ""
                && [llength [lsearch -all -inline -not [lmap x [dict get $r content attachments] {
                    dict get $x url }] ""]] == 2} 60000
            set src [albumAfter $JULIET $ROMEO $::test::album_int::mark "fwd album"]
            set ::test::album_int::mark [clock microseconds]
            tacky message forward -acc $JULIET -chat $ROMEO \
                -id [row_id_of [tacky client $JULIET] $ROMEO [dict get $src timestamp]] -to $ROMEO
            until {[llength [forwardAfter $::test::album_int::ROMEO $::test::album_int::JULIET \
                $::test::album_int::mark]] == 2} 60000
            set rows [lsort -integer -index 0 [lmap m [forwardAfter $ROMEO $JULIET $::test::album_int::mark] {
                list [dict get $m timestamp] [dict get $m content caption] [llength [dict get $m content attachments]]
            }]]
            lappend out [lmap x $rows { lrange $x 1 end }]
        } -result [list [list {} {fwd words 0} $::test::album_int::ROMEO] \
            [list omemo {fwd words 1} $::test::album_int::ROMEO] {{{} 1} {{fwd album} 1}}]

    # Some files of an album (`forward -files`, since 1.3.0-rc1,
    # anotherim-js #144 item 3): juliet forwards romeo's second file alone
    # back to him in the clear, then his first alone under OMEMO; each
    # arrives as one forward of that file, the other left behind; then she
    # deletes his first file on her device only, his copy keeping both.
    test album-int-forward-some-files \
        {juliet forwards one file of romeo's album in the clear and another under OMEMO: each reaches him alone, the caption with it; her local delete of a file leaves his album whole} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            lassign [files 2] a b
            [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
            [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
            set ::test::album_int::mark [expr {[clock microseconds] - 200000}]
            tacky message send_album -acc $ROMEO -chat $JULIET \
                -files [list [dict create path $a] [dict create path $b]] -caption "some files"
            until {[set r [albumAfter $::test::album_int::JULIET $::test::album_int::ROMEO \
                        $::test::album_int::mark "some files"]] ne ""
                && [llength [lsearch -all -inline -not [lmap x [dict get $r content attachments] {
                    dict get $x url }] ""]] == 2} 60000
            set src [albumAfter $JULIET $ROMEO $::test::album_int::mark "some files"]
            set srcId [row_id_of [tacky client $JULIET] $ROMEO [dict get $src timestamp]]
            set names [lmap x [dict get $src content attachments] { dict get $x name }]
            set out {}
            foreach {omemo place} {0 1 1 0} {
                [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value $omemo
                [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value $omemo
                set ::test::album_int::mark [clock microseconds]
                tacky message forward -acc $JULIET -chat $ROMEO -id $srcId -to $ROMEO -files [list $place]
                until {[llength [forwardAfter $::test::album_int::ROMEO $::test::album_int::JULIET \
                    $::test::album_int::mark]] > 0} 60000
                # Give a stray second forward the time to show up.
                after 1500
                set rows [forwardAfter $ROMEO $JULIET $::test::album_int::mark]
                set r [lindex $rows 0]
                lappend out [list [llength $rows] [dict get $r encryption] [dict get $r content caption] \
                    [expr {[dict get [lindex [dict get $r content attachments] 0] name] eq [lindex $names $place]}]]
            }
            [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
            [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
            set n [tacky message delete_files -acc $JULIET -chat $ROMEO -id $srcId -files {0}]
            set mine [lindex [[tacky client $JULIET] message messagestore get ids $ROMEO \
                [list [dict get $src timestamp]]] 0]
            set his [lmap m [dict get [[tacky client $ROMEO] message messagestore get latest $JULIET] messages] {
                if {[dict getdef $m forward_from ""] ne "" || [dict getdef $m content type ""] ne "media"
                    || [dict get $m content caption] ne "some files"} continue
                llength [dict get $m content attachments]
            }]
            lappend out $n [lmap x [dict get $mine content attachments] { dict get $x name }] $his
        } -result [list {1 {} {some files} 1} {1 omemo {some files} 1} 1 f2.jpg 2]

    # The picture's thumbnail inline as a data: URI as well (since 1.2.5,
    # what Dino and Kaidan draw): in the clear beside the cid: one, and
    # inside the OMEMO 2 envelope with nothing of it beside the ciphertext;
    # juliet's row has the thumbnail before anything is downloaded, and her
    # readable record of each names it inline.
    variable THUMB {data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAMAAAADCAIAAADZSiLoAAAAA3NCSVQICAjb4U/gAAAAIUlEQVQImWPU1m4IYWAI+c/AwhDCAAEsDKEMDAwMDP8ZAEhTBC+NgREaAAAAAElFTkSuQmCC}
    proc thumbRow {acc chat mark} {
        foreach m [dict get [[tacky client $acc] message messagestore get latest $chat] messages] {
            if {[dict get $m timestamp] <= $mark} continue
            if {[dict getdef $m content type ""] ne "media"} continue
            set att [lindex [dict get $m content attachments] 0]
            if {[dict get $att url] eq ""} continue
            return $m
        }
        return ""
    }
    test album-int-file-thumbnail-inline \
        {romeo's file with a thumbnail reaches juliet with it on the row before any download, its XEP-0447 share naming it inline as a data: URI in the clear and inside the OMEMO 2 envelope, never beside the ciphertext} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable THUMB
            lassign [files 1] a
            set out {}
            set ::test::album_int::mark [expr {[clock microseconds] - 200000}]
            foreach omemo {0 1} {
                [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value $omemo
                [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value $omemo
                [tacky client $JULIET] conn console 1
                tacky message send_file -acc $ROMEO -chat $JULIET -path $a \
                    -mime image/jpeg -thumb $THUMB -thumb-width 3 -thumb-height 3
                until {[thumbRow $::test::album_int::JULIET $::test::album_int::ROMEO \
                    $::test::album_int::mark] ne ""} 90000
                set r [thumbRow $JULIET $ROMEO $::test::album_int::mark]
                set raw [[tacky client $JULIET] message raw_xml -chat $ROMEO -id [row_id_of [tacky client $JULIET] $ROMEO [dict get $r timestamp]]]
                # The next send's row comes after this one.
                set ::test::album_int::mark [dict get $r timestamp]
                # What juliet's stream carried: in the clear, a share with
                # the data: thumbnail; sealed, OMEMO 2 messages, none of
                # them with the picture beside the ciphertext.
                set shares 0
                set sealed 0
                set sealedWith 0
                foreach e [[tacky client $JULIET] conn console 1] {
                    if {[dict get $e dir] ne "in"} continue
                    set xml [dict get $e xml]
                    set inline [string match *data:image/png* $xml]
                    if {[string match *urn:xmpp:omemo:2* $xml] && [string match *<encrypted* $xml]} {
                        incr sealed
                        incr sealedWith $inline
                    } elseif {[string match *urn:xmpp:sfs:0* $xml]} {
                        incr shares $inline
                    }
                }
                lappend out [list [dict get $r encryption] \
                    [expr {[dict get [lindex [dict get $r content attachments] 0] thumb] eq $THUMB}] \
                    [regexp -all {<thumbnail[^>]*uri=.data:image/png;base64,} $raw] \
                    [expr {$omemo ? $sealed > 0 && $sealedWith == 0 : $shares > 0}]]
            }
            set out
        } -result {{{} 1 1 1} {omemo 1 1 1}}

    # A poll in a 1:1 chat (urn:fluux:poll:0 as libtacky's extension of it,
    # poll-fluux-0.md §6): a vote is a reaction, the close a message.
    test album-int-poll-vote-and-close \
        {romeo's poll reaches juliet; her vote (a reaction) reaches romeo's count; his close reaches her, checked, and closes her copy} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            tacky polls send -acc $ROMEO -jid $JULIET -question Lunch? -options {Pizza Ramen}
            until {[set r [latest $::test::album_int::JULIET $::test::album_int::ROMEO]] ne ""
                && [dict get $r content type] eq "poll"}
            set pts [dict get [latest $JULIET $ROMEO] timestamp]
            set pid [dict get [latest $JULIET $ROMEO] content poll id]
            tacky polls vote -acc $JULIET -jid $ROMEO -id $pid -choices {1}
            until {[lmap o [dict get [latest $::test::album_int::ROMEO $::test::album_int::JULIET] content poll options] {
                dict get $o count }] eq {0 1}}
            tacky polls close -acc $ROMEO -jid $JULIET -id [dict get [latest $ROMEO $JULIET] content poll id]
            until {[dict exists [set c [latest $::test::album_int::JULIET $::test::album_int::ROMEO]] content poll closes]
                && [dict get $c content poll verified]}
            set p [dict get [lindex [[tacky client $JULIET] message messagestore get ids $ROMEO [list $pts]] 0] content poll]
            list [dict get $p closed] [lmap o [dict get $p options] { dict get $o count }] [dict get $p my_choices]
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
            # What is sent now crosses the room's word on its new
            # configuration (a 104, Prosody's after this answer): an album
            # waits for it (send_album's `ask`).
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

    # The owner's report of 2026-12-15: an album with a caption pasted into
    # a room without OMEMO went out as aesgcm:// links (file_never_plain,
    # on by default from 1.2.9 to 1.4.0-rc4). Since 1.4.0 a file goes up
    # encrypted only when its message is: here, with the setting at 1 (no
    # longer read), the files go up in the clear, the room gets https
    # urls with their XEP-0066 OOB and no aesgcm:// anywhere.
    test album-int-room-plain-album-with-caption-is-https \
        {an album with a caption into a room without OMEMO goes up in the clear, file_never_plain 1 notwithstanding: juliet's row has both https urls and the caption, the room's messages carry https OOB and nothing aesgcm://} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            joinRoom $ROMEO romeo 1
            joinRoom $JULIET juliet
            set chat $ROOM?join
            [tacky client $ROMEO] omemo set_enabled -jid $ROOM -value 0
            [tacky client $JULIET] conn console_backlog 400
            set mark [clock milliseconds]
            lassign [files 2] a b
            tacky setting set -key file_never_plain -value 1
            try {
                tacky message send_album -acc $ROMEO -chat $chat \
                    -files [list [dict create path $a] [dict create path $b]] -caption "plain trip"
                until [string map [list JUL $JULIET CHAT $chat] {[set r [latest JUL CHAT]] ne ""
                    && [dict exists $r content attachments]
                    && [llength [lsearch -all -inline -not [lmap x [dict get $r content attachments] {
                        dict get $x url }] ""]] == 2
                    && [dict get $r content caption] eq "plain trip"}]
            } finally {
                tacky setting set -key file_never_plain -value ""
            }
            set urls [lmap x [dict get [latest $JULIET $chat] content attachments] { dict get $x url }]
            set oob 0
            set aes 0
            foreach e [[tacky client $JULIET] conn console 1] {
                if {![string match in* [dict get $e dir]]} continue
                set xml [dict get $e xml]
                if {[string match *aesgcm* $xml]} { incr aes }
                if {[regexp {jabber:x:oob['"]>\s*<url>https://} $xml]} { incr oob }
            }
            [tacky client $JULIET] conn console 0
            list [lmap u $urls { string match https://* $u }] [expr {$oob >= 2}] $aes \
                [dict get [latest $JULIET $chat] content caption]
        } -result {{1 1} 1 0 {plain trip}}

    # A front-end method called with -command/-onerror, its reply returned;
    # a refusal raised as "refused: <text>".
    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::call[incr [namespace current]::n]
        set ${var}_done 0
        set ${var}_err 0
        set $var ""
        tacky {*}$args \
            -command [list apply {{v d r} { set $v $r; set $d 1 }} $var ${var}_done] \
            -onerror [list apply {{v d e m} { set $v $m; set $e 1; set $d 1 }} \
                $var ${var}_done ${var}_err]
        wait_var ${var}_done $TIMEOUT
        if {[set ${var}_err]} { error "refused: [set $var]" }
        return [set $var]
    }

    # The room made persistent by its owner: the rig's instant rooms go
    # when their last occupant leaves, with their archive.
    proc makePersistent {} {
        variable ROMEO
        variable ROOM
        set form [call muc get_config -acc $ROMEO -jid $ROOM]
        set form [::tacky::forms::apply $form [list muc#roomconfig_persistentroom 1]]
        call muc set_config -acc $ROMEO -jid $ROOM -form $form
    }

    test album-int-room-file-with-caption \
        {send_file -caption into a room: ejabberd reflects the caption with its <attach-to/> naming the file's stanza-id, and both sides read one row with the caption under the file} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            joinRoom $ROMEO romeo 1
            joinRoom $JULIET juliet
            set chat $ROOM?join
            lassign [files 1] a
            set c [tacky client $ROMEO]
            $c conn console_backlog 400
            tacky message send_file -acc $ROMEO -chat $chat -path $a -caption "room look"
            foreach acc [list $JULIET $ROMEO] {
                until [string map [list ACC $acc CHAT $chat] {[set r [latest ACC CHAT]] ne ""
                    && [dict exists $r content attachments]
                    && [dict get [lindex [dict get $r content attachments] 0] url] ne ""
                    && [dict get $r content caption] eq "room look"}]
            }
            # The room's copy of the caption, as it came back to the sender.
            set reflected ""
            foreach e [$c conn console 1] {
                if {[string match out* [dict get $e dir]]} continue
                set xml [dict get $e xml]
                if {[string match "*room look*" $xml] && [string match "*type=\"groupchat\"*" $xml]
                        || [string match "*room look*" $xml] && [string match "*type='groupchat'*" $xml]} {
                    set reflected $xml
                }
            }
            set fileSid [dict get [latest $JULIET $chat] server_id]
            set texts [lmap m [dict get [[tacky client $JULIET] message messagestore get latest $chat] messages] {
                if {[dict get $m content type] ne "text" || [dict get $m content body] ne "room look"} continue
                set m
            }]
            list [expr {$reflected ne ""}] \
                [string match "*urn:xmpp:message-attaching:1*" $reflected] \
                [expr {$fileSid ne "" && [string match "*id=\"$fileSid\"*" $reflected] || [string match "*id='$fileSid'*" $reflected]}] \
                [llength $texts] [dict get [latest $ROMEO $chat] is_outgoing] \
                [expr {[dict get [latest $JULIET $chat] caption_ts] > 0}]
        } -result {1 1 1 0 1 1}

    # Not on Openfire: its room archive answers <result id='109158'> (the
    # log's numeric messageId) for a message whose room <stanza-id/> is a
    # UUID, so the caption, which names the file by that stanza-id, finds
    # no row with it among the archive's.
    # Our own message from the room's archive is known as ours by its
    # XEP-0421 occupant id, which MongooseIM's rooms do not stamp: there the
    # row is filed as the nick's, not outgoing (`notMongoose`).
    test album-int-room-caption-from-the-archive-on-a-fresh-store \
        {the same account on a fresh store (a reinstall, another device) joining the room without history reads the file and its caption from the room's archive alone: one outgoing row with the caption, no text row} \
        {*}$common -constraints {withServer httpsUpload notPlainOpenfire notMongoose} -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable TIMEOUT
            joinRoom $ROMEO romeo 1
            makePersistent
            joinRoom $JULIET juliet
            set chat $ROOM?join
            lassign [files 1] a
            set tag "archived [clock milliseconds]"
            tacky message send_file -acc $ROMEO -chat $chat -path $a -caption $tag
            until [string map [list ACC $JULIET CHAT $chat TAG [list $tag]] {[set r [latest ACC CHAT]] ne ""
                && [dict exists $r content attachments]
                && [dict get $r content caption] eq TAG}]
            set sid [dict get [latest $JULIET $chat] server_id]
            # The same account again, its store this run's and empty.
            cleanup
            setup
            set c [tacky client $ROMEO]
            set var [namespace current]::fresh[incr [namespace current]::n]
            set $var 0
            set t [tacky listen muc <Joined> -acc $ROMEO -jid $ROOM [list apply {{v args} { set $v 1 }} $var]]
            $c conn console_backlog 400
            $c muc join -jid $ROOM -nick romeo -history {maxstanzas 0}
            wait_var $var $TIMEOUT
            tacky unlisten $t
            if {[catch {until [string map [list ACC $ROMEO CHAT $chat TAG [list $tag]] {[set r [latest ACC CHAT]] ne ""
                    && [dict exists $r content attachments]
                    && [dict get $r content caption] eq TAG}]} err]} {
                set diag [list FAIL $err]
                foreach r [$c message messagestore rows $chat] {
                    lappend diag [list [dict get $r timestamp] body=[string range [dict get $r body] 0 40] \
                        sid=[dict get $r server_id] own=[dict get $r own_id] occ=[dict get $r occupant_id] \
                        att=[dict get $r attached_ts] at=[dict get $r attach_to]]
                }
                foreach e [$c conn console 1] {
                    set xml [dict get $e xml]
                    if {[string match *mam* $xml] || [string match *$ROOM* $xml]} {
                        lappend diag [list [dict get $e dir] [string range $xml 0 600]]
                    }
                }
                return $diag
            }
            set rows [dict get [$c message messagestore get latest $chat] messages]
            set texts [lmap m $rows {
                if {[dict get $m content type] ne "text" || [dict get $m content body] ne $tag} continue
                set m
            }]
            set r [latest $ROMEO $chat]
            list [llength $texts] [dict get $r is_outgoing] [expr {[dict get $r server_id] eq $sid}] \
                [expr {[dict get $r caption_ts] > 0}] [expr {[dict get $r content caption] eq $tag}]
        } -result {0 1 1 1 1}
}

namespace delete ::test::album_int
