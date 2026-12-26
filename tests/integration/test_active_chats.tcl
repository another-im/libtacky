# The active chats' peek (chatpeek.tcl StartChatPeeks, libtacky#82) against a
# real archive. A new account's first walk reads the account's archive newest
# first, 20 pages of 50, every item counting: one busy chat with its markers,
# receipts and reactions took the whole of it in hours, and every older 1:1
# chat had no row. With the peeks, each roster contact and each chat our
# other device's XEP-0490 node names that holds no row is asked for its own
# newest page after the walk's first page.
#
# One account U (registered afresh for the suite) is seeded while the device
# under test is away, oldest first in real time, then signs in twice on a
# fresh store, once with the peeks (the default) and once without
# (ChatPeekChatsMax 0, the old walk: the BASELINE), against the same archive:
#   1. 9 roster contacts whose only messages are older than the window: no
#      row, one empty `with` query each.
#   2. 46 roster contacts inside the window, 1-6 messages each, some padded
#      after their last message with archived displayed markers and receipts
#      (<store/> hint), seven of them with more than 10 (the wider page).
#   3. 5 chats in no roster but named in U's XEP-0490 node.
#   4. The #82 scenario, last: one busy contact with 900+ archived items
#      (380+ markers, 24 receipts and reactions) and U's own replies and
#      markers to it, so the newest 1,000 items of the account archive are
#      that chat alone and the baseline walk never reaches groups 2-3.
#   Read points: XEP-0490 items naming message k of n (unread n-k), U's own
#   answer after the contact's last message (unread 0), or none (every
#   message unread). Two bookmarked autojoin rooms with a few messages.
#
# The senders are JIDs of the rig's XEP-0114 component (one connection; no
# account per sender), U's "other device" is a second client of U (the twin)
# that is online through the seeding -- it takes every stanza live, which
# gives it the stanza-ids its XEP-0490 items name and keeps Prosody's
# offline store from replaying the backlog at the sign-in -- and is gone
# before the device under test signs in.
#
# Time is scaled: a "day" is a few seconds, and the window (FirstWalkWindowUs,
# 30 days unless `first_sync_days` is set) is set for each sign-in so that its
# bound falls between group 1 and group 2, wherever the clock is by then: the
# suite's "now" is pinned to the seeding's end.
#
# The stranger rule (message.tcl StrangerBlocked) is closed by default;
# server_tacky opens it (messages_from_strangers 1) for every integration
# suite, and this suite keeps that, so group 3 is not held as strangers'.
#
# Not on Openfire: it stamps no <stanza-id/> by the account on a 1:1 message
# delivered live (test_mds.tcl says the same), so the other device has no id
# for its XEP-0490 items, and U's archive keeps nothing the component's
# senders write (a query `with` one of them counts 0, rig 2026-12-14), so
# there is no archive to catch up from either; a seeding by real accounts
# would be another suite.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component

namespace eval ::test::active_chats {

