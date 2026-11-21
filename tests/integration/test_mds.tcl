# XEP-0490 Message Displayed Synchronization against a real server, between
# XMPP clients of one account: romeo's device A (the `tacky` account),
# device B (a second libtacky client of romeo beside it, with a store of
# its own) and a foreign client of romeo that speaks the node exactly as
# Conversations does (a third session writing raw stanzas, from
# Conversations' MessageDisplayedSynchronizationManager and
# NodeConfiguration.WHITELIST_MAX_ITEMS: item id the chat's bare JID, the
# stanza-id by our bare JID in a 1:1 chat and by the room in a room,
# publish-options persist_items, access_model whitelist,
# send_last_published_item never, max_items max, notify_delete and
# notify_retract; on precondition-not-met the node configured to those and
# the item published again). juliet writes to romeo, 1:1 and in a room.
#
# Both ways: what A reads, B and the foreign client see (B's read point,
# the foreign client's fetch of the node, whose node stays whitelist); what
# the foreign client publishes moves A's and B's read points.
#
# The room cases need a room that stamps stanza-ids (its archive): the
# ejabberd rig's rooms have mam on, the Prosody rig's mod_muc_mam.
# MongooseIM 6.10.0's mod_pubsub_old answers precondition-not-met to every
# publish-options on an existing node, even one just configured to exactly
# those options, so the foreign client's publish never lands there
# (notMongoose; libtacky itself publishes bare after configuring the node,
# pubsub.tcl).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mds_int {

    variable HOST example.local
    variable TIMEOUT 20000
    variable ROMEO romeo@example.local
    variable JULIET juliet@example.local
    variable ROOM mdstest@conference.example.local
    variable NS urn:xmpp:mds:displayed:0
    variable B ""
    variable F ""
    variable Seq 0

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

    # Another session of romeo outside tacky's account table.
    proc twin {name resource} {
        variable HOST
        set c [tacky_client [namespace current]::$name -username romeo \
            -password romeopass -host $HOST -resource $resource -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable B
        variable F
        variable TIMEOUT
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events [list \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]] $TIMEOUT
        # The 1:1 in the clear, as the suite reads its bodies: an earlier
        # suite on the same server may have left romeo with OMEMO devices,
        # and juliet's message would then be keyed only for those she
        # knows, not for B's and F's, whose device lists can reach her a
        # second or more after they published them (seen on MongooseIM:
        # both rows "not encrypted for this device", say never done).
        [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
        [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
        set B [twin devb devb]
        set F [twin foreign conversations]
        # Their own catch-up walks, so what comes next is live.
        settle 1500
    }

    proc cleanup {} {
        variable B
        variable F
        foreach c [list $B $F] {
            if {$c ne ""} { catch {$c destroy} }
        }
        set B ""
        set F ""
        server_tacky_destroy
    }

    # The row of client $c in $chat whose body is $body, or "".
    proc row {c chat body} {
        foreach m [dict get [$c message messagestore get latest $chat] messages] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }

    # juliet writes $body to $chat (romeo's bare JID or the room); answers
    # once A, B and the foreign client all hold it with a stanza-id.
    proc say {chat body} {
        variable ROMEO
        variable JULIET
        variable ROOM
        variable B
        variable F
        if {$chat eq $ROMEO} {
            set mine $JULIET
            [tacky client $JULIET] message send -chat $ROMEO -body $body
        } else {
            set mine $ROOM?join
            [tacky client $JULIET] message send -chat $ROOM?join -body $body
        }
        foreach c [list [tacky client $ROMEO] $B $F] {
            waitUntil {[set r [row $c $mine $body]] ne "" && [dict get $r server_id] ne ""}
        }
    }

    proc ownRead {c chat} {
        dict get [$c message own_read -chat $chat] timestamp
    }

    # A synchronous iq of client $c: {type stanza}.
    proc iq {c type payload} {
        variable TIMEOUT
        set v [namespace current]::_iq[incr [namespace current]::Seq]
        set $v ""
        $c iq request -type $type -payload $payload \
            -command [list apply {{v s} { set $v $s }} $v]
        wait_var $v $TIMEOUT
        set s [set $v]
        list [xsearch $s -get @type] $s
    }

    # Conversations' NodeConfiguration.WHITELIST_MAX_ITEMS.
    variable CONV_OPTIONS {
        pubsub#persist_items true
        pubsub#access_model whitelist
        pubsub#send_last_published_item never
        pubsub#max_items max
        pubsub#notify_delete true
        pubsub#notify_retract true
    }

    proc form {type formType fields} {
        j x -ns jabber:x:data -type $type {
            j field -var FORM_TYPE -type hidden { j value -body $formType }
            foreach {var value} $fields {
                j field -var $var { j value -body $value }
            }
        }
    }

    # The foreign client flags $item displayed up to $sid by $by, as
    # Conversations' PubSubManager.publish does: with its options, and on
    # precondition-not-met the node reconfigured and the item published
    # once more. Answers the last publish's type.
    proc foreignPublish {item by sid} {
        variable F
        variable NS
        variable CONV_OPTIONS
        set publish [j pubsub -ns http://jabber.org/protocol/pubsub {
            j publish -node $NS {
                j item -id $item {
                    j displayed -ns $NS {
                        j stanza-id -ns urn:xmpp:sid:0 -by $by -id $sid
                    }
                }
            }
            j publish-options {
                j #as-is [form submit http://jabber.org/protocol/pubsub#publish-options $CONV_OPTIONS]
            }
        }]
        lassign [iq $F set $publish] type s
        if {$type eq "error" && [llength [xsearch $s error precondition-not-met \
                -ns http://jabber.org/protocol/pubsub#errors]]} {
            lassign [iq $F set [j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                j configure -node $NS {
                    j #as-is [form submit http://jabber.org/protocol/pubsub#node_config $CONV_OPTIONS]
                }
            }]] ctype
            if {$ctype ne "result"} { return "configure-$ctype" }
            lassign [iq $F set $publish] type s
        }
        return $type
    }

    # The foreign client's fetch of the node, as at its bind: item id ->
    # {by id}.
    proc foreignItems {} {
        variable F
        variable NS
        lassign [iq $F get [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $NS
        }]] type s
        set out {}
        if {$type ne "result"} { return $out }
        foreach it [xsearch $s pubsub items item] {
            set sid [lindex [xsearch $it displayed -ns $NS stanza-id -ns urn:xmpp:sid:0] 0]
            if {$sid eq ""} continue
            dict set out [xsearch $it -get @id] \
                [list [xsearch $sid -get @by] [xsearch $sid -get @id]]
        }
        return $out
    }

    # The node's access model, as its owner reads the configuration.
    proc accessModel {} {
        variable F
        variable NS
        lassign [iq $F get [j pubsub -ns http://jabber.org/protocol/pubsub#owner {
            j configure -node $NS
        }]] type s
        set model ""
        foreach f [xsearch $s pubsub configure x field] {
            if {[xsearch $f -get @var] eq "pubsub#access_model"} {
                set model [xsearch $f value -get body]
            }
        }
        return $model
    }

    # A reads $chat up to the row $body: what the app does for a chat on
    # screen (chats view) or read from a menu.
    proc readOnA {chat body} {
        variable ROMEO
        set r [row [tacky client $ROMEO] $chat $body]
        tacky message mark_own_read -acc $ROMEO -chat $chat -id [row_id $ROMEO $chat [dict get $r timestamp]]
        tacky message mark_displayed -acc $ROMEO -chat $chat -id [row_id $ROMEO $chat [dict get $r timestamp]]
        return $r
    }

    proc joinRoom {} {
        variable ROMEO
        variable JULIET
        variable ROOM
        variable B
        variable F
        variable TIMEOUT
        set v [namespace current]::_joined
        set $v 0
        set t [tacky listen muc <Joined> -acc $JULIET -jid $ROOM [list apply {{v ev} { set $v 1 }} $v]]
        [tacky client $JULIET] muc join -jid $ROOM -nick juliet
        wait_var $v $TIMEOUT
        tacky unlisten $t
        set d [namespace current]::_inst
        set $d 0
        [tacky client $JULIET] muc create_instant -jid $ROOM \
            -command [list apply {{d args} { set $d 1 }} $d]
        wait_var $d $TIMEOUT
        foreach c [list [tacky client $ROMEO] $B $F] {
            $c muc join -jid $ROOM -nick romeo
            waitUntil {[$c muc is_joined -jid $ROOM]}
        }
        settle 1000
    }

    set common {
        -setup { ::test::mds_int::setup }
        -cleanup { ::test::mds_int::cleanup }
    }

    # == 1:1 ===================================================================

    # Not on Openfire: a 1:1 message comes with no <stanza-id/> by our
    # account (Openfire stamps a room's messages only), so no row has the
    # id the node's item names.
    test mds-int-chat-read-on-a-reaches-b-and-a-foreign-client \
        {what A reads in a 1:1 chat moves B's read point, and a Conversations-like client fetching the node finds the chat's bare JID, our bare JID as `by` and the archive's stanza-id of that message, in a whitelist node} \
        {*}$common -constraints {withServer notOpenfire} -body {
            variable ROMEO
            variable JULIET
            variable B
            set tag [clock milliseconds]
            say $ROMEO "one $tag"
            say $ROMEO "two $tag"
            set r [readOnA $JULIET "one $tag"]
            set rb [row $B $JULIET "one $tag"]
            waitUntil {[ownRead $B $JULIET] == [dict get $rb timestamp]}
            set items [foreignItems]
            list [expr {[ownRead $B $JULIET] == [dict get $rb timestamp]}] \
                [$B message messagestore unreadCount $JULIET] \
                [expr {[dict exists $items $JULIET] ? [lindex [dict get $items $JULIET] 0] : "none"}] \
                [expr {[dict exists $items $JULIET] && [lindex [dict get $items $JULIET] 1] eq [dict get $r server_id]}] \
                [accessModel]
        } -result [list 1 1 romeo@example.local 1 whitelist]

    # Not on Openfire: as above.
    test mds-int-chat-read-on-a-foreign-client-moves-a-and-b \
        {a Conversations-like client flagging a 1:1 chat (its options, the node reconfigured on precondition-not-met) moves A's and B's read points, and A's own next publish is still taken} \
        {*}$common -constraints {withServer notOpenfire notMongoose} -body {
            variable ROMEO
            variable JULIET
            variable B
            variable F
            set tag [clock milliseconds]
            say $ROMEO "three $tag"
            say $ROMEO "four $tag"
            say $ROMEO "five $tag"
            # Our options first, so the foreign client meets a node
            # configured by us.
            readOnA $JULIET "three $tag"
            settle 500
            set rf [row $F $JULIET "four $tag"]
            set pub [foreignPublish $JULIET $ROMEO [dict get $rf server_id]]
            set ra [row [tacky client $ROMEO] $JULIET "four $tag"]
            set rb [row $B $JULIET "four $tag"]
            waitUntil {[ownRead [tacky client $ROMEO] $JULIET] == [dict get $ra timestamp]
                && [ownRead $B $JULIET] == [dict get $rb timestamp]}
            # A reads on: its publish meets the foreign client's options.
            set r5 [readOnA $JULIET "five $tag"]
            set rb5 [row $B $JULIET "five $tag"]
            waitUntil {[ownRead $B $JULIET] == [dict get $rb5 timestamp]}
            set items [foreignItems]
            list $pub [[tacky client $ROMEO] message messagestore unreadCount $JULIET] \
                [expr {[lindex [dict get $items $JULIET] 1] eq [dict get $r5 server_id]}] \
                [accessModel]
        } -result {result 0 1 whitelist}

    # PA1 #2 and #6 of the r14 audit: a reply on A (a notification's Reply
    # is `message send`) reads juliet's message above it, so A publishes it
    # as the chat's read point; B, which holds A's reply as a sent carbon,
    # takes its read point from that item, not from the carbon (XEP-0490
    # §5.1): B is read up to juliet's message, not up to the reply.
    # Not on Openfire: as above.
    test mds-int-a-reply-on-a-reads-the-chat-for-b-and-a-foreign-client \
        {a reply sent on A publishes the contact's message above it as the read point, which B takes; the reply's carbon does not move B past it} \
        {*}$common -constraints {withServer notOpenfire} -body {
            variable ROMEO
            variable JULIET
            variable B
            set tag [clock milliseconds]
            say $ROMEO "six $tag"
            [tacky client $ROMEO] message send -chat $JULIET -body "reply $tag"
            set r [row [tacky client $ROMEO] $JULIET "six $tag"]
            set rb [row $B $JULIET "six $tag"]
            waitUntil {[row $B $JULIET "reply $tag"] ne ""
                && [ownRead $B $JULIET] == [dict get $rb timestamp]}
            settle 500
            set items [foreignItems]
            list [expr {[ownRead $B $JULIET] == [dict get $rb timestamp]}] \
                [expr {[dict exists $items $JULIET] && [lindex [dict get $items $JULIET] 1] eq [dict get $r server_id]}] \
                [[tacky client $ROMEO] message messagestore unreadCount $JULIET]
        } -result {1 1 0}

    # == Room ==================================================================

    test mds-int-room-read-on-a-reaches-b-and-a-foreign-client \
        {what A reads in a room moves B's read point there, and the foreign client's fetch finds the room's bare JID, the room as `by` and the room's stanza-id} \
        {*}$common -constraints {withServer notMongoose} -body {
            variable ROOM
            variable B
            ::test::mds_int::joinRoom
            set tag [clock milliseconds]
            say $ROOM "r-one $tag"
            say $ROOM "r-two $tag"
            set r [readOnA $ROOM?join "r-one $tag"]
            set rb [row $B $ROOM?join "r-one $tag"]
            waitUntil {[ownRead $B $ROOM?join] == [dict get $rb timestamp]}
            set items [foreignItems]
            list [dict get $rb server_id] [dict get $r server_id] \
                [lindex [dict get $items $ROOM] 0] \
                [expr {[lindex [dict get $items $ROOM] 1] eq [dict get $r server_id]}]
        } -match glob -result [list ?* ?* mdstest@conference.example.local 1]

    # Not on Openfire: the foreign client's publish never goes in. Its
    # publish-options name pubsub#max_items `max`, which Openfire's
    # precondition check (PubSubEngine nodeMeetsPreconditions) compares
    # with the node's number as a string: precondition-not-met, and again
    # after the node is configured with those very options (configure
    # answers result; the second publish is refused the same way).
    test mds-int-room-read-on-a-foreign-client-moves-a-and-b \
        {the foreign client flagging the room by the room's stanza-id moves A's and B's read points there} \
        {*}$common -constraints {withServer notMongoose notOpenfire} -body {
            variable ROMEO
            variable ROOM
            variable B
            variable F
            ::test::mds_int::joinRoom
            set tag [clock milliseconds]
            say $ROOM "r-three $tag"
            say $ROOM "r-four $tag"
            set rf [row $F $ROOM?join "r-three $tag"]
            set pub [foreignPublish $ROOM $ROOM [dict get $rf server_id]]
            set ra [row [tacky client $ROMEO] $ROOM?join "r-three $tag"]
            set rb [row $B $ROOM?join "r-three $tag"]
            waitUntil {[ownRead [tacky client $ROMEO] $ROOM?join] == [dict get $ra timestamp]
                && [ownRead $B $ROOM?join] == [dict get $rb timestamp]}
            list $pub [[tacky client $ROMEO] message messagestore unreadCount $ROOM?join] \
                [$B message messagestore unreadCount $ROOM?join]
        } -result {result 1 1}

    # == A room's private chat ==============================================
    #
    # As Gajim and Dino publish it (Conversations never does): the item the
    # occupant's full JID, the stanza-id our account's. ejabberd delivers a
    # private message to every session of the nick on its own, and archives
    # each copy with a stanza-id of its own, so an item one device publishes
    # names a copy no other device holds (B follows A here by A's XEP-0333
    # marker, carbon-copied to it, not by the item). The foreign client
    # therefore flags the copy A holds, which says what A makes of such an
    # item.

    # juliet writes $body privately to romeo in the room; answers once A,
    # B and the foreign client all hold it with a stanza-id.
    proc sayPrivately {body} {
        variable JULIET
        variable ROMEO
        variable ROOM
        variable B
        variable F
        [tacky client $JULIET] message send -chat $ROOM/romeo -body $body
        foreach c [list [tacky client $ROMEO] $B $F] {
            waitUntil {[set r [row $c $ROOM/juliet $body]] ne "" && [dict get $r server_id] ne ""}
        }
    }

    # Not on Openfire: a private message comes stamped by the room alone
    # (<stanza-id by='room@conference...'/>), with no id by our account
    # for it in our archive.
    test mds-int-pm-read-both-ways \
        {a room's private chat: what A reads goes to the node as the occupant's full JID by our account, and an item in that form, as Gajim publishes it, moves A's read point} \
        {*}$common -constraints {withServer notMongoose notOpenfire} -body {
            variable ROMEO
            variable ROOM
            variable B
            ::test::mds_int::joinRoom
            set pm $ROOM/juliet
            set tag [clock milliseconds]
            sayPrivately "p-one $tag"
            sayPrivately "p-two $tag"
            sayPrivately "p-three $tag"
            set r [readOnA $pm "p-one $tag"]
            set rb [row $B $pm "p-one $tag"]
            waitUntil {[ownRead $B $pm] == [dict get $rb timestamp]}
            set items [foreignItems]
            set item [expr {[dict exists $items $pm] ? [dict get $items $pm] : {}}]
            set ra [row [tacky client $ROMEO] $pm "p-two $tag"]
            set pub [foreignPublish $pm $ROMEO [dict get $ra server_id]]
            waitUntil {[ownRead [tacky client $ROMEO] $pm] == [dict get $ra timestamp]}
            list [lindex $item 0] [expr {[lindex $item 1] eq [dict get $r server_id]}] $pub \
                [[tacky client $ROMEO] message messagestore unreadCount $pm]
        } -result {romeo@example.local 1 result 1}

    cleanupTests
}
