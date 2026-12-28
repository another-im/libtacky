# Model-based fuzzer for the message catch-up and history: a simulated
# server (account archive, offline store, MAM paging, a room, live delivery)
# drives one client through random absences, drops, late or lost answers,
# trims and scrolls, its clock skewed from ours and its stamps whole seconds
# or not; under -moderate 1 the newest rows go from the archives too. At the
# end, after a fresh connect and every chat scrolled to its start, every
# archived message with a body must be stored, and each of our sends once.
# Lines of a chat out of the archive's order are counted, not failed
# (sim::inversions).
#
# test_catchup_fuzz.tcl runs the seeds that once lost messages. By hand,
# for a longer sweep (one line per losing seed, then a total):
#
#   tclsh9.0 tests/client/catchup_fuzz.tcl ?-from 1 -to 200? ?-events 80?
#       ?-skew US? ?-sec 0|1? ?-pages N? ?-moderate 0|1? ?-wake 0|1?
#       ?-fail P? ?-idless 0|1? ?-loose 0|1? ?-seed N -v 1?
#
# -skew fixes the server's clock offset in microseconds, -sec whole-second
# stamps, -pages MaxCatchupPages, -moderate 1 adds the moderated anchor
# (sim::moderate, sim::dropNewest; off, every seed replays as it did before
# they were added), -wake 1 the walks that start from a stamp of ours
# (sim::sleepWake: a process that slept, its link dead under it;
# sim::sendLost: a send of ours the stream took and the server never
# got, pending at the next connect) and the room archive's trims
# (sim::trimRoom) -- without them no walk ever started from a stamp, and
# a server clock behind ours could not cost a row there (RVL-TCL M1,
# L-RVL2); -seed N -v 1 replays one seed with its event log. The run's
# -ms N is an archive as Openfire's (monitoring plugin 2.8.0): stamps of a
# millisecond, a page `id past the cursor, in the order of the stamps, the
# first N`, the messages of one stamp in any order, and now and then one
# stamped a little before the one its id follows; with bursts (sim::burst)
# and the walks' pages of N (0, off).
# -fail P has each archive query refused with that chance (an error that says
# to try again, the link staying up), until the last connect; messages come in
# rushes too (sim::rush), several within a second and across a page's edge,
# and the link is known to have been alive up to each drop (0, off).
# -idless 1: a server that names no archive id on what it delivers live or
# from its offline store, so the store's newest rows have none and a walk's
# anchor lies below them. Whatever the setting, an anchor with a stamp and no
# id is an error (sim::anchored): a walk's place could not be kept then.
# -loose 1: the account says mam:2 and not sid:0, and some live messages
# carry an id that is not the archive's for them. By the seed an id it does
# not hold is answered with item-not-found, or by its number.
# -astray 1: with -ms and -loose, some cursors are answered from another
# message's place, the same one each time; the archive keeps its stamps, and
# the client's words for it are mam:2 alone.
# -count own|left|none: under -ms, <count/> is the size of the page, or of
# what is left after it, or is left out; -cap N: a page holds N messages at most, whatever was asked for.
# result counts the walks that did (fromStart). Environment, for digging into one seed: FUZZ_TRACE=<chat>
# prints its rows after each answer, FUZZ_DUMP=<chat> its rows and archive
# at the end, FUZZ_PROCS="<method> ..." traces the message module's,
# FUZZ_EXTRA=<file> is sourced before the run, FUZZ_LOG prints jlog.
#
# Time is virtual: both clocks start from a fixed epoch and move only as
# the model says, so a seed replays the same way each run.
set ::FUZZ_OPTS [dict create -from 1 -to 200 -seed "" -v 0 -events 80 -quiet 1]
if {![info exists ::FUZZ_LIB]} {
    foreach {k v} $argv { dict set ::FUZZ_OPTS $k $v }
    set argv {}
}
set tree [file normalize [file join [file dirname [info script]] .. ..]]
lappend auto_path [file join $tree tacky] {*}[glob -nocomplain -type d \
    [file join $tree _build ext *]] [file join $tree tests client] \
    [file join $tree tests driver]
if {[catch {package require tcltest}]} {
    foreach dir [::tcl::tm::path list] {
        foreach f [lsort [glob -nocomplain [file join $dir tcltest-*.tm]]] {
            if {![catch {source $f}]} break
        }
    }
}
namespace import ::tcltest::*
package require tacky::testhelpers
# Defined first, it stands in for the library's logger (log.tcl makes one
# only where none is): silent unless asked.
proc jlog {args} { if {[info exists ::env(FUZZ_LOG)]} { puts "JLOG $args" } }

set ::ACC user@test.example.com
set ::FULL $::ACC/res
set ::DOMAIN test.example.com
set ::CONTACTS {alice@example.com bob@example.com carol@example.com}
set ::ROOM room@muc.example.com
set ::ROOMCHAT room@muc.example.com?join
set ::NICKS {ann ben cat}

namespace eval sim {
    # 2026-01-01T00:00:00Z. Every read moves the client's clock on by a
    # microsecond, as a real one would between two reads; events move it
    # further (tick).
    variable epoch 1767225600000000
    variable now $epoch
    variable force {}       ;# -skew/-sec/-pages that override the seed's draw
    variable errors {}      ;# what went wrong besides a loss
    variable log {}
    variable verbose 0

    variable rng 1
    proc srand {s} { variable rng; set rng [expr {($s * 2654435761 + 7) % 2147483647}]; if {$rng == 0} {set rng 1} }
    proc rnd {} { variable rng; set rng [expr {($rng * 48271) % 2147483647}]; return $rng }
    proc pick {l} { lindex $l [expr {[rnd] % [llength $l]}] }
    proc chance {p} { expr {([rnd] % 10000) < $p * 10000} }
    proc between {a b} { expr {$a + [rnd] % ($b - $a + 1)} }

