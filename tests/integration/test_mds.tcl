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
# those options, where Conversations gives up; the foreign client publishes
# bare then (foreignPublish), as libtacky itself does (pubsub.tcl).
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
            # Off the account's device lists first, as server_tacky_destroy
            # takes the others: eleven stayed at each run, and every later
            # sign-in of romeo's fetched their bundles.
            if {$c ne ""} { catch {$c omemo retireDevice}; catch {$c destroy} }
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
            set mine $chat?join
            [tacky client $JULIET] message send -chat $chat?join -body $body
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

    # $publish without its publish-options.
    proc bare {publish} {
        dict set publish children [lmap c [dict get $publish children] {
            if {[dict get $c tag] eq "publish-options"} continue
            set c
        }]
        return $publish
    }

    # The foreign client flags $item displayed up to $sid by $by, as
    # Conversations' PubSubManager.publish does: with its options, and on
    # precondition-not-met the node reconfigured and the item published
    # once more. Refused so again on the node just configured (MongooseIM,
    # the header), it publishes without them, as ours does: what is asked
    # here is what A and B make of the item. Answers the last publish's type.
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
            if {$type eq "error" && [llength [xsearch $s error precondition-not-met \
                    -ns http://jabber.org/protocol/pubsub#errors]]} {
                lassign [iq $F set [bare $publish]] type s
            }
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

    # The foreign client's fetch of the node once its item for $chat names
    # $sid, or as it is after $ms: B's read point is no sign the item is in,
    # since A's displayed marker reaches B as a carbon too and moves it
    # first where the publish takes long (MongooseIM refuses publish-options
    # on a node that exists, so the item goes after the node's form is
    # read, the node configured and the item published twice: five round
    # trips, over a second on its rig late in a run).
    proc foreignItemsNaming {chat sid {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while 1 {
            set items [foreignItems]
            if {([dict exists $items $chat] && [lindex [dict get $items $chat] 1] eq $sid)
                    || [clock milliseconds] > $deadline} {
                return $items
            }
            settle 100
        }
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

    proc joinRoom {{room ""}} {
        variable ROMEO
        variable JULIET
        if {$room eq ""} { set room $::test::mds_int::ROOM }
        set ROOM $room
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
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            variable B
            set tag [clock milliseconds]
            say $ROMEO "one $tag"
            say $ROMEO "two $tag"
            set r [readOnA $JULIET "one $tag"]
            set rb [row $B $JULIET "one $tag"]
            waitUntil {[ownRead $B $JULIET] == [dict get $rb timestamp]}
            set items [foreignItemsNaming $JULIET [dict get $r server_id]]
            list [expr {[ownRead $B $JULIET] == [dict get $rb timestamp]}] \
                [$B message messagestore unreadCount $JULIET] \
                [expr {[dict exists $items $JULIET] ? [lindex [dict get $items $JULIET] 0] : "none"}] \
                [expr {[dict exists $items $JULIET] && [lindex [dict get $items $JULIET] 1] eq [dict get $r server_id]}] \
                [accessModel]
        } -result [list 1 1 romeo@example.local 1 whitelist]

    # Not on Openfire: as above.
    test mds-int-chat-read-on-a-foreign-client-moves-a-and-b \
        {a Conversations-like client flagging a 1:1 chat (its options, the node reconfigured on precondition-not-met) moves A's and B's read points, and A's own next publish is still taken} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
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

    # juliet writes $body to romeo 1:1; answers once A, B and the foreign
    # client hold it, stanza-id or not (Openfire stamps none live).
    proc sayLive {body} {
        variable ROMEO
        variable JULIET
        variable B
        variable F
        [tacky client $JULIET] message send -chat $ROMEO -body $body
        foreach c [list [tacky client $ROMEO] $B $F] {
            waitUntil {[row $c $JULIET $body] ne ""}
        }
    }

    # The id romeo's archive gives juliet's message $body, as the foreign
    # client reads it from the archive's last page with her.
    proc archiveIdOf {body} {
        variable F
        variable JULIET
        variable TIMEOUT
        set v [namespace current]::_mam[incr [namespace current]::Seq]
        set $v ""
        $F mam query -with $JULIET -before "" -max 20 \
            -command [list apply {{v r} { set $v $r }} $v]
        wait_var $v $TIMEOUT
        foreach r [dict get [set $v] messages] {
            if {[xsearch $r forwarded -ns urn:xmpp:forward:0 message body -get body] eq $body} {
                return [xsearch $r -get @id]
            }
        }
        return ""
    }

    # The foreign client flags $item displayed up to $sid with no
    # publish-options (which Openfire refuses, see below), the node made
    # whitelist first where it is not there yet.
    proc foreignPublishBare {item sid} {
        variable F
        variable NS
        variable ROMEO
        variable CONV_OPTIONS
        iq $F set [j pubsub -ns http://jabber.org/protocol/pubsub {
            j create -node $NS
            j configure {
                j #as-is [form submit http://jabber.org/protocol/pubsub#node_config $CONV_OPTIONS]
            }
        }]
        lassign [iq $F set [j pubsub -ns http://jabber.org/protocol/pubsub {
            j publish -node $NS {
                j item -id $item {
                    j displayed -ns $NS {
                        j stanza-id -ns urn:xmpp:sid:0 -by $ROMEO -id $sid
                    }
                }
            }
        }]] type
        return $type
    }

    # #104: on Openfire a live 1:1 message carries no stanza-id; only the
    # archive has one. An item naming the archive's id is resolved through
    # the archive by A and B, whose rows came live. Elsewhere the live rows
    # hold the id already, and the item moves them as any other.
    test mds-int-chat-item-naming-the-archives-id-moves-live-rows \
        {an item of a sibling naming the archive's id of a 1:1 message A and B stored live moves A's and B's read points to it} \
        {*}$common -constraints {withServer} -body {
            variable ROMEO
            variable JULIET
            variable B
            set tag [clock milliseconds]
            sayLive "of-one $tag"
            sayLive "of-two $tag"
            set sid [archiveIdOf "of-one $tag"]
            set pub [foreignPublishBare $JULIET $sid]
            set ra [row [tacky client $ROMEO] $JULIET "of-one $tag"]
            set rb [row $B $JULIET "of-one $tag"]
            waitUntil {[ownRead [tacky client $ROMEO] $JULIET] == [dict get $ra timestamp]
                && [ownRead $B $JULIET] == [dict get $rb timestamp]}
            list [expr {$sid ne ""}] $pub \
                [expr {[ownRead [tacky client $ROMEO] $JULIET] == [dict get $ra timestamp]}] \
                [expr {[ownRead $B $JULIET] == [dict get $rb timestamp]}]
        } -result {1 result 1 1}

    # PA1 #6 of the r14 audit: a reply on A (a notification's Reply
    # is `message send`) reads juliet's message above it, so A publishes it
    # as the chat's read point; B, which holds A's reply as a sent carbon,
    # is read up to the reply by the carbon itself (message ReadByOwn).
    # Not on Openfire: as above.
    test mds-int-a-reply-on-a-reads-the-chat-for-b-and-a-foreign-client \
        {a reply sent on A publishes the contact's message above it as the read point, and the reply's carbon reads B up to the reply} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            variable B
            set tag [clock milliseconds]
            say $ROMEO "six $tag"
            [tacky client $ROMEO] message send -chat $JULIET -body "reply $tag"
            set r [row [tacky client $ROMEO] $JULIET "six $tag"]
            set rb [row $B $JULIET "six $tag"]
            waitUntil {[row $B $JULIET "reply $tag"] ne ""}
            settle 500
            set items [foreignItemsNaming $JULIET [dict get $r server_id]]
            list [expr {[ownRead $B $JULIET] == [dict get [row $B $JULIET "reply $tag"] timestamp]
                    && [dict get $rb timestamp] < [ownRead $B $JULIET]}] \
                [expr {[dict exists $items $JULIET] && [lindex [dict get $items $JULIET] 1] eq [dict get $r server_id]}] \
                [[tacky client $ROMEO] message messagestore unreadCount $JULIET]
        } -result {1 1 0}

    # == Room ==================================================================

    test mds-int-room-read-on-a-reaches-b-and-a-foreign-client \
        {what A reads in a room moves B's read point there, and the foreign client's fetch finds the room's bare JID, the room as `by` and the room's stanza-id} \
        {*}$common -constraints {withServer} -body {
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
        {*}$common -constraints {withServer notPlainOpenfire} -body {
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

    # == Dino's publish =======================================================
    #
    # Dino (xmpp-vala 0490_message_displayed_synchronization.vala,
    # update_message_displayed) publishes the item the chat's JID, a
    # <displayed/> with <stanza-id by id/>, `by` the room for a room and our
    # account for a 1:1 (libdino chat_interaction.vala
    # send_message_displayed_sync), under publish-options persist_items
    # true, max_items max, send_last_published_item never, access_model
    # whitelist -- ours exactly, without Conversations' notify_delete and
    # notify_retract -- and takes an item only with a `by`
    # (handle_displayed_node_item).
    variable DINO_OPTIONS {
        pubsub#persist_items true
        pubsub#max_items max
        pubsub#send_last_published_item never
        pubsub#access_model whitelist
    }

    test mds-int-dino-items-both-ways \
        {an item published as Dino publishes it moves A's and B's read points in a 1:1 and a room; ours carries the `by` Dino requires} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable B
            variable CONV_OPTIONS
            variable DINO_OPTIONS
            ::test::mds_int::joinRoom
            set tag [clock milliseconds]
            say $ROMEO "d-one $tag"
            say $ROMEO "d-two $tag"
            say $ROOM "d-r-one $tag"
            say $ROOM "d-r-two $tag"
            set CONV_OPTIONS $DINO_OPTIONS
            set out {}
            foreach {chat item by body} [list $JULIET $JULIET $ROMEO "d-one $tag" \
                    $ROOM?join $ROOM $ROOM "d-r-one $tag"] {
                set rf [row [tacky client $ROMEO] $chat $body]
                lappend out [foreignPublish $item $by [dict get $rf server_id]]
                set rb [row $B $chat $body]
                waitUntil {[ownRead [tacky client $ROMEO] $chat] == [dict get $rf timestamp]
                    && [ownRead $B $chat] == [dict get $rb timestamp]}
            }
            # A reads on; its items carry `by` as Dino reads them.
            readOnA $JULIET "d-two $tag"
            readOnA $ROOM?join "d-r-two $tag"
            waitUntil {[set items [foreignItems]] ne ""
                && [lindex [dict getdef $items $JULIET {}] 1] eq [dict get [row $B $JULIET "d-two $tag"] server_id]
                && [lindex [dict getdef $items $ROOM {}] 1] eq [dict get [row $B $ROOM?join "d-r-two $tag"] server_id]}
            lappend out [lindex [dict get $items $JULIET] 0] [lindex [dict get $items $ROOM] 0]
        } -cleanup {
            set ::test::mds_int::CONV_OPTIONS {
                pubsub#persist_items true
                pubsub#access_model whitelist
                pubsub#send_last_published_item never
                pubsub#max_items max
                pubsub#notify_delete true
                pubsub#notify_retract true
            }
            ::test::mds_int::cleanup
        } -result {result result romeo@example.local mdstest@conference.example.local}

    # == B inactive (XEP-0352) ================================================
    #
    # ejabberd's mod_client_state (queue_pep, on by default) holds the PEP
    # events for an inactive session in one slot per sender and node
    # (enqueue_stanza's key {From, {pep, Node}}): of the items A publishes
    # for several chats while B is inactive, B is told only the last. A room
    # read sends no carbon that would flush the queue between them (a 1:1
    # marker's carbon does), so A reading two rooms left the first unread
    # on B for good (the owner's report, 2026-12-12). B takes the node again
    # when it becomes active.
    variable ROOM2 mdstest2@conference.example.local

    # Not on Openfire either: its 1:1 part needs the archive's stanza-id on a
    # 1:1 message, which Openfire does not stamp (as the 1:1 cases above).
    test mds-int-inactive-b-takes-every-room-read \
        {B inactive while A reads two rooms and a 1:1: once B is active every chat is read on B up to A's point} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable ROOM2
            variable B
            ::test::mds_int::joinRoom
            ::test::mds_int::joinRoom $ROOM2
            set tag [clock milliseconds]
            say $ROOM "i-r1 $tag"
            say $ROOM2 "i-r2 $tag"
            say $ROMEO "i-c $tag"
            $B set_active 0
            settle 1000
            readOnA $ROOM?join "i-r1 $tag"
            settle 300
            readOnA $ROOM2?join "i-r2 $tag"
            settle 300
            readOnA $JULIET "i-c $tag"
            settle 1500
            $B set_active 1
            set want [dict create]
            foreach {chat body} [list $ROOM?join "i-r1 $tag" $ROOM2?join "i-r2 $tag" $JULIET "i-c $tag"] {
                dict set want $chat [dict get [row $B $chat $body] timestamp]
            }
            set deadline [expr {[clock milliseconds] + 20000}]
            while {[clock milliseconds] < $deadline} {
                set ok 1
                dict for {chat ts} $want { if {[ownRead $B $chat] != $ts} { set ok 0 } }
                if {$ok} break
                settle 100
            }
            lmap {chat ts} $want { expr {[ownRead $B $chat] == $ts ? [$B message messagestore unreadCount $chat] : "unread"} }
        } -result {0 0 0}

    # While B stays inactive: a room read sends B nothing but the event the
    # server holds back (ejabberd, Openfire), so A pings B for it (mds.tcl
    # ReleaseHeld). Nothing else is said to B meanwhile.
    test mds-int-inactive-b-is-told-a-room-read-at-once \
        {B inactive while A reads a room, three times: B's read point moves while it is inactive still} \
        {*}$common -constraints withServer -body {
            variable ROOM
            variable B
            ::test::mds_int::joinRoom
            set out {}
            foreach n {1 2 3} {
                set body "h$n [clock milliseconds]"
                say $ROOM $body
                # what the message itself lets out is over
                settle 1000
                $B set_active 0
                settle 1000
                set ts [dict get [row $B $ROOM?join $body] timestamp]
                readOnA $ROOM?join $body
                set began [clock milliseconds]
                if {[catch {waitUntil {[ownRead $B $ROOM?join] == $ts} 5000}]} {
                    lappend out held
                } else {
                    lappend out told
                    puts "read point at an inactive B after [expr {[clock milliseconds] - $began}] ms"
                }
                $B set_active 1
                settle 500
            }
            set out
        } -result {told told told}

    # The same for a chat marked unread, an entry of the sync store.
    test mds-int-inactive-b-is-told-a-mark-at-once \
        {B inactive while A marks a chat unread, then takes the mark away: B has each while it is inactive still} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            variable B
            set a [tacky client $ROMEO]
            foreach {c other} [list $a $B $B $a] {
                set dev [$other omemo device_id]
                waitUntil {[lsearch -exact [lmap r [$c omemo trust_list -jid $ROMEO] {dict get $r device}] $dev] >= 0}
                $c omemo SetTrust -jid $ROMEO -device $dev -state trusted
            }
            set body "m [clock milliseconds]"
            [tacky client $JULIET] message send -chat $ROMEO -body $body
            waitUntil {[row $a $JULIET $body] ne "" && [row $B $JULIET $body] ne ""}
            readOnA $JULIET $body
            set marks {{c} { expr {[llength [[$c sync tier open] own_list unread/]] > 0} }}
            set out {}
            foreach on {1 0} {
                waitUntil {[[$a sync tier open] quiet] && [[$B sync tier open] quiet]}
                settle 1500
                $B set_active 0
                settle 1000
                tacky chatlist mark_unread -acc $ROMEO -jid $JULIET -on $on
                set began [clock milliseconds]
                if {[catch {waitUntil {[apply $marks $B] == $on} 6000}]} {
                    lappend out held
                } else {
                    lappend out told
                    puts "mark $on at an inactive B after [expr {[clock milliseconds] - $began}] ms"
                }
                $B set_active 1
                settle 500
            }
            set out
        } -result {told told}

    # ejabberd keeps the last event of the node alone, so B, pinged, reads it.
    test mds-int-inactive-b-is-told-chats-read-together \
        {B inactive while A reads two rooms and a 1:1 in one go, twice: nothing is left unread on B while it is inactive still} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable B
            server_befriend $ROMEO $JULIET
            set two two[string map {@ -mds@} $ROOM]
            joinRoom
            joinRoom $two
            set out {}
            foreach n {1 2} {
                set body "t$n [clock milliseconds]"
                set chats [list $ROOM?join $two?join $JULIET]
                foreach to [list $ROOM $two $ROMEO] {
                    if {$to eq $ROMEO} { [tacky client $JULIET] message send -chat $to -body $body } else { say $to $body }
                }
                foreach c $chats {
                    waitUntil {[row [tacky client $ROMEO] $c $body] ne "" && [row $B $c $body] ne ""}
                }
                settle 1000
                $B set_active 0
                settle 1000
                foreach c $chats { readOnA $c $body }
                set began [clock milliseconds]
                if {[catch {waitUntil {[tcl::mathop::+ {*}[lmap c $chats { $B message messagestore unreadCount $c }]] == 0} 8000}]} {
                    lappend out [lmap c $chats { $B message messagestore unreadCount $c }]
                } else {
                    lappend out told
                    puts "three chats at an inactive B after [expr {[clock milliseconds] - $began}] ms"
                }
                $B set_active 1
                settle 500
            }
            set out
        } -result {told told}

    # The same for a 1:1 read, whose marker's carbon is all B hears of it
    # where the server gives a 1:1 message no stanza-id (Openfire). A marker
    # goes only to a party that sees our presence: the two are contacts.
    test mds-int-inactive-b-is-told-a-chat-read-at-once \
        {B inactive while A reads a 1:1, three times: nothing is left unread on B while it is inactive still} \
        {*}$common -constraints withServer -body {
            variable ROMEO
            variable JULIET
            variable B
            server_befriend $ROMEO $JULIET
            set out {}
            foreach n {1 2 3} {
                set body "c$n [clock milliseconds]"
                [tacky client $JULIET] message send -chat $ROMEO -body $body
                waitUntil {[row [tacky client $ROMEO] $JULIET $body] ne "" && [row $B $JULIET $body] ne ""}
                settle 1000
                $B set_active 0
                settle 1000
                readOnA $JULIET $body
                set began [clock milliseconds]
                if {[catch {waitUntil {[$B message messagestore unreadCount $JULIET] == 0} 5000}]} {
                    lappend out held
                } else {
                    lappend out told
                    puts "1:1 read at an inactive B after [expr {[clock milliseconds] - $began}] ms"
                }
                $B set_active 1
                settle 500
            }
            set out
        } -result {told told told}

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
        {*}$common -constraints {withServer notOpenfire} -body {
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
            set items [foreignItemsNaming $pm [dict get $r server_id]]
            set item [expr {[dict exists $items $pm] ? [dict get $items $pm] : {}}]
            set ra [row [tacky client $ROMEO] $pm "p-two $tag"]
            set pub [foreignPublish $pm $ROMEO [dict get $ra server_id]]
            waitUntil {[ownRead [tacky client $ROMEO] $pm] == [dict get $ra timestamp]}
            list [lindex $item 0] [expr {[lindex $item 1] eq [dict get $r server_id]}] $pub \
                [[tacky client $ROMEO] message messagestore unreadCount $pm]
        } -result {romeo@example.local 1 result 1}

    cleanupTests
}
