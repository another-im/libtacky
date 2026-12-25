# occupants.tcl - part of tacky::xmpp::mucservice (mucservice.tcl): the
# occupants' presence, the join and its errors, leaving, ghosts, nick
# changes, the occupants shown without a session (and their eviction), the
# XEP-0410 self-ping, and the notifies that touch occupants.

namespace eval ::tacky::xmpp::mucservice {}

# The default role of affiliation AFF in a room whose info is INFO.
proc ::tacky::xmpp::mucservice::DefaultRole {aff info} {
    switch -- $aff {
        owner - admin { return moderator }
        outcast { return none }
        member { return participant }
        default { return [expr {[Getd $info moderated 0] ? "visitor" : "participant"}] }
    }
}

# XEP-0045's rank of an affiliation (owner highest) and of a role.
proc ::tacky::xmpp::mucservice::AffRank {aff} {
    dict getdef {owner 4 admin 3 member 2 none 1 outcast 0} $aff 1
}
proc ::tacky::xmpp::mucservice::RoleRank {role} {
    dict getdef {moderator 3 participant 2 visitor 1 none 0} $role 0
}

# The occupant entry of a backend's member dict M (its defaults filled).
proc ::tacky::xmpp::mucservice::Entry {m info virtual} {
    set aff [Getd $m affiliation none]
    if {$aff eq ""} { set aff none }
    set role [Getd $m role]
    if {$role eq ""} { set role [DefaultRole $aff $info] }
    dict create nick [Getd $m nick] jid [Getd $m jid] affiliation $aff role $role \
        hats [Getd $m hats] last [tacky::clock milliseconds] virtual $virtual show "" status "" \
        protected [expr {[string is true -strict [Getd $m protected 0]] ? 1 : 0}] \
        admitted [Admitted $m] \
        seesjids [SeesKey $m] self [Getd $m self] item [ItemNodes $m] {*}[AvatarKey $m]
}

