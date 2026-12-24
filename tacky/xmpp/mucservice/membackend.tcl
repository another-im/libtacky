# membackend.tcl - `tacky::xmpp::mucservice::mem`, a backend for
# tacky::xmpp::mucservice that keeps everything in memory: rooms as dicts,
# members by bare JID, remote members (occupants with no XMPP session) by
# any id, an archive with ids 1, 2, 3 ... per room. For tests (a host's
# too) and small services that need no store. README.md beside this file
# has the backend contract it answers.
#
#   tacky::xmpp::mucservice::mem new -> M          the instance
#   tacky::xmpp::mucservice::mem backend M -> B    the BACKEND prefix for serve
#   tacky::xmpp::mucservice::mem destroy M
#   tacky::xmpp::mucservice::mem room M ROOM ?INFO?   make or update a room (INFO
#       merged into its info: name description subject lang public membersonly
#       moderated anonymity allowpm allowinvites changesubject maxhistory
#       sender_jids features forms roominfo password persistent locknicks undiscoverable: a room
#       refused to disco when serve's -context 1 says the purpose; invite_relay 0
#       and invite_to J: the invite answer {relay 0} or {to J}; ban_status T:
#       set_affiliation outcast answers {status T}; list_extra NODES:
#       affiliations answers {items .. extra NODES}; author_defer 1: an
#       unknown id's author is {defer 1}; post_pending 1: a message's post
#       answers {pending TOKEN}, archived by nobody; lockwhois 1: configure
#       leaves the anonymity as it is)
#   tacky::xmpp::mucservice::mem creating M 0|1 ?INFO?
#       whether a join of an unknown address makes a room (XEP-0045 10.1; 0;
#       serve needs -context 1): locked, its creator's alone until the first
#       configure, gone when the creator's last session left it; INFO: what
#       such a room's info has over an instant room's
#   tacky::xmpp::mucservice::mem member M ROOM JID AFF ?-nick N? ?-reason R? ?-sees-jids 0|1? ?-item NODES?
#       an XMPP member's affiliation (none forgets it); -sees-jids is its
#       member dict's sees_jids (unset: the room's rule), -item its item
#   tacky::xmpp::mucservice::mem remote M ROOM MID ?{nick N jid J affiliation A role R hats H}?
#       a remote member shown as an occupant without a session; no dict: gone
#   tacky::xmpp::mucservice::mem archive M ROOM -> {{id stamp mid kind stanza} ..}
#   tacky::xmpp::mucservice::mem calls M ?METHOD? -> {{METHOD ARG ..} ..}, the calls made
#   tacky::xmpp::mucservice::mem errors M -> the Tcl errors its methods raised
#       (answered internal-server-error with no text)
#   tacky::xmpp::mucservice::mem refuse M METHOD ?CONDITION? ?TEXT? ?URI? ?APP?
#       every METHOD call refused so from now on ("" condition: answered again);
#       URI the new address of a gone or redirect, TEXT then its <text/>;
#       APP the application's condition node
#   tacky::xmpp::mucservice::mem delay M METHOD MS   answer METHOD after MS ms
#
# Every room's archive takes the kinds message, correct, retract, subject
# and reaction; a moderated message is replaced by its tombstone (the
# room's XEP-0425 retraction) and the moderation archived beside it; a
# moderation of a message whose author (CONTEXT, -context 1) has a higher
# affiliation than the moderator is forbidden.

package require tacky::xmpp
package require tacky::crypto

namespace eval ::tacky::xmpp::mucservice::mem {
    variable N 0
    variable M
    array set M {}
    variable DEFAULT_INFO {
        name "" description "" subject "" subject_nick "" lang "" public 1 membersonly 0 moderated 0
        anonymity semi allowpm none allowinvites 0 changesubject 0 maxhistory 50
        features {} forms {} roominfo {} password "" locknicks 0 undiscoverable 0
    }
    variable ARCHIVED {message correct retract subject reaction}
}

proc ::tacky::xmpp::mucservice::mem::Fail {cond {text ""} {uri ""} {app ""}} {
    return -code error -errorcode [list TACKY XMPP FAIL $cond "" $text $app $uri] [if {$text eq ""} {string cat $cond} else {string cat $text}]
}

