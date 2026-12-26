# tacky::xmpp::component's disco.tcl (tacky/xmpp/services/component/component-disco.tcl): the
# XEP-0030 responder over a component on fakepeer, like test_component.tcl --
# info on the domain (identities sorted, features sorted and unique, a
# XEP-0128 form through offer with type result), info on a registered node,
# an unknown node, items static and by callback (and its `fail`), the entity
# callback for a sub-JID and its default item-not-found, forget, argument
# validation, and the internal Add/Remove/Set procs adhoc.tcl calls directly
# (a node built from those alone answers like any other, and empties back out
# of the table).
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::component
package require tacky::fakepeer

set ::D comp.example.test
set ::SERVER example.test
set ::SECRET s3cret

# -- the rig (test_component.tcl's own) ---------------------------------------------

proc onEvent {h ev} {
    lappend ::events $ev
    set ::tick 1
}

proc next {type {timeout 3000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while 1 {
        for {set i $::cursor} {$i < [llength $::events]} {incr i} {
            set ev [lindex $::events $i]
            if {[dict get $ev type] eq $type} {
                set ::cursor [expr {$i + 1}]
                return $ev
            }
        }
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} { return "" }
        set tid [after [expr {min($left, 20)}] {set ::tick 0}]
        vwait ::tick
        after cancel $tid
    }
}
proc forget {} { set ::cursor [llength $::events] }

proc settle {{ms 100}} {
    set ::settled 0
    after $ms {set ::settled 1}
    vwait ::settled
}

proc mk {args} {
    set ::events {}
    set ::cursor 0
    fakepeer create ::peer -domain $::D -component-secret $::SECRET
    set ::H [tacky::xmpp::component new -domain $::D -secret $::SECRET -host 127.0.0.1 \
        -port [peer port] -command onEvent -backoff {50} {*}$args]
    return $::H
}

proc up {args} {
    mk {*}$args
    tacky::xmpp::component connect $::H
    if {[next ready] eq ""} { error "the component never became ready" }
    peer wait ready 2000
    peer forget
    forget
    return $::H
}

proc cleanup {} {
    catch {tacky::xmpp::component destroy $::H}
    catch {peer destroy}
    set ::H ""
}

proc got {{timeout 2000}} {
    set e [peer wait stanza $timeout]
    if {$e eq ""} { return "" }
    return [lindex $e 1]
}
proc attr {node name} {
    if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
    return ""
}
proc condition {node} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "error"} continue
        foreach k [dict get $c children] {
            if {[dict get $k tag] ne "text"} { return [list [attr $c type] [dict get $k tag]] }
        }
    }
    return ""
}

set common {-cleanup cleanup}
set ::H ""

# -- parsing a disco answer (the client half's own shapes, tacky/xmpp/discovery/disco.tcl) --

proc query {r} { return [lindex [dict get $r children] 0] }

