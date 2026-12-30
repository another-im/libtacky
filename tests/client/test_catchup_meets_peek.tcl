# A catch-up's walk comes up to the newest page, read before it: what that page
# brought is read again from memory, not asked of the archive a second time,
# and what the server's second copy was good for still happens.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# A server's archives, "" the account's: {id us message ...}, oldest first.
namespace eval ::meet {
    variable who alice@example.com
    variable room room@muc.example.com
    variable archives {}
    variable sent {}       ;# the ids each answer brought, a list per query
    variable afters {}     ;# the cursors asked with, `-` for a newest page
    variable count whole   ;# whole: <count/> is all the query matches; none; page: of the page alone
    variable T0 1704103200000000
    variable exact 0       ;# 1: ejabberd's archive, a message's id is its stamp in microseconds

    proc at {i} { variable T0; expr {$T0 + $i * 1000000} }
    # Whole seconds, as Prosody's, so that no page overlaps the next.
    proc stamp {us} {
        variable exact
        if {$exact} {
            return [clock format [expr {$us / 1000000}] -format %Y-%m-%dT%H:%M:%S -gmt 1].[format %06d [expr {$us % 1000000}]]Z
        }
        clock format [expr {$us / 1000000}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1
    }
    proc put {to id us msg} { variable archives; dict lappend archives $to [if {$::meet::exact} {string cat $us} else {string cat $id}] $us $msg }
    proc line {i {body ""}} {
        variable who
        put "" s$i [at $i] [j message -type chat -from $who/x -to $::acc -id m$i {
            j body -body [if {$body eq ""} {string cat "line $i"} else {string cat $body}]
        }]
    }
    proc roomLine {i} {
        variable room
        put $room r$i [at $i] [j message -type groupchat -from $room/bob -id g$i { j body -body "said $i" }]
    }
    proc reset {{how whole}} {
        variable archives {}; variable sent {}; variable afters {}; variable count $how
        set ::acc user@test.example.com
        foreach k {PeekPageMax ForwardPageMax} { set ::tacky_message::$k 20 }
    }
    proc over {} { foreach k {PeekPageMax ForwardPageMax} { set ::tacky_message::$k 250 } }

    # Answer the oldest query not answered yet; 0 when there is none.
    proc one {} {
        variable archives; variable sent; variable afters; variable count
        update
        foreach s [$::_client conn get_written] {
            if {[dict get $s tag] ne "iq" || [xsearch $s query -ns urn:xmpp:mam:2] eq "" || [tacky_mam_answered $s]} continue
            set to [xsearch $s -get @to]
            set q [lindex [xsearch $s query -ns urn:xmpp:mam:2] 0]
            set qid [xsearch $q -get @queryid]
            dict set ::_tackyMamAnswered $qid 1
            set f {start ""}
            foreach n [xsearch $q x field] { dict set f [xsearch $n -get @var] [xsearch $n value -get body] }
            set hit {}
            foreach {id us msg} [dict getdef $archives $to {}] {
                if {[dict get $f start] ne "" && $us < [ParseTimestamp [dict get $f start]]} continue
                lappend hit [list $id $us $msg]
            }
            set all [llength $hit]
            set rsm [lindex [xsearch $q set -ns http://jabber.org/protocol/rsm] 0]
            set max [xsearch $rsm max -get body]
            set after [xsearch $rsm after -get body]
            set older [llength [xsearch $rsm before]]
            if {$after ne "" && $::meet::exact} {
                set hit [lmap h $hit { if {[lindex $h 0] <= $after} continue; set h }]
            } elseif {$after ne ""} { set hit [lrange $hit [lsearch -exact -index 0 $hit $after]+1 end] }
            set before [xsearch $rsm before -get body]
            if {$before ne ""} { set hit [lrange $hit 0 [lsearch -exact -index 0 $hit $before]-1] }
            set page [if {$older} {lrange $hit end-[expr {$max - 1}] end} else {lrange $hit 0 $max-1}]
            lappend afters [if {$older} {string cat -} else {string cat $after}]
            set ids [lmap h $page { lindex $h 0 }]
            lappend sent $ids
            set from [if {$to eq ""} {string cat $::acc} else {string cat $to}]
            foreach h $page {
                lassign $h id us msg
                $::_client mam onResultMessage [j message -from $from { j result -ns urn:xmpp:mam:2 -id $id -queryid $qid {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp [stamp $us]
                        j #as-is $msg
                    }
                } }]
            }
            $::_client iq feed [j iq -type result -id [dict get $s attrs id] {*}[if {$to ne ""} {list -from $to}] {
                j fin -ns urn:xmpp:mam:2 -complete [if {[llength $page] == [llength $hit]} {string cat true} else {string cat false}] {
                    j set -ns http://jabber.org/protocol/rsm {
                        if {[llength $ids]} { j first -body [lindex $ids 0]; j last -body [lindex $ids end] }
                        switch $count { whole { j count -body $all } page { j count -body [llength $page] } }
                    }
                }
            }]
            update
            return 1
        }
        return 0
    }
    proc serve {} { for {set i 0} {$i < 60 && [one]} {incr i} {} }
    # How many results came more than once.
    proc twice {} {
        variable sent
        set all [concat {*}$sent]
        expr {[llength $all] - [llength [lsort -unique $all]]}
    }
    proc bodies {{chat ""}} {
        variable who
        if {$chat eq ""} { set chat $who }
        lmap r [lsort -integer -index {1 1} [lmap r [$::_client message messagestore rows $chat] {
            if {[dict get $r kind] ne "message"} continue
            list row [list ts [dict get $r timestamp]] $r
        }]] { dict get [lindex $r 2] body }
    }
    # Signed in with line 0 read, then away.
    proc read {{how whole}} {
        variable who; variable room
        reset $how
        tacky_catchup_run {messages {}}
        $::_client conn fire_interrupted reset
        # (one chat a call)
        foreach {chat from body sid} [list $who $who/x "line 0" s0 $room?join $room/bob "said 0" r0] {
            $::_client message messagestore store [list [dict create timestamp [at 0] chat_jid $chat from_jid $from \
                body $body server_id [if {$::meet::exact} {string cat [at 0]} else {string cat $sid}] own_id "" raw_xml ""]]
        }
        line 0
        roomLine 0
    }
    proc back {} { $::_client conn fire_ready 0 }
    proc join {} {
        variable room
        $::_client muc join -jid $room -nick me
        $::_client conn feed [j presence -from $room/me {
            j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member; j status -code 110 }
        }]
    }
    proc holes {chat} { llength [$::_client message messagestore hole list $chat] }
    proc lines {from to {word line}} { lmap i [lseq $from to $to] { string cat "$word $i" } }
}
set meetEnv [tacky_env -mock conn -account user@test.example.com -bound-jid user@test.example.com/res \
    -extra-setup { $::_client setting set -key messages_from_strangers -value 1 } -extra-cleanup ::meet::over]

