package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set common [tacky_env -capture-emit 1 -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

# -- connection options ------------------------------------------------------

test client-delegates-the-endpoint-options {-connect-host, -port, -tls and -url reach the conn} \
    {*}$common \
    -body {
        c configure -connect-host xmpp.example.com -port 5223 -tls direct -url wss://example.com/ws
        list [c.conn cget -host] [c.conn cget -connect-host] [c.conn cget -port] \
            [c.conn cget -tls] [c.conn cget -url]
    } -result {test.example.com xmpp.example.com 5223 direct wss://example.com/ws}

# -- OnReady ----------------------------------------------------------------

test client-onready-sets-jid {OnReady stores bound JID} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 0
        c cget -jid
    } -result {user@test.example.com/res1}

test client-onready-emits-state {a session coming up emits conn <State> connected} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 0
        set found {}
        foreach ev $_emitted {
            if {[lindex $ev 1] eq "<State>"} {
                set found $ev
                break
            }
        }
        list [lindex $found 0] [lindex $found 1] [lindex $found 2] [lindex $found 3] [lindex $found 4] [lindex $found 5]
    } -result {conn <State> -acc user@test.example.com -state connected}

# -- OnDisconnect -----------------------------------------------------------

test client-ondisconnect-emits {OnDisconnect emits conn <Disconnected>} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 0
        set ::_emitted {}
        c.conn fire_disconnect "connection lost"
        # Find the <Disconnected> event
        set found {}
        foreach ev $_emitted {
            if {[lindex $ev 1] eq "<Disconnected>"} {
                set found $ev
                break
            }
        }
        list [lindex $found 0] [lindex $found 1] [lindex $found 2] [lindex $found 3] [lindex $found 4] [lindex $found 5]
    } -result {conn <Disconnected> -acc user@test.example.com -message {connection lost}}

# -- OnAuthError ------------------------------------------------------------

test client-onautherror-emits {OnAuthError emits conn <AuthError>} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 0
        set ::_emitted {}
        c.conn fire_autherror "bad pw"
        # Find the <AuthError> event
        set found {}
        foreach ev $_emitted {
            if {[lindex $ev 1] eq "<AuthError>"} {
                set found $ev
                break
            }
        }
        list [lindex $found 0] [lindex $found 1] [lindex $found 2] [lindex $found 3] [lindex $found 4] [lindex $found 5]
    } -result {conn <AuthError> -acc user@test.example.com -message {bad pw}}

# -- OnStanza routing -------------------------------------------------------

test client-stanza-routes-iq {OnStanza routes iq stanzas to iq component} \
    {*}$common \
    -body {
        set received {}
        c.iq handler get urn:test:client {apply {{stanza} {
            lappend ::received $stanza
        }}}
        c.conn feed [j iq -type get -id 42 -from peer@example.org {
            j query -ns urn:test:client
        }]
        llength $received
    } -result {1}

# -- Bus lifecycle ----------------------------------------------------------

test client-bus-ready-fires {bus publishes <Ready> on non-resumed connect} \
    {*}$common \
    -body {
        set got 0
        c bus subscribe _ <Ready> {apply {{args} { incr ::got }}}
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 0
        set got
    } -result {1}

test client-bus-ready-skipped-on-resume {bus does not publish <Ready> on resume} \
    {*}$common \
    -body {
        set got 0
        c bus subscribe _ <Ready> {apply {{args} { incr ::got }}}
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 1
        set got
    } -result {0}

test client-bus-disconnect-fires {bus publishes <Disconnect> on disconnect} \
    {*}$common \
    -body {
        set got 0
        c bus subscribe _ <Disconnect> {apply {{args} { incr ::got }}}
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 0
        c.conn fire_disconnect "gone"
        set got
    } -result {1}

test client-bus-emit-publishes {emit publishes module:event on bus} \
    {*}$common \
    -body {
        set got {}
        c bus subscribe _ test:<Ping> {apply {{args} { set ::got $args }}}
        c emit test <Ping> -data hello
        set got
    } -result {-data hello}

# -- XEP-0280 carbons ------------------------------------------------------

# Helper: find the first enable-carbons IQ in mock_conn's written log.
proc ::find_enable_carbons {written} {
    foreach s $written {
        if {[xsearch $s -get tag] ne "iq"} continue
        if {[xsearch $s enable -ns urn:xmpp:carbons:2 -get node] ne ""} {
            return $s
        }
    }
    return ""
}

test client-carbons-enabled-on-ready {OnReady sends <enable xmlns=carbons:2/> on fresh session} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 0
        set iq [::find_enable_carbons [c.conn get_written]]
        expr {$iq ne "" && [xsearch $iq -get @type] eq "set"}
    } -result {1}

test client-carbons-not-re-enabled-on-resume {resumed stream preserves carbons state — no re-enable} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 1
        ::find_enable_carbons [c.conn get_written]
    } -result {}

test client-carbons-not-enabled-twice-after-bind2 {carbons Bind 2 enabled inline are not asked for again} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn set_inline {urn:xmpp:sm:3 urn:xmpp:carbons:2}
        c.conn fire_ready 0
        ::find_enable_carbons [c.conn get_written]
    } -result {}

test client-carbons-enabled-when-bind2-did-not {an inline list without carbons still gets the IQ} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn set_inline {urn:xmpp:sm:3}
        c.conn fire_ready 0
        expr {[::find_enable_carbons [c.conn get_written]] ne ""}
    } -result 1

test client-carbons-unwraps-self-sent {<sent> carbon from our own bare JID returns the forwarded inner message} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        set carbon [j message -from user@test.example.com -to user@test.example.com {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from user@test.example.com/res2 -to peer@example.org/x -type chat {
                        j body -body hello
                    }
                }
            }
        }]
        set inner [c UnwrapCarbon $carbon]
        list [xsearch $inner -get tag] \
             [xsearch $inner -get @from] \
             [xsearch $inner body -get body]
    } -result {message user@test.example.com/res2 hello}

