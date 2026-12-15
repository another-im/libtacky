# Tests for a legacy synced list (pte_seal.tcl tacky_pte_list -legacy 1):
# an old node an owner reads once to move its list into the sync store
# (docs/protocol/sync-0.md section 7.5). Read only at `want` (the next
# session's when none is up), applied under the list's rules, never
# published, no +notify, no PEP events, -settled once its read is answered
# (an empty node, item-not-found, counts), never for a read that failed
# (-unread then); `pte_seal retire` drops a list for good; and the
# sync store's move helpers (moved, was_moved, mark_moved).
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_EX https://ns.another.im/ex/0

set lg_env [tacky_env -mock conn -own-pep 1 -account $acc -extra-setup {
    set ::lg_applied {}
    set ::lg_settled 0
    set ::lg_unread 0
    set ::lg_stamp 0
    set ::lg_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
} -extra-cleanup {
    lassign $::lg_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    ::drafts_h::cleanup
    unset -nocomplain ::lg_applied ::lg_settled ::lg_unread ::lg_stamp ::lg_saved
}]

proc lg_up {} { ::drafts_h::up $::_client $::acc laptop }
proc lg_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}

# The legacy list `ex` on $NS_EX: its stamp ::lg_stamp, each list applied
# appended to ::lg_applied, each -settled and -unread counted.
proc lg_list {{legacy 1}} {
    set unread [expr {$legacy ? [list -unread {apply {{} { incr ::lg_unread }}}] : {}}]
    $::_client pte_seal sync ex -node $::NS_EX -legacy $legacy -what "ex entries" -list "an ex list" \
        -stamp {apply {{} { return $::lg_stamp }}} \
        -snapshot {apply {{} { list $::lg_stamp [::tacky::core::xml::write [j ex -ns $::NS_EX]] }}} \
        -apply {apply {{ts xml from} { lappend ::lg_applied [list $ts $xml]; return 0 }}} \
        -settled {apply {{} { incr ::lg_settled }}} {*}$unread
}

proc lg_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}

proc lg_item {o ts {body old}} {
    ::drafts_h::pteFromOther $::_client $o $::NS_EX current $ts \
        [::tacky::core::xml::write [j ex -ns $::NS_EX -body $body]]
}

# How many reads of the node this client sent.
proc lg_reads {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq $::NS_EX} { incr n }
    }
    return $n
}

proc lg_publishes {} { llength [lsearch -all -index 1 -exact [::drafts_srv publishes] $::NS_EX] }

proc lg_features {} {
    $::_client conn feed [j iq -type get -from $::acc/phone -to $::acc/laptop -id d1 {
        j query -ns http://jabber.org/protocol/disco#info
    }]
    xsearch [lindex [$::_client conn get_written] end] query feature -gather @var
}

test pte-legacy-a-list-is-read-only-at-want-and-applied {a legacy list's node is not read at <Ready>; at want it is read once, the newer list applied under its rules, and -settled called} \
    {*}$lg_env -body {
        set o [lg_other]
        lg_list
        lg_up
        ::drafts_srv put $acc $NS_EX current [lg_item $o 100]
        $::_client conn fire_ready 0
        lg_settle
        set before [list [lg_reads] $::lg_applied $::lg_settled]
        $::_client pte_seal want ex
        lg_settle
        $::_client pte_seal want ex
        lg_settle
        list $before [lg_reads] [lmap a $::lg_applied {lindex $a 0}] \
            [string match *old* [lindex $::lg_applied 0 1]] $::lg_settled
    } -result {{0 {} 0} 1 100 1 1}

test pte-legacy-a-list-never-publishes {a legacy list ahead of its node puts nothing up: not after its read, not at publish; caps carry no +notify for its node} \
    {*}$lg_env -body {
        set o [lg_other]
        set ::lg_stamp [expr {[tacky::clock microseconds]}]
        lg_list
        lg_up
        ::drafts_srv put $acc $NS_EX current [lg_item $o 100]
        $::_client pte_seal want ex
        lg_settle
        $::_client pte_seal publish ex
        lg_settle
        list [lg_publishes] $::lg_settled [expr {"$NS_EX+notify" in [lg_features]}]
    } -result {0 1 0}

test pte-legacy-a-plain-list-still-publishes-and-notifies {the same list without -legacy goes up when ahead and carries +notify: what the legacy mode turns off} \
    {*}$lg_env -body {
        lg_other
        set ::lg_stamp [expr {[tacky::clock microseconds]}]
        lg_list 0
        lg_up
        lg_settle
        list [expr {[lg_publishes] > 0}] [expr {"$NS_EX+notify" in [lg_features]}]
    } -result {1 1}

test pte-legacy-an-event-of-the-node-is-ignored {a PEP event of a legacy list's node applies nothing} \
    {*}$lg_env -body {
        set o [lg_other]
        lg_list
        lg_up
        $::_client pte_seal want ex
        lg_settle
        ::drafts_h::event $::_client $acc $NS_EX current [lg_item $o 500 newer]
        lg_settle
        list $::lg_applied $::lg_settled
    } -result {{} 1}

