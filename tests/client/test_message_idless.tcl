# Messages whose sender gave them no id, on a server that stamps no
# stanza-id live: the copies of one are one row, two real ones are two.
#
# The stanzas are Openfire 5.1.2's (monitoring 2.8.0), as the rig sent them
# on 2026-12-24: live and archived the same stanza, no id on either; one a
# closing session never acked comes again, live and in the archive under a
# second id, with <delay from='<domain>'/>, the time its first copy was
# archived at.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

# Seconds $s after the case's start, on the wire and on our clock.
proc il_stamp {s} {
    set us [expr {$::T0 + round($s * 1000000)}]
    return [clock format [expr {$us / 1000000}] -format %Y-%m-%dT%H:%M:%S -gmt 1].[format %03d [expr {$us / 1000 % 1000}]]Z
}
proc il_at {s} { tacky::clock freeze [expr {$::T0 + round($s * 1000000)}] }

# One stanza: opts -from -to -delay (seconds) -by (the delay's) -extra (nodes).
proc il_msg {body args} {
    set o [dict merge {-from alice@example.com/bot -to user@test.example.com -delay "" -by test.example.com -extra {} -type chat} $args]
    j message -from [dict get $o -from] -to [dict get $o -to] -type [dict get $o -type] {
        j body -body $body
        foreach x [dict get $o -extra] { j #as-is $x }
        if {[dict get $o -delay] ne ""} {
            j delay -ns urn:xmpp:delay -from [dict get $o -by] -stamp [il_stamp [dict get $o -delay]]
        }
    }
}
# It comes live at $s.
proc il_live {s body args} {
    il_at $s
    $::_client conn feed [il_msg $body {*}$args]
}
# The archive's copy $id, archived at $s.
proc il_res {id s body args} {
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [il_stamp $s]
            j #as-is [il_msg $body {*}$args]
        }
    }
}
proc il_page {args} { tacky_catchup_run [dict create complete 1 messages $args] }
proc il_up {} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
}
proc il_present {} {
    $::_client conn feed [j presence -from $::acc/res -to $::acc/res]
}
# The rows of $chat, {body archive-id}, in the chat's order.
proc il_rows {{chat alice@example.com}} {
    lmap r [$::_client message messagestore rows $chat] {
        if {[dict get $r kind] ne "message"} continue
        list [dict get $r body] [dict get $r server_id]
    }
}
proc il_test {name desc body args} {
    uplevel 1 [list test $name $desc {*}$::common -body "
        set ::T0 \[expr {(\[clock seconds\] - 600) * 1000000}\]
        il_at 0
        $body
    " {*}$args]
}

# --- one copy live, the other in the archive ----------------------------

il_test idless-live-and-archived-is-one-row \
    {a live message with no id and its archive copy are one row, which takes the archive's id} {
        il_up
        il_live 1.003 one
        il_at 20
        il_page [il_res 1 1 one]
        il_rows
    } -result {{one 1}}

il_test idless-two-equal-live-are-two-rows \
    {two real "ok" received live in one second are two rows at once, not only after a catch-up} {
        il_up
        il_live 1.001 ok
        il_live 1.003 ok
        il_rows
    } -result {{ok {}} {ok {}}}

il_test idless-two-equal-live-and-archived-are-two-rows \
    {two real "ok" of one millisecond, live and archived, are two rows, each with an archive id, and the archive read again adds none} {
        il_up
        il_live 1.001 ok
        il_live 1.003 ok
        il_at 20
        il_page [il_res 1 1 ok] [il_res 2 1 ok]
        set once [il_rows]
        il_at 60
        il_page [il_res 1 1 ok] [il_res 2 1 ok]
        list [lsort $once] [expr {[il_rows] eq $once}]
    } -result {{{ok 1} {ok 2}} 1}

il_test idless-one-live-one-missed-are-two-rows \
    {of two real "ok" half a second apart one came live and one was sent as the link dropped: the catch-up stores the missed one} {
        il_up
        il_live 1.002 ok
        il_at 20
        il_page [il_res 1 1 ok] [il_res 2 1.5 ok]
        il_rows
    } -result {{ok 1} {ok 2}}

il_test idless-missed-one-read-before-the-live-ones-copy-are-two-rows \
    {the newest page brings the missed "ok" alone and takes the live row; the live one's own copy, on the page below, is then a row of its own} {
        il_up
        il_live 1.002 ok
        il_at 20
        il_page [il_res 2 1.5 ok]
        il_at 40
        il_page [il_res 1 1 ok]
        lsort [il_rows]
    } -result {{ok 1} {ok 2}}

il_test idless-two-equal-across-a-page-border-are-two-rows \
    {two archived "ok" of one second either side of a page's border, one of them live too, are two rows} {
        il_up
        il_live 1.002 ok
        il_at 20
        tacky_catchup_anchor
        $::_client conn fire_interrupted "connection reset"
        il_up
        tacky_catchup_walk [list [list [il_res 1 1 ok]] [list [il_res 2 1.2 ok]]]
        il_rows
    } -result {{ok 1} {ok 2}}

il_test idless-archived-long-after-is-another \
    {an archived "ok" stamped a minute after, or before, the live one is another message} {
        il_up
        il_live 60 ok
        il_at 200
        il_page [il_res 1 1 ok] [il_res 3 120 ok]
        il_rows
    } -result {{ok 1} {ok {}} {ok 3}}

il_test idless-a-stored-pair-is-left-alone \
    {two rows an earlier version stored for one message stay as they are when its archive copy is read again} {
        il_up
        il_live 1.003 one
        $::_client message messagestore store [list [dict create timestamp [expr {$::T0 + 1000000}] \
            chat_jid alice@example.com from_jid alice@example.com from_resource bot body one server_id 1 \
            raw_xml [::tacky::core::xml::write [il_msg one]]]]
        il_at 20
        il_page [il_res 1 1 one]
        il_rows
    } -result {{one 1} {one {}}}

il_test idless-only-the-same-stanza-is-a-copy \
    {the same words from another device, to another address, of another type, or with another element beside them are other messages} {
        il_up
        il_live 1.002 ok
        il_at 20
        il_page [il_res 1 1 ok -from alice@example.com/phone] \
            [il_res 2 1 ok -to user@test.example.com/res] \
            [il_res 3 1 ok -type normal] \
            [il_res 4 1 ok -extra [list [j no-copy -ns urn:xmpp:hints]]]
        list [lindex [il_rows] end] [llength [il_rows]] [lsearch -exact [il_rows] {ok {}}]
    } -match glob -result {{ok *} 5 [0-4]}

il_test idless-a-correction-is-no-copy \
    {a correction with no id of its own whose new words are another message's is not taken for that message, nor changes it} {
        il_up
        il_live 1.002 ok
        il_at 20
        il_page [il_res 1 1 ok] \
            [il_res 2 1.1 ok -extra [list [j replace -ns urn:xmpp:message-correct:0 -id gone]]]
        lsearch -inline -exact [il_rows] {ok 1}
    } -result {ok 1}

il_test idless-corrected-row-is-no-copy \
    {a row corrected since is matched by nothing: the archive's copy of its first words is kept} {
        il_up
        il_live 1.002 ok
        set ts [dict get [lindex [$::_client message messagestore rows alice@example.com] 0] timestamp]
        $::_client message messagestore applyEditAt alice@example.com $ts changed "" \
            [expr {$ts + 5000000}] {encryption {} sender_fp {}}
        il_at 20
        il_page [il_res 1 1 ok]
        lsort [il_rows]
    } -result {{changed {}} {ok 1}}

# --- the archive's page first, the live copy behind it ------------------

il_test idless-live-behind-its-archive-copy-is-one-row \
    {archived while this session is available, the page comes before the live copy: one row; a second "ok" live is a second row} {
        il_up
        il_present
        il_at 1.05
        tacky_mam_answer [tacky_account_query] [list [il_res 1 1 ok]]
        il_live 1.1 ok
        set one [il_rows]
        il_live 1.2 ok
        list $one [il_rows]
    } -result {{{ok 1}} {{ok 1} {ok {}}}}

il_test idless-live-after-a-missed-one-is-another \
    {an "ok" archived before the session was available has no live copy: a live "ok" half a second later is another} {
        il_up
        il_at 1.2
        il_present
        tacky_mam_answer [tacky_account_query] [list [il_res 1 1 ok]]
        il_live 1.5 ok
        il_rows
    } -result {{ok 1} {ok {}}}

# --- routed on from a session that never acked --------------------------

il_test idless-routed-on-is-one-row-a-message \
    {the rig's own order: four messages in a dead link's queue, two of them equal, come again live with the server's delay, and the archive has each twice: four rows} {
        il_up
        foreach {at body} {3.076 froz 3.077 ok 3.077 ok 3.078 three} { il_live 6 $body -delay $at }
        il_page [il_res 10 3.077 froz] [il_res 11 3.077 ok] [il_res 12 3.078 ok] [il_res 13 3.078 three] \
            [il_res 14 6.003 froz -delay 3.076] [il_res 15 6.003 ok -delay 3.077] \
            [il_res 16 6.003 ok -delay 3.077] [il_res 17 6.004 three -delay 3.078]
        lsort [il_rows]
    } -result {{froz 10} {ok 11} {ok 12} {three 13}}

il_test idless-routed-on-after-the-page-is-one-row-a-message \
    {the same with the archive's page read before the routed copies come live} {
        il_up
        il_at 6
        il_page [il_res 11 3.077 ok] [il_res 12 3.078 ok] \
            [il_res 15 6.003 ok -delay 3.077] [il_res 16 6.003 ok -delay 3.077]
        il_live 6.1 ok -delay 3.077
        il_live 6.1 ok -delay 3.077
        il_rows
    } -result {{ok 11} {ok 12}}

il_test idless-delivered-then-routed-on-is-one-row \
    {a message received live, its ack lost with the link, comes again on the next session with the server's delay: one row} {
        tacky_catchup_anchor
        il_up
        $::_client message messagestore store [list [dict create timestamp [expr {$::T0 - 9000000}] \
            chat_jid alice@example.com from_jid alice@example.com body before server_id 0 raw_xml ""]]
        il_live 1.004 ok
        $::_client conn fire_interrupted "connection reset"
        il_at 6
        il_up
        il_live 6.1 ok -delay 1
        il_page [il_res 1 1 ok] [il_res 2 6 ok -delay 1]
        il_rows
    } -result {{before 0} {ok 1}}

il_test idless-held-one-beside-a-delivered-one-are-two-rows \
    {after a reconnection the server hands over a real second "ok" of the same second as one delivered before the drop: two rows once the archive is read} {
        il_up
        il_live 1.004 ok
        $::_client conn fire_interrupted "connection reset"
        il_at 6
        il_up
        il_live 6.1 ok -delay 1.5
        il_page [il_res 1 1 ok] [il_res 2 1.5 ok]
        il_rows
    } -result {{ok 1} {ok 2}}

il_test idless-without-an-archive-both-are-kept \
    {where no archive is known to hold the chat, a delayed "ok" beside a delivered one is kept: nothing could bring it back} {
        il_up
        il_live 1.004 ok
        $::_client conn fire_interrupted "connection reset"
        il_at 6
        il_up
        il_live 6.1 ok -delay 1.5
        llength [il_rows]
    } -result 2

il_test idless-routed-copy-first-keeps-both \
    {the routed copy read before the first one (a page's border between them, newest first): both are kept, as nothing tells which of two equal messages it was} {
        il_up
        il_at 20
        il_page [il_res 15 6 ok -delay 3]
        il_at 40
        il_page [il_res 11 3 ok] [il_res 12 3.1 ok]
        lsort [il_rows]
    } -result {{ok 11} {ok 12} {ok 15}}

il_test idless-opened-omemo-messages-are-each-their-own \
    {two OMEMO messages with one text and no id, opened live in one second, are two rows, and neither is taken for an archived plain one: the ratchet lets no ciphertext through twice} {
        il_up
        il_present
        il_at 1.05
        tacky_mam_answer [tacky_account_query] [list [il_res 1 1 ok]]
        foreach at {1.1 1.2} {
            il_at $at
            set node [il_msg ok]
            dict set node decrypted 1
            $::_client conn feed $node
        }
        lsort [il_rows]
    } -result {{ok 1} {ok {}} {ok {}}}

il_test idless-first-copies-with-a-delay-of-their-own-are-each-a-row \
    {in an archive whose first copies carry the server's delay, two and three equal messages under a second apart, or of one millisecond, are as many rows, and read again no more} {
        il_up
        il_at 20
        set page [list [il_res 1 1.01 yes -delay 1] [il_res 2 1.31 yes -delay 1.3] [il_res 3 1.61 yes -delay 1.6] \
            [il_res 4 5.01 ok -delay 5] [il_res 5 5.41 ok -delay 5.4] \
            [il_res 6 9.01 hm -delay 9] [il_res 7 9.01 hm -delay 9]]
        il_page {*}$page
        set once [il_rows]
        il_at 40
        il_page {*}$page
        list $once [expr {[il_rows] eq $once}]
    } -result {{{yes 1} {yes 2} {yes 3} {ok 4} {ok 5} {hm 6} {hm 7}} 1}

# --- a forged <delay/> --------------------------------------------------

il_test idless-forged-delay-hides-no-one-elses-message \
    {a delay that claims our server's word takes no row of another sender, another device or other words} {
        il_up
        il_at 20
        il_page [il_res 1 1 yes] [il_res 2 1 no -from mallory@example.com/x] \
            [il_res 3 6 yes -from mallory@example.com/x -delay 1] \
            [il_res 4 6 yes -from alice@example.com/phone -delay 1] \
            [il_res 5 6 never -delay 1]
        il_live 21 no -from alice@example.com/bot -delay 1
        list [lsort [il_rows]] [il_rows mallory@example.com]
    } -result {{{never 5} {no {}} {yes 1} {yes 4}} {{no 2} {yes 3}}}

il_test idless-forged-delay-hides-no-answer \
    {"yes" said once more after we wrote something is kept, live and archived, whatever delay it claims} {
        il_up
        il_live 1.002 yes
        il_page [il_res 1 1 yes]
        il_at 30
        tacky message send -acc $acc -chat alice@example.com -body "and now?"
        il_live 40 yes -delay 1
        set live [llength [lsearch -all -glob [il_rows] {yes *}]]
        il_at 60
        il_page [il_res 9 40 yes -delay 1]
        list $live [llength [lsearch -all -glob [il_rows] {yes *}]]
    } -result {2 2}

il_test idless-another-partys-delay-says-nothing \
    {a delay written by the sender or its server is no word on copies: the repeat is kept} {
        il_up
        il_at 20
        il_page [il_res 1 1 ok] [il_res 2 6 ok -delay 1 -by example.com] \
            [il_res 3 8 ok -delay 1 -by alice@example.com]
        il_live 21 ok -delay 1 -by example.com
        il_rows
    } -result {{ok 1} {ok 2} {ok 3} {ok {}}}

# --- rooms, private messages, carbons -----------------------------------

il_test idless-two-equal-in-a-room-are-two-rows \
    {two "ok" of one occupant in one second, with no ids in a room that stamps none, are two rows; a third the room replays as history is still known} {
        il_up
        foreach at {1.1 1.3} {
            il_at $at
            $::_client message ingestLive room@conf.example.com?join \
                [il_msg ok -type groupchat -from room@conf.example.com/bob]
        }
        set two [llength [il_rows room@conf.example.com?join]]
        $::_client message ingestLive room@conf.example.com?join \
            [il_msg ok -type groupchat -from room@conf.example.com/bob -delay 1 -by room@conf.example.com]
        list $two [llength [il_rows room@conf.example.com?join]]
    } -result {2 2}

il_test idless-carbons-of-a-peers-and-our-own-are-one-row-each \
    {a message come as a carbon, the peer's or our own from another device, and its archive copy are one row; two equal are two} {
        il_up
        foreach {at dir from to} {
            1.01 received alice@example.com/bot user@test.example.com/pc
            2.01 sent user@test.example.com/pc alice@example.com
            2.02 sent user@test.example.com/pc alice@example.com
        } {
            il_at $at
            $::_client conn feed [j message -from $acc -to $acc/res -type chat {
                j $dir -ns urn:xmpp:carbons:2 {
                    j forwarded -ns urn:xmpp:forward:0 { j #as-is [il_msg ok -from $from -to $to] }
                }
            }]
        }
        il_at 20
        il_page [il_res 1 1 ok -to user@test.example.com/pc] \
            [il_res 2 2 ok -from user@test.example.com/pc -to alice@example.com] \
            [il_res 3 2 ok -from user@test.example.com/pc -to alice@example.com]
        lsort [il_rows]
    } -result {{ok 1} {ok 2} {ok 3}}

cleanupTests
