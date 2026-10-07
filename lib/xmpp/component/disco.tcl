# disco.tcl - the XEP-0030 Service Discovery responder of
# `tacky::xmpp::component` (README.md beside this file is the contract).
#
# Registrations (identity, feature, form, items) are kept per node in
# ::tacky::xmpp::component::State(H) under the `disco` key, node "" meaning
# the component's own JID with no node attribute. A node is nothing special:
# whoever registers something under it (the host through the public ensemble,
# or adhoc.tcl through the internal Add/Remove/Set procs below) shares the
# same table, so a node that only ever heard from adhoc.tcl (its
# "http://jabber.org/protocol/commands" node, or one command's own node)
# answers disco#info and disco#items exactly like one the host built by hand.
# A node whose last identity, feature, form and items registration is removed
# drops out of the table and goes back to item-not-found, as if it had never
# been registered (`forget`'s own node does this unconditionally).
#
# This file knows nothing about commands or sessions: adhoc.tcl is the one
# that decides what goes on the commands node and when to remove it; here it
# is only ever "a node" with identities, features, forms and items like any
# other.
#
# disco.tcl's routes (disco#info, disco#items) are installed in the
# handle's handler table when the handle is made (`new` calls EnsureRoutes),
# so a component that never calls disco, ad-hoc commands or not, still
# answers it.

namespace eval ::tacky::xmpp::component::disco {
    namespace path ::tacky::xmpp::component
    variable NS_INFO  http://jabber.org/protocol/disco#info
    variable NS_ITEMS http://jabber.org/protocol/disco#items
}

# -- state: ::tacky::xmpp::component::State(H) disco {nodes {N {..} ..} entity CMD routed 0|1}
#
# Each node's own dict: identities {{category C type T name N lang L} ..}
# features {var ..} forms {FORMDICT ..} items {list LIST} | {cmd CMD}, every
# key optional (missing means none registered); its default is
# `[dict create identities {} features {} forms {}]` (no `items` key: nobody
# registered any, which is not the same as an empty list someone did).

proc ::tacky::xmpp::component::disco::Nodes {H} { return [Dget $H disco nodes] }

proc ::tacky::xmpp::component::disco::NodeOf {H node} {
    set nodes [Nodes $H]
    if {[dict exists $nodes $node]} { return [dict get $nodes $node] }
    return [dict create identities {} features {} forms {}]
}

proc ::tacky::xmpp::component::disco::SetNode {H node nd} {
    set nodes [Nodes $H]
    dict set nodes $node $nd
    Dset $H disco nodes $nodes
}

# After a removal: a node left with no identity, feature, form or items
# registration is dropped from the table entirely, so a later request for it
# answers item-not-found again, the same as one that was never registered.
proc ::tacky::xmpp::component::disco::StoreOrPrune {H node nd} {
    if {![llength [List $nd identities]] && ![llength [List $nd features]] \
            && ![llength [List $nd forms]] && ![dict exists $nd items]} {
        set nodes [Nodes $H]
        dict unset nodes $node
        Dset $H disco nodes $nodes
        return
    }
    SetNode $H $node $nd
}

proc ::tacky::xmpp::component::disco::List {nd key} {
    if {[dict exists $nd $key]} { return [dict get $nd $key] }
    return {}
}

proc ::tacky::xmpp::component::disco::EnsureRoutes {H} {
    variable NS_INFO
    variable NS_ITEMS
    if {[Dget $H disco routed 0]} return
    component::Route $H iq get $NS_INFO ::tacky::xmpp::component::disco::OnInfo
    component::Route $H iq get $NS_ITEMS ::tacky::xmpp::component::disco::OnItems
    Dset $H disco routed 1
}

# -- adhoc.tcl's procs (README: Calls across files) ---------------------------------
#
# Additive and removable, unlike the public ensemble's `identity`/`feature`
# (append-only) and `forget` (drops a whole node): adhoc.tcl adds its
# "http://jabber.org/protocol/commands" node's identity and feature once, and
# a second one per command node, without disturbing whatever else (a host's
# own registrations, another command's node) happens to live in the table,
# and removes exactly what it added when a command is forgotten.

