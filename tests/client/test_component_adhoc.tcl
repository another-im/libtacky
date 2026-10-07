# tacky::xmpp::component's adhoc.tcl: the XEP-0050 ad-hoc responder, against
# fakepeer.tcl's component listener (-component-secret) over the stream core,
# as test_component.tcl does: single-stage execute to completed, a
# multi-stage command round-tripping state through next/prev/complete,
# cancel always reaching CMD with its status forced to canceled, a bad
# sessionid (unknown, or another requester's) and a bad action each with
# their XEP-0050 app condition, forbidden from -allow, an unknown node,
# -session-timeout calling CMD with action cancel and sending nothing,
# -max-sessions, a reply's actions/notes/form, and destroy leaving no timer.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::component
package require tacky::fakepeer

set ::D comp.example.test
set ::SERVER example.test
set ::SECRET s3cret
set ::NS_COMMANDS http://jabber.org/protocol/commands

# -- the rig (test_component.tcl's scaffolding) -----------------------------------

proc onEvent {h ev} {
    lappend ::events $ev
    set ::tick 1
}

# The next event of TYPE after the cursor, or "" after TIMEOUT ms
# (test_component.tcl's scaffolding).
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

proc settle {{ms 150}} {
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
# The XEP-0050 4.4 application condition inside an <error/>, if any (the
# child after the stanza condition and past any <text/>).
proc appcond {node} {
    foreach c [dict get $node children] {
        if {[dict get $c tag] ne "error"} continue
        set first 1
        foreach k [dict get $c children] {
            if {[dict get $k tag] eq "text"} continue
            if {$first} { set first 0; continue }
            return [dict get $k tag]
        }
    }
    return ""
}

set common {-cleanup cleanup}
set ::H ""

# -- building and reading <command/> ------------------------------------------------

proc commandXml {id node args} {
    array set a {-sessionid "" -action "" -from u@example.test -values {}}
    array set a $args
    set attrs "node='$node'"
    if {$a(-sessionid) ne ""} { append attrs " sessionid='$a(-sessionid)'" }
    if {$a(-action) ne ""} { append attrs " action='$a(-action)'" }
    set x ""
    if {[llength $a(-values)]} {
        set fields ""
        foreach {var val} $a(-values) { append fields "<field var='$var'><value>$val</value></field>" }
        set x "<x xmlns='jabber:x:data' type='submit'>$fields</x>"
    }
    return "<iq type='set' id='$id' from='$a(-from)' to='comp.example.test'>\
        <command xmlns='$::NS_COMMANDS' $attrs>$x</command></iq>"
}

# {status sessionid actions default notes-count form-fieldcount-or-""}, the
# interesting shape of a <command/> reply.
proc readReply {} {
    set r [got]
    set cmd [xsearch $r command -ns $::NS_COMMANDS -get node]
    set acts {}
    set default ""
    set an [xsearch $cmd actions -get node]
    if {$an ne ""} {
        foreach c [dict get $an children] { lappend acts [dict get $c tag] }
        set default [attr $an execute]
    }
    set notes {}
    foreach n [xsearch $cmd note] {
        lappend notes [list [attr $n type] [dict get $n body]]
    }
    set formvars ""
    set fn [xsearch $cmd x -ns jabber:x:data -get node]
    if {$fn ne ""} {
        set form [::tacky::forms::parse $fn]
        set formvars {}
        foreach f [dict get $form fields] { lappend formvars [dict get $f var] }
    }
    list [attr $cmd node] [attr $cmd sessionid] [attr $cmd status] $acts $default $notes $formvars
}

# -- scripted CMD: logs every REQ, answers from a pre-loaded queue of STAGEs ----------

proc pushStage {s} { lappend ::stages $s }
proc scriptedCmd {h req} {
    lappend ::calls $req
    set s [lindex $::stages 0]
    set ::stages [lrange $::stages 1 end]
    return $s
}
proc reset {} { set ::calls {}; set ::stages {} }

proc logs {level} {
    set out {}
    foreach ev $::events {
        if {[dict get $ev type] eq "log" && [dict get $ev level] eq $level} { lappend out [dict get $ev text] }
    }
    return $out
}

# -- disco queries and their answers ---------------------------------------------------

proc discoQuery {kind id to args} {
    array set a {-node "" -from u@example.test}
    array set a $args
    set ns [expr {$kind eq "info" ? "http://jabber.org/protocol/disco#info" : "http://jabber.org/protocol/disco#items"}]
    set nodeAttr [expr {$a(-node) ne "" ? " node='$a(-node)'" : ""}]
    return "<iq type='get' id='$id' from='$a(-from)' to='$to'><query xmlns='$ns'$nodeAttr/></iq>"
}
proc discoInfo {} {
    set r [got]
    set q [lindex [dict get $r children] 0]
    set ids {}
    set feats {}
    foreach c [dict get $q children] {
        switch -- [dict get $c tag] {
            identity { lappend ids [list [attr $c category] [attr $c type]] }
            feature  { lappend feats [attr $c var] }
        }
    }
    list $ids [lsort $feats]
}
proc discoItemNodes {} {
    set r [got]
    set q [lindex [dict get $r children] 0]
    set out {}
    foreach c [dict get $q children] {
        if {[dict get $c tag] eq "item"} { lappend out [attr $c node] }
    }
    lsort $out
}

# -- single-stage execute ------------------------------------------------------------

test adhoc-single-stage-execute-completes {a command with no <actions/> in its stage completes in one round trip, with a minted sessionid and no actions element on the wire} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command greet -name Greet -command scriptedCmd
    pushStage {status completed notes {{type info text "done"}}}
    peer send-xml [commandXml c1 greet]
    set r [readReply]
    set req [lindex $::calls 0]
    list [regexp {^[0-9a-f]{32}$} [lindex $r 1]] [lrange $r 0 0] [lrange $r 2 end] \
        [dict get $req first] [dict get $req action] [dict get $req sessionid] [dict get $req state]
} -result {1 greet {completed {} {} {{info done}} {}} 1 execute {} {}}

