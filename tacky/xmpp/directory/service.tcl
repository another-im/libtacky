# service.tcl - the people directory on a component handle: `serve` wires
# the store (store.tcl) onto a tacky::xmpp::component handle as XEP-0055
# search, the listing iq and the two ad-hoc commands (directory.tcl's
# header and README.md are the contract).
#
# Per handle, in Served(H): the store, the options (the rates per minute
# per searcher, per searcher's domain and in all, whether only the
# server's own users may search, the shortest name searched, whether a
# person may list their own phone and code), and the searches of the last
# minute by bucket (jid:BARE, domain:DOMAIN, * -> times in ms). Nothing of
# a query is logged: `status` counts searches, refusals, listings and
# unlistings, and the log line of each search is its count of rows.

namespace eval ::tacky::xmpp::directory {
    variable NS https://ns.another.im/directory/0
    # The namespace's first name, which libtacky 1.2.x hosts still send:
    # served beside NS (advertised, its listing and unlist taken) until
    # those hosts are gone.
    variable NS_OLD urn:tacky:directory:0
    variable NS_SEARCH jabber:iq:search
    variable NS_DATA jabber:x:data
    variable Served
    array set Served {}
    # Legacy XEP-0055 fields, answered as a name.
    variable LEGACY {first last nick email}
}

proc ::tacky::xmpp::directory::serve {H S args} {
    variable Served
    variable NS
    variable NS_OLD
    variable NS_SEARCH
    Store $S
    set opts [dict create -rate 30 -domain-rate 90 -global-rate 300 -local-only 1 \
        -min-name 2 -self-phone 1 -self-code 1 -name People]
    foreach {k v} $args {
        if {![dict exists $opts $k]} {
            error "serve: unknown option $k ([join [dict keys $opts] {, }])"
        }
        dict set opts $k $v
    }
    set rate [dict get $opts -rate]
    set name [dict get $opts -name]
    if {![string is entier -strict $rate] || $rate < 1} { error "serve: -rate is a positive count" }
    foreach k {-domain-rate -global-rate -min-name} {
        set v [dict get $opts $k]
        if {![string is entier -strict $v] || $v < 0} { error "serve: $k is a count, 0 or more" }
    }
    foreach k {-local-only -self-phone -self-code} {
        if {![string is boolean -strict [dict get $opts $k]]} { error "serve: $k is a boolean" }
        dict set opts $k [expr {[dict get $opts $k] ? 1 : 0}]
    }
    set Served($H) [dict create store $S name $name rate $rate \
        domain_rate [dict get $opts -domain-rate] global_rate [dict get $opts -global-rate] \
        local_only [dict get $opts -local-only] min_name [dict get $opts -min-name] \
        self_phone [dict get $opts -self-phone] self_code [dict get $opts -self-code] \
        asked {} pruned 0 counts [dict create searches 0 limited 0 listings 0 unlistings 0]]
    set C ::tacky::xmpp::component
    $C disco $H identity directory user -name $name
    $C disco $H feature $NS_SEARCH jabber:x:data $NS $NS_OLD
    $C handle $H iq get $NS_SEARCH [list ::tacky::xmpp::directory::OnForm]
    $C handle $H iq set $NS_SEARCH [list ::tacky::xmpp::directory::OnSearch]
    $C handle $H iq set $NS [list ::tacky::xmpp::directory::OnListing]
    $C handle $H iq set $NS_OLD [list ::tacky::xmpp::directory::OnListing]
    $C adhoc $H command list -name "List me in $name" \
        -command ::tacky::xmpp::directory::CmdList -allow ::tacky::xmpp::directory::Allow
    $C adhoc $H command unlist -name "Remove me from $name" \
        -command ::tacky::xmpp::directory::CmdUnlist -allow ::tacky::xmpp::directory::Allow
    return
}

proc ::tacky::xmpp::directory::unserve {H} {
    variable Served
    unset -nocomplain Served($H)
}

# status H -> {searches N limited N listings N unlistings N}
proc ::tacky::xmpp::directory::status {H} {
    variable Served
    return [dict get $Served($H) counts]
}

proc ::tacky::xmpp::directory::Count {H what} {
    variable Served
    set counts [dict get $Served($H) counts]
    dict incr counts $what
    dict set Served($H) counts $counts
}

proc ::tacky::xmpp::directory::Attr {node name} {
    if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
    return ""
}

# -- the search ----------------------------------------------------------------

proc ::tacky::xmpp::directory::OnForm {H req} {
    variable Served
    variable NS_SEARCH
    variable NS_DATA
    set name [dict get $Served($H) name]
    tacky::xmpp::component reply $H $req [j query -ns $NS_SEARCH {
        j instructions -body "Find a person by name, phone number or personal code."
        j first
        j last
        j nick
        j email
        j x -ns $NS_DATA -type form {
            j title -body "Search $name"
            j instructions -body "Find a person by name, phone number or personal code."
            j field -var FORM_TYPE -type hidden { j value -body $NS_SEARCH }
            j field -var name -type text-single -label "Name"
            j field -var phone -type text-single -label "Phone number"
            j field -var code -type text-single -label "Personal code"
        }
    }]
}

