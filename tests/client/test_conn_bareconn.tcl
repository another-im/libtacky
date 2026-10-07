# What test_conn.tcl and test_conn_peer.tcl leave out of connection.tcl:
# bareconn's close and its connState reader over the recording session, and
# tacky::xmpp::session::online -- LIVENESS.md §9's "is there a network" word -- on
# the real Rust session, where the answer says whether it acted on it.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client
package require tacky::mocksession
package require tacky::fakepeer

proc until {script {timeout 5000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { return 0 }
        set ::_tick_[incr ::_tickn] 0
        after 20 [list set ::_tick_$::_tickn 1]
        vwait ::_tick_$::_tickn
    }
    return 1
}

set bare {
    -setup {
        mocksession::install
        jlog configure -logproc {apply {{msg} {}}}
        set _bdisconnect {}
        bareconn b -ondisconnect {apply {{message} {lappend ::_bdisconnect $message}}}
    }
    -cleanup {
        catch {b destroy}
        jlog configure -logproc ""
        mocksession::uninstall
    }
}

test bareconn-connstate-follows-the-stream {connState reads disconnected, connecting, then connected at ready} \
    {*}$bare -body {
        set s0 [b connState]
        b connect example.com 5222
        set s1 [b connState]
        mocksession::event [mocksession::last] {type ready jid {} resumed 0}
        list $s0 $s1 [b connState] [b isReady]
    } -result {disconnected connecting connected 1}

test bareconn-close-leaves-politely {close tells the session to close the stream and reads disconnected at once} \
    {*}$bare -body {
        b connect example.com 5222
        mocksession::event [mocksession::last] {type ready jid {} resumed 0}
        b close
        list [b connState] [lindex [mocksession::calls [mocksession::last]] end] $_bdisconnect
    } -result {disconnected close {}}

test bareconn-close-before-connect-is-harmless {close on a bareconn that never dialled opens no session} \
    {*}$bare -body {
        b close
        list [b connState] [mocksession::last]
    } -result {disconnected {}}

test bareconn-connect-after-close-dials-again {a closed bareconn can connect again: the second connect is not the no-op a live stream's is} \
    {*}$bare -body {
        b connect example.com 5222
        b close
        mocksession::clear [mocksession::last]
        b connect example.com 5222
        list [b connState] [mocksession::calls [mocksession::last]]
    } -result {connecting {configure connect}}

# -- tacky::xmpp::session::online on the real session ------------------------------

set real {
    -setup {
        jlog configure -logproc {apply {{msg} {}}}
        set _tready {}
    }
    -cleanup {
        catch {c destroy}
        catch {peer destroy}
        jlog configure -logproc ""
    }
}

test session-online-before-connect-only-remembers {with no connection the session keeps the word and says it did nothing} \
    {*}$real -body {
        conn c -host example.com -port 5222 -username me -password pw -resource r
        list [tacky::xmpp::session::online [c Handle] 0] [tacky::xmpp::session::online [c Handle] 1] \
            [c set_online 0]
    } -result {0 0 0}

test session-online-on-a-live-stream-acts {on a connected session going offline is acted on, and coming back online is too} \
    {*}$real -body {
        fakepeer create ::peer
        peer configure -domain 127.0.0.1
        conn c -host 127.0.0.1 -port [peer port] -username me -password secret \
            -resource desk -connect-timeout 5000 -allow-plain 1 \
            -onready {apply {{resumed} {lappend ::_tready $resumed}}}
        c connect
        until {[llength $::_tready] > 0}
        set off [tacky::xmpp::session::online [c Handle] 0]
        set on [tacky::xmpp::session::online [c Handle] 1]
        list $off $on
    } -result {1 1}
