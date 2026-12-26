# Our other device in a room under a nick of its own (the user changed it
# there, or the two never shared one): its messages are ours on this one --
# outgoing, never unread, never an alert -- by the XEP-0421 occupant id the
# room stamps from our bare JID, or, live, by the real JID the room shows
# for the occupant. Anyone else under our old nick is not us.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set ROOM room@muc.example.com
set NS_MUC_USER http://jabber.org/protocol/muc#user
set NS_OCC urn:xmpp:occupant-id:0

set mod_common [tacky_env -mock conn -account $acc -bound-jid $acc/res -extra-setup {
    [$::_client cget -owner] setting set -key notify_delay_ms -value 0
    set ::alerts {}
    tacky listen notify <Notify> {apply {{ev} { lappend ::alerts [dict get $ev -jid] }}}
}]

# The join's disco#info query, or "".
proc mod_info_query {} {
    set found ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::ROOM
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set found $st
        }
    }
    return $found
}

# The room's disco#info answer: $features, or an error when "error".
proc mod_info_answer {features} {
    set q [mod_info_query]
    if {$features eq "error"} {
        $::_client conn feed [j iq -type error -from $::ROOM -id [xsearch $q -get @id] {
            j error -type wait {
                j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        return
    }
    $::_client conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            foreach f $features { j feature -var $f }
        }
    }]
}

# A room presence from $nick: ours (status 110) when $self, with the
# occupant id $occ and the real JID $real where not "".
proc mod_presence {nick self occ {real ""}} {
    $::_client conn feed [j presence -from $::ROOM/$nick {
        if {$occ ne ""} { j occupant-id -ns $::NS_OCC -id $occ }
        j x -ns $::NS_MUC_USER {
            if {$real ne ""} {
                j item -role participant -affiliation member -jid $real
            } else {
                j item -role participant -affiliation member
            }
            if {$self} { j status -code 110 }
        }
    }]
}

# Join as $nick. $info: the room's features, "error", or "none" to leave
# the disco#info unanswered (the presence first, as a slow answer has it).
proc mod_join {nick occ info {real ""}} {
    $::_client muc join -jid $::ROOM -nick $nick
    if {$info ne "none"} { mod_info_answer $info }
    mod_presence $nick 1 $occ $real
}

# A groupchat message from $nick with the occupant id $occ ("" for none);
# $delay a <delay/> by the room (a join's history).
proc mod_message {nick occ id body {delay 0}} {
    $::_client conn feed [j message -type groupchat -id $id -from $::ROOM/$nick {
        j body -body $body
        if {$occ ne ""} { j occupant-id -ns $::NS_OCC -id $occ }
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$id -by $::ROOM
        if {$delay} { j delay -ns urn:xmpp:delay -from $::ROOM -stamp 2026-11-06T17:41:00Z }
    }]
}

# {is_outgoing unread alerts} for the row with $body.
proc mod_row {body} {
    foreach m [dict get [$::_client message messagestore get latest $::ROOM?join] messages] {
        if {[dict getdef $m content body ""] eq $body} {
            return [list [dict get $m is_outgoing] \
                [$::_client message messagestore unreadCount $::ROOM?join] \
                [llength $::alerts]]
        }
    }
    return missing
}