proc ::tacky::xmpp::component::disco::AddIdentity {H node category type args} {
    set name ""
    set lang ""
    foreach {k v} $args {
        switch -- $k {
            -name { set name $v }
            -lang { set lang $v }
            default { Arg "AddIdentity: unknown option $k" }
        }
    }
    EnsureRoutes $H
    set nd [NodeOf $H $node]
    dict lappend nd identities [dict create category $category type $type name $name lang $lang]
    SetNode $H $node $nd
}

# Drops every identity of NODE matching CATEGORY and TYPE (adhoc.tcl never
# registers two with the same pair on one node, so this is exact).
proc ::tacky::xmpp::component::disco::RemoveIdentity {H node category type} {
    if {![dict exists [Nodes $H] $node]} return
    set nd [NodeOf $H $node]
    set kept {}
    foreach id [List $nd identities] {
        if {[dict get $id category] eq $category && [dict get $id type] eq $type} continue
        lappend kept $id
    }
    dict set nd identities $kept
    StoreOrPrune $H $node $nd
}

proc ::tacky::xmpp::component::disco::AddFeature {H node var} {
    EnsureRoutes $H
    set nd [NodeOf $H $node]
    set feats [List $nd features]
    if {$var ni $feats} { lappend feats $var }
    dict set nd features $feats
    SetNode $H $node $nd
}

proc ::tacky::xmpp::component::disco::RemoveFeature {H node var} {
    if {![dict exists [Nodes $H] $node]} return
    set nd [NodeOf $H $node]
    dict set nd features [lsearch -all -inline -not -exact [List $nd features] $var]
    StoreOrPrune $H $node $nd
}

# VALUE is a literal items list or a callback, exactly as `items` below reads
# it; "" clears whatever NODE had (the same as never having called this).
proc ::tacky::xmpp::component::disco::SetItems {H node value} {
    EnsureRoutes $H
    set nd [NodeOf $H $node]
    if {$value eq ""} {
        dict unset nd items
        StoreOrPrune $H $node $nd
        return
    }
    if {[IsItemList $value]} {
        dict set nd items [list list $value]
    } else {
        dict set nd items [list cmd $value]
    }
    SetNode $H $node $nd
}

# A LIST of item dicts and a command prefix are both plain Tcl lists, so
# telling them apart is a shape test, and a wrong guess is a security matter
# (a LIST taken for a prefix would be run with the requester's JID as its
# arguments): a LIST is empty, or every element is a dict whose keys are
# among jid, name and node, with a jid that is not empty. Anything else is a
# command prefix. A prefix's first word is a command name, never such a
# dict, so no command a host can register reads as a LIST.
proc ::tacky::xmpp::component::disco::IsItemList {value} {
    if {[catch {llength $value} n]} { return 0 }
    if {!$n} { return 1 }
    foreach el $value {
        if {[catch {dict size $el}]} { return 0 }
        foreach k [dict keys $el] {
            if {$k ni {jid name node}} { return 0 }
        }
        if {![dict exists $el jid] || [dict get $el jid] eq ""} { return 0 }
    }
    return 1
}

# -- the public ensemble: `tacky::xmpp::component disco H ...` ----------------------

proc ::tacky::xmpp::component::disco::Cmd {H args} {
    if {![llength $args]} { Arg "disco: expected a subcommand" }
    EnsureRoutes $H
    set sub [lindex $args 0]
    set rest [lrange $args 1 end]
    switch -- $sub {
        identity { Identity $H {*}$rest }
        feature  { Feature $H {*}$rest }
        form     { Form $H {*}$rest }
        items    { ItemsCmd $H {*}$rest }
        entity   { Entity $H {*}$rest }
        forget   { Forget $H {*}$rest }
        default  { Arg "disco: unknown subcommand \"$sub\"" }
    }
}

proc ::tacky::xmpp::component::disco::Identity {H category type args} {
    if {$category eq ""} { Arg "identity: CATEGORY is required" }
    if {$type eq ""} { Arg "identity: TYPE is required" }
    if {[llength $args] % 2} {
        Arg "wrong # args: should be \"disco H identity CATEGORY TYPE ?-name N? ?-lang L? ?-node NODE?\""
    }
    set name ""
    set lang ""
    set node ""
    foreach {k v} $args {
        switch -- $k {
            -name { set name $v }
            -lang { set lang $v }
            -node { set node $v }
            default { Arg "identity: unknown option $k" }
        }
    }
    AddIdentity $H $node $category $type -name $name -lang $lang
}

