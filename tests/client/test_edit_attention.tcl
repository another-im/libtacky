# XEP-0308 corrections on the receiving side (docs/corrections.md):
# a correction is applied in place whenever it comes and stamped with a time
# of its own from the server or this device, never the sender's; a peer's
# correction that comes long after a message already read, or changes much of
# it, makes that row unread again beside the read point (message.tcl
# UnreadAgain, ChangedMuch), which `mark_own_read` naming it reads; one
# quiet alert a message and burst (notify.tcl OnUnreadAgain). What is
# refused: another sender's and one of a retracted message; one naming an
# earlier correction's id is followed to the message and applied as any
# other, held until what it names arrives. A reply's quote keeps what the message said when
# it was answered, a forward its copy, and the search reads the words as
# they are now.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set A alice@example.com
set NS_LMC urn:xmpp:message-correct:0

# The process's clock $ms ahead of real time; the fixture puts it back.
set ::ea_skew 0
proc ea_skew {ms} {
    tacky::clock shift [expr {$ms - $::ea_skew}]
    set ::ea_skew $ms
}

set ea_env [tacky_env -mock conn -account $acc -extra-setup {
    $::_client omemo set_enabled -jid alice@example.com -value 0
    [$::_client cget -owner] setting set -key notify_delay_ms -value 0
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    set ::ea_alerts {}
    tacky listen notify <Notify> {apply {{ev} {
        # A new message's own alert is not what is tested here.
        if {![dict getdef $ev -edited 0]} return
        lappend ::ea_alerts [list [dict get $ev -body] [dict getdef $ev -edited 0] \
            [dict getdef $ev -quiet 0] [dict getdef $ev -mention 0]]
    }}}
    set ::ea_events {}
    tacky listen message <Edited> {apply {{ev} {
        lappend ::ea_events [dict getdef [dict get $ev -message] unread_again -]
    }}}
} -extra-cleanup {
    ea_skew 0
    unset -nocomplain ::ea_alerts ::ea_events
}]

proc ea_rows {{jid alice@example.com}} {
    dict get [$::_client message messagestore get latest $jid] messages
}
proc ea_row {body {jid alice@example.com}} {
    foreach m [ea_rows $jid] {
        if {[dict getdef [dict getdef $m content {}] body ""] eq $body} { return $m }
    }
    error "no row \"$body\" in $jid"
}
proc ea_bodies {{jid alice@example.com}} {
    lmap m [ea_rows $jid] { dict getdef [dict getdef $m content {}] body "" }
}

