# Backported from legacy-tacky/tests/tacky_integration/test_tacky_avatar.tcl
# on 2026-09-18 (a near-duplicate subset of test_avatar.tcl, kept in the same
# scope). The one change: `tacky_init` in setup became `server_tacky`, which
# makes the front end transient and hands it the test server's certificate
# (`-tls-ca $::env(SPOOF_SSL_CERT)`); without it no connection completes
# against the launcher's self-signed server. The avatar, roster and presence
# API this file drives is unchanged in this tree, so every test body is as it
# was.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require base64
package require sha1

namespace eval ::test::tacky_avatar {

    variable HOST "example.local"
    variable PORT $::test::server::PORT
    variable TIMEOUT 10000

    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    # 1x1 transparent PNG pixel (~68 bytes). publish is passthrough: the bytes
    # are stored and sent verbatim, so the on-wire hash is over these bytes.
    variable SAMPLE_PNG_B64 "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg=="
    variable SAMPLE_PNG_RAW [::base64::decode $SAMPLE_PNG_B64]
    variable SAMPLE_PNG_HASH [::sha1::sha1 -hex $SAMPLE_PNG_RAW]

    # Helper: awaitEvent
    #
    # Registers a tacky listener with filters, runs a script, waits for the
    # event via wait_var. Returns the event args list.
    #
    # Usage:
    #   awaitEvent module <Event> ?-field value ...? script

    proc awaitEvent {args} {
        variable TIMEOUT
        # Last arg is the script to run
        set script [lindex $args end]
        # Everything before the script is: module event ?filters...?
        set listenerArgs [lrange $args 0 end-1]

        set var [namespace current]::_await_[incr [namespace current]::_awaitCounter]
        set $var ""

        set tag [tacky listen {*}$listenerArgs [list apply {{var argsL} {
            set $var $argsL
        }} $var]]

        uplevel 1 $script

        try {
            wait_var $var $TIMEOUT
        } on error {msg} {
            tacky unlisten $tag
            error "awaitEvent timeout waiting for [lrange $listenerArgs 0 1]: $msg"
        }

        tacky unlisten $tag
        return [set $var]
    }

    variable _awaitCounter 0

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET

        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet

