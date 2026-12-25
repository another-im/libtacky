# Device linking (README.md: XEP-0388 SASL2 + XEP-0484 FAST): the account
# columns a token lives in, the URI a QR code carries, `link_device` over a
# recording stand-in for the connection extension, and the linked-device add
# forms. The token exchange itself -- <authenticate/>, <request-token/>, the
# HT proof -- is the session's and is tested in tests/client/test_session_fast.tcl;
# what is tested here is what Tacky does with the extension's events and
# with the account row.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mocksession
package require tacky::fakepeer

set UA 0f3c2a4e-7b1d-4c6e-9a2f-1b2c3d4e5f60

set common {
    -modes direct
    -setup {
        tacky account add -acc user@example.com -password secret
        wait_call tacky account exists -acc user@example.com
    }
}

# -- the columns -----------------------------------------------------------

tacky_test link-columns-default-empty {a fresh account has no token, mechanism, expiry or user-agent id} \
    {*}$common \
    -body {
        set d [wait_call tacky account get -acc user@example.com]
        list [dict get $d fast_token] [dict get $d fast_token_mechanism] \
            [dict get $d fast_token_expiry] [dict get $d user_agent_id]
    } -result {{} {} {} {}}

tacky_test link-token-add-form {add -token/-token-mechanism/-user-agent-id stores the columns, and no password} \
    -modes direct \
    -body {
        tacky account add -acc new@example.com -token tok -token-mechanism HT-SHA-256-NONE \
            -user-agent-id $::UA -websocket-url wss://example.com/ws
        set d [wait_call tacky account get -acc new@example.com]
        list [dict get $d fast_token] [dict get $d fast_token_mechanism] \
            [dict get $d user_agent_id] [dict get $d websocket_url] [dict get $d password]
    } -result [list tok HT-SHA-256-NONE $UA wss://example.com/ws {}]

tacky_test link-token-add-needs-mechanism-and-ua {a token without its mechanism or id is refused, and no account is made} \
    -modes direct \
    -body {
        set e1 [wait_call_error tacky account add -acc new@example.com -token tok -user-agent-id $::UA]
        set e2 [wait_call_error tacky account add -acc new@example.com -token tok -token-mechanism HT-SHA-256-NONE]
        list [string match "-token needs*" $e1] [string match "-token needs*" $e2] \
            [wait_call tacky account list]
    } -result {1 1 {}}

tacky_test link-store-fast-token {store_fast_token writes token, mechanism and expiry; the password stays} \
    {*}$common \
    -body {
        wait_call tacky account store_fast_token -acc user@example.com \
            -token t1 -mechanism HT-SHA-256-EXPR -expiry 2027-01-01T00:00:00Z
        set d [wait_call tacky account get -acc user@example.com]
        list [dict get $d fast_token] [dict get $d fast_token_mechanism] \
            [dict get $d fast_token_expiry] [dict get $d password]
    } -result {t1 HT-SHA-256-EXPR 2027-01-01T00:00:00Z secret}

tacky_test link-clear-fast-token {clear_fast_token forgets the three together and leaves the user-agent id} \
    {*}$common \
    -body {
        set ua [wait_call tacky account user_agent_id -acc user@example.com]
        wait_call tacky account store_fast_token -acc user@example.com -token t1 -mechanism HT-SHA-256-NONE
        wait_call tacky account clear_fast_token -acc user@example.com
        set d [wait_call tacky account get -acc user@example.com]
        list [dict get $d fast_token] [dict get $d fast_token_mechanism] \
            [dict get $d fast_token_expiry] [expr {[dict get $d user_agent_id] eq $ua}]
    } -result {{} {} {} 1}

tacky_test link-user-agent-id-is-a-uuid-and-stable {user_agent_id is a version 4 UUID, made once and then read back} \
    {*}$common \
    -body {
        set a [wait_call tacky account user_agent_id -acc user@example.com]
        set b [wait_call tacky account user_agent_id -acc user@example.com]
        list [regexp {^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$} $a] \
            [expr {$a eq $b}] \
            [expr {$a eq [wait_call tacky account get -acc user@example.com -field user_agent_id]}]
    } -result {1 1 1}

# -- the URI -----------------------------------------------------------------

tacky_test link-uri-build {the URI is xmpp:<jid>?login;token=..;ua=..;mech=..;ws=.. with the values escaped} \
    -modes direct \
    -body {
        ::tacky_account::LoginUri build [dict create jid user@example.com \
            token "ab+c/d=" ua $::UA mech HT-SHA-256-NONE ws wss://example.com/ws]
    } -result "xmpp:user%40example.com?login;token=ab%2Bc%2Fd%3D;ua=$UA;mech=HT-SHA-256-NONE;ws=wss%3A%2F%2Fexample.com%2Fws"

tacky_test link-uri-round-trip {parse returns what build was given, ws included or "" when absent} \
    -modes direct \
    -body {
        set with [dict create jid user@example.com token "ab+c/d=" ua $::UA \
            mech HT-SHA-256-NONE ws wss://example.com/ws]
        set without [dict remove $with ws]
        set a [::tacky_account::LoginUri parse [::tacky_account::LoginUri build $with]]
        set b [::tacky_account::LoginUri parse [::tacky_account::LoginUri build $without]]
        list [expr {$a eq [dict merge $with {way "" omemo "" ofp "" osec ""}]}] [dict get $b ws] [dict get $b token]
    } -result {1 {} ab+c/d=}

# The OMEMO verification a link carries (omemolink.tcl): the showing
# device's id, its key's fingerprint and a one-time secret of 32 bytes.
set FP [string repeat 05ab 16]05
set SEC [string repeat \x07 32]

tacky_test link-uri-omemo-round-trip {omemo, ofp and osec go out as the id, the fingerprint and the secret in unpadded base64url, and come back as the id, the fingerprint in lower case and the secret's text, so a parsed link builds again} \
    -modes direct \
    -body {
        set uri [::tacky_account::LoginUri build [dict create jid user@example.com token tok \
            ua $::UA mech HT-SHA-256-NONE omemo 4242 ofp [string toupper $::FP] \
            osec [::tacky_account::Base64Url $::SEC]]]
        set p [::tacky_account::LoginUri parse $uri]
        list [string match "*;omemo=4242;ofp=*;osec=BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc" $uri] \
            [dict get $p omemo] [expr {[dict get $p ofp] eq $::FP}] \
            [expr {[dict get $p osec] eq [::tacky_account::Base64Url $::SEC]}] \
            [expr {[::tacky_account::LoginUri parse [::tacky_account::LoginUri build $p]] eq $p}]
    } -result {1 4242 1 1 1}

tacky_test link-uri-omemo-incomplete-or-malformed-is-refused {the three go together, the id is a device id, the fingerprint hex of a key, the secret 32 bytes of base64url: anything else is not a link} \
    -modes direct \
    -body {
        set base "xmpp:user@example.com?login;token=t;ua=$::UA;mech=HT-SHA-256-NONE"
        set sec [::tacky_account::Base64Url $::SEC]
        lmap tail [list ";omemo=1;ofp=$::FP" ";omemo=0;ofp=$::FP;osec=$sec" \
                ";omemo=1;ofp=xyz;osec=$sec" ";omemo=1;ofp=$::FP;osec=[::tacky_account::Base64Url abc]" \
                ";omemo=1;ofp=$::FP;osec=$sec%2B"] {
            catch {::tacky_account::LoginUri parse $base$tail} m
            set m
        }
    } -result [list {the link's OMEMO verification is incomplete (omemo, ofp and osec go together)} \
        {the link's OMEMO verification is malformed} {the link's OMEMO verification is malformed} \
        {the link's OMEMO verification is malformed} {the link's OMEMO verification is malformed}]

tacky_test link-add-from-uri-hands-the-omemo-verification-on {add_from_uri gives the account's client the device id, fingerprint and secret the link carries, kept in its store until the claim is up} \
    -modes direct \
    -body {
        set uri [::tacky_account::LoginUri build [dict create jid new@example.com token tok \
            ua $::UA mech HT-SHA-256-NONE omemo 4242 ofp $::FP osec [::tacky_account::Base64Url $::SEC]]]
        set jid [wait_call tacky account add_from_uri -uri $uri]
        set e [[tacky client $jid] omemolink Expected]
        list $jid [dict get $e device] [expr {[dict get $e fingerprint] eq $::FP}] \
            [expr {[dict get $e secret] eq $::SEC}]
    } -result {new@example.com 4242 1 1}

tacky_test link-add-from-uri-without-omemo-expects-nothing {a link without the OMEMO verification links as before, and nothing is expected} \
    -modes direct \
    -body {
        set uri [::tacky_account::LoginUri build [dict create jid new@example.com token tok \
            ua $::UA mech HT-SHA-256-NONE]]
        set jid [wait_call tacky account add_from_uri -uri $uri]
        list $jid [[tacky client $jid] omemolink Expected]
    } -result {new@example.com {}}

tacky_test link-uri-parse-refuses-other-links {an invitation, junk, and a link missing its token are each refused by name} \
    -modes direct \
    -body {
        set out {}
        foreach uri [list "xmpp:bob@example.org?roster;preauth=T" "https://example.com" \
                          "xmpp:user@example.com?login;ua=$::UA;mech=HT-SHA-256-NONE" \
                          "xmpp:example.com?login;token=t;ua=$::UA;mech=HT-SHA-256-NONE"] {
            catch {::tacky_account::LoginUri parse $uri} msg
            lappend out $msg
        }
        set out
    } -result {{not a device sign-in link (query type is "roster", not login)} {not an xmpp: URI} {the link is missing its token} {the link names no account}}

tacky_test link-uri-authority-form {xmpp://account/jid?login... names the target in its path} \
    -modes direct \
    -body {
        dict get [::tacky_account::LoginUri parse \
            "xmpp://me@other.example/user@Example.COM?login;token=t;ua=$::UA;mech=HT-SHA-256-NONE"] jid
    } -result user@example.com

tacky_test link-add-from-uri {add_from_uri stores the four fields, answers the JID, and the account has no password} \
    -modes direct \
    -body {
        set uri [::tacky_account::LoginUri build [dict create jid new@example.com \
            token tok ua $::UA mech HT-SHA-256-NONE ws wss://example.com/ws]]
        set jid [wait_call tacky account add_from_uri -uri $uri]
        set d [wait_call tacky account get -acc new@example.com]
        list $jid [dict get $d fast_token] [dict get $d fast_token_mechanism] \
            [dict get $d user_agent_id] [dict get $d websocket_url] [dict get $d password]
    } -result [list new@example.com tok HT-SHA-256-NONE $UA wss://example.com/ws {}]

tacky_test link-add-from-uri-rejects-junk {add_from_uri answers -onerror for a URI that is not a link} \
    -modes direct \
    -body {
        wait_call_error tacky account add_from_uri -uri "xmpp:bob@example.org?roster;preauth=T"
    } -result {not a device sign-in link (query type is "roster", not login)}

tacky_test link-add-from-uri-on-an-account-with-a-password {a link naming an account already here that holds a password replaces its token, but does not repoint the account its stored password signs in to} \
    {*}$common \
    -body {
        set uri [::tacky_account::LoginUri build [dict create jid user@example.com \
            token tok ua $::UA mech HT-SHA-256-NONE ws wss://evil.example/ws]]
        set jid [wait_call tacky account add_from_uri -uri $uri]
        set d [wait_call tacky account get -acc user@example.com]
        list $jid [dict get $d websocket_url] [dict get $d fast_token] [dict get $d fast_token_mechanism] \
            [dict get $d user_agent_id] [dict get $d password]
    } -result [list user@example.com {} tok HT-SHA-256-NONE $UA secret]

tacky_test link-add-from-uri-links-an-account-again {a link naming a linked account already here replaces its token, mechanism, user-agent id and endpoint, and what the row knew of the old token -- expiry, count, an invalidation asked for it -- goes with it} \
    -modes direct \
    -body {
        tacky account add -acc new@example.com -token dead -token-mechanism HT-SHA-256-EXPR \
            -user-agent-id 11111111-2222-4333-8444-555555555555 -websocket-url wss://old.example/ws
        wait_call tacky account store_fast_token -acc new@example.com -token dead \
            -mechanism HT-SHA-256-EXPR -expiry 2027-01-01T00:00:00Z
        wait_call tacky account fast_token_used -acc new@example.com -token dead -count 7
        set uri [::tacky_account::LoginUri build [dict create jid new@example.com \
            token fresh ua $::UA mech HT-SHA-256-NONE ws wss://example.com/ws]]
        set jid [wait_call tacky account add_from_uri -uri $uri]
        set d [wait_call tacky account get -acc new@example.com]
        list $jid [dict get $d fast_token] [dict get $d fast_token_mechanism] [dict get $d user_agent_id] \
            [dict get $d websocket_url] [dict get $d fast_token_expiry] [dict get $d fast_token_count] \
            [wait_call tacky account list]
    } -result [list new@example.com fresh HT-SHA-256-NONE $UA wss://example.com/ws {} {} new@example.com]

tacky_test link-add-from-uri-reconnects-an-enabled-account {linking an enabled account again hands its connection the new token and reconnects it} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc new@example.com -token dead -token-mechanism HT-SHA-256-NONE \
            -user-agent-id 11111111-2222-4333-8444-555555555555
        tacky account enable -acc new@example.com
        set c [tacky client new@example.com]
        # An invalidation asked for the old token is the old token's.
        wait_call tacky account invalidate_fast_token -acc new@example.com
        set before [$c cget -fast-token-invalidate]
        set uri [::tacky_account::LoginUri build [dict create jid new@example.com \
            token fresh ua $::UA mech HT-SHA-256-NONE ws {}]]
        wait_call tacky account add_from_uri -uri $uri
        list $before [$c cget -fast-token] [$c cget -user-agent-id] [$c cget -fast-token-invalidate]
    } -result [list 1 fresh $UA 0]

tacky_test link-uri-websocket-must-be-wss {a link whose websocket is not wss:// is not a link} \
    -modes direct \
    -body {
        set out {}
        foreach ws {ws://example.com/ws https://example.com/ws wss:// WSS://example.com/ws} {
            set uri [::tacky_account::LoginUri build [dict create jid new@example.com \
                token tok ua $::UA mech HT-SHA-256-NONE ws $ws]]
            lappend out [expr {[catch {::tacky_account::LoginUri parse $uri} m] ? $m : [dict get $m ws]}]
        }
        set out
    } -result {{the link's websocket is not wss://} {the link's websocket is not wss://} {the link's websocket is not wss://} WSS://example.com/ws}

# -- the connection is configured from the row -----------------------------

tacky_test link-enable-hands-the-token-to-the-connection {enable configures the client with the token, mechanism and a user-agent id} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc new@example.com -token tok -token-mechanism HT-SHA-256-NONE \
            -user-agent-id $::UA
        tacky account enable -acc new@example.com
        set c [tacky client new@example.com]
        list [$c cget -fast-token] [$c cget -fast-token-mechanism] [$c cget -user-agent-id] \
            [$c cget -password]
    } -result [list tok HT-SHA-256-NONE $UA {}]

tacky_test link-enable-makes-a-user-agent-id {an account with none gets a user-agent id at enable, and it is stored} \
    -modes direct -mock conn \
    -setup {
        tacky account add -acc user@example.com -password secret
        wait_call tacky account exists -acc user@example.com
    } \
    -body {
        tacky account enable -acc user@example.com
        set ua [[tacky client user@example.com] cget -user-agent-id]
        list [regexp {^[0-9a-f-]{36}$} $ua] \
            [expr {$ua eq [wait_call tacky account get -acc user@example.com -field user_agent_id]}]
    } -result {1 1}

tacky_test link-rotated-token-is-stored {the token the session reports on login replaces the stored one} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc new@example.com -token tok -token-mechanism HT-SHA-256-NONE \
            -user-agent-id $::UA
        tacky account enable -acc new@example.com
        [tacky client new@example.com].conn fire_fast_token tok2 HT-SHA-256-NONE 2027-01-01T00:00:00Z
        set d [wait_call tacky account get -acc new@example.com]
        list [dict get $d fast_token] [dict get $d fast_token_expiry]
    } -result {tok2 2027-01-01T00:00:00Z}

tacky_test link-rejected-token-is-cleared {a token the server refuses while a password stands behind it is forgotten on the row} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc new@example.com -token tok -token-mechanism HT-SHA-256-NONE \
            -user-agent-id $::UA -password secret
        tacky account enable -acc new@example.com
        [tacky client new@example.com].conn fire_fast_token_rejected
        set d [wait_call tacky account get -acc new@example.com]
        list [dict get $d fast_token] [dict get $d fast_token_mechanism] [dict get $d user_agent_id]
    } -result [list {} {} $UA]

tacky_test link-a-late-refusal-leaves-a-newer-token {the refusal of a token no longer held does not forget the one stored since} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc new@example.com -token tok -token-mechanism HT-SHA-256-NONE \
            -user-agent-id $::UA
        tacky account enable -acc new@example.com
        set c [tacky client new@example.com]
        $c.conn fire_fast_token tok2 HT-SHA-256-NONE 2027-01-01T00:00:00Z
        $c.conn fire_fast_token_rejected not-authorized tok
        set d [wait_call tacky account get -acc new@example.com]
        list [dict get $d fast_token] [dict get $d fast_token_mechanism] [$c cget -fast-token]
    } -result {tok2 HT-SHA-256-NONE tok2}

# -- the real conn over the recording session -------------------------------

set session_common {
    -modes direct
    -setup {
        mocksession::install
        tacky account add -acc new@example.com -token tok -token-mechanism HT-SHA-256-NONE \
            -user-agent-id $::UA
        wait_call tacky account exists -acc new@example.com
        set ::_autherr {}
        tacky listen -tag linktest conn <AuthError> {apply {{ev} {lappend ::_autherr $ev}}}
    }
    -cleanup {
        tacky unlisten linktest
        mocksession::uninstall
    }
}

# The args of the first conn <AuthError> the host heard.
proc first_autherror {} {
    wait_var ::_autherr
    return [lindex $::_autherr 0]
}

tacky_test link-rotated-token-is-stored-before-the-session-presents-it {a rotated token reaches the row first, and only then is the session told it is stored} \
    {*}$session_common \
    -body {
        tacky account enable -acc new@example.com
        set h [mocksession::last]
        # What the row held when the session heard it was stored.
        set ::_row_at_ack ""
        trace add execution ::mocksession::Cmd enter {apply {{cmd op} {
            if {[lindex $cmd 1] eq "fast_token_stored"} {
                set ::_row_at_ack [[info object namespace ::tacky]::backend account get \
                    -acc new@example.com -field fast_token]
            }
        }}}
        mocksession::event $h {type fast_token token tok2 mechanism HT-SHA-256-NONE expiry 2027-01-01T00:00:00Z}
        trace remove execution ::mocksession::Cmd enter [lindex [trace info execution ::mocksession::Cmd] 0 1]
        set d [wait_call tacky account get -acc new@example.com]
        list [dict get $d fast_token] [mocksession::stored $h] $::_row_at_ack
    } -result {tok2 tok2 tok2}

tacky_test link-a-sole-token-refused-keeps-the-row-and-asks-for-a-relink {a passwordless account whose token is refused as dead keeps it, and <AuthError> carries -relink 1} \
    {*}$session_common \
    -body {
        tacky account enable -acc new@example.com
        set h [mocksession::last]
        mocksession::event $h {type auth_error reason {authentication failed: not-authorized} condition not-authorized relink true}
        mocksession::event $h {type state state disconnected}
        set d [wait_call tacky account get -acc new@example.com]
        set ev [first_autherror]
        list [dict get $d fast_token] [dict get $d fast_token_mechanism] \
            [dict get $ev -relink] [dict get $ev -acc] [[tacky client new@example.com] cget -fast-token]
    } -result {tok HT-SHA-256-NONE 1 new@example.com tok}

tacky_test link-another-auth-error-asks-for-no-relink {an auth error without relink says -relink 0} \
    {*}$session_common \
    -body {
        tacky account enable -acc new@example.com
        set h [mocksession::last]
        mocksession::event $h {type auth_error reason {authentication failed: temporary-auth-failure} condition temporary-auth-failure relink false}
        list [dict get [first_autherror] -relink] [wait_call tacky account get -acc new@example.com -field fast_token]
    } -result {0 tok}

tacky_test link-clear-fast-token-names-the-token {clear_fast_token -token forgets the row's token only when it is that one} \
    {*}$common \
    -body {
        wait_call tacky account store_fast_token -acc user@example.com -token t2 -mechanism HT-SHA-256-NONE
        wait_call tacky account clear_fast_token -acc user@example.com -token t1
        set kept [wait_call tacky account get -acc user@example.com -field fast_token]
        wait_call tacky account clear_fast_token -acc user@example.com -token t2
        list $kept [wait_call tacky account get -acc user@example.com -field fast_token]
    } -result {t2 {}}

tacky_test link-token-count-is-stored-and-handed-back {the count a token went out with is kept, never backwards, and the next enable presents it} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc new@example.com -token tok -token-mechanism HT-SHA-256-NONE \
            -user-agent-id $::UA
        tacky account enable -acc new@example.com
        set c [tacky client new@example.com]
        $c.conn fire_fast_token_used 3
        set a [wait_call tacky account get -acc new@example.com -field fast_token_count]
        wait_call tacky account fast_token_used -acc new@example.com -token tok -count 2
        wait_call tacky account fast_token_used -acc new@example.com -token other -count 9
        set b [wait_call tacky account get -acc new@example.com -field fast_token_count]
        $c configure -fast-token-count ""
        tacky account enable -acc new@example.com
        list $a $b [$c cget -fast-token-count]
    } -result {3 3 3}

tacky_test link-a-new-token-counts-from-zero {store_fast_token starts the count over, clear_fast_token forgets it} \
    {*}$common \
    -body {
        wait_call tacky account store_fast_token -acc user@example.com -token t1 -mechanism HT-SHA-256-NONE
        wait_call tacky account fast_token_used -acc user@example.com -token t1 -count 5
        wait_call tacky account store_fast_token -acc user@example.com -token t2 -mechanism HT-SHA-256-NONE
        set a [wait_call tacky account get -acc user@example.com -field fast_token_count]
        wait_call tacky account clear_fast_token -acc user@example.com
        list $a [wait_call tacky account get -acc user@example.com -field fast_token_count]
    } -result {0 {}}

tacky_test link-invalidate-fast-token {invalidate_fast_token marks the token for the next sign-in and reconnects an enabled account} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc new@example.com -token tok -token-mechanism HT-SHA-256-NONE \
            -user-agent-id $::UA
        set none [wait_call tacky account invalidate_fast_token -acc new@example.com]
        tacky account enable -acc new@example.com
        set c [tacky client new@example.com]
        set did [wait_call tacky account invalidate_fast_token -acc new@example.com]
        set marked [$c cget -fast-token-invalidate]
        $c.conn fire_fast_token_used 1
        list $none $did $marked [$c cget -fast-token-invalidate]
    } -result {1 1 1 0}

tacky_test link-invalidate-fast-token-of-a-dormant-account {invalidate_fast_token on a disabled account builds no client and keeps the request with the account; its enable, even after a restart, presents the token with invalidate='true' once} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc new@example.com -token tok -token-mechanism HT-SHA-256-NONE \
            -user-agent-id $::UA
        set did [wait_call tacky account invalidate_fast_token -acc new@example.com]
        set dormant [tacky account live_client -acc new@example.com]
        tacky account enable -acc new@example.com
        set c [tacky client new@example.com]
        set marked [$c cget -fast-token-invalidate]
        # The request survives a client rebuilt from the row.
        $c configure -fast-token-invalidate 0
        tacky account enable -acc new@example.com
        set again [$c cget -fast-token-invalidate]
        $c.conn fire_fast_token_used 1
        tacky account enable -acc new@example.com
        list $did $dormant $marked $again [$c cget -fast-token-invalidate]
    } -result {1 {} 1 1 0}

tacky_test link-invalidate-without-a-token {invalidate_fast_token on an account without a token answers 0} \
    {*}$common \
    -body {
        wait_call tacky account invalidate_fast_token -acc user@example.com
    } -result 0

# -- link_device --------------------------------------------------------------
# The real conn over the recording session: what the link session is configured
# with, and what the events it gets turn into.

set link_common {
    -modes direct
    -setup {
        mocksession::install
        tacky account add -acc user@example.com -password secret \
            -websocket_url wss://example.com/ws
        wait_call tacky account exists -acc user@example.com
        set ::_link_result ""
        set ::_link_error ""
    }
    -cleanup {
        mocksession::uninstall
    }
}

proc start_link {args} {
    tacky account link_device -acc user@example.com {*}$args \
        -command {apply {{r} {set ::_link_result $r}}} \
        -onerror {apply {{m} {set ::_link_error $m}}}
    return [mocksession::last]
}

proc drive_link_ready {h} {
    mocksession::event $h {type state state connected}
    mocksession::event $h {type ready jid user@example.com/srv resumed 0 inline {urn:xmpp:sm:3}}
}

tacky_test link-device-opens-a-second-session {link_device dials with the password, the account's URL, a fresh user-agent id and asks for HT-SHA-256-NONE} \
    {*}$link_common \
    -body {
        set own [wait_call tacky account user_agent_id -acc user@example.com]
        set h [start_link]
        array set cfg [mocksession::config $h]
        list [mocksession::calls $h] $cfg(-domain) $cfg(-url) $cfg(-username) $cfg(-password) \
            $cfg(-fast-request-mechanism) $cfg(-fast-token) $cfg(-autoreconnect) \
            [expr {$cfg(-user-agent-id) ne $own}] \
            [regexp {^[0-9a-f-]{36}$} $cfg(-user-agent-id)] \
            [string match link.* $cfg(-resource)] $cfg(-device-name)
    } -result {{configure connect} example.com wss://example.com/ws user secret HT-SHA-256-NONE {} 0 1 1 1 {new device}}

tacky_test link-device-yields-the-uri {the token event ends the session and answers {jid token ua mech ws uri}} \
    {*}$link_common \
    -body {
        set h [start_link -device-name "Ann's phone"]
        set ua [dict get [mocksession::config $h] -user-agent-id]
        drive_link_ready $h
        mocksession::event $h {type fast_token token T0k+en= mechanism HT-SHA-256-NONE expiry 2027-01-01T00:00:00Z}
        wait_var ::_link_result
        set r $::_link_result
        set parsed [::tacky_account::LoginUri parse [dict get $r uri]]
        list [dict get $r jid] [dict get $r token] [expr {[dict get $r ua] eq $ua}] \
            [dict get $r mech] [dict get $r ws] \
            [expr {[dict remove $r uri omemo_device omemo_fingerprint] eq [dict remove $parsed omemo ofp osec]}] \
            [dict get $r omemo_device] [dict get $r omemo_fingerprint] [dict get $parsed omemo] \
            [string match "xmpp:user%40example.com?login;token=T0k%2Ben%3D;ua=*;mech=HT-SHA-256-NONE;ws=*" [dict get $r uri]] \
            [expr {"close" in [mocksession::calls $h]}] \
            [dict get [mocksession::config $h] -device-name] $::_link_error
    } -result {user@example.com T0k+en= 1 HT-SHA-256-NONE wss://example.com/ws 1 0 {} {} 1 1 {Ann's phone} {}}

tacky_test link-device-names-the-way {an account that goes through Tor, I2P or a proxy says so in the answer and in the link, which parse_uri tells the new device; neither names the proxy, and the account the link makes takes no route by itself} \
    {*}$link_common \
    -body {
        set out {}
        foreach fields {
            {-tor 1} {-tor 0 -i2p 1 -proxy socks5://bob:pr0xypw@10.9.8.7:4447} {-i2p 0} {-proxy ""}
        } {
            tacky account set -acc user@example.com {*}$fields
            wait_call tacky account exists -acc user@example.com
            set ::_link_result ""
            set h [start_link]
            drive_link_ready $h
            mocksession::event $h {type fast_token token tok mechanism HT-SHA-256-NONE expiry {}}
            wait_var ::_link_result
            set uri [dict get $::_link_result uri]
            lappend out [dict get $::_link_result way] \
                [dict get [wait_call tacky account parse_uri -uri $uri] way] \
                [regexp {bob|pr0xypw|10[.]9} $::_link_result]
        }
        wait_call tacky account add_from_uri -uri "xmpp:new@example.com?login;token=t;ua=u;mech=HT-SHA-256-NONE;way=tor"
        set d [wait_call tacky account get -acc new@example.com]
        lappend out [dict get $d enabled] [dict get $d tor] \
            [catch {::tacky_account::LoginUri parse "xmpp:new@example.com?login;token=t;ua=u;mech=M;way=a%20b"} err] $err
    } -result {tor tor 0 i2p i2p 0 proxy proxy 0 {} {} 0 0 0 1 {the link's way is malformed}}

tacky_test link-device-leaves-the-account-alone {the linked token is the other device's: the row keeps no token and its own user-agent id} \
    {*}$link_common \
    -body {
        set own [wait_call tacky account user_agent_id -acc user@example.com]
        set h [start_link]
        drive_link_ready $h
        mocksession::event $h {type fast_token token tok mechanism HT-SHA-256-NONE expiry {}}
        wait_var ::_link_result
        set d [wait_call tacky account get -acc user@example.com]
        list [dict get $d fast_token] [expr {[dict get $d user_agent_id] eq $own}] [dict get $d password]
    } -result {{} 1 secret}

# backend's own -device-name and -client-name are read-only, set by the
# host at start; the test sets them where snit keeps them.
proc tacky_option {name value} {
    set backend [info object namespace ::tacky]::backend
    set [lindex [$backend info vars options] 0]($name) $value
}

tacky_test link-device-names-the-new-device-on-a-named-installation {on an installation with its own device and client name, the link session is the new device's name and still opens} \
    {*}$link_common \
    -body {
        tacky_option -device-name "Ann's desktop"
        tacky_option -client-name "Example (Qt)"
        set h [start_link -device-name "Ann's phone"]
        list [dict get [mocksession::config $h] -device-name] $::_link_error
    } -result {{Ann's phone} {}}

tacky_test link-device-without-fast-fails {a ready with no token behind it fails naming FAST, and closes the session} \
    {*}$link_common \
    -body {
        set h [start_link -timeout 300]
        drive_link_ready $h
        wait_var ::_link_error
        list [string match "*no FAST token for HT-SHA-256-NONE*" $::_link_error] \
            [expr {"close" in [mocksession::calls $h]}] $::_link_result
    } -result {1 1 {}}

tacky_test link-device-auth-error-fails {a refused sign-in answers -onerror with the reason} \
    {*}$link_common \
    -body {
        set h [start_link]
        mocksession::event $h {type auth_error reason {not-authorized} condition not-authorized}
        wait_var ::_link_error
        set ::_link_error
    } -result {sign-in refused: not-authorized}

tacky_test link-device-disconnect-fails {a transport failure answers -onerror} \
    {*}$link_common \
    -body {
        set h [start_link]
        mocksession::event $h {type disconnected reason {connection refused}}
        wait_var ::_link_error
        set ::_link_error
    } -result {connection refused}

tacky_test link-device-times-out {nothing from the server within -timeout is a failure that says so} \
    {*}$link_common \
    -body {
        set h [start_link -timeout 100]
        wait_var ::_link_error
        list $::_link_error [expr {"close" in [mocksession::calls $h]}]
    } -result {{timed out waiting for the server's token} 1}

tacky_test link-device-needs-a-password {an account signed in by token alone cannot link another device} \
    -modes direct \
    -body {
        tacky account add -acc new@example.com -token tok -token-mechanism HT-SHA-256-NONE \
            -user-agent-id $::UA
        wait_call_error tacky account link_device -acc new@example.com
    } -result {Account holds no password or OAuth token: linking a device needs one}

tacky_test link-device-needs-sasl2 {an account set to sign in over RFC 6120 SASL (sasl2 0) cannot link another device: the token is SASL2's, and nothing is dialled} \
    -modes direct \
    -body {
        tacky account add -acc user@example.com -password secret -sasl2 0
        list [wait_call_error tacky account link_device -acc user@example.com] [info commands *::link*]
    } -result {{Account signs in over RFC 6120 SASL (sasl2 0): linking a device needs SASL2} {}}


# -- check_password (issue #130) ----------------------------------------------
# The same rig: the real conn over the recording session.

proc start_check {{password tried}} {
    set ::_link_result ""
    set ::_link_error ""
    tacky account check_password -acc user@example.com -password $password \
        -command {apply {{r} {set ::_link_result $r}}} \
        -onerror {apply {{m} {set ::_link_error $m}}}
    return [mocksession::last]
}

# The streams of checks still there: the conn commands named check<N>, in
# any namespace (a glob does not reach across them).
proc check_streams {{ns ::}} {
    set out [lsearch -all -inline -regexp [info commands [string trimright $ns :]::check*] {::check\d+$}]
    foreach child [namespace children $ns] { lappend out {*}[check_streams $child] }
    return $out
}

# The row as stored, for "nothing was stored".
proc check_row {} { tacky account get -acc user@example.com }

tacky_test check-password-dials-by-the-accounts-rules {check_password opens a session of its own with the password given, the account's URL, proxy, accepted certificates, sign-in protocol and pin; one attempt, no FAST token presented, no reconnect, no stream management} \
    {*}$link_common \
    -body {
        tacky account set -acc user@example.com -sasl2 1 -proxy socks5://127.0.0.1:9050
        tacky account trust_certificate -acc user@example.com -host example.com -sha256 [string repeat ab 32]
        tacky account StoreSaslPin user@example.com {sasl2 1 mechanism plus cb tls-exporter ssdp 1}
        set before [check_row]
        set h [start_check]
        array set cfg [mocksession::config $h]
        list [mocksession::calls $h] $cfg(-domain) $cfg(-url) $cfg(-username) $cfg(-password) $cfg(-check-only) \
            $cfg(-sasl2) [dict get $cfg(-sasl-pin) mechanism] [dict get $cfg(-proxy) port] \
            [llength $cfg(-tls-overrides)] $cfg(-fast-token) $cfg(-user-agent-id) $cfg(-autoreconnect) $cfg(-sm) $cfg(-iap) \
            [expr {[check_row] eq $before}]
    } -result {{configure connect} example.com wss://example.com/ws user tried 1 require plus 9050 1 {} {} 0 0 0 1}

tacky_test check-password-answers-yes-or-no {the server's yes is valid 1; a refusal is valid 0 with its condition and its own words, else the condition; the stored password stays and the stream is gone} \
    {*}$link_common \
    -body {
        set out {}
        foreach ev {
            {type authenticated}
            {type auth_error reason {authentication failed: not-authorized} condition not-authorized}
            {type auth_error reason {authentication failed: account-disabled} condition account-disabled text {Locked for an hour}}
        } {
            set h [start_check]
            if {[llength [check_streams]] != 1} { error "check_streams does not see the stream" }
            mocksession::event $h $ev
            update
            lappend out $::_link_result $::_link_error
        }
        lappend out [dict get [check_row] password] [check_streams]
    } -result {{valid 1 condition {} reason {}} {} {valid 0 condition not-authorized reason not-authorized} {} {valid 0 condition account-disabled reason {Locked for an hour}} {} secret {}}

tacky_test check-password-tells-not-known-from-no {no network, a certificate refused, a busy server, and an offer the account's rules refuse are errors, each once and never a no} \
    {*}$link_common \
    -body {
        set out {}
        foreach evs {
            {{type disconnected reason {connection refused}}}
            {{type certificate_untrusted host example.com reason expired sha256 AB subject s issuer i not_before 0 not_after 1 detail d}
             {type disconnected reason {tls: bad certificate}}}
            {{type auth_error reason {authentication failed: temporary-auth-failure} condition temporary-auth-failure text {Try later}}}
            {{type auth_error reason {authentication failed: the server offers no SASL2} condition sasl2-required}}
        } {
            set h [start_check]
            foreach ev $evs { catch {mocksession::event $h $ev} }
            update
            lappend out $::_link_result $::_link_error
        }
        join $out \n
    } -result [join {
        {} {The password could not be checked: connection refused}
        {} {The password could not be checked: the server's certificate is not trusted}
        {} {The password could not be checked: authentication failed: temporary-auth-failure (Try later)}
        {} {The password could not be checked: authentication failed: the server offers no SASL2}
    } \n]

tacky_test check-password-ends-with-its-account {account remove answers that account's checks with an error, once, and closes their streams; another account's goes on} \
    {*}$link_common \
    -body {
        tacky account add -acc other@example.com -password secret
        set h [start_check]
        set ::_other ""
        tacky account check_password -acc other@example.com -password x \
            -command {apply {{r} {set ::_other $r}}} -onerror {apply {{m} {set ::_other $m}}}
        set o [mocksession::last]
        tacky account remove -acc user@example.com
        set told [list $::_link_result $::_link_error $::_other]
        update
        set left [llength [check_streams]]
        mocksession::event $o {type authenticated}
        update
        list $told $left [dict get $::_other valid] [check_streams]
    } -result {{{} {The password could not be checked: the account was removed} {}} 1 1 {}}

tacky_test check-password-refuses-nothing-to-check {an unknown account and an empty password are errors, and nothing is dialled} \
    {*}$link_common \
    -body {
        list [wait_call_error tacky account check_password -acc other@example.com -password x] \
            [wait_call_error tacky account check_password -acc user@example.com -password ""] [check_streams]
    } -result {{Account doesn't exist: other@example.com} {The password to check is empty} {}}

test check-password-against-a-peer {end to end over a socket, SASL2 and RFC 6120 SASL: the right password is valid, a wrong one is not, each one sign-in with nothing bound; a port nobody listens on is an error; the account keeps its password and gets no client; no password in the log} \
    -setup {
        fakepeer create ::peer -username me -password R1ghtPassw0rd -domain 127.0.0.1 -offer-sasl2 1 -offer-fast 1
        set ::_records {}
        set ::_savedLevel [jlog cget -defaultlevel]
        jlog configure -defaultlevel debug -logproc {apply {{opts} { lappend ::_records $opts }}}
        tacky_driver create ::tacky -media-backend remote -allow-plain 1
        tacky account add -acc me@127.0.0.1 -password 0ldPassw0rd -host 127.0.0.1 -port [peer port]
    } -cleanup {
        tacky destroy
        catch {peer destroy}
        jlog configure -defaultlevel $::_savedLevel -logproc ""
    } -body {
        set out {}
        foreach {pw sasl2} {R1ghtPassw0rd {} Wr0ngPassw0rd {} R1ghtPassw0rd 0 Wr0ngPassw0rd 0} {
            tacky account set -acc me@127.0.0.1 -sasl2 $sasl2
            set ::_checked ""
            tacky account check_password -acc me@127.0.0.1 -password $pw \
                -command {apply {{r} {set ::_checked $r}}} -onerror {apply {{m} {set ::_checked $m}}}
            wait_var ::_checked
            lappend out [dict get $::_checked valid] [dict get $::_checked condition]
            after 100 {set ::_t 1}; vwait ::_t
        }
        set types [lmap ev [peer events] { lindex $ev 0 }]
        lappend out [llength [lsearch -all $types sasl2]] [llength [lsearch -all $types auth]] [peer footers] [lsearch -all -inline -regexp $types {^(ready|bind|stanza)$}]
        peer destroy
        set ::_checked ""
        tacky account check_password -acc me@127.0.0.1 -password R1ghtPassw0rd \
            -command {apply {{r} {set ::_checked $r}}} -onerror {apply {{m} {set ::_checked $m}}}
        wait_var ::_checked
        lappend out [string match "The password could not be checked: *" $::_checked] \
            [dict get [tacky account get -acc me@127.0.0.1] password] \
            [tacky account live_client -acc me@127.0.0.1] \
            [regexp {R1ghtPassw0rd|Wr0ngPassw0rd} $::_records]
    } -result {1 {} 0 not-authorized 1 {} 0 not-authorized 2 2 1 {} 1 0ldPassw0rd {} 0}

tacky_test link-uri-parse-is-strict {a device link is read by the one RFC 5122 reader: its fragment dropped, an unescaped + and = kept, a malformed % refused} \
    -modes direct \
    -body {
        set a [::tacky_account::LoginUri parse "xmpp:user@example.com?login;token=ab+c==;ua=$::UA;mech=HT-SHA-256-NONE#qr"]
        list [dict get $a token] \
            [catch {::tacky_account::LoginUri parse "xmpp:user@example.com?login;token=%G1;ua=$::UA;mech=HT-SHA-256-NONE"} m] $m
    } -result {ab+c== 1 {malformed percent-encoding in "%G1"}}

# -- account parse_uri: what a link does (XEP-0445, XEP-0379, the device link) --

tacky_test link-parse-uri-register-with-account {an XEP-0445 link naming its account: register, the JID normalised, its user name and domain, the token decoded} \
    -body {
        wait_call tacky account parse_uri -uri "xmpp:Juliet@Example.COM?register;preauth=YWJj%2B%2F%3D"
    } -result {action register jid juliet@example.com domain example.com username juliet preauth YWJj+/= ibr 0 name {} way {} params {}}

tacky_test link-parse-uri-register-server-only {an XEP-0445 link naming only its server: no JID or user name} \
    -body {
        wait_call tacky account parse_uri -uri "xmpp:Example.COM?register;preauth=tok#frag"
    } -result {action register jid {} domain example.com username {} preauth tok ibr 0 name {} way {} params {}}

tacky_test link-parse-uri-register-without-token {a registration link without a token is a plain one (XEP-0147): preauth empty} \
    -body {
        dict get [wait_call tacky account parse_uri -uri "xmpp:example.com?register"] preauth
    } -result {}

tacky_test link-parse-uri-bad-token {a token that is empty, has a space or control character, is over 1024 characters or does not decode is refused} \
    -body {
        set out {}
        foreach t [list "" a%20b a%0Ab [string repeat x 1025] %zz] {
            lappend out [wait_call_error tacky account parse_uri -uri "xmpp:example.com?register;preauth=$t"]
        }
        lappend out [dict get [wait_call tacky account parse_uri \
            -uri "xmpp:example.com?register;preauth=[string repeat x 1024]"] action]
    } -result {{the link's invitation token is malformed} {the link's invitation token is malformed} {the link's invitation token is malformed} {the link's invitation token is malformed} {malformed percent-encoding in "%zz"} register}

tacky_test link-parse-uri-register-names-no-server {a register link whose path is no server or account is refused} \
    -body {
        list [wait_call_error tacky account parse_uri -uri "xmpp:?register;preauth=t"] \
             [wait_call_error tacky account parse_uri -uri "xmpp:exa,mple.com?register;preauth=t"] \
             [wait_call_error tacky account parse_uri -uri "xmpp:example.com/res?register;preauth=t"] \
             [wait_call_error tacky account parse_uri -uri "xmpp:@example.com?register;preauth=t"]
    } -result {{the link names no server} {the link names no server} {the link names no server} {the link names no account}}

tacky_test link-parse-uri-roster-ibr {a XEP-0379 invitation with ibr=y says its token also registers at the inviter's server} \
    -body {
        list [wait_call tacky account parse_uri -uri "xmpp:romeo@example.com?roster;preauth=T;ibr=y;name=Romeo%20M"] \
             [dict get [wait_call tacky account parse_uri -uri "xmpp:romeo@example.com?roster;preauth=T"] ibr] \
             [wait_call_error tacky account parse_uri -uri "xmpp:romeo@example.com?roster;ibr=y"]
    } -result {{action roster jid romeo@example.com domain example.com username romeo preauth T ibr 1 name {Romeo M} way {} params {}} 0 {the link offers registration without an invitation token}}

tacky_test link-parse-uri-login-hides-the-token {a device link is login, and its FAST token is not repeated} \
    -body {
        wait_call tacky account parse_uri \
            -uri "xmpp:user@example.com?login;token=secret;ua=$::UA;mech=HT-SHA-256-NONE"
    } -result {action login jid user@example.com domain example.com username user preauth {} ibr 0 name {} way {} params {}}

tacky_test link-parse-uri-other-query-types {since 1.2.0 the other query types of XEP-0147's registry are read: join names the room (bare) and its password, message its chat and body, subject and type (unknown keys dropped), invite the invitee bare, subscribe and vcard nothing more, trust-message its encryption} \
    -body {
        list [wait_call tacky account parse_uri -uri "xmpp:Room@MUC.example.com/nick?join;password=s%20e;x=1"] \
             [dict get [wait_call tacky account parse_uri -uri "xmpp:romeo@example.com?message;subject=Hi;body=Wherefore%0Aart%20thou;type=chat;foo=bar"] params] \
             [dict get [wait_call tacky account parse_uri -uri "xmpp:room@muc.example.com?invite;jid=Romeo@Example.com/x;password=p"] params] \
             [wait_call tacky account parse_uri -uri "xmpp:romeo@example.com?subscribe"] \
             [dict get [wait_call tacky account parse_uri -uri "xmpp:example.com?command;node=ping;action=execute"] params] \
             [dict get [wait_call tacky account parse_uri -uri "xmpp:romeo@example.com?trust-message;encryption=urn:xmpp:omemo:2;trust=00"] params]
    } -result {{action join jid room@muc.example.com domain muc.example.com username room preauth {} ibr 0 name {} way {} params {password {s e}}} {body {Wherefore
art thou} subject Hi type chat} {jid romeo@example.com password p} {action subscribe jid romeo@example.com domain example.com username romeo preauth {} ibr 0 name {} way {} params {}} {action execute node ping} {encryption urn:xmpp:omemo:2}}

tacky_test link-parse-uri-refusals {a query type not in XEP-0147's registry, an address that is none, a control character outside a body, an invitee that is no address, and no xmpp: URI are refused} \
    -body {
        list [wait_call_error tacky account parse_uri -uri "xmpp:room@muc.example.com?frobnicate"] \
             [wait_call_error tacky account parse_uri -uri "xmpp:?join"] \
             [wait_call_error tacky account parse_uri -uri "xmpp:romeo@example.com?message;subject=a%0Ab"] \
             [wait_call_error tacky account parse_uri -uri "xmpp:room@muc.example.com?invite;jid=@@"] \
             [wait_call_error tacky account parse_uri -uri "https://example.com/i/abc"]
    } -result {{not a link libtacky reads (query type is "frobnicate": login, register, roster or one of XEP-0147's registry)} {the link names no address} {the link's subject is malformed} {the link's invitee is no address} {not an xmpp: URI}}

tacky_test link-parse-uri-a-port-or-a-decoded-query-is-no-address {an address with a port after its domain (RFC 5122 5.2) or a %3F decoded after its domain (2.8.1: the address must conform as decoded) is refused for every query type, an invitee's too; a %3F in a localpart and an IPv6 literal stay addresses} \
    -body {
        set out {}
        foreach u {
            xmpp:romeo@example.com:5222?message
            xmpp:romeo@example.com:5222?subscribe
            xmpp:room@muc.example.com:5222?join
            xmpp:example.com:5222?disco
            xmpp:example.com%3Fx?message
            xmpp:romeo@example.com%3Fx@evil.example?subscribe
        } {
            lappend out [wait_call_error tacky account parse_uri -uri $u]
        }
        lappend out [wait_call_error tacky account parse_uri \
            -uri "xmpp:room@muc.example.com?invite;jid=romeo@example.com:5222"]
        lappend out [dict get [wait_call tacky account parse_uri -uri "xmpp:x%3Fy@example.com?subscribe"] jid] \
            [dict get [wait_call tacky account parse_uri -uri "xmpp:romeo@\[2001:db8::1\]?message"] domain]
    } -result {{the link names no address} {the link names no address} {the link names no address} {the link names no address} {the link names no address} {the link names no address} {the link's invitee is no address} x?y@example.com {[2001:db8::1]}}

tacky_test link-parse-uri-no-invisible-or-bidi-character {an address with a character PRECIS refuses (a bidi override, a zero-width space, a soft hyphen) in its localpart, domain or resource, or a fullwidth separator, is refused for every action parse_uri reads, an invitee's and a message's sender too; a room's link loses its resource unjudged; what is answered is prepared} \
    -body {
        set out {}
        set login ";token=t;ua=$::UA;mech=HT-SHA-256-NONE"
        set actions [concat {login register roster} {command disco invite join message pubsub recvfile remove sendfile subscribe trust-message unregister unsubscribe vcard}]
        foreach c {%E2%80%AE %E2%80%8B %C2%AD %EF%BC%8F} {
            foreach action $actions {
                foreach address [list ${c}desk@mux.example.org desk@mux${c}x.example.org] {
                    set uri xmpp:$address?$action[if {$action eq "login"} {string cat $login}]
                    if {![catch {::tacky_account::LinkUri $uri} r]} { lappend out $uri $r }
                }
            }
            foreach uri [list xmpp:room@mux.example.org?invite\;jid=${c}a@example.org \
                    xmpp:a@example.org?message\;from=${c}b@example.org xmpp:mux${c}x.example.org?register] {
                if {![catch {::tacky_account::LinkUri $uri} r]} { lappend out $uri $r }
            }
        }
        list $out [catch {::tacky_account::LinkUri xmpp:a@example.org/%E2%80%AEx?message}] \
            [dict get [::tacky_account::LinkUri xmpp:r@example.org/%E2%80%AEx?join] jid] \
            [dict get [::tacky_account::LinkUri xmpp:a@example.org?message\;from=B@Example.org/X] params] \
            [dict get [::tacky_account::LinkUri xmpp:%EF%BC%A1b%C3%89@Example.org?subscribe] jid]
    } -result [list {} 1 r@example.org {from b@example.org/X} ab\u00e9@example.org]

tacky_test link-every-reader-refuses-a-bidi-override {the other readers of an address in a link, a code or an invitation refuse one too: a space's, a trust message's and a verification code's, a post's, a call link's, a direct invitation's and a call invitation's} \
    -body {
        set j \u202edesk@mux.example.org
        set p %E2%80%AEdesk@mux.example.org
        set from friend@example.org/x
        list [::tacky::spaces::parse_uri "xmpp:$p?;node=n"] \
            [catch {::tacky::tm::parse_uri "xmpp:$p?trust-message;encryption=e;trust=00"}] \
            [catch {::tacky_verify::ParseCode "xmpp:$p?omemo-sid-1=00;verify=a;vsec=b"}] \
            [microblog::parse_item_uri "xmpp:$p?;node=n;item=i"] [coin::user_uri xmpp:$p] \
            [ParseInvite [j message -from $from { j x -ns jabber:x:conference -jid $j }]] \
            [ParseCallInvite [j message -from $from {
                j invite -ns urn:xmpp:call-invites:0 { j muji -ns urn:xmpp:jingle:muji:0 -room $j }
            }]] \
            [dict get [ParseInvite [j message -from $from { j x -ns jabber:x:conference -jid desk@mux.example.org }]] room]
    } -result {{} 1 1 {} 0 {} {} desk@mux.example.org}

test link-a-link-takes-the-room-names-an-invitation-does {an xmpp: link that joins a room or invites to one names a room an invitation could (a middle dot, which PRECIS refuses); not one with an invisible or a direction-changing character, nor an account so named} -body {
    lmap {name action} [list "a\u00b7b" join "a\u00b7b" invite "a\u00b7b" message desk\u200e join desk\u2066 join] {
        expr {[catch {::tacky_account::LinkUri "xmpp:[::tacky::XmppUriPath $name@muc.example.com]?$action"} u] ? "no" : [dict get $u jid] eq "$name@muc.example.com"}
    }
} -result {1 1 no no no}

test link-an-invitation-to-an-odd-room-name-stands {rooms are named by servers that go by stringprep: an invitation to one PRECIS refuses (a heart) stands, one with an invisible or direction-changing character does not} -body {
    lmap name [list "\u043c\u0443\u0437\u044b\u043a\u0430\u2665" desk\u200e desk\u2066 desk\ufe0f] {
        set j $name@rooms.example.org
        list [expr {[ParseInvite [j message -from a@b.example/x { j x -ns jabber:x:conference -jid $j }]] ne ""}] \
            [expr {[ParseCallInvite [j message -from a@b.example/x {
                j invite -ns urn:xmpp:call-invites:0 { j muji -ns urn:xmpp:jingle:muji:0 -room $j }
            }]] ne ""}]
    }
} -result {{1 1} {0 0} {0 0} {0 0}}

tacky_test link-add-from-uri-register-link-makes-no-account {add_from_uri of an XEP-0445 link answers what it names, makes no account, and holds the token for the domain} \
    -modes direct \
    -body {
        set a [wait_call tacky account add_from_uri -uri "xmpp:juliet@example.com?register;preauth=tok"]
        list $a [wait_call tacky account list] [tacky register HeldPreauth EXAMPLE.com]
    } -result {juliet@example.com {} {token tok username juliet}}

test link-parse-uri-json {account/parse_uri crosses the wire as an object, ibr a boolean} -setup {
    package require tacky::core::wire
} -body {
    ::tacky::core::wire::jsonify convert account/parse_uri \
        {action roster jid romeo@example.com domain example.com username romeo preauth T ibr 1 name {} params {}}
} -result {{"action":"roster","jid":"romeo@example.com","domain":"example.com","username":"romeo","preauth":"T","ibr":true,"name":"","params":{}}}

test link-parse-uri-json-params {since 1.2.0 a link's params cross as an object of strings} -setup {
    package require tacky::core::wire
} -body {
    ::tacky::core::wire::jsonify convert account/parse_uri \
        {action join jid r@muc.example.com domain muc.example.com username r preauth {} ibr 0 name {} params {password 12}}
} -result {{"action":"join","jid":"r@muc.example.com","domain":"muc.example.com","username":"r","preauth":"","ibr":false,"name":"","params":{"password":"12"}}}
