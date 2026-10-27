# XEP-0317 Hats (version 0.3.1, 2025-08-18): a skeleton since 1.1.6.
# Nothing here is called by the client: occupants' hats are not read
# (Occupant.hats stays unset), the wire methods (muc hats, assigned_hats,
# create_hat, destroy_hat, assign_hat, unassign_hat) answer "not
# implemented" (muc.tcl, reserved.tcl), nothing is sent and urn:xmpp:hats:0
# is not advertised. These are the builders and parsers of the spec's wire
# shapes, for the implementation to come.
#
# A hat is a named role beyond MUC's own, worn by an occupant: a <hat/>
# with a `uri` (its identity), a `title` to show, an optional `hue` (a
# XEP-0392 hue angle, 0 to 360) and xml:lang, inside a
# <hats xmlns='urn:xmpp:hats:0'/> of the occupant's presence. A room that
# has them says urn:xmpp:hats:0 in its disco#info and the hash of its hat
# list as muc#roominfo's hats#hash. They are listed, made, destroyed,
# assigned and unassigned through XEP-0050 commands on the room, nodes
# urn:xmpp:hats:commands:<name>, the forms of FORM_TYPE urn:xmpp:hats:commands.
#
#   ::tacky::hats::parse PRESENCE       -> the hats an occupant wears, a list of
#                                          {uri U title T hue H lang L}; a hat
#                                          with no uri or no title is left out,
#                                          a hue not a number in [0, 360) reads ""
#   ::tacky::hats::build HATS           -> the <hats/> node of such a list
#   ::tacky::hats::hash ROOMINFO        -> hats#hash from a room's muc#roominfo
#                                          form (a parsed ::tacky::forms dict),
#                                          "" when absent
#   ::tacky::hats::command ROOM NAME ?VALUES?
#                                       -> the <iq type='set'> running command
#                                          NAME (list, list-assigned, create,
#                                          destroy, assign, unassign) on ROOM;
#                                          with VALUES ({hats#var value ..})
#                                          its submit form goes along
#   ::tacky::hats::parse_list COMMAND   -> the hats of a `list` or
#                                          `list-assigned` result (the iq or
#                                          its <command/>), each with `jid`
#                                          too for list-assigned
#
# State hook, empty until the implementation: the room's hat list kept
# under its hash, so a room whose hash is unchanged is not asked again.
#
#   ::tacky::hats::cached ACC ROOM HASH   -> "" (nothing is kept yet)
#   ::tacky::hats::keep ACC ROOM HASH HATS   no-op

namespace eval ::tacky {}
namespace eval ::tacky::hats {
    variable NS urn:xmpp:hats:0
    variable NS_COMMANDS http://jabber.org/protocol/commands
    variable FORM_TYPE urn:xmpp:hats:commands
    variable NODE_PREFIX urn:xmpp:hats:commands:
    variable Commands {list list-assigned create destroy assign unassign}
    # xml:lang as the stream core's reader keys it (the XML namespace and
    # the local name); a node built here carries it as plain xml:lang.
    variable XML_LANG {http://www.w3.org/XML/1998/namespace lang}
}

proc ::tacky::hats::Lang {attrs} {
    variable XML_LANG
    if {[dict exists $attrs $XML_LANG]} { return [dict get $attrs $XML_LANG] }
    dict getdef $attrs xml:lang ""
}

proc ::tacky::hats::Hue {v} {
    if {![string is double -strict $v] || $v < 0 || $v >= 360} { return "" }
    return $v
}

proc ::tacky::hats::parse {presence} {
    variable NS
    set out {}
    foreach hats [xsearch $presence hats -ns $NS] {
        foreach hat [xsearch $hats hat] {
            set a [dict get $hat attrs]
            set uri [dict getdef $a uri ""]
            set title [dict getdef $a title ""]
            if {$uri eq "" || $title eq ""} continue
            lappend out [dict create uri $uri title $title \
                hue [Hue [dict getdef $a hue ""]] lang [Lang $a]]
        }
    }
    return $out
}

proc ::tacky::hats::build {hats} {
    variable NS
    j hats -ns $NS {
        foreach h $hats {
            set opts [list -uri [dict get $h uri] -title [dict get $h title]]
            if {[dict getdef $h hue ""] ne ""} { lappend opts -hue [dict get $h hue] }
            if {[dict getdef $h lang ""] ne ""} { lappend opts @xml:lang [dict get $h lang] }
            j hat {*}$opts
        }
    }
}

proc ::tacky::hats::hash {roominfo} {
    foreach f [dict getdef $roominfo fields {}] {
        if {[dict get $f var] eq "hats#hash"} {
            return [lindex [dict get $f value] 0]
        }
    }
    return ""
}

proc ::tacky::hats::command {room name {values {}}} {
    variable NS_COMMANDS
    variable FORM_TYPE
    variable NODE_PREFIX
    variable Commands
    if {$name ni $Commands} { error "command: no hats command \"$name\"" }
    j iq -type set -to $room {
        j command -ns $NS_COMMANDS -action execute -node $NODE_PREFIX$name {
            if {[llength $values]} {
                j x -ns jabber:x:data -type submit {
                    j field -type hidden -var FORM_TYPE { j value -body $FORM_TYPE }
                    foreach {var value} $values {
                        j field -var $var { j value -body $value }
                    }
                }
            }
        }
    }
}

proc ::tacky::hats::parse_list {node} {
    variable NS_COMMANDS
    if {[dict get $node tag] ne "command" || [dict get $node ns] ne $NS_COMMANDS} {
        set node [lindex [xsearch $node command -ns $NS_COMMANDS] 0]
        if {$node eq ""} { return {} }
    }
    set x [lindex [xsearch $node x -ns jabber:x:data] 0]
    if {$x eq ""} { return {} }
    set form [::tacky::forms::parse $x]
    set out {}
    foreach row [dict getdef $form items {}] {
        set r {}
        foreach f $row { dict set r [dict get $f var] [lindex [dict get $f value] 0] }
        set uri [dict getdef $r hats#uri ""]
        set title [dict getdef $r hats#title ""]
        if {$uri eq ""} continue
        set hat [dict create uri $uri title $title hue [Hue [dict getdef $r hats#hue ""]]]
        if {[dict exists $r hats#jid]} { dict set hat jid [dict get $r hats#jid] }
        lappend out $hat
    }
    return $out
}

proc ::tacky::hats::cached {acc room hash} { return "" }
proc ::tacky::hats::keep {acc room hash hats} {}
