package require tcltest 2.5
namespace import ::tcltest::*

# The binding as a whole: every command's argument checking, pc::new's
# options, and two peer connections wired to each other in one
# interpreter (host candidates on loopback, no ICE server) driving the
# callbacks, the data-channel and track commands and the event queue.
# test.tcl holds the lifecycle and the re-registration race; this file
# holds everything else.

package require another_rtc::rtc
# r::pc::new and so on: short aliases of the binding's commands.
foreach c [info commands ::another_rtc::rtc::*] {
    lappend all $c
}
foreach ns [namespace children ::another_rtc::rtc] {
    lappend all {*}[info commands ${ns}::*]
}
foreach c $all {
    set short [string map {::another_rtc::rtc:: ::r::} $c]
    namespace eval [namespace qualifiers $short] {}
    interp alias {} $short {} $c
}
::another_rtc::rtc::set-log-level error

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

# Blocks the interpreter thread for `ms` without servicing any event, so
# whatever libdatachannel's threads post meanwhile stays queued.
proc stall {ms} {
    set until [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $until} {}
}

# Records a callback's arguments in ::ev($key), in order.
proc rec {key args} { lappend ::ev($key) $args }

# Wires a's local descriptions and candidates into b and the other way.
proc wire {a b} {
    foreach {x y} [list $a $b $b $a] {
        r::pc::on-local-description $x [list apply {{peer pc sdp type} {
            lappend ::ev(desc,$pc) $type
            r::pc::set-remote-description $peer $sdp $type
        }} $y]
        r::pc::on-local-candidate $x [list apply {{peer pc cand mid} {
            catch { r::pc::add-remote-candidate $peer $cand $mid }
        }} $y]
    }
}

# -- argument checking ----------------------------------------------

# Every generated command with its usage, from its own wrong-#-args
# message. preload and cleanup take nothing (calling them bare would do
# their work) and create-web-socket's url is a string: they are tested
# on their own below.
proc usage-of {cmd} {
    catch {$cmd a b c d e f g} msg
    regexp {should be "\S+ ?(.*)"} $msg -> u
    set u
}
set ::generated {}
foreach ns {{} pc:: dc:: track:: common:: ws:: wsserver::} {
    foreach c [lsort [info commands ::another_rtc::rtc::${ns}*]] {
        if {[namespace tail $c] in {preload cleanup create-web-socket new set-log-level
                                    receive-message send-message receive-queue}} continue
        lappend ::generated $c
    }
}

