# tacky_adhoc's responder (tacky/xmpp/discovery/adhoc.tcl) against a minimal fake
# entity, no stream: the module is sourced on its own over tacky::xmpp, as a
# component loads it, and talks only to the entity interface of
# /data/another-im's shared-modules contract (kind, cget -jid, iq
# handler/respond, after/cancel, log, disco, bob). The fake's router answers
# a handler's ::tacky::xmpp::fail with that error and any other throw with
# internal-server-error, as both real routers do; its timers fire only when
# a test says so. The wire cases are test_component_adhoc.tcl's; here are
# the module's own: CMD and ALLOW called without a handle, the disco
# registrations, STAGE data (XEP-0231 inline after the form), timers through
# the entity, destroy, and the client half staying a client's.
package require tcltest
namespace import ::tcltest::*
package require tacky::core::type
package require tacky::xmpp

source [file normalize [file join [file dirname [info script]] .. .. tacky xmpp discovery adhoc.tcl]]

set ::NS_COMMANDS http://jabber.org/protocol/commands
set ::NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas

# ::tacky::xmpp::fail as the contract has it, for a tree that has none yet.
if {[info commands ::tacky::xmpp::fail] eq ""} {
    proc ::tacky::xmpp::fail {condition args} {
        set conds {
            bad-request modify conflict cancel feature-not-implemented cancel forbidden auth
            gone cancel internal-server-error cancel item-not-found cancel jid-malformed modify
            not-acceptable modify not-allowed cancel not-authorized auth policy-violation modify
            recipient-unavailable wait redirect modify registration-required auth
            remote-server-not-found cancel remote-server-timeout wait resource-constraint wait
            service-unavailable cancel subscription-required auth undefined-condition cancel
            unexpected-request wait
        }
        if {![dict exists $conds $condition]} { error "\"$condition\" is not a stanza error condition" }
        set o [dict merge {-type "" -text "" -app ""} $args]
        set type [dict get $o -type]
        if {$type eq ""} { set type [dict get $conds $condition] }
        return -code error -errorcode [list TACKY XMPP FAIL $condition $type \
            [dict get $o -text] [dict get $o -app]] "refused: $condition"
    }
}

# -- the fake entity -----------------------------------------------------------------