proc ::tacky::xmpp::mucservice::mem::G {d key {default ""}} {
    if {[dict exists $d {*}$key]} { return [dict get $d {*}$key] }
    return $default
}

proc ::tacky::xmpp::mucservice::mem::Bare {j} {
    if {$j eq "" || ![jid valid $j] || [catch {jid compared [jid bare $j]} b]} { return "" }
    return $b
}

proc ::tacky::xmpp::mucservice::mem::New {} {
    variable N
    variable M
    set m mucmem[incr N]
    set M($m) [dict create rooms {} calls {} refuse {} delay {} errors {} creating 0 fresh {}]
    return $m
}

proc ::tacky::xmpp::mucservice::mem::CreatingCmd {m on {info {}}} {
    variable M
    Check $m
    dict set M($m) creating [expr {$on ? 1 : 0}]
    dict set M($m) fresh $info
}

proc ::tacky::xmpp::mucservice::mem::Backend {m} {
    list ::tacky::xmpp::mucservice::mem::Async $m
}

proc ::tacky::xmpp::mucservice::mem::Destroy {m} {
    variable M
    unset -nocomplain M($m)
}

proc ::tacky::xmpp::mucservice::mem::Check {m} {
    variable M
    if {![info exists M($m)]} { return -code error -level 2 "no such memory backend: $m" }
}

proc ::tacky::xmpp::mucservice::mem::RoomCmd {m room {info {}}} {
    variable M
    variable DEFAULT_INFO
    Check $m
    set room [Bare $room]
    if {![dict exists $M($m) rooms $room]} {
        dict set M($m) rooms $room [dict create info $DEFAULT_INFO members {} remote {} roles {} \
            archive {} next 0 avatar {} seated {}]
    }
    dict set M($m) rooms $room info [dict merge [dict get $M($m) rooms $room info] $info]
    return $room
}

proc ::tacky::xmpp::mucservice::mem::MemberCmd {m room jid aff args} {
    variable M
    Check $m
    set room [Bare $room]
    set jid [Bare $jid]
    if {$aff eq "none" && [G $args -nick] eq ""} {
        dict unset M($m) rooms $room members $jid
        return
    }
    set e [dict create affiliation $aff nick [G $args -nick] reason [G $args -reason]]
    if {[dict exists $args -sees-jids]} { dict set e sees_jids [dict get $args -sees-jids] }
    if {[dict exists $args -item]} { dict set e item [dict get $args -item] }
    if {[dict exists $args -admitted]} { dict set e admitted [dict get $args -admitted] }
    dict set M($m) rooms $room members $jid $e
}

# The sees_jids, admitted and item of member record E, as a member dict's keys
# ({} unset).
proc ::tacky::xmpp::mucservice::mem::Sees {e} {
    dict filter $e script {k v} { expr {$k in {sees_jids admitted item}} }
}

proc ::tacky::xmpp::mucservice::mem::RemoteCmd {m room mid {info ""}} {
    variable M
    Check $m
    set room [Bare $room]
    if {$info eq ""} {
        dict unset M($m) rooms $room remote $mid
        return
    }
    dict set M($m) rooms $room remote $mid [dict merge {nick "" jid "" affiliation none role "" hats {}} $info]
}

proc ::tacky::xmpp::mucservice::mem::ArchiveCmd {m room} {
    variable M
    Check $m
    G $M($m) [list rooms [Bare $room] archive] {}
}

proc ::tacky::xmpp::mucservice::mem::CallsCmd {m {method ""}} {
    variable M
    Check $m
    set out {}
    foreach c [dict get $M($m) calls] {
        if {$method eq "" || [lindex $c 0] eq $method} { lappend out $c }
    }
    return $out
}

proc ::tacky::xmpp::mucservice::mem::ErrorsCmd {m} {
    variable M
    Check $m
    dict get $M($m) errors
}

