# tacky::xmpp::component's bob.tcl (tacky/xmpp/services/component/component-bob.tcl): the
# XEP-0231 Bits of Binary part over a component on fakepeer, like
# test_component_disco.tcl -- put/get/drop/data through the public ensemble,
# an inbound <iq type='get'><data cid=.../></iq> answered from the served
# store, an unknown cid item-not-found, and the feature shown in disco#info.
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
proc features {q} { return [xsearch $q feature -gather @var] }

proc getInfo {to} {
    peer send-xml "<iq type='get' id='qi' from='u@example.test' to='$to'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>"
    return [got]
}

set common {-cleanup cleanup}
set ::H ""

# -- put / get / drop / data, the public ensemble ----------------------------------------

test bob-put-serves-and-get-answers-it {put answers the cid; get answers {mime base64} for it, {} once dropped} {*}$common -body {
    up
    set cid [tacky::xmpp::component bob $::H put image/png "the bytes" -max-age 30]
    set got [tacky::xmpp::component bob $::H get $cid]
    tacky::xmpp::component bob $::H drop $cid
    set gone [tacky::xmpp::component bob $::H get $cid]
    list [expr {$cid eq [::tacky::bob::cid "the bytes"]}] \
        [lindex $got 0] [expr {[lindex $got 1] eq [binary encode base64 "the bytes"]}] $gone
} -result {1 image/png 1 {}}

test bob-get-of-an-unserved-cid {get of a cid never put, or dropped, is {}} {*}$common -body {
    up
    tacky::xmpp::component bob $::H get "sha1+00@bob.xmpp.org"
} -result {}

test bob-data-node-for-a-served-cid {data builds the <data/> node for a cid put, max-age carried} {*}$common -body {
    up
    set cid [tacky::xmpp::component bob $::H put image/webp "qr code bytes" -max-age 45]
    set node [tacky::xmpp::component bob $::H data $cid]
    list [dict get $node tag] [xsearch $node -get @cid] [xsearch $node -get @type] \
        [xsearch $node -get @max-age] [expr {[xsearch $node -get body] eq [binary encode base64 "qr code bytes"]}]
} -result [list data [::tacky::bob::cid "qr code bytes"] image/webp 45 1]

test bob-data-of-an-unserved-cid-is-a-tcl-error {data of a cid the entity does not serve is the host's bug, not a wire refusal} {*}$common -body {
    up
    catch {tacky::xmpp::component bob $::H data "sha1+00@bob.xmpp.org"} e
    set e
} -result {not served: sha1+00@bob.xmpp.org}

test bob-put-wrong-args {put needs at least TYPE and BYTES; an unknown option is refused} {*}$common -body {
    up
    list [catch {tacky::xmpp::component bob $::H put image/png} e1 o1] [dict get $o1 -errorcode] \
         [catch {tacky::xmpp::component bob $::H put image/png bytes -nope x} e2 o2] [dict get $o2 -errorcode]
} -result {1 {TACKY COMPONENT ARG} 1 {TACKY COMPONENT ARG}}

# -- the wire: an inbound get answered, an unknown cid item-not-found -------------------

test bob-wire-serves-a-put-cid {an <iq type='get'><data cid=.../></iq> naming a cid we put is answered with it} {*}$common -body {
    up
    set cid [tacky::xmpp::component bob $::H put image/png "wire bytes"]
    peer send-xml "<iq type='get' id='b1' from='u@example.test' to='$::D'>\
        <data xmlns='urn:xmpp:bob' cid='$cid'/></iq>"
    set r [got]
    set d [lindex [dict get $r children] 0]
    list [attr $r type] [attr $d cid] [attr $d type] \
        [expr {[dict get $d body] eq [binary encode base64 "wire bytes"]}]
} -result [list result [::tacky::bob::cid "wire bytes"] image/png 1]

test bob-wire-unknown-cid-is-item-not-found {an <iq type='get'><data cid=.../></iq> naming a cid we do not serve is item-not-found} {*}$common -body {
    up
    peer send-xml "<iq type='get' id='b2' from='u@example.test' to='$::D'>\
        <data xmlns='urn:xmpp:bob' cid='sha1+00@bob.xmpp.org'/></iq>"
    condition [got]
} -result {cancel item-not-found}

# -- disco ------------------------------------------------------------------------------

test bob-feature-shown-in-disco-only-after-the-first-put {urn:xmpp:bob is not among the domain's disco#info features until the host has put something -- an entity serving nothing must not claim it answers XEP-0231 -- and is from then on} {*}$common -body {
    up
    set before [features [lindex [dict get [getInfo $::D] children] 0]]
    tacky::xmpp::component bob $::H put image/png "x"
    set after [features [lindex [dict get [getInfo $::D] children] 0]]
    list $before $after
} -result [list {http://jabber.org/protocol/disco#info http://jabber.org/protocol/disco#items} \
    {http://jabber.org/protocol/disco#info http://jabber.org/protocol/disco#items urn:xmpp:bob}]
