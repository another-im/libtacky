package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set common {
    -setup {
        tacky account add -acc user@example.com
        wait_call tacky account exists -acc user@example.com
    }
}

# -- exists ----------------------------------------------------------------

tacky_test account-exists-true {exists returns 1 for known account} \
    {*}$common \
    -body {
        wait_call tacky account exists -acc user@example.com
    } -result 1

tacky_test account-exists-false {exists returns 0 for unknown account} \
    {*}$common \
    -body {
        wait_call tacky account exists -acc nobody@example.com
    } -result 0

# -- list ------------------------------------------------------------------

tacky_test account-list-one {list returns JID after one add} \
    {*}$common \
    -body {
        wait_call tacky account list
    } -result {user@example.com}

tacky_test account-list-empty {list returns empty when no accounts} \
    -body {
        wait_call tacky account list
    } -result {}

# -- get -------------------------------------------------------------------

tacky_test account-get-all {get returns dict of all fields} \
    {*}$common \
    -body {
        set d [wait_call tacky account get -acc user@example.com]
        list [dict get $d jid] [dict get $d username] [dict get $d domain]
    } -result {user@example.com user example.com}

tacky_test account-get-field {get -field returns single value} \
    {*}$common \
    -body {
        wait_call tacky account get -acc user@example.com -field username
    } -result user

