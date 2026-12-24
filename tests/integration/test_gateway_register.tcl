# Registering with a gateway (XEP-0077 towards a service, XEP-0100 4.1 and
# 4.3) against a real server: a gateway in the test itself serves on the rig's
# component listener as component.example.local (helpers.tcl:
# server_component), identity gateway/telegram, and answers jabber:iq:register
# in two rounds as a gateway with a login code does -- the phone, then the
# code, the code's form carried in the error of the first set (XEP-0077 3.3's
# shape) -- then subscribes to the user and approves the user's subscribe, as
# XEP-0100 4.1 steps 9 and 12 have it; <remove/> cancels the subscriptions
# and goes unavailable (4.3). Romeo registers with the client's own `gateway
# registration` and `gateway register`, through the server: a wrong code
# comes back as the code's form again, the right one registers, and the
# roster ends with the gateway at both without a question to the host; the
# get then says <registered/>; `gateway unregister` takes the gateway and
# its user out of the roster.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component

namespace eval ::test::gwreg_int {

    variable HOST "example.local"
    variable TIMEOUT 10000
    variable ROMEO "romeo@example.local"
    variable C ""
    variable Events {}
    variable _n 0
    # user bare JID -> idle | code | linked
    variable Login
    array set Login {}

    proc onEvent {h ev} {
        variable Events
        lappend Events $ev
        set [namespace current]::tick 1
    }

    proc gw {} { return [dict get [server_component] domain] }

    proc bare {jid} { lindex [split $jid /] 0 }

    proc attr {node name} {
        if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
        return ""
    }

    # The form of a stage: FORM_TYPE, the hidden step, then FIELDS.
    proc stageForm {step fields} {
        j x -ns jabber:x:data -type form [string map [list @STEP@ $step @FIELDS@ $fields] {
            j field -var FORM_TYPE -type hidden { j value -body jabber:iq:register }
            j field -var step -type hidden { j value -body @STEP@ }
            @FIELDS@
        }]
    }

