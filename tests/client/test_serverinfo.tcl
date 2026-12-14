# account server_info and account xml_console (serverinfo.tcl) against the
# mock conn: the checklist read from what a scripted server says, the upload
# limit, our own caps, and the console's events, per account. The session's
# side of both (the link it reports, the redaction and truncation of the
# console's text) runs for real in test_conn_console.tcl.
package require tcltest
namespace import ::tcltest::*

# Writes a value the schema's bounds would refuse (`setting set` checks
# them since the settings table): the readers' own leniency for a value a
# store holds from before, or one written by hand, is what is tested.
proc ::unchecked {script} {
    set saved $::tacky::core::wire::settings
    set ::tacky::core::wire::settings {}
    try { uplevel 1 $script } finally { set ::tacky::core::wire::settings $saved }
}
package require tacky::core::wire
package require tacky::testhelpers

set ACC me@example.test

# server_info answers through the front end's callback round trip, which a
# captured emit would swallow; the console's events are what is captured.
set si_ready [tacky_env -mock conn -account $ACC -bound-jid $ACC/res]
set si_idle [tacky_env -mock conn -account $ACC]
set si_console [tacky_env -mock conn -capture-emit 1 -account $ACC \
    -bound-jid $ACC/res]

# -- a scripted server -------------------------------------------------------
#
# Every iq get the client wrote, answered once from ::answers, keyed
# "to namespace" -> a proc building the answer's child (or "error" for an
# item-not-found). Answers make the client ask more (the domain walk asks
# each service in turn), so it goes round until nothing new is answered.

set ::answers {}
set ::served {}

proc disco_info {identities features {forms {}}} {
    j query -ns http://jabber.org/protocol/disco#info {
        foreach i $identities {
            lassign $i c t n
            j identity -category $c -type $t -name $n
        }
        foreach f $features { j feature -var $f }
        foreach form $forms { j #as-is $form }
    }
}

proc disco_items {jids} {
    j query -ns http://jabber.org/protocol/disco#items {
        foreach ij $jids { j item -jid $ij }
    }
}

proc xdata {formType fields} {
    j x -ns jabber:x:data -type result {
        j field -var FORM_TYPE -type hidden { j value -body $formType }
        foreach {var values} $fields {
            j field -var $var {
                foreach v $values { j value -body $v }
            }
        }
    }
}