# A live message from alice, and a correction of one.
# $extra is a script of more children, its values in it already (the
# builder reads its children in its own frame).
proc ea_say {id body {extra {}}} {
    $::_client conn feed [j message -type chat -from alice@example.com/phone -id $id \
        "[list j origin-id -ns urn:xmpp:sid:0 -id $id]
         [list j body -body $body]
         $extra"]
}
proc ea_fix {id names body {from alice@example.com/phone} {extra {}}} {
    $::_client conn feed [j message -type chat -from $from -id $id \
        "[list j origin-id -ns urn:xmpp:sid:0 -id $id]
         [list j replace -ns $::NS_LMC -id $names]
         [list j body -body $body]
         $extra"]
}
proc ea_read {body {jid alice@example.com}} {
    $::_client message mark_own_read -chat $jid -id [dict get [ea_row $body $jid] id]
}
proc ea_tally {{jid alice@example.com}} {
    set t [$::_client message messagestore unreadTally $jid]
    list [dict get $t unread] [dict get $t mentions] [dict get $t again]
}
proc ea_entry {{jid alice@example.com}} {
    foreach e [tacky chatlist get -acc $::acc] {
        if {[dict get $e jid] eq $jid} {
            return [list [dict get $e unread] [dict get $e unread_mentions] [dict get $e unread_again]]
        }
    }
    return none
}
proc ea_flag {body} { dict getdef [ea_row $body] unread_again - }

# Alice says $old, it is read, and $ms later she corrects it to $new: the
# row's mark.
proc ea_case {old new {ms 1000}} {
    ea_say m1 $old
    ea_read $old
    ea_skew $ms
    ea_fix c1 m1 $new
    ea_flag $new
}

# --- In place, quiet ------------------------------------------------------

test edit-attention-a-small-fix-within-the-hour-is-quiet {a typo fixed a minute after a message read already rewrites the row in place, marks it edited at the correction's own time, and nothing is unread} \
    {*}$ea_env -body {
        ea_say m1 "see you tomorow at the station"
        ea_read "see you tomorow at the station"
        set readTs [dict get [$::_client message messagestore ownRead $A] read_ts]
        ea_skew 60000
        set before [tacky::clock microseconds]
        ea_fix c1 m1 "see you tomorrow at the station"
        set m [ea_row "see you tomorrow at the station"]
        list [llength [ea_rows]] [dict get $m edited] \
            [expr {[dict get $m edited_ts] >= $before && [dict get $m edited_ts] <= [tacky::clock microseconds]}] \
            [dict getdef $m unread_again -] [ea_tally] [ea_entry] $::ea_alerts \
            [expr {[dict get [$::_client message messagestore ownRead $A] read_ts] == $readTs}]
    } -result {1 1 1 - {0 0 0} {0 0 0} {} 1}

# --- Unread again: late ---------------------------------------------------

test edit-attention-a-late-correction-makes-the-row-unread-again {a correction more than an hour after a message read already is applied in place and the row is unread again: one row, its mark `late`, counted as unread and in unread_again but no mention (issue #287: an edit is a mention only when it names us anew), named by own_read, and the read point where it was} \
    {*}$ea_env -body {
        ea_say m1 "the meeting is on monday"
        ea_say m2 "ok?"
        ea_read "ok?"
        set readTs [dict get [$::_client message messagestore ownRead $A] read_ts]
        ea_skew [expr {61 * 60000}]
        ea_fix c1 m1 "the meeting is on monday."
        set m [ea_row "the meeting is on monday."]
        set own [tacky message own_read -acc $acc -chat $A]
        list [ea_bodies] [dict get $m unread_again] [dict get $m edited] [ea_tally] [ea_entry] \
            [expr {[dict get $own unread_again_id] eq [dict get $m id]}] \
            [expr {[dict get $own unread_again_ts] == [dict get $m timestamp]}] \
            [dict get $own unread] \
            [expr {[dict get $own timestamp] == $readTs}] $::ea_events
    } -result {{{the meeting is on monday.} ok?} late 1 {1 0 1} {1 0 1} 1 1 1 1 late}

test edit-attention-within-the-hour-is-not-late {fifty-nine minutes after the message the same small correction is quiet} \
    {*}$ea_env -body {
        ea_case "the meeting is on monday" "the meeting is on monday." [expr {59 * 60000}]
    } -result {-}

test edit-attention-the-window-is-a-setting {edit_attention_minutes moves the window (5: six minutes is late) and 0 turns the rule off} \
    {*}$ea_env -body {
        set s [$::_client cget -owner]
        $s setting set -key edit_attention_minutes -value 5
        set five [ea_case "abc def ghi" "abc def ghi." [expr {6 * 60000}]]
        $s setting set -key edit_attention_minutes -value 0
        ea_say n1 "jkl mno pqr"
        ea_read "jkl mno pqr"
        ea_skew [expr {3 * 86400000}]
        ea_fix d1 n1 "jkl mno pqr."
        list $five [ea_flag "jkl mno pqr."]
    } -result {late -}

# --- Unread again: changed ------------------------------------------------

test edit-attention-a-rewrite-within-the-hour-is-changed {a correction that rewrites more than 30 % of the longer text makes the row unread again as `changed`, a second after the message} \
    {*}$ea_env -body {
        ea_case "let us meet at the cafe on the corner" "I am not sure I will make it today, sorry"
    } -result {changed}

test edit-attention-another-number-is-changed {one digit changed is a change of what was said, however small the edit} \
    {*}$ea_env -body {
        ea_case "the train leaves at 17:45 from platform 3" "the train leaves at 17:55 from platform 3"
    } -result {changed}

test edit-attention-a-negation-is-changed {a negation more or less is a change of what was said: English, Russian, Ukrainian, Estonian and Spanish} \
    {*}$ea_env -body {
        set out {}
        set i 0
        foreach {old new} {
            "I can come to the party on friday evening" "I can't come to the party on friday evening"
            "I will be there with the documents you asked for" "I will not be there with the documents you asked for"
            "я приду на встречу в пятницу вечером как договорились" "я не приду на встречу в пятницу вечером как договорились"
            "я прийду на зустріч у п'ятницю ввечері як домовлялися" "я не прийду на зустріч у п'ятницю ввечері як домовлялися"
            "ma tulen reedel kohtumisele nagu kokku leppisime" "ma ei tule reedel kohtumisele nagu kokku leppisime"
            "voy a la reunión del viernes como quedamos ayer" "no voy a la reunión del viernes como quedamos ayer"
        } {
            incr i
            ea_say m$i $old
            ea_read $old
            ea_fix c$i m$i $new
            lappend out [ea_flag $new]
        }
        set out
    } -result {changed changed changed changed changed changed}

test edit-attention-what-is-no-rewrite {a typo, a change of case or spacing, and words added at the end (an answer written as it comes, a line added to a list) are quiet} \
    {*}$ea_env -body {
        set out {}
        set i 0
        foreach {old new} {
            "see you tomorow at the station" "see you tomorrow at the station"
            "hello   there general kenobi" "Hello there General Kenobi"
            "milk, eggs" "milk, eggs, bread, butter, cheese, apples, coffee and a very long tail of other things"
            "The answer" "The answer is that the quick brown fox jumps over the lazy dog"
        } {
            incr i
            ea_say m$i $old
            ea_read $old
            ea_fix c$i m$i $new
            lappend out [ea_flag $new]
        }
        set out
    } -result {- - - -}

test edit-attention-the-share-is-a-setting {edit_attention_percent moves the share (80: the rewrite of 30 % and more is quiet) and 0 turns the rule off, numbers and negations with it} \
    {*}$ea_env -body {
        set s [$::_client cget -owner]
        $s setting set -key edit_attention_percent -value 0
        set off [list [ea_case "the train leaves at 17:45" "the train leaves at 17:55"]]
        ea_say n1 "one two three four five six"
        ea_read "one two three four five six"
        ea_fix d1 n1 "something else entirely was meant"
        lappend off [ea_flag "something else entirely was meant"]
    } -result {- -}

test edit-attention-the-distance {ChangedMuch and EditDistance: the common start and end are left out, the distance is Levenshtein's, long texts fall back to words and stay bounded} \
    {*}$ea_env -body {
        set ns ::tacky_message
        set long1 [string repeat "alpha beta gamma delta " 400]
        set long2 [string repeat "alpha beta gamma delto " 400]
        set t0 [clock milliseconds]
        set far [${ns}::ChangedMuch $long1 [string reverse $long1] 30]
        set near [${ns}::ChangedMuch $long1 $long2 30]
        list [${ns}::EditDistance kitten sitting] [${ns}::EditDistance abc abc] \
            [${ns}::EditDistance "" abc] [${ns}::EditDistance flaw lawn] \
            [${ns}::ChangedMuch "abc def" "abc def" 30] [${ns}::ChangedMuch "yes" "no" 30] \
            $far $near [expr {[clock milliseconds] - $t0 < 3000}]
    } -result {3 0 3 2 0 1 1 0 1}

# --- Read again -----------------------------------------------------------

test edit-attention-mark-own-read-naming-the-row-reads-it {mark_own_read naming the row takes the mark away: the counts go back, <Edited> tells the row without it, the read point does not move and nothing was written to the stream for any of it} \
    {*}$ea_env -body {
        ea_say m1 "first words"
        ea_say m2 "second words"
        ea_read "second words"
        set readTs [dict get [$::_client message messagestore ownRead $A] read_ts]
        set written [llength [$::_client conn get_written]]
        ea_skew [expr {2 * 3600000}]
        ea_fix c1 m1 "first words!"
        set during [list [ea_tally] [ea_flag "first words!"]]
        # Reading another row leaves it.
        ea_read "second words"
        lappend during [ea_flag "first words!"]
        set ::ea_events {}
        ea_read "first words!"
        list $during [ea_tally] [ea_entry] [ea_flag "first words!"] $::ea_events \
            [expr {[dict get [$::_client message messagestore ownRead $A] read_ts] == $readTs}] \
            [expr {[llength [$::_client conn get_written]] - $written}] \
            [dict exists [tacky message own_read -acc $acc -chat $A] unread_again_id]
    } -result {{{1 0 1} late late} {0 0 0} {0 0 0} - - 1 0 0}

test edit-attention-a-threads-view-read-reads-it-too {mark_own_read naming the row with -general, as a threaded view reads, takes the mark away as the plain call does} \
    {*}$ea_env -body {
        ea_say m1 "first words"
        ea_say m2 "second words"
        ea_read "second words"
        ea_skew [expr {2 * 3600000}]
        ea_fix c1 m1 "first words!"
        set during [list [ea_tally] [ea_flag "first words!"]]
        $::_client message mark_own_read -chat $A -general 1 \
            -id [dict get [ea_row "first words!"] id]
        list $during [ea_tally] [ea_flag "first words!"]
    } -result {{{1 0 1} late} {0 0 0} -}

test edit-attention-the-first-of-several-is-named {two rows unread again: both counted, own_read names the older, and after it is read the other} \
    {*}$ea_env -body {
        ea_say m1 "one one one"
        ea_say m2 "two two two"
        ea_say m3 "three"
        ea_read "three"
        ea_skew [expr {2 * 3600000}]
        ea_fix c2 m2 "two two two!"
        ea_fix c1 m1 "one one one!"
        set first [dict get [tacky message own_read -acc $acc -chat $A] unread_again_id]
        set n [ea_tally]
        ea_read "one one one!"
        set second [dict get [tacky message own_read -acc $acc -chat $A] unread_again_id]
        list $n [expr {$first eq [dict get [ea_row "one one one!"] id]}] \
            [expr {$second eq [dict get [ea_row "two two two!"] id]}] [ea_tally]
    } -result {{2 0 2} 1 1 {1 0 1}}

# --- Never ----------------------------------------------------------------

test edit-attention-a-message-still-unread-is-not-marked {a late correction of a message above the read point changes it in place and marks nothing: it is unread already, once} \
    {*}$ea_env -body {
        ea_say m0 "read this"
        ea_read "read this"
        ea_say m1 "not read yet"
        ea_skew [expr {2 * 3600000}]
        ea_fix c1 m1 "not read yet, corrected"
        list [ea_flag "not read yet, corrected"] [ea_tally]
    } -result {- {1 0 0}}

test edit-attention-our-own-message-is-never-marked {our own message corrected from another device of ours, late and rewritten, is no news to us} \
    {*}$ea_env -body {
        tacky message send -acc $acc -chat $A -body "what I said at first"
        set own [lindex [ea_rows] end]
        ea_say m2 "answer"
        ea_read "answer"
        ea_skew [expr {2 * 3600000}]
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -from user@test.example.com/other -to alice@example.com -id e2 {
                        j replace -ns $::NS_LMC -id [dict get $own own_id]
                        j body -body "something else altogether, 42"
                    }
                }
            }
        }]
        list [ea_bodies] [ea_flag "something else altogether, 42"] [ea_tally]
    } -result {{{something else altogether, 42} answer} - {0 0 0}}