proc ::tacky::xmpp::mucservice::mem::RefuseCmd {m method {cond ""} {text ""} {uri ""} {app ""}} {
    variable M
    Check $m
    if {$cond eq ""} {
        dict unset M($m) refuse $method
    } else {
        dict set M($m) refuse $method [list $cond $text $uri $app]
    }
}

proc ::tacky::xmpp::mucservice::mem::DelayCmd {m method ms} {
    variable M
    Check $m
    if {$ms <= 0} { dict unset M($m) delay $method } else { dict set M($m) delay $method $ms }
}

# The BACKEND: {*}B METHOD ARG.. CB, answered now or after the delay set.
proc ::tacky::xmpp::mucservice::mem::Async {m method args} {
    variable M
    set cb [lindex $args end]
    set argv [lrange $args 0 end-1]
    if {![info exists M($m)]} {
        {*}$cb {ok 0 condition service-unavailable type cancel text "backend gone"}
        return
    }
    dict lappend M($m) calls [list $method {*}$argv]
    set code [catch {
        set refused [G $M($m) [list refuse $method]]
        if {$refused ne ""} { Fail {*}$refused }
        if {[info commands ::tacky::xmpp::mucservice::mem::M_$method] eq ""} {
            Fail feature-not-implemented "no method $method"
        }
        M_$method $m {*}$argv
    } v opts]
    if {$code == 0} {
        set r [dict create ok 1 value $v]
    } elseif {[lrange [dict get $opts -errorcode] 0 2] eq {TACKY XMPP FAIL}} {
        lassign [lrange [dict get $opts -errorcode] 3 7] c t x a u
        set r [dict create ok 0 condition $c type $t text $x]
        if {$u ne ""} { dict set r uri $u }
        if {$a ne ""} { dict set r app $a }
    } else {
        # the reason stays here: nothing of it goes on the wire
        set r [dict create ok 0 condition internal-server-error type cancel text ""]
        dict lappend M($m) errors $v
    }
    set ms [G $M($m) [list delay $method] 0]
    if {$ms > 0} {
        tacky::clock after $ms [list {*}$cb $r]
    } else {
        {*}$cb $r
    }
}

# The room's next archive id.
proc ::tacky::xmpp::mucservice::mem::Next {m room} {
    variable M
    set n [expr {[dict get $M($m) rooms $room next] + 1}]
    dict set M($m) rooms $room next $n
    return $n
}

proc ::tacky::xmpp::mucservice::mem::R {m room} {
    variable M
    if {![dict exists $M($m) rooms $room]} { Fail item-not-found "No such room." }
    dict get $M($m) rooms $room
}

# The info a room made by presence has over DEFAULT_INFO (an instant room's).
proc ::tacky::xmpp::mucservice::mem::Fresh {m room} {
    variable M
    dict merge [dict create name [jid username $room] public 0 locked 1] [dict get $M($m) fresh]
}

# 1 when room R is locked and VIEWER (a bare JID) is not its creator: to
# them there is no such room.
proc ::tacky::xmpp::mucservice::mem::Hidden {r viewer} {
    expr {[G $r {info locked} 0] && [G $r [list members $viewer affiliation]] ne "owner"}
}

# -- the methods ---------------------------------------------------------------------------

proc ::tacky::xmpp::mucservice::mem::M_room {m room viewer {ctx {}}} {
    variable M
    variable DEFAULT_INFO
    if {![dict exists $M($m) rooms $room] && [dict get $M($m) creating] && [G $ctx purpose] eq "join"} {
        # what admit is about to make
        return [dict merge $DEFAULT_INFO [Fresh $m $room]]
    }
    set r [R $m $room]
    if {[Hidden $r $viewer]} { Fail item-not-found "No such room." }
    set info [dict get $r info]
    if {[G $info undiscoverable 0] && [G $ctx purpose] in {disco items}} { Fail item-not-found "No such room." }
    # whether a password is needed, never the password
    dict set info passwordprotected [expr {[G $info password] ne ""}]
    dict unset info password
    set av [dict get $r avatar]
    if {[G $av data] ne ""} {
        dict set info avatar_hash [binary encode hex [::tacky::crypto::digest sha-1 [binary decode base64 [dict get $av data]]]]
    }
    return $info
}

