# XEP-0503 Server-side Spaces against a real pubsub service (spaces.tcl):
# romeo makes a space on pubsub.example.local, puts a room in it, juliet
# joins it and sees the room, then leaves; romeo takes the room out and
# deletes the space. ejabberd 26.09's mod_pubsub (the flat plugin) takes the
# space's node configuration, and so does Prosody 13's mod_pubsub on the
# Prosody rig's pubsub.example.local. There the first case is not run:
# Prosody's util/pubsub service:delete leaves the deleted node in its
# subscriptions index, and the next <subscriptions/> of a subscriber
# raises in flatten_subscriptions ("attempt to index a nil value") and is
# never answered, so the case's spaces list after the delete waits out
# its timeout (13.0, and trunk as of 2026-11-07, unchanged). MongooseIM
# 6.10.0's mod_pubsub_old answers a node's disco#info without its
# pubsub#meta-data form (XEP-0060 5.4), so no one can tell its node is a
# space (pubsub#type) and the list is empty: the first case is
# notMongoose; the stranger's refusal holds there too.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::spaces_int {
    variable HOST "example.local"
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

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

    proc spaceOf {acc jid} {
        foreach s [wait_call tacky spaces list -acc $acc] {
            if {[dict get $s jid] eq $jid} { return $s }
        }
        return ""
    }

    set common {
        -constraints {withServer}
        -setup { ::test::spaces_int::setup }
        -cleanup { ::test::spaces_int::cleanup }
    }

    test spaces-int-a-space-is-made-joined-and-deleted \
        {romeo creates a space and adds a room; juliet joins, sees its name and room, leaves; romeo removes the room and deletes the space} \
        {*}$common -constraints {withServer notProsody notMongoose} -body {
            variable ROMEO
            variable JULIET
            set name "Space [clock microseconds]"
            set jid [wait_call tacky spaces create -acc $ROMEO -name $name]
            set room "lobby-[clock microseconds]@conference.example.local"
            wait_call tacky spaces add_room -acc $ROMEO -jid $jid -room $room -name Lobby
            set mine [spaceOf $ROMEO $jid]
            set state [wait_call tacky spaces join -acc $JULIET -jid $jid]
            set hers [spaceOf $JULIET $jid]
            wait_call tacky spaces leave -acc $JULIET -jid $jid
            set gone [spaceOf $JULIET $jid]
            wait_call tacky spaces remove_room -acc $ROMEO -jid $jid -room $room
            set empty [dict get [spaceOf $ROMEO $jid] rooms]
            wait_call tacky spaces delete -acc $ROMEO -jid $jid
            list [jid bare $jid] [expr {[dict get $mine name] eq $name}] \
                [expr {[dict get $mine rooms] eq [list $room]}] $state \
                [expr {[dict get $hers name] eq $name}] [expr {[dict get $hers rooms] eq [list $room]}] \
                $gone $empty [spaceOf $ROMEO $jid]
        } -result {pubsub.example.local 1 1 subscribed 1 1 {} {} {}}

    # Since 1.3.0: juliet's kept spaces follow the node's notifications.
    # Not on Prosody (the delete at the end leaves its subscriptions index
    # broken for later suites, above) nor MongooseIM (no meta-data form).
    test spaces-int-a-notification-reaches-a-member \
        {juliet, in romeo's space, is told of the room romeo adds by the node's notification (<Changed>), her next list has it, and browse of the service finds the space} \
        {*}$common -constraints {withServer notProsody notMongoose} -body {
            variable ROMEO
            variable JULIET
            set name "Told [clock microseconds]"
            set jid [wait_call tacky spaces create -acc $ROMEO -name $name]
            wait_call tacky spaces join -acc $JULIET -jid $jid
            set before [dict get [spaceOf $JULIET $jid] rooms]
            set room "hall-[clock microseconds]@conference.example.local"
            set seen [expect_events [list [list spaces <Changed> -acc $JULIET]]]
            wait_call tacky spaces add_room -acc $ROMEO -jid $jid -room $room
            wait_expected $seen
            set after [dict get [spaceOf $JULIET $jid] rooms]
            set found 0
            foreach s [wait_call tacky spaces browse -acc $JULIET -jid pubsub.example.local] {
                if {[dict get $s jid] eq $jid && [dict get $s name] eq $name} { set found 1 }
            }
            wait_call tacky spaces delete -acc $ROMEO -jid $jid
            list $before [expr {$after eq [list $room]}] $found
        } -result {{} 1 1}

    test spaces-int-a-stranger-may-not-add-rooms \
        {juliet, who joined romeo's space, is refused publishing a room to it in words} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set jid [wait_call tacky spaces create -acc $ROMEO -name "Closed [clock microseconds]"]
            wait_call tacky spaces join -acc $JULIET -jid $jid
            set msg [wait_call_error tacky spaces add_room -acc $JULIET -jid $jid \
                -room nope@conference.example.local]
            wait_call tacky spaces delete -acc $ROMEO -jid $jid
            expr {$msg ne ""}
        } -result 1
}
