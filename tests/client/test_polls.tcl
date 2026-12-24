# Polls, ProcessOne's protocol (urn:fluux:poll:0, docs/protocol/poll-fluux-0.md;
# since 1.2.0, in place of https://ns.another.im/poll/0): the poll and its fallback, votes
# as XEP-0444 reactions tallied by §7, <poll-closed/> checked by §5.6 and,
# for a poll not stored, by the archive (§5.7), and the <poll-results/> IQ
# (§6) in both roles. The cases follow the intent of Fluux Messenger's own
# tests (poll.test.ts, Poll.test.ts), written anew.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]
set NS urn:fluux:poll:0
set ROOM room@muc.example.com
set CHAT room@muc.example.com?join

proc pl_rows {chat} {
    dict get [$::_client message messagestore get latest $chat] messages
}
proc pl_last {chat} { lindex [pl_rows $chat] end }
proc pl_poll {chat} { dict get [pl_last $chat] content poll }
proc pl_written {{tag message}} {
    lmap s [$::_client conn get_written] {
        if {[dict get $s tag] ne $tag} continue
        set s
    }
}
proc pl_plain {jid} { $::_client omemo set_enabled -jid $jid -value 0 }
proc pl_counts {poll} { lmap o [dict get $poll options] { dict get $o count } }

# Join $::ROOM as `me` (occupant id occ-me where the room vouches for ids).
proc pl_join {{features {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2}}} {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client muc join -jid $::ROOM -nick me
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::ROOM
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    $::_client conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            foreach f $features { j feature -var $f }
        }
    }]
    set vouch [expr {"urn:xmpp:occupant-id:0" in $features}]
    pl_occupant me [expr {$vouch ? "occ-me" : ""}] user@test.example.com/res 1
    $::_client omemo set_enabled -jid $::ROOM -value 0
}

proc pl_occupant {nick occ {real ""} {self 0}} {
    set item [list -role participant -affiliation member]
    if {$real ne ""} { lappend item -jid $real }
    $::_client conn feed [j presence -from $::ROOM/$nick {
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j x -ns http://jabber.org/protocol/muc#user {
            j item {*}$item
            if {$self} { j status -code 110 }
        }
    }]
}

