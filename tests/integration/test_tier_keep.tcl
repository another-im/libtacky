# A tier switch on a real server (2026-11-03): `storage close_main` (the
# phone locking) and the unlock of the main tier hand the account's stream
# from one client to the next (tacky_client HandOver, -adopt) instead of
# closing it and binding afresh. Against ejabberd: one bound resource across
# a lock and an unlock, no ready of a new session, no presence of ours the
# peer sees, a message the peer sent while locked filed at the unlock, the
# peer online in the full client the moment it exists, and a message sent
# right after the unlock delivered at once.
#
# The suite also writes what each switch cost on the wire -- stanzas out and
# in, readies, the peer's presences from us, the send's latency -- to
# _build/tierkeep-measure.txt, which the lane report quotes (run on the code
# before the change, the same file says what a fresh bind cost).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::tierkeep {
    variable HOST example.local
    variable A tierkeepa@example.local
    variable B tierkeepb@example.local
    variable got {}
    variable bReady 0
    # The counters of a window (Count): out.TAG, in.TAG, ready, peerpres.
    variable N
    array set N {}
    variable bHandle ""
    variable counting 0
    # The show of A's last available presence B received.
    variable aShow ""

    proc settle {ms} {
        set v ::test::tierkeep::_tick
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }
    proc until {script ms} {
        set end [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} { return 0 }
            settle 20
        }
        return 1
    }

    # B's stanzas: messages' bodies, and our presences while counting.
    proc onB {stanza} {
        variable got
        variable A
        variable counting
        variable N
        switch -- [dict get $stanza tag] {
            message {
                set body [xsearch $stanza body -get body]
                if {$body ne ""} { lappend got [list [clock milliseconds] $body] }
            }
            presence {
                if {$counting && [jid bare [xsearch $stanza -get @from]] eq $A} {
                    incr N(peerpres)
                }
                if {[jid bare [xsearch $stanza -get @from]] eq $A
                        && [xsearch $stanza -get @type] eq ""} {
                    set ::test::tierkeep::aShow [xsearch $stanza show -get body]
                    if {$::test::tierkeep::aShow eq ""} { set ::test::tierkeep::aShow available }
                }
                if {[xsearch $stanza -get @type] eq "subscribe"} {
                    ::tk_b write [j presence -to [jid bare [xsearch $stanza -get @from]] -type subscribed]
                }
            }
        }
        ::tk_b durable
    }
    proc onBReady {args} { set ::test::tierkeep::bReady 1 }

    proc onSend {cmd op} {
        variable counting
        variable bHandle
        variable N
        if {!$counting} return
        if {[lindex $cmd 1] eq $bHandle} return
        incr N(out.[dict get [lindex $cmd 2] tag])
    }
    proc onEvent {cmd op} {
        variable counting
        variable bHandle
        variable N
        if {!$counting} return
        set h [lindex $cmd end-1]
        if {$h eq $bHandle} return
        set ev [lindex $cmd end]
        switch -- [dict get $ev type] {
            stanza { incr N(in.[dict get [dict get $ev node] tag]) }
            ready  { incr N(ready) }
        }
    }
    proc start {} {
        variable N
        variable counting
        array unset N
        array set N {ready 0 peerpres 0 out.message 0 out.iq 0 out.presence 0
            in.message 0 in.iq 0 in.presence 0}
        set counting 1
    }
    proc stop {} {
        variable N
        variable counting
        set counting 0
        set out [list out [expr {$N(out.message) + $N(out.iq) + $N(out.presence)}] \
            out_iq $N(out.iq) out_presence $N(out.presence) \
            in [expr {$N(in.message) + $N(in.iq) + $N(in.presence)}] \
            in_presence $N(in.presence) readies $N(ready) peer_presences $N(peerpres)]
        return $out
    }
    proc measure {line} {
        set f [open [file join [file dirname [info script]] .. .. _build tierkeep-measure.txt] a]
        puts $f "[clock format [clock seconds] -format %Y-%m-%dT%H:%M:%S] $line"
        close $f
    }

    proc setup {} {
        variable HOST
        variable A
        variable B
        variable bHandle
        variable cfg
        variable K1
        variable K2
        set cfg [file tempdir tacky-tierkeep]
        file mkdir [file join $cfg data] [file join $cfg cache]
        tacky_init -transient 0 -config-dir $cfg -data-dir [file join $cfg data] \
            -cache-dir [file join $cfg cache] -media-backend remote {*}[server_args backend]
        tacky setting set -key messages_from_strangers -value 1
        # The backend itself, for the storage calls a host makes with keys.
        interp alias {} ::test::tierkeep::backend {} [set [info object namespace ::tacky]::Backend]
        tacky account add -acc $A -password tierkeepapass -domain $HOST -username tierkeepa
        tacky account enable -acc $A
        wait_events [list [list conn <State> -acc $A -state connected]] 20000
        set K1 [::tacky::core::keyring::random 32]
        set K2 [::tacky::core::keyring::random 32]
        backend storage encrypt -passphrase hunter2
        backend storage split -passphrase hunter2 -mainKey $K2
        backend storage set_device_key -key $K1 -mainKey $K2
        backend storage lock
        backend storage unlock -key $K1 -mainKey $K2
        until {[[tacky client $A] conn state] eq "connected"} 20000

        conn ::tk_b {*}[server_args] -host $HOST -username tierkeepb -password tierkeepbpass \
            -resource peer -autoreconnect 1 \
            -onready ::test::tierkeep::onBReady -onstanza ::test::tierkeep::onB
        ::tk_b connect
        wait_value ::test::tierkeep::bReady 1 20000
        set bHandle [::tk_b Handle]
        # Subscribed both ways: B asks and answers A's ask (onB). B is
        # available first: a server keeps A's ask back from an account with
        # no available device (RFC 6121 3.1.3), and the wait below ran out.
        ::tk_b write [j presence]
        set a [tacky client $A]
        $a roster subscribe -jid $B
        ::tk_b write [j presence -to $A -type subscribe]
        settle 1000
        $a roster approve -jid $B
        if {![until {[$a roster subscription -jid $B] eq "both"} 10000]} { error "A and B are not subscribed both ways" }
        ::tk_b write [j presence]
        if {![until {[[tacky client $A] presence is_online -jid $B]} 10000]} { error "B's presence did not reach A" }
        $a omemo set_enabled -jid $B -value 0
        settle 500

        trace add execution ::tacky::xmpp::session::send enter ::test::tierkeep::onSend
        mock_trace add ::conn OnEvent enter ::test::tierkeep::onEvent
    }

    proc cleanup {} {
        variable cfg
        catch {trace remove execution ::tacky::xmpp::session::send enter ::test::tierkeep::onSend}
        catch {mock_trace remove ::conn OnEvent enter ::test::tierkeep::onEvent}
        catch {::tk_b close}
        catch {::tk_b destroy}
        catch {server_tacky_destroy}
        catch {file delete -force $cfg}
    }
}