# -- multi-stage: state round-trips through next, prev, complete --------------------

proc stageCmd {h req} {
    lappend ::calls $req
    switch -- [dict get $req action] {
        execute {
            return [dict create status executing actions {next} default next state step1]
        }
        next {
            if {[dict get $req state] eq "step1"} {
                return [dict create status executing actions {prev complete} default complete state step2]
            }
            return [dict create status executing actions {prev} default prev state unexpected]
        }
        prev {
            return [dict create status executing actions {next complete} default next state step1]
        }
        complete {
            return [dict create status completed state done]
        }
    }
}

test adhoc-multi-stage-round-trips-state-through-next-prev-complete {state comes back in the next REQ exactly as the previous STAGE set it, the actions/default on the wire match each stage, the sessionid stays the same throughout, and prev goes backward} {*}$common -body {
    up
    set ::calls {}
    tacky::xmpp::component adhoc $::H command wizard -name Wizard -command stageCmd
    peer send-xml [commandXml m1 wizard -action execute]
    set r1 [readReply]
    set sid [lindex $r1 1]
    peer send-xml [commandXml m2 wizard -sessionid $sid -action next]
    set r2 [readReply]
    peer send-xml [commandXml m3 wizard -sessionid $sid -action prev]
    set r3 [readReply]
    peer send-xml [commandXml m4 wizard -sessionid $sid -action complete]
    set r4 [readReply]
    list [lrange $r1 2 4] [lrange $r2 2 4] [lrange $r3 2 4] [lrange $r4 2 4] \
        [lmap c $::calls { list [dict get $c action] [dict get $c first] [dict get $c state] }] \
        [expr {[lindex $r2 1] eq $sid && [lindex $r3 1] eq $sid && [lindex $r4 1] eq $sid}]
} -result {{executing next next} {executing {prev complete} complete} {executing {next complete} next} {completed {} {}} {{execute 1 {}} {next 0 step1} {prev 0 step2} {complete 0 step1}} 1}

# -- cancel: always reaches CMD, forced to canceled ----------------------------------

proc cancelAwareCmd {h req} {
    lappend ::calls $req
    if {[dict get $req action] eq "cancel"} {
        return [dict create status executing actions {next} default next]
    }
    return [dict create status executing actions {next} default next state mid]
}

