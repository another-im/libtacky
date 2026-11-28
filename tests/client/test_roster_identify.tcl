# Tests for roster identify (identify.tcl): what an address is before it is
# added as a contact or a link to it is opened -- a room, a MUX room or
# channel, a XEP-0369 channel, a person on a server that answers, a
# gateway's user, a server or component, an address whose server cannot be
# reached, or no address at all -- from the domain's and the bare JID's
# disco#info; and roster add refusing an address no one could be.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set identify_common [tacky_env -mock conn \
    -account user@example.com \
    -bound-jid user@example.com/res1 \
    -extra-setup {$::_client.conn clear}]

namespace eval ::test::identify {
    namespace export asked idTo answer refuse ask got
    variable INFO http://jabber.org/protocol/disco#info

    # The disco#info requests written, {to id} each, in order.
    proc asked {} {
        variable INFO
        set out {}
        foreach iq [$::_client.conn get_written] {
            if {[xsearch $iq query -ns $INFO] ne ""} {
                lappend out [list [xsearch $iq -get @to] [xsearch $iq -get @id]]
            }
        }
        return $out
    }

    # The id of the disco#info written to $to.
    proc idTo {to} {
        foreach a [asked] { if {[lindex $a 0] eq $to} { return [lindex $a 1] } }
        error "no disco#info to $to"
    }

    # Answer the disco#info to $to with identities {{category type name} ..},
    # features and forms {{FORM_TYPE {var value ..}} ..}.
    proc answer {to ids {features {}} {forms {}}} {
        variable INFO
        $::_client.conn feed [j iq -type result -id [idTo $to] -from $to {
            j query -ns $INFO {
                foreach i $ids {
                    lassign $i c t n
                    if {$n eq ""} { j identity -category $c -type $t } else { j identity -category $c -type $t -name $n }
                }
                foreach f $features { j feature -var $f }
                foreach f $forms {
                    lassign $f ft fields
                    j x -ns jabber:x:data -type result {
                        j field -var FORM_TYPE -type hidden { j value -body $ft }
                        foreach {var value} $fields { j field -var $var { j value -body $value } }
                    }
                }
            }
        }]
        update idletasks
    }

    # Refuse the disco#info to $to with $condition (type $type), $text.
    proc refuse {to condition {type cancel} {text ""}} {
        $::_client.conn feed [j iq -type error -id [idTo $to] -from $to {
            j error -type $type {
                j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
                if {$text ne ""} { j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text }
            }
        }]
        update idletasks
    }

    # Start an identify; its answer lands in ::idAnswer.
    proc ask {address args} {
        set ::idAnswer ""
        tacky roster identify -acc user@example.com -address $address {*}$args \
            -command {apply {{r} { set ::idAnswer $r }}}
        update idletasks
    }

    # The answer's fields named.
    proc got {args} {
        lmap k $args { dict get $::idAnswer $k }
    }
}
namespace import ::test::identify::*

# -- no address at all ---------------------------------------------------------

test roster-identify-a-space-inside-is-no-address \
    {an address with a space inside is invalid at once, nothing asked} \
    {*}$identify_common \
    -body {
        ask "user name@jabber.fr"
        list {*}[got kind jid reason] [llength [asked]]
    } -result {invalid {} syntax 0}

test roster-identify-outer-space-is-dropped \
    {the space a paste carries after an address is dropped: the address itself is asked about} \
    {*}$identify_common \
    -body {
        ask "username@jabber.fr "
        lsort [lmap a [asked] { lindex $a 0 }]
    } -result {jabber.fr username@jabber.fr}

test roster-identify-empty-parts-are-no-address \
    {an empty name before the @, an empty server and an empty label of a server are each invalid} \
    {*}$identify_common \
    -body {
        set out {}
        foreach a {@jabber.fr user@ user@jabber..fr user@-jabber.fr "" user@jab_ber.fr} {
            ask $a
            lappend out [got kind]
        }
        list $out [llength [asked]]
    } -result {{invalid invalid invalid invalid invalid invalid} 0}

test roster-identify-the-servers-jid-malformed-is-invalid \
    {a domain the server refuses as jid-malformed (an IDNA failure) is an invalid address} \
    {*}$identify_common \
    -body {
        ask user@xn--bad.example
        refuse xn--bad.example jid-malformed modify
        refuse user@xn--bad.example jid-malformed modify
        got kind reason
    } -result {invalid jid-malformed}

# -- rooms ---------------------------------------------------------------------

