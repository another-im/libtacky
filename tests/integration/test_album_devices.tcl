# An album and a text in a one-to-one chat reach every device of both
# accounts (a user's report on Openfire, 2026-12-13: an album of four
# photos and a text, seen on the sending phone, never showed on the
# account's other devices). romeo has three devices: A sends (the `tacky`
# account), B is online beside it (a second libtacky client, the carbons'
# reader), C is a third client, off the stream while it all happens and
# reading it from the archive when it comes back (its catch-up). juliet is the contact. Then the other way: juliet sends, and
# A, B and C all get it. In the clear (the album's plaintext form: an
# announcement, a source message per file, as anotherim-desktop sends
# it) and under OMEMO.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::album_devices {

    variable HOST example.local
    variable TIMEOUT 60000
    variable ROMEO romeo@example.local
    variable JULIET juliet@example.local
    variable A ""
    variable B ""
    variable C ""
    variable Seq 0

    ::tcltest::testConstraint httpsUpload [info exists ::env(XMPP_UPLOAD_PORT)]

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms ""}} {
        variable TIMEOUT
        if {$ms eq ""} { set ms $TIMEOUT }
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} { error "never true within $ms ms: $script" }
            settle 100
        }
    }

    proc twin {name resource} {
        variable HOST
        tacky_client [namespace current]::$name -username romeo \
            -password romeopass -host $HOST -resource $resource -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]
    }

    proc ready {c} {
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
    }

    proc prepare {c peer} {
        variable TIMEOUT
        set done [namespace current]::_prep[incr [namespace current]::Seq]
        set $done 0
        $c omemo prepare_chat -jid $peer -command [list apply {{v args} { set $v 1 }} $done]
        wait_var $done $TIMEOUT
    }

    proc files {n tag} {
        set dir [file join [::tcltest::temporaryDirectory] album-dev-[pid]-$tag]
        file delete -force $dir
        file mkdir $dir
        set out {}
        for {set i 1} {$i <= $n} {incr i} {
            set p [file join $dir p$i.jpg]
            set f [open $p wb]
            puts -nonewline $f "photo $i $tag [string repeat y [expr {64 * $i}]]"
            close $f
            lappend out [dict create path $p]
        }
        return $out
    }

    # $omemo: 1 under OMEMO, 2 under OMEMO 0.3, 0 in the clear.
    # $neverPlain: file_never_plain.
    proc setup {omemo {neverPlain 0}} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable A
        variable B
        variable C
        variable TIMEOUT
        server_tacky
        tacky setting set -key tls_ca_file -value [server_tls_ca]
        tacky setting set -key file_never_plain -value $neverPlain
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events [list \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]] $TIMEOUT
        set A [tacky client $ROMEO]
        set B [twin pc pc]
        set C [twin phone phone]
        ready $B
        ready $C
        set J [tacky client $JULIET]
        if {$omemo} {
            settle 1500
            # 2: every device writes OMEMO 0.3, which has no envelope for an
            # announcement: the album goes file by file (send_album's
            # `files` form, one row on the sender).
            if {$omemo == 2} {
                foreach c [list $A $B $C] { $c omemo set_mode -jid $JULIET -mode legacy }
                $J omemo set_mode -jid $ROMEO -mode legacy
            }
            foreach c [list $A $B $C] { prepare $c $JULIET }
            prepare $J $ROMEO
        } else {
            foreach c [list $J $A $B $C] peer [list $ROMEO $JULIET $JULIET $JULIET] {
                $c omemo set_enabled -jid $peer -value 0
            }
        }
        foreach c [list $A $B $C $J] { $c conn console_backlog 600 }
        # C has seen the chat before it goes away: its catch-up then walks
        # from that point, as a phone's does.
        set w "warm [clock microseconds]"
        $J message send -chat $ROMEO -body $w
        waitUntil {[textRow $A $JULIET $w] ne "" && [textRow $B $JULIET $w] ne ""
            && [textRow $C $JULIET $w] ne ""}
        settle 1000
    }

    proc cleanup {} {
        variable B
        variable C
        foreach c [list $B $C] {
            if {$c ne ""} { catch {$c destroy} }
        }
        set B ""
        set C ""
        server_tacky_destroy
    }

    proc rows {c chat} {
        dict get [$c message messagestore get latest $chat 400] messages
    }

    proc textRow {c chat body} {
        foreach m [rows $c $chat] {
            if {[::test::helpers::msgText $m] eq $body} { return $m }
        }
        return ""
    }

    # Media rows after the mark and the files they hold, on $c: {rows files}.
    proc mediaAfter {c chat} {
        set n 0
        set f 0
        foreach m [rows $c $chat] {
            if {[dict get $m timestamp] <= $::test::album_devices::Mark} continue
            if {[dict getdef $m content type ""] ne "media"} continue
            incr n
            foreach a [dict getdef $m content attachments {}] {
                if {[dict getdef $a url ""] ne ""} { incr f }
            }
        }
        list $n $f
    }
    variable Mark 0

    # What each of romeo's devices and juliet hold after the send: per
    # device {files-with-url text-present}.
    proc verdict {text} {
        variable ROMEO
        variable JULIET
        variable A
        variable B
        variable C
        set out {}
        foreach c [list $A $B $C] {
            lappend out [list [lindex [mediaAfter $c $JULIET] 1] [expr {[textRow $c $JULIET $text] ne ""}]]
        }
        set J [tacky client $JULIET]
        lappend out [list [lindex [mediaAfter $J $ROMEO] 1] [expr {[textRow $J $ROMEO $text] ne ""}]]
        return $out
    }

    proc dumpWire {} {
        variable ROMEO
        variable JULIET
        variable A
        variable B
        variable C
        foreach c [list $A $B $C [tacky client $JULIET]] name {A B C J} {
            foreach p {v2 legacy} {
                puts stderr "album-dev omemo $name $p: device=[catch {$c omemo DeviceId} d]/$d\
                    romeo=[$c omemo ListOf $ROMEO $p] juliet=[$c omemo ListOf $JULIET $p]"
            }
            foreach e [$c conn console 1] {
                set xml [dict get $e xml]
                if {![string match "*file-sharing*" $xml] && ![string match "*attach-to*" $xml]
                        && ![string match "*<body>*" $xml]} continue
                # Whom an encrypted one is for: past what is shown of it below.
                set for [lmap {all id} [regexp -all -inline {rid=['"](\d+)} $xml] {set id}]
                puts stderr "album-dev wire $name [dict get $e dir] rids={$for}: [string range $xml 0 700]"
            }
            foreach m [rows $c [expr {$name eq "J" ? $ROMEO : $JULIET}]] {
                if {[dict get $m timestamp] <= $::test::album_devices::Mark} continue
                puts stderr "album-dev row $name: type=[dict getdef $m content type -] atts=[llength [dict getdef $m content attachments {}]] urls=[llength [lsearch -all -inline -not [lmap x [dict getdef $m content attachments {}] {dict getdef $x url {}}] {}]] body=[string range [::test::helpers::msgText $m] 0 80] status=[dict getdef $m server_status -] sid=[dict getdef $m server_id -]"
            }
        }
    }

    # C off the stream; $script runs; C back, its catch-up done.
    proc whileCAway {script} {
        variable C
        $C disconnect
        settle 500
        uplevel 1 $script
        settle 2000
        ready $C
    }

    proc expectAll {text} {
        catch {waitUntil {[verdict $text] eq {{4 1} {4 1} {4 1} {4 1}}} 30000}
        set r [verdict $text]
        if {$r ne {{4 1} {4 1} {4 1} {4 1}}} { dumpWire }
        return $r
    }

    # romeo's A sends an album of four and a text while his B is on and
    # his C off; C then comes back.
    proc ownSend {} {
        variable ROMEO
        variable JULIET
        variable A
        set tag [clock microseconds]
        set ::test::album_devices::Mark [expr {$tag - 200000}]
        set text "after the album $tag"
        whileCAway {
            $A message send_album -chat $JULIET -files [files 4 $tag]
            waitUntil {[lindex [mediaAfter [tacky client $JULIET] $ROMEO] 1] == 4}
            $A message send -chat $JULIET -body $text
            waitUntil {[textRow [tacky client $JULIET] $ROMEO $text] ne ""}
        }
        expectAll $text
    }

    # juliet sends an album of four and a text; romeo's A and B are on,
    # C off and back after.
    proc peerSend {} {
        variable ROMEO
        variable JULIET
        variable A
        variable B
        set tag [clock microseconds]
        set ::test::album_devices::Mark [expr {$tag - 200000}]
        set text "after her album $tag"
        set J [tacky client $JULIET]
        whileCAway {
            $J message send_album -chat $ROMEO -files [files 4 $tag]
            waitUntil {[lindex [mediaAfter $A $JULIET] 1] == 4 && [lindex [mediaAfter $B $JULIET] 1] == 4}
            $J message send -chat $ROMEO -body $text
            waitUntil {[textRow $A $JULIET $text] ne "" && [textRow $B $JULIET $text] ne ""}
        }
        expectAll $text
    }

    foreach {name omemo np what} {
        plain       0 0 {in the clear, the album in its plaintext form (file_never_plain 0)}
        never-plain 0 1 {in the clear with file_never_plain 1 (no longer read since 1.4.0): the album in its plaintext form, uploaded in the clear}
        omemo       1 1 {under OMEMO}
        omemo-0.3   2 1 {under OMEMO 0.3 (file by file, one row)}
    } {
        test album-devices-own-$name \
            "romeo's phone sends an album of four and a text, $what: his PC (carbons) and his device off meanwhile (the archive) hold all four files and the text, and so does juliet" \
            -constraints {withServer httpsUpload} \
            -setup [list ::test::album_devices::setup $omemo $np] \
            -cleanup { ::test::album_devices::cleanup } \
            -body { ::test::album_devices::ownSend } \
            -result {{4 1} {4 1} {4 1} {4 1}}

        test album-devices-peer-$name \
            "juliet sends romeo an album of four and a text, $what: his phone and PC online and his device off meanwhile (the archive) hold all four files and the text" \
            -constraints {withServer httpsUpload} \
            -setup [list ::test::album_devices::setup $omemo $np] \
            -cleanup { ::test::album_devices::cleanup } \
            -body { ::test::album_devices::peerSend } \
            -result {{4 1} {4 1} {4 1} {4 1}}
    }
}

cleanupTests
