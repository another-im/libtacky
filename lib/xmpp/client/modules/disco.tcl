# taco_disco - XEP-0030 Service Discovery on demand, for the front end.
#
# The search module walks the domain once and keeps the services; caps keeps
# the server's own features. This is the plain question a client asks about
# any one entity when it wants to know more -- what a gateway is, what a
# room offers, what a service lists under a node (a gateway's commands, its
# rooms) -- answered as data and never cached, so a screen that asks again
# sees what the entity says now.
#
#   tacky disco info -acc $acc -jid $jid ?-node $node? -command $cb ?-onerror $ecb?
#       {identities {{category C type T name N lang L} ...} features {var ...}
#        forms {<form dict> ...}}
#       Identities in the entity's order (lang is the xml:lang, "" when the
#       identity has none: an entity may name itself once per language),
#       features sorted, and forms the XEP-0128 extended information -- each
#       <x jabber:x:data/> as form.tcl parses it, its FORM_TYPE among the
#       fields -- in the entity's order. (The wire name is
#       `disco info`; snit reserves `info`, so client.tcl delegates it to
#       `describe`.)
#   tacky disco items -acc $acc -jid $jid ?-node $node? -command $cb ?-onerror $ecb?
#       {{jid J name N node X} ...}, in the entity's order; `name` and `node`
#       are "" when the item has none. A gateway's item list is the user's
#       chats there (XEP-0100); a node it does not
#       have is item-not-found, an entity that lists nothing at all answers
#       feature-not-implemented (XEP-0030 3.2). Both mean "nothing here" to a
#       browser, so they are an empty list to -command, with the condition
#       reported as
#         tacky listen disco <Empty> -acc $acc
#             -jid J -node N -condition C
#       and in the log. Any other refusal goes to -onerror.
#       A paged answer (XEP-0059: a <set/> with a <last/> short of its
#       <count/>) is followed page by page, up to MAX_PAGES, and -command
#       hears the whole list. A listing that breaks off -- a later page
#       refused, or too many pages -- hands -command what came and says so:
#         tacky listen disco <Truncated> -acc $acc
#             -jid J -node N -received K -count C -reason R
#       (count "" when the entity gave none; reason the stanza condition
#       or too-many-pages).
#   A refusal reaches -onerror as the server's text, or the fallback with
#   the stanza condition in parentheses.

