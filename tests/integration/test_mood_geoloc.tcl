# XEP-0107 User Mood and XEP-0080 User Location against a real server's PEP:
# a contact receives our mood and sees it as our presence status; a location
# reaches the JIDs of the allowed list and no one else, a JID taken off the
# list hears and reads nothing more, and stopping it is heard.
#
# Three accounts, each subscribed both ways to romeo: juliet (allowed to read
# romeo's location in the tests that say so) and test (never allowed).
#
# ejabberd 26.09 tells a whitelist node's readers only by subscription, so
# juliet reads romeo's node with `geoloc fetch` first, which subscribes her;
# Prosody 13 notifies her through +notify as well. Taking a reader off
# deletes the node (ejabberd keeps delivering to a subscription after the
# affiliation goes to none or outcast), which the removal test checks.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::moodgeo_int {

    variable HOST "example.local"
    variable TIMEOUT 10000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable OTHER "test@example.local"
    variable NS_GEO http://jabber.org/protocol/geoloc

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable OTHER
        variable HOST
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account add -acc $OTHER -password testpass -domain $HOST -username test
        set seen [expect_events [list \
            [list presence <Changed> -acc $JULIET -jid $ROMEO] \
            [list presence <Changed> -acc $OTHER -jid $ROMEO]]]
        foreach a [list $ROMEO $JULIET $OTHER] { tacky account enable -acc $a }
        wait_events [lmap a [list $ROMEO $JULIET $OTHER] {
            list conn <State> -acc $a -state connected
        }]
        foreach a [list $JULIET $OTHER] { server_befriend $ROMEO $a }
        wait_expected $seen
        # romeo's session must hold each contact's caps for his mood and
        # location to reach them by +notify (helpers.tcl).
        foreach a [list $JULIET $OTHER] { server_resend_presence $ROMEO $a }
        # Our own PEP features, which the location's privacy gate reads.
        set deadline [expr {[clock milliseconds] + 5000}]
        while {[[tacky client $ROMEO] pubsub ownFeature \
                    http://jabber.org/protocol/pubsub#publish-options] eq "unknown"} {
            if {[clock milliseconds] > $deadline} { error "romeo's PEP features never came" }
            after 50 {set ::moodgeo_tick 1}; vwait ::moodgeo_tick
        }
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    # Run a request with -command/-onerror and wait for it: its result, or an
    # error with its message.
    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::_n]
        set $var ""
        tacky {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        lassign [set $var] status r
        if {$status ne "ok"} { error $r }
        return $r
    }
    variable _n 0

    # Wait at most $ms for an event; "" when none came.
    proc maybe_event {spec script {ms 3000}} {
        set var [namespace current]::_ev[incr [namespace current]::_n]
        set $var ""
        set tag [tacky listen {*}$spec [list apply {{var a} { set $var $a }} $var]]
        uplevel 1 $script
        catch {wait_var $var $ms}
        tacky unlisten $tag
        set got [set $var]
        return [expr {$got eq "\x00TIMEOUT" ? "" : $got}]
    }

    # An items fetch of romeo's location node by $who: ok or the error's
    # condition.
    proc fetch_location {who} {
        variable ROMEO
        variable NS_GEO
        set var [namespace current]::_f[incr [namespace current]::_n]
        set $var ""
        [tacky client $who] iq request -type get -to $ROMEO -payload [j pubsub \
            -ns http://jabber.org/protocol/pubsub [list j items -node $NS_GEO]] \
            -command [list apply {{var st} {
                if {[xsearch $st -get @type] eq "result"} {
                    set $var [list ok [llength [xsearch $st pubsub items item geoloc lat]]]
                } else {
                    set $var [list error [dict get [stanza_error $st] condition]]
                }
            }} $var]
        wait_var $var 10000
        return [set $var]
    }

    set common {
        -constraints withServer
        -setup { ::test::moodgeo_int::setup }
        -cleanup { ::test::moodgeo_int::cleanup }
    }

    test mood-int-contact-receives-the-mood-and-the-status {romeo's mood reaches juliet as a mood and as romeo's presence status} {*}$common -body {
        variable ROMEO
        variable JULIET
        set text "integration [clock microseconds]"
        set seen [expect_events [list \
            [list mood <Changed> -acc $JULIET -jid $ROMEO -text $text] \
            [list presence <Changed> -acc $JULIET -jid $ROMEO -status $text]]]
        call mood set -acc $ROMEO -mood happy -text $text
        wait_expected $seen
        set m [tacky mood get -acc $JULIET -jid $ROMEO]
        list [dict get $m mood] [expr {[dict get $m text] eq $text}] \
            [expr {[dict get [tacky presence get -acc $JULIET -jid $ROMEO] status] eq $text}]
    } -result {happy 1 1}

    test mood-int-clear-is-heard {romeo's cleared mood empties juliet's copy and romeo's status} {*}$common -body {
        variable ROMEO
        variable JULIET
        call mood set -acc $ROMEO -mood calm -text "before the clear"
        set seen [expect_events [list [list mood <Changed> -acc $JULIET -jid $ROMEO -mood ""]]]
        call mood clear -acc $ROMEO
        wait_expected $seen
        list [dict get [tacky mood get -acc $JULIET -jid $ROMEO] mood] \
            [dict get [tacky presence own -acc $ROMEO] status]
    } -result {{} {}}

    # Not on MongooseIM (these two): mod_pubsub_old pushes a PEP item to
    # every presence subscriber whose caps say +notify, whatever the node's
    # access model (broadcast_stanza's implicit presence subscriptions read
    # no access_model), so test, never on the list, hears the location;
    # a reader's fetch is refused as it should be.
    #
    # Not on Openfire (all three geoloc tests, `notOpenfire`): its owner
    # affiliation change (PubSubEngine.modifyNodeAffiliations) knows only
    # owner, publisher and none and stores any other value as outcast, so
    # the whitelist's <affiliation affiliation='member' jid='juliet@...'/>
    # reads back as affiliation='outcast' and juliet's fetch is refused
    # with <not-allowed/><closed-node/>.
    test geoloc-int-the-allowed-reader-receives-and-no-one-else {a location reaches juliet, on the allowed list, live after her fetch, and never test, whose fetch is refused} {*}$common -constraints {withServer notMongoose notPlainOpenfire} -body {
        variable ROMEO
        variable JULIET
        variable OTHER
        call geoloc set_allowed -acc $ROMEO -jids [list $JULIET]
        call geoloc publish -acc $ROMEO -lat 45.4642 -lon 9.19 -accuracy 30 -text Milano
        set fetched [call geoloc fetch -acc $JULIET -jid $ROMEO]
        set refused [call geoloc fetch -acc $OTHER -jid $ROMEO]
        set other [maybe_event [list geoloc <Changed> -acc $OTHER -jid $ROMEO -active 1] {
            set seen [expect_events [list [list geoloc <Changed> -acc $JULIET -jid $ROMEO -lat 45.5]]]
            call geoloc publish -acc $ROMEO -lat 45.5 -lon 9.2 -text Milano
            wait_expected $seen
        }]
        list [dict get $fetched active] [dict get $fetched lat] [dict get $fetched text] \
            [dict get $refused active] $other \
            [dict get [tacky geoloc get -acc $JULIET -jid $ROMEO] lat] \
            [dict get [tacky geoloc get -acc $OTHER -jid $ROMEO] active] \
            [lindex [fetch_location $OTHER] 0]
    } -result {1 45.4642 Milano 0 {} 45.5 0 error}

    test geoloc-int-a-reader-taken-off-hears-and-reads-nothing-more {after set_allowed drops juliet, subscribed by her fetch, she hears no new location and her read is refused} {*}$common -constraints {withServer notMongoose notPlainOpenfire} -body {
        variable ROMEO
        variable JULIET
        call geoloc set_allowed -acc $ROMEO -jids [list $JULIET]
        call geoloc publish -acc $ROMEO -lat 1.5 -lon 2.5
        set before [dict get [call geoloc fetch -acc $JULIET -jid $ROMEO] active]
        call geoloc set_allowed -acc $ROMEO -jids {}
        set heard [maybe_event [list geoloc <Changed> -acc $JULIET -jid $ROMEO -active 1] {
            call geoloc publish -acc $ROMEO -lat 3.5 -lon 4.5
        } 4000]
        list $before $heard [lindex [fetch_location $JULIET] 0] \
            [dict get [call geoloc fetch -acc $JULIET -jid $ROMEO] active]
    } -result {1 {} error 0}

    # Interop C9: Prosody 13 pushes the owner its own node's <delete/>
    # event, before the delete's result, which read as a stop: the
    # location was forgotten and never published again.
    test geoloc-int-a-reader-taken-off-leaves-the-sharing-going {taking one reader off deletes the node and publishes afresh: the location stays ours and the reader left on reads it} {*}$common -constraints {withServer notMongoose notPlainOpenfire} -body {
        variable ROMEO
        variable JULIET
        variable OTHER
        call geoloc set_allowed -acc $ROMEO -jids [list $JULIET $OTHER]
        call geoloc publish -acc $ROMEO -lat 7.5 -lon 8.5
        call geoloc set_allowed -acc $ROMEO -jids [list $JULIET]
        # The fresh publish follows set_allowed's answer: wait for it.
        set f {active 0}
        for {set i 0} {$i < 40 && ![dict get $f active]} {incr i} {
            after 250
            update
            set f [call geoloc fetch -acc $JULIET -jid $ROMEO]
        }
        list [dict get [tacky geoloc get -acc $ROMEO -jid $ROMEO] active] \
            [dict get $f active] [dict get $f lat] [lindex [fetch_location $OTHER] 0]
    } -result {1 1 7.5 error}

    # Not on Openfire: member stored as outcast, see above.
    test geoloc-int-stop-is-heard {romeo stopping his location is heard by juliet as inactive} {*}$common -constraints {withServer notPlainOpenfire} -body {
        variable ROMEO
        variable JULIET
        call geoloc set_allowed -acc $ROMEO -jids [list $JULIET]
        call geoloc publish -acc $ROMEO -lat 3.5 -lon 4.5
        call geoloc fetch -acc $JULIET -jid $ROMEO
        set seen [expect_events [list [list geoloc <Changed> -acc $JULIET -jid $ROMEO -active 0]]]
        call geoloc stop -acc $ROMEO
        wait_expected $seen
        dict get [tacky geoloc get -acc $JULIET -jid $ROMEO] active
    } -result 0

    # interop#1 S8: set_allowed {}, set_allowed [juliet] and stop called back
    # to back, none awaited but the stop: the list changes' republish of the
    # location must not land after the stop. Not on MongooseIM or Openfire,
    # as the reader tests above.
    test geoloc-int-stop-after-list-changes-is-the-last-word {a stop called right after two list changes is what juliet reads a while later, never the location it stopped} {*}$common -constraints {withServer notMongoose notPlainOpenfire} -body {
        variable ROMEO
        variable JULIET
        call geoloc set_allowed -acc $ROMEO -jids [list $JULIET]
        call geoloc publish -acc $ROMEO -lat 12.3456 -lon 7.5
        set before [dict get [call geoloc fetch -acc $JULIET -jid $ROMEO] active]
        tacky geoloc set_allowed -acc $ROMEO -jids {} -command {} -onerror {}
        tacky geoloc set_allowed -acc $ROMEO -jids [list $JULIET] -command {} -onerror {}
        call geoloc stop -acc $ROMEO
        after 4000 {set ::moodgeo_tick 1}; vwait ::moodgeo_tick
        list $before [fetch_location $JULIET] \
            [dict get [call geoloc fetch -acc $JULIET -jid $ROMEO] active]
    } -result {1 {ok 0} 0}
}