test adhoc-cancel-always-reaches-cmd-with-status-forced-to-canceled {cancel reaches CMD even though the last stage did not list it, and the reply is canceled no matter what CMD returns; the session is gone after} {*}$common -body {
    up
    set ::calls {}
    tacky::xmpp::component adhoc $::H command job -name Job -command cancelAwareCmd
    peer send-xml [commandXml x1 job -action execute]
    set r1 [readReply]
    set sid [lindex $r1 1]
    peer send-xml [commandXml x2 job -sessionid $sid -action cancel]
    set r2 [readReply]
    peer send-xml [commandXml x3 job -sessionid $sid -action next]
    set r3 [got]
    list [lrange $r1 2 4] [lrange $r2 2 4] [llength $::calls] [condition $r3] [appcond $r3]
} -result {{executing next next} {canceled {} {}} 2 {modify bad-request} bad-sessionid}

# -- a fresh cancel with no session is still answered, calling CMD once -------------

test adhoc-a-fresh-cancel-with-no-session-still-reaches-cmd {canceling a command never opened still calls CMD (first 1, no sessionid) and is answered canceled with a sessionid} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command job2 -name Job2 -command scriptedCmd
    pushStage {status executing}
    peer send-xml [commandXml f1 job2 -action cancel]
    set r [readReply]
    set req [lindex $::calls 0]
    list [lrange $r 2 4] [dict get $req first] [dict get $req sessionid] [dict get $req action] \
        [regexp {^[0-9a-f]{32}$} [lindex $r 1]]
} -result {{canceled {} {}} 1 {} cancel 1}

# -- bad sessionid: unknown, or another requester's ----------------------------------

test adhoc-bad-sessionid-is-bad-request-with-the-app-condition {an unknown sessionid, and another requester's live one, both answer bad-request with bad-sessionid, from the session's owner still works} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command priv -name Priv -command scriptedCmd
    pushStage {status executing actions {complete} default complete}
    peer send-xml [commandXml s1 priv -action execute -from alice@example.test]
    set sid [lindex [readReply] 1]
    peer send-xml [commandXml s2 priv -sessionid nosuchsession -action complete -from alice@example.test]
    set bad [got]
    peer send-xml [commandXml s3 priv -sessionid $sid -action complete -from mallory@example.test]
    set stolen [got]
    pushStage {status completed}
    peer send-xml [commandXml s4 priv -sessionid $sid -action complete -from alice@example.test]
    set ok [readReply]
    list [condition $bad] [appcond $bad] [condition $stolen] [appcond $stolen] [lrange $ok 2 2]
} -result {{modify bad-request} bad-sessionid {modify bad-request} bad-sessionid completed}

# -- bad action: outside the enum, or not offered by the last stage -----------------

test adhoc-bad-action-is-bad-request-with-the-app-condition {an action outside the five XEP-0050 actions, and one the last stage did not list, both answer bad-request with bad-action} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command p -name P -command scriptedCmd
    pushStage {status executing actions {next} default next}
    peer send-xml [commandXml a1 p -action frobnicate]
    set bogus [got]
    pushStage {status executing actions {next} default next}
    peer send-xml [commandXml a2 p -action execute]
    set sid [lindex [readReply] 1]
    peer send-xml [commandXml a3 p -sessionid $sid -action complete]
    set notoffered [got]
    list [condition $bogus] [appcond $bogus] [condition $notoffered] [appcond $notoffered]
} -result {{modify bad-request} bad-action {modify bad-request} bad-action}

test adhoc-execute-in-a-session-is-the-stages-default-action {within a session, execute is the action the last stage named as its default (XEP-0050 3.4), and CMD hears that action} {*}$common -body {
    up
    set ::calls {}
    tacky::xmpp::component adhoc $::H command wizard2 -name Wizard -command stageCmd
    peer send-xml [commandXml e1 wizard2 -action execute]
    set sid [lindex [readReply] 1]
    peer send-xml [commandXml e2 wizard2 -sessionid $sid]
    set r2 [readReply]
    peer send-xml [commandXml e3 wizard2 -sessionid $sid -action execute]
    set r3 [readReply]
    list [lrange $r2 2 4] [lrange $r3 2 2] [lmap c $::calls { dict get $c action }]
} -result {{executing {prev complete} complete} completed {execute next complete}}