    proc say {args} { variable log; variable verbose; lappend log [join $args]; if {$verbose} { puts [join $args] } }
    proc fail {msg} { variable errors; say "ERROR $msg"; lappend errors $msg }
}

# The virtual clock stands in for ::clock only while a seed runs
# (sim::seed): a test runner timing the suite reads the real one.
proc sim::virtualClock {sub args} {
    switch -- $sub {
        microseconds { incr ::sim::now }
        milliseconds { expr {[incr ::sim::now] / 1000} }
        seconds { expr {[incr ::sim::now] / 1000000} }
        default { tailcall ::_realclock $sub {*}$args }
    }
}
proc sim::useClock {virtual} {
    if {$virtual} {
        rename ::clock ::_realclock
        rename ::sim::virtualClock ::clock
    } else {
        rename ::clock ::sim::virtualClock
        rename ::_realclock ::clock
    }
}

proc sim::reset {seed} {
    variable archive {}      ;# the account's archive: dicts, archive order
    variable roomArchive {}  ;# the room's
    variable offline {}      ;# messages the offline store holds for us
    variable online 0        ;# our client's stream up
    variable otherOnline 0   ;# another resource of ours online (no offline store)
    variable stream 0        ;# stream generation
    variable cursor 0        ;# how far into conn get_written we have read
    variable pending {}      ;# MAM queries written, not answered
    variable joined 0        ;# in the room on this stream
    variable kicked 0        ;# put out of the room until we rejoin
    variable sends {}        ;# {chat body} of our own sends
    variable flushLater 0    ;# the offline store flushes after the next answers
    variable seq 0
    variable bodyN 0
    variable errors {}
    variable log {}
    variable epoch; variable now $epoch
    variable lastTs; unset -nocomplain lastTs
    srand $seed
    # The server's clock is ours plus a skew.
    variable skew [pick {0 0 0 -2000000 2000000 -300000000 300000000 -3600000000 3600000000}]
    variable secondStamps [chance 0.5]
    variable pageCap [pick {3 5 10 50}]
    variable neverComplete [chance 0.15]
    variable stanzaIdLive [pick {1 1 1 0}]
    variable lateAnswers [chance 0.3]
    variable autoAnswer [pick {1 1 0.7 0.4}]
    variable maxPages [pick {1 2 5}]
    variable force
    if {[dict exists $force -skew]} { set skew [dict get $force -skew] }
    if {[dict exists $force -sec]} { set secondStamps [dict get $force -sec] }
    if {[dict exists $force -pages]} { set maxPages [dict get $force -pages] }
    variable moderating [dict getdef $force -moderate 0]
    variable waking [dict getdef $force -wake 0]
    variable fromStart 0
    variable milli [dict getdef $force -ms 0]
    variable bursting 0
    variable failing [dict getdef $force -fail 0]
    variable idless [dict getdef $force -idless 0]
    variable loose [dict getdef $force -loose 0]
    variable astray [dict getdef $force -astray 0]
    variable counts [dict getdef $force -count whole]
    variable cap [dict getdef $force -cap 0]
    variable strays {}       ;# {id of another's place, the ids taken for it}
    variable lenient 0
    if {$loose} { set lenient [chance 0.6] }
    if {$idless} { set stanzaIdLive 0 }
    variable rushing 0
    if {$milli} {
        set secondStamps 0
        set neverComplete 0
        set pageCap 250
    }
    set ::tacky_message::MaxCatchupPages $maxPages
    say "seed $seed skew $skew secStamps $secondStamps cap $pageCap neverComplete $neverComplete sidLive $stanzaIdLive late $lateAnswers auto $autoAnswer maxPages $maxPages"
}

# Time passes; the server's stamp for something happening now, never behind
# the last one.
proc sim::tick {} {
    variable now; variable skew; variable lastTs; variable bursting
    if {$bursting} {
        incr now [pick {0 100 300 800}]
        set lastTs [expr {max($now + $skew, [info exists lastTs] ? $lastTs : 0)}]
        return [expr {[chance 0.1] ? $lastTs - 1000 : $lastTs}]
    }
    variable rushing
    set step [pick [expr {$rushing ? {0 1000 20000} : {1000 50000 500000 2000000 60000000 3600000000}}]]
    if {[chance 0.2]} { set step 0 }
    incr now $step
    set ts [expr {$now + $skew}]
    if {[info exists lastTs] && $ts < $lastTs} { set ts $lastTs }
    set lastTs $ts
    return $ts
}

proc sim::stamp {us} {
    variable secondStamps; variable milli
    if {$milli} {
        return [string range [FormatTimestampISO [expr {$us / 1000000 * 1000000}]] 0 end-1].[format %03d \
            [expr {$us / 1000 % 1000}]]Z
    }
    if {$secondStamps} { set us [expr {$us / 1000000 * 1000000}] }
    FormatTimestampISO $us
}

proc sim::body {prefix} { variable bodyN; return $prefix-[incr bodyN] }

proc sim::feed {stanza} {
    if {[catch {$::_client conn feed $stanza} err]} { fail "feed: $err" }
}

proc sim::stanzaId {id by} {
    # (under -idless none, but the shape of an element stays)
    if {$::sim::idless} { return [j x -ns none] }
    j stanza-id -ns urn:xmpp:sid:0 -id $id -by $by
}
proc sim::delay {from ts} { j delay -ns urn:xmpp:delay -from $from -stamp [stamp $ts] }

# --- the account's archive ---------------------------------------------

# A message enters the archive.
proc sim::archiveMsg {from to body {originId ""} {msgId ""}} {
    variable archive; variable seq
    set id s[incr seq]
    set peer [expr {[string match $::ACC* $from] ? [jid bare $to] : [jid bare $from]}]
    if {$msgId eq ""} { set msgId m-$id }
    set m [dict create id $id ts [tick] from $from to $to body $body peer $peer \
        origin $originId msgid $msgId]
    lappend archive $m
    stray s $seq
    return $m
}

