# Model-based fuzzer for multi-user chat (XEP-0045): a simulated MUC
# service drives one client through random joins, leaves, nick changes,
# status changes, other occupants coming and going, kicks, bans, membership
# revoked, rooms turning members-only, destroyed, shut down or forgetting us
# without a word, and the stream interrupted, resumed (XEP-0198), started
# afresh or closed, on a virtual clock so each seed replays exactly.
#
# The oracle is the service's state as XEP-0045 has it, and what a host
# relies on -- never what the room module does today. Whenever nothing is in
# flight (both directions drained, the stream up) the client must agree with
# the service on every room: whether we are in it, under which nick, with
# which role and affiliation, and who else is there with theirs; the events
# a host heard must add up to what the queries answer; `rooms`, `is_joined`
# and bookmarks' room state must agree; and at the end every `join` must
# have been answered exactly once. The only disagreement allowed is one the
# client cannot know of yet: the service dropped us without a word (a
# restart, a lost s2s link), which only a self-ping (XEP-0410) can tell --
# and a client that never finds out, with the clock run far past the ping's
# idle time, fails.
#
# Each disagreement is a finding with a category; whether the client or the
# model is wrong is for whoever reads it to judge. Where real servers differ
# the seed draws one: a presence without <x/> joining (legacy groupchat
# 1.0), a repeated join answered in full or with our own presence alone, a
# kick without status 110 (MongooseIM), the service rewriting our nick
# (210), joins it never answers.
#
#   tclsh9.0 tests/client/muc_fuzz.tcl ?-from 1 -to 200? ?-events 120?
#       ?-seed N -v 1? ?-quiet 0? ?-rejoin 0|1? ?-nickout 0|1?
#       ?-profile mixed|prosody|ejabberd|spec? ?-bookmarks 0|1?
#
# -bookmarks 1 adds the account's bookmarks (XEP-0402, on the account's own
# PEP service, which the model then answers): the user adding, removing,
# renaming and leaving through them, our other device publishing, retracting
# and purging them, every change told to us as PEP notifies it. Checked
# then: the client's list is the server's at every quiet point; a room
# another device unbookmarked or turned autojoin off for is left (XEP-0402
# 3.3/3.4); every autojoin room is joined at the end unless something said
# no -- a refusal, a kick, ban or membership taken (decisions), the user
# leaving, a join given up; and no stream sees a storm of joins. Off by
# default, so the MUC sweeps replay as before.
#
# -profile picks the service: `prosody` and `ejabberd` behave as Prosody
# 13.0 and ejabberd 26.09 were read and then checked on the rigs
# (integration/test_muc_server_joins.tcl, 2026-11-10); `spec` as XEP-0045
# says (333 kick for a presence without <x/>); `mixed` (the default) draws
# each behaviour per seed, for exploring.
#
# -rejoin 0 keeps the user from calling `join` on a room the client is in
# or joining; -nickout 0 from calling `nick` on one it is not in. Both
# default to 1; turning one off narrows a sweep to the other causes.
#
# Prints one line per seed with findings, then each category with the seeds
# that hit it. -seed N -v 1 replays one seed with its event log. FUZZ_LOG=1
# prints the library's jlog.
set ::FUZZ_OPTS [dict create -from 1 -to 200 -seed "" -v 0 -events 120 -quiet 1 \
    -rejoin 1 -nickout 1 -profile mixed -bookmarks 0]
if {![info exists ::FUZZ_LIB]} {
    foreach {k v} $argv { dict set ::FUZZ_OPTS $k $v }
    set argv {}
}
set tree [file normalize [file join [file dirname [info script]] .. ..]]
lappend auto_path [file join $tree tacky] {*}[glob -nocomplain -type d \
    [file join $tree _build ext *]] [file join $tree tests client] \
    [file join $tree tests driver]
if {[catch {package require tcltest}]} {
    foreach dir [::tcl::tm::path list] {
        foreach f [lsort [glob -nocomplain [file join $dir tcltest-*.tm]]] {
            if {![catch {source $f}]} break
        }
    }
}
namespace import ::tcltest::*
package require tacky::testhelpers
proc jlog {args} { if {[info exists ::env(FUZZ_LOG)]} { puts "JLOG $args" } }

set ::ACC user@test.example.com
set ::FULL $::ACC/res
set ::OTHERDEV $::ACC/other
set ::ROOMS {r1@muc.example.com r2@muc.example.com r3@muc.example.com}
set ::OTHERS {ann ben cat dan eve}
set ::OURNICKS {me me2 ann}
set ::NS_MUC http://jabber.org/protocol/muc
set ::NS_USER http://jabber.org/protocol/muc#user
set ::NS_ST urn:ietf:params:xml:ns:xmpp-stanzas

namespace eval sim {
    variable epoch 1767225600000000
    variable now $epoch
    variable virtual 0
    variable timers {}
    variable afterSeq 0
    variable findings {}
    variable log {}
    variable verbose 0

    variable rng 1
    proc srand {s} { variable rng; set rng [expr {($s * 2654435761 + 7) % 2147483647}]; if {$rng == 0} {set rng 1} }
    proc rnd {} { variable rng; set rng [expr {($rng * 48271) % 2147483647}]; return $rng }
    proc pick {l} { lindex $l [expr {[rnd] % [llength $l]}] }
    proc chance {p} { expr {([rnd] % 10000) < $p * 10000} }
    proc between {a b} { expr {$a + [rnd] % ($b - $a + 1)} }

    proc say {args} { variable log; variable verbose; lappend log [join $args]; if {$verbose} { puts [join $args] } }
    # A finding: its category, then what was seen.
    proc fail {cat msg} {
        variable findings
        say "FINDING $cat: $msg"
        lappend findings [list $cat $msg]
    }
}

# --- virtual time ---------------------------------------------------------
#
# The clock moves only as the model says; every `after` of a positive delay
# waits on it (sim::advance fires what falls due). `after 0` and `after
# idle` stay real: they are "soon", and `update` runs them.

rename ::clock ::_realclock
proc ::clock {sub args} {
    switch -- $sub {
        microseconds { incr ::sim::now }
        milliseconds { expr {[incr ::sim::now] / 1000} }
        seconds { expr {[incr ::sim::now] / 1000000} }
        default { tailcall ::_realclock $sub {*}$args }
    }
}

rename ::after ::_simRealAfter
proc ::after {args} {
    if {$::sim::virtual} {
        set a0 [lindex $args 0]
        if {[string is entier -strict $a0] && $a0 > 0 && [llength $args] > 1} {
            set id vafter#[incr ::sim::afterSeq]
            dict set ::sim::timers $id [list \
                [expr {$::sim::now / 1000 + $a0}] $::sim::afterSeq \
                [concat {*}[lrange $args 1 end]]]
            return $id
        }
        if {$a0 eq "cancel" && [llength $args] > 1} {
            set rest [lrange $args 1 end]
            if {[llength $rest] == 1 && [dict exists $::sim::timers [lindex $rest 0]]} {
                dict unset ::sim::timers [lindex $rest 0]
                return
            }
            set script [concat {*}$rest]
            dict for {id t} $::sim::timers {
                if {[lindex $t 2] eq $script} { dict unset ::sim::timers $id; return }
            }
        }
        if {$a0 eq "info" && [llength $args] == 2
                && [dict exists $::sim::timers [lindex $args 1]]} {
            return [list [lindex [dict get $::sim::timers [lindex $args 1]] 2] timer]
        }
    }
    tailcall ::_simRealAfter {*}$args
}

