# XEP-0455 Service Outage Status (serverinfo.tcl, `account outage_status`,
# `account <ServiceOutage>`): the urn:xmpp:sos:0 form of the server's
# disco#info recorded in the account's store, replaced and dropped; the
# status fetched when a connect fails with a transport error, against
# tacky-core's tls-test-server (its /body route answers the document the
# test writes in the URL): good documents planned and not, a message in two
# languages, an empty one (the outage over), malformed JSON, a 404, an
# address that is not https, an auth refusal, the burst and the rate limit;
# and the event on the wire. The session is the mock conn.
package require tcltest
namespace import ::tcltest::*
package require tacky::core::wire
package require tacky::testhelpers

set ACC me@example.test

proc until {script {ms 8000}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $deadline} { return 0 }
        after 20 {set ::_tick 1}
        vwait ::_tick
    }
    return 1
}
proc pump {ms} { after $ms {set ::_pumped 1}; vwait ::_pumped }

# -- the HTTPS server ------------------------------------------------------------

testConstraint coreTls [expr {![catch {package require tacky::core}] && [info commands ::tacky::core::net::tls::import] ne ""}]
set tlsServerBin ""
if {[info exists ::env(TLS_TEST_SERVER)] && [file executable $::env(TLS_TEST_SERVER)]} {
    set tlsServerBin $::env(TLS_TEST_SERVER)
} else {
    # The cargo target dir, as test_http.tcl looks for it.
    set tackyRoot [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    set targets {}
    if {[info exists ::env(CARGO_TARGET_DIR)]} { lappend targets $::env(CARGO_TARGET_DIR) }
    lappend targets [file join $tackyRoot target] [file join $tackyRoot _build linux target]
    foreach target $targets {
        foreach profile {debug release} {
            set b [file join $target $profile examples tls-test-server]
            if {[file executable $b]} { set tlsServerBin $b; break }
        }
        if {$tlsServerBin ne ""} break
    }
}
set tlsPort ""
set tlsCert [file join [temporaryDirectory] tls-outage-[pid].pem]
if {[testConstraint coreTls] && $tlsServerBin ne ""} {
    set tlsPipe [open |[list $tlsServerBin --cert $tlsCert] r+]
    fconfigure $tlsPipe -buffering line
    if {[gets $tlsPipe line] > 0 && [regexp {^port (\d+)$} $line -> tlsPort]} {
        testConstraint tlsServer 1
    }
}

# Every byte but the unreserved ones as %XX of its UTF-8.
proc pct {s} {
    set out ""
    foreach b [split [encoding convertto utf-8 $s] ""] {
        if {[regexp {[A-Za-z0-9._~-]} $b]} {
            append out $b
        } else {
            append out [format %%%02X [scan $b %c]]
        }
    }
    return $out
}
# The address that answers $json as the status document.
proc doc_url {json} { return https://localhost:$::tlsPort/body?[pct $json] }
proc surl {path} { return https://localhost:$::tlsPort$path }

# -- the server's disco#info -------------------------------------------------------

proc sos_form {addresses} {
    j x -ns jabber:x:data -type result {
        j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:sos:0 }
        j field -var external-status-addresses -type list-multi {
            foreach a $addresses { j value -body $a }
        }
    }
}
proc other_form {} {
    j x -ns jabber:x:data -type result {
        j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/network/serverinfo }
        j field -var abuse-addresses { j value -body mailto:abuse@example.test }
    }
}

# Answer the newest disco#info get the client wrote to the domain (caps'
# on ready) with these forms.
proc answer_disco {forms} {
    set id ""
    foreach st [$::_client.conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @type] ne "get"} continue
        if {[xsearch $st -get @to] ne "example.test"} continue
        if {[xsearch $st query -ns http://jabber.org/protocol/disco#info -get node] eq ""} continue
        set id [xsearch $st -get @id]
    }
    if {$id eq ""} { error "no disco#info get to the domain written" }
    $::_client.conn feed [j iq -type result -id $id -from example.test {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category server -type im
            j feature -var http://jabber.org/protocol/disco#info
            foreach f $forms { j #as-is $f }
        }
    }]
}

# A fresh session: ready again (caps asks the domain anew), then the answer.
proc session {forms} {
    $::_client.conn fire_ready 0
    answer_disco $forms
}

proc outages {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "account" && [lindex $e 1] eq "<ServiceOutage>"} {
            lappend out [lrange $e 2 end]
        }
    }
    return $out
}
proc status {} { tacky account outage_status -acc $::ACC }
# The fetch is over: $n events seen, or the reason it read nothing.
proc wait_fetch {{n 1}} {
    until {[llength [outages]] >= $n || [dict get [status] error] ne ""}
}
proc stored {key} {
    [$::_client store] module_get_text [$::_client account_id] outage $key
}