proc ::tacky::xmpp::mucservice::mem::Role {r mid aff} {
    set role [G $r [list roles $mid]]
    if {$role ne ""} { return $role }
    switch -- $aff {
        owner - admin { return moderator }
        outcast { return none }
        member { return participant }
    }
    expr {[G $r {info moderated} 0] ? "visitor" : "participant"}
}

proc ::tacky::xmpp::mucservice::mem::M_admit {m room full nick x} {
    variable M
    set viewer [Bare $full]
    set made {}
    if {![dict exists $M($m) rooms $room] && [dict get $M($m) creating]} {
        RoomCmd $m $room [Fresh $m $room]
        MemberCmd $m $room $viewer owner -nick $nick
        set made {created 1}
    }
    set r [R $m $room]
    if {[Hidden $r $viewer]} { Fail item-not-found "No such room." }
    set pw [G $r {info password}]
    if {$pw ne "" && [G $x password] ne $pw} { Fail not-authorized "A password is needed." }
    set e [G $r [list members $viewer]]
    set aff [G $e affiliation none]
    if {[G $e nick] ne ""} { set nick [dict get $e nick] }
    dict create mid $viewer nick $nick affiliation $aff role [Role $r $viewer $aff] jid $full {*}[Sees $e] {*}$made
}

proc ::tacky::xmpp::mucservice::mem::M_occupants {m room viewer} {
    set r [R $m $room]
    set out {}
    dict for {mid e} [dict get $r remote] {
        set aff [G $e affiliation none]
        set role [G $e role]
        if {$role eq ""} { set role [Role $r $mid $aff] }
        lappend out [dict merge $e [dict create mid $mid role $role]]
    }
    return $out
}

proc ::tacky::xmpp::mucservice::mem::M_member {m room viewer by key} {
    set r [R $m $room]
    if {$by eq "jid"} {
        set key [Bare $key]
        if {[dict exists $r members $key]} {
            set e [dict get $r members $key]
            return [dict create mid $key nick [G $e nick] jid $key affiliation [dict get $e affiliation] \
                role [Role $r $key [dict get $e affiliation]] {*}[Sees $e]]
        }
        dict for {mid e} [dict get $r remote] {
            if {[Bare [G $e jid]] eq $key} { return [M_member $m $room $viewer mid $mid] }
        }
        return {}
    }
    if {[dict exists $r remote $key]} {
        set e [dict get $r remote $key]
        set role [G $e role]
        if {$role eq ""} { set role [Role $r $key [G $e affiliation none]] }
        return [dict merge $e [dict create mid $key role $role]]
    }
    if {[dict exists $r members $key]} { return [M_member $m $room $viewer jid $key] }
    return {}
}

proc ::tacky::xmpp::mucservice::mem::M_affiliations {m room viewer {ctx {}}} {
    set r [R $m $room]
    set out {}
    dict for {jid e} [dict get $r members] {
        if {[dict get $e affiliation] eq "none"} continue
        lappend out [dict create jid $jid affiliation [dict get $e affiliation] nick [G $e nick] reason [G $e reason]]
    }
    dict for {mid e} [dict get $r remote] {
        if {[G $e jid] eq "" || [G $e affiliation none] eq "none"} continue
        lappend out [dict create jid [G $e jid] affiliation [G $e affiliation] nick [G $e nick] reason ""]
    }
    if {[G $r {info list_extra}] ne ""} { return [dict create items $out extra [G $r {info list_extra}]] }
    return $out
}

proc ::tacky::xmpp::mucservice::mem::Index {list id} {
    for {set i 0} {$i < [llength $list]} {incr i} {
        if {[dict get [lindex $list $i] id] eq $id} { return $i }
    }
    return -1
}

