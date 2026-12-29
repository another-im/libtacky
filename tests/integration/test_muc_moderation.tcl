# XEP-0045's moderation against a real room service: the subject, roles
# (voice taken and given back, a moderator made), affiliations (a ban that
# puts out and keeps out until lifted, an admin on the room's list), a nick
# change told to everyone and a taken nick refused, and the owner's
# destruction of the room. Unit tests read canned stanzas for each; here the
# room is Prosody's or ejabberd's own, which decides what is told and how.
#
# Three accounts no other suite uses (modera, moderb, moderc; tests/servers/
# _lib.sh), and a fresh room per test, so no affiliation of an earlier test
# or run lingers. modera makes the room and owns it; moderb and moderc join.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_moderation_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A modera@example.local
    variable B moderb@example.local
    variable C moderc@example.local
    variable ROOM ""
    variable Seq 0

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 15000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    # Arm a listener, run $script, and answer the event's arguments.
    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set spec [lrange $args 0 end-1]
        set var [namespace current]::_ev[incr [namespace current]::Seq]
        set $var ""
        set tag [tacky listen {*}$spec [list apply {{var a} {
            if {[set $var] eq ""} { set $var $a }
        }} $var]]
        try {
            uplevel 1 $script
            wait_var $var $TIMEOUT
        } on error {msg} {
            error "no [lrange $spec 0 1] for [lrange $spec 2 end]: $msg"
        } finally {
            tacky unlisten $tag
        }
        return [set $var]
    }

    # A call's answer: {ok RESULT} or {error TEXT}.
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

    proc join {acc nick} {
        variable ROOM
        awaitEvent muc <Joined> -acc $acc -jid $ROOM {
            [c $acc] muc join -jid $ROOM -nick $nick
        }
    }

    # The bare JIDs on one of the room's lists, as $acc reads it.
    proc listed {acc what} {
        variable ROOM
        lassign [call [c $acc] muc get_list -jid $ROOM -what $what] ok items
        if {$ok ne "ok"} { error "the $what list was refused: $items" }
        lsort [lmap i $items { jid bare [dict get $i jid] }]
    }

    proc setup {} {
        variable HOST
        variable A
        variable B
        variable C
        variable ROOM
        server_tacky
        foreach acc [list $A $B $C] {
            set user [jid username $acc]
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
            tacky account enable -acc $acc
        }
        wait_events [lmap acc [list $A $B $C] { list message <CatchupDone> -acc $acc -jid "" }] 30000
        set ROOM "moder-[clock microseconds]@conference.$HOST"
        join $A alice
        lassign [call [c $A] muc create_instant -jid $ROOM] ok err
        if {$ok ne "ok"} { error "the room was not unlocked: $err" }
        join $B bob
        join $C carol
    }

    proc cleanup {} {
        server_tacky_destroy
    }

    set common {
        -constraints withServer
        -setup { ::test::muc_moderation_int::setup }
        -cleanup { ::test::muc_moderation_int::cleanup }
    }

    test muc-moderation-int-subject-is-told-and-kept \
        {the owner's subject reaches an occupant with the setter's nick, and a later joiner is told it on entry} \
        {*}$common \
        -body {
            variable A
            variable B
            variable C
            variable ROOM
            set subject "Moderation [clock microseconds]"
            set ev [awaitEvent muc <Subject> -acc $B -jid $ROOM {
                [c $A] muc subject -jid $ROOM -body $subject
            }]
            # moderc leaves and comes back: the room tells the subject to
            # every arrival, after its history.
            [c $C] muc leave -jid $ROOM
            waitUntil {![[c $C] muc is_joined -jid $ROOM]}
            set again [awaitEvent muc <Subject> -acc $C -jid $ROOM {
                [c $C] muc join -jid $ROOM -nick carol
            }]
            list [dict get $ev -nick] [expr {[dict get $ev -subject] eq $subject}] \
                [expr {[[c $B] muc get_subject -jid $ROOM] eq $subject}] \
                [expr {[dict get $again -subject] eq $subject}]
        } -result {alice 1 1 1}

    test muc-moderation-int-a-refused-subject-is-told \
        {moderb has no voice in a moderated room and sets its subject: the room refuses, told as SubjectFailed with a condition; the subject stands} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            lassign [call [c $A] muc get_config -jid $ROOM] ok form
            call [c $A] muc set_config -jid $ROOM \
                -form [::tacky::forms::apply $form {muc#roomconfig_moderatedroom 1}]
            set subject "Moderation [clock microseconds]"
            awaitEvent muc <Subject> -acc $B -jid $ROOM { [c $A] muc subject -jid $ROOM -body $subject }
            lassign [call [c $A] muc role -jid $ROOM -nick bob -role visitor] r1
            waitUntil {[[c $B] muc my_role -jid $ROOM] eq "visitor"}
            set ev [awaitEvent muc <SubjectFailed> -acc $B -jid $ROOM {
                [c $B] muc subject -jid $ROOM -body "not mine to say"
            }]
            puts "# refused subject: [dict get $ev -error] '[dict get $ev -text]'"
            list $r1 [expr {[dict get $ev -error] in {forbidden not-allowed not-authorized}}] \
                [expr {[[c $B] muc get_subject -jid $ROOM] eq $subject}]
        } -result {ok 1 1}

    # Refused after it was sent: the others have the message still.
    test muc-moderation-int-a-retraction-without-voice-is-undone \
        {moderb writes a line, loses its voice and retracts the line: the room refuses, the row says again what it said, told as EditRefused with the room's condition; with voice back it goes} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            # A visitor is only kept from speaking where the room is moderated,
            # which a new room of Openfire's is not.
            lassign [call [c $A] muc get_config -jid $ROOM] ok form
            call [c $A] muc set_config -jid $ROOM \
                -form [::tacky::forms::apply $form {muc#roomconfig_moderatedroom 1}]
            set chat $ROOM?join
            set body "said with voice [clock microseconds]"
            set find [list apply {{acc chat body} {
                foreach r [[c $acc] message messagestore rows $chat] { if {[dict get $r body] eq $body} { return $r } }
            } ::test::muc_moderation_int}]
            tacky message send -acc $B -chat $chat -body $body
            waitUntil {[{*}$find $A $chat $body] ne "" && [{*}$find $B $chat $body] ne ""
                && [dict get [{*}$find $B $chat $body] server_id] ne ""}
            set id [dict get [{*}$find $B $chat $body] id]
            lassign [call [c $A] muc role -jid $ROOM -nick bob -role visitor] r1
            waitUntil {[[c $B] muc my_role -jid $ROOM] eq "visitor"}
            set ev [awaitEvent message <EditRefused> -acc $B -jid $chat {
                tacky message retract -acc $B -chat $chat -id $id
            }]
            set out [list $r1 [dict get $ev -change] [dict get $ev -condition] [expr {[dict get $ev -id] eq $id}] \
                [expr {[{*}$find $B $chat $body] ne ""}] [expr {[{*}$find $A $chat $body] ne ""}]]
            call [c $A] muc role -jid $ROOM -nick bob -role participant
            waitUntil {[[c $B] muc my_role -jid $ROOM] eq "participant"}
            awaitEvent message <Retracted> -acc $A -jid $chat {
                tacky message retract -acc $B -chat $chat -id $id
            }
            lappend out [expr {[{*}$find $B $chat $body] eq ""}]
        } -result {ok retract forbidden 1 1 1 1}

    test muc-moderation-int-voice-is-taken-and-given-back \
        {a moderator makes an occupant a visitor and a participant again, and the occupant's own role follows} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            set before [[c $B] muc has_voice -jid $ROOM]
            lassign [call [c $A] muc role -jid $ROOM -nick bob -role visitor -reason quiet] r1
            waitUntil {[[c $B] muc my_role -jid $ROOM] eq "visitor"}
            set muted [[c $B] muc has_voice -jid $ROOM]
            lassign [call [c $A] muc role -jid $ROOM -nick bob -role participant] r2
            waitUntil {[[c $B] muc my_role -jid $ROOM] eq "participant"}
            list $before $r1 $muted $r2 [[c $B] muc has_voice -jid $ROOM] \
                [dict get [[c $A] muc occupant -jid $ROOM -nick bob] role]
        } -result {1 ok 0 ok 1 participant}

    test muc-moderation-int-a-moderator-is-made \
        {the owner makes an occupant a moderator, which that occupant and the others see} \
        {*}$common \
        -body {
            variable A
            variable B
            variable C
            variable ROOM
            lassign [call [c $A] muc role -jid $ROOM -nick bob -role moderator] r
            waitUntil {[[c $B] muc my_role -jid $ROOM] eq "moderator"}
            waitUntil {[dict getdef [[c $C] muc occupant -jid $ROOM -nick bob] role ""] eq "moderator"}
            list $r [[c $B] muc my_role -jid $ROOM]
        } -result {ok moderator}

    test muc-moderation-int-a-participant-may-not-kick \
        {a kick asked by a mere participant is refused with a reason, and its target stays in} \
        {*}$common \
        -body {
            variable B
            variable C
            variable ROOM
            lassign [call [c $B] muc kick -jid $ROOM -nick carol] ok text
            # A round trip with the room, so a kick that did go through
            # would have put moderc out by now.
            call [c $C] muc get_config -jid $ROOM
            list $ok [expr {$text ne ""}] [[c $C] muc is_joined -jid $ROOM]
        } -result {error 1 1}

    test muc-moderation-int-a-ban-puts-out-and-keeps-out \
        {an outcast is put out with the reason, listed among the outcasts, refused at the door, and let in once the ban is lifted} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            set ev [awaitEvent muc <Banned> -acc $B -jid $ROOM {
                [c $A] muc affiliation -jid $ROOM -target [jid bare $B] \
                    -affiliation outcast -reason "spam"
            }]
            waitUntil {![[c $B] muc is_joined -jid $ROOM]}
            set outcasts [listed $A outcasts]
            set refused [awaitEvent muc <Error> -acc $B -jid $ROOM {
                [c $B] muc join -jid $ROOM -nick bob
            }]
            lassign [call [c $A] muc affiliation -jid $ROOM -target [jid bare $B] \
                -affiliation none] lifted
            join $B bob
            list [dict get $ev -nick] [dict get $ev -reason] \
                [expr {[jid bare $B] in $outcasts}] [dict get $refused -error] \
                $lifted [[c $B] muc is_joined -jid $ROOM] [expr {[jid bare $B] in [listed $A outcasts]}]
        } -result {bob spam 1 forbidden ok 1 0}

    # Interop vm/batch-2: a host handed the occupant's full real JID, as its
    # presence shows it; Prosody refuses one (jid-malformed, "Bare JID
    # expected"), so the ban silently did not happen. Sent bare since 1.2.6.
    test muc-moderation-int-a-ban-by-a-full-jid \
        {a ban asked by the occupant's full real JID goes through, as by the bare one} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            set ev [awaitEvent muc <Banned> -acc $B -jid $ROOM {
                [c $A] muc affiliation -jid $ROOM -target [jid bare $B]/interop \
                    -affiliation outcast -reason "spam"
            }]
            set outcasts [listed $A outcasts]
            lassign [call [c $A] muc affiliation -jid $ROOM -target [jid bare $B]/interop \
                -affiliation none] lifted
            list [dict get $ev -nick] [expr {[jid bare $B] in $outcasts}] $lifted \
                [expr {[jid bare $B] in [listed $A outcasts]}]
        } -result {bob 1 ok 0}

    test muc-moderation-int-an-admin-is-listed \
        {the owner makes an occupant an admin: the admin list names them, and their own affiliation says so} \
        {*}$common \
        -body {
            variable A
            variable C
            variable ROOM
            lassign [call [c $A] muc affiliation -jid $ROOM -target [jid bare $C] -affiliation admin] r
            waitUntil {[[c $C] muc my_affiliation -jid $ROOM] eq "admin"}
            list $r [expr {[jid bare $C] in [listed $A admins]}] \
                [expr {[jid bare $A] in [listed $A owners]}] \
                [[c $C] muc my_affiliation -jid $ROOM]
        } -result {ok 1 1 admin}

    test muc-moderation-int-a-nick-change-is-told \
        {an occupant's new nick is told to that occupant as its own and to the others as theirs} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            set seen [expect_events [list \
                [list muc <NickChanged> -acc $A -jid $ROOM -oldNick bob] \
                [list muc <NickChanged> -acc $B -jid $ROOM -oldNick bob]]]
            set mine [awaitEvent muc <NickChanged> -acc $B -jid $ROOM {
                [c $B] muc nick -jid $ROOM -nick robert
            }]
            wait_expected $seen
            waitUntil {[[c $A] muc occupant -jid $ROOM -nick robert] ne ""}
            list [dict get $mine -newNick] [dict get $mine -self] \
                [[c $B] muc my_nick -jid $ROOM] \
                [[c $A] muc occupant -jid $ROOM -nick bob] \
                [[c $B] muc is_joined -jid $ROOM]
        } -result {robert 1 robert {} 1}

    test muc-moderation-int-a-taken-nick-is-refused \
        {a nick another occupant holds is refused as a conflict, and the occupant keeps its own and stays in} \
        {*}$common \
        -body {
            variable B
            variable ROOM
            set ev [awaitEvent muc <Error> -acc $B -jid $ROOM {
                [c $B] muc nick -jid $ROOM -nick alice
            }]
            list [dict get $ev -error] [[c $B] muc my_nick -jid $ROOM] \
                [[c $B] muc is_joined -jid $ROOM]
        } -result {conflict bob 1}

    test muc-moderation-int-destroy-is-told \
        {the owner destroys the room: an occupant is told the reason and the room named instead, and is out} \
        {*}$common \
        -body {
            variable A
            variable B
            variable HOST
            variable ROOM
            set alt "moder-elsewhere@conference.$HOST"
            set ev [awaitEvent muc <Destroyed> -acc $B -jid $ROOM {
                [c $A] muc destroy_room -jid $ROOM -altRoom $alt -reason "moving"
            }]
            waitUntil {![[c $A] muc is_joined -jid $ROOM]}
            list [dict get $ev -reason] [dict get $ev -altRoom] \
                [[c $B] muc is_joined -jid $ROOM] [[c $A] muc is_joined -jid $ROOM]
        } -result [list moving moder-elsewhere@conference.example.local 0 0]
}
