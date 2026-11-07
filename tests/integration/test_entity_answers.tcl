# What this client answers about itself, asked over a real server by a
# contact, by a stranger and by its own account: XEP-0092 software version
# (kept private by default; at software_version_private 0 told to a contact,
# never to a stranger), XEP-0202 entity time (a contact's and our own, not a
# stranger's), XEP-0199 ping (anyone's, it tells nothing), and XEP-0030
# disco#info of the client (its caps node, ping among the features) and of
# the account's own bare JID (the server's PEP answering for it). caps.tcl's
# MayKnowVersion/MayTellVersion and disco.tcl's served answers had only
# in-process peers until now; here the iq comes through the server, from
# the address it stamps.
#
# Three accounts no other suite uses (answera, the one asked; answerb, its
# contact both ways; answerc, a stranger to it; tests/servers/_lib.sh).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::entity_answers_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A answera@example.local
    variable B answerb@example.local
    variable C answerc@example.local
    variable Seq 0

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

    # A raw iq of $acc: {type stanza}.
    proc iq {acc type to payload} {
        variable TIMEOUT
        set v [namespace current]::_iq[incr [namespace current]::Seq]
        set $v ""
        [c $acc] iq request -type $type -to $to -payload $payload \
            -command [list apply {{v s} { set $v $s }} $v]
        wait_var $v $TIMEOUT
        set s [set $v]
        list [xsearch $s -get @type] $s
    }

    proc c {acc} { tacky client $acc }
    proc full {acc} { [c $acc] cget -jid }

    proc setup {} {
        variable HOST
        variable A
        variable B
        variable C
        variable TIMEOUT
        server_tacky
        foreach acc [list $A $B $C] {
            set user [jid username $acc]
            tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
            tacky account enable -acc $acc
        }
        wait_events [lmap acc [list $A $B $C] { list message <CatchupDone> -acc $acc -jid "" }] 30000
        if {[tacky roster subscription -acc $A -jid $B] ne "both"} {
            server_befriend $A $B
        }
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while {[tacky roster subscription -acc $A -jid $B] ne "both"} {
            if {[clock milliseconds] > $deadline} { error "answera and answerb never became contacts" }
            after 100 [list set [namespace current]::_tick 1]
            vwait [namespace current]::_tick
        }
    }

    proc cleanup {} {
        catch {tacky setting set -key software_version_private -value ""}
        server_tacky_destroy
    }

    set common {
        -constraints withServer
        -setup { ::test::entity_answers_int::setup }
        -cleanup { ::test::entity_answers_int::cleanup }
    }

    test entity-answers-int-the-version-is-private-by-default \
        {unset, software_version_private keeps the version from a contact too} \
        {*}$common \
        -body {
            variable A
            variable B
            lassign [iq $B get [full $A] [j query -ns jabber:iq:version]] type s
            list $type [xsearch $s error * -get tag]
        } -result {error service-unavailable}

    test entity-answers-int-the-version-is-told-to-a-contact-not-a-stranger \
        {at software_version_private 0 a contact is told the name and version and no OS; a stranger is refused} \
        {*}$common \
        -body {
            variable A
            variable B
            variable C
            tacky setting set -key software_version_private -value 0
            lassign [iq $B get [full $A] [j query -ns jabber:iq:version]] type s
            set name [xsearch $s query name -get body]
            set os [llength [xsearch $s query os]]
            lassign [iq $C get [full $A] [j query -ns jabber:iq:version]] strangerType t
            list $type [expr {$name ne ""}] $os $strangerType [xsearch $t error * -get tag]
        } -result {result 1 0 error service-unavailable}

    test entity-answers-int-the-time-is-a-contacts-not-a-strangers \
        {a contact reads our XEP-0202 time, close to its own clock; a stranger is refused} \
        {*}$common \
        -body {
            variable A
            variable B
            variable C
            lassign [call [c $B] caps time -to [full $A]] ok t
            lassign [call [c $C] caps time -to [full $A]] strangerOk
            list $ok [expr {abs([dict get $t offset_ms]) < 60000}] \
                [regexp {^[+-]\d\d:\d\d$} [dict get $t tzo]] $strangerOk
        } -result {ok 1 1 error}

    test entity-answers-int-our-own-account-is-told-the-time \
        {the account's own address asks the time and is answered, as any of its resources would be} \
        {*}$common \
        -body {
            variable A
            lassign [call [c $A] caps time -to [full $A]] ok t
            list $ok [dict exists $t utc]
        } -result {ok 1}

    test entity-answers-int-a-strangers-ping-is-answered \
        {a ping is answered whoever sends it, a stranger too, and the server answers ours} \
        {*}$common \
        -body {
            variable A
            variable C
            variable HOST
            lassign [iq $C get [full $A] [j ping -ns urn:xmpp:ping]] stranger
            lassign [iq $A get $HOST [j ping -ns urn:xmpp:ping]] server
            list $stranger $server
        } -result {result result}

    test entity-answers-int-a-contact-reads-our-disco-info \
        {a contact's disco#info of our full JID names us a client and lists ping, version and time, and the caps node answers alike} \
        {*}$common \
        -body {
            variable A
            variable B
            lassign [iq $B get [full $A] [j query -ns http://jabber.org/protocol/disco#info]] type s
            set features [lmap f [xsearch $s query feature] { xsearch $f -get @var }]
            set category [xsearch $s query identity -get @category]
            list $type [lindex $category 0] \
                [expr {"urn:xmpp:ping" in $features}] \
                [expr {"jabber:iq:version" in $features}] \
                [expr {"urn:xmpp:time" in $features}] \
                [expr {"http://jabber.org/protocol/disco#info" in $features}]
        } -result {result client 1 1 1 1}

    test entity-answers-int-our-bare-jid-is-the-servers-to-answer \
        {disco#info of our own bare JID is answered by the server for the account: a registered account with PEP} \
        {*}$common \
        -body {
            variable A
            lassign [iq $A get $A [j query -ns http://jabber.org/protocol/disco#info]] type s
            set ids [lmap i [xsearch $s query identity] {
                list [xsearch $i -get @category] [xsearch $i -get @type]
            }]
            set features [lmap f [xsearch $s query feature] { xsearch $f -get @var }]
            list $type [expr {{account registered} in $ids}] \
                [expr {{pubsub pep} in $ids}] \
                [expr {"http://jabber.org/protocol/pubsub#publish-options" in $features}]
        } -result {result 1 1 1}
}