set env_outage [tacky_env -mock conn -capture-emit 1 -account $ACC -bound-jid $ACC/res \
    -extra-setup {
        catch {tacky setting set -key tls_ca_file -value $::tlsCert}
        tacky setting set -key language -value en
    } -extra-cleanup {
        set ::tacky_serverinfo::OUTAGE_EVERY_MS [expr {5 * 60 * 1000}]
    }]

# -- the form ---------------------------------------------------------------------

test outage-form-recorded-from-the-servers-disco {the urn:xmpp:sos:0 form's external-status-addresses are recorded in the server's order, each once, another form beside it ignored, and kept in the account's store} \
    {*}$env_outage -body {
        set before [dict get [status] addresses]
        answer_disco [list [other_form] \
            [sos_form {https://status.example.test/s.json https://backup.example.test/s.json https://status.example.test/s.json}]]
        set after [status]
        list $before [dict get $after addresses] [dict get $after active] [dict get $after fetched_at] \
            [stored addresses]
    } -result {{} {https://status.example.test/s.json https://backup.example.test/s.json} 0 0 {https://status.example.test/s.json https://backup.example.test/s.json}}

test outage-form-replaced-dropped-and-kept-while-disconnected {a new session's other addresses replace the stored ones; a disconnect keeps them; a session whose disco has no sos form drops them} \
    {*}$env_outage -body {
        answer_disco [list [sos_form {https://a.example.test/s.json}]]
        session [list [sos_form {https://b.example.test/s.json}]]
        set replaced [dict get [status] addresses]
        $::_client.conn close
        set kept [dict get [status] addresses]
        session [list [other_form]]
        list $replaced $kept [dict get [status] addresses]
    } -result {https://b.example.test/s.json https://b.example.test/s.json {}}

test outage-status-of-no-account {outage_status names an account that exists} \
    {*}$env_outage -body {
        list [catch {tacky account outage_status -acc nobody@example.test} m] $m
    } -result {1 {Account doesn't exist: nobody@example.test}}

# -- the fetch ---------------------------------------------------------------------

test outage-fetched-on-a-failed-connect-planned {a transport failure fetches the document once: planned, its stamps as seconds, the message, stored and announced with the address} \
    -constraints tlsServer {*}$env_outage -body {
        set url [doc_url {{"planned": true, "beginning": "2021-01-12T01:01:01Z", "expected_end": "2021-01-12T05:00:00+02:00", "message": {"default": "Mise à jour", "en": "The server is being updated"}, "extra": [1, 2]}}]
        answer_disco [list [sos_form [list $url]]]
        set nothing [llength [outages]]
        $::_client.conn fire_connerror "connection refused"
        wait_fetch
        set e [lindex [outages] 0]
        set st [status]
        list $nothing [llength [outages]] [dict get $e -active] [dict get $e -planned] \
            [dict get $e -beginning] [dict get $e -expected_end] [dict get $e -message] \
            [expr {[dict get $e -url] eq $url}] [dict get $e -acc] \
            [dict get $st active] [dict get $st planned] [dict get $st message] \
            [dict get $st messages] [expr {[dict get $st url] eq $url}] \
            [expr {abs([clock seconds] - [dict get $st fetched_at]) < 60}] [dict get $st error]
    } -result {0 1 1 1 1610413261 1610420400 {The server is being updated} 1 me@example.test 1 1 {The server is being updated} {default {Mise à jour} en {The server is being updated}} 1 1 {}}

test outage-unplanned-and-missing-fields-tolerated {an unplanned outage with only its beginning: planned false, no end, no message} \
    -constraints tlsServer {*}$env_outage -body {
        answer_disco [list [sos_form [list [doc_url {{"beginning": "2026-10-05T10:00:00.250Z", "expected_end": "soon"}}]]]]
        $::_client.conn fire_connerror "no route to host"
        wait_fetch
        set e [lindex [outages] 0]
        list [dict get $e -active] [dict get $e -planned] [dict get $e -beginning] \
            [dict get $e -expected_end] [dict get $e -message] [dict get [status] messages]
    } -result {1 0 1791194400 0 {} {}}

test outage-message-in-the-users-language {the message is the one of the user's language, its primary subtag, else default, else en, else any; outage_status picks again under the language now} \
    -constraints tlsServer {*}$env_outage -body {
        tacky setting set -key language -value de-AT
        answer_disco [list [sos_form [list [doc_url {{"planned": false, "beginning": "2026-10-05T10:00:00Z", "message": {"default": "Server maintenance", "de": "Serverwartung", "fr-CA": "Entretien"}}}]]]]
        $::_client.conn fire_connerror "connection reset"
        wait_fetch
        set got [list [dict get [lindex [outages] 0] -message]]
        foreach lang {fr en {} FR-ca} {
            tacky setting set -key language -value $lang
            lappend got [dict get [status] message]
        }
        list $got [::tacky_serverinfo::PickMessage {es Hola en Hello} pt] \
            [::tacky_serverinfo::PickMessage {es Hola} pt] [::tacky_serverinfo::PickMessage {} en]
    } -result {{Serverwartung Entretien {Server maintenance} {Server maintenance} Entretien} Hello Hola {}}

test outage-cleared-when-the-document-is-empty {an empty object is the outage over: announced with active false, and the stored status follows} \
    -constraints tlsServer {*}$env_outage -body {
        set ::tacky_serverinfo::OUTAGE_EVERY_MS 0
        answer_disco [list [sos_form [list [doc_url {{"planned": true, "beginning": "2026-10-05T10:00:00Z"}}]]]]
        $::_client.conn fire_connerror "connection refused"
        wait_fetch 1
        session [list [sos_form [list [doc_url {{}}]]]]
        $::_client.conn fire_connerror "connection refused"
        wait_fetch 2
        set e [lindex [outages] 1]
        list [llength [outages]] [dict get [lindex [outages] 0] -active] [dict get $e -active] \
            [dict get $e -planned] [dict get $e -beginning] [dict get $e -message] \
            [dict get [status] active]
    } -result {2 1 0 0 0 {} 0}

test outage-malformed-json-and-a-404-read-nothing {not a JSON object and an HTTP error emit nothing, store nothing, and say why; the next address is tried after each} \
    -constraints tlsServer {*}$env_outage -body {
        set bad [doc_url {{"planned": tru}}]
        set arr [doc_url {[1, 2]}]
        answer_disco [list [sos_form [list $bad $arr [surl /status/404]]]]
        $::_client.conn fire_connerror "connection refused"
        wait_fetch
        set st [status]
        list [llength [outages]] [dict get $st active] [dict get $st url] \
            [string map [list $bad BAD $arr ARR [surl /status/404] 404] [dict get $st error]] \
            [stored status]
    } -result {0 0 {} {BAD: not a JSON object; ARR: not a JSON object; 404: HTTP 404} {}}

test outage-falls-through-to-an-address-that-answers {a failing address is passed over for the next, whose document is announced and leaves no error} \
    -constraints tlsServer {*}$env_outage -body {
        set good [doc_url {{"beginning": "2026-10-05T10:00:00Z"}}]
        answer_disco [list [sos_form [list [surl /status/500] $good]]]
        $::_client.conn fire_connerror "connection refused"
        wait_fetch
        list [llength [outages]] [expr {[dict get [lindex [outages] 0] -url] eq $good}] \
            [dict get [status] error]
    } -result {1 1 {}}

test outage-only-https-addresses {an http address (even this machine's) and any other scheme are refused without a request, and an https one after them is fetched} \
    -constraints tlsServer {*}$env_outage -body {
        set good [doc_url {{"planned": true}}]
        answer_disco [list [sos_form [list http://127.0.0.1:1/s.json ftp://example.test/s.json $good]]]
        $::_client.conn fire_connerror "connection refused"
        wait_fetch
        set ok [list [llength [outages]] [dict get [lindex [outages] 0] -planned]]
        session [list [sos_form {http://status.example.test/s.json}]]
        set ::tacky_serverinfo::OUTAGE_EVERY_MS 0
        $::_client.conn fire_connerror "connection refused"
        until {[dict get [status] error] ne ""}
        list $ok [llength [outages]] [dict get [status] error]
    } -result {{1 1} 1 {only https URLs: http://status.example.test/s.json}}

test outage-not-on-an-auth-refusal-nor-without-addresses {an auth refusal fetches nothing; a transport failure with no addresses known fetches nothing} \
    -constraints tlsServer {*}$env_outage -body {
        $::_client.conn fire_connerror "connection refused"
        pump 200
        set none [list [llength [outages]] [dict get [status] error]]
        answer_disco [list [sos_form [list [doc_url {{"planned": true}}]]]]
        $::_client.conn fire_autherror "not-authorized"
        pump 300
        list $none [llength [outages]] [dict get [status] error]
    } -result {{0 {}} 0 {}}

test outage-once-per-burst-and-rate-limited {failures of one burst fetch once; a new burst within OUTAGE_EVERY_MS fetches nothing until the limit has passed, then once; a burst after that once more} \
    -constraints tlsServer {*}$env_outage -body {
        answer_disco [list [sos_form [list [doc_url {{"planned": true}}]]]]
        $::_client.conn fire_connerror "connection refused"
        wait_fetch
        $::_client.conn fire_connerror "connection refused"
        $::_client.conn fire_connerror "connection timed out"
        pump 300
        set burst [llength [outages]]
        # Ready again, and failing again at once: the limit holds.
        $::_client.conn fire_ready 0
        $::_client.conn fire_connerror "connection refused"
        pump 300
        set limited [llength [outages]]
        # The limit passed (made 0 here): the burst's next failure fetches,
        # once.
        set ::tacky_serverinfo::OUTAGE_EVERY_MS 0
        $::_client.conn fire_connerror "connection refused"
        wait_fetch 2
        set passed [llength [outages]]
        $::_client.conn fire_connerror "connection refused"
        pump 300
        set sameBurst [llength [outages]]
        $::_client.conn fire_ready 0
        $::_client.conn fire_connerror "connection refused"
        wait_fetch 3
        list $burst $limited $passed $sameBurst [llength [outages]]
    } -result {1 1 2 2 3}

# -- the wire ---------------------------------------------------------------------

test outage-event-and-reply-on-the-wire {<ServiceOutage> crosses with its flags as booleans and its stamps as numbers; outage_status's reply likewise, its messages an object} \
    {*}$env_outage -body {
        list [::tacky::core::wire::jsonify convert account/<ServiceOutage> \
                {acc me@example.test active 1 planned 0 beginning 1610413261 expected_end 0 message {Down for 1 hour} url https://s.example/s.json}] \
            [::tacky::core::wire::jsonify convert account/outage_status \
                {addresses {https://s.example/s.json} url https://s.example/s.json fetched_at 5 active 0 planned 1 beginning 2 expected_end 3 message M messages {default M en E} error {}}]
    } -result {{{"acc":"me@example.test","active":true,"planned":false,"beginning":1610413261,"expected_end":0,"message":"Down for 1 hour","url":"https://s.example/s.json"}} {{"addresses":["https://s.example/s.json"],"url":"https://s.example/s.json","fetched_at":5,"active":false,"planned":true,"beginning":2,"expected_end":3,"message":"M","messages":{"default":"M","en":"E"},"error":""}}}

if {[info exists tlsPipe]} { catch {close $tlsPipe} }
file delete $tlsCert