proc ::tacky::xmpp::mucservice::mem::M_history {m room viewer q {cx {}}} {
    set r [R $m $room]
    set all [dict get $r archive]
    set ids [G $q ids]
    set rows {}
    foreach a $all {
        set id [dict get $a id]
        if {[dict exists $q ids] && $id ni $ids} continue
        if {[G $q start] ne "" && [dict get $a stamp] < [dict get $q start]} continue
        if {[G $q end] ne "" && [dict get $a stamp] > [dict get $q end]} continue
        if {[G $q text] ne "" && [string first [string tolower [G $q text]] \
                [string tolower [xsearch [dict get $a stanza] body -get body]]] < 0} continue
        if {[G $q with] ne "" && [Bare [G $q with]] ne [Bare [dict get $a from]]
                && [G $q with] ne [dict get $a from]} continue
        lappend rows $a
    }
    # the extended bounds, then RSM's: each id must be one of ours
    foreach {key side} {after_id after before_id before after after before before} {
        if {![dict exists $q $key]} continue
        set id [dict get $q $key]
        if {[Index $all $id] < 0} { Fail item-not-found "No such archive id: $id" }
        set keep {}
        foreach a $rows {
            set c [expr {[dict get $a id] - $id}]
            if {($side eq "after" && $c > 0) || ($side eq "before" && $c < 0)} { lappend keep $a }
        }
        set rows $keep
    }
    set max [G $q max 50]
    set n [llength $rows]
    if {[G $q last 0]} {
        set page [lrange $rows [expr {max(0, $n - $max)}] end]
        set complete [expr {$n <= $max}]
    } else {
        set page [lrange $rows 0 [expr {$max - 1}]]
        set complete [expr {$n <= $max}]
    }
    set msgs [lmap a $page { dict create id [dict get $a id] stamp [dict get $a stamp] stanza [dict get $a stanza] }]
    dict create messages $msgs complete $complete count [llength $all]
}

proc ::tacky::xmpp::mucservice::mem::M_post {m room mid kind stanza {ctx {}}} {
    variable M
    variable ARCHIVED
    set r [R $m $room]
    if {$kind eq "subject"} {
        dict set M($m) rooms $room info subject [xsearch $stanza subject -get body]
        set from [dict get $stanza attrs from]
        dict set M($m) rooms $room info subject_nick [jid resource $from]
    }
    if {[G $r {info post_pending} 0] && $kind eq "message"} {
        # answered later by the test: notify posted
        return [dict create pending t[tacky::clock microseconds]]
    }
    if {$kind ni $ARCHIVED} { return [dict create id ""] }
    set id [Next $m $room]
    dict set M($m) rooms $room archive [linsert [dict get $M($m) rooms $room archive] end \
        [dict create id $id stamp [tacky::clock seconds] mid $mid kind $kind \
            from [dict get $stanza attrs from] cid [G $stanza {attrs id}] stanza $stanza]]
    dict create id $id
}

# The author of archive id ID, else of the latest message whose client id
# (or origin-id) is ID, the asker's own first when CONTEXT names it.
proc ::tacky::xmpp::mucservice::mem::M_author {m room id {ctx {}}} {
    set r [R $m $room]
    foreach a [dict get $r archive] {
        if {[dict get $a id] eq $id} { return [dict create mid [dict get $a mid]] }
    }
    set asker [Bare [G $ctx from]]
    set any ""
    foreach a [lreverse [dict get $r archive]] {
        set hit [expr {[dict get $a cid] eq $id}]
        foreach c [G [dict get $a stanza] children] {
            if {[dict get $c tag] eq "origin-id" && [G $c {attrs id}] eq $id} { set hit 1 }
        }
        if {!$hit} continue
        if {$asker eq "" || [dict get $a mid] eq $asker} { return [dict create mid [dict get $a mid]] }
        if {$any eq ""} { set any [dict get $a mid] }
    }
    if {$any ne ""} { return [dict create mid $any] }
    if {[G $r {info author_defer} 0]} { return {defer 1} }
    return {}
}

proc ::tacky::xmpp::mucservice::mem::M_set_affiliation {m room actor jid aff reason} {
    variable M
    set r [R $m $room]
    set jid [Bare $jid]
    set e [G $r [list members $jid]]
    if {$aff eq "none" && [G $e nick] eq ""} {
        dict unset M($m) rooms $room members $jid
    } else {
        dict set M($m) rooms $room members $jid [dict create affiliation $aff nick [G $e nick] reason $reason {*}[Sees $e]]
    }
    dict unset M($m) rooms $room roles $jid
    if {$aff eq "outcast" && [G $r {info ban_status}] ne ""} { return [dict create status [G $r {info ban_status}]] }
    return
}