# Move the clock on by $ms, firing each timer as it falls due, in order.
proc sim::advance {ms} {
    variable now; variable timers
    set target [expr {$now + $ms * 1000}]
    while 1 {
        set best ""
        dict for {id t} $timers {
            lassign $t due seq
            if {$due * 1000 > $target} continue
            if {$best eq "" || $due < [lindex $bt 0]
                    || ($due == [lindex $bt 0] && $seq < [lindex $bt 1])} {
                set best $id; set bt $t
            }
        }
        if {$best eq ""} break
        dict unset timers $best
        set now [expr {max($now, [lindex $bt 0] * 1000)}]
        if {[catch {uplevel #0 [lindex $bt 2]} err]} {
            if {[string match "Could not save bookmark*" $err] || [string match "Could not remove bookmark*" $err]} {
                say "  bookmarks error told the host: $err"
            } else { fail error "timer: $err" }
        }
        # The network is fast against the clock's steps: what the timer
        # wrote is answered before the next one falls due.
        pump 1
    }
    set now [expr {max($now, $target)}]
}

# --- stanzas ----------------------------------------------------------------

proc sim::kid {node tag {ns ""}} {
    foreach c [dict getdef $node children {}] {
        if {[dict get $c tag] eq $tag && ($ns eq "" || [dict getdef $c ns ""] eq $ns)} {
            return $c
        }
    }
    return ""
}
proc sim::attr {node name} { dict getdef [dict getdef $node attrs {}] $name "" }

# One line for a stanza in the log.
proc sim::brief {s} {
    set tag [dict get $s tag]
    set out "$tag"
    foreach a {type from to id} { if {[attr $s $a] ne ""} { append out " $a=[attr $s $a]" } }
    if {$tag eq "presence"} {
        if {[kid $s x $::NS_MUC] ne ""} { append out " <x/>" }
        set x [kid $s x $::NS_USER]
        if {$x ne ""} {
            set codes {}
            foreach c [dict getdef $x children {}] {
                switch -- [dict get $c tag] {
                    status { lappend codes [attr $c code] }
                    item { append out " role=[attr $c role] aff=[attr $c affiliation]"
                           if {[attr $c nick] ne ""} { append out " nick=[attr $c nick]" } }
                    destroy { append out " DESTROY" }
                }
            }
            if {[llength $codes]} { append out " codes=[join $codes ,]" }
        }
        set e [kid $s error]
        if {$e ne ""} { append out " error=[lmap c [dict getdef $e children {}] {dict get $c tag}]" }
    } elseif {$tag eq "iq"} {
        append out " [lmap c [dict getdef $s children {}] {dict get $c tag}]"
    }
    return $out
}

proc sim::feed {stanza} {
    if {[catch {$::_client conn feed $stanza} err]} { fail error "feed: $err" }
}

# --- the service --------------------------------------------------------------
#
# Per room (array srv): exists, membersOnly, nonanon, occId (vouches XEP-0421
# ids), members (bare JID -> affiliation, ours among them), banned (us),
# occupants (nick -> {role affiliation jid}, the others), us (our nick there,
# "" when we are not in), role (ours), silentGone (it dropped us unsaid).

proc sim::ourAffil {room} {
    variable srv
    if {[dict get $srv($room) banned]} { return outcast }
    dict getdef [dict get $srv($room) members] $::ACC none
}

proc sim::occId {room jid} { return oid-[jid bare $jid]@$room }

# An occupant's presence from the room. $item: role affiliation ?jid?
# ?nick?; $extra: elements for the <x/> (a <destroy/>).
proc sim::pres {room nick item codes {type ""} {extra {}} {id ""}} {
    variable srv
    set attrs [list -from $room/$nick -to $::FULL]
    if {$id ne ""} { lappend attrs -id $id }
    if {$type ne ""} { lappend attrs -type $type }
    set iattrs [list -role [dict get $item role] -affiliation [dict get $item affiliation]]
    set real [dict getdef $item jid ""]
    if {$real ne "" && [dict get $srv($room) nonanon]} { lappend iattrs -jid $real }
    if {[dict getdef $item nick ""] ne ""} { lappend iattrs -nick [dict get $item nick] }
    set oid [expr {[dict get $srv($room) occId] && $real ne "" ? [occId $room $real] : ""}]
    j presence {*}$attrs {
        if {$oid ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $oid }
        j x -ns $::NS_USER {
            j item {*}$iattrs
            foreach c $codes { j status -code $c }
            foreach e $extra { j #as-is $e }
        }
    }
}

proc sim::presError {room nick type cond {id ""}} {
    set ida [expr {$id ne "" ? [list -id $id] : {}}]
    j presence -from $room/$nick -to $::FULL -type error {*}$ida {
        j x -ns $::NS_MUC
        j error -type $type { j $cond -ns $::NS_ST }
    }
}

proc sim::selfItem {room} {
    variable srv
    dict create role [dict get $srv($room) role] affiliation [ourAffil $room] jid $::FULL
}

# To us, on the stream (lost with it unless it is resumed).
proc sim::toUs {stanza} { variable s2c; lappend s2c $stanza }

proc sim::sendOthers {room} {
    variable srv
    dict for {n o} [dict get $srv($room) occupants] { toUs [pres $room $n $o {}] }
    set d [dict get $srv($room) dev]
    if {$d ne "" && $d ne [dict get $srv($room) us]} { toUs [pres $room $d [devItem $room] {}] }
}

# Both servers put the join's (or leave's) id on what answers it.
proc sim::sendSelf {room codes {id ""}} {
    variable srv
    toUs [pres $room [dict get $srv($room) us] [selfItem $room] [concat 110 $codes] "" {} $id]
}

proc sim::taken {room nick} {
    variable srv
    dict exists [dict get $srv($room) occupants] $nick
}

# $legacy: a presence without <x/> taken for a join. One that brings back a
# room that dropped us unsaid looks to the client like an echo of its own
# presence, the room's comings and goings meanwhile never told: marked
# (unseen) until we leave or join properly.
# Our other device (OTHERDEV) in a room: its nick there (srv dev), "" when
# it is not in. Sharing a nick with it is a multi-session nick: XEP-0045
# 7.2.9 says the service SHOULD let a second resource of the same bare JID
# in under the occupant's nick, and leaves how such an occupant behaves
# undefined, so the seed draws it (msnShare: how often the service lets us
# share; msnNick: what a rename of a shared occupant does -- moves both
# sessions, is refused, or splits them).
proc sim::devItem {room {role participant}} {
    dict create role $role affiliation [ourAffil $room] jid $::OTHERDEV
}

proc sim::shared {room} {
    variable srv
    set us [dict get $srv($room) us]
    expr {$us ne "" && $us eq [dict get $srv($room) dev]}
}

# The service refuses a join for no reason of ours (rare, per seed): the
# conditions XEP-0045 7.2.14 lists and transient ones.
set ::REFUSALS {
    {cancel service-unavailable} {wait internal-server-error}
    {wait resource-constraint} {cancel not-allowed}
    {wait remote-server-timeout} {cancel not-acceptable}
}

proc sim::srvJoin {room nick {legacy 0} {id ""}} {
    variable srv; variable swallow; variable rewrite; variable msnShare; variable refuse
    dict set srv($room) unseen [expr {$legacy && [dict get $srv($room) silentGone]}]
    dict set srv($room) via [expr {$legacy ? "legacy" : "x"}]
    dict set srv($room) silentGone 0
    if {[chance $swallow]} { say "  service swallows the join to $room/$nick"; return }
    set codes {}
    if {![dict get $srv($room) exists]} {
        dict set srv($room) exists 1
        dict set srv($room) occupants {}
        dict set srv($room) dev ""
        dict set srv($room) members [dict create $::ACC owner]
        dict set srv($room) membersOnly 0
        dict set srv($room) banned 0
        lappend codes 201
    }
    if {[dict get $srv($room) banned]} {
        toUs [presError $room $nick auth forbidden $id]; return
    }
    set affil [ourAffil $room]
    if {[dict get $srv($room) membersOnly] && $affil ni {member admin owner}} {
        toUs [presError $room $nick auth registration-required $id]; return
    }
    if {[taken $room $nick]} {
        toUs [presError $room $nick cancel conflict $id]; return
    }
    if {$nick eq [dict get $srv($room) dev] && ![chance $msnShare]} {
        say "  service refuses a second session of ours under $nick"
        toUs [presError $room $nick cancel conflict $id]; return
    }
    if {[chance $refuse]} {
        lassign [pick $::REFUSALS] t c
        say "  service refuses the join to $room/$nick: $c"
        toUs [presError $room $nick $t $c $id]; return
    }
    if {[chance $rewrite]} {
        set n2 $nick-x
        if {![taken $room $n2] && $n2 ne [dict get $srv($room) dev]} { set nick $n2; lappend codes 210 }
    }
    dict set srv($room) us $nick
    dict set srv($room) role [expr {$affil in {owner admin} ? "moderator" : "participant"}]
    say "  service: we are in $room as $nick [concat $codes][expr {[shared $room] ? " (shared with our other device)" : ""}]"
    sendOthers $room
    sendSelf $room $codes $id
}

proc sim::srvLeave {room {id ""}} {
    variable srv
    set us [dict get $srv($room) us]
    if {$us eq ""} return
    dict set srv($room) us ""
    dict set srv($room) unseen 0
    say "  service: we left $room"
    toUs [pres $room $us [dict create role none affiliation [ourAffil $room] jid $::FULL] {110} unavailable {} $id]
}

proc sim::srvNick {room new} {
    variable srv; variable msnShare; variable msnNick
    set old [dict get $srv($room) us]
    if {[taken $room $new]} { toUs [presError $room $new cancel conflict]; return }
    if {$new eq $old} { sendSelf $room {}; return }
    if {[shared $room]} {
        switch -- $msnNick {
            refuse {
                say "  service refuses to rename a shared occupant"
                toUs [presError $room $new modify not-acceptable]; return
            }
            split {
                # ejabberd: our session goes, no 303, the other device's
                # stays as it was.
                say "  service: our session in $room moves to $new, the other device stays $old"
                dict set srv($room) us $new
                sendSelf $room {}
                return
            }
            splitp {
                # Prosody: 303+110 to our session, our 110 under the new
                # nick, then the old nick shown again (the other device).
                say "  service: our session in $room splits off to $new, the other device stays $old"
                set item [selfItem $room]
                dict set item nick $new
                toUs [pres $room $old $item {303 110} unavailable]
                dict set srv($room) us $new
                sendSelf $room {}
                toUs [pres $room $old [devItem $room] {}]
                return
            }
        }
        dict set srv($room) dev $new
    } elseif {$new eq [dict get $srv($room) dev]} {
        if {![chance $msnShare]} {
            say "  service refuses to share $new with our other device"
            toUs [presError $room $new cancel conflict]; return
        }
        variable intoDevNotice
        if {$intoDevNotice} {
            toUs [j presence -from $room/$new -to $::FULL -type unavailable {
                j status -body "you are joining pre-existing session $new"
                j x -ns $::NS_USER { j item -role none -affiliation [ourAffil $room] }
            }]
        }
    }
    say "  service: our nick in $room $old -> $new"
    set item [selfItem $room]
    dict set item nick $new
    toUs [pres $room $old $item {303 110} unavailable]
    dict set srv($room) us $new
    sendSelf $room {}
}

# XEP-0045 7.2.20 (since 1.32): a presence without <x/> from a
# non-occupant is RECOMMENDED to be answered with a kick, 110 307 333.
proc sim::kick333 {room nick} {
    variable srv
    say "  service kicks a non-occupant's presence without <x/> (333)"
    dict set srv($room) silentGone 0
    toUs [pres $room $nick [dict create role none affiliation [ourAffil $room] jid $::FULL] \
        {110 307 333} unavailable]
}

# What the service does with a stanza of ours.
proc sim::handle {s} {
    variable srv; variable gc10; variable rejoinFull; variable pingNA; variable opts
    set tag [dict get $s tag]
    set to [attr $s to]
    if {[dict get $opts -bookmarks] && $tag eq "iq"
            && ($to eq "" || ([jid valid $to] && [jid norm $to] eq $::ACC))} {
        bmHandle $s
        return
    }
    if {$to eq "" || ![jid valid $to]} return
    set room [jid norm [jid bare $to]]
    set isRoom [info exists srv($room)]
    if {$tag eq "presence"} {
        if {!$isRoom} return
        set nick [jid resource $to]
        if {$nick eq ""} return
        set type [attr $s type]
        set hasX [expr {[kid $s x $::NS_MUC] ne ""}]
        say "  service gets presence to $room/$nick type=$type x=$hasX"
        set sid [attr $s id]
        if {$type eq "unavailable"} { srvLeave $room $sid; return }
        if {$type ne ""} return
        set us [dict get $srv($room) us]
        if {$us ne ""} {
            dict set srv($room) silentGone 0
            if {$nick eq $us && $hasX} {
                # A join from an occupant under its own nick: a full
                # synchronisation (MUST), unless the seed's service is not
                # compliant.
                if {$rejoinFull} { sendOthers $room }
                sendSelf $room {} $sid
            } elseif {$nick eq $us} {
                sendSelf $room {}
            } else {
                srvNick $room $nick
            }
        } elseif {$hasX} {
            srvJoin $room $nick 0 $sid
        } else {
            switch -- $gc10 {
                join { srvJoin $room $nick 1 }
                kick { kick333 $room $nick }
                refuse {
                    # Prosody 13: item-not-found, "You are not currently
                    # connected to this chat" (muc.lib.lua:622).
                    say "  service refuses a non-occupant's presence without <x/>"
                    dict set srv($room) silentGone 0
                    toUs [presError $room $nick cancel item-not-found]
                }
            }
        }
        return
    }
    if {$tag ne "iq"} return
    set type [attr $s type]
    if {$type ni {get set}} return
    set id [attr $s id]
    set ok [list apply {{to id {body {}}} {
        sim::toUs [j iq -type result -id $id -from $to -to $::FULL {
            foreach e $body { j #as-is $e }
        }]
    }} $to $id]
    set err [list apply {{to id type cond} {
        sim::toUs [j iq -type error -id $id -from $to -to $::FULL {
            j error -type $type { j $cond -ns $::NS_ST }
        }]
    }} $to $id]
    if {!$isRoom} {
        if {$type eq "set"} { {*}$ok } else { {*}$err cancel item-not-found }
        return
    }
    set r $srv($room)
    if {[jid resource $to] ne ""} {
        if {[kid $s ping urn:xmpp:ping] eq ""} { {*}$err cancel service-unavailable; return }
        # XEP-0410 (the service answering for itself): ours under that
        # nick, in under another (renamed by another device), out, no room.
        dict set srv($room) silentGone 0
        set us [dict get $r us]
        if {![dict get $r exists]} { {*}$err cancel item-not-found
        } elseif {$us eq [jid resource $to]} { {*}$ok
        } elseif {$us ne ""} { {*}$err cancel item-not-found
        } else {
            {*}$err modify not-acceptable
            dict set pingNA $id $room
        }
        say "  service answers a self-ping to $to (us=[dict get $r us])"
        return
    }
    if {[set q [kid $s query http://jabber.org/protocol/disco#info]] ne ""} {
        if {![dict get $r exists] || [attr $q node] ne ""} { {*}$err cancel item-not-found; return }
        set feats [list $::NS_MUC \
            [expr {[dict get $r membersOnly] ? "muc_membersonly" : "muc_open"}] \
            [expr {[dict get $r nonanon] ? "muc_nonanonymous" : "muc_semianonymous"}]]
        if {[dict get $r occId]} { lappend feats urn:xmpp:occupant-id:0 }
        {*}$ok [list [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name $room
            foreach f $feats { j feature -var $f }
        }]]
        return
    }
    if {![dict get $r exists]} { {*}$err cancel item-not-found; return }
    if {[kid $s query http://jabber.org/protocol/muc#admin] ne ""} {
        if {[ourAffil $room] in {owner admin}} {
            {*}$ok [list [j query -ns http://jabber.org/protocol/muc#admin]]
        } else { {*}$err auth forbidden }
        return
    }
    {*}$err cancel service-unavailable
}

# --- our other device -------------------------------------------------------

proc sim::devRoom {} {
    variable srv
    set l {}
    foreach r $::ROOMS { if {[dict get $srv($r) dev] ne ""} { lappend l $r } }
    if {![llength $l]} { return "" }
    pick $l
}

proc sim::devJoins {} {
    variable srv; variable msnShare
    set room [liveRoom]; if {$room eq ""} return
    if {[dict get $srv($room) dev] ne ""} return
    set nick [pick {me me2 ann}]
    if {[taken $room $nick] || [dict get $srv($room) banned]
            || ([dict get $srv($room) membersOnly] && [ourAffil $room] eq "none")} return
    set us [dict get $srv($room) us]
    if {$nick eq $us} {
        if {![chance $msnShare]} { say "room $room: our other device is refused $nick (ours)"; return }
        dict set srv($room) dev $nick
        say "room $room: our other device joins, sharing $nick with us"
        sendSelf $room {}
        return
    }
    dict set srv($room) dev $nick
    say "room $room: our other device joins as $nick"
    if {$us ne ""} { toUs [pres $room $nick [devItem $room] {}] }
}

proc sim::devLeaves {} {
    variable srv
    set room [devRoom]; if {$room eq ""} return
    set n [dict get $srv($room) dev]
    set sh [shared $room]
    dict set srv($room) dev ""
    say "room $room: our other device leaves $n[expr {$sh ? " (shared with us)" : ""}]"
    if {$sh} {
        variable devLeave
        if {$devLeave eq "refresh"} { sendSelf $room {} }
        return
    }
    if {[dict get $srv($room) us] ne ""} {
        toUs [pres $room $n [devItem $room none] {} unavailable]
    }
}

proc sim::devNick {} {
    variable srv; variable msnShare; variable msnNick
    set room [devRoom]; if {$room eq ""} return
    set old [dict get $srv($room) dev]
    set new [pick {me me2 ann dev2}]
    if {$new eq $old || [taken $room $new]} return
    set us [dict get $srv($room) us]
    if {[shared $room]} {
        switch -- $msnNick {
            refuse { say "room $room: our other device may not rename the shared $old"; return }
            split - splitp {
                say "room $room: our other device moves to $new, we stay $old"
                dict set srv($room) dev $new
                toUs [pres $room $new [devItem $room] {}]
                if {$msnNick eq "splitp"} { sendSelf $room {} }
                return
            }
        }
        say "room $room: our other device renames the shared occupant $old -> $new"
        dict set srv($room) dev $new
        dict set srv($room) us $new
        set item [selfItem $room]
        dict set item nick $new
        toUs [pres $room $old $item {303 110} unavailable]
        sendSelf $room {}
        return
    }
    if {$new eq $us} {
        if {![chance $msnShare]} { say "room $room: our other device is refused our $new"; return }
        say "room $room: our other device $old -> $new, sharing it with us"
        dict set srv($room) dev $new
        toUs [pres $room $old [dict merge [devItem $room] [dict create nick $new]] {303} unavailable]
        sendSelf $room {}
        return
    }
    say "room $room: our other device $old -> $new"
    dict set srv($room) dev $new
    if {$us ne ""} {
        toUs [pres $room $old [dict merge [devItem $room] [dict create nick $new]] {303} unavailable]
        toUs [pres $room $new [devItem $room] {}]
    }
}

# Our other device put out with us by what is about the bare JID (a ban,
# membership, the room's end): its unavailable first.
proc sim::devGone {room codes {extra {}}} {
    variable srv
    set d [dict get $srv($room) dev]
    if {$d eq "" || [shared $room]} return
    dict set srv($room) dev ""
    if {[dict get $srv($room) us] ne ""} {
        toUs [pres $room $d [devItem $room none] $codes unavailable $extra]
    }
}

# --- what happens in a room -------------------------------------------------

proc sim::liveRoom {} {
    variable srv
    set l {}
    foreach r $::ROOMS { if {[dict get $srv($r) exists]} { lappend l $r } }
    if {![llength $l]} { return "" }
    pick $l
}

proc sim::otherJoins {} {
    variable srv
    set room [liveRoom]; if {$room eq ""} return
    set free {}
    foreach n $::OTHERS {
        if {![taken $room $n] && $n ni [list [dict get $srv($room) us] [dict get $srv($room) dev]]} { lappend free $n }
    }
    if {![llength $free]} return
    set n [pick $free]
    set o [dict create role [pick {participant participant moderator visitor}] \
        affiliation [pick {none member member admin}] jid $n@example.com/r]
    if {[dict get $srv($room) membersOnly] && [dict get $o affiliation] eq "none"} {
        dict set o affiliation member
    }
    dict set srv($room) occupants $n $o
    say "room $room: $n joins"
    if {[dict get $srv($room) us] ne ""} { toUs [pres $room $n $o {}] }
}

proc sim::pickOther {room} {
    variable srv
    set ns [dict keys [dict get $srv($room) occupants]]
    if {![llength $ns]} { return "" }
    pick $ns
}

proc sim::otherLeaves {} {
    variable srv
    set room [liveRoom]; if {$room eq ""} return
    set n [pickOther $room]; if {$n eq ""} return
    set o [dict get $srv($room) occupants $n]
    dict unset srv($room) occupants $n
    say "room $room: $n leaves"
    dict set o role none
    if {[dict get $srv($room) us] ne ""} { toUs [pres $room $n $o {} unavailable] }
}

proc sim::otherNick {} {
    variable srv
    set room [liveRoom]; if {$room eq ""} return
    set n [pickOther $room]; if {$n eq ""} return
    set new $n-[between 1 9]
    if {[taken $room $new] || $new in [list [dict get $srv($room) us] [dict get $srv($room) dev]]} return
    set o [dict get $srv($room) occupants $n]
    dict unset srv($room) occupants $n
    dict set srv($room) occupants $new $o
    say "room $room: $n is now $new"
    if {[dict get $srv($room) us] ne ""} {
        toUs [pres $room $n [dict merge $o [dict create nick $new]] {303} unavailable]
        toUs [pres $room $new $o {}]
    }
}

proc sim::otherRole {} {
    variable srv
    set room [liveRoom]; if {$room eq ""} return
    set n [pickOther $room]; if {$n eq ""} return
    set o [dict get $srv($room) occupants $n]
    dict set o role [pick {participant moderator visitor}]
    dict set srv($room) occupants $n $o
    say "room $room: $n is now [dict get $o role]"
    if {[dict get $srv($room) us] ne ""} { toUs [pres $room $n $o {}] }
}

proc sim::inRoom {} {
    variable srv
    set l {}
    foreach r $::ROOMS { if {[dict get $srv($r) us] ne ""} { lappend l $r } }
    if {![llength $l]} { return "" }
    pick $l
}

proc sim::ourRole {} {
    variable srv
    set room [inRoom]; if {$room eq ""} return
    dict set srv($room) role [pick {participant moderator visitor}]
    say "room $room: our role is now [dict get $srv($room) role]"
    sendSelf $room {}
}

# We are put out with $codes (and $extra in the <x/>).
proc sim::putOut {room codes {extra {}}} {
    variable srv; variable kickNo110
    set us [dict get $srv($room) us]
    if {[shared $room]} { dict set srv($room) dev "" }
    dict set srv($room) us ""
    dict set srv($room) unseen 0
    if {!($kickNo110 && 307 in $codes)} { set codes [concat 110 $codes] }
    toUs [pres $room $us [dict create role none affiliation [ourAffil $room] jid $::FULL] \
        $codes unavailable $extra]
}

proc sim::kickUs {} {
    set room [inRoom]; if {$room eq ""} return
    say "room $room: we are kicked"
    block $room kick
    putOut $room 307
}

proc sim::banUs {} {
    variable srv
    set room [liveRoom]; if {$room eq ""} return
    dict set srv($room) banned 1
    say "room $room: we are banned"
    block $room ban
    devGone $room 301
    if {[dict get $srv($room) us] ne ""} { putOut $room 301 }
}

proc sim::unbanUs {} {
    variable srv
    set room [liveRoom]; if {$room eq ""} return
    if {![dict get $srv($room) banned]} return
    dict set srv($room) banned 0
    dict unset srv($room) members $::ACC
    say "room $room: our ban is lifted"
}

# Our membership taken away (XEP-0045 9.4): out of a members-only room
# (321), an affiliation change elsewhere.
proc sim::revokeUs {} {
    variable srv
    set room [liveRoom]; if {$room eq ""} return
    if {[ourAffil $room] in {none outcast}} return
    dict unset srv($room) members $::ACC
    say "room $room: our membership is revoked"
    if {[dict get $srv($room) us] eq ""} {
        if {[dict get $srv($room) membersOnly]} { devGone $room 321 }
        return
    }
    if {[dict get $srv($room) membersOnly]} {
        block $room revoked
        devGone $room 321
        putOut $room 321
    } else {
        if {[dict get $srv($room) role] eq "moderator"} { dict set srv($room) role participant }
        sendSelf $room {}
    }
}

proc sim::grantUs {} {
    variable srv
    set room [liveRoom]; if {$room eq ""} return
    if {[dict get $srv($room) banned]} return
    set a [pick {member admin}]
    dict set srv($room) members $::ACC $a
    say "room $room: we are made $a"
    if {[dict get $srv($room) us] ne ""} { sendSelf $room {} }
}

# Members-only on (322 for whoever is not a member) or off.
proc sim::flipMembersOnly {} {
    variable srv
    set room [liveRoom]; if {$room eq ""} return
    if {[dict get $srv($room) membersOnly]} {
        dict set srv($room) membersOnly 0
        say "room $room: open now"
        return
    }
    dict set srv($room) membersOnly 1
    say "room $room: members-only now"
    set in [expr {[dict get $srv($room) us] ne ""}]
    dict for {n o} [dict get $srv($room) occupants] {
        if {[dict get $o affiliation] ne "none"} continue
        dict unset srv($room) occupants $n
        dict set o role none
        if {$in} { toUs [pres $room $n $o {322} unavailable] }
    }
    if {[ourAffil $room] eq "none"} {
        if {$in} { block $room membersonly }
        devGone $room 322
        if {$in} { putOut $room 322 }
    }
}

proc sim::destroyRoom {} {
    variable srv
    set room [liveRoom]; if {$room eq ""} return
    say "room $room: destroyed"
    block $room destroyed
    devGone $room {} [list [j destroy { j reason -body "fuzz" }]]
    dict set srv($room) dev ""
    if {[dict get $srv($room) us] ne ""} {
        putOut $room {} [list [j destroy { j reason -body "fuzz" }]]
    }
    dict set srv($room) exists 0
    dict set srv($room) occupants {}
    dict set srv($room) members {}
    dict set srv($room) banned 0
}

proc sim::shutdown {} {
    set room [inRoom]; if {$room eq ""} return
    say "room $room: the service shuts down"
    devGone $room 332
    putOut $room 332
}

# The service forgets us and tells nobody (a restart, a lost s2s link).
proc sim::silentDrop {} {
    variable srv
    set room [inRoom]; if {$room eq ""} return
    say "room $room: the service drops us silently"
    dict set srv($room) us ""
    dict set srv($room) silentGone 1
}

# --- what the user does -------------------------------------------------------

proc sim::cl {args} { $::_client {*}$args }

# The client's own word on a room: in, joining, or out.
proc sim::clientState {room} {
    if {[cl muc is_joined -jid $room]} { return in }
    if {[cl muc IsKnown $room]} { return joining }
    return out
}

proc sim::userJoin {} {
    variable joinSeq; variable joinAnswers; variable opts
    set rooms $::ROOMS
    if {![dict get $opts -rejoin]} {
        set rooms [lmap r $rooms { expr {[clientState $r] eq "out" ? $r : [continue]} }]
        if {![llength $rooms]} return
    }
    set room [pick $rooms]
    set nick [pick $::OURNICKS]
    set k [incr joinSeq]
    dict set joinAnswers $k {}
    say "user joins $room as $nick (join $k; client: [clientState $room])"
    # In the room (as the client has it), a join is a nick change, which
    # brings back no room that put us out unseen.
    if {[clientState $room] ne "in"} { unblock $room }
    userJoined $room
    variable leaveExp; unset -nocomplain leaveExp($room)
    if {[catch {cl muc join -jid $room -nick $nick \
            -command [list sim::joinAnswer $k ok] \
            -onerror [list sim::joinAnswer $k err]} e]} {
        fail error "join: $e"
    }
}

proc sim::joinAnswer {k kind args} {
    variable joinAnswers
    say "  join $k answered $kind [string range [join $args] 0 80]"
    dict lappend joinAnswers $k $kind
}

proc sim::userLeave {} {
    set room [pick $::ROOMS]
    say "user leaves $room"
    block $room user
    if {[catch {cl muc leave -jid $room} e]} { fail error "leave: $e" }
}

proc sim::userNick {} {
    variable opts
    set rooms $::ROOMS
    if {![dict get $opts -nickout]} {
        set rooms [lmap r $rooms { expr {[clientState $r] eq "in" ? $r : [continue]} }]
        if {![llength $rooms]} return
    }
    set room [pick $rooms]
    set nick [pick $::OURNICKS]
    say "user changes nick in $room to $nick (client: [clientState $room])"
    if {[catch {cl muc nick -jid $room -nick $nick} e]} { fail error "nick: $e" }
}

proc sim::userStatus {} {
    set room [pick $::ROOMS]
    set show [pick {"" away dnd}]
    say "user sets status in $room to '$show'"
    if {[catch {cl muc status -jid $room -show $show -status fuzz} e]} { fail error "status: $e" }
}

# --- bookmarks (-bookmarks 1) -------------------------------------------------
#
# The account's PEP service holds urn:xmpp:bookmarks:1 (bm: room ->
# {autojoin nick name password}; bmNode: the node exists), offers
# publish-options and #compat, and notifies every change to us, ours
# included, as XEP-0402 4.1 has it. What the model expects of the client:
#   blocked(room)   why the client may be out of an autojoin room: "" for
#                   no reason (it must be in at the end); else refused,
#                   kick, ban, revoked, membersonly, destroyed, user, gaveup
#   leaveExp(room)  another device unbookmarked the room or turned its
#                   autojoin off while we were in: we must leave
#   joins(room)     join presences on this stream, user joins aside

set ::NS_BM urn:xmpp:bookmarks:1
set ::NS_PS http://jabber.org/protocol/pubsub
set ::NS_PSE http://jabber.org/protocol/pubsub#event

proc sim::bmConference {b} {
    set attrs [list -ns $::NS_BM -autojoin [expr {[dict get $b autojoin] ? "true" : "false"}]]
    if {[dict get $b name] ne ""} { lappend attrs -name [dict get $b name] }
    j conference {*}$attrs {
        if {[dict get $b nick] ne ""} { j nick -body [dict get $b nick] }
        if {[dict get $b password] ne ""} { j password -body [dict get $b password] }
    }
}

# A PEP notification to us: $what is a list of {item room} / {retract
# room} / {purge}.
proc sim::bmNotify {what} {
    variable bm
    set n [j message -from $::ACC -to $::FULL -type headline {
        j event -ns $::NS_PSE {
            if {[lindex $what 0 0] eq "purge"} {
                j purge -node $::NS_BM
            } else {
                j items -node $::NS_BM {
                    foreach w $what {
                        lassign $w kind room
                        if {$kind eq "item"} {
                            j item -id $room { j #as-is [sim::bmConference [dict get $bm $room]] }
                        } else {
                            j retract -id $room
                        }
                    }
                }
            }
        }
    }]
    toUs $n
}

proc sim::bmHandle {s} {
    variable bm; variable bmNode
    set type [attr $s type]
    set id [attr $s id]
    if {$type ni {get set}} return
    set from [expr {[attr $s to] eq "" ? "" : $::ACC}]
    set ok [list apply {{from id {body {}}} {
        set fa [expr {$from eq "" ? {} : [list -from $from]}]
        sim::toUs [j iq -type result -id $id {*}$fa -to $::FULL {
            foreach e $body { j #as-is $e }
        }]
    }} $from $id]
    set err [list apply {{from id type cond} {
        set fa [expr {$from eq "" ? {} : [list -from $from]}]
        sim::toUs [j iq -type error -id $id {*}$fa -to $::FULL {
            j error -type $type { j $cond -ns $::NS_ST }
        }]
    }} $from $id]
    if {[kid $s query http://jabber.org/protocol/disco#info] ne ""} {
        {*}$ok [list [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category account -type registered
            j identity -category pubsub -type pep
            foreach f {http://jabber.org/protocol/pubsub#publish-options
                    urn:xmpp:bookmarks:1#compat http://jabber.org/protocol/pubsub} {
                j feature -var $f
            }
        }]]
        return
    }
    set ps [kid $s pubsub $::NS_PS]
    if {$ps eq ""} {
        if {$type eq "set"} { {*}$ok } else { {*}$err cancel service-unavailable }
        return
    }
    if {[set items [kid $ps items]] ne "" && [attr $items node] eq $::NS_BM} {
        if {!$bmNode} { {*}$err cancel item-not-found; return }
        say "  PEP: the client fetches the bookmarks ([llength [dict keys $bm]])"
        {*}$ok [list [j pubsub -ns $::NS_PS {
            j items -node $::NS_BM {
                dict for {room b} $bm {
                    j item -id $room { j #as-is [sim::bmConference $b] }
                }
            }
        }]]
        return
    }
    if {[set pub [kid $ps publish]] ne "" && [attr $pub node] eq $::NS_BM} {
        set item [kid $pub item]
        set room [jid norm [attr $item id]]
        set conf [kid $item conference $::NS_BM]
        set b [dict create autojoin [expr {[attr $conf autojoin] in {true 1}}] \
            name [attr $conf name] nick "" password ""]
        foreach c [dict getdef $conf children {}] {
            if {[dict get $c tag] in {nick password}} { dict set b [dict get $c tag] [dict getdef $c body ""] }
        }
        dict set bm $room $b
        set bmNode 1
        say "  PEP: the client publishes $room $b"
        # Our write is the server's now, over another device's removal.
        variable leaveExp; unset -nocomplain leaveExp($room)
        if {[chance 0.5]} { {*}$ok; bmNotify [list [list item $room]] } else { bmNotify [list [list item $room]]; {*}$ok }
        return
    }
    if {[set ret [kid $ps retract]] ne "" && [attr $ret node] eq $::NS_BM} {
        set room [jid norm [attr [kid $ret item] id]]
        if {![dict exists $bm $room]} { {*}$err cancel item-not-found; return }
        dict unset bm $room
        say "  PEP: the client retracts $room"
        {*}$ok
        bmNotify [list [list retract $room]]
        return
    }
    if {$type eq "set"} { {*}$ok } else { {*}$err cancel item-not-found }
}

# The client in a room, or joining it.
proc sim::inOrJoining {room} { expr {[clientState $room] ne "out"} }

# The client holds a bookmark of the room: another device's removal of it
# is news to the client (one it had dropped itself already, its own
# removal not yet answered, is not).
proc sim::clientHasBm {room} {
    expr {$room in [lmap r [cl bookmarks get] { dict get $r jid }]}
}

# Something asks for the room: its autojoin bookmark is to be joined.
proc sim::unblock {room} {
    variable blocked; variable leaveExp
    if {[info exists blocked($room)] && $blocked($room) ne ""} { say "  (model: $room to be joined again, was $blocked($room))" }
    set blocked($room) ""
    unset -nocomplain leaveExp($room)
}

proc sim::block {room why} {
    variable blocked
    say "  (model: $room may stay out: $why)"
    set blocked($room) $why
}

proc sim::devBmPublish {} {
    variable bm; variable bmNode; variable leaveExp
    set room [pick $::ROOMS]
    set old [dict getdef $bm $room {}]
    set b [dict create autojoin [chance 0.6] nick [pick [concat $::OURNICKS {""}]] \
        name [pick {"" Room}] password ""]
    if {[llength $old] && [chance 0.5]} {
        # An edit of one field: autojoin flipped, or the nick.
        set b $old
        if {[chance 0.5]} { dict set b autojoin [expr {![dict get $old autojoin]}] } else {
            dict set b nick [pick [concat $::OURNICKS {""}]]
        }
    }
    dict set bm $room $b
    set bmNode 1
    say "our other device bookmarks $room: $b (was: $old)"
    set wasOn [expr {[llength $old] && [dict get $old autojoin]}]
    if {[dict get $b autojoin]} { unset -nocomplain leaveExp($room) }
    # Asks for a join unless a write of ours is out, which supersedes it.
    if {[dict get $b autojoin] && !$wasOn && [clientState $room] ne "in"
            && ![bmWritesOut]} { unblock $room }
    if {![dict get $b autojoin] && $wasOn && [inOrJoining $room] && [clientHasBm $room]} { set leaveExp($room) 1 }
    bmNotify [list [list item $room]]
}

proc sim::devBmRetract {} {
    variable bm; variable leaveExp
    if {![dict size $bm]} return
    set room [pick [dict keys $bm]]
    dict unset bm $room
    say "our other device removes the bookmark of $room"
    if {[inOrJoining $room] && [clientHasBm $room]} { set leaveExp($room) 1 }
    bmNotify [list [list retract $room]]
}

proc sim::devBmPurge {} {
    variable bm; variable leaveExp
    if {![dict size $bm]} return
    say "our other device purges the bookmarks"
    foreach room [dict keys $bm] { if {[inOrJoining $room] && [clientHasBm $room]} { set leaveExp($room) 1 } }
    set bm {}
    bmNotify [list purge]
}

proc sim::userBmAdd {} {
    set room [pick $::ROOMS]
    set auto [chance 0.6]
    set nick [pick $::OURNICKS]
    say "user bookmarks $room (autojoin $auto, nick $nick; client: [clientState $room])"
    # Autojoin turned on asks for a join only of a room the client is not
    # in: one it thinks it is in may have put us out unseen, for good.
    if {$auto && [clientState $room] ne "in"} { unblock $room; userJoined $room }
    if {[catch {cl bookmarks item -jid $room -autojoin $auto -nick $nick -onerror sim::bmRefused} e]} { fail error "bookmarks item: $e" }
}

proc sim::userBmAutojoin {} {
    set have [lmap r [cl bookmarks get] { dict get $r jid }]
    if {![llength $have]} return
    set room [pick $have]
    set auto [chance 0.5]
    say "user turns autojoin of $room to $auto (client: [clientState $room])"
    # Autojoin turned on asks for a join only of a room the client is not
    # in: one it thinks it is in may have put us out unseen, for good.
    if {$auto && [clientState $room] ne "in"} { unblock $room; userJoined $room }
    if {[catch {cl bookmarks item -jid $room -autojoin $auto -onerror sim::bmRefused} e]} { fail error "bookmarks item: $e" }
}

proc sim::userBmRemove {} {
    set room [pick $::ROOMS]
    set leave [chance 0.7]
    say "user removes the bookmark of $room (leave $leave; client: [clientState $room])"
    if {$leave} { block $room user }
    if {[catch {cl bookmarks remove -jid $room -leave $leave -onerror sim::bmRefused} e]} { fail error "bookmarks remove: $e" }
}

proc sim::userBmLeave {} {
    set room [pick $::ROOMS]
    say "user leaves $room through its bookmark (client: [clientState $room])"
    block $room user
    if {[catch {cl bookmarks leave -jid $room} e]} { fail error "bookmarks leave: $e" }
}

proc sim::userBmNick {} {
    set room [pick $::ROOMS]
    set nick [pick $::OURNICKS]
    say "user renames us in $room through its bookmark to $nick (client: [clientState $room])"
    if {[catch {cl bookmarks nick -jid $room -nick $nick} e]} { fail error "bookmarks nick: $e" }
}

proc sim::bmRefused {msg} { say "  bookmarks call answered: $msg" }

# A join the user asked for: allowed beside the bookmarks' own.
proc sim::userJoined {room} {
    variable userJoins
    dict incr userJoins $room
}

# What the client writes, for the bookmarks' expectations: a join presence
# counted; one leaving a room it is not in gives a join up (a timeout's).
proc sim::bmWatchWrite {s} {
    variable joins; variable userJoins
    if {[dict get $s tag] ne "presence"} return
    set to [attr $s to]
    if {$to eq "" || ![jid valid $to]} return
    set room [jid norm [jid bare $to]]
    if {$room ni $::ROOMS} return
    if {[attr $s type] eq "" && [kid $s x $::NS_MUC] ne ""} {
        dict incr joins $room
        set n [expr {[dict get $joins $room] - [dict getdef $userJoins $room 0]}]
        if {$n == 9} { fail join-storm "$room: $n join presences on one stream beyond the user's" }
    }
    if {[attr $s type] eq "unavailable" && ![cl muc is_joined -jid $room]
            && ![cl muc IsKnown $room]} {
        block $room gaveup
    }
}

# What reaching the client says of a room: refused a join (its id).
proc sim::bmWatchDeliver {s} {
    if {[dict get $s tag] ne "presence" || [attr $s type] ne "error"} return
    if {![string match mj* [attr $s id]]} return
    set from [attr $s from]
    if {$from eq "" || ![jid valid $from]} return
    block [jid norm [jid bare $from]] refused
}

# A new session: every autojoin bookmark is to be joined (XEP-0402 3.2).
proc sim::bmNewSession {} {
    variable bm; variable joins; variable userJoins; variable leaveExp
    set joins {}
    set userJoins {}
    # A notification the old session lost is not acted on; the new one
    # starts out of every room, and its fetch only syncs the list.
    array unset leaveExp *
    dict for {room b} $bm { if {[dict get $b autojoin]} { unblock $room } }
}

# Bookmarks' own writes not yet answered for good: on the wire (Busy,
# Next) or noted for the next stream (Pending).
proc sim::bmWritesOut {} {
    set o [cl bookmarks info vars Busy]
    set busy [set [lindex $o 0]]
    set next [set [lindex [cl bookmarks info vars Next] 0]]
    expr {[dict size $busy] || [dict size $next] || [dict size [cl bookmarks PendingAll]]}
}

proc sim::bmCheck {where} {
    variable bm; variable srv; variable leaveExp
    set mine {}
    foreach r [cl bookmarks get] {
        lappend mine [list [dict get $r jid] [dict get $r autojoin] [dict get $r nick] [dict get $r name]]
    }
    set theirs {}
    dict for {room b} $bm {
        lappend theirs [list $room [dict get $b autojoin] [dict get $b nick] [dict get $b name]]
    }
    if {[lsort $mine] ne [lsort $theirs] && ($where eq "settled" || ![bmWritesOut])} {
        fail bm-list "$where: client {[lsort $mine]}, server {[lsort $theirs]}"
    }
    foreach room $::ROOMS {
        if {[info exists leaveExp($room)] && [dict get $srv($room) us] ne ""
                && ($where eq "settled" || ![bmWritesOut])} {
            fail kept-after-unbookmark "$where $room: unbookmarked (or autojoin off) by another device, still in as [dict get $srv($room) us]"
        }
    }
}

# At the end: every autojoin room nothing said no to, joined.
proc sim::bmCheckEnd {} {
    variable bm; variable srv; variable blocked
    dict for {room b} $bm {
        if {![dict get $b autojoin]} continue
        set why [expr {[info exists blocked($room)] ? $blocked($room) : ""}]
        if {$why ne ""} continue
        set r $srv($room)
        if {![dict get $r exists] || [dict get $r banned]} continue
        if {[dict get $r membersOnly] && [ourAffil $room] in {none outcast}} continue
        if {[dict get $r us] eq ""} {
            fail autojoin-missing "$room: an autojoin bookmark, nothing refused or put us out for good, and we are not in (client: [clientState $room])"
        }
    }
}

# --- the stream ---------------------------------------------------------------
#
# mode live: stanzas flow. interrupted: the link is down, the session held
# for a resume: what the service says waits, what we write waits (hold).
# closed: no session; what we write is lost.

proc sim::serverDropsSession {} {
    variable srv; variable s2c; variable nickPending
    # No answer to a nick change of the old session's is coming.
    array unset nickPending *
    foreach r $::ROOMS {
        dict set srv($r) us ""
        dict set srv($r) silentGone 0
        dict set srv($r) unseen 0
    }
    set s2c {}
}

proc sim::interrupt {} {
    variable mode
    if {$mode ne "live"} return
    set mode interrupted
    say "stream interrupted"
    cl conn fire_state waiting
    cl conn fire_interrupted fuzz
}

proc sim::resume {} {
    variable mode; variable c2s; variable hold
    if {$mode ne "interrupted"} return
    set mode live
    lappend c2s {*}$hold
    set hold {}
    say "stream resumed"
    cl conn configure -bound-jid $::FULL
    cl conn fire_ready 1
}

# A fresh session after an interruption: the service ended the old one (and
# took us out of every room); what it never acknowledged of ours is
# replayed as XEP-0198 replay does (sm FreshReplay), the room joins handed
# to the client instead.
proc sim::fresh {} {
    variable mode; variable c2s; variable hold; variable recent
    if {$mode eq "closed"} return
    if {$mode eq "live"} interrupt
    set unacked {}
    if {[chance 0.4]} { set unacked [lrange $recent end-[between 0 2] end] }
    set queue [lmap n [concat $unacked $c2s $hold] { list $n {} }]
    lassign [::tacky::xmpp::session::sm::FreshReplay $queue {} 1] out rejoins
    serverDropsSession
    set c2s [lmap e $out { lindex $e 0 }]
    set hold {}
    set mode live
    say "stream fresh (replay [llength $out], held joins [llength $rejoins])"
    bmNewSession
    cl conn set_rejoins [lmap e $rejoins { lindex $e 0 }]
    cl conn configure -bound-jid $::FULL
    cl conn fire_ready 0
}

proc sim::close {} {
    variable mode; variable c2s; variable hold
    if {$mode eq "closed"} return
    set mode closed
    serverDropsSession
    set c2s {}
    set hold {}
    say "stream closed"
    cl conn fire_state disconnected
    cl conn fire_disconnect fuzz
}

proc sim::reconnect {} {
    variable mode
    if {$mode ne "closed"} return
    set mode live
    say "stream connected afresh"
    bmNewSession
    cl conn configure -bound-jid $::FULL
    cl conn fire_ready 0
}

proc sim::tick {} {
    set ms [pick {10 500 5000 30000 61000 130000 700000}]
    say "time passes: $ms ms"
    advance $ms
}

# --- moving stanzas ---------------------------------------------------------

proc sim::collect {} {
    variable cursor; variable c2s; variable hold; variable mode; variable opts
    set w [cl conn get_written]
    for {} {$cursor < [llength $w]} {incr cursor} {
        set s [lindex $w $cursor]
        if {[dict get $s tag] ne "iq" || [string match *muc* [attr $s to]]} {
            say "  client writes ($mode): [brief $s]"
        }
        watchWrite $s
        if {[dict get $opts -bookmarks]} { bmWatchWrite $s }
        switch -- $mode {
            live { lappend c2s $s }
            interrupted { lappend hold $s }
        }
    }
}

# XEP-0410: "A client should not perform a self-ping after initiating a
# nickname change, and before receiving the response to the nickname change
# from the service." A nick change is in flight from the client's presence
# to another nick of a room it is in until a self-presence (110) or an
# error from that nick comes back.
proc sim::watchWrite {s} {
    variable nickPending
    set to [attr $s to]
    if {$to eq "" || ![jid valid $to]} return
    set room [jid norm [jid bare $to]]
    if {$room ni $::ROOMS} return
    set nick [jid resource $to]
    if {[dict get $s tag] eq "presence" && [attr $s type] eq "" && $nick ne ""
            && [cl muc is_joined -jid $room] && $nick ne [cl muc my_nick -jid $room]} {
        set nickPending($room) $nick
    }
    if {[dict get $s tag] eq "iq" && [kid $s ping urn:xmpp:ping] ne ""
            && [info exists nickPending($room)]} {
        fail ping-during-nick-change "$room: self-ping to $to while a change to $nickPending($room) is unanswered"
    }
}

# What reaching the client settles: a nick change answered; a self-ping
# answered not-acceptable (XEP-0410: not joined, "it should perform a
# re-join"), which must take a room the client thinks it is in out of that
# state -- a <Left> a host or bookmarks can rejoin on, or a join.
proc sim::deliver {s} {
    variable nickPending; variable pingNA
    set from [attr $s from]
    set room [expr {$from ne "" && [jid valid $from] ? [jid norm [jid bare $from]] : ""}]
    if {[dict get $s tag] eq "presence" && [info exists nickPending($room)]} {
        set x [kid $s x $::NS_USER]
        set self 0
        foreach c [dict getdef $x children {}] {
            if {[dict get $c tag] eq "status" && [attr $c code] eq "110"} { set self 1 }
        }
        if {$self || ([attr $s type] eq "error" && [jid resource $from] eq $nickPending($room))} {
            unset nickPending($room)
        }
    }
    set na [expr {[dict get $s tag] eq "iq" && [dict exists $pingNA [attr $s id]]}]
    set before [expr {$na && [cl muc is_joined -jid $room]}]
    if {$na} { dict unset pingNA [attr $s id] }
    variable opts
    if {[dict get $opts -bookmarks]} { bmWatchDeliver $s }
    feed $s
    if {$before} {
        update
        if {[cl muc is_joined -jid $room]} {
            fail ping-not-acted "$room: a self-ping answered not-acceptable and the client still says joined"
        }
    }
}

# Move stanzas both ways, each step taken with probability $p, until
# nothing moves. FIFO each way, as a stream is.
proc sim::pump {{p 1}} {
    variable c2s; variable s2c; variable mode; variable recent
    for {set round 0} {$round < 5000} {incr round} {
        update
        collect
        if {$mode ne "live"} return
        set did 0
        if {[llength $c2s] && ($p >= 1 || [chance $p])} {
            set s [lindex $c2s 0]
            set c2s [lrange $c2s 1 end]
            handle $s
            lappend recent $s
            set recent [lrange $recent end-4 end]
            set did 1
        }
        if {[llength $s2c] && ($p >= 1 || [chance $p])} {
            set s [lindex $s2c 0]
            set s2c [lrange $s2c 1 end]
            if {[dict get $s tag] eq "presence"} { say "  to client: [brief $s]" }
            if {[dict get $s tag] eq "message"} { say "  to client: PEP notification" }
            deliver $s
            set did 1
        }
        if {!$did} return
    }
    fail error "pump runaway"
}

proc sim::quiet {} {
    variable c2s; variable s2c; variable hold; variable mode
    expr {$mode eq "live" && ![llength $c2s] && ![llength $s2c] && ![llength $hold]}
}

# --- what the host heard ------------------------------------------------------
#
# A host keeps a room's roster and joined flag from the events alone; at a
# quiet point it must match what the queries answer.

proc sim::onEvent {event args} {
    variable evRoster; variable evJoined
    set room [dict getdef $args -jid ""]
    say "  event $event [string range $args 0 150]"
    switch -- $event {
        <Disconnect> {
            array unset evRoster *
            array unset evJoined *
            variable nickPending; array unset nickPending *
            return
        }
        <Joined> {
            if {[info exists evJoined($room)] && $evJoined($room)} {
                fail joined-twice "$room: <Joined> while joined (no <Left> between)"
            }
            set evJoined($room) 1
        }
        <Left> - <Destroyed> {
            variable nickPending; unset -nocomplain nickPending($room)
            # A failed join's end (since 1.2.8), and a join the user left
            # (-involuntary 0, as the room's echo of the leave tells it), are
            # told without <Joined>.
            if {(![info exists evJoined($room)] || !$evJoined($room))
                    && ![dict getdef $args -failed 0]
                    && !($event eq "<Left>" && ![dict getdef $args -involuntary 1])} {
                fail exit-unjoined "$room: $event for a room the host never heard joined"
            }
            set evJoined($room) 0
            set evRoster($room) {}
        }
        <Presence> {
            dict set evRoster($room) [dict get $args -nick] 1
        }
        <Unavailable> {
            if {[info exists evRoster($room)]} { dict unset evRoster($room) [dict get $args -nick] }
        }
        <NickChanged> {
            if {[info exists evRoster($room)]} { dict unset evRoster($room) [dict get $args -oldNick] }
        }
    }
}

# --- the check ----------------------------------------------------------------

proc sim::clientNicks {room} {
    lsort [lmap o [cl muc occupants -jid $room] { dict get $o nick }]
}

# The client against the service, at a quiet point.
proc sim::check {where} {
    variable srv; variable evRoster; variable evJoined
    set joinedRooms {}
    foreach room $::ROOMS {
        set r $srv($room)
        set in [cl muc is_joined -jid $room]
        set us [dict get $r us]
        set srvIn [expr {$us ne ""}]
        if {$in} { lappend joinedRooms $room }
        if {$in && !$srvIn && [dict get $r silentGone]} continue
        if {$in != $srvIn} {
            # ghost: the service has us, the client not (via the join that
            # let us in); phantom: the client says joined, the service not.
            set cat [expr {$srvIn ? "joined-ghost-[dict getdef $r via x]" : "joined-phantom"}]
            fail $cat "$where $room: client joined=$in, service has us=[expr {$srvIn ? $us : "no"}]"
        }
        set cn [clientNicks $room]
        set sn {}
        if {$srvIn} {
            set sn [lsort -unique [concat [dict keys [dict get $r occupants]] [list $us] \
                [expr {[dict get $r dev] ne "" ? [list [dict get $r dev]] : {}}]]]
        }
        if {$cn ne $sn} {
            fail [expr {[dict get $r unseen] ? "unseen-rejoin" : (!$in ? "roster-unjoined" : "roster")}] \
                "$where $room: client sees {$cn}, service has {$sn}"
        }
        set en [lsort [dict keys [expr {[info exists evRoster($room)] ? $evRoster($room) : {}}]]]
        if {$en ne $cn} { fail event-roster "$where $room: events say {$en}, occupants says {$cn}" }
        set ej [expr {[info exists evJoined($room)] ? $evJoined($room) : 0}]
        if {$ej != $in} { fail event-joined "$where $room: events say joined=$ej, is_joined=$in" }
        set st [cl bookmarks RoomState $room]
        if {($st eq "joined") != $in} { fail room-state "$where $room: <RoomState> $st, is_joined=$in" }
        if {$st eq "joining" && [clientState $room] eq "out"} {
            fail room-state "$where $room: <RoomState> joining for a room the client has no join of"
        }
        if {!$in || !$srvIn} continue
        set mine [cl muc my_nick -jid $room]
        if {$mine ne $us} { fail nick "$where $room: client nick $mine, service $us" }
        set role [cl muc my_role -jid $room]
        if {$role ne [dict get $r role]} { fail role "$where $room: our role $role, service [dict get $r role]" }
        set aff [cl muc my_affiliation -jid $room]
        if {$aff ne [ourAffil $room]} { fail affiliation "$where $room: our affiliation $aff, service [ourAffil $room]" }
        foreach o [cl muc occupants -jid $room] {
            set n [dict get $o nick]
            if {![dict exists $r occupants $n]} continue
            set so [dict get $r occupants $n]
            foreach f {role affiliation} {
                if {[dict get $o $f] ne [dict get $so $f]} {
                    fail occupant "$where $room: $n's $f [dict get $o $f], service [dict get $so $f]"
                }
            }
        }
    }
    set rooms [lsort [cl muc rooms]]
    if {$rooms ne [lsort $joinedRooms]} { fail rooms "$where: rooms {$rooms}, is_joined {[lsort $joinedRooms]}" }
    variable opts
    if {[dict get $opts -bookmarks]} { bmCheck $where }
}

# --- a run ----------------------------------------------------------------------

set ::sim::events {
    12 userJoin
     6 userLeave
     4 userNick
     3 userStatus
     8 otherJoins
     6 otherLeaves
     3 otherNick
     3 otherRole
     2 ourRole
     2 kickUs
     1 banUs
     1 unbanUs
     1 revokeUs
     2 grantUs
     1 flipMembersOnly
     1 destroyRoom
     1 shutdown
     1 silentDrop
     3 devJoins
     2 devLeaves
     2 devNick
     3 interrupt
     3 resume
     3 fresh
     1 close
     2 reconnect
     6 tick
}

set ::sim::bmEvents {
     4 userBmAdd
     2 userBmAutojoin
     2 userBmRemove
     2 userBmLeave
     2 userBmNick
     4 devBmPublish
     2 devBmRetract
     1 devBmPurge
}

proc sim::nextEvent {} {
    variable events; variable opts; variable bmEvents
    set all $events
    if {[dict get $opts -bookmarks]} { set all [concat $events $bmEvents] }
    set total 0
    foreach {w e} $all { incr total $w }
    set r [expr {[rnd] % $total}]
    foreach {w e} $all {
        if {$r < $w} { return $e }
        incr r -$w
    }
}

proc sim::reset {seed} {
    variable srv; variable now; variable epoch
    array unset srv *
    variable c2s {}
    variable s2c {}
    variable hold {}
    variable recent {}
    variable cursor 0
    variable mode live
    variable joinSeq 0
    variable joinAnswers {}
    variable findings {}
    variable log {}
    variable timers {}
    variable evRoster; array unset evRoster *
    variable evJoined; array unset evJoined *
    variable nickPending; array unset nickPending *
    variable pingNA {}
    set now $epoch
    srand $seed
    # A non-occupant's presence without <x/>: kicked (333, the spec since
    # 1.32), joined (groupchat 1.0), or ignored.
    variable gc10 [pick {kick kick join ignore}]
    # A repeated join answered in full (MUST) or, rarely, with our own
    # presence alone (not compliant).
    variable rejoinFull [chance 0.85]
    variable msnShare [pick {1 1 1 0.5 0}]
    variable msnNick [pick {moves moves refuse split}]
    variable refuse [pick {0 0 0 0.03 0.1}]
    # devLeave: what the remaining session of a shared nick hears when the
    # other leaves (refresh: a self-presence; nothing). intoDev: Prosody's
    # "you are joining pre-existing session" notice ahead of a rename into
    # a nick another session of ours holds.
    variable devLeave [pick {refresh nothing}]
    variable intoDevNotice [chance 0.5]
    variable kickNo110 [chance 0.3]
    variable rewrite [pick {0 0 0.2}]
    variable swallow [pick {0 0 0.05}]
    variable autoAnswer [pick {1 1 0.7 0.4}]
    variable profile
    set profile [dict get $::sim::opts -profile]
    switch -- $profile {
        prosody {
            set gc10 refuse; set rejoinFull 1; set msnShare 1; set msnNick splitp
            set devLeave refresh; set intoDevNotice 1; set kickNo110 0
            set refuse 0; set swallow 0; set rewrite 0
        }
        ejabberd {
            set gc10 join; set rejoinFull 1; set msnShare 1; set msnNick split
            set devLeave nothing; set intoDevNotice 0; set kickNo110 0
            set refuse 0; set swallow 0.03; set rewrite 0
        }
        spec {
            set gc10 kick; set rejoinFull 1; set msnShare 1; set msnNick moves
            set devLeave refresh; set intoDevNotice 0; set kickNo110 0
        }
    }
    foreach room $::ROOMS {
        set occs {}
        foreach n [lrange $::OTHERS 0 [between -1 2]] {
            dict set occs $n [dict create role [pick {participant moderator}] \
                affiliation [pick {none member admin}] jid $n@example.com/r]
        }
        set mo [chance 0.3]
        if {$mo} {
            dict for {n o} $occs { if {[dict get $o affiliation] eq "none"} { dict set occs $n affiliation member } }
        }
        set members {}
        set mine [pick {none member member admin owner}]
        if {$mine ne "none"} { dict set members $::ACC $mine }
        set dev ""
        if {[chance 0.3]} {
            set dev [pick {me me2 ann}]
            if {[dict exists $occs $dev] || ($mo && $mine eq "none")} { set dev "" }
        }
        set srv($room) [dict create exists [chance 0.85] membersOnly $mo \
            nonanon [chance 0.5] occId [chance 0.6] members $members banned 0 \
            occupants $occs us "" role none silentGone 0 unseen 0 dev $dev]
        if {![dict get $srv($room) exists]} { dict set srv($room) dev "" }
    }
    variable bm {}
    variable bmNode 0
    variable blocked; array unset blocked *
    variable leaveExp; array unset leaveExp *
    variable joins {}
    variable userJoins {}
    if {[dict get $::sim::opts -bookmarks]} {
        foreach room $::ROOMS {
            if {[chance 0.5]} {
                dict set bm $room [dict create autojoin [chance 0.7] \
                    nick [pick [concat $::OURNICKS {""}]] name "" password ""]
            }
        }
        set bmNode [chance 0.9]
        if {!$bmNode} { set bm {} }
        say "  bookmarks on the server: $bm"
    }
    say "seed $seed profile $profile gc10 $gc10 devLeave $devLeave intoDevNotice $intoDevNotice rejoin [expr {$rejoinFull ? "full" : "self-only(not compliant)"}] msnShare $msnShare msnNick $msnNick refuse $refuse kickNo110 $kickNo110 rewrite $rewrite swallow $swallow auto $autoAnswer"
    foreach room $::ROOMS { say "  $room $srv($room)" }
}

proc sim::settle {} {
    pump 1
    for {set i 0} {$i < 3} {incr i} { update; pump 1 }
}

proc sim::run {seed nEvents} {
    variable autoAnswer; variable mode; variable srv; variable joinAnswers
    reset $seed
    set ::tacky_muc::MonoCmd {clock milliseconds}
    cl bus subscribe ::sim <Disconnect> [list sim::onEvent <Disconnect>]
    foreach e {<Joined> <Left> <Destroyed> <Presence> <Unavailable> <NickChanged>} {
        cl bus subscribe ::sim muc:$e [list sim::onEvent $e]
    }
    cl conn configure -bound-jid $::FULL
    cl conn fire_ready 0
    settle
    for {set e 0} {$e < $nEvents} {incr e} {
        set ev [nextEvent]
        $ev
        pump $autoAnswer
        if {[quiet]} { check "after #$e $ev" }
    }
    # The end: the stream up, everything delivered, then the clock run past
    # every join's timeout and twice past the self-ping's idle time, so the
    # client has had every chance to learn what it could not know.
    switch -- $mode { closed reconnect interrupted { if {[chance 0.5]} resume else fresh } }
    settle
    check end
    foreach ms [list 61000 [expr {$::tacky_muc::PingIdleMs + 2 * $::tacky_muc::PingTickMs}] \
            [expr {$::tacky_muc::PingIdleMs + 2 * $::tacky_muc::PingTickMs}]] {
        advance $ms
        settle
    }
    check settled
    if {[dict get $::sim::opts -bookmarks]} { bmCheckEnd }
    foreach room $::ROOMS {
        if {[dict get $srv($room) silentGone] && [cl muc is_joined -jid $room]} {
            fail never-noticed "$room: the service dropped us and the client still says joined"
        }
    }
    dict for {k answers} $joinAnswers {
        if {[llength $answers] != 1} { fail join-answer "join $k answered [llength $answers] times: $answers" }
    }
}

# One seed in a fresh environment: its findings, each {category message}.
proc sim::seed {seed nEvents {opts {}}} {
    set ::sim::opts [dict merge {-rejoin 1 -nickout 1 -profile mixed -bookmarks 0} $opts]
    set tenv [tacky_env -mock conn -account $::ACC]
    uplevel #0 [dict get $tenv -setup]
    set ::sim::virtual 1
    if {[catch {sim::run $seed $nEvents} err]} {
        sim::fail error "run: $err [string range $::errorInfo 0 600]"
    }
    # A fault (messagestore Fault) is a finding of its own, each one the
    # seed met; the run went on past it, as a user's would.
    foreach f [tacky_messagestore TakeFaults] {
        sim::fail fault "[dict get $f what]: [dict get $f error]"
        if {$::sim::verbose} { puts "FAULT [dict get $f trace]" }
    }
    catch {$::_client bus unsubscribe ::sim}
    set ::sim::virtual 0
    set ::sim::timers {}
    uplevel #0 [dict get $tenv -cleanup]
    return $::sim::findings
}

interp bgerror {} [list apply {{msg opts} {
    # A bookmark's save refused (or its iq timed out) reaches a host as a
    # background error when its call took no -onerror (bookmarks leave,
    # nick): told, not a finding.
    if {[string match "Could not save bookmark*" $msg] || [string match "Could not remove bookmark*" $msg]} {
        sim::say "  bookmarks error told the host: $msg"
        return
    }
    sim::fail error "bg: $msg"
    if {$::sim::verbose} { puts "BGERROR [dict get $opts -errorinfo]" }
}}]
if {[info exists ::FUZZ_LIB]} return

set opts $::FUZZ_OPTS
set ::sim::verbose [dict get $opts -v]
set seeds [expr {[dict get $opts -seed] ne "" ? [list [dict get $opts -seed]] \
    : [lseq [dict get $opts -from] [dict get $opts -to]]}]
set byCat [dict create]
set byFirst [dict create]
set bad 0
foreach seed $seeds {
    set found [sim::seed $seed [dict get $opts -events] [dict filter $opts key -rejoin -nickout -profile -bookmarks]]
    if {[llength $found]} {
        incr bad
        set cats [lsort -unique [lmap f $found { lindex $f 0 }]]
        foreach c $cats { dict lappend byCat $c $seed }
        dict lappend byFirst [lindex $found 0 0] $seed
        puts "SEED $seed: [llength $found] findings ($cats): [lindex $found 0 1]"
        if {$::sim::verbose} { puts [join $::sim::log \n] }
    } elseif {![dict get $opts -quiet]} { puts "seed $seed ok" }
}
puts "done: [llength $seeds] seeds, $bad with findings"
puts "every finding, by category:"
dict for {c s} $byCat { puts "  $c: [llength $s] seeds, e.g. [lrange $s 0 9]" }
puts "first finding of each seed, by category:"
dict for {c s} $byFirst { puts "  $c: [llength $s] seeds, e.g. [lrange $s 0 9]" }
