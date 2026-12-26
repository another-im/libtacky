if 0 {
    tacky_muc_peoplelist - the people of a room, as a host lists them: the room
    module's part `peoplelist`.

    `people` joins who is here with who is not, one person once: by real
    JID, else by the occupant id the room vouches for, else by nick. Their
    order is the group's, then the name's. `person` is one of them.
    <PeopleChanged> says once a burst that the answer would be another.

    The face, beside people and person:
      AddPersonField NAME CMD     a field another module knows
      WithPersonFields ROOM REAL PERSON
      PeopleChanged ROOM
}

tacky::type tacky_muc_peoplelist {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # People (`people`): name -> the command of a field added to every
    # person (AddPersonField); roomJid -> the `after` of a <PeopleChanged>
    # still to go out.
    variable PersonFields {}
    variable PeopleDue -array {}
    typevariable GroupRank {moderator 0 participant 1 visitor 2 other 3 absent 4}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    destructor {
        foreach r [array names PeopleDue] { tacky::clock after cancel $PeopleDue($r) }
    }

    method AddPersonField {name cmd} {
        dict set PersonFields $name $cmd
    }

    # What `people` answers for $room may have changed: said once, when the
    # burst that changed it is over (a join is a presence per occupant). A
    # hidden room's people are no one's business.
    method PeopleChanged {roomJid} {
        set roomJid [jid norm $roomJid]
        if {[$muc MarkedHidden $roomJid] || [info exists PeopleDue($roomJid)]} return
        set PeopleDue($roomJid) [tacky::clock after idle [mymethod EmitPeopleChanged $roomJid]]
    }

    method EmitPeopleChanged {roomJid} {
        unset -nocomplain PeopleDue($roomJid)
        $client emit muc <PeopleChanged> -jid $roomJid
    }

    # What we may do about the room itself, as OccupantCaps is about one
    # occupant.
    method RoomCaps {roomJid} {
        dict create \
            request_voice [expr {[$muc MyOccupantField $roomJid role] eq "visitor"}] \
            destroy [expr {[$muc MyOccupantField $roomJid affiliation] eq "owner"}]
    }

    # people -jid $room ?-senders 1? -> {list L groups {group count ...}
    # me RoomCaps people {person ...}}. A person is an occupant as
    # `occupants` gives it (caps and all) with key, jid (the bare real JID,
    # "" where the room shows none), occupant (room/nick, "" for the
    # absent), present, self and group, plus each AddPersonField; `also`
    # where the same person is here under other nicks too (another device:
    # one real JID, or one occupant id the room vouches for), merged into
    # the first of them. `key` is the real JID, else occ:$id (an occupant
    # id the room vouches for), else nick:$nick.
    #
    # The absent follow, each once: a private room's members (MemberList),
    # then the roster of the absent (AbsentOf: affiliation lists,
    # subscribers, members seen leaving), and the archive's recent
    # senders where -senders asks or no list could be read. Someone who
    # just left is listed as present for LeaveGraceMs (NoteLeave), and the
    # occupants of a room the stream took from us for StaleMs or until we
    # are back in (Snapshot), so a flap or a reconnect moves no one.
    tackymethod people {args} {
        set roomJid [jid norm [dict get $args -jid]]
        set none [dict create list none groups {} \
            me [dict create request_voice 0 destroy 0] people {}]
        if {[$muc MarkedHidden $roomJid]} { return $none }
        set inRoom [expr {[$muc IsKnown $roomJid] || [$muc Follows $roomJid]}]
        if {[$muc SeesRealJids $roomJid] eq "0"} { $muc AbsentHideJids $roomJid }
        $muc AbsentExpire $roomJid
        set roster [$muc AbsentOf $roomJid]
        set snap [$muc SnapshotOf $roomJid]
        if {!$inRoom && ![dict size $roster] && ![dict size $snap]} { return $none }
        if {$inRoom} { $muc PeopleFetchSoon $roomJid }
        set senders [expr {[dict exists $args -senders]
            && [string is true -strict [dict get $args -senders]]}]
        lassign [$muc Myself $roomJid] myJid myNick myOcc

        # Who is here: the live occupants, those leaving in their grace and
        # a lost stay's, by nick, the live ones first.
        set occs [$muc OccupantsOf $roomJid]
        dict for {nick occ} [$muc LeavesOf $roomJid] {
            if {![dict exists $occs $nick]} { dict set occs $nick $occ }
        }
        dict for {nick occ} $snap {
            if {![dict exists $occs $nick]} { dict set occs $nick $occ }
        }
        set trusts [$muc TrustsOccupantId $roomJid]
        set present {}
        dict for {nick occ} $occs {
            lappend present [$self PresentPerson $roomJid $nick $occ ""]
        }
        set present [SortPeople $present]
        # A subscriber known by nick alone under the nick of someone here
        # is that one (AbsentLink): linked by their occupant id, they stay
        # one person after a nick change.
        if {$trusts && [$muc AbsentLinkAll $roomJid $present]} {
            set roster [$muc AbsentOf $roomJid]
        }
        # One person once: by real JID, else by the occupant id the room
        # vouches for; our own row is the one kept of ours.
        set primary [dict create]
        foreach p $present {
            set id [$muc PersonIdentity $p $trusts]
            if {$id eq ""} continue
            if {![dict exists $primary $id] || [dict get $p self]} {
                dict set primary $id [dict get $p nick]
            }
        }
        set people {}
        set also [dict create]
        # Who is here, as sets (key -> 1): jid, occupant id, nick, and the
        # nick of one whose JID the room hides.
        set here [dict create jid {} occ {} nick {} hidden {}]
        foreach p $present {
            set id [$muc PersonIdentity $p $trusts]
            dict set here nick [dict get $p nick] 1
            if {[dict get $p jid] ne ""} {
                dict set here jid [dict get $p jid] 1
            } else {
                dict set here hidden [dict get $p nick] 1
            }
            if {$trusts && [dict getdef $p occupant_id ""] ne ""} {
                dict set here occ [dict get $p occupant_id] 1
            }
            if {$id ne "" && [dict get $primary $id] ne [dict get $p nick]} {
                dict lappend also [dict get $primary $id] [dict get $p nick]
                continue
            }
            lappend people $p
        }
        set people [lmap p $people {
            set nick [dict get $p nick]
            set real [dict get $p jid]
            set occId [if {$trusts} {dict getdef $p occupant_id ""}]
            dict set p key [if {$real ne ""} {string cat $real} elseif {$occId ne ""} {
                string cat "occ:$occId"
            } else {
                string cat "nick:$nick"
            }]
            if {[dict exists $also $nick]} { dict set p also [dict get $also $nick] }
            set p
        }]

        # Who is not.
        set absent {}
        set m [$muc MemberList $roomJid]
        set taken [dict create]
        set candidates {}
        foreach real [lsort [dict keys [dict get $m members]]] {
            set e [dict create jid $real nick "" occupant_id "" \
                affiliation [dict get $m members $real] subscribed 0 hats {}]
            set k [$muc AbsentKey $roster $real "" ""]
            if {$k ne ""} {
                set r [dict get $roster $k]
                dict set e nick [dict get $r nick]
                dict set e occupant_id [dict get $r occupant_id]
                dict set e subscribed [dict get $r subscribed]
                dict set e hats [dict get $r hats]
                dict set e left [dict getdef $r left 0]
            }
            lappend candidates $e
        }
        dict for {k e} $roster { lappend candidates $e }
        if {$senders || ![$muc ListsKnown $roomJid $roster $m]} {
            lappend candidates {*}[$muc RecentSenders $roomJid]
        }
        foreach e $candidates {
            set real [dict get $e jid]
            set occId [if {$trusts} {dict get $e occupant_id}]
            set nick [dict get $e nick]
            if {$real eq $roomJid} continue
            # Ourselves, someone here, someone listed already.
            if {($real ne "" && $real eq $myJid)
                    || ($occId ne "" && $occId eq $myOcc)
                    || ($real eq "" && $occId eq "" && $nick ne "" && $nick eq $myNick)} continue
            # One with a real JID under the nick of someone here whose JID
            # the room hides is that one.
            if {($real ne "" && [dict exists $here jid $real])
                    || ($occId ne "" && [dict exists $here occ $occId])
                    || ($real eq "" && $nick ne "" && [dict exists $here nick $nick])
                    || ($real ne "" && $nick ne "" && [dict exists $here hidden $nick])} continue
            set ids {}
            if {$real ne ""} { lappend ids j:$real }
            if {$occId ne ""} { lappend ids o:$occId }
            if {$real eq "" && $nick ne ""} { lappend ids n:$nick }
            set dup 0
            foreach id $ids { if {[dict exists $taken $id]} { set dup 1 } }
            if {$dup || ![llength $ids]} continue
            foreach id $ids { dict set taken $id 1 }
            # A nick-only sender is someone with that nick nowhere else.
            if {$real ne "" && $nick ne ""} { dict set taken n:$nick 1 }
            if {$occId ne "" && $nick ne ""} { dict set taken n:$nick 1 }
            dict set e occupant_id $occId
            lappend absent [$muc AbsentFrom $roomJid $e]
        }
        lappend people {*}[SortAbsent $absent]
        set groups [dict create]
        foreach p $people { dict incr groups [dict get $p group] }
        dict create list [dict get $m list] groups $groups \
            me [$self RoomCaps $roomJid] people $people
    }

    # One occupant of $roomJid as `people` lists them, under $key.
    method PresentPerson {roomJid nick occ key} {
        set real [$muc OccupantRealJid $occ]
        set myNick [$muc OurNickIn $roomJid]
        set p [$muc WithCaps $roomJid $occ]
        dict set p key $key
        dict set p jid $real
        dict set p occupant $roomJid/$nick
        dict set p present 1
        dict set p self [expr {$nick eq $myNick}]
        set role [dict get $occ role]
        dict set p group [expr {$role in {moderator participant visitor} ? $role : "other"}]
        return [$self WithPersonFields $roomJid $real $p]
    }

    # Someone not in $roomJid: a member by real JID $real ("" if unknown),
    # or whoever last wrote as $nick ("" for a member `people` lists). The
    # affiliation is the member list's where it has them, none else.
    method AbsentPerson {roomJid real nick} {
        set members [dict get [$muc MemberList $roomJid] members]
        set affil [if {$real ne "" && [dict exists $members $real]} {
            dict get $members $real
        } else {
            string cat none
        }]
        set e [dict create jid $real affiliation $affil]
        set roster [$muc AbsentOf $roomJid]
        set k [$muc AbsentKey $roster $real "" $nick]
        if {$k ne ""} { set e [dict merge [dict get $roster $k] $e] }
        set p [dict create nick $nick jid $real role none affiliation $affil \
            show "" status "" occupant_id "" caps [$muc AbsentCaps $roomJid $e] \
            key [if {$real ne ""} {string cat $real} else {string cat "nick:$nick"}] \
            occupant "" present 0 self 0 group absent]
        if {[dict getdef $e left 0] > 0} { dict set p left [dict get $e left] }
        dict set p name [$muc AbsentName $real $nick]
        return [$self WithPersonFields $roomJid $real $p]
    }

    # person -jid $room -occupant $room/$nick ?-occupant_id $id?
    #   -> a person as `people` has them.
    # Who sent a message, from its from_jid and occupant_id: the occupant
    # under that nick while the id (where both have one) still agrees,
    # else whoever is here under that id or the real JID it was vouched
    # for, else an absent person -- with the real JID the room once vouched
    # the id for, if any, and the nick they wrote under. A room we are not
    # in (yet), or a hidden one, has no one here, so its senders are all
    # absent, known by what is on file.
    tackymethod person {args} {
        set roomJid [jid norm [dict get $args -jid]]
        set occupant [dict get $args -occupant]
        set slash [string first / $occupant]
        set nick [if {$slash >= 0} {string range $occupant $slash+1 end}]
        set occId [if {[dict exists $args -occupant_id]} {dict get $args -occupant_id}]
        set occs [expr {[$muc MarkedHidden $roomJid] ? {} : [$muc OccupantsOf $roomJid]}]
        # An id only the sender vouched for matches nobody here (Shown).
        set liveId [if {[$muc TrustsOccupantId $roomJid]} {string cat $occId} else {string cat ""}]
        if {$nick ne "" && [dict exists $occs $nick]} {
            set occ [dict get $occs $nick]
            set theirs [dict get $occ occupant_id]
            if {$liveId eq "" || $theirs eq "" || $theirs eq $liveId} {
                return [$self PersonOf $roomJid $nick $occ]
            }
        }
        set real [$muc OccupantJid $roomJid $occId]
        dict for {n occ} $occs {
            if {($liveId ne "" && [dict get $occ occupant_id] eq $liveId)
                    || ($real ne "" && [$muc OccupantRealJid $occ] eq $real)} {
                return [$self PersonOf $roomJid $n $occ]
            }
        }
        return [$self AbsentPerson $roomJid $real $nick]
    }

    method PersonOf {roomJid nick occ} {
        set real [$muc OccupantRealJid $occ]
        return [$self PresentPerson $roomJid $nick $occ \
            [if {$real ne ""} {string cat $real} else {string cat "nick:$nick"}]]
    }

    # The present by group (GroupRank), then nick without case, then
    # nick. Sorted in C: each person carries its keys and lsort's stable
    # passes go from the last key to the first (a comparison through a
    # method call cost a room of thousands its `people` in comparisons).
    proc SortPeople {present} {
        set rows [lmap p $present {
            list [dict get $GroupRank [dict get $p group]] [dict get $p nick] $p
        }]
        set rows [lsort -index 1 $rows]
        set rows [lsort -index 1 -nocase $rows]
        lmap r [lsort -index 0 -integer $rows] { lindex $r 2 }
    }

    method WithPersonFields {roomJid real p} {
        dict for {name cmd} $PersonFields {
            if {[catch {{*}$cmd $roomJid $real} v]} {
                jlog warn "muc people: $name of $real in $roomJid: $v"
                set v ""
            }
            dict set p $name $v
        }
        return $p
    }

    # The absent by name: their `name`, else JID, without case; then JID
    # and nick. Sorted in C as SortPeople is.
    proc SortAbsent {absent} {
        set rows [lmap a $absent {
            set nick [dict get $a nick]
            set real [dict get $a jid]
            set name [dict getdef $a name $nick]
            list [if {$name ne ""} {string cat $name} else {string cat $real}] $real $nick $a
        }]
        set rows [lsort -index 2 $rows]
        set rows [lsort -index 1 $rows]
        lmap r [lsort -index 0 -nocase $rows] { lindex $r 3 }
    }
}

namespace eval ::tacky_muc_peoplelist { namespace path [list ::tacky_muc {*}[namespace path]] }
