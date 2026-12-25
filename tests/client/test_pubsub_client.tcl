# XEP-0060's generic client (pubsub.tcl, since 1.2.0): the host's
# subscriptions, nodes, items and affiliations on any service, the
# subscriptions kept in the store, and the notifications of a node no
# module handles, passed on as pubsub <Notification> only from a service
# and node the account subscribed to.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@test.example.com
set PS http://jabber.org/protocol/pubsub
set PSO http://jabber.org/protocol/pubsub#owner
set PSE http://jabber.org/protocol/pubsub#event

set common [tacky_env -mock conn -account $acc -capture-emit 1 -extra-setup {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client conn clear
}]

# A call's answer once the event loop has run it: {ok R}, {error M}, or
# NONE while there is none.
# The module is called as the wire's dispatch calls it; a refusal raised
# before anything is sent is {error M} too.
proc pc_call {module method args} {
    set ::pc_r NONE
    if {[catch {$::_client $module $method {*}$args \
            -command {apply {{r} { set ::pc_r [list ok $r] }}} \
            -onerror {apply {{m} { set ::pc_r [list error $m] }}}} e]} {
        set ::pc_r [list error $e]
    }
    update
    return $::pc_r
}
proc pc_last {} { lindex [$::_client conn get_written] end }
# Answer the last request; the script builds the answer's children.
proc pc_answer {{type result} {script {}}} {
    set iq [pc_last]
    set from [xsearch $iq -get @to]
    $::_client conn feed [uplevel 1 [list j iq -type $type -id [xsearch $iq -get @id] -from $from $script]]
    update
    return $::pc_r
}
proc pc_error {condition {extra {}}} {
    pc_answer error [list j error -type cancel [string cat \
        [list j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas] \n $extra]]
}
proc pc_events {name} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne "pubsub" || [lindex $e 1] ne $name} continue
        dict remove [lrange $e 2 end] -acc
    }
}
proc pc_notify {from node script} {
    set attrs [expr {$from eq "" ? {} : [list -from $from]}]
    $::_client conn feed [j message {*}$attrs {
        j event -ns $::PSE { j items -node $node $script }
    }]
    update
}

# -- subscriptions ---------------------------------------------------------

test pubsub-client-subscribe-asks-for-our-bare-jid-and-keeps-the-subscription \
    {subscribe sends <subscribe node jid=our bare JID/> to the service, answers the subscription as stated, and remembers it} \
    {*}$common -body {
        pc_call pubsub subscribe -acc $acc -jid pubsub.test.example.com -node news
        set iq [pc_last]
        set r [pc_answer result {
            j pubsub -ns $::PS { j subscription -node news -jid user@test.example.com -subid s1 -subscription subscribed }
        }]
        list [xsearch $iq -get @to] [xsearch $iq -get @type] \
            [xsearch $iq pubsub subscribe -get @node] [xsearch $iq pubsub subscribe -get @jid] \
            $r [$::_client pubsub subscribed pubsub.test.example.com news]
    } -result {pubsub.test.example.com set news user@test.example.com {ok {jid pubsub.test.example.com node news subid s1 state subscribed}} {}}

test pubsub-client-an-empty-subscribe-result-is-a-subscription-and-pending-is-kept \
    {an empty result is subscribed (§6.1.4); pending is kept too, so the approval's notifications are taken} \
    {*}$common -body {
        pc_call pubsub subscribe -acc $acc -jid pubsub.test.example.com -node a
        set r1 [pc_answer]
        pc_call pubsub subscribe -acc $acc -jid pubsub.test.example.com -node b
        set r2 [pc_answer result {
            j pubsub -ns $::PS { j subscription -node b -jid user@test.example.com -subscription pending }
        }]
        list [dict get [lindex $r1 1] state] [dict get [lindex $r2 1] state] \
            [lsort [$::_client pubsub subscriptionsKept]]
    } -result {subscribed pending {{pubsub.test.example.com a {}} {pubsub.test.example.com b {}}}}

