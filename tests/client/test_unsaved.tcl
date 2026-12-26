# The store fails while a stanza that came is handled (client.tcl StoreFailed):
# nothing the store does not have is acked, so the server delivers it again;
# and one that fails for good holds nothing up.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
namespace eval ::un {
    variable BOB bob@example.com
    # stanza-id -> {how often still, the store's words}
    variable Fail {}
    variable Said {}
    # stanza-id -> the errorcode it fails with
    variable Codes {}
}
set common [tacky_env -mock conn -account $acc -extra-setup {
    interp alias {} ::c {} $::_client
    [c cget -owner] setting set -key notify_delay_ms -value 0
    c roster StoreItem [j item -jid $::un::BOB -subscription both]
    c conn configure -bound-jid $::acc/res
    set ::un::Fail {}
    set ::un::Said {}
    set ::un::Codes {}
    tacky listen message <New> {apply {{ev} { lappend ::un::Said new }}}
    tacky listen notify <Notify> {apply {{ev} { lappend ::un::Said alert }}}
    mock_rename ::tacky_messagestore reconcile reconcile.real
    mock_proc ::tacky_messagestore reconcile {chat sid args} {
        if {[dict exists $::un::Fail $sid]} {
            lassign [dict get $::un::Fail $sid] left words
            if {$left > 0} {
                dict set ::un::Fail $sid [list [expr {$left - 1}] $words]
                # (What the stanza wrote before it failed goes with it.)
                [$::_client store] submit [list [::tacky::core::storage::op_module_put_text \
                    [$::_client account_id] unsaved half $sid]]
                return -code error -errorcode [dict getdef $::un::Codes $sid NONE] $words
            }
        }
        $self reconcile.real $chat $sid {*}$args
    }
} -extra-cleanup {
    mock_rename ::tacky_messagestore reconcile {}
    mock_rename ::tacky_messagestore reconcile.real reconcile
    interp alias {} ::c {}
    ::tacky_messagestore TakeFaults
}]

