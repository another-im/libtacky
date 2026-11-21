# A chat's style (chats set_style, since 1.3.0) travels between two devices
# of one account through a real server's private PEP node
# https://ns.another.im/chatstyle/0 (docs/protocol/chatstyle-0.md), sealed and read
# only when signed by a device of ours the user verified. Device B comes up
# first so its seal key is there; device A verifies B and sets a chat's
# style and the account's default; B, back up, verifies A and has both,
# then clears the chat's style; A, back up, has only the default. One
# device online at a time, as test_chat_unread.tcl runs them.
#
# The picture: with a personal storage service (https://ns.another.im/storage/0) on
# the server, A's picture goes up encrypted and B fetches and decrypts it;
# without one (the rigs today), A's call fails "no personal storage" and
# the rest of the style still reaches B, and the picture case is skipped
# (constraint personalStorageService). Accounts of its own (stylea;
# tests/servers/_lib.sh).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::chatstyle_int {

    variable HOST "example.local"
    variable TIMEOUT 30000
    variable ACC stylea@example.local
    variable PNG [binary decode base64 iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR42mM4ISf3Hx9mGBkKAFNGgMEu7XQKAAAAAElFTkSuQmCC]

    proc device {dir} {
        server_tacky -transient 0 -config-dir $dir \
            -data-dir [file join $dir data] -cache-dir [file join $dir cache]
        set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    proc pause {ms} {
        after $ms [list set [namespace current]::tick 1]
        vwait [namespace current]::tick
    }

    proc until {script {old ""} {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            set v [uplevel 1 $script]
            if {$v ne $old} { return $v }
            pause 200
        }
        error "never changed from \"$old\": $script"
    }

    proc up {dir {add 1}} {
        variable HOST
        variable TIMEOUT
        variable ACC
        device $dir
        if {$add} {
            tacky account add -acc $ACC -password styleapass -domain $HOST -username stylea
        }
        tacky account enable -acc $ACC
        wait_events [list [list conn <State> -acc $ACC -state connected]] $TIMEOUT
        set dev [until {wait_call tacky omemo device_id -acc $ACC} 0]
        pause 2000
        return $dev
    }

    proc keyIn {dev} {
        variable ACC
        foreach r [wait_call tacky omemo trust_list -acc $ACC -jid $ACC] {
            if {[dict get $r device] == $dev && [dict get $r fingerprint] ne ""} { return 1 }
        }
        return 0
    }

    proc trust {dev} {
        variable ACC
        until {keyIn $dev} 0
        wait_call tacky omemo trust -acc $ACC -jid $ACC -device $dev -state trusted
    }

    proc styles {} {
        variable ACC
        wait_call tacky chats styles -acc $ACC
    }

    # Whether the server has a personal storage service (file DiscoverService).
    proc hasStorage {} {
        variable ACC
        set c [tacky client $ACC]
        set ::test::chatstyle_int::svc ""
        $c file DiscoverService [list apply {{s} { set ::test::chatstyle_int::svc done }}]
        if {$::test::chatstyle_int::svc eq ""} { vwait ::test::chatstyle_int::svc }
        expr {[dict get [$c file services] storage] ne ""}
    }

    test chatstyle-int-styles-travel \
        {a chat's style and the account's default set on device A are on device B; B clearing the chat's style clears it on A; without a personal storage A's picture fails in words and the rest still travels} \
        -constraints withServer \
        -setup {
            set ::test::chatstyle_int::A [file tempdir tacky-style-a]
            set ::test::chatstyle_int::B [file tempdir tacky-style-b]
        } -cleanup {
            ::test::chatstyle_int::cleanup
            catch {file delete -force $::test::chatstyle_int::A $::test::chatstyle_int::B}
        } -body {
            variable A
            variable B
            variable ACC
            variable PNG
            set chat council@conference.example.local?join
            set devB [up $B]
            cleanup

            set devA [up $A]
            trust $devB
            set storage [hasStorage]
            testConstraint personalStorageService $storage
            if {!$storage} {
                set pic [file join $A wall.png]
                set f [open $pic wb]; puts -nonewline $f $PNG; close $f
                set picErr [wait_call_error tacky chats set_style -acc $ACC -jid romeo@example.local -image $pic -accent #102030]
            } else {
                wait_call tacky chats set_style -acc $ACC -jid romeo@example.local -accent #102030
                set picErr "no personal storage"
            }
            wait_call tacky chats set_style -acc $ACC -jid $chat -wallpaper plain -accent #C9A0DC -dim 0.25
            wait_call tacky chats set_style -acc $ACC -wallpaper pattern
            set onA [styles]
            pause 2000
            cleanup

            up $B 0
            trust $devA
            set onB [until {expr {[llength [styles]] == 3 ? [styles] : ""}}]
            wait_call tacky chats clear_style -acc $ACC -jid $chat
            pause 2000
            cleanup

            up $A 0
            set afterA [until {expr {[llength [styles]] == 2 ? [styles] : ""}}]
            list $picErr [expr {$onA eq $onB}] $onB $afterA
        } -result {{no personal storage} 1 {{jid {} wallpaper pattern} {jid council@conference.example.local?join wallpaper plain accent #c9a0dc dim 0.25} {jid romeo@example.local accent #102030}} {{jid {} wallpaper pattern} {jid romeo@example.local accent #102030}}}

    test chatstyle-int-picture-travels \
        {with a personal storage service, a picture set on device A goes up encrypted and device B fetches, checks and decrypts it} \
        -constraints {withServer personalStorageService} \
        -setup {
            set ::test::chatstyle_int::A [file tempdir tacky-style-a]
            set ::test::chatstyle_int::B [file tempdir tacky-style-b]
        } -cleanup {
            ::test::chatstyle_int::cleanup
            catch {file delete -force $::test::chatstyle_int::A $::test::chatstyle_int::B}
        } -body {
            variable A
            variable B
            variable ACC
            variable PNG
            set devB [up $B]
            cleanup

            set devA [up $A]
            trust $devB
            set pic [file join $A wall.png]
            set f [open $pic wb]; puts -nonewline $f $PNG; close $f
            set got [wait_call tacky chats set_style -acc $ACC -jid juliet@example.local -image $pic]
            set url [dict get $got image url]
            pause 2000
            cleanup

            up $B 0
            trust $devA
            set img [until {
                set s [wait_call tacky chats style -acc $ACC -jid juliet@example.local]
                expr {[dict exists $s image path] ? [dict get $s image] : ""}
            }]
            list [dict get $got wallpaper] [string match aesgcm://* $url] [expr {[dict get $img url] eq $url}] \
                [expr {[wait_call tacky file read -acc $ACC -url $url] eq $PNG}]
        } -result {image 1 1 1}
}

cleanupTests
