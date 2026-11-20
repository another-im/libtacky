# A presence flood at login, as a transport (telegabber) sends one: every
# contact of a large roster flapping online and offline with a new status
# line each time, some with XEP-0115 caps and some with XEP-0153 photo
# hashes, and a few strangers among them. What the host sees has to be
# bounded by the contacts, not by the stanzas, and the work per stanza by a
# constant, not by the roster (presencemod.tcl's coalescing, chatlist.tcl's
# lookup by JID).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set flood_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

set ::FLOOD_CONTACTS 500
set ::FLOOD_ROUNDS 20
set ::FLOOD_STRANGERS 50
set ::FLOOD_STRANGER_ROUNDS 4
# A handful of client versions, as a transport's users run a few apps.
set ::FLOOD_VERS {ver0= ver1= ver2= ver3=}

proc flood_contact {i} { return c$i@telegram.example.com }

# Fisher-Yates over rand(), which flood_build seeds.
proc flood_shuffle {l} {
    for {set i [expr {[llength $l] - 1}]} {$i > 0} {incr i -1} {
        set k [expr {int(rand() * ($i + 1))}]
        set t [lindex $l $i]
        lset l $i [lindex $l $k]
        lset l $k $t
    }
    return $l
}

# The stanzas of the flood, in the order they arrive, and the last state
# each JID was left in: a dict jid -> {show status}. Seeded: the same
# flood every run.
proc flood_build {} {
    expr {srand(20261006)}
    set shows {available away xa dnd chat}
    set order {}
    for {set i 0} {$i < $::FLOOD_CONTACTS} {incr i} { lappend order [flood_contact $i] }
    set strangers {}
    for {set i 0} {$i < $::FLOOD_STRANGERS} {incr i} { lappend strangers s$i@telegram.example.com }
    set stanzas {}
    set final {}
    for {set r 0} {$r < $::FLOOD_ROUNDS} {incr r} {
        # Each round reaches every contact once, in a shuffled order, and
        # a stranger now and then.
        set round [flood_shuffle $order]
        if {$r < $::FLOOD_STRANGER_ROUNDS} { lappend round {*}$strangers }
        foreach jid $round {
            regexp {^[cs](\d+)@} $jid -> i
            set from $jid/telegram
            if {rand() < 0.4} {
                lappend stanzas [j presence -from $from -type unavailable]
                dict set final $jid {offline {}}
                continue
            }
            set show [lindex $shows [expr {int(rand() * 5)}]]
            set status "status $i/$r [expr {int(rand() * 1000)}]"
            set ver [expr {$i % 5 == 0
                ? [lindex $::FLOOD_VERS [expr {$i % [llength $::FLOOD_VERS]}]] : ""}]
            set photo [expr {$i % 7 == 0 ? [::sha1::sha1 -hex photo$i] : ""}]
            lappend stanzas [j presence -from $from {
                if {$show ne "available"} { j show -body $show }
                j status -body $status
                if {$ver ne ""} {
                    j c -ns http://jabber.org/protocol/caps -hash sha-1 \
                        -node https://telegabber.example -ver $ver
                }
                if {$photo ne ""} {
                    j x -ns vcard-temp:x:update { j photo -body $photo }
                }
            }]
            dict set final $jid [list $show $status]
        }
    }
    return [list $stanzas $final]
}

proc flood_roster {} {
    for {set i 0} {$i < $::FLOOD_CONTACTS} {incr i} {
        c roster StoreItem [j item -jid [flood_contact $i] -name "Contact $i" -subscription both]
    }
}

# Run the event loop until nothing coalesced is left to say, or 10 s.
proc flood_settle {} {
    set deadline [expr {[clock milliseconds] + 10000}]
    while {[c presence pendingChanged] > 0 && [clock milliseconds] < $deadline} {
        after 50 {set ::flood_tick 1}
        vwait ::flood_tick
    }
    c presence pendingChanged
}

