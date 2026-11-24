# Unit tests for a room's membership notices (muc.tcl, "membership notices",
# since 1.3.0): in a members-only room, someone given an affiliation, one
# taken away, a kick, a ban and a new nick are notice rows in the room's chat
# (content type muc_membership), never unread or notified, filed once.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set mn_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res]

set mn_sub_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res \
  -extra-setup {mockmucsub::install; mockmucsub::subscribe room@muc.example.com me} \
  -extra-cleanup {mockmucsub::uninstall}]

set ROOM room@muc.example.com
set CHAT room@muc.example.com?join
set MN_PRIVATE {http://jabber.org/protocol/muc muc_membersonly muc_nonanonymous urn:xmpp:sid:0}
set MN_PUBLIC {http://jabber.org/protocol/muc muc_open muc_nonanonymous urn:xmpp:sid:0}

# An occupant's presence: $nick with $affil, real JID $real, the status
# $codes; unavailable with $type; <item nick=$newNick/> for a 303.
proc mn_presence {nick affil {real ""} {codes {}} {type ""} {newNick ""} {role participant}} {
    set attrs [list -from $::ROOM/$nick]
    if {$type ne ""} { lappend attrs -type $type }
    set item [list -role $role -affiliation $affil]
    if {$real ne ""} { lappend item -jid $real }
    if {$newNick ne ""} { lappend item -nick $newNick }
    j presence {*}$attrs {
        j x -ns http://jabber.org/protocol/muc#user {
            j item {*}$item
            foreach c $codes { j status -code $c }
        }
    }
}

# The room's own notice of an affiliation change, for someone not in it;
# $stamp, when given, an XEP-0203 delay.
proc mn_affiliation {real affil {nick ""} {stamp ""}} {
    j message -from $::ROOM -to user@test.example.com/res {
        j x -ns http://jabber.org/protocol/muc#user {
            if {$nick ne ""} {
                j item -affiliation $affil -jid $real -nick $nick
            } else {
                j item -affiliation $affil -jid $real
            }
        }
        if {$stamp ne ""} { j delay -ns urn:xmpp:delay -stamp $stamp -from $::ROOM }
    }
}

# Join $::ROOM as `me` with the room's $features and the occupants
# {nick real ...} already there.
proc mn_join {features {occupants {}}} {
    c muc join -jid $::ROOM -nick me
    set q ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    c.conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            foreach f $features { j feature -var $f }
        }
    }]
    foreach {nick real} $occupants {
        c.conn feed [mn_presence $nick member $real]
    }
    c.conn feed [j presence -from $::ROOM/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation owner -jid user@test.example.com/res
            j status -code 110
        }
    }]
    update idletasks
}

# The chat's membership notices as {kind nick jid ?new_nick?}, oldest first.
proc mn_notices {} {
    set out {}
    foreach m [dict get [c message messagestore get latest $::CHAT] messages] {
        set ct [dict getdef $m content {}]
        if {[dict getdef $ct type ""] ne "muc_membership"} continue
        set row [list [dict get $ct kind] [dict get $ct nick] [dict get $ct jid]]
        if {[dict exists $ct new_nick]} { lappend row [dict get $ct new_nick] }
        lappend out $row
    }
    return $out
}

proc mn_bodies {} {
    set out {}
    foreach m [dict get [c message messagestore get latest $::CHAT] messages] {
        set ct [dict getdef $m content {}]
        if {[dict getdef $ct type ""] ne "muc_membership"} continue
        lappend out [dict get $ct body]
    }
    return $out
}

# Forget what the module holds in memory, as a restart would: the store's
# rows stay.
proc mn_restart {} {
    foreach v [c.muc info vars] {
        if {[string match *::MembershipOf $v]} { array unset $v }
        if {[string match *::MembershipRecent $v]} { set $v {} }
    }
}

test muc-membership-join-tells-nothing \
    {a members-only room's occupants at our join, and our own presence, are no notices} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE {alice alice@example.com/a bob bob@example.com/b}
        mn_notices
    } -result {}

