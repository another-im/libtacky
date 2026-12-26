# roommessages.tcl - part of tacky::xmpp::mucservice (mucservice.tcl): messages
# to a room and to its occupants. Groupchat reflection (XEP-0045 7.4: from
# room/nick, the client's id kept, the room's stanza-id, the occupant-id
# and the XEP-0172 nick added, what a client wrote of those stripped),
# subject changes, corrections and XEP-0424 retractions checked by occupant
# id, reactions, markers and chat states, private messages, mediated
# invites and declines, XEP-0425 moderation, and the notifies that bring
# messages from outside XMPP.

namespace eval ::tacky::xmpp::mucservice {}

# What a client may not say for the room: removed before reflection.
# KEEPNICK 1: the backend's own stanza, whose XEP-0172 nick and XEP-0425
# moderation are its word; a client's are never taken (a moderation is the
# room's, also inside a <retract/>).
proc ::tacky::xmpp::mucservice::Strip {room kids {keepnick 0}} {
    variable NS_SID
    variable NS_OCC
    variable NS_HATS
    variable NS_NICK
    variable NS_DELAY
    variable NS_MODERATE
    variable NS_RETRACT
    set out {}
    foreach c [NoUser $kids] {
        set ns [dict get $c ns]
        set tag [dict get $c tag]
        if {$tag eq "stanza-id" && $ns eq $NS_SID && [Bare [Attr $c by]] eq $room} continue
        if {$ns in [list $NS_OCC $NS_HATS]} continue
        if {$ns eq $NS_NICK && !$keepnick} continue
        if {$tag eq "delay" && $ns eq $NS_DELAY} continue
        if {!$keepnick} {
            if {$ns eq $NS_MODERATE} continue
            if {$tag eq "retract" && $ns eq $NS_RETRACT} {
                dict set c children [lmap g [dict get $c children] {
                    expr {[dict get $g ns] eq $NS_MODERATE ? [continue] : $g}
                }]
            }
        }
        lappend out $c
    }
    return $out
}

# KIDS without anything of muc#user, at any depth: a real JID is said by the
# service alone (Named), and a message forwarded from a room (XEP-0297) may
# carry its author's.
proc ::tacky::xmpp::mucservice::NoUser {kids} {
    variable NS_USER
    lmap c $kids {
        if {[dict get $c ns] eq $NS_USER} continue
        if {[llength [Getd $c children]]} { dict set c children [NoUser [dict get $c children]] }
        set c
    }
}

# What a groupchat NODE is, for the rights it needs: subject, retract,
# correct, reaction, marker, chatstate or message. A body makes it a
# message (or a correction) whatever else it carries, but for XEP-0424's
# own fallback body (marked <fallback for=retract/>) beside a <retract/>.
proc ::tacky::xmpp::mucservice::Kind {node} {
    variable NS_RETRACT
    variable NS_CORRECT
    variable NS_REACTIONS
    variable NS_MARKERS
    variable NS_STATES
    set body [xsearch $node body]
    if {[llength [xsearch $node subject]] && ![llength $body]} { return subject }
    if {[llength [xsearch $node retract -ns $NS_RETRACT]] && (![llength $body] || [RetractFallback $node])} {
        return retract
    }
    if {[llength [xsearch $node replace -ns $NS_CORRECT]]} { return correct }
    if {![llength $body]} {
        if {[llength [xsearch $node reactions -ns $NS_REACTIONS]]} { return reaction }
        foreach c [dict get $node children] {
            if {[dict get $c ns] eq $NS_MARKERS} { return marker }
        }
        foreach c [dict get $node children] {
            if {[dict get $c ns] eq $NS_STATES} { return chatstate }
        }
    }
    return message
}

# 1 when NODE's body is marked XEP-0424's fallback (XEP-0428).
proc ::tacky::xmpp::mucservice::RetractFallback {node} {
    variable NS_FALLBACK
    variable NS_RETRACT
    foreach f [xsearch $node fallback -ns $NS_FALLBACK] {
        if {[Attr $f for] eq $NS_RETRACT} { return 1 }
    }
    return 0
}

# The children KIDS of a groupchat of KIND as the room reflects them: a
# <retract/> only in a retraction, a <subject/> only in a subject change,
# and a retraction's body (a fallback for clients without XEP-0424) the
# room's own words, never the client's.
proc ::tacky::xmpp::mucservice::KindStrip {kind kids} {
    variable NS_RETRACT
    variable NS_FALLBACK
    set out {}
    set body 0
    foreach c $kids {
        set ns [dict get $c ns]
        set tag [dict get $c tag]
        if {$tag eq "retract" && $ns eq $NS_RETRACT && $kind ne "retract"} continue
        if {$tag eq "subject" && $ns in {"" jabber:client jabber:component:accept} && $kind ne "subject"} continue
        if {$kind eq "retract"} {
            if {$tag eq "body" && $ns in {"" jabber:client jabber:component:accept}} { set body 1; continue }
            if {$tag eq "fallback" && $ns eq $NS_FALLBACK && [Attr $c for] eq $NS_RETRACT} continue
        }
        lappend out $c
    }
    if {$body} {
        lappend out [j fallback -ns $NS_FALLBACK -for $NS_RETRACT] [j body -body "This message was retracted."]
    }
    return $out
}