test edit-attention-a-correction-the-read-point-passed-is-not-marked {an archive's correction stamped before our read point (read past on another device, or old history on a new one) marks nothing; one stamped after it does} \
    {*}$ea_env -body {
        set now [clock seconds]
        set stamp {{ago} { clock format [expr {[clock seconds] - $ago}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1 }}
        set res {{sid ago id names body} {
            j result -ns urn:xmpp:mam:2 -id $sid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [clock format [expr {[clock seconds] - $ago}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
                    j message -type chat -from alice@example.com/phone -to user@test.example.com -id $id {
                        if {$names ne ""} { j replace -ns $::NS_LMC -id $names }
                        j body -body $body
                    }
                }
            }
        }}
        tacky_catchup_run [dict create complete 1 messages [list \
            [apply $res s1 90000 m1 "" "old words"] \
            [apply $res s2 80000 m2 "" "later words"] \
            [apply $res s3 500 m3 "" "newest words"]]]
        ea_read "newest words"
        tacky_catchup_run [dict create complete 1 messages [list \
            [apply $res s4 70000 c1 m1 "old words, corrected a day ago"]]]
        set passed [ea_flag "old words, corrected a day ago"]
        tacky_catchup_run [dict create complete 1 messages [list \
            [apply $res s5 100 c2 m2 "later words, corrected just now"]]]
        list $passed [ea_flag "later words, corrected just now"] [ea_tally] $::ea_alerts
    } -result {- late {1 0 1} {{{later words, corrected just now} 1 1 0}}}

# --- The correction's own time --------------------------------------------

test edit-attention-the-time-is-the-archives {a correction from the archive is stamped with the archive's time, and each kept form has its own} \
    {*}$ea_env -body {
        set res {{sid stamp id names body} {
            j result -ns urn:xmpp:mam:2 -id $sid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
                    j message -type chat -from alice@example.com/phone -to user@test.example.com -id $id {
                        if {$names ne ""} { j replace -ns $::NS_LMC -id $names }
                        j body -body $body
                    }
                }
            }
        }}
        tacky_catchup_run [dict create complete 1 messages [list \
            [apply $res s1 2026-01-10T01:25:00Z m1 "" "first"] \
            [apply $res s2 2026-01-10T01:26:00Z c1 m1 "second"] \
            [apply $res s3 2026-01-12T09:00:00Z c2 m1 "third"]]]
        set m [ea_row third]
        set us {{iso} { expr {[clock scan $iso -format %Y-%m-%dT%H:%M:%SZ -gmt 1] * 1000000} }}
        list [expr {[dict get $m timestamp] == [apply $us 2026-01-10T01:25:00Z]}] \
            [expr {[dict get $m edited_ts] == [apply $us 2026-01-12T09:00:00Z]}] \
            [lmap r [tacky message revisions -acc $acc -chat $A -id [dict get $m id]] {
                list [dict get $r kind] [dict get $r body] \
                    [clock format [expr {[dict get $r timestamp] / 1000000}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            }]
    } -result {1 1 {{original first 2026-01-10T01:25:00Z} {edit second 2026-01-10T01:26:00Z} {edit third 2026-01-12T09:00:00Z}}}

test edit-attention-the-time-is-never-the-senders {a live correction carrying the sender's own <delay/> (from the peer, a year ago or a year ahead) is stamped when it reached this device} \
    {*}$ea_env -body {
        ea_say m1 "words"
        set out {}
        foreach {id stamp from} {
            c1 2020-01-01T00:00:00Z alice@example.com/phone
            c2 2099-01-01T00:00:00Z alice@example.com
            c3 2020-01-01T00:00:00Z ""
        } {
            set before [tacky::clock microseconds]
            ea_fix $id m1 "words $id" alice@example.com/phone [expr {$from eq ""
                ? [list j delay -ns urn:xmpp:delay -stamp $stamp]
                : [list j delay -ns urn:xmpp:delay -stamp $stamp -from $from]}]
            set e [dict get [ea_row "words $id"] edited_ts]
            lappend out [expr {$e >= $before && $e <= [tacky::clock microseconds]}]
        }
        set out
    } -result {1 1 1}

test edit-attention-the-time-is-our-servers-delay {a message and its correction our own server held for us while offline, each stamped with a XEP-0203 <delay/> from the account's domain, keep the server's two times} \
    {*}$ea_env -body {
        set t0 [expr {[clock seconds] - 3600}]
        set t1 [expr {[clock seconds] - 1200}]
        set iso {{s} { clock format $s -format %Y-%m-%dT%H:%M:%SZ -gmt 1 }}
        ea_say m1 "words" [list j delay -ns urn:xmpp:delay -stamp [apply $iso $t0] -from test.example.com]
        ea_fix c1 m1 "words held" alice@example.com/phone \
            [list j delay -ns urn:xmpp:delay -stamp [apply $iso $t1] -from test.example.com]
        set m [ea_row "words held"]
        list [expr {[dict get $m timestamp] / 1000000 == $t0}] \
            [expr {[dict get $m edited_ts] / 1000000 == $t1}]
    } -result {1 1}

# --- Refused --------------------------------------------------------------

test edit-attention-a-chained-correction-reaches-the-original {a correction naming an earlier correction's id, not the message's, is followed to the message and applied there in place: one row, the last words, every form kept with its own time, never a message of its own} \
    {*}$ea_env -body {
        ea_say m1 "helo"
        ea_fix c1 m1 "hello"
        ea_skew 2000
        set before [tacky::clock microseconds]
        ea_fix c2 c1 "hello world"
        ea_fix c3 c2 "hello world!"
        set m [ea_row "hello world!"]
        list [ea_bodies] [dict get $m edited] [expr {[dict get $m edited_ts] >= $before}] \
            [lmap r [tacky message revisions -acc $acc -chat $A -id [dict get $m id]] {
                list [dict get $r kind] [dict get $r body]
            }]
    } -result {{{hello world!}} 1 1 {{original helo} {edit hello} {edit {hello world}} {edit {hello world!}}}}

test edit-attention-a-chained-correction-marks-as-any-other {a chained correction is weighed against the message it reaches: late after the message's own time, or a rewrite of what the row said, it makes the read row unread again; a small one within the hour is quiet} \
    {*}$ea_env -body {
        ea_say m1 "we meet at the station"
        ea_fix c1 m1 "we meet at the station."
        ea_read "we meet at the station."
        ea_fix c2 c1 "we meet at the station!"
        set quiet [ea_flag "we meet at the station!"]
        ea_fix c3 c2 "we do not meet at the station!"
        set changed [list [ea_flag "we do not meet at the station!"] [ea_tally]]
        ea_read "we do not meet at the station!"
        ea_skew [expr {61 * 60000}]
        ea_fix c4 c3 "we do not meet at the station."
        list $quiet $changed [ea_flag "we do not meet at the station."] [ea_bodies] [ea_tally]
    } -result {- {changed {1 0 1}} late {{we do not meet at the station.}} {1 0 1}}

test edit-attention-a-chained-correction-waits-for-its-target {an archive walked backwards brings the last correction first, naming a correction not here yet, then that one, then the message: each is held until what it names arrives, nothing is dropped and nothing is a row of its own; the row ends as last corrected with every form kept} \
    {*}$ea_env -body {
        set res {{sid stamp id names body} {
            j result -ns urn:xmpp:mam:2 -id $sid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
                    j message -type chat -from alice@example.com/phone -to user@test.example.com -id $id {
                        if {$names ne ""} { j replace -ns $::NS_LMC -id $names }
                        j body -body $body
                    }
                }
            }
        }}
        set seen {}
        foreach {sid stamp id names body} {
            s3 2026-01-10T10:10:00Z c2 c1 third
            s2 2026-01-10T10:05:00Z c1 m1 second
            s1 2026-01-10T10:00:00Z m1 "" first
        } {
            tacky_catchup_run [dict create complete 0 first "" last "" messages [list \
                [apply $res $sid $stamp $id $names $body]]]
            lappend seen [ea_bodies]
        }
        set m [ea_row third]
        list $seen [dict get $m edited] \
            [clock format [expr {[dict get $m edited_ts] / 1000000}] -format %H:%M -gmt 1] \
            [lmap r [tacky message revisions -acc $acc -chat $A -id [dict get $m id]] { dict get $r body }]
    } -result {{{} {} third} 1 10:10 {first second third}}