proc serve {} {
    set c $::_client
    for {set round 0} {$round < 50} {incr round} {
        update
        set did 0
        foreach st [$c.conn get_written] {
            if {[dict get $st tag] ne "iq" || [xsearch $st -get @type] ne "get"} continue
            set id [xsearch $st -get @id]
            if {$id in $::served} continue
            set to [xsearch $st -get @to]
            set q [xsearch $st query -get node]
            if {$q eq ""} continue
            set key "$to [dict get $q ns]"
            if {![dict exists $::answers $key]} continue
            lappend ::served $id
            set did 1
            set a [dict get $::answers $key]
            if {$a eq "error"} {
                $c.conn feed [j iq -type error -id $id -from $to {
                    j error -type cancel {
                        j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    }
                }]
            } else {
                $c.conn feed [j iq -type result -id $id -from $to { j #as-is $a }]
            }
        }
        if {!$did} return
    }
}

# A full server: everything the checklist asks about, said somewhere.
proc full_server {} {
    set ::served {}
    set ::answers [dict create \
        "example.test http://jabber.org/protocol/disco#info" [disco_info \
            {{server im Prosody}} \
            {urn:xmpp:carbons:2 urn:xmpp:blocking urn:xmpp:extdisco:2
             jabber:iq:register urn:xmpp:ping http://jabber.org/protocol/disco#info} \
            [list [xdata http://jabber.org/network/serverinfo \
                {abuse-addresses {mailto:abuse@example.test xmpp:abuse@example.test}}]]] \
        "me@example.test http://jabber.org/protocol/disco#info" [disco_info \
            {{account registered ""} {pubsub pep ""}} \
            {urn:xmpp:mam:2 urn:xmpp:push:0
             http://jabber.org/protocol/pubsub#publish-options
             urn:xmpp:bookmarks:1#compat}] \
        "example.test http://jabber.org/protocol/disco#items" [disco_items \
            {upload.example.test conference.example.test proxy.example.test}] \
        "upload.example.test http://jabber.org/protocol/disco#info" [disco_info \
            {{store file HTTP}} {urn:xmpp:http:upload:0} \
            [list [xdata urn:xmpp:http:upload:0 {max-file-size 104857600}]]] \
        "conference.example.test http://jabber.org/protocol/disco#info" [disco_info \
            {{conference text Chatrooms}} \
            {http://jabber.org/protocol/muc
             http://jabber.org/protocol/muc#self-ping-optimization}] \
        "proxy.example.test http://jabber.org/protocol/disco#info" [disco_info \
            {{proxy bytestreams SOCKS5}} {http://jabber.org/protocol/bytestreams}] \
        "example.test jabber:iq:version" [j query -ns jabber:iq:version {
            j name -body Prosody
            j version -body 13.0.2
            j os -body Linux
        }]]
}

# A server that says nothing anywhere: every question is item-not-found.
proc bare_server {} {
    set ::served {}
    set ::answers {}
    foreach to {example.test me@example.test} {
        foreach ns {http://jabber.org/protocol/disco#info http://jabber.org/protocol/disco#items jabber:iq:version} {
            dict set ::answers "$to $ns" error
        }
    }
}

# The link a fully modern TLS 1.3 session reports (the session's link,
# as `conn status` carries it), with stream management on.
proc modern_link {} {
    set c $::_client
    $c.conn set_link {transport tcp host xmpp.example.test port 5223
        direct_tls true endpoint_source srv tls_version TLSv1.3
        cipher TLS13_AES_256_GCM_SHA384 channel_binding tls-exporter
        sasl_mechanism SCRAM-SHA-256-PLUS sasl2 true fast true bind2 true
        resumed false}
    $c.conn set_sm 1
    $c.conn set_features {urn:xmpp:sm:3 urn:xmpp:csi:0 urn:xmpp:features:rosterver}
}

proc server_info {} {
    unset -nocomplain ::got
    tacky account server_info -acc $::ACC -command {apply {{info} {set ::got $info}}}
    serve
    if {![info exists ::got]} {
        set t [after 10000 {set ::got TIMEOUT}]
        vwait ::got
        after cancel $t
    }
    return $::got
}

# The checklist as {xep supported ...}, one pair per line, keyed by name
# where a XEP has two lines.
proc lines {info} {
    set out {}
    foreach l [dict get $info xeps] {
        dict set out "[dict get $l xep] [dict get $l name]" [dict get $l supported]
    }
    return $out
}
proc line {info xep {name ""}} {
    foreach l [dict get $info xeps] {
        if {[dict get $l xep] eq $xep && ($name eq "" || [dict get $l name] eq $name)} {
            return $l
        }
    }
    error "no line $xep $name"
}

# -- server_info --------------------------------------------------------------

test serverinfo-every-checklist-line-is-true-on-a-server-that-says-it-all \
    {each line of the checklist reads true from what the stream, the server, the account and the domain's services said} \
    {*}$si_ready \
    -body {
        full_server
        modern_link
        serve
        set info [server_info]
        set off {}
        dict for {k v} [lines $info] {
            if {!$v} { lappend off $k }
        }
        # host-meta is for a connection that found its WebSocket that way;
        # this one dialled direct TLS from SRV (the next test has the other).
        list [llength [dict get $info xeps]] $off
    } -result {26 {{0156 Connection endpoint from host-meta (this connection)}}}

test serverinfo-a-websocket-from-host-meta-says-so \
    {a connection whose WebSocket came from the domain's host-meta reads XEP-0156 true and direct TLS false} \
    {*}$si_ready \
    -body {
        full_server
        modern_link
        $::_client.conn set_link [dict replace [dict get [$::_client.conn status] link] \
            transport websocket endpoint_source host-meta port 443]
        serve
        set info [server_info]
        list [dict get [line $info 0156] supported] [dict get [line $info 0368] supported]
    } -result {1 0}

test serverinfo-every-checklist-line-is-false-on-a-server-that-says-nothing \
    {a server that answers every question with item-not-found and a plain session leave every line false} \
    {*}$si_ready \
    -body {
        bare_server
        serve
        set info [server_info]
        set on {}
        dict for {k v} [lines $info] {
            if {$v} { lappend on $k }
        }
        list $on [dict exists $info server_software] [dict get $info http_upload] \
            [dict get $info push]
    } -result {{} 0 {service {} max_file_size {}} {supported 0 targets 0}}

test serverinfo-roster-versioning-from-a-stored-version \
    {a session that saw no rosterver feature (bound inside SASL2, where the post-authentication features may never come) reads roster versioning true once the server has handed us a roster version, and false with neither} \
    {*}$si_ready \
    -body {
        bare_server
        serve
        set before [dict get [line [server_info] "RFC 6121"] supported]
        [$::_client store] commit [list [::tacky::core::storage::op_roster_version [$::_client account_id] v42]]
        bare_server
        serve
        list $before [dict get [line [server_info] "RFC 6121"] supported]
    } -result {0 1}

test serverinfo-names-the-services-and-the-upload-limit \
    {the MUC service, the proxy and the upload service are named, with the upload limit in bytes} \
    {*}$si_ready \
    -body {
        full_server
        serve
        set info [server_info]
        list [dict get $info http_upload] \
            [dict get [line $info 0045] detail] [dict get [line $info 0065] detail] \
            [dict get [line $info 0363] detail] [dict get [line $info 0410] supported]
    } -result {{service upload.example.test max_file_size 104857600} conference.example.test proxy.example.test {upload.example.test, max 104857600 bytes} 1}

test serverinfo-an-upload-service-without-a-limit-has-none \
    {an upload service that states no max-file-size answers max_file_size empty, which the wire writes null} \
    {*}$si_ready \
    -body {
        full_server
        dict set ::answers "upload.example.test http://jabber.org/protocol/disco#info" \
            [disco_info {{store file HTTP}} {urn:xmpp:http:upload:0}]
        serve
        set info [server_info]
        set json [::tacky::core::wire::jsonify convert account/server_info $info string]
        list [dict get $info http_upload] \
            [dict get [::tacky::core::json::parse $json] http_upload]
    } -result {{service upload.example.test max_file_size {}} {service upload.example.test max_file_size null}}

test serverinfo-tells-the-servers-software-identities-features-and-forms \
    {jabber:iq:version, the server's identities, its sorted features and its XEP-0128 forms come back as the server said them} \
    {*}$si_ready \
    -body {
        full_server
        serve
        set info [server_info]
        list [dict get $info domain] [dict get $info server_software] \
            [dict get $info identities] [lrange [dict get $info features] 0 1] \
            [dict get $info forms] [dict get [line $info 0157] supported]
    } -result {example.test {name Prosody version 13.0.2 os Linux} {{category server type im name Prosody}} {http://jabber.org/protocol/disco#info jabber:iq:register} {{form_type http://jabber.org/network/serverinfo fields {abuse-addresses {mailto:abuse@example.test xmpp:abuse@example.test}}}} 1}

test serverinfo-reports-the-connection-the-session-negotiated \
    {the connection block is the session's link: transport, endpoint, TLS, SASL, SASL2, FAST, Bind 2, SM and CSI} \
    {*}$si_ready \
    -body {
        full_server
        modern_link
        serve
        set c [dict get [server_info] connection]
        set since [dict get $c connected_since]
        dict set c connected_since X
        list $c [expr {abs([clock milliseconds] - $since) < 60000}]
    } -result {{transport tcp host xmpp.example.test port 5223 direct_tls 1 endpoint_source srv tls_version TLSv1.3 cipher TLS13_AES_256_GCM_SHA384 channel_binding tls-exporter sasl_mechanism SCRAM-SHA-256-PLUS sasl2 1 fast 1 bind2 1 sm enabled csi 0 connected_since X} 1}

test serverinfo-a-resumed-stream-says-resumed \
    {stream management on a stream that resumed a held session reads resumed} \
    {*}$si_ready \
    -body {
        full_server
        modern_link
        $::_client.conn set_link [dict replace [dict get [$::_client.conn status] link] resumed true]
        serve
        dict get [server_info] connection sm
    } -result resumed

test serverinfo-disconnected-answers-at-once-with-nothing-invented \
    {without a connection the answer comes at once, the connection empty and the server's lines false} \
    {*}$si_idle \
    -body {
        set info [server_info]
        set on {}
        dict for {k v} [lines $info] {
            if {$v} { lappend on $k }
        }
        list [dict get $info connection] $on [dict exists $info server_software] \
            [llength [$::_client.conn get_written]]
    } -result {{transport {} host {} port 0 direct_tls 0 endpoint_source {} tls_version {} cipher {} channel_binding {} sasl_mechanism {} sasl2 0 fast 0 bind2 0 sm off csi 0 connected_since 0} {} 0 0}

test serverinfo-a-silent-server-is-answered-after-the-wait \
    {a server that never answers the version query is waited for WAIT_MS at most, and the answer has no software} \
    {*}$si_ready \
    -body {
        set ::_wait $::tacky_serverinfo::WAIT_MS
        set ::tacky_serverinfo::WAIT_MS 200
        full_server
        dict unset ::answers "example.test jabber:iq:version"
        serve
        set t0 [clock milliseconds]
        set info [server_info]
        set took [expr {[clock milliseconds] - $t0}]
        set ::tacky_serverinfo::WAIT_MS $::_wait
        list [dict exists $info server_software] [expr {$took >= 150 && $took < 3000}] \
            [dict get [line $info 0280] supported]
    } -result {0 1 1}

test serverinfo-tells-our-own-caps \
    {our_caps is the node, the verification string and the identities and features this client advertises} \
    {*}$si_ready \
    -body {
        full_server
        serve
        set caps [dict get [server_info] our_caps]
        set c [$::_client caps cNode]
        list [expr {[dict get $caps node] eq [xsearch $c -get @node]}] \
            [expr {[dict get $caps ver] eq [xsearch $c -get @ver]}] \
            [dict get $caps hash] \
            [expr {"http://jabber.org/protocol/caps" in [dict get $caps features]}] \
            [dict get [lindex [dict get $caps identities] 0] category]
    } -result {1 1 sha-1 1 client}

test serverinfo-the-wire-writes-the-schemas-types \
    {the answer serialises with the schema's types: bools as booleans, numbers as numbers} \
    {*}$si_ready \
    -body {
        full_server
        modern_link
        serve
        set json [::tacky::core::wire::jsonify convert account/server_info [server_info] string]
        list [regexp {"sasl2":true} $json] [regexp {"port":5223} $json] \
            [regexp {"supported":true} $json] [regexp {"max_file_size":104857600} $json] \
            [regexp {"targets":0} $json]
    } -result {1 1 1 1 1}

# -- the XML console -------------------------------------------------------------

proc consoles {{acc ""}} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "account" && [lindex $e 1] eq "<XmlConsole>"} {
            set a [lrange $e 2 end]
            if {$acc ne "" && [dict get $a -acc] ne $acc} continue
            lappend out $a
        }
    }
    return $out
}

test serverinfo-console-is-off-at-start \
    {a new account's console is off: stanzas both ways emit nothing} \
    {*}$si_console \
    -body {
        $::_client.conn feed [j message -from you@example.test/p -id in1 { j body -body hi }]
        $::_client write [j message -to you@example.test -id out1 { j body -body hi }]
        list [llength [consoles]] [$::_client.conn get_console]
    } -result {0 0}

test serverinfo-console-on-emits-both-directions-with-sizes \
    {on, every stanza in and out is one <XmlConsole> with its text, its UTF-8 size and a stamp} \
    {*}$si_console \
    -body {
        set r [tacky account xml_console -acc $ACC -enabled 1]
        set ::_emitted {}
        $::_client.conn feed [j message -from you@example.test/p -id in1 { j body -body héllo }]
        $::_client write [j message -to you@example.test -id out1 { j body -body hi }]
        set out {}
        foreach e [consoles $ACC] {
            set xml [dict get $e -xml]
            if {![regexp {id=.(in1|out1)} $xml -> id]} continue
            lappend out $id [dict get $e -dir] \
                [expr {[dict get $e -bytes] == [string length [encoding convertto utf-8 $xml]]}] \
                [expr {[dict get $e -bytes] > [string length $xml] || $id eq "out1"}] \
                [expr {abs([clock milliseconds] - [dict get $e -ts]) < 60000}]
        }
        list $r [$::_client.conn get_console] $out
    } -result {{enabled 1 backlog {}} 1 {in1 in 1 1 1 out1 out 1 1 1}}

test serverinfo-console-off-stops-the-events \
    {turned off, the console emits nothing more and the session's tap is closed} \
    {*}$si_console \
    -body {
        tacky account xml_console -acc $ACC -enabled 1
        $::_client.conn feed [j message -from you@example.test/p -id in1 { j body -body a }]
        set before [llength [consoles]]
        set r [tacky account xml_console -acc $ACC -enabled 0]
        $::_client.conn feed [j message -from you@example.test/p -id in2 { j body -body b }]
        $::_client write [j message -to you@example.test -id out2 { j body -body c }]
        list [expr {$before > 0}] $r [expr {[llength [consoles]] == $before}] \
            [$::_client.conn get_console]
    } -result {1 {enabled 0 backlog {}} 1 0}

test serverinfo-console-hands-on-what-the-session-renders \
    {a line the session rendered (redacted, truncated) reaches the host as it is, its size the whole element's} \
    {*}$si_console \
    -body {
        tacky account xml_console -acc $ACC -enabled 1
        set ::_emitted {}
        $::_client.conn console_line out "<auth xmlns='urn:ietf:params:xml:ns:xmpp-sasl' mechanism='PLAIN'>\[redacted\]</auth>" 70
        set e [lindex [consoles] 0]
        list [dict get $e -dir] [dict get $e -xml] [dict get $e -bytes]
    } -result {out {<auth xmlns='urn:ietf:params:xml:ns:xmpp-sasl' mechanism='PLAIN'>[redacted]</auth>} 70}

test serverinfo-console-is-per-account \
    {one account's console says nothing of another's traffic, and turning it on for one leaves the other off} \
    {*}$si_console \
    -body {
        tacky account add -acc other@example.test
        set other [tacky client other@example.test]
        tacky account xml_console -acc $ACC -enabled 1
        set ::_emitted {}
        $other.conn feed [j message -from you@example.test/p -id o1 { j body -body x }]
        $other write [j message -to you@example.test -id o2 { j body -body y }]
        set a [llength [consoles]]
        $::_client.conn feed [j message -from you@example.test/p -id m1 { j body -body z }]
        set mine [lmap e [consoles $ACC] { regexp {id=.m1} [dict get $e -xml] }]
        list $a [expr {1 in $mine}] [llength [consoles other@example.test]] \
            [$other.conn get_console]
    } -result {0 1 0 0}

test serverinfo-console-xml-console-wants-a-boolean \
    {-enabled must be a boolean} \
    {*}$si_console \
    -body {
        list [catch {tacky account xml_console -acc $ACC -enabled maybe} err] $err
    } -result {1 {xml_console: -enabled expects a boolean, got "maybe"}}

test serverinfo-console-event-serialises-with-the-schemas-types \
    {an <XmlConsole> goes on the wire with bytes and ts as numbers} \
    {*}$si_console \
    -body {
        ::tacky::core::wire::jsonify convert account/<XmlConsole> \
            {acc me@example.test dir in xml <a/> bytes 4 ts 1700000000000}
    } -result {{"acc":"me@example.test","dir":"in","xml":"<a/>","bytes":4,"ts":1700000000000}}


# -- the XML console's backlog (the xml_console_backlog setting) -----------------

test serverinfo-console-backlog-is-off-without-the-setting \
    {unset, the session keeps nothing: the console's reply has an empty backlog} \
    {*}$si_console \
    -body {
        $::_client.conn feed [j message -from you@example.test/p -id in1 { j body -body hi }]
        list [$::_client.conn get_console_backlog] \
            [dict get [tacky account xml_console -acc $ACC -enabled 1] backlog]
    } -result {0 {}}

test serverinfo-console-backlog-setting-applies-live-and-answers-on-open \
    {the setting reaches the session at once; turning the console on answers the newest N, oldest first, with the event's fields; turning it off answers none; the ring is not emptied} \
    {*}$si_console \
    -body {
        tacky setting set -key xml_console_backlog -value 3
        set n [$::_client.conn get_console_backlog]
        set ::_emitted {}
        foreach id {k1 k2 k3 k4} {
            $::_client.conn feed [j message -from you@example.test/p -id $id { j body -body x }]
        }
        $::_client write [j message -to you@example.test -id k5 { j body -body y }]
        set quiet [llength [consoles]]
        set r [tacky account xml_console -acc $ACC -enabled 1]
        set b [dict get $r backlog]
        set ids [lmap l $b { regexp -inline {k[0-9]} [dict get $l xml] }]
        set last [lindex $b end]
        set off [tacky account xml_console -acc $ACC -enabled 0]
        set again [dict get [tacky account xml_console -acc $ACC -enabled 1] backlog]
        list $n $quiet [dict get $r enabled] $ids [lsort [dict keys $last]] [dict get $last dir] \
            [expr {[dict get $last bytes] == [string length [encoding convertto utf-8 [dict get $last xml]]]}] \
            [expr {abs([clock milliseconds] - [dict get $last ts]) < 60000}] \
            $off [llength $again]
    } -result {3 0 1 {k3 k4 k5} {bytes dir ts xml} out 1 1 {enabled 0 backlog {}} 3}

test serverinfo-console-backlog-setting-0-drops-it \
    {set back to 0, the session drops what it kept} \
    {*}$si_console \
    -body {
        tacky setting set -key xml_console_backlog -value 5
        $::_client.conn feed [j message -from you@example.test/p -id d1 { j body -body x }]
        tacky setting set -key xml_console_backlog -value 0
        list [$::_client.conn get_console_backlog] \
            [dict get [tacky account xml_console -acc $ACC -enabled 1] backlog]
    } -result {0 {}}

test serverinfo-console-backlog-is-read-when-the-client-is-made \
    {an account added after the setting was written keeps its backlog from the start} \
    {*}$si_console \
    -body {
        tacky setting set -key xml_console_backlog -value 7
        tacky account add -acc other@example.test
        [tacky client other@example.test].conn get_console_backlog
    } -result 7

test serverinfo-console-backlog-setting-that-is-not-a-count \
    {a value that is not a count keeps nothing; one past the bound is the bound} \
    {*}$si_console \
    -body {
        unchecked {tacky setting set -key xml_console_backlog -value lots}
        set a [$::_client.conn get_console_backlog]
        unchecked {tacky setting set -key xml_console_backlog -value 10000000}
        list $a [$::_client.conn get_console_backlog]
    } -result {0 100000}

test serverinfo-console-state-serialises-with-the-schemas-types \
    {xml_console's reply goes on the wire with enabled a boolean and each backlog line's bytes and ts numbers} \
    {*}$si_console \
    -body {
        ::tacky::core::wire::jsonify convert account/xml_console \
            {enabled 1 backlog {{dir in xml <a/> bytes 4 ts 1700000000000}}}
    } -result {{"enabled":true,"backlog":[{"dir":"in","xml":"<a/>","bytes":4,"ts":1700000000000}]}}