    proc phoneQuery {} {
        set x [stageForm phone {j field -var phone -type text-single -label Phone -required 1}]
        j query -ns jabber:iq:register { j instructions -body "Your phone number"; j #as-is $x }
    }

    proc codeQuery {} {
        set x [stageForm code {j field -var code -type text-single -label Code -required 1}]
        j query -ns jabber:iq:register { j instructions -body "The code we sent"; j #as-is $x }
    }

    # An iq error to REQ that carries QUERY beside the <error/>.
    proc formError {h req query cond text} {
        set err [j error -type modify "[list j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas]
            [list j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text]"]
        tacky::xmpp::component send $h [dict create tag iq ns {} body {} tail {} \
            attrs [list type error id [attr $req id] to [attr $req from] from [attr $req to]] \
            children [list $query $err]]
    }

    proc onGet {h req} {
        variable Login
        set u [bare [attr $req from]]
        if {[info exists Login($u)] && $Login($u) eq "linked"} {
            tacky::xmpp::component reply $h $req [j query -ns jabber:iq:register {
                j registered
                j instructions -body "Linked."
            }]
        } elseif {[info exists Login($u)] && $Login($u) eq "code"} {
            tacky::xmpp::component reply $h $req [codeQuery]
        } else {
            tacky::xmpp::component reply $h $req [phoneQuery]
        }
    }

    proc value {req var} {
        set v ""
        foreach q [dict get $req children] {
            foreach x [dict get $q children] {
                foreach f [dict get $x children] {
                    if {[attr $f var] ne $var} continue
                    foreach c [dict get $f children] { if {[dict get $c tag] eq "value"} { set v [dict get $c body] } }
                }
            }
        }
        return $v
    }

    proc onSet {h req} {
        variable Login
        set u [bare [attr $req from]]
        set q [lindex [dict get $req children] 0]
        if {[lsearch -exact [lmap c [dict get $q children] {dict get $c tag}] remove] >= 0} {
            unset -nocomplain Login($u)
            tacky::xmpp::component reply $h $req
            foreach t {unsubscribe unsubscribed unavailable} {
                tacky::xmpp::component send $h [j presence -type $t -to $u]
            }
            return
        }
        switch -- [value $req step] {
            phone {
                if {[value $req phone] eq ""} { tacky::xmpp::component fail not-acceptable -text "No phone" }
                set Login($u) code
                formError $h $req [codeQuery] not-authorized "Enter the code we sent."
            }
            code {
                if {[value $req code] ne "12345"} {
                    formError $h $req [codeQuery] not-authorized "Wrong code."
                    return
                }
                set Login($u) linked
                tacky::xmpp::component reply $h $req
                tacky::xmpp::component send $h [j presence -type subscribe -to $u]
            }
            default { tacky::xmpp::component fail bad-request }
        }
    }

    proc onPresence {h node} {
        set u [bare [attr $node from]]
        switch -- [attr $node type] {
            subscribe {
                tacky::xmpp::component send $h [j presence -type subscribed -to $u]
                tacky::xmpp::component send $h [j presence -to $u]
            }
            probe { tacky::xmpp::component send $h [j presence -to $u] }
        }
    }

    proc componentUp {} {
        variable C
        variable Events
        variable TIMEOUT
        if {$C ne "" && [dict get [tacky::xmpp::component status $C] ready]} return
        if {$C eq ""} {
            set c [server_component]
            set C [tacky::xmpp::component new -domain [dict get $c domain] \
                -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
                -name Telegram -backoff {500} -command [namespace current]::onEvent]
            tacky::xmpp::component disco $C identity gateway telegram -name Telegram
            tacky::xmpp::component disco $C feature jabber:iq:register
            tacky::xmpp::component handle $C iq get jabber:iq:register [namespace current]::onGet
            tacky::xmpp::component handle $C iq set jabber:iq:register [namespace current]::onSet
            tacky::xmpp::component handle $C presence [namespace current]::onPresence
        }
        tacky::xmpp::component connect $C
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {![dict get [tacky::xmpp::component status $C] ready]} {
            if {[clock milliseconds] > $end} { error "the gateway never became ready: $Events" }
            set tid [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
    }

    proc componentDown {} {
        variable C
        if {$C eq ""} return
        catch {tacky::xmpp::component destroy $C}
        set C ""
    }

    proc bringUp {} {
        variable HOST
        variable ROMEO
        variable Login
        array unset Login
        componentUp
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account enable -acc $ROMEO
        # Signed in and caught up within the suites' budget: on a rig that has
        # run the whole tree (one rig, as make test-tacky-prosody runs it) the
        # first catch-up takes longer than wait_events' ten seconds
        # (2026-11-07).
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
        } 30000
        # A roster left from an earlier run starts clean.
        set acc [tacky client $ROMEO]
        foreach item [$acc roster get] {
            if {[string match *[gw] [dict get $item jid]]} { $acc roster remove -jid [dict get $item jid] }
        }
    }

    proc cleanup {} { catch {tacky destroy} }

    proc ask {script} {
        variable TIMEOUT
        set var [namespace current]::_ask_[incr [namespace current]::_n]
        set $var ""
        set ok [list apply {{var args} { set $var [list ok [lindex $args 0]] }} $var]
        set err [list apply {{var args} { set $var [list error [lindex $args 0]] }} $var]
        uplevel 1 [string map [list %OK [list $ok] %ERR [list $err]] $script]
        wait_var $var $TIMEOUT
        set r [set $var]
        unset $var
        return $r
    }

    # Wait until SCRIPT (evaluated in the caller) answers WANT, or TIMEOUT.
    proc until {script want} {
        variable TIMEOUT
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {[set got [uplevel 1 $script]] ne $want} {
            if {[clock milliseconds] > $end} { return $got }
            set tid [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
        return $got
    }

    proc vars {form} { lmap f [dict get $form fields] { dict get $f var } }

    set common {
        -constraints withServer
        -setup { ::test::gwreg_int::bringUp }
        -cleanup { ::test::gwreg_int::cleanup }
    }

    test gwreg-int-register-in-two-rounds-and-unregister \
        {romeo gets the phone form, the code's form comes in the error, a wrong code asks again, the right one registers; the gateway ends in the roster at both with no question, the get says registered, and unregister takes it out} \
        {*}$common \
        -body {
            variable ROMEO
            set acc [tacky client $ROMEO]
            set ::test::gwreg_int::asks {}
            set tag [tacky listen roster <Subscribe> [list apply {{a} {
                if {[dict get $a -type] eq "subscribe"} {
                    lappend ::test::gwreg_int::asks [list [dict get $a -jid] [dict get $a -preauth]]
                }
            }}]]
            lassign [ask { $acc gateway registration -jid [gw] -command %OK -onerror %ERR }] how first
            if {$how ne "ok"} { error "registration: $first" }
            lassign [ask {
                $acc gateway register -jid [gw] -form [dict get $first form] -values {phone +3725551234} \
                    -command %OK -onerror %ERR
            }] how second
            lassign [ask {
                $acc gateway register -jid [gw] -form [dict get $second form] -values {code 999} \
                    -command %OK -onerror %ERR
            }] how wrong
            lassign [ask {
                $acc gateway register -jid [gw] -form [dict get $wrong form] -values {code 12345} \
                    -command %OK -onerror %ERR
            }] how done
            set sub [until { $acc roster subscription -jid [gw] } both]
            lassign [ask { $acc gateway registration -jid [gw] -command %OK -onerror %ERR }] how again
            lassign [ask { $acc gateway unregister -jid [gw] -command %OK -onerror %ERR }] how removed
            set gone [until { $acc roster subscription -jid [gw] } ""]
            tacky unlisten $tag
            list [dict get $first registered] [vars [dict get $first form]] \
                [dict get $second registered] [dict get $second error] [vars [dict get $second form]] \
                [dict get $wrong registered] [dict get $wrong error] \
                $done $sub [dict get $again registered] [dict get $again instructions] \
                $removed $gone $::test::gwreg_int::asks
        } -result [list 0 {FORM_TYPE step phone} \
            0 {Enter the code we sent.} {FORM_TYPE step code} \
            0 {Wrong code.} \
            {registered 1} both 1 Linked. \
            {} {} [list [list $::test::server::COMPONENT_DOMAIN 1]]]

    componentDown
}
