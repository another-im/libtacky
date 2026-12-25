# The OMEMO verification a QR device link carries (omemolink.tcl) against a
# real server: device A (a store on disk, so it outlives its process as a
# phone does) shows a link with account link_device, device B (another
# store) signs in with it by add_from_uri and verifies A, whose key its
# server serves as the link said, then publishes its claim on the
# account's private PEP node; A, back up, reads the claim, checks its MAC
# against the secret it kept and verifies B. The rig's account `test`
# carries the OMEMO devices other suites left on its lists; they are left
# alone.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::omemo_link_int {

    variable HOST "example.local"
    variable TEST "test@example.local"
    variable TIMEOUT 30000

    proc device {dir} {
        server_tacky -transient 0 -config-dir $dir \
            -data-dir [file join $dir data] -cache-dir [file join $dir cache]
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    # Poll $script until it answers something other than $old.
    proc until {script {old ""} {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            set v [uplevel 1 $script]
            if {$v ne $old} { return $v }
            after 200 [list set [namespace current]::tick 1]
            vwait [namespace current]::tick
        }
        error "never changed from \"$old\": $script"
    }

    # Our own device $dev as trust_list has it: {trust verified}.
    proc row {dev} {
        variable TEST
        foreach r [wait_call tacky omemo trust_list -acc $TEST -jid $TEST] {
            if {[dict get $r device] == $dev} {
                return [list [dict get $r trust] [dict get $r verified]]
            }
        }
        return ""
    }

    # Not on MongooseIM: the link carries a FAST token, and the rig runs
    # without FAST (with_mongooseim.sh: no responder proof). Not on
    # Openfire: it has no SASL2 and no FAST (XEP-0388, XEP-0484), so
    # link_device answers "the server offers no FAST token for
    # HT-SHA-256-NONE" 1.5 s after the link session is up.
    test omemo-link-int-both-devices-end-up-verified \
        {a device made from a QR link verifies the device that showed it, and that device, back online, verifies the new one, each told by omemo <LinkVerified>} \
        -constraints {withServer notMongoose notPlainOpenfire} \
        -setup {
            set ::test::omemo_link_int::A [file tempdir tacky-link-a]
            set ::test::omemo_link_int::B [file tempdir tacky-link-b]
        } -cleanup {
            ::test::omemo_link_int::cleanup
            catch {file delete -force $::test::omemo_link_int::A $::test::omemo_link_int::B}
        } -body {
            variable TEST
            variable HOST
            variable TIMEOUT
            variable A
            variable B
            # A: signed in with the password; its identity made and published.
            device $A
            tacky account add -acc $TEST -password testpass -domain $HOST -username test
            tacky account enable -acc $TEST
            wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
            set devA [until {wait_call tacky omemo device_id -acc $TEST} 0]
            after 2000 [list set [namespace current]::tick 1]; vwait [namespace current]::tick
            set link [wait_call tacky account link_device -acc $TEST -device-name "Link phone"]
            set fpA [wait_call tacky omemo own_fingerprint -acc $TEST]
            cleanup

            # B: nothing but the link.
            device $B
            set seen [expect_events [list [list omemo <LinkVerified> -acc $TEST -role scanned]]]
            set jid [wait_call tacky account add_from_uri -uri [dict get $link uri]]
            tacky account enable -acc $jid
            wait_expected $seen $TIMEOUT
            set devB [wait_call tacky omemo device_id -acc $TEST]
            set onB [row $devA]
            # The claim goes up after the verification; give it its answer.
            after 2000 [list set [namespace current]::tick 1]; vwait [namespace current]::tick
            cleanup

            # A again: the claim is read at the connect.
            device $A
            set seen [expect_events [list [list omemo <LinkVerified> -acc $TEST -role shown -device $devB]]]
            tacky account enable -acc $TEST
            wait_expected $seen $TIMEOUT
            list [expr {[dict get $link omemo_device] == $devA}] \
                [expr {[dict get $link omemo_fingerprint] eq $fpA}] \
                [string match "*;omemo=$devA;ofp=$fpA;osec=*" [dict get $link uri]] \
                $onB [row $devB]
        } -result {1 1 1 {trusted 1} {trusted 1}}
}

