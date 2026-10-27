# XEP-0463 MUC Affiliations Versioning (version 0.2.0, 2026-04-21): a
# skeleton since 1.1.6. Nothing here is called by the client: a join carries
# no <mav/>, no version is kept and the member lists are fetched as before
# (muc members, the four XEP-0045 affiliation queries). These are the
# builders and parsers of the spec's wire shapes, for the implementation to
# come. A room advertises urn:xmpp:muc:affiliations:1 on its own JID; a
# client advertises nothing, so nothing of ours changes on the wire.
#
# A join asks for the affiliations since a version (`since`, opaque) or,
# with no `since`, for all of them (a bootstrap request): a <mav/> inside the
# join's <x xmlns='http://jabber.org/protocol/muc'/>. The room answers before
# any presence with one or more <message/>s whose
# <x xmlns='http://jabber.org/protocol/muc#user'/> holds a <mav since? until/>
# and one <item jid affiliation/> per change (a full response has no
# `since`), says the version again in the 110 self-presence, and stamps
# every later affiliation change with since (before) and until (after).
#
#   ::tacky::mucaffver::request ?SINCE?   -> the <mav/> node for a join's muc <x/>;
#                                            no SINCE (or "") asks for all
#   ::tacky::mucaffver::parse STANZA      -> {kind K since S until U items
#                                            {{jid J affiliation A role R} ..}}
#                                            from a message's or presence's
#                                            muc#user <x/>, "" when it has no
#                                            <mav/>; K is `full` (a message
#                                            with no since), `diff` (since and
#                                            until) or `version` (a presence
#                                            with until alone: the 110
#                                            self-presence's statement);
#                                            an item without jid or affiliation,
#                                            or with an affiliation XEP-0045 does
#                                            not name, is left out
#   ::tacky::mucaffver::apply CACHE DIFF  -> the {jid affiliation ..} dict CACHE
#                                            with a parsed DIFF laid over it
#                                            (a full response replaces it,
#                                            `none` removes a JID, a version
#                                            statement changes nothing)
#
# State and store hooks, empty until the implementation: the version and the
# list a room was last seen at, per account and room.
#
#   ::tacky::mucaffver::version ACC ROOM          -> "" (no version is kept yet)
#   ::tacky::mucaffver::store ACC ROOM UNTIL LIST    no-op
#   ::tacky::mucaffver::forget ACC ROOM              no-op

namespace eval ::tacky {}
namespace eval ::tacky::mucaffver {
    variable NS urn:xmpp:muc:affiliations:1
    variable NS_USER http://jabber.org/protocol/muc#user
    variable Affiliations {owner admin member outcast none}
}

proc ::tacky::mucaffver::request {{since ""}} {
    variable NS
    if {$since eq ""} {
        return [j mav -ns $NS]
    }
    j mav -ns $NS -since $since
}

proc ::tacky::mucaffver::parse {stanza} {
    variable NS
    variable NS_USER
    variable Affiliations
    set tag [dict get $stanza tag]
    if {$tag ni {message presence}} { return "" }
    set node [lindex [xsearch $stanza x -ns $NS_USER] 0]
    if {$node eq ""} { return "" }
    set mav [lindex [xsearch $node mav -ns $NS] 0]
    if {$mav eq ""} { return "" }
    set attrs [dict get $mav attrs]
    set since [dict getdef $attrs since ""]
    set items {}
    foreach item [xsearch $node item -ns $NS_USER] {
        set a [dict get $item attrs]
        set j [dict getdef $a jid ""]
        set aff [dict getdef $a affiliation ""]
        if {$j eq "" || $aff ni $Affiliations} continue
        lappend items [dict create jid $j affiliation $aff \
            role [dict getdef $a role ""]]
    }
    set until [dict getdef $attrs until ""]
    if {$since ne ""} {
        set kind diff
    } elseif {$tag eq "message"} {
        set kind full
    } else {
        set kind version
    }
    dict create kind $kind since $since until $until items $items
}

proc ::tacky::mucaffver::apply {cache diff} {
    switch -- [dict get $diff kind] {
        version { return $cache }
        full    { set cache {} }
    }
    foreach item [dict get $diff items] {
        set j [jid bare [dict get $item jid]]
        if {[dict get $item affiliation] eq "none"} {
            dict unset cache $j
        } else {
            dict set cache $j [dict get $item affiliation]
        }
    }
    return $cache
}

proc ::tacky::mucaffver::version {acc room} { return "" }
proc ::tacky::mucaffver::store {acc room until list} {}
proc ::tacky::mucaffver::forget {acc room} {}