proc ::tacky::xmpp::component::disco::Feature {H args} {
    set node ""
    set vars {}
    set n [llength $args]
    for {set i 0} {$i < $n} {incr i} {
        set a [lindex $args $i]
        if {$a eq "-node"} {
            if {$i + 1 >= $n} { Arg "-node requires a value" }
            set node [lindex $args [expr {$i + 1}]]
            incr i
        } else {
            lappend vars $a
        }
    }
    if {![llength $vars]} { Arg "feature: at least one VAR is required" }
    foreach v $vars { AddFeature $H $node $v }
}

proc ::tacky::xmpp::component::disco::Form {H args} {
    if {![llength $args]} { Arg "wrong # args: should be \"disco H form FORMDICT ?-node NODE?\"" }
    set formdict [lindex $args 0]
    set rest [lrange $args 1 end]
    if {[catch {dict size $formdict}]} { Arg "form: FORMDICT must be a dict" }
    if {[llength $rest] % 2} { Arg "wrong # args: should be \"disco H form FORMDICT ?-node NODE?\"" }
    set node ""
    foreach {k v} $rest {
        switch -- $k {
            -node { set node $v }
            default { Arg "form: unknown option $k" }
        }
    }
    # Offered on every disco#info of the node (the root's too): one offer
    # cannot write is the host's error here, not internal-server-error there.
    if {[catch {::tacky::forms::offer [dict merge $formdict {type result}]} e]} {
        Arg "form: FORMDICT cannot be offered: $e"
    }
    set nd [NodeOf $H $node]
    dict lappend nd forms $formdict
    SetNode $H $node $nd
}

proc ::tacky::xmpp::component::disco::ItemsCmd {H args} {
    if {![llength $args]} { Arg "wrong # args: should be \"disco H items LIST|CMD ?-node NODE?\"" }
    set value [lindex $args 0]
    set rest [lrange $args 1 end]
    if {[llength $rest] % 2} { Arg "wrong # args: should be \"disco H items LIST|CMD ?-node NODE?\"" }
    set node ""
    foreach {k v} $rest {
        switch -- $k {
            -node { set node $v }
            default { Arg "items: unknown option $k" }
        }
    }
    SetItems $H $node $value
}

proc ::tacky::xmpp::component::disco::Entity {H args} {
    if {[llength $args] != 1} { Arg "wrong # args: should be \"disco H entity CMD\"" }
    Dset $H disco entity [lindex $args 0]
}

proc ::tacky::xmpp::component::disco::Forget {H args} {
    if {[llength $args] % 2} { Arg "wrong # args: should be \"disco H forget ?-node NODE?\"" }
    set node ""
    foreach {k v} $args {
        switch -- $k {
            -node { set node $v }
            default { Arg "forget: unknown option $k" }
        }
    }
    set nodes [Nodes $H]
    dict unset nodes $node
    Dset $H disco nodes $nodes
}

# -- the responder ------------------------------------------------------------------
#
# Addressing is already done (component.tcl's Incoming): TO is D or local@D,
# with or without a resource. Here that is split further: D itself with
# neither answers from the node table; anything else (user@D, D/res) goes to
# the entity callback, item-not-found without one.

proc ::tacky::xmpp::component::disco::IsRoot {to} {
    if {[catch {jid explode $to e}]} { return 0 }
    return [expr {$e(username) eq "" && $e(resource) eq ""}]
}

proc ::tacky::xmpp::component::disco::NodeAttr {query} {
    if {[dict exists $query attrs node]} { return [dict get $query attrs node] }
    return ""
}

proc ::tacky::xmpp::component::disco::OnInfo {H request} {
    set to [component::Attr $request to]
    set from [component::Bare [component::Attr $request from]]
    set query [lindex [dict get $request children] 0]
    set node [NodeAttr $query]
    if {[IsRoot $to]} {
        if {$node ne "" && ![dict exists [Nodes $H] $node]} { component::Fail item-not-found }
        set nd [NodeOf $H $node]
        if {$node eq ""} { set nd [Root $H $nd] }
        component::Reply $H $request [BuildInfo $nd $node]
        return
    }
    set entity [Dget $H disco entity]
    if {$entity eq ""} { component::Fail item-not-found }
    set result [{*}$entity $H info $to $node $from]
    if {[catch {dict size $result}]} {
        error "the entity callback's info answer is not a dict"
    }
    component::Reply $H $request [BuildInfo $result $node]
}