foreach {how most queries end} {whole 2 4 {s50 0} none 10 4 {s50 0} page 20 4 {s30 20}} {
    test catchup-meets-peek-nothing-twice-$how \
        "50 lines came while we were away, pages of 20, <count/> of $how: the walk reads the newest page's lines from memory once it is there, asks for what came since, and at most $most came twice" \
        {*}$meetEnv -body [string map [list @HOW@ $how @MOST@ $most] {
            ::meet::read @HOW@
            for {set i 1} {$i <= 50} {incr i} { ::meet::line $i }
            ::meet::back
            ::meet::serve
            list [expr {[::meet::twice] <= @MOST@ ? "ok" : [::meet::twice]}] [llength $::meet::sent] [lindex $::meet::afters end] \
                [llength [lindex $::meet::sent end]] \
                [expr {[::meet::bodies] eq [::meet::lines 0 50]}] [::meet::holes $::meet::who] [$::_client message accountwalk walkComplete]
        }] -result [list ok $queries {*}$end 1 0 1]
}

test catchup-meets-peek-an-edge-brought-again-is-no-page-more \
    {ejabberd's archive, which is asked from a microsecond before the cursor and so brings the cursor's own line again: the walk's pages, account's and room's, still reach the newest page's first line, and no whole page is asked for beside it} \
    {*}$meetEnv -body {
        set ::meet::exact 1
        ::meet::read
        for {set i 1} {$i <= 250} {incr i} { ::meet::line $i; ::meet::roomLine $i }
        ::meet::back
        ::meet::serve
        set out [list [lmap ids $::meet::sent { llength $ids }] [expr {[::meet::bodies] eq [::meet::lines 0 250]}]]
        set ::meet::sent {}
        ::meet::join
        ::meet::serve
        lappend out [lmap ids $::meet::sent { llength $ids }] \
            [expr {[::meet::bodies $::meet::room?join] eq [::meet::lines 0 250 said]}]
        set ::meet::exact 0
        set out
    } -result {{20 20 20 20 20 20 20 20 20 20 20 20 20 10 1} 1 {50 20 20 20 20 20 20 20 20 20 20 13 1} 1}

