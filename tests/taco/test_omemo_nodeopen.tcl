# Widening a node published bare (omemo.tcl MakeNodeOpen): on a server that
# refused publish-options the keys sit at the default access model, readable
# only by presence subscribers, so the node's configuration is fetched and,
# unless it is open already, submitted back with pubsub#access_model=open.
# Also the `handle` accessor the other suites read the library through.
#
# The harness (omemo_harness.tcl) plays the client; this file answers the
# configuration IQs itself, since the fake server always reports "open".
package require tcltest
namespace import ::tcltest::*
package require tacky::omemoharness

namespace eval ::test::omnode {
    variable JULIET juliet@capulet.lit/balcony
    variable JBARE  juliet@capulet.lit
    variable NODE   urn:xmpp:omemo:2:devices
    variable OWNER  http://jabber.org/protocol/pubsub#owner
}

set common [list -setup {
    omemo_fake_server create srv
    omemo_test_client create c -jid $::test::omnode::JULIET
    set ::omnode_log {}
    set ::omnode_sink [jlog cget -logproc]
    jlog configure -logproc {apply {{opts} {lappend ::omnode_log $opts}}}
} -cleanup {
    jlog configure -logproc $::omnode_sink
    catch {c destroy}
    catch {srv destroy}
    unset -nocomplain ::omnode_log ::omnode_sink
}]

# Bring juliet up against the fake server and forget what that wrote.
proc ::test::omnode::up {} {
    c ready
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer c $::test::omnode::JBARE] == 0} { update; break }
    }
    c clear
}

proc ::test::omnode::last_iq {} { lindex [c written] end }

# The owner configuration form for $node, with $fields as {var value ...}.
proc ::test::omnode::config_result {id node fields} {
    j iq -from $::test::omnode::JBARE -type result -id $id {
        j pubsub -ns $::test::omnode::OWNER {
            j configure -node $node {
                j x -ns jabber:x:data -type form {
                    j field -var FORM_TYPE -type hidden {
                        j value -body http://jabber.org/protocol/pubsub#node_config
                    }
                    foreach {var value} $fields {
                        j field -var $var -type text-single { j value -body $value }
                    }
                }
            }
        }
    }
}

