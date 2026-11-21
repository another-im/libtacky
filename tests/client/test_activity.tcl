# Tests for tacky_activity (XEP-0108 User Activity over PEP): publishing and
# clearing our activity, receiving contacts' and our other devices', the
# store across restarts, expiry (https://ns.another.im/pep-expiry/0), and our presence
# status following the activity when there is no mood.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set NS_ACT http://jabber.org/protocol/activity
set NS_MOOD http://jabber.org/protocol/mood

set act_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    foreach who {alice bob} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
    set ::act_events {}
    tacky listen activity <Changed> {apply {{ev} {
        lappend ::act_events [list [dict get $ev -jid] [dict get $ev -activity] \
            [dict get $ev -specific] [dict get $ev -text]]
    }}}
}]

# A notification carrying the <activity/> node $node from $from.
proc act_push {from node} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node http://jabber.org/protocol/activity {
                j item -id current { j #as-is $node }
            }
        }
    }
}

proc act_node {general {specific ""} {text ""}} {
    j activity -ns http://jabber.org/protocol/activity {
        if {$general ne ""} {
            if {$specific ne ""} { j $general { j $specific } } else { j $general }
        }
        if {$text ne ""} { j text -body $text }
    }
}

proc act_last_publish {} {
    foreach iq [lreverse [c.conn get_written]] {
        if {[xsearch $iq pubsub publish -get @node] eq $::NS_ACT} { return $iq }
    }
    return ""
}

proc act_last_fetch {} {
    foreach iq [lreverse [c.conn get_written]] {
        if {[xsearch $iq pubsub items -get @node] eq $::NS_ACT
                && [xsearch $iq -get @type] eq "get"} {
            return $iq
        }
    }
    return ""
}

proc act_answer {iq type {script {}}} {
    c.conn feed [j iq -type $type -id [xsearch $iq -get @id] -from user@test.example.com $script]
    update
}

proc act_last_presence {} {
    foreach st [lreverse [c.conn get_written]] {
        if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq ""
                && [xsearch $st -get @type] eq ""} {
            return $st
        }
    }
    return ""
}

proc act_wait {ms} {
    after $ms {set ::act_tick 1}
    vwait ::act_tick
}

test activity-notify-is-in-our-caps {our caps ask for activity notifications} \
    {*}$act_common -body {
        expr {"http://jabber.org/protocol/activity+notify" in [dict get [c caps own] features]}
    } -result 1

