# XEP-0493 OAuth sign-in against a real server.
#
# Prosody (with_prosody.sh) is the one rig with the whole of it: OAUTHBEARER
# in core, the authorization server from the community mod_http_oauth2
# (RFC 8414 metadata at http://127.0.0.1:5280/.well-known/oauth-authorization-server,
# the port XMPP_HTTP_PORT when the rig was given one,
# RFC 7591 registration, PKCE required) and XEP-0494 from
# mod_client_management. The suite plays the browser itself: it opens the
# URL oauth_begin answers, posts the login form (username, password) to
# the same /authorize URL, posts the consent form back (its user_token,
# consent=granted and the scope boxes it ticks), and reads the code from
# the page the out-of-band redirect (urn:ietf:wg:oauth:2.0:oob) shows, in
# <input name="authorization_code" value="...">. All of it is plain http
# to 127.0.0.1, which is why the core's own HTTP client takes it.
#
# Prosody's mod_client_management (prosody-modules e96e6c840788) never
# links a session to the OAuth grant it signed in with: is_client_active
# calls tokenauth.get_grant_info(client.auth_token_id) without the username
# that function takes first, so the lookup always fails. The grant is then
# listed as an entry of its own (grant/<id>, type access, auth grant, the
# registered client's name and uri), and this device's session entry
# (client/<user-agent id>) shows no auth until it signs in by FAST. The
# clients tests check both entries as the server lists them.
#
# ejabberd implements none of OAUTHBEARER, RFC 8414 or RFC 7591, but signs
# in by its own X-OAUTH2 with a token ejabberdctl issues: with_ejabberd.sh
# mints one for test@ at start-up (XMPP_OAUTH_TOKEN), and one ejabberd test
# here signs in with it as a token the host got itself. The others play the
# browser on ejabberd's own page: oauth_begin (the discovery dial finds
# X-OAUTH2 and no OAUTHBEARER) answers /oauth/authorization_token on the
# rig's HTTP port, given as -authorization_endpoint (the rig serves it on
# plain http to 127.0.0.1); the suite GETs the form, posts it back with the
# password as a browser does, reads the 302's Location without following
# it, and hands that URL to oauth_finish -url.
#
# MongooseIM has neither (`notMongoose` on every test): no OAUTHBEARER, no
# authorization server, no X-OAUTH2; its own token sign-in is X-OAUTH
# (mod_auth_token), which libtacky does not speak. Nor has Openfire
# (`notOpenfire`): no OAUTHBEARER, no X-OAUTH2, no authorization server.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require http

namespace eval ::test::oauth_int {

    variable HOST "example.local"
    variable TEST "test@example.local"
    variable TIMEOUT 20000

    proc cleanup {} {
        variable TEST
        catch {tacky account disable -acc $TEST}
        catch {tacky destroy}
    }

    proc field {acc name} {
        wait_call tacky account get -acc $acc -field $name
    }

    # Poll the row until $name is not $old (a token is stored by its own
    # event, a moment after the state says connected).
    proc waitField {acc name {old ""} {ms 10000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            set v [field $acc $name]
            if {$v ne $old} { return $v }
            after 100 [list set [namespace current]::tick 1]
            vwait [namespace current]::tick
        }
        error "the account's $name never changed from \"$old\""
    }