proc ::test::omnode::error_result {id condition} {
    j iq -from $::test::omnode::JBARE -type error -id $id {
        j error -type cancel { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }
}

proc ::test::omnode::warnings {} {
    lmap o $::omnode_log {
        if {[dict get $o -level] ne "warning"} continue
        dict get $o -text
    }
}

# -- handle ---------------------------------------------------------------------

test omemo-handle-appears-at-ready {handle is empty before the identity exists and names the library's account after} \
    {*}$common -body {
        set before [c omemo handle]
        ::test::omnode::up
        set h [c omemo handle]
        list $before [expr {$h ne ""}] [expr {[tacky::omemo::device_id $h] == [c omemo device_id]}]
    } -result {{} 1 1}

# -- MakeNodeOpen -------------------------------------------------------------------

test omemo-make-node-open-asks-for-the-configuration {MakeNodeOpen fetches the node's owner configuration} \
    {*}$common -body {
        ::test::omnode::up
        c omemo MakeNodeOpen $::test::omnode::NODE
        set iq [::test::omnode::last_iq]
        list [xsearch $iq -get @type] [xsearch $iq pubsub -get ns] \
            [xsearch $iq pubsub configure -get @node] [llength [c written]]
    } -result [list get $::test::omnode::OWNER $::test::omnode::NODE 1]

test omemo-make-node-open-widens-a-closed-node {a node at access_model=presence is submitted back as open, the other settings kept} \
    {*}$common -body {
        ::test::omnode::up
        c omemo MakeNodeOpen $::test::omnode::NODE
        set get [::test::omnode::last_iq]
        c feed [::test::omnode::config_result [xsearch $get -get @id] $::test::omnode::NODE \
            {pubsub#access_model presence pubsub#max_items 1}]
        set set [::test::omnode::last_iq]
        set x [lindex [xsearch $set pubsub configure x] 0]
        list [llength [c written]] [xsearch $set -get @type] [xsearch $set pubsub configure -get @node] \
            [xsearch $x -get @type] \
            [xsearch $x field @var pubsub#access_model value -get body] \
            [xsearch $x field @var pubsub#max_items value -get body]
    } -result [list 2 set $::test::omnode::NODE submit open 1]

test omemo-make-node-open-leaves-an-open-node {a node already open is left alone: nothing is submitted} \
    {*}$common -body {
        ::test::omnode::up
        c omemo MakeNodeOpen $::test::omnode::NODE
        set get [::test::omnode::last_iq]
        c feed [::test::omnode::config_result [xsearch $get -get @id] $::test::omnode::NODE \
            {pubsub#access_model open}]
        list [llength [c written]] [::test::omnode::warnings]
    } -result {1 {}}

test omemo-make-node-open-fetch-rejected {a refused configuration fetch submits nothing and says so in the log} \
    {*}$common -body {
        ::test::omnode::up
        c omemo MakeNodeOpen $::test::omnode::NODE
        set get [::test::omnode::last_iq]
        c feed [::test::omnode::error_result [xsearch $get -get @id] forbidden]
        list [llength [c written]] [::test::omnode::warnings]
    } -result [list 1 [list "$::test::omnode::NODE config fetch rejected (forbidden)"]]

test omemo-make-node-open-without-a-form {an answer that carries no form submits nothing and says the access model was left alone} \
    {*}$common -body {
        ::test::omnode::up
        c omemo MakeNodeOpen $::test::omnode::NODE
        set get [::test::omnode::last_iq]
        c feed [j iq -from $::test::omnode::JBARE -type result -id [xsearch $get -get @id] {
            j pubsub -ns $::test::omnode::OWNER { j configure -node $::test::omnode::NODE }
        }]
        list [llength [c written]] [::test::omnode::warnings]
    } -result [list 1 [list "$::test::omnode::NODE config carries no form; access model left alone"]]

test omemo-make-node-open-without-the-field {a form that offers no access_model field submits nothing and says so} \
    {*}$common -body {
        ::test::omnode::up
        c omemo MakeNodeOpen $::test::omnode::NODE
        set get [::test::omnode::last_iq]
        c feed [::test::omnode::config_result [xsearch $get -get @id] $::test::omnode::NODE \
            {pubsub#max_items 1}]
        list [llength [c written]] [::test::omnode::warnings]
    } -result [list 1 [list "$::test::omnode::NODE config offers no access_model field"]]

test omemo-node-opened-ack-is-quiet {the server accepting the widened configuration leaves no warning} \
    {*}$common -body {
        ::test::omnode::up
        c omemo MakeNodeOpen $::test::omnode::NODE
        c feed [::test::omnode::config_result [xsearch [::test::omnode::last_iq] -get @id] \
            $::test::omnode::NODE {pubsub#access_model presence}]
        c feed [j iq -from $::test::omnode::JBARE -type result -id [xsearch [::test::omnode::last_iq] -get @id]]
        list [llength [c written]] [::test::omnode::warnings]
    } -result {2 {}}

test omemo-node-opened-rejection-is-logged {the server refusing access_model=open is a warning naming the node and the condition} \
    {*}$common -body {
        ::test::omnode::up
        c omemo MakeNodeOpen $::test::omnode::NODE
        c feed [::test::omnode::config_result [xsearch [::test::omnode::last_iq] -get @id] \
            $::test::omnode::NODE {pubsub#access_model presence}]
        c feed [::test::omnode::error_result [xsearch [::test::omnode::last_iq] -get @id] not-acceptable]
        ::test::omnode::warnings
    } -result [list "$::test::omnode::NODE access_model=open rejected (not-acceptable)"]
