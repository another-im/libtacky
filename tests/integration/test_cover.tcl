# The profile cover (https://ns.another.im/cover/0, cover.tcl) against a real
# server: one account publishes, its contact hears the metadata by +notify,
# fetches the image while it is shown and not before, and hears its removal.
# The image is near the 72 KiB cap, so the server's stanza limit is met too.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require sha1

namespace eval ::test::cover {

    variable HOST "example.local"
    variable TIMEOUT 15000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    # A JPEG-headed image just under the publish cap: what a host sends for
    # a 1080x360 cover. The bytes are not decoded anywhere.
    variable BIG "\xff\xd8\xff\xe0[string repeat \x00\x11\x22\x33\x44\x55\x66\x77 9000]"
    variable BIG_HASH [::sha1::sha1 -hex $BIG]
    variable SMALL "RIFF\x00\x00\x00\x00WEBPVP8 small cover"
    variable SMALL_HASH [::sha1::sha1 -hex $SMALL]

    variable _n 0

    # Run $script, which calls a method with the -command/-onerror pair in
    # $::test::cover::cb, and wait for its answer: the reply, or an error.
    proc call {script} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::_n]
        set $var ""
        set ::test::cover::cb [list \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list err $m] }} $var]]
        uplevel 1 $script
        wait_var $var $TIMEOUT
        lassign [set $var] how what
        if {$how eq "err"} { error "call failed: $what" }
        return $what
    }

    # Wait for a cover <Update> of $jid on $acc whose hash is $hash while
    # $script runs.
    proc await_update {acc jid hash script} {
        variable TIMEOUT
        set var [namespace current]::_ev[incr [namespace current]::_n]
        set $var ""
        set tag [tacky listen cover <Update> -acc $acc -jid $jid [list apply {{var hash ev} {
            if {[dict get $ev -hash] eq $hash} { set $var 1 }
        }} $var $hash]]
        try {
            uplevel 1 $script
            wait_var $var $TIMEOUT
        } finally {
            tacky unlisten $tag
        }
    }

    # Poll until $script is true, or fail after TIMEOUT.
    proc until {script} {
        variable TIMEOUT
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} { error "timed out waiting for $script" }
            after 100 [list set [namespace current]::_tick 1]
            vwait [namespace current]::_tick
        }
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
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
        warm_up
    }

    # The server tells Juliet of Romeo's PEP items once it knows her
    # +notify from her caps. On ejabberd about every other run sent her no
    # notification of the session at all, however long it waited. So Romeo
    # publishes a small cover until Juliet hears of it (her presence sent
    # again between tries), then takes it away again, and every case
    # starts with the server ready.
    proc warm_up {} {
        variable ROMEO
        variable JULIET
        variable SMALL
        variable SMALL_HASH
        variable TIMEOUT
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while 1 {
            call { tacky cover publish -acc $::test::cover::ROMEO -data $::test::cover::SMALL \
                -type image/webp {*}$::test::cover::cb }
            set wait [expr {[clock milliseconds] + 2000}]
            while {[dict getdef [tacky cover metadata -acc $JULIET -jid $ROMEO] hash ""] ne $SMALL_HASH
                   && [clock milliseconds] < $wait} {
                after 100 [list set [namespace current]::_tick 1]
                vwait [namespace current]::_tick
            }
            if {[dict getdef [tacky cover metadata -acc $JULIET -jid $ROMEO] hash ""] eq $SMALL_HASH} break
            if {[clock milliseconds] > $end} { error "warm-up: Juliet never heard of Romeo's cover" }
            # Juliet's presence again, its caps with it: on ejabberd a
            # session that took her presence before her caps were known
            # sends her no notification until her next one.
            tacky presence set -acc $JULIET -show away
            tacky presence set -acc $JULIET -show available
        }
        call { tacky cover disable -acc $::test::cover::ROMEO {*}$::test::cover::cb }
        until {[tacky cover metadata -acc $::test::cover::JULIET -jid $::test::cover::ROMEO] eq ""}
    }

    proc cleanup {} {
        variable ROMEO
        catch { call { tacky cover disable -acc $::test::cover::ROMEO {*}$::test::cover::cb } }
        catch {tacky destroy}
    }

    set common {
        -constraints withServer
        -setup { ::test::cover::setup }
        -cleanup { ::test::cover::cleanup }
    }

    test cover-a-contact-shown-gets-the-published-cover \
        {Romeo publishes a cover near the 72 KiB cap; Juliet, showing him, hears <Update> with its hash and holds the same bytes, and Romeo's own metadata names it} \
        {*}$common -body {
            variable ROMEO; variable JULIET; variable BIG; variable BIG_HASH
            tacky cover visible -acc $JULIET -jid $ROMEO
            await_update $JULIET $ROMEO $BIG_HASH {
                call { tacky cover publish -acc $ROMEO -data $BIG -type image/jpeg \
                    -width 1080 -height 360 {*}$::test::cover::cb }
            }
            set own [tacky cover metadata -acc $ROMEO -jid $ROMEO]
            set seen [tacky cover metadata -acc $JULIET -jid $ROMEO]
            list [expr {[tacky cover data -acc $JULIET -hash $BIG_HASH] eq $BIG}] \
                [expr {[dict get $own hash] eq $BIG_HASH}] \
                [dict get $seen type] [dict get $seen width] [dict get $seen height] \
                [expr {[dict get $seen bytes] == [string length $BIG]}]
        } -result {1 1 image/jpeg 1080 360 1}

    test cover-a-contact-not-shown-fetches-only-when-shown \
        {Juliet not showing Romeo keeps his new cover's metadata without its bytes; marking him visible fetches them} \
        {*}$common -body {
            variable ROMEO; variable JULIET; variable SMALL; variable SMALL_HASH
            tacky cover invisible -acc $JULIET -jid $ROMEO
            call { tacky cover publish -acc $ROMEO -data $SMALL -type image/webp {*}$::test::cover::cb }
            until {[dict getdef [tacky cover metadata -acc $::test::cover::JULIET \
                -jid $::test::cover::ROMEO] hash ""] eq $::test::cover::SMALL_HASH}
            set before [tacky cover data -acc $JULIET -hash $SMALL_HASH]
            await_update $JULIET $ROMEO $SMALL_HASH {
                tacky cover visible -acc $JULIET -jid $ROMEO
            }
            list [expr {$before eq ""}] [expr {[tacky cover data -acc $JULIET -hash $SMALL_HASH] eq $SMALL}]
        } -result {1 1}

    test cover-removal-reaches-the-contact \
        {Romeo removes his cover; Juliet hears <Update> with an empty hash and keeps no metadata} \
        {*}$common -body {
            variable ROMEO; variable JULIET; variable SMALL; variable SMALL_HASH
            tacky cover visible -acc $JULIET -jid $ROMEO
            await_update $JULIET $ROMEO $SMALL_HASH {
                call { tacky cover publish -acc $ROMEO -data $SMALL -type image/webp {*}$::test::cover::cb }
            }
            await_update $JULIET $ROMEO "" {
                call { tacky cover disable -acc $ROMEO {*}$::test::cover::cb }
            }
            list [tacky cover metadata -acc $JULIET -jid $ROMEO] [tacky cover metadata -acc $ROMEO -jid $ROMEO]
        } -result {{} {}}

    test cover-refresh-reads-the-node-again \
        {a refresh reads Romeo's metadata node from the server and fills a cache that lost it} \
        {*}$common -body {
            variable ROMEO; variable JULIET; variable SMALL; variable SMALL_HASH
            tacky cover visible -acc $JULIET -jid $ROMEO
            await_update $JULIET $ROMEO $SMALL_HASH {
                call { tacky cover publish -acc $ROMEO -data $SMALL -type image/webp {*}$::test::cover::cb }
            }
            # Juliet's copy forgotten, as a cleared store would have it.
            set c [tacky client $JULIET]
            [$c store] commit [list [::tacky::core::storage::op_module_delete \
                [$c account_id] cover_meta $ROMEO]]
            set gone [tacky cover metadata -acc $JULIET -jid $ROMEO]
            call { tacky cover refresh -acc $JULIET -jid $ROMEO {*}$::test::cover::cb }
            list $gone [expr {[dict get [tacky cover metadata -acc $JULIET -jid $ROMEO] hash] eq $SMALL_HASH}]
        } -result {{} 1}
}

cleanupTests
