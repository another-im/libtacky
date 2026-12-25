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

test roster-push-from-stranger-ignored {M8: a push from anyone else is ignored and answered service-unavailable (RFC 6121 2.1.6, RFC 6120 8.2.3)} \
    {*}$roster_common \
    -body {
        rp_push evil {{-jid mallory@evil.example -subscription both}} -from mallory@evil.example
        set answered [lmap st [$::_client.conn get_written] {
            if {[xsearch $st -get @id] ne "evil"} continue
            set st
        }]
        set a [lindex $answered 0]
        list [rp_roster] $::rp_events [llength $answered] [xsearch $a -get @type] [xsearch $a -get @to] \
            [llength [xsearch $a error service-unavailable]] [llength [xsearch $a query]]
    } -result {{} {} 1 error mallory@evil.example 1 0}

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

test roster-request-without-advertised-versioning-sends-no-ver-even-after-bind2 \
    {a get asked for while the server's own features are not known (only the pre-auth list) carries no ver: RFC 6121 2.6.1's MUST NOT holds on a Bind 2 session too (PA2 L8)} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid alice@example.com -subscription both}} -ver v42
        $::_client.conn set_features {urn:xmpp:sasl:2 urn:ietf:params:xml:ns:xmpp-sasl urn:xmpp:sm:3}
        $::_client.conn clear
        $::_client roster request
        dict exists [xsearch [lindex [$::_client.conn get_written] end] query -get node] attrs ver
    } -result 0

# Two sessions signed in with SASL2 + Bind 2, the conn's features at Ready
# being $features and the server's own $own (sent after Ready, "" for
# none): the ver of each session's get, a push stamping v1 between them,
# and how many gets went out before the server's own features.
proc rp_gets {} {
    lmap n [$::_client.conn get_written] {
        expr {[dict get $n tag] eq "iq" && [xsearch $n query -get node] ne ""
              && [dict get [xsearch $n query -get node] ns] eq "jabber:iq:roster" ? $n : [continue]}
    }
}
proc rp_two_bind2_sessions {features {own ""}} {
    $::_client.conn set_link {sasl2 1 bind2 1}
    set vers {}
    foreach push {v1 ""} {
        $::_client.conn set_features $features
        $::_client.conn clear
        $::_client bus publish <Ready> 0
        lappend vers [llength [rp_gets]]
        if {$own ne ""} {
            $::_client.conn set_features $own
            $::_client bus publish conn:<Features> -features $own
        } else {
            set ::rp_wait 0
            after 1600 {set ::rp_wait 1}
            vwait ::rp_wait
        }
        set get [lindex [rp_gets] end]
        lappend vers [dict getdef [dict get [xsearch $get query -get node] attrs] ver MISSING]
        $::_client.conn feed [j iq -type result -id [xsearch $get -get @id]]
        if {$push ne ""} { rp_push p1 {{-jid alice@example.com -subscription both}} -ver $push }
    }
    return $vers
}

test roster-request-bind2-ejabberd-shape {ejabberd's shape: the pre-auth features stand for the session, rosterver among them: the get goes at Ready, ver "" on the first, the push's ver on the next session's} \
    {*}$roster_common \
    -body {
        set f {urn:xmpp:sm:3 urn:xmpp:carbons:2 urn:xmpp:features:pre-approval urn:xmpp:features:rosterver}
        rp_two_bind2_sessions $f $f
    } -result {1 {} 1 v1}

test roster-request-bind2-prosody-shape {Prosody's shape: at Ready the conn names only the inline list, so the get waits for the server's own features; they name rosterver: ver "" on the first get and the push's ver on the next session's (PA2 L8)} \
    {*}$roster_common \
    -body {
        rp_two_bind2_sessions {urn:xmpp:carbons:2 urn:xmpp:csi:0 urn:xmpp:sm:3} \
            {urn:xmpp:features:rosterver urn:xmpp:features:pre-approval urn:xmpp:sm:3}
    } -result {0 {} 0 v1}

test roster-request-bind2-no-features-come-no-ver {a Bind 2 session whose server sends no features of its own after Ready: the get goes after the wait, with no ver, as to any server that did not advertise versioning (RFC 6121 2.6.1, PA2 L8)} \
    {*}$roster_common \
    -body {
        rp_two_bind2_sessions {urn:xmpp:carbons:2 urn:xmpp:csi:0 urn:xmpp:sm:3}
    } -result {0 MISSING 0 MISSING}