test edit-attention-our-own-chained-correction-reaches-our-message {another device of ours correcting our correction by its id rewrites the message we sent, and marks nothing} \
    {*}$ea_env -body {
        tacky message send -acc $acc -chat $A -body "a"
        set id [dict get [lindex [ea_rows] 0] id]
        tacky message edit -acc $acc -chat $A -id $id -body "b"
        set e1 [xsearch [lindex [$::_client conn get_written] end] -get @id]
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -from user@test.example.com/other -to alice@example.com -id e2 {
                        j replace -ns $::NS_LMC -id $e1
                        j body -body "c"
                    }
                }
            }
        }]
        list [ea_bodies] [ea_tally]
    } -result {c {0 0 0}}

test edit-attention-a-correction-of-a-retracted-message-is-refused {a retracted message stays retracted: a correction of it changes nothing, is no row and marks nothing} \
    {*}$ea_env -body {
        ea_say m1 "regretted"
        ea_read "regretted"
        $::_client conn feed [j message -type chat -from alice@example.com/phone {
            j retract -ns urn:xmpp:message-retract:1 -id m1
        }]
        ea_skew [expr {2 * 3600000}]
        ea_fix c1 m1 "back again with 42 new words"
        set rows [ea_rows]
        list [llength $rows] [dict get [lindex $rows 0] retracted] \
            [dict getdef [dict getdef [lindex $rows 0] content {}] body ""] [ea_tally]
    } -result {1 1 {} {0 0 0}}