set FEATURES [list http://jabber.org/protocol/muc $NS_OCC urn:xmpp:sid:0 urn:xmpp:mam:2]

test mod-other-device-under-another-nick-is-ours-by-occupant-id \
    {our other device's message under a new nick of its own, with our occupant id: outgoing, not unread, no alert even naming our old nick} \
    {*}$mod_common -body {
        mod_join old occ-me $FEATURES
        mod_presence new 0 occ-me
        mod_message new occ-me m1 "old, it is me from the desktop"
        mod_row "old, it is me from the desktop"
    } -result {1 0 0}

test mod-stranger-under-our-old-nick-is-not-ours \
    {someone else under the nick we left, with another occupant id, is not us; naming our nick in the text is a mention only with muc_legacy_mentions on} \
    {*}$mod_common -body {
        mod_join new occ-me $FEATURES
        mod_presence old 0 occ-other
        mod_message old occ-other m1 "new, hello"
        set off [mod_row "new, hello"]
        tacky setting set -key muc_legacy_mentions -value 1
        try {
            mod_message old occ-other m2 "new, hello again"
            set on [mod_row "new, hello again"]
        } finally {
            tacky setting set -key muc_legacy_mentions -value ""
        }
        list $off $on
    } -result {{0 1 0} {0 2 1}}

# XEP-0421 §7: an id counts only once the room's disco#info announced the
# feature (the protocol audit of 2026-11-19, PA1 #10; before, our own
# self-presence's id stood in for the answer).
test mod-before-the-rooms-answer-no-occupant-id-is-ours \
    {the room's disco#info not in yet: an occupant id on our self-presence does not vouch, so a message from another nick carrying ours is not ours by it; once the room answers with the feature, the next one is} \
    {*}$mod_common -body {
        mod_join old occ-me none
        mod_message new occ-me m1 "from the desktop" 1
        set before [list [lindex [mod_row "from the desktop"] 0] [$::_client muc my_occupant_id -jid $::ROOM]]
        mod_info_answer $::FEATURES
        mod_message new occ-me m2 "from the desktop again"
        list $before [lindex [mod_row "from the desktop again"] 0] \
            [$::_client muc my_occupant_id -jid $::ROOM]
    } -result {{0 {}} 1 occ-me}

test mod-after-a-failed-answer-the-room-is-asked-again \
    {the room's disco#info answered an error: nothing vouches until it is asked again and answers with the feature, and then our other device's message under another nick is ours} \
    {*}$mod_common -body {
        set saved $::tacky_muc::InfoRetryMs
        set ::tacky_muc::InfoRetryMs {20 20}
        try {
            mod_join old occ-me error
            mod_presence new 0 occ-me
            mod_message new occ-me m1 "after the error"
            set before [lindex [mod_row "after the error"] 0]
            set ::waited 0
            after 60 {set ::waited 1}
            vwait ::waited
            mod_info_answer $::FEATURES
            mod_message new occ-me m2 "after the answer"
            list $before [lindex [mod_row "after the answer"] 0]
        } finally {
            set ::tacky_muc::InfoRetryMs $saved
        }
    } -result {0 1}

test mod-a-room-that-says-it-stamps-no-ids-is-not-vouched-by-our-presence \
    {a room whose answer lists no occupant ids is believed over an id on our presence: a message from another nick carrying ours is not ours by it} \
    {*}$mod_common -body {
        mod_join old occ-me [list http://jabber.org/protocol/muc urn:xmpp:sid:0]
        mod_message new occ-me m1 "claims to be us"
        list [lindex [mod_row "claims to be us"] 0] [$::_client muc my_occupant_id -jid $::ROOM]
    } -result {0 {}}

test mod-other-device-by-real-jid-where-the-room-stamps-no-ids \
    {a room with no occupant ids that shows real JIDs: our other device under another nick, live, is ours by its real JID} \
    {*}$mod_common -body {
        mod_join old "" [list http://jabber.org/protocol/muc muc_nonanonymous urn:xmpp:sid:0] $::acc/res
        mod_presence new 0 "" $::acc/desktop
        mod_presence bob 0 "" bob@example.com/phone
        mod_message new "" m1 "old, from my desktop"
        set mine [mod_row "old, from my desktop"]
        mod_message bob "" m2 "old, from bob"
        list $mine [lrange [mod_row "old, from bob"] 0 1]
    } -result {{1 0 0} {0 1}}

test mod-real-jid-never-decides-history \
    {a join's history from the nick our other device holds now is not ours by the real JID: whoever held the nick before may have written it} \
    {*}$mod_common -body {
        mod_join old "" [list http://jabber.org/protocol/muc muc_nonanonymous urn:xmpp:sid:0] $::acc/res
        mod_presence new 0 "" $::acc/desktop
        mod_message new "" m1 "said before" 1
        lindex [mod_row "said before"] 0
    } -result 0

test mod-an-occupant-id-paired-with-our-jid-is-ours \
    {where the room vouches for ids and ours is known, another id is ours when the room paired it with our own JID (an id from before it changed everybody's), and not by a nick} \
    {*}$mod_common -body {
        mod_join old occ-me $FEATURES $::acc/res
        mod_presence new 0 occ-other $::acc/desktop
        mod_message new occ-other m1 "ours"
        mod_message old occ-third m2 "not ours"
        list [lindex [mod_row "ours"] 0] [lindex [mod_row "not ours"] 0]
    } -result {1 0}

# The room's archive (issue #50): a message our other client wrote while
# this one was away -- under our nick, with the occupant id of our own
# self-presence (status 110) -- comes in a page of the room's archive and
# is ours as its live copy would be, in whatever order the page, our
# presence and the room's disco#info answer come.

# The newest MAM query to $room: {iq queryid}, or "" when none went out.
proc mod_archive_query {room} {
    set found ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns urn:xmpp:mam:2] ne ""
                && [xsearch $st -get @to] eq $room} { set found $st }
    }
    return $found
}

# The room's archive answering its newest query with $items, each
# {nick occ sid body}: the message $body from $nick under the occupant id
# $occ ("" for none), archive id $sid (the room's stanza-id too).
proc mod_archive {items {room ""}} {
    if {$room eq ""} { set room $::ROOM }
    set iq [mod_archive_query $room]
    if {$iq eq ""} { error "no MAM query to $room was written" }
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    foreach item $items {
        lassign $item nick occ sid body
        $::_client mam onResultMessage [j message -from $room {
            j result -ns urn:xmpp:mam:2 -id $sid -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2026-11-20T10:00:0[incr ::mod_sec]Z
                    j message -type groupchat -id tg-$sid -from $room/$nick {
                        j body -body $body
                        j stanza-id -ns urn:xmpp:sid:0 -by $room -id $sid
                        if {$occ ne ""} { j occupant-id -ns $::NS_OCC -id $occ }
                    }
                }
            }
        }]
    }
    $::_client iq feed [j iq -type result -id [xsearch $iq -get @id] -from $room {
        j fin -ns urn:xmpp:mam:2 -complete true {
            j set -ns http://jabber.org/protocol/rsm {
                j first -body [lindex $items 0 2]
                j last -body [lindex $items end 2]
            }
        }
    }]
}
set ::mod_sec 0