test client-carbons-unwraps-received {<received> carbon also unwraps} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        set carbon [j message -from user@test.example.com -to user@test.example.com {
            j received -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from peer@example.org/x -to user@test.example.com/res2 -type chat {
                        j body -body howdy
                    }
                }
            }
        }]
        xsearch [c UnwrapCarbon $carbon] body -get body
    } -result {howdy}

test client-carbons-drops-forged {carbon envelope from a foreign bare JID is dropped per XEP-0280 §11} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        # Attacker-shaped envelope: outer @from is not our bare JID.
        # Returning the inner would let any peer inject stanzas as us.
        set carbon [j message -from attacker@evil.org -to user@test.example.com {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from user@test.example.com/res2 -to peer@example.org/x {
                        j body -body forged
                    }
                }
            }
        }]
        c UnwrapCarbon $carbon
    } -result {}

test client-carbons-drops-own-other-resource {a carbon envelope from one of our own full JIDs is another session's forgery, not the server's (XEP-0280 §11: our bare JID)} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        set carbon [j message -from user@test.example.com/res2 -to user@test.example.com/res1 {
            j received -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -from peer@example.org/x -to user@test.example.com/res2 {
                        j body -body forged
                    }
                }
            }
        }]
        c UnwrapCarbon $carbon
    } -result {}

test client-carbons-ignores-plain {a regular message with no carbon wrapper returns empty} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        set m [j message -from peer@example.org/x -to user@test.example.com -type chat {
            j body -body hi
        }]
        c UnwrapCarbon $m
    } -result {}

# -- Ingress addressing -----------------------------------------------------

test client-ingress-fills-absent-from \
    {RFC 6120 §8.1.1.1: a stanza with no from comes from our own account} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        xsearch [c ingressAddresses [j message -type chat {
            j body -body hi
        }]] -get @from
    } -result {user@test.example.com}

test client-ingress-keeps-absent-iq-from \
    {an iq keeps its absent from: response routing reads it as our server} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        xsearch [c ingressAddresses [j iq -type result -id 7] 0] -get @from
    } -result {}

test client-ingress-accepts-a-dotless-domain \
    {a server named localhost, or a LAN host name, is routable: a domain needs no dot} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        list [xsearch [c ingressAddresses [j message -from admin@localhost/x -type chat {
                  j body -body hi
              }]] -get @from] \
             [xsearch [c ingressAddresses [j presence -from localhost]] -get @from] \
             [c ingressAddresses [j message -from "evil host.example" -type chat {
                  j body -body hi
              }]]
    } -result {admin@localhost/x localhost {}}

test client-ingress-refuses-unparseable-address \
    {a from we cannot read as a JID leaves nothing to attribute the stanza to} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        list [c ingressAddresses [j message -from @@@//.. -type chat {
                  j body -body hi
              }]] \
             [c ingressAddresses [j message -from peer@example.org -to @@@ \
                  -type chat {j body -body hi}]]
    } -result {{} {}}

test client-ingress-refuses-a-query \
    {a from or to carrying Tacky's ?query (room@muc?join) is no wire address: nothing of ours sends one and no server routes one, so the stanza is refused like one that does not parse; a ? inside a localpart is the user's and passes} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        list [c ingressAddresses [j message -from test.example.com?x -type chat {j body -body hi}]] \
             [c ingressAddresses [j message -from peer@example.org -to room@muc.example?join \
                  -type chat {j body -body hi}]] \
             [c ingressAddresses [j iq -type result -id 7 -from test.example.com?x] 0] \
             [xsearch [c ingressAddresses [j message -from test.example.com?x@evil.example/r -type chat {
                  j body -body hi
              }]] -get @from]
    } -result {{} {} {} test.example.com?x@evil.example/r}

test client-stanza-unaddressed-does-not-throw \
    {an absent or unparseable address costs the stanza, not the stream} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        list [catch {c.conn feed [j message -type chat {j body -body hi}]}] \
             [catch {c.conn feed [j message -from @@@//.. -type chat {
                  j body -body hi
              }]}] \
             [catch {c.conn feed [j presence -from @@@]}]
    } -result {0 0 0}

# -- change_password ---------------------------------------------------------

set pw_common [tacky_env -mock conn -account user@test.example.com]

proc pw_reply {args} {
    $::_client.conn feed [j iq -from test.example.com \
        -id [xsearch [lindex [$::_client.conn get_written] end] -get @id] {*}$args]
}

test client-password-stored-without-callback {a confirmed change is stored with no -command} \
    {*}$pw_common \
    -body {
        $::_client change_password -password newpass
        pw_reply -type result
        list [$::_client cget -password] \
            [tacky account get -acc user@test.example.com -field password]
    } -result {newpass newpass}

test client-password-answers-command {a confirmed change answers -command with an empty result} \
    {*}$pw_common \
    -body {
        set ::pw_reply pending
        $::_client change_password -password newpass \
            -command {apply {{msg} {set ::pw_reply [list replied $msg]}}}
        pw_reply -type result
        set ::pw_reply
    } -result {replied {}}

test client-password-rejected {a rejected change reports through -onerror and changes nothing} \
    {*}$pw_common \
    -body {
        set ::pw_err ""
        set before [$::_client cget -password]
        $::_client change_password -password newpass \
            -onerror {apply {{msg} {set ::pw_err $msg}}}
        pw_reply -type error {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Too weak"
            }
        }
        list $::pw_err [expr {[$::_client cget -password] eq $before}]
    } -result {{Too weak} 1}