test tierkeep-lock-and-unlock-keep-one-stream \
    {close_main and the unlock on ejabberd: the same session and bound resource throughout, no new ready, no presence of ours the peer sees, the peer's message from the locked time filed, the peer online at once, and a message right after the unlock delivered at once} \
    -constraints withServer \
    -setup ::test::tierkeep::setup -cleanup ::test::tierkeep::cleanup -body {
        namespace upvar ::test::tierkeep A A B B K2 K2 got got
        set a [tacky client $A]
        set jid0 [$a conn bound_jid]
        set h0 [$a conn Handle]

        ::test::tierkeep::start
        ::test::tierkeep::backend storage close_main
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        ::test::tierkeep::settle 3000
        set lock [::test::tierkeep::stop]
        set c [tacky client $A]
        set callTier [list [$c tier] [expr {[$c conn Handle] eq $h0}] [expr {[$c conn bound_jid] eq $jid0}]]

        ::tk_b write [j message -to $A -type chat -id tk1 { j body -body "while locked" }]
        ::test::tierkeep::settle 1000

        ::test::tierkeep::start
        set t0 [clock milliseconds]
        ::test::tierkeep::backend storage unlock -mainKey $K2
        set f [tacky client $A]
        set onlineAtOnce [$f presence is_online -jid $B]
        set got {}
        tacky message send -acc $A -chat $B -body "right after"
        ::test::tierkeep::until {[llength $got] > 0} 20000
        set latency [expr {[lindex $got 0 0] - $t0}]
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        ::test::tierkeep::settle 3000
        set unlock [::test::tierkeep::stop]
        set filed [lmap m [$f message messagestore rows $B] { dict get $m body }]
        ::test::tierkeep::measure "lock {$lock} unlock {$unlock} send_latency_ms $latency online_at_once $onlineAtOnce"

        list $callTier [$f tier] [expr {[$f conn Handle] eq $h0}] \
            [expr {[$f conn bound_jid] eq $jid0}] \
            [dict get $lock readies] [dict get $lock peer_presences] \
            [dict get $unlock readies] [dict get $unlock peer_presences] \
            $onlineAtOnce [expr {"while locked" in $filed}] [expr {$latency < 2000}]
    } -result {{call 1 1} full 1 1 0 0 0 0 1 1 1}