proc ::tacky::xmpp::mucservice::mem::M_set_role {m room actor mid role reason} {
    variable M
    R $m $room
    if {$role eq "none"} {
        dict unset M($m) rooms $room roles $mid
    } else {
        dict set M($m) rooms $room roles $mid $role
    }
    return
}

proc ::tacky::xmpp::mucservice::mem::M_set_nick {m room mid nick} {
    variable M
    set r [R $m $room]
    if {[G $r {info locknicks} 0]} { Fail not-acceptable "Nicks are fixed in this room." }
    if {[dict exists $r members $mid]} { dict set M($m) rooms $room members $mid nick $nick }
    dict create nick $nick
}

proc ::tacky::xmpp::mucservice::mem::M_configure {m room actor values} {
    variable M
    R $m $room
    set map {
        muc#roomconfig_roomname name muc#roomconfig_roomdesc description muc#roomconfig_lang lang
        muc#roomconfig_publicroom public muc#roomconfig_membersonly membersonly
        muc#roomconfig_moderatedroom moderated muc#roomconfig_changesubject changesubject
        muc#roomconfig_allowinvites allowinvites muc#roomconfig_allowpm allowpm
        muc#maxhistoryfetch maxhistory
    }
    dict for {var v} $values {
        set v [join $v \n]
        if {$var eq "muc#roomconfig_whois"} {
            if {[G $M($m) [list rooms $room info lockwhois] 0]} continue
            dict set M($m) rooms $room info anonymity [expr {$v eq "anyone" ? "non" : "semi"}]
        } elseif {[dict exists $map $var]} {
            if {$var in {muc#roomconfig_publicroom muc#roomconfig_membersonly muc#roomconfig_moderatedroom
                    muc#roomconfig_changesubject muc#roomconfig_allowinvites}} {
                if {![string is boolean -strict $v]} { Fail not-acceptable "$var is a boolean." }
                set v [expr {$v ? 1 : 0}]
            }
            if {$var eq "muc#maxhistoryfetch" && [tacky::xmpp::uint $v] eq ""} {
                Fail not-acceptable "$var is a number."
            }
            dict set M($m) rooms $room info [dict get $map $var] $v
        }
    }
    dict unset M($m) rooms $room info locked
    return
}

proc ::tacky::xmpp::mucservice::mem::M_destroy {m room actor alt reason} {
    variable M
    R $m $room
    dict unset M($m) rooms $room
    return
}

proc ::tacky::xmpp::mucservice::mem::M_invite {m room actor invitee reason {ctx {}}} {
    variable M
    set r [R $m $room]
    set answer {}
    if {[G $r {info invite_relay} 1] eq "0"} { set answer {relay 0} }
    if {[G $r {info invite_delivered} 0]} { set answer {delivered 1} }
    if {[G $r {info invite_to}] ne ""} { set answer [dict create to [G $r {info invite_to}]] }
    if {[G $r {info membersonly} 0] && ![dict exists $r members [Bare $invitee]]} {
        dict set M($m) rooms $room members [Bare $invitee] [dict create affiliation member nick "" reason ""]
    }
    return $answer
}

proc ::tacky::xmpp::mucservice::mem::M_moderate {m room actor id reason {ctx {}}} {
    variable M
    set r [R $m $room]
    # a moderator: an owner's or admin's affiliation, or the role given
    if {[G $r [list members $actor affiliation]] ni {owner admin} && [G $r [list roles $actor]] ne "moderator"} {
        Fail forbidden "Only a moderator may moderate."
    }
    # the author (CONTEXT, -context 1) may outrank the moderator
    set author [G $ctx author]
    set rank {owner 4 admin 3 member 2}
    if {$author ne "" && $author ne $actor
            && [dict getdef $rank [G $r [list members $author affiliation]] 1] > [dict getdef $rank [G $r [list members $actor affiliation]] 1]} {
        Fail forbidden "That member outranks you."
    }
    set all [dict get $r archive]
    set i [Index $all $id]
    if {$i < 0} { Fail item-not-found "No such message." }
    set a [lindex $all $i]
    set tomb [dict create tag message ns "" body "" tail "" \
        attrs [dict create type groupchat from [dict get $a from]] children [list \
            [j retracted -ns urn:xmpp:message-retract:1 -stamp [clock format [tacky::clock seconds] -format {%Y-%m-%dT%H:%M:%SZ} -gmt 1] {
                j moderated -ns urn:xmpp:message-moderate:1 -by $room
                if {$reason ne ""} { j reason -body $reason }
            }]]]
    dict set a stanza $tomb
    dict set a kind tombstone
    lset all $i $a
    dict set M($m) rooms $room archive $all
    set mod [dict create tag message ns "" body "" tail "" attrs [dict create type groupchat from $room] \
        children [list [j retract -ns urn:xmpp:message-retract:1 -id $id {
            j moderated -ns urn:xmpp:message-moderate:1 -by $room
            if {$reason ne ""} { j reason -body $reason }
        }]]]
    set nid [Next $m $room]
    dict set M($m) rooms $room archive [linsert [dict get $M($m) rooms $room archive] end \
        [dict create id $nid stamp [tacky::clock seconds] mid "" kind moderation from $room cid "" stanza $mod]]
    dict create id $nid
}

proc ::tacky::xmpp::mucservice::mem::M_avatar {m room viewer} {
    dict get [R $m $room] avatar
}

proc ::tacky::xmpp::mucservice::mem::M_set_avatar {m room actor type data} {
    variable M
    R $m $room
    dict set M($m) rooms $room avatar [expr {$data eq "" ? {} : [dict create type $type data $data]}]
    return
}

proc ::tacky::xmpp::mucservice::mem::M_rooms {m viewer} {
    variable M
    set out {}
    dict for {room r} [dict get $M($m) rooms] {
        if {![G $r {info public} 1] || [G $r {info locked} 0]} continue
        lappend out [dict create jid $room name [G $r {info name}]]
    }
    return $out
}

# The creator's last session leaving a locked room ends it.
proc ::tacky::xmpp::mucservice::mem::M_left {m room full mid} {
    variable M
    if {![dict exists $M($m) rooms $room]} return
    dict unset M($m) rooms $room seated $full
    if {[G $M($m) [list rooms $room info locked] 0] && ![dict size [dict get $M($m) rooms $room seated]]} {
        dict unset M($m) rooms $room
    }
    return
}

proc ::tacky::xmpp::mucservice::mem::M_reflected {m room stanza live mentions} { return }

proc ::tacky::xmpp::mucservice::mem::M_joined {m room full mid} {
    variable M
    if {[dict exists $M($m) rooms $room]} { dict set M($m) rooms $room seated $full 1 }
    return
}

proc ::tacky::xmpp::mucservice::mem::M_bounced {m room stanza} { return }

namespace eval ::tacky::xmpp::mucservice::mem [list namespace ensemble create \
    -command ::tacky::xmpp::mucservice::mem -map {
        new ::tacky::xmpp::mucservice::mem::New
        backend ::tacky::xmpp::mucservice::mem::Backend
        destroy ::tacky::xmpp::mucservice::mem::Destroy
        room ::tacky::xmpp::mucservice::mem::RoomCmd
        creating ::tacky::xmpp::mucservice::mem::CreatingCmd
        member ::tacky::xmpp::mucservice::mem::MemberCmd
        remote ::tacky::xmpp::mucservice::mem::RemoteCmd
        archive ::tacky::xmpp::mucservice::mem::ArchiveCmd
        calls ::tacky::xmpp::mucservice::mem::CallsCmd
        refuse ::tacky::xmpp::mucservice::mem::RefuseCmd
        errors ::tacky::xmpp::mucservice::mem::ErrorsCmd
        delay ::tacky::xmpp::mucservice::mem::DelayCmd
    }]

package provide tacky::xmpp::mucservice::mem 0.1
