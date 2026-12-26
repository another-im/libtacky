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
    if {![::tacky::xmpp::isdecimal $v] || $v < 0 || $v >= 360} { return "" }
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

# The room module's part `hatverbs`: the room's XEP-0050 commands run for a host.

tacky::type tacky_muc_hatverbs {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    # -- XEP-0317 Hats (since 1.2.0) ---------------------------------------
    #
    # Each runs one of the room's XEP-0050 commands
    # urn:xmpp:hats:commands:<name> through the adhoc module (hats.tcl
    # builds and reads the forms): hats lists the hats the room has
    # (`list`), assigned_hats who wears which (`list-assigned`), create_hat
    # makes or updates one (`create`), destroy_hat removes one from the
    # room and everyone (`destroy`), assign_hat and unassign_hat put one on
    # a JID or take it off. A command is executed bare first; a room that
    # answers with a form (ejabberd's two-stage commands) gets it back
    # filled, with the session id it gave. The four that change something
    # answer the room's note, "" when it gives none. A refusal (not an
    # admin or owner, a room without hats) reaches -onerror in words.

    method hats {args} {
        $self HatsCommand $args list {}
    }

    method assigned_hats {args} {
        $self HatsCommand $args list-assigned {}
    }

    method create_hat {args} {
        set values [list hats#uri [dict get $args -uri] hats#title [dict get $args -title]]
        if {[dict exists $args -hue] && [dict get $args -hue] ne ""} {
            set hue [::tacky::hats::Hue [dict get $args -hue]]
            if {$hue eq ""} { error "muc create_hat: -hue is a hue angle, 0 to 360" }
            lappend values hats#hue $hue
        }
        $self HatsCommand $args create $values
    }

    method destroy_hat {args} {
        $self HatsCommand $args destroy [list hats#uri [dict get $args -uri]]
    }

    method assign_hat {args} {
        $self HatsCommand $args assign [list hats#jid [jid norm [jid bare [dict get $args -user]]] \
            hats#uri [dict get $args -uri]]
    }

    method unassign_hat {args} {
        $self HatsCommand $args unassign [list hats#jid [jid norm [jid bare [dict get $args -user]]] \
            hats#uri [dict get $args -uri]]
    }

    method HatsCommand {argv name values} {
        array set opts {-command "" -onerror ""}
        array set opts $argv
        set room [jid norm $opts(-jid)]
        if {![jid valid $room] || [jid resource $room] ne ""} {
            error "muc: -jid is a room's bare JID"
        }
        # Who hears a refusal (HatsRefused): the method's name beside the
        # caller's two callbacks.
        set method [dict get {list hats list-assigned assigned_hats create create_hat
            destroy destroy_hat assign assign_hat unassign unassign_hat} $name]
        set onerror [list $method $opts(-command) $opts(-onerror)]
        $client adhoc execute -jid $room -node [::tacky::hats::node $name] -action execute \
            -command [mymethod OnHatsStage $room $name $values 0 $opts(-command) $onerror] \
            -onerror [mymethod HatsRefused $onerror]
    }

    method OnHatsStage {room name values submitted command onerror stage} {
        set status [dict get $stage status]
        # A listing shown while the session is still open is the answer.
        if {$status eq "executing" && $name in {list list-assigned}
                && [dict get $stage form] ne ""
                && [dict get $stage form type] eq "result"} {
            set status completed
        }
        if {$status eq "executing" && !$submitted} {
            # The room's form for this command: filled and sent back.
            set action [if {"complete" in [dict get $stage actions]} {
                string cat complete
            } else {
                dict get $stage default
            }]
            set ex [list -jid $room -node [::tacky::hats::node $name] \
                -sessionid [dict get $stage sessionid] -action $action]
            if {[dict get $stage form] ne ""} {
                lappend ex -form [::tacky::hats::fill [dict get $stage form] $values]
            } else {
                lappend ex -values $values
            }
            $client adhoc execute {*}$ex \
                -command [mymethod OnHatsStage $room $name $values 1 $command $onerror] \
                -onerror [mymethod HatsRefused $onerror]
            return
        }
        if {$status ne "completed"} {
            $self HatsRefused $onerror "The room did not complete the hats command ($status)"
            return
        }
        foreach n [dict get $stage notes] {
            if {[dict get $n type] eq "error"} {
                $self HatsRefused $onerror [dict get $n text]
                return
            }
        }
        if {$name eq "destroy"} {
            $muc HatGone $room [dict get $values hats#uri]
        }
        if {$name in {list list-assigned}} {
            set out [::tacky::hats::wire [::tacky::hats::parse_form [dict get $stage form]]]
        } else {
            set out [join [lmap n [dict get $stage notes] {dict get $n text}] "\n"]
        }
        if {$command ne ""} { {*}$command $out }
    }

    # A hats command's refusal reaches -onerror; with a -command and no
    # -onerror it is an error <MethodError>, as a synchronous error of the
    # call would be, so a caller waiting on -command hears of it (a room
    # without XEP-0317 left it waiting).
    method HatsRefused {who text} {
        lassign $who method command onerror
        if {$onerror ne ""} {
            {*}$onerror $text
        } elseif {$command ne ""} {
            set acc [jid norm [jid bare [$client cget -jid]]]
            tacky emit error <MethodError> -module muc -method $method \
                -message $text -errorinfo $text -acc $acc
        } else {
            jlog warn "muc $method: $text"
        }
    }
}

namespace eval ::tacky_muc_hatverbs { namespace path [list ::tacky_muc {*}[namespace path]] }
