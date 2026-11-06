# A benchmark, not a suite: a phone's cold start after the system killed
# the app, from the library's side, over a store of a real size. Named
# bench_*, so `run.tcl` never picks it up by itself:
#
#   docker/run.sh bash -c 'cd /src && tclsh9.0 tests/run.tcl -v bench_coldstart.tcl'
#
# A persistent profile split in two tiers as the Android app keeps it
# (accounts.db under the device key K1, the message stores under K2, which
# the fingerprint releases), BENCH_ACCOUNTS (1) accounts, each with
# BENCH_CHATS (200) chats -- two thirds roster contacts, a sixth bookmarked
# rooms, the rest strangers -- and BENCH_HISTORY (60000) rows of history
# over them, read up to the last few rows of each chat. The instance is
# then destroyed (the process killed) and built again on the same files,
# and each stage of what the app asks for at a start is timed:
#
#   tcl-boot    the packages loaded in a fresh interpreter;
#   create      tacky_type over the locked store (the backend's start);
#   unlock-k1   `storage unlock -key K1`: the call tier's boot
#               (CompleteUnlock: the modules, every client built in its
#               call tier and connected);
#   unlock-k2   `storage unlock -mainKey K2` from `call`: every client
#               promoted, built again full over its own store;
#   one-step    BENCH_ONESTEP=1 instead: one `unlock -key K1 -mainKey K2`
#               from `locked`, as the shell's open-main sends it;
#   list        `account list` and `chatlist get` (the chat list drawn);
#   history     the newest page of the first chat (a chat opened).
#
# The connection is the mock's, so no time is the network's. Wall and CPU
# per stage go to stderr as `bench: ...` lines; nothing about time is
# asserted (ROBOTS.md). BENCH_MEDIA=webrtc opens the media backend the
# phone opens (remote by default: none). BENCH_PROF=1 adds the CPU by method of the two
# unlocks (exclusive of the wrapped methods they called).
package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client
package require tacky::mockconn

namespace eval ::bench::cs {
    proc env {k d} { expr {[info exists ::env($k)] && $::env($k) ne "" ? $::env($k) : $d} }
    proc say {args} { puts stderr "bench: [join $args]" }
    proc cpu {} {
        set f [open /proc/self/stat]
        set s [read $f]
        close $f
        set s [string range $s [expr {[string last ")" $s] + 2}] end]
        expr {([lindex $s 11] + [lindex $s 12]) * 10}
    }
    # stage <label> <script>: run it at the caller's level, say its wall
    # and CPU time, return its result.
    proc stage {label script} {
        set c0 [cpu]
        set t0 [clock microseconds]
        set r [uplevel 1 $script]
        set t1 [clock microseconds]
        set c1 [cpu]
        variable times
        dict set times $label [expr {($t1 - $t0) / 1000.0}]
        say [format "%-10s wall %8.1f ms  cpu %6d ms" $label [expr {($t1 - $t0) / 1000.0}] [expr {$c1 - $c0}]]
        return $r
    }

    variable rec 0
    variable stack {}
    proc wrapProf {} {
        foreach ns [namespace children ::] {
            if {![string match ::tacky_* $ns]} continue
            foreach c [info commands ${ns}::Snit_method*] {
                if {[string match *__prof $c]} continue
                set label [string trimleft [namespace qualifiers $c] :]::[string range [namespace tail $c] 11 end]
                rename $c ${c}__prof
                proc $c args [string map [list @O@ [list ${c}__prof] @L@ [list $label]] {
                    if {!$::bench::cs::rec} { tailcall @O@ {*}$args }
                    set t0 [clock microseconds]
                    lappend ::bench::cs::stack 0
                    set c [catch {uplevel 1 [list @O@ {*}$args]} r o]
                    set el [expr {[clock microseconds] - $t0}]
                    set inner [lindex $::bench::cs::stack end]
                    set ::bench::cs::stack [lrange $::bench::cs::stack 0 end-1]
                    if {[llength $::bench::cs::stack]} {
                        lset ::bench::cs::stack end [expr {[lindex $::bench::cs::stack end] + $el}]
                    }
                    incr ::bench::cs::self(@L@) [expr {$el - $inner}]
                    incr ::bench::cs::calls(@L@)
                    dict incr o -level
                    return -options $o $r
                }]
            }
        }
    }
    proc profReport {} {
        set i 0
        foreach k [lsort -command {apply {{a b} { expr {$::bench::cs::self($b) - $::bench::cs::self($a)}}}} [array names ::bench::cs::self]] {
            if {[incr i] > [env BENCH_TOP 30]} break
            say [format "  %8.1f ms excl %7d  %s" [expr {$::bench::cs::self($k) / 1e3}] $::bench::cs::calls($k) $k]
        }
        array unset ::bench::cs::self
        array unset ::bench::cs::calls
    }

