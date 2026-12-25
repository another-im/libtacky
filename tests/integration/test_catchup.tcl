# The account catch-up against a real archive: a backlog that piled up while
# the account was away comes back whole, in order, and in few pages.
#
# The forward walk (message.tcl DoCatchup, OnCatchup) asks ForwardPageMax
# (250) a page and the next page as soon as a page's <fin/> names the
# cursor, before that page is processed; the page is stored in one commit.
# ejabberd answers 250 a page, Prosody its max_archive_query_results (50 by
# default), so the page bound is ejabberd's alone. What the walk costs in
# time is measured by hand, not here (ROBOTS.md: bounds, not the clock):
# on this rig 2,000 missed messages took 40 pages and 6.2 s behind 100 ms
# of added round trip before the change, 8 pages and 1.8 s after.
#
# The recipient, search6a, is an account no other suite signs in to, so its
# archive holds this suite's messages alone.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::catchup_int {

    variable HOST example.local
    variable TIMEOUT 60000
    variable ME search6a@example.local
    variable SENDERS {juliet romeo test}
    # Per sender: 3 x 200 = 600 missed messages, three pages of 250.
    variable EACH 200

    proc pass {user} { return ${user}pass }

    # Every sender's stream answers a ping once what it wrote before the
    # ping is through: the server handles one stream's stanzas in order,
    # so by then each message is archived.
    proc flushSenders {} {
        variable HOST
        variable SENDERS
        variable TIMEOUT
        set ::test::catchup_int::pinged 0
        foreach u $SENDERS {
            [tacky client $u@$HOST] iq request -type get -to $HOST \
                -payload [j ping -ns urn:xmpp:ping] \
                -command {apply {{args} { incr ::test::catchup_int::pinged }}}
        }
        wait_value ::test::catchup_int::pinged [llength $SENDERS] $TIMEOUT
    }

    # Until the server has ended $full's session: a disco#info from juliet
    # to that resource answered with an error (RFC 6120 10.5.3.2). A message
    # written while the session is still closing goes into it, and Openfire
    # then routes and archives it once more.
    proc gone {full} {
        variable HOST
        variable TIMEOUT
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while 1 {
            set ::test::catchup_int::answer ""
            [tacky client juliet@$HOST] iq request -type get -to $full \
                -payload [j query -ns http://jabber.org/protocol/disco#info] \
                -command {apply {{st} {
                    set ::test::catchup_int::answer [xsearch $st -get @type]
                }}}
            # Asked while the session closes, the question may go into it and
            # never be answered (Openfire 5.1.2, 2026-12-25): asked again.
            catch {wait_var ::test::catchup_int::answer 2000}
            if {$::test::catchup_int::answer eq "error"} return
            if {[clock milliseconds] > $deadline} { error "$full still answers" }
            after 200 {set ::test::catchup_int::tick 1}
            vwait ::test::catchup_int::tick
        }
    }

    # The senders signed in; the recipient holding one stored message (the
    # anchor the forward walk continues after), then signed out while the
    # backlog is sent.
    # Put behind the words of the backlog's lines ({}, or a case's own).
    variable Mark ""
    proc setup {} {
        variable HOST
        variable Mark
        variable ME
        variable SENDERS
        variable EACH
        variable TIMEOUT
        server_tacky
        set waits {}
        foreach u $SENDERS {
            tacky account add -acc $u@$HOST -password [pass $u] -domain $HOST -username $u
            tacky account enable -acc $u@$HOST
            lappend waits [list message <CatchupDone> -acc $u@$HOST -jid ""]
        }
        wait_events $waits $TIMEOUT
        [tacky client juliet@$HOST] conn writeImmediate [j message -type chat -to $ME {
            j body -body anchor
        }]
        flushSenders
        tacky account add -acc $ME -password search6apass -domain $HOST -username search6a
        tacky account enable -acc $ME
        wait_events [list [list message <CatchupDone> -acc $ME -jid ""]] $TIMEOUT
        # What the chats count unread before the backlog, earlier suites' too.
        variable UnreadBefore {}
        foreach u $SENDERS {
            dict set UnreadBefore $u [[tacky client $ME] message messagestore unreadCount $u@$HOST]
        }
        set full [[tacky client $ME] cget -jid]
        tacky account disable -acc $ME
        gone $full
        for {set i 0} {$i < $EACH} {incr i} {
            foreach u $SENDERS {
                [tacky client $u@$HOST] conn writeImmediate [j message -type chat -to $ME {
                    j body -body "$u $i$Mark"
                }]
            }
        }
        flushSenders
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    # A sender signed in and 30 messages from it to the recipient, which is
    # signed out (Prosody keeps them in its offline store too); the
    # recipient's store is fresh, this run's, so it has no archive
    # position: its first sign-in takes the first walk.
    proc setupFresh {} {
        variable HOST
        variable ME
        variable TIMEOUT
        server_tacky
        tacky account add -acc romeo@$HOST -password [pass romeo] -domain $HOST -username romeo
        tacky account enable -acc romeo@$HOST
        wait_events [list [list message <CatchupDone> -acc romeo@$HOST -jid ""]] $TIMEOUT
        set tag fresh-[clock milliseconds]
        for {set i 0} {$i < 30} {incr i} {
            [tacky client romeo@$HOST] conn writeImmediate [j message -type chat -to $ME {
                j body -body "fresh $i $tag"
            }]
        }
        set ::test::catchup_int::pinged 0
        [tacky client romeo@$HOST] iq request -type get -to $HOST \
            -payload [j ping -ns urn:xmpp:ping] \
            -command {apply {{args} { incr ::test::catchup_int::pinged }}}
        wait_value ::test::catchup_int::pinged 1 $TIMEOUT
        set ::test::catchup_int::freshTag $tag
        tacky account add -acc $ME -password search6apass -domain $HOST -username search6a
    }

    # Sign the recipient back in and wait for the walk: {count pages}, the
    # rows it stored and the archive queries it took.
    proc comeBack {} {
        variable ME
        variable TIMEOUT
        set ::test::catchup_int::pages 0
        set ::test::catchup_int::done ""
        set ::test::catchup_int::settled 0
        set q [tacky listen mam <QueryEnd> -acc $ME \
            {apply {{ev} { incr ::test::catchup_int::pages }}}]
        # The count kept and the end flagged apart: a walk that stored
        # nothing ends with -count 0, which is no wait's "done" (until
        # 2026-10-26 such a run looked like one that never ended).
        set d [tacky listen message <CatchupDone> -acc $ME -jid "" \
            {apply {{ev} {
                set ::test::catchup_int::done [dict get $ev -count]
                set ::test::catchup_int::settled 1
            }}}]
        tacky account enable -acc $ME
        try {
            wait_var ::test::catchup_int::settled $TIMEOUT
        } finally {
            tacky unlisten $q
            tacky unlisten $d
        }
        list $::test::catchup_int::done $::test::catchup_int::pages
    }

    set common {
        -setup { ::test::catchup_int::setup }
        -cleanup { ::test::catchup_int::cleanup }
    }

    # What the person has once nothing has moved for ten seconds: for each
    # sender of $want (user {body ...}) whether its chat holds those lines,
    # once, in that order, with no hole cutting the page, and how many it
    # counts unread; {} for a chat as it should be.
    proc whatIsHeld {want unread} {
        variable ME
        variable HOST
        variable TIMEOUT
        set c [tacky client $ME]
        set seen ""
        set still 0
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while {$still < 10 && [clock milliseconds] < $deadline} {
            set now {}
            foreach u [dict keys $want] {
                lappend now [llength [dict get [$c message messagestore get latest $u@$HOST 1000] messages]]
            }
            set still [expr {$now eq $seen ? $still + 1 : 0}]
            set seen $now
            after 1000 {set ::test::catchup_int::tick 1}
            vwait ::test::catchup_int::tick
        }
        set bad {}
        dict for {u lines} $want {
            set page [$c message messagestore get latest $u@$HOST 1000]
            set held [dict get $page messages]
            # Two roads, the archive's newest page and the offline store, and
            # stamps by the millisecond (anotherim-server's Openfire): a line
            # that came live after the page began within its millisecond
            # stands behind it. Lines of one millisecond are taken in the
            # order sent, here alone.
            if {[info exists ::env(XMPP_OPENFIRE_OURS)]} {
                set held [lsort -command [list apply {{lines a b} {
                    set d [expr {[dict get $a timestamp] / 1000 - [dict get $b timestamp] / 1000}]
                    if {$d} { return [expr {$d > 0 ? 1 : -1}] }
                    expr {[lsearch -exact $lines [::test::helpers::msgText $a]] - [lsearch -exact $lines [::test::helpers::msgText $b]]}
                }} $lines] $held]
            }
            set all [lmap m $held { ::test::helpers::msgText $m }]
            set got [lmap b $all { if {$b ni $lines} continue; set b }]
            if {$got ne $lines} {
                set at 0
                while {[lindex $got $at] eq [lindex $lines $at]} { incr at }
                lappend bad [list $u [llength $got] of [llength $lines] once [llength [lsort -unique $got]] \
                    differs $at got [lrange $got $at $at+3]]
            }
            # A hole below what is shown is a fresh account's older history.
            if {[dict exists $unread $u] && [dict getdef $page bounded 0]} { lappend bad [list $u bounded] }
            set n [$c message messagestore unreadCount $u@$HOST]
            if {[dict exists $unread $u] && $n != [dict get $unread $u]} { lappend bad [list $u unread $n] }
        }
        return $bad
    }
    # <New>s told more than once for one line since [arm].
    proc arm {} {
        variable ME
        variable Told {}
        set ::test::catchup_int::NewTag [tacky listen message <New> -acc $ME {apply {{ev} {
            lappend ::test::catchup_int::Told [::test::helpers::msgText [dict get $ev -message]]
        }}}]
    }
    proc toldTwice {} {
        variable Told
        set n {}
        foreach b $Told { dict incr n $b }
        dict filter $n script {k v} { expr {$v > 1} }
    }
    proc again {} {
        variable ME
        variable HOST
        variable TIMEOUT
        if {"juliet@$HOST" ni [tacky account list]} {
            tacky account add -acc juliet@$HOST -password [pass juliet] -domain $HOST -username juliet
            tacky account enable -acc juliet@$HOST
            wait_events [list [list message <CatchupDone> -acc juliet@$HOST -jid ""]] $TIMEOUT
        }
        set full [[tacky client $ME] cget -jid]
        tacky account disable -acc $ME
        gone $full
        comeBack
    }

    # A server with an offline store of its own (anotherim-server's Openfire)
    # hands what was missed over live, at the presence, and the walk stores
    # none of it: the cases that count the walk's rows are for the others,
    # the two here for every one.
    ::tcltest::testConstraint walkBringsAll [expr {![info exists ::env(XMPP_OPENFIRE_OURS)]}]

    test catchup-int-backlog-comes-back-whole-and-in-order \
        {a backlog of 600 messages from three contacts, sent while the account was away, is stored whole by the forward walk, each chat in the order it was sent} \
        {*}$common -constraints {withServer walkBringsAll} -body {
            variable ME
            variable HOST
            variable SENDERS
            variable EACH
            lassign [comeBack] count
            set inOrder {}
            foreach u $SENDERS {
                set bodies {}
                foreach m [dict get [[tacky client $ME] message messagestore get latest $u@$HOST 1000] messages] {
                    lappend bodies [::test::helpers::msgText $m]
                }
                if {$u eq "juliet"} { set bodies [lrange $bodies 1 end] }
                set want {}
                for {set i 0} {$i < $EACH} {incr i} { lappend want "$u $i" }
                lappend inOrder [expr {$bodies eq $want}]
            }
            list $count $inOrder
        } -result {600 {1 1 1}}

    # The same with the first walk started at once (FirstWalkWaitMs 0, as
    # the in-process fixtures run): on Prosody the first walk's query then
    # went out right behind the bind's presence, the stream was closed a
    # moment later with that presence unacknowledged, and the next
    # session replayed it at its head -- Prosody, seeing an initial presence
    # from a session that had not asked the archive, handed it the whole
    # offline store live, and the walk stored none of the 600 (2026-10-26).
    # A fresh session now asks the archive before its presence and does not
    # replay a dead session's broadcast presence.
    test catchup-int-backlog-after-an-immediate-first-walk \
        {with the first walk started at once, the backlog still comes back whole, by the walk} \
        -setup {
            set ::tacky_message::FirstWalkWaitMs 0
            ::test::catchup_int::setup
        } -cleanup {
            ::test::catchup_int::cleanup
            set ::tacky_message::FirstWalkWaitMs 3000
        } -constraints {withServer walkBringsAll} -body {
            lindex [comeBack] 0
        } -result 600

    # A brand-new account (no archive position in the store): its first
    # walk's page waits for the bookmarks' answer (FirstWalkWaitMs), and
    # until 2026-10-26 the query waited with it while the initial presence
    # went out at the bind -- Prosody then handed the session its offline
    # store live, ahead of the walk. The query now goes at the <Ready>,
    # ahead of the presence (message.tcl FirstWalk): every missed message
    # is the walk's, none comes live as a <New>.
    test catchup-int-fresh-account-walk-before-presence \
        {a fresh account whose first walk waits for the bookmarks still asks the archive before its initial presence: the offline backlog comes by the walk, none of it live} \
        -setup {
            set ::tacky_message::FirstWalkWaitMs 3000
            ::test::catchup_int::setupFresh
        } -cleanup {
            ::test::catchup_int::cleanup
        } -constraints {withServer walkBringsAll} -body {
            variable ME
            variable HOST
            set c [tacky client $ME]
            # The wire, from the client's side (the server's log is lossy).
            # The whole walk of what the cases above left, its bursts read
            # in overlapping pages on Openfire (mam.tcl PageEdge).
            $c conn console_backlog 40000
            comeBack
            after 1000 {set ::test::catchup_int::tick 1}
            vwait ::test::catchup_int::tick
            set tag $::test::catchup_int::freshTag
            set live 0
            set firstQuery ""
            set firstPresence ""
            set i 0
            foreach e [$c conn console 1] {
                incr i
                set xml [dict get $e xml]
                set out [string match out* [dict get $e dir]]
                if {!$out && [string match "*$tag*" $xml] && ![string match *urn:xmpp:mam:2* $xml]} {
                    incr live
                }
                if {$out && $firstQuery eq "" && [string match "*<query*urn:xmpp:mam:2*" $xml]} {
                    set firstQuery $i
                }
                if {$out && $firstPresence eq "" && [string match "<presence*" $xml]
                        && ![string match "*<presence*to=*" $xml]} {
                    set firstPresence $i
                }
            }
            set stored 0
            foreach m [dict get [$c message messagestore get latest romeo@$HOST 1000] messages] {
                if {[string match "fresh * $tag" [::test::helpers::msgText $m]]} { incr stored }
            }
            list $live [expr {$firstQuery ne "" && $firstPresence ne "" && $firstQuery < $firstPresence}] $stored
        } -result {0 1 30}

    # The presence goes in the same turn as the <Ready>, right behind the
    # query (client.tcl InitialPresence): by the account's <State>
    # connected both are on the wire, the query first, so the session is
    # reachable at its bare JID from the first moment a host can act on it.
    # From 2026-10-26 to 2026-10-27 a fresh account's walk held the
    # presence until the bookmarks fetch answered, and a call proposed at
    # connected (test_calls.tcl) went to the archive and never rang on
    # either rig.
    test catchup-int-fresh-account-is-available-at-connected \
        {a fresh account's first query and its initial presence are both written, in that order, by the time its connection says connected} \
        -setup {
            set ::tacky_message::FirstWalkWaitMs 3000
            ::test::catchup_int::setupFresh
        } -cleanup {
            ::test::catchup_int::cleanup
        } -constraints withServer -body {
            variable ME
            variable TIMEOUT
            set c [tacky client $ME]
            $c conn console_backlog 4000
            tacky account enable -acc $ME
            wait_events [list [list conn <State> -acc $ME -state connected]] $TIMEOUT
            set firstQuery ""
            set firstPresence ""
            set i 0
            foreach e [$c conn console 1] {
                incr i
                if {![string match out* [dict get $e dir]]} continue
                set xml [dict get $e xml]
                if {$firstQuery eq "" && [string match "*<query*urn:xmpp:mam:2*" $xml]} {
                    set firstQuery $i
                }
                if {$firstPresence eq "" && [string match "<presence*" $xml]
                        && ![string match "*<presence*to=*" $xml]} {
                    set firstPresence $i
                }
            }
            list [expr {$firstQuery ne ""}] [expr {$firstPresence ne ""}] \
                [expr {$firstQuery ne "" && $firstPresence ne "" && $firstQuery < $firstPresence}]
        } -result {1 1 1}

    # The walk after the peek starts from the newest stored row
    # ReorderMarginUs (10 s) below the anchor, not from the anchor (since
    # 1.2.14, message.tcl DoCatchup `reorder`), and re-reads what lies
    # between. The cases above leave their own 600 in search6a's archive a
    # few seconds before this setup's anchor, and the setup's first walk
    # stores them, so with the margin the walk re-read some 600 of them as
    # duplicates first: 6 or 7 pages, not the page bound this case is
    # about (run alone it passed). The setup's stream drops seconds after
    # its walk stored the anchor, well within the margin, so the re-read
    # stays even with the moment the drop stores (ReorderSettled, since
    # 1.3.0). The margin is off here; its re-read and its skip are the
    # unit suite's (test_message.tcl, the reorder cursor cases).
    test catchup-int-backlog-in-big-pages \
        {on ejabberd, which answers 250 a page, the walk takes the 600 missed messages in at most four pages} \
        -setup {
            set ::test::catchup_int::margin $::tacky_message::ReorderMarginUs
            set ::tacky_message::ReorderMarginUs 0
            ::test::catchup_int::setup
        } -cleanup {
            ::test::catchup_int::cleanup
            set ::tacky_message::ReorderMarginUs $::test::catchup_int::margin
        } -constraints {withServer notProsody walkBringsAll} -body {
            lassign [comeBack] count pages
            # Openfire's, stamped by the millisecond, are followed from
            # further inside each (mam.tcl PageEdge): in a burst, twice the
            # pages at most.
            set most [expr {$::env(TACKY_SERVER) eq "openfire" ? 6 : 4}]
            list $count [expr {$pages <= $most ? "at most 4" : $pages}]
        } -result {600 {at most 4}}

    # Openfire puts no stanza-id on a live one-to-one message, so one whose
    # sender gave it no id names nothing its archive copy could be known by
    # (messages with an id: test_message.tcl's Openfire cases). The two "ok"
    # are two messages, written in one go.
    test catchup-int-messages-with-no-id-are-stored-once-each \
        {messages with no id, two of them equal, received live and read again from the archive at the next sign-in are one row each, and so are those sent while the account was away} \
        -setup {
            ::test::catchup_int::setupFresh
        } -cleanup {
            ::test::catchup_int::cleanup
        } -constraints withServer -body {
            variable ME
            variable HOST
            variable TIMEOUT
            comeBack
            set tag $::test::catchup_int::freshTag
            tacky account add -acc juliet@$HOST -password [pass juliet] -domain $HOST -username juliet
            tacky account enable -acc juliet@$HOST
            wait_events [list [list message <CatchupDone> -acc juliet@$HOST -jid ""]] $TIMEOUT
            set texts [list "one $tag" "ok $tag" "ok $tag" "two $tag"]
            set write {{texts} {
                foreach b $texts {
                    [tacky client romeo@example.local] conn writeImmediate \
                        [j message -type chat -to search6a@example.local { j body -body $b }]
                }
                wait_call [tacky client romeo@example.local] iq request -type get \
                    -to example.local -payload [j ping -ns urn:xmpp:ping]
                after 1000 {set ::test::catchup_int::tick 1}
                vwait ::test::catchup_int::tick
            }}
            set rows {{tag} {
                set n {}
                foreach m [dict get [[tacky client search6a@example.local] message messagestore \
                        get latest romeo@example.local 1000] messages] {
                    set t [::test::helpers::msgText $m]
                    if {[string match "fresh *" $t] || ![string match "* $tag" $t]} continue
                    dict incr n [lindex $t 0]
                }
                lsort -stride 2 $n
            }}
            apply $write $texts
            set out [list [apply $rows $tag]]
            set full [[tacky client $ME] cget -jid]
            tacky account disable -acc $ME
            gone $full
            apply $write $texts
            comeBack
            after 2000 {set ::test::catchup_int::tick 1}
            vwait ::test::catchup_int::tick
            lappend out [apply $rows $tag]
        } -result {{ok 2 one 1 two 1} {ok 4 one 2 two 2}}

    # Last of the suite: a fresh store's first walk reads what the cases
    # before left, and the lines the others count would meet these.
    test catchup-int-the-person-has-the-backlog \
        {the 600 missed messages, whoever brings them (the walk, or the server's offline store live): each chat holds its 200, once, in order, with no hole and counted unread, no line told twice; the same after the next sign-in} \
        -setup {
            set ::test::catchup_int::Mark " [clock milliseconds]"
            ::test::catchup_int::setup
        } -cleanup { ::test::catchup_int::cleanup } \
        -constraints withServer -body {
            variable SENDERS
            variable EACH
            variable UnreadBefore
            variable Mark
            set want {}
            set unread {}
            foreach u $SENDERS {
                for {set i 0} {$i < $EACH} {incr i} { dict lappend want $u "$u $i$Mark" }
                dict set unread $u [expr {$EACH + [dict get $UnreadBefore $u]}]
            }
            arm
            comeBack
            set first [whatIsHeld $want $unread]
            again
            list $first [whatIsHeld $want $unread] [toldTwice]
        } -result {{} {} {}}

    test catchup-int-the-person-has-the-backlog-on-a-fresh-account \
        {a fresh account's missed messages, whoever brings them: held once, in order, none told twice; the same after the next sign-in} \
        -setup { ::test::catchup_int::setupFresh } -cleanup { ::test::catchup_int::cleanup } \
        -constraints withServer -body {
            set tag $::test::catchup_int::freshTag
            set lines {}
            for {set i 0} {$i < 30} {incr i} { lappend lines "fresh $i $tag" }
            arm
            comeBack
            set first [whatIsHeld [dict create romeo $lines] {}]
            again
            list $first [whatIsHeld [dict create romeo $lines] {}] [toldTwice]
        } -result {{} {} {}}
}