# The children KIDS of a visitor's groupchat of KIND (reaction, marker or
# chatstate) that may go out: the element of its kind, a chat state, the
# client's origin-id and XEP-0334 hints; nothing else it carried.
proc ::tacky::xmpp::mucservice::VisitorKids {kind kids} {
    variable NS_REACTIONS
    variable NS_MARKERS
    variable NS_STATES
    variable NS_SID
    variable NS_HINTS
    set own [dict get {reaction NS_REACTIONS marker NS_MARKERS chatstate NS_STATES} $kind]
    set own [set $own]
    lmap c $kids {
        set ns [dict get $c ns]
        set tag [dict get $c tag]
        if {!(($ns eq $own && ($kind ne "reaction" || $tag eq "reactions"))
                || $ns in [list $NS_STATES $NS_HINTS] || ($ns eq $NS_SID && $tag eq "origin-id"))} continue
        set c
    }
}

# Runs SCRIPT in the caller's frame: a `fail` raised in it bounces NODE.
proc ::tacky::xmpp::mucservice::MessageGuard {H node script} {
    set code [catch {uplevel 1 $script} msg opts]
    if {$code != 1} return
    if {[::tacky::xmpp::fail::is $opts]} {
        lassign [FailArgs $opts] cond type text app uri
        Bounce $H $node $cond $text $type $uri $app
        return
    }
    return -options $opts $msg
}

# A message to a room or an occupant (the room's queue).
proc ::tacky::xmpp::mucservice::MessageIn {H room viewer node} {
    variable NS_USER
    set k [K $H $room $viewer]
    set from [Full [Attr $node from]]
    set type [Attr $node type]
    if {$type eq "error"} {
        if {[RGet $k [list sessions $from]] ne "" && [Ghostly $H $node]} { Ghost $H $k $from }
        Tidy $k
        # the backend sees it too (its condition may mean more to it)
        Tell $H bounced $room $node
        return
    }
    MessageGuard $H $node {
        if {[jid resource [Attr $node to]] ne ""} {
            Private $H $k $from $node
        } elseif {$type eq "groupchat"} {
            CheckHold $H $viewer
            Groupchat $H $k $from $node
        } elseif {[llength [xsearch $node x -ns $NS_USER invite]]} {
            Invite $H $k $from $node
        } elseif {[llength [xsearch $node x -ns $NS_USER decline]]} {
            Decline $H $k $from $node
        } elseif {[llength [xsearch $node body]]} {
            Fail bad-request -text "A message to the room is of type groupchat."
        }
    }
    Tidy $k
}

# The room's info, fetched when no join brought it.
proc ::tacky::xmpp::mucservice::Info {H k viewer {purpose message} {from ""}} {
    set info [RGet $k info]
    if {$info eq ""} {
        set info [V $H room [RoomOf $k] $viewer {*}[Cx $H purpose $purpose from $from]]
        if {[dict size [RGet $k sessions]]} { RSet $k info $info }
    }
    return $info
}

# Who sends NODE from FROM: {mid nick role affiliation joined}. A member
# with no session may post (MUC/Sub's rule); anyone else is not-acceptable.
proc ::tacky::xmpp::mucservice::Sender {H k from} {
    set s [RGet $k [list sessions $from]]
    if {$s ne ""} {
        set mid [dict get $s mid]
        set e [RGet $k [list occ $mid]]
        RSet $k [list occ $mid last] [tacky::clock milliseconds]
        return [dict create mid $mid nick [dict get $e nick] role [dict get $e role] \
            affiliation [dict get $e affiliation] joined 1]
    }
    set m [V $H member [RoomOf $k] [Bare $from] jid [Bare $from]]
    if {$m eq "" || [Getd $m affiliation] ni {owner admin member}} {
        Fail not-acceptable -text "You are not in this room: join it first."
    }
    set info [Info $H $k [Bare $from] message $from]
    set e [Entry $m $info 1]
    set mid [Getd $m mid [Bare $from]]
    dict create mid $mid nick [dict get $e nick] role [dict get $e role] \
        affiliation [dict get $e affiliation] joined 0
}

# The occupant-id that wrote message ID of the room, as MID (the sender)
# asks: the author of the room's archive id ID, else MID's own when MID
# sent a message with the client id ID, else the backend's word; "" unknown,
# or {defer} when the backend leaves the check to its post. A client id is
# the sender's to choose, so it only ever names the sender's own messages.
proc ::tacky::xmpp::mucservice::AuthorOf {H k id mid {from ""}} {
    set r [RGet $k [list recent [list s $id]]]
    if {$r ne ""} { return [dict get $r oid] }
    set r [RGet $k [list recent [list c $mid $id]]]
    if {$r ne ""} { return [dict get $r oid] }
    set a [Call $H author [RoomOf $k] $id {*}[Cx $H from $from]]
    if {![dict get $a ok] || [dict get $a value] eq ""} { return "" }
    set v [dict get $a value]
    if {[string is true -strict [AnswerKey $v defer]]} { return {{defer}} }
    if {[Getd $v occupant_id] ne ""} { return [dict get $v occupant_id] }
    if {[Getd $v mid] ne ""} { return [OccupantId $H [RoomOf $k] [dict get $v mid]] }
    return ""
}