test roster-identify-a-room-is-a-room \
    {xmpp:kapital@conference... without ?join: the bare JID names a conference, so it is a room, never a person} \
    {*}$identify_common \
    -body {
        ask xmpp:kapital@conference.another.im
        answer conference.another.im {{conference text Chatrooms}} {http://jabber.org/protocol/muc}
        answer kapital@conference.another.im {{conference text Kapital}} {http://jabber.org/protocol/muc muc_public}
        got kind jid protocol name exists
    } -result {room kapital@conference.another.im muc Kapital 1}

test roster-identify-a-name-no-room-has-at-a-room-service-is-a-room \
    {a localpart at a MUC service whose room does not exist is a room that does not exist yet} \
    {*}$identify_common \
    -body {
        ask nosuch@conference.example.com
        answer conference.example.com {{conference text Chatrooms}} {http://jabber.org/protocol/muc}
        refuse nosuch@conference.example.com item-not-found
        got kind protocol exists reason
    } -result {room muc 0 item-not-found}

test roster-identify-a-mux-room-names-itself \
    {a room whose disco#info carries MUX's #room form is a MUX room, its own mux_room} \
    {*}$identify_common \
    -body {
        ask lobby@mux.example.com
        answer mux.example.com {{conference text MUX}} {https://ns.another.im/mux/0 http://jabber.org/protocol/muc}
        answer lobby@mux.example.com {{conference text Lobby}} {http://jabber.org/protocol/muc} \
            {{https://ns.another.im/mux/0#room {members 3}}}
        got kind protocol mux_room
    } -result {room mux lobby@mux.example.com}

test roster-identify-a-mux-channel-names-its-room \
    {a MUX channel's #channel form names the room it belongs to} \
    {*}$identify_common \
    -body {
        ask news@mux.example.com
        answer mux.example.com {{conference text MUX}} {https://ns.another.im/mux/0}
        answer news@mux.example.com {{conference text News}} {http://jabber.org/protocol/muc} \
            {{https://ns.another.im/mux/0#channel {room Lobby@mux.example.com kind text}}}
        got kind protocol mux_room
    } -result {room mux lobby@mux.example.com}

test roster-identify-a-mix-channel-is-a-room \
    {a XEP-0369 channel (conference/mix) is a room of protocol mix} \
    {*}$identify_common \
    -body {
        ask coven@mix.example.com
        answer mix.example.com {{conference mix MIX}} {urn:xmpp:mix:core:1}
        answer coven@mix.example.com {{conference mix Coven}} {urn:xmpp:mix:core:1}
        got kind protocol exists
    } -result {room mix 1}

# -- people --------------------------------------------------------------------

test roster-identify-a-user-on-a-server-that-answers \
    {a localpart at a server that answers, its bare JID refused as servers refuse strangers, is a user} \
    {*}$identify_common \
    -body {
        ask Alice@Jabber.FR
        answer jabber.fr {{server im {}}} {http://jabber.org/protocol/disco#info}
        refuse alice@jabber.fr service-unavailable
        got kind jid category type reason
    } -result {user alice@jabber.fr {} {} {}}

test roster-identify-a-gateways-user \
    {a localpart at a XEP-0100 gateway is the gateway's user, the gateway named} \
    {*}$identify_common \
    -body {
        ask 12345@tg.example.com
        answer tg.example.com {{gateway telegram Telegram}} {jabber:iq:gateway jabber:iq:register}
        refuse 12345@tg.example.com item-not-found
        got kind gateway type
    } -result {gateway tg.example.com telegram}

test roster-identify-a-group-on-a-gateway-is-a-room \
    {a gateway's group that answers as a conference is a room, not the gateway's user} \
    {*}$identify_common \
    -body {
        ask -100123@tg.example.com
        answer tg.example.com {{gateway telegram Telegram} {conference text Groups}} {jabber:iq:gateway}
        answer -100123@tg.example.com {{conference text Friends}} {http://jabber.org/protocol/muc}
        got kind protocol
    } -result {room muc}

test roster-identify-a-user-of-a-gateway-that-also-carries-rooms \
    {a gateway that carries its network's groups as rooms still has people: a name there that is no room is its user} \
    {*}$identify_common \
    -body {
        ask 555@tg.example.com
        answer tg.example.com {{gateway telegram Telegram} {conference text Groups}} {jabber:iq:gateway http://jabber.org/protocol/muc}
        refuse 555@tg.example.com service-unavailable
        got kind gateway
    } -result {gateway tg.example.com}

# -- services ------------------------------------------------------------------

test roster-identify-a-server-is-a-service \
    {an address with no localpart is a service, the server's identity named; only the domain is asked} \
    {*}$identify_common \
    -body {
        ask jabber.fr
        answer jabber.fr {{server im Jabber.fr}}
        list {*}[got kind category type protocol] [llength [asked]]
    } -result {service server im {} 1}

test roster-identify-a-room-service-says-which \
    {a MUC service with no localpart is a service of protocol muc} \
    {*}$identify_common \
    -body {
        ask conference.example.com
        answer conference.example.com {{conference text Chatrooms}} {http://jabber.org/protocol/muc}
        got kind protocol category
    } -result {service muc conference}

test roster-identify-a-mux-service-says-mux \
    {a MUX service is a service of protocol mux} \
    {*}$identify_common \
    -body {
        ask mux.example.com
        answer mux.example.com {{conference text MUX}} {https://ns.another.im/mux/0}
        got kind protocol
    } -result {service mux}

# -- unreachable ---------------------------------------------------------------

test roster-identify-a-server-that-does-not-exist-is-unreachable \
    {remote-server-not-found for the domain: unreachable, with the server's words} \
    {*}$identify_common \
    -body {
        ask friend@no-such-server.example
        refuse no-such-server.example remote-server-not-found cancel "Host unknown"
        refuse friend@no-such-server.example remote-server-not-found cancel "Host unknown"
        got kind jid reason text
    } -result {unreachable friend@no-such-server.example remote-server-not-found {Host unknown}}

test roster-identify-no-answer-at-all-is-unreachable \
    {nothing back within the bound is remote-server-timeout: unreachable} \
    {*}$identify_common \
    -body {
        set keep $::tacky_roster::IDENTIFY_TIMEOUT_MS
        set ::tacky_roster::IDENTIFY_TIMEOUT_MS 50
        try {
            ask friend@slow.example
            set deadline [expr {[clock milliseconds] + 5000}]
            while {$::idAnswer eq "" && [clock milliseconds] < $deadline} {
                after 20 { set ::_tick 1 }
                vwait ::_tick
            }
        } finally {
            set ::tacky_roster::IDENTIFY_TIMEOUT_MS $keep
        }
        got kind reason
    } -result {unreachable remote-server-timeout}

test roster-identify-bounds \
    {each disco#info is bounded at 5 s; an unreachable answer is kept 30 s, others 10 minutes} \
    -body {
        list $::tacky_roster::IDENTIFY_TIMEOUT_MS \
            $::tacky_roster::IDENTIFY_KEEP_UNREACHABLE_MS $::tacky_roster::IDENTIFY_KEEP_MS
    } -result {5000 30000 600000}

# -- kept answers --------------------------------------------------------------

test roster-identify-an-answer-is-kept \
    {a second ask is answered from the kept answer, nothing sent; refresh asks again} \
    {*}$identify_common \
    -body {
        ask room@conference.example.com
        answer conference.example.com {{conference text Chatrooms}}
        answer room@conference.example.com {{conference text Room}}
        $::_client.conn clear
        ask room@conference.example.com
        set again [list [got kind] [llength [asked]]]
        ask room@conference.example.com -refresh 1
        list $again [llength [asked]]
    } -result {{room 0} 2}

test roster-identify-asks-meanwhile-wait-for-one-answer \
    {two asks while the first is out send one pair of requests and both are answered} \
    {*}$identify_common \
    -body {
        set ::both {}
        foreach n {1 2} {
            tacky roster identify -acc user@example.com -address bob@example.com \
                -command {apply {{r} { lappend ::both [dict get $r kind] }}}
        }
        update idletasks
        set n [llength [asked]]
        answer example.com {{server im {}}}
        refuse bob@example.com service-unavailable
        list $n $::both
    } -result {2 {user user}}

# -- roster add ----------------------------------------------------------------

test roster-add-refuses-an-address-no-one-could-be \
    {roster add refuses an address with a resource and one with an empty name, and sends nothing} \
    {*}$identify_common \
    -body {
        set out {}
        foreach a {alice@example.com/phone @example.com} {
            lappend out [catch {$::_client roster add -jid $a}]
        }
        list $out [llength [$::_client.conn get_written]]
    } -result {{1 1} 0}

test roster-add-still-takes-a-gateway \
    {a bare domain (a gateway) is still added} \
    {*}$identify_common \
    -body {
        $::_client roster add -jid tg.example.com
        expr {[llength [$::_client.conn get_written]] > 0}
    } -result 1

test roster-identify-parse-reads-a-link-and-lets-a-resource-go \
    {an xmpp: URI is read for its address, its query left, a resource let go} \
    -body {
        list [::tacky::identify::parse "xmpp:kapital@conference.another.im?join"] \
            [::tacky::identify::parse "Romeo@Example.COM/orchard"] \
            [lindex [::tacky::identify::parse "xmpp:"] 0]
    } -result {{jid kapital@conference.another.im} {jid romeo@example.com} error}