# A page of the room's history asked by the host (the chat opened).
proc mod_history {{chat ""}} {
    if {$chat eq ""} { set chat $::ROOM?join }
    $::_client message history -chat $chat -limit 50 -thread "" -command {set ::mod_page}
}

# is_outgoing of the row with $body in $chat, or "missing".
proc mod_own {body {chat ""}} {
    if {$chat eq ""} { set chat $::ROOM?join }
    foreach m [dict get [$::_client message messagestore get latest $chat] messages] {
        if {[dict getdef $m content body ""] eq $body} { return [dict get $m is_outgoing] }
    }
    return missing
}

set mod_archive_common [tacky_env -mock conn -account $acc -bound-jid $acc/res -extra-setup {
    $::_client conn fire_ready 0
}]

test mod-archive-our-occupant-id-after-our-presence-is-ours \
    {a page of the room's archive after our self-presence: the message from our nick with our occupant id is ours, one from another occupant id under our nick is not} \
    {*}$mod_archive_common -body {
        mod_join me occ-me $FEATURES
        mod_archive {{me occ-me S1 "from my phone"} {me occ-other S2 "under our nick"}}
        list [mod_own "from my phone"] [mod_own "under our nick"]
    } -result {1 0}

test mod-archive-read-before-the-room-vouched-is-ours-once-it-does \
    {the room's disco#info answered wait (a gateway still loading), our presence came, then the archive page: the message with our occupant id is another's until the room answers with the feature, then ours; another occupant's stays theirs} \
    {*}$mod_archive_common -body {
        set saved $::tacky_muc::InfoRetryMs
        set ::tacky_muc::InfoRetryMs {20 20}
        try {
            mod_join me occ-me error
            mod_archive {{me occ-me S1 "from my phone"} {bob occ-bob S2 "from bob"}}
            set before [mod_own "from my phone"]
            set ::waited 0
            after 60 {set ::waited 1}
            vwait ::waited
            mod_info_answer $::FEATURES
            list $before [mod_own "from my phone"] [mod_own "from bob"] \
                [$::_client message messagestore unreadCount $::ROOM?join]
        } finally {
            set ::tacky_muc::InfoRetryMs $saved
        }
    } -result {0 1 0 1}