tacky::type fake_entity {
    option -jid comp.example.test
    option -kind component
    variable handlers -array {}
    variable timers {}
    variable tseq 0
    # What went out (iq answers), what was logged, the disco table:
    # {identity NODE} -> {{CAT TYPE} ..}, {feature NODE} -> {VAR ..}, {items NODE} -> CMD.
    variable sent {}
    variable logs {}
    variable disco {}
    variable served {}
    component adhoc -public adhoc

    constructor args {
        $self configurelist $args
        set adhoc [tacky_adhoc $self.adhoc -client $self]
    }
    destructor {
        catch {$adhoc destroy}
        set timers {}
    }

    method kind {} { return $options(-kind) }
    method write {node} { lappend sent $node }
    method log {level text} { lappend logs [list $level $text] }
    method emit {args} {}

    method iq {verb args} {
        switch -- $verb {
            handler   { lassign $args type ns cmd; set handlers($type,$ns) $cmd }
            unhandler { lassign $args type ns; unset -nocomplain handlers($type,$ns) }
            respond {
                array set o {-type result -payload ""}
                array set o $args
                set iq [j iq -type $o(-type) -id [xsearch $o(-for) -get @id] \
                    -to [xsearch $o(-for) -get @from] -from $options(-jid) {
                    if {$o(-payload) ne ""} { j #as-is $o(-payload) }
                }]
                lappend sent $iq
            }
            default { error "fake iq $verb" }
        }
    }

    method after {ms script} {
        set t fake.t[incr tseq]
        dict set timers $t [list $ms $script]
        return $t
    }
    method cancel {t} { dict unset timers $t }

    # The shared disco module's registration verbs, as a table.
    method disco {what args} {
        set remove [expr {$what eq "remove"}]
        if {$remove} { set args [lassign $args what] }
        set node ""
        if {[lindex $args end-1] eq "-node"} {
            set node [lindex $args end]
            set args [lrange $args 0 end-2]
        }
        switch -- $what {
            identity { set key [list identity $node]; set v [lrange $args 0 1] }
            feature  { set key [list feature $node]; set v [lindex $args 0] }
            listing {
                if {$remove} {
                    dict unset disco [list items $node]
                } else {
                    dict set disco [list items $node] [lindex $args 1]
                }
                return
            }
        }
        set cur [expr {[dict exists $disco $key] ? [dict get $disco $key] : {}}]
        if {$remove} {
            set cur [lsearch -all -inline -not -exact $cur $v]
            if {![llength $cur]} { dict unset disco $key; return }
        } elseif {$v ni $cur} {
            lappend cur $v
        }
        dict set disco $key $cur
    }

    method bob {verb cid} {
        if {$verb ne "data"} { error "fake bob $verb" }
        if {![dict exists $served $cid]} { error "not served: $cid" }
        return [::tacky::bob::data $cid image/png [dict get $served $cid] 30]
    }
    method serve {bytes} {
        set cid [::tacky::bob::cid $bytes]
        dict set served $cid $bytes
        return $cid
    }

    # -- the test's handles --------------------------------------------------------

    # An inbound iq through the router: a fail is that error, a throw
    # internal-server-error (logged).
    method feed {iq} {
        set type [xsearch $iq -get @type]
        set ns [xsearch $iq 0 -get ns]
        if {![info exists handlers($type,$ns)]} {
            $self iq respond -for $iq -type error -payload [Err service-unavailable cancel]
            return
        }
        if {[catch {{*}$handlers($type,$ns) $iq} msg opts]} {
            if {![llength [info commands $self]]} return
            set ec [dict get $opts -errorcode]
            if {[lrange $ec 0 2] eq {TACKY XMPP FAIL}} {
                lassign [lrange $ec 3 end] cond etype text app
                $self iq respond -for $iq -type error -payload [Err $cond $etype $text $app]
            } else {
                $self log error "handler failed: $msg"
                $self iq respond -for $iq -type error -payload [Err internal-server-error cancel]
            }
        }
    }
    proc Err {cond type {text ""} {app ""}} {
        j error -type $type {
            j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
            if {$text ne ""} { j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text }
            if {$app ne ""} { j #as-is $app }
        }
    }
    method sent {} { set s $sent; set sent {}; return $s }
    method logs {} { return $logs }
    method discotable {} { return $disco }
    method timers {} { return $timers }
    # Fires the timers whose script names WORD (all, when "").
    method fire {{word ""}} {
        dict for {t v} $timers {
            set script [lindex $v 1]
            if {$word ne "" && [lsearch -glob $script *$word*] < 0} continue
            dict unset timers $t
            {*}$script
        }
    }
    method handled {} { return [array names handlers] }
    method module {} { return $adhoc }
}

# -- helpers -----------------------------------------------------------------------

proc mk {args} { fake_entity create ::E {*}$args }
proc cleanup {} { catch {::E destroy} }
set common {-setup mk -cleanup cleanup}

proc cmdIq {id node args} {
    array set a {-sessionid "" -action "" -from u@example.test/r -values {}}
    array set a $args
    set attrs [list -node $node]
    if {$a(-sessionid) ne ""} { lappend attrs -sessionid $a(-sessionid) }
    if {$a(-action) ne ""} { lappend attrs -action $a(-action) }
    j iq -type set -id $id -from $a(-from) -to comp.example.test {
        j command -ns $::NS_COMMANDS {*}$attrs {
            if {[llength $a(-values)]} {
                j x -ns jabber:x:data -type submit {
                    foreach {var val} $a(-values) { j field -var $var { j value -body $val } }
                }
            }
        }
    }
}

# The one stanza sent since the last call.
proc out {} {
    set s [::E sent]
    if {[llength $s] != 1} { error "sent [llength $s] stanzas, not one" }
    lindex $s 0
}
# {status sessionid actions default} of a <command/> reply.
proc reply {r} {
    set c [xsearch $r command -get node]
    set acts {}
    set an [xsearch $c actions -get node]
    if {$an ne ""} { foreach k [dict get $an children] { lappend acts [dict get $k tag] } }
    list [xsearch $c -get @status] [xsearch $c -get @sessionid] $acts [xsearch $c actions -get @execute]
}
# {type condition appcondition} of an iq error.
proc errOf {r} {
    set e [xsearch $r error -get node]
    set cond ""
    set app ""
    foreach k [dict get $e children] {
        if {[dict get $k tag] eq "text"} continue
        if {$cond eq ""} { set cond [dict get $k tag] } else { set app [dict get $k tag] }
    }
    list [xsearch $e -get @type] $cond $app
}

proc pushStage {s} { lappend ::stages $s }
proc scripted {req} {
    lappend ::calls $req
    set s [lindex $::stages 0]
    set ::stages [lrange $::stages 1 end]
    return $s
}
proc reset {} { set ::calls {}; set ::stages {} }

# -- REQ, STAGE, CMD with no handle --------------------------------------------------

test adhoc-shared-cmd-is-called-with-req-alone {CMD is {*}CMD REQ (no handle in front), the reply goes back through iq respond, and the handler is registered on the entity once} {*}$common -body {
    reset
    E adhoc command greet -name Greet -command scripted
    E adhoc command other -name Other -command scripted
    pushStage {status completed notes {{type info text done}}}
    E feed [cmdIq c1 greet]
    set r [out]
    set req [lindex $::calls 0]
    list [E handled] [xsearch $r -get @type] [xsearch $r -get @id] [lindex [reply $r] 0] \
        [regexp {^[0-9a-f]{32}$} [lindex [reply $r] 1]] [lsort [dict keys $req]] [dict get $req from] \
        [xsearch $r command note -get body]
} -result {set,http://jabber.org/protocol/commands result c1 completed 1 {action first form from node sessionid state ticket to values} u@example.test/r done}

proc wizard {req} {
    lappend ::calls [list [dict get $req action] [dict get $req state] [dict get $req values]]
    switch -- [dict get $req action] {
        execute  { return {status executing actions {next} state one form {type form fields {{var a type text-single}}}} }
        next     { return {status executing actions {prev complete} default complete state two} }
        prev     { return {status executing actions {next} state one} }
        complete { return {status completed state done} }
    }
}

test adhoc-shared-a-session-carries-state-and-execute-is-the-default {state comes back with the next REQ, the values of a submitted form reach CMD, execute within a session is the stage's default, and the session closes on completed} {*}$common -body {
    set ::calls {}
    E adhoc command wiz -name Wizard -command wizard
    E feed [cmdIq w1 wiz]
    set r1 [reply [out]]
    set sid [lindex $r1 1]
    E feed [cmdIq w2 wiz -sessionid $sid -action next -values {a hello}]
    set r2 [reply [out]]
    E feed [cmdIq w3 wiz -sessionid $sid]
    set r3 [reply [out]]
    list [lreplace $r1 1 1] [lreplace $r2 1 1] [lreplace $r3 1 1] $::calls [E adhoc sessions]
} -result {{executing next next} {executing {prev complete} complete} {completed {} {}} {{execute {} {}} {next one {a hello}} {complete two {}}} 0}

# -- refusals through ::tacky::xmpp::fail ---------------------------------------------

proc onlyAlice {from node} { expr {$from eq "alice@example.test"} }
proc allowBroken {from node} { error broken }

test adhoc-shared-refusals-are-raised-for-the-router {unknown node, -allow denying (ALLOW called as {*}ALLOW FROM NODE with the bare JID) or throwing, a malformed and a bad action, a bad and an expired sessionid all reach the entity's router as ::tacky::xmpp::fail errors} {*}$common -body {
    reset
    E adhoc command gate -name Gate -command scripted -allow onlyAlice
    E adhoc command flaky -name Flaky -command scripted -allow allowBroken
    E adhoc command open -name Open -command scripted
    set out {}
    E feed [cmdIq a1 nosuch]
    lappend out [errOf [out]]
    E feed [cmdIq a2 gate -from mallory@example.test/x]
    lappend out [errOf [out]]
    E feed [cmdIq a3 flaky]
    lappend out [errOf [out]]
    E feed [cmdIq a4 open -action frobnicate]
    lappend out [errOf [out]]
    E feed [cmdIq a5 open -action next]
    lappend out [errOf [out]]
    E feed [cmdIq a6 open -sessionid feed -action next]
    lappend out [errOf [out]]
    pushStage {status completed}
    E feed [cmdIq a7 gate -from Alice@example.test/y]
    set sid [lindex [reply [out]] 1]
    E feed [cmdIq a8 gate -from alice@example.test/y -sessionid $sid -action next]
    lappend out [errOf [out]]
    list $out [llength $::calls] [llength [lsearch -all -index 0 [E logs] warn]]
} -result {{{cancel item-not-found {}} {auth forbidden {}} {auth forbidden {}} {modify bad-request malformed-action} {modify bad-request bad-action} {modify bad-request bad-sessionid} {cancel not-allowed session-expired}} 1 1}

test adhoc-shared-a-stage-the-wire-cannot-carry-is-a-tcl-error {a STAGE with execute among its actions is a plain Tcl error out of the handler, which the router answers internal-server-error, and no session opens} {*}$common -body {
    reset
    E adhoc command bad -name Bad -command scripted
    pushStage {status executing actions {execute next}}
    E feed [cmdIq b1 bad]
    list [errOf [out]] [string match *implicit* [lindex [E logs] end 1]] [E adhoc sessions] [E timers]
} -result {{cancel internal-server-error {}} 1 0 {}}

# -- cancel, timeouts and limits on the entity's timers --------------------------------

test adhoc-shared-cancel-is-forced-canceled-without-form {cancel reaches CMD whatever the stage offered, the reply is canceled with CMD's notes and without its form, and the session's timer is cancelled on the entity} {*}$common -body {
    reset
    E adhoc command job -name Job -command scripted
    pushStage {status executing actions {next}}
    E feed [cmdIq x1 job]
    set sid [lindex [reply [out]] 1]
    set before [dict size [E timers]]
    pushStage {status executing notes {{type info text bye}} form {type form fields {{var x}}}}
    E feed [cmdIq x2 job -sessionid $sid -action cancel]
    set r [out]
    list $before [dict size [E timers]] [lindex [reply $r] 0] [xsearch $r command note -get body] \
        [llength [xsearch $r command x]] [dict get [lindex $::calls end] action]
} -result {1 0 canceled bye 0 cancel}

test adhoc-shared-session-timeout-runs-on-the-entitys-timer {the session's -session-timeout is an entity timer of that many ms; when it fires CMD hears cancel with timeout 1 and nothing is sent} {*}$common -body {
    reset
    E adhoc configure -session-timeout 1234
    E adhoc command slow -name Slow -command scripted
    pushStage {status executing actions {complete} state waiting}
    E feed [cmdIq t1 slow]
    set sid [lindex [reply [out]] 1]
    set ms [lindex [dict values [E timers]] 0 0]
    pushStage {status canceled}
    E fire SessionTimeout
    set req [lindex $::calls end]
    E feed [cmdIq t2 slow -sessionid $sid -action complete]
    list $ms [dict get $req action] [dict get $req timeout] [dict get $req state] [errOf [out]]
} -result {1234 cancel 1 waiting {cancel not-allowed session-expired}}

test adhoc-shared-limits-are-the-modules-options {-max-sessions and -max-sessions-per-jid are tacky_adhoc options: past them a fresh execute is resource-constraint} {*}$common -body {
    reset
    E adhoc configure -max-sessions 2 -max-sessions-per-jid 1
    E adhoc command one -name One -command scripted
    set out {}
    foreach {id from} {q1 m@example.test/a q2 m@example.test/b q3 a@example.test q4 b@example.test} {
        pushStage {status executing actions {complete}}
        E feed [cmdIq $id one -from $from]
        set r [out]
        lappend out [expr {[xsearch $r -get @type] eq "error" ? [lindex [errOf $r] 1] : [lindex [reply $r] 0]}]
    }
    list $out [E adhoc sessions]
} -result {{executing resource-constraint executing resource-constraint} 2}

# -- deferred stages -------------------------------------------------------------------

test adhoc-shared-deferred-resume-fail-and-timeout {a deferred stage is answered by resume (1, then 0), by fail with its condition, or past -defer-timeout by remote-server-timeout from the entity's timer} {*}$common -body {
    reset
    E adhoc configure -defer-timeout 777
    E adhoc command slow -name Slow -command scripted
    pushStage {status deferred}
    pushStage {status deferred}
    pushStage {status deferred}
    E feed [cmdIq d1 slow]
    E feed [cmdIq d2 slow]
    E feed [cmdIq d3 slow]
    set quiet [llength [E sent]]
    lassign [lmap c $::calls {dict get $c ticket}] t1 t2 t3
    set ms [lsort -unique [lmap v [dict values [E timers]] {lindex $v 0}]]
    set r1 [E adhoc resume $t1 {status completed}]
    set a1 [lindex [reply [out]] 0]
    set again [E adhoc resume $t1 {status completed}]
    set bad [catch {E adhoc fail $t2 no-such-condition}]
    set f2 [E adhoc fail $t2 not-acceptable -text nope]
    set e2 [out]
    E fire DeferTimeout
    set e3 [out]
    list $quiet $ms $r1 $a1 $again $bad $f2 [errOf $e2] [xsearch $e2 error text -get body] \
        [xsearch $e3 -get @id] [errOf $e3] [E adhoc resume $t3 {status completed}] [E timers]
} -result {0 777 1 completed 0 1 1 {modify not-acceptable {}} nope d3 {wait remote-server-timeout {}} 0 {}}

test adhoc-shared-busy-session-cancel-answers-both {while a continuing stage is deferred its session timer is off, another action is bad-request, and cancel answers the open request canceled before its own} {*}$common -body {
    reset
    E adhoc command slow -name Slow -command scripted
    pushStage {status executing actions {next}}
    E feed [cmdIq b1 slow]
    set sid [lindex [reply [out]] 1]
    pushStage {status deferred}
    E feed [cmdIq b2 slow -sessionid $sid -action next]
    set timers [lmap v [dict values [E timers]] {string match *DeferTimeout* [lindex $v 1]}]
    E feed [cmdIq b3 slow -sessionid $sid -action next]
    set busy [errOf [out]]
    pushStage {status canceled}
    E feed [cmdIq b4 slow -sessionid $sid -action cancel]
    set s [E sent]
    list $timers $busy [lmap r $s {list [xsearch $r -get @id] [lindex [reply $r] 0]}] [E timers]
} -result {1 {modify bad-request {}} {{b2 canceled} {b4 canceled}} {}}

# -- STAGE data: XEP-0231 inline after the form ------------------------------------------

test adhoc-shared-stage-data-puts-one-data-per-cid-after-the-form {a STAGE with data {CID ..} puts one <data xmlns='urn:xmpp:bob'/> per cid, from the entity's bob module, inside <command/> after the form} {*}$common -body {
    reset
    set c1 [E serve PNG-ONE]
    set c2 [E serve PNG-TWO]
    E adhoc command qr -name QR -command scripted
    pushStage [dict create status executing actions {complete} data [list $c1 $c2] \
        form {type form fields {{var qr type fixed}}}]
    E feed [cmdIq q1 qr]
    set r [out]
    set kids [dict get [xsearch $r command -get node] children]
    list [lmap k $kids {dict get $k tag}] [lmap d [xsearch $r command data -ns urn:xmpp:bob] {xsearch $d -get @cid}] \
        [lmap d [xsearch $r command data] {binary decode base64 [dict get $d body]}] [expr {[list $c1 $c2] eq [lmap d [xsearch $r command data] {xsearch $d -get @cid}]}]
} -result {{actions x data data} {sha1+* sha1+*} {PNG-ONE PNG-TWO} 1} -match glob

test adhoc-shared-a-canceled-reply-carries-no-data {a canceled reply carries no form and no data, even with a cid the entity does not serve, and a resumed canceled STAGE likewise} {*}$common -body {
    reset
    set c1 [E serve PNG-ONE]
    E adhoc command qr -name QR -command scripted
    pushStage [dict create status executing actions {next} data [list $c1]]
    E feed [cmdIq q1 qr]
    set sid [lindex [reply [out]] 1]
    pushStage {status completed data {sha1+0000@bob.xmpp.org} form {type form fields {{var x}}}}
    E feed [cmdIq q2 qr -sessionid $sid -action cancel]
    set r [out]
    pushStage {status deferred}
    E feed [cmdIq q3 qr]
    E adhoc resume [dict get [lindex $::calls end] ticket] [dict create status canceled data [list $c1]]
    set r3 [out]
    list [lindex [reply $r] 0] [llength [xsearch $r command data]] [llength [xsearch $r command x]] \
        [lindex [reply $r3] 0] [llength [xsearch $r3 command data]]
} -result {canceled 0 0 canceled 0}

test adhoc-shared-an-unserved-cid-is-internal-server-error {a cid the entity's bob module does not serve is the host's bug: internal-server-error from the router, no session opened; from resume a Tcl error and internal-server-error} {*}$common -body {
    reset
    E adhoc command qr -name QR -command scripted
    pushStage {status executing actions {complete} data {sha1+0000@bob.xmpp.org}}
    E feed [cmdIq q1 qr]
    set e1 [errOf [out]]
    set sessions [E adhoc sessions]
    pushStage {status deferred}
    E feed [cmdIq q2 qr]
    set c [catch {E adhoc resume [dict get [lindex $::calls end] ticket] {status completed data {sha1+0000@bob.xmpp.org}}} m]
    list $e1 $sessions [E timers] $c [string match "*does not serve*" $m] [errOf [out]]
} -result {{cancel internal-server-error {}} 0 {} 1 1 {cancel internal-server-error {}}}

# -- disco, through the entity's disco module ---------------------------------------------

test adhoc-shared-disco-registrations-come-and-go {the first command puts the commands node's identity, feature and items and the root's feature; each command's node gets its identity and features; registering again replaces -features; the last forget removes all} {*}$common -body {
    reset
    E adhoc command one -name One -command scripted -features {urn:x:a}
    E adhoc command two -name Two -command scripted
    E adhoc command one -name One -command scripted -features {urn:x:b}
    set t [E discotable]
    set table [lsort -stride 2 -index 0 [dict remove $t [list items $::NS_COMMANDS]]]
    set items [dict exists $t [list items $::NS_COMMANDS]]
    E adhoc forget one
    set mid [lsort [dict keys [E discotable]]]
    E adhoc forget two
    list $table $items $mid [E discotable]
} -result {{{feature http://jabber.org/protocol/commands} http://jabber.org/protocol/commands {feature one} {http://jabber.org/protocol/commands jabber:x:data urn:x:b} {feature two} {http://jabber.org/protocol/commands jabber:x:data} {feature {}} http://jabber.org/protocol/commands {identity http://jabber.org/protocol/commands} {{automation command-list}} {identity one} {{automation command-node}} {identity two} {{automation command-node}}} 1 {{feature http://jabber.org/protocol/commands} {feature two} {feature {}} {identity http://jabber.org/protocol/commands} {identity two} {items http://jabber.org/protocol/commands}} {}}

test adhoc-shared-items-are-filtered-by-allow-and-name-the-entity {the items callback lists the commands the asker's -allow admits, each with the entity's own address} {*}$common -body {
    reset
    E adhoc command open -name Open -command scripted
    E adhoc command gated -name Gated -command scripted -allow onlyAlice
    set cb [dict get [E discotable] [list items $::NS_COMMANDS]]
    list [{*}$cb alice@example.test/r $::NS_COMMANDS] [lmap i [{*}$cb mallory@example.test $::NS_COMMANDS] {dict get $i node}]
} -result {{{jid comp.example.test name Open node open} {jid comp.example.test name Gated node gated}} open}

# -- destroy, and the client half on a component -------------------------------------------

test adhoc-shared-destroy-cancels-its-timers {destroying the module cancels its sessions' and tickets' timers on the entity and unregisters its handler} -setup mk -body {
    reset
    E adhoc command slow -name Slow -command scripted
    pushStage {status executing actions {next}}
    pushStage {status deferred}
    E feed [cmdIq z1 slow]
    E feed [cmdIq z2 slow]
    set before [dict size [E timers]]
    [E module] destroy
    list $before [E timers] [E handled]
} -cleanup cleanup -result {2 {} {}}

test adhoc-shared-a-completed-register-on-a-component-touches-no-roster {the client half's gateway step after a completed `register` runs only on a client: on a component entity the stage reaches the caller and nothing else is asked} {*}$common -body {
    set ::stage ""
    E adhoc OnStage gw.example.test {apply {{s} { set ::stage $s }}} {} \
        [j iq -type result -id r1 -from gw.example.test {
            j command -ns $::NS_COMMANDS -node register -sessionid s1 -status completed
        }]
    dict get $::stage status
} -result completed

