# Polls in a real room, ProcessOne's protocol (urn:fluux:poll:0,
# docs/protocol/poll-fluux-0.md; since 1.2.0): Romeo creates a poll, Juliet
# and Romeo vote by reacting, Romeo closes it, and a third account joining
# late reads the poll, its tally and its close from the room's archive and
# checks the close against the poll.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::polls_int {

    variable HOST "example.local"
    variable TIMEOUT 15000

    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable LATE "test@example.local"
    variable ROOM ""
    variable CHAT ""
    variable NS urn:fluux:poll:0

    variable _n 0

    # A room of its own per test, so one test's archive is not the next's.
    proc newRoom {} {
        variable ROOM
        variable CHAT
        variable _n
        set ROOM "polls[pid]x[incr _n]@conference.example.local"
        set CHAT "$ROOM?join"
    }

    # Run the event loop until $script (in the caller) is true.
    proc waitFor {script {what ""}} {
        variable TIMEOUT
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} {
                error "timeout waiting for [expr {$what ne "" ? $what : $script}]"
            }
            set v [namespace current]::_tick
            after 100 [list set $v 1]
            vwait $v
        }
    }

    proc joinRoom {acc nick {unlock 0} {history {}}} {
        variable ROOM
        variable TIMEOUT
        set var [namespace current]::_joined_[incr [namespace current]::_n]
        set $var 0
        set tag [tacky listen muc <Joined> -acc $acc -jid $ROOM [list apply {{v args} { set $v 1 }} $var]]
        if {[llength $history]} {
            [tacky client $acc] muc join -jid $ROOM -nick $nick -history $history
        } else {
            [tacky client $acc] muc join -jid $ROOM -nick $nick
        }
        wait_var $var $TIMEOUT
        tacky unlisten $tag
        if {$unlock} {
            set done [namespace current]::_unlock_[incr [namespace current]::_n]
            set $done 0
            [tacky client $acc] muc create_instant -jid $ROOM \
                -command [list apply {{dv args} { set $dv 1 }} $done]
            wait_var $done $TIMEOUT
        }
    }

    proc rows {acc} {
        variable CHAT
        dict get [[tacky client $acc] message messagestore get latest $CHAT] messages
    }

    # $acc's row of the poll titled $q (not a close), or "".
    proc pollRow {acc q} {
        foreach m [rows $acc] {
            set c [dict getdef $m content {}]
            if {[dict getdef $c type ""] ne "poll"} continue
            set p [dict get $c poll]
            if {[dict get $p question] eq $q && ![dict exists $p closes]} { return $m }
        }
        return ""
    }
    proc closeRow {acc q} {
        foreach m [rows $acc] {
            set c [dict getdef $m content {}]
            if {[dict getdef $c type ""] ne "poll"} continue
            set p [dict get $c poll]
            if {[dict get $p question] eq $q && [dict exists $p closes]} { return $m }
        }
        return ""
    }
    proc counts {acc q} {
        set r [pollRow $acc $q]
        if {$r eq ""} { return "" }
        lmap o [dict get $r content poll options] { dict get $o count }
    }

    proc bringUp {accs} {
        variable HOST
        server_tacky
        set specs {}
        foreach acc $accs {
            set user [lindex [split $acc @] 0]
            set pass [expr {$user eq "test" ? "testpass" : "${user}pass"}]
            tacky account add -acc $acc -password $pass -domain $HOST -username $user
            tacky account enable -acc $acc
            lappend specs [list conn <State> -acc $acc -state connected] \
                [list message <CatchupDone> -acc $acc -jid ""]
        }
        wait_events $specs
    }

    # $whois `anyone`: the room shows every occupant's real JID (the
    # results IQ goes to the creator's).
    proc setup {{whois ""}} {
        variable ROMEO
        variable JULIET
        variable LATE
        variable ROOM
        newRoom
        bringUp [list $ROMEO $JULIET $LATE]
        joinRoom $ROMEO romeo 1
        if {$whois ne ""} {
            set v [namespace current]::_form
            set $v ""
            [tacky client $ROMEO] muc get_config -jid $ROOM \
                -command [list apply {{v f} { set $v [list ok $f] }} $v] \
                -onerror [list apply {{v m} { set $v [list error $m] }} $v]
            waitFor {[set $v] ne ""} "the room's form"
            lassign [set $v] how form
            if {$how ne "ok"} { error "room config: $form" }
            set form [::tacky::forms::apply $form [list muc#roomconfig_whois $whois]]
            set $v ""
            [tacky client $ROMEO] muc set_config -jid $ROOM -form $form \
                -command [list apply {{v args} { set $v ok }} $v] \
                -onerror [list apply {{v args} { set $v [list error $args] }} $v]
            waitFor {[set $v] ne ""} "the room's configuration"
        }
        joinRoom $JULIET juliet
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    set common {
        -constraints {withServer && notMongoose}
        -setup { ::test::polls_int::setup }
        -cleanup { ::test::polls_int::cleanup }
    }

    test polls-int-a-poll-and-its-votes \
        {Romeo's poll reaches Juliet as a poll; Juliet's and Romeo's votes are reactions, and both see the same tally} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            [tacky client $ROMEO] polls send -jid $CHAT -question Lunch? -options {Pizza Sushi Tacos}
            waitFor {[pollRow $JULIET Lunch?] ne ""} "Juliet's poll"
            waitFor {[dict get [pollRow $ROMEO Lunch?] content poll id] ne ""} "the poll's reflection"
            set pid [dict get [pollRow $JULIET Lunch?] content poll id]
            [tacky client $JULIET] polls vote -jid $CHAT -id $pid -choices {1}
            [tacky client $ROMEO] polls vote -jid $CHAT -id \
                [dict get [pollRow $ROMEO Lunch?] content poll id] -choices {0}
            waitFor {[counts $ROMEO Lunch?] eq {1 1 0} && [counts $JULIET Lunch?] eq {1 1 0}} \
                "the tally {1 1 0} on both"
            # Juliet changes her mind: one vote, now for Tacos.
            [tacky client $JULIET] polls vote -jid $CHAT -id $pid -choices {2}
            waitFor {[counts $ROMEO Lunch?] eq {1 0 1}} "Romeo's tally {1 0 1}"
            set p [dict get [pollRow $JULIET Lunch?] content poll]
            list [lmap o [dict get $p options] { dict get $o emoji }] [dict get $p my_choices] \
                [dict get $p total] [dict get [pollRow $JULIET Lunch?] content body]
        } -result [list {1️⃣ 2️⃣ 3️⃣} 2 2 "\U0001F4CA Poll: Lunch?\n1️⃣ Pizza\n2️⃣ Sushi\n3️⃣ Tacos"]

    test polls-int-close-and-a-late-joiner \
        {Romeo closes his poll; Juliet's copy is closed with his tally and the close verified; a third account joining later reads the poll, its votes and the close from the archive, the close verified against the poll} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable LATE
            variable CHAT
            [tacky client $ROMEO] polls send -jid $CHAT -question Dinner? -options {Soup Salad}
            waitFor {[pollRow $JULIET Dinner?] ne ""
                && [dict get [pollRow $ROMEO Dinner?] content poll id] ne ""} "the poll on both"
            set pid [dict get [pollRow $ROMEO Dinner?] content poll id]
            [tacky client $JULIET] polls vote -jid $CHAT -id $pid -choices {1}
            waitFor {[counts $ROMEO Dinner?] eq {0 1}} "Romeo's tally"
            [tacky client $ROMEO] polls close -jid $CHAT -id $pid
            waitFor {[closeRow $JULIET Dinner?] ne ""
                && [dict get [pollRow $JULIET Dinner?] content poll closed]} "Juliet's close"
            set j [dict get [pollRow $JULIET Dinner?] content poll]
            set jc [dict get [closeRow $JULIET Dinner?] content poll]
            # The late joiner: the room's archive brings the poll, Juliet's
            # reaction and the close.
            joinRoom $LATE late 0 {maxstanzas 0}
            waitFor {[pollRow $LATE Dinner?] ne "" && [closeRow $LATE Dinner?] ne ""} \
                "the late joiner's poll and close"
            waitFor {[dict get [closeRow $LATE Dinner?] content poll verified]} "the late close verified"
            set l [dict get [pollRow $LATE Dinner?] content poll]
            list [dict get $j closed] [dict get $j results] [counts $JULIET Dinner?] \
                [dict get $jc verified] [dict get $l closed] [counts $LATE Dinner?] \
                [catch {[tacky client $JULIET] polls vote -jid $CHAT \
                    -id [dict get $j id] -choices {0}}]
        } -result {1 1 {0 1} 1 1 {0 1} 1}

    # XEP-0313 §4.1.3 (PA1 #9 of the r14 audit): a message by its id is the
    # extended query's field `ids`, asked only of an archive that lists
    # urn:xmpp:mam:2#extended (ejabberd 26.09 does); one that does not is
    # not asked, the query failing feature-not-implemented. Through 1.2.25
    # the field went as {urn:xmpp:mam:2}ids, which ejabberd refused.
    test polls-int-the-room-archive-gives-a-message-by-its-id \
        {a query of the room's archive by a stanza-id answers that one message where the archive lists urn:xmpp:mam:2#extended, and fails feature-not-implemented without asking where it does not} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            variable ROOM
            variable TIMEOUT
            [tacky client $ROMEO] polls send -jid $CHAT -question Coffee? -options {Yes No}
            waitFor {[pollRow $JULIET Coffee?] ne ""
                && [dict get [pollRow $JULIET Coffee?] server_id] ne ""} "Juliet's poll with its stanza-id"
            [tacky client $ROMEO] message send -chat $CHAT -body "after the poll"
            set sid [dict get [pollRow $JULIET Coffee?] server_id]
            set dv [namespace current]::_disco
            set $dv ""
            [tacky client $JULIET] disco Describe -jid $ROOM \
                -command [list apply {{v d} { set $v [list ok [dict get $d features]] }} $dv] \
                -onerror [list apply {{v e} { set $v [list error $e] }} $dv]
            wait_var $dv $TIMEOUT
            lassign [set $dv] how feats
            if {$how ne "ok"} { error "the room's disco#info: $feats" }
            set extended [expr {"urn:xmpp:mam:2#extended" in $feats}]
            set qv [namespace current]::_byid
            set $qv ""
            [tacky client $JULIET] mam queryChat $CHAT -ids [list $sid] -max 1 \
                -command [list apply {{v r} { set $v $r }} $qv]
            wait_var $qv $TIMEOUT
            set r [set $qv]
            if {$extended} {
                set got [list [dict exists $r error] \
                    [lmap n [dict get $r messages] { xsearch $n -get @id }]]
                expr {$got eq [list 0 [list $sid]] ? "ok" : "extended: $got"}
            } else {
                expr {[dict getdef $r error_condition ""] eq "feature-not-implemented"
                    ? "ok" : "not extended: $r"}
            }
        } -result ok

    test polls-int-results-iq-asks-the-creator \
        {in a room that shows real JIDs, polls results asks the creator's client, which answers with its tally} \
        -constraints {withServer && notMongoose} \
        -setup { ::test::polls_int::setup anyone } \
        -cleanup { ::test::polls_int::cleanup } -body {
            variable ROMEO
            variable JULIET
            variable CHAT
            variable ROOM
            variable TIMEOUT
            [tacky client $ROMEO] polls send -jid $CHAT -question Tea? -options {Green Black}
            waitFor {[pollRow $JULIET Tea?] ne ""
                && [dict get [pollRow $ROMEO Tea?] content poll id] ne ""} "the poll on both"
            set pid [dict get [pollRow $ROMEO Tea?] content poll id]
            [tacky client $ROMEO] polls vote -jid $CHAT -id $pid -choices {1}
            waitFor {[counts $ROMEO Tea?] eq {0 1}} "Romeo's own tally"
            set var [namespace current]::_res
            set $var ""
            [tacky client $JULIET] polls results -jid $CHAT -id $pid \
                -command [list apply {{v p} { set $v [list ok $p] }} $var] \
                -onerror [list apply {{v e} { set $v [list error $e] }} $var]
            wait_var $var $TIMEOUT
            lassign [set $var] how p
            list $how [expr {$how eq "ok" ? [lmap o [dict get $p options] { dict get $o count }] : $p}]
        } -result {ok {0 1}}
}

cleanupTests