# One searcher gets -rate searches a minute, its domain -domain-rate and
# everyone together -global-rate (0: no such bound): a search by phone or
# code is an oracle over a small, structured space, so nobody may run
# through it -- not from many accounts, nor from a federated domain minting
# them (as the old tacky_directory, modules/directory.tcl, bounded it). A
# refused search counts against nothing.
proc ::tacky::xmpp::directory::Allowed {H who} {
    variable Served
    set now [tacky::clock milliseconds]
    set asked [dict get $Served($H) asked]
    if {$now - [dict get $Served($H) pruned] >= 60000} {
        dict set Served($H) pruned $now
        dict for {k times} $asked {
            set keep [lmap t $times {expr {$now - $t < 60000 ? $t : [continue]}}]
            if {[llength $keep]} { dict set asked $k $keep } else { dict unset asked $k }
        }
    }
    set limits [list jid:$who [dict get $Served($H) rate] \
        domain:[jid domain $who] [dict get $Served($H) domain_rate] \
        * [dict get $Served($H) global_rate]]
    set recents {}
    foreach {key limit} $limits {
        set recent {}
        if {[dict exists $asked $key]} {
            set recent [lmap t [dict get $asked $key] {expr {$now - $t < 60000 ? $t : [continue]}}]
        }
        if {$limit > 0 && [llength $recent] >= $limit} {
            dict set Served($H) asked $asked
            return 0
        }
        dict set recents $key $recent
    }
    foreach {key limit} $limits {
        if {$limit == 0} continue
        dict set asked $key [linsert [dict get $recents $key] end $now]
    }
    dict set Served($H) asked $asked
    return 1
}

proc ::tacky::xmpp::directory::OnSearch {H req} {
    variable Served
    variable NS_SEARCH
    variable NS_DATA
    variable LEGACY
    set who [tacky::xmpp::component::Bare [Attr $req from]]
    if {$who eq ""} { tacky::xmpp::component fail bad-request }
    if {[dict get $Served($H) local_only] && [Local $H $who] eq ""} {
        tacky::xmpp::component fail forbidden -text "Only this server's users may search"
    }
    set query [lindex [dict get $req children] 0]
    set criteria [dict create name "" phone "" code ""]
    set names {}
    set x [xsearch $query x -ns $NS_DATA -get node]
    set legacy [expr {$x eq ""}]
    if {!$legacy} {
        xsearch $x field -script f {
            set var [Attr $f var]
            set val [join [xsearch $f value -gather body] " "]
            if {$var in {phone code}} {
                dict set criteria $var $val
            } elseif {$var eq "name" || $var in $LEGACY} {
                lappend names $val
            }
        }
    } else {
        foreach c [dict get $query children] {
            set tag [dict get $c tag]
            if {$tag eq "name" || $tag in $LEGACY} { lappend names [dict get $c body] }
            if {$tag in {phone code}} { dict set criteria $tag [dict get $c body] }
        }
    }
    dict set criteria name [join $names " "]
    set empty [expr {[string trim [join [dict values $criteria] ""]] eq ""}]
    # A name must have a word of -min-name characters: one or two letters
    # would page through the whole directory.
    set min [dict get $Served($H) min_name]
    set words [Fold [dict get $criteria name]]
    if {$words ne "" && [tcl::mathfunc::max 0 {*}[lmap w [split $words " "] {string length $w}]] < $min} {
        tacky::xmpp::component fail not-acceptable -text "Give at least $min letters of a name"
    }
    if {!$empty && ![Allowed $H $who]} {
        Count $H limited
        tacky::xmpp::component fail resource-constraint -text "Too many searches; wait a minute"
    }
    set rows [expr {$empty ? {} : [search [dict get $Served($H) store] $criteria]}]
    Count $H searches
    tacky::xmpp::component::Log $H debug "directory: a search answered [llength $rows] rows"
    if {$legacy} {
        tacky::xmpp::component reply $H $req [j query -ns $NS_SEARCH {
            foreach r $rows {
                j item -jid [dict get $r jid] { j nick -body [dict get $r name] }
            }
        }]
        return
    }
    tacky::xmpp::component reply $H $req [j query -ns $NS_SEARCH {
        j x -ns $NS_DATA -type result {
            j field -var FORM_TYPE -type hidden { j value -body $NS_SEARCH }
            j reported {
                j field -var jid -type jid-single -label "Address"
                j field -var name -type text-single -label "Name"
            }
            foreach r $rows {
                j item {
                    j field -var jid { j value -body [dict get $r jid] }
                    j field -var name { j value -body [dict get $r name] }
                }
            }
        }
    }]
}