test mod-archive-read-before-our-presence-is-ours-once-it-comes \
    {the room answered, our join's presence not in yet when the host's history page comes: the message with our occupant id is ours once our self-presence says the id, a stranger's under our nick never} \
    {*}$mod_archive_common -body {
        $::_client muc join -jid $::ROOM -nick me
        mod_info_answer $::FEATURES
        mod_history
        mod_archive {{me occ-me S1 "from my phone"} {me occ-other S2 "someone before us"}}
        set before [list [mod_own "from my phone"] [mod_own "someone before us"]]
        mod_presence me 1 occ-me
        list $before [mod_own "from my phone"] [mod_own "someone before us"]
    } -result {{0 0} 1 0}

test mod-archive-copy-of-a-row-filed-as-anothers-makes-it-ours \
    {a row of ours filed as another's in an earlier run (nothing held of it now), its copy in the catch-up page after our self-presence makes it ours} \
    {*}$mod_archive_common -body {
        # The earlier run's row, as the store keeps it: our nick, our
        # occupant id, filed as another's.
        $::_client message messagestore store [list [dict create \
            timestamp [expr {[clock scan "2026-11-20 09:59:00" -timezone :UTC] * 1000000}] \
            chat_jid $::ROOM?join from_jid $::ROOM/me body "from my phone" \
            server_id S1 origin_id tg-S1 occupant_id occ-me]]
        $::_client muc join -jid $::ROOM -nick me
        mod_info_answer $::FEATURES
        mod_history
        mod_presence me 1 occ-me
        set before [mod_own "from my phone"]
        mod_archive {{me occ-me S1 "from my phone"}}
        list $before [mod_own "from my phone"]
    } -result {0 1}

test mod-archive-a-room-that-stamps-no-ids-leaves-history-by-nick-alone-anothers \
    {a room whose answer lists no occupant ids: an archived message from our nick carrying our presence's id is not ours, before or after the presence} \
    {*}$mod_archive_common -body {
        $::_client muc join -jid $::ROOM -nick me
        mod_info_answer [list http://jabber.org/protocol/muc urn:xmpp:sid:0 urn:xmpp:mam:2]
        mod_history
        mod_archive {{me occ-me S1 "claims to be us"}}
        mod_presence me 1 occ-me
        mod_archive {{me occ-me S1 "claims to be us"} {me occ-me S2 "claims again"}}
        list [mod_own "claims to be us"] [mod_own "claims again"]
    } -result {0 0}

# A MUX room's channel (the MUX design §3.2): our occupant id is one for
# all the room's channels, and the room's native join says it.
set M2ROOM proj@mux.example.com
set M2DEV proj.dev@mux.example.com

test mod-archive-mux-channel-read-before-our-presence-is-ours-by-the-rooms-join \
    {a MUX channel joined, its presence not in yet, its archive page read: the message with our occupant id is ours once the room's native join says the id, another's stays theirs} \
    {*}$mod_archive_common -body {
        $::_client mux join -room $::M2ROOM -nick me -command {set ::m2joined}
        set native ""
        foreach st [$::_client conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st join -ns https://ns.another.im/mux/0] ne ""} {
                set native $st
            }
        }
        $::_client muc join -jid $::M2DEV -nick me
        set q ""
        foreach st [$::_client conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::M2DEV
                    && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} { set q $st }
        }
        $::_client conn feed [j iq -type result -from $::M2DEV -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name dev
                foreach f [list {*}$::FEATURES https://ns.another.im/mux/0] { j feature -var $f }
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/mux/0#channel }
                    j field -var room { j value -body $::M2ROOM }
                    j field -var kind { j value -body text }
                }
            }
        }]
        set chat $::M2DEV?join
        mod_history $chat
        mod_archive {{me occ-me D1 "from my phone"} {bob occ-bob D2 "from bob"}} $::M2DEV
        set before [mod_own "from my phone" $chat]
        $::_client iq feed [j iq -type result -from $::M2ROOM -id [xsearch $native -get @id] {
            j joined -ns https://ns.another.im/mux/0 {
                j nick -ns http://jabber.org/protocol/nick -body me
                j occupant-id -ns $::NS_OCC -id occ-me
            }
        }]
        list $before [mod_own "from my phone" $chat] [mod_own "from bob" $chat]
    } -result {0 1 0}

