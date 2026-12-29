# Unit tests for tacky_muc
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set muc_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]
# The clock stands in every test of this file and moves by muc_pass alone: a
# case of a few milliseconds' wait failed on a loaded machine, whose real
# time went on under it.
dict append muc_common -setup "\ntacky::clock freeze"

# MS milliseconds pass, each timer that falls due run at its own time.
proc muc_pass {ms} {
    tacky::clock advance $ms
    update
}

# -- Helpers --

# Build a MUC presence stanza with <x xmlns='muc#user'> containing an <item>.
# Defaults to self-presence (status code 110).
proc muc_presence {args} {
    set defaults {
        from room@muc.example.com/me
        role participant affiliation member jid ""
        self 1 codes {} type "" occupant ""
    }
    set opts [dict merge $defaults $args]
    set from [dict get $opts from]
    set role [dict get $opts role]
    set affil [dict get $opts affiliation]
    set realJid [dict get $opts jid]
    set isSelf [dict get $opts self]
    set extraCodes [dict get $opts codes]
    set type_ [dict get $opts type]
    set occ [dict get $opts occupant]

    set presAttrs [list -from $from]
    if {$type_ ne ""} {
        lappend presAttrs -type $type_
    }

    set itemAttrs [list -role $role -affiliation $affil]
    if {$realJid ne ""} {
        lappend itemAttrs -jid $realJid
    }

    j presence {*}$presAttrs {
        if {$occ ne ""} {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        }
        j x -ns http://jabber.org/protocol/muc#user {
            j item {*}$itemAttrs
            if {$isSelf} {
                j status -code 110
            }
            foreach code $extraCodes {
                j status -code $code
            }
        }
    }
}

# The disco#info query the join sent the room, or "".
proc muc_info_query {room} {
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $room
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set found $st
        }
    }
    if {[info exists found]} { return $found }
    return ""
}

# The room's disco#info answer to the last query: $features, a conference
# identity named $name, and a muc#roominfo form of $fields ({var value ...}).
proc muc_info_answer {room features {name ""} {fields {}}} {
    set q [muc_info_query $room]
    c.conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name $name
            foreach f $features { j feature -var $f }
            if {$fields ne ""} {
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden {
                        j value -body http://jabber.org/protocol/muc#roominfo
                    }
                    foreach {var val} $fields {
                        j field -var $var {
                            foreach v $val { j value -body $v }
                        }
                    }
                }
            }
        }
    }]
}

# What a room of ours says it does unless a test says otherwise: XEP-0421
# occupant ids (so the room vouches for them) and XEP-0425 moderation.
set muc_features {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:message-moderate:1 urn:xmpp:sid:0 urn:xmpp:mam:2}

# Simulate a full join: send the join command, answer the room's disco#info
# with -features, then feed self-presence back.
proc muc_join {room nick args} {
    set defaults [list -role participant -affiliation member -occupant "" \
        -features $::muc_features]
    set opts [dict merge $defaults $args]
    c muc join -jid $room -nick $nick
    muc_info_answer [jid norm $room] [dict get $opts -features]
    c.conn feed [muc_presence \
        from $room/$nick \
        role [dict get $opts -role] \
        affiliation [dict get $opts -affiliation] \
        occupant [dict get $opts -occupant] \
        self 1]
}

# -- Join / Leave lifecycle ---------------------------------------------------

test muc-join-sends-presence {join sends presence with MUC namespace} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set written [c.conn get_written]
        set p [lindex $written end]
        list [dict get $p tag] \
             [xsearch $p -get @to] \
             [expr {[xsearch $p x -ns http://jabber.org/protocol/muc] ne ""}]
    } -result {presence room@muc.example.com/me 1}

test muc-join-with-password {join includes password in MUC element} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me -password secret
        set p [lindex [c.conn get_written] end]
        xsearch $p x -ns http://jabber.org/protocol/muc password -get body
    } -result {secret}

test muc-join-with-history {join includes history attributes} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me -history {maxstanzas 20}
        set p [lindex [c.conn get_written] end]
        xsearch $p x -ns http://jabber.org/protocol/muc history -get @maxstanzas
    } -result {20}

test muc-join-with-every-history-field {each of the four history fields becomes its <history/> attribute} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me \
            -history {maxchars 0 maxstanzas 5 seconds 180 since 2026-09-30T12:00:00Z}
        set p [lindex [c.conn get_written] end]
        lmap a {maxchars maxstanzas seconds since} {
            xsearch $p x -ns http://jabber.org/protocol/muc history -get @$a
        }
    } -result {0 5 180 2026-09-30T12:00:00Z}

test muc-join-without-password-or-history {a join with neither carries an empty muc <x/>} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set p [lindex [c.conn get_written] end]
        list [llength [xsearch $p x -ns http://jabber.org/protocol/muc]] \
            [llength [xsearch $p x -ns http://jabber.org/protocol/muc *]]
    } -result {1 0}

test muc-join-refuses-unknown-history-fields {a history field that is not one of the four is refused before anything is sent} \
    {*}$muc_common \
    -body {
        c.conn clear
        set r [catch {c muc join -jid room@muc.example.com -nick me \
            -history {maxstanzas 5 onload evil}} err]
        list $r $err [llength [c.conn get_written]] [c muc IsKnown room@muc.example.com]
    } -result {1 {muc join: history has no field "onload"} 0 0}

test muc-join-refuses-bad-history-values {a count that is no count and a since that is no date are refused} \
    {*}$muc_common \
    -body {
        list [catch {c muc join -jid room@muc.example.com -nick me -history {maxstanzas -1}} e1] $e1 \
             [catch {c muc join -jid room@muc.example.com -nick me -history {seconds lots}} e2] $e2 \
             [catch {c muc join -jid room@muc.example.com -nick me -history {since yesterday}} e3] $e3
    } -result {1 {muc join: history maxstanzas must be a count, not "-1"} 1 {muc join: history seconds must be a count, not "lots"} 1 {muc join: history since must be an XEP-0082 date and time, not "yesterday"}}

test muc-not-joined-before-presence {not joined before self-presence arrives} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c muc is_joined -jid room@muc.example.com
    } -result {0}

test muc-joined-after-self-presence {joined after self-presence with 110} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc is_joined -jid room@muc.example.com
    } -result {1}

test muc-joining-event {<Joining> event fires when a join is requested} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <Joining> {apply {{ev} { set ::got $ev }}}
        c muc join -jid room@muc.example.com -nick me
        dict get $got -jid
    } -result {room@muc.example.com}

test muc-joined-event {<Joined> event fires on self-presence} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <Joined> {apply {{ev} { set ::got $ev }}}
        muc_join room@muc.example.com me
        list [dict get $got -jid] [dict get $got -nick]
    } -result {room@muc.example.com me}

test muc-leave-sends-unavailable {leave sends unavailable presence} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc leave -jid room@muc.example.com
        set p [lindex [c.conn get_written] end]
        list [xsearch $p -get @to] [xsearch $p -get @type]
    } -result {room@muc.example.com/me unavailable}

test muc-leave-with-status {leave includes status message} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc leave -jid room@muc.example.com -status "goodbye"
        set p [lindex [c.conn get_written] end]
        xsearch $p status -get body
    } -result {goodbye}

test muc-left-event {<Left> event fires on self-unavailable} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <Left> {apply {{ev} { set ::got $ev }}}
        muc_join room@muc.example.com me
        # Server sends back unavailable with 110
        c.conn feed [muc_presence \
            from room@muc.example.com/me type unavailable self 1]
        list [dict get $got -jid] [dict get $got -nick]
    } -result {room@muc.example.com me}

test muc-not-joined-after-leave {not joined after leave} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [muc_presence \
            from room@muc.example.com/me type unavailable self 1]
        c muc is_joined -jid room@muc.example.com
    } -result {0}

# -- State queries ------------------------------------------------------------

test muc-mynick {my_nick returns our nick} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc my_nick -jid room@muc.example.com
    } -result {me}

test muc-myrole {my_role returns our role} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator
        c muc my_role -jid room@muc.example.com
    } -result {moderator}

test muc-myaffiliation {my_affiliation returns our affiliation} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -affiliation owner
        c muc my_affiliation -jid room@muc.example.com
    } -result {owner}

test muc-havevoice-participant {participant has voice} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role participant
        c muc has_voice -jid room@muc.example.com
    } -result {1}

test muc-havevoice-moderator {moderator has voice} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator
        c muc has_voice -jid room@muc.example.com
    } -result {1}

test muc-havevoice-visitor {visitor does not have voice} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role visitor
        c muc has_voice -jid room@muc.example.com
    } -result {0}

test muc-rooms {rooms returns list of joined rooms} \
    {*}$muc_common \
    -body {
        muc_join room1@muc.example.com me
        muc_join room2@muc.example.com me
        lsort [c muc rooms]
    } -result {room1@muc.example.com room2@muc.example.com}

test muc-rooms-excludes-unjoined {rooms excludes pending joins} \
    {*}$muc_common \
    -body {
        muc_join room1@muc.example.com me
        c muc join -jid room2@muc.example.com -nick me
        c muc rooms
    } -result {room1@muc.example.com}

# -- Occupant tracking -------------------------------------------------------

test muc-occupants-listed {occupants returns all occupant dicts} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        # Another occupant joins
        c.conn feed [muc_presence \
            from room@muc.example.com/other \
            role participant affiliation member self 0]
        llength [c muc occupants -jid room@muc.example.com]
    } -result {2}

test muc-occupant-cap {occupants past the cap are dropped, not tracked} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set ::tacky_muc::MaxOccupants 3
        try {
            for {set i 0} {$i < 6} {incr i} {
                c.conn feed [muc_presence \
                    from room@muc.example.com/o$i \
                    role participant affiliation member self 0]
            }
            llength [c muc occupants -jid room@muc.example.com]
        } finally {
            set ::tacky_muc::MaxOccupants 10000
        }
    } -result 3

test muc-occupant-by-nick {occupant returns dict for a specific nick} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [muc_presence \
            from room@muc.example.com/other \
            role moderator affiliation admin self 0]
        set occ [c muc occupant -jid room@muc.example.com -nick other]
        list [dict get $occ nick] [dict get $occ role] [dict get $occ affiliation]
    } -result {other moderator admin}

test muc-occupant-unknown-nick {occupant returns empty for unknown nick} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc occupant -jid room@muc.example.com -nick ghost
    } -result {}

test muc-occupant-caps-moderator {owner gets role caps on a participant} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator -affiliation owner
        c.conn feed [muc_presence \
            from room@muc.example.com/other \
            role participant affiliation member self 0]
        set caps [dict get [c muc occupant -jid room@muc.example.com -nick other] caps]
        list [dict get $caps kick] [dict get $caps make_moderator] \
             [dict get $caps revoke_voice] [dict get $caps grant_voice]
    } -result {1 1 1 0}

test muc-occupant-caps-ban {admin can ban/revoke a member with a known jid} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator -affiliation admin
        c.conn feed [muc_presence \
            from room@muc.example.com/other \
            role participant affiliation member self 0 jid other@example.com]
        set caps [dict get [c muc occupant -jid room@muc.example.com -nick other] caps]
        list [dict get $caps ban] [dict get $caps revoke_membership] \
             [dict get $caps grant_membership]
    } -result {1 1 0}

test muc-occupant-caps-self {self carries no moderation caps} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator -affiliation owner
        set caps [dict get [c muc occupant -jid room@muc.example.com -nick me] caps]
        list [dict get $caps kick] [dict get $caps ban] [dict get $caps make_moderator]
    } -result {0 0 0}

test muc-occupant-caps-none {a plain participant gets no caps over others} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role participant -affiliation member
        c.conn feed [muc_presence \
            from room@muc.example.com/other \
            role participant affiliation member self 0]
        set caps [dict get [c muc occupant -jid room@muc.example.com -nick other] caps]
        list [dict get $caps kick] [dict get $caps make_moderator] [dict get $caps ban]
    } -result {0 0 0}

test muc-action-error-maps-condition {a failed moderation action reports friendly text} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator -affiliation admin
        set got ""
        c muc role -jid room@muc.example.com -nick other -role none \
            -onerror [list apply {{msg} { set ::got $msg }}]
        set req [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $req -get @id] \
            -from room@muc.example.com {
            j error -type auth {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set got
    } -result {You do not have permission to do that}

test muc-action-success-invokes-command {a successful moderation action invokes -command} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator -affiliation admin
        set got no
        c muc kick -jid room@muc.example.com -nick other \
            -command [list apply {{stanza} { set ::got yes }}]
        set req [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] \
            -from room@muc.example.com {}]
        set got
    } -result {yes}

test muc-presence-event {<Presence> event fires for occupant} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set got {}
        tacky listen muc <Presence> {apply {{ev} { lappend ::got $ev }}}
        c.conn feed [muc_presence \
            from room@muc.example.com/other \
            role participant affiliation member self 0]
        set ev [lindex $got end]
        list [dict get $ev -jid] [dict get $ev -nick] \
             [dict get [dict get $ev -occupant] role]
    } -result {room@muc.example.com other participant}

test muc-unavailable-event {<Unavailable> event fires when occupant leaves} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [muc_presence \
            from room@muc.example.com/other \
            role participant affiliation member self 0]
        set got {}
        tacky listen muc <Unavailable> {apply {{ev} { set ::got $ev }}}
        c.conn feed [muc_presence \
            from room@muc.example.com/other type unavailable self 0]
        list [dict get $got -jid] [dict get $got -nick]
    } -result {room@muc.example.com other}

test muc-who-left-is-forgotten-with-their-coming \
    {when each occupant came in is kept for those here alone: 40 who come and leave, one renamed (303) and one kicked leave no entry; one who comes again has a new one} \
    {*}$muc_common \
    -body {
        set room room@muc.example.com
        muc_join $room me
        for {set i 0} {$i < 40} {incr i} {
            c.conn feed [muc_presence from $room/n$i role participant affiliation none self 0]
            c.conn feed [muc_presence from $room/n$i type unavailable self 0]
        }
        foreach n {old kicked stays} {
            c.conn feed [muc_presence from $room/$n role participant affiliation none self 0]
        }
        set first [c muc HereSince -jid $room -nick stays]
        c.conn feed [j presence -from $room/old -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -nick new -role participant -affiliation none
                j status -code 303
            }
        }]
        c.conn feed [muc_presence from $room/new role participant affiliation none self 0]
        c.conn feed [j presence -from $room/kicked -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation none
                j status -code 307
            }
        }]
        set since [set [info object namespace c.muc]::HereSince($room)]
        set kept [lsort [dict keys $since]]
        c.conn feed [muc_presence from $room/stays type unavailable self 0]
        set gone [c muc HereSince -jid $room -nick stays]
        after 2
        c.conn feed [muc_presence from $room/stays role participant affiliation none self 0]
        list $kept $gone [expr {[c muc HereSince -jid $room -nick stays] > $first}]
    } -result {{new stays} {} 1}

test muc-occupant-removed-on-leave {occupant removed from list on departure} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [muc_presence \
            from room@muc.example.com/other \
            role participant affiliation member self 0]
        c.conn feed [muc_presence \
            from room@muc.example.com/other type unavailable self 0]
        llength [c muc occupants -jid room@muc.example.com]
    } -result {1}

# -- Nick change --------------------------------------------------------------

test muc-nick-sends-presence {nick sends presence to new nick} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc nick -jid room@muc.example.com -nick newme
        set p [lindex [c.conn get_written] end]
        xsearch $p -get @to
    } -result {room@muc.example.com/newme}

test muc-nick-changed-event {<NickChanged> event fires on 303} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set got {}
        tacky listen muc <NickChanged> {apply {{ev} { set ::got $ev }}}
        # Server sends unavailable with 303 + new nick in item
        c.conn feed [j presence -from room@muc.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -nick newme
                j status -code 303
                j status -code 110
            }
        }]
        list [dict get $got -oldNick] [dict get $got -newNick] [dict get $got -self]
    } -result {me newme 1}

test muc-nick-changed-updates-mynick {nick change updates my_nick} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j presence -from room@muc.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -nick newme
                j status -code 303
                j status -code 110
            }
        }]
        c muc my_nick -jid room@muc.example.com
    } -result {newme}

# -- Messaging ----------------------------------------------------------------

test muc-nick-change-without-a-new-nick-keeps-ours {a 303 for us naming no nick keeps our nick and the room; nothing is renamed to ""} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set ::got {}
        tacky listen muc <NickChanged> {apply {{ev} { lappend ::got [dict get $ev -newNick] }}}
        tacky listen muc <Left> {apply {{ev} { lappend ::got left }}}
        c.conn feed [j presence -from room@muc.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 303
                j status -code 110
            }
        }]
        set before [list [c muc my_nick -jid room@muc.example.com] [c muc is_joined -jid room@muc.example.com]]
        # The room's presence under the new nick settles it.
        c.conn feed [muc_presence from room@muc.example.com/me2 self 1]
        list {*}$before $::got [c muc my_nick -jid room@muc.example.com]
    } -result {me 1 {} me2}

test muc-nick-change-of-another-without-a-new-nick-is-a-departure \
    {another occupant's 303 naming no nick is an <Unavailable>, not a rename to ""} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [muc_presence from room@muc.example.com/bob self 0]
        set ::got {}
        tacky listen muc <NickChanged> {apply {{ev} { lappend ::got renamed }}}
        tacky listen muc <Unavailable> {apply {{ev} { lappend ::got [dict get $ev -nick] [dict get $ev -codes] }}}
        c.conn feed [j presence -from room@muc.example.com/bob -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -nick ""
                j status -code 303
            }
        }]
        list $::got [c muc occupant -jid room@muc.example.com -nick bob]
    } -result {{bob 303} {}}

test muc-left-kick-without-110 {a kick of our own nick without status 110 (MongooseIM sends only 307) still puts us out} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set ::got {}
        tacky listen muc <Left> {apply {{ev} { set ::got [list [dict get $ev -involuntary] [dict get $ev -codes]] }}}
        c.conn feed [muc_presence from room@muc.example.com/me type unavailable \
            role none self 0 codes 307]
        list {*}$::got [c muc is_joined -jid room@muc.example.com]
    } -result {1 307 0}

# -- Removals by the room: 321, 322, 332 --------------------------------------

foreach {code why} {
    321 {an affiliation change}
    322 {the room turning members-only}
    332 {a service shutdown}
} {
    test muc-removal-$code-puts-us-out "status $code ($why) with 110 is an involuntary <Left> carrying the code" \
        {*}$muc_common \
        -body [string map [list @CODE@ $code] {
            muc_join room@muc.example.com me
            set ::got {}
            tacky listen muc <Left> {apply {{ev} { set ::got [list [dict get $ev -involuntary] [dict get $ev -codes]] }}}
            c.conn feed [muc_presence from room@muc.example.com/me type unavailable \
                role none affiliation none self 1 codes @CODE@]
            list {*}$::got [c muc is_joined -jid room@muc.example.com]
        }] -result [list 1 [list 110 $code] 0]

    test muc-removal-$code-of-another "status $code for another occupant is an <Unavailable> carrying the code" \
        {*}$muc_common \
        -body [string map [list @CODE@ $code] {
            muc_join room@muc.example.com me
            c.conn feed [muc_presence from room@muc.example.com/bob self 0]
            set ::got {}
            tacky listen muc <Unavailable> {apply {{ev} { set ::got [list [dict get $ev -nick] [dict get $ev -codes]] }}}
            c.conn feed [muc_presence from room@muc.example.com/bob type unavailable \
                role none affiliation none self 0 codes @CODE@]
            list {*}$::got [c muc is_joined -jid room@muc.example.com] \
                [c muc occupant -jid room@muc.example.com -nick bob]
        }] -result [list bob $code 1 {}]
}

test muc-say-sends-groupchat {say sends groupchat message with id} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c muc say -jid room@muc.example.com -body "hello room"
        set m [lindex [c.conn get_written] end]
        list [xsearch $m -get @type] \
             [xsearch $m -get @to] \
             [xsearch $m body -get body] \
             [expr {[xsearch $m -get @id] ne ""}]
    } -result {groupchat room@muc.example.com {hello room} 1}

test muc-message-event {groupchat message emits message <New> only} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set got {}
        tacky listen message <New> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -type groupchat -from room@muc.example.com/someone {
            j body -body "hi all"
        }]
        list [dict get $got -jid] [dict get $got -message content body]
    } -result {room@muc.example.com?join {hi all}}

test muc-pm-sends-chat {pm sends chat message with muc#user marker} \
    {*}$muc_common \
    -body {
        c muc pm -jid room@muc.example.com/someone -body "psst"
        set m [lindex [c.conn get_written] end]
        list [xsearch $m -get @type] \
             [xsearch $m -get @to] \
             [xsearch $m body -get body] \
             [expr {[xsearch $m x -ns http://jabber.org/protocol/muc#user] ne ""}]
    } -result {chat room@muc.example.com/someone psst 1}

test muc-pm-message-send {message send to a PM chat goes in the clear as type chat with the muc#user marker, and the row stays under room/nick} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set got {}
        tacky listen message <New> {apply {{ev} { set ::got $ev }}}
        c.conn clear
        c message send -chat room@muc.example.com/someone -body "psst"
        set m [lindex [c.conn get_written] end]
        list [xsearch $m -get @type] [xsearch $m -get @to] [xsearch $m body -get body] \
            [expr {[xsearch $m x -ns http://jabber.org/protocol/muc#user] ne ""}] \
            [dict get $got -jid] [dict get $got -message encryption]
    } -result {chat room@muc.example.com/someone psst 1 room@muc.example.com/someone {}}

test muc-private-message-event {private message emits message <New> only} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set got {}
        tacky listen message <New> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -type chat -from room@muc.example.com/someone {
            j body -body "secret"
        }]
        list [dict get $got -jid] [dict get $got -message content body]
    } -result {room@muc.example.com/someone secret}

# -- Subject ------------------------------------------------------------------

test muc-subject-sends {subject sends groupchat with subject element} \
    {*}$muc_common \
    -body {
        c muc subject -jid room@muc.example.com -body "new topic"
        set m [lindex [c.conn get_written] end]
        list [xsearch $m -get @type] [xsearch $m subject -get body]
    } -result {groupchat {new topic}}

test muc-subject-event {<Subject> event fires and updates get_subject} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set got {}
        tacky listen muc <Subject> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -type groupchat -from room@muc.example.com/admin {
            j subject -body "welcome"
        }]
        list [dict get $got -nick] [dict get $got -subject] \
             [c muc get_subject -jid room@muc.example.com]
    } -result {admin welcome welcome}

test muc-subject-in-a-thread-names-the-thread {a subject-only groupchat message with a <thread/> names that thread (message threads' title) and leaves the room's subject alone} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set ::got {}
        tacky listen muc <Subject> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -type groupchat -from room@muc.example.com/admin {
            j subject -body "welcome"
        }]
        set ::got {}
        c.conn feed [j message -type groupchat -from room@muc.example.com/admin {
            j subject -body "Routes"
            j thread -body topic-7
        }]
        c message messagestore store [list [dict create timestamp 1000000 \
            chat_jid room@muc.example.com?join from_jid room@muc.example.com/bob \
            body "first" thread topic-7 server_id s1 own_id "" raw_xml ""]]
        list $::got [c muc get_subject -jid room@muc.example.com] \
            [lmap t [c message threads -chat room@muc.example.com?join] {
                list [dict get $t thread] [dict get $t title]
            }]
    } -result {{} welcome {{topic-7 Routes}}}

# -- Kick / Ban ---------------------------------------------------------------

test muc-kicked-event {<Kicked> event fires on 307} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [muc_presence \
            from room@muc.example.com/other \
            role participant affiliation member self 0]
        set got {}
        tacky listen muc <Kicked> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j presence -from room@muc.example.com/other -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation none {
                    j actor -nick admin
                    j reason -body "behave"
                }
                j status -code 307
            }
        }]
        list [dict get $got -nick] [dict get $got -actor] [dict get $got -reason]
    } -result {other admin behave}

test muc-banned-event {<Banned> event fires on 301} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [muc_presence \
            from room@muc.example.com/troll \
            role participant affiliation member self 0]
        set got {}
        tacky listen muc <Banned> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j presence -from room@muc.example.com/troll -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation outcast {
                    j actor -nick admin
                    j reason -body "spam"
                }
                j status -code 301
            }
        }]
        list [dict get $got -nick] [dict get $got -reason]
    } -result {troll spam}

# -- Invite / Decline ---------------------------------------------------------

test muc-invite-sends {invite sends mediated invitation} \
    {*}$muc_common \
    -body {
        c muc invite -jid room@muc.example.com -to bob@example.com -reason "join us"
        set m [lindex [c.conn get_written] end]
        list [xsearch $m -get @to] \
             [xsearch $m x -ns http://jabber.org/protocol/muc#user invite -get @to] \
             [xsearch $m x -ns http://jabber.org/protocol/muc#user invite reason -get body]
    } -result {room@muc.example.com bob@example.com {join us}}

# The room's refusal of an invite of ours: an error message from the room
# bearing the invitation's id. $cond the defined condition, $text its words.
proc muc_invite_refusal {from id cond {text ""}} {
    j message -from $from -type error -id $id {
        j x -ns http://jabber.org/protocol/muc#user {
            j invite -to bob@example.com
        }
        j error -type cancel {
            j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
            if {$text ne ""} {
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text
            }
        }
    }
}

test muc-invite-refused-is-told {a room's refusal of our invite, by its id, is <InviteFailed> with the room's words, joined or not} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <InviteFailed> {apply {{ev} { lappend ::got [dict get $ev -jid] [dict get $ev -to] [dict get $ev -error] [dict get $ev -text] }}}
        muc_join room@muc.example.com me
        c muc invite -jid room@muc.example.com -to bob@example.com
        set id [xsearch [lindex [c.conn get_written] end] -get @id]
        c.conn feed [muc_invite_refusal room@muc.example.com $id not-allowed \
            "Invitations are not allowed in this conference"]
        # Told once: the same error again is nobody's invitation.
        c.conn feed [muc_invite_refusal room@muc.example.com $id not-allowed]
        c muc invite -jid other@muc.example.com -to carol@example.com
        set id2 [xsearch [lindex [c.conn get_written] end] -get @id]
        c.conn feed [muc_invite_refusal other@muc.example.com $id2 forbidden]
        list [expr {$id ne $id2 && $id ne ""}] $::got
    } -result {1 {room@muc.example.com bob@example.com not-allowed {Invitations are not allowed in this conference} other@muc.example.com carol@example.com forbidden {}}}

test muc-a-refused-change-of-the-room-has-the-services-words {an affiliation the service refuses: beside -onerror's message its condition, type and own words (refusal current), no text where it gave none} \
    {*}$muc_common \
    -body {
        set ::got {}
        muc_join room@muc.example.com me
        foreach text {{Too many admins} {}} {
            c muc affiliation -jid room@muc.example.com -target bob@example.com -affiliation admin \
                -onerror {apply {{m} { lappend ::got $m [::tacky::xmpp::refusal::current] }}}
            set id [xsearch [lindex [c.conn get_written] end] -get @id]
            c.conn feed [j iq -type error -from room@muc.example.com -id $id {
                j error -type wait {
                    j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    if {$text ne ""} { j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text }
                }
            }]
        }
        set ::got
    } -result {{The action could not be completed} {condition resource-constraint type wait text {Too many admins}} {The action could not be completed} {condition resource-constraint type wait}}

test muc-a-refused-subject-is-told {the room's refusal of a subject of ours, by its id, is <SubjectFailed> with its words, once; an error with that id from an occupant or another room is not} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <SubjectFailed> {apply {{ev} { lappend ::got [dict get $ev -jid] [dict get $ev -error] [dict get $ev -text] }}}
        muc_join room@muc.example.com me
        c muc subject -jid Room@muc.example.com -body "new topic"
        set id [xsearch [lindex [c.conn get_written] end] -get @id]
        foreach from {room@muc.example.com/bob other@muc.example.com room@muc.example.com room@muc.example.com} {
            c.conn feed [j message -from $from -type error -id $id {
                j subject -body "new topic"
                j error -type auth {
                    j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Only moderators"
                }
            }]
        }
        list [expr {$id ne ""}] $::got
    } -result {1 {room@muc.example.com forbidden {Only moderators}}}

test muc-a-refused-subject-that-puts-us-out {the refusal of a subject that says too that we are no longer in the room (110, role none) is both <SubjectFailed> and <Left>} \
    {*}$muc_common \
    -body {
        set ::got {}
        foreach e {<Left> <SubjectFailed>} { tacky listen muc $e [list apply {{e ev} { lappend ::got $e }} $e] }
        muc_join room@muc.example.com me
        c muc subject -jid room@muc.example.com -body "new topic"
        c.conn feed [j message -from room@muc.example.com -type error -id [xsearch [lindex [c.conn get_written] end] -get @id] {
            j error -type cancel { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            j x -ns http://jabber.org/protocol/muc#user { j item -affiliation none -role none; j status -code 110 }
        }]
        update
        lsort $::got
    } -result {<Left> <SubjectFailed>}

test muc-invite-refusal-only-from-its-room {an error bearing our invitation's id from anyone but its room is no refusal} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <InviteFailed> {apply {{ev} { lappend ::got [dict get $ev -jid] }}}
        c muc invite -jid room@muc.example.com -to bob@example.com
        set id [xsearch [lindex [c.conn get_written] end] -get @id]
        c.conn feed [muc_invite_refusal mallory@example.com $id not-allowed]
        c.conn feed [muc_invite_refusal room@muc.example.com unknown-id not-allowed]
        set ::got
    } -result {}

test muc-direct-invite-bounce-is-told {a direct invitation of ours bounced by its addressee or the addressee's unreachable server (s2s, remote-server-timeout) is <InviteFailed>, once} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <InviteFailed> {apply {{ev} { lappend ::got [dict get $ev -jid] [dict get $ev -to] [dict get $ev -error] }}}
        c muc direct_invite -jid room@muc.example.com -to remy@remote.example
        set id [xsearch [lindex [c.conn get_written] end] -get @id]
        # ejabberd's bounce: from the addressee, the s2s link down.
        c.conn feed [muc_invite_refusal remy@remote.example $id remote-server-timeout]
        c.conn feed [muc_invite_refusal remy@remote.example $id remote-server-timeout]
        c muc direct_invite -jid room@muc.example.com -to rosa@far.example
        set id2 [xsearch [lindex [c.conn get_written] end] -get @id]
        # From the addressee's server itself.
        c.conn feed [muc_invite_refusal far.example $id2 remote-server-not-found]
        list [expr {$id ne $id2 && $id ne ""}] $::got
    } -result {1 {room@muc.example.com remy@remote.example remote-server-timeout room@muc.example.com rosa@far.example remote-server-not-found}}

test muc-direct-invite-bounce-only-from-its-addressee {an error bearing our direct invitation's id from anyone but its addressee or the addressee's server is no refusal} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <InviteFailed> {apply {{ev} { lappend ::got [dict get $ev -jid] }}}
        c muc direct_invite -jid room@muc.example.com -to remy@remote.example
        set id [xsearch [lindex [c.conn get_written] end] -get @id]
        c.conn feed [muc_invite_refusal mallory@example.com $id remote-server-timeout]
        c.conn feed [muc_invite_refusal room@muc.example.com $id not-allowed]
        c.conn feed [muc_invite_refusal other.example $id remote-server-timeout]
        set ::got
    } -result {}

test muc-invite-event {<Invite> event fires on incoming invitation} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <Invite> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -from room@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user {
                j invite -from alice@example.com {
                    j reason -body "come join"
                }
                j password -body roompass
            }
        }]
        list [dict get $got -jid] [dict get $got -from] \
             [dict get $got -reason] [dict get $got -password]
    } -result {room@muc.example.com alice@example.com {come join} roompass}

test muc-decline-event {<Decline> event fires on incoming decline} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set got {}
        tacky listen muc <Decline> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -from room@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user {
                j decline -from bob@example.com {
                    j reason -body "busy"
                }
            }
        }]
        list [dict get $got -jid] [dict get $got -from] [dict get $got -reason]
    } -result {room@muc.example.com bob@example.com busy}

# -- Our presence's extensions, the raw presence, hidden rooms ---------------

proc muc_last_presence {} {
    foreach w [lreverse [c.conn get_written]] {
        if {[dict get $w tag] eq "presence"} { return $w }
    }
    return ""
}

# The parts of a presence of ours a module cares about: show, status,
# whether it carries caps, and the tags in the test namespace.
proc muc_presence_parts {p} {
    list [xsearch $p show -get body] [xsearch $p status -get body] \
        [expr {[xsearch $p c -ns http://jabber.org/protocol/caps -get node] ne ""}] \
        [lmap n [xsearch $p * -ns urn:example:ext] {dict get $n tag}]
}

test muc-presence-extension-keeps-show-and-status {a module's extension rides our room presence beside the show and status set before} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc status -jid room@muc.example.com -show away -status lunch
        c muc SetPresenceExtension room@muc.example.com urn:example:ext \
            [list [j thing -ns urn:example:ext]]
        set with [muc_presence_parts [muc_last_presence]]
        c muc status -jid room@muc.example.com -show dnd -status busy
        set later [muc_presence_parts [muc_last_presence]]
        c muc SetPresenceExtension room@muc.example.com urn:example:ext {}
        list $with $later [muc_presence_parts [muc_last_presence]] \
            [xsearch [muc_last_presence] -get @to]
    } -result {{away lunch 1 thing} {dnd busy 1 thing} {dnd busy 1 {}} room@muc.example.com/me}

test muc-nick-change-keeps-extension {a nick change carries the extension and the status} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc status -jid room@muc.example.com -status here
        c muc SetPresenceExtension room@muc.example.com urn:example:ext \
            [list [j thing -ns urn:example:ext]]
        c muc nick -jid room@muc.example.com -nick other
        set p [muc_presence_parts [muc_last_presence]]
        list [xsearch [muc_last_presence] -get @to] $p
    } -result {room@muc.example.com/other {{} here 1 thing}}

test muc-presence-extension-needs-the-room {an extension for a room we are not in sends nothing} \
    {*}$muc_common \
    -body {
        c muc SetPresenceExtension nowhere@muc.example.com urn:example:ext \
            [list [j thing -ns urn:example:ext]]
        llength [c.conn get_written]
    } -result 0

# -- Our presence in the rooms (the protocol audit of 2026-11-19: PA1 #1,
# PA2 M9, L10, L16) ----------------------------------------------------------

# Our presences to $room written so far, each as {to show status caps photo
# idle muc}: caps 1 when it has XEP-0115's <c/>, photo the XEP-0153 update
# (none, not-ready or the hash), idle 1 with a XEP-0319 <idle/>, muc 1 for a
# join.
proc muc_own_room_presences {room} {
    set out {}
    foreach st [c.conn get_written] {
        set to [xsearch $st -get @to]
        if {[dict get $st tag] ne "presence" || $to eq "" || [jid bare $to] ne $room} continue
        if {[xsearch $st -get @type] ne ""} continue
        set photo none
        if {[xsearch $st x -ns vcard-temp:x:update] ne ""} {
            set photo not-ready
            if {[xsearch $st x -ns vcard-temp:x:update photo] ne ""} {
                set photo [xsearch $st x -ns vcard-temp:x:update photo -get body]
            }
        }
        lappend out [list [xsearch $st -get @to] [xsearch $st show -get body] \
            [xsearch $st status -get body] \
            [expr {[xsearch $st c -ns http://jabber.org/protocol/caps -get @ver] ne ""}] \
            $photo [expr {[xsearch $st idle -ns urn:xmpp:idle:1] ne ""}] \
            [expr {[xsearch $st x -ns http://jabber.org/protocol/muc] ne ""}]]
    }
    return $out
}

test muc-join-presence-carries-our-presence \
    {the join's presence carries our show, status, caps and XEP-0153 update beside the muc <x/>} \
    {*}$muc_common \
    -body {
        c presence set -show dnd -status "in a meeting"
        c.conn clear
        c muc join -jid room@muc.example.com -nick me
        muc_own_room_presences room@muc.example.com
    } -result {{room@muc.example.com/me dnd {in a meeting} 1 not-ready 0 1}}

test muc-our-presence-change-reaches-every-joined-room-once \
    {on a live stream a change of our presence goes to each room we are in, once for the changes of one turn, and to a room still joining once it is in} \
    {*}$muc_common \
    -body {
        c.conn fire_state connected
        muc_join a@muc.example.com me
        muc_join b@muc.example.com me
        c muc join -jid c@muc.example.com -nick me
        muc_info_answer c@muc.example.com $::muc_features
        c.conn clear
        c presence set -show away -status brb
        c presence set_idle -since [clock microseconds]
        update idletasks
        set out [list [muc_own_room_presences a@muc.example.com] \
            [muc_own_room_presences b@muc.example.com] [muc_own_room_presences c@muc.example.com]]
        c.conn feed [muc_presence from c@muc.example.com/me self 1]
        lappend out [muc_own_room_presences c@muc.example.com]
    } -result {{{a@muc.example.com/me away brb 1 not-ready 1 0}} {{b@muc.example.com/me away brb 1 not-ready 1 0}} {} {{c@muc.example.com/me away brb 1 not-ready 1 0}}}

test muc-our-presence-unchanged-sends-a-room-nothing \
    {a <Own> that leaves what the room has as it was writes nothing to the room, and a room that is in with our presence as it stands gets no second one} \
    {*}$muc_common \
    -body {
        c.conn fire_state connected
        c presence set -show away
        muc_join room@muc.example.com me
        update idletasks
        c.conn clear
        c presence set -show away
        update idletasks
        muc_own_room_presences room@muc.example.com
    } -result {}

test muc-our-presence-while-the-link-is-down-goes-at-the-resume \
    {a change while the link is down is not written to the rooms then, and goes once the stream resumes} \
    {*}$muc_common \
    -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_state connected
        muc_join room@muc.example.com me
        c.conn fire_state waiting
        c.conn clear
        c presence set -show xa
        update idletasks
        set down [muc_own_room_presences room@muc.example.com]
        c.conn fire_ready 1
        update idletasks
        list $down [lmap p [muc_own_room_presences room@muc.example.com] { lindex $p 1 }]
    } -result {{} xa}

test muc-our-photo-hash-reaches-the-rooms \
    {once our vCard photo is known the rooms we are in get its XEP-0153 hash, and the next join carries it} \
    {*}$muc_common \
    -body {
        c.conn fire_state connected
        muc_join room@muc.example.com me
        c.conn clear
        c presence ownPhoto 0123456789abcdef0123456789abcdef01234567
        update idletasks
        set out [lmap p [muc_own_room_presences room@muc.example.com] { lindex $p 4 }]
        c.conn clear
        c muc join -jid other@muc.example.com -nick me
        lappend out [lmap p [muc_own_room_presences other@muc.example.com] { lindex $p 4 }]
    } -result {0123456789abcdef0123456789abcdef01234567 0123456789abcdef0123456789abcdef01234567}

test muc-a-feature-change-reaches-the-rooms-with-the-new-ver \
    {a change of our own disco features sends the rooms we are in our presence with the new caps ver} \
    {*}$muc_common \
    -body {
        c.conn fire_state connected
        muc_join room@muc.example.com me
        update idletasks
        c.conn clear
        c caps addFeature urn:example:new
        update idletasks
        set ps {}
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq "room@muc.example.com/me"} {
                lappend ps [xsearch $st c -ns http://jabber.org/protocol/caps -get @ver]
            }
        }
        expr {$ps eq [list [dict get [c caps own] ver]]}
    } -result 1

test muc-a-rooms-own-status-outlives-our-presence-changes \
    {a show and status `muc status` set for one room stay on it when our presence changes, which still brings the room the new idle time} \
    {*}$muc_common \
    -body {
        c.conn fire_state connected
        muc_join room@muc.example.com me
        c muc status -jid room@muc.example.com -show chat -status "ask me"
        c.conn clear
        set saved $::tacky_muc::OwnIdleMs
        set ::tacky_muc::OwnIdleMs 20
        try {
            c presence set -show away -status gone
            c presence set_idle -since [clock microseconds]
            update idletasks
            muc_pass 60
        } finally {
            set ::tacky_muc::OwnIdleMs $saved
        }
        muc_own_room_presences room@muc.example.com
    } -result {{room@muc.example.com/me chat {ask me} 1 not-ready 1 0}}

test muc-status-with-no-arguments-follows-our-presence-again     {`muc status` with neither show nor status drops the room's own: the room gets our presence as it stands, and follows its changes again} \
    {*}$muc_common \
    -body {
        c.conn fire_state connected
        c presence set -show away -status gone
        muc_join room@muc.example.com me
        c muc status -jid room@muc.example.com -show chat -status "ask me"
        c.conn clear
        c muc status -jid room@muc.example.com
        set out [muc_own_room_presences room@muc.example.com]
        c.conn clear
        c presence set -show dnd -status busy
        update idletasks
        lappend out {*}[muc_own_room_presences room@muc.example.com]
    } -result {{room@muc.example.com/me away gone 1 not-ready 0 0} {room@muc.example.com/me dnd busy 1 not-ready 0 0}}

test muc-an-idle-change-alone-waits-and-a-switch-back-sends-nothing     {a change of our XEP-0319 idle time alone reaches the rooms only after OwnIdleMs, so idle and back within it writes the rooms nothing; one that stays goes once; a show change goes at once} \
    {*}$muc_common \
    -body {
        set saved $::tacky_muc::OwnIdleMs
        set ::tacky_muc::OwnIdleMs 40
        try {
            c.conn fire_state connected
            muc_join a@muc.example.com me
            muc_join b@muc.example.com me
            update idletasks
            c.conn clear
            c presence set_idle -since [clock microseconds]
            update idletasks
            set out [llength [muc_own_room_presences a@muc.example.com]]
            c presence set_idle -since 0
            update idletasks
            muc_pass 100
            lappend out [llength [muc_own_room_presences a@muc.example.com]]
            c presence set_idle -since [clock microseconds]
            update idletasks
            muc_pass 100
            lappend out [muc_own_room_presences a@muc.example.com] [muc_own_room_presences b@muc.example.com]
            c.conn clear
            c presence set -show away
            update idletasks
            lappend out [muc_own_room_presences a@muc.example.com]
        } finally {
            set ::tacky_muc::OwnIdleMs $saved
        }
    } -result {0 0 {{a@muc.example.com/me {} {} 1 not-ready 1 0}} {{b@muc.example.com/me {} {} 1 not-ready 1 0}} {{a@muc.example.com/me away {} 1 not-ready 1 0}}}

test muc-raw-presence-on-the-bus {every available occupant presence reaches the bus raw, its real JID recorded first} \
    {*}$muc_common \
    -body {
        set ::raw {}
        c bus subscribe rawtest muc:presence {apply {{args} {
            lappend ::raw [list [dict get $args -nick] [dict get $args -self] \
                [xsearch [dict get $args -stanza] thing -ns urn:example:ext -get tag] \
                [c muc RealJid [dict get $args -jid] [dict get $args -nick]]]
        }}}
        muc_join room@muc.example.com me
        set p [muc_presence from room@muc.example.com/bob self 0 jid bob@example.com/desk]
        dict lappend p children [j thing -ns urn:example:ext]
        c.conn feed $p
        c bus unsubscribe rawtest
        set ::raw
    } -result {{me 1 {} {}} {bob 0 thing bob@example.com/desk}}

# A room tacky holds for itself: what happens in it never reaches the host.
proc muc_hidden_join {room nick args} {
    set ::hidden_result ""
    c muc JoinHidden -jid $room -nick $nick -history {maxstanzas 0} \
        -command {apply {{r} { set ::hidden_result $r }}}
    c.conn feed [muc_presence from $room/$nick self 1 {*}$args]
}

test muc-hidden-room-stays-off-the-wire-api {a hidden room's events go on the bus alone, it is not listed, and its messages are not stored} \
    {*}$muc_common \
    -body {
        set ::host {}
        set ::bus {}
        tacky listen muc <Joined> {apply {{ev} { lappend ::host Joined }}}
        tacky listen muc <Presence> {apply {{ev} { lappend ::host Presence }}}
        tacky listen muc <Left> {apply {{ev} { lappend ::host Left }}}
        c bus subscribe hiddentest mucHidden:<Joined> {apply {{args} { lappend ::bus Joined }}}
        c bus subscribe hiddentest mucHidden:<Left> {apply {{args} { lappend ::bus Left }}}
        c bus subscribe hiddentest mucHidden:presence {apply {{args} { lappend ::bus presence }}}
        muc_hidden_join call@muc.example.com h1
        set rooms [c muc rooms]
        c.conn feed [j message -from call@muc.example.com/bob -type groupchat {
            j body -body "hello"
        }]
        c muc leave -jid call@muc.example.com
        c.conn feed [muc_presence from call@muc.example.com/h1 self 1 type unavailable]
        c bus unsubscribe hiddentest
        set db [[c store] db]
        list $::host $::bus $rooms \
            [$db onecolumn {SELECT count(*) FROM chat_message WHERE kind='message'}]
    } -result {{} {Joined presence Left} {} 0}

test muc-hidden-join-answers {a hidden join answers with whether the room was made for us, or the refusal's condition} \
    {*}$muc_common \
    -body {
        muc_hidden_join one@muc.example.com h1 codes 201
        set made $::hidden_result
        set ::hidden_result ""
        c muc JoinHidden -jid two@muc.example.com -nick h2 \
            -command {apply {{r} { set ::hidden_result $r }}}
        c.conn feed [j presence -from two@muc.example.com/h2 -type error {
            j error -type auth {
                j registration-required -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        list $made $::hidden_result [c muc IsHidden one@muc.example.com]
    } -result {{jid one@muc.example.com nick h1 created 1} {error registration-required} 1}

test muc-hidden-join-over-own-room-refused {a hidden join of a room we are joining as ourselves is refused, and our join goes on} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set ::hidden_result ""
        c muc JoinHidden -jid room@muc.example.com -nick h1 \
            -command {apply {{r} { set ::hidden_result $r }}}
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        list $::hidden_result [c muc IsHidden room@muc.example.com] [c muc rooms]
    } -result {{error conflict} 0 room@muc.example.com}

# The last IQ written to $to whose payload is in $ns.
proc muc_iq_to {to ns} {
    foreach w [lreverse [c.conn get_written]] {
        if {[dict get $w tag] eq "iq" && [xsearch $w -get @to] eq $to
                && [xsearch $w query -ns $ns -get node] ne ""} { return $w }
    }
    return ""
}

proc muc_owner_form {} {
    j query -ns http://jabber.org/protocol/muc#owner {
        j x -ns jabber:x:data -type form {
            j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/muc#roomconfig }
            j field -var muc#roomconfig_membersonly -type boolean { j value -body 0 }
            j field -var muc#roomconfig_whois -type list-single { j value -body moderators }
        }
    }
}

test muc-create-room-configures-then-opens {a room made for us is configured before its caller hears of it} \
    {*}$muc_common \
    -body {
        set ::made ""
        c muc CreateRoom -jid new@muc.example.com -nick h1 \
            -config {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone muc#roomconfig_publicroom 0} \
            -command {apply {{r} { set ::made $r }}} \
            -onerror {apply {{e} { set ::made "error: $e" }}}
        c.conn feed [muc_presence from new@muc.example.com/h1 self 1 \
            role moderator affiliation owner codes 201]
        set get [muc_iq_to new@muc.example.com http://jabber.org/protocol/muc#owner]
        c.conn feed [j iq -type result -from new@muc.example.com -id [xsearch $get -get @id] {
            j #as-is [muc_owner_form]
        }]
        set before $::made
        set set [muc_iq_to new@muc.example.com http://jabber.org/protocol/muc#owner]
        set form [::tacky::forms::parse [xsearch $set query x -ns jabber:x:data -get node]]
        set values [lmap f [dict get $form fields] {list [dict get $f var] [dict get $f value]}]
        c.conn feed [j iq -type result -from new@muc.example.com -id [xsearch $set -get @id]]
        list $before [dict get $form type] $values $::made [c muc IsHidden new@muc.example.com]
    } -result {{} submit {{FORM_TYPE http://jabber.org/protocol/muc#roomconfig} {muc#roomconfig_membersonly 1} {muc#roomconfig_whois anyone}} new@muc.example.com 1}

test muc-create-room-without-a-form-is-left {a new room whose service will not give us its configuration form is left half made, and the caller told why} \
    {*}$muc_common \
    -body {
        set ::made ""
        c muc CreateRoom -jid new@muc.example.com -nick h1 \
            -config {muc#roomconfig_membersonly 1} \
            -command {apply {{r} { set ::made $r }}} \
            -onerror {apply {{e} { set ::made "error: $e" }}}
        c.conn feed [muc_presence from new@muc.example.com/h1 self 1 \
            role moderator affiliation owner codes 201]
        set get [muc_iq_to new@muc.example.com http://jabber.org/protocol/muc#owner]
        c.conn feed [j iq -type error -from new@muc.example.com -id [xsearch $get -get @id] {
            j error -type cancel { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list $::made [xsearch [muc_last_presence] -get @to] [xsearch [muc_last_presence] -get @type]
    } -result {{error: no configuration form: You do not have permission to do that} new@muc.example.com/h1 unavailable}

test muc-create-room-existing-is-an-error {a room that was already there is left and the caller told} \
    {*}$muc_common \
    -body {
        set ::made ""
        c muc CreateRoom -jid old@muc.example.com -nick h1 \
            -command {apply {{r} { set ::made $r }}} \
            -onerror {apply {{e} { set ::made "error: $e" }}}
        c.conn feed [muc_presence from old@muc.example.com/h1 self 1]
        list $::made [xsearch [muc_last_presence] -get @type]
    } -result {{error: room already exists} unavailable}

test muc-find-service {our server's MUC service is the item that says it is a text conference, asked once} \
    {*}$muc_common \
    -body {
        set ::svc {}
        c muc FindService -command {apply {{s} { lappend ::svc $s }}}
        c muc FindService -command {apply {{s} { lappend ::svc $s }}}
        set items [muc_iq_to test.example.com http://jabber.org/protocol/disco#items]
        c.conn feed [j iq -type result -from test.example.com -id [xsearch $items -get @id] {
            j query -ns http://jabber.org/protocol/disco#items {
                j item -jid upload.test.example.com
                j item -jid conference.test.example.com
            }
        }]
        set i1 [muc_iq_to upload.test.example.com http://jabber.org/protocol/disco#info]
        c.conn feed [j iq -type result -from upload.test.example.com -id [xsearch $i1 -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category store -type file
            }
        }]
        set i2 [muc_iq_to conference.test.example.com http://jabber.org/protocol/disco#info]
        c.conn feed [j iq -type result -from conference.test.example.com -id [xsearch $i2 -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
            }
        }]
        c muc FindService -command {apply {{s} { lappend ::svc $s }}}
        set ::svc
    } -result {conference.test.example.com conference.test.example.com conference.test.example.com}

test muc-find-service-none {a server with no MUC service answers ""} \
    {*}$muc_common \
    -body {
        set ::svc unset
        c muc FindService -command {apply {{s} { set ::svc $s }}}
        set items [muc_iq_to test.example.com http://jabber.org/protocol/disco#items]
        c.conn feed [j iq -type result -from test.example.com -id [xsearch $items -get @id] {
            j query -ns http://jabber.org/protocol/disco#items
        }]
        set ::svc
    } -result {}

# A gateway that serves its network's groups as rooms says conference/text
# beside its gateway identity (tackygram: gateway/telegram); our own rooms
# never go there.
test muc-find-service-skips-a-gateway {a text conference service that is also a gateway is passed over} \
    {*}$muc_common \
    -body {
        set ::svc unset
        c muc FindService -command {apply {{s} { set ::svc $s }}}
        set items [muc_iq_to test.example.com http://jabber.org/protocol/disco#items]
        c.conn feed [j iq -type result -from test.example.com -id [xsearch $items -get @id] {
            j query -ns http://jabber.org/protocol/disco#items {
                j item -jid telegram.test.example.com
                j item -jid conference.test.example.com
            }
        }]
        set i1 [muc_iq_to telegram.test.example.com http://jabber.org/protocol/disco#info]
        c.conn feed [j iq -type result -from telegram.test.example.com -id [xsearch $i1 -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category gateway -type telegram
                j identity -category conference -type text
            }
        }]
        set i2 [muc_iq_to conference.test.example.com http://jabber.org/protocol/disco#info]
        c.conn feed [j iq -type result -from conference.test.example.com -id [xsearch $i2 -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
            }
        }]
        set ::svc
    } -result conference.test.example.com

# An error reply to the probe (offline, the account disabled, the server
# refusing disco) is not "no MUC service": the waiters hear "" now and the
# next caller asks again (upstream tacky 987b643).
test muc-find-service-items-error-is-not-cached {a refused items probe answers "" and is asked again by the next caller} \
    {*}$muc_common \
    -body {
        set ::svc unset
        c muc FindService -command {apply {{s} { set ::svc $s }}}
        set items [muc_iq_to test.example.com http://jabber.org/protocol/disco#items]
        c.conn feed [j iq -type error -from test.example.com -id [xsearch $items -get @id] {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set first $::svc
        c.conn clear
        c muc FindService -command {apply {{s} { set ::svc $s }}}
        list $first [expr {[muc_iq_to test.example.com http://jabber.org/protocol/disco#items] ne ""}]
    } -result {{} 1}

test muc-find-service-info-error-is-not-cached {an item whose identity could not be read leaves the answer open; a server that says it has none is remembered} \
    {*}$muc_common \
    -body {
        set ::svc unset
        c muc FindService -command {apply {{s} { set ::svc $s }}}
        set items [muc_iq_to test.example.com http://jabber.org/protocol/disco#items]
        c.conn feed [j iq -type result -from test.example.com -id [xsearch $items -get @id] {
            j query -ns http://jabber.org/protocol/disco#items {
                j item -jid conference.test.example.com
            }
        }]
        set i1 [muc_iq_to conference.test.example.com http://jabber.org/protocol/disco#info]
        c.conn feed [j iq -type error -from conference.test.example.com -id [xsearch $i1 -get @id] {
            j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set first $::svc
        c.conn clear
        c muc FindService -command {apply {{s} { set ::svc $s }}}
        set asked [expr {[muc_iq_to test.example.com http://jabber.org/protocol/disco#items] ne ""}]
        set items [muc_iq_to test.example.com http://jabber.org/protocol/disco#items]
        c.conn feed [j iq -type result -from test.example.com -id [xsearch $items -get @id] {
            j query -ns http://jabber.org/protocol/disco#items
        }]
        c.conn clear
        c muc FindService -command {apply {{s} { set ::svc $s }}}
        list $first $asked $::svc [llength [c.conn get_written]]
    } -result {{} 1 {} 0}

# -- Invites kept as messages -------------------------------------------------

# A relayed invite, as a room sends it: from the room's bare JID, naming who
# asked. body "" leaves the <body> out, inviter "" the @from.
proc muc_invite {args} {
    set o [dict merge {from room@muc.example.com inviter alice@example.com/phone
                       reason "come join" password roompass
                       body "alice invites you" sid ""} $args]
    j message -from [dict get $o from] -to user@test.example.com {
        if {[dict get $o sid] ne ""} {
            j stanza-id -ns urn:xmpp:sid:0 -by user@test.example.com \
                -id [dict get $o sid]
        }
        j x -ns http://jabber.org/protocol/muc#user {
            set invAttrs {}
            if {[dict get $o inviter] ne ""} {
                lappend invAttrs -from [dict get $o inviter]
            }
            j invite {*}$invAttrs {
                if {[dict get $o reason] ne ""} {
                    j reason -body [dict get $o reason]
                }
            }
            if {[dict get $o password] ne ""} {
                j password -body [dict get $o password]
            }
        }
        if {[dict get $o body] ne ""} {
            j body -body [dict get $o body]
        }
    }
}

proc muc_direct_invite {from args} {
    j message -from $from -to user@test.example.com {
        j x -ns jabber:x:conference -jid room@muc.example.com {*}$args
    }
}

# The newest stored message of $chat as the host gets it, or "".
proc muc_latest {chat} {
    lindex [dict get [c message messagestore get latest $chat] messages] end
}

proc muc_invite_ts {chat} {
    dict get [muc_latest $chat] timestamp
}

# Rows stored under $chat (holes left out).
proc muc_rows {chat} {
    set db [[c store] db]
    $db onecolumn {SELECT count(*) FROM chat_message
        WHERE chat_jid=$chat AND kind='message'}
}

# Every <Edited> from here on, as {jid state}.
proc muc_watch_edits {} {
    set ::edits {}
    tacky listen message <Edited> {apply {{ev} {
        lappend ::edits [list [dict get $ev -jid] \
            [dict get $ev -message content state]]
    }}}
}

test muc-invite-stored-in-room-chat {a relayed invite is kept in the room's own chat, naming us} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_invite sid inv-1]
        set m [muc_latest room@muc.example.com?join]
        set db [[c store] db]
        list [dict get $m from_jid] [dict get $m content] \
             [muc_rows room@muc.example.com] [muc_rows alice@example.com] \
             [$db onecolumn {SELECT mentions_me FROM chat_message
                             WHERE chat_jid='room@muc.example.com?join'}]
    } -result {room@muc.example.com {type invite room room@muc.example.com inviter alice@example.com reason {come join} state pending body {alice@example.com invites you to the room room@muc.example.com}} 0 0 1}

test muc-invites-are-told-again-when-the-bookmarks-go \
    {the bookmark list cleared: every invitation to a room, relayed or the inviter's own, is told again, an invite to a call is not} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_invite sid inv-1]
        c.conn feed [muc_direct_invite bob@example.com/laptop]
        c.conn feed [j message -type chat -id c1 -from carol@example.com/a -to user@test.example.com {
            j invite -ns urn:xmpp:call-invites:0 -id c1 {
                j muji -ns urn:xmpp:jingle:muji:0 -room call@muc.example.com
            }
        }]
        muc_watch_edits
        c emit bookmarks <Changed> -action clear
        list [lsort $::edits] [dict get [muc_latest carol@example.com] content type]
    } -result {{{bob@example.com pending} {room@muc.example.com?join pending}} call_invite}

test muc-invite-event-stays {a relayed invite still fires <Invite> beside the stored row} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <Invite> {apply {{ev} { set ::got [dict get $ev -jid] }}}
        c.conn feed [muc_invite]
        list $got [muc_rows room@muc.example.com?join]
    } -result {room@muc.example.com 1}

test muc-invite-without-inviter {a relayed invite naming nobody still goes to the room} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_invite inviter "" password ""]
        set content [dict get [muc_latest room@muc.example.com?join] content]
        list [dict get $content type] [dict get $content inviter] [dict get $content body]
    } -result {invite {} {Invitation to the room room@muc.example.com}}

test muc-invite-bodyless {a relayed invite without a body still gets one} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_invite body ""]
        dict get [muc_latest room@muc.example.com?join] content body
    } -result {alice@example.com invites you to the room room@muc.example.com}

# Interop vm/batch-2 (libtacky issue 28): ejabberd writes the room's
# password into the body it puts on a relayed invite; a stored body is
# what a host previews and notifies with. The row reads in our own words,
# the password only in the store for accept_invite.
test muc-invite-own-words-not-the-servers {a relayed invite's row carries our wording, never the server's body with the room password} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_invite body \
            "alice@example.com/phone invites you to the room room@muc.example.com, the password is 'roompass'"]
        set m [muc_latest room@muc.example.com?join]
        set db [[c store] db]
        set stored [$db onecolumn {SELECT body FROM chat_message
                                   WHERE chat_jid='room@muc.example.com?join'}]
        list [dict get $m content body] [string first roompass $stored] \
             [string first roompass [dict get $m content]]
    } -result {{alice@example.com invites you to the room room@muc.example.com} -1 -1}

test muc-direct-invite-own-words {a direct invite's row carries our wording, not the inviter's body} \
    {*}$muc_common \
    -body {
        c.conn feed [j message -from bob@example.com/laptop -to user@test.example.com {
            j x -ns jabber:x:conference -jid room@muc.example.com -password 1234
            j body -body "come in, the password is 1234"
        }]
        set m [muc_latest bob@example.com]
        set db [[c store] db]
        set stored [$db onecolumn {SELECT body FROM chat_message
                                   WHERE chat_jid='bob@example.com'}]
        list [dict get $m content body] [string first 1234 $stored]
    } -result {{bob@example.com invites you to the room room@muc.example.com} -1}

# The user, 2026-11-10: "View XML" of an invite shows no room password.
# The stanza is kept as it came but for it: the <password/>, a direct
# invite's password attribute, and ejabberd's words of it in the body.
test muc-invite-raw-xml-hides-the-password {an invite's kept stanza shows "[hidden]" for the room password, which stays in the invite to join by} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_invite sid inv-x body \
            "alice@example.com/phone invites you to the room room@muc.example.com, the password is 'roompass'"]
        c.conn feed [j message -from bob@example.com/laptop -to user@test.example.com {
            j x -ns jabber:x:conference -jid room@muc.example.com -password 1234 -reason hi
        }]
        set db [[c store] db]
        set relayed [$db onecolumn {SELECT raw_xml FROM chat_message
                                    WHERE chat_jid='room@muc.example.com?join'}]
        set direct [$db onecolumn {SELECT raw_xml FROM chat_message
                                   WHERE chat_jid='bob@example.com'}]
        set ts [muc_invite_ts room@muc.example.com?join]
        list [string first roompass $relayed] [string first 1234 $direct] \
             [regexp {<password>\[hidden\]</password>} $relayed] \
             [regexp {the password is '\[hidden\]'} $relayed] \
             [regexp {password='\[hidden\]'} $direct] \
             [regexp {reason='hi'} $direct] \
             [dict get [c message messagestore inviteAt room@muc.example.com?join $ts] invite password]
    } -result {-1 -1 1 1 1 1 roompass}

# An rc9 store (interop vm/batch-2, issue 28): the host opened the room's
# bare JID as a contact, and its archive page filed the room's relayed
# invite in a 1:1 chat with the room, password and all.
proc muc_rc9_invite_row {chat ts {body ""}} {
    if {$body eq ""} {
        set body "alice@example.com/phone invites you to the room room@muc.example.com, the password is 'roompass'"
    }
    dict create timestamp $ts chat_jid $chat from_jid room@muc.example.com \
        body $body server_id s-$ts own_id "" \
        raw_xml "<message xmlns='jabber:client' from='room@muc.example.com' to='user@test.example.com'><x xmlns='http://jabber.org/protocol/muc#user'><invite from='alice@example.com/phone'><reason>come join</reason></invite><password>roompass</password></x><x xmlns='jabber:x:conference' jid='room@muc.example.com'/><body>$body</body></message>" \
        invite {kind room room room@muc.example.com inviter alice@example.com reason {come join} password roompass decline_to alice@example.com}
}

proc muc_tidy_again {} {
    [c store] commit [list [::tacky::core::storage::op_module_delete \
        [c account_id] message invites_tidied]]
    c message TidyInvites
}

test muc-tidy-reads-the-password-of-an-invite-kept-without-it {an old invite whose row names no password: the one in its stanza is hidden in the body too} \
    {*}$muc_common \
    -body {
        set row [muc_rc9_invite_row room@muc.example.com?join 1000001]
        c message messagestore store [list [dict replace $row invite [dict remove [dict get $row invite] password]]]
        muc_tidy_again
        set kept [[[c store] db] eval {SELECT body, raw_xml FROM chat_message
            WHERE chat_jid='room@muc.example.com?join'}]
        list [string first roompass $kept] [regexp -all {the password is '\[hidden\]'} $kept]
    } -result {-1 2}

test muc-tidy-drops-an-rc9-room-contact {once, a 1:1 chat with a known room holding only its relayed invites is removed, told as <Remove>, and every invite's kept stanza loses the password} \
    {*}$muc_common \
    -body {
        # One chat per store call: a batch is the first row's chat's.
        c message messagestore store [list [muc_rc9_invite_row room@muc.example.com 1000000]]
        c message messagestore store [list [muc_rc9_invite_row room@muc.example.com?join 1000001]]
        c bookmarks Put [dict create jid room@muc.example.com name "" \
            autojoin 1 nick me password roompass extensions ""]
        set ::removed {}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::removed [dict get $ev -jid] }}}
        muc_tidy_again
        set db [[c store] db]
        set row [$db eval {SELECT body, raw_xml FROM chat_message
                           WHERE chat_jid='room@muc.example.com?join'}]
        set first [list $::removed [muc_rows room@muc.example.com] \
            [$db onecolumn {SELECT count(*) FROM message_archive
                            WHERE chat_jid='room@muc.example.com'}] \
            [string first roompass $row] [regexp {\[hidden\]} $row] \
            [dict get [c message messagestore inviteAt room@muc.example.com?join 1000001] invite password]]
        # Once: a row stored after the tidy is left as it is.
        c message messagestore store [list [muc_rc9_invite_row room@muc.example.com 1000002]]
        c message TidyInvites
        lappend first [muc_rows room@muc.example.com]
    } -result {room@muc.example.com 0 1 -1 1 roompass 1}

test muc-tidy-runs-at-start {the client's start runs the tidy and marks it done} \
    {*}$muc_common \
    -body {
        [c store] module_get_text [c account_id] message invites_tidied
    } -result 1

test muc-tidy-keeps-what-is-in-doubt {the tidy keeps a room chat holding anything but its invites, and one whose room is on no record} \
    {*}$muc_common \
    -body {
        c message messagestore store [list \
            [muc_rc9_invite_row room@muc.example.com 1000000] \
            [dict create timestamp 1000005 chat_jid room@muc.example.com \
                from_jid room@muc.example.com body hello server_id s-x own_id "" raw_xml ""]]
        c bookmarks Put [dict create jid room@muc.example.com name "" \
            autojoin 1 nick me password "" extensions ""]
        set rcOther [muc_rc9_invite_row other@muc.example.com 1000010]
        set rcOther [string map {room@muc.example.com other@muc.example.com} $rcOther]
        c message messagestore store [list $rcOther]
        set ::removed {}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::removed [dict get $ev -jid] }}}
        muc_tidy_again
        list $::removed [muc_rows room@muc.example.com] [muc_rows other@muc.example.com]
    } -result {{} 2 1}

# The tidy reads the account's invite rows once: a room chat it looks at
# reads its own invites by the chat, not every invite of the account
# again (asxpi's 10 GB runs on PR 52: four full scans, 125 s of a first
# unlock). Its SQLite steps beside four such rooms are those beside one,
# over 3,000 rows of other history.
test muc-tidy-reads-the-account-once {the tidy's cost does not grow with the room chats it looks at} \
    {*}$muc_common \
    -body {
        set batch {}
        for {set i 0} {$i < 3000} {incr i} {
            lappend batch [dict create timestamp [expr {5000000000 + $i}] chat_jid bob@example.com \
                from_jid bob@example.com/phone body "filler $i" server_id f-$i own_id "" raw_xml ""]
        }
        c message messagestore store $batch
        set db [[c store] db]
        set ops {}
        foreach k {1 4} {
            for {set r 0} {$r < $k} {incr r} {
                set room r$k-$r@muc.example.com
                set row [string map [list room@muc.example.com $room] \
                    [muc_rc9_invite_row room@muc.example.com [expr {1000000 + $k * 100 + $r}]]]
                c message messagestore store [list $row]
                c bookmarks Put [dict create jid $room name "" autojoin 0 nick me password "" extensions ""]
            }
            set ::tidy_ops 0
            $db progress 100 {incr ::tidy_ops; expr 0}
            muc_tidy_again
            $db progress 0 {}
            lappend ops $::tidy_ops
        }
        lassign $ops one four
        list [expr {$four <= $one + $one / 2 ? "flat" : "grows $one -> $four"}] \
            [muc_rows r4-0@muc.example.com] [muc_rows r4-3@muc.example.com]
    } -result {flat 0 0}

# Since 1.2.8 (an Android QA run of 2026-11-10, app 0.8.0 on 1.2.7): the
# host opened the room's bare JID as a contact (a call-tier notice named
# it so), the room's invite sat in a 1:1 chat with the room, and what the
# person wrote there went to the room as a 1:1 message, refused. The room
# was on no record of this account: TidyInvites (1.2.6) kept the chat.

# One of our own sends in $chat, refused ($status failed) or not.
proc muc_own_row {chat ts body {status failed}} {
    dict create timestamp $ts chat_jid $chat from_jid user@test.example.com \
        body $body server_id "" own_id own-$ts raw_xml "" \
        server_status [expr {$status eq "failed" ? "failed" : ""}] \
        fail_reason [expr {$status eq "failed" ? "not-acceptable" : ""}]
}

# $to answers the last disco#info query with one identity of $category.
proc muc_tidy_info_answer {to category} {
    set q [muc_info_query $to]
    c.conn feed [j iq -type result -from $to -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category $category -type text
        }
    }]
}

test muc-tidy-room-chat-comes-back-as-the-rooms {a 1:1 chat with a room's JID holding its relayed invite and our refused sends, the room on no record, asks the room's disco#info and, as it answers as a conference, files the invite in room?join as the pending request in our words, archives the 1:1 chat and tells it removed} \
    {*}$muc_common \
    -body {
        c message messagestore store [list \
            [muc_rc9_invite_row room@muc.example.com 1000000 \
                "alice@example.com/phone invites you to the room room@muc.example.com"] \
            [muc_own_row room@muc.example.com 1000005 Test]]
        set ::removed {}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::removed [dict get $ev -jid] }}}
        c message TidyRoomChats
        set before [list [muc_rows room@muc.example.com] [muc_rows room@muc.example.com?join]]
        muc_tidy_info_answer room@muc.example.com conference
        set db [[c store] db]
        set m [muc_latest room@muc.example.com?join]
        list $before $::removed [muc_rows room@muc.example.com] \
            [$db onecolumn {SELECT count(*) FROM message_archive
                            WHERE chat_jid='room@muc.example.com'}] \
            [dict get $m content body] [dict get $m content state] \
            [c message messagestore pendingInvite room@muc.example.com?join] \
            [string first roompass [$db eval {SELECT body, raw_xml FROM chat_message
                                              WHERE chat_jid='room@muc.example.com?join'}]]
    } -result {{2 0} room@muc.example.com 0 2 {alice@example.com invites you to the room room@muc.example.com} pending 1 -1}

test muc-tidy-room-chat-of-a-known-room {a 1:1 chat with a bookmarked room's JID holding only our sends is archived and removed at once, nobody asked, and a view open on it told it is cleared} \
    {*}$muc_common \
    -body {
        c message messagestore store [list [muc_own_row room@muc.example.com 1000005 hi sent]]
        c bookmarks Put [dict create jid room@muc.example.com name "" \
            autojoin 0 nick me password "" extensions ""]
        set ::removed {}
        set ::cleared {}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::removed [dict get $ev -jid] }}}
        tacky listen message <Cleared> {apply {{ev} { lappend ::cleared [dict get $ev -jid] }}}
        c message TidyRoomChats
        list $::removed [muc_rows room@muc.example.com] [muc_info_query room@muc.example.com] $::cleared
    } -result {room@muc.example.com 0 {} room@muc.example.com}

test muc-tidy-room-chat-keeps-what-is-in-doubt {a 1:1 chat with a room's JID is kept when it holds anyone's other word, and when the JID answers as no conference} \
    {*}$muc_common \
    -body {
        # Someone's message beside the invite: kept, nobody asked.
        c message messagestore store [list \
            [muc_rc9_invite_row room@muc.example.com 1000000] \
            [dict create timestamp 1000005 chat_jid room@muc.example.com \
                from_jid room@muc.example.com body hello server_id s-x own_id "" raw_xml ""]]
        # A JID that says it invites us to itself and is no room.
        set rcOther [string map {room@muc.example.com other@example.com} \
            [muc_rc9_invite_row other@example.com 1000010]]
        c message messagestore store [list $rcOther]
        c message messagestore store [list [muc_own_row other@example.com 1000020 hey]]
        set ::removed {}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::removed [dict get $ev -jid] }}}
        c message TidyRoomChats
        muc_tidy_info_answer other@example.com account
        list $::removed [muc_info_query room@muc.example.com] \
            [muc_rows room@muc.example.com] [muc_rows other@example.com] \
            [muc_rows other@example.com?join]
    } -result {{} {} 2 2 0}

# Since 1.2.15 (lane PW, 2026-11-16): a captcha-protected room's XEP-0158
# challenges (its body "Your subscription request and/or messages to ... have
# been blocked", a <captcha/> beside it) filed in a 1:1 chat with the room's
# JID, which the host showed as a person's chat.
proc muc_challenge_row {chat ts {from ""}} {
    if {$from eq ""} { set from $chat }
    dict create timestamp $ts chat_jid $chat from_jid $from \
        body "Your subscription request and/or messages to $from have been blocked. To unblock your subscription request, solve the proof of work" \
        server_id "" own_id "" origin_id c$ts \
        raw_xml "<message xmlns='jabber:client' from='$from' to='user@test.example.com/r' id='c$ts'><no-store xmlns='urn:xmpp:hints'/><captcha xmlns='urn:xmpp:captcha'><x xmlns='jabber:x:data' type='form'><field type='hidden' var='FORM_TYPE'><value>urn:xmpp:captcha</value></field></x></captcha><body>blocked</body></message>"
}

foreach {how tidy} {invites muc_tidy_again room-chats {
    c message TidyRoomChats
    muc_tidy_info_answer room@muc.example.com conference
}} {
    test muc-tidy-$how-tells-the-chat-cleared-and-forgets-it {a 1:1 chat with a room taken away by the tidy is told as <Cleared>, and a message arriving there later is new, whatever its stamp} \
        {*}$muc_common \
        -body [string map [list @TIDY@ $tidy @KNOWN@ [expr {$how eq "invites"}]] {
            set chat room@muc.example.com
            c message messagestore store [list [muc_rc9_invite_row $chat 1000000]]
            if {@KNOWN@} { c message messagestore store [list [muc_rc9_invite_row $chat?join 1000001]] }
            c chats OnMessage $chat 2000000
            update idletasks
            set ::cleared {}
            tacky listen message <Cleared> {apply {{ev} { lappend ::cleared [dict get $ev -jid] }}}
            @TIDY@
            set ::news 0
            tacky listen chats <Updated> {apply {{ev} { incr ::news [string equal [dict get $ev -jid] room@muc.example.com] }}}
            c chats OnMessage $chat 1500000
            update idletasks
            list $::cleared $::news
        }] -result {room@muc.example.com 1}
}

test muc-tidy-room-chat-of-challenges-comes-back-as-the-rooms {a 1:1 chat with a room's JID holding only the room's CAPTCHA challenges (and our refused sends) asks the room's disco#info, unknown, or goes at once, bookmarked: archived and told removed} \
    {*}$muc_common \
    -body {
        c message messagestore store [list [muc_challenge_row room@muc.example.com 1000000] \
            [muc_challenge_row room@muc.example.com 1000001]]
        c message messagestore store [list [muc_own_row room@muc.example.com 1000005 hi]]
        c message messagestore store [list [muc_challenge_row known@muc.example.com 1000010]]
        c bookmarks Put [dict create jid known@muc.example.com name "" \
            autojoin 1 nick me password "" extensions ""]
        set ::removed {}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::removed [dict get $ev -jid] }}}
        c message TidyRoomChats
        set before [list $::removed [muc_rows room@muc.example.com] [muc_rows known@muc.example.com]]
        muc_tidy_info_answer room@muc.example.com conference
        list $before [lsort $::removed] [muc_rows room@muc.example.com]
    } -result {{known@muc.example.com 3 0} {known@muc.example.com room@muc.example.com} 0}

test muc-tidy-room-chat-of-challenges-keeps-what-is-in-doubt {a challenge row from someone else than the chat's own JID, or another word of the room's beside its challenges, keeps the chat} \
    {*}$muc_common \
    -body {
        c message messagestore store [list [muc_challenge_row room@muc.example.com 1000000] \
            [dict create timestamp 1000005 chat_jid room@muc.example.com \
                from_jid room@muc.example.com body hello server_id s-x own_id "" raw_xml ""]]
        c message messagestore store [list [muc_challenge_row bob@example.com 1000010 other@muc.example.com]]
        set ::removed {}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::removed [dict get $ev -jid] }}}
        c message TidyRoomChats
        list $::removed [muc_rows room@muc.example.com] [muc_rows bob@example.com] \
            [muc_info_query bob@example.com]
    } -result {{} 2 1 {}}

# The user, 2026-11-18 (app 0.8.11): a room's notice opened a 1:1 chat with
# discuss@conference.another.im holding the room's words of June and August
# (an older build had filed the room's traffic there), not its challenges.
proc muc_room_word_row {chat ts body} {
    dict create timestamp $ts chat_jid $chat from_jid $chat from_resource alice \
        body $body server_id s-$ts own_id "" origin_id o-$ts \
        raw_xml "<message xmlns='jabber:client' type='groupchat' from='$chat/alice' id='o-$ts'><body>$body</body></message>"
}

test muc-tidy-room-chat-of-a-known-room-takes-back-its-words {a 1:1 chat with the JID of a bookmarked room, or of a room with rows in room?join, holding the room's words is archived and told removed, also with preserve_history off; an unknown JID's is kept} \
    {*}$muc_common \
    -body {
        tacky setting set -key preserve_history -value 0
        c message messagestore store [list [muc_room_word_row room@muc.example.com 1000000 "tried the desktop app"] \
            [muc_room_word_row room@muc.example.com 1000001 "no sound from Android"]]
        c message messagestore store [list [muc_own_row room@muc.example.com 1000005 hi]]
        c bookmarks Put [dict create jid room@muc.example.com name "" \
            autojoin 1 nick me password "" extensions ""]
        # Not bookmarked, its room?join chat holds rows.
        c message messagestore store [list [muc_room_word_row lobby@muc.example.com 1000010 hello]]
        c message messagestore store [list [dict create timestamp 1000011 \
            chat_jid lobby@muc.example.com?join from_jid lobby@muc.example.com/bob \
            body "in the room" server_id s-r own_id "" raw_xml ""]]
        # A JID on no record: someone's words, kept and nobody asked.
        c message messagestore store [list [muc_room_word_row bob@example.com 1000020 hey]]
        set ::removed {}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::removed [dict get $ev -jid] }}}
        c message TidyRoomChats
        set db [[c store] db]
        list [lsort $::removed] [muc_rows room@muc.example.com] [muc_rows lobby@muc.example.com] \
            [muc_rows lobby@muc.example.com?join] [muc_rows bob@example.com] \
            [$db onecolumn {SELECT count(*) FROM message_archive WHERE chat_jid='room@muc.example.com'}] \
            [$db onecolumn {SELECT count(*) FROM message_archive WHERE chat_jid='lobby@muc.example.com'}] \
            [muc_info_query bob@example.com]
    } -result {{lobby@muc.example.com room@muc.example.com} 0 0 1 1 3 1 {}}

# The invite's stanza-id is our archive's, not the room's: honoured, it is
# what keeps a repeat from being stored twice.
test muc-invite-redelivered-once {the same invite relayed twice is stored once} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_invite sid inv-2]
        c.conn feed [muc_invite sid inv-2]
        muc_rows room@muc.example.com?join
    } -result 1

test muc-direct-invite-stored-in-inviter-chat {a bodyless direct invite is kept in the inviter's chat, without its password} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_direct_invite bob@example.com/laptop \
            -reason "we're talking about you" -password 1234]
        set m [muc_latest bob@example.com]
        set db [[c store] db]
        list [dict get $m from_jid] [dict get $m content] \
             [$db onecolumn {SELECT mentions_me FROM chat_message
                             WHERE chat_jid='bob@example.com'}]
    } -result {bob@example.com {type invite room room@muc.example.com inviter bob@example.com reason {we're talking about you} state pending body {bob@example.com invites you to the room room@muc.example.com}} 0}

test muc-invite-in-groupchat-is-no-invite {a jabber:x:conference posted to a room as groupchat is no invite} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -from room@muc.example.com/bob -type groupchat {
            j body -body "join the other room"
            j x -ns jabber:x:conference -jid other@muc.example.com
        }]
        dict get [muc_latest room@muc.example.com?join] content type
    } -result text

test muc-accept-invite-joins {accepting bookmarks the room with the invite's password, and the row reads joined} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_invite sid inv-5]
        muc_watch_edits
        c muc accept_invite -chat room@muc.example.com?join \
            -id [row_id_of c room@muc.example.com?join [muc_invite_ts room@muc.example.com?join]]
        muc_info_answer room@muc.example.com $::muc_features
        set bm [c bookmarks Row room@muc.example.com]
        list [dict get $bm autojoin] [dict get $bm password] $::edits \
             [dict get [muc_latest room@muc.example.com?join] content state]
    } -result {1 roompass {{room@muc.example.com?join joined}} joined}

test muc-accept-invite-refused-takes-the-bookmark-back {M22: a join an accepted invite started that the room refuses for good removes the bookmark accept_invite made, and the invite reads pending again} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_invite sid inv-22]
        c muc accept_invite -chat room@muc.example.com?join \
            -id [row_id_of c room@muc.example.com?join [muc_invite_ts room@muc.example.com?join]]
        catch {muc_info_answer room@muc.example.com $::muc_features}
        set join [lindex [lmap st [c.conn get_written] {
            if {[dict get $st tag] ne "presence" || ![string match room@muc.example.com/* [xsearch $st -get @to]]} continue
            set st
        }] end]
        set to [xsearch $join -get @to]
        c.conn feed [j presence -type error -from $to {
            j x -ns http://jabber.org/protocol/muc
            j error -type auth { j registration-required -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        list [expr {$to ne ""}] [c bookmarks Row room@muc.example.com] \
            [dict get [muc_latest room@muc.example.com?join] content state]
    } -result {1 {} pending}

# The MUX design §5.3: a MUX room's invite carries a single-use token as
# its password, which the native join redeems; the bookmark keeps none.
set NS_MUX https://ns.another.im/mux/0

# $jid's disco#info answer as a MUX service gives it: a `room` (its lobby)
# or a `channel` of $room, $fields its form's; $public its muc_public.
proc mux_info {jid what room fields {public 0}} {
    c.conn feed [j iq -type result -from $jid -id [xsearch [muc_info_query $jid] -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name x
            j feature -var http://jabber.org/protocol/muc
            j feature -var $::NS_MUX
            if {$public} { j feature -var muc_public }
            if {$what eq "room"} {
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body ${::NS_MUX}#room }
                    foreach {k v} $fields { j field -var $k { j value -body $v } }
                }
            }
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body ${::NS_MUX}#channel }
                j field -var kind { j value -body text }
                j field -var room { j value -body $room }
                if {$what eq "channel"} {
                    foreach {k v} $fields { j field -var $k { j value -body $v } }
                }
            }
        }
    }]
}

# The last iq written whose payload is <$tag/>, or "".
proc mux_iq {tag} {
    set found ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st $tag] ne ""} { set found $st }
    }
    return $found
}

test muc-accept-invite-to-a-mux-room-redeems-the-token-natively \
    {accepting an invite to a room whose disco#info says MUX redeems its password by the native join and bookmarks the room without it} \
    {*}$muc_common \
    -body {
        set room proj@mux.example.com
        set NS https://ns.another.im/mux/0
        c.conn feed [muc_invite sid inv-30 from $room password Zk3v]
        c muc accept_invite -chat $room?join -id [row_id_of c $room?join [muc_invite_ts $room?join]]
        set q [muc_info_query $room]
        c.conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name general
                j identity -category pubsub -type service -name Project
                foreach f [list http://jabber.org/protocol/muc $NS urn:xmpp:spaces:0 urn:xmpp:muc-token-invite:0] { j feature -var $f }
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body ${NS}#room }
                    j field -var join-model { j value -body invite }
                }
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body ${NS}#channel }
                    j field -var kind { j value -body text }
                    j field -var room { j value -body $room }
                }
            }
        }]
        set bmBefore [c bookmarks Row $room]
        set join ""
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st join -ns $NS] ne ""} { set join $st }
        }
        c.conn feed [j iq -type result -from $room -id [xsearch $join -get @id] {
            j joined -ns $NS { j nick -ns http://jabber.org/protocol/nick -body me }
        }]
        set bm [c bookmarks Row $room]
        list $bmBefore [xsearch $join join token -get body] [dict get $bm autojoin] [dict get $bm password]
    } -result {{} Zk3v 1 {}}

# An invitation the room relayed (anotherim-server issue #8): the MUX
# room made us a member with it, subscribed to nothing.
test muc-accept-relayed-invite-to-a-mux-room-joins-natively \
    {accepting a relayed invite with no password asks the room what it is: a MUX one is joined natively, subscribed to, then bookmarked; one row, joined; a XEP-0045 room is bookmarked as before} \
    {*}$muc_common \
    -body {
        set room proj@mux.example.com
        c.conn feed [muc_invite sid inv-40 from $room password ""]
        c muc accept_invite -chat $room?join -id [row_id_of c $room?join [muc_invite_ts $room?join]]
        set before [c bookmarks Row $room]
        mux_info $room room $room {join-model invite}
        set join [mux_iq join]
        set mid [c bookmarks Row $room]
        c.conn feed [j iq -type result -from $room -id [xsearch $join -get @id] { j joined -ns $::NS_MUX }]
        c.conn feed [muc_invite sid inv-41 password ""]
        c muc accept_invite -chat room@muc.example.com?join \
            -id [row_id_of c room@muc.example.com?join [muc_invite_ts room@muc.example.com?join]]
        muc_info_answer room@muc.example.com http://jabber.org/protocol/muc
        list $before $mid [xsearch $join -get @to] [llength [xsearch $join join token]] \
            [lmap s [xsearch $join join subscribe] { xsearch $s -get {@channel @level} }] \
            [dict get [c bookmarks Row $room] autojoin] [muc_rows $room?join] \
            [dict get [muc_latest $room?join] content state] \
            [dict get [c bookmarks Row room@muc.example.com] autojoin]
    } -result {{} {} proj@mux.example.com 0 {{proj@mux.example.com all}} 1 1 joined 1}

test muc-accept-relayed-invite-to-a-mux-channel-joins-room-and-channel \
    {accepting a channel's relayed invite, a member already, joins the room natively with the lobby and the channel subscribed, then bookmarks both} \
    {*}$muc_common \
    -body {
        set room proj@mux.example.com
        set ch proj.dev@mux.example.com
        c.conn feed [muc_invite sid inv-42 from $ch password ""]
        c muc accept_invite -chat $ch?join -id [row_id_of c $ch?join [muc_invite_ts $ch?join]]
        mux_info $ch channel $room {privacy inherit}
        set join [mux_iq join]
        c.conn feed [j iq -type result -from $room -id [xsearch $join -get @id] { j joined -ns $::NS_MUX }]
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st pubsub items -get @node] eq "urn:xmpp:spaces:0"} {
                c.conn feed [j iq -type result -from $room -id [xsearch $st -get @id] {
                    j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:spaces:0 }
                }]
            }
        }
        list [xsearch $join -get @to] \
            [lmap s [xsearch $join join subscribe] { xsearch $s -get {@channel @level} }] \
            [dict get [c bookmarks Row $room] autojoin] [dict get [c bookmarks Row $ch] autojoin]
    } -result {proj@mux.example.com {{proj@mux.example.com all} {proj.dev@mux.example.com all}} 1 1}

# $jid's disco#info refused.
proc muc_info_refused {jid condition} {
    c.conn feed [j iq -type error -from $jid -id [xsearch [muc_info_query $jid] -get @id] {
        j error -type cancel { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

# mux-0 §3: a room's address may hold dots, so x.y@D is a channel of x@D
# only where the service says so.
proc mux_preview_answer {to {name ""}} {
    set iq [mux_iq preview]
    if {[xsearch $iq -get @to] ne $to} { return "asked [xsearch $iq -get @to]" }
    if {$name eq ""} {
        c.conn feed [j iq -type error -from $to -id [xsearch $iq -get @id] {
            j error -type auth { j not-authorized -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
    } else {
        c.conn feed [j iq -type result -from $to -id [xsearch $iq -get @id] {
            j preview -ns $::NS_MUX {
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body ${::NS_MUX}#room-info }
                    j field -var name { j value -body $name }
                }
            }
        }]
    }
    return ok
}

test muc-accept-invite-to-a-dotted-address-that-hides \
    {a tokened invite to x.y whose disco#info is refused: the token shown to x, which knows it, is a channel's: x joined natively; known to x.y alone, x.y is a room and joined itself; known to neither, x.y is joined as a XEP-0045 room with it} \
    {*}$muc_common \
    -body {
        set out {}
        foreach {n knows} {1 x 2 xy 3 none} {
            set x a$n@mux.example.com
            set xy a$n.b@mux.example.com
            c.conn feed [muc_invite sid inv-6$n from $xy password Zk3v]
            c muc accept_invite -chat $xy?join -id [row_id_of c $xy?join [muc_invite_ts $xy?join]]
            muc_info_refused $xy item-not-found
            # The service says once what it is.
            if {$n == 1} { muc_info_answer mux.example.com {http://jabber.org/protocol/muc https://ns.another.im/mux/0} }
            lappend out [mux_preview_answer $x [expr {$knows eq "x" ? "X" : ""}]]
            if {$knows ne "x"} { lappend out [mux_preview_answer $xy [expr {$knows eq "xy" ? "XY" : ""}]] }
            if {[set join [mux_iq join]] ne ""} {
                lappend out [xsearch $join -get @to] [xsearch $join join token -get body]
            }
            c.conn clear
            set bm [c bookmarks Row $xy]
            if {$bm ne ""} { lappend out [dict get $bm autojoin] [dict get $bm password] }
        }
        set out
    } -result {ok a1@mux.example.com Zk3v ok ok a2.b@mux.example.com Zk3v ok ok 1 Zk3v}

test muc-accept-invite-shows-the-password-to-the-invitations-room-alone \
    {the password of x.y on a service that is no MUX one, or does not say, its disco#info refused: x is shown nothing and x.y is joined with it} \
    {*}$muc_common \
    -body {
        set out {}
        foreach {n says} {1 muc 2 refused} {
            set xy team.dev@muc$n.example.org
            c.conn feed [muc_invite sid inv-9$n from $xy password S3cret]
            c muc accept_invite -chat $xy?join -id [row_id_of c $xy?join [muc_invite_ts $xy?join]]
            muc_info_refused $xy forbidden
            if {$says eq "muc"} { muc_info_answer muc$n.example.org http://jabber.org/protocol/muc
            } else { muc_info_refused muc$n.example.org service-unavailable }
            foreach st [c.conn get_written] {
                if {[string first S3cret $st] >= 0 && [xsearch $st -get @to] ne ""} {
                    lappend out [xsearch $st -get @to] [dict get $st tag]
                }
            }
            lappend out [dict get [c bookmarks Row $xy] password]
            c.conn clear
        }
        set out
    } -result {team.dev@muc1.example.org/user presence S3cret team.dev@muc2.example.org/user presence S3cret}

# Membership is the bookmark, however it moves: every invite to the room
# follows it, the one in someone's 1:1 as much as the room's own.
test muc-invite-state-follows-membership {an invite's state tracks the room's bookmark} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_invite sid inv-6]
        c.conn feed [muc_direct_invite bob@example.com/laptop]
        muc_watch_edits
        c bookmarks item -jid room@muc.example.com -autojoin 1
        set joined [lsort $::edits]
        set ::edits {}
        c bookmarks item -jid room@muc.example.com -autojoin 0
        list $joined [lsort $::edits]
    } -result {{{bob@example.com joined} {room@muc.example.com?join joined}} {{bob@example.com pending} {room@muc.example.com?join pending}}}

test muc-decline-invite-forgets-room {declining tells the inviter through the room and drops the unjoined room} \
    {*}$muc_common \
    -body {
        set ::gone {}
        tacky listen chatlist <Remove> {apply {{ev} { lappend ::gone [dict get $ev -jid] }}}
        c.conn feed [muc_invite sid inv-3]
        c muc decline_invite -chat room@muc.example.com?join \
            -id [row_id_of c room@muc.example.com?join [muc_invite_ts room@muc.example.com?join]] -reason "not now"
        set m [lindex [c.conn get_written] end]
        list [xsearch $m -get @to] \
             [xsearch $m x -ns http://jabber.org/protocol/muc#user decline -get @to] \
             [xsearch $m x -ns http://jabber.org/protocol/muc#user decline reason -get body] \
             [muc_rows room@muc.example.com?join] $::gone
    } -result {room@muc.example.com alice@example.com {not now} 0 room@muc.example.com?join}

test muc-decline-invite-to-an-occupant-inviter {a relayed invite whose inviter the room names by occupant JID is declined to that occupant JID, not to the room itself (XEP-0045 7.8.2, interop 2026-11-07 on Prosody)} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_invite sid inv-occ inviter room@muc.example.com/Alice]
        set content [dict get [muc_latest room@muc.example.com?join] content]
        c muc decline_invite -chat room@muc.example.com?join \
            -id [row_id_of c room@muc.example.com?join [muc_invite_ts room@muc.example.com?join]]
        set m [lindex [c.conn get_written] end]
        list [dict get $content inviter] [dict get $content body] [xsearch $m -get @to] \
             [xsearch $m x -ns http://jabber.org/protocol/muc#user decline -get @to]
    } -result {{} {Invitation to the room room@muc.example.com} room@muc.example.com room@muc.example.com/Alice}

test muc-decline-invite-keeps-history {declining in a room with history keeps the invite as a record} \
    {*}$muc_common \
    -body {
        c message messagestore store [list [dict create timestamp 1000000 \
            chat_jid room@muc.example.com?join from_jid room@muc.example.com/bob \
            body earlier server_id r-1 own_id "" raw_xml ""]]
        c.conn feed [muc_invite sid inv-4]
        muc_watch_edits
        c muc decline_invite -chat room@muc.example.com?join \
            -id [row_id_of c room@muc.example.com?join [muc_invite_ts room@muc.example.com?join]]
        set entry [lsearch -inline -index 1 [c chatlist get] room@muc.example.com?join]
        list $::edits [muc_rows room@muc.example.com?join] [dict get $entry invited]
    } -result {{{room@muc.example.com?join declined}} 2 0}

test muc-accept-takes-back-a-decline {accepting a declined invite joins and clears the no} \
    {*}$muc_common \
    -body {
        c message messagestore store [list [dict create timestamp 1000000 \
            chat_jid room@muc.example.com?join from_jid room@muc.example.com/bob \
            body earlier server_id r-1 own_id "" raw_xml ""]]
        c.conn feed [muc_invite sid inv-7]
        set ts [muc_invite_ts room@muc.example.com?join]
        c muc decline_invite -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join $ts]
        c muc accept_invite -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join $ts]
        muc_info_answer room@muc.example.com $::muc_features
        set accepted [dict get [muc_latest room@muc.example.com?join] content state]
        c bookmarks item -jid room@muc.example.com -autojoin 0
        list $accepted [dict get [muc_latest room@muc.example.com?join] content state]
    } -result {joined pending}

# XEP-0249 has no decline: nothing goes out, and the message stays the
# inviter's, now marked.
test muc-decline-direct-invite {declining a direct invite sends nothing and keeps the message} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_direct_invite bob@example.com/laptop]
        set before [llength [c.conn get_written]]
        c muc decline_invite -chat bob@example.com \
            -id [row_id_of c bob@example.com [muc_invite_ts bob@example.com]]
        list [expr {[llength [c.conn get_written]] - $before}] \
             [dict get [muc_latest bob@example.com] content state]
    } -result {0 declined}

test muc-invited-room-listed {an unjoined room with a waiting invite is listed, marked invited} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_invite sid inv-8]
        set entry [lsearch -inline -index 1 [c chatlist get] room@muc.example.com?join]
        set before [list [dict get $entry source] [dict get $entry invited]]
        c muc accept_invite -chat room@muc.example.com?join \
            -id [row_id_of c room@muc.example.com?join [muc_invite_ts room@muc.example.com?join]]
        muc_info_answer room@muc.example.com $::muc_features
        set entry [lsearch -inline -index 1 [c chatlist get] room@muc.example.com?join]
        list $before [list [dict get $entry source] [dict get $entry invited]]
    } -result {{free 1} {bookmarks 0}}

test muc-answer-ignores-other-rows {accept and decline leave a row that is no invite alone} \
    {*}$muc_common \
    -body {
        c message messagestore store [list [dict create timestamp 1000000 \
            chat_jid room@muc.example.com?join from_jid room@muc.example.com/bob \
            body earlier server_id r-1 own_id "" raw_xml ""]]
        set before [llength [c.conn get_written]]
        c muc accept_invite -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join 1000000]
        c muc decline_invite -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join 1000000]
        list [expr {[llength [c.conn get_written]] - $before}] \
             [c bookmarks Row room@muc.example.com]
    } -result {0 {}}

# -- Direct invitations (XEP-0249) --------------------------------------------

test muc-direct-invite-event {<Invite> fires on a XEP-0249 direct invitation, same shape as mediated} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <Invite> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -from alice@example.com {
            j x -ns jabber:x:conference \
                -jid room@muc.example.com -reason "come join" -password roompass
        }]
        list [dict get $got -jid] [dict get $got -from] \
             [dict get $got -reason] [dict get $got -password]
    } -result {room@muc.example.com alice@example.com {come join} roompass}

test muc-direct-invite-continue {a direct invite's continue+thread map to -continue like the mediated form} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <Invite> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -from alice@example.com {
            j x -ns jabber:x:conference \
                -jid room@muc.example.com -continue true -thread abc123
        }]
        dict get $got -continue
    } -result abc123

test muc-direct-invite-not-continuing {continue absent means -continue is empty, not the stray thread} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <Invite> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -from alice@example.com {
            j x -ns jabber:x:conference -jid room@muc.example.com
        }]
        dict get $got -continue
    } -result {}

test muc-direct-invite-sends-every-attribute {direct_invite sends a jabber:x:conference <x/> to the invitee with the room, reason, password, continue and thread} \
    {*}$muc_common \
    -body {
        c muc direct_invite -jid Room@MUC.example.com -to bob@example.com \
            -reason "join us" -password pw -continue 1 -thread t1
        set m [lindex [c.conn get_written] end]
        list [dict get $m tag] [xsearch $m -get @to] [xsearch $m -get @type] \
            {*}[lmap a {jid reason password continue thread} {
                xsearch $m x -ns jabber:x:conference -get @$a
            }]
    } -result {message bob@example.com {} room@muc.example.com {join us} pw true t1}

test muc-direct-invite-sends-only-the-room {direct_invite with nothing else carries the room alone} \
    {*}$muc_common \
    -body {
        c muc direct_invite -jid room@muc.example.com -to bob@example.com
        set x [lindex [xsearch [lindex [c.conn get_written] end] x -ns jabber:x:conference] 0]
        lsort [dict keys [dict get $x attrs]]
    } -result {jid}

# The user, 2026-11-10 (r11 LB): a direct invitation carries a body, for a
# client that knows no XEP-0249 and for the archive, worded as a server
# words the one it relays, never with the password, and marked the <x/>'s
# XEP-0428 fallback.
test muc-direct-invite-sends-a-fallback-body {direct_invite carries a body naming us and the room, with the reason and never the password, marked the whole-body XEP-0428 fallback for jabber:x:conference} \
    {*}$muc_common \
    -body {
        c muc direct_invite -jid room@muc.example.com -to bob@example.com \
            -reason "join us" -password s3cret
        set m [lindex [c.conn get_written] end]
        c muc direct_invite -jid room@muc.example.com -to bob@example.com
        set bare [lindex [c.conn get_written] end]
        set fb [lindex [xsearch $m fallback -ns urn:xmpp:fallback:0] 0]
        list [xsearch $m body -get body] [string first s3cret [xsearch $m body -get body]] \
            [xsearch $fb -get @for] [llength [dict getdef $fb children {}]] \
            [xsearch $bare body -get body]
    } -result {{user@test.example.com invites you to the room room@muc.example.com (join us)} -1 jabber:x:conference 0 {user@test.example.com invites you to the room room@muc.example.com}}

# anotherim-server issue #8: a private MUX room is item-not-found to a
# stranger, so a client that asks before it joins (Gajim) dropped a direct
# invitation to it. Every message written since $clear, as {to kind}.
proc mux_invites {} {
    lmap st [c.conn get_written] {
        if {[dict get $st tag] ne "message"} continue
        if {[xsearch $st x -ns jabber:x:conference] ne ""} {
            list [xsearch $st -get @to] direct [xsearch $st x -ns jabber:x:conference -get @password]
        } elseif {[xsearch $st x -ns http://jabber.org/protocol/muc#user invite] ne ""} {
            list [xsearch $st -get @to] room [xsearch $st x -ns http://jabber.org/protocol/muc#user invite -get @to]
        } else continue
    }
}

# The room proj@ and its channel proj.dev@, known here as MUX ones.
proc mux_known {} {
    c mux KeepChannel proj@mux.example.com {room proj@mux.example.com kind text} none
    c mux KeepChannel proj.dev@mux.example.com {room proj@mux.example.com kind text}
    c.conn clear
}

# The token asked for, given.
proc mux_token {} {
    set iq [mux_iq request]
    if {$iq eq ""} { return none }
    c.conn feed [j iq -type result -from [xsearch $iq -get @to] -id [xsearch $iq -get @id] {
        j token -ns urn:xmpp:muc-token-invite:0 -body Zk3v { j invite -ns $::NS_MUX -id a1 }
    }]
    xsearch $iq request invite -get @scope
}

test muc-direct-invite-to-a-private-mux-room-goes-through-the-room \
    {direct_invite to a MUX room neither public nor open is the XEP-0045 invitation through it, with the reason and what it continues, no token made and no direct one beside it; our chat with the invitee keeps it as ours, sent; a refusal is <InviteFailed>} \
    {*}$muc_common \
    -body {
        set room proj@mux.example.com
        mux_known
        set ::got {}
        tacky listen muc <InviteFailed> {apply {{ev} { lappend ::got [dict get $ev -jid] [dict get $ev -to] [dict get $ev -error] }}}
        c muc direct_invite -jid $room -to bob@example.com -reason "join us" -continue 1 -thread t1
        set before [mux_invites]
        mux_info $room room $room {join-model invite}
        set m [lindex [c.conn get_written] end]
        set inv [lindex [xsearch $m x invite] 0]
        set row [muc_latest bob@example.com]
        c.conn feed [muc_invite_refusal $room [xsearch $m -get @id] forbidden]
        list $before [mux_invites] [mux_iq request] \
            [xsearch $inv reason -get body] [xsearch $inv continue -get @thread] \
            [muc_rows bob@example.com] [dict get $row is_outgoing] [dict get $row server_status] \
            [dict get $row content type] [dict get $row content room] [dict get $row content reason] $::got
    } -result {{} {{proj@mux.example.com room bob@example.com}} {} {join us} t1 1 1 {} invite proj@mux.example.com {join us} {proj@mux.example.com bob@example.com forbidden}}

test muc-direct-invite-to-a-mux-room-strangers-see-stays-direct \
    {an open MUX room, a public one, and one that does not say what it is get the direct invitation with a token, as before, and no chat row of our own} \
    {*}$muc_common \
    -body {
        set room proj@mux.example.com
        set out {}
        foreach how {open public error} {
            mux_known
            c muc direct_invite -jid $room -to bob@example.com
            switch -- $how {
                open { mux_info $room room $room {join-model open} }
                public { mux_info $room room $room {join-model invite} 1 }
                error {
                    c.conn feed [j iq -type error -from $room -id [xsearch [muc_info_query $room] -get @id] {
                        j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                    }]
                }
            }
            lappend out [mux_token] [mux_invites]
        }
        lappend out [muc_rows bob@example.com]
    } -result {{} {{bob@example.com direct Zk3v}} {} {{bob@example.com direct Zk3v}} {} {{bob@example.com direct Zk3v}} 0}

test muc-direct-invite-to-a-private-mux-rooms-channel \
    {a channel every member sees is invited to through the channel's own JID; one of its own privacy, which membership does not open, gets the direct invitation with a token scoped to it} \
    {*}$muc_common \
    -body {
        set room proj@mux.example.com
        set ch proj.dev@mux.example.com
        set out {}
        foreach privacy {inherit hats} {
            mux_known
            c muc direct_invite -jid $ch -to bob@example.com
            mux_info $room room $room {join-model invite}
            mux_info $ch channel $room [list privacy $privacy]
            lappend out [mux_token] [mux_invites]
        }
        set out
    } -result {none {{proj.dev@mux.example.com room bob@example.com}} proj.dev@mux.example.com {{bob@example.com direct Zk3v}}}

test muc-direct-invite-with-a-password-to-a-mux-room-stays-direct \
    {an explicit -password goes out at once as a direct invitation, the room asked nothing} \
    {*}$muc_common \
    -body {
        mux_known
        c muc direct_invite -jid proj@mux.example.com -to bob@example.com -password tok
        list [mux_invites] [muc_info_query proj@mux.example.com]
    } -result {{{bob@example.com direct tok}} {}}

test muc-accept-invite-without-a-token-never-joins-another-room \
    {an invite without a password to x.y whose disco#info is refused joins x.y as a room, never x natively, whatever is known of x} \
    {*}$muc_common \
    -body {
        mux_known
        set xy proj.b@mux.example.com
        c.conn feed [muc_invite sid inv-70 from $xy password ""]
        c muc accept_invite -chat $xy?join -id [row_id_of c $xy?join [muc_invite_ts $xy?join]]
        muc_info_refused $xy item-not-found
        list [mux_iq join] [dict get [c bookmarks Row $xy] autojoin]
    } -result {{} 1}

test muc-direct-invite-to-a-dotted-address-asks-what-it-is \
    {direct_invite to x.y, x known as a MUX room, asks x.y what it is first: a room of that name gets a token of its own, a channel one of x scoped to it, and one that does not say goes out as it is} \
    {*}$muc_common \
    -body {
        set room proj@mux.example.com
        set out {}
        foreach {xy how} {proj.a@mux.example.com room proj.c@mux.example.com channel proj.d@mux.example.com error} {
            mux_known
            c muc direct_invite -jid $xy -to bob@example.com
            lappend out [mux_invites]
            switch -- $how {
                room { mux_info $xy room $xy {join-model open}; mux_info $xy room $xy {join-model open} }
                channel { mux_info $xy channel $room {privacy hats}; mux_info $room room $room {join-model open} }
                error { muc_info_refused $xy item-not-found }
            }
            set iq [mux_iq request]
            lappend out [if {$iq ne ""} { xsearch $iq -get @to }] [mux_token] [mux_invites]
        }
        set out
    } -result {{} proj.a@mux.example.com {} {{bob@example.com direct Zk3v}} {} proj@mux.example.com proj.c@mux.example.com {{bob@example.com direct Zk3v}} {} {} none {{bob@example.com direct {}}}}

# What direct_invite sends, as the invitee's libtacky gets it: one row, in
# the inviter's chat, in our words; none with the room's JID, and no
# password in what is kept.
test muc-direct-invite-with-its-body-is-one-row {a direct invitation as direct_invite sends it, body and fallback, is one invite row in the inviter's chat and no chat with the room} \
    {*}$muc_common \
    -body {
        c.conn feed [j message -from bob@example.com/laptop -to user@test.example.com {
            j x -ns jabber:x:conference -jid room@muc.example.com -password s3cret -reason "join us"
            j body -body "bob@example.com invites you to the room room@muc.example.com (join us)"
            j fallback -ns urn:xmpp:fallback:0 -for jabber:x:conference
        }]
        set m [muc_latest bob@example.com]
        set db [[c store] db]
        list [muc_rows bob@example.com] [dict get $m content type] [dict get $m content body] \
            [c message messagestore hasChat room@muc.example.com] \
            [muc_rows room@muc.example.com?join] \
            [$db onecolumn {SELECT count(*) FROM chat_message
                            WHERE body LIKE '%s3cret%' OR raw_xml LIKE '%s3cret%'}]
    } -result {1 invite {bob@example.com invites you to the room room@muc.example.com} 0 0 0}

test muc-direct-invite-refuses-a-non-room {direct_invite to a JID with no localpart, a resource, or a bad invitee sends nothing} \
    {*}$muc_common \
    -body {
        c.conn clear
        list [catch {c muc direct_invite -jid muc.example.com -to bob@example.com}] \
            [catch {c muc direct_invite -jid room@muc.example.com/nick -to bob@example.com}] \
            [catch {c muc direct_invite -jid room@muc.example.com -to "bob @example.com"}] \
            [catch {c muc direct_invite -jid room@muc.example.com -to bob@example.com -continue maybe}] \
            [llength [c.conn get_written]]
    } -result {1 1 1 1 0}

test muc-direct-invite-without-a-room-is-dropped {an incoming jabber:x:conference with no @jid, or one that is no room, is no <Invite> and no error} \
    {*}$muc_common \
    -body {
        set ::got 0
        tacky listen muc <Invite> {apply {{ev} { incr ::got }}}
        foreach attrs {{} {-jid ""} {-jid "not a jid"} {-jid muc.example.com} {-jid room@muc.example.com/nick}} {
            c.conn feed [j message -from alice@example.com/pc {
                j x -ns jabber:x:conference {*}$attrs
            }]
        }
        list $::got [llength [dict get [c message messagestore get latest alice@example.com] messages]]
    } -result {0 0}

test muc-direct-invite-sent-carbon-is-no-invitation {the sent carbon of our own direct invitation is no <Invite> to us} \
    {*}$muc_common \
    -body {
        set ::got 0
        tacky listen muc <Invite> {apply {{ev} { incr ::got }}}
        c.conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from user@test.example.com/phone -to bob@example.com {
                        j x -ns jabber:x:conference -jid room@muc.example.com
                    }
                }
            }
        }]
        set ::got
    } -result 0

test muc-advertises-muc-and-direct-invitations {our disco#info names http://jabber.org/protocol/muc and jabber:x:conference} \
    {*}$muc_common \
    -body {
        c.conn feed [j iq -type get -from peer@example.com/phone -id d1 {
            j query -ns http://jabber.org/protocol/disco#info
        }]
        set features [xsearch [lindex [c.conn get_written] end] query feature -gather @var]
        list [expr {"http://jabber.org/protocol/muc" in $features}] \
            [expr {"jabber:x:conference" in $features}]
    } -result {1 1}

# -- Self-ping on resume (XEP-0410) -------------------------------------------

# Other modules may issue IQs on <Resumed> too (notably push's disco probe).
# Select the self-ping by payload rather than assuming it is the last write.
proc muc_self_ping_iqs {} {
    set pings {}
    foreach iq [c.conn get_written] {
        if {[xsearch $iq -get @type] eq "get"
            && [xsearch $iq ping -ns urn:xmpp:ping] ne ""} {
            lappend pings $iq
        }
    }
    return $pings
}

proc muc_last_self_ping_iq {} {
    lindex [muc_self_ping_iqs] end
}

test muc-self-ping-sent-only-for-joined-rooms-on-resumed \
    {<Resumed> pings every joined room's own occupant, nothing else} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c bus publish <Resumed>; update idletasks
        set iq [muc_last_self_ping_iq]
        list [xsearch $iq -get @type] [xsearch $iq -get @to] \
             [expr {[xsearch $iq ping -ns urn:xmpp:ping] ne ""}]
    } -result {get room@muc.example.com/me 1}

test muc-self-ping-not-sent-to-a-room-the-resume-replay-left \
    {M10: a room whose 307 the server replays right behind <resumed/> is not pinged; the other joined room is} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        muc_join other@muc.example.com me
        c.conn clear
        c bus publish <Resumed>
        c.conn feed [j presence -type unavailable -from room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation none -role none
                j status -code 307
                j status -code 110
            }
        }]
        update idletasks
        list [c muc is_joined -jid room@muc.example.com] \
            [lmap iq [muc_self_ping_iqs] { xsearch $iq -get @to }]
    } -result {0 other@muc.example.com/me}

test muc-self-ping-not-sent-for-unjoined-room \
    {a room whose join never completed is not pinged on resume} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c.conn clear
        c bus publish <Resumed>; update idletasks
        llength [muc_self_ping_iqs]
    } -result 0

test muc-self-ping-result-keeps-room-joined \
    {a successful pong leaves the room's join state alone} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c bus publish <Resumed>; update idletasks
        c.conn feed [j iq -type result -from room@muc.example.com/me \
            -id [xsearch [muc_last_self_ping_iq] -get @id]]
        update idletasks
        c muc is_joined -jid room@muc.example.com
    } -result 1

# Answer the last self-ping with an error of $condition ($kind type).
proc muc_self_ping_error {condition {kind cancel}} {
    set id [xsearch [muc_last_self_ping_iq] -get @id]
    c.conn feed [j iq -type error -id $id -from room@muc.example.com/me {
        j error -type $kind {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }]
    update idletasks
}

# Run $script with the self-ping clock at $tick/$idle/$retry ms, restored
# afterwards whatever the script does.
proc muc_with_ping_clock {tick idle retry script} {
    set old [list $::tacky_muc::PingTickMs $::tacky_muc::PingIdleMs $::tacky_muc::PingRetryMs]
    set ::tacky_muc::PingTickMs $tick
    set ::tacky_muc::PingIdleMs $idle
    set ::tacky_muc::PingRetryMs $retry
    try {
        uplevel 1 $script
    } finally {
        lassign $old ::tacky_muc::PingTickMs ::tacky_muc::PingIdleMs ::tacky_muc::PingRetryMs
    }
}

# The stream up (bound and fresh), as the self-pings need since 2026-11-07:
# none is made while the iq module is not live.
proc muc_ping_stream_up {} {
    c.conn configure -bound-jid user@test.example.com/res
    c.conn fire_ready 0
    update
}

proc muc_wait {ms} {
    muc_pass $ms
}

test muc-self-ping-item-not-found-keeps-room-joined \
    {item-not-found means we are joined and our nick changed elsewhere (XEP-0410 3.1): no <Left>} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set left {}
        tacky listen muc <Left> {apply {{ev} { set ::left $ev }}}
        c.conn clear
        c bus publish <Resumed>; update idletasks
        muc_self_ping_error item-not-found
        list [c muc is_joined -jid room@muc.example.com] $left
    } -result {1 {}}

# The last disco#info query sent to the room since the clear, or "".
proc muc_last_room_info_iq {room} {
    set found ""
    foreach iq [c.conn get_written] {
        if {[xsearch $iq -get @to] eq $room
                && [xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set found $iq
        }
    }
    return $found
}

test muc-self-ping-item-not-found-from-a-vanished-room-marks-left \
    {item-not-found to the self-ping and again to the room's disco#info means the room is gone (a temporary room after a server restart): an involuntary <Left>, not joined for good} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set left {}
        tacky listen muc <Left> {apply {{ev} { set ::left $ev }}}
        c.conn clear
        c bus publish <Resumed>; update idletasks
        muc_self_ping_error item-not-found
        set q [muc_last_room_info_iq room@muc.example.com]
        c.conn feed [j iq -type error -id [xsearch $q -get @id] -from room@muc.example.com {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        list [expr {$q ne ""}] [c muc is_joined -jid room@muc.example.com] \
            [dict getdef $left -jid ""] [dict getdef $left -involuntary ""]
    } -result {1 0 room@muc.example.com 1}

test muc-self-ping-item-not-found-from-a-room-that-still-exists-keeps-it-joined \
    {item-not-found to the self-ping from a room whose disco#info still answers is a nick changed elsewhere: still joined} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set left {}
        tacky listen muc <Left> {apply {{ev} { set ::left $ev }}}
        c.conn clear
        c bus publish <Resumed>; update idletasks
        muc_self_ping_error item-not-found
        set q [muc_last_room_info_iq room@muc.example.com]
        c.conn feed [j iq -type result -id [xsearch $q -get @id] -from room@muc.example.com {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                j feature -var http://jabber.org/protocol/muc
            }
        }]
        update idletasks
        list [c muc is_joined -jid room@muc.example.com] $left
    } -result {1 {}}

test muc-self-ping-not-acceptable-marks-left \
    {not-acceptable means the room does not have us: an involuntary <Left>} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set left {}
        tacky listen muc <Left> {apply {{ev} { set ::left $ev }}}
        c.conn clear
        c bus publish <Resumed>; update idletasks
        muc_self_ping_error not-acceptable
        list [c muc is_joined -jid room@muc.example.com] \
             [dict get $left -jid] [dict get $left -involuntary]
    } -result {0 room@muc.example.com 1}

test muc-self-ping-other-error-marks-left \
    {any other error means we are probably out (XEP-0410 3.1): an involuntary <Left>} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c bus publish <Resumed>; update idletasks
        muc_self_ping_error forbidden auth
        c muc is_joined -jid room@muc.example.com
    } -result 0

test muc-self-ping-feature-not-implemented-keeps-room-joined \
    {feature-not-implemented is our other client not doing pings: still joined} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c bus publish <Resumed>; update idletasks
        muc_self_ping_error feature-not-implemented
        c muc is_joined -jid room@muc.example.com
    } -result 1

test muc-self-ping-remote-server-not-found-keeps-room-joined \
    {remote-server-not-found is transient: still joined} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c bus publish <Resumed>; update idletasks
        muc_self_ping_error remote-server-not-found
        c muc is_joined -jid room@muc.example.com
    } -result 1

test muc-self-ping-retries-after-a-transient-error \
    {a transient answer asks again after the retry delay, not the idle one} \
    {*}$muc_common \
    -body {
        muc_with_ping_clock 10 100000 30 {
            muc_ping_stream_up
            muc_join room@muc.example.com me
            c.conn clear
            c bus publish <Resumed>; update idletasks
            muc_self_ping_error remote-server-timeout wait
            set first [llength [muc_self_ping_iqs]]
            muc_wait 150
            list $first [llength [muc_self_ping_iqs]] [c muc is_joined -jid room@muc.example.com]
        }
    } -result {1 2 1}

test muc-self-ping-after-a-result-waits-the-idle-time \
    {a pong puts the next ping a full idle time away, not the retry delay} \
    {*}$muc_common \
    -body {
        muc_with_ping_clock 10 100000 30 {
            muc_join room@muc.example.com me
            c.conn clear
            c bus publish <Resumed>; update idletasks
            c.conn feed [j iq -type result -from room@muc.example.com/me \
                -id [xsearch [muc_last_self_ping_iq] -get @id]]
            muc_wait 150
            llength [muc_self_ping_iqs]
        }
    } -result 1

test muc-self-ping-idle-room-in-a-live-session \
    {a joined room silent for the idle time is pinged during the session, once while the ping is out} \
    {*}$muc_common \
    -body {
        muc_with_ping_clock 10 40 30 {
            muc_ping_stream_up
            muc_join room@muc.example.com me
            c.conn clear
            muc_wait 200
            set pings [muc_self_ping_iqs]
            list [llength $pings] [xsearch [lindex $pings 0] -get @to]
        }
    } -result {1 room@muc.example.com/me}

test muc-self-ping-busy-room-is-not-pinged \
    {traffic from the room keeps pushing the next ping away} \
    {*}$muc_common \
    -body {
        muc_with_ping_clock 10 400 30 {
            muc_join room@muc.example.com me
            c.conn clear
            for {set i 0} {$i < 6} {incr i} {
                muc_wait 40
                c.conn feed [j message -type groupchat -from room@muc.example.com/bob \
                    -id m$i { j body -body "msg $i" }]
            }
            llength [muc_self_ping_iqs]
        }
    } -result 0

test muc-self-ping-not-sent-before-the-join-completes \
    {a room still joining is never pinged} \
    {*}$muc_common \
    -body {
        muc_with_ping_clock 10 20 20 {
            muc_ping_stream_up
            muc_join room1@muc.example.com me
            c muc join -jid room2@muc.example.com -nick me
            c.conn clear
            muc_wait 150
            lsort -unique [lmap iq [muc_self_ping_iqs] { xsearch $iq -get @to }]
        }
    } -result {room1@muc.example.com/me}

test muc-self-ping-not-sent-while-the-link-is-down \
    {a joined room is not pinged while there is no stream to answer (the iq module not live): nothing queues up offline, and the resume pings it once} \
    {*}$muc_common \
    -body {
        muc_with_ping_clock 10 20 20 {
            muc_ping_stream_up
            muc_join room@muc.example.com me
            c.conn fire_interrupted "connection reset by peer"
            c.conn clear
            muc_wait 150
            set offline [llength [muc_self_ping_iqs]]
            c.conn fire_ready 1; update idletasks
            list $offline [llength [muc_self_ping_iqs]] [c muc is_joined -jid room@muc.example.com]
        }
    } -result {0 1 1}

test muc-self-ping-answer-for-an-earlier-join-is-ignored \
    {an answer to a ping of a room since left and joined again does not act on the new join} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c bus publish <Resumed>; update idletasks
        set id [xsearch [muc_last_self_ping_iq] -get @id]
        c.conn feed [muc_presence from room@muc.example.com/me type unavailable self 1]
        muc_join room@muc.example.com me
        c.conn feed [j iq -type error -id $id -from room@muc.example.com/me {
            j error -type cancel {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        c muc is_joined -jid room@muc.example.com
    } -result 1

test muc-self-ping-service-unavailable-keeps-room-joined \
    {a server/occupant that just doesn't answer pings is not treated as a departure} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c bus publish <Resumed>; update idletasks
        set id [xsearch [muc_last_self_ping_iq] -get @id]
        c.conn feed [j iq -type error -id $id -from room@muc.example.com/me {
            j error -type cancel {
                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        c muc is_joined -jid room@muc.example.com
    } -result 1

test muc-self-ping-remote-server-timeout-keeps-room-joined \
    {a transient remote-server-timeout is not treated as a departure} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c bus publish <Resumed>; update idletasks
        set id [xsearch [muc_last_self_ping_iq] -get @id]
        c.conn feed [j iq -type error -id $id -from room@muc.example.com/me {
            j error -type wait {
                j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        c muc is_joined -jid room@muc.example.com
    } -result 1

test muc-self-ping-waits-for-the-nick-change-answer \
    {XEP-0410 3.1: no self-ping while our nick change is unanswered; it goes to the new nick once the room answers} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc nick -jid room@muc.example.com -nick me2
        c.conn clear
        c bus publish <Resumed>; update idletasks
        set during [llength [muc_self_ping_iqs]]
        c.conn feed [j presence -type unavailable -from room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -nick me2
                j status -code 303
                j status -code 110
            }
        }]
        c.conn feed [muc_presence from room@muc.example.com/me2 self 1]
        update idletasks
        list $during [lmap iq [muc_self_ping_iqs] { xsearch $iq -get @to }]
    } -result {0 room@muc.example.com/me2}

test muc-self-ping-waits-for-a-refused-nick-change \
    {a refused nick change lets the held self-ping go, to the nick we kept} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc nick -jid room@muc.example.com -nick bob
        c.conn clear
        c bus publish <Resumed>; update idletasks
        set during [llength [muc_self_ping_iqs]]
        c.conn feed [j presence -type error -from room@muc.example.com/bob {
            j x -ns http://jabber.org/protocol/muc
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        list $during [lmap iq [muc_self_ping_iqs] { xsearch $iq -get @to }]
    } -result {0 room@muc.example.com/me}

test muc-self-ping-not-held-forever-by-an-unanswered-nick-change \
    {a nick change the room never answers holds the self-ping back the retry delay, no longer} \
    {*}$muc_common \
    -body {
        muc_with_ping_clock 10 100000 60 {
            muc_ping_stream_up
            muc_join room@muc.example.com me
            c muc nick -jid room@muc.example.com -nick me2
            c.conn clear
            c bus publish <Resumed>; update idletasks
            set during [llength [muc_self_ping_iqs]]
            muc_wait 150
            list $during [lmap iq [muc_self_ping_iqs] { xsearch $iq -get @to }]
        }
    } -result {0 room@muc.example.com/me}

# -- Error handling -----------------------------------------------------------

test muc-error-event {<Error> event fires on presence error} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <Error> {apply {{ev} { set ::got $ev }}}
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [j presence -from room@muc.example.com/me -type error {
            j error -type auth {
                j not-authorized
            }
        }]
        list [dict get $got -jid] [dict get $got -error]
    } -result {room@muc.example.com not-authorized}

# ejabberd writes the <text/> before the condition.
test muc-error-condition-after-its-text {a refusal whose <text/> comes first is still named by its condition} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <Error> {apply {{ev} { set ::got $ev }}}
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [j presence -from room@muc.example.com/me -type error {
            j error -type auth {
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Membership is required to enter this room"
                j registration-required -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        list [dict get $got -error] \
            [dict get [stanza_error [j iq -type error { j error -type cancel {
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body why
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }}]] condition]
    } -result {registration-required item-not-found}

test muc-error-cleans-up-room {error before join cleans up room state} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [j presence -from room@muc.example.com/me -type error {
            j error -type auth {
                j not-authorized
            }
        }]
        c muc is_joined -jid room@muc.example.com
    } -result {0}

test muc-join-callback-on-error {a refused join answers -onerror with the refusal, never -command} \
    {*}$muc_common \
    -body {
        set got {}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok $r }}] \
            -onerror [list apply {{e} { lappend ::got error $e }}]
        c.conn feed [j presence -from room@muc.example.com/me -type error {
            j error -type auth {
                j registration-required -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set got
    } -result {error {Membership required to join}}

test muc-join-error-text-from-the-room {a refusal carrying the room's own text answers with that text} \
    {*}$muc_common \
    -body {
        set got {}
        c muc join -jid room@muc.example.com -nick me \
            -onerror [list apply {{e} { set ::got $e }}]
        c.conn feed [j presence -from room@muc.example.com/me -type error {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Pick another nick"
            }
        }]
        set got
    } -result {Pick another nick}

test muc-join-refusal-after-join-leaves-the-room-alone \
    {an error presence once we are in (a refused nick change) is no failed join} \
    {*}$muc_common \
    -body {
        set got {}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok }}] \
            -onerror [list apply {{e} { lappend ::got error }}]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [j presence -from room@muc.example.com/taken -type error {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        list $got [c muc is_joined -jid room@muc.example.com]
    } -result {ok 1}

test muc-join-refusal-on-the-chat-row {a refused join reads error on the room's bookmark with the condition and its words} \
    {*}$muc_common \
    -body {
        c bookmarks Put [dict create jid room@muc.example.com name Room autojoin 1 nick me password "" extensions_xml ""]
        set ::ev {}
        tacky listen bookmarks <RoomState> {apply {{ev} { set ::ev $ev }}}
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [j presence -from room@muc.example.com/me -type error {
            j error -type auth {
                j registration-required -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set bm [lindex [c bookmarks get] 0]
        list [dict get $bm room_state] [dict get $bm room_error] [dict get $bm room_reason] \
            [dict get $::ev -state] [dict get $::ev -error]
    } -result {error registration-required {Membership required to join} error registration-required}

test muc-refused-nick-change-leaves-the-row-joined \
    {a refused nick change in a room we are in leaves its bookmark joined, with no error} \
    {*}$muc_common \
    -body {
        c bookmarks Put [dict create jid room@muc.example.com name Room autojoin 1 nick me password "" extensions_xml ""]
        muc_join room@muc.example.com me
        c.conn feed [j presence -from room@muc.example.com/taken -type error {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set bm [lindex [c bookmarks get] 0]
        list [dict get $bm room_state] [dict get $bm room_error] [dict get $bm room_reason]
    } -result {joined {} {}}

# XEP-0045 7.2: a room that never answers the join presence.
proc muc_join_timeout {ms} {
    set ::tacky_muc::JoinTimeoutMs $ms
}

test muc-join-times-out {a join the room never answers fails after the timeout, leaves, and reports remote-server-timeout} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        muc_join_timeout 20
        set ::got {}
        set ::errev {}
        tacky listen muc <Error> {apply {{ev} { set ::errev [dict get $ev -error] }}}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { set ::got [list ok $r] }}] \
            -onerror [list apply {{e} { set ::got [list error $e] }}]
        c.conn clear
        muc_pass 200
        muc_join_timeout $old
        set p [lindex [c.conn get_written] end]
        list $::got $::errev [xsearch $p -get @to] [xsearch $p -get @type] \
            [c muc is_joined -jid room@muc.example.com] [c muc IsKnown room@muc.example.com]
    } -result {{error {The room did not answer}} remote-server-timeout room@muc.example.com/me unavailable 0 0}

test muc-join-answered-in-time-does-not-time-out {a join the room answers is not given up later} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        muc_join_timeout 20
        set ::got {}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok }}] \
            -onerror [list apply {{e} { lappend ::got error }}]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        c.conn clear
        muc_pass 200
        muc_join_timeout $old
        list $::got [c muc is_joined -jid room@muc.example.com] [llength [c.conn get_written]]
    } -result {ok 1 0}

# The join's wait runs on the link's clock (join.tcl JoinClock): a room
# has JoinTimeoutMs of a live stream to answer, a join waits for the link
# while it is down (iq's -offline-timeout) and not at all while the host
# has suspended the session, and a timer due on the wall clock after the
# machine slept waits out what the running clock says is left. Through
# 1.2.1 each was "the room did not answer" (2026-11-08).
proc muc_wait {ms} {
    muc_pass $ms
}

proc muc_join_watched {room} {
    c.conn configure -bound-jid user@test.example.com/res
    set ::got {}
    set ::errev {}
    tacky listen muc <Error> {apply {{ev} { lappend ::errev [dict get $ev -error] }}}
    c muc join -jid $room -nick me \
        -command [list apply {{r} { lappend ::got ok }}] \
        -onerror [list apply {{e} { lappend ::got [list error $e] }}]
}

test muc-join-asked-while-the-link-is-down-waits-for-it \
    {a join asked while the link is down is not given up at the join timeout: the room answers once the stream is back} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        muc_join_timeout 20
        try {
            c.conn fire_state waiting
            muc_join_watched room@muc.example.com
            muc_wait 200
            set during [list $::got $::errev [c muc IsJoining room@muc.example.com]]
            c.conn fire_ready 1
            c.conn feed [muc_presence from room@muc.example.com/me self 1]
            muc_wait 100
            list $during $::got $::errev [c muc is_joined -jid room@muc.example.com]
        } finally {
            muc_join_timeout $old
        }
    } -result {{{} {} 1} ok {} 1}

test muc-join-pending-when-the-link-drops-gets-its-wait-again \
    {a join pending when the link drops waits for the link, and the room has its full wait on the stream that follows: a silent one is given up then} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        muc_join_timeout 100
        try {
            muc_join_watched room@muc.example.com
            muc_wait 60
            c.conn fire_state waiting
            muc_wait 200
            set during [list $::got $::errev [c muc IsJoining room@muc.example.com]]
            c.conn fire_ready 0
            muc_wait 60
            set early [list $::got [c muc IsJoining room@muc.example.com]]
            muc_wait 200
            list $during $early $::got $::errev [c muc IsJoining room@muc.example.com]
        } finally {
            muc_join_timeout $old
        }
    } -result {{{} {} 1} {{} 1} {{error {The room did not answer}}} remote-server-timeout 0}

test muc-join-waits-no-clock-while-suspended \
    {a join pending while the host has suspended the session is not given up meanwhile: the room answers once the session is resumed} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        muc_join_timeout 20
        try {
            muc_join_watched room@muc.example.com
            c.conn fire_state suspended
            muc_wait 200
            set during [list $::got $::errev [c muc IsJoining room@muc.example.com]]
            c.conn fire_ready 1
            c.conn feed [muc_presence from room@muc.example.com/me self 1]
            muc_wait 100
            list $during $::got $::errev [c muc is_joined -jid room@muc.example.com]
        } finally {
            muc_join_timeout $old
        }
    } -result {{{} {} 1} ok {} 1}

test muc-join-while-down-is-answered-at-the-offline-timeout \
    {a join asked while the link stays down is still answered, at the offline timeout of a request} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        set oldOff [c iq cget -offline-timeout]
        muc_join_timeout 20
        c iq configure -offline-timeout 150
        try {
            c.conn fire_state waiting
            muc_join_watched room@muc.example.com
            muc_wait 60
            set early $::got
            muc_wait 300
            list $early $::got $::errev [c muc IsJoining room@muc.example.com]
        } finally {
            muc_join_timeout $old
            c iq configure -offline-timeout $oldOff
        }
    } -result {{} {{error {The room did not answer}}} remote-server-timeout 0}

test muc-join-timer-due-after-a-sleep-waits-out-the-running-clock \
    {a join timer due on the wall clock after the machine slept is not the room's silence: what the running clock says is left is waited out, and the room's answer read meanwhile joins} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        set oldMono $::tacky_muc::MonoCmd
        set ::fakeMono 1000
        set ::tacky_muc::MonoCmd {set ::fakeMono}
        set oldSlack $::tacky_muc::JoinSleptSlackMs
        set ::tacky_muc::JoinSleptSlackMs 20
        muc_join_timeout 150
        try {
            muc_join_watched room@muc.example.com
            # Asleep: the wall clock goes on, the running clock does not.
            muc_pass 400
            update
            set woke [list $::got $::errev [c muc IsJoining room@muc.example.com]]
            c.conn feed [muc_presence from room@muc.example.com/me self 1]
            incr ::fakeMono 200
            muc_wait 300
            list $woke $::got $::errev [c muc is_joined -jid room@muc.example.com]
        } finally {
            muc_join_timeout $old
            set ::tacky_muc::MonoCmd $oldMono
            set ::tacky_muc::JoinSleptSlackMs $oldSlack
        }
    } -result {{{} {} 1} ok {} 1}

test muc-join-timer-after-a-sleep-still-gives-a-silent-room-up \
    {a join whose running clock has passed its wait after a sleep is given up as before (after its one retry, since 1.2.8)} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        set oldMono $::tacky_muc::MonoCmd
        set ::fakeMono 1000
        set ::tacky_muc::MonoCmd {set ::fakeMono}
        set oldSlack $::tacky_muc::JoinSleptSlackMs
        set ::tacky_muc::JoinSleptSlackMs 20
        muc_join_timeout 150
        try {
            muc_join_watched room@muc.example.com
            muc_pass 400
            update
            set woke [c muc IsJoining room@muc.example.com]
            incr ::fakeMono 200
            muc_wait 300
            # The join asked again (JoinTimedOut's retry), waits its own time.
            incr ::fakeMono 200
            muc_wait 300
            list $woke $::got $::errev [c muc IsJoining room@muc.example.com]
        } finally {
            muc_join_timeout $old
            set ::tacky_muc::MonoCmd $oldMono
            set ::tacky_muc::JoinSleptSlackMs $oldSlack
        }
    } -result {1 {{error {The room did not answer}}} remote-server-timeout 0}

# A join the library makes by itself (JoinIfExists, C34) asks the room's
# disco#info before its presence; the join's clock (JoinClock, MUCJOIN)
# covers the join from the presence written, not the disco#info's wait,
# which iq's own clock times, and a move of the clock meanwhile arms no
# timer (integ/1.2.2).
proc muc_join_if_exists_watched {room} {
    c.conn configure -bound-jid user@test.example.com/res
    set ::got {}
    set ::errev {}
    tacky listen muc <Error> {apply {{ev} { lappend ::errev [dict get $ev -error] }}}
    c muc JoinIfExists -jid $room -nick me \
        -command [list apply {{r} { lappend ::got ok }}] \
        -onerror [list apply {{e} { lappend ::got [list error $e] }}]
}

proc muc_join_presences {room} {
    set n 0
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "presence" && [string match $room/* [xsearch $st -get @to]]} { incr n }
    }
    return $n
}

test muc-join-if-exists-clock-starts-at-the-presence \
    {a join waiting for the room's disco#info is not given up by the join's clock; the clock starts once the presence is written} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        muc_join_timeout 100
        try {
            muc_join_if_exists_watched room@muc.example.com
            muc_wait 300
            set before [list $::got $::errev [c muc IsJoining room@muc.example.com] \
                [muc_join_presences room@muc.example.com]]
            muc_room_there room@muc.example.com
            set sent [muc_join_presences room@muc.example.com]
            muc_wait 300
            list $before $sent $::got $::errev [c muc IsJoining room@muc.example.com]
        } finally {
            muc_join_timeout $old
        }
    } -result {{{} {} 1 0} 1 {{error {The room did not answer}}} remote-server-timeout 0}

test muc-join-if-exists-clock-moves-arm-no-timer-before-the-presence \
    {the link going and coming back while a join waits for the room's disco#info arms no join timer; the room's answer then joins} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        muc_join_timeout 100
        try {
            muc_join_if_exists_watched room@muc.example.com
            c muc OnConnState -state offline
            c muc OnResumed
            muc_wait 300
            set before [list $::got $::errev [c muc IsJoining room@muc.example.com]]
            muc_room_there room@muc.example.com
            c.conn feed [muc_presence from room@muc.example.com/me self 1]
            list $before $::got $::errev [c muc is_joined -jid room@muc.example.com]
        } finally {
            muc_join_timeout $old
        }
    } -result {{{} {} 1} ok {} 1}

test muc-join-if-exists-asks-again-on-a-fresh-session \
    {a join waiting for the room's disco#info when the session ends: the new session asks it again at once, the answer joins, and what comes late for the first question changes nothing} \
    {*}$muc_common \
    -body {
        set room room@muc.example.com
        set asks [list apply {{room} {
            lmap st [c.conn get_written] {
                if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $room
                        || ![llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]]
                        || [xsearch $st query -get @node] ne ""} continue
                xsearch $st -get @id
            }
        }} $room]
        muc_join_if_exists_watched $room
        set first [{*}$asks]
        c.conn clear
        c.conn fire_ready 0
        update
        set again [{*}$asks]
        set out [list [llength $first] [llength $again] [muc_join_presences $room]]
        c.conn feed [j iq -type error -id [lindex $first 0] -from $room {
            j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        lappend out [muc_join_presences $room]
        c.conn feed [j iq -type result -id [lindex $again 0] -from $room {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                j feature -var http://jabber.org/protocol/muc
            }
        }]
        c.conn feed [muc_presence from $room/me self 1]
        lappend out [muc_join_presences $room] [c muc is_joined -jid $room]
    } -result {1 1 0 0 1 1}

# A 201 under a join of a room thought to exist: the room is given up (and
# so destroyed, XEP-0045 10.1.3) only when nothing says that it was there.
# HOW: what came before our own presence.
proc muc_201_under_existing {how} {
    set room room@muc.example.com
    set ::made 0
    tacky listen muc <RoomCreated> {apply {{ev} { incr ::made }}}
    muc_join_if_exists_watched $room
    if {[string match told* $how]} {
        muc_room_there $room
    } else {
        foreach iq [c.conn get_written] {
            if {[dict get $iq tag] ne "iq" || [xsearch $iq -get @to] ne $room} continue
            c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $room {
                j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
    }
    if {[string match *other $how]} { c.conn feed [muc_presence from $room/ann self 0] }
    if {[string match *session $how]} { c.conn feed [muc_presence from $room/me self 0 affiliation owner role moderator] }
    c.conn feed [muc_presence from $room/me self 1 codes 201 affiliation owner role moderator]
    set gave [llength [lmap st [c.conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st query x -get @type] ne "cancel"} continue
        set st }]]
    list $gave [c muc is_joined -jid $room] $::made
}

test muc-join-if-exists-201-of-a-room-that-was-there \
    {Openfire's 201 to a second session of ours joining a room not configured yet: the room said that it exists, or somebody was in it before us, and it is joined, not given up and destroyed, and not told as created; with neither it is our join that made it, and it is given up} \
    {*}$muc_common \
    -body {
        set out {}
        foreach how {told told-session silent-other silent-session silent} {
            lappend out $how [muc_201_under_existing $how]
            c muc CleanupRoom room@muc.example.com
            c.conn clear
        }
        set out
    } -result {told {0 1 0} told-session {0 1 0} silent-other {0 1 0} silent-session {0 1 0} silent {1 0 0}}

test muc-join-refuses-an-empty-nick {a join with no nick writes nothing and answers -onerror} \
    {*}$muc_common \
    -body {
        set got {}
        c.conn clear
        c muc join -jid room@muc.example.com -nick "" \
            -onerror [list apply {{e} { set ::got $e }}]
        list $got [llength [c.conn get_written]] [c muc IsKnown room@muc.example.com]
    } -result {{Invalid nickname} 0 0}

test muc-join-refuses-a-nick-precis-refuses {our own nick is ours to write: one PRECIS refuses (a tatweel, U+0640, an RFC 5892 exception) writes nothing and answers -onerror, though a received one would be taken (FABLE-REVIEW M1)} \
    {*}$muc_common \
    -body {
        set got {}
        c.conn clear
        c muc join -jid room@muc.example.com -nick ـnick \
            -onerror [list apply {{e} { set ::got $e }}]
        list $got [llength [c.conn get_written]] [c muc IsKnown room@muc.example.com]
    } -result {{Invalid nickname} 0 0}

test muc-occupants-stringprep-lets-through-are-kept {an occupant whose nick holds what resourceprep passes and PRECIS refuses (a middle dot not between two l, a katakana middle dot without kana, a tatweel, a Hangul filler) is in the occupant list and their message is a row, as in 1.2 (FABLE-REVIEW M1)} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set nicks [list "a · b" "x・y" "ـnick" "ㅤ"]
        set i 0
        foreach n $nicks {
            c.conn feed [muc_presence from room@muc.example.com/$n self 0]
            c.conn feed [j message -type groupchat -from room@muc.example.com/$n -id m[incr i] {
                j body -body "hello $i"
            }]
        }
        set occ [c muc OccupantsOf room@muc.example.com]
        list [lmap n $nicks { expr {[lsearch -exact [dict keys $occ] $n] >= 0} }] \
            [muc_rows room@muc.example.com?join]
    } -result {{1 1 1 1} 4}

# A join is answered exactly once, whatever ends it: a host awaiting the
# token hangs on one that is never answered (nothing times a request out).

test muc-join-destroyed-before-the-echo {a join whose room is destroyed before the echo answers its onerror} \
    {*}$muc_common \
    -body {
        set ::got {}
        set ::ev {}
        tacky listen muc <Destroyed> {apply {{ev} { set ::ev [dict get $ev -jid] }}}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok }}] \
            -onerror [list apply {{e} { lappend ::got error $e }}]
        c.conn feed [j presence -from room@muc.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation none
                j destroy
                j status -code 110
            }
        }]
        list $::got $::ev [c muc IsKnown room@muc.example.com]
    } -result {{error {The room was destroyed}} room@muc.example.com 0}

test muc-join-put-out-before-the-echo {a join put out by the server before the echo answers its onerror} \
    {*}$muc_common \
    -body {
        set ::got {}
        set ::ev {}
        tacky listen muc <Left> {apply {{ev} { set ::ev [dict get $ev -involuntary] }}}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok }}] \
            -onerror [list apply {{e} { lappend ::got error $e }}]
        c.conn feed [muc_presence from room@muc.example.com/me \
            role none affiliation none type unavailable self 1 codes 332]
        list $::got $::ev [c muc IsKnown room@muc.example.com]
    } -result {{error {The room put us out}} 1 0}

test muc-join-left-before-the-echo {a join we leave before the echo answers its onerror} \
    {*}$muc_common \
    -body {
        set ::got {}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok }}] \
            -onerror [list apply {{e} { lappend ::got error $e }}]
        c muc leave -jid room@muc.example.com
        c.conn feed [muc_presence from room@muc.example.com/me \
            role none affiliation none type unavailable self 1]
        set ::got
    } -result {error {Left the room}}

test muc-join-asked-twice-answers-the-first {a join asked twice answers the first} \
    {*}$muc_common \
    -body {
        set ::got {}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok1 }}] \
            -onerror [list apply {{e} { lappend ::got error1 $e }}]
        c muc join -jid room@muc.example.com -nick other \
            -command [list apply {{r} { lappend ::got ok2 [dict get $r nick] }}] \
            -onerror [list apply {{e} { lappend ::got error2 $e }}]
        set first $::got
        c.conn feed [muc_presence from room@muc.example.com/other self 1]
        list $first $::got [c muc my_nick -jid room@muc.example.com]
    } -result {{error1 {Superseded by a join as other}} {error1 {Superseded by a join as other} ok2 other} other}

test muc-join-asked-again-as-the-same-nick-answers-both \
    {a join asked again as the same nick joins the pending one; both are answered once the room takes us in} \
    {*}$muc_common \
    -body {
        set ::got {}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok1 }}] \
            -onerror [list apply {{e} { lappend ::got error1 $e }}]
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok2 }}] \
            -onerror [list apply {{e} { lappend ::got error2 $e }}]
        set before $::got
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [muc_presence from room@muc.example.com/me \
            role none affiliation none type unavailable self 1]
        list $before $::got
    } -result {{} {ok1 ok2}}

test muc-join-answers-command-once {a join the room takes in answers -command once and only once, and nothing else later} \
    {*}$muc_common \
    -body {
        set ::got {}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok [dict get $r nick] }}] \
            -onerror [list apply {{e} { lappend ::got error $e }}]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        # A later self-presence (a status change), the room putting us
        # out, and its end answer nothing more.
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [muc_presence from room@muc.example.com/me \
            role none affiliation none type unavailable self 1 codes 307]
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [j presence -from room@muc.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation none
                j destroy
                j status -code 110
            }
        }]
        set ::got
    } -result {ok me}

# -- Room destroyed -----------------------------------------------------------

test muc-destroyed-event {<Destroyed> event fires} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set got {}
        tacky listen muc <Destroyed> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j presence -from room@muc.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation none
                j destroy -jid newroom@muc.example.com {
                    j reason -body "moved"
                }
                j status -code 110
            }
        }]
        list [dict get $got -jid] [dict get $got -altRoom] [dict get $got -reason]
    } -result {room@muc.example.com newroom@muc.example.com moved}

test muc-destroyed-cleans-up {destroyed cleans up room state} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j presence -from room@muc.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation none
                j destroy
                j status -code 110
            }
        }]
        c muc is_joined -jid room@muc.example.com
    } -result {0}

# -- Room created (201) ------------------------------------------------------

test muc-room-created-event {<RoomCreated> fires on status 201} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <RoomCreated> {apply {{ev} { set ::got $ev }}}
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence \
            from room@muc.example.com/me \
            role moderator affiliation owner \
            self 1 codes {201}]
        dict get $got -jid
    } -result {room@muc.example.com}

# -- Config changed -----------------------------------------------------------

test muc-config-changed-event {<ConfigChanged> fires on status codes in groupchat} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set got {}
        tacky listen muc <ConfigChanged> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user {
                j status -code 104
            }
        }]
        list [dict get $got -jid] [dict get $got -codes]
    } -result {room@muc.example.com 104}

# -- Voice request ------------------------------------------------------------

test muc-request-voice-sends {request_voice sends form submission} \
    {*}$muc_common \
    -body {
        c muc request_voice -jid room@muc.example.com
        set m [lindex [c.conn get_written] end]
        list [xsearch $m -get @to] \
             [xsearch $m x -ns jabber:x:data -get @type] \
             [xsearch $m x -ns jabber:x:data field @var muc#role value -get body]
    } -result {room@muc.example.com submit participant}

test muc-voice-request-event {<VoiceRequest> event fires} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator
        set got {}
        tacky listen muc <VoiceRequest> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -from room@muc.example.com {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE {
                    j value -body http://jabber.org/protocol/muc#request
                }
                j field -var muc#jid {
                    j value -body visitor@example.com
                }
                j field -var muc#roomnick {
                    j value -body newbie
                }
            }
        }]
        list [dict get $got -jid] [dict get $got -from] [dict get $got -nick]
    } -result {room@muc.example.com visitor@example.com newbie}

test muc-answer-voice-request-approves {answer_voice_request -allow 1 sends the request form back with muc#request_allow true} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator
        c muc answer_voice_request -jid room@muc.example.com -nick newbie \
            -requester visitor@example.com/pc -allow 1
        set m [lindex [c.conn get_written] end]
        set x [lindex [xsearch $m x -ns jabber:x:data] 0]
        list [xsearch $m -get @to] [xsearch $x -get @type] \
            [xsearch $x field @var FORM_TYPE value -get body] \
            [xsearch $x field @var muc#role value -get body] \
            [xsearch $x field @var muc#jid value -get body] \
            [xsearch $x field @var muc#roomnick value -get body] \
            [xsearch $x field @var muc#request_allow value -get body]
    } -result {room@muc.example.com submit http://jabber.org/protocol/muc#request participant visitor@example.com/pc newbie true}

test muc-answer-voice-request-denies {answer_voice_request -allow 0 says false, and leaves muc#jid out when the room named none} \
    {*}$muc_common \
    -body {
        c muc answer_voice_request -jid room@muc.example.com -nick newbie -allow false
        set m [lindex [c.conn get_written] end]
        list [xsearch $m x -ns jabber:x:data field @var muc#request_allow value -get body] \
            [llength [xsearch $m x -ns jabber:x:data field @var muc#jid]]
    } -result {false 0}

test muc-answer-voice-request-refuses-a-non-answer {an -allow that is no boolean, or no nick, sends nothing} \
    {*}$muc_common \
    -body {
        c.conn clear
        list [catch {c muc answer_voice_request -jid room@muc.example.com -nick n -allow maybe} e1] $e1 \
            [catch {c muc answer_voice_request -jid room@muc.example.com -nick "" -allow 1} e2] $e2 \
            [llength [c.conn get_written]]
    } -result {1 {muc answer_voice_request: -allow is true or false, not "maybe"} 1 {muc answer_voice_request: the requester's -nick is needed} 0}

# -- Room configuration -------------------------------------------------------

test muc-config-get-returns-form {get_config delivers a parsed form dict} \
    {*}$muc_common \
    -body {
        set got {}
        c muc get_config -jid room@muc.example.com \
            -command [list apply {{form} { set ::got $form }}]
        set req [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] \
            -from room@muc.example.com {
            j query -ns http://jabber.org/protocol/muc#owner {
                j x -ns jabber:x:data -type form {
                    j field -var FORM_TYPE -type hidden {
                        j value -body http://jabber.org/protocol/muc#roomconfig
                    }
                    j field -var muc#roomconfig_roomname -type text-single {
                        j value -body Lobby
                    }
                }
            }
        }]
        list [dict get $got type] \
             [lmap f [dict get $got fields] {dict get $f var}]
    } -result {form {FORM_TYPE muc#roomconfig_roomname}}

test muc-discover-rooms-occupants-from-form {discover_rooms reads occupancy from the disco form} \
    {*}$muc_common \
    -body {
        set got {}
        c muc discover_rooms -jid muc.example.com \
            -command [list apply {{rooms} { set ::got $rooms }}]
        set req [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] \
            -from muc.example.com {
            j query -ns http://jabber.org/protocol/disco#items {
                j item -jid room@muc.example.com -name Lobby {
                    j x -ns jabber:x:data -type result {
                        j field -var FORM_TYPE -type hidden {
                            j value -body http://jabber.org/protocol/muc#roominfo
                        }
                        j field -var muc#roominfo_occupants {
                            j value -body 42
                        }
                    }
                }
            }
        }]
        set room [lindex $got 0]
        list [dict get $room jid] [dict get $room occupants]
    } -result {room@muc.example.com 42}

test muc-discover-rooms-error {a rejected discovery reports through -onerror} \
    {*}$muc_common \
    -body {
        set ::muc_err ""
        c muc discover_rooms -jid muc.example.com \
            -command [list apply {{rooms} {set ::muc_err unexpected}}] \
            -onerror [list apply {{msg} {set ::muc_err $msg}}]
        set req [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $req -get @id] \
            -from muc.example.com {
            j error -type cancel {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set ::muc_err
    } -result {You do not have permission to do that}

# -- Role/affiliation change via presence ------------------------------------

test muc-role-change-updates-state {role change via presence updates has_voice} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role visitor
        set before [c muc has_voice -jid room@muc.example.com]
        # Moderator grants voice (role changes to participant)
        c.conn feed [muc_presence \
            from room@muc.example.com/me \
            role participant affiliation member \
            self 1]
        set after [c muc has_voice -jid room@muc.example.com]
        list $before $after
    } -result {0 1}

# -- Disconnect clears state --------------------------------------------------

test muc-disconnect-clears-rooms {disconnect clears all room state} \
    {*}$muc_common \
    -body {
        muc_join room1@muc.example.com me
        muc_join room2@muc.example.com me
        c.conn fire_disconnect "gone"
        list [c muc is_joined -jid room1@muc.example.com] \
             [c muc is_joined -jid room2@muc.example.com] \
             [llength [c muc rooms]]
    } -result {0 0 0}

test muc-join-pending-at-disconnect {a join still pending when the stream drops answers its onerror} \
    {*}$muc_common \
    -body {
        set ::got {}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok }}] \
            -onerror [list apply {{e} { lappend ::got error $e }}]
        c.conn fire_disconnect "gone"
        list $::got [c muc IsKnown room@muc.example.com]
    } -result {{error Disconnected} 0}

# -- A fresh stream without <Disconnect> (-autoreconnect) ---------------------

# The burst a room sends on a join: $nicks' presences, then our own (110).
proc muc_burst {room nicks me} {
    foreach n $nicks {
        c.conn feed [muc_presence from $room/$n self 0 jid $n@example.com/r]
    }
    c.conn feed [muc_presence from $room/$me self 1]
}

# The stream back up, fresh (0) or resumed (1), as the session reports it.
proc muc_stream_up {resumed} {
    c.conn configure -bound-jid user@test.example.com/res
    c.conn fire_ready $resumed
    update
}

proc muc_occupant_nicks {room} {
    set out {}
    foreach o [c muc occupants -jid $room] { lappend out [dict get $o nick] }
    lsort $out
}

test muc-fresh-stream-leaves-joined-rooms \
    {a fresh stream after a drop says the rooms of the old session are left, and forgets their occupants} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <Left> {apply {{ev} { lappend ::got [dict get $ev -jid] [dict get $ev -involuntary] }}}
        muc_join room@muc.example.com me
        muc_burst room@muc.example.com {a b} me
        muc_stream_up 0
        list $::got [c muc is_joined -jid room@muc.example.com] \
            [muc_occupant_nicks room@muc.example.com]
    } -result {{room@muc.example.com 1} 0 {}}

test muc-fresh-stream-rejoins-autojoin-room \
    {an autojoin room is joined again on a fresh stream, and lists who came while we were away} \
    {*}$muc_common \
    -body {
        c bookmarks item -jid room@muc.example.com -autojoin 1 -nick me
        muc_join room@muc.example.com me
        muc_burst room@muc.example.com {a} me
        c.conn clear
        muc_stream_up 0
        muc_room_there room@muc.example.com
        set joins 0
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "presence"
                    && [xsearch $st -get @to] eq "room@muc.example.com/me"
                    && [xsearch $st x -ns http://jabber.org/protocol/muc] ne ""} {
                incr joins
            }
        }
        muc_burst room@muc.example.com {a b c} me
        list [expr {$joins > 0}] [c muc is_joined -jid room@muc.example.com] \
            [muc_occupant_nicks room@muc.example.com]
    } -result {1 1 {a b c me}}

# Join presences written to $room/$nick since the last clear.
proc muc_join_presences {room nick} {
    set n 0
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq "$room/$nick"
                && [xsearch $st x -ns http://jabber.org/protocol/muc] ne ""} {
            incr n
        }
    }
    return $n
}

test muc-resumed-stream-rejoins-a-room-that-put-us-out-again \
    {a room that puts us out behind each resume (MongooseIM: 110 and no other code) is joined again at once each time; put out once more with no resume between, the rejoin waits for its spacing} \
    {*}$muc_common \
    -body {
        c bookmarks item -jid room@muc.example.com -autojoin 1 -nick me
        muc_join room@muc.example.com me
        muc_burst room@muc.example.com {a} me
        set out {}
        foreach resumed {1 1 0} {
            c.conn clear
            if {$resumed} { muc_stream_up 1 }
            c.conn feed [muc_presence from room@muc.example.com/me \
                type unavailable self 1 codes {}]
            # (an error where nothing was asked of the room)
            catch {muc_room_there room@muc.example.com}
            lappend out [muc_join_presences room@muc.example.com me]
            muc_burst room@muc.example.com {a} me
        }
        set out
    } -result {1 1 0}

test muc-fresh-stream-rejoins-a-room-rejoined-before \
    {a room the last session already rejoined once is rejoined on the fresh stream too} \
    {*}$muc_common \
    -body {
        c bookmarks item -jid room@muc.example.com -autojoin 1 -nick me
        muc_join room@muc.example.com me
        muc_burst room@muc.example.com {a} me
        # Put out by the service (332: shutting down), and rejoined.
        c.conn clear
        c.conn feed [muc_presence from room@muc.example.com/me \
            type unavailable self 1 codes 332]
        muc_room_there room@muc.example.com
        set first [muc_join_presences room@muc.example.com me]
        muc_burst room@muc.example.com {a} me
        c.conn clear
        muc_stream_up 0
        muc_room_there room@muc.example.com
        list $first [muc_join_presences room@muc.example.com me]
    } -result {1 1}

test muc-fresh-stream-writes-again-a-join-acked-on-the-old-stream \
    {a join the old stream had written and the server acked (not among the held joins) is written again on a fresh stream, not left to time out} \
    {*}$muc_common \
    -body {
        muc_stream_up 0
        c muc join -jid room@muc.example.com -nick me -onerror {apply {{m} {}}}
        set first [muc_join_presences room@muc.example.com me]
        c.conn clear
        muc_stream_up 0
        set again [muc_join_presences room@muc.example.com me]
        muc_burst room@muc.example.com {a} me
        list $first $again [c muc is_joined -jid room@muc.example.com]
    } -result {1 1 1}

test muc-fresh-stream-leaves-a-join-written-offline-to-the-session \
    {a join written while no stream was up (in the session's pending queue) is not written a second time at the fresh stream} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me -onerror {apply {{m} {}}}
        c.conn clear
        muc_stream_up 0
        muc_join_presences room@muc.example.com me
    } -result 0

test muc-refusal-of-a-superseded-nick-leaves-the-later-join \
    {a join as A superseded by one as B: the room's 409 for A fails neither B nor its tracking, and B's self-presence finds the room joined} \
    {*}$muc_common \
    -body {
        set ::got {}
        c muc join -jid room@muc.example.com -nick a -onerror {apply {{m} {}}}
        c muc join -jid room@muc.example.com -nick b \
            -command [list apply {{r} { lappend ::got ok }}] \
            -onerror [list apply {{e} { lappend ::got error $e }}]
        c.conn feed [j presence -type error -from room@muc.example.com/a {
            j x -ns http://jabber.org/protocol/muc
            j error -type cancel { j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        c.conn feed [muc_presence from room@muc.example.com/b self 1]
        list $::got [c muc is_joined -jid room@muc.example.com]
    } -result {ok 1}

test muc-occupant-status-codes-are-no-config-change \
    {status codes in an occupant's bodyless groupchat are not the room's configuration change; the room's own are} \
    {*}$muc_common \
    -body {
        set ::got 0
        tacky listen muc <ConfigChanged> {apply {{ev} { incr ::got }}}
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -from room@muc.example.com/other {
            j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
        }]
        set occupant $::got
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
        }]
        list $occupant $::got
    } -result {0 1}

# The old session's join, as the session held it back (sm.tcl FreshReplay)
# and conn hands it over (TakeRejoins): the raw presence an older join
# wrote, with no <history/>.
proc muc_held_join {room nick {password ""}} {
    j presence -to $room/$nick {
        j x -ns http://jabber.org/protocol/muc {
            if {$password ne ""} { j password -body $password }
        }
    }
}

test muc-held-join-of-a-read-room-joins-without-history \
    {the old session's join of a room no one rejoins, its archive read here, is joined once the room's disco#info answers: one join on the wire, with <history maxstanzas='0'/>, the password kept, the room tracked} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -id srv1 -from room@muc.example.com/other {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j body -body "read here"
        }]
        c.conn fire_disconnect gone
        c.conn clear
        c.conn set_rejoins [list [muc_held_join room@muc.example.com me pw]]
        muc_stream_up 0
        muc_room_there room@muc.example.com
        set p ""
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "presence"} { set p $st }
        }
        set x [lindex [xsearch $p x -ns http://jabber.org/protocol/muc] 0]
        list [muc_join_presences room@muc.example.com me] [xsearch $x history -get @maxstanzas] \
            [xsearch $x password -get body] [c muc IsJoining room@muc.example.com]
    } -result {1 0 pw 1}

test muc-held-join-of-a-room-that-is-gone-makes-nothing \
    {the old session's join of a room that no longer exists (destroyed by us while that join was unacked) writes no presence on the fresh stream: the room's disco#info answers item-not-found, and a join presence would make it again} \
    {*}$muc_common \
    -body {
        c.conn clear
        c.conn set_rejoins [list [muc_held_join gone@muc.example.com me]]
        muc_stream_up 0
        foreach st [c.conn get_written] {
            if {[xsearch $st -get @to] eq "gone@muc.example.com"
                    && [llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]]} {
                c.conn feed [j iq -type error -id [xsearch $st -get @id] -from gone@muc.example.com {
                    j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
        }
        update
        list [muc_join_presences gone@muc.example.com me] [c muc IsJoining gone@muc.example.com] \
            [c muc is_joined -jid gone@muc.example.com]
    } -result {0 0 0}

test muc-held-join-of-an-autojoin-room-is-dropped \
    {the old session's join of an autojoin room is dropped: bookmarks' own rejoin is the one join on the wire} \
    {*}$muc_common \
    -body {
        c bookmarks item -jid room@muc.example.com -autojoin 1 -nick me
        muc_join room@muc.example.com me
        muc_burst room@muc.example.com {a} me
        c.conn clear
        c.conn set_rejoins [list [muc_held_join room@muc.example.com me]]
        muc_stream_up 0
        muc_room_there room@muc.example.com
        muc_join_presences room@muc.example.com me
    } -result 1

proc muc_held_message {room id} {
    j message -type groupchat -to $room -id $id { j body -body "held $id" }
}
proc muc_written_ids {tag} {
    set out {}
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq $tag} { lappend out [xsearch $st -get @id] }
    }
    return $out
}

# A room takes a message from an occupant only: the old session's message
# to an autojoin room waits for the fresh session to be in the room again.
test muc-held-message-waits-for-the-rejoin \
    {the old session's room message, held by the fresh stream, is written at the room's self-presence on it, after bookmarks' join, once} \
    {*}$muc_common \
    -body {
        c bookmarks item -jid room@muc.example.com -autojoin 1 -nick me
        muc_join room@muc.example.com me
        muc_burst room@muc.example.com {a} me
        c.conn clear
        c.conn set_rejoins [list [muc_held_message room@muc.example.com g1]]
        muc_stream_up 0
        set before [muc_written_ids message]
        muc_room_there room@muc.example.com
        set joins [muc_join_presences room@muc.example.com me]
        muc_burst room@muc.example.com {a} me
        update
        list $before $joins [muc_written_ids message]
    } -result {{} 1 g1}

test muc-held-message-to-a-room-not-rejoined-goes-at-once \
    {the old session's message to a room this session does not join again is written in the turn after the <Ready>, as unheld} \
    {*}$muc_common \
    -body {
        c.conn clear
        c.conn set_rejoins [list [muc_held_message other@muc.example.com g2]]
        muc_stream_up 0
        muc_written_ids message
    } -result g2

test muc-held-messages-to-a-room-not-rejoined-all-go-at-once \
    {two of the old session's messages to a room this session does not join again are both written in the turn after the <Ready>, in their order: the first one's send is no join to wait for} \
    {*}$muc_common \
    -body {
        c.conn clear
        c.conn set_rejoins [list [muc_held_message other@muc.example.com g3] \
            [muc_held_message other@muc.example.com g4]]
        muc_stream_up 0
        muc_written_ids message
    } -result {g3 g4}

test muc-held-join-of-a-pending-join-is-sent-again \
    {the old session's join still awaited here under the same nick is written again as it was, once} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me -history {maxstanzas 3}
        set mine [lindex [c.conn get_written] end]
        c.conn clear
        c.conn set_rejoins [list $mine]
        muc_stream_up 0
        list [muc_join_presences room@muc.example.com me] \
            [xsearch [lindex [c.conn get_written] end] x -ns http://jabber.org/protocol/muc history -get @maxstanzas]
    } -result {1 3}

test muc-held-join-of-a-room-left-meanwhile-is-dropped \
    {the old session's join of a room the user left while the link was down is dropped: the leave alone goes out on the fresh stream, and the room is not joined again (the review of 2026-11-07, A-M2)} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set mine [lindex [c.conn get_written] end]
        c.conn fire_interrupted "connection reset by peer"
        c muc leave -jid room@muc.example.com
        c.conn set_rejoins [list $mine]
        muc_stream_up 0
        set kinds {}
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "presence" && [string match room@muc.example.com/* [dict getdef $st attrs to ""]]} {
                lappend kinds [dict getdef $st attrs type available]
            }
        }
        # The one join is the user's own, before the drop; the leave after it;
        # nothing for the fresh stream.
        list [muc_join_presences room@muc.example.com me] $kinds
    } -result {1 {available unavailable}}

test muc-held-join-of-a-hidden-room-is-dropped \
    {the old session's join of a room joined hidden (a group call's) is never joined again as the host's room} \
    {*}$muc_common \
    -body {
        c muc JoinHidden -jid call@muc.example.com -nick h1 -history {maxstanzas 0}
        c.conn fire_disconnect gone
        c.conn clear
        c.conn set_rejoins [list [muc_held_join call@muc.example.com h1]]
        muc_stream_up 0
        list [muc_join_presences call@muc.example.com h1] [c muc IsJoining call@muc.example.com]
    } -result {0 0}

test muc-held-join-after-a-host-join-is-dropped \
    {a join the host makes in the <Ready> turn gets to the room first: the held join adds none} \
    {*}$muc_common \
    -body {
        c.conn clear
        c.conn set_rejoins [list [muc_held_join room@muc.example.com me]]
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        c muc join -jid room@muc.example.com -nick me
        update
        muc_join_presences room@muc.example.com me
    } -result 1

test muc-fresh-stream-keeps-pending-join \
    {a join asked while the stream was down is answered on the fresh one} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <Left> {apply {{ev} { lappend ::got [dict get $ev -jid] }}}
        c muc join -jid room@muc.example.com -nick me
        muc_stream_up 0
        muc_burst room@muc.example.com {a} me
        list $::got [c muc is_joined -jid room@muc.example.com] \
            [muc_occupant_nicks room@muc.example.com]
    } -result {{} 1 {a me}}

test muc-resumed-stream-keeps-rooms \
    {a resumed stream keeps the rooms and who is in them} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        muc_burst room@muc.example.com {a b} me
        muc_stream_up 1
        list [c muc is_joined -jid room@muc.example.com] \
            [muc_occupant_nicks room@muc.example.com]
    } -result {1 {a b me}}

# A gateway's room that ended (a Telegram group left, or moved to a
# supergroup) answers a join with <gone/> while its bookmark may still say
# autojoin until the gateway's retraction lands: the client tries once,
# reads the room as gone and does not try again by itself.
proc muc_gone_error {room nick} {
    j presence -from $room/$nick -type error {
        j x -ns http://jabber.org/protocol/muc
        j error -type cancel {
            j gone -ns urn:ietf:params:xml:ns:xmpp-stanzas \
                -body xmpp:-1001234@telegram.example.com?join
        }
    }
}

test muc-gone-autojoin-room-is-tried-once \
    {an autojoin room answering the rejoin with gone is tried once, reads as an error, and is not joined again by a resumed stream or a while of waiting} \
    {*}$muc_common \
    -body {
        c bookmarks item -jid room@muc.example.com -autojoin 1 -nick me
        muc_join room@muc.example.com me
        c.conn clear
        muc_stream_up 0
        muc_room_there room@muc.example.com
        set first [muc_join_presences room@muc.example.com me]
        c.conn feed [muc_gone_error room@muc.example.com me]
        set state [lindex [c bookmarks get] 0]
        c.conn clear
        muc_stream_up 1
        muc_pass 50
        list $first [dict get $state room_state] [dict get $state room_error] \
            [c muc is_joined -jid room@muc.example.com] \
            [muc_join_presences room@muc.example.com me]
    } -result {1 error gone 0 0}

test muc-destroyed-with-an-alternate-is-not-rejoined \
    {an autojoin room destroyed with an alternate venue is told as <Destroyed> with -altRoom and is not joined again} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <Destroyed> {apply {{ev} { set ::got $ev }}}
        c bookmarks item -jid -1234@telegram.example.com -autojoin 1 -nick me
        muc_join -1234@telegram.example.com me
        c.conn clear
        c.conn feed [j presence -from -1234@telegram.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation none
                j destroy -jid -1001234@telegram.example.com {
                    j reason -body "This group became a supergroup"
                }
                j status -code 110
            }
        }]
        muc_pass 50
        list [dict get $::got -altRoom] [dict get $::got -reason] \
            [c muc is_joined -jid -1234@telegram.example.com] \
            [muc_join_presences -1234@telegram.example.com me]
    } -result {-1001234@telegram.example.com {This group became a supergroup} 0 0}

# -- tacky listen filtering ---------------------------------------------------

test muc-listen-filters-by-jid {tacky listen filters message <New> by -jid} \
    {*}$muc_common \
    -body {
        muc_join room1@muc.example.com me
        muc_join room2@muc.example.com me
        set got {}
        tacky listen message <New> -jid room1@muc.example.com?join \
            {apply {{ev} { lappend ::got [dict get $ev -jid] }}}
        c.conn feed [j message -type groupchat -from room1@muc.example.com/nick {
            j body -body "yes"
        }]
        c.conn feed [j message -type groupchat -from room2@muc.example.com/nick {
            j body -body "no"
        }]
        set got
    } -result {room1@muc.example.com?join}

# -- Affiliation changed while not in room ------------------------------------

test muc-affiliation-changed-event {<AffiliationChanged> fires on status 101} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <AffiliationChanged> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -from room@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -jid user@example.com -affiliation member
                j status -code 101
            }
        }]
        list [dict get $got -jid] [dict get $got -target] \
             [dict get $got -affiliation]
    } -result {room@muc.example.com user@example.com member}

# A room we are in tells its occupants of an affiliation change for someone
# not in it with a message from its bare JID (what Prosody sends); who reads
# a members-only room is what it says (tacky_omemo), and it was dropped.
foreach {::kind ::type} {normal "" groupchat groupchat} {
    test muc-affiliation-notice-for-an-absent-member-$::kind \
        "the room's notice of an absent member's new affiliation fires <AffiliationChanged> ($::kind)" \
        {*}$muc_common \
        -body {
            muc_join room@muc.example.com me
            set got {}
            tacky listen muc <AffiliationChanged> {apply {{ev} { lappend ::got $ev }}}
            set attrs [list -from room@muc.example.com]
            if {$::type ne ""} { lappend attrs -type $::type }
            c.conn feed [j message {*}$attrs {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -jid Absent@Example.com/phone -affiliation none
                }
            }]
            # From an occupant it is the occupant's word, and not the room's.
            c.conn feed [j message -from room@muc.example.com/other -type groupchat {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -jid victim@example.com -affiliation none
                }
            }]
            lmap ev $got { list [dict get $ev -jid] [dict get $ev -target] [dict get $ev -affiliation] }
        } -result {{room@muc.example.com absent@example.com none}}
}
unset ::kind ::type

test muc-affiliation-notice-of-a-room-not-joined-is-ignored {an affiliation notice from a room we are not in changes nothing} \
    {*}$muc_common \
    -body {
        set got {}
        tacky listen muc <AffiliationChanged> {apply {{ev} { lappend ::got $ev }}}
        c.conn feed [j message -from other@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -jid someone@example.com -affiliation member
            }
        }]
        set got
    } -result {}

# -- Join callback on success -------------------------------------------------

test muc-join-callback-on-success {join -command hears the room and the nick it gave us} \
    {*}$muc_common \
    -body {
        set got {}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{ev} { set ::got $ev }}]
        # The room rewrote the nick (status 210).
        c.conn feed [muc_presence \
            from room@muc.example.com/me2 \
            role participant affiliation member self 1 codes 210]
        list [dict get $got jid] [dict get $got nick]
    } -result {room@muc.example.com me2}

# -- Case insensitivity -------------------------------------------------------

test muc-jid-case-insensitive {room JID is case-insensitive} \
    {*}$muc_common \
    -body {
        muc_join Room@MUC.Example.Com me
        list [c muc is_joined -jid room@muc.example.com] \
             [c muc my_nick -jid ROOM@MUC.EXAMPLE.COM]
    } -result {1 me}

# -- Message storage -----------------------------------------------------------

test muc-groupchat-stored {groupchat messages stored under room@muc?join} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -from room@muc.example.com/someone {
            j body -body "stored msg"
        }]
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        list [llength $msgs] [dict get [lindex $msgs 0] content body]
    } -result {1 {stored msg}}

test muc-groupchat-own-id-set-for-own-nick {own message via echo sets own_id} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -id my-msg-id \
            -from room@muc.example.com/me {
            j body -body "my echo"
        }]
        set msg [lindex [dict get [c message messagestore get latest room@muc.example.com?join] messages] 0]
        dict get $msg own_id
    } -result {my-msg-id}

test muc-groupchat-own-id-empty-for-other-nick {other user message has empty own_id} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -id some-id \
            -from room@muc.example.com/someone {
            j body -body "their msg"
        }]
        set msg [lindex [dict get [c message messagestore get latest room@muc.example.com?join] messages] 0]
        dict get $msg own_id
    } -result {}

test muc-groupchat-other-id-no-false-confirm {other user's @id matching pending own_id does not confirm} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        # Send a message (stores as pending with own_id)
        c message send -chat room@muc.example.com?join -body "test"
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        set oid [dict get [lindex $msgs 0] own_id]
        # Someone else sends a message with that same @id
        c.conn feed [j message -type groupchat -id $oid \
            -from room@muc.example.com/someone {
            j body -body "coincidence"
        }]
        # Pending message should still be pending
        lindex [lmap r [c message messagestore rows room@muc.example.com?join] {
            if {[dict get $r own_id] eq ""} continue
            dict get $r server_status
        }] 0
    } -result {pending}

# Audit S12: in a room with no occupant-ids, the history replayed on join
# from the nick we now hold may be whoever held it before; it is ours only
# when it names a send of ours. Live, the nick is ours alone.
test muc-groupchat-history-on-our-nick-is-not-ours \
    {a delayed message from our nick is not ours unless it names our send; a live one is} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c message send -chat room@muc.example.com?join -body "mine"
        set oid [dict get [lindex [dict get [c message messagestore get latest room@muc.example.com?join] messages] 0] own_id]
        c.conn feed [j message -type groupchat -id eve-1 -from room@muc.example.com/me {
            j body -body "eve, yesterday"
            j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp 2024-01-01T00:00:00Z
        }]
        c.conn feed [j message -type groupchat -id $oid -from room@muc.example.com/me {
            j body -body "mine"
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp 2024-01-01T00:01:00Z
        }]
        c.conn feed [j message -type groupchat -id live-1 -from room@muc.example.com/me {
            j body -body "live"
        }]
        string map [list $oid OID] [lsort [lmap m [dict get [c message messagestore get latest room@muc.example.com?join] messages] {
            list [dict get $m content body] [dict get $m own_id] [dict get $m server_status]
        }]]
    } -result {{live live-1 {}} {mine OID {}} {{eve, yesterday} {} {}}}

test muc-groupchat-occupant-id-not-own-without-self-id \
    {a stanza with an occupant-id is not own while our own occupant-id is unknown} \
    {*}$muc_common \
    -body {
        # join sent, self-presence not back yet: my_occupant_id still "",
        # though the room vouches for occupant ids
        c muc join -jid room@muc.example.com -nick me
        muc_info_answer room@muc.example.com $::muc_features
        c.conn feed [j message -type groupchat -id spoof-id \
            -from room@muc.example.com/me {
            j body -body "not mine"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id imposter
        }]
        set msg [lindex [dict get [c message messagestore get latest room@muc.example.com?join] messages] 0]
        dict get $msg own_id
    } -result {}

test muc-groupchat-own-by-occupant-id-not-nick \
    {a matching occupant-id marks a message own even under a different nick} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id my-msg-id \
            -from room@muc.example.com/renamed {
            j body -body "my echo"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        }]
        set msg [lindex [dict get [c message messagestore get latest room@muc.example.com?join] messages] 0]
        dict get $msg own_id
    } -result {my-msg-id}

test muc-stanza-id-not-from-room-ignored \
    {a <stanza-id> stamped by anyone but the room is not the room's server_id} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -from room@muc.example.com/someone {
            j body -body "forged sid"
            j stanza-id -ns urn:xmpp:sid:0 -id forged -by user@test.example.com
        }]
        set msg [lindex [dict get [c message messagestore get latest room@muc.example.com?join] messages] 0]
        dict get $msg server_id
    } -result {}

test muc-pm-stored {private messages stored under room@muc/nick} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type chat -from room@muc.example.com/someone {
            j body -body "secret msg"
        }]
        set msgs [dict get [c message messagestore get latest room@muc.example.com/someone] messages]
        list [llength $msgs] [dict get [lindex $msgs 0] content body]
    } -result {1 {secret msg}}

test muc-groupchat-not-in-message-module {groupchat messages don't reach message module} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -from room@muc.example.com/someone {
            j body -body "only in muc"
        }]
        llength [dict get [c message messagestore get latest room@muc.example.com] messages]
    } -result {0}

test muc-pm-not-in-message-module {MUC PMs don't reach message module} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type chat -from room@muc.example.com/someone {
            j body -body "private"
        }]
        # message module would store under bare JID; should be empty
        llength [dict get [c message messagestore get latest room@muc.example.com] messages]
    } -result {0}

test muc-dm-passes-through {DM from non-MUC contact passes through to message module} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type chat -from alice@example.com/phone {
            j body -body "regular dm"
        }]
        set msgs [dict get [c message messagestore get latest alice@example.com] messages]
        list [llength $msgs] [dict get [lindex $msgs 0] content body]
    } -result {1 {regular dm}}

test muc-store-delayed-uses-stamp {stored MUC message uses delay timestamp} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -from room@muc.example.com/someone {
            j body -body "old msg"
            j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp 2024-06-15T12:00:00Z
        }]
        set msg [lindex [dict get [c message messagestore get latest room@muc.example.com?join] messages] 0]
        set expected [ParseTimestamp 2024-06-15T12:00:00Z]
        expr {[dict get $msg timestamp] == $expected}
    } -result {1}

test muc-store-extracts-stanza-id {stored MUC message extracts stanza-id} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -from room@muc.example.com/someone {
            j body -body "with sid"
            j stanza-id -ns urn:xmpp:sid:0 -id srv99 -by room@muc.example.com
        }]
        set msg [lindex [dict get [c message messagestore get latest room@muc.example.com?join] messages] 0]
        dict get $msg server_id
    } -result {srv99}

test muc-groupchat-unknown-room-dropped {groupchat from a room we never joined is ignored} \
    {*}$muc_common \
    -body {
        c.conn feed [j message -type groupchat -from evil@muc.evil.example/mallory {
            j body -body "injected"
        }]
        list [llength [dict get [c message messagestore get latest evil@muc.evil.example?join] messages]] \
            [c muc get_subject -jid evil@muc.evil.example]
    } -result {0 {}}

# -- Reactions (XEP-0444) -----------------------------------------------------

test muc-reaction-occupant-id {a groupchat reaction keyed by occupant-id aggregates onto the target} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/someone {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j body -body "hi all"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/other {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j reactions -ns urn:xmpp:reactions:0 -id srv1 { j reaction -body 👍 }
        }]
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        dict get [lindex $msgs 0] reactions
    } -result {👍 {reactors other mine 0}}

test muc-reaction-no-occupant-id-dropped {a groupchat reaction with no occupant-id is dropped (fail-closed)} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/someone {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j body -body "hi all"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/other {
            j reactions -ns urn:xmpp:reactions:0 -id srv1 { j reaction -body 👍 }
        }]
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        dict exists [lindex $msgs 0] reactions
    } -result 0

# -- Own occupant-id (XEP-0421) -----------------------------------------------

test muc-self-occupant-id-tracked {self-presence occupant-id is captured and exposed} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c muc my_occupant_id -jid room@muc.example.com
    } -result {occ-me}

test muc-self-occupant-id-absent {no occupant-id in self-presence leaves it empty (non-0421 room)} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc my_occupant_id -jid room@muc.example.com
    } -result {}

test muc-own-message-by-occupant-id-despite-nick \
    {our own message is detected by occupant-id even when the nick was service-rewritten} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id my-msg-id \
            -from room@muc.example.com/me-renamed {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j body -body "still mine"
        }]
        set msg [lindex [dict get [c message messagestore get latest room@muc.example.com?join] messages] 0]
        dict get $msg is_outgoing
    } -result {1}

test muc-own-message-not-fooled-by-nick-spoof \
    {a message using our nick but a different occupant-id is not treated as ours} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id spoof-id \
            -from room@muc.example.com/me {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-impostor
            j body -body "not mine"
        }]
        set msg [lindex [dict get [c message messagestore get latest room@muc.example.com?join] messages] 0]
        dict get $msg is_outgoing
    } -result {0}

test muc-own-reaction-keyed-by-occupant-id \
    {our own reaction keys by occupant-id, so the reflected echo does not double-count} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/someone {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j body -body "hi all"
        }]
        set ts [dict get [lindex [dict get [c message messagestore get latest room@muc.example.com?join] messages] 0] timestamp]
        c message react -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join $ts] -emoji 👍
        # Room reflects our reaction back stamped with our occupant-id.
        c.conn feed [j message -type groupchat -from room@muc.example.com/me {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j reactions -ns urn:xmpp:reactions:0 -id srv1 { j reaction -body 👍 }
        }]
        set msgs [dict get [c message messagestore get latest room@muc.example.com?join] messages]
        dict get [lindex $msgs 0] reactions
    } -result {👍 {reactors me mine 1}}

# XEP-0444 3.3: a room that refuses our reaction (not-acceptable from a
# room restricting reactions) answers with the reaction's id, and our set on
# the message goes back as it was, told as <Reactions>; the one-to-one
# revert came first (interop 2026-11-07, R18), the room's error comes here.
test muc-reaction-refused-reverts \
    {a room's error answering our reaction puts our reactions back and says so with <Reactions>} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/someone {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j body -body "hi all"
        }]
        set chat room@muc.example.com?join
        set ts [dict get [lindex [dict get [c message messagestore get latest $chat] messages] 0] timestamp]
        c message react -chat $chat -id [row_id_of c $chat $ts] -emoji 👍
        set rid [xsearch [lindex [c.conn get_written] end] -get @id]
        set ::got {}
        tacky listen message <Reactions> {apply {{ev} { lappend ::got [dict get $ev -timestamp] }}}
        # An occupant echoing the id is not the room: nothing changes.
        c.conn feed [j message -type error -id $rid -from room@muc.example.com/someone {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set mid [dict keys [dict get [lindex [dict get [c message messagestore get latest $chat] messages] 0] reactions]]
        c.conn feed [j message -type error -id $rid -from room@muc.example.com {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set m [lindex [dict get [c message messagestore get latest $chat] messages] 0]
        list $mid [dict getdef $m reactions {}] [expr {$::got eq [list $ts]}] [dict get $m content body] \
            [c muc is_joined -jid room@muc.example.com]
    } -result {👍 {} 1 {hi all} 1}

test muc-occupant-id-stored-on-message {a peer message persists its occupant-id} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -from room@muc.example.com/someone {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-someone
            j body -body "hi"
        }]
        set msg [lindex [dict get [c message messagestore get latest room@muc.example.com?join] messages] 0]
        dict get $msg occupant_id
    } -result {occ-someone}

# -- Edits (XEP-0308) / moderation (XEP-0425) in a MUC ------------------------

proc muc_msgs {} {
    dict get [c message messagestore get latest room@muc.example.com?join] messages
}

test muc-edit-by-occupant-id \
    {a groupchat correction from the same occupant-id swaps the body} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/other {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j body -body "helo"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/other {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j replace -ns urn:xmpp:message-correct:0 -id srv1
            j body -body "hello"
        }]
        set m [lindex [muc_msgs] 0]
        list [dict get $m content body] [dict get $m edited] [llength [muc_msgs]]
    } -result {hello 1 1}

test muc-edit-occupant-spoof-rejected \
    {a correction from a different occupant-id does not edit the original} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/other {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j body -body "helo"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/impostor {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-impostor
            j replace -ns urn:xmpp:message-correct:0 -id srv1
            j body -body "HACKED"
        }]
        set m [lindex [muc_msgs] 0]
        list [dict get $m content body] [dict get $m edited]
    } -result {helo 0}

# A room without occupant-ids (MongooseIM): nothing ties a correction to the
# original's author, so it is dropped, not stored as a message of its own
# (which showed the corrected text twice).
test muc-edit-without-occupant-id-is-a-message-of-its-own \
    {a correction from another occupant with no occupant-id changes nothing and is shown as a message of its own} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/other {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j body -body "helo"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/other {
            j replace -ns urn:xmpp:message-correct:0 -id srv1
            j body -body "hello"
        }]
        set m [lindex [muc_msgs] 0]
        list [dict get $m content body] [dict get $m edited] [llength [muc_msgs]]
    } -result {helo 0 2}

test muc-reaction-ignores-origin-id-collision \
    {a reaction by stanza-id does not also land on a message whose origin-id equals it} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -from room@muc.example.com/alice {
            j stanza-id -ns urn:xmpp:sid:0 -id srvA -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-a
            j body -body "real"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/mallory {
            j stanza-id -ns urn:xmpp:sid:0 -id srvM -by room@muc.example.com
            j origin-id -ns urn:xmpp:sid:0 -id srvA
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-m
            j body -body "decoy"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/bob {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-b
            j reactions -ns urn:xmpp:reactions:0 -id srvA { j reaction -body 👍 }
        }]
        lmap m [lsort -command {apply {{a b} {expr {[dict get $a timestamp] - [dict get $b timestamp]}}}} [muc_msgs]] {
            dict exists $m reactions
        }
    } -result {1 0}

test muc-reaction-by-origin-id-lands-nowhere \
    {in a room a reaction naming a message's origin-id, not the room's stanza-id, does not attach to it} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -id oa -from room@muc.example.com/alice {
            j stanza-id -ns urn:xmpp:sid:0 -id srvA -by room@muc.example.com
            j origin-id -ns urn:xmpp:sid:0 -id oa
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-a
            j body -body "real"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/bob {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-b
            j reactions -ns urn:xmpp:reactions:0 -id oa { j reaction -body 👍 }
        }]
        dict exists [lindex [muc_msgs] 0] reactions
    } -result {0}

test muc-moderation-tombstones \
    {a moderated retraction broadcast from the room bare jid tombstones the message} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/other {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j body -body "spam"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j retract -ns urn:xmpp:message-retract:1 -id srv1 {
                j moderated -ns urn:xmpp:message-moderate:1 \
                    -by room@muc.example.com/mod
            }
        }]
        dict get [lindex [muc_msgs] 0] retracted
    } -result {1}

# Origin-ids are the sender's to choose, so two occupants' messages can
# share one: a correction or a retraction naming it is the one whose author
# it comes from, and the room's moderation names the room's stanza-id only.

proc muc_said {sid occ origin body} {
    c.conn feed [j message -type groupchat -id $origin -from room@muc.example.com/$occ {
        j stanza-id -ns urn:xmpp:sid:0 -id $sid -by room@muc.example.com
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        j origin-id -ns urn:xmpp:sid:0 -id $origin
        j body -body $body
    }]
}

proc muc_bodies {} {
    lmap m [lsort -command {apply {{a b} {expr {[dict get $a timestamp] - [dict get $b timestamp]}}}} [muc_msgs]] {
        list [dict getdef [dict getdef $m content {}] body ""] [dict get $m edited] [dict get $m retracted]
    }
}

test muc-edit-picks-the-author-among-rows-sharing-an-origin-id \
    {a correction naming an origin-id two occupants used rewrites its author's row, not the older one} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_said srv1 occ-1 same "first"
        muc_said srv2 occ-2 same "secnd"
        c.conn feed [j message -type groupchat -from room@muc.example.com/occ-2 {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-2
            j replace -ns urn:xmpp:message-correct:0 -id same
            j body -body "second"
        }]
        muc_bodies
    } -result {{first 0 0} {second 1 0}}

test muc-retract-picks-the-author-among-rows-sharing-an-origin-id \
    {an occupant's retraction naming an origin-id two occupants used takes back its own row, not the older one} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_said srv1 occ-1 same "first"
        muc_said srv2 occ-2 same "second"
        c.conn feed [j message -type groupchat -from room@muc.example.com/occ-2 {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-2
            j retract -ns urn:xmpp:message-retract:1 -id same
        }]
        muc_bodies
    } -result {{first 0 0} {{} 0 1}}

test muc-moderation-does-not-land-on-an-origin-id \
    {the room's moderation of a stanza-id not stored leaves alone an occupant's row whose origin-id is that id} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_said srv1 occ-1 srv-gone "mine"
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j retract -ns urn:xmpp:message-retract:1 -id srv-gone {
                j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/mod
            }
        }]
        list [muc_bodies] [c message messagestore pendingPatchCount room@muc.example.com?join]
    } -result {{{mine 0 0}} 1}

test muc-moderation-of-a-corrections-stanza-id-lands-on-the-original \
    {the room's moderation naming a correction's stanza-id tombstones the message it corrected} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_said srv1 occ-1 o1 "helo"
        c.conn feed [j message -type groupchat -id o2 -from room@muc.example.com/occ-1 {
            j stanza-id -ns urn:xmpp:sid:0 -id srv2 -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-1
            j origin-id -ns urn:xmpp:sid:0 -id o2
            j replace -ns urn:xmpp:message-correct:0 -id o1
            j body -body "hello"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j retract -ns urn:xmpp:message-retract:1 -id srv2 {
                j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/mod
            }
        }]
        muc_bodies
    } -result {{{} 1 1}}

test muc-held-moderation-does-not-land-on-an-origin-id \
    {a moderation held for a stanza-id is not applied to a row that arrives with that id as its origin-id} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j retract -ns urn:xmpp:message-retract:1 -id srv-gone {
                j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/mod
            }
        }]
        muc_said srv1 occ-1 srv-gone "mine"
        list [muc_bodies] [c message messagestore pendingPatchCount room@muc.example.com?join]
    } -result {{{mine 0 0}} 1}

test muc-reaction-by-a-corrections-stanza-id-lands-on-its-authors-row \
    {a reaction naming the stanza-id of a correction lands on the row the correction rewrote, not an older one sharing its origin-id} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_said srv1 occ-1 same "first"
        muc_said srv2 occ-2 same "secnd"
        c.conn feed [j message -type groupchat -from room@muc.example.com/occ-2 {
            j stanza-id -ns urn:xmpp:sid:0 -id srvC -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-2
            j replace -ns urn:xmpp:message-correct:0 -id same
            j body -body "second"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/bob {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-b
            j reactions -ns urn:xmpp:reactions:0 -id srvC { j reaction -body 👍 }
        }]
        lmap m [lsort -command {apply {{a b} {expr {[dict get $a timestamp] - [dict get $b timestamp]}}}} [muc_msgs]] {
            dict exists $m reactions
        }
    } -result {0 1}

test muc-a-correction-id-reused-by-another-occupant-keeps-its-alias \
    {occ-2 sends a correction of its own message under the id occ-1's correction carried: the alias stays on occ-1's message, so occ-1's next correction of its correction still rewrites its own row} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_said srv1 occ-1 o1 "helo"
        muc_said srv2 occ-2 o2 "mine"
        foreach {sid occ origin names body} {
            srv3 occ-1 c1 o1 "hello"
            srv4 occ-2 c1 o2 "theirs"
            srv5 occ-1 c2 c1 "hello world"
        } {
            c.conn feed [j message -type groupchat -id $origin -from room@muc.example.com/$occ {
                j stanza-id -ns urn:xmpp:sid:0 -id $sid -by room@muc.example.com
                j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
                j origin-id -ns urn:xmpp:sid:0 -id $origin
                j replace -ns urn:xmpp:message-correct:0 -id $names
                j body -body $body
            }]
        }
        muc_bodies
    } -result {{{hello world} 1 0} {theirs 1 0}}

test muc-occupant-retract-own-message-honoured \
    {a <retract> from an occupant naming its own message, by its occupant-id, tombstones it} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/other {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j body -body "oops"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/other {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j retract -ns urn:xmpp:message-retract:1 -id srv1
        }]
        dict get [lindex [muc_msgs] 0] retracted
    } -result {1}

test muc-occupant-retract-of-anothers-message-ignored \
    {a <retract> from an occupant whose occupant-id is not the author's is not honored, whatever its nick} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/other {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j body -body "keep me"
        }]
        # The author's nick, taken over by someone else.
        c.conn feed [j message -type groupchat -from room@muc.example.com/other {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-evil
            j retract -ns urn:xmpp:message-retract:1 -id srv1
        }]
        dict get [lindex [muc_msgs] 0] retracted
    } -result {0}

test muc-occupant-retract-without-occupant-id-ignored \
    {in a room without occupant-ids an occupant's <retract> has no identity to check and is not honored} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/other {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j body -body "keep me"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/other {
            j retract -ns urn:xmpp:message-retract:1 -id srv1
        }]
        dict get [lindex [muc_msgs] 0] retracted
    } -result {0}

# A room that vouches for no occupant ids (MongooseIM): XEP-0308 §5,
# XEP-0424 and XEP-0444 go by the full JID there. A live stanza from an
# occupant present since the message it names came in is that occupant's;
# one from a nick that left and came back, or from history, is not.
set muc_noids {http://jabber.org/protocol/muc urn:xmpp:sid:0 urn:xmpp:mam:2}

proc muc_noids_room {} {
    muc_join room@muc.example.com me -features $::muc_noids
    c.conn feed [muc_presence from room@muc.example.com/other self 0]
    c.conn feed [j message -type groupchat -id m1 -from room@muc.example.com/other {
        j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
        j body -body "helo"
    }]
}

test muc-noids-live-correction-by-present-nick \
    {in a room without occupant ids a live correction from the present author's nick patches its row} \
    {*}$muc_common \
    -body {
        muc_noids_room
        c.conn feed [j message -type groupchat -id m2 -from room@muc.example.com/other {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "hello"
        }]
        set m [lindex [muc_msgs] 0]
        list [dict get $m content body] [dict get $m edited] [llength [muc_msgs]]
    } -result {hello 1 1}

test muc-noids-correction-after-rejoin-dropped \
    {in a room without occupant ids a nick that left and came back may not correct what it said before (the refused one is a message of its own, as any)} \
    {*}$muc_common \
    -body {
        muc_noids_room
        c.conn feed [muc_presence from room@muc.example.com/other self 0 type unavailable]
        muc_pass 2
        c.conn feed [muc_presence from room@muc.example.com/other self 0]
        c.conn feed [j message -type groupchat -id m2 -from room@muc.example.com/other {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "HACKED"
        }]
        set m [lindex [muc_msgs] 0]
        list [dict get $m content body] [dict get $m edited]
    } -result {helo 0}

test muc-noids-correction-from-another-nick-dropped \
    {in a room without occupant ids a present occupant under another nick may not correct the message} \
    {*}$muc_common \
    -body {
        muc_noids_room
        c.conn feed [muc_presence from room@muc.example.com/mallory self 0]
        c.conn feed [j message -type groupchat -id m2 -from room@muc.example.com/mallory {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "HACKED"
        }]
        set m [lindex [muc_msgs] 0]
        list [dict get $m content body] [dict get $m edited]
    } -result {helo 0}

test muc-noids-delayed-correction-dropped \
    {in a room without occupant ids a correction from history (delayed) is not taken by its nick} \
    {*}$muc_common \
    -body {
        muc_noids_room
        c.conn feed [j message -type groupchat -id m2 -from room@muc.example.com/other {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "HACKED"
            j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp 2024-01-01T00:00:00Z
        }]
        set m [lindex [muc_msgs] 0]
        list [dict get $m content body] [dict get $m edited]
    } -result {helo 0}

test muc-noids-a-correction-replayed-by-the-history-adds-nothing \
    {in a room without occupant ids a correction taken live, a peer's and our own, that the join's history brings again (no telling whose) is no message of its own; one never seen is} \
    {*}$muc_common \
    -body {
        muc_noids_room
        c message send -chat room@muc.example.com?join -body "mine"
        set sent [lindex [c.conn get_written] end]
        c.conn feed [j message -type groupchat -id [xsearch $sent -get @id] -from room@muc.example.com/me { j body -body "mine" }]
        set id [dict get [lindex [c message messagestore rows room@muc.example.com?join] end] id]
        c message edit -chat room@muc.example.com?join -id $id -body "mine, edited"
        set edit [lindex [c.conn get_written] end]
        c.conn feed [j message -type groupchat -id m2 -from room@muc.example.com/other {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "hello"
        }]
        set before [llength [muc_msgs]]
        foreach {nick eid target body} [list other m2 m1 hello \
                me [xsearch $edit -get @id] [xsearch $edit replace -get @id] "mine, edited" other m9 m1 "unseen"] {
            c.conn feed [j message -type groupchat -id $eid -from room@muc.example.com/$nick {
                j replace -ns urn:xmpp:message-correct:0 -id $target
                j body -body $body
                j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp 2024-01-01T00:00:00Z
            }]
            lappend before [llength [muc_msgs]]
        }
        set before
    } -result {2 2 2 3}

test muc-noids-deferred-correction-not-applied-to-the-nicks-next-holder \
    {in a room without occupant ids a live correction (and a retraction) naming an id not stored waits; when its author left and someone else, under the same nick, sends a message under that id, the waiting patches do not touch it, and the correction is a message of its own} \
    {*}$muc_common \
    -body {
        muc_noids_room
        c.conn feed [j message -type groupchat -id c1 -from room@muc.example.com/other {
            j replace -ns urn:xmpp:message-correct:0 -id later
            j body -body "HACKED"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/other {
            j retract -ns urn:xmpp:message-retract:1 -id later
        }]
        c.conn feed [muc_presence from room@muc.example.com/other self 0 type unavailable]
        muc_pass 2
        c.conn feed [muc_presence from room@muc.example.com/other self 0]
        muc_pass 2
        c.conn feed [j message -type groupchat -id later -from room@muc.example.com/other {
            j stanza-id -ns urn:xmpp:sid:0 -id srv9 -by room@muc.example.com
            j body -body "the newcomer's own words"
        }]
        lmap r [muc_msgs] { list [dict getdef [dict getdef $r content {}] body ""] [dict get $r edited] [dict get $r retracted] }
    } -result {{helo 0 0} {HACKED 0 0} {{the newcomer's own words} 0 0}}

test muc-noids-live-retraction-by-present-nick \
    {in a room without occupant ids the present author's live retraction tombstones its row} \
    {*}$muc_common \
    -body {
        muc_noids_room
        c.conn feed [j message -type groupchat -from room@muc.example.com/other {
            j retract -ns urn:xmpp:message-retract:1 -id srv1
        }]
        dict get [lindex [muc_msgs] 0] retracted
    } -result {1}

test muc-noids-live-reaction-by-present-nick \
    {in a room without occupant ids a present occupant's live reaction lands, keyed by its nick} \
    {*}$muc_common \
    -body {
        muc_noids_room
        c.conn feed [j message -type groupchat -from room@muc.example.com/other {
            j reactions -ns urn:xmpp:reactions:0 -id srv1 { j reaction -body 👍 }
        }]
        set gone [dict exists [lindex [muc_msgs] 0] reactions]
        c.conn feed [j message -type groupchat -from room@muc.example.com/stranger {
            j reactions -ns urn:xmpp:reactions:0 -id srv1 { j reaction -body 👎 }
        }]
        list $gone [dict get [lindex [muc_msgs] 0] reactions]
    } -result {1 {👍 {reactors other mine 0}}}

# A room's private chat (room/nick): every message in it comes from that
# one occupant JID, which XEP-0308 §5 has a correction match; the room
# need not stamp an occupant-id on a private message, and where both carry
# one they must agree. 2026-12-04: a partner's correction showed as a
# second message.
proc muc_pm_original {args} {
    muc_join room@muc.example.com me -occupant occ-me
    c.conn feed [muc_presence from room@muc.example.com/other self 0 occupant occ-other]
    c.conn feed [j message -type chat -id p1 -from room@muc.example.com/other {
        j x -ns http://jabber.org/protocol/muc#user
        if {[llength $args]} { j occupant-id -ns urn:xmpp:occupant-id:0 -id [lindex $args 0] }
        j body -body "helo"
    }]
}

proc muc_pm_msgs {} {
    dict get [c message messagestore get latest room@muc.example.com/other] messages
}

test muc-pm-correction-without-occupant-id \
    {a correction in a room's private chat from the partner's occupant JID patches its row} \
    {*}$muc_common \
    -body {
        muc_pm_original
        c.conn feed [j message -type chat -id p2 -from room@muc.example.com/other {
            j x -ns http://jabber.org/protocol/muc#user
            j replace -ns urn:xmpp:message-correct:0 -id p1
            j body -body "hello"
        }]
        set m [lindex [muc_pm_msgs] 0]
        list [dict get $m content body] [dict get $m edited] [llength [muc_pm_msgs]]
    } -result {hello 1 1}

test muc-pm-correction-with-occupant-id \
    {a correction in a room's private chat carrying the original's occupant-id patches its row} \
    {*}$muc_common \
    -body {
        muc_pm_original occ-other
        c.conn feed [j message -type chat -id p2 -from room@muc.example.com/other {
            j x -ns http://jabber.org/protocol/muc#user
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j replace -ns urn:xmpp:message-correct:0 -id p1
            j body -body "hello"
        }]
        set m [lindex [muc_pm_msgs] 0]
        list [dict get $m content body] [dict get $m edited] [llength [muc_pm_msgs]]
    } -result {hello 1 1}

test muc-pm-correction-from-another-occupant-refused \
    {a correction in a room's private chat whose occupant-id is not the original's leaves it alone} \
    {*}$muc_common \
    -body {
        muc_pm_original occ-other
        c.conn feed [j message -type chat -id p2 -from room@muc.example.com/other {
            j x -ns http://jabber.org/protocol/muc#user
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-evil
            j replace -ns urn:xmpp:message-correct:0 -id p1
            j body -body "HACKED"
        }]
        set m [lindex [muc_pm_msgs] 0]
        list [dict get $m content body] [dict get $m edited]
    } -result {helo 0}

test muc-pm-correction-of-our-message-refused \
    {the partner in a room's private chat may not correct a message we sent there} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c message send -chat room@muc.example.com/other -body "mine"
        set oid [dict get [lindex [muc_pm_msgs] 0] own_id]
        c.conn feed [j message -type chat -id p2 -from room@muc.example.com/other {
            j x -ns http://jabber.org/protocol/muc#user
            j replace -ns urn:xmpp:message-correct:0 -id $oid
            j body -body "HACKED"
        }]
        set mine ""
        foreach msg [muc_pm_msgs] { if {[dict get $msg own_id] eq $oid} { set mine $msg } }
        list [dict get $mine content body] [dict get $mine edited]
    } -result {mine 0}

test muc-pm-our-correction-names-the-sent-id \
    {our correction in a room's private chat names the id and origin-id the original went out with} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn clear
        c message send -chat room@muc.example.com/other -body "helo"
        set sent [lindex [c.conn get_written] end]
        set ts [dict get [lindex [muc_pm_msgs] 0] timestamp]
        c message edit -chat room@muc.example.com/other \
            -id [row_id_of c room@muc.example.com/other $ts] -body "hello"
        set corr [lindex [c.conn get_written] end]
        set rid [xsearch $corr replace -ns urn:xmpp:message-correct:0 -get @id]
        list [expr {$rid eq [xsearch $sent -get @id]}] \
            [expr {$rid eq [xsearch $sent origin-id -ns urn:xmpp:sid:0 -get @id]}] \
            [xsearch $corr -get @type] [llength [muc_pm_msgs]] \
            [dict get [lindex [muc_pm_msgs] 0] content body]
    } -result {1 1 chat 1 hello}

# A room that vouches for occupant ids, and a row of a message it stamped
# none on, or that was read before the room's disco#info answered: the
# occupant present under that nick since before the message came is its
# author, as in a room that vouches for none.
test muc-edit-by-nick-when-the-original-has-no-occupant-id \
    {a live correction from the present author's nick patches a row stored with no occupant-id} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence from room@muc.example.com/other self 0 occupant occ-other]
        c.conn feed [muc_presence from room@muc.example.com/me self 1 occupant occ-me]
        muc_pass 2
        c.conn feed [j message -type groupchat -id m1 -from room@muc.example.com/other {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j body -body "helo"
        }]
        set before [dict get [lindex [muc_msgs] 0] occupant_id]
        muc_info_answer room@muc.example.com $::muc_features
        c.conn feed [j message -type groupchat -id m2 -from room@muc.example.com/other {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "hello"
        }]
        set m [lindex [muc_msgs] 0]
        list $before [dict get $m content body] [dict get $m edited] [llength [muc_msgs]]
    } -result {{} hello 1 1}

test muc-own-retract-goes-out \
    {retract of our own room message sends a groupchat <retract> naming the room's stanza-id and tombstones it} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c message send -chat room@muc.example.com?join -body "oops"
        set oid [dict get [lindex [muc_msgs] 0] own_id]
        c.conn feed [j message -type groupchat -id $oid \
            -from room@muc.example.com/me {
            j stanza-id -ns urn:xmpp:sid:0 -id srvA -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j body -body "oops"
        }]
        set ts [dict get [lindex [muc_msgs] 0] timestamp]
        c message retract -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join $ts]
        set out [lindex [c.conn get_written] end]
        list [xsearch $out -get @type] [xsearch $out -get @to] \
            [xsearch $out retract -ns urn:xmpp:message-retract:1 -get @id] \
            [llength [xsearch $out store -ns urn:xmpp:hints]] \
            [dict get [lindex [muc_msgs] 0] retracted]
    } -result {groupchat room@muc.example.com srvA 1 1}

# Before the room's echo our own message has no stanza-id, and the
# room's other members resolve a reaction, a reply or a moderation by
# nothing else: what would name it by our origin-id is not sent.

proc muc_unechoed {body} {
    c message send -chat room@muc.example.com?join -body $body
    dict get [lindex [muc_msgs] 0] timestamp
}

test muc-react-before-the-echo-sends-nothing \
    {a reaction to our own room message before its echo sends nothing and files nothing} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        set ts [muc_unechoed "mine"]
        c.conn clear
        c message react -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join $ts] -emoji 👍
        list [llength [c.conn get_written]] [dict exists [lindex [muc_msgs] 0] reactions]
    } -result {0 0}

test muc-reply-before-the-echo-names-no-origin-id \
    {a reply to our own room message before its echo goes out without a reply pointer or a quote} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        set ts [muc_unechoed "mine"]
        c.conn clear
        c message send -chat room@muc.example.com?join -body "and more" -reply_ts $ts
        set out [lindex [c.conn get_written] end]
        list [llength [xsearch $out reply -ns urn:xmpp:reply:0]] [xsearch $out body -get body]
    } -result {0 {and more}}

# Cheogram puts a reply it sends in a room in a thread of a new id when the
# message it answers is in none (ConversationFragment quoteMessage), and its
# quote ends in a blank line the fallback covers. The thread names no
# message here, so the reply is on the timeline, where the chat list's
# newest row is too.
test muc-cheogram-reply-in-a-thread-of-its-own-is-on-the-timeline \
    {a reply to our room message that Cheogram put in a thread of a new id is paged on the timeline, its quote cut} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        set ts [muc_unechoed "Привет 👋 мир"]
        set oid [dict get [lindex [muc_msgs] 0] own_id]
        c.conn feed [j message -type groupchat -id $oid -from room@muc.example.com/me {
            j body -body "Привет 👋 мир"
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j stanza-id -ns urn:xmpp:sid:0 -id S-OURS -by room@muc.example.com
        }]
        c.conn feed [j message -type groupchat -id c1 -from room@muc.example.com/alice {
            j thread -ns jabber:client -body 8c1f0e7a-uuid
            j reply -ns urn:xmpp:reply:0 -to room@muc.example.com/me -id S-OURS
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j body -start 0 -end 16 }
            j body -body "> Привет 👋 мир\n\nОтвет 🎉"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-alice
            j stanza-id -ns urn:xmpp:sid:0 -id S-REPLY -by room@muc.example.com
        }]
        set ::tl {}
        c message history -chat room@muc.example.com?join -limit 50 -thread "" -command {set ::tl}
        set reply [lindex $::tl end]
        list [lmap m $::tl { dict get $m server_id }] [dict get $reply content body] \
            [expr {[dict get $reply reply_to_ts] == [dict get [lindex $::tl 0] timestamp]}] \
            [dict get $reply thread] [dict exists $reply thread_root_ts] \
            [dict get [c message messagestore lastMessage room@muc.example.com?join] server_id]
    } -result {{S-OURS S-REPLY} {Ответ 🎉} 1 8c1f0e7a-uuid 0 S-REPLY}

# A room that keeps no archive vouches for no stanza-id (no urn:xmpp:sid:0,
# no urn:xmpp:mam:2 in its disco#info; ejabberd with mam off stamps one all
# the same, which is anyone's word). A reply there names the message by the
# id its sender gave it, its origin-id, as Conversations does (XEP-0461 §3),
# and one received resolves by it among the rows of the occupant it names.
# Before 1.2.23 such a reply went out with no <reply/> and no quote.
set muc_noarchive {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0}

proc muc_noarchive_room {} {
    muc_join room@muc.example.com me -occupant occ-me -features $::muc_noarchive
    c.conn feed [muc_presence from room@muc.example.com/alice self 0]
    c.conn feed [j message -type groupchat -id A-WIRE -from room@muc.example.com/alice {
        j origin-id -ns urn:xmpp:sid:0 -id A-ORIG
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-alice
        j stanza-id -ns urn:xmpp:sid:0 -id S-UNVOUCHED -by room@muc.example.com
        j body -body "hello room"
    }]
    dict get [lindex [muc_msgs] 0] timestamp
}

test muc-noarchive-reply-names-the-origin-id \
    {in a room with no archive a reply names the message's origin-id and quotes it} \
    {*}$muc_common \
    -body {
        set ts [muc_noarchive_room]
        c.conn clear
        c message send -chat room@muc.example.com?join -body "hi alice" -reply_ts $ts
        set out [lindex [c.conn get_written] end]
        set r [lindex [xsearch $out reply -ns urn:xmpp:reply:0] 0]
        list [dict get [lindex [muc_msgs] 0] server_id] \
            [xsearch $r -get @id] [xsearch $r -get @to] [xsearch $out body -get body] \
            [expr {[dict get [lindex [muc_msgs] end] reply_to_ts] == $ts}]
    } -result [list {} A-ORIG room@muc.example.com/alice "> hello room\nhi alice" 1]

test muc-noarchive-reply-to-our-own-names-its-origin-id \
    {in a room with no archive a reply to our own message names our origin-id, echo or not} \
    {*}$muc_common \
    -body {
        muc_noarchive_room
        c message send -chat room@muc.example.com?join -body "mine"
        set ts [dict get [lindex [muc_msgs] end] timestamp]
        set oid [dict get [lindex [muc_msgs] end] own_id]
        c.conn clear
        c message send -chat room@muc.example.com?join -body "and more" -reply_ts $ts
        set out [lindex [c.conn get_written] end]
        list [expr {[xsearch $out reply -ns urn:xmpp:reply:0 -get @id] eq $oid}] \
            [xsearch $out reply -ns urn:xmpp:reply:0 -get @to] [xsearch $out body -get body]
    } -result [list 1 room@muc.example.com/me "> mine\nand more"]

test muc-noarchive-sticker-reply-names-the-origin-id \
    {in a room with no archive a sticker answer carries the reply pointer} \
    {*}$muc_common \
    -body {
        set ts [muc_noarchive_room]
        c.conn clear
        c message send -chat room@muc.example.com?join -body lily -reply_ts $ts \
            -sticker [dict create pack P1 attachment [dict create \
                url https://up.example.com/s1.png type image mime image/png size 55 \
                width 8 height 8 desc lily]]
        set out [lindex [c.conn get_written] end]
        list [xsearch $out reply -ns urn:xmpp:reply:0 -get @id] \
            [llength [xsearch $out sticker -ns urn:xmpp:stickers:0]] \
            [expr {[dict get [lindex [muc_msgs] end] reply_to_ts] == $ts}]
    } -result {A-ORIG 1 1}

test muc-noarchive-received-reply-resolves-by-the-senders-id \
    {in a room with no archive a reply naming a message's origin-id draws its quote, from that occupant only} \
    {*}$muc_common \
    -body {
        set ts [muc_noarchive_room]
        c.conn feed [muc_presence from room@muc.example.com/bob self 0]
        foreach {id to} {B1 room@muc.example.com/alice B2 room@muc.example.com/bob B3 ""} {
            c.conn feed [j message -type groupchat -id $id -from room@muc.example.com/bob {
                j origin-id -ns urn:xmpp:sid:0 -id $id
                if {$to ne ""} {
                    j reply -ns urn:xmpp:reply:0 -to $to -id A-ORIG
                } else {
                    j reply -ns urn:xmpp:reply:0 -id A-ORIG
                }
                j body -body "answer $id"
            }]
        }
        lmap m [lrange [muc_msgs] 1 end] {
            list [dict get $m content body] \
                [expr {[dict getdef $m reply_to_ts ""] eq $ts}] [dict getdef $m reply_body ""]
        }
    } -result {{{answer B1} 1 {hello room}} {{answer B2} 0 {}} {{answer B3} 0 {}}}

test muc-archived-reply-still-names-the-stanza-id \
    {in a room that keeps an archive a reply names the room's stanza-id, never the origin-id} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id A-WIRE -from room@muc.example.com/alice {
            j origin-id -ns urn:xmpp:sid:0 -id A-ORIG
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-alice
            j stanza-id -ns urn:xmpp:sid:0 -id S-ALICE -by room@muc.example.com
            j body -body "hello room"
        }]
        set ts [dict get [lindex [muc_msgs] 0] timestamp]
        c.conn clear
        c message send -chat room@muc.example.com?join -body "hi" -reply_ts $ts
        set out [lindex [c.conn get_written] end]
        c.conn feed [j message -type groupchat -id B1 -from room@muc.example.com/alice {
            j reply -ns urn:xmpp:reply:0 -to room@muc.example.com/alice -id A-ORIG
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-alice
            j stanza-id -ns urn:xmpp:sid:0 -id S-B1 -by room@muc.example.com
            j body -body "by origin"
        }]
        list [xsearch $out reply -ns urn:xmpp:reply:0 -get @id] \
            [dict getdef [lindex [muc_msgs] end] reply_to_ts ""]
    } -result {S-ALICE {}}

# A room may list urn:xmpp:sid:0 and stamp nothing: Prosody 13's room with
# archiving off (mod_muc_mam lists the feature whatever the room's
# setting). The fallback is per message (since 1.2.24): a row filed with no
# stanza-id, received or our own the room reflected, is named by its
# sender's id; our own send the server has not taken yet waits for nothing
# and still names nothing, as its echo may bring the stanza-id.
set muc_stampless {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0}

proc muc_stampless_room {} {
    muc_join room@muc.example.com me -occupant occ-me -features $::muc_stampless
    c.conn feed [muc_presence from room@muc.example.com/alice self 0]
    c.conn feed [j message -type groupchat -id A-WIRE -from room@muc.example.com/alice {
        j origin-id -ns urn:xmpp:sid:0 -id A-ORIG
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-alice
        j body -body "hello room"
    }]
    dict get [lindex [muc_msgs] 0] timestamp
}

test muc-stampless-reply-names-the-origin-id \
    {in a room that lists urn:xmpp:sid:0 but stamped no stanza-id on the message a reply names its origin-id and quotes it} \
    {*}$muc_common \
    -body {
        set ts [muc_stampless_room]
        c.conn clear
        c message send -chat room@muc.example.com?join -body "hi alice" -reply_ts $ts
        set out [lindex [c.conn get_written] end]
        set r [lindex [xsearch $out reply -ns urn:xmpp:reply:0] 0]
        list [dict get [lindex [muc_msgs] 0] server_id] \
            [xsearch $r -get @id] [xsearch $r -get @to] [xsearch $out body -get body] \
            [expr {[dict get [lindex [muc_msgs] end] reply_to_ts] == $ts}]
    } -result [list {} A-ORIG room@muc.example.com/alice "> hello room\nhi alice" 1]

test muc-stampless-reply-to-our-reflected-names-its-origin-id \
    {in such a room a reply to our own message the room reflected with no stanza-id names our origin-id} \
    {*}$muc_common \
    -body {
        muc_stampless_room
        c message send -chat room@muc.example.com?join -body "mine"
        set oid [dict get [lindex [muc_msgs] end] own_id]
        c.conn feed [j message -type groupchat -id $oid -from room@muc.example.com/me {
            j body -body "mine"
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        }]
        set row [lindex [muc_msgs] end]
        c.conn clear
        c message send -chat room@muc.example.com?join -body "and more" \
            -reply_ts [dict get $row timestamp]
        set out [lindex [c.conn get_written] end]
        list [dict get $row server_status] [dict get $row server_id] \
            [expr {[xsearch $out reply -ns urn:xmpp:reply:0 -get @id] eq $oid}] \
            [xsearch $out reply -ns urn:xmpp:reply:0 -get @to] [xsearch $out body -get body]
    } -result [list {} {} 1 room@muc.example.com/me "> mine\nand more"]

test muc-stampless-reply-before-the-echo-names-nothing \
    {in such a room a reply to our own send the server has not taken yet still goes out with no pointer} \
    {*}$muc_common \
    -body {
        muc_stampless_room
        c message send -chat room@muc.example.com?join -body "mine"
        set row [lindex [muc_msgs] end]
        c.conn clear
        c message send -chat room@muc.example.com?join -body "and more" \
            -reply_ts [dict get $row timestamp]
        set out [lindex [c.conn get_written] end]
        list [dict get $row server_status] \
            [llength [xsearch $out reply -ns urn:xmpp:reply:0]] [xsearch $out body -get body]
    } -result {pending 0 {and more}}

test muc-stampless-received-reply-resolves-by-the-senders-id \
    {in such a room a reply naming a message's origin-id draws its quote, from that occupant only} \
    {*}$muc_common \
    -body {
        set ts [muc_stampless_room]
        c.conn feed [muc_presence from room@muc.example.com/bob self 0]
        foreach {id to} {B1 room@muc.example.com/alice B2 room@muc.example.com/bob} {
            c.conn feed [j message -type groupchat -id $id -from room@muc.example.com/bob {
                j origin-id -ns urn:xmpp:sid:0 -id $id
                j reply -ns urn:xmpp:reply:0 -to $to -id A-ORIG
                j body -body "answer $id"
            }]
        }
        lmap m [lrange [muc_msgs] 1 end] {
            list [dict get $m content body] \
                [expr {[dict getdef $m reply_to_ts ""] eq $ts}] [dict getdef $m reply_body ""]
        }
    } -result {{{answer B1} 1 {hello room}} {{answer B2} 0 {}}}

test muc-archived-reply-to-a-stamped-row-ignores-the-settled-rule \
    {in a room that keeps an archive a reply to our own reflected message names the room's stanza-id} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c message send -chat room@muc.example.com?join -body "mine"
        set oid [dict get [lindex [muc_msgs] end] own_id]
        c.conn feed [j message -type groupchat -id $oid -from room@muc.example.com/me {
            j body -body "mine"
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j stanza-id -ns urn:xmpp:sid:0 -id S-MINE -by room@muc.example.com
        }]
        c.conn clear
        c message send -chat room@muc.example.com?join -body "and more" \
            -reply_ts [dict get [lindex [muc_msgs] end] timestamp]
        xsearch [lindex [c.conn get_written] end] reply -ns urn:xmpp:reply:0 -get @id
    } -result S-MINE

test muc-moderate-before-the-echo-fails \
    {moderating our own room message before its echo fails, saying so, and sends nothing} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        set ts [muc_unechoed "mine"]
        c.conn clear
        list [catch {c message moderate -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join $ts]} err] \
            $err [llength [c.conn get_written]]
    } -result {1 {That message has not reached the room yet} 0}

test muc-own-retract-before-the-echo-names-the-origin-id \
    {retracting our own room message before its echo names its origin-id and tombstones it} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        set ts [muc_unechoed "oops"]
        set oid [dict get [lindex [muc_msgs] 0] own_id]
        c.conn clear
        c message retract -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join $ts]
        set out [lindex [c.conn get_written] end]
        list [expr {[xsearch $out retract -ns urn:xmpp:message-retract:1 -get @id] eq $oid}] \
            [dict get [lindex [muc_msgs] 0] retracted]
    } -result {1 1}

test muc-retract-of-anothers-message-sends-nothing \
    {retract of another occupant's room message sends nothing and says why: that is moderation (anotherim-js#99: never a quiet nothing)} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/other {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j body -body "theirs"
        }]
        set n [llength [c.conn get_written]]
        set e [catch {c message retract -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join [dict get [lindex [muc_msgs] 0] timestamp]]} err opts]
        list $e $err [dict get $opts -errorcode] \
            [expr {[llength [c.conn get_written]] - $n}] [dict get [lindex [muc_msgs] 0] retracted]
    } -result {1 {Not our message: another's is deleted by moderation} {TACKY_MESSAGE RETRACT NOT_OURS} 0 0}

test muc-retract-of-no-message-says-so \
    {retract naming an id no message has sends nothing and says so} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        set n [llength [c.conn get_written]]
        set e [catch {c message retract -chat room@muc.example.com?join -id no-such-row} err opts]
        list $e $err [expr {[llength [c.conn get_written]] - $n}]
    } -result {1 {no message no-such-row in room@muc.example.com?join} 0}

# A Telegram channel bridged by tackygram (anotherim-js#99, tackygram#11):
# our post, reflected with our origin-id and the Telegram id as its
# stanza-id, its correction refused by the gateway, and then retracted by
# us -- by that stanza-id -- or deleted on Telegram, which the gateway tells
# as the room's moderated retraction of the stanza-id.
proc muc_gateway_post {} {
    muc_join room@muc.example.com me -occupant occ-me
    c message send -chat room@muc.example.com?join -body "the post"
    set oid [dict get [lindex [muc_msgs] 0] own_id]
    c.conn feed [j message -type groupchat -id $oid -from room@muc.example.com/me {
        j origin-id -ns urn:xmpp:sid:0 -id $oid
        j stanza-id -ns urn:xmpp:sid:0 -id 2847 -by room@muc.example.com
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        j body -body "the post"
    }]
    set id [dict get [lindex [muc_msgs] 0] id]
    c message edit -chat room@muc.example.com?join -id $id -body "the post!"
    set cid [xsearch [lindex [c.conn get_written] end] -get @id]
    c.conn feed [j message -type error -id $cid -from room@muc.example.com {
        j error -type cancel {
            j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Telegram has no such message of yours to be corrected."
        }
    }]
    return $id
}

test muc-gateway-post-refused-correction-rolls-back \
    {the gateway room's refusal of our correction puts our post's text back and says why} \
    {*}$muc_common \
    -body {
        set ::ev {}
        tacky listen message <EditRefused> {apply {{ev} { lappend ::ev [dict get $ev -condition] [dict get $ev -error] }}}
        muc_gateway_post
        set m [lindex [muc_msgs] 0]
        list [dict get $m content body] [dict get $m edited] [dict get $m server_status] $::ev
    } -result {{the post} 0 {} {item-not-found {Telegram has no such message of yours to be corrected.}}}

test muc-edit-refused-by-an-occupant-changes-nothing \
    {an occupant echoing our correction's id in an error is not the room: the correction stays} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c message send -chat room@muc.example.com?join -body "a"
        set id [dict get [lindex [muc_msgs] 0] id]
        c message edit -chat room@muc.example.com?join -id $id -body "b"
        set cid [xsearch [lindex [c.conn get_written] end] -get @id]
        c.conn feed [j message -type error -id $cid -from room@muc.example.com/someone {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        dict get [lindex [muc_msgs] 0] content body
    } -result b

test muc-gateway-post-retract-after-a-refused-correction \
    {our post in a gateway's room, its correction refused, is still retracted by its stanza-id} \
    {*}$muc_common \
    -body {
        set id [muc_gateway_post]
        c.conn clear
        c message retract -chat room@muc.example.com?join -id $id
        set out [lindex [c.conn get_written] end]
        list [llength [c.conn get_written]] [xsearch $out -get @type] \
            [xsearch $out retract -ns urn:xmpp:message-retract:1 -get @id] \
            [dict get [lindex [muc_msgs] 0] retracted]
    } -result {1 groupchat 2847 1}

test muc-gateway-post-deleted-on-telegram-tombstones-our-row \
    {the room's moderated retraction of our post's stanza-id tombstones our own row} \
    {*}$muc_common \
    -body {
        muc_gateway_post
        c.conn feed [j message -type groupchat -id tg-chan-2847-x -from room@muc.example.com {
            j retract -ns urn:xmpp:message-retract:1 -id 2847 {
                j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com
            }
            j body -body "This message was deleted in Telegram."
        }]
        set rows [muc_msgs]
        list [llength $rows] [dict get [lindex $rows 0] retracted] [dict get [lindex $rows 0] is_outgoing]
    } -result {1 1 1}

test muc-moderate-sends-iq \
    {moderate sends a XEP-0425 moderate IQ to the room referencing the stanza-id} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -id srv1 \
            -from room@muc.example.com/other {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j body -body "spam"
        }]
        set ts [dict get [lindex [muc_msgs] 0] timestamp]
        c message moderate -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join $ts]
        set iq [lindex [c.conn get_written] end]
        list [xsearch $iq moderate -ns urn:xmpp:message-moderate:1 -get @id] \
             [llength [xsearch $iq moderate retract \
                 -ns urn:xmpp:message-retract:1]]
    } -result {srv1 1}

# -- Editing our OWN MUC message (occupant-id backfill + auth) ----------------

test muc-own-edit-roundtrip-no-duplicate \
    {our own message's echo backfills occupant_id, and the correction echo re-applies without duplicating} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c message send -chat room@muc.example.com?join -body "а"
        set oid [dict get [lindex [muc_msgs] 0] own_id]
        # Room echoes our message back with a stanza-id + our occupant-id.
        c.conn feed [j message -type groupchat -id $oid \
            -from room@muc.example.com/me {
            j stanza-id -ns urn:xmpp:sid:0 -id srvA -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j body -body "а"
        }]
        set m [lindex [muc_msgs] 0]
        set backfilled [dict get $m occupant_id]
        # Correct it. The edit references the origin-id (our @id, oid), NOT
        # the stanza-id, so a strict peer can correlate it (XEP-0308).
        c message edit -chat room@muc.example.com?join \
            -id [row_id_of c room@muc.example.com?join [dict get $m timestamp]] -body "б"
        # Room echoes the correction back, reflecting our <replace id=oid>.
        c.conn feed [j message -type groupchat -id corr1 \
            -from room@muc.example.com/me {
            j stanza-id -ns urn:xmpp:sid:0 -id srvB -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j replace -ns urn:xmpp:message-correct:0 -id $oid
            j body -body "б"
        }]
        set msgs [muc_msgs]
        list $backfilled [llength $msgs] \
            [dict get [lindex $msgs 0] content body] [dict get [lindex $msgs 0] edited]
    } -result {occ-me 1 б 1}

test muc-edit-replace-id-is-origin-not-stanza-id \
    {a MUC correction references the origin-id, never the room stanza-id (XEP-0308)} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c message send -chat room@muc.example.com?join -body "а"
        set oid [dict get [lindex [muc_msgs] 0] own_id]
        # Confirm the send so the row carries a stanza-id distinct from oid.
        c.conn feed [j message -type groupchat -id $oid \
            -from room@muc.example.com/me {
            j stanza-id -ns urn:xmpp:sid:0 -id srvA -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j body -body "а"
        }]
        set m [lindex [muc_msgs] 0]
        c message edit -chat room@muc.example.com?join \
            -id [row_id_of c room@muc.example.com?join [dict get $m timestamp]] -body "б"
        set sent [lindex [c.conn get_written] end]
        set replaceId [xsearch $sent replace \
            -ns urn:xmpp:message-correct:0 -get @id]
        list [expr {$replaceId eq $oid}] [expr {$replaceId eq "srvA"}]
    } -result {1 0}

test muc-own-edit-spoof-still-rejected \
    {a correction of our own message from a different occupant-id is not applied to it} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        c message send -chat room@muc.example.com?join -body "mine"
        set oid [dict get [lindex [muc_msgs] 0] own_id]
        c.conn feed [j message -type groupchat -id $oid \
            -from room@muc.example.com/me {
            j stanza-id -ns urn:xmpp:sid:0 -id srvA -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j body -body "mine"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/impostor {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-evil
            j replace -ns urn:xmpp:message-correct:0 -id srvA
            j body -body "HACKED"
        }]
        set mine ""
        foreach msg [muc_msgs] {
            if {[dict get $msg own_id] eq $oid} { set mine $msg }
        }
        list [dict get $mine content body] [dict get $mine edited]
    } -result {mine 0}

# -- Error stanzas from a room ------------------------------------------------
#
# Some servers report putting us out of a room by returning the broadcast
# they could not deliver as type=error, with the removal notice folded in:
# `role none` + status 110 is about us, while the body and occupant-id still
# belong to whoever wrote the message. XEP-0045 7.14 asks for a
# <presence type='unavailable'> instead, so nothing else recognises it.

proc muc_error {args} {
    set defaults {
        from room@muc.example.com/me by room@muc.example.com
        role none codes 110 body "" occupant "" sid "" x 1
    }
    set opts [dict merge $defaults $args]
    set from [dict get $opts from]
    set by [dict get $opts by]
    set role [dict get $opts role]
    set codes [dict get $opts codes]
    set body [dict get $opts body]
    set occ [dict get $opts occupant]
    set sid [dict get $opts sid]
    set withX [dict get $opts x]

    j message -type error -from $from -id 60f2fa56-6ebc-40d2-aa72-99b3f7a5c5a7 {
        if {$sid ne ""} {
            j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $by
        }
        if {$occ ne ""} {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        }
        j error -type cancel {
            j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas \
                -body "User session terminated"
        }
        if {$withX} {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -jid user@test.example.com/res -role $role \
                    -affiliation member
                foreach code $codes {
                    j status -code $code
                }
            }
        }
        if {$body ne ""} {
            j body -body $body
        }
    }
}

test muc-error-no-phantom-chat {a room's error stanza never becomes a 1:1 chat} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [muc_error body "no see how." occupant other-occ \
                         sid 1787209304870024]
        list [c message messagestore count room@muc.example.com] \
             [c message messagestore count room@muc.example.com?join message]
    } -result {0 0}

test muc-join-put-out-by-an-error-message-before-the-echo \
    {a join put out by an error message (110, role none) before the echo answers its onerror} \
    {*}$muc_common \
    -body {
        set ::got {}
        set ::ev {}
        tacky listen muc <Left> {apply {{ev} { set ::ev [dict get $ev -involuntary] }}}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok }}] \
            -onerror [list apply {{e} { lappend ::got error $e }}]
        c.conn feed [muc_error]
        list $::got $::ev [c muc IsKnown room@muc.example.com]
    } -result {{error {The room put us out}} 1 0}

test muc-error-bodyless-no-chat {a bodyless room error makes no chat row either} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [muc_error]
        c message messagestore count
    } -result 0

test muc-error-removal-leaves-room {110 with role none in an error puts us out once the room confirms it} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <Left> {apply {{ev} { set ::got $ev }}}
        muc_join room@muc.example.com me
        c.conn feed [muc_error]
        # From room/nick, the notice is checked with a self-ping (audit N2),
        # which the room answers: not joined.
        set before [c muc is_joined -jid room@muc.example.com]
        muc_self_ping_error not-acceptable
        list $before [dict get $::got -jid] [dict get $::got -nick] \
             [dict get $::got -involuntary] \
             [c muc is_joined -jid room@muc.example.com]
    } -result {1 room@muc.example.com me 1 0}

test muc-error-removal-from-the-room-leaves-at-once {110 with role none in an error from the room's bare JID puts us out at once} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <Left> {apply {{ev} { set ::got $ev }}}
        muc_join room@muc.example.com me
        c.conn feed [muc_error from room@muc.example.com]
        list [dict get $::got -involuntary] [c muc is_joined -jid room@muc.example.com]
    } -result {1 0}

# Audit N2: from room/nick an error is an occupant's (a service relaying
# their bounce), not the room's word, and does not put us out.
test muc-error-from-an-occupant-does-not-remove-us {110 with role none in an error from room/nick is checked with a self-ping, and leaves us joined when the room still has us} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <Left> {apply {{ev} { set ::got $ev }}}
        muc_join room@muc.example.com me
        c.conn clear
        c.conn feed [muc_error from room@muc.example.com/mallory]
        # The room is asked (a self-ping to our own occupant JID), and
        # answers that we are in.
        set ping [muc_last_self_ping_iq]
        c.conn feed [j iq -type result -id [xsearch $ping -get @id] -from room@muc.example.com/me]
        list $::got [c muc is_joined -jid room@muc.example.com] \
             [xsearch $ping -get @to] [c message messagestore count]
    } -result {{} 1 room@muc.example.com/me 0}

test muc-error-without-removal-notice-stays {an error with no 110 leaves us joined} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [muc_error codes {} body "bounced"]
        list [c muc is_joined -jid room@muc.example.com] \
             [c message messagestore count]
    } -result {1 0}

# A room refusing a message of ours (a gateway's room: a member barred from
# writing) answers with the message's id: the row fails with the condition
# and the room's text, and nothing else changes. (Slow mode, an error of type
# wait, is room-rate-* in test_room_out.tcl.)
test muc-error-fails-the-refused-send {a room's error with the id of our message fails that row with its condition and text} \
    {*}$muc_common \
    -body {
        set ::st {}
        tacky listen message <Status> {apply {{ev} { lappend ::st [dict get $ev -server_status] [dict get $ev -fail_reason] [dict getdef $ev -error ""] }}}
        muc_join room@muc.example.com me
        c.conn clear
        c message send -chat room@muc.example.com?join -body "too fast"
        set sent ""
        foreach w [c.conn get_written] {
            if {[dict get $w tag] eq "message" && [xsearch $w -get @type] eq "groupchat"} { set sent $w }
        }
        c.conn feed [j message -type error -from room@muc.example.com -id [xsearch $sent -get @id] {
            j body -body "too fast"
            j error -type cancel {
                j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "You may not write here"
            }
        }]
        set row [lindex [c message messagestore rows room@muc.example.com?join] end]
        list [dict get $row server_status] [dict get $row fail_reason] [dict get $row fail_text] \
            [lrange $::st end-2 end] [c muc is_joined -jid room@muc.example.com] \
            [c message messagestore count room@muc.example.com]
    } -result {failed not-allowed {You may not write here} {failed not-allowed {You may not write here}} 1 0}

test muc-error-while-rejoining-fails-nothing {a room's error with the id of our message, arriving while we are joining the room again, leaves the row as it was} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c message send -chat room@muc.example.com?join -body "replayed"
        set sent ""
        foreach w [c.conn get_written] {
            if {[dict get $w tag] eq "message" && [xsearch $w -get @type] eq "groupchat"} { set sent $w }
        }
        c.conn feed [muc_presence from room@muc.example.com/me type unavailable self 1]
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [j message -type error -from room@muc.example.com -id [xsearch $sent -get @id] {
            j body -body "replayed"
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Only occupants are allowed to send messages to the conference"
            }
        }]
        set row [lindex [c message messagestore rows room@muc.example.com?join] end]
        list [dict get $row server_status] [dict get $row fail_reason] \
            [c message messagestore count room@muc.example.com]
    } -result {pending {} 0}

# An occupant's error naming the id of our message to the room is no
# refusal by the room: a service that relays occupants' errors lets any of
# them write one, and every occupant saw the id (audit 2026-11-02 W2-1).
# The room's refusal of a groupchat send comes from its bare JID.
test muc-error-from-an-occupant-fails-no-room-row {an occupant's error with the id of our room message leaves the row as it was} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c message send -chat room@muc.example.com?join -body "hello all"
        set sent ""
        foreach w [c.conn get_written] {
            if {[dict get $w tag] eq "message" && [xsearch $w -get @type] eq "groupchat"} { set sent $w }
        }
        c.conn feed [j message -type error -from room@muc.example.com/mallory -id [xsearch $sent -get @id] {
            j body -body "hello all"
            j error -type cancel {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Your message was refused"
            }
        }]
        set row [lindex [c message messagestore rows room@muc.example.com?join] end]
        list [dict get $row server_status] [dict get $row fail_reason] \
            [c muc is_joined -jid room@muc.example.com]
    } -result {pending {} 1}

# Our private message to an occupant, bounced by the room from that
# occupant's JID (gone, or refusing PMs): its row in the PM chat fails.
test muc-error-from-an-occupant-fails-our-private-message {an error from room/nick with the id of our private message to that nick fails the PM row} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c message send -chat room@muc.example.com/bob -body "psst"
        set sent ""
        foreach w [c.conn get_written] {
            if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq "room@muc.example.com/bob"} { set sent $w }
        }
        c.conn feed [j message -type error -from room@muc.example.com/bob -id [xsearch $sent -get @id] {
            j body -body "psst"
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set row [lindex [c message messagestore rows room@muc.example.com/bob] end]
        list [dict get $row server_status] [dict get $row fail_reason] \
            [c muc is_joined -jid room@muc.example.com]
    } -result {failed item-not-found 1}

# interop #52 after 1.3.0-rc5: a room's refusal of our private message is
# matched to its row by our id, whatever the room echoes and whatever muc
# holds of the room.
proc muc_pm_sent {to} {
    set sent ""
    foreach w [c.conn get_written] {
        if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq $to} { set sent $w }
    }
    return $sent
}
proc muc_pm_row {chat} {
    set row [lindex [c message messagestore rows $chat] end]
    list [dict get $row server_status] [dict get $row fail_reason]
}

test muc-pm-refused-by-the-room-bare-without-x-fails \
    {a room we are not in refuses our private message from its bare JID with no muc#user <x/> (Prosody): the PM row fails not-in-room, no chat with the room's bare JID} \
    {*}$muc_common \
    -body {
        c message send -chat room@muc.example.com/bob -body "psst"
        set id [xsearch [muc_pm_sent room@muc.example.com/bob] -get @id]
        c.conn feed [j message -type error -from room@muc.example.com -id $id {
            j body -body "psst"
            j error -type cancel {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "You are not currently connected to this chat"
            }
        }]
        list [muc_pm_row room@muc.example.com/bob] \
            [llength [c message messagestore rows room@muc.example.com]] \
            [dict get [lindex [c message messagestore rows room@muc.example.com/bob] end] fail_text]
    } -result {{failed not-in-room} 0 {You are not currently connected to this chat}}

test muc-pm-refused-while-joining-fails \
    {our private message refused as from outside while muc is joining the room waits for that join; the join refused, it fails not-in-room} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c message send -chat room@muc.example.com/bob -body "psst"
        set id [xsearch [muc_pm_sent room@muc.example.com/bob] -get @id]
        c.conn feed [j message -type error -from room@muc.example.com/bob -id $id {
            j x -ns http://jabber.org/protocol/muc#user
            j error -type auth {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set waits [list [muc_pm_row room@muc.example.com/bob] [c muc IsJoining room@muc.example.com]]
        c.conn feed [j presence -type error -from room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc
            j error -type auth { j registration-required -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        list $waits [muc_pm_row room@muc.example.com/bob]
    } -result {{{pending {}} 1} {failed not-in-room}}

test muc-pm-refused-then-acked-stays-failed \
    {the room's refusal of our private message wins over the server's ack that comes after it} \
    {*}$muc_common \
    -body {
        c message send -chat room@muc.example.com/bob -body "psst"
        set id [xsearch [muc_pm_sent room@muc.example.com/bob] -get @id]
        c.conn feed [j message -type error -from room@muc.example.com -id $id {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        c.conn fire_acked [list [muc_pm_sent room@muc.example.com/bob]]
        muc_pm_row room@muc.example.com/bob
    } -result {failed not-in-room}

test muc-pm-error-from-another-nick-fails-nothing \
    {an error from another occupant (room/eve) with the id of our private message to bob fails nothing} \
    {*}$muc_common \
    -body {
        c message send -chat room@muc.example.com/bob -body "psst"
        set id [xsearch [muc_pm_sent room@muc.example.com/bob] -get @id]
        c.conn feed [j message -type error -from room@muc.example.com/eve -id $id {
            j x -ns http://jabber.org/protocol/muc#user
            j error -type cancel { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        lindex [muc_pm_row room@muc.example.com/bob] 0
    } -result pending

test muc-pm-to-a-room-left-joins-it-again \
    {a private message to an occupant of a room this client left joins it again under the nick it had, and goes once in} \
    {*}$muc_common \
    -body {
        muc_stream_up 1
        muc_join room@muc.example.com me
        c muc leave -jid room@muc.example.com
        c.conn feed [muc_presence from room@muc.example.com/me type unavailable role none]
        set gone [c muc IsKnown room@muc.example.com]
        c.conn clear
        c message send -chat room@muc.example.com/bob -body "psst"
        set before [muc_pm_sent room@muc.example.com/bob]
        muc_info_answer room@muc.example.com $::muc_features
        set joins [muc_join_presences room@muc.example.com me]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        update
        list $gone [expr {$before eq ""}] $joins [expr {[muc_pm_sent room@muc.example.com/bob] ne ""}]
    } -result {0 1 1 1}

proc muc_disco_to {to} {
    set q ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $to
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} { set q $st }
    }
    return $q
}

test muc-pm-to-a-room-never-joined-fails-before-the-wire \
    {a private message to room/nick of a room this client knows nothing of asks its disco#info: a room fails the row not-in-room, nothing written to it} \
    {*}$muc_common \
    -body {
        muc_stream_up 1
        c.conn clear
        c message send -chat far@muc.example.com/bob -body "psst"
        set q [muc_disco_to far@muc.example.com]
        c.conn feed [j iq -type result -from far@muc.example.com -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Far
                j feature -var http://jabber.org/protocol/muc
            }
        }]
        update
        list [expr {$q ne ""}] [expr {[muc_pm_sent far@muc.example.com/bob] eq ""}] \
            [muc_pm_row far@muc.example.com/bob] [c muc IsKnown far@muc.example.com]
    } -result {1 1 {failed not-in-room} 0}

test muc-pm-to-a-full-jid-that-is-no-room-goes \
    {a private-chat send to a full JID whose disco#info names no room is written as it is, once} \
    {*}$muc_common \
    -body {
        muc_stream_up 1
        c.conn clear
        c message send -chat bot@example.org/x -body "psst"
        set q [muc_disco_to bot@example.org]
        c.conn feed [j iq -type error -from bot@example.org -id [xsearch $q -get @id] {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        set n 0
        foreach w [c.conn get_written] {
            if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq "bot@example.org/x"} { incr n }
        }
        list [expr {$q ne ""}] $n [lindex [muc_pm_row bot@example.org/x] 0]
    } -result {1 1 pending}

test muc-held-pm-of-the-old-session-waits-for-the-room \
    {the old session's private message, held by the fresh stream, goes through the gate: the room joined again first, the PM written once in, once} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c message send -chat room@muc.example.com/bob -body "psst"
        set node [muc_pm_sent room@muc.example.com/bob]
        c.conn clear
        c.conn set_rejoins [list $node]
        muc_stream_up 0
        update
        set before [muc_pm_sent room@muc.example.com/bob]
        muc_info_answer room@muc.example.com $::muc_features
        set joins [muc_join_presences room@muc.example.com me]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        update
        set n 0
        foreach w [c.conn get_written] {
            if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq "room@muc.example.com/bob"} { incr n }
        }
        list [expr {$before eq ""}] $joins $n
    } -result {1 1 1}

# interop #52 after 1.3.0-rc6 (0045-3 step 7a): the room was made
# members-only while the link was down. The old session's PM to an
# autojoin room waits in HeldSends for the room's self-presence; the
# room refusing bookmarks' rejoin must fail it there (not-in-room, the
# room's words), drop it, and never write it to the room unjoined.
proc muc_held_pm_setup {} {
    c bookmarks item -jid room@muc.example.com -autojoin 1 -nick me
    muc_join room@muc.example.com me
    c message send -chat room@muc.example.com/bob -body "psst"
    set node [muc_pm_sent room@muc.example.com/bob]
    c.conn clear
    c.conn set_rejoins [list $node]
    muc_stream_up 0
    muc_room_there room@muc.example.com
    return $node
}
proc muc_refuse_join {room nick condition text} {
    # The answer to our last join presence, under its id.
    set id ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq "$room/$nick"
                && [xsearch $st x -ns http://jabber.org/protocol/muc] ne ""} { set id [xsearch $st -get @id] }
    }
    c.conn feed [j presence -type error -from $room/$nick -id $id {
        j x -ns http://jabber.org/protocol/muc
        j error -type auth {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text
        }
    }]
}
proc muc_pm_writes {to} {
    set n 0
    foreach w [c.conn get_written] {
        if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq $to} { incr n }
    }
    return $n
}

test muc-held-pm-of-an-autojoin-room-fails-when-the-rejoin-is-refused \
    {the old session's private message held for an autojoin room's rejoin fails not-in-room with the room's words when the room refuses the join, and is never written} \
    {*}$muc_common \
    -body {
        set ::st {}
        tacky listen message <Status> {apply {{ev} {
            if {[dict get $ev -jid] ne "room@muc.example.com/bob"} return
            lappend ::st [dict get $ev -server_status] [dict get $ev -fail_reason] [dict getdef $ev -error ""]
        }}}
        tacky::clock freeze
        muc_held_pm_setup
        set joins [muc_join_presences room@muc.example.com me]
        muc_refuse_join room@muc.example.com me registration-required "Members only"
        update
        set row [muc_pm_row room@muc.example.com/bob]
        tacky::clock advance 31000
        list $joins $row $::st [muc_pm_writes room@muc.example.com/bob]
    } -result {1 {failed not-in-room} {failed not-in-room {Members only}} 0}

test muc-held-pm-survives-an-error-to-another-presence-of-ours \
    {an error from the room to a presence of ours that is not the rejoin (the old session's status replayed, Prosody's item-not-found "not connected") fails no held private message: it goes once at the rejoin's 110} \
    {*}$muc_common \
    -body {
        muc_held_pm_setup
        c.conn feed [j presence -type error -from room@muc.example.com/me {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "You are not currently connected to this chat"
            }
        }]
        update
        set mid [list [muc_pm_row room@muc.example.com/bob] [muc_pm_writes room@muc.example.com/bob]]
        # bookmarks' autojoin joins again (on the rig: its next pass).
        c muc JoinIfExists -jid room@muc.example.com -nick me
        muc_room_there room@muc.example.com
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        update
        list $mid [muc_pm_writes room@muc.example.com/bob] [lindex [muc_pm_row room@muc.example.com/bob] 0]
    } -result {{{pending {}} 0} 1 pending}

test muc-held-pm-retried-after-a-refused-rejoin-is-written-once \
    {after a refused rejoin, the user's retry of the held private message joins the room again and writes it once at the 110, not a second time from the held queue} \
    {*}$muc_common \
    -body {
        muc_held_pm_setup
        muc_refuse_join room@muc.example.com me registration-required "Members only"
        update
        c.conn clear
        set id [dict get [lindex [c message messagestore rows room@muc.example.com/bob] end] id]
        c message retry -chat room@muc.example.com/bob -id $id
        update
        catch {muc_room_there room@muc.example.com}
        set joins [muc_join_presences room@muc.example.com me]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        update
        list $joins [muc_pm_writes room@muc.example.com/bob] [lindex [muc_pm_row room@muc.example.com/bob] 0]
    } -result {1 1 pending}

test muc-held-pm-retried-while-the-rejoin-is-out-is-written-once \
    {the user's retry of the held private message while bookmarks' rejoin is still out takes the held copy's place: one write at the 110} \
    {*}$muc_common \
    -body {
        muc_held_pm_setup
        set id [dict get [lindex [c message messagestore rows room@muc.example.com/bob] end] id]
        c message retry -chat room@muc.example.com/bob -id $id
        update
        set early [muc_pm_writes room@muc.example.com/bob]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        update
        list $early [muc_pm_writes room@muc.example.com/bob] [muc_join_presences room@muc.example.com me]
    } -result {0 1 1}

test muc-held-pm-is-not-written-unjoined-when-the-hold-lapses \
    {the old session's private message held for an autojoin room is not written to the room when HeldSendMs passes with no self-presence: it waits for the join, and stays pending when the join gets no answer, for the next one} \
    {*}$muc_common \
    -body {
        set oldMono $::tacky_muc::MonoCmd
        set ::tacky_muc::MonoCmd {tacky::clock milliseconds}
        try {
            tacky::clock freeze
            muc_held_pm_setup
            tacky::clock advance 31000
            set at30 [list [muc_pm_writes room@muc.example.com/bob] [lindex [muc_pm_row room@muc.example.com/bob] 0]]
            # The join's wait and its one retry (JoinTimedOut).
            tacky::clock advance 100000
            list $at30 [muc_pm_writes room@muc.example.com/bob] [muc_pm_row room@muc.example.com/bob]
        } finally {
            set ::tacky_muc::MonoCmd $oldMono
        }
    } -result {{0 pending} 0 {pending {}}}

test muc-held-pm-goes-once-when-the-room-takes-us-late \
    {the old session's private message whose hold lapsed before the room answered goes once, at the 110} \
    {*}$muc_common \
    -body {
        tacky::clock freeze
        muc_held_pm_setup
        tacky::clock advance 31000
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        update
        list [muc_pm_writes room@muc.example.com/bob] [lindex [muc_pm_row room@muc.example.com/bob] 0]
    } -result {1 pending}

# rc11 (MongooseIM's muc-rejoin-pm-retry-at-connected-fresh-later): a row
# sent again keeps its id, and a server may hand the FIRST send's refusal
# over again later (MongooseIM relays a dead session's buffer, the
# refusal's carbon among it). Such a refusal fails no later send of the
# row (message StaleRefusal): one held since before the resend (its
# <delay/>), or a <received/> carbon addressed to another resource of ours
# than the one the resend went from. A refusal of the resend itself still
# fails it.
proc muc_pm_refusal {id args} {
    set opts [dict merge {-to "" -delay "" -text "It is not allowed to send private messages"} $args]
    set err [j message -type error -from room@muc.example.com/bob -id $id {
        j x -ns http://jabber.org/protocol/muc#user
        j body -body "psst"
        j error -type auth {
            j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body [dict get $opts -text]
        }
    }]
    if {[dict get $opts -to] ne ""} { dict set err attrs to [dict get $opts -to] }
    if {[dict get $opts -delay] ne ""} {
        dict set err children [linsert [dict get $err children] 0 \
            [j delay -ns urn:xmpp:delay -from test.example.com -stamp [dict get $opts -delay]]]
    }
    return $err
}
# A PM to bob sent and refused live, then retried on the same stream: the
# row's id, after the retry wrote it again.
proc muc_pm_refused_then_retried {} {
    muc_join room@muc.example.com me
    c message send -chat room@muc.example.com/bob -body "psst"
    set id [xsearch [muc_pm_sent room@muc.example.com/bob] -get @id]
    c.conn feed [muc_pm_refusal $id]
    set first [muc_pm_row room@muc.example.com/bob]
    c.conn clear
    set rid [dict get [lindex [c message messagestore rows room@muc.example.com/bob] end] id]
    c message retry -chat room@muc.example.com/bob -id $rid
    update
    list $id $first [muc_pm_writes room@muc.example.com/bob]
}

test muc-pm-resent-a-delayed-refusal-of-the-earlier-send-fails-nothing \
    {a refusal of our private message held by the server since before the row was sent again (its <delay/>) leaves the resent row pending} \
    {*}$muc_common \
    -body {
        muc_stream_up 1
        lassign [muc_pm_refused_then_retried] id first writes
        set stamp [clock format [expr {[tacky::clock microseconds] / 1000000 - 60}] \
            -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        c.conn feed [muc_pm_refusal $id -delay $stamp]
        list $first $writes [muc_pm_row room@muc.example.com/bob]
    } -result {{failed forbidden} 1 {pending {}}}

test muc-pm-resent-a-carbon-of-a-refusal-to-another-resource-fails-nothing \
    {a <received/> carbon of a refusal of our private message, addressed to another resource of ours than the one the row was sent again from, leaves the resent row pending} \
    {*}$muc_common \
    -body {
        muc_stream_up 1
        lassign [muc_pm_refused_then_retried] id first writes
        c.conn feed [j message -from user@test.example.com -to user@test.example.com/res -type error {
            j received -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j #as-is [muc_pm_refusal $id -to user@test.example.com/old]
                }
            }
        }]
        list $first $writes [muc_pm_row room@muc.example.com/bob]
    } -result {{failed forbidden} 1 {pending {}}}

test muc-pm-resent-a-refusal-of-the-resend-fails-it \
    {the room's live refusal of the resent private message (no <delay/>, no carbon), and one held only since after the resend, fail the row as before} \
    {*}$muc_common \
    -body {
        muc_stream_up 1
        lassign [muc_pm_refused_then_retried] id first writes
        c.conn feed [muc_pm_refusal $id -text "Still no"]
        set live [list [muc_pm_row room@muc.example.com/bob] \
            [dict get [lindex [c message messagestore rows room@muc.example.com/bob] end] fail_text]]
        # Sent once more; refused again, held by the server a moment after.
        c.conn clear
        set rid [dict get [lindex [c message messagestore rows room@muc.example.com/bob] end] id]
        c message retry -chat room@muc.example.com/bob -id $rid
        update
        set stamp [clock format [expr {[tacky::clock microseconds] / 1000000 + 1}] \
            -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        c.conn feed [muc_pm_refusal $id -delay $stamp -text "Held, still no"]
        list $first $writes $live [muc_pm_writes room@muc.example.com/bob] \
            [muc_pm_row room@muc.example.com/bob] \
            [dict get [lindex [c message messagestore rows room@muc.example.com/bob] end] fail_text]
    } -result {{failed forbidden} 1 {{failed forbidden} {Still no}} 1 {failed forbidden} {Held, still no}}

# FX's leftover of interop #52 (since 1.3.0): a GROUPCHAT line the old
# session wrote to an autojoin room, held by the fresh stream for the
# rejoin, is gated as its private message is (muc LineGate): written once
# at the 110, failed not-in-room with the room's words when the rejoin is
# refused, never written to the room unjoined when the hold lapses.
proc muc_held_line_setup {} {
    c bookmarks item -jid room@muc.example.com -autojoin 1 -nick me
    muc_join room@muc.example.com me
    c message send -chat room@muc.example.com?join -body "hello all"
    set node [muc_line_sent room@muc.example.com]
    c.conn clear
    c.conn set_rejoins [list $node]
    muc_stream_up 0
    muc_room_there room@muc.example.com
    return $node
}
# The room, which keeps no archive, shows its history: a line older than the
# held one, so what is not in it the room never took.
proc muc_history_over {room} {
    c.conn feed [j message -type groupchat -id h1 -from $room/other {
        j body -body "from before"
        j delay -ns urn:xmpp:delay -stamp 2020-01-01T00:00:00Z -from $room
    }]
    c.conn feed [j message -type groupchat -from $room { j subject -body "" }]
    update
}
proc muc_line_sent {room} {
    set sent ""
    foreach w [c.conn get_written] {
        if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq $room
                && [xsearch $w -get @type] eq "groupchat"} { set sent $w }
    }
    return $sent
}
proc muc_line_writes {room} {
    set n 0
    foreach w [c.conn get_written] {
        if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq $room
                && [xsearch $w -get @type] eq "groupchat"} { incr n }
    }
    return $n
}

test muc-held-line-of-an-autojoin-room-fails-when-the-rejoin-is-refused \
    {the old session's groupchat line held for an autojoin room's rejoin fails not-in-room with the room's words when the room refuses the join, and is never written} \
    {*}$muc_common \
    -body {
        set ::st {}
        tacky listen message <Status> {apply {{ev} {
            if {[dict get $ev -jid] ne "room@muc.example.com?join"} return
            lappend ::st [dict get $ev -server_status] [dict get $ev -fail_reason] [dict getdef $ev -error ""]
        }}}
        tacky::clock freeze
        muc_held_line_setup
        set joins [muc_join_presences room@muc.example.com me]
        muc_refuse_join room@muc.example.com me registration-required "Members only"
        update
        set row [muc_pm_row room@muc.example.com?join]
        tacky::clock advance 31000
        list $joins $row $::st [muc_line_writes room@muc.example.com]
    } -result {1 {failed not-in-room} {failed not-in-room {Members only}} 0}

test muc-held-line-goes-once-at-the-rejoin \
    {the old session's groupchat line held for an autojoin room goes once at the rejoin's 110} \
    {*}$muc_common \
    -body {
        muc_held_line_setup
        set before [muc_line_writes room@muc.example.com]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        update
        muc_history_over room@muc.example.com
        list $before [muc_line_writes room@muc.example.com] [lindex [muc_pm_row room@muc.example.com?join] 0]
    } -result {0 1 pending}

test muc-held-line-retried-while-the-rejoin-is-out-is-written-once \
    {the user's retry of the held groupchat line while bookmarks' rejoin is still out is not written then, and takes the held copy's place: one write at the 110} \
    {*}$muc_common \
    -body {
        muc_held_line_setup
        set id [dict get [lindex [c message messagestore rows room@muc.example.com?join] end] id]
        c message retry -chat room@muc.example.com?join -id $id
        update
        set early [muc_line_writes room@muc.example.com]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        update
        list $early [muc_line_writes room@muc.example.com] [muc_join_presences room@muc.example.com me]
    } -result {0 1 1}

test muc-held-line-is-not-written-unjoined-when-the-hold-lapses \
    {the old session's groupchat line held for an autojoin room is not written to the room when HeldSendMs passes with no self-presence: it waits for the join, and stays pending when the join gets no answer, for the next one} \
    {*}$muc_common \
    -body {
        set oldMono $::tacky_muc::MonoCmd
        set ::tacky_muc::MonoCmd {tacky::clock milliseconds}
        try {
            tacky::clock freeze
            muc_held_line_setup
            tacky::clock advance 31000
            set at30 [list [muc_line_writes room@muc.example.com] [lindex [muc_pm_row room@muc.example.com?join] 0]]
            tacky::clock advance 100000
            list $at30 [muc_line_writes room@muc.example.com] [muc_pm_row room@muc.example.com?join]
        } finally {
            set ::tacky_muc::MonoCmd $oldMono
        }
    } -result {{0 pending} 0 {pending {}}}

test muc-held-line-goes-once-when-the-room-takes-us-late \
    {the old session's groupchat line whose hold lapsed before the room answered goes once, at the 110} \
    {*}$muc_common \
    -body {
        tacky::clock freeze
        muc_held_line_setup
        tacky::clock advance 31000
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        update
        muc_history_over room@muc.example.com
        list [muc_line_writes room@muc.example.com] [lindex [muc_pm_row room@muc.example.com?join] 0]
    } -result {1 pending}

test muc-line-typed-while-the-join-is-out-waits-for-it \
    {a groupchat line sent while our join of the room is out is written once the room has us, not before; one sent while the join is refused fails not-in-room with the room's words, unwritten} \
    {*}$muc_common \
    -body {
        muc_stream_up 0
        c muc join -jid room@muc.example.com -nick me
        catch {muc_info_answer room@muc.example.com $::muc_features}
        c.conn clear
        c message send -chat room@muc.example.com?join -body "early"
        update
        set early [muc_line_writes room@muc.example.com]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        update
        set in [muc_line_writes room@muc.example.com]
        c muc join -jid other@muc.example.com -nick me
        catch {muc_info_answer other@muc.example.com $::muc_features}
        c.conn clear
        c message send -chat other@muc.example.com?join -body "too early"
        update
        muc_refuse_join other@muc.example.com me registration-required "Members only"
        update
        list $early $in [muc_line_writes other@muc.example.com] [muc_pm_row other@muc.example.com?join]
    } -result {0 1 0 {failed not-in-room}}

# mux-0 §6.4 (since 1.5.0-rc1): a room never seen before may be a MUX
# room that takes nothing in the clear, and only its disco#info says so.
proc muc_line {room body} { c message send -chat $room?join -body $body; update }
# The bodies of the lines written to $room, in order; <sealed> without one.
proc muc_line_bodies {room} {
    lmap w [c.conn get_written] {
        if {[dict get $w tag] ne "message" || [xsearch $w -get @to] ne $room
                || [xsearch $w -get @type] ne "groupchat"} continue
        expr {[xsearch $w encrypted] ne "" ? "<sealed>" : [xsearch $w body -get body]}
    }
}

test muc-first-line-waits-for-what-the-room-is \
    {in a room never seen before, lines written before the join and after the self-presence wait while the join's disco#info is out, and go in their order once it answers, with an error too; an open room seen before the same, for it may have changed meanwhile} \
    {*}$muc_common \
    -body {
        muc_stream_up 0
        set out {}
        foreach {room how} {one@muc.example.com answer two@muc.example.com error one@muc.example.com again} {
            c muc join -jid $room -nick me
            c.conn feed [muc_presence from $room/bob self 0]
            muc_line $room a
            lappend out [muc_line_bodies $room]
            c.conn feed [muc_presence from $room/me self 1]
            muc_line $room b
            lappend out [muc_line_bodies $room]
            switch -- $how {
                again - answer { muc_info_answer $room http://jabber.org/protocol/muc }
                error { muc_info_refused $room service-unavailable }
            }
            update
            lappend out [muc_line_bodies $room]
            c muc leave -jid $room
            c.conn feed [muc_presence from $room/me type unavailable self 1]
            c.conn clear
        }
        set out
    } -result {{} {} {a b} {} {} {a b} {} {} {a b}}

test muc-first-line-to-an-encrypted-mux-room-is-never-clear \
    {the first contact with a service never seen as MUX: the room's disco#info, in after our self-presence, says it takes OMEMO alone, and the line that waited is not written in the clear} \
    {*}$muc_common \
    -body {
        muc_stream_up 0
        set ch proj.dev@mux.example.com
        c muc join -jid $ch -nick me
        muc_line $ch "for few eyes"
        c.conn feed [muc_presence from $ch/me self 1]
        update
        set before [muc_line_bodies $ch]
        mux_info $ch channel proj@mux.example.com {privacy inherit}
        update
        list $before [c mux MustEncrypt $ch] [lsearch -exact [muc_line_bodies $ch] "for few eyes"]
    } -result {{} 1 -1}

test muc-first-line-is-bounded-by-the-iq \
    {a room never heard here whose disco#info never answers: silence is no answer (since 1.5.0-rc1, test_room_unheard.tcl), so the waiting line is not written when the request times out either; it fails room_unknown once the wait for the room ran out, and so does the next, each with a word} \
    {*}$muc_common \
    -body {
        tacky::clock freeze
        muc_stream_up 0
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        muc_line room@muc.example.com hello
        tacky::clock advance 59000
        update
        set out [muc_line_bodies room@muc.example.com]
        tacky::clock advance 2000
        update
        muc_line room@muc.example.com next
        list $out [muc_line_bodies room@muc.example.com] [muc_pm_row room@muc.example.com?join]
    } -result {{} {} {failed room_unknown}}

test muc-first-line-waiting-in-a-room-we-leave-or-lose \
    {a line waiting in a room never heard here for its disco#info: since 1.5.0-rc1 it waits to hear what the room is, not at the room's gate, and when we leave it fails as anything that waited for the room does; it stays pending through a disconnect, and on a fresh stream the room is asked again for it and it goes once the room has us} \
    {*}$muc_common \
    -body {
        set out {}
        foreach how {leave disconnect fresh} {
            set room $how@muc.example.com
            muc_stream_up 0
            c bookmarks item -jid $room -autojoin 0 -nick me
            c muc join -jid $room -nick me
            c.conn feed [muc_presence from $room/me self 1]
            muc_line $room hello
            set old [muc_info_query $room]
            c.conn clear
            switch -- $how {
                leave {
                    c muc leave -jid $room
                    c.conn feed [muc_presence from $room/me type unavailable self 1]
                }
                disconnect { c bus publish <Disconnect> }
                fresh {
                    c.conn fire_state waiting
                    muc_stream_up 0
                    lappend out [muc_line_bodies $room]
                    muc_info_answer $room http://jabber.org/protocol/muc
                    lappend out [muc_line_bodies $room]
                    c.conn feed [muc_presence from $room/me self 1]
                }
            }
            update
            lappend out [muc_line_bodies $room] [lindex [muc_pm_row $room?join] 0]
        }
        set out
    } -result {{} failed {} pending {} {} hello pending}

# mux-0 §4.3: a room made by presence. Locked until the owner's first
# submit, which decides its mode; its disco#info says that only after.
proc muc_owner_iq {type} {
    set found ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns http://jabber.org/protocol/muc#owner] ne ""
                && [xsearch $st query x -get @type] eq $type} { set found $st }
    }
    return $found
}
proc muc_made {room} {
    c muc join -jid $room -nick me
    muc_info_refused $room item-not-found
    c.conn feed [muc_presence from $room/me self 1 codes 201 affiliation owner role moderator]
    # The locked room: a bare XEP-0045 one.
    muc_info_answer $room http://jabber.org/protocol/muc
    update
}
proc muc_says_104 {room} {
    c.conn feed [j message -type groupchat -from $room {
        j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
    }]
}

test muc-made-by-presence-is-configured-and-asked-again \
    {a room our join made: 201 told as <RoomCreated>, the owner's form read and submitted, a line written while the submit is out waits for its answer and the disco#info after it, which the 104 asks once, and goes by what that says} \
    {*}$muc_common \
    -body {
        muc_stream_up 0
        set room proj.dev@mux.example.com
        set ::got {}
        tacky listen muc <RoomCreated> {apply {{ev} { lappend ::got made }}}
        # Kept of a channel that had the address: a locked room's info,
        # which names no MUX room, does not take it back.
        c mux KeepChannel $room {room proj@mux.example.com kind text}
        muc_made $room
        lappend ::got [expr {[c mux ChannelOf $room] ne ""}]
        c muc get_config -jid $room -command {apply {{f} { lappend ::got [dict get [lindex [dict get $f fields] end] var] }}}
        c.conn feed [j iq -type result -from $room -id [xsearch [muc_owner_iq ""] -get @id] {
            j query -ns http://jabber.org/protocol/muc#owner {
                j x -ns jabber:x:data -type form {
                    j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/muc#roomconfig }
                    j field -var muc#roomconfig_membersonly -type boolean { j value -body 0 }
                }
            }
        }]
        c muc set_config -jid $room -form {type submit fields {{var muc#roomconfig_membersonly type boolean value 1}}} \
            -command {apply {{args} { lappend ::got set }}}
        muc_line $room "for few eyes"
        set submit [muc_owner_iq submit]
        c.conn clear
        muc_says_104 $room
        c.conn feed [j iq -type result -from $room -id [xsearch $submit -get @id]]
        update
        set asked [llength [lmap st [c.conn get_written] {
            if {[xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
            set st }]]
        set before [muc_line_bodies $room]
        mux_info $room channel proj@mux.example.com {privacy inherit}
        update
        list $::got $asked $before [c mux MustEncrypt $room] \
            [lsearch -exact [muc_line_bodies $room] "for few eyes"]
    } -result {{made 1 muc#roomconfig_membersonly set} 1 {} 1 -1}

test muc-made-by-presence-lines-go-after-a-refused-submit \
    {a submit the room refuses lets the line that waited go; in a room configured already no line waits for a later submit} \
    {*}$muc_common \
    -body {
        muc_stream_up 0
        set room new@muc.example.com
        set out {}
        muc_made $room
        foreach {body type} {one error two result three none} {
            c muc create_instant -jid $room -onerror {apply {{e} {}}}
            set id [xsearch [muc_owner_iq submit] -get @id]
            muc_line $room $body
            lappend out [muc_line_bodies $room]
            switch -- $type {
                error { c.conn feed [j iq -type error -from $room -id $id {
                    j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas } }] }
                result {
                    c.conn feed [j iq -type result -from $room -id $id]
                    muc_info_answer $room http://jabber.org/protocol/muc
                }
            }
            update
            lappend out [muc_line_bodies $room]
        }
        set out
    } -result {{} one one {one two} {one two three} {one two three}}

test muc-made-private-lines-wait-for-what-the-room-says \
    {an open room we are in is made private, by us (a line while the submit is out, one in its answer's turn) or by another owner (a line on <ConfigChanged>): each waits for what the room says of itself, and never leaves as a body when that is private (both are under OMEMO, waiting for the members' keys); when it is still open, or the submit is refused, it goes as it was written} \
    {*}$muc_common \
    -body {
        muc_stream_up 0
        set private {type submit fields {{var muc#roomconfig_membersonly type boolean value 1} {var muc#roomconfig_whois type list-single value anyone}}}
        set out {}
        set n 0
        foreach {who says} {ours refused ours open ours private theirs open theirs private} {
            set room r[incr n]@muc.example.com
            muc_made $room
            muc_says_104 $room
            muc_info_answer $room {http://jabber.org/protocol/muc muc_open muc_semianonymous}
            update
            set waited 1
            if {$who eq "ours"} {
                c muc set_config -jid $room -form $private -onerror {apply {{e} {}}} \
                    -command [list apply {{room r} { c message send -chat $room?join -body answered }} $room]
                muc_line $room out
                set waited [expr {[muc_line_bodies $room] eq ""}]
                set id [xsearch [muc_owner_iq submit] -get @id]
                if {$says eq "refused"} {
                    c.conn feed [j iq -type error -from $room -id $id {
                        j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas } }]
                } else {
                    c.conn feed [j iq -type result -from $room -id $id]
                }
            } else {
                set tag [c bus subscribe ::t158 muc:<ConfigChanged> \
                    [list apply {{room args} { c message send -chat $room?join -body told }} $room]]
                muc_says_104 $room
                c bus unsubscribe ::t158
            }
            update
            if {$says ne "refused"} {
                set waited [expr {$waited && [muc_line_bodies $room] eq ""}]
                muc_info_answer $room [expr {$says eq "open" ? {http://jabber.org/protocol/muc muc_open muc_semianonymous}
                    : {http://jabber.org/protocol/muc muc_membersonly muc_nonanonymous}}]
                update
            }
            lappend out $who $says $waited [lmap b [muc_line_bodies $room] { if {$b eq "<sealed>"} continue; set b }] \
                [lmap m [dict get [c message messagestore get latest $room?join] messages] { dict get $m encryption }]
        }
        set out
    } -result {ours refused 1 out {{}} ours open 1 {out answered} {{} {}} ours private 1 {} {omemo omemo} theirs open 1 told {{}} theirs private 1 {} omemo}

test muc-join-if-exists-201-after-a-fresh-stream \
    {a room that said on the old session that it exists, its join still out when a fresh stream comes: it is asked again, and what it said before proves nothing. It answers nothing now and our join makes it (201): given up; it says again that it is there: joined} \
    {*}$muc_common \
    -body {
        set room room@muc.example.com
        set out {}
        foreach how {silent told} {
            muc_stream_up 0
            muc_join_if_exists_watched $room
            muc_room_there $room
            c.conn clear
            muc_stream_up 0
            set asked [lmap st [c.conn get_written] {
                if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $room
                        || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
                set st }]
            if {$how eq "told"} { muc_room_there $room } else {
                foreach iq $asked {
                    c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $room {
                        j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                    }]
                }
            }
            c.conn feed [muc_presence from $room/me self 1 codes 201 affiliation owner role moderator]
            lappend out $how [llength $asked] [c muc is_joined -jid $room]
            c muc CleanupRoom $room
            c.conn clear
        }
        set out
    } -result {silent 1 0 told 1 1}

test muc-made-by-presence-cancelled-is-left \
    {cancelling the first configuration of a room we made asks whether we are still in it, and a room gone by then is left; cancelling a later one asks nothing} \
    {*}$muc_common \
    -body {
        muc_stream_up 0
        set room new@muc.example.com
        set ::got {}
        tacky listen muc <Left> {apply {{ev} { lappend ::got left }}}
        set out {}
        foreach configured {1 0} {
            c.conn clear
            muc_made $room
            if {$configured} { muc_says_104 $room; muc_info_answer $room http://jabber.org/protocol/muc }
            c muc cancel_config -jid $room
            c.conn feed [j iq -type result -from $room -id [xsearch [muc_owner_iq cancel] -get @id]]
            set ping ""
            foreach st [c.conn get_written] { if {[xsearch $st ping -ns urn:xmpp:ping] ne ""} { set ping $st } }
            lappend out [expr {$ping ne ""}]
            if {$configured} {
                c muc leave -jid $room
                c.conn feed [muc_presence from $room/me type unavailable self 1]
                set ::got {}
                continue
            }
            c.conn feed [j iq -type error -from $room/me -id [xsearch $ping -get @id] {
                j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas } }]
            muc_info_refused $room item-not-found
        }
        list $out $::got [c muc is_joined -jid $room]
    } -result {{0 1} left 0}

# IS review: a MUX channel is mux's (its native join, no XEP-0045 face
# for an MLS channel): muc LineGate never joins it nor holds its line,
# and the old session's line held for it goes when the hold lapses.
test muc-line-to-a-mux-channel-is-mux's \
    {a line to a MUX room's own JID muc has no join of goes at once, with no muc join, even bookmarked (a channel is never written to in the clear since 1.5.0-beta1, test_mux); the old session's line held for it on a fresh stream goes once when the hold lapses, its row not failed} \
    {*}$muc_common \
    -body {
        set ch secure@mux.example.com
        c mux KeepChannel $ch [dict create room $ch kind text requires {https://ns.another.im/mls/0}] none
        c bookmarks item -jid $ch -autojoin 1 -nick me
        tacky::clock freeze
        muc_stream_up 0
        c.conn clear
        c message send -chat $ch?join -body "to the channel"
        update
        set now [list [muc_line_writes $ch] [muc_join_presences $ch me]]
        set node [muc_line_sent $ch]
        c.conn clear
        c.conn set_rejoins [list $node]
        muc_stream_up 0
        tacky::clock advance 31000
        update
        list $now [muc_line_writes $ch] [muc_join_presences $ch me] [lindex [muc_pm_row $ch?join] 0]
    } -result {{1 0} 1 0 pending}

test muc-line-to-a-joined-room-and-to-no-room-goes-at-once \
    {a groupchat line to a room we are in goes at once; one to a room with no join of ours, never heard here, goes once the room has said what it is (asked for the line), and at once from then on} \
    {*}$muc_common \
    -body {
        muc_stream_up 0
        muc_join room@muc.example.com me
        c.conn clear
        c message send -chat room@muc.example.com?join -body "hi"
        c message send -chat elsewhere@muc.example.com?join -body "hi"
        update
        set r [list [muc_line_writes room@muc.example.com] [muc_line_writes elsewhere@muc.example.com]]
        muc_info_answer elsewhere@muc.example.com {http://jabber.org/protocol/muc muc_open}
        update
        c message send -chat elsewhere@muc.example.com?join -body "again"
        lappend r [muc_line_writes elsewhere@muc.example.com]
    } -result {1 0 2}

# interop #52, comment 3512: the session's <State> connected reaches the
# host before the modules hear the stream's <Ready>, so a send made on it
# found the room still marked joined by the session gone, and its private
# message went ahead of the rejoin.
test muc-pm-at-connected-before-ready-waits-for-the-room \
    {a private message sent on <State> connected of a fresh stream, before <Ready>, is not written then: it goes once the room has us on the new stream} \
    {*}$muc_common \
    -body {
        muc_stream_up 0
        muc_join room@muc.example.com me
        c.conn fire_state waiting
        c.conn clear
        set ::pm_early ""
        c bus subscribe pmtest conn:<State> {apply {{args} {
            if {[dict get $args -state] ne "connected"} return
            c bus unsubscribe pmtest
            c message send -chat room@muc.example.com/bob -body "psst"
            set ::pm_early [muc_pm_sent room@muc.example.com/bob]
        }}}
        muc_stream_up 0
        update
        set before [muc_pm_sent room@muc.example.com/bob]
        catch {muc_info_answer room@muc.example.com $::muc_features}
        set joins [muc_join_presences room@muc.example.com me]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        update
        list [expr {$::pm_early eq ""}] [expr {$before eq ""}] [expr {$joins > 0}] \
            [expr {[muc_pm_sent room@muc.example.com/bob] ne ""}] \
            [muc_pm_row room@muc.example.com/bob]
    } -result {1 1 1 1 {pending {}}}

test muc-pm-at-connected-before-resumed-goes-once-resumed \
    {a private message sent on <State> connected of a resumed stream, before <Resumed>, goes once the stream says it resumed, the room still ours} \
    {*}$muc_common \
    -body {
        muc_stream_up 0
        muc_join room@muc.example.com me
        c.conn fire_state waiting
        c.conn clear
        set ::pm_early ""
        c bus subscribe pmtest conn:<State> {apply {{args} {
            if {[dict get $args -state] ne "connected"} return
            c bus unsubscribe pmtest
            c message send -chat room@muc.example.com/bob -body "psst"
            set ::pm_early [muc_pm_sent room@muc.example.com/bob]
        }}}
        muc_stream_up 1
        update
        list [expr {$::pm_early eq ""}] [expr {[muc_pm_sent room@muc.example.com/bob] ne ""}] \
            [muc_join_presences room@muc.example.com me]
    } -result {1 1 0}

test muc-pm-makes-a-row \
    {muc pm sends as message send does: an id, a row in the room/nick chat} \
    {*}$muc_common \
    -body {
        c muc pm -jid room@muc.example.com/someone -body "psst"
        set m [muc_pm_sent room@muc.example.com/someone]
        list [expr {[xsearch $m -get @id] ne ""}] \
            [llength [c message messagestore rows room@muc.example.com/someone]]
    } -result {1 1}

test muc-pm-to-an-unknown-room-is-not-omemo \
    {a room/nick JID whose bare JID is no contact and no known room is no contact for OMEMO: in the clear; a contact's full JID is as its bare JID} \
    {*}$muc_common \
    -body {
        c.conn feed [j iq -type set -id rp1 {
            j query -ns jabber:iq:roster { j item -jid friend@example.org -subscription both }
        }]
        list [c omemo IsEnabled far@muc.example.com/bob] \
            [expr {[c omemo IsEnabled friend@example.org/phone] == [c omemo IsEnabled friend@example.org]}]
    } -result {0 1}

test muc-reaction-refused-in-a-private-chat-reverts \
    {an error from room/nick answering our reaction in its private chat puts our reactions back} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set chat room@muc.example.com/bob
        c message send -chat $chat -body "psst"
        set ts [dict get [lindex [c message messagestore rows $chat] end] timestamp]
        c message react -chat $chat -id [row_id_of c $chat $ts] -emoji 👍
        set rid [xsearch [lindex [c.conn get_written] end] -get @id]
        set mid [dict keys [dict getdef [lindex [dict get [c message messagestore get latest $chat] messages] 0] reactions {}]]
        c.conn feed [j message -type error -from $chat -id $rid {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set m [lindex [dict get [c message messagestore get latest $chat] messages] 0]
        list $mid [dict getdef $m reactions {}] [dict get $m server_status]
    } -result {👍 {} pending}

test muc-error-unknown-room-not-claimed {an error from a room we are not in stores nothing} \
    {*}$muc_common \
    -body {
        c.conn feed [muc_error from other@muc.example.com/me \
                         by other@muc.example.com body "bounced"]
        c message messagestore count
    } -result 0

test muc-error-removal-rejoins-autojoin-room {being put out re-enters an autojoin room} \
    {*}$muc_common \
    -body {
        c bookmarks Put [dict create jid room@muc.example.com name Room autojoin 1 nick me password "" extensions_xml ""]
        muc_join room@muc.example.com me
        c.conn clear
        c.conn feed [muc_error from room@muc.example.com]
        muc_room_there room@muc.example.com
        set tos {}
        foreach st [c.conn get_written] {
            if {[dict get $st tag] ne "presence"} continue
            lappend tos [xsearch $st -get @to]
        }
        set tos
    } -result {room@muc.example.com/me}

test muc-error-removal-skips-non-autojoin-room {a room we do not autojoin is left alone} \
    {*}$muc_common \
    -body {
        c bookmarks Put [dict create jid room@muc.example.com name Room autojoin 0 nick me password "" extensions_xml ""]
        muc_join room@muc.example.com me
        c.conn clear
        c.conn feed [muc_error from room@muc.example.com]
        llength [c.conn get_written]
    } -result 0

test muc-error-removal-rejoins-once-per-stream {a room that keeps ejecting us gets one answer within the rejoin spacing (the next waits for it)} \
    {*}$muc_common \
    -body {
        c bookmarks Put [dict create jid room@muc.example.com name Room autojoin 1 nick me password "" extensions_xml ""]
        muc_join room@muc.example.com me
        c.conn clear
        c.conn feed [muc_error from room@muc.example.com]
        muc_room_there room@muc.example.com
        muc_join room@muc.example.com me
        c.conn feed [muc_error from room@muc.example.com]
        set joins 0
        foreach st [c.conn get_written] {
            if {[xsearch $st -get @to] eq "room@muc.example.com/me"} {
                incr joins
            }
        }
        set joins
    } -result 2

test muc-error-removal-rejoins-again-after-the-spacing \
    {put out, re-entered, and put out again a while later in the same stream: re-entered again (it was once per stream until 1.2.10, which a fresh stream's own rejoin used up)} \
    {*}$muc_common \
    -body {
        set old $::tacky_bookmarks::RejoinSpacingMs
        set ::tacky_bookmarks::RejoinSpacingMs 50
        try {
            c bookmarks Put [dict create jid room@muc.example.com name Room autojoin 1 nick me password "" extensions_xml ""]
            muc_join room@muc.example.com me
            c.conn clear
            c.conn feed [muc_error from room@muc.example.com]
            muc_room_there room@muc.example.com
            muc_join room@muc.example.com me
            muc_wait 120
            c.conn feed [muc_error from room@muc.example.com]
            muc_room_there room@muc.example.com
            set joins 0
            foreach st [c.conn get_written] {
                if {[xsearch $st -get @to] eq "room@muc.example.com/me"
                        && [xsearch $st x -ns http://jabber.org/protocol/muc] ne ""} {
                    incr joins
                }
            }
            set joins
        } finally {
            set ::tacky_bookmarks::RejoinSpacingMs $old
        }
    } -result 3

test muc-left-voluntary-not-involuntary {leaving on purpose is not a removal} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <Left> {apply {{ev} { set ::got $ev }}}
        muc_join room@muc.example.com me
        c muc leave -jid room@muc.example.com
        c.conn feed [muc_presence from room@muc.example.com/me \
                         type unavailable role none self 1]
        dict get $::got -involuntary
    } -result 0

test muc-left-kick-reports-codes {a kick reports its status codes on <Left>} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <Left> {apply {{ev} { set ::got $ev }}}
        muc_join room@muc.example.com me
        c.conn feed [muc_presence from room@muc.example.com/me \
                         type unavailable role none self 1 codes 307]
        list [dict get $::got -involuntary] [dict get $::got -codes]
    } -result {1 {110 307}}

test muc-left-kick-not-rejoined {a kick is an answer, not a failure to retry} \
    {*}$muc_common \
    -body {
        c bookmarks Put [dict create jid room@muc.example.com name Room autojoin 1 nick me password "" extensions_xml ""]
        muc_join room@muc.example.com me
        c.conn clear
        c.conn feed [muc_presence from room@muc.example.com/me \
                         type unavailable role none self 1 codes 307]
        llength [c.conn get_written]
    } -result 0

test muc-left-voluntary-writes-no-rejoin {leaving an autojoin room on purpose stays left} \
    {*}$muc_common \
    -body {
        c bookmarks Put [dict create jid room@muc.example.com name Room autojoin 1 nick me password "" extensions_xml ""]
        muc_join room@muc.example.com me
        c muc leave -jid room@muc.example.com
        c.conn clear
        c.conn feed [muc_presence from room@muc.example.com/me \
                         type unavailable role none self 1]
        list [llength [c.conn get_written]] \
             [c muc is_joined -jid room@muc.example.com]
    } -result {0 0}

test muc-error-after-leave-not-rejoined {a room answering our leave with an error stays left} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <Left> {apply {{ev} { set ::got $ev }}}
        c bookmarks Put [dict create jid room@muc.example.com name Room autojoin 1 nick me password "" extensions_xml ""]
        muc_join room@muc.example.com me
        c muc leave -jid room@muc.example.com
        c.conn clear
        c.conn feed [muc_error]
        list [dict get $::got -involuntary] [llength [c.conn get_written]]
    } -result {0 0}

# -- Room information (disco#info on join) -------------------------------------

test muc-join-asks-the-room-first {join asks the room for our reserved nick (XEP-0045 7.12) and its disco#info before sending the join presence} \
    {*}$muc_common \
    -body {
        c.conn clear
        c muc join -jid room@muc.example.com -nick me
        lmap st [c.conn get_written] {
            list [dict get $st tag] [xsearch $st -get @to] \
                [expr {[xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""}] \
                [xsearch $st query -get @node]
        }
    } -result {{iq room@muc.example.com 1 x-roomuser-item} {iq room@muc.example.com 1 {}} {presence room@muc.example.com/me 0 {}}}

# The reserved-nick query written to $room since the last clear, or "".
proc muc_reserved_query {room} {
    set found ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $room
                && [xsearch $st query -get @node] eq "x-roomuser-item"} { set found $st }
    }
    return $found
}

# The room answers the reserved-nick query: $nick, or none when "".
proc muc_reserved_answer {room nick} {
    set q [muc_reserved_query $room]
    c.conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info -node x-roomuser-item {
            if {$nick ne ""} { j identity -category conference -type text -name $nick }
        }
    }]
}

# The room refuses the join of $nick with $condition.
proc muc_join_refused {room nick condition} {
    c.conn feed [j presence -from $room/$nick -type error {
        j x -ns http://jabber.org/protocol/muc
        j error -type cancel { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

test muc-join-asks-the-reserved-nick-once-a-session \
    {a second join of the room in the same session asks no second reserved-nick query; a fresh stream asks again} \
    {*}$muc_common \
    -body {
        c.conn clear
        c muc join -jid room@muc.example.com -nick me
        muc_reserved_answer room@muc.example.com ""
        c muc leave -jid room@muc.example.com
        c.conn clear
        c muc join -jid room@muc.example.com -nick me
        set again [muc_reserved_query room@muc.example.com]
        c bus publish <Disconnect>
        c.conn clear
        c muc join -jid room@muc.example.com -nick me
        list [expr {$again ne ""}] [expr {[muc_reserved_query room@muc.example.com] ne ""}]
    } -result {0 1}

# The room refuses the reserved-nick query as ejabberd does: it has no
# x-roomuser-item node ("Invalid node name", item-not-found).
proc muc_reserved_refuse {room {condition item-not-found}} {
    set q [muc_reserved_query $room]
    c.conn feed [j iq -type error -from $room -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info -node x-roomuser-item
        j error -type cancel {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Invalid node name"
        }
    }]
}

test muc-reserved-nick-refused-by-a-service-is-not-asked-again \
    {a room that exists (its disco#info answered) and refuses the x-roomuser-item node (ejabberd: "Invalid node name") stops the query for every room of that service, on this stream and the next; another service is still asked (an Android log of 2026-11-08: four refusals at every join)} \
    {*}$muc_common \
    -body {
        c.conn clear
        c muc join -jid a@conference.example.com -nick me
        muc_reserved_refuse a@conference.example.com
        muc_info_answer a@conference.example.com {http://jabber.org/protocol/muc}
        c.conn clear
        c muc join -jid b@conference.example.com -nick me
        set b [muc_reserved_query b@conference.example.com]
        c muc join -jid c@muc.example.com -nick me
        set other [muc_reserved_query c@muc.example.com]
        c bus publish <Disconnect>
        c.conn clear
        c muc join -jid a@conference.example.com -nick me
        list [expr {$b ne ""}] [expr {$other ne ""}] \
            [expr {[muc_reserved_query a@conference.example.com] ne ""}]
    } -result {0 1 0}

test muc-reserved-nick-refused-by-a-room-that-is-not-there-says-nothing-of-the-service \
    {a room that refuses the node and then says it does not exist (item-not-found to its disco#info as well) leaves the service asked: the refusal was the room's absence} \
    {*}$muc_common \
    -body {
        c.conn clear
        c muc join -jid gone@conference.example.com -nick me
        muc_reserved_refuse gone@conference.example.com
        set q [muc_info_query gone@conference.example.com]
        c.conn feed [j iq -type error -from gone@conference.example.com -id [xsearch $q -get @id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        c.conn clear
        c muc join -jid b@conference.example.com -nick me
        expr {[muc_reserved_query b@conference.example.com] ne ""}
    } -result 1

test muc-reserved-nick-refused-after-the-room-info-counts-too \
    {the refusal coming after the room's disco#info (the answers in either order) still marks the service} \
    {*}$muc_common \
    -body {
        c.conn clear
        c muc join -jid a@conference.example.com -nick me
        muc_info_answer a@conference.example.com {http://jabber.org/protocol/muc}
        muc_reserved_refuse a@conference.example.com feature-not-implemented
        c.conn clear
        c muc join -jid b@conference.example.com -nick me
        expr {[muc_reserved_query b@conference.example.com] ne ""}
    } -result 0

test muc-join-refused-nick-enters-under-the-reserved-one \
    {a join refused not-acceptable (a room locking nicks down) goes once more under the reserved nick the room named, and is answered joined as it} \
    {*}$muc_common \
    -body {
        set ::res {}
        c.conn clear
        c muc join -jid room@muc.example.com -nick me \
            -command {apply {{r} { set ::res [list ok $r] }}} \
            -onerror {apply {{e} { set ::res [list err $e] }}}
        muc_reserved_answer room@muc.example.com Romeo
        c.conn clear
        muc_join_refused room@muc.example.com me not-acceptable
        set p [lindex [c.conn get_written] end]
        set sent [list [dict get $p tag] [xsearch $p -get @to] \
            [llength [xsearch $p x -ns http://jabber.org/protocol/muc]]]
        c.conn feed [muc_presence from room@muc.example.com/Romeo self 1]
        list $sent $::res [c muc my_nick -jid room@muc.example.com]
    } -result {{presence room@muc.example.com/Romeo 1} {ok {jid room@muc.example.com nick Romeo}} Romeo}

test muc-join-refused-without-a-reserved-nick-fails-as-before \
    {a join refused with conflict where the room named no reserved nick, or refused again under it, is the refusal it was} \
    {*}$muc_common \
    -body {
        set ::res {}
        c muc join -jid room@muc.example.com -nick me \
            -onerror {apply {{e} { lappend ::res $e }}}
        muc_reserved_answer room@muc.example.com ""
        muc_join_refused room@muc.example.com me conflict
        c muc join -jid other@muc.example.com -nick me \
            -onerror {apply {{e} { lappend ::res $e }}}
        muc_reserved_answer other@muc.example.com Romeo
        muc_join_refused other@muc.example.com me conflict
        muc_join_refused other@muc.example.com Romeo conflict
        list $::res [c muc is_joined -jid room@muc.example.com]
    } -result {{{Nickname already in use} {Nickname already in use}} 0}

test muc-room-info-reads-the-features-and-the-form \
    {the room's answer is told as <RoomInfo> and kept for room_info: its flags, name and muc#roominfo fields} \
    {*}$muc_common \
    -body {
        set ::got {}
        tacky listen muc <RoomInfo> {apply {{ev} { set ::got $ev }}}
        c muc join -jid room@muc.example.com -nick me
        muc_info_answer room@muc.example.com {
            http://jabber.org/protocol/muc muc_membersonly muc_nonanonymous
            muc_moderated muc_passwordprotected muc_persistent muc_hidden
            urn:xmpp:occupant-id:0 urn:xmpp:mam:2
        } Lobby {
            muc#roominfo_description {{The lobby}}
            muc#roominfo_occupants 7
            muc#roominfo_lang en
            muc#roominfo_contactjid {owner@example.com admin@example.com}
            muc#roominfo_avatarhash a94a8fe5ccb19ba61c4c0873d391e987982fbbd3
        }
        set i [c muc room_info -jid room@muc.example.com]
        list [dict get $::got -jid] [expr {[dict get $::got -info] eq $i}] \
            {*}[lmap k {fetched name description members_only non_anonymous moderated
                        password_protected persistent public occupant_id moderation
                        archived occupants lang contacts avatar_hash} { dict get $i $k }] \
            [dict get $i form type]
    } -result {room@muc.example.com 1 1 Lobby {The lobby} 1 1 1 1 1 0 1 0 1 7 en {owner@example.com admin@example.com} a94a8fe5ccb19ba61c4c0873d391e987982fbbd3 result}

test muc-room-info-before-the-answer {room_info for a room not yet described, or not ours, says fetched 0 and nothing else} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set a [c muc room_info -jid room@muc.example.com]
        set b [c muc room_info -jid other@muc.example.com]
        list [dict get $a fetched] [dict get $a members_only] [dict get $a features] \
            [dict get $b fetched] [dict get $b jid] [dict exists $b form]
    } -result {0 0 {} 0 other@muc.example.com 0}

test muc-room-info-asked-again-for-a-room-just-created \
    {a room that answered item-not-found (the join creates it) is asked again once we are in} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set q [muc_info_query room@muc.example.com]
        c.conn feed [j iq -type error -from room@muc.example.com -id [xsearch $q -get @id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        c.conn clear
        c.conn feed [muc_presence from room@muc.example.com/me role moderator \
            affiliation owner self 1 codes 201]
        set again [expr {[muc_info_query room@muc.example.com] ne ""}]
        muc_info_answer room@muc.example.com {http://jabber.org/protocol/muc muc_temporary}
        list $again [dict get [c muc room_info -jid room@muc.example.com] fetched]
    } -result {1 1}

test muc-room-info-asked-again-on-a-configuration-change \
    {status 104 or 172 in the room asks its disco#info again; another code does not} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set n {}
        foreach code {104 172 110} {
            c.conn clear
            c.conn feed [j message -type groupchat -from room@muc.example.com {
                j x -ns http://jabber.org/protocol/muc#user { j status -code $code }
            }]
            lappend n [expr {[muc_info_query room@muc.example.com] ne ""}]
            if {[lindex $n end]} { muc_info_answer room@muc.example.com {muc_membersonly} }
        }
        list $n [dict get [c muc room_info -jid room@muc.example.com] members_only]
    } -result {{1 1 0} 1}

test muc-room-info-asked-again-after-configuration \
    {an accepted set_config asks the room what it is now} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator -affiliation owner
        c muc set_config -jid room@muc.example.com -form {type submit fields {}}
        set req [lindex [c.conn get_written] end]
        c.conn clear
        c.conn feed [j iq -type result -from room@muc.example.com -id [xsearch $req -get @id]]
        expr {[muc_info_query room@muc.example.com] ne ""}
    } -result 1

# -- XEP-0421: occupant ids only where the room vouches ------------------------

test muc-occupant-id-untrusted-in-a-room-without-0421 \
    {in a room that does not advertise urn:xmpp:occupant-id:0 no occupant-id is taken: not ours, not an occupant's, not a message's} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me -features {http://jabber.org/protocol/muc}
        c.conn feed [muc_presence from room@muc.example.com/bob self 0 occupant occ-bob]
        c.conn feed [j message -type groupchat -from room@muc.example.com/bob {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
            j body -body "hi"
        }]
        list [c muc my_occupant_id -jid room@muc.example.com] \
            [dict get [c muc occupant -jid room@muc.example.com -nick bob] occupant_id] \
            [dict get [lindex [muc_msgs] 0] occupant_id]
    } -result {{} {} {}}

test muc-occupant-id-untrusted-before-the-room-answers \
    {while the room's disco#info is not in, no occupant-id is taken, not even once our own self-presence carries one (XEP-0421 §7); the room's answer listing the feature makes them count} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence from room@muc.example.com/bob self 0 occupant occ-bob]
        set before [list [dict get [c muc occupant -jid room@muc.example.com -nick bob] occupant_id] \
            [c muc my_occupant_id -jid room@muc.example.com]]
        c.conn feed [muc_presence from room@muc.example.com/me self 1 occupant occ-me]
        set in [list [dict get [c muc occupant -jid room@muc.example.com -nick bob] occupant_id] \
            [c muc my_occupant_id -jid room@muc.example.com]]
        muc_info_answer room@muc.example.com $::muc_features
        list $before $in [dict get [c muc occupant -jid room@muc.example.com -nick bob] occupant_id] \
            [c muc my_occupant_id -jid room@muc.example.com]
    } -result {{{} {}} {{} {}} occ-bob occ-me}

test muc-occupant-id-untrusted-before-the-room-answers-without-one-on-our-presence \
    {while the room's disco#info is not in and our self-presence carries no occupant-id, none is taken} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence from room@muc.example.com/bob self 0 occupant occ-bob]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        list [dict get [c muc occupant -jid room@muc.example.com -nick bob] occupant_id] \
            [c muc my_occupant_id -jid room@muc.example.com]
    } -result {{} {}}

test muc-forged-occupant-id-cannot-edit-in-a-room-without-0421 \
    {where the room does not vouch, an occupant writing another's occupant-id cannot correct their message} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -features {http://jabber.org/protocol/muc}
        c.conn feed [j message -type groupchat -id srv1 -from room@muc.example.com/alice {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-alice
            j body -body "hello"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/mallory {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-alice
            j replace -ns urn:xmpp:message-correct:0 -id srv1
            j body -body "HACKED"
        }]
        set m [lindex [muc_msgs] 0]
        list [dict get $m content body] [dict get $m edited]
    } -result {hello 0}

test muc-own-message-by-nick-in-a-room-without-0421 \
    {where occupant ids mean nothing, our nick is how our echo is known, whatever occupant-id it carries} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -features {http://jabber.org/protocol/muc}
        c.conn feed [j message -type groupchat -id my-id -from room@muc.example.com/me {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id whatever
            j body -body "mine"
        }]
        dict get [lindex [muc_msgs] 0] is_outgoing
    } -result 1

test muc-own-reaction-not-by-nick-while-our-id-is-unknown \
    {in a room that vouches for ids, a reaction under our nick with an occupant-id is not ours while ours is unknown (message.tcl agrees with muc.tcl)} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn feed [j message -type groupchat -id srv1 -from room@muc.example.com/someone {
            j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
            j body -body "hi all"
        }]
        c.conn feed [j message -type groupchat -from room@muc.example.com/me {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j reactions -ns urn:xmpp:reactions:0 -id srv1 { j reaction -body 👍 }
        }]
        dict get [lindex [muc_msgs] 0] reactions
    } -result {👍 {reactors me mine 0}}

test muc-occupant-id-from-presence {an occupant's occupant-id is kept from its presence and shown where the room vouches} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        set ::got {}
        tacky listen muc <Presence> {apply {{ev} {
            if {[dict get $ev -nick] eq "bob"} { set ::got [dict get $ev -occupant occupant_id] }
        }}}
        c.conn feed [muc_presence from room@muc.example.com/bob self 0 occupant occ-bob]
        list $::got [dict get [c muc occupant -jid room@muc.example.com -nick bob] occupant_id] \
            [lmap o [c muc occupants -jid room@muc.example.com] { dict get $o occupant_id }]
    } -result {occ-bob occ-bob {occ-me occ-bob}}

test muc-occupant-ids-shown-once-the-room-vouches \
    {occupants heard before the room's answer are told again, with their ids, when it vouches} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence from room@muc.example.com/bob self 0 occupant occ-bob]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        set ::got {}
        tacky listen muc <Presence> {apply {{ev} {
            lappend ::got [dict get $ev -nick] [dict get $ev -occupant occupant_id]
        }}}
        muc_info_answer room@muc.example.com $::muc_features
        list [lsort -stride 2 $::got] [c muc my_occupant_id -jid room@muc.example.com]
    } -result {{bob occ-bob me {}} {}}

test muc-occupant-ids-shown-once-the-room-answers-after-our-self-presence \
    {an occupant-id on our self-presence does not vouch for the room's; occupants are told again with their ids once the room's answer does} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence from room@muc.example.com/bob self 0 occupant occ-bob]
        set ::got {}
        tacky listen muc <Presence> {apply {{ev} {
            lappend ::got [dict get $ev -nick] [dict get $ev -occupant occupant_id]
        }}}
        c.conn feed [muc_presence from room@muc.example.com/me self 1 occupant occ-me]
        set atSelf [lsort -stride 2 $::got]
        set ::got {}
        muc_info_answer room@muc.example.com $::muc_features
        list $atSelf [lsort -stride 2 $::got] [c muc my_occupant_id -jid room@muc.example.com]
    } -result {{bob {} me {}} {bob occ-bob me occ-me} occ-me}

test muc-unavailable-occupant-id-withheld-in-a-room-without-0421 \
    {an <Unavailable>'s occupant carries no occupant-id where the room does not vouch} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -features {http://jabber.org/protocol/muc}
        c.conn feed [muc_presence from room@muc.example.com/bob self 0 occupant occ-bob]
        set ::got unset
        tacky listen muc <Unavailable> {apply {{ev} { set ::got [dict get $ev -occupant occupant_id] }}}
        c.conn feed [muc_presence from room@muc.example.com/bob type unavailable self 0 occupant occ-bob]
        set ::got
    } -result {}

# -- members: the owner, admin and member lists together ------------------------

proc muc_members_answer {affil script} {
    foreach st [c.conn get_written] {
        if {[xsearch $st query -ns http://jabber.org/protocol/muc#admin item -get @affiliation] eq $affil} {
            set q $st
        }
    }
    c.conn feed [uplevel 1 [list j iq -type result -from room@muc.example.com \
        -id [xsearch $q -get @id] [list j query -ns http://jabber.org/protocol/muc#admin $script]]]
}

test muc-members-merges-the-three-lists {members asks the owner, admin and member lists and answers one entry per JID} \
    {*}$muc_common \
    -body {
        set ::got unset
        c.conn clear
        c muc members -jid room@muc.example.com -command [list apply {{m} { set ::got $m }}]
        set asked [lmap st [c.conn get_written] {
            xsearch $st query -ns http://jabber.org/protocol/muc#admin item -get @affiliation
        }]
        muc_members_answer owner { j item -jid boss@example.com -affiliation owner }
        muc_members_answer admin { j item -jid Mod@Example.com/pc -affiliation admin -nick mod }
        muc_members_answer member {
            j item -jid alice@example.com -affiliation member -nick alice
            j item -jid boss@example.com -affiliation member
            j item -affiliation member
        }
        list $asked [lsort -index 1 $::got]
    } -result {{owner admin member} {{jid alice@example.com affiliation member nick alice} {jid boss@example.com affiliation owner nick {}} {jid mod@example.com affiliation admin nick mod}}}

test muc-members-leaves-out-a-refused-list {a list the room will not show is left out; the others answer} \
    {*}$muc_common \
    -body {
        set ::got unset
        c.conn clear
        c muc members -jid room@muc.example.com -command [list apply {{m} { set ::got $m }}] \
            -onerror [list apply {{e} { set ::got [list error $e] }}]
        set qs [c.conn get_written]
        c.conn feed [j iq -type error -from room@muc.example.com -id [xsearch [lindex $qs 0] -get @id] {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        c.conn feed [j iq -type error -from room@muc.example.com -id [xsearch [lindex $qs 1] -get @id] {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        muc_members_answer member { j item -jid alice@example.com -affiliation member }
        set ::got
    } -result {{jid alice@example.com affiliation member nick {}}}

test muc-members-all-refused-is-an-error {when the room refuses all three lists, members fails} \
    {*}$muc_common \
    -body {
        set ::got unset
        c.conn clear
        c muc members -jid room@muc.example.com -command [list apply {{m} { set ::got ok }}] \
            -onerror [list apply {{e} { set ::got [list error $e] }}]
        foreach q [c.conn get_written] {
            c.conn feed [j iq -type error -from room@muc.example.com -id [xsearch $q -get @id] {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
        set ::got
    } -result {error {You do not have permission to do that}}

# -- XEP-0055 search at a room: members without presence (a gateway's group) --

# Answers the last search iq written to $room: a get with the form script
# FORM, a set with the rows script ROWS (each `j item` already made).
proc muc_search_answer {room script} {
    set q ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $room
                && [xsearch $st query -ns jabber:iq:search] ne ""} { set q $st }
    }
    c.conn clear
    c.conn feed [j iq -type result -from $room -id [xsearch $q -get @id] {
        j query -ns jabber:iq:search $script
    }]
    return $q
}

test muc-search-finds-members-by-the-rooms-form \
    {search asks the room's search form, puts the text in its search field and answers the rows as {nick jid affiliation}, the jid made bare, a row naming nobody left out} \
    {*}$muc_common \
    -body {
        set ::got unset
        c.conn clear
        c muc search -jid Room@Muc.Example.com -text " ali " -command [list apply {{r} { set ::got $r }}]
        set get [muc_search_answer room@muc.example.com {
            j x -ns jabber:x:data -type form {
                j field -var FORM_TYPE -type hidden { j value -body jabber:iq:search }
                j field -var search -type text-single -label "Name or username"
            }
        }]
        set set_ [muc_search_answer room@muc.example.com {
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body jabber:iq:search }
                j reported {
                    j field -var nick -type text-single
                    j field -var jid -type jid-single
                    j field -var affiliation -type text-single
                }
                j item {
                    j field -var nick { j value -body "Alice A" }
                    j field -var jid { j value -body 111@Telegram.Example.com/x }
                    j field -var affiliation { j value -body admin }
                }
                j item {
                    j field -var nick { j value -body Alina }
                    j field -var affiliation { j value -body member }
                }
                j item { j field -var affiliation { j value -body member } }
            }
        }]
        list [xsearch $get -get @type] [xsearch $set_ -get @type] \
            [xsearch $set_ query x field @var search value -get body] $::got
    } -result {get set ali {{nick {Alice A} jid 111@telegram.example.com affiliation admin} {nick Alina jid {} affiliation member}}}

test muc-search-a-legacy-form-takes-the-nick \
    {a room answering the legacy XEP-0055 fields gets the text as <nick/>} \
    {*}$muc_common \
    -body {
        set ::got unset
        c.conn clear
        c muc search -jid room@muc.example.com -text bob -command [list apply {{r} { set ::got $r }}]
        muc_search_answer room@muc.example.com { j first; j nick }
        set set_ [muc_search_answer room@muc.example.com {
            j item -jid bob@example.com { j nick -body Bob }
        }]
        list [xsearch $set_ query nick -get body] [xsearch $set_ query first -get body] $::got
    } -result {bob {} {{nick Bob jid bob@example.com affiliation {}}}}

test muc-search-a-room-without-search-is-an-error \
    {a room that refuses the form, or offers no text field, fails the search; an empty text is refused at once} \
    {*}$muc_common \
    -body {
        set ::got {}
        c.conn clear
        c muc search -jid room@muc.example.com -text bob \
            -command [list apply {{r} { lappend ::got ok }}] \
            -onerror [list apply {{e} { lappend ::got $e }}]
        set q [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -from room@muc.example.com -id [xsearch $q -get @id] {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        c.conn clear
        c muc search -jid room@muc.example.com -text bob \
            -command [list apply {{r} { lappend ::got ok }}] \
            -onerror [list apply {{e} { lappend ::got $e }}]
        muc_search_answer room@muc.example.com {
            j x -ns jabber:x:data -type form {
                j field -var FORM_TYPE -type hidden { j value -body jabber:iq:search }
                j field -var adult -type boolean
            }
        }
        lappend ::got [catch {c muc search -jid room@muc.example.com -text "  "} e] $e
    } -result {{The directory did not answer (service-unavailable)} {The room offers no search by name} 1 {search: -text is empty}}

# -- Who reads the room: the members `people` shows ---------------------------
#
# The cases of tacky's "Membership (muc)" tests, read through `people`: its
# `list` is the member list's state, and an absent person with an
# affiliation is a member muc keeps.

set muc_private [list {*}$::muc_features muc_membersonly muc_nonanonymous]

# The admin queries written since the last clear.
proc muc_admin_asked {} {
    set out {}
    foreach st [c.conn get_written] {
        set a [xsearch $st query -ns http://jabber.org/protocol/muc#admin item -get @affiliation]
        if {$a ne ""} { lappend out $a }
    }
    return $out
}

# The last query for the $affil list.
proc muc_admin_request {affil} {
    set q ""
    foreach st [c.conn get_written] {
        if {[xsearch $st query -ns http://jabber.org/protocol/muc#admin item -get @affiliation] eq $affil} {
            set q $st
        }
    }
    return $q
}

proc muc_admin_reply {q script} {
    c.conn feed [uplevel 1 [list j iq -type result -from room@muc.example.com \
        -id [xsearch $q -get @id] [list j query -ns http://jabber.org/protocol/muc#admin $script]]]
}

proc muc_admin_refuse {affil} {
    c.conn feed [j iq -type error -from room@muc.example.com \
        -id [xsearch [muc_admin_request $affil] -get @id] {
        j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

# {list {jid affiliation ...}}: the member list's state as `people` says it,
# and every person with a real JID and a member's affiliation, by JID.
proc muc_members {} {
    set p [c muc people -jid room@muc.example.com]
    set m {}
    foreach x [dict get $p people] {
        if {[dict get $x jid] ne "" && [dict get $x affiliation] in {owner admin member}} {
            lappend m [dict get $x jid] [dict get $x affiliation]
        }
    }
    list [dict get $p list] [lsort -stride 2 $m]
}

# Someone in the room, and someone leaving it.
proc muc_occupant_in {nick real affil} {
    c.conn feed [muc_presence from room@muc.example.com/$nick self 0 \
        affiliation $affil jid $real]
}
proc muc_occupant_out {nick real affil {codes {}}} {
    c.conn feed [muc_presence from room@muc.example.com/$nick self 0 type unavailable \
        role none affiliation $affil jid $real codes $codes]
}

# A private room, its three lists answered from {jid affiliation ...}.
proc muc_private_room {members} {
    muc_join room@muc.example.com me -features $::muc_private
    foreach affil {owner admin member} {
        set items {}
        foreach {jid a} $members {
            if {$a eq $affil} { append items [list j item -jid $jid -affiliation $a] \n }
        }
        muc_admin_reply [muc_admin_request $affil] $items
    }
}

test muc-members-from-the-lists {the owner, admin and member lists together are the members} \
    {*}$muc_common -body {
        c.conn clear
        muc_join room@muc.example.com me -features $::muc_private
        set asked [muc_admin_asked]
        muc_admin_reply [muc_admin_request owner] { j item -jid boss@example.com -affiliation owner }
        muc_admin_reply [muc_admin_request admin] { j item -jid tybalt@capulet.lit -affiliation admin }
        muc_admin_reply [muc_admin_request member] { j item -jid Alice@Example.com/pc -affiliation member }
        list $asked [muc_members]
    } -result {{owner admin member} {complete {alice@example.com member boss@example.com owner tybalt@capulet.lit admin}}}

test muc-members-pending-until-all-three {the member list is pending until the last list answers} \
    {*}$muc_common -body {
        muc_join room@muc.example.com me -features $::muc_private
        set before [muc_members]
        muc_admin_reply [muc_admin_request owner] { j item -jid romeo@montague.lit -affiliation owner }
        muc_admin_reply [muc_admin_request admin] {}
        set mid [lindex [muc_members] 0]
        muc_admin_reply [muc_admin_request member] {}
        list $before $mid [muc_members]
    } -result {{pending {}} pending {complete {romeo@montague.lit owner}}}

test muc-members-partial-when-one-refused {a list the room refuses leaves the others standing} \
    {*}$muc_common -body {
        muc_join room@muc.example.com me -features $::muc_private
        muc_admin_refuse owner
        muc_admin_reply [muc_admin_request admin] {}
        muc_admin_reply [muc_admin_request member] { j item -jid romeo@montague.lit -affiliation member }
        muc_members
    } -result {partial {romeo@montague.lit member}}

test muc-members-refused-uses-presence {all three refused: the members are those the room shows} \
    {*}$muc_common -body {
        muc_join room@muc.example.com me -features $::muc_private
        foreach affil {owner admin member} { muc_admin_refuse $affil }
        muc_occupant_in romeo romeo@montague.lit/garden member
        muc_occupant_out romeo romeo@montague.lit/garden member
        muc_members
    } -result {presence {romeo@montague.lit member}}

test muc-members-public-room-not-asked {a room that is not private is not asked its lists, and keeps no members as its readers (people still lists a member seen leaving)} \
    {*}$muc_common -body {
        c.conn clear
        muc_join room@muc.example.com me
        muc_occupant_in romeo romeo@montague.lit/garden member
        muc_occupant_out romeo romeo@montague.lit/garden member
        update idletasks
        list [muc_admin_asked] [c muc MemberList room@muc.example.com] [muc_members]
    } -result {{} {list none members {}} {none {romeo@montague.lit member}}}

test muc-members-presence-adds {an occupant the room makes a member is a member} \
    {*}$muc_common -body {
        muc_private_room {}
        muc_occupant_in mercutio mercutio@verona.lit/x member
        muc_occupant_out mercutio mercutio@verona.lit/x member
        muc_members
    } -result {complete {mercutio@verona.lit member}}

test muc-members-leaving-keeps {a member leaving the room is still a member} \
    {*}$muc_common -body {
        muc_private_room {romeo@montague.lit member}
        muc_occupant_in romeo romeo@montague.lit/garden member
        muc_occupant_out romeo romeo@montague.lit/garden member
        muc_members
    } -result {complete {romeo@montague.lit member}}

test muc-members-321-removes {an occupant whose affiliation is taken away is no member} \
    {*}$muc_common -body {
        muc_private_room {romeo@montague.lit member tybalt@capulet.lit admin}
        muc_occupant_in romeo romeo@montague.lit/garden member
        muc_occupant_out romeo romeo@montague.lit/garden none 321
        muc_occupant_in tybalt tybalt@capulet.lit/x admin
        muc_occupant_out tybalt tybalt@capulet.lit/x outcast 301
        muc_members
    } -result {complete {}}

test muc-members-notice-removes-absent {the room's notice that an absent member lost the affiliation drops them} \
    {*}$muc_common -body {
        muc_private_room {romeo@montague.lit member mercutio@verona.lit member}
        # With 101 (a normal message), and without it (groupchat).
        c.conn feed [j message -from room@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -jid romeo@montague.lit -affiliation none
                j status -code 101
            }
        }]
        c.conn feed [j message -from room@muc.example.com -type groupchat {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -jid mercutio@verona.lit -affiliation outcast
            }
        }]
        muc_members
    } -result {complete {}}

test muc-members-notice-adds-absent {the room's notice that someone not in it became a member adds them} \
    {*}$muc_common -body {
        muc_private_room {}
        c.conn feed [j message -from room@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -jid benvolio@montague.lit -affiliation member
                j status -code 101
            }
        }]
        muc_members
    } -result {complete {benvolio@montague.lit member}}

test muc-members-own-change-taken {our own affiliation change, answered by the room, changes the member list without the room's notice} \
    {*}$muc_common -body {
        muc_private_room {romeo@montague.lit member}
        c.conn clear
        set ::got ""
        c muc affiliation -jid room@muc.example.com -target benvolio@montague.lit/x \
            -affiliation member -command {apply {{r} { set ::got done }}}
        set set1 [lindex [c.conn get_written] end]
        c muc affiliation -jid room@muc.example.com -target romeo@montague.lit \
            -affiliation none
        set set2 [lindex [c.conn get_written] end]
        c muc affiliation -jid room@muc.example.com -target tybalt@capulet.lit \
            -affiliation admin
        set set3 [lindex [c.conn get_written] end]
        set before [muc_members]
        c.conn feed [j iq -type result -from room@muc.example.com -id [xsearch $set1 -get @id]]
        c.conn feed [j iq -type result -from room@muc.example.com -id [xsearch $set2 -get @id]]
        c.conn feed [j iq -type error -from room@muc.example.com -id [xsearch $set3 -get @id] {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list $before [muc_members] $::got
    } -result {{complete {romeo@montague.lit member}} {complete {benvolio@montague.lit member}} done}

# Interop vm/batch-2: a host passed the occupant's full real JID from its
# presence; XEP-0045 9.1/9.3 want the bare JID, and Prosody refuses a full
# one (jid-malformed), so the ban never happened.
test muc-affiliation-target-goes-bare {an affiliation change names the target by its bare JID, even when given a full one} \
    {*}$muc_common -body {
        c.conn clear
        c muc affiliation -jid room@muc.example.com -target Dino@Prosody.example.com/interop \
            -affiliation outcast
        set iq [lindex [c.conn get_written] end]
        xsearch $iq query -ns http://jabber.org/protocol/muc#admin item -get @jid
    } -result dino@prosody.example.com

test muc-members-notice-from-occupant-ignored {an occupant cannot announce affiliations} \
    {*}$muc_common -body {
        muc_private_room {romeo@montague.lit member}
        c.conn feed [j message -from room@muc.example.com/mallory -type groupchat {
            j body -body hi
            j x -ns http://jabber.org/protocol/muc#user {
                j item -jid romeo@montague.lit -affiliation none
            }
        }]
        muc_members
    } -result {complete {romeo@montague.lit member}}

test muc-members-stale-reply-ignored {a list answered for an earlier join does not land in the next} \
    {*}$muc_common -body {
        muc_join room@muc.example.com me -features $::muc_private
        set old [lmap a {owner admin member} { muc_admin_request $a }]
        c.conn feed [muc_presence from room@muc.example.com/me self 1 type unavailable]
        c.conn clear
        muc_join room@muc.example.com me -features $::muc_private
        lassign $old owner admin member
        muc_admin_reply $owner {}
        muc_admin_reply $admin {}
        muc_admin_reply $member { j item -jid mallory@evil.lit -affiliation member }
        muc_members
    } -result {pending {}}

test muc-members-go-with-the-room {leaving the room drops its members; the next join asks again} \
    {*}$muc_common -body {
        muc_private_room {alice@example.com member}
        c.conn feed [muc_presence from room@muc.example.com/me self 1 type unavailable]
        set gone [muc_members]
        c.conn clear
        muc_join room@muc.example.com me -features $::muc_private
        list $gone [muc_admin_asked]
    } -result {{none {}} {owner admin member}}

test muc-members-asked-when-the-room-says-it-is-private {a room whose disco#info comes in after the join has its lists asked then, and the members already seen taken} \
    {*}$muc_common -body {
        c muc join -jid room@muc.example.com -nick me
        muc_occupant_in romeo romeo@montague.lit/garden member
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        set before [list [lindex [muc_members] 0] [muc_admin_asked]]
        muc_info_answer room@muc.example.com $::muc_private
        muc_occupant_out romeo romeo@montague.lit/garden member
        list $before [muc_admin_asked] [muc_members]
    } -result {{none {}} {owner admin member} {pending {romeo@montague.lit member}}}

test muc-members-asked-at-the-join-of-a-room-seen-private {a room private the last time it said has its lists asked at the join, before its disco#info; saying it is open now drops them and their late answer} \
    {*}$muc_common -body {
        muc_private_room {}
        c.conn feed [muc_presence from room@muc.example.com/me self 1 type unavailable]
        c.conn clear
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        set asked [muc_admin_asked]
        muc_info_answer room@muc.example.com $::muc_features
        muc_admin_reply [muc_admin_request member] { j item -jid alice@example.com -affiliation member }
        list $asked [muc_members]
    } -result {{owner admin member} {none {}}}

# -- XEP-0425 moderation: who and why, the legacy form, the room's feature -----

# A message from room/other with stanza-id srv1, as the room stamps it.
proc muc_spam {} {
    c.conn feed [j message -type groupchat -id srv1 -from room@muc.example.com/other {
        j stanza-id -ns urn:xmpp:sid:0 -id srv1 -by room@muc.example.com
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
        j body -body "spam"
    }]
}

proc muc_retracted_events {} {
    lmap e $::retracted {
        list [dict get $e -moderated_by] [dict get $e -reason]
    }
}

test muc-moderation-tells-who-and-why \
    {a moderated retraction's <Retracted> carries the moderator and the reason, and the message's text is kept as its revisions} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_spam
        set ::retracted {}
        tacky listen message <Retracted> {apply {{ev} { lappend ::retracted $ev }}}
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j retract -ns urn:xmpp:message-retract:1 -id srv1 {
                j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/mod {
                    j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-mod
                }
                j reason -body "off topic"
            }
        }]
        set m [lindex [muc_msgs] 0]
        list [dict get $m retracted] [muc_retracted_events] [dict get $m has_history] \
            [lmap r [c message revisions -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join [dict get $m timestamp]]] {
                list [dict get $r kind] [dict get $r body]
            }]
    } -result {1 {{room@muc.example.com/mod {off topic}}} 1 {{original spam} {retract {}}}}

test muc-moderation-legacy-apply-to \
    {the legacy urn:xmpp:message-moderate:0 broadcast in a fastened <apply-to/> tombstones the message too, with who and why} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_spam
        set ::retracted {}
        tacky listen message <Retracted> {apply {{ev} { lappend ::retracted $ev }}}
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j apply-to -ns urn:xmpp:fasten:0 -id srv1 {
                j moderated -ns urn:xmpp:message-moderate:0 -by room@muc.example.com/mod {
                    j retract -ns urn:xmpp:message-retract:0
                    j reason -body "spam"
                }
            }
        }]
        list [dict get [lindex [muc_msgs] 0] retracted] [muc_retracted_events]
    } -result {1 {{room@muc.example.com/mod spam}}}

test muc-moderation-legacy-from-an-occupant-is-ignored \
    {a legacy <apply-to/> moderation from room/nick is an occupant's, not the room's} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_spam
        c.conn feed [j message -type groupchat -from room@muc.example.com/mallory {
            j apply-to -ns urn:xmpp:fasten:0 -id srv1 {
                j moderated -ns urn:xmpp:message-moderate:0 -by room@muc.example.com/mallory {
                    j retract -ns urn:xmpp:message-retract:0
                }
            }
        }]
        dict get [lindex [muc_msgs] 0] retracted
    } -result 0

test muc-moderation-legacy-without-retract-is-ignored \
    {an <apply-to/> whose <moderated/> retracts nothing is no retraction} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_spam
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j apply-to -ns urn:xmpp:fasten:0 -id srv1 {
                j moderated -ns urn:xmpp:message-moderate:0 -by room@muc.example.com/mod
            }
        }]
        dict get [lindex [muc_msgs] 0] retracted
    } -result 0

test muc-moderation-by-that-is-no-jid-is-dropped \
    {a moderator named by something that is no JID is told as "", the retraction still stands} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_spam
        set ::retracted {}
        tacky listen message <Retracted> {apply {{ev} { lappend ::retracted $ev }}}
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j retract -ns urn:xmpp:message-retract:1 -id srv1 {
                j moderated -ns urn:xmpp:message-moderate:1 -by "not a jid"
            }
        }]
        list [dict get [lindex [muc_msgs] 0] retracted] [muc_retracted_events]
    } -result {1 {{{} {}}}}

test muc-moderate-refused-where-the-room-does-not-moderate \
    {moderate in a room whose disco#info shows no moderation fails and sends nothing} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me \
            -features {http://jabber.org/protocol/muc urn:xmpp:sid:0 urn:xmpp:occupant-id:0}
        muc_spam
        set ts [dict get [lindex [muc_msgs] 0] timestamp]
        c.conn clear
        list [catch {c message moderate -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join $ts]} err] \
            $err [llength [c.conn get_written]]
    } -result {1 {The room does not support moderation} 0}

test muc-moderate-legacy-room-gets-the-legacy-request \
    {a room advertising only urn:xmpp:message-moderate:0 is asked in that protocol} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me \
            -features {http://jabber.org/protocol/muc urn:xmpp:sid:0 urn:xmpp:message-moderate:0}
        muc_spam
        set ts [dict get [lindex [muc_msgs] 0] timestamp]
        c message moderate -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join $ts] -reason spam
        set iq [lindex [c.conn get_written] end]
        list [xsearch $iq apply-to -ns urn:xmpp:fasten:0 -get @id] \
            [llength [xsearch $iq apply-to moderate -ns urn:xmpp:message-moderate:0 \
                retract -ns urn:xmpp:message-retract:0]] \
            [xsearch $iq apply-to moderate reason -get body] \
            [llength [xsearch $iq moderate -ns urn:xmpp:message-moderate:1]]
    } -result {srv1 1 spam 0}

test muc-moderate-before-the-room-answers-asks-the-current-protocol \
    {until the room's disco#info is in, moderate asks in urn:xmpp:message-moderate:1 and lets the room answer} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        muc_spam
        set ts [dict get [lindex [muc_msgs] 0] timestamp]
        c message moderate -chat room@muc.example.com?join -id [row_id_of c room@muc.example.com?join $ts]
        xsearch [lindex [c.conn get_written] end] moderate -ns urn:xmpp:message-moderate:1 -get @id
    } -result srv1

# The room's MAM query of this join, or "".
proc muc_room_mam_iq {} {
    foreach st [c.conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] ne ""
                && [xsearch $st -get @to] eq "room@muc.example.com"} {
            return $st
        }
    }
    return ""
}

test muc-moderation-through-the-room-archive \
    {a moderation broadcast in the room's MAM page tombstones the message it names, with who and why, and keeps what it said} \
    {*}$muc_common \
    -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        muc_join room@muc.example.com me -occupant occ-me
        set iq [muc_room_mam_iq]
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        set ::retracted {}
        tacky listen message <Retracted> {apply {{ev} { lappend ::retracted $ev }}}
        foreach {rid stamp script} {
            srv1 2026-09-30T10:00:00Z {
                j message -type groupchat -from room@muc.example.com/other {
                    j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
                    j body -body "spam"
                }
            }
            srv2 2026-09-30T10:01:00Z {
                j message -type groupchat -from room@muc.example.com {
                    j retract -ns urn:xmpp:message-retract:1 -id srv1 {
                        j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/mod
                        j reason -body "spam"
                    }
                }
            }
        } {
            c mam onResultMessage [j message -from room@muc.example.com {
                j result -ns urn:xmpp:mam:2 -id $rid -queryid $qid {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp $stamp
                        eval $script
                    }
                }
            }]
        }
        c iq feed [j iq -type result -id [xsearch $iq -get @id] -from room@muc.example.com {
            j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body srv1
                    j last -body srv2
                }
            }
        }]
        set msgs [muc_msgs]
        list [llength $msgs] [dict get [lindex $msgs 0] server_id] \
            [dict get [lindex $msgs 0] retracted] [muc_retracted_events] \
            [lmap r [c message revisions -chat room@muc.example.com?join \
                    -id [row_id_of c room@muc.example.com?join [dict get [lindex $msgs 0] timestamp]]] {
                list [dict get $r kind] [dict get $r body]
            }]
    } -result {1 srv1 1 {{room@muc.example.com/mod spam}} {{original spam} {retract {}}}}

# -- XEP-0425: the moderator and the reason kept on the row (since 1.2.6) -------

# {moderated_by retract_reason} of a row, each "-" when absent.
proc muc_moderation_of {m} {
    list [dict getdef $m moderated_by -] [dict getdef $m retract_reason -]
}

test muc-moderation-is-kept-on-the-row \
    {a room's moderation stores who moderated and why on the tombstone: Message.moderated_by and retract_reason, read back from the store (interop vm/batch-2 item 9)} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_spam
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j retract -ns urn:xmpp:message-retract:1 -id srv1 {
                j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/mod
                j reason -body "kiwi spam"
            }
        }]
        set m [lindex [muc_msgs] 0]
        list [dict get $m retracted] [muc_moderation_of $m]
    } -result {1 {room@muc.example.com/mod {kiwi spam}}}

test muc-moderation-legacy-is-kept-on-the-row \
    {the legacy urn:xmpp:message-moderate:0 form keeps its moderator and reason on the row too} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_spam
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j apply-to -ns urn:xmpp:fasten:0 -id srv1 {
                j moderated -ns urn:xmpp:message-moderate:0 -by room@muc.example.com/mod {
                    j retract -ns urn:xmpp:message-retract:0
                    j reason -body "spam"
                }
            }
        }]
        muc_moderation_of [lindex [muc_msgs] 0]
    } -result {room@muc.example.com/mod spam}

test muc-moderation-without-reason-keeps-the-moderator \
    {a moderation with no reason keeps the moderator, and no retract_reason} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_spam
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j retract -ns urn:xmpp:message-retract:1 -id srv1 {
                j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/mod
            }
        }]
        muc_moderation_of [lindex [muc_msgs] 0]
    } -result {room@muc.example.com/mod -}

test muc-own-retraction-names-no-moderator-on-the-row \
    {an occupant retracting its own message leaves no moderated_by or retract_reason on the row} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me
        muc_spam
        c.conn feed [j message -type groupchat -from room@muc.example.com/other {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
            j retract -ns urn:xmpp:message-retract:1 -id srv1
        }]
        set m [lindex [muc_msgs] 0]
        list [dict get $m retracted] [muc_moderation_of $m]
    } -result {1 {- -}}

# Feed the room's MAM page of this join: {rid stamp script} triples, the
# script building the archived <message/>; then its <fin/>.
proc muc_room_page {items} {
    set iq [muc_room_mam_iq]
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    foreach {rid stamp script} $items {
        c mam onResultMessage [j message -from room@muc.example.com {
            j result -ns urn:xmpp:mam:2 -id $rid -queryid $qid {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
                    eval $script
                }
            }
        }]
    }
    set rids [lmap {rid stamp script} $items { set rid }]
    c iq feed [j iq -type result -id [xsearch $iq -get @id] -from room@muc.example.com {
        j fin -ns urn:xmpp:mam:2 -complete true {
            j set -ns http://jabber.org/protocol/rsm {
                j first -body [lindex $rids 0]
                j last -body [lindex $rids end]
            }
        }
    }]
}

set muc_archived_spam {
    j message -type groupchat -from room@muc.example.com/other {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-other
        j body -body "spam"
    }
}
set muc_archived_moderation {
    j message -type groupchat -from room@muc.example.com {
        j retract -ns urn:xmpp:message-retract:1 -id srv1 {
            j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/mod
            j reason -body "kiwi spam"
        }
    }
}

test muc-moderation-from-the-archive-is-kept-on-the-row \
    {a moderation filed in the room's archive keeps who and why on the tombstone, as one live does} \
    {*}$muc_common \
    -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        muc_join room@muc.example.com me -occupant occ-me
        muc_room_page [list srv1 2026-09-30T10:00:00Z $::muc_archived_spam \
                            srv2 2026-09-30T10:01:00Z $::muc_archived_moderation]
        set msgs [muc_msgs]
        list [llength $msgs] [dict get [lindex $msgs 0] retracted] \
            [muc_moderation_of [lindex $msgs 0]]
    } -result {1 1 {room@muc.example.com/mod {kiwi spam}}}

test muc-moderation-before-its-message-is-kept-on-the-row \
    {a moderation that comes before the message it names (held as a pending patch) still keeps who and why once the message is stored} \
    {*}$muc_common \
    -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        muc_join room@muc.example.com me -occupant occ-me
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j retract -ns urn:xmpp:message-retract:1 -id srv1 {
                j moderated -ns urn:xmpp:message-moderate:1 -by room@muc.example.com/mod
                j reason -body "kiwi spam"
            }
        }]
        muc_room_page [list srv1 2026-09-30T10:00:00Z $::muc_archived_spam]
        set msgs [muc_msgs]
        list [llength $msgs] [dict get [lindex $msgs 0] retracted] \
            [muc_moderation_of [lindex $msgs 0]]
    } -result {1 1 {room@muc.example.com/mod {kiwi spam}}}

# -- XEP-0486: the room's avatar ------------------------------------------------

# The vCard requests written to $to since the last clear.
proc muc_vcard_iqs {to {type get}} {
    lmap st [c.conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $to
            || [xsearch $st -get @type] ne $type
            || [xsearch $st vCard -ns vcard-temp] eq ""} continue
        set st
    }
}

set muc_hash a94a8fe5ccb19ba61c4c0873d391e987982fbbd3

test muc-room-presence-announces-the-avatar \
    {a presence from the bare room JID with a new photo hash fetches the room's vCard (a shown room)} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        # The join's own vCard get answered first: one still on its way
        # would answer the hash too (M15).
        foreach iq [muc_vcard_iqs room@muc.example.com] {
            c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from room@muc.example.com {
                j vCard -ns vcard-temp
            }]
        }
        c avatar visible -jid room@muc.example.com
        c.conn clear
        c.conn feed [j presence -from room@muc.example.com {
            j x -ns vcard-temp:x:update { j photo -body $::muc_hash }
        }]
        list [llength [muc_vcard_iqs room@muc.example.com]] [c muc is_joined -jid room@muc.example.com]
    } -result {1 1}

# Audit N3: a hidden room (a group call's) is tacky's own; its bare-JID
# presence reaches no avatar code, as nothing else it says is shown.
test muc-hidden-room-presence-fetches-no-avatar \
    {a bare-JID presence from a hidden room fetches nothing, even for a JID marked visible} \
    {*}$muc_common \
    -body {
        muc_hidden_join call@muc.example.com me
        c avatar visible -jid call@muc.example.com
        c.conn clear
        c.conn feed [j presence -from call@muc.example.com {
            j x -ns vcard-temp:x:update { j photo -body $::muc_hash }
        }]
        llength [muc_vcard_iqs call@muc.example.com]
    } -result 0

test muc-room-presence-of-a-room-not-ours-is-ignored \
    {a bare-JID presence from a room we are not in fetches nothing} \
    {*}$muc_common \
    -body {
        c avatar visible -jid other@muc.example.com
        c.conn clear
        c.conn feed [j presence -from other@muc.example.com {
            j x -ns vcard-temp:x:update { j photo -body $::muc_hash }
        }]
        llength [muc_vcard_iqs other@muc.example.com]
    } -result 0

test muc-status-104-reads-the-new-avatar-hash \
    {a 104 asks the room's disco#info again, and a new muc#roominfo_avatarhash fetches the vCard} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        # The join's own vCard get answered first: one still on its way
        # would answer the hash too (M15).
        foreach iq [muc_vcard_iqs room@muc.example.com] {
            c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from room@muc.example.com {
                j vCard -ns vcard-temp
            }]
        }
        c avatar visible -jid room@muc.example.com
        c.conn clear
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
        }]
        set asked [expr {[muc_info_query room@muc.example.com] ne ""}]
        muc_info_answer room@muc.example.com $::muc_features "" \
            [list muc#roominfo_avatarhash $::muc_hash]
        list $asked [llength [muc_vcard_iqs room@muc.example.com]] \
            [dict get [c muc room_info -jid room@muc.example.com] avatar_hash]
    } -result [list 1 1 $muc_hash]

test muc-status-104-without-a-hash-reads-the-vcard \
    {a room whose disco#info names no avatar hash has its vCard read after a 104} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn clear
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
        }]
        muc_info_answer room@muc.example.com $::muc_features
        llength [muc_vcard_iqs room@muc.example.com]
    } -result 1

test muc-room-info-empty-avatar-hash-forgets-the-avatar \
    {an empty muc#roominfo_avatarhash drops the room's cached avatar} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c avatar Cache room@muc.example.com $::muc_hash abc image/png 3 0 0 vcard
        set ::got unset
        tacky listen avatar <Update> {apply {{ev} { set ::got [dict get $ev -hash] }}}
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
        }]
        muc_info_answer room@muc.example.com $::muc_features "" {muc#roominfo_avatarhash {{}}}
        list $::got [c avatar metadata -jid room@muc.example.com]
    } -result {{} {}}

test muc-room-info-malformed-avatar-hash-is-ignored \
    {a muc#roominfo_avatarhash that is no SHA-1 fetches and forgets nothing} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c avatar visible -jid room@muc.example.com
        c.conn clear
        c.conn feed [j message -type groupchat -from room@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
        }]
        muc_info_answer room@muc.example.com $::muc_features "" {muc#roominfo_avatarhash ../../etc}
        llength [muc_vcard_iqs room@muc.example.com]
    } -result 0

test muc-set-avatar-keeps-the-rest-of-the-vcard \
    {set_avatar reads the room's vCard and stores it with the new PHOTO, the rest kept, then reads our copy back} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator -affiliation owner
        set ::got unset
        c.conn clear
        c muc set_avatar -jid room@muc.example.com -data "PNGDATA" -type image/png \
            -command [list apply {{r} { set ::got [list ok $r] }}] \
            -onerror [list apply {{e} { set ::got [list error $e] }}]
        set get [lindex [muc_vcard_iqs room@muc.example.com] 0]
        c.conn feed [j iq -type result -from room@muc.example.com -id [xsearch $get -get @id] {
            j vCard -ns vcard-temp {
                j FN -body "The Lobby"
                j PHOTO { j TYPE -body image/jpeg; j BINVAL -body b2xk }
            }
        }]
        set set_ [lindex [muc_vcard_iqs room@muc.example.com set] 0]
        set shape [list [xsearch $set_ vCard FN -get body] \
            [llength [xsearch $set_ vCard PHOTO]] \
            [xsearch $set_ vCard PHOTO TYPE -get body] \
            [binary decode base64 [xsearch $set_ vCard PHOTO BINVAL -get body]]]
        c.conn clear
        c.conn feed [j iq -type result -from room@muc.example.com -id [xsearch $set_ -get @id]]
        list {*}$shape $::got [llength [muc_vcard_iqs room@muc.example.com]]
    } -result {{The Lobby} 1 image/png PNGDATA {ok {}} 1}

test muc-set-avatar-without-data-removes-it \
    {set_avatar with no data stores the vCard without a PHOTO, for a room with no vCard yet too} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator -affiliation owner
        c.conn clear
        c muc set_avatar -jid room@muc.example.com
        set get [lindex [muc_vcard_iqs room@muc.example.com] 0]
        c.conn feed [j iq -type error -from room@muc.example.com -id [xsearch $get -get @id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set set_ [lindex [muc_vcard_iqs room@muc.example.com set] 0]
        list [expr {$set_ ne ""}] [llength [xsearch $set_ vCard PHOTO]]
    } -result {1 0}

test muc-set-avatar-refused {a room that refuses the new vCard answers -onerror} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set ::got unset
        c muc set_avatar -jid room@muc.example.com -data X \
            -command [list apply {{r} { set ::got ok }}] \
            -onerror [list apply {{e} { set ::got [list error $e] }}]
        set get [lindex [muc_vcard_iqs room@muc.example.com] end]
        c.conn feed [j iq -type result -from room@muc.example.com -id [xsearch $get -get @id]]
        set set_ [lindex [muc_vcard_iqs room@muc.example.com set] 0]
        c.conn feed [j iq -type error -from room@muc.example.com -id [xsearch $set_ -get @id] {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set ::got
    } -result {error {You do not have permission to do that}}

test muc-set-avatar-refuses-what-is-no-image {set_avatar with a type that is no image type, or too many bytes, sends nothing} \
    {*}$muc_common \
    -body {
        c.conn clear
        list [catch {c muc set_avatar -jid room@muc.example.com -data X -type text/html}] \
            [catch {c muc set_avatar -jid room@muc.example.com -data [string repeat x 1048577]}] \
            [llength [c.conn get_written]]
    } -result {1 1 0}

# -- MUC/Sub: a room we are subscribed to and not joined ----------------------
# ejabberd's MUC/Sub (urn:xmpp:mucsub:0): the mucsub module unwraps the
# room's subject, config and presence/affiliations events and hands them to
# the OnSubscribed* hooks; what puts us out of the room for good is told
# back to it (OnRoomGone). The module is faked (mock_conn.tcl's mockmucsub).

set mucsub_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-setup {mockmucsub::install; mockmucsub::subscribe room@muc.example.com me} \
  -extra-cleanup {mockmucsub::uninstall}]
dict append mucsub_common -setup "\ntacky::clock freeze"

# An inner presence of the presence/affiliations nodes: from $from, with
# one muc#user item of $itemAttrs and the status $codes.
proc mucsub_presence {from itemAttrs {codes {}} {type ""}} {
    set attrs [list -from $from]
    if {$type ne ""} { lappend attrs -type $type }
    j presence {*}$attrs {
        j x -ns http://jabber.org/protocol/muc#user {
            j item {*}$itemAttrs
            foreach c $codes { j status -code $c }
        }
    }
}

proc mucsub_events {name} {
    set ::mucsub_got {}
    tacky listen muc $name {apply {{ev} { lappend ::mucsub_got $ev }}}
}

test muc-mucsub-subject-is-kept-and-told \
    {a subscribed room's subject event sets the room's subject and is told as <Subject>, without a join} \
    {*}$mucsub_common -body {
        mucsub_events <Subject>
        c muc OnSubscribedSubject room@muc.example.com [j message -type groupchat \
            -from room@muc.example.com/alice { j subject -body "Today: mucsub" }]
        list [c muc is_joined -jid room@muc.example.com] \
            [c muc get_subject -jid room@muc.example.com] \
            [dict get [lindex $::mucsub_got 0] -nick] [dict get [lindex $::mucsub_got 0] -subject]
    } -result {0 {Today: mucsub} alice {Today: mucsub}}

test muc-mucsub-subject-from-another-room-is-dropped \
    {a subject event whose inner sender is not the room changes nothing} \
    {*}$mucsub_common -body {
        c muc OnSubscribedSubject room@muc.example.com [j message -type groupchat \
            -from mallory@evil.example/x { j subject -body "forged" }]
        c muc get_subject -jid room@muc.example.com
    } -result {}

test muc-mucsub-affiliation-change-is-told \
    {the affiliations node naming someone's new affiliation is told as <AffiliationChanged>} \
    {*}$mucsub_common -body {
        mucsub_events <AffiliationChanged>
        c muc OnSubscribedPresence room@muc.example.com \
            [mucsub_presence room@muc.example.com {-jid bob@example.com -affiliation admin}]
        set e [lindex $::mucsub_got 0]
        list [dict get $e -target] [dict get $e -affiliation]
    } -result {bob@example.com admin}

test muc-mucsub-occupant-presence-fills-the-occupants \
    {an occupant's presence event puts it among the subscribed room's occupants, and its unavailable one takes it out} \
    {*}$mucsub_common -body {
        c muc OnSubscribedPresence room@muc.example.com \
            [mucsub_presence room@muc.example.com/alice {-role participant -affiliation member}]
        set in [lmap o [c muc occupants -jid room@muc.example.com] { dict get $o nick }]
        c muc OnSubscribedPresence room@muc.example.com \
            [mucsub_presence room@muc.example.com/alice {-role none -affiliation member} {} unavailable]
        list $in [c muc occupants -jid room@muc.example.com]
    } -result {alice {}}

test muc-mucsub-our-ban-is-told-to-mucsub \
    {our JID made outcast in a subscribed room is told as <Banned> and OnRoomGone banned} \
    {*}$mucsub_common -body {
        mucsub_events <Banned>
        c muc OnSubscribedPresence room@muc.example.com \
            [mucsub_presence room@muc.example.com {-jid user@test.example.com -affiliation outcast}]
        list [llength $::mucsub_got] [mockmucsub::gone]
    } -result {1 {{room@muc.example.com banned}}}

test muc-mucsub-our-kick-is-told-to-mucsub \
    {a 307 with 110 through the presence node is told as <Kicked> and OnRoomGone kicked} \
    {*}$mucsub_common -body {
        mucsub_events <Kicked>
        c muc OnSubscribedPresence room@muc.example.com \
            [mucsub_presence room@muc.example.com/me {-role none -affiliation none} {110 307} unavailable]
        list [llength $::mucsub_got] [mockmucsub::gone]
    } -result {1 {{room@muc.example.com kicked}}}

test muc-mucsub-someone-elses-kick-under-our-nick-is-not-ours \
    {a kick of whoever holds our nick, naming no JID of ours and no 110, leaves the subscription alone} \
    {*}$mucsub_common -body {
        c muc OnSubscribedPresence room@muc.example.com \
            [mucsub_presence room@muc.example.com/me {-role none -affiliation none} {307} unavailable]
        mockmucsub::gone
    } -result {}

test muc-mucsub-kick-of-another-device-of-ours-is-not-ours \
    {a kick naming another device of ours, joined to the room as itself, leaves the subscription alone} \
    {*}$mucsub_common -body {
        c muc OnSubscribedPresence room@muc.example.com \
            [mucsub_presence room@muc.example.com/phone \
                {-jid user@test.example.com/phone -role none -affiliation member} {307} unavailable]
        mockmucsub::gone
    } -result {}

test muc-mucsub-room-once-hidden-tells-the-host \
    {a subscribed room once joined hidden and left is hidden no more: its events reach the host} \
    {*}$mucsub_common -body {
        mucsub_events <Subject>
        muc_hidden_join room@muc.example.com h1
        c muc leave -jid room@muc.example.com
        c.conn feed [muc_presence from room@muc.example.com/h1 self 1 type unavailable]
        c muc OnSubscribedSubject room@muc.example.com [j message -type groupchat \
            -from room@muc.example.com/alice { j subject -body "back" }]
        list [c muc IsHidden room@muc.example.com] [llength $::mucsub_got]
    } -result {0 1}

test muc-mucsub-room-destroyed-is-told-to-mucsub \
    {a <destroy/> through the presence node is told as <Destroyed> and OnRoomGone destroyed} \
    {*}$mucsub_common -body {
        mucsub_events <Destroyed>
        c muc OnSubscribedPresence room@muc.example.com [j presence \
            -from room@muc.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation none -role none
                j destroy -jid new@muc.example.com { j reason -body "moved" }
            }
        }]
        set e [lindex $::mucsub_got 0]
        list [dict get $e -altRoom] [dict get $e -reason] [mockmucsub::gone]
    } -result {new@muc.example.com moved {{room@muc.example.com destroyed}}}

proc mucsub_destroy_presence {} {
    j presence -from room@muc.example.com -type unavailable {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation none -role none
            j destroy -jid new@muc.example.com { j reason -body "moved" }
        }
    }
}

test muc-mucsub-room-destroyed-on-the-config-node-is-told-to-mucsub \
    {a <destroy/> on the config node, where ejabberd sends it, is told as <Destroyed> and OnRoomGone destroyed, not as <ConfigChanged> (interop #29 B7-7)} \
    {*}$mucsub_common -body {
        mucsub_events <Destroyed>
        set ::cfg 0
        tacky listen muc <ConfigChanged> {apply {{ev} { incr ::cfg }}}
        c muc OnSubscribedConfig room@muc.example.com [mucsub_destroy_presence]
        set e [lindex $::mucsub_got 0]
        list [llength $::mucsub_got] [dict get $e -altRoom] [dict get $e -reason] \
            [mockmucsub::gone] $::cfg
    } -result {1 new@muc.example.com moved {{room@muc.example.com destroyed}} 0}

test muc-mucsub-room-destroyed-on-two-nodes-is-told-once \
    {the same <destroy/> on the config node and then on the presence node, the subscription gone after the first, is told once (interop #29 B7-7)} \
    {*}$mucsub_common -body {
        mucsub_events <Destroyed>
        c muc OnSubscribedConfig room@muc.example.com [mucsub_destroy_presence]
        mockmucsub::subscribe room@muc.example.com ""
        c muc OnSubscribedPresence room@muc.example.com [mucsub_destroy_presence]
        list [llength $::mucsub_got] [llength [mockmucsub::gone]]
    } -result {1 1}

test muc-mucsub-joined-room-destroyed-live-is-told-to-mucsub \
    {a joined room's live destruction is told to the mucsub module when we are subscribed} \
    {*}$mucsub_common -body {
        muc_join room@muc.example.com me
        c.conn feed [j presence -from room@muc.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -affiliation none -role none
                j destroy
                j status -code 110
            }
        }]
        mockmucsub::gone
    } -result {{room@muc.example.com destroyed}}

test muc-mucsub-joined-room-ban-live-is-told-to-mucsub \
    {our live ban from a joined room we are subscribed to is told as OnRoomGone banned} \
    {*}$mucsub_common -body {
        muc_join room@muc.example.com me
        c.conn feed [muc_presence from room@muc.example.com/me type unavailable \
            role none affiliation outcast codes {301}]
        mockmucsub::gone
    } -result {{room@muc.example.com banned}}

test muc-mucsub-live-kick-of-an-unsubscribed-room-tells-nobody \
    {a kick from a room we are not subscribed to is not told to the mucsub module} \
    {*}$mucsub_common -body {
        muc_join other@muc.example.com me
        c.conn feed [muc_presence from other@muc.example.com/me type unavailable \
            role none affiliation none codes {307}]
        mockmucsub::gone
    } -result {}

test muc-mucsub-config-change-is-told \
    {a config event's status codes are told as <ConfigChanged>} \
    {*}$mucsub_common -body {
        mucsub_events <ConfigChanged>
        c muc OnSubscribedConfig room@muc.example.com [j message -type groupchat \
            -from room@muc.example.com {
            j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
        }]
        dict get [lindex $::mucsub_got 0] -codes
    } -result {104}

test muc-mucsub-my-nick-is-the-subscription-nick \
    {our nick in a subscribed unjoined room is the one we subscribed with} \
    {*}$mucsub_common -body {
        mockmucsub::subscribe room@muc.example.com subnick
        list [c muc my_nick -jid room@muc.example.com] [c muc my_nick -jid other@muc.example.com]
    } -result {subnick {}}

test muc-mucsub-room-vouches-for-occupant-ids-once-asked \
    {a subscribed room's disco#info is asked on its first event, and its occupant-id feature is trusted without a join} \
    {*}$mucsub_common -body {
        c muc OnSubscribedPresence room@muc.example.com \
            [mucsub_presence room@muc.example.com/alice {-role participant -affiliation member}]
        set before [c muc TrustsOccupantId room@muc.example.com]
        muc_info_answer room@muc.example.com {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0}
        list $before [c muc TrustsOccupantId room@muc.example.com]
    } -result {0 1}

# RV26 M6: the disco#info is asked again with growing waits while we stay.
test muc-room-info-is-asked-again-with-backoff-while-we-stay \
    {a room whose disco#info keeps failing is asked again at least four times, each wait longer than the one before} \
    {*}$muc_common \
    -body {
        set saved $::tacky_muc::InfoRetryMs
        # The default waits, a thousand times shorter.
        set ::tacky_muc::InfoRetryMs [lmap ms $saved { expr {max(1, $ms / 1000)} }]
        try {
            set grows [expr {[llength $saved] >= 4 && [lsort -integer $saved] eq $saved
                && [llength [lsort -unique $saved]] == [llength $saved]}]
            c muc join -jid room@muc.example.com -nick me
            c.conn feed [muc_presence from room@muc.example.com/me self 1]
            set asked 0
            set last ""
            for {set i 0} {$i < 8} {incr i} {
                set q [muc_info_query room@muc.example.com]
                if {$q ne $last} {
                    incr asked
                    set last $q
                    c.conn feed [j iq -type error -from room@muc.example.com -id [xsearch $q -get @id] {
                        j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                    }]
                }
                muc_pass 400
            }
            list $grows [expr {$asked >= 5}]
        } finally {
            set ::tacky_muc::InfoRetryMs $saved
        }
    } -result {1 1}

# PA1 #10 (the protocol audit of 2026-11-19): XEP-0421 §7, an id is ignored
# until the room's disco#info announces the feature.
test muc-occupant-ids-wait-for-the-rooms-disco-info \
    {a room whose disco#info answered an error does not vouch for occupant ids, not even on our self-presence's; it is asked again, and its answer that lists the feature makes it vouch} \
    {*}$muc_common \
    -body {
        set saved $::tacky_muc::InfoRetryMs
        set ::tacky_muc::InfoRetryMs {20 20}
        try {
            c muc join -jid room@muc.example.com -nick me
            set q [muc_info_query room@muc.example.com]
            c.conn feed [j iq -type error -from room@muc.example.com -id [xsearch $q -get @id] {
                j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            c.conn feed [muc_presence from room@muc.example.com/me self 1 occupant occ-me]
            set before [c muc TrustsOccupantId room@muc.example.com]
            muc_pass 60
            set again [expr {[muc_info_query room@muc.example.com] ne $q}]
            muc_info_answer room@muc.example.com $::muc_features
            list $before $again [c muc TrustsOccupantId room@muc.example.com]
        } finally {
            set ::tacky_muc::InfoRetryMs $saved
        }
    } -result {0 1 1}

test muc-occupant-ids-of-a-room-without-the-feature-are-never-trusted \
    {a room whose disco#info lists no urn:xmpp:occupant-id:0 does not vouch, whatever our self-presence carries} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -occupant occ-me -features {http://jabber.org/protocol/muc}
        c muc TrustsOccupantId room@muc.example.com
    } -result 0

# -- People (tacky a937890) ---------------------------------------------------

set muc_people_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]
dict append muc_people_env -setup "\ntacky::clock freeze"

# An occupant of room@muc.example.com other than us.
proc muc_people_occupant {nick role {real ""}} {
    c.conn feed [muc_presence from room@muc.example.com/$nick self 0 \
        role $role affiliation none jid $real]
}

# {key nick group} of each person of room@muc.example.com, in order.
proc muc_people_rows {} {
    lmap p [dict get [c muc people -jid room@muc.example.com] people] {
        list [dict get $p key] [dict get $p nick] [dict get $p group]
    }
}

proc muc_people_changed {} {
    lmap e $::_emitted {
        if {[lindex $e 1] ne "<PeopleChanged>"} continue
        dict get [lrange $e 2 end] -jid
    }
}

test muc-people-ordered-by-group-then-nick {people come moderators first, then participants, visitors, those with no role yet, each by nick} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        muc_people_occupant zed moderator
        muc_people_occupant alice visitor
        muc_people_occupant carl participant
        muc_people_occupant Bob participant
        muc_people_occupant quiet ""
        set p [c muc people -jid room@muc.example.com]
        list [muc_people_rows] [dict get $p groups]
    } -result {{{nick:zed zed moderator} {nick:Bob Bob participant} {nick:carl carl participant} {nick:me me participant} {nick:alice alice visitor} {nick:quiet quiet other}} {moderator 1 participant 3 visitor 1 other 1}}

test muc-people-key-is-the-real-jid-across-a-nick-change {a person's key is their real bare JID, kept across a nick change; a second nick of one JID is the same person, in also} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        muc_people_occupant romeo participant romeo@montague.lit/garden
        set before [muc_people_rows]
        c.conn feed [j presence -from room@muc.example.com/romeo -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation none -nick romeo2 -jid romeo@montague.lit/garden
                j status -code 303
            }
        }]
        muc_people_occupant romeo2 participant romeo@montague.lit/garden
        muc_people_occupant shadow participant romeo@montague.lit/phone
        set p [lindex [dict get [c muc people -jid room@muc.example.com] people] 1]
        list $before [muc_people_rows] [dict get $p jid] [dict get $p occupant] [dict get $p present] [dict get $p also]
    } -result {{{nick:me me participant} {romeo@montague.lit romeo participant}} {{nick:me me participant} {romeo@montague.lit romeo2 participant}} romeo@montague.lit room@muc.example.com/romeo2 1 shadow}

test muc-people-carry-the-occupant-and-its-caps {a present person is the occupant, with what we may do to them; we may do nothing to ourselves} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -role moderator -affiliation owner
        muc_people_occupant bob participant bob@example.com/x
        lmap p [dict get [c muc people -jid room@muc.example.com] people] {
            list [dict get $p nick] [dict get $p self] [dict get $p role] \
                [dict get $p caps kick] [dict get $p caps revoke_voice]
        }
    } -result {{me 1 moderator 0 0} {bob 0 participant 1 1}}

# A private room's (members-only, non-anonymous) features: its members are
# asked once we are in (muc_members_answer answers them).
set muc_private_features [list {*}$::muc_features muc_membersonly muc_nonanonymous]

test muc-people-absent-members-come-last {the members the room lists who are not in it follow those who are, by JID} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -features $::muc_private_features
        muc_people_occupant romeo participant romeo@montague.lit/garden
        muc_members_answer owner {}
        muc_members_answer admin { j item -jid tybalt@capulet.lit -affiliation admin }
        muc_members_answer member {
            j item -jid romeo@montague.lit -affiliation member
            j item -jid benvolio@montague.lit -affiliation member
        }
        set p [c muc people -jid room@muc.example.com]
        set absent [lindex [dict get $p people] end]
        list [muc_people_rows] [dict get $p list] [dict get $p groups] \
            [dict get $absent affiliation] [dict get $absent present] \
            [dict get $absent occupant] [dict get $absent role]
    } -result {{{nick:me me participant} {romeo@montague.lit romeo participant} {benvolio@montague.lit {} absent} {tybalt@capulet.lit {} absent}} complete {participant 2 absent 2} admin 0 {} none}

test muc-people-field-hook {a module adds a field to every person through AddPersonField; one that fails gives ""} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -features $::muc_private_features
        muc_people_occupant romeo participant romeo@montague.lit/garden
        muc_people_occupant anon participant
        muc_members_answer owner {}
        muc_members_answer admin {}
        muc_members_answer member { j item -jid tybalt@capulet.lit -affiliation member }
        c muc AddPersonField badge [list apply {{room real} {
            if {$real eq "tybalt@capulet.lit"} { error boom }
            return "$room:$real"
        }}]
        lmap p [dict get [c muc people -jid room@muc.example.com] people] {
            dict get $p badge
        }
    } -result {room@muc.example.com: room@muc.example.com: room@muc.example.com:romeo@montague.lit {}}

test muc-people-changed-once-per-burst {a burst of presences is one <PeopleChanged>, once it is over} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        update idletasks
        set ::_emitted {}
        foreach n {a b c} { muc_people_occupant $n participant }
        set during [muc_people_changed]
        update idletasks
        set after [muc_people_changed]
        set ::_emitted {}
        c muc PeopleChanged room@muc.example.com
        update idletasks
        list $during $after [muc_people_changed]
    } -result {{} room@muc.example.com room@muc.example.com}

test muc-people-changed-on-leaving {leaving a room says its people changed, and it then has none} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        update idletasks
        set ::_emitted {}
        c.conn feed [muc_presence from room@muc.example.com/me self 1 type unavailable]
        update idletasks
        list [muc_people_changed] [c muc people -jid room@muc.example.com]
    } -result {room@muc.example.com {list none groups {} me {request_voice 0 destroy 0} people {}}}

test muc-people-room-caps {`me` is what we may do about the room itself} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        set as [dict get [c muc people -jid room@muc.example.com] me]
        c.conn feed [muc_presence from room@muc.example.com/me self 1 \
            role visitor affiliation owner]
        list $as [dict get [c muc people -jid room@muc.example.com] me]
    } -result {{request_voice 0 destroy 0} {request_voice 1 destroy 1}}

test muc-people-not-joined {a room we are not in has no people} \
    {*}$muc_people_env -body {
        c muc people -jid room@muc.example.com
    } -result {list none groups {} me {request_voice 0 destroy 0} people {}}

test muc-people-hidden-room-says-nothing {a hidden room has no people and no <PeopleChanged>} \
    {*}$muc_people_env -body {
        set ::_emitted {}
        muc_hidden_join call@muc.example.com h1
        c.conn feed [muc_presence from call@muc.example.com/bob self 0]
        update idletasks
        list [muc_people_changed] [dict get [c muc people -jid call@muc.example.com] list]
    } -result {{} none}

# -- The absent: subscribers, affiliation lists, leavers, senders (1.3.0) ----

set muc_people_sub_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res \
  -extra-setup {mockmucsub::install; mockmucsub::subscribe room@muc.example.com me} \
  -extra-cleanup {mockmucsub::uninstall}]
dict append muc_people_sub_env -setup "\ntacky::clock freeze"

# A room on ejabberd: MUC/Sub, occupant ids, semi-anonymous.
set muc_ejabberd_features [list {*}$::muc_features urn:xmpp:mucsub:0]

# {key nick group present} of each person of room@muc.example.com, in order.
proc muc_people_all {args} {
    lmap p [dict get [c muc people -jid room@muc.example.com {*}$args] people] {
        list [dict get $p key] [dict get $p nick] [dict get $p group] [dict get $p present]
    }
}

proc muc_people_entry {key args} {
    foreach p [dict get [c muc people -jid room@muc.example.com {*}$args] people] {
        if {[dict get $p key] eq $key} { return $p }
    }
    return ""
}

proc muc_people_leave {nick {codes {}} {affil none} {real ""}} {
    c.conn feed [muc_presence from room@muc.example.com/$nick self 0 type unavailable \
        role none affiliation $affil jid $real codes $codes]
}

test muc-people-lists-subscribers-not-in-the-room {in a room we are subscribed to, its subscribers who are not in it are absent people, by nick where the room names them so, never ourselves or someone here} \
    {*}$muc_people_sub_env -body {
        muc_join room@muc.example.com me -features $::muc_ejabberd_features
        muc_people_occupant alice participant
        update idletasks
        set asked [mockmucsub::answer_subscribers room@muc.example.com {
            {jid "" nick bob events {messages}}
            {jid "" nick alice events {messages}}
            {jid "" nick me events {messages}}
            {jid "" nick Carol events {messages}}
        }]
        update idletasks
        set bob [muc_people_entry nick:bob]
        list $asked [muc_people_all] [dict get $bob subscribed] [dict get $bob jid] \
            [dict get $bob affiliation] [lsort -unique [muc_people_changed]]
    } -result {1 {{nick:alice alice participant 1} {nick:me me participant 1} {nick:bob bob absent 0} {nick:Carol Carol absent 0}} 1 {} none room@muc.example.com}

test muc-people-subscribers-asked-only-where-readable {the subscriber list is asked of a MUC/Sub room we are subscribed to, not of one we are not subscribed to and do not moderate} \
    {*}$muc_people_sub_env -body {
        mockmucsub::subscribe room@muc.example.com ""
        muc_join room@muc.example.com me -features $::muc_ejabberd_features
        update idletasks
        set plain [mockmucsub::answer_subscribers room@muc.example.com {}]
        mockmucsub::subscribe other@muc.example.com me
        muc_join other@muc.example.com me -features $::muc_ejabberd_features
        update idletasks
        list $plain [mockmucsub::answer_subscribers other@muc.example.com {}]
    } -result {0 1}

test muc-people-subscriber-node-keeps-the-list {the room's subscribers node adds a subscriber to the absent and takes one away} \
    {*}$muc_people_sub_env -body {
        # Non-anonymous: the node names subscribers by real JID to anyone.
        muc_join room@muc.example.com me -features [list {*}$::muc_ejabberd_features muc_nonanonymous]
        update idletasks
        mockmucsub::answer_subscribers room@muc.example.com {}
        c muc OnSubscriberChanged room@muc.example.com dave@example.com dave 1
        set in [muc_people_all]
        c muc OnSubscriberChanged room@muc.example.com dave@example.com dave 0
        list $in [muc_people_all]
    } -result {{{nick:me me participant 1} {dave@example.com dave absent 0}} {{nick:me me participant 1}}}

test muc-people-affiliation-lists-asked-by-an-owner {an owner of an open room is shown its absent members from the affiliation lists; a plain member of a semi-anonymous room asks none} \
    {*}$muc_people_env -body {
        c.conn clear
        muc_join room@muc.example.com me
        update idletasks
        set member [llength [lmap st [c.conn get_written] {
            if {[xsearch $st query -ns http://jabber.org/protocol/muc#admin] eq ""} continue
            set st
        }]]
        muc_join own@muc.example.com me -affiliation owner -role moderator
        update idletasks
        foreach {affil script} {
            owner {}
            admin { j item -jid tybalt@capulet.lit -affiliation admin -nick Tybalt }
            member { j item -jid benvolio@montague.lit -affiliation member }
        } {
            foreach st [c.conn get_written] {
                if {[xsearch $st -get @to] eq "own@muc.example.com"
                        && [xsearch $st query -ns http://jabber.org/protocol/muc#admin item -get @affiliation] eq $affil} {
                    set q $st
                }
            }
            c.conn feed [j iq -type result -from own@muc.example.com -id [xsearch $q -get @id] \
                [list j query -ns http://jabber.org/protocol/muc#admin $script]]
        }
        update idletasks
        set p [dict get [c muc people -jid own@muc.example.com] people]
        list $member [lmap x $p { list [dict get $x key] [dict get $x nick] [dict get $x affiliation] [dict get $x group] }]
    } -result {0 {{nick:me me owner moderator} {benvolio@montague.lit {} member absent} {tybalt@capulet.lit Tybalt admin absent}}}

test muc-people-a-leave-waits-its-grace {someone who leaves is still present, and nothing is told, until the grace is over; a member is absent then, anyone else gone} \
    {*}$muc_people_env -body {
        c muc SetPeopleTimes 60 60000
        # Non-anonymous: the room shows us juliet's real JID.
        muc_join room@muc.example.com me -features [list {*}$::muc_features muc_nonanonymous]
        muc_people_occupant romeo participant
        c.conn feed [muc_presence from room@muc.example.com/juliet self 0 \
            role participant affiliation member jid juliet@capulet.lit/balcony]
        update idletasks
        set ::_emitted {}
        muc_people_leave romeo
        muc_people_leave juliet {} member juliet@capulet.lit/balcony
        update idletasks
        set during [list [muc_people_all] [muc_people_changed]]
        muc_pass 120
        update idletasks
        list $during [muc_people_all] [lsort -unique [muc_people_changed]]
    } -result {{{{juliet@capulet.lit juliet participant 1} {nick:me me participant 1} {nick:romeo romeo participant 1}} {}} {{nick:me me participant 1} {juliet@capulet.lit juliet absent 0}} room@muc.example.com}

test muc-people-a-flap-is-no-change {an occupant who leaves and is back within the grace changes nothing} \
    {*}$muc_people_env -body {
        c muc SetPeopleTimes 60 60000
        muc_join room@muc.example.com me
        muc_people_occupant romeo participant
        update idletasks
        set ::_emitted {}
        muc_people_leave romeo
        update idletasks
        set gone [muc_people_changed]
        muc_people_occupant romeo participant
        muc_pass 120
        update idletasks
        list $gone [muc_people_all] [llength [muc_people_changed]]
    } -result {{} {{nick:me me participant 1} {nick:romeo romeo participant 1}} 1}

test muc-people-a-kick-is-told-at-once {a kick, ban or nick change is no plain leave: no grace} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        muc_people_occupant romeo participant
        update idletasks
        set ::_emitted {}
        muc_people_leave romeo 307
        update idletasks
        list [muc_people_all] [muc_people_changed]
    } -result {{{nick:me me participant 1}} room@muc.example.com}

test muc-people-a-lost-stay-keeps-its-occupants {after a fresh stream puts us out of a room, those who were in it are listed as present until we are in again} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        muc_people_occupant romeo participant
        muc_people_occupant juliet participant
        c muc OnFreshStream
        update idletasks
        set out [list [c muc is_joined -jid room@muc.example.com] [muc_people_all]]
        muc_join room@muc.example.com me
        muc_people_occupant juliet participant
        update idletasks
        list $out [muc_people_all]
    } -result {{0 {{nick:juliet juliet participant 1} {nick:romeo romeo participant 1}}} {{nick:juliet juliet participant 1} {nick:me me participant 1}}}

test muc-people-our-own-leave-keeps-no-one {a room we left ourselves lists no one who was in it} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        muc_people_occupant romeo participant
        c muc leave -jid room@muc.example.com
        c.conn feed [muc_presence from room@muc.example.com/me self 1 type unavailable]
        update idletasks
        dict get [c muc people -jid room@muc.example.com] people
    } -result {}

# A groupchat message of $nick in room@muc.example.com, with occupant id $occ.
proc muc_people_said {nick occ body id} {
    c.conn feed [j message -type groupchat -from room@muc.example.com/$nick -id $id {
        j body -body $body
        if {$occ ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
        j stanza-id -ns urn:xmpp:sid:0 -by room@muc.example.com -id s-$id
    }]
}

test muc-people-senders-where-no-list-is-read {a room with no list we may read lists its recent senders from the archive, each once, with the occupant id the room vouches for, never ourselves or someone here} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -occupant OME
        muc_people_occupant alice participant
        muc_people_said bob OB "hello" m1
        muc_people_said bob OB "again" m2
        muc_people_said alice OA "hi" m3
        muc_people_said me OME "mine" m4
        muc_people_said zoe "" "hey" m5
        update idletasks
        set bob [muc_people_entry occ:OB]
        list [muc_people_all] [dict get $bob nick] [dict get $bob sender] [dict get $bob occupant_id]
    } -result {{{nick:alice alice participant 1} {occ:OME me participant 1} {occ:OB bob absent 0} {nick:zoe zoe absent 0}} bob 1 OB}

test muc-people-senders-are-read-again-only-when-a-row-is-stored \
    {the recent senders are read once and kept until a row is stored in the room's chat (RV26 L14): a row gone behind the store's back is still a sender until the next message, which brings the archive's senders afresh} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -occupant OME
        muc_people_said bob OB "hello" m1
        update idletasks
        set first [muc_people_all]
        [[c store] db] eval {DELETE FROM chat_message WHERE chat_jid = 'room@muc.example.com?join'}
        set kept [muc_people_all]
        muc_people_said zoe "" "hey" m2
        update idletasks
        list $first $kept [muc_people_all]
    } -result {{{occ:OME me participant 1} {occ:OB bob absent 0}} {{occ:OME me participant 1} {occ:OB bob absent 0}} {{occ:OME me participant 1} {nick:zoe zoe absent 0}}}

test muc-people-senders-on-ask {`senders` adds the recent senders even where a list was read; without it a room whose subscribers are known lists them alone} \
    {*}$muc_people_sub_env -body {
        muc_join room@muc.example.com me -features $::muc_ejabberd_features
        update idletasks
        mockmucsub::answer_subscribers room@muc.example.com {{jid "" nick bob events {messages}}}
        muc_people_said zoe "" "hey" m1
        update idletasks
        list [muc_people_all] [muc_people_all -senders 1]
    } -result {{{nick:me me participant 1} {nick:bob bob absent 0}} {{nick:me me participant 1} {nick:bob bob absent 0} {nick:zoe zoe absent 0}}}

test muc-people-senders-ids-only-where-vouched {a room that does not vouch for occupant ids gives its senders by nick alone} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -features {http://jabber.org/protocol/muc urn:xmpp:sid:0}
        muc_people_said bob OB "hello" m1
        update idletasks
        set bob [muc_people_entry nick:bob]
        list [muc_people_all] [dict get $bob occupant_id]
    } -result {{{nick:me me participant 1} {nick:bob bob absent 0}} {}}

test muc-people-absent-keep-their-hats-and-id {a member seen leaving keeps the nick, occupant id and hats they had, kept in the account's store} \
    {*}$muc_people_env -body {
        c muc SetPeopleTimes 0 60000
        muc_join room@muc.example.com me -features [list {*}$::muc_features urn:xmpp:hats:0]
        c.conn feed [j presence -from room@muc.example.com/romeo {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id OR
            j hats -ns urn:xmpp:hats:0 { j hat -uri urn:h:host -title Host -hue 120 }
            j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
        }]
        c.conn feed [j presence -from room@muc.example.com/romeo -type unavailable {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id OR
            j x -ns http://jabber.org/protocol/muc#user { j item -role none -affiliation member }
        }]
        update idletasks
        set r [muc_people_entry occ:OR]
        set stored [[c store] module_get_text [c account_id] muc_people room@muc.example.com]
        list [dict get $r nick] [dict get $r occupant_id] [dict get $r affiliation] \
            [dict get $r hats] [dict exists $stored occ:OR]
    } -result {romeo OR member {{uri urn:h:host title Host hue 120}} 1}

test muc-people-one-person-by-occupant-id {two occupants with one occupant id the room vouches for are one person, the other nick in also} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        c.conn feed [muc_presence from room@muc.example.com/romeo self 0 role participant affiliation none occupant OR]
        c.conn feed [muc_presence from room@muc.example.com/romeo-phone self 0 role participant affiliation none occupant OR]
        set r [muc_people_entry occ:OR]
        list [muc_people_all] [dict get $r also]
    } -result {{{nick:me me participant 1} {occ:OR romeo participant 1}} romeo-phone}

# RV26 M5: what the absent roster keeps, and when it goes.
proc muc_people_stored {room} {
    [c store] module_get_text [c account_id] muc_people $room
}

test muc-people-real-jids-go-when-we-lose-admin \
    {in a semi-anonymous room, the real JIDs the affiliation lists gave us as its owner go from the absent, in memory and in the store, once we are a plain member: one with a nick stays by nick, one with nothing else goes} \
    {*}$muc_people_env -body {
        muc_join own@muc.example.com me -affiliation owner -role moderator
        c muc AbsentPut own@muc.example.com {jid tybalt@capulet.lit nick Tybalt affiliation admin}
        c muc AbsentPut own@muc.example.com {jid benvolio@montague.lit affiliation member}
        update idletasks
        set before [lmap x [dict get [c muc people -jid own@muc.example.com] people] { dict get $x key }]
        c.conn feed [muc_presence from own@muc.example.com/me self 1 role participant affiliation member]
        set after [lmap x [dict get [c muc people -jid own@muc.example.com] people] {
            list [dict get $x key] [dict get $x jid] }]
        update idletasks
        set stored [muc_people_stored own@muc.example.com]
        list $before $after [string match *@* $stored] [dict keys $stored]
    } -result {{nick:me benvolio@montague.lit tybalt@capulet.lit} {{nick:me {}} {nick:Tybalt {}}} 0 nick:Tybalt}

test muc-people-real-jids-stay-in-a-non-anonymous-room \
    {a non-anonymous room shows everyone the real JIDs, so a member there keeps the JIDs its absent were learnt by} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -features [list {*}$::muc_features muc_nonanonymous]
        c muc AbsentPut room@muc.example.com {jid tybalt@capulet.lit nick Tybalt affiliation admin}
        lmap x [dict get [c muc people -jid room@muc.example.com] people] { dict get $x key }
    } -result {nick:me tybalt@capulet.lit}

test muc-people-real-jids-go-when-the-lists-are-refused \
    {an owner whose three affiliation lists the semi-anonymous room refuses keeps no real JID of its absent} \
    {*}$muc_people_env -body {
        muc_join own@muc.example.com me -affiliation owner -role moderator
        c muc AbsentPut own@muc.example.com {jid tybalt@capulet.lit nick Tybalt affiliation admin}
        c.conn clear
        update idletasks
        foreach st [c.conn get_written] {
            if {[xsearch $st -get @to] ne "own@muc.example.com"
                    || [xsearch $st query -ns http://jabber.org/protocol/muc#admin] eq ""} continue
            c.conn feed [j iq -type error -from own@muc.example.com -id [xsearch $st -get @id] {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
        dict keys [c muc AbsentOf own@muc.example.com]
    } -result nick:Tybalt

test muc-people-forgotten-when-the-room-is-destroyed-or-unbookmarked \
    {a destroyed room's absent leave memory and the store, and so do those of a room whose bookmark is removed with it left} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        muc_join other@muc.example.com me
        foreach r {room@muc.example.com other@muc.example.com} {
            c muc AbsentPut $r {jid tybalt@capulet.lit nick Tybalt affiliation member}
        }
        update idletasks
        set before [list [dict size [muc_people_stored room@muc.example.com]] \
            [dict size [muc_people_stored other@muc.example.com]]]
        c.conn feed [j presence -from room@muc.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation none
                j destroy
                j status -code 110
            }
        }]
        c bookmarks remove -jid other@muc.example.com
        update idletasks
        list $before [muc_people_stored room@muc.example.com] [dict size [c muc AbsentOf room@muc.example.com]] \
            [muc_people_stored other@muc.example.com] [dict size [c muc AbsentOf other@muc.example.com]]
    } -result {{1 1} {} 0 {} 0}

test muc-people-an-absent-member-under-a-hidden-nick-is-the-one-here \
    {an absent member known by real JID whose nick is that of someone here whose JID the room hides is that person, listed once} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        c muc AbsentPut room@muc.example.com {jid alice@example.com nick Alice affiliation member}
        muc_people_occupant Alice participant
        lmap x [dict get [c muc people -jid room@muc.example.com] people] {
            list [dict get $x nick] [dict get $x present]
        }
    } -result {{Alice 1} {me 1}}

# The user, 2026-11-24: a MUC/Sub room's offline members were shown by
# address alone, though the roster names them and the subscribers list
# gives each a nick. An absent person's `name` is the roster's name, else
# their nick, else the nick they publish or carried (XEP-0172), else their
# vCard's; "" for none. The absent are sorted by it.
test muc-people-absent-name-roster-then-nick-then-pep \
    {an absent person's name is the roster's name for their JID, else their room nick, else their published or carried nick, else ""; the absent sort by it} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -features $::muc_private_features
        [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] \
            bmt@another.im -name "Boris M" -subscription both]]
        c nick Heard msg@another.im "Masha"
        c muc AbsentPut room@muc.example.com {jid bmt@another.im nick bmt subscribed 1}
        c muc AbsentPut room@muc.example.com {jid assfg@another.im nick Zoe subscribed 1}
        c muc AbsentPut room@muc.example.com {jid msg@another.im subscribed 1}
        c muc AbsentPut room@muc.example.com {jid heltaskelta@narayana.im affiliation member}
        lmap x [dict get [c muc people -jid room@muc.example.com] people] {
            if {[dict get $x present]} continue
            list [dict get $x jid] [dict get $x nick] [dict get $x name]
        }
    } -result {{bmt@another.im bmt {Boris M}} {heltaskelta@narayana.im {} {}} {msg@another.im {} Masha} {assfg@another.im Zoe Zoe}}

test muc-people-a-failing-unavailable-emit-silences-nothing \
    {an <Unavailable> whose emit fails during a leave's grace leaves <PeopleChanged> working for the next presence (RV26 L12)} \
    {*}$muc_people_env -body {
        c muc SetPeopleTimes 60000 60000
        muc_join room@muc.example.com me
        muc_people_occupant romeo participant
        update idletasks
        # The host's emit fails on it (a field the wire cannot convert).
        rename ::tacky ::muc_l12_tacky
        proc ::tacky {sub args} {
            if {$sub eq "emit" && [lindex $args 1] eq "<Unavailable>"} { error "cannot convert" }
            tailcall ::muc_l12_tacky $sub {*}$args
        }
        try {
            catch {muc_people_leave romeo}
        } finally {
            rename ::tacky ""
            rename ::muc_l12_tacky ::tacky
        }
        update idletasks
        set ::_emitted {}
        muc_people_occupant juliet participant
        update idletasks
        muc_people_changed
    } -result room@muc.example.com

# RV18 M6: one known by nick alone ages out.
test muc-people-someone-known-by-nick-alone-ages-out \
    {an absent entry with neither real JID nor occupant id not seen for 30 days is dropped, from the store too; one seen since, and one with a JID or an id however old, stay} \
    {*}$muc_people_env -body {
        set old [expr {[clock seconds] - 31 * 86400}]
        set stored [dict create \
            nick:ghost [dict create jid "" nick ghost occupant_id "" affiliation member subscribed 0 hats {} seen $old] \
            nick:fresh [dict create jid "" nick fresh occupant_id "" affiliation member subscribed 0 hats {} seen [clock seconds]] \
            nick:legacy [dict create jid "" nick legacy occupant_id "" affiliation member subscribed 0 hats {}] \
            occ:O1 [dict create jid "" nick idd occupant_id O1 affiliation member subscribed 0 hats {} seen $old] \
            tybalt@capulet.lit [dict create jid tybalt@capulet.lit nick Tybalt occupant_id "" affiliation member subscribed 0 hats {} seen $old]]
        [c store] commit [list [::tacky::core::storage::op_module_put_text \
            [c account_id] muc_people room@muc.example.com $stored]]
        muc_join room@muc.example.com me -features [list {*}$::muc_features muc_nonanonymous]
        set keys [lsort [lmap x [dict get [c muc people -jid room@muc.example.com] people] { dict get $x key }]]
        update idletasks
        list $keys [lsort [dict keys [muc_people_stored room@muc.example.com]]]
    } -result {{nick:fresh nick:legacy nick:me occ:O1 tybalt@capulet.lit} {nick:fresh nick:legacy occ:O1 tybalt@capulet.lit}}

test muc-people-a-leave-is-a-sighting \
    {a member known by nick alone seen leaving again is seen then: the age counts from the last leave} \
    {*}$muc_people_env -body {
        c muc SetPeopleTimes 0 60000
        set stored [dict create nick:ghost [dict create jid "" nick ghost occupant_id "" \
            affiliation member subscribed 0 hats {} seen [expr {[clock seconds] - 29 * 86400}]]]
        [c store] commit [list [::tacky::core::storage::op_module_put_text \
            [c account_id] muc_people room@muc.example.com $stored]]
        muc_join room@muc.example.com me
        muc_people_occupant ghost participant
        muc_people_leave ghost {} member
        update idletasks
        expr {[clock seconds] - [dict get [muc_people_stored room@muc.example.com] nick:ghost seen] < 60}
    } -result 1

# Issue 74: ejabberd keeps a MUC/Sub subscription's own nick when its
# occupant changes theirs, and the room's subscriber list names them under
# the old one: in a room that hides real JIDs, the old nick was listed as
# someone absent beside them. A subscriber by nick alone under an
# occupant's nick is that occupant (ejabberd lets no one else hold a
# subscriber's nick), linked by the occupant id the room vouches for.
proc muc_people_occ {nick occ args} {
    c.conn feed [muc_presence from room@muc.example.com/$nick self 0 \
        role participant affiliation none occupant $occ {*}$args]
}

proc muc_people_renamed {old new occ} {
    c.conn feed [j presence -from room@muc.example.com/$old -type unavailable {
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation none -nick $new
            j status -code 303
        }
    }]
    muc_people_occ $new $occ
}

test muc-people-a-renamed-subscriber-is-one-person \
    {issue 74: an occupant who changes nick while subscribed under the old one is one person, present under the new nick; no absent row under the old one, nor after the room lists the subscription again} \
    {*}$muc_people_sub_env -body {
        muc_join room@muc.example.com me -features $::muc_ejabberd_features
        muc_people_occ Max occ-max
        update idletasks
        mockmucsub::answer_subscribers room@muc.example.com {{jid "" nick Max events {messages}}}
        update idletasks
        muc_people_renamed Max Maxx occ-max
        update idletasks
        set after [muc_people_all]
        # The room names the subscription Max again (its subscribers node).
        c muc OnSubscriberChanged room@muc.example.com "" Max 1
        list $after [muc_people_all] [dict keys [c muc AbsentOf room@muc.example.com]]
    } -result {{{occ:occ-max Maxx participant 1} {nick:me me participant 1}} {{occ:occ-max Maxx participant 1} {nick:me me participant 1}} occ:occ-max}

test muc-people-links-a-subscriber-seen-under-an-occupants-nick \
    {issue 74: a read of the people while the subscriber is here under the subscription's nick links them by occupant id, so a nick change this device did not see still shows one person} \
    {*}$muc_people_sub_env -body {
        muc_join room@muc.example.com me -features $::muc_ejabberd_features
        muc_people_occ Max occ-max
        update idletasks
        mockmucsub::answer_subscribers room@muc.example.com {{jid "" nick Max events {messages}}}
        update idletasks
        set before [muc_people_all]
        set keys [dict keys [c muc AbsentOf room@muc.example.com]]
        # Gone and back under another nick, unseen: the room's roster now.
        c.conn feed [muc_presence from room@muc.example.com/Max self 0 \
            role participant affiliation none occupant occ-max type unavailable codes 307]
        muc_people_occ Maxx occ-max
        update idletasks
        list $before $keys [muc_people_all]
    } -result {{{occ:occ-max Max participant 1} {nick:me me participant 1}} occ:occ-max {{occ:occ-max Maxx participant 1} {nick:me me participant 1}}}

test muc-people-different-people-stay-apart \
    {issue 74: a subscriber by nick alone is not merged with someone of another nick, nor where the room vouches for no occupant ids} \
    {*}$muc_people_sub_env -body {
        muc_join room@muc.example.com me -features $::muc_ejabberd_features
        muc_people_occ Maxx occ-other
        update idletasks
        mockmucsub::answer_subscribers room@muc.example.com {{jid "" nick Max events {messages}}}
        update idletasks
        set one [muc_people_all]
        # No XEP-0421 in the room: a nick change links nothing.
        mockmucsub::subscribe plain@muc.example.com me
        muc_join plain@muc.example.com me -features {http://jabber.org/protocol/muc urn:xmpp:mucsub:0}
        c.conn feed [muc_presence from plain@muc.example.com/Max self 0 \
            role participant affiliation none occupant occ-max]
        update idletasks
        mockmucsub::answer_subscribers plain@muc.example.com {{jid "" nick Max events {messages}}}
        c.conn feed [j presence -from plain@muc.example.com/Max -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation none -nick Maxx
                j status -code 303
            }
        }]
        c.conn feed [muc_presence from plain@muc.example.com/Maxx self 0 \
            role participant affiliation none occupant occ-max]
        update idletasks
        list $one [lmap p [dict get [c muc people -jid plain@muc.example.com] people] {
            list [dict get $p nick] [dict get $p present]
        }]
    } -result {{{occ:occ-other Maxx participant 1} {nick:me me participant 1} {nick:Max Max absent 0}} {{Maxx 1} {me 1} {Max 0}}}

# interop#88 bug 3, the own-rename half of issue 74: our subscription, which
# a room that hides real JIDs lists by nick alone, is us under our new nick
# after a nick change of ours; it was listed as someone absent under the
# old one, one person too many.
test muc-people-our-own-rename-leaves-no-ghost \
    {interop#88 bug 3: after a nick change of ours in a room that hides real JIDs, our subscription under the old nick is no absent person, nor once the room lists the subscription under the new nick} \
    {*}$muc_people_sub_env -body {
        muc_join room@muc.example.com me -features {http://jabber.org/protocol/muc urn:xmpp:mucsub:0}
        update idletasks
        mockmucsub::answer_subscribers room@muc.example.com \
            {{jid "" nick me events {messages}} {jid "" nick Max events {messages}}}
        update idletasks
        set before [muc_people_all]
        c.conn feed [j presence -from room@muc.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -nick me2
                j status -code 303
                j status -code 110
            }
        }]
        c.conn feed [muc_presence from room@muc.example.com/me2]
        update idletasks
        set after [muc_people_all]
        # The room names the moved subscription (its subscribers node).
        c muc OnSubscriberChanged room@muc.example.com "" me2 1
        list $before $after [muc_people_all] [lsort [dict keys [c muc AbsentOf room@muc.example.com]]]
    } -result {{{nick:me me participant 1} {nick:Max Max absent 0}} {{nick:me2 me2 participant 1} {nick:Max Max absent 0}} {{nick:me2 me2 participant 1} {nick:Max Max absent 0}} {nick:Max nick:me2}}

# -- The absent's caps and when they left (1.3.0) ----------------------------

# {ban grant_membership revoke_membership make_member make_admin make_owner
#  kick make_moderator revoke_moderator unsubscribe} of the person under $key.
proc muc_people_caps {key} {
    set caps [dict get [muc_people_entry $key] caps]
    lmap k {ban grant_membership revoke_membership make_member make_admin make_owner
            kick make_moderator revoke_moderator unsubscribe} { dict get $caps $k }
}

test muc-people-absent-caps-for-an-owner {an owner may ban, unmake or promote an absent member or admin the lists name by JID, and move no role} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -role moderator -affiliation owner \
            -features $::muc_private_features
        muc_members_answer owner { j item -jid paris@verona.lit -affiliation owner }
        muc_members_answer admin { j item -jid tybalt@capulet.lit -affiliation admin }
        muc_members_answer member { j item -jid benvolio@montague.lit -affiliation member }
        list [muc_people_caps benvolio@montague.lit] [muc_people_caps tybalt@capulet.lit] \
            [muc_people_caps paris@verona.lit]
    } -result {{1 0 1 0 1 1 0 0 0 0} {1 0 0 1 0 1 0 0 0 0} {0 0 0 1 1 0 0 0 0 0}}

test muc-people-absent-caps-for-an-admin {an admin may ban or unmake an absent member, nothing of an admin, and never make admins or owners} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -role moderator -affiliation admin \
            -features $::muc_private_features
        muc_members_answer owner {}
        muc_members_answer admin { j item -jid tybalt@capulet.lit -affiliation admin }
        muc_members_answer member { j item -jid benvolio@montague.lit -affiliation member }
        list [muc_people_caps benvolio@montague.lit] [muc_people_caps tybalt@capulet.lit]
    } -result {{1 0 1 0 0 0 0 0 0 0} {0 0 0 0 0 0 0 0 0 0}}

test muc-people-absent-caps-for-a-member {a plain member may do nothing to the absent} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -features $::muc_private_features
        muc_members_answer owner {}
        muc_members_answer admin {}
        muc_members_answer member { j item -jid benvolio@montague.lit -affiliation member }
        muc_people_caps benvolio@montague.lit
    } -result {0 0 0 0 0 0 0 0 0 0}

test muc-occupant-caps-owner-lists {an owner may make an occupant with a JID an admin or owner, or a member of an admin, and unmake a lesser moderator; nothing by affiliation without a JID} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me -role moderator -affiliation owner
        c.conn feed [muc_presence from room@muc.example.com/tybalt \
            role moderator affiliation admin self 0 jid tybalt@capulet.lit/sword]
        c.conn feed [muc_presence from room@muc.example.com/mercutio \
            role moderator affiliation member self 0 jid mercutio@verona.lit/wit]
        c.conn feed [muc_presence from room@muc.example.com/hidden \
            role participant affiliation none self 0]
        set out {}
        foreach nick {tybalt mercutio hidden} {
            set caps [dict get [c muc occupant -jid room@muc.example.com -nick $nick] caps]
            lappend out [lmap k {make_member make_admin make_owner revoke_moderator kick} {
                dict get $caps $k
            }]
        }
        set out
    } -result {{1 0 1 0 0} {0 1 1 1 1} {0 0 0 0 1}}

test muc-people-absent-left-is-when-seen-leaving {an absent member seen leaving says when; one the lists name alone does not} \
    {*}$muc_people_env -body {
        c muc SetPeopleTimes 0 60000
        muc_join room@muc.example.com me -role moderator -affiliation owner \
            -features $::muc_private_features
        muc_members_answer owner {}
        muc_members_answer admin {}
        muc_members_answer member { j item -jid benvolio@montague.lit -affiliation member }
        c.conn feed [muc_presence from room@muc.example.com/juliet self 0 \
            role participant affiliation member jid juliet@capulet.lit/balcony]
        muc_people_leave juliet {} member juliet@capulet.lit/balcony
        update idletasks
        set juliet [muc_people_entry juliet@capulet.lit]
        set benvolio [muc_people_entry benvolio@montague.lit]
        list [expr {[clock seconds] - [dict get $juliet left] < 60}] [dict exists $benvolio left] \
            [expr {[dict get [muc_people_stored room@muc.example.com] juliet@capulet.lit left] > 0}]
    } -result {1 0 1}

test muc-people-subscriber-caps-unsubscribe {an owner moderating a MUC/Sub room may unsubscribe an absent subscriber the room names by JID (and ban or promote them); a plain member may do nothing} \
    {*}$muc_people_sub_env -body {
        muc_join room@muc.example.com me -role moderator -affiliation owner \
            -features [list {*}$::muc_ejabberd_features muc_nonanonymous]
        update idletasks
        mockmucsub::answer_subscribers room@muc.example.com {
            {jid dave@example.com nick dave events {messages}}
        }
        update idletasks
        set asOwner [muc_people_caps dave@example.com]
        mockmucsub::subscribe other@muc.example.com me
        muc_join other@muc.example.com me -features [list {*}$::muc_ejabberd_features muc_nonanonymous]
        update idletasks
        mockmucsub::answer_subscribers other@muc.example.com {
            {jid dave@example.com nick dave events {messages}}
        }
        update idletasks
        set plain [lmap p [dict get [c muc people -jid other@muc.example.com] people] {
            if {[dict get $p key] ne "dave@example.com"} continue
            lmap k {ban grant_membership make_owner unsubscribe} { dict get $p caps $k }
        }]
        list $asOwner $plain
    } -result {{1 1 0 0 1 1 0 0 0 1} {{0 0 0 0}}}

# -- person: who sent a message, as one of the room's people ----------------

# An occupant of room@muc.example.com with an occupant id, come or gone.
proc muc_person_occupant {nick real occ {type ""}} {
    c.conn feed [muc_presence from room@muc.example.com/$nick self 0 \
        role [expr {$type eq "unavailable" ? "none" : "participant"}] \
        affiliation none jid $real occupant $occ type $type]
}

# {key nick jid present affiliation} of who wrote as $nick with $occId.
proc muc_person {nick {occId ""}} {
    set p [c muc person -jid room@muc.example.com \
        -occupant room@muc.example.com/$nick -occupant_id $occId]
    list [dict get $p key] [dict get $p nick] [dict get $p jid] \
        [dict get $p present] [dict get $p affiliation]
}

test muc-person-present {a sender still in the room is their person there, occupant, caps and group included} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -role moderator -affiliation owner
        muc_person_occupant romeo romeo@montague.lit/garden occ-r
        set p [c muc person -jid room@muc.example.com -occupant room@muc.example.com/romeo]
        list [muc_person romeo occ-r] [muc_person romeo] [dict get $p occupant] \
            [dict get $p group] [dict get $p caps kick] [dict get $p self] [dict get $p occupant_id]
    } -result {{romeo@montague.lit romeo romeo@montague.lit 1 none} {romeo@montague.lit romeo romeo@montague.lit 1 none} room@muc.example.com/romeo participant 1 0 occ-r}

test muc-person-left {a sender who left is known by the occupant id the room vouched for, their affiliation the member list's; without the id they are a nick} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -features $::muc_private_features
        muc_person_occupant romeo romeo@montague.lit/garden occ-r
        muc_person_occupant romeo romeo@montague.lit/garden occ-r unavailable
        set out [list [muc_person romeo occ-r] [muc_person romeo]]
        muc_members_answer owner {}
        muc_members_answer admin {}
        muc_members_answer member { j item -jid romeo@montague.lit -affiliation member }
        lappend out [muc_person romeo occ-r]
    } -result {{romeo@montague.lit romeo romeo@montague.lit 0 none} {nick:romeo romeo {} 0 none} {romeo@montague.lit romeo romeo@montague.lit 0 member}}

test muc-person-renamed {a sender now under another nick is found by their occupant id, under the nick they have now} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        muc_person_occupant romeo romeo@montague.lit/garden occ-r
        muc_person_occupant romeo romeo@montague.lit/garden occ-r unavailable
        muc_person_occupant romeo2 romeo@montague.lit/garden occ-r
        muc_person romeo occ-r
    } -result {romeo@montague.lit romeo2 romeo@montague.lit 1 none}

test muc-person-nick-taken {a nick someone else has since taken is not the sender's: they come back absent, as themselves} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        muc_person_occupant romeo romeo@montague.lit/garden occ-r
        muc_person_occupant romeo romeo@montague.lit/garden occ-r unavailable
        muc_person_occupant romeo mercutio@montague.lit/x occ-m
        list [muc_person romeo occ-r] [muc_person romeo occ-m]
    } -result {{romeo@montague.lit romeo romeo@montague.lit 0 none} {mercutio@montague.lit romeo mercutio@montague.lit 1 none}}

test muc-person-anonymous {a sender the room never named is a nick; where the room does not vouch for occupant ids, the id on the message matches nobody and the nick decides} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -features {http://jabber.org/protocol/muc}
        muc_person_occupant romeo "" occ-r
        list [muc_person romeo occ-r] [muc_person romeo other-id] [muc_person ghost]
    } -result {{nick:romeo romeo {} 1 none} {nick:romeo romeo {} 1 none} {nick:ghost ghost {} 0 none}}

test muc-person-numeric-nick {a nick that reads as a number is the nick, found among the room's occupants: 007 is not 7, NaN no error} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me -features {http://jabber.org/protocol/muc}
        set nicks {007 0x10 1e5 0b101 0o7 NaN 1.50}
        foreach n $nicks { muc_person_occupant $n "" "" }
        lmap n $nicks { muc_person $n }
    } -result {{nick:007 007 {} 1 none} {nick:0x10 0x10 {} 1 none} {nick:1e5 1e5 {} 1 none} {nick:0b101 0b101 {} 1 none} {nick:0o7 0o7 {} 1 none} {nick:NaN NaN {} 1 none} {nick:1.50 1.50 {} 1 none}}

test muc-people-numeric-occupant-id {an occupant id that reads as a number keys its person as written} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        muc_person_occupant romeo "" 0x10
        muc_person_occupant juliet "" 007
        lsort [lmap p [dict get [c muc people -jid room@muc.example.com] people] {
            if {[dict get $p nick] ni {romeo juliet}} continue
            dict get $p key
        }]
    } -result {occ:007 occ:0x10}

test muc-person-not-joined {a room we are not in (left, or never joined) still names its senders from what is on file, all absent} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        muc_person_occupant romeo romeo@montague.lit/garden occ-r
        c.conn feed [muc_presence from room@muc.example.com/me self 1 type unavailable]
        set out [list [c muc is_joined -jid room@muc.example.com] [muc_person romeo occ-r] [muc_person ghost]]
        c muc OnDisconnect
        lappend out [muc_person romeo occ-r] \
            [[c store] module_get_text [c account_id] muc_occupant {room@muc.example.com occ-r}]
    } -result {0 {romeo@montague.lit romeo romeo@montague.lit 0 none} {nick:ghost ghost {} 0 none} {romeo@montague.lit romeo romeo@montague.lit 0 none} romeo@montague.lit}

test muc-person-first-word-stands {an occupant id the room later says is someone else keeps the JID it was first vouched for} \
    {*}$muc_people_env -body {
        muc_join room@muc.example.com me
        muc_person_occupant romeo romeo@montague.lit/garden occ-r
        muc_person_occupant romeo romeo@montague.lit/garden occ-r unavailable
        muc_person_occupant tybalt tybalt@capulet.lit/x occ-r
        muc_person_occupant tybalt tybalt@capulet.lit/x occ-r unavailable
        muc_person romeo occ-r
    } -result {romeo@montague.lit romeo romeo@montague.lit 0 none}

# -- Joins and nicks against real servers' answers (since 1.2.8) --------------
#
# What Prosody 13 and ejabberd 26.09 send (tests/integration/
# test_muc_server_joins.tcl) and what the MUC fuzzer (tests/client/
# muc_fuzz.tcl) found the client making of it.

# The last join presence (with the muc <x/>) written to $to.
proc muc_join_presence_to {to} {
    set found ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq $to
                && [xsearch $st x -ns http://jabber.org/protocol/muc] ne ""} {
            set found $st
        }
    }
    return $found
}

# Presences written to $room/... since the last clear: {to hasX show} each.
proc muc_room_presences {room} {
    set out {}
    foreach st [c.conn get_written] {
        if {[dict get $st tag] ne "presence"} continue
        set to [xsearch $st -get @to]
        if {[jid bare $to] ne $room} continue
        lappend out [list $to [expr {[xsearch $st x -ns http://jabber.org/protocol/muc] ne ""}] \
            [xsearch $st show -get body]]
    }
    return $out
}

# A refusal of a presence to $room/$nick, with the id it answers.
proc muc_refusal {room nick id cond {type cancel}} {
    j presence -from $room/$nick -type error -id $id {
        j x -ns http://jabber.org/protocol/muc
        j error -type $type { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }
}

# Every muc event of $names, in order, as {event nick ...} lists.
proc muc_watch_events {names} {
    set ::evlog {}
    foreach e $names {
        tacky listen muc $e [list apply {{e ev} {
            lappend ::evlog [list $e [dict getdef $ev -nick ""] [dict getdef $ev -failed 0]]
        }} $e]
    }
}

test muc-join-a-stale-self-presence-is-no-answer \
    {joining as me2, a self-presence under me (an earlier join's, late) does not complete the join; me2's does} \
    {*}$muc_common \
    -body {
        set ::got {}
        c muc join -jid room@muc.example.com -nick me2 \
            -command [list apply {{r} { lappend ::got [dict get $r nick] }}]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        set before [list [c muc is_joined -jid room@muc.example.com] $::got]
        c.conn feed [muc_presence from room@muc.example.com/me2 self 1]
        list $before [c muc is_joined -jid room@muc.example.com] $::got \
            [c muc my_nick -jid room@muc.example.com]
    } -result {{0 {}} 1 me2 me2}

test muc-join-a-rewritten-nick-still-answers \
    {joining as me, a self-presence under another nick with 210 (the room's choice) completes the join} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick Me
        c.conn feed [muc_presence from room@muc.example.com/me self 1 codes 210]
        list [c muc is_joined -jid room@muc.example.com] [c muc my_nick -jid room@muc.example.com]
    } -result {1 me}

test muc-join-a-stale-self-unavailable-does-not-end-the-join \
    {joining as me2, our unavailable under me (an earlier stay's end, late) is no <Left> and leaves the join pending} \
    {*}$muc_common \
    -body {
        muc_watch_events {<Left> <Joined>}
        c muc join -jid room@muc.example.com -nick me2
        c.conn feed [muc_presence from room@muc.example.com/me self 1 type unavailable role none]
        set mid [list [c muc IsJoining room@muc.example.com] $::evlog]
        c.conn feed [muc_presence from room@muc.example.com/me2 self 1]
        list $mid $::evlog [c muc is_joined -jid room@muc.example.com]
    } -result {{1 {}} {{<Joined> me2 0}} 1}

test muc-join-presence-carries-an-id \
    {the join presence has an id of its own} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        expr {[xsearch [muc_join_presence_to room@muc.example.com/me] -get @id] ne ""}
    } -result 1

test muc-join-a-refusal-of-another-presence-is-not-the-joins \
    {joining, an item-not-found answering another presence of ours (Prosody's to a presence without <x/>) leaves the join; the join's own refusal ends it} \
    {*}$muc_common \
    -body {
        set ::errev {}
        tacky listen muc <Error> {apply {{ev} { lappend ::errev [dict get $ev -error] }}}
        c muc join -jid room@muc.example.com -nick me
        set id [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        c.conn feed [muc_refusal room@muc.example.com me other-presence item-not-found]
        set mid [list [c muc IsJoining room@muc.example.com] $::errev]
        c.conn feed [muc_refusal room@muc.example.com me $id forbidden auth]
        list $mid [c muc IsJoining room@muc.example.com] $::errev
    } -result {{1 {}} 0 forbidden}

test muc-status-while-joining-waits-for-the-join \
    {a status set while the join is pending sends nothing then, and goes out once we are in} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c.conn clear
        c muc status -jid room@muc.example.com -show away
        set mid [muc_room_presences room@muc.example.com]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        list $mid [muc_room_presences room@muc.example.com]
    } -result {{} {{room@muc.example.com/me 0 away}}}

test muc-nick-for-a-room-we-are-not-in-sends-nothing \
    {a nick for a room we are neither in nor joining writes no presence (a server would refuse it, or join us by it)} \
    {*}$muc_common \
    -body {
        c.conn clear
        c muc nick -jid room@muc.example.com -nick me2
        muc_room_presences room@muc.example.com
    } -result {}

test muc-nick-while-joining-is-taken-once-in \
    {a nick asked while the join is pending is asked of the room once we are in} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c.conn clear
        c muc nick -jid room@muc.example.com -nick me2
        set mid [muc_room_presences room@muc.example.com]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        list $mid [muc_room_presences room@muc.example.com]
    } -result {{} {{room@muc.example.com/me2 0 {}}}}

test muc-join-a-room-we-are-in-under-its-nick-sends-nothing \
    {joining a room we are in, under the nick we have, writes nothing, answers the join, and tells no second <Joined>} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        muc_watch_events {<Joined>}
        c.conn clear
        set ::got {}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got [dict get $r nick] }}]
        update
        list [muc_room_presences room@muc.example.com] $::got $::evlog \
            [c muc is_joined -jid room@muc.example.com]
    } -result {{} me {} 1}

test muc-join-a-room-we-are-in-under-another-nick-changes-it \
    {joining a room we are in under another nick asks for the nick (no <x/>), answers the join once the room has us under it, and tells no second <Joined>} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        muc_watch_events {<Joined>}
        c.conn clear
        set ::got {}
        c muc join -jid room@muc.example.com -nick me2 \
            -command [list apply {{r} { lappend ::got [dict get $r nick] }}]
        set wrote [muc_room_presences room@muc.example.com]
        c.conn feed [j presence -from room@muc.example.com/me -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -nick me2
                j status -code 303
                j status -code 110
            }
        }]
        c.conn feed [muc_presence from room@muc.example.com/me2 self 1]
        list $wrote $::got $::evlog [c muc my_nick -jid room@muc.example.com]
    } -result {{{room@muc.example.com/me2 0 {}}} me2 {} me2}

test muc-join-a-room-we-are-in-under-a-taken-nick-fails \
    {joining a room we are in under a nick the room refuses fails the join with the refusal, and we stay in under our nick} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set ::got {}
        c muc join -jid room@muc.example.com -nick ann \
            -onerror [list apply {{e} { lappend ::got $e }}]
        c.conn feed [muc_refusal room@muc.example.com ann "" conflict]
        list $::got [c muc is_joined -jid room@muc.example.com] [c muc my_nick -jid room@muc.example.com]
    } -result {{{Nickname already in use}} 1 me}

test muc-a-failed-join-that-told-occupants-says-left \
    {a join refused after the room told an occupant ends with <Left> -failed 1 (ahead of <Error>), so a host's roster drops them} \
    {*}$muc_common \
    -body {
        muc_watch_events {<Presence> <Left> <Error>}
        c muc join -jid room@muc.example.com -nick me
        set id [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        c.conn feed [muc_presence from room@muc.example.com/ann self 0]
        c.conn feed [muc_refusal room@muc.example.com me $id forbidden auth]
        list $::evlog [c muc occupants -jid room@muc.example.com]
    } -result {{{<Presence> ann 0} {<Left> me 1} {<Error> {} 0}} {}}

test muc-a-failed-join-that-told-nobody-says-no-left \
    {a join refused before the room told anyone ends with <Error> alone} \
    {*}$muc_common \
    -body {
        muc_watch_events {<Left> <Error>}
        c muc join -jid room@muc.example.com -nick me
        set id [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        c.conn feed [muc_refusal room@muc.example.com me $id forbidden auth]
        set ::evlog
    } -result {{<Error> {} 0}}

test muc-join-unanswered-is-asked-once-more \
    {a join the room does not answer in time is asked again, once, and the room's answer to it completes the join} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        muc_join_timeout 50
        try {
            set ::got {}
            c.conn clear
            c muc join -jid room@muc.example.com -nick me \
                -command [list apply {{r} { lappend ::got ok }}] \
                -onerror [list apply {{e} { lappend ::got [list error $e] }}]
            muc_wait 80
            set joins [llength [lsearch -all -index 1 [muc_room_presences room@muc.example.com] 1]]
            c.conn feed [muc_presence from room@muc.example.com/me self 1]
            list $joins $::got [c muc is_joined -jid room@muc.example.com]
        } finally {
            muc_join_timeout $old
        }
    } -result {2 ok 1}

test muc-nick-into-our-other-devices-nick-is-no-departure \
    {renaming into the nick our other device holds, Prosody's "you are joining pre-existing session" unavailable (role none, no 110) does not tell the host that nick left} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me-a
        c.conn feed [muc_presence from room@muc.example.com/me self 0 jid user@test.example.com/other]
        muc_watch_events {<Unavailable> <NickChanged>}
        c muc nick -jid room@muc.example.com -nick me
        c.conn feed [j presence -from room@muc.example.com/me -type unavailable {
            j status -body "you are joining pre-existing session me"
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation member
            }
        }]
        c.conn feed [j presence -from room@muc.example.com/me-a -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -nick me
                j status -code 303
                j status -code 110
            }
        }]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        list $::evlog [muc_occupant_nicks room@muc.example.com] [c muc my_nick -jid room@muc.example.com]
    } -result {{{<NickChanged> {} 0}} me me}

test muc-bookmark-rejoins-after-a-technical-removal \
    {an autojoin room that removed us with 307 beside 333 (a technical removal, not a kick: XEP-0045) is joined again} \
    {*}$muc_common \
    -body {
        c bookmarks item -jid room@muc.example.com -autojoin 1 -nick me
        muc_join room@muc.example.com me
        c.conn clear
        c.conn feed [muc_presence from room@muc.example.com/me \
            type unavailable self 1 role none codes {307 333}]
        muc_room_there room@muc.example.com
        muc_join_presences room@muc.example.com me
    } -result 1

test muc-bookmark-does-not-rejoin-after-a-failed-join \
    {an autojoin room whose join failed after it told an occupant (<Left> -failed 1) is not joined again} \
    {*}$muc_common \
    -body {
        c bookmarks item -jid room@muc.example.com -autojoin 1 -nick me
        c muc join -jid room@muc.example.com -nick me
        set id [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        c.conn feed [muc_presence from room@muc.example.com/ann self 0]
        c.conn clear
        c.conn feed [muc_refusal room@muc.example.com me $id forbidden auth]
        update
        catch {muc_room_there room@muc.example.com}
        muc_join_presences room@muc.example.com me
    } -result 0

test muc-join-right-after-a-fresh-stream-is-a-join \
    {a room still marked joined from a stream gone (before LeaveStale runs) is joined again for real by a join right after the fresh <Ready>} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        c.conn clear
        c muc join -jid room@muc.example.com -nick me
        expr {[muc_join_presence_to room@muc.example.com/me] ne ""}
    } -result 1

test muc-item-not-found-for-our-presence-asks-then-out \
    {a room we think we are in answering our nick change item-not-found (Prosody: "You are not currently connected to this chat") is asked with a self-ping first; not-acceptable to it puts us out: <Left> involuntary, the join waiting on the nick failed} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        muc_watch_events {<Left>}
        set ::got {}
        c muc join -jid room@muc.example.com -nick me2 \
            -onerror [list apply {{e} { lappend ::got $e }}]
        c.conn clear
        c.conn feed [muc_refusal room@muc.example.com me2 "" item-not-found]
        set before [list $::evlog [c muc is_joined -jid room@muc.example.com] \
            [xsearch [muc_last_self_ping_iq] -get @to]]
        muc_self_ping_error not-acceptable
        list $before $::evlog $::got [c muc is_joined -jid room@muc.example.com]
    } -result {{{} 1 room@muc.example.com/me} {{<Left> me 0}} {{The room does not have us}} 0}

test muc-item-not-found-for-our-presence-answered-by-a-pong-keeps-us-in \
    {one item-not-found to a presence of ours is no proof (MongooseIM under load): the self-ping that follows answered, we stay in the room, no <Left>; the join waiting on the nick still fails} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        muc_watch_events {<Left>}
        set ::got {}
        c muc join -jid room@muc.example.com -nick me2 \
            -onerror [list apply {{e} { lappend ::got $e }}]
        c.conn clear
        c.conn feed [muc_refusal room@muc.example.com me2 "" item-not-found]
        set id [xsearch [muc_last_self_ping_iq] -get @id]
        c.conn feed [j iq -type result -id $id -from room@muc.example.com/me]
        update idletasks
        list $::evlog $::got [c muc is_joined -jid room@muc.example.com] \
            [c muc my_nick -jid room@muc.example.com]
    } -result {{} {{The room does not have us}} 1 me}

test muc-item-not-found-for-our-presence-from-a-gone-room-is-out \
    {item-not-found to a presence of ours, then to the self-ping, then to the room's disco#info: the room is gone and we with it} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        muc_watch_events {<Left>}
        c.conn clear
        c.conn feed [muc_refusal room@muc.example.com me "" item-not-found]
        muc_self_ping_error item-not-found
        set q [muc_last_room_info_iq room@muc.example.com]
        c.conn feed [j iq -type error -id [xsearch $q -get @id] -from room@muc.example.com {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        list $::evlog [c muc is_joined -jid room@muc.example.com]
    } -result {{{<Left> me 0}} 0}

test muc-join-while-our-leave-is-unanswered-joins \
    {a join asked while our leave of the room is unanswered (a room that does not have us ignores it) is a join, not answered as done} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc leave -jid room@muc.example.com
        c.conn clear
        c muc join -jid room@muc.example.com -nick me
        expr {[muc_join_presence_to room@muc.example.com/me] ne ""}
    } -result 1

test muc-join-a-stale-self-presence-under-the-same-nick-is-told-by-its-id \
    {joining as ann, a self-presence under ann carrying another join's id (a late answer to an earlier join) does not complete it; the one with this join's id does} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick ann
        set id [xsearch [muc_join_presence_to room@muc.example.com/ann] -get @id]
        set p [muc_presence from room@muc.example.com/ann self 1]
        c.conn feed [dict set p attrs id mj-earlier]
        set mid [c muc is_joined -jid room@muc.example.com]
        c.conn feed [dict set p attrs id $id]
        list $mid [c muc is_joined -jid room@muc.example.com]
    } -result {0 1}

test muc-join-the-echo-of-an-earlier-leave-does-not-end-it \
    {left as ann and joining as ann again, the room's late echo of the leave (its id) is no end of the new join} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com ann
        c muc leave -jid room@muc.example.com
        set lid ""
        foreach st [c.conn get_written] {
            if {[xsearch $st -get @type] eq "unavailable"} { set lid [xsearch $st -get @id] }
        }
        # The echo has not come; we join again.
        c muc join -jid room@muc.example.com -nick ann
        set p [muc_presence from room@muc.example.com/ann self 1 type unavailable role none]
        c.conn feed [dict set p attrs id $lid]
        list [string match ml* $lid] [c muc IsJoining room@muc.example.com]
    } -result {1 1}

test muc-join-after-an-unanswered-leave-tells-the-stay-ended \
    {joined, left (the echo not come) and joined again: the host hears <Left> for the old stay before the new <Joined>} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        muc_watch_events {<Joined> <Left>}
        c muc leave -jid room@muc.example.com
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        set ::evlog
    } -result {{<Left> me 0} {<Joined> me 0}}

# Presences of ours leaving $room since the last clear: their `to`, each.
proc muc_leaves_to {room} {
    set out {}
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "presence" && [xsearch $st -get @type] eq "unavailable"
                && [jid bare [xsearch $st -get @to]] eq $room} {
            lappend out [xsearch $st -get @to]
        }
    }
    return $out
}

test muc-superseded-join-taken-then-the-new-nick-refused-leaves \
    {joining as me, then as ann: the room takes me (its id) and refuses ann; the join fails and the room is left, not kept with us as a ghost} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set id1 [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        c muc join -jid room@muc.example.com -nick ann
        set id2 [xsearch [muc_join_presence_to room@muc.example.com/ann] -get @id]
        c.conn clear
        set p [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [dict set p attrs id $id1]
        set during [list [c muc is_joined -jid room@muc.example.com] [muc_leaves_to room@muc.example.com]]
        c.conn feed [muc_refusal room@muc.example.com ann $id2 conflict]
        list $during [c muc is_joined -jid room@muc.example.com] \
            [muc_leaves_to room@muc.example.com]
    } -result {{0 {}} 0 room@muc.example.com/me}

test muc-superseded-join-taken-then-the-new-nick-taken-stays \
    {joining as me, then as ann: the room takes me, then ann as a nick change from it; joined as ann, nothing left} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set id1 [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        c muc join -jid room@muc.example.com -nick ann
        set id2 [xsearch [muc_join_presence_to room@muc.example.com/ann] -get @id]
        c.conn clear
        set p [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [dict set p attrs id $id1]
        set p [j presence -type unavailable -from room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -nick ann
                j status -code 303
                j status -code 110
            }
        }]
        c.conn feed [dict set p attrs id $id2]
        set p [muc_presence from room@muc.example.com/ann self 1]
        c.conn feed [dict set p attrs id $id2]
        list [c muc is_joined -jid room@muc.example.com] \
            [c muc my_nick -jid room@muc.example.com] [muc_leaves_to room@muc.example.com]
    } -result {1 ann {}}

test muc-join-given-up-then-answered-is-left \
    {a join refused (another presence's refusal aside) and dropped: the room's late acceptance of an earlier join of ours (its id) is left at once} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set id1 [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        c muc join -jid room@muc.example.com -nick ann
        set id2 [xsearch [muc_join_presence_to room@muc.example.com/ann] -get @id]
        c.conn feed [muc_refusal room@muc.example.com ann $id2 forbidden]
        c.conn clear
        set p [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [dict set p attrs id $id1]
        list [c muc is_joined -jid room@muc.example.com] [muc_leaves_to room@muc.example.com]
    } -result {0 room@muc.example.com/me}

test muc-self-presence-of-an-untracked-room-without-our-id-is-not-left \
    {a 110 from a room we never asked of on this stream (no id of ours) is left alone} \
    {*}$muc_common \
    -body {
        c.conn clear
        set p [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [dict set p attrs id mj999999]
        muc_leaves_to room@muc.example.com
    } -result {}

test muc-status-during-a-nick-change-waits-for-the-answer \
    {a status set while our nick change is unanswered is not sent to the old nick (a change back); it goes to the new one once the room has us there} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc nick -jid room@muc.example.com -nick me2
        c.conn clear
        c muc status -jid room@muc.example.com -show away
        set during [muc_room_presences room@muc.example.com]
        c.conn feed [j presence -type unavailable -from room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -nick me2
                j status -code 303
                j status -code 110
            }
        }]
        c.conn feed [muc_presence from room@muc.example.com/me2 self 1]
        list $during [muc_room_presences room@muc.example.com]
    } -result {{} {{room@muc.example.com/me2 0 away}}}

test muc-status-during-a-refused-nick-change-goes-to-the-kept-nick \
    {a status held by a nick change the room refuses goes to the nick we kept} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        c muc nick -jid room@muc.example.com -nick bob
        c.conn clear
        c muc status -jid room@muc.example.com -show dnd
        c.conn feed [j presence -type error -from room@muc.example.com/bob {
            j x -ns http://jabber.org/protocol/muc
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        muc_room_presences room@muc.example.com
    } -result {{room@muc.example.com/me 0 dnd}}

test muc-self-ping-wait-for-a-nick-change-starts-at-the-resume \
    {a nick change written while the link was down holds the self-ping the retry delay from the resume, not from the write} \
    {*}$muc_common \
    -body {
        muc_with_ping_clock 10 100000 100 {
            muc_ping_stream_up
            muc_join room@muc.example.com me
            c muc nick -jid room@muc.example.com -nick me2
            muc_wait 150
            c.conn clear
            c bus publish <Resumed>; update idletasks
            set during [llength [muc_self_ping_iqs]]
            muc_wait 200
            list $during [llength [muc_self_ping_iqs]]
        }
    } -result {0 1}

test muc-destruction-told-to-an-earlier-stay-leaves-the-join \
    {left as me2 (no echo yet) and joining as me: the room's destruction told to me2 ends that stay, not the join, which the room answers itself} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me2
        c muc leave -jid room@muc.example.com
        set ::got {}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok }}] \
            -onerror [list apply {{e} { lappend ::got [list error $e] }}]
        set id [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        c.conn feed [j presence -type unavailable -from room@muc.example.com/me2 {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation owner
                j destroy { j reason -body gone }
                j status -code 110
            }
        }]
        set during [list [c muc IsJoining room@muc.example.com] $::got]
        set p [muc_presence from room@muc.example.com/me self 1 codes 201 affiliation owner role moderator]
        c.conn feed [dict set p attrs id $id]
        update
        list $during [c muc is_joined -jid room@muc.example.com] $::got
    } -result {{1 {}} 1 ok}

test muc-join-replacing-a-pending-one-keeps-its-occupants \
    {joining as me2 (ann shown), then as me: the room takes me2 and renames it me; ann, sent once, is still in the roster} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me2
        set id1 [xsearch [muc_join_presence_to room@muc.example.com/me2] -get @id]
        c.conn feed [muc_presence from room@muc.example.com/ann self 0]
        c muc join -jid room@muc.example.com -nick me
        set id2 [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        c.conn feed [muc_presence from room@muc.example.com/ben self 0]
        set p [muc_presence from room@muc.example.com/me2 self 1]
        c.conn feed [dict set p attrs id $id1]
        c.conn feed [j presence -type unavailable -from room@muc.example.com/me2 {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -nick me
                j status -code 303
                j status -code 110
            }
        }]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        list [c muc is_joined -jid room@muc.example.com] \
            [lsort [lmap o [c muc occupants -jid room@muc.example.com] { dict get $o nick }]]
    } -result {1 {ann ben me}}

test muc-stale-stay-ending-drops-what-it-showed \
    {joining as me (eve shown), then as ann: the room's 110 removal of me ends that stay; eve goes with it (<Left> -failed 1), the join as ann stands} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence from room@muc.example.com/eve self 0]
        c muc join -jid room@muc.example.com -nick ann
        muc_watch_events {<Joined> <Left>}
        c.conn feed [muc_presence from room@muc.example.com/me self 1 \
            type unavailable role none affiliation outcast codes 301]
        list $::evlog [c muc IsJoining room@muc.example.com] \
            [lmap o [c muc occupants -jid room@muc.example.com] { dict get $o nick }]
    } -result {{{<Left> ann 1}} 1 {}}

test muc-join-into-our-other-devices-nick-is-not-ended-by-prosodys-notice \
    {in as me2, joining as me (our other device's): Prosody's role-none unavailable for me with no code is no end of the join; its 303 and 110 complete it} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me2
        set id1 [xsearch [muc_join_presence_to room@muc.example.com/me2] -get @id]
        c muc join -jid room@muc.example.com -nick me
        set id2 [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        c.conn feed [muc_presence from room@muc.example.com/me self 0]
        set p [muc_presence from room@muc.example.com/me2 self 1]
        c.conn feed [dict set p attrs id $id1]
        muc_watch_events {<Joined> <Left>}
        c.conn feed [muc_presence from room@muc.example.com/me self 0 type unavailable role none]
        set during [list $::evlog [c muc IsJoining room@muc.example.com]]
        c.conn feed [j presence -type unavailable -from room@muc.example.com/me2 {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -nick me
                j status -code 303
                j status -code 110
            }
        }]
        set p [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [dict set p attrs id $id2]
        list $during $::evlog [c muc is_joined -jid room@muc.example.com]
    } -result {{{} 1} {{<Joined> me 0}} 1}

test muc-removal-from-an-abandoned-joins-stay-leaves-the-join \
    {joining as me twice over (the first given up for ann, then me again): the room's late answer to the first, then its kick of that stay, end no join; the pending one's own answer completes it} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set id1 [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        c muc join -jid room@muc.example.com -nick ann
        c muc join -jid room@muc.example.com -nick me
        set id3 [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        set p [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [dict set p attrs id $id1]
        muc_watch_events {<Joined> <Left>}
        c.conn feed [muc_presence from room@muc.example.com/me self 1 \
            type unavailable role none codes 307]
        set during [list $::evlog [c muc IsJoining room@muc.example.com]]
        set p [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [dict set p attrs id $id3]
        list $during $::evlog [c muc is_joined -jid room@muc.example.com]
    } -result {{{} 1} {{<Joined> me 0}} 1}

test muc-kick-before-the-joins-answer-ends-an-earlier-stay \
    {a 110 kick under the pending join's nick, before the room answered it, ends an earlier stay: the join stands and its own answer completes it} \
    {*}$muc_common \
    -body {
        set ::got {}
        c muc join -jid room@muc.example.com -nick me \
            -command [list apply {{r} { lappend ::got ok }}] \
            -onerror [list apply {{e} { lappend ::got error $e }}]
        muc_watch_events {<Joined> <Left>}
        c.conn feed [muc_presence from room@muc.example.com/me \
            role none affiliation none type unavailable self 1 codes 307]
        set during [list $::got $::evlog [c muc IsJoining room@muc.example.com]]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        list $during $::got $::evlog
    } -result {{{} {} 1} ok {{<Joined> me 0}}}

test muc-join-presence-repeated-after-a-kick-is-left \
    {in, then kicked: the room's answer to a join presence of ours it read after the kick (its id) takes us in again, unknown to the host; it is left} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set id [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        set p [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [dict set p attrs id $id]
        c.conn feed [muc_presence from room@muc.example.com/me self 1 \
            type unavailable role none codes 307]
        c.conn clear
        set p [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [dict set p attrs id $id]
        list [c muc is_joined -jid room@muc.example.com] [muc_leaves_to room@muc.example.com]
    } -result {0 room@muc.example.com/me}

test muc-fresh-stream-drops-what-a-pending-join-heard \
    {a join pending across a fresh stream (eve shown on the old one): eve goes with the old session (<Left> -failed 1); the join's answer on the new one brings its own roster} \
    {*}$muc_common \
    -body {
        c.conn configure -bound-jid user@test.example.com/res
        c muc join -jid room@muc.example.com -nick me
        c.conn feed [muc_presence from room@muc.example.com/eve self 0]
        muc_watch_events {<Joined> <Left>}
        c.conn fire_ready 0
        update
        c.conn feed [muc_presence from room@muc.example.com/ben self 0]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        list $::evlog [lsort [lmap o [c muc occupants -jid room@muc.example.com] { dict get $o nick }]]
    } -result {{{<Left> me 1} {<Joined> me 0}} {ben me}}

test muc-join-left-before-any-answer-is-not-asked-again \
    {joined and left before the room said anything (a room that never had us does not echo the leave): the join's wait ends it quietly, with no join asked again} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        muc_join_timeout 100
        try {
            muc_join_watched room@muc.example.com
            c muc leave -jid room@muc.example.com
            c.conn clear
            muc_wait 400
            list $::got $::errev [c muc IsKnown room@muc.example.com] \
                [llength [muc_join_presence_to room@muc.example.com/me]]
        } finally {
            muc_join_timeout $old
        }
    } -result {{{error {Left the room}}} {} 0 0}

test muc-error-removal-within-the-spacing-rejoins-when-it-is-up \
    {put out twice in quick succession: the second removal is re-entered once the rejoin spacing is up, not dropped} \
    {*}$muc_common \
    -body {
        set old $::tacky_bookmarks::RejoinSpacingMs
        set ::tacky_bookmarks::RejoinSpacingMs 100
        try {
            c bookmarks Put [dict create jid room@muc.example.com name Room autojoin 1 nick me password "" extensions_xml ""]
            muc_join room@muc.example.com me
            c.conn clear
            c.conn feed [muc_error from room@muc.example.com]
            muc_room_there room@muc.example.com
            muc_join room@muc.example.com me
            c.conn clear
            c.conn feed [muc_error from room@muc.example.com]
            set soon 0
            foreach st [c.conn get_written] {
                if {[xsearch $st x -ns http://jabber.org/protocol/muc] ne ""} { incr soon }
            }
            muc_wait 250
            muc_room_there room@muc.example.com
            set later 0
            foreach st [c.conn get_written] {
                if {[xsearch $st x -ns http://jabber.org/protocol/muc] ne ""} { incr later }
            }
            list $soon $later
        } finally {
            set ::tacky_bookmarks::RejoinSpacingMs $old
        }
    } -result {0 1}

test muc-abandoned-joins-stay-renamed-is-left-under-its-new-nick \
    {joining as me, then as ann: the room takes me late, renames that stay to me2, then refuses ann; the join fails and the stay is left as me2} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set id1 [xsearch [muc_join_presence_to room@muc.example.com/me] -get @id]
        c muc join -jid room@muc.example.com -nick ann
        set id2 [xsearch [muc_join_presence_to room@muc.example.com/ann] -get @id]
        c.conn clear
        set p [muc_presence from room@muc.example.com/me self 1]
        c.conn feed [dict set p attrs id $id1]
        c.conn feed [j presence -type unavailable -from room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member -nick me2
                j status -code 303
                j status -code 110
            }
        }]
        c.conn feed [muc_presence from room@muc.example.com/me2 self 1]
        c.conn feed [muc_refusal room@muc.example.com ann $id2 conflict]
        list [c muc is_joined -jid room@muc.example.com] [muc_leaves_to room@muc.example.com]
    } -result {0 room@muc.example.com/me2}

test muc-join-left-before-any-answer-ends-with-left \
    {a join left before the room answered anything, ended at its timer, is told as the leave's echo would tell it: <Left> -involuntary 0, and bookmarks' state leaves joining} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::JoinTimeoutMs
        muc_join_timeout 100
        try {
            muc_join_watched room@muc.example.com
            muc_watch_events {<Joined> <Left>}
            c muc leave -jid room@muc.example.com
            set during [c bookmarks RoomState room@muc.example.com]
            muc_wait 400
            set left {}
            foreach e $::evlog { lappend left [lrange $e 0 1] }
            list $during $left [c bookmarks RoomState room@muc.example.com]
        } finally {
            muc_join_timeout $old
        }
    } -result {joining {{<Left> me}} idle}

test muc-join-if-exists-left-before-the-room-answers-sends-nothing \
    {a library join waiting for the room's disco#info, left meanwhile: its presence does not go out on the answer, and the join ends as a leave does} \
    {*}$muc_common \
    -body {
        muc_join_if_exists_watched room@muc.example.com
        muc_watch_events {<Joined> <Left>}
        c muc leave -jid room@muc.example.com
        muc_room_there room@muc.example.com
        set joins 0
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "presence" && [xsearch $st -get @type] eq ""
                    && [string match room@muc.example.com/* [xsearch $st -get @to]]} { incr joins }
        }
        list $joins $::got $::evlog [c muc IsKnown room@muc.example.com] \
            [c bookmarks RoomState room@muc.example.com]
    } -result {0 {{error {Left the room}}} {{<Left> me 0}} 0 idle}

# -- a contact is no room (interop #29 wave 3, 0158/0463; since 1.2.10) ---------

test muc-join-refuses-a-roster-contact {joining a roster contact's bare JID is refused before anything is written; the contact's messages stay in its own chat} \
    {*}$muc_common \
    -body {
        c configure -jid user@test.example.com/res
        c roster StoreItem [j item -jid bob@example.com -subscription both]
        set ::err {}
        set ::errev {}
        tacky listen muc <Error> {apply {{ev} { set ::errev [dict get $ev -error] }}}
        c.conn clear
        c muc join -jid bob@example.com -nick me -onerror {apply {{t} { set ::err $t }}}
        set wrote [llength [c.conn get_written]]
        set got {}
        tacky listen message <New> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -type chat -id m1 -from bob@example.com/phone { j body -body hi }]
        list $wrote $::err $::errev [c muc is_joined -jid bob@example.com] [dict get $got -jid]
    } -result {0 {This is a contact, not a group chat} not-acceptable 0 bob@example.com}

test muc-join-of-a-bookmarked-contact-goes-out {a roster JID bookmarked as a room is joined} \
    {*}$muc_common \
    -body {
        c configure -jid user@test.example.com/res
        c roster StoreItem [j item -jid team@example.com -subscription both]
        c bookmarks Put [dict create jid team@example.com name Team autojoin 0 nick me \
            password "" extensions ""]
        c.conn clear
        c muc join -jid team@example.com -nick me
        expr {[lsearch -exact [lmap st [c.conn get_written] { dict get $st tag }] presence] >= 0}
    } -result 1

test muc-join-whose-info-is-an-account-is-given-up {a join whose disco#info names an account (no conference identity) is given up: the presence taken back, the JID no room, and a later "room" presence from it and its messages are the contact's} \
    {*}$muc_common \
    -body {
        c configure -jid user@test.example.com/res
        set ::err {}
        set ::errev {}
        tacky listen muc <Error> {apply {{ev} { set ::errev [dict get $ev -error] }}}
        c muc join -jid carol@example.com -nick me -onerror {apply {{t} { set ::err $t }}}
        set q [muc_info_query carol@example.com]
        c.conn clear
        c.conn feed [j iq -type result -from carol@example.com -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category account -type registered
                j identity -category pubsub -type pep
                j feature -var http://jabber.org/protocol/disco#info
            }
        }]
        set back [lmap st [c.conn get_written] {
            list [dict get $st tag] [xsearch $st -get @to] [xsearch $st -get @type]
        }]
        c.conn feed [muc_presence from carol@example.com/me self 1]
        set got {}
        tacky listen message <New> {apply {{ev} { set ::got $ev }}}
        c.conn feed [j message -type chat -id m2 -from carol@example.com/laptop { j body -body hey }]
        list $back $::err $::errev [c muc is_joined -jid carol@example.com] \
            [lsearch -exact [c muc rooms] carol@example.com] [dict get $got -jid]
    } -result {{{presence carol@example.com/me unavailable}} {This is a contact, not a group chat} not-acceptable 0 -1 carol@example.com}

test muc-join-of-a-room-with-pep-is-not-refused {a room whose disco#info has a conference identity is a room, whatever else it names} \
    {*}$muc_common \
    -body {
        c muc join -jid room@muc.example.com -nick me
        set q [muc_info_query room@muc.example.com]
        c.conn feed [j iq -type result -from room@muc.example.com -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                j identity -category pubsub -type pep
                j feature -var http://jabber.org/protocol/muc
            }
        }]
        c.conn feed [muc_presence from room@muc.example.com/me self 1]
        c muc is_joined -jid room@muc.example.com
    } -result 1

# r14 (the report of 2026-11-18): signs that a room we think we are in no
# longer has us are answered with a self-ping at once, not after the idle
# wait (PingIdleMs, ten minutes of nothing from the room, which a room's
# MUC/Sub traffic to the account never broke).
proc muc_hint_pings {} { llength [muc_self_ping_iqs] }

test muc-ghost-mucsub-event-while-joined-pings \
    {a MUC/Sub message from a room we think we are in (ejabberd sends none to an occupant's account) self-pings it at once, once per PingRetryMs; one from a room we are not in pings nothing} \
    {*}$muc_common \
    -body {
        muc_ping_stream_up
        muc_join room@muc.example.com me
        c.conn clear
        c muc HeardAsSubscriber room@muc.example.com
        set first [muc_hint_pings]
        muc_self_ping_error not-acceptable
        set out [c muc is_joined -jid room@muc.example.com]
        muc_join room@muc.example.com me
        c.conn clear
        c muc HeardAsSubscriber room@muc.example.com
        set spaced [muc_hint_pings]
        c muc HeardAsSubscriber other@muc.example.com
        list $first $out $spaced [muc_hint_pings]
    } -result {1 0 0 0}

test muc-ghost-mucsub-event-reaches-the-hint \
    {mucsub.tcl hands a subscribed room's message event to muc HeardAsSubscriber, not its subscribers node} \
    {*}$muc_common \
    -body {
        muc_ping_stream_up
        muc_join room@muc.example.com me
        c mucsub Put room@muc.example.com me {messages subscribers}
        c.conn clear
        c.conn feed [j message -from room@muc.example.com -to user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:mucsub:nodes:subscribers {
                    j item -id 1 {
                        j subscribe -ns urn:xmpp:mucsub:0 -jid user@test.example.com -nick me
                    }
                }
            }
        }]
        update idletasks
        set fromSubscribers [muc_hint_pings]
        c.conn feed [j message -from room@muc.example.com -to user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:mucsub:nodes:messages {
                    j item -id 1 {
                        j message -type groupchat -from room@muc.example.com/other -id m1 {
                            j body -body hello
                        }
                    }
                }
            }
        }]
        update idletasks
        list $fromSubscribers [muc_hint_pings] [xsearch [muc_last_self_ping_iq] -get @to]
    } -result {0 1 room@muc.example.com/me}

test muc-ghost-own-groupchat-unreflected-pings \
    {a message of ours to a room we are in that nothing from the room followed within ReflectWaitMs self-pings the room; one the room reflected does not} \
    {*}$muc_common \
    -body {
        set old $::tacky_muc::ReflectWaitMs
        set ::tacky_muc::ReflectWaitMs 40
        try {
            muc_ping_stream_up
            muc_join room@muc.example.com me
            muc_join echo@muc.example.com me
            c.conn clear
            c write [j message -type groupchat -to room@muc.example.com -id g1 { j body -body hi }]
            c write [j message -type groupchat -to echo@muc.example.com -id g2 { j body -body hi }]
            c.conn feed [j message -type groupchat -from echo@muc.example.com/me -id g2 {
                j body -body hi
            }]
            muc_wait 100
            lmap iq [muc_self_ping_iqs] { xsearch $iq -get @to }
        } finally {
            set ::tacky_muc::ReflectWaitMs $old
        }
    } -result {room@muc.example.com/me}

# ---- emoji nicks (VS16, ZWJ) ------------------------------------------------

# Our own nick with an emoji variation selector (U+FE0F, what phone
# keyboards add after U+2764) or a ZWJ emoji sequence: 1.2.x joined with it
# and resourceprep (Prosody, ejabberd) maps both to nothing; the join must
# go out, not answer "Invalid nickname".
foreach {ncase nnick} [list \
    heart-vs16 "Anna ❤️" \
    zwj-technologist "Dev \U0001F469‍\U0001F4BB" \
    zwj-rainbow-flag "\U0001F3F3️‍\U0001F308" \
    control-plain-emoji "Anna \U0001F600"] {
    test muc-join-takes-an-emoji-nick-$ncase "($ncase) a join as an emoji nick with VS16 or ZWJ is taken (the room known, something written) and answers no -onerror" \
        {*}$muc_common \
        -body [string map [list @NICK@ [list $nnick]] {
            set ::got {}
            c.conn clear
            c muc join -jid room@muc.example.com -nick @NICK@ \
                -onerror [list apply {{e} { set ::got $e }}]
            list $::got [c muc IsKnown room@muc.example.com] [expr {[llength [c.conn get_written]] > 0}]
        }] -result {{} 1 1}
}

# What resourceprep maps to nothing is let through, nothing else PRECIS
# refuses: a control character, an unassigned code point, a nick of
# variation selectors alone, a tatweel beside a VS16.
foreach {ncase nnick} [list \
    control-character "Anna\u0007" \
    unassigned "Anna ͸" \
    selectors-alone "️‍" \
    tatweel-with-vs16 "ـ❤️"] {
    test muc-join-still-refuses-a-nick-$ncase "($ncase) a nick PRECIS refuses once resourceprep's mapping to nothing is applied writes nothing and answers Invalid nickname" \
        {*}$muc_common \
        -body [string map [list @NICK@ [list $nnick]] {
            set ::got {}
            c.conn clear
            c muc join -jid room@muc.example.com -nick @NICK@ \
                -onerror [list apply {{e} { set ::got $e }}]
            list $::got [c muc IsKnown room@muc.example.com] [llength [c.conn get_written]]
        }] -result {{Invalid nickname} 0 0}
}

# A room whose server refuses the nick (Prosody: "Nickname must pass
# strict validation" for an emoji newer than stringprep's Unicode 3.2)
# answers from the nick as its resourceprep wrote it, the ZWJ taken out:
# the refusal is the join's, and it fails.
test muc-join-refused-under-the-prepared-nick-fails {a join as an emoji nick with a ZWJ that the room refuses from the nick without it (jid-malformed) answers -onerror and leaves the room unjoined} \
    {*}$muc_common \
    -body {
        set ::got {}
        c.conn clear
        c muc join -jid room@muc.example.com -nick "Dev \U0001F469‍\U0001F4BB" \
            -onerror [list apply {{e} { set ::got $e }}]
        set id [xsearch [lindex [c.conn get_written] end] -get @id]
        c.conn feed [j presence -type error -id $id -from "room@muc.example.com/Dev \U0001F469\U0001F4BB" {
            j error -type modify {
                j jid-malformed -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Nickname must pass strict validation"
            }
        }]
        update idletasks
        list [expr {$::got ne ""}] [c muc is_joined -jid room@muc.example.com]
    } -result {1 0}

# -- A nick the server cannot read (since 1.3.8) -------------------------------
#
# ejabberd 26.09's c2s answers a join presence whose `to` holds an emoji after
# Unicode 3.2 (its stringprep's) as tests/integration/test_muc_own_nick.tcl
# met it: bad-request, the text before the condition, no `by`, our own
# payload echoed, to our bare JID, the join's id kept.
proc muc_ejabberd_bad_to {room nick id} {
    j presence -from $room/$nick -id $id -type error -to user@test.example.com {
        j x -ns http://jabber.org/protocol/muc
        j error -type modify {
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body \
                "Bad value of attribute 'to' in tag <presence/> qualified by namespace 'jabber:client'"
            j bad-request -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }
}

test muc-join-a-nick-the-server-cannot-read-is-nick-not-accepted \
    {ejabberd's bad-request to a join as "🪚": the join fails nick_not_accepted, <Error> and the room's state say nick-not-accepted, the raw text nowhere, the nick as asked} \
    {*}$muc_common \
    -body {
        set ::got {}
        set ::why ""
        tacky listen muc <Error> {apply {{ev} { set ::got $ev }}}
        c muc join -jid room@muc.example.com -nick \U0001FA9A \
            -onerror {apply {{e} { set ::why $e }}}
        set p [muc_join_presence_to room@muc.example.com/\U0001FA9A]
        c.conn feed [muc_ejabberd_bad_to room@muc.example.com \U0001FA9A [xsearch $p -get @id]]
        update idletasks
        list $::why [dict get $::got -error] \
            [stanza_error [dict get $::got -stanza]] \
            [c bookmarks ResolveMucError room@muc.example.com] \
            [c bookmarks ResolveMucReason room@muc.example.com] \
            [c muc is_joined -jid room@muc.example.com]
    } -result [list nick_not_accepted nick-not-accepted \
        {condition bad-request text {Bad value of attribute 'to' in tag <presence/> qualified by namespace 'jabber:client'}} \
        nick-not-accepted {The server does not accept this nickname} 0]

test muc-join-a-nick-refused-jid-malformed-is-nick-not-accepted \
    {Prosody's jid-malformed ("Nickname must pass strict validation") to the join: nick_not_accepted as well} \
    {*}$muc_common \
    -body {
        set ::got {}
        set ::why ""
        tacky listen muc <Error> {apply {{ev} { set ::got $ev }}}
        c muc join -jid room@muc.example.com -nick "dev \U0001F469‍\U0001F4BB" \
            -onerror {apply {{e} { set ::why $e }}}
        set p [muc_join_presence_to "room@muc.example.com/dev \U0001F469‍\U0001F4BB"]
        c.conn feed [muc_refusal room@muc.example.com "dev \U0001F469‍\U0001F4BB" \
            [xsearch $p -get @id] jid-malformed modify]
        update idletasks
        list $::why [dict get $::got -error]
    } -result {nick_not_accepted nick-not-accepted}

test muc-nick-change-to-a-nick-the-server-cannot-read-is-nick-not-accepted \
    {in the room as me, a join as "🪚" (a nick change) refused bad-request fails nick_not_accepted; still in as me} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set ::why ""
        c muc join -jid room@muc.example.com -nick \U0001FA9A \
            -onerror {apply {{e} { set ::why $e }}}
        c.conn feed [muc_ejabberd_bad_to room@muc.example.com \U0001FA9A ""]
        update idletasks
        list $::why [c muc is_joined -jid room@muc.example.com] [c muc my_nick -jid room@muc.example.com]
    } -result {nick_not_accepted 1 me}

test muc-a-bad-request-to-a-status-in-the-room-is-no-nick-refusal \
    {in the room, a bad-request to a presence that is not a nick change stays bad-request} \
    {*}$muc_common \
    -body {
        muc_join room@muc.example.com me
        set ::got {}
        tacky listen muc <Error> {apply {{ev} { set ::got $ev }}}
        c.conn feed [muc_refusal room@muc.example.com me "" bad-request modify]
        update idletasks
        list [dict get $::got -error] [c muc is_joined -jid room@muc.example.com]
    } -result {bad-request 1}
