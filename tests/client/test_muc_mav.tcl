# XEP-0463 MUC Affiliations Versioning (since 1.2.0, muc.tcl's Mav* over
# affiliationversions.tcl): a room that advertised urn:xmpp:muc:affiliations:1 is
# joined with <mav/> (a bootstrap, or since the version kept), its answer
# laid over the kept list, the version confirmed by its self-presence and
# moved on by each stamped change; `members` answers from a confirmed list.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set mav_env [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

set ROOM room@muc.example.com
set MAV urn:xmpp:muc:affiliations:1
set USER http://jabber.org/protocol/muc#user

proc seed {until list} {
    [c store] commit [list [::tacky::core::storage::op_module_put_text \
        [c account_id] muc_mav [list $::ROOM] [dict create until $until list $list]]]
}

proc kept {} {
    [c store] module_get_text [c account_id] muc_mav [list $::ROOM]
}

proc join_presence {} {
    set p ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "presence"} { set p $st }
    }
    return $p
}

# The disco#info answer, with or without the feature.
proc info_answer {withMav} {
    set q ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq"
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} { set q $st }
    }
    c.conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            j feature -var http://jabber.org/protocol/muc
            if {$withMav} { j feature -var $::MAV }
        }
    }]
}

# The room's answer: a message whose muc#user <x/> holds <mav/> and items.
proc mav_message {since until items} {
    j message -from $::ROOM {
        j x -ns $::USER {
            if {$since ne ""} { j mav -ns $::MAV -since $since -until $until } else { j mav -ns $::MAV -until $until }
            foreach {jid aff} $items { j item -ns $::USER -jid $jid -affiliation $aff }
        }
    }
}

proc self_presence {until} {
    j presence -from $::ROOM/me {
        j x -ns $::USER {
            j item -role participant -affiliation member
            j status -code 110
            if {$until ne ""} { j mav -ns $::MAV -until $until }
        }
    }
}

proc members_now {} {
    set n [llength [c.conn get_written]]
    set ::m NONE
    c muc members -jid $::ROOM -command [list apply {{l} { set ::m $l }}]
    set asked [expr {[llength [c.conn get_written]] - $n}]
    update
    after 20 { set ::tick 1 }
    vwait ::tick
    if {$::m eq "NONE"} { return [list $asked NONE] }
    list $asked [lsort [lmap e $::m { list [dict get $e jid] [dict get $e affiliation] }]]
}

