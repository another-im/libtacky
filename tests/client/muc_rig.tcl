# What test_muc_states.tcl and test_muc_corners.tcl share: a client with one
# room, the room's side of it (its presences, its disco#info, its lists), and
# what the client told and wrote. The clock stands in every test (::ms::pass
# moves it).

namespace eval ::ms {
    variable ROOM room@muc.example.com
    variable ME user@test.example.com
    variable OPEN {http://jabber.org/protocol/muc urn:xmpp:sid:0 urn:xmpp:occupant-id:0 muc_open muc_semianonymous}
    variable PRIVATE {http://jabber.org/protocol/muc urn:xmpp:sid:0 urn:xmpp:occupant-id:0 muc_membersonly muc_nonanonymous}
    variable events {}
    variable env [tacky_env -mock conn -backend-client {
        -host test.example.com -port 5222 -username user -password pass -resource res
    } -bound-jid user@test.example.com/res \
        -extra-setup {tacky::clock freeze; ::ms::watch}]
    variable subEnv [tacky_env -mock conn -backend-client {
        -host test.example.com -port 5222 -username user -password pass -resource res
    } -bound-jid user@test.example.com/res \
        -extra-setup {
            tacky::clock freeze
            mockmucsub::install
            mockmucsub::subscribe room@muc.example.com me
            ::ms::watch
        } -extra-cleanup {mockmucsub::uninstall}]

    # The running clock (muc MonoCmd) moving with the frozen one.
    variable running [dict merge $env [dict create \
        -setup "[dict get $env -setup]\nset ::ms::mono \$::tacky_muc::MonoCmd; set ::tacky_muc::MonoCmd {tacky::clock milliseconds}" \
        -cleanup "set ::tacky_muc::MonoCmd \$::ms::mono\n[dict get $env -cleanup]"]]

    # Every event of the module, as {Name key value ...}.
    proc watch {} {
        variable events {}
        c.conn clear
        foreach ev {Joining Joined Left Error Destroyed Kicked Banned NickChanged Presence
                Unavailable AffiliationChanged PrivacyChanged MembersChanged Gone RoomInfo} {
            c bus subscribe ::ms muc:<$ev> [list ::ms::note $ev]
        }
    }
    proc note {ev args} { variable events; lappend events [list $ev {*}$args] }
    # The events named, with the values of $keys alone.
    proc told {names args} {
        variable events
        set out {}
        foreach e $events {
            if {[lindex $e 0] ni $names} continue
            lappend out [list [lindex $e 0] {*}[lmap k $args { dict getdef [lrange $e 1 end] $k - }]]
        }
        return $out
    }
    proc pass {ms} { tacky::clock advance $ms; update }

    proc presence {nick args} {
        variable ROOM
        array set o {self 0 type "" codes {} role participant affil none jid "" occ "" id "" to "" show ""}
        array set o $args
        set item [list -role [expr {$o(type) eq "" ? $o(role) : "none"}] -affiliation $o(affil)]
        if {$o(jid) ne ""} { lappend item -jid $o(jid) }
        if {$o(to) ne ""} { lappend item -nick $o(to) }
        set attrs [list -from $ROOM/$nick]
        if {$o(type) ne ""} { lappend attrs -type $o(type) }
        if {$o(id) ne ""} { lappend attrs -id $o(id) }
        j presence {*}$attrs {
            if {$o(show) ne ""} { j show -body $o(show) }
            if {$o(occ) ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $o(occ) }
            j x -ns http://jabber.org/protocol/muc#user {
                j item {*}$item
                if {$o(self)} { j status -code 110 }
                foreach code $o(codes) { j status -code $code }
            }
        }
    }

    # The iqs of $type to the room whose payload is <query/> of $ns.
    proc asked {type ns} {
        variable ROOM
        lmap st [c.conn get_written] {
            if {[dict get $st tag] ne "iq" || [xsearch $st -get @type] ne $type
                    || [xsearch $st -get @to] ne $ROOM || [xsearch $st query -ns $ns] eq ""
                    || [xsearch $st query -ns $ns -get @node] ne ""} continue
            set st
        }
    }
    # The room's disco#info answer to the last question: $features, or an error.
    proc says {features {error ""}} {
        variable ROOM
        set id [xsearch [lindex [asked get http://jabber.org/protocol/disco#info] end] -get @id]
        if {$error ne ""} {
            c.conn feed [j iq -type error -from $ROOM -id $id {
                j error -type cancel { j $error -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            return
        }
        c.conn feed [j iq -type result -from $ROOM -id $id {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                foreach f $features { j feature -var $f }
            }
        }]
    }
    # The affiliation lists asked last, answered: {affil {jid ...} ...}.
    proc lists {byAffil} {
        variable ROOM
        foreach q [lrange [asked get http://jabber.org/protocol/muc#admin] end-2 end] {
            set affil [xsearch $q query item -get @affiliation]
            c.conn feed [j iq -type result -from $ROOM -id [xsearch $q -get @id] {
                j query -ns http://jabber.org/protocol/muc#admin {
                    foreach real [dict getdef $byAffil $affil {}] { j item -affiliation $affil -jid $real }
                }
            }]
        }
        update
    }
    # The presences written to the room: join NICK, leave NICK or presence NICK.
    proc wrote {} {
        variable ROOM
        set out {}
        foreach st [c.conn get_written] {
            set to [xsearch $st -get @to]
            if {[dict get $st tag] ne "presence" || $to eq "" || [jid bare $to] ne $ROOM} continue
            set what [expr {[xsearch $st -get @type] eq "unavailable" ? "leave"
                : [xsearch $st x -ns http://jabber.org/protocol/muc] ne "" ? "join" : "presence"}]
            lappend out $what [jid resource $to]
        }
        return $out
    }
    proc in {{features ""} args} {
        variable ROOM
        variable OPEN
        c muc join -jid $ROOM -nick me
        says [expr {$features eq "" ? $OPEN : $features}]
        c.conn feed [presence me self 1 {*}$args]
        update
    }
    proc state {} {
        variable ROOM
        list joined [c muc is_joined -jid $ROOM] joining [c muc IsJoining $ROOM] \
            leaving [c muc IsLeaving $ROOM] known [c muc IsKnown $ROOM] now [c muc InRoomNow $ROOM]
    }
    # The link lost under -autoreconnect (no <Disconnect>), and what follows it.
    proc linkLost {} {
        c.conn fire_state waiting
        update
    }
    proc up {resumed} {
        variable ME
        c.conn configure -bound-jid $ME/res
        c.conn fire_ready $resumed
        update
    }
}

namespace eval ::ms {
    # The room's word that its configuration changed.
    proc changed {{code 104}} {
        variable ROOM
        j message -type groupchat -from $ROOM {
            j x -ns http://jabber.org/protocol/muc#user { j status -code $code }
        }
    }
    proc reads {} {
        variable ROOM
        list [c muc RoomReasons $ROOM] heard [c muc Heard $ROOM] {*}[dict values [c muc MemberList $ROOM]]
    }
    proc listsAsked {} { llength [asked get http://jabber.org/protocol/muc#admin] }
    proc bookmark {autojoin} {
        variable ROOM
        c bookmarks item -jid $ROOM -autojoin $autojoin -nick me -onerror list
    }
    # The join out is refused.
    proc refuse {condition {type cancel}} {
        variable ROOM
        c.conn feed [j presence -from $ROOM/me -type error {
            j error -type $type { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
    }
    # A fresh stream up, the turn after its <Ready> not come yet.
    proc upNoIdle {} {
        variable ME
        c.conn configure -bound-jid $ME/res
        c.conn fire_ready 0
    }
}