test args-1.0 {every generated command refuses a wrong argument count, naming its usage} -body {
    set bad {}
    foreach c $::generated {
        if {![catch {$c a b c d e f g} msg] || ![string match {wrong # args: should be*} $msg]} {
            lappend bad $c $msg
        }
    }
    list [expr {[llength $::generated] > 60}] $bad
} -result {1 {}}

test args-1.1 {every generated command refuses an id that is not an integer} -body {
    set bad {}
    foreach c $::generated {
        set n [llength [usage-of $c]]
        if {![catch {$c {*}[lrepeat $n notanint]} msg] || ![string match {expected integer*} $msg]} {
            lappend bad $c $msg
        }
    }
    set bad
} -result {}

test args-1.2 {the second integer of the two-integer commands is checked as well} -body {
    set out {}
    foreach c {common::set-buffered-amount-low-threshold track::request-bitrate
               track::chain-rtcp-nack-responder common::set-track-rtp-timestamp} {
        catch {r::$c 1 notanint} msg
        lappend out [string match {expected integer*} $msg]
    }
    set out
} -result {1 1 1 1}

test args-1.2.1 {an unsigned parameter refuses a negative value instead of wrapping it} -body {
    # Cast to unsigned int, -1 was a request for 4294967295 bits per
    # second, and -1 threads. The check comes before the call, so no
    # object is needed to see it.
    set out {}
    foreach call {{set-thread-pool-size -1} {track::request-bitrate 1 -1}
                  {track::chain-rtcp-nack-responder 1 -5} {common::set-track-rtp-timestamp 1 -1}} {
        set args [lassign $call c]
        catch {r::$c {*}$args} msg
        lappend out $msg
    }
    lappend out [r::set-thread-pool-size 0]
    set out
} -result {{count must not be negative, got -1} {bitrate must not be negative, got -1} {maxStoredPacketsCount must not be negative, got -5} {timestamp must not be negative, got -1} 0}

test args-1.3 {preload, cleanup and create-web-socket have usages of their own} -body {
    set out {}
    foreach {c args} {preload x cleanup x create-web-socket {}} {
        catch {::another_rtc::rtc::$c {*}$args} msg
        lappend out $msg
    }
    set out
} -result {{wrong # args: should be "::another_rtc::rtc::preload "} {wrong # args: should be "::another_rtc::rtc::cleanup "} {wrong # args: should be "::another_rtc::rtc::create-web-socket url"}}

test args-1.4 {receive-message and send-message check their arguments} -body {
    set out {}
    foreach call {{common::receive-message} {common::receive-message x}
                  {common::send-message 1 d} {common::send-message x d 1}
                  {common::send-message 1 d x}} {
        set args [lassign $call c]
        catch {r::$c {*}$args} msg
        lappend out [lindex [split $msg :] 0]
    }
    set out
} -result {{wrong # args} {expected integer but got "x"} {wrong # args} {expected integer but got "x"} {expected integer but got "x"}}

test args-1.5 {set-log-level checks its level and its argument count} -body {
    set out {}
    catch {r::set-log-level} m; lappend out [string match {wrong # args*} $m]
    catch {r::set-log-level loud} m; lappend out $m
    set out
} -result {1 {bad log-level "loud": must be none, fatal, error, warning, info, debug, or verbose}}

test args-1.6 {an unknown id is an RTC error with libdatachannel's code, and is not open} -body {
    set out {}
    foreach call {{pc::close 999999} {common::is-open 999999} {common::receive-message 999999}
                  {pc::get-local-description 999999} {wsserver::get-port 999999}
                  {wsserver::delete 999999} {ws::delete 999999} {track::delete 999999}
                  {dc::delete 999999} {common::delete 999999}} {
        set args [lassign $call c]
        set rc [catch {r::$c {*}$args} msg opts]
        lappend out [list $c $rc [expr {$rc ? [dict get $opts -errorcode] : $msg}]]
    }
    set out
} -result {{pc::close 1 {RTC invalid}} {common::is-open 0 0} {common::receive-message 1 {RTC invalid}} {pc::get-local-description 1 {RTC invalid}} {wsserver::get-port 1 {RTC invalid}} {wsserver::delete 1 {RTC invalid}} {ws::delete 1 {RTC invalid}} {track::delete 1 {RTC invalid}} {dc::delete 1 {RTC invalid}} {common::delete 1 {RTC invalid}}}

# -- the loopback -----------------------------------------------------

test loopback-1.0 {two peers negotiate: state, ICE, gathering and signaling states arrive by name} -body {
    array unset ::ev
    # The media transport from the start: a track added to a pair whose
    # first negotiation carried only a data channel has none to open on.
    set a [r::pc::new -force-media-transport 1]
    set b [r::pc::new -force-media-transport 1]
    foreach pc [list $a $b] {
        r::pc::on-state-change           $pc [list rec state]
        r::pc::on-ice-state-change       $pc [list rec ice]
        r::pc::on-gathering-state-change $pc [list rec gathering]
        r::pc::on-signaling-state-change $pc [list rec signaling]
    }
    wire $a $b
    set ::dcB -1
    r::pc::on-data-channel $b [list apply {{pc dc} { set ::dcB $dc }}]
    set dcA [r::pc::create-data-channel $a chat]
    set up [wait-until {$::dcB >= 0 && [r::common::is-open $::dcB] && [r::common::is-open $dcA]
                        && "gathering-complete" in [lmap e $::ev(gathering) {lindex $e 1}]}]
    set states    [lsort -unique [lmap e $::ev(state) {lindex $e 1}]]
    set ices      [lsort -unique [lmap e $::ev(ice) {lindex $e 1}]]
    set signaling [lsort -unique [lmap e $::ev(signaling) {lindex $e 1}]]
    set result [list $up \
        [expr {"connected" in $states}] \
        [expr {"ice-connected" in $ices || "ice-completed" in $ices}] \
        [expr {"signaling-have-local-offer" in $signaling && "signaling-stable" in $signaling
               && "signaling-have-remote-offer" in $signaling}] \
        [lsort -unique [concat $::ev(desc,$a) $::ev(desc,$b)]]]
    set ::lb [list $a $b $dcA $::dcB]
    set result
} -result {1 1 1 1 {answer offer}}

test loopback-1.1 {descriptions, their types, addresses and the SCTP limits can be read back} -body {
    lassign $::lb a b dcA dcB
    list [string match "v=0*" [r::pc::get-local-description $a]] \
         [string match "v=0*" [r::pc::get-remote-description $b]] \
         [r::pc::get-local-description-type $a] [r::pc::get-remote-description-type $a] \
         [r::pc::get-local-description-type $b] \
         [regexp {^[0-9a-f.:]+:\d+$} [r::pc::get-local-address $a]] \
         [regexp {^[0-9a-f.:]+:\d+$} [r::pc::get-remote-address $b]] \
         [expr {[r::pc::get-max-data-channel-stream $a] > 0}] \
         [expr {[r::pc::get-remote-max-message-size $a] > 0}] \
         [r::pc::is-negotiation-needed $a]
} -result {1 1 offer answer answer 1 1 1 1 0}

test loopback-1.2 {a data channel reports its label, protocol, stream and limits} -body {
    lassign $::lb a b dcA dcB
    list [r::dc::get-label $dcA] [r::dc::get-label $dcB] [r::dc::get-protocol $dcA] \
         [expr {[r::dc::get-stream $dcA] == [r::dc::get-stream $dcB]}] \
         [r::common::is-open $dcA] [r::common::is-closed $dcA] \
         [expr {[r::common::max-message-size $dcA] > 0}] \
         [r::common::get-buffered-amount $dcA] \
         [r::common::set-buffered-amount-low-threshold $dcA 0]
} -result {chat chat {} 1 1 0 1 0 0}

test loopback-1.3 {with no message callback messages queue and receive-message takes them, text as text and bytes as bytes} -body {
    lassign $::lb a b dcA dcB
    set ::avail 0
    r::common::on-available $dcB [list apply {{id} { incr ::avail }}]
    r::common::send-message $dcA "h\u00e9llo" -1
    r::common::send-message $dcA "a\x00b\xff" 4
    # An empty binary message leaves the queue like any other (it stayed
    # at the head, and every receive after it answered empty): the text
    # after it has to come through.
    r::common::send-message $dcA "" 0
    r::common::send-message $dcA "end" -1
    set ok [wait-until {[r::common::get-available-amount $dcB] > 0 && $::avail > 0}]
    set got {}
    set deadline [expr {[clock milliseconds] + 5000}]
    while {"end" ni $got && [clock milliseconds] < $deadline} {
        set m [r::common::receive-message $dcB]
        if {$m ne ""} { lappend got $m } else { update }
    }
    set empty [r::common::receive-message $dcB]
    r::common::on-available $dcB ""
    list $ok [expr {[lindex $got 0] eq "h\u00e9llo"}] [binary encode hex [lindex $got 1]] \
         [lrange $got 2 end] [string length $empty]
} -result {1 1 610062ff end 0}

test loopback-1.4 {a message callback gets text as a string and binary as bytes, NULs intact} -body {
    lassign $::lb a b dcA dcB
    set ::msgs {}
    r::common::on-message $dcB [list apply {{id m} { lappend ::msgs $m }}]
    r::common::send-message $dcA "text" -1
    r::common::send-message $dcA "x\x00y" 3
    r::common::send-message $dcA "" 0
    set ok [wait-until {[llength $::msgs] >= 3}]
    r::common::on-message $dcB ""
    list $ok [lindex $::msgs 0] [binary encode hex [lindex $::msgs 1]] [string length [lindex $::msgs 2]]
} -result {1 text 780079 0}

test loopback-1.5 {send-message refuses a size beyond the data} -body {
    lassign $::lb a b dcA dcB
    catch {r::common::send-message $dcA abc 4} msg
    set msg
} -result {size 4 exceeds data length 3}

test loopback-1.6 {the buffered-amount-low callback fires once the queue drains below the threshold} -body {
    lassign $::lb a b dcA dcB
    set ::low 0
    r::common::set-buffered-amount-low-threshold $dcA 1
    r::common::on-buffered-amount-low $dcA [list apply {{id} { incr ::low }}]
    set blob [string repeat x 60000]
    for {set i 0} {$i < 200} {incr i} { r::common::send-message $dcA $blob [string length $blob] }
    set queued [r::common::get-buffered-amount $dcA]
    set ok [wait-until {$::low > 0}]
    r::common::on-buffered-amount-low $dcA ""
    list [expr {$queued > 0}] $ok
} -result {1 1}

test loopback-1.7 {closing a channel fires on-closed at both ends and is-closed turns true} -body {
    lassign $::lb a b dcA dcB
    set ::closed {}
    r::common::on-closed $dcA [list apply {{id} { lappend ::closed a }}]
    r::common::on-closed $dcB [list apply {{id} { lappend ::closed b }}]
    r::common::close $dcA
    set ok [wait-until {[llength $::closed] >= 2}]
    # Sending on it now is libdatachannel's runtime failure, not a bad id.
    catch {r::common::send-message $dcA late -1} msg opts
    list $ok [lsort $::closed] [r::common::is-closed $dcA] $msg [dict get $opts -errorcode]
} -result {1 {a b} 1 {rtc error: failure} {RTC failure}}

test loopback-1.8 {a second channel opens on the connected pair and on-open fires for it} -body {
    lassign $::lb a b dcA dcB
    set ::opened 0
    set ::dcB -1
    set dc2 [r::pc::create-data-channel $a second]
    r::common::on-open $dc2 [list apply {{id} { incr ::opened }}]
    set ok [wait-until {$::opened > 0 && $::dcB >= 0}]
    set label [r::dc::get-label $::dcB]
    r::common::delete $dc2
    list $ok $label
} -result {1 second}

test loopback-1.9 {a callback that fails is a background error, and the next event still arrives} -body {
    lassign $::lb a b dcA dcB
    set ::bg {}
    interp bgerror {} [list apply {{msg opts} { lappend ::bg $msg }}]
    set ::dcB -1
    set dc3 [r::pc::create-data-channel $a third]
    r::common::on-open $dc3 [list apply {{id} { error "boom $id" }}]
    set ok [wait-until {[llength $::bg] > 0 && $::dcB >= 0}]
    interp bgerror {} ::tcl::Bgerror
    r::common::delete $dc3
    list $ok [string match "boom *" [lindex $::bg 0]]
} -result {1 1}

test loopback-1.10 {a callback prefix that is not a list runs as one command word} -body {
    lassign $::lb a b dcA dcB
    set ::bg {}
    interp bgerror {} [list apply {{msg opts} { lappend ::bg $msg }}]
    set ::dcB -1
    set dc4 [r::pc::create-data-channel $a fourth]
    r::common::on-open $dc4 "\{unbalanced"
    set ok [wait-until {[llength $::bg] > 0}]
    interp bgerror {} ::tcl::Bgerror
    r::common::delete $dc4
    list $ok [string match {invalid command name "?unbalanced"} [lindex $::bg 0]]
} -result {1 1}

test loopback-1.11 {a flood the interpreter does not service stops queueing at the cap and switches the channel to pull mode, losing nothing} -body {
    lassign $::lb a b - -
    set ::dcB -1
    r::pc::on-data-channel $b [list apply {{pc dc} { set ::dcB $dc }}]
    set dcA [r::pc::create-data-channel $a flood]
    if {![wait-until {$::dcB >= 0 && [r::common::is-open $::dcB] && [r::common::is-open $dcA]}]} {
        error "the flood channel did not open"
    }
    set dcB $::dcB
    set ::got 0
    set ::bytes 0
    set ::order 1
    r::common::on-message $dcB [list apply {{id m} {
        binary scan $m Iu seq
        if {$seq != $::got} { set ::order 0 }
        incr ::got
        incr ::bytes [string length $m]
    }}]
    # 64 MiB in 16 KiB messages, each numbered, sent while this thread
    # services nothing: every message the receiving side gets meanwhile is
    # queued for this thread, which does not dispatch it.
    set size 16384
    set n 4096
    set pad [string repeat x [expr {$size - 4}]]
    for {set i 0} {$i < $n} {incr i} {
        set m [binary format Iu $i]$pad
        r::common::send-message $dcA $m $size
    }
    # Still without servicing events: wait for the switch, then let the
    # flood go on a second longer against it.
    set deadline [expr {[clock milliseconds] + 20000}]
    while {![dict get [r::common::receive-queue $dcB] pull]
           && [clock milliseconds] < $deadline} {
        after 20
    }
    after 1000
    set q [r::common::receive-queue $dcB]
    set cap [dict get $q cap]
    # Past the cap the rest waits in libdatachannel's receive queue and at
    # the sender, not here.
    set waiting [r::common::get-available-amount $dcB]
    set unsent [r::common::get-buffered-amount $dcA]
    set ok [wait-until {$::got == $n} 30000]
    set after [r::common::receive-queue $dcB]
    r::common::on-message $dcB ""
    r::dc::delete $dcB
    r::dc::delete $dcA
    list [dict get $q pull] [expr {[dict get $q queued] <= $cap + $size}] \
         [expr {[dict get $q peak] <= $cap + $size}] [expr {[dict get $q peak] >= $cap}] \
         [expr {$waiting > 0 || $unsent > 0}] \
         $ok $::got [expr {$::bytes == $n * $size}] $::order [dict get $after queued]
} -result {1 1 1 1 1 1 4096 1 1 0}

test loopback-1.12 {receive-queue checks its arguments and answers zeros for an id with no callback} -body {
    list [catch {r::common::receive-queue} m1] [string match {wrong # args: should be "*receive-queue id"} $m1] \
         [catch {r::common::receive-queue x} m2] $m2 [r::common::receive-queue 999997]
} -result {1 1 1 {expected integer but got "x"} {queued 0 peak 0 pull 0 cap 16777216}}

# -- tracks -------------------------------------------------------------

set ::audioMedia "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=mid:audio\r\na=sendrecv\r\na=rtpmap:111 opus/48000/2\r\na=ssrc:1234 cname:tacky\r\n"

test track-1.0 {a track added to the connected pair is renegotiated and arrives at the other side with its description and mid} -body {
    lassign $::lb a b dcA dcB
    set ::trB -1
    r::pc::on-track $b [list apply {{pc tr} { set ::trB $tr }}]
    set trA [r::pc::add-track $a $::audioMedia]
    # Adding a track does not renegotiate by itself: the new offer is the
    # caller's to start.
    r::pc::set-local-description $a offer
    set ok [wait-until {$::trB >= 0 && [r::common::is-open $trA]}]
    set ::tr [list $a $b $trA $::trB]
    list $ok [r::track::get-mid $trA] [r::track::get-mid $::trB] \
         [string match "*opus/48000/2*" [r::track::get-description $trA]]
} -result {1 audio audio 1}

test track-1.1 {the RTCP handlers chain onto an open track, and pli and remb callbacks register} -body {
    lassign $::tr a b trA trB
    list [r::track::chain-rtcp-receiving-session $trB] \
         [r::track::on-pli  $trA [list rec pli]] \
         [r::track::on-remb $trA [list rec remb]] \
         [r::track::on-pli  $trA ""]
} -result {0 0 0 0}

test track-1.2 {the calls a track without a packetizer cannot answer are RTC errors} -body {
    lassign $::tr a b trA trB
    set out {}
    foreach call [list [list track::chain-rtcp-sr-reporter $trA] \
                       [list track::chain-rtcp-nack-responder $trA 64] \
                       [list common::set-track-rtp-timestamp $trA 1000]] {
        set args [lassign $call c]
        lappend out [catch {r::$c {*}$args}]
    }
    # Keyframe and bitrate requests go out as RTCP on an open track.
    lappend out [catch {r::track::request-keyframe $trB}] [catch {r::track::request-bitrate $trB 300000}]
    set out
} -result {1 0 1 0 0}

test track-1.3 {a pc with auto-negotiation off has no description until the caller makes the offer} -body {
    set pc [r::pc::new -disable-auto-negotiation 1]
    set trk [r::pc::add-track $pc $::audioMedia]
    set out [list [r::pc::is-negotiation-needed $pc] [catch {r::pc::get-local-description $pc} m opts] $m]
    lappend out [string match "v=0*" [r::pc::create-offer $pc]]
    # With the offer still local, create-answer is libdatachannel's to
    # judge (it has answered with an SDP and refused, run to run): either
    # way it comes back as one or the other, not a crash.
    lappend out [expr {[catch {r::pc::create-answer $pc} m] ? [string match "rtc error: *" $m] : [string match "v=0*" $m]}]
    r::track::delete $trk
    r::pc::delete $pc
    set out
} -result {1 1 {rtc error: not-avail} 1 1}

test track-1.4 {a PLI reaches the pli callback once however often it was set, and not at all once cleared} -body {
    lassign $::tr a b trA trB
    # A raw RTCP PLI (PT 206, FMT 1) for the m-line's SSRC, sent as it is
    # on a track with no packetizer.
    set pkt [binary format cucuSuIuIu 0x81 206 2 5678 1234]
    # libdatachannel's handlers for PLI and REMB are chained, never
    # replaced: every set added one more (each PLI counted once per set,
    # track-1.1's included) and a clear chained one that calls a null
    # function (the next PLI a segfault).
    set ::pli {}
    r::track::on-pli $trA [list apply {{id} { lappend ::pli first }}]
    r::track::on-pli $trA [list apply {{id} { lappend ::pli second }}]
    r::track::on-remb $trA ""
    set sent [r::common::send-message $trB $pkt [string length $pkt]]
    set ok [wait-until {[llength $::pli] > 0} 5000]
    wait-until 0 300
    set once $::pli
    r::track::on-pli $trA ""
    set ::pli {}
    r::common::send-message $trB $pkt [string length $pkt]
    wait-until 0 300
    list $sent $ok $once $::pli
} -result {0 1 second {}}

# -- the event queue ----------------------------------------------------

test queue-1.1 {a pc's queued string and two-string events are dropped by its delete} -body {
    set a [r::pc::new]
    set b [r::pc::new]
    set ::late {}
    r::pc::on-gathering-state-change $a [list apply {{pc s} { lappend ::late gathering }}]
    r::pc::on-signaling-state-change $a [list apply {{pc s} { lappend ::late signaling }}]
    r::pc::on-local-description      $a [list apply {{pc s t} { lappend ::late desc }}]
    r::pc::on-local-candidate        $a [list apply {{pc c m} { lappend ::late cand }}]
    r::pc::create-data-channel $a x
    stall 500
    r::pc::delete $a
    r::pc::delete $b
    update
    set ::late
} -result {}

test queue-1.2 {a callback may delete its own pc: the event it runs from completes and the ones queued after it are dropped} -body {
    set a [r::pc::new]
    set ::late {}
    # Whichever of the pc's events comes first deletes the pc. The event
    # being dispatched is still in Tcl's queue (with no procedure while it
    # runs), and the delete has to pass over it.
    foreach on {on-gathering-state-change on-signaling-state-change on-local-description on-local-candidate} {
        r::pc::$on $a [list apply {{pc args} { lappend ::late $pc; r::pc::delete $pc }}]
    }
    r::pc::create-data-channel $a x
    stall 500
    update
    list [llength $::late] [expr {[lindex $::late 0] == $a}] [catch {r::pc::close $a}]
} -result {1 1 1}

test register-1.0 {a callback libdatachannel refuses leaves the previous script in place} -body {
    set pc [r::pc::new]
    r::pc::on-state-change $pc [list rec state]
    r::pc::delete $pc
    # The id is gone: the setter fails, and clearing an id nothing was
    # ever registered for is a no-op in the registry but still an error.
    list [catch {r::pc::on-state-change $pc [list rec other]} m1 o1] [dict get $o1 -errorcode] \
         [catch {r::pc::on-state-change 999998 ""} m2 o2] [dict get $o2 -errorcode]
} -result {1 {RTC invalid} 1 {RTC invalid}}

# -- logging --------------------------------------------------------------

test log-1.0 {set-log-level with a callback relays libdatachannel's lines with their level; without one it clears it} -body {
    set ::logs {}
    r::set-log-level verbose [list apply {{id level msg} { lappend ::logs [list $id $level] }}]
    set pc [r::pc::new]
    r::pc::create-data-channel $pc x
    set ok [wait-until {[llength $::logs] > 0}]
    r::pc::delete $pc
    r::set-log-level error
    update
    set n [llength $::logs]
    set pc [r::pc::new]
    r::pc::delete $pc
    stall 100
    update
    list $ok [lindex $::logs 0 0] [expr {[lindex $::logs 0 1] in {fatal error warning info debug verbose}}] \
         [expr {[llength $::logs] == $n}]
} -result {1 -424242 1 1}

# -- web sockets and the globals ---------------------------------------

# The path and the address are read right after create: whether the failed
# connect has already closed the socket by then is the machine's business
# (seen both ways on 2026-10-05), so each is either the URL's or not-avail.
test ws-1.0 {a web socket to a closed loopback port answers path and address or not-avail, and ends in an error or a close} -body {
    set ::wsev {}
    set ws [r::create-web-socket ws://127.0.0.1:9/tacky/path]
    r::common::on-error  $ws [list apply {{id e} { lappend ::wsev error }}]
    r::common::on-closed $ws [list apply {{id} { lappend ::wsev closed }}]
    catch {r::ws::get-path $ws} path
    catch {r::ws::get-remote-address $ws} addr opts
    set ok [wait-until {[llength $::wsev] > 0}]
    r::ws::delete $ws
    list [expr {$path in {/tacky/path {rtc error: not-avail}}}] $ok [expr {$addr in {127.0.0.1:9 {rtc error: not-avail}}}]
} -result {1 1 1}

# rtcCleanup is not called: it tears down every object the process has,
# including ones a later suite in the same interpreter would use.
test globals-1.0 {set-thread-pool-size and preload run} -body {
    list [r::set-thread-pool-size 0] [r::preload]
} -result {0 {}}

test globals-1.2 {loading the binding into an interpreter that already provides another version of it is an error} -body {
    set i [interp create]
    set rc [catch {
        $i eval [list package provide another_rtc::rtc 0.0.1]
        $i eval [package ifneeded another_rtc::rtc [package provide another_rtc::rtc]]
    } msg]
    interp delete $i
    list $rc [string match {conflicting versions provided for package "another_rtc::rtc": 0.0.1, then *} $msg]
} -result {1 1}

test globals-1.1 {cleanup tears down every object, in a process of its own} -body {
    set f [makeFile {
        package require another_rtc::rtc
        set ns ::another_rtc::rtc
        ${ns}::set-log-level none
        set pc [${ns}::pc::new]
        ${ns}::pc::create-data-channel $pc x
        puts [list [${ns}::cleanup] [catch {${ns}::pc::close $pc} m opts] [dict get $opts -errorcode]]
    } cleanup.tcl]
    set out [exec [info nameofexecutable] $f 2>@1]
    removeFile cleanup.tcl
    lindex [split [string trim $out] \n] end
} -result {{} 1 {RTC invalid}}

# Last, because it closes the one connected pair: every pair this file
# connects is the one loopback-1.0 opened. Closing a connected pc and then
# running another DTLS handshake in the process is known-bug-1.0 below.
test queue-1.0 {deleting the pair drops the events still queued for it, of every kind} -body {
    lassign $::lb a b - -
    lassign $::tr - - trA trB
    # loopback-1.7 closed the first channel: a fresh one to send on.
    set ::dcB -1
    r::pc::on-data-channel $b [list apply {{pc dc} { set ::dcB $dc }}]
    set dcA [r::pc::create-data-channel $a queued]
    if {![wait-until {$::dcB >= 0 && [r::common::is-open $::dcB] && [r::common::is-open $dcA]}]} {
        error "the queued channel did not open"
    }
    set dcB $::dcB
    set ::late {}
    foreach pc [list $a $b] {
        r::pc::on-state-change     $pc [list apply {{pc s} { lappend ::late state }}]
        r::pc::on-local-candidate  $pc [list apply {{pc c m} { lappend ::late cand }}]
    }
    r::pc::on-data-channel $b [list apply {{pc dc} { lappend ::late dc }}]
    r::common::on-message $dcB [list apply {{id m} { lappend ::late msg }}]
    r::common::on-closed $dcA [list apply {{id} { lappend ::late closed }}]
    # Events of every shape pile up while the interpreter does not service
    # its queue: messages (bytes), a new channel (int), the pair's state
    # (string) as it closes.
    r::common::send-message $dcA "t" -1
    r::common::send-message $dcA "b" 1
    r::pc::create-data-channel $a more
    stall 500
    # The deletes run on this thread and drop the queued events with the
    # registry entries.
    r::dc::delete $dcB
    r::track::delete $trA
    r::pc::close $a
    stall 300
    r::dc::delete $dcA
    r::pc::delete $a
    r::pc::delete $b
    update
    unset ::lb ::tr
    set ::late
} -result {}

# -- pc::new ---------------------------------------------------------

# After the loopback on purpose: a pc made with another certificate type
# generates its certificate on libdatachannel's pool, and a handshake that
# follows it in the process is known-bug-1.0's (below) to lose.

test pc-new-1.0 {pc::new takes every option of rtcConfiguration} -body {
    set pc [r::pc::new -ice-servers {stun:127.0.0.1:3478} -ice-servers {stun:127.0.0.1:3479 turn:u:p@127.0.0.1:3478} \
        -bind-address 127.0.0.1 -proxy-server http://127.0.0.1:3128 -certificate-type ecdsa -ice-transport-policy all \
        -enable-ice-tcp 0 -enable-ice-udp-mux 1 -disable-auto-negotiation yes \
        -force-media-transport false -port-range-begin 40000 -port-range-end 40100 \
        -mtu 1200 -max-message-size 65536]
    set ok [expr {$pc > 0}]
    r::pc::delete $pc
    set ok
} -result 1

test pc-new-1.1 {each certificate type and transport policy is accepted} -body {
    set out {}
    foreach ct {default ecdsa rsa} tp {all relay all} {
        set pc [r::pc::new -certificate-type $ct -ice-transport-policy $tp]
        lappend out [expr {$pc > 0}]
        r::pc::delete $pc
    }
    set out
} -result {1 1 1}

test pc-new-1.2 {pc::new names what is wrong with its options} -body {
    set out {}
    foreach opts {{-mtu} {-colour red} {-certificate-type dsa} {-ice-transport-policy some}
                  {-enable-ice-tcp maybe} {-enable-ice-udp-mux maybe}
                  {-disable-auto-negotiation maybe} {-force-media-transport maybe}
                  {-port-range-begin x} {-port-range-end x} {-mtu x} {-max-message-size x}
                  {-ice-servers "\{"} {-ice-servers {stun:x} -mtu}
                  {-ice-servers {stun:x} -mtu x}} {
        catch {r::pc::new {*}$opts} msg
        lappend out $msg
    }
    set out
} -result {{option -mtu requires a value} {unknown option: -colour} {bad certificate-type "dsa": must be default, ecdsa, or rsa} {bad transport-policy "some": must be all or relay} {expected boolean value but got "maybe"} {expected boolean value but got "maybe"} {expected boolean value but got "maybe"} {expected boolean value but got "maybe"} {expected integer but got "x"} {expected integer but got "x"} {expected integer but got "x"} {expected integer but got "x"} {unmatched open brace in list} {option -mtu requires a value} {expected integer but got "x"}}

# -- known bugs -----------------------------------------------------------

# libdatachannel over LibreSSL: after a connected pc is closed, a later DTLS
# handshake in the same process now and then fails at once ("Handshake
# failed: fatal I/O error", as if the error left by the closed transport's
# SSL_shutdown were still on the worker thread's error queue), and the
# retransmit timer then runs DTLSv1_handle_timeout on the failed SSL,
# where a LibreSSL assertion ends the process with _exit(1) (OpenSSLDie,
# from dtls1_retransmit_message). About one pair in thirty; a call hung up
# and followed by another is exactly this. Run with -constraints knownBug.
test known-bug-1.0 {connected pairs opened and closed one after another do not end the process} -constraints knownBug -body {
    set f [makeFile {
        package require another_rtc::rtc
        set ns ::another_rtc::rtc
        ${ns}::set-log-level none
        proc wait-until {cond} {
            set deadline [expr {[clock milliseconds] + 15000}]
            while {![uplevel 1 [list expr $cond]] && [clock milliseconds] < $deadline} {
                after 10 { set ::_tick 1 }; vwait ::_tick
            }
        }
        for {set i 0} {$i < 60} {incr i} {
            set a [${ns}::pc::new]; set b [${ns}::pc::new]
            foreach {x y} [list $a $b $b $a] {
                ${ns}::pc::on-local-description $x [list apply {{ns peer pc sdp type} {
                    ${ns}::pc::set-remote-description $peer $sdp $type }} $ns $y]
                ${ns}::pc::on-local-candidate $x [list apply {{ns peer pc cand mid} {
                    catch { ${ns}::pc::add-remote-candidate $peer $cand $mid } }} $ns $y]
            }
            set ::dcB -1
            ${ns}::pc::on-data-channel $b [list apply {{pc dc} { set ::dcB $dc }}]
            set dcA [${ns}::pc::create-data-channel $a x]
            wait-until {$::dcB >= 0 && [${ns}::common::is-open $::dcB]}
            foreach pc [list $a $b] { ${ns}::pc::close $pc; ${ns}::pc::delete $pc }
        }
        puts done
    } pairs.tcl]
    set rc [catch {exec [info nameofexecutable] $f 2>@1} out]
    removeFile pairs.tcl
    list $rc [lindex [split [string trim $out] \n] end]
} -result {0 done}

# Capture failure count before cleanupTests - it resets the counter.
set _failed $::tcltest::numTests(Failed)
cleanupTests
if {$_failed > 0} { exit 1 }
