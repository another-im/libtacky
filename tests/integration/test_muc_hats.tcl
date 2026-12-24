# XEP-0317 Hats against a real server (muc.tcl, hats.tcl): the room's owner
# makes a hat, lists it, puts it on a member, sees it on her presence, takes
# it off and destroys it. ejabberd 26.09's mod_muc has the commands
# (enable_hats, on by default); Prosody 13 puts hats in presence but runs no
# XEP-0317 commands (its community modules set hats by the host admin's own
# commands), so the suite is ejabberd's; Openfire 5.1.2 has no XEP-0317
# either (`notOpenfire`). MongooseIM 6.10.0's mod_muc runs no XEP-0317
# commands either: the first case is notMongoose, the refusal case passes
# there only because any error does.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_hats_int {

    variable HOST "example.local"
    variable TIMEOUT 10000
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
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
            {message <CatchupDone> -acc juliet@example.local -jid ""}
        }
    }

    proc cleanup {} { catch {tacky destroy} }

    proc awaitJoined {acc room nick} {
        variable TIMEOUT
        set var [namespace current]::_j[incr [namespace current]::_n]
        set $var ""
        set tag [tacky listen muc <Joined> -acc $acc -jid $room \
            [list apply {{v a} { set $v 1 }} $var]]
        [tacky client $acc] muc join -jid $room -nick $nick
        try { wait_var $var $TIMEOUT } finally { tacky unlisten $tag }
    }

    # A fresh room romeo owns, unlocked.
    proc freshRoom {} {
        variable ROMEO
        set room "hats-[clock microseconds]@conference.example.local"
        awaitJoined $ROMEO $room romeo
        wait_call [tacky client $ROMEO] muc create_instant -jid $room
        return $room
    }

    # Juliet's hats as romeo sees her in $room, once they say $want (or
    # the last word after a while).
    proc julietsHats {room want} {
        variable ROMEO
        for {set i 0} {$i < 50} {incr i} {
            set o [[tacky client $ROMEO] muc occupant -jid $room -nick juliet]
            set h [lmap x [dict getdef $o hats {}] {dict get $x uri}]
            if {$h eq $want} break
            after 100
            update
        }
        return $h
    }

    set common {
        -constraints {withServer notProsody notOpenfire}
        -setup { ::test::muc_hats_int::setup }
        -cleanup { ::test::muc_hats_int::cleanup }
    }

    test muc-hats-int-a-hat-is-made-worn-and-taken-off \
        {romeo makes a hat, lists it, puts it on juliet, sees it on her presence, then takes it off and destroys it} \
        {*}$common -constraints {withServer notProsody notOpenfire notMongoose} -body {
            variable ROMEO
            variable JULIET
            set c [tacky client $ROMEO]
            set room [freshRoom]
            set uri http://example.local/hats#host
            wait_call $c muc create_hat -jid $room -uri $uri -title Host -hue 120
            set listed [lmap h [wait_call $c muc hats -jid $room] {
                list [dict get $h uri] [dict get $h title] [expr {[dict getdef $h hue ""] ne ""}]
            }]
            wait_call [tacky client $ROMEO] muc affiliation -jid $room \
                -target $JULIET -affiliation member
            awaitJoined $JULIET $room juliet
            wait_call $c muc assign_hat -jid $room -user $JULIET -uri $uri
            set worn [julietsHats $room [list $uri]]
            set assigned [lmap h [wait_call $c muc assigned_hats -jid $room] {
                list [jid bare [dict get $h jid]] [dict get $h uri]
            }]
            wait_call $c muc unassign_hat -jid $room -user $JULIET -uri $uri
            set off [julietsHats $room {}]
            wait_call $c muc destroy_hat -jid $room -uri $uri
            set after [wait_call $c muc hats -jid $room]
            set info [wait_call $c muc room_info -jid $room]
            list $listed $worn $assigned $off $after \
                [expr {"urn:xmpp:hats:0" in [dict get $info features]}]
        } -result [list {{http://example.local/hats#host Host 1}} \
            http://example.local/hats#host \
            {{juliet@example.local http://example.local/hats#host}} {} {} 1]

    # Juliet's hats as romeo sees them in $room, {uri title hue} each,
    # once they say $want (or the last word after a while).
    proc julietsHatsFull {room want} {
        variable ROMEO
        for {set i 0} {$i < 50} {incr i} {
            set o [[tacky client $ROMEO] muc occupant -jid $room -nick juliet]
            set h [lmap x [dict getdef $o hats {}] {
                list [dict get $x uri] [dict get $x title] [dict getdef $x hue ""]
            }]
            if {$h eq $want} break
            after 100
            update
        }
        return $h
    }

    test muc-hats-int-the-hue-is-worn-changed-and-a-last-hat-destroyed \
        {the hue reaches the wearer's presence; a hat made again under its URI shows its new title and hue on her; destroyed while it is her only hat, she wears nothing here (ejabberd 26.09 sends no presence for her)} \
        {*}$common -constraints {withServer notProsody notOpenfire notMongoose} -body {
            variable ROMEO
            variable JULIET
            set c [tacky client $ROMEO]
            set room [freshRoom]
            set uri http://example.local/hats#chair
            wait_call $c muc create_hat -jid $room -uri $uri -title Host -hue 120
            wait_call $c muc affiliation -jid $room -target $JULIET -affiliation member
            awaitJoined $JULIET $room juliet
            wait_call $c muc assign_hat -jid $room -user $JULIET -uri $uri
            set worn [julietsHatsFull $room [list [list $uri Host 120]]]
            wait_call $c muc create_hat -jid $room -uri $uri -title Chair -hue 245.5
            set changed [julietsHatsFull $room [list [list $uri Chair 245.5]]]
            set listed [lmap h [wait_call $c muc hats -jid $room] {
                list [dict get $h title] [dict getdef $h hue ""]
            }]
            wait_call $c muc destroy_hat -jid $room -uri $uri
            set gone [julietsHatsFull $room {}]
            set info [wait_call $c muc room_info -jid $room]
            list $worn $changed $listed $gone [dict get $info hats] \
                [expr {[dict get $info hats_hash] ne ""}]
        } -result [list [list {http://example.local/hats#chair Host 120}] \
            [list {http://example.local/hats#chair Chair 245.5}] {{Chair 245.5}} {} 1 1]

    test muc-hats-int-a-member-may-not-make-hats \
        {juliet, a mere member, is refused the create command in words} \
        {*}$common -body {
            variable JULIET
            set room [freshRoom]
            awaitJoined $JULIET $room juliet
            set msg [wait_call_error [tacky client $JULIET] muc create_hat -jid $room \
                -uri http://example.local/hats#x -title X]
            expr {$msg ne ""}
        } -result 1
}
