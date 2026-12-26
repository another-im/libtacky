# A direct file transfer's security against a real server: two accounts of
# this build (romeo and juliet, contacts of each other) in one process, their
# Jingle relayed by the server, the data channel the build's real one over
# the loopback. In an OMEMO 2 chat the file goes under JET-OMEMO 2
# (https://ns.another.im/jingle/jet-omemo/2) with AES-256-GCM, and in every chat between
# the two the data channel's DTLS fingerprints cross sealed with OMEMO
# (https://ns.another.im/jingle/dtls-omemo/0): jinglefile.tcl's JET header and "Sealed
# DTLS fingerprints". The unit suite test_jinglefile_seal.tcl has the
# refusals; this one shows the two ends agree over a server's real caps,
# PEP and routing.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::testwait

namespace eval ::test::jet2_int {
    variable HOST "example.local"
    variable TIMEOUT 30000
    variable ROMEO "jeta@example.local"
    variable JULIET "jetb@example.local"
    variable NS_JET2 https://ns.another.im/jingle/jet-omemo/2
    variable NS_SEAL https://ns.another.im/jingle/dtls-omemo/0
    variable AES256 urn:xmpp:ciphers:aes-256-gcm-nopadding:0
    variable Done {}
    variable Seen {}
    variable _n 0

