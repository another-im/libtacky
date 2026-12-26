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

# The module's variable $name of client $cl, by name, or that of its part $part.
proc ::po::var {cl name {part ""}} { $cl.omemo[if {$part ne ""} {string cat . $part}] info vars $name }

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
    if {[llength $cmd] == 2} { mock_trace add {*}$cmd enter $t } else { trace add execution $cmd enter $t }
    try {
        uplevel 1 $script
    } finally {
        if {[llength $cmd] == 2} { mock_trace remove {*}$cmd enter $t } else { trace remove execution $cmd enter $t }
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

tacky::type po_probe {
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

# The groupchat messages written to the room so far.
proc ::t::roomSends {} {
    variable ROOM
    llength [lmap s [c conn get_written] {
        if {[dict get $s tag] ne "message" || [xsearch $s -get @to] ne $ROOM} continue
        set s
    }]
}

test perf-o01-a-send-woken-by-a-new-device-tells-the-rooms-list-first \
    {a room send parked on a member's new device goes once its bundle is in, and the room's <TrustList> with that device's key is told before the message is written, not at idle after it} \
    {*}$::t::common -body {
        ::t::up
        set romeo romeo@montague.lit
        set peers [list [omemo_peer $romeo 11] [omemo_peer $romeo 12]]
        try {
            srv put $romeo [::xmpp::client::omemo::devicesNode legacy] current \
                [::xmpp::client::omemo::deviceListToNode legacy {11}]
            foreach h $peers dev {11 12} {
                srv put $romeo [::xmpp::client::omemo::bundlesNode legacy $dev] current \
                    [::xmpp::client::omemo::bundleToNode [$h bundle legacy]]
            }
            set ::t::MEMBERS [list $::t::JBARE owner $romeo member]
            ::t::join $::t::PRIVATE [list [list romeo $romeo/garden member occ-romeo]]
            # Romeo lists a second device; the send waits for its bundle.
            c omemo ApplyDevicelist $romeo legacy {11 12}
            set ::_emitted {}
            set ::t::told {}
            set watch [list apply {{args} {
                set e [lindex $::_emitted end]
                if {[lrange $e 0 1] ne {omemo <TrustList>}
                        || [dict get [lrange $e 2 end] -jid] ne $::t::ROOM} return
                foreach r [dict get [lrange $e 2 end] -trustList] {
                    if {[dict get $r device] == 12 && [dict get $r fingerprint] ne ""} {
                        lappend ::t::told [::t::roomSends]
                    }
                }
            }}]
            trace add variable ::_emitted write $watch
            try {
                c message send -chat $::t::ROOM?join -body "hello lab"
                set parked [::t::roomSends]
                ::t::settle
            } finally {
                trace remove variable ::_emitted write $watch
            }
            set sent [lindex [lmap s [c conn get_written] {
                if {[dict get $s tag] ne "message" || [xsearch $s -get @to] ne $::t::ROOM} continue
                set s
            }] end]
            set keyed [lsort -integer [lmap k [dict get [::xmpp::client::omemo::encFromNode \
                [lindex [xsearch $sent encrypted] 0]] keys] { dict get $k device }]]
        } finally {
            foreach h $peers { catch {$h destroy} }
        }
        # Messages written when the room's list first named the key: none.
        list $parked [::t::roomSends] $keyed [lindex $::t::told 0]
    } -result {0 1 {11 12} 0}

# O02 ---- a JID's entries found without walking every JID's ----------------------

# $n decisions about other JIDs' devices, and three about romeo's: 4242
# (listed, kept), 9 (an accepted key, unlisted: dropped once romeo's lists
# are known) and 7 (verified, never dropped), the last two waiting.
proc ::po::decisionsClient {n} {
    client [string map [list @N@ $n] {
        set m $::xmpp::client::omemo::DECISION_MODULE
        set acc [$cl account_id]
        set ops {}
        set fp [string repeat ab 32]
        for {set i 0} {$i < @N@} {incr i} {
            lappend ops [::tacky::core::storage::op_module_put_text $acc $m \
                [list other$i@verona.lit 1] [dict create fp $fp state trusted ts [expr {1000 + $i}] done 1]]
        }
        foreach {dev state done} {4242 trusted 1 9 accepted 0 7 trusted 0} {
            lappend ops [::tacky::core::storage::op_module_put_text $acc $m \
                [list $::po::ROMEO $dev] [dict create fp $fp state $state ts 5000 done $done]]
        }
        [$cl store] commit $ops
    }]
}

test perf-o02-a-jids-decisions-are-judged-without-walking-everyones \
    {compacting and retrying one JID's trust decisions costs the same beside 20 other decisions as beside 2,000, and drops and retries the same ones} \
    {*}$::po::common -body {
        set out {}
        foreach n {20 2000} {
            set cl [::po::decisionsClient $n]
            # Romeo's lists, both known: his unlisted accepted key may go.
            $cl omemo ApplyDevicelist $::po::ROMEO legacy [list $::po::RDEV]
            $cl omemo ApplyDevicelist $::po::ROMEO v2 {}
            update
            set retry [$cl.omemo.decisions info vars DecisionRetry]
            set compact [::po::cost { $cl omemo CompactDecisions $::po::ROMEO }]
            set retried [::po::cost { $cl omemo RetryDecisions $::po::ROMEO }]
            set kept [lsort [lmap e [$cl.omemo.decisions decisionsSnapshot] {
                if {[dict get $e jid] ne $::po::ROMEO} continue
                dict get $e device
            }]]
            lappend out [list $compact $retried] [list $kept [lsort [dict keys [set $retry]]] \
                [llength [$cl.omemo.decisions decisionsSnapshot]]]
            update
        }
        lassign $out costSmall small costBig big
        list [expr {$costSmall eq $costBig}] $small $big
    } -result [list 1 \
        [list {4242 7} [list [list romeo@montague.lit 7]] 22] \
        [list {4242 7} [list [list romeo@montague.lit 7]] 2002]]

test perf-o02-a-jids-refusals-are-dropped-without-walking-everyones \
    {the bundle refusals of devices a JID's list no longer names go at the same cost beside 20 others' refusals as beside 2,000, and only those} \
    {*}$::po::common -body {
        set out {}
        foreach n {20 2000} {
            set cl [::po::client]
            for {set i 0} {$i < $n} {incr i} {
                $cl.omemo.bundling KeepRefusal other$i@verona.lit 1 legacy bad_signature
            }
            $cl.omemo.bundling KeepRefusal $::po::ROMEO 5 legacy bad_signature
            $cl.omemo.bundling KeepRefusal $::po::ROMEO $::po::RDEV legacy bad_signature
            $cl.omemo.bundling KeepRefusal $::po::ROMEO 5 v2 bad_signature
            lappend out [::po::cost {
                $cl omemo DropUnlistedRefusals $::po::ROMEO legacy [list $::po::RDEV]
            }] [list [$cl.omemo.bundling RefusedRecently $::po::ROMEO 5 legacy] \
                     [$cl.omemo.bundling RefusedRecently $::po::ROMEO $::po::RDEV legacy] \
                     [$cl.omemo.bundling RefusedRecently $::po::ROMEO 5 v2] \
                     [$cl.omemo.bundling RefusedRecently other0@verona.lit 1 legacy]]
        }
        lassign $out costSmall small costBig big
        list [expr {$costSmall == $costBig}] $small $big
    } -result {1 {0 1 1 1} {0 1 1 1}}

# $n bundle fetches of other JIDs in flight (MAX_BUNDLE_FETCHES on the wire,
# the rest queued), none answered.
proc ::po::fetching {cl n} {
    for {set i 0} {$i < $n} {incr i} {
        $cl omemo FetchBundle other$i@verona.lit 1 legacy
    }
}

test perf-o02-a-finished-fetch-asks-after-its-own-jid-alone \
    {whether a JID has another bundle fetch in flight, and whether a room has anything its send waits on, costs the same with 20 other fetches in flight as with 2,000} \
    {*}$::po::common -body {
        set out {}
        foreach n {20 2000} {
            set cl [::po::client]
            ::po::fetching $cl $n
            $cl omemo FetchBundle $::po::ROMEO 5 legacy
            $cl omemo RoomEntry lab@chat.capulet.lit
            set resolved [::po::cost { $cl omemo ResolvedBundleFetch $::po::ROMEO }]
            set settled [::po::cost { $cl omemo RoomSettled lab@chat.capulet.lit }]
            lappend out [list $resolved $settled] \
                [list [$cl omemo RoomSettled lab@chat.capulet.lit] \
                      [::po::calls ${cl}.bus "* publish omemo:<SessionReady> *" {
                          $cl omemo ResolvedBundleFetch other1@verona.lit
                          $cl omemo ResolvedBundleFetch nobody@verona.lit
                      }]]
        }
        lassign $out costSmall small costBig big
        list [expr {$costSmall eq $costBig}] $small $big
    } -result {1 {1 1} {1 1}}

test perf-o02-a-rooms-occupant-ids-go-without-walking-every-rooms \
    {leaving a room forgets its occupant-ids at the same cost beside 20 other rooms' as beside 2,000, and keeps the others'} \
    {*}$::po::common -body {
        set out {}
        foreach n {20 2000} {
            set cl [::po::client]
            for {set i 0} {$i < $n} {incr i} {
                $cl.omemo.roomsender LearnOccupant room$i@chat.verona.lit occ$i member$i@verona.lit
            }
            $cl.omemo.roomsender LearnOccupant lab@chat.capulet.lit occ-r $::po::ROMEO
            lappend out [::po::cost { $cl omemo ForgetOccupants lab@chat.capulet.lit }] \
                [list [$cl omemo OccupantJid lab@chat.capulet.lit occ-r] \
                      [$cl omemo OccupantJid room1@chat.verona.lit occ1]]
        }
        lassign $out costSmall small costBig big
        list [expr {$costSmall == $costBig}] $small $big
    } -result {1 {{} member1@verona.lit} {{} member1@verona.lit}}

test perf-o02-a-list-tells-its-own-jids-waiting-devices-alone \
    {a list's arrival tells the devices of its JID whose keys came first at the same cost beside 20 other JIDs' as beside 200, and tells that JID's alone} \
    {*}$::po::common -body {
        set out {}
        set row [dict create trust undecided key [string repeat cd 32] proven {} first_seen 0 last_active 0]
        foreach n {20 200} {
            set cl [::po::client]
            # Blind trust off: an undecided device waits for the user.
            $cl omemo set_blind_trust -value 0
            for {set i 0} {$i < $n} {incr i} {
                $cl omemo PutRow other$i@verona.lit 1 $row
                $cl omemo NewRowMade other$i@verona.lit 1
            }
            $cl omemo PutRow $::po::ROMEO $::po::RDEV $row
            $cl omemo NewRowMade $::po::ROMEO $::po::RDEV
            $cl clear
            set cost [::po::cost { $cl omemo PromptListed $::po::ROMEO [list $::po::RDEV] }]
            set told [lmap e [$cl events <NewDevice>] { list [dict get $e -jid] [dict get $e -device] }]
            $cl omemo PromptListed $::po::ROMEO [list $::po::RDEV]
            lappend out $cost [list $told [llength [$cl events <NewDevice>]]]
        }
        lassign $out costSmall small costBig big
        list [expr {$costSmall == $costBig}] $small $big
    } -result [list 1 [list [list [list romeo@montague.lit 4242]] 1] [list [list [list romeo@montague.lit 4242]] 1]]

# O03 ---- the store not read again for what is known ------------------------------

test perf-o03-a-missing-session-is-read-from-the-store-once \
    {a device with no session costs one read of the store, not one per ask, and the session made later is found} \
    {*}$::po::common -body {
        set cl [::po::client]
        set reads [::po::calls [$cl store] "* module_get * session/*" {
            foreach i {1 2 3} { set s [$cl omemo Session $::po::ROMEO $::po::RDEV legacy] }
        }]
        ::po::romeoOffers legacy
        catch {$cl omemo encrypt $::po::ROMEO warm-up}
        ::po::settle $cl
        $cl omemo encrypt $::po::ROMEO hi
        list $reads $s [expr {[$cl omemo Session $::po::ROMEO $::po::RDEV legacy] ne ""}]
    } -result {1 {} 1}

test perf-o03-a-session-a-key-exchange-made-ends-the-remembered-miss \
    {a device remembered as having no session gets one from its key exchange, and the next message to it goes on that session without asking for its bundle} \
    {*}$::po::common -body {
        set cl [::po::client]
        set none [$cl omemo Session $::po::ROMEO $::po::RDEV legacy]
        # Romeo's list, not his bundle: a fetch of it would find nothing.
        srv put $::po::ROMEO [::xmpp::client::omemo::devicesNode legacy] current \
            [::xmpp::client::omemo::deviceListToNode legacy [list $::po::RDEV]]
        set dev [$cl omemo device_id]
        $::R set_device_list $::po::JBARE legacy [list $dev]
        $::R set_device_list $::po::ROMEO legacy [list $::po::RDEV]
        $::R set_bundle $::po::JBARE $dev [::xmpp::client::omemo::bundleFromNode \
            [srv item $::po::JBARE [::xmpp::client::omemo::bundlesNode legacy $dev] current] legacy]
        set r [$::R encrypt legacy [list $::po::JBARE] [encoding convertto utf-8 hello]]
        $cl feed [j message -from $::po::ROMEO/garden -to $::po::JULIET -type chat -id k1 {
            j #as-is [::xmpp::client::omemo::encToNode [dict get $r enc]]
            j encryption -ns urn:xmpp:eme:0 -namespace [::xmpp::client::omemo::ns legacy] -name OMEMO
        }]
        ::po::settle $cl
        $cl clear
        set node [$cl omemo encrypt $::po::ROMEO back]
        set d [$::R decrypt $::po::JBARE [::xmpp::client::omemo::encFromNode $node]]
        set bundleAsks 0
        foreach st [$cl written] {
            if {[xsearch $st pubsub items -get @node] eq [::xmpp::client::omemo::bundlesNode legacy $::po::RDEV]} {
                incr bundleAsks
            }
        }
        list $none [dict get $d status] $bundleAsks
    } -result {{} ok 0}

test perf-o03-devices-a-sender-names-do-not-grow-the-missing-session-memo \
    {asking after many devices with no session (ids an incoming message names) keeps the memo at its bound, the newest kept, the oldest read again} \
    {*}$::po::common -body {
        set cl [::po::client]
        set max $::xmpp::client::omemo::NO_SESSION_MAX
        set ::xmpp::client::omemo::NO_SESSION_MAX 50
        try {
            for {set i 0} {$i < 400} {incr i} { $cl omemo Session $::po::ROMEO [expr {1000 + $i}] v2 }
            set size [dict size [set [::po::var $cl NoSession deviceRows]]]
            set newest [::po::calls [$cl store] "* module_get * session/*" {
                $cl omemo Session $::po::ROMEO 1399 v2
            }]
            set oldest [::po::calls [$cl store] "* module_get * session/*" {
                $cl omemo Session $::po::ROMEO 1000 v2
            }]
        } finally {
            set ::xmpp::client::omemo::NO_SESSION_MAX $max
        }
        list $size $newest $oldest
    } -result {50 0 1}

test perf-o03-a-failed-gateway-read-is-not-remembered \
    {a room's gateway row whose read failed is read again next time, and a write of the value the row holds already updates what is remembered} \
    {*}$::t::common -body {
        ::t::up
        ::t::join $::t::PRIVATE [::t::bigRoom 2]
        set known [c omemo GatewayMemory $::t::ROOM]
        set v [c.omemo.roomrule info vars GatewayOf]
        set $v {}
        set fail [list apply {{line op} {
            if {[string match "* module_get_text * omemo_muc gateway/*" $line]} {
                error "the store is busy"
            }
        }}]
        trace add execution [c store] enter $fail
        try {
            set failed [c omemo GatewayMemory $::t::ROOM]
        } finally {
            trace remove execution [c store] enter $fail
        }
        set again [c omemo GatewayMemory $::t::ROOM]
        # The row already says 0; the cache said "unknown".
        dict set $v $::t::ROOM ""
        c omemo SetRoomMemory gateway/$::t::ROOM 0
        set written [c omemo GatewayMemory $::t::ROOM]
        list $known $failed $again $written
    } -result {0 {} 0 0}

test perf-o03-a-room-status-reads-each-setting-once \
    {a room's status and its chat state read blind trust once each, not once per member's device with a key, and the status still lists those needing attention first} \
    {*}$::t::common -body {
        ::t::up
        ::t::join $::t::PRIVATE [::t::bigRoom 10]
        # Every listed device has a key (MemberKeys counts only those), and
        # m5's are all verified: with blind trust off the other members'
        # undecided ones hold a send up, so m5 alone needs no attention and
        # goes last, after the rest by JID.
        for {set i 0} {$i < 10} {incr i} {
            foreach d [list 1$i 2$i 3$i] {
                c omemo PutRow m$i@verona.lit $d [dict create \
                    trust [expr {$i == 5 ? "trusted" : "undecided"}] \
                    key [format %064x $d] proven {} first_seen 0 last_active 0]
            }
        }
        c omemo set_blind_trust -value 0
        set statusReads [::po::calls {::tacky_setting Get} "* omemo.blind_trust*" {
            set st [c omemo room_status -jid $::t::ROOM]
        }]
        set chatReads [::po::calls {::tacky_setting Get} "* omemo.blind_trust*" {
            set chat [c omemo chat_state -jid $::t::ROOM]
        }]
        set members [lmap k [dict get $st members] {
            list [dict get $k jid] [dict get $k keys] [dict get $k attention]
        }]
        list $statusReads $chatReads [dict get $st attention] $members \
            [dict get $chat profiles] [dict get $chat legacy_jids]
    } -result [list 1 1 9 [list \
        {m0@verona.lit 3 1} {m1@verona.lit 3 1} {m2@verona.lit 3 1} {m3@verona.lit 3 1} \
        {m4@verona.lit 3 1} {m6@verona.lit 3 1} {m7@verona.lit 3 1} {m8@verona.lit 3 1} \
        {m9@verona.lit 3 1} {m5@verona.lit 3 0}] {} m5@verona.lit]

test perf-o03-presences-in-a-public-room-read-nothing \
    {a room's occupants' presences cost OMEMO one read of the gateway row at most, public or private, not one each} \
    {*}$::t::common -body {
        ::t::up
        set occs {}
        for {set i 0} {$i < 40} {incr i} { lappend occs [list p$i p$i@verona.lit/r none occ-p$i] }
        ::t::join $::t::PUBLIC {}
        set public [::po::calls [c store] "* module_get_text * omemo_muc gateway/*" {
            foreach o $occs {
                lassign $o nick real affil occ
                c conn feed [::t::presence $nick $real $affil $occ]
            }
        }]
        c muc leave -jid $::t::ROOM
        ::t::settle
        set ::t::ROOM lab2@chat.capulet.lit
        ::t::join $::t::PRIVATE {}
        set private [::po::calls [c store] "* module_get_text * omemo_muc gateway/*" {
            foreach o $occs {
                lassign $o nick real affil occ
                c conn feed [::t::presence $nick $real member $occ]
            }
        }]
        set eligible [dict get [c omemo room_status -jid $::t::ROOM] eligible]
        set ::t::ROOM lab@chat.capulet.lit
        list [expr {$public <= 1}] [expr {$private <= 1}] $eligible
    } -result {1 1 1}

# O04 ---- the unheard counter changed in place ------------------------------------

test perf-o04-a-message-keyed-counts-in-place \
    {counting a message keyed for a device changes the count in place, not a copy of every device's, and the counts are right} \
    {*}$::po::common -body {
        set cl [::po::client]
        for {set i 0} {$i < 50} {incr i} { $cl omemo NoteWritten other$i@verona.lit 1 }
        $cl omemo NoteWritten $::po::ROMEO $::po::RDEV
        set v [::po::var $cl Unheard alive]
        set a [::po::object $v]
        $cl omemo NoteWritten $::po::ROMEO $::po::RDEV
        $cl omemo NoteHeard other3@verona.lit 1
        set b [::po::object $v]
        set u [$cl.omemo.alive UnheardRead]
        list [expr {$a eq $b}] [dict get $u [list $::po::ROMEO $::po::RDEV] n] [dict size $u] \
            [dict exists $u [list other3@verona.lit 1]]
    } -result {1 2 50 0}

# O05 ---- the bundle queue ----------------------------------------------------------

test perf-o05-urgent-fetches-go-first-without-copying-the-queue \
    {an urgent bundle fetch goes ahead of those waiting, the latest first, one asked for again urgently moves to the front, and none of it copies the queue of those waiting} \
    {*}$::po::common -body {
        set cl [::po::client]
        $cl clear
        set max $::xmpp::client::omemo::MAX_BUNDLE_FETCHES
        for {set i 0} {$i < $max + 3} {incr i} { $cl omemo FetchBundle q$i@verona.lit 1 legacy }
        set v [::po::var $cl BundleQueue bundling]
        set a [::po::object $v]
        $cl omemo FetchBundle u1@verona.lit 1 legacy {} 1
        $cl omemo FetchBundle u2@verona.lit 1 legacy {} 1
        # Waiting already: an urgent ask moves it up; one on the wire stays.
        $cl omemo FetchBundle q[expr {$max + 2}]@verona.lit 1 legacy {} 1
        $cl omemo FetchBundle q0@verona.lit 1 legacy {} 1
        set b [::po::object $v]
        ::po::settle $cl
        set order [lmap s [$cl written] {
            if {[dict get $s tag] ne "iq"
                    || ![string match *bundles* [xsearch $s pubsub items -get @node]]} continue
            jid bare [xsearch $s -get @to]
        }]
        list [expr {$a eq $b}] [lrange $order $max [expr {$max + 4}]]
    } -result [list 1 [list q10@verona.lit u2@verona.lit u1@verona.lit q8@verona.lit q9@verona.lit]]

test perf-o05-urgent-asks-again-do-not-grow-the-queue \
    {two waiting fetches asked for again urgently 500 times each leave the queue no longer than a few entries, and the last asked still goes first} \
    {*}$::po::common -body {
        set cl [::po::client]
        $cl clear
        set max $::xmpp::client::omemo::MAX_BUNDLE_FETCHES
        for {set i 0} {$i < $max + 3} {incr i} { $cl omemo FetchBundle q$i@verona.lit 1 legacy }
        set a q[expr {$max + 1}]@verona.lit
        set b q[expr {$max + 2}]@verona.lit
        for {set i 0} {$i < 500} {incr i} {
            $cl omemo FetchBundle $a 1 legacy {} 1
            $cl omemo FetchBundle $b 1 legacy {} 1
        }
        set held [llength [set [::po::var $cl BundleUrgent bundling]]]
        ::po::settle $cl
        set order [lmap s [$cl written] {
            if {[dict get $s tag] ne "iq"
                    || ![string match *bundles* [xsearch $s pubsub items -get @node]]} continue
            jid bare [xsearch $s -get @to]
        }]
        list [expr {$held <= 5}] [lrange $order $max end]
    } -result [list 1 [list q10@verona.lit q9@verona.lit q8@verona.lit]]

cleanupTests