test catchup-meets-peek-what-came-since-is-read \
    {two lines archived while the walk runs, which never came live: the walk goes on after the newest page's last and brings them, last} \
    {*}$meetEnv -body {
        ::meet::read
        for {set i 1} {$i <= 50} {incr i} { ::meet::line $i }
        ::meet::back
        ::meet::one
        ::meet::line 51
        ::meet::one
        ::meet::line 52
        ::meet::serve
        list [expr {[::meet::bodies] eq [::meet::lines 0 52]}] [lindex $::meet::sent end] [::meet::holes $::meet::who]
    } -result {1 {s51 s52} 0}

test catchup-meets-peek-a-drop-between-goes-on-from-the-frontier \
    {the link goes as the walk has come up to the newest page and has it still to read again: the next stream's walk brings all, nothing twice in the chat} \
    {*}$meetEnv -body {
        ::meet::read
        for {set i 1} {$i <= 50} {incr i} { ::meet::line $i }
        ::meet::back
        # The peek and two pages, the second up to the peek, its answer's
        # own events not run yet.
        ::meet::one
        ::meet::one
        rename ::update ::meet::realUpdate
        proc ::update {args} {}
        try { ::meet::one } finally { rename ::update {}; rename ::meet::realUpdate ::update }
        $::_client conn fire_interrupted reset
        update
        ::meet::back
        ::meet::serve
        list [expr {[::meet::bodies] eq [::meet::lines 0 50]}] [::meet::holes $::meet::who] [$::_client message accountwalk walkComplete]
    } -result {1 0 1}

foreach {err held} {{database is locked} 1 {no such thing} 0} {
    test catchup-meets-peek-a-store-that-fails-the-page-kept-[lindex $err 0] \
        "filing the page kept fails once with '$err': the stream is held ($held) as for a stanza where the store failed, and the next one's walk brings all" \
        {*}$meetEnv -body [string map [list @ERR@ $err] {
            ::meet::read
            for {set i 1} {$i <= 50} {incr i} { ::meet::line $i }
            ::meet::back
            ::meet::one
            ::meet::one
            rename ::update ::meet::realUpdate
            proc ::update {args} {}
            try { ::meet::one } finally { rename ::update {}; rename ::meet::realUpdate ::update }
            set ::meet::held 0
            set ::meet::failed 0
            mock_rename ::tacky_message_archivepage filePage filePage.real
            mock_proc ::tacky_message_archivepage filePage {args} {
                if {[incr ::meet::failed] == 1} { error "@ERR@" }
                $self filePage.real {*}$args
            }
            mock_rename ::tacky_client HoldAcks HoldAcks.real
            mock_proc ::tacky_client HoldAcks {} { incr ::meet::held; $self HoldAcks.real }
            try { update } finally {
                foreach {type m} {::tacky_message_archivepage filePage ::tacky_client HoldAcks} {
                    mock_rename $type $m {}
                    mock_rename $type $m.real $m
                }
            }
            $::_client conn fire_interrupted reset
            update
            ::meet::back
            ::meet::serve
            list $::meet::held [expr {[::meet::bodies] eq [::meet::lines 0 50]}] [::meet::holes $::meet::who] \
                [$::_client message accountwalk walkComplete]
        }] -result [list $held 1 0 1]
}

test catchup-meets-peek-a-correction-on-the-newest-page-finds-its-line \
    {line 5 corrected twice, first on a page of the walk and last on the newest page: the last one stands} \
    {*}$meetEnv -body {
        ::meet::read
        set fix {{id body} { j message -type chat -from $::meet::who/x -to $::acc -id $id { j body -body $body; j replace -ns urn:xmpp:message-correct:0 -id m5 } }}
        for {set i 1} {$i <= 29} {incr i} { ::meet::line $i }
        ::meet::put "" s30 [::meet::at 30] [apply $fix e1 first]
        ::meet::put "" s31 [::meet::at 31] [apply $fix e2 last]
        for {set i 32} {$i <= 50} {incr i} { ::meet::line $i }
        ::meet::back
        ::meet::serve
        list [lindex [::meet::bodies] 5] [llength [::meet::bodies]] [expr {[::meet::twice] <= 2}]
    } -result {last 49 1}

