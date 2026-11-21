# XEP-0317 Hats (since 1.2.0, tacky/xmpp/modules/muc.tcl and hats.tcl): an
# occupant's hats read from their presence into Occupant.hats where the room
# advertises urn:xmpp:hats:0, and the room's six commands run through the
# adhoc module, single-stage or with the room's form sent back filled.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set hats_env [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

set ROOM room@muc.example.com
set HATS_NS urn:xmpp:hats:0
set CMD_NS http://jabber.org/protocol/commands

# Join $ROOM as `me`, the room advertising $features.
proc hats_join {features} {
    c muc join -jid $::ROOM -nick me
    set q ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq"
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    c.conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            foreach f $features { j feature -var $f }
        }
    }]
    c.conn feed [hats_presence me {} 1]
}

# An occupant's presence wearing $hats ({uri title ?hue?} ...).
proc hats_presence {nick hats {self 0}} {
    j presence -from $::ROOM/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            if {$self} { j status -code 110 }
        }
        if {[llength $hats]} {
            j hats -ns $::HATS_NS {
                foreach h $hats {
                    lassign $h uri title hue
                    if {$hue ne ""} {
                        j hat -uri $uri -title $title -hue $hue
                    } else {
                        j hat -uri $uri -title $title
                    }
                }
            }
        }
    }
}

proc hats_of {nick} {
    set o [c muc occupant -jid $::ROOM -nick $nick]
    dict getdef $o hats NONE
}

# The last command iq sent, and its answer.
proc last_command {} {
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st command -ns $::CMD_NS] ne ""} {
            set last $st
        }
    }
    return $last
}

proc answer_command {iq body} {
    c.conn feed [j iq -type result -from $::ROOM -id [xsearch $iq -get @id] $body]
}

proc capture {} {
    set ::got ""
    set ::err ""
    list -command [list apply {{r} { set ::got $r }}] \
        -onerror [list apply {{e} { set ::err $e }}]
}