        # Armed before the accounts connect. From the second test on the
        # subscription already exists on the server, and the contact's
        # presence then comes with the initial probe, ahead of the
        # subscribe/approve below; ejabberd sends nothing for the redundant
        # approve, so a wait armed after it would never be met.
        set seen [expect_events {
            {presence <Changed> -acc romeo@example.local -jid juliet@example.local}
            {presence <Changed> -acc juliet@example.local -jid romeo@example.local}
        }]
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
        }
        server_befriend $ROMEO $JULIET
        wait_expected $seen
        tacky avatar visible -acc $JULIET -jid $ROMEO
    }

    proc cleanup {} {
        variable ROMEO
        variable TIMEOUT

        # Disable avatar to leave server state clean
        catch {
            set var [namespace current]::_disableDone
            set $var 0
            tacky avatar disable -acc $ROMEO -command [list apply {{var result} {
                set $var 1
            }} $var]
            wait_var $var $TIMEOUT
        }

        catch {tacky destroy}
    }

    set common {
        -constraints withServer
        -setup { ::test::tacky_avatar::setup }
        -cleanup { ::test::tacky_avatar::cleanup }
    }

    test tacky-avatar-publish "Romeo publishes avatar, Juliet receives Update with correct hash" {*}$common -body {
        variable SAMPLE_PNG_RAW
        variable SAMPLE_PNG_HASH
        variable ROMEO
        variable JULIET

        # Publish and wait for Juliet's <Update> notification
        set eventArgs [awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
                -command [list apply {{var result} {
                    set $var 1
                }} $pubVar]
            wait_var $pubVar 5000
        }]

        set hash [dict get $eventArgs -hash]
        expr {$hash eq $SAMPLE_PNG_HASH}
    } -result 1

    test tacky-avatar-fetch "Juliet retrieves raw image data matching what Romeo published" {*}$common -body {
        variable SAMPLE_PNG_RAW
        variable ROMEO
        variable JULIET

        # Publish and wait for notification
        awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
                -command [list apply {{var result} {
                    set $var 1
                }} $pubVar]
            wait_var $pubVar 5000
        }

        # Fetch the avatar data through tacky API
        set data [tacky avatar data -acc $JULIET -hash [::sha1::sha1 -hex $SAMPLE_PNG_RAW]]
        expr {$data eq $SAMPLE_PNG_RAW}
    } -result 1

    test tacky-avatar-metadata "Juliet has correct metadata for Romeo after publish" {*}$common -body {
        variable SAMPLE_PNG_RAW
        variable SAMPLE_PNG_HASH
        variable ROMEO
        variable JULIET

        # Publish and wait for notification
        awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
                -width 128 -height 128 \
                -command [list apply {{var result} {
                    set $var 1
                }} $pubVar]
            wait_var $pubVar 5000
        }

        # Passthrough advertises the caller-supplied type/width/height in <info>.
        # The <Update> may be another one than this publish's (the last item
        # a server sends juliet on romeo's presence, an earlier case's empty
        # metadata, came in after the listen on Openfire under load), or name
        # this hash without the dimensions yet (the same image's earlier
        # publication, on a loaded MongooseIM rig), so the metadata is read
        # once it names this hash and this item's width, a few seconds at
        # most.
        set deadline [expr {[clock milliseconds] + 5000}]
        while {([dict getdef [set meta [tacky avatar metadata -acc $JULIET -jid $ROMEO]] hash ""]
                ne $SAMPLE_PNG_HASH || [dict getdef $meta width 0] != 128)
                && [clock milliseconds] < $deadline} {
            after 100 [list set [namespace current]::_tick 1]
            vwait [namespace current]::_tick
        }
        list [expr {[dict getdef $meta hash ""] eq $SAMPLE_PNG_HASH}] \
            [dict get $meta type] \
            [expr {[dict get $meta bytes] > 0}] \
            [dict get $meta width] [dict get $meta height]
    } -result {1 image/png 1 128 128}

    test tacky-avatar-disable "Romeo disables avatar, Juliet receives Update with empty hash" {*}$common -body {
        variable SAMPLE_PNG_RAW
        variable ROMEO
        variable JULIET

        # First publish so there's something to disable
        awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
                -command [list apply {{var result} {
                    set $var 1
                }} $pubVar]
            wait_var $pubVar 5000
        }

        # Now disable and wait for the empty-hash removal notification
        set eventArgs [awaitEvent avatar <Update> -acc $JULIET -hash "" {
            set disVar [namespace current]::_disDone
            set $disVar 0
            tacky avatar disable -acc $ROMEO -command [list apply {{var result} {
                set $var 1
            }} $disVar]
            wait_var $disVar 5000
        }]

        dict get $eventArgs -hash
    } -result {}

    test tacky-avatar-metadata-cleared "Juliet has empty metadata after Romeo disables avatar" {*}$common -body {
        variable SAMPLE_PNG_RAW
        variable ROMEO
        variable JULIET

        # Publish first
        awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO {
            set pubVar [namespace current]::_pubDone
            set $pubVar 0
            tacky avatar publish -acc $ROMEO -data $SAMPLE_PNG_RAW -type image/png \
                -command [list apply {{var result} {
                    set $var 1
                }} $pubVar]
            wait_var $pubVar 5000
        }

        # Disable and wait for the empty-hash removal notification -- Romeo's:
        # an empty-hash <Update> for any other contact (a late PEP metadata
        # item of an account another suite left on the rig) satisfied the
        # wait before Romeo's removal had arrived, once in a whole-suite
        # ejabberd run on 2026-10-05, and the metadata read below still saw
        # his old hash.
        awaitEvent avatar <Update> -acc $JULIET -jid $ROMEO -hash "" {
            set disVar [namespace current]::_disDone
            set $disVar 0
            tacky avatar disable -acc $ROMEO -command [list apply {{var result} {
                set $var 1
            }} $disVar]
            wait_var $disVar 5000
        }

        # Metadata should now be empty
        tacky avatar metadata -acc $JULIET -jid $ROMEO
    } -result {}
}
