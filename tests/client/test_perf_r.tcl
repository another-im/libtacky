# What a room costs per presence (the performance audit of 2026-11-22,
# round R): our own presence reflected from a room tells the host its
# occupants again only when what their caps are reckoned from changed
# (muc OnSelfPresence, CapsStanding); a room's occupants, members and
# roster of the absent, and a MIX channel's participants and presences,
# change in place, never copied whole for each presence (asserted on the
# value's identity: a copy is a new object); and `people` sorts in C, in
# the order the comparators below (upstream's own, kept here) give.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# Shared by every block below (R01..R04).
set pr_env [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

set pr_room room@muc.example.com

# A room's presence from $nick: role, affiliation, jid, self (110), show,
# type, codes, newnick (303's item nick).
proc pr_presence {room nick args} {
    set o [dict merge {role participant affiliation none jid "" self 0 show ""
        type "" codes {} newnick ""} $args]
    set attrs [list -from $room/$nick]
    if {[dict get $o type] ne ""} { lappend attrs -type [dict get $o type] }
    set item [list -role [dict get $o role] -affiliation [dict get $o affiliation]]
    if {[dict get $o jid] ne ""} { lappend item -jid [dict get $o jid] }
    if {[dict get $o newnick] ne ""} { lappend item -nick [dict get $o newnick] }
    j presence {*}$attrs {
        if {[dict get $o show] ne ""} { j show -body [dict get $o show] }
        j x -ns http://jabber.org/protocol/muc#user {
            j item {*}$item
            if {[dict get $o self]} { j status -code 110 }
            foreach code [dict get $o codes] { j status -code $code }
        }
    }
}

# Join $room as $nick: the join, its disco#info answered with $features,
# then $before (occupant presences ahead of ours), then our self-presence
# as $role/$affil.
proc pr_join {room nick {role participant} {affil member} {before {}} \
        {features {http://jabber.org/protocol/muc}}} {
    c muc join -jid $room -nick $nick
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $room
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    c.conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            foreach f $features { j feature -var $f }
        }
    }]
    foreach p $before { c.conn feed $p }
    c.conn feed [pr_presence $room $nick role $role affiliation $affil self 1]
}

# The <Presence> events while $script runs, as {nick kick} pairs.
proc pr_told {script} {
    set ::pr_got {}
    set tag [tacky listen muc <Presence> {apply {{ev} {
        lappend ::pr_got [list [dict get $ev -nick] \
            [dict get $ev -occupant caps kick]]
    }}}]
    try {
        uplevel 1 $script
    } finally {
        tacky unlisten $tag
    }
    return $::pr_got
}

proc pr_occupants {room n} {
    set out {}
    for {set i 0} {$i < $n} {incr i} {
        lappend out [pr_presence $room o$i jid o$i@example.com/r]
    }
    return $out
}

# The address of a value's Tcl_Obj: a copy of it is another.
proc pr_ptr {v} {
    regexp {object pointer at (0x[0-9a-fA-F]+)} [::tcl::unsupported::representation $v] -> p
    return $p
}

proc pr_var {mod name} { lindex [c.$mod info vars $name] 0 }

proc pr_occs_ptr {room} {
    upvar #0 [pr_var muc Rooms] R
    pr_ptr [dict get $R($room) occupants]
}

# R01
# -- R01: our own presence reflected ------------------------------------------

test perf-r01-our-reflected-presence-tells-the-host-only-ourselves-again \
    {our presence reflected with our role and affiliation as they were (a show or status change, auto-away) is one <Presence>, ours: the occupants' caps did not change, so they are not told again} \
    {*}$pr_env -body {
        pr_join $pr_room me participant member [pr_occupants $pr_room 40]
        set told [pr_told {
            c.conn feed [pr_presence $pr_room me role participant affiliation member \
                self 1 show away]
        }]
        list [llength $told] [lindex $told 0 0] [llength [c muc occupants -jid $pr_room]]
    } -result {1 me 41}

test perf-r01-a-status-change-reflected-from-many-rooms-is-one-presence-each \
    {a status change reflected from each of three rooms of 20 occupants tells the host three presences, not every occupant of every room} \
    {*}$pr_env -body {
        foreach r {a b c} {
            pr_join $r@muc.example.com me participant member \
                [pr_occupants $r@muc.example.com 20]
        }
        set told [pr_told {
            foreach r {a b c} {
                c.conn feed [pr_presence $r@muc.example.com me role participant \
                    affiliation member self 1 show xa]
            }
        }]
        list [llength $told] [lsort -unique [lmap t $told { lindex $t 0 }]]
    } -result {3 me}

