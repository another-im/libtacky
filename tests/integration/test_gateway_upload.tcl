# A gateway's own upload service (XEP-0363, since 1.2.11) against a real
# server: a gateway in the test itself serves on the rig's component
# listener (helpers.tcl: server_component), identity gateway/sms, with
# urn:xmpp:http:upload:0 on its users' JIDs only and never on its own
# domain, as such a gateway does, so the server's upload service is still the
# one every account finds among the domain's items. Its slots stand for the
# gateway's own: for each request it takes, it asks the server's upload
# service for a slot through Juliet's account and hands those URLs back,
# so the PUT lands somewhere this test can read. Romeo's device, subscribed
# to the gateway as a transport's user would be, sends a file to a user
# behind it: the slot is asked of that user's JID, for the file's own size, and
# the message carries the plain https GET URL whose bytes are the file's.
# A file to Juliet, a contact on the server in a chat without OMEMO, goes
# to the server's service in the clear (since 1.4.0; file_never_plain
# encrypted it before), and the gateway is never asked. A gateway slot
# whose PUT the HTTP side refuses sends the file once more through the
# server's service, in the clear too.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component

namespace eval ::test::gwup_int {

    variable NS urn:xmpp:http:upload:0
    variable HOST "example.local"
    variable TIMEOUT 20000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable C ""
    variable Events {}
    variable _n 0
    # Every slot request the gateway took, {from to filename size}.
    variable Slots {}
    # Every message a user behind the gateway got, {to body}.
    variable Messages {}
    # 1: the gateway's slots carry a PUT URL the server refuses (a path on
    # its origin that no upload service serves), as a front before the
    # gateway that takes no body would.
    variable BreakPut 0

    ::tcltest::testConstraint httpsUpload [info exists ::env(XMPP_UPLOAD_PORT)]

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