# -- listing ---------------------------------------------------------------------

# The JID FROM may list: a local user of the server's domain. "" when not.
proc ::tacky::xmpp::directory::Lister {H from} {
    return [Local $H $from]
}

# FROM's bare JID when it is a user of the server's own domain, else "".
proc ::tacky::xmpp::directory::Local {H from} {
    set b [tacky::xmpp::component::Bare $from]
    if {$b eq "" || [jid username $b] eq ""} { return "" }
    if {[jid domain $b] ne [tacky::xmpp::component::Bare [tacky::xmpp::component::Server $H]]} { return "" }
    return $b
}

# listing's options for handle H: whether a person may list their own
# phone and code.
proc ::tacky::xmpp::directory::SelfOpts {H} {
    variable Served
    return [list -self-phone [dict get $Served($H) self_phone] \
        -self-code [dict get $Served($H) self_code]]
}

# A listing counts against the searches' buckets (Allowed): its answer
# tells a code or a registry phone held by another account (conflict) from
# a free one, so unthrottled it walked the code space at the server's speed
# and a search per hit named the holder (the audit of 2026-10-26 #15).
proc ::tacky::xmpp::directory::Throttle {H who} {
    if {![Allowed $H $who]} {
        Count $H limited
        tacky::xmpp::component fail resource-constraint -text "Too many requests; wait a minute"
    }
}

proc ::tacky::xmpp::directory::OnListing {H req} {
    variable Served
    set who [Lister $H [Attr $req from]]
    if {$who eq ""} {
        tacky::xmpp::component fail forbidden -text "Only this server's users may list themselves"
    }
    set el [lindex [dict get $req children] 0]
    # A listing names nobody but its sender: a jid attribute naming someone
    # else is refused.
    set named [Attr $el jid]
    if {$named ne "" && [tacky::xmpp::component::Bare $named] ne $who} {
        tacky::xmpp::component fail forbidden -text "One may list only oneself"
    }
    set S [dict get $Served($H) store]
    switch -- [dict get $el tag] {
        listing {
            set fields {}
            foreach c [dict get $el children] {
                set tag [dict get $c tag]
                if {$tag in {name phone code} && [string trim [dict get $c body]] ne ""} {
                    dict set fields $tag [dict get $c body]
                }
            }
            Throttle $H $who
            listing $S $who $fields {*}[SelfOpts $H]
            Count $H listings
        }
        unlist {
            unlist $S $who
            Count $H unlistings
        }
        default { tacky::xmpp::component fail bad-request }
    }
    tacky::xmpp::component reply $H $req
}

# -- the ad-hoc commands ------------------------------------------------------------

proc ::tacky::xmpp::directory::Allow {H from node} {
    return [expr {[Lister $H $from] ne ""}]
}

proc ::tacky::xmpp::directory::Field {var label value} {
    return [dict create var $var type text-single label $label required 0 desc "" \
        value [expr {$value eq "" ? {} : [list $value]}]]
}

proc ::tacky::xmpp::directory::CmdList {H req} {
    variable Served
    if {[dict get $req action] eq "cancel"} { return [dict create status canceled] }
    set who [Lister $H [dict get $req from]]
    if {$who eq ""} { tacky::xmpp::component fail forbidden }
    set S [dict get $Served($H) store]
    if {[dict get $req first]} {
        set e [entry $S $who]
        set get [list apply {{e k} { expr {$e eq "" ? "" : [dict get $e $k]} }} $e]
        # A phone or code only the registry gives is not asked for.
        set fields [list [Field name Name [{*}$get name]]]
        if {[dict get $Served($H) self_phone]} {
            lappend fields [Field phone "Phone number" [{*}$get phone]]
        }
        if {[dict get $Served($H) self_code]} {
            lappend fields [Field code "Personal code" [{*}$get code]]
        }
        set form [dict create type form title "List me in [dict get $Served($H) name]" \
            instructions "What others may find you by. A field left empty is not listed." \
            fields $fields]
        return [dict create status executing form $form actions {complete} \
            default complete notes {} state asked]
    }
    set fields {}
    dict for {var vals} [dict get $req values] {
        if {$var in {name phone code} && [string trim [join $vals " "]] ne ""} {
            dict set fields $var [join $vals " "]
        }
    }
    Throttle $H $who
    listing $S $who $fields {*}[SelfOpts $H]
    Count $H listings
    return [dict create status completed form "" \
        notes [list [dict create type info text "Listed"]]]
}

proc ::tacky::xmpp::directory::CmdUnlist {H req} {
    variable Served
    if {[dict get $req action] eq "cancel"} { return [dict create status canceled] }
    set who [Lister $H [dict get $req from]]
    if {$who eq ""} { tacky::xmpp::component fail forbidden }
    unlist [dict get $Served($H) store] $who
    Count $H unlistings
    return [dict create status completed form "" \
        notes [list [dict create type info text "Removed from the directory"]]]
}