# Under -astray: message $n now and then stands for a span of ids around its
# own, of its archive (s or r).
proc sim::stray {which n} {
    variable astray; variable strays
    if {!$astray || ![chance 0.1]} return
    lappend strays [list $which$n [between [expr {$n - 40}] $n] [between $n [expr {$n + 40}]]]
}

proc sim::strayed {cursor} {
    variable strays
    if {![regexp {^([sr])([0-9]+)$} $cursor -> which n]} { return $cursor }
    foreach s $strays {
        lassign $s id from to
        if {[string index $id 0] ne $which || $n < $from || $n > $to} continue
        say "  $cursor taken for $id"
        return $id
    }
    return $cursor
}

# A 1:1 message as sent; one with no body is a chat marker.
proc sim::msgNode {m {extra {}}} {
    set body [dict get $m body]
    set origin [dict get $m origin]
    j message -from [dict get $m from] -to [dict get $m to] -type chat \
        -id [dict get $m msgid] {
        if {$body ne ""} { j body -body $body } else { j received -ns urn:xmpp:chat-markers:0 -id x }
        if {$origin ne ""} { j origin-id -ns urn:xmpp:sid:0 -id $origin }
        foreach e $extra { j #as-is $e }
    }
}

proc sim::contactSays {} {
    variable online; variable otherOnline; variable offline; variable stanzaIdLive
    set c [pick $::CONTACTS]
    variable loose
    if {$loose && $online && [chance 0.4]} { looseSays $c; return }
    set m [archiveMsg $c/phone $::ACC [expr {[chance 0.15] ? "" : [body msg]}]]
    say "contact [dict get $m id] $c [list [dict get $m body]] online=$online other=$otherOnline"
    if {$online} {
        set extra {}
        variable idless
        if {$stanzaIdLive || [chance 0.5] && !$idless} { lappend extra [stanzaId [dict get $m id] $::ACC] }
        feed [msgNode $m $extra]
    } elseif {!$otherOnline} {
        lappend offline $m
    }
}

# A live message with an id that is not the archive's for it (-loose).
proc sim::looseSays {c} {
    variable archive; variable bodyN; variable seq
    set others [lmap m $archive { if {[dict get $m peer] eq $c} continue; dict get $m id }]
    set id [pick [list s999999999 s0 [expr {[llength $others] ? [pick $others] : "s999999999"}]]]
    if {[chance 0.5]} {
        set m [archiveMsg $c/phone $::ACC [body msg]]
    } else {
        set m [dict create id kept-nowhere from $c/phone to $::ACC body "" origin "" msgid f-[incr seq]]
        dict set m body loose-$seq
    }
    say "contact [dict get $m id] $c carries $id"
    feed [msgNode $m [list [j stanza-id -ns urn:xmpp:sid:0 -id $id -by $::ACC]]]
}

# The account's disco#info under -loose.
proc sim::saysMam {} {
    variable loose; variable online
    if {!$loose || !$online} return
    $::_client message OnOwnFeatures [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info { j feature -var urn:xmpp:mam:2 }
    }]
}

proc sim::otherDeviceSends {} {
    variable online; variable otherOnline
    if {!$otherOnline} return
    set c [pick $::CONTACTS]
    set m [archiveMsg $::ACC/other $c [body own] [body o]]
    say "other-device [dict get $m id] to $c"
    if {!$online} return
    set inner [msgNode $m [list [stanzaId [dict get $m id] $::ACC]]]
    feed [j message -from $::ACC -to $::FULL -type chat {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 { j #as-is $inner }
        }
    }]
}

proc sim::toggleOther {} {
    variable otherOnline
    set otherOnline [expr {!$otherOnline}]
    say "other-online $otherOnline"
}

proc sim::flushOffline {} {
    variable offline; variable online
    if {!$online} return
    foreach m $offline {
        say "offline-deliver [dict get $m id]"
        feed [msgNode $m [list [delay $::DOMAIN [dict get $m ts]] \
            [stanzaId [dict get $m id] $::ACC]]]
        traceRows
    }
    set offline {}
}

# The archive's oldest few go.
proc sim::trim {} {
    variable archive
    if {[llength $archive] < 10} return
    set n [between 1 5]
    set archive [lrange $archive $n end]
    say "trim $n"
}

# A moderator removes the room's newest few (XEP-0425), or a contact's
# newest message goes from the account's archive: the archive forgets
# their ids, and a walk anchored on one is refused (item-not-found). No
# notice reaches the client: the worst case, its stored row stays the
# anchor.
proc sim::moderate {} {
    variable roomArchive
    if {![llength $roomArchive]} return
    set n [pick {1 1 1 2 3 12}]
    set gone [lmap m [lrange $roomArchive end-[expr {$n - 1}] end] {dict get $m id}]
    set roomArchive [lrange $roomArchive 0 end-$n]
    say "moderate room $gone"
}

proc sim::dropNewest {} {
    variable archive
    for {set i [expr {[llength $archive] - 1}]} {$i >= 0} {incr i -1} {
        set m [lindex $archive $i]
        if {[string match $::ACC* [dict get $m from]]} continue
        set archive [lreplace $archive $i $i]
        say "drop from the archive [dict get $m id]"
        return
    }
}