test adhoc-a-stage-the-wire-cannot-carry-is-internal-server-error {a STAGE naming an unknown action, a default it does not list, or a note of an unknown type is the host's bug: internal-server-error, the reason only in a log event} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command broken -name Broken -command scriptedCmd
    set out {}
    foreach stage {
        {status executing actions {next frobnicate} default next}
        {status executing actions {next} default complete}
        {status completed notes {{type shout text hi}}}
    } {
        pushStage $stage
        peer send-xml [commandXml b[llength $out] broken -action execute]
        lappend out [condition [got]]
    }
    settle 50
    list $out [llength [lsearch -all -glob [logs error] *adhoc:*]] [dict get [tacky::xmpp::component status $::H] sessions]
} -result {{{cancel internal-server-error} {cancel internal-server-error} {cancel internal-server-error}} 3 0}

# -- forbidden: -allow denies, and an unknown node is item-not-found ----------------

proc allowOnlyAlice {h from node} { return [expr {$from eq "alice@example.test"}] }

test adhoc-forbidden-when-allow-denies-and-unknown-node-is-item-not-found {-allow denies mallory and permits alice; a node nobody registered is item-not-found} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command gate -name Gate -command scriptedCmd -allow allowOnlyAlice
    peer send-xml [commandXml g1 gate -action execute -from mallory@example.test]
    set denied [got]
    pushStage {status completed}
    peer send-xml [commandXml g2 gate -action execute -from alice@example.test]
    set allowed [readReply]
    peer send-xml [commandXml g3 nosuchnode -action execute -from alice@example.test]
    set unknown [got]
    list [condition $denied] [lrange $allowed 2 2] [condition $unknown]
} -result {{auth forbidden} completed {cancel item-not-found}}

proc allowThrows {h from node} { error "allow broke" }

test adhoc-an-allow-that-throws-denies-and-spares-the-others {an -allow that throws is a denial (forbidden, logged at warn), and disco#items still lists the other commands} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command fine -name Fine -command scriptedCmd
    tacky::xmpp::component adhoc $::H command flaky -name Flaky -command scriptedCmd -allow allowThrows
    peer send-xml [commandXml w1 flaky -action execute]
    set denied [got]
    peer send-xml [discoQuery items w2 comp.example.test -node $::NS_COMMANDS]
    set items [discoItemNodes]
    settle 50
    list [condition $denied] $items [expr {[llength [logs warn]] > 0}] [llength $::calls]
} -result {{auth forbidden} fine 1 0}