snit::type taco_disco {
    variable client

    option -client -readonly yes

    typevariable NS_ITEMS http://jabber.org/protocol/disco#items
    typevariable NS_INFO  http://jabber.org/protocol/disco#info

    constructor args {
        $self configurelist $args
        set client $options(-client)
    }

    method describe {args} {
        array set opts {-command "" -onerror "" -node ""}
        array set opts $args
        set nodeAttr {}
        if {$opts(-node) ne ""} { set nodeAttr [list -node $opts(-node)] }
        $client iq request -type get -to [dict get $args -jid] \
            -payload [j query -ns $NS_INFO {*}$nodeAttr] \
            -command [mymethod OnInfo $opts(-command) $opts(-onerror)]
    }

    method OnInfo {command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            $self Fail $onerror $stanza "The entity did not describe itself"
            return
        }
        set query [xsearch $stanza query -ns $NS_INFO -get node]
        set identities {}
        set features {}
        set forms {}
        if {$query ne ""} {
            xsearch $query identity -script i {
                lappend identities [dict create \
                    category [xsearch $i -get @category] \
                    type [xsearch $i -get @type] \
                    name [xsearch $i -get @name] \
                    lang [XmlLang $i]]
            }
            set features [lsort [xsearch $query feature -gather @var]]
            foreach x [xsearch $query x -ns jabber:x:data] {
                lappend forms [::tacky::forms::parse $x]
            }
        }
        if {$command ne ""} {
            {*}$command [dict create identities $identities features $features forms $forms]
        }
    }

    # A node's xml:lang: the wire spells it in the XML namespace, a node
    # built here as the plain name.
    proc XmlLang {node} {
        set attrs [dict get $node attrs]
        foreach key {{http://www.w3.org/XML/1998/namespace lang} xml:lang} {
            if {[dict exists $attrs $key]} { return [dict get $attrs $key] }
        }
        return ""
    }

    # Pages of a paged listing (XEP-0059) are followed to the end, at most
    # MAX_PAGES of them: an entity that answers with a <set/> whose <last/>
    # leaves items still to come is asked again after that <last/>.
    typevariable MAX_PAGES 50

    method items {args} {
        array set opts {-command "" -onerror "" -node ""}
        array set opts $args
        $self collect [dict get $args -jid] $opts(-node) $opts(-command) $opts(-onerror)
    }

    # The Tcl side of `disco items`, for a module that walks a listing too
    # (search's domain walk): every page, then {*}$command $items. With
    # announce 0 an empty listing is not reported as <Empty>: the walk is
    # the module's, not the host's.
    method collect {jid node command onerror {announce 1}} {
        $self ItemsPage $jid $node $command $onerror {} {} 1 $announce
    }

    method ItemsPage {jid node command onerror have after page {announce 1}} {
        set nodeAttr {}
        if {$node ne ""} { set nodeAttr [list -node $node] }
        $client iq request -type get -to $jid \
            -payload [j query -ns $NS_ITEMS {*}$nodeAttr {
                if {$after ne ""} { j #as-is [::tacky::rsm::request -after $after] }
            }] \
            -command [mymethod OnItems $jid $node $command $onerror $have $after $page $announce]
    }

    # The conditions that mean an empty listing rather than a failure.
    typevariable EMPTY_CONDITIONS {item-not-found feature-not-implemented}

    method OnItems {jid node command onerror have after page announce stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set err [stanza_error $stanza]
            if {$page > 1} {
                # A later page failed: what came is kept, and said to be short.
                $self Truncated $jid $node $have "" [dict get $err condition] $command
                return
            }
            if {[dict get $err condition] ni $EMPTY_CONDITIONS} {
                $self Fail $onerror $stanza "The entity lists nothing"
                return
            }
            jlog debug "disco items $jid[expr {$node ne "" ? " node $node" : ""}]: [dict get $err condition], listing nothing"
            if {$announce} {
                $client emit disco <Empty> -jid $jid -node $node -condition [dict get $err condition]
            }
            if {$command ne ""} { {*}$command {} }
            return
        }
        set query [xsearch $stanza query -ns $NS_ITEMS -get node]
        set got 0
        if {$query ne ""} {
            xsearch $query item -script it {
                set ij [xsearch $it -get @jid]
                if {$ij eq ""} continue
                incr got
                lappend have [dict create jid $ij \
                    name [xsearch $it -get @name] node [xsearch $it -get @node]]
            }
        }
        set rsm [expr {$query eq "" ? {} : [::tacky::rsm::parse $query]}]
        # More to come: a <last/> that moves on, and a page that brought
        # something (a responder repeating itself would loop for ever).
        if {[::tacky::rsm::more $rsm [llength $have]] && $got > 0
                && [dict get $rsm last] ne $after} {
            if {$page >= $MAX_PAGES} {
                $self Truncated $jid $node $have [dict get $rsm count] too-many-pages $command
                return
            }
            $self ItemsPage $jid $node $command $onerror $have [dict get $rsm last] \
                [expr {$page + 1}] $announce
            return
        }
        if {$command ne ""} { {*}$command $have }
    }

    # A listing that could not be read to its end: the items that came, and
    # disco <Truncated> so a browser does not take them for all of it.
    method Truncated {jid node have count reason command} {
        jlog warn "disco items $jid: listing cut short after [llength $have] items ($reason)"
        $client emit disco <Truncated> -jid $jid -node $node \
            -received [llength $have] -count $count -reason $reason
        if {$command ne ""} { {*}$command $have }
    }

    method Fail {onerror stanza fallback} {
        set text $fallback
        if {$stanza ne ""} {
            set err [stanza_error $stanza]
            if {[dict get $err text] ne ""} {
                set text [dict get $err text]
            } elseif {[dict get $err condition] ne "unknown"} {
                set text "$fallback ([dict get $err condition])"
            }
        }
        if {$onerror ne ""} { {*}$onerror $text }
    }
}
