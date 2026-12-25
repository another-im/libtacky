# A <stanza-id/> whose `by` is no JID names nothing, and the message that
# carries it is stored as any other.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
set acc user@test.example.com
set common [tacky_env -mock conn -account $acc -extra-setup {
    [$::_client cget -owner] setting set -key messages_from_strangers -value 1
    $::_client conn configure -bound-jid $::acc/res
}]
proc inc {body id args} {
    $::_client conn feed [j message -type chat -id $id -from alice@example.com/phone { j body -body $body; foreach c $args { j #as-is $c } }]
    update
}
proc bodies {{chat alice@example.com}} {
    lmap m [dict get [$::_client message messagestore get latest $chat] messages] { dict getdef $m content body "" }
}
proc sids {{chat alice@example.com}} {
    lmap m [dict get [$::_client message messagestore get latest $chat] messages] { dict getdef $m server_id "" }
}
proc arch {sid us id body args} {
    j result -ns urn:xmpp:mam:2 -id $sid {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [FormatTimestampISO $us]
            j message -type chat -id $id -from alice@example.com/phone -to user@test.example.com {
                j body -body $body; foreach c $args { j #as-is $c }
            }
        }
    }
}
proc now {} { tacky::clock microseconds }

set odd_by {" 5" "a b" "\\" "" "@" "a@b@c/ "}
proc sid_by {by} { j stanza-id -ns urn:xmpp:sid:0 -id x -by $by }
test stanza-id-by-no-jid-live {a chat message with a stanza-id by no JID is stored, without that id} {*}$common -body {
    set n 0
    foreach by $odd_by { inc "m[incr n]" i$n [sid_by $by] }
    list [bodies] [lsort -unique [sids]]
} -result {{m1 m2 m3 m4 m5 m6} {{}}}
test stanza-id-by-no-jid-archive {the same from the archive's page, under the archive's ids} {*}$common -body {
    set n 0
    set us [expr {[now] - 3600000000}]
    tacky_catchup_run [dict create messages [lmap by $odd_by { incr n; arch A$n [incr us 5000000] i$n m$n [sid_by $by] }]]
    list [bodies] [sids]
} -result {{m1 m2 m3 m4 m5 m6} {A1 A2 A3 A4 A5 A6}}
test stanza-id-by-no-jid-room {the same in a room} {*}$common -body {
    set room room@muc.example.com
    $::_client muc join -jid $room -nick me
    $::_client conn feed [j presence -from $room/me { j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member; j status -code 110 } }]
    $::_client conn feed [j message -type groupchat -from $room { j subject }]
    set n 0
    foreach by $odd_by {
        incr n
        $::_client conn feed [j message -type groupchat -id r$n -from $room/bot { j body -body m$n; j #as-is [sid_by $by] }]
    }
    bodies $room?join
} -result {m1 m2 m3 m4 m5 m6}

cleanupTests
