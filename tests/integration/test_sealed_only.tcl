# require_encryption on a real server: ann has just connected, her chat with
# a contact without OMEMO reads as encrypted (omemo chat_state), and his
# device lists are on their way when she writes. They turn out empty. With
# the argument nothing of it is in the clear on the wire, and each row says
# `not_encrypted`; without it the line goes in the clear, as it did.
#
# Ann dials through a proxy that holds back what the server says, so the
# lists come after the writing every time. What is on the wire is read off
# her own stream. The contact is a new account that never signed in and so
# never had a device.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

# Bytes both ways; `hold` keeps back what the server says until `release`,
# `lose` drops what ann says, as a link that broke and has not been noticed;
# `cut` ends it, and there is none until `mend`.
tacky::type SealedOnlyProxy {
    variable Listen ""
    variable Client ""
    variable Server ""
    variable To
    variable Holds 0
    variable Kept ""
    variable Loses 0
    variable Cut 0
    constructor {host port} {
        set To [list $host $port]
        set Listen [socket -server [mymethod Accept] 0]
    }
    destructor { foreach s [list $Listen $Client $Server] { catch {close $s} } }
    method port {} { lindex [fconfigure $Listen -sockname] 2 }
    method Accept {chan addr port} {
        if {$Cut} { close $chan; return }
        set Loses 0
        foreach s [list $Client $Server] { catch {close $s} }
        set Client $chan
        set Server [socket {*}$To]
        foreach s [list $Client $Server] { fconfigure $s -blocking 0 -buffering none -translation binary }
        fileevent $Client readable [mymethod Up]
        fileevent $Server readable [mymethod Down]
    }
    method Gone {} { foreach s [list $Client $Server] { catch {close $s} } }
    method Up {} {
        if {[catch {read $Client} data] || [eof $Client]} { $self Gone; return }
        if {!$Loses && [catch {puts -nonewline $Server $data}]} { $self Gone }
    }
    method Down {} {
        if {[catch {read $Server} data] || [eof $Server]} { $self Gone; return }
        if {$Holds} { append Kept $data } else { catch {puts -nonewline $Client $data} }
    }
    method cut {} { set Cut 1; set Kept ""; $self Gone }
    method mend {} { set Cut 0 }
    method lose {} { set Loses 1 }
    method hold {} { set Holds 1 }
    method release {} {
        set Holds 0
        if {$Kept ne ""} { puts -nonewline $Client $Kept }
        set Kept ""
    }
}

