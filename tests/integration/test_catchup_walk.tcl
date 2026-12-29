# The store against the archive read whole, on every server the rigs run.
# The other catch-up suites hold the store to what the senders sent; here
# the archive itself is read after the run, whole, by a query of the
# suite's own, and the store must hold each of its lines once, under
# the archive's id for it, with no hole left.
#
# Each case takes `walka` away, has two contacts and a second device of the
# account write on, and brings it back: with an archive of one page, with
# one of many, and with the link cut right after the peek or in the middle
# of the walk. More is written while the link is down. A cut link comes back
# by itself (the stream resumed, where the server can), or as a session
# started anew on the same store.
#
# A page is PAGE results here, so a few dozen lines are many pages.
#
# Openfire names a room's lines by ids its archive's pages do not go by, and
# a hole in a room there may stay (test_catchup_rooms.tcl): told, not failed.
# Its account gives live lines no id, so only the ids a row has are compared.
#
# Accounts: walka (goes away, through a proxy that can cut its link), walkb
# and walkc (write to it; walkb owns the rooms). No other suite signs them in.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
if {[info exists ::env(WALK_MATCH)] && $::env(WALK_MATCH) ne ""} {
    ::tcltest::configure -match $::env(WALK_MATCH)
}

namespace eval ::test::catchup_walk {
    variable HOST example.local
    variable TIMEOUT 60000
    variable A walka@example.local
    variable B walkb@example.local
    variable C walkc@example.local
    variable PAGE 10
    variable Seq 0
    variable Tag ""
    variable Knobs {}
    variable Proxy ""
    variable Twin ""
    variable Room ""
    variable Sent {}
    # Where the link is to be cut (cutAfter), and what came of it (DoCut).
    variable Cut {}
    variable Got {}