test hats-an-occupants-hats-are-read-where-the-room-has-them \
    {in a room advertising urn:xmpp:hats:0 an occupant's presence fills Occupant.hats, the hue only where given} \
    {*}$hats_env -body {
        hats_join [list http://jabber.org/protocol/muc $HATS_NS]
        c.conn feed [hats_presence alice {{http://h.example/#host Host 327.25} {http://h.example/#pres Presenter}}]
        hats_of alice
    } -result {{uri http://h.example/#host title Host hue 327.25} {uri http://h.example/#pres title Presenter}}

test hats-a-room-without-hats-leaves-them-out \
    {in a room that does not advertise hats, a <hats/> is the occupant's own word and Occupant.hats stays absent} \
    {*}$hats_env -body {
        hats_join [list http://jabber.org/protocol/muc]
        c.conn feed [hats_presence mallory {{http://h.example/#owner Owner}}]
        hats_of mallory
    } -result NONE

test hats-an-occupant-without-hats-has-none \
    {an occupant wearing nothing has no hats field, even where the room has hats} \
    {*}$hats_env -body {
        hats_join [list http://jabber.org/protocol/muc $HATS_NS]
        c.conn feed [hats_presence bob {}]
        hats_of bob
    } -result NONE

test hats-a-new-presence-replaces-the-hats \
    {a later presence without the hat takes it off the occupant} \
    {*}$hats_env -body {
        hats_join [list http://jabber.org/protocol/muc $HATS_NS]
        c.conn feed [hats_presence alice {{http://h.example/#host Host}}]
        set before [hats_of alice]
        c.conn feed [hats_presence alice {}]
        list $before [hats_of alice]
    } -result {{{uri http://h.example/#host title Host}} NONE}

test hats-the-presence-event-carries-the-hats \
    {muc <Presence> hands the host the occupant with its hats} \
    {*}$hats_env -body {
        hats_join [list http://jabber.org/protocol/muc $HATS_NS]
        set ::seen ""
        set tag [tacky listen muc <Presence> [list apply {{a} {
            if {[dict get $a -nick] eq "alice"} { set ::seen [dict getdef [dict get $a -occupant] hats ""] }
        }}]]
        c.conn feed [hats_presence alice {{http://h.example/#host Host 10}}]
        tacky unlisten $tag
        set ::seen
    } -result {{uri http://h.example/#host title Host hue 10}}

test hats-list-runs-the-command-and-reads-the-table \
    {muc hats executes urn:xmpp:hats:commands:list on the room and answers its completed result's rows} \
    {*}$hats_env -body {
        c muc hats -jid $ROOM {*}[capture]
        set iq [last_command]
        answer_command $iq {
            j command -ns $::CMD_NS -node urn:xmpp:hats:commands:list -status completed -sessionid s1 {
                j x -ns jabber:x:data -type result {
                    j reported {
                        j field -var hats#title
                        j field -var hats#uri
                        j field -var hats#hue
                    }
                    j item {
                        j field -var hats#title { j value -body Host }
                        j field -var hats#uri { j value -body http://h.example/#host }
                        j field -var hats#hue { j value -body 327.255249 }
                    }
                    j item {
                        j field -var hats#title { j value -body Guest }
                        j field -var hats#uri { j value -body http://h.example/#guest }
                    }
                }
            }
        }
        list [xsearch $iq -get @to] [xsearch $iq -get @type] \
            [xsearch $iq command -get @node] [xsearch $iq command -get @action] $::got
    } -result {room@muc.example.com set urn:xmpp:hats:commands:list execute {{uri http://h.example/#host title Host hue 327.255249} {uri http://h.example/#guest title Guest}}}

test hats-assigned-hats-name-their-wearers \
    {muc assigned_hats reads list-assigned's rows with the wearer's JID} \
    {*}$hats_env -body {
        c muc assigned_hats -jid $ROOM {*}[capture]
        answer_command [last_command] {
            j command -ns $::CMD_NS -node urn:xmpp:hats:commands:list-assigned -status completed {
                j x -ns jabber:x:data -type result {
                    j item {
                        j field -var hats#jid { j value -body terry@example.edu }
                        j field -var hats#uri { j value -body http://h.example/#ta }
                        j field -var hats#title { j value -body Assistant }
                    }
                }
            }
        }
        set ::got
    } -result {{uri http://h.example/#ta title Assistant jid terry@example.edu}}

test hats-assign-fills-the-rooms-form-and-completes \
    {muc assign_hat executes, then sends the room's form back filled with hats#jid and hats#uri under its session, and answers the room's note} \
    {*}$hats_env -body {
        c muc assign_hat -jid $ROOM -user Terry@Example.edu/phone -uri http://h.example/#ta {*}[capture]
        set first [last_command]
        answer_command $first {
            j command -ns $::CMD_NS -node urn:xmpp:hats:commands:assign -status executing -sessionid s9 {
                j actions -execute complete { j complete }
                j x -ns jabber:x:data -type form {
                    j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:hats:commands }
                    j field -var hats#jid -type jid-single -required 1
                    j field -var hats#uri -type list-single -required 1 {
                        j option { j value -body http://h.example/#ta }
                    }
                }
            }
        }
        set second [last_command]
        answer_command $second {
            j command -ns $::CMD_NS -node urn:xmpp:hats:commands:assign -status completed -sessionid s9 {
                j note -type info -body "Hat assigned"
            }
        }
        set vals {}
        foreach f [xsearch $second command x field] {
            lappend vals [xsearch $f -get @var] [xsearch $f value -get body]
        }
        list [xsearch $first command x] [xsearch $second command -get @sessionid] \
            [xsearch $second command -get @action] $vals $::got
    } -result {{} s9 complete {FORM_TYPE urn:xmpp:hats:commands hats#jid terry@example.edu hats#uri http://h.example/#ta} {Hat assigned}}

test hats-create-sends-uri-title-and-hue \
    {muc create_hat fills hats#uri, hats#title and hats#hue, a field the room's form lacks added} \
    {*}$hats_env -body {
        c muc create_hat -jid $ROOM -uri http://h.example/#host -title Host -hue 12.5 {*}[capture]
        answer_command [last_command] {
            j command -ns $::CMD_NS -node urn:xmpp:hats:commands:create -status executing -sessionid c1 {
                j x -ns jabber:x:data -type form {
                    j field -var hats#title -type text-single
                    j field -var hats#uri -type text-single
                }
            }
        }
        set second [last_command]
        answer_command $second {
            j command -ns $::CMD_NS -node urn:xmpp:hats:commands:create -status completed -sessionid c1
        }
        set vals {}
        foreach f [xsearch $second command x field] {
            lappend vals [xsearch $f -get @var] [xsearch $f value -get body]
        }
        list $vals $::got $::err
    } -result {{hats#title Host hats#uri http://h.example/#host hats#hue 12.5} {} {}}

test hats-create-refuses-a-hue-out-of-range \
    {a hue past 360 is refused before anything is sent} \
    {*}$hats_env -body {
        set n [llength [c.conn get_written]]
        catch {c muc create_hat -jid $ROOM -uri u:1 -title T -hue 400 {*}[capture]} msg
        list $msg [expr {[llength [c.conn get_written]] - $n}]
    } -result {{muc create_hat: -hue is a hue angle, 0 to 360} 0}

test hats-a-single-stage-command-gets-its-values-at-once \
    {a room answering destroy's execute with a form-less executing stage gets hats#uri in a plain submit} \
    {*}$hats_env -body {
        c muc destroy_hat -jid $ROOM -uri http://h.example/#host {*}[capture]
        answer_command [last_command] {
            j command -ns $::CMD_NS -node urn:xmpp:hats:commands:destroy -status executing -sessionid d1
        }
        set second [last_command]
        answer_command $second {
            j command -ns $::CMD_NS -node urn:xmpp:hats:commands:destroy -status completed
        }
        list [xsearch $second command -get @action] [xsearch $second command x field -get @var] \
            [xsearch $second command x field value -get body] $::got
    } -result {execute hats#uri http://h.example/#host {}}

test hats-a-refusal-reaches-the-onerror \
    {the room's forbidden reaches -onerror in words} \
    {*}$hats_env -body {
        c muc unassign_hat -jid $ROOM -user bob@example.com -uri u:1 {*}[capture]
        set iq [last_command]
        c.conn feed [j iq -type error -from $ROOM -id [xsearch $iq -get @id] {
            j error -type auth {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Only admins"
            }
        }]
        list $::got [string match *Only*admins* $::err]
    } -result {{} 1}

test hats-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, the room's refusal (a room without XEP-0317 answers item-not-found) is an error <MethodError> naming the method, never silence} \
    {*}$hats_env -body {
        set ::me {}
        set tag [tacky listen error <MethodError> [list apply {{a} { lappend ::me $a }}]]
        set ::got NONE
        c muc create_hat -jid $ROOM -uri u:1 -title Host -command [list apply {{r} { set ::got $r }}]
        set iq [last_command]
        c.conn feed [j iq -type error -from $ROOM -id [xsearch $iq -get @id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        tacky unlisten $tag
        set e [lindex $::me 0]
        list $::got [llength $::me] [dict get $e -module] [dict get $e -method] \
            [expr {[dict get $e -acc] ne ""}]
    } -result {NONE 1 muc create_hat 1}

test hats-an-error-note-is-a-refusal \
    {a completed stage whose note is an error reaches -onerror with its text} \
    {*}$hats_env -body {
        c muc assign_hat -jid $ROOM -user bob@example.com -uri u:1 {*}[capture]
        answer_command [last_command] {
            j command -ns $::CMD_NS -node urn:xmpp:hats:commands:assign -status completed {
                j note -type error -body "Hats limit exceeded"
            }
        }
        list $::got $::err
    } -result {{} {Hats limit exceeded}}

test hats-the-room-must-be-a-bare-jid \
    {an occupant JID for the room is refused} \
    {*}$hats_env -body {
        catch {c muc hats -jid $ROOM/nick {*}[capture]} msg
        set msg
    } -result {muc: -jid is a room's bare JID}

test hats-the-uri-goes-into-the-rooms-hat-selection \
    {where the room's form picks the hat in a list-single `hat` (ejabberd's), the URI is sent there and no hats#uri is added} \
    {*}$hats_env -body {
        c muc unassign_hat -jid $ROOM -user bob@example.com -uri u:1 {*}[capture]
        answer_command [last_command] {
            j command -ns $::CMD_NS -node urn:xmpp:hats:commands:unassign -status executing -sessionid e1 {
                j actions -execute complete { j complete }
                j x -ns jabber:x:data -type form {
                    j field -var hats#jid -type jid-single -required 1
                    j field -var hat -type list-single {
                        j option -label Host { j value -body u:1 }
                    }
                }
            }
        }
        set vals {}
        foreach f [xsearch [last_command] command x field] {
            lappend vals [xsearch $f -get @var] [xsearch $f value -get body]
        }
        set vals
    } -result {hats#jid bob@example.com hat u:1}


test hats-an-empty-hue-is-no-hue \
    {ejabberd 26.09 writes hue='' for a hat made without one: the hat has no hue, not an empty one} \
    {*}$hats_env -body {
        hats_join [list http://jabber.org/protocol/muc $HATS_NS]
        c.conn feed [j presence -from $::ROOM/alice {
            j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
            j hats -ns $::HATS_NS { j hat -uri u:host -title Host -hue "" }
        }]
        hats_of alice
    } -result {{uri u:host title Host}}

test hats-one-hat-per-uri \
    {the same hat twice (its title in two xml:lang, XEP-0317 3.1) is shown once, the first} \
    {*}$hats_env -body {
        hats_join [list http://jabber.org/protocol/muc $HATS_NS]
        c.conn feed [j presence -from $::ROOM/alice {
            j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
            j hats -ns $::HATS_NS {
                j hat -uri u:host -title Host -hue 10 @xml:lang en
                j hat -uri u:host -title Gastgeber -hue 10 @xml:lang de
                j hat -uri u:guest -title Guest
            }
        }]
        hats_of alice
    } -result {{uri u:host title Host hue 10} {uri u:guest title Guest}}

test hats-shown-once-the-room-says-it-has-them \
    {a presence read before the room's disco#info answered keeps its hats back, and they are told (<Presence>) once the answer says urn:xmpp:hats:0} \
    {*}$hats_env -body {
        c muc join -jid $ROOM -nick me
        set q ""
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "iq"
                    && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
                set q $st
            }
        }
        c.conn feed [hats_presence alice {{u:host Host 200}}]
        set before [hats_of alice]
        set ::seen NONE
        set tag [tacky listen muc <Presence> [list apply {{a} {
            if {[dict get $a -nick] eq "alice"} { set ::seen [dict getdef [dict get $a -occupant] hats ""] }
        }}]]
        c.conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Room
                j feature -var http://jabber.org/protocol/muc
                j feature -var $::HATS_NS
            }
        }]
        tacky unlisten $tag
        list $before $::seen [hats_of alice]
    } -result {NONE {{uri u:host title Host hue 200}} {{uri u:host title Host hue 200}}}

test hats-a-destroyed-hat-leaves-its-wearers \
    {once our destroy completes the hat is off every occupant here, told as <Presence>, though the room sends no presence for a wearer whose only hat it was (ejabberd 26.09)} \
    {*}$hats_env -body {
        hats_join [list http://jabber.org/protocol/muc $HATS_NS]
        c.conn feed [hats_presence alice {{u:host Host}}]
        c.conn feed [hats_presence bob {{u:host Host} {u:guest Guest}}]
        set ::seen {}
        set tag [tacky listen muc <Presence> [list apply {{a} {
            lappend ::seen [dict get $a -nick] [dict getdef [dict get $a -occupant] hats NONE]
        }}]]
        c muc destroy_hat -jid $ROOM -uri u:host {*}[capture]
        answer_command [last_command] {
            j command -ns $::CMD_NS -node urn:xmpp:hats:commands:destroy -status completed
        }
        tacky unlisten $tag
        list [hats_of alice] [hats_of bob] [lsort -stride 2 $::seen]
    } -result {NONE {{uri u:guest title Guest}} {alice NONE bob {{uri u:guest title Guest}}}}

test hats-room-info-says-hats-and-their-hash \
    {room_info has hats (urn:xmpp:hats:0) and hats_hash (muc#roominfo hats#hash, XEP-0317 2)} \
    {*}$hats_env -body {
        c muc join -jid $ROOM -nick me
        set q ""
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "iq"
                    && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
                set q $st
            }
        }
        c.conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Room
                j feature -var $::HATS_NS
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/muc#roominfo }
                    j field -var hats#hash -type text-single { j value -body d0f8d96e }
                }
            }
        }]
        set i [c muc room_info -jid $ROOM]
        list [dict get $i hats] [dict get $i hats_hash]
    } -result {1 d0f8d96e}