    # A slot request: the server's own slot of the same name, size and
    # type, asked through Juliet, answered as the gateway's.
    proc onSlot {h req} {
        variable Slots
        variable JULIET
        variable NS
        set r [xsearch $req request -ns $NS -get node]
        set name [attr $r filename]
        set size [attr $r size]
        lappend Slots [list [bare [attr $req from]] [attr $req to] $name $size]
        [tacky client $JULIET] file slot -name $name -size $size \
            -mime [attr $r content-type] \
            -command [list apply {{h req d} {
                set put [dict get $d put_url]
                if {$::test::gwup_int::BreakPut} {
                    # The same origin, a path no upload service serves.
                    regexp {^https://[^/]+} $put origin
                    set put $origin/refused-by-the-front/slot
                }
                tacky::xmpp::component reply $h $req [j slot -ns urn:xmpp:http:upload:0 {
                    j put -url $put {
                        foreach {n v} [dict get $d headers] { j header -name $n -body $v }
                    }
                    j get -url [dict get $d get_url]
                }]
            }} $h $req] \
            -onerror [list apply {{h req why} {
                tacky::xmpp::component error $h $req internal-server-error -text $why
            }} $h $req]
        set [namespace current]::tick 1
    }

    proc onMessage {h node} {
        variable Messages
        set body [xsearch $node body -get body]
        if {$body eq ""} return
        lappend Messages [list [bare [attr $node to]] $body]
        set [namespace current]::tick 1
    }

    # A user's JID behind the gateway: an account that takes uploads.
    proc onUserDisco {h kind to node from} {
        variable NS
        if {$kind ne "info"} { return {} }
        dict create identities {{category account type registered}} features [list $NS]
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
        variable NS
        if {$C ne "" && [dict get [tacky::xmpp::component status $C] ready]} return
        if {$C eq ""} {
            set c [server_component]
            set C [tacky::xmpp::component new -domain [dict get $c domain] \
                -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
                -name Gateway -backoff {500} -command [namespace current]::onEvent]
            tacky::xmpp::component disco $C identity gateway sms -name Gateway
            tacky::xmpp::component disco $C entity [namespace current]::onUserDisco
            tacky::xmpp::component handle $C iq get $NS [namespace current]::onSlot
            tacky::xmpp::component handle $C message [namespace current]::onMessage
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

    # Wait until SCRIPT (evaluated in the caller) answers true, or TIMEOUT.
    proc until {script} {
        variable TIMEOUT
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {![uplevel 1 $script]} {
            if {[clock milliseconds] > $end} { return 0 }
            set tid [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
        return 1
    }

    proc bringUp {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable Slots
        variable Messages
        variable BreakPut
        set Slots {}
        set Messages {}
        set BreakPut 0
        # The stand-in gateway hands out the server's own slots, on
        # 127.0.0.1: a host of neither the gateway nor the account's domain,
        # which a real gateway's PUT may not aim at (GatewayPutHostOk).
        set ::tacky_file::GatewayHostsForTest 127.0.0.1
        componentUp
        server_tacky
        tacky setting set -key tls_ca_file -value [server_tls_ca]
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        foreach a [list $ROMEO $JULIET] { tacky account enable -acc $a }
        wait_events [list \
            [list conn <State> -acc $ROMEO -state connected] \
            [list conn <State> -acc $JULIET -state connected] \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]]
        set acc [tacky client $ROMEO]
        $acc omemo set_enabled -jid $JULIET -value 0
        $acc omemo set_enabled -jid 4242@[gw] -value 0
        [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
        if {[$acc roster subscription -jid [gw]] ni {to both}} {
            $acc roster subscribe -jid [gw]
            if {![until { expr {[$acc roster subscription -jid [gw]] in {to both}} }]} {
                error "the gateway never approved the subscription"
            }
        }
    }

    # Romeo's subscription to the gateway goes with the suite, as
    # test_mtproto_gateway's does: a later suite on the rig must not find
    # him registered with the component's domain.
    proc cleanup {} {
        set ::tacky_file::GatewayHostsForTest {}
        catch {
            set acc [tacky client romeo@example.local]
            if {[$acc roster subscription -jid [gw]] ne ""} {
                $acc roster remove -jid [gw]
                set end [expr {[clock milliseconds] + 3000}]
                while {[clock milliseconds] < $end && [$acc roster subscription -jid [gw]] ne ""} {
                    after 100 {set ::test::gwup_int::_tick 1}
                    vwait ::test::gwup_int::_tick
                }
            }
        }
        catch {tacky destroy}
    }

    proc writeFile {name bytes} {
        set dir [file join [::tcltest::temporaryDirectory] gwup-int-[pid]]
        file mkdir $dir
        set p [file join $dir $name]
        set f [open $p wb]; puts -nonewline $f $bytes; close $f
        return $p
    }

    # Every attachment url in Juliet's chat with Romeo.
    proc julietsUrls {} {
        variable ROMEO
        variable JULIET
        set us {}
        foreach r [[tacky client $JULIET] message messagestore rows $ROMEO] {
            foreach a [dict getdef $r attachments {}] {
                if {[dict getdef $a url ""] ne ""} { lappend us [dict get $a url] }
            }
        }
        return $us
    }

    # The bytes at $url, downloaded by Juliet and read as plaintext
    # (aesgcm:// opened; such a file is kept as ciphertext at rest).
    proc fetch {url} {
        variable JULIET
        variable TIMEOUT
        set var [namespace current]::_got[incr [namespace current]::_n]
        set $var ""
        [tacky client $JULIET] file download -url $url \
            -command [list apply {{var p} { set $var [list done $p] }} $var]
        wait_var $var $TIMEOUT
        unset $var
        if {[catch {[tacky client $JULIET] file read -url $url} b]} { return "" }
        return $b
    }

    set common {
        -constraints {withServer httpsUpload}
        -setup { ::test::gwup_int::bringUp }
        -cleanup { ::test::gwup_int::cleanup }
    }

    test gwupload-int-a-gateway-users-file-goes-to-the-gateway-in-the-clear \
        {a file for a user behind a registered gateway whose JID lists uploads is asked of that user's JID for its own size, and the message carries the plain https URL of the file's bytes} \
        {*}$common -body {
        variable Slots
        variable Messages
        variable ROMEO
        set bytes [string repeat "gateway files " 300]
        set path [writeFile pic.bin $bytes]
        set to 4242@[gw]
        [tacky client $ROMEO] message send_file -chat $to -path $path
        if {![until { expr {[llength $Messages] > 0} }]} { error "no message reached the gateway: $Slots" }
        lassign [lindex $Messages 0] mto body
        list [llength $Slots] [lindex $Slots 0] $mto [string match https://* $body] \
            [expr {[fetch $body] eq $bytes}]
    } -result [list 1 [list romeo@example.local 4242@[gw] pic.bin 4200] 4242@[gw] 1 1]

    test gwupload-int-a-contacts-file-goes-to-the-server-in-the-clear \
        {a file for a contact on the server in a chat without OMEMO goes to the server's own service as https, the gateway never asked} \
        {*}$common -body {
        variable Slots
        variable ROMEO
        variable JULIET
        set bytes [string repeat "plain contact " 100]
        set path [writeFile note.bin $bytes]
        # The urls Juliet holds from Romeo already (an earlier suite's
        # files on the same rig) are not this file's.
        set before [julietsUrls]
        [tacky client $ROMEO] message send_file -chat $JULIET -path $path
        set url ""
        if {![until {
            set url ""
            foreach u [julietsUrls] {
                if {$u ni $before} { set url $u }
            }
            expr {$url ne ""}
        }]} { error "juliet got no file" }
        list [llength $Slots] [string match https://* $url] [expr {[fetch $url] eq $bytes}]
    } -result {0 1 1}

    # M18 of the gateway review: a PUT to the gateway's slot that the
    # HTTP side refuses goes once more through the account's own service,
    # in the clear as the chat's message goes (since 1.4.0), and the
    # message carries that https URL.
    test gwupload-int-a-refused-put-at-the-gateway-goes-through-our-service \
        {a gateway slot whose PUT the server refuses is followed by the account's own slot, and the message carries its https URL} \
        {*}$common -body {
        variable Slots
        variable Messages
        variable ROMEO
        variable BreakPut
        set BreakPut 1
        set bytes [string repeat "refused at the front " 200]
        set path [writeFile front.bin $bytes]
        set to 4242@[gw]
        [tacky client $ROMEO] message send_file -chat $to -path $path
        if {![until { expr {[llength $Messages] > 0} }]} { error "no message reached the gateway: $Slots" }
        lassign [lindex $Messages 0] mto body
        list [llength $Slots] [lindex [lindex $Slots 0] 1] $mto [string match https://* $body] \
            [expr {[fetch $body] eq $bytes}]
    } -result [list 1 4242@[gw] 4242@[gw] 1 1]

    cleanupTests
}
namespace delete ::test::gwup_int
