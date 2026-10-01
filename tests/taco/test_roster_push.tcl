# Unit tests for roster pushes (RFC 6121 2.1.6): who may push, the answer,
# the version, and add / update / remove per item.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set roster_common [tacky_env -mock conn \
    -account user@example.com \
    -bound-jid user@example.com/res1 \
    -extra-setup {
        $::_client configure -jid user@example.com/res1
        $::_client.conn clear
        $::_client.conn set_features {urn:xmpp:features:rosterver}
        set ::rp_events {}
        tacky listen roster <Changed> {apply {{ev} {
            lappend ::rp_events [list [dict get $ev -action] [dict getdef $ev -jid ""]]
        }}}
    }]

# Feed a roster push; $items is a list of attribute lists for <item>.
proc rp_push {id items args} {
    array set opts {-from "" -ver ""}
    array set opts $args
    set attrs [list -type set -id $id]
    if {$opts(-from) ne ""} { lappend attrs -from $opts(-from) }
    set qattrs {}
    if {$opts(-ver) ne ""} { lappend qattrs -ver $opts(-ver) }
    set body ""
    foreach it $items { append body [list j item {*}$it] \n }
    $::_client.conn feed [j iq {*}$attrs [list j query -ns jabber:iq:roster {*}$qattrs $body]]
}

proc rp_roster {} {
    lmap it [tacky roster get -acc user@example.com] {
        list [dict get $it jid] [dict get $it name] [dict get $it subscription]
    }
}

test roster-push-adds-item-and-answers {a push from our server adds the item and is answered with an empty result} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid Alice@Example.com -name Alice -subscription both}}
        set reply [lindex [$::_client.conn get_written] end]
        list [rp_roster] $::rp_events \
             [xsearch $reply -get @type] [xsearch $reply -get @id] \
             [llength [xsearch $reply query item]]
    } -result {{{alice@example.com Alice both}} {{add alice@example.com}} result p1 0}

test roster-push-updates-existing {a push for a known item updates it and says update} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid alice@example.com -name Alice -subscription to}}
        rp_push p2 {{-jid alice@example.com -name Ally -subscription both}}
        list [rp_roster] [lindex $::rp_events end]
    } -result {{{alice@example.com Ally both}} {update alice@example.com}}

test roster-push-remove {a push with subscription remove drops the item} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid alice@example.com -subscription both}}
        rp_push p2 {{-jid alice@example.com -subscription remove}}
        list [rp_roster] [lindex $::rp_events end]
    } -result {{} {remove alice@example.com}}

test roster-push-missing-subscription-is-none {an item with no subscription attribute is stored as none} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid alice@example.com -name A}}
        rp_roster
    } -result {{alice@example.com A none}}

test roster-push-bad-subscription-skipped {an item with an invalid subscription is skipped, the rest of the push applies} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid bad@example.com -subscription bogus}
                    {-jid good@example.com -subscription from}}
        list [rp_roster] $::rp_events
    } -result {{{good@example.com {} from}} {{add good@example.com}}}

test roster-push-from-own-bare-jid {a push from our own bare JID is accepted} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid alice@example.com -subscription both}} -from user@example.com
        rp_roster
    } -result {{alice@example.com {} both}}

test roster-push-from-stranger-ignored {a push from anyone else is ignored and not answered} \
    {*}$roster_common \
    -body {
        rp_push evil {{-jid mallory@evil.example -subscription both}} -from mallory@evil.example
        set answered [lmap st [$::_client.conn get_written] {
            if {[xsearch $st -get @id] ne "evil"} continue
            set st
        }]
        list [rp_roster] $::rp_events [llength $answered]
    } -result {{} {} 0}

test roster-push-from-own-other-resource-ignored {a push from another session of our own account is not the server's and is ignored (RFC 6121 2.1.6: absent or our bare JID)} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid mallory@evil.example -subscription both}} -from user@example.com/other
        list [rp_roster] $::rp_events
    } -result {{} {}}

test roster-push-malformed-jid-skipped {an item whose JID cannot be parsed is skipped, and the rest of the push and its ver still apply} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid a@b@c -subscription both} {-jid alice@example.com -subscription both}} -ver v7
        $::_client.conn clear
        $::_client roster request
        list [rp_roster] [xsearch [lindex [$::_client.conn get_written] end] query -get @ver]
    } -result {{{alice@example.com {} both}} v7}

test roster-push-stores-version {a push's ver is what the next roster request asks from} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid alice@example.com -subscription both}} -ver v42
        $::_client.conn clear
        $::_client roster request
        xsearch [lindex [$::_client.conn get_written] end] query -get @ver
    } -result {v42}

# -- RFC 6121 2.6: roster versioning only where the server offers it ---------

test roster-request-without-rosterver-sends-no-ver {a server that did not advertise roster versioning is never sent ver, even with one stored (2.6.1)} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid alice@example.com -subscription both}} -ver v42
        $::_client.conn set_features {}
        $::_client.conn clear
        $::_client roster request
        dict exists [xsearch [lindex [$::_client.conn get_written] end] query -get node] attrs ver
    } -result 0