# Answer the disco#info questions to $::ROOM written since the last clear
# (mam asks the archive for urn:xmpp:mam:2#extended before a query by id).
proc pl_room_disco {{features {urn:xmpp:mam:2 urn:xmpp:mam:2#extended}}} {
    foreach st [pl_written iq] {
        if {[xsearch $st -get @to] ne $::ROOM
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        $::_client conn feed [j iq -type result -from $::ROOM -id [xsearch $st -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                foreach f $features { j feature -var $f }
            }
        }]
    }
}

# The room's reflection of the last message we wrote to it, with stanza-id $sid.
proc pl_reflect {sid} {
    foreach st [pl_written] {
        if {[xsearch $st -get @to] eq $::ROOM} { set last $st }
    }
    dict set last attrs from $::ROOM/me
    dict unset last attrs to
    dict lappend last children [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me] \
        [j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::ROOM]
    $::_client conn feed $last
    return $last
}

# An occupant's poll in the room: stanza-id $sid, message id $id.
proc pl_room_poll {nick occ id sid {title Lunch?} {attrs {}} {options {{1️⃣ Pizza} {2️⃣ Sushi} {3️⃣ Tacos}}}} {
    $::_client conn feed [j message -type groupchat -id $id -from $::ROOM/$nick {
        j body -body "📊 Poll: $title"
        j poll -ns $::NS {*}$attrs {
            j title -body $title
            foreach o $options { j option -emoji [lindex $o 0] -body [lindex $o 1] }
        }
        j fallback -ns urn:xmpp:fallback:0 -for $::NS { j body }
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::ROOM
    }]
}

# An occupant's reaction set on the room's message $target.
proc pl_react {nick occ target emojis {sid ""}} {
    $::_client conn feed [j message -type groupchat -id r-[incr ::plR] -from $::ROOM/$nick {
        j reactions -ns urn:xmpp:reactions:0 -id $target {
            foreach e $emojis { j reaction -body $e }
        }
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j stanza-id -ns urn:xmpp:sid:0 -id [expr {$sid eq "" ? "rs-$::plR" : $sid}] -by $::ROOM
    }]
}

# A <poll-closed/> from $nick naming $id.
proc pl_room_close {nick occ id sid {title Lunch?} {tallies {{1️⃣ Pizza 3} {2️⃣ Sushi 1}}}} {
    $::_client conn feed [j message -type groupchat -id c-$sid -from $::ROOM/$nick {
        j body -body "📊 Poll closed: $title"
        j poll-closed -ns $::NS -message-id $id {
            j title -body $title
            foreach t $tallies {
                j tally -emoji [lindex $t 0] -label [lindex $t 1] -count [lindex $t 2]
            }
        }
        j fallback -ns urn:xmpp:fallback:0 -for $::NS { j body }
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::ROOM
    }]
}

# A row-shaped poll for poll_view: options with the default emojis.
proc pl_view {poll sets {chat bob@example.com}} {
    poll_view [dict create poll $poll chat_jid $chat server_id s1 origin_id o1 own_id ""] $sets
}
proc pl_set {label emojis {own 0} {ts 1}} { list $label $own $emojis $ts }

# --- the poll ---------------------------------------------------------------

test polls-send-writes-the-fluux-poll \
    {polls send writes <poll xmlns='urn:fluux:poll:0'/> with its title and numbered options, the fallback body in Fluux's shape marked whole with an empty <body/> as poll-fluux-0.md writes it (M25), and <store/>; the row is a poll with no votes} \
    {*}$common -body {
        pl_plain bob@example.com
        $::_client conn clear
        set ts [tacky polls send -acc $acc -jid bob@example.com -question Lunch? \
            -options {Pizza Sushi Tacos}]
        set st [lindex [pl_written] end]
        set row [pl_last bob@example.com]
        set p [dict get $row content poll]
        list [expr {[dict get $row timestamp] == $ts}] \
             [xsearch $st poll -ns $NS title -get body] \
             [xsearch $st poll -ns $NS option -gather @emoji] \
             [xsearch $st poll -ns $NS option -gather body] \
             [xsearch $st poll -ns $NS -get @allow-multiple] \
             [xsearch $st body -get body] \
             [xsearch $st fallback -ns urn:xmpp:fallback:0 -get @for] \
             [llength [xsearch $st store -ns urn:xmpp:hints]] \
             [dict get [lindex [dict get $p options] 1] emoji] [pl_counts $p] \
             [dict get $p total] [dict get $p allow_multiple] [dict get $p closed] \
             [expr {[dict get $p id] eq [dict get $row origin_id]}] \
             [llength [xsearch $st fallback -ns urn:xmpp:fallback:0 body]]
    } -result [list 1 Lunch? {1️⃣ 2️⃣ 3️⃣} {Pizza Sushi Tacos} {} \
        "\U0001F4CA Poll: Lunch?\n1️⃣ Pizza\n2️⃣ Sushi\n3️⃣ Tacos" $NS 1 2️⃣ {0 0 0} 0 0 0 1 1]

test polls-send-settings-description-deadline-and-emojis \
    {allow_multiple, hide_results and a deadline are attributes, the description an element and the fallback's second line; custom emojis replace the numbered ones} \
    {*}$common -body {
        pl_plain bob@example.com
        $::_client conn clear
        tacky polls send -acc $acc -jid bob@example.com -question Q -options {a b} \
            -emojis {🍕 🍣} -description "Pick one" -allow_multiple 1 -hide_results 1 \
            -deadline [expr {[clock scan 2099-01-01T12:00:00Z -format %Y-%m-%dT%H:%M:%SZ -gmt 1] * 1000000}]
        set st [lindex [pl_written] end]
        set p [pl_poll bob@example.com]
        list [xsearch $st poll -ns $NS -get {@allow-multiple @hide-results @deadline}] \
             [xsearch $st poll -ns $NS description -get body] \
             [xsearch $st poll -ns $NS option -gather @emoji] [xsearch $st body -get body] \
             [dict get $p description] [dict get $p hide_results] [dict get $p allow_multiple] \
             [expr {[dict get $p deadline] > 0}]
    } -result [list {true true 2099-01-01T12:00:00Z} {Pick one} {🍕 🍣} \
        "\U0001F4CA Poll: Q\nPick one\n🍕 a\n🍣 b" {Pick one} 1 1 1]

test polls-send-limits \
    {two to nine options with the numbered emojis, more only with -emojis, one emoji each and all different; fewer than two refused} \
    {*}$common -body {
        pl_plain bob@example.com
        set ten [lmap i {1 2 3 4 5 6 7 8 9 10} { set i o$i }]
        list [catch {tacky polls send -acc $acc -jid bob@example.com -question Q -options {a}}] \
             [catch {tacky polls send -acc $acc -jid bob@example.com -question Q -options $ten} e] $e \
             [catch {tacky polls send -acc $acc -jid bob@example.com -question Q -options $ten \
                -emojis {🍎 🍐 🍊 🍋 🍌 🍉 🍇 🍓 🍒 🥝}}] \
             [catch {tacky polls send -acc $acc -jid bob@example.com -question Q -options {a b} -emojis {🍎 🍎}}] \
             [catch {tacky polls send -acc $acc -jid bob@example.com -question Q -options {a b} -emojis {🍎 ab}}] \
             [catch {tacky polls send -acc $acc -jid bob@example.com -question Q -options {a b} -emojis {🍎}}]
    } -result {1 1 {polls send: past 9 options each needs its emoji (-emojis)} 0 1 1 1}

test polls-received-poll-is-a-poll-row \
    {a received poll is a poll row: options without an emoji or a label skipped, description, hide-results and deadline read; one left with fewer than two options is the text of its body} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id P1 -from bob@example.com/pc {
            j body -body "📊 Poll: Q"
            j poll -ns $NS -allow-multiple true -hide-results true -deadline 2099-01-01T00:00:00Z {
                j title -body Q
                j description -body D
                j option -emoji 1️⃣ -body a
                j option -body nobody
                j option -emoji 2️⃣
                j option -emoji 🎉 -body c
            }
            j fallback -ns urn:xmpp:fallback:0 -for $NS { j body }
        }]
        set p [pl_poll bob@example.com]
        set a [list [lmap o [dict get $p options] { dict get $o emoji }] \
            [lmap o [dict get $p options] { dict get $o label }] [dict get $p description] \
            [dict get $p allow_multiple] [dict get $p hide_results] \
            [expr {[dict get $p deadline] == [clock scan 2099-01-01T00:00:00Z -format %Y-%m-%dT%H:%M:%SZ -gmt 1] * 1000000}] \
            [dict get $p id]]
        $::_client conn feed [j message -type chat -id P2 -from bob@example.com/pc {
            j body -body "📊 Poll: R"
            j poll -ns $NS { j title -body R; j option -emoji 1️⃣ -body a; j option -body b }
        }]
        set c [dict get [pl_last bob@example.com] content]
        list $a [dict get $c type] [dict get $c body]
    } -result {{{1️⃣ 🎉} {a c} D 1 1 1 P1} text {📊 Poll: R}}

# --- the tally (§7) ---------------------------------------------------------

test polls-tally-single-vote-counts-the-last-option \
    {on a single-answer poll a voter with several option emojis (a legacy client) counts once, for the last option in option order; non-poll emojis count for nothing; the total is the voters} \
    -body {
        set poll {question Q options {a b c} emojis {1️⃣ 2️⃣ 3️⃣} multiple 0}
        set v [pl_view $poll [dict create \
            alice [pl_set alice {1️⃣ 2️⃣}] bob [pl_set bob {1️⃣ 👍}] \
            carol [pl_set carol {👍}] dave [pl_set dave {3️⃣ 1️⃣ 2️⃣}]]]
        list [pl_counts $v] [dict get $v total] [dict get $v votes] \
            [lmap o [dict get $v options] { dict get $o voters }]
    } -result {{1 1 1} 3 {alice 1 bob 0 dave 2} {bob alice dave}}

test polls-tally-multi-vote-counts-every-option \
    {on a multiple-answer poll each option emoji counts; a voter of several options is one voter in the total} \
    -body {
        set poll {question Q options {a b c} emojis {1️⃣ 2️⃣ 3️⃣} multiple 1}
        set v [pl_view $poll [dict create \
            alice [pl_set alice {1️⃣ 2️⃣ 3️⃣}] bob [pl_set bob {2️⃣}]]]
        list [pl_counts $v] [dict get $v total] [dict get $v votes]
    } -result {{1 2 1} 2 {alice {0 1 2} bob 1}}

test polls-tally-custom-and-duplicate-emojis \
    {custom emojis count as the numbered ones do; two options sharing an emoji both count it, the last of them on a single-answer poll; our own set is my_choices} \
    -body {
        set a [pl_view {question Q options {x y} emojis {🍕 🍣}} \
            [dict create me [pl_set me {🍣} 1] bob [pl_set bob {🍕}]]]
        set b [pl_view {question Q options {x y z} emojis {🍕 🍕 🍣} multiple 0} \
            [dict create bob [pl_set bob {🍕}]]]
        set c [pl_view {question Q options {x y z} emojis {🍕 🍕 🍣} multiple 1} \
            [dict create bob [pl_set bob {🍕}]]]
        list [pl_counts $a] [dict get $a my_choices] [pl_counts $b] [pl_counts $c]
    } -result {{1 1} 1 {0 1 0} {1 1 0}}

