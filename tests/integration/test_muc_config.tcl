# XEP-0045's owner configuration against a real room service: the form read
# and written back, a new name told to the occupants (status 104) and seen
# in the room's disco#info, a password room that refuses no password and a
# wrong one and takes the right one, a members-only room that refuses a
# stranger until the owner makes them a member, and a moderated room whose
# newcomer is a visitor until a voice request is granted. Unit tests read
# canned forms; here each form is the server's own, field by field.
#
# Three accounts no other suite uses (cfga, cfgb, cfgc; tests/servers/
# _lib.sh), a fresh room per test: cfga owns it, cfgb is in it, cfgc is the
# outsider who tries the door.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_config_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A cfga@example.local
    variable B cfgb@example.local
    variable C cfgc@example.local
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

    proc join {acc nick args} {
        variable ROOM
        awaitEvent muc <Joined> -acc $acc -jid $ROOM {
            [c $acc] muc join -jid $ROOM -nick $nick {*}$args
        }
    }

    # The join of $acc refused: the condition of its muc <Error>.
    proc refused {acc nick args} {
        variable ROOM
        set ev [awaitEvent muc <Error> -acc $acc -jid $ROOM {
            [c $acc] muc join -jid $ROOM -nick $nick {*}$args
        }]
        list [dict get $ev -error] [[c $acc] muc is_joined -jid $ROOM]
    }

    # The owner's form with $values applied, written back; "ok" or the text.
    proc configure {values} {
        variable A
        variable ROOM
        lassign [call [c $A] muc get_config -jid $ROOM] ok form
        if {$ok ne "ok"} { error "the configuration form was refused: $form" }
        lassign [call [c $A] muc set_config -jid $ROOM \
            -form [::tacky::forms::apply $form $values]] ok err
        expr {$ok eq "ok" ? "ok" : $err}
    }

    # One field's value in the owner's current form.
    proc fieldOf {var} {
        variable A
        variable ROOM
        lassign [call [c $A] muc get_config -jid $ROOM] ok form
        foreach f [dict get $form fields] {
            if {[dict get $f var] eq $var} { return [dict get $f value] }
        }
        return "<none>"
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
        set ROOM "cfg-[clock microseconds]@conference.$HOST"
        join $A owner
        lassign [call [c $A] muc create_instant -jid $ROOM] ok err
        if {$ok ne "ok"} { error "the room was not unlocked: $err" }
        join $B guest
    }

    proc cleanup {} {
        server_tacky_destroy
    }

    set common {
        -constraints withServer
        -setup { ::test::muc_config_int::setup }
        -cleanup { ::test::muc_config_int::cleanup }
    }

    test muc-config-int-a-written-form-reads-back \
        {what the owner writes into the configuration form is what the form says next time} \
        {*}$common \
        -body {
            set desc "About [clock microseconds]"
            list [configure [list muc#roomconfig_roomdesc $desc]] \
                [expr {[fieldOf muc#roomconfig_roomdesc] eq [list $desc]}]
        } -result {ok 1}

    # Not on MongooseIM (`notMongoose`): 6.10.0 tells the occupants
    # nothing of a new configuration, no status 104 (XEP-0045 §10.2.1).
    test muc-config-int-a-new-name-is-told \
        {a new name is told to an occupant as a configuration change (104), and the occupant's room info carries it} \
        {*}$common -constraints {withServer notMongoose} \
        -body {
            variable B
            variable ROOM
            set name "Renamed [clock microseconds]"
            set ev [awaitEvent muc <ConfigChanged> -acc $B -jid $ROOM {
                set r [configure [list muc#roomconfig_roomname $name]]
            }]
            waitUntil {[dict get [[c $B] muc room_info -jid $ROOM] name] eq $name}
            list $r [expr {104 in [dict get $ev -codes]}]
        } -result {ok 1}

    test muc-config-int-a-password-room-wants-the-password \
        {a password room refuses a join with no password and with a wrong one, and takes the right one} \
        {*}$common \
        -body {
            variable C
            set r [configure {muc#roomconfig_passwordprotectedroom 1 muc#roomconfig_roomsecret s3cret}]
            set none [refused $C outsider]
            set wrong [refused $C outsider -password nope]
            join $C outsider -password s3cret
            list $r $none $wrong [[c $C] muc is_joined -jid $::test::muc_config_int::ROOM]
        } -result {ok {not-authorized 0} {not-authorized 0} 1}

    test muc-config-int-members-only-keeps-a-stranger-out \
        {a members-only room refuses a stranger until the owner makes them a member, and the members list then names them} \
        {*}$common \
        -body {
            variable A
            variable C
            variable ROOM
            set r [configure {muc#roomconfig_membersonly 1}]
            set out [refused $C outsider]
            lassign [call [c $A] muc affiliation -jid $ROOM -target [jid bare $C] \
                -affiliation member] made
            join $C outsider
            lassign [call [c $A] muc get_list -jid $ROOM -what members] ok items
            list $r $out $made [[c $C] muc is_joined -jid $ROOM] \
                [expr {[jid bare $C] in [lmap i $items { jid bare [dict get $i jid] }]}]
        } -result {ok {registration-required 0} ok 1 1}

    # Not on Openfire (`notOpenfire`): 5.1.2 answers a visitor's voice
    # request (XEP-0045 §8.6, the muc#request form exactly as §7.13's
    # example has it) with bad-request, "Unable to process message".
    test muc-config-int-a-moderated-room-hears-a-voice-request \
        {in a moderated room a newcomer is a visitor; its voice request reaches the owner, whose yes gives it voice} \
        {*}$common -constraints {withServer notOpenfire} \
        -body {
            variable A
            variable C
            variable ROOM
            # ejabberd gives a newcomer voice even in a moderated room
            # unless members_by_default (its own field, no muc#roomconfig_
            # name; Prosody's form has none and apply leaves it out) is off.
            set r [configure {muc#roomconfig_moderatedroom 1 members_by_default 0}]
            join $C outsider
            waitUntil {[[c $C] muc my_role -jid $ROOM] ne ""}
            set role [[c $C] muc my_role -jid $ROOM]
            set ev [awaitEvent muc <VoiceRequest> -acc $A -jid $ROOM {
                [c $C] muc request_voice -jid $ROOM
            }]
            [c $A] muc answer_voice_request -jid $ROOM -nick [dict get $ev -nick] \
                -requester [dict get $ev -from] -allow 1
            waitUntil {[[c $C] muc has_voice -jid $ROOM]}
            list $r $role [dict get $ev -nick] [[c $C] muc my_role -jid $ROOM]
        } -result {ok visitor outsider participant}
}
