# Our own presence across the two tiers (presencemod.tcl, "The two-tier
# store"; client.tcl CALL_MODULES): the show, status and priority set in
# either tier are kept in accounts.db as well, so a call-tier client -- its
# own store a throwaway, the account's settings shut with the main tier --
# says what the user chose rather than a plain available, and the full
# client built after it takes what was set meanwhile.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set BARE user@test.example.com

# A client of the account over accounts.db (::pst_calls), in TIER; STORE
# its own store when given, an ephemeral one otherwise.
proc pst_client {tier {store ""}} {
    catch {c destroy}
    set extra {}
    if {$store ne ""} { lappend extra -store $store }
    tacky_client c -host test.example.com -port 5222 \
        -username user -password pass -resource res \
        -tier $tier -call-store ::pst_calls -owner ::pst_owner {*}$extra
    c.conn configure -bound-jid $::BARE/res
}

proc pst_ready {} {
    c.conn clear
    c.conn fire_ready 0
}

proc ::pst_owner {args} { ::tacky {*}$args }

# The last own broadcast presence written (no to=), as {show status priority}.
proc pst_last_presence {} {
    set p ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] ne "presence"} continue
        if {[xsearch $st -get @to] ne "" || [xsearch $st -get @type] ne ""} continue
        set p $st
    }
    if {$p eq ""} { return none }
    list [xsearch $p show -get body] [xsearch $p status -get body] \
        [xsearch $p priority -get body]
}

proc pst_own {} {
    set o [c presence own]
    list [dict get $o show] [dict get $o status] [dict get $o priority] \
        [dict get $o follow_mood]
}

set pst_env [tacky_env -mock conn -extra-setup {
    tacky_store ::pst_calls
    ::pst_calls account_id $::BARE
} -extra-cleanup {
    catch {c destroy}
    catch {old destroy}
    catch {::pst_calls destroy}
    catch {::pst_aps destroy}
}]

test presence-tiers-call-tier-says-the-show-set {a call-tier client built after the full tier set away says away at its fresh bind, not a plain available} \
    {*}$pst_env -body {
        pst_client full
        pst_ready
        c presence set -show away -status "on the bus" -priority 5
        pst_client call
        pst_ready
        list [pst_own] [pst_last_presence]
    } -result {{away {on the bus} 5 0} {away {on the bus} 5}}

test presence-tiers-call-tier-idle-keeps-the-show {the call tier's own presence sent again for an idle time (the page's set_idle on the lock) keeps the show set} \
    {*}$pst_env -body {
        pst_client full
        pst_ready
        c presence set -show dnd
        pst_client call
        pst_ready
        c.conn clear
        c presence set_idle -since [expr {([clock seconds] - 600) * 1000000}]
        lindex [pst_last_presence] 0
    } -result dnd

test presence-tiers-call-tier-set-is-the-next-full-clients {a show set in the call tier (the tray's Status menu while the messages are locked) is the next full client's, and its own store keeps it} \
    {*}$pst_env -body {
        tacky_store ::pst_aps
        pst_client full ::pst_aps
        pst_ready
        c presence set -show away
        pst_client call
        pst_ready
        c presence set -show xa
        pst_client full ::pst_aps
        set own [pst_own]
        pst_ready
        list $own [pst_last_presence] [c setting get -key presence_show]
    } -result {{xa {} 0 1} {xa {} {}} xa}

test presence-tiers-full-tier-without-a-copy-writes-one {a full client whose own store holds a show and accounts.db no copy yet (an older libtacky) writes the copy at construction, for the call tier after it} \
    {*}$pst_env -body {
        tacky_store ::pst_aps
        tacky_client old -host test.example.com -port 5222 \
            -username user -password pass -resource res -store ::pst_aps
        old presence set -show away
        old destroy
        set before [::pst_calls module_get_text [::pst_calls account_find $::BARE] presence own]
        pst_client full ::pst_aps
        pst_client call
        pst_ready
        list $before [lindex [pst_last_presence] 0]
    } -result {{} away}

test presence-tiers-no-copy-is-available {with nothing kept anywhere the call tier is available, as a fresh account is} \
    {*}$pst_env -body {
        pst_client call
        pst_ready
        list [pst_own] [pst_last_presence]
    } -result {{available {} 0 1} {{} {} {}}}

test presence-tiers-call-tier-says-the-mood-text {a status following our mood goes out from the call tier, which has no mood module, as the full tier last sent it} \
    {*}$pst_env -body {
        pst_client full
        pst_ready
        c presence set -show away -follow_mood 1
        c mood set -mood happy -text "on holiday"
        foreach iq [lreverse [c.conn get_written]] {
            if {[xsearch $iq pubsub publish -get @node] eq "http://jabber.org/protocol/mood"} {
                c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $::BARE]
                break
            }
        }
        update
        pst_client call
        pst_ready
        list [pst_own] [pst_last_presence]
    } -result {{away {on holiday} 0 1} {away {on holiday} {}}}

cleanupTests
