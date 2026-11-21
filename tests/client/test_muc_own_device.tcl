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
    {someone else under the nick we left, with another occupant id, is not us} \
    {*}$mod_common -body {
        mod_join new occ-me $FEATURES
        mod_presence old 0 occ-other
        mod_message old occ-other m1 "new, hello"
        mod_row "new, hello"
    } -result {0 1 1}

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

test mod-our-occupant-id-outranks-the-real-jid \
    {where the room vouches for ids and ours is known, the id decides: another occupant id under a nick whose shown JID is ours is not ours} \
    {*}$mod_common -body {
        mod_join old occ-me $FEATURES $::acc/res
        mod_presence new 0 occ-other $::acc/desktop
        mod_message new occ-other m1 "id says no"
        lindex [mod_row "id says no"] 0
    } -result 0
