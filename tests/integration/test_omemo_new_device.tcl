# An account signs in on a new device while its older one is in, and its
# contacts write to it in that moment: how long until the server lists the
# device, until a contact knows it, and which lines it opens. One contact
# writes OMEMO 2, one 0.3.
#
# Not a case of the gate by its times (they are the machine's and the
# server's): it asks that the lines from NEW_DEVICE_OPEN_MS after "connected"
# on are read. The figures go to stderr. NEW_DEVICE_ROUNDS sign-ins (1);
# NEW_DEVICE_RELAY=PORT has the new device and the contacts dial that port (a
# link with a delay); NEW_DEVICE_KEEP=1 leaves each device on the lists;
# NEW_DEVICE_ARCHIVE=N lines of each contact are in the archive before.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::omemo_new_device {
    variable HOST example.local
    proc env {name default} {
        if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
        return $default
    }
    variable ROUNDS [env NEW_DEVICE_ROUNDS 1]
    variable RELAY [env NEW_DEVICE_RELAY ""]
    variable KEEP [env NEW_DEVICE_KEEP 0]
    variable OPEN_MS [env NEW_DEVICE_OPEN_MS 2000]
    variable AT [split [env NEW_DEVICE_AT 0,100,200,500,1000,2000,5000] ,]
    variable Reg {}
    variable Seq 0
    variable T0 0
    variable Marks {}
    variable N ""
    variable Me ""
    variable Peers {}
    variable Dir ""

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }
    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 5
        }
        error "never true within ${ms} ms: $script"
    }

    proc newAccount {} {
        variable HOST; variable Reg
        set user newdev[clock microseconds]
        set Reg {}
        foreach ev {<Form> <Success> <Error>} {
            tacky listen -tag newdevreg register $ev [list apply {{ev args} {
                lappend ::test::omemo_new_device::Reg $ev
            }} $ev]
        }
        tacky register connect -domain $HOST
        waitUntil {[llength $::test::omemo_new_device::Reg]}
        tacky register submit -values [list username $user password pw-$user]
        waitUntil {[llength $::test::omemo_new_device::Reg] > 1}
        tacky unlisten newdevreg
        catch {tacky register cancel}
        if {[lindex $Reg end] ne "<Success>"} { error "registration of $user: $Reg" }
        tacky account add -acc $user@$HOST -password pw-$user -domain $HOST -username $user
        tacky account enable -acc $user@$HOST
        waitUntil "\[\[tacky client $user@$HOST\] conn isReady\] && \[llength \[\[tacky client $user@$HOST\] omemo ListOf $user@$HOST v2\]\]
            && \[llength \[\[tacky client $user@$HOST\] omemo ListOf $user@$HOST legacy\]\]"
        return $user@$HOST
    }

    # The first time of WHAT, ms after the dial.
    proc mark {what args} {
        variable Marks; variable T0
        if {![dict exists $Marks $what]} { dict set Marks $what [expr {[clock milliseconds] - $T0}] }
    }
    # The new device's own wire.
    variable Asked {}
    proc OnConsole {dir xml args} {
        variable Asked
        set out [string match out* $dir]
        if {[string match <iq* $xml] && [regexp {\sid=['"]([^'"]+)['"]} $xml -> id]} {
            if {$out} {
                set what ""
                set get [regexp {type=['"]get['"]} $xml]
                if {[string match *urn:xmpp:omemo:2:devices* $xml]} { set what v2list
                } elseif {[string match *axolotl.devicelist* $xml]} { set what 03list
                } elseif {[string match *urn:xmpp:omemo:2:bundles* $xml]} { set what v2bundle
                } elseif {[string match *axolotl.bundles:* $xml]} { set what 03bundle }
                if {$what eq "" || (!$get && ![string match *<publish* $xml])} return
                append what [expr {$get ? "?" : "!"}]
                if {[dict exists $Asked $id]} return
                dict set Asked $id $what
                mark $what
            } elseif {[dict exists $Asked $id]} {
                mark [dict get $Asked $id]=
            }
        }
    }

    proc newDevice {} {
        variable HOST; variable Me; variable N; variable Dir; variable T0; variable Marks; variable Asked; variable RELAY
        set Marks {}; set Asked {}
        set Dir [file tempdir tacky-newdev]
        set to [server_args]
        if {$RELAY ne ""} { dict set to -port $RELAY }
        set N [tacky_client [namespace current]::dev[incr [namespace current]::Seq] \
            -username [jid username $Me] -password pw-[jid username $Me] -host $HOST \
            -resource dev-[clock microseconds] -owner ::tacky \
            -cache-dir [file join $Dir cache] -data-dir [file join $Dir data] \
            -core [tacky::xmpp::session::core_open] {*}$to]
        $N conn configure -onconsole ::test::omemo_new_device::OnConsole
        $N conn console 1
        $N bus subscribe ::test::omemo_new_device::rec <Ready> {::test::omemo_new_device::mark ready}
        $N bus subscribe ::test::omemo_new_device::rec message:<CatchupDone> {::test::omemo_new_device::mark catchup}
        set T0 [clock milliseconds]
        $N connect
        waitUntil {[$::test::omemo_new_device::N conn isReady]}
        mark connected
    }

    proc body {m} { ::test::helpers::msgText $m }
    proc readBy {client chat word} {
        foreach m [dict get [$client message messagestore get latest $chat] messages] {
            if {[body $m] eq $word} { return 1 }
        }
        return 0
    }

    proc round {i} {
        variable Peers; variable Me; variable N; variable AT; variable Marks; variable Dir; variable KEEP; variable T0
        newDevice
        set base [dict get $Marks connected]
        set words {}
        # What each contact knows is looked at every 5 ms.
        set left $AT
        set deadline [expr {[clock milliseconds] + [lindex $AT end] + 15000}]
        while {[clock milliseconds] < $deadline} {
            set now [expr {[clock milliseconds] - $T0 - $base}]
            while {[llength $left] && [lindex $left 0] <= $now} {
                set left [lassign $left at]
                foreach {p peer} $Peers {
                    set word $p-$i-$at-[clock microseconds]
                    dict set words $p $at $word
                    [tacky client $peer] message send -chat $Me -body $word
                }
            }
            set dev [$N omemo device_id]
            if {$dev != 0} {
                mark identity
                foreach {p peer} $Peers {
                    set c [tacky client $peer]
                    if {$dev in [$c omemo ListOf $Me $p]} { mark $p-known }
                    if {[$c omemo BundleOf $Me $dev $p] ne "" || [$c omemo Session $Me $dev $p] ne ""} { mark $p-key }
                    if {[$c omemo BundleFailed $Me $dev $p]} { mark $p-FAILED }
                }
            }
            settle 5
            if {![llength $left] && [dict exists $Marks v2-key] && [dict exists $Marks legacy-key]} break
        }
        settle 1500
        set read {}
        foreach {p peer} $Peers {
            foreach at $AT {
                set ok [readBy $N $peer [dict get $words $p $at]]
                if {![readBy [tacky client $Me] $peer [dict get $words $p $at]]} { set ok "$ok,older:0" }
                lappend read $p@$at $ok
            }
        }
        if {!$KEEP} {
            # Off the lists before the next one signs in: over a slow link
            # its list would land on the next one's.
            catch {$N omemo retireDevice}
            set gone [$N omemo device_id]
            foreach p {v2 legacy} {
                waitUntil "$gone ni \[\[tacky client $Me\] omemo ListOf $Me $p\]" 60000
            }
        }
        catch {$N destroy}
        set N ""
        file delete -force $Dir
        puts stderr "newdev round $i base $base marks [lsort -stride 2 -index 1 -integer $Marks] read $read"
        # From "connected".
        list [dict map {k v} $Marks { expr {$v - $base} }] $read
    }

    proc median {l} { lindex [lsort -integer $l] [expr {[llength $l] / 2}] }

    proc rounds {} {
        variable ROUNDS; variable OPEN_MS; variable AT; variable KEEP
        set all {}
        set late {}
        for {set i 0} {$i < $ROUNDS} {incr i} {
            lassign [round $i] marks read
            dict for {k v} $marks { dict lappend all $k $v }
            dict for {k ok} $read {
                dict incr opened $k [expr {$ok eq "1"}]
                if {[lindex [split $k @] 1] >= $OPEN_MS && $ok ne "1"} { lappend late $i:$k:$ok }
            }
        }
        set order [lsort -integer -index 1 [lmap {k l} $all { list $k [median $l] }]]
        foreach e $order {
            set k [lindex $e 0]
            set l [dict get $all $k]
            puts stderr [format "newdev %-12s n=%d median %5d worst %5d ms after connected" $k [llength $l] [median $l] [lindex [lsort -integer $l] end]]
        }
        puts stderr "newdev opened of $ROUNDS: $opened"
        return $late
    }

    proc setup {} {
        variable Me; variable Peers; variable RELAY
        server_tacky {*}[expr {$RELAY eq "" ? {} : [list -connect-port $RELAY]}]
        set Me [newAccount]
        set v2 [newAccount]
        set legacy [newAccount]
        set Peers [list v2 $v2 legacy $legacy]
        foreach {p peer mode} [list v2 $v2 modern legacy $legacy legacy] {
            server_befriend $Me $peer
            tacky omemo set_mode -acc $peer -jid $Me -mode $mode
            set word hello-$p
            [tacky client $peer] message send -chat $Me -body $word
            waitUntil "\[::test::omemo_new_device::readBy \[tacky client $Me\] $peer $word\]"
        }
        # NEW_DEVICE_ARCHIVE lines from each contact, for the new device's
        # first walk to bring.
        foreach {p peer} $Peers {
            for {set i 0} {$i < [env NEW_DEVICE_ARCHIVE 0]} {incr i} {
                [tacky client $peer] message send -chat $Me -body "old $i"
                if {$i % 10 == 9} { settle 50 }
            }
            if {$i} { waitUntil "\[::test::omemo_new_device::readBy \[tacky client $Me\] $peer {old [expr {$i - 1}]}\]" 120000 }
        }
        settle 2000
    }

    test omemo-new-device-reads-soon-after-its-sign-in "what contacts write to an account from two seconds after its new device is connected on is read there, under both versions" \
        -constraints withServer \
        -setup { ::test::omemo_new_device::setup } \
        -cleanup {
            if {$::test::omemo_new_device::N ne ""} { catch {$::test::omemo_new_device::N destroy} }
            server_tacky_destroy
        } -body { ::test::omemo_new_device::rounds } -result {}
}
