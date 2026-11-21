# mucservice_rig.tcl - the rig of the tacky::xmpp::mucservice suites
# (test_mucservice*.tcl): a component on fakepeer (as test_component.tcl
# drives one), made a MUC service over the memory backend, and helpers to
# send stanzas from users and read what the rooms answer.

package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::component
package require tacky::xmpp::mucservice
package require tacky::xmpp::mucservice::mem
package require tacky::fakepeer

set ::D muc.example.test
set ::SECRET s3cret
set ::ROOM r1@muc.example.test
set ::H ""
set ::M ""

proc onEvent {h ev} {
    lappend ::events $ev
    set ::tick 1
}

proc settle {{ms 100}} {
    set ::settled 0
    after $ms {set ::settled 1}
    vwait ::settled
}

# A component up on fakepeer serving rooms over a fresh memory backend;
# ARGS go to serve. The room r1 exists, owned by owner@example.test.
proc up {args} {
    set ::events {}
    fakepeer create ::peer -domain $::D -component-secret $::SECRET
    set ::H [tacky::xmpp::component new -domain $::D -secret $::SECRET -host 127.0.0.1 \
        -port [peer port] -command onEvent -backoff {50}]
    set ::M [tacky::xmpp::mucservice::mem new]
    tacky::xmpp::mucservice::mem room $::M $::ROOM {name "Room One"}
    tacky::xmpp::mucservice::mem member $::M $::ROOM owner@example.test owner
    tacky::xmpp::mucservice serve $::H [tacky::xmpp::mucservice::mem backend $::M] {*}$args
    tacky::xmpp::component connect $::H
    peer wait ready 2000
    settle 50
    peer forget
    return $::H
}

proc cleanup {} {
    catch {tacky::xmpp::mucservice unserve $::H}
    catch {tacky::xmpp::component destroy $::H}
    catch {peer destroy}
    catch {tacky::xmpp::mucservice::mem destroy $::M}
    set ::H ""
}

set common {-cleanup cleanup}

proc xml {s} { peer send-xml $s }

# Every stanza the component writes until it has been quiet for MS.
proc gather {{ms 250}} {
    set out {}
    while 1 {
        set e [peer wait stanza $ms]
        if {$e eq ""} break
        lappend out [lindex $e 1]
    }
    return $out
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

# The muc#user status codes of NODE.
proc codes {node} {
    xsearch $node x -ns http://jabber.org/protocol/muc#user status -gather @code
}

# {type condition} of an error stanza.
proc condition {node} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "error"} continue
        foreach k [dict get $c children] {
            if {[dict get $k tag] ne "text"} { return [list [attr $c type] [dict get $k tag]] }
        }
    }
    return ""
}

proc item {node} {
    lindex [xsearch $node x -ns http://jabber.org/protocol/muc#user item] 0
}
proc oid {node} { xsearch $node occupant-id -ns urn:xmpp:occupant-id:0 -get @id }
proc sid {node} { xsearch $node stanza-id -ns urn:xmpp:sid:0 -get @id }

# A short line for each stanza: tag type from to [codes].
proc brief {nodes} {
    lmap n $nodes {
        set s [list [dict get $n tag] [attr $n type] [attr $n from] [attr $n to]]
        set c [codes $n]
        if {[llength $c]} { lappend s $c }
        if {[llength [xsearch $n subject]]} { lappend s subject }
        if {[llength [xsearch $n body]]} { lappend s body }
        set s
    }
}

# FULL enters ROOM as NICK (EXTRA inside <x muc/>); what came back.
proc enter {full nick {extra ""} {room ""} {id j1}} {
    if {$room eq ""} { set room $::ROOM }
    xml "<presence from='$full' to='$room/$nick' id='$id'><x xmlns='http://jabber.org/protocol/muc'>$extra</x></presence>"
    gather
}

proc say {full body {id m1} {extra ""} {room ""}} {
    if {$room eq ""} { set room $::ROOM }
    xml "<message type='groupchat' from='$full' to='$room' id='$id'><body>$body</body>$extra</message>"
    gather
}

proc iq {type from to payload {id q1}} {
    xml "<iq type='$type' id='$id' from='$from' to='$to'>$payload</iq>"
    gather
}

# The stanzas of NODES to TO.
proc to {nodes full} {
    set out {}
    foreach n $nodes { if {[attr $n to] eq $full} { lappend out $n } }
    return $out
}
