# Push in the call tier (push.tcl, "The two-tier store"; client.tcl
# CALL_MODULES): a call-tier client enables the device's declared targets on
# every fresh session, the messages locked, from the copy both tiers keep in
# accounts.db; what either tier declares or removes is the other's at its
# next construction; and the mute lists the full tier last worked out go
# with the call tier's enables.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set BARE user@test.example.com

# A client of the account over accounts.db (::pt_calls), in TIER, its
# session up and fresh.
proc pt_client {tier} {
    catch {c destroy}
    tacky_client c -host test.example.com -port 5222 \
        -username user -password pass -resource res \
        -tier $tier -call-store ::pt_calls -owner ::pt_owner
    c.conn configure -bound-jid $::BARE/res
}

proc pt_ready {} {
    c.conn clear
    c.conn fire_ready 0
}

# Whatever the client asks its owner, the fixture's backend answers.
proc ::pt_owner {args} { ::tacky {*}$args }

# The <enable/>s written, as {node {var value ...}} with the list-multi
# fields' values as lists.
proc pt_enables {} {
    set out {}
    foreach iq [c.conn get_written] {
        set en [lindex [xsearch $iq enable -ns urn:xmpp:push:0] 0]
        if {$en eq ""} continue
        set fields {}
        foreach f [xsearch $en x field] {
            set var [xsearch $f -get @var]
            if {$var eq "FORM_TYPE"} continue
            lappend fields $var [xsearch $f value -gather body]
        }
        lappend out [list [xsearch $en -get @node] $fields]
    }
    return $out
}

proc pt_disables {} {
    set out {}
    foreach iq [c.conn get_written] {
        set d [lindex [xsearch $iq disable -ns urn:xmpp:push:0] 0]
        if {$d ne ""} { lappend out [xsearch $d -get @node] }
    }
    return $out
}

proc pt_copy {} {
    set acc [::pt_calls account_find $::BARE]
    ::pt_calls module_get_text $acc push declared
}

proc pt_put_copy {targets {removed {}}} {
    set acc [::pt_calls account_id $::BARE]
    ::pt_calls commit [list [::tacky::core::storage::op_module_put_text \
        $acc push declared [list 1 $targets $removed]]]
}

proc pt_target {node {options {pushModule fcm}}} {
    dict create "push.example.org\x1f$node" \
        [dict create serviceJid push.example.org node $node options $options muteLists 1]
}

set pt_env [tacky_env -mock conn -extra-setup {
    tacky_store ::pt_calls
    ::pt_calls account_id $::BARE
} -extra-cleanup {
    catch {c destroy}
    catch {::pt_calls destroy}
}]

test push-tiers-call-tier-enables-the-declared-targets {a call-tier client sends every target in accounts.db's copy at its fresh session} \
    {*}$pt_env -body {
        pt_put_copy [dict merge [pt_target tok-a] [pt_target tok-b {apushCalls also}]]
        pt_client call
        pt_ready
        list [c has push] [lsort -index 0 [pt_enables]]
    } -result {1 {{tok-a {pushModule fcm}} {tok-b {apushCalls also}}}}

test push-tiers-call-tier-with-nothing-declared-sends-nothing {no copy in accounts.db: the call tier enables nothing} \
    {*}$pt_env -body {
        pt_client call
        pt_ready
        list [pt_enables] [c push targets]
    } -result {{} {}}

test push-tiers-full-tier-writes-the-copy {a full client's set_target and remove_target are kept in accounts.db too, a removal pending until the server answers its disable} \
    {*}$pt_env -body {
        pt_client full
        pt_ready
        c push set_target -serviceJid push.example.org -node tok-1 -options {pushModule fcm}
        set one [dict keys [lindex [pt_copy] 1]]
        c push set_target -serviceJid push.example.org -node tok-2 -options {pushModule fcm}
        c push remove_target -serviceJid push.example.org -node tok-1
        set pending [dict keys [lindex [pt_copy] 2]]
        foreach iq [c.conn get_written] {
            if {[xsearch $iq disable -ns urn:xmpp:push:0] eq ""} continue
            c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from [xsearch $iq -get @to]]
        }
        update idletasks
        set copy [pt_copy]
        list $one [lindex $copy 0] [dict keys [lindex $copy 1]] $pending [dict keys [lindex $copy 2]]
    } -result [list [list "push.example.org\x1ftok-1"] 1 [list "push.example.org\x1ftok-2"] [list "push.example.org\x1ftok-1"] {}]

