# The disco module (tacky/xmpp/discovery/disco.tcl) as a shared module: driven
# through a minimal fake entity that implements only the entity interface of
# the shared-modules contract (kind, cget -jid, write, iq request/handler/
# unhandler/respond, bus, emit, after/cancel, log) and no stream. The fake
# routes an inbound iq get to the handler of its payload's namespace and
# answers a handler's throw the way both routers do (TACKY XMPP FAIL as that
# error, anything else internal-server-error), so what is checked here is the
# module's own answer: the node table, the entity itself and its default
# identity, the entity callback, aliases, ping/version/time, the bus events,
# the asking half, and caps hashing what disco answers on either kind.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# -- the fake entity -----------------------------------------------------------

tacky::type fake_entity {
    option -kind -default component
    option -jid -default comp.example.test
    option -client-name -default ""
    option -client-form -default ""

    variable Handlers {}
    variable Subs {}
    variable Disco ""
    variable Caps ""
    variable Timers {}
    variable Seq 0
    # Everything written, every request asked, every emit and log line.
    variable Out {}
    variable Requests {}
    variable Emits {}
    variable Logs {}

    method kind {} { return $options(-kind) }
    method write {node} { lappend Out $node }

    method {iq handler} {type_ ns cmd} { dict set Handlers $type_,$ns $cmd }
    method {iq unhandler} {type_ ns} { dict unset Handlers $type_,$ns }
    method {iq request} {args} {
        lappend Requests $args
        return [incr Seq]
    }
    method {iq respond} {args} {
        set o [dict merge {-type result -payload ""} $args]
        lassign [xsearch [dict get $o -for] -get {@from @id}] from id
        set a [list -type [dict get $o -type] -id $id]
        if {$from ne ""} { lappend a -to $from }
        $self write [j iq {*}$a {
            if {[dict get $o -payload] ne ""} { j #as-is [dict get $o -payload] }
        }]
    }

    method {bus subscribe} {tag event cmd} { dict lappend Subs $event [list $tag $cmd] }
    method {bus unsubscribe} {tag} {
        dict for {ev entries} $Subs {
            dict set Subs $ev [lmap e $entries { if {[lindex $e 0] eq $tag} continue; set e }]
        }
    }
    method {bus publish} {event args} {
        if {![dict exists $Subs $event]} return
        foreach e [dict get $Subs $event] { {*}[lindex $e 1] {*}$args }
    }

    method emit {module event args} { lappend Emits [list $module $event {*}$args] }
    method after {ms script} {
        set t fake[incr Seq]
        dict set Timers $t [after $ms $script]
        return $t
    }
    method cancel {t} {
        if {[dict exists $Timers $t]} { after cancel [dict get $Timers $t]; dict unset Timers $t }
    }
    method log {level text} { lappend Logs [list $level $text] }

    # The other modules, as `$E disco ...` / `$E caps ...`.
    method attach {name obj} { set [string totitle $name] $obj }
    method disco {args} {
        if {$Disco eq ""} { error "no disco module" }
        $Disco {*}$args
    }
    method caps {args} {
        if {$Caps eq ""} { error "no caps module" }
        $Caps {*}$args
    }

    # Deliver an inbound iq get/set the way a router does; returns what was
    # written in answer (one stanza, or "" when nothing was).
    method deliver {stanza} {
        set Out {}
        set ns [dict get [lindex [dict get $stanza children] 0] ns]
        set key [xsearch $stanza -get @type],$ns
        if {![dict exists $Handlers $key]} {
            $self Refuse $stanza service-unavailable cancel
        } elseif {[catch {{*}[dict get $Handlers $key] $stanza} msg opts]} {
            set code [dict get $opts -errorcode]
            if {[lrange $code 0 2] in {{TACKY XMPP FAIL} {TACKY COMPONENT FAIL}}} {
                $self Refuse $stanza [lindex $code 3] [lindex $code 4]
            } else {
                lappend Logs [list error $msg]
                $self Refuse $stanza internal-server-error cancel
            }
        }
        return [lindex $Out end]
    }
    method Refuse {stanza cond etype} {
        if {$etype eq ""} { set etype cancel }
        $self iq respond -type error -for $stanza -payload [j error -type $etype {
            j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }]
    }

    method handlers {} { lsort [dict keys $Handlers] }
    method requests {} { return $Requests }
    method emits {} { return $Emits }
    method logs {} { return $Logs }
    method timers {} { dict keys $Timers }
}

proc mkent {args} {
    catch {::caps destroy}
    catch {::disco destroy}
    catch {::ent destroy}
    fake_entity ::ent {*}$args
}
proc mkdisco {args} {
    tacky_disco ::disco -client ::ent {*}$args
    ::ent attach disco ::disco
}
proc cleanup {} {
    catch {::caps destroy}
    catch {::disco destroy}
    catch {::ent destroy}
}

proc info? {to {node ""} {from u@example.test/r}} {
    ::ent deliver [j iq -type get -id qi -from $from -to $to {
        if {$node eq ""} { j query -ns http://jabber.org/protocol/disco#info } \
        else { j query -ns http://jabber.org/protocol/disco#info -node $node }
    }]
}
proc items? {to {node ""} {from u@example.test/r}} {
    ::ent deliver [j iq -type get -id qt -from $from -to $to {
        if {$node eq ""} { j query -ns http://jabber.org/protocol/disco#items } \
        else { j query -ns http://jabber.org/protocol/disco#items -node $node }
    }]
}
proc q {r} { lindex [dict get $r children] 0 }
proc ids {r} {
    set out {}
    xsearch [q $r] identity -script i {
        lappend out [list [xsearch $i -get @category] [xsearch $i -get @type] [xsearch $i -get @name]]
    }
    return $out
}
proc feats {r} { xsearch [q $r] feature -gather @var }
proc its {r} {
    set out {}
    xsearch [q $r] item -script i {
        lappend out [list [xsearch $i -get @jid] [xsearch $i -get @name] [xsearch $i -get @node]]
    }
    return $out
}
proc cond {r} {
    if {[xsearch $r -get @type] ne "error"} { return "" }
    foreach k [xsearch $r error *] {
        if {[dict get $k tag] ne "text"} { return [list [xsearch $r error -get @type] [dict get $k tag]] }
    }
}

set D comp.example.test
set INFO http://jabber.org/protocol/disco#info
set ITEMS http://jabber.org/protocol/disco#items
set common {-setup {mkent; mkdisco} -cleanup cleanup}

# -- the entity itself -------------------------------------------------------------

test disco-shared-installs-both-handlers {made, the module answers disco#info and disco#items through the entity's iq handler, and destroyed it takes both away} -setup {mkent} -cleanup cleanup -body {
    mkdisco
    set a [::ent handlers]
    ::disco destroy
    list $a [::ent handlers]
} -result [list [list get,$INFO get,$ITEMS] {}]

test disco-shared-root-of-a-bare-entity {an entity nothing registered on answers its two disco features and no identity, or -default-identity when it has one} -setup mkent -cleanup cleanup -body {
    mkdisco
    set bare [info? $D]
    ::disco destroy
    mkdisco -default-identity {category component type generic name Bot}
    set named [info? $D]
    list [xsearch $bare -get @type] [ids $bare] [feats $bare] [ids $named] [feats $named] [its [items? $D]]
} -result [list result {} [list $INFO $ITEMS] {{component generic Bot}} [list $INFO $ITEMS] {}]

test disco-shared-root-sorts-and-replaces-the-default {identities sort by category, type, lang and name; features are sorted and unique with the disco ones always among them; a registered identity replaces the default; a form is offered as a result} -setup mkent -cleanup cleanup -body {
    mkdisco -default-identity {category component type generic name Bot}
    ::disco identity gateway sms -name SMS
    ::disco identity automation command-list
    ::disco feature urn:b urn:a $INFO
    ::disco feature urn:a
    ::disco form [dict create type form fields [list [dict create var FORM_TYPE type hidden value urn:test:x]]]
    set r [info? $D]
    list [ids $r] [feats $r] [xsearch [q $r] x -ns jabber:x:data -get @type]
} -result [list {{automation command-list {}} {gateway sms SMS}} [list $INFO $ITEMS urn:a urn:b] result]

test disco-shared-a-form-offer-cannot-write-is-refused {a form ::tacky::forms::offer cannot write is an error at registration, and nothing is registered} {*}$common -body {
    set c [catch {::disco form [dict create type form fields {notadict}]} e]
    list $c [string match form:* $e] [::disco nodes]
} -result {1 1 {}}

test disco-shared-remove-form-drops-its-form-type-alone {remove form drops the forms whose FORM_TYPE it names, on the entity or a node, and leaves the others} -setup mkent -cleanup cleanup -body {
    mkdisco
    ::disco form [dict create type result fields [list [dict create var FORM_TYPE type hidden value urn:test:x]]]
    ::disco form [dict create type result fields [list [dict create var FORM_TYPE type hidden value urn:test:y]]]
    ::disco form [dict create type result fields [list [dict create var FORM_TYPE type hidden value urn:test:x]]] -node n1
    ::disco remove form urn:test:x
    ::disco remove form urn:test:none -node absent
    set root [lmap x [xsearch [q [info? $D]] x -ns jabber:x:data] { xsearch $x field value -get body }]
    set node [lmap x [xsearch [::disco query -node n1] x -ns jabber:x:data] { xsearch $x field value -get body }]
    list $root $node
} -result {urn:test:y urn:test:x}

# -- nodes -------------------------------------------------------------------------

test disco-shared-a-node-answers-only-its-own {a node answers its own identities, features and listing with its node attribute, never the root's defaults; one nobody registered is item-not-found both ways} {*}$common -body {
    ::disco identity client bot
    ::disco identity automation command-node -node n1
    ::disco feature urn:n -node n1
    ::disco listing -list {{jid a@comp.example.test name A} {jid b@comp.example.test node x}} -node n1
    set i [info? $D n1]
    set t [items? $D n1]
    list [xsearch [q $i] -get @node] [ids $i] [feats $i] [xsearch [q $t] -get @node] [its $t] \
        [cond [info? $D nosuch]] [cond [items? $D nosuch]]
} -result {n1 {{automation command-node {}}} urn:n n1 {{a@comp.example.test A {}} {b@comp.example.test {} x}} {cancel item-not-found} {cancel item-not-found}}

test disco-shared-listing-by-command {a listing -command is called with the requester's prepared bare JID and the node; its fail is the iq error, and any other throw internal-server-error} {*}$common -body {
    set ::seen {}
    ::disco listing -command [list apply {{from node} {
        lappend ::seen $from $node
        list [dict create jid x@$node]
    }}] -node dyn
    ::disco listing -command [list apply {{from node} {
        return -code error -errorcode {TACKY XMPP FAIL resource-constraint wait busy {}} busy
    }}] -node busy
    ::disco listing -command [list apply {{from node} { error boom }}] -node broken
    list [its [items? $D dyn U@Example.TEST/r]] $::seen [cond [items? $D busy]] [cond [items? $D broken]]
} -result {{{x@dyn {} {}}} {u@example.test dyn} {wait resource-constraint} {cancel internal-server-error}}

test disco-shared-listing-wants-one-of-list-or-command {listing takes -list or -command, exactly one} {*}$common -body {
    list [catch {::disco listing -node n}] [catch {::disco listing -list {} -command x}] \
        [catch {::disco listing -command {} -node n}]
} -result {1 1 1}

test disco-shared-removals-take-exactly-what-was-added {remove identity, feature and listing take one registration each; a node left empty drops out (item-not-found again), the root keeps what is still its own} {*}$common -body {
    set c http://jabber.org/protocol/commands
    ::disco identity client bot
    ::disco identity automation command-list
    ::disco feature $c
    ::disco identity automation command-list -node $c
    ::disco feature $c -node $c
    ::disco listing -list [list [dict create jid $D node ping name Ping]] -node $c
    set before [list [ids [info? $D $c]] [its [items? $D $c]]]
    ::disco remove identity automation command-list -node $c
    ::disco remove feature $c -node $c
    ::disco remove listing -node $c
    ::disco remove identity automation command-list
    ::disco remove feature $c
    set r [info? $D]
    list $before [cond [info? $D $c]] [ids $r] [feats $r] [::disco nodes]
} -result [list {{{automation command-list {}}} {{comp.example.test Ping ping}}} {cancel item-not-found} {{client bot {}}} [list $INFO $ITEMS] {{}}]

test disco-shared-forget {forget drops a whole node, and on the root leaves only the defaults} {*}$common -body {
    ::disco identity client bot
    ::disco identity a b -node n1
    ::disco forget -node n1
    ::disco forget
    list [cond [info? $D n1]] [ids [info? $D]] [::disco nodes]
} -result {{cancel item-not-found} {} {}}

# -- the entity callback -------------------------------------------------------------

test disco-shared-entity-callback-on-a-component {on a component a request to user@D or D/res goes to the entity callback with the prepared bare from; without one it is item-not-found; a non-dict info answer is internal-server-error} {*}$common -body {
    ::disco identity client bot
    set none [list [cond [info? bot@$D]] [cond [items? $D/res]]]
    set ::calls {}
    ::disco entity [list apply {{kind to node from} {
        lappend ::calls [list $kind $to $node $from]
        if {$kind eq "info"} { return [dict create identities [list [dict create category gateway type sip]]] }
        list [dict create jid leg@x name L]
    }}]
    set i [info? bot@$D n]
    set t [items? $D/res]
    ::disco entity [list apply {{kind to node from} { return "an odd list" }}]
    set bad [cond [info? bot@$D]]
    list $none [ids $i] [xsearch [q $i] -get @node] [its $t] $::calls $bad
} -result [list {{cancel item-not-found} {cancel item-not-found}} {{gateway sip {}}} n {{leg@x L {}}} [list [list info bot@$D n u@example.test] [list items $D/res {} u@example.test]] {cancel internal-server-error}]

test disco-shared-a-client-is-itself-at-every-address {on a client every disco request is the entity itself, whatever its to (the server routes only the client's own JIDs to it)} -setup {mkent -kind client -jid me@example.test/r} -cleanup cleanup -body {
    mkdisco
    ::disco identity client pc -name Tacky
    ::disco entity [list apply {args { error "never called" }}]
    list [ids [info? me@example.test/r]] [ids [info? me@example.test]] [ids [info? ""]]
} -result {{{client pc Tacky}} {{client pc Tacky}} {{client pc Tacky}}}

# -- aliases -------------------------------------------------------------------------

test disco-shared-alias-answers-as-the-root {an alias answers disco#info as the entity itself, with its node attribute; disco#items on it is item-not-found; unalias takes it away} {*}$common -body {
    ::disco identity client pc -name T
    ::disco feature urn:x
    ::disco alias https://n.example#abc
    set r [info? $D https://n.example#abc]
    set it [cond [items? $D https://n.example#abc]]
    ::disco unalias https://n.example#abc
    list [xsearch [q $r] -get @node] [ids $r] [feats $r] $it [cond [info? $D https://n.example#abc]]
} -result [list https://n.example#abc {{client pc T}} [list $INFO $ITEMS urn:x] {cancel item-not-found} {cancel item-not-found}]

# -- ping, version, time -----------------------------------------------------------

proc ask {ns tag {from friend@example.test/x}} {
    ::ent deliver [j iq -type get -id s1 -from $from -to $::D { j $tag -ns $ns }]
}

test disco-shared-serve-ping {serve ping answers an empty result from anyone and advertises urn:xmpp:ping; unserve takes both away} {*}$common -body {
    set before [cond [ask urn:xmpp:ping ping]]
    ::disco serve ping
    set r [ask urn:xmpp:ping ping]
    set f [feats [info? $D]]
    ::disco unserve ping
    list $before [xsearch $r -get @type] [llength [dict get $r children]] [expr {"urn:xmpp:ping" in $f}] \
        [cond [ask urn:xmpp:ping ping]] [expr {"urn:xmpp:ping" in [feats [info? $D]]}]
} -result {{cancel service-unavailable} result 0 1 {cancel service-unavailable} 0}

test disco-shared-serve-version {serve version tells the name and the version (the library's by default), the OS only when given, and -allow decides who: a 0, a throw or no boolean is service-unavailable} {*}$common -body {
    ::disco serve version -name Bot -allow [list apply {{from} {
        switch -glob -- $from { friend@* { return 1 } thrower@* { error no } odd@* { return maybe } default { return 0 } }
    }}]
    set ok [ask jabber:iq:version query]
    set out [list [xsearch $ok query name -get body] [expr {[xsearch $ok query version -get body] ne ""}] \
        [llength [xsearch $ok query os]]]
    foreach f {stranger@x/y thrower@x/y odd@x/y} { lappend out [cond [ask jabber:iq:version query $f]] }
    ::disco serve version -name Bot -version 9.9 -os Plan9
    set r [ask jabber:iq:version query stranger@x/y]
    lappend out [xsearch $r query version -get body] [xsearch $r query os -get body] \
        [expr {"jabber:iq:version" in [feats [info? $D]]}]
} -result {Bot 1 0 {cancel service-unavailable} {cancel service-unavailable} {cancel service-unavailable} 9.9 Plan9 1}

test disco-shared-serve-time {serve time answers tzo and utc from the clock seams, to whom -allow lets, and advertises urn:xmpp:time} {*}$common -body {
    ::disco serve time -allow [list apply {{from} { string match friend@* $from }}]
    set ::tacky_disco::Now 1166551115
    set ::tacky_disco::Zone -0600
    set r [ask urn:xmpp:time time]
    set no [cond [ask urn:xmpp:time time stranger@x/y]]
    set ::tacky_disco::Now ""
    set ::tacky_disco::Zone ""
    list [xsearch $r time tzo -get body] [xsearch $r time utc -get body] $no \
        [expr {"urn:xmpp:time" in [feats [info? $D]]}] [::disco served]
} -result {-06:00 2006-12-19T17:58:35Z {cancel service-unavailable} 1 time}

test disco-shared-unserve-checks-its-word {unserve knows only ping, version and time} {*}$common -body {
    catch {::disco unserve bogus} e
    set e
} -result {unserve: expected ping, version or time, got "bogus"}

# -- the bus -------------------------------------------------------------------------

test disco-shared-ready-and-changed-on-the-bus {made, the module publishes <DiscoReady> with itself; each change publishes <DiscoChanged> with the node, and a feature already there none} -setup mkent -cleanup cleanup -body {
    set ::ev {}
    ::ent bus subscribe t <DiscoReady> {apply {{d} { lappend ::ev ready $d }}}
    ::ent bus subscribe t <DiscoChanged> {apply {{n} { lappend ::ev changed $n }}}
    mkdisco
    ::disco feature urn:a
    ::disco feature urn:a
    ::disco identity a b -node n1
    ::disco forget -node n1
    ::disco serve ping
    set ::ev
} -result {ready ::disco changed {} changed n1 changed n1 changed {}}

# -- the asking half -----------------------------------------------------------------

test disco-shared-asking-through-the-entity {describe and items ask through the entity's iq request and read the answer the entity's callback hands back; an empty listing is emitted through the entity as <Empty>} {*}$common -body {
    set ::got {}
    ::disco Describe -jid gw.example.test -node n -command {apply {{d} { lappend ::got $d }}}
    lassign [lindex [::ent requests] end] - - - to - payload - cb
    {*}$cb [j iq -type result -from gw.example.test {
        j query -ns http://jabber.org/protocol/disco#info -node n {
            j identity -category gateway -type sip -name G
            j feature -var urn:b
            j feature -var urn:a
        }
    }]
    ::disco items -jid gw.example.test -command {apply {{l} { lappend ::got $l }}}
    set cb [dict get [lindex [::ent requests] end] -command]
    {*}$cb [j iq -type error -from gw.example.test {
        j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    list $to [xsearch $payload -get @node] $::got [::ent emits]
} -result {gw.example.test n {{identities {{category gateway type sip name G lang {}}} features {urn:a urn:b} forms {}} {}} {{disco <Empty> -jid gw.example.test -node {} -condition item-not-found}}}

# -- caps over the disco module --------------------------------------------------------

test disco-shared-caps-on-a-component-advertises-nothing-of-its-own {caps on a component registers nothing and serves nothing: its ver hashes exactly what disco answers, node#ver answers it, and a change makes a new ver and retires the old node} {*}$common -body {
    tacky_caps ::caps -client ::ent
    ::ent attach caps ::caps
    set root [feats [info? $D]]
    set c1 [::caps cNode]
    set ver1 [xsearch $c1 -get @ver]
    set node1 "[xsearch $c1 -get @node]#$ver1"
    set a [expr {$ver1 eq [tacky_caps::HashDiscoQuery [::disco query]]}]
    set b [expr {[xsearch [q [info? $D $node1]] -get @node] eq $node1}]
    ::disco feature urn:new
    set ver2 [xsearch [::caps cNode] -get @ver]
    list $root $a $b [expr {$ver2 ne $ver1}] [cond [info? $D $node1]] \
        [expr {$ver2 eq [tacky_caps::HashDiscoQuery [::disco query]]}] [dict get [::caps own] features]
} -result [list [list $INFO $ITEMS] 1 1 1 {cancel item-not-found} 1 [list $INFO $ITEMS urn:new]]

test disco-shared-caps-made-before-disco-on-a-client {on a client caps is made first: its identity, its features and what modules added before disco existed reach the disco module at <DiscoReady>, with ping, version and time served; later additions go straight in and change the ver} -setup {mkent -kind client -jid me@example.test/r -client-name Bot -client-form phone} -cleanup cleanup -body {
    tacky_caps ::caps -client ::ent
    ::ent attach caps ::caps
    ::caps addFeature urn:early
    mkdisco
    set r [info? me@example.test/r]
    set ver1 [xsearch [::caps cNode] -get @ver]
    ::caps addFeature urn:late
    set f2 [feats [info? me@example.test/r]]
    list [ids $r] [expr {"urn:early" in [feats $r]}] [lsort [::disco served]] \
        [expr {"urn:xmpp:ping" in [feats $r]}] [expr {"urn:late" in $f2}] \
        [expr {[xsearch [::caps cNode] -get @ver] ne $ver1}]
} -result {{{client phone Bot}} 1 {ping time version} 1 1 1}