test mav-an-unknown-room-is-joined-without-it-and-remembered \
    {the first join of a room carries no <mav/>; its disco#info naming the feature is remembered for the next} \
    {*}$mav_env -body {
        c muc join -jid $ROOM -nick me
        set p [join_presence]
        info_answer 1
        list [llength [xsearch $p x mav]] [kept]
    } -result {0 {until {} list {}}}

test mav-a-remembered-room-gets-a-bootstrap-and-the-full-list \
    {a room remembered without a version is asked for everything; the full answer, confirmed by the 110 presence, answers members with nothing sent} \
    {*}$mav_env -body {
        seed "" {}
        c muc join -jid $ROOM -nick me
        set p [join_presence]
        set mav [lindex [xsearch $p x mav] 0]
        c.conn feed [mav_message "" v1 {owner@x.example owner alice@x.example member bob@x.example outcast}]
        c.conn feed [self_presence v1]
        list [dict get $mav ns] [xsearch $mav -get @since] [members_now] [dict get [kept] until]
    } -result {urn:xmpp:muc:affiliations:1 {} {0 {{alice@x.example member} {owner@x.example owner}}} v1}

test mav-a-kept-version-is-asked-since-and-the-diff-applied \
    {a room kept at v1 is asked since v1; the changes up to v2 are laid over the kept list} \
    {*}$mav_env -body {
        seed v1 {alice@x.example member owner@x.example owner}
        c muc join -jid $ROOM -nick me
        set since [xsearch [join_presence] x mav -get @since]
        c.conn feed [mav_message v1 v2 {alice@x.example none carol@x.example admin}]
        c.conn feed [self_presence v2]
        list $since [members_now] [dict get [kept] until]
    } -result {v1 {0 {{carol@x.example admin} {owner@x.example owner}}} v2}

test mav-a-version-we-did-not-reach-forgets-the-list \
    {a self-presence naming a version other than ours forgets the list, so members asks the room and the next join bootstraps} \
    {*}$mav_env -body {
        seed v1 {alice@x.example member}
        c muc join -jid $ROOM -nick me
        c.conn feed [self_presence v3]
        list [lindex [members_now] 0] [kept]
    } -result {3 {until {} list {}}}

test mav-a-diff-not-from-our-version-forgets-the-list \
    {a change since a version that is not ours is not applied} \
    {*}$mav_env -body {
        seed v1 {alice@x.example member}
        c muc join -jid $ROOM -nick me
        c.conn feed [mav_message v7 v8 {mallory@x.example owner}]
        list [kept] [lindex [members_now] 0]
    } -result {{until {} list {}} 3}

test mav-a-later-change-moves-the-version-on \
    {once confirmed, an occupant's presence stamped since v1 until v2 adds them, and a repeat of the change is applied once} \
    {*}$mav_env -body {
        seed v1 {alice@x.example member}
        c muc join -jid $ROOM -nick me
        c.conn feed [self_presence v1]
        set p [j presence -from $ROOM/dave {
            j x -ns $::USER {
                j mav -ns $::MAV -since v1 -until v2
                j item -ns $::USER -jid dave@x.example/phone -affiliation member -role participant
            }
        }]
        c.conn feed $p
        c.conn feed [mav_message v1 v2 {dave@x.example member}]
        list [members_now] [dict get [kept] until]
    } -result {{0 {{alice@x.example member} {dave@x.example member}}} v2}

test mav-a-room-that-dropped-the-feature-is-forgotten \
    {a remembered room whose disco#info no longer names the feature is forgotten} \
    {*}$mav_env -body {
        seed v1 {alice@x.example member}
        c muc join -jid $ROOM -nick me
        info_answer 0
        kept
    } -result {}

test mav-the-joins-answer-is-no-message \
    {the room's versioned list is not told as an affiliation change or stored as a message} \
    {*}$mav_env -body {
        seed "" {}
        set ::changed 0
        set tag [tacky listen muc <AffiliationChanged> [list apply {{a} { incr ::changed }}]]
        c muc join -jid $ROOM -nick me
        c.conn feed [mav_message "" v1 {alice@x.example member}]
        tacky unlisten $tag
        set ::changed
    } -result 0

# An item whose jid is no JID (the room's word, but read with care): left
# out of the list, never an error out of the presence or message handler
# that kills the rest of it (the audit of 2026-11-02, W2-6).
test mav-an-item-that-names-no-jid-is-left-out \
    {a full answer with an item whose jid is not a JID keeps the others and raises nothing} \
    {*}$mav_env -body {
        seed "" {}
        c muc join -jid $ROOM -nick me
        set e [catch {c.conn feed [mav_message "" v1 {a@b@c member alice@x.example member}]}]
        c.conn feed [self_presence v1]
        list $e [members_now]
    } -result {0 {0 {{alice@x.example member}}}}

# -- MUC/Sub: a room followed without joining (since 1.3.0) ---------------------

# ROOM among the account's MUC/Sub subscriptions, as mucsub keeps them.
proc follow {} {
    [c store] commit [list [::tacky::core::storage::op_module_put_text \
        [c account_id] mucsub $::ROOM [dict create nick me events {messages affiliations}]]]
}

# The room's MUC/Sub event on the affiliations node wrapping $inner.
proc sub_event {inner} {
    c.conn feed [j message -from $::ROOM -to user@test.example.com/res {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mucsub:nodes:affiliations {
                j item -id 1 { j #as-is $inner }
            }
        }
    }]
}

test mav-a-followed-room-moves-its-version-on \
    {a room followed through MUC/Sub, not joined, kept at v1: the change since v1 it relays moves the list to v2, a repeat changes nothing, and the next join asks since v2} \
    {*}$mav_env -body {
        follow
        seed v1 {alice@x.example member}
        sub_event [mav_message v1 v2 {bob@x.example admin}]
        sub_event [mav_message v1 v2 {bob@x.example admin}]
        set k [kept]
        c muc join -jid $ROOM -nick me
        list [dict get $k until] [lsort -stride 2 [dict get $k list]] [xsearch [join_presence] x mav -get @since]
    } -result {v2 {alice@x.example member bob@x.example admin} v2}

test mav-a-followed-room-that-skipped-a-version-forgets-the-list \
    {a followed room's change since a version not ours (one missed while away) forgets the list, so the next join asks for all of it} \
    {*}$mav_env -body {
        follow
        seed v1 {alice@x.example member}
        sub_event [mav_message v4 v5 {mallory@x.example owner}]
        set k [kept]
        c muc join -jid $ROOM -nick me
        set mav [lindex [xsearch [join_presence] x mav] 0]
        list $k [expr {$mav ne ""}] [xsearch $mav -get @since]
    } -result {{until {} list {}} 1 {}}

test mav-a-followed-room-is-remembered-from-its-disco-info \
    {a room followed alone whose disco#info names the feature is remembered, so its first join asks for everything; a full list it relays unasked is not taken} \
    {*}$mav_env -body {
        follow
        set before [kept]
        c muc SubRoom $ROOM
        info_answer 1
        set after [kept]
        sub_event [mav_message "" v1 {alice@x.example member}]
        list $before $after [kept]
    } -result {{} {until {} list {}} {until {} list {}}}