test push-tiers-full-then-call {what the full tier declared is enabled by the call-tier client built after it (the main tier closed)} \
    {*}$pt_env -body {
        pt_client full
        pt_ready
        c push set_target -serviceJid push.example.org -node tok-1 -options {pushModule fcm}
        pt_client call
        pt_ready
        lindex [pt_enables] 0 0
    } -result tok-1

test push-tiers-call-tier-declares-for-the-full-tier {a token declared in the call tier (the old one removed, its disable not answered) is the next full client's, which sends the disable again, and its own store gets it} \
    {*}$pt_env -body {
        pt_put_copy [pt_target tok-old]
        pt_client call
        pt_ready
        c push set_target -serviceJid push.example.org -node tok-new -options {pushModule fcm}
        c push remove_target -serviceJid push.example.org -node tok-old
        set sent [list [lindex [pt_enables] end 0] [pt_disables]]
        pt_client full
        set nodes [lmap t [c push targets] { dict get $t node }]
        set own [dict keys [[c store] module_get_text [c account_id] push targets]]
        pt_ready
        list $sent $nodes $own [lmap e [pt_enables] { lindex $e 0 }] [pt_disables]
    } -result [list {tok-new tok-old} tok-new [list "push.example.org\x1ftok-new"] tok-new tok-old]

test push-tiers-removed-offline-is-disabled-by-the-call-tier {a target removed with no session is disabled at the call tier's next fresh session and dropped from the copy once answered} \
    {*}$pt_env -body {
        pt_put_copy {} [dict create "push.example.org\x1ftok-gone" \
            [dict create serviceJid push.example.org node tok-gone]]
        pt_client call
        pt_ready
        set before [pt_disables]
        foreach iq [c.conn get_written] {
            if {[xsearch $iq disable -ns urn:xmpp:push:0] eq ""} continue
            c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $::BARE]
        }
        list $before [dict size [lindex [pt_copy] 2]]
    } -result {tok-gone 0}

test push-tiers-full-tier-without-a-copy-writes-one {a full client whose .aps has targets and accounts.db no copy yet (an older libtacky) writes the copy at construction} \
    {*}$pt_env -body {
        tacky_store ::pt_own
        set acc [::pt_own account_id $::BARE]
        ::pt_own commit [list [::tacky::core::storage::op_module_put_text $acc push targets \
            [pt_target tok-aps]]]
        tacky_client c -host test.example.com -port 5222 \
            -username user -password pass -resource res \
            -store ::pt_own -call-store ::pt_calls -owner ::pt_owner
        set copy [pt_copy]
        c destroy
        ::pt_own destroy
        list [lindex $copy 0] [dict keys [lindex $copy 1]]
    } -result [list 1 [list "push.example.org\x1ftok-aps"]]

test push-tiers-call-tier-sends-the-kept-mute-lists {the mute lists the full tier last sent go with the call tier's enables, not none} \
    {*}$pt_env -body {
        pt_client full
        pt_ready
        c chats mute -jid muted@example.com
        c push set_target -serviceJid push.example.org -node tok-1 -options {pushModule fcm}
        set full [lindex [pt_enables] end 1]
        pt_client call
        pt_ready
        list $full [lindex [pt_enables] 0 1]
    } -result {{pushModule fcm apushMuted muted@example.com} {pushModule fcm apushMuted muted@example.com}}

test push-tiers-no-lists-kept-for-a-target-that-declines-them {a target with -muteLists 0 keeps no lists in accounts.db} \
    {*}$pt_env -body {
        pt_client full
        pt_ready
        c chats mute -jid muted@example.com
        c push set_target -serviceJid push.example.org -node tok-1 -options {pushModule fcm} -muteLists 0
        c push MuteLists
        ::pt_calls module_get_text [::pt_calls account_find $::BARE] push lists
    } -result {}