# The disco#info requests written so far, one per caps ver asked.
proc flood_caps_iqs {} {
    llength [lmap s [c.conn get_written] {
        if {[xsearch $s query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        set s
    }]
}

# The whole flood, fed and settled: a dict of what was counted and timed.
proc flood_run {} {
    flood_roster
    c chatlist get
    lassign [flood_build] stanzas final
    set ::flood_presence 0
    set ::flood_items 0
    set ::flood_removes 0
    set ::flood_stranger_items 0
    set ::flood_per_jid {}
    tacky listen presence <Changed> {apply {{ev} {
        if {[dict exists $ev -jid]} {
            incr ::flood_presence
            dict incr ::flood_per_jid [dict get $ev -jid]
        }
    }}}
    tacky listen chatlist <Item> {apply {{ev} {
        incr ::flood_items
        if {[string match s* [dict get $ev -jid]]} { incr ::flood_stranger_items }
    }}}
    tacky listen chatlist <Remove> {apply {{ev} { incr ::flood_removes }}}
    c.conn clear
    set t0 [clock milliseconds]
    foreach s $stanzas { c.conn feed $s }
    set fed [expr {[clock milliseconds] - $t0}]
    set left [flood_settle]
    dict create stanzas [llength $stanzas] final $final fed_ms $fed left $left \
        presence $::flood_presence items $::flood_items removes $::flood_removes \
        stranger_items $::flood_stranger_items caps_iqs [flood_caps_iqs] \
        most_per_jid [tcl::mathfunc::max 0 {*}[dict values $::flood_per_jid]]
}

# The feed's wall-clock bound: about 3x what it takes in the container
# (1.3-2.0 s on 2026-10-06), where before the coalescing and the lookup by
# JID the same flood took 13.5 s, with a <Changed> per stanza (10,200)
# and 7,646 chat list rows rebuilt.
set ::FLOOD_BOUND_MS 6000

set ::FLOOD_JIDS [expr {$::FLOOD_CONTACTS + $::FLOOD_STRANGERS}]

test presence-flood-bounded {10,000 flapping presences: events bounded by the contacts, the feed by seconds, the last state kept} \
    {*}$flood_common -body {
        set r [flood_run]
        if {[info exists ::env(TACKY_VERBOSE)] && $::env(TACKY_VERBOSE)} {
            puts stderr "presence flood: [dict get $r stanzas] stanzas fed in [dict get $r fed_ms] ms;\
            [dict get $r presence] presence <Changed>, [dict get $r items] chatlist <Item>,\
                [dict get $r caps_iqs] caps queries"
        }
        set final [dict get $r final]
        # A sample of contacts and strangers: what `get` says is the last
        # stanza's state.
        set wrong {}
        foreach jid [concat [lmap i {0 1 7 35 70 123 250 499} { flood_contact $i }] \
                {s0@telegram.example.com s49@telegram.example.com}] {
            lassign [dict get $final $jid] show status
            set got [c presence get -jid $jid]
            if {[dict get $got show] ne $show || [dict get $got status] ne $status} {
                lappend wrong $jid [list $show $status] [list [dict get $got show] [dict get $got status]]
            }
        }
        list stanzas [dict get $r stanzas] \
            left [dict get $r left] \
            presence-bounded [expr {[dict get $r presence] <= 2 * $::FLOOD_JIDS}] \
            per-jid-bounded [expr {[dict get $r most_per_jid] <= 2}] \
            items-bounded [expr {[dict get $r items] <= 2 * $::FLOOD_CONTACTS}] \
            strangers-silent [list [dict get $r stranger_items] [dict get $r removes]] \
            caps-bounded [expr {[dict get $r caps_iqs] <= [llength $::FLOOD_VERS]}] \
            fast [expr {[dict get $r fed_ms] < $::FLOOD_BOUND_MS}] \
            wrong $wrong
    } -result {stanzas 10200 left 0 presence-bounded 1 per-jid-bounded 1 items-bounded 1 strangers-silent {0 0} caps-bounded 1 fast 1 wrong {}}

# The chat list after the flood is what the presences left, not what
# came first: each contact's row carries its last show.
test presence-flood-chatlist-settles {after the flood, every row's dot is the contact's last show} \
    {*}$flood_common -body {
        set r [flood_run]
        set final [dict get $r final]
        set wrong 0
        foreach e [c chatlist get] {
            set jid [dict get $e jid]
            lassign [dict get $final $jid] show
            set want [expr {$show eq "offline" ? "" : $show}]
            if {[dict get $e presence] ne $want} { incr wrong }
        }
        set wrong
    } -result 0


# -- the coalescing contract, small ------------------------------------------

# n contacts' first presence, one each, as fast as the feed goes.
proc flood_burst {n {show away}} {
    for {set i 0} {$i < $n} {incr i} {
        c.conn feed [j presence -from b$i@example.com/x { j show -body $show }]
    }
}

test presence-coalesce-few-go-out-at-once {while changes are few each one is a <Changed> as it happens} \
    {*}$flood_common -body {
        set ::evs {}
        tacky listen presence <Changed> {apply {{ev} { lappend ::evs [dict get $ev -jid] }}}
        flood_burst 5
        list [llength $::evs] [c presence pendingChanged]
    } -result {5 0}

test presence-coalesce-state-is-current-before-the-event {past the burst a change is noted, `get` says it at once, and the flush says it once with the last state} \
    {*}$flood_common -body {
        set ::evs {}
        tacky listen presence <Changed> {apply {{ev} {
            lappend ::evs [list [dict get $ev -jid] [dict get $ev -show]]
        }}}
        flood_burst 40
        set before [llength $::evs]
        # b39 flaps on: away, gone, dnd -- one event, with dnd.
        c.conn feed [j presence -from b39@example.com/x -type unavailable]
        c.conn feed [j presence -from b39@example.com/x { j show -body dnd }]
        set now [dict get [c presence get -jid b39@example.com] show]
        set pending [c presence pendingChanged]
        flood_settle
        list $before $now $pending [llength $::evs] [lindex $::evs end] \
            [llength [lsearch -all -index 0 $::evs b39@example.com]]
    } -result {32 dnd 8 40 {b39@example.com dnd} 1}

test presence-coalesce-dropped-on-disconnect {a disconnect drops what was still to be said: its clear covers it, and nothing follows} \
    {*}$flood_common -body {
        set ::evs {}
        tacky listen presence <Changed> {apply {{ev} {
            lappend ::evs [dict getdef $ev -action [dict getdef $ev -jid ""]]
        }}}
        flood_burst 40
        set pending [c presence pendingChanged]
        c.conn fire_disconnect gone
        set after [c presence pendingChanged]
        after 900 {set ::flood_tick 1}
        vwait ::flood_tick
        list $pending $after [llength $::evs] [lindex $::evs end]
    } -result {8 0 33 clear}

test presence-coalesce-calm-after-the-flush {once the flush found the flood over, changes go out as they happen again} \
    {*}$flood_common -body {
        flood_burst 40
        flood_settle
        set ::evs {}
        tacky listen presence <Changed> {apply {{ev} { lappend ::evs [dict get $ev -jid] }}}
        c.conn feed [j presence -from late@example.com/x]
        list $::evs [c presence pendingChanged]
    } -result {late@example.com 0}

# What the host was told is what its rows say: a row built for anyone
# else meanwhile (a `chatlist get` the host reads for its tray or its
# unread count, a pin's check), while a contact's change is still to be
# said, must not take the place of the <Item> the flush owes. Before,
# the build wrote the dedup state, the flush found nothing new and the
# host's row kept the contact offline while `presence get` said online.
test presence-coalesce-row-read-meanwhile-still-emits {a chat list read while changes are pending does not swallow their rows} \
    {*}$flood_common -body {
        for {set i 0} {$i < 40} {incr i} {
            c roster StoreItem [j item -jid b$i@example.com -name "B $i" -subscription both]
        }
        c chatlist get
        set ::rows {}
        tacky listen chatlist <Item> {apply {{ev} {
            dict set ::rows [dict get $ev -jid] [dict get [dict get $ev -item] presence]
        }}}
        flood_burst 40
        set pending [c presence pendingChanged]
        c chatlist get
        flood_settle
        set wrong {}
        for {set i 0} {$i < 40} {incr i} {
            if {[dict getdef $::rows b$i@example.com ""] ne "away"} { lappend wrong b$i }
        }
        list $pending $wrong
    } -result {8 {}}

test presence-coalesce-fresh-session-row-read-meanwhile {after a fresh session's clear, a row read before the flush still gets its <Item>} \
    {*}$flood_common -body {
        for {set i 0} {$i < 40} {incr i} {
            c roster StoreItem [j item -jid b$i@example.com -name "B $i" -subscription both]
        }
        c chatlist get
        flood_burst 40
        flood_settle
        set ::rows {}
        tacky listen chatlist <Item> {apply {{ev} {
            dict set ::rows [dict get $ev -jid] [dict get [dict get $ev -item] presence]
        }}}
        c.conn fire_disconnect gone
        set cleared [llength [lsearch -all [dict values $::rows] ""]]
        flood_burst 40 dnd
        c chatlist get
        flood_settle
        set wrong {}
        for {set i 0} {$i < 40} {incr i} {
            if {[dict getdef $::rows b$i@example.com ""] ne "dnd"} { lappend wrong b$i }
        }
        list $cleared $wrong
    } -result {40 {}}