test pte-legacy-settled-for-an-empty-node-not-for-an-error {-settled is called once the read is answered with nothing on the node (item-not-found); a read that fails, refused or failed with the stream, calls -unread instead and never -settled (no retry of its own), and the next session's want reads the node again and settles} \
    {*}$lg_env -body {
        set o [lg_other]
        lg_list
        lg_up
        $::_client pte_seal want ex
        lg_settle
        set empty [list $::lg_settled $::lg_unread]
        $::_client conn fire_ready 0
        lg_settle
        ::drafts_srv refuse_read $NS_EX internal-server-error
        $::_client conn clear
        $::_client pte_seal want ex
        lg_settle
        set refused [list $::lg_settled $::lg_unread [lg_reads] [$::_client pte_seal settling ex]]
        ::drafts_srv accept $NS_EX
        lg_settle
        lappend refused [lg_reads]
        ::drafts_srv put $acc $NS_EX current [lg_item $o 100]
        $::_client conn fire_ready 0
        lg_settle
        ::drafts_srv mute $NS_EX
        $::_client conn clear
        $::_client pte_seal want ex
        lg_settle
        $::_client iq failAll "the stream is gone"
        lg_settle
        set dropped [list $::lg_settled $::lg_unread [lg_reads]]
        ::drafts_srv unmute $NS_EX
        $::_client conn fire_ready 0
        lg_settle
        $::_client conn clear
        $::_client pte_seal want ex
        lg_settle
        list $empty $refused $dropped [lg_reads] $::lg_settled [lmap a $::lg_applied {lindex $a 0}]
    } -result {{1 0} {1 1 1 0 1} {1 2 1} 1 2 100}

test pte-legacy-a-want-with-no-session-reads-at-the-next {a want made while no session is up reads the node at the next <Ready>} \
    {*}$lg_env -body {
        set o [lg_other]
        lg_list
        lg_up
        ::drafts_srv put $acc $NS_EX current [lg_item $o 100]
        $::_client OnInterrupted gone
        $::_client pte_seal want ex
        set mid [list [lg_reads] $::lg_settled]
        $::_client conn fire_ready 0
        lg_settle
        lappend mid [lg_reads]
        list $mid [lmap a $::lg_applied {lindex $a 0}] $::lg_settled
    } -result {{0 0 1} 100 1}

test pte-legacy-retire-drops-the-list {a retired list reads nothing, publishes nothing and answers 0 for its stamp; its name may be declared again} \
    {*}$lg_env -body {
        set o [lg_other]
        lg_list 0
        lg_up
        lg_settle
        $::_client pte_seal retire ex
        set ::lg_stamp [expr {[tacky::clock microseconds]}]
        set n [lg_publishes]
        $::_client conn clear
        $::_client pte_seal want ex
        $::_client pte_seal publish ex
        ::drafts_h::event $::_client $acc $NS_EX current [lg_item $o 500 newer]
        $::_client conn fire_ready 0
        lg_settle
        set out [list [expr {[lg_publishes] - $n}] [lg_reads] $::lg_applied \
            [$::_client pte_seal nodeTs ex] [$::_client pte_seal settling ex] \
            [expr {"$NS_EX+notify" in [lg_features]}]]
        lg_list
        lappend out [expr {[$::_client pte_seal nodeTs ex] == 0}]
    } -result {0 0 {} 0 0 0 1}

test pte-legacy-the-move-helpers {moved says whether this device moved a type, was_moved whether the tier holds its marker; mark_moved writes moved/TYPE once and marks the device} \
    {*}$lg_env -body {
        lg_up
        set out [list [$::_client sync moved ex] [$::_client sync was_moved verified ex]]
        $::_client sync mark_moved verified ex
        set e [[$::_client sync tier verified] own_get moved/ex]
        $::_client sync mark_moved verified ex
        lappend out [$::_client sync moved ex] [$::_client sync was_moved verified ex] \
            [$::_client sync was_moved open ex] [dict get $e value] \
            [expr {[[$::_client sync tier verified] own_get moved/ex] eq $e}] \
            [$::_client setting get -key sync_moved:ex]
    } -result {0 0 1 1 0 {{}} 1 1}

# Issue 86 follow-up: a list sealed far ahead.

test pte-list-a-list-sealed-far-ahead-is-refused-and-ours-goes-up {a list on the node sealed in the year 9999 is refused (not applied, its stamp not taken as the node's), so the list here goes up over it after the read, stamped as it is; an event bringing it again applies and publishes nothing} \
    {*}$lg_env -body {
        set o [lg_other]
        set far 253402300799000000
        ::drafts_srv put $acc $NS_EX current [lg_item $o $far]
        set ::lg_stamp [expr {[tacky::clock microseconds] - 60000000}]
        lg_list 0
        lg_up
        lg_settle
        set up [list $::lg_applied [expr {[$::_client pte_seal nodeTs ex] == $::lg_stamp}] [expr {[lg_publishes] > 0}] \
            [expr {[::drafts_h::stamp [::drafts_srv item $acc $NS_EX current]] == $::lg_stamp}]]
        ::drafts_srv clear_publishes
        ::drafts_h::event $::_client $acc $NS_EX current [lg_item $o $far newer]
        lg_settle
        list $up $::lg_applied [lg_publishes]
    } -result [list {{} 1 1 1} {} 0]


cleanupTests
