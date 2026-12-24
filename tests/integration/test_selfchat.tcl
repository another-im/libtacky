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
            [list message <CatchupDone> -acc $ROMEO -jid ""]] 20000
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


    # Issue #71: Saved messages showed another 1:1 chat's messages -- the
    # peer's and our replies -- beside the notes. selfa writes notes to
    # itself and chats with selfb; then a second device of selfa (a fresh
    # store) catches up and opens both chats, and the self-chat pages back
    # through the archive. No row of the selfa<->selfb chat may land in the
    # chat with oneself.
    variable SA selfa@example.local
    variable SB selfb@example.local

    proc acct {acc} {
        variable HOST
        set user [lindex [split $acc @] 0]
        tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        tacky account enable -acc $acc
    }

    proc call {args} {
        variable TIMEOUT
        set v [namespace current]::_call[incr [namespace current]::_counter]
        set $v ""
        tacky {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v $TIMEOUT
        lassign [set $v] how what
        if {$how eq "error"} { error $what }
        return $what
    }

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::_counter]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 15000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} { error "never true within $ms ms: $script" }
            settle 100
        }
    }

    proc rows {acc chat} {
        dict get [[tacky client $acc] message messagestore get latest $chat 500] messages
    }

    proc has {acc chat body} {
        expr {$body in [lmap m [rows $acc $chat] {::test::helpers::msgText $m}]}
    }

    proc tagged {acc chat tag} {
        lmap m [rows $acc $chat] {
            set b [::test::helpers::msgText $m]
            if {![string match "$tag *" $b]} continue
            set b
        }
    }

    # The archive's own answer to `with=<own bare JID>`: the from/to of
    # every result carrying $tag, for the log.
    proc rawSelf {acc tag} {
        set v [namespace current]::_raw[incr [namespace current]::_counter]
        set $v ""
        [tacky client $acc] mam query -with $acc -max 100 -before "" \
            -command [list apply {{v r} { set $v $r }} $v]
        wait_var $v 10000
        set r [set $v]
        if {[dict exists $r error]} { return [list error $r] }
        set out {}
        foreach n [dict get $r messages] {
            set fwd [lindex [xsearch $n forwarded -ns urn:xmpp:forward:0] 0]
            set m [lindex [xsearch $fwd message] 0]
            set b [xsearch $m body -get body]
            if {![string match "$tag *" $b]} continue
            lappend out [list [xsearch $m -get @from] [xsearch $m -get @to] $b]
        }
        return $out
    }

    proc pairSetup {} {
        variable SA
        variable SB
        variable TIMEOUT
        server_tacky
        acct $SA
        acct $SB
        wait_events [list \
            [list message <CatchupDone> -acc $SA -jid ""] \
            [list message <CatchupDone> -acc $SB -jid ""]] 20000
        [tacky client $SA] omemo set_enabled -jid $SB -value 0
        [tacky client $SB] omemo set_enabled -jid $SA -value 0
        [tacky client $SA] omemo set_enabled -jid $SA -value 0
    }

    # selfa's notes and its chat with selfb, both ways, through the server.
    proc writeAll {tag} {
        variable SA
        variable SB
        for {set i 1} {$i <= 3} {incr i} {
            tacky message send -acc $SA -chat $SA -body "$tag note $i"
            waitUntil {[has $SA $SA "$tag note $i"]}
        }
        for {set i 1} {$i <= 4} {incr i} {
            tacky message send -acc $SB -chat $SA -body "$tag peer $i"
            waitUntil {[has $SA $SB "$tag peer $i"]}
            tacky message send -acc $SA -chat $SB -body "$tag reply $i"
            waitUntil {[has $SB $SA "$tag reply $i"]}
        }
        settle 1000
    }

    proc selfPageBack {acc tag} {
        set page [historyWait -acc $acc -chat $acc -thread "" -limit 5]
        set n 0
        while {[llength $page] > 0 && [incr n] < 40} {
            set oldest [tcl::mathfunc::min {*}[lmap m $page {dict get $m timestamp}]]
            set page [historyWait -acc $acc -chat $acc -thread "" -limit 5 -before $oldest]
        }
    }

    test selfchat-int-other-chat-never-in-saved-messages \
        {issue #71: a second device of the account catches up, opens the chat with the peer and the chat with oneself, pages back; no message of the peer chat lands in Saved messages} \
        -constraints withServer \
        -setup { ::test::selfchat_int::pairSetup } \
        -cleanup { ::test::selfchat_int::cleanup } \
        -body {
            variable SA
            variable SB
            set tag "lk[clock microseconds]"
            writeAll $tag
            puts "raw with=$SA: [rawSelf $SA $tag]"
            set dev1 [tagged $SA $SA $tag]

            # The second device: a fresh store of selfa only.
            cleanup
            server_tacky
            acct $SA
            wait_events [list [list message <CatchupDone> -acc $SA -jid ""]] 20000
            set afterCatchup [tagged $SA $SA $tag]
            historyWait -acc $SA -chat $SB -thread "" -limit 50
            selfPageBack $SA $tag
            set paged [tagged $SA $SA $tag]
            # Jump to the start of the day in Saved messages, as a date
            # picker does (goto, remote).
            set day [expr {[clock seconds] - 3600}]
            catch {call message goto -acc $SA -chat $SA -date [expr {$day * 1000000}] -source remote -limit 50}
            set jumped [tagged $SA $SA $tag]
            foreach {n v} [list dev1 $dev1 afterCatchup $afterCatchup paged $paged jumped $jumped] {
                puts "self-chat $n: $v"
            }
            set leaked [lmap b $jumped { if {[string match "$tag note *" $b]} continue; set b }]
            list [llength [lsearch -all $jumped "$tag note *"]] $leaked
        } -result {3 {}}


    variable TWIN ""

    proc twinUp {} {
        variable HOST
        variable TWIN
        set TWIN [tacky_client [namespace current]::devtwo -username selfa \
            -password selfapass -host $HOST -resource devtwo -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $TWIN connect
        waitUntil {[jid resource [$TWIN cget -jid]] ne "" && [$TWIN conn isReady]} 20000
        settle 2000
    }

    proc twinRows {chat} {
        variable TWIN
        lmap m [dict get [$TWIN message messagestore get latest $chat 500] messages] {
            ::test::helpers::msgText $m
        }
    }

    proc rowsBrief {acc chat tag} {
        lmap m [rows $acc $chat] {
            set b [::test::helpers::msgText $m]
            if {![string match "$tag*" $b] && ![string match "*$tag*" [dict getdef $m body ""]]} continue
            list [dict get $m from_jid] $b [dict getdef $m encryption ""]
        }
    }

    test selfchat-int-omemo-two-devices-never-in-saved-messages \
        {issue #71 with OMEMO on (the default) and two devices of the account live: no message of the peer chat lands in Saved messages on either device, nor on a third that catches up} \
        -constraints withServer \
        -setup {
            server_tacky
            ::test::selfchat_int::acct $::test::selfchat_int::SA
            ::test::selfchat_int::acct $::test::selfchat_int::SB
            wait_events [list \
                [list message <CatchupDone> -acc $::test::selfchat_int::SA -jid ""] \
                [list message <CatchupDone> -acc $::test::selfchat_int::SB -jid ""]] 20000
            ::test::selfchat_int::twinUp
        } \
        -cleanup {
            catch {$::test::selfchat_int::TWIN destroy}
            set ::test::selfchat_int::TWIN ""
            ::test::selfchat_int::cleanup
        } \
        -body {
            variable SA
            variable SB
            variable TWIN
            set tag "om[clock microseconds]"
            for {set i 1} {$i <= 2} {incr i} {
                tacky message send -acc $SA -chat $SA -body "$tag note $i"
                waitUntil {[has $SA $SA "$tag note $i"]}
            }
            for {set i 1} {$i <= 3} {incr i} {
                tacky message send -acc $SB -chat $SA -body "$tag peer $i"
                waitUntil {[has $SA $SB "$tag peer $i"]}
                $TWIN message send -chat $SB -body "$tag twin $i"
                waitUntil {[has $SB $SA "$tag twin $i"]}
                tacky message send -acc $SA -chat $SB -body "$tag reply $i"
                waitUntil {[has $SB $SA "$tag reply $i"]}
            }
            settle 2000
            historyWait -acc $SA -chat $SA -thread "" -limit 50
            selfPageBack $SA $tag
            set d1 [rowsBrief $SA $SA $tag]
            set d1peer [rowsBrief $SA $SB $tag]
            set d2 [lsearch -all -inline [twinRows $SA] "$tag*"]
            puts "dev1 self: $d1"
            puts "dev1 peer: $d1peer"
            puts "twin self: $d2"
            puts "raw with=$SA: [rawSelf $SA $tag]"

            catch {$TWIN destroy}
            set TWIN ""
            cleanup
            server_tacky
            acct $SA
            wait_events [list [list message <CatchupDone> -acc $SA -jid ""]] 20000
            historyWait -acc $SA -chat $SB -thread "" -limit 50
            selfPageBack $SA $tag
            set d3 [rowsBrief $SA $SA $tag]
            puts "dev3 self: $d3"
            set leaked {}
            foreach r [concat $d1 $d3] {
                if {[lindex $r 0] ne $SA || ![string match "* note *" [lindex $r 1]]} { lappend leaked $r }
            }
            foreach b $d2 { if {![string match "* note *" $b]} { lappend leaked [list twin $b] } }
            set leaked
        } -result {}

}