    variable HOST example.local
    variable COMP $::test::server::COMPONENT_DOMAIN
    variable TIMEOUT 60000
    # One step of the seeding's clock: more than a second, so two steps
    # never share Prosody's whole-second stamps.
    variable TICK 1100
    # The first walk's page cap as the library has it, and the strangers
    # seeded (jid -> depth).
    variable WalkPages $::tacky_message::MaxCatchupPages
    variable Strangers {}
    variable U ""
    variable UPASS ""
    variable C ""
    variable Twin ""
    variable Seeded 0
    # The chats as seeded: list of dicts (see plan).
    variable Chats {}
    variable Rooms {}
    # Microseconds: the window's bound, between group 1 and group 2.
    variable BoundUs 0
    variable SeedEndUs 0
    variable Busy {}
    # Twin: message id -> its stanza-id in U's archive; message ids seen.
    variable TwinSid
    array set TwinSid {}
    variable TwinSeen
    array set TwinSeen {}
    # Message ids that reached the component (U's own messages).
    variable CompGot
    array set CompGot {}
    variable Sent {}
    # Per run (peeks / base): metrics and rows.
    variable Res
    array set Res {}
    # The run being recorded.
    variable Log {}
    variable Seq 0
    variable Kind
    array set Kind {}
    variable Rec 0
    variable N 0

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::N]
        after $ms [list set $v 1]
        vwait $v
        unset $v
    }

    proc waitUntil {body {timeout 60000}} {
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $body]]} {
            if {[clock milliseconds] > $deadline} { error "waitUntil timeout: $body" }
            settle 50
        }
    }

    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::N]
        set $var ""
        {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        set r [set $var]
        unset $var
        return $r
    }

    proc nowUs {} { clock microseconds }

    # -- the seeding's parties -------------------------------------------------

    proc register {} {
        variable HOST
        variable U
        variable UPASS
        set user act[clock seconds][expr {int(rand() * 1000)}]
        set UPASS pw-$user
        set ::test::active_chats::reg ""
        foreach ev {<Form> <Success> <Error>} {
            tacky listen -tag actreg register $ev [list apply {{ev args} {
                lappend ::test::active_chats::reg $ev
            }} $ev]
        }
        tacky register connect -domain $HOST
        waitUntil {"<Form>" in $::test::active_chats::reg || "<Error>" in $::test::active_chats::reg} 30000
        if {"<Error>" in $::test::active_chats::reg} { error "registration refused the form" }
        tacky register submit -values [list username $user password $UPASS]
        waitUntil {"<Success>" in $::test::active_chats::reg || "<Error>" in $::test::active_chats::reg} 30000
        tacky unlisten actreg
        catch {tacky register cancel}
        if {"<Success>" ni $::test::active_chats::reg} { error "registration of $user failed" }
        set U $user@$HOST
    }

    proc compEvent {args} {}

    # A message reaching the component: one of U's own (the twin's).
    proc compMessage {h node} {
        variable CompGot
        set id [xsearch $node -get @id]
        if {$id ne ""} { set CompGot($id) 1 }
    }

    proc componentUp {} {
        variable C
        set c [server_component]
        set C [tacky::xmpp::component new -domain [dict get $c domain] \
            -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
            -name "active chats senders" -backoff {500} \
            -command [namespace current]::compEvent]
        tacky::xmpp::component handle $C message [namespace current]::compMessage
        tacky::xmpp::component connect $C
        waitUntil {[dict get [tacky::xmpp::component status $C] ready]} 30000
    }

    # The twin's console: each message it is handed, its id and the
    # stanza-id U's archive gave it.
    proc twinConsole {dir xml bytes} {
        variable TwinSid
        variable TwinSeen
        variable U
        if {![string match in* $dir] || ![regexp {^<message([^>]*)>} $xml -> attrs]} return
        if {![regexp {\sid=['"]([^'"]+)['"]} $attrs -> id]} return
        set TwinSeen($id) 1
        foreach tag [regexp -all -inline {<stanza-id\s[^>]*>} $xml] {
            if {[regexp {\sby=['"]([^'"]+)['"]} $tag -> by] && $by eq $U
                    && [regexp {\sid=['"]([^'"]+)['"]} $tag -> sid]} {
                set TwinSid($id) $sid
            }
        }
    }

    proc twinUp {} {
        variable HOST
        variable U
        variable UPASS
        variable Twin
        set Twin [tacky_client [namespace current]::twin -username [jid username $U] \
            -password $UPASS -host $HOST -resource phone -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $Twin conn configure -onconsole [namespace current]::twinConsole
        $Twin conn console 1
        $Twin connect
        waitUntil {[jid resource [$Twin cget -jid]] ne "" && [$Twin conn isReady]} 30000
    }

    proc twinIq {type payload} {
        variable Twin
        variable TIMEOUT
        set v [namespace current]::_iq[incr [namespace current]::N]
        set $v ""
        $Twin iq request -type $type -payload $payload \
            -command [list apply {{v s} { set $v $s }} $v]
        wait_var $v $TIMEOUT
        set s [set $v]
        unset $v
        if {[xsearch $s -get @type] ne "result"} {
            error "the twin's iq was refused: [xsearch $s -get @type]"
        }
        return $s
    }

    # -- the plan ----------------------------------------------------------------

    # Each chat: jid group n pad (non-messages after the last real item)
    # read (none|mds|own) k roster, then bodies, ids and the expectations.
    proc plan {} {
        variable COMP
        variable Chats
        set Chats {}
        for {set j 0} {$j < 9} {incr j} {
            lappend Chats [dict create jid [format old%02d@%s $j $COMP] group 1 n 2 pad 0 \
                read none k 0 roster 1]
        }
        set strangers {
            8  {n 3 pad 0  k 1}
            17 {n 2 pad 2  k 2}
            26 {n 4 pad 0  k 2}
            35 {n 3 pad 3  k 3}
            44 {n 2 pad 12 k 1}
        }
        set s 0
        for {set i 0} {$i < 46} {incr i} {
            set n [expr {1 + $i % 6}]
            switch -- [expr {$i % 4}] {
                0 { set read own; set k 0 }
                1 { set read mds; set k [expr {($i / 4) % $n + 1}] }
                default { set read none; set k 0 }
            }
            if {$i % 7 == 3} {
                set pad [expr {11 + $i % 4}]
            } elseif {$i % 3 == 0} {
                set pad [expr {1 + $i % 4}]
            } else {
                set pad 0
            }
            lappend Chats [dict create jid [format q%02d@%s $i $COMP] group 2 n $n pad $pad \
                read $read k $k roster 1]
            if {[dict exists $strangers $i]} {
                set o [dict get $strangers $i]
                lappend Chats [dict create jid [format s%d@%s $s $COMP] group 3 \
                    n [dict get $o n] pad [dict get $o pad] read mds k [dict get $o k] roster 0]
                incr s
            }
        }
    }

    # -- sending ---------------------------------------------------------------

    proc sendMsg {from body id} {
        variable C
        variable U
        variable Sent
        tacky::xmpp::component send $C [j message -from $from -to $U -type chat -id $id {
            j body -body $body
        }]
        lappend Sent $id
    }

    # A non-message from $from, archived (<store/>): marker, receipt or
    # reaction, about our message $ref.
    proc sendPad {from what id ref} {
        variable C
        variable U
        variable Sent
        tacky::xmpp::component send $C [j message -from $from -to $U -type chat -id $id {
            switch -- $what {
                displayed { j displayed -ns urn:xmpp:chat-markers:0 -id $ref }
                received  { j received -ns urn:xmpp:receipts -id $ref }
                reaction  { j reactions -ns urn:xmpp:reactions:0 -id $ref { j reaction -body "\U1F44D" } }
            }
            j store -ns urn:xmpp:hints
        }]
        lappend Sent $id
    }

    # U's own message to $to from the other device, waited for at the
    # component (by then U's archive has it).
    proc sendOwn {to body id} {
        variable Twin
        $Twin conn writeImmediate [j message -to $to -type chat -id $id { j body -body $body }]
        waitUntil {[info exists ::test::active_chats::CompGot($id)]} 30000
    }

    proc sendOwnMarker {to id ref} {
        variable Twin
        $Twin conn writeImmediate [j message -to $to -type chat -id $id {
            j displayed -ns urn:xmpp:chat-markers:0 -id $ref
            j store -ns urn:xmpp:hints
        }]
    }

    # Until the twin has been handed everything the component sent.
    proc drain {} {
        variable Sent
        waitUntil {[::test::active_chats::undelivered] == 0} 120000
        set Sent {}
    }
    proc undelivered {} {
        variable Sent
        variable TwinSeen
        set n 0
        foreach id $Sent { if {![info exists TwinSeen($id)]} { incr n } }
        return $n
    }

    # Run the steps {ms script} at their offsets from $t0 (clock ms), in order.
    proc runSchedule {t0 steps} {
        foreach st [lsort -integer -index 0 $steps] {
            lassign $st ms script
            set wait [expr {$t0 + $ms - [clock milliseconds]}]
            if {$wait > 0} { settle $wait }
            namespace eval ::test::active_chats $script
        }
    }

    # -- the seeding ---------------------------------------------------------------

    proc seed {} {
        variable HOST
        variable U
        variable COMP
        variable Chats
        variable TICK
        variable BoundUs
        variable SeedEndUs
        variable Busy
        variable Rooms
        variable TwinSid
        plan
        # The roster: groups 1, 2 and the busy contact, as the other device
        # made it.
        set busy busy@$COMP
        foreach c $Chats {
            if {![dict get $c roster]} continue
            twinIq set [j query -ns jabber:iq:roster {
                j item -jid [dict get $c jid] -name [lindex [split [dict get $c jid] @] 0]
            }]
        }
        twinIq set [j query -ns jabber:iq:roster { j item -jid $busy -name Busy }]

        # Group 1, oldest: two messages each, a step apart.
        set t0 [clock milliseconds]
        set steps {}
        set out {}
        set j 0
        foreach c $Chats {
            if {[dict get $c group] != 1} { lappend out $c; continue }
            set tag [lindex [split [dict get $c jid] @] 0]
            set bodies {}
            for {set m 1} {$m <= 2} {incr m} {
                set body "$tag m$m/2"
                lappend bodies $body
                lappend steps [list [expr {($j + $m - 1) * $TICK}] \
                    [list sendMsg [dict get $c jid] $body $tag-m$m]]
            }
            dict set c bodies $bodies
            lappend out $c
            incr j
        }
        set Chats $out
        runSchedule $t0 $steps
        drain
        # The window's bound: 3 s after group 1, 12 s before group 2 (what
        # a peek begun late may take of it).
        set BoundUs [expr {[nowUs] + 3000000}]
        settle 15000

        # Groups 2 and 3: chat c's last real item at its own step L, its
        # earlier messages a step apart before it, its padding after.
        set t0 [clock milliseconds]
        set steps {}
        set L 5
        set out {}
        set rank 0
        foreach c $Chats {
            if {[dict get $c group] == 1} { lappend out $c; continue }
            set jid [dict get $c jid]
            set tag [lindex [split $jid @] 0]
            set n [dict get $c n]
            set bodies {}
            set ids {}
            for {set m 1} {$m <= $n} {incr m} {
                set body "$tag m$m/$n"
                lappend bodies $body
                lappend ids $tag-m$m
                lappend steps [list [expr {($L - ($n - $m)) * $TICK}] [list sendMsg $jid $body $tag-m$m]]
            }
            set last [lindex $bodies end]
            set lastAt $L
            set unread $n
            switch -- [dict get $c read] {
                own {
                    incr L
                    set last "$tag own reply"
                    set lastAt $L
                    set unread 0
                    lappend steps [list [expr {$L * $TICK}] [list sendOwn $jid $last $tag-own]]
                }
                mds { set unread [expr {$n - [dict get $c k]}] }
            }
            for {set p 1} {$p <= [dict get $c pad]} {incr p} {
                set what [expr {$p % 3 == 0 ? "received" : "displayed"}]
                lappend steps [list [expr {$L * $TICK + 1}] [list sendPad $jid $what $tag-p$p $tag-ours]]
            }
            dict set c bodies $bodies
            dict set c ids $ids
            dict set c preview $last
            dict set c unread $unread
            dict set c rank [incr rank]
            dict set c wide [expr {[dict get $c pad] > 10}]
            lappend out $c
            incr L
        }
        set Chats $out
        runSchedule $t0 $steps
        settle $TICK
        drain

        # Two rooms in U's bookmarks (autojoin), a few messages each.
        set Rooms {}
        foreach r {1 2} {
            set room "actroom$r-[clock microseconds]@conference.$HOST"
            makeRoom $room
            dict set Rooms $room "room $r says 3"
        }

        # The read points the other device publishes (XEP-0490).
        foreach c $Chats {
            if {[dict get $c read] ne "mds"} continue
            set id [lindex [dict get $c ids] [expr {[dict get $c k] - 1}]]
            if {![info exists TwinSid($id)]} { error "no stanza-id of $id at the twin" }
            mdsPublish [dict get $c jid] $TwinSid($id)
        }

        # The busy chat, newest: 100 rounds of five messages, our reply,
        # three or four displayed markers of it, now and then our own marker
        # of theirs, a receipt or a reaction; then the tail: our last
        # reply, three messages of theirs a step later, markers.
        set Busy [dict create jid $busy items 0 markers 0 rr 0 own 0]
        # Four senders nobody can name (no roster item, no read point):
        # the walk alone finds them. One before the busy chat's burst
        # (more than 1,000 items deep), three inside it, about 430, 120
        # and 40 items from the archive's end.
        variable Strangers
        variable COMP
        set Strangers {}
        set sj "stranger-deep@$COMP"
        sendMsg $sj "stranger deep says hi" stranger-deep
        dict set Strangers $sj deep
        for {set r 0} {$r < 100} {incr r} {
            if {$r in {61 91 99}} {
                set depth [dict get {61 430 91 120 99 40} $r]
                set sj "stranger-$depth@$COMP"
                sendMsg $sj "stranger $depth says hi" stranger-$depth
                dict set Strangers $sj $depth
            }
            for {set m 1} {$m <= 5} {incr m} {
                # The one the read point is on alone in its millisecond:
                # Openfire archives those of one in any order, and what
                # stands after it is unread.
                if {[list $r $m] in {{98 5} {99 1}}} { drain; settle 20 }
                sendMsg $busy "busy r$r m$m" busy-r$r-m$m
                dict incr Busy items
            }
            sendOwn $busy "our busy reply $r" busy-own$r
            dict incr Busy own
            for {set p 0} {$p < ($r % 5 == 0 ? 3 : 4)} {incr p} {
                sendPad $busy displayed busy-r$r-d$p busy-own$r
                dict incr Busy items
                dict incr Busy markers
            }
            if {$r % 2 == 0} {
                sendOwnMarker $busy busy-om$r busy-r$r-m5
                dict incr Busy own
            }
            if {$r < 12} {
                sendPad $busy received busy-r$r-rc busy-own$r
                sendPad $busy reaction busy-r$r-re busy-own$r
                dict incr Busy items 2
                dict incr Busy rr 2
            }
            if {$r % 10 == 9} drain
        }
        drain
        sendOwn $busy "our last busy reply" busy-own-last
        dict incr Busy own
        settle $TICK
        for {set m 1} {$m <= 3} {incr m} {
            sendMsg $busy "busy tail $m" busy-tail-$m
            dict incr Busy items
        }
        for {set p 0} {$p < 25} {incr p} {
            sendPad $busy displayed busy-tail-d$p busy-own-last
            dict incr Busy items
            dict incr Busy markers
        }
        drain
        dict set Busy preview "busy tail 3"
        # A message of ours moves no read point (XEP-0490 5.1, message.tcl):
        # our other device's last displayed marker, of round 98's fifth
        # message, does; after it come round 99's five and the tail's three.
        dict set Busy unread 8
        set SeedEndUs [nowUs]
    }

    # A persistent room the twin makes, writes three messages in,
    # bookmarks with autojoin and leaves.
    proc makeRoom {room} {
        variable Twin
        $Twin muc join -jid $room -nick phone
        waitUntil {[$Twin muc is_joined -jid $room]} 30000
        lassign [call $Twin muc get_config -jid $room] ok form
        if {$ok ne "ok"} { error "no configuration form for $room: $form" }
        lassign [call $Twin muc set_config -jid $room -form [::tacky::forms::apply $form \
            {muc#roomconfig_persistentroom 1}]] ok err
        if {$ok ne "ok"} { error "$room was not configured: $err" }
        set r [string index [lindex [split $room -] 0] end]
        for {set m 1} {$m <= 3} {incr m} {
            $Twin conn writeImmediate [j message -to $room -type groupchat -id $room-$m {
                j body -body "room $r says $m"
            }]
            settle 300
        }
        $Twin bookmarks item -jid $room -autojoin 1 -nick phone
        waitUntil {[::test::active_chats::bookmarked $room]} 30000
        $Twin muc leave -jid $room
    }

    proc bookmarked {room} {
        variable Twin
        # Not there yet is an error on some servers (Openfire answers the
        # item's fetch item-not-found until the publish has landed).
        if {[catch {twinIq get [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:bookmarks:1 { j item -id $room }
        }]} s]} { return 0 }
        expr {[llength [xsearch $s pubsub items item conference]] > 0}
    }

    variable MDS_OPTIONS {
        pubsub#persist_items true
        pubsub#access_model whitelist
        pubsub#send_last_published_item never
        pubsub#max_items max
    }

    proc form {type formType fields} {
        j x -ns jabber:x:data -type $type {
            j field -var FORM_TYPE -type hidden { j value -body $formType }
            foreach {var value} $fields {
                j field -var $var { j value -body $value }
            }
        }
    }

    # With its options, and where a server refuses them on the node they
    # made (MongooseIM's mod_pubsub_old, on every node that exists) without,
    # as libtacky publishes there.
    proc mdsPublish {chat sid} {
        variable U
        variable MDS_OPTIONS
        set publish [j publish -node urn:xmpp:mds:displayed:0 {
            j item -id $chat {
                j displayed -ns urn:xmpp:mds:displayed:0 {
                    j stanza-id -ns urn:xmpp:sid:0 -by $U -id $sid
                }
            }
        }]
        if {[catch {
            twinIq set [j pubsub -ns http://jabber.org/protocol/pubsub {
                j #as-is $publish
                j publish-options {
                    j #as-is [form submit http://jabber.org/protocol/pubsub#publish-options $MDS_OPTIONS]
                }
            }]
        } s]} {
            set s [twinIq set [j pubsub -ns http://jabber.org/protocol/pubsub { j #as-is $publish }]]
        }
        return $s
    }

    # -- a sign-in of the device under test, recorded -------------------------------

    proc note {kind ev} {
        variable Log
        variable Seq
        variable Rec
        if {!$Rec} return
        lappend Log [list [incr Seq] [clock milliseconds] $kind $ev]
    }

    # The device's console: MAM queries (account-wide, `with`, a room's),
    # their results and answers, and the bytes of every element.
    proc onConsole {dir xml bytes} {
        variable Log
        variable Seq
        variable Kind
        variable Rec
        variable U
        if {!$Rec} return
        set d [expr {[string match out* $dir] ? "out" : "in"}]
        set what ""
        set arg ""
        if {$d eq "out" && [string match <iq* $xml] && [string match *urn:xmpp:mam:2* $xml]
                && [regexp {<query\s} $xml]} {
            regexp {^<iq([^>]*)>} $xml -> attrs
            set to ""
            regexp {\sto=['"]([^'"]+)['"]} $attrs -> to
            set with ""
            regexp {var=['"]with['"][^>]*>\s*<value>([^<]*)</value>} $xml -> with
            if {$to ne "" && $to ne $U} {
                set k room
            } elseif {$with ne ""} {
                set k with
            } else {
                set k acct
            }
            if {[regexp {\sid=['"]([^'"]+)['"]} $attrs -> id]} { set Kind($id) $k }
            if {[regexp {queryid=['"]([^'"]+)['"]} $xml -> qid]} { set Kind(q:$qid) $k }
            set what query
            set arg [list $k $with]
        } elseif {$d eq "in" && [string match <message* $xml]
                && [regexp {<result\s[^>]*>} $xml tag] && [string match *urn:xmpp:mam:2* $tag]} {
            set qid ""
            regexp {queryid=['"]([^'"]+)['"]} $tag -> qid
            set what result
            set arg [expr {[info exists Kind(q:$qid)] ? $Kind(q:$qid) : "other"}]
        } elseif {$d eq "in" && [string match <iq* $xml] && [string match *<fin* $xml]} {
            regexp {^<iq([^>]*)>} $xml -> attrs
            if {[regexp {\sid=['"]([^'"]+)['"]} $attrs -> id] && [info exists Kind($id)]} {
                set what fin
                set arg $Kind($id)
            }
        }
        lappend Log [list [incr Seq] [clock milliseconds] wire [list $d $bytes $what $arg]]
    }

    proc listenAll {} {
        variable U
        tacky listen -tag actrun conn <State> -acc $U [list apply {{ev} {
            if {[dict getdef $ev -state ""] eq "connected"} { ::test::active_chats::note ready $ev }
        }}]
        tacky listen -tag actrun roster <Changed> -acc $U [list apply {{ev} {
            ::test::active_chats::note roster $ev
        }}]
        tacky listen -tag actrun message <Tail> -acc $U [list apply {{ev} {
            ::test::active_chats::note tail $ev
        }}]
        tacky listen -tag actrun message <CatchupDone> -acc $U [list apply {{ev} {
            ::test::active_chats::note done $ev
        }}]
    }

    proc firstWhere {script} {
        variable Log
        foreach e $Log {
            lassign $e seq ms kind ev
            if $script { return $e }
        }
        return ""
    }

    # The window for this sign-in: its bound where seed put it.
    proc setWindow {} {
        variable BoundUs
        set ::tacky_message::FirstWalkWindowUs [expr {[nowUs] - $BoundUs}]
    }

    # Sign in on a fresh store with the peeks on ($mode peeks) or off
    # (base); record, wait for the catch-up (and the rooms), keep the rows
    # and the measures in Res($mode,...).
    proc signIn {mode} {
        variable HOST
        variable U
        variable UPASS
        variable Log
        variable Seq
        variable Rec
        variable Res
        variable Rooms
        array unset ::test::active_chats::Kind
        set Log {}
        set Seq 0
        server_tacky
        foreach v {ChatPeekChatsMax FirstWalkWindowUs FirstWalkWaitMs} {
            if {![info exists ::tacky_message::$v]} { error "no ::tacky_message::$v in this build" }
        }
        set ::tacky_message::ChatPeekChatsMax [expr {$mode eq "base" ? 0 : 500}]
        # A variant: the peeks with a first walk of N pages (mode wN).
        # The baseline is the walk as it was before the peeks: 20 pages.
        set ::tacky_message::MaxCatchupPages [expr {[regexp {^w(\d+)$} $mode -> n] ? $n
            : $mode eq "base" ? 20 : $::test::active_chats::WalkPages}]
        tacky account add -acc $U -password $UPASS -domain $HOST -username [jid username $U]
        set c [tacky client $U]
        $c conn configure -onconsole [namespace current]::onConsole
        $c conn console 1
        listenAll
        setWindow
        set Rec 1
        set Res($mode,t0) [clock milliseconds]
        tacky account enable -acc $U
        waitUntil {[::test::active_chats::firstWhere {$kind eq "done" && [dict getdef $ev -jid ""] eq ""}] ne ""} 300000
        if {$mode ne "base"} {
            waitUntil {[dict get [[tacky client $::test::active_chats::U] message ChatPeekStatus] state] eq "done"} 60000
        }
        # The rooms' rows (their own catch-up).
        waitUntil {[::test::active_chats::roomsIn] == [dict size $::test::active_chats::Rooms]} 60000
        settle 1000
        set Rec 0
        set Res($mode,log) $Log
        set Res($mode,rows) [[tacky client $U] chatlist get]
        set Res($mode,status) [[tacky client $U] message ChatPeekStatus]
        measure $mode
        set ev [lmap e $Log {
            lassign $e seq ms kind ev
            if {$kind eq "wire"} continue
            list $seq [expr {$ms - $Res($mode,t0)}] $kind [dict getdef $ev -jid ""] [dict getdef $ev -action ""]
        }]
        puts "active chats ($mode): first events [lrange $ev 0 11]"
        puts "active chats ($mode): measures [dict remove $Res($mode,m) withPer]"
    }

    proc rowsOf {rows} {
        set out [dict create]
        foreach r $rows { dict set out [dict get $r jid] $r }
        return $out
    }

    proc roomsIn {} {
        variable U
        variable Rooms
        set n 0
        set rows [rowsOf [[tacky client $U] chatlist get]]
        foreach room [dict keys $Rooms] {
            set key $room?join
            if {[dict exists $rows $key] && [dict get $rows $key last_activity] > 0
                    && [::test::helpers::msgText [dict get $rows $key last_message]] eq [dict get $Rooms $room]} {
                incr n
            }
        }
        return $n
    }

    proc isOneToOne {jid} {
        expr {$jid ne "" && ![string match *?join $jid] && [string first / $jid] < 0}
    }

    # The measures of a recorded sign-in.
    proc measure {mode} {
        variable Res
        set log $Res($mode,log)
        set ready [firstOf $log {$kind eq "ready"}]
        set roster [firstOf $log {$kind eq "roster" && [dict getdef $ev -action ""] eq "clear"}]
        set tail [firstOf $log {$kind eq "tail" && [::test::active_chats::isOneToOne [dict get $ev -jid]]}]
        set with [firstOf $log {$kind eq "wire" && [lindex $ev 2] eq "query" && [lindex $ev 3 0] eq "with"}]
        set fin1 [firstOf $log {$kind eq "wire" && [lindex $ev 2] eq "fin" && [lindex $ev 3] eq "acct"}]
        set done [firstOf $log {$kind eq "done" && [dict getdef $ev -jid ""] eq ""}]
        set r0 [lindex $ready 0]
        set rd [lindex $done 0]
        set t0 [lindex $ready 1]
        foreach k {acctQ withQ roomQ acctR withR roomR in out} { set n($k) 0 }
        set finsBeforeTail 0
        set lastWith ""
        set withPer [dict create]
        foreach e $log {
            lassign $e seq ms kind ev
            if {$kind ne "wire"} continue
            lassign $ev d bytes what arg
            if {$what eq "query"} {
                incr n([lindex $arg 0]Q)
                if {[lindex $arg 0] eq "with"} { dict incr withPer [lindex $arg 1] }
            }
            if {$what eq "result" && $arg in {acct with room}} { incr n(${arg}R) }
            if {$what eq "fin" && $arg eq "acct" && $tail ne "" && $seq < [lindex $tail 0]} {
                incr finsBeforeTail
            }
            # The peeks run beside the walk and may end after it: the
            # bytes are counted to the end of the recording (the list
            # complete, the rooms in, a second of quiet), in both modes.
            if {$r0 ne "" && $seq > $r0} {
                incr n($d) [expr {$bytes eq "" ? 0 : $bytes}]
            }
            if {$what eq "fin" && $arg eq "with"} { set lastWith $e }
        }
        set at [list apply {{e t0} {
            if {$e eq "" || $t0 eq ""} { return "" }
            expr {[lindex $e 1] - $t0}
        }}]
        set Res($mode,m) [dict create \
            acctQ $n(acctQ) withQ $n(withQ) roomQ $n(roomQ) \
            acctR $n(acctR) withR $n(withR) roomR $n(roomR) \
            bytesIn $n(in) bytesOut $n(out) \
            msRoster [{*}$at $roster $t0] msFirstTail [{*}$at $tail $t0] \
            msFirstWith [{*}$at $with $t0] msFin1 [{*}$at $fin1 $t0] msDone [{*}$at $done $t0] \
            msPeeked [{*}$at $lastWith $t0] \
            seqReady $r0 seqRoster [lindex $roster 0] seqTail [lindex $tail 0] \
            seqWith [lindex $with 0] seqFin1 [lindex $fin1 0] \
            finsBeforeTail $finsBeforeTail withPer $withPer]
    }

    proc firstOf {log script} {
        foreach e $log {
            lassign $e seq ms kind ev
            if $script { return $e }
        }
        return ""
    }

    # Assertion (a) against $rows: every problem as a line; {} when all hold.
    proc checkRows {rows} {
        variable Chats
        variable Busy
        variable Rooms
        set rows [rowsOf $rows]
        set bad {}
        set expect {}
        foreach c [concat $Chats [list [dict merge $Busy {group 4 rank 1000000}]]] {
            set jid [dict get $c jid]
            set g [dict get $c group]
            set r [expr {[dict exists $rows $jid] ? [dict get $rows $jid] : ""}]
            set act [expr {$r eq "" ? 0 : [dict get $r last_activity]}]
            if {$g == 1} {
                if {$act > 0} { lappend bad "$jid (group 1) has a row" }
                continue
            }
            if {$act <= 0} { lappend bad "$jid (group $g) has no row"; continue }
            set preview [::test::helpers::msgText [dict get $r last_message]]
            if {$preview ne [dict get $c preview]} {
                lappend bad "$jid preview '$preview', not '[dict get $c preview]'"
            }
            if {[dict get $r unread] != [dict get $c unread]} {
                lappend bad "$jid unread [dict get $r unread], not [dict get $c unread] ([dict getdef $c read none] k [dict getdef $c k 0] of [dict getdef $c n 0])"
            }
            lappend expect [list $jid $act [dict get $c rank]]
        }
        # Newest first by last activity, a tie in the seeding's order:
        # the seeding's order, newest first.
        set got [lmap e [lsort -integer -decreasing -index 2 $expect] { lindex $e 0 }]
        set byAct [lmap e [lsort -integer -decreasing -index 1 [lsort -integer -decreasing -index 2 $expect]] { lindex $e 0 }]
        if {$byAct ne $got} {
            lappend bad "the list by last activity is not the seeding's order: [lrange $byAct 0 9] ..."
        }
        foreach room [dict keys $Rooms] {
            set key $room?join
            if {![dict exists $rows $key] || [dict get $rows $key last_activity] <= 0} {
                lappend bad "room $room has no row"
            } elseif {[::test::helpers::msgText [dict get $rows $key last_message]] ne [dict get $Rooms $room]} {
                lappend bad "room $room preview wrong"
            }
        }
        return $bad
    }

    # The chats of groups 2 and 3 with no row in $rows.
    proc missing {rows} {
        variable Chats
        set rows [rowsOf $rows]
        set out {}
        foreach c $Chats {
            if {[dict get $c group] ni {2 3}} continue
            set jid [dict get $c jid]
            if {![dict exists $rows $jid] || [dict get $rows $jid last_activity] <= 0} { lappend out $jid }
        }
        return $out
    }

    proc table {} {
        variable Res
        variable Chats
        set g [lmap c $Chats { dict get $c group }]
        set expected [expr {[llength [lsearch -all $g 2]] + [llength [lsearch -all $g 3]] + 1}]
        set server [expr {[info exists ::env(XMPP_SERVER)] ? $::env(XMPP_SERVER) : "?"}]
        set lines [list "active chats ($server): baseline (peeks off) vs peeks, the sign-in to a second of quiet after the list is complete"]
        lappend lines [format "%-34s %12s %12s" measure baseline peeks]
        foreach {label key} {
            "MAM queries account-wide" acctQ "MAM queries with" withQ "MAM queries rooms" roomQ
            "archive results account-wide" acctR "archive results with" withR
            "bytes in" bytesIn "bytes out" bytesOut
            "ms to roster (clear)" msRoster "ms to first 1:1 Tail" msFirstTail
            "ms to first with query" msFirstWith "ms to CatchupDone" msDone
            "ms to the last peek's answer" msPeeked
        } {
            set row [list $label]
            foreach mode {base peeks} {
                lappend row [expr {[info exists Res($mode,m)] ? [dict get $Res($mode,m) $key] : "-"}]
            }
            lappend lines [format "%-34s %12s %12s" {*}$row]
        }
        set row [list "1:1 chats with a row (of $expected)"]
        foreach mode {base peeks} {
            lappend row [expr {[info exists Res($mode,rows)]
                ? $expected - [llength [missing $Res($mode,rows)]] - ([busyIn $Res($mode,rows)] ? 0 : 1) : "-"}]
        }
        lappend lines [format "%-34s %12s %12s" {*}$row]
        return [join $lines \n]
    }

    proc busyIn {rows} {
        variable Busy
        set rows [rowsOf $rows]
        set jid [dict get $Busy jid]
        expr {[dict exists $rows $jid] && [dict get $rows $jid last_activity] > 0}
    }

    proc cleanupRun {} {
        variable Rec
        set Rec 0
        catch {tacky unlisten actrun}
        server_tacky_destroy
        set ::tacky_message::ChatPeekChatsMax 0
        set ::tacky_message::MaxCatchupPages $::test::active_chats::WalkPages
        set ::tacky_message::FirstWalkWindowUs [expr {30 * 86400 * 1000000}]
    }

    # =========================================================================

    test active-chats-int-seed \
        {U's archive is seeded with 60+ one-to-one chats over 40 scaled days (9 too old, 46 roster chats in the window, 5 chats named only by the read points, the busy #82 chat last), two bookmarked rooms, while the device under test is away} \
        -constraints {withServer notPlainOpenfire} \
        -setup {
            server_tacky
        } -cleanup {
            variable Twin
            variable C
            if {$Twin ne ""} {
                set h [$Twin conn Handle]
                catch {$Twin destroy}
                await_streams_closed [list $h] 5000
                set Twin ""
            }
            server_tacky_destroy
        } -body {
            variable Chats
            variable Busy
            variable Seeded
            variable BoundUs
            variable SeedEndUs
            set t [clock milliseconds]
            register
            componentUp
            twinUp
            seed
            set Seeded 1
            set g [lmap c $Chats { dict get $c group }]
            set ms [expr {[clock milliseconds] - $t}]
            puts "active chats: seeded in $ms ms; window bound [expr {($SeedEndUs - $BoundUs) / 1000}] ms before the seeding's end; busy $Busy"
            list [llength [lsearch -all $g 1]] [llength [lsearch -all $g 2]] [llength [lsearch -all $g 3]] \
                [expr {[llength $Chats] + 1 >= 60}] \
                [expr {[dict get $Busy items] + [dict get $Busy own] >= 834}] \
                [expr {[dict get $Busy markers] >= 353}] [expr {[dict get $Busy rr] >= 17}] \
                [expr {[dict get $Busy items] + [dict get $Busy own] > 1000}] \
                [llength [lsearch -all [lmap c $Chats { dict getdef $c wide 0 }] 1]]
        } -result {9 46 5 1 1 1 1 1 8}

    test active-chats-int-peeks-give-every-active-chat-its-row \
        {with the peeks (the default), a fresh store's first sign-in lists every chat of groups 2-4 with its newest message as the preview and the unread count its read point gives, in the seeding's order; group 1 has no history row; the rooms are there} \
        -constraints {withServer notPlainOpenfire} \
        -body {
            variable Seeded
            if {!$Seeded} { error "not seeded" }
            signIn peeks
            checkRows $::test::active_chats::Res(peeks,rows)
        } -result {}

    test active-chats-int-peeks-wait-for-the-first-page \
        {the first paint is not blocked: one account-archive answer precedes the first drawn 1:1 row, and no `with` query is written before the roster has answered and that first page was processed} \
        -constraints {withServer notPlainOpenfire} \
        -body {
            variable Res
            set m $Res(peeks,m)
            list [dict get $m finsBeforeTail] \
                [expr {[dict get $m seqWith] > [dict get $m seqRoster]}] \
                [expr {[dict get $m seqWith] > [dict get $m seqFin1]}] \
                [expr {[dict get $m seqWith] > [dict get $m seqTail]}]
        } -result {1 1 1 1}

    test active-chats-int-peeks-ask-each-chat-once \
        {each chat with no row is asked once (an old one: one empty query), twice when its newest page held only markers and receipts; the busy chat, which the walk brought, not at all; the peeks end `done`} \
        -constraints {withServer notPlainOpenfire} \
        -body {
            variable Res
            variable Chats
            variable Busy
            set per [dict get $Res(peeks,m) withPer]
            set bad {}
            foreach c $Chats {
                set want [expr {[dict get $c group] == 1 ? 1 : 1 + [dict getdef $c wide 0]}]
                set got [dict getdef $per [dict get $c jid] 0]
                if {$got != $want} { lappend bad "[dict get $c jid] asked $got times, not $want" }
            }
            if {[dict exists $per [dict get $Busy jid]]} { lappend bad "the busy chat was peeked" }
            set st $Res(peeks,status)
            list $bad [dict get $st state] [dict get $st chats]
        } -result {{} done 60}

    test active-chats-int-a-second-sign-in-peeks-no-more \
        {a second sign-in on the same store writes no `with` query and the peeks stay done} \
        -constraints {withServer notPlainOpenfire} \
        -cleanup { ::test::active_chats::cleanupRun } \
        -body {
            variable U
            variable Log
            variable Seq
            variable Rec
            tacky account disable -acc $U
            settle 500
            set Log {}
            set Rec 1
            tacky account enable -acc $U
            waitUntil {[::test::active_chats::firstWhere {$kind eq "done" && [dict getdef $ev -jid ""] eq ""}] ne ""} 120000
            # The pass a settled catch-up would start runs at idle after it.
            settle 3000
            set Rec 0
            set n 0
            foreach e $Log {
                lassign $e seq ms kind ev
                if {$kind eq "wire" && [lindex $ev 2] eq "query" && [lindex $ev 3 0] eq "with"} { incr n }
            }
            list $n [dict get [[tacky client $U] message ChatPeekStatus] state]
        } -result {0 done}

    test active-chats-int-baseline-misses-the-active-chats \
        {BASELINE, the peeks off (the walk alone, as before #82's fix) on a fresh store against the same archive: the 1,000 newest items are the busy chat's, and at least 45 of the 50 chats of groups 2-3 get no row, so assertion (a) fails} \
        -constraints {withServer notPlainOpenfire} \
        -cleanup { ::test::active_chats::cleanupRun } \
        -body {
            variable Seeded
            variable Res
            if {!$Seeded} { error "not seeded" }
            signIn base
            set miss [missing $Res(base,rows)]
            list [expr {[llength $miss] >= 45}] [expr {[llength [checkRows $Res(base,rows)]] > 0}] \
                [busyIn $Res(base,rows)] [dict get $Res(base,m) withQ]
        } -result {1 1 1 0}

    test active-chats-int-first-paint-not-later-than-baseline \
        {the roster's answer and the first drawn 1:1 row come no later with the peeks than without them, within 1000 ms plus half the baseline's time (one sample each, a shared machine); the baseline has one account-archive answer before its first row too} \
        -constraints {withServer notPlainOpenfire} \
        -body {
            variable Res
            set p $Res(peeks,m)
            set b $Res(base,m)
            set out {}
            foreach k {msRoster msFirstTail} {
                set tol [expr {1000 + [dict get $b $k] / 2}]
                lappend out [expr {[dict get $p $k] <= [dict get $b $k] + $tol}]
            }
            lappend out [dict get $b finsBeforeTail]
        } -result {1 1 1}

    # Which seeded strangers a run listed (their depths), and one line of
    # its measures.
    proc variantLine {mode} {
        variable Res
        variable Strangers
        variable Chats
        set rows [rowsOf $Res($mode,rows)]
        set found {}
        dict for {jid depth} $Strangers {
            if {[dict exists $rows $jid] && [dict get $rows $jid last_activity] > 0} { lappend found $depth }
        }
        set g [lmap c $Chats { dict get $c group }]
        set expected [expr {[llength [lsearch -all $g 2]] + [llength [lsearch -all $g 3]] + 1}]
        set listed [expr {$expected - [llength [missing $Res($mode,rows)]] - ([busyIn $Res($mode,rows)] ? 0 : 1)}]
        set m $Res($mode,m)
        format "%-6s chats %2d/%d strangers {%s} acctQ %2d withQ %2d results %4d+%3d bytes in %8d out %7d ms done %5d peeked %5s" \
            $mode $listed $expected $found [dict get $m acctQ] [dict get $m withQ] [dict get $m acctR] \
            [dict get $m withR] [dict get $m bytesIn] [dict get $m bytesOut] [dict get $m msDone] [dict get $m msPeeked]
    }

    # ACTIVE_CHATS_VARIANTS=1,2,20: the peeks with a first walk of that
    # many pages, each on a fresh store against the same archive, measured
    # beside the two runs above (the choice of the walk's size, 2026-12-14).
    test active-chats-int-walk-size-variants \
        {the peeks with a smaller first walk, measured (printed): the chats of the window are listed whatever the walk's size; a stranger is found down to the walk's depth} \
        -constraints {withServer notPlainOpenfire} \
        -body {
            variable Res
            set lines [list [variantLine base] [variantLine peeks]]
            set bad {}
            foreach n [split [expr {[info exists ::env(ACTIVE_CHATS_VARIANTS)] ? $::env(ACTIVE_CHATS_VARIANTS) : ""}] ,] {
                signIn w$n
                lappend lines [variantLine w$n]
                if {[llength [missing $Res(w$n,rows)]]} { lappend bad "w$n misses [missing $Res(w$n,rows)]" }
                cleanupRun
            }
            puts "active chats: walk size variants\n[join $lines \n]"
            set f [expr {[info exists ::env(ACTIVE_CHATS_TABLE)] ? $::env(ACTIVE_CHATS_TABLE) : ""}]
            if {$f ne ""} { catch { set ch [open $f a]; puts $ch [join $lines \n]; close $ch } }
            set bad
        } -result {}

    test active-chats-int-numbers \
        {the numbers, baseline vs peeks (printed)} \
        -constraints {withServer notPlainOpenfire} \
        -body {
            puts [::test::active_chats::table]
            set f [expr {[info exists ::env(ACTIVE_CHATS_TABLE)] ? $::env(ACTIVE_CHATS_TABLE) : ""}]
            if {$f ne ""} { catch { set ch [open $f a]; puts $ch [::test::active_chats::table]; close $ch } }
            return ok
        } -result ok

    cleanupTests
}

catch {tacky::xmpp::component destroy $::test::active_chats::C}
namespace delete ::test::active_chats