test perf-r01-a-join-as-a-moderator-tells-the-occupants-again-with-their-caps \
    {a join whose self-presence makes us moderator tells every occupant again, after ours, with the caps that gives us (kick)} \
    {*}$pr_env -body {
        set told [pr_told {
            pr_join $pr_room me moderator owner [pr_occupants $pr_room 10]
        }]
        set after [lrange $told 11 end]
        list [llength $told] [lindex $told 10 0] [llength $after] \
            [lsort -unique [lmap t $after { lindex $t 1 }]] \
            [lsort -unique [lmap o [c muc occupants -jid $pr_room] {
                if {[dict get $o nick] eq "me"} continue
                dict get $o caps kick
            }]]
    } -result {21 me 10 1 1}

test perf-r01-a-role-change-of-ours-tells-every-occupant-again \
    {the room making us moderator, and then participant again, tells every occupant again each time, with the caps of the new role} \
    {*}$pr_env -body {
        pr_join $pr_room me participant member [pr_occupants $pr_room 15]
        set up [pr_told {
            c.conn feed [pr_presence $pr_room me role moderator affiliation member self 1]
        }]
        set down [pr_told {
            c.conn feed [pr_presence $pr_room me role participant affiliation member self 1]
        }]
        list [llength $up] [lsort -unique [lmap t [lrange $up 1 end] { lindex $t 1 }]] \
            [llength $down] [lsort -unique [lmap t [lrange $down 1 end] { lindex $t 1 }]]
    } -result {16 1 16 0}

test perf-r01-an-affiliation-change-of-ours-that-gives-caps-tells-every-occupant-again \
    {made admin with our role unchanged, every occupant is told again with the admin's caps (ban, by their real JID)} \
    {*}$pr_env -body {
        pr_join $pr_room me participant member [pr_occupants $pr_room 5]
        set ::pr_bans {}
        set tag [tacky listen muc <Presence> {apply {{ev} {
            lappend ::pr_bans [dict get $ev -occupant caps ban]
        }}}]
        c.conn feed [pr_presence $pr_room me role participant affiliation admin self 1]
        tacky unlisten $tag
        list [llength $::pr_bans] [lsort -unique [lrange $::pr_bans 1 end]]
    } -result {6 1}

# The last caps (kick) each occupant but us was told with, while $script runs.
proc pr_last_kick {script} {
    set last {}
    foreach t [pr_told [list uplevel 1 $script]] {
        lassign $t nick kick
        if {![string match me* $nick]} { dict set last $nick $kick }
    }
    list [dict size $last] [lsort -unique [dict values $last]]
}

test perf-r01-our-role-changed-without-110-tells-every-occupant-again \
    {the room taking our moderator role in a presence without status 110 has every occupant told again with the caps left to us, by our next self-presence at the latest} \
    {*}$pr_env -body {
        pr_join $pr_room me moderator member [pr_occupants $pr_room 8]
        pr_last_kick {
            c.conn feed [pr_presence $pr_room me role participant affiliation member]
            c.conn feed [pr_presence $pr_room me role participant affiliation member \
                self 1 show away]
        }
    } -result {8 0}

test perf-r01-a-demotion-during-our-nick-change-tells-every-occupant-again \
    {our nick change (303) coming back with our moderator role gone has every occupant told again with the caps left to us} \
    {*}$pr_env -body {
        pr_join $pr_room me moderator member [pr_occupants $pr_room 6]
        pr_last_kick {
            c.conn feed [pr_presence $pr_room me type unavailable role moderator \
                affiliation member self 1 codes 303 newnick me2]
            c.conn feed [pr_presence $pr_room me2 role participant affiliation member self 1]
        }
    } -result {6 0}

# R02
# -- R02: the room's occupants, members and absent, in place -----------------