# The account's disco#info answered with FEATURES.
proc pt_disco {features} {
    foreach iq [c.conn get_written] {
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $iq -get @to] eq $::BARE} { set found $iq }
    }
    c.conn feed [j iq -type result -id [xsearch $found -get @id] -from $::BARE {
        j query -ns http://jabber.org/protocol/disco#info { foreach f $features { j feature -var $f } }
    }]
    update idletasks
}

proc pt_quiet {ms} {
    set flag [testwait::Flag]
    after $ms [list set $flag 1]
    testwait::Block $flag 10000 "a quiet $ms ms"
}

proc pt_kept {} {
    set acc [::pt_calls account_find $::BARE]
    set kept [::pt_calls module_get_text $acc push lists]
    if {$kept eq ""} { return CLEARED }
    lsort [dict get $kept muted]
}

proc pt_public {args} {
    c push set_public_target -serviceJid push.another.im -node TOKEN -module webpush {*}$args
    foreach iq [c.conn get_written] {
        if {[xsearch $iq command -ns http://jabber.org/protocol/commands] ne ""} { set cmd $iq }
    }
    c.conn feed [j iq -type result -id [xsearch $cmd -get @id] -from push.another.im {
        j command -ns http://jabber.org/protocol/commands -node https://ns.another.im/push/register/0 -status completed {
            j x -ns jabber:x:data -type result { j field -var secret { j value -body 1.S } }
        }
    }]
    update idletasks
}

test push-tiers-kept-lists-survive-an-unknown-probe {a public apush target's kept lists follow a mute made before the account's disco#info answered (the stream closed), not cleared by it} \
    {*}$pt_env -body {
        ::tacky setting set -key push_mute_debounce_ms -value 50
        pt_client full
        pt_ready
        pt_disco {urn:xmpp:push:0 https://ns.another.im/push/apush/0}
        c chats mute -jid alice@example.com
        pt_public -options {apushEncryptionPublicKey KEY=}
        pt_quiet 200
        set before [pt_kept]
        c bus publish <Disconnect>
        c chats mute -jid carol@example.com
        pt_quiet 200
        list $before [pt_kept]
    } -result {alice@example.com {alice@example.com carol@example.com}}

test push-tiers-the-call-tier-knows-a-level-taken-away {the lists kept for the call tier follow a level taken away (notify forget) and a mute's early end, not the mute} \
    {*}$pt_env -body {
        ::tacky setting set -key push_mute_debounce_ms -value 20
        pt_client full
        pt_ready
        c push set_target -serviceJid push.example.org -node tok-1 -options {pushModule fcm}
        foreach n {a b c} { c chats mute -jid $n@example.com -until 3600 }
        pt_quiet 100
        set muted [llength [pt_kept]]
        c notify forget -chat a@example.com
        c chats mute -jid b@example.com -until 0
        pt_quiet 100
        pt_client call
        pt_ready
        list $muted [lmap m [dict get [lindex [pt_enables] 0 1] apushMuted] { lindex $m 0 }]
    } -result {3 c@example.com}

test push-tiers-the-call-tier-keeps-the-tigase-filters {where the account names the tigase filters, the call tier's enable carries the muted chats too, which the full tier keeps for it; not after -muteLists 0} \
    {*}$pt_env -body {
        set out {}
        foreach m {1 0} {
            pt_client full
            pt_ready
            pt_disco {urn:xmpp:push:0 tigase:push:filter:muted:0}
            c chats mute -jid alice@example.com
            pt_public -muteLists $m
            c push MuteFire
            c bus publish <Disconnect>
            c push MuteFire
            lappend out [pt_kept]
            pt_client call
            pt_ready
            pt_disco {urn:xmpp:push:0 tigase:push:filter:muted:0}
            foreach iq [c.conn get_written] {
                if {[xsearch $iq enable -ns urn:xmpp:push:0] ne ""} { set last $iq }
            }
            lappend out [xsearch $last enable muted item -gather @jid]
        }
        set out
    } -result {alice@example.com alice@example.com CLEARED {}}

cleanupTests