tacky_test account-get-noexist {get routes missing account to -onerror} \
    {*}$common \
    -body {
        wait_call_error tacky account get -acc nobody@example.com
    } -result {Account doesn't exist: nobody@example.com}

tacky_test account-get-badfield {get routes invalid field name to -onerror} \
    {*}$common \
    -body {
        wait_call_error tacky account get -acc user@example.com -field bogus
    } -result {Invalid field: bogus}

# -- oauth_begin's arguments ------------------------------------------------
# A client_uri or redirect_uri no authorization server registers is refused
# at once, before anything is dialled (the wire probes of 2026-10-07 waited
# out a 20 s connect timeout for junk).

tacky_test account-oauth-begin-refuses-junk-uris-at-once {oauth_begin with a client_uri that is not https, or a redirect_uri that is neither the out-of-band urn, loopback http, https nor a private scheme, answers an error without dialling} \
    {*}$common \
    -body {
        set t0 [clock milliseconds]
        set out {}
        foreach {cu ru} {
            junk urn:ietf:wg:oauth:2.0:oob
            http://example.org urn:ietf:wg:oauth:2.0:oob
            https://example.org junk
            https://example.org http://example.org/cb
            https://example.org javascript:alert(1)
        } {
            lappend out [string match "oauth_begin: *" [wait_call_error tacky account oauth_begin \
                -acc user@example.com -client_uri $cu -redirect_uri $ru]]
        }
        lappend out [expr {[clock milliseconds] - $t0 < 1000}]
    } -result {1 1 1 1 1 1}

tacky_test account-oauth-uris-a-native-client-may-register {the redirects a native client registers (RFC 8252) and an https home page pass} \
    -body {
        lmap ru {urn:ietf:wg:oauth:2.0:oob http://127.0.0.1:9/cb http://[::1]/cb
                 http://localhost:8080 https://app.example/cb com.example.app:/cb} {
            ::tacky_account::OAuthUrisProblem https://example.org $ru
        }
    } -result {{} {} {} {} {} {}}

# -- token bookkeeping -----------------------------------------------------
# Only one of -command/-onerror fires, and a caller gating on `listening $tag`
# never asks again if the other is left behind.

tacky_test account-listening-clears-after-a-result \
    {a result releases the tag even though -onerror was supplied} \
    {*}$common \
    -body {
        set ::_done 0
        tacky account list -tag probe \
            -command {apply {{r} { set ::_done 1 }}} \
            -onerror {apply {{m} { set ::_done 1 }}}
        if {!$::_done} { vwait ::_done }
        tacky listening probe
    } -result 0

tacky_test account-listening-clears-after-an-error \
    {an error releases the tag even though -command was supplied} \
    {*}$common \
    -body {
        set ::_done 0
        tacky account get -acc user@example.com -field bogus -tag probe \
            -command {apply {{r} { set ::_done 1 }}} \
            -onerror {apply {{m} { set ::_done 1 }}}
        if {!$::_done} { vwait ::_done }
        tacky listening probe
    } -result 0

# -- MethodError -----------------------------------------------------------
# Must behave identically in all three transports; process used to swallow it.

tacky_test account-methoderror-fields {-command without -onerror emits MethodError} \
    {*}$common \
    -body {
        set e [wait_call_methoderror tacky account get -acc nobody@example.com]
        list [dict get $e -module] [dict get $e -method] \
            [dict get $e -acc] [dict get $e -message]
    } -result {account get nobody@example.com {Account doesn't exist: nobody@example.com}}

tacky_test account-methoderror-no-acc {MethodError omits -acc when the call had none} \
    {*}$common \
    -body {
        set e [wait_call_methoderror tacky account get]
        list [dict get $e -module] [dict exists $e -acc]
    } -result {account 0}

# -- resource --------------------------------------------------------------

tacky_test account-resource-format {resource returns tacky.<hex>} \
    {*}$common \
    -body {
        regexp {^tacky\.[0-9a-f]{8}$} [wait_call tacky account resource -acc user@example.com]
    } -result 1

tacky_test account-resource-stable {resource is stable across calls} \
    {*}$common \
    -body {
        set a [wait_call tacky account resource -acc user@example.com]
        set b [wait_call tacky account resource -acc user@example.com]
        expr {$a eq $b}
    } -result 1

tacky_test account-resource-persisted {resource is stored in the resource column} \
    {*}$common \
    -body {
        set r [wait_call tacky account resource -acc user@example.com]
        expr {$r eq [wait_call tacky account get -acc user@example.com -field resource]}
    } -result 1

tacky_test account-reroll-changes {reroll_resource yields a new persisted resource} \
    {*}$common \
    -body {
        set a [wait_call tacky account resource -acc user@example.com]
        set b [wait_call tacky account reroll_resource -acc user@example.com]
        set c [wait_call tacky account resource -acc user@example.com]
        expr {$a ne $b && $b eq $c}
    } -result 1

# With a -client-name (backend's, what the hosts pass: "Example (Qt)") the
# resource is that name and a random number, so that no two devices of an
# account ask for one; a stored resource of another kind is replaced once,
# one that is the name alone stays, and a conflict counts the number on
# (account.tcl).
set named {
    -backend-args {-client-name {Example (Qt)}}
    -setup {
        tacky account add -acc user@example.com
        wait_call tacky account exists -acc user@example.com
    }
}

tacky_test account-resource-client-name {resource is the client name and a number of six digits, stored, the same at each call and another at each installation} \
    {*}$named \
    -body {
        set a [wait_call tacky account resource -acc user@example.com]
        set again [wait_call tacky account resource -acc user@example.com]
        set stored [wait_call tacky account get -acc user@example.com -field resource]
        tacky account add -acc other@example.com
        set b [wait_call tacky account resource -acc other@example.com]
        list [regexp {^Example \(Qt\) [2-9][0-9]{5}$} $a] [expr {$a eq $again}] [expr {$a eq $stored}] [expr {$a ne $b}]
    } -result {1 1 1 1}

tacky_test account-reroll-numbers {a conflict counts the number on, kept afterwards} \
    {*}$named \
    -body {
        set r [wait_call tacky account resource -acc user@example.com]
        set a [wait_call tacky account reroll_resource -acc user@example.com]
        set b [wait_call tacky account reroll_resource -acc user@example.com]
        set c [wait_call tacky account resource -acc user@example.com]
        set n [lindex $r end]
        list [expr {[lindex $a end] - $n}] [expr {[lindex $b end] - $n}] [expr {$b eq $c}]
    } -result {1 2 1}

tacky_test account-resource-name-alone-stays {a resource stored as the client name alone, as before 1.5, stays, and a conflict makes it "<name> 2"} \
    {*}$named -modes direct \
    -body {
        set acct [set [tacky info vars account]]
        [$acct cget -store] commit [list \
            [::tacky::core::storage::op_account_settings [$acct Id user@example.com] -resource {Example (Qt)}]]
        list [wait_call tacky account resource -acc user@example.com] \
            [wait_call tacky account reroll_resource -acc user@example.com]
    } -result {{Example (Qt)} {Example (Qt) 2}}

tacky_test account-resource-chosen {`set -resource` is asked for instead of the client name, survives a reroll with a counter, and an empty one goes back; one no JID can carry is refused and changes nothing} \
    {*}$named -modes direct \
    -body {
        set out {}
        proc res {} { wait_call tacky account resource -acc user@example.com }
        res
        tacky account set -acc user@example.com -resource "my desk"
        lappend out [res] [wait_call tacky account get -acc user@example.com -field resource]
        lappend out [wait_call tacky account reroll_resource -acc user@example.com] [res]
        foreach bad [list "a\u0007b" [string repeat x 257]] {
            lappend out [catch {tacky account set -acc user@example.com -resource $bad}]
        }
        lappend out [res]
        tacky account set -acc user@example.com -resource ""
        lappend out [regexp {^Example \(Qt\) [2-9][0-9]{5}$} [res]]
    } -cleanup { catch {rename res {}} } \
    -result {{my desk} {my desk} {my desk 2} {my desk 2} 1 1 {my desk 2} 1}

tacky_test account-resource-chosen-without-a-client-name {without a client name an empty -resource goes back to a random one} \
    {*}$common -modes direct \
    -body {
        tacky account set -acc user@example.com -resource desk
        set a [wait_call tacky account resource -acc user@example.com]
        tacky account set -acc user@example.com -resource ""
        list $a [string match tacky.* [wait_call tacky account resource -acc user@example.com]]
    } -result {desk 1}

tacky_test account-resource-chosen-of-digits {a resource that reads as a number is kept as it was written} \
    {*}$common -modes direct \
    -body {
        tacky account set -acc user@example.com -resource 0x10
        wait_call tacky account resource -acc user@example.com
    } -result 0x10

# Direct only: the row is written behind the API's back, which needs the
# component in this interpreter.
tacky_test account-resource-replaces-old-kind {a stored tacky.<hex> resource is replaced by the client name once} \
    {*}$named -modes direct \
    -body {
        # What an installation from before the name, or another host's build,
        # left in the row.
        set acct [set [tacky info vars account]]
        [$acct cget -store] commit [list \
            [::tacky::core::storage::op_account_settings [$acct Id user@example.com] -resource tacky.0badf00d]]
        regexp {^Example \(Qt\) [2-9][0-9]{5}$} [wait_call tacky account resource -acc user@example.com]
    } -result 1

# -- websocket_url ---------------------------------------------------------
# The endpoint an account dials instead of its domain's TCP port (RFC 7395);
# the browser client has no other way in. A real column, so it survives a
# restart, and "" means TCP, as NULL does in the file.

tacky_test account-websocket-url-default {a fresh account has no WebSocket URL} \
    {*}$common \
    -body {
        wait_call tacky account get -acc user@example.com -field websocket_url
    } -result {}

tacky_test account-websocket-url-set-get {set stores the URL and get returns it} \
    {*}$common \
    -body {
        tacky account set -acc user@example.com -websocket_url wss://example.com/xmpp-websocket
        wait_call tacky account get -acc user@example.com -field websocket_url
    } -result wss://example.com/xmpp-websocket

tacky_test account-websocket-url-in-get-all {the URL is one of the fields get returns} \
    {*}$common \
    -body {
        tacky account add -acc user@example.com -websocket_url wss://example.com/ws
        dict get [wait_call tacky account get -acc user@example.com] websocket_url
    } -result wss://example.com/ws

tacky_test account-websocket-url-keeps-password {setting the URL leaves the password alone} \
    {*}$common \
    -body {
        tacky account set -acc user@example.com -password hunter2
        tacky account set -acc user@example.com -websocket_url wss://example.com/ws
        set d [wait_call tacky account get -acc user@example.com]
        list [dict get $d password] [dict get $d websocket_url]
    } -result {hunter2 wss://example.com/ws}

tacky_test account-websocket-url-clear {an empty string clears the URL, back to TCP} \
    {*}$common \
    -body {
        tacky account set -acc user@example.com -websocket_url wss://example.com/ws
        tacky account set -acc user@example.com -websocket_url ""
        wait_call tacky account get -acc user@example.com -field websocket_url
    } -result {}

# -- host / port / tls -----------------------------------------------------
# A TCP endpoint named by hand (schema v8): where to dial for a domain whose
# XMPP host is not itself. Three real columns; "" is unset, as NULL is in the
# file, and `port` comes back as the number it went in as.

tacky_test account-endpoint-default {a fresh account names no host, port or TLS mode} \
    {*}$common \
    -body {
        set d [wait_call tacky account get -acc user@example.com]
        list [dict get $d host] [dict get $d port] [dict get $d tls]
    } -result {{} {} {}}

tacky_test account-endpoint-set-get {set stores host, port and tls; get returns them} \
    {*}$common \
    -body {
        tacky account set -acc user@example.com -host xmpp.example.com -port 5223 -tls direct
        set d [wait_call tacky account get -acc user@example.com]
        list [dict get $d host] [dict get $d port] [dict get $d tls]
    } -result {xmpp.example.com 5223 direct}

tacky_test account-endpoint-add-form {add takes the three too, and get -field reads each} \
    -body {
        tacky account add -acc user@example.com -host xmpp.example.com -port 15222 -tls starttls
        list [wait_call tacky account get -acc user@example.com -field host] \
            [wait_call tacky account get -acc user@example.com -field port] \
            [wait_call tacky account get -acc user@example.com -field tls]
    } -result {xmpp.example.com 15222 starttls}

tacky_test account-endpoint-keeps-the-rest {setting the host leaves the password and URL alone} \
    {*}$common \
    -body {
        tacky account set -acc user@example.com -password hunter2 -websocket_url wss://example.com/ws
        tacky account set -acc user@example.com -host xmpp.example.com
        set d [wait_call tacky account get -acc user@example.com]
        list [dict get $d password] [dict get $d websocket_url] [dict get $d host] [dict get $d port]
    } -result {hunter2 wss://example.com/ws xmpp.example.com {}}

tacky_test account-endpoint-clear {an empty string clears each column on its own} \
    {*}$common \
    -body {
        tacky account set -acc user@example.com -host xmpp.example.com -port 5223 -tls direct
        tacky account set -acc user@example.com -host "" -port ""
        set d [wait_call tacky account get -acc user@example.com]
        list [dict get $d host] [dict get $d port] [dict get $d tls]
    } -result {{} {} direct}

tacky_test account-endpoint-bad-port {a port that is not 1..65535 is refused before it is stored} \
    {*}$common \
    -body {
        list [wait_call_error tacky account set -acc user@example.com -port abc] \
            [wait_call_error tacky account set -acc user@example.com -port 0] \
            [wait_call_error tacky account set -acc user@example.com -port 65536] \
            [wait_call tacky account get -acc user@example.com -field port]
    } -result {{Invalid port: abc} {Invalid port: 0} {Invalid port: 65536} {}}

# The audit of 2026-10-08, S20: `add` checks the fields before it makes the
# row, so a refusal leaves no half-made account behind (and a retry with good
# fields is a first add, announced as one).
tacky_test account-add-bad-field-makes-no-row {an add whose fields are refused makes no account} \
    -body {
        list [wait_call_error tacky account add -acc half@example.com -port abc] \
            [wait_call_error tacky account add -acc half@example.com -tls ssl] \
            [wait_call_error tacky account add -acc half@example.com -nosuch 1] \
            [wait_call tacky account exists -acc half@example.com] \
            [wait_call tacky account list]
    } -result {{Invalid port: abc} {Invalid tls: ssl (starttls or direct)} {Invalid field: nosuch} 0 {}}

tacky_test account-endpoint-bad-tls {a TLS mode other than starttls or direct is refused} \
    {*}$common \
    -body {
        list [wait_call_error tacky account set -acc user@example.com -tls ssl] \
            [wait_call tacky account get -acc user@example.com -field tls]
    } -result {{Invalid tls: ssl (starttls or direct)} {}}

# What the account's conn is configured with, for each way of saying where
# the server is. Direct mode with the mock conn: the client is built in this
# interpreter and its delegated options can be read back.

tacky_test account-endpoint-conn-lookup {nothing named: the conn gets no URL, host or port, and the session looks the domain up} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com
        set c [tacky client user@example.com]
        list [$c cget -host] [$c cget -url] [$c cget -connect-host] [$c cget -port] [$c cget -tls]
    } -result {example.com {} {} {} starttls}

tacky_test account-endpoint-conn-host {a host and port: the conn dials them for the domain} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -host xmpp.example.com -port 5223 -tls direct
        set c [tacky client user@example.com]
        list [$c cget -host] [$c cget -url] [$c cget -connect-host] [$c cget -port] [$c cget -tls]
    } -result {example.com {} xmpp.example.com 5223 direct}

tacky_test account-endpoint-conn-url-wins {a WebSocket URL is handed over beside the host; conn prefers it} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -websocket_url wss://example.com/ws -host xmpp.example.com
        set c [tacky client user@example.com]
        list [$c cget -url] [$c cget -connect-host] [$c cget -port]
    } -result {wss://example.com/ws xmpp.example.com {}}

tacky_test account-endpoint-conn-set-and-cleared {a host set later reaches the conn at enable; cleared, it is gone again} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com
        set c [tacky client user@example.com]
        tacky account set -acc user@example.com -host xmpp.example.com
        tacky account enable -acc user@example.com
        set own [list [$c cget -connect-host] [$c cget -port]]
        tacky account set -acc user@example.com -host ""
        tacky account enable -acc user@example.com
        set back [list [$c cget -connect-host] [$c cget -port]]
        list $own $back
    } -result {{xmpp.example.com {}} {{} {}}}

# The process-wide dial override (backend -connect-host, the test rigs' way of
# pointing a domain at 127.0.0.1) is what an account without a host of its
# own dials; one with a host outranks it. backend's option is read-only, so the
# module is given a stand-in backend here rather than the suite's.
tacky::type fake_tacky_for_endpoints {
    option -connect-host -default 127.0.0.1
    option -connect-port -default ""
}
test direct/account-endpoint-options-fold-in-the-process-override {endpointOptions: the row's host, else backend's -connect-host; URL passed through; tls defaults} \
    -setup {
        set _ft [fake_tacky_for_endpoints %AUTO%]
        set _acct [tacky_account %AUTO% -owner $_ft]
    } -cleanup {
        $_acct destroy
        $_ft destroy
    } -body {
        set none [$_acct endpointOptions {websocket_url "" host "" port "" tls ""}]
        set own [$_acct endpointOptions {websocket_url "" host xmpp.example.com port 5223 tls direct}]
        set url [$_acct endpointOptions {websocket_url wss://example.com/ws host "" port "" tls ""}]
        list $none $own $url
    } -result {{-url {} -connect-host 127.0.0.1 -port {} -tls starttls -proxy {}} {-url {} -connect-host xmpp.example.com -port 5223 -tls direct -proxy {}} {-url wss://example.com/ws -connect-host 127.0.0.1 -port {} -tls starttls -proxy {}}}

# backend -connect-port (a test server on another port, XMPP_PORT) is the port
# of a row that names none, as -connect-host is its host.
test direct/account-endpoint-options-fold-in-the-process-port {endpointOptions: the row's port, else backend's -connect-port} \
    -setup {
        set _ft [fake_tacky_for_endpoints %AUTO% -connect-port 5333]
        set _acct [tacky_account %AUTO% -owner $_ft]
    } -cleanup {
        $_acct destroy
        $_ft destroy
    } -body {
        list [$_acct endpointOptions {websocket_url "" host "" port "" tls ""}] \
             [$_acct endpointOptions {websocket_url "" host xmpp.example.com port 5223 tls direct}]
    } -result {{-url {} -connect-host 127.0.0.1 -port 5333 -tls starttls -proxy {}} {-url {} -connect-host xmpp.example.com -port 5223 -tls direct -proxy {}}}

tacky_test account-endpoint-enable-reconfigures {enable hands the row's endpoint to a client built before it was set} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com
        set c [tacky client user@example.com]
        tacky account set -acc user@example.com -host xmpp.example.com -port 5223 -tls direct \
            -websocket_url wss://example.com/ws
        tacky account enable -acc user@example.com
        list [$c cget -url] [$c cget -connect-host] [$c cget -port] [$c cget -tls]
    } -result {wss://example.com/ws xmpp.example.com 5223 direct}

# A connection column written while the account's client is built: `set`
# itself hands the row's endpoint and password to the client, so a URL,
# host or password changed from the account screen reaches the next dial
# without an `enable` (upstream tacky 98b9043). An enabled account that is
# offline -- disconnected, or waiting out a retry on the old endpoint --
# dials again on the new one at once; an online one keeps its session and
# uses them next time; a disabled one stays as it is, carrying them.

tacky_test account-set-endpoint-reaches-a-live-client {set carries a changed URL, host, port and TLS mode to a client already made} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com
        set c [tacky client user@example.com]
        set before [list [$c cget -url] [$c cget -connect-host]]
        tacky account set -acc user@example.com -websocket_url wss://ws.example.com/x
        set url [$c cget -url]
        tacky account set -acc user@example.com -host xmpp.example.com -port 5223 -tls direct
        list $before $url [$c cget -url] [$c cget -connect-host] [$c cget -port] [$c cget -tls]
    } -result {{{} {}} wss://ws.example.com/x wss://ws.example.com/x xmpp.example.com 5223 direct}

tacky_test account-set-password-reaches-a-live-client {set carries a new password to a client already made} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -password old
        set c [tacky client user@example.com]
        tacky account set -acc user@example.com -password fresh
        $c cget -password
    } -result fresh

tacky_test account-set-endpoint-reconnects-an-offline-enabled-account {an enabled account that is disconnected or waiting dials again on the endpoint set; one that is connected keeps its session} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com
        tacky account enable -acc user@example.com
        set c [tacky client user@example.com]
        set out [list [$c.conn get_connects]]
        tacky account set -acc user@example.com -host xmpp.example.com
        lappend out [$c.conn get_connects]
        $c.conn fire_state waiting
        tacky account set -acc user@example.com -password fresh
        lappend out [$c.conn get_connects]
        $c.conn fire_state connected
        tacky account set -acc user@example.com -port 5223
        lappend out [$c.conn get_connects] [$c cget -port]
    } -result {1 2 3 3 5223}

tacky_test account-set-endpoint-leaves-a-disabled-account-offline {a disabled account takes the endpoint but does not dial} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com
        set c [tacky client user@example.com]
        tacky account set -acc user@example.com -host xmpp.example.com -password fresh
        list [$c.conn get_connects] [$c cget -connect-host]
    } -result {0 xmpp.example.com}

tacky_test account-set-other-columns-leave-the-client-alone {a column that is not a connection one neither reconfigures nor dials} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com
        tacky account enable -acc user@example.com
        set c [tacky client user@example.com]
        tacky account set -acc user@example.com -resource phone
        $c.conn get_connects
    } -result 1

# A disabled account is offline, not gone (upstream tacky 987b643): its
# client is built from the row's `enabled`, and while disabled it dials
# nothing, writes nothing -- a stanza handed to the session would wait in
# its outbox for the next connect, stale by then -- and a request is
# refused at once with "account disabled" instead of waiting the offline
# deadline out for a session that is not coming. `enable` turns it on.

tacky_test account-disabled-row-refuses-a-request-at-once {a client built for a disabled row refuses a request, sending nothing} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com
        set c [tacky client user@example.com]
        set ::got {}
        $c iq request -type get -to example.com -payload [j ping -ns urn:xmpp:ping] \
            -command {apply {{st} {
                lappend ::got [xsearch $st -get @type] [xsearch $st error text -get body]
            }}}
        set before $::got
        update
        list [$c cget -enabled] $before $::got [llength [$c.conn get_written]]
    } -result {0 {} {error {account disabled}} 0}

tacky_test account-disable-takes-the-client-off-the-network {after disable the client neither dials nor writes, and a request is refused; enable turns both back on} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com
        tacky account enable -acc user@example.com
        set c [tacky client user@example.com]
        tacky account disable -acc user@example.com
        $c write [j presence]
        $c connect
        set ::got {}
        $c iq request -type get -to example.com -payload [j ping -ns urn:xmpp:ping] \
            -command {apply {{st} { lappend ::got [xsearch $st error text -get body] }}}
        update
        set off [list [$c cget -enabled] [llength [$c.conn get_written]] [$c.conn get_connects] $::got]
        tacky account enable -acc user@example.com
        $c iq request -type get -to example.com -payload [j ping -ns urn:xmpp:ping]
        update
        list $off [$c cget -enabled] [llength [$c.conn get_written]] [$c.conn get_connects]
    } -result {{0 0 1 {{account disabled}}} 1 1 2}

tacky_test account-set-badfield {set rejects a field that is not a column} \
    {*}$common \
    -body {
        wait_call_error tacky account set -acc user@example.com -bogus 1
    } -result {Invalid field: bogus}

# -- add validation --------------------------------------------------------

tacky_test account-add-rejects-bad-domain {a comma for a dot is rejected, not silently added} \
    -body {
        catch {tacky account add -acc wusspuss@draugr,de}
        wait_call tacky account list
    } -result {}

tacky_test account-add-rejects-non-bare {a JID carrying a resource is rejected} \
    -body {
        catch {tacky account add -acc user@example.com/phone}
        wait_call tacky account list
    } -result {}

tacky_test account-add-rejects-no-localpart {a bare domain is not an account JID} \
    -body {
        catch {tacky account add -acc example.com}
        wait_call tacky account list
    } -result {}

tacky_test account-add-single-label-domain {a single-label domain is accepted} \
    -body {
        tacky account add -acc a@test
        wait_call tacky account list
    } -result {a@test}

# -- a plain method's synchronous error reaches the caller ------------------
#
# `add` is not a tackymethod, so before tacky_call its error escaped the
# transport: it threw at the call site in direct mode and vanished into a
# background handler in the others, leaving the caller waiting forever. A
# regression is a failure rather than a hung suite because the wait itself has
# a deadline — these tests used to arm an `after` guard by hand for that.

tacky_test account-add-error-to-onerror {a plain method's error answers -onerror} \
    -body {
        wait_call_error tacky account add -acc "user@example,com"
    } -match glob -result {Invalid JID:*}

tacky_test account-add-error-methoderror {with -command alone the error becomes <MethodError>} \
    -body {
        set ev [wait_call_methoderror tacky account add -acc "user@example,com"]
        list [dict get $ev -module] [dict get $ev -method] \
            [string match {Invalid JID:*} [dict get $ev -message]]
    } -result {account add 1}

# -- remove takes the account's files with it -------------------------------
#
# The per-account store is <jid>.aps in the data directory (tacky/xmpp/client/installation.tcl's
# client). `remove` deleted <jid>.db, the upstream name no
# store has had since, so the archive, the OMEMO keys and the roster
# stayed on disk and came back when the JID was added again.

test account-remove-deletes-the-account-files {remove deletes the account's store with its sidecars, and leaves every other account's} \
    -setup {
        catch {rename ::tacky {}}
        proc ::tacky {args} {}
        set cfg [file tempdir tacky-account-test]
        set data [file join $cfg data]
        set cache [file join $cfg cache]
        file mkdir $data $cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        foreach jid {foo@example.com bar@example.com} {
            t account add -acc $jid
            # Building the client opens (and so creates) its store.
            t client $jid
            foreach f [list $jid.aps-wal $jid.aps-shm $jid.aps-journal] {
                set fh [open [file join $data $f] a]; close $fh
            }
        }
    } -cleanup {
        t destroy
        rename ::tacky {}
        file delete -force $cfg
    } -body {
        t account remove -acc foo@example.com
        list [lsort [glob -nocomplain -directory $data -tails *]] [t account list]
    } -result {{bar@example.com.aps bar@example.com.aps-journal bar@example.com.aps-shm bar@example.com.aps-wal} bar@example.com}

# -- a request still out when the account goes is answered ------------------
#
# The client was destroyed with its iq module, whose destructor only cancelled
# the timers: a host's request waiting on the server (a token) never heard
# back. Removing or disabling the account now fails each one, once.

set iq_pending_common {
    -setup {
        catch {rename ::tacky {}}
        proc ::tacky {args} {}
        set cfg [file tempdir tacky-account-test]
        set data [file join $cfg data]
        set cache [file join $cfg cache]
        file mkdir $data $cache
        tacky_type create ::t -media-backend remote -transient 0 \
            -config-dir $cfg -data-dir $data -cache-dir $cache
        t account add -acc foo@example.com
        set ::iq_answers {}
        [t client foo@example.com] iq request -to peer@example.com \
            -payload [j query -ns urn:test] \
            -command {apply {{stanza} {lappend ::iq_answers [list \
                [xsearch $stanza -get @type] [xsearch $stanza error * -get tag] \
                [xsearch $stanza error text -get body]]}}}
    } -cleanup {
        t destroy
        rename ::tacky {}
        file delete -force $cfg
    }
}

test account-remove-answers-a-pending-request-once {a request pending when the account is removed gets exactly one error} \
    {*}$iq_pending_common -body {
        t account remove -acc foo@example.com
        update
        set ::iq_answers
    } -result {{error undefined-condition {account removed}}}

test account-disable-answers-a-pending-request-once {a request pending when the account is disabled gets exactly one error} \
    {*}$iq_pending_common -body {
        t account disable -acc foo@example.com
        update
        set ::iq_answers
    } -result {{error undefined-condition {account disabled}}}

# -- what the account has going ends before its link drops ------------------
#
# disable and remove run tacky_client shutdown: <Closing> on the client's
# bus, with the reason, while the connection is still open (the modules
# hang up calls and fail transfers on it), then the close, then the
# pending requests' errors (above).

test account-disable-closes-in-order {disable says <Closing> with its reason while the link is up, then closes it} \
    {*}[tacky_env -mock conn -account user@example.com -capture-emit 1] -body {
        tacky account enable -acc user@example.com
        set ::_closing {}
        $::_client bus subscribe _ <Closing> {apply {{args} {
            lappend ::_closing [list [dict get $args -reason] closed=[$::_client conn get_closed]]
        }}}
        set ::_emitted {}
        tacky account disable -acc user@example.com
        list $::_closing closed=[$::_client conn get_closed] \
            [lmap e $::_emitted { expr {[lindex $e 0] eq "account" ? [lindex $e 1] : [continue]} }]
    } -result {{{{account disabled} closed=0}} closed=1 <Disabled>}

test account-remove-closes-in-order {remove says <Closing> with its reason while the link is up, before the client goes} \
    {*}[tacky_env -mock conn -account user@example.com -capture-emit 1] -body {
        set ::_closing {}
        $::_client bus subscribe _ <Closing> {apply {{args} {
            lappend ::_closing [list [dict get $args -reason] closed=[$::_client conn get_closed]]
        }}}
        tacky account remove -acc user@example.com
        list $::_closing [info commands $::_client]
    } -result {{{{account removed} closed=0}} {}}

# -- sasl2 (the sign-in protocol, since 1.3.7) -------------------------------

tacky_test account-sasl2-on-by-default-set-off-and-on {a new account requires SASL2 (sasl2 1); set -sasl2 0 signs it in over RFC 6120 SASL, -sasl2 1 back, and "" is the default again} \
    {*}$common \
    -body {
        set r [dict get [wait_call tacky account get -acc user@example.com] sasl2]
        tacky account set -acc user@example.com -sasl2 0
        lappend r [wait_call tacky account get -acc user@example.com -field sasl2]
        tacky account set -acc user@example.com -sasl2 1
        lappend r [wait_call tacky account get -acc user@example.com -field sasl2]
        tacky account set -acc user@example.com -sasl2 0
        tacky account set -acc user@example.com -sasl2 ""
        lappend r [wait_call tacky account get -acc user@example.com -field sasl2]
    } -result {1 0 1 1}

tacky_test account-sasl2-bad-values-are-refused {a sasl2 that is no boolean is refused, and nothing is written} \
    {*}$common \
    -body {
        list [wait_call_error tacky account set -acc user@example.com -sasl2 2] \
            [wait_call_error tacky account add -acc other@example.com -sasl2 maybe] \
            [wait_call tacky account exists -acc other@example.com] \
            [wait_call tacky account get -acc user@example.com -field sasl2]
    } -result {{Invalid sasl2: 2 (0 or 1)} {Invalid sasl2: maybe (0 or 1)} 0 1}

tacky_test account-sasl2-reaches-the-conn {the conn of an account signs in with -sasl2 auto by default (held to its pin, since 1.3.8) and off once sasl2 is 0, on add, on a set reaching a live client, and on enable} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -password pw
        set c [tacky client user@example.com]
        set r [$c.conn cget -sasl2]
        tacky account set -acc user@example.com -sasl2 0
        lappend r [$c.conn cget -sasl2]
        tacky account enable -acc user@example.com
        lappend r [$c.conn cget -sasl2]
        tacky account add -acc off@example.com -password pw -sasl2 0
        lappend r [[tacky client off@example.com].conn cget -sasl2]
    } -result {auto off off off}