test roster-request-held-for-features-survives-an-interruption {a get held for the server's own features when the stream is interrupted is owed: the resumed stream sends it (no <Ready> comes after a resume), and a fresh one sends one get, not two (RV26 L6)} \
    {*}$roster_common \
    -body {
        $::_client.conn set_link {sasl2 1 bind2 1}
        $::_client.conn set_features {urn:xmpp:carbons:2 urn:xmpp:sm:3}
        $::_client.conn clear
        $::_client bus publish <Ready> 0
        set out [llength [rp_gets]]
        $::_client bus publish <Interrupted> "read failed"
        $::_client.conn set_features {urn:xmpp:features:rosterver urn:xmpp:sm:3}
        $::_client bus publish <Resumed>
        lappend out [llength [rp_gets]]
        $::_client bus publish <Resumed>
        lappend out [llength [rp_gets]]
        # Interrupted again while held, then a fresh session: one get from it.
        $::_client.conn set_features {urn:xmpp:carbons:2 urn:xmpp:sm:3}
        $::_client.conn clear
        $::_client bus publish <Ready> 0
        $::_client bus publish <Interrupted> "read failed"
        $::_client.conn set_features {urn:xmpp:features:rosterver urn:xmpp:sm:3}
        $::_client bus publish <Ready> 0
        lappend out [llength [rp_gets]]
    } -result {0 1 1 1}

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

test roster-preapprove-after-the-servers-own-features {Prosody's shape: pre-approval named only in the server's own features after a Bind 2 ready; once the conn reports them, preapprove sends the subscribed} \
    {*}$roster_common \
    -body {
        $::_client.conn set_link {sasl2 1 bind2 1}
        $::_client.conn set_features {urn:xmpp:carbons:2 urn:xmpp:sm:3}
        $::_client.conn clear
        set before [catch {tacky roster preapprove -acc user@example.com -jid bob@example.com}]
        $::_client.conn set_features {urn:xmpp:features:rosterver urn:xmpp:features:pre-approval}
        tacky roster preapprove -acc user@example.com -jid bob@example.com
        set p [lindex [$::_client.conn get_written] end]
        list $before [llength [$::_client.conn get_written]] [dict get $p tag] [xsearch $p -get @type] [xsearch $p -get @to]
    } -result {1 1 presence subscribed bob@example.com}

test roster-add-answers-a-request-that-waits {a server without pre-approval (Openfire): adding somebody whose request was told and waits approves it too, once; adding one who did not ask approves nothing, and one denied nothing either} \
    {*}$roster_common \
    -body {
        $::_client.conn set_features {}
        set out {}
        foreach {who asks deny} {bob 1 0 carol 0 0 dave 1 1} {
            set jid $who@example.com
            if {$asks} { $::_client.conn feed [j presence -type subscribe -from $jid] }
            if {$deny} { tacky roster deny -acc user@example.com -jid $jid }
            $::_client.conn clear
            tacky roster add -acc user@example.com -jid $jid
            lappend out [lmap st [$::_client.conn get_written] {
                if {[dict get $st tag] ne "presence"} continue
                xsearch $st -get @type }]
        }
        set out
    } -result {{subscribed subscribe} subscribe subscribe}

test roster-preapprove-refused-without-the-feature {a server that did not advertise pre-approval is sent nothing and the call fails (3.4.1)} \
    {*}$roster_common \
    -body {
        $::_client.conn set_features {}
        $::_client.conn clear
        list [catch {tacky roster preapprove -acc user@example.com -jid bob@example.com} msg] $msg \
            [llength [$::_client.conn get_written]]
    } -result {1 {the server does not support subscription pre-approval} 0}

# -- XEP-0237 roster versioning ------------------------------------------------

# The last roster get the client wrote, or "".
proc rp_last_get {} {
    set found ""
    foreach st [$::_client.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @type] eq "get"
                && [llength [xsearch $st query -ns jabber:iq:roster]]} {
            set found $st
        }
    }
    return $found
}

# The ver the roster get $st carried, or MISSING when it carried none.
proc rp_sent_ver {st} {
    dict getdef [dict get [xsearch $st query -get node] attrs] ver MISSING
}

# Answer the roster get $st with an empty IQ result: nothing changed.
proc rp_unchanged {st} {
    $::_client.conn feed [j iq -type result -id [xsearch $st -get @id]]
}

proc rp_stored_ver {} {
    [$::_client store] roster_version [$::_client account_id]
}

