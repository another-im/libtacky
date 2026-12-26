# The first line to a contact whose account signs in for the first time: its
# OMEMO device lists come up some seconds after it is in, and a contact whose
# lists are read before that has none. The lists are read once more before the
# first line goes in the clear (omemo AskBeforeClear); so it goes encrypted,
# and he reads it.
#
# Each round is a new account, registered for it; ann, also new, writes to it
# at the moment it is in. Two orders: she has read nothing of it before; and
# she opened the chat before it signed in, so its lists are read as absent.
# FIRST_LINE_ROUNDS rounds each (5). The figures go to stderr.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::omemo_first_line {
    variable HOST example.local
    variable ROUNDS [expr {[info exists ::env(FIRST_LINE_ROUNDS)] ? $::env(FIRST_LINE_ROUNDS) : 5}]
    variable A ""
    variable Seq 0
    variable Reg {}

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

    # A new account, added and not signed in yet: its JID.
    proc newAccount {} {
        variable HOST; variable Reg
        set user first[clock microseconds]
        set Reg {}
        foreach ev {<Form> <Success> <Error>} {
            tacky listen -tag firstreg register $ev [list apply {{ev args} {
                lappend ::test::omemo_first_line::Reg $ev
            }} $ev]
        }
        tacky register connect -domain $HOST
        waitUntil {[llength $::test::omemo_first_line::Reg]}
        tacky register submit -values [list username $user password pw-$user]
        waitUntil {[llength $::test::omemo_first_line::Reg] > 1}
        tacky unlisten firstreg
        catch {tacky register cancel}
        if {[lindex $Reg end] ne "<Success>"} { error "registration of $user: $Reg" }
        tacky account add -acc $user@$HOST -password pw-$user -domain $HOST -username $user
        return $user@$HOST
    }
    proc signIn {acc} {
        tacky account enable -acc $acc
        waitUntil "\[\[tacky client $acc\] conn isReady\]"
    }

    proc row {acc chat word} {
        foreach m [dict get [[tacky client $acc] message messagestore get latest $chat] messages] {
            if {[::test::helpers::msgText $m] eq $word} { return $m }
        }
        return ""
    }

    # One round: {encryption ms}, how the line went and how long it waited; the
    # encryption `unread` where he did not read it.
    proc round {opened} {
        variable A
        set b [newAccount]
        if {$opened} {
            [tacky client $A] omemo prepare_chat -jid $b
            settle 3000
        }
        signIn $b
        set word word[clock microseconds]
        set at [clock milliseconds]
        [tacky client $A] message send -chat $b -body $word
        waitUntil {[set m [row $A $b $word]] ne "" && [dict get $m server_status] ne "pending"}
        set took [expr {[clock milliseconds] - $at}]
        if {[catch {waitUntil {[row $b $A $word] ne ""} 10000}]} { return [list unread:[dict get $m encryption] $took] }
        tacky account disable -acc $b
        return [list [expr {[dict get $m encryption] eq "" ? "clear" : [dict get $m encryption]}] $took]
    }

    proc rounds {opened} {
        variable ROUNDS
        set got {}
        for {set i 0} {$i < $ROUNDS} {incr i} { lappend got [round $opened] }
        puts stderr "first line, chat [expr {$opened ? {opened before he signed in} : {not opened before}}]: $got"
        lsort -unique [lmap r $got { lindex $r 0 }]
    }

    proc setup {} {
        variable A
        server_tacky
        set A [newAccount]
        signIn $A
        waitUntil {[llength [[tacky client $::test::omemo_first_line::A] omemo ListOf $::test::omemo_first_line::A v2]]}
        settle 1000
    }

    foreach {name opened what} {
        nothing-read 0 "nothing of him read before"
        chat-opened  1 "his chat opened before he signed in"
    } {
        test omemo-first-line-$name "a contact who signs in for the first time is written to that moment, $what: encrypted, and he reads it, every time" \
            -constraints withServer \
            -setup { ::test::omemo_first_line::setup } \
            -cleanup { server_tacky_destroy } \
            -body [list ::test::omemo_first_line::rounds $opened] -result omemo
    }
}