tacky_test account-sasl2-set-dials-an-offline-account-again {sasl2 set on an enabled account that is waiting after a refused sign-in dials again at once, now over RFC 6120 SASL; on a connected one it waits for the next dial} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -password pw -enabled 1
        set c [tacky client user@example.com]
        $c.conn fire_state connected
        set n0 [llength [$c.conn get_connect_routes]]
        tacky account set -acc user@example.com -sasl2 0
        set n1 [llength [$c.conn get_connect_routes]]
        $c.conn fire_state disconnected
        tacky account set -acc user@example.com -sasl2 1
        list [expr {$n1 - $n0}] [expr {[llength [$c.conn get_connect_routes]] - $n1}] [$c.conn cget -sasl2]
    } -result {0 1 require}

# -- the sign-in pin (since 1.3.8) ------------------------------------------

# The pin the account's conn reports, as the session's sasl_pin event does.
proc pin_reported {jid pin} {
    set c [tacky client $jid]
    {*}[$c.conn cget -onsaslpin] $pin
}

tacky_test account-pin-stored-grown-and-handed-back {a pin the conn reports is stored in the account's row and grows only: a weaker one later leaves the union; get answers sasl2_used and sasl_floor; the conn signs in with it at the next enable, and -sasl2 1 is require with the pin} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -password pw
        set r [lmap k {sasl2 sasl2_used sasl_floor} {dict get [wait_call tacky account get -acc user@example.com] $k}]
        pin_reported user@example.com {sasl2 1 mechanism plus cb tls-exporter ssdp 1}
        pin_reported user@example.com {sasl2 0 mechanism plain cb {} ssdp 0}
        lappend r {*}[lmap k {sasl2_used sasl_floor} {dict get [wait_call tacky account get -acc user@example.com] $k}]
        tacky account enable -acc user@example.com
        set c [tacky client user@example.com]
        lappend r [$c.conn cget -sasl2] [$c.conn cget -sasl-pin]
        tacky account set -acc user@example.com -sasl2 1
        lappend r [$c.conn cget -sasl2] [dict get [$c.conn cget -sasl-pin] mechanism]
    } -result {1 0 {} 1 plus auto {sasl2 1 mechanism plus cb tls-exporter ssdp 1} require plus}

