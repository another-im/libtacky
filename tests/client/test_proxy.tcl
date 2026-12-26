# An account's proxy and Tor (proxy.tcl, account.tcl): what is stored and
# refused, the route every connection is handed -- Tor's own login per
# account among it -- the session's dial dict, and what a proxy rules out:
# calls and group calls (their ICE goes around it) and a direct transfer's
# data channel (IBB stays, inside the stream).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc

set common {
    -setup {
        tacky account add -acc user@example.com
        wait_call tacky account exists -acc user@example.com
    }
}

# -- the URL -------------------------------------------------------------------

test proxy-parse-reads-a-url-and-its-login {a socks5 URL, its login and an IPv6 host in brackets} -body {
    list [::tacky::xmpp::proxy::parse socks5://127.0.0.1:9050] \
        [::tacky::xmpp::proxy::parse socks5://alice:s3:cret@proxy.example:1080] \
        [::tacky::xmpp::proxy::parse {socks5://[2001:db8::1]:1080}] \
        [::tacky::xmpp::proxy::parse ""]
} -result {{host 127.0.0.1 port 9050 username {} password {}} {host proxy.example port 1080 username alice password s3:cret} {host 2001:db8::1 port 1080 username {} password {}} {}}

test proxy-parse-refuses-what-is-not-one {another scheme, no port, a port out of range, no host} -body {
    lmap url {http://127.0.0.1:8080 socks5://127.0.0.1 socks5://127.0.0.1:0 socks5://127.0.0.1:70000
              socks5://:1080 {socks5://[::1:1080}} {
        catch {::tacky::xmpp::proxy::parse $url} err
        set err
    }
} -result {{Invalid proxy: it must start with socks5://} {Invalid proxy: no port} {Invalid proxy: the port must be 1 to 65535} {Invalid proxy: the port must be 1 to 65535} {Invalid proxy: no host} {Invalid proxy: an unterminated IPv6 address}}

test proxy-endpoint-shows-no-login {the endpoint to show leaves the login out and brackets an IPv6 host} -body {
    list [::tacky::xmpp::proxy::endpoint socks5://alice:secret@proxy.example:1080] \
        [::tacky::xmpp::proxy::endpoint {socks5://[2001:db8::1]:1080}] \
        [::tacky::xmpp::proxy::endpoint ""]
} -result {proxy.example:1080 {[2001:db8::1]:1080} {}}

# -- Tor -----------------------------------------------------------------------

test proxy-tor-defaults-to-9050-with-a-login-per-account {Tor with no proxy is 127.0.0.1:9050, each account on a login of its own, kept for the process} -body {
    set a [::tacky::xmpp::proxy::route "" 1 a@example.com]
    set a2 [::tacky::xmpp::proxy::route "" 1 a@example.com]
    set b [::tacky::xmpp::proxy::route "" 1 b@example.com]
    list [dict get $a host] [dict get $a port] [expr {$a eq $a2}] \
        [expr {[dict get $a username] ne [dict get $b username]}] \
        [regexp {^[0-9a-f]{32}$} [dict get $a username]] \
        [expr {[string first example [dict get $a username]] < 0}]
} -result {127.0.0.1 9050 1 1 1 1}

test proxy-tor-at-a-proxy-keeps-its-login {Tor at a proxy that names a login uses it as given; at one without, gets one} -body {
    set given [::tacky::xmpp::proxy::route socks5://shared:pw@tor.lan:9150 1 a@example.com]
    set made [::tacky::xmpp::proxy::route socks5://tor.lan:9150 1 a@example.com]
    list [dict get $given username] [dict get $given password] \
        [dict get $made host] [dict get $made port] [expr {[dict get $made username] ne ""}]
} -result {shared pw tor.lan 9150 1}

test proxy-without-tor-is-the-proxy-as-it-is {a proxy without Tor goes as given: no login made} -body {
    ::tacky::xmpp::proxy::route socks5://proxy.example:1080 0 a@example.com
} -result {host proxy.example port 1080 username {} password {}}

# -- I2P -----------------------------------------------------------------------

test proxy-i2p-defaults-to-4447-with-no-login {I2P with no proxy is 127.0.0.1:4447, and no login is made up for it} -body {
    ::tacky::xmpp::proxy::route "" 0 a@example.com 1
} -result {host 127.0.0.1 port 4447 username {} password {}}

test proxy-i2p-at-a-proxy-goes-as-given {I2P at a proxy goes there as given: a login it names is kept, none is made} -body {
    list [::tacky::xmpp::proxy::route socks5://u:p@i2p.lan:4448 0 a@example.com 1] \
        [::tacky::xmpp::proxy::route socks5://i2p.lan:4448 0 a@example.com 1]
} -result {{host i2p.lan port 4448 username u password p} {host i2p.lan port 4448 username {} password {}}}

test proxy-tor-makes-a-login-and-i2p-does-not {at the same proxy, Tor is given a login and I2P is not; without either the route is unchanged by the new argument} -body {
    set t [::tacky::xmpp::proxy::route socks5://127.0.0.1:1080 1 a@example.com 0]
    set i [::tacky::xmpp::proxy::route socks5://127.0.0.1:1080 0 a@example.com 1]
    list [expr {[dict get $t username] ne ""}] [dict get $i username] [dict get $i password] \
        [::tacky::xmpp::proxy::route "" 0 a@example.com 0] \
        [::tacky::xmpp::proxy::route "" 0 a@example.com]
} -result {1 {} {} {} {}}


tacky_test account-proxy-is-stored-and-read-back {proxy and tor are stored, and get answers them} \
    {*}$common \
    -body {
        tacky account set -acc user@example.com -proxy socks5://127.0.0.1:1080 -tor 1
        list [wait_call tacky account get -acc user@example.com -field proxy] \
            [wait_call tacky account get -acc user@example.com -field tor] \
            [dict get [wait_call tacky account get -acc user@example.com] tor]
    } -result {socks5://127.0.0.1:1080 1 1}

tacky_test account-proxy-off-by-default {a new account dials directly} \
    {*}$common \
    -body {
        set d [wait_call tacky account get -acc user@example.com]
        list [dict get $d proxy] [dict get $d tor]
    } -result {{} 0}

tacky_test account-proxy-bad-values-are-refused {a proxy that is not one, and a tor that is no boolean, are refused and nothing is written} \
    {*}$common \
    -body {
        list [wait_call_error tacky account set -acc user@example.com -proxy http://127.0.0.1:8080] \
            [wait_call_error tacky account set -acc user@example.com -tor maybe] \
            [wait_call_error tacky account add -acc other@example.com -proxy socks5://nohost] \
            [wait_call tacky account exists -acc other@example.com] \
            [wait_call tacky account get -acc user@example.com -field proxy]
    } -result {{Invalid proxy: it must start with socks5://} {Invalid tor: maybe (0 or 1)} {Invalid proxy: no port} 0 {}}

tacky_test account-proxy-reaches-the-conn {the account's route is the conn's -proxy, Tor's login made for it} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -proxy socks5://u:p@proxy.example:1080
        tacky account add -acc tor@example.com -tor 1
        set p [[tacky client user@example.com] cget -proxy]
        set t [[tacky client tor@example.com] cget -proxy]
        list $p [dict get $t host] [dict get $t port] [expr {[dict get $t username] ne ""}]
    } -result {{host proxy.example port 1080 username u password p} 127.0.0.1 9050 1}

tacky_test account-proxy-change-reaches-a-live-client {a route set or cleared on a built client reaches it at once} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com
        set c [tacky client user@example.com]
        set before [$c cget -proxy]
        tacky account set -acc user@example.com -proxy socks5://127.0.0.1:1080
        set during [$c cget -proxy]
        tacky account set -acc user@example.com -proxy ""
        list $before $during [$c cget -proxy]
    } -result {{} {host 127.0.0.1 port 1080 username {} password {}} {}}

tacky_test account-proxy-enable-in-the-same-write-dials-through-it {an add or a set that enables the account and names its route dials once, through the route} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -proxy socks5://127.0.0.1:1080 -enabled 1
        set a [[tacky client user@example.com] conn get_connect_routes]
        tacky account add -acc tor@example.com
        tacky account set -acc tor@example.com -tor 1 -enabled 1
        set t [[tacky client tor@example.com] conn get_connect_routes]
        list $a [llength $t] [dict get [lindex $t 0] port]
    } -result {{{host 127.0.0.1 port 1080 username {} password {}}} 1 9050}

tacky_test account-proxy-enabled-again-with-a-route-dials-once {set -enabled 1 with a new route on an enabled account restarts it once, not twice} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -enabled 1
        set c [tacky client user@example.com]
        $c.conn fire_state connected
        tacky account set -acc user@example.com -enabled 1 -proxy socks5://127.0.0.1:1080
        $c.conn get_connect_routes
    } -result {{} {host 127.0.0.1 port 1080 username {} password {}}}

tacky_test account-proxy-set-ends-the-calls-under-way {a route set on an account in a call ends the call, whose media would go around the proxy, before the restart} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc user@example.com -enabled 1
        set c [tacky client user@example.com]
        set sid [$c calls start -to peer@example.com]
        $c.conn clear
        tacky account set -acc user@example.com -proxy socks5://127.0.0.1:1080
        set sent [lmap w [$c.conn get_written] {
            xsearch $w retract -ns urn:xmpp:jingle-message:0 -get @id
        }]
        list [expr {$sid in $sent}] [$c.conn get_connects]
    } -result {1 2}

tacky_test account-proxy-set-ends-the-data-channel-transfers {a route set on an account sending a file over a data channel ends that transfer connectivity-error, whose ICE would go around the proxy, and the row goes on by upload} \
    -modes direct -mock conn \
    -setup {
        set ::saved_caps $::tacky::media::Caps
        dict set ::tacky::media::Caps dataChannel 1
        # direct transfer is opt-in since 1.1.0-rc3
        tacky setting set -key file_transfer_p2p -value 1
    } -body {
        tacky account add -acc user@example.com -enabled 1
        set c [tacky client user@example.com]
        $c roster StoreItem [j item -jid peer@example.com -subscription both]
        $c omemo set_enabled -jid peer@example.com -value 0
        set q [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category client -type pc -name Other
            foreach f {urn:xmpp:jingle:apps:file-transfer:5
                       urn:xmpp:jingle:transports:webrtc-datachannel:1
                       urn:xmpp:jingle:transports:ibb:1} { j feature -var $f }
        }]
        set ver [$c caps HashDiscoQuery $q]
        $c.conn feed [j presence -from peer@example.com/phone {
            j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://other.example -ver $ver
        }]
        foreach w [$c.conn get_written] {
            if {[dict get $w tag] eq "iq" && [xsearch $w -get @to] eq "peer@example.com/phone"} {
                $c.conn feed [j iq -type result -from peer@example.com/phone -id [xsearch $w -get @id] {
                    j #as-is $q
                }]
            }
        }
        set path [file join [temporaryDirectory] proxy-dc.bin]
        set f [open $path wb]; puts -nonewline $f [string repeat x 3000]; close $f
        $c message send_file -chat peer@example.com -path $path
        set sid [lindex [dict keys [$c jinglefile sessions]] 0]
        set transport [dict get [$c jinglefile sessions] $sid transport]
        $c.conn clear
        tacky account set -acc user@example.com -proxy socks5://127.0.0.1:1080
        set reason ""
        foreach w [$c.conn get_written] {
            set jn [xsearch $w jingle -ns urn:xmpp:jingle:1 -get node]
            if {$jn ne "" && [xsearch $jn -get @action] eq "session-terminate" && [xsearch $jn -get @sid] eq $sid} {
                set reason [lindex [xsearch $jn reason * -get tag] 0]
            }
        }
        set row [lindex [$c message messagestore rows peer@example.com] end]
        list $transport $reason [dict exists [$c jinglefile sessions] $sid] [dict get $row server_status]
    } -cleanup {
        set ::tacky::media::Caps $::saved_caps
    } -result {datachannel connectivity-error 0 uploading}

tacky_test account-proxy-change-moves-the-data-channel-feature {the data channel's disco feature goes when a route is set on a built client and comes back when it is cleared} \
    -modes direct -mock conn \
    -setup {
        set ::saved_caps $::tacky::media::Caps
        dict set ::tacky::media::Caps dataChannel 1
    } -body {
        set dc urn:xmpp:jingle:transports:webrtc-datachannel:1
        tacky account add -acc user@example.com
        set c [tacky client user@example.com]
        set out [list [expr {$dc in [xsearch [$c disco query] feature -gather @var]}]]
        tacky account set -acc user@example.com -proxy socks5://127.0.0.1:1080
        lappend out [expr {$dc in [xsearch [$c disco query] feature -gather @var]}]
        tacky account set -acc user@example.com -proxy ""
        lappend out [expr {$dc in [xsearch [$c disco query] feature -gather @var]}]
    } -cleanup {
        set ::tacky::media::Caps $::saved_caps
    } -result {1 0 1}

tacky_test account-proxy-route-is-the-transfers {the transfer object asks the account for its route; none for the installation's requests} \
    -modes direct \
    -body {
        tacky account add -acc user@example.com -proxy socks5://127.0.0.1:1080
        list [tacky transfer ProxyRoute user@example.com] [tacky transfer ProxyRoute ""] \
            [tacky transfer ProxyRoute nobody@example.com]
    } -result {{host 127.0.0.1 port 1080 username {} password {}} {} {}}

tacky_test account-proxy-a-route-that-cannot-be-made-refuses-the-transfer {an account whose route fails refuses its transfers instead of sending them directly} \
    -modes direct \
    -body {
        tacky account add -acc user@example.com
        tacky_account_on user@example.com
        tacky account set -acc user@example.com -proxy socks5://127.0.0.1:1080
        rename ::tacky::xmpp::proxy::route ::tacky::xmpp::proxy::route_saved
        proc ::tacky::xmpp::proxy::route {args} { error "no randomness" }
        set a [catch {tacky transfer ProxyRoute user@example.com} err]
        set b [catch {[tacky_backend] transfer request -acc user@example.com -method GET \
            -url https://up.example/a.png -command list} err2]
        list $a $err $b $err2 [tacky transfer ProxyRoute nobody@example.com]
    } -cleanup {
        if {[llength [info commands ::tacky::xmpp::proxy::route_saved]]} {
            rename ::tacky::xmpp::proxy::route {}
            rename ::tacky::xmpp::proxy::route_saved ::tacky::xmpp::proxy::route
        }
    } -result {1 {no randomness} 1 {no randomness} {}}

# -- the session's dial --------------------------------------------------------

test proxy-session-dial-dict-carries-it {the session hands the core its -proxy beside the endpoint} -setup {
    set S [tacky::xmpp::session::open -command {apply {{args} {}}}]
} -body {
    tacky::xmpp::session::configure $S -domain example.com \
        -proxy {host 127.0.0.1 port 9050 username a password a}
    ::tacky::xmpp::session::Set $S dialled {kind srv}
    set d [::tacky::xmpp::session::stream::ConnectDict $S]
    tacky::xmpp::session::configure $S -domain example.com -proxy ""
    list [dict get $d proxy] [dict get $d endpoint] \
        [dict get [::tacky::xmpp::session::stream::ConnectDict $S] proxy]
} -cleanup {
    catch {tacky::xmpp::session::destroy $S}
} -result {{host 127.0.0.1 port 9050 username a password a} srv {}}

# -- what a proxy rules out ----------------------------------------------------

set calls_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res]

set PROXIED {host 127.0.0.1 port 9050 username {} password {}}

test proxy-calls-start-is-refused {a call cannot be started through a proxy} \
    {*}$calls_env -body {
        c configure -proxy $PROXIED
        c.conn clear
        catch {c.calls start -to peer@example.com} err
        list $err [c.conn get_written]
    } -result {{start: calls are unavailable while the account's connections go through a proxy} {}}

test proxy-calls-a-propose-is-rejected-and-logged-missed {a call that rings through a proxy is rejected at once and ends missed} \
    {*}$calls_env -body {
        c configure -proxy $PROXIED
        c.conn feed [calls_jmi_in propose sid-p peer@example.com/phone]
        set w [lindex [c.conn get_written] end]
        set ended [lsearch -inline -index 1 $::_emitted <Ended>]
        list [xsearch $w reject -ns urn:xmpp:jingle-message:0 -get @id] \
            [xsearch $w reject reason unsupported-transports -get tag] \
            [dict get [lrange $ended 2 end] -outcome] \
            [lsearch -index 1 $::_emitted <Incoming>]
    } -result {sid-p unsupported-transports missed -1}

test proxy-calls-without-one-ring {without a proxy the same propose rings} \
    {*}$calls_env -body {
        c.conn feed [calls_jmi_in propose sid-q peer@example.com/phone]
        expr {[lsearch -index 1 $::_emitted <Incoming>] >= 0}
    } -result 1

test proxy-groupcall-start-and-join-are-refused {a group call can be neither started nor joined through a proxy} \
    {*}$calls_env -body {
        c configure -proxy $PROXIED
        catch {c.groupcall start -chat room@muc.example.com} a
        catch {c.groupcall join -jid call@muc.example.com} b
        list $a $b
    } -result {{start: calls are unavailable while the account's connections go through a proxy} {join: calls are unavailable while the account's connections go through a proxy}}

test proxy-jinglefile-has-no-data-channel {a direct transfer through a proxy has no data channel, whatever the media backend offers} \
    {*}$calls_env -body {
        set before [c.jinglefile HaveDataChannel]
        c configure -proxy $PROXIED
        list [expr {$before == [expr {![catch {::tacky::media capability dataChannel} v] && $v}]}] \
            [c.jinglefile HaveDataChannel]
    } -result {1 0}

