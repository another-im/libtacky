# The other side of integration/test_calls_crossversion.tcl: a call peer
# run by ANOTHER libtacky checkout (tests/servers/crossversion.sh mounts this
# file into that checkout's image as one of its integration suites, so it
# runs on that release's library and helpers). Juliet signs in and obeys
# romeo's chat lines:
#   cx:call 0|1   -- call romeo (voice | video)
#   cx:dump       -- print her stream as her console holds it (the MAM
#                    pages left out) into the peer's log
#   cx:stats SID  -- tell the call's media counters back as
#                    "cx:st SID <packets_received> <audio_level_received>
#                    <packets_sent> <connection>" (-1 where there is none)
#   cx:quit       -- end this suite (as does romeo's presence with the
#                    status cx:quit, which no OMEMO session can hold up)
# Every call that rings at her is accepted after 1.5 s (romeo sees
# <Ringing> first).
# and tells each of her call events to romeo as a chat line
#   cx:ev <Event> <sid> <args...>
# so the suite can assert on both sides. It approves romeo's subscription
# and asks for his. It runs until cx:quit or 600 s. Only what libtacky 1.2.x
# already has is used here, but cx:stats (calls stats, since 1.3.0-rc8: an
# older peer answers -2, the call unknown to it).
# Her microphone is a 1000 Hz tone (webrtc's null audio module, read when the
# engine starts), so what romeo hears of her has a level to measure; his is
# 440 Hz (test_calls_crossversion.tcl).
set ::env(TACKY_MEDIA_WEBRTC_TONE_AUDIO) 1000
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::testwait

namespace eval ::cxpeer {
    variable ROMEO  romeo@example.local
    variable JULIET juliet@example.local
    variable done 0

    proc tell {text} {
        variable ROMEO
        variable JULIET
        catch {[tacky client $JULIET] message send -chat $ROMEO -body $text}
    }
    proc onEvent {name ev} {
        variable JULIET
        tell "cx:ev $name [dict getdef $ev -sid {}] [string map {\n { }} [dict remove $ev -sid -acc]]"
        if {$name eq "<Incoming>"} {
            set sid [dict get $ev -sid]
            after 1500 [list catch [list tacky calls accept -acc $JULIET -sid $sid]]
        }
    }
    proc onSubscribe {ev} {
        variable ROMEO
        variable JULIET
        if {[dict getdef $ev -type ""] ne "subscribe"} return
        catch {tacky roster approve -acc $JULIET -jid $ROMEO}
        if {[tacky roster subscription -acc $JULIET -jid $ROMEO] ni {to both}} {
            catch {tacky roster subscribe -acc $JULIET -jid $ROMEO}
        }
    }
    proc onMessage {ev} {
        variable done
        variable ROMEO
        variable JULIET
        set body [::test::helpers::msgText [dict getdef $ev -message {}]]
        if {![string match cx:* $body]} return
        switch -glob -- $body {
            "cx:call *" {
                if {[catch {tacky calls start -acc $JULIET -to $ROMEO -video [lindex $body 1]} err]} {
                    tell "cx:ev <StartError> - $err"
                }
            }
            cx:dump {
                # The stream as juliet's side wrote and read it, for the
                # run's log.
                if {![catch {[tacky client $JULIET] conn console 1} lines]} {
                    foreach e $lines {
                        if {[string match "*urn:xmpp:mam:2*" [dict get $e xml]]} continue
                        puts "CXPEERWIRE [dict get $e ts] [dict get $e dir] [string range [dict get $e xml] 0 400]"
                    }
                }
            }
            "cx:stats *" {
                set sid [lindex $body 1]
                if {[catch {tacky calls stats -acc $JULIET -sid $sid} st]} {
                    tell "cx:st $sid -2 -1 -1 gone"
                } else {
                    tell "cx:st $sid [dict getdef $st packets_received -1]\
                        [dict getdef $st audio_level_received -1]\
                        [dict getdef $st packets_sent -1] [dict getdef $st connection -]"
                }
            }
            cx:quit { set done 1 }
        }
    }
}

test cx-peer {a call peer on another release} -constraints {withServer} -body {
    server_tacky
    set J $::cxpeer::JULIET
    tacky account add -acc $J -password julietpass -domain example.local -username juliet
    tacky account enable -acc $J
    wait_events [list [list conn <State> -acc $J -state connected]]
    tacky setting set -key calls_from_strangers -value 1
    foreach e {<Incoming> <Outgoing> <Ringing> <Active> <Ended> <Failed> <Warning> <ScreenShare> <VideoTrack> <Renegotiated>} {
        tacky listen -tag cx calls $e -acc $J [list ::cxpeer::onEvent $e]
    }
    tacky listen -tag cx message <New> -acc $J ::cxpeer::onMessage
    tacky listen -tag cx roster <Subscribe> -acc $J ::cxpeer::onSubscribe
    catch {[tacky client $J] conn console_backlog 20000}
    puts "CXPEER ready"
    set deadline [expr {[clock seconds] + 600}]
    while {!$::cxpeer::done && [clock seconds] < $deadline} {
        if {![catch {tacky presence get -acc $J -jid $::cxpeer::ROMEO} p]
                && [dict getdef $p status ""] eq "cx:quit"} break
        after 100 {set ::cxpeer::tick 1}
        vwait ::cxpeer::tick
    }
    server_tacky_destroy
    set _ 1
} -result 1
cleanupTests