test perf-r02-a-join-flood-and-its-leaves-change-the-occupants-in-place \
    {300 occupants coming in, 30 renaming themselves (303) and 150 leaving change the room's occupants as one value: never copied whole for one of them (a copy is a new object)} \
    {*}$pr_env -body {
        pr_join $pr_room me
        c.conn feed [pr_presence $pr_room o0 jid o0@example.com/r]
        set ptrs [list [pr_occs_ptr $pr_room]]
        for {set i 1} {$i < 300} {incr i} {
            c.conn feed [pr_presence $pr_room o$i jid o$i@example.com/r]
            lappend ptrs [pr_occs_ptr $pr_room]
        }
        set in [llength [c muc occupants -jid $pr_room]]
        for {set i 0} {$i < 30} {incr i} {
            c.conn feed [pr_presence $pr_room o$i jid o$i@example.com/r \
                type unavailable codes 303 newnick n$i]
            lappend ptrs [pr_occs_ptr $pr_room]
            c.conn feed [pr_presence $pr_room n$i jid o$i@example.com/r]
            lappend ptrs [pr_occs_ptr $pr_room]
        }
        for {set i 100} {$i < 250} {incr i} {
            c.conn feed [pr_presence $pr_room o$i jid o$i@example.com/r type unavailable]
            lappend ptrs [pr_occs_ptr $pr_room]
        }
        set nicks [lmap o [c muc occupants -jid $pr_room] { dict get $o nick }]
        list $in [llength $nicks] [expr {"n7" in $nicks && "o7" ni $nicks && "o120" ni $nicks}] \
            [llength [lsort -unique $ptrs]]
    } -result {301 151 1 1}

test perf-r02-members-leaving-change-the-roster-of-the-absent-in-place \
    {120 members leaving put each in the room's roster of the absent, changed as one value: never copied whole for one of them} \
    {*}$pr_env -body {
        pr_join $pr_room me
        for {set i 0} {$i < 120} {incr i} {
            c.conn feed [pr_presence $pr_room m$i affiliation member jid m$i@example.com/r]
        }
        upvar #0 [pr_var muc Absent] A
        set ptrs {}
        for {set i 0} {$i < 120} {incr i} {
            c.conn feed [pr_presence $pr_room m$i affiliation member jid m$i@example.com/r \
                type unavailable]
            if {$i} { lappend ptrs [pr_ptr $A($pr_room)] }
        }
        list [dict size $A($pr_room)] [dict get $A($pr_room) m77@example.com nick] \
            [llength [lsort -unique $ptrs]]
    } -result {120 m77 1}

test perf-r02-a-failed-change-of-the-absent-leaves-the-roster-as-it-was \
    {a change of the roster of the absent that fails half way (a subscribed flag that is no boolean) leaves the room's roster with every entry, the one it was changing included} \
    {*}$pr_env -body {
        pr_join $pr_room me
        for {set i 0} {$i < 5} {incr i} {
            c.conn feed [pr_presence $pr_room m$i affiliation member jid m$i@example.com/r]
            c.conn feed [pr_presence $pr_room m$i affiliation member jid m$i@example.com/r \
                type unavailable]
        }
        upvar #0 [pr_var muc Absent] A
        set failed [catch {c.muc AbsentPut $pr_room [dict create jid m3@example.com \
            affiliation none subscribed bogus]}]
        list $failed [dict size $A($pr_room)] [dict get $A($pr_room) m3@example.com affiliation]
    } -result {1 5 member}

test perf-r02-a-private-rooms-members-come-in-in-place \
    {in a members-only non-anonymous room, 150 members coming in are each added to its members as one value: never copied whole for one of them} \
    {*}$pr_env -body {
        pr_join $pr_room me participant member {} {http://jabber.org/protocol/muc
            muc_membersonly muc_nonanonymous}
        upvar #0 [pr_var muc Rooms] R
        set ptrs {}
        for {set i 0} {$i < 150} {incr i} {
            c.conn feed [pr_presence $pr_room m$i affiliation member jid m$i@example.com/r]
            if {$i} { lappend ptrs [pr_ptr [dict get $R($pr_room) members]] }
        }
        list [dict size [dict get $R($pr_room) members]] \
            [dict get $R($pr_room) members m9@example.com] [llength [lsort -unique $ptrs]]
    } -result {150 member 1}

# R03
# -- R03: a MIX channel's participants and presences in place --------------

proc pr_participants_event {ids} {
    j event -ns http://jabber.org/protocol/pubsub#event {
        j items -node urn:xmpp:mix:nodes:participants {
            foreach id $ids {
                j item -id $id {
                    j participant -ns urn:xmpp:mix:core:1 {
                        j nick -body n$id
                        j jid -body p$id@example.com
                    }
                }
            }
        }
    }
}

