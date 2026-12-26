# OAuth sign-in (XEP-0493; account.tcl's OAuth): the token columns and the
# `add -oauth_token` form, the connection configured from them, a refused
# token renewed with the refresh token, `link_device` from a token-only
# account, and `oauth_begin` / `oauth_finish` end to end -- the discovery
# dial over the recording stand-in for the session, the authorization
# server's RFC 8414 metadata, RFC 7591 registration and token endpoint
# served by an in-process HTTP server on 127.0.0.1. OAUTHBEARER itself is
# the session's and is tested in test_session_sasl.tcl.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mocksession
package require sha256

# --- the authorization server -------------------------------------------------
#
# ::_routes maps a path to {status body}; every request is recorded in
# ::_seen as {method path body}.

proc srv_start {} {
    set ::_seen {}
    set ::_conns {}
    set srv [socket -server srv_accept -myaddr 127.0.0.1 0]
    set ::_port [lindex [fconfigure $srv -sockname] 2]
    set base http://127.0.0.1:$::_port
    set ::_routes [dict create \
        /meta [list "200 OK" [subst {{"issuer":"$base","authorization_endpoint":"$base/authorize?x=1","token_endpoint":"$base/token","registration_endpoint":"$base/register","code_challenge_methods_supported":\["S256"\]}}]] \
        /register {"201 Created" {{"client_id":"cid-1","client_secret":"cs-1","client_id_issued_at":1}}} \
        /token {"200 OK" {{"access_token":"AT1","refresh_token":"RT1","token_type":"bearer","expires_in":3600}}}]
    return $srv
}
proc srv_stop {srv} {
    foreach c $::_conns { catch {close $c} }
    catch {close $srv}
}
proc srv_accept {ch addr port} {
    lappend ::_conns $ch
    set ::_buf($ch) ""
    fconfigure $ch -translation binary -blocking 0
    fileevent $ch readable [list srv_read $ch]
}
proc srv_read {ch} {
    append ::_buf($ch) [read $ch]
    if {[eof $ch]} { catch {close $ch}; return }
    set d $::_buf($ch)
    set i [string first "\r\n\r\n" $d]
    if {$i < 0} return
    set head [string range $d 0 $i-1]
    set body [string range $d $i+4 end]
    regexp {^(\S+) (\S+)} $head -> method path
    set clen 0
    regexp -nocase {Content-Length: (\d+)} $head -> clen
    if {[string length $body] < $clen} return
    fileevent $ch readable {}
    set body [string range $body 0 $clen-1]
    set path [lindex [split $path ?] 0]
    lappend ::_seen [list $method $path $body]
    if {[dict exists $::_routes $path]} {
        lassign [dict get $::_routes $path] status reply
    } else {
        lassign {"404 Not Found" {}} status reply
    }
    puts -nonewline $ch "HTTP/1.1 $status\r\nContent-Type: application/json\r\nContent-Length: [string length $reply]\r\nConnection: close\r\n\r\n$reply"
    flush $ch
    catch {close $ch}
}

# The requests made to a path, as {method body}.
proc seen {path} {
    set out {}
    foreach s $::_seen {
        if {[lindex $s 1] eq $path} { lappend out [list [lindex $s 0] [lindex $s 2]] }
    }
    return $out
}

# A query string or form body as a dict, its values decoded.
proc qparse {q} {
    set out {}
    foreach pair [split $q &] {
        lassign [split $pair =] k v
        dict set out $k [encoding convertfrom utf-8 [binary format a* \
            [subst -nocommands -novariables [regsub -all {%([0-9A-Fa-f]{2})} $v {\\x\1}]]]]
    }
    return $out
}

proc s256 {verifier} {
    string map {+ - / _ = ""} [binary encode base64 [::sha2::sha256 -bin $verifier]]
}

proc until {script {ms 5000}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $deadline} { return 0 }
        after 20 {set ::_tick 1}
        vwait ::_tick
    }
    return 1
}

# Start oauth_begin for $jid, recording its answer in ::_begin or its
# failure in ::_begin_error; returns the discovery session's handle.
proc begin {jid args} {
    set ::_begin ""
    set ::_begin_error ""
    tacky account oauth_begin -acc $jid {*}$args \
        -command {apply {{r} {set ::_begin $r}}} \
        -onerror {apply {{m} {set ::_begin_error $m}}}
    return [mocksession::last]
}