test adhoc-registering-a-command-again-replaces-its-features {a command registered again under its node keeps its identity and the commands and data features, and its own -features are replaced} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command re -name Re -command scriptedCmd -features {urn:test:a}
    tacky::xmpp::component adhoc $::H command re -name Re2 -command scriptedCmd -features {urn:test:b}
    peer send-xml [discoQuery info q1 comp.example.test -node re]
    discoInfo
} -result {{{automation command-node}} {http://jabber.org/protocol/commands jabber:x:data urn:test:b}}

# -- session timeout: CMD gets cancel/timeout 1, nothing is sent --------------------

test adhoc-session-timeout-calls-cmd-with-cancel-and-sends-nothing {a session idle past -session-timeout calls CMD with action cancel and timeout 1 in REQ (from the requester's JID as it came), nothing goes on the wire, and the sessionid is gone after} {*}$common -body {
    up -session-timeout 150
    reset
    tacky::xmpp::component adhoc $::H command slow -name Slow -command scriptedCmd
    pushStage {status executing actions {complete} default complete state waiting}
    peer send-xml [commandXml t1 slow -action execute -from u@example.test/desk]
    set sid [lindex [readReply] 1]
    settle 400
    set req [lindex $::calls end]
    pushStage {status completed}
    peer send-xml [commandXml t2 slow -sessionid $sid -action complete -from u@example.test/desk]
    set after [got 300]
    list [dict get $req action] [dict get $req timeout] [dict get $req state] \
        [llength $::calls] [condition $after] [dict get $req from]
} -result {cancel 1 waiting 2 {modify bad-request} u@example.test/desk}

# -- max-sessions: resource-constraint, then room again once one finishes ----------

test adhoc-max-sessions-refuses-a-new-one-with-resource-constraint {a second fresh execute over -max-sessions 1 while one is open is resource-constraint; completing the first makes room again} {*}$common -body {
    up -max-sessions 1
    reset
    tacky::xmpp::component adhoc $::H command one -name One -command scriptedCmd
    pushStage {status executing actions {complete} default complete}
    peer send-xml [commandXml n1 one -action execute]
    set sid [lindex [readReply] 1]
    peer send-xml [commandXml n2 one -action execute]
    set full [got]
    pushStage {status completed}
    peer send-xml [commandXml n3 one -sessionid $sid -action complete]
    readReply
    pushStage {status executing actions {complete} default complete}
    peer send-xml [commandXml n4 one -action execute]
    set again [readReply]
    list [condition $full] [lrange $again 2 2]
} -result {{wait resource-constraint} executing}

# -- the reply's actions, notes and form ---------------------------------------------

test adhoc-the-reply-carries-actions-notes-and-a-form {an executing stage's actions and default, its notes (one per note, type and text) and its form (offered, every field present) all land on the wire} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command form1 -name Form1 -command scriptedCmd
    pushStage {status executing actions {next complete} default next \
        notes {{type info text "fill it in"} {type warn text "careful"}} \
        form {type form fields {{var name type text-single label Name required 1 value {}} \
            {var ok type boolean label OK required 0 value {}}}}}
    peer send-xml [commandXml fo1 form1 -action execute]
    readReply
} -result {form1 * executing {next complete} next {{info {fill it in}} {warn careful}} {name ok}} -match glob

# -- disco wiring: the commands node, the root feature, each command's own node ------

test adhoc-wires-the-commands-node-the-root-feature-and-each-commands-own-node {the commands node gets identity automation/command-list and its own feature, the root gets the commands feature, and a command's own node gets identity automation/command-node plus its features, the commands namespace and jabber:x:data} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command one -name One -command scriptedCmd -features {urn:test:extra}
    peer send-xml [discoQuery info r1 comp.example.test -node $::NS_COMMANDS]
    set cmdsNode [discoInfo]
    peer send-xml [discoQuery info r2 comp.example.test]
    set root [discoInfo]
    peer send-xml [discoQuery info r3 comp.example.test -node one]
    set oneNode [discoInfo]
    list $cmdsNode [lindex $root 1] [lindex $oneNode 0] [lindex $oneNode 1]
} -result {{{{automation command-list}} http://jabber.org/protocol/commands} {http://jabber.org/protocol/commands http://jabber.org/protocol/disco#info http://jabber.org/protocol/disco#items} {{automation command-node}} {http://jabber.org/protocol/commands jabber:x:data urn:test:extra}}

test adhoc-items-of-the-commands-node-are-filtered-by-allow {disco#items of the commands node lists only the commands this requester's -allow permits} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command open -name Open -command scriptedCmd
    tacky::xmpp::component adhoc $::H command gated -name Gated -command scriptedCmd -allow allowOnlyAlice
    peer send-xml [discoQuery items i1 comp.example.test -node $::NS_COMMANDS -from alice@example.test]
    set forAlice [discoItemNodes]
    peer send-xml [discoQuery items i2 comp.example.test -node $::NS_COMMANDS -from mallory@example.test]
    set forMallory [discoItemNodes]
    list $forAlice $forMallory
} -result {{gated open} open}

test adhoc-forget-removes-its-disco-registrations {forgetting the only command drops its own node, the commands node and the root's feature, back to item-not-found and no commands feature} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command solo -name Solo -command scriptedCmd
    tacky::xmpp::component adhoc $::H forget solo
    peer send-xml [discoQuery info f1 comp.example.test -node solo]
    set node [got]
    peer send-xml [discoQuery info f2 comp.example.test -node $::NS_COMMANDS]
    set cmds [got]
    peer send-xml [discoQuery info f3 comp.example.test]
    set root [discoInfo]
    list [condition $node] [condition $cmds] [lsearch [lindex $root 1] $::NS_COMMANDS]
} -result {{cancel item-not-found} {cancel item-not-found} -1}

# -- destroy leaves no timer ----------------------------------------------------------

test adhoc-destroy-leaves-no-timer {destroy with a session's timeout timer still pending cancels it; nothing of the package is left in after info} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command d -name D -command scriptedCmd
    pushStage {status executing actions {complete} default complete}
    peer send-xml [commandXml z1 d -action execute]
    readReply
    set H $::H
    tacky::xmpp::component destroy $::H
    set left {}
    foreach a [after info] {
        set script [lindex [after info $a] 0]
        if {[string match *::tacky::xmpp::component::* $script]} { lappend left $script }
    }
    list $left [catch {tacky::xmpp::component status $H}]
} -result {{} 1}

# -- deferred stages: {status deferred}, then adhoc resume / adhoc fail ----------------

# The ticket of CMD's Nth REQ (1-based), once CMD has been called that often
# (each request crosses the stream first).
proc ticketOf {n} {
    set end [expr {[clock milliseconds] + 2000}]
    while {[llength $::calls] < $n} {
        if {[clock milliseconds] > $end} { error "CMD was called [llength $::calls] times, not $n" }
        settle 10
    }
    dict get [lindex $::calls [expr {$n - 1}]] ticket
}
proc nothingFor {{ms 150}} { expr {[peer wait stanza $ms] eq ""} }

test adhoc-deferred-fresh-execute-is-answered-by-resume {a CMD returning {status deferred} leaves the request open, REQ carries a ticket, and resume with a STAGE sends that stage as the reply (a session opened when it is executing); a second resume of the same ticket returns 0 and sends nothing} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command slow -name Slow -command scriptedCmd
    pushStage {status deferred}
    peer send-xml [commandXml d1 slow -action execute]
    set quiet [nothingFor]
    set t [ticketOf 1]
    set ok [tacky::xmpp::component adhoc $::H resume $t {status executing actions {complete} default complete state s1}]
    set r [readReply]
    set again [tacky::xmpp::component adhoc $::H resume $t {status completed}]
    list $quiet [regexp {^[0-9a-f]{32}$} $t] $ok [lrange $r 2 4] $again [nothingFor] \
        [dict get [tacky::xmpp::component status $::H] sessions]
} -result {1 1 1 {executing complete complete} 0 1 1}

test adhoc-deferred-continuing-stage-is-resumed-and-the-session-moves-on {a deferred next is answered by resume with the next stage; the session's state is the resumed STAGE's, and a completed resume closes the session} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command slow -name Slow -command scriptedCmd
    pushStage {status executing actions {next} default next state one}
    peer send-xml [commandXml d1 slow -action execute]
    set sid [lindex [readReply] 1]
    pushStage {status deferred}
    peer send-xml [commandXml d2 slow -sessionid $sid -action next]
    set quiet [nothingFor]
    tacky::xmpp::component adhoc $::H resume [ticketOf 2] {status executing actions {complete} default complete state two}
    set r2 [readReply]
    pushStage {status completed}
    peer send-xml [commandXml d3 slow -sessionid $sid -action complete]
    set r3 [readReply]
    list $quiet [lrange $r2 2 4] [dict get [lindex $::calls end] state] [lindex $r3 2] \
        [dict get [tacky::xmpp::component status $::H] sessions] [expr {[lindex $r2 1] eq $sid}]
} -result {1 {executing complete complete} two completed 0 1}

test adhoc-deferred-stage-not-resumed-times-out-remote-server-timeout {a ticket not resumed within -defer-timeout answers remote-server-timeout (type wait), logs a warning, and is spent (resume returns 0); a continuing session stays at its last stage and takes the action again} {*}$common -body {
    up -defer-timeout 100
    reset
    tacky::xmpp::component adhoc $::H command slow -name Slow -command scriptedCmd
    pushStage {status executing actions {next} default next state one}
    peer send-xml [commandXml d1 slow -action execute]
    set sid [lindex [readReply] 1]
    pushStage {status deferred}
    peer send-xml [commandXml d2 slow -sessionid $sid -action next]
    set t [ticketOf 2]
    set e [got 2000]
    set late [tacky::xmpp::component adhoc $::H resume $t {status completed}]
    pushStage {status completed}
    peer send-xml [commandXml d3 slow -sessionid $sid -action next]
    set r3 [readReply]
    list [attr $e id] [condition $e] $late [lindex $r3 2] [dict get [lindex $::calls end] state] \
        [expr {[llength [lsearch -all [logs warn] "*not*resumed*"]] == 1}]
} -result {d2 {wait remote-server-timeout} 0 completed one 1}

test adhoc-deferred-fresh-run-that-times-out-opens-no-session {a fresh run whose ticket times out leaves no session behind} {*}$common -body {
    up -defer-timeout 80
    reset
    tacky::xmpp::component adhoc $::H command slow -name Slow -command scriptedCmd
    pushStage {status deferred}
    peer send-xml [commandXml d1 slow -action execute]
    set e [got 2000]
    list [condition $e] [dict get [tacky::xmpp::component status $::H] sessions]
} -result {{wait remote-server-timeout} 0}

test adhoc-busy-session-refuses-other-actions-and-cancel-answers-both-requests {while a session's stage is deferred another next is bad-request and CMD is not called; cancel reaches CMD, the open request is answered canceled first and the cancel after it, and resume of the dropped ticket returns 0} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command slow -name Slow -command scriptedCmd
    pushStage {status executing actions {next} default next}
    peer send-xml [commandXml d1 slow -action execute]
    set sid [lindex [readReply] 1]
    pushStage {status deferred}
    peer send-xml [commandXml d2 slow -sessionid $sid -action next]
    set t [ticketOf 2]
    set n [llength $::calls]
    peer send-xml [commandXml d3 slow -sessionid $sid -action next]
    set busy [got]
    set called [expr {[llength $::calls] - $n}]
    pushStage {status canceled}
    peer send-xml [commandXml d4 slow -sessionid $sid -action cancel]
    set c1 [got]
    set c2 [got]
    list [attr $busy id] [condition $busy] $called \
        [attr $c1 id] [xsearch $c1 command -get @status] [attr $c2 id] [xsearch $c2 command -get @status] \
        [dict get [lindex $::calls end] action] [tacky::xmpp::component adhoc $::H resume $t {status completed}] \
        [nothingFor]
} -result {d3 {modify bad-request} 0 d2 canceled d4 canceled cancel 0 1}

test adhoc-deferred-session-is-not-timed-out-while-its-ticket-is-open {-session-timeout does not run while a stage is deferred; resume restarts it} {*}$common -body {
    up -session-timeout 100 -defer-timeout 5000
    reset
    tacky::xmpp::component adhoc $::H command slow -name Slow -command scriptedCmd
    pushStage {status executing actions {next} default next}
    peer send-xml [commandXml d1 slow -action execute]
    set sid [lindex [readReply] 1]
    pushStage {status deferred}
    peer send-xml [commandXml d2 slow -sessionid $sid -action next]
    settle 300
    set before [llength $::calls]
    tacky::xmpp::component adhoc $::H resume [ticketOf 2] {status executing actions {next} default next}
    readReply
    pushStage {status canceled}
    settle 300
    list $before [llength $::calls] [dict get [lindex $::calls end] action] [dict exists [lindex $::calls end] timeout]
} -result {2 3 cancel 1}

test adhoc-fail-answers-a-deferred-request-with-an-iq-error {adhoc fail TICKET CONDITION answers the open request with that error (and its text) and returns 1, a second fail returns 0; a condition outside RFC 6120 is a Tcl error that leaves the ticket open} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command slow -name Slow -command scriptedCmd
    pushStage {status deferred}
    peer send-xml [commandXml d1 slow -action execute]
    set t [ticketOf 1]
    set bad [catch {tacky::xmpp::component adhoc $::H fail $t no-such-condition} err]
    set ok [tacky::xmpp::component adhoc $::H fail $t not-acceptable -text "wrong code"]
    set e [got]
    list $bad $ok [attr $e id] [condition $e] [xsearch $e error text -get body] \
        [tacky::xmpp::component adhoc $::H fail $t not-acceptable]
} -result {1 1 d1 {modify not-acceptable} {wrong code} 0}

test adhoc-resume-with-an-unusable-stage-answers-internal-server-error {resume with a STAGE the wire cannot carry (or one deferred again) answers the open request internal-server-error and is a Tcl error} {*}$common -body {
    up
    reset
    tacky::xmpp::component adhoc $::H command slow -name Slow -command scriptedCmd
    pushStage {status deferred}
    pushStage {status deferred}
    peer send-xml [commandXml d1 slow -action execute]
    set t1 [ticketOf 1]
    set c1 [catch {tacky::xmpp::component adhoc $::H resume $t1 {status nonsense}}]
    set e1 [got]
    peer send-xml [commandXml d2 slow -action execute]
    set t2 [ticketOf 2]
    set c2 [catch {tacky::xmpp::component adhoc $::H resume $t2 {status deferred}} m2]
    set e2 [got]
    list $c1 [condition $e1] $c2 $m2 [condition $e2]
} -result {1 {cancel internal-server-error} 1 {adhoc: a resumed STAGE cannot be deferred again} {cancel internal-server-error}}