    # A call answering through -command/-onerror: its result, or a failure
    # with the error's own words (wait_call arms no -onerror, and its
    # timeout would hide them).
    variable Seq 0
    proc call {args} {
        variable Seq
        set v [namespace current]::call[incr Seq]
        set $v ""
        {*}$args -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v m} { set $v [list error $m] }} $v]
        wait_var $v 40000
        lassign [set $v] status r
        unset $v
        if {$status ne "ok"} { error "[lrange $args 0 2]: $r" }
        return $r
    }

    # One HTTP exchange with the authorization server; answers the body,
    # and fails with the status and body unless it is 200.
    proc fetch {url {form ""}} {
        set opts [list -timeout 10000]
        if {$form ne ""} { lappend opts -query [::http::formatQuery {*}$form] }
        set tok [::http::geturl $url {*}$opts]
        try {
            set code [::http::ncode $tok]
            set body [::http::data $tok]
        } finally {
            ::http::cleanup $tok
        }
        if {$code != 200} {
            error "HTTP $code from [lindex [split $url ?] 0]: [string range $body 0 400]"
        }
        return $body
    }

    # The value of the <input> named $name on an HTML page, or "".
    proc inputValue {html name} {
        foreach tag [regexp -all -inline {<input[^>]*>} $html] {
            if {[regexp "name=\"$name\"" $tag]
                    && [regexp {value="([^"]*)"} $tag -> v]} {
                return [string map {&amp; & &quot; \" &#39; ' &lt; < &gt; >} $v]
            }
        }
        return ""
    }

    # What a user does in the browser with the URL oauth_begin answered:
    # sign in as $user, allow every scope offered, and read the code off
    # the out-of-band page.
    proc authorize {url user pass} {
        set login [fetch $url]
        if {![string match {*name="password"*} $login]} {
            error "the authorization page asks for no password: [string range $login 0 400]"
        }
        set consent [fetch $url [list username $user password $pass]]
        set userToken [inputValue $consent user_token]
        if {$userToken eq ""} {
            error "the login was not taken: [string range $consent 0 600]"
        }
        set form [list user_token $userToken consent granted]
        foreach tag [regexp -all -inline {<input[^>]*name="scope"[^>]*>} $consent] {
            if {[regexp {value="([^"]*)"} $tag -> scope]} { lappend form scope $scope }
        }
        set oob [fetch $url $form]
        set code [inputValue $oob authorization_code]
        if {$code eq ""} {
            error "no authorization code on the out-of-band page: [string range $oob 0 600]"
        }
        return $code
    }

    # The whole sign-in of a new device: oauth_begin, the browser's part,
    # oauth_finish, and the connect that follows.
    proc signIn {} {
        variable TEST
        variable TIMEOUT
        server_tacky
        set begun [call tacky account oauth_begin -acc $TEST]
        set code [authorize [dict get $begun url] test testpass]
        set seen [expect_events [list [list conn <State> -acc $TEST -state connected]]]
        set jid [call tacky account oauth_finish -acc $TEST \
            -code $code -state [dict get $begun state]]
        wait_expected $seen $TIMEOUT
        return [dict create jid $jid begun $begun]
    }

    # This device's entry in `clients list`: the server keys a SASL2 client
    # by its user-agent id.
    proc ownClient {acc} {
        set ua [field $acc user_agent_id]
        foreach c [wait_call tacky clients list -acc $acc] {
            if {[dict get $c id] eq "client/$ua" || [dict get $c id] eq $ua} {
                return $c
            }
        }
        error "no client for user-agent id $ua in the list"
    }

    # The grant entries of `clients list` (see the header): every earlier
    # sign-in of the suite left one, so a test counts on at least one.
    proc grants {acc} {
        lmap c [wait_call tacky clients list -acc $acc] {
            if {![string match grant/* [dict get $c id]]} continue
            set c
        }
    }

    test oauth-int-begin-answers-an-authorization-url \
        {oauth_begin learns the authorization server from the XMPP server and answers its /authorize URL with a code request, PKCE S256, the out-of-band redirect, the state, and the scope xmpp with offline_access, which the metadata lists and without which Prosody issues no refresh token} \
        -constraints {withServer notEjabberd notMongoose notOpenfire} \
        -setup { server_tacky } \
        -cleanup { ::test::oauth_int::cleanup } \
        -body {
            variable TEST
            set begun [call tacky account oauth_begin -acc $TEST]
            set url [dict get $begun url]
            set q [dict create]
            foreach pair [split [lindex [split $url ?] 1] &] {
                lassign [split $pair =] k v
                dict set q $k [::tacky::UriDecode $v]
            }
            list [string match http://127.0.0.1:$::test::server::HTTP_PORT/oauth2/authorize?* $url] \
                [dict get $q response_type] [dict get $q code_challenge_method] \
                [dict get $q redirect_uri] \
                [expr {[dict get $q state] eq [dict get $begun state]}] \
                [expr {[dict get $q client_id] ne ""}] \
                [expr {[dict get $q code_challenge] ne ""}] \
                [lsort [split [dict get $q scope]]]
        } -result {1 code S256 urn:ietf:wg:oauth:2.0:oob 1 1 1 {offline_access xmpp}}

    test oauth-int-finish-signs-in-and-stores-the-tokens \
        {the code from the authorization page, brought to oauth_finish, makes the account with no password, holds the access and refresh tokens, the token endpoint and the client id and secret registration issued, and signs in} \
        -constraints {withServer notEjabberd notMongoose notOpenfire} \
        -cleanup { ::test::oauth_int::cleanup } \
        -body {
            variable TEST
            set r [signIn]
            list [dict get $r jid] [field $TEST password] \
                [expr {[field $TEST oauth_token] ne ""}] \
                [expr {[field $TEST oauth_refresh_token] ne ""}] \
                [field $TEST oauth_token_endpoint] \
                [expr {[field $TEST oauth_client_id] ne ""}] \
                [expr {[field $TEST oauth_client_secret] ne ""}]
        } -result [list test@example.local {} 1 1 http://127.0.0.1:$::test::server::HTTP_PORT/oauth2/token 1 1]

    test oauth-int-oauth-sign-in-is-issued-a-fast-token \
        {the OAUTHBEARER sign-in asks for a FAST token inline, and the row holds it} \
        -constraints {withServer notEjabberd notMongoose notOpenfire} \
        -cleanup { ::test::oauth_int::cleanup } \
        -body {
            variable TEST
            signIn
            set token [waitField $TEST fast_token]
            list [expr {$token ne ""}] [string match HT-SHA-256-* [field $TEST fast_token_mechanism]]
        } -result {1 1}

    test oauth-int-wrong-state-is-refused \
        {oauth_finish with a state that is not oauth_begin's is refused and makes no account} \
        -constraints {withServer notEjabberd notMongoose notOpenfire} \
        -setup { server_tacky } \
        -cleanup { ::test::oauth_int::cleanup } \
        -body {
            variable TEST
            set begun [call tacky account oauth_begin -acc $TEST]
            set err [wait_call_error tacky account oauth_finish -acc $TEST \
                -code bogus -state "not-[dict get $begun state]"]
            list $err [wait_call tacky account exists -acc $TEST]
        } -result {{The state does not match the OAuth sign-in under way} 0}

    test oauth-int-pending-survives-a-restart \
        {a sign-in begun by one backend is finished by a new one with the oauth_pending the first answered (a page that went to the authorization server in its own window and was loaded again), the code traded with the first one's verifier, the account made and signed in} \
        -constraints {withServer notEjabberd notMongoose notOpenfire} \
        -setup { server_tacky } \
        -cleanup { ::test::oauth_int::cleanup } \
        -body {
            variable TEST
            variable TIMEOUT
            set begun [call tacky account oauth_begin -acc $TEST]
            set code [authorize [dict get $begun url] test testpass]
            # The page is loaded again: a backend that never began.
            catch {tacky destroy}
            server_tacky
            set none [wait_call_error tacky account oauth_finish -acc $TEST \
                -code $code -state [dict get $begun state]]
            set seen [expect_events [list [list conn <State> -acc $TEST -state connected]]]
            set jid [call tacky account oauth_finish -acc $TEST -code $code \
                -state [dict get $begun state] -oauth_pending [dict get $begun oauth_pending]]
            wait_expected $seen $TIMEOUT
            list $none $jid [field $TEST password] [expr {[field $TEST oauth_token] ne ""}] \
                [expr {[field $TEST oauth_client_secret] ne ""}]
        } -result [list "No OAuth sign-in is under way for test@example.local: oauth_begin first" test@example.local {} 1 1]

    test oauth-int-clients-list-shows-the-session-and-the-grant \
        {clients list shows this device's session under its user-agent id, connected, with its software and no password, and the OAuth grant as an entry of its own with the registered client's uri (see the header for why the two are apart)} \
        -constraints {withServer notEjabberd notMongoose notOpenfire} \
        -cleanup { ::test::oauth_int::cleanup } \
        -body {
            variable TEST
            signIn
            waitField $TEST fast_token
            set c [ownClient $TEST]
            set g [lindex [grants $TEST] 0]
            list [dict get $c connected] [expr {[dict get $c software] ne ""}] \
                [expr {"password" in [dict get $c auth]}] \
                [expr {[llength [grants $TEST]] >= 1}] \
                [dict get $g type] [dict get $g auth] [dict get $g uri]
        } -result {1 1 0 1 access grant https://dev.another.im/another-im/libtacky}

    test oauth-int-next-sign-in-is-by-fast \
        {signed in again, the device presents its FAST token: clients list shows fast and no password on its session, and the grant still listed} \
        -constraints {withServer notEjabberd notMongoose notOpenfire} \
        -cleanup { ::test::oauth_int::cleanup } \
        -body {
            variable TEST
            variable TIMEOUT
            signIn
            waitField $TEST fast_token
            tacky account disable -acc $TEST
            tacky account enable -acc $TEST
            wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
            set auth [dict get [ownClient $TEST] auth]
            list [expr {"fast" in $auth}] [expr {"password" in $auth}] \
                [expr {[llength [grants $TEST]] >= 1}]
        } -result {1 0 1}

    test oauth-int-token-the-host-got-signs-in \
        {an access token the host got itself, given to add -oauth_token on another device with no password, signs in by OAUTHBEARER} \
        -constraints {withServer notEjabberd notMongoose notOpenfire} \
        -cleanup { ::test::oauth_int::cleanup } \
        -body {
            variable TEST
            variable TIMEOUT
            signIn
            set token [field $TEST oauth_token]
            cleanup
            server_tacky
            tacky account add -acc $TEST -oauth_token $token
            tacky account enable -acc $TEST
            wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
            list [field $TEST password] [expr {[waitField $TEST fast_token] ne ""}]
        } -result {{} 1}

    test oauth-int-ejabberd-x-oauth2-token-signs-in \
        {on ejabberd, a token ejabberdctl issued, given to add -oauth_token with no password, signs in by X-OAUTH2 and is issued a FAST token} \
        -constraints {withServer notProsody notMongoose notOpenfire} \
        -setup { server_tacky } \
        -cleanup { ::test::oauth_int::cleanup } \
        -body {
            variable TEST
            variable TIMEOUT
            if {![info exists ::env(XMPP_OAUTH_TOKEN)] || $::env(XMPP_OAUTH_TOKEN) eq ""} {
                error "XMPP_OAUTH_TOKEN is not set: with_ejabberd.sh mints it, in_image.sh passes it"
            }
            tacky account add -acc $TEST -oauth_token $::env(XMPP_OAUTH_TOKEN)
            tacky account enable -acc $TEST
            wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
            set token [waitField $TEST fast_token]
            list [field $TEST password] [expr {$token ne ""}] \
                [string match HT-SHA-256-* [field $TEST fast_token_mechanism]]
        } -result {{} 1 1}

    # ---- ejabberd's page ------------------------------------------------

    # Every input of a form page, name -> value, whichever quotes the page
    # writes (ejabberd's XHTML uses single ones).
    proc formInputs {html} {
        set out [dict create]
        foreach tag [regexp -all -inline {<input[^>]*>} $html] {
            if {![regexp {name=(["'])([^"']*)\1} $tag -> - name]} continue
            set v ""
            regexp {value=(["'])([^"']*)\1} $tag -> - v
            dict set out $name [string map {&amp; & &quot; \" &#39; ' &lt; < &gt; >} $v]
        }
        return $out
    }

    # The browser's part on ejabberd's page: GET the URL oauth_begin
    # answered, post its form back with the password, and answer the URL
    # the 302 sends the browser to (not followed).
    proc ejabberdAuthorize {url pass} {
        set page [fetch $url]
        set form [formInputs $page]
        if {![dict exists $form password]} {
            error "the authorization page asks for no password: [string range $page 0 400]"
        }
        dict set form password $pass
        dict set form ttl 3600
        set action [lindex [split $url ?] 0]
        set tok [::http::geturl $action -timeout 10000 -query [::http::formatQuery {*}$form]]
        try {
            set code [::http::ncode $tok]
            set location ""
            foreach {k v} [::http::meta $tok] {
                if {[string tolower $k] eq "location"} { set location $v }
            }
        } finally {
            ::http::cleanup $tok
        }
        if {$code != 302 || $location eq ""} {
            error "the page answered HTTP $code, not a redirect"
        }
        return $location
    }

    proc ejabberdBegin {} {
        variable TEST
        call tacky account oauth_begin -acc $TEST -client_id anotherim \
            -redirect_uri http://127.0.0.1:9/callback \
            -authorization_endpoint http://127.0.0.1:$::test::server::HTTP_PORT/oauth/authorization_token
    }

    test oauth-int-ejabberd-page-signs-in-by-x-oauth2 \
        {on ejabberd, oauth_begin answers its own page (the implicit grant, scope sasl_auth, the JID fixed), the token its redirect carries, brought to oauth_finish -url, makes the account with no password and signs in by X-OAUTH2, a FAST token following} \
        -constraints {withServer notProsody notMongoose notOpenfire} \
        -setup { server_tacky } \
        -cleanup { ::test::oauth_int::cleanup } \
        -body {
            variable TEST
            variable TIMEOUT
            set begun [ejabberdBegin]
            set q [dict create]
            foreach pair [split [lindex [split [dict get $begun url] ?] 1] &] {
                lassign [split $pair =] k v
                dict set q $k [::tacky::UriDecode $v]
            }
            set page [fetch [dict get $begun url]]
            set back [ejabberdAuthorize [dict get $begun url] testpass]
            set seen [expect_events [list [list conn <State> -acc $TEST -state connected]]]
            set jid [call tacky account oauth_finish -acc $TEST -url $back]
            wait_expected $seen $TIMEOUT
            set token [waitField $TEST fast_token]
            list [dict get $begun flow] [dict get $q response_type] [dict get $q scope] [dict get $q jid] \
                [string match "*$TEST*" $page] [string match "http://127.0.0.1:9/callback?access_token=*" $back] \
                $jid [field $TEST password] [expr {[field $TEST oauth_token] ne ""}] \
                [expr {$token ne ""}] [string match HT-SHA-256-* [field $TEST fast_token_mechanism]]
        } -result {implicit token sasl_auth test@example.local 1 1 test@example.local {} 1 1 1}

    test oauth-int-ejabberd-next-sign-in-is-by-fast \
        {signed in by ejabberd's page once, the device signs in again with its FAST token} \
        -constraints {withServer notProsody notMongoose notOpenfire} \
        -setup { server_tacky } \
        -cleanup { ::test::oauth_int::cleanup } \
        -body {
            variable TEST
            variable TIMEOUT
            set begun [ejabberdBegin]
            set back [ejabberdAuthorize [dict get $begun url] testpass]
            set seen [expect_events [list [list conn <State> -acc $TEST -state connected]]]
            call tacky account oauth_finish -acc $TEST -url $back
            wait_expected $seen $TIMEOUT
            set token [waitField $TEST fast_token]
            tacky account set -acc $TEST -oauth_token ""
            tacky account disable -acc $TEST
            tacky account enable -acc $TEST
            wait_events [list [list conn <State> -acc $TEST -state connected]] $TIMEOUT
            list [field $TEST oauth_token] [expr {[field $TEST fast_token] ne ""}]
        } -result {{} 1}

    test oauth-int-ejabberd-wrong-password-is-the-servers-error \
        {a wrong password on ejabberd's page redirects with error=badpass, which oauth_finish -url reports, making no account} \
        -constraints {withServer notProsody notMongoose notOpenfire} \
        -setup { server_tacky } \
        -cleanup { ::test::oauth_int::cleanup } \
        -body {
            variable TEST
            set begun [ejabberdBegin]
            set back [ejabberdAuthorize [dict get $begun url] wrong-password]
            list [string match "*error=badpass*" $back] \
                [wait_call_error tacky account oauth_finish -acc $TEST -url $back] \
                [wait_call tacky account exists -acc $TEST]
        } -result {1 {The authorization server refused the sign-in: badpass} 0}
}
