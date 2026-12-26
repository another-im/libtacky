# room-disco.tcl - part of tacky::xmpp::mucservice (mucservice.tcl): XEP-0030 for
# the service and its rooms. The service's own disco#info stays the
# component's (serve adds conference/text and the muc feature to it); its
# disco#items are the host's own items of the domain, then the backend's
# public rooms, XEP-0059-paged. A room's
# disco#info is the profile every client reads before it joins: identity
# conference/text named by muc#roomconfig_roomname, the features in a
# fixed order, the muc#roominfo form, and whatever the backend adds; its
# disco#items are empty (no occupant listing; ROOMINFO items occupants
# lists them to a session of the room), and the node x-roomuser-item
# names the asker's reserved nick.

namespace eval ::tacky::xmpp::mucservice {
    # The features of every room, before the per-room flags.
    variable ROOM_FEATURES {
        http://jabber.org/protocol/muc
        http://jabber.org/protocol/muc#stable_id
        http://jabber.org/protocol/muc#self-ping-optimization
        http://jabber.org/protocol/disco#info
        urn:xmpp:occupant-id:0
        urn:xmpp:sid:0
        urn:xmpp:mam:2
        urn:xmpp:mam:2#extended
        urn:xmpp:message-moderate:1
        urn:xmpp:message-retract:1
        urn:xmpp:muc:affiliations:1
        vcard-temp
    }
}

proc ::tacky::xmpp::mucservice::DiscoInfo {H req room} {
    variable Svc
    variable NS_DISCO_INFO
    set node [xsearch $req query -ns $NS_DISCO_INFO -get @node]
    if {$node eq "http://jabber.org/protocol/commands" || ($node ne "" && $node ne "x-roomuser-item")} {
        # the room's ad-hoc commands and the rest: the component's, as before serve
        set prev [Getd [dict get $Svc($H) saved] [list iq get $NS_DISCO_INFO]]
        if {$prev ne ""} { tailcall {*}$prev $H $req }
        tacky::xmpp::component error $H $req item-not-found
        return
    }
    Spawn [list ::tacky::xmpp::mucservice::DiscoInfoing $H $req $room $node]
}

