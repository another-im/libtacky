# The directory role end to end: a backend connects to the Tcl fake peer as an
# XEP-0114 component and answers XEP-0055 with a personal-code field, asking
# a stand-in broker for the JID (docs/discovery.md, another-xmpp-server README §1.0).
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client
package require tacky::fakepeer

set here [file dirname [file normalize [info script]]]
set ::alice alice@example.org/desk
set ::dir people.test

proc until {script {timeout 5000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { return 0 }
        set ::_tick_[incr ::_tickn] 0
        after 20 [list set ::_tick_$::_tickn 1]
        vwait ::_tick_$::_tickn
    }
    return 1
}
set ::evCursor 0
proc forget {} { set ::evCursor [llength [peer events]] }
proc got {tag} {
    lmap ev [lrange [peer events] $::evCursor end] {
        if {[lindex $ev 0] ne "stanza" || [dict get [lindex $ev 1] tag] ne $tag} continue
        lindex $ev 1
    }
}
proc waitStanza {tag script {timeout 5000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while 1 {
        foreach s [got $tag] {
            if {[apply [list s [list expr $script]] $s]} { return $s }
        }
        if {[clock milliseconds] > $end} { error "no $tag matching {$script}" }
        set ::_tick_[incr ::_tickn] 0
        after 20 [list set ::_tick_$::_tickn 1]
        vwait ::_tick_$::_tickn
    }
}
proc from {kind args} {
    set script [lindex $args end]
    set attrs [lrange $args 0 end-1]
    uplevel 1 [list peer send $kind -from $::alice {*}$attrs $script]
}

# The stand-in broker: records the URLs asked, answers from ::brokerAnswers
# (personal code -> JID) with 200, else 404, asynchronously like the
# transfer object's builtin backend.
set ::brokerAsked {}
set ::brokerAnswers {37101010021 yv4whjp5zo4j@example.org}
set ::brokerDown 0
proc fakeLookup {url out command} {
    lappend ::brokerAsked $url
    regexp {personal_code=(\d+)} $url -> code
    after 5 [list apply {{out command code} {
        if {$::brokerDown} {
            {*}$command tok [dict create status error code 0 error "connection refused"]
            return
        }
        set fh [open $out wb]
        if {[dict exists $::brokerAnswers $code]} {
            puts -nonewline $fh "{\"jid\":\"[dict get $::brokerAnswers $code]\"}"
            close $fh
            {*}$command tok [dict create status ok code 200]
        } else {
            # As the builtin backend reports a 404: a completed exchange,
            # status ok with the code beside it.
            puts -nonewline $fh "<html>not found</html>"
            close $fh
            {*}$command tok [dict create status ok code 404]
        }
    }} $out $command $code]
}

proc dirSetup {} {
    proc ::tacky {args} {}
    set ::dirDir [file join [temporaryDirectory] dir-[pid]]
    file delete -force $::dirDir
    file mkdir $::dirDir
    fakepeer create ::peer -domain $::dir -component-secret hunter2
    set ::evCursor 0
    set ::brokerAsked {}
    set ::brokerDown 0
    jlog configure -logproc {apply {{msg} {}}}
    tacky_type create ::tacky::backend -media-backend remote -transient 1 \
        -config-dir $::dirDir -data-dir $::dirDir -cache-dir $::dirDir \
        -directory [list domain $::dir host 127.0.0.1 port [peer port] secret hunter2 \
            broker http://broker.test:8080 token t0ken rate 3 domain-rate 5 global-rate 8 \
            lookup fakeLookup]
    if {![until {[peer wait ready 100] ne ""}]} { error "component never became ready" }
}
proc dirCleanup {} {
    catch {::tacky::backend destroy}
    catch {rename ::tacky {}}
    catch {peer destroy}
    catch {file delete -force $::dirDir}
    jlog configure -logproc ""
}
set common [list -setup dirSetup -cleanup dirCleanup]

# Ask the directory for the code; returns the iq answer.
proc lookup {code {asker ""}} {
    if {$asker eq ""} { set asker $::alice }
    forget
    peer send iq -from $asker -to $::dir -type set -id q[incr ::qn] {
        j query -ns jabber:iq:search {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE -type hidden { j value -body jabber:iq:search }
                j field -var isikukood { j value -body $code }
            }
        }
    }
    waitStanza iq {[xsearch $s -get @id] eq "q$::qn"}
}