test mod-join-history-before-the-room-vouched-is-ours-once-it-does \
    {the history the join replays (delayed) while the room's disco#info is still out: the message from our nick with our occupant id is ours once the room answers with the feature, another occupant's under its own id stays theirs} \
    {*}$mod_archive_common -body {
        set saved $::tacky_muc::InfoRetryMs
        set ::tacky_muc::InfoRetryMs {20 20}
        try {
            mod_join me occ-me error
            mod_message me occ-me h1 "said while away" 1
            mod_message bob occ-bob h2 "bob said" 1
            set before [mod_own "said while away"]
            set ::waited 0
            after 60 {set ::waited 1}
            vwait ::waited
            mod_info_answer $::FEATURES
            list $before [mod_own "said while away"] [mod_own "bob said"]
        } finally {
            set ::tacky_muc::InfoRetryMs $saved
        }
    } -result {0 1 0}

# The room's archived message from $nick, $secs from now by its stamp, an
# XEP-0308 correction of $target unless that is "".
proc mod_archived {nick occ id body secs {target ""}} {
    set stamp [clock format [expr {[clock seconds] + $secs}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    j result -ns urn:xmpp:mam:2 -id sid-$id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -type groupchat -id $id -from $::ROOM/$nick -to $::acc {
                j body -body $body
                if {$target ne ""} { j replace -ns urn:xmpp:message-correct:0 -id $target }
                j occupant-id -ns $::NS_OCC -id $occ
            }
        }
    }
}

proc mod_page {args} {
    set got [$::_client message IngestMamBatch $::ROOM?join [dict create messages $args]]
    $::_client message messagestore store [lindex $got 1]
}

# Which of the texts $args are in the room's rows, 1 or 0 each.
proc mod_shown {args} { lmap b $args { expr {[mod_row $b] ne "missing"} } }

# Romeo's message $id as the store has it from two hours ago.
proc mod_old {id body} {
    $::_client message messagestore store [list [dict create \
        timestamp [expr {[tacky::clock microseconds] - 7200000000}] chat_jid $::ROOM?join from_jid $::ROOM \
        from_resource romeo body $body server_id sid-$id own_id "" origin_id $id \
        occupant_id occ-r encryption "" server_status ""]]
}

test mod-an-archived-edit-under-an-id-handed-on-is-not-its-first-holders \
    {the room gave Romeo's occupant id to Mallory: her corrections of his message, read from the archive, leave it as it was (a line of her own each), also after a restart, and hers of her own line stand; his own from before his last known message stands} \
    {*}$mod_common -body {
        mod_join me occ-me $FEATURES $acc/res
        mod_presence romeo 0 occ-r romeo@example.net/x
        mod_old m1 "his words"
        mod_message romeo occ-r m2 "his second"
        set c $::_client
        mod_presence mallory 0 occ-r mallory@example.net/x
        mod_page [mod_archived romeo occ-r e0 "his, mended" -3600 m2]
        mod_page [mod_archived mallory occ-r e1 "hers, seen" 60 m1]
        set out [mod_shown "his words" "hers, seen" "his, mended"]
        # As the next start has it.
        array unset [$c.muc.occids info vars TakenOccupants]
        set [$c.muc.occids info vars TakenRead] 0
        mod_page [mod_archived mallory occ-r e2 "hers, again" 61 m1]
        mod_page [mod_archived mallory occ-r m3 "her line" 62]
        mod_page [mod_archived mallory occ-r e3 "her line, mended" 63 m3]
        list $out [mod_shown "his words" "hers, again" "her line" "her line, mended"]
    } -result {{1 1 1} {1 1 0 1}}

test mod-an-archived-edit-before-the-id-was-seen-handed-on \
    {the id changed hands while we were away: a correction in the archive between his last known message and our return, whose sender nobody can tell, leaves his message as it was; an id that never changed hands keeps his} \
    {*}$mod_common -body {
        mod_join me occ-me $FEATURES $acc/res
        mod_presence romeo 0 occ-r romeo@example.net/x
        mod_old m1 "his words"
        mod_page [mod_archived romeo occ-r e0 "his, mended" -5400 m1]
        mod_presence mallory 0 occ-r mallory@example.net/x
        mod_page [mod_archived mallory occ-r e1 "hers" -3600 m1]
        mod_shown "his, mended" "hers"
    } -result {1 1}

