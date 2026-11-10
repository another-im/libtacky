# XEP-0402 bookmarks' autojoin against a real server, across the ways a
# session ends: the account disabled and enabled again (a fresh session, the
# store kept), the stream cut under a session without XEP-0198 (a fresh
# session the client did not ask for), and a fresh front end whose store is
# empty (the list read back from PEP). An autojoin room is entered again
# each time, under the bookmark's nick and with its password; a room whose
# autojoin was turned off, or whose bookmark was removed, is not. The
# suites that lean on autojoin (catch-up, tier keep) take it as a means;
# here it is the subject.
#
# Two accounts no other suite uses (bmauto, the bookmarker; bmowner, who
# makes and keeps each room; tests/servers/_lib.sh). Rooms are fresh per
# test and persistent, so a room outlives the front end that made it.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::bookmarks_autojoin_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ME bmauto@example.local
    variable OWNER bmowner@example.local
    variable Proxy ""
    variable Seq 0

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::Seq]
        set $var ""
        {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }

    proc c {acc} { tacky client $acc }

    # Bring both accounts up on a new front end; bmauto through a TcpProxy
    # with XEP-0198 off when $proxied, and bmowner only when $owner.
    proc bringUp {{proxied 0} {owner 1}} {
        variable HOST
        variable ME
        variable OWNER
        variable Proxy
        variable TIMEOUT
        server_tacky
        set accs [list $ME]
        if {$owner} { lappend accs $OWNER }
        foreach acc $accs {
            set u [jid username $acc]
            set via {}
            if {$proxied && $acc eq $ME} {
                set Proxy [TcpProxy [namespace current]::proxy [server_address] $::test::server::PORT]
                set via [list -port [$Proxy port]]
            }
            tacky account add -acc $acc -password ${u}pass -domain $HOST -username $u {*}$via
            if {$proxied && $acc eq $ME} { [c $ME] conn configure -sm 0 }
            tacky account enable -acc $acc
        }
        wait_events [lmap acc $accs { list message <CatchupDone> -acc $acc -jid "" }] $TIMEOUT
    }

    # A persistent room bmowner makes and stays in, with $values as more
    # configuration.
    proc makeRoom {tag {values {}}} {
        variable HOST
        variable OWNER
        variable TIMEOUT
        set jid "bm$tag-[clock microseconds]@conference.$HOST"
        set seen [expect_events [list [list muc <Joined> -acc $OWNER -jid $jid]]]
        [c $OWNER] muc join -jid $jid -nick owner
        wait_expected $seen $TIMEOUT
        lassign [call [c $OWNER] muc get_config -jid $jid] ok form
        if {$ok ne "ok"} { error "no configuration form for $jid: $form" }
        lassign [call [c $OWNER] muc set_config -jid $jid -form [::tacky::forms::apply $form \
            [dict merge {muc#roomconfig_persistentroom 1} $values]]] ok err
        if {$ok ne "ok"} { error "$jid was not configured: $err" }
        return $jid
    }

    # bmauto bookmarks $room with autojoin and waits until it is in.
    proc bookmarkJoined {room args} {
        variable ME
        variable TIMEOUT
        set seen [expect_events [list [list muc <Joined> -acc $ME -jid $room]]]
        [c $ME] bookmarks item -jid $room -autojoin 1 {*}$args
        wait_expected $seen $TIMEOUT
        waitUntil {[serverHas $room]}
    }

    # Whether bmauto's PEP holds $room's bookmark: read through the same
    # stream the publish went out on, so it is ordered after it.
    proc serverHas {room} {
        variable ME
        variable TIMEOUT
        set var [namespace current]::_item[incr [namespace current]::Seq]
        set $var ""
        [c $ME] iq request -type get \
            -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:bookmarks:1 { j item -id $room }
            }] -command [list apply {{var s} { set $var $s }} $var]
        wait_var $var $TIMEOUT
        set s [set $var]
        expr {[xsearch $s -get @type] eq "result"
              && [llength [xsearch $s pubsub items item conference]] > 0}
    }

    # Whether bmowner sees $nick in $room.
    proc ownerSees {room nick} {
        variable OWNER
        expr {[[c $OWNER] muc occupant -jid $room -nick $nick] ne ""}
    }

    # bmauto's account disabled and enabled again; answers once its
    # catch-up is done (the bookmarks fetched and every autojoin room
    # joined or asked for).
    proc reconnect {} {
        variable ME
        variable TIMEOUT
        tacky account disable -acc $ME
        set seen [expect_events [list [list message <CatchupDone> -acc $ME -jid ""]]]
        tacky account enable -acc $ME
        wait_expected $seen $TIMEOUT
    }

    # Everything bmauto bookmarked goes, so the next test and the next run
    # start with no autojoin room; then the rooms are destroyed.
    variable Made {}
    proc cleanup {} {
        variable ME
        variable OWNER
        variable Made
        variable Proxy
        catch {
            foreach row [tacky bookmarks get -acc $ME] {
                catch {call [c $ME] bookmarks remove -jid [dict get $row jid]}
            }
        }
        catch {
            foreach room $Made {
                catch {call [c $OWNER] muc destroy_room -jid $room}
            }
        }
        set Made {}
        server_tacky_destroy
        if {$Proxy ne ""} {
            catch {$Proxy drain 2000}
            catch {$Proxy destroy}
            set Proxy ""
        }
    }

    proc fresh {tag {values {}}} {
        variable Made
        set room [makeRoom $tag $values]
        lappend Made $room
        return $room
    }

    set common {
        -constraints withServer
        -setup { ::test::bookmarks_autojoin_int::bringUp }
        -cleanup { ::test::bookmarks_autojoin_int::cleanup }
    }

    test bookmarks-autojoin-int-a-new-session-rejoins-under-the-bookmarks-nick \
        {after a disable and an enable the autojoin room is entered again under the bookmark's nick, and the owner sees it there} \
        {*}$common \
        -body {
            variable ME
            set room [fresh rejoin]
            bookmarkJoined $room -nick bookie
            reconnect
            waitUntil {[[c $ME] muc is_joined -jid $room]}
            waitUntil {[ownerSees $room bookie]}
            list [[c $ME] muc my_nick -jid $room] [tacky bookmarks autojoin -acc $ME -jid $room]
        } -result {bookie 1}

    test bookmarks-autojoin-int-a-cut-stream-without-resumption-rejoins \
        {a stream cut under a session without XEP-0198 gives a fresh session, which enters the autojoin room again} \
        -constraints withServer \
        -setup { ::test::bookmarks_autojoin_int::bringUp 1 } \
        -cleanup { ::test::bookmarks_autojoin_int::cleanup } \
        -body {
            variable ME
            variable Proxy
            variable TIMEOUT
            set room [fresh cut]
            bookmarkJoined $room -nick cutter
            set seen [expect_events [list [list muc <Joined> -acc $ME -jid $room]]]
            $Proxy kill
            wait_expected $seen 60000
            waitUntil {[ownerSees $room cutter]}
            list [[c $ME] muc is_joined -jid $room] [dict getdef [[c $ME] conn status] sm ""]
        } -match glob -result {1 *}

    test bookmarks-autojoin-int-a-fresh-front-end-joins-only-the-autojoin-rooms \
        {a front end with an empty store reads the bookmarks from PEP and enters the autojoin room, not the one bookmarked without autojoin} \
        {*}$common \
        -body {
            variable ME
            variable TIMEOUT
            set auto [fresh auto]
            set manual [fresh manual]
            bookmarkJoined $auto -nick auto
            [c $ME] bookmarks item -jid $manual -autojoin 0 -nick manual
            waitUntil {[serverHas $manual]}
            # A new transient front end for bmauto alone: nothing kept.
            server_tacky_destroy
            server_tacky
            tacky account add -acc $ME -password bmautopass -domain example.local -username bmauto
            set seen [expect_events [list [list muc <Joined> -acc $ME -jid $auto]]]
            tacky account enable -acc $ME
            wait_expected $seen $TIMEOUT
            # bmowner is gone with the old front end; it comes back to
            # look, and the round trip settles what bmauto asked for.
            tacky account add -acc bmowner@example.local -password bmownerpass \
                -domain example.local -username bmowner
            tacky account enable -acc bmowner@example.local
            wait_events {{message <CatchupDone> -acc bmowner@example.local -jid ""}} $TIMEOUT
            list [[c $ME] muc is_joined -jid $auto] [[c $ME] muc is_joined -jid $manual] \
                [tacky bookmarks autojoin -acc $ME -jid $manual] \
                [expr {$manual in [lmap r [tacky bookmarks get -acc $ME] { dict get $r jid }]}]
        } -result {1 0 0 1}

    test bookmarks-autojoin-int-a-password-bookmark-gets-in-again \
        {a password room's bookmark carries the password, and the new session gets in with it} \
        {*}$common \
        -body {
            variable ME
            set room [fresh pass {muc#roomconfig_passwordprotectedroom 1 muc#roomconfig_roomsecret opensesame}]
            bookmarkJoined $room -nick guest -password opensesame
            reconnect
            waitUntil {[[c $ME] muc is_joined -jid $room]}
            waitUntil {[ownerSees $room guest]}
            [c $ME] muc is_joined -jid $room
        } -result 1

    test bookmarks-autojoin-int-a-removed-bookmark-leaves-and-stays-out \
        {removing the bookmark takes us out of the room, and the next session does not enter it} \
        {*}$common \
        -body {
            variable ME
            set room [fresh removed]
            bookmarkJoined $room -nick gone
            lassign [call [c $ME] bookmarks remove -jid $room] ok
            waitUntil {![[c $ME] muc is_joined -jid $room]}
            waitUntil {![ownerSees $room gone]}
            reconnect
            # A rejoin would be under way by now: the catch-up is done.
            settle 1000
            list $ok [[c $ME] muc is_joined -jid $room] [ownerSees $room gone] [serverHas $room]
        } -result {ok 0 0 0}

    test bookmarks-autojoin-int-leave-turns-autojoin-off-for-good \
        {bookmarks leave takes us out and clears autojoin on the server, so the next session stays out and the bookmark stays} \
        {*}$common \
        -body {
            variable ME
            set room [fresh left]
            bookmarkJoined $room -nick leaver
            [c $ME] bookmarks leave -jid $room
            waitUntil {![[c $ME] muc is_joined -jid $room]}
            waitUntil {![ownerSees $room leaver]}
            reconnect
            settle 1000
            list [[c $ME] muc is_joined -jid $room] [ownerSees $room leaver] \
                [tacky bookmarks autojoin -acc $ME -jid $room] [serverHas $room]
        } -result {0 0 0 1}

    # bmauto's own persistent room (it owns it), joined and bookmarked with
    # autojoin.
    proc ownRoom {tag} {
        variable HOST
        variable ME
        variable TIMEOUT
        variable Made
        set jid "bm$tag-[clock microseconds]@conference.$HOST"
        lappend Made $jid
        set seen [expect_events [list [list muc <Joined> -acc $ME -jid $jid]]]
        [c $ME] muc join -jid $jid -nick boss
        wait_expected $seen $TIMEOUT
        lassign [call [c $ME] muc get_config -jid $jid] ok form
        if {$ok ne "ok"} { error "no configuration form for $jid: $form" }
        lassign [call [c $ME] muc set_config -jid $jid -form [::tacky::forms::apply $form \
            {muc#roomconfig_persistentroom 1}]] ok err
        if {$ok ne "ok"} { error "$jid was not configured: $err" }
        [c $ME] bookmarks item -jid $jid -autojoin 1 -nick boss
        waitUntil {[serverHas $jid]}
        return $jid
    }

    # The autojoin of bmauto's bookmark of $room as its PEP holds it.
    proc serverAutojoin {room} {
        variable ME
        variable TIMEOUT
        set var [namespace current]::_item[incr [namespace current]::Seq]
        set $var ""
        [c $ME] iq request -type get \
            -payload [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:bookmarks:1 { j item -id $room }
            }] -command [list apply {{var s} { set $var $s }} $var]
        wait_var $var $TIMEOUT
        xsearch [set $var] pubsub items item conference -get @autojoin
    }

    # What $room's disco#info answers bmowner: "result", "absent" for a
    # room that is not there (ejabberd's item-not-found, Prosody's gone for
    # a destroyed room it keeps a tombstone of), else the error's condition.
    proc roomInfo {room} {
        variable OWNER
        variable TIMEOUT
        set var [namespace current]::_info[incr [namespace current]::Seq]
        set $var ""
        [c $OWNER] iq request -type get -to $room \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [list apply {{var s} { set $var $s }} $var]
        wait_var $var $TIMEOUT
        set s [set $var]
        if {[xsearch $s -get @type] eq "result"} { return result }
        set condition [dict get [stanza_error $s] condition]
        expr {$condition in {item-not-found gone} ? "absent" : $condition}
    }

    test bookmarks-autojoin-int-a-room-destroyed-by-us-is-not-made-again \
        {interop issue 1, comment 1015: the owner destroys its autojoin room; the bookmark's autojoin is cleared (on the server too), and the next session neither joins nor creates the room} \
        {*}$common \
        -body {
            variable ME
            variable TIMEOUT
            set room [ownRoom destroyed]
            set seen [expect_events [list [list muc <Destroyed> -acc $ME -jid $room]]]
            lassign [call [c $ME] muc destroy_room -jid $room] ok
            wait_expected $seen $TIMEOUT
            waitUntil {[serverAutojoin $room] eq "false"}
            set before [roomInfo $room]
            reconnect
            settle 1000
            list $ok [[c $ME] muc is_joined -jid $room] \
                [tacky bookmarks autojoin -acc $ME -jid $room] [serverHas $room] \
                $before [roomInfo $room]
        } -result {ok 0 0 1 absent absent}

    # The room_state the bookmarks list gives $room for bmauto ("missing"
    # for no bookmark).
    proc roomState {room} {
        variable ME
        foreach r [[c $ME] bookmarks get] {
            if {[dict get $r jid] eq $room} { return [dict get $r room_state] }
        }
        return missing
    }

    test bookmarks-autojoin-int-our-destroy-is-told-with-acc-and-leaves-the-room \
        {anotherim-js#95: our destroy of a room we are in, in the server's own order: one <Destroyed> with -acc, then the room's state told and read no longer joined, the chat list's row with it (since 1.2.7)} \
        {*}$common \
        -body {
            variable ME
            variable TIMEOUT
            set room [ownRoom told]
            set before [roomState $room]
            set ::bm_told {}
            tacky listen -tag bmtold muc <Destroyed> [list apply {{ev} {
                lappend ::bm_told [dict get $ev -acc]
            }}]
            set seen [expect_events [list \
                [list muc <Destroyed> -acc $ME -jid $room] \
                [list bookmarks <RoomState> -acc $ME -jid $room -state idle] \
                [list chatlist <Item> -acc $ME -jid $room?join]]]
            lassign [call [c $ME] muc destroy_room -jid $room] ok
            wait_expected $seen $TIMEOUT
            settle 500
            tacky unlisten bmtold
            list $ok $before $::bm_told [roomState $room] \
                [[c $ME] muc is_joined -jid $room]
        } -result [list ok joined [list $ME] idle 0]

    test bookmarks-autojoin-int-another-owners-destroy-is-told-with-acc \
        {anotherim-js#95: another owner destroys a room we are in: <Destroyed> with -acc, and the room's state is no longer joined (since 1.2.7)} \
        {*}$common \
        -body {
            variable ME
            variable OWNER
            variable TIMEOUT
            set room [fresh othertold]
            bookmarkJoined $room -nick roamer
            set before [roomState $room]
            set seen [expect_events [list \
                [list muc <Destroyed> -acc $ME -jid $room] \
                [list bookmarks <RoomState> -acc $ME -jid $room -state idle]]]
            lassign [call [c $OWNER] muc destroy_room -jid $room] ok
            wait_expected $seen $TIMEOUT
            list $ok $before [roomState $room] [[c $ME] muc is_joined -jid $room]
        } -result {ok joined idle 0}

    test bookmarks-autojoin-int-a-room-gone-while-away-is-not-made-again \
        {an autojoin room destroyed while we were away (its bookmark still autojoin): the sign-in asks the room, hears it is not there, tells <Gone> and does not create it; the bookmark is kept} \
        {*}$common \
        -body {
            variable ME
            variable OWNER
            variable TIMEOUT
            set room [fresh away]
            bookmarkJoined $room -nick roamer
            tacky account disable -acc $ME
            lassign [call [c $OWNER] muc destroy_room -jid $room] ok
            set seen [expect_events [list [list muc <Gone> -acc $ME -jid $room] \
                [list message <CatchupDone> -acc $ME -jid ""]]]
            tacky account enable -acc $ME
            wait_expected $seen $TIMEOUT
            settle 1000
            list $ok [[c $ME] muc is_joined -jid $room] \
                [tacky bookmarks autojoin -acc $ME -jid $room] [roomInfo $room]
        } -result {ok 0 1 absent}
}