test perf-r03-a-channels-participants-and-presences-change-in-place \
    {200 participants joining a MIX channel one event each, 200 presences and 50 leaving change its participants and presences as one value each: never copied whole for one of them} \
    {*}$pr_env -body {
        set ch coven@mix.example.com
        set pv [pr_var mix Participants]
        set ov [pr_var mix Online]
        set pp {}
        set op {}
        for {set i 0} {$i < 200} {incr i} {
            c.mix OnNodeEvent $ch [pr_participants_event [list $i]]
            if {$i} { lappend pp [pr_ptr [dict get [set $pv] $ch]] }
        }
        for {set i 0} {$i < 250} {incr i} {
            set n [expr {$i < 200 ? $i : $i - 200}]
            c.mix NotePresence $ch [dict create participant $n channel $ch resource r \
                jid p$n@example.com/r nick n$n show "" status "" \
                type [expr {$i < 200 ? "available" : "unavailable"}]]
            if {$i} { lappend op [pr_ptr [dict get [set $ov] $ch]] }
        }
        list [dict size [dict get [set $pv] $ch]] [dict size [dict get [set $ov] $ch]] \
            [dict get [set $ov] $ch 120/r nick] \
            [llength [lsort -unique $pp]] [llength [lsort -unique $op]]
    } -result {200 150 n120 1 1}

test perf-r03-a-failed-participants-event-keeps-the-channels-participants \
    {a participants event that fails half way leaves the channel's participants as far as it got, never empty} \
    {*}$pr_env -body {
        set ch coven@mix.example.com
        set pv [pr_var mix Participants]
        c.mix OnNodeEvent $ch [pr_participants_event {1 2}]
        rename ::tacky::mix::parse_participants ::pr_parse_participants
        proc ::tacky::mix::parse_participants {items} {
            list [dict create id 3 jid p3@example.com nick n3] [dict create id 4]
        }
        try {
            set failed [catch {c.mix OnNodeEvent $ch [pr_participants_event {3 4}]}]
        } finally {
            rename ::tacky::mix::parse_participants {}
            rename ::pr_parse_participants ::tacky::mix::parse_participants
        }
        list $failed [dict keys [dict get [set $pv] $ch]]
    } -result {1 {1 2 3}}

test perf-r03-a-presence-past-the-cap-is-dropped-and-the-rest-kept \
    {at MaxOnline a new presence is dropped and the channel's presences stay as they were; an unavailable one of a channel never seen leaves it empty} \
    {*}$pr_env -body {
        set ch coven@mix.example.com
        set ov [pr_var mix Online]
        set keep $::tacky_mix::MaxOnline
        set ::tacky_mix::MaxOnline 3
        try {
            foreach n {1 2 3 4} {
                c.mix NotePresence $ch [dict create participant $n channel $ch resource r \
                    jid p$n@example.com/r nick n$n show "" status "" type available]
            }
            c.mix NotePresence other@mix.example.com [dict create participant 9 \
                channel other@mix.example.com resource r jid "" nick "" show "" status "" \
                type unavailable]
        } finally {
            set ::tacky_mix::MaxOnline $keep
        }
        list [lsort [dict keys [dict get [set $ov] $ch]]] [dict get [set $ov] other@mix.example.com]
    } -result {{1/r 2/r 3/r} {}}

# R04
# -- R04: `people` sorted in C, in upstream's order -------------------------

# Upstream's comparators (muc.tcl before round R), the order held to.
set pr_rank {moderator 0 participant 1 visitor 2 other 3 absent 4}
proc pr_compare_people {a b} {
    set c [expr {[dict get $::pr_rank [dict get $a group]]
        - [dict get $::pr_rank [dict get $b group]]}]
    if {$c} { return $c }
    set c [string compare -nocase [dict get $a nick] [dict get $b nick]]
    if {$c} { return $c }
    string compare [dict get $a nick] [dict get $b nick]
}
proc pr_compare_absent {a b} {
    set na [expr {[dict get $a nick] ne "" ? [dict get $a nick] : [dict get $a jid]}]
    set nb [expr {[dict get $b nick] ne "" ? [dict get $b nick] : [dict get $b jid]}]
    set c [string compare -nocase $na $nb]
    if {$c} { return $c }
    set c [string compare [dict get $a jid] [dict get $b jid]]
    if {$c} { return $c }
    string compare [dict get $a nick] [dict get $b nick]
}

# A random nick of up to $max characters (at least $min): case pairs, case
# folds beyond ASCII (ß/ẞ, σ/ς/Σ, ı/İ, é/É), astral characters, digits,
# punctuation.
set pr_chars [list a A b B z Z é É ß ẞ σ ς Σ ı İ i I ǅ ǆ Ǆ \U1F600 \U1D400 0 9 _ - . " " ~ ä Ä ж Ж]
proc pr_nick {min max} {
    set n [expr {$min + int(rand() * ($max - $min + 1))}]
    set s ""
    for {set i 0} {$i < $n} {incr i} {
        append s [lindex $::pr_chars [expr {int(rand() * [llength $::pr_chars])}]]
    }
    return $s
}

