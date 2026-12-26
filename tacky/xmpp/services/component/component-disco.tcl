# component-disco.tcl - `tacky::xmpp::component disco H ...`: the component's XEP-0030
# part (README.md beside this file is the contract), wiring over the shared
# disco module (tacky/xmpp/discovery/disco.tcl, tacky_disco), which answers
# disco#info and disco#items for the component as it does for a client.
#
# New loads the module on the handle's entity when the handle is made, with
# the root's default identity `component generic` named by new's -name, so
# a component whose host never calls disco still answers it. Everything the
# module keeps (the node table, the entity callback) is the module's; this
# file only checks the public ensemble's arguments in the component's words
# (TACKY COMPONENT ARG) and turns its calls into the module's:
#
#   disco H identity CATEGORY TYPE ?-name N? ?-lang L? ?-node NODE?
#                                   -> identity CATEGORY TYPE ... -node NODE
#   disco H feature VAR ?VAR ..? ?-node NODE?  -> feature VAR .. -node NODE
#   disco H form FORMDICT ?-node NODE?         -> form FORMDICT -node NODE
#   disco H items LIST|CMD ?-node NODE?        -> listing -list LIST or
#                                   -command (CMD called as {*}CMD H FROM NODE)
#   disco H entity CMD              -> entity ({*}CMD H info|items TO NODE FROM)
#   disco H remove feature VAR ?VAR ..? ?-node NODE?
#                                   -> remove feature VAR -node NODE, each
#   disco H remove identity CATEGORY TYPE | form FORM_TYPE | items ?-node NODE?
#                                   -> remove identity|form|listing
#   disco H forget ?-node NODE?                -> forget -node NODE
#   disco H query ?-node NODE? ?-features {VAR ..}?
#                                   -> the <query/> D answers for NODE, with
#                                   these features beside its own
#   disco H alias NODE | unalias NODE          -> alias, unalias
#   disco H serve ping|version|time ?-option V ..? | unserve ping|version|time
#                                   -> serve, unserve
#
# A callback the host registered is called with H first, as it always was.
# `items` tells a LIST from a CMD by shape (IsItemList), which is a security
# rule: a LIST misread as a prefix would be run with the requester's data.
#
# The procs other parts called (README: Calls across files) stay, as calls on
# the module: AddIdentity, RemoveIdentity, AddFeature, RemoveFeature,
# SetItems; a part may as well call the module itself, `[Entity H]
# disco ...`.

namespace eval ::tacky::xmpp::component::disco {
    namespace path ::tacky::xmpp::component
}

# The handle's disco module (made by New).
proc ::tacky::xmpp::component::disco::Mod {H} {
    return [LoadModule $H disco]
}

proc ::tacky::xmpp::component::disco::New {H} {
    set name [Opt $H name]
    LoadModule $H disco \
        -default-identity [dict create category component type generic name $name]
}

# component.tcl calls this after the parts' New: the module is there by then.
proc ::tacky::xmpp::component::disco::EnsureRoutes {H} { Mod $H }

# A host's callback, called with H before the module's arguments.
proc ::tacky::xmpp::component::disco::HostCall {H cmd args} {
    tailcall {*}$cmd $H {*}$args
}

# -- the procs other parts call --------------------------------------------------------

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
    [Mod $H] identity $category $type -name $name -lang $lang -node $node
}

# Drops every identity of NODE matching CATEGORY and TYPE.
proc ::tacky::xmpp::component::disco::RemoveIdentity {H node category type} {
    [Mod $H] remove identity $category $type -node $node
}

proc ::tacky::xmpp::component::disco::AddFeature {H node var} {
    [Mod $H] feature $var -node $node
}

proc ::tacky::xmpp::component::disco::RemoveFeature {H node var} {
    [Mod $H] remove feature $var -node $node
}

