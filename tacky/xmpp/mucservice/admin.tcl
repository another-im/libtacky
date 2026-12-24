# admin.tcl - part of tacky::xmpp::mucservice (mucservice.tcl): the
# administration of a room. muc#admin lists and changes (XEP-0045 8-10)
# with the hierarchy the XEP sets checked before the backend is asked,
# muc#owner's configuration form and destroy, the status messages of a
# configuration change (104, 172, 173), XEP-0463's list version, XEP-0486's
# room vCard, and the affiliation/config/destroy notifies.

namespace eval ::tacky::xmpp::mucservice {}

# The standing of REQ's sender in room K: {mid nick affiliation role joined}.
proc ::tacky::xmpp::mucservice::Standing {H k from} {
    set s [RGet $k [list sessions $from]]
    if {$s ne ""} {
        set mid [dict get $s mid]
        set e [RGet $k [list occ $mid]]
        return [dict create mid $mid nick [dict get $e nick] affiliation [dict get $e affiliation] \
            role [dict get $e role] admitted [Admitted $e] seesjids [Getd $e seesjids] joined 1]
    }
    set m [Call $H member [RoomOf $k] [Bare $from] jid [Bare $from]]
    if {![dict get $m ok] || [dict get $m value] eq ""} {
        return [dict create mid [Bare $from] nick "" affiliation none role none admitted 0 seesjids "" joined 0]
    }
    set v [dict get $m value]
    set aff [Getd $v affiliation none]
    if {$aff eq ""} { set aff none }
    dict create mid [Getd $v mid [Bare $from]] nick [Getd $v nick] affiliation $aff \
        role [expr {$aff in {owner admin} ? "moderator" : "none"}] admitted [Admitted $v] \
        seesjids [SeesKey $v] joined 0
}

# -- muc#admin ------------------------------------------------------------------------

proc ::tacky::xmpp::mucservice::AdminGet {H req room} {
    Spawn [list ::tacky::xmpp::mucservice::AdminGetting $H $req $room]
}

