# Tests for taco_push (XEP-0357)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set push_common [tacky_env -mock conn -taco-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

# <Ready> also drives message.tcl's catchup, which needs a bound JID.
set push_ready_common [tacky_env -mock conn -taco-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res]

# avatar/vcard also disco#info our own bare JID on <Ready>; push is last in
# client.tcl's mods list, so among several identical bare-JID disco#info
# queries the one that matters here is always the last one written.
proc last_push_disco_iq {} {
    set found ""
    foreach iq [c.conn get_written] {
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $iq -get @to] eq "user@test.example.com"} {
            set found $iq
        }
    }
    return $found
}

proc discoinfo_result {id jid features} {
    j iq -type result -id $id -from $jid {
        j query -ns http://jabber.org/protocol/disco#info {
            foreach f $features { j feature -var $f }
        }
    }
}

proc discoinfo_error {id jid condition} {
    j iq -type error -id $id -from $jid {
        j error -type cancel {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }
}

test push-disco-checks-own-bare-jid-on-ready \
    {<Ready> disco#info's our own bare JID, not the server domain} \
    {*}$push_ready_common \
    -body {
        set iq [last_push_disco_iq]
        list [xsearch $iq -get @type] [xsearch $iq -get @to]
    } -result {get user@test.example.com}

test push-supported-unknown-before-confirmed \
    {supported is unknown until the server actually answers} \
    {*}$push_common \
    -body {
        c push supported
    } -result unknown

test push-supported-true-when-feature-present \
    {a disco result with urn:xmpp:push:0 marks support as supported} \
    {*}$push_ready_common \
    -body {
        set discoIq [last_push_disco_iq]
        c.conn feed [discoinfo_result [xsearch $discoIq -get @id] \
            user@test.example.com {urn:xmpp:push:0}]
        update idletasks
        c push supported
    } -result supported

test push-supported-false-when-feature-absent \
    {a disco result without the feature marks support as unsupported} \
    {*}$push_ready_common \
    -body {
        set discoIq [last_push_disco_iq]
        c.conn feed [discoinfo_result [xsearch $discoIq -get @id] \
            user@test.example.com {}]
        update idletasks
        c push supported
    } -result unsupported

test push-supported-unsupported-on-feature-not-implemented \
    {a feature-not-implemented error also marks support as unsupported} \
    {*}$push_ready_common \
    -body {
        set discoIq [last_push_disco_iq]
        c.conn feed [discoinfo_error [xsearch $discoIq -get @id] \
            user@test.example.com feature-not-implemented]
        update idletasks
        c push supported
    } -result unsupported

test push-supported-stays-unknown-on-timeout-like-error \
    {an unrelated error condition leaves support unknown, not unsupported} \
    {*}$push_ready_common \
    -body {
        set discoIq [last_push_disco_iq]
        c.conn feed [discoinfo_error [xsearch $discoIq -get @id] \
            user@test.example.com internal-server-error]
        update idletasks
        c push supported
    } -result unknown

test push-enable-sends-jid-and-node \
    {enable sends <enable jid= node=> to our own bare JID} \
    {*}$push_common \
    -body {
        c.conn clear
        c push enable -serviceJid push.example.org -node device-node
        set iq [lindex [c.conn get_written] end]
        set enable [lindex [xsearch $iq 0] 0]
        list [xsearch $iq -get @type] [xsearch $iq -get @to] \
            [dict get $enable tag] [dict get $enable ns] \
            [xsearch $enable -get @jid] [xsearch $enable -get @node]
    } -result {set user@test.example.com enable urn:xmpp:push:0 push.example.org device-node}

test push-enable-without-node-is-refused \
    {enable with no -node is a caller error and sends nothing: XEP-0357 puts a node on every enable} \
    {*}$push_common \
    -body {
        c.conn clear
        set rc [catch {c push enable -serviceJid push.example.org} err]
        list $rc $err [llength [c.conn get_written]]
    } -result {1 {push enable: -node is required} 0}

test push-enable-builds-publish-options-form \
    {enable with -options builds a submit form with FORM_TYPE and the given field} \
    {*}$push_common \
    -body {
        c.conn clear
        c push enable -serviceJid push.example.org -node n \
            -options {secret token-123}
        set enable [lindex [xsearch [lindex [c.conn get_written] end] 0] 0]
        set form [lindex [xsearch $enable x -ns jabber:x:data] 0]
        list [xsearch $form -get @type] \
            [xsearch $form field -gather @var] \
            [xsearch $form field @var FORM_TYPE -get @type] \
            [xsearch $form field @var FORM_TYPE value -get body] \
            [xsearch $form field @var secret value -get body]
    } -result {submit {FORM_TYPE secret} hidden http://jabber.org/protocol/pubsub#publish-options token-123}

test push-enable-rejects-form-type-option \
    {enable refuses a caller-supplied FORM_TYPE option} \
    {*}$push_common \
    -body {
        catch {c push enable -serviceJid push.example.org -node n \
            -options {FORM_TYPE something}} err
        set err
    } -match glob -result {*FORM_TYPE*}

test push-enable-rejects-duplicate-option \
    {enable refuses two options with the same variable} \
    {*}$push_common \
    -body {
        catch {c push enable -serviceJid push.example.org -node n \
            -options {secret one secret two}} err
        set err
    } -match glob -result {*repeats*}

test push-enable-rejects-empty-node \
    {enable refuses an explicitly empty -node} \
    {*}$push_common \
    -body {
        catch {c push enable -serviceJid push.example.org -node ""} err
        set err
    } -match glob -result {*-node*}

test push-enable-rejects-invalid-jid \
    {enable refuses a malformed -serviceJid} \
    {*}$push_common \
    -body {
        catch {c push enable -serviceJid "not a jid" -node n} err
        set err
    } -match glob -result {*-serviceJid*}

test push-disable-service-wide-omits-node \
    {disable with no -node sends a service-wide <disable>} \
    {*}$push_common \
    -body {
        c.conn clear
        c push disable -serviceJid push.example.org
        set disable [lindex [xsearch [lindex [c.conn get_written] end] 0] 0]
        list [dict get $disable tag] [dict exists [dict get $disable attrs] node]
    } -result {disable 0}

test push-disable-node-specific \
    {disable with -node targets just that node} \
    {*}$push_common \
    -body {
        c.conn clear
        c push disable -serviceJid push.example.org -node device-node
        set disable [lindex [xsearch [lindex [c.conn get_written] end] 0] 0]
        xsearch $disable -get @node
    } -result {device-node}

test push-enable-result-calls-command-and-marks-supported \
    {a bare <iq type=result/> completes -command and marks support supported} \
    {*}$push_common \
    -body {
        set ok 0
        c.conn clear
        c push enable -serviceJid push.example.org -node n \
            -command {apply {{_} { set ::ok 1 }}}
        c.conn feed [j iq -type result \
            -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        update idletasks
        list $ok [c push supported]
    } -result {1 supported}

test push-enable-error-calls-onerror-not-command \
    {a rejected enable reports through -onerror, not -command} \
    {*}$push_common \
    -body {
        set ok 0
        set err ""
        c push enable -serviceJid push.example.org -node n \
            -command {apply {{_} { set ::ok 1 }}} \
            -onerror {apply {{msg} { set ::err $msg }}}
        c.conn feed [j iq -type error \
            -id [xsearch [lindex [c.conn get_written] end] -get @id] {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        list $ok [expr {$err ne ""}]
    } -result {0 1}

test push-enable-blocked-locally-once-confirmed-unsupported \
    {enable is refused locally (no IQ sent) once the server confirmed no support} \
    {*}$push_ready_common \
    -body {
        set discoIq [last_push_disco_iq]
        c.conn feed [discoinfo_result [xsearch $discoIq -get @id] \
            user@test.example.com {}]
        update idletasks
        c.conn clear
        set err ""
        c push enable -serviceJid push.example.org -node n \
            -onerror {apply {{msg} { set ::err $msg }}}
        list [llength [c.conn get_written]] [expr {$err ne ""}]
    } -result {0 1}

test push-enable-not-blocked-while-unknown \
    {enable still goes out on the wire while support is merely unknown} \
    {*}$push_common \
    -body {
        c.conn clear
        c push enable -serviceJid push.example.org -node n
        llength [c.conn get_written]
    } -result 1

# -- call-push feature tracking (ROADMAP #13) --------------------------------

test push-callpush-supported-tracks-second-feature \
    {a disco result advertising both features marks call-push supported too} \
    {*}$push_ready_common \
    -body {
        set discoIq [last_push_disco_iq]
        c.conn feed [discoinfo_result [xsearch $discoIq -get @id] \
            user@test.example.com {urn:xmpp:push:0 urn:xmpp:call-push:0}]
        update idletasks
        list [c push supported] [c push call_push_supported]
    } -result {supported supported}

test push-callpush-unsupported-when-only-push-feature \
    {a disco result with only urn:xmpp:push:0 leaves call-push unsupported} \
    {*}$push_ready_common \
    -body {
        set discoIq [last_push_disco_iq]
        c.conn feed [discoinfo_result [xsearch $discoIq -get @id] \
            user@test.example.com {urn:xmpp:push:0}]
        update idletasks
        list [c push supported] [c push call_push_supported]
    } -result {supported unsupported}

# -- declarative multi-target registration (ROADMAP #13) ---------------------

test push-settarget-requires-node \
    {set_target without -node is a caller error} \
    {*}$push_common \
    -body {
        catch {c push set_target -serviceJid push.example.org} err
        set err
    } -match glob -result {*-node*}

test push-settarget-sends-immediately-when-ready \
    {set_target while the session is ready sends its enable right away} \
    {*}$push_ready_common \
    -body {
        c.conn clear
        c push set_target -serviceJid push.example.org -node regular-token
        set iq [lindex [c.conn get_written] end]
        set enable [lindex [xsearch $iq 0] 0]
        list [dict get $enable tag] [xsearch $enable -get @node] \
            [llength [c push targets]]
    } -result {enable regular-token 1}

test push-settarget-not-ready-does-not-send \
    {set_target before the session is ready persists without sending} \
    {*}$push_common \
    -body {
        c.conn clear
        c push set_target -serviceJid push.example.org -node regular-token
        list [llength [c.conn get_written]] [llength [c push targets]]
    } -result {0 1}

test push-settarget-answers-its-token \
    {set_target with -command answers once the target is persisted (a host awaits it)} \
    {*}$push_common \
    -body {
        set ::push_answer unset
        c push set_target -serviceJid push.example.org -node regular-token \
            -command {set ::push_answer}
        list $::push_answer [llength [c push targets]]
    } -result {{} 1}

test push-settarget-replaces-same-target \
    {set_target with the same serviceJid/node replaces the prior declaration} \
    {*}$push_common \
    -body {
        c push set_target -serviceJid push.example.org -node t1 -options {a 1}
        c push set_target -serviceJid push.example.org -node t1 -options {a 2}
        set targets [c push targets]
        list [llength $targets] [dict get [lindex $targets 0] options]
    } -result {1 {a 2}}

test push-removetarget-sends-disable-when-ready \
    {remove_target sends a disable and drops the target} \
    {*}$push_ready_common \
    -body {
        c push set_target -serviceJid push.example.org -node t1
        c.conn clear
        c push remove_target -serviceJid push.example.org -node t1
        set iq [lindex [c.conn get_written] end]
        set disable [lindex [xsearch $iq 0] 0]
        list [dict get $disable tag] [llength [c push targets]]
    } -result {disable 0}

test push-removetarget-unknown-target-is-a-noop \
    {remove_target for a never-declared target sends nothing} \
    {*}$push_ready_common \
    -body {
        c.conn clear
        c push remove_target -serviceJid push.example.org -node never-declared
        llength [c.conn get_written]
    } -result 0

proc push_enabled_nodes {} {
    set nodes {}
    foreach iq [c.conn get_written] {
        set enable [lindex [xsearch $iq 0] 0]
        if {$enable ne "" && [dict get $enable tag] eq "enable"
                && [dict get $enable ns] eq "urn:xmpp:push:0"} {
            lappend nodes [xsearch $enable -get @node]
        }
    }
    return $nodes
}

test push-flush-all-targets-on-fresh-ready \
    {targets declared before a fresh session are sent together on <Ready>} \
    {*}$push_common \
    -body {
        c push set_target -serviceJid push.example.org -node regular-token
        c push set_target -serviceJid push.example.org -node voip-token \
            -options {call-push exclusive}
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        lsort [push_enabled_nodes]
    } -result {regular-token voip-token}

test push-resume-does-not-reflush-targets \
    {a resumed session does not re-send already-registered targets} \
    {*}$push_common \
    -body {
        c push set_target -serviceJid push.example.org -node regular-token
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        c.conn clear
        c.conn fire_ready 1
        llength [push_enabled_nodes]
    } -result 0

proc push_disabled_nodes {{cl c}} {
    set nodes {}
    foreach iq [$cl.conn get_written] {
        set disable [lindex [xsearch $iq 0] 0]
        if {$disable ne "" && [dict get $disable tag] eq "disable"
                && [dict get $disable ns] eq "urn:xmpp:push:0"} {
            lappend nodes [xsearch $disable -get @node]
        }
    }
    return $nodes
}

test push-removetarget-while-offline-disables-on-the-next-ready \
    {a target removed while no session is up is disabled on the server once the next fresh session is ready, and not enabled again} \
    {*}$push_common \
    -body {
        c push set_target -serviceJid push.example.org -node old-token
        c push set_target -serviceJid push.example.org -node kept-token
        c push remove_target -serviceJid push.example.org -node old-token
        set offline [llength [c.conn get_written]]
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        list $offline [push_disabled_nodes] [push_enabled_nodes]
    } -result {0 old-token kept-token}

test push-removetarget-while-offline-survives-a-restart \
    {the pending disable is kept in the store, so another client on it still sends it on its first ready; once answered it is not sent again} \
    {*}$push_common \
    -body {
        c push set_target -serviceJid push.example.org -node old-token
        c push remove_target -serviceJid push.example.org -node old-token
        taco_client c2 -store [c store] \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        try {
            c2.conn configure -bound-jid user@test.example.com/res
            c2.conn fire_ready 0
            set first [push_disabled_nodes c2]
            foreach iq [c2.conn get_written] {
                set d [lindex [xsearch $iq 0] 0]
                if {$d ne "" && [dict get $d tag] eq "disable"} {
                    c2.conn feed [j iq -type result -id [xsearch $iq -get @id] \
                        -from user@test.example.com]
                }
            }
            update
            c2.conn clear
            c2.conn fire_ready 0
            list $first [push_disabled_nodes c2]
        } finally {
            c2 destroy
        }
    } -result {old-token {}}

test push-removetarget-while-offline-retries-an-unanswered-disable \
    {a pending disable that timed out (remote-server-timeout, iq.tcl's answer when the stream went first) goes out again on the next ready; one the server refused does not} \
    {*}$push_common \
    -body {
        c push set_target -serviceJid push.example.org -node lost
        c push set_target -serviceJid push.example.org -node refused
        c push remove_target -serviceJid push.example.org -node lost
        c push remove_target -serviceJid push.example.org -node refused
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        foreach iq [c.conn get_written] {
            set d [lindex [xsearch $iq 0] 0]
            if {$d eq "" || [dict get $d tag] ne "disable"} continue
            set cond [expr {[xsearch $d -get @node] eq "lost" ? "remote-server-timeout" : "item-not-found"}]
            c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from user@test.example.com {
                j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
        update
        c.conn clear
        c.conn fire_ready 0
        push_disabled_nodes
    } -result lost

test push-settarget-after-an-offline-remove-cancels-the-disable \
    {declaring a target again before the session comes back drops its pending disable: only the enable goes out} \
    {*}$push_common \
    -body {
        c push set_target -serviceJid push.example.org -node t1
        c push remove_target -serviceJid push.example.org -node t1
        c push set_target -serviceJid push.example.org -node t1
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        list [push_disabled_nodes] [push_enabled_nodes]
    } -result {{} t1}

test push-targets-persist-across-clients-sharing-a-store \
    {a declared target set on one client is visible from a fresh client sharing the store} \
    -setup {
        mockconn::install
        taco_store create pstore
    } \
    -cleanup {
        catch {c2 destroy}
        catch {c1 destroy}
        pstore destroy
        mockconn::uninstall
    } \
    -body {
        taco_client create c1 -store pstore \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        c1 push set_target -serviceJid push.example.org -node regular-token
        c1 destroy

        taco_client create c2 -store pstore \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        set targets [c2 push targets]
        list [llength $targets] [dict get [lindex $targets 0] node]
    } -result {1 regular-token}

# -- fpush envelope encryption (ROADMAP #13) ----------------------------------
# The crypto math itself (X25519/HKDF/AES-256-GCM) is tested where it lives:
# ext/tackycrypto/tests (the tackycrypto extension, C over libcrypto). What
# belongs here is the wiring push.tcl owns on top of it -- key persistence and
# error propagation -- not re-proving the algorithm.

test push-encryption-public-key-is-stable-across-calls \
    {encryption_public_key_base64 generates once and persists for the account} \
    {*}$push_common \
    -body {
        set first [c push encryption_public_key_base64]
        set second [c push encryption_public_key_base64]
        list [string length [binary decode base64 $first]] [expr {$first eq $second}]
    } -result {32 1}

test push-encryption-key-persists-across-clients-sharing-a-store \
    {the generated keypair survives a fresh client sharing the store} \
    -setup {
        mockconn::install
        taco_store create ekstore
    } \
    -cleanup {
        catch {c2 destroy}
        catch {c1 destroy}
        ekstore destroy
        mockconn::uninstall
    } \
    -body {
        taco_client create c1 -store ekstore \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        set pub1 [c1 push encryption_public_key_base64]
        c1 destroy

        taco_client create c2 -store ekstore \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        set pub2 [c2 push encryption_public_key_base64]
        expr {$pub1 eq $pub2}
    } -result 1

test push-decrypt-envelope-propagates-tackycrypto-errors \
    {a garbage envelope surfaces tackycrypto's own error, not a generic one} \
    {*}$push_common \
    -body {
        set rc [catch {c push decryptEnvelope "not an envelope"} err]
        list $rc [lindex $::errorCode 1] [lindex $::errorCode 3]
    } -result {1 tackycrypto ARG}

test push-decrypt-envelope-reads-the-plaintext-as-utf-8 \
    {fpush_decrypt hands back the UTF-8 bytes of the plaintext; a non-ASCII sender name and body come out of decryptEnvelope as the characters they were, not one character per byte} \
    {*}$push_common \
    -body {
        # The seal itself is tackycrypto's to test; here the plaintext bytes
        # stand in for a real open, which nothing in this tree can seal.
        rename ::tackycrypto::fpush_decrypt ::tackycrypto::_real_fpush_decrypt
        proc ::tackycrypto::fpush_decrypt {priv envelope} {
            encoding convertto utf-8 "<x xmlns='jabber:x:data' type='submit'><field var='last-message-sender'><value>J\u00fcrgen \u0422\u0430\u0440\u0442\u0443</value></field><field var='last-message-body'><value>Tere, s\u00f5ber! \U1f44b</value></field></x>"
        }
        try {
            set x [c push decryptEnvelope "any envelope"]
        } finally {
            rename ::tackycrypto::fpush_decrypt {}
            rename ::tackycrypto::_real_fpush_decrypt ::tackycrypto::fpush_decrypt
        }
        lmap f [xsearch $x field] { xsearch $f value -get body }
    } -result [list "J\u00fcrgen \u0422\u0430\u0440\u0442\u0443" "Tere, s\u00f5ber! \U1f44b"]

# The wire's decrypt_envelope: the plaintext's shape, not a node dict.
proc with_plaintext {xml body} {
    rename ::tackycrypto::fpush_decrypt ::tackycrypto::_real_fpush_decrypt
    proc ::tackycrypto::fpush_decrypt {priv envelope} [list encoding convertto utf-8 $xml]
    try {
        uplevel 1 $body
    } finally {
        rename ::tackycrypto::fpush_decrypt {}
        rename ::tackycrypto::_real_fpush_decrypt ::tackycrypto::fpush_decrypt
    }
}

test push-decrypt-envelope-answers-a-call-with-its-attributes \
    {decrypt_envelope answers a call-push plaintext as kind call with its id and from} \
    {*}$push_common \
    -body {
        with_plaintext "<call xmlns='urn:xmpp:call-push:0' id='a1' from='juliet@example.com'/>" {
            set r [c push decrypt_envelope -envelope sealed]
        }
        list [dict get $r kind] [dict get $r ns] [dict get $r attrs id] \
            [dict get $r attrs from] [dict get $r fields] \
            [string match "<call *" [dict get $r xml]]
    } -result {call urn:xmpp:call-push:0 a1 juliet@example.com {} 1}

test push-decrypt-envelope-answers-a-summary-form-by-field \
    {decrypt_envelope answers a jabber:x:data summary as kind form, its fields by var without FORM_TYPE} \
    {*}$push_common \
    -body {
        with_plaintext "<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'><value>urn:xmpp:push:summary</value></field><field var='message-count'><value>2</value></field><field var='last-message-sender'><value>Jürgen</value></field></x>" {
            set r [c push decrypt_envelope -envelope sealed]
        }
        list [dict get $r kind] [dict get $r fields]
    } -result [list form [list message-count 2 last-message-sender Jürgen]]

test push-decrypt-envelope-refuses-an-envelope-that-does-not-open \
    {decrypt_envelope with a garbage envelope answers -onerror with tackycrypto's error} \
    {*}$push_common \
    -body {
        set ::err ""
        c push decrypt_envelope -envelope "not an envelope" \
            -command {apply {{r} { set ::err ok }}} \
            -onerror {apply {{m} { set ::err $m }}}
        expr {$::err ne "" && $::err ne "ok"}
    } -result 1

test push-decrypt-envelope-is-typed-on-the-wire \
    {tackywire decodes the base64 envelope argument and types the reply's maps} \
    -body {
        package require tackywire
        list [dict get [::tacky::wire::jsonify decode_args push/decrypt_envelope \
                {envelope aGk=}] envelope] \
            [::tacky::wire::jsonify convert push/decrypt_envelope \
                {kind call ns urn:xmpp:call-push:0 attrs {id a1} fields {} xml <call/>}]
    } -result {hi {{"kind":"call","ns":"urn:xmpp:call-push:0","attrs":{"id":"a1"},"fields":{},"xml":"<call/>"}}}

