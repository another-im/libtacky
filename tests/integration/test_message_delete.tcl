# `message delete` against a real archive: a message deleted from this
# device's history stays deleted when the account signs in again and its
# catch-up walks the archive over it once more.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::delete_int {

    variable HOST example.local
    variable TIMEOUT 60000
    variable ROMEO romeo@example.local
    variable JULIET juliet@example.local

    proc connect {} {
        variable HOST
        variable TIMEOUT
        server_tacky
        set waits {}
        foreach u {romeo juliet} {
            tacky account add -acc $u@$HOST -password ${u}pass -domain $HOST -username $u
            tacky account enable -acc $u@$HOST
            lappend waits [list message <CatchupDone> -acc $u@$HOST -jid ""]
        }
        wait_events $waits $TIMEOUT
    }

    proc cleanup { } { server_tacky_destroy }

    # romeo's stream answers a ping once what it wrote before is through:
    # the server handles one stream in order, so by then it is archived.
    proc flush {} {
        variable HOST
        variable ROMEO
        variable TIMEOUT
        set ::test::delete_int::pinged 0
        [tacky client $ROMEO] iq request -type get -to $HOST -payload [j ping -ns urn:xmpp:ping] \
            -command {apply {{args} { set ::test::delete_int::pinged 1 }}}
        wait_value ::test::delete_int::pinged 1 $TIMEOUT
    }

    proc send {text} {
        variable ROMEO
        variable JULIET
        [tacky client $ROMEO] conn writeImmediate [j message -type chat -to $JULIET {
            j body -body $text
        }]
    }

    # juliet's stored rows of romeo's chat whose body carries $tag, oldest
    # first: every row, not a page a hole would bound.
    proc tagged {tag} {
        variable ROMEO
        variable JULIET
        set out {}
        foreach r [[tacky client $JULIET] message messagestore rows $ROMEO] {
            if {[dict get $r kind] ne "message"} continue
            if {[string first $tag [dict get $r body]] >= 0} { lappend out $r }
        }
        return $out
    }

    # What follows $tag in each of those rows' body.
    proc suffixes {tag} {
        lmap r [tagged $tag] {
            string range [dict get $r body] [string length $tag]+1 end
        }
    }

    proc waitTagged {tag n} {
        variable TIMEOUT
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while {[llength [tagged $tag]] < $n} {
            if {[clock milliseconds] > $deadline} { error "juliet has [llength [tagged $tag]] of $n rows" }
            after 50 [list set ::test::delete_int::tick 1]
            vwait ::test::delete_int::tick
        }
    }

    # Not on Openfire (`notOpenfire`): a one-to-one message there gets no
    # XEP-0359 stanza-id live, and these carry no id of their own, so
    # nothing names the archive's copy of a row deleted here (nor of any
    # row: 5.1.2's archive also answers each of them twice).
    test delete-int-deleted-row-not-back-after-a-reconnect \
        {messages deleted here, the chat's newest among them, are not brought back by the catch-up of the next sign-in; what came meanwhile is} \
        -constraints {withServer notPlainOpenfire} \
        -setup { ::test::delete_int::connect } \
        -cleanup { ::test::delete_int::cleanup } \
        -body {
            set tag "del[clock microseconds]"
            foreach i {1 2 3} { send "$tag $i" }
            flush
            waitTagged $tag 3
            set rows [tagged $tag]
            set ids [lmap r [lrange $rows 1 2] { dict get $r id }]
            set n [tacky message delete -acc $JULIET -chat $ROMEO -ids $ids]
            set left [suffixes $tag]

            tacky account disable -acc $JULIET
            send "$tag after"
            flush
            set done [expect_events [list [list message <CatchupDone> -acc $JULIET -jid ""]]]
            tacky account enable -acc $JULIET
            wait_expected $done $TIMEOUT
            waitTagged $tag 2
            set caught [suffixes $tag]
            # And a jump into the archive around them pages them again.
            set ::test::delete_int::went 0
            tacky message goto -acc $JULIET -chat $ROMEO -source remote -limit 20 \
                -date [dict get [lindex $rows 0] timestamp] \
                -command {apply {{r} { set ::test::delete_int::went 1 }}} \
                -onerror {apply {{m} { set ::test::delete_int::went "error: $m" }}}
            wait_var ::test::delete_int::went $TIMEOUT
            list $n $left $caught $::test::delete_int::went [suffixes $tag]
        } -result {2 1 {1 after} 1 {1 after}}
}
