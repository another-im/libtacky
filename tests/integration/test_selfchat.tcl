# Saved messages against a real archive: the chat with one's own bare JID.
#
# The user (2026-10-01): "self-contact MAM is stuck on one message and
# nothing more". One client writes notes to itself; a second, fresh client of
# the same account (a new store, as after a reinstall) opens the chat and
# pages back through the server's archive, and every note must come back, in
# order, once; then the same with the chat cleared on that device, so the
# first page comes from the archive with nothing stored to anchor it. Prosody
# files a note to oneself twice (as sent and as received, one stanza id), so
# a page holds half as many notes as it has results.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::selfchat_int {

    variable HOST "example.local"
    variable TIMEOUT 10000
    variable ROMEO "romeo@example.local"
    variable _counter 0

    proc historyWait {args} {
        variable TIMEOUT
        set var [namespace current]::_hist_[incr [namespace current]::_counter]
        set ${var}_done 0
        tacky message history {*}$args \
            -command [list apply {{dv rv result} {
                set $rv $result
                set $dv 1
            }} ${var}_done $var]
        wait_var ${var}_done $TIMEOUT
        return [set $var]
    }

    proc connect {} {
        variable HOST
        variable ROMEO
        server_tacky
        tacky account add -acc $ROMEO -password romeopass \
            -domain $HOST -username romeo
        tacky account enable -acc $ROMEO
        wait_events [list \
            [list conn <State> -acc $ROMEO -state connected] \
            [list message <CatchupDone> -acc $ROMEO]] 20000
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    # A note as a client writes it: a chat message to our own bare JID with
    # an origin-id. The server delivers it back to this resource; that
    # delivery is waited for, so the archive holds the note before the next.
    proc note {tag i} {
        variable ROMEO
        set id "$tag-$i"
        [tacky client $ROMEO] conn writeImmediate [j message -type chat -id $id -to $ROMEO {
            j body -body "$tag $i"
            j origin-id -ns urn:xmpp:sid:0 -id $id
        }]
        wait_events [list [list message <New> -acc $ROMEO -jid $ROMEO]]
    }

    # Every note body with $tag the self-chat's history gives, paging back
    # from the newest by -limit $limit until a page comes back empty; the
    # timeline alone (-thread ""), as anotherim-js asks.
    proc pageBack {tag limit} {
        variable ROMEO
        set bodies {}
        set seen 0
        set page [historyWait -acc $ROMEO -chat $ROMEO -thread "" -limit $limit]
        while {[llength $page] > 0 && [incr seen] < 50} {
            set mine {}
            foreach m $page {
                set b [::test::helpers::msgText $m]
                if {[string match "$tag *" $b]} { lappend mine $b }
            }
            set bodies [concat $mine $bodies]
            set oldest [tcl::mathfunc::min {*}[lmap m $page {dict get $m timestamp}]]
            set page [historyWait -acc $ROMEO -chat $ROMEO -thread "" -limit $limit -before $oldest]
        }
        return $bodies
    }

    test selfchat-int-fresh-client-pages-back-every-note \
        {a fresh client of the account pages the chat with oneself back through the archive and gets every note, in order, once} \
        -constraints withServer \
        -setup { ::test::selfchat_int::connect } \
        -cleanup { ::test::selfchat_int::cleanup } \
        -body {
            set tag "note[clock microseconds]"
            set n 30
            for {set i 1} {$i <= $n} {incr i} { note $tag $i }

            # Another install of the account: a new store, the same archive.
            cleanup
            connect

            set want [lmap i [lsearch -all [lrepeat $n x] x] { expr {$i + 1} }]
            set want [lmap i $want { string cat "$tag " $i }]
            set fresh [pageBack $tag 10]
            set last [[tacky client $ROMEO] message messagestore lastMessage $ROMEO]
            set lastOk [expr {[::test::helpers::msgText $last] eq "$tag $n"}]

            # This device forgets the chat (as when its notes are older than
            # what a first connect fetches): opening it again must start
            # from the archive's newest page, not its oldest, and page back.
            tacky message clear_history -acc $ROMEO -chat $ROMEO
            set cleared [pageBack $tag 10]
            foreach {name got} [list fresh $fresh cleared $cleared] {
                if {$got ne $want} { puts "self-chat history ($name): $got" }
            }
            list [llength $fresh] [expr {$fresh eq $want}] $lastOk \
                [llength $cleared] [expr {$cleared eq $want}]
        } -result {30 1 1 30 1}

}
