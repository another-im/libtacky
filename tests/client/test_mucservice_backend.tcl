# tacky::xmpp::mucservice (tacky/xmpp/mucservice/): round 4, what a gateway
# serving per-account rooms needed -- eviction counting every occupant
# without a session, the backend's own nick and room-own messages on notify
# message, status texts on removals, extra elements in muc#admin answers, the
# backend as the judge (-judge backend), author with the viewer and defer,
# joins held while loading, configure after serve, the host's own disco
# items of the domain, MAM full-text search, pending posts, forget and
# sessions, and the room vCard's extra fields.
source [file join [file dirname [info script]] mucservice_rig.tcl]

set R1 $::ROOM
set ROMEO romeo@example.test/a
set JULIET juliet@example.test/b
set ADM http://jabber.org/protocol/muc#admin

proc q {node} { lindex [dict get $node children] 0 }
proc bodies {nodes} {
    set out {}
    foreach n $nodes { if {[llength [xsearch $n body]]} { lappend out [xsearch $n body -get body] } }
    return $out
}

test mucservice-eviction-counts-every-occupant-without-a-session {with -max-occupants 2 a room showing a moderator and two participants without sessions is over the cap: the least recently active participant leaves, the moderator and a protected member stay} {*}$common -body {
    up -max-occupants 2
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:1 {nick Mod role moderator}
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:2 {nick P2 protected 1}
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:3 {nick P3}
    enter $ROMEO Romeo
    lsort [lmap o [tacky::xmpp::mucservice occupants $::H $R1] { dict get $o nick }]
} -result {Mod P2 Romeo}

cleanupTests