# --- Quotes, forwards, search ---------------------------------------------

test edit-attention-a-quote-keeps-what-was-answered {a reply's quote is what the message said when the reply was made: a correction after it leaves the quote, a reply after the correction quotes the new words} \
    {*}$ea_env -body {
        ea_say m1 "the price is 100"
        tacky message send -acc $acc -chat $A -body "deal" -reply_to_id [dict get [ea_row "the price is 100"] id]
        ea_say r1 "great" {
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id m1
        }
        ea_skew 5000
        ea_fix c1 m1 "the price is 900"
        ea_skew 10000
        ea_say r2 "as I said" {
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id m1
        }
        list [dict get [ea_row deal] reply_body] [dict get [ea_row great] reply_body] \
            [dict get [ea_row "as I said"] reply_body] [dict get [ea_row "the price is 900"] edited]
    } -result {{the price is 100} {the price is 100} {the price is 900} 1}

test edit-attention-a-quote-follows-when-no-history-is-kept {with preserve_history off no earlier form is kept, and a quote shows the words as they are} \
    {*}$ea_env -body {
        [$::_client cget -owner] setting set -key preserve_history -value 0
        ea_say m1 "the price is 100"
        ea_say r1 "great" {
            j reply -ns urn:xmpp:reply:0 -to alice@example.com -id m1
        }
        ea_skew 5000
        ea_fix c1 m1 "the price is 900"
        dict get [ea_row great] reply_body
    } -result {the price is 900}

