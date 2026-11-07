# Tests for tacky_clients (XEP-0494 Client Access Management)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set clients_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res]

proc clients_reply {id args} {
    j iq -type result -id $id {*}$args {
        j clients -ns urn:xmpp:cam:0 {
            j client -connected true -id zeiP41 -type session {
                j first-seen -body 2023-04-06T14:26:08Z
                j last-seen -body 2023-04-06T14:37:25Z
                j auth { j password; j fast }
                j permission -status unrestricted
                j user-agent {
                    j software -body Gajim
                    j uri -body https://gajim.org/
                    j device -body "Juliet's laptop"
                }
            }
            j client -connected false -id grant/7 -type access {
                j first-seen -body 2024-01-01T00:00:00Z
                j last-seen -body 2024-02-01T00:00:00Z
                j auth { j grant }
                j permission -status restricted
                j user-agent {
                    j software -body Cheogram
                    j uri -body https://cheogram.com/
                    j device -body Phone
                }
            }
        }
    }
}

proc last_written {} { lindex [c.conn get_written] end }

test clients-list-parses-every-field-of-every-client \
    {list asks <list xmlns='urn:xmpp:cam:0'/> and answers each client with all its fields} \
    {*}$clients_common \
    -body {
        set ::got none
        c clients list -command {apply {{l} { set ::got $l }}}
        set iq [last_written]
        c.conn feed [clients_reply [xsearch $iq -get @id] -from user@test.example.com]
        update idletasks
        list [xsearch $iq -get @type] [xsearch $iq list -ns urn:xmpp:cam:0 -get tag] $::got
    } -result {get list {{id zeiP41 type session connected 1 first_seen 2023-04-06T14:26:08Z last_seen 2023-04-06T14:37:25Z software Gajim uri https://gajim.org/ device {Juliet's laptop} auth {password fast} permission unrestricted sessions {} push {} last_ip {}} {id grant/7 type access connected 0 first_seen 2024-01-01T00:00:00Z last_seen 2024-02-01T00:00:00Z software Cheogram uri https://cheogram.com/ device Phone auth grant permission restricted sessions {} push {} last_ip {}}}}

test clients-list-reply-from-a-stranger-is-ignored \
    {a list reply carrying our id but sent by someone other than our server is not taken} \
    {*}$clients_common \
    -body {
        set ::got none
        c clients list -command {apply {{l} { set ::got $l }}}
        c.conn feed [clients_reply [xsearch [last_written] -get @id] -from mallory@evil.example]
        update idletasks
        set ::got
    } -result none

test clients-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused list is an error <MethodError> naming the method and the account, never silence} \
    {*}$clients_common \
    -body {
        set ::got NONE
        set me [method_errors {
            c clients list -command {apply {{l} { set ::got ok }}}
            c.conn feed [j iq -type error -id [xsearch [last_written] -get @id] {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update idletasks
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc]
    } -result {NONE 1 clients list user@test.example.com}

test clients-list-error-reply-is-an-error \
    {an error answer to list reaches -onerror with the server's text} \
    {*}$clients_common \
    -body {
        set ::err none
        c clients list -command {apply {{l} { set ::err ok }}} \
            -onerror {apply {{m} { set ::err $m }}}
        c.conn feed [j iq -type error -id [xsearch [last_written] -get @id] {
            j error -type auth {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Not allowed"
            }
        }]
        update idletasks
        set ::err
    } -result {Not allowed}

test clients-list-asks-again-in-prosodys-namespace \
    {a server with no urn:xmpp:cam:0 is asked again in mod_client_management's namespace, whose reply is parsed and whose bearer-token is a grant} \
    {*}$clients_common \
    -body {
        set ::got none
        c clients list -command {apply {{l} { set ::got $l }}}
        c.conn feed [j iq -type error -id [xsearch [last_written] -get @id] {
            j error -type cancel {
                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        set iq [last_written]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] {
            j clients -ns xmpp:prosody.im/protocol/manage-clients {
                j client -connected false -id grant/9 -type access {
                    j auth { j bearer-token }
                }
            }
        }]
        update idletasks
        list [xsearch $iq list -ns xmpp:prosody.im/protocol/manage-clients -get tag] \
            [dict get [lindex $::got 0] auth]
    } -result {list grant}

test clients-list-missing-children-are-empty-strings \
    {a client with no dates, user agent, auth or permission parses with empty values} \
    {*}$clients_common \
    -body {
        set ::got none
        c clients list -command {apply {{l} { set ::got $l }}}
        c.conn feed [j iq -type result -id [xsearch [last_written] -get @id] {
            j clients -ns urn:xmpp:cam:0 {
                j client -id bare1 -type session
            }
        }]
        update idletasks
        set ::got
    } -result {{id bare1 type session connected 0 first_seen {} last_seen {} software {} uri {} device {} auth {} permission {} sessions {} push {} last_ip {}}}

test clients-revoke-success-answers-empty \
    {revoke sends <revoke id/> and an empty result answers ""} \
    {*}$clients_common \
    -body {
        set ::got none
        c clients revoke -id HjEEr45 -command {apply {{r} { set ::got [list ok $r] }}}
        set iq [last_written]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id]]
        update idletasks
        list [xsearch $iq -get @type] [xsearch $iq revoke -ns urn:xmpp:cam:0 -get @id] $::got
    } -result {set HjEEr45 {ok {}}}

test clients-revoke-password-client-says-change-the-password \
    {a revoke refused with password-reset-required explains that only a password change removes the client, and is not asked again} \
    {*}$clients_common \
    -body {
        set ::err none
        c clients revoke -id pw1 -onerror {apply {{m} { set ::err $m }}}
        c.conn feed [j iq -type error -id [xsearch [last_written] -get @id] {
            j error -type cancel {
                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j password-reset-required -ns urn:xmpp:cam:0
            }
        }]
        update idletasks
        list [xsearch [last_written] revoke -ns urn:xmpp:cam:0 -get @id] $::err
    } -match glob -result {pw1 {*signed in with the account's password*account change_password*}}

# The example of anotherim-server's mod_client_access README, and a client
# not connected with only its last address (store_ip on).
proc clients_cam_reply {id} {
    j iq -type result -id $id -from user@test.example.com {
        j clients -ns urn:xmpp:cam:0 {
            j client -connected true -id cP1q -type session {
                j first-seen -body 2026-10-20T08:12:03Z
                j last-seen -body 2026-10-27T09:30:00Z
                j auth { j fast; j password }
                j permission -status unrestricted
                j user-agent { j software -body another.im; j device -body "Pixel 8" }
                j session -ns urn:tacky:client-access:0 -resource another.im.Ab3dE \
                    -ip 203.0.113.9 -state hibernated -since 2026-10-27T07:58:41Z -conn c2s_tls
                j push -ns urn:tacky:client-access:0 -service push.another.im
            }
            j client -connected false -id cQ7z -type access {
                j last-seen -body 2026-10-25T18:02:11Z
                j auth { j fast }
                j permission -status unrestricted
                j last-address -ns urn:tacky:client-access:0 -ip 198.51.100.4
            }
            j client -connected true -id cR2 -type session {
                j session -ns urn:tacky:client-access:0 -resource res -ip 2001:db8::1 \
                    -state online -since 2026-10-27T09:00:00Z -conn websocket
                j session -ns urn:tacky:client-access:0 -resource other -state online
                j push -ns urn:tacky:client-access:0 -service push.another.im
                j push -ns urn:tacky:client-access:0 -service fcm.example.net
                j session -ns urn:xmpp:cam:0 -resource wrongns -state online
            }
        }
    }
}

proc clients_cam_list {} {
    set ::got none
    c clients list -command {apply {{l} { set ::got $l }}}
    c.conn feed [clients_cam_reply [xsearch [last_written] -get @id]]
    update idletasks
    return $::got
}

test clients-list-server-readme-example \
    {the mod_client_access README's client: a hibernated session with its resource, address, start and connection type, and one push service} \
    {*}$clients_common \
    -body {
        set r [lindex [clients_cam_list] 0]
        list [dict get $r id] [dict get $r software] [dict get $r device] \
            [dict get $r sessions] [dict get $r push] [dict get $r last_ip]
    } -result {cP1q another.im {Pixel 8} {{resource another.im.Ab3dE ip 203.0.113.9 state hibernated since 2026-10-27T07:58:41Z conn c2s_tls}} push.another.im {}}

test clients-list-last-address-of-a-client-not-connected \
    {<last-address/> is last_ip; no session or push is empty lists} \
    {*}$clients_common \
    -body {
        set r [lindex [clients_cam_list] 1]
        list [dict get $r connected] [dict get $r sessions] [dict get $r push] [dict get $r last_ip]
    } -result {0 {} {} 198.51.100.4}

test clients-list-several-sessions-and-pushes \
    {every <session/> and <push/> in order, a missing attribute "", one in another namespace not read} \
    {*}$clients_common \
    -body {
        set r [lindex [clients_cam_list] 2]
        list [dict get $r sessions] [dict get $r push] [dict get $r last_ip]
    } -result {{{resource res ip 2001:db8::1 state online since 2026-10-27T09:00:00Z conn websocket} {resource other ip {} state online since {} conn {}}} {push.another.im fcm.example.net} {}}

test clients-list-this-device-by-bound-resource \
    {the session whose resource is the bound JID's marks this device} \
    {*}$clients_common \
    -body {
        c.conn fire_ready 0
        set res [jid resource [c.conn cget -bound-jid]]
        set mine {}
        foreach r [clients_cam_list] {
            foreach s [dict get $r sessions] {
                if {[dict get $s resource] eq $res} { lappend mine [dict get $r id] [dict get $s state] }
            }
        }
        set mine
    } -result {cR2 online}

proc clients_supported {} {
    set ::sup none
    c clients supported -command {apply {{b} { set ::sup $b }}}
    update idletasks
    return $::sup
}

# Answers the account's own disco#info (the bare JID's, pubsub's ask on
# <Ready>) with $features.
proc clients_own_disco {features} {
    foreach iq [c.conn get_written] {
        if {[dict get $iq tag] ne "iq" || [xsearch $iq -get @to] ne "user@test.example.com"} continue
        if {[llength [xsearch $iq query -ns http://jabber.org/protocol/disco#info]] == 0} continue
        c.conn feed [j iq -type result -from user@test.example.com -id [xsearch $iq -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category account -type registered
                j identity -category pubsub -type pep
                foreach f $features { j feature -var $f }
            }
        }]
    }
    update idletasks
}

proc clients_lists_written {} {
    set n 0
    foreach iq [c.conn get_written] {
        if {[llength [xsearch $iq list]]} { incr n }
    }
    return $n
}

proc clients_service_unavailable {} {
    c.conn feed [j iq -type error -id [xsearch [last_written] -get @id] {
        j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    update idletasks
}

test clients-supported-from-the-accounts-disco \
    {urn:xmpp:cam:0 in the account's disco#info (mod_client_access) answers 1 without asking for the list} \
    {*}$clients_common \
    -body {
        c.conn fire_ready 0
        clients_own_disco {urn:xmpp:cam:0 urn:xmpp:mam:2}
        list [clients_supported] [clients_lists_written]
    } -result {1 0}

test clients-supported-a-list-answered-is-yes \
    {no feature advertised (Prosody's way): a <list/> answered with <clients/> is 1} \
    {*}$clients_common \
    -body {
        c.conn fire_ready 0
        clients_own_disco {urn:xmpp:mam:2}
        set ::sup none
        c clients supported -command {apply {{b} { set ::sup $b }}}
        set iq [last_written]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] { j clients -ns urn:xmpp:cam:0 }]
        update idletasks
        list [xsearch $iq list -ns urn:xmpp:cam:0 -get tag] $::sup
    } -result {list 1}

test clients-supported-prosodys-namespace-answered-is-yes \
    {urn:xmpp:cam:0 unknown, Prosody's mod_client_management answering its own namespace is 1} \
    {*}$clients_common \
    -body {
        set ::sup none
        c clients supported -command {apply {{b} { set ::sup $b }}}
        clients_service_unavailable
        set iq [last_written]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] {
            j clients -ns xmpp:prosody.im/protocol/manage-clients
        }]
        update idletasks
        list [xsearch $iq list -ns xmpp:prosody.im/protocol/manage-clients -get tag] $::sup
    } -result {list 1}

test clients-supported-neither-namespace-is-no \
    {both namespaces refused: 0, and no error} \
    {*}$clients_common \
    -body {
        set ::sup none
        c clients supported -command {apply {{b} { set ::sup $b }}} \
            -onerror {apply {{m} { set ::sup err }}}
        clients_service_unavailable
        clients_service_unavailable
        set ::sup
    } -result 0

test clients-list-reply-crosses-the-wire-typed \
    {tacky::core::wire sends connected as a JSON bool and auth as an array, one name or none included} \
    -body {
        package require tacky::core::wire
        ::tacky::core::wire::jsonify convert clients/list \
            {{id a type session connected 1 auth password} {id b type access connected 0 auth {}}}
    } -result {[{"id":"a","type":"session","connected":true,"auth":["password"]},{"id":"b","type":"access","connected":false,"auth":[]}]}

test clients-list-extras-cross-the-wire-typed \
    {sessions go as an array of objects, push as an array, last_ip as a string} \
    -body {
        package require tacky::core::wire
        ::tacky::core::wire::jsonify convert clients/list \
            {{id a connected 1 sessions {{resource r ip 203.0.113.9 state hibernated since 2026-10-27T07:58:41Z conn c2s_tls}} push push.another.im last_ip {}}
             {id b connected 0 sessions {} push {} last_ip 198.51.100.4}}
    } -result {[{"id":"a","connected":true,"sessions":[{"resource":"r","ip":"203.0.113.9","state":"hibernated","since":"2026-10-27T07:58:41Z","conn":"c2s_tls"}],"push":["push.another.im"],"last_ip":""},{"id":"b","connected":false,"sessions":[],"push":[],"last_ip":"198.51.100.4"}]}
