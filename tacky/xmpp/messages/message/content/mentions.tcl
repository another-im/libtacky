# XEP-0513 Explicit Mentions: read in its two forms, and written, XEP-0372's
# <reference/> beside it.

# The XEP-0513 <mention/>s of a message (urn:xmpp:mentions:0), as Mention
# dicts indexing the body we keep (begin, end, uri "", kind, and jid,
# occupant_id, role, affiliation or hat, noping and active where set),
# their offsets moved past the fallback spans as ParseMentions moves a
# reference's. Two forms are read:
#   0.1.1 (what we send): XEP-0394 markup, <markup
#     xmlns='urn:xmpp:markup:0'><span start end><mention type target
#     active/></span></markup>, the span the mention's (several mentions
#     may share one). `type` is urn:xmpp:mentions:0# and #occupant (target
#     the occupant id: kind user), #channel (kind everyone), #moderators,
#     #participants, #visitors (kind role), #owners, #admins, #members,
#     #none (kind affiliation) or #hats (target the hat's uri: kind hat);
#     a target where its type names none, none where it needs one, or a
#     type of another name is no mention. active='true' (or '1') is active.
#   0.1.0: <mention begin end occupantid|jid|mentions> under the message,
#     its offsets a hint (begin 0 and end 0 without them), <noping/> and
#     <active/> children; a person by occupantid, else by jid (a room's
#     room@service/nick goes to uri: it is an occupant, not a person's
#     JID); a group by `mentions`, its uri naming this room or nothing.
# A group is read only in a room ($room, "" outside one). One whose span is
# not a range of the body or falls in a stripped span is left out. A 0.1.0
# mention naming what a 0.1.1 one over the same span names is that one
# (a sender of both forms). More than 64 of either form is a message
# mentioning everyone it can, and none of them are read.
proc ParseExplicitMentions {msgNode wireBody fbRanges room} {
    set len [string length $wireBody]
    # {el start end form}: 0.1.1's spans first (what a reader of both
    # forms would find first), then 0.1.0's.
    set items {}
    set markup [lindex [xsearch $msgNode markup -ns urn:xmpp:markup:0] 0]
    if {$markup ne ""} {
        foreach span [xsearch $markup span] {
            set start [content::markup_attr $span start]
            set end [content::markup_attr $span end]
            foreach el [xsearch $span mention -ns urn:xmpp:mentions:0] {
                lappend items [list $el $start $end 1]
            }
        }
    }
    foreach el [xsearch $msgNode mention -ns urn:xmpp:mentions:0] {
        lappend items [list $el [xsearch $el -get @begin] [xsearch $el -get @end] 0]
    }
    set n11 [llength [lsearch -all -index 3 $items 1]]
    if {$n11 > 64 || [llength $items] - $n11 > 64} { return {} }
    set out {}
    # MentionSameKey -> index in $out of a 0.1.1 mention.
    set seen [dict create]
    foreach item $items {
        lassign $item el b e v11
        if {!$v11 && $b eq "" && $e eq ""} {
            set nb 0
            set ne 0
        } else {
            if {![::tacky::xmpp::isint $b] || ![::tacky::xmpp::isint $e]
                    || $b < 0 || $e <= $b || $e > $len} continue
            set nb [reply::map_offset $fbRanges $b]
            set ne [reply::map_offset $fbRanges [expr {$e - 1}]]
            if {$nb < 0 || $ne < 0} continue
            incr ne
        }
        set m [dict create begin $nb end $ne uri ""]
        if {$v11} {
            set m [MentionOfType $m [xsearch $el -get @type] [xsearch $el -get @target] $room]
            if {$m eq ""} continue
            if {[string tolower [xsearch $el -get @active]] in {true 1}} { dict set m active 1 }
            if {[dict get $m kind] in {user everyone role}} {
                dict set seen [MentionSameKey $m] [llength $out]
            }
            lappend out $m
            continue
        }
        set group [xsearch $el -get @mentions]
        if {$group ne ""} {
            if {$room eq "" || ![regexp {^urn:xmpp:mentions:0#([a-z]+)$} $group -> what]} continue
            set uri [xsearch $el -get @uri]
            if {$uri ne "" && ([set uri [MentionUriFromWire $uri]] eq ""
                    || [catch {jid norm [MentionUriJid $uri]} u] || $u ne $room)} continue
            switch -- $what {
                channel     { dict set m kind everyone }
                moderators  { dict set m kind role; dict set m role moderator }
                participants { dict set m kind role; dict set m role participant }
                visitors    { dict set m kind role; dict set m role visitor }
                default     continue
            }
        } else {
            set occ [xsearch $el -get @occupantid]
            set who [xsearch $el -get @jid]
            if {$occ ne ""} {
                dict set m occupant_id $occ
            } elseif {$who ne "" && [jid valid $who]} {
                set bare [jid norm [jid bare $who]]
                if {[jid resource $who] ne "" && $bare eq $room} {
                    dict set m uri xmpp:$bare/[jid resource $who]
                } else {
                    dict set m jid $bare
                }
            } else continue
            dict set m kind user
        }
        if {[llength [xsearch $el noping -ns urn:xmpp:mentions:0]] > 0} { dict set m noping 1 }
        if {[llength [xsearch $el active -ns urn:xmpp:mentions:0]] > 0} { dict set m active 1 }
        # A sender of both forms (MentionNodes, during the move to 0.1.1)
        # says one mention twice: 0.1.0's over the span a 0.1.1 one already
        # names the same way is that one, its modifiers added.
        set key [MentionSameKey $m]
        if {[dict exists $seen $key]} {
            set i [dict get $seen $key]
            set kept [lindex $out $i]
            foreach f {noping active} {
                if {[dict exists $m $f]} { dict set kept $f 1 }
            }
            lset out $i $kept
            continue
        }
        lappend out $m
    }
    return $out
}

# What makes two parsed <mention/>s one (ParseExplicitMentions): the span
# and whom or which group it names.
proc MentionSameKey {m} {
    list [dict get $m begin] [dict get $m end] [dict getdef $m kind ""] \
        [dict getdef $m role ""] [dict getdef $m occupant_id ""]
}

# A XEP-0513 0.1.1 mention's `type` and `target` onto the Mention dict $m,
# or "" for none (ParseExplicitMentions): §4's rule that the target is
# there exactly where the type names one, and groups only in a room.
proc MentionOfType {m type target room} {
    if {![regexp {^urn:xmpp:mentions:0#([a-z]+)$} $type -> what]} { return "" }
    set roles {moderators moderator participants participant visitors visitor}
    set affs {owners owner admins admin members member none none}
    if {$what eq "occupant"} {
        if {$target eq ""} { return "" }
        dict set m kind user
        dict set m occupant_id [string range $target 0 255]
        return $m
    }
    if {$room eq ""} { return "" }
    if {$what eq "hats"} {
        if {$target eq ""} { return "" }
        dict set m kind hat
        dict set m hat [string range $target 0 1023]
        return $m
    }
    if {$target ne ""} { return "" }
    if {$what eq "channel"} {
        dict set m kind everyone
    } elseif {[dict exists $roles $what]} {
        dict set m kind role
        dict set m role [dict get $roles $what]
    } elseif {[dict exists $affs $what]} {
        dict set m kind affiliation
        dict set m affiliation [dict get $affs $what]
    } else {
        return ""
    }
    return $m
}

# The nodes of the mentions a row keeps, their offsets moved $shift code
# points on (the reply quote the wire body starts with): a person's XEP-0372
# <reference type='mention'/>; XEP-0513 0.1.0's <mention/> under the message
# as 0.1.0 has it (begin and end where it marks a span; a
# person by occupantid, else by bare jid, a group by mentions='...#channel'
# or the role's group), which mod_apush, the Matrix gateway and readers of
# 0.1.0 take; and beside
# it the 0.1.1 <mention/> in one XEP-0394 <markup/>, a <span/> per range
# marked: #occupant with the id, #channel, or the role's group. 0.1.1 names
# a person by occupant id alone and cannot say a group that marks no span,
# so those go as 0.1.0's alone. A reader of both takes the two as one
# mention (ParseExplicitMentions).
proc MentionNodes {mentions shift} {
    set out {}
    # span key {begin end} -> the 0.1.1 <mention/>s over it, in order.
    set spans [dict create]
    foreach m $mentions {
        set b [dict get $m begin]
        set e [dict get $m end]
        set hasSpan [expr {$e > $b}]
        set span [expr {$hasSpan ? [list -begin [expr {$b + $shift}] -end [expr {$e + $shift}]] : {}}]
        set kind [dict getdef $m kind ""]
        if {$kind in {"" user}} {
            lappend out [ReferenceNode $m $span]
        }
        set what {}
        switch -- $kind {
            user {
                if {[dict getdef $m occupant_id ""] ne ""} {
                    set who [list -occupantid [dict get $m occupant_id]]
                    set what [list -type urn:xmpp:mentions:0#occupant -target [dict get $m occupant_id]]
                } elseif {[dict getdef $m jid ""] ne ""} {
                    set who [list -jid [dict get $m jid]]
                } else continue
            }
            everyone {
                set who {-mentions urn:xmpp:mentions:0#channel}
                set what {-type urn:xmpp:mentions:0#channel}
            }
            role {
                set who [list -mentions urn:xmpp:mentions:0#[dict get $m role]s]
                set what [list -type urn:xmpp:mentions:0#[dict get $m role]s]
            }
            default  continue
        }
        lappend out [j mention -ns urn:xmpp:mentions:0 {*}$span {*}$who]
        if {$hasSpan && $what ne {}} {
            dict lappend spans [list [expr {$b + $shift}] [expr {$e + $shift}]] \
                [j mention -ns urn:xmpp:mentions:0 {*}$what]
        }
    }
    if {[dict size $spans]} {
        set spanNodes [lmap key [dict keys $spans] {
            lassign $key sb se
            set els [dict get $spans $key]
            j span -start $sb -end $se { foreach el $els { j #as-is $el } }
        }]
        lappend out [j markup -ns urn:xmpp:markup:0 { foreach n $spanNodes { j #as-is $n } }]
    }
    return $out
}