proc ::tacky::xmpp::component::disco::OnItems {H request} {
    set to [component::Attr $request to]
    set from [component::Bare [component::Attr $request from]]
    set query [lindex [dict get $request children] 0]
    set node [NodeAttr $query]
    if {[IsRoot $to]} {
        if {$node ne "" && ![dict exists [Nodes $H] $node]} { component::Fail item-not-found }
        component::Reply $H $request [BuildItems [ItemsOf $H [NodeOf $H $node] $from $node] $node]
        return
    }
    set entity [Dget $H disco entity]
    if {$entity eq ""} { component::Fail item-not-found }
    set items [{*}$entity $H items $to $node $from]
    component::Reply $H $request [BuildItems $items $node]
}

# What disco#info on the component's own JID (no node) answers beyond its
# registrations (XEP-0030 3.1 and 8): the two disco features always, and,
# while nobody has registered an identity there, `component generic` named
# by new's -name. Nodes and the entity callback's answers get neither.
proc ::tacky::xmpp::component::disco::Root {H nd} {
    variable NS_INFO
    variable NS_ITEMS
    dict set nd features [concat [List $nd features] [list $NS_INFO $NS_ITEMS]]
    if {![llength [List $nd identities]]} {
        dict set nd identities [list [dict create category component type generic \
            name [component::Opt $H name] lang ""]]
    }
    return $nd
}

proc ::tacky::xmpp::component::disco::ItemsOf {H nd from node} {
    if {![dict exists $nd items]} { return {} }
    lassign [dict get $nd items] kind value
    if {$kind eq "cmd"} {
        return [{*}$value $H $from $node]
    }
    return $value
}

# Identities sorted by category, then type, then xml:lang, then name
# (XEP-0115's own ordering, for a stable answer): a stable sort applied from
# the least significant key to the most keeps ties in registration order.
proc ::tacky::xmpp::component::disco::SortIdentities {ids} {
    set tagged [lmap id $ids {
        list [dict get $id category] [dict get $id type] [dict get $id lang] [dict get $id name] $id
    }]
    foreach i {3 2 1 0} { set tagged [lsort -index $i $tagged] }
    return [lmap t $tagged { lindex $t 4 }]
}

# ND is a node's dict or an entity callback's answer: a key left out reads
# as empty, and an identity without name or lang has none.
proc ::tacky::xmpp::component::disco::BuildInfo {nd node} {
    variable NS_INFO
    set ids {}
    foreach id [List $nd identities] {
        lappend ids [dict merge {category "" type "" name "" lang ""} $id]
    }
    set identities [SortIdentities $ids]
    set features [lsort -unique [List $nd features]]
    set forms [List $nd forms]
    set nodeAttr {}
    if {$node ne ""} { set nodeAttr [list -node $node] }
    return [j query -ns $NS_INFO {*}$nodeAttr {
        foreach id $identities {
            set idArgs [list -category [dict get $id category] -type [dict get $id type]]
            if {[dict get $id name] ne ""} { lappend idArgs -name [dict get $id name] }
            if {[dict get $id lang] ne ""} { lappend idArgs -xml:lang [dict get $id lang] }
            j identity {*}$idArgs
        }
        foreach f $features { j feature -var $f }
        foreach form $forms {
            j #as-is [::tacky::forms::offer [dict merge $form [dict create type result]]]
        }
    }]
}

proc ::tacky::xmpp::component::disco::BuildItems {items node} {
    variable NS_ITEMS
    set nodeAttr {}
    if {$node ne ""} { set nodeAttr [list -node $node] }
    return [j query -ns $NS_ITEMS {*}$nodeAttr {
        foreach it $items {
            set it [dict merge {jid "" name "" node ""} $it]
            set args {}
            foreach k {jid name node} {
                if {[dict get $it $k] ne ""} { lappend args -$k [dict get $it $k] }
            }
            j item {*}$args
        }
    }]
}
