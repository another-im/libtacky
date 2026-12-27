# What Prosody and ejabberd do with joins, shared nicks and presence that is
# not a join, and what our clients make of it: the server behaviours read in
# Prosody 13.0's muc.lib.lua / lock.lib.lua and ejabberd 26.09's
# mod_muc_room.erl (2026-11-10), checked against the servers themselves.
#
# Each case records what the server sent (the XML console of the client
# that got it) and what our clients believe afterwards. The expected results
# are what the source reading predicts; where the two servers differ, a case
# runs on one of them (Prosody: notEjabberd notMongoose notOpenfire;
# ejabberd: notProsody notMongoose notOpenfire). Where the spec has the
# answer, the expected result is the spec's, and a server that differs fails
# it: that is a finding about the server.
#
# romeo's device A is the `tacky` account; device B a second libtacky client
# of romeo beside it (twin), each with a store of its own. juliet owns the
# room, made fresh for each case.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_server_joins_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ROMEO romeo@example.local
    variable JULIET juliet@example.local
    variable ROOM ""
    variable Seq 0
    variable Twins {}
    # client -> the console's elements, {dir xml} each
    variable Seen

    proc settle {ms} {
        after $ms [list set [namespace current]::_settled 1]
        vwait [namespace current]::_settled
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    # Like waitUntil, but answers whether it came true.
    proc within {script {ms 5000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} { return 1 }
            settle 100
        }
        return 0
    }

    # Another session of romeo outside tacky's account table.
    proc twin {name} {
        variable HOST
        variable Twins
        set c [tacky_client [namespace current]::$name -username romeo \
            -password romeopass -host $HOST -resource $name -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        lappend Twins $c
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        photoSaid $c
        watch $c
        return $c
    }

    # Our own vCard's answer in: our presence says our photo's hash from
    # then on (XEP-0153 4.2 allows none before), and the rooms we are in
    # by then are sent it again. A case counts the presences of its own
    # joins, so no join goes out ahead of that answer.
    proc photoSaid {c} {
        waitUntil {[llength [concat {*}[lmap x [$c presence RoomChildren] {
            xsearch $x photo
        }]]]}
    }

    proc A {} { tacky client $::test::muc_server_joins_int::ROMEO }
    proc J {} { tacky client $::test::muc_server_joins_int::JULIET }

    # --- the wire ------------------------------------------------------

    proc watch {c} {
        variable Seen
        set Seen($c) {}
        $c conn configure -onconsole [list [namespace current]::OnConsole $c]
        $c conn console 1
    }

    proc OnConsole {c dir xml args} {
        variable Seen
        lappend Seen($c) [list $dir $xml]
    }

    proc mark {c} {
        variable Seen
        llength $Seen($c)
    }

    # The presences $c received since $m from $from (a full occupant JID).
    proc presFrom {c m from} {
        variable Seen
        set out {}
        set re "from=\[\"'\][string map {. \\. + \\+} $from]\[\"'\]"
        foreach e [lrange $Seen($c) $m end] {
            lassign $e dir xml
            if {$dir ne "in" || ![string match <presence* $xml]} continue
            if {![regexp $re $xml]} continue
            lappend out $xml
        }
        return $out
    }

    # One received presence as type:codes, codes sorted, "-" for none.
    proc brief {xml} {
        set type available
        regexp {^<presence[^>]*\stype=["']([a-z]+)["']} $xml -> type
        if {$type eq "error"} {
            return error:[condition $xml]
        }
        set codes [lsort -integer [lmap {- c} [regexp -all -inline {<status[^>]*code=["'](\d+)["']} $xml] {set c}]]
        return $type:[expr {[llength $codes] ? [join $codes ,] : "-"}]
    }

    # An error's condition: its element in the stanza-errors namespace (a
    # server may write <text/> before it).
    proc condition {xml} {
        foreach {- tag} [regexp -all -inline {<([a-z-]+)[^>]*xmlns=["']urn:ietf:params:xml:ns:xmpp-stanzas["']} $xml] {
            if {$tag ne "text"} { return $tag }
        }
        return ?
    }

    proc briefs {c m from} { lmap x [presFrom $c $m $from] { brief $x } }

    # The iq $c received since $m with id $id: result, or error:<condition>.
    proc iqAnswer {c m id} {
        variable Seen
        foreach e [lrange $Seen($c) $m end] {
            lassign $e dir xml
            if {$dir ne "in" || ![string match <iq* $xml]} continue
            if {![regexp "id=\[\"'\]$id\[\"'\]" $xml]} continue
            if {[regexp {type=["']error["']} $xml]} {
                return error:[condition $xml]
            }
            return result
        }
        return none
    }

    # --- the rooms -----------------------------------------------------

    proc nicks {c} {
        variable ROOM
        lsort [lmap o [$c muc occupants -jid $ROOM] { dict get $o nick }]
    }

    proc enter {c nick} {
        variable ROOM
        $c muc join -jid $ROOM -nick $nick
        waitUntil {[$c muc is_joined -jid $ROOM]}
    }

    # juliet makes $room (on $service) and unlocks it.
    proc makeRoom {room} {
        variable TIMEOUT
        set v [namespace current]::_joined
        set $v 0
        set t [tacky listen muc <Joined> -acc $::test::muc_server_joins_int::JULIET -jid $room \
            [list apply {{v ev} { set $v 1 }} $v]]
        [J] muc join -jid $room -nick juliet
        wait_var $v $TIMEOUT
        tacky unlisten $t
        set d [namespace current]::_inst
        set $d 0
        [J] muc create_instant -jid $room -command [list apply {{d args} { set $d 1 }} $d]
        wait_var $d $TIMEOUT
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable ROOM
        variable TIMEOUT
        variable Seq
        set ROOM srvjoin[clock milliseconds][incr Seq]@conference.example.local
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events [list \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]] $TIMEOUT
        foreach c [list [A] [J]] {
            photoSaid $c
            watch $c
        }
        makeRoom $ROOM
    }

    proc cleanup {} {
        variable Twins
        foreach c $Twins { catch {$c destroy} }
        set Twins {}
        catch {[A] conn console 0}
        catch {[J] conn console 0}
        server_tacky_destroy
    }

    set common {
        -setup { ::test::muc_server_joins_int::setup }
        -cleanup { ::test::muc_server_joins_int::cleanup }
    }
    set prosody {withServer notEjabberd notMongoose notOpenfire}
    set ejabberd {withServer notProsody notMongoose notOpenfire}
    set both {withServer notMongoose notOpenfire}
    # The cases Openfire 5.1.2 answers as ejabberd does (rig, 2026-12-14).
    set ejabberdOpenfire {withServer notProsody notMongoose}
    set bothOpenfire {withServer notMongoose}

    # --- a presence that is not a join ----------------------------------
    #
    # XEP-0045 7.2.20: since 1.32 a service is RECOMMENDED to answer an
    # available presence without <x/> from a non-occupant with a kick (110
    # 307 333). Prosody refuses it item-not-found ("You are not currently
    # connected to this chat", muc.lib.lua:622); ejabberd takes it for a
    # join (mod_muc_room.erl:1404). Written raw, as our client's `status`
    # or `nick` writes it for a room it is not in (yet).

    proc plainPresence {} {
        variable ROOM
        set m [mark [A]]
        [A] conn writeImmediate [j presence -to $ROOM/romeo]
        within {[llength [presFrom [A] $m $ROOM/romeo]]} 5000
        set got [lindex [briefs [A] $m $ROOM/romeo] end]
        set seen [expr {"romeo" in [nicks [J]]}]
        # Out again, whatever it did.
        [A] conn writeImmediate [j presence -to $ROOM/romeo -type unavailable]
        list $got $seen [[A] muc is_joined -jid $ROOM]
    }

    test muc-server-joins-int-prosody-refuses-a-plain-presence \
        {Prosody: an available presence without <x/> from a non-occupant is refused item-not-found; nobody joins} \
        {*}$common -constraints $prosody -body {
            plainPresence
        } -result {error:item-not-found 0 0}

    test muc-server-joins-int-ejabberd-joins-a-plain-presence \
        {ejabberd: an available presence without <x/> from a non-occupant joins it (110), behind our client's back} \
        {*}$common -constraints $ejabberdOpenfire -body {
            set r [plainPresence]
            lreplace $r 0 0 [expr {[string match available:*110* [lindex $r 0]]}]
        } -result {1 1 0}

    # --- two devices, one nick ------------------------------------------
    #
    # XEP-0045 7.2.9: a second resource of the occupant's bare JID SHOULD be
    # let in under its nick. Both servers do, unconditionally. What device
    # A, in first, hears of B's join differs: Prosody sends A a fresh self-
    # presence (110); ejabberd sends A its own nick's presence without 110
    # (the newest session is the nick's face at equal priority).

    test muc-server-joins-int-second-device-same-nick-prosody \
        {Prosody: B joins under A's nick; both in, A hears a self-presence (110), one romeo in every roster} \
        {*}$common -constraints $prosody -body {
            variable ROOM
            enter [A] romeo
            set b [twin devb]
            set m [mark [A]]
            enter $b romeo
            settle 1000
            list [[A] muc is_joined -jid $ROOM] [briefs [A] $m $ROOM/romeo] \
                [nicks [A]] [nicks $b] [nicks [J]] [[A] muc my_nick -jid $ROOM]
        } -result {1 available:110 {juliet romeo} {juliet romeo} {juliet romeo} romeo}

    test muc-server-joins-int-second-device-same-nick-ejabberd \
        {ejabberd: B joins under A's nick; both in, A hears its own nick's presence without 110, one romeo in every roster} \
        {*}$common -constraints $ejabberd -body {
            variable ROOM
            enter [A] romeo
            set b [twin devb]
            set m [mark [A]]
            enter $b romeo
            settle 1000
            list [[A] muc is_joined -jid $ROOM] [briefs [A] $m $ROOM/romeo] \
                [nicks [A]] [nicks $b] [nicks [J]] [[A] muc my_nick -jid $ROOM]
        } -result {1 available:- {juliet romeo} {juliet romeo} {juliet romeo} romeo}

    # One device of a shared nick leaves. The occupant stays (the other
    # device is in it): Prosody refreshes it to A (110), ejabberd tells A
    # nothing. Both: A still in, juliet still sees romeo.
    proc shareThenBLeaves {} {
        variable ROOM
        enter [A] romeo
        set b [twin devb]
        enter $b romeo
        settle 1000
        set m [mark [A]]
        $b muc leave -jid $ROOM
        waitUntil {![$b muc is_joined -jid $ROOM]}
        settle 1000
        list [briefs [A] $m $ROOM/romeo] [[A] muc is_joined -jid $ROOM] \
            [nicks [A]] [nicks [J]]
    }

    test muc-server-joins-int-shared-nick-one-leaves-prosody \
        {Prosody: B leaves the nick it shares with A; A is told with a self-presence and stays in} \
        {*}$common -constraints $prosody -body {
            shareThenBLeaves
        } -result {available:110 1 {juliet romeo} {juliet romeo}}

    test muc-server-joins-int-shared-nick-one-leaves-ejabberd \
        {ejabberd: B leaves the nick it shares with A; A is told nothing and stays in} \
        {*}$common -constraints $ejabberdOpenfire -body {
            shareThenBLeaves
        } -result {{} 1 {juliet romeo} {juliet romeo}}

    # One device of a shared nick renames: both servers move that session
    # alone (Prosody splits the occupant, muc.lib.lua:725; ejabberd moves
    # the full JID, mod_muc_room.erl:2838). A should end as romeo2 beside
    # B's romeo, everyone seeing both. What A is sent differs: Prosody a
    # 303+110 for romeo, 110 for romeo2, then romeo again (B); ejabberd
    # romeo2 with 110 alone, no 303.
    proc shareThenARenames {} {
        variable ROOM
        enter [A] romeo
        set b [twin devb]
        enter $b romeo
        settle 1000
        set m [mark [A]]
        [A] muc nick -jid $ROOM -nick romeo2
        within {[[A] muc my_nick -jid $ROOM] eq "romeo2"} 5000
        settle 1000
        list [briefs [A] $m $ROOM/romeo] [briefs [A] $m $ROOM/romeo2] \
            [[A] muc my_nick -jid $ROOM] [nicks [A]] \
            [$b muc my_nick -jid $ROOM] [nicks $b] [nicks [J]]
    }

    test muc-server-joins-int-shared-nick-one-renames-prosody \
        {Prosody: A renames out of the nick it shares with B; the occupant splits, A romeo2 beside B's romeo} \
        {*}$common -constraints $prosody -body {
            shareThenARenames
        } -result {{unavailable:110,303 available:-} available:110 romeo2 {juliet romeo romeo2} romeo {juliet romeo romeo2} {juliet romeo romeo2}}

    test muc-server-joins-int-shared-nick-one-renames-ejabberd \
        {ejabberd: A renames out of the nick it shares with B; A alone moves (no 303), A romeo2 beside B's romeo} \
        {*}$common -constraints $ejabberd -body {
            shareThenARenames
        } -result {{} available:110 romeo2 {juliet romeo romeo2} romeo {juliet romeo romeo2} {juliet romeo romeo2}}

    # A, alone under romeo-a, renames into romeo, B's nick: the bookmark's
    # nick followed on the second device (bookmarks FollowNick). Prosody
    # first sends A an unavailable for romeo, role none, no 110 ("you are
    # joining pre-existing session"), which reads as B leaving; ejabberd
    # sends the 303+110 for romeo-a and then romeo with 110 (the source
    # reading said it would not, the nick having a session already; the rig
    # says it does). A should end as romeo, with one romeo in
    # every roster, and no host told that romeo left.
    proc renameIntoB {} {
        variable ROOM
        set b [twin devb]
        enter $b romeo
        enter [A] romeo-a
        settle 1000
        set gone [namespace current]::_gone
        set $gone {}
        [A] bus subscribe ::test::muc_server_joins_int muc:<Unavailable> \
            [list apply {{v args} { lappend $v [dict get $args -nick] }} $gone]
        set m [mark [A]]
        [A] muc nick -jid $ROOM -nick romeo
        within {[[A] muc my_nick -jid $ROOM] eq "romeo"} 5000
        settle 1000
        catch {[A] bus unsubscribe ::test::muc_server_joins_int}
        list [briefs [A] $m $ROOM/romeo] [briefs [A] $m $ROOM/romeo-a] \
            [[A] muc my_nick -jid $ROOM] [nicks [A]] [set $gone] \
            [nicks $b] [nicks [J]]
    }

    test muc-server-joins-int-rename-into-own-other-device-prosody \
        {Prosody: A renames into B's nick; A ends as romeo with one romeo everywhere, and no host is told romeo left} \
        {*}$common -constraints $prosody -body {
            renameIntoB
        } -result {{unavailable:- available:110} unavailable:110,303 romeo {juliet romeo} {} {juliet romeo} {juliet romeo}}

    test muc-server-joins-int-rename-into-own-other-device-ejabberd \
        {ejabberd: A renames into B's nick; A ends as romeo with one romeo everywhere} \
        {*}$common -constraints $ejabberdOpenfire -body {
            renameIntoB
        } -result {available:110 unavailable:110,303 romeo {juliet romeo} {} {juliet romeo} {juliet romeo}}

    # --- the join's id on the room's answer ---------------------------------
    #
    # XEP-0045 7.2: "the room might also reflect the original 'id' value if
    # provided in the presence stanza sent by the user". Whether it does
    # decides whether a client can tell its join's answer from a late
    # answer to an earlier join under the same nick. Observed per server:
    # the id on our self-presence and on a refusal of the join.

    proc joinIds {} {
        variable ROOM
        variable Seen
        set a [A]
        set m [mark $a]
        $a muc join -jid $ROOM -nick romeo
        waitUntil {[$a muc is_joined -jid $ROOM]}
        set sent ""
        set got ""
        foreach e [lrange $Seen($a) $m end] {
            lassign $e dir xml
            if {$dir eq "out" && [string match <presence* $xml] && [string first $ROOM/romeo $xml] >= 0} {
                regexp {\sid=["']([^"']+)["']} $xml -> sent
            }
            if {$dir eq "in" && [string match <presence* $xml] && [regexp {code=["']110["']} $xml]} {
                regexp {\sid=["']([^"']+)["']} $xml -> got
            }
        }
        # A refusal: a nick juliet holds.
        set b [twin devb]
        set m [mark $b]
        $b muc join -jid $ROOM -nick juliet
        within {[llength [presFrom $b $m $ROOM/juliet]]} 5000
        set rsent ""
        set rgot ""
        foreach e [lrange $Seen($b) $m end] {
            lassign $e dir xml
            if {$dir eq "out" && [string match <presence* $xml] && [string first $ROOM/juliet $xml] >= 0} {
                regexp {\sid=["']([^"']+)["']} $xml -> rsent
            }
            if {$dir eq "in" && [string match <presence* $xml] && [string first $ROOM/ $xml] >= 0
                    && [string first {type="error"} $xml] + [string first {type='error'} $xml] > -2} {
                regexp {\sid=["']([^"']+)["']} $xml -> rgot
            }
        }
        if {$rsent eq "" || $rgot ne $rsent} {
            puts stderr "the refused join: sent id \"$rsent\", answered \"$rgot\":"
            foreach e [lrange $Seen($b) $m end] { puts stderr "    [lindex $e 0] [string range [lindex $e 1] 0 600]" }
        }
        # Our leave's echo (110).
        set m [mark $a]
        $a conn writeImmediate [j presence -to $ROOM/romeo -type unavailable -id leaveprobe1]
        within {[llength [presFrom $a $m $ROOM/romeo]]} 5000
        set lgot ""
        foreach x [presFrom $a $m $ROOM/romeo] {
            if {[regexp {code=["']110["']} $x]} { regexp {\sid=["']([^"']+)["']} $x -> lgot }
        }
        list [expr {$sent ne "" && $got eq $sent}] [expr {$rsent ne "" && $rgot eq $rsent}] \
            [expr {$lgot eq "leaveprobe1"}]
    }

    test muc-server-joins-int-the-join-id-on-the-answers         {the room's self-presence and its refusal of a join carry the join presence's id (XEP-0045 7.2: MAY), and its echo of our leave the leave's} \
        {*}$common -constraints $bothOpenfire -body {
            joinIds
        } -result {1 1 1}

    # --- self-ping (XEP-0410) from the device that is not in -------------
    #
    # B is not in the room, A is, under romeo: B's self-ping to room/romeo
    # must say B is not in (not-acceptable), whatever A is.

    test muc-server-joins-int-self-ping-from-the-device-not-in \
        {B, not in the room while A is under romeo, pings room/romeo: not-acceptable on both servers} \
        {*}$common -constraints $bothOpenfire -body {
            variable ROOM
            enter [A] romeo
            set b [twin devb]
            set m [mark $b]
            set id fuzzping[clock milliseconds]
            $b conn writeImmediate [j iq -type get -id $id -to $ROOM/romeo {
                j ping -ns urn:xmpp:ping
            }]
            within {[iqAnswer $b $m $id] ne "none"} 5000
            iqAnswer $b $m $id
        } -result error:not-acceptable

    # --- a kick of a shared nick ------------------------------------------
    #
    # The moderator kicks the occupant romeo, which A and B share: the
    # occupant goes, both devices with it (XEP-0045 8.2 kicks an occupant),
    # and the room carries on. ejabberd's set_role removes the nick's entry
    # with the one full JID it kicks (mod_muc_room.erl:1841), which the
    # source reading says may leave B behind in a broken room.

    test muc-server-joins-int-kick-of-a-shared-nick \
        {juliet kicks romeo, shared by A and B: both devices are out, and the room still lets B back in} \
        {*}$common -constraints $bothOpenfire -body {
            variable ROOM
            enter [A] romeo
            set b [twin devb]
            enter $b romeo
            settle 1000
            set k [namespace current]::_kicked
            set $k ""
            [J] muc kick -jid $ROOM -nick romeo -reason fuzz \
                -command [list apply {{v args} { set $v ok }} $k] \
                -onerror [list apply {{v e} { set $v "error: $e" }} $k]
            within {[set $k] ne ""} 5000
            settle 2000
            set out [list [set $k] [[A] muc is_joined -jid $ROOM] [$b muc is_joined -jid $ROOM] [nicks [J]]]
            $b muc join -jid $ROOM -nick romeo
            lappend out [within {[$b muc is_joined -jid $ROOM]} 8000]
        } -result {ok 0 0 juliet 1}

    # --- a join queued behind a room's end ---------------------------------
    #
    # A, alone in a room it made, leaves it while B's join is on its way:
    # the room ends with its last occupant (Prosody destroys an empty
    # non-persistent room, ejabberd stops a temporary one's process).
    # ejabberd 26.09 drops a join queued for a room process that stops
    # (mod_muc_room.erl:1504): B is never answered, about one room in ten on
    # the rig (2026-11-10; one join of ten took the retry's 4 s in a run
    # since). The client asks once more when a join goes
    # unanswered (since 1.2.8), so B is in every room all the same. The join
    # timeout is cut to 4 s here so the retry fits in the wait. Ten rooms.

    test muc-server-joins-int-join-behind-the-last-leave-is-answered \
        {A leaves the room it is alone in while B joins it: B is in every room, in ten, a join the server dropped asked again} \
        {*}$common -constraints $bothOpenfire -body {
            set b [twin devb]
            set answered {}
            set oldTimeout $::tacky_muc::JoinTimeoutMs
            set ::tacky_muc::JoinTimeoutMs 4000
            try {
            for {set i 0} {$i < 10} {incr i} {
                set room srvend[clock milliseconds]$i@conference.example.local
                [A] muc join -jid $room -nick romeo-a
                waitUntil {[[A] muc is_joined -jid $room]}
                [A] muc create_instant -jid $room
                settle 500
                set m [mark $b]
                [A] muc leave -jid $room
                $b muc join -jid $room -nick romeo-b
                lappend answered [within {[$b muc is_joined -jid $room]} 15000]
                catch {$b muc leave -jid $room}
                settle 300
            }
            } finally {
                set ::tacky_muc::JoinTimeoutMs $oldTimeout
            }
            set answered
        } -result {1 1 1 1 1 1 1 1 1 1}

    # --- Prosody's locked room ----------------------------------------------
    #
    # Prosody locks a room a join makes until its owner configures it
    # (muc_room_locking, on by default; 5 minutes) and refuses every other
    # join meanwhile item-not-found, even another device of the owner under
    # the owner's nick (lock.lib.lua:43). The rig's conference service has
    # locking off; lockedconf (with_prosody.sh) keeps Prosody's default.

    test muc-server-joins-int-prosody-locked-room-refuses-our-other-device \
        {Prosody: A makes a room on a locking service and does not configure it; B, under the same nick, is refused item-not-found until A does} \
        {*}$common -constraints $prosody -body {
            set room locked[clock milliseconds]@lockedconf.example.local
            [A] muc join -jid $room -nick romeo
            waitUntil {[[A] muc is_joined -jid $room]}
            set b [twin devb]
            set m [mark $b]
            set why [namespace current]::_why
            set $why ""
            $b muc join -jid $room -nick romeo \
                -onerror [list apply {{v e} { set $v $e }} $why]
            within {[llength [presFrom $b $m $room/romeo]]} 5000
            set first [lindex [briefs $b $m $room/romeo] end]
            set out [list $first [set $why] [$b bookmarks RoomState $room] [$b muc is_joined -jid $room]]
            set d [namespace current]::_inst
            set $d 0
            [A] muc create_instant -jid $room -command [list apply {{d args} { set $d 1 }} $d]
            wait_var $d 20000
            $b muc join -jid $room -nick romeo
            lappend out [within {[$b muc is_joined -jid $room]} 8000]
        } -result {error:item-not-found {Room does not exist} error 0 1}
}

cleanupTests
