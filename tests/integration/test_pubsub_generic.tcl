# XEP-0060's generic client against a real pubsub service (pubsub.<domain>:
# ejabberd's mod_pubsub, Prosody's pubsub component): romeo makes a node
# and configures it, juliet subscribes and is told what romeo publishes and
# retracts, reads the items, and is made a publisher; then romeo purges and
# deletes the node, and juliet's subscription is gone with it.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::pubsub_int {

    variable HOST "example.local"
    variable SERVICE "pubsub.example.local"
    variable TIMEOUT 20000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable HOST
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        foreach a [list $ROMEO $JULIET] { tacky account enable -acc $a }
        wait_events [lmap a [list $ROMEO $JULIET] { list conn <State> -acc $a -state connected }]
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    # A call's answer: {ok RESULT} or {error MESSAGE}.
    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::r[incr [namespace current]::n]
        set $var ""
        tacky {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }
    variable n 0

    # The next pubsub <Notification> for $acc on $node, its -kind, -items
    # and -retracted.
    proc notified {acc node script} {
        variable TIMEOUT
        set var [namespace current]::ev[incr [namespace current]::n]
        set $var ""
        tacky listen -tag $var pubsub <Notification> -acc $acc -node $node \
            [list apply {{var ev} { if {[set $var] eq ""} { set $var $ev } }} $var]
        try {
            uplevel 1 $script
            wait_var $var $TIMEOUT
        } finally {
            tacky unlisten $var
        }
        set ev [set $var]
        list [dict get $ev -kind] [lmap i [dict get $ev -items] { dict get $i id }] [dict get $ev -retracted]
    }

    set common {
        -constraints withServer
        -setup { ::test::pubsub_int::setup }
        -cleanup { ::test::pubsub_int::cleanup }
    }

    test pubsub-int-a-node-made-subscribed-published-and-deleted \
        {romeo creates and configures a node on pubsub.<domain>; juliet subscribes, hears an item published and retracted, reads the items and her subscription; romeo makes her a publisher, purges and deletes the node} \
        {*}$common -body {
            set node social-int-news
            # Two items are read back, so the node keeps them: XEP-0060
            # leaves persist_items/max_items to the service (Openfire's
            # pubsub.<domain> defaults to persist_items 0, one item kept).
            set made [call pubsub create -acc $ROMEO -jid $SERVICE -node $node \
                -config [dict create pubsub#access_model open pubsub#title {Montague news} \
                    pubsub#persist_items 1 pubsub#max_items 10]]
            set form [call pubsub configuration -acc $ROMEO -jid $SERVICE -node $node]
            set title [lmap f [dict get [lindex $form 1] fields] {
                if {[dict get $f var] ne "pubsub#title"} continue
                lindex [dict get $f value] 0
            }]
            set sub [call pubsub subscribe -acc $JULIET -jid $SERVICE -node $node]
            set pubbed [notified $JULIET $node {
                set ::test::pubsub_int::pub [call pubsub publish -acc $ROMEO -jid $SERVICE -node $node \
                    -id first -payload {<entry xmlns='http://www.w3.org/2005/Atom'><title>Hello</title></entry>}]
            }]
            call pubsub publish -acc $ROMEO -jid $SERVICE -node $node \
                -id second -payload {<entry xmlns='http://www.w3.org/2005/Atom'><title>Again</title></entry>}
            set items [call pubsub items -acc $JULIET -jid $SERVICE -node $node]
            set itemIds [lsort [lmap i [dict get [lindex $items 1] items] { dict get $i id }]]
            set titleRead [regexp {<title>Hello</title>} [dict get [lindex [lmap i [dict get [lindex $items 1] items] {
                if {[dict get $i id] ne "first"} continue
                set i
            }] 0] payload]]
            set retracted [notified $JULIET $node {
                call pubsub retract -acc $ROMEO -jid $SERVICE -node $node -id second
            }]
            # With -node: Prosody 13's listing of every node's subscriptions
            # (util/pubsub.lua flatten_subscriptions) fails without an answer
            # once a node someone subscribed to has been deleted.
            set subs [call pubsub subscriptions -acc $JULIET -jid $SERVICE -node $node]
            set mine [lmap s [lindex $subs 1] {
                if {[dict get $s node] ne $node} continue
                dict get $s state
            }]
            set aff [call pubsub set_affiliations -acc $ROMEO -jid $SERVICE -node $node \
                -affiliations [dict create $JULIET publisher]]
            set affs [call pubsub affiliations -acc $ROMEO -jid $SERVICE -node $node]
            set roles [lsort [lmap a [lindex $affs 1] {
                list [dict get $a jid] [dict get $a affiliation]
            }]]
            set purged [call pubsub purge -acc $ROMEO -jid $SERVICE -node $node]
            set after [call pubsub items -acc $JULIET -jid $SERVICE -node $node]
            set deleted [call pubsub delete -acc $ROMEO -jid $SERVICE -node $node]
            list $made $title [lindex $sub 0] [dict get [lindex $sub 1] state] \
                $::test::pubsub_int::pub $pubbed $itemIds $titleRead $retracted $mine $aff $roles \
                $purged [llength [dict get [lindex $after 1] items]] $deleted
        } -result [list {ok social-int-news} {{Montague news}} ok subscribed \
            {ok first} {items first {}} {first second} 1 {items {} second} subscribed {ok {}} \
            [list [list juliet@example.local publisher] [list romeo@example.local owner]] \
            {ok {}} 0 {ok {}}]

    test pubsub-int-unsubscribe-stops-the-notifications \
        {juliet's unsubscribe is done on the service and forgotten here, and romeo's next item reaches her no more} \
        {*}$common -body {
            set node social-int-unsub
            call pubsub create -acc $ROMEO -jid $SERVICE -node $node \
                -config [dict create pubsub#access_model open]
            call pubsub subscribe -acc $JULIET -jid $SERVICE -node $node
            set un [call pubsub unsubscribe -acc $JULIET -jid $SERVICE -node $node]
            set subs [call pubsub subscriptions -acc $JULIET -jid $SERVICE -node $node]
            set ::test::pubsub_int::late {}
            tacky listen -tag late pubsub <Notification> -acc $JULIET -node $node \
                {apply {{args} { lappend ::test::pubsub_int::late $args }}}
            call pubsub publish -acc $ROMEO -jid $SERVICE -node $node -payload {<x xmlns='urn:example'/>}
            after 1500 { set ::test::pubsub_int::waited 1 }
            vwait ::test::pubsub_int::waited
            tacky unlisten late
            call pubsub delete -acc $ROMEO -jid $SERVICE -node $node
            list $un [lmap s [lindex $subs 1] { dict get $s state }] $::test::pubsub_int::late \
                [[tacky client $JULIET] pubsub subscribed $SERVICE $node]
        } -result {{ok {}} {} {} -}
}