    # Spin the event loop until $cond (at uplevel 1) holds.
    proc waitUntil {cond {timeout 0}} {
        variable TIMEOUT
        if {$timeout == 0} { set timeout $TIMEOUT }
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $cond]]} {
            if {[clock milliseconds] > $deadline} { error "waitUntil timeout: $cond" }
            after 20 [list set [namespace current]::_tick 1]
            vwait [namespace current]::_tick
        }
    }

    proc full {acc} { [tacky client $acc] cget -jid }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable Done {}
        variable Seen {}
        server_tacky
        tacky account add -acc $ROMEO -password jetapass -domain $HOST -username jeta
        tacky account add -acc $JULIET -password jetbpass -domain $HOST -username jetb
        set seen [expect_events [list \
            [list presence <Changed> -acc $JULIET -jid $ROMEO] \
            [list presence <Changed> -acc $ROMEO -jid $JULIET]]]
        foreach a [list $ROMEO $JULIET] { tacky account enable -acc $a }
        wait_events [lmap a [list $ROMEO $JULIET] { list conn <State> -acc $a -state connected }]
        # Each approves once the other's request has arrived (helpers.tcl
        # server_befriend): MongooseIM drops an approval sent before it.
        server_befriend $ROMEO $JULIET
        wait_expected $seen
        # Each has the other's caps, and both devices' keys under OMEMO 2:
        # the other's one live device, whatever an earlier suite left on
        # the server.
        await_sole_device $ROMEO $JULIET
        await_sole_device $JULIET $ROMEO
        waitUntil {[::test::jet2_int::NS_SEAL_seen]}
        waitUntil {![catch {[tacky client $::test::jet2_int::ROMEO] omemo PlanWith $::test::jet2_int::JULIET v2}]
            && ![catch {[tacky client $::test::jet2_int::JULIET] omemo PlanWith $::test::jet2_int::ROMEO v2}]}
        tacky setting set -key attachment_autofetch_max -value 100000000
        # Direct transfer is the user's choice since 1.1.0-rc3.
        tacky setting set -key file_transfer_p2p -value 1
        tacky listen -tag jet2_tap file <Update> ::test::jet2_int::tap
    }

    # The user's tap on each direct offer (since 1.2.13 none is accepted
    # by itself): file accept, once the offer's row is there.
    proc tap {ev} {
        if {[dict getdef $ev -state ""] ne "offered" || [dict getdef $ev -direction ""] ne "download"} return
        after idle [list catch [list [tacky client [dict get $ev -acc]] file accept -id [dict get $ev -id]]]
    }

    proc NS_SEAL_seen {} {
        variable ROMEO
        variable JULIET
        variable NS_SEAL
        expr {$NS_SEAL in [[tacky client $ROMEO] jinglefile PeerFeatures [full $JULIET]]
            && $NS_SEAL in [[tacky client $JULIET] jinglefile PeerFeatures [full $ROMEO]]}
    }

    proc cleanup {} {
        catch {tacky unlisten jet2_tap}
        server_tacky_destroy
    }

    proc write_file {name n} {
        set path [file join [temporaryDirectory] $name]
        set f [open $path wb]
        set x 4711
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

    # romeo sends $path to juliet's device directly; juliet's session is
    # watched while it lasts and its security noted in Seen. Waits for the
    # end and returns romeo's outcome. The watch is a write trace on
    # juliet's sessions, not a poll: a small file used to cross between
    # two polls, and Seen stayed empty.
    proc transfer {path encrypt} {
        variable ROMEO
        variable JULIET
        variable Done {}
        variable Seen {}
        set var [lindex [[tacky client $JULIET].jinglefile.sessions info vars Sessions] 0]
        set cb [list apply {{args} { ::test::jet2_int::Watch }}]
        trace add variable $var write $cb
        try {
            set ok [[tacky client $ROMEO] jinglefile send -id [clock microseconds] -chat $JULIET \
                -to [full $JULIET] -path $path -encrypt $encrypt \
                -command [list apply {{args} { lappend ::test::jet2_int::Done $args }}]]
            if {!$ok} { return "not started" }
            waitUntil {[llength $::test::jet2_int::Done] > 0}
        } finally {
            trace remove variable $var write $cb
        }
        return [lindex $Done 0 0]
    }

    # Note juliet's session's security while its pc stands, on every write
    # to its sessions (the latest kept: the fields of one handler land one
    # by one); romeo's seal only while his session is there to ask.
    proc Watch {} {
        variable JULIET
        variable ROMEO
        variable Seen
        foreach {sid s} [[tacky client $JULIET] jinglefile sessions] {
            if {[dict getdef $s pc ""] eq ""} continue
            set out [expr {$Seen eq "" ? "" : [lindex $Seen end]}]
            set romeo [[tacky client $ROMEO] jinglefile sessions]
            if {[dict exists $romeo $sid]} { set out [dict getdef [dict get $romeo $sid] seal ""] }
            set Seen [list jet [dict get $s jet_profile] [dict get $s cipher] \
                sealed-in [dict get $s seal] \
                by-romeo [expr {[dict get $s dtls_device] == [[tacky client $ROMEO] omemo device_id]}] \
                sealed-out $out]
            return 1
        }
        return 0
    }

    # The newest file named $name juliet received from romeo, as its bytes:
    # by its name too, since a fresh device catches up the server's archive
    # (XEP-0313) and with it the files earlier tests and suites sent.
    proc received {name} {
        variable JULIET
        variable ROMEO
        set j [tacky client $JULIET]
        set best ""
        set url ""
        foreach row [$j message messagestore rows $ROMEO] {
            set att [lindex [dict getdef $row attachments {}] 0]
            if {$att eq "" || ![string match p2p:*/$name [dict getdef $att url ""]]} continue
            if {$best eq "" || [dict get $row timestamp] > $best} {
                set best [dict get $row timestamp]
                set url [dict get $att url]
            }
        }
        if {$url eq ""} { return "" }
        return [$j file read -url $url]
    }

    set common {
        -constraints {withServer realMedia}
        -setup { ::test::jet2_int::setup }
        -cleanup { ::test::jet2_int::cleanup }
    }

    test jet2-int-omemo2-file {an OMEMO 2 chat's file crosses under JET-OMEMO 2 with AES-256-GCM over a data channel whose fingerprints were sealed} \
        {*}$common -body {
        set path [::test::jet2_int::write_file jet2.bin 300000]
        set outcome [::test::jet2_int::transfer $path 1]
        list $outcome $::test::jet2_int::Seen \
            [expr {[::test::jet2_int::received [file tail $path]] eq [::test::jet2_int::read_file $path]}]
    } -result [list ok [list jet v2 $::test::jet2_int::AES256 sealed-in 1 by-romeo 1 sealed-out 1] 1]

    test jet2-int-plain-chat-still-sealed {in a chat with OMEMO switched off the file goes plain and the DTLS fingerprints still cross sealed} \
        {*}$common -body {
        set R $::test::jet2_int::ROMEO
        set J $::test::jet2_int::JULIET
        [tacky client $R] omemo set_enabled -jid $J -value 0
        [tacky client $J] omemo set_enabled -jid $R -value 0
        set path [::test::jet2_int::write_file plain.bin 200000]
        set outcome [::test::jet2_int::transfer $path 0]
        list $outcome $::test::jet2_int::Seen \
            [expr {[::test::jet2_int::received [file tail $path]] eq [::test::jet2_int::read_file $path]}]
    } -result {ok {jet {} {} sealed-in 1 by-romeo 1 sealed-out 1} 1}
}