proc ::un::msg {sid body args} {
    j message -from $::un::BOB/p -to $::acc/res -type chat -id o-$sid {
        j body -body $body
        j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::acc
        foreach el $args { j #as-is $el }
    }
}
proc ::un::feed {args} { foreach m $args { catch {c conn feed $m} } }
proc ::un::commit {} { update idletasks; update }
# Each row: its words, or `fault`.
proc ::un::rows {{chat ""}} {
    if {$chat eq ""} { set chat $::un::BOB }
    lmap r [c message messagestore rows $chat] {
        if {[dict get $r kind] ne "message"} continue
        if {[dict getdef [dict getdef $r notice {}] type ""] eq "fault" || [dict exists $r fault]} { string cat fault } else { dict get $r body }
    }
}
proc ::un::half {} { [c store] module_get_text [c account_id] unsaved half }
set ::un::LOCKED "database is locked"

test unsaved-a-message-the-store-failed-is-not-acked-and-comes-again \
    {the store locked for one read, well again by the commit: the message is not acked, what it had written is taken back, and delivered again on the resumed stream it is one row, told and alerted for once, and acked} \
    {*}$common -body {
        c conn fire_ready 1
        set before [c conn get_durables]
        dict set ::un::Fail s1 [list 1 $::un::LOCKED]
        ::un::feed [::un::msg s1 one]
        ::un::commit
        set out [list [::un::rows] [::un::half] [c ackHeld] $::un::Said]
        # Nothing later acks it either.
        set held [c conn get_durables]
        ::un::feed [::un::msg s2 two]
        ::un::commit
        lappend out [expr {[c conn get_durables] - $held}]
        c conn fire_disconnect lost
        c conn fire_ready 1
        ::un::feed [::un::msg s1 one] [::un::msg s2 two]
        ::un::commit
        lappend out [lsort [::un::rows]] [lsort $::un::Said] [expr {[c conn get_durables] > $held}]
    } -result {{} {} 1 {} 0 {one two} {alert alert new new} 1}

test unsaved-the-burst-around-it-is-kept-once \
    {one message of a burst of three fails: the one before it is stored and acked, the one after it stored; both delivered again with it are told no second time} \
    {*}$common -body {
        c conn fire_ready 1
        set before [c conn get_durables]
        dict set ::un::Fail s2 [list 1 $::un::LOCKED]
        ::un::feed [::un::msg s1 one] [::un::msg s2 two]
        set out [list [expr {[c conn get_durables] - $before}]]
        ::un::feed [::un::msg s3 three]
        ::un::commit
        lappend out [expr {[c conn get_durables] - $before}] [::un::rows]
        c conn fire_disconnect lost
        c conn fire_ready 1
        ::un::feed [::un::msg s2 two] [::un::msg s3 three]
        ::un::commit
        lappend out [lsort [::un::rows]] [lsort $::un::Said]
    } -result {1 1 {one three} {one three two} {alert alert alert new new new}}

test unsaved-a-fresh-login-reads-it-from-the-archive \
    {the stream is not resumed: the catch-up starts below the message the store failed, not at what was stored after it for minutes, and it is one row} \
    {*}$common -body {
        tacky::clock freeze
        try {
            # A new account's first reading of the archive, over.
            set archive [list s0 [tacky::clock microseconds] [::un::msg s0 n0]]
            c conn fire_ready 0
            tacky_mam_serve $archive
            dict set ::un::Fail s2 [list 1 $::un::LOCKED]
            for {set i 1} {$i < 150} {incr i} {
                tacky::clock advance 10000
                lappend archive s$i [tacky::clock microseconds] [::un::msg s$i "n$i"]
                ::un::feed [::un::msg s$i "n$i"]
            }
            ::un::commit
            set out [list [llength [::un::rows]]]
            c conn fire_disconnect lost
            tacky::clock advance 1000
            c conn fire_ready 0
            tacky_mam_serve $archive
            lappend out [llength [::un::rows]] [llength [lsearch -all -exact [::un::rows] n2]]
        } finally { tacky::clock thaw }
    } -result {149 150 1}

test unsaved-a-room-s-next-walk-starts-below-it \
    {a room's message the store failed: the room's next walk starts after the newest row it has now} \
    {*}$common -body {
        set room room@conf.example.com
        c message messagestore store [list [dict create timestamp 1709294400000000 chat_jid $room?join from_jid $room \
            from_resource ann body hi server_id r1 own_id "" origin_id "" raw_xml "" server_status ""]]
        c bookmarks StoreItem $room [j item -id $room { j conference -ns urn:xmpp:bookmarks:1 -name R }]
        c message KeepLostStarts [c message LostStarts [list $room/ann] 0]
        c message messagestore store [list [dict create timestamp 1709294500000000 chat_jid $room?join from_jid $room \
            from_resource ann body later server_id r3 own_id "" origin_id "" raw_xml "" server_status ""]]
        c message MucWalkStart $room?join
    } -result {mode after value r1 sweepFloor 1709294400000000}

# A whole burst whose commit fails: MSGS, then the commit.
proc ::un::lose {msgs} {
    set db [[c store] db]
    ::un::feed {*}$msgs
    set ::un::refused 1
    $db commit_hook {expr {[incr ::un::refused -1] >= 0}}
    ::un::commit
    $db commit_hook {}
}
proc ::un::mark {{chat ""}} { lindex [c message LostStart $chat] 1 }

foreach {what again} {at-once 0 with-the-next-burst 1} {
test unsaved-a-lost-burst-is-read-from-the-archive-$what \
    {a burst's commit fails, a later message is stored, and the stream is not resumed: the walk starts below the burst, each is one row, and the start is forgotten once it is read} \
    {*}$common -body [string map [list @AGAIN@ $again] {
        tacky::clock freeze
        try {
            set archive [list s0 [tacky::clock microseconds] [::un::msg s0 n0]]
            c conn fire_ready 0
            tacky_mam_serve $archive
            for {set i 1} {$i < 150} {incr i} {
                tacky::clock advance 10000
                lappend archive s$i [tacky::clock microseconds] [::un::msg s$i n$i]
            }
            set msgs [lmap {id - m} $archive {set m}]
            if {@AGAIN@} {
                # The store refuses the start as well, until the next burst.
                set db [[c store] db]
                ::un::feed {*}[lrange $msgs 1 2]
                $db commit_hook {expr 1}
                ::un::commit
                $db commit_hook {}
                set out [list [::un::mark]]
            } else {
                ::un::lose [lrange $msgs 1 2]
                set out [list [::un::mark]]
            }
            foreach m [lrange $msgs 3 end] { ::un::feed $m }
            ::un::commit
            lappend out [::un::mark] [llength [::un::rows]]
            c conn fire_disconnect lost
            tacky::clock advance 1000
            c conn fire_ready 0
            tacky_mam_serve $archive
            set rows [::un::rows]
            lappend out [llength $rows] [llength [lsort -unique $rows]] [::un::mark]
        } finally { tacky::clock thaw }
    }] -result [list [expr {$again ? "" : "s0"}] s0 148 150 150 {}]
}