# Message ID of MID (occupant id OID) remembered: SIDE s for the room's
# archive id, c for a client's id (kept under its sender: two members may
# use one).
proc ::tacky::xmpp::mucservice::Recent {k side id mid oid} {
    variable RECENT_MAX
    if {$id eq ""} return
    set key [expr {$side eq "s" ? [list s $id] : [list c $mid $id]}]
    RUnset $k [list recent $key]
    RSet $k [list recent $key] [dict create mid $mid oid $oid]
    set r [RGet $k recent]
    if {[dict size $r] > $RECENT_MAX} {
        RSet $k recent [dict remove $r {*}[lrange [dict keys $r] 0 [expr {$RECENT_MAX / 10}]]]
    }
}

proc ::tacky::xmpp::mucservice::Groupchat {H k from node} {
    variable NS_RETRACT
    variable NS_CORRECT
    variable NS_SID
    variable NS_OCC
    variable NS_NICK
    set room [RoomOf $k]
    Unfinished $H $k $from message
    set who [Sender $H $k $from]
    set info [Info $H $k [Bare $from] message $from]
    set kind [Kind $node]
    set role [dict get $who role]
    set mid [dict get $who mid]
    set oid [OccupantId $H $room $mid]
    # with -judge backend the rights are post's to say, in its words
    set judge [Judge $H]
    switch -- $kind {
        subject {
            if {!$judge && ($role eq "visitor" || ($role ne "moderator" && ![Getd $info changesubject 0]))} {
                Fail forbidden -text "Only moderators may change the subject here."
            }
        }
        message {
            if {!$judge && $role eq "visitor"} { Fail forbidden -text "Visitors may not speak in this room." }
        }
        correct - retract {
            if {!$judge && $role eq "visitor" && $kind eq "correct"} { Fail forbidden -text "Visitors may not speak in this room." }
            set target [if {$kind eq "correct"} {
                xsearch $node replace -ns $NS_CORRECT -get @id
            } else {
                xsearch $node retract -ns $NS_RETRACT -get @id
            }]
            if {$target eq ""} { Fail bad-request -text "Name the message." }
            set author [AuthorOf $H $k $target $mid $from]
            if {$author eq ""} { Fail item-not-found -text "No such message in this room." }
            if {$author ne "{defer}" && $author ne $oid} { Fail forbidden -text "That message is not yours." }
        }
    }
    # The room's own identity elements, never the client's.
    set kids [KindStrip $kind [Strip $room [dict get $node children]]]
    # A visitor may react, mark and show its chat state, not speak: only
    # that element goes out, never a payload beside it (XEP-0045 7.4).
    if {!$judge && $role eq "visitor" && $kind in {reaction marker chatstate}} {
        set kids [VisitorKids $kind $kids]
    }
    set out [dict create tag message ns "" body "" tail "" \
        attrs [dict create type groupchat from $room/[dict get $who nick]] children $kids]
    if {[Attr $node id] ne ""} { dict set out attrs id [Attr $node id] }
    dict lappend out children [j occupant-id -ns $NS_OCC -id $oid]
    if {$kind in {message correct}} { dict lappend out children [j nick -ns $NS_NICK -body [dict get $who nick]] }
    set r [V $H post $room $mid $kind $out {*}[Cx $H from $from]]
    set token [AnswerKey $r pending]
    if {$token ne ""} {
        # the backend answers later (an upload, the network's word): notify
        # posted TOKEN reflects it or bounces it then
        RSet $k [list pending $token] [dict create out $out node $node mid $mid oid $oid kind $kind \
            nick [dict get $who nick]]
        return
    }
    Reflect $H $k $out $node $mid $oid $kind [dict get $who nick] [AnswerKey $r id]
}

# Groupchat OUT (the stamped stanza, no stanza-id yet) of NODE, by MID, as
# post took it under archive id SID: to the sessions (Deliver), then reflected.
proc ::tacky::xmpp::mucservice::Reflect {H k out node mid oid kind nick sid} {
    variable NS_SID
    set room [RoomOf $k]
    if {$sid ne ""} { dict lappend out children [j stanza-id -ns $NS_SID -by $room -id $sid] }
    if {$kind in {message correct}} {
        Recent $k c [Attr $node id] $mid $oid
        Recent $k s $sid $mid $oid
        set origin [xsearch $node origin-id -ns $NS_SID -get @id]
        if {$origin ne ""} { Recent $k c $origin $mid $oid }
    }
    if {$kind eq "subject"} {
        RSet $k [list info subject] [xsearch $node subject -get body]
        RSet $k [list info subject_nick] $nick
    }
    set live [Deliver $H $k $out [Full [Attr $node from]] $mid]
    # The backend hears what went out, to whom, and whom it mentions (its
    # MUC/Sub fan-out, XEP-0452 marking); the answer is not waited for.
    Tell $H reflected $room $out $live [Mentions $H $k $node]
}