test edit-attention-a-forward-keeps-its-copy {a message forwarded before its correction keeps the words it was forwarded with} \
    {*}$ea_env -body {
        ea_say m1 "the price is 100"
        tacky message forward -acc $acc -chat $A -id [dict get [ea_row "the price is 100"] id] \
            -to bob@example.com
        ea_skew 5000
        ea_fix c1 m1 "the price is 900"
        set f [lindex [ea_rows bob@example.com] end]
        list [dict getdef [dict get $f content] body ""] [dict get $f edited] [ea_bodies]
    } -result {{the price is 100} 0 {{the price is 900}}}

test edit-attention-the-search-reads-the-words-as-they-are {the search finds the corrected words and no longer the first ones, which stay in the row's history} \
    {*}$ea_env -body {
        ea_say m1 "we meet at the lighthouse"
        ea_fix c1 m1 "we meet at the windmill"
        set hits {{q} {
            set ::ea_found {}
            tacky message search -acc $::acc -query $q \
                -command [list apply {{result} { set ::ea_found $result }}]
            llength [dict get $::ea_found messages]
        }}
        list [apply $hits lighthouse] [apply $hits windmill] \
            [lmap r [tacky message revisions -acc $acc -chat $A -id [dict get [ea_row "we meet at the windmill"] id]] {
                dict get $r body
            }]
    } -result {0 1 {{we meet at the lighthouse} {we meet at the windmill}}}

