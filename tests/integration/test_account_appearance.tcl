# The account's appearance against a real server (lane AP; chatstyle-0.md
# §3, profile-style-0.md §1, §8): the accent and background live on the
# account's default chat style, sealed to its own OMEMO devices; the
# public profile style is published only when the user switches it on and
# withdrawn when it goes off; a chat's look is the viewer's own, sealed
# too. Every case asserts on the wire, from the client's console ring:
# nothing public unless switched on.
#
# Device A1 shares one process with the contact B; device A2 runs alone,
# one process at a time as test_chatstyle.tcl runs them. A2 comes up
# first (its seal key on the server), A1 verifies A2, A2 verifies A1; the
# cases then go in file order, each on the state the one before left.
# Accounts of its own (appa, appb; tests/servers/_lib.sh).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::appearance {

    variable HOST "example.local"
    variable TIMEOUT 30000
    variable A appa@example.local
    variable B appb@example.local
    variable NS_PSTYLE https://ns.another.im/profile-style/0
    variable NS_CSTYLE https://ns.another.im/chatstyle/0
    variable NS_PUBFLAG https://ns.another.im/style-publish/0
    # A JPEG-headed wallpaper; the bytes are not decoded anywhere.
    variable JPEG "\xff\xd8\xff\xe0appearance[string repeat \x10\x20\x30\x40 500]"
    variable Ready 0
    variable Told {}
    variable _n 0

    proc pause {ms} {
        after $ms [list set [namespace current]::tick 1]
        vwait [namespace current]::tick
    }

    proc until {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            pause 200
        }
        error "timed out waiting for $script"
    }

    proc device {dir} {
        server_tacky -transient 0 -config-dir $dir \
            -data-dir [file join $dir data] -cache-dir [file join $dir cache]
        set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
        set ::test::appearance::Told {}
        tacky listen chats <ChatStyles> {apply {{ev} {
            lappend ::test::appearance::Told [dict get $ev -styles]
        }}}
    }

    proc down {} { catch {tacky destroy} }

    # Device A1, with B beside it in the same process ($first: both added
    # and made friends). The wire rings on from the start.
    proc upA1 {{first 0}} {
        variable A1; variable A; variable B; variable HOST; variable TIMEOUT
        device $A1
        if {$first} {
            tacky account add -acc $A -password appapass -domain $HOST -username appa
            tacky account add -acc $B -password appbpass -domain $HOST -username appb
        }
        tacky account enable -acc $A
        tacky account enable -acc $B
        wait_events [list [list conn <State> -acc $A -state connected] \
            [list conn <State> -acc $B -state connected]] $TIMEOUT
        if {$first} { server_befriend $A $B }
        set dev [untilValue {wait_call tacky omemo device_id -acc $::test::appearance::A} 0]
        pause 2000
        return $dev
    }

    # Device A2, alone.
    proc upA2 {{first 0}} {
        variable A2; variable A; variable HOST; variable TIMEOUT
        device $A2
        if {$first} {
            tacky account add -acc $A -password appapass -domain $HOST -username appa
        }
        tacky account enable -acc $A
        wait_events [list [list conn <State> -acc $A -state connected]] $TIMEOUT
        set dev [untilValue {wait_call tacky omemo device_id -acc $::test::appearance::A} 0]
        pause 2000
        return $dev
    }

    proc untilValue {script old {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            set v [uplevel 1 $script]
            if {$v ne $old} { return $v }
            pause 200
        }
        error "never changed from \"$old\": $script"
    }

    proc keyIn {dev} {
        variable A
        foreach r [wait_call tacky omemo trust_list -acc $A -jid $A] {
            if {[dict get $r device] == $dev && [dict get $r fingerprint] ne ""} { return 1 }
        }
        return 0
    }

    proc trust {dev} {
        variable A
        until {[::test::appearance::keyIn $dev]}
        wait_call tacky omemo trust -acc $A -jid $A -device $dev -state trusted
    }

    # The two devices of A, each verifying the other, once for the suite.
    proc prepare {} {
        variable Ready
        if {$Ready} return
        variable A1 [file tempdir tacky-appearance-a1]
        variable A2 [file tempdir tacky-appearance-a2]
        variable DevA2 [upA2 1]
        down
        variable DevA1 [upA1 1]
        trust $DevA2
        down
        upA2
        trust $DevA1
        pause 2000
        down
        set Ready 1
    }

    # The wire ring of $acc emptied and kept from now on.
    proc ring {acc} {
        set c [tacky client $acc]
        $c conn console_backlog 0
        $c conn console_backlog 4000
    }

    # What $acc's ring holds, {dir xml} each, dir in or out.
    proc wire {acc {dir ""}} {
        set out {}
        foreach e [[tacky client $acc] conn console 1] {
            set d [expr {[string match out* [dict get $e dir]] ? "out" : "in"}]
            if {$dir ne "" && $d ne $dir} continue
            lappend out $d [dict get $e xml]
        }
        [tacky client $acc] conn console 0
        return $out
    }

    # The elements of $pairs (wire's) naming $pattern, on stderr for the
    # log (the wire format the spec shows, as a real server got it).
    proc show {what pairs pattern} {
        foreach {d xml} $pairs {
            if {[string match *$pattern* $xml]} {
                puts stderr "appearance wire $what $d: [string range $xml 0 1500]"
            }
        }
    }

    # Every publish written in $pairs (wire's): {node access_model}
    # each ("" for no publish-options access model).
    proc publishes {pairs} {
        set out {}
        foreach {d xml} $pairs {
            if {$d ne "out"} continue
            if {![regexp {<publish\s+node=['"]([^'"]+)['"]} $xml -> node]} continue
            set model ""
            regexp {var=['"]pubsub#access_model['"][^>]*>\s*<value>([^<]*)</value>} $xml -> model
            lappend out [list $node $model]
        }
        return $out
    }

    # Every access_model value $acc wrote, in publish-options or a
    # configuration form.
    proc access_models {xmls} {
        set out {}
        foreach xml $xmls {
            foreach {- v} [regexp -all -inline {var=['"]pubsub#access_model['"][^>]*>\s*<value>([^<]*)</value>} $xml] {
                lappend out $v
            }
        }
        return $out
    }

    # The default entry (jid "") of A's styles here.
    proc default {} {
        variable A
        foreach s [wait_call tacky chats styles -acc $A] {
            if {[dict get $s jid] eq ""} { return [dict remove $s jid] }
        }
        return {}
    }

    proc chat {jid} {
        variable A
        wait_call tacky chats style -acc $A -jid $jid
    }

    proc seenByB {} {
        variable A; variable B
        tacky profilestyle get -acc $B -jid $A
    }

    # B's own presence again: the server echoes it, so B's ring holds what
    # came in (the check that the ring was listening at all).
    proc nudgeB {} {
        variable B
        tacky presence set -acc $B -show away
        tacky presence set -acc $B -show available
        pause 1000
    }

    proc cleanup {} { down }

    set common {
        -constraints withServer
        -setup { ::test::appearance::prepare }
        -cleanup { ::test::appearance::cleanup }
    }

    test appearance-int-own-devices-sync \
        {the accent and background set on A1's default reach A2 as <ChatStyles>; A1 writes no profile style and no open access model at all; B finds no style for A} \
        {*}$common -body {
            variable A; variable B; variable NS_PSTYLE
            upA1
            ring $A
            wait_call tacky chats set_style -acc $A -color #f5a9d0 -wallpaper plain
            pause 2000
            set pairs [wire $A out]
            show sync $pairs $::test::appearance::NS_CSTYLE
            set out [lmap {d x} $pairs {set x}]
            set pstyle [llength [lsearch -all -glob $out *$NS_PSTYLE*]]
            set sealed [expr {[llength [lsearch -all -glob $out *$::test::appearance::NS_CSTYLE*]] > 0}]
            set open [lsearch -all -inline [access_models $out] open]
            wait_call tacky profilestyle refresh -acc $B -jid $A
            set bsees [seenByB]
            down
            upA2
            until {[dict getdef [::test::appearance::default] color ""] eq "#f5a9d0"}
            set told [expr {[llength $::test::appearance::Told] > 0}]
            list $sealed $pstyle $open $bsees [default] $told
        } -result {1 0 {} {} {wallpaper plain color #f5a9d0} 1}

    test appearance-int-publish-flag-syncs \
        {the publish switch set on A1 is read on A2; it is a flag only, on its own sealed node: no chat styles list goes up for it, still no profile style and nothing open on the wire} \
        {*}$common -body {
            variable A; variable NS_PSTYLE; variable NS_PUBFLAG
            upA1
            ring $A
            wait_call tacky chats set_style -acc $A -publish 1
            pause 2000
            set pairs [wire $A out]
            show sync $pairs $NS_PUBFLAG
            set out [lmap {d x} $pairs {set x}]
            set pstyle [llength [lsearch -all -glob $out *$NS_PSTYLE*]]
            set sealed [expr {[llength [lsearch -all -regexp $out "<publish\\s+node=\['\"\]$NS_PUBFLAG\['\"\]"]] > 0}]
            set list [llength [lsearch -all -regexp $out "<publish\\s+node=\['\"\]$::test::appearance::NS_CSTYLE\['\"\]"]]
            set open [lsearch -all -inline [access_models $out] open]
            down
            upA2
            until {[dict getdef [::test::appearance::default] publish 0] == 1}
            list $sealed $list $pstyle $open [default]
        } -result {1 0 0 {} {wallpaper plain color #f5a9d0 publish 1}}

    test appearance-int-publish-on \
        {with the switch on the host publishes: B hears A's accent and image background by +notify, fetches the wallpaper's bytes once A is shown; access open goes only on the two profile-style nodes} \
        {*}$common -body {
            variable A; variable B; variable JPEG; variable NS_PSTYLE
            upA1
            ring $A
            # +notify reaches B once the server has B's caps (ejabberd):
            # B's presence again between tries, as test_profilestyle's warm-up.
            set end [expr {[clock milliseconds] + 30000}]
            set n 0
            while 1 {
                wait_call tacky profilestyle publish -acc $A -access public -accent #f5a9d0 \
                    -background image -wallpaper $JPEG -type image/jpeg -width 64 -height 64
                set wait [expr {[clock milliseconds] + 3000}]
                while {[dict getdef [seenByB] accent ""] ne "#f5a9d0" && [clock milliseconds] < $wait} { pause 100 }
                if {[dict getdef [seenByB] accent ""] eq "#f5a9d0"} break
                if {[clock milliseconds] > $end} { error "B never heard of A's style" }
                tacky presence set -acc $B -show away
                tacky presence set -acc $B -show available
            }
            set st [seenByB]
            set hash [dict get $st wallpaper hash]
            set before [tacky profilestyle wallpaper -acc $B -hash $hash]
            tacky profilestyle visible -acc $B -jid $A
            until {[tacky profilestyle wallpaper -acc $::test::appearance::B -hash $hash] ne ""}
            set pairs [wire $A]
            show publish $pairs $NS_PSTYLE
            set open {}
            foreach p [publishes $pairs] {
                if {[lindex $p 1] eq "open"} { lappend open [lindex $p 0] }
            }
            list [dict get $st accent] [dict get $st background] [string length $before] \
                [expr {[tacky profilestyle wallpaper -acc $B -hash $hash] eq $JPEG}] \
                [lsort -unique $open]
        } -result [list #f5a9d0 image 0 1 [list https://ns.another.im/profile-style/0 https://ns.another.im/profile-style/0#wallpaper]]

    test appearance-int-publish-off \
        {the switch off: A1 withdraws (an empty open style, then owner deletes of the data node and the style node); B drops A's style, a refresh finds none, and B's raw read of the wallpaper node is refused} \
        {*}$common -body {
            variable A; variable B; variable NS_PSTYLE
            upA1
            wait_call tacky profilestyle refresh -acc $B -jid $A
            set had [dict getdef [seenByB] accent ""]
            ring $A
            wait_call tacky profilestyle withdraw -acc $A
            until {[::test::appearance::seenByB] eq ""}
            set wire [wire $A out]
            show withdraw $wire $NS_PSTYLE
            set deletes {}
            foreach {d xml} $wire {
                if {[regexp {<delete\s+node=['"]([^'"]+)['"]} $xml -> node]} { lappend deletes $node }
            }
            wait_call tacky profilestyle refresh -acc $B -jid $A
            set err [wait_call_error tacky pubsub items -acc $B -jid $A -node $NS_PSTYLE#wallpaper]
            set errStyle [wait_call_error tacky pubsub items -acc $B -jid $A -node $NS_PSTYLE]
            list $had $deletes [seenByB] [tacky profilestyle get -acc $A -jid $A] \
                [expr {$err ne ""}] [expr {$errStyle ne ""}]
        } -result [list #f5a9d0 [list https://ns.another.im/profile-style/0#wallpaper https://ns.another.im/profile-style/0] {} {} 1 1]

    test appearance-int-chat-look-syncs \
        {a chat's look and accent set on A1 reach A2; A2's look default reaches A1; A1's look dropped reaches A2; B's stream never carries a chat style or a profile style meanwhile} \
        {*}$common -body {
            variable A; variable B; variable NS_PSTYLE; variable NS_CSTYLE
            upA1
            ring $B
            wait_call tacky chats set_style -acc $A -jid $B -look own -accent #80cbc4
            pause 2000
            nudgeB
            set inB [lmap {d x} [wire $B in] {set x}]
            down
            upA2
            until {[dict getdef [::test::appearance::chat $::test::appearance::B] look ""] eq "own"}
            set one [chat $B]
            wait_call tacky chats set_style -acc $A -jid $B -look default
            pause 2000
            down
            upA1
            ring $B
            until {[dict getdef [::test::appearance::chat $::test::appearance::B] look ""] eq "default"}
            set two [chat $B]
            wait_call tacky chats set_style -acc $A -jid $B -look ""
            pause 2000
            nudgeB
            lappend inB {*}[lmap {d x} [wire $B in] {set x}]
            down
            upA2
            until {![dict exists [::test::appearance::chat $::test::appearance::B] look]}
            set leaks [llength [concat [lsearch -all -glob $inB *$NS_CSTYLE*] [lsearch -all -glob $inB *$NS_PSTYLE*]]]
            list $one $two [chat $B] $leaks [expr {[llength $inB] > 0}]
        } -result {{accent #80cbc4 look own} {accent #80cbc4 look default} {accent #80cbc4} 0 1}

    test appearance-int-publish-flag-race \
        {R15-4 scenario B: A2, offline with the switch on, edits a chat after A1 turned it off; A2's newer chat styles list goes up and wins (A1 gets its edit), and the switch stays off on both} \
        {*}$common -body {
            variable A; variable A2; variable B; variable TIMEOUT
            upA2
            until {[dict getdef [::test::appearance::default] publish 0] == 1}
            set h [[tacky client $A] conn Handle]
            tacky account disable -acc $A
            await_streams_closed [list $h] 10000
            down
            upA1
            wait_call tacky chats set_style -acc $A -publish 0
            pause 2000
            set a1 [dict getdef [default] publish 0]
            down
            # A2 offline: its edit is stamped after A1's flip.
            device $A2
            pause 500
            wait_call tacky chats set_style -acc $A -jid $B -accent #123456
            tacky account enable -acc $A
            wait_events [list [list conn <State> -acc $A -state connected]] $TIMEOUT
            until {[dict getdef [::test::appearance::default] publish 0] == 0}
            pause 3000
            set a2 [list [dict getdef [default] publish 0] [dict getdef [chat $B] accent ""]]
            down
            upA1
            until {[dict getdef [::test::appearance::chat $::test::appearance::B] accent ""] eq "#123456"}
            list $a1 $a2 [dict getdef [default] publish 0]
        } -result {0 {0 #123456} 0}
}

cleanupTests