test dir-1.1 {disco#info names a user directory that searches} {*}$common -body {
    forget
    from iq -to $::dir -type get -id d1 { j query -ns http://jabber.org/protocol/disco#info }
    set s [waitStanza iq {[xsearch $s -get @id] eq "d1"}]
    list [xsearch $s -get @type] [xsearch $s query identity -get @category] [xsearch $s query identity -get @type] \
        [expr {"jabber:iq:search" in [xsearch $s query feature -gather @var]}]
} -result {result directory user 1}

test dir-1.2 {the search form has the one field} {*}$common -body {
    forget
    from iq -to $::dir -type get -id f1 { j query -ns jabber:iq:search }
    set s [waitStanza iq {[xsearch $s -get @id] eq "f1"}]
    list [xsearch $s -get @type] [lmap f [xsearch $s query x field] {xsearch $f -get @var}] \
        [expr {[xsearch $s query x field @var isikukood required] ne ""}]
} -result {result {FORM_TYPE isikukood} 1}

test dir-2.1 {a known code is one row with the JID, asked of the broker with the token's URL} {*}$common -body {
    set s [lookup 37101010021]
    list [xsearch $s -get @type] [xsearch $s query x item field @var jid value -get body] \
        [string match {http://broker.test:8080/internal/v1/lookup?personal_code=37101010021} [lindex $::brokerAsked end]]
} -result {result yv4whjp5zo4j@example.org 1}

test dir-2.2 {an unknown code is an empty result, not an error; EE prefix and spaces are tolerated} {*}$common -body {
    set s [lookup "EE 471 0101 0033"]
    list [xsearch $s -get @type] [llength [xsearch $s query x item]] \
        [string match {*personal_code=47101010033} [lindex $::brokerAsked end]]
} -result {result 0 1}

test dir-2.3 {not eleven digits is not-acceptable, and the broker is not asked} {*}$common -body {
    set before [llength $::brokerAsked]
    set s [lookup 12345]
    list [xsearch $s -get @type] [xsearch $s error * -get tag] [expr {[llength $::brokerAsked] - $before}]
} -result {error not-acceptable 0}

test dir-2.4 {the fourth lookup within a minute is resource-constraint} {*}$common -body {
    lookup 37101010021; lookup 37101010021; lookup 37101010021
    set s [lookup 37101010021]
    list [xsearch $s -get @type] [xsearch $s error * -get tag]
} -result {error resource-constraint}

test dir-2.5 {a broker that does not answer is remote-server-timeout} {*}$common -body {
    set ::brokerDown 1
    set s [lookup 37101010021]
    list [xsearch $s -get @type] [xsearch $s error * -get tag]
} -result {error remote-server-timeout}


test dir-2.6 {one domain gets domain-rate lookups a minute, however many accounts it asks from} {*}$common -body {
    set out {}
    foreach i {1 2 3 4 5 6} {
        lappend out [xsearch [lookup 37101010021 asker$i@evil.example/r] -get @type]
    }
    set out
} -result {result result result result result error}

test dir-2.7 {the directory as a whole gets global-rate lookups a minute, however many domains ask} {*}$common -body {
    set out {}
    foreach d {a b c} {
        foreach i {1 2 3} {
            lappend out [xsearch [lookup 37101010021 u$i@$d.example/r] -get @type]
        }
    }
    set out
} -result {result result result result result result result result error}

test dir-2.8 {an asker whose lookups have aged out is forgotten, not kept for ever} {*}$common -body {
    set t0 [clock milliseconds]
    tacky::backend directory Allowed once@gone.example/r $t0
    tacky::backend directory Allowed other@here.example/r [expr {$t0 + 120000}]
    lsort [array names [tacky::backend directory info vars Asked]]
} -result {* domain:here.example jid:other@here.example}

test dir-2.9 {a malformed asker is refused, not an error} {*}$common -body {
    tacky::backend directory Allowed @@@
} -result 0