test roster-ver-full-result-replaces-and-stores-ver \
    {a full roster answering a versioned fetch replaces every stored item and records its ver, which the next fetch sends} \
    {*}$roster_common \
    -body {
        rp_push p1 {{-jid old@example.com -subscription both}} -ver v1
        rp_result {{-jid alice@example.com -subscription both -name Alice}
                   {-jid bob@example.com -subscription to}} v5
        $::_client.conn clear
        $::_client roster request
        list [rp_roster] [rp_stored_ver] [rp_sent_ver [rp_last_get]]
    } -result {{{alice@example.com Alice both} {bob@example.com {} to}} v5 v5}

test roster-ver-empty-result-keeps-the-store \
    {an empty IQ result to a fetch with a stored ver keeps the rows and the ver, and says clear as a full fetch does} \
    {*}$roster_common \
    -body {
        rp_result {{-jid alice@example.com -subscription both -name Alice}} v5
        set ::rp_events {}
        $::_client.conn clear
        $::_client roster request
        set get [rp_last_get]
        rp_unchanged $get
        list [rp_sent_ver $get] [rp_roster] [rp_stored_ver] $::rp_events
    } -result {v5 {{alice@example.com Alice both}} v5 {{clear {}}}}

test roster-ver-empty-result-calls-back \
    {a tokened request hears its command once the server says the stored roster is current} \
    {*}$roster_common \
    -body {
        rp_result {{-jid alice@example.com -subscription both}} v5
        set ::rp_done {}
        $::_client.conn clear
        $::_client roster request -command {apply {{e} { lappend ::rp_done ok $e }}}
        rp_unchanged [rp_last_get]
        set ::rp_done
    } -result {ok {}}

test roster-ver-pushes-advance-the-version \
    {each push is applied on its own and its ver stored after it: add, update and remove each move the version on} \
    {*}$roster_common \
    -body {
        rp_result {{-jid alice@example.com -subscription to}} v1
        set seen {}
        rp_push p1 {{-jid bob@example.com -subscription none}} -ver v2
        lappend seen [rp_stored_ver]
        rp_push p2 {{-jid alice@example.com -subscription both -name Al}} -ver v3
        lappend seen [rp_stored_ver]
        rp_push p3 {{-jid bob@example.com -subscription remove}} -ver v4
        lappend seen [rp_stored_ver]
        $::_client.conn clear
        $::_client roster request
        list $seen [rp_roster] [lrange $::rp_events 1 end] [rp_sent_ver [rp_last_get]]
    } -result {{v2 v3 v4} {{alice@example.com Al both}} {{add bob@example.com} {update alice@example.com} {remove bob@example.com}} v4}

test roster-ver-server-without-the-feature \
    {a server that does not advertise rosterver is asked with no ver and its full answer, without one, replaces the store as before} \
    {*}$roster_common \
    -body {
        $::_client.conn set_features {}
        rp_push p1 {{-jid old@example.com -subscription both}}
        rp_result {{-jid alice@example.com -subscription both}}
        set first [rp_sent_ver [rp_last_get]]
        rp_result {{-jid alice@example.com -subscription both}
                   {-jid carol@example.com -subscription from}}
        list $first [rp_sent_ver [rp_last_get]] [rp_roster] [rp_stored_ver] $::rp_events
    } -result {MISSING MISSING {{alice@example.com {} both} {carol@example.com {} from}} {} {{add old@example.com} {clear {}} {clear {}}}}

test roster-ver-cleared-with-the-roster \
    {a wipe of the roster store takes its version too, so the next fetch asks with ver="" for the whole roster} \
    {*}$roster_common \
    -body {
        rp_result {{-jid alice@example.com -subscription both}} v5
        [$::_client store] commit [list [::tacky::core::storage::op_roster_clear [$::_client account_id]]]
        $::_client.conn clear
        $::_client roster request
        list [rp_roster] [rp_stored_ver] [rp_sent_ver [rp_last_get]]
    } -result {{} {} {}}

test roster-ver-reconnect-sends-the-stored-version \
    {a fresh session's fetch on <Ready> carries the ver stored by the last one, and an unchanged answer leaves the roster as it was} \
    {*}$roster_common \
    -body {
        rp_result {{-jid alice@example.com -subscription both -name Alice}} v5
        rp_push p1 {{-jid bob@example.com -subscription to}} -ver v6
        set ::rp_events {}
        $::_client.conn clear
        $::_client.conn fire_ready 0
        set get [rp_last_get]
        rp_unchanged $get
        list [rp_sent_ver $get] [rp_roster] [rp_stored_ver] $::rp_events
    } -result {v6 {{alice@example.com Alice both} {bob@example.com {} to}} v6 {{clear {}}}}