# A member dict's `item`: the backend's own nodes for the occupant's
# muc#user <item/> (a guest's mark, say). Left out: what is no node that can
# be written, and one in no namespace or in the stream's or XEP-0045's: the
# <actor/>, the <reason/> and the rest of an item are the service's.
proc ::tacky::xmpp::mucservice::ItemNodes {m} {
    variable NS_MUC
    set out {}
    if {[catch {llength [Getd $m item]}]} { return {} }
    foreach n [Getd $m item] {
        if {[catch {
            set n [::tacky::core::xml::parse [::tacky::core::xml::write $n]]
            set ns [dict get $n ns]
        }]} continue
        if {$ns eq "" || [string match jabber:* $ns] || $ns eq $NS_MUC || [string match $NS_MUC#* $ns]} continue
        lappend out $n
    }
    return $out
}

# A member dict's (or an entry's) `admitted`: 1 for one the backend lets
# into a members-only room though its affiliation is none (a guest with an
# invitation): the rules for those without an affiliation leave it be.
proc ::tacky::xmpp::mucservice::Admitted {m} {
    expr {[string is true -strict [Getd $m admitted 0]] ? 1 : 0}
}

# A member dict's `avatar_hash`, as the entry's keys: {} when the backend
# says nothing (no XEP-0153 child then), else the hash ("" for no photo).
proc ::tacky::xmpp::mucservice::AvatarKey {m} {
    if {![dict exists $m avatar_hash]} { return {} }
    list avatar_hash [dict get $m avatar_hash]
}

# A member dict's `sees_jids`: 1 or 0 as the backend says, "" when it says
# nothing (the room's rule then: a moderator, or a non-anonymous room).
proc ::tacky::xmpp::mucservice::SeesKey {m} {
    if {![dict exists $m sees_jids]} { return "" }
    expr {[string is true -strict [dict get $m sees_jids]] ? 1 : 0}
}

# The mid of session FULL in room K, "" for none.
proc ::tacky::xmpp::mucservice::MidOf {k full} {
    set s [RGet $k [list sessions $full]]
    if {$s eq ""} { return "" }
    dict get $s mid
}

# The room's sessions are written through these two alone, which keep its
# `bymid` (mid -> {full 1}, each in the sessions' own order) beside them:
# an occupant's sessions are then a lookup, not a walk over the room's
# every session (a presence to S sessions walked them S times).
proc ::tacky::xmpp::mucservice::SessionSet {k from s} {
    set was [MidOf $k $from]
    RSet $k [list sessions $from] $s
    set mid [dict get $s mid]
    if {$was eq $mid} return
    if {$was ne ""} { BymidUnset $k $was $from }
    if {$was eq ""} {
        RSet $k [list bymid $mid $from] 1
    } else {
        # A session that keeps its place among the sessions but changes
        # occupant: its new occupant's list again in the sessions' order.
        set l {}
        dict for {f sv} [RGet $k sessions] {
            if {[dict get $sv mid] eq $mid} { dict set l $f 1 }
        }
        RSet $k [list bymid $mid] $l
    }
}

proc ::tacky::xmpp::mucservice::SessionUnset {k from} {
    set mid [MidOf $k $from]
    RUnset $k [list sessions $from]
    if {$mid ne ""} { BymidUnset $k $mid $from }
}

proc ::tacky::xmpp::mucservice::BymidUnset {k mid from} {
    RUnset $k [list bymid $mid $from]
    if {![dict size [RGet $k [list bymid $mid]]]} { RUnset $k [list bymid $mid] }
}

# Whether session TO is shown occupant MID's presence: everybody's, but for
# one the backend let in `alone`, which is shown its own occupant's only.
proc ::tacky::xmpp::mucservice::SeesOcc {k to mid} {
    expr {![RGet $k [list sessions $to alone] 0] || [MidOf $k $to] eq $mid}
}

# Occupant MID's sessions (full JIDs) in the order the room holds them.
proc ::tacky::xmpp::mucservice::MidSessions {k mid} {
    dict keys [RGet $k [list bymid $mid]]
}

# Whether the receiver TO (a session) may see occupant MID's real JID:
# its own always; else what the backend said of the receiver (its member
# dict's sees_jids), and when it said nothing a non-anonymous room or a
# moderator (XEP-0045's rule).
proc ::tacky::xmpp::mucservice::SeesJid {k to mid} {
    if {[MidOf $k $to] eq $mid} { return 1 }
    SeesJids $k $to
}

# The same of the occupants at large, its own apart.
proc ::tacky::xmpp::mucservice::SeesJids {k to} {
    set rmid [MidOf $k $to]
    if {$rmid ne ""} {
        set v [RGet $k [list occ $rmid seesjids]]
        if {$v ne ""} { return $v }
    }
    if {[Getd [RGet $k info] anonymity semi] eq "non"} { return 1 }
    if {$rmid ne "" && [RGet $k [list occ $rmid role]] eq "moderator"} { return 1 }
    return 0
}

# Occupant MID's presence to session TO. Options: -type, -codes, -newnick
# (303's), -actor NICK, -reason R, -entry E (else the occupant's), -id,
# -destroy {jid J reason R}, -mav VERSION (XEP-0463's <mav until/>).
proc ::tacky::xmpp::mucservice::OccPresence {H k mid to args} {
    variable NS_USER
    variable NS_OCC
    variable NS_HATS
    variable NS_MAV
    variable NS_VCARD_UPDATE
    set o [dict merge {-type "" -codes {} -newnick "" -actor "" -reason "" -entry "" -id ""
        -destroy "" -mav "" -status ""} $args]
    set e [dict get $o -entry]
    if {$e eq ""} { set e [RGet $k [list occ $mid]] }
    set room [RoomOf $k]
    set type [dict get $o -type]
    set role [if {$type eq "unavailable"} {string cat none} else {Getd $e role participant}]
    set aff [Getd $e affiliation none]
    set attrs [list -from $room/[Getd $e nick] -to $to]
    if {$type ne ""} { lappend attrs -type $type }
    if {[dict get $o -id] ne ""} { lappend attrs -id [dict get $o -id] }
    set real [Getd $e jid]
    if {[MidOf $k $to] eq $mid} {
        set real $to
    } elseif {$real eq ""} {
        # an XMPP member's first session
        set real [lindex [MidSessions $k $mid] 0]
    }
    set see [expr {$real ne "" && [SeesJid $k $to $mid]}]
    set own [expr {$type eq "" && [MidOf $k $to] eq $mid}]
    j presence {*}$attrs {
        if {$type eq "" && [Getd $e show] ne ""} { j show -body [Getd $e show] }
        if {[dict get $o -status] ne ""} {
            j status -body [dict get $o -status]
        } elseif {$type eq "" && [Getd $e status] ne ""} {
            j status -body [Getd $e status]
        }
        j x -ns $NS_USER {
            set iattrs [list -affiliation $aff -role $role]
            if {$see} { lappend iattrs -jid $real }
            if {[dict get $o -newnick] ne ""} { lappend iattrs -nick [dict get $o -newnick] }
            j item {*}$iattrs {
                if {[dict get $o -actor] ne ""} { j actor -nick [dict get $o -actor] }
                if {[dict get $o -reason] ne ""} { j reason -body [dict get $o -reason] }
                foreach n [Getd $e item] { j #as-is $n }
            }
            foreach c [dict get $o -codes] { j status -code $c }
            set d [dict get $o -destroy]
            if {$d ne ""} {
                set dattrs [expr {[Getd $d jid] ne "" ? [list -jid [Getd $d jid]] : {}}]
                j destroy {*}$dattrs {
                    if {[Getd $d reason] ne ""} { j reason -body [Getd $d reason] }
                }
            }
            if {[dict get $o -mav] ne ""} { j mav -ns $NS_MAV -until [dict get $o -mav] }
        }
        j occupant-id -ns $NS_OCC -id [OccupantId $H $room $mid]
        if {$type eq "" && [llength [Getd $e hats]]} {
            j hats -ns $NS_HATS {
                foreach h [Getd $e hats] {
                    set hattrs [list -uri [Getd $h uri] -title [Getd $h title]]
                    if {[Getd $h hue] ne ""} { lappend hattrs -hue [Getd $h hue] }
                    j hat {*}$hattrs
                }
            }
        }
        # XEP-0153: the member dict's `avatar_hash`, an empty <photo/> for
        # "" (no photo), nothing when the backend did not say.
        if {$type eq "" && [dict exists $e avatar_hash]} {
            set sha [dict get $e avatar_hash]
            j x -ns $NS_VCARD_UPDATE { if {$sha ne ""} { j photo -body $sha } else { j photo } }
        }
        # The member dict's `self`: elements for the member's own sessions
        # alone (a MUX channel's <permissions/>, its standing there).
        if {$own} {
            foreach n [Getd $e self] { j #as-is $n }
        }
    }
}

# Occupant MID's presence to every session of the room that is shown it
# (each with its own view: 110 added on MID's own sessions). SKIP:
# sessions left out.
proc ::tacky::xmpp::mucservice::Broadcast {H k mid args} {
    set skip [Getd $args -skip]
    dict unset args -skip
    set codes [Getd $args -codes]
    dict unset args -codes
    foreach to [Sessions $k] {
        if {$to in $skip || ![SeesOcc $k $to $mid]} continue
        set c $codes
        if {[MidOf $k $to] eq $mid} { set c [linsert $c 0 110] }
        Send $H [OccPresence $H $k $mid $to -codes $c {*}$args]
    }
}

# A presence error for the join or nick change NODE (XEP-0045 7.2: <x muc/>,
# the id echoed, the error by the room).
proc ::tacky::xmpp::mucservice::PresenceError {H node cond {text ""} {type ""} {uri ""} {app ""}} {
    variable NS_MUC
    variable JOIN_TYPES
    if {$type eq ""} { set type [dict getdef $JOIN_TYPES $cond [TypeOf $cond]] }
    set attrs [list -type error -to [Attr $node from] -from [Attr $node to]]
    if {[Attr $node id] ne ""} { lappend attrs -id [Attr $node id] }
    set e [ErrorNode $cond $type $text [jid bare [Attr $node to]] $uri $app]
    Send $H [j presence {*}$attrs {
        j x -ns $NS_MUC
        j #as-is $e
    }]
}

# Runs SCRIPT (a presence task's body) in the caller's frame: a `fail`
# raised in it is NODE's presence error.
proc ::tacky::xmpp::mucservice::PresenceGuard {H node script} {
    set code [catch {uplevel 1 $script} msg opts]
    if {$code != 1} return
    if {[::tacky::xmpp::fail::is $opts]} {
        lassign [FailArgs $opts] cond type text app uri
        PresenceError $H $node $cond $text $type $uri $app
        return
    }
    return -options $opts $msg
}

# A presence to a room (the room's queue).
proc ::tacky::xmpp::mucservice::PresenceIn {H room viewer node} {
    variable NS_MUC
    set k [K $H $room $viewer]
    set from [Full [Attr $node from]]
    set type [Attr $node type]
    set here [expr {[RGet $k [list sessions $from]] ne ""}]
    switch -- $type {
        "" {
            set x [lindex [xsearch $node x -ns $NS_MUC] 0]
            set nick [jid resource [Attr $node to]]
            if {!$here && $x ne "" && [Hold $H $viewer] ne {} && [HoldMs $H $viewer] > 0} {
                # the rooms load: this join waits for them (state ready)
                Park $H $viewer $node
                return
            }
            PresenceGuard $H $node {
                CheckHold $H $viewer
                if {$here} {
                    set mine [RGet $k [list sessions $from nick]]
                    if {$nick ne "" && [Fold $nick] ne [Fold $mine]} {
                        NickChange $H $k $from $node $nick
                    } elseif {$x ne ""} {
                        # a join again from a joined session: a full resync
                        Join $H $k $from $node $x $mine
                    } else {
                        Update $H $k $from $node
                    }
                } elseif {$x eq ""} {
                    # XEP-0045 7.2.1: no <x muc/> from someone not in the
                    # room (Groupchat 1.0): not taken.
                    Kicked $H $k $from $node
                } else {
                    Join $H $k $from $node $x $nick
                }
            }
        }
        unavailable {
            if {$here} { Leave $H $k $from 1 [lindex [xsearch $node status -get body] 0] }
        }
        error {
            if {$here && [Ghostly $H $node]} { Ghost $H $k $from }
            Tell $H bounced $room $node
        }
    }
    Tidy $k
}

# A room with nobody joined and nothing shown is forgotten.
proc ::tacky::xmpp::mucservice::Tidy {k} {
    if {[dict size [RGet $k sessions]] == 0} { Forget $k }
}

# 1 when the error stanza NODE says its sender is gone (XEP-0045 18.1:
# a routing error, the server's word that the session or its server is
# unreachable), so its session is a ghost. An error its own client
# answered (feature-not-implemented, not-acceptable, forbidden, ...) keeps
# it; so does the server refusing one of ours as malformed (a nick it
# would not route), which is logged.
proc ::tacky::xmpp::mucservice::Ghostly {H node} {
    variable GHOST_CONDITIONS
    set cond [dict get [::tacky::xmpp::stanza_error $node] condition]
    if {$cond eq "jid-malformed"} {
        Log $H warn "the server refused a room stanza to [Attr $node from] as jid-malformed"
        return 0
    }
    expr {$cond in $GHOST_CONDITIONS}
}

namespace eval ::tacky::xmpp::mucservice {
    # The routing errors that make a session a ghost.
    variable GHOST_CONDITIONS {
        gone item-not-found recipient-unavailable redirect remote-server-not-found
        remote-server-timeout service-unavailable
    }
}

proc ::tacky::xmpp::mucservice::Kicked {H k from node} {
    variable NS_USER
    Send $H [j presence -type unavailable -from [Attr $node to] -to [Attr $node from] {
        j x -ns $NS_USER {
            j item -affiliation none -role none
            foreach c {110 307 333} { j status -code $c }
        }
    }]
}

# The join of session FROM as NICK (a resync when it is joined already).
proc ::tacky::xmpp::mucservice::Join {H k from node x nick} {
    variable NS_MAV
    set room [RoomOf $k]
    set viewer [Bare $from]
    if {$nick eq "" || ![NickOk $room $nick]} {
        Fail jid-malformed -text "Join the room as room@domain/nick."
    }
    set info [V $H room $room $viewer {*}[Cx $H purpose join from $from]]
    RSet $k info $info
    set password [xsearch $x password -get body]
    set a [V $H admit $room $from $nick [dict create password $password]]
    set mid [Getd $a mid $viewer]
    if {$mid eq ""} { set mid $viewer }
    # the backend made the room by this join (XEP-0045 10.1)
    set created [string is true -strict [Getd $a created 0]]
    # the nick the backend gives is the member's, never the one asked
    # instead: a reserved nick that is no resourcepart refuses the join
    set got [Getd $a nick $nick]
    if {$got eq ""} { set got $nick }
    if {![NickOk $room $got]} {
        Log $H warn "$room: the nick the backend gives $mid is not a valid nick; the join of $from refused"
        # a room this join made has nobody in it then
        if {$created} { Tell $H left $room $from $mid }
        Fail not-acceptable -text "Your nick in this room is not a valid nick."
    }
    # One more session of an occupant in the room is seated under the
    # occupant's nick, whatever it asked (one nick per occupant; 210 tells
    # it, XEP-0045 7.2): a second nick was never announced to anyone
    # and stayed bound after both left.
    set present [RGet $k [list occ $mid]]
    if {$present ne "" && ![Getd $present virtual 0] && [Getd $present nick] ne ""} {
        set got [Getd $present nick]
    }
    set e [Entry $a $info 0]
    dict set e nick $got
    set aff [dict get $e affiliation]
    if {$aff eq "outcast"} { Fail forbidden -text "You are banned from this room." }
    if {[Getd $info membersonly 0] && $aff ni {owner admin member} && ![Admitted $e]} {
        Fail registration-required -text "This room is for its members only."
    }
    # The nick another holds (folded): conflict.
    set holder [RGet $k [list nicks [Fold $got]]]
    if {$holder ne "" && $holder ne $mid} { Fail conflict -text "That nick is taken in this room." }
    # The occupants the backend shows, once per room.
    if {![RGet $k loaded 0]} {
        RSet $k loaded 1
        set r [Call $H occupants $room $viewer]
        if {[dict get $r ok]} {
            foreach m [dict get $r value] {
                set m2 [Getd $m mid]
                if {$m2 eq "" || $m2 eq $mid || [Getd $m nick] eq ""} continue
                if {[RGet $k [list occ $m2]] ne ""} continue
                if {[Getd $m affiliation] eq "outcast" || ![NickOk $room [Getd $m nick]]} continue
                set f [Fold [Getd $m nick]]
                if {[RGet $k [list nicks $f]] ne ""} continue
                RSet $k [list occ $m2] [Entry $m $info 1]
                RSet $k [list nicks $f] $m2
            }
            Evict $H $k 0
        } else {
            Log $H info "occupants of $room: [dict get $r condition] [dict get $r text]"
        }
        # an occupant the backend shows may hold the nick
        set holder [RGet $k [list nicks [Fold $got]]]
        if {$holder ne "" && $holder ne $mid} { Fail conflict -text "That nick is taken in this room." }
    }
    set resync [expr {[RGet $k [list sessions $from]] ne ""}]
    set old [RGet $k [list occ $mid]]
    set fresh [expr {$old eq "" || [Getd $old virtual 0]}]
    if {$old ne ""} {
        # keep what the room knew (show, status), take the backend's rights
        foreach f {show status} { dict set e $f [Getd $old $f] }
    }
    dict set e show [xsearch $node show -get body]
    dict set e status [xsearch $node status -get body]
    RSet $k [list occ $mid] $e
    RSet $k [list nicks [Fold $got]] $mid
    set alone [expr {[string is true -strict [Getd $a alone 0]] ? 1 : 0}]
    SessionSet $k $from [dict create mid $mid nick $got alone $alone]
    # XEP-0463: the lists' version first when asked.
    set mav ""
    set mx [lindex [xsearch $x mav -ns $NS_MAV] 0]
    if {$mx ne ""} { set mav [Mav $H $k $from [Attr $mx since]] }
    # The occupants (to one let in alone none), then the newcomer to the
    # others, then its own.
    dict for {m oe} [RGet $k occ] {
        if {$m eq $mid || $alone} continue
        Send $H [OccPresence $H $k $m $from]
    }
    if {$fresh} {
        foreach to [Sessions $k] {
            if {$to eq $from || ![SeesOcc $k $to $mid]} continue
            Send $H [OccPresence $H $k $mid $to]
        }
    }
    set codes {110}
    if {$created} { lappend codes 201 }
    if {[Getd $info anonymity semi] eq "non"} { lappend codes 100 }
    if {$got ne $nick} { lappend codes 210 }
    Send $H [OccPresence $H $k $mid $from -codes $codes -id [Attr $node id] -mav $mav]
    Log $H debug "$from joined $room as $got"
    History $H $k $from [lindex [xsearch $x history] 0] $info
    Subject $H $k $from $info
    # the session is in and has its burst: the backend hears it (not waited for)
    Tell $H joined $room $from $mid
}

# The history asked for on join (XEP-0045 7.2.14), from the archive, then
# nothing more: the subject follows.
proc ::tacky::xmpp::mucservice::History {H k to h info} {
    variable NS_DELAY
    set n [Opt $H -history-default]
    set start ""
    if {$h ne ""} {
        set ms [Attr $h maxstanzas]
        set secs [tacky::xmpp::uint [Attr $h seconds]]
        set since [Attr $h since]
        set chars [Attr $h maxchars]
        if {$chars eq "0"} { return }
        if {$secs ne ""} { set start [expr {max(0, [tacky::clock seconds] - $secs)}] }
        if {$since ne "" && ![catch {Seconds $since up} s] && $s ne ""} { set start $s }
        # seconds or since alone bound the history by time: up to the most
        # the room gives (XEP-0045 7.2.15), not the default count
        if {[tacky::xmpp::isint $ms]} {
            set n $ms
        } elseif {$start ne ""} {
            set n [Opt $H -history-max]
        }
    }
    set cap [Opt $H -history-max]
    if {[tacky::xmpp::isint [Getd $info maxhistory]]} { set cap [expr {min($cap, [dict get $info maxhistory])}] }
    set n [expr {min($n, $cap)}]
    if {$n <= 0} return
    set q [dict create max $n last 1]
    if {$start ne ""} { dict set q start $start }
    set r [Call $H history [RoomOf $k] [Bare $to] $q {*}[HistoryCx $H purpose join from $to]]
    if {![dict get $r ok]} {
        Log $H info "history of [RoomOf $k] on join: [dict get $r condition] [dict get $r text]"
        return
    }
    set sees [SeesJids $k $to]
    foreach m [Getd [dict get $r value] messages] {
        set s [Archived $H $k $m $to $sees]
        if {$s eq ""} continue
        dict lappend s children [j delay -ns $NS_DELAY -from [RoomOf $k] -stamp [Stamp [Getd $m stamp [tacky::clock seconds]]]]
        Send $H $s
    }
}

# Archived message M ({id stamp stanza}) as sent to TO: the stored stanza
# with `to`, the room's stanza-id (the archive id) and no delay of its own.
# SEES 0: TO is shown no real JIDs, so whatever the backend left of
# muc#user in it goes (its sender's JID, XEP-0313 5.1.2).
proc ::tacky::xmpp::mucservice::Archived {H k m to {sees 1}} {
    variable NS_SID
    variable NS_DELAY
    set s [Getd $m stanza]
    if {$s eq "" || [catch {dict get $s tag}]} { return "" }
    set room [RoomOf $k]
    set id [Getd $m id]
    set kids {}
    foreach c [Getd $s children] {
        if {[dict get $c tag] eq "stanza-id" && [dict get $c ns] eq $NS_SID} continue
        if {[dict get $c tag] eq "delay" && [dict get $c ns] eq $NS_DELAY} continue
        lappend kids $c
    }
    if {!$sees} { set kids [NoUser $kids] }
    if {$id ne ""} { lappend kids [j stanza-id -ns $NS_SID -by $room -id $id] }
    dict set s children $kids
    dict set s ns ""
    dict set s attrs to $to
    if {[Attr $s type] eq ""} { dict set s attrs type groupchat }
    return $s
}

# The subject, always, even empty (XEP-0045 7.2.15: a join is complete on it).
proc ::tacky::xmpp::mucservice::Subject {H k to info} {
    set room [RoomOf $k]
    set by [Getd $info subject_nick]
    set from [expr {$by ne "" ? "$room/$by" : $room}]
    set text [Getd $info subject]
    Send $H [j message -type groupchat -from $from -to $to -id [SubjectId $room] {
        if {$text eq ""} { j subject } else { j subject -body $text }
    }]
}

proc ::tacky::xmpp::mucservice::SubjectId {room} {
    return subject-[string range [binary encode hex [::tacky::crypto::digest sha-256 [encoding convertto utf-8 $room]]] 0 11]
}

# A joined session's presence with no nick change: its show and status,
# to everyone.
proc ::tacky::xmpp::mucservice::Update {H k from node} {
    set mid [MidOf $k $from]
    RSet $k [list occ $mid show] [xsearch $node show -get body]
    RSet $k [list occ $mid status] [xsearch $node status -get body]
    RSet $k [list occ $mid last] [tacky::clock milliseconds]
    Broadcast $H $k $mid
}

# Every session of VIEWER out of room K, nothing sent to it; the others
# see its occupant leave when it had no other session.
proc ::tacky::xmpp::mucservice::ForgetViewer {H k viewer} {
    set mids {}
    dict for {f s} [RGet $k sessions] {
        if {[Bare $f] ne $viewer} continue
        SessionUnset $k $f
        lappend mids [dict get $s mid]
    }
    foreach mid [lsort -unique $mids] { Gone $H $k $mid {} }
    Tidy $k
}

# Session FROM leaves (SAY: its own unavailable 110 first).
proc ::tacky::xmpp::mucservice::Leave {H k from say {status ""}} {
    set mid [MidOf $k $from]
    if {$mid eq ""} return
    if {$say} { Send $H [OccPresence $H $k $mid $from -type unavailable -codes {110}] }
    SessionUnset $k $from
    catch {Call $H left [RoomOf $k] $from $mid}
    Gone $H $k $mid {}
}

# A session gone without a word (a bounced stanza): XEP-0045's ghost.
proc ::tacky::xmpp::mucservice::Ghost {H k from} {
    set mid [MidOf $k $from]
    if {$mid eq ""} return
    Log $H debug "[RoomOf $k]: $from bounced a stanza, out of the room"
    SessionUnset $k $from
    catch {Call $H left [RoomOf $k] $from $mid}
    Gone $H $k $mid {333}
}

# MID's last session may have left: when none is left, its unavailable to
# the others and it is no occupant any more.
proc ::tacky::xmpp::mucservice::Gone {H k mid codes} {
    if {[llength [MidSessions $k $mid]]} return
    set e [RGet $k [list occ $mid]]
    if {$e eq ""} return
    Broadcast $H $k $mid -type unavailable -codes $codes -entry $e
    RUnset $k [list occ $mid]
    if {[RGet $k [list nicks [Fold [dict get $e nick]]]] eq $mid} { RUnset $k [list nicks [Fold [dict get $e nick]]] }
}

# Occupant MID removed (kicked 307, banned 301, removed 321/322, 333):
# its unavailable to every session, 110 on its own, and its sessions out.
proc ::tacky::xmpp::mucservice::Remove {H k mid codes args} {
    set e [RGet $k [list occ $mid]]
    if {$e eq ""} return
    set aff [Getd $args -affiliation]
    if {$aff ne ""} { dict set e affiliation $aff }
    Broadcast $H $k $mid -type unavailable -codes $codes -entry $e \
        -actor [Getd $args -actor] -reason [Getd $args -reason] -status [Getd $args -status]
    foreach f [MidSessions $k $mid] { SessionUnset $k $f }
    RUnset $k [list occ $mid]
    if {[RGet $k [list nicks [Fold [dict get $e nick]]]] eq $mid} { RUnset $k [list nicks [Fold [dict get $e nick]]] }
}

# A joined session asks for NEW as its nick (XEP-0045 7.6).
proc ::tacky::xmpp::mucservice::NickChange {H k from node new} {
    set room [RoomOf $k]
    if {![NickOk $room $new]} { Fail jid-malformed -text "That is not a nick." }
    set mid [MidOf $k $from]
    set holder [RGet $k [list nicks [Fold $new]]]
    if {$holder ne "" && $holder ne $mid} { Fail conflict -text "That nick is taken in this room." }
    set r [V $H set_nick $room $mid $new]
    set got [Getd $r nick $new]
    if {$got eq ""} { set got $new }
    if {![NickOk $room $got]} { Fail not-acceptable -text "That nick is not allowed here." }
    set holder [RGet $k [list nicks [Fold $got]]]
    if {$holder ne "" && $holder ne $mid} { Fail conflict -text "That nick is taken in this room." }
    Renamed $H $k $mid $got [if {$got ne $new} {string cat $from}] [Attr $node id]
}

# Occupant MID is NEW now: unavailable 303 under the old nick, then the
# presence under the new one, to every session (110 on its own; 210 on
# ASKER's, the session that asked for another).
proc ::tacky::xmpp::mucservice::Renamed {H k mid new {asker ""} {id ""}} {
    set e [RGet $k [list occ $mid]]
    if {$e eq ""} return
    set old [dict get $e nick]
    if {$old eq $new} return
    # a nick that is no resourcepart, or another's, is not taken
    set holder [RGet $k [list nicks [Fold $new]]]
    if {![NickOk [RoomOf $k] $new] || ($holder ne "" && $holder ne $mid)} {
        Log $H warn "[RoomOf $k]: $mid cannot be renamed to an invalid or taken nick"
        return
    }
    foreach to [Sessions $k] {
        if {![SeesOcc $k $to $mid]} continue
        set own [expr {[MidOf $k $to] eq $mid}]
        Send $H [OccPresence $H $k $mid $to -type unavailable -newnick $new \
            -codes [expr {$own ? {110 303} : {303}}]]
    }
    RUnset $k [list nicks [Fold $old]]
    RSet $k [list occ $mid nick] $new
    RSet $k [list nicks [Fold $new]] $mid
    foreach f [MidSessions $k $mid] { RSet $k [list sessions $f nick] $new }
    foreach to [Sessions $k] {
        if {![SeesOcc $k $to $mid]} continue
        set own [expr {[MidOf $k $to] eq $mid}]
        set c [expr {$own ? ($to eq $asker ? {110 210} : {110}) : {}}]
        Send $H [OccPresence $H $k $mid $to -codes $c -id [if {$own} {string cat $id}]]
    }
}

# A member the backend speaks for (MID, its member dict M or "") is an
# occupant with presence before its stanza: shown to every session when it
# was not. Returns 1 when it is an occupant now.
proc ::tacky::xmpp::mucservice::Ensure {H k mid {m ""}} {
    if {[RGet $k [list occ $mid]] ne ""} {
        RSet $k [list occ $mid last] [tacky::clock milliseconds]
        return 1
    }
    if {$m eq ""} {
        set r [Call $H member [RoomOf $k] [ViewerOf $k] mid $mid]
        if {![dict get $r ok] || [dict get $r value] eq ""} { return 0 }
        set m [dict get $r value]
    }
    if {[Getd $m affiliation] eq "outcast" || ![NickOk [RoomOf $k] [Getd $m nick]]} { return 0 }
    set nick [Getd $m nick]
    set holder [RGet $k [list nicks [Fold $nick]]]
    if {$holder ne "" && $holder ne $mid} { return 0 }
    set e [Entry $m [RGet $k info] 1]
    RSet $k [list occ $mid] $e
    RSet $k [list nicks [Fold $nick]] $mid
    Broadcast $H $k $mid
    Evict $H $k 1
    return 1
}

# Past -max-occupants occupants without a session (every one counts), the
# least recently active that are no moderator (the role the backend gave)
# and not protected (member dict `protected 1`) leave (unavailable, no
# status). SAY 0: the
# room has nobody to tell yet.
proc ::tacky::xmpp::mucservice::Evict {H k say} {
    set max [Opt $H -max-occupants]
    if {$max <= 0} return
    # Every occupant without a session counts; the ones that may go are the
    # non-moderators (as the backend gave their roles) it did not protect.
    set shown 0
    set rows {}
    dict for {mid e} [RGet $k occ] {
        if {![Getd $e virtual 0]} continue
        incr shown
        if {[dict get $e role] eq "moderator" || [Getd $e protected 0]} continue
        lappend rows [list $mid [dict get $e last]]
    }
    set over [expr {min($shown - $max, [llength $rows])}]
    if {$over <= 0} return
    foreach row [lrange [lsort -integer -index 1 $rows] 0 [expr {$over - 1}]] {
        set mid [lindex $row 0]
        set e [RGet $k [list occ $mid]]
        if {$say} { Broadcast $H $k $mid -type unavailable -entry $e }
        RUnset $k [list occ $mid]
        RUnset $k [list nicks [Fold [dict get $e nick]]]
    }
}

# -- XEP-0410 self-ping (beside the queue) --------------------------------------------

proc ::tacky::xmpp::mucservice::Ping {H req room} {
    set to [Attr $req to]
    set from [Full [Attr $req from]]
    set k [K $H $room [Bare $from]]
    set nick [jid resource $to]
    if {$nick eq ""} {
        tacky::xmpp::component reply $H $req
        return
    }
    set s [RGet $k [list sessions $from]]
    if {$s eq ""} {
        tacky::xmpp::component error $H $req not-acceptable -text "You are not in this room."
        return
    }
    if {[Fold $nick] eq [Fold [dict get $s nick]]} {
        tacky::xmpp::component reply $H $req
        return
    }
    # another occupant: the room does not forward (XEP-0410 3.2)
    tacky::xmpp::component error $H $req feature-not-implemented
}

# -- the notifies (the room's queue) -----------------------------------------------------

proc ::tacky::xmpp::mucservice::Notified {H room viewer event pos opts} {
    set k [K $H $room $viewer]
    switch -- $event {
        occupant_changed {
            lassign $pos mid info
            if {$info eq ""} {
                Remove $H $k $mid [Getd $opts -codes] -actor [Getd $opts -actor] -reason [Getd $opts -reason] \
                    -status [Getd $opts -status] -affiliation [Getd $opts -affiliation]
                Tidy $k
                return
            }
            if {[dict size [RGet $k sessions]] == 0} { Forget $k; return }
            set e [RGet $k [list occ $mid]]
            if {$e eq ""} {
                Ensure $H $k $mid $info
                return
            }
            if {[Getd $info nick] ne "" && [Getd $info nick] ne [dict get $e nick]} {
                Renamed $H $k $mid [dict get $info nick]
            }
            foreach f {jid affiliation role hats protected admitted self avatar_hash} {
                if {[dict exists $info $f]} { RSet $k [list occ $mid $f] [dict get $info $f] }
            }
            if {[dict exists $info sees_jids]} { RSet $k [list occ $mid seesjids] [SeesKey $info] }
            if {[dict exists $info item]} { RSet $k [list occ $mid item] [ItemNodes $info] }
            Broadcast $H $k $mid -codes [Getd $opts -codes]
        }
        affiliation_changed { AffiliationChanged $H $k {*}$pos $opts }
        config_changed { ConfigChanged $H $k [Getd $opts -codes {104}] }
        destroyed { Destroyed $H $k [Getd $opts -alternate] [Getd $opts -reason] }
        message { Relay $H $k {*}$pos $opts }
        nick_changed {
            lassign $pos mid nick
            if {[RGet $k [list occ $mid]] ne ""} { Renamed $H $k $mid $nick }
        }
        subject_changed { SubjectChanged $H $k [lindex $pos 0] [Getd $opts -nick] }
        retracted { Retracted $H $k [lindex $pos 0] $opts }
        posted { Posted $H $k [lindex $pos 0] $opts }
    }
}