test roster-request-after-a-bind2-login-sends-ver \
    {a session bound inside SASL2 (XEP-0386), where the server sent no post-auth features and only the pre-auth list is known, still sends the stored ver} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid alice@example.com -subscription both}} -ver v42
        $::_client.conn set_features {urn:xmpp:sasl:2 urn:ietf:params:xml:ns:xmpp-sasl urn:xmpp:sm:3}
        $::_client.conn clear
        $::_client roster request
        xsearch [lindex [$::_client.conn get_written] end] query -get @ver
    } -result v42

test roster-request-first-fetch-sends-empty-ver {with roster versioning and nothing stored, the first fetch says ver="" (2.6.2)} \
    {*}$roster_common \
    -body {
        $::_client roster request
        set q [xsearch [lindex [$::_client.conn get_written] end] query -get node]
        list [dict exists $q attrs ver] [dict getdef [dict get $q attrs] ver MISSING]
    } -result {1 {}}

# -- the full roster result ---------------------------------------------------

# Ask for the roster and answer with $items (attribute lists for <item>).
proc rp_result {items {ver ""}} {
    $::_client.conn clear
    $::_client roster request
    set id [xsearch [lindex [$::_client.conn get_written] end] -get @id]
    set qattrs {}
    if {$ver ne ""} { lappend qattrs -ver $ver }
    set body ""
    foreach it $items { append body [list j item {*}$it] \n }
    $::_client.conn feed [j iq -type result -id $id [list j query -ns jabber:iq:roster {*}$qattrs $body]]
}

test roster-result-bad-subscriptions-are-none {a full roster whose items carry remove, a junk value or none is stored whole, each bad value as none, and says clear once} \
    {*}$roster_common \
    -body {
        rp_result {{-jid a@example.com -subscription remove}
                   {-jid b@example.com -subscription bogus}
                   {-jid c@example.com -subscription to -name C}
                   {-jid d@example.com}} v9
        list [lsort [rp_roster]] $::rp_events
    } -result {{{a@example.com {} none} {b@example.com {} none} {c@example.com C to} {d@example.com {} none}} {{clear {}}}}

test roster-result-malformed-jid-is-skipped {an item of the full roster whose JID cannot be parsed is dropped and the rest is stored} \
    {*}$roster_common \
    -body {
        rp_result {{-jid a@b@c -subscription both} {-jid alice@example.com -subscription both}}
        rp_roster
    } -result {{alice@example.com {} both}}

# -- the item and remove IQs ----------------------------------------------------

test roster-remove-sends-remove-item {remove sends an IQ set whose one item says subscription='remove' (2.5)} \
    {*}$roster_common \
    -body {
        $::_client.conn clear
        tacky roster remove -acc user@example.com -jid Alice@Example.com
        set iq [lindex [$::_client.conn get_written] end]
        list [xsearch $iq -get @type] [llength [xsearch $iq query -ns jabber:iq:roster item]] \
            [xsearch $iq query item -get @jid] [xsearch $iq query item -get @subscription]
    } -result {set 1 alice@example.com remove}

test roster-item-keeps-what-it-is-not-told {an item set with groups only keeps the stored name, one with a name only keeps the groups} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid alice@example.com -name Alice -subscription both}}
        $::_client.conn clear
        tacky roster item -acc user@example.com -jid alice@example.com -groups {Work}
        set a [lindex [$::_client.conn get_written] end]
        list [xsearch $a query item -get @name] [xsearch $a query item group -gather body]
    } -result {Alice Work}

test roster-item-empty-name-clears-it {-name "" sends the item without a name, which clears it (2.4: the item is replaced)} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid alice@example.com -name Alice -subscription both}}
        $::_client.conn clear
        tacky roster item -acc user@example.com -jid alice@example.com -name ""
        set a [lindex [$::_client.conn get_written] end]
        dict exists [xsearch $a query item -get node] attrs name
    } -result 0

# -- RFC 6121 3.4: pre-approval -------------------------------------------------

test roster-preapprove-sends-subscribed {preapprove sends subscribed to a contact who has not asked, where the server offers pre-approval} \
    {*}$roster_common \
    -body {
        $::_client.conn set_features {urn:xmpp:features:pre-approval}
        $::_client.conn clear
        tacky roster preapprove -acc user@example.com -jid Bob@Example.com
        set p [lindex [$::_client.conn get_written] end]
        list [dict get $p tag] [xsearch $p -get @type] [xsearch $p -get @to]
    } -result {presence subscribed bob@example.com}

test roster-preapprove-refused-without-the-feature {a server that did not advertise pre-approval is sent nothing and the call fails (3.4.1)} \
    {*}$roster_common \
    -body {
        $::_client.conn set_features {}
        $::_client.conn clear
        list [catch {tacky roster preapprove -acc user@example.com -jid bob@example.com} msg] $msg \
            [llength [$::_client.conn get_written]]
    } -result {1 {the server does not support subscription pre-approval} 0}
