# A room whose messages use XEP-0201 threads, read as a threaded view reads
# it (since 1.4.0): `message threads -general 1` lists each thread with its
# title, newest message, unread and recent counts, and the messages in no
# thread as the row of thread ""; `history -general 1` pages those alone;
# `mark_own_read -thread` reads one thread. Three threads and messages in
# none, sent by one occupant and read by another live, then by a third
# account that joins later and reads them from the room's archive. A
# thread's title comes from a <subject/> sent in the thread (with a body: an
# ordinary message every client keeps; subject-only with a <thread/>:
# ejabberd relays it as a message, not a subject change), else from its
# first message.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::muc_threads_int {

    variable HOST "example.local"
    variable TIMEOUT 15000

    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable ROOM "threadstest@conference.example.local"
    variable CHAT "threadstest@conference.example.local?join"

    variable _awaitCounter 0

    # Register a listener, run $script (its last arg), and return the event's
    # argument list once it fires. Errors on timeout.
    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set listenerArgs [lrange $args 0 end-1]
        set var [namespace current]::_await_[incr [namespace current]::_awaitCounter]
        set $var ""
        set tag [tacky listen {*}$listenerArgs [list apply {{var argsL} {
            set $var $argsL
        }} $var]]
        uplevel 1 $script
        try {
            wait_var $var $TIMEOUT
        } on error {msg} {
            tacky unlisten $tag
            error "awaitEvent timeout waiting for [lrange $listenerArgs 0 1]: $msg"
        }
        tacky unlisten $tag
        return [set $var]
    }

    proc joinRoom {acc nick {unlock 0} {history {}}} {
        variable ROOM
        variable TIMEOUT
        set ev [awaitEvent muc <Joined> -acc $acc -jid $ROOM {
            [tacky client $acc] muc join -jid $ROOM -nick $nick {*}$history
        }]
        if {$unlock} {
            set done [namespace current]::_unlock_[incr [namespace current]::_awaitCounter]
            set $done 0
            [tacky client $acc] muc create_instant -jid $ROOM \
                -command [list apply {{dv args} { set $dv 1 }} $done]
            wait_var $done $TIMEOUT
        }
        return $ev
    }

    proc bringUp {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable ROOM
        variable CHAT
        # A room of its own for each case: MongooseIM and Openfire keep a
        # room's archive after the room is gone, so a room the earlier case
        # left would hand its six messages to this one's archive reader.
        set ROOM "threadstest-[clock milliseconds]@conference.$HOST"
        set CHAT "$ROOM?join"
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
            {message <CatchupDone> -acc juliet@example.local -jid ""}
        }
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    # Juliet's messages: General twice, thread `routes` named by a subject
    # with a body, `gear` by a subject-only message in it, `photos` by its
    # first message. $wait: the account whose <New> each send waits for.
    proc post {wait} {
        variable JULIET
        variable ROOM
        variable CHAT
        set j [tacky client $JULIET]
        # Juliet's own sends are waited for on the room's echo (<Confirmed>):
        # archived, then, before another account asks the archive.
        set send {{wait body args} {
            set ev [expr {$wait eq $::test::muc_threads_int::JULIET ? "<Confirmed>" : "<New>"}]
            awaitEvent message $ev -acc $wait -jid $::test::muc_threads_int::CHAT {
                [tacky client $::test::muc_threads_int::JULIET] message send \
                    -chat $::test::muc_threads_int::CHAT -body $body {*}$args
            }
        } ::test::muc_threads_int}
        apply $send $wait "hello everyone"
        awaitEvent message <New> -acc $wait -jid $CHAT {
            $j write [j message -to $ROOM -type groupchat -id [new_wire_id] {
                j body -body "Juliet created the topic Routes"
                j subject -body "Routes"
                j thread -body routes
                j origin-id -ns urn:xmpp:sid:0 -id [new_wire_id]
            }]
        }
        apply $send $wait "the north ridge is open" -thread routes
        apply $send $wait "which tent?" -thread gear
        awaitEvent message <Threads> -acc $wait -jid $CHAT {
            $j write [j message -to $ROOM -type groupchat -id [new_wire_id] {
                j subject -body "Gear"
                j thread -body gear
            }]
        }
        apply $send $wait "summit at dawn" -thread photos
        apply $send $wait "see you all saturday"
    }

    # {thread title count unread last-body} of each row, newest activity first.
    proc threadsOf {acc} {
        variable CHAT
        lmap t [[tacky client $acc] message threads -chat $CHAT -general 1] {
            list [dict get $t thread] [dict get $t title] [dict get $t count] \
                [dict get $t unread] [::test::helpers::msgText [dict get $t last]]
        }
    }

    proc historyOf {acc args} {
        variable CHAT
        set var [namespace current]::_hist_[incr [namespace current]::_awaitCounter]
        set $var ""
        [tacky client $acc] message history -chat $CHAT -limit 20 {*}$args \
            -command [list apply {{var r} { set $var $r }} $var]
        wait_var $var 15000
        lmap m [set $var] { ::test::helpers::msgText $m }
    }

    test muc-int-threads-live \
        {an occupant reads a room's three threads and its messages in none as a threaded view does: titles, counts, unread, General's page, one thread read} \
        -constraints withServer \
        -setup { ::test::muc_threads_int::bringUp
                 ::test::muc_threads_int::joinRoom $::test::muc_threads_int::JULIET juliet 1
                 ::test::muc_threads_int::joinRoom $::test::muc_threads_int::ROMEO romeo } \
        -cleanup { ::test::muc_threads_int::cleanup } \
        -body {
            variable ROMEO
            variable ROOM
            variable CHAT
            post $ROMEO
            set before [threadsOf $ROMEO]
            set general [historyOf $ROMEO -general 1]
            set routes [historyOf $ROMEO -thread routes]
            set r [tacky client $ROMEO]
            set newest ""
            foreach t [$r message threads -chat $CHAT] {
                if {[dict get $t thread] eq "routes"} { set newest [dict get $t last id] }
            }
            awaitEvent message <Threads> -acc $ROMEO -jid $CHAT {
                $r message mark_own_read -chat $CHAT -thread routes -id $newest
            }
            set unread [lmap t [threadsOf $ROMEO] { lindex $t 3 }]
            list $before $general $routes $unread \
                [dict get [$r message own_read -chat $CHAT] unread] \
                [$r muc get_subject -jid $ROOM]
        } -result {{{{} {} 2 2 {see you all saturday}} {photos {summit at dawn} 1 1 {summit at dawn}} {gear Gear 1 1 {which tent?}} {routes Routes 2 2 {the north ridge is open}}} {{hello everyone} {see you all saturday}} {{Juliet created the topic Routes} {the north ridge is open}} {2 1 1 0} 4 {}}

    test muc-int-threads-from-the-archive \
        {an account joining later reads the threads from the room's archive: each thread with its count, titled by the subject sent with a body, else by its first message} \
        -constraints withServer \
        -setup { ::test::muc_threads_int::bringUp
                 ::test::muc_threads_int::joinRoom $::test::muc_threads_int::JULIET juliet 1 } \
        -cleanup { ::test::muc_threads_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable CHAT
            # Juliet's own sends: each confirmed (archived) before Romeo asks.
            post $JULIET
            awaitEvent message <CatchupDone> -acc $ROMEO -jid $CHAT {
                [tacky client $ROMEO] muc join -jid $ROOM -nick romeo -history {maxstanzas 0}
            }
            # The subject-only message in `gear` is in ejabberd's archive (its
            # title Gear), not in Prosody's, which keeps messages with a body
            # (its title its first message's words).
            lmap t [threadsOf $ROMEO] {
                lassign $t thread title count
                if {$thread eq "gear" && $title in {Gear {which tent?}}} { set title gear-ok }
                list $thread $title $count
            }
        } -result {{{} {} 2} {photos {summit at dawn} 1} {gear gear-ok 1} {routes Routes 2}}

    # A reply in a thread corrected (XEP-0308), as a bot appends its timing
    # to its answer: the account that reads the room from the archive later
    # gets one row in the thread, with the corrected words, and the thread
    # counts one reply (the 1.4.0-rc6 report: the thread view showed the
    # answer twice, the original and a second bubble with the corrected
    # words, for the replies the archive gave).
    # Not on MongooseIM: its rooms stamp no occupant ids (XEP-0421), so a
    # correction read from the archive is tied to no proven author and is
    # not applied (as test_muc_edit.tcl's), and the reply stays as sent.
    test muc-int-threads-a-corrected-reply-from-the-archive \
        {a corrected reply in a thread, read from the room's archive, is one row with the corrected words} \
        -constraints {withServer && notMongoose} \
        -setup { ::test::muc_threads_int::bringUp
                 ::test::muc_threads_int::joinRoom $::test::muc_threads_int::JULIET juliet 1 } \
        -cleanup { ::test::muc_threads_int::cleanup } \
        -body {
            variable ROMEO
            variable JULIET
            variable ROOM
            variable CHAT
            set j [tacky client $JULIET]
            # Each send's own <Confirmed> with its stanza-id (server_room_send):
            # the next one on the chat may be the ack's, or the root's again.
            set root [server_room_send $JULIET $CHAT -body "is it in rc6?"]
            set thread [dict get [$j message thread_id -chat $CHAT \
                -id [dict get $root -id]] thread]
            set reply [server_room_send $JULIET $CHAT -body "yes, it is" -thread $thread]
            $j message edit -chat $CHAT -id [dict get $reply -id] \
                -body "yes, it is\n— 39s, 3 steps"
            # The correction's echo: archived before Romeo asks.
            set v [namespace current]::_settle_[incr [namespace current]::_awaitCounter]
            after 2000 [list set $v 1]
            vwait $v
            awaitEvent message <CatchupDone> -acc $ROMEO -jid $CHAT {
                [tacky client $ROMEO] muc join -jid $ROOM -nick romeo -history {maxstanzas 0}
            }
            set count ""
            foreach t [[tacky client $ROMEO] message threads -chat $CHAT] {
                if {[dict get $t thread] eq $thread} { set count [dict get $t count] }
            }
            list $thread [historyOf $ROMEO -thread $thread] $count
        } -match glob -result [list ?* [list "yes, it is\n— 39s, 3 steps"] 1]
}

cleanupTests
