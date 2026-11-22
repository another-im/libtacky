# What the OMEMO module's bookkeeping costs as an account grows (the
# performance audit of 2026-11-22, findings O01-O05): a room's trust list
# told once per burst, not per member; a JID's decisions, refusals,
# fetches and occupant-ids found without walking everyone's; the store
# not read again for what is known; a counter or a queue changed in place.
#
# Nothing here times anything (ROBOTS.md). Each test counts what the
# inefficiency multiplied: Tcl commands run (`info cmdcount`), the same at
# two sizes; events told; reads of the store or of a setting; or whether a
# value was copied (its object, as ::tcl::unsupported::representation names
# it, the same before and after). Each also checks the answer is still the
# right one.
#
# Two fixtures: the omemo harness (omemo_harness.tcl: the module alone over
# a stand-in client) and, for rooms, a real tacky_client over the mock
# connection with the room played by hand (test_omemo_muc.tcl's way).
# protocols: omemo

package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::omemoharness

namespace eval ::po {
    variable JULIET juliet@capulet.lit/balcony
    variable JBARE  juliet@capulet.lit
    variable ROMEO  romeo@montague.lit
    variable RDEV   4242
    variable n 0
}

# ---- the harness ---------------------------------------------------------------

set ::po::common [list -setup {
    omemo_fake_server create srv
    set ::po::clients {}
    set ::R [omemo_peer $::po::ROMEO $::po::RDEV]
} -cleanup {
    foreach cl $::po::clients { catch {$cl destroy} }
    catch {$::R destroy}
    catch {srv destroy}
    set ::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS 10000
}]

proc ::po::settle {cl} {
    variable JBARE
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[srv answer $cl $JBARE] == 0} {
            update
            if {[srv answer $cl $JBARE] == 0} return
        }
    }
}

# A fresh client with its identity made; $before runs first, with `cl` the
# client, before it connects (rows the module reads at its first use).
proc ::po::client {{before ""}} {
    variable JULIET
    # Each its own account's server, alone: a test measures two sizes.
    foreach old $::po::clients { catch {$old destroy} }
    set ::po::clients {}
    catch {::srv destroy}
    omemo_fake_server create ::srv
    set cl ::po::c[incr ::po::n]
    omemo_test_client create $cl -jid $JULIET
    lappend ::po::clients $cl
    if {$before ne ""} { apply [list cl $before] $cl }
    $cl ready
    settle $cl
    return $cl
}

# The module's variable $name of client $cl, by name.
proc ::po::var {cl name} { $cl omemo info vars $name }

# Commands run by $script, in the caller's frame.
proc ::po::cost {script} {
    set a [info cmdcount]
    uplevel 1 $script
    expr {[info cmdcount] - $a}
}

# The object a variable holds, as Tcl names it: the same object before and
# after a change is a change made in place.
proc ::po::object {varName} {
    regexp {object pointer at (0x[0-9a-f]+)} \
        [::tcl::unsupported::representation [set $varName]] -> p
    return $p
}

# Calls of command $cmd (an enter trace) while $script runs, those whose
# words match $pattern.
proc ::po::calls {cmd pattern script} {
    set ::po::seen 0
    set t [list apply {{pattern line op} {
        if {[string match $pattern $line]} { incr ::po::seen }
    }} $pattern]
    trace add execution $cmd enter $t
    try {
        uplevel 1 $script
    } finally {
        trace remove execution $cmd enter $t
    }
    return $::po::seen
}

proc ::po::romeoOffers {{p legacy}} {
    variable ROMEO; variable RDEV
    srv put $ROMEO [::xmpp::client::omemo::devicesNode $p] current \
        [::xmpp::client::omemo::deviceListToNode $p [list $RDEV]]
    srv put $ROMEO [::xmpp::client::omemo::bundlesNode $p $RDEV] [expr {$p eq "v2" ? $RDEV : "current"}] \
        [::xmpp::client::omemo::bundleToNode [$::R bundle $p]]
}

# ---- rooms: a real client, the room played by hand ------------------------------------