tacky_test account-pin-nofast-and-a-newer-versions-key {`nofast` of a pin is stored and handed back with the rest of it, a weaker pin later taking neither away; a key of a version after this one is left out where the pin is handed to the session, which takes no key it does not know: so an account goes back to an older version and signs in, held to the same pin (tried on 2026-12-25 with 1.4.6 and 1.5.0-rc2 over a store with nofast in it)} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -password pw
        set c [tacky client user@example.com]
        pin_reported user@example.com {sasl2 1 mechanism plus cb tls-exporter ssdp 0 nofast 1}
        pin_reported user@example.com {sasl2 1 mechanism scram cb {} ssdp 0}
        tacky account enable -acc user@example.com
        set r [list [$c.conn cget -sasl-pin]]
        tacky account disable -acc user@example.com
        set acct [set [tacky info vars account]]
        [$acct cget -store] commit [list [::tacky::core::storage::op_account_settings [$acct Id user@example.com] \
            -sasl_pin {sasl2 1 mechanism plus cb tls-exporter ssdp 0 later 1}]]
        tacky account enable -acc user@example.com
        lappend r [$c.conn cget -sasl-pin]
    } -result {{sasl2 1 mechanism plus cb tls-exporter ssdp 0 nofast 1} {sasl2 1 mechanism plus cb tls-exporter ssdp 0}}