# Groupchat OUT (no `to`) to the room's sessions, or to those -audience
# names and SENDER, the session whose post it is. MID, its author, is named
# by its real JID to those who may have it (Named). Returns who got it.
proc ::tacky::xmpp::mucservice::Deliver {H k out {sender ""} {mid ""}} {
    set live [Audience $H $k $out $sender]
    set named [Named $k $out $mid $sender]
    foreach to $live {
        set s $out
        if {$named ne "" && [RGet $k [list occ [MidOf $k $to] seesjids]] eq "1"} { set s $named }
        dict set s attrs to $to
        Send $H $s
    }
    return $live
}

# Groupchat OUT with its author MID's bare real JID, as a non-anonymous
# room's archive has it (XEP-0313 5.1.2), and the backend's nodes of the
# occupant's item beside it; "" when the room does not ask for that
# (ROOMINFO's sender_jids) or the author has none. SENDER is the address a
# post came from, for a member that has no session. For Deliver alone: OUT
# as the backend gets it (post, -audience, reflected) names nobody.
proc ::tacky::xmpp::mucservice::Named {k out mid sender} {
    variable NS_USER
    if {$mid eq "" || ![string is true -strict [Getd [RGet $k info] sender_jids 0]]} { return "" }
    set e [RGet $k [list occ $mid]]
    set real [Getd $e jid]
    if {$real eq ""} { set real $sender }
    if {$real eq ""} { set real [lindex [MidSessions $k $mid] 0] }
    set real [Bare $real]
    if {$real eq ""} { return "" }
    dict lappend out children [j x -ns $NS_USER {
        j item -jid $real { foreach n [Getd $e item] { j #as-is $n } }
    }]
    return $out
}

# Which of room K's sessions get OUT: all without -audience, else those of
# them its CMD names, and SENDER always (its client waits for the
# reflection). One call a stanza, none when it could change nothing. No
# usable answer (an error, none in time, anything but a list of full JIDs)
# is everyone: a message is never lost to it. A JID that is no session of
# the room is ignored.
proc ::tacky::xmpp::mucservice::Audience {H k out sender} {
    set all [Sessions $k]
    set cmd [Opt $H -audience]
    if {$cmd eq "" || [Quiet $H] || ![llength $all] || $all eq [list $sender]} { return $all }
    set got [dict create $sender 1]
    set failed [catch {
        set r [Ask $H audience $cmd [RoomOf $k] $out $all]
        if {![dict get $r ok]} { error "[dict get $r condition] [dict get $r text]" }
        foreach j [dict get $r value] {
            if {[RGet $k [list sessions $j]] eq ""} {
                set j [Full $j]
                if {$j eq "" || [jid resource $j] eq ""} { error "the answer is no list of full JIDs" }
            }
            dict set got $j 1
        }
    } err]
    # the sessions there are now: CMD may have taken its time
    set all [Sessions $k]
    if {$failed} {
        if {![Quiet $H]} { Log $H warn "-audience failed for [RoomOf $k], the message goes to everyone: $err" }
        return $all
    }
    lmap to $all { if {![dict exists $got $to]} continue; set to }
}

# {*}BACKEND METHOD ARG.. with a callback that drops the answer: a
# notification to the backend, not waited for.
proc ::tacky::xmpp::mucservice::Tell {H method args} {
    variable Svc
    if {![Live $H] || [Quiet $H]} return
    if {[catch {{*}[dict get $Svc($H) backend] $method {*}$args ::tacky::xmpp::mucservice::Ignore} err]} {
        Log $H warn "backend $method failed: $err"
    }
}
proc ::tacky::xmpp::mucservice::Ignore {args} {}

# The mentions of groupchat NODE in room K, as the service reads them:
# XEP-0513 0.1.1 (XEP-0394 markup spans of <mention type target/>), 0.1.0
# (<mention occupantid|jid|mentions/>) and XEP-0372 references of type
# mention. Each a dict {kind user|everyone|role|affiliation|hat} with, as
# they apply, mid (an occupant or member the service resolved), occupant_id,
# nick (a room/nick no occupant holds, for the backend to resolve),
# role, affiliation, hat, active 1, noping 1; one per target. More than 64
# is a message mentioning everyone it can, and none are read.
proc ::tacky::xmpp::mucservice::Mentions {H k node} {
    variable NS_MENTIONS
    variable NS_MARKUP
    variable NS_REFERENCE
    set room [RoomOf $k]
    set items {}
    foreach mk [xsearch $node markup -ns $NS_MARKUP] {
        foreach span [xsearch $mk span] {
            foreach el [xsearch $span mention -ns $NS_MENTIONS] { lappend items [list 11 $el] }
        }
    }
    foreach el [xsearch $node mention -ns $NS_MENTIONS] { lappend items [list 10 $el] }
    foreach el [xsearch $node reference -ns $NS_REFERENCE] {
        if {[Attr $el type] eq "mention"} { lappend items [list 372 $el] }
    }
    if {[llength $items] > 64 || ![llength $items]} { return {} }
    # occupant id -> mid of the room's occupants, made when a mention
    # names an occupant id ("-" until then)
    set byOid -
    set out {}
    set seen [dict create]
    foreach item $items {
        lassign $item form el
        set m ""
        switch -- $form {
            11 {
                if {![regexp {^urn:xmpp:mentions:0#([a-z]+)$} [Attr $el type] -> what]} continue
                set m [MentionGroup $what [Attr $el target]]
                if {[string tolower [Attr $el active]] in {true 1}} { dict set m active 1 }
            }
            10 {
                if {[Attr $el mentions] ne ""} {
                    if {![regexp {^urn:xmpp:mentions:0#([a-z]+)$} [Attr $el mentions] -> what]} continue
                    set m [MentionGroup $what ""]
                } elseif {[Attr $el occupantid] ne ""} {
                    set m [dict create kind user occupant_id [Attr $el occupantid]]
                } elseif {[Attr $el jid] ne ""} {
                    set m [MentionJid $k [Attr $el jid]]
                }
                if {$m ne ""} {
                    if {[llength [xsearch $el active]]} { dict set m active 1 }
                    if {[llength [xsearch $el noping]]} { dict set m noping 1 }
                }
            }
            372 {
                set uri [Attr $el uri]
                if {![regexp {^xmpp:([^?]+)} $uri -> j]} continue
                set m [MentionJid $k [UriUnescape $j]]
            }
        }
        if {$m eq "" || [Getd $m kind] eq ""} continue
        if {[Getd $m kind] eq "user"} {
            if {[Getd $m mid] eq "" && [Getd $m occupant_id] ne ""} {
                if {$byOid eq "-"} {
                    set byOid [dict create]
                    foreach mid [dict keys [RGet $k occ]] { dict set byOid [OccupantId $H $room $mid] $mid }
                }
                if {[dict exists $byOid [dict get $m occupant_id]]} {
                    dict set m mid [dict get $byOid [dict get $m occupant_id]]
                }
            }
            if {[Getd $m occupant_id] eq "" && [Getd $m mid] ne ""} {
                dict set m occupant_id [OccupantId $H $room [dict get $m mid]]
            }
            if {[Getd $m occupant_id] eq "" && [Getd $m nick] eq ""} continue
        }
        set key [list [dict get $m kind] [Getd $m occupant_id] [Fold [Getd $m nick]] [Getd $m role] [Getd $m affiliation] [Getd $m hat]]
        if {[dict exists $seen $key]} {
            # one per target: the flags of every form kept
            set i [dict get $seen $key]
            lset out $i [dict merge [lindex $out $i] $m]
            continue
        }
        dict set seen $key [llength $out]
        lappend out $m
    }
    return $out
}

# A group mention's dict by its type's name (XEP-0513 0.1.1), "" for none.
proc ::tacky::xmpp::mucservice::MentionGroup {what target} {
    switch -- $what {
        occupant {
            if {$target eq ""} { return "" }
            return [dict create kind user occupant_id $target]
        }
        channel { return [dict create kind everyone] }
        moderators { return [dict create kind role role moderator] }
        participants { return [dict create kind role role participant] }
        visitors { return [dict create kind role role visitor] }
        owners - owner { return [dict create kind affiliation affiliation owner] }
        admins - admin { return [dict create kind affiliation affiliation admin] }
        members - member { return [dict create kind affiliation affiliation member] }
        none { return [dict create kind affiliation affiliation none] }
        hats {
            if {$target eq ""} { return "" }
            return [dict create kind hat hat $target]
        }
    }
    return ""
}

# A mention of JID: an occupant JID of this room by its nick, a person by
# their bare JID (the mid of an XMPP member).
proc ::tacky::xmpp::mucservice::MentionJid {k j} {
    if {![jid valid $j]} { return "" }
    set room [RoomOf $k]
    if {[Bare $j] eq $room} {
        set nick [jid resource $j]
        if {$nick eq ""} { return "" }
        set mid [RGet $k [list nicks [Fold $nick]]]
        # no occupant by that nick: the backend may know it (room-wide nicks)
        if {$mid eq ""} { return [dict create kind user nick $nick] }
        return [dict create kind user mid $mid]
    }
    set b [Bare $j]
    if {$b eq ""} { return "" }
    dict create kind user mid $b
}

# %XX escapes of an xmpp: URI's path undone (RFC 5122).
proc ::tacky::xmpp::mucservice::UriUnescape {s} {
    set bytes [encoding convertto utf-8 $s]
    set out ""
    set n [string length $bytes]
    for {set i 0} {$i < $n} {incr i} {
        set c [string index $bytes $i]
        set hex [string range $bytes [expr {$i + 1}] [expr {$i + 2}]]
        if {$c eq "%" && [string length $hex] == 2 && [string is xdigit -strict $hex]} {
            append out [binary format H2 $hex]
            incr i 2
        } else {
            append out $c
        }
    }
    if {[catch {encoding convertfrom -profile strict utf-8 $out} text]} { return $s }
    return $text
}

# A message to room/nick: a private message (XEP-0045 7.5), when the
# room allows them, to the occupant's sessions.
proc ::tacky::xmpp::mucservice::Private {H k from node} {
    variable NS_USER
    variable NS_OCC
    set room [RoomOf $k]
    set nick [jid resource [Attr $node to]]
    set type [Attr $node type]
    if {$type eq "groupchat"} { Fail bad-request -text "A message to an occupant is not groupchat." }
    set s [RGet $k [list sessions $from]]
    if {$s eq ""} { Fail not-acceptable -text "You are not in this room." }
    Unfinished $H $k $from message
    set info [Info $H $k [Bare $from] message $from]
    set mid [dict get $s mid]
    set role [RGet $k [list occ $mid role]]
    set allow [Getd $info allowpm none]
    set ok [switch -- $allow {
        anyone { expr 1 }
        participants { expr {$role in {participant moderator}} }
        moderators { expr {$role eq "moderator"} }
        default { expr 0 }
    }]
    if {!$ok && ![Judge $H]} { Fail not-acceptable -text "Private messages are not allowed in this room." }
    set target [RGet $k [list nicks [Fold $nick]]]
    if {$target eq ""} { Fail item-not-found -text "No such occupant." }
    set kids [Strip $room [dict get $node children]]
    set out [dict create tag message ns "" body "" tail "" \
        attrs [dict create from $room/[dict get $s nick]] children $kids]
    if {$type ne ""} { dict set out attrs type $type }
    if {[Attr $node id] ne ""} { dict set out attrs id [Attr $node id] }
    dict lappend out children [j x -ns $NS_USER]
    dict lappend out children [j occupant-id -ns $NS_OCC -id [OccupantId $H $room $mid]]
    # the backend's verdict (a remote member is reached through it)
    set probe $out
    dict set probe attrs to $room/[RGet $k [list occ $target nick]]
    V $H post $room $mid pm $probe {*}[Cx $H from $from]
    foreach f [MidSessions $k $target] {
        dict set out attrs to $f
        Send $H $out
    }
}

# A mediated invitation (XEP-0045 7.8.2): relayed from the room once the
# backend took it.
proc ::tacky::xmpp::mucservice::Invite {H k from node} {
    variable NS_USER
    set room [RoomOf $k]
    Unfinished $H $k $from message
    set who [Sender $H $k $from]
    set info [Info $H $k [Bare $from] message $from]
    if {![Judge $H] && ![Getd $info allowinvites 0] && [dict get $who affiliation] ni {owner admin}
            && [dict get $who role] ne "moderator"} {
        Fail forbidden -text "Only moderators may invite to this room."
    }
    variable INVITES_MAX
    set invites [xsearch $node x -ns $NS_USER invite]
    if {[llength $invites] > $INVITES_MAX} {
        Fail policy-violation -text "At most $INVITES_MAX invites in one message."
    }
    foreach i $invites {
        set to [Bare [Attr $i to]]
        if {$to eq ""} { Fail jid-malformed -text "Invite someone by JID." }
    }
    foreach i $invites {
        set to [Bare [Attr $i to]]
        set reason [xsearch $i reason -get body]
        set v [V $H invite $room [dict get $who mid] $to $reason {*}[Cx $H from $from]]
        # the backend may deliver it itself ({relay 0}, {delivered 1}) or name where it goes ({to JID})
        if {[catch {dict size $v}]} { set v {} }
        if {[Bare [AnswerKey $v to]] ne ""} { set to [Bare [dict get $v to]] }
        # the invitee may decline it through the room (to this inviter only)
        Invited $H $room $to [Bare $from]
        if {[dict exists $v relay] && [string is false -strict [dict get $v relay]]} continue
        if {[string is true -strict [AnswerKey $v delivered]]} continue
        set pw [xsearch $node x -ns $NS_USER password -get body]
        # The 1:1 conversation the room carries on (XEP-0045 7.9).
        set continue [lindex [xsearch $i continue] 0]
        set thread [Attr $continue thread]
        Send $H [j message -from $room -to $to {
            j x -ns $NS_USER {
                j invite -from [Bare $from] {
                    if {$reason ne ""} { j reason -body $reason }
                    if {$continue ne ""} { j continue {*}[if {$thread ne ""} {list -thread $thread}] }
                }
                if {$pw ne ""} { j password -body $pw }
            }
            j body -body "[Bare $from] invites you to the room $room[expr {$reason ne "" ? ": $reason" : ""}]"
        }]
    }
}

# INVITEE was invited to ROOM by INVITER (bare JIDs): a decline from it to
# that inviter is relayed, once, within INVITE_TTL seconds; a room keeps the
# INVITED_MAX latest.
proc ::tacky::xmpp::mucservice::Invited {H room invitee inviter} {
    variable Svc
    variable INVITED_MAX
    if {$invitee eq "" || $inviter eq ""} return
    dict set Svc($H) invited $room [list $invitee $inviter] [tacky::clock seconds]
    set d [dict get $Svc($H) invited $room]
    if {[dict size $d] > $INVITED_MAX} {
        dict set Svc($H) invited $room [dict remove $d {*}[lrange [dict keys $d] 0 [expr {[dict size $d] - $INVITED_MAX - 1}]]]
    }
}

# A declined invitation (XEP-0045 7.8.2): to the inviter, from the room,
# only from someone the room invited and to whoever invited them; any other
# is dropped (the room is nobody's relay).
proc ::tacky::xmpp::mucservice::Decline {H k from node} {
    variable NS_USER
    variable Svc
    variable INVITE_TTL
    set room [RoomOf $k]
    set d [lindex [xsearch $node x -ns $NS_USER decline] 0]
    set to [Bare [Attr $d to]]
    if {$to eq ""} { Fail jid-malformed -text "Decline to someone." }
    set key [list invited $room [list [Bare $from] $to]]
    if {![dict exists $Svc($H) {*}$key] || [tacky::clock seconds] - [dict get $Svc($H) {*}$key] > $INVITE_TTL} {
        Log $H debug "$room: a decline from [Bare $from] to $to, who invited nobody of that JID: dropped"
        return
    }
    dict unset Svc($H) {*}$key
    set reason [xsearch $d reason -get body]
    Send $H [j message -from $room -to $to {
        j x -ns $NS_USER {
            j decline -from [Bare $from] {
                if {$reason ne ""} { j reason -body $reason }
            }
        }
    }]
}

# XEP-0425: a moderator retracts message ID for everyone (the room's queue).
proc ::tacky::xmpp::mucservice::Moderate {H req room} {
    set viewer [Bare [Attr $req from]]
    Enqueue [K $H $room $viewer] [list ::tacky::xmpp::mucservice::Moderating $H $room $viewer $req]
}

proc ::tacky::xmpp::mucservice::Moderating {H room viewer req} {
    variable NS_MODERATE
    set k [K $H $room $viewer]
    IqGuard $H $req {
        CheckHold $H $viewer
        if {[jid resource [Attr $req to]] ne ""} { Fail bad-request -text "Moderate at the room." }
        set m [lindex [xsearch $req moderate -ns $NS_MODERATE] 0]
        set id [Attr $m id]
        if {$id eq ""} { Fail bad-request -text "Name the message by the room's stanza-id." }
        set reason [xsearch $m reason -get body]
        set from [Full [Attr $req from]]
        Unfinished $H $k $from message
        set s [RGet $k [list sessions $from]]
        if {$s ne ""} {
            if {![Judge $H] && [RGet $k [list occ [dict get $s mid] role]] ne "moderator"} {
                Fail forbidden -text "Only a moderator in the room may moderate."
            }
            set mid [dict get $s mid]
        } else {
            # a member with no session here: the backend's verdict decides
            # (a right it gives outside presence)
            set mid [dict get [Standing $H $k $from] mid]
        }
        # the author, for the backend to judge the moderator against
        set r [V $H moderate $room $mid $id $reason {*}[Cx $H from $from author [AuthorMid $H $k $id $from]]]
        tacky::xmpp::component reply $H $req
        Tombstone $H $k $id $mid $reason [Getd $r id]
    }
    Tidy $k
}

# The mid that wrote archive id ID, "" unknown: from the recent messages,
# else the backend's `author` (asked only for a -context 1 backend, which
# hears it).
proc ::tacky::xmpp::mucservice::AuthorMid {H k id from} {
    set r [RGet $k [list recent [list s $id]]]
    if {$r ne ""} { return [dict get $r mid] }
    if {![Opt $H -context]} { return "" }
    set a [Call $H author [RoomOf $k] $id {*}[Cx $H from $from]]
    if {![dict get $a ok]} { return "" }
    return [AnswerKey [dict get $a value] mid]
}

# The room's XEP-0425 retraction of ID (by moderator MID, "" the room), to
# the sessions; ARCH the archive id of the moderation itself.
proc ::tacky::xmpp::mucservice::Tombstone {H k id mid reason {arch ""}} {
    variable NS_RETRACT
    variable NS_MODERATE
    variable NS_OCC
    variable NS_SID
    variable NS_FALLBACK
    set room [RoomOf $k]
    set by $room
    if {$mid ne ""} {
        set n [RGet $k [list occ $mid nick]]
        if {$n ne ""} { set by $room/$n }
    }
    set m [j message -type groupchat -from $room -id retract-$id {
        j retract -ns $NS_RETRACT -id $id {
            j moderated -ns $NS_MODERATE -by $by {
                if {$mid ne ""} { j occupant-id -ns $NS_OCC -id [OccupantId $H $room $mid] }
            }
            if {$reason ne ""} { j reason -body $reason }
        }
        j fallback -ns $NS_FALLBACK -for $NS_RETRACT
        j body -body "This message was retracted by a moderator."
        if {$arch ne ""} { j stanza-id -ns $NS_SID -by $room -id $arch }
    }]
    RecentForget $k $id
    Deliver $H $k $m
}

# Message ID (an archive or a client id) no longer remembered.
proc ::tacky::xmpp::mucservice::RecentForget {k id} {
    set r [RGet $k recent]
    if {$r eq ""} return
    RSet $k recent [dict filter $r script {key v} { expr {[lindex $key end] ne $id} }]
}

# -- notifies -------------------------------------------------------------------------

# A message from outside XMPP: from room/<MID's nick>, its author an
# occupant first.
proc ::tacky::xmpp::mucservice::Relay {H k mid stanza opts} {
    variable NS_OCC
    variable NS_SID
    variable NS_NICK
    variable NS_DELAY
    if {[dict size [RGet $k sessions]] == 0} { Forget $k; return }
    set room [RoomOf $k]
    if {$mid eq ""} {
        # the room's own message (a service notice): from the bare room JID,
        # no occupant, in the room's order
        set kids [Strip $room [Getd $stanza children] 1]
        set out [dict create tag message ns "" body "" tail "" \
            attrs [dict create type groupchat from $room] children $kids]
        if {[Attr $stanza id] ne ""} { dict set out attrs id [Attr $stanza id] }
        set sid [Getd $opts -id]
        if {$sid ne ""} { dict lappend out children [j stanza-id -ns $NS_SID -by $room -id $sid] }
        set stamp [Getd $opts -stamp]
        if {[::tacky::xmpp::isint $stamp] && [tacky::clock seconds] - $stamp > 30} {
            dict lappend out children [j delay -ns $NS_DELAY -from $room -stamp [Stamp $stamp]]
        }
        Deliver $H $k $out
        return
    }
    set m ""
    if {[Getd $opts -nick] ne ""} {
        set m [dict create mid $mid nick [dict get $opts -nick]]
        foreach f {jid affiliation role hats} {
            if {[dict exists $opts -$f]} { dict set m $f [dict get $opts -$f] }
        }
    }
    if {![Ensure $H $k $mid $m]} {
        Log $H info "$room: message from $mid, who is no occupant: dropped"
        return
    }
    set nick [RGet $k [list occ $mid nick]]
    set oid [OccupantId $H $room $mid]
    # the backend's own XEP-0172 nick (a post's signature) is kept; the
    # author's room nick is added only when it gave none
    set kids [Strip $room [Getd $stanza children] 1]
    set out [dict create tag message ns "" body "" tail "" \
        attrs [dict create type groupchat from $room/$nick] children $kids]
    if {[Attr $stanza id] ne ""} { dict set out attrs id [Attr $stanza id] }
    dict lappend out children [j occupant-id -ns $NS_OCC -id $oid]
    if {[llength [xsearch $stanza body]] && ![llength [xsearch $stanza nick -ns $NS_NICK]]} {
        dict lappend out children [j nick -ns $NS_NICK -body $nick]
    }
    set sid [Getd $opts -id]
    if {$sid ne ""} { dict lappend out children [j stanza-id -ns $NS_SID -by $room -id $sid] }
    set stamp [Getd $opts -stamp]
    if {[::tacky::xmpp::isint $stamp] && [tacky::clock seconds] - $stamp > 30} {
        dict lappend out children [j delay -ns $NS_DELAY -from $room -stamp [Stamp $stamp]]
    }
    Recent $k c [Attr $stanza id] $mid $oid
    Recent $k s $sid $mid $oid
    Deliver $H $k $out "" $mid
}

# The backend's answer to a post it held ({pending TOKEN}): reflected
# with its archive id, or the sender's message bounced with its refusal.
proc ::tacky::xmpp::mucservice::Posted {H k token opts} {
    set p [RGet $k [list pending $token]]
    if {$p eq ""} {
        Log $H info "[RoomOf $k]: posted $token, which is pending no more"
        return
    }
    RUnset $k [list pending $token]
    set cond [Getd $opts -condition]
    if {$cond ne ""} {
        if {![dict exists $::tacky::xmpp::fail::Conditions $cond]} { set cond undefined-condition }
        Bounce $H [dict get $p node] $cond [Getd $opts -text] [Getd $opts -type] [Getd $opts -uri] \
            [AppNode [Getd $opts -app]]
        return
    }
    dict with p {}
    Reflect $H $k $out $node $mid $oid $kind $nick [Getd $opts -id]
}

proc ::tacky::xmpp::mucservice::SubjectChanged {H k text nick} {
    if {[dict size [RGet $k sessions]] == 0} { Forget $k; return }
    RSet $k [list info subject] $text
    RSet $k [list info subject_nick] $nick
    set room [RoomOf $k]
    set from [expr {$nick ne "" ? "$room/$nick" : $room}]
    Deliver $H $k [j message -type groupchat -from $from {
        if {$text eq ""} { j subject } else { j subject -body $text }
    }]
}

# A message gone outside XMPP: moderated (by -moderator MID, or by the
# room), or retracted by its author (-mid).
proc ::tacky::xmpp::mucservice::Retracted {H k id opts} {
    variable NS_RETRACT
    variable NS_OCC
    variable NS_FALLBACK
    if {[dict size [RGet $k sessions]] == 0} { Forget $k; return }
    set author [Getd $opts -mid]
    if {$author eq ""} {
        Tombstone $H $k $id [Getd $opts -moderator] [Getd $opts -reason]
        return
    }
    if {![Ensure $H $k $author]} return
    set room [RoomOf $k]
    set m [j message -type groupchat -from $room/[RGet $k [list occ $author nick]] -id retract-$id {
        j retract -ns $NS_RETRACT -id $id
        j occupant-id -ns $NS_OCC -id [OccupantId $H $room $author]
        j fallback -ns $NS_FALLBACK -for $NS_RETRACT
        j body -body "This message was retracted."
    }]
    RecentForget $k $id
    Deliver $H $k $m "" $author
}
