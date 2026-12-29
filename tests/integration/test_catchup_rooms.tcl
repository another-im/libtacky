# The rooms' catch-up against a real archive: five joined rooms, each with
# history that piled up while the account was away, beside a 1:1 backlog
# in the account archive. Every room comes back whole and in order; the
# account's walk goes first, each room's newest page draws before its
# walk, and no more than two room walks run at once.
#
# What the client asked and when is read off its own wire (the live XML
# console, connection.tcl -onconsole): an archive query to a room's JID
# with an RSM <after> is a room walk's page, one with an empty <before/>
# a room's newest page (its peek), one with no `to` the account's.
#
# The recipient, catchupb, and the room owner, catchup9, are accounts no
# other suite uses this way; catchup8 writes the 1:1 backlog. On ejabberd
# and on Prosody (its rig's rooms archive with mod_muc_mam, 50 a page, and
# serve ejabberd's kick_session through the rig's mod_rig_api), but for
# the moderated case on Prosody: mod_muc_moderation keeps a tombstone
# under the moderated row's id, so the room's peek holds that id, no walk
# is asked, and the case's subject, a walk after an id the archive
# dropped, never arises there.
#
# Not on Openfire but the stale-joins case (which reads no room archive):
# its room archive (the monitoring plugin) answers a <result id='103112'>
# (the log's numeric messageId) for a message whose <stanza-id by='room'
# id='b1cf2495-...'/> and the page's RSM <first>/<last> are the room's
# UUIDs, so the archive's id names no row the room's live copy made, and
# a page orders by the log's millisecond (ORDER BY logTime around a
# subquery paged by messageId, PaginatedMucMessageFromOpenfireDatabaseQuery),
# a burst's lines within one millisecond coming in no fixed order (a page
# with "line 2" ahead of "line 1", both stamped 04:03:20.554); nor does it
# have XEP-0425 moderation.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::catchup_rooms {

    variable HOST example.local
    variable MUC conference.example.local
    variable TIMEOUT 60000
    variable ME catchupb@example.local
    variable OWNER catchup9@example.local
    variable PEER catchup8@example.local
    variable NROOMS 5
    variable Rooms {}
    variable Tag ""
    variable Sent
    array set Sent {}
    variable Wire {}

    proc pass {user} { return ${user}pass }

    # The recipient's message store.
    proc store {args} {
        variable ME
        [tacky client $ME] message messagestore {*}$args
    }

    proc pageSize {} {
        expr {[info exists ::env(TACKY_SERVER)] && $::env(TACKY_SERVER) eq "prosody" ? 50 : 250}
    }

    proc settle {ms} {
        set v ::test::catchup_rooms::_settle[incr ::test::catchup_rooms::_sn]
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

    proc flush {accs} {
        variable HOST
        variable TIMEOUT
        set ::test::catchup_rooms::pinged 0
        foreach acc $accs {
            [tacky client $acc] iq request -type get -to $HOST \
                -payload [j ping -ns urn:xmpp:ping] \
                -command {apply {{args} { incr ::test::catchup_rooms::pinged }}}
        }
        wait_value ::test::catchup_rooms::pinged [llength $accs] $TIMEOUT
    }

    # $room has handled everything $acc said to it before: a room answers
    # its disco#info in turn with the groupchat it is sent after, so the
    # lines are archived, in the order said, when this returns. A ping to
    # the server proves the client's stream was read, not that the room's
    # own process (ejabberd runs one per room) got round to them.
    proc roomFlush {acc room} {
        variable TIMEOUT
        set ::test::catchup_rooms::disco 0
        [tacky client $acc] iq request -type get -to $room \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command {apply {{args} { set ::test::catchup_rooms::disco 1 }}}
        wait_value ::test::catchup_rooms::disco 1 $TIMEOUT
    }

    proc OnWire {dir xml args} {
        variable Wire
        lappend Wire [list $dir $xml]
    }

    # The owner's rooms made, the recipient in each (bookmarked to
    # autojoin, so it rejoins and walks them when it comes back) and its
    # 1:1 anchor stored; then signed out while $lines lines go to every
    # room and $direct messages to the 1:1.
    #
    # $stale: the recipient's session ends with a join of each room still
    # unacknowledged, written raw as an older join was (no <history/>):
    # what a lock or a disable leaves in the XEP-0198 queue for the next
    # fresh session (sm.tcl FreshReplay); StaleUnacked is the queue's
    # length at the disable.
    variable StaleUnacked 0
    proc setup {lines direct {proxied 0} {stale 0}} {
        variable HOST
        variable MUC
        variable ME
        variable OWNER
        variable PEER
        variable NROOMS
        variable TIMEOUT
        variable Rooms
        variable Tag
        variable Sent
        variable Proxy
        variable StaleUnacked
        array unset Sent
        array set Sent {}
        set Tag r[clock microseconds]
        server_tacky {*}$::test::catchup_rooms::Profile
        set waits {}
        foreach acc [list $OWNER $PEER $ME] {
            set u [lindex [split $acc @] 0]
            set via {}
            if {$proxied && $acc eq $ME} {
                set Proxy [TcpProxy [namespace current]::proxy [server_address] $::test::server::PORT]
                set via [list -port [$Proxy port]]
            }
            tacky account add -acc $acc -password [pass $u] -domain $HOST -username $u {*}$via
            tacky account enable -acc $acc
            lappend waits [list message <CatchupDone> -acc $acc -jid ""]
        }
        wait_events $waits $TIMEOUT
        set owner [tacky client $OWNER]
        set me [tacky client $ME]
        set Rooms {}
        for {set r 0} {$r < $NROOMS} {incr r} {
            set room [string tolower $Tag]-$r@$MUC
            lappend Rooms $room
            set ::test::catchup_rooms::j 0
            set l [tacky listen muc <Joined> -acc $OWNER -jid $room {apply {args { set ::test::catchup_rooms::j 1 }}}]
            $owner muc join -jid $room -nick owner
            wait_value ::test::catchup_rooms::j 1 $TIMEOUT
            tacky unlisten $l
            set ::test::catchup_rooms::made 0
            $owner muc create_instant -jid $room \
                -command {apply {args { set ::test::catchup_rooms::made 1 }}}
            wait_value ::test::catchup_rooms::made 1 $TIMEOUT
            set ::test::catchup_rooms::j 0
            set ::test::catchup_rooms::bm 0
            set l [tacky listen muc <Joined> -acc $ME -jid $room {apply {args { set ::test::catchup_rooms::j 1 }}}]
            # The bookmark stored as well as the room joined: the join is
            # local and at once, the publish waits for the server's answer
            # and, on MongooseIM, which refuses publish-options, for three
            # more (the node's form asked, the node configured, the bare
            # publish; pubsub.tcl). A disable in the middle of those left
            # the last room with no bookmark, never joined again
            # (drop-while-walking, 2026-11-07).
            $me bookmarks item -jid $room -autojoin 1 -nick me \
                -command {apply {args { set ::test::catchup_rooms::bm 1 }}}
            wait_value ::test::catchup_rooms::j 1 $TIMEOUT
            wait_value ::test::catchup_rooms::bm 1 $TIMEOUT
            tacky unlisten $l
            if {$::test::catchup_rooms::SubToo} { subscribe $room }
            $owner muc say -jid $room -body "anchor $Tag $r"
        }
        [tacky client $PEER] conn writeImmediate [j message -type chat -to $ME {
            j body -body "anchor $Tag"
        }]
        flush [list $OWNER $PEER]
        # The rooms' anchors in the recipient's store, as their cursors.
        foreach room $Rooms {
            waitUntil {[llength [::test::catchup_rooms::roomRows $room]] > 0}
        }
        waitUntil {[llength [dict get [$me message messagestore get latest $PEER 1] messages]] > 0}
        # Everything the recipient wrote acknowledged before it goes: what
        # its session still holds unacknowledged at the close -- the last
        # rooms' join presences, an own publish -- is the next session's to
        # repeat (sm.tcl FreshReplay: a directed presence is replayed), and
        # a join repeated is a join the room replays its history for.
        flush [list $ME]
        waitUntil {[dict getdef [$me conn status] unacked 0] == 0} $TIMEOUT
        if {$stale} {
            foreach room $Rooms {
                $me conn writeImmediate [j presence -to $room/me {
                    j x -ns http://jabber.org/protocol/muc
                }]
            }
            set StaleUnacked [dict getdef [$me conn status] unacked 0]
        }
        tacky account disable -acc $ME
        # $lines: one count for every room, or one per room.
        if {[llength $lines] == 1} { set lines [lrepeat [llength $Rooms] $lines] }
        set most [tcl::mathfunc::max $direct {*}$lines]
        for {set i 0} {$i < $most} {incr i} {
            foreach room $Rooms n $lines {
                if {$i >= $n} continue
                set body "$Tag [lsearch $Rooms $room] $i"
                $owner muc say -jid $room -body $body
                lappend Sent($room) $body
                # The last round one room at a time, each line archived
                # before the next room's: the rooms' newest lines are then
                # newest in the order of $Rooms, which the walk order is
                # judged by. Said at once, the room processes of a loaded
                # server may archive them in another order (ejabberd,
                # catchup-rooms-walks-scheduled, 2026-11-05).
                if {$i == $most - 1} { roomFlush $OWNER $room }
            }
            if {$i < $direct} {
                set body "$Tag direct $i"
                [tacky client $PEER] conn writeImmediate [j message -type chat -to $ME {
                    j body -body $body
                }]
                lappend Sent($PEER) $body
            }
            if {$i % 50 == 49} { flush [list $OWNER $PEER] }
        }
        flush [list $OWNER $PEER]
    }

    # 1: setup subscribes the recipient to each room (MUC/Sub) beside its
    # bookmark, as the app joins a room.
    variable SubToo 0
    # tacky_init options for setup's front end ({} a transient one).
    variable Profile {}
    proc subscribe {room} {
        variable OWNER
        variable ME
        variable TIMEOUT
        set owner [tacky client $OWNER]
        set ::test::catchup_rooms::cfg ""
        $owner muc get_config -jid $room \
            -command {apply {args { set ::test::catchup_rooms::cfg [list ok $args] }}} \
            -onerror {apply {m { set ::test::catchup_rooms::cfg [list error $m] }}}
        wait_var ::test::catchup_rooms::cfg $TIMEOUT
        lassign $::test::catchup_rooms::cfg ok form
        if {$ok ne "ok"} { error "no configuration form for $room: $form" }
        set form [lindex $form 0]
        set ::test::catchup_rooms::cfg ""
        $owner muc set_config -jid $room -form [::tacky::forms::apply $form \
            {muc#roomconfig_persistentroom 1 muc#roomconfig_allow_subscription 1}] \
            -command {apply {args { set ::test::catchup_rooms::cfg ok }}} \
            -onerror {apply {m { set ::test::catchup_rooms::cfg [list error $m] }}}
        wait_var ::test::catchup_rooms::cfg $TIMEOUT
        if {$::test::catchup_rooms::cfg ne "ok"} { error "$room not configured: $::test::catchup_rooms::cfg" }
        set ::test::catchup_rooms::cfg ""
        tacky mucsub subscribe -acc $ME -jid $room -nick me \
            -command {apply {args { set ::test::catchup_rooms::cfg ok }}} \
            -onerror {apply {m { set ::test::catchup_rooms::cfg [list error $m] }}}
        wait_var ::test::catchup_rooms::cfg $TIMEOUT
        if {$::test::catchup_rooms::cfg ne "ok"} { error "$room: no subscription: $::test::catchup_rooms::cfg" }
    }

    variable Proxy ""
    proc cleanup {} {
        variable Proxy
        set ::test::catchup_rooms::SubToo 0
        set i [lsearch -exact $::test::catchup_rooms::Profile -config-dir]
        if {$i >= 0} {
            catch {file delete -force [file dirname [lindex $::test::catchup_rooms::Profile $i+1]]}
        }
        set ::test::catchup_rooms::Profile {}
        catch {server_tacky_destroy}
        if {$Proxy ne ""} {
            catch {$Proxy drain}
            catch {$Proxy destroy}
            set Proxy ""
        }
    }

    # The store key of a room's rows: the chat-list form (?join) when the
    # store has rows under it, else the bare JID.
    proc roomKey {room} {
        variable ME
        if {[llength [dict get [store get latest $room?join 1] messages]]} { return $room?join }
        return $room
    }

    proc roomRows {room} {
        variable ME
        dict get [[tacky client $ME] message messagestore get latest [roomKey $room] 1] messages
    }

    # Every row of $chat across holes, oldest first.
    proc allRows {chat} {
        variable ME
        set out {}
        set cursor 0
        while 1 {
            set page [dict get [store get after $chat $cursor 1000] messages]
            if {[llength $page]} {
                lappend out {*}$page
                set cursor [dict get [lindex $page end] timestamp]
                continue
            }
            set next ""
            foreach h [store hole list $chat] {
                if {$h > $cursor} { set next $h; break }
            }
            if {$next eq ""} break
            set cursor $next
        }
        return $out
    }

    # What the server's archive holds of the lines sent to $chat that are not
    # among $bodies: whether a line missing here was lost on the way or never
    # archived.
    proc archiveSays {chat bodies} {
        variable Sent
        variable PEER
        variable ME
        set missing [lmap b $Sent($chat) { if {$b in $bodies} continue; set b }]
        if {![llength $missing]} { return "" }
        set there {}
        set after ""
        set scope [expr {$chat eq $PEER ? [list -with $chat] : [list -to $chat]}]
        while 1 {
            set ::test::catchup_rooms::said ""
            [tacky client $ME] mam query {*}$scope {*}[if {$after ne ""} { list -after $after }] -max 250 \
                -command {set ::test::catchup_rooms::said}
            if {[catch {wait_var ::test::catchup_rooms::said 20000}]} { return "; the archive did not answer" }
            set r $::test::catchup_rooms::said
            if {[dict exists $r error]} { return "; the archive answered an error" }
            foreach m [dict get $r messages] { lappend there [xsearch $m forwarded message body -get body] }
            set last [dict getdef $r last ""]
            if {[dict get $r complete] || $last in [list "" $after]} break
            set after $last
        }
        set has [lmap b $missing { if {$b ni $there} continue; set b }]
        return "; missing here: [lrange $missing 0 9], of these the archive has [llength $has] of [llength $missing]"
    }

    # What the store holds against what was sent, per room and for the 1:1.
    proc verify {} {
        variable Sent
        variable Tag
        variable PEER
        variable KickRefused
        set problems [expr {$KickRefused eq "" ? {} : [list $KickRefused]}]
        set KickRefused ""
        foreach chat [lsort [array names Sent]] {
            set key [expr {$chat eq $PEER ? $chat : [roomKey $chat]}]
            set bodies {}
            foreach m [allRows $key] {
                set text [::test::helpers::msgText $m]
                if {[string match "$Tag *" $text]} { lappend bodies $text }
            }
            set first ""
            foreach m [allRows $key] {
                if {[string match "$Tag *" [::test::helpers::msgText $m]]} { set first [dict get $m timestamp]; break }
            }
            if {$first ne ""} {
                set holes 0
                foreach h [store hole list $key] { if {$h > $first} { incr holes } }
                if {$holes} { lappend problems "$chat: $holes holes in known history" }
            }
            if {$bodies ne $Sent($chat)} {
                set want $Sent($chat)
                set i 0
                while {$i < [llength $want] && [lindex $bodies $i] eq [lindex $want $i]} { incr i }
                lappend problems "$chat: [llength $bodies] rows for [llength $want] sent,\
                    first difference at $i: got \"[lindex $bodies $i]\"[archiveSays $chat $bodies]"
            }
        }
        return $problems
    }

    # The console on and the run's marks in the wire log: `tail room`,
    # `done room`, `accdone` (the account's "" <CatchupDone>), `stream`.
    variable Listeners {}
    proc arm {} {
        variable ME
        variable Wire
        variable Listeners
        set c [tacky client $ME]
        set Wire {}
        array unset ::test::catchup_rooms::roomDone
        array unset ::test::catchup_rooms::roomStarted
        array unset ::test::catchup_rooms::roomCount
        $c conn configure -onconsole ::test::catchup_rooms::OnWire
        $c conn console 1
        # A room's events name it as the chat list does (room?join) or
        # bare; either is the room.
        lappend Listeners [tacky listen message <Tail> -acc $ME {apply {{ev} {
            set room [lindex [split [dict get $ev -jid] ?] 0]
            if {$room in $::test::catchup_rooms::Rooms} {
                lappend ::test::catchup_rooms::Wire [list tail $room]
            }
        }}}]
        lappend Listeners [tacky listen message <CatchupDone> -acc $ME {apply {{ev} {
            set jid [dict get $ev -jid]
            if {$jid eq ""} {
                lappend ::test::catchup_rooms::Wire accdone
                incr ::test::catchup_rooms::accDone
                return
            }
            set room [lindex [split $jid ?] 0]
            if {$room in $::test::catchup_rooms::Rooms} {
                lappend ::test::catchup_rooms::Wire [list done $room]
                incr ::test::catchup_rooms::roomDone($room)
                incr ::test::catchup_rooms::roomCount($room) [dict getdef $ev -count 0]
            }
        }}}]
        lappend Listeners [tacky listen message <CatchupStarted> -acc $ME {apply {{ev} {
            set room [lindex [split [dict get $ev -jid] ?] 0]
            if {$room in $::test::catchup_rooms::Rooms} {
                incr ::test::catchup_rooms::roomStarted($room)
            }
        }}}]
        $c bus subscribe catchup_rooms <Ready> ::test::catchup_rooms::OnStream
        $c bus subscribe catchup_rooms <Resumed> ::test::catchup_rooms::OnStream
        set ::test::catchup_rooms::accDone 0
    }

    # A stream up: its mark, and when a case asked for it (ResetAtStream),
    # the waits restarted in the same turn, so only this stream's runs end
    # them.
    variable ResetAtStream 0
    proc OnStream {args} {
        variable Wire
        variable ResetAtStream
        lappend Wire stream
        if {$ResetAtStream} {
            set ResetAtStream 0
            set ::test::catchup_rooms::accDone 0
            array unset ::test::catchup_rooms::roomDone
            array unset ::test::catchup_rooms::roomStarted
            array unset ::test::catchup_rooms::roomCount
        }
    }

    # The recipient's session ended on the server, so the next stream is a
    # fresh one that joins every room again rather than resuming.
    variable KickRefused ""
    proc kick {resource} {
        variable HOST
        variable KickRefused
        set KickRefused [server_end_session catchupb $HOST $resource]
    }

    proc disarm {} {
        variable ME
        variable Listeners
        foreach l $Listeners { catch {tacky unlisten $l} }
        set Listeners {}
        catch {[tacky client $ME] bus unsubscribe catchup_rooms}
        catch {[tacky client $ME] conn console 0}
    }

    # Until the account's run and every room's have ended: each room's
    # brackets closed (a room whose walk waits in line closes its peek's
    # bracket and opens another for the walk), and, with the room
    # scheduler in the build, none in its line or walking.
    proc await {} {
        variable Rooms
        variable TIMEOUT
        wait_value ::test::catchup_rooms::accDone 1 $TIMEOUT
        waitUntil {[::test::catchup_rooms::roomsSettled]} $TIMEOUT
    }

    proc roomsSettled {} {
        variable Rooms
        variable ME
        foreach room $Rooms {
            set s [expr {[info exists ::test::catchup_rooms::roomStarted($room)]
                ? $::test::catchup_rooms::roomStarted($room) : 0}]
            set d [expr {[info exists ::test::catchup_rooms::roomDone($room)]
                ? $::test::catchup_rooms::roomDone($room) : 0}]
            if {!$d || $s > $d} { return 0 }
        }
        # With the room scheduler: no archive query of a room still
        # unanswered on the wire. A walk in line starts as the peek or walk
        # before it settles, in the same turn of the event loop, so one
        # waiting shows as a start not yet done above.
        set open {}
        foreach q [queries] {
            switch -- [lindex $q 0] {
                peek - walk { if {[lindex $q 1] in $Rooms} { dict set open [lindex $q 2] 1 } }
                result { dict unset open [lindex $q 1] }
            }
        }
        if {[dict size $open]} { return 0 }
        # A walk also waits in line while any room's peek is out, one this
        # setup does not know too (an earlier case's, joined by its
        # bookmark): on a slow server that was taken for the end.
        foreach room $Rooms {
            if {[[tacky client $ME] message RoomSyncing [roomKey $room]]} { return 0 }
        }
        return 1
    }

    proc comeBack {} {
        variable ME
        arm
        tacky account enable -acc $ME
        try { await } finally { disarm }
    }

    # Whether an archive query is a walk's: on from a message, or from a stamp
    # where the archive does not vouch for its ids. A peek asks the newest page.
    proc isWalk {xml} { expr {[regexp {<after\M} $xml] || ![regexp {<before\M} $xml]} }

    # The archive queries on the wire, in order: {kind room id} per query
    # (kind account, peek or walk; room "" for the account's) and {result id}
    # per answer.
    proc queries {} {
        variable Wire
        variable ME
        set out {}
        foreach e $Wire {
            lassign $e dir xml
            if {$dir in {tail done accdone stream}} { lappend out $e; continue }
            if {![regexp {^<iq\M} $xml]} continue
            regexp {\sid=['"]([^'"]+)['"]} $xml -> id
            if {$dir eq "out" && [string match *urn:xmpp:mam:2* $xml] && [string match *<query* $xml]} {
                set to ""
                regexp {\sto=['"]([^'"/]+)} $xml -> to
                if {$to eq "" || $to eq $ME} {
                    lappend out [list account "" $id]
                } elseif {[isWalk $xml]} {
                    lappend out [list walk $to $id]
                } else {
                    lappend out [list peek $to $id]
                }
            } elseif {$dir eq "in" && [regexp {\stype=['"](result|error)['"]} $xml]} {
                lappend out [list result $id]
            }
        }
        return $out
    }

    # What a comeBack's wire shows for this setup's rooms and the account:
    # archive results and bytes (all, the rooms'), peeks (bounded), walks,
    # room history replayed live, joins (without history); printed under
    # $label.
    proc tally {label} {
        variable Wire
        variable Rooms
        variable ME
        set results 0
        set bytes 0
        set roomResults 0
        set roomBytes 0
        set replay 0
        set walks 0
        set peeks 0
        set bounded 0
        set joins 0
        set noHistory 0
        set streams 0
        set asked {}
        # Only this setup's rooms and the account count: the recipient's
        # bookmarks still autojoin the earlier cases' rooms, whose
        # first-join pages and history are theirs.
        set mine [list $ME {*}$Rooms]
        foreach e $Wire {
            if {$e eq "stream"} { incr streams; continue }
            lassign $e dir xml
            if {$dir eq "in"} {
                set from ""
                regexp {^<[a-z]+\s[^>]*?\sfrom=['"]([^'"/]+)} $xml -> from
                if {$from ni $mine} continue
                if {[string match *<result* $xml] && [string match *urn:xmpp:mam:2* $xml]} {
                    incr results
                    incr bytes [string length $xml]
                    if {$from in $Rooms} {
                        incr roomResults
                        incr roomBytes [string length $xml]
                    }
                } elseif {[regexp {^<message\M} $xml] && [string match *type=?groupchat* $xml]
                        && [string match *urn:xmpp:delay* $xml]} {
                    incr replay
                }
            } elseif {$dir eq "out"} {
                set to ""
                regexp {^<[a-z]+\s[^>]*?\sto=['"]([^'"/]+)} $xml -> to
                if {$to ne "" && $to ni $mine} continue
                if {[regexp {^<iq\M} $xml] && [string match *urn:xmpp:mam:2* $xml]
                        && [string match *<query* $xml]} {
                    set short [lindex [split $to @] 0]
                    if {[isWalk $xml]} { incr walks; lappend asked walk:$short } else {
                        incr peeks
                        if {[string match {*var=?start?*} $xml]} { incr bounded; lappend asked peek:$short } else { lappend asked open:$short }
                    }
                } elseif {[regexp {^<presence\M} $xml] && $to in $Rooms} {
                    incr joins
                    if {[regexp {<history\M[^>]*maxstanzas=['"]0['"]} $xml]} { incr noHistory }
                }
            }
        }
        puts "$label: $streams stream(s); $results archive results, $bytes bytes, of them the rooms' $roomResults / $roomBytes; $peeks peeks ($bounded bounded), $walks walks; $replay replayed; $joins joins ($noHistory without history); asked: $asked"
        dict create results $results bytes $bytes roomResults $roomResults roomBytes $roomBytes \
            peeks $peeks bounded $bounded walks $walks replay $replay joins $joins noHistory $noHistory \
            asked $asked
    }

    set common {
        -cleanup { ::test::catchup_rooms::cleanup }
    }

    test catchup-rooms-every-room-whole \
        {five rooms with 120 lines each and a 1:1 backlog, all missed while away: every room and the 1:1 come back whole, in order, once each} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            setup 120 300
            comeBack
            verify
        } -result {}

    # Rooms 0, 2 and 4 get more new lines than a room's newest page holds,
    # 1 and 3 fewer; the last line of all goes to room 4, so by activity the
    # walks go 4, 2, 0 -- by the stamps the archive gave those lines, which
    # are what the client orders by.
    test catchup-rooms-walks-scheduled \
        {with five rooms to catch up: every room's newest page is answered before any room walk is asked, no room walk is asked before the account's run has ended, no more than two run at once, the newest room walks first, a room with fewer new lines than its page has no walk, and every room ends whole with no hole} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable Rooms
            setup {120 20 120 20 120} [expr {[pageSize] * 3}]
            comeBack
            set q [queries]
            set of {}
            foreach e $q {
                if {[lindex $e 0] in {account peek walk}} { dict set of [lindex $e 2] $e }
            }
            set i 0
            set accDoneAt -1
            set firstWalk ""
            set lastPeekAnswer -1
            set walkOrder {}
            set live {}
            set most 0
            foreach e $q {
                lassign $e kind a b
                switch -- $kind {
                    accdone { if {$accDoneAt < 0} { set accDoneAt $i } }
                    walk {
                        if {$firstWalk eq ""} { set firstWalk $i }
                        if {$a ni $walkOrder} { lappend walkOrder $a }
                        dict set live $a 1
                        set most [expr {max($most, [dict size $live])}]
                    }
                    result {
                        if {[dict exists $of $a] && [lindex [dict get $of $a] 0] eq "peek"} {
                            set lastPeekAnswer $i
                        }
                    }
                    done { dict unset live $a }
                }
                incr i
            }
            # Newest first by the stamps the archive gave the rooms' last
            # lines: rooms 0, 2 and 4 get theirs within a millisecond of each
            # other, each from its own room process, and a server may stamp
            # them out of the order they were sent in (MongooseIM does).
            set big [lsort -integer -decreasing -index 1 [lmap r [lmap i {0 2 4} { lindex $Rooms $i }] {
                list $r [dict get [lindex [roomRows $r] 0] timestamp]
            }]]
            set big [lmap e $big { lindex $e 0 }]
            # An archive that stamps milliseconds proves no page by the id at
            # its edge (mam.tcl PageEdge): on Openfire a small room takes one
            # short walk more, behind the big ones.
            if {$::env(TACKY_SERVER) eq "openfire"} { set walkOrder [lrange $walkOrder 0 2] }
            list [expr {$firstWalk ne "" && $lastPeekAnswer < $firstWalk}] \
                [expr {$firstWalk ne "" && $accDoneAt >= 0 && $accDoneAt < $firstWalk}] \
                [expr {$most <= 2}] [expr {$walkOrder eq $big}] [verify]
        } -result {1 1 1 1 {}}

    # A short absence: three lines in each of the five rooms and three 1:1
    # messages missed. The reconnect reads the account archive and each
    # room's from a little before its newest stored row (the peek's start
    # bound), so what comes back is the missed rows, the anchors beside
    # them and little else: no walk (no RSM <after/>), no room history
    # replayed at the join (<history maxstanzas='0'/>, the rooms' archives
    # having been read here), and far fewer archive results than the
    # newest pages of six archives would be. The user, 2026-11-06: 1000+
    # stanzas and 10 MB for five minutes away.
    test catchup-rooms-short-absence-costs-the-missed-rows \
        {five rooms with three new lines each and three 1:1 messages missed: the reconnect asks every archive from just below its anchor, walks nothing, replays no join history, and the rooms answer with about the missed rows and the anchors (under 40 results, under 60 KB of them); every room and the 1:1 end whole} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            setup 3 3
            comeBack
            set t [tally "short absence"]
            dict with t {}
            # The account's page is judged by its bound alone: this rig's
            # earlier cases wrote their 1:1 backlogs minutes ago, inside the
            # five minutes below the anchor, so the page here is full where
            # an account's is a few rows.
            # The one query with an <after/> is the account's gap query
            # after its peek's newest row, once our presence is back
            # (accountwalk.tcl AskGap); no room walks.
            set roomWalks [llength [lsearch -all -glob [lsearch -all -inline -not -exact [dict get $t asked] walk:] walk:*]]
            # By the millisecond, a page proves nothing by the id at its edge
            # (mam.tcl PageEdge): on Openfire a room may ask one short page
            # more, after the anchor.
            if {$::env(TACKY_SERVER) eq "openfire" && $roomWalks <= 5} {
                incr walks -$roomWalks
                set roomWalks 0
            }
            list [expr {$roomResults < 40}] [expr {$roomBytes < 60000}] [expr {$peeks == 6 && $bounded == 6}] \
                $walks $roomWalks $replay [expr {$joins == 5 && $noHistory == 5}] [verify]
        } -result {1 1 1 1 0 0 1 {}}

    # The same short absence, ended by a disable with each room's join still
    # unacknowledged (written raw, no <history/>, as an older join was): the
    # next fresh session repeats none of them -- the rooms are autojoin
    # bookmarks, so bookmarks' join is the one join of each, without
    # history -- and no room replays its history. Until 2026-11-06 the raw
    # joins went out again at the head of the session: ten joins, five of
    # them asking the room's default history (CATCHUP3-REPORT §5).
    test catchup-rooms-stale-joins-are-not-replayed \
        {a disable with five room joins unacknowledged: the next enable joins each room once, all five without history, and no room replays its history} \
        {*}$common -constraints {withServer} -body {
            variable StaleUnacked
            setup 3 3 0 1
            comeBack
            set t [tally "stale joins"]
            dict with t {}
            list [expr {$StaleUnacked >= 5}] $joins $noHistory $replay [verify]
        } -result {1 5 5 0 {}}

    # A room's newest stored row moderated (XEP-0425) while the recipient
    # was away: the room's archive drops it, and a walk after its id gets
    # item-not-found. From the archive's start that walk read the whole
    # room (8,780 rows, the user's team@, 2026-11-06); it now walks after
    # the stored row before it, and the room answers with the rows since.
    # Not on MongooseIM (`notMongoose`): its rooms have no XEP-0425
    # moderation (6.10.0 advertises XEP-0424 retraction and its own
    # urn:esl:message-retract-by-stanza-id:0 only).
    test catchup-rooms-moderated-newest-walks-after-the-row-before \
        {a room whose newest stored row a moderator removed: the walk goes on after its id or, refused, after the stored row before it, never from the room's archive start, and the room ends whole} \
        {*}$common -constraints {withServer notProsody notOpenfire notMongoose} -body {
            variable Wire
            variable Rooms
            variable OWNER
            variable ME
            variable Sent
            variable Tag
            variable PEER
            # Forty lines in each room stored by the recipient, then away.
            setup 40 0
            comeBack
            foreach room $Rooms {
                waitUntil "\[llength \[::test::catchup_rooms::allRows \[::test::catchup_rooms::roomKey $room\]\]\] >= 41"
            }
            flush [list $ME]
            tacky account disable -acc $ME
            set room [lindex $Rooms 0]
            set key [roomKey $room]
            set newest [lindex [allRows $key] end]
            set prev [lindex [allRows $key] end-1]
            # The owner moderates the room's newest line (its own) and says
            # three more.
            set owner [tacky client $OWNER]
            set body [::test::helpers::msgText $newest]
            set target ""
            foreach r [concat [$owner message messagestore rows $room?join] \
                    [$owner message messagestore rows $room]] {
                if {[dict get $r body] eq $body} {
                    set target [dict get $r timestamp]
                    set ownerChat [dict get $r chat_jid]
                }
            }
            set ::test::catchup_rooms::modded ""
            $owner message moderate -chat $ownerChat -id [row_id_of $owner $ownerChat $target] -reason spam \
                -command {apply {args { set ::test::catchup_rooms::modded ok }}} \
                -onerror {apply {{e} { set ::test::catchup_rooms::modded "error: $e" }}}
            vwait ::test::catchup_rooms::modded
            # Whether the room's archive still holds the moderated row's id
            # (a tombstone) or dropped it.
            set ::test::catchup_rooms::tail ""
            $owner mam queryChat $room -before {} -max 5 -command {apply {{r} {
                set ::test::catchup_rooms::tail [lmap m [dict getdef $r messages {}] {
                    xsearch $m -get @id}]
            }}}
            vwait ::test::catchup_rooms::tail
            set kept [expr {[dict get $newest server_id] in $::test::catchup_rooms::tail}]
            set want [lrange $Sent($room) 0 end-1]
            for {set i 0} {$i < 3} {incr i} {
                set line "$Tag 0 after $i"
                $owner muc say -jid $room -body $line
                lappend want $line
            }
            flush [list $OWNER]
            # The rig's rows are seconds old: the half hour a probe keeps
            # below the refused id's stamp (ProbeMarginUs, for clocks apart)
            # would pass over all of them.
            set margin $::tacky_message::ProbeMarginUs
            set ::tacky_message::ProbeMarginUs 0
            try { comeBack } finally { set ::tacky_message::ProbeMarginUs $margin }
            set walks {}
            set opened 0
            foreach e $Wire {
                lassign $e dir xml
                if {$dir eq "out"} {
                    if {![regexp {^<iq\M} $xml] || ![string match *urn:xmpp:mam:2* $xml]
                            || ![string match *<query* $xml]} continue
                    set to ""
                    regexp {\sto=['"]([^'"/]+)} $xml -> to
                    if {$to ne $room} continue
                    if {[regexp {<after>([^<]*)</after>} $xml -> after]} {
                        lappend walks $after
                    } elseif {![regexp {<before\M} $xml]} {
                        # Neither a walk's cursor nor a peek's: from the
                        # archive's start.
                        incr opened
                    }
                }
            }
            # The walk's cursors: the moderated row's id first; refused
            # (item-not-found), the one before it's next. ejabberd's ids
            # are its stamps and `after` compares them, so it answers the
            # rows after a dropped id rather than refusing it: then the
            # first is all, asked from the microsecond before it (mam.tcl
            # Wire). Never the archive's start.
            set moderatedSid [dict get $newest server_id]
            set prevSid [dict get $prev server_id]
            set cursors [expr {[lindex $walks 0] in [list $moderatedSid [expr {$moderatedSid - 1}]]
                && ([llength $walks] == 1 || [lindex $walks 1] eq $prevSid)}]
            # The room whole: every line but the moderated one (which the
            # store keeps, retracted or not, as it was read), the three
            # after it, in order.
            set got {}
            foreach m [allRows $key] {
                set text [::test::helpers::msgText $m]
                if {[string match "$Tag 0 *" $text] && $text ne $body} { lappend got $text }
            }
            puts "moderated newest: moderate $::test::catchup_rooms::modded; archive kept its id: $kept; walks after $walks (moderated $moderatedSid, before it $prevSid); $opened from the start"
            list $::test::catchup_rooms::modded $cursors $opened [expr {$got eq $want}]
        } -result {ok 1 0 1}

    # Whether $room says that it archives and not whose its ids are
    # (MongooseIM's): where its walk came to is kept there (roomwalks.tcl
    # RoomPlace), and is no walk left unfinished.
    proc unsaid {c room} { expr {[$c message stanzaids unsaid $room] eq "1"} }

    # Whether the account is in every room, its archive read through: no
    # sync of it running or in line, no walk left unfinished.
    proc inAndRead {} {
        variable ME
        variable Rooms
        set c [tacky client $ME]
        foreach room $Rooms {
            set chat $room?join
            if {![$c muc is_joined -jid $room] || [$c message Syncing $chat] || [$c message RoomSyncing $chat]
                    || ([$c message RoomFrontier $chat get] ne "" && ![unsaid $c $room])} { return 0 }
        }
        return 1
    }

    # The link killed while room walks run and others wait: the next
    # stream brings every room to its end, each message once, in order.
    # Waits for lane O2's per-room walk frontier: without it the walk the
    # next stream starts continues after the room's newest stored row,
    # which the join's history (the newest lines, filed live at the join)
    # has moved past the lines the cut walk never brought.
    # Not on Openfire (the header), whose stream, besides, resumes here:
    # `kick` is ejabberd's mod_http_api, and nothing ends the session.
    # On MongooseIM (to 6.13.0) the next stream resumes as often as not (its
    # kickUserSession ends no session the server already holds for
    # resumption once the cut link closed), and it then puts the account out
    # of every room with the room's own unavailable presence (110, "Shutdown
    # by reason: resumed") behind <resumed/>, as in test_catchup_gaps.tcl:
    # the walks still in line go with the rooms, so the rooms are waited for
    # once more, joined again by their bookmarks and read through.
    test catchup-rooms-drop-while-walking \
        {a drop while two room walks run and others wait: after the next stream every room and the 1:1 are whole, each message once, no hole in known history} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable Proxy
            variable ME
            setup {150 150 150 150 150} [expr {[pageSize] * 2}] 1
            arm
            set ::test::catchup_rooms::walks 0
            # The drop at the second room walk query on the wire.
            trace add variable ::test::catchup_rooms::Wire write {apply {args {
                set e [lindex $::test::catchup_rooms::Wire end]
                if {[lindex $e 0] ne "out" || ![string match *urn:xmpp:mam:2* [lindex $e 1]]
                        || ![::test::catchup_rooms::isWalk [lindex $e 1]]
                        || ![regexp {\sto=['"][^'"]*@conference} [lindex $e 1]]} return
                if {[incr ::test::catchup_rooms::walks] == 2} {
                    after 0 {
                        set res [jid resource [[tacky client catchupb@example.local] cget -jid]]
                        set ::test::catchup_rooms::ResetAtStream 1
                        $::test::catchup_rooms::Proxy kill
                        ::test::catchup_rooms::kick $res
                        set ::test::catchup_rooms::cut 1
                    }
                }
            }}}
            set ::test::catchup_rooms::cut 0
            tacky account enable -acc $ME
            try {
                wait_value ::test::catchup_rooms::cut 1 $TIMEOUT
                # Every room's end after the next stream (OnStream restarts
                # the waits).
                waitUntil {!$::test::catchup_rooms::ResetAtStream}
                await
                if {$::env(TACKY_SERVER) eq "mongoose"} {
                    waitUntil {[::test::catchup_rooms::inAndRead]} 60000
                }
            } finally {
                trace remove variable ::test::catchup_rooms::Wire write [lindex [trace info variable ::test::catchup_rooms::Wire] 0 1]
                disarm
            }
            verify
        } -result {}

    # The account comes back with its server out of reach (libtacky#72: a
    # desktop started with its VPN off): its dials fail, the session waits
    # and dials again, and the first stream it gets is a later one, not the
    # one the enable started. That first stream catches up as a startup's
    # does: the 1:1 and every room come back whole, without a restart.
    # bookmarked/subscribed: the rooms by bookmark alone or MUC/Sub too (as
    # the app joins); long: out of reach past the iq offline deadline;
    # restarted: a new process on the same store; held: a dial that hangs
    # until its timeout; netback: the host's network words at the return.
    # The MUC/Sub variants (sub 1) need a server with MUC/Sub: not on
    # Prosody or MongooseIM, as test_mucsub.
    foreach {tag sub late} {bookmarked 0 1 subscribed 1 1 subscribed-at-once 1 0 long 1 2 restarted 1 3 held 1 4 netback 1 5} {
    test catchup-rooms-late-first-connect-$tag \
        "$tag: the account enabled while its server is out of reach, reaching it only after failed dials: once connected, the 1:1 and every room come back whole (subscribed-at-once: the same, reached at once)" \
        {*}$common -constraints [expr {$sub ? {withServer notProsody notOpenfire notMongoose} : {withServer notOpenfire}}] -body [string map [list @SUB@ $sub @LATE@ $late] {
            variable Proxy
            variable ME
            set ::test::catchup_rooms::SubToo @SUB@
            if {@LATE@ == 3} {
                set dir /tmp/catchup-rooms-[pid]
                file delete -force $dir
                file mkdir $dir/cfg $dir/data $dir/cache
                set ::test::catchup_rooms::Profile [list -transient 0 -config-dir $dir/cfg \
                    -data-dir $dir/data -cache-dir $dir/cache]
            }
            setup 5 5 1
            $Proxy refuse [expr {@LATE@ == 4 ? "hold" : @LATE@ > 0}]
            if {@LATE@ == 3} {
                # A new process on the same store, as the app started again.
                catch {tacky destroy}
                server_tacky {*}$::test::catchup_rooms::Profile
            }
            set ::test::catchup_rooms::waits 0
            set l [tacky listen conn <State> -acc $ME {apply {{ev} {
                if {[dict get $ev -state] eq "waiting"} { incr ::test::catchup_rooms::waits }
            }}}]
            arm
            try {
                tacky account enable -acc $ME
                if {@LATE@ == 2} {
                    # Longer out of reach than a request waits for a
                    # session (iq -offline-timeout, two minutes by default).
                    [tacky client $ME] iq configure -offline-timeout 2000
                    wait_value ::test::catchup_rooms::waits 4 $TIMEOUT
                } elseif {@LATE@ == 4} {
                    # A dial that hangs, then the route back while the next
                    # one is still waiting for its answer.
                    [tacky client $ME] conn configure -connect-timeout 4000
                    wait_value ::test::catchup_rooms::waits 1 $TIMEOUT
                    settle 2000
                } elseif {@LATE@} { wait_value ::test::catchup_rooms::waits 2 $TIMEOUT }
                set before [list $::test::catchup_rooms::accDone [array size ::test::catchup_rooms::roomDone]]
                $Proxy refuse 0
                if {@LATE@ == 5} {
                    # The route back is the network changing under the host,
                    # which says so (installNetworkWatch: set_online 1 and
                    # network_changed), more than once as interfaces settle.
                    set c [tacky client $ME]
                    $c conn set_online 1
                    $c conn network_changed
                    foreach ms {30 80 150 300 600 1200} {
                        after $ms [list catch [list $c conn network_changed]]
                    }
                }
                await
            } finally {
                tacky unlisten $l
                disarm
            }
            # A subscribed room's rows come on the account's walk as well
            # as on the room's own after its join: allowed a while past
            # the brackets.
            catch {waitUntil {[::test::catchup_rooms::verify] eq ""} 20000}
            list $before [verify]
        }] -result {{0 0} {}}
    }

    # What the rooms' <CatchupDone> counts added up to for $room in the
    # last comeBack.
    proc counted {room} {
        expr {[info exists ::test::catchup_rooms::roomCount($room)]
            ? $::test::catchup_rooms::roomCount($room) : 0}
    }

    # A big room's backlog (the app's rooms bench, 2026-11-28: 2000
    # messages to a room while away): its newest page first, then its walk
    # through the rest, page after page; the brackets' counts add up to
    # every line, each stored once, none missing, no hole left.
    test catchup-rooms-two-thousand-missed-lines-come-back \
        {a room that got 2000 lines while the account was away: on the next connect every line is stored once and in order, the room's <CatchupDone> counts add up to 2000, and no hole is left} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable Rooms
            setup {2000 0 0 0 0} 0
            comeBack
            set room [lindex $Rooms 0]
            list [counted $room] [llength [::test::catchup_rooms::allRows [roomKey $room]]] [verify]
        } -result {2000 2001 {}}

}