test perf-r04-people-sorts-without-a-tcl-comparison \
    {`people` over a room of 200 occupants and 100 absent members sorts with no -command comparator (one Tcl call per comparison)} \
    {*}$pr_env -body {
        pr_join $pr_room me
        for {set i 0} {$i < 200} {incr i} {
            c.conn feed [pr_presence $pr_room o$i]
        }
        for {set i 0} {$i < 100} {incr i} {
            c.muc AbsentPut $pr_room [dict create jid a$i@example.com nick a$i affiliation member]
        }
        set ::pr_sorts {}
        trace add execution lsort enter {apply {{cmd op} { lappend ::pr_sorts $cmd }}}
        try {
            set people [dict get [c muc people -jid $pr_room] people]
        } finally {
            trace remove execution lsort enter {apply {{cmd op} { lappend ::pr_sorts $cmd }}}
        }
        list [llength $people] \
            [llength [lsearch -all -inline $::pr_sorts {*-command*}]]
    } -result {301 0}

test perf-r04-people-keeps-upstreams-order \
    {`people` over random nicks (case pairs, non-ASCII, astral) in every role, and random absent members (some named by JID alone, some sharing a nick), lists the present and the absent each in the order upstream's comparators give} \
    {*}$pr_env -body {
        expr {srand(4711)}
        # Non-anonymous: the absent keep their JIDs (AbsentHideJids).
        pr_join $pr_room me participant member {} \
            {http://jabber.org/protocol/muc muc_nonanonymous}
        set roles {moderator participant visitor}
        set seen {me 1}
        set fed 0
        while {$fed < 250} {
            set nick [pr_nick 1 5]
            if {[dict exists $seen $nick] || ![jid valid $pr_room/$nick]
                    || [string trim $nick] ne $nick} continue
            dict set seen $nick 1
            c.conn feed [pr_presence $pr_room $nick \
                role [lindex $roles [expr {int(rand() * 3)}]]]
            incr fed
        }
        for {set i 0} {$i < 150} {incr i} {
            set nick [expr {rand() < 0.2 ? "" : rand() < 0.3 ? "Twin" : [pr_nick 1 4]}]
            c.muc AbsentPut $pr_room [dict create \
                jid [expr {rand() < 0.5 ? "M" : "m"}]$i@example.com \
                nick $nick affiliation member]
        }
        set people [dict get [c muc people -jid $pr_room] people]
        set present [lmap p $people { if {![dict get $p present]} continue; set p }]
        set absent [lmap p $people { if {[dict get $p present]} continue; set p }]
        # An absent one under the nick of someone here is that one (people).
        list [llength $present] [expr {[llength $absent] > 120}] \
            [expr {$present eq [lsort -command pr_compare_people $present]}] \
            [expr {$absent eq [lsort -command pr_compare_absent $absent]}] \
            [expr {[lsort -unique [lmap p $present { dict get $p group }]] eq {moderator participant visitor}}]
    } -result {251 1 1 1 1}

test perf-r04-the-sorts-match-the-comparators-ties-and-all \
    {SortPeople and SortAbsent order 300 random lists, ties included (equal keys keep their order, as lsort's stable merge does), exactly as upstream's comparators} \
    {*}$pr_env -body {
        expr {srand(1147)}
        set groups {moderator participant visitor other}
        set bad {}
        for {set round 0} {$round < 300} {incr round} {
            set n [expr {int(rand() * 40)}]
            set ps {}
            set as {}
            for {set i 0} {$i < $n} {incr i} {
                lappend ps [dict create i $i nick [pr_nick 0 3] \
                    group [lindex $groups [expr {int(rand() * 4)}]]]
                lappend as [dict create i $i nick [expr {rand() < 0.3 ? "" : [pr_nick 0 3]}] \
                    jid [expr {rand() < 0.2 ? "" : "[pr_nick 0 2]@x"}]]
            }
            if {[::tacky_muc::SortPeople $ps] ne [lsort -command pr_compare_people $ps]} {
                lappend bad people $ps
            }
            if {[::tacky_muc::SortAbsent $as] ne [lsort -command pr_compare_absent $as]} {
                lappend bad absent $as
            }
        }
        lrange $bad 0 3
    } -result {}

cleanupTests
