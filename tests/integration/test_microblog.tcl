# Microblogging (XEP-0277 as XEP-0472's microblog profile, XEP-0470
# attachments) against a real server: romeo's post on his own PEP node
# reaches juliet, his contact, through urn:xmpp:microblog:0+notify; she
# reads it, comments on it (romeo hears the comment on its comments node at
# pubsub.<domain>) and reacts to it (romeo hears that on its attachments
# node); romeo retracts it and she is told. Then a community's feed on
# pubsub.<domain>: romeo makes it, juliet finds it among the service's
# feeds, follows it and hears romeo's post there, its author confirmed by
# the service's publisher stamp. No Movim here: the wire format is the
# XEPs', and Movim's own reading of it is not tried. The community case is
# notMongoose: MongooseIM 6.10.0's mod_pubsub_old answers a node's
# disco#info without its pubsub#meta-data form (XEP-0060 5.4), so the feed
# is not found among the service's feeds, and it stamps no publisher on an
# item whatever pubsub#itemreply says, so no author is confirmed.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::microblog_int {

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

    # The first event matching $spec while $script runs (or after, within
    # the timeout): its arguments.
    proc heard {spec script} {
        variable TIMEOUT
        set var [namespace current]::ev[incr [namespace current]::n]
        set $var ""
        tacky listen -tag $var {*}$spec \
            [list apply {{var ev} { if {[set $var] eq ""} { set $var $ev } }} $var]
        try {
            uplevel 1 $script
            if {[set $var] eq ""} { wait_var $var $TIMEOUT }
        } finally {
            tacky unlisten $var
        }
        return [set $var]
    }

    set common {
        -constraints withServer
        -setup { ::test::microblog_int::setup }
        -cleanup { ::test::microblog_int::cleanup }
    }

    # Not on Openfire (`notOpenfire`): its PEP service filters every
    # notification by the recipient's caps (PEPService.sendNotification:
    # no <node>+notify feature, no message), explicit XEP-0060 subscribers
    # included, so romeo, subscribed to his post's attachments node
    # (answered subscription='subscribed'), never hears juliet's reaction.
    # notMongoose since 1.2.10: an attachments item is taken only when the
    # service stamps its publisher or says it checks ids itself
    # (urn:xmpp:pubsub-attachments:1); MongooseIM 6.10.0 does neither (see
    # the header), so juliet's reaction is dropped there, by design.
    test microblog-int-a-contacts-post-commented-reacted-and-retracted \
        {romeo's post reaches juliet by +notify; she reads it, comments and reacts, which romeo hears; he retracts it and she is told} \
        {*}$common -constraints {withServer notOpenfire notMongoose} -body {
            server_befriend $ROMEO $JULIET
            # Our caps (with +notify) are the server's to read once the
            # subscription stands; give the presence a moment.
            after 1500 { set ::test::microblog_int::settled 1 }
            vwait ::test::microblog_int::settled
            set post [heard [list microblog <Post> -acc $JULIET -jid $ROMEO] {
                set ::test::microblog_int::pub [call microblog publish -acc $ROMEO \
                    -title {Hanging out at the Café} -content {with friends} -categories {xmpp}]
            }]
            set id [lindex $::test::microblog_int::pub 1]
            set p [dict get $post -post]
            set read [call microblog posts -acc $JULIET -jid $ROMEO]
            set found [lmap q [lindex $read 1] {
                if {[dict get $q id] ne $id} continue
                list [dict get $q title] [dict get $q verified] [expr {[dict get $q comments] ne ""}]
            }]
            set comment [heard [list microblog <Comment> -acc $ROMEO -id $id] {
                set ::test::microblog_int::cid [call microblog comment -acc $JULIET -jid $ROMEO -id $id -content Indeed]
            }]
            set comments [call microblog comments -acc $ROMEO -id $id]
            set react [heard [list microblog <Attachments> -acc $ROMEO -id $id] {
                set ::test::microblog_int::reacted [call microblog react -acc $JULIET -jid $ROMEO -id $id \
                    -reactions {👍} -noticed 1]
            }]
            set atts [call microblog attachments -acc $JULIET -jid $ROMEO -id $id]
            set gone [heard [list microblog <Retracted> -acc $JULIET -jid $ROMEO -id $id] {
                set ::test::microblog_int::ret [call microblog retract -acc $ROMEO -id $id]
            }]
            list [lindex $::test::microblog_int::pub 0] [dict get $p title] [dict get $p content] \
                [dict get $p categories] [dict get $post -node] $found \
                [lindex $::test::microblog_int::cid 0] [dict get [dict get $comment -comment] title] \
                [dict get [dict get $comment -comment] author_jid] \
                [lmap c [lindex $comments 1] { dict get $c title }] \
                $::test::microblog_int::reacted \
                [dict get [dict get $react -attachment] jid] [dict get [dict get $react -attachment] reactions] \
                [dict get [dict get $react -attachment] noticed] \
                [lmap a [lindex $atts 1] { list [dict get $a jid] [dict get $a reactions] }] \
                $::test::microblog_int::ret [dict get $gone -id]
        } -match glob -result [list ok {Hanging out at the Café} {with friends} xmpp urn:xmpp:microblog:0 \
            {{{Hanging out at the Café} 1 1}} ok Indeed juliet@example.local Indeed \
            {ok {}} juliet@example.local 👍 1 {{juliet@example.local 👍}} {ok {}} *]

    # Interop C10: Prosody's default node keeps one item, and the
    # attachments node was made without max_items, so romeo's own reaction
    # went when juliet's came.
    # notMongoose since 1.2.10: an attachments item is taken only when the
    # service stamps its publisher or says it checks ids itself
    # (urn:xmpp:pubsub-attachments:1); MongooseIM 6.10.0 does neither (see
    # the header), so juliet's reaction is dropped there, by design.
    test microblog-int-the-attachments-node-keeps-every-reactor \
        {romeo's reaction to his own post and juliet's are both on its attachments node, one item per JID (XEP-0470)} \
        {*}$common -constraints {withServer notOpenfire notMongoose} -body {
            server_befriend $ROMEO $JULIET
            set pub [call microblog publish -acc $ROMEO -title {Two reactions} -comments 0]
            set id [lindex $pub 1]
            # The attachments node is made after the publish's answer.
            after 1500 { set ::test::microblog_int::made 1 }
            vwait ::test::microblog_int::made
            set mine [call microblog react -acc $ROMEO -id $id -reactions {🎉}]
            set hers [call microblog react -acc $JULIET -jid $ROMEO -id $id -reactions {👍}]
            set atts [call microblog attachments -acc $JULIET -jid $ROMEO -id $id]
            call microblog retract -acc $ROMEO -id $id
            list [lindex $mine 0] [lindex $hers 0] \
                [lsort [lmap a [lindex $atts 1] { list [dict get $a jid] [dict get $a reactions] }]]
        } -result {ok ok {{juliet@example.local 👍} {romeo@example.local 🎉}}}

    test microblog-int-a-communitys-feed-made-found-followed-and-posted-to \
        {romeo makes a feed on pubsub.<domain>, juliet finds it among the service's feeds with its metadata, follows it and hears romeo's post there with its author confirmed} \
        {*}$common -constraints {withServer notMongoose} -body {
            set made [call microblog create_feed -acc $ROMEO -node montague-news \
                -title {Montague news} -description {What the family does}]
            set feeds [call microblog feeds -acc $JULIET]
            set listed [lmap f [lindex $feeds 1] {
                if {[dict get $f node] ne "montague-news"} continue
                list [dict get $f title] [dict get $f type] [dict get $f social]
            }]
            set info [call microblog feed -acc $JULIET -jid $SERVICE -node montague-news]
            set sub [call microblog subscribe -acc $JULIET -jid $SERVICE -node montague-news]
            set post [heard [list microblog <Post> -acc $JULIET -jid $SERVICE -node montague-news] {
                set ::test::microblog_int::cpub [call microblog publish -acc $ROMEO -jid $SERVICE \
                    -node montague-news -title {The ball is on Friday} -comments 0]
            }]
            set p [dict get $post -post]
            set posts [call microblog posts -acc $JULIET -jid $SERVICE -node montague-news]
            set un [call microblog unsubscribe -acc $JULIET -jid $SERVICE -node montague-news]
            call pubsub delete -acc $ROMEO -jid $SERVICE -node montague-news
            # The publisher stamp is a MAY of XEP-0060 (7.1.2.1): Prosody
            # and ejabberd stamp, Openfire never does; verified follows it.
            list $made $listed [dict get [lindex $info 1] description] $sub \
                [lindex $::test::microblog_int::cpub 0] [dict get $p title] [dict get $p author_jid] \
                [expr {[dict get $p verified] == ([dict get $p publisher] ne "")}] \
                [llength [lindex $posts 1]] $un
        } -result {{ok montague-news} {{{Montague news} urn:xmpp:pubsub-social-feed:1 1}} {What the family does} {ok subscribed} ok {The ball is on Friday} romeo@example.local 1 1 {ok {}}}
}
