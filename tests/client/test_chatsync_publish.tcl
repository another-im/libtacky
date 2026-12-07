# Tests for chatsync.tcl's publish answers: a refused publish of the private
# mute node is logged with its condition, never raised, and leaves the local
# state as it was. The account comes up with an OMEMO identity.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_MUTE https://ns.another.im/mute/0

proc csp_log {record} {
    lappend ::csp_log [dict get $record -text]
}

set csp_env [tacky_env -mock conn -own-pep 1 -account $acc -bound-jid $acc/res -extra-setup {
    set ::csp_log {}
    set ::csp_savedLogproc [jlog cget -logproc]
    set ::csp_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc csp_log -defaultlevel debug
    ::drafts_h::up $::_client $::acc res
    $::_client conn clear
    set ::csp_log {}
} -extra-cleanup {
    jlog configure -logproc $::csp_savedLogproc -defaultlevel $::csp_savedLevel
    ::drafts_h::cleanup
    unset -nocomplain ::csp_log ::csp_savedLogproc ::csp_savedLevel
}]

# The last iq written that publishes to or retracts from $node.
proc csp_iq {node} {
    set found ""
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $node
                || [xsearch $st pubsub retract -get @node] eq $node} {
            set found $st
        }
    }
    return $found
}

proc csp_answer {iq type {condition ""}} {
    if {$type eq "result"} {
        $::_client conn feed [j iq -type result -id [xsearch $iq -get @id]]
        return
    }
    $::_client conn feed [j iq -type error -id [xsearch $iq -get @id] {
        j error -type cancel {
            if {$condition ne ""} {
                j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
    }]
}

proc csp_logged {pattern} {
    llength [lsearch -all -glob $::csp_log $pattern]
}

test chatsync-mute-publish-refused-is-logged {a refused mute-list publish is logged as mutes} \
    {*}$csp_env \
    -body {
        tacky chatsync Mute -acc $acc -jid bob@example.com
        set iq [csp_iq $NS_MUTE]
        csp_answer $iq error forbidden
        list [xsearch $iq pubsub publish item encrypted -get @type] \
             [csp_logged "chatsync: could not publish mutes: forbidden"]
    } -result {https://ns.another.im/sealed/1 1}

# The account's disco#info answered "no PEP here".
proc csp_no_pep {} {
    $::_client pubsub OnOwnInfo [j iq -type error {
        j error -type cancel {
            j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }]
}