test roster-ver-resume-does-not-refetch \
    {a resumed stream (XEP-0198) sends no roster get: the pushes it missed are replayed by the server} \
    {*}$roster_common \
    -body {
        rp_result {{-jid alice@example.com -subscription both}} v5
        $::_client.conn clear
        $::_client.conn fire_ready 1
        rp_last_get
    } -result {}

# -- our presence to a contact whose item just went both (CW) ---------------
# ejabberd 26.09 keeps a contact's caps only from a presence that comes while
# the item is from or both; when both sides approve at once ours came on to
# and their session never sends our PEP until our next presence. An
# item going to -> both or from -> both gets our presence, directed, once.

# The stream up and our broadcast presence on it, then a clean wire.
proc rp_online {} {
    $::_client.conn fire_state connected
    $::_client InitialPresence
    $::_client.conn clear
}

# The presences written: {to type has-caps} each.
proc rp_presences {} {
    set out {}
    foreach st [$::_client.conn get_written] {
        if {[dict get $st tag] ne "presence"} continue
        lappend out [list [xsearch $st -get @to] [xsearch $st -get @type] \
            [llength [xsearch $st c -ns http://jabber.org/protocol/caps]]]
    }
    return $out
}

test roster-mutual-from-to-both-says-presence {CW: to -> both sends our presence, with our caps, to the contact's bare JID once} \
    {*}$roster_common \
    -body {
        rp_online
        rp_push p1 {{-jid alice@example.com -subscription to}}
        set before [rp_presences]
        rp_push p2 {{-jid alice@example.com -subscription both}}
        set after [rp_presences]
        rp_push p3 {{-jid alice@example.com -name Alice -subscription both}}
        list $before $after [rp_presences]
    } -result {{} {{alice@example.com {} 1}} {{alice@example.com {} 1}}}

test roster-mutual-from-from-both-says-presence {CW: from -> both sends our presence to the contact, show and status as broadcast} \
    {*}$roster_common \
    -body {
        $::_client presence set -show away -status lunch
        rp_online
        rp_push p1 {{-jid Alice@Example.com -subscription from}}
        rp_push p2 {{-jid alice@example.com -subscription both}}
        set st [lindex [lmap s [$::_client.conn get_written] {
            if {[dict get $s tag] ne "presence"} continue; set s }] 0]
        list [xsearch $st -get @to] [xsearch $st show -get body] [xsearch $st status -get body]
    } -result {alice@example.com away lunch}

test roster-mutual-other-transitions-say-nothing {CW: a new item at both, none -> both, both -> both and to -> from send no presence} \
    {*}$roster_common \
    -body {
        rp_online
        rp_push p1 {{-jid a@example.com -subscription both}}
        rp_push p2 {{-jid b@example.com -subscription none}}
        rp_push p3 {{-jid b@example.com -subscription both}}
        rp_push p4 {{-jid a@example.com -subscription both}}
        rp_push p5 {{-jid c@example.com -subscription to}}
        rp_push p6 {{-jid c@example.com -subscription from}}
        rp_presences
    } -result {}

test roster-mutual-full-roster-says-nothing {CW: a full roster result moving an item to both sends no presence (the broadcast covers it)} \
    {*}$roster_common \
    -body {
        rp_online
        rp_push p1 {{-jid alice@example.com -subscription to}}
        rp_result {{-jid alice@example.com -subscription both}} v9
        rp_presences
    } -result {}

test roster-mutual-offline-says-nothing {CW: no presence while the stream is down, or before this stream said our broadcast presence} \
    {*}$roster_common \
    -body {
        rp_online
        $::_client.conn fire_state disconnected
        rp_push p1 {{-jid alice@example.com -subscription to}}
        rp_push p2 {{-jid alice@example.com -subscription both}}
        set down [rp_presences]
        $::_client.conn fire_state connected
        # A stream that has not said our broadcast presence yet.
        set [$::_client info vars WirePresence] ""
        rp_push p3 {{-jid bob@example.com -subscription from}}
        rp_push p4 {{-jid bob@example.com -subscription both}}
        list $down [rp_presences]
    } -result {{} {}}

test roster-mutual-blocked-says-nothing {CW: a contact we block gets no presence when its item goes both} \
    {*}$roster_common \
    -body {
        rp_online
        $::_client.conn feed [j iq -type set -id b1 {
            j block -ns urn:xmpp:blocking { j item -jid alice@example.com }
        }]
        rp_push p1 {{-jid alice@example.com -subscription to}}
        rp_push p2 {{-jid alice@example.com -subscription both}}
        rp_presences
    } -result {}