# A read on another device reaches the locked phone (the user, 2026-11-03:
# a room's notice on a locked phone kept growing after the desktop read the
# room, while a 1:1 chat's went away). The desktop here is a twin of A's
# account (a second full libtacky client under another resource, presence
# sent); B writes in a room both are in and to A. A room read reaches the
# call tier only as the XEP-0490 PEP event, which ejabberd's PEP sends from
# the publisher's session to each own resource whose caps (as that session
# learnt them from the resource's presence and the server's disco#info of
# it) carry urn:xmpp:mds:displayed:0+notify; a 1:1 read also as the carbon
# of the <displayed/> marker. Both on the stream the lock handed over (the
# full client's caps still on the server) and on a call tier bound afresh
# (the account disabled and enabled while locked: the call tier's own
# presence and caps).
namespace eval ::test::tierkeep {
    variable ROOM tierkeepmds@conference.example.local
    variable T ""
    variable sealedRead {}

    proc onSealedRead {ev} {
        variable sealedRead
        lappend sealedRead [dict get $ev -chat]
    }

    # The row of client $c in $chat whose body is $body, or "".
    proc row {c chat body} {
        foreach m [dict get [$c message messagestore get latest $chat] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }

    # The twin reads $chat up to the row $body, as the app does for a chat
    # on screen: its read point, the marker and the XEP-0490 publish.
    proc twinReads {chat body} {
        variable T
        until {[set r [row $T $chat $body]] ne "" && [dict get $r server_id] ne ""} 20000
        set r [row $T $chat $body]
        $T message mark_own_read -chat $chat -id [row_id_of $T $chat [dict get $r timestamp]]
        $T message mark_displayed -chat $chat -id [row_id_of $T $chat [dict get $r timestamp]]
    }

    proc setupMds {} {
        variable HOST
        variable A
        variable ROOM
        variable T
        variable sealedRead
        setup
        set T [tacky_client [namespace current]::twin -username tierkeepa \
            -password tierkeepapass -host $HOST -resource desk -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $T connect
        until {[jid resource [$T cget -jid]] ne "" && [$T conn isReady]} 20000
        settle 1500
        # The room: the twin makes it, A and B join.
        set v [namespace current]::_joined
        set $v 0
        $T muc join -jid $ROOM -nick desk
        until {[$T muc is_joined -jid $ROOM]} 20000
        set $v 0
        $T muc create_instant -jid $ROOM -command [list apply {{v args} { set $v 1 }} $v]
        wait_value $v 1 20000
        [tacky client $A] muc join -jid $ROOM -nick phone
        until {[[tacky client $A] muc is_joined -jid $ROOM]} 20000
        ::tk_b write [j presence -to $ROOM/bee { j x -ns http://jabber.org/protocol/muc }]
        settle 1500
        set sealedRead {}
        tacky listen notify <SealedRead> -acc $A ::test::tierkeep::onSealedRead
    }

    proc cleanupMds {} {
        variable T
        if {$T ne ""} { catch {$T destroy} }
        set T ""
        cleanup
    }
}

test tierkeep-a-read-on-another-device-reaches-the-locked-phone \
    {locked (the call tier, on the handed-over stream and again bound afresh): the twin's read of the room is told as notify <SealedRead> -chat <room> within seconds, and its read of the 1:1 chat as <SealedRead> -chat <peer>} \
    -constraints {withServer notMongoose} \
    -setup ::test::tierkeep::setupMds -cleanup ::test::tierkeep::cleanupMds -body {
        namespace upvar ::test::tierkeep A A B B ROOM ROOM sealedRead sealedRead
        ::test::tierkeep::backend storage close_main
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        ::test::tierkeep::settle 2000
        set tier [[tacky client $A] tier]

        # The handed-over stream.
        set tag [clock milliseconds]
        ::tk_b write [j message -to $ROOM -type groupchat -id r1$tag { j body -body "room one $tag" }]
        ::test::tierkeep::twinReads $ROOM?join "room one $tag"
        set roomKept [::test::tierkeep::until {$ROOM in $sealedRead} 10000]

        set sealedRead {}
        ::tk_b write [j message -to $A -type chat -id c1$tag {
            j body -body "chat one $tag"
            j markable -ns urn:xmpp:chat-markers:0
        }]
        ::test::tierkeep::twinReads $B "chat one $tag"
        set chatKept [::test::tierkeep::until {$B in $sealedRead} 10000]

        # A call tier bound afresh.
        ::test::tierkeep::start
        tacky account disable -acc $A
        ::test::tierkeep::settle 1000
        tacky account enable -acc $A
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        ::test::tierkeep::settle 3000
        set fresh [list [[tacky client $A] tier] [[tacky client $A] conn state] \
            [dict get [::test::tierkeep::stop] readies]]
        set sealedRead {}
        ::tk_b write [j message -to $ROOM -type groupchat -id r2$tag { j body -body "room two $tag" }]
        ::test::tierkeep::twinReads $ROOM?join "room two $tag"
        set roomFresh [::test::tierkeep::until {$ROOM in $sealedRead} 10000]

        list $tier $roomKept $chatKept $fresh $roomFresh
    } -result {call 1 1 {call connected 1} 1}

# A room's count against a read on another device (the user, 2026-11-06:
# "I often see '32 new messages · last author' notification from MUC,
# however it is 100% not 32 messages, it is maybe 2 or 5 new messages - but
# other 30 messages was read on other device"). B writes 32 messages into
# the room; the twin (the desktop) reads up to the 30th once all are in. What
# A then counts for the room must be the 2 left, wherever A was meanwhile:
# locked (the call tier, which keeps no rooms, then the unlock's catch-up),
# offline (a fresh session's catch-up, a phone's socket cut by Doze), or
# online in the room. Counted as the host sees it: the room's unread, and
# the -unread of every notify <Notify> for the room after the read.
namespace eval ::test::tierkeep {
    variable notifies {}
    variable sealedRoom 0
    variable ownReads {}

    proc onOwnRead {ev} {
        variable ownReads
        lappend ownReads [dict get $ev -jid]
    }

    proc onNotify {ev} {
        variable notifies
        variable ROOM
        if {[string match $ROOM* [dict get $ev -jid]]} {
            lappend notifies [dict get $ev -unread]
        }
    }
    proc onSealed {ev} {
        variable sealedRoom
        variable ROOM
        if {[dict get $ev -chat] eq $ROOM} { incr sealedRoom }
    }

    # B writes N messages into the room, "n<i> TAG", and waits until the
    # twin holds the last with its stanza-id.
    proc burst {n tag {from 1}} {
        variable ROOM
        variable T
        for {set i $from} {$i <= $n} {incr i} {
            ::tk_b write [j message -to $ROOM -type groupchat -id b$i$tag [list j body -body "n$i $tag"]]
        }
        until {[set r [row $T $ROOM?join "n$n $tag"]] ne "" && [dict get $r server_id] ne ""} 20000
    }

    # A's unread for the room once its client holds the row BODY.
    proc roomUnread {body} {
        variable A
        variable ROOM
        if {![until {![catch {row [tacky client $A] $ROOM?join $body} r] && $r ne ""} 30000]} {
            return -code error "A never got \"$body\""
        }
        settle 3000
        [tacky client $A] message messagestore unreadCount $ROOM?join
    }

    proc setupCount {} {
        variable A
        variable ROOM
        variable notifies
        variable sealedRoom
        setupMds
        # The room is A's as the app keeps one: bookmarked, joined at every
        # fresh session of a full client.
        [tacky client $A] bookmarks item -jid $ROOM -autojoin 1 -nick phone
        settle 1500
        # The room alerts at every message, as a room the user set so.
        tacky notify set -acc $A -chat $ROOM?join -muted 0 -mentions 1
        set notifies {}
        set sealedRoom 0
        tacky listen notify <Notify> -acc $A ::test::tierkeep::onNotify
        tacky listen notify <Sealed> -acc $A ::test::tierkeep::onSealed
        set ::test::tierkeep::ownReads {}
        tacky listen message <OwnRead> -acc $A ::test::tierkeep::onOwnRead
    }
}

# Not on Openfire: what A reads of the room while locked or offline is
# its archive's copy, whose <result id='109158'> is the room log's numeric
# messageId while the twin's displayed item names the room's
# <stanza-id id='...uuid...'/> (as the room's live copy and its RSM
# <first>/<last> do): no row of A's has that id, so the read point never
# moves (34 and 66 unread where 2 are).
test tierkeep-a-room-read-elsewhere-while-locked-leaves-its-rest \
    {locked while B writes 32 messages into the room and the twin reads 30 of them: after the unlock A's room counts 2 unread, and no notify <Notify> for it says more} \
    -constraints {withServer notMongoose notPlainOpenfire} \
    -setup ::test::tierkeep::setupCount -cleanup ::test::tierkeep::cleanupMds -body {
        namespace upvar ::test::tierkeep A A K2 K2 ROOM ROOM notifies notifies \
            sealedRoom sealedRoom sealedRead sealedRead
        ::test::tierkeep::backend storage close_main
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        ::test::tierkeep::settle 2000
        set tag [clock milliseconds]
        ::test::tierkeep::burst 32 $tag
        ::test::tierkeep::twinReads $ROOM?join "n30 $tag"
        ::test::tierkeep::settle 3000
        set locked [list $sealedRoom [expr {$ROOM in $sealedRead}]]
        set notifies {}
        ::test::tierkeep::backend storage unlock -mainKey $K2
        set unread [::test::tierkeep::roomUnread "n32 $tag"]
        list $locked $unread [expr {[llength $notifies] && [lindex [lsort -integer $notifies] end] > 2}]
    } -result {{0 1} 2 0}

# Not on Openfire: as above.
test tierkeep-a-room-read-elsewhere-while-offline-leaves-its-rest \
    {offline (the account disabled, a fresh session after) while B writes 32 messages into the room and the twin reads 30: the catch-up leaves A's room at 2 unread, and no notify <Notify> for it says more} \
    -constraints {withServer notMongoose notPlainOpenfire} \
    -setup ::test::tierkeep::setupCount -cleanup ::test::tierkeep::cleanupMds -body {
        namespace upvar ::test::tierkeep A A ROOM ROOM notifies notifies
        tacky account disable -acc $A
        ::test::tierkeep::settle 1500
        set tag [clock milliseconds]
        ::test::tierkeep::burst 32 $tag
        ::test::tierkeep::twinReads $ROOM?join "n30 $tag"
        ::test::tierkeep::settle 2000
        set notifies {}
        tacky account enable -acc $A
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        set unread [::test::tierkeep::roomUnread "n32 $tag"]
        list $unread [expr {[llength $notifies] && [lindex [lsort -integer $notifies] end] > 2}]
    } -result {2 0}

test tierkeep-a-room-read-elsewhere-while-online-leaves-its-rest \
    {online in the room while B writes 32 messages and the twin reads 30: A's room counts 2 unread, message <OwnRead> names the room as its row does (room?join, which a host's notice key drops), and every notify <Notify> after the read says no more} \
    -constraints {withServer notMongoose} \
    -setup ::test::tierkeep::setupCount -cleanup ::test::tierkeep::cleanupMds -body {
        namespace upvar ::test::tierkeep A A ROOM ROOM notifies notifies ownReads ownReads
        set tag [clock milliseconds]
        ::test::tierkeep::burst 30 $tag
        ::test::tierkeep::twinReads $ROOM?join "n30 $tag"
        ::test::tierkeep::settle 2000
        set notifies {}
        ::tk_b write [j message -to $ROOM -type groupchat -id b31$tag [list j body -body "n31 $tag"]]
        ::tk_b write [j message -to $ROOM -type groupchat -id b32$tag [list j body -body "n32 $tag"]]
        set unread [::test::tierkeep::roomUnread "n32 $tag"]
        list $unread [expr {"$ROOM?join" in $ownReads}] [expr {[llength $notifies] && [lindex [lsort -integer $notifies] end] > 2}]
    } -result {2 1 0}

# The read the phone never heard (the user's 2026-11-06 report, the phone's
# side): the desktop reads the room on while the phone's full client hears
# nothing of it -- its stream down, a backgrounded app's network blocked,
# the event gone with the session -- and then the phone locks. The full
# client knew the room read up to the 10th message, the node now says the
# 30th: the call tier's first fetch tells notify <SealedRead> for the room,
# so the host's "20 new messages" from before the lock goes rather than
# growing with what comes after.
test tierkeep-a-room-read-while-the-phone-heard-nothing-is-told-at-the-lock \
    {the full client heard the twin read the room up to the 10th message and nothing after (the event of its read up to the 30th lost, as with a stream that went down); at the lock the call tier's first fetch of the node finds the room read further and tells notify <SealedRead> -chat <room>} \
    -constraints {withServer notMongoose} \
    -setup ::test::tierkeep::setupCount -cleanup ::test::tierkeep::cleanupMds -body {
        namespace upvar ::test::tierkeep A A ROOM ROOM sealedRead sealedRead
        set tag [clock milliseconds]
        ::test::tierkeep::burst 10 $tag
        ::test::tierkeep::twinReads $ROOM?join "n10 $tag"
        set heard [::test::tierkeep::until {[[tacky client $A] message messagestore unreadCount $ROOM?join] == 0} 10000]
        ::test::tierkeep::burst 30 $tag 11
        ::test::tierkeep::until {[::test::tierkeep::row [tacky client $A] $ROOM?join "n30 $tag"] ne ""} 20000
        # The read's event never reaches the full client.
        [tacky client $A] pubsub unhandler urn:xmpp:mds:displayed:0
        ::test::tierkeep::twinReads $ROOM?join "n30 $tag"
        ::test::tierkeep::settle 1500
        set unheard [[tacky client $A] message messagestore unreadCount $ROOM?join]
        set sealedRead {}
        ::test::tierkeep::backend storage close_main
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        set told [::test::tierkeep::until {$ROOM in $sealedRead} 10000]
        list $heard $unheard [[tacky client $A] tier] $told
    } -result {1 20 call 1}

# The show the user set survives the call tier (presence.tcl, "The
# two-tier store"): A sets away, the main tier closes, and the call tier
# binds afresh (the account disabled and enabled while locked, as a sleep
# that outlasted the stream's resumption leaves it); B sees away from that
# bind, and still after the unlock, never a plain available.
test tierkeep-the-call-tier-keeps-the-show-set \
    {A's away, set before the lock, is what B sees from a call tier bound afresh and after the unlock} \
    -constraints withServer \
    -setup ::test::tierkeep::setup -cleanup ::test::tierkeep::cleanup -body {
        namespace upvar ::test::tierkeep A A K2 K2 aShow aShow
        tacky presence set -acc $A -show away
        ::test::tierkeep::until {$aShow eq "away"} 10000
        set before $aShow
        ::test::tierkeep::backend storage close_main
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        set aShow ""
        tacky account disable -acc $A
        ::test::tierkeep::settle 1000
        tacky account enable -acc $A
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        ::test::tierkeep::until {$aShow ne ""} 10000
        set locked [list [[tacky client $A] tier] $aShow \
            [dict get [tacky presence own -acc $A] show]]
        tacky presence set_idle -acc $A -since [expr {([clock seconds] - 600) * 1000000}]
        ::test::tierkeep::settle 1500
        lappend locked $aShow
        ::test::tierkeep::backend storage unlock -mainKey $K2
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        ::test::tierkeep::settle 2000
        list $before $locked [[tacky client $A] tier] $aShow \
            [dict get [tacky presence own -acc $A] show]
    } -result {away {call away away away} full away away}

# The first sign-in on a device, its store encrypted and split right after it
# (the app does): one stream, and the server's question for the caps ver it
# never met is answered on it, so its +notify events come at once. The client
# name is this run's own, so no server knows the ver.
namespace eval ::test::tierkeep {
    variable events {}

    proc onPep {cmd op} {
        variable events
        set ev [lindex $cmd end]
        if {[dict get $ev type] ne "stanza"} return
        lappend events {*}[xsearch [dict get $ev node] event items item -gather @id]
    }

    proc setupFirst {} {
        variable cfg
        variable events
        set events {}
        set cfg [file tempdir tacky-tierkeep]
        file mkdir [file join $cfg data] [file join $cfg cache]
        tacky_init -transient 0 -config-dir $cfg -data-dir [file join $cfg data] \
            -cache-dir [file join $cfg cache] -media-backend remote \
            -client-name "Tierkeep [clock microseconds]" {*}[server_args backend]
        interp alias {} ::test::tierkeep::backend {} [set [info object namespace ::tacky]::Backend]
        mock_trace add ::conn OnEvent enter ::test::tierkeep::onEvent
        mock_trace add ::conn OnEvent enter ::test::tierkeep::onPep
    }
    proc cleanupFirst {} {
        catch {mock_trace remove ::conn OnEvent enter ::test::tierkeep::onPep}
        cleanup
    }
}

test tierkeep-a-first-sign-in-encrypted-at-once-hears-pep \
    {a store encrypted and split the moment its new account is connected keeps the stream: one ready, and what another device publishes right after comes as an event} \
    -constraints withServer \
    -setup ::test::tierkeep::setupFirst -cleanup ::test::tierkeep::cleanupFirst -body {
        namespace upvar ::test::tierkeep A A HOST HOST events events bHandle bHandle
        set bHandle ""
        ::test::tierkeep::start
        tacky account add -acc $A -password tierkeepapass -domain $HOST -username tierkeepa
        tacky account enable -acc $A
        wait_events [list [list conn <State> -acc $A -state connected]] 20000
        ::test::tierkeep::backend storage encrypt -passphrase hunter2
        ::test::tierkeep::backend storage split -passphrase hunter2 \
            -mainKey [::tacky::core::keyring::random 32]
        ::test::tierkeep::until {[[tacky client $A] conn state] eq "connected"} 20000
        ::test::tierkeep::settle 3000
        set readies [dict get [::test::tierkeep::stop] readies]
        conn ::tk_b {*}[server_args] -host $HOST -username tierkeepa -password tierkeepapass \
            -resource publisher -onready ::test::tierkeep::onBReady
        set ::test::tierkeep::bReady 0
        ::tk_b connect
        wait_value ::test::tierkeep::bReady 1 20000
        # ejabberd sends an event to the resources the publisher's session
        # knows, those whose presence it had.
        ::tk_b write [j presence]
        ::test::tierkeep::settle 1500
        set chat pep[clock microseconds]@example.local
        ::tk_b write [j iq -type set -id pep1 {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j publish -node urn:xmpp:mds:displayed:0 {
                    j item -id $chat {
                        j displayed -ns urn:xmpp:mds:displayed:0 {
                            j stanza-id -ns urn:xmpp:sid:0 -id 1 -by $A
                        }
                    }
                }
            }
        }]
        list [[tacky client $A] tier] $readies [::test::tierkeep::until {$chat in $events} 10000]
    } -result {full 1 1}

# What an unlock on the kept stream asks (2026-12-28: a phone's asked some
# 370 requests and 0.9 MB each time, 300 of them the same as two minutes
# before). A has two rooms with lines and one whose archive holds only
# what makes no row (a line with a hint and no body), contacts, and read
# points naming messages that made no row.
namespace eval ::test::tierkeep {
    variable asked {}
    variable asking 0
    variable swallow ""
    variable gotBytes 0
    variable gotResults 0

    # One request as `type ADDRESS namespace node`, the shape of a mam query
    # beside it.
    proc askShape {node} {
        variable A
        set to [dict getdef [dict get $node attrs] to ""]
        set child [lindex [dict get $node children] 0]
        if {$child eq ""} { return "" }
        set ns [dict getdef [dict get $child attrs] xmlns [dict getdef $child ns ""]]
        set what [xsearch $child items -get @node]
        if {$what eq ""} { set what [xsearch $child -get @node] }
        set more {}
        foreach v [xsearch $child x field -gather @var] { if {$v ne "FORM_TYPE"} { lappend more $v } }
        foreach t {before after} {
            if {[llength [xsearch $child set $t]]} { lappend more $t }
        }
        list [dict getdef [dict get $node attrs] type ""] $to $ns $what {*}$more
    }
    proc onAsk {cmd op} {
        variable asking
        variable asked
        variable bHandle
        variable T
        variable swallow
        if {!$asking} return
        set h [lindex $cmd 1]
        if {$h eq $bHandle || ($T ne "" && $h eq [$T conn Handle])} return
        set node [lindex $cmd 2]
        if {[dict get $node tag] ne "iq" || [dict getdef [dict get $node attrs] type ""] ni {get set}} return
        lappend asked [askShape $node]
        # The archive question to $swallow never goes out: not answered yet.
        if {$swallow ne "" && [lrange [lindex $asked end] 1 2] eq [list $swallow urn:xmpp:mam:2]} { error swallowed }
    }
    proc onGot {cmd op} {
        variable asking
        variable bHandle
        variable T
        variable gotBytes
        variable gotResults
        if {!$asking} return
        set h [lindex $cmd end-1]
        if {$h eq $bHandle || ($T ne "" && $h eq [$T conn Handle])} return
        set ev [lindex $cmd end]
        if {[dict get $ev type] ne "stanza"} return
        incr gotBytes [string length [::tacky::core::xml::write [dict get $ev node]]]
        incr gotResults [llength [xsearch [dict get $ev node] result -ns urn:xmpp:mam:2]]
    }
    # Lock, WHILE run, unlock; the requests of the unlock.
    proc lockUnlock {{while {}} {ms 4000}} {
        variable A
        variable K2
        variable asking
        variable asked
        variable gotBytes
        variable gotResults
        backend storage close_main
        until {[[tacky client $A] conn state] eq "connected"} 20000
        settle 2000
        uplevel 1 $while
        set asked {}
        set gotBytes 0
        set gotResults 0
        set asking 1
        backend storage unlock -mainKey $K2
        until {[[tacky client $A] conn state] eq "connected"} 20000
        settle $ms
        set asking 0
        return $asked
    }
    # The requests of LOG that match the glob patterns (type to ns node more).
    proc asksOf {log args} {
        set out {}
        foreach shape $log {
            set hit 1
            foreach p $args v [lrange $shape 0 [llength $args]-1] {
                if {![string match $p $v]} { set hit 0; break }
            }
            if {$hit} { lappend out $shape }
        }
        return $out
    }
    proc setupAsks {} {
        setupMds
        variable A
        variable B
        variable ROOM
        variable asked {}
        variable quiet tierkeepquiet@conference.example.local
        set a [tacky client $A]
        $a bookmarks item -jid $ROOM -autojoin 1 -nick phone
        set v [namespace current]::_joined
        ::tk_b write [j presence -to $quiet/bee { j x -ns http://jabber.org/protocol/muc }]
        settle 1000
        ::tk_b write [j iq -type set -to $quiet -id q1 {
            j query -ns http://jabber.org/protocol/muc#owner { j x -ns jabber:x:data -type submit }
        }]
        settle 1000
        for {set i 0} {$i < 3} {incr i} {
            ::tk_b write [j message -to $quiet -type groupchat -id q$i[clock microseconds] {
                j silent -ns urn:example:silent
                j store -ns urn:xmpp:hints
            }]
        }
        $a bookmarks item -jid $quiet -autojoin 1 -nick phone
        until {[$a muc is_joined -jid $quiet]} 20000
        set tag [clock milliseconds]
        burst 12 $tag
        for {set i 0} {$i < 5} {incr i} {
            ::tk_b write [j message -to $A -type chat -id d$i$tag [list j body -body "direct $i $tag"]]
        }
        until {[row [tacky client $A] $B "direct 4 $tag"] ne ""} 20000
        settle 2000
        trace add execution ::tacky::xmpp::session::send enter ::test::tierkeep::onAsk
        mock_trace add ::conn OnEvent enter ::test::tierkeep::onGot
    }
    proc cleanupAsks {} {
        catch {trace remove execution ::tacky::xmpp::session::send enter ::test::tierkeep::onAsk}
        catch {mock_trace remove ::conn OnEvent enter ::test::tierkeep::onGot}
        cleanupMds
    }
    proc measureAsks {name log} {
        variable gotBytes
        variable gotResults
        measure "$name asks [llength $log] bytes_in $gotBytes archive_results $gotResults"
        foreach shape [lsort $log] { measure "  $name $shape" }
    }
}

test tierkeep-an-unlock-asks-only-what-it-cannot-know \
    {two locks and unlocks with nothing said between: no archive result comes again at the second} \
    -constraints {withServer notMongoose} \
    -setup ::test::tierkeep::setupAsks -cleanup ::test::tierkeep::cleanupAsks -body {
        ::test::tierkeep::measureAsks first [::test::tierkeep::lockUnlock]
        set log [::test::tierkeep::lockUnlock]
        ::test::tierkeep::measureAsks second $log
        # Openfire's archive, of milliseconds, is asked from a second before
        # the last message (mam.tcl PageEdge): the few of that second again.
        set n $::test::tierkeep::gotResults
        expr {$::env(TACKY_SERVER) eq "openfire" && $n <= 30 ? 0 : $n}
    } -result 0

# How many of $chat's rows end in TAG, of the newest 300.
proc ::test::tierkeep::rowsOf {chat tag} {
    variable A
    set n 0
    foreach m [dict get [[tacky client $A] message messagestore get latest $chat 300] messages] {
        if {[string match "* $tag" [::test::helpers::msgText $m]]} { incr n }
    }
    return $n
}

test tierkeep-what-was-said-during-a-lock-is-read-at-the-unlock \
    {a second lock with lines in a room, one in the room whose archive made no row, and direct ones, then a third with more room lines than one page: every one is there once} \
    -constraints {withServer notMongoose} \
    -setup ::test::tierkeep::setupAsks -cleanup ::test::tierkeep::cleanupAsks -body {
        namespace upvar ::test::tierkeep A A ROOM ROOM B B quiet quiet
        ::test::tierkeep::lockUnlock
        set t1 few[clock milliseconds]
        ::test::tierkeep::lockUnlock {
            ::test::tierkeep::burst 3 $t1
            ::tk_b write [j message -to $quiet -type groupchat -id s$t1 {
                j silent -ns urn:example:silent
                j store -ns urn:xmpp:hints
            }]
            ::tk_b write [j message -to $quiet -type groupchat -id r$t1 [list j body -body "quiet $t1"]]
            ::tk_b write [j message -to $A -type chat -id d$t1 [list j body -body "direct $t1"]]
            ::test::tierkeep::settle 1500
        }
        set seen [list [::test::tierkeep::rowsOf $ROOM?join $t1] \
            [::test::tierkeep::rowsOf $quiet?join $t1] [::test::tierkeep::rowsOf $B $t1]]
        set t2 many[clock milliseconds]
        ::test::tierkeep::lockUnlock { ::test::tierkeep::burst 70 $t2; ::test::tierkeep::settle 1500 } 8000
        lappend seen [::test::tierkeep::rowsOf $ROOM?join $t2]
    } -result {3 1 1 70}

test tierkeep-a-lock-before-the-rooms-archive-is-read-loses-nothing \
    {a room with no row here: two lines while locked, the unlock's archive question not answered when a line comes live and the next lock falls: the unlock after that has all three, once} \
    -constraints {withServer notMongoose} \
    -setup ::test::tierkeep::setupAsks -cleanup {
        set ::test::tierkeep::swallow ""
        ::test::tierkeep::cleanupAsks
    } -body {
        namespace upvar ::test::tierkeep A A quiet quiet swallow swallow
        ::test::tierkeep::lockUnlock
        set tag lost[clock milliseconds]
        set say {{quiet n tag} { ::tk_b write [j message -to $quiet -type groupchat -id $n$tag [list j body -body "$n $tag"]] }}
        set swallow $quiet
        ::test::tierkeep::lockUnlock {
            apply $say $quiet x1 $tag
            apply $say $quiet x2 $tag
            ::test::tierkeep::settle 1500
        }
        set swallow ""
        set before [::test::tierkeep::rowsOf $quiet?join $tag]
        apply $say $quiet y $tag
        ::test::tierkeep::until {[::test::tierkeep::rowsOf $quiet?join $tag] > 0} 20000
        set live [::test::tierkeep::rowsOf $quiet?join $tag]
        ::test::tierkeep::lockUnlock
        list $before $live [::test::tierkeep::rowsOf $quiet?join $tag]
    } -result {0 1 3}

cleanupTests