test unsaved-two-lost-bursts-keep-the-lower-start \
    {a burst is lost, a later one stored, another lost: the start stays below the first; one stanza the store failed inside a burst that is lost then does not count the burst's own rows} \
    {*}$common -body {
        c conn fire_ready 0
        tacky_mam_serve [list s0 [tacky::clock microseconds] [::un::msg s0 zero]]
        ::un::lose [list [::un::msg s1 one]]
        ::un::feed [::un::msg s2 two]
        ::un::commit
        ::un::lose [list [::un::msg s3 three]]
        set out [list [::un::rows] [::un::mark]]
        c message walkstarts lostRead "" [lindex [c message LostStart ""] 4]
        ::un::feed [::un::msg s4 four]
        ::un::commit
        dict set ::un::Fail s6 [list 1 $::un::LOCKED]
        set db [[c store] db]
        $db commit_hook {expr 1}
        ::un::feed [::un::msg s5 five] [::un::msg s6 six]
        ::un::commit
        $db commit_hook {}
        ::un::feed [::un::msg s7 seven]
        ::un::commit
        lappend out [::un::rows] [::un::mark]
    } -result {{zero two} s0 {zero two four seven} s4}

test unsaved-a-start-read-late-lies-below-the-loss \
    {the store cannot be read as a burst is lost, nor as the next one begins, which is stored; the start kept after that is before the loss, not at the row that came since, and the archive brings what was lost} \
    {*}$common -body {
        tacky::clock freeze
        try {
            set archive [list s0 [tacky::clock microseconds] [::un::msg s0 zero]]
            c conn fire_ready 0
            tacky_mam_serve $archive
            tacky::clock advance 3600000
            set lost [tacky::clock microseconds]
            lappend archive s1 $lost [::un::msg s1 one]
            mock_rename ::tacky_message_accountwalk CatchupAnchor CatchupAnchor.real
            mock_proc ::tacky_message_accountwalk CatchupAnchor {} { error "database is locked" }
            ::un::lose [list [::un::msg s1 one]]
            for {set i 2} {$i < 150} {incr i} {
                tacky::clock advance 10000
                lappend archive s$i [tacky::clock microseconds] [::un::msg s$i n$i]
            }
            set msgs [lmap {id - m} $archive {set m}]
            ::un::feed {*}[lrange $msgs 2 9]
            ::un::commit
            mock_rename ::tacky_message_accountwalk CatchupAnchor {}
            mock_rename ::tacky_message_accountwalk CatchupAnchor.real CatchupAnchor
            ::un::feed {*}[lrange $msgs 10 end]
            ::un::commit
            set out [list [expr {[lindex [c message LostStart ""] 2] < $lost}]]
            c conn fire_disconnect lost
            c conn fire_ready 0
            tacky_mam_serve $archive
            set rows [::un::rows]
            lappend out [expr {"one" in $rows}] [llength $rows] [llength [lsort -unique $rows]] [::un::mark]
        } finally { tacky::clock thaw }
    } -result {1 1 150 150 {}}

test unsaved-no-archive-forgets-the-start \
    {an account that has no archive: the start goes with the connect that says so} \
    {*}$common -body {
        c conn fire_ready 1
        ::un::lose [list [::un::msg s1 one]]
        set out [list [llength [c message LostStart ""]]]
        c message accountwalk SettleNoArchive [dict create counts {} mins {} floor "" mode forward]
        lappend out [c message LostStart ""]
    } -result {5 {}}

