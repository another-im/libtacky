# XEP-0317 Hats (version 0.3.1, 2025-08-18), since 1.2.0 (a skeleton since
# 1.1.6). The occupants' hats are read from their presence into
# Occupant.hats wherever the room advertises urn:xmpp:hats:0 (muc.tcl's
# Shown: anywhere else a <hats/> is the occupant's own word, which a room
# relays as it came, and is dropped); the room's commands (muc hats,
# assigned_hats, create_hat, destroy_hat, assign_hat, unassign_hat) run
# through the adhoc module, these procs building and reading their forms.
# Nothing is advertised: a client wears hats, it does not offer them.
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
#                                          a hue not a number in [0, 360) reads "";
#                                          one per uri (the first), at most 32
#   ::tacky::hats::build HATS           -> the <hats/> node of such a list
#   ::tacky::hats::wire HATS            -> HATS as the wire's Hat objects: lang
#                                          dropped, an empty hue left out
#   ::tacky::hats::hash ROOMINFO        -> hats#hash from a room's muc#roominfo
#                                          form (a parsed ::tacky::forms dict),
#                                          "" when absent
#   ::tacky::hats::node NAME            -> the command node of NAME (list,
#                                          list-assigned, create, destroy,
#                                          assign, unassign)
#   ::tacky::hats::command ROOM NAME ?VALUES?
#                                       -> the <iq type='set'> running command
#                                          NAME on ROOM; with VALUES
#                                          ({hats#var value ..}) its submit
#                                          form goes along
#   ::tacky::hats::fill FORM VALUES     -> the room's command FORM (a parsed
#                                          dict) filled with VALUES, a field the
#                                          form lacks added as text-single;
#                                          hats#uri goes into a form's `hat`
#                                          selection where it has no hats#uri
#                                          (ejabberd's assign, unassign, destroy)
#   ::tacky::hats::parse_form FORM      -> the hats of a `list` or
#                                          `list-assigned` result form (a parsed
#                                          dict), each with `jid` too for
#                                          list-assigned
#   ::tacky::hats::parse_list COMMAND   -> the same, from the iq or its <command/>
#   ::tacky::hats::Hue V                -> V when a hue angle in [0, 360), else ""

namespace eval ::tacky {}
namespace eval ::tacky::hats {
    variable NS urn:xmpp:hats:0
    variable NS_COMMANDS http://jabber.org/protocol/commands
    variable FORM_TYPE urn:xmpp:hats:commands
    variable NODE_PREFIX urn:xmpp:hats:commands:
    variable Commands {list list-assigned create destroy assign unassign}
    # The most hats read from one presence (a room's word, but bounded).
    variable MAX 32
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
    variable MAX
    set out {}
    foreach hats [xsearch $presence hats -ns $NS] {
        foreach hat [xsearch $hats hat] {
            if {[llength $out] >= $MAX} break
            set a [dict get $hat attrs]
            set uri [dict getdef $a uri ""]
            set title [dict getdef $a title ""]
            if {$uri eq "" || $title eq ""} continue
            # One hat once: the same URI again (its title in another
            # xml:lang, §3.1) is the same hat.
            if {[info exists seen($uri)]} continue
            set seen($uri) 1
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

proc ::tacky::hats::node {name} {
    variable NODE_PREFIX
    variable Commands
    if {$name ni $Commands} { error "node: no hats command \"$name\"" }
    return $NODE_PREFIX$name
}

proc ::tacky::hats::wire {hats} {
    lmap h $hats {
        set w [dict create uri [dict get $h uri] title [dict get $h title]]
        if {[dict getdef $h hue ""] ne ""} { dict set w hue [dict get $h hue] }
        if {[dict getdef $h jid ""] ne ""} { dict set w jid [dict get $h jid] }
        set w
    }
}

proc ::tacky::hats::fill {form values} {
    set have [lmap f [dict get $form fields] {dict get $f var}]
    set fields [dict get $form fields]
    # ejabberd's forms pick the hat in a list-single field `hat` (the
    # XEP's selection form) where the submission example says hats#uri:
    # the URI goes where the room's form asks for it.
    if {[dict exists $values hats#uri] && "hats#uri" ni $have && "hat" in $have} {
        dict set values hat [dict get $values hats#uri]
        dict unset values hats#uri
    }
    foreach {var value} $values {
        if {$var ni $have} {
            lappend fields [dict create var $var type text-single label "" \
                required 0 desc "" value {}]
        }
    }
    dict set form fields $fields
    ::tacky::forms::apply $form $values
}

proc ::tacky::hats::parse_list {node} {
    variable NS_COMMANDS
    if {[dict get $node tag] ne "command" || [dict get $node ns] ne $NS_COMMANDS} {
        set node [lindex [xsearch $node command -ns $NS_COMMANDS] 0]
        if {$node eq ""} { return {} }
    }
    set x [lindex [xsearch $node x -ns jabber:x:data] 0]
    if {$x eq ""} { return {} }
    parse_form [::tacky::forms::parse $x]
}

proc ::tacky::hats::parse_form {form} {
    if {$form eq ""} { return {} }
    set out {}
    foreach row [dict getdef $form items {}] {
        set r {}
        foreach f $row { dict set r [dict get $f var] [lindex [dict get $f value] 0] }
        set uri [dict getdef $r hats#uri ""]
        set title [dict getdef $r hats#title ""]
        if {$uri eq ""} continue
        if {$title eq ""} { set title $uri }
        set hat [dict create uri $uri title $title hue [Hue [dict getdef $r hats#hue ""]]]
        if {[dict getdef $r hats#jid ""] ne ""} { dict set hat jid [dict get $r hats#jid] }
        lappend out $hat
    }
    return $out
}