namespace eval ::t {
    variable JBARE  juliet@capulet.lit
    variable JFULL  juliet@capulet.lit/balcony
    variable ROOM   lab@chat.capulet.lit
    variable PRIVATE {http://jabber.org/protocol/muc muc_membersonly muc_nonanonymous
        urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2}
    variable PUBLIC {http://jabber.org/protocol/muc muc_open muc_semianonymous urn:xmpp:sid:0}
    variable MEMBERS {}
    variable answered
    array set answered {}
}

proc ::t::up {} {
    variable JFULL
    c conn configure -bound-jid $JFULL
    c conn fire_ready 0
    settle
}

# The room's owner, admin and member lists, from MEMBERS.
proc ::t::answerAdmin {} {
    variable answered; variable MEMBERS; variable ROOM
    set n 0
    foreach s [c conn get_written] {
        if {[dict get $s tag] ne "iq"} continue
        set id [xsearch $s -get @id]
        if {[info exists answered($id)]} continue
        set q [lindex [xsearch $s query -ns http://jabber.org/protocol/muc#admin] 0]
        if {$q eq "" || [xsearch $s -get @type] ne "get"} continue
        set answered($id) 1
        incr n
        set want [xsearch $q item -get @affiliation]
        c conn feed [j iq -type result -id $id -from $ROOM {
            j query -ns http://jabber.org/protocol/muc#admin {
                foreach {jid affil} $MEMBERS {
                    if {$affil eq $want} { j item -affiliation $affil -jid $jid }
                }
            }
        }]
    }
    return $n
}

# The room's service: no gateway.
proc ::t::answerService {} {
    variable ROOM; variable answered
    set domain [jid domain $ROOM]
    set n 0
    foreach st [c conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $domain
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        set id [xsearch $st -get @id]
        if {[info exists answered($id)]} continue
        set answered($id) 1
        incr n
        c conn feed [j iq -type result -from $domain -id $id {
            j query -ns http://jabber.org/protocol/disco#info { j identity -category conference -type text }
        }]
    }
    return $n
}

proc ::t::settle {} {
    variable JBARE
    for {set i 0} {$i < 20} {incr i} {
        update
        set n [expr {[srv answer probe $JBARE] + [answerAdmin] + [answerService]}]
        if {$n == 0} {
            update
            if {[srv answer probe $JBARE] + [answerAdmin] + [answerService] == 0} return
        }
    }
}

proc ::t::presence {nick real affil {occ ""} {self 0}} {
    variable ROOM
    j presence -from $ROOM/$nick {
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j x -ns http://jabber.org/protocol/muc#user {
            if {$real ne ""} {
                j item -role participant -affiliation $affil -jid $real
            } else {
                j item -role participant -affiliation $affil
            }
            if {$self} { j status -code 110 }
        }
    }
}

# Join the room, its disco#info saying $features; $occupants {nick real
# affiliation occupantId} each come in, then our own presence; settled
# unless $settle is 0.
proc ::t::join {features occupants {settle 1}} {
    variable ROOM; variable JFULL
    c muc join -jid $ROOM -nick juliet
    set q ""
    foreach st [c conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $ROOM
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    c conn feed [j iq -type result -from $ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Lab
            foreach f $features { j feature -var $f }
        }
    }]
    foreach o $occupants {
        lassign $o nick real affil occ
        c conn feed [presence $nick $real $affil $occ]
    }
    c conn feed [presence juliet $JFULL owner occ-juliet 1]
    if {$settle} settle
}

proc ::t::events {name {jid ""}} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne "omemo" || [lindex $e 1] ne $name} continue
        set e [dict remove [lrange $e 2 end] -acc]
        if {$jid ne "" && [dict get $e -jid] ne $jid} continue
        lappend out $e
    }
    return $out
}

snit::type po_probe {
    option -client -default ""
    method written {} { return [$options(-client) conn get_written] }
    method feed {stanza} { $options(-client) conn feed $stanza }
    method clear {} { $options(-client) conn clear }
}

set ::t::common [tacky_env \
    -mock conn -capture-emit 1 \
    -backend-client {-host capulet.lit -port 5222
                  -username juliet -password pass -resource balcony} \
    -extra-setup {
        omemo_fake_server create srv
        po_probe create probe -client c
        set ::t::MEMBERS {}
        array unset ::t::answered *
    } -extra-cleanup {
        catch {probe destroy}
        catch {srv destroy}
    }]

# A private room of $n members, each with three devices on its 0.3 list
# (no bundles: their fingerprints are not needed to count rows).
proc ::t::bigRoom {n} {
    variable JBARE
    set ::t::MEMBERS [list $JBARE owner]
    set occupants {}
    for {set i 0} {$i < $n} {incr i} {
        set jid m$i@verona.lit
        lappend ::t::MEMBERS $jid member
        srv put $jid [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list 1$i 2$i 3$i]]
        lappend occupants [list m$i $jid/r member occ-$i]
    }
    return $occupants
}