# A room that keeps no archive, joined; each line of it by its age, seconds,
# as its history gives it ("" live).
proc ::un::roomUp {{resumed 0}} {
    c conn clear
    c conn fire_ready $resumed
    if {$resumed} return
    c muc join -jid $::un::ROOM -nick me
    c conn feed [j presence -from $::un::ROOM/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}
proc ::un::line {body {age ""}} {
    j message -type groupchat -from $::un::ROOM/ann -to $::acc/res -id o-$body {
        j body -body $body
        if {$age ne ""} {
            j delay -ns urn:xmpp:delay -from $::un::ROOM -stamp [FormatTimestampISO [expr {[tacky::clock microseconds] - $age * 1000000}]]
        }
    }
}
proc ::un::subject {} { ::un::feed [j message -type groupchat -from $::un::ROOM/ann { j subject -body hi }] }
# How far back the last join asked, seconds.
proc ::un::asked {} {
    set secs ""
    foreach s [c conn get_written] {
        if {[dict get $s tag] ne "presence"} continue
        set at [xsearch $s x -ns http://jabber.org/protocol/muc history -get @seconds]
        if {$at ne ""} { set secs $at }
    }
    return $secs
}
set ::un::ROOM hall@conf.example.com
foreach {what do result} {
    a-line-of-the-history-the-store-failed-is-asked-for-again {
        ::un::roomUp
        ::un::feed [::un::line one 9000]
        dict set ::un::Fail "" [list 1 $::un::LOCKED]
        ::un::feed [::un::line two 7200] [::un::line three 600]
        ::un::subject
    } {{one three} 1 0}
    a-line-of-the-first-history-lost-with-its-burst {
        ::un::roomUp
        ::un::lose [list [::un::line one 9000] [::un::line two 7200]]
        ::un::feed [::un::line three 600]
        ::un::subject
    } {three 1 0}
    a-resumed-stream-asks-no-history {
        ::un::roomUp
        ::un::feed [::un::line one 7200]
        ::un::subject
        ::un::commit
        ::un::lose [list [::un::line two]]
        c conn fire_interrupted lost
        tacky::clock advance 1000000
        ::un::roomUp 1
        ::un::subject
        ::un::feed [::un::line three]
    } {{one three} 1 0}
} {
test unsaved-in-a-room-without-an-archive-$what \
    {what the store failed to keep of a room that keeps no archive: the next join asks the room's history from before it, though a later line is stored and the room's subject came; and the join after that, from the newest row} \
    {*}$common -body [string map [list @DO@ $do] {
        tacky::clock freeze
        mock_rename ::tacky_muc RoomInfoOf RoomInfoOf.real
        mock_proc ::tacky_muc RoomInfoOf {room} { dict replace [$self RoomInfoOf.real $room] fetched 1 archived 0 }
        try {
            @DO@
            ::un::commit
            set out [list [::un::rows $::un::ROOM?join]]
            foreach - {1 2} {
                c conn fire_disconnect lost
                ::un::roomUp
                ::un::subject
                ::un::commit
                lappend out [expr {[::un::asked] >= 1200}]
            }
            set out
        } finally {
            mock_rename ::tacky_muc RoomInfoOf {}
            mock_rename ::tacky_muc RoomInfoOf.real RoomInfoOf
            tacky::clock thaw
        }
    }] -result $result
}

test unsaved-a-stamp-that-is-no-date-does-not-keep-the-start-away \
    {a room's line with a delay whose stamp is no date is lost with its burst: the starts are kept all the same, the room's from when it came} \
    {*}$common -body {
        ::un::roomUp
        set at [tacky::clock microseconds]
        ::un::lose [list [j message -type groupchat -from $::un::ROOM/ann -to $::acc/res -id o-x {
            j body -body words
            j delay -ns urn:xmpp:delay -from $::un::ROOM -stamp soon
        }] [::un::msg s1 one]]
        set out {}
        foreach chat [list "" $::un::ROOM?join] {
            set ts [lindex [c message LostStart $chat] 2]
            lappend out [expr {$ts ne "" && abs($at - $ts) < 600000000}]
        }
        set out
    } -result {1 1}

# How many days back the start lies; $row the age of the room's newest row, days,
# "" for none.
foreach {what row result} {no-row "" 7 a-new-row 1 7 an-old-row 30 30} {
test unsaved-a-stamp-of-years-ago-asks-for-no-more-than-a-week-$what \
    {a room's line that says it is of 2003 is lost: the room is read from a week before the loss, or from its newest row where that is older, and not from 2003} \
    {*}$common -body [string map [list @ROW@ [list $row]] {
        ::un::roomUp
        if {@ROW@ ne ""} {
            ::un::feed [::un::line stored [expr {@ROW@ * 86400}]]
            ::un::commit
        }
        set at [tacky::clock microseconds]
        ::un::lose [list [j message -type groupchat -from $::un::ROOM/ann -to $::acc/res -id o-x {
            j body -body words
            j delay -ns urn:xmpp:delay -from $::un::ROOM -stamp 2003-04-05T06:07:08Z
        }]]
        expr {round(double($at - [lindex [c message LostStart $::un::ROOM?join] 2]) / 86400000000)}
    }] -result $result
}

test unsaved-in-a-room-with-nothing-stored-the-next-join-asks-the-default \
    {the store failed all a room without an archive ever said: the next join asks what a first one does, not less, and the start stays for the join after it} \
    {*}$common -body {
        ::un::roomUp
        ::un::lose [list [::un::line one 9000]]
        c conn fire_disconnect lost
        ::un::roomUp
        list [::un::asked] [llength [c message LostStart $::un::ROOM?join]]
    } -result {{} 5}

test unsaved-a-walk-under-way-does-not-take-the-start-away \
    {a burst lost while the account's walk runs: that walk, complete, leaves the start; the next one takes it} \
    {*}$common -body {
        set archive [list s0 [tacky::clock microseconds] [::un::msg s0 zero]]
        c conn fire_ready 0
        tacky_mam_serve $archive
        c conn fire_disconnect lost
        c conn fire_ready 0
        update
        ::un::lose [list [::un::msg s1 one]]
        ::un::feed [::un::msg s2 two]
        ::un::commit
        tacky_mam_serve $archive
        set out [list [::un::mark]]
        lappend archive s1 [tacky::clock microseconds] [::un::msg s1 one] s2 [tacky::clock microseconds] [::un::msg s2 two]
        c conn fire_disconnect lost
        c conn fire_ready 0
        tacky_mam_serve $archive
        lappend out [lsort [::un::rows]] [::un::mark]
    } -result {s0 {one two zero} {}}

test unsaved-an-empty-store-keeps-when-it-was \
    {the first burst of an account with no row is lost: the start is the time before it} \
    {*}$common -body {
        c conn fire_ready 1
        ::un::lose [list [::un::msg s1 one]]
        ::un::feed [::un::msg s2 two]
        ::un::commit
        lassign [c message CatchupAnchor] - sid ts
        list $sid [expr {$ts < [tacky::clock microseconds] - 299000000}]
    } -result {{} 1}

test unsaved-one-that-fails-every-time-is-let-go \
    {the same message fails on its second delivery too: a fault row stands for it and it is acked, so nothing is held up for ever} \
    {*}$common -body {
        c conn fire_ready 1
        dict set ::un::Fail s1 [list 99 $::un::LOCKED]
        ::un::feed [::un::msg s1 one]
        ::un::commit
        c conn fire_disconnect lost
        c conn fire_ready 1
        set before [c conn get_durables]
        ::un::feed [::un::msg s1 one [j delay -ns urn:xmpp:delay -stamp 2024-03-01T12:00:00Z]]
        ::un::commit
        list [::un::rows] [::un::half] [c ackHeld] [expr {[c conn get_durables] - $before}]
    } -result {fault {} 0 1}

test unsaved-a-corrupt-store-holds-nothing \
    {a failure that does not pass, a corrupt file, holds no ack at all: a fault row, and on} \
    {*}$common -body {
        c conn fire_ready 1
        set before [c conn get_durables]
        dict set ::un::Fail s1 [list 99 "database disk image is malformed"]
        ::un::feed [::un::msg s1 one] [::un::msg s2 two]
        ::un::commit
        list [::un::rows] [::un::half] [c ackHeld] [expr {[c conn get_durables] - $before}]
    } -result {{fault two} {} 0 1}

test unsaved-an-error-of-ours-holds-nothing \
    {an ordinary error, not the store's: acked, as ever, no row} \
    {*}$common -body {
        c conn fire_ready 1
        set before [c conn get_durables]
        dict set ::un::Fail s1 [list 1 "a fault of ours"]
        ::un::feed [::un::msg s1 one] [::un::msg s2 two]
        ::un::commit
        list [::un::rows] [c ackHeld] [expr {[c conn get_durables] - $before}]
    } -result {two 0 1}

foreach {what words code} {
    locked    "storage is locked"   {TACKY tacky::core::storage 11 LOCKED}
    closed    "store is closed"     {TACKY tacky::core::storage 9 CLOSED}
    unsettled "the store could not save the message: it" {TACKY store COMMIT}
    worded    "whatever it says"    {TACKY tacky::core::storage 11 LOCKED}
} {
test unsaved-a-store-$what-is-one-that-passes \
    {the store's own word for a failure that passes, by its code: held, no row} \
    {*}$common -body [string map [list @WORDS@ [list $words] @CODE@ [list $code]] {
        c conn fire_ready 1
        dict set ::un::Fail s1 [list 1 @WORDS@]
        dict set ::un::Codes s1 @CODE@
        ::un::feed [::un::msg s1 one]
        ::un::commit
        list [::un::rows] [c ackHeld]
    }] -result {{} 1}
}