test muc-membership-kick-ban-rename-left \
    {a kick, a ban, a nick change and an affiliation taken away (321) in a members-only room are four notices with English lines} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE {alice alice@example.com/a bob bob@example.com/b \
            carol carol@example.com/c dave dave@example.com/d}
        c.conn feed [mn_presence alice member alice@example.com/a {303} unavailable Annie]
        c.conn feed [mn_presence Annie member alice@example.com/a]
        c.conn feed [mn_presence bob member bob@example.com/b {307} unavailable "" none]
        c.conn feed [mn_presence carol outcast carol@example.com/c {301} unavailable "" none]
        c.conn feed [mn_presence dave none dave@example.com/d {321} unavailable "" none]
        list [mn_notices] [mn_bodies]
    } -result {{{renamed alice alice@example.com Annie} {removed bob bob@example.com} {banned carol carol@example.com} {left dave dave@example.com}} {{alice is now Annie} {bob was removed} {carol was banned} {dave left}}}

test muc-membership-named-as-the-roster-names-them \
    {a membership notice carries the person's name, the roster's before the room nick, and its English line uses it; a stranger with no nick keeps the JID} \
    {*}$mn_env -body {
        c roster StoreItem [j item -jid glados@example.com -name GLaDOS -subscription both]
        c roster StoreItem [j item -jid bob@example.com -name Robert -subscription both]
        mn_join $MN_PRIVATE {bob bob@example.com/b}
        c.conn feed [mn_affiliation glados@example.com member]
        c.conn feed [mn_affiliation eve@example.com member]
        c.conn feed [mn_presence bob member bob@example.com/b {307} unavailable "" none]
        set names {}
        foreach m [dict get [c message messagestore get latest $::CHAT] messages] {
            set ct [dict getdef $m content {}]
            if {[dict getdef $ct type ""] ne "muc_membership"} continue
            lappend names [dict getdef $ct name -]
        }
        list $names [mn_bodies]
    } -result {{GLaDOS - Robert} {{GLaDOS joined} {eve@example.com joined} {Robert was removed}}}

test muc-membership-plain-coming-and-going-tells-nothing \
    {an occupant who leaves or comes back without a status code is no notice} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE {alice alice@example.com/a}
        c.conn feed [mn_presence alice member alice@example.com/a {} unavailable "" none]
        c.conn feed [mn_presence alice member alice@example.com/a]
        c.conn feed [mn_presence erin member erin@example.com/e]
        mn_notices
    } -result {}

test muc-membership-affiliation-notice-is-joined-once \
    {the room's notice that someone absent became a member is "joined", filed once though told again, and once more after a restart} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE
        c.conn feed [mn_affiliation frank@example.com member frank]
        c.conn feed [mn_affiliation frank@example.com member frank]
        mn_restart
        c.conn feed [mn_affiliation frank@example.com member frank]
        mn_notices
    } -result {{joined frank frank@example.com}}

test muc-membership-affiliation-notice-left-and-back \
    {membership taken away and given again are "left" and "joined", and a ban "banned"} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE
        c.conn feed [mn_affiliation gina@example.com member]
        mn_restart
        c.conn feed [mn_affiliation gina@example.com none]
        mn_restart
        c.conn feed [mn_affiliation gina@example.com member]
        mn_restart
        c.conn feed [mn_affiliation gina@example.com outcast]
        mn_notices
    } -result {{joined {} gina@example.com} {left {} gina@example.com} {joined {} gina@example.com} {banned {} gina@example.com}}

test muc-membership-left-and-back-at-once \
    {membership given, taken and given again within seconds is three notices} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE
        c.conn feed [mn_affiliation gina@example.com member]
        c.conn feed [mn_affiliation gina@example.com none]
        c.conn feed [mn_affiliation gina@example.com member]
        mn_notices
    } -result {{joined {} gina@example.com} {left {} gina@example.com} {joined {} gina@example.com}}