tacky_test account-pin-sasl2-off-needs-the-confirmation {sasl2 0 on an account whose pin says SASL2 was used is refused without -confirm_downgrade 1, nothing written; with it the account signs in over RFC 6120 SASL and its pin is forgotten; an account that never used SASL2 needs no confirmation} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -password pw
        pin_reported user@example.com {sasl2 1 mechanism scram}
        set r [list [catch {tacky account set -acc user@example.com -sasl2 0} e] $::errorCode \
            [string match "*-confirm_downgrade 1*" $e] [wait_call tacky account get -acc user@example.com -field sasl2]]
        tacky account set -acc user@example.com -sasl2 0 -confirm_downgrade 1
        set g [wait_call tacky account get -acc user@example.com]
        lappend r [dict get $g sasl2] [dict get $g sasl2_used] [dict get $g sasl_floor] \
            [[tacky client user@example.com].conn cget -sasl-pin]
        tacky account add -acc other@example.com -password pw
        pin_reported other@example.com {sasl2 0 mechanism plain}
        tacky account set -acc other@example.com -sasl2 0
        lappend r [dict get [wait_call tacky account get -acc other@example.com] sasl_floor]
    } -result {1 {TACKY ACCOUNT DOWNGRADE} 1 1 0 0 {} {} plain}