test activity-set-is-the-xeps-example {activity set publishes the XEP's example payload: the general category holding the specific one, then the text; at the default access model} \
    {*}$act_common -body {
        set ::r none
        c activity set -activity relaxing -specific partying -text "My nurse's birthday!" \
            -command {apply {{r} { set ::r [list ok $r] }}}
        set iq [act_last_publish]
        set a [lindex [xsearch $iq pubsub publish item activity -ns $::NS_ACT] 0]
        act_answer $iq result
        list [xsearch $iq pubsub publish item -get @id] [::tacky::core::xml::write $a] \
            [llength [xsearch $iq pubsub publish-options]] $::r \
            [c activity get -jid user@test.example.com] $::act_events
    } -match glob -result {current {<activity xmlns='http://jabber.org/protocol/activity'><relaxing><partying/></relaxing><text>My nurse's birthday!</text></activity>} 0 {ok {}} {jid user@test.example.com activity relaxing specific partying text {My nurse's birthday!} expires 0 received *} {{user@test.example.com relaxing partying {My nurse's birthday!}}}}

test activity-set-general-alone {a general category alone goes out with no child} \
    {*}$act_common -body {
        c activity set -activity having_appointment
        ::tacky::core::xml::write [lindex [xsearch [act_last_publish] pubsub publish item activity] 0]
    } -result {<activity xmlns='http://jabber.org/protocol/activity'><having_appointment/></activity>}

test activity-set-other-under-any-category {`other` is a specific activity under every category} \
    {*}$act_common -body {
        c activity set -activity working -specific other -text "filing taxes"
        set a [lindex [xsearch [act_last_publish] pubsub publish item activity] 0]
        lmap k [dict get [lindex [dict get $a children] 0] children] {dict get $k tag}
    } -result other

test activity-set-refuses-what-the-xep-lacks {no category, an unknown one, or a specific not listed under its category is an error, and nothing is written} \
    {*}$act_common -body {
        set n [llength [c.conn get_written]]
        set r {}
        lappend r [catch {c activity set -text "just text"}]
        lappend r [catch {c activity set -activity napping} e]
        lappend r [string match *XEP-0108* $e]
        lappend r [catch {c activity set -activity eating -specific partying}]
        lappend r [catch {c activity set -activity eating -expires 5}]
        lappend r [expr {[llength [c.conn get_written]] - $n}]
    } -result {1 1 1 1 1 0}

test activity-clear-publishes-an-empty-activity {activity clear publishes an empty <activity/> and forgets ours} \
    {*}$act_common -body {
        c activity set -activity eating -specific having_lunch
        act_answer [act_last_publish] result
        c activity clear
        set iq [act_last_publish]
        set a [lindex [xsearch $iq pubsub publish item activity] 0]
        act_answer $iq result
        list [::tacky::core::xml::write $a] [c activity get -jid user@test.example.com] \
            [lindex $::act_events end]
    } -result {{<activity xmlns='http://jabber.org/protocol/activity'/>} {jid user@test.example.com activity {} specific {} text {} expires 0 received 0} {user@test.example.com {} {} {}}}

test activity-refused-publish-answers-the-error {a refused publish reaches -onerror and stores nothing} \
    {*}$act_common -body {
        set ::err ""
        c activity set -activity working -onerror {apply {{m} { set ::err $m }}}
        act_answer [act_last_publish] error {
            j error -type cancel { j feature-not-implemented -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        list $::err [c activity list] $::act_events
    } -result {{Could not publish the activity: feature-not-implemented} {} {}}

test activity-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused publish is an error <MethodError> naming the method and the account, never silence} \
    {*}$act_common -body {
        set ::got NONE
        set me [method_errors {
            c activity set -activity working -command {apply {{r} { set ::got $r }}}
            act_answer [act_last_publish] error {
                j error -type cancel { j feature-not-implemented -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] [dict get $e -message]
    } -result {NONE 1 activity set user@test.example.com {Could not publish the activity: feature-not-implemented}}

test activity-contact-is-stored-and-announced-once {a contact's activity is kept per bare JID and announced once; the same again is no event} \
    {*}$act_common -body {
        c.conn feed [act_push Alice@Example.com [act_node traveling on_a_train "to Milano"]]
        c.conn feed [act_push alice@example.com [act_node traveling on_a_train "to Milano"]]
        set g [c activity get -jid alice@example.com]
        list [dict get $g activity] [dict get $g specific] [dict get $g text] \
            [expr {[dict get $g received] > 0}] $::act_events
    } -result {traveling on_a_train {to Milano} 1 {{alice@example.com traveling on_a_train {to Milano}}}}

test activity-malformed-input {an unknown category is ignored, a specific not under its category is left out, an oversized text cut, a stranger and a full JID dropped} \
    {*}$act_common -body {
        c.conn feed [act_push alice@example.com [act_node napping]]
        set a [c activity get -jid alice@example.com]
        c.conn feed [act_push alice@example.com [act_node eating partying]]
        set b [c activity get -jid alice@example.com]
        c.conn feed [act_push bob@example.com [j activity -ns $::NS_ACT {
            j working { j nonsense -ns urn:other }
        }]]
        set c2 [c activity get -jid bob@example.com]
        c.conn feed [act_push stranger@example.com [act_node working]]
        c.conn feed [act_push alice@example.com/phone [act_node working]]
        list [dict get $a activity] [dict get $b activity] [dict get $b specific] \
            [dict get $c2 activity] [dict get $c2 specific] \
            [dict get [c activity get -jid stranger@example.com] activity] \
            [dict get [c activity get -jid alice@example.com] activity]
    } -result {{} eating {} working {} {} eating}

test activity-oversized-text-is-cut {a peer's text past 1024 characters is cut there} \
    {*}$act_common -body {
        c.conn feed [act_push bob@example.com [act_node working coding [string repeat x 3000]]]
        string length [dict get [c activity get -jid bob@example.com] text]
    } -result 1024

test activity-empty-retract-purge-clear {an empty <activity/>, a retraction and a purge say there is none} \
    {*}$act_common -body {
        c.conn feed [act_push alice@example.com [act_node working]]
        c.conn feed [act_push alice@example.com [act_node ""]]
        set a [dict get [c activity get -jid alice@example.com] activity]
        c.conn feed [act_push bob@example.com [act_node eating]]
        c.conn feed [j message -from bob@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j purge -node http://jabber.org/protocol/activity
            }
        }]
        list $a [c activity list] [llength $::act_events]
    } -result {{} {} 4}

test activity-list-has-ours-and-contacts {activity list answers every JID with an activity, by JID} \
    {*}$act_common -body {
        c.conn feed [act_push bob@example.com [act_node eating]]
        c.conn feed [act_push alice@example.com [act_node working coding]]
        c.conn feed [act_push user@test.example.com [act_node inactive sleeping]]
        lmap e [c activity list] { list [dict get $e jid] [dict get $e activity] [dict get $e specific] }
    } -result {{alice@example.com working coding} {bob@example.com eating {}} {user@test.example.com inactive sleeping}}

test activity-survives-a-restart {the activities kept are read back by a fresh client on the same store} \
    {*}[tacky_env -mock conn \
        -extra-setup {tacky_store create astore} \
        -extra-cleanup {catch {a2 destroy}; catch {a1 destroy}; astore destroy}] \
    -body {
        tacky_client create a1 -store astore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        a1 roster StoreItem [j item -jid alice@example.com -subscription both]
        a1 configure -jid user@test.example.com/res
        a1.conn feed [act_push alice@example.com [act_node exercising swimming "in the lake"]]
        a1 destroy
        tacky_client create a2 -store astore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        a2 configure -jid user@test.example.com/res
        set g [a2 activity get -jid alice@example.com]
        list [dict get $g activity] [dict get $g specific] [dict get $g text]
    } -result {exercising swimming {in the lake}}

# -- expiry -------------------------------------------------------------------

test activity-expires-goes-out-in-the-payload {-expires adds the https://ns.another.im/pep-expiry/0 element after the text} \
    {*}$act_common -body {
        set secs [expr {[clock seconds] + 600}]
        c activity set -activity working -specific in_a_meeting -expires [expr {$secs * 1000000}]
        set a [lindex [xsearch [act_last_publish] pubsub publish item activity] 0]
        expr {[::tacky::core::xml::write $a] eq "<activity xmlns='http://jabber.org/protocol/activity'><working><in_a_meeting/></working><expires xmlns='https://ns.another.im/pep-expiry/0' at='[clock format $secs -format %Y-%m-%dT%H:%M:%S -gmt 1]Z'/></activity>"}
    } -result 1

test activity-arriving-expired-is-none {a contact's activity past its expiry is no activity} \
    {*}$act_common -body {
        c.conn feed [act_push alice@example.com [j activity -ns $::NS_ACT {
            j working
            j expires -ns https://ns.another.im/pep-expiry/0 -at 2001-01-01T00:00:00Z
        }]]
        list [c activity list] $::act_events
    } -result {{} {}}

test activity-contact-expiry-fires-changed {a contact's activity reads as none at its expiry and <Changed> says so then} \
    {*}$act_common -body {
        set at [FormatTimestampISO [expr {[clock microseconds] + 300000}]]
        c.conn feed [act_push alice@example.com [j activity -ns $::NS_ACT {
            j eating { j having_lunch }
            j expires -ns https://ns.another.im/pep-expiry/0 -at $at
        }]]
        set before [dict get [c activity get -jid alice@example.com] activity]
        act_wait 500
        list $before [dict get [c activity get -jid alice@example.com] activity] $::act_events
    } -result {eating {} {{alice@example.com eating having_lunch {}} {alice@example.com {} {} {}}}}

test activity-own-expiry-clears-the-server-copy {at the expiry the publishing device reads its node and publishes the empty activity} \
    {*}$act_common -body {
        c.conn fire_state connected
        set at [expr {([clock microseconds] + 300000) / 1000 * 1000}]
        c activity set -activity working -expires $at
        act_answer [act_last_publish] result
        act_wait 500
        set fetch [act_last_fetch]
        act_answer $fetch result [list j pubsub -ns http://jabber.org/protocol/pubsub [list \
            j items -node $::NS_ACT [list j item -id current [list j #as-is \
                [j activity -ns $::NS_ACT { j working; j #as-is [pep_expiry_node $at] }]]]]]
        set clear [act_last_publish]
        act_answer $clear result
        list [expr {$fetch ne ""}] \
            [::tacky::core::xml::write [lindex [xsearch $clear pubsub publish item activity] 0]] \
            [c activity list] [c setting get -key activity_expiry_pending]
    } -result {1 {<activity xmlns='http://jabber.org/protocol/activity'/>} {} {}}

# -- the presence status ------------------------------------------------------

test activity-status-follows-when-there-is-no-mood {with no mood our presence status is the activity's text, else its specific or general activity in words} \
    {*}$act_common -body {
        c presence set -show away -follow_mood 1
        c activity set -activity traveling -specific on_a_train
        act_answer [act_last_publish] result
        set a [xsearch [act_last_presence] status -get body]
        c.conn feed [act_push user@test.example.com [act_node having_appointment]]
        set b [xsearch [act_last_presence] status -get body]
        c.conn feed [act_push user@test.example.com [act_node working other "at the desk"]]
        set c3 [xsearch [act_last_presence] status -get body]
        list $a $b $c3 [xsearch [act_last_presence] show -get body]
    } -result {{on a train} {having appointment} {at the desk} away}

test activity-mood-wins-over-activity {a mood's status wins over the activity's; with the mood cleared the activity shows again} \
    {*}$act_common -body {
        c presence set -show available -follow_mood 1
        c.conn feed [act_push user@test.example.com [act_node eating having_lunch]]
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node http://jabber.org/protocol/mood {
                    j item -id current { j mood -ns http://jabber.org/protocol/mood { j happy } }
                }
            }
        }]
        set a [xsearch [act_last_presence] status -get body]
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node http://jabber.org/protocol/mood {
                    j item -id current { j mood -ns http://jabber.org/protocol/mood }
                }
            }
        }]
        list $a [xsearch [act_last_presence] status -get body]
    } -result {happy {having lunch}}

test activity-explicit-status-wins {an explicit status is not overwritten by the activity} \
    {*}$act_common -body {
        c presence set -show dnd -status "do not disturb"
        set n [llength [c.conn get_written]]
        c.conn feed [act_push user@test.example.com [act_node working coding]]
        list [expr {[llength [c.conn get_written]] - $n}] [dict get [c presence own] status]
    } -result {0 {do not disturb}}

# -- kept activities asked again after a sign-in (pubsub keeps) ---------------

# The items get the recheck wrote to $to, "" for none.
proc act_recheck_to {to} {
    foreach iq [lreverse [c.conn get_written]] {
        if {[xsearch $iq pubsub items -get @node] eq $::NS_ACT
                && [xsearch $iq -get @type] eq "get" && [xsearch $iq -get @to] eq $to} {
            return $iq
        }
    }
    return ""
}

# A fresh sign-in whose recheck runs at once; $between runs before it does.
proc act_fresh_ready {{between {}}} {
    set ::tacky_pubsub::RecheckDelayMs 0
    try {
        c bus publish <Ready>
        uplevel #0 $between
        update
    } finally {
        set ::tacky_pubsub::RecheckDelayMs 30000
    }
}

test activity-node-deleted-while-away-is-forgotten {a kept activity whose node is gone after a sign-in (item-not-found, no event while we were away) is forgotten; one whose last item the server pushed meanwhile is not asked (interop #29 wave 3, 0108-1)} \
    {*}$act_common -body {
        c.conn feed [act_push alice@example.com [act_node working writing "x108 r-restart"]]
        c.conn feed [act_push bob@example.com [act_node eating]]
        set ::act_events {}
        act_fresh_ready {
            c.conn feed [act_push bob@example.com [act_node eating]]
        }
        set iq [act_recheck_to alice@example.com]
        set asked [list [xsearch $iq pubsub items -get @max_items] [act_recheck_to bob@example.com]]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from alice@example.com {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        list $asked [dict get [c activity get -jid alice@example.com] activity] \
            [dict get [c status get -jid alice@example.com] source] $::act_events \
            [lmap e [c activity list] { dict get $e jid }]
    } -result {{1 {}} {} {} {{alice@example.com {} {} {}}} bob@example.com}

test activity-recheck-answers {after a sign-in an empty node clears a kept activity, a newer item replaces it, and a refusal other than item-not-found keeps it} \
    {*}$act_common -body {
        c roster StoreItem [j item -jid carol@example.com -subscription both]
        c.conn feed [act_push alice@example.com [act_node working]]
        c.conn feed [act_push bob@example.com [act_node eating]]
        c.conn feed [act_push carol@example.com [act_node relaxing]]
        act_fresh_ready
        c.conn feed [j iq -type result -id [xsearch [act_recheck_to alice@example.com] -get @id] \
            -from alice@example.com {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node http://jabber.org/protocol/activity
            }
        }]
        c.conn feed [j iq -type result -id [xsearch [act_recheck_to bob@example.com] -get @id] \
            -from bob@example.com {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node http://jabber.org/protocol/activity {
                    j item -id current { j #as-is [act_node drinking having_tea] }
                }
            }
        }]
        c.conn feed [j iq -type error -id [xsearch [act_recheck_to carol@example.com] -get @id] \
            -from carol@example.com {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        lmap e [c activity list] { list [dict get $e jid] [dict get $e activity] [dict get $e specific] }
    } -result {{bob@example.com drinking having_tea} {carol@example.com relaxing {}}}

test activity-no-recheck-on-an-adopted-stream {an adopted stream's <Ready> asks nothing again (the call tier had the session's pushes)} \
    {*}$act_common -body {
        c.conn feed [act_push alice@example.com [act_node working]]
        set n [llength [c.conn get_written]]
        set ::tacky_pubsub::RecheckDelayMs 0
        try {
            c AdoptedReady
            update
        } finally {
            set ::tacky_pubsub::RecheckDelayMs 30000
        }
        list [act_recheck_to alice@example.com] [dict get [c activity get -jid alice@example.com] activity]
    } -result {{} working}
