# The profile style (https://ns.another.im/profile-style/0, profilestyle.tcl)
# against a real server: one account publishes a wallpaper and an accent,
# its contact hears them by +notify and fetches the wallpaper while shown;
# going private takes them from the contact (and the node from his reach),
# going public again gives them back. The wallpaper is near the 128 KiB
# cap, so the server's stanza limit is met too.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require sha1

namespace eval ::test::pstyle {

    variable HOST "example.local"
    variable TIMEOUT 15000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    # A JPEG-headed wallpaper just under the publish cap. The bytes are not
    # decoded anywhere.
    variable BIG "\xff\xd8\xff\xe0[string repeat \x00\x11\x22\x33\x44\x55\x66\x77 16380]"
    variable BIG_HASH [::sha1::sha1 -hex $BIG]
    # A small one, for the cases about where the bytes go: the rig's c2s
    # shaper (16 KiB/s) makes every large write seconds long.
    variable SMALL "\xff\xd8\xff\xe0small[string repeat \x01\x02 200]"

    variable _n 0

    proc call {script} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::_n]
        set $var ""
        set ::test::pstyle::cb [list \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list err $m] }} $var]]
        uplevel 1 $script
        wait_var $var $TIMEOUT
        lassign [set $var] how what
        if {$how eq "err"} { error "call failed: $what" }
        return $what
    }

    proc until {script} {
        variable TIMEOUT
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} { error "timed out waiting for $script" }
            after 100 [list set [namespace current]::_tick 1]
            vwait [namespace current]::_tick
        }
    }

    proc seen {} {
        tacky profilestyle get -acc $::test::pstyle::JULIET -jid $::test::pstyle::ROMEO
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

    # As test_cover's warm-up: until Juliet hears one of Romeo's styles by
    # +notify (her presence again between tries, for ejabberd), then the
    # style taken away again.
    proc warm_up {} {
        variable ROMEO
        variable JULIET
        variable TIMEOUT
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while 1 {
            call { tacky profilestyle publish -acc $::test::pstyle::ROMEO -accent #abcdef \
                {*}$::test::pstyle::cb }
            set wait [expr {[clock milliseconds] + 2000}]
            while {[dict getdef [seen] accent ""] ne "#abcdef" && [clock milliseconds] < $wait} {
                after 100 [list set [namespace current]::_tick 1]
                vwait [namespace current]::_tick
            }
            if {[dict getdef [seen] accent ""] eq "#abcdef"} break
            if {[clock milliseconds] > $end} { error "warm-up: Juliet never heard of Romeo's style" }
            tacky presence set -acc $JULIET -show away
            tacky presence set -acc $JULIET -show available
        }
        call { tacky profilestyle clear -acc $::test::pstyle::ROMEO {*}$::test::pstyle::cb }
        until {[::test::pstyle::seen] eq ""}
    }

    proc cleanup {} {
        catch { call { tacky profilestyle publish -acc $::test::pstyle::ROMEO -access public \
            {*}$::test::pstyle::cb } }
        catch { call { tacky profilestyle clear -acc $::test::pstyle::ROMEO {*}$::test::pstyle::cb } }
        catch {tacky destroy}
    }

    set common {
        -constraints withServer
        -setup { ::test::pstyle::setup }
        -cleanup { ::test::pstyle::cleanup }
    }

    test profilestyle-a-contact-shown-gets-the-wallpaper \
        {Romeo publishes an accent and a wallpaper near the 128 KiB cap; Juliet, showing him, holds the same accent and bytes} \
        {*}$common -body {
            variable ROMEO; variable JULIET; variable BIG; variable BIG_HASH
            tacky profilestyle visible -acc $JULIET -jid $ROMEO
            call { tacky profilestyle publish -acc $ROMEO -accent #c9a0dc -wallpaper $BIG \
                -type image/jpeg -width 1080 -height 1920 {*}$::test::pstyle::cb }
            until {[tacky profilestyle wallpaper -acc $::test::pstyle::JULIET \
                -hash $::test::pstyle::BIG_HASH] ne ""}
            set st [seen]
            list [dict get $st accent] [expr {[dict get $st wallpaper hash] eq $BIG_HASH}] \
                [dict get $st wallpaper width] \
                [expr {[tacky profilestyle wallpaper -acc $JULIET -hash $BIG_HASH] eq $BIG}] \
                [dict get [tacky profilestyle get -acc $ROMEO -jid $ROMEO] access]
        } -result [list #c9a0dc 1 1080 1 public]

    test profilestyle-private-is-taken-from-the-contact \
        {Romeo goes private: Juliet drops his style and cannot read the node (a refresh finds none); Romeo's own copy says private; public again reaches her} \
        {*}$common -body {
            variable ROMEO; variable JULIET
            tacky profilestyle visible -acc $JULIET -jid $ROMEO
            call { tacky profilestyle publish -acc $ROMEO -accent #112233 {*}$::test::pstyle::cb }
            until {[dict getdef [::test::pstyle::seen] accent ""] eq "#112233"}
            call { tacky profilestyle publish -acc $ROMEO -access private -accent #445566 \
                {*}$::test::pstyle::cb }
            until {[::test::pstyle::seen] eq ""}
            call { tacky profilestyle refresh -acc $JULIET -jid $ROMEO {*}$::test::pstyle::cb }
            set hidden [seen]
            set own [tacky profilestyle get -acc $ROMEO -jid $ROMEO]
            call { tacky profilestyle publish -acc $ROMEO -access public {*}$::test::pstyle::cb }
            call { tacky profilestyle refresh -acc $JULIET -jid $ROMEO {*}$::test::pstyle::cb }
            list $hidden [dict get $own access] [dict get $own accent] [dict getdef [seen] accent ""]
        } -result {{} private #445566 #445566}

    # Romeo's wire from now on: the console ring emptied and kept.
    proc ring {} {
        set c [tacky client $::test::pstyle::ROMEO]
        $c conn console_backlog 0
        $c conn console_backlog 4000
    }

    # What Romeo wrote since `ring`, each stanza's XML.
    proc written {} {
        set c [tacky client $::test::pstyle::ROMEO]
        set out {}
        foreach e [$c conn console 1] {
            if {[string match out* [dict get $e dir]]} { lappend out [dict get $e xml] }
        }
        $c conn console 0
        return $out
    }

    # {publish|configure|delete node} for each write naming a profile-style
    # node, and every access_model value written anywhere.
    proc profile_wire {xmls} {
        set ops {}
        set models {}
        foreach xml $xmls {
            foreach {- v} [regexp -all -inline {var=['"]pubsub#access_model['"][^>]*>\s*<value>([^<]*)</value>} $xml] {
                lappend models $v
            }
            foreach op {publish configure delete} {
                foreach {- node} [regexp -all -inline "<$op\\s+node=\['\"\](\[^'\"\]+)\['\"\]" $xml] {
                    if {[string match https://ns.another.im/profile-style/0* $node]} { lappend ops [list $op $node] }
                }
            }
        }
        list $ops $models
    }

    test profilestyle-withdraw-over-a-whitelist-node \
        {a private style (whitelist nodes) withdrawn: no publish, no configure, no access model on the wire, the two owner deletes alone; afterwards neither node can be read, by Romeo or Juliet} \
        {*}$common -body {
            variable ROMEO; variable JULIET; variable SMALL
            call { tacky profilestyle publish -acc $ROMEO -access private -accent #445566 \
                -wallpaper $SMALL -type image/jpeg {*}$::test::pstyle::cb }
            set before [dict get [tacky profilestyle get -acc $ROMEO -jid $ROMEO] access]
            ring
            call { tacky profilestyle withdraw -acc $ROMEO {*}$::test::pstyle::cb }
            set wire [profile_wire [written]]
            set gone {}
            foreach who [list $ROMEO $JULIET] {
                foreach node {https://ns.another.im/profile-style/0 https://ns.another.im/profile-style/0#wallpaper} {
                    lappend gone [expr {[wait_call_error tacky pubsub items -acc $who -jid $ROMEO -node $node] ne ""}]
                }
            }
            list $before $wire $gone [tacky profilestyle get -acc $ROMEO -jid $ROMEO]
        } -result [list private [list [list [list delete https://ns.another.im/profile-style/0#wallpaper] \
            [list delete https://ns.another.im/profile-style/0]] {}] {1 1 1 1} {}]

    test profilestyle-a-wallpaper-taken-away-leaves-the-data-node \
        {Romeo publishes a wallpaper at open (Juliet reads its data node), then a plain background without it: the style, then an owner delete of the data node; Juliet's read of the data node is refused afterwards} \
        {*}$common -body {
            variable ROMEO; variable JULIET; variable SMALL
            call { tacky profilestyle publish -acc $ROMEO -accent #c9a0dc -background image \
                -wallpaper $SMALL -type image/jpeg {*}$::test::pstyle::cb }
            set node https://ns.another.im/profile-style/0#wallpaper
            set had [expr {[llength [wait_call tacky pubsub items -acc $JULIET -jid $ROMEO -node $node]] > 0}]
            ring
            call { tacky profilestyle publish -acc $ROMEO -background plain -wallpaper "" \
                {*}$::test::pstyle::cb }
            set wire [lindex [profile_wire [written]] 0]
            set err [wait_call_error tacky pubsub items -acc $JULIET -jid $ROMEO -node $node]
            list $had $wire [expr {$err ne ""}] [dict get [tacky profilestyle get -acc $ROMEO -jid $ROMEO] background]
        } -result [list 1 [list [list publish https://ns.another.im/profile-style/0] \
            [list delete https://ns.another.im/profile-style/0#wallpaper]] 1 plain]
}

cleanupTests