    proc c {acc} { tacky client $acc }

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
        unset $v
    }

    proc waitUntil {script {ms 60000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc begin {} {
        variable A
        variable B
        variable C
        variable HOST
        variable TIMEOUT
        variable PAGE
        variable Tag
        variable Knobs
        variable Proxy
        variable Sent
        variable Cut
        # In letters, so that no line holds the digits of an archive id.
        set Tag walk[string map {0 a 1 b 2 c 3 d 4 e 5 f 6 g 7 h 8 i 9 j} [clock microseconds]]
        set Sent {}
        set Cut {}
        set Knobs {}
        server_tacky
        # A fresh store's first walk reads every earlier case's lines.
        set Knobs [list MaxCatchupPages $::tacky_message::MaxCatchupPages]
        set ::tacky_message::MaxCatchupPages 400
        set Proxy [TcpProxy [namespace current]::proxy$Tag [server_address] $::test::server::PORT]
        set waits {}
        foreach acc [list $A $B $C] {
            set user [lindex [split $acc @] 0]
            set via [expr {$acc eq $A ? [list -port [$Proxy port]] : ""}]
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user {*}$via
            tacky account enable -acc $acc
            lappend waits [list message <CatchupDone> -acc $acc -jid ""]
        }
        wait_events $waits $TIMEOUT
        [c $A] conn configure -backoff {50 100 200 400}
        waitUntil {[::test::catchup_walk::whole ""]}
        # The pages are short from here on: the earlier cases' lines came in
        # long ones. The peek looks 200 ms below the stored row, a second
        # between two parts of a case standing for the hours.
        foreach {k v} [list PeekPageMax $PAGE ForwardPageMax $PAGE AnchorMarginUs 200000] {
            lappend Knobs $k [set ::tacky_message::$k]
            set ::tacky_message::$k $v
        }
    }

    proc end {} {
        variable A
        variable B
        variable Knobs
        variable Proxy
        variable Twin
        variable Room
        catch {[c $A] conn console 0}
        if {$Room ne ""} {
            catch {wait_call [c $A] bookmarks remove -jid $Room}
            catch {wait_call [c $B] muc destroy_room -jid $Room}
            set Room ""
        }
        if {$Twin ne ""} { catch {$Twin destroy}; set Twin "" }
        server_tacky_destroy
        catch {$Proxy drain}
        catch {$Proxy destroy}
        foreach {k v} $Knobs { set ::tacky_message::$k $v }
    }

    # The account's archive ("") or the room's read through, nothing of it
    # running or in line. A walk's kept place says that it has not ended,
    # but where the archive does not say whose its ids are: it stays there.
    proc whole {room} {
        variable A
        set m [list [c $A] message]
        if {![[c $A] conn isReady] || ![{*}$m walkComplete] || [{*}$m Syncing ""]} { return 0 }
        # The account's walk has its place in a part of its own since 1.5.
        if {[catch {{*}$m accountwalk WalkFrontier get} place]} { set place [{*}$m WalkFrontier get] }
        if {$place ne "" && ![unsaid ""]} { return 0 }
        if {$room eq ""} { return 1 }
        if {[catch {[c $A] muc is_joined -jid $room} j] || !$j} { return 0 }
        expr {![{*}$m Syncing $room?join] && ![{*}$m RoomSyncing $room?join]
            && ([{*}$m RoomFrontier $room?join get] eq "" || [unsaid $room])}
    }

    # Whether the account ("") or the room says that it archives and not
    # whose its ids are.
    proc unsaid {room} {
        variable A
        if {[catch {[c $A] message stanzaids unsaid $room} said]
                && [catch {[c $A] message IdsUnsaid} said]} { return 0 }
        expr {$said eq "1"}
    }

    proc away {} {
        variable A
        variable TIMEOUT
        tacky account disable -acc $A
        waitUntil {![[::test::catchup_walk::c $::test::catchup_walk::A] conn isReady]} $TIMEOUT
        settle 1200
    }

    # What $c wrote so far has been read by the server (a room answers in
    # turn with what it is told).
    proc flush {c {to example.local}} {
        wait_call $c iq request -type get -to $to -timeout 0 \
            -payload [j query -ns http://jabber.org/protocol/disco#info]
    }

    # One line from client $c to $to; $extra: a script of elements beside it.
    proc line {c to label {type chat} {extra {}}} {
        variable Tag
        variable Sent
        set body "$Tag $label"
        set id [string map {" " -} $body]
        $c conn writeImmediate [j message -type $type -to $to -id $id "
            [list j body -body $body]
            [list j origin-id -ns urn:xmpp:sid:0 -id $id]
            $extra
        "]
        lappend Sent $body
    }

    # $n rounds: a line from walkb, one from walkc, one from our own second
    # device to walkb.
    proc others {label n} {
        variable A
        variable B
        variable C
        variable Twin
        for {set i 0} {$i < $n} {incr i} {
            line [c $B] $A "$label b $i"
            line [c $C] $A "$label c $i"
            line $Twin $B "$label own $i"
        }
        foreach w [list [c $B] [c $C] $Twin] { flush $w }
    }

    proc roomSays {label n} {
        variable B
        variable Room
        for {set i 0} {$i < $n} {incr i} { line [c $B] $Room "$label $i" groupchat }
        flush [c $B] $Room
    }

    proc twin {} {
        variable HOST
        variable Twin
        set Twin [tacky_client [namespace current]::twin[incr [namespace current]::Seq] \
            -username walka -password walkapass -host $HOST -resource second \
            -owner ::tacky -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $Twin connect
        waitUntil {[$::test::catchup_walk::Twin conn isReady]}
    }

    # A line heard while here, the anchor of the walk to come.
    proc anchor {} {
        variable A
        variable B
        line [c $B] $A "heard here"
        waitUntil {[llength [::test::catchup_walk::stored ""]] == 1}
    }

    proc newRoom {} {
        variable A
        variable B
        variable Tag
        variable Room
        variable TIMEOUT
        set Room $Tag@conference.example.local
        [c $B] muc join -jid $Room -nick owner
        wait_events [list [list muc <Joined> -acc $B -jid $Room]] $TIMEOUT
        wait_call [c $B] muc create_instant -jid $Room
        wait_call [c $A] bookmarks item -jid $Room -autojoin 1 -nick me
        waitUntil {![catch {[::test::catchup_walk::c $::test::catchup_walk::A] muc is_joined \
            -jid $::test::catchup_walk::Room} j] && $j}
        roomSays "heard here" 1
        waitUntil {[llength [::test::catchup_walk::stored $::test::catchup_walk::Room]] == 1}
        waitUntil {[::test::catchup_walk::whole $::test::catchup_walk::Room]}
    }

    # The link is cut at the $page-th answer (1: the peek's) of the archive
    # of $room ("" the account's) and stays down until `back` lets it up. $how:
    # `back`, it comes back by itself; `anew`, a new session is started.
    proc cutAfter {page room how} {
        variable A
        variable Cut
        variable Got
        set Cut [dict create page $page room $room how $how answers 0]
        set Got ""
        [c $A] conn configure -onconsole ::test::catchup_walk::OnWire
        [c $A] conn console 1
    }

    proc OnWire {dir xml args} {
        variable Cut
        variable Proxy
        if {$Cut eq "" || $dir ne "in" || ![string match "<iq*<fin*urn:xmpp:mam:2*" $xml]} return
        set from ""
        regexp {^<iq[^>]*\sfrom=['"]([^'"/]+)} $xml -> from
        set room [expr {[string match *@conference.* $from] ? $from : ""}]
        if {$room ne [dict get $Cut room]} return
        dict incr Cut answers
        if {[dict get $Cut answers] != [dict get $Cut page]} return
        # Once this answer is worked off: the next page is asked by then.
        after 0 [list ::test::catchup_walk::DoCut $room [dict get $Cut how]]
        set Cut ""
    }

    proc DoCut {room how} {
        variable A
        variable Proxy
        variable Got
        if {[whole $room]} {
            set Got "nothing left to walk at the cut"
            return
        }
        $Proxy refuse 1
        $Proxy kill
        if {$how eq "anew"} { tacky account disable -acc $A }
        set Got cut
    }

    # Back, through the cut if there is one, until the archive is read.
    proc back {{room ""} {how ""} {script {}}} {
        variable A
        variable Proxy
        variable Got
        tacky account enable -acc $A
        if {$how ne ""} {
            waitUntil {$::test::catchup_walk::Got ne ""}
            if {$Got ne "cut"} { error $Got }
            uplevel #0 $script
            $Proxy refuse 0
            if {$how eq "anew"} { tacky account enable -acc $A }
        }
        waitUntil [string map [list ROOM [list $room]] {[::test::catchup_walk::whole ROOM]}] 120000
        # What the end of the run started (the lines after its last page).
        settle 1500
        waitUntil [string map [list ROOM [list $room]] {[::test::catchup_walk::whole ROOM]}]
    }

    # The case's lines in walka's store ("" the direct chats, else the
    # room's): {body id} each.
    proc stored {room} {
        variable A
        variable Tag
        lmap r [[c $A] message messagestore rows] {
            if {[dict get $r kind] ne "message" || ![string match "$Tag *" [dict get $r body]]} continue
            if {($room ne "") != [string match *?join [dict get $r chat_jid]]} continue
            list [dict get $r body] [dict getdef $r server_id ""]
        }
    }

    # The archive read whole by queries of the suite's own, from the case's
    # start: {body id} each, by $acc's client.
    proc archived {acc room} {
        variable Tag
        variable Start
        variable Fin
        variable Read
        set client [c $acc]
        set Read {}
        $client bus subscribe walkread <Message> [list apply {{args} {
            foreach res [xsearch [lindex $args end] result -ns urn:xmpp:mam:2] {
                if {![string match walkread* [xsearch $res -get @queryid]]} continue
                foreach m [xsearch $res forwarded -ns urn:xmpp:forward:0 message] {
                    lappend ::test::catchup_walk::Read [list [xsearch $m body -get body] [xsearch $res -get @id]]
                }
            }
        }}]
        set to [expr {$room eq "" ? "" : [list -to $room]}]
        set after ""
        for {set page 0} {$page < 100} {incr page} {
            set Fin ""
            $client iq request -type set {*}$to -timeout 0 \
                -payload [j query -ns urn:xmpp:mam:2 -queryid walkread$page {
                    j x -ns jabber:x:data -type submit {
                        j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:mam:2 }
                        j field -var start { j value -body $Start }
                    }
                    j set -ns http://jabber.org/protocol/rsm {
                        # Whole at once: a long archive that stamps by the
                        # millisecond may leave a line out at a page's edge.
                        j max -body 5000
                        if {$after ne ""} { j after -body $after }
                    }
                }] -command [list apply {{st args} { set ::test::catchup_walk::Fin $st }}]
            waitUntil {$::test::catchup_walk::Fin ne ""}
            set fin [lindex [xsearch $Fin fin -ns urn:xmpp:mam:2] 0]
            if {$fin eq ""} { error "the archive did not answer: $Fin" }
            set last [xsearch $fin set -ns http://jabber.org/protocol/rsm last -get body]
            if {[xsearch $fin -get @complete] eq "true" || $last eq "" || $last eq $after} break
            set after $last
        }
        $client bus unsubscribe walkread
        lmap r $Read {
            if {![string match "$Tag *" [lindex $r 0]]} continue
            set r
        }
    }

    # {lines the archive is short of, lines the store is short of, lines it
    # has twice, rows under another id than the archive's, holes}
    proc compare {{room ""} {ids 1}} {
        variable A
        variable B
        variable Sent
        set have [stored $room]
        set arch [archived [expr {$room eq "" ? $A : $B}] $room]
        set names [dict create]
        foreach r $arch { dict lappend names [lindex $r 0] [lindex $r 1] }
        set count [dict create]
        set other 0
        foreach r $have {
            lassign $r body id
            dict incr count $body
            if {$ids && $id ne "" && [dict exists $names $body] && $id ni [dict get $names $body]} { incr other }
        }
        set short [lmap b $Sent { if {[dict exists $names $b]} continue; set b }]
        set missing [lmap b [lsort -unique [concat $Sent [dict keys $names]]] {
            if {[dict exists $count $b]} continue
            set b
        }]
        set twice [dict keys [dict filter $count script {k v} { expr {$v > 1} }]]
        set holes 0
        foreach chat [lsort -unique [lmap r [[c $A] message messagestore rows] { dict get $r chat_jid }]] {
            if {($room ne "") != [string match *?join $chat]} continue
            if {$room ne "" && $chat ne "$room?join"} continue
            set first [firstStamp $chat]
            foreach h [[c $A] message messagestore hole list $chat] {
                if {$first ne "" && $h > $first} { incr holes }
            }
        }
        if {[llength $short] || [llength $missing] || [llength $twice] || $other || $holes} {
            puts stderr "WALK archive [llength $arch] store [llength $have] sent [llength $Sent]\
                archive short of: [lrange $short 0 5]; store short of: [lrange $missing 0 5];\
                twice: [lrange $twice 0 5]; other ids $other; holes $holes"
        }
        if {$room ne "" && $::env(TACKY_SERVER) eq "openfire"} { set holes 0 }
        list [llength $short] [llength $missing] [llength $twice] $other $holes
    }

    # The stamp of the case's first row in $chat.
    proc firstStamp {chat} {
        variable A
        variable Tag
        lindex [lsort -integer [lmap r [[c $A] message messagestore rows] {
            if {[dict get $r chat_jid] ne $chat || ![string match "$Tag *" [dict get $r body]]} continue
            dict get $r timestamp
        }]] 0
    }

    proc start {} {
        variable Start
        begin
        # The case's part of the archive, a little before its first line by
        # this machine's clock (the server's is the same one).
        set Start [FormatTimestampISO [expr {[clock microseconds] - 1000000}]]
    }

    set common {
        -constraints withServer
        -setup { ::test::catchup_walk::start }
        -cleanup { ::test::catchup_walk::end }
    }

    foreach {name rounds what} {
        one-page   2  {six lines, less than a page}
        many-pages 20 {sixty lines, six pages}
    } {
        test catchup-walk-int-$name \
            "two contacts and our second device write while the account is away, $what: the store then holds what the archive holds" \
            {*}$common -body [string map [list ROUNDS $rounds] {
                twin
                anchor
                away
                others away ROUNDS
                back
                compare
            }] -result {0 0 0 0 0}
    }

    foreach {place page} {after-the-peek 1 mid-walk 3} {
        foreach {how what} {back {comes back by itself} anew {is followed by a new session}} {
            test catchup-walk-int-cut-$place-$how \
                "a link cut at the archive's answer $page $what, more written meanwhile: the store then holds what the archive holds" \
                {*}$common -body [string map [list PAGE_ $page HOW $how] {
                    twin
                    anchor
                    away
                    others away 20
                    cutAfter PAGE_ "" HOW
                    back "" HOW { ::test::catchup_walk::others down 4 }
                    compare
                }] -result {0 0 0 0 0}

            test catchup-walk-int-room-cut-$place-$how \
                "the same in a room of sixty lines, the link cut at its archive's answer $page" \
                {*}$common -body [string map [list PAGE_ $page HOW $how] {
                    newRoom
                    away
                    set Sent {}
                    roomSays away 60
                    cutAfter PAGE_ $Room HOW
                    back $Room HOW { ::test::catchup_walk::roomSays down 8 }
                    compare $Room [expr {$::env(TACKY_SERVER) ne "openfire"}]
                }] -result {0 0 0 0 0}
        }
    }

    # walkb under a resource without a digit (as the case's Tag).
    proc plainly {} {
        variable B
        tacky account disable -acc $B
        waitUntil {![[::test::catchup_walk::c $::test::catchup_walk::B] conn isReady]}
        [c $B] conn configure -resource contact
        tacky account enable -acc $B
        waitUntil {[[::test::catchup_walk::c $::test::catchup_walk::B] conn isReady]}
    }

    # walka's row of $chat in the list: {unread unread_more}.
    proc unreadOf {chat} {
        variable A
        foreach e [[c $A] chatlist get] {
            if {[dict get $e jid] eq $chat} { return [list [dict get $e unread] [dict get $e unread_more]] }
        }
        return none
    }

    test catchup-walk-int-a-new-device-says-its-count-is-of-a-part \
        {160 lines from one contact and a first walk of one page (three at most): the row counts what is here and says unread_more; paged back to the chat's start the count is of all, the sign gone, and an <Item> said so} \
        {*}$common -body {
            variable HOST
            away
            for {set i 0} {$i < 160} {incr i} { line [c $C] $A "new device $i" }
            flush [c $C]
            settle 1000
            server_tacky_destroy
            # A store of its own, as a new device has.
            server_tacky
            set ::tacky_message::MaxCatchupPages 1
            tacky account add -acc $A -password walkapass -domain $HOST -username walka
            tacky account enable -acc $A
            wait_events [list [list message <CatchupDone> -acc $A -jid ""]] $TIMEOUT
            settle 1500
            lassign [unreadOf $C] n more
            # Openfire hands over the lines it kept for an account that was
            # offline, beside its archive: there the count may be of all.
            set part [expr {$n > 0 && ($n < 160 || $::env(TACKY_SERVER) eq "openfire")}]
            set out [list $part $more]
            set ::test::catchup_walk::Said {}
            set l [tacky listen chatlist <Item> -acc $A [list apply {{chat ev} {
                set e [dict get $ev -item]
                if {[dict get $e jid] eq $chat} { set ::test::catchup_walk::Said [list [dict get $e unread] [dict get $e unread_more]] }
            }} $C]]
            set before ""
            for {set page 0} {$page < 200} {incr page} {
                set rows [wait_call [c $A] message history -chat $C -limit 50 {*}[if {$before ne ""} { list -before $before }]]
                if {![llength $rows]} break
                set before [tcl::mathfunc::min {*}[lmap r $rows { dict get $r timestamp }]]
            }
            settle 1500
            tacky unlisten $l
            lassign [unreadOf $C] all more
            lappend out [expr {$all >= 160}] $more [expr {$::test::catchup_walk::Said eq [list $all 0]}]
            puts "# new device: $n, then $all"
            set out
        } -result {1 1 1 0 1}

    # The id of a line to come, where the archive counts its lines.
    proc toCome {id} { expr {[string is wide -strict $id] ? $id + 30 : "later-$id"} }

    # The last line heard before the absence carries a stanza-id element.
    foreach {name id again} {
        no-line        {string cat 999999999} 0
        written-twice  {string cat 999999999} 1
        a-line-to-come {::test::catchup_walk::toCome [lindex [archived $A ""] end 1]} 0
    } {
        test catchup-walk-int-stanza-id-on-a-line-$name \
            "a line heard before the absence carries a stanza-id ($name): the store then holds what the archive holds" \
            {*}$common -body [string map [list ID $id AGAIN $again] {
                plainly
                twin
                anchor
                set id [ID]
                line [c $B] $A "carries an id" chat [list j stanza-id -ns urn:xmpp:sid:0 -id $id -by $A]
                line [c $C] $A "heard last"
                waitUntil {[lsearch -glob [::test::catchup_walk::stored ""] "*heard last*"] >= 0}
                away
                others away 20
                if {AGAIN} {
                    line [c $B] $A "the same id again" chat [list j stanza-id -ns urn:xmpp:sid:0 -id $id -by $A]
                    others later 5
                }
                back
                compare "" 0
            }] -result {0 0 0 0 0}
    }
}