# The discovery dial learns the metadata URL, and oauth_begin answers.
proc discover {h {scope ""} {path /meta}} {
    mocksession::event $h [list type oauth_discovery url http://127.0.0.1:$::_port$path scope $scope]
    mocksession::event $h {type auth_error reason {authentication failed: OAuth discovery complete: the server answered not-authorized} condition not-authorized}
    until {$::_begin ne "" || $::_begin_error ne ""}
}

set flow {
    -modes direct
    -setup {
        mocksession::install
        set ::srv [srv_start]
    }
    -cleanup {
        srv_stop $::srv
        mocksession::uninstall
    }
}

# --- the columns and the add form ---------------------------------------------

tacky_test oauth-add-token-form {add -oauth_token stores the token, refresh token, endpoint and client id, and no password} \
    -modes direct \
    -body {
        tacky account add -acc o@example.com -oauth_token AT -oauth_refresh_token RT \
            -oauth_token_endpoint https://auth.example/token -oauth_client_id cid
        set d [wait_call tacky account get -acc o@example.com]
        list [dict get $d oauth_token] [dict get $d oauth_refresh_token] \
            [dict get $d oauth_token_endpoint] [dict get $d oauth_client_id] [dict get $d password]
    } -result {AT RT https://auth.example/token cid {}}

tacky_test oauth-columns-default-empty {a password account has no OAuth token, refresh token, endpoint or client id} \
    -modes direct \
    -body {
        tacky account add -acc user@example.com -password secret
        set d [wait_call tacky account get -acc user@example.com]
        list [dict get $d oauth_token] [dict get $d oauth_refresh_token] \
            [dict get $d oauth_token_endpoint] [dict get $d oauth_client_id]
    } -result {{} {} {} {}}

tacky_test oauth-enable-hands-the-token-to-the-connection {enable configures the client with the row's OAuth token} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc o@example.com -oauth_token AT
        tacky account enable -acc o@example.com
        set c [tacky client o@example.com]
        list [$c cget -oauth-token] [$c cget -password]
    } -result {AT {}}

# --- a refused token ---------------------------------------------------------------

tacky_test oauth-refused-token-is-renewed-once {a refused token is renewed at the token endpoint with the refresh token, stored and dialled with; refused again, it is forgotten} \
    -modes direct -mock conn \
    -setup { set ::srv [srv_start] } -cleanup { srv_stop $::srv } \
    -body {
        dict set ::_routes /token {"200 OK" {{"access_token":"AT2","refresh_token":"RT2"}}}
        tacky account add -acc o@example.com -oauth_token AT -oauth_refresh_token RT \
            -oauth_token_endpoint http://127.0.0.1:$::_port/token -oauth_client_id cid \
            -oauth_client_secret cs
        tacky account enable -acc o@example.com
        set c [tacky client o@example.com]
        $c.conn fire_oauth_token_rejected
        until {[wait_call tacky account get -acc o@example.com -field oauth_token] eq "AT2"}
        set d [wait_call tacky account get -acc o@example.com]
        set renewed [list [dict get $d oauth_token] [dict get $d oauth_refresh_token] [$c cget -oauth-token]]
        set form [qparse [lindex [seen /token] 0 1]]
        $c.conn fire_oauth_token_rejected
        list {*}$renewed [dict get $form grant_type] [dict get $form refresh_token] \
            [dict get $form client_id] [dict get $form client_secret] [lindex [seen /token] 0 0] \
            [wait_call tacky account get -acc o@example.com -field oauth_token] [llength [seen /token]]
    } -result {AT2 RT2 AT2 refresh_token RT cid cs POST {} 1}

tacky_test oauth-a-renewed-token-is-renewed-again-after-a-sign-in {once the account has come up, a later refusal of the renewed token is renewed in its turn; a sign-in left up by the password is not torn down for it} \
    -modes direct -mock conn \
    -setup { set ::srv [srv_start] } -cleanup { srv_stop $::srv } \
    -body {
        dict set ::_routes /token {"200 OK" {{"access_token":"AT2","refresh_token":"RT2"}}}
        tacky account add -acc o@example.com -password secret -oauth_token AT -oauth_refresh_token RT \
            -oauth_token_endpoint http://127.0.0.1:$::_port/token -oauth_client_id cid
        tacky account enable -acc o@example.com
        set c [tacky client o@example.com]
        $c.conn fire_oauth_token_rejected
        until {[wait_call tacky account get -acc o@example.com -field oauth_token] eq "AT2"}
        $c.conn configure -bound-jid o@example.com/r
        $c.conn fire_ready 0
        set ::_connects 0
        trace add execution $c.conn enter {apply {{cmd op} {
            if {[lindex $cmd 1] eq "connect"} { incr ::_connects }
        }}}
        dict set ::_routes /token {"200 OK" {{"access_token":"AT3"}}}
        $c.conn fire_oauth_token_rejected
        until {[wait_call tacky account get -acc o@example.com -field oauth_token] eq "AT3"}
        set form [qparse [lindex [seen /token] 1 1]]
        list [wait_call tacky account get -acc o@example.com -field oauth_token] \
            [dict get $form refresh_token] [dict exists $form client_secret] \
            [llength [seen /token]] $::_connects [$c cget -oauth-token]
    } -result {AT3 RT2 0 2 0 AT3}

tacky_test oauth-refused-token-without-refresh-is-forgotten {a refused token with no refresh token is forgotten and the account kept} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc o@example.com -oauth_token AT
        tacky account enable -acc o@example.com
        [tacky client o@example.com].conn fire_oauth_token_rejected
        list [wait_call tacky account get -acc o@example.com -field oauth_token] \
            [wait_call tacky account exists -acc o@example.com]
    } -result {{} 1}

tacky_test oauth-a-failed-renewal-forgets-the-token {a token endpoint that refuses the refresh leaves the account without its access token} \
    -modes direct -mock conn \
    -setup { set ::srv [srv_start] } -cleanup { srv_stop $::srv } \
    -body {
        dict set ::_routes /token {"400 Bad Request" {{"error":"invalid_grant"}}}
        tacky account add -acc o@example.com -oauth_token AT -oauth_refresh_token RT \
            -oauth_token_endpoint http://127.0.0.1:$::_port/token -oauth_client_id cid
        tacky account enable -acc o@example.com
        [tacky client o@example.com].conn fire_oauth_token_rejected
        until {[wait_call tacky account get -acc o@example.com -field oauth_token] eq ""}
        list [wait_call tacky account get -acc o@example.com -field oauth_token] [llength [seen /token]]
    } -result {{} 1}

# --- link_device from a token-only account -----------------------------------------

tacky_test oauth-link-device-dials-with-the-token {an account with an OAuth token and no password links a device, its link session signing in with the token} \
    -modes direct \
    -setup { mocksession::install } -cleanup { mocksession::uninstall } \
    -body {
        tacky account add -acc o@example.com -oauth_token AT
        tacky account link_device -acc o@example.com \
            -command {apply {{r} {}}} -onerror {apply {{m} {set ::_link_error $m}}}
        array set cfg [mocksession::config [mocksession::last]]
        list $cfg(-oauth-token) $cfg(-password) $cfg(-fast-request-mechanism)
    } -result {AT {} HT-SHA-256-NONE}

# --- oauth_begin --------------------------------------------------------------------

tacky_test oauth-begin-discovers-registers-and-answers-the-url {oauth_begin dials only to discover, reads the metadata, registers a native client with a secret (client_secret_post) and answers the authorization URL with a PKCE S256 challenge and the state} \
    {*}$flow \
    -body {
        set h [begin o@example.com]
        array set cfg [mocksession::config $h]
        discover $h
        set q [qparse [lindex [split [dict get $::_begin url] ?] 1]]
        set reg [::tacky::core::json::parse [lindex [seen /register] 0 1]]
        list $cfg(-domain) $cfg(-username) $cfg(-password) $cfg(-oauth-discover) \
            [expr {"close" in [mocksession::lastcalls]}] \
            [string match "http://127.0.0.1:*/authorize?x=1&*" [dict get $::_begin url]] \
            [dict get $q response_type] [dict get $q client_id] [dict get $q redirect_uri] \
            [dict get $q scope] [expr {[dict get $q state] eq [dict get $::_begin state]}] \
            [dict get $q code_challenge_method] [regexp {^[A-Za-z0-9_-]{43}$} [dict get $q code_challenge]] \
            [regexp {^[A-Za-z0-9_-]{22}$} [dict get $::_begin state]] \
            [dict get $reg client_name] [dict get $reg client_uri] [dict get $reg redirect_uris] \
            [dict get $reg grant_types] [dict get $reg response_types] \
            [dict get $reg token_endpoint_auth_method] [dict get $reg application_type] $::_begin_error
    } -result {example.com o {} 1 1 1 code cid-1 urn:ietf:wg:oauth:2.0:oob xmpp 1 S256 1 1 libtacky https://dev.another.im/another-im/libtacky urn:ietf:wg:oauth:2.0:oob {authorization_code refresh_token} code client_secret_post native {}}

# A host's own name and home page (backend's -client-name and -client-uri) are
# what the consent page shows; libtacky's own when it names neither (above).
tacky_test oauth-begin-registers-the-hosts-name-and-page {the client is registered under backend's -client-name and -client-uri} \
    {*}$flow -backend-args {-client-name {Example (Qt)} -client-uri https://example.org/app} \
    -body {
        set h [begin o@example.com]
        discover $h
        set reg [::tacky::core::json::parse [lindex [seen /register] 0 1]]
        list [dict get $reg client_name] [dict get $reg client_uri]
    } -result {{Example (Qt)} https://example.org/app}

# A browser tab's page comes back to its own origin over https: a web
# client on that host, which is what mod_http_oauth2 takes for it.
tacky_test oauth-begin-registers-a-web-client-for-an-https-redirect {an https redirect registers application_type web with the host's client_uri; a loopback one stays native} \
    {*}$flow \
    -body {
        discover [begin o@example.com -redirect_uri https://web.example/oauth/callback \
            -client_uri https://web.example]
        set q [qparse [lindex [split [dict get $::_begin url] ?] 1]]
        discover [begin o@example.com -redirect_uri http://127.0.0.1:9/cb]
        set reg1 [::tacky::core::json::parse [lindex [seen /register] 0 1]]
        set reg2 [::tacky::core::json::parse [lindex [seen /register] 1 1]]
        list [dict get $reg1 application_type] [dict get $reg1 client_uri] [dict get $reg1 redirect_uris] \
            [dict get $q redirect_uri] [dict get $reg2 application_type] $::_begin_error
    } -result {web https://web.example https://web.example/oauth/callback https://web.example/oauth/callback native {}}

tacky_test oauth-begin-takes-the-servers-scope-and-registers-once {the scope the server suggested is asked for, the client is registered once for the same redirect, and each sign-in gets its own state and challenge} \
    {*}$flow \
    -body {
        discover [begin o@example.com]
        set first $::_begin
        discover [begin o@example.com -redirect_uri http://127.0.0.1:9/cb] "xmpp:all"
        set second $::_begin
        discover [begin o@example.com -redirect_uri http://127.0.0.1:9/cb]
        set q1 [qparse [lindex [split [dict get $first url] ?] 1]]
        set q2 [qparse [lindex [split [dict get $second url] ?] 1]]
        list [dict get $q2 scope] [dict get $q2 redirect_uri] [llength [seen /register]] \
            [expr {[dict get $q1 state] ne [dict get $q2 state]}] \
            [expr {[dict get $q1 code_challenge] ne [dict get $q2 code_challenge]}]
    } -result {xmpp:all http://127.0.0.1:9/cb 2 1 1}

tacky_test oauth-begin-asks-offline-access-when-the-server-lists-it {offline_access is asked for beside the scope when scopes_supported names it, and not when the list leaves it out or is absent} \
    {*}$flow \
    -body {
        set base http://127.0.0.1:$::_port
        set out {}
        foreach scopes {{"scopes_supported":["xmpp","openid","offline_access"],} {"scopes_supported":["xmpp"],} {}} {
            dict set ::_routes /meta [list "200 OK" "\{${scopes}\"authorization_endpoint\":\"$base/authorize\",\"token_endpoint\":\"$base/token\",\"registration_endpoint\":\"$base/register\"\}"]
            discover [begin o@example.com]
            lappend out [dict get [qparse [lindex [split [dict get $::_begin url] ?] 1]] scope]
        }
        discover [begin o@example.com] "xmpp offline_access"
        lappend out [dict get [qparse [lindex [split [dict get $::_begin url] ?] 1]] scope]
    } -result {{xmpp offline_access} xmpp xmpp {xmpp offline_access}}

tacky_test oauth-begin-without-oauthbearer-fails {a server that refuses the discovery dial before naming an authorization server fails oauth_begin, saying so} \
    {*}$flow \
    -body {
        set h [begin o@example.com]
        mocksession::event $h {type auth_error reason {no mechanism offered} condition not-authorized}
        list $::_begin_error $::_begin [expr {"close" in [mocksession::calls $h]}]
    } -result {{the server offers no OAuth sign-in (XEP-0493 OAUTHBEARER, or ejabberd's X-OAUTH2): no mechanism offered} {} 1}

tacky_test oauth-begin-refuses-a-server-that-signs-the-empty-token-in {a server that accepts the discovery dial's empty token as a credential fails oauth_begin and the dial is closed, not kept as a session} \
    {*}$flow \
    -body {
        set h [begin o@example.com]
        mocksession::event $h {type ready resumed 0 jid o@example.com/r features {}}
        list $::_begin_error $::_begin [expr {"close" in [mocksession::calls $h]}]
    } -result {{the server signed the discovery dial in with an empty token; refusing to go on} {} 1}

tacky_test oauth-begin-reports-unreadable-metadata-and-refused-registration {metadata that is not there, that lacks the token endpoint, and a registration the server refuses each fail oauth_begin by name} \
    {*}$flow \
    -body {
        set out {}
        dict set ::_routes /meta {"404 Not Found" {}}
        discover [begin o@example.com]
        lappend out $::_begin_error
        dict set ::_routes /meta {"200 OK" {{"authorization_endpoint":"https://a.example/authz"}}}
        discover [begin o@example.com]
        lappend out $::_begin_error
        dict set ::_routes /meta [list "200 OK" "{\"authorization_endpoint\":\"https://a.example/authz\",\"token_endpoint\":\"https://a.example/token\",\"registration_endpoint\":\"http://127.0.0.1:$::_port/register\"}"]
        dict set ::_routes /register {"400 Bad Request" {{"error":"invalid_redirect_uri","error_description":"native clients need a loopback redirect"}}}
        discover [begin o@example.com]
        lappend out $::_begin_error
        dict set ::_routes /meta {"200 OK" {{"authorization_endpoint":"https://a.example/authz","token_endpoint":"https://a.example/token","code_challenge_methods_supported":["plain"]}}}
        discover [begin o@example.com]
        lappend out $::_begin_error
        dict set ::_routes /meta {"200 OK" {{"authorization_endpoint":"http://a.example/authz","token_endpoint":"https://a.example/token"}}}
        discover [begin o@example.com]
        lappend out $::_begin_error
        # A list of methods that is not a Tcl list: "S256 " and an open brace.
        dict set ::_routes /meta [list "200 OK" "\{\"authorization_endpoint\":\"https://a.example/authz\",\"token_endpoint\":\"https://a.example/token\",\"code_challenge_methods_supported\":\"S256 [format %c 123]\"\}"]
        discover [begin o@example.com]
        lappend out $::_begin_error
    } -result {{the authorization server's metadata was refused: HTTP 404} {the authorization server's metadata names no token_endpoint} {client registration was refused: invalid_redirect_uri: native clients need a loopback redirect} {the authorization server does not take PKCE S256 (RFC 7636)} {the authorization server's authorization_endpoint is refused: plain http only to this machine: http://a.example/authz} {unmatched open brace in list}}

tacky_test oauth-begin-refuses-a-plain-token-or-registration-endpoint {a token or registration endpoint the HTTP would refuse fails oauth_begin when the metadata arrives, before the user signs in for nothing} \
    {*}$flow \
    -body {
        set out {}
        dict set ::_routes /meta {"200 OK" {{"authorization_endpoint":"https://a.example/authz","token_endpoint":"http://a.example/token"}}}
        discover [begin o@example.com]
        lappend out $::_begin_error $::_begin
        dict set ::_routes /meta {"200 OK" {{"authorization_endpoint":"https://a.example/authz","token_endpoint":"https://a.example/token","registration_endpoint":"http://a.example/register"}}}
        discover [begin o@example.com]
        lappend out $::_begin_error $::_begin
    } -result {{the authorization server's token_endpoint is refused: plain http only to this machine: http://a.example/token} {} {the authorization server's registration_endpoint is refused: plain http only to this machine: http://a.example/register} {}}

tacky_test oauth-begin-holds-well-known-metadata-to-its-issuer {metadata read from a well-known URL must name the issuer the URL is of (RFC 8414 §3.3), a trailing slash aside; one naming another or none fails oauth_begin, and a URL of no well-known shape is not held to one} \
    {*}$flow \
    -body {
        set base http://127.0.0.1:$::_port
        set wk /.well-known/oauth-authorization-server/tenant
        set out {}
        foreach issuer [list "\"issuer\":\"$base/tenant/\"," "\"issuer\":\"$base/other\"," ""] {
            set meta "\{${issuer}\"authorization_endpoint\":\"$base/authorize\",\"token_endpoint\":\"$base/token\",\"registration_endpoint\":\"$base/register\"\}"
            dict set ::_routes $wk [list "200 OK" $meta]
            dict set ::_routes /meta [list "200 OK" $meta]
            discover [begin o@example.com] "" $wk
            lappend out [expr {$::_begin ne ""}] [string map [list $::_port PORT] $::_begin_error]
        }
        discover [begin o@example.com]
        lappend out [expr {$::_begin ne ""}] $::_begin_error
    } -result [list 1 {} 0 "the authorization server's metadata names another issuer: http://127.0.0.1:PORT/other, not http://127.0.0.1:PORT/tenant" 0 {the authorization server's metadata names no issuer} 1 {}]

# --- oauth_finish -------------------------------------------------------------------

tacky_test oauth-finish-trades-the-code-and-signs-in {oauth_finish posts the code with the verifier whose S256 is the challenge sent, stores the tokens on a new account with no password, enables it and answers the JID} \
    {*}$flow \
    -body {
        discover [begin o@example.com]
        set q [qparse [lindex [split [dict get $::_begin url] ?] 1]]
        set jid [wait_call tacky account oauth_finish -acc o@example.com -code CODE1 \
            -state [dict get $::_begin state]]
        set form [qparse [lindex [seen /token] 0 1]]
        set d [wait_call tacky account get -acc o@example.com]
        array set cfg [mocksession::config [mocksession::last]]
        list $jid [dict get $form grant_type] [dict get $form code] [dict get $form redirect_uri] \
            [dict get $form client_id] [dict get $form client_secret] \
            [wait_call tacky account get -acc o@example.com -field oauth_client_secret] \
            [expr {[s256 [dict get $form code_verifier]] eq [dict get $q code_challenge]}] \
            [string length [dict get $form code_verifier]] \
            [dict get $d oauth_token] [dict get $d oauth_refresh_token] \
            [string match "http://127.0.0.1:*/token" [dict get $d oauth_token_endpoint]] \
            [dict get $d oauth_client_id] [dict get $d password] [dict get $d enabled] \
            $cfg(-oauth-token) [dict exists [array get cfg] -oauth-discover]
    } -result {o@example.com authorization_code CODE1 urn:ietf:wg:oauth:2.0:oob cid-1 cs-1 cs-1 1 43 AT1 RT1 1 cid-1 {} 1 AT1 0}

tacky_test oauth-finish-keeps-a-disabled-account-disabled {the tokens of an account that exists and is disabled are stored without signing it in; its password stays} \
    {*}$flow \
    -body {
        tacky account add -acc o@example.com -password secret
        discover [begin o@example.com]
        wait_call tacky account oauth_finish -acc o@example.com -code C -state [dict get $::_begin state]
        set d [wait_call tacky account get -acc o@example.com]
        list [dict get $d oauth_token] [dict get $d password] [dict get $d enabled]
    } -result {AT1 secret 0}

tacky_test oauth-finish-refuses-a-wrong-state {a state that is not the one oauth_begin answered is refused before any code goes out, as is a finish with no begin} \
    {*}$flow \
    -body {
        set none [wait_call_error tacky account oauth_finish -acc o@example.com -code C -state S]
        discover [begin o@example.com]
        set wrong [wait_call_error tacky account oauth_finish -acc o@example.com -code C -state forged]
        list $none $wrong [llength [seen /token]] [wait_call tacky account exists -acc o@example.com]
    } -result {{No OAuth sign-in is under way for o@example.com: oauth_begin first} {The state does not match the OAuth sign-in under way} 0 0}

tacky_test oauth-finish-needs-the-code-and-the-state {a finish without its code or its state is refused by name, and the sign-in under way is kept for the right one} \
    {*}$flow \
    -body {
        discover [begin o@example.com]
        set state [dict get $::_begin state]
        set nocode [wait_call_error tacky account oauth_finish -acc o@example.com -code "" -state $state]
        set nostate [wait_call_error tacky account oauth_finish -acc o@example.com -code C -state ""]
        list $nocode $nostate \
            [wait_call tacky account oauth_finish -acc o@example.com -code C -state $state]
    } -result {{oauth_finish needs the code the redirect carried} {oauth_finish needs the state the redirect carried} o@example.com}

tacky_test oauth-finish-reports-a-refused-code {a code the token endpoint refuses fails oauth_finish with the server's error, and no account is made} \
    {*}$flow \
    -body {
        dict set ::_routes /token {"400 Bad Request" {{"error":"invalid_grant","error_description":"code expired"}}}
        discover [begin o@example.com]
        list [wait_call_error tacky account oauth_finish -acc o@example.com -code C \
                -state [dict get $::_begin state]] \
            [wait_call tacky account exists -acc o@example.com]
    } -result {{the token request was refused: invalid_grant: code expired} 0}

tacky_test oauth-finish-refuses-a-token-that-is-not-bearer {a token the endpoint issues of another type than Bearer (RFC 6749 §7.1) fails oauth_finish and no account is made; BEARER in any case is Bearer} \
    {*}$flow \
    -body {
        dict set ::_routes /token {"200 OK" {{"access_token":"AT1","token_type":"DPoP"}}}
        discover [begin o@example.com]
        set refused [wait_call_error tacky account oauth_finish -acc o@example.com -code C \
            -state [dict get $::_begin state]]
        set made [wait_call tacky account exists -acc o@example.com]
        dict set ::_routes /token {"200 OK" {{"access_token":"AT1","token_type":"BEARER"}}}
        discover [begin o@example.com]
        list $refused $made [wait_call tacky account oauth_finish -acc o@example.com -code C \
            -state [dict get $::_begin state]]
    } -result {{the token endpoint issued a DPoP token, not a bearer one} 0 o@example.com}

tacky_test oauth-destroy-cancels-the-sign-in-timer {a sign-in still under way when the library is torn down leaves no timer to fire into the dead module} \
    {*}$flow \
    -body {
        tacky account add -acc o@example.com -password secret
        begin o@example.com
        set before [llength [lsearch -all -glob [lmap t [tacky::clock after info] {tacky::clock after info $t}] *OAuthFail*]]
        tacky destroy
        # The fixture's undo still says `tacky destroy`: a stand-in that
        # takes that one call and goes.
        proc ::tacky {args} { rename ::tacky {} }
        list $before [llength [lsearch -all -glob [lmap t [tacky::clock after info] {tacky::clock after info $t}] *OAuthFail*]]
    } -result {1 0}

tacky_test oauth-remove-drops-the-sign-in-under-way {an account removed while a sign-in is under way is not made again by a later oauth_finish} \
    {*}$flow \
    -body {
        tacky account add -acc o@example.com -password secret
        discover [begin o@example.com]
        set state [dict get $::_begin state]
        tacky account remove -acc o@example.com
        list [wait_call_error tacky account oauth_finish -acc o@example.com -code C -state $state] \
            [llength [seen /token]] [wait_call tacky account exists -acc o@example.com]
    } -result {{No OAuth sign-in is under way for o@example.com: oauth_begin first} 0 0}

# --- ejabberd: X-OAUTH2, its own page, the implicit grant -------------------------
#
# The discovery dial finds X-OAUTH2 and no OAUTHBEARER (sasl.tcl
# PickFailed: oauth_discovery with no URL); the page is ejabberd's
# /oauth/authorization_token, served here as the form it is.

set ::ejabberd_page {<html><body><form action='authorization_token' method='post'><input type='email' name='username' value='' id='username'/><input type='password' name='password' value='' id='password'/></form></body></html>}

# The dial that finds ejabberd, and oauth_begin's answer.
proc discover_ejabberd {h} {
    mocksession::event $h {type oauth_discovery url "" scope "" mechanism X-OAUTH2}
    mocksession::event $h {type auth_error reason {authentication failed: OAuth discovery complete: the server offers X-OAUTH2 (ejabberd's own OAuth) and no OAUTHBEARER} condition ""}
    until {$::_begin ne "" || $::_begin_error ne ""}
}

proc ejabberd_begin {jid args} {
    dict set ::_routes /oauth/authorization_token [list "200 OK" $::ejabberd_page]
    discover_ejabberd [begin $jid -redirect_uri http://127.0.0.1:9/callback {*}$args]
}

tacky_test oauth-ejabberd-begin-answers-its-page {on a server with X-OAUTH2 and no OAUTHBEARER, oauth_begin finds ejabberd's page at the endpoint given and answers the implicit grant: response_type token, the client id, the redirect, scope sasl_auth, the account's JID and a random state; no metadata, no registration} \
    {*}$flow \
    -body {
        ejabberd_begin o@example.com -client_id anotherim \
            -authorization_endpoint http://127.0.0.1:$::_port/oauth/authorization_token
        set url [dict get $::_begin url]
        set q [qparse [lindex [split $url ?] 1]]
        list [string match "http://127.0.0.1:*/oauth/authorization_token?*" $url] \
            [dict get $::_begin flow] [dict get $::_begin redirect_uri] \
            [dict get $q response_type] [dict get $q client_id] [dict get $q redirect_uri] \
            [dict get $q scope] [dict get $q jid] \
            [expr {[dict get $q state] eq [dict get $::_begin state]}] \
            [regexp {^[A-Za-z0-9_-]{22}$} [dict get $::_begin state]] \
            [lmap r [seen /oauth/authorization_token] {lindex $r 0}] \
            [llength [seen /meta]] [llength [seen /register]] $::_begin_error
    } -result {1 implicit http://127.0.0.1:9/callback token anotherim http://127.0.0.1:9/callback sasl_auth o@example.com 1 1 GET 0 0 {}}

tacky_test oauth-ejabberd-client-id-defaults-to-the-client-name {without -client_id the page is sent the client's name} \
    {*}$flow -backend-args {-client-name AnotherIM} \
    -body {
        ejabberd_begin o@example.com -authorization_endpoint http://127.0.0.1:$::_port/oauth/authorization_token
        dict get [qparse [lindex [split [dict get $::_begin url] ?] 1]] client_id
    } -result AnotherIM

tacky_test oauth-ejabberd-page-from-the-websocket-origin {with no endpoint given, the account's WebSocket origin is tried first for /oauth/authorization_token} \
    {*}$flow \
    -body {
        tacky account add -acc o@example.com -password x -websocket_url ws://127.0.0.1:$::_port/websocket
        ejabberd_begin o@example.com
        list [string match "http://127.0.0.1:$::_port/oauth/authorization_token?*" [dict get $::_begin url]] \
            [dict get $::_begin flow] $::_begin_error
    } -result {1 implicit {}}

tacky_test oauth-ejabberd-page-not-found {a page that is missing, or that asks for no password, fails oauth_begin naming what was tried} \
    {*}$flow \
    -body {
        set out {}
        dict set ::_routes /oauth/authorization_token {"404 Not Found" {}}
        discover_ejabberd [begin o@example.com -authorization_endpoint http://127.0.0.1:$::_port/oauth/authorization_token]
        lappend out [string map [list $::_port PORT] $::_begin_error] $::_begin
        dict set ::_routes /oauth/authorization_token {"200 OK" {<html>hello</html>}}
        discover_ejabberd [begin o@example.com -authorization_endpoint http://127.0.0.1:$::_port/oauth/authorization_token]
        lappend out [string map [list $::_port PORT] $::_begin_error]
    } -result [list {the server signs in by ejabberd's X-OAUTH2, but its authorization page was not found (http://127.0.0.1:PORT/oauth/authorization_token: HTTP 404); give oauth_begin -authorization_endpoint} {} \
        {the server signs in by ejabberd's X-OAUTH2, but its authorization page was not found (http://127.0.0.1:PORT/oauth/authorization_token: HTTP 200, no password form); give oauth_begin -authorization_endpoint}]

tacky_test oauth-ejabberd-refuses-a-plain-endpoint {an authorization_endpoint over plain http to another machine is refused at the call} \
    {*}$flow \
    -body {
        list [catch {tacky account oauth_begin -acc o@example.com -authorization_endpoint http://a.example/oauth/authorization_token} err] $err
    } -result {1 {oauth_begin: the authorization_endpoint is refused: plain http only to this machine: http://a.example/oauth/authorization_token}}

tacky_test oauth-ejabberd-finish-takes-the-redirect-url {oauth_finish -url with the token ejabberd's redirect carries in its query stores it as the account's OAuth token (no refresh token, no endpoint), makes and enables the account and dials with it} \
    {*}$flow \
    -body {
        ejabberd_begin o@example.com -authorization_endpoint http://127.0.0.1:$::_port/oauth/authorization_token
        set back "http://127.0.0.1:9/callback?access_token=TOK1&token_type=bearer&expires_in=3600&scope=sasl_auth&state=[dict get $::_begin state]"
        set jid [wait_call tacky account oauth_finish -acc o@example.com -url $back]
        set d [wait_call tacky account get -acc o@example.com]
        array set cfg [mocksession::config [mocksession::last]]
        list $jid [dict get $d oauth_token] [dict get $d oauth_refresh_token] [dict get $d oauth_token_endpoint] \
            [dict get $d password] [dict get $d enabled] $cfg(-oauth-token) [llength [seen /token]]
    } -result {o@example.com TOK1 {} {} {} 1 TOK1 0}

tacky_test oauth-ejabberd-finish-reads-a-fragment-too {a token in the redirect's fragment (RFC 6749 §4.2.2) is taken as well} \
    {*}$flow \
    -body {
        ejabberd_begin o@example.com -authorization_endpoint http://127.0.0.1:$::_port/oauth/authorization_token
        wait_call tacky account oauth_finish -acc o@example.com \
            -url "im.another.desktop:/oauth#access_token=TOK%2B2&state=[dict get $::_begin state]"
        wait_call tacky account get -acc o@example.com -field oauth_token
    } -result {TOK+2}

tacky_test oauth-ejabberd-finish-refusals {a redirect with the server's error ends the sign-in with its words; a wrong state, a token without sasl_auth or not bearer are refused and make no account} \
    {*}$flow \
    -body {
        set out {}
        ejabberd_begin o@example.com -authorization_endpoint http://127.0.0.1:$::_port/oauth/authorization_token
        set st [dict get $::_begin state]
        lappend out [wait_call_error tacky account oauth_finish -acc o@example.com \
            -url "http://127.0.0.1:9/callback?access_token=T&state=forged"]
        lappend out [wait_call_error tacky account oauth_finish -acc o@example.com \
            -url "http://127.0.0.1:9/callback?access_token=T&scope=ejabberd%3Auser&state=$st"]
        lappend out [wait_call_error tacky account oauth_finish -acc o@example.com \
            -url "http://127.0.0.1:9/callback?access_token=T&token_type=mac&state=$st"]
        lappend out [wait_call_error tacky account oauth_finish -acc o@example.com \
            -url "http://127.0.0.1:9/callback?state=$st"]
        lappend out [wait_call_error tacky account oauth_finish -acc o@example.com \
            -url "http://127.0.0.1:9/callback?error=badpass&state=$st"]
        # The error ended the sign-in.
        lappend out [wait_call_error tacky account oauth_finish -acc o@example.com \
            -url "http://127.0.0.1:9/callback?access_token=T&state=$st"]
        lappend out [wait_call tacky account exists -acc o@example.com]
    } -result {{The state does not match the OAuth sign-in under way} {The token's scope (ejabberd:user) does not include sasl_auth, which signing in needs} {The authorization server issued a mac token, not a bearer one} {oauth_finish needs the access_token the redirect carried} {The authorization server refused the sign-in: badpass} {No OAuth sign-in is under way for o@example.com: oauth_begin first} 0}

tacky_test oauth-finish-url-in-the-code-flow {in the code flow oauth_finish -url reads the code and state from the redirect and trades the code; begin answers flow code and the redirect} \
    {*}$flow \
    -body {
        discover [begin o@example.com -redirect_uri http://127.0.0.1:9/cb]
        set jid [wait_call tacky account oauth_finish -acc o@example.com \
            -url "http://127.0.0.1:9/cb?code=CODE9&state=[dict get $::_begin state]"]
        list [dict get $::_begin flow] [dict get $::_begin redirect_uri] $jid \
            [dict get [qparse [lindex [seen /token] 0 1]] code] \
            [wait_call tacky account get -acc o@example.com -field oauth_token]
    } -result {code http://127.0.0.1:9/cb o@example.com CODE9 AT1}

# --- the sign-in carried across a reload (oauth_pending, since 1.2.16) ----------
#
# A page that goes to the authorization server in its own window (a web app
# on an iPhone's home screen) is a new process when it comes back: the host
# keeps oauth_begin's oauth_pending and hands it to oauth_finish. Here the
# process "forgets" by an error redirect, which ends the sign-in it held.

proc forget {jid redirect} {
    catch {wait_call_error tacky account oauth_finish -acc $jid \
        -url "$redirect?error=access_denied&state=[dict get $::_begin state]"}
}

tacky_test oauth-pending-carries-the-code-flow {oauth_begin answers oauth_pending; with it, oauth_finish trades the code with the verifier whose S256 was the challenge, the client id and secret and the redirect, though this process holds no sign-in} \
    {*}$flow \
    -body {
        discover [begin o@example.com -redirect_uri https://web.example/oauth/callback -client_uri https://web.example]
        set q [qparse [lindex [split [dict get $::_begin url] ?] 1]]
        set pending [dict get $::_begin oauth_pending]
        forget o@example.com https://web.example/oauth/callback
        set none [wait_call_error tacky account oauth_finish -acc o@example.com -code C -state [dict get $::_begin state]]
        set jid [wait_call tacky account oauth_finish -acc o@example.com -oauth_pending $pending \
            -url "https://web.example/oauth/callback?code=CODE7&state=[dict get $::_begin state]"]
        set form [qparse [lindex [seen /token] 0 1]]
        list [string match tp1.* $pending] [string match "*[dict get $form code_verifier]*" $pending] $none $jid \
            [dict get $form code] [dict get $form redirect_uri] [dict get $form client_id] [dict get $form client_secret] \
            [expr {[s256 [dict get $form code_verifier]] eq [dict get $q code_challenge]}] \
            [wait_call tacky account get -acc o@example.com -field oauth_token] \
            [wait_call tacky account get -acc o@example.com -field enabled]
    } -result {1 0 {No OAuth sign-in is under way for o@example.com: oauth_begin first} o@example.com CODE7 https://web.example/oauth/callback cid-1 cs-1 1 AT1 1}

tacky_test oauth-pending-carries-ejabberds-flow {ejabberd's implicit grant is carried too, and the token taken as without a reload} \
    {*}$flow \
    -body {
        ejabberd_begin o@example.com -authorization_endpoint http://127.0.0.1:$::_port/oauth/authorization_token
        set pending [dict get $::_begin oauth_pending]
        forget o@example.com http://127.0.0.1:9/callback
        set jid [wait_call tacky account oauth_finish -acc o@example.com -oauth_pending $pending \
            -url "http://127.0.0.1:9/callback?access_token=TOK3&token_type=bearer&scope=sasl_auth&state=[dict get $::_begin state]"]
        list $jid [wait_call tacky account get -acc o@example.com -field oauth_token] [llength [seen /token]]
    } -result {o@example.com TOK3 0}

# An account not made yet signs in by OAuth over the route the host names
# (since 1.3.8, audit 2026-12-07 I6): a SOCKS5 proxy on a closed port, so
# that whatever goes through it fails and whatever went around it would
# reach the in-process server.
set ::DEAD_PROXY socks5://127.0.0.1:1

tacky_test oauth-begin-new-account-dials-through-the-proxy {oauth_begin for an account not made yet with -proxy: the discovery dial is handed the route, and the metadata read goes through it too (the dead proxy fails it, and the server never sees the request); without -proxy both go directly as before; a proxy that does not read is refused at the call} \
    {*}$flow \
    -body {
        set h [begin o@example.com -proxy $::DEAD_PROXY]
        array set cfg [mocksession::config $h]
        discover $h
        set routed [list [expr {$cfg(-proxy) ne ""}] [string match "*metadata could not be read*" $::_begin_error] \
            [llength [seen /meta]]]
        set h [begin p@example.com]
        array set cfg [mocksession::config $h]
        discover $h
        set bad [expr {[wait_call_error tacky account oauth_begin -acc q@example.com -proxy http://x] ne ""}]
        list {*}$routed $cfg(-proxy) $::_begin_error [llength [seen /meta]] $bad
    } -result {1 1 0 {} {} 1 1}

tacky_test oauth-finish-new-account-keeps-the-route {an oauth_pending begun with -proxy carries the route: the code goes to the token endpoint through it (the dead proxy fails it, no account made), and ejabberd's implicit grant makes the account with that proxy} \
    {*}$flow \
    -body {
        set pending [::tacky_account::OAuthPendingEncode o@example.com [dict create flow code state S1 \
            verifier V1 token_endpoint http://127.0.0.1:$::_port/token client_id c client_secret s \
            redirect_uri urn:ietf:wg:oauth:2.0:oob proxy $::DEAD_PROXY]]
        set err [wait_call_error tacky account oauth_finish -acc o@example.com -oauth_pending $pending \
            -code C1 -state S1]
        set made [wait_call tacky account exists -acc o@example.com]
        set pending [::tacky_account::OAuthPendingEncode e@example.com [dict create flow implicit state S2 \
            redirect_uri http://127.0.0.1:9/callback proxy $::DEAD_PROXY]]
        set jid [wait_call tacky account oauth_finish -acc e@example.com -oauth_pending $pending \
            -url "http://127.0.0.1:9/callback?access_token=TOK&token_type=bearer&scope=sasl_auth&state=S2"]
        list [expr {$err ne ""}] [llength [seen /token]] $made $jid \
            [wait_call tacky account get -acc e@example.com -field proxy]
    } -result {1 0 0 e@example.com socks5://127.0.0.1:1}

tacky_test oauth-new-account-dials-the-websocket-address {oauth_begin for an account not made yet with -websocket_url: the discovery dial is handed the address, ejabberd's page is looked for on its origin first, and the account made has it, from the sign-in under way as from its oauth_pending; an account that exists dials its own} \
    {*}$flow \
    -body {
        set ws ws://127.0.0.1:$::_port/websocket
        dict set ::_routes /oauth/authorization_token [list "200 OK" $::ejabberd_page]
        set out {}
        foreach {jid carried} {o@example.com 0 p@example.com 1} {
            set h [begin $jid -redirect_uri http://127.0.0.1:9/callback -websocket_url $ws]
            array set cfg [mocksession::config $h]
            discover_ejabberd $h
            set pending [dict get $::_begin oauth_pending]
            set state [dict get $::_begin state]
            if {$carried} { forget $jid http://127.0.0.1:9/callback }
            wait_call tacky account oauth_finish -acc $jid {*}[if {$carried} {list -oauth_pending $pending}] \
                -url "http://127.0.0.1:9/callback?access_token=TOK&token_type=bearer&scope=sasl_auth&state=$state"
            lappend out [expr {$cfg(-url) eq $ws}] [string match "http://127.0.0.1:$::_port/*" [dict get $::_begin url]] \
                [expr {[wait_call tacky account get -acc $jid -field websocket_url] eq $ws}]
        }
        set h [begin o@example.com -websocket_url wss://other.example/ws]
        array set cfg [mocksession::config $h]
        lappend out [expr {$cfg(-url) eq $ws}]
    } -result {1 1 1 1 1 1 1}

tacky_test oauth-pending-refusals {oauth_pending that is not one, another account's, one whose state the redirect does not carry, or one naming a token endpoint the HTTP refuses, signs nobody in and sends no code} \
    {*}$flow \
    -body {
        discover [begin o@example.com -redirect_uri http://127.0.0.1:9/cb]
        set st [dict get $::_begin state]
        set pending [dict get $::_begin oauth_pending]
        set back "http://127.0.0.1:9/cb?code=C&state=$st"
        set out {}
        foreach junk [list garbage tp1.!! tp1.[string map {+ - / _ = ""} [binary encode base64 {{"acc":"o@example.com","flow":"code","state":"s"}}]]] {
            lappend out [wait_call_error tacky account oauth_finish -acc o@example.com -oauth_pending $junk -url $back]
        }
        lappend out [wait_call_error tacky account oauth_finish -acc p@example.com -oauth_pending $pending -url [string map {cb cb} $back]]
        lappend out [wait_call_error tacky account oauth_finish -acc o@example.com -oauth_pending $pending \
            -url "http://127.0.0.1:9/cb?code=C&state=forged"]
        set raw [encoding convertfrom utf-8 [binary decode base64 [string map {- + _ /} [string range $pending 4 end]][string repeat = [expr {(4 - [string length $pending] % 4) % 4}]]]]
        set bad [string map [list "http://127.0.0.1:$::_port/token" http://evil.example/token] $raw]
        lappend out [wait_call_error tacky account oauth_finish -acc o@example.com \
            -oauth_pending tp1.[string map {+ - / _ = ""} [binary encode base64 [encoding convertto utf-8 $bad]]] -url $back]
        lappend out [llength [seen /token]] [wait_call tacky account exists -acc o@example.com]
    } -result {{oauth_pending is not one oauth_begin answered} {oauth_pending is not one oauth_begin answered} {oauth_pending names no verifier} {oauth_pending is another account's sign-in} {The state does not match the OAuth sign-in under way} {oauth_pending's token_endpoint is refused: plain http only to this machine: http://evil.example/token} 0 0}

tacky_test oauth-pending-is-redacted {oauth_pending, the verifier inside it, is blanked in a trace as an option and as a JSON key} \
    -modes direct \
    -body {
        list [::tacky::redact::trace {oauth_finish -acc o@example.com -oauth_pending tp1.SECRETBLOB -url x}] \
            [string match *SECRETBLOB* [::tacky::redact::trace {{"oauth_pending":"tp1.SECRETBLOB","state":"s"}}]]
    } -result {{oauth_finish -acc o@example.com -oauth_pending <redacted> -url x} 0}

tacky_test oauth-redirect-url-credentials-are-redacted {an access token or code in a redirect URL is blanked in a log line or trace, the rest of the URL kept} \
    -modes direct \
    -body {
        list [::tacky::redact::url {oauth_finish -url http://127.0.0.1:9/cb?access_token=SECRETTOK&state=S1}] \
            [::tacky::redact::url {x:/cb#code=abcdef&state=S2 errorcode=1}]
    } -result {{oauth_finish -url http://127.0.0.1:9/cb?access_token=<redacted>&state=S1} {x:/cb#code=<redacted>&state=S2 errorcode=1}}
