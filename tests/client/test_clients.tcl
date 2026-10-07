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
    } -result {get list {{id zeiP41 type session connected 1 first_seen 2023-04-06T14:26:08Z last_seen 2023-04-06T14:37:25Z software Gajim uri https://gajim.org/ device {Juliet's laptop} auth {password fast} permission unrestricted} {id grant/7 type access connected 0 first_seen 2024-01-01T00:00:00Z last_seen 2024-02-01T00:00:00Z software Cheogram uri https://cheogram.com/ device Phone auth grant permission restricted}}}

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
    } -result {{id bare1 type session connected 0 first_seen {} last_seen {} software {} uri {} device {} auth {} permission {}}}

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

test clients-list-reply-crosses-the-wire-typed \
    {tacky::core::wire sends connected as a JSON bool and auth as an array, one name or none included} \
    -body {
        package require tacky::core::wire
        ::tacky::core::wire::jsonify convert clients/list \
            {{id a type session connected 1 auth password} {id b type access connected 0 auth {}}}
    } -result {[{"id":"a","type":"session","connected":true,"auth":["password"]},{"id":"b","type":"access","connected":false,"auth":[]}]}