test polls-tally-a-vote-withdrawn-after-the-creators-answer-ends-the-answer \
    {the creator's <poll-results/> answer counts while no reaction came after it: a voter withdrawing (a set with no option emoji left) after the answer is such a reaction, so the counts are the reactions' again (audit W1-5)} \
    -body {
        set poll {question Q options {a b} emojis {1️⃣ 2️⃣} multiple 0
            answer {at 10 closed 0 tallies {{emoji 1️⃣ label a count 5} {emoji 2️⃣ label b count 0}}}}
        set before [pl_view $poll [dict create bob [pl_set bob {1️⃣} 0 5]]]
        set after [pl_view $poll [dict create bob [pl_set bob {} 0 20]]]
        list [dict get $before results] [pl_counts $before] [dict get $after results] [pl_counts $after]
    } -result {1 {5 0} 0 {0 0}}

test polls-tally-a-1-1-poll-of-1-1-x-gets-numbered-emojis \
    {a https://ns.another.im/poll/0 poll stored before 1.2.0 (no emojis) is tallied with the numbered set, its closed results read} \
    -body {
        set v [pl_view {question Q options {a b} multiple 0 closed 1
            results {total 7 options {{id 0 voters 2} {id 1 voters 5}}}} {}]
        list [lmap o [dict get $v options] { dict get $o emoji }] [pl_counts $v] \
            [dict get $v results] [dict get $v closed]
    } -result {{1️⃣ 2️⃣} {2 5} 1 1}

# --- voting (§4) ------------------------------------------------------------

test polls-vote-is-our-reaction-set \
    {polls vote sends our reactions on the poll: the chosen emoji in place of the poll emoji we had, our other reactions kept; an empty vote withdraws; my_choices follows} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn feed [j message -type chat -id P1 -from bob@example.com/pc {
            j body -body "📊 Poll: Q"
            j poll -ns $NS { j title -body Q; j option -emoji 1️⃣ -body a; j option -emoji 2️⃣ -body b }
        }]
        set ts [dict get [pl_last bob@example.com] timestamp]
        tacky message react -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com $ts] -emoji 👍
        tacky polls vote -acc $acc -jid bob@example.com -id P1 -choices {0}
        tacky polls vote -acc $acc -jid bob@example.com -id P1 -choices {1}
        set st [lindex [pl_written] end]
        set a [list [xsearch $st reactions -ns urn:xmpp:reactions:0 -get @id] \
            [xsearch $st reactions -ns urn:xmpp:reactions:0 reaction -gather body] \
            [dict get [pl_poll bob@example.com] my_choices] [pl_counts [pl_poll bob@example.com]]]
        tacky polls vote -acc $acc -jid bob@example.com -id P1 -choices {}
        set st [lindex [pl_written] end]
        list $a [xsearch $st reactions -ns urn:xmpp:reactions:0 reaction -gather body] \
            [dict get [pl_poll bob@example.com] my_choices]
    } -result {{P1 {👍 2️⃣} 1 {0 1}} 👍 {}}