tacky_test account-pin-forgotten-by-the-host-alone {reset_sasl_pin and a changed endpoint (websocket_url, host, port, tls) forget the pin; a password or proxy change, or the same endpoint written again, does not} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -password pw -host xmpp.example.com
        set r {}
        foreach change {{-password pw2} {-host xmpp.example.com} {-proxy socks5://127.0.0.1:9050} {-host other.example.com} {-port 5223} {-websocket_url wss://example.com/ws} RESET} {
            pin_reported user@example.com {sasl2 1 mechanism scram}
            if {$change eq "RESET"} {
                tacky account reset_sasl_pin -acc user@example.com
            } else {
                tacky account set -acc user@example.com {*}$change
                if {[string match -proxy* $change]} { tacky account set -acc user@example.com -proxy "" }
            }
            lappend r [dict get [wait_call tacky account get -acc user@example.com] sasl2_used]
        }
        set r
    } -result {1 1 1 0 0 0 0}

# -- i2p (proxy.tcl, the route through I2P's SOCKS proxy) ------------------

tacky_test account-i2p-is-stored-and-read-back {add -i2p 1 is stored, and get and get -field answer it} \
    -body {
        tacky account add -acc user@example.com -i2p 1
        list [wait_call tacky account get -acc user@example.com -field i2p] \
            [dict get [wait_call tacky account get -acc user@example.com] i2p] \
            [wait_call tacky account get -acc user@example.com -field tor]
    } -result {1 1 0}