proc ::tacky::xmpp::mucservice::DiscoInfoing {H req room node} {
    variable NS_DISCO_INFO
    IqGuard $H $req {
        set from [Full [Attr $req from]]
        set viewer [Bare $from]
        CheckHold $H $viewer
        set k [K $H $room $viewer]
        set info [V $H room $room $viewer {*}[Cx $H purpose disco from $from]]
        set nick [jid resource [Attr $req to]]
        set qattrs [expr {$node ne "" ? [list -node $node] : {}}]
        if {$nick ne ""} {
            # an occupant: nothing to say of it but that it is one
            if {[RGet $k [list nicks [Fold $nick]]] eq ""} { Fail item-not-found }
            tacky::xmpp::component reply $H $req [j query -ns $NS_DISCO_INFO {
                j identity -category client -type pc
            }]
            return
        }
        if {$node eq "x-roomuser-item"} {
            set m [V $H member $room $viewer jid $viewer]
            set n [Getd $m nick]
            tacky::xmpp::component reply $H $req [j query -ns $NS_DISCO_INFO {*}$qattrs {
                if {$n ne ""} { j identity -category conference -type text -name $n }
            }]
            return
        }
        lassign [RoomInfo $H $k $info] identity features forms
        tacky::xmpp::component reply $H $req [j query -ns $NS_DISCO_INFO {
            j identity -category conference -type text {*}[expr {$identity ne "" ? [list -name $identity] : {}}]
            # the backend's own beside it (a room that is a pubsub service too)
            foreach i [Getd $info identities] {
                if {[Getd $i category] eq "" || [Getd $i type] eq ""} continue
                set iattrs [list -category [dict get $i category] -type [dict get $i type]]
                if {[Getd $i name] ne ""} { lappend iattrs -name [dict get $i name] }
                j identity {*}$iattrs
            }
            foreach f $features { j feature -var $f }
            foreach x $forms { j #as-is $x }
        }]
    }
}

# {name features forms} of a room whose info is INFO: the features in the
# fixed order then the backend's, and the muc#roominfo form first.
proc ::tacky::xmpp::mucservice::RoomInfo {H k info} {
    variable ROOM_FEATURES
    set b {{v} { expr {[string is true -strict $v] ? 1 : 0} }}
    set features $ROOM_FEATURES
    lappend features [expr {[apply $b [Getd $info persistent 1]] ? "muc_persistent" : "muc_temporary"}]
    lappend features [expr {[apply $b [Getd $info passwordprotected 0]] ? "muc_passwordprotected" : "muc_unsecured"}]
    lappend features [expr {[apply $b [Getd $info public 1]] ? "muc_public" : "muc_hidden"}]
    lappend features [expr {[apply $b [Getd $info membersonly 0]] ? "muc_membersonly" : "muc_open"}]
    lappend features [expr {[apply $b [Getd $info moderated 0]] ? "muc_moderated" : "muc_unmoderated"}]
    lappend features [expr {[Getd $info anonymity semi] eq "non" ? "muc_nonanonymous" : "muc_semianonymous"}]
    foreach f [lsort -unique [Getd $info features]] {
        if {$f ni $features} { lappend features $f }
    }
    set name [Getd $info name]
    if {$name eq ""} { set name [jid username [RoomOf $k]] }
    set count [Getd $info occupants_count]
    if {![::tacky::xmpp::isint $count]} { set count [dict size [RGet $k occ]] }
    set fields [list \
        [dict create var FORM_TYPE type hidden value [list http://jabber.org/protocol/muc#roominfo]] \
        [dict create var muc#roomconfig_roomname value [list $name]] \
        [dict create var muc#roominfo_description value [list [Getd $info description]]] \
        [dict create var muc#roominfo_subject value [list [Getd $info subject]]] \
        [dict create var muc#roominfo_subjectmod value [list [apply $b [Getd $info changesubject 0]]]] \
        [dict create var muc#roomconfig_changesubject value [list [apply $b [Getd $info changesubject 0]]]] \
        [dict create var muc#roominfo_occupants value [list $count]] \
        [dict create var muc#roomconfig_allowpm value [list [Getd $info allowpm none]]] \
        [dict create var muc#roomconfig_allowinvites value [list [apply $b [Getd $info allowinvites 0]]]] \
        [dict create var muc#roomconfig_whois value [list [expr {[Getd $info anonymity semi] eq "non" ? "anyone" : "moderators"}]]] \
        [dict create var muc#maxhistoryfetch value [list [Getd $info maxhistory [Opt $H -history-max]]]]]
    if {[Getd $info lang] ne ""} {
        lappend fields [dict create var muc#roominfo_lang value [list [Getd $info lang]]]
    }
    if {[llength [Getd $info contacts]]} {
        lappend fields [dict create var muc#roominfo_contactjid type jid-multi value [Getd $info contacts]]
    }
    if {[Getd $info avatar_hash] ne ""} {
        lappend fields [dict create var muc#roominfo_avatarhash type text-multi value [list [Getd $info avatar_hash]]]
    }
    foreach {var v} [Getd $info roominfo] {
        lappend fields [dict create var $var value $v]
    }
    set forms [list [::tacky::forms::offer [dict create type result fields $fields]]]
    foreach f [Getd $info forms] {
        lappend forms [::tacky::forms::offer [dict merge $f {type result}]]
    }
    list $name $features $forms
}

proc ::tacky::xmpp::mucservice::DiscoItems {H req room} {
    variable Svc
    variable NS_DISCO_ITEMS
    set node [xsearch $req query -ns $NS_DISCO_ITEMS -get @node]
    if {$node ne ""} {
        # the room's commands node: the component's (adhoc's -at)
        set prev [Getd [dict get $Svc($H) saved] [list iq get $NS_DISCO_ITEMS]]
        if {$prev ne ""} { tailcall {*}$prev $H $req }
        tacky::xmpp::component error $H $req item-not-found
        return
    }
    Spawn [list ::tacky::xmpp::mucservice::DiscoItemsing $H $req $room]
}

proc ::tacky::xmpp::mucservice::DiscoItemsing {H req room} {
    variable NS_DISCO_ITEMS
    IqGuard $H $req {
        set viewer [Bare [Attr $req from]]
        CheckHold $H $viewer
        set from [Full [Attr $req from]]
        set info [V $H room $room $viewer {*}[Cx $H purpose items from $from]]
        # No occupant listing (XEP-0045 6.5 allows an empty answer), unless
        # the room says `items occupants`: then its occupants, to a session.
        set k [K $H $room $viewer]
        set nicks {}
        if {[Getd $info items none] eq "occupants" && [RGet $k [list sessions $from]] ne ""} {
            dict for {mid e} [RGet $k occ] { lappend nicks [dict get $e nick] }
        }
        tacky::xmpp::component reply $H $req [j query -ns $NS_DISCO_ITEMS {
            foreach n $nicks { j item -jid $room/$n -name $n }
        }]
    }
}

# disco#items of the service itself: the public rooms, XEP-0059-paged by
# the room JID (after, before, max).
proc ::tacky::xmpp::mucservice::ServiceDiscoItems {H req} {
    variable Svc
    variable NS_DISCO_ITEMS
    set node [xsearch $req query -ns $NS_DISCO_ITEMS -get @node]
    if {$node ne ""} {
        set prev [Getd [dict get $Svc($H) saved] [list iq get $NS_DISCO_ITEMS]]
        if {$prev ne ""} { tailcall {*}$prev $H $req }
        tacky::xmpp::component error $H $req item-not-found
        return
    }
    Spawn [list ::tacky::xmpp::mucservice::ServiceItems $H $req]
}

proc ::tacky::xmpp::mucservice::ServiceItems {H req} {
    variable NS_DISCO_ITEMS
    variable NS_RSM
    IqGuard $H $req {
        set viewer [Bare [Attr $req from]]
        CheckHold $H $viewer
        set rooms {}
        foreach r [V $H rooms $viewer] {
            set j [Bare [Getd $r jid]]
            if {$j ne ""} { lappend rooms [list $j [Getd $r name]] }
        }
        set rooms [lsort -index 0 -unique $rooms]
        set rsm [lindex [xsearch $req query -ns $NS_DISCO_ITEMS set -ns $NS_RSM] 0]
        set page $rooms
        set paged 0
        if {$rsm ne ""} {
            set paged 1
            set max [xsearch $rsm max -get body]
            if {$max eq ""} { set max 100 }
            if {[set max [tacky::xmpp::uint $max]] eq ""} { Fail bad-request -text "max" }
            set after [xsearch $rsm after -get body]
            set before [xsearch $rsm before]
            if {$after ne ""} {
                set keep {}
                foreach r $page { if {[string compare [lindex $r 0] $after] > 0} { lappend keep $r } }
                set page $keep
                set page [lrange $page 0 [expr {$max - 1}]]
            } elseif {[llength $before]} {
                set b [lindex [xsearch $rsm before -gather body] 0]
                if {$b ne ""} {
                    set keep {}
                    foreach r $page { if {[string compare [lindex $r 0] $b] < 0} { lappend keep $r } }
                    set page $keep
                }
                set page [lrange $page [expr {max(0, [llength $page] - $max)}] end]
            } else {
                set page [lrange $page 0 [expr {$max - 1}]]
            }
        }
        # the host's own items of the domain first (disco H items), on the
        # first page: a gateway's contacts node beside the rooms
        set host [expr {$paged && ([xsearch $rsm after -get body] ne "" || [llength [xsearch $rsm before]]) ? {} : [HostItems $H $viewer]}]
        tacky::xmpp::component reply $H $req [j query -ns $NS_DISCO_ITEMS {
            foreach it $host {
                set a [list -jid [dict get $it jid]]
                if {[Getd $it node] ne ""} { lappend a -node [dict get $it node] }
                if {[Getd $it name] ne ""} { lappend a -name [dict get $it name] }
                j item {*}$a
            }
            foreach r $page {
                lassign $r jid name
                j item -jid $jid {*}[expr {$name ne "" ? [list -name $name] : {}}]
            }
            if {$paged} {
                j set -ns $NS_RSM {
                    if {[llength $page]} {
                        j first -body [lindex $page 0 0]
                        j last -body [lindex $page end 0]
                    }
                    j count -body [llength $rooms]
                }
            }
        }]
    }
}

# The items the host registered for the domain's root (`tacky::xmpp::component
# disco H items LIST|CMD`), {} for none or when its callback fails.
proc ::tacky::xmpp::mucservice::HostItems {H from} {
    if {[catch {::tacky::xmpp::component::disco::Mod $H} mod]} { return {} }
    set nd [$mod NodeOf ""]
    if {![dict exists $nd items]} { return {} }
    lassign [dict get $nd items] kind value
    if {[catch {expr {$kind eq "cmd" ? [{*}$value $from ""] : $value}} items]} {
        Log $H warn "the domain's own disco items failed: $items"
        return {}
    }
    lmap it $items { expr {[catch {dict get $it jid}] ? [continue] : $it} }
}

# disco#info of the service: the component's own (serve registered the
# identity and the feature with it).
proc ::tacky::xmpp::mucservice::ServiceDiscoInfo {H req} {
    variable Svc
    variable NS_DISCO_INFO
    set prev [Getd [dict get $Svc($H) saved] [list iq get $NS_DISCO_INFO]]
    if {$prev ne ""} { tailcall {*}$prev $H $req }
    tacky::xmpp::component error $H $req service-unavailable
}