    proc fill {c NC H} {
        set chats {}
        set nRoster [expr {$NC * 2 / 3}]
        set nRooms [expr {$NC / 6}]
        for {set i 0} {$i < $NC} {incr i} {
            if {$i < $nRoster} {
                set jid contact$i@test.example.com
                $c roster StoreItem [j item -jid $jid -name "Contact $i" -subscription both]
            } elseif {$i < $nRoster + $nRooms} {
                set bare room$i@muc.test.example.com
                $c bookmarks Put [dict create jid $bare name "Room $i" autojoin 1 \
                    nick me password "" extensions_xml ""]
                set jid $bare?join
            } else {
                set jid stranger$i@test.example.com
            }
            lappend chats $jid
        }
        set base [expr {[clock microseconds] - 30 * 86400 * 1000000}]
        set batch {}
        for {set i 0} {$i < $H} {incr i} {
            set chat [lindex $chats [expr {($i / 25) % $NC}]]
            set from [expr {[string match *?join $chat] ? "[string range $chat 0 end-5]/nick[expr {$i % 7}]" : "$chat/phone"}]
            lappend batch [dict create timestamp [expr {$base + $i * 1000000}] \
                chat_jid $chat from_jid $from body "history $i [string repeat x 40]" \
                server_id hist$i own_id "" origin_id hist-o$i \
                raw_xml "<message id='hist-o$i'>[string repeat r 700]</message>"]
            if {[llength $batch] >= 25} {
                $c message messagestore store $batch
                set batch {}
            }
        }
        if {[llength $batch]} { $c message messagestore store $batch }
        foreach chat $chats {
            set ts [$c message messagestore lastMessage $chat]
            if {$ts ne ""} {
                $c message messagestore markOwnRead $chat [expr {[dict get $ts timestamp] - 5 * 1000000}]
            }
        }
        return $chats
    }
}

test bench-coldstart {a cold start over a split store of a real size, timed by stage} -setup {
    catch {rename ::tacky {}}
    proc ::tacky {args} {}
    mockconn::install
    jlog configure -logproc {apply {{opts} {}}}
    set cfg [file tempdir tacky-coldstart]
    file mkdir [file join $cfg data] [file join $cfg cache]
    set profile [list -media-backend [::bench::cs::env BENCH_MEDIA remote] -transient 0 -config-dir $cfg \
        -data-dir [file join $cfg data] -cache-dir [file join $cfg cache]]
} -cleanup {
    catch {::t destroy}
    mockconn::uninstall
    catch {rename ::tacky {}}
    jlog configure -logproc ""
    file delete -force $cfg
} -body {
    namespace eval ::bench::cs {}
    # The interpreter's own start: every package the backend loads, in a
    # fresh interpreter (the shared libraries are mapped already, so this
    # is the Tcl sourced and compiled, which is most of it).
    set ip [interp create]
    $ip eval [list set auto_path $::auto_path]
    ::bench::cs::stage tcl-boot { $ip eval {package require tacky::core::wire} }
    interp delete $ip
    set NA [::bench::cs::env BENCH_ACCOUNTS 1]
    set NC [::bench::cs::env BENCH_CHATS 200]
    set H [::bench::cs::env BENCH_HISTORY 60000]
    tacky_type create ::t {*}$profile
    set K1 [::tacky::core::keyring::random 32]
    set K2 [::tacky::core::keyring::random 32]
    set accs {}
    for {set a 0} {$a < $NA} {incr a} {
        set jid user$a@test.example.com
        lappend accs $jid
        t account add -acc $jid -password pw
        t account enable -acc $jid
        set c [t client $jid]
        $c conn configure -bound-jid $jid/res
        $c conn fire_ready 0
    }
    t storage encrypt -key $K1
    t storage split -mainKey $K2
    set h0 [clock milliseconds]
    foreach jid $accs { set chats [::bench::cs::fill [t client $jid] $NC $H] }
    ::bench::cs::say "store: $NA account(s), $NC chats, $H rows each, filled in [expr {[clock milliseconds] - $h0}] ms;" \
        "[join [lmap f [glob [file join $cfg data *]] { format %s=%dK [file tail $f] [expr {[file size $f] / 1024}] }] {, }]"
    t destroy
    ::bench::cs::say "calls of a split store: [expr {[::bench::cs::env BENCH_ONESTEP 0] ? {one-step} : {two-step}}]"

    ::bench::cs::stage create { tacky_type create ::t {*}$profile }
    if {[::bench::cs::env BENCH_PROF 0]} { ::bench::cs::wrapProf; set ::bench::cs::rec 1 }
    if {[::bench::cs::env BENCH_ONESTEP 0]} {
        ::bench::cs::stage one-step { t storage unlock -key $K1 -mainKey $K2 }
    } else {
        ::bench::cs::stage unlock-k1 { t storage unlock -key $K1 }
        if {[::bench::cs::env BENCH_PROF 0]} { ::bench::cs::profReport }
        ::bench::cs::stage unlock-k2 { t storage unlock -mainKey $K2 }
    }
    if {[::bench::cs::env BENCH_PROF 0]} { set ::bench::cs::rec 0; ::bench::cs::profReport }
    set state [t storage state]
    ::bench::cs::stage acc-list { t account list }
    set list [::bench::cs::stage chatlist { [t client [lindex $accs 0]] chatlist get }]
    ::bench::cs::stage history { [t client [lindex $accs 0]] message messagestore get latest [lindex $chats end] 50 }
    list $state [expr {[llength $list] > 0}]
} -result {unlocked 1}

cleanupTests
