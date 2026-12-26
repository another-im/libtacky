# The Jingle SOCKS5 transport (XEP-0260 over XEP-0065) between two accounts
# on the real server: the sender's transport order is SOCKS5 alone, so the
# file crosses it or not at all. The server's proxy is mod_proxy65
# (with_ejabberd.sh and with_prosody.sh, proxy.example.local, its
# streamhost on the loopback, XMPP_PROXY65_PORT): discovered, then
# nominated and activated when nothing direct is offered; with direct
# candidates the two clients (one process, the route to the server on the
# loopback) connect to each other's listener.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::s5b_int {

    variable HOST "example.local"
    variable TIMEOUT 30000
    variable ROMEO "sfivea@example.local"
    variable JULIET "sfiveb@example.local"
    variable PROXY65_PORT [expr {[info exists ::env(XMPP_PROXY65_PORT)] && $::env(XMPP_PROXY65_PORT) ne ""
        ? $::env(XMPP_PROXY65_PORT) : 5777}]

    ::tcltest::testConstraint proxy65 [info exists ::env(XMPP_PROXY65_PORT)]

    proc waitUntil {body {timeout 0}} {
        variable TIMEOUT
        if {$timeout == 0} { set timeout $TIMEOUT }
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $body]]} {
            if {[clock milliseconds] > $deadline} { error "waitUntil timeout: $body" }
            set ::test::s5b_int::_tick 0
            after 50 [list set ::test::s5b_int::_tick 1]
            vwait ::test::s5b_int::_tick
        }
    }

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable HOST
        server_tacky
        tacky account add -acc $ROMEO -password sfiveapass -domain $HOST -username sfivea
        tacky account add -acc $JULIET -password sfivebpass -domain $HOST -username sfiveb
        set seen [expect_events {
            {presence <Changed> -acc sfivea@example.local -jid sfiveb@example.local}
            {presence <Changed> -acc sfiveb@example.local -jid sfivea@example.local}
        }]
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events {
            {conn <State> -acc sfivea@example.local -state connected}
            {conn <State> -acc sfiveb@example.local -state connected}
        }
        # Each approves once the other's request has arrived (helpers.tcl
        # server_befriend): MongooseIM drops an approval sent before it.
        server_befriend $ROMEO $JULIET
        wait_expected $seen
        catch {tacky setting set -key file_transfer_p2p -value 1}
        [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
        [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
        # SOCKS5 or nothing: no data channel, no IBB to fall to.
        [tacky client $ROMEO] jinglefile set_transports -transports socks5
        # Juliet's one live device known to romeo by its caps, and romeo's
        # to her, whatever an earlier suite left on the server.
        await_sole_device $ROMEO $JULIET
        await_sole_device $JULIET $ROMEO
        set ::_emitted {}
        tacky listen -tag s5b_int file <Update> {apply {{ev} { lappend ::_emitted [list file <Update> {*}$ev] }}}
        tacky listen -tag s5b_tap file <Update> ::test::s5b_int::tap
        set ::test::s5b_int::activations 0
        mock_trace add ::tacky_jinglefile_socks5 S5bActivate enter ::test::s5b_int::activated
    }

    proc activated {args} { incr ::test::s5b_int::activations }

    # The user's tap on each direct offer (since 1.2.13 none is accepted
    # by itself): file accept, once the offer's row is there.
    proc tap {ev} {
        if {[dict getdef $ev -state ""] ne "offered" || [dict getdef $ev -direction ""] ne "download"} return
        after idle [list catch [list [tacky client [dict get $ev -acc]] file accept -id [dict get $ev -id]]]
    }

    proc cleanup {} {
        variable ROMEO
        catch {mock_trace remove ::tacky_jinglefile_socks5 S5bActivate enter ::test::s5b_int::activated}
        catch {[tacky client $ROMEO] jinglefile set_transports -transports {}}
        catch {tacky setting set -key file_transfer_p2p -value 1}
        catch {tacky unlisten s5b_int}
        catch {tacky unlisten s5b_tap}
        server_tacky_destroy
        foreach f {s5b-direct.bin s5b-proxy.bin} { file delete -force [file join [temporaryDirectory] $f] }
    }

    proc file_of {name n} {
        set path [file join [temporaryDirectory] $name]
        set f [open $path wb]
        set x 4243
        set buf ""
        for {set i 0} {$i < $n} {incr i} {
            set x [expr {($x * 1103515245 + 12345) & 0x7fffffff}]
            append buf [binary format c [expr {($x >> 16) & 0xff}]]
        }
        puts -nonewline $f $buf
        close $f
        return $path
    }

    proc read_file {path} {
        set f [open $path rb]
        set b [read $f]
        close $f
        return $b
    }

    proc rows {acc chat} {
        lmap row [[tacky client $acc] message messagestore rows $chat] {
            if {[dict exists $row notice] && [dict get $row notice] ne ""} continue
            set row
        }
    }

    proc last_update {acc} {
        set out ""
        foreach e $::_emitted {
            if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Update>"} continue
            set a [lrange $e 2 end]
            if {[dict get $a -acc] eq $acc} { set out $a }
        }
        return $out
    }

    # Juliet's row for romeo's file $name, once it holds the bytes: its url.
    # Found by the name its p2p: url ends in, and only once marked received
    # (the offer's row has the url from the session-initiate on): a fresh
    # device catches up the server's archive (XEP-0313), which brings back
    # the files an earlier test or suite sent beside this one's.
    proc received_url {name} {
        variable ROMEO
        variable JULIET
        set url ""
        foreach row [rows $JULIET $ROMEO] {
            foreach att [dict getdef $row attachments {}] {
                if {[string match p2p:*/$name [dict getdef $att url ""]]
                        && [dict getdef $att p2p_state ""] eq "received"} {
                    set url [dict get $att url]
                }
            }
        }
        return $url
    }

    # Romeo's view of juliet's device, once its caps name the transport.
    proc target {size} {
        variable ROMEO
        variable JULIET
        set rc [tacky client $ROMEO]
        waitUntil {[$rc jinglefile target $JULIET $size] ne ""}
        return [$rc jinglefile target $JULIET $size]
    }

    proc ends {} {
        variable ROMEO
        variable JULIET
        set r [last_update $ROMEO]
        set j [last_update $JULIET]
        list [dict get $r -transport]/[dict get $r -state] [dict get $j -transport]/[dict get $j -state]
    }

    set common {
        -constraints {withServer proxy65}
        -setup { ::test::s5b_int::setup }
        -cleanup { ::test::s5b_int::cleanup }
    }

    test s5b-int-proxy-discovered \
        {the server's mod_proxy65 is found in its disco items and answers its streamhost} \
        {*}$common -body {
            set ::test::s5b_int::got ""
            [tacky client $ROMEO] jinglefile proxies -command {apply {{l} { set ::test::s5b_int::got [list ok $l] }}}
            waitUntil {$::test::s5b_int::got ne ""}
            set ::test::s5b_int::p ""
            [tacky client $ROMEO] jinglefile proxy -command {apply {{p} { set ::test::s5b_int::p [list ok $p] }}}
            waitUntil {$::test::s5b_int::p ne ""}
            set found [lindex $::test::s5b_int::got 1]
            list [llength $found] [jid bare [dict get [lindex $found 0] jid]] \
                [dict get [lindex $found 0] host] [expr {[dict get [lindex $found 0] port] == $PROXY65_PORT}] \
                [jid bare [lindex $::test::s5b_int::p 1]]
        } -result {1 proxy.example.local 127.0.0.1 1 proxy.example.local}

    test s5b-int-direct \
        {with direct candidates on both sides the file crosses a direct SOCKS5 stream between the two listeners, nothing activated at the proxy} \
        {*}$common -body {
            set path [file_of s5b-direct.bin 400000]
            target [file size $path]
            [tacky client $ROMEO] message send_file -chat $JULIET -path $path
            waitUntil {[received_url [file tail $path]] ne ""} 60000
            set same [expr {[[tacky client $JULIET] file read -url [received_url [file tail $path]]] eq [read_file $path]}]
            waitUntil {[dict getdef [last_update $ROMEO] -state ""] eq "done"}
            list same=$same activations=$::test::s5b_int::activations [ends]
        } -result {same=1 activations=0 {socks5/done socks5/done}}

    # On Prosody too since 1.2.10: its mod_proxy65 reads a relayed stream
    # 4096 bytes per readable event, and with our writes up to 64 KiB the
    # file's last bytes stayed in the relay until the sender closed, which
    # ours does only after DONE_GRACE_MS without the receiver's word (the
    # receiver done 30 s late, the sender failed `unconfirmed`, in most
    # runs on Prosody 13.0, 2026-11-07); we write 4 KiB at a time now.
    # notOpenfire: Openfire 5.1.2's proxy (proxy.<domain>, found and
    # answering its streamhost above) takes neither side's SOCKS5
    # connection on the rig ("no SOCKS5 candidate connected either way",
    # 2026-12-14); why is not settled.
    test s5b-int-through-mod-proxy65 \
        {with nothing direct offered the file crosses the server's mod_proxy65: both sides use the other's proxy candidate, the responder activates the initiator's choice} \
        {*}$common -constraints {withServer proxy65 notOpenfire} -body {
            # The installation's switch, both accounts': no listener, no
            # direct candidate; the send is made by hand, as the policy
            # would upload with the switch off.
            tacky setting set -key file_transfer_p2p -value 0
            set path [file_of s5b-proxy.bin 300000]
            set to [target [file size $path]]
            set ::test::s5b_int::outcome ""
            [tacky client $ROMEO] jinglefile send -id [clock microseconds] -chat $JULIET -to $to \
                -path $path -encrypt 0 -command {apply {{args} { set ::test::s5b_int::outcome $args }}}
            waitUntil {$::test::s5b_int::outcome ne ""} 60000
            waitUntil {[received_url [file tail $path]] ne ""} 20000
            set same [expr {[[tacky client $JULIET] file read -url [received_url [file tail $path]]] eq [read_file $path]}]
            list outcome=[lindex $::test::s5b_int::outcome 0] same=$same \
                activations=$::test::s5b_int::activations [ends]
        } -result {outcome=ok same=1 activations=1 {socks5/done socks5/done}}
}
