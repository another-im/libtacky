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

    # Issue #198: Prosody lets juliet publish on romeo's node, not retract.
    test microblog-int-the-last-reaction-is-taken-back \
        {juliet's one reaction to romeo's post, taken back, is gone for romeo too} \
        {*}$common -constraints {withServer notOpenfire notMongoose} -body {
            server_befriend $ROMEO $JULIET
            set id [lindex [call microblog publish -acc $ROMEO -title {One reaction} -comments 0] 1]
            after 1500 { set ::test::microblog_int::made 1 }
            vwait ::test::microblog_int::made
            set out {}
            foreach what {{👍} {}} {
                lappend out [lindex [call microblog react -acc $JULIET -jid $ROMEO -id $id -reactions $what] 0]
                lappend out [concat {*}[lmap a [lindex [call microblog attachments -acc $ROMEO -id $id] 1] { dict get $a reactions }]]
            }
            call microblog retract -acc $ROMEO -id $id
            set out
        } -result {ok 👍 ok {}}

    # Issue #199, XEP-0472 5.2.
    test microblog-int-the-microblogs-node-says-its-type \
        {romeo's microblog, a post published: its node's configuration has the type urn:xmpp:microblog:0} \
        {*}$common -body {
            set pub [call microblog publish -acc $ROMEO -title {A typed feed} -comments 0]
            variable typed ""
            [tacky client $ROMEO] iq request -type get -payload [j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                j configure -node urn:xmpp:microblog:0
            }] -command [list apply {{s} {
                set ::test::microblog_int::typed [list [xsearch $s -get @type] \
                    [xsearch $s pubsub configure x field @var pubsub#type value -get body]]
            }}]
            if {$typed eq ""} { vwait ::test::microblog_int::typed }
            call microblog retract -acc $ROMEO -id [lindex $pub 1]
            list [lindex $pub 0] $typed
        } -result {ok {result urn:xmpp:microblog:0}}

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

    # Since 1.3.0: the microblog's metadata item, a post's place and its
    # XHTML, RSM paging with the <set/> echoed, the store answering while
    # juliet is offline (her store is filled by romeo's notifications).
    test microblog-int-metadata-place-xhtml-pages-and-the-store \
        {romeo's first post writes his microblog's metadata item, read by feed; posts with a place and XHTML read back as such; juliet pages the three by RSM with the <set/> echoed, each once, and offline reads them from her store} \
        {*}$common -constraints {withServer} -body {
            server_befriend $ROMEO $JULIET
            after 1500 { set ::test::microblog_int::settled 1 }
            vwait ::test::microblog_int::settled
            set ids {}
            set p1 [heard [list microblog <Post> -acc $JULIET -jid $ROMEO] {
                lappend ids [lindex [call microblog publish -acc $ROMEO -title One -comments 0 \
                    -geoloc {48.171761 -3.3667986}] 1]
            }]
            set p2 [heard [list microblog <Post> -acc $JULIET -jid $ROMEO] {
                lappend ids [lindex [call microblog publish -acc $ROMEO -title Two -comments 0 \
                    -xhtml {<p>at the <strong>Café</strong><script>x()</script></p>}] 1]
            }]
            set p3 [heard [list microblog <Post> -acc $JULIET -jid $ROMEO] {
                lappend ids [lindex [call microblog publish -acc $ROMEO -title Three -comments 0] 1]
            }]
            # The metadata item goes up after the first post's answer.
            after 1000 { set ::test::microblog_int::meta 1 }
            vwait ::test::microblog_int::meta
            set feed [lindex [call microblog feed -acc $JULIET -jid $ROMEO] 1]
            # Pages of two, after each page's last, until one is empty
            # (item 0, the metadata, takes a place in a page but is no post).
            # Prosody 13 does not page a node's items (no <set/>): its first
            # answer holds them all.
            set first [call microblog posts_page -acc $JULIET -jid $ROMEO -max 2]
            set seen [lmap q [dict get [lindex $first 1] posts] { dict get $q id }]
            set last [dict get [lindex $first 1] last]
            for {set i 0} {$i < 6 && $last ne ""} {incr i} {
                set next [lindex [call microblog posts_page -acc $JULIET -jid $ROMEO -max 2 -after $last] 1]
                if {$next eq "" || [dict get $next last] eq ""} break
                lappend seen {*}[lmap q [dict get $next posts] { dict get $q id }]
                set last [dict get $next last]
            }
            set told [heard [list conn <State> -acc $JULIET -state disconnected] {
                tacky account disable -acc $JULIET
            }]
            set offline [call microblog posts -acc $JULIET -jid $ROMEO]
            foreach id $ids { call microblog retract -acc $ROMEO -id $id }
            list [dict get $feed title] [dict get $feed author_jid] \
                [dict get [dict get $p1 -post] lat] [dict get [dict get $p1 -post] lon] \
                [dict get [dict get $p2 -post] xhtml] \
                [lindex $first 0] \
                [expr {[lsort [lmap x $seen { if {$x ni $ids} continue; set x }]] eq [lsort $ids]}] \
                [expr {[llength $seen] == [llength [lsort -unique $seen]]}] \
                [lsort [lmap q [lindex $offline 1] { if {[dict get $q id] ni $ids} continue; dict get $q title }]]
        } -result [list "romeo's microblog" romeo@example.local 48.171761 -3.3667986 \
            {<div xmlns='http://www.w3.org/1999/xhtml'><p>at the <strong>Café</strong></p></div>} \
            ok 1 1 {One Three Two}]

    test microblog-int-a-gallery-takes-no-text-only-post \
        {a node on pubsub.<domain> typed as XEP-0472's gallery takes a post with a picture and refuses a text-only one before it goes (since 1.3.0)} \
        {*}$common -constraints {withServer notMongoose} -body {
            set made [call pubsub create -acc $ROMEO -jid $SERVICE -node capulet-pics \
                -config {pubsub#type urn:xmpp:pubsub-social-feed:gallery:1 pubsub#access_model open}]
            set text [call microblog publish -acc $ROMEO -jid $SERVICE -node capulet-pics -title Hi -comments 0]
            set pic [call microblog publish -acc $ROMEO -jid $SERVICE -node capulet-pics -title Hi \
                -comments 0 -enclosures https://example.local/p.jpg]
            call pubsub delete -acc $ROMEO -jid $SERVICE -node capulet-pics
            list [lindex $made 0] [lindex $text 0] [string match "*gallery*" [lindex $text 1]] [lindex $pic 0]
        } -result {ok error 1 ok}
}