tacky_test account-i2p-off-by-default-and-cleared {a new account is not on I2P, and set -i2p 0 takes one off it} \
    {*}$common \
    -body {
        set before [dict get [wait_call tacky account get -acc user@example.com] i2p]
        tacky account set -acc user@example.com -i2p 1
        set on [wait_call tacky account get -acc user@example.com -field i2p]
        tacky account set -acc user@example.com -i2p 0
        list $before $on [wait_call tacky account get -acc user@example.com -field i2p]
    } -result {0 1 0}

tacky_test account-i2p-bad-values-are-refused {an i2p that is no boolean is refused, and nothing is written} \
    {*}$common \
    -body {
        list [wait_call_error tacky account set -acc user@example.com -i2p 2] \
            [wait_call_error tacky account add -acc other@example.com -i2p maybe] \
            [wait_call tacky account exists -acc other@example.com] \
            [wait_call tacky account get -acc user@example.com -field i2p]
    } -result {{Invalid i2p: 2 (0 or 1)} {Invalid i2p: maybe (0 or 1)} 0 0}

tacky_test account-i2p-and-tor-together-are-refused {tor and i2p are refused together: in one add, and in a set that would leave both on the row} \
    {*}$common \
    -body {
        set a [wait_call_error tacky account add -acc both@example.com -tor 1 -i2p 1]
        tacky account set -acc user@example.com -tor 1
        set b [wait_call_error tacky account set -acc user@example.com -i2p 1]
        set c [wait_call_error tacky account add -acc user@example.com -i2p 1]
        # Off with one and on with the other in the same write is a move.
        tacky account set -acc user@example.com -tor 0 -i2p 1
        set d [wait_call tacky account get -acc user@example.com]
        list $a [wait_call tacky account exists -acc both@example.com] $b $c \
            [dict get $d tor] [dict get $d i2p]
    } -result {{Invalid i2p: an account goes through Tor or through I2P, not both} 0 {Invalid i2p: an account goes through Tor or through I2P, not both} {Invalid i2p: an account goes through Tor or through I2P, not both} 0 1}

tacky_test account-i2p-reaches-the-conn {an account on I2P has the conn's -proxy at 127.0.0.1:4447 with no login} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -i2p 1
        [tacky client user@example.com] cget -proxy
    } -result {host 127.0.0.1 port 4447 username {} password {}}

tacky_test account-i2p-set-restarts-an-enabled-account {i2p set on an enabled, connected account dials again once, through I2P, and cleared dials directly} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -enabled 1
        set c [tacky client user@example.com]
        $c.conn fire_state connected
        tacky account set -acc user@example.com -i2p 1
        $c.conn fire_state connected
        tacky account set -acc user@example.com -i2p 0
        $c.conn get_connect_routes
    } -result {{} {host 127.0.0.1 port 4447 username {} password {}} {}}