test client-password-rejected-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a rejected change is an error <MethodError> naming account change_password and the account, never silence} \
    {*}$pw_common \
    -body {
        set ::got NONE
        set me [method_errors {
            $::_client change_password -password newpass -command {apply {{r} { set ::got $r }}}
            pw_reply -type error {
                j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc]
    } -result {NONE 1 account change_password user@test.example.com}

test client-password-rejected-no-text {a rejected change with no text falls back to the condition} \
    {*}$pw_common \
    -body {
        set ::pw_err ""
        $::_client change_password -password newpass \
            -onerror {apply {{msg} {set ::pw_err $msg}}}
        pw_reply -type error {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        set ::pw_err
    } -result {not-acceptable}


# #59: ejabberd refuses a change (not-allowed) on a stream signed in with a
# FAST token, or resumed from one; the change goes over a stream of its own
# that signs in with the current password.
proc pw_not_allowed {} {
    pw_reply -type error {
        j error -type cancel {
            j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Account must me authenticated with current password"
        }
    }
}

test client-password-not-allowed-goes-over-a-password-stream \
    {a change refused not-allowed (ejabberd on a FAST or resumed session, #59) goes once over a stream of its own signed in with -old_password: same server, no FAST token, no stream management, no reconnect; its answer stores the new password, answers -command and closes that stream} \
    {*}$pw_common \
    -body {
        set ::pw_reply pending
        $::_client.conn configure -fast-token tok -fast-token-mechanism HT-SHA-256-EXPR
        $::_client change_password -password newpass -old_password oldpass \
            -command {apply {{msg} {set ::pw_reply [list replied $msg]}}}
        pw_not_allowed
        set pw $::_client.pwconn
        set opened [list [$pw cget -host] [$pw cget -username] [$pw cget -password] \
            [$pw cget -fast-token] [$pw cget -user-agent-id] [$pw cget -sm] [$pw cget -autoreconnect] \
            [string match tacky-password-* [$pw cget -resource]] [$pw get_connects]]
        set mainWritten [llength [$::_client.conn get_written]]
        $pw fire_ready 0
        set iq [lindex [$pw get_written] end]
        set sent [list [xsearch $iq -get @type] [xsearch $iq query -ns jabber:iq:register username -get body] \
            [xsearch $iq query password -get body]]
        $pw feed [j iq -type result -id [xsearch $iq -get @id] -from test.example.com]
        list $opened $sent $::pw_reply [$::_client cget -password] \
            [tacky account get -acc user@test.example.com -field password] [$pw get_closed] \
            [expr {[llength [$::_client.conn get_written]] == $mainWritten}]
    } -result {{test.example.com user oldpass {} {} 0 0 1 1} {set user newpass} {replied {}} newpass newpass 1 1}

test client-password-stream-keeps-the-sign-in-protocol-and-pin \
    {the password stream signs in as the account's own does (the audit's A6): its -sasl2 and its -sasl-pin, not auto with no pin} \
    {*}$pw_common \
    -body {
        $::_client.conn configure -sasl2 require -sasl-pin {sasl2 1 mechanism plus cb tls-exporter ssdp 1}
        $::_client change_password -password newpass -old_password oldpass
        pw_not_allowed
        set pw $::_client.pwconn
        list [$pw cget -sasl2] [$pw cget -sasl-pin]
    } -result {require {sasl2 1 mechanism plus cb tls-exporter ssdp 1}}

test client-password-a-wrong-current-password-says-so \
    {the password stream's sign-in refused: the change fails saying the current password is not correct, and the stored password stays (#59)} \
    {*}$pw_common \
    -body {
        set ::pw_err ""
        set before [$::_client cget -password]
        $::_client change_password -password newpass -old_password wrong \
            -onerror {apply {{msg} {set ::pw_err $msg}}}
        pw_not_allowed
        set pw $::_client.pwconn
        {*}[$pw cget -onautherror] "not-authorized"
        list $::pw_err [expr {[$::_client cget -password] eq $before}] [$pw get_closed]
    } -result {{The current password is not correct} 1 1}

test client-password-the-password-stream-refused-too-is-told \
    {a change the password stream's server refuses as well is told with its words, once; nothing stored (#59)} \
    {*}$pw_common \
    -body {
        set ::pw_err {}
        $::_client change_password -password newpass -old_password oldpass \
            -onerror {apply {{msg} {lappend ::pw_err $msg}}}
        pw_not_allowed
        set pw $::_client.pwconn
        $pw fire_ready 0
        set iq [lindex [$pw get_written] end]
        $pw feed [j iq -type error -id [xsearch $iq -get @id] -from test.example.com {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Too weak"
            }
        }]
        list $::pw_err [expr {[$::_client cget -password] ne "newpass"}]
    } -result {{{Too weak}} 1}

# A device linked by a FAST token, with no password (the row's or given).
proc pw_ask {args} {
    set ::pw_err {}
    set n [llength [$::_client.conn get_written]]
    if {[catch {$::_client change_password -password newpass {*}$args \
            -command {apply {{r} { lappend ::pw_err ok }}} \
            -onerror {apply {{m} { lappend ::pw_err [dict getdef [::tacky::xmpp::refusal::current] code ""] $m }}}} m o]} {
        # (The wire has the code of a thrown error by the same proc.)
        lappend ::pw_err [::tacky::xmpp::refusal::code [dict get $o -errorcode]] $m
    }
    return [expr {[llength [$::_client.conn get_written]] - $n}]
}

test client-password-needed-has-a-code-and-is-not-sent-again \
    {no current password known and the server refuses the change (not-allowed: a session signed in with a FAST token): the errorcode TACKY ACCOUNT PASSWORD_NEEDED and no second stream; from then on nothing is sent and the call fails so at once, a resume keeping that; with -old_password the change goes by its own stream; a fresh session asks the server anew} \
    {*}$pw_common \
    -body {
        $::_client configure -password ""
        $::_client.conn configure -bound-jid user@test.example.com/res
        set out {}
        lappend out [pw_ask]
        pw_not_allowed
        lappend out $::pw_err [llength [info commands $::_client.pwconn]] [pw_ask] $::pw_err
        $::_client.conn fire_ready 1
        update
        lappend out [pw_ask] $::pw_err
        lappend out [pw_ask -old_password oldpass]
        pw_not_allowed
        lappend out [[set c $::_client.pwconn] cget -password]
        {*}[$c cget -onautherror] "not-authorized"
        $::_client.conn fire_ready 0
        update
        lappend out [pw_ask]
    } -result {1 {{TACKY ACCOUNT PASSWORD_NEEDED} {The server wants the current password to change it}} 0 0 {{TACKY ACCOUNT PASSWORD_NEEDED} {The server wants the current password to change it}} 0 {{TACKY ACCOUNT PASSWORD_NEEDED} {The server wants the current password to change it}} 1 oldpass 1}

test client-password-change-by-a-token-where-the-server-takes-it \
    {no current password known and a server that takes the change on such a session (a stock Prosody): it is changed, and stored, as with a password} \
    {*}$pw_common \
    -body {
        $::_client configure -password ""
        set sent [pw_ask]
        pw_reply -type result
        list $sent $::pw_err [tacky account get -acc user@test.example.com -field password]
    } -result {1 ok newpass}

test client-password-form-wanting-the-current-one-has-the-code \
    {a server's form with a required old_password, none known: the same errorcode, the form not sent} \
    {*}$pw_common \
    -body {
        $::_client configure -password ""
        pw_ask
        set n [llength [$::_client.conn get_written]]
        pw_reply -type error {
            j query -ns jabber:iq:register {
                j x -ns jabber:x:data -type form {
                    j field -var FORM_TYPE -type hidden { j value -body jabber:iq:register:changepassword }
                    foreach v {username old_password password} { j field -var $v -type text-single { j required } }
                }
            }
            j error -type modify { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        list $::pw_err [expr {[llength [$::_client.conn get_written]] - $n}]
    } -result {{{TACKY ACCOUNT PASSWORD_NEEDED} {The server wants the current password to change it}} 0}

test client-unregister-by-a-token-is-sent \
    {the account's removal goes out on a session with no password known, also after a password change was refused on it: the servers that refuse the change take it} \
    {*}$pw_common \
    -body {
        $::_client configure -password ""
        pw_ask
        pw_not_allowed
        $::_client unregister
        llength [xsearch [lindex [$::_client.conn get_written] end] query -ns jabber:iq:register remove]
    } -result 1

test client-connect-names-the-users-language-on-the-stream {connect gives the conn the `language` setting as -lang (the stream header's xml:lang, RFC 6120 §4.7.4); none set and no locale, none; a value that is no language tag is not passed on (PA2 L1)} \
    {*}$pw_common \
    -body {
        set saved {}
        foreach v {LC_ALL LC_MESSAGES LANG} {
            if {[info exists ::env($v)]} { dict set saved $v $::env($v) }
            unset -nocomplain ::env($v)
        }
        set out {}
        try {
            foreach lang {uk "" "en'><x"} {
                tacky setting set -key language -value $lang
                $::_client connect
                lappend out [$::_client.conn cget -lang]
            }
            tacky setting set -key language -value ""
            set ::env(LANG) pt_BR.UTF-8
            $::_client connect
            lappend out [$::_client.conn cget -lang]
        } finally {
            tacky setting set -key language -value ""
            foreach v {LC_ALL LC_MESSAGES LANG} { unset -nocomplain ::env($v) }
            dict for {v x} $saved { set ::env($v) $x }
        }
        set out
    } -result {uk {} {} pt-BR}

test client-password-change-refused-over-an-unprotected-stream \
    {no password change goes over a stream that is not encrypted, or whose certificate only the user's time-limited exception lets through: the call fails saying why and nothing is written; a pinned or verified certificate is fine (XEP-0077 3.3, PA2 M2)} \
    {*}$pw_common \
    -body {
        set out {}
        foreach {enc exc} {0 0 1 1} {
            $::_client.conn set_trust $enc $exc
            $::_client.conn clear
            set code [catch {$::_client change_password -password newpass} msg]
            lappend out $code [llength [$::_client.conn get_written]] \
                [string match "The password is not changed: *[expr {$enc ? "exception" : "not encrypted"}]*" $msg]
        }
        $::_client.conn set_trust 1 0
        $::_client change_password -password newpass
        lappend out [xsearch [lindex [$::_client.conn get_written] end] query password -get body]
    } -result {1 0 1 1 0 1 newpass}

test client-password-change-while-disconnected-says-so {a password change with no connection fails saying the account is not connected, not that the stream is unencrypted (the session's status has encrypted 0 then), and writes nothing (RV26 L4)} \
    {*}$pw_common \
    -body {
        $::_client.conn set_trust 0 0 0
        $::_client.conn clear
        set code [catch {$::_client change_password -password newpass} msg]
        list $code $msg [llength [$::_client.conn get_written]]
    } -result {1 {The password is not changed: the account is not connected} 0}

# -- unregister (XEP-0077 <remove/>) -------------------------------------------

test client-unregister-asks-the-server {unregister sends <remove/> to the account's server, with no to (XEP-0077 3.2: none for the entity's own server)} \
    {*}$pw_common \
    -body {
        $::_client unregister
        set iq [lindex [$::_client.conn get_written] end]
        list [xsearch $iq -get @type] [dict exists $iq attrs to] \
            [llength [xsearch $iq query -ns jabber:iq:register remove]]
    } -result {set 0 1}

test client-unregister-answers-command {a confirmed removal answers -command with an empty result and removes nothing locally} \
    {*}$pw_common \
    -body {
        set ::unreg pending
        $::_client unregister -command {apply {{msg} {set ::unreg [list gone $msg]}}}
        pw_reply -type result
        list $::unreg [tacky account exists -acc user@test.example.com]
    } -result {{gone {}} 1}

test client-unregister-rejected {a refused removal reports through -onerror} \
    {*}$pw_common \
    -body {
        set ::unreg_err ""
        $::_client unregister -onerror {apply {{msg} {set ::unreg_err $msg}}}
        pw_reply -type error {
            j error -type cancel { j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set ::unreg_err
    } -result {not-allowed}

# The session bound as user@test.example.com/res, as the server reports it.
proc unreg_bound {} {
    $::_client.conn configure -bound-jid user@test.example.com/res
    $::_client.conn fire_bound
    $::_client.conn fire_ready 0
}

# {answer enabled-in-client enabled-in-row conn-closed dials-after}: what an
# unregister left behind once SCRIPT ended it.
proc unreg_after {script} {
    set ::unreg pending
    $::_client unregister -command {apply {{msg} {set ::unreg [list gone $msg]}}} \
        -onerror {apply {{msg} {set ::unreg [list error $msg]}}}
    set dials [$::_client.conn get_connects]
    uplevel 1 $script
    # Whatever would dial again now must not.
    catch {$::_client connect}
    list $::unreg [$::_client cget -enabled] \
        [tacky account get -acc user@test.example.com -field enabled] \
        [$::_client.conn get_closed] [expr {[$::_client.conn get_connects] - $dials}]
}

test client-unregister-result-from-own-full-jid {ejabberd answers <remove/> from this session's full JID: that result is success, the account is disabled and closed, and nothing dials again} \
    {*}$pw_common \
    -body {
        unreg_bound
        unreg_after {
            $::_client.conn feed [j iq -type result -from user@test.example.com/res \
                -to user@test.example.com/res \
                -id [xsearch [lindex [$::_client.conn get_written] end] -get @id]]
        }
    } -result {{gone {}} 0 0 1 0}

test client-unregister-stream-conflict-is-success {the server ends the stream with <conflict/> "User removed" and no result: success, no resource minted, no redial, the account disabled} \
    {*}$pw_common \
    -body {
        unreg_bound
        set before [$::_client.conn cget -resource]
        lappend r {*}[unreg_after {
            {*}[$::_client.conn cget -onresourceconflict]
        }]
        lappend r [expr {[$::_client.conn cget -resource] eq $before}]
    } -result {{gone {}} 0 0 1 0 1}

test client-unregister-stream-error-is-success {the stream errors a removal ends with (conflict, not-authorized) while the removal is out answer it (XEP-0077 3.2's SHOULD), however conn reports the end, and so does the SASL not-authorized of the dial after it} \
    {*}$pw_common \
    -body {
        set out {}
        foreach {how msg} {interrupted {stream error: not-authorized: Account deleted}
                           autherror {stream error: conflict: User removed}
                           autherror {authentication failed: not-authorized}} {
            tacky account enable -acc user@test.example.com
            set ::_client [tacky client user@test.example.com]
            unreg_bound
            lappend out [lrange [unreg_after [list $::_client.conn fire_$how $msg]] 0 1]
        }
        set out
    } -result {{{gone {}} 0} {{gone {}} 0} {{gone {}} 0}}

# The footer alone (the review of 2026-11-07, A-M3): the removal's answer
# once the server has acknowledged the <remove/>, a proxy's or a restart's
# before that.
test client-unregister-footer-after-the-ack-is-success {the server's footer after its ack of the <remove/> (XEP-0198, or the ping that stands in for it) answers the removal: the account disabled, no redial} \
    {*}$pw_common \
    -body {
        unreg_bound
        unreg_after {
            $::_client.conn fire_acked [list [lindex [$::_client.conn get_written] end]]
            $::_client.conn fire_disconnect "stream closed by the server"
        }
    } -result {{gone {}} 0 0 1 0}

test client-unregister-footer-before-the-ack-waits {a footer (or a WebSocket <close/>) the server's ack of the <remove/> has not preceded is a proxy's or a restart's, no answer: the request waits, the account stays enabled; an ack of other stanzas counts for nothing} \
    {*}$pw_common \
    -body {
        unreg_bound
        lrange [unreg_after {
            $::_client.conn fire_acked [list [j message -to peer@example.com -id m1 { j body -body hi }]]
            $::_client.conn fire_disconnect "stream closed by the server"
        }] 0 1
    } -result {pending 1}

test client-unregister-footer-then-not-authorized-is-success {a footer without the ack, then the next dial refused with SASL not-authorized: the account is gone, the removal answered} \
    {*}$pw_common \
    -body {
        unreg_bound
        lrange [unreg_after {
            $::_client.conn fire_disconnect "stream closed by the server"
            $::_client.conn fire_autherror "authentication failed: not-authorized"
        }] 0 1
    } -result {{gone {}} 0}

test client-unregister-footer-of-an-earlier-removal-s-ack-does-not-count {a second removal after a refused first one watches its own <remove/>: the first one's ack does not make the footer its answer} \
    {*}$pw_common \
    -body {
        unreg_bound
        set ::unreg_err ""
        $::_client unregister -onerror {apply {{msg} {set ::unreg_err $msg}}}
        set first [lindex [$::_client.conn get_written] end]
        pw_reply -type error {
            j error -type cancel { j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        lrange [unreg_after {
            $::_client.conn fire_acked [list $first]
            $::_client.conn fire_disconnect "stream closed by the server"
        }] 0 1
    } -result {pending 1}

test client-unregister-other-stream-error-waits {any other stream error while the removal is out (a server's restart, a timeout, a reset, a redirect, a policy) is no answer: the request waits, the account stays enabled} \
    {*}$pw_common \
    -body {
        set out {}
        foreach {how msg} {interrupted {stream error: system-shutdown}
                           interrupted {stream error: connection-timeout: idle}
                           disconnect {stream error: reset}
                           interrupted {stream error: see-other-host}
                           disconnect {stream error: policy-violation: Too many unacked stanzas}} {
            tacky account enable -acc user@test.example.com
            set ::_client [tacky client user@test.example.com]
            unreg_bound
            lappend out [lrange [unreg_after [list $::_client.conn fire_$how $msg]] 0 2]
        }
        set out
    } -result {{pending 1 1} {pending 1 1} {pending 1 1} {pending 1 1} {pending 1 1}}

test client-unregister-link-drop-waits {a link that drops while the removal is out (no stream error, no footer) is no answer: the request waits for the session to come back} \
    {*}$pw_common \
    -body {
        unreg_bound
        lrange [unreg_after { $::_client.conn fire_interrupted "connection reset by peer" }] 0 1
    } -result {pending 1}

# A request made while the link is down that its offline deadline answers
# is withdrawn from the stream (iq.tcl -withdraw-command, conn withdraw): the
# server never gets what the caller was told had failed (the review of
# 2026-11-07, A-M1).
test client-unregister-timed-out-is-withdrawn {an unregister made with the link down, answered by its offline deadline, tells -onerror, clears the removal and is taken off the stream; the account stays} \
    {*}$pw_common \
    -body {
        $::_client iq configure -offline-timeout 20
        set ::unreg pending
        $::_client unregister -onerror {apply {{msg} {set ::unreg [list error $msg]}}}
        set id [xsearch [lindex [$::_client.conn get_written] end] -get @id]
        after 80 {set ::unreg_wait 1}
        vwait ::unreg_wait
        # The removal is over: a new call asks the server again.
        set before [llength [$::_client.conn get_written]]
        $::_client unregister
        list $::unreg [expr {[$::_client.conn get_withdrawn] eq [list [list $id ""]]}] \
            [$::_client cget -enabled] [expr {[llength [$::_client.conn get_written]] - $before}]
    } -result {{error {No response from the server}} 1 1 1}

test client-password-timed-out-is-withdrawn {a password change made with the link down, answered by its offline deadline, tells -onerror and is taken off the stream: the old password stays} \
    {*}$pw_common \
    -body {
        $::_client iq configure -offline-timeout 20
        set before [$::_client cget -password]
        set ::pw_err pending
        $::_client change_password -password newpass -onerror {apply {{msg} {set ::pw_err $msg}}}
        set id [xsearch [lindex [$::_client.conn get_written] end] -get @id]
        after 80 {set ::pw_wait 1}
        vwait ::pw_wait
        list $::pw_err [expr {[$::_client.conn get_withdrawn] eq [list [list $id test.example.com]]}] \
            [expr {[$::_client cget -password] eq $before}]
    } -result {{No response from the server} 1 1}

test client-unregister-a-second-call-shares-the-answer {a second unregister while one is out sends nothing more and hears the same answer} \
    {*}$pw_common \
    -body {
        unreg_bound
        set ::second pending
        set before [llength [$::_client.conn get_written]]
        $::_client unregister -command {apply {{msg} {set ::first gone}}}
        $::_client unregister -command {apply {{msg} {set ::second gone}}}
        set sent [expr {[llength [$::_client.conn get_written]] - $before}]
        pw_reply -type result
        list $sent $::first $::second
    } -result {1 gone gone}

test client-unregister-routes-through-account {tacky account unregister reaches the client with -acc removed} \
    {*}$pw_common \
    -body {
        tacky account unregister -acc user@test.example.com
        set iq [lindex [$::_client.conn get_written] end]
        llength [xsearch $iq query -ns jabber:iq:register remove]
    } -result 1

# -- durable (ROBOTS.md's "The store") ---------------------------------------

test client-durable-once-per-batch {a batch of inbound stanzas is followed by one durable, from the idle callback} \
    -setup [dict get $common -setup] -cleanup [dict get $common -cleanup] \
    -body {
        c.conn feed [j message -from a@example.org -type chat {j body -body one}]
        c.conn feed [j message -from b@example.org -type chat {j body -body two}]
        set before [c.conn get_durables]
        update idletasks
        list $before [c.conn get_durables]
    } -result {0 1}

test client-durable-before-a-sign-out {what came just before a sign-out is stored and said durable before the stream closes, so the last <a/> counts it; with nothing waiting nothing is said; a sign-out asked for while a stanza is handled leaves that one uncounted} \
    {*}$common \
    -body {
        set out [list]
        foreach i {1 2 3} { c.conn feed [j message -from bob@example.com/p -to user@example.com/res -type chat -id m$i { j body -body hi }] }
        set before [c.conn get_durables]
        c disconnect
        lappend out [expr {[c.conn get_durables] - $before}] [[c store] holding]
        c disconnect
        lappend out [expr {[c.conn get_durables] - $before}]
        c bus subscribe signout message:<New> [list apply {{args} { c disconnect }}]
        c.conn feed [j message -from bob@example.com/p -to user@example.com/res -type chat -id m4 { j body -body hi }]
        lappend out [expr {[c.conn get_durables] - $before}]
    } -result {1 0 1 1}

# A burst's writes share one commit, made before the durable that acks them
# (tacky_store hold; the user, 2026-10-21: a resume after a sleep a minute
# behind the phone, a commit an fsync and 8.7 ms on a btrfs home).
test client-durable-one-commit-per-batch {the writes of a batch of inbound messages are committed once, when the idle callback says durable, and not before} \
    -setup [dict get $common -setup] -cleanup [dict get $common -cleanup] \
    -body {
        set db [[c store] db]
        set ::commits 0
        $db commit_hook {expr {[incr ::commits] * 0}}
        c.conn feed [j message -from a@example.org/x -type chat -id m1 {j body -body one}]
        c.conn feed [j message -from b@example.org/x -type chat -id m2 {j body -body two}]
        set before [list $::commits [[c store] holding] [c.conn get_durables]]
        update idletasks
        $db commit_hook {}
        list $before $::commits [[c store] holding] [c.conn get_durables]
    } -result {{0 1 0} 1 0 1}

test client-burst-settles-before-a-send {a message of ours with a body settles the open burst before it is written; a receipt leaves it open} \
    -setup [dict get $common -setup] -cleanup [dict get $common -cleanup] \
    -body {
        c.conn feed [j message -from a@example.org/x -type chat -id m1 {j body -body one}]
        c write [j message -to a@example.org/x -type chat {
            j received -ns urn:xmpp:receipts -id m1
        }]
        set afterReceipt [[c store] holding]
        c write [j message -to a@example.org/x -type chat {j body -body reply}]
        set afterBody [[c store] holding]
        update idletasks
        list $afterReceipt $afterBody [c.conn get_durables]
    } -result {1 0 1}

# A burst's commit that fails rolls its writes back; the session's count
# of what it handled still holds them, so no <a/> goes out again on that
# stream -- the server sends them again on the next one, which the resume's
# durable count asks for -- and a message of ours is not written past it
# (the audit of 2026-10-23).
test client-failed-commit-holds-the-acks-until-the-next-stream {after a burst's commit fails nothing is acked on the stream, even when a later commit succeeds; a ready stream lifts it} \
    -setup [dict get $common -setup] -cleanup [dict get $common -cleanup] \
    -body {
        set db [[c store] db]
        c.conn feed [j message -from a@example.org/x -type chat -id m1 {j body -body one}]
        $db commit_hook {expr 1}
        update idletasks
        $db commit_hook {}
        set failed [c.conn get_durables]
        c.conn feed [j message -from b@example.org/x -type chat -id m2 {j body -body two}]
        update idletasks
        set held [c.conn get_durables]
        c.conn configure -bound-jid [jid bare [c cget -jid]]/res
        c.conn fire_ready 1
        c.conn feed [j message -from b@example.org/x -type chat -id m3 {j body -body three}]
        update idletasks
        list $failed $held [c.conn get_durables]
    } -result {0 0 1}

test client-failed-commit-sends-no-message {a message of ours whose commit before it fails is not written, and the caller hears why} \
    -setup [dict get $common -setup] -cleanup [dict get $common -cleanup] \
    -body {
        set db [[c store] db]
        c.conn feed [j message -from a@example.org/x -type chat -id m1 {j body -body one}]
        c.conn clear
        $db commit_hook {expr 1}
        set rc [catch {c write [j message -to a@example.org/x -type chat {j body -body reply}]} err opts]
        $db commit_hook {}
        list $rc [dict get $opts -errorcode] [llength [c.conn get_written]]
    } -result {1 {TACKY store COMMIT} 0}

test client-durable-stands-down-for-the-host {with ::tacky::durable_by_host set the client says nothing: the host's sync loop owns the receipt} \
    -setup [dict get $common -setup] -cleanup [concat [dict get $common -cleanup] {; unset -nocomplain ::tacky::durable_by_host}] \
    -body {
        namespace eval ::tacky {variable durable_by_host 1}
        c.conn feed [j message -from a@example.org -type chat {j body -body one}]
        update idletasks
        c.conn get_durables
    } -result 0

# A flood (a transport's roster presences at login, ten thousand and more)
# arrives as one long run of deliveries: the queue never drains, so the idle
# callback alone would say nothing until the end, and every <r/> of the
# server in between would be answered with the h of before the flood -- past
# the server's unacked limit, a closed stream and the same flood again. The
# client says durable itself every 50 stanzas: at the top of the 51st, with
# the 50 before it handled.
test client-durable-every-50-in-a-burst {a synchronous burst of 1000 stanzas is followed by a durable every 50 handled, before any idle callback} \
    -setup [dict get $common -setup] -cleanup [dict get $common -cleanup] \
    -body {
        for {set i 0} {$i < 1000} {incr i} {
            c.conn feed [j presence -from u$i@tg.example.org/tg]
        }
        set marks [c.conn get_durable_marks]
        set gaps {}
        set prev 0
        foreach m $marks { lappend gaps [expr {$m - $prev}]; set prev $m }
        update idletasks
        list [llength $marks] [lsort -unique $gaps] [lindex $marks end] \
            [lindex [c.conn get_durable_marks] end]
    } -result {19 50 950 1000}

# The timer covers what the count does not reach while the queue stays busy:
# here an `after 0` chain feeds a stanza every 20 ms for 400 ms (fewer than
# 50), each callback re-arming the next, so the loop always has a timer due
# and never reaches its idle callbacks -- the test's own `after idle` proves
# it -- and the durable still comes, from the 200 ms timer.
test client-durable-timer-under-a-busy-queue {with the event queue never empty and fewer than 50 stanzas the 200 ms timer says durable; the idle callback never ran} \
    -setup [dict get $common -setup] \
    -body {
        set ::idleRan 0
        after idle {set ::idleRan 1}
        set ::pumpStart [clock milliseconds]
        set ::pumpLast 0
        set ::pumpFed 0
        proc ::pump {} {
            set now [clock milliseconds]
            if {$now - $::pumpStart >= 400} {
                set ::pumpDone [list $::idleRan $::pumpFed [c.conn get_durable_marks]]
                return
            }
            if {$now - $::pumpLast >= 20} {
                set ::pumpLast $now
                c.conn feed [j presence -from u$::pumpFed@tg.example.org/tg]
                incr ::pumpFed
            }
            after 0 ::pump
        }
        after 0 ::pump
        vwait ::pumpDone
        lassign $::pumpDone idle fed marks
        list $idle [expr {$fed < 50}] [expr {[llength $marks] >= 1}] \
            [expr {[llength $marks] && [lindex $marks 0] > 0 && [lindex $marks 0] < $fed}]
    } -cleanup [concat [dict get $common -cleanup] {; rename ::pump {}; unset -nocomplain ::pumpDone ::idleRan}] \
    -result {0 1 1 1}

test client-close-publishes-disconnect {closing the account's connection is a <Disconnect> on the bus} \
    {*}$common \
    -body {
        set got 0
        c bus subscribe _ <Disconnect> {apply {{args} { incr ::got }}}
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 0
        c disconnect
        set got
    } -result {1}

# -- shutdown ---------------------------------------------------------------

test client-shutdown-order {<Closing> comes while the link is up, then the stream closes (<Disconnect>), then what is pending fails; once} \
    {*}$common \
    -body {
        set ::got {}
        c bus subscribe _ <Closing> {apply {{args} {
            lappend ::got [list closing [dict get $args -reason] closed=[c.conn get_closed]]
        }}}
        c bus subscribe _ <Disconnect> {apply {{args} { lappend ::got disconnect }}}
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 0
        c iq request -type get -to test.example.com -payload [j ping -ns urn:xmpp:ping] \
            -command {apply {{st} { lappend ::got [list failed [xsearch $st error text -get body]] }}}
        c shutdown "account disabled"
        c shutdown "account disabled"
        list $::got closed=[c.conn get_closed] live=[c iq IsLive]
    } -result {{{closing {account disabled} closed=0} disconnect {failed {account disabled}}} closed=1 live=0}

test client-shutdown-runs-again-after-enable {an account disabled, enabled and disabled again ends what it has going each time: shutdown's once-only flag is cleared by -enabled 1, and the client is off the network between (write dropped) and on again after} \
    {*}$common \
    -body {
        set ::got {}
        c bus subscribe _ <Closing> {apply {{args} { lappend ::got [dict get $args -reason] }}}
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 0
        c shutdown "account disabled"
        set before [llength [c.conn get_written]]
        c write [j presence]
        set off [expr {[llength [c.conn get_written]] - $before}]
        c configure -enabled 1
        c.conn fire_ready 0
        set before [llength [c.conn get_written]]
        c write [j presence]
        set on [expr {[llength [c.conn get_written]] - $before}]
        c shutdown "account disabled"
        list $::got $off $on
    } -result {{{account disabled} {account disabled}} 0 1}

test client-shutdown-fails-requests-asked-meanwhile {a request a failed handler makes is failed too} \
    {*}$common \
    -body {
        set ::got {}
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 0
        c iq request -type get -to test.example.com -payload [j ping -ns urn:xmpp:ping] \
            -command {apply {{st} {
                lappend ::got [xsearch $st error text -get body]
                c iq request -type get -to test.example.com \
                    -payload [j ping -ns urn:xmpp:ping] \
                    -command {apply {{st} {
                        lappend ::got [xsearch $st error text -get body]
                    }}}
            }}}
        c shutdown "account removed"
        set ::got
    } -result {{account removed} {account removed}}

test client-shutdown-gives-up-on-a-handler-that-always-asks-again {failAll is bounded: a handler that asks again every time is not an endless loop} \
    {*}$common \
    -body {
        set ::asked 0
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn fire_ready 0
        proc ::ask_again {st} {
            incr ::asked
            c iq request -type get -to test.example.com \
                -payload [j ping -ns urn:xmpp:ping] -command ::ask_again
        }
        ::ask_again ""
        c shutdown "account removed"
        # The last round's request is still out, for the teardown to fail.
        proc ::ask_again {st} {}
        list [expr {$::asked > 1 && $::asked <= 40}] [c iq IsLive]
    } -cleanup [concat [dict get $common -cleanup] {; rename ::ask_again {}}] \
    -result {1 0}

test client-destroy-ends-what-is-live {a destroyed client says <Closing> before its link closes} \
    -setup [dict get $common -setup] \
    -body {
        tacky_client ::gone -host test.example.com -port 5222 \
            -username user -password pass -resource res
        set ::got {}
        ::gone bus subscribe _ <Closing> {apply {{args} {
            lappend ::got [list [dict get $args -reason] closed=[::gone.conn get_closed]]
        }}}
        ::gone destroy
        set ::got
    } -cleanup [concat [dict get $common -cleanup] {; catch {::gone destroy}}] \
    -result {{{account closed} closed=0}}

test client-suspend-holds-the-iq-clock {a request made before a suspend does not time out while the session is held} \
    {*}$common \
    -body {
        c.conn configure -bound-jid "user@test.example.com/res1"
        c.conn connect
        c.conn fire_ready 0
        set ::iq_got {}
        c iq request -to peer@example.org -timeout 30 -payload [j query -ns urn:test] \
            -command {apply {{stanza} { lappend ::iq_got [xsearch $stanza -get @type] }}}
        c suspend
        set ::idle 0
        after 200 {set ::idle 1}
        vwait ::idle
        set ::iq_got
    } -result {}