namespace eval ::test::sealed_only {
    variable HOST example.local
    variable Seq 0
    variable Reg {}
    variable Wire {}

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
    }
    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 20
        }
        error "never true within ${ms} ms: $script"
    }
    # A new account on the server, not added here: its name.
    proc newAccount {} {
        variable HOST; variable Reg
        set user sealed[clock microseconds]
        set Reg {}
        foreach ev {<Form> <Success> <Error>} {
            tacky listen -tag sealedreg register $ev [list apply {{ev args} { lappend ::test::sealed_only::Reg $ev }} $ev]
        }
        tacky register connect -domain $HOST
        waitUntil {[llength $::test::sealed_only::Reg]}
        tacky register submit -values [list username $user password pw-$user]
        waitUntil {[llength $::test::sealed_only::Reg] > 1}
        tacky unlisten sealedreg
        catch {tacky register cancel}
        if {[lindex $Reg end] ne "<Success>"} { error "registration of $user: $Reg" }
        return $user
    }
    proc tap {dir node} {
        if {[dict get $node tag] eq "message"} { lappend ::test::sealed_only::Wire [list $dir [::tacky::core::xml::write $node]] }
    }

    # A round: what ann writes under ARGS while his lists are held back, as
    # {chat_state's reason and peer_supports, words in the clear on her wire,
    # the rows' states, changes refused}.
    proc round {args} {
        variable HOST; variable Wire
        set me [newAccount]
        set bob [newAccount]@$HOST
        set acc $me@$HOST
        set proxy [SealedOnlyProxy %AUTO% [server_address] $::test::server::PORT]
        tacky account add -acc $acc -password pw-$me -domain $HOST -username $me -port [$proxy port]
        tacky account enable -acc $acc
        try {
            waitUntil "\[\[tacky client $acc\] conn isReady\]"
            set c [tacky client $acc]
            waitUntil "\[llength \[$c omemo ListOf $acc v2\]\]"
            settle 1500
            set Wire {}
            set ::test::sealed_only::Refused {}
            $c conn configure -ondebugstanza [namespace current]::tap
            tacky listen -tag sealedref message <EditRefused> [list apply {{event} { lappend ::test::sealed_only::Refused [dict get $event -condition] }}]
            # A message of his from before, to react to.
            $c message messagestore store [list [dict create timestamp [clock microseconds] chat_jid $bob from_jid $bob \
                body before server_id old-1 own_id "" origin_id old-1 server_status "" encryption ""]]
            $proxy hold
            set st [$c omemo chat_state -jid $bob]
            set out [list [dict get $st enabled] [dict get $st reason] [dict get $st peer_supports]]
            $c message send -chat $bob -body SECRETONE {*}$args
            $c message send_location -acc $acc -jid $bob -lat 45.4384 -lon 10.9917 -text SECRETPLACE {*}$args
            $c message send_contact -jid $bob -contact_jid secretfriend@$HOST -name SECRETFRIEND {*}$args
            $c polls send -jid $bob -question SECRETPOLL -options {yes no} {*}$args
            set first [lindex [$c message messagestore rows $bob] 0]
            $c message forward -chat $bob -id [$c message messagestore idAt $bob [dict get $first timestamp]] -to $bob {*}$args
            $c message react -chat $bob -id [$c message messagestore idAt $bob [dict get $first timestamp]] -emoji \U1f600 {*}$args
            settle 300
            $proxy release
            waitUntil [string map [list @C@ $c @B@ $bob] {[dict get [@C@ omemo chat_state -jid @B@] peer_supports] eq "no"}]
            settle 3000
            lappend out [lmap w {SECRETONE SECRETPLACE secretfriend SECRETPOLL before \U1f600} {
                expr {[llength [lsearch -all -regexp $Wire "^out.*$w"]] > 0}
            }]
            lappend out [lsort -unique [lmap r [$c message messagestore rows $bob] {
                if {[dict get $r own_id] eq ""} continue
                expr {[dict get $r server_status] eq "failed" ? [dict get $r fail_reason] : "went"}
            }]] $::test::sealed_only::Refused
            # The same rows sent again in the chat as it is now.
            set Wire {}
            foreach r [$c message messagestore rows $bob] {
                if {[dict get $r own_id] eq "" || [dict get $r server_status] ne "failed"} continue
                $c message retry -chat $bob -id [$c message messagestore idAt $bob [dict get $r timestamp]]
            }
            settle 1500
            lappend out [llength [lsearch -all -regexp $Wire "^out.*<body"]]
        } finally {
            tacky unlisten sealedref
            tacky account disable -acc $acc
            $proxy destroy
        }
    }

    foreach {name args want} {
        with-the-argument {-require_encryption 1}
            {1 default unknown {0 0 0 0 0 0} not_encrypted not_encrypted 0}
        without-it {}
            {1 default unknown {1 1 1 1 1 1} went {} 0}
    } {
        test sealed-only-live-$name "a contact without OMEMO, whose lists come after the writing ($name): a line, a place, a contact, a poll, a forward and a reaction" \
            -constraints withServer \
            -setup { server_tacky } \
            -cleanup { server_tacky_destroy } \
            -body [list ::test::sealed_only::round {*}$args] -result $want
    }

    # A line to BOB went in the clear into a link that was broken; ann starts
    # anew and corrects it under ARGS before his lists are read again: {it went
    # in the clear, the session's copies of it, the correction's error, whether
    # the new words are in the clear on her wire, the line's state}.
    proc correction {args} {
        variable HOST; variable Wire
        set me [newAccount]
        set bob [newAccount]@$HOST
        set acc $me@$HOST
        set proxy [SealedOnlyProxy %AUTO% [server_address] $::test::server::PORT]
        tacky account add -acc $acc -password pw-$me -domain $HOST -username $me -port [$proxy port]
        tacky account enable -acc $acc
        try {
            waitUntil "\[\[tacky client $acc\] conn isReady\]"
            set c [tacky client $acc]
            $c omemo prepare_chat -jid $bob
            waitUntil [string map [list @C@ $c @B@ $bob] {[dict get [@C@ omemo chat_state -jid @B@] peer_supports] eq "no"}]
            settle 1500
            set Wire {}
            $c conn configure -ondebugstanza [namespace current]::tap
            # (A chat's first line asks for the lists once more before it goes.)
            $c message send -chat $bob -body before
            waitUntil {[llength [lsearch -all -regexp $::test::sealed_only::Wire "^out.*before"]]}
            settle 500
            $proxy lose
            $c message send -chat $bob -body FIRSTWORDS
            settle 300
            set out [list [expr {[llength [lsearch -all -regexp $Wire "^out.*FIRSTWORDS"]] > 0}]]
            set Wire {}
            $proxy cut
            waitUntil "!\[$c conn isReady\]"
            # As a killed process leaves it: the session's copy is gone, the row is there.
            set row [lindex [$c message messagestore rows $bob] end]
            lappend out [$c conn withdraw [dict get $row own_id] $bob]
            $c message ClearWired [dict get $row own_id]
            tacky account disable -acc $acc
            settle 500
            $proxy mend
            $proxy hold
            tacky account enable -acc $acc
            set c [tacky client $acc]
            $c conn configure -ondebugstanza [namespace current]::tap
            catch {$c message edit -chat $bob -id [$c message messagestore idAt $bob [dict get $row timestamp]] -body NEWSECRET {*}$args} - o
            lappend out [dict getdef $o -errorcode ""]
            $proxy release
            waitUntil "\[$c conn isReady\]" 60000
            settle 8000
            lappend out [expr {[llength [lsearch -all -regexp $Wire "^out.*NEWSECRET"]] > 0}]
            set row [lindex [$c message messagestore rows $bob] end]
            lappend out [expr {[dict get $row server_status] eq "failed" ? [dict get $row fail_reason] : "went"}]
        } finally {
            tacky account disable -acc $acc
            $proxy destroy
        }
    }

    foreach {name args want} {
        with-the-argument {-require_encryption 1} {1 {0 1} {} 0 not_encrypted}
        without-it {} {1 {0 1} {} 1 went}
    } {
        test sealed-only-live-correction-$name "a line in the clear that never reached the server, corrected before it goes again ($name)" \
            -constraints withServer \
            -setup { server_tacky } \
            -cleanup { server_tacky_destroy } \
            -body [list ::test::sealed_only::correction {*}$args] -result $want
    }
}

cleanupTests
