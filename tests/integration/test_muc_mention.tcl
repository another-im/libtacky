# XEP-0452 MUC Mention Notifications against Prosody 13 with the community
# mod_muc_mention_notifications (muc.tcl's OnMentionNotification): romeo's
# room makes juliet a member, juliet keeps the room as a bookmark without
# being in it, romeo mentions her by a XEP-0372 reference, and the room's
# forwarded copy reaches her as message <Mentioned>. ejabberd 26.09 has no
# such module, nor have Openfire 5.1.2 (`notOpenfire`) and MongooseIM
# 6.10.0 (`notMongoose`), so the suite is Prosody's.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_mention_int {
    variable HOST "example.local"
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
        # Signed in and caught up within the suites' budget: on a rig that has
        # run the whole tree (one rig, as make test-tacky-prosody runs it) the
        # first catch-up takes longer than wait_events' ten seconds
        # (2026-11-07).
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local}
            {message <CatchupDone> -acc juliet@example.local}
        } 30000
    }

    proc cleanup {} { catch {tacky destroy} }

    set common {
        -constraints {withServer notEjabberd notOpenfire notMongoose}
        -setup { ::test::muc_mention_int::setup }
        -cleanup { ::test::muc_mention_int::cleanup }
    }

    test muc-mention-int-a-mention-reaches-a-member-who-is-out \
        {romeo mentions juliet, a member who keeps the room but is not in it, and she is told by <Mentioned>} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set room "mmn-[clock microseconds]@conference.example.local"
            set c [tacky client $ROMEO]
            set var [namespace current]::joined[incr [namespace current]::_n]
            set tag [tacky listen muc <Joined> -acc $ROMEO -jid $room [list apply {{v a} { set $v 1 }} $var]]
            $c muc join -jid $room -nick romeo
            wait_var $var 10000
            tacky unlisten $tag
            wait_call $c muc create_instant -jid $room
            wait_call $c muc affiliation -jid $room -target $JULIET -affiliation member
            wait_call tacky bookmarks item -acc $JULIET -jid $room -name Room -autojoin 0 -nick juliet
            set got [namespace current]::got[incr [namespace current]::_n]
            set tag [tacky listen message <Mentioned> -acc $JULIET [list apply {{v a} { set $v $a }} $got]]
            $c conn writeImmediate [j message -type groupchat -to $room -id mmn-1 {
                j body -body "juliet: look"
                j reference -ns urn:xmpp:reference:0 -type mention -begin 0 -end 6 \
                    -uri xmpp:juliet@example.local
            }]
            try { wait_var $got 10000 } finally { tacky unlisten $tag }
            set a [set $got]
            list [dict get $a -jid] [dict get $a -nick] [dict get $a -body] [expr {[dict get $a -id] ne ""}]
        } -match glob -result {mmn-*@conference.example.local romeo {juliet: look} 1}
}