# The phone sleeps: what came in before the link died under it sits in the
# kernel's buffer and is read at the wake, stamped then; what came after
# reached only the archive (and the offline store, with no other device of
# ours online). The drop is noticed at the wake, the link last heard when
# the sleep began, so the next walk starts from before it (SuspectFromUs).
proc sim::sleepWake {} {
    variable online; variable now; variable joined; variable pending
    variable lateAnswers
    if {!$online} return
    set heardMs [expr {$now / 1000}]
    set buffered {}
    foreach _ [lrepeat [between 0 3] x] {
        lappend buffered [archiveMsg [pick $::CONTACTS]/phone $::ACC [body slept]]
    }
    say "sleep: [llength $buffered] buffered"
    # The link dies; what follows is the archive's alone.
    set online 0
    foreach _ [lrepeat [between 1 4] x] {
        if {[chance 0.7]} { contactSays } else { otherDeviceSends }
    }
    incr now [pick {600000000 3600000000 7200000000}]
    say "wake"
    # The buffer, read at the wake: no delay, our clock's stamp.
    foreach m $buffered {
        feed [msgNode $m [list [stanzaId [dict get $m id] $::ACC]]]
    }
    set joined 0
    if {!$lateAnswers} { set pending {} }
    $::_client conn set_heard $heardMs 1
    $::_client conn fire_disconnect slept
    $::_client conn set_heard [expr {$now / 1000}] 0
}

# A send of ours the stream took and the link lost: the server archives
# it (or not), nothing acks it, and the stream drops at once; it is
# pending at the next connect, and the walk starts from before it.
proc sim::sendLost {} {
    variable online; variable sends; variable joined; variable pending
    variable lateAnswers
    if {!$online} return
    set c [pick $::CONTACTS]
    set b [body lost]
    lappend sends [list $c $b]
    say "we send $c $b, the link drops"
    if {[catch {tacky message send -acc $::ACC -chat $c -body $b} err]} { fail "send: $err" }
    if {[chance 0.7]} { collect } else { variable cursor; set cursor [llength [$::_client conn get_written]] }
    set online 0
    set joined 0
    if {!$lateAnswers} { set pending {} }
    $::_client conn fire_disconnect lost
}

# --- our own sends ------------------------------------------------------

proc sim::weSend {} {
    variable sends
    set c [pick $::CONTACTS]
    set b [body send]
    lappend sends [list $c $b]
    say "we send $c $b"
    if {[catch {tacky message send -acc $::ACC -chat $c -body $b} err]} { fail "send: $err" }
}

# --- the room -----------------------------------------------------------

