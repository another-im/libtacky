# XEP-0163 PEP access models against a real server's PEP, for a node of the
# account's own (the shape OMEMO, MDS, bookmarks and avatars rely on): an
# open node is anyone's, a presence node a contact's and never a
# stranger's, a whitelist node the owner's until it names a member, and an
# access model changed later applies at once. test_pubsub_generic.tcl covers
# a service's open node; test_mds.tcl and test_omemo_peers.tcl use
# whitelist and open nodes as a means; here who may read is the subject.
#
# Three accounts no other suite uses (pepa, the owner; pepb, its contact
# both ways; pepc, a stranger; tests/servers/_lib.sh), and nodes named per
# run, deleted in the cleanup.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::pep_access_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A pepa@example.local
    variable B pepb@example.local
    variable C pepc@example.local
    variable Nodes {}
    variable Seq 0

    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::Seq]
        set $var ""
        tacky {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }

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
            if {[clock milliseconds] > $deadline} { error "pepa and pepb never became contacts" }
            after 100 [list set [namespace current]::_tick 1]
            vwait [namespace current]::_tick
        }
    }

    proc cleanup {} {
        variable A
        variable Nodes
        foreach n $Nodes { catch {call pubsub delete -acc $A -node $n} }
        set Nodes {}
        server_tacky_destroy
    }

    # A node of pepa's PEP with $model and one item, "first"; its name.
    proc node {tag model} {
        variable A
        variable Nodes
        set n "urn:example:pep-access:$tag:[clock microseconds]"
        lappend Nodes $n
        set made [call pubsub create -acc $A -node $n -config [dict create \
            pubsub#access_model $model pubsub#persist_items true]]
        if {[lindex $made 0] ne "ok"} { error "$n was not made: [lindex $made 1]" }
        set pub [call pubsub publish -acc $A -node $n -id first -payload {<note xmlns='urn:example'/>}]
        if {[lindex $pub 0] ne "ok"} { error "nothing published to $n: [lindex $pub 1]" }
        return $n
    }

    # What $acc reads of pepa's $node: the item ids, or "refused".
    proc reads {acc node} {
        variable A
        lassign [call pubsub items -acc $acc -jid $A -node $node] ok r
        if {$ok ne "ok"} { return refused }
        lmap i [dict get $r items] { dict get $i id }
    }

    set common {
        -constraints withServer
        -setup { ::test::pep_access_int::setup }
        -cleanup { ::test::pep_access_int::cleanup }
    }

    test pep-access-int-an-open-node-is-anyones \
        {an open node of the account's PEP is read by a contact and a stranger alike} \
        {*}$common \
        -body {
            variable B
            variable C
            set n [node open open]
            list [reads $B $n] [reads $C $n]
        } -result {first first}

    test pep-access-int-a-presence-node-is-a-contacts-not-a-strangers \
        {a presence node is read by a contact subscribed to the owner and refused to a stranger} \
        {*}$common \
        -body {
            variable B
            variable C
            set n [node presence presence]
            list [reads $B $n] [reads $C $n]
        } -result {first refused}

    # Not on Openfire (`notOpenfire`): 5.1.2 answers the member
    # affiliation with a result and keeps refusing the member (closed-node),
    # its member stored as outcast (with_openfire.sh).
    test pep-access-int-a-whitelist-node-is-the-owners-until-a-member-is-named \
        {a whitelist node is refused to a contact until the owner names it a member, and to a stranger throughout} \
        {*}$common -constraints {withServer notPlainOpenfire} \
        -body {
            variable A
            variable B
            variable C
            set n [node whitelist whitelist]
            set before [reads $B $n]
            set aff [call pubsub set_affiliations -acc $A -node $n \
                -affiliations [dict create $B member]]
            list $before [lindex $aff 0] [reads $B $n] [reads $C $n] [reads $A $n]
        } -result {refused ok first refused first}

    test pep-access-int-a-changed-access-model-applies-at-once \
        {a node made open and then set to presence is refused to the stranger who read it a moment before} \
        {*}$common \
        -body {
            variable A
            variable B
            variable C
            set n [node changed open]
            set before [reads $C $n]
            set r [call pubsub set_configuration -acc $A -node $n \
                -values [dict create pubsub#access_model presence]]
            list $before [lindex $r 0] [reads $C $n] [reads $B $n]
        } -result {first ok refused first}
}
