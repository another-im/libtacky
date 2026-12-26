# XEP-0463 MUC Affiliations Versioning (version 0.2.0, 2026-04-21), since
# 1.2.0 (a skeleton since 1.1.6): the builders and parsers muc.tcl's
# versioned joins use (MavBegin, MavStanza: the version and list kept per
# room in the account's store, `members` answered from a confirmed list). A
# room advertises urn:xmpp:muc:affiliations:1 on its own JID; a client
# advertises nothing, and only a room that advertised it sees a <mav/>.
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
#                                            with a jid that is not a JID or with
#                                            an affiliation XEP-0045 does not
#                                            name, is left out
#   ::tacky::mucaffver::apply CACHE DIFF  -> the {jid affiliation ..} dict CACHE
#                                            with a parsed DIFF laid over it
#                                            (a full response replaces it,
#                                            `none` removes a JID, a version
#                                            statement changes nothing)
#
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
        if {$j eq "" || $aff ni $Affiliations || ![jid valid $j]} continue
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

# The room module's part `mav`: the versions kept, asked for in a join and moved on.

tacky::type tacky_muc_mav {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # room -> {asked until list confirmed}, from its Begin on: what this join
    # asks since, and the list as it stands.
    variable Mav -array {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    # -- XEP-0463 MUC Affiliations Versioning (since 1.2.0) ---------------
    #
    # A room that advertised urn:xmpp:muc:affiliations:1 is remembered (the
    # account's store, module state muc_mav, key the room: {until U list
    # {jid affiliation ..}}), and every later join of it carries <mav/> in
    # its muc <x/>: since the version kept, or a bootstrap when none is.
    # The room's answer before our presence (a full list, or the changes
    # since) is laid over the kept list (affiliationversions.tcl); its 110
    # self-presence names the version, which confirms the list when it is
    # ours; each later change it stamps with since and until moves it on.
    # Anything that does not follow (a since not ours, a change naming no
    # JID, a version we did not reach) forgets the list, so the next join
    # asks for all of it again. While confirmed, `members` answers from it
    # (owners, admins and members) instead of the three XEP-0045 queries.
    # Nothing is advertised; a room without the feature sees no <mav/>. A
    # room followed through MUC/Sub alone is remembered from its disco#info
    # too, and its kept version moves on from the changes MUC/Sub relays
    # (MavFollowed).

    method MavGet {roomJid} {
        set v ""
        catch {set v [[$client store] module_get_text [$client account_id] muc_mav [list $roomJid]]}
        if {[catch {dict size $v}] || ![dict exists $v until] || ![dict exists $v list]} { return "" }
        return $v
    }

    method MavPut {roomJid until list} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$client account_id] muc_mav [list $roomJid] [dict create until $until list $list]]]}
    }

    method MavForget {roomJid} {
        catch {[$client store] commit [list [::tacky::core::storage::op_module_delete \
            [$client account_id] muc_mav [list $roomJid]]]}
    }

    method MavBegin {roomJid} {
        set kept [$self MavGet $roomJid]
        if {$kept eq ""} {
            set Mav($roomJid) [dict create asked 0 until "" list {} confirmed 0]
            return
        }
        set until [dict get $kept until]
        set Mav($roomJid) [dict create asked 1 until $until \
            list [if {$until ne ""} {dict get $kept list}] confirmed 0]
    }

    method MavEnd {roomJid} { unset -nocomplain Mav($roomJid) }

    # The <mav/> of a join, "" for none.
    method MavRequest {roomJid} {
        if {![dict get $Mav($roomJid) asked]} return
        ::tacky::mucaffver::request [dict get $Mav($roomJid) until]
    }

    # The room's disco#info said whether it versions its affiliations.
    method MavFeature {roomJid has} {
        if {[$muc MarkedHidden $roomJid]} return
        set kept [$self MavGet $roomJid]
        if {$has && $kept eq ""} {
            $self MavPut $roomJid "" {}
        } elseif {!$has && $kept ne ""} {
            $self MavForget $roomJid
            if {[info exists Mav($roomJid)]} { dict set Mav($roomJid) confirmed 0 }
        }
    }

    # A stanza of the room's (its message or an occupant's presence) read
    # for <mav/>; 1 when it was the join's answer, nothing else in it.
    method MavStanza {roomJid stanza} {
        if {![info exists Mav($roomJid)]} { return 0 }
        set st $Mav($roomJid)
        if {![dict get $st asked]} { return 0 }
        set d [::tacky::mucaffver::parse $stanza]
        if {$d eq ""} { return 0 }
        set until [dict get $d until]
        switch -- [dict get $d kind] {
            full {
                dict set st list [::tacky::mucaffver::apply {} $d]
                dict set st until $until
                set answer 1
            }
            diff {
                # The same change told twice (an occupant's presence and the
                # room's message): applied once.
                if {$until ne "" && $until eq [dict get $st until]} { return 0 }
                set raw [llength [xsearch [lindex [xsearch $stanza x \
                    -ns http://jabber.org/protocol/muc#user] 0] item]]
                if {[dict get $d since] ne [dict get $st until]
                        || $raw != [llength [dict get $d items]]} {
                    $self MavLost $roomJid "a change since [dict get $d since]"
                    return [expr {[dict get $stanza tag] eq "message"
                        && [$muc Pending $roomJid]}]
                }
                dict set st list [::tacky::mucaffver::apply [dict get $st list] $d]
                dict set st until $until
                set answer [expr {[dict get $stanza tag] eq "message"
                    && [$muc Pending $roomJid]}]
            }
            version {
                if {$until ne [dict get $st until]} {
                    $self MavLost $roomJid "version $until"
                    return 0
                }
                dict set st confirmed 1
                set answer 0
            }
        }
        set Mav($roomJid) $st
        if {$until ne ""} { $self MavPut $roomJid $until [dict get $st list] }
        return $answer
    }

    # A room we follow through MUC/Sub without being in it (no
    # join under way either) moves the version kept from an earlier join
    # on with each change MUC/Sub relays stamped since our version (§5.2.2,
    # the broadcast to those not in the room), so the next join asks for
    # less. XEP-0463 0.2.0 asks only in a join's presence, so a room never
    # joined has no list to move, and nothing is asked for one; a change
    # since another version (one missed while away) forgets the list, and
    # the next join asks for all of it.
    method MavFollowed {roomJid stanza} {
        if {[info exists Mav($roomJid)]} return
        set d [::tacky::mucaffver::parse $stanza]
        if {$d eq "" || [dict get $d kind] ne "diff"} return
        set kept [$self MavGet $roomJid]
        if {$kept eq "" || [dict get $kept until] eq ""} return
        set until [dict get $d until]
        if {$until eq "" || $until eq [dict get $kept until]} return
        set raw [llength [xsearch [lindex [xsearch $stanza x \
            -ns http://jabber.org/protocol/muc#user] 0] item]]
        if {[dict get $d since] ne [dict get $kept until] || $raw != [llength [dict get $d items]]} {
            jlog debug "$roomJid: followed, a change since [dict get $d since]; all of them next join"
            $self MavPut $roomJid "" {}
            return
        }
        $self MavPut $roomJid $until [::tacky::mucaffver::apply [dict get $kept list] $d]
    }

    method MavLost {roomJid why} {
        jlog debug "$roomJid: affiliations version lost ($why); all of them next join"
        dict set Mav($roomJid) confirmed 0
        dict set Mav($roomJid) asked 0
        $self MavPut $roomJid "" {}
    }

    # The members `members` answers from the confirmed list, or NONE.
    method MavMembers {roomJid} {
        if {![$muc Has $roomJid]
                || ![dict get $Mav($roomJid) confirmed]} { return NONE }
        set out {}
        dict for {j a} [dict get $Mav($roomJid) list] {
            if {$a in {owner admin member}} {
                lappend out [dict create jid [jid norm $j] affiliation $a nick ""]
            }
        }
        return $out
    }
}

namespace eval ::tacky_muc_mav { namespace path [list ::tacky_muc {*}[namespace path]] }