proc sim::roomMsgNode {m {extra {}}} {
    j message -from $::ROOM/[dict get $m nick] -to $::FULL -type groupchat \
        -id m-[dict get $m id] {
        j body -body [dict get $m body]
        foreach e $extra { j #as-is $e }
    }
}

proc sim::roomSays {} {
    variable roomArchive; variable seq; variable joined; variable online
    set m [dict create id r[incr seq] ts [tick] nick [pick $::NICKS] body [body room]]
    lappend roomArchive $m
    stray r $seq
    say "room [dict get $m id] online=$online joined=$joined"
    if {$online && $joined} {
        feed [roomMsgNode $m [list [stanzaId [dict get $m id] $::ROOM]]]
    }
}

# Join: our presence back, then the room's last few as its history; the
# client then asks the room's archive (DoMucCatchup).
proc sim::joinRoom {} {
    variable joined; variable online; variable roomArchive; variable kicked
    if {!$online || $joined} return
    set joined 1
    set kicked 0
    say "join room"
    $::_client muc join -jid $::ROOM -nick me
    variable astray
    if {$astray} { $::_client message OnMucRoomInfo -jid $::ROOM -info {fetched 1 archived 1 features urn:xmpp:mam:2} }
    feed [j presence -from $::ROOM/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
    set n [between 0 3]
    if {$n == 0} return
    foreach m [lrange $roomArchive end-[expr {$n - 1}] end] {
        feed [roomMsgNode $m [list [delay $::ROOM [dict get $m ts]] \
            [stanzaId [dict get $m id] $::ROOM]]]
    }
}

# The room archive's oldest few go.
proc sim::trimRoom {} {
    variable roomArchive
    if {[llength $roomArchive] < 10} return
    set n [between 1 5]
    set roomArchive [lrange $roomArchive $n end]
    say "trim room $n"
}

proc sim::kick {} {
    variable joined; variable kicked
    if {!$joined} return
    set joined 0
    set kicked 1
    say "kicked"
    feed [j presence -from $::ROOM/me -type unavailable {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role none -affiliation member
            j status -code 110
            j status -code 307
        }
    }]
}

# --- the stream ---------------------------------------------------------

# Without late answers, what was asked on the stream that dropped is never
# answered.
proc sim::disconnect {} {
    variable online; variable pending; variable lateAnswers; variable joined
    if {!$online} return
    say "disconnect (pending [llength $pending])"
    set online 0
    set joined 0
    if {!$lateAnswers} { set pending {} }
    variable failing; variable now
    if {$failing > 0} { $::_client conn set_heard [expr {$now / 1000}] 0 }
    $::_client conn fire_disconnect bench
}

proc sim::connect {} {
    variable online; variable stream; variable offline; variable kicked
    variable flushLater
    if {$online} return
    incr stream
    set online 1
    say "connect stream $stream (offline [llength $offline])"
    $::_client conn configure -bound-jid $::FULL
    $::_client conn fire_ready 0
    traceRows connect
    # Its answer before the archive's, or after some.
    variable loose; variable saysLate 0
    if {$loose} { if {[chance 0.5]} { saysMam } else { set saysLate 1 } }
    if {!$kicked && [chance 0.8]} { joinRoom }
    # The offline store, now or after the first answers.
    if {[chance 0.5]} { flushOffline } else { set flushLater 1 }
}

# --- the server answering MAM queries ----------------------------------

# What the client wrote since last time: our sends go into the archive, MAM
# queries wait to be answered (one written offline is lost).
proc sim::collect {} {
    variable cursor; variable pending; variable online; variable stream
    set w [$::_client conn get_written]
    for {} {$cursor < [llength $w]} {incr cursor} {
        set s [lindex $w $cursor]
        if {[dict get $s tag] eq "message" && $online
                && [xsearch $s -get @type] eq "chat"
                && [xsearch $s body -get body] ne ""} {
            set origin [xsearch $s origin-id -ns urn:xmpp:sid:0 -get @id]
            if {$origin eq ""} { set origin [xsearch $s -get @id] }
            set m [archiveMsg $::FULL [xsearch $s -get @to] \
                [xsearch $s body -get body] $origin [xsearch $s -get @id]]
            say "server archives our [dict get $m id] [dict get $m body]"
            continue
        }
        if {[dict get $s tag] ne "iq"} continue
        # XEP-0202: the server's clock, ours plus the skew.
        if {[xsearch $s time -ns urn:xmpp:time] ne "" && $online} {
            variable now; variable skew
            set utc [FormatTimestampISO [expr {$now + $skew}]]
            regsub {\.\d+Z$} $utc Z utc
            catch {$::_client iq feed [j iq -type result -id [dict get $s attrs id] -from $::DOMAIN {
                j time -ns urn:xmpp:time { j tzo -body Z; j utc -body $utc }
            }]}
            continue
        }
        if {[xsearch $s query -ns urn:xmpp:mam:2] eq ""} continue
        if {!$online} { say "query written offline dropped"; continue }
        lappend pending [list $s $stream]
    }
}

# A MAM query's terms, as a dict.
proc sim::parseQuery {iq} {
    set q [lindex [xsearch $iq query -ns urn:xmpp:mam:2] 0]
    set field {{q var} { xsearch $q x field @var $var value -get body }}
    set rsm http://jabber.org/protocol/rsm
    set max [xsearch $q set -ns $rsm max -get body]
    dict create \
        id [dict get $iq attrs id] \
        to [xsearch $iq -get @to] \
        qid [xsearch $q -get @queryid] \
        with [apply $field $q with] \
        start [apply $field $q start] \
        end [apply $field $q end] \
        max [expr {$max eq "" ? 50 : $max}] \
        hasBefore [llength [xsearch $q set -ns $rsm before]] \
        before [xsearch $q set -ns $rsm before -get body] \
        after [xsearch $q set -ns $rsm after -get body]
}

# The page a query gets: {ok page complete}, or {error item-not-found} for
# a cursor the archive no longer holds.
proc sim::selectPage {room query} {
    variable archive; variable roomArchive; variable pageCap; variable neverComplete
    dict with query {}
    set sel {}
    foreach m [expr {$room ? $roomArchive : $archive}] {
        if {!$room && $with ne "" && [dict get $m peer] ne [jid bare $with]} continue
        if {$start ne "" && [dict get $m ts] < [ParseTimestamp $start]} continue
        if {$end ne "" && [dict get $m ts] > [ParseTimestamp $end]} continue
        lappend sel $m
    }
    set n [expr {min($max, $pageCap)}]
    if {$::sim::milli} { return [milliPage $sel $after $hasBefore $before $n] }
    set ids [lmap m $sel {dict get $m id}]
    if {$after ne ""} {
        set i [lsearch -exact $ids $after]
        if {$i < 0 && $::sim::lenient} {
            # Its number's place, held or not.
            if {[string range $after 1 end] > [string range [expr {[llength $ids] ? [lindex $ids end] : "s0"}] 1 end]} {
                return {ok {} 1}
            }
            return [list ok [lrange $sel 0 $n-1] [expr {$n >= [llength $sel]}]]
        }
        if {$i < 0} { return {error item-not-found} }
        set page [lrange $sel $i+1 $i+$n]
        set complete [expr {$i + $n >= [llength $sel] - 1}]
    } elseif {$hasBefore && $before ne ""} {
        set i [lsearch -exact $ids $before]
        if {$i < 0 && $::sim::lenient} { set i [expr {$before eq "s0" ? 0 : [llength $ids]}] }
        if {$i < 0} { return {error item-not-found} }
        set lo [expr {max(0, $i - $n)}]
        set page [lrange $sel $lo $i-1]
        set complete [expr {$lo == 0}]
    } elseif {$hasBefore} {
        set lo [expr {max(0, [llength $sel] - $n)}]
        set page [lrange $sel $lo end]
        set complete [expr {$lo == 0}]
    } else {
        set page [lrange $sel 0 $n-1]
        set complete [expr {$n >= [llength $sel]}]
    }
    if {$neverComplete} { set complete 0 }
    list ok $page $complete
}

# A message's place in what the archive answers under -ms, as one number: its
# millisecond, and in that an order of the archive's own.
proc sim::milliKey {m} {
    regexp {[0-9]+$} [dict get $m id] d
    expr {([dict get $m ts] / 1000) * 101 + $d * 48271 % 101}
}

# selectPage under -ms: `where id > after (or < before) order by stamp
# limit n`, the ties of a millisecond by an order of their own, `complete`
# when no id lies past the page's own edge.
proc sim::milliPage {sel after hasBefore before n} {
    set num {{m} { regexp {[0-9]+$} [dict get $m id] d; return $d }}
    set cursor [expr {$after ne "" ? $after : $before}]
    if {$cursor ne ""} {
        set cursor [strayed $cursor]
        if {$cursor ni [lmap m $sel {dict get $m id}]} { return {error item-not-found} }
        regexp {[0-9]+$} $cursor c
    }
    set past {{sel num after hasBefore c} {
        lmap m $sel {
            if {$c ne "" && ($after ? [apply $num $m] <= $c : [apply $num $m] >= $c)} continue
            set m
        }
    }}
    set fwd [expr {!$hasBefore}]
    set rows [lmap m [apply $past $sel $num $fwd $hasBefore [expr {$cursor ne "" ? $c : ""}]] {
        list [milliKey $m] $m
    }]
    set rows [lsort -integer -index 0 $rows]
    set page [lmap r [expr {$fwd ? [lrange $rows 0 $n-1] : [lrange $rows end-[expr {$n - 1}] end]}] { lindex $r 1 }]
    set edge [lindex $page [expr {$fwd ? "end" : 0}]]
    set more [expr {$edge eq "" ? {} : [apply $past $sel $num $fwd $hasBefore [apply $num $edge]]}]
    list ok $page [expr {![llength $more]}] [llength $rows]
}

# A burst under -ms: one contact, or the room, writes some at once.
proc sim::burst {} {
    variable milli; variable bursting
    if {!$milli} return
    set what [pick {contactSays roomSays roomSays}]
    [string cat sim:: $what]
    set bursting 1
    for {set i [between 3 25]} {$i > 0} {incr i -1} { [string cat sim:: $what] }
    set bursting 0
}

# A rush under -fail: messages of the contacts, or the room's, a few to the
# second, most of them while we are away.
proc sim::rush {} {
    variable rushing; variable online
    if {$online && [chance 0.7]} { disconnect }
    set rushing 1
    for {set i [between 4 24]} {$i > 0} {incr i -1} { [pick {contactSays contactSays contactSays roomSays}] }
    set rushing 0
}

# Answer the $idx'th pending query: its results, then its <fin/>.
proc sim::answerOne {idx} {
    variable pending; variable stream
    lassign [lindex $pending $idx] iq st
    set pending [lreplace $pending $idx $idx]
    set query [parseQuery $iq]
    dict with query {}
    set room [expr {$to ne "" && $to ne $::ACC}]
    set from [expr {$to ne "" ? [list -from $to] : {}}]
    variable failing
    if {$failing > 0 && [chance $failing]} {
        say "answer $id refused (to=$to with=$with after=$after before=$before)"
        catch {$::_client iq feed [j iq -type error -id $id {*}$from {
            j error -type wait { j internal-server-error -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]}
        return
    }
    variable counts; variable cap
    if {$cap && [string is integer -strict $max] && $max > $cap} { dict set query max $cap }
    lassign [selectPage $room $query] status page complete count
    if {$count ne "" && $status ne "error"} {
        switch -- $counts { own { set count [llength $page] } left { incr count -[llength $page] } none { set count "" } }
    }
    if {$status eq "error"} {
        say "answer $id error $page (with=$with after=$after before=$before)"
        catch {$::_client iq feed [j iq -type error -id $id {*}$from {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]}
        return
    }
    say "answer $id to=$to max=$max with=$with start=$start end=$end before=[expr {$hasBefore ? "<$before>" : "-"}] after=$after -> [llength $page] [lmap m $page {dict get $m id}] complete=$complete stale=[expr {$st != $stream}]"
    set wrapFrom [expr {$room ? $::ROOM : $::ACC}]
    foreach m $page {
        set node [expr {$room ? [roomMsgNode $m] : [msgNode $m]}]
        set result [j result -ns urn:xmpp:mam:2 -queryid $qid -id [dict get $m id] {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [stamp [dict get $m ts]]
                j #as-is $node
            }
        }]
        if {[catch {$::_client mam onResultMessage [j message -from $wrapFrom -to $::FULL {
            j #as-is $result
        }]} e]} { fail "result: $e" }
    }
    set ids [lmap m $page {dict get $m id}]
    if {[catch {$::_client iq feed [j iq -type result -id $id {*}$from {
        j fin -ns urn:xmpp:mam:2 -complete [expr {$complete ? "true" : "false"}] {
            j set -ns http://jabber.org/protocol/rsm {
                if {[llength $ids]} { j first -body [lindex $ids 0]; j last -body [lindex $ids end] }
                if {$count ne ""} { j count -body $count }
            }
        }
    }]} e]} { fail "fin: $e" }
    traceRows
}

# Answer what is pending, each with probability $p (1: all, until the
# client asks nothing more). Nothing is answered while offline.
proc sim::pump {{p 1}} {
    variable pending; variable online
    for {set round 0} {$round < 2000} {incr round} {
        update
        collect
        if {![llength $pending]} return
        set did 0
        for {set i 0} {$i < [llength $pending]} {} {
            if {$online && ($p >= 1 || [chance $p])} {
                answerOne $i
                set did 1
                update
                collect
            } else { incr i }
        }
        if {!$did} return
    }
    fail "pump runaway"
}

# --- scrolling ----------------------------------------------------------

# One history page, the server answering as it is asked.
proc sim::history {chat args} {
    variable answer ""
    tacky message history -acc $::ACC -chat $chat {*}$args \
        -command [list apply {{r} { set ::sim::answer [list ok $r] }}] \
        -onerror [list apply {{e} { set ::sim::answer [list err $e] }}]
    for {set k 0} {$k < 500 && $answer eq ""} {incr k} { pump 1; update }
    return $answer
}

proc sim::scrollChat {chat {maxSteps 100000}} {
    traceRows "scroll $chat"
    # What stands above the newest row comes a page each time the chat is
    # opened.
    for {set k 0} {$maxSteps > 1000 && $k < 200
            && [$::_client message messagestore hole above $chat] ne ""} {incr k} {
        history $chat -limit 20
        pump 1
    }
    lassign [history $chat -limit 20] st r
    for {set k 0} {$k < $maxSteps && $st eq "ok" && [llength $r]} {incr k} {
        lassign [history $chat -before [dict get [lindex $r 0] timestamp] -limit 20] st r
    }
}

proc sim::scrollSome {} {
    variable online
    if {!$online} return
    set c [pick $::CONTACTS]
    set n [between 1 3]
    say "scroll $c $n"
    scrollChat $c $n
}

# --- the check ----------------------------------------------------------

# A chat's rows, holes too, in the store's order.
proc sim::rows {chat} { $::_client message messagestore rows $chat }

# What each row in a chat's order is: its stanza id, or H for a hole.
proc sim::shape {chat} {
    lmap r [rows $chat] {expr {[dict get $r kind] eq "hole" ? "H" : [dict get $r server_id]}}
}

# "chat|body" -> how many message rows hold it.
proc sim::stored {} {
    set have [dict create]
    foreach r [$::_client message messagestore rows] {
        if {[dict get $r kind] ne "message"} continue
        dict incr have "[dict get $r chat_jid]|[dict get $r body]"
    }
    return $have
}

# Why a lost message is lost: where it falls among the chat's stored rows
# (top, middle, bottom), whether a hole row lies between its stored
# neighbours in archive order, and whether those two are inverted.
proc sim::classify {m} {
    variable archive
    set chat [dict get $m peer]
    set order [shape $chat]
    set i [lsearch -exact [lmap x $archive {dict get $x id}] [dict get $m id]]
    set at {}
    foreach {from step} [list [expr {$i - 1}] -1 [expr {$i + 1}] 1] {
        set found -1
        for {set k $from} {$k >= 0 && $k < [llength $archive]} {incr k $step} {
            set x [lindex $archive $k]
            if {[dict get $x peer] ne $chat} continue
            set found [lsearch -exact $order [dict get $x id]]
            if {$found >= 0} break
        }
        lappend at $found
    }
    lassign $at lo hi
    set a [expr {$lo < 0 ? -1 : min($lo, $hi < 0 ? $lo : $hi)}]
    set b [expr {$hi < 0 ? [llength $order] : max($lo, $hi)}]
    set holes [llength [lsearch -all -exact [lrange $order $a+1 $b-1] H]]
    set where [expr {$hi < 0 ? "top" : ($lo < 0 ? "bottom" : "middle")}]
    append where [expr {$holes ? "-hole" : "-NOHOLE"}]
    if {$lo >= 0 && $hi >= 0 && $lo > $hi} { append where -inverted }
    return $where
}

# What is lost: archived messages with a body not stored, and sends not
# stored exactly once (the archive's copy taken as the same).
proc sim::check {} {
    variable archive; variable roomArchive; variable sends
    set have [stored]
    set lost {}
    foreach m $archive {
        set b [dict get $m body]
        if {$b eq ""} continue
        set chat [dict get $m peer]
        if {![dict exists $have "$chat|$b"]} { lappend lost [dict get $m id]:$chat:$b:[classify $m] }
    }
    foreach m $roomArchive {
        if {![dict exists $have "$::ROOMCHAT|[dict get $m body]"]} {
            lappend lost [dict get $m id]:room:[dict get $m body]
        }
    }
    foreach s $sends {
        lassign $s c b
        set n [dict getdef $have "$c|$b" 0]
        if {$n != 1} { lappend lost "send:$c:$b:x$n" }
    }
    return $lost
}

# How many lines of the 1:1 chats stand above the line before them: the
# nearest stored one that both came to the archive earlier and is answered
# earlier by it. Under -ms the two orders differ within a millisecond (and by
# one, for a line stamped back), and neither is wrong there: a client shows
# what it read live in the first and what it paged in the second.
proc sim::inversions {} {
    variable archive; variable milli
    set bad 0
    foreach c $::CONTACTS {
        set order [shape $c]
        set before {}
        foreach m $archive {
            if {[dict get $m peer] ne $c} continue
            set p [lsearch -exact $order [dict get $m id]]
            if {$p < 0} continue
            set key [expr {$milli ? [milliKey $m] : 0}]
            foreach x [lreverse $before] {
                lassign $x xp xkey xid
                if {$xkey > $key} continue
                if {$p < $xp} { incr bad; say "INVERSION $c $xid [dict get $m id]" }
                break
            }
            lappend before [list $p $key [dict get $m id]]
        }
    }
    return $bad
}

# --- debugging hooks ----------------------------------------------------

proc sim::traceRows {{why ""}} {
    if {![info exists ::env(FUZZ_TRACE)]} return
    say "   rows $::env(FUZZ_TRACE) $why: [shape $::env(FUZZ_TRACE)]"
}

proc sim::traceProcs {} {
    if {[info exists ::env(FUZZ_EXTRA)]} { uplevel #0 [list source $::env(FUZZ_EXTRA)] }
    if {![info exists ::env(FUZZ_PROCS)]} return
    foreach m $::env(FUZZ_PROCS) {
        set type ""
        foreach t [list ::tacky_message {*}[info commands ::tacky_message_*]] {
            if {[info object isa class $t] && $m in [info class methods $t -private]} { set type $t }
        }
        if {$type eq ""} { puts "NOPROC $m"; continue }
        mock_trace add $type $m enter [list apply {{m cmd op} { puts "ENTER $m [string range [lrange $cmd 4 end] 0 400]" }} $m]
        mock_trace add $type $m leave [list apply {{m cmd code res op} { puts "LEAVE $m code=$code [string range $res 0 200]" }} $m]
    }
}

proc sim::dump {} {
    variable archive
    if {![info exists ::env(FUZZ_DUMP)]} return
    set c $::env(FUZZ_DUMP)
    puts "DUMP $c"
    foreach r [rows $c] {
        puts "  [dict get $r timestamp] [dict get $r kind] [dict get $r server_id] [dict get $r body]"
    }
    foreach m $archive {
        if {[dict get $m peer] eq $c} { puts "  ARCH [dict get $m id] [dict get $m ts] [dict get $m body]" }
    }
}

# --- a run --------------------------------------------------------------

# What can happen between two answers, with its weight.
set ::sim::events {
    40 contactSays
    10 otherDeviceSends
     6 toggleOther
    10 disconnect
    10 connect
     2 trim
     5 scrollSome
     4 flushOffline
     5 roomSays
     2 weSend
     1 kick
     2 joinRoom
}
# Under -moderate 1 (sim::reset).
set ::sim::moderateEvents {
     3 moderate
     2 dropNewest
}
# Under -wake 1.
set ::sim::wakeEvents {
     4 sleepWake
     3 sendLost
     1 trimRoom
}

proc sim::nextEvent {} {
    variable events; variable moderateEvents; variable moderating
    variable wakeEvents; variable waking
    set all [expr {$moderating ? [concat $events $moderateEvents] : $events}]
    if {$waking} { set all [concat $all $wakeEvents] }
    if {$::sim::milli} { lappend all 12 burst }
    if {$::sim::failing > 0} { lappend all 8 rush }
    set total 0
    foreach {w e} $all { incr total $w }
    set r [expr {[rnd] % $total}]
    foreach {w e} $all {
        if {$r < $w} { return $e }
        incr r -$w
    }
}

# The anchor a walk was given: with a stamp it has the archive's id.
proc sim::anchored {cmd code res op} {
    lassign $res jid sid ts
    if {$code == 0 && $ts ne "" && $sid eq "" && !$::sim::loose} { fail "an anchor at $ts of $jid with no id" }
}

proc sim::settle {} {
    pump 1
    for {set i 0} {$i < 5} {incr i} { update; pump 1 }
}

proc sim::run {seed nEvents} {
    variable autoAnswer; variable flushLater; variable loose
    reset $seed
    traceProcs
    # The walks from a stamp of ours (messages/message/sync/accountwalk.tcl CatchupFromStart), the
    # account's: counted, so a sweep shows it reached them.
    mock_trace add ::tacky_message_accountwalk CatchupFromStart enter \
        [list apply {{args} { incr ::sim::fromStart }}]
    mock_trace add ::tacky_message_accountwalk CatchupAnchor leave sim::anchored
    foreach c $::CONTACTS {
        catch {tacky omemo setEnabled -acc $::ACC -jid $c -value 0}
    }
    connect
    pump 1
    for {set e 0} {$e < $nEvents} {incr e} {
        [nextEvent]
        pump $autoAnswer
        if {$flushLater} { set flushLater 0; flushOffline }
        variable saysLate
        if {$loose && $saysLate} { set saysLate 0; saysMam; pump $autoAnswer }
    }
    variable failing 0
    # A fresh connect with everything answered, then the user scrolls every
    # chat to its start, twice (a fill the first pass set going may have
    # answered since).
    disconnect
    variable pending {}
    connect
    joinRoom
    flushOffline
    saysMam
    settle
    foreach pass {1 2} {
        foreach c [concat $::CONTACTS [list $::ROOMCHAT]] { scrollChat $c }
        settle
    }
    dump
}

# One seed in a fresh environment, under $force's -skew/-sec/-pages:
# {lost {...} inversions N}, lost listing what is missing and any error.
proc sim::seed {seed nEvents {force {}}} {
    set ::sim::force $force
    set sizes [list $::tacky_message::ForwardPageMax $::tacky_message::PeekPageMax]
    if {[dict getdef $force -ms 0]} {
        set ::tacky_message::ForwardPageMax [dict get $force -ms]
        set ::tacky_message::PeekPageMax [dict get $force -ms]
    }
    sim::useClock 1
    try {
        set tenv [tacky_env -mock conn -account $::ACC]
        uplevel #0 [dict get $tenv -setup]
        if {[catch {sim::run $seed $nEvents} err]} {
            set lost [list ERROR $err $::errorInfo]
            set inv 0
        } else {
            set lost [sim::check]
            set inv [sim::inversions]
        }
        # A fault (messagestore Fault) is a finding of its own, each one
        # the seed met; the run went on past it, as a user's would.
        foreach f [tacky_messagestore TakeFaults] {
            lappend lost [list FAULT [dict get $f what] [dict get $f error]]
            if {$::sim::verbose} { puts "FAULT [dict get $f trace]" }
        }
        uplevel #0 [dict get $tenv -cleanup]
    } finally {
        lassign $sizes ::tacky_message::ForwardPageMax ::tacky_message::PeekPageMax
        sim::useClock 0
        catch {mock_trace remove ::tacky_message_accountwalk CatchupFromStart enter \
            [list apply {{args} { incr ::sim::fromStart }}]}
        catch {mock_trace remove ::tacky_message_accountwalk CatchupAnchor leave sim::anchored}
    }
    dict create lost [concat $lost $::sim::errors] inversions $inv fromStart $::sim::fromStart
}

interp bgerror {} [list apply {{msg opts} {
    lappend ::sim::errors "bg: $msg"
    if {$::sim::verbose} { puts "BGERROR $msg [dict get $opts -errorinfo]" }
}}]
if {[info exists ::FUZZ_LIB]} return

set opts $::FUZZ_OPTS
set ::sim::verbose [dict get $opts -v]
set force [dict filter $opts key -skew -sec -pages -moderate -wake -ms -fail -idless -loose -astray -count -cap]
set seeds [expr {[dict get $opts -seed] ne "" ? [list [dict get $opts -seed]] \
    : [lseq [dict get $opts -from] [dict get $opts -to]]}]
set fails 0
set fromStartTotal 0
set invTotal 0
set invSeeds 0
foreach seed $seeds {
    set res [sim::seed $seed [dict get $opts -events] $force]
    set lost [dict get $res lost]
    set inv [dict get $res inversions]
    incr fromStartTotal [dict get $res fromStart]
    if {$inv} { incr invTotal $inv; incr invSeeds; puts "seed $seed order-inversions $inv" }
    if {[llength $lost]} {
        incr fails
        puts "SEED $seed LOST [llength $lost]: [lrange $lost 0 5]"
        if {$::sim::verbose} { puts [join $::sim::log \n] }
    } elseif {![dict get $opts -quiet]} { puts "seed $seed ok" }
}
puts "done: [llength $seeds] seeds, $fails with loss or errors; order: $invTotal inversions in $invSeeds seeds; walks from a stamp: $fromStartTotal"
