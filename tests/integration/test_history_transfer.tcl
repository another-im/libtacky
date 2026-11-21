# The end-to-end encrypted history handed from one device of an account to
# another (historytransfer.tcl, https://ns.another.im/history-transfer/0) against a real
# server: the two devices find each other through caps, run the key
# exchange over the server's iq routing, show the same code, and the parts
# go through the server's XEP-0363 service.
#
# An account no other suite uses (htdev, tests/servers/_lib.sh). Device A
# is the `tacky` account, a store on disk; device B a second libtacky client
# of htdev beside it with a store of its own (test_two_devices.tcl makes it
# the same way). A holds OMEMO rows B never saw (written into its store, as
# a device that read them would have them); B asks, both confirm, and B
# keeps them marked as handed over.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::history_transfer_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable ME htdev@example.local
    variable B ""
    variable Seq 0
    variable Events {}
    variable TwinDir ""

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    # Another session of htdev outside tacky's account table.
    proc twin {name resource} {
        variable HOST
        set dir [file tempdir tacky-ht-twin]
        set [namespace current]::TwinDir $dir
        set c [tacky_client [namespace current]::$name -username htdev \
            -password htdevpass -host $HOST -resource $resource -owner ::tacky \
            -cache-dir [file join $dir cache] -data-dir [file join $dir data] \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    # Every historytransfer event, both devices' (one account: the role
    # tells them apart).
    proc listen {} {
        foreach ev {<Accepted> <Requested> <Progress> <Done> <Failed>} {
            tacky listen historytransfer $ev [list apply {{name ev} {
                lappend ::test::history_transfer_int::Events [list $name {*}[dict remove $ev -acc]]
            }} $ev]
        }
    }

    proc event {name {role ""}} {
        variable Events
        foreach e $Events {
            if {[lindex $e 0] ne $name} continue
            if {$role ne "" && [dict getdef [lrange $e 1 end] -role ""] ne $role} continue
            return [lrange $e 1 end]
        }
        return ""
    }

    proc setup {} {
        variable ME
        variable B
        variable TIMEOUT
        variable Events
        set Events {}
        server_tacky
        # The parts go over the rig's https upload listener.
        tacky setting set -key tls_ca_file -value [server_tls_ca]
        tacky account add -acc $ME -password htdevpass -domain example.local -username htdev
        tacky account enable -acc $ME
        wait_events [list [list message <CatchupDone> -acc $ME -jid ""]] $TIMEOUT
        waitUntil {[[tacky client $ME] omemo device_id] != 0}
        set B [twin devb devb-[clock microseconds]]
        waitUntil {[$B omemo device_id] != 0}
        listen
        tacky listen file <Update> [list apply {{ev} {
            if {[string match ht-* [dict getdef $ev -id ""]]} {
                lappend ::test::history_transfer_int::Events [list <FileUpdate> {*}[dict remove $ev -acc]]
            }
        }}]
    }

    proc cleanup {} {
        variable B
        if {$B ne ""} { catch {$B omemo retireDevice}; catch {$B destroy} }
        set B ""
        server_tacky_destroy
        variable TwinDir
        if {$TwinDir ne ""} { catch {file delete -force $TwinDir} }
        set TwinDir ""
    }

    # Whether client $c pinned a key for our device $dev (asking for its
    # bundle when not), and holds its seal key when $seal.
    proc knows {c dev {seal 0}} {
        set h [$c omemo handle]
        if {[$c historytransfer Pinned $h $dev] eq ""} { return 0 }
        if {$seal && [$c pte_seal VerifiedKey $h $dev] eq ""} { return 0 }
        return 1
    }

    ::tcltest::testConstraint httpsUpload [info exists ::env(XMPP_UPLOAD_PORT)]

    set common {
        -constraints {withServer httpsUpload}
        -setup { ::test::history_transfer_int::setup }
        -cleanup { ::test::history_transfer_int::cleanup }
    }

    test history-transfer-int-hands-the-history-to-another-device \
        {device B finds device A among the account's devices, both show the same code, and once both confirm B keeps A's OMEMO messages it never had, marked as handed over by A, its read mark at the newest of them} \
        {*}$common \
        -body {
            variable ME
            variable B
            set A [tacky client $ME]
            set devA [$A omemo device_id]
            set devB [$B omemo device_id]
            set chat htpeer-[clock microseconds]@example.local
            set rows {}
            foreach i {1 2 3} {
                lappend rows [dict create timestamp [expr {$i * 1000000}] chat_jid $chat from_jid $chat \
                    from_resource phone body "secret $i" server_id s$i-[clock microseconds] own_id "" \
                    origin_id o$i raw_xml "" encryption omemo]
            }
            $A message messagestore store $rows
            waitUntil {[knows $B $devA] && [knows $A $devB 1]}
            set ::test::history_transfer_int::listed ""
            waitUntil {[llength [$B historytransfer devices]] > 0}
            $B historytransfer devices -command {apply {{rows} { set ::test::history_transfer_int::listed $rows }}}
            waitUntil {$::test::history_transfer_int::listed ne ""}
            set listed [lindex $::test::history_transfer_int::listed 0]
            set sid [$B historytransfer request -jid [dict get $listed jid]]
            waitUntil {[event <Accepted> ""] ne "" && [event <Requested> ""] ne ""}
            set shownB [event <Accepted>]
            set shownA [event <Requested>]
            $A historytransfer confirm -id $sid
            $B historytransfer confirm -id $sid
            if {[catch {waitUntil {([event <Done> receiver] ne "" && [event <Done> sender] ne "") || [event <Failed>] ne ""} 60000} err]} {
                variable Events
                set in [set [lindex [$A historytransfer info vars In] 0]]
                set out [set [lindex [$B historytransfer info vars Out] 0]]
                error "$err; events: $Events; sender: [dict remove $in key partkey bind pub secret commit]; receiver: [dict remove $out key bind pub secret ticket]"
            }
            set kept [lmap m [dict get [$B message messagestore get latest $chat] messages] {
                list [::test::helpers::msgText $m] [dict getdef $m transferred_from 0] [dict getdef $m sender_fp ""]
            }]
            if {[event <Failed>] ne ""} { error "failed: [event <Failed>]" }
            set want [lmap i {1 2 3} { list "secret $i" $devA "" }]
            list [expr {[dict get $listed device] == $devA}] \
                [expr {[dict get $listed jid] eq [jid norm [$A cget -jid]]}] \
                [expr {[dict get $shownA -sas] eq [dict get $shownB -sas]}] [llength [dict get $shownB -sas]] \
                [expr {[dict get $shownA -device] == $devB && [dict get $shownB -device] == $devA}] \
                [event <Failed>] [dict get [event <Done> receiver] -count] [expr {$kept eq $want}] \
                [expr {[dict get [event <Done> sender] -count] == 3}] \
                [dict get [$B message messagestore ownRead $chat] read_ts] [$B message messagestore unreadCount $chat]
        } -result {1 1 1 7 1 {} 3 1 1 3000000 0}
}
