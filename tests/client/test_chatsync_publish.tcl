# Tests for chatsync.tcl's publish answers: a refused publish or retract of
# the private mute and draft nodes is logged with its condition, never
# raised, and leaves the local state as it was. The account comes up with an
# OMEMO identity, without which a draft is never published at all
# (test_drafts_sealed.tcl).
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_DRAFT https://ns.another.im/drafts/0
set NS_MUTE https://ns.another.im/mute/0

proc csp_log {record} {
    lappend ::csp_log [dict get $record -text]
}

set csp_env [tacky_env -mock conn -account $acc -bound-jid $acc/res -extra-setup {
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

test chatsync-draft-publish-refused-is-logged {a refused draft publish is logged with the chat and the condition, and the draft stays} \
    {*}$csp_env \
    -body {
        tacky chatsync Draft -acc $acc -jid bob@example.com -text hello
        csp_answer [csp_iq $NS_DRAFT] error not-allowed
        list [csp_logged "chatsync: could not publish draft bob@example.com: not-allowed"] \
             [dict get [tacky chatsync Drafts -acc $acc] bob@example.com text]
    } -result {1 hello}

test chatsync-draft-retract-refused-is-logged {a refused draft retraction is logged as a retract} \
    {*}$csp_env \
    -body {
        tacky chatsync Draft -acc $acc -jid bob@example.com -text hello
        csp_answer [csp_iq $NS_DRAFT] result
        tacky chatsync Draft -acc $acc -jid bob@example.com -text ""
        set iq [csp_iq $NS_DRAFT]
        csp_answer $iq error item-not-found
        list [llength [xsearch $iq pubsub retract]] \
             [csp_logged "chatsync: could not publish retract bob@example.com: item-not-found"] \
             [dict exists [tacky chatsync Drafts -acc $acc] bob@example.com]
    } -result {1 1 0}

test chatsync-mute-publish-refused-is-logged {a refused mute-list publish is logged as mutes} \
    {*}$csp_env \
    -body {
        tacky chatsync Mute -acc $acc -jid bob@example.com
        set iq [csp_iq $NS_MUTE]
        csp_answer $iq error forbidden
        list [xsearch $iq pubsub publish item encrypted -get @type] \
             [csp_logged "chatsync: could not publish mutes: forbidden"]
    } -result {https://ns.another.im/sealed/1 1}

test chatsync-publish-refused-without-condition {an error answer naming no condition is logged as unknown} \
    {*}$csp_env \
    -body {
        tacky chatsync Draft -acc $acc -jid bob@example.com -text hi
        csp_answer [csp_iq $NS_DRAFT] error
        csp_logged "chatsync: could not publish draft bob@example.com: unknown"
    } -result {1}

test chatsync-publish-accepted-logs-nothing {an accepted publish logs no failure} \
    {*}$csp_env \
    -body {
        tacky chatsync Draft -acc $acc -jid bob@example.com -text hi
        csp_answer [csp_iq $NS_DRAFT] result
        csp_logged "chatsync: could not publish*"
    } -result {0}

test chatsync-private-nodes-are-not-written-without-publish-options \
    {XEP-0223: once the account says it has PEP but no publish-options, neither a draft nor the mute list is published, and the refusal is logged} \
    {*}$csp_env \
    -body {
        $::_client pubsub OnOwnInfo [j iq -type result {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category pubsub -type pep
            }
        }]
        $::_client conn clear
        tacky chatsync Draft -acc $acc -jid bob@example.com -text hi
        tacky chatsync Mute -acc $acc -jid bob@example.com
        update
        list [csp_iq $NS_DRAFT] [csp_iq $NS_MUTE] \
            [csp_logged "chatsync: could not publish draft bob@example.com: feature-not-implemented"] \
            [dict exists [tacky chatsync Drafts -acc $acc] bob@example.com]
    } -result {{} {} 1 1}

test chatsync-draft-publish-carries-private-options \
    {a draft goes out with the whitelist, persistent publish-options} \
    {*}$csp_env \
    -body {
        tacky chatsync Draft -acc $acc -jid bob@example.com -text hi
        set iq [csp_iq $NS_DRAFT]
        list [xsearch $iq pubsub publish-options x field @var pubsub#access_model value -get body] \
            [xsearch $iq pubsub publish-options x field @var pubsub#persist_items value -get body] \
            [xsearch $iq pubsub publish-options x field @var pubsub#max_items value -get body]
    } -result {whitelist true max}

# The account's disco#info answered "no PEP here".
proc csp_no_pep {} {
    $::_client pubsub OnOwnInfo [j iq -type error {
        j error -type cancel {
            j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }]
}

test chatsync-drafts-stay-local-without-pep \
    {without PEP a draft is kept, shown and cleared on this device, nothing is published or retracted, and that is logged once without its text} \
    {*}$csp_env \
    -body {
        csp_no_pep
        $::_client conn clear
        set ::csp_events {}
        tacky listen chats <Draft> {apply {{ev} { lappend ::csp_events [dict get $ev -text] }}}
        tacky chatsync Draft -acc $acc -jid bob@example.com -text "secret words"
        tacky chatsync Draft -acc $acc -jid carol@example.com -text "more words"
        update
        set kept [dict get [tacky chatsync Drafts -acc $acc] bob@example.com text]
        $::_client message send -chat bob@example.com -body "secret words"
        update
        list $kept [csp_iq $NS_DRAFT] $::csp_events \
            [dict exists [tacky chatsync Drafts -acc $acc] bob@example.com] \
            [csp_logged "chatsync: could not publish*"] \
            [csp_logged "*words*"]
    } -result {{secret words} {} {{secret words} {more words} {}} 0 1 0}

test chatsync-no-pep-is-logged-again-after-reconnecting \
    {the once-a-connection note on a server without PEP comes again after the next <Ready>} \
    {*}$csp_env \
    -body {
        csp_no_pep
        tacky chatsync Draft -acc $acc -jid bob@example.com -text one
        update
        $::_client chatsync OnReady
        csp_no_pep
        tacky chatsync Draft -acc $acc -jid bob@example.com -text two
        update
        csp_logged "chatsync: could not publish draft bob@example.com: feature-not-implemented"
    } -result {2}