test polls-vote-refusals \
    {a vote is refused for no such poll, an option out of range, two on a single-answer poll, a closed poll and one past its deadline} \
    {*}$common -body {
        $::_client conn feed [j message -type chat -id P1 -from bob@example.com/pc {
            j poll -ns $NS { j title -body Q; j option -emoji 1️⃣ -body a; j option -emoji 2️⃣ -body b }
        }]
        $::_client conn feed [j message -type chat -id P2 -from bob@example.com/pc {
            j poll -ns $NS -deadline 2001-01-01T00:00:00Z {
                j title -body Old; j option -emoji 1️⃣ -body a; j option -emoji 2️⃣ -body b }
        }]
        set out {}
        foreach {id ch} {nope 0 P1 5 P1 {0 1} P2 0} {
            catch {tacky polls vote -acc $acc -jid bob@example.com -id $id -choices $ch} e
            lappend out $e
        }
        set out
    } -result {{polls vote: no such poll} {polls vote: no option 5} {polls vote: the poll takes one answer} {polls vote: the poll's deadline has passed}}

test polls-a-contacts-reaction-is-a-vote \
    {in a 1:1 chat the contact's reactions on the poll are its votes, keyed by its bare JID, each change a polls <Updated>; a reaction of non-poll emojis is none} \
    {*}$common -body {
        pl_plain bob@example.com
        set ts [tacky polls send -acc $acc -jid bob@example.com -question Q -options {a b}]
        set pid [dict get [pl_poll bob@example.com] id]
        set ::upd {}
        tacky listen polls <Updated> -jid bob@example.com \
            {apply {{ev} { lappend ::upd [lmap o [dict get $ev -poll options] { dict get $o count }] }}}
        foreach set {{2️⃣} {👍 1️⃣} {👍}} {
            $::_client conn feed [j message -type chat -id r[incr ::n] -from bob@example.com/pc {
                j reactions -ns urn:xmpp:reactions:0 -id $pid { foreach e $set { j reaction -body $e } }
            }]
        }
        list $::upd [dict get [pl_poll bob@example.com] votes] [llength [pl_rows bob@example.com]]
    } -result {{{0 1} {1 0} {0 0}} {} 1}

# --- rooms --------------------------------------------------------------------

test polls-room-reactions-are-votes-by-occupant-id \
    {in a room the occupants' reactions are the votes, keyed by occupant id and named by nick; a reaction without an occupant id is dropped (fail-closed) and counts for nothing} \
    {*}$common -body {
        pl_join
        pl_occupant alice occ-a alice@example.org/pc
        pl_room_poll alice occ-a fluux-1 s-1
        pl_react bob occ-b s-1 {1️⃣}
        pl_react carol occ-c s-1 {1️⃣ 2️⃣}
        pl_react mallory "" s-1 {3️⃣}
        set p [pl_poll $CHAT]
        list [pl_counts $p] [dict get $p votes] [lmap o [dict get $p options] { dict get $o voters }] \
            [dict get $p id]
    } -result {{1 1 0} {occ-b 0 occ-c 1} {bob carol {}} s-1}

test polls-room-our-vote-reacts-on-the-stanza-id \
    {our vote on a room's poll is a groupchat reaction naming the poll's stanza-id} \
    {*}$common -body {
        pl_join
        pl_room_poll alice occ-a fluux-1 s-1
        $::_client conn clear
        tacky polls vote -acc $acc -jid $CHAT -id s-1 -choices {2}
        set st [lindex [pl_written] end]
        list [xsearch $st -get {@to @type}] [xsearch $st reactions -ns urn:xmpp:reactions:0 -get @id] \
            [xsearch $st reactions -ns urn:xmpp:reactions:0 reaction -gather body] \
            [dict get [pl_poll $CHAT] my_choices]
    } -result [list [list $ROOM groupchat] s-1 3️⃣ 2]

test polls-room-close-of-ours \
    {polls close of our room poll writes <poll-closed/> naming the poll's message id, with its title, a tally per option (label, count, voters) and the fallback; the close is a verified row of its own and our poll is closed with those counts} \
    {*}$common -body {
        pl_join
        set ts [tacky polls send -acc $acc -jid $CHAT -question Lunch? -options {Pizza Sushi}]
        set sent [pl_reflect s-9]
        set oid [xsearch $sent -get @id]
        pl_react bob occ-b s-9 {2️⃣}
        pl_react carol occ-c s-9 {2️⃣}
        $::_client conn clear
        tacky polls close -acc $acc -jid $CHAT -id s-9
        set st [lindex [pl_written] end]
        set pc [lindex [xsearch $st poll-closed -ns $NS] 0]
        set rows [pl_rows $CHAT]
        set poll [dict get [lindex $rows 0] content poll]
        set closer [dict get [lindex $rows end] content poll]
        list [expr {[xsearch $pc -get @message-id] eq $oid}] [xsearch $pc title -get body] \
             [lmap t [xsearch $pc tally] { xsearch $t -get {@emoji @label @count @voters} }] \
             [xsearch $st body -get body] [xsearch $st fallback -ns urn:xmpp:fallback:0 -get @for] \
             [dict get $poll closed] [pl_counts $poll] [dict get $poll results] \
             [expr {[dict get $closer closes] eq $oid}] [dict get $closer verified] [pl_counts $closer] \
             [catch {tacky polls vote -acc $acc -jid $CHAT -id s-9 -choices 0}]
    } -result [list 1 Lunch? {{1️⃣ Pizza 0 {}} {2️⃣ Sushi 2 bob,carol}} \
        "\U0001F4CA Poll closed: Lunch?\n1️⃣ Pizza: 0\n2️⃣ Sushi: 2" $NS \
        1 {0 2} 1 1 1 {0 2} 1]

test polls-only-the-creator-closes \
    {polls close of someone else's poll is refused} \
    {*}$common -body {
        pl_join
        pl_room_poll alice occ-a fluux-1 s-1
        list [catch {tacky polls close -acc $acc -jid $CHAT -id s-1} e] $e
    } -result {1 {polls close: only its creator closes a poll}}

# --- <poll-closed/> verification (§5.6) -----------------------------------------

test polls-close-from-the-creator-closes-the-poll \
    {a <poll-closed/> from the poll's creator (the same occupant id, even under another nick) closes it with the creator's tallies, which are the counts; the close is a verified row; reactions after it change nothing} \
    {*}$common -body {
        pl_join
        pl_room_poll alice occ-a fluux-1 s-1
        pl_react bob occ-b s-1 {1️⃣}
        pl_room_close alice-renamed occ-a fluux-1 s-2
        set rows [pl_rows $CHAT]
        set p [dict get [lindex $rows 0] content poll]
        set c [dict get [lindex $rows end] content poll]
        pl_react carol occ-c s-1 {2️⃣}
        set p2 [dict get [lindex [pl_rows $CHAT] 0] content poll]
        list [dict get $p closed] [pl_counts $p] [dict get $p results] [dict get $p total] \
            [dict get $c closes] [dict get $c verified] [pl_counts $p2]
    } -result {1 {3 1 0} 1 4 fluux-1 1 {3 1 0}}

test polls-close-checks \
    {a <poll-closed/> from another occupant, with another title or with an emoji the poll has not is no close: the poll stays open and the close is the text of its body; a subset of the poll's emojis is a close} \
    {*}$common -body {
        pl_join
        set out {}
        foreach {n case} {1 other 2 title 3 emoji 4 subset} {
            pl_room_poll alice occ-a f$n s$n
            switch $case {
                other  { pl_room_close eve occ-e f$n c$n }
                title  { pl_room_close alice occ-a f$n c$n Fake }
                emoji  { pl_room_close alice occ-a f$n c$n Lunch? {{1️⃣ Pizza 3} {🎉 Party 2}} }
                subset { pl_room_close alice occ-a f$n c$n Lunch? {{1️⃣ Pizza 3}} }
            }
            set rows [pl_rows $CHAT]
            set c [dict get [lindex $rows end] content]
            set p [dict get [lindex $rows end-1] content poll]
            lappend out $case [dict get $c type] [dict get $p closed]
        }
        set out
    } -result {other text 0 title text 0 emoji text 0 subset poll 1}

test polls-close-by-nick-where-the-room-vouches-for-no-ids \
    {in a room that vouches for no occupant ids the creator is its nick: the same nick closes, another does not} \
    {*}$common -body {
        pl_join {http://jabber.org/protocol/muc urn:xmpp:sid:0}
        pl_room_poll alice "" f1 s1
        pl_room_close bob "" f1 c1
        set a [dict get [lindex [pl_rows $CHAT] end] content type]
        pl_room_close alice "" f1 c2
        set rows [pl_rows $CHAT]
        list $a [dict get [lindex $rows end] content type] [dict get [lindex $rows 0] content poll closed]
    } -result {text poll 1}

test polls-close-of-an-encrypted-poll-must-be-encrypted \
    {a <poll-closed/> in the clear does not close a poll that came encrypted (the check of a correction: the same encryption, the same device)} \
    {*}$common -body {
        pl_join
        $::_client message messagestore store [list [dict create timestamp 1000 chat_jid $CHAT from_jid $ROOM/alice \
            from_resource alice body "📊 Poll: Lunch?" server_id s1 origin_id f1 own_id "" \
            occupant_id occ-a encryption omemo sender_fp ab12 \
            poll {question Lunch? options {Pizza Sushi} emojis {1️⃣ 2️⃣} multiple 0 hide_results 0 closed 0}]]
        pl_room_close alice occ-a f1 c1
        set rows [pl_rows $CHAT]
        list [dict get [lindex $rows end] content type] [dict get [lindex $rows 0] content poll closed]
    } -result {text 0}

# Our own close of our own poll that went under OMEMO 2 (issue #98): the
# close row `polls close` stores is ours and verified already, whatever
# encryption it went under; one read off the wire is held to the poll's.
set ::PL_BOB bob@example.com

# Our 1:1 poll with bob at 1000 (own id f1), sent under $profiles.
proc pl_own_poll_1to1 {profiles} {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client message messagestore store [list [dict create timestamp 1000 chat_jid $::PL_BOB \
        body "📊 Poll: Lunch?" server_id s1 origin_id f1 own_id f1 encryption omemo \
        omemo_profiles $profiles from_jid user@test.example.com from_resource res \
        poll {question Lunch? options {Pizza Sushi} emojis {1️⃣ 2️⃣} multiple 0 hide_results 0 closed 0}]]
}

# A close row of ours naming f1 at 2000, stored as is: under $profiles,
# `verified` $verified (1 as polls close writes it, 0 as one read off the
# wire, e.g. our other device's by carbon); answers {the poll closed, the
# close row's content type}.
proc pl_own_close_row {profiles verified} {
    $::_client message messagestore store [list [dict create timestamp 2000 chat_jid $::PL_BOB \
        body "📊 Poll closed: Lunch?" server_id "" origin_id c1 own_id c1 encryption omemo \
        omemo_profiles $profiles from_jid user@test.example.com from_resource res \
        poll [dict create closes f1 question Lunch? tallies {} verified $verified]]]
    set rows [pl_rows $::PL_BOB]
    list [dict getdef [dict get [lindex $rows 0] content poll] closed 0] \
        [dict get [lindex $rows end] content type]
}

test polls-close-of-ours-parked-for-keys-closes-our-encrypted-poll \
    {polls close of our 1:1 poll that went under OMEMO 2, while OMEMO is not ready: the close is parked (no OMEMO profile yet) and our poll is closed here all the same, the close a verified row (issue #98)} \
    {*}$common -body {
        pl_own_poll_1to1 v2
        tacky polls close -acc $acc -jid $::PL_BOB -id f1
        set rows [pl_rows $::PL_BOB]
        set last [lindex $rows end]
        list [dict get [lindex $rows 0] content poll closed] [dict get $last encryption] \
            [dict get $last server_status] [dict get $last omemo_profiles] \
            [dict get $last content type] [dict get $last content poll verified]
    } -result {1 omemo pending {} poll 1}

test polls-close-of-ours-under-0.3-closes-our-v2-poll \
    {our close as polls close stores it, gone under 0.3 alone, closes our poll that went under OMEMO 2 (issue #98)} \
    {*}$common -body {
        pl_own_poll_1to1 {v2 legacy}
        pl_own_close_row legacy 1
    } -result {1 poll}

test polls-close-of-ours-read-under-0.3-does-not-close-our-v2-poll \
    {a close with our address read off the wire under 0.3 (not verified yet) does not close our poll that went under OMEMO 2: its pointer lies beside the ciphertext, where the server can write one} \
    {*}$common -body {
        pl_own_poll_1to1 {v2 legacy}
        pl_own_close_row legacy 0
    } -result {0 text}

test polls-close-of-ours-closes-only-our-own-poll \
    {a verified close of ours does not close bob's poll of the same id} \
    {*}$common -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn fire_ready 0
        $::_client message messagestore store [list [dict create timestamp 1000 chat_jid $::PL_BOB \
            body "📊 Poll: Lunch?" server_id s1 origin_id f1 own_id "" encryption omemo \
            omemo_profiles v2 from_jid $::PL_BOB from_resource phone sender_fp ab12 \
            poll {question Lunch? options {Pizza Sushi} emojis {1️⃣ 2️⃣} multiple 0 hide_results 0 closed 0}]]
        pl_own_close_row v2 1
    } -result {0 text}

# --- deferred verification by the archive (§5.7) -------------------------------

test polls-close-of-a-poll-not-stored-waits-and-asks-the-archive \
    {a <poll-closed/> whose poll is not stored is shown on trust (a closed poll, not verified) and the room's archive, listing urn:xmpp:mam:2#extended, is asked for the poll by the ids field; when the archive brings it the close is checked and closes it} \
    {*}$common -body {
        pl_join
        $::_client conn clear
        pl_room_close alice occ-a f1 c1
        pl_room_disco
        set c [dict get [pl_last $CHAT] content poll]
        set q ""
        foreach st [pl_written iq] {
            if {[xsearch $st query -ns urn:xmpp:mam:2] ne ""} { set q $st }
        }
        set field [lindex [lmap f [xsearch $q query -ns urn:xmpp:mam:2 x -ns jabber:x:data field] {
            expr {[xsearch $f -get @var] eq "ids" ? [xsearch $f value -get body] : [continue]}
        }] 0]
        set qid [xsearch $q query -ns urn:xmpp:mam:2 -get @queryid]
        $::_client conn feed [j message -from $ROOM {
            j result -ns urn:xmpp:mam:2 -queryid $qid -id s1 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2026-11-01T10:00:00Z
                    j message -type groupchat -id f1 -from $ROOM/alice {
                        j body -body "📊 Poll: Lunch?"
                        j poll -ns $NS { j title -body Lunch?; j option -emoji 1️⃣ -body Pizza
                            j option -emoji 2️⃣ -body Sushi }
                        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-a
                    }
                }
            }
        }]
        $::_client conn feed [j iq -type result -from $ROOM -id [xsearch $q -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
        set rows [pl_rows $CHAT]
        set p [dict get [lindex $rows 0] content poll]
        set c2 [dict get [lindex $rows end] content poll]
        list [dict get $c closed] [dict get $c verified] [pl_counts $c] $field \
            [dict get $p question] [dict get $p closed] [pl_counts $p] [dict get $c2 verified]
    } -result {1 0 {3 1} f1 Lunch? 1 {3 1} 1}

test polls-close-checked-when-the-archive-brings-a-wrong-poll \
    {a poll the archive brings that the close does not match (another author) is stored and stays open, and the close becomes words; a result naming another id (an archive that ignored the field) is not stored} \
    {*}$common -body {
        pl_join
        $::_client conn clear
        pl_room_close alice occ-a f1 c1
        pl_room_disco
        foreach st [pl_written iq] {
            if {[xsearch $st query -ns urn:xmpp:mam:2] ne ""} { set q $st }
        }
        set qid [xsearch $q query -ns urn:xmpp:mam:2 -get @queryid]
        foreach {sid id who occ} {s9 other eve occ-e s1 f1 eve occ-e} {
            $::_client conn feed [j message -from $ROOM {
                j result -ns urn:xmpp:mam:2 -queryid $qid -id $sid {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp 2026-11-01T10:00:00Z
                        j message -type groupchat -id $id -from $ROOM/$who {
                            j body -body "📊 Poll: Lunch?"
                            j poll -ns $NS { j title -body Lunch?; j option -emoji 1️⃣ -body Pizza
                                j option -emoji 2️⃣ -body Sushi }
                            j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
                        }
                    }
                }
            }]
        }
        $::_client conn feed [j iq -type result -from $ROOM -id [xsearch $q -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
        # The page is an island behind holes: read the rows by their ids.
        set ms [list $::_client message messagestore]
        set p [{*}$ms rowByTarget $CHAT s1]
        list [expr {[{*}$ms rowByTarget $CHAT s9] eq ""}] [dict get $p origin_id] \
            [dict get [dict get $p poll] closed] \
            [dict get [lindex [pl_rows $CHAT] end] content type]
    } -result {1 f1 0 text}

test polls-close-of-a-poll-not-stored-asks-no-archive-without-the-extended-query \
    {an archive whose disco#info lacks urn:xmpp:mam:2#extended is not asked for the poll by id (it would refuse the field or answer its tail): the close stays shown on trust} \
    {*}$common -body {
        pl_join
        $::_client conn clear
        pl_room_close alice occ-a f1 c1
        pl_room_disco {urn:xmpp:mam:2}
        set c [dict get [pl_last $CHAT] content poll]
        set queries 0
        foreach st [pl_written iq] {
            if {[xsearch $st query -ns urn:xmpp:mam:2] ne ""} { incr queries }
        }
        list $queries [dict get $c closed] [dict get $c verified]
    } -result {0 1 0}

# --- the results IQ (§6) --------------------------------------------------------

test polls-results-iq-answered-for-our-poll \
    {a <poll-results/> get from an occupant of the room (its real JID among the occupants) is answered for a poll of ours with its tally and closed='false'; from anyone else, or for a poll not ours, item-not-found} \
    {*}$common -body {
        pl_join
        pl_occupant bob occ-b bob@example.org/pc
        tacky polls send -acc $acc -jid $CHAT -question Lunch? -options {Pizza Sushi}
        set oid [xsearch [pl_reflect s-9] -get @id]
        pl_room_poll alice occ-a f1 s-1
        pl_react bob occ-b s-9 {1️⃣}
        set out {}
        foreach {from id} [list bob@example.org/pc $oid eve@example.org/x $oid bob@example.org/pc f1] {
            $::_client conn clear
            $::_client conn feed [j iq -type get -id q[incr ::n] -from $from -to user@test.example.com/res {
                j poll-results -ns $NS -message-id $id -room $ROOM
            }]
            set st [lindex [pl_written iq] end]
            set pr [lindex [xsearch $st poll-results -ns $NS] 0]
            if {$pr eq ""} {
                lappend out [xsearch $st -get @type] [llength [xsearch $st error item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas]]
            } else {
                lappend out [xsearch $st -get @type] [xsearch $pr -get @closed] \
                    [lmap t [xsearch $pr tally] { xsearch $t -get {@emoji @count} }]
            }
        }
        set out
    } -result {result false {{1️⃣ 1} {2️⃣ 0}} error 1 error 1}

test polls-results-asks-the-creator \
    {polls results asks the creator's real JID for the tally; its answer is the count (results) until a newer reaction, and an answer saying closed closes the poll} \
    {*}$common -body {
        pl_join
        pl_occupant alice occ-a alice@example.org/pc
        pl_room_poll alice occ-a f1 s-1
        set ::got ""
        $::_client conn clear
        tacky polls results -acc $acc -jid $CHAT -id s-1 -command {apply {{p} { set ::got $p }}}
        set st [lindex [pl_written iq] end]
        set pr [lindex [xsearch $st poll-results -ns $NS] 0]
        set ask [list [xsearch $st -get {@to @type}] [xsearch $pr -get {@message-id @room}]]
        $::_client conn feed [j iq -type result -id [xsearch $st -get @id] -from alice@example.org/pc {
            j poll-results -ns $NS -message-id f1 -closed false {
                j tally -emoji 1️⃣ -label Pizza -count 4
                j tally -emoji 2️⃣ -label Sushi -count 1
                j tally -emoji 🎉 -label Party -count 9
            }
        }]
        set a [list [pl_counts $::got] [dict get $::got results] [dict get $::got closed]]
        after 2
        pl_react bob occ-b s-1 {2️⃣}
        set b [pl_counts [pl_poll $CHAT]]
        list $ask $a $b [dict get [pl_poll $CHAT] results]
    } -result [list [list {alice@example.org/pc get} [list f1 $ROOM]] {{4 1 0} 1 0} {0 1 0} 0]

# The review's B-L2 (2026-11-07): where the room vouches for no occupant
# ids, the creator is asked by nick, which another may hold now.
proc pl_answer_closed {} {
    set st [lindex [pl_written iq] end]
    $::_client conn feed [j iq -type result -id [xsearch $st -get @id] -from alice@example.org/pc {
        j poll-results -ns $::NS -message-id f1 -closed true {
            j tally -emoji 1️⃣ -label Pizza -count 7
        }
    }]
}

test polls-results-closed-by-a-nick-match-does-not-close \
    {in a room without occupant ids a creator's answer saying closed is kept as its answer but does not close the poll; under occupant ids it does} \
    {*}$common -body {
        pl_join {http://jabber.org/protocol/muc urn:xmpp:sid:0 urn:xmpp:mam:2}
        pl_occupant alice "" alice@example.org/pc
        pl_room_poll alice "" f1 s-1
        $::_client conn clear
        set ::got ""
        tacky polls results -acc $acc -jid $CHAT -id s-1 -command {apply {{p} { set ::got $p }}}
        set to [xsearch [lindex [pl_written iq] end] -get @to]
        pl_answer_closed
        list $to [dict get $::got closed] [pl_counts $::got] [dict getdef [pl_poll $CHAT] closed 0]
    } -result {alice@example.org/pc 0 {7 0 0} 0}

test polls-results-closed-by-the-occupant-id-closes \
    {where the poll row has the creator's occupant id, an answer saying closed closes the poll} \
    {*}$common -body {
        pl_join
        pl_occupant alice occ-a alice@example.org/pc
        pl_room_poll alice occ-a f1 s-1
        $::_client conn clear
        tacky polls results -acc $acc -jid $CHAT -id s-1 -command {apply {{p} {}}}
        pl_answer_closed
        dict getdef [pl_poll $CHAT] closed 0
    } -result 1

# Issue #95: the results IQ goes in the clear, and a poll that went
# encrypted (its <poll/> inside the OMEMO 2 envelope) is a row with
# `encryption omemo`, put in the store as the case of an encrypted close
# above does. "Lunch?", Pizza and Sushi; the room's stanza-id s1, the
# message id f1. $whose: ours or alice's (occ-a); $how: "" or omemo.
proc pl_stored_poll {whose how {extra {}}} {
    set row [dict create timestamp 1000 chat_jid $::CHAT body "📊 Poll: Lunch?" \
        server_id s1 origin_id f1 encryption $how \
        poll [dict merge {question Lunch? options {Pizza Sushi} emojis {1️⃣ 2️⃣} multiple 0 hide_results 0 closed 0} $extra]]
    if {$whose eq "ours"} {
        set row [dict merge $row [dict create from_jid $::ROOM/me from_resource me own_id f1 occupant_id occ-me]]
    } else {
        set row [dict merge $row [dict create from_jid $::ROOM/alice from_resource alice own_id "" occupant_id occ-a]]
    }
    if {$how eq "omemo"} { dict set row sender_fp ab12 }
    $::_client message messagestore store [list $row]
}

# Bob votes Pizza and asks for our poll's results: the answer's type, the
# option texts anywhere in it, its tallies as {emoji count}.
proc pl_asked {} {
    pl_occupant bob occ-b bob@example.org/pc
    pl_react bob occ-b s1 {1️⃣}
    $::_client conn clear
    $::_client conn feed [j iq -type get -id q1 -from bob@example.org/pc -to user@test.example.com/res {
        j poll-results -ns $::NS -message-id f1 -room $::ROOM
    }]
    set st [lindex [pl_written iq] end]
    if {[dict get $st ns] eq ""} { dict set st ns jabber:client }
    set xml [::tacky::core::xml::write $st]
    set texts [lmap w {Pizza Sushi} { if {[string first $w $xml] < 0} continue; set w }]
    set pr [lindex [xsearch $st poll-results -ns $::NS] 0]
    list [xsearch $st -get @type] $texts [lmap t [xsearch $pr tally] { xsearch $t -get {@emoji @count} }]
}

# We ask alice for her poll's results; her answer (or a server's, the IQ
# being clear) gives Pizza 7, closed or not.
proc pl_answer {closed} {
    pl_occupant alice occ-a alice@example.org/pc
    $::_client conn clear
    tacky polls results -acc $::acc -jid $::CHAT -id s1 -command {apply {{p} {}}}
    set st [lindex [pl_written iq] end]
    $::_client conn feed [j iq -type result -id [xsearch $st -get @id] -from alice@example.org/pc {
        j poll-results -ns $::NS -message-id f1 -closed $closed {
            j tally -emoji 1️⃣ -count 7
        }
    }]
}

# Alice's <poll-closed/> as read under the poll's encryption from its
# device ($how omemo), or in the clear (""); $counts for Pizza and Sushi,
# or none for a close without tallies.
proc pl_stored_close {counts {how omemo} {ts 2000} {sid c1}} {
    set tallies [lmap e {1️⃣ 2️⃣} l {Pizza Sushi} c $counts {
        if {$c eq ""} continue
        dict create emoji $e label $l count $c voters {}
    }]
    set row [dict create timestamp $ts chat_jid $::CHAT \
        body "📊 Poll closed: Lunch?" server_id $sid origin_id f$sid encryption $how \
        from_jid $::ROOM/alice from_resource alice own_id "" occupant_id occ-a \
        poll [dict create closes f1 question Lunch? tallies $tallies verified 0]]
    if {$how eq "omemo"} { dict set row sender_fp ab12 }
    $::_client message messagestore store [list $row]
}

proc pl_shown {} {
    set poll [dict get [lindex [pl_rows $::CHAT] 0] content poll]
    list [dict getdef $poll closed 0] [pl_counts $poll]
}

test polls-results-of-a-clear-poll-name-its-options \
    {our poll went in the clear: an occupant's <poll-results/> get is answered with the tally, each option with its label} \
    {*}$common -body {
        pl_join
        pl_stored_poll ours ""
        pl_asked
    } -result {result {Pizza Sushi} {{1️⃣ 1} {2️⃣ 0}}}

test polls-results-of-an-encrypted-poll-name-no-option-text \
    {our poll went under OMEMO 2: the clear <poll-results/> answer carries the tally by the options' emojis and no option text} \
    {*}$common -body {
        pl_join
        pl_stored_poll ours omemo
        pl_asked
    } -result {result {} {{1️⃣ 1} {2️⃣ 0}}}

test polls-results-a-closed-answer-closes-a-clear-poll \
    {alice's poll came in the clear: her answer saying closed closes it with the tally it carries} \
    {*}$common -body {
        pl_join
        pl_stored_poll alice ""
        pl_answer true
        pl_shown
    } -result {1 {7 0}}

test polls-results-a-closed-answer-does-not-close-an-encrypted-poll \
    {alice's poll came under OMEMO 2: a clear answer saying closed does not close it (as a clear <poll-closed/> does not), and its count is shown while the poll is open} \
    {*}$common -body {
        pl_join
        pl_stored_poll alice omemo
        pl_answer true
        set a [pl_shown]
        set err [catch {tacky polls vote -acc $acc -jid $CHAT -id s1 -choices 1} e]
        list $a [string match "*closed*" $e]
    } -result {{0 {7 0}} 0}

test polls-results-the-sealed-close-closes-an-encrypted-poll-after-a-closed-answer \
    {alice's poll came under OMEMO 2: a clear answer says closed with 7, then her sealed close comes with 1: the poll is closed with the close's tally} \
    {*}$common -body {
        pl_join
        pl_stored_poll alice omemo
        pl_answer true
        pl_stored_close {1 0}
        pl_shown
    } -result {1 {1 0}}

test polls-results-a-closed-poll-shows-no-earlier-answer \
    {alice's poll came under OMEMO 2: an answer gives 7 and stays open, then her sealed close comes without tallies: the closed poll shows the votes read, not the answer's count} \
    {*}$common -body {
        pl_join
        pl_stored_poll alice omemo
        pl_answer false
        pl_stored_close {}
        pl_shown
    } -result {1 {0 0}}

test polls-results-a-store-with-an-encrypted-poll-closed-by-an-answer-takes-the-sealed-close \
    {a store written before the fix holds alice's encrypted poll closed by a clear answer of 7: her sealed close of 1 takes its place; a clear close still does not} \
    {*}$common -body {
        pl_join
        pl_stored_poll alice omemo [dict create closed 1 closed_ts 1500 \
            results [list [dict create emoji 1️⃣ label "" count 7 voters {}]] \
            answer [dict create at 1500 closed 1 tallies [list [dict create emoji 1️⃣ label "" count 7 voters {}]]]]
        set a [pl_shown]
        pl_stored_close {2 0} "" 2000 c1
        set b [pl_shown]
        pl_stored_close {1 0} omemo 3000 c2
        list $a $b [pl_shown]
    } -result {{1 {7 0}} {1 {7 0}} {1 {1 0}}}

test polls-results-a-second-close-changes-nothing \
    {a poll closed by a verified close keeps that close's tally when another close comes} \
    {*}$common -body {
        pl_join
        pl_stored_poll alice omemo
        pl_stored_close {1 0}
        $::_client message messagestore store [list [dict create timestamp 3000 chat_jid $::CHAT \
            body "📊 Poll closed: Lunch?" server_id c2 origin_id cf2 encryption omemo sender_fp ab12 \
            from_jid $::ROOM/alice from_resource alice own_id "" occupant_id occ-a \
            poll [dict create closes f1 question Lunch? tallies [list [dict create emoji 1️⃣ label Pizza count 5 voters {}]] verified 0]]]
        pl_shown
    } -result {1 {1 0}}

test polls-results-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, the creator's refusal is an error <MethodError> naming polls results and the account, never silence} \
    {*}$common -body {
        pl_join
        pl_occupant alice occ-a alice@example.org/pc
        pl_room_poll alice occ-a f1 s-1
        set ::got NONE
        $::_client conn clear
        set me [method_errors {
            tacky polls results -acc $acc -jid $CHAT -id s-1 -command {apply {{p} { set ::got $p }}}
            set st [lindex [pl_written iq] end]
            $::_client conn feed [j iq -type error -id [xsearch $st -get @id] -from alice@example.org/pc {
                j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] [dict get $e -message]
    } -result [list NONE 1 polls results $acc {polls results: the creator answered service-unavailable}]

test polls-results-refused-in-a-1-1-chat-and-without-a-real-jid \
    {polls results is for a room's poll whose creator the room shows a real JID for} \
    {*}$common -body {
        pl_join
        pl_room_poll alice occ-a f1 s-1
        $::_client conn feed [j message -type chat -id P1 -from bob@example.com/pc {
            j poll -ns $NS { j title -body Q; j option -emoji 1️⃣ -body a; j option -emoji 2️⃣ -body b }
        }]
        list [catch {tacky polls results -acc $acc -jid $CHAT -id s-1} e] $e \
             [catch {tacky polls results -acc $acc -jid bob@example.com -id P1} e2] $e2
    } -result {1 {polls results: the room shows no real JID for the poll's creator} 1 {polls results: a poll's creator is asked in a room}}

# --- the protocol's presence ----------------------------------------------------

test polls-feature-is-fluux-only \
    {urn:fluux:poll:0 is advertised and https://ns.another.im/poll/0 is not; a https://ns.another.im/poll/0 poll or vote is read as its body alone} \
    {*}$common -body {
        set f [dict get [$::_client caps own] features]
        $::_client conn feed [j message -type chat -id T1 -from bob@example.com/pc {
            j body -body "📊 Lunch?"
            j poll -ns https://ns.another.im/poll/0 { j question -body Lunch?; j option -id 0 -body a; j option -id 1 -body b }
        }]
        $::_client conn feed [j message -type chat -id T2 -from bob@example.com/pc {
            j vote -ns https://ns.another.im/poll/0 -poll T1 { j choice -body 0 }
        }]
        set rows [pl_rows bob@example.com]
        list [expr {$NS in $f}] [expr {"https://ns.another.im/poll/0" in $f}] [llength $rows] \
            [dict get [lindex $rows 0] content type]
    } -result {1 0 1 text}

# --- quiet while syncing --------------------------------------------------------

# The MAM queries asking for a poll by id (the ids field) written so far,
# the room's disco#info (urn:xmpp:mam:2#extended) answered first.
proc pl_id_fetches {} {
    pl_room_disco
    set n 0
    foreach st [pl_written iq] {
        foreach f [xsearch $st query -ns urn:xmpp:mam:2 x -ns jabber:x:data field] {
            if {[xsearch $f -get @var] eq "ids"} { incr n }
        }
    }
    return $n
}

# A room archive page of the <result/> nodes $results, answering the room's
# catch-up query (among $::pl_join_written, what pl_join wrote), complete.
proc pl_room_page {results} {
    foreach st $::pl_join_written {
        if {[xsearch $st -get @to] eq $::ROOM && [xsearch $st query -ns urn:xmpp:mam:2] ne ""} { set q $st }
    }
    set qid [xsearch $q query -ns urn:xmpp:mam:2 -get @queryid]
    foreach r $results {
        dict set r attrs queryid $qid
        $::_client conn feed [j message -from $::ROOM { j #as-is $r }]
    }
    $::_client conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j fin -ns urn:xmpp:mam:2 -complete true
    }]
}

# The account's catch-up (pl_join's <Ready> opened it) answered empty and
# complete: no sync covers the room but its own.
proc pl_account_done {} {
    foreach st $::pl_join_written {
        if {[xsearch $st -get @to] eq "" && [xsearch $st query -ns urn:xmpp:mam:2] ne ""} { set q $st }
    }
    $::_client conn feed [j iq -type result -id [xsearch $q -get @id] {
        j fin -ns urn:xmpp:mam:2 -complete true
    }]
}

proc pl_archived {sid stamp msg} {
    j result -ns urn:xmpp:mam:2 -id $sid {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j #as-is $msg
        }
    }
}

proc pl_close_node {id} {
    j message -type groupchat -id c-$id -from $::ROOM/alice {
        j body -body "📊 Poll closed: Lunch?"
        j poll-closed -ns $::NS -message-id $id {
            j title -body Lunch?
            j tally -emoji 1️⃣ -label Pizza -count 3
        }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-a
    }
}

proc pl_poll_node {id} {
    j message -type groupchat -id $id -from $::ROOM/alice {
        j body -body "📊 Poll: Lunch?"
        j poll -ns $::NS { j title -body Lunch?; j option -emoji 1️⃣ -body Pizza
            j option -emoji 2️⃣ -body Sushi }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-a
    }
}

test polls-quiet-archived-close-asks-the-archive-after-the-room-sync \
    {a close the room's catch-up page brings, its poll not stored, asks the archive for the poll only once no sync covers the room (its own and the account's)} \
    {*}$common -body {
        pl_join
        set ::pl_join_written [pl_written iq]
        $::_client conn clear
        pl_room_page [list [pl_archived c1 2026-11-01T11:00:00Z [pl_close_node f1]]]
        set during [pl_id_fetches]
        pl_account_done
        list $during [pl_id_fetches]
    } -result {0 1}

test polls-quiet-close-whose-poll-the-walk-brings-asks-nothing \
    {a close and then its poll on the same catch-up page: the poll checks the close, and no archive question goes out at the settle} \
    {*}$common -body {
        pl_join
        set ::pl_join_written [pl_written iq]
        $::_client conn clear
        pl_room_page [list [pl_archived c1 2026-11-01T11:00:00Z [pl_close_node f1]] \
            [pl_archived s1 2026-11-01T10:00:00Z [pl_poll_node f1]]]
        pl_account_done
        set p [dict get [lindex [pl_rows $CHAT] 0] content poll]
        list [pl_id_fetches] [dict get $p closed]
    } -result {0 1}

cleanupTests