proc xmlLang {node} {
    set attrs [dict get $node attrs]
    foreach key {{http://www.w3.org/XML/1998/namespace lang} xml:lang} {
        if {[dict exists $attrs $key]} { return [dict get $attrs $key] }
    }
    return ""
}

proc identities {q} {
    set out {}
    xsearch $q identity -script i {
        lappend out [list [xsearch $i -get @category] [xsearch $i -get @type] \
            [xsearch $i -get @name] [xmlLang $i]]
    }
    return $out
}
proc features {q} { return [xsearch $q feature -gather @var] }
proc forms {q} {
    set out {}
    foreach x [xsearch $q x -ns jabber:x:data] { lappend out [::tacky::forms::parse $x] }
    return $out
}
proc items {q} {
    set out {}
    xsearch $q item -script i {
        lappend out [list [xsearch $i -get @jid] [xsearch $i -get @name] [xsearch $i -get @node]]
    }
    return $out
}

proc getInfo {to {node ""}} {
    set nodeAttr [expr {$node eq "" ? "" : " node='$node'"}]
    peer send-xml "<iq type='get' id='qi' from='u@example.test' to='$to'><query xmlns='http://jabber.org/protocol/disco#info'$nodeAttr/></iq>"
    return [got]
}
proc getItems {to {node ""}} {
    set nodeAttr [expr {$node eq "" ? "" : " node='$node'"}]
    peer send-xml "<iq type='get' id='qt' from='u@example.test' to='$to'><query xmlns='http://jabber.org/protocol/disco#items'$nodeAttr/></iq>"
    return [got]
}

# -- info on the domain --------------------------------------------------------------

test disco-info-on-the-domain-lists-identities-features-sorted-and-forms {disco#info with no node answers the registered identities sorted by category/type/lang/name, features sorted and unique with the two disco features always among them, and a registered XEP-0128 form through offer as type result} {*}$common -body {
    up
    tacky::xmpp::component disco $::H identity client bot -name Bot
    tacky::xmpp::component disco $::H identity automation command-list
    tacky::xmpp::component disco $::H feature urn:xmpp:ping http://jabber.org/protocol/disco#info
    tacky::xmpp::component disco $::H feature http://jabber.org/protocol/disco#info
    tacky::xmpp::component disco $::H form [dict create type form title Config \
        fields [list [dict create var FORM_TYPE type hidden value {urn:test:cfg}]]]
    set r [getInfo $::D]
    set q [query $r]
    set f [lindex [forms $q] 0]
    list [attr $r type] [attr $q node] [identities $q] [features $q] \
        [dict get $f type] [dict get $f title]
} -result {result {} {{automation command-list {} {}} {client bot Bot {}}} {http://jabber.org/protocol/disco#info http://jabber.org/protocol/disco#items urn:xmpp:ping} result Config}

test disco-a-form-offer-cannot-write-is-refused-at-registration {disco form refuses a form dict offer cannot write (a field that is not a dict) as the host's error at once, registers nothing, and disco#info on the domain still answers} {*}$common -body {
    up
    set c [catch {tacky::xmpp::component disco $::H form [dict create type form fields {notadict}]} e opts]
    set r [getInfo $::D]
    list $c [lrange [dict get $opts -errorcode] 0 2] [string match form:* $e] [attr $r type] [forms [query $r]]
} -result {1 {TACKY COMPONENT ARG} 1 result {}}

test disco-a-component-that-never-calls-disco-still-answers-it {a component whose host registered nothing answers disco#info on its domain with the default identity and the disco features, not service-unavailable} {*}$common -body {
    up -name Bare
    peer send-xml "<iq type='get' id='nd1' from='u@example.test' to='comp.example.test'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>"
    set r [got]
    set q [lindex [dict get $r children] 0]
    list [attr $r type] [lmap c [dict get $q children] { if {[dict get $c tag] ne "identity"} continue; list [attr $c category] [attr $c type] [attr $c name] }] \
        [lsort [lmap c [dict get $q children] { if {[dict get $c tag] ne "feature"} continue; attr $c var }]]
} -result {result {{component generic Bare}} {http://jabber.org/protocol/disco#info http://jabber.org/protocol/disco#items}}

test disco-info-on-the-domain-has-a-default-identity-named-by-the-component {with no identity registered on the domain, disco#info carries category component type generic, named by new's -name (no name without one), beside the two disco features} {*}$common -body {
    up -name "Test bot"
    tacky::xmpp::component disco $::H feature urn:test:x
    set named [query [getInfo $::D]]
    cleanup
    up
    tacky::xmpp::component disco $::H feature urn:test:x
    set plain [query [getInfo $::D]]
    list [identities $named] [features $named] [identities $plain]
} -result {{{component generic {Test bot} {}}} {http://jabber.org/protocol/disco#info http://jabber.org/protocol/disco#items urn:test:x} {{component generic {} {}}}}

test disco-a-registered-identity-replaces-the-default {an identity registered on the domain replaces the default one; nodes and the entity callback get no default identity and no disco features} {*}$common -body {
    up -name "Test bot"
    tacky::xmpp::component disco $::H identity gateway sms -name SMS
    tacky::xmpp::component disco $::H feature urn:test:n -node n1
    tacky::xmpp::component disco $::H entity [list apply {{h kind to node from} {
        dict create identities {} features {urn:test:e} forms {}
    }}]
    set root [query [getInfo $::D]]
    set node [query [getInfo $::D n1]]
    set ent [query [getInfo bot@$::D]]
    list [identities $root] [identities $node] [features $node] [identities $ent] [features $ent]
} -result {{{gateway sms SMS {}}} {} urn:test:n {} urn:test:e}

test disco-info-on-a-registered-node {disco#info on a node registered by itself answers only that node's own identities and features} {*}$common -body {
    up
    tacky::xmpp::component disco $::H identity client bot
    tacky::xmpp::component disco $::H identity automation command-node -node cmd1
    tacky::xmpp::component disco $::H feature urn:test:feat -node cmd1
    set r [getInfo $::D cmd1]
    set q [query $r]
    list [attr $q node] [identities $q] [features $q]
} -result {cmd1 {{automation command-node {} {}}} urn:test:feat}

test disco-info-on-an-unknown-node-is-item-not-found {disco#info on a node nobody registered is item-not-found} {*}$common -body {
    up
    tacky::xmpp::component disco $::H identity client bot
    condition [getInfo $::D nosuch]
} -result {cancel item-not-found}

# -- items -----------------------------------------------------------------------------

test disco-items-static-list {disco#items answers a registered literal list, item attributes left out when empty} {*}$common -body {
    up
    tacky::xmpp::component disco $::H items {{jid a@comp.example.test name A node {}} {jid b@comp.example.test name {} node {}}} -node rooms
    set q [query [getItems $::D rooms]]
    items $q
} -result {{a@comp.example.test A {}} {b@comp.example.test {} {}}}

test disco-items-a-list-whose-items-leave-keys-out-is-a-list {an items LIST whose dicts name only some of jid, name and node (a jid always) is the list, never taken for a command prefix and run with the requester's data} {*}$common -body {
    up
    tacky::xmpp::component disco $::H items {{jid a@comp.example.test}} -node one
    tacky::xmpp::component disco $::H items {{jid b@comp.example.test name B} {node n jid c@comp.example.test}} -node two
    set one [getItems $::D one]
    set two [getItems $::D two]
    list [attr $one type] [items [query $one]] [attr $two type] [items [query $two]]
} -result {result {{a@comp.example.test {} {}}} result {{b@comp.example.test B {}} {c@comp.example.test {} n}}}

test disco-items-what-is-not-an-item-list-is-a-command {a value whose elements are not item dicts with a jid (an odd list, a key outside jid/name/node, an empty jid) is a command prefix} -body {
    list [::tacky::xmpp::component::disco::IsItemList {}] \
        [::tacky::xmpp::component::disco::IsItemList {{jid a@b}}] \
        [::tacky::xmpp::component::disco::IsItemList {{jid a@b name X node y}}] \
        [::tacky::xmpp::component::disco::IsItemList {myproc arg}] \
        [::tacky::xmpp::component::disco::IsItemList {{name X}}] \
        [::tacky::xmpp::component::disco::IsItemList {{jid {}}}] \
        [::tacky::xmpp::component::disco::IsItemList {{jid a@b extra 1}}] \
        [::tacky::xmpp::component::disco::IsItemList [list apply {{h f n} {}}]]
} -result {1 1 1 0 0 0 0 0}

test disco-items-by-callback {disco#items answers a callback's list, called with the requester's bare JID and the node} {*}$common -body {
    up
    set ::seen {}
    tacky::xmpp::component disco $::H items [list apply {{h from node} {
        lappend ::seen $from $node
        list [dict create jid x@$node name X node {}]
    }}] -node dyn
    set q [query [getItems $::D dyn]]
    list [items $q] $::seen
} -result {{{x@dyn X {}}} {u@example.test dyn}}

test disco-items-callback-fail {an items callback's fail is the iq error answered on the wire} {*}$common -body {
    up
    tacky::xmpp::component disco $::H items [list apply {{h from node} {
        tacky::xmpp::component fail resource-constraint -text busy
    }}] -node dyn
    set r [getItems $::D dyn]
    list [condition $r] [got 300]
} -result {{wait resource-constraint} {}}

test disco-items-on-root-with-nothing-registered-is-an-empty-list {disco#items on the domain with no node and nothing registered for it is an empty list, not item-not-found (the root always exists)} {*}$common -body {
    up
    set q [query [getItems $::D]]
    items $q
} -result {}

# -- the entity callback for a sub-JID --------------------------------------------------

test disco-entity-callback-answers-info-and-items-for-a-sub-jid {a request to user@D or D/res goes to the entity callback with the prepared bare from, not the root table} {*}$common -body {
    up
    tacky::xmpp::component disco $::H identity client bot
    set ::calls {}
    tacky::xmpp::component disco $::H entity [list apply {{h kind to node from} {
        lappend ::calls [list $kind $to $node $from]
        if {$kind eq "info"} {
            return [dict create identities [list [dict create category gateway type sip name G lang {}]] \
                features {urn:test:gw} forms {}]
        }
        list [dict create jid leg@$to name {} node {}]
    }}]
    set ri [query [getInfo bot@$::D]]
    set rt [query [getItems bot@$::D/res]]
    list [identities $ri] [features $ri] [items $rt] $::calls
} -result {{{gateway sip G {}}} urn:test:gw {{leg@bot@comp.example.test/res {} {}}} {{info bot@comp.example.test {} u@example.test} {items bot@comp.example.test/res {} u@example.test}}}

test disco-entity-callback-may-leave-keys-out {an entity callback's info dict may leave out features or forms, and an identity its name and lang: they read as empty, and the answer is a result} {*}$common -body {
    up
    tacky::xmpp::component disco $::H entity [list apply {{h kind to node from} {
        if {$kind eq "info"} {
            return [dict create identities [list [dict create category gateway type sip]]]
        }
        return {}
    }}]
    set r [getInfo bot@$::D]
    set q [query $r]
    list [attr $r type] [identities $q] [features $q]
} -result {result {{gateway sip {} {}}} {}}

test disco-entity-default-is-item-not-found {a sub-JID request with no entity callback registered is item-not-found, and the root table is never consulted for it} {*}$common -body {
    up
    tacky::xmpp::component disco $::H identity client bot
    list [condition [getInfo bot@$::D]] [condition [getItems bot@$::D/res]]
} -result {{cancel item-not-found} {cancel item-not-found}}

# -- forget ------------------------------------------------------------------------------

test disco-forget-drops-a-node {forget removes everything registered under a node, answered item-not-found afterwards; forgetting the root leaves only its defaults (the component identity and the disco features)} {*}$common -body {
    up
    tacky::xmpp::component disco $::H identity client bot
    tacky::xmpp::component disco $::H identity automation command-node -node cmd1
    tacky::xmpp::component disco $::H forget -node cmd1
    set a [condition [getInfo $::D cmd1]]
    tacky::xmpp::component disco $::H forget
    set b [query [getInfo $::D]]
    list $a [identities $b] [features $b]
} -result {{cancel item-not-found} {{component generic {} {}}} {http://jabber.org/protocol/disco#info http://jabber.org/protocol/disco#items}}

# -- argument validation -----------------------------------------------------------------

test disco-validates-its-own-arguments {identity, feature, items and entity refuse bad calls with a clear TACKY COMPONENT ARG error, and the handle is checked} {*}$common -body {
    up
    set out {}
    foreach a {
        {identity {} bot}
        {identity client {}}
        {identity client bot -bogus 1}
        {feature}
        {items}
        {items {} -node}
        {entity}
        {entity a b}
        {bogus}
    } {
        catch {tacky::xmpp::component disco $::H {*}$a} e opts
        lappend out [lrange [dict get $opts -errorcode] 0 2]
    }
    catch {tacky::xmpp::component disco nosuchhandle identity a b} e opts
    lappend out [lrange [dict get $opts -errorcode] 0 2]
    set out
} -result {{TACKY COMPONENT ARG} {TACKY COMPONENT ARG} {TACKY COMPONENT ARG} {TACKY COMPONENT ARG} {TACKY COMPONENT ARG} {TACKY COMPONENT ARG} {TACKY COMPONENT ARG} {TACKY COMPONENT ARG} {TACKY COMPONENT ARG} {TACKY COMPONENT HANDLE}}

# -- adhoc.tcl's own procs (the cross-file contract) --------------------------------------

test disco-internal-add-procs-build-a-node-adhoc-style {AddIdentity/AddFeature/SetItems (adhoc.tcl's own calls, bypassing the public ensemble) build a node that answers info and items exactly like one built through it} {*}$common -body {
    up
    set commands http://jabber.org/protocol/commands
    ::tacky::xmpp::component::disco::AddIdentity $::H "" automation command-list
    ::tacky::xmpp::component::disco::AddFeature $::H "" $commands
    ::tacky::xmpp::component::disco::AddIdentity $::H $commands automation command-list
    ::tacky::xmpp::component::disco::AddFeature $::H $commands $commands
    ::tacky::xmpp::component::disco::SetItems $::H $commands [list [dict create jid $::D name Ping node ping]]
    set root [query [getInfo $::D]]
    set cmds [query [getInfo $::D $commands]]
    list [identities $root] [features $root] [identities $cmds] [features $cmds] \
        [items [query [getItems $::D $commands]]]
} -result {{{automation command-list {} {}}} {http://jabber.org/protocol/commands http://jabber.org/protocol/disco#info http://jabber.org/protocol/disco#items} {{automation command-list {} {}}} http://jabber.org/protocol/commands {{comp.example.test Ping ping}}}

test disco-internal-remove-procs-empty-a-node-back-to-item-not-found {RemoveIdentity/RemoveFeature/SetItems "" take away exactly what was added; a node left with nothing drops out and answers item-not-found again, while a root that keeps something of its own does not} {*}$common -body {
    up
    set commands http://jabber.org/protocol/commands
    tacky::xmpp::component disco $::H identity client bot
    ::tacky::xmpp::component::disco::AddIdentity $::H "" automation command-list
    ::tacky::xmpp::component::disco::AddFeature $::H "" $commands
    ::tacky::xmpp::component::disco::AddIdentity $::H $commands automation command-list
    ::tacky::xmpp::component::disco::AddFeature $::H $commands $commands
    ::tacky::xmpp::component::disco::SetItems $::H $commands [list [dict create jid $::D name Ping node ping]]
    ::tacky::xmpp::component::disco::RemoveIdentity $::H $commands automation command-list
    ::tacky::xmpp::component::disco::RemoveFeature $::H $commands $commands
    ::tacky::xmpp::component::disco::SetItems $::H $commands ""
    set a [condition [getInfo $::D $commands]]
    ::tacky::xmpp::component::disco::RemoveIdentity $::H "" automation command-list
    ::tacky::xmpp::component::disco::RemoveFeature $::H "" $commands
    set root [query [getInfo $::D]]
    list $a [identities $root] [features $root]
} -result {{cancel item-not-found} {{client bot {} {}}} {http://jabber.org/protocol/disco#info http://jabber.org/protocol/disco#items}}

test component-disco-remove-feature {a feature is taken back on its own, on the root or a node, the rest of the listing left; one not there is no error, and what is no registration is refused} -body {
    set H [tacky::xmpp::component new -domain c.x -secret s -host h -command list]
    tacky::xmpp::component disco $H feature urn:a urn:b urn:c
    tacky::xmpp::component disco $H feature urn:a urn:b -node n
    tacky::xmpp::component disco $H remove feature urn:a urn:c urn:none
    tacky::xmpp::component disco $H remove feature urn:b -node n
    set mod [::tacky::xmpp::component::disco::Mod $H]
    list [dict get [$mod NodeOf ""] features] [dict get [$mod NodeOf n] features] \
        [catch {tacky::xmpp::component disco $H remove feature} e] $e \
        [catch {tacky::xmpp::component disco $H remove listener a b} e] $e
} -cleanup {
    tacky::xmpp::component destroy $H
} -result {urn:b urn:a 1 {feature: at least one VAR is required} 1 {remove: expected feature, identity, form or items, got "listener"}}