proc ::t::rows {trustList} {
    lsort [lmap row $trustList { list [dict get $row jid] [dict get $row device] }]
}

# The room's <TrustList>s and <RoomStatus>es told while $n members join,
# and the last of each.
proc ::t::joinCounts {n} {
    variable ROOM; variable PRIVATE
    set occupants [bigRoom $n]
    set ::_emitted {}
    join $PRIVATE $occupants
    set lists [events <TrustList> $ROOM]
    set statuses [events <RoomStatus> $ROOM]
    list [llength $lists] [llength $statuses] \
        [rows [dict get [lindex $lists end] -trustList]] \
        [llength [dict get [lindex $statuses end] -status members]]
}

# O01 ---- a room's trust list told once a burst -----------------------------------

test perf-o01-a-rooms-trust-list-is-told-once-a-burst \
    {joining a room tells its trust list and status as often with 12 members as with 3, the last ones every member's devices} \
    {*}$::t::common -body {
        ::t::up
        lassign [::t::joinCounts 3] lists3 statuses3 rows3 members3
        c muc leave -jid $::t::ROOM
        ::t::settle
        set ::t::ROOM lab2@chat.capulet.lit
        lassign [::t::joinCounts 12] lists12 statuses12 rows12 members12
        set ::t::ROOM lab@chat.capulet.lit
        set want {}
        for {set i 0} {$i < 12} {incr i} {
            foreach d [list 1$i 2$i 3$i] { lappend want [list m$i@verona.lit $d] }
        }
        list [expr {$lists3 == $lists12}] [expr {$statuses3 == $statuses12}] \
            [llength $rows3] $members3 [expr {$rows12 eq [lsort $want]}] $members12
    } -result {1 1 9 3 1 12}

# A member's new device list waits for idle to be told of the room; $out
# (a script) takes us out of the room before it. The room's <TrustList>s
# and <RoomStatus>es told from then on, and the member's own lists before.
proc ::t::outBeforeIdle {out} {
    variable ROOM; variable PRIVATE
    up
    join $PRIVATE [bigRoom 3]
    set ::_emitted {}
    c omemo ApplyDevicelist m0@verona.lit legacy {10 20 30 40}
    set contact [llength [events <TrustList> m0@verona.lit]]
    set ::_emitted {}
    uplevel 1 $out
    update
    list $contact [llength [events <TrustList> $ROOM]] [llength [events <RoomStatus> $ROOM]]
}

test perf-o01-a-room-left-before-idle-is-told-nothing-more \
    {a member's list waiting to be told of the room tells nothing of it once we left it} \
    {*}$::t::common -body {
        ::t::outBeforeIdle {
            c muc leave -jid $::t::ROOM
            c conn feed [j presence -from $::t::ROOM/juliet -type unavailable {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -role none -affiliation owner
                    j status -code 110
                }
            }]
        }
    } -result {1 0 0}

test perf-o01-a-room-of-a-stream-gone-before-idle-is-told-nothing-more \
    {a member's list waiting to be told of the room tells nothing of it once the stream is gone} \
    {*}$::t::common -body {
        ::t::outBeforeIdle { c conn fire_disconnect gone }
    } -result {1 0 0}

test perf-o01-a-key-change-tells-the-rooms-trust-list-at-once \
    {a member's key changing tells the room's trust list, the device compromised, and then its status at once, not at idle} \
    {*}$::t::common -body {
        ::t::up
        ::t::join $::t::PRIVATE [::t::bigRoom 3]
        c omemo PutRow m0@verona.lit 10 [dict create trust undecided key [string repeat cd 32] \
            proven {} first_seen 0 last_active 0]
        set ::_emitted {}
        # As Unwrap does on a message under another key.
        c omemo KeyChanged m0@verona.lit 10 [string repeat ef 32] 1
        c omemo OnIdentityChanged m0@verona.lit 10
        set told [lmap e $::_emitted {
            if {[lindex $e 0] ne "omemo" || [dict get [lrange $e 2 end] -jid] ne $::t::ROOM} continue
            lindex $e 1
        }]
        set trust [lmap r [dict get [lindex [::t::events <TrustList> $::t::ROOM] end] -trustList] {
            if {[dict get $r device] ne 10} continue
            dict get $r trust
        }]
        list [lrange $told 0 1] $trust
    } -result {{<TrustList> <RoomStatus>} compromised}

cleanupTests