# $nick's live correction of $target with a <delay/> of three hours ago
# written by $by.
proc mod_live_edit {nick occ id body target by} {
    set stamp [clock format [expr {[clock seconds] - 10800}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    $::_client conn feed [j message -type groupchat -id $id -from $::ROOM/$nick {
        j body -body $body
        j replace -ns urn:xmpp:message-correct:0 -id $target
        j occupant-id -ns $::NS_OCC -id $occ
        j stanza-id -ns urn:xmpp:sid:0 -id sid-$id -by $::ROOM
        j delay -ns urn:xmpp:delay -from $by -stamp $stamp
    }]
}

test mod-a-live-edit-with-an-old-delay-is-not-the-first-holders \
    {the room gave Romeo's occupant id to Mallory: her live corrections of his message carry a <delay/> from before the change, in her own name, in a stranger's, or, no history being on its way, in the room's or our server's; none changes his message, each is a line of her own; one in the history the room replays at a join, by the room's stamp from before the change, is his} \
    {*}$mod_common -body {
        mod_join me occ-me $FEATURES $acc/res
        $::_client conn feed [j message -type groupchat -from $ROOM { j subject -body "" }]
        mod_presence romeo 0 occ-r romeo@example.net/x
        mod_old m1 "his words"
        mod_presence mallory 0 occ-r mallory@example.net/x
        set out {}
        foreach by [list mallory@example.net stranger@example.org $ROOM [jid domain $acc]] {
            mod_live_edit mallory occ-r e[incr n] "hers $n" m1 $by
            lappend out [mod_shown "his words" "hers $n"]
        }
        $::_client muc leave -jid $ROOM
        mod_join me occ-me $FEATURES $acc/res
        mod_live_edit romeo occ-r e9 "his, mended" m1 $ROOM
        lappend out [mod_shown "his words" "his, mended"]
    } -result {{1 1} {1 1} {1 1} {1 1} {0 1}}

# Whose a room's message is, asked place by place (message.tcl
# ArchivedOwnIdOf, RoomCopyOfOurs, ArchivedOwnOrHold, RoomCopyOwnOrHold,
# settle, PendingOwnIdOf): what no whole way above misses
# when one line of it changes.
proc mod_line {nick occ args} {
    array set o {-type groupchat -id "" -origin "" -room "" -by "" -sid ""}
    array set o $args
    if {$o(-room) eq ""} { set o(-room) $::ROOM }
    j message -type $o(-type) -from $o(-room)/$nick {*}[if {$o(-id) ne ""} {list -id $o(-id)}] {
        j body -body x
        if {$occ ne ""} { j occupant-id -ns $::NS_OCC -id $occ }
        if {$o(-origin) ne ""} { j origin-id -ns urn:xmpp:sid:0 -id $o(-origin) }
        if {$o(-sid) ne ""} { j stanza-id -ns urn:xmpp:sid:0 -by $o(-by) -id $o(-sid) }
    }
}
proc mod_held {{room ""}} {
    if {$room eq ""} { set room $::ROOM }
    dict getdef [set [$::_client message senders info vars ProvisionalOwn]] $room?join {}
}

test mod-an-archived-line-s-own-id \
    {an archived line of ours has its id for our own, its origin-id when it has none; another occupant's under our nick has none, nor what is no groupchat} \
    {*}$mod_common -body {
        mod_join me occ-me $FEATURES
        lmap line [list [mod_line phone occ-me -id i1 -origin o1] [mod_line phone occ-me -origin o1] \
                [mod_line me occ-bob -id i1] [mod_line me "" -id i1] [mod_line phone occ-me -id i1 -type chat]] {
            $::_client message ArchivedOwnIdOf $::ROOM?join $line
        }
    } -result {i1 o1 {} {} {}}

test mod-a-room-s-copy-is-ours-by-nick-or-by-occupant-id \
    {a copy from the room under our nick, or with our occupant id under another, is ours; not another's, not our nick's in another room, and none in a one-to-one chat} \
    {*}$mod_common -body {
        mod_join me occ-me $FEATURES
        lmap {chat occ line} [list \
            $::ROOM?join "" [mod_line me ""] \
            $::ROOM?join occ-me [mod_line phone occ-me] \
            $::ROOM?join occ-bob [mod_line bob occ-bob] \
            $::ROOM?join "" [mod_line me "" -room other@muc.example.com] \
            $::ROOM/bob occ-me [mod_line me occ-me]] {
            $::_client message RoomCopyOfOurs $chat $line $occ
        }
    } -result {1 1 0 0 0}

test mod-nothing-is-held-where-the-answer-is-in \
    {with the room's word and our own id in, another's line is not held for later; nor is any of a room that answered without occupant ids} \
    {*}$mod_common -body {
        mod_join me occ-me $FEATURES
        $::_client message ArchivedOwnOrHold $::ROOM?join a1 [mod_line bob occ-bob -id i1]
        set out [list [mod_held]]
        set ::ROOM other@muc.example.com
        try {
            mod_join me occ-me [list http://jabber.org/protocol/muc]
            $::_client message ArchivedOwnOrHold $::ROOM?join a2 [mod_line me occ-me -id i2]
            lappend out [$::_client muc TrustsOccupantId $::ROOM] [mod_held]
        } finally { set ::ROOM room@muc.example.com }
        set out
    } -result {{} 0 {}}

test mod-a-live-copy-is-held-by-the-room-s-own-stanza-id \
    {a copy replayed at the join, before the room has answered, is held under the stanza-id the room gave it; one that names only somebody else's archive is not} \
    {*}$mod_common -body {
        $::_client muc join -jid $::ROOM -nick me
        $::_client message RoomCopyOwnOrHold $::ROOM?join [mod_line me occ-me -id i1 -by evil@example.org -sid e1]
        set out [list [mod_held]]
        $::_client message RoomCopyOwnOrHold $::ROOM?join [mod_line me occ-me -id i2 -by $::ROOM -sid r2]
        lappend out [mod_held]
    } -result {{} {r2 occ-me i2}}

test mod-what-is-held-waits-for-both-the-room-and-our-own-id \
    {a line held before the room answered stays held when the room vouches and our own id is not in yet, and is ours when it comes; a room that answers without occupant ids lets it go} \
    {*}$mod_common -body {
        $::_client muc join -jid $::ROOM -nick me
        $::_client message messagestore store [list [dict create timestamp 1000000 chat_jid $::ROOM?join \
            from_jid $::ROOM/me body "from my phone" server_id S1 origin_id i1]]
        $::_client message ArchivedOwnOrHold $::ROOM?join S1 [mod_line me occ-me -id i1]
        set out [list [llength [mod_held]]]
        mod_info_answer $FEATURES
        lappend out [llength [mod_held]] [mod_own "from my phone"]
        mod_presence me 1 occ-me
        lappend out [llength [mod_held]] [mod_own "from my phone"]
        set ::ROOM other@muc.example.com
        try {
            $::_client muc join -jid $::ROOM -nick me
            $::_client message ArchivedOwnOrHold $::ROOM?join S2 [mod_line me occ-me -id i2]
            lappend out [llength [mod_held]]
            mod_info_answer [list http://jabber.org/protocol/muc]
            lappend out [llength [mod_held]]
        } finally { set ::ROOM room@muc.example.com }
        set out
    } -result {3 3 0 0 1 3 0}

test mod-a-pending-send-alone-is-confirmed-by-its-copy \
    {our copy in the archive names a send of ours by origin-id, else by id, while that send is pending; one the server has had already is not named again, nor is one by another's copy} \
    {*}$mod_common -body {
        mod_join me occ-me $FEATURES
        foreach {ts own status} {1000000 sent "" 2000000 waits pending} {
            $::_client message messagestore store [list [dict create timestamp $ts chat_jid $::ROOM?join \
                from_jid $::ROOM/me body $own server_id "" own_id $own origin_id $own server_status $status]]
        }
        lmap line [list [mod_line me occ-me -id x -origin waits] [mod_line me occ-me -id waits] \
                [mod_line me occ-me -id sent -origin sent] [mod_line bob occ-bob -id waits]] {
            $::_client message PendingOwnIdOf $::ROOM?join $line
        }
    } -result {waits waits {} {}}