foreach {question fine} {opens {string cat 0} admits {lindex $args end}} {
test unsaved-a-store-locked-under-who-answers-$question-is-held \
    {the store locked for one read of whoever is asked `$question`: as locked for one of ours, held, with no fault row, and it comes again} \
    {*}$common -body [string map [list @Q@ $question @FINE@ $fine] {
        c conn fire_ready 1
        set ::un::Once 1
        c ask answer @Q@ zz {apply {{args} {
            if {$::un::Once} { set ::un::Once 0; error "database is locked" }
            @FINE@
        }}}
        ::un::feed [::un::msg s1 one [j openpgp -ns urn:xmpp:unknown:0]]
        ::un::commit
        set out [list $::un::Once [::un::rows] [c ackHeld]]
        c conn fire_ready 1
        ::un::feed [::un::msg s1 one [j openpgp -ns urn:xmpp:unknown:0]]
        ::un::commit
        lappend out [::un::rows] [c ackHeld]
    }] -result {0 {} 1 one 0}
}

test unsaved-an-event-of-a-contact-s-leaves-no-row \
    {a contact's published item the store failed is no message: no row; a subscribed room's messages, which come as events, leave one in the room} \
    {*}$common -body {
        proc ::un::event {from node args} {
            j message -from $from -to $::acc -type headline {
                j event -ns http://jabber.org/protocol/pubsub#event { j items -node $node { j item -id i1 { foreach el $args { j #as-is $el } } } }
            }
        }
        set room room@conf.example.com
        set inner [j message -ns jabber:client -type groupchat -from $room/ann -id g1 { j body -body lost }]
        set stranger [::un::event $room urn:xmpp:mucsub:nodes:messages $inner]
        dict set stranger attrs type normal
        c message UnsavedRow [::un::event $::un::BOB http://jabber.org/protocol/tune]
        set pep [::un::event $::un::BOB http://jabber.org/protocol/tune]
        dict set pep attrs type normal
        c message UnsavedRow $pep
        c message UnsavedRow $stranger
        set out [list [::un::rows] [::un::rows $room] [::un::rows $room?join]]
        mock_rename ::tacky_muc Subscribed Subscribed.real
        mock_proc ::tacky_muc Subscribed {room args} { return 1 }
        c message UnsavedRow $stranger
        mock_rename ::tacky_muc Subscribed {}
        mock_rename ::tacky_muc Subscribed.real Subscribed
        lappend out [::un::rows $room] [::un::rows $room?join]
    } -result {{} {} {} {} fault}

test unsaved-a-held-stream-is-resumed-once-after-a-wait \
    {nothing more is acked on it, so it is left and resumed after ten seconds, once; held again at once, after twice as long; the host's own reconnect first, and there is nothing left to do} \
    {*}$common -body {
        tacky::clock freeze
        try {
            c conn connect
            c conn fire_ready 1
            dict set ::un::Fail s1 [list 1 $::un::LOCKED]
            ::un::feed [::un::msg s1 one] [::un::msg s2 two]
            ::un::commit
            set out {}
            tacky::clock advance 9000
            lappend out [c conn get_resumed]
            tacky::clock advance 2000
            lappend out [c conn get_resumed]
            tacky::clock advance 3600000
            lappend out [c conn get_resumed]
            c conn fire_ready 1
            ::un::feed [::un::msg s1 one] [::un::msg s2 two]
            ::un::commit
            lappend out [lsort [::un::rows]] [c ackHeld]
            # The commits fail now, on every stream.
            c RolledBack
            tacky::clock advance 11000
            lappend out [c conn get_resumed]
            c conn fire_ready 1
            c RolledBack
            tacky::clock advance 11000
            lappend out [c conn get_resumed]
            tacky::clock advance 10000
            lappend out [c conn get_resumed]
            c conn fire_ready 1
            c RolledBack
            c conn fire_disconnect lost
            c conn fire_ready 1
            tacky::clock advance 3600000
            lappend out [c conn get_resumed]
        } finally { tacky::clock thaw }
    } -result {0 1 1 {one two} 0 2 2 3 3}

test unsaved-a-receipt-leaves-no-row \
    {what no person would have seen leaves no row when it is let go} \
    {*}$common -body {
        c message UnsavedRow [j message -from $::un::BOB/p -to $::acc/res -type chat -id r1 { j received -ns urn:xmpp:receipts -id x }]
        ::un::rows
    } -result {}

cleanupTests