test pubsub-client-a-refused-subscribe-is-the-error-and-nothing-is-kept \
    {the service's refusal reaches -onerror in words and keeps nothing} \
    {*}$common -body {
        pc_call pubsub subscribe -acc $acc -jid pubsub.test.example.com -node closed
        set r [pc_error forbidden]
        list [lindex $r 0] [string match "Could not subscribe to closed on pubsub.test.example.com: forbidden" [lindex $r 1]] \
            [$::_client pubsub subscribed pubsub.test.example.com closed]
    } -result {error 1 -}

test pubsub-client-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused subscribe is an error <MethodError> naming the method and the account; it was only logged} \
    {*}$common -body {
        set ::pc_r NONE
        set me [method_errors {
            $::_client pubsub subscribe -acc $acc -jid pubsub.test.example.com -node closed \
                -command {apply {{r} { set ::pc_r [list ok $r] }}}
            update
            pc_error forbidden
        }]
        set e [lindex $me 0]
        list $::pc_r [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc]
    } -result [list NONE 1 pubsub subscribe $acc]

test pubsub-client-unsubscribe-forgets-and-not-subscribed-counts-as-done \
    {unsubscribe sends <unsubscribe/> with the subid given and forgets the node; a service saying not-subscribed is done all the same} \
    {*}$common -body {
        $::_client pubsub Remember pubsub.test.example.com news ""
        $::_client pubsub Remember pubsub.test.example.com old ""
        pc_call pubsub unsubscribe -acc $acc -jid pubsub.test.example.com -node news -subid s1
        set iq [pc_last]
        set r1 [pc_answer]
        pc_call pubsub unsubscribe -acc $acc -jid pubsub.test.example.com -node old
        set r2 [pc_error unexpected-request {j not-subscribed -ns http://jabber.org/protocol/pubsub#errors}]
        list [xsearch $iq pubsub unsubscribe -get @subid] $r1 $r2 [$::_client pubsub subscriptionsKept]
    } -result {s1 {ok {}} {ok {}} {}}

test pubsub-client-subscriptions-lists-ours-and-replaces-what-is-kept-for-the-service \
    {subscriptions answers the account's own subscriptions on the service; one kept that the service no longer lists is forgotten, one listed is kept, another service's untouched} \
    {*}$common -body {
        $::_client pubsub Remember pubsub.test.example.com gone ""
        $::_client pubsub Remember other.example.com keep ""
        pc_call pubsub subscriptions -acc $acc -jid pubsub.test.example.com
        set r [pc_answer result {
            j pubsub -ns $::PS {
                j subscriptions {
                    j subscription -node news -jid user@test.example.com -subscription subscribed -subid s1
                    j subscription -node theirs -jid mallory@test.example.com -subscription subscribed
                    j subscription -node asked -jid user@test.example.com/res -subscription pending
                }
            }
        }]
        list [lmap s [lindex $r 1] { list [dict get $s node] [dict get $s state] }] \
            [lsort [$::_client pubsub subscriptionsKept]]
    } -result {{{news subscribed} {asked pending}} {{other.example.com keep {}} {pubsub.test.example.com asked {}} {pubsub.test.example.com news {}}}}

test pubsub-client-subscriptions-are-kept-in-the-store \
    {what is kept survives the module's memory: it is read back from the store} \
    {*}$common -body {
        $::_client pubsub Remember pubsub.test.example.com news feed
        set text [[$::_client store] module_get_text [$::_client account_id] pubsub subscriptions]
        list $text [$::_client pubsub subscribed PubSub.Test.Example.com news]
    } -result {{{pubsub.test.example.com news feed}} feed}

# -- notifications -----------------------------------------------------------

test pubsub-client-a-subscribed-nodes-notification-reaches-the-host \
    {items and retracts of a node subscribed to, no module handling it, come as <Notification> with each item's id, publisher and payload} \
    {*}$common -body {
        $::_client pubsub Remember pubsub.test.example.com news ""
        pc_notify pubsub.test.example.com news {
            j item -id i1 -publisher romeo@test.example.com { j entry -ns http://www.w3.org/2005/Atom { j title -body Hi } }
            j retract -id i0
        }
        pc_events <Notification>
    } -result {{-jid pubsub.test.example.com -node news -kind items -items {{id i1 publisher romeo@test.example.com payload {<entry xmlns='http://www.w3.org/2005/Atom'><title>Hi</title></entry>}}} -retracted i0}}

test pubsub-client-a-notification-from-anywhere-else-is-not-passed-on \
    {the same notification from another service, for another node, or from a full JID is not the host's: nothing is emitted} \
    {*}$common -body {
        $::_client pubsub Remember pubsub.test.example.com news ""
        pc_notify evil.example.com news { j item -id x }
        pc_notify pubsub.test.example.com other { j item -id x }
        pc_notify pubsub.test.example.com/res news { j item -id x }
        pc_events <Notification>
    } -result {}

test pubsub-client-a-hosts-subscription-to-a-node-a-module-refuses-is-still-told \
    {a node a module reads only from our own account (urn:xmpp:stickers:0) or from contacts (http://jabber.org/protocol/tune) still reaches the host as <Notification> from a service the host subscribed to that node on; the module's refusal stands for everyone else (audit W1-3)} \
    {*}$common -body {
        $::_client pubsub Remember romeo@test.example.com urn:xmpp:stickers:0 ""
        $::_client pubsub Remember stranger@test.example.com http://jabber.org/protocol/tune ""
        pc_notify romeo@test.example.com urn:xmpp:stickers:0 { j item -id pk1 }
        pc_notify stranger@test.example.com http://jabber.org/protocol/tune { j item -id current }
        pc_notify mallory@test.example.com urn:xmpp:stickers:0 { j item -id pk2 }
        lmap e [pc_events <Notification>] { list [dict get $e -jid] [dict get $e -node] }
    } -result {{romeo@test.example.com urn:xmpp:stickers:0} {stranger@test.example.com http://jabber.org/protocol/tune}}

test pubsub-client-purge-and-delete-of-a-subscribed-node-are-told \
    {a purge and a delete of a subscribed node come with their kind and no items} \
    {*}$common -body {
        $::_client pubsub Remember pubsub.test.example.com news ""
        $::_client conn feed [j message -from pubsub.test.example.com {
            j event -ns $::PSE { j purge -node news }
        }]
        $::_client conn feed [j message -from pubsub.test.example.com {
            j event -ns $::PSE { j delete -node news }
        }]
        update
        lmap e [pc_events <Notification>] { dict get $e -kind }
    } -result {purge delete}

test pubsub-client-a-kinds-handler-takes-its-subscriptions-notifications \
    {a module's kind of subscription has its handler called with the stanza, from filled in, and the host is not told} \
    {*}$common -body {
        set ::pc_seen {}
        $::_client pubsub kind testkind {apply {{st} { lappend ::pc_seen [xsearch $st -get @from] [xsearch $st event items -get @node] }}}
        $::_client pubsub Remember user@test.example.com mine testkind
        pc_notify "" mine { j item -id a }
        $::_client pubsub kind testkind ""
        list $::pc_seen [pc_events <Notification>]
    } -result {{user@test.example.com mine} {}}

# An event of $node from $from addressed to $to ("" for none).
proc pc_old {from node to child} {
    set attrs [expr {$to eq "" ? {} : [list -to $to]}]
    $::_client conn feed [j message -from $from {*}$attrs {
        j event -ns $::PSE { j #as-is $child }
    }]
    update
}
proc pc_item {node id} { j items -node $node { j item -id $id } }
# The questions for a node's newest item, {to node} each.
proc pc_asked {} {
    lmap iq [$::_client conn get_written] {
        if {[xsearch $iq pubsub items -get @max_items] ne "1"} continue
        list [xsearch $iq -get @to] [xsearch $iq pubsub items -get @node]
    }
}
proc pc_note {st} {
    set c [lindex [dict get [lindex [xsearch $st event] 0] children] 0]
    lappend ::pc_seen [list [xsearch $st -get @from] [dict get $c tag] [xsearch $c item -get @id]]
}
set old_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::tacky_pubsub::RecheckDelayMs 0
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    update
    $::_client roster StoreItem [j item -jid romeo@test.example.com -subscription both]
    $::_client roster StoreItem [j item -jid juliet@test.example.com -subscription both]
    $::_client pubsub OnRosterUnavailable
    $::_client conn clear
    set ::pc_seen {}
    $::_client pubsub handler urn:x:one -contacts pc_note
    $::_client pubsub old urn:x:one ask
} -extra-cleanup {
    set ::tacky_pubsub::RecheckDelayMs 30000
}]
set ME user@test.example.com
set BEFORE user@test.example.com/before
set ROMEO romeo@test.example.com

test pubsub-client-an-event-for-a-session-of-before-is-no-news \
    {an event addressed to another full JID of ours, kept for a session given up and handed to this one, reaches no module's handler, item, retract, purge or delete; one for this session, for the bare JID or with no address does; a node of several items is not asked for} \
    {*}$old_env -body {
        $::_client pubsub handler urn:x:many -own-only pc_note
        foreach child [list [pc_item urn:x:many old] [j items -node urn:x:many { j retract -id a }] \
                [j purge -node urn:x:many] [j delete -node urn:x:many]] {
            pc_old $ME urn:x:many $BEFORE $child
        }
        foreach {to id} [list $ME/res mine $ME bare "" none] { pc_old $ME urn:x:many $to [pc_item urn:x:many $id] }
        list $::pc_seen [pc_asked]
    } -result {{{user@test.example.com items mine} {user@test.example.com items bare} {user@test.example.com items none}} {}}

test pubsub-client-many-old-events-are-one-question \
    {old events of a contact's one-item node are one question for the item there is, as are our own; the answer reaches the handler; an old event after it asks nothing} \
    {*}$old_env -body {
        foreach id {a b c} { pc_old $ROMEO urn:x:one $BEFORE [pc_item urn:x:one $id] }
        pc_old $ME urn:x:one $BEFORE [pc_item urn:x:one z]
        set asked [pc_asked]
        foreach iq [$::_client conn get_written] {
            if {[xsearch $iq pubsub items -get @max_items] ne "1" || [xsearch $iq -get @to] ne $::ROMEO} continue
            $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from $::ROMEO {
                j pubsub -ns $::PS { j #as-is [pc_item urn:x:one now] }
            }]
        }
        update
        pc_old $ROMEO urn:x:one $BEFORE [pc_item urn:x:one d]
        list $asked $::pc_seen [llength [pc_asked]]
    } -result {{{romeo@test.example.com urn:x:one} {user@test.example.com urn:x:one}} {{romeo@test.example.com items now}} 2}

test pubsub-client-an-old-event-after-news-asks-nothing \
    {where this session has had an event of the node from the contact, an old one asks nothing; a stranger's never does} \
    {*}$old_env -body {
        pc_old $ROMEO urn:x:one $ME/res [pc_item urn:x:one new]
        pc_old $ROMEO urn:x:one $BEFORE [pc_item urn:x:one old]
        pc_old mallory@test.example.com urn:x:one $BEFORE [pc_item urn:x:one old]
        $::_client pubsub handler urn:x:anyone pc_note
        $::_client pubsub old urn:x:anyone ask
        pc_old mallory@test.example.com urn:x:anyone $BEFORE [pc_item urn:x:anyone old]
        list $::pc_seen [pc_asked]
    } -result {{{romeo@test.example.com items new}} {}}

test pubsub-client-an-old-event-ahead-of-the-roster-is-no-news-either \
    {an old event that waits for the roster is judged the same once it is let go: asked for, not handed on} \
    {*}$old_env -body {
        $::_client bus publish <Disconnect>
        $::_client conn fire_ready 0
        $::_client conn clear
        pc_old nurse@test.example.com urn:x:one $BEFORE [pc_item urn:x:one old]
        set held [pc_asked]
        $::_client roster StoreItem [j item -jid nurse@test.example.com -subscription both]
        $::_client pubsub OnRosterUnavailable
        update
        list $held $::pc_seen [pc_asked]
    } -result {{} {} {{nurse@test.example.com urn:x:one}}}

test pubsub-client-the-questions-go-out-eight-at-a-time \
    {old events of twenty contacts: eight questions out, one more for each answered, each contact asked once} \
    {*}$old_env -body {
        for {set i 0} {$i < 20} {incr i} {
            $::_client roster StoreItem [j item -jid c$i@test.example.com -subscription both]
        }
        set ::tacky_pubsub::RecheckDelayMs 20
        for {set i 0} {$i < 20} {incr i} { pc_old c$i@test.example.com urn:x:one $BEFORE [pc_item urn:x:one old] }
        after 60 {set ::pc_tick 1}
        vwait ::pc_tick
        update
        set counts [llength [pc_asked]]
        for {set n 0} {$n < 20} {incr n} {
            set iq [lindex [lmap q [$::_client conn get_written] {
                if {[xsearch $q pubsub items -get @max_items] ne "1"} continue
                set q
            }] $n]
            $::_client conn feed [j iq -type error -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update
            if {$n == 0} { lappend counts [llength [pc_asked]] }
        }
        lappend counts [llength [pc_asked]] [llength [lsort -unique [pc_asked]]]
    } -result {8 9 20 20}

test pubsub-client-an-old-event-of-a-node-read-whole \
    {a node its module reads whole (the shared items): a contact's old event asks for it, our own does not} \
    {*}$old_env -body {
        $::_client pubsub old urn:x:one contacts
        pc_old $ROMEO urn:x:one $BEFORE [pc_item urn:x:one old]
        pc_old $ME urn:x:one $BEFORE [pc_item urn:x:one old]
        list $::pc_seen [pc_asked]
    } -result {{} {{romeo@test.example.com urn:x:one}}}

test pubsub-client-an-old-event-a-module-reads-anyway \
    {a node whose module wants old events too (a blog, megolm's keys) gets them} \
    {*}$old_env -body {
        $::_client pubsub old urn:x:one hand
        pc_old $ROMEO urn:x:one $BEFORE [pc_item urn:x:one post]
        list $::pc_seen [pc_asked]
    } -result {{{romeo@test.example.com items post}} {}}

test pubsub-client-an-old-event-is-no-news-to-the-host \
    {a node the host alone subscribed to: an old event is not told, and an old delete does not end the subscription} \
    {*}$common -body {
        $::_client pubsub Remember pubsub.test.example.com news ""
        pc_old pubsub.test.example.com news $BEFORE [pc_item news old]
        pc_old pubsub.test.example.com news $BEFORE [j delete -node news]
        pc_old pubsub.test.example.com news $ME [pc_item news new]
        lmap e [pc_events <Notification>] { dict get [lindex [dict get $e -items] 0] id }
    } -result new

# -- nodes -----------------------------------------------------------------

test pubsub-client-create-sends-the-configuration-and-answers-the-instant-nodes-name \
    {create with -config sends <create/> and a node_config submit form; an instant node is named by the answer} \
    {*}$common -body {
        pc_call pubsub create -acc $acc -jid pubsub.test.example.com -node feed \
            -config {pubsub#access_model open pubsub#title News}
        set iq [pc_last]
        set r1 [pc_answer]
        pc_call pubsub create -acc $acc -jid pubsub.test.example.com
        set iq2 [pc_last]
        set r2 [pc_answer result { j pubsub -ns $::PS { j create -node 25e3d37dabbab9541f7523321421edc5bfeb2dae } }]
        set fields [lmap f [xsearch $iq pubsub configure x field] {
            list [xsearch $f -get @var] [xsearch $f value -get body]
        }]
        list [xsearch $iq pubsub create -get @node] $fields $r1 \
            [llength [xsearch $iq2 pubsub configure]] [xsearch $iq2 pubsub create -get @node] $r2
    } -result {feed {{FORM_TYPE http://jabber.org/protocol/pubsub#node_config} {pubsub#access_model open} {pubsub#title News}} {ok feed} 0 {} {ok 25e3d37dabbab9541f7523321421edc5bfeb2dae}}

test pubsub-client-delete-and-purge-are-owner-requests \
    {delete and purge go in the pubsub#owner namespace; delete forgets our subscription to the node} \
    {*}$common -body {
        $::_client pubsub Remember pubsub.test.example.com feed ""
        pc_call pubsub purge -acc $acc -jid pubsub.test.example.com -node feed
        set p [pc_last]
        set r1 [pc_answer]
        pc_call pubsub delete -acc $acc -jid pubsub.test.example.com -node feed
        set d [pc_last]
        set r2 [pc_answer]
        list [xsearch $p pubsub -get ns] [xsearch $p pubsub purge -get @node] [xsearch $d pubsub delete -get @node] \
            $r1 $r2 [$::_client pubsub subscribed pubsub.test.example.com feed]
    } -result {http://jabber.org/protocol/pubsub#owner feed feed {ok {}} {ok {}} -}

test pubsub-client-a-call-without-a-node-or-with-a-bad-service-is-refused-unsent \
    {a missing -node, a full JID or no JID as -jid is the error, and nothing is written} \
    {*}$common -body {
        set n [llength [$::_client conn get_written]]
        set out {}
        foreach call {
            {purge}
            {purge -jid pubsub.test.example.com/res -node x}
            {purge -jid {not a jid} -node x}
        } {
            lappend out [lindex [pc_call pubsub {*}[lindex $call 0] -acc $acc {*}[lrange $call 1 end]] 0]
        }
        list $out [expr {[llength [$::_client conn get_written]] == $n}]
    } -result {{error error error} 1}

# -- items -----------------------------------------------------------------

test pubsub-client-items-asks-the-newest-by-max-items-and-pages-by-rsm \
    {-max alone is max_items; -before or -after is an RSM <set/> with the max inside; the page's first, last and count come back} \
    {*}$common -body {
        pc_call pubsub items -acc $acc -jid pubsub.test.example.com -node news -max 2
        set a [pc_last]
        set r [pc_answer result {
            j pubsub -ns $::PS {
                j items -node news {
                    j item -id i1 { j x -ns urn:example -body one }
                    j item -id i2 -publisher romeo@test.example.com
                }
                j set -ns http://jabber.org/protocol/rsm { j first -body i1; j last -body i2; j count -body 9 }
            }
        }]
        pc_call pubsub items -acc $acc -jid pubsub.test.example.com -node news -max 2 -before i1
        set b [pc_last]
        list [xsearch $a pubsub items -get @max_items] [llength [xsearch $a pubsub set]] \
            [xsearch $b pubsub items -get @max_items] [xsearch $b pubsub set max -get body] \
            [xsearch $b pubsub set before -get body] $r
    } -result {2 0 {} 2 i1 {ok {items {{id i1 publisher {} payload {<x xmlns='urn:example'>one</x>}} {id i2 publisher romeo@test.example.com payload {}}} first i1 last i2 count 9}}}

test pubsub-client-items-by-id-and-on-our-own-pep-by-default \
    {-ids asks for those items; without -jid the request goes to our own bare JID} \
    {*}$common -body {
        pc_call pubsub items -acc $acc -node urn:xmpp:microblog:0 -ids {a b}
        set iq [pc_last]
        list [xsearch $iq -get @to] [xsearch $iq pubsub items item -gather @id]
    } -result {user@test.example.com {a b}}

# -- publishing ------------------------------------------------------------

test pubsub-client-publish-to-a-service-sends-the-payload-and-options-as-given \
    {publish to another service writes the item with its payload and publish-options to that service, and answers the id the service gave} \
    {*}$common -body {
        pc_call pubsub publish -acc $acc -jid pubsub.test.example.com -node news \
            -payload {<entry xmlns='http://www.w3.org/2005/Atom'><title>Hi</title></entry>} \
            -options {pubsub#access_model open}
        set iq [pc_last]
        set r [pc_answer result { j pubsub -ns $::PS { j publish -node news { j item -id gen1 } } }]
        list [xsearch $iq -get @to] [xsearch $iq pubsub publish item entry title -get body] \
            [xsearch $iq pubsub publish item -get @id] \
            [lmap f [xsearch $iq pubsub publish-options x field] { xsearch $f -get @var }] $r
    } -result {pubsub.test.example.com Hi {} {FORM_TYPE pubsub#access_model} {ok gen1}}

test pubsub-client-ids-that-read-as-numbers-come-back-as-given \
    {an instant node's name and a published item's id that a number parser would take (1E5, 0x10, 70262E937439, 007) are answered as the service gave them, not as numbers} \
    {*}$common -body {
        set out {}
        foreach name {1E5 0x10 70262E937439 007} {
            pc_call pubsub create -acc $acc -jid pubsub.test.example.com
            lappend out [pc_answer result [list j pubsub -ns $::PS [list j create -node $name]]]
            pc_call pubsub publish -acc $acc -jid pubsub.test.example.com -node news \
                -payload {<entry xmlns='http://www.w3.org/2005/Atom'><title>Hi</title></entry>}
            lappend out [pc_answer result [list j pubsub -ns $::PS [list j publish -node news [list j item -id $name]]]]
        }
        set out
    } -result {{ok 1E5} {ok 1E5} {ok 0x10} {ok 0x10} {ok 70262E937439} {ok 70262E937439} {ok 007} {ok 007}}

test pubsub-client-publish-refuses-a-payload-that-is-not-one-element \
    {a payload that does not parse, or is over 256 KiB, is refused before anything is written} \
    {*}$common -body {
        set n [llength [$::_client conn get_written]]
        set a [pc_call pubsub publish -acc $acc -node n -payload {not xml}]
        set b [pc_call pubsub publish -acc $acc -node n -payload "<x>[string repeat a 262145]</x>"]
        list [lindex $a 0] [lindex $b 0] [string match "*over 262144 bytes*" [lindex $b 1]] \
            [expr {[llength [$::_client conn get_written]] == $n}]
    } -result {error error 1 1}

test pubsub-client-publish-to-our-own-pep-recovers-its-options \
    {on our own PEP service a precondition-not-met is recovered by configuring the node, as libtacky's own data is, and the id we chose comes back} \
    {*}$common -body {
        pc_call pubsub publish -acc $acc -node n -id me1 -payload {<x xmlns='urn:example'/>} \
            -options {pubsub#access_model presence}
        set first [pc_last]
        pc_answer error {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
            }
        }
        set conf [pc_last]
        pc_answer error { j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
        set set [pc_last]
        pc_answer
        set again [pc_last]
        set r [pc_answer]
        list [xsearch $first -get @to] [llength [xsearch $conf pubsub configure]] \
            [xsearch $set pubsub configure x field @var pubsub#access_model value -get body] \
            [xsearch $again pubsub publish item -get @id] $r
    } -result {{} 1 presence me1 {ok me1}}

test pubsub-client-retract-notifies-unless-told-not-to \
    {retract sends notify='true' by default and 'false' with -notify 0} \
    {*}$common -body {
        pc_call pubsub retract -acc $acc -jid pubsub.test.example.com -node news -id i1
        set a [pc_last]
        set r [pc_answer]
        pc_call pubsub retract -acc $acc -jid pubsub.test.example.com -node news -id i2 -notify 0
        set b [pc_last]
        list [xsearch $a pubsub retract -get @notify] [xsearch $a pubsub retract item -get @id] \
            [xsearch $b pubsub retract -get @notify] $r
    } -result {true i1 false {ok {}}}

# -- configuration and affiliations ---------------------------------------

test pubsub-client-configuration-reads-the-form-and-set-configuration-fills-it \
    {configuration answers the node's form; set_configuration reads it, fills the values in and sends it back, a field the form lacks added as given} \
    {*}$common -body {
        set form {
            j pubsub -ns $::PSO {
                j configure -node news {
                    j x -ns jabber:x:data -type form {
                        j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#node_config }
                        j field -var pubsub#title -type text-single { j value -body Old }
                        j field -var pubsub#access_model -type list-single { j value -body presence }
                    }
                }
            }
        }
        pc_call pubsub configuration -acc $acc -jid pubsub.test.example.com -node news
        set r [pc_answer result $form]
        pc_call pubsub set_configuration -acc $acc -jid pubsub.test.example.com -node news \
            -values {pubsub#title New pubsub#type urn:xmpp:pubsub-social-feed:1}
        pc_answer result $form
        set sub [pc_last]
        set r2 [pc_answer]
        list [lmap f [dict get [lindex $r 1] fields] { list [dict get $f var] [dict get $f value] }] \
            [lmap f [xsearch $sub pubsub configure x field] { list [xsearch $f -get @var] [xsearch $f value -get body] }] $r2
    } -result {{{FORM_TYPE http://jabber.org/protocol/pubsub#node_config} {pubsub#title Old} {pubsub#access_model presence}} {{FORM_TYPE http://jabber.org/protocol/pubsub#node_config} {pubsub#title New} {pubsub#access_model presence} {pubsub#type urn:xmpp:pubsub-social-feed:1}} {ok {}}}

# Openfire 5.1 refuses its own node form back (not-acceptable, over the
# empty pubsub#collection it offers): the values are sent once more alone,
# which the service merges (XEP-0060 §8.2.4); a second refusal is the
# caller's error.
test pubsub-client-set-configuration-own-form-refused-sends-the-values-alone \
    {a node form refused back as not-acceptable is followed by a submit of the values alone, whose answer is the call's} \
    {*}$common -body {
        set form {
            j pubsub -ns $::PSO {
                j configure -node news {
                    j x -ns jabber:x:data -type form {
                        j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#node_config }
                        j field -var pubsub#collection -type text-single
                        j field -var pubsub#access_model -type list-single { j value -body open }
                    }
                }
            }
        }
        pc_call pubsub set_configuration -acc $acc -jid pubsub.test.example.com -node news \
            -values {pubsub#access_model presence}
        pc_answer result $form
        pc_error not-acceptable
        set alone [pc_last]
        set ok [pc_answer]
        pc_call pubsub set_configuration -acc $acc -jid pubsub.test.example.com -node news \
            -values {pubsub#access_model presence}
        pc_answer result $form
        pc_error not-acceptable
        pc_error not-acceptable
        list [lmap f [xsearch $alone pubsub configure x field] { list [xsearch $f -get @var] [xsearch $f value -get body] }] \
            $ok [lindex $::pc_r 0]
    } -result {{{FORM_TYPE http://jabber.org/protocol/pubsub#node_config} {pubsub#access_model presence}} {ok {}} error}

test pubsub-client-affiliations-are-read-and-set-by-the-owner \
    {affiliations lists {jid affiliation}; set_affiliations sends each, and refuses an affiliation XEP-0060 does not name} \
    {*}$common -body {
        pc_call pubsub affiliations -acc $acc -jid pubsub.test.example.com -node news
        set r [pc_answer result {
            j pubsub -ns $::PSO { j affiliations -node news {
                j affiliation -jid user@test.example.com -affiliation owner
                j affiliation -jid romeo@test.example.com -affiliation publisher
            } }
        }]
        pc_call pubsub set_affiliations -acc $acc -jid pubsub.test.example.com -node news \
            -affiliations {juliet@test.example.com member}
        set s [pc_last]
        set bad [pc_call pubsub set_affiliations -acc $acc -jid pubsub.test.example.com -node news \
            -affiliations {juliet@test.example.com king}]
        list $r [xsearch $s pubsub affiliations affiliation -get @affiliation] [lindex $bad 0]
    } -result {{ok {{jid user@test.example.com affiliation owner} {jid romeo@test.example.com affiliation publisher}}} member error}

test pubsub-client-replies-and-the-notification-are-typed-on-the-wire \
    {subscribe, subscriptions, items, configuration, affiliations and <Notification> have tacky::core::wire entries, so they cross as JSON objects and lists} \
    -body {
        lmap key {pubsub/subscribe pubsub/subscriptions pubsub/items pubsub/configuration pubsub/affiliations pubsub/<Notification>} {
            ::tacky::core::wire::jsonify has_schema $key
        }
    } -result {1 1 1 1 1 1}
