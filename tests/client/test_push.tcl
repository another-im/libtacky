# Tests for tacky_push (XEP-0357)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set push_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

# <Ready> also drives message.tcl's catchup, which needs a bound JID.
set push_ready_common [tacky_env -mock conn -backend-client {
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

# The server's own disco#info, asked when the account's names no push.
proc feed_server_disco {features} {
    set found ""
    foreach iq [c.conn get_written] {
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $iq -get @to] eq "test.example.com"} { set found $iq }
    }
    c.conn feed [discoinfo_result [xsearch $found -get @id] test.example.com $features]
    update idletasks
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
        feed_server_disco {}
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
        feed_server_disco {}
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

test push-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused enable is an error <MethodError> naming the method and the account, never silence} \
    {*}$push_common \
    -body {
        c.conn clear
        set ::got NONE
        set me [method_errors {
            c push enable -serviceJid push.example.org -node device-node -command {apply {{r} { set ::got $r }}}
            set iq [lindex [c.conn get_written] end]
            c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from user@test.example.com {
                j error -type cancel { j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update idletasks
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [expr {[dict get $e -acc] ne ""}]
    } -result {NONE 1 push enable 1}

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
        feed_server_disco {}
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
            -options {apushCalls only}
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
        tacky_client c2 -store [c store] \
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
        tacky_store create pstore
    } \
    -cleanup {
        catch {c2 destroy}
        catch {c1 destroy}
        pstore destroy
        mockconn::uninstall
    } \
    -body {
        tacky_client create c1 -store pstore \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        c1 push set_target -serviceJid push.example.org -node regular-token
        c1 destroy

        tacky_client create c2 -store pstore \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        set targets [c2 push targets]
        list [llength $targets] [dict get [lindex $targets 0] node]
    } -result {1 regular-token}

# -- envelope encryption --------------------------------------------------
# The crypto itself is tackycrypto's (ext/crypto/tests). What belongs
# here is push.tcl's part: the key kept, the label, the summary read.

# An envelope sealed to the account's key as mod_apush seals it.
proc sealed_summary {json {label apush-v2}} {
    set pub [binary decode base64 [c push encryption_public_key_base64]]
    tacky::crypto::box_seal $label $pub [encoding convertto utf-8 $json]
}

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
        tacky_store create ekstore
    } \
    -cleanup {
        catch {c2 destroy}
        catch {c1 destroy}
        ekstore destroy
        mockconn::uninstall
    } \
    -body {
        tacky_client create c1 -store ekstore \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        set pub1 [c1 push encryption_public_key_base64]
        c1 destroy

        tacky_client create c2 -store ekstore \
            -host test.example.com -port 5222 \
            -username user -password pass -resource res
        set pub2 [c2 push encryption_public_key_base64]
        expr {$pub1 eq $pub2}
    } -result 1

test push-decrypt-envelope-opens-a-message-summary \
    {a summary sealed under apush-v2 opens to its fields, non-ASCII names as the characters they were} \
    {*}$push_common \
    -body {
        set sealed [sealed_summary "{\"v\":2,\"kind\":\"message\",\"account\":\"user@test.example.com\",\"chat\":\"juergen@example.com\",\"name\":\"Jürgen Тарту \U1f44b\",\"count\":3,\"id\":\"m1\"}"]
        set s [c push decryptEnvelope $sealed]
        list [dict get $s kind] [dict get $s chat] [dict get $s name] [dict get $s count]
    } -result [list message juergen@example.com "Jürgen Тарту \U1f44b" 3]

test push-decrypt-envelope-opens-a-call \
    {a call's summary carries its id and media} \
    {*}$push_common \
    -body {
        set s [c push decryptEnvelope [sealed_summary {{"v":2,"kind":"call","account":"user@test.example.com","chat":"romeo@example.com","id":"c1","media":["audio","video"]}}]]
        list [dict get $s kind] [dict get $s id] [dict get $s media]
    } -result {call c1 {audio video}}

test push-decrypt-envelope-opens-a-mention \
    {a room's summary keeps mod_apush's mention, silent and quiet flags, typed as booleans on the wire} \
    {*}$push_common \
    -body {
        package require tacky::core::wire
        set s [c push decryptEnvelope [sealed_summary {{"v":2,"kind":"message","account":"user@test.example.com","chat":"room@muc.example.com","nick":"ann","count":1,"id":"m2","mention":true,"silent":true,"quiet":true}}]]
        list [dict get $s mention] \
            [::tacky::core::wire::jsonify convert push/decrypt_envelope $s]
    } -result {true {{"v":2,"kind":"message","account":"user@test.example.com","chat":"room@muc.example.com","nick":"ann","count":1,"id":"m2","mention":true,"silent":true,"quiet":true}}}

test push-decrypt-envelope-refuses-another-label \
    {an envelope sealed under fpush's old label (or any other purpose's) does not open as a push} \
    {*}$push_common \
    -body {
        set rc [catch {c push decryptEnvelope [sealed_summary {{"v":2,"kind":"wake"}} anotherim-fpush-encrypted-v1]}]
        list $rc [lindex $::errorCode 1]
    } -result {1 tacky::crypto}

test push-decrypt-envelope-refuses-a-summary-that-is-no-json-object \
    {a plaintext that opens but is no JSON object with a kind is {TACKY push SUMMARY}} \
    {*}$push_common \
    -body {
        lmap plain {{<x xmlns='jabber:x:data'/>} {[1,2]} {{"v":2}}} {
            catch {c push decryptEnvelope [sealed_summary $plain]}
            lrange $::errorCode 0 2
        }
    } -result {{TACKY push SUMMARY} {TACKY push SUMMARY} {TACKY push SUMMARY}}

test push-decrypt-envelope-propagates-tackycrypto-errors \
    {a garbage envelope surfaces tacky::crypto's own error, not a generic one} \
    {*}$push_common \
    -body {
        set rc [catch {c push decryptEnvelope "not an envelope"} err]
        list $rc [lindex $::errorCode 1] [lindex $::errorCode 3]
    } -result {1 tacky::crypto ARG}

test push-decrypt-envelope-answers-the-summary-on-the-wire \
    {decrypt_envelope answers the summary itself} \
    {*}$push_common \
    -body {
        set r [c push decrypt_envelope -envelope [sealed_summary {{"v":2,"kind":"wake","account":"user@test.example.com"}}]]
        list [dict get $r v] [dict get $r kind] [dict get $r account]
    } -result {2 wake user@test.example.com}

test push-decrypt-envelope-refuses-an-envelope-that-does-not-open \
    {decrypt_envelope with a garbage envelope answers -onerror with tacky::crypto's error} \
    {*}$push_common \
    -body {
        set ::err ""
        c push decrypt_envelope -envelope "not an envelope" \
            -command {apply {{r} { set ::err ok }}} \
            -onerror {apply {{m} { set ::err $m }}}
        expr {$::err ne "" && $::err ne "ok"}
    } -result 1

test push-decrypt-envelope-is-typed-on-the-wire \
    {tacky::core::wire decodes the base64 envelope argument and types the reply: numbers, a list, absent fields absent} \
    -body {
        package require tacky::core::wire
        list [dict get [::tacky::core::wire::jsonify decode_args push/decrypt_envelope \
                {envelope aGk=}] envelope] \
            [::tacky::core::wire::jsonify convert push/decrypt_envelope \
                {v 2 kind call account a@b chat c@d id c1 media {audio video}}]
    } -result {hi {{"v":2,"kind":"call","account":"a@b","chat":"c@d","id":"c1","media":["audio","video"]}}}