# The ratchet's stand-in: what is sealed opens in its turn alone.
proc ::meet::ratchet {body} {
    mock_rename ::tacky_omemo decryptForwarded decryptForwarded.real
    mock_proc ::tacky_omemo decryptForwarded {msgNode {ts ""} {mode 0}} {
        if {[lindex [xsearch $msgNode encrypted] 0] eq ""} { return $msgNode }
        if {$mode eq "peek"} { return [$self SynthesisePlain $msgNode "" "" legacy {} "1001 keys" 1] }
        set word [xsearch $msgNode encrypted payload -get body]
        lappend ::meet::opened $word
        return [$self SynthesisePlain $msgNode "opened $word" "" legacy]
    }
    try { uplevel 1 $body } finally {
        mock_rename ::tacky_omemo decryptForwarded {}
        mock_rename ::tacky_omemo decryptForwarded.real decryptForwarded
    }
}
proc ::meet::sealed {to id i type from} {
    put $to $id [at $i] [j message -type $type -from $from -id m-$id {
        j encrypted -ns eu.siacs.conversations.axolotl {
            j header -sid 4242 { j key -rid 1 -body AAAA }
            j payload -body $i
        }
        j body -body "I sent you an OMEMO encrypted message"
    }]
}

test catchup-meets-peek-sealed-lines-open-in-their-turn \
    {sealed lines all through: the newest page keeps its own closed, and each is opened once, in the order of the archive} \
    {*}$meetEnv -body {
        set ::meet::opened {}
        ::meet::ratchet {
            ::meet::read
            for {set i 1} {$i <= 50} {incr i} { ::meet::sealed "" s$i $i chat $::meet::who/x }
            ::meet::back
            ::meet::serve
        }
        list [expr {$::meet::opened eq [lseq 1 to 50]}] [expr {[lrange [::meet::bodies] 1 end] eq [::meet::lines 1 50 opened]}] \
            [llength [$::_client message messagestore sealedRows]] [expr {[::meet::twice] <= 2}]
    } -result {1 1 0 1}

test catchup-meets-peek-a-room-asks-nothing-twice \
    {120 lines of a room came while we were away, its newest page of 50 read at the join: its walk reads up to them, then them from memory, and asks for what came since} \
    {*}$meetEnv -body {
        ::meet::read
        for {set i 1} {$i <= 120} {incr i} { ::meet::roomLine $i }
        ::meet::back
        ::meet::serve
        ::meet::join
        ::meet::serve
        list [::meet::twice] [lindex $::meet::afters end] [expr {[::meet::bodies $::meet::room?join] eq [::meet::lines 0 120 said]}] \
            [::meet::holes $::meet::room?join] [$::_client message roomwalks syncing $::meet::room?join]
    } -result {2 r120 1 0 0}

test catchup-meets-peek-a-room-asked-onward-goes-below-its-live-line \
    {a line came live and the phone locked; the next two, of the same second by the archive's whole-second stamps, are asked after it at the unlock: they stand below it} \
    {*}$meetEnv -body {
        ::meet::read
        ::meet::back
        ::meet::join
        ::meet::serve
        set us [expr {[clock microseconds] / 1000000 * 1000000}]
        set msg {{i} { j message -type groupchat -from $::meet::room/bob -id g$i {
            j body -body "said $i"
            j stanza-id -ns urn:xmpp:sid:0 -id r$i -by $::meet::room
        } }}
        $::_client conn feed [apply $msg 1]
        foreach i {1 2 3} { ::meet::put $::meet::room r$i $us [apply $msg $i] }
        # As the unlock's join has it, the room read to r1 by this session.
        oo::objdefine $::_client.message.roomwalks { method OnwardFrom {args} { return r1 }; export OnwardFrom }
        $::_client message roomwalks catchUp $::meet::room?join
        ::meet::serve
        list [lindex $::meet::afters end] [::meet::bodies $::meet::room?join]
    } -result {r1 {{said 0} {said 1} {said 2} {said 3}}}

cleanupTests