test muc-membership-ban-notice-with-301 \
    {the room's notice of a ban marked 301 (Prosody 13) is "banned"} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE
        c.conn feed [j message -from $ROOM -to user@test.example.com/res {
            j x -ns http://jabber.org/protocol/muc#user {
                j status -code 301
                j item -affiliation outcast -jid romeo@example.com
            }
        }]
        mn_notices
    } -result {{banned {} romeo@example.com}}

test muc-membership-promotion-is-no-notice \
    {a member made admin, present or not, stays a member: no notice} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE {alice alice@example.com/a}
        c.conn feed [mn_presence alice admin alice@example.com/a]
        c.conn feed [mn_affiliation hank@example.com member]
        c.conn feed [mn_affiliation hank@example.com admin]
        mn_notices
    } -result {{joined {} hank@example.com}}

test muc-membership-delayed-notice-in-a-joined-room-is-history \
    {an affiliation notice with a delay in a room we are in is history replayed, no notice} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE
        c.conn feed [mn_affiliation ivan@example.com member "" 2026-11-01T10:00:00Z]
        mn_notices
    } -result {}

test muc-membership-not-in-an-open-room \
    {a room that is not members-only has no membership notices} \
    {*}$mn_env -body {
        mn_join $MN_PUBLIC {alice alice@example.com/a bob bob@example.com/b}
        c.conn feed [mn_presence bob member bob@example.com/b {307} unavailable "" none]
        c.conn feed [mn_presence alice member alice@example.com/a {303} unavailable "" Annie]
        c.conn feed [mn_affiliation frank@example.com member]
        mn_notices
    } -result {}

test muc-membership-not-in-a-gateway-room \
    {a members-only room a gateway marks (https://ns.another.im/room/1) has none: its network tells these itself} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE {bob bob@example.com/b}
        c muc LearnKind $ROOM {kind group}
        c.conn feed [mn_presence bob member bob@example.com/b {307} unavailable "" none]
        c.conn feed [mn_affiliation frank@example.com member]
        mn_notices
    } -result {}

test muc-membership-never-about-us \
    {the room's notice of our own affiliation, and our own kick, are no notices} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE
        c.conn feed [mn_affiliation user@test.example.com admin]
        c.conn feed [j presence -from $ROOM/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation member -jid user@test.example.com/res
                j status -code 110
                j status -code 307
            }
        }]
        mn_notices
    } -result {}

test muc-membership-rejoin-tells-nothing \
    {a rejoin after a reconnect, the occupants again with what they are now, is no notice} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE {alice alice@example.com/a}
        c.conn fire_ready 0
        update
        c.conn feed [mn_presence alice admin alice@example.com/a]
        c.conn feed [mn_presence bob member bob@example.com/b]
        c.conn feed [j presence -from $ROOM/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation owner -jid user@test.example.com/res
                j status -code 110
            }
        }]
        update
        mn_notices
    } -result {}

test muc-membership-is-not-unread-nor-the-preview \
    {a notice is not counted unread, is not the chat's last message, and is not told as a notification} \
    {*}$mn_env -body {
        mn_join $MN_PRIVATE {bob bob@example.com/b}
        c.conn feed [mn_presence bob member bob@example.com/b {307} unavailable "" none]
        list [llength [mn_notices]] [c message messagestore unreadCount $CHAT] \
            [c message messagestore lastMessage $CHAT] \
            [llength [lsearch -all -index 1 $::_emitted <Notify>]]
    } -result {1 0 {} 0}

test muc-membership-mucsub-affiliation-and-kick \
    {a subscribed members-only room's affiliations and presence events are notices too, once} \
    {*}$mn_sub_env -body {
        c muc KeepFeatures $ROOM {muc_membersonly muc_nonanonymous}
        set aff [mn_affiliation kim@example.com member kim 2026-11-15T10:00:00Z]
        c muc OnSubscribedPresence $ROOM $aff
        c muc OnSubscribedPresence $ROOM $aff
        c muc OnSubscribedPresence $ROOM [mn_presence leo member leo@example.com/l]
        c muc OnSubscribedPresence $ROOM [mn_presence leo member leo@example.com/l {307} unavailable "" none]
        mn_notices
    } -result {{joined kim kim@example.com} {removed leo leo@example.com}}
