# The lib/stubs stand-ins for the another-rtc natives (packages
# tackymedia::datachannel::{rtc,audio,video} at version 0.0): what a build
# without another-rtc's extensions loads, so the another-rtc backend and its callers
# still resolve every command they name. Each one refuses -- through the
# ensemble and through the qualified proc form every call site uses -- with
# its extension's "not available in this build" message rather than return
# anything plausible (ROBOTS.md 2.4), and marks its namespace `stub 1` for
# the backend's capabilities. A build that carries the real extensions
# loads no stub, so each case runs under `stubs<ns>` only.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mockrtc

# Each stub: its namespace, the name its refusal gives the extension, and
# every command it defines (the list each file's header documents).
set ::st_stubs {
    rtc tackymedia::datachannel::rtc {
        set-log-level
        pc::new pc::add-track pc::set-local-description pc::set-remote-description
        pc::add-remote-candidate pc::close pc::delete
        pc::on-local-description pc::on-local-candidate
        pc::on-gathering-state-change pc::on-state-change pc::on-track
        track::get-mid track::get-description track::request-keyframe
    }
    audio rtcma {
        set-log-level enumerate-devices
        capturer::new capturer::attach capturer::start capturer::set-volume
        capturer::reopen capturer::destroy
        player::new player::attach player::start player::set-volume
        player::reopen player::destroy
    }
    video rtcmv {
        set-log-level enumerate-cameras
        sender::new sender::attach sender::start sender::reopen
        sender::set-enabled sender::set-bitrate sender::request-keyframe
        sender::preview-stream sender::detach sender::destroy
        receiver::new receiver::attach receiver::start receiver::stream
        receiver::detach receiver::destroy
        stream::sweep
    }
}

proc st_refusal {name} {
    return "$name is not available in this build; install the real extension to enable it"
}

foreach {ns name cmds} $::st_stubs {
    testConstraint stubs$ns [expr {![catch {package require tackymedia::datachannel::$ns} v]
        && $v eq "0.0"}]
}

foreach {ns name cmds} $::st_stubs {
    set q ::tacky::media::datachannel::$ns

    test tackymedia-stubs-$ns-every-command-refuses \
        "every command the $ns stub defines refuses with the extension's message, whatever it is given" \
        -constraints stubs$ns -body {
            set bad {}
            foreach cmd $cmds {
                foreach argv {{} {1 2 -flag value}} {
                    set rc [catch {${q}::$cmd {*}$argv} msg]
                    if {$rc != 1 || $msg ne [st_refusal $name]} {
                        lappend bad [list $cmd $argv $rc $msg]
                    }
                }
            }
            list [llength $cmds] $bad
        } -result [list [llength $cmds] {}]

    test tackymedia-stubs-$ns-ensemble-refuses \
        "the $ns ensemble has no subcommand of its own and refuses any it is asked for" \
        -constraints stubs$ns -body {
            list [namespace ensemble configure $q -subcommands] \
                [catch {$q pc::new x} m1] $m1 [catch {$q anything at all} m2] $m2 \
                [catch {${q}::unknown} m3] $m3
        } -result [list {} 1 [st_refusal $name] 1 [st_refusal $name] 1 [st_refusal $name]]

    test tackymedia-stubs-$ns-says-it-is-a-stub \
        "the $ns stub marks its namespace stub 1 and is version 0.0, and the another-rtc backend counts it absent" \
        -constraints stubs$ns -body {
            package require tackymedia::another_rtc
            list [set ${q}::stub] [package present tackymedia::datachannel::$ns] \
                [::tacky::media::another_rtc::Have $ns]
        } -result {1 0.0 0}

    test tackymedia-stubs-$ns-mock-put-over-and-taken-off-leaves-the-stub \
        "tests/taco/mock_rtc.tcl put over the $ns stub and taken off again gives the stub back, refusing and marked" \
        -constraints stubs$ns -body {
            # One command of each the mock stands in for.
            set cmd ${q}::[dict get {rtc pc::close audio capturer::destroy video stream::sweep} $ns]
            mockrtc::install
            set during [list [set ${q}::stub] [catch {$cmd 1}] [lindex [mockrtc::log] end]]
            mockrtc::uninstall
            list $during [set ${q}::stub] [catch {$cmd 1} m] $m
        } -result [list [list 0 0 [list ${q}::[dict get {rtc pc::close audio capturer::destroy video stream::sweep} $ns] 1]] 1 1 [st_refusal $name]]
}

test tackymedia-stubs-capabilities-claim-nothing \
    {over all three stubs the another-rtc backend offers no device, track or call, and says it is not compiled in} \
    -constraints {stubsrtc stubsaudio stubsvideo} -body {
        package require tackymedia::another_rtc
        set c [::tacky::media::another_rtc::Capabilities]
        list [::tacky::media::another_rtc::Compiled] \
            [lmap k {audioDevices audioVolume cameras videoDevice videoChannel dataChannel audioCalls videoCalls} {
                dict get $c $k
            }]
    } -result {0 {0 0 0 0 0 0 0 0}}
