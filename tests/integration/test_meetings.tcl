# Invitations to online meetings (XEP-0483) as cards of the history, on a real
# server: one that waited for its reader, the answers both ways, one taken
# back, and a room's, which a later one reads from the archive.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::meetings_int {

    variable HOST "example.local"
    variable TIMEOUT 20000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable LATE "test@example.local"
    variable _n 0

    proc waitFor {script what} {
        variable TIMEOUT
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} { error "timeout waiting for $what" }
            set v [namespace current]::_tick
            after 100 [list set $v 1]
            vwait $v
        }
    }

    proc bringUp {accs} {
        variable HOST
        set specs {}
        foreach acc $accs {
            set user [lindex [split $acc @] 0]
            set pass [expr {$user eq "test" ? "testpass" : "${user}pass"}]
            tacky account add -acc $acc -password $pass -domain $HOST -username $user
            tacky account enable -acc $acc
            lappend specs [list conn <State> -acc $acc -state connected] \
                [list message <CatchupDone> -acc $acc -jid ""]
        }
        wait_events $specs
    }

    proc joinRoom {acc room nick {unlock 0}} {
        variable TIMEOUT
        set var [namespace current]::_v[incr [namespace current]::_n]
        set $var 0
        set tag [tacky listen muc <Joined> -acc $acc -jid $room [list apply {{v args} { set $v 1 }} $var]]
        [tacky client $acc] muc join -jid $room -nick $nick
        wait_var $var $TIMEOUT
        tacky unlisten $tag
        if {$unlock} {
            set $var 0
            [tacky client $acc] muc create_instant -jid $room -command [list apply {{v args} { set $v 1 }} $var]
            wait_var $var $TIMEOUT
        }
    }

    # The card of the meeting at $url in $acc's $chat, "" for none.
    proc card {acc chat url} {
        foreach m [dict get [[tacky client $acc] message messagestore get latest $chat] messages] {
            if {[dict exists $m meeting] && [dict get $m meeting url] eq $url} { return $m }
        }
        return ""
    }
    proc state {acc chat url} {
        set m [card $acc $chat $url]
        if {$m eq ""} { return "" }
        dict get $m meeting state
    }

    proc url {} {
        variable _n
        return "https://meet.example/int[pid]x[incr _n]"
    }

    test meetings-int-one-that-waited-is-a-card \
        {Romeo invites Juliet while she is away: his row is a card the server has; at her return hers is one, waiting, sealed as his is; her accept, then her leave, are seen on both, and his retract is on hers} \
        -constraints withServer \
        -setup { server_tacky } \
        -cleanup { catch {tacky destroy} } -body {
            variable ROMEO; variable JULIET
            set url [url]
            bringUp [list $ROMEO $JULIET]
            tacky account disable -acc $JULIET
            set id [tacky meetings invite -acc $ROMEO -jid $JULIET -url $url -type jitsi -desc Tea]
            waitFor {[set mine [card $ROMEO $JULIET $url]] ne "" && [dict get $mine server_status] eq ""} "his invitation sent"
            tacky account enable -acc $JULIET
            waitFor {[state $JULIET $ROMEO $url] eq "pending"} "her card"
            set hers [card $JULIET $ROMEO $url]
            set out [list [dict get $mine meeting desc] [dict get $hers meeting desc] [dict get $hers is_outgoing] \
                [expr {[dict get $hers encryption] eq [dict get $mine encryption]}]]
            foreach verb {accept leave} {
                tacky meetings $verb -acc $JULIET -jid $ROMEO -id [dict get $hers meeting id]
                set want [dict get {accept accepted leave left} $verb]
                waitFor {[state $ROMEO $JULIET $url] eq $want && [state $JULIET $ROMEO $url] eq $want} "$want on both"
            }
            tacky meetings retract -acc $ROMEO -jid $JULIET -id $id
            waitFor {[state $JULIET $ROMEO $url] eq "retracted" && [state $ROMEO $JULIET $url] eq "retracted"} "retracted on both"
            set out
        } -result {Tea Tea 0 1}

    test meetings-int-a-rooms-invitation-is-read-from-its-archive \
        {Romeo's invitation in a room is one card with him and with Juliet; one who joins later has it from the room's history or archive, answers it by its id, and hears of its retract} \
        -constraints withServer \
        -setup { server_tacky } \
        -cleanup { catch {tacky destroy} } -body {
            variable ROMEO; variable JULIET; variable LATE
            set url [url]
            set room "meet[pid]@conference.example.local"
            set chat $room?join
            bringUp [list $ROMEO $JULIET $LATE]
            joinRoom $ROMEO $room romeo 1
            joinRoom $JULIET $room juliet
            set id [tacky meetings invite -acc $ROMEO -jid $room -url $url -type galene]
            waitFor {[state $JULIET $chat $url] eq "pending"} "Juliet's card"
            waitFor {[dict get [card $ROMEO $chat $url] server_status] eq ""} "Romeo's own, reflected"
            joinRoom $LATE $room late
            waitFor {[state $LATE $chat $url] eq "pending"} "the late one's card"
            tacky meetings accept -acc $LATE -jid $chat -id [dict get [card $LATE $chat $url] meeting id]
            set late [state $LATE $chat $url]
            tacky meetings retract -acc $ROMEO -jid $chat -id $id
            waitFor {[state $JULIET $chat $url] eq "retracted"} "retracted with Juliet"
            # A room that vouches for no occupant ids (MongooseIM) does not say
            # who wrote what the late one read: a nick alone takes nothing back.
            if {[testConstraint notMongoose]} {
                waitFor {[state $LATE $chat $url] eq "retracted"} "retracted with the late one"
            }
            list $late [state $ROMEO $chat $url] [llength [lmap m \
                [dict get [[tacky client $ROMEO] message messagestore get latest $chat] messages] {
                    if {![dict exists $m meeting]} continue; set m }]]
        } -result {accepted retracted 1}
}

cleanupTests
