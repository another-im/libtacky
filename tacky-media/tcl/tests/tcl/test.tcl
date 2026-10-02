package require tcltest 2.5
namespace import ::tcltest::*

package require tackymedia::datachannel::rtc
::tacky::media::datachannel::rtc::set-log-level error

test pc-lifecycle-1.0 {pc::new returns positive id; delete returns 0} -body {
    set pc [::tacky::media::datachannel::rtc::pc::new]
    set positive [expr {$pc > 0}]
    set rc [::tacky::media::datachannel::rtc::pc::delete $pc]
    list $positive $rc
} -result {1 0}

test pc-callback-lifecycle-1.0 {register every PC callback, delete, register again on a fresh id - must not crash} -body {
    set pc [::tacky::media::datachannel::rtc::pc::new]
    ::tacky::media::datachannel::rtc::pc::on-state-change            $pc dummy
    ::tacky::media::datachannel::rtc::pc::on-ice-state-change        $pc dummy
    ::tacky::media::datachannel::rtc::pc::on-gathering-state-change  $pc dummy
    ::tacky::media::datachannel::rtc::pc::on-signaling-state-change  $pc dummy
    ::tacky::media::datachannel::rtc::pc::on-local-description       $pc dummy
    ::tacky::media::datachannel::rtc::pc::on-local-candidate         $pc dummy
    ::tacky::media::datachannel::rtc::pc::on-data-channel            $pc dummy
    ::tacky::media::datachannel::rtc::pc::on-track                   $pc dummy
    ::tacky::media::datachannel::rtc::pc::delete $pc

    set pc [::tacky::media::datachannel::rtc::pc::new]
    ::tacky::media::datachannel::rtc::pc::on-state-change $pc dummy
    ::tacky::media::datachannel::rtc::pc::delete $pc
    set ok 1
} -result 1

test error-return-1.0 {libdatachannel negative return becomes a Tcl error with RTC errorcode} -body {
    catch {::tacky::media::datachannel::rtc::pc::delete 999999} _ opts
    dict get $opts -errorcode
} -result {RTC invalid}

test create-offer-1.0 {create-offer answers every time, though each call makes an offer of a length of its own} -body {
    # The probe for the size and the read are two calls, each making an
    # offer afresh, whose o= session ids are random numbers of varying
    # width: a longer second offer was refused as too small (RTC
    # too-small) about one call in ten.
    set pc [::tacky::media::datachannel::rtc::pc::new -disable-auto-negotiation 1]
    set tr [::tacky::media::datachannel::rtc::pc::add-track $pc "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=mid:audio\r\na=sendrecv\r\na=rtpmap:111 opus/48000/2\r\n"]
    set failed 0
    for {set i 0} {$i < 200} {incr i} {
        if {[catch {::tacky::media::datachannel::rtc::pc::create-offer $pc} m] || ![string match "v=0*" $m]} { incr failed }
    }
    ::tacky::media::datachannel::rtc::track::delete $tr
    ::tacky::media::datachannel::rtc::pc::delete $pc
    set failed
} -result 0

# Services the event queue until `cond` (evaluated in the caller's scope)
# is true or `ms` have passed; returns whether it became true.
proc wait-until {cond {ms 15000}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $cond]]} {
        if {[clock milliseconds] > $deadline} { return 0 }
        after 10 { set ::_tick 1 }
        vwait ::_tick
    }
    return 1
}

# Two peer connections wired to each other in-process (host candidates,
# no ICE server) with one data channel from a to b. Returns
# {pcA pcB dcA dcB} once both ends report the channel open.
proc loopback-data-channel {} {
    set a [::tacky::media::datachannel::rtc::pc::new]
    set b [::tacky::media::datachannel::rtc::pc::new]
    foreach {x y} [list $a $b $b $a] {
        ::tacky::media::datachannel::rtc::pc::on-local-description $x [list apply {{peer pc sdp type} {
            ::tacky::media::datachannel::rtc::pc::set-remote-description $peer $sdp $type
        }} $y]
        ::tacky::media::datachannel::rtc::pc::on-local-candidate $x [list apply {{peer pc cand mid} {
            ::tacky::media::datachannel::rtc::pc::add-remote-candidate $peer $cand $mid
        }} $y]
    }
    set ::loop(dcB) -1
    ::tacky::media::datachannel::rtc::pc::on-data-channel $b [list apply {{pc dc} { set ::loop(dcB) $dc }}]
    set dcA [::tacky::media::datachannel::rtc::pc::create-data-channel $a flood]
    if {![wait-until {$::loop(dcB) >= 0 && [::tacky::media::datachannel::rtc::common::is-open $::loop(dcB)]
                      && [::tacky::media::datachannel::rtc::common::is-open $dcA]}]} {
        error "loopback data channel did not open"
    }
    list $a $b $dcA $::loop(dcB)
}

