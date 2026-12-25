# XEP-0452 MUC Mention Notifications against Prosody 13 with the community
# mod_muc_mention_notifications (muc.tcl's OnMentionNotification): romeo's
# room makes juliet a member, juliet keeps the room as a bookmark without
# being in it, romeo mentions her by a XEP-0372 reference, and the room's
# forwarded copy reaches her as message <Mentioned>. ejabberd 26.09 has no
# such module, nor have Openfire 5.1.2 (`notOpenfire`) and MongooseIM
# 6.10.0 (`notMongoose`), so that test is Prosody's. The XEP-0513 0.1.1 one
# (r14, PA1 #4) runs on Prosody and ejabberd: a mention by occupant id in
# a XEP-0394 markup span passes through the room and names its occupant.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_mention_int {
    variable HOST "example.local"
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable _n 0

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        # Signed in and caught up within the suites' budget: on a rig that has
        # run the whole tree (one rig, as make test-tacky-prosody runs it) the
        # first catch-up takes longer than wait_events' ten seconds
        # (2026-11-07).
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
            {message <CatchupDone> -acc juliet@example.local -jid ""}
        } 30000
    }

    proc cleanup {} { catch {tacky destroy} }

    # romeo says $body in $room, waited for until juliet stored it; $picked
    # 1 marks "@juliet" at its start as a mention, as the composer's picker
    # does (an explicit XEP-0372/XEP-0513 mention).
    proc say {room body {picked 0}} {
        variable ROMEO
        variable JULIET
        set jc [tacky client $JULIET]
        set extra {}
        if {$picked} { set extra [list -mentions [list [dict create begin 0 end 7 uri xmpp:$room/juliet]]] }
        tacky message send -acc $ROMEO -chat $room?join -body $body {*}$extra
        # A marked "@juliet" opening the message goes as "juliet:" (the
        # plain nick in the body, since 1.3.10).
        if {$picked} { regsub {^@juliet } $body {juliet: } body }
        waitUntil {[llength [lmap m [dict get [$jc message messagestore get latest $room?join] messages] {
            if {[::test::helpers::msgText $m] ne $body} continue; set m }]] > 0} 10000
    }

    proc settle {ms} {
        set v [namespace current]::settled
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 15000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} { error "never true within $ms ms: $script" }
            settle 100
        }
    }

    set common {
        -constraints {withServer notEjabberd notOpenfire notMongoose}
        -setup { ::test::muc_mention_int::setup }
        -cleanup { ::test::muc_mention_int::cleanup }
    }

    test muc-mention-int-a-mention-reaches-a-member-who-is-out \
        {romeo mentions juliet, a member who keeps the room but is not in it, and she is told by <Mentioned>} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set room "mmn-[clock microseconds]@conference.example.local"
            set c [tacky client $ROMEO]
            set var [namespace current]::joined[incr [namespace current]::_n]
            set tag [tacky listen muc <Joined> -acc $ROMEO -jid $room [list apply {{v a} { set $v 1 }} $var]]
            $c muc join -jid $room -nick romeo
            wait_var $var 10000
            tacky unlisten $tag
            wait_call $c muc create_instant -jid $room
            wait_call $c muc affiliation -jid $room -target $JULIET -affiliation member
            wait_call tacky bookmarks item -acc $JULIET -jid $room -name Room -autojoin 0 -nick juliet
            set got [namespace current]::got[incr [namespace current]::_n]
            set tag [tacky listen message <Mentioned> -acc $JULIET [list apply {{v a} { set $v $a }} $got]]
            $c conn writeImmediate [j message -type groupchat -to $room -id mmn-1 {
                j body -body "juliet: look"
                j reference -ns urn:xmpp:reference:0 -type mention -begin 0 -end 6 \
                    -uri xmpp:juliet@example.local
            }]
            try { wait_var $got 10000 } finally { tacky unlisten $tag }
            set a [set $got]
            list [dict get $a -jid] [dict get $a -nick] [dict get $a -body] [expr {[dict get $a -id] ne ""}]
        } -match glob -result {mmn-*@conference.example.local romeo {juliet: look} 1}

    test muc-mention-int-a-0-1-1-mention-by-occupant-id-names-its-occupant \
        {romeo mentions juliet, in the room, by the occupant id the room gave her: the 0.1.1 <mention/> goes in a markup span, and her row is a mention of her with that id} \
        -constraints {withServer notPlainOpenfire notMongoose} \
        -setup { ::test::muc_mention_int::setup } \
        -cleanup { ::test::muc_mention_int::cleanup } -body {
            variable ROMEO
            variable JULIET
            set room "m0513-[clock microseconds]@conference.example.local"
            set c [tacky client $ROMEO]
            set jc [tacky client $JULIET]
            $c muc join -jid $room -nick romeo
            waitUntil {[$c muc is_joined -jid $room]}
            wait_call $c muc create_instant -jid $room
            $jc muc join -jid $room -nick juliet
            waitUntil {[$jc muc is_joined -jid $room]}
            waitUntil {[$jc muc my_occupant_id -jid $room] ne ""}
            waitUntil {[$c muc occupant -jid $room -nick juliet] ne ""}
            set occ [$jc muc my_occupant_id -jid $room]
            tacky message send -acc $ROMEO -chat $room?join -body "hey you, look" \
                -mentions [list [dict create begin 4 end 7 uri xmpp:$room/juliet]]
            set row ""
            waitUntil {
                [set row [lindex [lmap m [dict get [$jc message messagestore get latest $room?join] messages] {
                    if {[::test::helpers::msgText $m] ne "hey you, look"} continue
                    set m }] 0]] ne ""
            } 10000
            set m [lindex [dict get $row mentions] 0]
            list [dict get $row mentions_me] [dict get $m kind] [expr {[dict get $m occupant_id] eq $occ}] \
                [dict get $m begin] [dict get $m end] [llength [dict get $row mentions]]
        } -result {1 user 1 4 7 1}

    # RV26 H2: an @all with a span goes in both XEP-0513 forms (0.1.0's
    # direct <mention mentions/>, which mod_apush and readers of 0.1.0 take,
    # and 0.1.1's markup), and reads back as one mention.
    test muc-mention-int-an-all-with-a-span-goes-in-both-forms \
        {romeo, the room's owner, mentions everyone over "@all": the stanza juliet stores carries the 0.1.0 <mention mentions='...#channel'/> and the 0.1.1 markup, and her row has one mention, of her} \
        -constraints {withServer notPlainOpenfire notMongoose} \
        -setup { ::test::muc_mention_int::setup } \
        -cleanup { ::test::muc_mention_int::cleanup } -body {
            variable ROMEO
            variable JULIET
            set room "m0513all-[clock microseconds]@conference.example.local"
            set c [tacky client $ROMEO]
            set jc [tacky client $JULIET]
            $c muc join -jid $room -nick romeo
            waitUntil {[$c muc is_joined -jid $room]}
            wait_call $c muc create_instant -jid $room
            $jc muc join -jid $room -nick juliet
            waitUntil {[$jc muc is_joined -jid $room]}
            waitUntil {[$jc muc occupant -jid $room -nick romeo] ne ""}
            tacky message send -acc $ROMEO -chat $room?join -body "@all look" \
                -mentions [list [dict create begin 0 end 4 kind everyone]]
            set row ""
            waitUntil {
                [set row [lindex [lmap m [dict get [$jc message messagestore get latest $room?join] messages] {
                    if {[::test::helpers::msgText $m] ne "@all look"} continue
                    set m }] 0]] ne ""
            } 10000
            set raw [dict getdef $row raw_xml ""]
            list [dict get $row mentions_me] [lmap m [dict get $row mentions] { dict get $m kind }] \
                [regexp {<mention[^>]*mentions=.urn:xmpp:mentions:0#channel} $raw] \
                [regexp {<markup[^>]*urn:xmpp:markup:0} $raw]
        } -result {1 everyone 1 1}

    # libtacky#55 and #57 (since 1.3.0), through a real room: juliet's room
    # at its default (mentions only) alerts only on a mention romeo's client
    # marked, never on her nick in the text ("privet, juliet", "@juliet",
    # a link); with muc_legacy_mentions on her nick in the text alerts too,
    # a link with it still not; made quiet, the room alerts on everything,
    # -quiet 1 but for the mention.
    test muc-mention-int-explicit-mentions-legacy-and-a-quiet-room \
        {in the room at its default only a marked mention of juliet alerts; with muc_legacy_mentions her nick in the text does too, never in a link; quiet, every message alerts quietly and a mention loudly} \
        -constraints {withServer notPlainOpenfire notMongoose} \
        -setup { ::test::muc_mention_int::setup } \
        -cleanup { ::test::muc_mention_int::cleanup } -body {
            variable ROMEO
            variable JULIET
            set room "mq-[clock microseconds]@conference.example.local"
            set c [tacky client $ROMEO]
            set jc [tacky client $JULIET]
            set owner [$jc cget -owner]
            $owner setting set -key notify_delay_ms -value 0
            $owner setting set -key notify_grace_ms -value 0
            $c muc join -jid $room -nick romeo
            waitUntil {[$c muc is_joined -jid $room]}
            wait_call $c muc create_instant -jid $room
            $jc muc join -jid $room -nick juliet
            waitUntil {[$jc muc is_joined -jid $room]}
            waitUntil {[$c muc occupant -jid $room -nick juliet] ne ""}
            set log [namespace current]::alerts[incr [namespace current]::_n]
            set $log {}
            set tag [tacky listen notify <Notify> -acc $JULIET [list apply {{v a} {
                lappend $v [list [dict get $a -body] [dict get $a -mention] [dict get $a -quiet]]
            }} $log]]
            try {
                foreach body {"privet, juliet" "see https://example.com/juliet-bridge" "@juliet look" "juliet: here"} {
                    say $room $body
                }
                say $room "@juliet picked" 1
                waitUntil {[llength [set $log]] >= 1} 10000
                set before [set $log]
                set $log {}
                $owner setting set -key muc_legacy_mentions -value 1
                try {
                    foreach body {"privet again, juliet" "see https://example.com/juliet-bridge/2"} {
                        say $room $body
                    }
                    waitUntil {[llength [set $log]] >= 1} 10000
                } finally {
                    $owner setting set -key muc_legacy_mentions -value ""
                }
                set legacy [set $log]
                set $log {}
                tacky notify set -acc $JULIET -chat $room?join -muted 0 -quiet 1
                say $room "good morning"
                say $room "@juliet now" 1
                waitUntil {[llength [set $log]] >= 2} 10000
                list $before $legacy [set $log]
            } finally { tacky unlisten $tag }
        } -result {{{{juliet: picked} 1 0}} {{{privet again, juliet} 1 0}} {{{good morning} 0 1} {{juliet: now} 1 0}}}
}