proc ::tacky::xmpp::mucservice::AdminGetting {H req room} {
    variable NS_ADMIN
    IqGuard $H $req {
        set from [Full [Attr $req from]]
        set viewer [Bare $from]
        CheckHold $H $viewer
        if {[jid resource [Attr $req to]] ne ""} { Fail bad-request -text "Ask the room." }
        set k [K $H $room $viewer]
        set info [V $H room $room $viewer {*}[Cx $H purpose admin from $from]]
        set me [Standing $H $k $from]
        set item [lindex [xsearch $req query -ns $NS_ADMIN item] 0]
        set aff [Attr $item affiliation]
        set role [Attr $item role]
        set items {}
        set extra {}
        if {$aff ne ""} {
            if {$aff ni {owner admin member outcast}} { Fail bad-request -text "No such affiliation." }
            set mine [dict get $me affiliation]
            set may [expr {[Judge $H] || $mine in {owner admin}
                || ($aff eq "member" && $mine eq "member" && [Getd $info membersonly 0])}]
            if {!$may} { Fail forbidden -text "Only the room's admins see that list." }
            lassign [AffAnswer [V $H affiliations $room $viewer {*}[Cx $H purpose admin from $from affiliation $aff]]] list extra
            foreach a $list {
                if {[Getd $a affiliation] ne $aff} continue
                set it [list -affiliation $aff -jid [Getd $a jid]]
                if {[Getd $a nick] ne ""} { lappend it -nick [Getd $a nick] }
                lappend items [list $it [Getd $a reason]]
            }
        } elseif {$role ne ""} {
            if {$role ni {moderator participant visitor}} { Fail bad-request -text "No such role." }
            if {![Judge $H] && [dict get $me role] ne "moderator"} { Fail forbidden -text "Only moderators see that list." }
            # the backend judging: still nobody's from outside the room
            if {[Judge $H] && ![dict get $me joined] && [dict get $me affiliation] in {none outcast}} {
                Fail forbidden -text "Only the room's occupants see that list."
            }
            dict for {mid e} [RGet $k occ] {
                if {[dict get $e role] ne $role} continue
                set it [list -role $role -affiliation [dict get $e affiliation] -nick [dict get $e nick]]
                set j [Getd $e jid]
                if {$j eq ""} {
                    set j [lindex [MidSessions $k $mid] 0]
                }
                # a real JID only to whom presence would show it
                if {$j ne "" && [SeesJid $k $from $mid]} { lappend it -jid $j }
                lappend items [list $it ""]
            }
        } else {
            Fail bad-request -text "Ask for an affiliation or a role."
        }
        tacky::xmpp::component reply $H $req [j query -ns $NS_ADMIN {
            foreach it $items {
                lassign $it attrs reason
                j item {*}$attrs { if {$reason ne ""} { j reason -body $reason } }
            }
            # the backend's own children (a list that says it is partial)
            foreach n $extra { j #as-is $n }
        }]
    }
}

proc ::tacky::xmpp::mucservice::AdminSet {H req room} {
    set viewer [Bare [Attr $req from]]
    Enqueue [K $H $room $viewer] [list ::tacky::xmpp::mucservice::AdminSetting $H $req $room $viewer]
}

# XEP-0045 8-10: every item checked first (the hierarchy), then each asked
# of the backend in order; the first refusal answers the iq.
proc ::tacky::xmpp::mucservice::AdminSetting {H req room viewer} {
    variable NS_ADMIN
    set k [K $H $room $viewer]
    IqGuard $H $req {
        CheckHold $H $viewer
        if {[jid resource [Attr $req to]] ne ""} { Fail bad-request -text "Ask the room." }
        set from [Full [Attr $req from]]
        Unfinished $H $k $from admin
        set info [Info $H $k $viewer admin $from]
        set me [Standing $H $k $from]
        set mine [dict get $me affiliation]
        set acts {}
        set items [xsearch $req query -ns $NS_ADMIN item]
        if {![llength $items]} { Fail bad-request -text "No item." }
        variable ADMIN_ITEMS_MAX
        if {[llength $items] > $ADMIN_ITEMS_MAX} {
            Fail policy-violation -text "At most $ADMIN_ITEMS_MAX changes at once."
        }
        foreach item $items {
            set nick [Attr $item nick]
            set jid [Attr $item jid]
            set role [Attr $item role]
            set aff [Attr $item affiliation]
            set reason [xsearch $item reason -get body]
            if {$role ne "" && $aff eq ""} {
                if {$role ni {none visitor participant moderator}} { Fail bad-request -text "No such role." }
                # the occupant by its nick, else by its JID (as affiliation
                # items are), else (the backend judging) the member by JID
                set target ""
                if {$nick ne ""} {
                    set target [RGet $k [list nicks [Fold $nick]]]
                } elseif {$jid ne ""} {
                    set target [OccupantOf $k $jid]
                    if {$target eq "" && [Judge $H] && [Bare $jid] ne ""} {
                        set t [Call $H member $room $viewer jid [Bare $jid]]
                        if {[dict get $t ok] && [dict get $t value] ne ""} { set target [Getd [dict get $t value] mid] }
                    }
                }
                if {$target eq ""} { Fail item-not-found -text "No such occupant." }
                set te [RGet $k [list occ $target]]
                if {![Judge $H]} {
                    if {[dict get $me role] ne "moderator"} { Fail forbidden -text "Only moderators change roles." }
                    set taff [dict get $te affiliation]
                    if {$role eq "moderator" || [dict get $te role] eq "moderator" && $role ne "none"} {
                        if {$mine ni {owner admin}} { Fail forbidden -text "Only admins grant or revoke moderation." }
                    }
                    if {$taff in {owner admin} && [AffRank $mine] <= [AffRank $taff]} {
                        Fail not-allowed -text "An admin's or owner's role is theirs."
                    }
                }
                lappend acts [list role $target $role $reason]
            } elseif {$aff ne ""} {
                if {$aff ni {owner admin member none outcast}} { Fail bad-request -text "No such affiliation." }
                if {$jid eq "" && $nick ne ""} {
                    set target [RGet $k [list nicks [Fold $nick]]]
                    if {$target eq ""} { Fail item-not-found -text "No such occupant." }
                    set jid [RGet $k [list occ $target jid]]
                    if {$jid eq ""} { set jid $target }
                }
                set bare [Bare $jid]
                if {$bare eq ""} { Fail bad-request -text "Name the JID." }
                if {![Judge $H]} {
                    if {$mine ni {owner admin}} { Fail forbidden -text "Only admins change affiliations." }
                    # nobody bans themselves (XEP-0045 9.1)
                    if {$aff eq "outcast" && $bare eq [Bare $from]} { Fail conflict -text "You cannot ban yourself." }
                    set t [Call $H member $room $viewer jid $bare]
                    set taff none
                    if {[dict get $t ok] && [dict get $t value] ne ""} { set taff [Getd [dict get $t value] affiliation none] }
                    if {$mine ne "owner" && ($aff in {owner admin} || $taff in {owner admin})} {
                        Fail not-allowed -text "Only an owner changes an admin or an owner."
                    }
                }
                lappend acts [list affiliation $bare $aff $reason]
            } else {
                Fail bad-request -text "An item names a role or an affiliation."
            }
        }
        if {![Judge $H]} { KeepAnOwner $H $room $viewer $from $acts }
        foreach a $acts {
            lassign $a what target value reason
            if {$what eq "role"} {
                V $H set_role $room [dict get $me mid] $target $value $reason
                RoleSet $H $k $target $value [dict get $me nick] $reason
            } else {
                set v [V $H set_affiliation $room [dict get $me mid] $target $value $reason]
                # the backend may word the removal ({status TEXT}: a ban's end)
                AffiliationChanged $H $k $target $value [dict create -actor [dict get $me nick] -reason $reason \
                    -status [AnswerKey $v status]]
            }
        }
        tacky::xmpp::component reply $H $req
    }
    Tidy $k
}

# Fails conflict when the affiliation changes ACTS would leave the room
# with no owner (XEP-0045 10.6: the last owner cannot give ownership up).
proc ::tacky::xmpp::mucservice::KeepAnOwner {H room viewer from acts} {
    set changes [dict create]
    foreach a $acts {
        lassign $a what target value
        if {$what eq "affiliation"} { dict set changes $target $value }
    }
    if {![llength [dict values $changes]] || "owner" in [dict values $changes]} return
    set owners {}
    lassign [AffAnswer [V $H affiliations $room $viewer {*}[Cx $H purpose admin from $from affiliation owner]]] list
    foreach a $list {
        if {[Getd $a affiliation] eq "owner" && [Bare [Getd $a jid]] ne ""} { lappend owners [Bare [Getd $a jid]] }
    }
    if {![llength $owners]} return
    foreach o $owners {
        if {![dict exists $changes $o]} return
    }
    Fail conflict -text "The room needs an owner: make another owner first."
}

# {list extra} of an affiliations answer: the list as it is, or
# {items LIST extra NODES} with the nodes the muc#admin result carries.
proc ::tacky::xmpp::mucservice::AffAnswer {v} {
    if {[llength $v] % 2 == 0 && [lindex $v 0] eq "items" && ![catch {dict get $v items} items]} {
        set extra [expr {[dict exists $v extra] ? [dict get $v extra] : {}}]
        set extra [lmap n $extra { expr {[catch {dict get $n tag}] ? [continue] : $n} }]
        return [list $items $extra]
    }
    list $v {}
}

# KEY of a backend's answer V when V is a dict, else "".
proc ::tacky::xmpp::mucservice::AnswerKey {v key} {
    if {[catch {dict exists $v $key} has] || !$has} { return "" }
    dict get $v $key
}

# Occupant MID's role is ROLE now: none is a kick (307).
proc ::tacky::xmpp::mucservice::RoleSet {H k mid role actor reason} {
    if {[RGet $k [list occ $mid]] eq ""} return
    if {$role eq "none"} {
        Remove $H $k $mid {307} -actor $actor -reason $reason
        return
    }
    RSet $k [list occ $mid role] $role
    Broadcast $H $k $mid -actor $actor -reason $reason
}

# The occupant JID (a bare JID) names, "" for none.
proc ::tacky::xmpp::mucservice::OccupantOf {k jid} {
    set bare [Bare $jid]
    if {[RGet $k [list occ $bare]] ne ""} { return $bare }
    dict for {mid e} [RGet $k occ] {
        if {[Getd $e jid] ne "" && [Bare [dict get $e jid]] eq $bare} { return $mid }
    }
    dict for {f s} [RGet $k sessions] {
        if {[Bare $f] eq $bare} { return [dict get $s mid] }
    }
    return ""
}

# JID's affiliation is AFF now: banned (301), removed from a members-only
# room (321), else its presence again with the new standing.
proc ::tacky::xmpp::mucservice::AffiliationChanged {H k jid aff opts} {
    set mid [OccupantOf $k $jid]
    if {$mid eq ""} return
    set actor [Getd $opts -actor]
    set reason [Getd $opts -reason]
    set status [Getd $opts -status]
    set info [RGet $k info]
    if {$aff eq "outcast"} {
        Remove $H $k $mid {301} -affiliation outcast -actor $actor -reason $reason -status $status
        return
    }
    if {$aff eq "none" && [Getd $info membersonly 0]} {
        Remove $H $k $mid {321} -affiliation none -actor $actor -reason $reason -status $status
        return
    }
    set r [Call $H member [RoomOf $k] [ViewerOf $k] mid $mid]
    set role [DefaultRole $aff $info]
    if {[dict get $r ok] && [dict get $r value] ne "" && [Getd [dict get $r value] role] ne ""} {
        set role [dict get [dict get $r value] role]
    }
    # who sees real JIDs follows the new standing, and so do the backend's
    # nodes in the item (a guest's mark, once it is a member)
    set sees ""
    if {[dict get $r ok] && [dict get $r value] ne ""} {
        set sees [SeesKey [dict get $r value]]
        RSet $k [list occ $mid item] [ItemNodes [dict get $r value]]
    }
    RSet $k [list occ $mid seesjids] $sees
    RSet $k [list occ $mid affiliation] $aff
    RSet $k [list occ $mid role] $role
    Broadcast $H $k $mid -actor $actor -reason $reason
}

# -- XEP-0463 ---------------------------------------------------------------------------

# The version of the owner, admin and member lists (SHA-256 over the sorted
# "jid NUL affiliation" lines, 16 hex digits); when SINCE is another, the
# lists to TO first. Returns the version, "" when TO may not read the lists
# (they are real JIDs): only an owner or an admin may (the backend's
# affiliations answer under -judge backend), and none the backend said
# sees no JIDs.
proc ::tacky::xmpp::mucservice::Mav {H k to since} {
    variable NS_USER
    variable NS_MAV
    set e [RGet $k [list occ [MidOf $k $to]]]
    if {[Getd $e seesjids] eq "0"} { return "" }
    if {![Judge $H] && [Getd $e affiliation] ni {owner admin}} { return "" }
    set r [Call $H affiliations [RoomOf $k] [Bare $to] {*}[Cx $H purpose mav from $to affiliation ""]]
    set list {}
    if {[dict get $r ok]} {
        foreach a [lindex [AffAnswer [dict get $r value]] 0] {
            if {[Getd $a affiliation] in {owner admin member}} {
                lappend list [list [Bare [Getd $a jid]] [Getd $a affiliation]]
            }
        }
    }
    set list [lsort -index 0 $list]
    set s ""
    foreach p $list { append s [lindex $p 0] \0 [lindex $p 1] \n }
    set v [string range [binary encode hex [::tacky::crypto::digest sha-256 [encoding convertto utf-8 $s]]] 0 15]
    if {$since ne $v} {
        Send $H [j message -from [RoomOf $k] -to $to {
            j x -ns $NS_USER {
                j mav -ns $NS_MAV -until $v
                foreach p $list { j item -jid [lindex $p 0] -affiliation [lindex $p 1] }
            }
        }]
    }
    return $v
}

# -- muc#owner ----------------------------------------------------------------------------

# The settings (field variables) that the asker of standing ME may change in
# a room whose info, as the backend gave it to that asker, is INFO: under
# -judge backend its `configurable` when it names them, else * (all of the
# form) for an owner and none for anybody else.
proc ::tacky::xmpp::mucservice::Configurable {H info me} {
    if {[Judge $H] && [dict exists $info configurable]} { return [dict get $info configurable] }
    if {[dict get $me affiliation] eq "owner"} { return * }
}

# The configuration form of a room whose info is INFO, with the settings
# VARS (* for all).
proc ::tacky::xmpp::mucservice::ConfigForm {info {vars *}} {
    set b {{v} { expr {[string is true -strict $v] ? 1 : 0} }}
    set fields [list \
        [dict create var FORM_TYPE type hidden value [list http://jabber.org/protocol/muc#roomconfig]] \
        [dict create var muc#roomconfig_roomname type text-single label "Name" value [list [Getd $info name]]] \
        [dict create var muc#roomconfig_roomdesc type text-multi label "Description" value [list [Getd $info description]]] \
        [dict create var muc#roomconfig_lang type text-single label "Language" value [list [Getd $info lang]]] \
        [dict create var muc#roomconfig_persistentroom type boolean label "Persistent" value 1] \
        [dict create var muc#roomconfig_publicroom type boolean label "Listed" value [apply $b [Getd $info public 1]]] \
        [dict create var muc#roomconfig_membersonly type boolean label "Members only" value [apply $b [Getd $info membersonly 0]]] \
        [dict create var muc#roomconfig_moderatedroom type boolean label "Moderated" value [apply $b [Getd $info moderated 0]]] \
        [dict create var muc#roomconfig_changesubject type boolean label "Occupants may change the subject" \
            value [apply $b [Getd $info changesubject 0]]] \
        [dict create var muc#roomconfig_allowinvites type boolean label "Occupants may invite" \
            value [apply $b [Getd $info allowinvites 0]]] \
        [dict create var muc#roomconfig_whois type list-single label "Who sees real JIDs" \
            value [list [expr {[Getd $info anonymity semi] eq "non" ? "anyone" : "moderators"}]] \
            options {{label Moderators value moderators} {label Anyone value anyone}}] \
        [dict create var muc#roomconfig_allowpm type list-single label "Private messages" \
            value [list [Getd $info allowpm none]] \
            options {{label Anyone value anyone} {label Participants value participants}
                     {label Moderators value moderators} {label Nobody value none}}] \
        [dict create var muc#maxhistoryfetch type text-single label "History on join" \
            value [list [Getd $info maxhistory 50]]]]
    if {$vars ne "*"} {
        set fields [lmap f $fields { if {[dict get $f var] ni [list FORM_TYPE {*}$vars]} continue; set f }]
    }
    dict create type form title "Room configuration" fields $fields
}

# The form is answered beside the room's queue. One case waits: a client
# asks for the form right after the join that makes the room, before it
# read the 201 (Conversations), so the backend may not have the room yet, or
# has it locked while the join's presences are still to come. A form that
# overtook a join of its own session (BEHIND 1) and found no such room, or a
# locked one, is asked again in the queue, behind the join. Any other answer
# goes out at once, whatever the queue does.
proc ::tacky::xmpp::mucservice::OwnerGet {H req room} {
    set from [Full [Attr $req from]]
    set behind [Joining [K $H $room [Bare $from]] $from]
    Spawn [list ::tacky::xmpp::mucservice::OwnerGetting $H $req $room $behind]
}

proc ::tacky::xmpp::mucservice::OwnerGetting {H req room {behind 0}} {
    variable NS_OWNER
    IqGuard $H $req {
        set from [Full [Attr $req from]]
        set viewer [Bare $from]
        CheckHold $H $viewer
        if {[jid resource [Attr $req to]] ne ""} { Fail bad-request -text "Ask the room." }
        set k [K $H $room $viewer]
        set r [Call $H room $room $viewer {*}[Cx $H purpose owner from $from]]
        if {$behind && ([dict get $r ok] ? [Locked [dict get $r value]] : [dict get $r condition] eq "item-not-found")} {
            Enqueue $k [list ::tacky::xmpp::mucservice::OwnerGetting $H $req $room]
            return
        }
        set info [Value $r]
        set vars [Configurable $H $info [Standing $H $k $from]]
        if {$vars eq ""} { Fail forbidden -text "Only an owner configures the room." }
        set x [::tacky::forms::offer [ConfigForm $info $vars]]
        tacky::xmpp::component reply $H $req [j query -ns $NS_OWNER { j #as-is $x }]
    }
}

proc ::tacky::xmpp::mucservice::OwnerSet {H req room} {
    set viewer [Bare [Attr $req from]]
    Enqueue [K $H $room $viewer] [list ::tacky::xmpp::mucservice::OwnerSetting $H $req $room $viewer]
}

proc ::tacky::xmpp::mucservice::OwnerSetting {H req room viewer} {
    variable NS_OWNER
    variable NS_DATA
    set k [K $H $room $viewer]
    IqGuard $H $req {
        CheckHold $H $viewer
        if {[jid resource [Attr $req to]] ne ""} { Fail bad-request -text "Ask the room." }
        set from [Full [Attr $req from]]
        set info [V $H room $room $viewer {*}[Cx $H purpose owner from $from]]
        set me [Standing $H $k $from]
        set vars [Configurable $H $info $me]
        set q [lindex [xsearch $req query -ns $NS_OWNER] 0]
        set d [lindex [xsearch $q destroy] 0]
        # to destroy the room is an owner's, whatever settings are whose
        if {$d ne "" ? [dict get $me affiliation] ne "owner" : $vars eq ""} {
            Fail forbidden -text "Only an owner configures the room."
        }
        if {$d ne ""} {
            set alt [Attr $d jid]
            set reason [xsearch $d reason -get body]
            V $H destroy $room [dict get $me mid] $alt $reason
            tacky::xmpp::component reply $H $req
            Destroyed $H $k $alt $reason
            return
        }
        set x [lindex [xsearch $q x -ns $NS_DATA] 0]
        if {$x eq ""} { Fail bad-request -text "Submit the configuration form." }
        # A locked room (XEP-0045 10.1): the first submit unlocks it, an
        # empty one too (an instant room), and a cancelled one destroys it.
        set locked [Locked $info]
        switch -- [Attr $x type] {
            cancel {
                if {$locked} { V $H destroy $room [dict get $me mid] "" "" }
                tacky::xmpp::component reply $H $req
                if {$locked} { Destroyed $H $k "" "" }
                return
            }
            submit {}
            default { Fail bad-request -text "Submit the configuration form." }
        }
        set values [dict create]
        foreach f [xsearch $x field] {
            set var [Attr $f var]
            if {$var eq "" || $var eq "FORM_TYPE"} continue
            if {$vars ne "*" && $var ni $vars} { Fail forbidden -text "You may not change that setting of the room." }
            dict set values $var [xsearch $f value -gather body]
        }
        set tell [expr {$locked || [dict size $values]}]
        if {$tell} {
            V $H configure $room [dict get $me mid] $values
            # what the service kept of the room says locked until it is
            # asked again (ConfigChanged, which a backend may refuse)
            RUnset $k {info locked}
        }
        tacky::xmpp::component reply $H $req
        if {$tell} {
            # 172/173 from what the room is now, not from what was asked
            ConfigChanged $H $k {104} [Getd $info anonymity semi]
        }
    }
    Tidy $k
}

# The room's configuration changed: its info fetched again, and the status
# message with CODES (104, 172, 173) to every session; WAS the anonymity
# before the change, when known: 172 or 173 added when the new info's
# differs. A room made members-only takes every joined occupant without
# an affiliation (nor `admitted`) out with 322 first (XEP-0045 10.2; under -judge backend
# that is the backend's to do, by notify occupant_changed).
proc ::tacky::xmpp::mucservice::ConfigChanged {H k codes {was ""}} {
    variable NS_USER
    if {[dict size [RGet $k sessions]] == 0} { Forget $k; return }
    set room [RoomOf $k]
    set before [RGet $k info]
    set r [Call $H room $room [ViewerOf $k] {*}[Cx $H purpose refresh from ""]]
    if {[dict get $r ok]} {
        RSet $k info [dict get $r value]
        set now [Getd [dict get $r value] anonymity semi]
        if {$was ne "" && $now ne $was} { lappend codes [expr {$now eq "non" ? 172 : 173}] }
        set b {{v} { expr {[string is true -strict $v] ? 1 : 0} }}
        if {![Judge $H] && [apply $b [Getd [dict get $r value] membersonly 0]]
                && !($before ne "" && [apply $b [Getd $before membersonly 0]])} {
            set mids [lsort -unique [lmap {f s} [RGet $k sessions] { dict get $s mid }]]
            foreach mid $mids {
                if {[RGet $k [list occ $mid affiliation]] in {"" none} && ![RGet $k [list occ $mid admitted] 0]} {
                    Remove $H $k $mid {322} -affiliation none
                }
            }
            if {[dict size [RGet $k sessions]] == 0} { Forget $k; return }
        }
    }
    foreach to [Sessions $k] {
        Send $H [j message -type groupchat -from $room -to $to {
            j x -ns $NS_USER { foreach c $codes { j status -code $c } }
        }]
    }
}

# The room is gone: each session's unavailable with <destroy/> (and the
# alternate room ALT), then nothing of it is kept.
proc ::tacky::xmpp::mucservice::Destroyed {H k alt reason} {
    set d [dict create jid $alt reason $reason]
    dict for {f s} [RGet $k sessions] {
        set mid [dict get $s mid]
        set e [RGet $k [list occ $mid]]
        dict set e affiliation none
        # to each session its own occupant's: 110 (XEP-0045 10.9)
        Send $H [OccPresence $H $k $mid $f -type unavailable -entry $e -destroy $d -codes {110}]
    }
    Forget $k
}

# -- XEP-0486: the room's vCard ------------------------------------------------------------

proc ::tacky::xmpp::mucservice::VCardGet {H req room} {
    variable Svc
    if {[jid resource [Attr $req to]] ne ""} {
        # an occupant's: the host's, as before serve
        set prev [Getd [dict get $Svc($H) saved] [list iq get vcard-temp]]
        if {$prev ne ""} { tailcall {*}$prev $H $req }
        tacky::xmpp::component error $H $req item-not-found
        return
    }
    Spawn [list ::tacky::xmpp::mucservice::VCardGetting $H $req $room]
}

proc ::tacky::xmpp::mucservice::VCardGetting {H req room} {
    variable NS_VCARD
    IqGuard $H $req {
        set viewer [Bare [Attr $req from]]
        CheckHold $H $viewer
        set info [V $H room $room $viewer {*}[Cx $H purpose vcard from [Full [Attr $req from]]]]
        set av [V $H avatar $room $viewer]
        tacky::xmpp::component reply $H $req [j vCard -ns $NS_VCARD {
            if {[Getd $info name] ne ""} { j FN -body [Getd $info name] }
            if {[Getd $info description] ne ""} { j DESC -body [Getd $info description] }
            if {[Getd $info url] ne ""} { j URL -body [Getd $info url] }
            # the backend's own vCard fields
            foreach n [Getd $info vcard] { if {![catch {dict get $n tag}]} { j #as-is $n } }
            if {[Getd $av data] ne ""} {
                j PHOTO { j TYPE -body [Getd $av type image/png]; j BINVAL -body [Getd $av data] }
            }
        }]
    }
}

proc ::tacky::xmpp::mucservice::VCardSet {H req room} {
    if {[jid resource [Attr $req to]] ne ""} {
        tacky::xmpp::component error $H $req not-allowed
        return
    }
    set viewer [Bare [Attr $req from]]
    Enqueue [K $H $room $viewer] [list ::tacky::xmpp::mucservice::VCardSetting $H $req $room $viewer]
}

proc ::tacky::xmpp::mucservice::VCardSetting {H req room viewer} {
    variable NS_VCARD
    set k [K $H $room $viewer]
    IqGuard $H $req {
        CheckHold $H $viewer
        set from [Full [Attr $req from]]
        V $H room $room $viewer {*}[Cx $H purpose vcard from $from]
        Unfinished $H $k $from vcard
        set me [Standing $H $k $from]
        if {[dict get $me affiliation] ne "owner"} { Fail forbidden -text "Only an owner sets the room's avatar." }
        set p [lindex [xsearch $req vCard -ns $NS_VCARD PHOTO] 0]
        set type [if {$p ne ""} {xsearch $p TYPE -get body}]
        set data [if {$p ne ""} {string map {" " "" "\n" "" "\r" "" "\t" ""} [xsearch $p BINVAL -get body]}]
        if {$data ne "" && [catch {binary decode base64 -strict $data}]} {
            Fail bad-request -text "BINVAL is not base64."
        }
        V $H set_avatar $room [dict get $me mid] $type $data
        tacky::xmpp::component reply $H $req
        ConfigChanged $H $k {104}
    }
    Tidy $k
}