# --- The alert ------------------------------------------------------------

test edit-attention-one-quiet-alert-a-burst {a row made unread again is told once, quietly, and as no mention: <Notify> -edited 1 -quiet 1 -mention 0 with the words as they are; further corrections of it within five minutes tell nothing, one after that does} \
    {*}$ea_env -body {
        ea_say m1 "we meet at 5"
        ea_read "we meet at 5"
        ea_fix c1 m1 "we meet at 6"
        ea_read "we meet at 6"
        ea_skew 60000
        ea_fix c2 m1 "we meet at 7"
        ea_read "we meet at 7"
        set burst $::ea_alerts
        ea_skew [expr {7 * 60000}]
        ea_fix c3 m1 "we meet at 8"
        list $burst [lrange $::ea_alerts 1 end]
    } -result {{{{we meet at 6} 1 1 0}} {{{we meet at 8} 1 1 0}}}

test edit-attention-the-alert-obeys-the-chats-policy {a chat silenced tells nothing, and nor does one muted with mentions through: a correction naming nobody is no mention (issue #287); the row is unread again all the same} \
    {*}$ea_env -body {
        tacky notify set -acc $acc -chat $A -muted 1 -mentions 0
        set silenced [list [ea_case "we meet at 5" "we meet at 6"] $::ea_alerts]
        tacky notify set -acc $acc -chat $A -muted 1 -mentions 1
        ea_say n1 "bring 2 apples"
        ea_read "bring 2 apples"
        ea_fix d1 n1 "bring 3 apples"
        list $silenced [ea_flag "bring 3 apples"] $::ea_alerts
    } -result {{changed {}} changed {}}