test callback-reregister-under-delivery-1.0 {clearing and re-setting a callback while libdatachannel delivers events for it must not deadlock} -body {
    # The worker thread delivering a message holds the callback's mutex
    # for the whole invocation and, from the trampoline, takes the
    # registry mutex; the interpreter thread once took the registry mutex
    # and then, inside rtcSetMessageCallback, the callback mutex. With
    # messages arriving continuously, clearing and re-setting the slot in
    # a tight loop met that window within a few thousand iterations and
    # hung both threads; the ctest timeout is the failure detector. This
    # is the shape of every hang-up, which clears five pc slots while ICE
    # candidates are still flowing.
    lassign [loopback-data-channel] a b dcA dcB
    set ::got 0
    set script [list apply {{id msg} { incr ::got }}]
    ::tacky::media::datachannel::rtc::common::on-message $dcB $script
    for {set i 0} {$i < 10000} {incr i} {
        ::tacky::media::datachannel::rtc::common::send-message $dcA x -1
        ::tacky::media::datachannel::rtc::common::on-message $dcB ""
        ::tacky::media::datachannel::rtc::common::on-message $dcB $script
        if {$i % 64 == 0} { update }
    }
    set delivered [wait-until {$::got > 0}]
    foreach dc [list $dcA $dcB] {
        ::tacky::media::datachannel::rtc::common::on-message $dc ""
        ::tacky::media::datachannel::rtc::dc::delete $dc
    }
    foreach pc [list $a $b] {
        ::tacky::media::datachannel::rtc::pc::on-local-description $pc ""
        ::tacky::media::datachannel::rtc::pc::on-local-candidate   $pc ""
        ::tacky::media::datachannel::rtc::pc::on-data-channel      $pc ""
        ::tacky::media::datachannel::rtc::pc::close  $pc
        ::tacky::media::datachannel::rtc::pc::delete $pc
    }
    set delivered
} -result 1

test interp-delete-1.0 {deleting the interpreter that registered callbacks and the log sink leaves nothing to dispatch to it} -body {
    # The registry kept the child's raw Tcl_Interp* and thread id, and a
    # callback or log line arriving after `interp delete` was evaluated in
    # the freed interpreter. The child's scripts reach this interpreter
    # through aliases, which die with the child, so what is counted here
    # after the delete is the dispatch itself: it must not happen, and
    # the process must still be here to say so.
    set ::reached {}
    proc ::reached {args} { lappend ::reached $args }
    interp create child
    child alias reached ::reached
    set pc [child eval {
        package require tackymedia::datachannel::rtc
        set ns ::tacky::media::datachannel::rtc
        ${ns}::set-log-level verbose reached
        set pc [${ns}::pc::new]
        ${ns}::pc::on-state-change            $pc reached
        ${ns}::pc::on-gathering-state-change  $pc reached
        ${ns}::pc::on-signaling-state-change  $pc reached
        ${ns}::pc::on-local-description       $pc reached
        ${ns}::pc::on-local-candidate         $pc reached
        ${ns}::pc::create-data-channel $pc x
        set pc
    }]
    set lived [wait-until {[llength $::reached] > 0}]
    set ::reached {}
    interp delete child

    # The pc is still there: close it, which fires its state callbacks,
    # and make another, which logs at verbose. Then let it all drain.
    ::tacky::media::datachannel::rtc::pc::close $pc
    set pc2 [::tacky::media::datachannel::rtc::pc::new]
    ::tacky::media::datachannel::rtc::pc::create-data-channel $pc2 y
    after 100 { set ::_drained 1 }
    vwait ::_drained
    update
    ::tacky::media::datachannel::rtc::pc::delete $pc
    ::tacky::media::datachannel::rtc::pc::delete $pc2

    # The logger is back on stderr: a sink set now hears lines again.
    set ::logs {}
    ::tacky::media::datachannel::rtc::set-log-level verbose [list apply {{id level msg} { lappend ::logs $level }}]
    set pc3 [::tacky::media::datachannel::rtc::pc::new]
    ::tacky::media::datachannel::rtc::pc::create-data-channel $pc3 z
    set heard [wait-until {[llength $::logs] > 0}]
    ::tacky::media::datachannel::rtc::pc::delete $pc3
    ::tacky::media::datachannel::rtc::set-log-level error
    update
    list $lived $::reached $heard
} -result {1 {} 1}

# Capture failure count before cleanupTests - it resets the counter.
set _failed $::tcltest::numTests(Failed)
cleanupTests
if {$_failed > 0} { exit 1 }