# VALUE is a literal items list or a callback, as `items` reads it; ""
# clears whatever NODE had (the same as never having set any).
proc ::tacky::xmpp::component::disco::SetItems {H node value} {
    if {$value eq ""} {
        [Mod $H] remove listing -node $node
    } elseif {[IsItemList $value]} {
        [Mod $H] listing -list $value -node $node
    } else {
        [Mod $H] listing -command [list ::tacky::xmpp::component::disco::HostCall $H $value] -node $node
    }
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
    set sub [lindex $args 0]
    set rest [lrange $args 1 end]
    switch -- $sub {
        identity { Identity $H {*}$rest }
        feature  { Feature $H {*}$rest }
        form     { Form $H {*}$rest }
        items    { ItemsCmd $H {*}$rest }
        entity   { SetEntity $H {*}$rest }
        remove   { Remove $H {*}$rest }
        forget   { Forget $H {*}$rest }
        query    { Query $H {*}$rest }
        alias - unalias {
            if {[llength $rest] != 1 || [lindex $rest 0] eq ""} { Arg "wrong # args: should be \"disco H $sub NODE\"" }
            [Mod $H] $sub [lindex $rest 0]
        }
        serve - unserve {
            # The module's own words for a bad argument, as this package's error.
            if {[lindex $rest 0] ni {ping version time}} { Arg "disco $sub: expected ping, version or time" }
            if {[catch {[Mod $H] $sub {*}$rest} e]} { Arg $e }
            return
        }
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
    lassign [FeatureArgs $args] vars node
    [Mod $H] feature {*}$vars -node $node
}

# A registration taken back, one not there being no error.
proc ::tacky::xmpp::component::disco::Remove {H what args} {
    switch -- $what {
        feature {
            lassign [FeatureArgs $args] vars node
            foreach var $vars { RemoveFeature $H $node $var }
        }
        identity {
            set node [NodeArg [lassign $args category type] "remove identity CATEGORY TYPE"]
            if {$category eq "" || $type eq ""} { Arg "remove identity: CATEGORY and TYPE are required" }
            RemoveIdentity $H $node $category $type
        }
        form {
            set node [NodeArg [lassign $args formType] "remove form FORM_TYPE"]
            if {$formType eq ""} { Arg "remove form: FORM_TYPE is required" }
            [Mod $H] remove form $formType -node $node
        }
        items { SetItems $H [NodeArg $args "remove items"] "" }
        default { Arg "remove: expected feature, identity, form or items, got \"$what\"" }
    }
    return
}

# NODE of the `?-node NODE?` ARGV is, "" for none.
proc ::tacky::xmpp::component::disco::NodeArg {argv usage} {
    if {![llength $argv]} { return "" }
    if {[llength $argv] != 2 || [lindex $argv 0] ne "-node"} {
        Arg "wrong # args: should be \"disco H $usage ?-node NODE?\""
    }
    return [lindex $argv 1]
}

# What D answers for a node, as a node of its own that the caller may answer
# with: a disco#info that depends on who asks is the host's `handle` for it,
# around the `handler` there was (README: Service discovery).
proc ::tacky::xmpp::component::disco::Query {H args} {
    if {[llength $args] % 2} { Arg "wrong # args: should be \"disco H query ?-node NODE? ?-features {VAR ..}?\"" }
    set node ""
    set more {}
    foreach {k v} $args {
        switch -- $k {
            -node { set node $v }
            -features { set more $v }
            default { Arg "query: unknown option $k" }
        }
    }
    if {[catch {[Mod $H] query -node $node} q]} { Arg $q }
    if {![llength $more]} { return $q }
    set kids {identity {} feature {} x {}}
    foreach k [dict get $q children] {
        if {[dict get $k tag] eq "feature"} { lappend more [Attr $k var] } else { dict lappend kids [dict get $k tag] $k }
    }
    dict set kids feature [lmap var [lsort -unique $more] { j feature -var $var }]
    dict set q children [concat {*}[dict values $kids]]
    return $q
}

# {VARS NODE} of `VAR ?VAR ..? ?-node NODE?`.
proc ::tacky::xmpp::component::disco::FeatureArgs {argv} {
    set node ""
    set vars {}
    set n [llength $argv]
    for {set i 0} {$i < $n} {incr i} {
        set a [lindex $argv $i]
        if {$a eq "-node"} {
            if {$i + 1 >= $n} { Arg "-node requires a value" }
            set node [lindex $argv [expr {$i + 1}]]
            incr i
        } else {
            lappend vars $a
        }
    }
    if {![llength $vars]} { Arg "feature: at least one VAR is required" }
    return [list $vars $node]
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
    # The module refuses a form ::tacky::forms::offer cannot write
    # ("form: FORMDICT cannot be offered: ..."): the host's error here, not
    # internal-server-error on every disco#info of the node.
    if {[catch {[Mod $H] form $formdict -node $node} e]} { Arg $e }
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

proc ::tacky::xmpp::component::disco::SetEntity {H args} {
    if {[llength $args] != 1} { Arg "wrong # args: should be \"disco H entity CMD\"" }
    set cmd [lindex $args 0]
    if {$cmd eq ""} {
        [Mod $H] entity ""
    } else {
        [Mod $H] entity [list ::tacky::xmpp::component::disco::HostCall $H $cmd]
    }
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
    [Mod $H] forget -node $node
}
